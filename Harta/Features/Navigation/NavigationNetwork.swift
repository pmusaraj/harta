import Foundation
@preconcurrency import FerrostarCore

actor NavigationNetwork: URLRequestLoading {
    private var nextRequest: ContinuousClock.Instant?
    let onError: @MainActor @Sendable (String) -> Void

    init(onError: @escaping @MainActor @Sendable (String) -> Void) { self.onError = onError }

    func loadData(with urlRequest: URLRequest) async throws -> (Data, URLResponse) {
        while let next = nextRequest, next > .now {
            try await Task.sleep(until: next, clock: .continuous)
        }
        try Task.checkCancellation()
        nextRequest = .now.advanced(by: .seconds(2))

        var request = urlRequest
        try AppConfiguration.authenticate(&request)
        request.timeoutInterval = 25
        request.setValue(AppConfiguration.clientID, forHTTPHeaderField: "X-Client-Id")
        request.setValue(AppConfiguration.userAgent, forHTTPHeaderField: "User-Agent")
        do {
            let result = try await URLSession.shared.data(for: request)
            try StadiaServiceError.validate(result.1)
            return result
        } catch {
            if !Task.isCancelled {
                let message = (error as? StadiaServiceError)?.errorDescription
                    ?? "Couldn’t update the route. Check your connection and retry."
                await onError(message)
            }
            throw error
        }
    }
}
