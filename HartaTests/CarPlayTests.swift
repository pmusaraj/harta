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

    @MainActor
    @Test(.timeLimit(.minutes(1))) func navigationSessionShowsBriefArrivedBannerThenAutoDismisses() async throws {
        let session = NavigationSession.shared
        session.stop()
        defer { session.stop() }

        let dest = Place(id: "carplay-arrival", name: "Destination", address: "123 Main", latitude: 45.5000, longitude: -73.5700)
        let nav = session.start(destination: dest, mode: .driving, arrivalBannerDuration: .milliseconds(60))
        #expect(session.isNavigating)
        #expect(session.lastArrival == nil)

        #expect(!nav.evaluateArrival(with: .init(
            coordinate: CLLocationCoordinate2D(latitude: 45.50135, longitude: -73.5700),
            reportedSpeedMetersPerSecond: 6,
            remainingRouteDistanceMeters: 150,
            remainingStepCount: 1
        )))
        #expect(!nav.arrived)
        #expect(session.isNavigating)
        #expect(session.lastArrival == nil)

        #expect(nav.evaluateArrival(with: .init(
            coordinate: CLLocationCoordinate2D(latitude: 45.50018, longitude: -73.5700),
            reportedSpeedMetersPerSecond: 4,
            remainingRouteDistanceMeters: 20,
            remainingStepCount: 1
        )))
        #expect(nav.arrived)
        #expect(session.isNavigating)
        #expect(session.lastArrival == NavigationSession.ArrivalEvent(navigationID: nav.id, destination: dest))

        try await Task.sleep(for: .milliseconds(120))
        #expect(!session.isNavigating)
        #expect(session.activeNavigation == nil)
        #expect(session.lastArrival == NavigationSession.ArrivalEvent(navigationID: nav.id, destination: dest))

        // Early manual dismissal while arrived stops cleanly.
        let second = session.start(destination: dest, mode: .driving, arrivalBannerDuration: .seconds(5))
        #expect(second.evaluateArrival(with: .init(
            coordinate: CLLocationCoordinate2D(latitude: 45.50018, longitude: -73.5700),
            reportedSpeedMetersPerSecond: 4,
            remainingRouteDistanceMeters: 20,
            remainingStepCount: 1
        )))
        #expect(session.isNavigating)
        session.stop()
        #expect(!session.isNavigating)
        #expect(session.activeNavigation == nil)
    }

    @MainActor
    @Test func usesExpectedNavigationZoomAndEVToggleButtonImages() throws {
        #expect(CarPlayMapViewController.defaultNavigationZoom == 14.5)

        let inactive = CarPlayNavigationFormatting.evToggleBarButtonImage(isActive: false)
        let active = CarPlayNavigationFormatting.evToggleBarButtonImage(isActive: true)
        #expect(inactive.cgImage != nil || inactive.isSymbolImage)
        #expect(inactive.renderingMode == .alwaysTemplate)
        let cgImage = try #require(active.cgImage)
        #expect(active.size == CGSize(width: 28, height: 28))
        #expect(active.renderingMode == .alwaysTemplate)
        #expect(try #require(inactive.pngData()) != #require(active.pngData()))

        let width = cgImage.width
        let height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var opaqueCount = 0
        for index in stride(from: 3, to: pixels.count, by: 4) where pixels[index] > 128 {
            opaqueCount += 1
        }
        let opaqueFraction = Double(opaqueCount) / Double(width * height)
        #expect(opaqueFraction > 0.10 && opaqueFraction < 0.55)
    }

    @Test func parsesCarPlayDashboardLaunchURLs() throws {
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: CarPlayNavigationFormatting.CarPlayLaunchAction.voice.url) == .voice)
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: CarPlayNavigationFormatting.CarPlayLaunchAction.search.url) == .search)
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: CarPlayNavigationFormatting.CarPlayLaunchAction.navigate.url) == .navigate)

        let uppercase = try #require(URL(string: "HARTA://CarPlay/VOICE/"))
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: uppercase) == .voice)

        let wrongHost = try #require(URL(string: "harta://other/voice"))
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: wrongHost) == nil)

        let wrongScheme = try #require(URL(string: "https://example.com/carplay/voice"))
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: wrongScheme) == nil)

        let unknownAction = try #require(URL(string: "harta://carplay/unknown"))
        #expect(CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: unknownAction) == nil)
    }

    @MainActor
    @Test func buildsCarPlayDashboardShortcutsWithinCarPlayLimits() {
        let home = Place(id: "home-id", name: "Apartment", address: "100 Main St", latitude: 45.50, longitude: -73.57, savedIcon: SavedPlaceIcon.home.rawValue)
        let work = Place(id: "work-id", name: "Studio", address: "200 Peel St", latitude: 45.51, longitude: -73.56, savedIcon: SavedPlaceIcon.work.rawValue)

        let sets: [([Place], [String])] = [
            ([], ["Voice Search", "Search"]),
            ([home], ["Home", "Voice Search"]),
            ([home, work], ["Home", "Work"]),
        ]

        for (places, expectedTitles) in sets {
            let buttons = CarPlayNavigationFormatting.dashboardButtons(
                places: places,
                onNavigate: { _ in },
                onOpenAction: { _ in }
            )
            #expect(buttons.count <= 2)
            #expect(buttons.compactMap(\.titleVariants.first) == expectedTitles)
            for button in buttons {
                #expect(!button.titleVariants.isEmpty)
                #expect(!(button.titleVariants.first?.isEmpty ?? true))
                #expect(button.image.size.width <= 30)
                #expect(button.image.size.height <= 30)
                #expect(button.image.renderingMode == .alwaysOriginal)
                #expect(button.image.cgImage != nil)
            }
        }
    }

    @MainActor
    @Test func computesFullScreenAndDashboardNavigationInsets() {
        let fullBounds = CGRect(x: 0, y: 0, width: 800, height: 480)
        let fullBrowse = CarPlayMapViewController.navigationContentInset(for: fullBounds, isNavigating: false, isDashboard: false)
        #expect(fullBrowse.left == 0)
        #expect(abs(fullBrowse.top - fullBounds.height * 0.56) < 0.001)

        let fullNav = CarPlayMapViewController.navigationContentInset(for: fullBounds, isNavigating: true, isDashboard: false)
        #expect(abs(fullNav.left - fullBounds.width * 0.52) < 0.001)
        #expect(abs(fullNav.top - fullBounds.height * 0.56) < 0.001)

        let dashboardBounds = CGRect(x: 0, y: 0, width: 400, height: 300)
        let dashboardBrowse = CarPlayMapViewController.navigationContentInset(for: dashboardBounds, isNavigating: false, isDashboard: true)
        #expect(dashboardBrowse.left == 0)
        #expect(abs(dashboardBrowse.top - dashboardBounds.height * 0.35) < 0.001)

        let dashboardNav = CarPlayMapViewController.navigationContentInset(for: dashboardBounds, isNavigating: true, isDashboard: true)
        #expect(dashboardNav.left == 0)
        #expect(abs(dashboardNav.top - dashboardBounds.height * 0.35) < 0.001)

        #expect(CarPlayMapViewController.navigationContentInset(for: fullBounds, isNavigating: false, isDashboard: false, isPreviewingRoute: true) == .zero)
        #expect(CarPlayMapViewController.navigationContentInset(for: dashboardBounds, isNavigating: false, isDashboard: true, isPreviewingRoute: true) == .zero)
    }

    @Test func infoPlistDeclaresCarPlayDashboardScene() throws {
        #expect(Bundle.main.object(forInfoDictionaryKey: "CPSupportsDashboardNavigationScene") == nil)

        let manifest = try #require(Bundle.main.object(forInfoDictionaryKey: "UIApplicationSceneManifest") as? [String: Any])
        #expect(manifest["CPSupportsDashboardNavigationScene"] as? Bool == true)
        let configurations = try #require(manifest["UISceneConfigurations"] as? [String: Any])
        let dashboardConfigs = try #require(configurations["CPTemplateApplicationDashboardSceneSessionRoleApplication"] as? [[String: Any]])
        #expect(!dashboardConfigs.isEmpty)
        #expect(dashboardConfigs.first?["UISceneClassName"] as? String == "CPTemplateApplicationDashboardScene")
    }

    @MainActor
    @Test func carPlaySceneDelegatesRespondToRequiredObjCSelectors() {
        let dashboardDelegate = CarPlayDashboardSceneDelegate()
        #expect(dashboardDelegate.responds(to: #selector(CPTemplateApplicationDashboardSceneDelegate.templateApplicationDashboardScene(_:didConnect:to:))))
        #expect(dashboardDelegate.responds(to: #selector(CPTemplateApplicationDashboardSceneDelegate.templateApplicationDashboardScene(_:didDisconnect:from:))))

        let sceneDelegate = CarPlaySceneDelegate()
        #expect(sceneDelegate.responds(to: #selector(CPTemplateApplicationSceneDelegate.templateApplicationScene(_:didConnect:to:))))
        #expect(sceneDelegate.responds(to: #selector(CPTemplateApplicationSceneDelegate.templateApplicationScene(_:didDisconnect:from:))))
    }

    @MainActor
    @Test func sharingAppDelegateConfiguresAllSceneRoles() {
        let carPlayConfig = SharingAppDelegate.sceneConfiguration(for: .carTemplateApplication)
        #expect(carPlayConfig.name == "CarPlay")
        #expect(carPlayConfig.sceneClass === CPTemplateApplicationScene.self)
        #expect(carPlayConfig.delegateClass === CarPlaySceneDelegate.self)

        let dashboardConfig = SharingAppDelegate.sceneConfiguration(for: .CPTemplateApplicationDashboardSceneSessionRoleApplication)
        #expect(dashboardConfig.name == "CarPlayDashboard")
        #expect(dashboardConfig.sceneClass === CPTemplateApplicationDashboardScene.self)
        #expect(dashboardConfig.delegateClass === CarPlayDashboardSceneDelegate.self)

        let phoneConfig = SharingAppDelegate.sceneConfiguration(for: .windowApplication)
        #expect(phoneConfig.name == "Default")
        #expect(phoneConfig.delegateClass === SharingSceneDelegate.self)
    }

    @Test func carPlayKeyboardLimitationPolicyHidesSearchAndRedirectsToVoice() {
        #expect(CarPlayNavigationFormatting.showsKeyboardSearchButton(isKeyboardLimited: false))
        #expect(!CarPlayNavigationFormatting.showsKeyboardSearchButton(isKeyboardLimited: true))
        #expect(CarPlayNavigationFormatting.effectiveSearchAction(isKeyboardLimited: false) == .search)
        #expect(CarPlayNavigationFormatting.effectiveSearchAction(isKeyboardLimited: true) == .voice)
    }

    @MainActor
    @Test func carPlayCoordinatorConformsToSessionAndSearchLifecycleDelegates() {
        #expect(CarPlayTemplateCoordinator.conforms(to: CPSessionConfigurationDelegate.self))
        #expect(CarPlayTemplateCoordinator.instancesRespond(to: #selector(CPSessionConfigurationDelegate.sessionConfiguration(_:limitedUserInterfacesChanged:))))
        #expect(CarPlayTemplateCoordinator.instancesRespond(to: #selector(CPInterfaceControllerDelegate.templateWillDisappear(_:animated:))))
        #expect(CarPlayTemplateCoordinator.instancesRespond(to: #selector(CPInterfaceControllerDelegate.templateDidDisappear(_:animated:))))
        #expect(CarPlayTemplateCoordinator.instancesRespond(to: #selector(CPInterfaceControllerDelegate.templateDidAppear(_:animated:))))
        #expect(CarPlayTemplateCoordinator.instancesRespond(to: #selector(CPSearchTemplateDelegate.searchTemplateSearchButtonPressed(_:))))
    }

    @Test func compactDistanceFormatsMetricAndImperial() {
        let metricLocale = Locale(identifier: "en_CA")
        #expect(CarPlayNavigationFormatting.compactDistance(3, locale: metricLocale) == "0 m")
        #expect(CarPlayNavigationFormatting.compactDistance(339, locale: metricLocale) == "340 m")
        #expect(CarPlayNavigationFormatting.compactDistance(1_247, locale: metricLocale) == "1.2 km")
        #expect(CarPlayNavigationFormatting.compactDistance(24_800, locale: metricLocale) == "25 km")
        #expect(CarPlayNavigationFormatting.compactDistance(.nan, locale: metricLocale) == nil)
        #expect(CarPlayNavigationFormatting.compactDistance(-10, locale: metricLocale) == nil)

        let imperialLocale = Locale(identifier: "en_US")
        #expect(CarPlayNavigationFormatting.compactDistance(106.7, locale: imperialLocale) == "350 ft")
        #expect(CarPlayNavigationFormatting.compactDistance(643.7, locale: imperialLocale) == "0.4 mi")
        #expect(CarPlayNavigationFormatting.compactDistance(40_233.6, locale: imperialLocale) == "25 mi")
    }

    @Test func formatsSameCityAndCrossCityCarPlaySearchSubtitles() {
        let metricLocale = Locale(identifier: "en_CA")
        let origin = CLLocationCoordinate2D(latitude: 45.5019, longitude: -73.5674)

        let olimpico1 = Place(
            id: "osm:1",
            name: "Café Olimpico",
            address: "Café Olimpico, 1333 Boulevard Robert-Bourassa, Montreal, QC, Canada",
            latitude: 45.5049,
            longitude: -73.5674,
            streetAddress: "1333 Boulevard Robert-Bourassa",
            neighbourhood: "Downtown Montreal",
            locality: "Montreal"
        )
        let olimpico2 = Place(
            id: "osm:2",
            name: "Café Olimpico",
            address: "Café Olimpico, 419 Rue Saint-Vincent, Montreal, QC, Canada",
            latitude: 45.5082,
            longitude: -73.5535,
            streetAddress: "419 Rue Saint-Vincent",
            neighbourhood: "Vieux Montréal",
            locality: "Montreal"
        )
        let starbucksNoStreet = Place(
            id: "osm:3",
            name: "Starbucks",
            address: "Bay Street Corridor, Montreal, QC, Canada",
            latitude: 45.5050,
            longitude: -73.5700,
            streetAddress: nil,
            neighbourhood: "Bay Street Corridor",
            locality: "Montreal"
        )
        let ruePeel = Place(
            id: "osm:4",
            name: "Rue Peel",
            address: "Downtown Montreal, Montreal, QC, Canada",
            latitude: 45.5000,
            longitude: -73.5740,
            streetAddress: "Rue Peel",
            neighbourhood: "Downtown Montreal",
            locality: "Montreal"
        )

        let sameCityEntries: [CarPlayNavigationFormatting.CarPlaySearchEntry] = [
            .place(olimpico1),
            .place(olimpico2),
            .place(starbucksNoStreet),
            .place(ruePeel),
        ]
        let sameCitySubtitles = CarPlayNavigationFormatting.searchSubtitles(for: sameCityEntries, origin: origin, locale: metricLocale)
        // 1333 Boulevard Robert-Bourassa (30) + Downtown Montreal (17) > 40 -> street only
        #expect(sameCitySubtitles[0].hasSuffix("· 1333 Boulevard Robert-Bourassa"))
        // 419 Rue Saint-Vincent (21) + Vieux Montréal (14) <= 40 -> street, neighbourhood
        #expect(sameCitySubtitles[1].hasSuffix("· 419 Rue Saint-Vincent, Vieux Montréal"))
        // No street -> neighbourhood fallback
        #expect(sameCitySubtitles[2].hasSuffix("· Bay Street Corridor"))
        // Street equals name -> omit duplicate street, show neighbourhood
        #expect(sameCitySubtitles[3].hasSuffix("· Downtown Montreal"))

        // Cross-city entries with identical locality name in different regions are not same city.
        let ottawaON = Place(
            id: "city:on",
            name: "Ottawa",
            address: "Ontario, Canada",
            latitude: 45.4215,
            longitude: -75.6972,
            streetAddress: nil,
            neighbourhood: nil,
            locality: "Ottawa"
        )
        let ottawaIL = Place(
            id: "city:il",
            name: "Ottawa",
            address: "Illinois, USA",
            latitude: 41.3456,
            longitude: -88.8426,
            streetAddress: nil,
            neighbourhood: nil,
            locality: "Ottawa"
        )
        let crossCityEntries: [CarPlayNavigationFormatting.CarPlaySearchEntry] = [.place(ottawaON), .place(ottawaIL)]
        #expect(CarPlayNavigationFormatting.sameCityKeys(in: crossCityEntries).isEmpty)
        let crossCitySubtitles = CarPlayNavigationFormatting.searchSubtitles(for: crossCityEntries, origin: origin, locale: metricLocale)
        #expect(crossCitySubtitles[0].hasSuffix("· Ontario, Canada"))
        #expect(crossCitySubtitles[1].hasSuffix("· Illinois, USA"))

        // Mixed list: only Montreal suggestions need detail resolution.
        let mtlSuggestion1 = PlaceSuggestion(id: "s1", name: "Starbucks", address: "Montreal, QC, Canada", distanceMeters: 250)
        let mtlSuggestion2 = PlaceSuggestion(id: "s2", name: "Starbucks", address: "Montreal, QC, Canada", distanceMeters: 600)
        let ottawaSuggestion = PlaceSuggestion(id: "s3", name: "Starbucks", address: "Ottawa, ON, Canada", distanceMeters: 165_000)
        let needsDetails = CarPlayNavigationFormatting.suggestionsNeedingDetails(
            suggestions: [mtlSuggestion1, ottawaSuggestion, mtlSuggestion2],
            savedPlaces: []
        )
        #expect(needsDetails.map(\.id) == ["s1", "s2"])

        let mixedEntries: [CarPlayNavigationFormatting.CarPlaySearchEntry] = [
            .place(olimpico2),
            .place(ottawaON),
            .place(olimpico1),
        ]
        let mixedSubtitles = CarPlayNavigationFormatting.searchSubtitles(for: mixedEntries, origin: origin, locale: metricLocale)
        #expect(mixedSubtitles[0].hasSuffix("· 419 Rue Saint-Vincent, Vieux Montréal"))
        #expect(mixedSubtitles[1].hasSuffix("· Ontario, Canada"))
        #expect(mixedSubtitles[2].hasSuffix("· 1333 Boulevard Robert-Bourassa"))

        // Saved place in same city shows "Saved · " prefix and strips redundant leading place name.
        let savedCafe = Place(
            id: "saved:1",
            name: "Café Olimpico",
            address: "Café Olimpico, 124 Rue Saint-Viateur Ouest, Montreal, QC, Canada",
            latitude: 45.5236,
            longitude: -73.5994
        )
        let savedEntries: [CarPlayNavigationFormatting.CarPlaySearchEntry] = [.saved(savedCafe), .place(olimpico2)]
        let savedSubtitles = CarPlayNavigationFormatting.searchSubtitles(for: savedEntries, origin: origin, locale: metricLocale)
        #expect(savedSubtitles[0].hasPrefix("Saved · "))
        #expect(savedSubtitles[0].hasSuffix("· 124 Rue Saint-Viateur Ouest"))
        #expect(!savedSubtitles[0].contains("Café Olimpico"))

        let savedOnly = CarPlayNavigationFormatting.savedPlaceSubtitle(for: savedCafe, origin: origin, locale: metricLocale)
        #expect(!savedOnly.contains("Café Olimpico"))
        #expect(savedOnly.contains("124 Rue Saint-Viateur Ouest"))
    }

    @Test func deduplicatesSavedAndOnlineSearchEntriesByIDAndProximity() {
        let saved = Place(id: "saved:1", name: "Café Olimpico", address: "124 Rue Saint-Viateur Ouest, Montreal, QC", latitude: 45.5236, longitude: -73.5994)
        let sameID = Place(id: "saved:1", name: "Café Olimpico Duplicate ID", address: "Montreal", latitude: 45.6, longitude: -73.7)
        let nearbySameName = Place(id: "osm:near", name: "Cafe Olimpico", address: "124 Rue Saint-Viateur Ouest, Montreal, QC", latitude: 45.5238, longitude: -73.5995)
        let distinctLocation = Place(id: "osm:other", name: "Café Olimpico", address: "419 Rue Saint-Vincent, Montreal, QC", latitude: 45.5082, longitude: -73.5535)

        let deduplicated = CarPlayNavigationFormatting.deduplicateSearchEntries(
            saved: [saved],
            online: [.place(sameID), .place(nearbySameName), .place(distinctLocation)]
        )
        #expect(deduplicated.map(\.id) == ["saved:1", "osm:other"])
    }
}
