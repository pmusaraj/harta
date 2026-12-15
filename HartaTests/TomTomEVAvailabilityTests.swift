import CoreLocation
import Foundation
import Testing
@testable import Harta

@Suite(.serialized)
struct TomTomEVAvailabilityTests {
    // MARK: - DTO Decoding & Normalization

    @Test func decodesTomTomNearbyVariants() throws {
        let json = """
        {
          "results": [
            {
              "id": "station-1",
              "dist": 42.5,
              "poi": {
                "name": "Ionity Station",
                "brands": [{"name": "Ionity"}]
              },
              "address": {"freeformAddress": "A10 Service Area, Paris"},
              "position": {"lat": 48.8566, "lon": 2.3522},
              "chargingPark": {
                "connectors": [
                  {"connectorType": "IEC62196Type2CCS", "ratedPowerKW": 350, "count": 6}
                ]
              },
              "dataSources": {
                "chargingAvailability": {"id": "avail-1"}
              }
            },
            {
              "id": "station-2",
              "distance": 110.0,
              "poi": {
                "name": "Fastned Charger",
                "brands": ["Fastned"],
                "address": {"freeformAddress": "Damrak 1, Amsterdam"},
                "position": {"lat": 52.3702, "lon": 4.8952}
              }
            }
          ]
        }
        """

        let decoded = try JSONDecoder().decode(TomTomNearbyEVResponse.self, from: Data(json.utf8))
        #expect(decoded.results.count == 2)

        let first = decoded.results[0]
        #expect(first.resolvedDistance == 42.5)
        #expect(first.poi?.brands?.first?.name == "Ionity")
        #expect(first.resolvedAddress == "A10 Service Area, Paris")
        #expect(first.resolvedPosition?.lat == 48.8566)
        #expect(first.availabilityID == "avail-1")
        #expect(first.resolvedChargingPark?.connectors?.first?.ratedPowerKW == 350)

        let second = decoded.results[1]
        #expect(second.resolvedDistance == 110.0)
        #expect(second.poi?.brands?.first?.name == "Fastned")
        #expect(second.resolvedAddress == "Damrak 1, Amsterdam")
        #expect(second.resolvedPosition?.lon == 4.8952)
        #expect(second.availabilityID == nil)
    }

    @Test func mapsConnectorAvailabilityPerPowerLevelAndCurrentFallback() throws {
        let json = """
        {
          "chargingAvailability": "avail-1",
          "connectors": [
            {
              "type": "IEC62196Type2CCS",
              "total": 6,
              "availability": {
                "perPowerLevel": [
                  {"powerKW": 150, "available": 2, "occupied": 2, "reserved": 0, "unknown": 0, "outOfService": 0},
                  {"powerKW": 350, "available": 1, "occupied": 0, "reserved": 1, "unknown": 0, "outOfService": 0}
                ]
              }
            },
            {
              "type": "IEC62196Type2Outlet",
              "total": 4,
              "availability": {
                "current": {"available": 3, "occupied": 1, "reserved": 0, "unknown": 0, "outOfService": 0}
              }
            }
          ]
        }
        """

        let response = try JSONDecoder().decode(TomTomChargingAvailabilityResponse.self, from: Data(json.utf8))
        let staticConnectors = [
            TomTomNearbyEVResponse.Connector(connectorType: "IEC62196Type2Outlet", ratedPowerKW: 22, count: 4)
        ]
        let statuses = response.toConnectorStatuses(staticConnectors: staticConnectors)

        #expect(statuses.count == 3)
        #expect(statuses[0].displayType == "CCS2")
        #expect(statuses[0].powerLabel == "150 kW")
        #expect(statuses[0].available == 2)
        #expect(statuses[0].total == 4)

        #expect(statuses[1].displayType == "CCS2")
        #expect(statuses[1].powerLabel == "350 kW")
        #expect(statuses[1].available == 1)
        #expect(statuses[1].reserved == 1)
        #expect(statuses[1].total == 2)

        #expect(statuses[2].displayType == "Type 2")
        #expect(statuses[2].powerLabel == "22 kW")
        #expect(statuses[2].available == 3)
        #expect(statuses[2].total == 4)
    }

