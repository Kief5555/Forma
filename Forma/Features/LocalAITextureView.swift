import SwiftUI
import UIKit

/// Human intent is independent of an OS execution grant. It survives worker
/// replacement within the living controller; relaunch recovery remains explicit.
struct LocalAIJobControlState: Equatable, Sendable {
    enum Intent: String, Sendable { case running, paused, cancelled }
    enum RecoveryAction: Equatable { case none, resumeInference, retrySave }
    private(set) var intent: Intent = .running
    private(set) var foreground = true
    private(set) var cpuBackgroundGranted = false
    private(set) var needsSystemRecovery = false
    private(set) var memoryWarningCount: UInt64 = 0

    var isManuallyPaused: Bool { intent == .paused }
    var waitsForForeground: Bool { !foreground && !cpuBackgroundGranted && intent != .cancelled }
    var shouldHoldWorker: Bool { isManuallyPaused || waitsForForeground }
    var shouldRecoverAutomatically: Bool { needsSystemRecovery && foreground && intent == .running }
    func recoveryAction(hasPendingResult: Bool) -> RecoveryAction {
        guard shouldRecoverAutomatically else { return .none }
        return hasPendingResult ? .retrySave : .resumeInference
    }

    mutating func begin(explicitUserAction: Bool) {
        if explicitUserAction { intent = .running; memoryWarningCount = 0 }
        needsSystemRecovery = false; cpuBackgroundGranted = false
    }
    mutating func setForeground(_ value: Bool) { foreground = value }
    mutating func setCPUBackgroundGrant(_ value: Bool) { cpuBackgroundGranted = value }
    mutating func pauseByUser() { if intent != .cancelled { intent = .paused } }
    mutating func resumeByUser() { if intent != .cancelled { intent = .running } }
    mutating func cancelByUser() { intent = .cancelled; needsSystemRecovery = false }
    mutating func receiveMemoryWarning() { memoryWarningCount &+= 1 }
    /// Only actual grant expiration in background interrupts a worker. A foreground
    /// CPU worker does not need the expired background grant to keep processing.
    @discardableResult mutating func executionExpired() -> Bool {
        cpuBackgroundGranted = false
        guard !foreground, intent != .cancelled else { return false }
        needsSystemRecovery = true
        return true
    }
}

struct LocalAITextureWorkConfiguration: Codable, Equatable, Sendable {
    var sourceID: UUID
    var strength: Double
    var isValid: Bool { strength.isFinite && (0...1).contains(strength) }
    func matches(sourceID: UUID, strength: Double) -> Bool {
        isValid && self.sourceID == sourceID && self.strength == strength
    }
}

