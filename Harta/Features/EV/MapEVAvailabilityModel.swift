import CoreLocation
import Foundation

/// Manages on-demand live EV availability lookups for stations visible on the map.
@MainActor @Observable
final class MapEVAvailabilityModel {
    private(set) var stations: [EVStationAvailability] = []
    private(set) var isChecking = false
    private(set) var errorMessage: String?
    private(set) var lastCheckedCoordinate: CLLocationCoordinate2D?

    private let service: any EVAvailabilityProviding
    @ObservationIgnored private var checkTask: Task<Void, Never>?
    private static let maxRetainedStations = 60

    init(service: any EVAvailabilityProviding = TomTomEVAvailabilityService()) {
        self.service = service
    }

    static func radiusMeters(forZoom zoom: Double) -> Int {
        switch zoom {
        case 16...:
            1_500
        case 14..<16:
            3_000
        case 12..<14:
            6_000
        default:
            12_000
        }
    }

    func checkArea(latitude: Double, longitude: Double, zoom: Double) {
        checkTask?.cancel()
        isChecking = true
        errorMessage = nil
        let currentService = service
        let radius = Self.radiusMeters(forZoom: zoom)

        checkTask = Task {
            do {
                let loaded = try await currentService.nearbyChargers(
                    latitude: latitude,
                    longitude: longitude,
                    radiusMeters: radius,
                    limit: 12
                )
                guard !Task.isCancelled else { return }
                recordAll(loaded)
                lastCheckedCoordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                isChecking = false
            } catch is CancellationError {
                isChecking = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                isChecking = false
            }
        }
    }

    func record(_ station: EVStationAvailability) {
        recordAll([station])
    }

    func recordAll(_ incoming: [EVStationAvailability]) {
        guard !incoming.isEmpty else { return }
        var merged = stations
        for station in incoming {
            if let existingIndex = merged.firstIndex(where: { $0.id == station.id }) {
                merged.remove(at: existingIndex)
            }
            merged.append(station)
        }
        if merged.count > Self.maxRetainedStations {
            merged.removeFirst(merged.count - Self.maxRetainedStations)
        }
        stations = merged
    }

    func shouldRefresh(for latitude: Double, longitude: Double, thresholdMeters: Double = 300) -> Bool {
        guard !stations.isEmpty, let lastCheckedCoordinate else { return true }
        let current = CLLocation(latitude: latitude, longitude: longitude)
        let previous = CLLocation(latitude: lastCheckedCoordinate.latitude, longitude: lastCheckedCoordinate.longitude)
        return current.distance(from: previous) > thresholdMeters
    }

    func clear() {
        checkTask?.cancel()
        checkTask = nil
        isChecking = false
        errorMessage = nil
        stations = []
        lastCheckedCoordinate = nil
    }
}
