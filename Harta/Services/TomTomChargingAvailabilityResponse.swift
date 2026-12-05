import Foundation

/// Decodes TomTom EV Charging Stations Availability v2 (`chargingAvailability.json`) responses.
struct TomTomChargingAvailabilityResponse: Decodable, Sendable {
    let chargingAvailability: String?
    let connectors: [Connector]

    enum CodingKeys: String, CodingKey {
        case chargingAvailability
        case connectors
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chargingAvailability = try container.decodeIfPresent(String.self, forKey: .chargingAvailability)
        connectors = try container.decodeIfPresent([Connector].self, forKey: .connectors) ?? []
    }

    struct Connector: Decodable, Sendable {
        let type: String?
        let total: Int?
        let availability: Availability?
    }

    struct Availability: Decodable, Sendable {
        let current: Counts?
        let perPowerLevel: [PowerLevel]?
    }

    struct Counts: Decodable, Sendable {
        let available: Int?
        let occupied: Int?
        let reserved: Int?
        let unknown: Int?
        let outOfService: Int?
    }

    struct PowerLevel: Decodable, Sendable {
        let powerKW: Double?
        let total: Int?
        let available: Int?
        let occupied: Int?
        let reserved: Int?
        let unknown: Int?
        let outOfService: Int?
    }

    func toConnectorStatuses(staticConnectors: [TomTomNearbyEVResponse.Connector] = []) -> [EVConnectorStatus] {
        var statuses: [EVConnectorStatus] = []

        for (connectorIndex, connector) in connectors.enumerated() {
            let rawType = connector.type?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown"
            let normalizedType = Self.normalize(rawType)
            let fallbackPower = staticConnectors
                .first { Self.normalize($0.connectorType ?? "") == normalizedType }?
                .ratedPowerKW

            if let levels = connector.availability?.perPowerLevel, !levels.isEmpty {
                for (levelIndex, level) in levels.enumerated() {
                    let available = level.available ?? 0
                    let occupied = level.occupied ?? 0
                    let reserved = level.reserved ?? 0
                    let outOfService = level.outOfService ?? 0
                    let unknown = level.unknown ?? 0
                    let sum = available + occupied + reserved + outOfService + unknown
                    let levelTotal = level.total ?? (sum > 0 ? sum : (levels.count == 1 ? (connector.total ?? 0) : 0))

                    statuses.append(
                        EVConnectorStatus(
                            id: "\(rawType)-\(connectorIndex)-\(levelIndex)",
                            type: rawType,
                            powerKW: level.powerKW ?? fallbackPower,
                            available: available,
                            occupied: occupied,
                            reserved: reserved,
                            outOfService: outOfService,
                            unknown: unknown,
                            total: levelTotal
                        )
                    )
                }
            } else {
                let current = connector.availability?.current
                let available = current?.available ?? 0
                let occupied = current?.occupied ?? 0
                let reserved = current?.reserved ?? 0
                let outOfService = current?.outOfService ?? 0
                let unknown = current?.unknown ?? 0
                let sum = available + occupied + reserved + outOfService + unknown
                let total = connector.total ?? sum

                statuses.append(
                    EVConnectorStatus(
                        id: "\(rawType)-\(connectorIndex)",
                        type: rawType,
                        powerKW: fallbackPower,
                        available: available,
                        occupied: occupied,
                        reserved: reserved,
                        outOfService: outOfService,
                        unknown: unknown,
                        total: total
                    )
                )
            }
        }

        return statuses
    }

    private static func normalize(_ rawType: String) -> String {
        EVConnectorStatus.displayName(for: rawType).lowercased()
    }
}
