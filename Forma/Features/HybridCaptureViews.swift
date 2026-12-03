import SwiftUI
import UIKit
import Combine
import Network

private final class HybridTransferMetricsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: HybridTransfer.TransferMetrics?
    func set(_ value: HybridTransfer.TransferMetrics) {
        lock.lock(); defer { lock.unlock() }; self.value = value
    }
    func get() -> HybridTransfer.TransferMetrics? {
        lock.lock(); defer { lock.unlock() }; return value
    }
}

struct HybridCaptureDestination {
    enum Transport: String, CaseIterable {
        case wifi, nearby, usb
        var isWireless: Bool { self != .usb }
        var name: String {
            switch self { case .wifi: return "Wi-Fi"; case .nearby: return "Direct Wi-Fi"; case .usb: return "USB-C" }
        }
    }
    var peer: HybridTransfer.Peer?
    var pairingCode: String
    var transport: Transport = .wifi
    var displayName: String { peer?.displayName ?? "Mac via USB-C" }
}

struct HybridGaussianSetupView: View {
    @Environment(\.dismiss) private var dismiss
    let scan: ScanRecord
    let directory: URL
    @State private var iterations = "3000"
    @State private var downscale = "1"
    @State private var request: HybridTransfer.ProcessingRequest?
    @State private var delivering = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Gaussian on your Mac").font(.title2)
                    Text("The iPhone sends the original photos and cameras. The GPU on your Mac performs training and saves another version in Forma Desktop, even if you close Forma or block your phone.")
                }
                Section("Training") {
                    Menu("Apply quick adjustment") {
                        ForEach(GaussianTrainingPreset.allCases) { preset in
                            Button(preset.title) {
                                preset.apply(iterations: &iterations, downscale: &downscale, preservingScale: false)
                            }
                        }
                    }.accessibilityIdentifier("hybridGaussianQualityPresets")
                    Text(GaussianTrainingPreset.explanation).font(.caption).foregroundStyle(.secondary)
                    LabeledContent("Iterations") {
                        TextField("3000", text: $iterations).keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("hybridGaussianIterations")
                    }
                    LabeledContent("Reduction factor") {
                        TextField("1", text: $downscale).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                            .accessibilityIdentifier("hybridGaussianDownscale")
                    }
                    Text("Factor 1 retains all resolution. The goal of steps is editable and there are no photo quotas, Gaussians or jobs. More steps do not guarantee by themselves better quality.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let error { Text(error).foregroundStyle(.orange) }
                Button("Connect and send to Mac") {
                    guard let count = Int(iterations.trimmingCharacters(in: .whitespaces)),
                          let scale = Float(downscale.replacingOccurrences(of: ",", with: ".")) else {
                        error = "Enter a number of valid iterations and resolution factor."; return
                    }
                    let configuration = HybridTransfer.ProcessingRequest(kind: .gaussian, iterations: count, downscale: scale)
                    do { try configuration.validate(); request = configuration; error = nil; delivering = true }
                    catch { self.error = error.localizedDescription }
                }.accessibilityIdentifier("configureHybridGaussian")
            }
            .navigationTitle("Hybrid processing").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .sheet(isPresented: $delivering) {
                if let request {
                    HybridDeliveryView(scan: scan, directory: directory, initialDestination: nil, processingRequest: request)
                }
            }
        }
    }
}

