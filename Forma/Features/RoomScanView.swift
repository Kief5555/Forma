import SwiftUI
import RoomPlan
import AVFoundation
import UIKit
import simd
import SceneKit

struct RoomScanView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var controller: RoomScanController
    @State private var showingSettings = false

    init(onComplete: @escaping (CaptureResult) -> Void) {
        _controller = StateObject(wrappedValue: RoomScanController(onComplete: onComplete))
    }

    var body: some View {
        CaptureCanvas(title: "Floor Plan", close: { controller.teardown(); dismiss() }) {
            if controller.cameraAvailable { RoomCaptureSurface(controller: controller) }
            if controller.phase == .review, let scene = controller.reviewScene {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            }
        } tools: {
            if controller.phase == .scanning || controller.phase == .review {
                CaptureSettingsButton { showingSettings = true }
            }
        } controls: {
            CapturePrompt(title: controller.phase.title, guidance: controller.message)
            switch controller.phase {
            case .preparing, .processing, .saving:
                ProgressView()
            case .scanning:
                PrimaryButton(title: "Review Floor Plan", symbol: "stop.circle") { controller.finishCapture() }
            case .review:
                PrimaryButton(title: "Save Floor Plan", symbol: "square.and.arrow.down") { controller.save() }
                Button("Rescan") { controller.restart() }
                    .buttonStyle(.glass).controlSize(.large)
            case .failed:
                if controller.permissionDenied {
                    PrimaryButton(title: "Open Camera Settings", symbol: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                } else if controller.cameraAvailable {
                    PrimaryButton(title: "Rescan", symbol: "arrow.clockwise") { controller.restart() }
                }
            }
        }
        .tint(FormaStyle.accent)
        .task { await controller.prepare() }
        .onDisappear { controller.teardown() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { controller.background() }
        }
        .sheet(isPresented: $showingSettings) {
            CaptureSettingsSheet {
                if controller.phase == .scanning {
                    Section {
                        Toggle("Refine Detected Objects", isOn: $controller.beautifyObjects)
                            .accessibilityIdentifier("roomBeautifyObjects")
                    } footer: {
                        Text("Adjusts the shape of detected furniture.")
                    }
                }
                Section("Detected Surfaces") {
                    LabeledContent("Walls", value: controller.wallCount.formatted())
                    LabeledContent("Doors", value: controller.doorCount.formatted())
                    LabeledContent("Windows", value: controller.windowCount.formatted())
                    LabeledContent("Duration", value: controller.elapsedText)
                }
            }
        }
    }
}

private struct RoomCaptureSurface: UIViewRepresentable {
    let controller: RoomScanController

    func makeUIView(context: Context) -> RoomCaptureView {
        let view = RoomCaptureView(frame: .zero)
        view.isModelEnabled = true
        controller.attach(view)
        return view
    }

    func updateUIView(_ uiView: RoomCaptureView, context: Context) {}

    static func dismantleUIView(_ uiView: RoomCaptureView, coordinator: ()) {
        uiView.delegate = nil
        uiView.captureSession.delegate = nil
        uiView.captureSession.stop(pauseARSession: true)
        uiView.captureSession.arSession.pause()
    }
}

@MainActor
private final class RoomScanController: ObservableObject {
    enum Phase {
        case preparing, scanning, processing, review, saving, failed
        var title: String {
            switch self {
            case .preparing: return "Preparing Camera"
            case .scanning: return "Scanning"
            case .processing: return "Building Floor Plan"
            case .review: return "Review the Floor Plan"
            case .saving: return "Saving Files"
            case .failed: return "Couldn’t Create the Floor Plan"
            }
        }
    }

    @Published var phase: Phase = .preparing
    @Published var message = ""
    @Published var cameraAvailable = false
    @Published var permissionDenied = false
    @Published var wallCount = 0
    @Published var doorCount = 0
    @Published var windowCount = 0
    @Published var beautifyObjects = true
    @Published private(set) var reviewScene: SCNScene?
    private var sourceData: CapturedRoomData?
    private var appliedBeautifyObjects = true
    private var previewDirectory: URL?
    private var buildTask: Task<Void, Never>?
    private weak var captureView: RoomCaptureView?
    private var delegate: RoomScanDelegate?
    private var room: CapturedRoom?
    private var startedAt: Date?
    private var duration: TimeInterval = 0
    private var isVisible = true
    private var didPrepare = false
    private var onComplete: (CaptureResult) -> Void

    init(onComplete: @escaping (CaptureResult) -> Void) { self.onComplete = onComplete }

