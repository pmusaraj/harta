import CoreLocation
@preconcurrency import FerrostarCore
import FerrostarCoreFFI
import Foundation
import Testing
@testable import Harta

@Suite(.serialized)
struct TomTomRoutingTests {
    // MARK: - TomTomRouteResponse -> MapRoute

    @Test func decodesTomTomRouteAndTrafficMetadata() throws {
        let json = """
        {
          "routes": [
            {
              "summary": {
                "lengthInMeters": 4200,
                "travelTimeInSeconds": 780,
                "trafficDelayInSeconds": 240
              },
              "legs": [
                {
                  "points": [
                    {"latitude": 45.5000, "longitude": -73.5700},
                    {"latitude": 45.5050, "longitude": -73.5700},
                    {"latitude": 45.5100, "longitude": -73.5650},
                    {"latitude": 45.5150, "longitude": -73.5600}
                  ]
                }
              ],
              "guidance": {
                "instructions": [
                  {
                    "routeOffsetInMeters": 0,
                    "travelTimeInSeconds": 0,
                    "point": {"latitude": 45.5000, "longitude": -73.5700},
                    "pointIndex": 0,
                    "maneuver": "DEPART",
                    "street": "Rue Peel",
                    "message": "Head north on Rue Peel"
                  },
                  {
                    "routeOffsetInMeters": 1800,
                    "travelTimeInSeconds": 300,
                    "point": {"latitude": 45.5100, "longitude": -73.5650},
                    "pointIndex": 2,
                    "maneuver": "TURN_RIGHT",
                    "street": "Avenue des Pins",
                    "message": "Turn right onto Avenue des Pins"
                  },
                  {
                    "routeOffsetInMeters": 4200,
                    "travelTimeInSeconds": 780,
                    "point": {"latitude": 45.5150, "longitude": -73.5600},
                    "pointIndex": 3,
                    "maneuver": "ARRIVE",
                    "message": "You have arrived at your destination"
                  }
                ]
              }
            }
          ]
        }
        """

        let response = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(json.utf8))
        let route = try response.mapRoute()

        #expect(route.points.count == 4)
        #expect(route.seconds == 780)
        #expect(abs(route.kilometers - 4.2) < 0.001)
        #expect(route.usesLiveTraffic)
        #expect(route.trafficDelaySeconds == 240)
        #expect(route.trafficDelayMinutes == 4)
        #expect(route.trafficDelaySummary == "+4 min traffic")
        #expect(route.steps.count == 3)
        #expect(route.steps[0].start == 0)
        #expect(route.steps[0].end == 2)
        #expect(abs(route.steps[0].kilometers - 1.8) < 0.001)
        #expect(route.steps[0].instruction == "Head north on Rue Peel")
        #expect(route.steps[1].start == 2)
        #expect(route.steps[1].end == 3)
        #expect(abs(route.steps[1].kilometers - 2.4) < 0.001)
        #expect(route.steps[2].kilometers == 0)

