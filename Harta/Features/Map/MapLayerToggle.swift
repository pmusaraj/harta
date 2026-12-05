import SwiftUI

struct MapLayerToggle: View {
    let overlay: MapOverlay
    @AppStorage(MapOverlay.preferenceKey) private var selection = 0
    @State private var isOn = false

    var body: some View {
        Toggle(isOn: $isOn) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(overlay.title)
                    Text(overlay.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: overlay.symbol)
            }
        }
        .accessibilityIdentifier("layers.\(overlay.key)")
        .onAppear {
            isOn = overlay.isEnabled(in: selection)
        }
        .onChange(of: isOn) { _, enabled in
            let updated = enabled ? (selection | overlay.rawValue) : (selection & ~overlay.rawValue)
            if selection != updated { selection = updated }
        }
        .onChange(of: selection) { _, newSelection in
            let updated = overlay.isEnabled(in: newSelection)
            if isOn != updated { isOn = updated }
        }
    }
}
