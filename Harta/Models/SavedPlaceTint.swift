import SwiftUI
import UIKit

enum SavedPlaceTint: String, CaseIterable, Identifiable, Sendable {
    case teal, blue, purple, pink, orange, green

    static let badgeForeground = Color(uiColor: .systemBackground)

    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var color: Color { Color(uiColor: uiColor) }
    var uiColor: UIColor { Self.cachedUIColors[self] ?? HartaColors.accentUI }

    func markerFillColor(dark: Bool) -> UIColor {
        if dark {
            return Self.cachedDarkMarkerFills[self] ?? HartaColors.accentUI
        }
        return uiColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
    }

    private static let cachedUIColors: [Self: UIColor] = Dictionary(
        uniqueKeysWithValues: allCases.map { tint in
            let color: UIColor = switch tint {
            case .teal: HartaColors.dynamic(light: 0x168A80, dark: 0x4FD1C5)
            case .blue: HartaColors.dynamic(light: 0x2B72CE, dark: 0x6CA8F0)
            case .purple: HartaColors.dynamic(light: 0x824EC2, dark: 0xBA8FE8)
            case .pink: HartaColors.dynamic(light: 0xCC477D, dark: 0xEB84AC)
            case .orange: HartaColors.dynamic(light: 0xC25E0E, dark: 0xF2A459)
            case .green: HartaColors.dynamic(light: 0x30883E, dark: 0x72CC7D)
            }
            return (tint, color)
        }
    )

    private static let cachedDarkMarkerFills: [Self: UIColor] = Dictionary(
        uniqueKeysWithValues: allCases.map { tint in
            let color: UIColor = switch tint {
            case .teal: HartaColors.rgb(0x199B8E)
            case .blue: HartaColors.rgb(0x3B82DE)
            case .purple: HartaColors.rgb(0x905FD1)
            case .pink: HartaColors.rgb(0xD9588E)
            case .orange: HartaColors.rgb(0xCE6A16)
            case .green: HartaColors.rgb(0x3DA34D)
            }
            return (tint, color)
        }
    )
}