        let zeroDelayJSON = json.replacingOccurrences(
            of: "\"trafficDelayInSeconds\": 240",
            with: "\"trafficDelayInSeconds\": 0"
        )
        let zeroDelayRoute = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(zeroDelayJSON.utf8)).mapRoute()
        #expect(zeroDelayRoute.usesLiveTraffic)
        #expect(zeroDelayRoute.trafficDelaySeconds == 0)
        #expect(zeroDelayRoute.trafficDelayMinutes == nil)
        #expect(zeroDelayRoute.trafficDelaySummary == nil)

        let subMinuteDelayJSON = json.replacingOccurrences(
            of: "\"trafficDelayInSeconds\": 240",
            with: "\"trafficDelayInSeconds\": 30"
        )
        let subMinuteRoute = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(subMinuteDelayJSON.utf8)).mapRoute()
        #expect(subMinuteRoute.usesLiveTraffic)
        #expect(subMinuteRoute.trafficDelayMinutes == nil)

        let missingDelayJSON = """
        {
          "routes": [
            {
              "summary": {
                "lengthInMeters": 4200,
                "travelTimeInSeconds": 780
              },
              "legs": [
                {
                  "points": [
                    {"latitude": 45.5000, "longitude": -73.5700},
                    {"latitude": 45.5150, "longitude": -73.5600}
                  ]
                }
              ]
            }
          ]
        }
        """
        let missingDelayRoute = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(missingDelayJSON.utf8)).mapRoute()
        #expect(!missingDelayRoute.usesLiveTraffic)
        #expect(missingDelayRoute.trafficDelaySeconds == nil)
        #expect(missingDelayRoute.trafficDelayMinutes == nil)
    }

    @Test(arguments: [
        "1e300",
        "-5",
        "5.5340232221128655e20"
    ])
    func rejectsUnsafeTomTomDurations(_ duration: String) throws {
        let json = """
        {
          "routes": [
            {
              "summary": {"lengthInMeters": 1000, "travelTimeInSeconds": \(duration)},
              "legs": [{"points": [{"latitude": 45.50, "longitude": -73.57}, {"latitude": 45.51, "longitude": -73.56}]}]
            }
          ]
        }
        """
        let response = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(json.utf8))
        #expect(throws: (any Error).self) { try response.mapRoute() }
    }

    @Test func rejectsInvalidCoordinatesAndNegativeOffsets() throws {
        let badLatJSON = """
        {
          "routes": [
            {
              "summary": {"lengthInMeters": 500, "travelTimeInSeconds": 60},
              "legs": [{"points": [{"latitude": 95.0, "longitude": -73.57}, {"latitude": 45.51, "longitude": -73.56}]}]
            }
          ]
        }
        """
        let badLat = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(badLatJSON.utf8))
        #expect(throws: (any Error).self) { try badLat.mapRoute() }

        let singlePointJSON = """
        {
          "routes": [
            {
              "summary": {"lengthInMeters": 500, "travelTimeInSeconds": 60},
              "legs": [{"points": [{"latitude": 45.50, "longitude": -73.57}]}]
            }
          ]
        }
        """
        let singlePoint = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(singlePointJSON.utf8))
        #expect(throws: (any Error).self) { try singlePoint.mapRoute() }

        let badDeltaJSON = """
        {
          "routes": [
            {
              "summary": {"lengthInMeters": 500, "travelTimeInSeconds": 60},
              "legs": [{"points": [{"latitude": 45.50, "longitude": -73.57}, {"latitude": 45.51, "longitude": -73.56}]}],
              "guidance": {
                "instructions": [
                  {"routeOffsetInMeters": 300, "maneuver": "DEPART"},
                  {"routeOffsetInMeters": 100, "maneuver": "ARRIVE"}
                ]
              }
            }
          ]
        }
        """
        let badDelta = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(badDeltaJSON.utf8))
        #expect(throws: (any Error).self) { try badDelta.mapRoute() }
    }

    // MARK: - TomTomRouteResponse -> Ferrostar

    @Test func convertsTomTomRouteToFerrostarRouteAndSynthesizesArrival() throws {
        // Note: omits explicit ARRIVE instruction to verify arrival synthesis and proportional durations when per-step times are omitted.
        let json = """
        {
          "routes": [
            {
              "summary": {
                "lengthInMeters": 1500,
                "travelTimeInSeconds": 300,
                "trafficDelayInSeconds": 90
              },
              "legs": [
                {
                  "points": [
                    {"latitude": 45.5000, "longitude": -73.5700},
                    {"latitude": 45.5025, "longitude": -73.5700},
                    {"latitude": 45.5045, "longitude": -73.5700},
                    {"latitude": 45.5045, "longitude": -73.5630},
                    {"latitude": 45.5045, "longitude": -73.5570}
                  ]
                }
              ],
              "guidance": {
                "instructions": [
                  {
                    "routeOffsetInMeters": 0,
                    "pointIndex": 0,
                    "maneuver": "DEPART",
                    "street": "Rue Saint-Jacques",
                    "drivingSide": "RIGHT",
                    "message": "Head north on Rue Saint-Jacques"
                  },
                  {
                    "routeOffsetInMeters": 500,
                    "pointIndex": 2,
                    "maneuver": "TURN_RIGHT",
                    "street": "Rue Notre-Dame",
                    "signpostText": "Centre-Ville",
                    "message": "Turn right onto Rue Notre-Dame",
                    "combinedMessage": "Turn right onto Rue Notre-Dame, then arrive at destination"
                  }
                ]
              }
            }
          ]
        }
        """

        let response = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(json.utf8))
        let origin = GeographicCoordinate(lat: 45.5000, lng: -73.5700)
        let destWaypoint = Waypoint(coordinate: GeographicCoordinate(lat: 45.5045, lng: -73.5570), kind: .break)
        let routes = try response.ferrostarRoutes(origin: origin, destinationWaypoints: [destWaypoint])

        let route = try #require(routes.first)
        #expect(route.waypoints.count == 2)
        #expect(route.waypoints[0].coordinate == origin)
        #expect(route.waypoints[1].coordinate == destWaypoint.coordinate)
        #expect(route.bbox.sw.lat <= route.bbox.ne.lat)
        #expect(route.bbox.sw.lng <= route.bbox.ne.lng)
        #expect(route.steps.count == 3)

        // Consecutive travel steps share boundary coordinates
        #expect(route.steps[0].geometry.last == route.steps[1].geometry.first)
        #expect(route.steps[1].geometry.last == route.steps[2].geometry.first)

        // Durations sum to totalSeconds when proportional fallback is used
        let totalStepDuration = route.steps.map(\.duration).reduce(0, +)
        #expect(abs(totalStepDuration - 300) < 0.01)

        // Step 0 visual & spoken instructions describe upcoming maneuver 1 (TURN_RIGHT onto Rue Notre-Dame)
        let step0Visual = try #require(route.steps[0].visualInstructions.first)
        #expect(step0Visual.primaryContent.text == "Rue Notre-Dame")
        #expect(step0Visual.primaryContent.maneuverType == .turn)
        #expect(step0Visual.primaryContent.maneuverModifier == .right)
        #expect(step0Visual.secondaryContent?.text == "Centre-Ville")
        #expect(step0Visual.triggerDistanceBeforeManeuver >= route.steps[0].distance)

        // Step 0 spoken instructions strictly descending with unique IDs
        let spoken0 = route.steps[0].spokenInstructions
        #expect(spoken0.count == 2)
        #expect(spoken0[0].triggerDistanceBeforeManeuver > spoken0[1].triggerDistanceBeforeManeuver)
        #expect(spoken0[0].utteranceId != spoken0[1].utteranceId)
        #expect(spoken0[1].text.contains("Turn right onto Rue Notre-Dame"))

        // Step 1 describes upcoming synthesized arrival
        let step1Visual = try #require(route.steps[1].visualInstructions.first)
        #expect(step1Visual.primaryContent.maneuverType == .arrive)

        // Terminal step 2 is 0 distance, 0 duration, arrive
        #expect(route.steps[2].distance == 0)
        #expect(route.steps[2].duration == 0)
        #expect(route.steps[2].geometry.count == 2)
        #expect(route.steps[2].visualInstructions.first?.primaryContent.maneuverType == .arrive)
    }

    @Test func mapsTomTomManeuversAndDrivingSides() {
        #expect(TomTomRouteResponse.RouteData.mapManeuver("DEPART") == (.depart, .straight))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("ARRIVE_LEFT") == (.arrive, .left))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("ARRIVE_RIGHT") == (.arrive, .right))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("TURN_LEFT") == (.turn, .left))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("TURN_RIGHT") == (.turn, .right))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("SHARP_LEFT") == (.turn, .sharpLeft))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("BEAR_RIGHT") == (.turn, .slightRight))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("KEEP_LEFT") == (.fork, .slightLeft))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("KEEP_RIGHT") == (.fork, .slightRight))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("ROUNDABOUT_RIGHT") == (.roundabout, .right))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("EXIT_ROUNDABOUT") == (.exitRoundabout, .straight))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("MOTORWAY_EXIT_RIGHT") == (.offRamp, .slightRight))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("TAKE_EXIT_LEFT") == (.offRamp, .slightLeft))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("MAKE_UTURN") == (.turn, .uTurn))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("ENTER_MOTORWAY") == (.onRamp, .straight))
        #expect(TomTomRouteResponse.RouteData.mapManeuver("FOLLOW") == (.continue, .straight))

        #expect(TomTomRouteResponse.RouteData.mapDrivingSide("LEFT") == .left)
        #expect(TomTomRouteResponse.RouteData.mapDrivingSide("RIGHT") == .right)
        #expect(TomTomRouteResponse.RouteData.mapDrivingSide(nil) == nil)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func ferrostarReplaysTomTomRouteAndTracksTrafficAdjustedDuration() async throws {
        // Two ~200m legs with intermediate points so distanceEntryAndExit (30m entry, 5m exit) triggers reliably.
        let json = """
        {
          "routes": [
            {
              "summary": {
                "lengthInMeters": 400,
                "travelTimeInSeconds": 420,
                "trafficDelayInSeconds": 180
              },
              "legs": [
                {
                  "points": [
                    {"latitude": 45.50000, "longitude": -73.57000},
                    {"latitude": 45.50090, "longitude": -73.57000},
                    {"latitude": 45.50165, "longitude": -73.57000},
                    {"latitude": 45.50180, "longitude": -73.57000},
                    {"latitude": 45.50180, "longitude": -73.56900},
                    {"latitude": 45.50180, "longitude": -73.56770},
                    {"latitude": 45.50180, "longitude": -73.56744}
                  ]
                }
              ],
              "guidance": {
                "instructions": [
                  {
                    "routeOffsetInMeters": 0,
                    "travelTimeInSeconds": 0,
                    "pointIndex": 0,
                    "maneuver": "DEPART",
                    "street": "Rue de la Gauchetiere",
                    "message": "Head north on Rue de la Gauchetiere"
                  },
                  {
                    "routeOffsetInMeters": 200,
                    "travelTimeInSeconds": 180,
                    "pointIndex": 3,
                    "maneuver": "TURN_RIGHT",
                    "street": "Boulevard Robert-Bourassa",
                    "message": "Turn right onto Boulevard Robert-Bourassa"
                  },
                  {
                    "routeOffsetInMeters": 400,
                    "travelTimeInSeconds": 420,
                    "pointIndex": 6,
                    "maneuver": "ARRIVE",
                    "message": "You have arrived at your destination"
                  }
                ]
              }
            }
          ]
        }
        """

        let response = try JSONDecoder().decode(TomTomRouteResponse.self, from: Data(json.utf8))
        let origin = GeographicCoordinate(lat: 45.50000, lng: -73.57000)
        let destination = Waypoint(coordinate: GeographicCoordinate(lat: 45.50180, lng: -73.56744), kind: .break)
        let route = try #require(response.ferrostarRoutes(origin: origin, destinationWaypoints: [destination]).first)

        let start = try #require(route.geometry.first)
        let location = SimulatedLocationProvider(location: fix(start))
        let core = try FerrostarCore(
            wellKnownRouteProvider: .valhalla(endpointUrl: "https://example.invalid/route", profile: "auto", optionsJson: nil),
            locationProvider: location,
            navigationControllerConfig: NavigationModel.configuration(mode: .driving),
            networkSession: NavigationTestNetwork(),
            spokenInstructionObserver: .initAVSpeechSynthesizer(isMuted: true)
        )

        try core.startNavigation(route: route, userLocation: fix(start))
        await drainMainQueue()

        #expect(core.state?.currentVisualInstruction?.primaryContent.text == "Boulevard Robert-Bourassa")
        #expect(core.state?.currentVisualInstruction?.primaryContent.maneuverModifier == .right)
        let initialDuration = try #require(core.state?.currentProgress?.durationRemaining)
        #expect(abs(initialDuration - 420) < 25)

        for coordinate in route.geometry {
            core.locationManager(location, didUpdateLocations: [fix(coordinate)])
            await drainMainQueue()
        }
        if let end = route.geometry.last {
            for _ in 0..<3 {
                core.locationManager(location, didUpdateLocations: [fix(end)])
                await drainMainQueue()
            }
        }

        if case .complete = core.state?.tripState {
            // Arrived as expected
        } else {
            let progressDuration = core.state?.currentProgress?.durationRemaining ?? .greatestFiniteMagnitude
            #expect(progressDuration < initialDuration)
            Issue.record("Expected arrival after following TomTom route geometry")
        }
        core.stopNavigation()
    }

    // MARK: - TomTomRoutingService

    @Test func constructsValidTomTomCalculateRouteURLs() throws {
        let url = try TomTomRoutingService.calculateRouteURL(
            endpoint: AppConfiguration.tomTomRoutingEndpoint,
            apiKey: "test-key",
            coordinates: [
                GeographicCoordinate(lat: 45.5019, lng: -73.5674),
                GeographicCoordinate(lat: 45.5200, lng: -73.5500)
            ],
            language: "fr-CA",
            vehicleHeading: 135
        )
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.path.contains("/routing/1/calculateRoute/45.5019,-73.5674:45.52,-73.55/json"))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["traffic"] == "true")
        #expect(items["routeType"] == "fastest")
        #expect(items["travelMode"] == "car")
        #expect(items["instructionsType"] == "text")
        #expect(items["language"] == "fr-CA")
        #expect(items["vehicleHeading"] == "135")
        #expect(items["key"] == "test-key")

        #expect(throws: (any Error).self) {
            _ = try TomTomRoutingService.calculateRouteURL(
                endpoint: AppConfiguration.tomTomRoutingEndpoint,
                apiKey: "test-key",
                coordinates: [GeographicCoordinate(lat: 45.5, lng: -73.5)],
                language: "en-US"
            )
        }
    }

    @Test(.timeLimit(.minutes(1))) func tomTomRoutingServiceCachesAndHonors403Cooldown() async throws {
        RoutingTestURLProtocol.reset { _ in
            (200, Self.sampleTomTomJSON)
        }
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }

        let service = TomTomRoutingService(
            apiKey: "tomtom-key",
            session: session,
            cacheTTL: 60,
            unauthorizedCooldown: .seconds(60),
            minRequestInterval: .zero
        )
        let origin = Place(id: "o", name: "O", address: "", latitude: 45.50001, longitude: -73.57001)
        let originJittered = Place(id: "o2", name: "O2", address: "", latitude: 45.50002, longitude: -73.57002)
        let dest = Place(id: "d", name: "D", address: "", latitude: 45.5200, longitude: -73.5500)

        let first = try await service.route(from: origin, to: dest, mode: .driving)
        let second = try await service.route(from: originJittered, to: dest, mode: .driving)
        #expect(first.trafficDelayMinutes == 4)
        #expect(second.trafficDelayMinutes == 4)
        #expect(RoutingTestURLProtocol.recordedRequests().count == 1)

        // Now verify HTTP 403 triggers cooldown without retrying
        RoutingTestURLProtocol.reset { _ in
            (403, #"{"detailedError":{"code":"Forbidden","message":"You are not allowed to access this endpoint"}}"#)
        }
        let dest2 = Place(id: "d2", name: "D2", address: "", latitude: 45.5300, longitude: -73.5400)
        #expect(await service.isConfigured)
        await #expect(throws: TomTomRoutingError.unauthorized) {
            _ = try await service.route(from: origin, to: dest2, mode: .driving)
        }
        #expect(!(await service.isConfigured))
        #expect(RoutingTestURLProtocol.recordedRequests().count == 1)

        // Second call during cooldown immediately throws without hitting network again
        let dest3 = Place(id: "d3", name: "D3", address: "", latitude: 45.5400, longitude: -73.5300)
        await #expect(throws: TomTomRoutingError.unauthorized) {
            _ = try await service.route(from: origin, to: dest3, mode: .driving)
        }
        #expect(RoutingTestURLProtocol.recordedRequests().count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func tomTomCancellationDoesNotTriggerCooldown() async {
        RoutingTestURLProtocol.reset { _ in
            throw URLError(.cancelled)
        }
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }

        let service = TomTomRoutingService(
            apiKey: "tomtom-key",
            session: session,
            minRequestInterval: .zero
        )
        let origin = Place(id: "o", name: "O", address: "", latitude: 45.50, longitude: -73.57)
        let dest = Place(id: "d", name: "D", address: "", latitude: 45.52, longitude: -73.55)

        await #expect(throws: (any Error).self) {
            _ = try await service.route(from: origin, to: dest, mode: .driving)
        }
        #expect(await service.isConfigured)
    }

    // MARK: - HybridRoutingService

    @Test(.timeLimit(.minutes(1))) func hybridRoutingUsesTomTomForDrivingAndFallsBackToValhalla() async throws {
        RoutingTestURLProtocol.reset { _ in (200, Self.sampleTomTomJSON) }
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }

        let origin = Place(id: "o", name: "O", address: "", latitude: 45.50, longitude: -73.57)
        let dest = Place(id: "d", name: "D", address: "", latitude: 45.52, longitude: -73.55)

        let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
        let fallback = RecordingValhallaRouteService()
        let hybrid = HybridRoutingService(tomTom: tomTom, valhalla: fallback)

        let drivingRoute = try await hybrid.route(from: origin, to: dest, mode: .driving)
        #expect(drivingRoute.usesLiveTraffic)
        #expect(drivingRoute.trafficDelayMinutes == 4)
        #expect(await fallback.callCount == 0)
        #expect(RoutingTestURLProtocol.recordedRequests().count == 1)

        // Walking & cycling go directly to Valhalla
        _ = try await hybrid.route(from: origin, to: dest, mode: .walking)
        _ = try await hybrid.route(from: origin, to: dest, mode: .cycling)
        #expect(await fallback.callCount == 2)
        #expect(RoutingTestURLProtocol.recordedRequests().count == 1)

        // Missing TomTom key falls back directly to Valhalla
        let unconfiguredTomTom = TomTomRoutingService(apiKey: "", session: session, minRequestInterval: .zero)
        let fallbackOnly = RecordingValhallaRouteService()
        let fallbackHybrid = HybridRoutingService(tomTom: unconfiguredTomTom, valhalla: fallbackOnly)
        let routeWithoutKey = try await fallbackHybrid.route(from: origin, to: dest, mode: .driving)
        #expect(!routeWithoutKey.usesLiveTraffic)
        #expect(await fallbackOnly.callCount == 1)
    }

    @Test(.timeLimit(.minutes(1))) func hybridRoutingFallsBackOn403_429AndNetworkErrorAndRethrowsCancellation() async throws {
        let origin = Place(id: "o", name: "O", address: "", latitude: 45.50, longitude: -73.57)
        let dest = Place(id: "d", name: "D", address: "", latitude: 45.52, longitude: -73.55)

        for status in [403, 429] {
            RoutingTestURLProtocol.reset { _ in (status, "{}") }
            let session = makeTestSession()
            defer { session.invalidateAndCancel() }
            let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
            let fallback = RecordingValhallaRouteService()
            let hybrid = HybridRoutingService(tomTom: tomTom, valhalla: fallback)
            let route = try await hybrid.route(from: origin, to: dest, mode: .driving)
            #expect(!route.usesLiveTraffic)
            #expect(await fallback.callCount == 1)
        }

        // Network failure falls back
        RoutingTestURLProtocol.reset { _ in throw URLError(.notConnectedToInternet) }
        do {
            let session = makeTestSession()
            defer { session.invalidateAndCancel() }
            let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
            let fallback = RecordingValhallaRouteService()
            let hybrid = HybridRoutingService(tomTom: tomTom, valhalla: fallback)
            let route = try await hybrid.route(from: origin, to: dest, mode: .driving)
            #expect(!route.usesLiveTraffic)
            #expect(await fallback.callCount == 1)
        }

        // Cancellation is rethrown without falling back
        RoutingTestURLProtocol.reset { _ in throw URLError(.cancelled) }
        do {
            let session = makeTestSession()
            defer { session.invalidateAndCancel() }
            let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
            let fallback = RecordingValhallaRouteService()
            let hybrid = HybridRoutingService(tomTom: tomTom, valhalla: fallback)
            await #expect(throws: (any Error).self) {
                _ = try await hybrid.route(from: origin, to: dest, mode: .driving)
            }
            #expect(await fallback.callCount == 0)
        }
    }

    // MARK: - TrafficNavigationRouteProvider

    @Test(.timeLimit(.minutes(1))) func trafficNavigationProviderUsesTomTomAndFallsBackToValhallaAdapter() async throws {
        let start = UserLocation(
            coordinates: GeographicCoordinate(lat: 43.6426, lng: -79.3871),
            horizontalAccuracy: 5,
            courseOverGround: CourseOverGround(degrees: 90, accuracy: nil),
            timestamp: Date(),
            speed: nil
        )
        let dest = [Waypoint(coordinate: GeographicCoordinate(lat: 43.6532, lng: -79.3832), kind: .break)]
        let valhallaAdapter = try RouteAdapter.fromWellKnownRouteProvider(
            wellKnownRouteProvider: .valhalla(endpointUrl: "https://example.invalid/route", profile: "auto", optionsJson: nil)
        )
        let fixtureURL = try #require(Bundle(for: TestResources.self).url(forResource: "navigation-route", withExtension: "json"))
        let fixtureData = try Data(contentsOf: fixtureURL)

        // 1. TomTom succeeds -> uses TomTom routes without hitting fallback network
        RoutingTestURLProtocol.reset { _ in (200, Self.sampleTomTomJSON) }
        do {
            let session = makeTestSession()
            defer { session.invalidateAndCancel() }
            let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
            let fallbackNetwork = RecordingURLRequestLoader(data: fixtureData)
            let provider = TrafficNavigationRouteProvider(
                tomTom: tomTom,
                valhallaAdapter: valhallaAdapter,
                networkSession: fallbackNetwork
            )
            let routes = try await provider.getRoutes(userLocation: start, waypoints: dest)
            #expect(routes.first?.distance == 4200)
            #expect(await fallbackNetwork.requestCount == 0)
        }

        // 2. TomTom returns 403 -> falls back cleanly to Valhalla adapter + network
        RoutingTestURLProtocol.reset { _ in (403, "{}") }
        do {
            let session = makeTestSession()
            defer { session.invalidateAndCancel() }
            let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
            let fallbackNetwork = RecordingURLRequestLoader(data: fixtureData)
            let provider = TrafficNavigationRouteProvider(
                tomTom: tomTom,
                valhallaAdapter: valhallaAdapter,
                networkSession: fallbackNetwork
            )
            let routes = try await provider.getRoutes(userLocation: start, waypoints: dest)
            #expect(!routes.isEmpty)
            #expect(await fallbackNetwork.requestCount == 1)
        }

        // 3. Cancelled request rethrows without falling back to Valhalla network
        RoutingTestURLProtocol.reset { _ in throw URLError(.cancelled) }
        do {
            let session = makeTestSession()
            defer { session.invalidateAndCancel() }
            let tomTom = TomTomRoutingService(apiKey: "key", session: session, minRequestInterval: .zero)
            let fallbackNetwork = RecordingURLRequestLoader(data: fixtureData)
            let provider = TrafficNavigationRouteProvider(
                tomTom: tomTom,
                valhallaAdapter: valhallaAdapter,
                networkSession: fallbackNetwork
            )
            await #expect(throws: (any Error).self) {
                _ = try await provider.getRoutes(userLocation: start, waypoints: dest)
            }
            #expect(await fallbackNetwork.requestCount == 0)
        }
    }

    // MARK: - CarPlay Traffic Formatting

    @Test func carPlayTripIncludesTrafficDelayOnlyWhenMeaningful() {
        let origin = Place(id: "o", name: "Origin", address: "", latitude: 45.5, longitude: -73.57)
        let destWithAddr = Place(id: "d1", name: "Cafe", address: "123 Rue Saint-Paul", latitude: 45.51, longitude: -73.56)
        let destNoAddr = Place(id: "d2", name: "Park", address: "", latitude: 45.52, longitude: -73.55)
        let pts = [MapRoute.Point(latitude: 45.5, longitude: -73.57), MapRoute.Point(latitude: 45.51, longitude: -73.56)]

        let delayedRoute = MapRoute(points: pts, steps: [], seconds: 780, kilometers: 4.2, trafficDelaySeconds: 240, usesLiveTraffic: true)
        let tripWithAddr = CarPlayNavigationFormatting.trip(from: origin, to: destWithAddr, route: delayedRoute)
        #expect(tripWithAddr.routeChoices.first?.additionalInformationVariants == ["+4 min traffic · 123 Rue Saint-Paul"])

        let tripNoAddr = CarPlayNavigationFormatting.trip(from: origin, to: destNoAddr, route: delayedRoute)
        #expect(tripNoAddr.routeChoices.first?.additionalInformationVariants == ["+4 min traffic"])

        let noDelayRoute = MapRoute(points: pts, steps: [], seconds: 540, kilometers: 4.2, trafficDelaySeconds: 20, usesLiveTraffic: true)
        let tripNoDelay = CarPlayNavigationFormatting.trip(from: origin, to: destWithAddr, route: noDelayRoute)
        #expect(tripNoDelay.routeChoices.first?.additionalInformationVariants == ["123 Rue Saint-Paul"])

        let tripNoDelayNoAddr = CarPlayNavigationFormatting.trip(from: origin, to: destNoAddr, route: noDelayRoute)
        #expect(tripNoDelayNoAddr.routeChoices.first?.additionalInformationVariants?.isEmpty ?? true)
    }

    // MARK: - Helpers

    private func makeTestSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RoutingTestURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    private func fix(_ coordinate: GeographicCoordinate) -> UserLocation {
        UserLocation(coordinates: coordinate, horizontalAccuracy: 5, courseOverGround: nil, timestamp: Date(), speed: nil)
    }

    @MainActor
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private static let sampleTomTomJSON = """
    {
      "routes": [
        {
          "summary": {
            "lengthInMeters": 4200,
            "travelTimeInSeconds": 780,
            "trafficDelayInSeconds": 240
          },
          "legs": [
            {
              "points": [
                {"latitude": 45.5000, "longitude": -73.5700},
                {"latitude": 45.5100, "longitude": -73.5650},
                {"latitude": 45.5200, "longitude": -73.5500}
              ]
            }
          ],
          "guidance": {
            "instructions": [
              {"routeOffsetInMeters": 0, "travelTimeInSeconds": 0, "pointIndex": 0, "maneuver": "DEPART", "message": "Head north"},
              {"routeOffsetInMeters": 2100, "travelTimeInSeconds": 390, "pointIndex": 1, "maneuver": "TURN_RIGHT", "street": "Main St", "message": "Turn right onto Main St"},
              {"routeOffsetInMeters": 4200, "travelTimeInSeconds": 780, "pointIndex": 2, "maneuver": "ARRIVE", "message": "Arrived"}
            ]
          }
        }
      ]
    }
    """
}

