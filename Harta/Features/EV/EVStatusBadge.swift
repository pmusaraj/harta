import SwiftUI

/// Accessible icon-and-text summary badge for an EV station's live connector availability.
struct EVStatusBadge: View {
    let station: EVStationAvailability

    private var presentation: (symbol: String, color: Color) {
        guard station.hasLiveStatus, station.totalCount > 0 else {
            return ("info.circle", .secondary)
        }
        if station.availableCount > 0 {
            return ("checkmark.circle.fill", HartaColors.evAvailable)
        }
        if station.outOfServiceCount >= station.totalCount {
            return ("xmark.octagon.fill", HartaColors.evOutOfService)
        }
        if station.occupiedCount > 0 || station.reservedCount > 0 {
            return ("clock.fill", HartaColors.evOccupied)
        }
        return ("questionmark.circle", .secondary)
    }

    var body: some View {
        Label {
            Text(station.statusSummary)
        } icon: {
            Image(systemName: presentation.symbol)
                .foregroundStyle(presentation.color)
        }
        .font(.subheadline.weight(.medium))
    }
}