struct CaptureSetupView: View {
    var onStandalone: () -> Void
    var onHybrid: (HybridCaptureDestination) -> Void
    var connectingOnly = false
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = HybridTransferBrowser()
    @State private var useMac = false
    @State private var selectedPeerID = ""
    @State private var pairingCode = ""
    @State private var showPairingCode = false
    @State private var transport = HybridCaptureDestination.Transport.wifi
    @State private var connectingByAddress = false
    @State private var manualHost = ""
    @State private var manualPort = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text(connectingOnly ? "Connect to Forma Desktop" : "Where Should Forma Process This Scan?").font(.title2.bold())
                    Text(connectingOnly ? "Choose how to connect with your Mac for this saved job." : "Your original photos and mesh stay on this device.")
                        .foregroundStyle(.secondary)
                    if !connectingOnly {
                    Button { useMac = false } label: {
                        option("Process on This Device", subtitle: "Capture and texture the model on this iPhone or iPad.", icon: "iphone", selected: !useMac)
                    }.buttonStyle(.plain).accessibilityIdentifier("chooseStandalone")
                    Button { useMac = true; browse() } label: {
                        option("Process on Mac", subtitle: "Send your photos, depth maps, and mesh to Forma Desktop for processing.", icon: "desktopcomputer", selected: useMac)
                    }.buttonStyle(.plain).accessibilityIdentifier("chooseHybrid")
                    }
                    if useMac || connectingOnly {
                        Picker("Connection", selection: $transport) {
                            Text("Wi-Fi").tag(HybridCaptureDestination.Transport.wifi)
                            Text("Direct").tag(HybridCaptureDestination.Transport.nearby)
                            Text("USB-C").tag(HybridCaptureDestination.Transport.usb)
                        }.pickerStyle(.segmented)
                        Text(connectionInstructions)
                            .font(.subheadline).foregroundStyle(.secondary)
                        if transport.isWireless && browser.peers.isEmpty {
                            HStack { ProgressView(); Text(browser.status).font(.caption) }
                            Button("Search again") { browse() }
                        }
                        ForEach(transport.isWireless ? browser.peers : []) { peer in
                            Button { selectedPeerID = peer.id; connectingByAddress = false } label: {
                                HStack {
                                    Image(systemName: "desktopcomputer")
                                    Text(peer.displayName)
                                    Spacer()
                                    if selectedPeerID == peer.id && !connectingByAddress { Image(systemName: "checkmark.circle.fill") }
                                }.padding().background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain)
                        }
                        if transport == .wifi {
                            DisclosureGroup("Connect by Address", isExpanded: $connectingByAddress) {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Enter the IP or the .local name and port displayed in Forma Desktop. The same session key and local encryption are used.")
                                        .font(.caption).foregroundStyle(.secondary)
                                    TextField("Hostname or IP Address", text: $manualHost)
                                        .keyboardType(.asciiCapable).textInputAutocapitalization(.never).autocorrectionDisabled()
                                        .textFieldStyle(.bordered).accessibilityIdentifier("hybridManualHost")
                                    TextField("Listening Port", text: $manualPort)
                                        .keyboardType(.numberPad).textFieldStyle(.bordered)
                                        .accessibilityIdentifier("hybridManualPort")
                                }.padding(.top, 10)
                            }.font(.subheadline).accessibilityIdentifier("hybridManualAddressDisclosure")
                        }
                        HStack {
                            Group {
                                if showPairingCode { TextField("Mac Session Key", text: $pairingCode) }
                                else { SecureField("Mac Session Key", text: $pairingCode) }
                            }.textInputAutocapitalization(.never).autocorrectionDisabled()
                                .textFieldStyle(.bordered).accessibilityIdentifier("hybridPairingCode")
                            Button { showPairingCode.toggle() } label: {
                                Image(systemName: showPairingCode ? "eye.slash" : "eye")
                            }.accessibilityLabel(showPairingCode ? "Hide Session Key" : "Show session key")
                        }
                        Text("Transfers are encrypted and can resume after an interruption.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !connectingOnly {
                    Label("The live preview targets \(CapturePacingPolicy.phonePreviewFPS) fps. Check the capture screen for the sensor’s current rate.", systemImage: "thermometer.medium")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                    Button {
                        if useMac || connectingOnly {
                            let peer: HybridTransfer.Peer?
                            if transport == .wifi && connectingByAddress {
                                do {
                                    let address = try HybridConnectionAddress.parse(host: manualHost, port: manualPort)
                                    peer = .init(id: address.id, displayName: address.displayName, endpoint: address.endpoint)
                                } catch { self.error = error.localizedDescription; return }
                            } else {
                                peer = browser.peers.first(where: { $0.id == selectedPeerID }) ?? (browser.peers.count == 1 ? browser.peers.first : nil)
                            }
                            guard transport == .usb || peer != nil else {
                                error = "Select an available Mac to continue."; return
                            }
                            do { _ = try HybridTransfer.pairingKey(pairingCode) }
                            catch { self.error = error.localizedDescription; return }
                            // Apple recommends stopping nearby discovery before
                            // starting its peer-to-peer data connection.
                            browser.stop()
                            onHybrid(.init(peer: transport.isWireless ? peer : nil, pairingCode: pairingCode, transport: transport))
                        } else { onStandalone() }
                        dismiss()
                    } label: {
                        Label(connectingOnly ? "Use this connection" : useMac ? "Start Capture for Mac" : "Start Capture", systemImage: connectingOnly ? "link" : "viewfinder")
                             .foregroundStyle(FormaStyle.onAccent)
                            .frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.borderedProminent).tint(FormaStyle.accent).accessibilityIdentifier("confirmCaptureExecution")
                }.padding(24)
            }.background(FormaStyle.background)
                .navigationTitle(connectingOnly ? "Local Connection" : "Processing").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }.onAppear { if connectingOnly { browse() } }.onDisappear { browser.stop() }
            .onChange(of: transport) { _, _ in selectedPeerID = ""; error = nil; browse() }
    }

    private func browse() {
        if transport.isWireless { browser.start(peerToPeer: transport == .nearby) }
        else { browser.stop() }
    }
    private var connectionInstructions: String {
        switch transport {
        case .wifi: return "Open Forma Desktop on the same Wi-Fi network. Select your Mac and paste its session key."
        case .nearby: return "Bring your iPhone and Mac with Wi-Fi enabled. Turn on Receive from iPhone in Forma Desktop and use your key. Apple's direct connection allows you to transfer without depending on the router."
        case .usb: return "Connect the cable, activate Receive from iPhone and USB-C continuous in Forma Desktop and paste your key. Queries and transfers are automatically connected while USB-C is still active."
        }
    }

    private func option(_ title: String, subtitle: String, icon: String, selected: Bool) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.title2)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.headline); Text(subtitle).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Image(systemName: selected ? "checkmark.circle.fill" : "circle").foregroundStyle(selected ? FormaStyle.accent : .secondary)
        }.padding(18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 16))
    }
}

