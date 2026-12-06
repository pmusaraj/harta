import SwiftUI

struct MapControls: View {
    let isLocating: Bool
    let onSaved: () -> Void
    let onLocate: () -> Void
    let onSearch: () -> Void
    let onLayers: () -> Void
    @AppStorage(MapOverlay.preferenceKey) private var selection = 0

    var body: some View {
        let enabledCount = MapOverlay.enabledCount(in: selection)

        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: 10) {
                VStack(spacing: 0) {
                    Button(action: onLayers) {
                        Label("Layers", systemImage: "square.3.layers.3d")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.primary)
                            .frame(width: 46, height: 46)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel("Map layers")
                    .accessibilityValue("\(enabledCount) enabled")
                    .accessibilityIdentifier("map.layers")

                    Divider()
                        .frame(width: 26)

                    Button(action: onLocate) {
                        Group {
                            if isLocating {
                                ProgressView()
                                    .controlSize(.small)
                                    .accessibilityLabel("Finding your location")
                            } else {
                                Label("Show my location", systemImage: "location.fill")
                                    .labelStyle(.iconOnly)
                                    .foregroundStyle(HartaColors.accent)
                            }
                        }
                        .frame(width: 46, height: 46)
                        .contentShape(.rect)
                    }
                    .disabled(isLocating)
                    .accessibilityIdentifier("map.locate")
                }
                .glassEffect(.regular.interactive(), in: .capsule)

                HStack(spacing: 10) {
                    MapSearchBar(action: onSearch)

                    Button(action: onSaved) {
                        Label {
                            Text("Saved")
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        } icon: {
                            Image(systemName: "bookmark.fill")
                                .foregroundStyle(HartaColors.accent)
                        }
                        .padding(.horizontal, 16)
                        .frame(minHeight: 48)
                        .contentShape(.capsule)
                    }
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .accessibilityLabel("Saved")
                    .accessibilityIdentifier("map.saved")
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if enabledCount > 0 {
                Text(enabledCount.formatted())
                    .font(.caption.bold())
                    .monospacedDigit()
                    .foregroundStyle(HartaColors.accentBadgeForeground)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(HartaColors.accent, in: .capsule)
                    .overlay {
                        Capsule().strokeBorder(.background, lineWidth: 1.5)
                    }
                    .offset(x: 4, y: -4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .font(.body)
    }
}
