import SwiftUI
import RealityKit
import AppKit

/// Optional photographic reconstruction. Apple owns its stages and resource policy;
/// interruption is cancellation, not a cooperative in-memory pause.
@MainActor
final class DesktopPhotogrammetry: ObservableObject {
    @Published var detail = "raw"
    @Published var customPolygonCount = "10000000"
    @Published var customTextureDimension: Int = {
        if #available(macOS 15.0, *) { return 16384 }
        return 8192
    }()
    @Published var qualityOptions = PhotogrammetryQualityOptions(highSensitivity: true, objectMasking: false)
    @Published private(set) var state = "Ready"
    @Published private(set) var progress = 0.0
    @Published private(set) var notice = ""
    @Published private(set) var busy = false
    @Published private(set) var saved: ScanRecord?
    let job: DesktopJob
    let library: ScanStore
    private let directory: URL
    private let setBusy: (Bool) -> Void
    private let onSave: (ScanRecord) -> Void
    private var session: PhotogrammetrySession?
    private var monitor: Task<Void, Never>?
    private var interrupted = false
    private var preparationControl: ProcessingControl?

    init(job: DesktopJob, library: ScanStore, root: URL, setBusy: @escaping (Bool) -> Void, onSave: @escaping (ScanRecord) -> Void) {
        self.job = job; self.library = library; self.directory = root.appendingPathComponent("Photogrammetry/\(job.id.uuidString)")
        self.setBusy = setBusy; self.onSave = onSave
    }
    private var sessionKey: String {
        (detail == "custom" ? "custom-\(UInt(customPolygonCount) ?? 0)-t\(customTextureDimension)" : detail) + "-" + qualityOptions.checkpointKey
    }
    var checkpointDirectory: URL { directory.appendingPathComponent(sessionKey + "/checkpoints") }
    var hasCheckpointFiles: Bool { ((try? FileManager.default.contentsOfDirectory(atPath: checkpointDirectory.path)) ?? []).isEmpty == false }
    func start() {
        guard !busy, library.pendingCapture == nil, !library.isSaving else { notice = "Save the pending capture first."; return }
        guard PhotogrammetrySession.isSupported else { notice = "Apple's photogrammetry engine does not support this Mac."; return }
        let quality: PhotogrammetrySession.Request.Detail
        var polygonCount: UInt?
        switch detail {
        case "raw": quality = .raw
        case "full": quality = .full
        case "medium": quality = .medium
        case "reduced": quality = .reduced
        case "custom":
            guard let count = UInt(customPolygonCount), count > 0 else {
                notice = "Enter a positive number of polygons for custom reconstruction."; return
            }
            guard [2048, 4096, 8192, 16384].contains(customTextureDimension) else { notice = "Select a valid texture dimension."; return }
            guard #available(macOS 14.0, *) else { notice = "Custom detail requires macOS 14 or later."; return }
            if customTextureDimension == 16384 {
                guard #available(macOS 15.0, *) else { notice = "16K requires macOS 15 or later."; return }
            }
            quality = .custom; polygonCount = count
        default: notice = "Select a valid reconstruction detail."; return
        }
        let selectedOptions = qualityOptions
        let selectedDetail = detail
        let selectedTextureDimension = customTextureDimension
        let selectedCheckpointDirectory = checkpointDirectory
        let dataset = URL(fileURLWithPath: job.sourcePath).appendingPathComponent("dataset")
        busy = true; setBusy(true); interrupted = false; progress = 0; state = "Preparing Photogrammetry \(detail)"; notice = ""
        let sessionDirectory = directory.appendingPathComponent(sessionKey)
        let output = sessionDirectory.appendingPathComponent("Modelo-\(UUID().uuidString).usdz")
        let preparationControl = ProcessingControl(); self.preparationControl = preparationControl
        monitor = Task {
          defer { self.preparationControl = nil; self.session = nil; self.monitor = nil; busy = false; setBusy(false) }
          do {
            let prepared = try await Task.detached(priority: .userInitiated) { [weak self] in
                try ProcessingControl.withControl(preparationControl) {
                    try DesktopPhotogrammetryInput.prepare(dataset: dataset, sessionDirectory: sessionDirectory) { fraction in
                        Task { @MainActor in self?.progress = fraction; self?.state = "Preparing original photographs of the manifest" }
                    }
                }
            }.value
            try preparationControl.checkpoint()
            guard !interrupted else { throw CancellationError() }
            progress = 0
            try FileManager.default.createDirectory(at: selectedCheckpointDirectory, withIntermediateDirectories: true)
            var configuration = hasCheckpointFiles ? PhotogrammetrySession.Configuration(checkpointDirectory: selectedCheckpointDirectory) : .init()
            configuration.checkpointDirectory = selectedCheckpointDirectory
            selectedOptions.apply(to: &configuration)
            if #available(macOS 15.0, *) { configuration.ignoreBoundingBox = true }
            if #available(macOS 14.0, *), let polygonCount {
                configuration.customDetailSpecification.maximumPolygonCount = polygonCount
                switch selectedTextureDimension {
                case 2048: configuration.customDetailSpecification.maximumTextureDimension = .twoK
                case 4096: configuration.customDetailSpecification.maximumTextureDimension = .fourK
                case 8192: configuration.customDetailSpecification.maximumTextureDimension = .eightK
                default:
                    if #available(macOS 15.0, *) { configuration.customDetailSpecification.maximumTextureDimension = .sixteenK }
                }
                configuration.customDetailSpecification.textureFormat = .png
                configuration.customDetailSpecification.outputTextureMaps = [.diffuseColor, .normal]
            }
            let session = try PhotogrammetrySession(input: prepared.directory, configuration: configuration)
            self.session = session
                var completedURL: URL?
                var calibrationURLs: [URL] = []
                var skipped = 0
                var downsampled = false
                do {
                    // Preserve Apple's scene/camera solution in the same CRS as
                    // this model. Reusing ARKit poses here would mix two frames.
                    try session.process(requests: [.poses, .pointCloud, .bounds, .modelFile(url: output, detail: quality)])
                    for try await event in session.outputs {
                        switch event {
                        case .requestProgress(let request, let fraction):
                            if case .modelFile = request, fraction.isFinite {
                                progress = fraction; state = "Rebuilding photographs · \(detail)"
                            }
                        case .inputComplete: state = "Photographs read; aligning and reconstructing"
                        case .requestComplete(_, let result):
                            switch result {
                            case .modelFile(let url): completedURL = url
                            case .poses(let poses):
                                let url = sessionDirectory.appendingPathComponent("calibracion-fotogrametrica.json")
                                try DesktopPhotogrammetryCalibration.writePoses(poses, items: prepared.items, to: url)
                                calibrationURLs.append(url)
                            case .pointCloud(let cloud):
                                let url = sessionDirectory.appendingPathComponent("puntos-fotogrametricos.ply")
                                try DesktopPhotogrammetryCalibration.writePointCloud(cloud, to: url)
                                calibrationURLs.append(url)
                            case .bounds(let bounds):
                                let url = sessionDirectory.appendingPathComponent("limites-fotogrametricos.json")
                                try DesktopPhotogrammetryCalibration.writeBounds(bounds, to: url)
                                calibrationURLs.append(url)
                            case .modelEntity: break
                            @unknown default: break
                            }
                        case .invalidSample, .skippedSample:
                            skipped += 1; notice = "Apple omitted \(skipped) photographs. The originals remain intact."
                        case .automaticDownsampling:
                            downsampled = true; notice = "The Apple engine has reduced images to fit your resources. Original source files do not change."
                        case .processingCancelled:
                            state = "Interrupted"
                            notice = hasCheckpointFiles ? "There are engine checkpoint files. Retrying offers them to Apple; the engine decides which work can be reused." : "Retrying starts the reconstruction from the photographs."
                            return
                        case .requestError(_, let error): throw error
                        case .processingComplete:
                            guard !interrupted, let url = completedURL, try HybridTransfer.size(url) > 0 else {
                                throw RGBDDatasetError.invalid("The engine ended without a usable photographic model.")
                            }
                            state = "Saving standalone photo result"
                            let geometryCounts = try await Task.detached(priority: .userInitiated) {
                                try DesktopPhotogrammetryCalibration.geometryCounts(url)
                            }.value
                            let originalMesh = URL(fileURLWithPath: job.sourcePath).appendingPathComponent("malla-original.json")
                            let reconstructionNote: String = "Local photo reconstruction on Mac with Apple PhotogrammetrySession, detail \(selectedDetail) , \(selectedOptions.summary) . Use exclusively \(prepared.items.count) photos of the manifest, with names sorted by time. Keep estimated cameras and point cloud in the photogrammetric coordinate system, without mixing them with ARKit. Do not use this LiDAR mesh as geometry or demonstrate greater precision; its scale is not aligned or validated against LiDAR. Photos omitted by Apple: \(skipped) ."
                            let downsamplingNote: String = downsampled ? " The engine reported automatic reduction of images; originals intact." : ""
                            var reconstructionStatistics: [String: Double] = selectedOptions.statistics
                            reconstructionStatistics["photogrammetricReconstruction"] = 1
                            reconstructionStatistics["photogrammetryManifestPhotos"] = Double(prepared.items.count)
                            reconstructionStatistics["appleSkippedPhotos"] = Double(skipped)
                            reconstructionStatistics["appleAutomaticDownsampling"] = downsampled ? 1 : 0
                            reconstructionStatistics["photogrammetryCalibrationFiles"] = Double(calibrationURLs.count)
                            reconstructionStatistics["photogrammetryRequestedTextureDimension"] = polygonCount == nil ? 0 : Double(selectedTextureDimension)
                            reconstructionStatistics["photogrammetryRequestedPolygonCount"] = polygonCount.map { Double($0) } ?? 0
                            reconstructionStatistics["photogrammetryDetailLevel"] = Double(quality.rawValue)
                            reconstructionStatistics["photogrammetryEffectiveVertexCount"] = Double(geometryCounts.vertexCount)
                            reconstructionStatistics["photogrammetryEffectiveTriangleCount"] = Double(geometryCounts.faceCount)
                            let auxiliaryURLs: [URL] = [originalMesh, sessionDirectory.appendingPathComponent("input-order.json")] + calibrationURLs
                            let result = CaptureResult(mesh: nil, modelURL: url,
                                auxiliaryURLs: auxiliaryURLs, mode: .object, duration: job.duration,
                                note: reconstructionNote + downsamplingNote,
                                cleanupDirectory: sessionDirectory, captureDatasetURL: dataset,
                                statistics: reconstructionStatistics, modelGeometryCounts: geometryCounts)
                            if let record = await library.save(result) {
                                saved = record; onSave(record); state = "Completed"; progress = 1
                                try? FileManager.default.removeItem(at: sessionDirectory)
                            } else { state = "Save Pending"; notice = library.error ?? "Result and sources preserved to try again." }
                            return
                        default: break
                        }
                    }
                    throw RGBDDatasetError.invalid("The session ended without confirming an outcome.")
                } catch { state = interrupted ? "Interrupted" : "Error"; notice = error.localizedDescription + " The photographs and checkpoints are preserved." }
          } catch { state = interrupted ? "Interrupted" : "Error"; notice = error.localizedDescription + " Original sources preserved." }
        }
    }
    func interrupt() {
        guard busy else { return }
        if library.isSaving { library.cancelSaving(); return }
        interrupted = true; state = "Interrupting Apple Engine"; preparationControl?.cancel(); session?.cancel()
    }
    func retrySave() {
        guard let result = library.pendingCapture else { return }
        Task {
            if let record = await library.save(result) {
                saved = record; onSave(record); state = "Completed"; progress = 1
                if let owned = result.cleanupDirectory, owned.path.hasPrefix(directory.path + "/") { try? FileManager.default.removeItem(at: owned) }
            } else { notice = library.error ?? "Could not be saved." }
        }
    }
}