@MainActor
struct HybridDeliveryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var controller: HybridDeliveryController
    @State private var selecting = false

    init(scan: ScanRecord, directory: URL, initialDestination: HybridCaptureDestination?,
         processingRequest: HybridTransfer.ProcessingRequest? = nil) {
        _controller = StateObject(wrappedValue: HybridDeliveryController.controller(
            scan: scan, directory: directory, destination: initialDestination, processingRequest: processingRequest))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "desktopcomputer.and.arrow.down").font(.system(size: 44)).foregroundStyle(FormaStyle.accent)
                Text(controller.processingRequest?.kind == .gaussian ? "Gaussian on your Mac" : "Process on Your Mac").font(.title.bold())
                Text("The original mesh, photographs and calibration are sent. Forma Desktop processes the source files and saves the result in your library. The Mac process continues even if you block the iPhone.")
                    .foregroundStyle(.secondary)
                if let request = controller.processingRequest, request.kind == .gaussian {
                    Text("\(request.iterations ?? 3000) steps · reduction factor \(request.downscale ?? 1, specifier: "%g")")
                        .font(.caption.monospacedDigit())
                }
                if let destination = controller.destination {
                    Label(destination.displayName, systemImage: destination.transport.isWireless ? "wifi" : "cable.connector")
                }
                Text(controller.status).font(.headline)
                if let date = controller.destinationAcknowledgedAt {
                    HStack {
                        Text("Confirmation of this connection")
                        Text(date, style: .relative)
                    }.font(.caption).foregroundStyle(.secondary)
                }
                if controller.transferring { ProgressView(value: controller.progress).tint(FormaStyle.accent) }
                if let error = controller.error { Text(error).foregroundStyle(.orange).font(.subheadline) }
                if controller.remoteJobID != nil && !controller.transferring && !controller.pausedByUser {
                    if let remote = controller.remoteStatus {
                        HStack {
                            Text(controller.remoteStatusIsCurrentDestination ? "Last state of this connection" : "Saved state of previous connection")
                            if let date = controller.statusObservedAt { Text(date, style: .relative) }
                        }.font(.caption).foregroundStyle(.secondary)
                        Text(controller.remoteStatusLabel).font(.headline)
                        ProgressView(value: remote.progress).tint(FormaStyle.accent)
                        if let step = remote.iteration {
                            VStack(alignment: .leading) {
                                if let target = remote.targetIterations { Text("\(step) / \(target) steps") }
                                else { Text("\(step) steps") }
                                if let splats = remote.splats { Text("\(splats.formatted()) Gaussians") }
                            }.font(.caption.monospacedDigit())
                        }
                        if let error = remote.error { Text(error).font(.caption).foregroundStyle(.orange) }
                    }
                    if let error = controller.statusError { Text(error).font(.caption).foregroundStyle(.orange) }
                    Button(controller.destination == nil ? "Connect to consult the process" : "Update Mac Status") {
                        if controller.destination == nil { selecting = true } else { controller.refreshRemoteStatus() }
                    }.buttonStyle(.borderedProminent).tint(FormaStyle.accent).disabled(controller.checkingStatus)
                    if controller.checkingStatus {
                        HStack { ProgressView(); Text(controller.destination?.transport == .usb ? "Waiting for USB-C connection with Forma Desktop…" : "Checking your Mac…").font(.caption) }
                        Button("Cancel query") { controller.stopRemoteMonitoring() }.font(.caption)
                    }
                    Button("Choose another connection") { selecting = true }
                    Button("Forward/verify source files on this Mac") {
                        if controller.destination == nil { selecting = true }
                        else { controller.send(verifyingDelivery: true) }
                    }.font(.caption)
                    HybridRemoteJobPanel(controller: controller)
                } else {
                if controller.transferring {
                    Button("Pause Transfer") { controller.pause() }.buttonStyle(.bordered)
                    Button("Cancel Transfer") { controller.cancel() }.font(.caption)
                } else {
                    Button(controller.destination == nil ? "Connect to Forma Desktop" : controller.pausedByUser ? "Resume Transfer" : "Send source files to Mac") {
                        if controller.destination == nil { selecting = true } else { controller.send() }
                    }.buttonStyle(.borderedProminent).tint(FormaStyle.accent)
                    if controller.destination != nil { Button("Choose another connection") { selecting = true } }
                    if controller.pausedByUser { Button("Cancel Transfer") { controller.cancel() }.font(.caption) }
                }
                }
                Text("You can close this screen and resume the transfer later. Forma checks which files the Mac received before sending the rest.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }.padding(26)
            }.background(FormaStyle.background)
                .navigationTitle("Hybrid Capture").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
                .sheet(isPresented: $selecting) {
                    CaptureSetupView(onStandalone: { selecting = false }, onHybrid: {
                        controller.selectDestination($0); selecting = false
                        if controller.remoteJobID != nil { controller.refreshRemoteStatus() }
                    }, connectingOnly: true)
                }
        }
            .onAppear { controller.startIfNeeded(); controller.startRemoteMonitoring() }
            .onDisappear { controller.stopRemoteMonitoring() }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { controller.startRemoteMonitoring() }
                else if phase == .background { controller.stopRemoteMonitoring() }
            }
    }
}

