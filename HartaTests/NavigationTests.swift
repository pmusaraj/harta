import CoreLocation
import FerrostarCore
import FerrostarCoreFFI
import SwiftUI
import Testing
import UIKit
@testable import Harta

@MainActor
struct NavigationTests {
    @Test func handlesInvalidNavigationDistances() {
        #expect(NavigationModel.distance(.infinity) == "—")
        #expect(NavigationModel.distance(.nan) == "—")
        #expect(NavigationModel.distance(-1) == "0 m")
        #expect(NavigationModel.distance(123) == "123 m")
        #expect(!NavigationModel.distance(1e300).isEmpty)
    }

    @Test func normalizesValhallaLanguageTags() {
        #expect(NavigationModel.valhallaLanguage(for: ["en-CA"]) == "en-US")
        #expect(NavigationModel.valhallaLanguage(for: ["fr-CA"]) == "fr-FR")
        #expect(NavigationModel.valhallaLanguage(for: ["en-GB"]) == "en-GB")
        #expect(NavigationModel.valhallaLanguage(for: ["en-AU"]) == "en-AU")
        #expect(NavigationModel.valhallaLanguage(for: ["es-MX"]) == "es-ES")
        #expect(NavigationModel.valhallaLanguage(for: ["pt-BR"]) == "pt-BR")
        #expect(NavigationModel.valhallaLanguage(for: ["pt-PT"]) == "pt-PT")
        #expect(NavigationModel.valhallaLanguage(for: ["xx-YY"]) == "en-US")
        #expect(NavigationModel.valhallaLanguage(for: []) == "en-US")
    }

