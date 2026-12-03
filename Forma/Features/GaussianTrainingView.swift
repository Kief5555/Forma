import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct GaussianTrainingView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var trainer: GaussianTrainerService
    @State private var iterations = "3000"
    @State private var downscale = "1"
    @State private var selectingCheckpoint = false
    @State private var selectedCheckpoint: URL?
    @State private var copiedCheckpoint: URL?
    @State private var importError: String?
    let datasetURL: URL
    let initialCheckpointURL: URL?
    var onComplete: (CaptureResult) -> Void
    private let accent = Color(red: 1, green: 0.36, blue: 0.18)

    init(datasetURL: URL, initialCheckpointURL: URL? = nil, onComplete: @escaping (CaptureResult) -> Void) {
        self.datasetURL = datasetURL
        self.initialCheckpointURL = initialCheckpointURL
        self.onComplete = onComplete
        _trainer = StateObject(wrappedValue: GaussianJobRegistry.shared.trainer(datasetURL: datasetURL))
    }

    init(session: GaussianRecoverySession, onComplete: @escaping (CaptureResult) -> Void) {
        self.datasetURL = session.datasetURL
        self.initialCheckpointURL = session.checkpointURL
        self.onComplete = onComplete
        _trainer = StateObject(wrappedValue: GaussianJobRegistry.shared.trainer(session: session))
        _iterations = State(initialValue: String(session.targetIterations))
        _downscale = State(initialValue: String(session.downscale))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Image(systemName: "sparkles.rectangle.stack").font(.system(size: 45, weight: .light)).foregroundStyle(accent)
                    Text("Gaussian Splatting").font(.largeTitle.bold())
                    Text("Train a Gaussian model from your calibrated photos using this device’s GPU.")
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 8) {
                        Label(trainer.energyLabel, systemImage: "bolt")
                            .font(.subheadline).foregroundStyle(accent)
                        Text("No pauses for memory or temperature warnings and no additional waits between steps. Save the progress periodically. You can pause manually whenever you want.")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(trainer.executionNotice).font(.caption).foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Training Settings").font(.headline)
                        Menu("Apply quick adjustment") {
                            ForEach(GaussianTrainingPreset.allCases) { preset in
                                Button(preset.title) {
                                    preset.apply(iterations: &iterations, downscale: &downscale,
                                                 preservingScale: trainer.checkpointURL != nil || selectedCheckpoint != nil)
                                }
                            }
                        }.accessibilityIdentifier("gaussianQualityPresets")
                        Text(GaussianTrainingPreset.explanation).font(.caption).foregroundStyle(.secondary)
                        if trainer.checkpointURL != nil || selectedCheckpoint != nil {
                            Text("When continuing, quick settings change only the steps and retain the current factor. You must match the checkpoint.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Text("Iteration objective")
                            Spacer()
                            TextField("3000", text: $iterations).keyboardType(.numberPad).multilineTextAlignment(.trailing).frame(width: 110)
                        }
                        HStack {
                            Text("Reduction factor")
                            Spacer()
                            TextField("1", text: $downscale).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                        }
                        Text("1 uses all the resolution captured. 2 reduces each axis by half. More resolution needs more memory and time. No capture quotas or Gaussian quotas are imposed.")
                            .font(.caption).foregroundStyle(.secondary)
                        Button(selectedCheckpoint == nil ? "Select checkpoint to continue" : "Checkpoint Selected") { selectingCheckpoint = true }
                            .font(.subheadline).foregroundStyle(accent)
                    }
                    .padding(20).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 20))
                    .disabled(trainer.phase == .running || trainer.phase == .paused || trainer.phase == .exporting)
                    VStack(alignment: .leading, spacing: 12) {
                        Text(trainer.message).font(.subheadline)
                        if trainer.iteration > 0 {
                            Text("\(trainer.iteration) steps · \(trainer.splatCount.formatted()) Gaussians")
                                .font(.system(.title3, design: .monospaced))
                            Text(String(format: "%.0f ms per step", trainer.milliseconds)).font(.caption).foregroundStyle(.secondary)
                        }
                        if trainer.phase == .running || trainer.phase == .exporting {
                            ProgressView(value: trainer.progressFraction).tint(accent)
                                .accessibilityIdentifier("gaussianTrainingProgress")
                            Text(trainer.progressFraction, format: .percent.precision(.fractionLength(0)))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if trainer.pauseRequested {
                            Text("Pausing at the end of the current block and saving the checkpoint…")
                                .font(.caption).foregroundStyle(accent)
                        }
                        if trainer.memoryWarningCount > 0 {
                            Text("Memory warnings: \(trainer.memoryWarningCount) . The training continues to the chosen resolution.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        actions
                    }
                    if let checkpoint = trainer.checkpointURL {
                        ShareLink(item: checkpoint) { Label("Share Checkpoint", systemImage: "square.and.arrow.up") }
                            .font(.subheadline).foregroundStyle(accent)
                    }
                    Text("The PLY viewer retains grade 3 spherical harmonics; complementary SPLAT uses grade 0 base color. Splatts are not a printable mesh or certify metric accuracy. iOS retains control of memory, temperature, and background execution.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(24)
            }
            .background(Color(red: 0.063, green: 0.067, blue: 0.075))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }.foregroundStyle(.white)
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            selectedCheckpoint = selectedCheckpoint ?? initialCheckpointURL
        }
        .onDisappear {
            if let copiedCheckpoint { try? FileManager.default.removeItem(at: copiedCheckpoint) }
        }
        .fileImporter(isPresented: $selectingCheckpoint, allowedContentTypes: [.data]) { result in
            if case .success(let url) = result {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let local = FileManager.default.temporaryDirectory.appendingPathComponent("Forma-checkpoint-\(UUID().uuidString).ckpt")
                do {
                    try FileManager.default.copyItem(at: url, to: local)
                    if let copiedCheckpoint { try? FileManager.default.removeItem(at: copiedCheckpoint) }
                    copiedCheckpoint = local; selectedCheckpoint = local
                } catch { importError = "Couldn’t import the checkpoint: \(error.localizedDescription)" }
            } else if case .failure(let error) = result { importError = error.localizedDescription }
        }
        .alert("Checkpoint", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
            Button("OK") { importError = nil }
        } message: { Text(importError ?? "") }
    }

    @ViewBuilder private var actions: some View {
        switch trainer.phase {
        case .settings, .failed, .ready:
            if let result = trainer.result, trainer.phase == .ready {
                Button { onComplete(result) } label: { Label("Save Gaussian Model", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(accent)
            }
            Button {
                let count = Int(iterations) ?? 0
                let reduction = Float(downscale.replacingOccurrences(of: ",", with: ".")) ?? 0
                trainer.start(datasetURL: datasetURL, iterations: count, downscale: reduction,
                              resumeURL: trainer.checkpointURL ?? selectedCheckpoint)
            } label: {
                Text(trainer.phase == .ready ? "Continue from checkpoint" : "Train on this iPhone").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).tint(accent)
        case .running:
            HStack {
                Button("Pause and Save Status") { trainer.pause() }.buttonStyle(.bordered).disabled(trainer.pauseRequested)
                Button("Finish and export") { trainer.stopAndExport() }.buttonStyle(.borderedProminent).tint(accent).disabled(trainer.pauseRequested)
            }
            Button("Stop and store state") { trainer.cancel() }.font(.caption)
        case .paused:
            HStack {
                Button("Continue") { trainer.resume() }
                    .buttonStyle(.borderedProminent).tint(accent).disabled(trainer.pauseRequested)
                Button("Export") { trainer.stopAndExport() }.buttonStyle(.bordered).disabled(trainer.pauseRequested)
            }
            Button("Stop and store state") { trainer.cancel() }.font(.caption)
        case .exporting:
            EmptyView()
        }
    }
}
