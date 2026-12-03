import SwiftUI

struct LibraryView: View {
    private enum Destination: Hashable { case library, guide, device }

    @EnvironmentObject private var store: ScanStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var selectedMode: ScanMode = .lidar
    @State private var capture: ScanMode?
    @State private var selectedScan: ScanRecord?
    @State private var tab: Destination = .library
    @State private var search = ""
    @State private var discardPending = false
    @State private var recoverySessions: [GaussianRecoverySession] = []
    @State private var recoveryRevision = 0
    @State private var resumeSession: GaussianRecoverySession?
    @State private var choosingExecution = false
    @State private var beginAfterSetup = false
    @State private var hybridDestination: HybridCaptureDestination?
    @State private var hybridDeliveryScan: ScanRecord?
    @State private var showingLidGuide = false

    private var canStartCapture: Bool { store.pendingCapture == nil && !store.isSaving }
    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var visibleScans: [ScanRecord] {
        let query = query
        guard !query.isEmpty else { return store.scans }
        return store.scans.filter {
            $0.name.localizedStandardContains(query) || $0.mode.title.localizedStandardContains(query)
        }
    }
    private var recoveryRefreshID: Int? {
        guard scenePhase == .active, tab == .library, capture == nil, resumeSession == nil,
              selectedScan == nil, !choosingExecution, hybridDeliveryScan == nil else { return nil }
        return recoveryRevision
    }

