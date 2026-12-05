import CoreLocation

final class TestLocationManager: CLLocationManager {
    var starts = 0
    var stops = 0
    var status: CLAuthorizationStatus = .authorizedWhenInUse
    override var authorizationStatus: CLAuthorizationStatus { status }
    override var accuracyAuthorization: CLAccuracyAuthorization { .fullAccuracy }
    override func startUpdatingLocation() { starts += 1 }
    override func stopUpdatingLocation() { stops += 1 }
}
