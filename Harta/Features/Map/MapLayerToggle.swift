import SwiftUI

struct MapLayerToggle: View {
    let overlay: MapOverlay
    @AppStorage(MapOverlay.preferenceKey) private var selection = 0

    private var isOn: Binding<Bool> {
        Binding(
            get: { overlay.isEnabled(in: selection) },
            set: { enabled in
                let updated = enabled ? (selection | overlay.rawValue) : (selection & ~overlay.rawValue)
                if selection != updated { selection = updated }
            }
        )
    }

    var body: some View {
        Toggle(isOn: isOn) {
            Label {
                VStack(alignment: .leading, spacing: 4) {
                    Text(overlay.title)
                    Text(overlay.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: overlay.symbol)
                    .foregroundStyle(HartaColors.accent)
            }
        }
        .tint(HartaColors.accent)
        .accessibilityIdentifier("layers.\(overlay.key)")
    }
}
