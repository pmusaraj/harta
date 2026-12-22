import Foundation

struct StadiaResponse: Decodable {
    let features: [Feature]
    struct Feature: Decodable {
        let geometry: Geometry?
        let properties: Properties
    }
    struct Geometry: Decodable {
        let type: String
        let coordinates: [Double]
    }
    struct AddressComponents: Decodable {
        let number: String?
        let street: String?
        let postal_code: String?
    }
    struct NamedEntity: Decodable {
        let name: String?
        let abbreviation: String?
    }
    struct WhosOnFirst: Decodable {
        let neighbourhood: NamedEntity?
        let borough: NamedEntity?
        let locality: NamedEntity?
        let region: NamedEntity?
        let country: NamedEntity?
    }
    struct Context: Decodable {
        let whosonfirst: WhosOnFirst?
    }
    struct Properties: Decodable {
        let gid: String
        let name: String
        let coarse_location: String?
        let formatted_address_line: String?
        let distance: Double?
        let address_components: AddressComponents?
        let context: Context?

        var streetLine: String? {
            guard let street = Self.trimmedNonEmpty(address_components?.street) else { return nil }
            if let number = Self.trimmedNonEmpty(address_components?.number) {
                return "\(number) \(street)"
            }
            return street
        }

        var neighbourhoodName: String? {
            Self.trimmedNonEmpty(context?.whosonfirst?.neighbourhood?.name)
                ?? Self.trimmedNonEmpty(context?.whosonfirst?.borough?.name)
        }

        var localityName: String? {
            Self.trimmedNonEmpty(context?.whosonfirst?.locality?.name)
        }

        var displayAddress: String {
            if let formatted = Self.trimmedNonEmpty(formatted_address_line) {
                return formatted
            }
            let coarse = Self.trimmedNonEmpty(coarse_location)
            let neighbourhood = neighbourhoodName
            if let neighbourhood, let coarse {
                let foldedCoarse = coarse.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                let foldedNeighbourhood = neighbourhood.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
                if !foldedCoarse.hasPrefix(foldedNeighbourhood) {
                    return "\(neighbourhood), \(coarse)"
                }
            }
            return coarse ?? neighbourhood ?? ""
        }

        private static func trimmedNonEmpty(_ value: String?) -> String? {
            guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
                return nil
            }
            return trimmed
        }
    }
    var suggestions: [PlaceSuggestion] {
        var seen = Set<String>()
        return features.compactMap {
            let p = $0.properties
            guard !p.gid.isEmpty, seen.insert(p.gid).inserted else { return nil }
            let distanceMeters = p.distance.flatMap { $0.isFinite && $0 >= 0 ? $0 * 1_000 : nil }
            return PlaceSuggestion(
                id: p.gid,
                name: p.name,
                address: p.coarse_location ?? "",
                distanceMeters: distanceMeters
            )
        }
    }
    var places: [Place] {
        var seen = Set<String>()
        return features.compactMap {
            guard let geometry = $0.geometry, geometry.type == "Point", geometry.coordinates.count >= 2 else { return nil }
            let lon = geometry.coordinates[0], lat = geometry.coordinates[1], p = $0.properties
            guard lon.isFinite, lat.isFinite, (-180...180).contains(lon), (-90...90).contains(lat),
                  !p.gid.isEmpty, seen.insert(p.gid).inserted else { return nil }
            return Place(
                id: p.gid,
                name: p.name,
                address: p.displayAddress,
                latitude: lat,
                longitude: lon,
                streetAddress: p.streetLine,
                neighbourhood: p.neighbourhoodName,
                locality: p.localityName
            )
        }
    }
}
