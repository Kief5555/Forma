import CoreGraphics
import ImageIO
import XCTest
@testable import Forma

final class ScanExportTests: XCTestCase {
    func testOBJGLBPreservesTextureBytesAndConvertsVerticalUVOrigin() throws {
        let root = try workspace()
        let texture = root.appendingPathComponent("atlas.png")
        try writeTexture(texture)
        try """
        newmtl painted
        Kd 1 1 1
        map_Kd atlas.png

        """.write(to: root.appendingPathComponent("model.mtl"), atomically: true, encoding: .utf8)
        let obj = root.appendingPathComponent("model.obj")
        try """
        mtllib model.mtl
        v 0 0 0
        v 1 0 0
        v 0 1 0
        vt 0 0.25
        vt 1 0.25
        vt 0 0.75
        vn 0 0 1
        usemtl painted
        f 1/1/1 2/2/1 3/3/1

        """.write(to: obj, atomically: true, encoding: .utf8)
        let parts = try MeshInterchange.read(obj, appearance: true)
        XCTAssertEqual(parts.first?.textureCoordinates?.first, SIMD2(0, 0.75))
        XCTAssertEqual(parts.first?.primitives.first?.indices, [0, 1, 2])
        let glb = root.appendingPathComponent("textured-obj.glb")
        try GLBExporter.write(parts, to: glb)
        try verifyGLB(glb, embeds: texture)
    }

    func testUSDZGLBUsesSavedTexturesAndEvaluatesSceneTransforms() throws {
        let root = try workspace()
        let texture = root.appendingPathComponent("atlas.png")
        try writeTexture(texture)
        let layer = """
        #usda 1.0
        (defaultPrim = "Root"; upAxis = "Y"; metersPerUnit = 1)
        def Xform "Root" {
            double3 xformOp:translate = (2, 3, 4)
            uniform token[] xformOpOrder = ["xformOp:translate"]
            def Material "Material" {
                token outputs:surface.connect = </Root/Material/Surface.outputs:surface>
                def Shader "Surface" {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </Root/Material/Image.outputs:rgb>
                    token outputs:surface
                }
                def Shader "UV" {
                    uniform token info:id = "UsdPrimvarReader_float2"
                    token inputs:varname = "st"
                    float2 outputs:result
                }
                def Shader "Image" {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @0/atlas.png@
                    token inputs:sourceColorSpace = "sRGB"
                    float2 inputs:st.connect = </Root/Material/UV.outputs:result>
                    float3 outputs:rgb
                }
            }
            def Mesh "Mesh" {
                point3f[] points = [(0,0,0),(1,0,0),(0,1,0)]
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0,1,2]
                uniform token subdivisionScheme = "none"
                texCoord2f[] primvars:st = [(0,0),(1,0),(0,1)] (interpolation = "faceVarying")
                rel material:binding = </Root/Material>
            }
        }
        """
        let model = root.appendingPathComponent("model.usdz")
        try StoredUSDZFixture.write(model, members: [
            .init(name: "scene.usda", data: Data(layer.utf8)),
            .init(name: "0/atlas.png", data: try Data(contentsOf: texture))
        ])
        let original = try Data(contentsOf: model)
        let parts = try MeshInterchange.read(model, appearance: true)
        XCTAssertEqual(parts.first?.positions.first, SIMD3(2, 3, 4))
        XCTAssertEqual(parts.first?.textureCoordinates?.first, SIMD2(0, 1))
        let glb = root.appendingPathComponent("textured-usdz.glb")
        try GLBExporter.write(parts, to: glb)
        try verifyGLB(glb, embeds: texture)
        XCTAssertEqual(try Data(contentsOf: model), original)
    }

