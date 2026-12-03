import SwiftUI
import AppKit
import Network
import Darwin

struct DesktopContentView: View {
    @ObservedObject var store: DesktopStore
    @State private var fps = 60
    @State private var showsDiagnostics = false
    @State private var previewMode = DesktopPreviewMode.original
    @State private var photogrammetry: DesktopJob?
    @State private var localAI: DesktopJob?
    @State private var gaussian: DesktopJob?
    @State private var geometryRefinement: DesktopJob?
    @State private var exporting: DesktopJob?
    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Forma Desktop").font(.largeTitle.weight(.semibold))
                Text("iPhone · local processing sources on your Mac").foregroundStyle(.secondary)
                Button("Import RGB-D Folder…") { store.chooseImport() }.disabled(store.isImporting)
                if store.isImporting { ProgressView("Copying originals…") }
                if store.library.pendingCapture != nil, !store.library.isSaving {
                    Text("There is an unsaved result; your files are preserved.").font(.caption)
                    Button("Retry Saved Pending") { store.retrySave() }
                }
                ReceiverPanel(receiver: store.receiver, start: { store.stopReception(); store.receive() },
                              usb: store.receiveUSB, stopUSB: store.stopUSBReception, stop: store.stopReception)
                if let active = store.activeGaussianJob {
                    DesktopGaussianStatus(controller: store.gaussianController(for: active)) { gaussian = active }
                }
                List(selection: $store.selectedID) {
                    ForEach(store.jobs) { job in
                        VStack(alignment: .leading) {
                            Text(job.title).fontWeight(.medium)
                            if job.processingRequest?.kind == .gaussian {
                                Label("Hybrid Gaussian Training", systemImage: "sparkles").font(.caption).foregroundStyle(.secondary)
                            }
                            Text(job.stateTitle).font(.caption).foregroundStyle(.secondary)
                            if job.state == "Procesando" { ProgressView(value: job.progress) }
                        }.tag(job.id)
                    }
                }
            }.padding().navigationSplitViewColumnWidth(min: 280, ideal: 330)
        } detail: {
            if let job = store.selected {
                VStack(alignment: .leading, spacing: 14) {
                    Text(job.title).font(.title)
                    Text(job.stateTitle + " · " + job.status).foregroundStyle(.secondary)
                    if let request = job.processingRequest, request.kind == .gaussian {
                        Text("Requested from iPhone · \(request.iterations ?? 3000) steps · reduction factor \(request.downscale ?? 1, specifier: "%g")")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    DesktopSavingPanel(library: store.library)
                    if ["Procesando", "Pausando", "Pausado"].contains(job.state), !store.library.isSaving {
                        ProgressView(value: job.progress)
                        HStack {
                            if job.state == "Pausado" || job.state == "Pausando" { Button("Resume") { store.resume(job.id) } }
                            else { Button("Pause") { store.pause() } }
                            Button("Cancel Processing", role: .destructive) { store.cancel() }
                        }
                    } else if job.state == "Guardado pendiente" { Button("Retry Save") { store.retrySave() } }
                    else if job.resultID == nil { Button("Process from originals") { store.resume(job.id) } }
                    Button("Full / Raw photographic reconstruction…") { photogrammetry = job }
                        .disabled(!store.canStartPhotogrammetry)
                    if FileManager.default.fileExists(atPath: URL(fileURLWithPath: job.sourcePath).appendingPathComponent("dataset/dataset.json").path) {
                        Button("Train Gaussian Splatting on Mac…") { gaussian = job }
                            .disabled(!store.canStartPhotogrammetry && !store.gaussianBusy)
                    }
                    if let record = store.record(job), let model = store.library.modelURL(for: record) {
                        if let source = record.sourceScanID, let original = store.jobs.first(where: { $0.resultID == source }) {
                            HStack {
                                Text(record.gaussianModelFile == nil
                                     ? ((record.statistics?["refinedFromSavedCapture"] ?? 0) == 1 ? "Copy with refined geometry · original preserved" : "Copy with AI · original geometry preserved")
                                     : "Gaussian representation · original preserved sources").font(.caption).foregroundStyle(.secondary)
                                Button("Open Original") { store.selectedID = original.id }
                            }
                        }
                        if LocalAIModelRestoration.supports(model) {
                            Button("Restore texture with local AI…") { localAI = job }.disabled(!store.canStartPhotogrammetry)
                        }
                        if SavedScanRefinement.canRefine(scan: record, directory: store.library.directory(for: record)) {
                            Button(store.isRefiningGeometry(job) ? "See geometry reprocessing…" : "Refine geometry and walls…") { geometryRefinement = job }
                                .disabled(!store.canStartPhotogrammetry && !store.isRefiningGeometry(job))
                        }
                        HStack {
                            if record.gaussianModelFile == nil {
                                Picker("View", selection: $previewMode) { ForEach(DesktopPreviewMode.allCases) { Text($0.title).tag($0) } }
                            }
                            Picker("Screen objective", selection: $fps) {
                                ForEach([30, 60, 120].filter { $0 <= (NSScreen.main?.maximumFramesPerSecond ?? 60) }, id: \.self) { Text("\($0) FPS").tag($0) }
                            }.frame(width: 240)
                            Toggle("Diagnostics", isOn: $showsDiagnostics).toggleStyle(.checkbox)
                        }
                        if localAI == nil && photogrammetry == nil && gaussian == nil && geometryRefinement == nil && exporting == nil {
                            if let splat = store.library.gaussianURL(for: record) {
                                DesktopGaussianViewer(modelURL: splat, captureDatasetURL: URL(fileURLWithPath: job.sourcePath).appendingPathComponent("dataset"),
                                                      targetFPS: fps, showsDiagnostics: showsDiagnostics)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                            } else {
                                DesktopModelViewer(meshURL: store.library.directory(for: record).appendingPathComponent("malla.json"), modelURL: model,
                                    mode: previewMode, targetFPS: fps, showsDiagnostics: showsDiagnostics).frame(maxWidth: .infinity, maxHeight: .infinity)
                            }
                        } else {
                            ContentUnavailableView("Viewer at rest", systemImage: "cpu", description: Text("Resources are available for local processing."))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        Text(record.gaussianModelFile == nil
                            ? "Original Texture uses all of its pixels. Light texture reduces only screen copies; export retains the originals. FPS lens depends on display and GPU; does not change sensor data."
                            : "Gaussian Metal Viewer with spherical SH3 harmonics. PLY retains coefficients; the SPLAT plugin uses base color. Turns and expands to explore.")
                            .font(.caption).foregroundStyle(.secondary)
                        HStack {
                            Button("Show exports in Finder") { NSWorkspace.shared.open(store.library.directory(for: record)) }
                            Button { exporting = job } label: {
                                Label("Export Scan…", systemImage: "square.and.arrow.up")
                            }
                        }
                    } else {
                        ContentUnavailableView("Preserved sources", systemImage: "cube", description: Text("The model will appear at the end of the processing. You can check the progress or pending jobs in the queue."))
                        Button("Show originals") { NSWorkspace.shared.open(URL(fileURLWithPath: job.sourcePath)) }
                    }
                }.padding(24)
            } else { ContentUnavailableView("Your Mac processes, your iPhone captures", systemImage: "iphone.and.arrow.right.inward", description: Text("Receive a scan from your iPhone or import a Forma RGB-D folder.")) }
        }
        .sheet(item: $exporting) { job in
            if let record = store.record(job) {
                let original = URL(fileURLWithPath: job.sourcePath).appendingPathComponent("dataset", isDirectory: true)
                let available = FileManager.default.fileExists(atPath: original.appendingPathComponent(RGBDDatasetManifest.filename).path)
                let dataset = store.library.datasetURL(for: record) ?? (available ? original : nil)
                ScanExportView(source: ScanExportSource(scan: record, store: store.library, datasetOverride: dataset))
            }
        }
        .sheet(item: $photogrammetry) { job in DesktopPhotogrammetryView(controller: store.photogrammetryController(for: job)) }
        .sheet(item: $localAI) { job in
            if let controller = store.localAIController(for: job) { DesktopLocalAIView(controller: controller) }
        }
        .sheet(item: $gaussian) { job in DesktopGaussianView(controller: store.gaussianController(for: job)) }
        .sheet(item: $geometryRefinement) { job in
            if let controller = store.geometryController(for: job) { DesktopGeometryRefinementView(controller: controller) }
        }
        .alert("Forma Desktop", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("OK") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }
}

private struct DesktopGaussianStatus: View {
    @ObservedObject var controller: DesktopGaussian
    var open: () -> Void
    var body: some View {
        GroupBox("Gaussian in progress") {
            VStack(alignment: .leading, spacing: 7) {
                Text(controller.state).font(.caption)
                ProgressView(value: controller.progress)
                Text("\(controller.iteration.formatted()) steps · \(controller.splats.formatted()) Gaussians")
                    .font(.caption2.monospacedDigit())
                Button("Watch training and controls", action: open)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct DesktopGaussianViewer: View {
    let modelURL: URL
    let captureDatasetURL: URL?
    let targetFPS: Int
    let showsDiagnostics: Bool
    @State private var resetRequest = UUID()
    @State private var performance: ViewerPerformanceSnapshot?
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            DesktopGaussianPreview(modelURL: modelURL, resetRequest: resetRequest, targetFPS: targetFPS,
                onPerformanceUpdate: { performance = $0 }, captureDatasetURL: captureDatasetURL)
            HStack {
                if showsDiagnostics {
                    TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                        Text(diagnostic).font(.caption.monospacedDigit()).padding(8).background(.ultraThinMaterial)
                    }
                }
                Spacer()
                Button("Reframe") { resetRequest = UUID() }.padding(8)
            }
        }
    }
    private var diagnostic: String {
        guard let performance else { return "Preparing Gaussian Training…" }
        let cadence = performance.activeFramesPerSecond(at: ProcessInfo.processInfo.systemUptime)
            .map { String(format: "%.1f frames per second", $0) } ?? "Viewer at rest"
        let ready = performance.readySeconds.map { String(format: " · First image %.2f s", $0) } ?? ""
        return cadence + ready
    }
}

private struct ReceiverPanel: View {
    @ObservedObject var receiver: HybridTransferReceiver
    var start: () -> Void
    var usb: () -> Void
    var stopUSB: () -> Void
    var stop: () -> Void
    @StateObject private var wifi = DesktopWiFiAddresses()
    var body: some View {
        GroupBox("Local Connection") {
            VStack(alignment: .leading, spacing: 8) {
                Text(receiver.status).font(.caption)
                if receiver.isListening {
                    Text(receiver.pairingCode).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Copy Session Key") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(receiver.pairingCode, forType: .string) }
                    Text("Hit it in iPhone Forma. Only this session can send source files; transport is encrypted.").font(.caption2).foregroundStyle(.secondary)
                    Text("Wi-Fi is the default route.").font(.caption2).foregroundStyle(.secondary)
                    if let port = receiver.listeningPort {
                        if wifi.addresses.isEmpty {
                            Text(verbatim: "Connection by direction · port \(port)").font(.caption2).textSelection(.enabled)
                        } else {
                            ForEach(wifi.addresses, id: \.self) { address in
                                Text(verbatim: "Connection by address: \(address) : \(port)").font(.caption2.monospaced()).textSelection(.enabled)
                            }
                        }
                    }
                    if receiver.isUSBContinuousEnabled {
                        Text(receiver.usbStatus).font(.caption)
                        Text("You can check, control and download from iPhone without reconnecting here.").font(.caption2).foregroundStyle(.secondary)
                        Button("Stop USB-C") { stopUSB() }
                    } else {
                        Text("To use the cable, activate USB-C here and choose USB-C on your iPhone.").font(.caption2).foregroundStyle(.secondary)
                        Button("Enable Continuous USB-C") { usb() }
                    }
                    Button("Stop Receiving") { stop() }
                } else { Button("Receive from iPhone") { start() } }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Read-only network inventory: Network chooses Wi-Fi interface names; getifaddrs
/// supplies their current IPv4 values. No assumed en0 mapping or permission prompt.
@MainActor
private final class DesktopWiFiAddresses: ObservableObject {
    @Published private(set) var addresses: [String] = []
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let names = path.status == .satisfied && path.usesInterfaceType(.wifi)
                ? Set(path.availableInterfaces.filter { $0.type == .wifi }.map(\.name)) : []
            let addresses = Self.ipv4Addresses(for: names)
            Task { @MainActor [weak self] in
                if self?.addresses != addresses { self?.addresses = addresses }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.forma.desktop.wifi-addresses"))
    }
    deinit { monitor.cancel() }
    nonisolated private static func ipv4Addresses(for names: Set<String>) -> [String] {
        guard !names.isEmpty else { return [] }
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        var values: Set<String> = []
        while let current = cursor {
            defer { cursor = current.pointee.ifa_next }
            let entry = current.pointee
            guard let name = entry.ifa_name, names.contains(String(cString: name)),
                  (entry.ifa_flags & UInt32(IFF_UP)) != 0, (entry.ifa_flags & UInt32(IFF_LOOPBACK)) == 0,
                  let address = entry.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                values.insert(String(cString: host))
            }
        }
        return values.sorted()
    }
}

private struct DesktopSavingPanel: View {
    @ObservedObject var library: ScanStore
    var body: some View {
        if library.isSaving {
            VStack(alignment: .leading) {
                Text(library.savingStage + (library.savingState.isPauseActive ? " · Pause" : ""))
                ProgressView(value: library.savingTotalBytes > 0 ? Double(library.savingCompletedBytes)/Double(library.savingTotalBytes) : 0)
                HStack {
                    Button(library.savingState.isPauseActive ? "Resume Save" : "Pause Save") { library.toggleSavingPause() }
                    Button("Cancel Save", role: .destructive) { library.cancelSaving() }
                }
            }
        }
    }
}
