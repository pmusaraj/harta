import CoreLocation
@preconcurrency import FerrostarCore
import FerrostarCoreFFI
import Observation
import os
import UIKit

private final class NavigationCoreDelegate: FerrostarCoreDelegate, @unchecked Sendable {
    private let suppressionLock = OSAllocatedUnfairLock(initialState: false)

    var suppressesRerouting: Bool {
        get { suppressionLock.withLock { $0 } }
        set { suppressionLock.withLock { $0 = newValue } }
    }

    func core(_ core: FerrostarCore, didStartWith route: FerrostarCoreFFI.Route) {}

    func core(
        _ core: FerrostarCore,
        correctiveActionForDeviation deviation: DeviationKind,
        remainingWaypoints waypoints: [Waypoint]
    ) -> CorrectiveAction {
        suppressesRerouting ? .doNothing : .getNewRoutes(waypoints: waypoints)
    }

    func core(_ core: FerrostarCore, loadedAlternateRoutes routes: [FerrostarCoreFFI.Route]) {
        guard !suppressesRerouting, let route = routes.first else { return }
        try? core.startNavigation(route: route)
    }
}

@MainActor @Observable
final class NavigationModel: Identifiable {
    let id = UUID()
    let destination: Place
    let mode: TravelMode
    let map = MapModel()
    let directions = DirectionsModel()
    private(set) var state: NavigationState?
    private(set) var coordinate: CLLocationCoordinate2D?
    private(set) var course: CLLocationDirection?
    private(set) var isPreparing = true
    private(set) var arrived = false
    private(set) var isMuted: Bool
    private(set) var isSuppressingReroutes = false
    @ObservationIgnored private let preferences: UserDefaults
    private(set) var errorMessage: String?
    private(set) var gpsMessage: String?
    var followsLocation = true
    @ObservationIgnored var onArrival: (@MainActor () -> Void)?
    @ObservationIgnored private var arrivalDetector: ArrivalDetector
    @ObservationIgnored private let coreDelegate = NavigationCoreDelegate()
    @ObservationIgnored private var core: FerrostarCore?
    @ObservationIgnored private var provider: NavigationLocationProvider?
    @ObservationIgnored private var stateTask: Task<Void, Never>?
    @ObservationIgnored private var routeUpdatesTask: Task<Void, Never>?
    @ObservationIgnored private var routeTask: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    private var requestingRoute = false
    @ObservationIgnored private var lastFixAt: Date?
    @ObservationIgnored private var previousIdleTimerDisabled = false
    @ObservationIgnored private var ownsIdleTimer = false
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var hasCenteredNavigationCamera = false
    @ObservationIgnored private var completedSegmentIndex = 0
    @ObservationIgnored private var completedSegmentFraction = 0.0

    init(destination: Place, mode: TravelMode, preferences: UserDefaults = .standard) {
        self.destination = destination
        self.mode = mode
        self.preferences = preferences
        self.arrivalDetector = ArrivalDetector(destination: destination.coordinate, mode: mode)
        isMuted = !preferences.bool(forKey: "navigationVoiceEnabled")
    }

