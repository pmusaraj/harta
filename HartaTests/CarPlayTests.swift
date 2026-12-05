import CarPlay
import Foundation
import Testing
@testable import Harta

@Suite(.serialized)
struct CarPlayTests {
    @Test func formatsTravelEstimatesAcrossUnitsAndInvalidInputs() {
        let shortEstimates = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 450, durationSeconds: 95)
        #expect(shortEstimates.distanceRemaining.unit == .meters)
        #expect(shortEstimates.distanceRemainingToDisplay.unit == .meters)
        #expect(shortEstimates.distanceRemainingToDisplay.value == 450)
        #expect(shortEstimates.timeRemaining == 95)

        let longEstimates = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 2_500, durationSeconds: 300)
        #expect(longEstimates.distanceRemainingToDisplay.unit == .kilometers)
        #expect(abs(longEstimates.distanceRemainingToDisplay.value - 2.5) < 0.001)

        let invalidEstimates = CarPlayNavigationFormatting.travelEstimates(distanceMeters: .nan, durationSeconds: -20)
        #expect(invalidEstimates.distanceRemaining.value == 0)
        #expect(invalidEstimates.timeRemaining == 0)
    }

    @Test func createsTripAndMapItemFromPlaceAndRoute() {
        let origin = Place(id: "origin", name: "Start", address: "100 Rue Saint-Paul", latitude: 45.5019, longitude: -73.5674)
        let destination = Place(id: "dest", name: "Ionity Hub", address: "123 Main St", latitude: 45.5100, longitude: -73.5500)
        let route = MapRoute(
            points: [
                MapRoute.Point(latitude: 45.5019, longitude: -73.5674),
                MapRoute.Point(latitude: 45.5100, longitude: -73.5500),
            ],
            steps: [],
            seconds: 480,
            kilometers: 3.4
        )

        let item = CarPlayNavigationFormatting.mapItem(for: destination)
        #expect(item.name == "Ionity Hub")

        let trip = CarPlayNavigationFormatting.trip(from: origin, to: destination, route: route)
        #expect(trip.routeChoices.count == 1)
        #expect(trip.routeChoices.first?.summaryVariants.first == route.summary)
        #expect((trip.userInfo as? Place)?.id == "dest")
    }

    @Test func formatsManeuverAndEVStationSubtitle() {
        let maneuver = CarPlayNavigationFormatting.maneuver(
            instruction: "Turn right onto Rue Sainte-Catherine",
            secondary: "Toward Peel",
            symbolName: "arrow.turn.up.right",
            distanceMeters: 1_200,
            durationSeconds: 120
        )
        #expect(maneuver.instructionVariants.first == "Turn right onto Rue Sainte-Catherine")
        #expect(maneuver.dashboardInstructionVariants.first == "Turn right onto Rue Sainte-Catherine")
        #expect(maneuver.symbolImage != nil)
        #expect(maneuver.initialTravelEstimates?.distanceRemainingToDisplay.unit == .kilometers)

        let station = EVStationAvailability(
            id: "tomtom-ev:1",
            place: Place(id: "tomtom-ev:1", name: "Fastned", address: "", latitude: 48.8, longitude: 2.3),
            networkName: "Fastned",
            distanceMeters: 650,
            connectors: [
                EVConnectorStatus(
                    id: "c1",
                    type: "IEC62196Type2CCS",
                    powerKW: 150,
                    available: 2,
                    occupied: 2,
                    reserved: 0,
                    outOfService: 0,
                    unknown: 0,
                    total: 4
                )
            ],
            updatedAt: .now,
            hasLiveStatus: true
        )
        #expect(CarPlayNavigationFormatting.evStationSubtitle(for: station) == "2 of 4 available · 150 kW · 650 m")
    }

    @MainActor
    @Test func navigationSessionStartsStopsAndPreservesStartIfNeededIdempotency() {
        let session = NavigationSession.shared
        session.stop()
        #expect(!session.isNavigating)
        #expect(session.activeNavigation == nil)

        let dest1 = Place(id: "d1", name: "One", address: "", latitude: 45.5, longitude: -73.5)
        let first = session.start(destination: dest1, mode: .driving)
        #expect(session.isNavigating)
        #expect(session.activeNavigation === first)

        // Calling startIfNeeded again keeps the active session idempotent.
        first.startIfNeeded()
        #expect(session.activeNavigation === first)

        let dest2 = Place(id: "d2", name: "Two", address: "", latitude: 45.6, longitude: -73.6)
        let second = session.start(destination: dest2, mode: .driving)
        #expect(session.activeNavigation === second)
        #expect(first !== second)

        session.stop()
        #expect(!session.isNavigating)
        #expect(session.activeNavigation == nil)
    }
}
