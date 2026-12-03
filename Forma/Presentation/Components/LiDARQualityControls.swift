import SwiftUI

struct LiDARQualityControls: View {
    @Binding var settings: LiDARQualitySettings
    var includeCaptureSettings = true
    var captureSettingsLocked = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var toleranceWidth = 92.0
    @FocusState private var toleranceFocused: Bool

    var body: some View {
        DisclosureGroup("Geometry and detail") {
            VStack(alignment: .leading, spacing: 10) {
                if includeCaptureSettings {
                    Toggle("Recognize walls and floors when capturing", isOn: $settings.nativePlaneAssistance)
                        .disabled(captureSettingsLocked)
                        .frame(minHeight: minimumControlHeight)
                    Text("ARKit can flatten the surfaces it recognizes. Disable it to preserve real reliefs.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("More overlapping photographs", isOn: $settings.densePhotographs)
                        .disabled(captureSettingsLocked)
                        .frame(minHeight: minimumControlHeight)
                    Text("Save views with half scroll between photos. Increases storage and processing; retains the target of 5 fps.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Reduce noise on flat surfaces", isOn: $settings.correctPlanarNoise)
                    .frame(minHeight: minimumControlHeight)
                    .accessibilityIdentifier("planarNoiseCorrection")
                if settings.correctPlanarNoise {
                    let layout = dynamicTypeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text("Maximum displacement (mm)")
                        TextField("3", value: Binding(get: { Double(settings.planarToleranceMeters) * 1000 },
                            set: { settings.planarToleranceMeters = Float($0 / 1000) }), format: .number)
                            .frame(width: toleranceWidth).frame(minHeight: minimumControlHeight).textFieldStyle(.roundedBorder)
                            .focused($toleranceFocused)
                            .accessibilityLabel("Maximum displacement in millimetres")
                            .accessibilityHint("Enter a positive value. It only modifies the processed copy.")
                            #if os(iOS)
                            .keyboardType(.decimalPad)
                            #endif
                            .accessibilityIdentifier("planarToleranceMillimeters")
                    }
                    if !settings.planarToleranceMeters.isFinite || settings.planarToleranceMeters <= 0 {
                        Text("Introduces a tolerance greater than zero.")
                            .font(.footnote).foregroundStyle(.red)
                            .accessibilityIdentifier("planarToleranceValidation")
                    }
                    Text("Only large regions compatible with a plane; retains edges, indexes and scale. A relief less than tolerance can be confused with noise. The original copy is preserved.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Text("ARKit does not offer a resolution or triangle density control of the LiDAR. More photos can improve the texture, not the physical accuracy of the sensor.")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(.top, 8)
        }.font(.subheadline)
        #if os(iOS)
        .toolbar {
            if toleranceFocused {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { toleranceFocused = false }
                }
            }
        }
        #endif
    }

    private var minimumControlHeight: CGFloat {
        #if os(iOS)
        44
        #else
        24
        #endif
    }
}
