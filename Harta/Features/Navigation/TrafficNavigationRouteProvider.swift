@preconcurrency import FerrostarCore
import FerrostarCoreFFI
import Foundation
import OSLog

/// Provides Ferrostar turn-by-turn routes via TomTom live-traffic routing with Valhalla fallback.
final class TrafficNavigationRouteProvider: CustomRouteProvider, Sendable {
    private static let logger = Logger(subsystem: "com.musaraj.harta", category: "TrafficRouting")

    private let tomTom: TomTomRoutingService
    private let valhallaAdapter: RouteAdapterProtocol
    private let networkSession: any URLRequestLoading & Sendable

    init(
        tomTom: TomTomRoutingService = TomTomRoutingService(),
        valhallaAdapter: RouteAdapterProtocol,
        networkSession: any URLRequestLoading & Sendable
    ) {
        self.tomTom = tomTom
        self.valhallaAdapter = valhallaAdapter
        self.networkSession = networkSession
    }

    func getRoutes(userLocation: UserLocation, waypoints: [Waypoint]) async throws -> [FerrostarCoreFFI.Route] {
        try Task.checkCancellation()

        if await tomTom.isConfigured {
            do {
                let routes = try await tomTom.ferrostarRoutes(from: userLocation, waypoints: waypoints)
                if !routes.isEmpty {
                    return routes
                }
            } catch {
                if HybridRoutingService.isCancellation(error) {
                    throw error
                }
                Self.logger.warning(
                    "TomTom turn-by-turn fallback triggered (\(HybridRoutingService.safeErrorLabel(error), privacy: .public))."
                )
            }
        }

        try Task.checkCancellation()
        let routeRequest = try valhallaAdapter.generateRequest(userLocation: userLocation, waypoints: waypoints)
        let urlRequest = try Self.makeURLRequest(from: routeRequest)
        let (data, response) = try await networkSession.loadData(with: urlRequest)
        try Task.checkCancellation()
        try StadiaServiceError.validate(response)
        return try valhallaAdapter.parseResponse(response: data)
    }

    static func makeURLRequest(from routeRequest: RouteRequest) throws -> URLRequest {
        var urlRequest: URLRequest
        let headers: [String: String]
        switch routeRequest {
        case let .httpPost(url: requestUrl, headers: requestHeaders, body: body):
            guard let url = URL(string: requestUrl) else {
                throw URLError(.badURL)
            }
            headers = requestHeaders
            urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "POST"
            urlRequest.httpBody = Data(body)
        case let .httpGet(url: requestUrl, headers: requestHeaders):
            guard let url = URL(string: requestUrl) else {
                throw URLError(.badURL)
            }
            headers = requestHeaders
            urlRequest = URLRequest(url: url)
            urlRequest.httpMethod = "GET"
        }

        for (header, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: header)
        }
        urlRequest.timeoutInterval = 15
        return urlRequest
    }
}