    @Test func computesCompassAndRouteBearings() throws {
        let origin = CLLocationCoordinate2D(latitude: 45.50, longitude: -73.57)
        let north = try #require(NavigationModel.bearing(from: origin, to: CLLocationCoordinate2D(latitude: 45.51, longitude: -73.57)))
        let east = try #require(NavigationModel.bearing(from: origin, to: CLLocationCoordinate2D(latitude: 45.50, longitude: -73.56)))
        let south = try #require(NavigationModel.bearing(from: origin, to: CLLocationCoordinate2D(latitude: 45.49, longitude: -73.57)))
        let west = try #require(NavigationModel.bearing(from: origin, to: CLLocationCoordinate2D(latitude: 45.50, longitude: -73.58)))

        #expect(north < 1 || north > 359)
        #expect(abs(east - 90) < 1)
        #expect(abs(south - 180) < 1)
        #expect(abs(west - 270) < 1)
        #expect(NavigationModel.bearing(from: origin, to: origin) == nil)

        let path = [
            origin,
            CLLocationCoordinate2D(latitude: 45.50, longitude: -73.568),
            CLLocationCoordinate2D(latitude: 45.502, longitude: -73.568),
        ]
        let initial = try #require(NavigationModel.routeBearing(from: origin, along: path))
        #expect(abs(initial - 90) < 2)
        let afterTurn = try #require(NavigationModel.routeBearing(
            from: CLLocationCoordinate2D(latitude: 45.50, longitude: -73.568),
            along: path
        ))
        #expect(afterTurn < 2 || afterTurn > 358)
        #expect(NavigationModel.routeBearing(from: origin, along: []) == nil)
    }

    @Test func splitsDrivingTrajectoryMonotonicallyAndHandlesLoops() throws {
        let p0 = MapRoute.Point(latitude: 45.500, longitude: -73.570)
        let p1 = MapRoute.Point(latitude: 45.500, longitude: -73.560)
        let p2 = MapRoute.Point(latitude: 45.510, longitude: -73.560)
        let routePoints = [p0, p1, p2]

        let atStart = try #require(MapRoute.splitTrajectory(points: routePoints, at: p0))
        #expect(atStart.completed.isEmpty)
        #expect(atStart.remaining == routePoints)
        #expect(atStart.segmentIndex == 0)

        let midSeg0 = try #require(MapRoute.splitTrajectory(
            points: routePoints,
            at: MapRoute.Point(latitude: 45.500, longitude: -73.565)
        ))
        #expect(midSeg0.segmentIndex == 0)
        #expect(abs(midSeg0.segmentFraction - 0.5) < 0.01)
        #expect(midSeg0.completed.count == 2)
        #expect(abs((midSeg0.completed.last?.longitude ?? 0) - (-73.565)) < 0.0001)
        #expect(midSeg0.remaining.count == 3)
        #expect(midSeg0.remaining.first == midSeg0.completed.last)

        let jitterBack = try #require(MapRoute.splitTrajectory(
            points: routePoints,
            at: MapRoute.Point(latitude: 45.500, longitude: -73.568),
            minimumSegmentIndex: midSeg0.segmentIndex,
            minimumSegmentFraction: midSeg0.segmentFraction
        ))
        #expect(jitterBack.segmentIndex == midSeg0.segmentIndex)
        #expect(jitterBack.segmentFraction == midSeg0.segmentFraction)
        #expect(jitterBack.completed == midSeg0.completed)

        let midSeg1 = try #require(MapRoute.splitTrajectory(
            points: routePoints,
            at: MapRoute.Point(latitude: 45.505, longitude: -73.560),
            minimumSegmentIndex: jitterBack.segmentIndex,
            minimumSegmentFraction: jitterBack.segmentFraction
        ))
        #expect(midSeg1.segmentIndex == 1)
        #expect(midSeg1.completed.count == 3)
        #expect(midSeg1.remaining.count == 2)
        #expect(midSeg1.remaining.first == midSeg1.completed.last)

        let atEnd = try #require(MapRoute.splitTrajectory(
            points: routePoints,
            at: p2,
            minimumSegmentIndex: midSeg1.segmentIndex,
            minimumSegmentFraction: midSeg1.segmentFraction
        ))
        #expect(atEnd.completed == routePoints)
        #expect(atEnd.remaining.isEmpty)

        // Out-and-back loop: GPS drift closer to the return lane still stays on the outbound leg locally.
        let loopPoints = [
            MapRoute.Point(latitude: 45.5000, longitude: -73.570),
            MapRoute.Point(latitude: 45.5000, longitude: -73.560),
            MapRoute.Point(latitude: 45.5002, longitude: -73.560),
            MapRoute.Point(latitude: 45.5002, longitude: -73.570),
        ]
        let outboundDrift = try #require(MapRoute.splitTrajectory(
            points: loopPoints,
            at: MapRoute.Point(latitude: 45.50015, longitude: -73.568)
        ))
        #expect(outboundDrift.segmentIndex == 0)

        // Jumping well beyond localSnapThresholdMeters (e.g. after a tunnel) recovers onto the later segment.
        let longJump = try #require(MapRoute.splitTrajectory(
            points: [
                MapRoute.Point(latitude: 45.5000, longitude: -73.570),
                MapRoute.Point(latitude: 45.5000, longitude: -73.560),
                MapRoute.Point(latitude: 45.5020, longitude: -73.560),
                MapRoute.Point(latitude: 45.5020, longitude: -73.570),
            ],
            at: MapRoute.Point(latitude: 45.5020, longitude: -73.565)
        ))
        #expect(longJump.segmentIndex == 2)
    }

    @Test func drivingModeSplitsTrajectoryWhileWalkingAndCyclingStayFullOpacity() {
        let dest = Place(id: "traj-dest", name: "Dest", address: "", latitude: 45.51, longitude: -73.56)
        let points = [
            MapRoute.Point(latitude: 45.500, longitude: -73.570),
            MapRoute.Point(latitude: 45.500, longitude: -73.560),
            MapRoute.Point(latitude: 45.510, longitude: -73.560),
        ]
        let midpoint = CLLocationCoordinate2D(latitude: 45.500, longitude: -73.565)

        let driving = NavigationModel(destination: dest, mode: .driving)
        driving.directions.showNavigationGeometry(points)
        driving.updateDrivingTrajectoryProgress(at: midpoint)
        #expect(driving.directions.hasRouteProgress)
        #expect(driving.directions.completedRoutePoints.count == 2)
        #expect(driving.directions.remainingRoutePoints.count == 3)
        driving.updateDrivingTrajectoryProgress(at: nil, arrived: true)
        #expect(driving.directions.completedRoutePoints == points)
        #expect(driving.directions.remainingRoutePoints.isEmpty)
        driving.stop()

        for nonDrivingMode in [TravelMode.walking, .cycling] {
            let model = NavigationModel(destination: dest, mode: nonDrivingMode)
            model.directions.showNavigationGeometry(points)
            model.updateDrivingTrajectoryProgress(at: midpoint)
            #expect(!model.directions.hasRouteProgress)
            #expect(model.directions.completedRoutePoints.isEmpty)
            #expect(model.directions.remainingRoutePoints.isEmpty)
            model.stop()
        }
    }

    @Test func phoneNavigationOrientationAndBannerColorMatchCarPlay() throws {
        let mapModel = MapModel()
        let coord = CLLocationCoordinate2D(latitude: 45.50, longitude: -73.57)
        #expect(mapModel.direction == 0)
        mapModel.locate(coord, direction: 135)
        #expect(abs(mapModel.direction - 135) < 0.001)
        mapModel.locate(coord, direction: -30)
        #expect(abs(mapModel.direction - 330) < 0.001)
        mapModel.locate(coord, direction: 450)
        #expect(abs(mapModel.direction - 90) < 0.001)
        mapModel.locate(coord)
        #expect(abs(mapModel.direction - 90) < 0.001)
        mapModel.focus(on: Place(id: "focus", name: "Place", address: "", latitude: 45.51, longitude: -73.58))
        #expect(mapModel.direction == 0)

        #expect(abs(NavigationModel.angularDifference(359, 1) - 2) < 0.001)
        #expect(abs(NavigationModel.angularDifference(1, 359) - 2) < 0.001)
        #expect(abs(NavigationModel.angularDifference(725, 5) - 0) < 0.001)

        let directions = DirectionsModel()
        let route = MapRoute(
            points: [
                MapRoute.Point(latitude: 45.50, longitude: -73.57),
                MapRoute.Point(latitude: 45.51, longitude: -73.56),
            ],
            steps: [],
            seconds: 120,
            kilometers: 1.5
        )
        directions.syncNavigationRoute(route, completed: route.points, remaining: [], hasProgress: true)
        let firstRouteID = try #require(directions.route?.id)
        directions.syncNavigationRoute(route, completed: [], remaining: route.points, hasProgress: true)
        #expect(directions.route?.id == firstRouteID)

        #expect(MapCoordinator.completedRouteLineOpacity == 0.5)

        let bannerUI = UIColor(HartaColors.navigationBannerBackground)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let resolvedBanner = bannerUI.resolvedColor(with: traits)
            let resolvedCarPlay = HartaColors.carPlayGuidanceBackground.resolvedColor(with: traits)
            var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
            var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0, ca: CGFloat = 0
            #expect(resolvedBanner.getRed(&br, green: &bg, blue: &bb, alpha: &ba))
            #expect(resolvedCarPlay.getRed(&cr, green: &cg, blue: &cb, alpha: &ca))
            #expect(abs(br - cr) < 0.005)
            #expect(abs(bg - cg) < 0.005)
            #expect(abs(bb - cb) < 0.005)
            #expect(abs(ba - ca) < 0.005)
        }
    }

    @Test func autoEndsWhenDestinationWithin200Metres() {
        #expect(NavigationModel.arrivalDistanceThresholdMeters == 200)

        let destination = CLLocationCoordinate2D(latitude: 45.5000, longitude: -73.5700)
        let within150m = CLLocationCoordinate2D(latitude: 45.5013, longitude: -73.5700)
        let outside300m = CLLocationCoordinate2D(latitude: 45.5027, longitude: -73.5700)

        #expect(NavigationModel.isWithinArrivalDistance(coordinate: within150m, destination: destination))
        #expect(!NavigationModel.isWithinArrivalDistance(coordinate: outside300m, destination: destination))
        #expect(NavigationModel.isWithinArrivalDistance(coordinate: outside300m, destination: destination, remainingDistanceMeters: 200))
        #expect(NavigationModel.isWithinArrivalDistance(coordinate: outside300m, destination: destination, remainingDistanceMeters: 199.9))
        #expect(!NavigationModel.isWithinArrivalDistance(coordinate: outside300m, destination: destination, remainingDistanceMeters: 250))
        #expect(NavigationModel.isWithinArrivalDistance(coordinate: within150m, destination: destination, remainingDistanceMeters: .nan))
        #expect(!NavigationModel.isWithinArrivalDistance(coordinate: outside300m, destination: destination, remainingDistanceMeters: -1))

        let place = Place(id: "arrive-200m", name: "Cafe", address: "", latitude: destination.latitude, longitude: destination.longitude)
        let model = NavigationModel(destination: place, mode: .driving)
        var firedArrival = false
        model.onArrival = { firedArrival = true }

        #expect(!model.evaluateArrivalIfNeeded(coordinate: outside300m, remainingDistanceMeters: 350))
        #expect(!model.arrived)
        #expect(!firedArrival)

        #expect(model.evaluateArrivalIfNeeded(coordinate: within150m))
        #expect(model.arrived)
        #expect(!model.isPreparing)
        #expect(firedArrival)
        model.stop()
    }

    @Test func voiceDefaultsMutedAndRemembersBothChoices() throws {
        let suite = "NavigationVoiceTests.\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let place = Place(id: "voice-test", name: "Destination", address: "", latitude: 43.65, longitude: -79.38)
        let first = NavigationModel(destination: place, mode: .walking, preferences: preferences)
        #expect(first.isMuted)
        first.toggleMute()
        first.stop()
        let next = NavigationModel(destination: place, mode: .driving, preferences: preferences)
        #expect(!next.isMuted)
        next.toggleMute()
        next.stop()
        let restoredPreferences = try #require(UserDefaults(suiteName: suite))
        let last = NavigationModel(destination: place, mode: .cycling, preferences: restoredPreferences)
        #expect(last.isMuted)
    }

    @Test func rejectsStaleAndInaccurateLocations() {
        let now = Date()
        func location(accuracy: Double, age: Double) -> CLLocation {
            CLLocation(coordinate: CLLocationCoordinate2D(latitude: 43, longitude: -79), altitude: 0,
                       horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-age))
        }
        #expect(NavigationLocationProvider.isUsable(location(accuracy: 5, age: 1), now: now))
        #expect(!NavigationLocationProvider.isUsable(location(accuracy: 5, age: 30), now: now))
        #expect(!NavigationLocationProvider.isUsable(location(accuracy: 100, age: 1), now: now))
        #expect(!NavigationLocationProvider.isUsable(location(accuracy: -1, age: 1), now: now))
    }

    @Test func ignoresTransientLocationUnknownError() {
        let manager = TestLocationManager()
        let provider = NavigationLocationProvider(mode: .walking, manager: manager)
        var errors: [String] = []
        provider.onError = { errors.append($0) }
        provider.startUpdating()
        provider.locationManager(manager, didFailWithError: CLError(.locationUnknown))
        #expect(errors.isEmpty)
        provider.locationManager(manager, didFailWithError: CLError(.denied))
        #expect(errors.count == 1)
        provider.stopUpdating()
    }

    @Test func navigationLocationAcceptsIndoorWifiAndCoarseInitialFix() {
        let now = Date()
        let coord65 = CLLocationCoordinate2D(latitude: 45.51, longitude: -73.56)
        let coord120 = CLLocationCoordinate2D(latitude: 45.52, longitude: -73.57)
        let indoorWifi = CLLocation(coordinate: coord65, altitude: 0, horizontalAccuracy: 65, verticalAccuracy: -1, timestamp: now)
        let coarseInitial = CLLocation(coordinate: coord120, altitude: 0, horizontalAccuracy: 120, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-30))
        let stale = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 45.53, longitude: -73.58), altitude: 0, horizontalAccuracy: 5, verticalAccuracy: -1, timestamp: now.addingTimeInterval(-30))

        #expect(NavigationLocationProvider.isUsable(indoorWifi, now: now))
        #expect(!NavigationLocationProvider.isUsable(coarseInitial, now: now))
        #expect(NavigationLocationProvider.isUsableForInitialFix(coarseInitial, now: now))

        let manager1 = TestLocationManager()
        let provider1 = NavigationLocationProvider(mode: .driving, manager: manager1)
        #expect(manager1.distanceFilter == kCLDistanceFilterNone)
        var received1: [UserLocation] = []
        provider1.onLocation = { received1.append($0) }
        provider1.startUpdating()
        provider1.locationManager(manager1, didUpdateLocations: [coarseInitial, indoorWifi, stale])
        #expect(received1.count == 1)
        #expect(received1.first?.coordinates.lat == coord65.latitude)
        provider1.stopUpdating()

        let manager2 = TestLocationManager()
        let provider2 = NavigationLocationProvider(mode: .driving, manager: manager2)
        var received2: [UserLocation] = []
        provider2.onLocation = { received2.append($0) }
        provider2.startUpdating()
        provider2.locationManager(manager2, didUpdateLocations: [coarseInitial])
        #expect(received2.count == 1)
        #expect(received2.first?.coordinates.lat == coord120.latitude)
        // Once a fix is established, coarse fixes (> 75m) are rejected.
        provider2.locationManager(manager2, didUpdateLocations: [coarseInitial])
        #expect(received2.count == 1)
        provider2.stopUpdating()
    }

    @Test func navigationFixtureHasVisualAndSpokenGuidance() throws {
        let route = try fixture()
        #expect(route.steps.contains { !$0.spokenInstructions.isEmpty })
        #expect(route.steps.contains { !$0.visualInstructions.isEmpty })
        #expect(route.geometry.count > 10)
    }

    @Test(.timeLimit(.minutes(1))) func navigationAdvancesAndStopsWithoutLateRevival() async throws {
        let route = try fixture()
        let start = try #require(route.geometry.first)
        let location = SimulatedLocationProvider(location: fix(start))
        let core = try FerrostarCore(
            wellKnownRouteProvider: .valhalla(endpointUrl: "https://example.invalid/route", profile: "pedestrian", optionsJson: nil),
            locationProvider: location, navigationControllerConfig: NavigationModel.configuration(mode: .walking),
            networkSession: NavigationTestNetwork(), spokenInstructionObserver: .initAVSpeechSynthesizer(isMuted: true))
        try core.startNavigation(route: route, userLocation: fix(start))
        await drainMainQueue()
        #expect(core.state?.isNavigating == true)
        let initialDistance = try #require(core.state?.currentProgress?.distanceRemaining)
        for coordinate in route.geometry.prefix(25) {
            core.locationManager(location, didUpdateLocations: [fix(coordinate)])
            await drainMainQueue()
        }
        let remaining = try #require(core.state?.currentProgress?.distanceRemaining)
        #expect(remaining < initialDistance)
        // Queue one more state change, then stop before it reaches the main queue.
        core.locationManager(location, didUpdateLocations: [fix(start)])
        core.stopNavigation()
        await drainMainQueue()
        #expect(core.state == nil)
        #expect(core.route == nil)
    }

    @Test(.timeLimit(.minutes(1))) func detectsDeviationAndArrival() async throws {
        let route = try fixture()
        let start = try #require(route.geometry.first)
        let location = SimulatedLocationProvider(location: fix(start))
        let core = try FerrostarCore(
            wellKnownRouteProvider: .valhalla(endpointUrl: "https://example.invalid/route", profile: "pedestrian", optionsJson: nil),
            locationProvider: location, navigationControllerConfig: NavigationModel.configuration(mode: .walking),
            networkSession: NavigationTestNetwork(), spokenInstructionObserver: .initAVSpeechSynthesizer(isMuted: true))
        try core.startNavigation(route: route, userLocation: fix(start))
        await drainMainQueue()
        for _ in 0..<3 {
            core.locationManager(location, didUpdateLocations: [fix(.init(lat: start.lat, lng: start.lng + 0.02))])
            await drainMainQueue()
        }
        guard case .deviation = core.state?.currentDeviation else {
            Issue.record("Expected a route deviation away from the route")
            core.stopNavigation()
            return
        }
        // Restart on the route and replay its geometry to arrival.
        core.stopNavigation()
        try core.startNavigation(route: route, userLocation: fix(start))
        await drainMainQueue()
        for coordinate in route.geometry {
            core.locationManager(location, didUpdateLocations: [fix(coordinate)])
            await drainMainQueue()
        }
        if let end = route.geometry.last {
            for _ in 0..<3 {
                core.locationManager(location, didUpdateLocations: [fix(end)])
                await drainMainQueue()
            }
        }
        guard case .complete = core.state?.tripState else {
            Issue.record("Expected arrival after following the route geometry")
            core.stopNavigation()
            return
        }
        core.stopNavigation()
    }

    private func fixture() throws -> Route {
        let url = try #require(Bundle(for: TestResources.self).url(forResource: "navigation-route", withExtension: "json"))
        let adapter = try RouteAdapter.fromWellKnownRouteProvider(wellKnownRouteProvider:
            .valhalla(endpointUrl: "https://example.invalid/route", profile: "pedestrian", optionsJson: nil))
        return try #require(adapter.parseResponse(response: Data(contentsOf: url)).first)
    }
    private func fix(_ coordinate: GeographicCoordinate) -> UserLocation {
        UserLocation(coordinates: coordinate, horizontalAccuracy: 5, courseOverGround: nil, timestamp: Date(), speed: nil)
    }
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
    }
}
