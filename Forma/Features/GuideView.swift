import SwiftUI

struct GuideView: View {
    @State private var showingLidGuide = false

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
                    Button("Measure a Lid or Part", systemImage: "ruler") { showingLidGuide = true }
                        .padding(.bottom, 16)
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
        .sheet(isPresented: $showingLidGuide) { LidMeasurementGuide() }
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

struct LidMeasurementGuide: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Capture the Rim") {
                    Text("Choose Object. Remove the lid and circle the container, including views from above.")
                }
                Section("Measure the Fit") {
                    Text("Open the saved scan and tap Measure in 3D. Pick opposite points on the outer rim for a slip-over lid, or on the inner seat for an insert.")
                    Text("Measure across the rim in two directions. You can calibrate the scale in millimeters using two marks a known distance apart.")
                }
                Section("Check Before Printing") {
                    Text("Check the rim, lip depth, and clearance with calipers.")
                }
            }
            .navigationTitle("Measure a Lid or Part")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
