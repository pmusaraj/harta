import CoreLocation
import Testing
@testable import Harta

@MainActor
struct LocationServiceTests {
    private func location(_ latitude: Double, at date: Date = Date()) -> CLLocation {
        CLLocation(coordinate: .init(latitude: latitude, longitude: -73), altitude: 0,
                   horizontalAccuracy: 10, verticalAccuracy: 10, timestamp: date)
    }

    @Test func trackingContinuesAfterFirstFixAndStopsInBackground() {
        let manager = TestLocationManager()
        let service = LocationService(manager: manager)
        service.startTracking()
        let first = location(45, at: Date().addingTimeInterval(-2))
        service.locationManager(manager, didUpdateLocations: [first])
        #expect(!service.isLocating)
        #expect(manager.stops == 0)
        let second = location(46)
        service.locationManager(manager, didUpdateLocations: [second])
        #expect(service.fix?.latitude == 46)
        #expect(service.fix?.timestamp == second.timestamp)
        service.locationManager(manager, didUpdateLocations: [first])
        #expect(service.fix?.latitude == 46)
        service.stop()
        service.locationManager(manager, didUpdateLocations: [location(47)])
        #expect(service.fix?.latitude == 46)
        service.startTracking()
        #expect(manager.starts == 2)
        service.stop()
    }

    @Test func temporaryFailureKeepsTrackingButOneShotStopsAfterFix() {
        let manager = TestLocationManager()
        let service = LocationService(manager: manager)
        service.startTracking()
        service.locationManager(manager, didFailWithError: CLError(.locationUnknown))
        #expect(manager.stops == 0)
        service.locationManager(manager, didUpdateLocations: [location(45)])
        #expect(service.fix != nil)
        service.stop()
        let oneShot = LocationService(manager: manager)
        oneShot.locate()
        oneShot.locationManager(manager, didUpdateLocations: [location(46)])
        #expect(!oneShot.isLocating)
        #expect(manager.stops == 2)
    }

    @Test func becomingActiveAfterFirstFixDoesNotRestartLocationWait() {
        let manager = TestLocationManager()
        let service = LocationService(manager: manager)
        service.startTracking(requestPermission: true)
        service.locationManager(manager, didUpdateLocations: [location(45)])

        // Becoming active after startup or a system prompt must keep the existing session.
        service.startTracking()

        #expect(manager.starts == 1)
        #expect(!service.isLocating)
        #expect(service.errorMessage == nil)
        service.stop()
    }

    @Test func passiveTrackingTimeoutDoesNotShowAlert() async throws {
        let manager = TestLocationManager()
        let service = LocationService(manager: manager, locationTimeout: .milliseconds(20))
        service.startTracking(requestPermission: true)
        try await Task.sleep(for: .milliseconds(80))
        #expect(service.errorMessage == nil)
        #expect(!service.isLocating)
        service.locationManager(manager, didUpdateLocations: [location(45)])
        #expect(service.fix != nil)
        service.stop()
    }

    @Test func manualLocateDuringPassiveTrackingReportsTimeout() async throws {
        let manager = TestLocationManager()
        let service = LocationService(manager: manager, locationTimeout: .milliseconds(20))
        service.startTracking(requestPermission: true)
        service.locate()
        try await Task.sleep(for: .milliseconds(80))
        #expect(service.error == .timedOut)
        #expect(service.errorMessage == "Finding your location took too long. Please try again.")
        #expect(!service.isLocating)
        service.locationManager(manager, didUpdateLocations: [location(45)])
        #expect(service.error == nil)
        #expect(service.errorMessage == nil)
        service.stop()
    }

    @Test func rejectsStaleFutureAndInvalidFixes() {
        let now = Date()
        #expect(LocationService.isUsable(location(45, at: now), now: now))
        #expect(!LocationService.isUsable(location(45, at: now.addingTimeInterval(-20)), now: now))
        #expect(!LocationService.isUsable(location(45, at: now.addingTimeInterval(10)), now: now))
        #expect(!LocationService.isUsable(location(100, at: now), now: now))
    }

