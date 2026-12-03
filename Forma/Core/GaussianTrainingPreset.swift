import Foundation

/// Visible shortcuts for the existing training controls, never engine limits.
/// These budgets describe appearance optimization, not geometric accuracy.
enum GaussianTrainingPreset: String, CaseIterable, Identifiable {
    case preview, balanced, detail
    var id: String { rawValue }
    var title: String {
        switch self {
        case .preview: return "Preview"
        case .balanced: return "Balanced"
        case .detail: return "More detail"
        }
    }
    var iterations: Int {
        switch self {
        case .preview: return 1_000
        case .balanced: return 3_000
        case .detail: return 10_000
        }
    }
    var downscale: Float { self == .preview ? 2 : 1 }
    func apply(iterations: inout String, downscale: inout String, preservingScale: Bool) {
        iterations = String(self.iterations)
        if !preservingScale { downscale = String(format: "%g", self.downscale) }
    }
    static let explanation = "Preview: 1,000 steps, factor 2. Balanced: 3,000, factor 1. More detail: 10,000, factor 1. They are editable starting points: more steps do not guarantee better appearance or geometric accuracy."
}
