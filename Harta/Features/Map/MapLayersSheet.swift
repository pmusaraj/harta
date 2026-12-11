import SwiftUI

struct MapLayersSheet: View {
    let onFindLiveChargers: () -> Void
    @AppStorage(MapOverlay.preferenceKey) private var selection = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(MapOverlay.allCases) { overlay in
                        MapLayerToggle(overlay: overlay)
                    }
                } footer: {
                    Text("Layers work with every map style. Zoom in to see places and paths. Coverage varies by area; missing markers don’t mean no places exist.")
                }
                Section {
                    Button("Turn off all layers") { selection = 0 }
                        .disabled(MapOverlay.enabledCount(in: selection) == 0)
                }
                Section {
                    Button(action: onFindLiveChargers) {
                        Label {
                            Text("Find live chargers nearby")
                        } icon: {
                            Image(systemName: "ev.charger.fill")
                                .foregroundStyle(HartaColors.accent)
                        }
                    }
                    .accessibilityIdentifier("layers.liveChargers")
                } footer: {
                    Text("Checks live EV charger availability around your location or map center via TomTom.")
                }
            }
            .navigationTitle("Map layers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(HartaColors.accent)
    }
}