    var elapsedText: String {
        let elapsed = phase == .scanning ? Date().timeIntervalSince(startedAt ?? .now) : duration
        let seconds = max(0, Int(elapsed))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    func prepare() async {
        guard !didPrepare else { return }
        didPrepare = true
        #if targetEnvironment(simulator)
        fail("RoomPlan needs a physical iPhone or iPad with LiDAR. The simulator does not capture rooms.")
        return
        #else
        guard RoomCaptureSession.isSupported else {
            fail("This device does not support RoomPlan. An iPhone or iPad compatible with LiDAR is required.")
            return
        }
        let authorized: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: authorized = true
        case .notDetermined: authorized = await AVCaptureDevice.requestAccess(for: .video)
        default: authorized = false
        }
        guard isVisible else { return }
        guard authorized else {
            permissionDenied = true
            fail("Enable camera access in Settings to capture the room.")
            return
        }
        guard UIApplication.shared.applicationState != .background else {
            didPrepare = false
            fail("Reopen the floor plan scanner while Forma is in the foreground.")
            return
        }
        cameraAvailable = true
        #endif
    }

    func attach(_ view: RoomCaptureView) {
        captureView = view
        // Defer state changes until SwiftUI has installed the UIKit view.
        Task { @MainActor [weak self] in self?.restart() }
    }

    func restart() {
        guard isVisible, let captureView,
              UIApplication.shared.applicationState != .background else { return }
        delegate?.setProcessingEnabled(false)
        captureView.delegate = nil
        captureView.captureSession.delegate = nil
        captureView.captureSession.stop(pauseARSession: true)
        let bridge = RoomScanDelegate(owner: self)
        delegate = bridge
        captureView.delegate = bridge
        captureView.captureSession.delegate = bridge
        buildTask?.cancel(); buildTask = nil
        clearPreview()
        room = nil; sourceData = nil
        wallCount = 0; doorCount = 0; windowCount = 0
        startedAt = .now
        duration = 0
        phase = .scanning
        message = "Walk slowly along the walls."
        delegate?.setProcessingEnabled(true)
        var configuration = RoomCaptureSession.Configuration()
        configuration.isCoachingEnabled = true
        captureView.captureSession.run(configuration: configuration)
    }

    func finishCapture() {
        guard phase == .scanning, let captureView else { return }
        duration = Date().timeIntervalSince(startedAt ?? .now)
        phase = .processing
        message = "Keep Forma open while it builds the plan."
        captureView.captureSession.stop(pauseARSession: true)
        captureView.captureSession.arSession.pause()
    }

    func background() {
        if phase == .scanning {
            finishCapture()
            message = "Review what you captured."
        }
        captureView?.captureSession.arSession.pause()
    }

    func teardown() {
        isVisible = false
        buildTask?.cancel(); buildTask = nil
        clearPreview()
        delegate?.setProcessingEnabled(false)
        captureView?.delegate = nil
        captureView?.captureSession.delegate = nil
        captureView?.captureSession.stop(pauseARSession: true)
        captureView?.captureSession.arSession.pause()
    }

    func update(_ room: CapturedRoom) {
        guard isVisible, phase == .scanning else { return }
        wallCount = room.walls.count
        doorCount = room.doors.count
        windowCount = room.windows.count
    }

    func instruction(_ instruction: RoomCaptureSession.Instruction) {
        guard isVisible, phase == .scanning else { return }
        switch instruction {
        case .moveCloseToWall: message = "Move closer to the wall."
        case .moveAwayFromWall: message = "Step back from the wall."
        case .slowDown: message = "Move more slowly."
        case .turnOnLight: message = "Add more light."
        case .lowTexture: message = "Aim at a textured area."
        case .normal: message = "Keep following the walls."
        @unknown default: message = "Follow the capture prompts."
        }
    }

