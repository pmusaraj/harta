import Foundation
import OSLog

/// Routes driving trips via TomTom (with live traffic) when available and falls back to Valhalla.
actor HybridRoutingService: RouteProviding {
    private static let logger = Logger(subsystem: "com.musaraj.harta", category: "TrafficRouting")

    private let tomTom: TomTomRoutingService
    private let valhalla: any RouteProviding

    init(
        tomTom: TomTomRoutingService = TomTomRoutingService(),
        valhalla: any RouteProviding = ValhallaRoutingService()
    ) {
        self.tomTom = tomTom
        self.valhalla = valhalla
    }

    func route(from origin: Place, to destination: Place, mode: TravelMode) async throws -> MapRoute {
        if mode == .driving, await tomTom.isConfigured {
            do {
                return try await tomTom.route(from: origin, to: destination, mode: .driving)
            } catch {
                if Self.isCancellation(error) {
                    throw error
                }
                Self.logger.warning(
                    "TomTom driving route fallback triggered (\(Self.safeErrorLabel(error), privacy: .public))."
                )
            }
        }
        return try await valhalla.route(from: origin, to: destination, mode: mode)
    }

    static func isCancellation(_ error: Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    static func safeErrorLabel(_ error: Error) -> String {
        if let routingError = error as? TomTomRoutingError {
            return String(describing: routingError)
        }
        if let urlError = error as? URLError {
            return "URLError(\(urlError.code.rawValue))"
        }
        return String(describing: type(of: error))
    }
}
