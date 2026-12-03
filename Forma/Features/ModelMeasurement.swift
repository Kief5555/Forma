import Foundation

enum ModelMeasurement {
    enum Unit: String, CaseIterable, Identifiable {
        case millimeters, centimeters, meters, inches
        var id: Self { self }
        var title: String { rawValue.capitalized }

        var symbol: String {
            switch self {
            case .millimeters: "mm"
            case .centimeters: "cm"
            case .meters: "m"
            case .inches: "in"
            }
        }

        private var unitsPerMeter: Double {
            switch self {
            case .millimeters: 1000
            case .centimeters: 100
            case .meters: 1
            case .inches: 1 / 0.0254
            }
        }

        func convert(_ value: Float, scale: Double, area: Bool) -> Double? {
            guard scale.isFinite, scale > 0 else { return nil }
            let multiplier = unitsPerMeter * scale
            let converted = Double(value) * (area ? multiplier * multiplier : multiplier)
            return converted.isFinite && converted >= 0 ? converted : nil
        }

        func label(_ value: Float?, scale: Double = 1, area: Bool = false) -> String {
            let decimals = self == .millimeters ? 1 : 3
            let number = value.flatMap { convert($0, scale: scale, area: area) }
                .map { $0.formatted(.number.precision(.fractionLength(0...decimals))) } ?? "—"
            return "\(number) \(symbol)\(area ? "²" : "")"
        }
    }

    static func scaleKey(for scanID: UUID) -> String { "measurementScale.\(scanID.uuidString)" }

    static func calibration(measuredMeters: Float?, actualMillimeters: Double) -> Double? {
        guard let measuredMeters, measuredMeters.isFinite, measuredMeters > 0,
              actualMillimeters.isFinite, actualMillimeters > 0 else { return nil }
        let factor = actualMillimeters / (Double(measuredMeters) * 1000)
        return factor.isFinite && factor > 0 ? factor : nil
    }
}
