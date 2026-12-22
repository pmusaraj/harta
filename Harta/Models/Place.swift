import CoreLocation
import Foundation

struct Place: Identifiable, Codable, Equatable, Sendable {
    let id: String
    var name: String
    let address: String
    let latitude: Double
    let longitude: Double
    // Optional for compatibility with places saved before icon customization.
    var savedIcon: String?
    var savedTint: String?
    var streetAddress: String?
    var neighbourhood: String?
    var locality: String?

    var tint: SavedPlaceTint { savedTint.flatMap(SavedPlaceTint.init(rawValue:)) ?? .teal }

    var suggestedIcon: SavedPlaceIcon? { SavedPlaceIcon.detected(in: name) }

    var icon: SavedPlaceIcon {
        savedIcon.flatMap(SavedPlaceIcon.init(rawValue:)) ?? suggestedIcon ?? .bookmark
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var coordinateLabel: String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(5))
        return "\(latitude.formatted(format)), \(longitude.formatted(format))"
    }

    var shareURL: URL {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.openstreetmap.org"
        components.queryItems = [
            URLQueryItem(name: "mlat", value: String(latitude)),
            URLQueryItem(name: "mlon", value: String(longitude))
        ]
        components.fragment = "map=16/\(latitude)/\(longitude)"
        guard let url = components.url else { preconditionFailure("Invalid place sharing URL") }
        return url
    }

    var isEVCharger: Bool {
        let lowerID = id.lowercased()
        if lowerID.hasPrefix("tomtom-ev:") { return true }
        if lowerID.hasPrefix("overlay:") {
            return lowerID.contains("charging") || lowerID.contains("ev charger")
        }
        let lowerName = name.lowercased()
        let keywords = [
            "charging station",
            "ev charger",
            "ev charging",
            "supercharger",
            "chargepoint",
            "electrify america",
            "fastned",
            "ionity",
            "evgo",
        ]
        return keywords.contains { lowerName.contains($0) }
    }

    static func pin(at coordinate: CLLocationCoordinate2D) -> Place {
        Place(id: "pin:\(coordinate.latitude):\(coordinate.longitude)", name: "Dropped pin",
              address: "", latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
