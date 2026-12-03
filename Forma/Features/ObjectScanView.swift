import SwiftUI
import RealityKit
import AVFoundation
import Observation
import UIKit

struct ObjectCaptureFlow: View {
    let onComplete: (CaptureResult) -> Void
    @State private var frames: ObjectFrameCapture?
    @State private var guidedPhotos = false

    var body: some View {
        if frames != nil || guidedPhotos {
            ObjectScanView(onComplete: onComplete, frameCapture: frames)
        } else {
            LiDARCaptureView(onObjectFrames: { frames = $0 }, onGuidedPhotos: { guidedPhotos = true })
        }
    }
}

/// Object Capture acquires the photographs; PhotogrammetrySession reconstructs them on this device.
@MainActor
struct ObjectScanView: View {
    var onComplete: (CaptureResult) -> Void
    var frameCapture: ObjectFrameCapture? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var scanner = ObjectScanner()
    @State private var showsFlipInstructions = false
    @State private var showingSettings = false

    var body: some View {
        CaptureCanvas(title: "Object", close: { scanner.stop(); dismiss() }) {
            if let session = scanner.captureSession, scanner.phase == .capture {
                ObjectCaptureView(session: session)
            }
        } tools: {
            if scanner.phase == .capture || scanner.phase == .processingPaused {
                if let count = scanner.captureSession?.numberOfShotsTaken, count > 0 {
                    Text("\(count)").font(.caption.monospacedDigit())
                        .accessibilityLabel("\(count) photos")
                }
                CaptureSettingsButton { showingSettings = true }
                    .disabled(scanner.isCancelling)
            }
        } controls: {
            CapturePrompt(title: scanner.title, guidance: scanner.captureFeedback ?? scanner.notice ?? scanner.instructions)
            switch scanner.phase {
            case .preparing: ProgressView()
            case .processing: ProgressView(scanner.processingStage, value: scanner.progress)
            default: EmptyView()
            }
            actionButtons
        }
        .tint(FormaStyle.accent)
        .task { await scanner.start(frameCapture: frameCapture) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { scanner.enteredBackground() }
            if phase == .active { scanner.becameActive() }
        }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)) { _ in
            scanner.thermalStateChanged()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            scanner.receivedMemoryWarning()
        }
        .onDisappear { scanner.stop() }
        .sheet(isPresented: $showingSettings) {
            CaptureSettingsSheet {
                Section {
                    Toggle("High Sensitivity", isOn: $scanner.qualityOptions.highSensitivity)
                    Toggle("Remove Background", isOn: $scanner.qualityOptions.objectMasking)
                    Toggle("Use Capture Order", isOn: $scanner.qualityOptions.sequentialOrdering)
                } footer: {
                    Text("High sensitivity can help match fine details and takes longer. Mac processing offers more detail options.")
                }
            }
        }
        .alert("Capture the Other Side", isPresented: $showsFlipInstructions) {
            Button("Object Flipped") { scanner.beginFlippedPass() }
            Button("Cancel", role: .cancel) { scanner.cancelFlip() }
        } message: {
            Text("Turn the object over and frame it again. Keep it steady.")
        }
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch scanner.phase {
        case .capture:
            captureButtons
        case .ready:
            PrimaryButton(title: "Save Model", symbol: "square.and.arrow.down") {
                guard let result = scanner.takeResult() else { return }
                onComplete(result)
                dismiss()
            }
        case .processing:
            Button("Pause") { scanner.pauseProcessing(reason: "You can resume with the same photos.") }
                .buttonStyle(.glass).controlSize(.large)
        case .processingPaused:
            PrimaryButton(title: scanner.isCancelling ? "Pausing…" : "Resume", symbol: "play.fill") {
                scanner.resumeProcessing()
            }
            .disabled(scanner.isCancelling)
        case .failure:
            if scanner.permissionDenied {
                PrimaryButton(title: "Open Camera Settings", symbol: "gear") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
            }
            Button("Try Again") { Task { await scanner.restart(frameCapture: frameCapture) } }
                .buttonStyle(.glass).controlSize(.large)
        case .unsupported, .preparing:
            EmptyView()
        }
    }

    @ViewBuilder
    private var captureButtons: some View {
        if let session = scanner.captureSession {
            switch session.state {
            case .ready:
                PrimaryButton(title: "Detect Object", symbol: "viewfinder") { scanner.detectObject() }
            case .detecting:
                PrimaryButton(title: "Start Capture", symbol: "record.circle") { scanner.startCapturing() }
                Button("Reframe") { scanner.resetDetection() }
                    .buttonStyle(.glass).controlSize(.large)
            case .capturing:
                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        captureTool(session.isPaused ? "Resume" : "Pause", symbol: session.isPaused ? "play.fill" : "pause.fill") {
                            scanner.toggleCapturePause()
                        }
                        captureTool("Take Photo", symbol: "camera") { session.requestImageCapture() }
                            .disabled(!session.canRequestImageCapture || session.isPaused)
                        if session.userCompletedScanPass {
                            Menu {
                                Button("Add Another Pass", systemImage: "repeat") { scanner.beginAnotherPass() }
                                Button("Capture the Other Side", systemImage: "arrow.triangle.2.circlepath") {
                                    if scanner.prepareFlip() { showsFlipInstructions = true }
                                }
                                .disabled(session.feedback.contains(.objectNotFlippable))
                            } label: {
                                Image(systemName: "ellipsis").frame(width: 44, height: 44)
                            }
                            .buttonStyle(.glass).buttonBorderShape(.circle).tint(.white)
                            .accessibilityLabel("More Capture Options")
                        }
                    }
                }
                PrimaryButton(title: "Create Model", symbol: "cube") { scanner.finishCapturing() }
                    .disabled(session.numberOfShotsTaken == 0)
            case .initializing, .finishing:
                ProgressView()
            case .completed, .failed:
                EmptyView()
            @unknown default:
                EmptyView()
            }
        }
    }

    private func captureTool(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 44, height: 44)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).tint(.white)
        .accessibilityLabel(title)
    }
}