    var body: some View {
        ZStack {
            TabView(selection: $tab) {
                Tab("Library", systemImage: "square.grid.2x2.fill", value: .library) {
                    NavigationStack {
                        library
                            .navigationTitle("Forma")
                            .navigationBarTitleDisplayMode(.inline)
                            .searchable(text: $search, placement: .navigationBarDrawer, prompt: "Search scans")
                            .navigationDestination(item: $selectedScan) { scan in ScanDetailView(scan: scan) }
                    }
                }
                Tab("Guide", systemImage: "book.closed.fill", value: .guide) {
                    NavigationStack {
                        GuideView()
                            .navigationTitle("Capture Guide")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
                Tab("Device", systemImage: "cpu", value: .device) {
                    NavigationStack {
                        DeviceInspectorView()
                            .navigationTitle("Device")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                }
            }
            .accessibilityHidden(store.isSaving)
            .allowsHitTesting(!store.isSaving)
            if store.isSaving {
                savingOverlay
            }
        }
        .fullScreenCover(item: $capture) { mode in
            Group {
                switch mode {
                case .lidar: LiDARCaptureView(onComplete: save, offloadProcessing: hybridDestination != nil)
                case .object: ObjectCaptureFlow(onComplete: save)
                case .room: RoomScanView(onComplete: save)
                }
            }.preferredColorScheme(.dark)
        }
        .fullScreenCover(item: $resumeSession) { session in
            GaussianTrainingView(session: session) { result in
                resumeSession = nil
                save(result)
            }
        }
        .sheet(isPresented: $choosingExecution, onDismiss: {
            if beginAfterSetup {
                beginAfterSetup = false
                capture = .lidar
            }
        }) {
            CaptureSetupView(onStandalone: {
                hybridDestination = nil
                beginAfterSetup = true
                choosingExecution = false
            }, onHybrid: { destination in
                hybridDestination = destination
                beginAfterSetup = true
                choosingExecution = false
            })
        }
        .sheet(item: $hybridDeliveryScan) { scan in
            HybridDeliveryView(scan: scan, directory: store.directory(for: scan), initialDestination: hybridDestination)
        }
        .sheet(isPresented: $showingLidGuide) {
            LidMeasurementGuide()
        }
        .onReceive(NotificationCenter.default.publisher(for: GaussianRecovery.sessionsDidChange).receive(on: RunLoop.main)) { _ in
            recoveryRevision &+= 1
        }
        .task(id: recoveryRefreshID) {
            guard recoveryRefreshID != nil else { return }
            let worker = Task.detached(priority: .utility) { GaussianRecovery.sessions() }
            let sessions = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled else { return }
            recoverySessions = sessions
        }
        .alert("Couldn’t Complete the Operation", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            if let pending = store.pendingCapture {
                Button("Retry Save") { store.error = nil; save(pending) }
            }
            Button("OK", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
        .confirmationDialog("Discard the pending capture?", isPresented: $discardPending, titleVisibility: .visible) {
            Button("Discard Capture", role: .destructive) { store.discardPendingCapture() }
        } message: {
            Text("This removes the capture’s temporary files.")
        }
    }

    private var savingOverlay: some View {
        ZStack {
            Rectangle().fill(.regularMaterial).ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(savingTitle).font(.title2.bold()).accessibilityIdentifier("savingState")
                    Text(store.savingStage).foregroundStyle(.secondary)
                    if store.savingTotalBytes > 0 {
                        ProgressView(value: Double(store.savingCompletedBytes), total: Double(store.savingTotalBytes))
                        let completed = ByteCountFormatter.string(fromByteCount: store.savingCompletedBytes, countStyle: .file)
                        let total = ByteCountFormatter.string(fromByteCount: store.savingTotalBytes, countStyle: .file)
                        Text("\(completed) of \(total)").monospacedDigit().accessibilityIdentifier("savingBytes")
                    } else if store.savingState.phase != .paused {
                        ProgressView()
                    }
                    if store.savingState.phase == .pauseRequested {
                        Text("Pausing after the current block finishes.").foregroundStyle(.secondary)
                    } else if store.savingState.phase == .paused {
                        Text("You can resume from here. Forma keeps your source files.").foregroundStyle(.secondary)
                    }
                    Button {
                        store.toggleSavingPause()
                    } label: {
                        Label(store.savingState.isPauseActive ? "Resume" : "Pause",
                              systemImage: store.savingState.isPauseActive ? "play.fill" : "pause.fill")
                        .foregroundStyle(FormaStyle.onAccent)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .accessibilityIdentifier("pauseSaving")
                    Button("Cancel and Keep Capture", role: .cancel) { store.cancelSaving() }
                        .buttonStyle(.glass)
                        .accessibilityIdentifier("cancelSaving")
                }
                .disabled(store.savingState.phase == .cancelled)
                .frame(maxWidth: 460, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.center, for: .alignment)
        }
        .accessibilityAddTraits(.isModal)
    }

    private var savingTitle: String {
        switch store.savingState.phase {
        case .paused: "Save Paused"
        case .cancelled: "Cancelling…"
        default: store.isRecoveringPending ? "Recovering Saves" : "Saving Capture"
        }
    }

    private var library: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if query.isEmpty {
                    hero
                    captureControls
                    pendingActions
                    if !recoverySessions.isEmpty { recoverySection }
                    Text("Saved Scans").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                if store.scans.isEmpty && query.isEmpty {
                    emptyLibrary
                } else {
                    let scans = visibleScans
                    if scans.isEmpty { ContentUnavailableView.search(text: query) }
                    ForEach(scans) { scan in
                        Button { selectedScan = scan } label: { ScanRow(scan: scan) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier(scan.isDemo ? "demoScan" : "scan-\(scan.id)")
                    }
                }
            }
            .frame(maxWidth: 840)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
        }
        .background(FormaStyle.background)
    }

    private var hero: some View {
        let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            VStack(alignment: .leading, spacing: 8) {
                Text("Scan in 3D")
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                    .foregroundStyle(FormaStyle.cream)
                    .accessibilityAddTraits(.isHeader)
                Label("Processed on your devices", systemImage: "lock.shield")
                    .font(.subheadline)
                    .foregroundStyle(FormaStyle.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)
            Image(.formaSculpture)
                .resizable().scaledToFit()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(FormaStyle.panel, in: .rect(cornerRadius: 24))
    }

    private var captureControls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Capture").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            let layout = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                ForEach(ScanMode.allCases) { mode in
                    modeButton(mode)
                }
            }
            Text(selectedMode.shortDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("captureModeDescription")
            if selectedMode == .object {
                Button("Measure a Lid or Part", systemImage: "ruler") { showingLidGuide = true }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("objectLidGuide")
            }
            PrimaryButton(title: selectedMode.captureAction, symbol: "viewfinder") {
                if selectedMode == .lidar { choosingExecution = true }
                else {
                    hybridDestination = nil
                    capture = selectedMode
                }
            }
            .accessibilityIdentifier("startCapture")
            .disabled(!canStartCapture)
            Button {
                selectedMode = .lidar
                hybridDestination = nil
                capture = .lidar
            } label: {
                Label("Capture for Gaussian Splatting", systemImage: "sparkles")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(minHeight: 44)
            }
            .buttonStyle(.glass)
            .tint(.primary)
            .disabled(!canStartCapture)
            .accessibilityIdentifier("newGaussian")
        }
    }

    private func modeButton(_ mode: ScanMode) -> some View {
        let selected = mode == selectedMode
        return Button { selectedMode = mode } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: mode.symbol).font(.title3)
                    .foregroundStyle(selected ? FormaStyle.accent : .secondary)
                    .accessibilityHidden(true)
                Text(mode.captureTitle).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .padding(10)
            .background(selected ? FormaStyle.accent.opacity(0.12) : FormaStyle.panel, in: .rect(cornerRadius: 16))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 16).strokeBorder(FormaStyle.accent, lineWidth: 1.5) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint(mode.shortDescription)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("mode-\(mode.rawValue)")
    }