    @Test func normalizesConnectorDisplayNames() {
        #expect(EVConnectorStatus.displayName(for: "IEC62196Type2CCS") == "CCS2")
        #expect(EVConnectorStatus.displayName(for: "IEC62196Type1CCS") == "CCS1")
        #expect(EVConnectorStatus.displayName(for: "IEC62196Type2CableAttached") == "Type 2")
        #expect(EVConnectorStatus.displayName(for: "Chademo") == "CHAdeMO")
        #expect(EVConnectorStatus.displayName(for: "Tesla") == "NACS / Tesla")
        #expect(EVConnectorStatus.displayName(for: "DomesticF") == "Domestic outlet")
    }

    @Test func detectsEVChargerPlacesSafely() {
        let tomtomPlace = Place(id: "tomtom-ev:123", name: "Hub", address: "", latitude: 48.8, longitude: 2.3)
        let overlayPlace = Place(id: "overlay:48.8000:2.3000:Charging Station", name: "Charging Station", address: "", latitude: 48.8, longitude: 2.3)
        let fallbackOverlay = Place(id: "overlay:48.8000:2.3000:EV charger", name: "EV charger", address: "", latitude: 48.8, longitude: 2.3)
        let namedSearchPlace = Place(id: "osm:99", name: "Tesla Supercharger", address: "", latitude: 45.5, longitude: -73.5)
        let toiletsOverlay = Place(id: "overlay:48.8000:2.3000:toilets", name: "Public Toilet", address: "", latitude: 48.8, longitude: 2.3)
        let cafe = Place(id: "osm:42", name: "Cafe Olimpico", address: "", latitude: 45.5, longitude: -73.5)

        #expect(tomtomPlace.isEVCharger)
        #expect(overlayPlace.isEVCharger)
        #expect(fallbackOverlay.isEVCharger)
        #expect(namedSearchPlace.isEVCharger)
        #expect(!toiletsOverlay.isEVCharger)
        #expect(!cafe.isEVCharger)
    }

    // MARK: - Service Behavior

    @Test func missingAPIKeyFailsWithoutNetwork() async {
        TomTomTestURLProtocol.reset()
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }

        let service = TomTomEVAvailabilityService(apiKey: "", session: session)

