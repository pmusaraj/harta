import CarPlay
import CoreLocation
import MapKit
import UIKit

/// Formats Harta routes, EV stations, and Ferrostar navigation updates into CarPlay model objects.
enum CarPlayNavigationFormatting {
    static func travelEstimates(distanceMeters: Double, durationSeconds: Double) -> CPTravelEstimates {
        let safeMeters = (distanceMeters.isFinite && distanceMeters >= 0) ? distanceMeters : 0
        let safeSeconds = (durationSeconds.isFinite && durationSeconds >= 0) ? durationSeconds : 0
        let distanceRemaining = Measurement<UnitLength>(value: safeMeters, unit: .meters)
        let displayDistance: Measurement<UnitLength> = if safeMeters >= 1_000 {
            distanceRemaining.converted(to: .kilometers)
        } else {
            Measurement<UnitLength>(value: safeMeters.rounded(), unit: .meters)
        }
        return CPTravelEstimates(
            distanceRemaining: distanceRemaining,
            distanceRemainingToDisplay: displayDistance,
            timeRemaining: safeSeconds
        )
    }

    static func mapItem(for place: Place) -> MKMapItem {
        let trimmedAddress = place.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = trimmedAddress.isEmpty ? nil : MKAddress(fullAddress: trimmedAddress, shortAddress: nil)
        let item = MKMapItem(
            location: CLLocation(latitude: place.latitude, longitude: place.longitude),
            address: address
        )
        item.name = place.name
        return item
    }

    static func trip(from origin: Place, to destination: Place, route: MapRoute) -> CPTrip {
        let summary = route.summary
        let details = destination.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let choice = CPRouteChoice(
            summaryVariants: [summary],
            additionalInformationVariants: details.isEmpty ? [] : [details],
            selectionSummaryVariants: [summary]
        )
        choice.userInfo = route
        let trip = CPTrip(
            origin: mapItem(for: origin),
            destination: mapItem(for: destination),
            routeChoices: [choice]
        )
        trip.userInfo = destination
        return trip
    }

    static func maneuver(
        instruction: String,
        secondary: String?,
        symbolName: String,
        distanceMeters: Double,
        durationSeconds: Double
    ) -> CPManeuver {
        let maneuver = CPManeuver()
        let trimmedPrimary = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = trimmedPrimary.isEmpty ? "Follow the route" : trimmedPrimary
        let trimmedSecondary = secondary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !trimmedSecondary.isEmpty, trimmedSecondary != primary {
            maneuver.instructionVariants = [primary, "\(primary) · \(trimmedSecondary)"]
        } else {
            maneuver.instructionVariants = [primary]
        }
        maneuver.dashboardInstructionVariants = [primary]

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 28, weight: .bold)
        let icon = UIImage(systemName: symbolName, withConfiguration: symbolConfig)
            ?? UIImage(systemName: "arrow.up", withConfiguration: symbolConfig)
        maneuver.symbolImage = icon
        maneuver.dashboardSymbolImage = icon
        maneuver.initialTravelEstimates = travelEstimates(
            distanceMeters: distanceMeters,
            durationSeconds: durationSeconds
        )
        return maneuver
    }

    static func evStationSubtitle(for station: EVStationAvailability) -> String {
        var parts = [station.statusSummary]
        if let maxPowerLabel = station.maxPowerLabel {
            parts.append(maxPowerLabel)
        }
        if let distanceMeters = station.distanceMeters {
            parts.append(NavigationModel.distance(distanceMeters))
        }
        return parts.joined(separator: " · ")
    }
}
