import CoreLocation
import Foundation

/// Multi-signal arrival detector fusing route progress, dual targets, speed, GPS accuracy, and dwell time.
struct ArrivalDetector: Sendable {
    struct Configuration: Equatable, Sendable {
        let tightRadiusMeters: Double
        let maxTightArrivalSpeedMetersPerSecond: Double
        let streetParkRadiusMeters: Double
        let closestApproachRadiusMeters: Double
        let passByStopRadiusMeters: Double
        let parkingLotRadiusMeters: Double
        let finalApproachDistanceMeters: Double
        let slowSpeedMetersPerSecond: Double
        let maxParkingZoneSpeedMetersPerSecond: Double
        let maxHorizontalAccuracyMeters: Double
        let streetParkDwellSeconds: TimeInterval
        let passByDwellSeconds: TimeInterval
        let parkingLotDwellSeconds: TimeInterval

        static func forMode(_ mode: TravelMode) -> Configuration {
            switch mode {
            case .driving:
                Configuration(
                    tightRadiusMeters: 25,
                    maxTightArrivalSpeedMetersPerSecond: 12.0,
                    streetParkRadiusMeters: 50,
                    closestApproachRadiusMeters: 35,
                    passByStopRadiusMeters: 60,
                    parkingLotRadiusMeters: 110,
                    finalApproachDistanceMeters: 120,
                    slowSpeedMetersPerSecond: 2.0,
                    maxParkingZoneSpeedMetersPerSecond: 8.0,
                    maxHorizontalAccuracyMeters: 50,
                    streetParkDwellSeconds: 5,
                    passByDwellSeconds: 3,
                    parkingLotDwellSeconds: 7
                )
            case .cycling:
                Configuration(
                    tightRadiusMeters: 20,
                    maxTightArrivalSpeedMetersPerSecond: 8.0,
                    streetParkRadiusMeters: 35,
                    closestApproachRadiusMeters: 25,
                    passByStopRadiusMeters: 45,
                    parkingLotRadiusMeters: 60,
                    finalApproachDistanceMeters: 80,
                    slowSpeedMetersPerSecond: 1.5,
                    maxParkingZoneSpeedMetersPerSecond: 5.0,
                    maxHorizontalAccuracyMeters: 30,
                    streetParkDwellSeconds: 4,
                    passByDwellSeconds: 3,
                    parkingLotDwellSeconds: 6
                )
            case .walking:
                Configuration(
                    tightRadiusMeters: 15,
                    maxTightArrivalSpeedMetersPerSecond: 4.5,
                    streetParkRadiusMeters: 25,
                    closestApproachRadiusMeters: 20,
                    passByStopRadiusMeters: 35,
                    parkingLotRadiusMeters: 40,
                    finalApproachDistanceMeters: 50,
                    slowSpeedMetersPerSecond: 0.8,
                    maxParkingZoneSpeedMetersPerSecond: 3.0,
                    maxHorizontalAccuracyMeters: 30,
                    streetParkDwellSeconds: 4,
                    passByDwellSeconds: 2.5,
                    parkingLotDwellSeconds: 6
                )
            }
        }
    }

    struct Sample: Sendable {
        let coordinate: CLLocationCoordinate2D
        let timestamp: Date
        let horizontalAccuracyMeters: Double
        let reportedSpeedMetersPerSecond: Double?
        let remainingRouteDistanceMeters: Double?
        let remainingStepCount: Int?
        let routeEndCoordinate: CLLocationCoordinate2D?
        let isCompletelyOffRoute: Bool
        let engineCompleted: Bool

        init(
            coordinate: CLLocationCoordinate2D,
            timestamp: Date = .now,
            horizontalAccuracyMeters: Double = 5,
            reportedSpeedMetersPerSecond: Double? = nil,
            remainingRouteDistanceMeters: Double? = nil,
            remainingStepCount: Int? = nil,
            routeEndCoordinate: CLLocationCoordinate2D? = nil,
            isCompletelyOffRoute: Bool = false,
            engineCompleted: Bool = false
        ) {
            self.coordinate = coordinate
            self.timestamp = timestamp
            self.horizontalAccuracyMeters = horizontalAccuracyMeters
            self.reportedSpeedMetersPerSecond = reportedSpeedMetersPerSecond
            self.remainingRouteDistanceMeters = remainingRouteDistanceMeters
            self.remainingStepCount = remainingStepCount
            self.routeEndCoordinate = routeEndCoordinate
            self.isCompletelyOffRoute = isCompletelyOffRoute
            self.engineCompleted = engineCompleted
        }
    }

    enum Reason: Equatable, Sendable {
        case engineComplete
        case tightProximity
        case streetParkDwell
        case passByDwell
        case parkingLotDwell
    }

