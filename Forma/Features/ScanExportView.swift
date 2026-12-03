import SwiftUI

struct ScanExportView: View {
    let source: ScanExportSource
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String
    @State private var settings = ScanExportSettings()
    @State private var progress: ScanExporter.Progress?
    @State private var job: Task<Void, Never>?
    @State private var readyFile: URL?
    @State private var error: String?

    init(source: ScanExportSource) {
        self.source = source
        _selection = State(initialValue: source.options.first?.id ?? "")
    }

    private var option: ScanExportOption? { source.options.first { $0.id == selection } }

    var body: some View {
        #if os(iOS)
        NavigationStack {
            form
                .navigationTitle("Export Scan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { dismiss() }
                    }
                }
        }
        #else
        VStack(spacing: 0) {
            HStack {
                Text("Export Scan").font(.title2.weight(.semibold))
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            form
        }
        .frame(minWidth: 430, minHeight: 340)
        #endif
    }

    private var form: some View {
        Form {
            if let option {
                Section {
                    Picker("Format", selection: $selection) {
                        ForEach(source.options) { option in
                            Text(option.title).tag(option.id)
                        }
                    }
                    .accessibilityIdentifier("exportFormat")
                } header: {
                    Text(source.name)
                } footer: {
                    Text(option.summary)
                }
                .disabled(job != nil)

                if option.kind.usesCoordinates {
                    Section {
                        Picker("Units", selection: $settings.unit) {
                            ForEach(ScanExportSettings.Unit.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("Up Axis", selection: $settings.axis) {
                            ForEach(ScanExportSettings.Axis.allCases) { Text($0.rawValue).tag($0) }
                        }
                        if option.kind == .xyz {
                            Picker("Sample Density", selection: $settings.density) {
                                ForEach(ScanExportSettings.DepthDensity.allCases) { Text($0.rawValue).tag($0) }
                            }
                        }
                    } footer: {
                        if option.kind == .stl {
                            Text("Set the same units in your slicer. Check the surface for openings before printing.")
                        } else if option.kind == .xyz {
                            Text("Exports measured points with medium or high confidence when the capture includes confidence data.")
                        }
                    }
                    .disabled(job != nil)
                }

                Section {
                    if job != nil {
                        if let progress, let fraction = progress.fraction {
                            ProgressView(progress.stage, value: fraction)
                        } else {
                            ProgressView(progress?.stage ?? "Preparing export…")
                        }
                        Button("Cancel Export", role: .cancel) { job?.cancel() }
                    } else if let url = readyFile {
                        ShareLink(item: url) {
                            Label("Share File", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("sharePreparedExport")
                        Text(url.lastPathComponent).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("preparedExportFilename")
                    } else {
                        Button { prepare(option) } label: {
                            Label("Prepare File", systemImage: "arrow.down.doc")
                        }
                        .accessibilityIdentifier("prepareExport")
                    }
                    if let error {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.secondary)
                    }
                }
            } else {
                ContentUnavailableView("No Exportable Files", systemImage: "doc.questionmark")
            }
        }
        .formStyle(.grouped)
        .onChange(of: selection) {
            readyFile = nil
            error = nil
            if option?.kind == .stl { settings = .init(unit: .millimeters, axis: .z) }
            else { settings = .init() }
        }
        .onChange(of: settings) {
            readyFile = nil
            error = nil
        }
        .onDisappear { job?.cancel() }
    }

    private func prepare(_ option: ScanExportOption) {
        let settings = settings
        let name = source.name
        error = nil
        progress = nil
        job = Task {
            defer {
                progress = nil
                job = nil
            }
            do {
                let url = try await ScanExporter.prepare(option, name: name, settings: settings) { update in
                    Task { @MainActor in
                        if job != nil { progress = update }
                    }
                }
                try Task.checkCancellation()
                readyFile = url
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
