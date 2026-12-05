import Foundation
import Testing
@testable import Harta

@MainActor
struct DirectionsTests {
    @Test(arguments: ["1e300", "-1", "5.5340232221128655e20"])
    func rejectsUnsafeRouteDurations(_ duration: String) throws {
        let json = """
        {"trip":{"status":0,"summary":{"time":\(duration),"length":1},"legs":[{"shape":"_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI","maneuvers":[]}]}}
        """
        let response = try JSONDecoder().decode(ValhallaResponse.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try response.route() }
    }

    @Test(arguments: ["1e300", "-1", "9223372036854776"])
    func rejectsUnsafeManeuverDistances(_ distance: String) throws {
        let json = """
        {"trip":{"status":0,"summary":{"time":60,"length":1},"legs":[{"shape":"_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI","maneuvers":[{"instruction":"Go","length":\(distance),"begin_shape_index":0,"end_shape_index":2}]}]}}
        """
        let response = try JSONDecoder().decode(ValhallaResponse.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try response.route() }
    }

    @Test func decodesPolyline6AndRejectsTruncation() throws {
        let points = try ValhallaResponse.decodePolyline("_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI")
        #expect(points.count == 3)
        #expect(abs(points[0].latitude - 38.5) < 0.000001)
        #expect(abs(points[2].longitude + 126.453) < 0.000001)
        #expect(throws: (any Error).self) { try ValhallaResponse.decodePolyline("_izlhA~") }
    }
    @Test func validatesStepIndicesAndSummary() throws {
        let json = #"{"trip":{"status":0,"summary":{"time":123,"length":1.5},"legs":[{"shape":"_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI","maneuvers":[{"instruction":"Go north","length":1.5,"begin_shape_index":0,"end_shape_index":2}]}]}}"#
        let response = try JSONDecoder().decode(ValhallaResponse.self, from: Data(json.utf8))
        let route = try response.route()
        #expect(route.seconds == 123)
        #expect(route.steps.first?.end == 2)
        let invalid = json.replacingOccurrences(of: "\"end_shape_index\":2", with: "\"end_shape_index\":3")
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(ValhallaResponse.self, from: Data(invalid.utf8)).route()
        }
    }
    @Test(.timeLimit(.minutes(1))) func discardsCanceledRoute() async {
        let service = ControlledRouteService()
        let model = DirectionsModel(service: service)
        let place = Place(id: "test", name: "Test", address: "", latitude: 43, longitude: -79)
        model.origin = place
        let task = model.calculate(to: place)
        while !(await service.hasPendingRequest) { await Task.yield() }
        model.clear()
        await service.finish()
        await task?.value
        #expect(model.route == nil)
        #expect(!model.isLoading)
    }
    @Test(.timeLimit(.minutes(1))) func publishesRouteAndClearsSelectedStep() async {
        let service = ControlledRouteService()
        let model = DirectionsModel(service: service)
        let place = Place(id: "test", name: "Test", address: "", latitude: 43, longitude: -79)
        model.origin = place
        let task = model.calculate(to: place)
        while !(await service.hasPendingRequest) { await Task.yield() }
        await service.finish()
        await task?.value
        #expect(model.route?.kilometers == 1)
        #expect(!model.isLoading)
        model.select(model.route?.steps.first)
        model.clear()
        #expect(model.selectedStep == nil)
    }

    @Test(.timeLimit(.minutes(1))) func valhallaCachesIdenticalRoutesAndSkipsCancelledDelays() async throws {
        RouteTestURLProtocol.requests = []
        RouteTestURLProtocol.body = #"{"trip":{"status":0,"summary":{"time":120,"length":1.0},"legs":[{"shape":"_izlhA~rlgdF_{geC~ywl@_kwzCn`{nI","maneuvers":[{"instruction":"Go north","length":1.0,"begin_shape_index":0,"end_shape_index":2}]}]}}"#
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RouteTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = ValhallaRoutingService(apiKey: "test-key", session: session)

        let origin = Place(id: "o", name: "Origin", address: "", latitude: 38.50001, longitude: -120.20001)
        let originJittered = Place(id: "o2", name: "Origin", address: "", latitude: 38.50002, longitude: -120.20002)
        let destination = Place(id: "d", name: "Dest", address: "", latitude: 40.7, longitude: -120.95)

        let first = try await service.route(from: origin, to: destination, mode: .walking)
        let second = try await service.route(from: originJittered, to: destination, mode: .walking)
        #expect(first.kilometers == second.kilometers)
        #expect(RouteTestURLProtocol.requests.count == 1)

        // Cancelled queued requests must not push back subsequent requests.
        let cancelledTasks = (0..<5).map { index in
            Task {
                try await service.route(
                    from: origin,
                    to: Place(id: "c-\(index)", name: "Cancel", address: "", latitude: 41.0 + Double(index) * 0.01, longitude: -121.0),
                    mode: .walking
                )
            }
        }
        for task in cancelledTasks { task.cancel() }
        for task in cancelledTasks { _ = try? await task.value }

        let start = ContinuousClock.now
        _ = try await service.route(
            from: origin,
            to: Place(id: "final", name: "Final", address: "", latitude: 42.0, longitude: -122.0),
            mode: .walking
        )
        let elapsed = start.duration(to: .now)
        #expect(elapsed < .seconds(2.5))
        #expect(RouteTestURLProtocol.requests.count == 2)
    }
}

private final class RouteTestURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var requests: [URLRequest] = []
    nonisolated(unsafe) static var body = "{}"
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