    var instruction: String {
        if arrived { return "You’ve arrived" }
        if isPreparing { return requestingRoute ? "Preparing your route…" : "Finding your location…" }
        return state?.currentVisualInstruction?.primaryContent.text ?? state?.currentStep?.instruction ?? "Follow the route"
    }
    var maneuverSymbol: String {
        if arrived { return "flag.checkered" }
        switch state?.currentVisualInstruction?.primaryContent.maneuverModifier {
        case .left, .sharpLeft: return "arrow.turn.up.left"
        case .right, .sharpRight: return "arrow.turn.up.right"
        case .slightLeft: return "arrow.up.left"
        case .slightRight: return "arrow.up.right"
        case .uTurn: return "arrow.uturn.down"
        default: return "arrow.up"
        }
    }
    var turnDistance: String? { state?.currentProgress.map { Self.distance($0.distanceToNextManeuver) } }
    var secondaryInstruction: String? { state?.currentVisualInstruction?.secondaryContent?.text }
    var maneuverDistanceMeters: Double? {
        guard let meters = state?.currentProgress?.distanceToNextManeuver, meters.isFinite, meters >= 0 else { return nil }
        return meters
    }
    var remainingDistanceMeters: Double? {
        guard let meters = state?.currentProgress?.distanceRemaining, meters.isFinite, meters >= 0 else { return nil }
        return meters
    }
    var remainingDurationSeconds: Double? {
        guard let seconds = state?.currentProgress?.durationRemaining, seconds.isFinite, seconds >= 0 else { return nil }
        return seconds
    }
    var remaining: String? {
        guard let progress = state?.currentProgress,
              progress.durationRemaining.isFinite, progress.durationRemaining >= 0 else { return nil }
        let minutes = max(1, ceil(progress.durationRemaining / 60)).formatted(.number.precision(.fractionLength(0)))
        return "\(minutes) min · \(Self.distance(progress.distanceRemaining))"
    }
    var rerouting: Bool { state?.isCalculatingNewRoute == true }
    var offRoute: Bool {
        guard !arrived, !isSuppressingReroutes, let deviation = state?.currentDeviation else { return false }
        if case .deviation = deviation { return true }
        return false
    }
    private nonisolated static let supportedValhallaLanguages: [String: String] = {
        let tags = [
            "ar-SA", "bg-BG", "ca-ES", "cs-CZ", "da-DK", "de-DE", "el-GR",
            "en-AU", "en-GB", "en-US", "es-ES", "et-EE", "fi-FI", "fr-FR",
            "he-IL", "hi-IN", "hu-HU", "it-IT", "ja-JP", "ko-KR", "mn-MN",
            "nb-NO", "nl-NL", "pl-PL", "pt-BR", "pt-PT", "ro-RO", "ru-RU",
            "sk-SK", "sl-SI", "sv-SE", "tr-TR", "uk-UA", "vi-VN", "zh-CN"
        ]
        return Dictionary(uniqueKeysWithValues: tags.map { ($0.lowercased(), $0) })
    }()

    private nonisolated static let fallbackValhallaLanguageByPrimary: [String: String] = {
        var map: [String: String] = [
            "en": "en-US", "es": "es-ES", "fr": "fr-FR", "pt": "pt-BR", "no": "nb-NO", "zh": "zh-CN"
        ]
        for tag in supportedValhallaLanguages.values {
            let primary = String(tag.split(separator: "-")[0]).lowercased()
            map[primary] = map[primary] ?? tag
        }
        return map
    }()

    nonisolated static func valhallaLanguage(for preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        for rawTag in preferredLanguages {
            let parts = rawTag.replacingOccurrences(of: "_", with: "-").split(separator: "-").map(String.init)
            guard let primary = parts.first?.lowercased(), !primary.isEmpty else { continue }
            if let exact = supportedValhallaLanguages[parts.joined(separator: "-").lowercased()] {
                return exact
            }
            if parts.count >= 2, let region = parts.last?.lowercased(),
               let languageRegion = supportedValhallaLanguages["\(primary)-\(region)"] {
                return languageRegion
            }
            if let fallback = fallbackValhallaLanguageByPrimary[primary] {
                return fallback
            }
        }
        return "en-US"
    }

    nonisolated static func distance(_ meters: Double) -> String {
        guard meters.isFinite else { return "—" }
        if meters < 1000 { return "\(max(0, meters).rounded().formatted(.number.precision(.fractionLength(0)))) m" }
        return "\((meters / 1000).formatted(.number.precision(.fractionLength(1)))) km"
    }

    nonisolated static func rawUserLocation(from tripState: TripState) -> UserLocation? {
        switch tripState {
        case let .idle(userLocation):
            userLocation
        case let .complete(userLocation, _):
            userLocation
        case let .navigating(_, userLocation, _, _, _, _, _, _, _, _, _):
            userLocation
        }
    }