    @Test func passiveDeniedLocationStaysQuietWhileExplicitLocateReportsError() {
        let manager = TestLocationManager()
        manager.status = .denied
        let service = LocationService(manager: manager)

        service.startTracking(requestPermission: true)
        #expect(service.error == nil)
        #expect(service.errorMessage == nil)
        #expect(!service.isLocating)

        service.locate()
        #expect(service.error == .denied)
        #expect(service.errorMessage != nil)
        #expect(!service.isLocating)
    }

    @Test func explicitLocateRestartsStationaryTrackingAndResetsDistanceFilter() {
        let manager = TestLocationManager()
        let service = LocationService(manager: manager)

        service.startTracking(requestPermission: true)
        #expect(manager.distanceFilter == kCLDistanceFilterNone)
        #expect(manager.starts == 1)
        #expect(manager.stops == 0)

        let ts = Date()
        service.locationManager(manager, didUpdateLocations: [location(45, at: ts)])
        #expect(manager.distanceFilter == 5)
        #expect(!service.isLocating)

        service.locate()
        #expect(manager.stops == 1)
        #expect(manager.starts == 2)
        #expect(manager.distanceFilter == kCLDistanceFilterNone)
        #expect(service.isLocating)

        service.locationManager(manager, didUpdateLocations: [location(45, at: ts)])
        #expect(manager.distanceFilter == 5)
        #expect(!service.isLocating)
        service.stop()
    }

    @Test func resolvesCourseFromGPSOrMovementAndPreservesWhenStationary() {
        func makeLocation(
            latitude: Double,
            longitude: Double,
            course: CLLocationDirection,
            courseAccuracy: CLLocationDirectionAccuracy = 10
        ) -> CLLocation {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude),
                altitude: 0,
                horizontalAccuracy: 10,
                verticalAccuracy: 10,
                course: course,
                courseAccuracy: courseAccuracy,
                speed: 8,
                speedAccuracy: 1,
                timestamp: Date()
            )
        }

        let initialNoCourse = makeLocation(latitude: 45.5000, longitude: -73.5700, course: -1, courseAccuracy: -1)
        #expect(LocationService.resolvedCourse(for: initialNoCourse, previousFix: nil) == nil)

        let northCourse = makeLocation(latitude: 45.5000, longitude: -73.5700, course: 360, courseAccuracy: 15)
        #expect(LocationService.resolvedCourse(for: northCourse, previousFix: nil) == 0)

        let prevFix = LocationFix(latitude: 45.5000, longitude: -73.5700, course: 90)
        let movedNorthNoCourse = makeLocation(latitude: 45.5010, longitude: -73.5700, course: -1, courseAccuracy: -1)
        let bearingNorth = LocationService.resolvedCourse(for: movedNorthNoCourse, previousFix: prevFix)
        #expect(bearingNorth != nil)
        #expect(abs((bearingNorth ?? 999) - 0) < 1 || abs((bearingNorth ?? 0) - 360) < 1)

        let poorAccuracyCourse = makeLocation(latitude: 45.5010, longitude: -73.5700, course: 220, courseAccuracy: 80)
        let bearingWithPoorAccuracy = LocationService.resolvedCourse(for: poorAccuracyCourse, previousFix: prevFix)
        #expect(bearingWithPoorAccuracy != nil)
        #expect(abs((bearingWithPoorAccuracy ?? 999) - 0) < 1 || abs((bearingWithPoorAccuracy ?? 0) - 360) < 1)

        let stationaryNoCourse = makeLocation(latitude: 45.50001, longitude: -73.5700, course: -1, courseAccuracy: -1)
        #expect(LocationService.resolvedCourse(for: stationaryNoCourse, previousFix: prevFix) == 90)

        let manager = TestLocationManager()
        let service = LocationService(manager: manager)
        service.startTracking()
        let headingFix = makeLocation(latitude: 45.5000, longitude: -73.5700, course: 135, courseAccuracy: 10)
        service.locationManager(manager, didUpdateLocations: [headingFix])
        #expect(service.fix?.course == 135)
        service.stop()
    }
}
