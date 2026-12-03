import SwiftUI

struct GuideView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Get a Better Scan")
                    .font(.system(.largeTitle, design: .serif, weight: .medium))
                    .foregroundStyle(FormaStyle.cream)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    tip("Spaces", detail: "Move slowly and capture each surface from several angles. Maximum Quality uses 4K where available and adds high-resolution stills. Forma leaves surfaces without a usable photo neutral.", symbol: "viewfinder")
                    Divider()
                    tip("Objects", detail: "Use soft, even lighting and walk around a still object at several heights. A textured background helps keep tracking steady. Avoid glass, mirrors, and glossy surfaces.", symbol: "cube.transparent")
                    Divider()
                    tip("Floor Plans", detail: "Follow RoomPlan’s prompts as you scan walls, doors, and windows. Forma saves the resulting model and RoomPlan data.", symbol: "square.split.bottomrightquarter")
                    Divider()
                    tip("Gaussian Splatting", detail: "Open a saved LiDAR scan with photos and choose Train Gaussian Splatting. Use a downscale factor of 1 for full resolution. Train from a checkpoint to pick up where you left off.", symbol: "sparkles")
                }
                .padding(.horizontal, 18)
                .background(FormaStyle.panel, in: .rect(cornerRadius: 20))

                VStack(alignment: .leading, spacing: 8) {
                    Label("Check the Scale", systemImage: "ruler").font(.headline)
                    Text("Compare known distances against the same points in your model. Measurements in Forma are estimates.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(FormaStyle.background)
    }

    private func tip(_ title: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 16)
    }
}
