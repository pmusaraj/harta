import CarPlay
import CloudKit
import OSLog
import UIKit

final class SharingAppDelegate: NSObject, UIApplicationDelegate {
    private static let logger = Logger(subsystem: "com.musaraj.harta", category: "Scenes")

    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = Self.sceneConfiguration(for: connectingSceneSession.role)
        let roleName = connectingSceneSession.role.rawValue
        let configName = configuration.name ?? "nil"
        let delegateName = configuration.delegateClass.map { NSStringFromClass($0) } ?? "nil"
        Self.logger.notice("Configuring scene role=\(roleName, privacy: .public) name=\(configName, privacy: .public) delegate=\(delegateName, privacy: .public)")
        return configuration
    }

    /// Maps each connecting UIKit or CarPlay session role to its explicit scene and delegate classes.
    @MainActor
    static func sceneConfiguration(for role: UISceneSession.Role) -> UISceneConfiguration {
        if role == .carTemplateApplication {
            let configuration = UISceneConfiguration(name: "CarPlay", sessionRole: role)
            configuration.sceneClass = CPTemplateApplicationScene.self
            configuration.delegateClass = CarPlaySceneDelegate.self
            return configuration
        }
        if role == .CPTemplateApplicationDashboardSceneSessionRoleApplication {
            let configuration = UISceneConfiguration(name: "CarPlayDashboard", sessionRole: role)
            configuration.sceneClass = CPTemplateApplicationDashboardScene.self
            configuration.delegateClass = CarPlayDashboardSceneDelegate.self
            return configuration
        }
        let configuration = UISceneConfiguration(name: "Default", sessionRole: role)
        configuration.delegateClass = SharingSceneDelegate.self
        return configuration
    }

    func application(_ application: UIApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        Task { await FamilyMapStore.shared.accept(metadata) }
    }
}
