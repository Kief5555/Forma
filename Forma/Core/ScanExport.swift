import Darwin
import Foundation
import simd

enum ScanExportError: LocalizedError {
    case invalid(String), tooLarge

    var errorDescription: String? {
        switch self {
        case .invalid(let message): message
        case .tooLarge: "This export exceeds the format’s size or coordinate limits."
        }
    }
}

struct ScanExportSettings: Equatable, Sendable {
    enum Unit: String, CaseIterable, Identifiable, Sendable {
        case meters = "m", millimeters = "mm"
        var id: Self { self }
        var title: String { self == .meters ? "Meters" : "Millimeters" }
    }
    enum Axis: String, CaseIterable, Identifiable, Sendable {
        case y = "Y", z = "Z"
        var id: Self { self }
    }
    enum DepthDensity: String, CaseIterable, Identifiable, Sendable {
        case full = "Full", medium = "Medium", low = "Low"
        var id: Self { self }
        var stride: Int {
            switch self {
            case .full: 1
            case .medium: 2
            case .low: 4
            }
        }
    }

    var unit: Unit = .meters
    var axis: Axis = .y
    var density: DepthDensity = .medium

    func transform(_ point: SIMD3<Float>) throws -> SIMD3<Float> {
        let oriented = axis == .z ? SIMD3(point.x, -point.z, point.y) : point
        let scaled = unit == .millimeters ? oriented * 1000 : oriented
        guard scaled.x.isFinite, scaled.y.isFinite, scaled.z.isFinite else { throw ScanExportError.tooLarge }
        return scaled
    }
}

struct ScanExportOption: Identifiable, Sendable {
    enum Kind: String, Sendable {
        case glb, stl, ply, xyz, dxf, csv, pdf, archive, original

        var usesCoordinates: Bool { self == .stl || self == .ply || self == .xyz }
    }

    var kind: Kind
    var title: String
    var summary: String
    var source: URL

    var id: String { kind.rawValue + ":" + source.path }
}

struct ScanExportSource {
    let name: String
    let options: [ScanExportOption]

    @MainActor init(scan: ScanRecord, store: ScanStore, datasetOverride: URL? = nil) {
        let directory = store.directory(for: scan)
        let model = scan.modelFile.flatMap { try? Self.file($0, in: directory) }
        let files = scan.exports.compactMap { try? Self.file($0, in: directory) }
        let dataset = datasetOverride ?? store.datasetURL(for: scan)
        name = scan.name
        var choices: [ScanExportOption] = []
        func add(_ kind: ScanExportOption.Kind, _ title: String, _ summary: String, _ source: URL) {
            choices.append(.init(kind: kind, title: title, summary: summary, source: source))
        }

        if let model, scan.gaussianModelFile == nil, ["obj", "usdz"].contains(model.pathExtension.lowercased()) {
            add(.glb, "GLB", "One file with geometry and color textures for 3D editors and the web", model)
            if model.pathExtension.lowercased() == "usdz" {
                add(.original, "USDZ", "Original Apple 3D model for Quick Look and AR", model)
            }
            if let zip = files.first(where: { $0.lastPathComponent == "modelo-texturizado.zip" }) {
                add(.original, "OBJ + Textures", "Wavefront mesh, materials, and texture images in one ZIP", zip)
            } else if model.pathExtension.lowercased() == "obj" {
                add(.original, "OBJ", "Original Wavefront mesh", model)
            }
            add(.stl, "Binary STL", "Surface geometry for slicing and 3D printing", model)
            add(.ply, "Binary Mesh PLY", "Vertices and triangles for geometry tools", model)
        }
        if scan.gaussianModelFile != nil {
            let splatFiles = Set(files + [model].compactMap { $0 })
            for url in splatFiles.sorted(by: { $0.path < $1.path }) {
                switch url.pathExtension.lowercased() {
                case "ply": add(.original, "Gaussian PLY", "Splat parameters and spherical harmonics", url)
                case "splat": add(.original, "SPLAT", "Compact splats with base color", url)
                case "spz": add(.original, "SPZ", "Compressed Gaussian splats", url)
                default: break
                }
            }
        }
        if scan.mode == .room {
            #if canImport(RoomPlan)
            if let room = files.first(where: { $0.lastPathComponent.hasSuffix("roomplan.json") }) {
                add(.pdf, "Floor Plan PDF", "Printable vector drawing of detected straight surfaces", room)
                add(.dxf, "Floor Plan DXF", "Metric CAD linework with separate surface layers", room)
                add(.csv, "Surface Measurements CSV", "Measured lengths and endpoints for spreadsheets", room)
            }
            #endif
            if let svg = files.first(where: { $0.pathExtension.lowercased() == "svg" }) {
                add(.original, "Floor Plan SVG", "Original vector drawing of detected walls", svg)
            }
        }
        if let dataset {
            let depth = dataset.appendingPathComponent("depth", isDirectory: true)
            if let entries = try? FileManager.default.contentsOfDirectory(atPath: depth.path), entries.contains(where: { $0.hasSuffix(".f32") }) {
                add(.xyz, "XYZ Point Cloud", "Measured points from the original depth frames", dataset)
            }
            add(.archive, "RGB-D Sources ZIP", "Original photos, depth, and camera calibration", dataset)
        }
        options = choices
    }

