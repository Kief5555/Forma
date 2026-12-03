import Foundation
import ImageIO
import ModelIO
import simd

enum MeshInterchange {
    struct Part {
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]?
        var textureCoordinates: [SIMD2<Float>]?
        var primitives: [Primitive]
    }

    struct Primitive {
        var indices: [UInt32]
        var color: SIMD4<Float>
        var texture: Texture?
    }

    enum Texture {
        case file(URL)
        case usd(StoredUSDZArchive, StoredUSDZArchive.Entry)

        var identifier: String {
            switch self {
            case .file(let url): url.path
            case .usd(let archive, let entry): archive.url.path + "[" + entry.name + "]"
            }
        }

        func properties() throws -> (mime: String, bytes: Int) {
            switch self {
            case .file(let url):
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let type = CGImageSourceGetType(source) as String?,
                      let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 else {
                    throw ScanExportError.invalid("A model texture could not be read.")
                }
                switch type {
                case "public.png": return ("image/png", bytes)
                case "public.jpeg": return ("image/jpeg", bytes)
                default: break
                }
            case .usd(_, let entry):
                if let bytes = Int(exactly: entry.size), bytes > 0 {
                    switch URL(fileURLWithPath: entry.name).pathExtension.lowercased() {
                    case "png": return ("image/png", bytes)
                    case "jpeg", "jpg": return ("image/jpeg", bytes)
                    default: break
                    }
                }
            }
            throw ScanExportError.invalid("GLB needs PNG or JPEG color textures. Share the original model for this capture.")
        }

        func stream(_ body: (Data) throws -> Void) throws {
            switch self {
            case .file(let url): try CooperativeFileIO.readChunks(url, body: body)
            case .usd(let archive, let entry): try archive.streamFile(named: entry.name, body: body)
            }
        }
    }

    /// Read the geometry and texture references through Model I/O. Texture pixels
    /// are streamed independently, so exporting a model never needs GPU textures.
    static func read(_ source: URL, appearance: Bool) throws -> [Part] {
        let type = source.pathExtension.lowercased()
        let objInventory = appearance && type == "obj" ? try TextureAssetInventory.loadIfPresent(modelURL: source) : nil
        let archive = type == "usdz" && appearance ? try StoredUSDZArchive(url: source) : nil
        let archiveFiles = Dictionary(uniqueKeysWithValues: (archive?.entries ?? []).filter { !$0.isDirectory }.map { ($0.name, $0) })
        let entryNames = Set(archiveFiles.keys)
        var objTextures: [String: URL] = [:]
        for asset in objInventory?.assets ?? [] {
            for material in asset.materialNames {
                guard objTextures.updateValue(asset.url, forKey: material) == nil else {
                    throw ScanExportError.invalid("An OBJ material references more than one color texture.")
                }
            }
        }
        return try autoreleasepool {
            try ProcessingControl.checkpoint()
            let asset = MDLAsset(url: source)
            let zUp = abs(asset.upAxis.z) > 0.9
            let rotate = simd_float4x4(columns: (
                SIMD4(1, 0, 0, 0), SIMD4(0, 0, -1, 0), SIMD4(0, 1, 0, 0), SIMD4(0, 0, 0, 1)
            ))
            let parts = try asset.childObjects(of: MDLMesh.self).compactMap { object -> Part? in
                guard let mesh = object as? MDLMesh, mesh.vertexCount > 0,
                      let submeshes = mesh.submeshes as? [MDLSubmesh], !submeshes.isEmpty else { return nil }
                try ProcessingControl.checkpoint()
                var transform = MDLTransform.globalTransform(with: mesh, atTime: 0)
                if zUp { transform = rotate * transform }
                let basis = simd_float3x3(columns: (
                    SIMD3(transform.columns.0.x, transform.columns.0.y, transform.columns.0.z),
                    SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z),
                    SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
                ))
                let determinant = simd_determinant(basis)
                guard determinant.isFinite, determinant != 0 else {
                    throw ScanExportError.invalid("The model has an invalid transform.")
                }
                let transformedPositions: [SIMD3<Float>]? = try attribute(
                    mesh, MDLVertexAttributePosition, format: .float3, bytes: 12
                ) { pointer in
                    let point = transform * SIMD4(readFloat3(pointer), 1)
                    guard point.x.isFinite, point.y.isFinite, point.z.isFinite, point.w == 1 else {
                        throw ScanExportError.invalid("The model contains a non-finite position.")
                    }
                    return SIMD3(point.x, point.y, point.z)
                }
                guard let positions = transformedPositions else {
                    throw ScanExportError.invalid("The model is missing vertex positions.")
                }
                let primitives = try submeshes.filter { $0.indexCount > 0 }.map { submesh in
                    let indices = try triangleIndices(submesh, vertexCount: mesh.vertexCount, reverse: determinant < 0)
                    guard appearance, let material = submesh.material else {
                        return Primitive(indices: indices, color: defaultColor, texture: nil)
                    }
                    let texture: Texture?
                    if let url = objTextures[material.name] {
                        texture = .file(url)
                    } else if material.properties(with: .baseColor).contains(where: { property in
                        property.type == .URL || property.type == .texture || property.type == .string
                    }) {
                        guard let archive else { throw ScanExportError.invalid("A color texture could not be located in the saved model.") }
                        let name = try USDZTextureRestorationAdapter.textureEntry(material: material, archiveURL: archive.url, allowed: entryNames)
                        guard let entry = archiveFiles[name] else { throw ScanExportError.invalid("A USDZ color texture is missing.") }
                        texture = .usd(archive, entry)
                    } else {
                        texture = nil
                    }
                    // Forma's photo atlases are stored at their intended color.
                    return Primitive(indices: indices, color: texture == nil ? baseColor(material) : SIMD4(repeating: 1), texture: texture)
                }
                guard !primitives.isEmpty else { return nil }
                let uv: [SIMD2<Float>]?
                if primitives.contains(where: { $0.texture != nil }) {
                    uv = try attribute(mesh, MDLVertexAttributeTextureCoordinate, format: .float2, bytes: 8) { pointer in
                        let value = pointer.loadUnaligned(as: SIMD2<Float>.self)
                        guard value.x.isFinite, value.y.isFinite else {
                            throw ScanExportError.invalid("The model contains invalid texture coordinates.")
                        }
                        return SIMD2(value.x, 1 - value.y)
                    }
                    guard uv != nil else { throw ScanExportError.invalid("The textured mesh is missing texture coordinates.") }
                } else {
                    uv = nil
                }
                var normals: [SIMD3<Float>]?
                if appearance {
                    let matrix = basis.inverse.transpose
                    var valid = true
                    let transformed: [SIMD3<Float>]? = try attribute(
                        mesh, MDLVertexAttributeNormal, format: .float3, bytes: 12
                    ) { pointer in
                        let vector = matrix * readFloat3(pointer)
                        let length = simd_length(vector)
                        guard length.isFinite, length > 0 else { valid = false; return .zero }
                        return vector / length
                    }
                    normals = valid ? transformed : nil
                }
                return Part(positions: positions, normals: normals, textureCoordinates: uv, primitives: primitives)
            }
            guard !parts.isEmpty else { throw ScanExportError.invalid("No triangle meshes were found in this model.") }
            return parts
        }
    }

    private static let defaultColor = SIMD4<Float>(0.55, 0.55, 0.55, 1)

    private static func baseColor(_ material: MDLMaterial) -> SIMD4<Float> {
        guard let property = material.property(with: .baseColor) else { return defaultColor }
        let value: SIMD4<Float>
        switch property.type {
        case .float3:
            value = SIMD4(property.float3Value, 1)
        case .float4:
            value = property.float4Value
        case .color:
            if let color = property.color,
               let format = CGColorSpace(name: CGColorSpace.linearSRGB),
               let converted = color.converted(to: format, intent: .defaultIntent, options: nil),
               let rgba = converted.components, rgba.count == 4 {
                value = SIMD4(Float(rgba[0]), Float(rgba[1]), Float(rgba[2]), Float(rgba[3]))
            } else { value = defaultColor }
        default:
            value = defaultColor
        }
        return (0..<4).allSatisfy { value[$0].isFinite }
            ? simd_clamp(value, .zero, SIMD4(repeating: 1)) : defaultColor
    }

    private static func readFloat3(_ pointer: UnsafeRawPointer) -> SIMD3<Float> {
        // A Swift SIMD3 has a 16-byte stride, unlike packed Model I/O floats.
        SIMD3(pointer.loadUnaligned(as: Float.self),
              pointer.loadUnaligned(fromByteOffset: 4, as: Float.self),
              pointer.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }

    private static func attribute<T>(_ mesh: MDLMesh, _ name: String, format: MDLVertexFormat,
                                     bytes: Int, read: (UnsafeRawPointer) throws -> T) throws -> [T]? {
        guard let data = mesh.vertexAttributeData(forAttributeNamed: name, as: format) else { return nil }
        let offset = (mesh.vertexCount - 1).multipliedReportingOverflow(by: data.stride)
        guard data.format == format, data.stride >= bytes, !offset.overflow,
              data.bufferSize >= bytes, offset.partialValue <= data.bufferSize - bytes else {
            throw ScanExportError.invalid("An imported vertex buffer is incomplete.")
        }
        var output: [T] = []
        output.reserveCapacity(mesh.vertexCount)
        for index in 0..<mesh.vertexCount {
            if index.isMultiple(of: 4096) { try ProcessingControl.checkpoint() }
            output.append(try read(data.dataStart.advanced(by: index * data.stride)))
        }
        return output
    }

    private static func triangleIndices(_ source: MDLSubmesh, vertexCount: Int, reverse: Bool) throws -> [UInt32] {
        let submesh: MDLSubmesh
        if source.geometryType == .triangles {
            submesh = source
        } else if let triangles = MDLSubmesh(mdlSubmesh: source, indexType: .uInt32, geometryType: .triangles),
                  triangles.indexCount > 0 {
            submesh = triangles
        } else {
            throw ScanExportError.invalid("This model contains a surface that could not be triangulated.")
        }
        let bytes: Int
        switch submesh.indexType {
        case .uInt8: bytes = 1
        case .uInt16: bytes = 2
        case .uInt32: bytes = 4
        default: throw ScanExportError.invalid("The model uses an unsupported index type.")
        }
        guard submesh.geometryType == .triangles, submesh.indexCount.isMultiple(of: 3),
              submesh.indexCount <= submesh.indexBuffer.length / bytes else {
            throw ScanExportError.invalid("The exported model needs a complete triangle mesh.")
        }
        let mapped = submesh.indexBuffer.map()
        var output: [UInt32] = []
        output.reserveCapacity(submesh.indexCount)
        for index in 0..<submesh.indexCount {
            if index.isMultiple(of: 4096) { try ProcessingControl.checkpoint() }
            let offset = index * bytes
            let value: UInt32
            switch bytes {
            case 1: value = UInt32(mapped.bytes.loadUnaligned(fromByteOffset: offset, as: UInt8.self))
            case 2: value = UInt32(mapped.bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            default: value = mapped.bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            }
            guard Int(value) < vertexCount, value < UInt32.max else {
                throw ScanExportError.invalid("A triangle references a vertex outside its mesh.")
            }
            output.append(value)
            if reverse && index % 3 == 2 { output.swapAt(index - 1, index) }
        }
        return output
    }

    static func writeSTL(_ parts: [Part], to url: URL, settings: ScanExportSettings) throws {
        let faces = parts.flatMap(\.primitives).reduce(0) { $0 + $1.indices.count / 3 }
        guard let count = UInt32(exactly: faces) else { throw ScanExportError.tooLarge }
        try ExportStream.write(to: url) { stream in
            let label = Data("Forma STL · \(settings.unit.rawValue) · \(settings.axis.rawValue) up".utf8)
            try stream.append(label + Data(repeating: 0, count: 80 - label.count))
            try stream.append(count)
            for part in parts {
                let positions = part.positions
                for primitive in part.primitives {
                    let indices = primitive.indices
                    for i in stride(from: 0, to: indices.count, by: 3) {
                        let a = try settings.transform(positions[Int(indices[i])])
                        let b = try settings.transform(positions[Int(indices[i + 1])])
                        let c = try settings.transform(positions[Int(indices[i + 2])])
                        let cross = simd_cross(b - a, c - a)
                        let length = simd_length(cross)
                        try stream.append(length.isFinite && length > 0 ? cross / length : .zero)
                        try stream.append(a)
                        try stream.append(b)
                        try stream.append(c)
                        try stream.append(UInt16(0))
                    }
                }
            }
        }
    }

    static func writePLY(_ parts: [Part], to url: URL, settings: ScanExportSettings) throws {
        let vertexCount = parts.reduce(0) { $0 + $1.positions.count }
        let faceCount = parts.flatMap(\.primitives).reduce(0) { $0 + $1.indices.count / 3 }
        guard vertexCount <= Int(Int32.max), faceCount <= Int(Int32.max) else { throw ScanExportError.tooLarge }
        try ExportStream.write(to: url) { stream in
            try stream.append(Data("""
            ply
            format binary_little_endian 1.0
            comment Forma mesh; units \(settings.unit.rawValue); \(settings.axis.rawValue) up
            element vertex \(vertexCount)
            property float x
            property float y
            property float z
            element face \(faceCount)
            property list uchar int vertex_indices
            end_header

            """.utf8))
            for part in parts {
                for position in part.positions { try stream.append(try settings.transform(position)) }
            }
            var offset: UInt32 = 0
            for part in parts {
                for primitive in part.primitives {
                    for (index, value) in primitive.indices.enumerated() {
                        if index.isMultiple(of: 3) { try stream.append(UInt8(3)) }
                        try stream.append(offset + value)
                    }
                }
                offset += UInt32(part.positions.count)
            }
        }
    }
}
