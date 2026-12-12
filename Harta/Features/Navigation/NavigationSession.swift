import Foundation
import Observation

/// Coordinates the active Ferrostar navigation session across the iPhone app and CarPlay.
@MainActor @Observable
final class NavigationSession {
    struct ArrivalEvent: Equatable {
        let navigationID: UUID
        let destination: Place
    }

    static let shared = NavigationSession()

    private(set) var activeNavigation: NavigationModel?
    private(set) var lastArrival: ArrivalEvent?

    var isNavigating: Bool { activeNavigation != nil }

    private init() {}

    @discardableResult
    func start(
        destination: Place,
        mode: TravelMode,
        preferences: UserDefaults = .standard
    ) -> NavigationModel {
        activeNavigation?.stop()
        lastArrival = nil
        let model = NavigationModel(destination: destination, mode: mode, preferences: preferences)
        model.onArrival = { [weak self, weak model] in
            guard let self, let model else { return }
            self.handleArrival(for: model)
        }
        activeNavigation = model
        model.start()
        return model
    }

    func stop() {
        activeNavigation?.stop()
        activeNavigation = nil
    }

    private func handleArrival(for model: NavigationModel) {
        guard activeNavigation === model else { return }
        lastArrival = ArrivalEvent(navigationID: model.id, destination: model.destination)
        stop()
    }
}
