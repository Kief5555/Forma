import SwiftUI
import ImageIO

/// Browses the original frames without keeping full-resolution photos in memory.
struct CapturePhotoBrowser: View {
    let directory: URL
    @Environment(\.dismiss) private var dismiss
    @State private var frames: [RGBDFrameRecord] = []
    @State private var index = 0
    @State private var preview: UIImage?
    @State private var original: URL?
    @State private var error: String?

    private var frame: RGBDFrameRecord? { frames.indices.contains(index) ? frames[index] : nil }

    var body: some View {
        NavigationStack {
            Group {
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFit()
                        .accessibilityLabel("Camera frame \(index + 1) of \(frames.count)")
                } else if let error {
                    ContentUnavailableView("Photo Unavailable", systemImage: "photo",
                                           description: Text(error))
                } else {
                    ProgressView("Opening original photos…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaInset(edge: .bottom) {
                if !frames.isEmpty {
                    HStack {
                        Button("Previous Photo", systemImage: "chevron.left") { index -= 1 }
                            .labelStyle(.iconOnly).disabled(index == 0)
                        Spacer(minLength: 8)
                        Text("\(index + 1) of \(frames.count)").monospacedDigit()
                        Spacer(minLength: 8)
                        Button("Next Photo", systemImage: "chevron.right") { index += 1 }
                            .labelStyle(.iconOnly).disabled(index >= frames.count - 1)
                    }
                    .controlSize(.large)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 8)
                    .background(.bar)
                }
            }
            .navigationTitle("Original Photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                if let original {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: original).accessibilityLabel("Share Original Photo")
                    }
                }
            }
            .task { await loadFrames() }
            .task(id: frame?.id) { if let frame { await display(frame) } }
        }
    }

    private func loadFrames() async {
        do {
            let directory = directory
            frames = try await Task.detached(priority: .userInitiated) {
                let manifest = try RGBDDatasetManifest.load(from: directory)
                return manifest.frames.enumerated().sorted {
                    $0.element.timestamp == $1.element.timestamp
                        ? $0.offset < $1.offset : $0.element.timestamp < $1.element.timestamp
                }.map(\.element)
            }.value
            if frames.isEmpty { error = "This scan has no saved camera frames." }
        } catch { self.error = "The saved camera frames could not be opened." }
    }

    private func display(_ frame: RGBDFrameRecord) async {
        preview = nil
        original = nil
        error = nil
        let directory = directory
        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let url = try ScanExportSource.file(frame.rgbFile, in: directory)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1200
                  ] as CFDictionary) else {
                throw ScanExportError.invalid("The original image could not be decoded.")
            }
            let turns = (try? GaussianViewpoint(frame: frame).uprightPresentation.presentationQuarterTurns) ?? 0
            return (image, url, turns)
        }
        do {
            let (image, url, turns) = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                          onCancel: { worker.cancel() })
            try Task.checkCancellation()
            let orientation: UIImage.Orientation = [.up, .right, .down, .left][turns]
            preview = UIImage(cgImage: image, scale: 1, orientation: orientation)
            original = url
        } catch is CancellationError {
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
