import SwiftUI

/// Compact card displaying live EV connector availability inside `PlaceSheet`.
struct EVAvailabilityCard: View {
    let state: EVAvailabilityModel.State
    let onRetry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch state {
            case .idle:
                EmptyView()
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Checking live charger availability…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            case .missingKey:
                Label("Live EV availability is not configured for this build.", systemImage: "bolt.slash")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            case .notFound:
                HStack {
                    Label("No live availability data for this charger.", systemImage: "bolt.slash")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry", action: onRetry)
                        .font(.subheadline)
                }
            case .unavailable(let message):
                HStack {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Retry", action: onRetry)
                        .font(.subheadline)
                }
            case .loaded(let station):
                loadedContent(for: station)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .clipShape(.rect(cornerRadius: 12))
    }

    @ViewBuilder
    private func loadedContent(for station: EVStationAvailability) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                EVStatusBadge(station: station)
                if let network = station.networkName, !network.isEmpty {
                    Text(network)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Refresh charger status", systemImage: "arrow.clockwise", action: onRetry)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .frame(minWidth: 44, minHeight: 44)
        }

        if !station.connectors.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(station.connectors) { connector in
                    connectorRow(connector, hasLiveStatus: station.hasLiveStatus)
                }
            }
        }

        HStack(spacing: 4) {
            if station.hasLiveStatus {
                Text("Updated")
                Text(station.updatedAt, style: .time)
            } else {
                Text("Connector summary")
            }
            Text("· © TomTom")
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func connectorRow(_ connector: EVConnectorStatus, hasLiveStatus: Bool) -> some View {
        HStack(spacing: 8) {
            Label(connector.displayType, systemImage: "bolt.fill")
                .font(.subheadline)
            if let powerLabel = connector.powerLabel {
                Text(powerLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary)
                    .clipShape(.capsule)
            }
            Spacer()
            Text(connectorAvailabilityText(connector, hasLiveStatus: hasLiveStatus))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(connectorStatusColor(connector, hasLiveStatus: hasLiveStatus))
        }
    }

    private func connectorAvailabilityText(_ connector: EVConnectorStatus, hasLiveStatus: Bool) -> String {
        guard hasLiveStatus else {
            return connector.total > 0 ? "\(connector.total) total" : "Plug"
        }
        guard connector.total > 0 else { return "Unknown" }
        if connector.outOfService >= connector.total {
            return "Out of service"
        }
        return "\(connector.available) of \(connector.total) free"
    }

    private func connectorStatusColor(_ connector: EVConnectorStatus, hasLiveStatus: Bool) -> Color {
        guard hasLiveStatus, connector.total > 0 else { return .secondary }
        if connector.available > 0 { return HartaColors.evAvailable }
        if connector.outOfService >= connector.total { return HartaColors.evOutOfService }
        return HartaColors.evOccupied
    }
}