    func sessionEnded(data: CapturedRoomData, errorDescription: String?) {
        guard isVisible, phase == .scanning || phase == .processing else { return }
        if let errorDescription { fail(errorDescription); return }
        guard sourceData == nil else { return }
        sourceData = data
        captureView?.captureSession.arSession.pause()
        duration = duration > 0 ? duration : Date().timeIntervalSince(startedAt ?? .now)
        phase = .processing
        appliedBeautifyObjects = beautifyObjects
        let refine = appliedBeautifyObjects
        message = refine ? "RoomPlan is refining the detected objects." : "RoomPlan is rebuilding without refining objects."
        buildTask = Task { [weak self] in
            do {
                let builder = RoomBuilder(options: refine ? [.beautifyObjects] : [])
                let room = try await builder.capturedRoom(from: data)
                try Task.checkCancellation()
                guard let self, self.isVisible else { return }
                guard !room.walls.isEmpty else {
                    self.fail("Not enough walls were detected. Repeat the route with more light and slow movement.")
                    return
                }
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Forma-Room-Review-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                self.previewDirectory = folder
                let model = folder.appendingPathComponent("review.usdz")
                try room.export(to: model, exportOptions: .parametric)
                self.reviewScene = try SCNScene(url: model)
                self.room = room
                self.wallCount = room.walls.count
                self.doorCount = room.doors.count
                self.windowCount = room.windows.count
                self.phase = .review
                self.message = "Review the detected layout before saving."
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.isVisible else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    private func clearPreview() {
        reviewScene = nil
        if let previewDirectory { try? FileManager.default.removeItem(at: previewDirectory) }
        previewDirectory = nil
    }

    func save() {
        guard phase == .review, let room, let sourceData else { return }
        phase = .saving
        message = "Creating the model and portable files on this device."
        let duration = self.duration
        let refined = appliedBeautifyObjects
        Task { [weak self] in
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try RoomScanFiles.export(room, sourceData: sourceData, beautifyObjects: refined, duration: duration)
                }.value
                guard let self, self.isVisible else { return }
                self.onComplete(result)
            } catch {
                guard let self, self.isVisible else { return }
                self.phase = .review
                self.message = "It wasn't saved: \(error.localizedDescription) . You can try it again."
            }
        }
    }

    private func fail(_ description: String) {
        delegate?.setProcessingEnabled(false)
        phase = .failed
        message = description
        captureView?.captureSession.arSession.pause()
    }
}

/// RoomPlan can deliver delegate callbacks outside the UI actor. Only its synchronous
/// decision uses a lock; every UI mutation is explicitly delivered to the main actor.
@objc(FormaRoomScanDelegate)
private final class RoomScanDelegate: NSObject, RoomCaptureViewDelegate, RoomCaptureSessionDelegate {
    private weak var owner: RoomScanController?
    private let lock = NSLock()
    private var processingEnabled = false

    init(owner: RoomScanController) { self.owner = owner; super.init() }
    required init?(coder: NSCoder) { return nil }
    func encode(with coder: NSCoder) {}

    func setProcessingEnabled(_ enabled: Bool) {
        lock.lock(); processingEnabled = enabled; lock.unlock()
    }

    private var isEnabled: Bool {
        lock.lock(); defer { lock.unlock() }
        return processingEnabled
    }

    func captureView(shouldPresent roomDataForProcessing: CapturedRoomData, error: Error?) -> Bool {
        // The app builds and previews the chosen refinement itself from didEnd's source.
        false
    }

    func captureView(didPresent processedResult: CapturedRoom, error: Error?) {}

    func captureSession(_ session: RoomCaptureSession, didUpdate room: CapturedRoom) {
        Task { @MainActor [weak self, weak owner] in
            guard self?.isEnabled == true else { return }
            owner?.update(room)
        }
    }

    func captureSession(_ session: RoomCaptureSession, didProvide instruction: RoomCaptureSession.Instruction) {
        Task { @MainActor [weak self, weak owner] in
            guard self?.isEnabled == true else { return }
            owner?.instruction(instruction)
        }
    }

    func captureSession(_ session: RoomCaptureSession, didEndWith data: CapturedRoomData, error: Error?) {
        let description = error?.localizedDescription
        Task { @MainActor [weak self, weak owner] in
            guard self?.isEnabled == true else { return }
            owner?.sessionEnded(data: data, errorDescription: description)
        }
    }
}

private enum RoomScanFiles {
    struct Report: Encodable {
        let schemaVersion = 2
        let capturedAt: Date
        let source = "Apple RoomPlan"
        let units = "meters"
        let objectRefinement: String
        let sourceDataFile = "roomplan-source.json"
        let resolutionControl = "RoomPlan exposes parametric surfaces, not voxel or triangle resolution."
        let durationSeconds: TimeInterval
        let wallCount: Int
        let doorCount: Int
        let windowCount: Int
        let openingCount: Int
        let objectCount: Int
        let curvedWallsOmittedFromSVG: Int
        let floorAreaSquareMeters: Double? = nil
        let note = "Structure estimated by RoomPlan. The SVG projection shows segments of flat walls detected on X/Z, with length declared by RoomPlan. It does not calculate living area or certify precision."
    }

