import SwiftUI

enum FormaStyle {
    static let background = adaptive(light: 0xF5F2ED, dark: 0x0E0F11)
    static let panel = adaptive(light: 0xFFFDFA, dark: 0x191B1D)
    static let accent = adaptive(light: 0xA73513, dark: 0xFF7047, highContrastDark: 0xFF8866)
    static let onAccent = adaptive(light: 0xFFFFFF, dark: 0x161213)
    static let cream = adaptive(light: 0x25211E, dark: 0xF5EFE3)
    static let muted = adaptive(light: 0x645D57, dark: 0xA8AEAF, highContrastDark: 0xC5C9CA)

    private static func adaptive(light: UInt32, dark: UInt32, highContrastDark: UInt32? = nil) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark
                ? (traits.accessibilityContrast == .high ? highContrastDark ?? dark : dark)
                : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255,
                           green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

struct Eyebrow: View {
    var text: String
    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.medium).monospaced())
            .tracking(1)
            .foregroundStyle(FormaStyle.muted)
    }
}

struct PrimaryButton: View {
    var title: String
    var symbol: String = "arrow.up.right"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .foregroundStyle(FormaStyle.onAccent)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}
