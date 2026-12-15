import CoreLocation
import Foundation

/// Fetches EV charging station metadata and live connector availability from TomTom or Harta's proxy.
actor TomTomEVAvailabilityService: EVAvailabilityProviding {
    private enum Transport: Sendable {
        case direct(endpoint: URL, apiKey: String)
        case proxy(baseURL: URL, auth: any ProxyAuthorizing)
    }

    private let transport: Transport
    private let session: URLSession
    private let batchDelay: Duration

    init(
        session: URLSession = .shared,
        batchDelay: Duration = .milliseconds(1_050)
    ) {
        if let proxyBaseURL = AppConfiguration.proxyBaseURL {
            self.transport = .proxy(
                baseURL: proxyBaseURL,
                auth: ProxyAuthSession.shared(for: proxyBaseURL)
            )
        } else {
            self.transport = .direct(
                endpoint: AppConfiguration.tomTomSearchEndpoint,
                apiKey: AppConfiguration.tomTomAPIKey
            )
        }
        self.session = session
        self.batchDelay = batchDelay
    }

    init(
        endpoint: URL = AppConfiguration.tomTomSearchEndpoint,
        apiKey: String,
        session: URLSession = .shared,
        batchDelay: Duration = .milliseconds(1_050)
    ) {
        self.transport = .direct(endpoint: endpoint, apiKey: apiKey)
        self.session = session
        self.batchDelay = batchDelay
    }

    init(
        proxyBaseURL: URL,
        auth: any ProxyAuthorizing,
        session: URLSession = .shared,
        batchDelay: Duration = .zero
    ) {
        self.transport = .proxy(baseURL: proxyBaseURL, auth: auth)
        self.session = session
        self.batchDelay = batchDelay
    }

    func availability(near latitude: Double, longitude: Double, name: String?) async throws -> EVStationAvailability? {
        try validateTransport()
        try Self.validateCoordinate(latitude: latitude, longitude: longitude)

        let url = try Self.nearbySearchURL(
            transport: transport,
            latitude: Self.roundCoordinate(latitude, factor: 100_000),
            longitude: Self.roundCoordinate(longitude, factor: 100_000),
            radiusMeters: 200,
            limit: 5
        )
        let data = try await Self.fetchData(url: url, transport: transport, session: session)
        let nearby = try JSONDecoder().decode(TomTomNearbyEVResponse.self, from: data)

        guard let match = Self.bestMatch(in: nearby.results, latitude: latitude, longitude: longitude, name: name) else {
            return nil
        }

        return try await Self.resolveStationAvailability(
            from: match,
            transport: transport,
            session: session,
            propagateAuthErrors: true
        )
    }

    func nearbyChargers(
        latitude: Double,
        longitude: Double,
        radiusMeters: Int = 5_000,
        limit: Int = 6
    ) async throws -> [EVStationAvailability] {
        try validateTransport()
        try Self.validateCoordinate(latitude: latitude, longitude: longitude)

        let clampedRadius = max(100, min(radiusMeters, 50_000))
        let clampedLimit = max(1, min(limit, 20))
        let url = try Self.nearbySearchURL(
            transport: transport,
            latitude: Self.roundCoordinate(latitude, factor: 10_000),
            longitude: Self.roundCoordinate(longitude, factor: 10_000),
            radiusMeters: clampedRadius,
            limit: clampedLimit
        )
        let data = try await Self.fetchData(url: url, transport: transport, session: session)
        let nearby = try JSONDecoder().decode(TomTomNearbyEVResponse.self, from: data)
        let candidates = nearby.results.filter { $0.resolvedPosition != nil }
        guard !candidates.isEmpty else { return [] }

        let capturedTransport = transport
        let capturedSession = session
        let clock = ContinuousClock()
        let batchSize = 4
        var indexedStations: [(Int, EVStationAvailability)] = []

        for batchStart in stride(from: 0, to: candidates.count, by: batchSize) {
            try Task.checkCancellation()
            let batchEnd = min(batchStart + batchSize, candidates.count)
            let batchStarted = clock.now

            let batchResults: [(Int, EVStationAvailability)] = await withTaskGroup(
                of: (Int, EVStationAvailability?).self
            ) { group in
                for index in batchStart..<batchEnd {
                    let result = candidates[index]
                    group.addTask {
                        guard !Task.isCancelled else { return (index, nil) }
                        let station = try? await Self.resolveStationAvailability(
                            from: result,
                            transport: capturedTransport,
                            session: capturedSession,
                            propagateAuthErrors: false
                        )
                        return (index, station)
                    }
                }

                var collected: [(Int, EVStationAvailability)] = []
                for await (index, station) in group {
                    if let station {
                        collected.append((index, station))
                    }
                }
                return collected
            }

            indexedStations.append(contentsOf: batchResults)

            // Pace batches below TomTom's 5 QPS free-tier ceiling when fetching multiple chunks.
            if (batchEnd < candidates.count) && (batchDelay > .zero) {
                let elapsed = clock.now - batchStarted
                if elapsed < batchDelay {
                    try await Task.sleep(for: batchDelay - elapsed)
                }
            }
        }

        try Task.checkCancellation()
        return indexedStations.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: - Helpers

    private static func resolveStationAvailability(
        from result: TomTomNearbyEVResponse.Result,
        transport: Transport,
        session: URLSession,
        propagateAuthErrors: Bool
    ) async throws -> EVStationAvailability? {
        if let availabilityID = result.availabilityID {
            do {
                let availabilityURL = try chargingAvailabilityURL(
                    transport: transport,
                    availabilityID: availabilityID
                )
                let availabilityData = try await fetchData(url: availabilityURL, transport: transport, session: session)
                let live = try JSONDecoder().decode(TomTomChargingAvailabilityResponse.self, from: availabilityData)
                let staticConnectors = result.resolvedChargingPark?.connectors ?? []
                let connectors = live.toConnectorStatuses(staticConnectors: staticConnectors)
                return makeStationAvailability(
                    from: result,
                    connectors: connectors,
                    hasLiveStatus: true,
                    updatedAt: .now
                )
            } catch let error as EVAvailabilityError {
                if propagateAuthErrors, error == .unauthorized || error == .rateLimited {
                    throw error
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Fall back to static connector metadata when live status endpoint fails transiently.
            }
        }

        return makeStaticStationAvailability(from: result, updatedAt: .now)
    }

    private func validateTransport() throws {
        switch transport {
        case .direct(_, let apiKey):
            guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw EVAvailabilityError.missingKey
            }
        case .proxy:
            return
        }
    }

    private static func validateCoordinate(latitude: Double, longitude: Double) throws {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw URLError(.badURL)
        }
    }

    private static func roundCoordinate(_ value: Double, factor: Double) -> Double {
        (value * factor).rounded() / factor
    }

    private static func nearbySearchURL(
        transport: Transport,
        latitude: Double,
        longitude: Double,
        radiusMeters: Int,
        limit: Int
    ) throws -> URL {
        switch transport {
        case let .direct(endpoint, apiKey):
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let pathURL = endpoint.appending(path: "nearbySearch/.json")
            guard var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false) else {
                throw URLError(.badURL)
            }
            components.queryItems = [
                URLQueryItem(name: "key", value: trimmedKey),
                URLQueryItem(name: "lat", value: String(latitude)),
                URLQueryItem(name: "lon", value: String(longitude)),
                URLQueryItem(name: "radius", value: String(radiusMeters)),
                URLQueryItem(name: "limit", value: String(limit)),
                URLQueryItem(name: "categorySet", value: "7309"),
            ]
            guard let url = components.url else { throw URLError(.badURL) }
            return url
        case let .proxy(baseURL, _):
            let pathURL = baseURL.appending(path: "v1/ev/nearby-search")
            guard var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false) else {
                throw URLError(.badURL)
            }
            components.queryItems = [
                URLQueryItem(name: "lat", value: String(latitude)),
                URLQueryItem(name: "lon", value: String(longitude)),
                URLQueryItem(name: "radius", value: String(radiusMeters)),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
            guard let url = components.url else { throw URLError(.badURL) }
            return url
        }
    }

    private static func chargingAvailabilityURL(
        transport: Transport,
        availabilityID: String
    ) throws -> URL {
        switch transport {
        case let .direct(endpoint, apiKey):
            let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let pathURL = endpoint.appending(path: "chargingAvailability.json")
            guard var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false) else {
                throw URLError(.badURL)
            }
            components.queryItems = [
                URLQueryItem(name: "key", value: trimmedKey),
                URLQueryItem(name: "chargingAvailability", value: availabilityID),
            ]
            guard let url = components.url else { throw URLError(.badURL) }
            return url
        case let .proxy(baseURL, _):
            let pathURL = baseURL.appending(path: "v1/ev/availability")
            guard var components = URLComponents(url: pathURL, resolvingAgainstBaseURL: false) else {
                throw URLError(.badURL)
            }
            components.queryItems = [
                URLQueryItem(name: "id", value: availabilityID),
            ]
            guard let url = components.url else { throw URLError(.badURL) }
            return url
        }
    }

    private static func fetchData(url: URL, transport: Transport, session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        switch transport {
        case .direct:
            // Live availability terms prohibit long-term local HTTP caching.
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
            request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            try Task.checkCancellation()
            try EVAvailabilityError.validate(response)
            return data
        case .proxy(_, let auth):
            return try await fetchProxiedData(url: url, auth: auth, session: session, allowRetry: true)
        }
    }

    private static func fetchProxiedData(
        url: URL,
        auth: any ProxyAuthorizing,
        session: URLSession,
        allowRetry: Bool
    ) async throws -> Data {
        let authHeader: String
        do {
            authHeader = try await auth.authorizationHeader(forceRefresh: !allowRetry)
        } catch ProxyAuthError.unauthorized, ProxyAuthError.unsupported {
            throw EVAvailabilityError.unauthorized
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        if let http = response as? HTTPURLResponse, http.statusCode == 401, allowRetry {
            return try await fetchProxiedData(url: url, auth: auth, session: session, allowRetry: false)
        }
        try EVAvailabilityError.validate(response)
        return data
    }

    private static func bestMatch(
        in results: [TomTomNearbyEVResponse.Result],
        latitude: Double,
        longitude: Double,
        name: String?
    ) -> TomTomNearbyEVResponse.Result? {
        let candidates = results.filter { $0.resolvedPosition != nil }
        guard !candidates.isEmpty else { return nil }

        let origin = CLLocation(latitude: latitude, longitude: longitude)
        let targetTokens = meaningfulNameTokens(name)

        return candidates.min { lhs, rhs in
            score(result: lhs, origin: origin, targetTokens: targetTokens) <
                score(result: rhs, origin: origin, targetTokens: targetTokens)
        }
    }

    private static func score(
        result: TomTomNearbyEVResponse.Result,
        origin: CLLocation,
        targetTokens: Set<String>
    ) -> Double {
        let distance: Double
        if let dist = result.resolvedDistance {
            distance = dist
        } else if let position = result.resolvedPosition {
            distance = origin.distance(from: CLLocation(latitude: position.lat, longitude: position.lon))
        } else {
            distance = .greatestFiniteMagnitude
        }

        var penalty = distance
        if result.availabilityID == nil {
            penalty += 25
        }
        if !targetTokens.isEmpty {
            let candidateName = [result.poi?.name, result.poi?.brands?.first?.name]
                .compactMap { $0 }
                .joined(separator: " ")
            let candidateTokens = meaningfulNameTokens(candidateName)
            if !candidateTokens.isDisjoint(with: targetTokens) {
                penalty -= 40
            }
        }
        return penalty
    }

    private static func meaningfulNameTokens(_ value: String?) -> Set<String> {
        guard let value else { return [] }
        let ignored: Set<String> = ["ev", "charger", "charging", "station", "stations", "the", "and"]
        let tokens = value
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !ignored.contains($0) }
        return Set(tokens)
    }

    private static func makeStaticStationAvailability(
        from result: TomTomNearbyEVResponse.Result,
        updatedAt: Date
    ) -> EVStationAvailability? {
        let staticConnectors = (result.resolvedChargingPark?.connectors ?? []).enumerated().map { index, connector in
            let type = connector.connectorType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown"
            let count = max(0, connector.count ?? 0)
            return EVConnectorStatus(
                id: "static-\(type)-\(index)",
                type: type,
                powerKW: connector.ratedPowerKW,
                available: 0,
                occupied: 0,
                reserved: 0,
                outOfService: 0,
                unknown: count,
                total: count
            )
        }
        return makeStationAvailability(
            from: result,
            connectors: staticConnectors,
            hasLiveStatus: false,
            updatedAt: updatedAt
        )
    }

    private static func makeStationAvailability(
        from result: TomTomNearbyEVResponse.Result,
        connectors: [EVConnectorStatus],
        hasLiveStatus: Bool,
        updatedAt: Date
    ) -> EVStationAvailability? {
        guard let position = result.resolvedPosition else { return nil }

        let brand = result.poi?.brands?
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        let rawName = result.poi?.name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let stationName: String
        if let rawName, !rawName.isEmpty {
            stationName = rawName
        } else if let brand {
            stationName = "\(brand) Charging Station"
        } else {
            stationName = "EV Charging Station"
        }

        let rawID = result.id ?? result.availabilityID ?? "\(position.lat),\(position.lon)"
        let placeID = "tomtom-ev:\(rawID)"
        let place = Place(
            id: placeID,
            name: stationName,
            address: result.resolvedAddress,
            latitude: position.lat,
            longitude: position.lon
        )

        return EVStationAvailability(
            id: placeID,
            place: place,
            networkName: brand,
            distanceMeters: result.resolvedDistance,
            connectors: connectors,
            updatedAt: updatedAt,
            hasLiveStatus: hasLiveStatus
        )
    }
}
