import FerrostarCoreFFI
import Foundation

/// Errors raised while fetching live-traffic driving routes from TomTom Routing API v1.
enum TomTomRoutingError: LocalizedError, Equatable, Sendable {
    case missingKey
    case unauthorized
    case rateLimited
    case badResponse
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            "Add a TomTom API key to enable live-traffic driving routes."
        case .unauthorized:
            "TomTom Routing API access is unavailable for this API key."
        case .rateLimited:
            "Too many live-traffic route requests right now. Please try again shortly."
        case .badResponse:
            "The traffic routing service returned an unexpected response."
        case .httpError(let code):
            "Traffic routing is temporarily unavailable (HTTP \(code))."
        }
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw TomTomRoutingError.badResponse
        }
        switch http.statusCode {
        case 200..<300:
            return
        case 401, 403:
            throw TomTomRoutingError.unauthorized
        case 429:
            throw TomTomRoutingError.rateLimited
        default:
            throw TomTomRoutingError.httpError(http.statusCode)
        }
    }
}

/// Fetches driving routes with live traffic delays from TomTom or Harta's proxy.
actor TomTomRoutingService: RouteProviding {
    private enum Transport: Sendable {
        case direct(endpoint: URL, apiKey: String)
        case proxy(baseURL: URL, auth: any ProxyAuthorizing)
    }

    private struct CacheKey: Hashable {
        let originLat: Double
        let originLon: Double
        let destLat: Double
        let destLon: Double
        let language: String

        init(origin: Place, destination: Place, language: String) {
            self.originLat = TomTomRoutingService.roundCoordinate(origin.latitude)
            self.originLon = TomTomRoutingService.roundCoordinate(origin.longitude)
            self.destLat = TomTomRoutingService.roundCoordinate(destination.latitude)
            self.destLon = TomTomRoutingService.roundCoordinate(destination.longitude)
            self.language = language
        }
    }

    private let transport: Transport
    private let session: URLSession
    private let cacheTTL: TimeInterval
    private let unauthorizedCooldown: Duration
    private let rateLimitCooldown: Duration
    private let minRequestInterval: Duration

    private var nextRequest: ContinuousClock.Instant?
    private var unavailableUntil: ContinuousClock.Instant?
    private var cooldownError: TomTomRoutingError?
    private var cache: [CacheKey: (date: Date, route: MapRoute)] = [:]

    init(
        session: URLSession = .shared,
        cacheTTL: TimeInterval = 60,
        unauthorizedCooldown: Duration = .seconds(300),
        rateLimitCooldown: Duration = .seconds(60),
        minRequestInterval: Duration = .seconds(1)
    ) {
        if let proxyBaseURL = AppConfiguration.proxyBaseURL {
            self.transport = .proxy(
                baseURL: proxyBaseURL,
                auth: ProxyAuthSession.shared(for: proxyBaseURL)
            )
        } else {
            self.transport = .direct(
                endpoint: AppConfiguration.tomTomRoutingEndpoint,
                apiKey: AppConfiguration.tomTomAPIKey
            )
        }
        self.session = session
        self.cacheTTL = cacheTTL
        self.unauthorizedCooldown = unauthorizedCooldown
        self.rateLimitCooldown = rateLimitCooldown
        self.minRequestInterval = minRequestInterval
    }

    init(
        endpoint: URL = AppConfiguration.tomTomRoutingEndpoint,
        apiKey: String,
        session: URLSession = .shared,
        cacheTTL: TimeInterval = 60,
        unauthorizedCooldown: Duration = .seconds(300),
        rateLimitCooldown: Duration = .seconds(60),
        minRequestInterval: Duration = .seconds(1)
    ) {
        self.transport = .direct(endpoint: endpoint, apiKey: apiKey)
        self.session = session
        self.cacheTTL = cacheTTL
        self.unauthorizedCooldown = unauthorizedCooldown
        self.rateLimitCooldown = rateLimitCooldown
        self.minRequestInterval = minRequestInterval
    }

    init(
        proxyBaseURL: URL,
        auth: any ProxyAuthorizing,
        session: URLSession = .shared,
        cacheTTL: TimeInterval = 60,
        unauthorizedCooldown: Duration = .seconds(300),
        rateLimitCooldown: Duration = .seconds(60),
        minRequestInterval: Duration = .seconds(1)
    ) {
        self.transport = .proxy(baseURL: proxyBaseURL, auth: auth)
        self.session = session
        self.cacheTTL = cacheTTL
        self.unauthorizedCooldown = unauthorizedCooldown
        self.rateLimitCooldown = rateLimitCooldown
        self.minRequestInterval = minRequestInterval
    }

    var isConfigured: Bool {
        switch transport {
        case .direct(_, let apiKey):
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        case .proxy:
            break
        }
        if let unavailableUntil, unavailableUntil > .now {
            return false
        }
        return true
    }

    func route(from origin: Place, to destination: Place, mode: TravelMode) async throws -> MapRoute {
        guard mode == .driving else {
            throw TomTomRoutingError.badResponse
        }
        try validateTransportAndAvailability()
        let language = Self.languageTag()
        let cacheKey = CacheKey(origin: origin, destination: destination, language: language)
        if let cached = cache[cacheKey], Date.now.timeIntervalSince(cached.date) < cacheTTL {
            return cached.route
        }

        try await paceRequest()
        try ensureAvailable()

        if let cached = cache[cacheKey], Date.now.timeIntervalSince(cached.date) < cacheTTL {
            return cached.route
        }
        if minRequestInterval > .zero {
            nextRequest = .now.advanced(by: minRequestInterval)
        }

        let url = try buildRouteURL(
            coordinates: [
                GeographicCoordinate(lat: origin.latitude, lng: origin.longitude),
                GeographicCoordinate(lat: destination.latitude, lng: destination.longitude)
            ],
            language: language
        )
        let response = try await fetchRouteResponse(url: url)
        let route = try response.mapRoute()

        let completedAt = Date.now
        cache = cache.filter { completedAt.timeIntervalSince($0.value.date) < cacheTTL }
        if cache.count >= 15, let oldest = cache.min(by: { $0.value.date < $1.value.date })?.key {
            cache.removeValue(forKey: oldest)
        }
        cache[cacheKey] = (completedAt, route)
        return route
    }

    func ferrostarRoutes(from userLocation: UserLocation, waypoints: [Waypoint]) async throws -> [FerrostarCoreFFI.Route] {
        guard !waypoints.isEmpty else {
            throw TomTomRoutingError.badResponse
        }
        try validateTransportAndAvailability()
        try await paceRequest()
        try ensureAvailable()
        if minRequestInterval > .zero {
            nextRequest = .now.advanced(by: minRequestInterval)
        }

        let heading = userLocation.courseOverGround.map { Int($0.degrees) }
        let url = try buildRouteURL(
            coordinates: [userLocation.coordinates] + waypoints.map(\.coordinate),
            language: Self.languageTag(),
            vehicleHeading: heading
        )
        let response = try await fetchRouteResponse(url: url)
        return try response.ferrostarRoutes(
            origin: userLocation.coordinates,
            destinationWaypoints: waypoints
        )
    }

    private func buildRouteURL(
        coordinates: [GeographicCoordinate],
        language: String,
        vehicleHeading: Int? = nil
    ) throws -> URL {
        switch transport {
        case let .direct(endpoint, apiKey):
            return try Self.calculateRouteURL(
                endpoint: endpoint,
                apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines),
                coordinates: coordinates,
                language: language,
                vehicleHeading: vehicleHeading
            )
        case let .proxy(baseURL, _):
            return try Self.proxyDrivingRouteURL(
                baseURL: baseURL,
                coordinates: coordinates,
                language: language,
                vehicleHeading: vehicleHeading
            )
        }
    }

    static func proxyDrivingRouteURL(
        baseURL: URL,
        coordinates: [GeographicCoordinate],
        language: String,
        vehicleHeading: Int? = nil
    ) throws -> URL {
        guard coordinates.count >= 2 else {
            throw URLError(.badURL)
        }
        for coord in coordinates {
            guard coord.lat.isFinite,
                  coord.lng.isFinite,
                  (-90...90).contains(coord.lat),
                  (-180...180).contains(coord.lng) else {
                throw URLError(.badURL)
            }
        }
        let locations = coordinates
            .map { "\($0.lat),\($0.lng)" }
            .joined(separator: ":")
        let pathURL = baseURL.appending(path: "v1/route/driving")
        guard var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        var queryItems = [
            URLQueryItem(name: "locations", value: locations),
            URLQueryItem(name: "language", value: language),
        ]
        if let vehicleHeading, (0..<360).contains(vehicleHeading) {
            queryItems.append(URLQueryItem(name: "vehicleHeading", value: String(vehicleHeading)))
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        return url
    }

    // MARK: - URL & Language

    static func calculateRouteURL(
        endpoint: URL,
        apiKey: String,
        coordinates: [GeographicCoordinate],
        language: String,
        vehicleHeading: Int? = nil
    ) throws -> URL {
        guard coordinates.count >= 2 else {
            throw URLError(.badURL)
        }
        for coord in coordinates {
            guard coord.lat.isFinite,
                  coord.lng.isFinite,
                  (-90...90).contains(coord.lat),
                  (-180...180).contains(coord.lng) else {
                throw URLError(.badURL)
            }
        }
        let locations = coordinates
            .map { "\($0.lat),\($0.lng)" }
            .joined(separator: ":")
        let pathURL = endpoint.appending(path: "calculateRoute/\(locations)/json")
        guard var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        var queryItems = [
            URLQueryItem(name: "key", value: apiKey),
            URLQueryItem(name: "traffic", value: "true"),
            URLQueryItem(name: "routeType", value: "fastest"),
            URLQueryItem(name: "travelMode", value: "car"),
            URLQueryItem(name: "instructionsType", value: "text"),
            URLQueryItem(name: "language", value: language),
        ]
        if let vehicleHeading, (0..<360).contains(vehicleHeading) {
            queryItems.append(URLQueryItem(name: "vehicleHeading", value: String(vehicleHeading)))
        }
        components.queryItems = queryItems
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        return url
    }

    static func languageTag(for preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        NavigationModel.valhallaLanguage(for: preferredLanguages)
    }

    // MARK: - Helpers

    private func validateTransportAndAvailability() throws {
        switch transport {
        case .direct(_, let apiKey):
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw TomTomRoutingError.missingKey
            }
        case .proxy:
            break
        }
        try ensureAvailable()
    }

    private func ensureAvailable() throws {
        if let unavailableUntil {
            if unavailableUntil > .now {
                throw cooldownError ?? TomTomRoutingError.unauthorized
            }
            self.unavailableUntil = nil
            self.cooldownError = nil
        }
    }

    private func paceRequest() async throws {
        while let next = nextRequest, next > .now {
            try await Task.sleep(until: next, clock: .continuous)
        }
        try Task.checkCancellation()
    }

    private func fetchRouteResponse(url: URL, allowProxyRetry: Bool = true) async throws -> TomTomRouteResponse {
        try Task.checkCancellation()
        // Live traffic terms prohibit long-term local HTTP caching.
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")

        if case .proxy(_, let auth) = transport {
            do {
                let authHeader = try await auth.authorizationHeader(forceRefresh: !allowProxyRetry)
                request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            } catch ProxyAuthError.unauthorized, ProxyAuthError.unsupported {
                unavailableUntil = .now.advanced(by: unauthorizedCooldown)
                cooldownError = .unauthorized
                throw TomTomRoutingError.unauthorized
            }
        }

        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if case .proxy = transport,
           let http = response as? HTTPURLResponse,
           http.statusCode == 401,
           allowProxyRetry {
            return try await fetchRouteResponse(url: url, allowProxyRetry: false)
        }
        do {
            try TomTomRoutingError.validate(response)
        } catch TomTomRoutingError.unauthorized {
            unavailableUntil = .now.advanced(by: unauthorizedCooldown)
            cooldownError = .unauthorized
            throw TomTomRoutingError.unauthorized
        } catch TomTomRoutingError.rateLimited {
            unavailableUntil = .now.advanced(by: rateLimitCooldown)
            cooldownError = .rateLimited
            throw TomTomRoutingError.rateLimited
        }
        return try JSONDecoder().decode(TomTomRouteResponse.self, from: data)
    }

    private static func roundCoordinate(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }
}