    func testBinaryMeshExportsApplyUnitsAndUpAxis() throws {
        let root = try workspace()
        let mesh = MeshInterchange.Part(
            positions: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
            primitives: [.init(indices: [0, 1, 2], color: SIMD4(repeating: 1), texture: nil)]
        )
        let settings = ScanExportSettings(unit: .millimeters, axis: .z)
        let stl = root.appendingPathComponent("test.stl")
        try MeshInterchange.writeSTL([mesh], to: stl, settings: settings)
        let data = try Data(contentsOf: stl)
        XCTAssertEqual(data.count, 134)
        XCTAssertEqual(uint32(data, 80), 1)
        XCTAssertEqual(float(data, 100), 0)
        XCTAssertEqual(float(data, 108), 1000)
        XCTAssertEqual(float(data, 128), 1000)
        let ply = root.appendingPathComponent("test.ply")
        try MeshInterchange.writePLY([mesh, mesh], to: ply, settings: settings)
        let binary = try Data(contentsOf: ply)
        let header = try XCTUnwrap(binary.range(of: Data("end_header\n".utf8)))
        let start = header.upperBound
        XCTAssertEqual(binary.count - start, 98)
        XCTAssertEqual(float(binary, start + 32), 1000)
        XCTAssertEqual(binary[start + 72], 3)
        XCTAssertEqual(uint32(binary, start + 86), 3)
    }

    func testQuadImportsAsTwoExportableTriangles() throws {
        let root = try workspace()
        let model = root.appendingPathComponent("quad.obj")
        try """
        v 0 0 0
        v 1 0 0
        v 1 1 0
        v 0 1 0
        f 1 2 3 4

        """.write(to: model, atomically: true, encoding: .utf8)
        let parts = try MeshInterchange.read(model, appearance: false)
        let indices = try XCTUnwrap(parts.first?.primitives.first?.indices)
        XCTAssertEqual(indices.count, 6)
        XCTAssertEqual(Set(indices), [0, 1, 2, 3])
    }

    func testXYZUsesRealDepthConfidenceAndCameraPose() throws {
        let root = try workspace()
        let pose: [Float] = [1,0,0,0, 0,1,0,0, 0,0,1,0, 10,20,30,1]
        let frame = RGBDFrameRecord(id: "one", timestamp: 0, rgbFile: "image.jpg",
            imageWidth: 2, imageHeight: 2, cameraToWorld: pose,
            intrinsics: [2,0,0, 0,2,0, 0,0,1], depthFile: "depth.f32", confidenceFile: "confidence.u8",
            depthWidth: 2, depthHeight: 2, source: "fixture")
        try RGBDDatasetManifest(createdAt: .now, frames: [frame]).write(to: root)
        let depths = [Float(2), 4, 3, .nan]
        try depths.withUnsafeBytes { Data($0) }.write(to: root.appendingPathComponent("depth.f32"))
        try Data([2, 0, 1, 2]).write(to: root.appendingPathComponent("confidence.u8"))
        let xyz = root.appendingPathComponent("cloud.xyz")
        try DepthCloudExporter.write(root, to: xyz, settings: .init(density: .full)) { _ in }
        XCTAssertEqual(try String(contentsOf: xyz, encoding: .utf8), "10.0 20.0 28.0\n10.0 18.5 27.0\n")
        let broken = root.appendingPathComponent("partial.xyz")
        try Data([2]).write(to: root.appendingPathComponent("confidence.u8"))
        XCTAssertThrowsError(try DepthCloudExporter.write(root, to: broken, settings: .init()) { _ in })
        XCTAssertFalse(FileManager.default.fileExists(atPath: broken.path))
    }

