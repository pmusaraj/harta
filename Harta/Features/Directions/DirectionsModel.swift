import Foundation
import Observation

@MainActor @Observable
final class DirectionsModel {
    var origin: Place?
    var mode: TravelMode = .walking { didSet { preferences.set(mode.rawValue, forKey: "travelMode") } }
    private let preferences: UserDefaults
    private(set) var route: MapRoute?
    private(set) var completedRoutePoints: [MapRoute.Point] = []
    private(set) var remainingRoutePoints: [MapRoute.Point] = []
    private(set) var hasRouteProgress = false
    private(set) var routeProgressVersion = UUID()
    private(set) var isLoading = false
    private(set) var errorMessage: String?
    var selectedStep: MapRoute.Step?
    var cameraRequest = UUID()
    private let service: any RouteProviding
    private var task: Task<Void, Never>?
    private var generation = UUID()
    init(service: any RouteProviding = ValhallaRoutingService(), preferences: UserDefaults = .standard) {
        self.service = service
        self.preferences = preferences
        self.mode = TravelMode(rawValue: preferences.string(forKey: "travelMode") ?? "") ?? .walking
    }
    func clear() {
        task?.cancel(); generation = UUID(); isLoading = false
        route = nil; selectedStep = nil; errorMessage = nil
        clearNavigationProgress()
    }
    @discardableResult func calculate(to destination: Place) -> Task<Void, Never>? {
        clear()
        guard let origin else { return nil }
        isLoading = true
        let token = generation
        let mode = mode
        task = Task {
            do {
                let result = try await service.route(from: origin, to: destination, mode: mode)
                guard !Task.isCancelled, token == generation else { return }
                route = result; cameraRequest = UUID(); isLoading = false
            } catch {
                guard !Task.isCancelled, token == generation else { return }
                isLoading = false
                errorMessage = (error as? StadiaServiceError)?.errorDescription ?? "Couldn’t find a route. Check your connection or try another starting point or travel mode."
            }
        }
        return task
    }
    func showNavigationGeometry(_ points: [MapRoute.Point]) {
        route = MapRoute(points: points, steps: [], seconds: 0, kilometers: 0)
        selectedStep = nil
        clearNavigationProgress()
    }

    func updateNavigationProgress(completed: [MapRoute.Point], remaining: [MapRoute.Point]) {
        guard !hasRouteProgress || completedRoutePoints != completed || remainingRoutePoints != remaining else { return }
        completedRoutePoints = completed
        remainingRoutePoints = remaining
        hasRouteProgress = true
        routeProgressVersion = UUID()
    }

    func clearNavigationProgress() {
        guard hasRouteProgress || !completedRoutePoints.isEmpty || !remainingRoutePoints.isEmpty else { return }
        completedRoutePoints = []
        remainingRoutePoints = []
        hasRouteProgress = false
        routeProgressVersion = UUID()
    }

    func syncNavigationRoute(
        _ route: MapRoute?,
        completed: [MapRoute.Point],
        remaining: [MapRoute.Point],
        hasProgress: Bool
    ) {
        guard let route else {
            clear()
            return
        }
        if self.route?.id != route.id {
            self.route = route
            selectedStep = nil
        }
        if hasProgress {
            updateNavigationProgress(completed: completed, remaining: remaining)
        } else {
            clearNavigationProgress()
        }
    }
    func select(_ step: MapRoute.Step?) { selectedStep = step; cameraRequest = UUID() }
}
