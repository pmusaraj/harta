import Foundation

/// Loads and tracks live EV connector availability for a single selected station.
@MainActor @Observable
final class EVAvailabilityModel {
    enum State: Equatable {
        case idle
        case loading
        case loaded(EVStationAvailability)
        case notFound
        case unavailable(String)
        case missingKey
    }

    private(set) var state: State = .idle
    private let service: any EVAvailabilityProviding
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(service: any EVAvailabilityProviding = TomTomEVAvailabilityService()) {
        self.service = service
    }

    func preload(_ station: EVStationAvailability) {
        loadTask?.cancel()
        loadTask = nil
        state = .loaded(station)
    }

    func load(for place: Place) {
        loadTask?.cancel()
        state = .loading
        let currentService = service
        loadTask = Task {
            do {
                let result = try await currentService.availability(
                    near: place.latitude,
                    longitude: place.longitude,
                    name: place.name
                )
                guard !Task.isCancelled else { return }
                state = result.map { .loaded($0) } ?? .notFound
            } catch is CancellationError {
                return
            } catch EVAvailabilityError.missingKey {
                guard !Task.isCancelled else { return }
                state = .missingKey
            } catch {
                guard !Task.isCancelled else { return }
                state = .unavailable(error.localizedDescription)
            }
        }
    }

    func refresh(for place: Place) {
        load(for: place)
    }

    func cancel() {
        loadTask?.cancel()
        loadTask = nil
    }
}
