import CarPlay
import CoreLocation
import OSLog
import Observation
import UIKit

/// Hosts Harta's live map, route progress, and shortcut buttons inside CarPlay's split-screen Dashboard.
@MainActor
final class CarPlayDashboardSceneDelegate: UIResponder, CPTemplateApplicationDashboardSceneDelegate {
    private static let logger = Logger(subsystem: "com.musaraj.harta", category: "CarPlayDashboard")
    private weak var dashboardScene: CPTemplateApplicationDashboardScene?
    private weak var dashboardController: CPDashboardController?
    private var mapController: CarPlayMapViewController?
    private let locationService = LocationService()
    private let navigationSession = NavigationSession.shared
    private var observationTask: Task<Void, Never>?
    private var lastShortcutSignature = ""
    private var lastSyncedNavigating = false

    func templateApplicationDashboardScene(
        _ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
        didConnect dashboardController: CPDashboardController,
        to window: UIWindow
    ) {
        let bounds = window.bounds
        Self.logger.notice("Dashboard didConnect bounds=(\(bounds.origin.x, privacy: .public),\(bounds.origin.y, privacy: .public),\(bounds.width, privacy: .public),\(bounds.height, privacy: .public)) isHidden=\(window.isHidden, privacy: .public)")
        self.dashboardScene = templateApplicationDashboardScene
        self.dashboardController = dashboardController

        let controller = CarPlayMapViewController(isDashboard: true)
        window.rootViewController = controller
        self.mapController = controller

        lastShortcutSignature = ""
        syncShortcutButtons()
        locationService.startTracking(requestPermission: true)
        observeStateChanges()
    }

    func templateApplicationDashboardScene(
        _ templateApplicationDashboardScene: CPTemplateApplicationDashboardScene,
        didDisconnect dashboardController: CPDashboardController,
        from window: UIWindow
    ) {
        Self.logger.notice("Dashboard didDisconnect")
        observationTask?.cancel()
        observationTask = nil
        locationService.stop()
        mapController?.teardown()
        mapController = nil
        dashboardScene = nil
        self.dashboardController = nil
        lastShortcutSignature = ""
        lastSyncedNavigating = false
        window.rootViewController = nil
    }

    // MARK: - Private

    private func observeStateChanges() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                withObservationTracking {
                    self.trackObservedProperties()
                } onChange: {
                    continuation.finish()
                }

                self.syncDashboardToState()

                await withTaskCancellationHandler {
                    for await _ in stream {}
                } onCancel: {
                    continuation.finish()
                }
            }
        }
    }

    private func trackObservedProperties() {
        _ = locationService.fix?.timestamp
        _ = locationService.fix?.course
        _ = FamilyMapStore.shared.showingFamily
        _ = FamilyMapStore.shared.activeStore.places
        if let nav = navigationSession.activeNavigation {
            _ = nav.id
            _ = nav.arrived
            _ = nav.coordinate?.latitude
            _ = nav.coordinate?.longitude
            _ = nav.course
            _ = nav.followsLocation
            _ = nav.directions.route?.id
            _ = nav.directions.hasRouteProgress
            _ = nav.directions.routeProgressVersion
        }
    }

    private func syncDashboardToState() {
        syncShortcutButtons()
        guard let mapController else { return }

        guard let nav = navigationSession.activeNavigation, !nav.arrived else {
            if lastSyncedNavigating {
                lastSyncedNavigating = false
                mapController.showRoute(nil, fitBounds: false)
                mapController.clearSelection()
            }
            mapController.setNavigating(false)
            if let fix = locationService.fix {
                mapController.locate(fix.coordinate, heading: fix.course, animated: true)
            }
            return
        }

        lastSyncedNavigating = true
        mapController.setNavigating(true)
        if let route = nav.directions.route {
            mapController.showRoute(
                route,
                completedPoints: nav.directions.completedRoutePoints,
                remainingPoints: nav.directions.remainingRoutePoints,
                hasProgress: nav.directions.hasRouteProgress,
                fitBounds: false,
                animated: false
            )
        }
        if let coord = nav.coordinate ?? locationService.fix?.coordinate {
            mapController.followNavigation(coordinate: coord, heading: nav.course, animated: true)
        }
    }

    private func syncShortcutButtons() {
        guard let dashboardController else { return }
        let places = FamilyMapStore.shared.activeStore.places
        let signature = "\(FamilyMapStore.shared.showingFamily)|" + places.map {
            "\($0.id)|\($0.name)|\($0.address)|\($0.savedIcon ?? "")"
        }.joined(separator: ",")
        guard signature != lastShortcutSignature else { return }
        lastShortcutSignature = signature
        dashboardController.shortcutButtons = CarPlayNavigationFormatting.dashboardButtons(
            places: places,
            onNavigate: { [weak self] place in
                self?.startDashboardNavigation(to: place)
            },
            onOpenAction: { [weak self] action in
                self?.openCarPlay(action: action)
            }
        )
    }

    private func startDashboardNavigation(to place: Place) {
        navigationSession.start(destination: place, mode: .driving)
        openCarPlay(action: .navigate)
    }

    private func openCarPlay(action: CarPlayNavigationFormatting.CarPlayLaunchAction) {
        dashboardScene?.open(action.url, options: nil, completionHandler: nil)
    }
}