    nonisolated static func angularDifference(_ a: CLLocationDirection, _ b: CLLocationDirection) -> CLLocationDirection {
        let diff = abs((a - b).truncatingRemainder(dividingBy: 360))
        return min(diff, 360 - diff)
    }

    nonisolated static func bearing(from start: CLLocationCoordinate2D, to end: CLLocationCoordinate2D) -> CLLocationDirection? {
        guard CLLocationCoordinate2DIsValid(start), CLLocationCoordinate2DIsValid(end) else { return nil }
        let startLocation = CLLocation(latitude: start.latitude, longitude: start.longitude)
        let endLocation = CLLocation(latitude: end.latitude, longitude: end.longitude)
        guard startLocation.distance(from: endLocation) >= 1 else { return nil }

        let lat1 = start.latitude * .pi / 180
        let lat2 = end.latitude * .pi / 180
        let dLon = (end.longitude - start.longitude) * .pi / 180
        let y = sin(dLon) * cos(lat2)
        let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
        let degrees = atan2(y, x) * 180 / .pi
        return (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    }

    nonisolated static func routeBearing(from current: CLLocationCoordinate2D, along coordinates: [CLLocationCoordinate2D]) -> CLLocationDirection? {
        guard CLLocationCoordinate2DIsValid(current), !coordinates.isEmpty else { return nil }
        let currentLocation = CLLocation(latitude: current.latitude, longitude: current.longitude)
        var nearestIndex = 0
        var minDistance = Double.infinity
        for (index, coord) in coordinates.enumerated() {
            let distance = currentLocation.distance(from: CLLocation(latitude: coord.latitude, longitude: coord.longitude))
            if distance < minDistance {
                minDistance = distance
                nearestIndex = index
            }
        }
        var targetIndex = nearestIndex
        for index in (nearestIndex + 1)..<coordinates.count {
            targetIndex = index
            let distance = currentLocation.distance(from: CLLocation(latitude: coordinates[index].latitude, longitude: coordinates[index].longitude))
            if distance >= 10 { break }
        }
        if let direction = bearing(from: current, to: coordinates[targetIndex]) {
            return direction
        }
        if nearestIndex + 1 < coordinates.count {
            return bearing(from: coordinates[nearestIndex], to: coordinates[nearestIndex + 1])
        }
        if nearestIndex > 0 {
            return bearing(from: coordinates[nearestIndex - 1], to: coordinates[nearestIndex])
        }
        return nil
    }

    func startIfNeeded() {
        guard !hasStarted else { return }
        start()
    }

    func start() {
        stop()
        hasStarted = true
        hasCenteredNavigationCamera = false
        completedSegmentIndex = 0
        completedSegmentFraction = 0
        directions.clear()
        isPreparing = true; arrived = false; isSuppressingReroutes = false; errorMessage = nil; gpsMessage = nil
        coreDelegate.suppressesRerouting = false
        arrivalDetector.reset()
        lastFixAt = nil; state = nil; course = nil; followsLocation = true
        map.focus(on: destination)
        let token = generation
        let location = NavigationLocationProvider(mode: mode)
        provider = location
        location.onError = { [weak self] message in
            guard let self, token == self.generation else { return }
            self.gpsMessage = message
        }
        location.onLocation = { [weak self] fix in
            guard let self, token == self.generation else { return }
            self.lastFixAt = .now; self.gpsMessage = nil
            let nextCoordinate = fix.coordinates.clLocationCoordinate2D
            self.coordinate = nextCoordinate
            if let degrees = fix.courseOverGround?.degrees {
                self.course = CLLocationDirection(degrees)
            }
            if self.core == nil && !self.requestingRoute { self.prepare(from: fix, token: token) }
        }
        location.startUpdating()
        watchdog = Task { [weak self] in
            let started = Date.now
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, self.generation == token else { return }
                if Date.now.timeIntervalSince(self.lastFixAt ?? started) > 20, self.gpsMessage == nil {
                    self.gpsMessage = "Waiting for a precise GPS signal. Guidance will resume when your position is available."
                    self.core?.spokenInstructionObserver.stopAndClearQueue()
                }
            }
        }
    }
    private func prepare(from fix: UserLocation, token: UUID) {
        guard let provider else { return }
        requestingRoute = true
        routeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let network = NavigationNetwork { [weak self] message in
                    guard let self, self.generation == token else { return }
                    self.errorMessage = message
                }
                let language = Self.valhallaLanguage()
                let valhallaProvider = try WellKnownRouteProvider.valhalla(
                    endpointUrl: AppConfiguration.routingEndpoint.absoluteString,
                    profile: mode.rawValue,
                    optionsJson: nil
                )
                .withJsonOptions(options: ["directions_options": ["language": language, "units": "kilometers"]])
                let engine: FerrostarCore
                if mode == .driving {
                    let valhallaAdapter = try RouteAdapter.fromWellKnownRouteProvider(
                        wellKnownRouteProvider: valhallaProvider
                    )
                    let routeProvider = TrafficNavigationRouteProvider(
                        tomTom: TomTomRoutingService(),
                        valhallaAdapter: valhallaAdapter,
                        networkSession: network
                    )
                    engine = FerrostarCore(
                        customRouteProvider: routeProvider,
                        locationProvider: provider,
                        navigationControllerConfig: Self.configuration(mode: mode),
                        networkSession: network,
                        spokenInstructionObserver: .initAVSpeechSynthesizer(isMuted: isMuted)
                    )
                } else {
                    engine = try FerrostarCore(
                        wellKnownRouteProvider: valhallaProvider,
                        locationProvider: provider,
                        navigationControllerConfig: Self.configuration(mode: mode),
                        networkSession: network,
                        spokenInstructionObserver: .initAVSpeechSynthesizer(isMuted: isMuted)
                    )
                }
                engine.delegate = coreDelegate
                engine.minimumTimeBeforeRecalculation = 15
                engine.minimumMovementBeforeRecalculation = 15
                let waypoint = Waypoint(coordinate: GeographicCoordinate(lat: destination.latitude, lng: destination.longitude), kind: .break)
                let routes = try await engine.getRoutes(initialLocation: fix, waypoints: [waypoint])
                try Task.checkCancellation()
                guard token == generation else { return }
                guard let route = routes.first else { throw URLError(.cannotParseResponse) }
                core = engine
                if engine.spokenInstructionObserver.isMuted != isMuted {
                    engine.spokenInstructionObserver.toggleMute()
                }
                observe(engine, token: token)
                try engine.startNavigation(route: route, userLocation: provider.lastLocation ?? fix)
                requestingRoute = false; isPreparing = false; errorMessage = nil
                previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
                ownsIdleTimer = true
                UIApplication.shared.isIdleTimerDisabled = true
            } catch {
                guard token == generation, !Task.isCancelled else { return }
                requestingRoute = false; isPreparing = false
                watchdog?.cancel(); watchdog = nil
                errorMessage = (error as? StadiaServiceError)?.errorDescription ?? "Navigation couldn’t start. Check your connection and location, then retry."
                provider.stopUpdating()
            }
        }
    }
    private func observe(_ engine: FerrostarCore, token: UUID) {
        stateTask?.cancel()
        stateTask = Task { [weak self] in
            for await state in engine.$state.values {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                guard let state else { continue }
                self.state = state
                if let fix = state.preferredUserLocation {
                    let nextCoordinate = fix.coordinates.clLocationCoordinate2D
                    let changed = self.coordinate?.latitude != nextCoordinate.latitude
                        || self.coordinate?.longitude != nextCoordinate.longitude
                    let previousCourse = self.course
                    self.coordinate = nextCoordinate
                    if let degrees = fix.courseOverGround?.degrees {
                        self.course = CLLocationDirection(degrees)
                    } else {
                        let stepCoords = state.currentStep?.geometry.map(\.clLocationCoordinate2D) ?? []
                        let fallbackBearing = Self.routeBearing(from: nextCoordinate, along: stepCoords)
                            ?? Self.routeBearing(from: nextCoordinate, along: state.routeGeometry.map(\.clLocationCoordinate2D))
                        if let fallbackBearing {
                            self.course = fallbackBearing
                        }
                    }
                    let courseChanged: Bool
                    switch (previousCourse, self.course) {
                    case let (old?, new?):
                        courseChanged = Self.angularDifference(old, new) >= 1.0
                    case (nil, nil):
                        courseChanged = false
                    default:
                        courseChanged = true
                    }
                    if self.followsLocation && (changed || courseChanged || !self.hasCenteredNavigationCamera) {
                        self.hasCenteredNavigationCamera = true
                        self.map.locate(nextCoordinate, direction: self.course)
                    }
                    if !self.offRoute {
                        self.updateDrivingTrajectoryProgress(at: nextCoordinate)
                    }
                }
                let isCompletelyOffRoute: Bool
                if case let .deviation(kind) = state.currentDeviation, case .completelyOffRoute = kind {
                    isCompletelyOffRoute = true
                } else {
                    isCompletelyOffRoute = false
                }
                let engineCompleted: Bool
                if case .complete = state.tripState {
                    engineCompleted = true
                } else {
                    engineCompleted = false
                }
                if let arrivalFix = Self.rawUserLocation(from: state.tripState) ?? state.preferredUserLocation {
                    let sample = ArrivalDetector.Sample(
                        coordinate: arrivalFix.coordinates.clLocationCoordinate2D,
                        timestamp: arrivalFix.timestamp,
                        horizontalAccuracyMeters: arrivalFix.horizontalAccuracy,
                        reportedSpeedMetersPerSecond: arrivalFix.speed?.value,
                        remainingRouteDistanceMeters: state.currentProgress?.distanceRemaining,
                        remainingStepCount: state.remainingSteps?.count,
                        routeEndCoordinate: state.routeGeometry.last?.clLocationCoordinate2D,
                        isCompletelyOffRoute: isCompletelyOffRoute,
                        engineCompleted: engineCompleted
                    )
                    if self.evaluateArrival(with: sample) {
                        return
                    }
                } else if engineCompleted {
                    self.completeArrival(spokenByEngine: true)
                    return
                }
                if !self.offRoute && !self.rerouting { self.errorMessage = nil }
            }
        }
        routeUpdatesTask?.cancel()
        routeUpdatesTask = Task { [weak self] in
            for await route in engine.$route.values {
                guard let self, self.generation == token, !Task.isCancelled else { return }
                guard let route else { continue }
                self.completedSegmentIndex = 0
                self.completedSegmentFraction = 0
                self.directions.showNavigationGeometry(route.geometry.map { .init(latitude: $0.lat, longitude: $0.lng) })
                self.updateDrivingTrajectoryProgress(at: self.coordinate, arrived: self.arrived)
                self.errorMessage = nil
            }
        }
    }
    static func configuration(mode: TravelMode) -> SwiftNavigationControllerConfig {
        let waypointRange: Double = switch mode {
        case .driving: 25
        case .cycling: 20
        case .walking: 15
        }
        let arrivalCondition: StepAdvanceCondition = switch mode {
        case .driving: stepAdvanceDistanceToEndOfStep(distance: 25, minimumHorizontalAccuracy: 35)
        case .cycling: stepAdvanceDistanceToEndOfStep(distance: 20, minimumHorizontalAccuracy: 30)
        case .walking: stepAdvanceDistanceToEndOfStep(distance: 15, minimumHorizontalAccuracy: 25)
        }
        return SwiftNavigationControllerConfig(
            waypointAdvance: .waypointWithinRange(waypointRange),
            stepAdvanceCondition: stepAdvanceDistanceEntryAndExit(distanceToEndOfStep: mode == .driving ? 30 : 15,
                                                                distanceAfterEndOfStep: 5, minimumHorizontalAccuracy: 30),
            arrivalStepAdvanceCondition: arrivalCondition,
            routeDeviationTracking: .staticThreshold(minimumHorizontalAccuracy: 30, maxAcceptableDeviation: 40),
            snappedLocationCourseFiltering: .snapToRoute)
    }
    func toggleMute() {
        isMuted.toggle()
        preferences.set(!isMuted, forKey: "navigationVoiceEnabled")
        core?.spokenInstructionObserver.toggleMute()
    }
    func updateDrivingTrajectoryProgress(at coordinate: CLLocationCoordinate2D?, arrived: Bool = false) {
        guard mode == .driving, let route = directions.route, route.points.count >= 2 else {
            directions.clearNavigationProgress()
            return
        }
        if arrived {
            directions.updateNavigationProgress(completed: route.points, remaining: [])
            return
        }
        guard let coordinate else { return }
        guard let split = MapRoute.splitTrajectory(
            points: route.points,
            at: MapRoute.Point(latitude: coordinate.latitude, longitude: coordinate.longitude),
            minimumSegmentIndex: completedSegmentIndex,
            minimumSegmentFraction: completedSegmentFraction
        ) else { return }
        completedSegmentIndex = split.segmentIndex
        completedSegmentFraction = split.segmentFraction
        directions.updateNavigationProgress(completed: split.completed, remaining: split.remaining)
    }

    func recenter() {
        followsLocation = true
        if let coordinate {
            hasCenteredNavigationCamera = true
            map.locate(coordinate, direction: course)
        }
    }
    @discardableResult
    func evaluateArrival(with sample: ArrivalDetector.Sample) -> Bool {
        guard !arrived else { return true }
        let evaluation = arrivalDetector.evaluate(sample)
        isSuppressingReroutes = evaluation.suppressRerouting
        coreDelegate.suppressesRerouting = evaluation.suppressRerouting
        guard evaluation.arrived else { return false }
        completeArrival(spokenByEngine: evaluation.reason == .engineComplete)
        return true
    }

    private func completeArrival(spokenByEngine: Bool) {
        guard !arrived else { return }
        arrived = true
        isPreparing = false
        isSuppressingReroutes = false
        coreDelegate.suppressesRerouting = false
        errorMessage = nil
        gpsMessage = nil
        updateDrivingTrajectoryProgress(at: coordinate, arrived: true)
        stateTask?.cancel(); stateTask = nil
        routeUpdatesTask?.cancel(); routeUpdatesTask = nil
        routeTask?.cancel(); routeTask = nil
        watchdog?.cancel(); watchdog = nil
        provider?.stopUpdating()
        if ownsIdleTimer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled; ownsIdleTimer = false }
        if !spokenByEngine, !isMuted, let observer = core?.spokenInstructionObserver {
            observer.spokenInstructionTriggered(
                SpokenInstruction(
                    text: "You have arrived at \(destination.name).",
                    ssml: nil,
                    triggerDistanceBeforeManeuver: 0,
                    utteranceId: UUID()
                )
            )
        }
        onArrival?()
    }

    private func finishTracking() {
        watchdog?.cancel(); watchdog = nil
        provider?.stopUpdating()
        core?.spokenInstructionObserver.stopAndClearQueue()
        gpsMessage = nil
        if ownsIdleTimer { UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled; ownsIdleTimer = false }
    }
    func stop() {
        hasStarted = false
        hasCenteredNavigationCamera = false
        completedSegmentIndex = 0
        completedSegmentFraction = 0
        isSuppressingReroutes = false
        coreDelegate.suppressesRerouting = false
        arrivalDetector.reset()
        generation = UUID()
        stateTask?.cancel(); stateTask = nil
        routeUpdatesTask?.cancel(); routeUpdatesTask = nil
        routeTask?.cancel(); routeTask = nil
        core?.stopNavigation(); core = nil
        finishTracking()
        course = nil
        provider = nil; requestingRoute = false
    }
}
