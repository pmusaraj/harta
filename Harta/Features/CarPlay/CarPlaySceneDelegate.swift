import CarPlay
import UIKit

/// Connects Harta's CarPlay navigation scene, map controller, and template coordinator.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var coordinator: CarPlayTemplateCoordinator?

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didConnect interfaceController: CPInterfaceController,
        to window: CPWindow
    ) {
        let mapController = CarPlayMapViewController()
        window.rootViewController = mapController

        let templateCoordinator = CarPlayTemplateCoordinator(
            interfaceController: interfaceController,
            mapController: mapController
        )
        coordinator = templateCoordinator
        templateCoordinator.start()
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        coordinator?.stop()
        coordinator = nil
        window.rootViewController = nil
    }
}
