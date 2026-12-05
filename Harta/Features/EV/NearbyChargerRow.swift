import SwiftUI

/// List row displaying one nearby EV charging station and its live stall summary.
struct NearbyChargerRow: View {
    let station: EVStationAvailability
    let onSelect: () -> Void

    private var connectorSummary: String? {
        var seen: Set<String> = []
        let types = station.connectors
            .map(\.displayType)
            .filter { seen.insert($0).inserted }
        guard !types.isEmpty else { return nil }
        return types.joined(separator: ", ")
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(station.place.name)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                    Spacer()
                    if let distanceMeters = station.distanceMeters {
                        Text(NavigationModel.distance(distanceMeters))
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                EVStatusBadge(station: station)

                HStack(spacing: 8) {
                    if let maxPowerLabel = station.maxPowerLabel {
                        Text("Up to \(maxPowerLabel)")
                    }
                    if let connectorSummary {
                        Text(connectorSummary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if !station.place.address.isEmpty {
                    Text(station.place.address)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
