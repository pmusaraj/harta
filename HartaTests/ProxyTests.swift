import Foundation
import Testing
@testable import Harta

@Suite(.serialized)
struct ProxyTests {
    // MARK: - AppConfiguration URL Normalization

    @Test func normalizesProxyBaseURLs() {
        #expect(AppConfiguration.normalizedProxyBaseURL(from: "", allowLocalHTTP: false)?.absoluteString == nil)
        #expect(AppConfiguration.normalizedProxyBaseURL(from: "$(HARTA_PROXY_BASE_URL)", allowLocalHTTP: true) == nil)

        #expect(
            AppConfiguration.normalizedProxyBaseURL(from: "harta-proxy.example.workers.dev/", allowLocalHTTP: false)?.absoluteString
                == "https://harta-proxy.example.workers.dev"
        )
        #expect(
            AppConfiguration.normalizedProxyBaseURL(from: "https://harta-proxy.example.workers.dev///", allowLocalHTTP: false)?.absoluteString
                == "https://harta-proxy.example.workers.dev"
        )

        #expect(AppConfiguration.normalizedProxyBaseURL(from: "http://example.com", allowLocalHTTP: true) == nil)
        #expect(AppConfiguration.normalizedProxyBaseURL(from: "http://127.0.0.1:8787", allowLocalHTTP: false) == nil)
        #expect(
            AppConfiguration.normalizedProxyBaseURL(from: "http://127.0.0.1:8787/", allowLocalHTTP: true)?.absoluteString
                == "http://127.0.0.1:8787"
        )
        #expect(
            AppConfiguration.normalizedProxyBaseURL(from: "http://localhost:8787", allowLocalHTTP: true)?.absoluteString
                == "http://localhost:8787"
        )
    }

    // MARK: - ProxyAuthSession

    @Test(.timeLimit(.minutes(1))) func authSessionAttestsCachesAndReAttestsOn401() async throws {
        let suiteName = "ProxyAuthSessionTests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let attest = MockAppAttestProvider(isSupported: true)
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }

        nonisolated(unsafe) var issueCount = 0
        nonisolated(unsafe) var attestCalls = 0
        nonisolated(unsafe) var assertCalls = 0
        nonisolated(unsafe) var failNextAssert = false

        ProxyTestURLProtocol.reset { request in
            let path = request.url?.path ?? ""
            if path == "/v1/auth/challenge" {
                issueCount += 1
                return (200, #"{"challenge":"chal-\#(issueCount)","expiresIn":120}"#)
            }
            if path == "/v1/auth/attest" {
                attestCalls += 1
                return (200, #"{"token":"jwt-attest-\#(attestCalls)","expiresIn":1800}"#)
            }
            if path == "/v1/auth/assert" {
                assertCalls += 1
                if failNextAssert {
                    failNextAssert = false
                    return (401, #"{"error":"unknown_key"}"#)
                }
                return (200, #"{"token":"jwt-assert-\#(assertCalls)","expiresIn":1800}"#)
            }
            return (404, "{}")
        }

        let auth = ProxyAuthSession(
            baseURL: URL(string: "https://proxy.example")!,
            session: session,
            attestProvider: attest,
            devToken: "",
            userDefaultsSuiteName: suiteName
        )

        // Concurrent initial calls coalesce to a single challenge + attestation exchange
        let concurrentHeaders = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<5 {
                group.addTask {
                    try await auth.authorizationHeader()
                }
            }
            var results: [String] = []
            for try await header in group {
                results.append(header)
            }
            return results
        }
        #expect(concurrentHeaders == Array(repeating: "Bearer jwt-attest-1", count: 5))
        #expect(attestCalls == 1)
        #expect(assertCalls == 0)

        // Subsequent call returns cached JWT without hitting the network
        let cachedHeader = try await auth.authorizationHeader()
        #expect(cachedHeader == "Bearer jwt-attest-1")
        #expect(issueCount == 1)

        // Forced refresh uses assertion with stored keyId
        let refreshedHeader = try await auth.authorizationHeader(forceRefresh: true)
        #expect(refreshedHeader == "Bearer jwt-assert-1")
        #expect(assertCalls == 1)

        // If server rejects stored key (401), session clears keyId and re-attests cleanly
        failNextAssert = true
        let recoveredHeader = try await auth.authorizationHeader(forceRefresh: true)
        #expect(recoveredHeader == "Bearer jwt-attest-2")
        #expect(assertCalls == 2)
        #expect(attestCalls == 2)
    }

    @Test(.timeLimit(.minutes(1))) func authSessionFallsBackToDevTokenOnlyWhenUnsupported() async throws {
        let suiteName = "ProxyAuthSessionDevTests.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        ProxyTestURLProtocol.reset()

        let unsupportedWithDev = ProxyAuthSession(
            baseURL: URL(string: "https://127.0.0.1:8787")!,
            session: session,
            attestProvider: MockAppAttestProvider(isSupported: false),
            devToken: "dev-secret",
            userDefaultsSuiteName: suiteName
        )
        let header = try await unsupportedWithDev.authorizationHeader()
        #expect(header == "Bearer dev-secret")
        #expect(ProxyTestURLProtocol.recordedRequests().isEmpty)

        let unsupportedNoDev = ProxyAuthSession(
            baseURL: URL(string: "https://proxy.example")!,
            session: session,
            attestProvider: MockAppAttestProvider(isSupported: false),
            devToken: "",
            userDefaultsSuiteName: suiteName
        )
        await #expect(throws: ProxyAuthError.unsupported) {
            _ = try await unsupportedNoDev.authorizationHeader()
        }
    }

    // MARK: - Proxied EV & Routing Services

    @Test(.timeLimit(.minutes(1))) func evServiceProxiesRequestsRefreshes401AndPropagates429() async throws {
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let auth = RecordingProxyAuthorizer(tokens: ["Bearer token-1", "Bearer token-2"])

        nonisolated(unsafe) var firstNearbyAuth: String?
        ProxyTestURLProtocol.reset { request in
            let path = request.url?.path ?? ""
            let authHeader = request.value(forHTTPHeaderField: "Authorization")
            if path == "/v1/ev/nearby-search" {
                if firstNearbyAuth == nil {
                    firstNearbyAuth = authHeader
                    return (401, #"{"error":"unauthorized"}"#)
                }
                return (
                    200,
                    """
                    {
                      "results": [
                        {
                          "id": "st-1",
                          "dist": 55.0,
                          "poi": {"name": "Circuit Electrique", "brands": [{"name": "Circuit Electrique"}]},
                          "address": {"freeformAddress": "100 Rue Peel, Montreal"},
                          "position": {"lat": 45.5, "lon": -73.57},
                          "dataSources": {"chargingAvailability": {"id": "avail-9"}}
                        }
                      ]
                    }
                    """
                )
            }
            if path == "/v1/ev/availability" {
                return (
                    200,
                    """
                    {
                      "connectors": [
                        {"type": "IEC62196Type1CCS", "total": 2, "availability": {"current": {"available": 2, "occupied": 0, "reserved": 0, "unknown": 0, "outOfService": 0}}}
                      ]
                    }
                    """
                )
            }
            return (404, "{}")
        }

        let service = TomTomEVAvailabilityService(
            proxyBaseURL: URL(string: "https://proxy.example")!,
            auth: auth,
            session: session,
            batchDelay: .zero
        )

        let stations = try await service.nearbyChargers(latitude: 45.5, longitude: -73.57, radiusMeters: 5_000, limit: 6)
        #expect(stations.count == 1)
        #expect(stations[0].availableCount == 2)
        #expect(firstNearbyAuth == "Bearer token-1")

        let requests = ProxyTestURLProtocol.recordedRequests()
        #expect(requests.count == 3)
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer token-2")
        #expect(requests[1].url?.query?.contains("key=") == false)
        #expect(requests[2].url?.path == "/v1/ev/availability")
        #expect(requests[2].url?.query == "id=avail-9")

        // Rate limit (429) surfaces as EVAvailabilityError.rateLimited
        ProxyTestURLProtocol.reset { _ in (429, #"{"error":"rate_limited","reason":"daily_budget"}"#) }
        await #expect(throws: EVAvailabilityError.rateLimited) {
            _ = try await service.nearbyChargers(latitude: 45.5, longitude: -73.57, radiusMeters: 5_000, limit: 6)
        }
    }

    @Test(.timeLimit(.minutes(1))) func routingServiceProxiesDrivingRoutesRefreshes401AndFallsBackOn429() async throws {
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let auth = RecordingProxyAuthorizer(tokens: ["Bearer old-token", "Bearer fresh-token"])

        nonisolated(unsafe) var routeAttempt = 0
        ProxyTestURLProtocol.reset { _ in
            routeAttempt += 1
            if routeAttempt == 1 {
                return (401, #"{"error":"unauthorized"}"#)
            }
            if routeAttempt == 2 {
                return (
                    200,
                    """
                    {
                      "routes": [
                        {
                          "summary": {"lengthInMeters": 3200, "travelTimeInSeconds": 420, "trafficDelayInSeconds": 120},
                          "legs": [{"points": [{"latitude": 45.50, "longitude": -73.57}, {"latitude": 45.52, "longitude": -73.55}]}],
                          "guidance": {"instructions": [
                            {"routeOffsetInMeters": 0, "travelTimeInSeconds": 0, "point": {"latitude": 45.50, "longitude": -73.57}, "pointIndex": 0, "maneuver": "DEPART", "message": "Head north"},
                            {"routeOffsetInMeters": 3200, "travelTimeInSeconds": 420, "point": {"latitude": 45.52, "longitude": -73.55}, "pointIndex": 1, "maneuver": "ARRIVE", "message": "Arrive"}
                          ]}
                        }
                      ]
                    }
                    """
                )
            }
            return (429, #"{"error":"rate_limited"}"#)
        }

        let tomTom = TomTomRoutingService(
            proxyBaseURL: URL(string: "https://proxy.example")!,
            auth: auth,
            session: session,
            rateLimitCooldown: .seconds(60),
            minRequestInterval: .zero
        )
        let fallback = FallbackRouteService()
        let hybrid = HybridRoutingService(tomTom: tomTom, valhalla: fallback)

        let origin = Place(id: "o", name: "O", address: "", latitude: 45.50, longitude: -73.57)
        let dest = Place(id: "d", name: "D", address: "", latitude: 45.52, longitude: -73.55)
        let route = try await hybrid.route(from: origin, to: dest, mode: .driving)
        #expect(route.usesLiveTraffic)
        #expect(route.trafficDelayMinutes == 2)
        #expect(await fallback.callCount == 0)

        let recorded = ProxyTestURLProtocol.recordedRequests()
        #expect(recorded.count == 2)
        #expect(recorded[1].url?.path == "/v1/route/driving")
        #expect(recorded[1].url?.query?.contains("key=") == false)
        #expect(recorded[1].value(forHTTPHeaderField: "Authorization") == "Bearer fresh-token")

        // Next driving request to a new destination receives 429 and falls back seamlessly to Valhalla
        let dest2 = Place(id: "d2", name: "D2", address: "", latitude: 45.54, longitude: -73.53)
        let fallbackRoute = try await hybrid.route(from: origin, to: dest2, mode: .driving)
        #expect(!fallbackRoute.usesLiveTraffic)
        #expect(await fallback.callCount == 1)
    }

    private func makeTestSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProxyTestURLProtocol.self]
        return URLSession(configuration: config)
    }
}

private actor MockAppAttestProvider: AppAttestProviding {
    nonisolated let isSupported: Bool
    private var counter = 0

    init(isSupported: Bool) {
        self.isSupported = isSupported
    }

    func generateKey() async throws -> String {
        counter += 1
        return "key-\(counter)"
    }

    func attestKey(_ keyId: String, clientDataHash: Data) async throws -> Data {
        Data("attest:\(keyId):\(clientDataHash.count)".utf8)
    }

    func generateAssertion(_ keyId: String, clientDataHash: Data) async throws -> Data {
        Data("assert:\(keyId):\(clientDataHash.count)".utf8)
    }
}

private actor RecordingProxyAuthorizer: ProxyAuthorizing {
    private var tokens: [String]
    private var index = 0

    init(tokens: [String]) {
        self.tokens = tokens
    }

    func authorizationHeader(forceRefresh: Bool) async throws -> String {
        if forceRefresh, index + 1 < tokens.count {
            index += 1
        }
        return tokens[index]
    }
}

private actor FallbackRouteService: RouteProviding {
    private(set) var callCount = 0

    func route(from origin: Place, to destination: Place, mode: TravelMode) async throws -> MapRoute {
        callCount += 1
        return MapRoute(
            points: [
                MapRoute.Point(latitude: origin.latitude, longitude: origin.longitude),
                MapRoute.Point(latitude: destination.latitude, longitude: destination.longitude),
            ],
            steps: [],
            seconds: 500,
            kilometers: 3.2
        )
    }
}

private final class ProxyTestURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, String)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var requests: [URLRequest] = []

    static func reset(handler: Handler? = nil) {
        lock.withLock {
            self.handler = handler
            self.requests = []
        }
    }

    static func recordedRequests() -> [URLRequest] {
        lock.withLock { requests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (recordedHandler, responseStatus, responseBody): (Handler?, Int, String)
        recordedHandler = Self.lock.withLock {
            Self.requests.append(request)
            return Self.handler
        }

        if let recordedHandler {
            do {
                let (status, body) = try recordedHandler(request)
                responseStatus = status
                responseBody = body
            } catch {
                client?.urlProtocol(self, didFailWithError: error)
                return
            }
        } else {
            responseStatus = 200
            responseBody = "{}"
        }

        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: responseStatus, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
