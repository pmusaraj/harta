import SwiftUI

/// Accessible icon-and-text summary badge for an EV station's live connector availability.
struct EVStatusBadge: View {
    let station: EVStationAvailability

    private var presentation: (symbol: String, color: Color) {
        switch station.availabilityStatus {
        case .available:
            return ("checkmark.circle.fill", HartaColors.evAvailable)
        case .occupied:
            return ("clock.fill", HartaColors.evOccupied)
        case .outOfService:
            return ("xmark.octagon.fill", HartaColors.evOutOfService)
        case .unknown:
            return (station.hasLiveStatus && station.totalCount > 0 ? "questionmark.circle" : "info.circle", .secondary)
        }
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
