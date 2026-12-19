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
    static let defaultArrivalBannerDuration: Duration = .seconds(10)

    private(set) var activeNavigation: NavigationModel?
    private(set) var lastArrival: ArrivalEvent?
    @ObservationIgnored private var arrivalDismissTask: Task<Void, Never>?

    var isNavigating: Bool { activeNavigation != nil }

    private init() {}

    @discardableResult
    func start(
        destination: Place,
        mode: TravelMode,
        preferences: UserDefaults = .standard,
        arrivalBannerDuration: Duration = NavigationSession.defaultArrivalBannerDuration
    ) -> NavigationModel {
        stop()
        lastArrival = nil
        let model = NavigationModel(destination: destination, mode: mode, preferences: preferences)
        model.onArrival = { [weak self, weak model] in
            guard let self, let model else { return }
            self.handleArrival(for: model, dismissAfter: arrivalBannerDuration)
        }
        activeNavigation = model
        model.start()
        return model
    }

    func stop() {
        arrivalDismissTask?.cancel()
        arrivalDismissTask = nil
        activeNavigation?.stop()
        activeNavigation = nil
    }

    private func handleArrival(for model: NavigationModel, dismissAfter duration: Duration) {
        guard activeNavigation === model else { return }
        let arrivedID = model.id
        lastArrival = ArrivalEvent(navigationID: arrivedID, destination: model.destination)
        arrivalDismissTask?.cancel()
        arrivalDismissTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: duration)
            } catch {
                return
            }
            guard let self, self.activeNavigation?.id == arrivedID else { return }
            self.stop()
        }
    }
}
