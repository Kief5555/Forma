import SwiftUI

/// Cached by the desktop store so closing the view does not discard a running copy.
@MainActor
final class DesktopGeometryRefinement: ObservableObject {
    @Published var settings = LiDARQualitySettings()
    @Published private(set) var busy = false
    @Published private(set) var status = "Ready"
    @Published private(set) var progress = 0.0
    @Published private(set) var saved: ScanRecord?
    @Published private(set) var error: String?
    @Published private(set) var phase: ProcessingControl.Phase = .running
    @Published private(set) var hasPendingSave = false
    let record: ScanRecord
    private let library: ScanStore
    private let canStart: () -> Bool
    private let setBusy: (Bool) -> Void
    private let onSave: (ScanRecord) -> Void
    private var gate: ProcessingControl?
    private var task: Task<Void, Never>?
    private var saving = false
    private var pendingResult: CaptureResult?
    var pendingCaptureID: UUID? { pendingResult?.id }

    init(record: ScanRecord, library: ScanStore, canStart: @escaping () -> Bool,
         setBusy: @escaping (Bool) -> Void, onSave: @escaping (ScanRecord) -> Void) {
        self.record = record; self.library = library; self.canStart = canStart
        self.setBusy = setBusy; self.onSave = onSave
    }

    func start() {
        guard !busy, canStart(), !library.isSaving, library.pendingCapture == nil else {
            error = "Finish the active process and save any outstanding results before starting another copy."; return
        }
        do { try settings.validate() } catch { self.error = error.localizedDescription; return }
        guard SavedScanRefinement.canRefine(scan: record, directory: library.directory(for: record)) else {
            error = "This capture does not retain a reusable LiDAR mesh."; return
        }
        beginWork()
        let selected = settings
        let control = ProcessingControl { [weak self] snapshot in
            Task { @MainActor in
                guard let self, self.busy, !self.saving else { return }
                self.phase = snapshot.phase
            }
        }
        gate = control
        task = Task {
            defer { finishWork() }
            do {
                let result = try await SavedScanRefinement.process(scan: record,
                    directory: library.directory(for: record), quality: selected, control: control) { [weak self] title, fraction in
                    Task { @MainActor in
                        guard let self, self.busy, !self.saving else { return }
                        self.status = title; self.progress = fraction
                    }
                }
                do {
                    try await Task.detached(priority: .utility) { try control.checkpoint() }.value
                    try Task.checkCancellation()
                } catch {
                    if let owned = result.cleanupDirectory { try? FileManager.default.removeItem(at: owned) }
                    throw error
                }
                pendingResult = result
                await save(result)
            } catch {
                status = error is CancellationError ? "Cancelled; original preserved" : "Error"
                self.error = error is CancellationError ? nil : error.localizedDescription
            }
        }
    }

    func retrySave() {
        guard !busy, canStart(), !library.isSaving, let result = pendingResult,
              library.pendingCapture?.id == result.id else { return }
        beginWork()
        task = Task { defer { finishWork() }; await save(result) }
    }

    func pause() {
        guard busy, phase == .running else { return }
        if saving { library.pauseSaving(); phase = library.savingState.phase }
        else if let gate { phase = gate.requestPause().phase }
    }
    func resume() {
        guard busy, phase == .paused || phase == .pauseRequested else { return }
        if saving { library.toggleSavingPause(); phase = library.savingState.phase }
        else if let gate { phase = gate.resume().phase }
    }
    func cancel() {
        guard busy else { return }
        phase = .cancelled; status = "Cancelling; original preserved"
        if saving { library.cancelSaving() }
        else { gate?.cancel(); task?.cancel() }
    }

    private func beginWork() {
        busy = true; setBusy(true); error = nil; saved = nil; progress = 0; phase = .running
        status = "Preparing a copy of the original"
    }
    private func finishWork() {
        busy = false; saving = false; gate = nil; task = nil; setBusy(false)
    }
    private func save(_ result: CaptureResult) async {
        saving = true; phase = .running; status = "Saving a new capture"
        if let output = await library.save(result, controlObserver: { [weak self] snapshot in
            Task { @MainActor in
                guard let self, self.busy, self.saving else { return }
                self.phase = snapshot.phase
            }
        }) {
            saved = output; pendingResult = nil; hasPendingSave = false
            progress = 1; status = "Copy Saved"; onSave(output)
        } else {
            hasPendingSave = true; status = "Save Pending"
            error = library.error ?? "The pending result and the original are preserved. Retry the save."
        }
    }
}

struct DesktopGeometryRefinementView: View {
    @ObservedObject var controller: DesktopGeometryRefinement
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ScrollView {
        VStack(alignment: .leading, spacing: 16) {
            Text("Reprocessing LiDAR geometry").font(.title2)
            Text("Another capture is saved and the original is preserved. Plan correction limits how much each vertex moves and retains edges and scale; it does not calibrate measurements or guarantee an exact scale. The relief smaller than tolerance can be confused with noise.")
                .font(.callout).foregroundStyle(.secondary)
            LiDARQualityControls(settings: $controller.settings, includeCaptureSettings: false).disabled(controller.busy)
            Text(controller.status).font(.headline)
                .accessibilityIdentifier("geometryRefinementStatus")
            if controller.busy {
                ProgressView(value: controller.progress)
                    .accessibilityLabel("Progress of reprocessing")
                    .accessibilityValue(controller.progress.formatted(.percent.precision(.fractionLength(0))))
                if controller.phase == .pauseRequested { Text("Pause requested; waiting for a checkpoint.").font(.caption) }
                if controller.phase == .paused { Text("Stop. Continue manually when you decide.").font(.caption) }
            }
            if let error = controller.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if let saved = controller.saved {
                Text("\(saved.vertexCount.formatted()) vertices · \(saved.faceCount.formatted()) triangles")
                if let stats = saved.statistics {
                    Text("Regions accepted: \(Int(stats["planarAcceptedRegions"] ?? 0)) · displaced vertices: \(Int(stats["planarMovedVertices"] ?? 0))")
                    Text("Maximum displacement: \(((stats["planarMaxDisplacementMeters"] ?? 0) * 1000).formatted()) mm")
                }
            }
            HStack {
                if controller.busy {
                    Button(controller.phase == .running ? "Pause" : "Continue") {
                        if controller.phase == .running { controller.pause() } else { controller.resume() }
                    }.disabled(controller.phase == .cancelled)
                    Button("Cancel and retain original", role: .destructive) { controller.cancel() }
                } else if controller.hasPendingSave {
                    Button("Retry Save") { controller.retrySave() }
                } else {
                    Button("Create copy with these settings") { controller.start() }.buttonStyle(.borderedProminent)
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if controller.busy {
                Text("Close this panel does not cancel work. Keep Forma open; you can return to these controls from capture.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(24).frame(minWidth: 570, idealWidth: 640)
        }.frame(maxHeight: 720)
    }
}