private actor RecordingValhallaRouteService: RouteProviding {
    private(set) var callCount = 0

    func route(from origin: Place, to destination: Place, mode: TravelMode) async throws -> MapRoute {
        callCount += 1
        return MapRoute(
            points: [
                .init(latitude: origin.latitude, longitude: origin.longitude),
                .init(latitude: destination.latitude, longitude: destination.longitude)
            ],
            steps: [],
            seconds: 540,
            kilometers: 4.0
        )
    }
}

private actor RecordingURLRequestLoader: URLRequestLoading, Sendable {
    private(set) var requestCount = 0
    private let data: Data

    init(data: Data) {
        self.data = data
    }

    func loadData(with urlRequest: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        let response = HTTPURLResponse(
            url: urlRequest.url ?? URL(string: "https://example.invalid")!,
            statusCode: 200,
            httpVersion: nil,
            headerFields: nil
        )!
        return (data, response)
    }
}

private final class RoutingTestURLProtocol: URLProtocol, @unchecked Sendable {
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
        let recordedHandler: Handler? = Self.lock.withLock {
            Self.requests.append(request)
            return Self.handler
        }

        let responseStatus: Int
        let responseBody: String
        if let recordedHandler {
            do {
                (responseStatus, responseBody) = try recordedHandler(request)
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
