import SwiftUI
import RealityKit
import AVFoundation
import Observation
import UIKit

/// Object Capture acquires the photographs; PhotogrammetrySession reconstructs them on this device.
@MainActor
struct ObjectScanView: View {
    var onComplete: (CaptureResult) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var scanner = ObjectScanner()
    @State private var showsFlipInstructions = false

    private let accent = Color(red: 1, green: 0.36, blue: 0.18)

    var body: some View {
        ZStack {
            Color(red: 0.063, green: 0.067, blue: 0.075).ignoresSafeArea()
            if let session = scanner.captureSession, scanner.phase == .capture {
                ObjectCaptureView(session: session)
                    .ignoresSafeArea()
            } else {
                statusIllustration
            }

            VStack(spacing: 0) {
                header
                Spacer(minLength: 12)
                controls
            }
        }
        .preferredColorScheme(.dark)
        .task { await scanner.start() }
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
        .alert("Capture the other side", isPresented: $showsFlipInstructions) {
            Button("Object Flipped") { scanner.beginFlippedPass() }
            Button("Cancel", role: .cancel) { scanner.cancelFlip() }
        } message: {
            Text("The capture is paused. Turn the object carefully and re-point it. Do it only if it is rigid and can stay stable.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "cube.transparent")
                .foregroundStyle(accent)
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("Objects").font(.headline)
                Text("Photogrammetry on your iPhone")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            Spacer()
            Button {
                scanner.stop()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .frame(width: 44, height: 44)
            }.buttonStyle(.glass).buttonBorderShape(.circle).tint(.white)
            .accessibilityLabel("Close Object Capture")
            .accessibilityIdentifier("closeCapture")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(.black.opacity(0.72))
    }

    private var statusIllustration: some View {
        VStack(spacing: 22) {
            Image(systemName: scanner.phase == .ready ? "checkmark.seal" : "cube.transparent")
                .font(.system(size: 88, weight: .ultraLight))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            if scanner.phase == .processing {
                ProgressView(value: scanner.progress)
                    .tint(accent)
                    .frame(maxWidth: 240)
                Text(scanner.progress.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(.title2, design: .monospaced))
                    .monospacedDigit()
                Text(scanner.processingStage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if scanner.phase == .preparing {
                ProgressView().tint(accent)
            }
        }
        .padding(.bottom, 190)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(scanner.title)
                    .font(.title2.weight(.semibold))
                Spacer(minLength: 8)
                if scanner.phase == .capture {
                    Text("\(scanner.captureSession?.numberOfShotsTaken ?? 0) photos")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(accent)
                }
            }
            Text(scanner.instructions)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.76))
                .fixedSize(horizontal: false, vertical: true)

            if let feedback = scanner.captureFeedback {
                Label(feedback, systemImage: "viewfinder")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = scanner.notice {
                Label(notice, systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
            }

            if scanner.phase == .capture || scanner.phase == .processingPaused {
                DisclosureGroup("Local reconstruction adjustments") {
                    Toggle("High sensitivity", isOn: $scanner.qualityOptions.highSensitivity)
                    Toggle("Isolating object by mask", isOn: $scanner.qualityOptions.objectMasking)
                    Toggle("Pictures in Capture Sequence", isOn: $scanner.qualityOptions.sequentialOrdering)
                    Text("iPhone only offers Apple engine reduced detail. Full, Raw and custom budgets are available on Mac. High sensitivity searches for more correspondences and may need more resources; it does not guarantee greater accuracy. The mask excludes the background.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .disabled(scanner.isCancelling)
            }
            actionButtons
        }
        .padding(20)
        .background(.black.opacity(0.83), in: RoundedRectangle(cornerRadius: 26))
        .overlay {
            RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.1), lineWidth: 1)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder
    private var actionButtons: some View {
        switch scanner.phase {
        case .capture:
            captureButtons
        case .ready:
            Button {
                guard let result = scanner.takeResult() else { return }
                onComplete(result)
                dismiss()
            } label: {
                Label("Save Model", systemImage: "square.and.arrow.down")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .controlSize(.large)
        case .processing:
            Button("Pause reconstruction") { scanner.pauseProcessing(reason: "The process is paused. The photographs are preserved to continue.") }
                .buttonStyle(.bordered)
                .frame(maxWidth: .infinity)
        case .processingPaused:
            Button(scanner.isCancelling ? "Finishing pause…" : "Continue reconstruction") { scanner.resumeProcessing() }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(scanner.isCancelling)
                .frame(maxWidth: .infinity)
        case .failure:
            if scanner.permissionDenied {
                Button("Open Camera Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }
            Button("Try again") { Task { await scanner.restart() } }
                .buttonStyle(.bordered)
        case .unsupported, .preparing:
            EmptyView()
        }
    }

    @ViewBuilder
    private var captureButtons: some View {
        if let session = scanner.captureSession {
            switch session.state {
            case .ready:
                primaryButton("Detect object", symbol: "viewfinder") { scanner.detectObject() }
            case .detecting:
                primaryButton("Start Capture", symbol: "record.circle") { scanner.startCapturing() }
                Button("Reframe") { scanner.resetDetection() }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity)
            case .capturing:
                primaryButton("Create Model", symbol: "cube") { scanner.finishCapturing() }
                    .disabled(session.numberOfShotsTaken == 0)
                HStack(spacing: 8) {
                    Button {
                        scanner.toggleCapturePause()
                    } label: {
                        Label(session.isPaused ? "Continue" : "Pause", systemImage: session.isPaused ? "play" : "pause")
                    }
                    Spacer(minLength: 0)
                    Button {
                        session.requestImageCapture()
                    } label: {
                        Label("Photo", systemImage: "camera")
                    }
                    .disabled(!session.canRequestImageCapture || session.isPaused)
                    Spacer(minLength: 0)
                    Button {
                        if scanner.prepareFlip() { showsFlipInstructions = true }
                    } label: {
                        Label("Other Side", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(!session.userCompletedScanPass || session.feedback.contains(.objectNotFlippable))
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                if session.userCompletedScanPass {
                    Button("Add another round at different height") { scanner.beginAnotherPass() }
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                }
            case .initializing, .finishing:
                HStack {
                    Spacer()
                    ProgressView().tint(accent)
                    Spacer()
                }
            case .completed, .failed:
                EmptyView()
            @unknown default:
                EmptyView()
            }
        }
    }

    private func primaryButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .tint(accent)
        .controlSize(.large)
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
            case .initializing: return "Initiating camera"
            case .ready: return "Frame your object"
            case .detecting: return "Adjust the box"
            case .capturing: return session.userCompletedScanPass ? "Pass Complete" : "Move Around the Object"
            case .finishing: return "Saving photographs"
            default: return "Object Capture"
            }
        case .processing: return "Building your model"
        case .processingPaused: return "Rebuilding in pause"
        case .ready: return "Your object, in 3D"
        case .unsupported: return "Device Unsupported"
        case .failure: return "Couldn’t Complete the Operation"
        }
    }

    var instructions: String {
        switch phase {
        case .preparing: return "Access to the camera and compatibility with local capture and reconstruction will be checked."
        case .capture:
            guard let session = captureSession else { return "Preparing for capture." }
            if session.isPaused { return "Keep the object stable. Continue when the phone is ready and reframe it." }
            switch session.state {
            case .ready: return "Choose a motionless object, with good light and visible details. Place it in the center of the camera."
            case .detecting: return "Adjust the box to cover the entire object. Leave free space to walk around."
            case .capturing: return "Move slowly and keep the whole object in sight. Complete several heights to capture its details."
            case .finishing: return "Wait while you finish writing the images."
            default: return "Move your iPhone gently to start tracking."
            }
        case .processing: return "\(capturedShots) photographs are processed on this iPhone. Keep the app open; nothing is sent to the cloud."
        case .processingPaused: return "The original photos are still on the device. You can continue rebuilding while this screen is open."
        case .ready: return "USDZ with locally generated texture. Save the model and its original photographs in your library."
        case .unsupported:
            #if targetEnvironment(simulator)
            return "The simulator has no camera or LiDAR. Open objects on a compatible iPhone or iPad to capture and rebuild."
            #else
            return "This device does not support Apple's Object Capture flow and local reconstruction. LiDAR-compatible hardware is required."
            #endif
        case .failure: return failureMessage
        }
    }

    var captureFeedback: String? {
        guard phase == .capture, let session = captureSession else { return nil }
        let feedback = session.feedback
        if feedback.contains(.environmentTooDark) { return "You need more lighting to continue." }
        if feedback.contains(.environmentLowLight) { return "Add diffuse light to get sharper photos." }
        if feedback.contains(.movingTooFast) { return "Slower: movement is reducing quality." }
        if feedback.contains(.objectTooClose) { return "Get away from the object." }
        if feedback.contains(.objectTooFar) { return "Come closer without trimming the object." }
        if feedback.contains(.outOfFieldOfView) { return "Re-include the entire object in the frame." }
        if case .limited = session.cameraTracking { return "Limited tracking. Slowly move to an area with more details." }
        if session.numberOfShotsTaken > session.maximumNumberOfInputImages {
            return "iOS will use up to \(session.maximumNumberOfInputImages) photos for this model. Additional originals will also be retained."
        }
        return nil
    }

    func start() async {
        guard !started, !stopped else { return }
        started = true
        guard ObjectCaptureSession.isSupported, PhotogrammetrySession.isSupported else {
            phase = .unsupported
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
        if captureSession?.startDetecting() != true { notice = "The object was not detected. It improves the frame and tries again." }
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
            auxiliaryURLs: imagesDirectory.map { [$0] } ?? [],
            mode: .object,
            duration: Date().timeIntervalSince(startedAt),
            note: "Local Photogrammetry · \(capturedShots) photos · detail Reduced (only native level on iPhone), \(effectiveQualityOptions.summary) · USDZ with texture. Detail does not certify precision. \(notice ?? "")",
            cleanupDirectory: workspace,
            statistics: effectiveQualityOptions.statistics.merging([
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

    func restart() async {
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
        await start()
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
