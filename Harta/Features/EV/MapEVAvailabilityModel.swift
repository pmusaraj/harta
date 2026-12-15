import CoreLocation
import Foundation

/// Display state for the map EV chargers button.
enum EVChargersButtonState: Equatable, Sendable {
    /// EV chargers layer is not shown on the map.
    case hidden
    /// EV chargers layer is shown on the map, but no live availability data is shown for the current area yet.
    case layerOnly
    /// EV chargers layer and live availability data are both shown for the current area.
    case availabilityShown
}

/// Manages on-demand live EV availability lookups for stations visible on the map.
@MainActor @Observable
final class MapEVAvailabilityModel {
    private(set) var stations: [EVStationAvailability] = []
    private(set) var isChecking = false
    private(set) var errorMessage: String?
    private(set) var lastCheckedCoordinate: CLLocationCoordinate2D?
    private(set) var lastCheckedHasLiveAvailability = false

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
                    limit: 6
                )
                guard !Task.isCancelled else { return }
                recordAll(loaded)
                lastCheckedCoordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                lastCheckedHasLiveAvailability = loaded.contains(where: \.hasLiveStatus)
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

    func recordAll(_ incoming: [EVStationAvailability], checkedAt coordinate: CLLocationCoordinate2D? = nil) {
        if !incoming.isEmpty {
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
        if let coordinate {
            lastCheckedCoordinate = coordinate
            lastCheckedHasLiveAvailability = incoming.contains(where: \.hasLiveStatus)
        }
    }

    func buttonState(
        layerEnabled: Bool,
        latitude: Double,
        longitude: Double,
        thresholdMeters: Double = 300
    ) -> EVChargersButtonState {
        guard layerEnabled else { return .hidden }
        guard lastCheckedHasLiveAvailability,
              !shouldRefresh(for: latitude, longitude: longitude, thresholdMeters: thresholdMeters) else {
            return .layerOnly
        }
        return .availabilityShown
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
        lastCheckedHasLiveAvailability = false
    }
}
