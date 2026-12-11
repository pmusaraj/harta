import SwiftUI
import UIKit

/// Centralized design tokens anchored to Harta's Deep Petrol (`#005157`) and Vermilion (`#F9560A`) icon palette.
enum HartaColors {
    static func rgb(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func dynamic(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { traits in
            rgb(traits.userInterfaceStyle == .dark ? dark : light)
        }
    }

    // MARK: - Brand Accents

    static let accentUI = dynamic(light: 0x0E6B6E, dark: 0x4DC4C6)
    static let accent = Color(uiColor: accentUI)
    static let accentBadgeForeground = Color(uiColor: .systemBackground)

    static let primaryButtonUI = dynamic(light: 0x0E6B6E, dark: 0x0F767A)
    static let primaryButton = Color(uiColor: primaryButtonUI)

    static let vermilionUI = dynamic(light: 0xDF4B1A, dark: 0xF46F43)
    static let vermilion = Color(uiColor: vermilionUI)

    // MARK: - Navigation Guidance Banner

    static let carPlayGuidanceBackground = rgb(0x8E2929)
    static let navigationBannerBackground = Color(uiColor: carPlayGuidanceBackground)
    static let navigationBannerBorder = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? rgb(0xE07A7A, alpha: 0.35) : .clear
    })

    // MARK: - EV Availability Semantic Text & Badges

    static let evAvailable = Color(uiColor: dynamic(light: 0x18794E, dark: 0x3DD68C))
    static let evOccupied = Color(uiColor: dynamic(light: 0xB45309, dark: 0xFBBF24))
    static let evOutOfService = Color(uiColor: dynamic(light: 0xC81E1E, dark: 0xF87171))

    static let evBadgeAvailable = rgb(0x1E8F5B)
    static let evBadgeOccupied = rgb(0xD97706)
    static let evBadgeOutOfService = rgb(0xDC2626)
    static let evBadgeUnknown = rgb(0x6D7684)

    // MARK: - Map Routes

    static func routeCasing(dark: Bool) -> UIColor {
        rgb(dark ? 0x0A2936 : 0x0B3D54)
    }

    static func routeFill(dark: Bool) -> UIColor {
        rgb(dark ? 0x34A8C7 : 0x16658A)
    }

    static func routeStepFill(dark: Bool) -> UIColor {
        rgb(dark ? 0xF46F43 : 0xDF4B1A)
    }

    // MARK: - Cartographic Overlay Pins

    static func overlayGreen(dark: Bool) -> UIColor {
        rgb(dark ? 0x35CC7E : 0x1E8F5B)
    }

    static func overlayNeutral(dark: Bool) -> UIColor {
        rgb(dark ? 0x6D7684 : 0x78808C)
    }

    static func overlayBlue(dark: Bool) -> UIColor {
        rgb(dark ? 0x6B99ED : 0x366FD1)
    }

    static func overlayPetrol(dark: Bool) -> UIColor {
        rgb(dark ? 0x52B8D1 : 0x1B8CA6)
    }

    static func overlayPlum(dark: Bool) -> UIColor {
        rgb(dark ? 0xC682DE : 0xA252BF)
    }

    static func overlayOchre(dark: Bool) -> UIColor {
        rgb(dark ? 0xF2A04A : 0xC96E18)
    }

    static func overlayRed(dark: Bool) -> UIColor {
        rgb(dark ? 0xF87171 : 0xC81E1E)
    }
}
