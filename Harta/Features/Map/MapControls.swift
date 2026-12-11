import SwiftUI

struct MapControls: View {
    let isLocating: Bool
    let chargersActive: Bool
    let isCheckingChargers: Bool
    let onChargers: () -> Void
    let onSaved: () -> Void
    let onLocate: () -> Void
    let onSearch: () -> Void
    let onVoiceSearch: () -> Void
    let onLayers: () -> Void
    @AppStorage(MapOverlay.preferenceKey) private var selection = 0

    var body: some View {
        let enabledCount = MapOverlay.enabledCount(in: selection)

        GlassEffectContainer(spacing: 10) {
            VStack(alignment: .trailing, spacing: 10) {
                Button(action: onChargers) {
                    Group {
                        if isCheckingChargers {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Finding nearby EV chargers")
                        } else {
                            Label(
                                chargersActive ? "EV chargers" : "Show nearby EV chargers",
                                systemImage: "ev.charger.fill"
                            )
                            .labelStyle(.iconOnly)
                            .foregroundStyle(chargersActive ? HartaColors.evAvailable : .primary)
                        }
                    }
                    .frame(width: 46, height: 46)
                    .contentShape(.circle)
                }
                .glassEffect(.regular.interactive(), in: .circle)
                .disabled(isCheckingChargers)
                .accessibilityIdentifier("map.chargers")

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

                HStack(spacing: 10) {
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

                    MapSearchBar(action: onSearch, onVoiceSearch: onVoiceSearch)
                }
            }
        }
        .buttonStyle(.plain)
        .font(.body)
    }
}
