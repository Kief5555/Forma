import Foundation
import simd

/// Projects optical depth samples with the recorded intrinsics and camera pose.
/// Only measured depth contributes, and there is no geometry upsampling.
enum DepthCloudExporter {
    static func write(_ dataset: URL, to output: URL, settings: ScanExportSettings,
                      progress: (ScanExporter.Progress) -> Void) throws {
        let manifest = try RGBDDatasetManifest.load(from: dataset)
        let frames = manifest.frames.filter { $0.depthFile != nil }
        guard !frames.isEmpty else { throw ScanExportError.invalid("This capture contains no measured depth.") }
        try ExportStream.write(to: output) { stream in
            var points = 0
            for (index, frame) in frames.enumerated() {
                try ProcessingControl.checkpoint()
                progress(.init(stage: "Projecting depth frame \(index + 1) of \(frames.count)…",
                               fraction: Double(index) / Double(frames.count)))
                points += try autoreleasepool {
                    try append(frame, dataset: dataset, stream: stream, settings: settings)
                }
            }
            guard points > 0 else { throw ScanExportError.invalid("No valid depth samples matched this export.") }
        }
    }

    private static func append(_ frame: RGBDFrameRecord, dataset: URL,
                               stream: ExportStream, settings: ScanExportSettings) throws -> Int {
        guard let file = frame.depthFile, let width = frame.depthWidth, let height = frame.depthHeight,
              width > 0, height > 0, frame.imageWidth > 0, frame.imageHeight > 0,
              frame.intrinsics.count == 9, frame.intrinsics.allSatisfy(\.isFinite),
              let camera = frame.transformMatrix else {
            throw ScanExportError.invalid("A depth frame is missing calibration.")
        }
        let count = width.multipliedReportingOverflow(by: height)
        let size = count.partialValue.multipliedReportingOverflow(by: 4)
        guard !count.overflow, !size.overflow else { throw ScanExportError.tooLarge }
        let source = try ScanExportSource.file(file, in: dataset)
        let depth = try Data(contentsOf: source, options: .mappedIfSafe)
        let confidence = try frame.confidenceFile.map { try Data(contentsOf: ScanExportSource.file($0, in: dataset), options: .mappedIfSafe) }
        guard depth.count == size.partialValue, confidence.map({ $0.count == count.partialValue }) ?? true else {
            throw ScanExportError.invalid("A saved depth or confidence frame is incomplete.")
        }
        let k = frame.intrinsics
        let matrix = simd_float3x3(columns: (SIMD3(k[0], k[1], k[2]), SIMD3(k[3], k[4], k[5]), SIMD3(k[6], k[7], k[8])))
        guard abs(simd_determinant(matrix)) > 0.0001 else { throw ScanExportError.invalid("A depth frame has an invalid camera matrix.") }
        let inverse = matrix.inverse
        let scaleX = Float(frame.imageWidth) / Float(width)
        let scaleY = Float(frame.imageHeight) / Float(height)
        let interval = settings.density.stride
        var written = 0
        try depth.withUnsafeBytes { buffer in
            for row in stride(from: 0, to: height, by: interval) {
                try ProcessingControl.checkpoint()
                let pixelY = (Float(row) + 0.5) * scaleY - 0.5
                for column in stride(from: 0, to: width, by: interval) {
                    let index = row * width + column
                    if let confidence, !(1...2).contains(confidence[index]) { continue }
                    let bits = buffer.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
                    let meters = Float(bitPattern: UInt32(littleEndian: bits))
                    guard meters.isFinite, meters > 0 else { continue }
                    let pixelX = (Float(column) + 0.5) * scaleX - 0.5
                    let ray = inverse * SIMD3(pixelX, pixelY, 1)
                    guard ray.z.isFinite, ray.z != 0 else { continue }
                    let direction = ray * (meters / ray.z)
                    let world = camera * SIMD4(direction.x, -direction.y, -meters, 1)
                    guard world.w == 1, world.x.isFinite, world.y.isFinite, world.z.isFinite else {
                        throw ScanExportError.invalid("A calibrated depth point could not be represented in world coordinates.")
                    }
                    let point = try settings.transform(SIMD3(world.x, world.y, world.z))
                    try stream.append(Data("\(point.x) \(point.y) \(point.z)\n".utf8))
                    written += 1
                }
            }
        }
        return written
    }
}