        await #expect(throws: EVAvailabilityError.missingKey) {
            try await service.availability(near: 48.8566, longitude: 2.3522, name: "Ionity")
        }
        await #expect(throws: EVAvailabilityError.missingKey) {
            try await service.nearbyChargers(latitude: 48.8566, longitude: 2.3522)
        }
        #expect(TomTomTestURLProtocol.recordedRequests().isEmpty)
    }

    @Test func availabilityMatchesStationAndFetchesLiveStatusWithoutCaching() async throws {
        TomTomTestURLProtocol.reset { request in
            let url = try #require(request.url)
            if url.path.contains("nearbySearch") {
                let body = """
                {
                  "results": [
                    {
                      "id": "other-charger",
                      "dist": 25.0,
                      "poi": {"name": "Parking Outlet", "brands": ["ParkCo"]},
                      "position": {"lat": 48.8565, "lon": 2.3520},
                      "dataSources": {"chargingAvailability": {"id": "avail-other"}}
                    },
                    {
                      "id": "ionity-charger",
                      "dist": 45.0,
                      "poi": {"name": "Ionity Highway Hub", "brands": [{"name": "Ionity"}]},
                      "address": {"freeformAddress": "Rue de Rivoli 10, Paris"},
                      "position": {"lat": 48.8566, "lon": 2.3522},
                      "dataSources": {"chargingAvailability": {"id": "avail-ionity"}}
                    }
                  ]
                }
                """
                return (200, body)
            }
            if url.path.contains("chargingAvailability.json") {
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                if items.contains(URLQueryItem(name: "chargingAvailability", value: "avail-ionity")) {
                    let body = """
                    {
                      "chargingAvailability": "avail-ionity",
                      "connectors": [
                        {
                          "type": "IEC62196Type2CCS",
                          "total": 4,
                          "availability": {
                            "perPowerLevel": [
                              {"powerKW": 350, "available": 3, "occupied": 1, "reserved": 0, "unknown": 0, "outOfService": 0}
                            ]
                          }
                        }
                      ]
                    }
                    """
                    return (200, body)
                }
            }
            return (404, "{}")
        }

        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let service = TomTomEVAvailabilityService(apiKey: "demo-key", session: session)

        let station = try await service.availability(near: 48.8566, longitude: 2.3522, name: "Ionity")
        let loaded = try #require(station)
        #expect(loaded.hasLiveStatus)
        #expect(loaded.place.name == "Ionity Highway Hub")
        #expect(loaded.place.address == "Rue de Rivoli 10, Paris")
        #expect(loaded.networkName == "Ionity")
        #expect(loaded.availableCount == 3)
        #expect(loaded.totalCount == 4)
        #expect(loaded.maxPowerKW == 350)
        #expect(loaded.statusSummary == "3 of 4 available")

        let requests = TomTomTestURLProtocol.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.cachePolicy == .reloadIgnoringLocalCacheData })
        let nearbyItems = URLComponents(url: try #require(requests.first?.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(nearbyItems.contains(URLQueryItem(name: "categorySet", value: "7309")))
        #expect(nearbyItems.contains(URLQueryItem(name: "key", value: "demo-key")))
    }

    @Test func availabilityFallsBackToStaticConnectorsWhenLiveIDAbsentOrNotFound() async throws {
        TomTomTestURLProtocol.reset { request in
            let url = try #require(request.url)
            if url.path.contains("nearbySearch") {
                let body = """
                {
                  "results": [
                    {
                      "id": "static-only",
                      "dist": 18.0,
                      "poi": {"name": "Municipal Charger"},
                      "position": {"lat": 52.52, "lon": 13.405},
                      "chargingPark": {
                        "connectors": [
                          {"connectorType": "IEC62196Type2Outlet", "ratedPowerKW": 11, "count": 2}
                        ]
                      },
                      "dataSources": {"chargingAvailability": {"id": "avail-404"}}
                    }
                  ]
                }
                """
                return (200, body)
            }
            return (404, "{}")
        }

        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let service = TomTomEVAvailabilityService(apiKey: "demo-key", session: session)

        let station = try #require(await service.availability(near: 52.52, longitude: 13.405, name: nil))
        #expect(!station.hasLiveStatus)
        #expect(station.totalCount == 2)
        #expect(station.connectors.first?.displayType == "Type 2")
        #expect(station.connectors.first?.powerLabel == "11 kW")
        #expect(station.statusSummary == "2 connectors · live status unavailable")
    }

    @Test func nearbyChargersToleratesPartialAvailabilityFailureAndPreservesOrder() async throws {
        TomTomTestURLProtocol.reset { request in
            let url = try #require(request.url)
            if url.path.contains("nearbySearch") {
                let body = """
                {
                  "results": [
                    {
                      "id": "first",
                      "dist": 250,
                      "poi": {"name": "Station One"},
                      "position": {"lat": 48.85, "lon": 2.35},
                      "dataSources": {"chargingAvailability": {"id": "ok-1"}}
                    },
                    {
                      "id": "second",
                      "dist": 700,
                      "poi": {"name": "Station Two"},
                      "position": {"lat": 48.86, "lon": 2.36},
                      "chargingPark": {
                        "connectors": [{"connectorType": "Chademo", "ratedPowerKW": 50, "count": 1}]
                      },
                      "dataSources": {"chargingAvailability": {"id": "fail-2"}}
                    }
                  ]
                }
                """
                return (200, body)
            }
            if url.absoluteString.contains("ok-1") {
                let body = """
                {
                  "connectors": [
                    {"type": "IEC62196Type2CCS", "total": 2, "availability": {"current": {"available": 2, "occupied": 0, "reserved": 0, "unknown": 0, "outOfService": 0}}}
                  ]
                }
                """
                return (200, body)
            }
            return (500, "{}")
        }

        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let service = TomTomEVAvailabilityService(apiKey: "demo-key", session: session)

        let stations = try await service.nearbyChargers(latitude: 48.85, longitude: 2.35)
        #expect(stations.count == 2)
        #expect(stations[0].place.name == "Station One")
        #expect(stations[0].hasLiveStatus)
        #expect(stations[0].availableCount == 2)
        #expect(stations[1].place.name == "Station Two")
        #expect(!stations[1].hasLiveStatus)
        #expect(stations[1].connectors.first?.displayType == "CHAdeMO")
    }

    @Test func surfacesUnauthorizedAndRateLimitedErrors() async {
        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let service = TomTomEVAvailabilityService(apiKey: "bad-key", session: session)

        TomTomTestURLProtocol.reset { _ in (401, "{}") }
        await #expect(throws: EVAvailabilityError.unauthorized) {
            try await service.availability(near: 48.8, longitude: 2.3, name: nil)
        }

        TomTomTestURLProtocol.reset { _ in (429, "{}") }
        await #expect(throws: EVAvailabilityError.rateLimited) {
            try await service.nearbyChargers(latitude: 48.8, longitude: 2.3)
        }
    }

    // MARK: - View Models

    @MainActor
    @Test func evAvailabilityModelHandlesPreloadAndMissingKey() async {
        let place = Place(id: "overlay:48.8:2.3:Charging Station", name: "Charging Station", address: "", latitude: 48.8, longitude: 2.3)
        let mock = MockEVAvailabilityService(result: .failure(EVAvailabilityError.missingKey))
        let model = EVAvailabilityModel(service: mock)

        model.load(for: place)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.state == .missingKey)

        let preloaded = EVStationAvailability(
            id: "tomtom-ev:1",
            place: place,
            networkName: "Ionity",
            distanceMeters: 120,
            connectors: [
                EVConnectorStatus(
                    id: "c1",
                    type: "IEC62196Type2CCS",
                    powerKW: 350,
                    available: 2,
                    occupied: 0,
                    reserved: 0,
                    outOfService: 0,
                    unknown: 0,
                    total: 2
                )
            ],
            updatedAt: .now,
            hasLiveStatus: true
        )
        model.preload(preloaded)
        #expect(model.state == .loaded(preloaded))
    }

    @MainActor
    @Test func nearbyChargersModelTracksFallbackLocationAndResults() async {
        let place = Place(id: "tomtom-ev:1", name: "Fastned", address: "Damrak 1", latitude: 52.37, longitude: 4.89)
        let station = EVStationAvailability(
            id: "tomtom-ev:1",
            place: place,
            networkName: "Fastned",
            distanceMeters: 300,
            connectors: [],
            updatedAt: .now,
            hasLiveStatus: true
        )
        let model = NearbyChargersModel(service: MockEVAvailabilityService(nearbyResult: .success([station])))
        model.load(latitude: 52.37, longitude: 4.89, isFallbackLocation: true)
        try? await Task.sleep(for: .milliseconds(50))

        #expect(model.usingFallbackLocation)
        #expect(model.state == .loaded([station]))
    }

    @Test func nearbyChargersBatchesMoreThanFourStationsAndPreservesOrder() async throws {
        TomTomTestURLProtocol.reset { request in
            let url = try #require(request.url)
            if url.path.contains("nearbySearch") {
                let items = (1...6).map { idx in
                    """
                    {
                      "id": "s-\(idx)",
                      "dist": \(idx * 100),
                      "poi": {"name": "Station \(idx)"},
                      "position": {"lat": 48.85, "lon": 2.35},
                      "dataSources": {"chargingAvailability": {"id": "av-\(idx)"}}
                    }
                    """
                }.joined(separator: ",")
                return (200, "{\"results\":[\(items)]}")
            }
            if let item = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "chargingAvailability" })?.value,
               let num = item.split(separator: "-").last.flatMap({ Int($0) }) {
                let avail = num.isMultiple(of: 2) ? 1 : 0
                let body = """
                {
                  "connectors": [
                    {"type": "IEC62196Type2CCS", "total": 2, "availability": {"current": {"available": \(avail), "occupied": \(2 - avail), "reserved": 0, "unknown": 0, "outOfService": 0}}}
                  ]
                }
                """
                return (200, body)
            }
            return (404, "{}")
        }

        let session = makeTestSession()
        defer { session.invalidateAndCancel() }
        let service = TomTomEVAvailabilityService(apiKey: "demo-key", session: session, batchDelay: .zero)

        let stations = try await service.nearbyChargers(latitude: 48.85, longitude: 2.35, radiusMeters: 3_000, limit: 12)
        #expect(stations.map(\.place.name) == (1...6).map { "Station \($0)" })
        #expect(stations.map(\.availableCount) == [0, 1, 0, 1, 0, 1])
    }

    @MainActor
    @Test func mapEVAvailabilityModelChecksMergesAndClears() async {
        #expect(MapEVAvailabilityModel.radiusMeters(forZoom: 17) == 1_500)
        #expect(MapEVAvailabilityModel.radiusMeters(forZoom: 15) == 3_000)
        #expect(MapEVAvailabilityModel.radiusMeters(forZoom: 13) == 6_000)
        #expect(MapEVAvailabilityModel.radiusMeters(forZoom: 10) == 12_000)

        let place1 = Place(id: "tomtom-ev:1", name: "Station 1", address: "", latitude: 48.85, longitude: 2.35)
        let place2 = Place(id: "tomtom-ev:2", name: "Station 2", address: "", latitude: 48.86, longitude: 2.36)
        let s1Full = EVStationAvailability(
            id: "tomtom-ev:1",
            place: place1,
            networkName: nil,
            distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c1", type: "CCS2", powerKW: 150, available: 0, occupied: 2, reserved: 0, outOfService: 0, unknown: 0, total: 2)],
            updatedAt: .now,
            hasLiveStatus: true
        )
        let s2Avail = EVStationAvailability(
            id: "tomtom-ev:2",
            place: place2,
            networkName: nil,
            distanceMeters: 200,
            connectors: [EVConnectorStatus(id: "c2", type: "CCS2", powerKW: 150, available: 1, occupied: 1, reserved: 0, outOfService: 0, unknown: 0, total: 2)],
            updatedAt: .now,
            hasLiveStatus: true
        )

        let model = MapEVAvailabilityModel(service: MockEVAvailabilityService(nearbyResult: .success([s1Full, s2Avail])))
        model.checkArea(latitude: 48.85, longitude: 2.35, zoom: 14)
        try? await Task.sleep(for: .milliseconds(50))

        #expect(!model.isChecking)
        #expect(model.errorMessage == nil)
        #expect(model.stations.count == 2)

        let s1Updated = EVStationAvailability(
            id: "tomtom-ev:1",
            place: place1,
            networkName: nil,
            distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c1", type: "CCS2", powerKW: 150, available: 2, occupied: 0, reserved: 0, outOfService: 0, unknown: 0, total: 2)],
            updatedAt: .now,
            hasLiveStatus: true
        )
        model.record(s1Updated)
        #expect(model.stations.count == 2)
        #expect(model.stations.first { $0.id == "tomtom-ev:1" }?.availableCount == 2)

        model.clear()
        #expect(model.stations.isEmpty)
        #expect(model.errorMessage == nil)
        #expect(!model.isChecking)
    }

    @MainActor
    @Test func classifiesStationAvailabilityStatusAndRefreshDistance() async {
        let place = Place(id: "tomtom-ev:1", name: "Station", address: "", latitude: 45.50, longitude: -73.57)
        let available = EVStationAvailability(
            id: "1", place: place, networkName: nil, distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c1", type: "CCS2", powerKW: 150, available: 1, occupied: 1, reserved: 0, outOfService: 0, unknown: 0, total: 2)],
            updatedAt: .now, hasLiveStatus: true
        )
        let occupied = EVStationAvailability(
            id: "2", place: place, networkName: nil, distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c1", type: "CCS2", powerKW: 150, available: 0, occupied: 1, reserved: 1, outOfService: 0, unknown: 0, total: 2)],
            updatedAt: .now, hasLiveStatus: true
        )
        let outOfService = EVStationAvailability(
            id: "3", place: place, networkName: nil, distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c1", type: "CCS2", powerKW: 150, available: 0, occupied: 0, reserved: 0, outOfService: 2, unknown: 0, total: 2)],
            updatedAt: .now, hasLiveStatus: true
        )
        let unknown = EVStationAvailability(
            id: "4", place: place, networkName: nil, distanceMeters: 100,
            connectors: [], updatedAt: .now, hasLiveStatus: false
        )

        #expect(available.availabilityStatus == .available)
        #expect(occupied.availabilityStatus == .occupied)
        #expect(outOfService.availabilityStatus == .outOfService)
        #expect(unknown.availabilityStatus == .unknown)

        let model = MapEVAvailabilityModel(service: MockEVAvailabilityService(nearbyResult: .success([available])))
        #expect(model.shouldRefresh(for: 45.50, longitude: -73.57))

        model.checkArea(latitude: 45.50, longitude: -73.57, zoom: 14)
        try? await Task.sleep(for: .milliseconds(50))

        #expect(!model.shouldRefresh(for: 45.5005, longitude: -73.5705))
        #expect(model.shouldRefresh(for: 45.505, longitude: -73.570))

        model.clear()
        #expect(model.shouldRefresh(for: 45.50, longitude: -73.57))
    }

    @MainActor
    @Test func evButtonStateReflectsLayerAndAvailability() async {
        let place = Place(id: "tomtom-ev:1", name: "Station", address: "", latitude: 45.50, longitude: -73.57)
        let staticStation = EVStationAvailability(
            id: "1", place: place, networkName: nil, distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c1", type: "CCS2", powerKW: 150, available: 0, occupied: 0, reserved: 0, outOfService: 0, unknown: 2, total: 2)],
            updatedAt: .now, hasLiveStatus: false
        )
        let liveStation = EVStationAvailability(
            id: "2", place: place, networkName: nil, distanceMeters: 100,
            connectors: [EVConnectorStatus(id: "c2", type: "CCS2", powerKW: 150, available: 2, occupied: 0, reserved: 0, outOfService: 0, unknown: 0, total: 2)],
            updatedAt: .now, hasLiveStatus: true
        )

        let staticModel = MapEVAvailabilityModel(service: MockEVAvailabilityService(nearbyResult: .success([staticStation])))
        #expect(staticModel.buttonState(layerEnabled: false, latitude: 45.50, longitude: -73.57) == .hidden)
        #expect(staticModel.buttonState(layerEnabled: true, latitude: 45.50, longitude: -73.57) == .layerOnly)

        staticModel.checkArea(latitude: 45.50, longitude: -73.57, zoom: 14)
        for _ in 0..<20 where staticModel.isChecking { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(staticModel.buttonState(layerEnabled: true, latitude: 45.50, longitude: -73.57) == .layerOnly)

        let errorModel = MapEVAvailabilityModel(service: MockEVAvailabilityService(nearbyResult: .failure(EVAvailabilityError.httpError(500))))
        errorModel.checkArea(latitude: 45.50, longitude: -73.57, zoom: 14)
        for _ in 0..<20 where errorModel.isChecking { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(errorModel.errorMessage != nil)
        #expect(errorModel.buttonState(layerEnabled: true, latitude: 45.50, longitude: -73.57) == .layerOnly)

        let liveModel = MapEVAvailabilityModel(service: MockEVAvailabilityService(nearbyResult: .success([liveStation])))
        liveModel.checkArea(latitude: 45.50, longitude: -73.57, zoom: 14)
        for _ in 0..<20 where liveModel.isChecking { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(liveModel.buttonState(layerEnabled: false, latitude: 45.5005, longitude: -73.5705) == .hidden)
        #expect(liveModel.buttonState(layerEnabled: true, latitude: 45.5005, longitude: -73.5705) == .availabilityShown)
        #expect(liveModel.buttonState(layerEnabled: true, latitude: 45.505, longitude: -73.570) == .layerOnly)

        liveModel.recordAll([liveStation], checkedAt: CLLocationCoordinate2D(latitude: 45.505, longitude: -73.570))
        #expect(liveModel.buttonState(layerEnabled: true, latitude: 45.505, longitude: -73.570) == .availabilityShown)

        liveModel.clear()
        #expect(liveModel.buttonState(layerEnabled: true, latitude: 45.505, longitude: -73.570) == .layerOnly)
        #expect(liveModel.buttonState(layerEnabled: false, latitude: 45.505, longitude: -73.570) == .hidden)
    }

    // MARK: - Helpers

    private func makeTestSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TomTomTestURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

private struct MockEVAvailabilityService: EVAvailabilityProviding {
    var result: Result<EVStationAvailability?, Error> = .success(nil)
    var nearbyResult: Result<[EVStationAvailability], Error> = .success([])

    func availability(near latitude: Double, longitude: Double, name: String?) async throws -> EVStationAvailability? {
        try result.get()
    }

    func nearbyChargers(latitude: Double, longitude: Double, radiusMeters: Int, limit: Int) async throws -> [EVStationAvailability] {
        try nearbyResult.get()
    }
}

private final class TomTomTestURLProtocol: URLProtocol, @unchecked Sendable {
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
