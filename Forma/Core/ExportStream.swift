import Foundation
import simd

/// Bounded writes with cancellation between buffers for large model exports.
final class ExportStream {
    private let file: FileHandle
    private var buffer = Data()
    private(set) var byteCount = 0

    private init(_ file: FileHandle) {
        self.file = file
        buffer.reserveCapacity(64 * 1024)
    }

    static func write(to destination: URL, body: (ExportStream) throws -> Void) throws {
        let manager = FileManager.default
        let pending = destination.deletingLastPathComponent().appendingPathComponent(".export-\(UUID().uuidString)")
        guard manager.createFile(atPath: pending.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        defer { try? manager.removeItem(at: pending) }
        let file = try FileHandle(forWritingTo: pending)
        defer { try? file.close() }
        let stream = ExportStream(file)
        try body(stream)
        try stream.flush()
        try file.close()
        try ProcessingControl.checkpoint()
        try manager.moveItem(at: pending, to: destination)
    }

    func append(_ data: Data) throws {
        byteCount += data.count
        if data.count >= 64 * 1024 {
            try flush()
            try file.write(contentsOf: data)
        } else {
            try appendToBuffer(data)
        }
    }

    func append<T: FixedWidthInteger>(_ value: T) throws {
        var little = value.littleEndian
        let size = MemoryLayout<T>.size
        byteCount += size
        try withUnsafeBytes(of: &little) { try appendToBuffer($0) }
    }

    func append(_ value: Float) throws { try append(value.bitPattern) }

    func append(_ vector: SIMD3<Float>) throws {
        try append(vector.x)
        try append(vector.y)
        try append(vector.z)
    }

    private func appendToBuffer<S: Sequence>(_ bytes: S) throws where S.Element == UInt8 {
        buffer.append(contentsOf: bytes)
        if buffer.count >= 64 * 1024 { try flush() }
    }

    private func flush() throws {
        try ProcessingControl.checkpoint()
        guard !buffer.isEmpty else { return }
        try file.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
    }
}
