import CarPlay
import Foundation
import Testing
import UIKit
@testable import Harta

@Suite(.serialized)
struct CarPlayTests {
    @Test func formatsTravelEstimatesAcrossUnitsAndInvalidInputs() {
        let metricLocale = Locale(identifier: "en_CA")
        let shortEstimates = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 450, durationSeconds: 95, locale: metricLocale)
        #expect(shortEstimates.distanceRemaining.unit == .meters)
        #expect(shortEstimates.distanceRemainingToDisplay.unit == .meters)
        #expect(shortEstimates.distanceRemainingToDisplay.value == 450)
        #expect(shortEstimates.timeRemaining == 95)

        let roundedHalfUp = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 6_566, durationSeconds: 660, locale: metricLocale)
        #expect(roundedHalfUp.distanceRemaining.unit == .kilometers)
        #expect(roundedHalfUp.distanceRemainingToDisplay.unit == .kilometers)
        #expect(abs(roundedHalfUp.distanceRemaining.value - 6.5) < 0.001)
        #expect(abs(roundedHalfUp.distanceRemainingToDisplay.value - 6.5) < 0.001)

        let roundedDownKm = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 1_240, durationSeconds: 120, locale: metricLocale)
        #expect(abs(roundedDownKm.distanceRemainingToDisplay.value - 1.0) < 0.001)

        let roundedHalfKm = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 1_260, durationSeconds: 130, locale: metricLocale)
        #expect(abs(roundedHalfKm.distanceRemainingToDisplay.value - 1.5) < 0.001)

        let imperialLocale = Locale(identifier: "en_US")
        let halfMiles = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 2_414, durationSeconds: 180, locale: imperialLocale)
        #expect(halfMiles.distanceRemaining.unit == .miles)
        #expect(halfMiles.distanceRemainingToDisplay.unit == .miles)
        #expect(abs(halfMiles.distanceRemainingToDisplay.value - 1.5) < 0.001)

        let wholeMiles = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 6_566, durationSeconds: 420, locale: imperialLocale)
        #expect(wholeMiles.distanceRemainingToDisplay.unit == .miles)
        #expect(abs(wholeMiles.distanceRemainingToDisplay.value - 4.0) < 0.001)

        let shortImperial = CarPlayNavigationFormatting.travelEstimates(distanceMeters: 300, durationSeconds: 45, locale: imperialLocale)
        #expect(shortImperial.distanceRemainingToDisplay.unit == .feet)
        #expect(abs(shortImperial.distanceRemainingToDisplay.value - 984) < 1)

        let invalidEstimates = CarPlayNavigationFormatting.travelEstimates(distanceMeters: .nan, durationSeconds: -20, locale: metricLocale)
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
            distanceMeters: 2_500,
            durationSeconds: 180
        )
        #expect(maneuver.instructionVariants.first == "Turn right onto Rue Sainte-Catherine")
        #expect(maneuver.dashboardInstructionVariants.first == "Turn right onto Rue Sainte-Catherine")
        #expect(maneuver.cardBackgroundColor != nil)
        #expect(maneuver.symbolImage != nil)
        let maneuverUnit = maneuver.initialTravelEstimates?.distanceRemainingToDisplay.unit
        #expect(maneuverUnit == .kilometers || maneuverUnit == .miles)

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

    @Test func rendersDistinctAvailabilityStatusIconsForCarPlayChargers() throws {
        let place = Place(id: "ev-icon", name: "Station", address: "", latitude: 45.5, longitude: -73.5)
        let stations = [
            EVStationAvailability(
                id: "s-avail",
                place: place,
                networkName: nil,
                distanceMeters: 100,
                connectors: [EVConnectorStatus(id: "c", type: "CCS", powerKW: 150, available: 2, occupied: 2, reserved: 0, outOfService: 0, unknown: 0, total: 4)],
                updatedAt: .now,
                hasLiveStatus: true
            ),
            EVStationAvailability(
                id: "s-occ",
                place: place,
                networkName: nil,
                distanceMeters: 200,
                connectors: [EVConnectorStatus(id: "c", type: "CCS", powerKW: 150, available: 0, occupied: 4, reserved: 0, outOfService: 0, unknown: 0, total: 4)],
                updatedAt: .now,
                hasLiveStatus: true
            ),
            EVStationAvailability(
                id: "s-oos",
                place: place,
                networkName: nil,
                distanceMeters: 300,
                connectors: [EVConnectorStatus(id: "c", type: "CCS", powerKW: 150, available: 0, occupied: 0, reserved: 0, outOfService: 4, unknown: 0, total: 4)],
                updatedAt: .now,
                hasLiveStatus: true
            ),
            EVStationAvailability(
                id: "s-unk",
                place: place,
                networkName: nil,
                distanceMeters: 400,
                connectors: [],
                updatedAt: .now,
                hasLiveStatus: false
            ),
        ]

        var pngs: Set<Data> = []
        for station in stations {
            let image = CarPlayNavigationFormatting.evStationStatusImage(for: station)
            #expect(image.size == CGSize(width: 34, height: 34))
            #expect(image.renderingMode == .alwaysOriginal)
            #expect(image.cgImage != nil)
            pngs.insert(try #require(image.pngData()))
        }
        #expect(pngs.count == 4)
    }

    @MainActor
    @Test func buildsVoiceControlTemplateAndMapsVoiceStates() {
        let promptFirst = CarPlayNavigationFormatting.voiceControlTemplate(startsWithPermissionPrompt: true)
        #expect(promptFirst.voiceControlStates.count == 4)
        #expect(promptFirst.voiceControlStates.first?.identifier == CarPlayNavigationFormatting.VoiceControlStateID.permission.rawValue)
        for state in promptFirst.voiceControlStates {
            #expect(state.image != nil)
            #expect(state.image?.renderingMode == .alwaysOriginal)
            #expect((state.image?.size.width ?? 0) <= 150)
            #expect((state.image?.size.height ?? 0) <= 150)
        }

        let preparingFirst = CarPlayNavigationFormatting.voiceControlTemplate(startsWithPermissionPrompt: false)
        #expect(preparingFirst.voiceControlStates.first?.identifier == CarPlayNavigationFormatting.VoiceControlStateID.preparing.rawValue)

        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: .requestingPermission, isSearching: false) == .permission)
        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: .preparing, isSearching: false) == .preparing)
        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: .downloading(0.5), isSearching: false) == .preparing)
        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: .listening, isSearching: false) == .listening)
        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: .processing, isSearching: false) == .processing)
        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: nil, isSearching: true) == .processing)
        #expect(CarPlayNavigationFormatting.voiceControlStateID(for: nil, isSearching: false) == .preparing)
    }
}