/// The network operation survives dismissal. Only explicit controls cancel its task.
@MainActor
final class HybridDeliveryController: ObservableObject {
    private static var jobs: [String: HybridDeliveryController] = [:]
    static func controller(scan: ScanRecord, directory: URL, destination: HybridCaptureDestination?,
                           processingRequest: HybridTransfer.ProcessingRequest? = nil) -> HybridDeliveryController {
        // Configuration is part of the remote identity; a different target is another job.
        let key = (try? HybridDeliveryReceipt.key(scanID: scan.id, request: processingRequest)) ?? UUID().uuidString
        if let existing = jobs[key] {
            if existing.destination == nil, let destination { existing.selectDestination(destination) }
            return existing
        }
        let job = HybridDeliveryController(scan: scan, directory: directory, destination: destination, processingRequest: processingRequest)
        jobs[key] = job
        return job
    }
    @Published private(set) var destination: HybridCaptureDestination?
    @Published private(set) var transferring = false
    @Published private(set) var progress = 0.0
    @Published private(set) var status = "Sources Saved on iPhone"
    @Published private(set) var error: String?
    @Published private(set) var pausedByUser = false
    @Published private(set) var remoteJobID: UUID?
    /// An ACK is evidence for this selected connection only. Recovered receipts
    /// cannot authenticate a different Mac or even a later pairing session.
    @Published private(set) var destinationAcknowledgedAt: Date?
    @Published private(set) var remoteStatus: HybridTransfer.RemoteJobStatus?
    @Published private(set) var statusObservedAt: Date?
    @Published private(set) var statusError: String?
    @Published private(set) var checkingStatus = false
    @Published private(set) var commanding = false
    @Published private(set) var commandNotice: String?
    @Published private(set) var pendingCommand: HybridTransfer.RemoteJobCommand?
    @Published private(set) var receivingResult = false
    @Published private(set) var resultProgress = 0.0
    @Published private(set) var resultPaused = false
    @Published private(set) var resultNotice: String?
    @Published private(set) var downloadedResult: HybridTransfer.DownloadedResult?
    @Published private(set) var savedResult: ScanRecord?
    @Published private(set) var savingResult = false
    let processingRequest: HybridTransfer.ProcessingRequest?
    private let scan: ScanRecord
    private let directory: URL
    private let receiptDirectory: URL
    private var started = false
    private var transferTask: Task<Void, Never>?
    private var activityID: UUID?
    private var generation = UUID()
    private var receipt: HybridDeliveryReceipt?
    private var monitorTask: Task<Void, Never>?
    private var monitorGeneration = UUID()
    private var monitoringVisible = false
    private var commandTask: Task<Void, Never>?
    private var resultTask: Task<Void, Never>?
    private var resultActivityID: UUID?
    private var resultLibrary: ScanStore?
    private var resultGeneration = UUID()
    private var statusIsFresh = false
    private let resultImporter: HybridResultImport