    @ViewBuilder private var pendingActions: some View {
        if let pending = store.pendingCapture, !store.isSaving {
            VStack(alignment: .leading, spacing: 10) {
                Text("Pending Capture").font(.headline)
                Button { save(pending) } label: { Label("Retry Save", systemImage: "arrow.clockwise") }
                    .buttonStyle(.bordered).accessibilityIdentifier("retrySave")
                Button("Discard Capture", role: .destructive) { discardPending = true }
            }
        }
        if store.pendingSaveCount > 0, !store.isSaving {
            Button {
                Task { await store.recoverPendingSaves() }
            } label: {
                Label("Recover Pending Saves (\(store.pendingSaveCount))", systemImage: "externaldrive.badge.exclamationmark")
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("recoverPendingSaves")
        }
    }

    private var recoverySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Gaussian Projects").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            ForEach(recoverySessions) { session in
                Button { resumeSession = session } label: {
                    HStack(spacing: 12) {
                        Image(systemName: session.state == "exported" ? "checkmark.circle" : "arrow.clockwise")
                            .foregroundStyle(FormaStyle.accent)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(session.state == "exported" ? "Save Gaussian Model" : "Continue Training").font(.headline)
                            Text("\(session.step.formatted()) steps · \(session.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .padding(14)
                    .background(FormaStyle.panel, in: .rect(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .disabled(!canStartCapture)
                .accessibilityIdentifier("resumeGaussian")
            }
        }
    }

    private var emptyLibrary: some View {
        ContentUnavailableView {
            Label("No Saved Scans", systemImage: "square.stack.3d.up")
        } description: {
            Text("Capture a space, an object, or a floor plan to add it to your library.")
        } actions: {
            Button("Explore a Sample") {
                Task {
                    let result = CaptureResult(mesh: DemoGeometry.sculpture(), mode: .lidar, duration: 0,
                        isDemo: true, note: "Generated geometry for exploring the viewer. The mesh is untextured and uses meters.")
                    if let scan = await store.save(result) { selectedScan = scan }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .accessibilityIdentifier("exploreDemo")
            .disabled(!canStartCapture)
        }
        .frame(maxWidth: .infinity)
        .background(FormaStyle.panel, in: .rect(cornerRadius: 20))
    }

    private func save(_ result: CaptureResult) {
        capture = nil
        Task {
            if let scan = await store.save(result) {
                tab = .library
                selectedScan = scan
                if (scan.statistics?["remoteProcessingPending"] ?? 0) > 0 { hybridDeliveryScan = scan }
            }
        }
    }
}

private struct ScanRow: View {
    var scan: ScanRecord
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: scan.isDemo ? "torus" : scan.gaussianModelFile != nil ? "sparkles" : scan.mode.symbol)
                .font(.title2).foregroundStyle(FormaStyle.accent)
                .frame(width: 48, height: 48)
                .background(FormaStyle.accent.opacity(0.11), in: .rect(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(scan.name).font(.headline).foregroundStyle(.primary)
                if scan.isDemo {
                    Text("Sample Model").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text("\(scan.mode.title) · \(scan.createdAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .padding(12)
        .background(FormaStyle.panel, in: .rect(cornerRadius: 16))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

extension ScanRecord: Hashable {
    static func == (lhs: ScanRecord, rhs: ScanRecord) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
