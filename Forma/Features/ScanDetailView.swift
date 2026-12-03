import SwiftUI

struct ScanDetailView: View {
    @EnvironmentObject private var store: ScanStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var textSize
    var scan: ScanRecord
    @State private var wireframe = false
    @State private var showingShare = false
    @State private var showingExporter = false
    @State private var confirmDelete = false
    @State private var integrity: String?
    @State private var verifying = false
    @State private var measuring = false
    @State private var measuredDistance: Float?
    @AppStorage private var measurementScale: Double
    @State private var showTexture = true
    @State private var expandedPreview = false
    @State private var studioMeasuring = false
    @State private var training = false
    @State private var isDetailVisible = false
    @State private var generatedScan: ScanRecord?
    @State private var sharingSources: [URL] = []
    @State private var preparingSources = false
    @State private var localError: String?
    @StateObject private var refinement = ScanRefinementViewModel()
    @State private var sendingToMac = false
    @State private var gaussianOnMac = false
    @State private var localAI = false
    @State private var aiSaved: ScanRecord?
    @State private var sendAfterAI = false

    init(scan: ScanRecord) {
        self.scan = scan
        _measurementScale = AppStorage(wrappedValue: 1, ModelMeasurement.scaleKey(for: scan.id))
    }

    var body: some View {
        ZStack {
            FormaStyle.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 23) {
                    VStack(alignment: .leading, spacing: 7) {
                        Eyebrow(text: modelKind)
                        Text(scan.name)
                            .font(.system(.title, design: .serif))
                            .foregroundStyle(FormaStyle.cream)
                            .accessibilityAddTraits(.isHeader)
                        Text(scan.createdAt.formatted(date: .long, time: .shortened))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 24).fill(FormaStyle.panel)
                        if refinement.isRunning {
                            VStack(spacing: 12) {
                                ProgressView(value: refinement.progress).tint(FormaStyle.accent)
                                Text(refinement.status).font(.caption).foregroundStyle(FormaStyle.cream)
                            }.padding(30)
                        } else if !isDetailVisible || expandedPreview || localAI || training || showingExporter {
                            // NavigationStack retains ancestor screens. Drop their
                            // renderers too, so a descendant can train without
                            // retaining an earlier model's textures in memory.
                            Color.clear
                        } else if let url = store.gaussianURL(for: scan) {
                            GaussianPreview(modelURL: url, captureDatasetURL: store.datasetURL(for: scan)).clipShape(RoundedRectangle(cornerRadius: 24))
                        } else if let url = store.modelURL(for: scan) {
                            MeasurementPreview(modelURL: url, measuring: measuring, wireframe: wireframe, showTexture: showTexture) { measuredDistance = $0 }
                                .clipShape(RoundedRectangle(cornerRadius: 24))
                        }
                    }.frame(height: 330).accessibilityIdentifier("modelPreview")
                        .overlay(alignment: .topTrailing) {
                            Button { studioMeasuring = false; expandedPreview = true } label: {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.headline)
                                    .frame(width: 44, height: 44)
                            }.buttonStyle(.glass).buttonBorderShape(.circle).tint(.primary).padding(12).accessibilityLabel("Open Full Screen Viewer")
                                .accessibilityIdentifier("expandModel")
                                .disabled(refinement.isRunning)
                        }
                    if scan.gaussianModelFile == nil {
                        Button("Measure in 3D", systemImage: "ruler") {
                            studioMeasuring = true
                            expandedPreview = true
                        }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .disabled(refinement.isRunning || scan.modelFile == nil)
                        .accessibilityIdentifier("measureInStudio")
                        if (scan.statistics?["texturedFaces"] ?? 0) > 0 || scan.mode == .object {
                            Toggle(isOn: $showTexture) {
                                Label("Show photographic texture", systemImage: "photo.on.rectangle.angled").font(.subheadline)
                            }.tint(FormaStyle.accent).accessibilityIdentifier("textureToggle")
                        }
                        Toggle(isOn: $wireframe) {
                        Label("View mesh structure", systemImage: "triangle").font(.subheadline)
                    }.tint(FormaStyle.accent).accessibilityIdentifier("wireframeToggle")
                    Toggle(isOn: $measuring) {
                        Label("Measure between two points", systemImage: "ruler").font(.subheadline)
                    }.tint(FormaStyle.accent).accessibilityIdentifier("measureToggle")
                    }
                    if measuring {
                        VStack(alignment: .leading, spacing: 7) {
                            let unit: ModelMeasurement.Unit = scan.mode == .object ? .millimeters : .meters
                            Text(unit.label(measuredDistance, scale: measurementScale))
                                .font(.system(size: 23, weight: .medium, design: .monospaced)).foregroundStyle(FormaStyle.accent)
                                .accessibilityIdentifier("measurementResult")
                            Text("Model estimate").font(.caption).foregroundStyle(FormaStyle.muted)
                        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                            .background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 15))
                    }
                    let metricsLayout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10))
                        : AnyLayout(HStackLayout(spacing: 10))
                    metricsLayout {
                        metric(scan.gaussianModelFile != nil ? Int(scan.statistics?["splats"] ?? 0).formatted() : scan.faceCount > 0 ? scan.faceCount.formatted() : "USDZ",
                            scan.gaussianModelFile != nil ? "GAUSSIANS" : scan.faceCount > 0 ? "TRIANGLES" : "3D MODEL")
                        metric(scan.gaussianModelFile != nil ? Int(scan.statistics?["steps"] ?? 0).formatted() : scan.vertexCount > 0 ? scan.vertexCount.formatted() : scan.mode.title,
                            scan.gaussianModelFile != nil ? "ITERATIONS" : scan.vertexCount > 0 ? "VERTICES" : "CAPTURE")
                        metric("Local", "PROCESSING")
                    }
                    if !scan.note.isEmpty {
                        Text(scan.note).font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(4)
                    }
                    if scan.mode == .lidar, !scan.isDemo, scan.gaussianModelFile == nil, store.datasetURL(for: scan) == nil {
                        Text(scan.sourceScanID == nil
                            ? "This capture was saved without calibrated photographs. Make a new capture in Spaces to obtain photographic texture and train Gaussians."
                            : "This version does not duplicate calibrated photographs. See their original capture to access available sources.")
                            .font(.system(size: 12)).foregroundStyle(FormaStyle.cream).lineSpacing(4)
                            .padding(16).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 14))
                    }
                    if let data = scan.statistics, let coverage = data["textureCoverage"] {
                        VStack(alignment: .leading, spacing: 9) {
                            Eyebrow(text: "Photo Texture")
                            Text("\(Int((coverage*100).rounded())) % faces with valid observation")
                                .font(.system(size: 15, weight: .medium)).foregroundStyle(FormaStyle.cream)
                            ProgressView(value: coverage).tint(FormaStyle.accent)
                            Text("\(Int(data["keyframes"] ?? 0)) photographs · up to \(Int(data["maxImageWidth"] ?? 0)) × \(Int(data["maxImageHeight"] ?? 0)) px")
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(FormaStyle.muted)
                            if let materials = data["atlasMaterialCount"], let sources = data["sourceTextureCount"], sources > 0 {
                                Text("\(Int(sources)) textured photos · \(Int(materials)) visualization textures · native pixels")
                                    .font(.system(size: 11)).foregroundStyle(FormaStyle.muted)
                            }
                            if let adjusted = data["adjustedPhotoCount"], adjusted > 0 {
                                Text("Exposure adjusted in \(Int(adjusted)) photos with verification in reserved samples.")
                                    .font(.system(size: 11)).foregroundStyle(FormaStyle.muted)
                            }
                            Text("It indicates observation of the faces of this mesh, not the percentage of the world caught nor its accuracy.")
                                .font(.system(size: 10)).foregroundStyle(FormaStyle.muted)
                        }.padding(18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 16))
                    }
                    if scan.gaussianModelFile == nil, scan.modelFile.map({ ["obj", "usdz"].contains(URL(fileURLWithPath: $0).pathExtension.lowercased()) }) == true,
                       (scan.statistics?["texturedFaces"] ?? 0) > 0 {
                        VStack(alignment: .leading, spacing: 12) {
                            Eyebrow(text: "Local AI / offline")
                            Text("Restore texture").font(.system(size: 23, design: .serif))
                            Text("Process a copy with Real-ESRGAN inside Forma. Keep the mesh and photos; you can compare the appearance with the original.")
                                .font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(4)
                            PrimaryButton(title: "Restore texture with AI", symbol: "sparkles") { localAI = true }
                                .disabled(refinement.isRunning || store.isSaving || store.pendingCapture != nil)
                                .accessibilityIdentifier("restoreLocalAITexture")
                        }.padding(18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if SavedScanRefinement.canRefine(scan: scan, directory: store.directory(for: scan)) {
                        VStack(alignment: .leading, spacing: 12) {
                            Eyebrow(text: "Local improvements")
                            Text(store.datasetURL(for: scan) == nil ? "Refine mesh continuity" : "Reprocess textures and mesh")
                                .font(.system(size: 23, design: .serif))
                            Text("Creates a new version and retains this capture. It binds compatible edges and allows to correct noise in flat regions; when calibrated photos exist, re-project them on the resulting geometry.")
                                .font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(4)
                            LiDARQualityControls(settings: $refinement.quality, includeCaptureSettings: false).disabled(refinement.isRunning)
                            if let metrics = scan.statistics, metrics["planarCorrectionRequested"] == 1 {
                                Text("Plans accepted: \(Int(metrics["planarAcceptedRegions"] ?? 0)) · corrected vertices: \(Int(metrics["planarMovedVertices"] ?? 0)) . Maximum displacement: \((metrics["planarMaxDisplacementMeters"] ?? 0) * 1000, specifier: "%.2f") mm.")
                                    .font(.caption).foregroundStyle(FormaStyle.muted)
                            }
                            if refinement.isRunning {
                                ProgressView(value: refinement.progress).tint(FormaStyle.accent)
                                Text(refinement.status).font(.caption)
                                Button("Cancel Processing") { refinement.cancel() }
                                    .font(.system(size: 12)).accessibilityIdentifier("cancelRefinement")
                            } else {
                                PrimaryButton(title: "Reprocess with improvements", symbol: "slider.horizontal.3") { refineSavedCapture() }
                                    .disabled(store.isSaving || store.pendingCapture != nil)
                                    .accessibilityIdentifier("refineSavedScan")
                            }
                        }.padding(18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 18))
                    }
                    if let sourceID = scan.sourceScanID, let original = store.scans.first(where: { $0.id == sourceID }) {
                        Button { generatedScan = original } label: {
                            Label("Open Original Capture", systemImage: "square.stack.3d.up")
                                .font(.system(size: 13)).frame(maxWidth: .infinity)
                        }.accessibilityIdentifier("openOriginalScan")
                    }
                    if store.datasetURL(for: scan) != nil {
                        VStack(alignment: .leading, spacing: 12) {
                            Eyebrow(text: "Forma Desktop / Hybrid Processing")
                            Text("Processing source files on Mac").font(.system(size: 23, design: .serif))
                            Text("Send the pictures, depth and original mesh to perform the heavy work on your computer. The iPhone capture is preserved.")
                                .font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(4)
                            PrimaryButton(title: "Send to Forma Desktop", symbol: "desktopcomputer") { sendingToMac = true }
                                .disabled(store.isSaving || refinement.isRunning).accessibilityIdentifier("sendToMac")
                        }.padding(18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 18))
                        VStack(alignment: .leading, spacing: 12) {
                            Eyebrow(text: "Local photometric reconstruction")
                            Text("Take the capture further.").font(.system(size: 24, design: .serif))
                            Text("Optimize 3D Gaussians on the iPhone's GPU using the calibrated photos and cameras you've already saved. You can choose resolution and iterations and continue from a checkpoint.")
                                .font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(4)
                            PrimaryButton(title: scan.gaussianModelFile == nil ? "Train Gaussian Splatting" : "Continue training", symbol: "sparkles") { training = true }
                                .disabled(store.pendingCapture != nil || store.isSaving || refinement.isRunning)
                                .accessibilityIdentifier("trainGaussian")
                            Button { gaussianOnMac = true } label: {
                                Label("Train Gaussian on Mac", systemImage: "desktopcomputer")
                                    .font(.system(size: 13)).frame(maxWidth: .infinity)
                            }.disabled(store.isSaving || refinement.isRunning).accessibilityIdentifier("trainGaussianOnMac")
                            Button {
                                preparingSources = true
                                Task {
                                    do { sharingSources = [try await store.exportDataset(scan)] }
                                    catch { localError = error.localizedDescription }
                                    preparingSources = false
                                }
                            } label: {
                                Label(preparingSources ? "Preparing originals…" : "Export photos, depth and cameras", systemImage: "square.and.arrow.up")
                                    .font(.system(size: 12)).frame(maxWidth: .infinity)
                            }.disabled(preparingSources).accessibilityIdentifier("exportSources")
                            if preparingSources || store.isSaving { ProgressView().tint(FormaStyle.accent) }
                        }.padding(18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 18))
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Eyebrow(text: "Files")
                        ForEach(scan.exports.filter { $0 != "captura.json" }, id: \.self) { name in
                            ShareLink(item: store.directory(for: scan).appendingPathComponent(name)) {
                                HStack {
                                    Image(systemName: "doc").foregroundStyle(FormaStyle.accent)
                                    Text(name).font(.system(size: 12, design: .monospaced)).foregroundStyle(FormaStyle.cream).lineLimit(2)
                                    Spacer()
                                    Image(systemName: "square.and.arrow.up").foregroundStyle(FormaStyle.muted)
                                }.padding(14).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    PrimaryButton(title: "Share All Files", symbol: "square.and.arrow.up") { showingShare = true }
                        .accessibilityIdentifier("shareAll")
                    Button {
                        verifying = true
                        Task {
                            do { integrity = try await store.verify(scan) ? "Files verified. The SHA-256 checksums match." : "Some files are missing or have changed." }
                            catch { integrity = "Couldn’t verify files: \(error.localizedDescription)" }
                            verifying = false
                        }
                    } label: {
                        HStack {
                            if verifying { ProgressView() } else { Image(systemName: "checkmark.shield") }
                            Text(verifying ? "Verifying…" : "Verify Integrity")
                        }.font(.system(size: 13)).frame(maxWidth: .infinity)
                    }.disabled(verifying).accessibilityIdentifier("verifyIntegrity")
                    if let integrity { Text(integrity).font(.caption).foregroundStyle(FormaStyle.cream).accessibilityIdentifier("integrityResult") }
                    Text("The measurements are estimates. The report and the integrity fingerprints do not certify precision or chain of custody. STL does not store units; the Forma files use meters.")
                        .font(.system(size: 10)).foregroundStyle(FormaStyle.muted).lineSpacing(4)
                }
                .frame(maxWidth: 780, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
        }
            .navigationTitle("Scan Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarVisibility(.hidden, for: .tabBar)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showingExporter = true
                    } label: {
                        Label("Export Scan", systemImage: "square.and.arrow.up")
                    }
                    .disabled(refinement.isRunning)
                    .accessibilityIdentifier("openScanExporter")
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button(role: .destructive) { confirmDelete = true } label: {
                            Label("Delete Capture", systemImage: "trash")
                        }
                        .disabled(refinement.isRunning)
                    } label: {
                        Label("Scan Actions", systemImage: "ellipsis")
                    }
                    .accessibilityIdentifier("scanActions")
                }
            }
            .sheet(isPresented: $showingExporter) {
                ScanExportView(source: ScanExportSource(scan: scan, store: store))
            }
            .sheet(isPresented: $showingShare) { ActivitySheet(items: store.files(for: scan)) }
            .sheet(isPresented: $localAI, onDismiss: {
                if let saved = aiSaved { generatedScan = saved; aiSaved = nil }
                else if sendAfterAI { sendAfterAI = false; sendingToMac = true }
            }) {
                LocalAITextureView(record: scan, library: store, onSaved: { aiSaved = $0 },
                    onUseMac: store.datasetURL(for: scan) == nil ? nil : { sendAfterAI = true; localAI = false })
            }
            .sheet(isPresented: $sendingToMac) {
                let source = store.datasetSource(for: scan) ?? scan
                HybridDeliveryView(scan: source, directory: store.directory(for: source), initialDestination: nil)
            }
            .sheet(isPresented: $gaussianOnMac) {
                let source = store.datasetSource(for: scan) ?? scan
                HybridGaussianSetupView(scan: source, directory: store.directory(for: source))
            }
            .sheet(isPresented: Binding(get: { !sharingSources.isEmpty }, set: { if !$0 { sharingSources = [] } })) { ActivitySheet(items: sharingSources) }
            .fullScreenCover(isPresented: $expandedPreview) {
                if let url = store.gaussianURL(for: scan) ?? store.modelURL(for: scan) {
                    ModelStudioView(modelURL: url, scanID: scan.id, mode: scan.mode, isGaussian: scan.gaussianModelFile != nil,
                                    hasTexture: (scan.statistics?["texturedFaces"] ?? 0) > 0 || scan.mode == .object,
                                    isDemo: scan.isDemo, captureDatasetURL: store.datasetURL(for: scan),
                                    startsMeasuring: studioMeasuring)
                }
            }
            .fullScreenCover(isPresented: $training) {
                if let dataset = store.datasetURL(for: scan) {
                    GaussianTrainingView(datasetURL: dataset, initialCheckpointURL: scan.gaussianModelFile == nil ? nil : store.directory(for: scan).appendingPathComponent("modelo/entrenamiento.ckpt")) { result in
                        training = false
                        Task { if let saved = await store.save(result) { generatedScan = saved } }
                    }
                }
            }
            .navigationDestination(item: $generatedScan) { ScanDetailView(scan: $0) }
            .onAppear { isDetailVisible = true }
            .onChange(of: refinement.saved?.id) { _, _ in
                if let saved = refinement.saved { generatedScan = saved }
            }
            .onChange(of: refinement.error) { _, error in
                if let error { localError = error }
            }
            .onDisappear {
                isDetailVisible = false
                refinement.cancel()
            }
            .alert("Couldn’t complete the operation.", isPresented: Binding(get: { localError != nil }, set: { if !$0 { localError = nil } })) {
                Button("OK", role: .cancel) { localError = nil }
            } message: { Text(localError ?? "") }
            .confirmationDialog("Delete this capture and your local files?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Capture", role: .destructive) { store.delete(scan); if store.error == nil { dismiss() } }
            }
    }

    private var modelKind: String {
        if scan.isDemo { return "Sample Model" }
        if scan.statistics?["localAITextureRestoration"] == 1 { return "AI-Restored Texture" }
        if scan.gaussianModelFile != nil { return "Gaussian Splatting" }
        if scan.mode == .lidar && (scan.statistics?["texturedFaces"] ?? 0) == 0 { return "LiDAR Mesh" }
        return scan.mode.subtitle
    }

    private func refineSavedCapture() {
        refinement.start(scan: scan, store: store)
    }

    private func metric(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(value).font(.headline).monospacedDigit()
            Text(label).font(.caption.monospaced()).tracking(0.5).foregroundStyle(FormaStyle.muted)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(13).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 13))
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    var items: [URL]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
