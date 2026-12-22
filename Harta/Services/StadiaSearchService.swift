import Foundation

actor StadiaSearchService: PlaceSearching {
    private let endpoint: URL
    private let apiKey: String
    private let session: URLSession
    private var cache: [URL: (date: Date, response: StadiaResponse)] = [:]

    init(endpoint: URL = AppConfiguration.searchEndpoint, apiKey: String = AppConfiguration.stadiaAPIKey,
         session: URLSession = .shared) {
        self.endpoint = endpoint; self.apiKey = apiKey; self.session = session
    }

    func search(query: String, latitude: Double?, longitude: Double?) async throws -> [Place] {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return [] }
        return try await fetch("search", items: searchItems(query, latitude, longitude)).places
    }

    func suggestions(query: String, latitude: Double?, longitude: Double?) async throws -> [PlaceSuggestion] {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).count >= 2 else { return [] }
        return try await fetch("autocomplete", items: searchItems(query, latitude, longitude)).suggestions
    }

    func resolve(_ suggestion: PlaceSuggestion) async throws -> Place {
        let response = try await fetch("place_details", items: [URLQueryItem(name: "ids", value: suggestion.id)])
        guard let place = response.places.first(where: { $0.id == suggestion.id }) else { throw URLError(.cannotParseResponse) }
        return place
    }

    func resolve(_ suggestions: [PlaceSuggestion]) async throws -> [Place] {
        var seen = Set<String>()
        let uniqueIDs = suggestions.map(\.id).filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !uniqueIDs.isEmpty else { return [] }
        let response = try await fetch("place_details", items: [URLQueryItem(name: "ids", value: uniqueIDs.joined(separator: ","))])
        let byID = Dictionary(response.places.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return uniqueIDs.compactMap { byID[$0] }
    }

    private func searchItems(_ query: String, _ latitude: Double?, _ longitude: Double?) throws -> [URLQueryItem] {
        guard (latitude == nil) == (longitude == nil) else { throw URLError(.badURL) }
        var items = [URLQueryItem(name: "text", value: query.trimmingCharacters(in: .whitespacesAndNewlines)),
                     URLQueryItem(name: "size", value: "8")]
        if let latitude, let longitude {
            guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
                throw URLError(.badURL)
            }
            let roundedLatitude = (latitude * 10_000).rounded() / 10_000
            let roundedLongitude = (longitude * 10_000).rounded() / 10_000
            items += [URLQueryItem(name: "focus.point.lat", value: String(roundedLatitude)),
                      URLQueryItem(name: "focus.point.lon", value: String(roundedLongitude))]
        }
        return items
    }

    private func fetch(_ path: String, items: [URLQueryItem]) async throws -> StadiaResponse {
        guard !apiKey.isEmpty else { throw StadiaServiceError.missingKey }
        guard var components = URLComponents(url: endpoint.appendingPathComponent(path), resolvingAgainstBaseURL: false) else {
            throw URLError(.badURL)
        }
        components.queryItems = items + [URLQueryItem(name: "lang", value: Locale.preferredLanguages.first ?? "en")]
        guard let url = components.url else { throw URLError(.badURL) }
        try Task.checkCancellation()
        let now = Date.now
        if let cached = cache[url], now.timeIntervalSince(cached.date) < 300 { return cached.response }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        try AppConfiguration.authenticate(&request, apiKey: apiKey)
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        try StadiaServiceError.validate(response)
        let decoded = try JSONDecoder().decode(StadiaResponse.self, from: data)
        let completedAt = Date.now
        cache = cache.filter { completedAt.timeIntervalSince($0.value.date) < 300 }
        if cache.count >= 30, let oldest = cache.min(by: { $0.value.date < $1.value.date })?.key { cache.removeValue(forKey: oldest) }
        cache[url] = (completedAt, decoded)
        return decoded
    }
}
