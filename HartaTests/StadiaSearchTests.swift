import Foundation
import Testing
@testable import Harta

@Suite(.serialized)
struct StadiaSearchTests {
    @Test func decodesSuggestionsWithoutInventingCoordinates() throws {
        let json = #"{"features":[{"properties":{"gid":"osm:1","name":"Library","coarse_location":"Toronto, ON"}}]}"#
        let response = try JSONDecoder().decode(StadiaResponse.self, from: Data(json.utf8))
        #expect(response.suggestions.first?.address == "Toronto, ON")
        #expect(response.places.isEmpty)
    }

    @Test func rejectsInvalidGeometryAndDuplicateIDs() throws {
        let json = #"{"features":[{"geometry":{"type":"Point","coordinates":[-79,43]},"properties":{"gid":"osm:1","name":"Library","formatted_address_line":"1 Main Street"}},{"geometry":{"type":"Point","coordinates":[-79,43]},"properties":{"gid":"osm:1","name":"Duplicate"}},{"geometry":{"type":"Point","coordinates":[-79,143]},"properties":{"gid":"osm:2","name":"Invalid"}}]}"#
        let response = try JSONDecoder().decode(StadiaResponse.self, from: Data(json.utf8))
        #expect(response.places.count == 1)
        #expect(response.places.first?.latitude == 43)
        #expect(response.places.first?.address == "1 Main Street")
    }

