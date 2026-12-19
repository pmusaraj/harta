import CarPlay
import CoreLocation
import MapKit
import UIKit

/// Formats Harta routes, EV stations, and Ferrostar navigation updates into CarPlay model objects.
enum CarPlayNavigationFormatting {
    enum CarPlayLaunchAction: String, Sendable, Equatable {
        case voice
        case search
        case navigate

        var url: URL {
            AppConfiguration.url("harta://carplay/\(rawValue)")
        }

        static func from(url: URL) -> CarPlayLaunchAction? {
            guard url.scheme?.lowercased() == "harta",
                  url.host()?.lowercased() == "carplay" else {
                return nil
            }
            let action = url.pathComponents.dropFirst().first?.lowercased() ?? ""
            return CarPlayLaunchAction(rawValue: action)
        }
    }

    static func dashboardShortcutImage(symbol: String, tint: UIColor = HartaColors.accentUI) -> UIImage {
        let size = CGSize(width: 30, height: 30)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            tint.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size)).fill()

            let config = UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
            if let icon = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let maxSide: CGFloat = 18
                let scale = min(1, maxSide / max(icon.size.width, icon.size.height))
                let iconSize = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(in: CGRect(
                    x: (size.width - iconSize.width) / 2,
                    y: (size.height - iconSize.height) / 2,
                    width: iconSize.width,
                    height: iconSize.height
                ))
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    @MainActor
    static func dashboardButtons(
        places: [Place],
        onNavigate: @escaping @MainActor @Sendable (Place) -> Void,
        onOpenAction: @escaping @MainActor @Sendable (CarPlayLaunchAction) -> Void
    ) -> [CPDashboardButton] {
        let homePlace = places.first {
            $0.icon == .home || VoiceCommand.normalized($0.name) == "home"
        }
        let workPlace = places.first {
            $0.id != homePlace?.id && ($0.icon == .work || VoiceCommand.normalized($0.name) == "work")
        }

        var buttons: [CPDashboardButton] = []
        if let home = homePlace {
            buttons.append(
                CPDashboardButton(
                    titleVariants: ["Home"],
                    subtitleVariants: home.address.isEmpty ? [] : [home.address],
                    image: dashboardShortcutImage(symbol: "house.fill"),
                    handler: { _ in
                        Task { @MainActor in onNavigate(home) }
                    }
                )
            )
        }
        if let work = workPlace {
            buttons.append(
                CPDashboardButton(
                    titleVariants: ["Work"],
                    subtitleVariants: work.address.isEmpty ? [] : [work.address],
                    image: dashboardShortcutImage(symbol: "briefcase.fill"),
                    handler: { _ in
                        Task { @MainActor in onNavigate(work) }
                    }
                )
            )
        }
        if buttons.count < 2 {
            buttons.append(
                CPDashboardButton(
                    titleVariants: ["Voice Search", "Voice"],
                    subtitleVariants: [],
                    image: dashboardShortcutImage(symbol: "mic.fill"),
                    handler: { _ in
                        Task { @MainActor in onOpenAction(.voice) }
                    }
                )
            )
        }
        if buttons.count < 2 {
            buttons.append(
                CPDashboardButton(
                    titleVariants: ["Search"],
                    subtitleVariants: [],
                    image: dashboardShortcutImage(symbol: "magnifyingglass"),
                    handler: { _ in
                        Task { @MainActor in onOpenAction(.search) }
                    }
                )
            )
        }
        return Array(buttons.prefix(2))
    }

    static func travelEstimates(
        distanceMeters: Double,
        durationSeconds: Double,
        locale: Locale = .current
    ) -> CPTravelEstimates {
        let safeMeters = (distanceMeters.isFinite && distanceMeters >= 0) ? distanceMeters : 0
        let safeSeconds = (durationSeconds.isFinite && durationSeconds >= 0) ? durationSeconds : 0
        let usesMiles = locale.measurementSystem == .us || locale.measurementSystem == .uk

        let measurement: Measurement<UnitLength>
        if usesMiles {
            let metersPerMile = 1_609.344
            if safeMeters >= metersPerMile {
                let roundedMiles = ((safeMeters / metersPerMile) * 2).rounded() / 2
                measurement = Measurement<UnitLength>(value: roundedMiles, unit: .miles)
            } else {
                measurement = Measurement<UnitLength>(value: (safeMeters / 0.3048).rounded(), unit: .feet)
            }
        } else {
            if safeMeters >= 1_000 {
                let roundedKilometers = ((safeMeters / 1_000) * 2).rounded() / 2
                measurement = Measurement<UnitLength>(value: roundedKilometers, unit: .kilometers)
            } else {
                measurement = Measurement<UnitLength>(value: safeMeters.rounded(), unit: .meters)
            }
        }

        return CPTravelEstimates(
            distanceRemaining: measurement,
            distanceRemainingToDisplay: measurement,
            timeRemaining: safeSeconds
        )
    }

    static func mapItem(for place: Place) -> MKMapItem {
        let trimmedAddress = place.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = trimmedAddress.isEmpty ? nil : MKAddress(fullAddress: trimmedAddress, shortAddress: nil)
        let item = MKMapItem(
            location: CLLocation(latitude: place.latitude, longitude: place.longitude),
            address: address
        )
        item.name = place.name
        return item
    }

    static func trip(from origin: Place, to destination: Place, route: MapRoute) -> CPTrip {
        let summary = route.summary
        let details = destination.address.trimmingCharacters(in: .whitespacesAndNewlines)
        let additionalInfo = [route.trafficDelaySummary, details.isEmpty ? nil : details]
            .compactMap { $0 }
            .joined(separator: " · ")
        let choice = CPRouteChoice(
            summaryVariants: [summary],
            additionalInformationVariants: additionalInfo.isEmpty ? [] : [additionalInfo],
            selectionSummaryVariants: [summary]
        )
        choice.userInfo = route
        let trip = CPTrip(
            origin: mapItem(for: origin),
            destination: mapItem(for: destination),
            routeChoices: [choice]
        )
        trip.userInfo = destination
        return trip
    }

    static func maneuver(
        instruction: String,
        secondary: String?,
        symbolName: String,
        distanceMeters: Double,
        durationSeconds: Double
    ) -> CPManeuver {
        let maneuver = CPManeuver()
        let trimmedPrimary = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = trimmedPrimary.isEmpty ? "Follow the route" : trimmedPrimary
        let trimmedSecondary = secondary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        if !trimmedSecondary.isEmpty, trimmedSecondary != primary {
            maneuver.instructionVariants = [primary, "\(primary) · \(trimmedSecondary)"]
        } else {
            maneuver.instructionVariants = [primary]
        }
        maneuver.dashboardInstructionVariants = [primary]

        maneuver.cardBackgroundColor = HartaColors.carPlayGuidanceBackground

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 22, weight: .semibold)
        let icon = UIImage(systemName: symbolName, withConfiguration: symbolConfig)
            ?? UIImage(systemName: "arrow.up", withConfiguration: symbolConfig)
        maneuver.symbolImage = icon
        maneuver.dashboardSymbolImage = icon
        maneuver.initialTravelEstimates = travelEstimates(
            distanceMeters: distanceMeters,
            durationSeconds: durationSeconds
        )
        return maneuver
    }

    static func evStationSubtitle(for station: EVStationAvailability) -> String {
        var parts = [station.statusSummary]
        if let maxPowerLabel = station.maxPowerLabel {
            parts.append(maxPowerLabel)
        }
        if let distanceMeters = station.distanceMeters {
            parts.append(NavigationModel.distance(distanceMeters))
        }
        return parts.joined(separator: " · ")
    }

    static func evToggleBarButtonImage(isActive: Bool) -> UIImage {
        if !isActive {
            let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            return UIImage(systemName: "ev.charger", withConfiguration: config)?
                .withRenderingMode(.alwaysTemplate) ?? UIImage()
        }

        let size = CGSize(width: 28, height: 28)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            UIColor.black.setStroke()
            let ring = UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1.5, dy: 1.5))
            ring.lineWidth = 2
            ring.stroke()

            let config = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            if let icon = UIImage(systemName: "ev.charger.fill", withConfiguration: config)?
                .withTintColor(.black, renderingMode: .alwaysOriginal) {
                let maxSide: CGFloat = 16
                let scale = min(1, maxSide / max(icon.size.width, icon.size.height))
                let iconSize = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(in: CGRect(
                    x: (size.width - iconSize.width) / 2,
                    y: (size.height - iconSize.height) / 2,
                    width: iconSize.width,
                    height: iconSize.height
                ))
            }
        }
        return image.withRenderingMode(.alwaysTemplate)
    }

    static func evStationStatusImage(for station: EVStationAvailability) -> UIImage {
        let (color, symbolName): (UIColor, String) = switch station.availabilityStatus {
        case .available:
            (HartaColors.evBadgeAvailable, "ev.charger.fill")
        case .occupied:
            (HartaColors.evBadgeOccupied, "clock.fill")
        case .outOfService:
            (HartaColors.evBadgeOutOfService, "ev.charger.slash.fill")
        case .unknown:
            (HartaColors.evBadgeUnknown, "ev.charger")
        }

        let size = CGSize(width: 34, height: 34)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)).fill()

            let config = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
            if let icon = UIImage(systemName: symbolName, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let targetMax: CGFloat = 20
                let scale = min(1, targetMax / max(icon.size.width, icon.size.height))
                let iconSize = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(in: CGRect(
                    x: (size.width - iconSize.width) / 2,
                    y: (size.height - iconSize.height) / 2,
                    width: iconSize.width,
                    height: iconSize.height
                ))
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }

    enum VoiceControlStateID: String, CaseIterable, Sendable {
        case permission
        case preparing
        case listening
        case processing
    }

    static func voiceControlStateID(for status: VoiceCaptureStatus?, isSearching: Bool) -> VoiceControlStateID {
        switch status {
        case .requestingPermission:
            .permission
        case .preparing, .downloading:
            .preparing
        case .listening:
            .listening
        case .processing:
            .processing
        case nil:
            isSearching ? .processing : .preparing
        }
    }

    @MainActor
    static func voiceControlTemplate(startsWithPermissionPrompt: Bool) -> CPVoiceControlTemplate {
        let permissionState = CPVoiceControlState(
            identifier: VoiceControlStateID.permission.rawValue,
            titleVariants: ["Allow microphone on iPhone", "Check iPhone"],
            image: voiceStateImage(symbol: "mic.fill", color: HartaColors.accentUI),
            repeats: false
        )
        let preparingState = CPVoiceControlState(
            identifier: VoiceControlStateID.preparing.rawValue,
            titleVariants: ["Preparing voice search…", "Preparing…"],
            image: voiceStateImage(symbol: "waveform", color: HartaColors.accentUI),
            repeats: false
        )
        let listeningState = CPVoiceControlState(
            identifier: VoiceControlStateID.listening.rawValue,
            titleVariants: ["Listening… Say a destination", "Listening…"],
            image: voiceStateImage(symbol: "mic.fill", color: HartaColors.carPlayGuidanceBackground),
            repeats: false
        )
        let processingState = CPVoiceControlState(
            identifier: VoiceControlStateID.processing.rawValue,
            titleVariants: ["Searching…", "Processing…"],
            image: voiceStateImage(symbol: "magnifyingglass", color: HartaColors.accentUI),
            repeats: false
        )

        let states = startsWithPermissionPrompt
            ? [permissionState, preparingState, listeningState, processingState]
            : [preparingState, permissionState, listeningState, processingState]
        return CPVoiceControlTemplate(voiceControlStates: states)
    }

    private static func voiceStateImage(symbol: String, color: UIColor) -> UIImage {
        let size = CGSize(width: 88, height: 88)
        let image = UIGraphicsImageRenderer(size: size).image { _ in
            color.setFill()
            UIBezierPath(ovalIn: CGRect(origin: .zero, size: size).insetBy(dx: 2, dy: 2)).fill()

            let config = UIImage.SymbolConfiguration(pointSize: 36, weight: .semibold)
            if let icon = UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let maxSide: CGFloat = 46
                let scale = min(1, maxSide / max(icon.size.width, icon.size.height))
                let iconSize = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(in: CGRect(
                    x: (size.width - iconSize.width) / 2,
                    y: (size.height - iconSize.height) / 2,
                    width: iconSize.width,
                    height: iconSize.height
                ))
            }
        }
        return image.withRenderingMode(.alwaysOriginal)
    }
}