@MainActor
struct LocalAITextureView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var library: ScanStore
    @StateObject private var controller: LocalAITextureController
    private let onUseMac: (() -> Void)?

    init(record: ScanRecord, library: ScanStore,
         onSaved: @escaping (ScanRecord) -> Void, onUseMac: (() -> Void)? = nil) {
        _library = ObservedObject(wrappedValue: library)
        _controller = StateObject(wrappedValue: LocalAITextureController(
            record: record, library: library, onSaved: onSaved))
        self.onUseMac = onUseMac
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 44, weight: .light)).foregroundStyle(FormaStyle.accent)
                    Text("Restore texture").font(.largeTitle.bold())
                    Text("Local AI with Core ML. Creates a new version of textures and retains geometry, UV and native resolution.")
                        .foregroundStyle(.secondary)
                    settings
                    Label(controller.energyStatus, systemImage: "leaf.fill").font(.subheadline).foregroundStyle(FormaStyle.accent)
                    if !controller.backgroundStatus.isEmpty { Text(controller.backgroundStatus).font(.caption).foregroundStyle(.secondary) }
                    VStack(alignment: .leading, spacing: 12) {
                        Label(controller.state, systemImage: controller.saved == nil ? "cpu" : "checkmark.circle")
                            .font(.headline).accessibilityIdentifier("localAIState")
                        if controller.isChecking {
                            ProgressView().tint(FormaStyle.accent)
                        } else if controller.busy {
                            if controller.isSavingOwnResult {
                                savingProgress
                            } else {
                                ProgressView(value: controller.progress).tint(FormaStyle.accent)
                                    .accessibilityIdentifier("localAIProgress")
                                Text(controller.progress, format: .percent.precision(.fractionLength(0)))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            pauseStatus
                        }
                        if !controller.notice.isEmpty {
                            Text(controller.notice).font(.subheadline).textSelection(.enabled)
                        }
                        actions
                    }.padding(20).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
                    VStack(alignment: .leading, spacing: 10) {
                        Label("Processing on this iPhone", systemImage: "iphone")
                            .font(.headline)
                        Text("Continuous processing, no breaks or pauses for memory warnings added by Forma. Use CPU to continue in the background when iOS authorizes it. If iOS suspends execution, continue to return to Forma; your manual pause is retained.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let onUseMac {
                            Button(action: onUseMac) {
                                Label("Process on Your Mac", systemImage: "desktopcomputer")
                            }.foregroundStyle(FormaStyle.accent).disabled(controller.busy)
                                .accessibilityIdentifier("localAIUseMac")
                        } else {
                            Text("You can also use \"Process on your Mac\" from the tab of a capture with saved source files.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Text("Real-ESRGAN is included in Forma. No Comfy, no internet connection, no downloads during processing. AI can soften or infer appearance; it does not convert that detail into a 3D measurement.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(24)
            }.background(FormaStyle.background)
                .navigationTitle("IA local").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }.disabled(controller.busy)
                    }
                }
        }.preferredColorScheme(.dark)
            .interactiveDismissDisabled(controller.busy)
            .task { await controller.prepare() }
            .onAppear { controller.applicationPhaseChanged(scenePhase) }
            .onChange(of: scenePhase) { _, phase in controller.applicationPhaseChanged(phase) }
            .onChange(of: library.isSaving) { _, _ in controller.savingStateChanged() }
            .onChange(of: library.savingState) { _, _ in controller.savingStateChanged() }
            .onChange(of: library.savingCompletedBytes) { _, _ in controller.savingStateChanged() }
            .onChange(of: library.savingStage) { _, _ in controller.savingStateChanged() }
            .onChange(of: library.pendingCapture?.id) { _, _ in controller.savingStateChanged() }
            .onDisappear { controller.leave() }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Intensity").font(.headline)
                Spacer()
                Text(controller.strength, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().foregroundStyle(FormaStyle.accent)
            }
            Slider(value: $controller.strength, in: 0.05...1)
                .tint(FormaStyle.accent).accessibilityIdentifier("localAIStrength")
            Text("UV seams and margins are protected. Original photographs and capture remain in place; the new version maintains the link to their origin.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
            .disabled(controller.busy || controller.saved != nil || controller.hasPendingResult || controller.hasRecoverableWork)
    }

    private var savingProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(library.savingStage).font(.subheadline)
            if library.savingTotalBytes > 0 {
                ProgressView(value: Double(library.savingCompletedBytes), total: Double(library.savingTotalBytes))
                    .tint(FormaStyle.accent)
                Text("\(library.savingCompletedBytes.formatted()) of \(library.savingTotalBytes.formatted()) bytes of this stage")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else { ProgressView().tint(FormaStyle.accent) }
        }
    }

    @ViewBuilder private var pauseStatus: some View {
        let phase = controller.isSavingOwnResult ? library.savingState.phase : controller.pauseState.phase
        if controller.cancelling {
            Text("Canceling at the end of the current block…").font(.subheadline).foregroundStyle(.secondary)
        } else if phase == .pauseRequested {
            Text("Pausing at the end of the current block…").font(.subheadline).foregroundStyle(FormaStyle.accent)
        } else if phase == .paused {
            Text(controller.waitingForForeground ? "Waiting for iOS execution · continues when you return to Forma" : "Pause · no more blocks are started")
                .font(.subheadline).foregroundStyle(FormaStyle.accent)
        }
        if !controller.pauseReason.isEmpty {
            Text(controller.pauseReason).font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var actions: some View {
        if controller.busy {
            HStack {
                let pause = controller.isManuallyPaused
                Button(pause ? "Resume" : "Pause") { controller.togglePause() }
                    .buttonStyle(.bordered).disabled(controller.cancelling)
                    .accessibilityIdentifier("localAIPause")
                Button("Cancel", role: .destructive) { controller.cancel() }
                    .buttonStyle(.bordered).disabled(controller.cancelling)
                    .accessibilityIdentifier("localAICancel")
            }
        } else if controller.hasPendingResult {
            Button("Retry Save") { controller.retrySave() }
                .buttonStyle(.borderedProminent).tint(FormaStyle.accent)
                .disabled(library.isSaving).accessibilityIdentifier("localAIRetrySave")
        } else if controller.saved == nil {
            PrimaryButton(title: controller.hasRecoverableWork ? "Resume work with AI" : "Create copy with AI", symbol: "sparkles") { controller.start() }
                .disabled(!controller.canStart).opacity(controller.canStart ? 1 : 0.45)
                .accessibilityIdentifier("localAIStart")
            if controller.hasRecoverableWork {
                Text("The advance between complete textures is preserved. Restart discards only this pending work; the original scan remains intact.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Reset from original", role: .destructive) { controller.restartWork() }
                    .disabled(!controller.canRestartWork)
            }
        }
    }
}

@MainActor
private final class LocalAITextureController: ObservableObject {
    @Published var strength = 0.35
    @Published private(set) var busy = false
    @Published private(set) var isChecking = true
    @Published private(set) var isSavingOwnResult = false
    @Published private(set) var cancelling = false
    @Published private(set) var progress = 0.0
    @Published private(set) var state = "Checking textures and local model…"
    @Published private(set) var notice = ""
    @Published private(set) var pauseReason = ""
    @Published private(set) var pauseState = ProcessingControl.Snapshot(phase: .running, revision: 0)
    @Published private(set) var saved: ScanRecord?
    @Published private(set) var hasPendingResult = false
    @Published private(set) var hasRecoverableWork = false
    private let record: ScanRecord
    private let library: ScanStore
    private let onSaved: (ScanRecord) -> Void
    private let modelURL = Bundle.main.url(forResource: "RealESRGAN_general_522_fp16", withExtension: "mlmodelc")
    private var sourceURL: URL?
    private var pendingResult: CaptureResult?
    private var task: Task<Void, Never>?
    private var control: ProcessingControl?
    private var generation = UUID()
    private var applicationActive = true
    private var previousIdleTimer: Bool?
    @Published private(set) var energyStatus = "Continuous processing · no breaks added"
    @Published private(set) var backgroundStatus = ""
    @Published private(set) var jobControl = LocalAIJobControlState()
    private var energyPolicy: MobileProcessingPolicy?
    private var executionLease: ProcessingExecutionLease?
    private var expiredBySystem = false
    private var fallbackBackgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var lastActivityProgress = 0.0
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var workspaceURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FormaAIWork", isDirectory: true)
            .appendingPathComponent(record.id.uuidString, isDirectory: true)
    }

    init(record: ScanRecord, library: ScanStore, onSaved: @escaping (ScanRecord) -> Void) {
        self.record = record; self.library = library; self.onSaved = onSaved
        applicationActive = UIApplication.shared.applicationState != .background
        jobControl.setForeground(applicationActive)
        lifecycleObservers = [
            NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.setApplicationActive(true) }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.setApplicationActive(false) }
            },
            NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.receiveMemoryWarning() }
            }
        ]
    }
    deinit { lifecycleObservers.forEach(NotificationCenter.default.removeObserver) }

    var isManuallyPaused: Bool { jobControl.isManuallyPaused }
    var waitingForForeground: Bool { jobControl.waitsForForeground && !jobControl.isManuallyPaused }

    var canStart: Bool {
        !busy && !isChecking && !hasPendingResult && saved == nil && sourceURL != nil && modelURL != nil &&
            !library.isSaving && library.pendingCapture == nil && applicationActive
    }

    var canRestartWork: Bool {
        !busy && pendingResult == nil && !library.isSaving &&
            !(library.pendingCapture.map(referencesWorkspace) ?? false)
    }

    func prepare() async {
        guard isChecking else { return }
        defer { isChecking = false }
        guard modelURL != nil else {
            state = "Local model not available"
            notice = "This installation does not include the compiled Core ML restorer. A model will not be downloaded from the iPhone."
            return
        }
        guard let source = library.modelURL(for: record), LocalAIModelRestoration.supports(source) else {
            state = "This capture does not have a compatible OBJ or USDZ"
            notice = "The restoration needs existing textures. Create another copy and retain the original geometry."
            return
        }
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let count = try LocalAIModelRestoration.textureCount(model: source)
            try Task.checkCancellation()
            return count
        }
        do {
            let count = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            try Task.checkCancellation()
            guard count > 0 else {
                state = "Capture has no photographic textures"
                notice = "The original is preserved. This function restores existing images, does not create texture where there is none."
                return
            }
            sourceURL = source
            if let data = try? Data(contentsOf: workspaceURL.appendingPathComponent("trabajo.json")),
               let existing = try? JSONDecoder().decode(LocalAITextureWorkConfiguration.self, from: data),
               existing.sourceID == record.id, existing.isValid {
                strength = existing.strength; hasRecoverableWork = true
                state = "\(count.formatted()) textures · local work pending resumption"
            } else { state = "\(count.formatted()) textures · ready to create a copy" }
            if let pending = library.pendingCapture, ownsPendingCapture(pending) {
                pendingResult = pending
                hasPendingResult = true
                hasRecoverableWork = true
                state = library.isSaving ? "Saving pending copy in the library…" : "Copy with AI list · saved pending"
                notice = "The already processed copy is kept. Retry to save it without repeating the restoration."
            }
        } catch is CancellationError { }
        catch { state = "Could not prepare textures"; notice = error.localizedDescription }
    }

    func start(automaticallyRecovering: Bool = false) {
        guard canStart, let source = sourceURL, let model = modelURL else { return }
        if automaticallyRecovering && !jobControl.shouldRecoverAutomatically { return }
        jobControl.begin(explicitUserAction: !automaticallyRecovering)
        busy = true; cancelling = false; progress = 0; notice = ""; pauseReason = ""
        state = "Preparing Local Core ML Restorer…"
        pauseState = .init(phase: .running, revision: 0)
        let run = UUID(); generation = run
        expiredBySystem = false; lastActivityProgress = 0
        let policy = MobileProcessingPolicy(mode: .continuous) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, self.busy, self.generation == run else { return }
                self.energyStatus = "Continuous processing · no breaks added"
            }
        }
        energyPolicy = policy
        let gate = ProcessingControl { [weak self] snapshot in
            policy.observeControlState(snapshot)
            Task { @MainActor [weak self] in
                guard let self, self.busy, self.generation == run, snapshot.revision >= self.pauseState.revision else { return }
                self.pauseState = snapshot
                self.updateIdleTimer(); self.publishActivity()
                if snapshot.phase == .paused { self.endFallbackBackgroundTime() }
            }
        }
        control = gate
        updateIdleTimer()
        let workspace = workspaceURL
        let package = workspace.appendingPathComponent("modelo", isDirectory: true)
        let meshURL = library.directory(for: record).appendingPathComponent("malla.json")
        let amount = strength, recordID = record.id
        let updateProgress: @Sendable (String, Double) -> Void = { [weak self] _, fraction in
            guard let self else { return }
            Task { @MainActor in
                guard self.busy, self.generation == run, !self.isSavingOwnResult,
                      self.pendingResult == nil, self.saved == nil, !self.cancelling,
                      fraction.isFinite else { return }
                self.state = "Restoring textures…"
                self.progress = max(self.progress, min(1, max(0, fraction))); self.publishActivity()
            }
        }
        task = Task { [self] in
            defer {
                if saved != nil || !FileManager.default.fileExists(atPath: workspace.appendingPathComponent("trabajo.json").path) {
                    try? FileManager.default.removeItem(at: workspace)
                }
                hasRecoverableWork = saved == nil && FileManager.default.fileExists(atPath: workspace.appendingPathComponent("trabajo.json").path)
                busy = false; cancelling = false; isSavingOwnResult = false
                ProcessingActivityCoordinator.shared.finish(id: run, success: saved != nil,
                    status: saved != nil ? "Copy Saved" : (expiredBySystem ? "iOS finished the execution; advance preserved" : state))
                executionLease = nil; energyPolicy = nil; endFallbackBackgroundTime()
                control = nil; task = nil; updateIdleTimer()
                scheduleAutomaticRecoveryIfNeeded()
            }
            do {
                let lease = await ProcessingActivityCoordinator.shared.begin(id: run, title: "Forma · AI Textures", onAction: { [weak self] action in
                    guard let self, self.busy, self.generation == run else { return }
                    if action == "pause" { self.requestPause(reason: "Pause from Forma's activity.") }
                    else if action == "resume" { self.resumeByUser() }
                    else if action == "cancel" { self.cancel() }
                }, onExpiration: { [weak self] in
                    guard let self, self.generation == run else { return }
                    self.handleExecutionExpiration()
                })
                executionLease = lease; lease.setApplicationActive(applicationActive)
                jobControl.setCPUBackgroundGrant(lease.canContinueInBackground)
                backgroundStatus = lease.backgroundReason
                updateIdleTimer()
                try Task.checkCancellation()
                synchronizeExecutionGate()
                policy.resetWorkClock()
                let worker = Task.detached(priority: .utility) {
                    try gate.checkpoint()
                    try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true,
                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                    // Keep only the referenced model package accessible after a normal lock.
                    // It remains encrypted and inaccessible before the first unlock after reboot.
                    try Self.prepareLockedAccess(source.deletingLastPathComponent(), control: gate)
                    let metadata = workspace.appendingPathComponent("trabajo.json")
                    if FileManager.default.fileExists(atPath: metadata.path) {
                        let configuration = try JSONDecoder().decode(LocalAITextureWorkConfiguration.self, from: Data(contentsOf: metadata))
                        guard configuration.matches(sourceID: recordID, strength: amount) else {
                            throw RGBDDatasetError.invalid("The pending work belongs to another configuration. Restart from the original to change it.")
                        }
                    } else {
                        let configuration = LocalAITextureWorkConfiguration(sourceID: recordID, strength: amount)
                        try JSONEncoder().encode(configuration).write(to: metadata, options: .atomic)
                    }
                    let report: LocalAITextureEnhancer.Report
                    if FileManager.default.fileExists(atPath: package.appendingPathComponent("ia-local.json").path) {
                        let restored = try LocalAIModelRestoration.restoredReport(package: package, sourceModel: source)
                        guard restored.changedPixels > 0 else {
                            throw RGBDDatasetError.invalid("The pending result does not match the original geometry. Restart this work to create a new copy.")
                        }
                        report = restored
                    } else {
                    report = try LocalAIModelRestoration.run(model: source, output: package,
                        restorer: model, strength: amount, control: gate,
                        // CPU for the entire mobile job avoids an in-flight GPU/ANE
                        // prediction becoming unauthorized during a background transition.
                        pacing: { try policy.checkpoint(control: gate) }, cpuOnly: true,
                        checkpointDirectory: workspace.appendingPathComponent("checkpoint", isDirectory: true), progress: updateProgress)
                    }
                    try gate.checkpoint()
                    let reportURL = workspace.appendingPathComponent("informe-ia.json")
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    try encoder.encode(report).write(to: reportURL, options: .atomic)
                    let mesh = FileManager.default.fileExists(atPath: meshURL.path)
                        ? try JSONDecoder().decode(MeshSnapshot.self, from: Data(contentsOf: meshURL)) : nil
                    try gate.checkpoint()
                    return (report, reportURL, mesh)
                }
                let (report, reportURL, mesh) = try await withTaskCancellationHandler(
                    operation: { try await worker.value }, onCancel: { gate.cancel(); worker.cancel() })
                try Task.checkCancellation()
                guard report.changedPixels > 0 else {
                    state = "No copy created unchanged"
                    notice = "There were no modified pixels within the safe areas. Seams, non-compatible formats and the original are preserved."
                    return
                }
                let coverage = report.totalTexturePixels > 0 ? Double(report.eligiblePixels) / Double(report.totalTexturePixels) : 0
                let observedCoverage = report.observedUVPixels > 0 ? Double(report.eligiblePixels) / Double(report.observedUVPixels) : 0
                var statistics = record.statistics ?? [:]
                statistics.merge([
                    "localAITextureRestoration": 1, "localAIStrength": amount,
                    "localAIEligibleCoverage": coverage, "localAIChangedPixels": Double(report.changedPixels),
                    "localAITiles": Double(report.inferenceTileCount), "localAISeconds": report.totalSeconds,
                    "localAIProcessedTextures": Double(report.processedTextureCount),
                    "localAISkippedTextures": Double(report.skippedTextureCount),
                    "localAIObservedCoverage": observedCoverage, "localAIObservedUVPixels": Double(report.observedUVPixels),
                    "localAIIslands": Double(report.islandCount),
                    "mobileTargetActivityFraction": 1,
                    "mobileMeasuredWorkSeconds": policy.snapshot.measuredWorkSeconds,
                    "mobileRestSeconds": policy.snapshot.restSeconds,
                    "mobileBackgroundCPU": 1,
                    "localAIMemoryWarnings": Double(jobControl.memoryWarningCount)
                ]) { _, new in new }
                pendingResult = CaptureResult(mesh: mesh, modelURL: report.modelURL, auxiliaryURLs: [reportURL],
                    mode: record.mode, duration: record.duration, isDemo: record.isDemo,
                    note: "Local texture restoration with Real-ESRGAN and Core ML. Intensity \(Int(amount * 100)) %. Maintains geometry, UV and native resolution; AI infers appearance, does not add measurements. Protected seams and seams. Original photographs and calibration preserved in the capture of origin \(record.id) .",
                    cleanupDirectory: workspace, modelPackageURL: report.packageURL,
                    statistics: statistics, sourceScanID: record.id,
                    modelGeometryCounts: ModelGeometryCounts(vertexCount: record.vertexCount, faceCount: record.faceCount))
                hasPendingResult = true
                notice = String(format: "%d processed textures · %.1f %% of the UV zone observed processable. Original preserved.", report.processedTextureCount, observedCoverage * 100)
                await savePending()
            } catch {
                state = error is CancellationError ? "Cancelled · original preserved" : "Restoration not completed"
                if expiredBySystem && jobControl.intent != .cancelled {
                    state = "Advance preserved · will continue upon return to Forma"
                    notice = "iOS finished running in the background. Full textures are not recalculated; a manual pause is maintained."
                }
                else if !(error is CancellationError) { notice = error.localizedDescription }
            }
        }
    }

    private func savePending() async {
        guard let result = pendingResult else { return }
        guard !library.isSaving, library.pendingCapture == nil || library.pendingCapture?.id == result.id else {
            state = "Save Pending"
            notice = "There is another one in the library. Copy with AI and the original are preserved; resolve that save before retrying."
            return
        }
        state = "Saving restored texture copy…"; isSavingOwnResult = true
        // ScanStore owns the idle timer during saving. Release our lease before
        // it snapshots the previous value, avoiding nested restoration races.
        updateIdleTimer()
        let run = generation
        let savePolicy = MobileProcessingPolicy(mode: .continuous) { [weak self] snapshot in
            Task { @MainActor [weak self] in
                guard let self, self.busy, self.isSavingOwnResult, self.generation == run else { return }
                self.energyStatus = "Continuous save · no added breaks"
                self.publishActivity()
            }
        }
        energyPolicy = savePolicy
        if let saved = await library.save(result, pacing: {
            try savePolicy.checkpoint(control: ProcessingControl.current)
        }, initiallyPaused: jobControl.shouldHoldWorker, controlObserver: { savePolicy.observeControlState($0) }) {
            self.saved = saved; pendingResult = nil; hasPendingResult = false
            state = "Copy with Saved AI"; progress = 1
            onSaved(saved)
        } else {
            state = "Save Pending"
            notice = library.error ?? "The copy files are kept to try the save again."
        }
        isSavingOwnResult = false
    }

    func retrySave(automaticallyRecovering: Bool = false) {
        guard !busy, pendingResult != nil, !library.isSaving else { return }
        if automaticallyRecovering && !jobControl.shouldRecoverAutomatically { return }
        jobControl.begin(explicitUserAction: !automaticallyRecovering)
        busy = true; cancelling = false; expiredBySystem = false; generation = UUID()
        pauseState = .init(phase: .running, revision: 0); lastActivityProgress = 0.9
        let run = generation
        updateIdleTimer()
        task = Task { [self] in
            defer {
                ProcessingActivityCoordinator.shared.finish(id: run, success: saved != nil, status: state)
                busy = false; cancelling = false; task = nil; executionLease = nil; energyPolicy = nil
                endFallbackBackgroundTime(); updateIdleTimer()
                scheduleAutomaticRecoveryIfNeeded()
            }
            let lease = await ProcessingActivityCoordinator.shared.begin(id: run, title: "Forma · Save textures", onAction: { [weak self] action in
                guard let self, self.busy, self.generation == run else { return }
                if action == "pause" { self.requestPause(reason: "Pause from Forma's activity.") }
                else if action == "resume" { self.resumeByUser() }
                else if action == "cancel" { self.cancel() }
            }, onExpiration: { [weak self] in
                guard let self, self.generation == run else { return }
                self.handleExecutionExpiration()
            })
            executionLease = lease; lease.setApplicationActive(applicationActive)
            jobControl.setCPUBackgroundGrant(lease.canContinueInBackground)
            backgroundStatus = lease.backgroundReason
            guard !Task.isCancelled else { return }
            synchronizeExecutionGate()
            await savePending()
        }
    }

    func togglePause() {
        guard busy, !cancelling else { return }
        if jobControl.isManuallyPaused { resumeByUser() }
        else { requestPause(reason: "Pause requested by you.") }
    }

    func requestPause(reason: String) {
        guard busy, !cancelling else { return }
        jobControl.pauseByUser(); pauseReason = reason
        synchronizeExecutionGate()
    }

    private func resumeByUser() {
        guard busy, !cancelling else { return }
        jobControl.resumeByUser()
        synchronizeExecutionGate()
    }

    func receiveMemoryWarning() {
        guard busy else { return }
        jobControl.receiveMemoryWarning()
        if !cancelling && !expiredBySystem {
            notice = "iOS Memory Warnings: \(jobControl.memoryWarningCount.formatted()) . Forma continues without stopping the work for this notice."
        }
        publishActivity()
    }

    func applicationPhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active: setApplicationActive(true)
        case .background: setApplicationActive(false)
        case .inactive: break // Control Center, Dynamic Island, and system UI do not revoke foreground execution.
        @unknown default: break
        }
    }

    func setApplicationActive(_ active: Bool) {
        applicationActive = active; executionLease?.setApplicationActive(active)
        jobControl.setForeground(active)
        jobControl.setCPUBackgroundGrant(executionLease?.canContinueInBackground == true && !expiredBySystem)
        if active { energyPolicy?.resetWorkClock() }
        synchronizeExecutionGate()
        if !active && jobControl.waitsForForeground { beginFallbackBackgroundTime() }
        if active { endFallbackBackgroundTime(); scheduleAutomaticRecoveryIfNeeded() }
        updateIdleTimer(); publishActivity()
    }

    func savingStateChanged() {
        if !busy, let local = pendingResult, library.pendingCapture?.id != local.id {
            // Another library view may have saved or discarded the adopted result.
            // Release only our reference; never alter a different pending capture.
            pendingResult = nil; hasPendingResult = false
            jobControl.cancelByUser() // Another view resolved this result; do not recreate it automatically.
            hasRecoverableWork = FileManager.default.fileExists(atPath: workspaceURL.appendingPathComponent("trabajo.json").path)
            state = hasRecoverableWork ? "Local work to be resumed" : "The library has already solved this pending save"
            notice = "Check the library to see the result of the save."
        }
        synchronizeExecutionGate()
        if library.savingState.phase == .paused { endFallbackBackgroundTime() }
        scheduleAutomaticRecoveryIfNeeded()
        updateIdleTimer(); publishActivity()
    }

    func cancel() {
        guard busy else { return }
        jobControl.cancelByUser()
        cancelling = true
        if executionLease == nil {
            ProcessingActivityCoordinator.shared.finish(id: generation, success: false, status: "Cancelled; original preserved")
        }
        if isSavingOwnResult { library.cancelSaving() }
        control?.cancel(); task?.cancel()
    }

    func leave() {
        // A view disappearing is not a user cancellation or an app lifecycle event.
        // The living job retains its controller; a relaunch registry is a separate layer.
        updateIdleTimer()
    }

    private func synchronizeExecutionGate() {
        guard busy, !cancelling, !expiredBySystem, jobControl.intent != .cancelled else { return }
        if jobControl.waitsForForeground && !jobControl.isManuallyPaused {
            pauseReason = "iOS did not grant run in the background. The work automatically continues when you return to Forma."
        } else if !jobControl.isManuallyPaused { pauseReason = "" }
        if pendingResult != nil && !isSavingOwnResult {
            pauseState = .init(phase: jobControl.shouldHoldWorker ? .pauseRequested : .running,
                               revision: pauseState.revision &+ 1)
        } else if isSavingOwnResult {
            if jobControl.shouldHoldWorker && !library.savingState.isPauseActive { library.pauseSaving() }
            else if !jobControl.shouldHoldWorker && library.savingState.isPauseActive { library.toggleSavingPause() }
        } else if let control {
            pauseState = jobControl.shouldHoldWorker ? control.requestPause() : control.resume()
        }
        updateIdleTimer(); publishActivity()
    }

    private func handleExecutionExpiration() {
        guard busy, !cancelling else { return }
        if jobControl.executionExpired() {
            expiredBySystem = true
            pauseReason = "iOS finished running in the background. The complete advance is saved; it will continue when you return to Forma."
            backgroundStatus = pauseReason
            // Expiration is not user cancellation. Release the model/worker and
            // recover through the enhancer's existing durable per-atlas checkpoint.
            if isSavingOwnResult { library.cancelSaving() }
            control?.cancel(); task?.cancel()
            beginFallbackBackgroundTime()
        } else {
            backgroundStatus = "iOS finished the background concession. CPU work continues while Forma is open."
            synchronizeExecutionGate()
        }
    }

    private func scheduleAutomaticRecoveryIfNeeded() {
        guard !busy, !isChecking, saved == nil, !library.isSaving,
              jobControl.shouldRecoverAutomatically else { return }
        Task { @MainActor [weak self] in
            guard let self, !self.busy, self.saved == nil, !self.library.isSaving else { return }
            switch self.jobControl.recoveryAction(hasPendingResult: self.pendingResult != nil) {
            case .retrySave: self.retrySave(automaticallyRecovering: true)
            case .resumeInference: self.start(automaticallyRecovering: true)
            case .none: break
            }
        }
    }

    func restartWork() {
        guard canRestartWork else { return }
        do {
            if FileManager.default.fileExists(atPath: workspaceURL.path) { try FileManager.default.removeItem(at: workspaceURL) }
            hasRecoverableWork = false; notice = "Advance pending restarted; original preserved."
            state = "Ready to create another copy"
        } catch { notice = error.localizedDescription }
    }

    private func ownsPendingCapture(_ pending: CaptureResult) -> Bool {
        guard pending.sourceScanID == record.id,
              let cleanup = pending.cleanupDirectory,
              cleanup.standardizedFileURL.resolvingSymlinksInPath() == workspaceURL.standardizedFileURL.resolvingSymlinksInPath(),
              let package = pending.modelPackageURL, let model = pending.modelURL else { return false }
        let root = workspaceURL.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        let packagePath = package.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        return packagePath.hasPrefix(root) && model.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(packagePath)
    }

    private func referencesWorkspace(_ pending: CaptureResult) -> Bool {
        let root = workspaceURL.standardizedFileURL.resolvingSymlinksInPath().path
        let urls = [pending.cleanupDirectory, pending.modelPackageURL, pending.modelURL, pending.captureDatasetURL]
            .compactMap { $0 } + pending.auxiliaryURLs
        return urls.contains { url in
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            return path == root || path.hasPrefix(root + "/")
        }
    }

    nonisolated private static func prepareLockedAccess(_ directory: URL, control: ProcessingControl) throws {
        let fm = FileManager.default
        try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: directory.path)
        guard let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { return }
        for case let file as URL in enumerator {
            try control.checkpoint()
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw RGBDDatasetError.invalid("The package contains an unsupported symbolic link.")
            }
            try fm.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        }
    }

    private func publishActivity() {
        guard busy else { return }
        let phase = isSavingOwnResult ? library.savingState.phase : pauseState.phase
        let pausedPhase = executionLease?.canContinueInBackground == true ? "paused" : "pausedForeground"
        let label: String = phase == .paused ? pausedPhase : (phase == .pauseRequested ? "pausing" : (isSavingOwnResult ? "saving" : "running"))
        let fraction: Double
        if isSavingOwnResult {
            let saving = library.savingTotalBytes > 0 ? Double(library.savingCompletedBytes) / Double(library.savingTotalBytes) : 0
            fraction = 0.9 + 0.1 * min(1, max(0, saving))
        } else { fraction = progress * 0.9 }
        lastActivityProgress = max(lastActivityProgress, fraction)
        let status = phase == .paused ? "Paused" : (phase == .pauseRequested ? "Pausing…" : (isSavingOwnResult ? library.savingStage : state))
        ProcessingActivityCoordinator.shared.update(id: generation, progress: lastActivityProgress,
            status: status, phase: label, energyLabel: energyStatus)
    }

    private func beginFallbackBackgroundTime() {
        guard busy, fallbackBackgroundTask == .invalid else { return }
        fallbackBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Pause Forma AI") { [weak self] in
            Task { @MainActor in self?.endFallbackBackgroundTime() }
        }
    }
    private func endFallbackBackgroundTime() {
        guard fallbackBackgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(fallbackBackgroundTask); fallbackBackgroundTask = .invalid
    }

    private func updateIdleTimer() {
        let phase = isSavingOwnResult ? library.savingState.phase : pauseState.phase
        let working = busy && !isSavingOwnResult && applicationActive && executionLease?.canContinueInBackground != true &&
            (phase == .running || phase == .pauseRequested)
        if working {
            if previousIdleTimer == nil { previousIdleTimer = UIApplication.shared.isIdleTimerDisabled }
            UIApplication.shared.isIdleTimerDisabled = true
        } else if let previousIdleTimer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
            self.previousIdleTimer = nil
        }
    }
}