    init(scan: ScanRecord, directory: URL, destination: HybridCaptureDestination?,
         processingRequest: HybridTransfer.ProcessingRequest?,
         receiptDirectory: URL = HybridDeliveryReceipt.directory) {
        self.scan = scan; self.directory = directory; self.destination = destination
        self.receiptDirectory = receiptDirectory
        self.resultImporter = HybridResultImport(metadataDirectory: receiptDirectory.appendingPathComponent("imports", isDirectory: true))
        self.processingRequest = processingRequest
        do {
            receipt = try HybridDeliveryReceipt.load(scanID: scan.id, request: processingRequest, in: receiptDirectory)
            remoteJobID = receipt?.jobID; remoteStatus = receipt?.lastStatus
            statusObservedAt = receipt?.statusObservedAt
            pendingCommand = receipt?.pendingCommand
            if remoteJobID != nil { status = historicalDeliveryStatus }
        } catch { self.error = "Could not retrieve receipt: \(error.localizedDescription)" }
    }
    func startIfNeeded() {
        guard !started else { return }
        started = true
        recoverDownloadedResult()
        if destination != nil, remoteJobID == nil { send() }
    }
    func pause() {
        guard transferring else { return }
        pausedByUser = true
        transferTask?.cancel()
    }
    func cancel() {
        pausedByUser = false
        if !transferring, let activityID {
            status = "Transfer cancelled; sources retained"
            ProcessingActivityCoordinator.shared.finish(id: activityID, success: false, status: status)
            self.activityID = nil
        }
        transferTask?.cancel()
    }
    func selectDestination(_ value: HybridCaptureDestination) {
        guard !transferring, !receivingResult, !commanding else { error = "Finish or pause the transfer before switching connection."; return }
        monitorGeneration = UUID(); monitorTask?.cancel(); monitorTask = nil; checkingStatus = false
        destination = value; remoteStatus = nil; statusObservedAt = nil; statusIsFresh = false; statusError = nil
        destinationAcknowledgedAt = nil
        status = historicalDeliveryStatus
    }
    private var historicalDeliveryStatus: String {
        guard remoteJobID != nil else { return "Sources Saved on iPhone" }
        return destination == nil ? "Previous Delivery · Connect to Verify" :
            "Previous Delivery · Check This Mac"
    }
    var remoteStatusIsCurrentDestination: Bool { statusIsFresh }
    func send(verifyingDelivery: Bool = false) {
        let isVerification = verifyingDelivery || (pausedByUser && remoteJobID != nil)
        guard !transferring, !commanding, !receivingResult, !savingResult, pendingCommand == nil,
              remoteJobID == nil || isVerification, let destination else { return }
        monitorGeneration = UUID(); monitorTask?.cancel(); monitorTask = nil; checkingStatus = false
        guard let relative = scan.datasetDirectory, ScanStore.safeRelativePath(relative),
              let raw = SavedScanRefinement.originalMeshURL(scan: scan, directory: directory) else {
            error = "This capture does not retain the photographs and mesh needed to process on Mac."; return
        }
        transferring = true; pausedByUser = false; progress = 0; error = nil; status = "Preparing Encrypted Transfer"
        destinationAcknowledgedAt = nil
        let run = UUID(); generation = run
        transferTask = Task { [self] in
            let oldIdle = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            let activityID = self.activityID ?? UUID(); self.activityID = activityID
            _ = await ProcessingActivityCoordinator.shared.begin(id: activityID, title: "Sending capture to Mac",
                onAction: { [weak self] action in
                    if action == "pause" { self?.pause() }
                    if action == "resume" { self?.send(verifyingDelivery: isVerification) }
                }, onExpiration: { [weak self] in
                    // CPU/network has no foreground GPU requirement. Preserve the
                    // connection/task; iOS may suspend it and TCP may then require retry.
                    self?.status = "iOS completed continuous authorization; the sources and progress received are retained."
                })
            var succeeded = false
            ProcessingActivityCoordinator.shared.update(id: activityID, progress: progress,
                status: status, phase: "running", energyLabel: "Local transfer")
            defer {
                transferring = false; UIApplication.shared.isIdleTimerDisabled = oldIdle
                if pausedByUser {
                    ProcessingActivityCoordinator.shared.update(id: activityID, progress: progress,
                        status: status, phase: "paused", energyLabel: "Manual pause")
                } else {
                    ProcessingActivityCoordinator.shared.finish(id: activityID, success: succeeded, status: status)
                    self.activityID = nil
                }
                transferTask = nil
            }
            do {
                status = "Reading the original mesh"
                let mesh = try await Task.detached(priority: .utility) {
                    try JSONDecoder().decode(MeshSnapshot.self, from: Data(contentsOf: raw))
                }.value
                try Task.checkCancellation()
                let preparation: @Sendable (HybridTransfer.TransferStage) -> Void = { [weak self] stage in
                    Task { @MainActor in
                        guard let self, self.generation == run, self.transferring, !self.pausedByUser else { return }
                        switch stage {
                        case .connecting: self.status = "Connecting to Forma Desktop"
                        case .authenticating: self.status = "Checking the session key with the Mac"
                        case .hashing(let completed, let total):
                            let percent = total > 0 ? Int(min(100, max(0, completed / total * 100))) : 100
                            self.status = "Verifying original source files · \(percent) %"
                        case .negotiating: self.status = "Checking files already received on Mac"
                        case .verifying: self.status = "Waiting for final Mac verification"
                        }
                        ProcessingActivityCoordinator.shared.update(id: activityID, progress: self.progress,
                            status: self.status, phase: "running", energyLabel: "Local transfer")
                    }
                }
                let update: @Sendable (Double) -> Void = { [weak self] fraction in
                    Task { @MainActor in
                        guard let self, self.generation == run, self.transferring, !self.pausedByUser else { return }
                        self.progress = fraction
                        self.status = "Sending Sources by " + destination.transport.name
                        ProcessingActivityCoordinator.shared.update(id: activityID, progress: fraction,
                            status: self.status, phase: "running", energyLabel: "Local transfer")
                    }
                }
                let received: UUID
                let transportMetrics = HybridTransferMetricsBox()
                if destination.transport == .usb {
                    status = "Waiting for USB-C connection with Forma Desktop…"
                    received = try await HybridTransfer.sendOverUSBWaitingForMac(datasetDirectory: directory.appendingPathComponent(relative), mesh: mesh,
                        duration: scan.duration, pairingCode: destination.pairingCode, processingRequest: processingRequest, stage: preparation, metrics: { transportMetrics.set($0) }, progress: update)
                } else if let peer = destination.peer {
                    received = try await HybridTransfer.send(datasetDirectory: directory.appendingPathComponent(relative), mesh: mesh,
                        duration: scan.duration, to: peer, pairingCode: destination.pairingCode, processingRequest: processingRequest, stage: preparation, metrics: { transportMetrics.set($0) }, progress: update)
                } else { throw HybridTransfer.TransferError.failed("Select the Mac for this Wi-Fi connection.") }
                remoteJobID = received
                let acknowledgedAt = Date()
                if receipt?.jobID != received {
                    receipt = HybridDeliveryReceipt(scanID: scan.id, processingRequest: processingRequest,
                        jobID: received, acknowledgedAt: acknowledgedAt)
                }
                receipt?.recordAcknowledgement(at: acknowledgedAt)
                destinationAcknowledgedAt = acknowledgedAt
                receipt?.sourceConnectionUsesWiFi = transportMetrics.get()?.connectionUsesWiFi
                do { try receipt?.save(in: receiptDirectory) }
                catch { self.error = "The Mac received the sources, but the local receipt could not be saved: \(error.localizedDescription)" }
                status = "Mac confirmed all files; processing available in Forma Desktop"
                progress = 1; succeeded = true
                if monitoringVisible { refreshRemoteStatus() }
            } catch {
                if error is CancellationError || Task.isCancelled {
                    status = pausedByUser ? "Transfer paused. Resume to pick up where you left off." : "Transfer cancelled; sources retained"
                } else {
                    self.error = error.localizedDescription
                    status = "Transfer interrupted. Retry to pick up where it left off."
                }
            }
        }
    }

