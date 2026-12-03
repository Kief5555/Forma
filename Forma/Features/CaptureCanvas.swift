import SwiftUI

struct CaptureCanvas<Preview: View, Tools: View, Controls: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let preview: Preview
    @ViewBuilder let tools: Tools
    @ViewBuilder let controls: Controls

    var body: some View {
        ZStack {
            FormaStyle.background.ignoresSafeArea()
            preview.ignoresSafeArea()
            LinearGradient(stops: [
                .init(color: .black.opacity(0.79), location: 0),
                .init(color: .clear, location: 0.24),
                .init(color: .clear, location: 0.62),
                .init(color: .black.opacity(0.9), location: 1)
            ], startPoint: .top, endPoint: .bottom)
            .ignoresSafeArea().allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button(action: close) {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }
                    .buttonStyle(.glass).buttonBorderShape(.circle).tint(.white)
                    .accessibilityLabel("Close Capture")
                    .accessibilityIdentifier("closeCapture")

                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    tools
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)

                ViewThatFits(in: .vertical) {
                    VStack(spacing: 0) {
                        Spacer(minLength: 24)
                        bottomControls
                    }
                    ScrollView { bottomControls }
                        .defaultScrollAnchor(.bottom, for: .alignment)
                }
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
    }

    private var bottomControls: some View {
        VStack(spacing: 12) { controls }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 490)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
    }
}

struct CapturePrompt: View {
    let title: String
    var guidance: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if let guidance, !guidance.isEmpty {
                Text(guidance).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(.black.opacity(0.83), in: .rect(cornerRadius: 18))
    }
}

struct CaptureSettingsButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
        }
        .buttonStyle(.glass).buttonBorderShape(.circle).tint(.white)
        .accessibilityLabel("Capture Settings")
        .accessibilityIdentifier("captureSettings")
    }
}

struct CaptureSettingsSheet<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @ViewBuilder let content: Content

    var body: some View {
        NavigationStack {
            Form { content }
                .navigationTitle("Capture Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}