    static func file(_ relativePath: String, in directory: URL) throws -> URL {
        guard ScanStore.safeRelativePath(relativePath) else { throw ScanExportError.invalid("The export source path is invalid.") }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let item = root.appendingPathComponent(relativePath).standardizedFileURL
        let resolved = item.resolvingSymlinksInPath()
        guard resolved == item, resolved.path.hasPrefix(root.path + "/"),
              try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ScanExportError.invalid("An original file needed for export is missing or has moved.")
        }
        return resolved
    }
}

enum ScanExporter {
    struct Progress: Sendable {
        let stage: String
        var fraction: Double? = nil
    }

    static func prepare(
        _ option: ScanExportOption, name: String, settings: ScanExportSettings,
        progress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async throws -> URL {
        let worker = Task.detached(priority: .userInitiated) {
            try run(option, name: name, settings: settings, progress: progress)
        }
        return try await withTaskCancellationHandler(operation: {
            try await worker.value
        }, onCancel: {
            worker.cancel()
        })
    }

    private static func run(
        _ option: ScanExportOption, name: String, settings: ScanExportSettings,
        progress: (Progress) -> Void
    ) throws -> URL {
        try ProcessingControl.checkpoint()
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("FormaInterchange", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        removeExpiredExports(in: root)
        let workspace = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: workspace, withIntermediateDirectories: false)
        let suffix: String
        let extensionName: String
        switch option.kind {
        case .archive:
            suffix = "-Sources"
            extensionName = "zip"
        case .original:
            extensionName = option.source.pathExtension.lowercased()
            suffix = extensionName == "zip" ? "-OBJ" : ""
        default:
            suffix = ""
            extensionName = option.kind.rawValue
        }
        let output = workspace.appendingPathComponent(filename(name) + suffix).appendingPathExtension(extensionName)
        var completed = false
        defer { if !completed { try? manager.removeItem(at: workspace) } }
        var lastPercent = -1
        func report(_ value: CooperativeFileIO.Progress, stage: String) {
            let fraction = value.totalBytes > 0 ? min(1, Double(value.completedBytes) / Double(value.totalBytes)) : 1
            let percent = Int(fraction * 100)
            guard percent != lastPercent else { return }
            lastPercent = percent
            progress(.init(stage: stage, fraction: fraction))
        }
        switch option.kind {
        case .glb, .stl, .ply:
            progress(.init(stage: "Reading geometry…"))
            let parts = try MeshInterchange.read(option.source, appearance: option.kind == .glb)
            progress(.init(stage: "Writing \(option.title)…"))
            switch option.kind {
            case .glb: try GLBExporter.write(parts, to: output)
            case .stl: try MeshInterchange.writeSTL(parts, to: output, settings: settings)
            default: try MeshInterchange.writePLY(parts, to: output, settings: settings)
            }
        case .xyz:
            try DepthCloudExporter.write(option.source, to: output, settings: settings, progress: progress)
        case .archive:
            progress(.init(stage: "Collecting original files…"))
            try CooperativeFileIO.archiveDirectory(option.source, to: output) { value in
                report(value, stage: "Packaging original files…")
            }
        case .dxf, .csv, .pdf:
            #if canImport(RoomPlan)
            progress(.init(stage: "Drawing the floor plan…"))
            try FloorPlanExport.read(option.source).write(option.kind, to: output)
            #else
            throw ScanExportError.invalid("Floor plan conversion is available on iPhone and iPad.")
            #endif
        case .original:
            // Copy-on-write keeps large originals cheap to rename on the same volume.
            if clonefile(option.source.path, output.path, UInt32(CLONE_NOFOLLOW)) != 0 {
                try CooperativeFileIO.copyFile(option.source, to: output) { value in
                    report(value, stage: "Preparing original file…")
                }
            }
        }
        try ProcessingControl.checkpoint()
        completed = true
        return output
    }

    private static func filename(_ name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.prefix(48).map { allowed.contains($0) ? $0 : "-" }))
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "-_")))
        return clean.isEmpty ? "Forma Scan" : clean
    }

    private static func removeExpiredExports(in root: URL) {
        let manager = FileManager.default
        let cutoff = Date.now.addingTimeInterval(-7 * 24 * 3600)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
        for folder in (try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys))) ?? [] {
            guard UUID(uuidString: folder.lastPathComponent) != nil,
                  let properties = try? folder.resourceValues(forKeys: keys),
                  properties.isDirectory == true, properties.isSymbolicLink != true,
                  let created = properties.creationDate, created < cutoff else { continue }
            try? manager.removeItem(at: folder)
        }
    }
}
