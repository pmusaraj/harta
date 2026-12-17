import CarPlay
import CoreLocation
@preconcurrency import MapLibre
import UIKit

/// Hosts the MapLibre map view inside CarPlay's `CPWindow` and mirrors Harta's styles, routes, and live EV pins.
@MainActor
final class CarPlayMapViewController: UIViewController {
    static let defaultNavigationZoom: Double = 14.5

    private let isDashboard: Bool
    private let mapModel = MapModel()
    private let directionsModel = DirectionsModel()
    private lazy var coordinator: MapCoordinator = {
        let coordinator = MapCoordinator(model: mapModel) { _ in }
        coordinator.rendersUserLocationInStyleLayer = true
        return coordinator
    }()
    private var mapView: MLNMapView?
    private var selectedPlace: Place?
    private var userCoordinate: CLLocationCoordinate2D?
    private var liveEVStations: [EVStationAvailability] = []
    private var showEVLayer = false
    private var isNavigating = false
    private var isPreviewingRoute = false
    private var lastCenteredOnUser = false
    private var navigationZoom: Double = CarPlayMapViewController.defaultNavigationZoom
    private var lastAppliedStyleURL: URL?
    private var defaultsObserver: NSObjectProtocol?

    init(isDashboard: Bool = false) {
        self.isDashboard = isDashboard
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    var centerCoordinate: CLLocationCoordinate2D {
        mapView?.centerCoordinate ?? CLLocationCoordinate2D(latitude: mapModel.latitude, longitude: mapModel.longitude)
    }

    var zoomLevel: Double {
        mapView?.zoomLevel ?? mapModel.zoom
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        let isDark = traitCollection.userInterfaceStyle == .dark
        view.backgroundColor = isDark ? .black : .systemBackground
        coordinator.isDarkStyle = isDark
        let initialStyleURL = currentStyleURL(isDark: isDark)
        lastAppliedStyleURL = initialStyleURL

        let view = MLNMapView(frame: view.bounds, styleURL: initialStyleURL)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.delegate = coordinator
        view.setCenter(
            CLLocationCoordinate2D(latitude: mapModel.latitude, longitude: mapModel.longitude),
            zoomLevel: mapModel.zoom,
            animated: false
        )
        view.isPitchEnabled = false
        view.isRotateEnabled = false
        view.compassView.isHidden = true
        view.logoView.isHidden = true
        view.attributionButton.isHidden = true
        view.automaticallyAdjustsContentInset = false

        self.view.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: self.view.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: self.view.trailingAnchor),
            view.topAnchor.constraint(equalTo: self.view.topAnchor),
            view.bottomAnchor.constraint(equalTo: self.view.bottomAnchor),
        ])
        mapView = view

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (controller: CarPlayMapViewController, _) in
            controller.refreshMapAppearance()
        }
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: UserDefaults.standard,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshMapAppearance()
            }
        }

        renderCurrentOverlaysAndAnnotations()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyNavigationContentInsetIfNeeded()
        renderCurrentOverlaysAndAnnotations()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        applyNavigationContentInsetIfNeeded()
    }

    func setNavigating(_ navigating: Bool) {
        guard isNavigating != navigating else { return }
        isNavigating = navigating
        isPreviewingRoute = false
        if navigating {
            navigationZoom = Self.defaultNavigationZoom
        }
        applyNavigationContentInsetIfNeeded(recenterIfChanged: true)
    }

    func focus(on place: Place) {
        selectedPlace = place
        lastCenteredOnUser = false
        if !isNavigating {
            isPreviewingRoute = true
            applyNavigationContentInsetIfNeeded(recenterIfChanged: false)
        }
        mapModel.focus(on: place)
        mapView?.setCenter(place.coordinate, zoomLevel: 16, animated: true)
        renderCurrentOverlaysAndAnnotations()
    }

    func clearSelection() {
        selectedPlace = nil
        renderCurrentOverlaysAndAnnotations()
    }

    func locate(
        _ coordinate: CLLocationCoordinate2D,
        heading: CLLocationDirection? = nil,
        zoom: Double = 15,
        animated: Bool = true
    ) {
        userCoordinate = coordinate
        isPreviewingRoute = false
        lastCenteredOnUser = true
        mapModel.locate(coordinate, direction: heading)
        applyNavigationContentInsetIfNeeded(recenterIfChanged: false)
        if let mapView {
            let targetZoom = max(mapView.zoomLevel, zoom)
            let targetDirection = heading.map(MapModel.normalizedDirection) ?? mapView.direction
            mapView.setCenter(coordinate, zoomLevel: targetZoom, direction: targetDirection, animated: animated)
        }
        renderCurrentOverlaysAndAnnotations()
    }

    func followNavigation(coordinate: CLLocationCoordinate2D, heading: CLLocationDirection?, animated: Bool = true) {
        userCoordinate = coordinate
        isPreviewingRoute = false
        lastCenteredOnUser = true
        mapModel.locate(coordinate, direction: heading)
        if !isNavigating {
            isNavigating = true
        }
        applyNavigationContentInsetIfNeeded(recenterIfChanged: false)
        if let mapView {
            let targetDirection = heading.map(MapModel.normalizedDirection) ?? mapView.direction
            mapView.setCenter(coordinate, zoomLevel: navigationZoom, direction: targetDirection, animated: animated)
        }
        renderCurrentOverlaysAndAnnotations()
    }

    func pan(by translation: CGPoint) {
        guard let mapView else { return }
        lastCenteredOnUser = false
        let anchor = mapAnchorPoint(in: mapView)
        let targetScreenPoint = CGPoint(
            x: anchor.x - translation.x,
            y: anchor.y - translation.y
        )
        let nextCenter = mapView.convert(targetScreenPoint, toCoordinateFrom: mapView)
        mapView.setCenter(nextCenter, animated: false)
    }

    func pan(in direction: CPMapTemplate.PanDirection) {
        guard let mapView else { return }
        lastCenteredOnUser = false
        let dx: CGFloat = if direction.contains(.left) {
            -mapView.bounds.width * 0.25
        } else if direction.contains(.right) {
            mapView.bounds.width * 0.25
        } else {
            0
        }
        let dy: CGFloat = if direction.contains(.up) {
            -mapView.bounds.height * 0.25
        } else if direction.contains(.down) {
            mapView.bounds.height * 0.25
        } else {
            0
        }
        guard dx != 0 || dy != 0 else { return }
        let anchor = mapAnchorPoint(in: mapView)
        let targetScreenPoint = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
        let nextCenter = mapView.convert(targetScreenPoint, toCoordinateFrom: mapView)
        mapView.setCenter(nextCenter, animated: true)
    }

    func zoom(by scale: CGFloat) {
        guard let mapView, scale > 0 else { return }
        let nextZoom = max(2.0, min(19.0, mapView.zoomLevel + log2(scale)))
        if isNavigating { navigationZoom = nextZoom }
        mapView.setZoomLevel(nextZoom, animated: false)
    }

    func zoomIn() {
        guard let mapView else { return }
        let nextZoom = min(19.0, mapView.zoomLevel + 1.0)
        if isNavigating { navigationZoom = nextZoom }
        mapView.setZoomLevel(nextZoom, animated: true)
    }

    func zoomOut() {
        guard let mapView else { return }
        let nextZoom = max(2.0, mapView.zoomLevel - 1.0)
        if isNavigating { navigationZoom = nextZoom }
        mapView.setZoomLevel(nextZoom, animated: true)
    }

    func showRoute(
        _ route: MapRoute?,
        completedPoints: [MapRoute.Point] = [],
        remainingPoints: [MapRoute.Point] = [],
        hasProgress: Bool = false,
        fitBounds: Bool,
        animated: Bool = true
    ) {
        directionsModel.syncNavigationRoute(
            route,
            completed: completedPoints,
            remaining: remainingPoints,
            hasProgress: hasProgress
        )
        guard let mapView else {
            if route == nil { isPreviewingRoute = false }
            return
        }
        coordinator.fitsRouteCamera = false
        coordinator.updateRoute(on: mapView, directions: directionsModel, animated: animated)

        if route == nil {
            isPreviewingRoute = false
            applyNavigationContentInsetIfNeeded(recenterIfChanged: true)
        } else if fitBounds, let route, !route.points.isEmpty {
            isPreviewingRoute = true
            lastCenteredOnUser = false
            applyNavigationContentInsetIfNeeded(recenterIfChanged: false)
            mapView.setDirection(0, animated: false)
            var coordinates = route.points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
            if coordinates.count == 1, let first = coordinates.first {
                mapView.setCenter(first, zoomLevel: 16, animated: animated)
            } else {
                let polyline = MLNPolyline(coordinates: &coordinates, count: UInt(coordinates.count))
                mapView.setVisibleCoordinateBounds(
                    polyline.overlayBounds,
                    edgePadding: UIEdgeInsets(top: 64, left: 64, bottom: 48, right: 64),
                    animated: animated,
                    completionHandler: nil
                )
            }
        }
    }

    func updateUserLocation(_ coordinate: CLLocationCoordinate2D?) {
        userCoordinate = coordinate
        renderCurrentOverlaysAndAnnotations()
    }

    func updateLiveEVStations(_ stations: [EVStationAvailability], showEVLayer: Bool) {
        liveEVStations = stations
        self.showEVLayer = showEVLayer
        renderCurrentOverlaysAndAnnotations()
    }

    func teardown() {
        if let defaultsObserver {
            NotificationCenter.default.removeObserver(defaultsObserver)
            self.defaultsObserver = nil
        }
        mapView?.delegate = nil
    }

    // MARK: - Private

    static func navigationContentInset(
        for bounds: CGRect,
        isNavigating: Bool,
        isDashboard: Bool,
        isPreviewingRoute: Bool = false
    ) -> UIEdgeInsets {
        guard !isPreviewingRoute, bounds.width > 0, bounds.height > 0 else { return .zero }
        if isDashboard {
            return UIEdgeInsets(top: bounds.height * 0.35, left: 0, bottom: 0, right: 0)
        }
        if isNavigating {
            return UIEdgeInsets(top: bounds.height * 0.56, left: bounds.width * 0.52, bottom: 0, right: 0)
        }
        return UIEdgeInsets(top: bounds.height * 0.56, left: 0, bottom: 0, right: 0)
    }

    private func applyNavigationContentInsetIfNeeded(recenterIfChanged: Bool = true) {
        guard let mapView, mapView.bounds.width > 0, mapView.bounds.height > 0 else { return }
        let targetInset = Self.navigationContentInset(
            for: mapView.bounds,
            isNavigating: isNavigating,
            isDashboard: isDashboard,
            isPreviewingRoute: isPreviewingRoute
        )
        if mapView.contentInset != targetInset {
            mapView.contentInset = targetInset
            if recenterIfChanged, lastCenteredOnUser, let userCoordinate {
                mapView.setCenter(userCoordinate, zoomLevel: mapView.zoomLevel, direction: mapView.direction, animated: false)
            }
        }
    }

    private func mapAnchorPoint(in mapView: MLNMapView) -> CGPoint {
        let inset = mapView.contentInset
        return CGPoint(
            x: inset.left + (mapView.bounds.width - inset.left - inset.right) * 0.5,
            y: inset.top + (mapView.bounds.height - inset.top - inset.bottom) * 0.5
        )
    }

    private func currentStyleURL(isDark: Bool) -> URL? {
        let raw = UserDefaults.standard.string(forKey: MapStyle.preferenceKey) ?? MapStyle.everyday.rawValue
        let style = MapStyle(rawValue: raw) ?? .everyday
        return style.url(isDark: isDark)
    }

    private func refreshMapAppearance() {
        let isDark = traitCollection.userInterfaceStyle == .dark
        view.backgroundColor = isDark ? .black : .systemBackground
        let nextStyleURL = currentStyleURL(isDark: isDark)
        coordinator.isDarkStyle = isDark
        if let mapView, nextStyleURL != lastAppliedStyleURL {
            lastAppliedStyleURL = nextStyleURL
            mapView.styleURL = nextStyleURL
        }
        renderCurrentOverlaysAndAnnotations()
    }

    private func renderCurrentOverlaysAndAnnotations() {
        guard let mapView else { return }
        let isDark = traitCollection.userInterfaceStyle == .dark
        coordinator.overlaySelection = showEVLayer ? MapOverlay.chargers.rawValue : 0
        coordinator.updateOverlays(on: mapView)
        coordinator.updateAnnotations(
            on: mapView,
            selected: selectedPlace,
            user: userCoordinate,
            isDark: isDark,
            saved: FamilyMapStore.shared.activeStore.places
        )
        coordinator.updateLiveEVChargers(on: mapView, stations: liveEVStations, isDark: isDark)
    }
}
