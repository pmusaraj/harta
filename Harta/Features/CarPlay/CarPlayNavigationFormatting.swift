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

    static func showsKeyboardSearchButton(isKeyboardLimited: Bool) -> Bool {
        !isKeyboardLimited
    }

    static func effectiveSearchAction(isKeyboardLimited: Bool) -> CarPlayLaunchAction {
        isKeyboardLimited ? .voice : .search
    }

    enum CarPlaySearchEntry: Equatable, Sendable {
        case saved(Place)
        case place(Place)
        case suggestion(PlaceSuggestion)

        var id: String {
            switch self {
            case .saved(let place), .place(let place): place.id
            case .suggestion(let suggestion): suggestion.id
            }
        }

        var name: String {
            switch self {
            case .saved(let place), .place(let place): place.name
            case .suggestion(let suggestion): suggestion.name
            }
        }
    }

    static func compactDistance(_ meters: Double, locale: Locale = .current) -> String? {
        guard meters.isFinite, meters >= 0 else { return nil }
        let usesMiles = locale.measurementSystem == .us || locale.measurementSystem == .uk
        if usesMiles {
            if meters < 160.934 {
                let feet = max(50, ((meters / 0.3048) / 50).rounded() * 50)
                return "\(Int(feet)) ft"
            }
            let miles = meters / 1_609.344
            let style = FloatingPointFormatStyle<Double>.number
                .precision(.fractionLength(meters < 16_093.44 ? 1 : 0))
                .grouping(.never)
                .locale(locale)
            return "\(miles.formatted(style)) mi"
        }
        if meters < 1_000 {
            if meters < 5 { return "0 m" }
            let rounded = max(10, (meters / 10).rounded() * 10)
            return "\(Int(rounded)) m"
        }
        let kilometers = meters / 1_000
        let style = FloatingPointFormatStyle<Double>.number
            .precision(.fractionLength(meters < 10_000 ? 1 : 0))
            .grouping(.never)
            .locale(locale)
        return "\(kilometers.formatted(style)) km"
    }

    static func normalizedSearchKey(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func localityKey(for entry: CarPlaySearchEntry) -> String? {
        switch entry {
        case .saved(let place), .place(let place):
            if let locality = trimmedNonEmpty(place.locality) {
                let key = normalizedSearchKey(locality)
                let nameKey = normalizedSearchKey(place.name)
                if !key.isEmpty && (key != nameKey || place.streetAddress != nil || place.neighbourhood != nil) {
                    return key
                }
            }
            guard let inferred = inferredLocality(from: place.address, placeName: place.name) else { return nil }
            let key = normalizedSearchKey(inferred)
            return key.isEmpty ? nil : key
        case .suggestion(let suggestion):
            guard let first = suggestion.address.split(separator: ",").first.map(String.init),
                  let trimmed = trimmedNonEmpty(first) else {
                return nil
            }
            let key = normalizedSearchKey(trimmed)
            return key.isEmpty ? nil : key
        }
    }

    static func sameCityKeys(in entries: [CarPlaySearchEntry]) -> Set<String> {
        var counts: [String: Int] = [:]
        for entry in entries {
            if let key = localityKey(for: entry) {
                counts[key, default: 0] += 1
            }
        }
        return Set(counts.compactMap { key, count in count >= 2 ? key : nil })
    }

    static func suggestionsNeedingDetails(
        suggestions: [PlaceSuggestion],
        savedPlaces: [Place],
        limit: Int = 6
    ) -> [PlaceSuggestion] {
        guard limit > 0, !suggestions.isEmpty else { return [] }
        let entries = savedPlaces.map(CarPlaySearchEntry.saved) + suggestions.map(CarPlaySearchEntry.suggestion)
        let sameCities = sameCityKeys(in: entries)
        guard !sameCities.isEmpty else { return [] }
        var result: [PlaceSuggestion] = []
        for suggestion in suggestions {
            if let key = localityKey(for: .suggestion(suggestion)), sameCities.contains(key) {
                result.append(suggestion)
                if result.count == limit { break }
            }
        }
        return result
    }

    static func deduplicateSearchEntries(saved: [Place], online: [CarPlaySearchEntry]) -> [CarPlaySearchEntry] {
        var combined: [CarPlaySearchEntry] = saved.map(CarPlaySearchEntry.saved)
        var seenIDs = Set(combined.map(\.id))

        for entry in online {
            if seenIDs.contains(entry.id) { continue }
            if let candidatePlace = place(from: entry) {
                let candidateKey = normalizedSearchKey(candidatePlace.name)
                let candidateLocation = CLLocation(latitude: candidatePlace.latitude, longitude: candidatePlace.longitude)
                let isDuplicate = combined.contains { existing in
                    guard let existingPlace = place(from: existing),
                          normalizedSearchKey(existingPlace.name) == candidateKey else {
                        return false
                    }
                    let existingLocation = CLLocation(latitude: existingPlace.latitude, longitude: existingPlace.longitude)
                    return existingLocation.distance(from: candidateLocation) < 50
                }
                if isDuplicate { continue }
            }
            seenIDs.insert(entry.id)
            combined.append(entry)
        }
        return combined
    }

    static func searchSubtitle(
        for entry: CarPlaySearchEntry,
        inSameCity: Bool,
        origin: CLLocationCoordinate2D?,
        locale: Locale = .current
    ) -> String {
        switch entry {
        case .saved(let place):
            let distanceLabel = formattedDistance(from: origin, to: place.coordinate, locale: locale)
            let locationLabel = formattedPlaceLocation(for: place, inSameCity: inSameCity, fallbackToCoordinates: false)
            let parts = ["Saved", distanceLabel, locationLabel].compactMap { $0 }.filter { !$0.isEmpty }
            if parts.count == 1 && distanceLabel == nil && locationLabel.isEmpty {
                return "Saved place"
            }
            return parts.joined(separator: " · ")
        case .place(let place):
            let distanceLabel = formattedDistance(from: origin, to: place.coordinate, locale: locale)
            let locationLabel = formattedPlaceLocation(for: place, inSameCity: inSameCity, fallbackToCoordinates: true)
            return [distanceLabel, locationLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        case .suggestion(let suggestion):
            let distanceLabel = suggestion.distanceMeters.flatMap { compactDistance($0, locale: locale) }
            let address = trimmedNonEmpty(suggestion.address)
            return [distanceLabel, address].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    static func searchSubtitles(
        for entries: [CarPlaySearchEntry],
        origin: CLLocationCoordinate2D?,
        locale: Locale = .current
    ) -> [String] {
        let sameCities = sameCityKeys(in: entries)
        return entries.map { entry in
            let inSameCity = localityKey(for: entry).map(sameCities.contains) ?? false
            return searchSubtitle(for: entry, inSameCity: inSameCity, origin: origin, locale: locale)
        }
    }

    static func savedPlaceSubtitle(
        for place: Place,
        origin: CLLocationCoordinate2D?,
        locale: Locale = .current
    ) -> String {
        let distanceLabel = formattedDistance(from: origin, to: place.coordinate, locale: locale)
        let locationLabel = formattedPlaceLocation(for: place, inSameCity: false, fallbackToCoordinates: true)
        return [distanceLabel, locationLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func place(from entry: CarPlaySearchEntry) -> Place? {
        switch entry {
        case .saved(let place), .place(let place): place
        case .suggestion: nil
        }
    }

    private static func trimmedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func formattedDistance(
        from origin: CLLocationCoordinate2D?,
        to destination: CLLocationCoordinate2D,
        locale: Locale
    ) -> String? {
        guard let origin, CLLocationCoordinate2DIsValid(origin), CLLocationCoordinate2DIsValid(destination) else {
            return nil
        }
        let meters = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            .distance(from: CLLocation(latitude: destination.latitude, longitude: destination.longitude))
        return compactDistance(meters, locale: locale)
    }

    private static func addressSegments(from address: String, strippingPlaceName placeName: String) -> [String] {
        var segments = address
            .split(separator: ",")
            .compactMap { trimmedNonEmpty(String($0)) }
        let nameKey = normalizedSearchKey(placeName)
        if !nameKey.isEmpty, let first = segments.first, normalizedSearchKey(first) == nameKey {
            segments.removeFirst()
        }
        return segments
    }

    private static func looksLikeStreetSegment(_ segment: String) -> Bool {
        if segment.contains(where: \.isNumber) { return true }
        let folded = normalizedSearchKey(segment)
        let streetPrefixes = ["rue ", "avenue ", "ave ", "boulevard ", "blvd ", "street ", "road ", "chemin "]
        return streetPrefixes.contains { folded.hasPrefix($0) }
    }

    private static func inferredLocality(from address: String, placeName: String) -> String? {
        let segments = addressSegments(from: address, strippingPlaceName: placeName)
        guard !segments.isEmpty else { return nil }
        if segments.count >= 2 && looksLikeStreetSegment(segments[0]) {
            return segments[1]
        }
        return segments[0]
    }

    private static func formattedPlaceLocation(
        for place: Place,
        inSameCity: Bool,
        fallbackToCoordinates: Bool
    ) -> String {
        let nameKey = normalizedSearchKey(place.name)
        let segments = addressSegments(from: place.address, strippingPlaceName: place.name)
        let cleanedAddress = segments.joined(separator: ", ")
        let inferredLoc = inferredLocality(from: place.address, placeName: place.name)
        let locality = trimmedNonEmpty(place.locality)
        let localityKey = locality.map(normalizedSearchKey)

        var street = trimmedNonEmpty(place.streetAddress)
        if street == nil, segments.count >= 2 {
            let candidate = segments[0]
            let candidateKey = normalizedSearchKey(candidate)
            let inferredKey = inferredLoc.map(normalizedSearchKey)
            if candidateKey != inferredKey && (looksLikeStreetSegment(candidate) || (localityKey != nil && candidateKey != localityKey)) {
                street = candidate
            }
        }
        if let s = street, normalizedSearchKey(s) == nameKey {
            street = nil
        }

        var neighbourhood = trimmedNonEmpty(place.neighbourhood)
        if let n = neighbourhood {
            let nKey = normalizedSearchKey(n)
            let sKey = street.map(normalizedSearchKey)
            if nKey.isEmpty || nKey == nameKey || nKey == sKey || nKey == localityKey {
                neighbourhood = nil
            }
        }

        if inSameCity {
            if let street, let neighbourhood {
                return street.count + neighbourhood.count <= 40 ? "\(street), \(neighbourhood)" : street
            }
            if let street { return street }
            if let neighbourhood { return neighbourhood }
        } else {
            if let street, let locality, normalizedSearchKey(locality) != normalizedSearchKey(street) {
                return "\(street), \(locality)"
            }
            if let neighbourhood, let locality {
                return "\(neighbourhood), \(locality)"
            }
        }

        if !cleanedAddress.isEmpty {
            return cleanedAddress
        }
        return fallbackToCoordinates ? place.coordinateLabel : ""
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