    static func export(_ room: CapturedRoom, sourceData: CapturedRoomData, beautifyObjects: Bool, duration: TimeInterval) throws -> CaptureResult {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Forma-Room-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let modelURL = folder.appendingPathComponent("habitacion.usdz")
            try room.export(to: modelURL, exportOptions: .parametric)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let dataURL = folder.appendingPathComponent("roomplan.json")
            try encoder.encode(room).write(to: dataURL, options: .atomic)
            let reportURL = folder.appendingPathComponent("informe.json")
            let sourceURL = folder.appendingPathComponent("roomplan-source.json")
            try encoder.encode(sourceData).write(to: sourceURL, options: .atomic)
            let report = Report(capturedAt: .now, objectRefinement: beautifyObjects ? "beautifyObjects" : "none", durationSeconds: duration,
                                wallCount: room.walls.count, doorCount: room.doors.count,
                                windowCount: room.windows.count, openingCount: room.openings.count,
                                objectCount: room.objects.count,
                                curvedWallsOmittedFromSVG: room.walls.filter { $0.curve != nil }.count)
            try encoder.encode(report).write(to: reportURL, options: .atomic)
            var auxiliaryURLs = [dataURL, sourceURL, reportURL]
            if let svg = projectionSVG(room) {
                let svgURL = folder.appendingPathComponent("proyeccion-muros.svg")
                try svg.write(to: svgURL, atomically: true, encoding: .utf8)
                auxiliaryURLs.append(svgURL)
            }
            var result = CaptureResult(mesh: nil, modelURL: modelURL, auxiliaryURLs: auxiliaryURLs,
                                       mode: .room, duration: duration,
                                       note: "RoomLocal plan. Walls: \(room.walls.count), doors: \(room.doors.count) , windows: \(room.windows.count) . USDZ parametric and JSON version of the chosen version; source data RoomPlan preserved. Refined objects: \(beautifyObjects ? "Yes" : "no") . Estimated dimensions; SVG flat walls without area calculation.")
            result.cleanupDirectory = folder
            return result
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    private static func projectionSVG(_ room: CapturedRoom) -> String? {
        struct Segment { let a: SIMD2<Float>; let b: SIMD2<Float>; let length: Float }
        let segments: [Segment] = room.walls.compactMap { wall in
            guard wall.curve == nil, wall.dimensions.x.isFinite, wall.dimensions.x > 0 else { return nil }
            let a = wall.transform * SIMD4<Float>(-wall.dimensions.x / 2, 0, 0, 1)
            let b = wall.transform * SIMD4<Float>(wall.dimensions.x / 2, 0, 0, 1)
            guard a.x.isFinite, a.z.isFinite, b.x.isFinite, b.z.isFinite else { return nil }
            return Segment(a: SIMD2(a.x, -a.z), b: SIMD2(b.x, -b.z), length: wall.dimensions.x)
        }
        guard let first = segments.first else { return nil }
        var low = first.a, high = first.a
        for segment in segments {
            low = simd_min(low, simd_min(segment.a, segment.b))
            high = simd_max(high, simd_max(segment.a, segment.b))
        }
        let margin: Float = 0.8
        let width = max(high.x - low.x, 0.1) + margin * 2
        let height = max(high.y - low.y, 0.1) + margin * 2
        func number(_ value: Float) -> String {
            String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        let lines = segments.map { segment in
            let mid = (segment.a + segment.b) * 0.5
            return """
            <line x1="\(number(segment.a.x))" y1="\(number(segment.a.y))" x2="\(number(segment.b.x))" y2="\(number(segment.b.y))" stroke="#151719" stroke-width="0.055" stroke-linecap="round"/>
            <text x="\(number(mid.x))" y="\(number(mid.y - 0.09))" text-anchor="middle" font-family="sans-serif" font-size="0.14" fill="#b33d19">\(String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), segment.length)) m</text>
            """
        }.joined(separator: "\n")
        return """
        <svg xmlns="http://www.w3.org/2000/svg" width="1000" height="1000" viewBox="\(number(low.x - margin)) \(number(low.y - margin)) \(number(width)) \(number(height))">
        <title>Forma · Detected Walls</title>
        <desc>RoomPlan X/Z coordinates in meters, with Z flipped for display. Includes flat walls. Dimensions are estimates. Use the RoomPlan model for the full room layout.</desc>
        <rect x="\(number(low.x - margin))" y="\(number(low.y - margin))" width="\(number(width))" height="\(number(height))" fill="#fffdf7"/>
        \(lines)
        <text x="\(number(low.x - margin + 0.1))" y="\(number(high.y + margin - 0.12))" font-family="sans-serif" font-size="0.12" fill="#666">RoomPlan · Detected Walls · Estimated Dimensions</text>
        </svg>
        """
    }
}
