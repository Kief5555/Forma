import SwiftUI
import UniformTypeIdentifiers

struct DeviceInspectorView: View {
    @EnvironmentObject private var store: ScanStore
    @State private var report: DeviceHardwareReport?
    @State private var exportDocument: HardwareReportDocument?
    @State private var isExporting = false
    @State private var exportError: String?

    private var diskFree: String {
        guard let values = try? store.baseURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
              let bytes = values.volumeAvailableCapacityForImportantUsage else { return "Not available" }
        return Self.bytes(UInt64(max(0, bytes)))
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Device Capabilities")
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                    .foregroundStyle(FormaStyle.cream)
                    .accessibilityAddTraits(.isHeader)
                if let report {
                    identity(report)
                    reconstruction(report)
                    cameras(report)
                    arFormats(report)
                    resources(report)
                    auxiliarySensors(report)
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            do {
                                exportDocument = HardwareReportDocument(data: try report.jsonData())
                                isExporting = true
                            } catch { exportError = error.localizedDescription }
                        } label: {
                            Label("Export JSON Diagnostics", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity).padding(.vertical, 12)
                        }.buttonStyle(.bordered).tint(FormaStyle.accent).accessibilityIdentifier("hardware-export-json")
                        Button("Refresh Diagnostics") { self.report = DeviceHardwareReport.capture() }
                            .font(.system(size: 12)).accessibilityIdentifier("hardware-refresh")
                        Text("\(report.capturedAt.formatted(date: .abbreviated, time: .shortened)) query. The available memory can change later.")
                            .font(.system(size: 11)).foregroundStyle(FormaStyle.muted)
                    }
                    Text("This diagnosis consults capabilities without activating the camera, recording sensors or requesting permissions. The file does not include your name, serial number, unique identifiers, location or photos.")
                        .font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(5)
                    Text("Each camera format lists the resolution and frame rate available for that configuration. The combination of cameras and formats varies by device.")
                        .font(.system(size: 12)).foregroundStyle(FormaStyle.muted).lineSpacing(5)
                    Text("FORMA / \(report.applicationVersion ?? "—") (\(report.applicationBuild ?? "—")) · METAL + RGB-D")
                        .font(.system(size: 9, design: .monospaced)).tracking(1).foregroundStyle(FormaStyle.muted)
                        .accessibilityIdentifier("hardware-app-version")
                } else { ProgressView("Checking device capabilities…").tint(FormaStyle.accent) }
            }
            .frame(maxWidth: 780, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }.background(FormaStyle.background)
            .task { if report == nil { report = DeviceHardwareReport.capture() } }
            .fileExporter(isPresented: $isExporting, document: exportDocument, contentType: .json,
                          defaultFilename: "Forma-Capabilities") { result in
                if case .failure(let error) = result { exportError = error.localizedDescription }
            }
            .alert("Couldn’t Export Diagnostics", isPresented: Binding(
                get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("OK", role: .cancel) { exportError = nil }
            } message: { Text(exportError ?? "") }
    }
    private func identity(_ report: DeviceHardwareReport) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "iphone.gen3").font(.system(size: 65, weight: .ultraLight)).foregroundStyle(FormaStyle.accent)
            Text(report.hardwareModel ?? "Simulator").font(.system(size: 19, weight: .medium, design: .serif))
            Text("iOS \(report.operatingSystemVersion)").font(.system(size: 11, design: .monospaced)).foregroundStyle(FormaStyle.muted)
            if !report.isPhysicalDevice {
                Text("SIMULATOR · PHYSICAL SENSORS UNAVAILABLE")
                    .font(.system(size: 9, design: .monospaced)).foregroundStyle(FormaStyle.accent)
            }
        }.frame(maxWidth: .infinity).padding(26).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 22))
    }
    private func reconstruction(_ report: DeviceHardwareReport) -> some View {
        VStack(spacing: 0) {
            capability("LiDAR Reconstruction", report.ar.sceneMesh)
            Divider().overlay(.white.opacity(0.06))
            capability("Depth of scene", report.ar.sceneDepth)
            Divider().overlay(.white.opacity(0.06))
            capability("Local photogrammetry", report.ar.localPhotogrammetry)
            Divider().overlay(.white.opacity(0.06))
            capability("RoomPlan", report.ar.roomPlan)
        }.padding(.horizontal, 18).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
    }
    private func cameras(_ report: DeviceHardwareReport) -> some View {
        DisclosureGroup {
            if report.cameras.isEmpty {
                Text("No physical camera inventory available.").font(.caption).foregroundStyle(FormaStyle.muted)
            }
            ForEach(report.cameras) { camera in
                DisclosureGroup(camera.displayName) {
                    VStack(alignment: .leading, spacing: 12) {
                        value("Formats", "\(camera.formats.count)")
                        value("Largest Supported Photo", camera.largestPhotoDimensions?.label ?? "Not available")
                        value("Major video raster", camera.largestVideoDimensions?.label ?? "Not available")
                        value("Maximum frequency of some formatting", camera.maximumFramesPerSecond.map { Self.rate($0) + " fps" } ?? "Not available")
                        value("Minimum Focus Distance", camera.minimumFocusDistanceMillimeters.map { "\($0) mm" } ?? "Unknown")
                        Text("Maximums may belong to different formats.").font(.caption2).foregroundStyle(FormaStyle.muted)
                        ForEach(camera.formats) { format in
                            DisclosureGroup("\(format.videoDimensions.label) · \(Self.rates(format.frameRates))") {
                                cameraFormat(format).padding(.vertical, 8)
                            }.font(.system(size: 11))
                        }
                    }.padding(.vertical, 12)
                }.font(.system(size: 13)).padding(.vertical, 8)
            }
        } label: { Label("Cameras and formats ( \(report.cameras.count))", systemImage: "camera") }
            .tint(FormaStyle.accent).padding(20).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
            .accessibilityIdentifier("hardware-cameras")
    }
    private func cameraFormat(_ format: DeviceHardwareReport.CameraFormat) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            value("Format", format.pixelFormat)
            value("Field of vision", format.fieldOfViewDegrees.map { Self.rate($0) + "°" } ?? "Unknown")
            value("Binning", format.isBinned ? "Yes" : "No")
            value("HDR available", format.supportsHDR ? "Yes" : "No")
            value("Photos", format.photoDimensions?.map(\.label).joined(separator: ", ") ?? "Not available")
            if let aperture = format.aperture {
                value("Recommended openings", aperture.recommendedStops?.map { "ƒ/" + Self.rate($0) }.joined(separator: ", ") ?? "Not available")
                value("Shutter Priority", aperture.supportsShutterPriority ? "Supported" : "Unsupported")
            }
            ForEach(Array(format.depthFormats.enumerated()), id: \.offset) { _, depth in
                value("Depth \(depth.pixelFormat)", "\(depth.dimensions?.label ?? "Resolution not available") · \(Self.rates(depth.frameRates))")
                if depth.dimensionsUnavailableReason != nil {
                    Text("This format does not publish a valid depth resolution; it is checked with the actual buffer of a capture.")
                        .font(.caption2).foregroundStyle(FormaStyle.muted)
                }
            }
            if format.depthFormats.isEmpty { value("Depth", "No associated formatting") }
        }
    }
    private func arFormats(_ report: DeviceHardwareReport) -> some View {
        DisclosureGroup {
            VStack(spacing: 12) {
                capability("Classified mesh", report.ar.classifiedMesh)
                capability("Soft depth", report.ar.smoothedSceneDepth)
                ForEach(report.ar.videoFormats) { format in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(format.dimensions.label) · \(format.framesPerSecond) fps")
                        Text((format.recommendedForHighResolution ? "Supports recommended HiRes capture" : "Video Format") + (format.supportsHDR ? " · HDR" : ""))
                            .font(.caption2).foregroundStyle(FormaStyle.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("The real HiRes photo is checked when capturing. These formats do not certify 48 MP or sustained FPS.")
                    .font(.caption2).foregroundStyle(FormaStyle.muted)
            }.font(.system(size: 12)).padding(.top, 12)
        } label: { Label("ARKit capture (\(report.ar.videoFormats.count) formats)", systemImage: "viewfinder") }
            .tint(FormaStyle.accent).padding(20).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
    }
    private func resources(_ report: DeviceHardwareReport) -> some View {
        VStack(spacing: 18) {
            value("Space available", diskFree)
            value("Physical memory of the iPhone", report.memory.physicalBytes.map(Self.bytes) ?? "Not checked")
            value("Additional memory available now", report.memory.processAvailableBytes.map(Self.bytes) ?? "Not checked")
            value("Thermal status", thermalText)
            if let gpu = report.gpu {
                value(report.isPhysicalDevice ? "GPU" : "Simulation host GPU", gpu.name)
                value("Metal Families", gpu.supportedFamilies.joined(separator: ", "))
                value("Recommended set of work", gpu.recommendedWorkingSetBytes.map(Self.bytes) ?? "Not available")
                if gpu.recommendedWorkingSetUnavailableReason != nil {
                    Text("Metal did not provide a valid memory recommendation in this query.")
                        .font(.caption2).foregroundStyle(FormaStyle.muted)
                }
                value("Largest Metal Buffer", Self.bytes(gpu.maximumBufferLengthBytes))
                value("Metal memory assigned now", Self.bytes(gpu.currentlyAllocatedBytes))
            }
            value("Account/Subscription", "Not needed")
            Text("Memory figures are instantaneous estimates of the system; they do not guarantee a future reserve.")
                .font(.caption2).foregroundStyle(FormaStyle.muted)
        }.padding(20).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
    }
    private func auxiliarySensors(_ report: DeviceHardwareReport) -> some View {
        DisclosureGroup {
            VStack(spacing: 0) {
                capability("Accelerometer", report.motion.accelerometer)
                capability("Gyroscope", report.motion.gyroscope)
                capability("Magnetometer", report.motion.magnetometer)
                capability("Merged movement", report.motion.fusedDeviceMotion)
                capability("Relative Altitude", report.motion.relativeAltitude)
                capability("Absolute Altitude", report.motion.absoluteAltitude)
                capability("UWB · distancia precisa", report.nearby.preciseDistance)
                capability("UWB · address", report.nearby.direction)
                Text("Availability is consulted. Forma does not initiate measurements or request location for this diagnosis.")
                    .font(.caption2).foregroundStyle(FormaStyle.muted)
            }
        } label: { Label("Additional Sensors", systemImage: "gyroscope") }
            .tint(FormaStyle.accent).padding(20).background(FormaStyle.panel, in: RoundedRectangle(cornerRadius: 20))
    }
    private var thermalText: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }
    private func capability(_ title: String, _ supported: Bool?) -> some View {
        HStack {
            Text(title).font(.system(size: 13))
            Spacer()
            if let supported {
                Image(systemName: supported ? "checkmark.circle.fill" : "minus.circle")
                    .foregroundStyle(supported ? Color.green.opacity(0.8) : FormaStyle.muted)
                    .accessibilityLabel(supported ? "Available" : "Not available")
            } else { Text("Unchecked").font(.caption2).foregroundStyle(FormaStyle.muted) }
        }.padding(.vertical, 12)
    }
    private func value(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(FormaStyle.muted)
            Spacer(); Text(detail).multilineTextAlignment(.trailing)
        }.font(.system(size: 12))
    }
    private static func bytes(_ value: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(min(value, UInt64(Int64.max))), countStyle: .memory)
    }
    private static func rate(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...2))) }
    private static func rates(_ ranges: [DeviceHardwareReport.FrameRateRange]) -> String {
        ranges.map { $0.minimum == $0.maximum ? rate($0.maximum) : rate($0.minimum) + "–" + rate($0.maximum) }.joined(separator: ", ") + " fps"
    }
}

private struct HardwareReportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
