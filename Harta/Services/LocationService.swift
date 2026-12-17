import CoreLocation
import Observation

@MainActor @Observable
final class LocationService: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager: CLLocationManager
    private let locationTimeout: Duration
    private(set) var isLocating = false
    private(set) var fix: LocationFix?
    private(set) var error: LocationError?
    var errorMessage: String? {
        didSet {
            if errorMessage == nil { error = nil }
        }
    }
    private var tracksContinuously = false
    private var running = false
    private var isUpdatingLocation = false
    private var lastTimestamp: Date?
    private var timeout: Task<Void, Never>?
    private var reportsTimeout = false

    init(manager: CLLocationManager = CLLocationManager(), locationTimeout: Duration = .seconds(15)) {
        self.manager = manager
        self.locationTimeout = locationTimeout
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
    }

    func startTracking(requestPermission: Bool = false) {
        tracksContinuously = true
        // Scene activation can follow the first fix without tracking ever stopping.
        guard !running else { return }
        if requestPermission || manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            locate(reportTimeout: false)
        }
    }

    func locate() { locate(reportTimeout: true) }

    private func locate(reportTimeout: Bool) {
        if isLocating {
            // A tap during startup should turn the existing request into an explicit one.
            if reportTimeout { reportsTimeout = true }
            return
        }
        reportsTimeout = reportTimeout
        isLocating = true
        running = true
        error = nil
        errorMessage = nil
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: requestLocation()
        case .denied, .restricted: deny(reportError: reportTimeout)
        @unknown default: deny(reportError: reportTimeout)
        }
    }

    func stop() {
        running = false
        isUpdatingLocation = false
        manager.stopUpdatingLocation()
        timeout?.cancel()
        timeout = nil
        isLocating = false
        reportsTimeout = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard running else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: requestLocation()
        case .denied, .restricted: deny(reportError: reportsTimeout)
        default: break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard running,
              let location = locations.filter({ Self.isUsable($0) }).max(by: { $0.timestamp < $1.timestamp }) else { return }
        if let lastTimestamp {
            let isFreshEnough = isLocating ? location.timestamp >= lastTimestamp : location.timestamp > lastTimestamp
            guard isFreshEnough else { return }
        }
        lastTimestamp = location.timestamp
        let course = Self.resolvedCourse(for: location, previousFix: fix)
        fix = LocationFix(
            timestamp: location.timestamp,
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            course: course
        )
        error = nil
        errorMessage = nil
        isLocating = false
        reportsTimeout = false
        timeout?.cancel()
        timeout = nil
        if tracksContinuously {
            manager.distanceFilter = 5
        } else {
            stop()
        }
    }

    static func isUsable(_ location: CLLocation, now: Date = .now) -> Bool {
        CLLocationCoordinate2DIsValid(location.coordinate)
            && location.horizontalAccuracy >= 0
            && location.timestamp.timeIntervalSince(now) <= 5
            && now.timeIntervalSince(location.timestamp) <= 15
    }

    nonisolated static func resolvedCourse(for location: CLLocation, previousFix: LocationFix?) -> CLLocationDirection? {
        if location.course >= 0, location.course.isFinite,
           location.courseAccuracy < 0 || location.courseAccuracy <= 45 {
            return MapModel.normalizedDirection(location.course)
        }
        if let previousFix {
            let previous = CLLocation(latitude: previousFix.latitude, longitude: previousFix.longitude)
            if location.distance(from: previous) >= 5,
               let bearing = NavigationModel.bearing(from: previousFix.coordinate, to: location.coordinate) {
                return MapModel.normalizedDirection(bearing)
            }
            return previousFix.course
        }
        return nil
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard running else { return }
        // A temporary loss of GPS should not end foreground tracking.
        if (error as? CLError)?.code == .locationUnknown { return }
        stop()
        setError(.failed)
    }

    private func requestLocation() {
        manager.distanceFilter = kCLDistanceFilterNone
        if let cached = manager.location,
           Self.isUsable(cached),
           lastTimestamp.map({ cached.timestamp >= $0 }) ?? true {
            if !isUpdatingLocation {
                isUpdatingLocation = true
                manager.startUpdatingLocation()
            }
            locationManager(manager, didUpdateLocations: [cached])
            return
        }
        if isUpdatingLocation {
            manager.stopUpdatingLocation()
        }
        // Continuous updates also allow a poor initial fix to improve immediately.
        isUpdatingLocation = true
        manager.startUpdatingLocation()
        timeout?.cancel()
        let locationTimeout = locationTimeout
        timeout = Task { [weak self] in
            do { try await Task.sleep(for: locationTimeout) } catch { return }
            guard let self, self.isLocating else { return }
            let shouldReport = self.reportsTimeout
            if self.tracksContinuously { self.isLocating = false; self.reportsTimeout = false } else { self.stop() }
            // Startup/background tracking is best-effort; only interrupt a user who asked to locate.
            if shouldReport { self.setError(.timedOut) }
        }
    }

    private func deny(reportError: Bool) {
        stop()
        if reportError { setError(.denied) }
    }

    private func setError(_ newError: LocationError) {
        error = newError
        errorMessage = newError.message
    }
}