@MainActor
@Observable
private final class ObjectScanner {
    enum Phase { case preparing, capture, processing, processingPaused, ready, unsupported, failure }

    var phase: Phase = .preparing
    var captureSession: ObjectCaptureSession?
    var progress = 0.0
    var processingStage = "Preparing Images"
    var notice: String?
    var permissionDenied = false
    private(set) var memoryWarningCount = 0
    private(set) var thermalState = ProcessInfo.processInfo.thermalState
    var isCancelling = false
    var qualityOptions = PhotogrammetryQualityOptions()
    private var effectiveQualityOptions = PhotogrammetryQualityOptions()
    private var automaticDownsampling = false
    private var modelGeometryCounts: ModelGeometryCounts?

    @ObservationIgnored private var workspace: URL?
    @ObservationIgnored private var videoSource: ObjectFrameCapture?
    @ObservationIgnored private var imagesDirectory: URL?
    @ObservationIgnored private var checkpointDirectory: URL?
    @ObservationIgnored private var reconstructedURL: URL?
    @ObservationIgnored private var reconstruction: PhotogrammetrySession?
    @ObservationIgnored private var captureMonitor: Task<Void, Never>?
    @ObservationIgnored private var processingMonitor: Task<Void, Never>?
    @ObservationIgnored private var startedAt = Date()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var stopped = false
    @ObservationIgnored private var handedOff = false
    @ObservationIgnored private var isActive = true
    @ObservationIgnored private var pendingFlip = false
    @ObservationIgnored private var backgroundPausedCapture = false
    @ObservationIgnored private var manuallyPausedCapture = false
    @ObservationIgnored private var resumeProcessingWhenActive = false
    @ObservationIgnored private var capturedShots = 0
    @ObservationIgnored private var skippedShots = 0
    @ObservationIgnored private var failureMessage = ""

    var title: String {
        switch phase {
        case .preparing: return "Preparing Camera"
        case .capture:
            guard let session = captureSession else { return "Object Capture" }
            if session.isPaused { return "Capture Paused" }
            switch session.state {
            case .initializing: return "Preparing Camera"
            case .ready: return "Frame the Object"
            case .detecting: return "Check the Box"
            case .capturing: return session.userCompletedScanPass ? "Pass Complete" : "Move Around the Object"
            case .finishing: return "Saving Photos"
            default: return "Object Capture"
            }
        case .processing: return "Building Model"
        case .processingPaused: return "Processing Paused"
        case .ready: return "Model Ready"
        case .unsupported: return "Device Unsupported"
        case .failure: return "Couldn’t Complete the Operation"
        }
    }