    var remoteStatusLabel: String {
        guard let remoteStatus else { return "Job status unavailable" }
        if remoteStatus.resultAvailable { return "Result Saved in Forma Desktop" }
        switch remoteStatus.state {
        case "queued": return "Queued on Your Mac"
        case "preparing": return "Preparing the cameras on Mac"
        case "running": return "Processing on your Mac"
        case "checkpointing": return "Saving advance on Mac"
        case "pausing": return "Pause requested in Forma Desktop"
        case "paused": return "Paused on your Mac"
        case "exporting", "saving", "awaiting-save": return "Saving the result on Mac"
        case "failed", "interrupted": return "Review the process in Forma Desktop"
        case "cancelled": return "Process cancelled in Forma Desktop"
        case "unknown": return "The work is not available on this Mac"
        default: return "Checking the Process of Your Mac"
        }
    }

    func startRemoteMonitoring() {
        monitoringVisible = true
        if remoteJobID != nil, destination?.transport.isWireless == true { refreshRemoteStatus() }
    }
    func stopRemoteMonitoring() {
        monitoringVisible = false
        statusIsFresh = false
        monitorGeneration = UUID()
        monitorTask?.cancel(); monitorTask = nil; checkingStatus = false
    }
    func refreshRemoteStatus() {
        guard !checkingStatus, !commanding, !receivingResult, !savingResult,
              let jobID = remoteJobID, let destination else { return }
        monitorTask?.cancel()
        let token = UUID(); monitorGeneration = token
        monitorTask = Task { [weak self] in
            guard let self else { return }
            defer { if monitorGeneration == token { checkingStatus = false; monitorTask = nil } }
            repeat {
                guard monitorGeneration == token, !Task.isCancelled else { break }
                checkingStatus = true
                do {
                    let value: HybridTransfer.RemoteJobStatus
                    if destination.transport == .usb {
                        value = try await HybridTransfer.statusOverUSBWaitingForMac(jobID: jobID, pairingCode: destination.pairingCode)
                    } else if let peer = destination.peer {
                        value = try await HybridTransfer.status(jobID: jobID, to: peer, pairingCode: destination.pairingCode)
                    } else { throw HybridTransfer.TransferError.failed("Select a Mac to check the status.") }
                    try Task.checkCancellation()
                    guard monitorGeneration == token else { break }
                    remoteStatus = value; statusObservedAt = Date(); statusIsFresh = true; statusError = nil
                    receipt?.lastStatus = value; receipt?.statusObservedAt = statusObservedAt
                    do { try receipt?.save(in: receiptDirectory) }
                    catch { statusError = "State received; updated receipt could not be saved: \(error.localizedDescription)" }
                    // An ACK can reach the phone just before the Mac publishes its queue row.
                    // Keep observing an unknown job while this screen is visible.
                    if value.resultAvailable || ["failed", "cancelled"].contains(value.state) { break }
                } catch {
                    if Task.isCancelled || monitorGeneration != token { break }
                    statusError = "Couldn’t contact the Mac: \(error.localizedDescription)"
                    break
                }
                checkingStatus = false
                guard monitoringVisible, destination.transport.isWireless else { break }
                do { try await Task.sleep(for: .seconds(4)) } catch { break }
            } while !Task.isCancelled
        }
    }

