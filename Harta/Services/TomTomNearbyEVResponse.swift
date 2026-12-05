import Foundation

/// Decodes TomTom Search API v2 `nearbySearch` responses filtered to EV charging stations (`categorySet=7309`).
struct TomTomNearbyEVResponse: Decodable, Sendable {
    let results: [Result]

    enum CodingKeys: String, CodingKey {
        case results
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        results = try container.decodeIfPresent([Result].self, forKey: .results) ?? []
    }

    struct Result: Decodable, Sendable {
        let id: String?
        let dist: Double?
        let distance: Double?
        let poi: POI?
        let address: Address?
        let position: Position?
        let chargingPark: ChargingPark?
        let dataSources: DataSources?

        var resolvedDistance: Double? {
            dist ?? distance
        }

        var resolvedPosition: Position? {
            position ?? poi?.position
        }

        var resolvedAddress: String {
            (address?.freeformAddress ?? poi?.address?.freeformAddress ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        var resolvedChargingPark: ChargingPark? {
            chargingPark ?? poi?.chargingPark
        }

        var availabilityID: String? {
            let trimmed = dataSources?.chargingAvailability?.id?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == true ? nil : trimmed
        }
    }

    struct POI: Decodable, Sendable {
        let name: String?
        let brands: [Brand]?
        let address: Address?
        let position: Position?
        let chargingPark: ChargingPark?
    }

    struct Brand: Decodable, Sendable {
        let name: String

        enum CodingKeys: String, CodingKey {
            case name
        }

        init(from decoder: Decoder) throws {
            if let container = try? decoder.container(keyedBy: CodingKeys.self) {
                name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
            } else {
                let singleValue = try decoder.singleValueContainer()
                name = (try? singleValue.decode(String.self)) ?? ""
            }
        }
    }

    struct Address: Decodable, Sendable {
        let freeformAddress: String?
    }

    struct Position: Decodable, Sendable {
        let lat: Double
        let lon: Double
    }

    struct ChargingPark: Decodable, Sendable {
        let connectors: [Connector]?
    }

    struct Connector: Decodable, Sendable {
        let connectorType: String?
        let ratedPowerKW: Double?
        let count: Int?
    }

    struct DataSources: Decodable, Sendable {
        let chargingAvailability: ChargingAvailabilityRef?
    }

    struct ChargingAvailabilityRef: Decodable, Sendable {
        let id: String?
    }
}