    var instructions: String {
        switch phase {
        case .preparing: return ""
        case .capture:
            guard let session = captureSession else { return "Preparing for capture." }
            if session.isPaused { return "Keep the object in place when you resume." }
            switch session.state {
            case .ready: return "Center a still, well-lit object."
            case .detecting: return "Check the Box to cover the entire object. Leave free space to walk around."
            case .capturing: return "Circle the object slowly at different heights."
            case .finishing: return ""
            default: return "Move your iPhone gently to start tracking."
            }
        case .processing: return "Keep Forma open while it builds the model."
        case .processingPaused: return "Resume to continue with the same photos."
        case .ready: return "Save the model to measure or export it."
        case .unsupported:
            #if targetEnvironment(simulator)
            return "Object capture needs a compatible iPhone or iPad."
            #else
            return "This device does not support on-device Object Capture."
            #endif
        case .failure: return failureMessage
        }
    }

    var captureFeedback: String? {
        guard phase == .capture, let session = captureSession else { return nil }
        let feedback = session.feedback
        if feedback.contains(.environmentTooDark) { return "Add light to continue." }
        if feedback.contains(.environmentLowLight) { return "Add soft, even light." }
        if feedback.contains(.movingTooFast) { return "Move more slowly." }
        if feedback.contains(.objectTooClose) { return "Move farther back." }
        if feedback.contains(.objectTooFar) { return "Move closer while keeping the object in frame." }
        if feedback.contains(.outOfFieldOfView) { return "Bring the whole object into frame." }
        if case .limited = session.cameraTracking { return "Aim at a textured area to regain tracking." }
        if session.numberOfShotsTaken > session.maximumNumberOfInputImages {
            return "iOS will use up to \(session.maximumNumberOfInputImages) photos for this model. Additional originals will also be retained."
        }
        return nil
    }

    func start(frameCapture: ObjectFrameCapture?) async {
        guard !started, !stopped else { return }
        started = true
        videoSource = frameCapture
        if let frameCapture { workspace = frameCapture.dataset.deletingLastPathComponent() }
        guard PhotogrammetrySession.isSupported, frameCapture != nil || ObjectCaptureSession.isSupported else {
            phase = .unsupported
            return
        }
        if let frameCapture {
            do {
                let directory = frameCapture.dataset.deletingLastPathComponent()
                let checkpoints = directory.appendingPathComponent("Checkpoints", isDirectory: true)
                try FileManager.default.createDirectory(at: checkpoints, withIntermediateDirectories: true)
                imagesDirectory = frameCapture.dataset.appendingPathComponent("images", isDirectory: true)
                checkpointDirectory = checkpoints
                capturedShots = frameCapture.frameCount
                beginProcessing()
            } catch {
                fail("Couldn’t prepare the saved frames: \(error.localizedDescription)")
            }
            return
        }

        let permission: Bool
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: permission = true
        case .notDetermined: permission = await AVCaptureDevice.requestAccess(for: .video)
        default: permission = false
        }
        guard !stopped else { return }
        guard permission else {
            permissionDenied = true
            fail("Enables camera permission in Settings to capture objects.")
            return
        }

