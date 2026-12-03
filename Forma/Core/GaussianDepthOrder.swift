import Foundation
import simd

/// Exact, stable ordering of finite Float32 depths. All IEEE mantissa bits are
/// retained; radix passes change CPU complexity, never the Gaussian population.
enum GaussianDepthOrder {
    static func workingBytes(pointCount: Int, includeGPUOrder: Bool = false) throws -> Int {
        let arrays = try GaussianMemoryGuard.bytes(pointCount, stride: includeGPUOrder ? 16 : 12)
        return try GaussianMemoryGuard.sum(arrays,4 * 256 * MemoryLayout<Int>.stride)
    }

    static func sortedIndices(points: [GaussianPoint], direction: SIMD3<Float>,
                              checkCancellation: () throws -> Void = {}) throws -> [UInt32] {
        try sortedIndices(count: points.count, direction: direction, checkCancellation: checkCancellation) {
            points[$0].positionOpacity
        }
    }

    static func sortedIndices(positions: [SIMD4<Float>], direction: SIMD3<Float>,
                              checkCancellation: () throws -> Void = {}) throws -> [UInt32] {
        try sortedIndices(count: positions.count, direction: direction, checkCancellation: checkCancellation) {
            positions[$0]
        }
    }

    private static func sortedIndices(count: Int, direction: SIMD3<Float>,
                                      checkCancellation: () throws -> Void,
                                      position: (Int) -> SIMD4<Float>) throws -> [UInt32] {
        try checkCancellation()
        guard count <= Int(UInt32.max), direction.x.isFinite, direction.y.isFinite, direction.z.isFinite else {
            throw RGBDDatasetError.invalid("The depth order exceeds the numerical accuracy of the viewfinder.")
        }
        guard count > 0 else { return [] }
        try GaussianMemoryGuard.require(try workingBytes(pointCount: count), phase: "sort the Gaussians by depth")
        var keys: [UInt32] = [], source: [UInt32] = []
        var histograms = [Int](repeating: 0, count: 4 * 256)
        keys.reserveCapacity(count); source.reserveCapacity(count)
        for index in 0..<count {
            if index.isMultiple(of: 4096) { try checkCancellation() }
            let p = position(index)
            // Translation adds the same constant to every depth. Excluding that
            // constant makes zoom reuse exact and avoids unnecessary rounding ties.
            let depth = simd_dot(direction,SIMD3(p.x,p.y,p.z))
            guard depth.isFinite else {
                throw RGBDDatasetError.invalid("The camera exceeds the numerical accuracy of the viewfinder. Files are still available to export.")
            }
            let bits = depth.bitPattern
            let key = depth == 0 ? UInt32(0x80000000) : bits ^ (bits & 0x80000000 == 0 ? 0x80000000 : 0xffffffff)
            keys.append(key)
            source.append(UInt32(index))
            histograms[Int(key & 255)] += 1
            histograms[256 + Int((key >> 8) & 255)] += 1
            histograms[512 + Int((key >> 16) & 255)] += 1
            histograms[768 + Int(key >> 24)] += 1
        }
        var destination = [UInt32](repeating: 0, count: count)
        try keys.withUnsafeBufferPointer { keyBuffer in
            for pass in 0..<4 {
                try checkCancellation()
                let first = pass * 256
                let shift = pass * 8
                var next = 0
                for bucket in first..<(first + 256) {
                    let amount = histograms[bucket]
                    histograms[bucket] = next
                    next += amount
                }
                try source.withUnsafeBufferPointer { input in
                    try destination.withUnsafeMutableBufferPointer { output in
                        for index in 0..<count {
                            if index.isMultiple(of: 4096) { try checkCancellation() }
                            let point = input[index]
                            let bucket = first + Int((keyBuffer[Int(point)] >> shift) & 255)
                            output[histograms[bucket]] = point
                            histograms[bucket] += 1
                        }
                    }
                }
                swap(&source,&destination)
            }
        }
        try checkCancellation()
        return source
    }
}