    var availableRemoteCommands: [HybridTransfer.RemoteJobCommand.Action] {
        statusIsFresh && remoteStatus?.controlRevision != nil && !commanding && pendingCommand == nil
            ? remoteStatus?.supportedCommands ?? [] : []
    }
    func sendRemoteCommand(_ action: HybridTransfer.RemoteJobCommand.Action) {
        guard availableRemoteCommands.contains(action), let jobID = remoteJobID,
              let revision = remoteStatus?.controlRevision else { return }
        pendingCommand = .init(id: UUID(), jobID: jobID, action: action, expectedRevision: revision)
        receipt?.pendingCommand = pendingCommand
        do { try receipt?.save(in: receiptDirectory) }
        catch { commandNotice = "Couldn’t save the command locally: \(error.localizedDescription)"; return }
        retryRemoteCommand()
    }
    func retryRemoteCommand() {
        guard !commanding, let command = pendingCommand, let destination else { return }
        receipt?.pendingCommand = command
        do { try receipt?.save(in: receiptDirectory) }
        catch { commandNotice = "Couldn’t save the command locally: \(error.localizedDescription)"; return }
        monitorGeneration = UUID(); monitorTask?.cancel(); monitorTask = nil; checkingStatus = false
        commanding = true; commandNotice = "Checking Command Status…"
        commandTask = Task { [self] in
            defer {
                commanding = false; commandTask = nil
                if monitoringVisible, destination.transport.isWireless { refreshRemoteStatus() }
            }
            do {
                let reply: HybridTransfer.RemoteCommandReply
                if destination.transport == .usb {
                    commandNotice = "Press Receive via USB in Forma Desktop to transmit the command"
                    reply = try await HybridTransfer.commandOverUSBWaitingForMac(command, pairingCode: destination.pairingCode)
                } else if let peer = destination.peer {
                    reply = try await HybridTransfer.command(command, to: peer, pairingCode: destination.pairingCode)
                } else { throw HybridTransfer.TransferError.failed("Select your Mac to send the order.") }
                try reply.validate(command: command)
                remoteStatus = reply.status; statusObservedAt = Date(); statusIsFresh = true
                receipt?.lastStatus = reply.status; receipt?.statusObservedAt = statusObservedAt
                pendingCommand = nil; receipt?.pendingCommand = nil
                let messages = [
                    "uncertain": "Cannot confirm previous execution. Check the status before giving another order.",
                    "rejected": "The Mac rejected the order. Update the status before trying again.",
                    "pending": "The order is registered; its application is not yet confirmed.",
                    "accepted": "Order received by your Mac. Status indicates when it is applied."
                ]
                commandNotice = reply.error ?? messages[reply.state] ?? "Confirmation received. Check the status of the work."
                try receipt?.save(in: receiptDirectory)
            } catch {
                commandNotice = "No confirmation received: \(error.localizedDescription). Check the same command’s status before trying another."
            }
        }
    }
    func discardPendingCommand() {
        guard !commanding else { return }
        pendingCommand = nil; receipt?.pendingCommand = nil; statusIsFresh = false
        do { try receipt?.save(in: receiptDirectory) }
        catch { commandNotice = error.localizedDescription; return }
        commandNotice = "Pending command dismissed. Check the Mac’s status before sending another."
        refreshRemoteStatus()
    }