struct DesktopPhotogrammetryView: View {
    @StateObject var controller: DesktopPhotogrammetry
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Photogrammetry on Your Mac").font(.title)
            Text("Create another model from all the photos, with the Apple local engine. Adjust the matching search, object isolation and output budget. It is not trimmed by an object box. The result of a room depends on your photos; this option does not guarantee an improvement.")
                .foregroundStyle(.secondary)
            Picker("Engine Details", selection: $controller.detail) {
                Text("Reduced · compacto").tag("reduced")
                Text("Medium").tag("medium")
                Text("Full · full detail").tag("full")
                Text("Raw · dense reconstruction").tag("raw")
                Text("Custom · output limits").tag("custom")
            }.disabled(controller.busy)
            if controller.detail == "custom" {
                TextField("Maximum triangles", text: $controller.customPolygonCount).disabled(controller.busy)
                Picker("Maximum texture dimension", selection: $controller.customTextureDimension) {
                    Text("2K").tag(2048); Text("4K").tag(4096); Text("8K").tag(8192)
                    if #available(macOS 15.0, *) { Text("16K").tag(16384) }
                }.disabled(controller.busy)
                Text("It is a maximum editable: Apple can generate fewer triangles. Texture limits its dimension, not geometric accuracy. More triangles do not demonstrate more precision; the result is saved as another capture.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("High sensitivity to photo details", isOn: $controller.qualityOptions.highSensitivity).disabled(controller.busy)
            Toggle("Isolating object by mask", isOn: $controller.qualityOptions.objectMasking).disabled(controller.busy)
            Toggle("Pictures in Capture Sequence", isOn: $controller.qualityOptions.sequentialOrdering).disabled(controller.busy)
            Text("High sensitivity can help with poorly textured surfaces and requires more resources. The mask excludes the background; unplug it to rebuild a room. Use sequence when neighboring photos overlap.").font(.caption).foregroundStyle(.secondary)
            Text("There is no quota of Forma photos. Apple applies the limits and resources of your engine; any omissions or reductions that report will appear here. Originals are not modified.").font(.caption).foregroundStyle(.secondary)
            Text(controller.state).font(.headline)
            ProgressView(value: controller.progress)
            if !controller.notice.isEmpty { Text(controller.notice).textSelection(.enabled) }
            Text("Interrupt canceling Apple session. Sources and checkpoints are still available; it is not presented as a cooperative pause nor is it guaranteed to resume at the same point.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if controller.busy { Button("Interrupt and conserve source files") { controller.interrupt() } }
                else if controller.state == "Save Pending" { Button("Retry Save") { controller.retrySave() } }
                else if controller.saved == nil { Button(controller.hasCheckpointFiles ? "Retry with checkpoint available" : "Rebuild locally") { controller.start() } }
                Spacer()
                Button("Close") { dismiss() }.disabled(controller.busy)
            }
        }.padding(28).frame(width: 680).interactiveDismissDisabled(controller.busy)
    }
}
