import Foundation

/// Provides live EV charging station availability around a coordinate or for a specific station.
protocol EVAvailabilityProviding: Sendable {
    func availability(near latitude: Double, longitude: Double, name: String?) async throws -> EVStationAvailability?
    func nearbyChargers(latitude: Double, longitude: Double, radiusMeters: Int, limit: Int) async throws -> [EVStationAvailability]
}

extension EVAvailabilityProviding {
    func availability(near latitude: Double, longitude: Double) async throws -> EVStationAvailability? {
        try await availability(near: latitude, longitude: longitude, name: nil)
    }

    func nearbyChargers(latitude: Double, longitude: Double, radiusMeters: Int = 5_000, limit: Int = 10) async throws -> [EVStationAvailability] {
        try await nearbyChargers(latitude: latitude, longitude: longitude, radiusMeters: radiusMeters, limit: limit)
    }
}
