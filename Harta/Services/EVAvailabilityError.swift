import Foundation

/// Errors raised while fetching live EV charging station availability.
enum EVAvailabilityError: LocalizedError, Equatable, Sendable {
    case missingKey
    case unauthorized
    case rateLimited
    case badResponse
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            "Add a TomTom API key to check live charger availability."
        case .unauthorized:
            "The TomTom API key was rejected."
        case .rateLimited:
            "Too many charger status requests right now. Please try again shortly."
        case .badResponse:
            "The charger availability service returned an unexpected response."
        case .httpError(let code):
            "Charger availability is temporarily unavailable (HTTP \(code))."
        }
    }

    static func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw EVAvailabilityError.badResponse
        }
        switch http.statusCode {
        case 200..<300:
            return
        case 401, 403:
            throw EVAvailabilityError.unauthorized
        case 429:
            throw EVAvailabilityError.rateLimited
        default:
            throw EVAvailabilityError.httpError(http.statusCode)
        }
    }
}
