import Foundation

/// Live or static status for a connector group (by plug type and power level) at an EV charging station.
struct EVConnectorStatus: Identifiable, Equatable, Sendable {
    let id: String
    let type: String
    let powerKW: Double?
    let available: Int
    let occupied: Int
    let reserved: Int
    let outOfService: Int
    let unknown: Int
    let total: Int

    var displayType: String {
        Self.displayName(for: type)
    }

    var powerLabel: String? {
        Self.formatPowerKW(powerKW)
    }

    static func formatPowerKW(_ powerKW: Double?) -> String? {
        guard let powerKW, powerKW > 0 else { return nil }
        if powerKW.rounded() == powerKW {
            return "\(Int(powerKW)) kW"
        }
        return String(format: "%.1f kW", powerKW)
    }

    static func displayName(for rawType: String) -> String {
        let normalized = rawType
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .lowercased()

        switch normalized {
        case "iec62196type2ccs", "iec62196type2combo", "ccs2":
            return "CCS2"
        case "iec62196type1ccs", "iec62196type1combo", "saej1772combo", "ccs1":
            return "CCS1"
        case "iec62196type2outlet", "iec62196type2cableattached", "iec62196type2", "type2":
            return "Type 2"
        case "iec62196type1", "saej1772", "j1772":
            return "J1772"
        case "chademo":
            return "CHAdeMO"
        case "tesla", "nacs", "saej3400":
            return "NACS / Tesla"
        case "iec62196type3", "type3":
            return "Type 3"
        default:
            if normalized.hasPrefix("domestic") {
                return "Domestic outlet"
            }
            return rawType
        }
    }
}
