import CoreLocation
import Foundation

/// Loads and stores nearby EV charging stations with live stall availability.
@MainActor @Observable
final class NearbyChargersModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded([EVStationAvailability])
        case missingKey
        case failed(String)
    }

    private(set) var state: State = .idle
    private(set) var usingFallbackLocation = false
    private(set) var lastLoadedCoordinate: CLLocationCoordinate2D?
    private let service: any EVAvailabilityProviding
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(service: any EVAvailabilityProviding = TomTomEVAvailabilityService()) {
        self.service = service
    }

    func load(latitude: Double, longitude: Double, isFallbackLocation: Bool) {
        loadTask?.cancel()
        usingFallbackLocation = isFallbackLocation
        state = .loading
        let currentService = service
        loadTask = Task {
            do {
                let stations = try await currentService.nearbyChargers(
                    latitude: latitude,
                    longitude: longitude,
                    radiusMeters: 5_000,
                    limit: 6
                )
                guard !Task.isCancelled else { return }
                lastLoadedCoordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
                state = .loaded(stations)
            } catch is CancellationError {
                return
            } catch EVAvailabilityError.missingKey {
                guard !Task.isCancelled else { return }
                state = .missingKey
            } catch {
                guard !Task.isCancelled else { return }
                state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }
}