    func testFloorPlanWritesLayeredMetricDXFCSVAndVectorPDF() throws {
        let root = try workspace()
        let plan = FloorPlanExport(surfaces: [
            .init(kind: .wall, start: SIMD2(0, 0), end: SIMD2(4, 0), length: 4),
            .init(kind: .wall, start: SIMD2(4, 0), end: SIMD2(4, 3), length: 3),
            .init(kind: .wall, start: SIMD2(4, 3), end: SIMD2(0, 3), length: 4),
            .init(kind: .wall, start: SIMD2(0, 3), end: SIMD2(0, 0), length: 3),
            .init(kind: .door, start: SIMD2(1, 0), end: SIMD2(2, 0), length: 1),
            .init(kind: .window, start: SIMD2(1, 3), end: SIMD2(3, 3), length: 2)
        ])
        let dxf = root.appendingPathComponent("plan.dxf")
        try plan.write(.dxf, to: dxf)
        let drawing = try String(contentsOf: dxf, encoding: .utf8)
        XCTAssertTrue(drawing.contains("9\n$INSUNITS\n70\n6\n"))
        XCTAssertTrue(drawing.contains("8\nDoors\n100\nAcDbLine"))
        XCTAssertEqual(drawing.components(separatedBy: "0\nLINE\n").count - 1, 6)
        let csv = root.appendingPathComponent("plan.csv")
        try plan.write(.csv, to: csv)
        XCTAssertTrue(try String(contentsOf: csv, encoding: .utf8).contains("6,Windows,2.0,1.0,3.0,3.0,3.0"))
        let pdf = root.appendingPathComponent("plan.pdf")
        try plan.write(.pdf, to: pdf)
        let document = try XCTUnwrap(CGPDFDocument(pdf as CFURL))
        XCTAssertEqual(document.numberOfPages, 1)
        XCTAssertEqual(document.page(at: 1)?.getBoxRect(.mediaBox).size, CGSize(width: 612, height: 792))
        attach(try Data(contentsOf: pdf), filename: pdf.lastPathComponent, type: "com.adobe.pdf")
    }

    @MainActor
    func testLegacyScanOffersDerivedExportsWithoutModifyingLibraryFiles() async throws {
        let root = try workspace()
        let store = ScanStore(baseURL: root)
        let result = CaptureResult(mesh: MeshSnapshot(vertices: [.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
                                                     triangles: [0, 1, 2]), mode: .lidar, duration: 0)
        let saved = await store.save(result)
        let scan = try XCTUnwrap(saved)
        let source = ScanExportSource(scan: scan, store: store)
        XCTAssertEqual(source.options.map(\.kind), [.glb, .original, .stl, .ply])
        let option = try XCTUnwrap(source.options.first)
        let file = try await ScanExporter.prepare(option, name: source.name, settings: .init())
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        XCTAssertEqual(file.pathExtension, "glb")

        let original = try XCTUnwrap(source.options.first { $0.kind == .original })
        let shared = try await ScanExporter.prepare(original, name: "Forma Sample Model", settings: .init())
        defer { try? FileManager.default.removeItem(at: shared.deletingLastPathComponent()) }
        XCTAssertEqual(shared.lastPathComponent, "Forma Sample Model.obj")
        XCTAssertEqual(try Data(contentsOf: shared), try Data(contentsOf: original.source))

        let valid = try await store.verify(scan)
        XCTAssertTrue(valid)
    }

    private func verifyGLB(_ url: URL, embeds texture: URL) throws {
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(uint32(bytes, 0), 0x46546C67)
        XCTAssertEqual(uint32(bytes, 4), 2)
        XCTAssertEqual(Int(uint32(bytes, 8)), bytes.count)
        let jsonSize = Int(uint32(bytes, 12))
        let binStart = 28 + jsonSize
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes[20..<(20 + jsonSize)]) as? [String: Any])
        let images = try XCTUnwrap(document["images"] as? [[String: Any]])
        XCTAssertEqual(images.count, 1)
        XCTAssertEqual(images.first?["mimeType"] as? String, "image/png")
        let imageView = try XCTUnwrap(images.first?["bufferView"] as? Int)
        let views = try XCTUnwrap(document["bufferViews"] as? [[String: Int]])
        let start = binStart + (views[imageView]["byteOffset"] ?? 0)
        let size = try XCTUnwrap(views[imageView]["byteLength"])
        XCTAssertEqual(bytes[start..<(start + size)], try Data(contentsOf: texture))
        attach(bytes, filename: url.lastPathComponent, type: "public.data")
    }

    private func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private func float(_ data: Data, _ offset: Int) -> Float {
        Float(bitPattern: uint32(data, offset))
    }

    private func workspace() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FormaExportTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func writeTexture(_ url: URL) throws {
        let rgba = Data([255, 40, 20, 255, 40, 200, 40, 255])
        let provider = try XCTUnwrap(CGDataProvider(data: rgba as CFData))
        let image = try XCTUnwrap(CGImage(width: 1, height: 2, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func attach(_ data: Data, filename: String, type: String) {
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: type)
        attachment.name = filename
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