    func downloadResult(library: ScanStore) {
        guard !transferring, !commanding, !receivingResult, !savingResult, pendingCommand == nil,
              let jobID = remoteJobID, let destination else { return }
        monitorGeneration = UUID(); monitorTask?.cancel(); monitorTask = nil; checkingStatus = false
        resultLibrary = library; receivingResult = true; resultPaused = false; resultNotice = nil
        let token = UUID(); resultGeneration = token
        let downloadRoot = receiptDirectory.appendingPathComponent("results/\(jobID.uuidString)", isDirectory: true)
        resultTask = Task { [self] in
            let activity = resultActivityID ?? UUID(); resultActivityID = activity
            _ = await ProcessingActivityCoordinator.shared.begin(id: activity, title: "Receiving Mac Model",
                onAction: { [weak self] action in
                    if action == "pause" { self?.pauseResultDownload() }
                    if action == "resume" { self?.resumeResultDownload() }
                }, onExpiration: { [weak self] in
                    self?.resultNotice = "iOS completed continuous authorization; partial download is retained."
                })
            var complete = false
            defer {
                receivingResult = false; resultTask = nil
                if monitoringVisible, destination.transport.isWireless { refreshRemoteStatus() }
                if resultPaused {
                    ProcessingActivityCoordinator.shared.update(id: activity, progress: resultProgress,
                        status: "Download Paused", phase: "paused", energyLabel: "Manual pause")
                } else {
                    ProcessingActivityCoordinator.shared.finish(id: activity, success: complete,
                        status: complete ? "Result received" : "Partial discharge is preserved")
                    resultActivityID = nil
                }
            }
            let progress: @Sendable (Double) -> Void = { [weak self] value in
                Task { @MainActor in
                    guard let self, self.resultGeneration == token, self.receivingResult, !self.resultPaused else { return }
                    self.resultProgress = value
                    ProcessingActivityCoordinator.shared.update(id: activity, progress: value,
                        status: "Receiving Mac Model", phase: "running", energyLabel: "Local transfer")
                }
            }
            do {
                let bundle: HybridTransfer.DownloadedResult
                if destination.transport == .usb {
                    resultNotice = "Click Receive via USB in Forma Desktop to start downloading"
                    bundle = try await HybridTransfer.downloadResultOverUSBWaitingForMac(jobID: jobID,
                        pairingCode: destination.pairingCode, directory: downloadRoot, progress: progress)
                } else if let peer = destination.peer {
                    bundle = try await HybridTransfer.downloadResult(jobID: jobID, to: peer,
                        pairingCode: destination.pairingCode, directory: downloadRoot, progress: progress)
                } else { throw HybridTransfer.TransferError.failed("Select your Mac to download the model.") }
                try Task.checkCancellation()
                let root = receiptDirectory.standardizedFileURL.path + "/"
                guard bundle.directory.standardizedFileURL.path.hasPrefix(root) else {
                    throw HybridTransfer.TransferError.failed("The download does not belong to your local folder.")
                }
                downloadedResult = bundle; resultProgress = 1; complete = true
                receipt?.downloadedResultDirectory = String(bundle.directory.standardizedFileURL.path.dropFirst(root.count))
                try receipt?.save(in: receiptDirectory)
                await saveDownloadedResult(in: library)
            } catch {
                resultNotice = Task.isCancelled ? (resultPaused ? "Download paused; you can continue from receipt" : "Cancelled download; preserved partials") : error.localizedDescription
            }
        }
    }
    func pauseResultDownload() {
        guard receivingResult else { return }
        if savingResult { resultLibrary?.pauseSaving(); return }
        resultPaused = true; resultTask?.cancel()
    }
    func resumeResultDownload() {
        if savingResult {
            if let resultLibrary, resultLibrary.savingState.isPauseActive { resultLibrary.toggleSavingPause() }
            return
        }
        if let resultLibrary { downloadResult(library: resultLibrary) }
    }
    func cancelResultDownload() {
        resultPaused = false; resultTask?.cancel()
        if !receivingResult, let id = resultActivityID {
            ProcessingActivityCoordinator.shared.finish(id: id, success: false, status: "Download cancelled")
            resultActivityID = nil
        }
    }
    func saveDownloadedResult(in library: ScanStore) async {
        guard !savingResult, let bundle = downloadedResult else { return }
        savingResult = true; defer { savingResult = false }
        do {
            savedResult = try await resultImporter.save(bundle, sourceScanID: scan.id, library: library)
            resultNotice = "Model saved in iPhone library"
        } catch { resultNotice = error.localizedDescription }
    }
    private func recoverDownloadedResult() {
        guard downloadedResult == nil, let relative = receipt?.downloadedResultDirectory,
              ScanStore.safeRelativePath(relative), relative.hasPrefix("results/") else { return }
        let folder = receiptDirectory.appendingPathComponent(relative)
        let owned = receiptDirectory.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(owned) else {
            resultNotice = "The recovered folder does not belong to the Forma results."; return
        }
        let token = resultGeneration
        Task { [weak self] in
            do {
                let bundle = try await Task.detached(priority: .utility) { try HybridTransfer.loadDownloadedResult(from: folder) }.value
                guard let self, self.resultGeneration == token, !self.receivingResult,
                      bundle.descriptor.jobID == self.remoteJobID else { return }
                self.downloadedResult = bundle; self.resultProgress = 1
                self.resultNotice = "Download recovered complete; ready to save"
            } catch { self?.resultNotice = "Unable to recover download: \(error.localizedDescription)" }
        }
    }
}

private struct HybridRemoteJobPanel: View {
    @EnvironmentObject private var library: ScanStore
    @ObservedObject var controller: HybridDeliveryController
    @State private var opened: ScanRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120))], alignment: .leading) {
                ForEach(controller.availableRemoteCommands, id: \.rawValue) { action in
                    Button(title(action)) { controller.sendRemoteCommand(action) }.buttonStyle(.bordered).frame(maxWidth: .infinity)
                }
            }
            if controller.commanding { ProgressView("Confirming Command on Mac…") }
            if let notice = controller.commandNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if controller.pendingCommand != nil, !controller.commanding {
                Button("Check Command Status") { controller.retryRemoteCommand() }
                Button("Dismiss Pending Command") { controller.discardPendingCommand() }.font(.caption)
            }
            if controller.receivingResult {
                ProgressView(value: controller.resultProgress).tint(FormaStyle.accent)
                if !controller.savingResult {
                    Button("Pause download") { controller.pauseResultDownload() }
                    Button("Cancel download") { controller.cancelResultDownload() }.font(.caption)
                }
            } else if controller.resultPaused {
                Button("Continue download") { controller.downloadResult(library: library) }
            } else if controller.downloadedResult != nil {
                if let saved = controller.savedResult {
                    Button("Open Saved Model") { opened = saved }.buttonStyle(.borderedProminent)
                } else {
                    Button("Save downloaded result") { Task { await controller.saveDownloadedResult(in: library) } }
                        .disabled(controller.savingResult)
                }
            } else if controller.remoteStatus?.resultAvailable == true {
                Button("Download Result") { controller.downloadResult(library: library) }
                    .buttonStyle(.borderedProminent).tint(FormaStyle.accent)
            }
            if controller.savingResult { ProgressView("Saving Model…") }
            if let notice = controller.resultNotice { Text(notice).font(.caption).foregroundStyle(.secondary) }
        }.sheet(item: $opened) { scan in NavigationStack { ScanDetailView(scan: scan).environmentObject(library) } }
    }
    private func title(_ action: HybridTransfer.RemoteJobCommand.Action) -> String {
        switch action {
        case .pause: return "Pause Mac"
        case .resume: return "Resume Mac"
        case .cancel: return "Cancel Process"
        case .export: return "Export Current Model"
        }
    }
}