        do {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("FormaObject-\(UUID().uuidString)", isDirectory: true)
            workspace = directory
            let images = directory.appendingPathComponent("Originals", isDirectory: true)
            let checkpoints = directory.appendingPathComponent("Checkpoints", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: checkpoints, withIntermediateDirectories: true)
            imagesDirectory = images
            checkpointDirectory = checkpoints
            startedAt = Date()
            let session = ObjectCaptureSession()
            var configuration = ObjectCaptureSession.Configuration()
            configuration.checkpointDirectory = checkpoints
            // Capture has no app quota. Apple may skip excess images during local reconstruction.
            configuration.isOverCaptureEnabled = true
            captureSession = session
            phase = .capture
            captureMonitor = Task { [weak self] in
                for await state in session.stateUpdates {
                    guard let self, !Task.isCancelled, !self.stopped else { return }
                    switch state {
                    case .completed:
                        self.capturedShots = session.numberOfShotsTaken
                        self.captureSession = nil
                        self.beginProcessing()
                        return
                    case .failed(let error):
                        self.fail("Catch could not finish: \(error.localizedDescription)")
                        return
                    default: break
                    }
                }
            }
            session.start(imagesDirectory: images, configuration: configuration)
            if case .failed(let error) = session.state {
                fail("Catch could not be started: \(error.localizedDescription)")
                return
            }
            thermalStateChanged()
            if !isActive { session.pause(); backgroundPausedCapture = true }
        } catch {
            fail("Storage could not be prepared: \(error.localizedDescription)")
        }
    }

    func detectObject() {
        if captureSession?.startDetecting() != true { notice = "Center the object and try again." }
        else { notice = nil }
    }

    func resetDetection() {
        _ = captureSession?.resetDetection()
        notice = nil
    }

    func startCapturing() {
        notice = nil
        captureSession?.startCapturing()
    }

    func finishCapturing() {
        guard let session = captureSession, session.numberOfShotsTaken > 0 else { return }
        notice = nil
        session.finish()
    }

    func toggleCapturePause() {
        guard let session = captureSession, isActive else { return }
        if session.isPaused { manuallyPausedCapture = false; session.resume(); notice = nil }
        else { manuallyPausedCapture = true; session.pause() }
    }

    func beginAnotherPass() {
        guard let session = captureSession, session.userCompletedScanPass else { return }
        manuallyPausedCapture = false
        session.beginNewScanPass()
        if session.isPaused { session.resume() }
    }

    func prepareFlip() -> Bool {
        guard let session = captureSession, session.userCompletedScanPass else { return false }
        pendingFlip = true
        session.pause()
        return true
    }

    func beginFlippedPass() {
        guard pendingFlip, let session = captureSession else { return }
        pendingFlip = false
        manuallyPausedCapture = false
        session.beginNewScanPassAfterFlip()
        if isActive { session.resume() }
    }

    func cancelFlip() {
        pendingFlip = false
        manuallyPausedCapture = false
        if isActive { captureSession?.resume() }
    }

    private func beginProcessing() {
        guard !stopped, reconstruction == nil, let images = imagesDirectory, let workspace else { return }
        if !isActive {
            phase = .processingPaused
            resumeProcessingWhenActive = true
            notice = "Go back to the app to start rebuilding with Metal."
            return
        }

        phase = .processing
        progress = 0
        skippedShots = 0
        automaticDownsampling = false
        modelGeometryCounts = nil
        effectiveQualityOptions = qualityOptions
        processingStage = "Preparing Images"
        notice = nil
        reconstructedURL = nil
        let outputURL = workspace.appendingPathComponent("Objeto.usdz")
        do {
            if FileManager.default.fileExists(atPath: outputURL.path) { try FileManager.default.removeItem(at: outputURL) }
            var configuration = PhotogrammetrySession.Configuration()
            // A reconstruction checkpoint may contain a previous configuration.
            // Reuse capture checkpoints only with the original capture defaults;
            // isolate each other combination so changes take effect on retry.
            if effectiveQualityOptions == PhotogrammetryQualityOptions() {
                configuration.checkpointDirectory = checkpointDirectory
            } else {
                let selectedCheckpoints = workspace.appendingPathComponent("Reconstruction-" + effectiveQualityOptions.checkpointKey)
                try FileManager.default.createDirectory(at: selectedCheckpoints, withIntermediateDirectories: true)
                configuration.checkpointDirectory = selectedCheckpoints
            }
            effectiveQualityOptions.apply(to: &configuration)
            let session = try PhotogrammetrySession(input: images, configuration: configuration)
            reconstruction = session
            let request = PhotogrammetrySession.Request.modelFile(url: outputURL, detail: .reduced)
            processingMonitor = Task { [weak self] in
                do {
                    try session.process(requests: [request])
                    for try await output in session.outputs {
                        guard let self, !Task.isCancelled, !self.stopped else { return }
                        if await self.receive(output) { return }
                    }
                    guard let self, !Task.isCancelled, !self.stopped else { return }
                    if self.phase == .processingPaused { self.finishedCancelling(); return }
                    guard self.phase == .processing else { return }
                    self.fail("The reconstruction ended without delivering a model. It retains good light and surrounds the object with more overlap.")
                } catch {
                    guard let self, !Task.isCancelled, !self.stopped else { return }
                    if self.phase == .processingPaused { self.finishedCancelling(); return }
                    guard self.phase == .processing else { return }
                    self.fail("Could not rebuild object: \(error.localizedDescription)")
                }
            }
        } catch {
            fail("Local reconstruction could not be started: \(error.localizedDescription)")
        }
    }

    /// Returns true when this output ends the single-model request.
    private func receive(_ output: PhotogrammetrySession.Output) async -> Bool {
        switch output {
        case .requestProgress(_, let fraction):
            progress = min(1, max(progress, fraction.isFinite ? fraction : 0))
        case .requestProgressInfo(_, let info):
            if let stage = info.processingStage { processingStage = stageTitle(stage) }
        case .inputComplete:
            processingStage = "Aligning photographs"
        case .requestComplete(_, let result):
            if case .modelFile(let url) = result {
                do {
                    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
                    guard let size = attributes[.size] as? NSNumber, size.int64Value > 0 else {
                        fail("The system produced an empty file. Recapture the object with good lighting.")
                        return true
                    }
                    reconstructedURL = url
                } catch {
                    fail("Could not read created model: \(error.localizedDescription)")
                    return true
                }
            }
        case .processingComplete:
            guard let reconstructedURL else {
                fail("The reconstruction did not produce a usable USDZ file.")
                return true
            }
            processingStage = "Reading exported geometry"
            let counts = await Task.detached(priority: .utility) {
                PhotogrammetryQualityOptions.geometryCounts(at: reconstructedURL)
            }.value
            guard !stopped else { return true }
            if phase == .processingPaused { finishedCancelling(); return true }
            guard phase == .processing else { return true }
            modelGeometryCounts = counts
            progress = 1
            phase = .ready
            isCancelling = false
            reconstruction = nil
            processingMonitor = nil
            processingStage = "Completed"
            return true
        case .requestError(_, let error):
            if phase == .processingPaused { finishedCancelling(); return true }
            fail("Reconstruction failed: \(error.localizedDescription)")
            return true
        case .processingCancelled:
            if phase == .processing {
                phase = .processingPaused
                notice = "The system cancelled the process. You can start it again with the saved photos."
            }
            finishedCancelling()
            return true
        case .automaticDownsampling:
            automaticDownsampling = true
            notice = "iOS reduced images to fit available resources. Original photographs are preserved."
        case .invalidSample, .skippedSample:
            skippedShots += 1
            notice = "iOS omitted \(skippedShots) photographs during the process. The originals are preserved."
        case .stitchingIncomplete:
            notice = "Some views could not be completely joined. Check the model before using it."
        @unknown default: break
        }
        return false
    }

    private func stageTitle(_ stage: PhotogrammetrySession.Output.ProcessingStage) -> String {
        switch stage {
        case .preProcessing: return "Preparing Images"
        case .imageAlignment: return "Aligning photographs"
        case .pointCloudGeneration: return "Calculating 3D Points"
        case .meshGeneration: return "Building Geometry"
        case .textureMapping: return "Applying Textures"
        case .optimization: return "Optimizing model"
        @unknown default: return "Processing Model"
        }
    }

    func pauseProcessing(reason: String, bySystem: Bool = false) {
        guard phase == .processing else { return }
        resumeProcessingWhenActive = bySystem
        phase = .processingPaused
        notice = reason
        isCancelling = true
        reconstruction?.cancel()
        // Wait for processingCancelled before reusing the same checkpoint directory.
    }

    private func finishedCancelling() {
        isCancelling = false
        reconstruction = nil
        processingMonitor = nil
        if resumeProcessingWhenActive, isActive, !stopped {
            resumeProcessingWhenActive = false
            beginProcessing()
        }
    }

    func resumeProcessing() {
        guard phase == .processingPaused, !isCancelling, isActive else { return }
        resumeProcessingWhenActive = false
        beginProcessing()
    }

    func enteredBackground() {
        isActive = false
        if phase == .capture {
            captureSession?.pause()
            backgroundPausedCapture = !manuallyPausedCapture && !pendingFlip
            notice = "iOS needs the camera in the foreground. Capture will continue when you return to Forma."
        }
        if phase == .processing {
            pauseProcessing(reason: "Metal is not allowed in the background; reconstruction will continue upon return to Forma.", bySystem: true)
        }
    }

    func becameActive() {
        isActive = true
        thermalStateChanged()
        if backgroundPausedCapture, !pendingFlip {
            backgroundPausedCapture = false
            // Resuming ARKit tracking can fail; stateUpdates will expose that error to the user.
            captureSession?.resume()
        }
        if resumeProcessingWhenActive, phase == .processingPaused, !isCancelling {
            resumeProcessingWhenActive = false
            beginProcessing()
        }
    }

    func thermalStateChanged() {
        thermalState = ProcessInfo.processInfo.thermalState
    }

    func receivedMemoryWarning() {
        memoryWarningCount += 1
    }

    func takeResult() -> CaptureResult? {
        guard phase == .ready, let url = reconstructedURL else { return nil }
        handedOff = true
        return CaptureResult(
            mesh: nil,
            modelURL: url,
            auxiliaryURLs: videoSource == nil ? imagesDirectory.map { [$0] } ?? [] : [],
            mode: .object,
            duration: videoSource?.duration ?? Date().timeIntervalSince(startedAt),
            note: "On-device photogrammetry · \(capturedShots) \(videoSource == nil ? "photos" : "camera frames") · \(effectiveQualityOptions.summary). \(notice ?? "")",
            cleanupDirectory: workspace,
            captureDatasetURL: videoSource?.dataset,
            statistics: effectiveQualityOptions.statistics.merging([
                "photogrammetryUsedVideoFrames": videoSource == nil ? 0 : 1,
                "photogrammetryDetailLevel": Double(PhotogrammetrySession.Request.Detail.reduced.rawValue),
                "photogrammetryCapturedPhotos": Double(capturedShots),
                "appleSkippedPhotos": Double(skippedShots),
                "appleAutomaticDownsampling": automaticDownsampling ? 1 : 0
            ].merging(modelGeometryCounts.map { [
                "photogrammetryEffectiveVertexCount": Double($0.vertexCount),
                "photogrammetryEffectiveTriangleCount": Double($0.faceCount)
            ] } ?? [:], uniquingKeysWith: { _, new in new }), uniquingKeysWith: { _, new in new }),
            modelGeometryCounts: modelGeometryCounts
        )
    }

    private func fail(_ message: String) {
        failureMessage = message
        phase = .failure
        captureMonitor?.cancel()
        captureMonitor = nil
        captureSession?.cancel()
        captureSession = nil
        reconstruction?.cancel()
        reconstruction = nil
        processingMonitor?.cancel()
        processingMonitor = nil
        isCancelling = false
    }

    func restart(frameCapture: ObjectFrameCapture?) async {
        if frameCapture != nil {
            started = false
            phase = .preparing
            await start(frameCapture: frameCapture)
            return
        }
        stop()
        stopped = false
        started = false
        handedOff = false
        permissionDenied = false
        pendingFlip = false
        backgroundPausedCapture = false
        manuallyPausedCapture = false
        resumeProcessingWhenActive = false
        memoryWarningCount = 0
        capturedShots = 0
        skippedShots = 0
        notice = nil
        phase = .preparing
        await start(frameCapture: nil)
    }

    func stop() {
        stopped = true
        captureMonitor?.cancel()
        captureMonitor = nil
        captureSession?.cancel()
        captureSession = nil
        processingMonitor?.cancel()
        processingMonitor = nil
        reconstruction?.cancel()
        reconstruction = nil
        isCancelling = false
        // The library owns cleanup after handoff; its copy may outlive the callback.
        if !handedOff, let workspace { try? FileManager.default.removeItem(at: workspace) }
    }
}
