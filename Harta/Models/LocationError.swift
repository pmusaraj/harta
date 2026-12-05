import Foundation

enum LocationError: Equatable, Sendable {
    case denied, timedOut, failed

    var message: String {
        switch self {
        case .denied:
            "Location access is off. You can enable it for Harta in Settings, or keep browsing without it."
        case .timedOut:
            "Finding your location took too long. Please try again."
        case .failed:
            "Your location couldn’t be found. Please try again."
        }
    }
}