    struct Evaluation: Equatable, Sendable {
        let arrived: Bool
        let reason: Reason?
        let suppressRerouting: Bool
    }

    let destination: CLLocationCoordinate2D
    let configuration: Configuration

    private var previousCoordinate: CLLocationCoordinate2D?
    private var previousTimestamp: Date?
    private var previousInStreetParkZone = false
    private var previousInParkingLotZone = false
    private var previousWasSlow = false
    private var streetParkDwellStart: Date?
    private var parkingLotDwellStart: Date?
    private var minFinalApproachDistanceMeters: Double?
    private var offRouteEntryPinDistanceMeters: Double?
    private var lastSuppressRerouting = false

    init(destination: CLLocationCoordinate2D, mode: TravelMode) {
        self.init(destination: destination, configuration: .forMode(mode))
    }

    init(destination: CLLocationCoordinate2D, configuration: Configuration) {
        self.destination = destination
        self.configuration = configuration
    }

    mutating func reset() {
        previousCoordinate = nil
        previousTimestamp = nil
        previousInStreetParkZone = false
        previousInParkingLotZone = false
        previousWasSlow = false
        streetParkDwellStart = nil
        parkingLotDwellStart = nil
        minFinalApproachDistanceMeters = nil
        offRouteEntryPinDistanceMeters = nil
        lastSuppressRerouting = false
    }

