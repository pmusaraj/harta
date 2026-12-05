import Foundation

actor ValhallaRoutingService: RouteProviding {
    private struct CacheKey: Hashable {
        let originLat: Double
        let originLon: Double
        let destLat: Double
        let destLon: Double
        let mode: TravelMode
        let language: String

        init(origin: Place, destination: Place, mode: TravelMode, language: String) {
            self.originLat = ValhallaRoutingService.roundCoordinate(origin.latitude)
            self.originLon = ValhallaRoutingService.roundCoordinate(origin.longitude)
            self.destLat = ValhallaRoutingService.roundCoordinate(destination.latitude)
            self.destLon = ValhallaRoutingService.roundCoordinate(destination.longitude)
            self.mode = mode
            self.language = language
        }
    }

    private let endpoint: URL
    private let apiKey: String
    private let session: URLSession
    private var nextRequest: ContinuousClock.Instant?
    private var cache: [CacheKey: (date: Date, route: MapRoute)] = [:]

    init(endpoint: URL = AppConfiguration.routingEndpoint, apiKey: String = AppConfiguration.stadiaAPIKey,
         session: URLSession = .shared) {
        self.endpoint = endpoint; self.apiKey = apiKey; self.session = session
    }

    func route(from origin: Place, to destination: Place, mode: TravelMode) async throws -> MapRoute {
        let language = Locale.preferredLanguages.first ?? "en-US"
        let key = CacheKey(origin: origin, destination: destination, mode: mode, language: language)
        if let cached = cache[key], Date.now.timeIntervalSince(cached.date) < 300 {
            return cached.route
        }
        while let next = nextRequest, next > .now {
            try await Task.sleep(until: next, clock: .continuous)
        }
        try Task.checkCancellation()
        if let cached = cache[key], Date.now.timeIntervalSince(cached.date) < 300 {
            return cached.route
        }
        nextRequest = .now.advanced(by: .seconds(1))

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        try AppConfiguration.authenticate(&request, apiKey: apiKey)
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AppConfiguration.clientID, forHTTPHeaderField: "X-Client-Id")
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "locations": [["lat": origin.latitude, "lon": origin.longitude],
                          ["lat": destination.latitude, "lon": destination.longitude]],
            "costing": mode.rawValue,
            "directions_options": ["units": "kilometers", "language": language]
        ])
        let (data, response) = try await session.data(for: request)
        try StadiaServiceError.validate(response)
        try Task.checkCancellation()
        let route = try JSONDecoder().decode(ValhallaResponse.self, from: data).route()
        let completedAt = Date.now
        cache = cache.filter { completedAt.timeIntervalSince($0.value.date) < 300 }
        if cache.count >= 15, let oldest = cache.min(by: { $0.value.date < $1.value.date })?.key {
            cache.removeValue(forKey: oldest)
        }
        cache[key] = (completedAt, route)
        return route
    }

    private static func roundCoordinate(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }
}
