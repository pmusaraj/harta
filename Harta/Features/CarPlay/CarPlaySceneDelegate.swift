import CarPlay
import UIKit

/// Connects Harta's CarPlay navigation scene, map controller, and template coordinator.
@MainActor
final class CarPlaySceneDelegate: UIResponder, CPTemplateApplicationSceneDelegate {
    private var coordinator: CarPlayTemplateCoordinator?
    private var pendingLaunchAction: CarPlayNavigationFormatting.CarPlayLaunchAction?

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let url = connectionOptions.urlContexts.first?.url,
              let action = CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: url) else {
            return
        }
        if let coordinator {
            coordinator.handleLaunchAction(action)
        } else {
            pendingLaunchAction = action
        }
    }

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
        if let action = pendingLaunchAction {
            pendingLaunchAction = nil
            templateCoordinator.handleLaunchAction(action)
        }
    }

    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        guard let url = URLContexts.first?.url,
              let action = CarPlayNavigationFormatting.CarPlayLaunchAction.from(url: url) else {
            return
        }
        if let coordinator {
            coordinator.handleLaunchAction(action)
        } else {
            pendingLaunchAction = action
        }
    }

    func templateApplicationScene(
        _ templateApplicationScene: CPTemplateApplicationScene,
        didDisconnect interfaceController: CPInterfaceController,
        from window: CPWindow
    ) {
        pendingLaunchAction = nil
        coordinator?.stop()
        coordinator = nil
        window.rootViewController = nil
    }
}