    mutating func evaluate(_ sample: Sample) -> Evaluation {
        if sample.engineCompleted {
            lastSuppressRerouting = true
            return Evaluation(arrived: true, reason: .engineComplete, suppressRerouting: true)
        }

        guard CLLocationCoordinate2DIsValid(sample.coordinate),
              CLLocationCoordinate2DIsValid(destination) else {
            return Evaluation(arrived: false, reason: nil, suppressRerouting: lastSuppressRerouting)
        }

        if let prev = previousTimestamp, sample.timestamp < prev {
            return Evaluation(arrived: false, reason: nil, suppressRerouting: lastSuppressRerouting)
        }

        guard sample.horizontalAccuracyMeters.isFinite,
              sample.horizontalAccuracyMeters >= 0,
              sample.horizontalAccuracyMeters <= configuration.maxHorizontalAccuracyMeters else {
            streetParkDwellStart = nil
            parkingLotDwellStart = nil
            previousWasSlow = false
            return Evaluation(arrived: false, reason: nil, suppressRerouting: lastSuppressRerouting)
        }

        let currentLocation = CLLocation(latitude: sample.coordinate.latitude, longitude: sample.coordinate.longitude)
        let pinLocation = CLLocation(latitude: destination.latitude, longitude: destination.longitude)
        let pinDistance = currentLocation.distance(from: pinLocation)

        let routeEndDistance: Double
        if let end = sample.routeEndCoordinate, CLLocationCoordinate2DIsValid(end) {
            routeEndDistance = currentLocation.distance(from: CLLocation(latitude: end.latitude, longitude: end.longitude))
        } else {
            routeEndDistance = pinDistance
        }
        let effectiveDistance = min(pinDistance, routeEndDistance)

        let effectiveSpeed: Double?
        if let reported = sample.reportedSpeedMetersPerSecond, reported.isFinite, reported >= 0 {
            effectiveSpeed = reported
        } else if let prevCoord = previousCoordinate, let prevTime = previousTimestamp {
            let dt = sample.timestamp.timeIntervalSince(prevTime)
            if dt > 0.25 && dt <= 30 {
                let prevLocation = CLLocation(latitude: prevCoord.latitude, longitude: prevCoord.longitude)
                effectiveSpeed = currentLocation.distance(from: prevLocation) / dt
            } else {
                effectiveSpeed = nil
            }
        } else {
            effectiveSpeed = nil
        }

        let stepsClose = sample.remainingStepCount.map { $0 <= 2 } ?? false
        let routeDistanceClose = sample.remainingRouteDistanceMeters.map {
            $0.isFinite && $0 >= 0 && $0 <= configuration.finalApproachDistanceMeters
        } ?? false
        let onFinalApproach = stepsClose || routeDistanceClose
        if onFinalApproach {
            minFinalApproachDistanceMeters = min(minFinalApproachDistanceMeters ?? .infinity, effectiveDistance)
        }

        if sample.isCompletelyOffRoute {
            if offRouteEntryPinDistanceMeters == nil {
                offRouteEntryPinDistanceMeters = pinDistance
            }
        } else {
            offRouteEntryPinDistanceMeters = nil
        }
        let movedCloserWhileOffRoute = offRouteEntryPinDistanceMeters.map { pinDistance <= $0 - 10 } ?? false

        let speedAllowsParking = effectiveSpeed.map { $0 <= configuration.maxParkingZoneSpeedMetersPerSecond } ?? true
        let inParkingZone = pinDistance <= configuration.parkingLotRadiusMeters
            && speedAllowsParking
            && (onFinalApproach || pinDistance <= configuration.streetParkRadiusMeters || (sample.isCompletelyOffRoute && movedCloserWhileOffRoute))
        lastSuppressRerouting = inParkingZone

        let isSlow = effectiveSpeed.map { $0 <= configuration.slowSpeedMetersPerSecond } ?? false
        let hadCloseApproach = minFinalApproachDistanceMeters.map { $0 <= configuration.closestApproachRadiusMeters } ?? false
        let inStreetParkZone = onFinalApproach
            && (effectiveDistance <= configuration.streetParkRadiusMeters || (hadCloseApproach && effectiveDistance <= configuration.passByStopRadiusMeters))
        let inParkingLotZone = sample.isCompletelyOffRoute
            && pinDistance <= configuration.parkingLotRadiusMeters
            && (onFinalApproach || movedCloserWhileOffRoute)

        let speedAllowsTight = effectiveSpeed.map { $0 <= configuration.maxTightArrivalSpeedMetersPerSecond } ?? true
        if onFinalApproach && effectiveDistance <= configuration.tightRadiusMeters && speedAllowsTight {
            updateHistory(
                coordinate: sample.coordinate,
                timestamp: sample.timestamp,
                inStreetParkZone: inStreetParkZone,
                inParkingLotZone: inParkingLotZone,
                isSlow: isSlow
            )
            lastSuppressRerouting = true
            return Evaluation(arrived: true, reason: .tightProximity, suppressRerouting: true)
        }

        if inStreetParkZone && isSlow {
            if streetParkDwellStart == nil {
                if previousInStreetParkZone && !previousWasSlow && sample.reportedSpeedMetersPerSecond == nil,
                   let previousTimestamp {
                    streetParkDwellStart = previousTimestamp
                } else {
                    streetParkDwellStart = sample.timestamp
                }
            }
            let elapsed = sample.timestamp.timeIntervalSince(streetParkDwellStart ?? sample.timestamp)
            let requiredDwell = hadCloseApproach ? configuration.passByDwellSeconds : configuration.streetParkDwellSeconds
            if elapsed >= requiredDwell {
                updateHistory(
                    coordinate: sample.coordinate,
                    timestamp: sample.timestamp,
                    inStreetParkZone: inStreetParkZone,
                    inParkingLotZone: inParkingLotZone,
                    isSlow: isSlow
                )
                lastSuppressRerouting = true
                return Evaluation(arrived: true, reason: hadCloseApproach ? .passByDwell : .streetParkDwell, suppressRerouting: true)
            }
        } else {
            streetParkDwellStart = nil
        }

        if inParkingLotZone && isSlow {
            if parkingLotDwellStart == nil {
                if previousInParkingLotZone && !previousWasSlow && sample.reportedSpeedMetersPerSecond == nil,
                   let previousTimestamp {
                    parkingLotDwellStart = previousTimestamp
                } else {
                    parkingLotDwellStart = sample.timestamp
                }
            }
            let elapsed = sample.timestamp.timeIntervalSince(parkingLotDwellStart ?? sample.timestamp)
            if elapsed >= configuration.parkingLotDwellSeconds {
                updateHistory(
                    coordinate: sample.coordinate,
                    timestamp: sample.timestamp,
                    inStreetParkZone: inStreetParkZone,
                    inParkingLotZone: inParkingLotZone,
                    isSlow: isSlow
                )
                lastSuppressRerouting = true
                return Evaluation(arrived: true, reason: .parkingLotDwell, suppressRerouting: true)
            }
        } else {
            parkingLotDwellStart = nil
        }

        updateHistory(
            coordinate: sample.coordinate,
            timestamp: sample.timestamp,
            inStreetParkZone: inStreetParkZone,
            inParkingLotZone: inParkingLotZone,
            isSlow: isSlow
        )
        return Evaluation(arrived: false, reason: nil, suppressRerouting: inParkingZone)
    }

    private mutating func updateHistory(
        coordinate: CLLocationCoordinate2D,
        timestamp: Date,
        inStreetParkZone: Bool,
        inParkingLotZone: Bool,
        isSlow: Bool
    ) {
        previousCoordinate = coordinate
        previousTimestamp = timestamp
        previousInStreetParkZone = inStreetParkZone
        previousInParkingLotZone = inParkingLotZone
        previousWasSlow = isSlow
    }
}