    @Test func missingKeyFailsWithoutNetwork() async {
        let service = StadiaSearchService(apiKey: "")
        await #expect(throws: StadiaServiceError.self) {
            try await service.search(query: "Toronto", latitude: nil, longitude: nil)
        }
    }

    @Test func autocompleteUsesV2AndCachesWithoutLookingUpEveryResult() async throws {
        StadiaTestURLProtocol.requests = []
        StadiaTestURLProtocol.status = 200
        StadiaTestURLProtocol.body = #"{"features":[{"properties":{"gid":"osm:1","name":"Library","coarse_location":"Toronto"}}]}"#
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StadiaTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = StadiaSearchService(apiKey: "test-key", session: session)
        let first = try await service.suggestions(query: "Library", latitude: 43, longitude: -79)
        let second = try await service.suggestions(query: "Library", latitude: 43, longitude: -79)
        #expect(first == second)
        #expect(StadiaTestURLProtocol.requests.count == 1)
        let url = try #require(StadiaTestURLProtocol.requests.first?.url)
        #expect(url.path == "/geocoding/v2/autocomplete")
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "focus.point.lat", value: "43.0")))

        StadiaTestURLProtocol.body = #"{"features":[{"geometry":{"type":"Point","coordinates":[-79,43]},"properties":{"gid":"osm:1","name":"Library"}}]}"#
        let place = try await service.resolve(try #require(first.first))
        #expect(place.longitude == -79)
        #expect(StadiaTestURLProtocol.requests.count == 2)
        #expect(StadiaTestURLProtocol.requests.last?.url?.path == "/geocoding/v2/place_details")
    }

    @Test func reportsQuotaWithoutRetrying() async {
        StadiaTestURLProtocol.requests = []
        StadiaTestURLProtocol.status = 429
        StadiaTestURLProtocol.body = "{}"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StadiaTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = StadiaSearchService(apiKey: "test-key", session: session)
        await #expect(throws: StadiaServiceError.self) {
            try await service.suggestions(query: "Library", latitude: nil, longitude: nil)
        }
        #expect(StadiaTestURLProtocol.requests.count == 1)
    }

    @Test func usesAuthorizationHeaderAndRoundsJitteredCoordinatesForCache() async throws {
        StadiaTestURLProtocol.requests = []
        StadiaTestURLProtocol.status = 200
        StadiaTestURLProtocol.body = #"{"features":[{"properties":{"gid":"osm:1","name":"Library","coarse_location":"Toronto"}}]}"#
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StadiaTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = StadiaSearchService(apiKey: "test-key", session: session)

        let first = try await service.suggestions(query: "Library", latitude: 43.64261, longitude: -79.38711)
        let second = try await service.suggestions(query: "Library", latitude: 43.64262, longitude: -79.38712)
        #expect(first == second)
        #expect(StadiaTestURLProtocol.requests.count == 1)

        let request = try #require(StadiaTestURLProtocol.requests.first)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Stadia-Auth test-key")
        let items = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(!items.contains { $0.name == "api_key" })
    }

    @Test func decodesDistanceAddressComponentsAndWhosOnFirstContext() throws {
        let json = """
        {
          "features": [
            {
              "geometry": { "type": "Point", "coordinates": [-73.5674, 45.5019] },
              "properties": {
                "gid": "osm:venue:1",
                "name": "Café Olimpico",
                "coarse_location": "Montreal, QC, Canada",
                "distance": 0.339,
                "address_components": { "number": "1333", "street": "Boulevard Robert-Bourassa", "postal_code": "H3A 0A1" },
                "context": {
                  "whosonfirst": {
                    "neighbourhood": { "name": "Downtown Montreal" },
                    "borough": { "name": "Ville-Marie" },
                    "locality": { "name": "Montreal" },
                    "region": { "name": "Quebec", "abbreviation": "QC" },
                    "country": { "name": "Canada", "abbreviation": "CAN" }
                  }
                }
              }
            }
          ]
        }
        """
        let response = try JSONDecoder().decode(StadiaResponse.self, from: Data(json.utf8))
        let suggestion = try #require(response.suggestions.first)
        #expect(suggestion.address == "Montreal, QC, Canada")
        #expect(abs((suggestion.distanceMeters ?? 0) - 339) < 0.001)

        let place = try #require(response.places.first)
        #expect(place.streetAddress == "1333 Boulevard Robert-Bourassa")
        #expect(place.neighbourhood == "Downtown Montreal")
        #expect(place.locality == "Montreal")
        #expect(place.address == "Downtown Montreal, Montreal, QC, Canada")
    }

    @Test func batchResolveFetchesSinglePlaceDetailsRequestInOriginalOrder() async throws {
        StadiaTestURLProtocol.requests = []
        StadiaTestURLProtocol.status = 200
        StadiaTestURLProtocol.body = """
        {
          "features": [
            {
              "geometry": { "type": "Point", "coordinates": [-73.55, 45.51] },
              "properties": {
                "gid": "osm:2",
                "name": "Café Olimpico",
                "coarse_location": "Montreal, QC, Canada",
                "address_components": { "number": "419", "street": "Rue Saint-Vincent" },
                "context": { "whosonfirst": { "neighbourhood": { "name": "Vieux Montréal" }, "locality": { "name": "Montreal" } } }
              }
            },
            {
              "geometry": { "type": "Point", "coordinates": [-73.56, 45.50] },
              "properties": {
                "gid": "osm:1",
                "name": "Café Olimpico",
                "coarse_location": "Montreal, QC, Canada",
                "address_components": { "number": "1333", "street": "Boulevard Robert-Bourassa" },
                "context": { "whosonfirst": { "neighbourhood": { "name": "Downtown Montreal" }, "locality": { "name": "Montreal" } } }
              }
            }
          ]
        }
        """
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StadiaTestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let service = StadiaSearchService(apiKey: "test-key", session: session)

        let suggestions = [
            PlaceSuggestion(id: "osm:1", name: "Café Olimpico", address: "Montreal, QC, Canada", distanceMeters: 340),
            PlaceSuggestion(id: "osm:2", name: "Café Olimpico", address: "Montreal, QC, Canada", distanceMeters: 1200),
            PlaceSuggestion(id: "osm:1", name: "Café Olimpico", address: "Montreal, QC, Canada", distanceMeters: 340),
        ]
        let places = try await service.resolve(suggestions)
        #expect(StadiaTestURLProtocol.requests.count == 1)
        let requestURL = try #require(StadiaTestURLProtocol.requests.first?.url)
        #expect(requestURL.path == "/geocoding/v2/place_details")
        let items = URLComponents(url: requestURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(items.contains(URLQueryItem(name: "ids", value: "osm:1,osm:2")))
        #expect(places.map(\.id) == ["osm:1", "osm:2"])
        #expect(places.first?.streetAddress == "1333 Boulevard Robert-Bourassa")
        #expect(places.last?.neighbourhood == "Vieux Montréal")
    }
}
