import Foundation

/// Aggregated EV charging station information paired with per-connector availability counts.
struct EVStationAvailability: Identifiable, Equatable, Sendable {
    let id: String
    let place: Place
    let networkName: String?
    let distanceMeters: Double?
    let connectors: [EVConnectorStatus]
    let updatedAt: Date
    let hasLiveStatus: Bool

    enum AvailabilityStatus: Equatable, Sendable {
        case available
        case occupied
        case outOfService
        case unknown
    }

    var availabilityStatus: AvailabilityStatus {
        guard hasLiveStatus, totalCount > 0 else { return .unknown }
        if availableCount > 0 { return .available }
        if outOfServiceCount >= totalCount { return .outOfService }
        if occupiedCount > 0 || reservedCount > 0 { return .occupied }
        return .unknown
    }

    var totalCount: Int {
        connectors.reduce(0) { $0 + $1.total }
    }

    var availableCount: Int {
        connectors.reduce(0) { $0 + $1.available }
    }

    var occupiedCount: Int {
        connectors.reduce(0) { $0 + $1.occupied }
    }

    var reservedCount: Int {
        connectors.reduce(0) { $0 + $1.reserved }
    }

    var outOfServiceCount: Int {
        connectors.reduce(0) { $0 + $1.outOfService }
    }

    var maxPowerKW: Double? {
        connectors.compactMap(\.powerKW).filter { $0 > 0 }.max()
    }

    var maxPowerLabel: String? {
        EVConnectorStatus.formatPowerKW(maxPowerKW)
    }

    var statusSummary: String {
        guard hasLiveStatus else {
            return totalCount > 0
                ? "\(totalCount) connectors · live status unavailable"
                : "Live status unavailable"
        }
        guard totalCount > 0 else { return "No connector data" }
        if availableCount > 0 {
            return "\(availableCount) of \(totalCount) available"
        }
        if outOfServiceCount >= totalCount {
            return "Out of service"
        }
        if occupiedCount > 0 || reservedCount > 0 {
            return "0 of \(totalCount) available"
        }
        return "\(totalCount) connectors · status unknown"
    }
}
