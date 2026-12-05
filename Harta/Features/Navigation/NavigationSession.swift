import Foundation
import Observation

/// Coordinates the active Ferrostar navigation session across the iPhone app and CarPlay.
@MainActor @Observable
final class NavigationSession {
    static let shared = NavigationSession()

    private(set) var activeNavigation: NavigationModel?

    var isNavigating: Bool { activeNavigation != nil }

    private init() {}

    @discardableResult
    func start(
        destination: Place,
        mode: TravelMode,
        preferences: UserDefaults = .standard
    ) -> NavigationModel {
        activeNavigation?.stop()
        let model = NavigationModel(destination: destination, mode: mode, preferences: preferences)
        activeNavigation = model
        model.start()
        return model
    }

    func stop() {
        activeNavigation?.stop()
        activeNavigation = nil
    }
}
