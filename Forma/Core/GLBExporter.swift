import Foundation
import simd

/// glTF 2.0 with a single BIN chunk. Offsets are planned before writing so
/// geometry and original JPEG/PNG bytes can be streamed directly into the GLB.
enum GLBExporter {
    private struct Block {
        let bytes: Int
        let write: (ExportStream) throws -> Void
    }

    private struct Layout {
        var byteCount = 0
        var views: [[String: Int]] = []
        var accessors: [[String: Any]] = []
        var blocks: [Block] = []

        mutating func addBlock(bytes: Int, target: Int? = nil,
                               write: @escaping (ExportStream) throws -> Void) throws -> Int {
            guard bytes > 0, bytes <= Int(UInt32.max) - byteCount - 3 else { throw ScanExportError.tooLarge }
            var view = ["buffer": 0, "byteOffset": byteCount, "byteLength": bytes]
            if let target { view["target"] = target }
            views.append(view)
            blocks.append(Block(bytes: bytes, write: write))
            byteCount += bytes + GLBExporter.padding(bytes)
            return views.count - 1
        }

        mutating func addAccessor(count: Int, type: String, size: Int, component: Int = 5126,
                                  target: Int = 34962, minimum: [Float]? = nil, maximum: [Float]? = nil,
                                  write: @escaping (ExportStream) throws -> Void) throws -> Int {
            let bytes = count.multipliedReportingOverflow(by: size)
            guard !bytes.overflow else { throw ScanExportError.tooLarge }
            let view = try addBlock(bytes: bytes.partialValue, target: target, write: write)
            var accessor: [String: Any] = ["bufferView": view, "componentType": component, "count": count, "type": type]
            if let minimum, let maximum {
                accessor["min"] = minimum
                accessor["max"] = maximum
            }
            accessors.append(accessor)
            return accessors.count - 1
        }
    }

    static func write(_ parts: [MeshInterchange.Part], to destination: URL) throws {
        var layout = Layout()
        var meshes: [[String: Any]] = []
        var materials: [[String: Any]] = []
        var textures: [[String: Int]] = []
        var images: [[String: Any]] = []
        var textureIndices: [String: Int] = [:]

        for part in parts {
            try ProcessingControl.checkpoint()
            let points = part.positions
            guard let first = points.first else { throw ScanExportError.invalid("A mesh has no vertices.") }
            var low = first, high = first
            for (index, point) in points.enumerated() {
                if index.isMultiple(of: 4096) { try ProcessingControl.checkpoint() }
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            let position = try layout.addAccessor(count: points.count, type: "VEC3", size: 12,
                                                  minimum: [low.x, low.y, low.z], maximum: [high.x, high.y, high.z]) { writer in
                for point in points { try writer.append(point) }
            }
            var attributes = ["POSITION": position]
            if let normals = part.normals {
                attributes["NORMAL"] = try layout.addAccessor(count: normals.count, type: "VEC3", size: 12) { writer in
                    for normal in normals { try writer.append(normal) }
                }
            }
            if let coordinates = part.textureCoordinates {
                attributes["TEXCOORD_0"] = try layout.addAccessor(count: coordinates.count, type: "VEC2", size: 8) { writer in
                    for coordinate in coordinates {
                        try writer.append(coordinate.x)
                        try writer.append(coordinate.y)
                    }
                }
            }
            var primitives: [[String: Any]] = []
            for primitive in part.primitives {
                let indices = primitive.indices
                let indexAccessor = try layout.addAccessor(count: indices.count, type: "SCALAR", size: 4,
                                                           component: 5125, target: 34963) { writer in
                    for index in indices { try writer.append(index) }
                }
                let color = primitive.color
                var properties: [String: Any] = [
                    "baseColorFactor": [color.x, color.y, color.z, color.w],
                    "metallicFactor": 0, "roughnessFactor": 1
                ]
                if let texture = primitive.texture {
                    let key = texture.identifier
                    let index: Int
                    if let existing = textureIndices[key] {
                        index = existing
                    } else {
                        let (mime, bytes) = try texture.properties()
                        let view = try layout.addBlock(bytes: bytes) { writer in
                            try texture.stream { try writer.append($0) }
                        }
                        images.append(["bufferView": view, "mimeType": mime])
                        index = textures.count
                        textures.append(["source": images.count - 1])
                        textureIndices[key] = index
                    }
                    properties["baseColorTexture"] = ["index": index]
                }
                var material: [String: Any] = ["pbrMetallicRoughness": properties, "doubleSided": true]
                if color.w < 1 { material["alphaMode"] = "BLEND" }
                materials.append(material)
                primitives.append(["attributes": attributes, "indices": indexAccessor, "material": materials.count - 1])
            }
            meshes.append(["primitives": primitives])
        }

        var document: [String: Any] = [
            "asset": ["version": "2.0", "generator": "Forma"],
            "scene": 0, "scenes": [["nodes": Array(meshes.indices)]],
            "nodes": meshes.indices.map { ["mesh": $0] },
            "meshes": meshes,
            "materials": materials,
            "buffers": [["byteLength": layout.byteCount]],
            "bufferViews": layout.views,
            "accessors": layout.accessors
        ]
        if !images.isEmpty {
            document["images"] = images
            document["textures"] = textures
        }
        var json = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        json.append(Data(repeating: 0x20, count: padding(json.count)))
        let total = 28 + json.count + layout.byteCount
        guard let length = UInt32(exactly: total), let jsonSize = UInt32(exactly: json.count) else { throw ScanExportError.tooLarge }
        try ExportStream.write(to: destination) { writer in
            try writer.append(UInt32(0x46546C67)) // glTF
            try writer.append(UInt32(2))
            try writer.append(length)
            try writer.append(jsonSize)
            try writer.append(UInt32(0x4E4F534A)) // JSON
            try writer.append(json)
            try writer.append(UInt32(layout.byteCount))
            try writer.append(UInt32(0x004E4942)) // BIN
            for block in layout.blocks {
                try ProcessingControl.checkpoint()
                let start = writer.byteCount
                try block.write(writer)
                guard writer.byteCount - start == block.bytes else {
                    throw ScanExportError.invalid("A model resource changed while it was being exported.")
                }
                try writer.append(Data(repeating: 0, count: padding(block.bytes)))
            }
            guard writer.byteCount == total else { throw ScanExportError.invalid("The GLB length did not match its declared size.") }
        }
    }

    private static func padding(_ bytes: Int) -> Int { (4 - bytes % 4) % 4 }
}
