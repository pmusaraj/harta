import AVFoundation
import CarPlay
import CoreLocation
import Foundation
import UIKit

/// Coordinates CarPlay templates, search, EV chargers, trip previews, and turn-by-turn sessions.
@MainActor
final class CarPlayTemplateCoordinator: NSObject, CPMapTemplateDelegate, CPSearchTemplateDelegate, CPInterfaceControllerDelegate, CPSessionConfigurationDelegate {
    private struct BarButtonsState: Equatable {
        let isNavigating: Bool
        let isMuted: Bool
        let isEVLayerEnabled: Bool
        let isKeyboardLimited: Bool
    }

    private weak var interfaceController: CPInterfaceController?
    private let mapController: CarPlayMapViewController
    private let rootMapTemplate = CPMapTemplate()
    private var sessionConfiguration: CPSessionConfiguration?
    private var isKeyboardLimited: Bool {
        sessionConfiguration?.limitedUserInterfaces.contains(.keyboard) ?? false
    }
    private let locationService = LocationService()
    private let searchService: any PlaceSearching
    private let routeService: any RouteProviding
    private let evService: any EVAvailabilityProviding
    private let evAvailability: MapEVAvailabilityModel
    private let navigationSession = NavigationSession.shared
    private let voiceModel: VoiceCommandModel
    private let voiceSearchModel: SearchModel

    private var activeCPNavigationSession: CPNavigationSession?
    private var activeVoiceTemplate: CPVoiceControlTemplate?
    private weak var activeSearchTemplate: CPSearchTemplate?
    private var activeSearchRequestID: UUID?
    private var pendingSearchCompletion: (([CPListItem]) -> Void)?
    private var currentSearchText = ""
    private var lastSearchEntries: [CarPlayNavigationFormatting.CarPlaySearchEntry] = []
    private var lastSearchQuery = ""
    private weak var activeSearchResultsTemplate: CPListTemplate?
    private var searchResultsTask: Task<Void, Never>?
    private var isPoppingSearchTemplate = false
    private var maxSearchListItems: Int {
        let limit = CPListTemplate.maximumItemCount
        return limit > 0 ? min(12, limit) : 12
    }
    private var currentCarPlayNavigationID: UUID?
    private var lastSyncedManeuverKey = ""
    private var shownArrivalBannerForID: UUID?
    private var followsUserWhileBrowsing = true
    private var isEVLayerEnabled = false
    private var lastEVRequestCoordinate: CLLocationCoordinate2D?
    private var lastMapButtonsNavigating: Bool?
    private var lastBarButtonsState: BarButtonsState?

    private var searchTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?
    private var voiceObservationTask: Task<Void, Never>?
    private var autoRecenterTask: Task<Void, Never>?
    private static let autoRecenterDelay: Duration = .seconds(10)

    init(
        interfaceController: CPInterfaceController,
        mapController: CarPlayMapViewController,
        searchService: any PlaceSearching = StadiaSearchService(),
        routeService: any RouteProviding = HybridRoutingService(),
        evService: any EVAvailabilityProviding = TomTomEVAvailabilityService()
    ) {
        self.interfaceController = interfaceController
        self.mapController = mapController
        self.searchService = searchService
        self.routeService = routeService
        self.evService = evService
        self.evAvailability = MapEVAvailabilityModel(service: evService)
        self.voiceModel = VoiceCommandModel()
        self.voiceSearchModel = SearchModel(service: searchService)
        super.init()
    }

    func start() {
        interfaceController?.delegate = self
        sessionConfiguration = CPSessionConfiguration(delegate: self)
        rootMapTemplate.mapDelegate = self
        rootMapTemplate.guidanceBackgroundColor = HartaColors.carPlayGuidanceBackground
        rootMapTemplate.automaticallyHidesNavigationBar = navigationSession.isNavigating
        rootMapTemplate.hidesButtonsWithNavigationBar = false
        updateMapButtons(isNavigating: navigationSession.isNavigating)
        updateBarButtons(
            isNavigating: navigationSession.isNavigating,
            isMuted: navigationSession.activeNavigation?.isMuted ?? true,
            isEVLayerEnabled: isEVLayerEnabled
        )

        interfaceController?.setRootTemplate(rootMapTemplate, animated: false) { _, _ in }

        locationService.startTracking(requestPermission: true)
        observeStateChanges()
    }

    func stop() {
        cancelVoiceSearch(dismissTemplate: false)
        cancelSearchState(detachDelegate: true)
        cancelSearchResultsLoading()
        previewTask?.cancel()
        previewTask = nil
        evAvailability.clear()
        lastEVRequestCoordinate = nil
        observationTask?.cancel()
        observationTask = nil
        autoRecenterTask?.cancel()
        autoRecenterTask = nil
        activeCPNavigationSession = nil
        sessionConfiguration?.delegate = nil
        sessionConfiguration = nil
        locationService.stop()
        interfaceController?.delegate = nil
        rootMapTemplate.mapDelegate = nil
        mapController.teardown()
    }

    func handleLaunchAction(_ action: CarPlayNavigationFormatting.CarPlayLaunchAction) {
        let performAction: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            switch action {
            case .voice:
                self.presentVoiceSearch()
            case .search:
                self.presentSearch()
            case .navigate:
                break
            }
        }
        let runAction: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.cancelVoiceSearch(dismissTemplate: false)
            self.cancelSearchState(detachDelegate: true)
            self.cancelSearchResultsLoading()
            if (self.interfaceController?.templates.count ?? 0) > 1 {
                self.interfaceController?.popToRootTemplate(animated: false) { _, _ in
                    Task { @MainActor in
                        performAction()
                    }
                }
            } else {
                performAction()
            }
        }
        if interfaceController?.presentedTemplate != nil {
            interfaceController?.dismissTemplate(animated: false) { _, _ in
                Task { @MainActor in
                    runAction()
                }
            }
        } else {
            runAction()
        }
    }

    // MARK: - CPSessionConfigurationDelegate

    func sessionConfiguration(
        _ sessionConfiguration: CPSessionConfiguration,
        limitedUserInterfacesChanged limitedUserInterfaces: CPLimitableUserInterface
    ) {
        updateBarButtons(
            isNavigating: navigationSession.isNavigating,
            isMuted: navigationSession.activeNavigation?.isMuted ?? true,
            isEVLayerEnabled: isEVLayerEnabled
        )
        if limitedUserInterfaces.contains(.keyboard) {
            dismissSearchForKeyboardLimitation()
        }
    }

    // MARK: - Chrome Configuration

    private func updateMapButtons(isNavigating: Bool) {
        guard lastMapButtonsNavigating != isNavigating else { return }
        lastMapButtonsNavigating = isNavigating

        let zoomInButton = CPMapButton { [weak self] _ in
            guard let self else { return }
            if self.navigationSession.isNavigating {
                if self.navigationSession.activeNavigation?.followsLocation == false {
                    self.pauseNavigationFollowingAndScheduleRecenter()
                }
            } else {
                self.followsUserWhileBrowsing = false
            }
            self.mapController.zoomIn()
        }
        zoomInButton.image = symbolImage("plus")

        let zoomOutButton = CPMapButton { [weak self] _ in
            guard let self else { return }
            if self.navigationSession.isNavigating {
                if self.navigationSession.activeNavigation?.followsLocation == false {
                    self.pauseNavigationFollowingAndScheduleRecenter()
                }
            } else {
                self.followsUserWhileBrowsing = false
            }
            self.mapController.zoomOut()
        }
        zoomOutButton.image = symbolImage("minus")

        if isNavigating {
            rootMapTemplate.mapButtons = [zoomInButton, zoomOutButton]
            return
        }

        let recenterButton = CPMapButton { [weak self] _ in
            guard let self else { return }
            self.followsUserWhileBrowsing = true
            if let fix = self.locationService.fix {
                self.mapController.locate(fix.coordinate, heading: fix.course, zoom: 15, animated: true)
            }
        }
        recenterButton.image = symbolImage("location.fill")

        rootMapTemplate.mapButtons = [recenterButton, zoomInButton, zoomOutButton]
    }

    private func updateBarButtons(isNavigating: Bool, isMuted: Bool, isEVLayerEnabled: Bool) {
        let state = BarButtonsState(
            isNavigating: isNavigating,
            isMuted: isMuted,
            isEVLayerEnabled: isEVLayerEnabled,
            isKeyboardLimited: isKeyboardLimited
        )
        if lastBarButtonsState == state {
            return
        }
        lastBarButtonsState = state
        rootMapTemplate.automaticallyHidesNavigationBar = isNavigating

        if isNavigating {
            let endButton = CPBarButton(title: "End") { [weak self] _ in
                self?.endNavigation()
            }
            rootMapTemplate.leadingNavigationBarButtons = [endButton]

            let voiceTitle = isMuted ? "Voice Off" : "Voice On"
            let voiceButton = CPBarButton(title: voiceTitle) { [weak self] _ in
                self?.navigationSession.activeNavigation?.toggleMute()
            }
            rootMapTemplate.trailingNavigationBarButtons = [voiceButton]
            return
        }

        let savedButton = CPBarButton(title: "Saved") { [weak self] _ in
            self?.presentSavedPlaces()
        }
        let chargersButton = CPBarButton(
            image: CarPlayNavigationFormatting.evToggleBarButtonImage(isActive: isEVLayerEnabled)
        ) { [weak self] _ in
            self?.toggleEVChargersLayer()
        }
        let voiceButton = CPBarButton(image: symbolImage("mic.fill") ?? UIImage()) { [weak self] _ in
            self?.presentVoiceSearch()
        }
        var trailingButtons: [CPBarButton] = [voiceButton]
        if CarPlayNavigationFormatting.showsKeyboardSearchButton(isKeyboardLimited: state.isKeyboardLimited) {
            let searchButton = CPBarButton(image: symbolImage("magnifyingglass") ?? UIImage()) { [weak self] _ in
                self?.presentSearch()
            }
            trailingButtons.append(searchButton)
        }

        rootMapTemplate.leadingNavigationBarButtons = [savedButton, chargersButton]
        rootMapTemplate.trailingNavigationBarButtons = trailingButtons
    }

    private func symbolImage(_ name: String) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
    }

    // MARK: - Saved Places

    private func presentSavedPlaces() {
        let origin = bestOriginCoordinate()
        let savedPlaces = Array(FamilyMapStore.shared.activeStore.places.prefix(maxSearchListItems))
        let items: [CPListItem] = savedPlaces.map { place in
            let item = CPListItem(
                text: place.name,
                detailText: CarPlayNavigationFormatting.savedPlaceSubtitle(for: place, origin: origin)
            )
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                completion()
                guard let self else { return }
                if (self.interfaceController?.templates.count ?? 0) > 1 {
                    self.interfaceController?.popToRootTemplate(animated: true) { [weak self] _, _ in
                        Task { @MainActor [weak self] in
                            self?.previewRoute(to: place)
                        }
                    }
                } else {
                    self.previewRoute(to: place)
                }
            }
            return item
        }

        let emptyHint = items.isEmpty
            ? [makeStatusItem(title: "No saved places", detail: "Save destinations in Harta on iPhone.")]
            : items

        let title = FamilyMapStore.shared.showingFamily ? "Shared Map" : "Saved"
        let template = CPListTemplate(title: title, sections: [CPListSection(items: emptyHint)])
        interfaceController?.pushTemplate(template, animated: true) { _, _ in }
    }

    // MARK: - EV Chargers

    private func toggleEVChargersLayer() {
        isEVLayerEnabled.toggle()
        updateBarButtons(
            isNavigating: navigationSession.isNavigating,
            isMuted: navigationSession.activeNavigation?.isMuted ?? true,
            isEVLayerEnabled: isEVLayerEnabled
        )
        if isEVLayerEnabled {
            mapController.updateLiveEVStations(evAvailability.stations, showEVLayer: true)
            refreshEVChargersAroundUser(force: true)
        } else {
            evAvailability.clear()
            lastEVRequestCoordinate = nil
            mapController.updateLiveEVStations([], showEVLayer: false)
        }
    }

    private func refreshEVChargersAroundUser(force: Bool = false) {
        guard isEVLayerEnabled else { return }
        let origin = bestOriginCoordinate()
        let movedFarEnough: Bool
        if let lastEVRequestCoordinate {
            let current = CLLocation(latitude: origin.latitude, longitude: origin.longitude)
            let previous = CLLocation(latitude: lastEVRequestCoordinate.latitude, longitude: lastEVRequestCoordinate.longitude)
            movedFarEnough = current.distance(from: previous) > 300
        } else {
            movedFarEnough = true
        }
        guard force || (!evAvailability.isChecking && movedFarEnough) else { return }
        lastEVRequestCoordinate = origin
        evAvailability.checkArea(latitude: origin.latitude, longitude: origin.longitude, zoom: mapController.zoomLevel)
    }

    // MARK: - Search

    private func completePendingSearch(with items: [CPListItem], for requestID: UUID? = nil) {
        if let requestID, activeSearchRequestID != requestID {
            return
        }
        let completion = pendingSearchCompletion
        pendingSearchCompletion = nil
        activeSearchRequestID = nil
        completion?(items)
    }

    private func cancelSearchState(detachDelegate: Bool) {
        searchTask?.cancel()
        searchTask = nil
        completePendingSearch(with: [])
        lastSearchEntries = []
        lastSearchQuery = ""
        if detachDelegate {
            currentSearchText = ""
            activeSearchTemplate?.delegate = nil
            activeSearchTemplate = nil
        }
    }

    private func cancelSearchResultsLoading() {
        searchResultsTask?.cancel()
        searchResultsTask = nil
        activeSearchResultsTemplate = nil
    }

    private func matchingSavedPlaces(for query: String) -> [Place] {
        Array(
            FamilyMapStore.shared.activeStore.places.filter {
                $0.name.localizedCaseInsensitiveContains(query)
                    || $0.address.localizedCaseInsensitiveContains(query)
            }
            .prefix(4)
        )
    }

    private func fetchSearchEntries(
        query: String,
        savedMatches: [Place],
        origin: CLLocationCoordinate2D
    ) async throws -> [CarPlayNavigationFormatting.CarPlaySearchEntry] {
        let suggestions = try await searchService.suggestions(
            query: query,
            latitude: origin.latitude,
            longitude: origin.longitude
        )
        try Task.checkCancellation()

        let onlineEntries: [CarPlayNavigationFormatting.CarPlaySearchEntry]
        if suggestions.isEmpty {
            let places = try await searchService.search(
                query: query,
                latitude: origin.latitude,
                longitude: origin.longitude
            )
            try Task.checkCancellation()
            onlineEntries = places.map(CarPlayNavigationFormatting.CarPlaySearchEntry.place)
        } else {
            let toResolve = CarPlayNavigationFormatting.suggestionsNeedingDetails(
                suggestions: suggestions,
                savedPlaces: savedMatches,
                limit: 6
            )
            let resolvedByID: [String: Place]
            if toResolve.isEmpty {
                resolvedByID = [:]
            } else {
                let resolved = (try? await searchService.resolve(toResolve)) ?? []
                try Task.checkCancellation()
                resolvedByID = Dictionary(resolved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            }
            onlineEntries = suggestions.map { suggestion in
                if let resolved = resolvedByID[suggestion.id] {
                    .place(resolved)
                } else {
                    .suggestion(suggestion)
                }
            }
        }

        let deduplicated = CarPlayNavigationFormatting.deduplicateSearchEntries(
            saved: savedMatches,
            online: onlineEntries
        )
        return Array(deduplicated.prefix(maxSearchListItems))
    }

    private func makeSearchTemplateItems(
        from entries: [CarPlayNavigationFormatting.CarPlaySearchEntry],
        origin: CLLocationCoordinate2D
    ) -> [CPListItem] {
        let subtitles = CarPlayNavigationFormatting.searchSubtitles(for: entries, origin: origin)
        return zip(entries, subtitles).map { entry, subtitle in
            let item = CPListItem(text: entry.name, detailText: subtitle)
            switch entry {
            case .saved(let place), .place(let place):
                item.userInfo = place
            case .suggestion(let suggestion):
                item.userInfo = suggestion
            }
            return item
        }
    }

    private func makeListTemplateItems(
        from entries: [CarPlayNavigationFormatting.CarPlaySearchEntry],
        origin: CLLocationCoordinate2D
    ) -> [CPListItem] {
        let subtitles = CarPlayNavigationFormatting.searchSubtitles(for: entries, origin: origin)
        return zip(entries, subtitles).map { entry, subtitle in
            let item = CPListItem(text: entry.name, detailText: subtitle)
            item.accessoryType = .disclosureIndicator
            switch entry {
            case .saved(let place), .place(let place):
                item.handler = { [weak self] _, completion in
                    completion()
                    guard let self else { return }
                    if (self.interfaceController?.templates.count ?? 0) > 1 {
                        self.interfaceController?.popToRootTemplate(animated: true) { [weak self] _, _ in
                            Task { @MainActor [weak self] in
                                self?.previewRoute(to: place)
                            }
                        }
                    } else {
                        self.previewRoute(to: place)
                    }
                }
            case .suggestion(let suggestion):
                item.handler = { [weak self] _, completion in
                    guard let self else {
                        completion()
                        return
                    }
                    self.resolveAndPreview(suggestion, completion: completion)
                }
            }
            return item
        }
    }

    private func makeStatusItem(title: String, detail: String? = nil) -> CPListItem {
        let item = CPListItem(text: title, detailText: detail)
        item.isEnabled = false
        return item
    }

    private func pushAfterPoppingSearch(_ template: CPListTemplate) {
        activeSearchResultsTemplate = template
        if (interfaceController?.templates.count ?? 0) > 1 {
            interfaceController?.popToRootTemplate(animated: false) { [weak self] success, _ in
                Task { @MainActor [weak self] in
                    guard let self, self.activeSearchResultsTemplate === template else { return }
                    if success || (self.interfaceController?.templates.count ?? 0) <= 1 {
                        self.interfaceController?.pushTemplate(template, animated: true) { _, _ in }
                    }
                }
            }
        } else {
            interfaceController?.pushTemplate(template, animated: true) { _, _ in }
        }
    }

    private func dismissSearchForKeyboardLimitation() {
        let hasSearchOnStack = activeSearchTemplate != nil
            || (interfaceController?.templates.contains(where: { $0 is CPSearchTemplate }) ?? false)
        cancelSearchState(detachDelegate: true)
        guard hasSearchOnStack,
              !isPoppingSearchTemplate,
              let interfaceController,
              interfaceController.templates.count > 1 else {
            return
        }
        isPoppingSearchTemplate = true
        interfaceController.popToRootTemplate(animated: true) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.isPoppingSearchTemplate = false
            }
        }
    }

    private func presentSearch() {
        if CarPlayNavigationFormatting.effectiveSearchAction(isKeyboardLimited: isKeyboardLimited) == .voice {
            presentVoiceSearch()
            return
        }
        guard activeSearchTemplate == nil,
              !(interfaceController?.topTemplate is CPSearchTemplate),
              interfaceController?.presentedTemplate == nil,
              !isPoppingSearchTemplate else {
            return
        }
        let searchTemplate = CPSearchTemplate()
        searchTemplate.delegate = self
        activeSearchTemplate = searchTemplate
        interfaceController?.pushTemplate(searchTemplate, animated: true) { [weak self] success, _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeSearchTemplate === searchTemplate else { return }
                if !success {
                    self.cancelSearchState(detachDelegate: true)
                } else if self.isKeyboardLimited {
                    self.dismissSearchForKeyboardLimitation()
                }
            }
        }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        searchTask?.cancel()
        searchTask = nil
        completePendingSearch(with: [])

        guard !isKeyboardLimited, activeSearchTemplate === searchTemplate else {
            completionHandler([])
            if isKeyboardLimited {
                dismissSearchForKeyboardLimitation()
            }
            return
        }

        currentSearchText = searchText
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            lastSearchEntries = []
            lastSearchQuery = ""
            completionHandler([])
            return
        }

        let origin = bestOriginCoordinate()
        let savedMatches = matchingSavedPlaces(for: trimmed)
        if trimmed.count == 2 {
            let entries = savedMatches.map(CarPlayNavigationFormatting.CarPlaySearchEntry.saved)
            lastSearchEntries = entries
            lastSearchQuery = ""
            completionHandler(makeSearchTemplateItems(from: entries, origin: origin))
            return
        }

        let requestID = UUID()
        activeSearchRequestID = requestID
        pendingSearchCompletion = completionHandler

        searchTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(350))
            } catch {
                self?.completePendingSearch(with: [], for: requestID)
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isKeyboardLimited,
                  self.activeSearchTemplate === searchTemplate else {
                self?.completePendingSearch(with: [], for: requestID)
                return
            }

            let entries: [CarPlayNavigationFormatting.CarPlaySearchEntry]
            do {
                entries = try await self.fetchSearchEntries(
                    query: trimmed,
                    savedMatches: savedMatches,
                    origin: origin
                )
            } catch is CancellationError {
                self.completePendingSearch(with: [], for: requestID)
                return
            } catch {
                entries = savedMatches.map(CarPlayNavigationFormatting.CarPlaySearchEntry.saved)
            }

            guard !Task.isCancelled,
                  !self.isKeyboardLimited,
                  self.activeSearchTemplate === searchTemplate else {
                self.completePendingSearch(with: [], for: requestID)
                return
            }

            self.lastSearchEntries = entries
            self.lastSearchQuery = trimmed
            let items = self.makeSearchTemplateItems(from: entries, origin: origin)
            self.completePendingSearch(with: items, for: requestID)
        }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        cancelSearchState(detachDelegate: false)

        if let place = item.userInfo as? Place {
            completionHandler()
            cancelSearchState(detachDelegate: true)
            if (interfaceController?.templates.count ?? 0) > 1 {
                interfaceController?.popToRootTemplate(animated: true) { [weak self] _, _ in
                    Task { @MainActor [weak self] in
                        self?.previewRoute(to: place)
                    }
                }
            } else {
                previewRoute(to: place)
            }
            return
        }

        if let suggestion = item.userInfo as? PlaceSuggestion {
            resolveAndPreview(suggestion, completion: completionHandler)
            return
        }

        completionHandler()
    }

    private func resolveAndPreview(_ suggestion: PlaceSuggestion, completion: @escaping () -> Void) {
        let capturedSearchService = searchService
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            guard let self else {
                completion()
                return
            }
            do {
                let resolved = try await capturedSearchService.resolve(suggestion)
                guard !Task.isCancelled else {
                    completion()
                    return
                }
                completion()
                self.cancelSearchState(detachDelegate: true)
                if (self.interfaceController?.templates.count ?? 0) > 1 {
                    self.interfaceController?.popToRootTemplate(animated: true) { [weak self] _, _ in
                        Task { @MainActor [weak self] in
                            self?.previewRoute(to: resolved)
                        }
                    }
                } else {
                    self.previewRoute(to: resolved)
                }
            } catch is CancellationError {
                completion()
            } catch {
                completion()
                guard !Task.isCancelled else { return }
                let message = error.localizedDescription
                if (self.interfaceController?.templates.count ?? 0) > 1 {
                    self.cancelSearchState(detachDelegate: true)
                    self.interfaceController?.popToRootTemplate(animated: true) { [weak self] _, _ in
                        Task { @MainActor [weak self] in
                            self?.presentAlert(title: "Place Unavailable", message: message)
                        }
                    }
                } else {
                    self.presentAlert(title: "Place Unavailable", message: message)
                }
            }
        }
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        if isKeyboardLimited {
            dismissSearchForKeyboardLimitation()
            return
        }
        let query = currentSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cachedEntries = lastSearchEntries
        let cachedQuery = lastSearchQuery
        cancelSearchState(detachDelegate: true)
        cancelSearchResultsLoading()

        guard query.count >= 2 else {
            if (interfaceController?.templates.count ?? 0) > 1 {
                interfaceController?.popToRootTemplate(animated: true) { _, _ in }
            }
            return
        }

        let origin = bestOriginCoordinate()
        let matchesCachedQuery = !cachedEntries.isEmpty
            && CarPlayNavigationFormatting.normalizedSearchKey(cachedQuery) == CarPlayNavigationFormatting.normalizedSearchKey(query)
        if matchesCachedQuery {
            let items = makeListTemplateItems(from: cachedEntries, origin: origin)
            let template = CPListTemplate(title: query, sections: [CPListSection(items: items)])
            pushAfterPoppingSearch(template)
            return
        }

        let savedMatches = matchingSavedPlaces(for: query)
        let savedEntries = savedMatches.map(CarPlayNavigationFormatting.CarPlaySearchEntry.saved)
        let initialItems = makeListTemplateItems(from: savedEntries, origin: origin) + [makeStatusItem(title: "Searching…")]
        let template = CPListTemplate(title: query, sections: [CPListSection(items: initialItems)])
        pushAfterPoppingSearch(template)

        searchResultsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let entries = try await self.fetchSearchEntries(
                    query: query,
                    savedMatches: savedMatches,
                    origin: origin
                )
                guard self.activeSearchResultsTemplate === template, !Task.isCancelled else { return }
                let items = entries.isEmpty
                    ? [self.makeStatusItem(title: "No Places Found", detail: "Try another name or address.")]
                    : self.makeListTemplateItems(from: entries, origin: origin)
                template.updateSections([CPListSection(items: items)])
            } catch is CancellationError {
                return
            } catch {
                guard self.activeSearchResultsTemplate === template, !Task.isCancelled else { return }
                let items = savedEntries.isEmpty
                    ? [self.makeStatusItem(title: "Search Unavailable", detail: "Check your connection and try again.")]
                    : self.makeListTemplateItems(from: savedEntries, origin: origin)
                template.updateSections([CPListSection(items: items)])
            }
        }
    }

    // MARK: - Voice Search

    func templateDidAppear(_ aTemplate: CPTemplate, animated: Bool) {
        if aTemplate is CPSearchTemplate && isKeyboardLimited {
            dismissSearchForKeyboardLimitation()
        }
    }

    func templateWillDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        if aTemplate is CPSearchTemplate || aTemplate === activeSearchTemplate {
            cancelSearchState(detachDelegate: false)
        }
    }

    func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        if let activeVoiceTemplate, aTemplate === activeVoiceTemplate {
            cancelVoiceSearch(dismissTemplate: false)
        }
        if aTemplate is CPSearchTemplate || aTemplate === activeSearchTemplate {
            cancelSearchState(detachDelegate: true)
        }
        if let activeSearchResultsTemplate, aTemplate === activeSearchResultsTemplate {
            cancelSearchResultsLoading()
        }
    }

    private func presentVoiceSearch() {
        cancelVoiceSearch(dismissTemplate: false)

        if AVAudioApplication.shared.recordPermission == .denied {
            presentAlert(
                title: "Microphone Access Needed",
                message: VoiceCommandError.microphoneDenied.localizedDescription
            )
            return
        }

        let startsWithPermissionPrompt = AVAudioApplication.shared.recordPermission == .undetermined
        let template = CarPlayNavigationFormatting.voiceControlTemplate(
            startsWithPermissionPrompt: startsWithPermissionPrompt
        )
        activeVoiceTemplate = template

        interfaceController?.presentTemplate(template, animated: true) { [weak self] success, _ in
            Task { @MainActor [weak self] in
                guard let self, success, self.activeVoiceTemplate === template else {
                    self?.activeVoiceTemplate = nil
                    return
                }
                let origin = self.bestOriginCoordinate()
                self.voiceModel.start(
                    store: FamilyMapStore.shared.activeStore,
                    search: self.voiceSearchModel,
                    latitude: origin.latitude,
                    longitude: origin.longitude,
                    currentLocation: { [weak self] in self?.locationService.fix }
                )
                self.observeVoiceSearch(template: template)
            }
        }
    }

    private func observeVoiceSearch(template: CPVoiceControlTemplate) {
        voiceObservationTask?.cancel()
        voiceObservationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.activeVoiceTemplate === template else { return }
                let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                withObservationTracking {
                    _ = self.voiceModel.status
                    _ = self.voiceModel.errorMessage
                    _ = self.voiceModel.selection
                    _ = self.voiceModel.candidates
                    _ = self.voiceModel.command
                    _ = self.voiceSearchModel.isSearching
                    _ = self.voiceSearchModel.hasSearched
                    _ = self.voiceSearchModel.results
                    _ = self.voiceSearchModel.suggestions
                    _ = self.voiceSearchModel.errorMessage
                } onChange: {
                    continuation.finish()
                }

                if self.handleVoiceSearchUpdate(template: template) {
                    return
                }

                await withTaskCancellationHandler {
                    for await _ in stream {}
                } onCancel: {
                    continuation.finish()
                }
            }
        }
    }

    private func handleVoiceSearchUpdate(template: CPVoiceControlTemplate) -> Bool {
        if let selection = voiceModel.selection {
            finishVoiceSearchAndDismiss {
                self.previewRoute(to: selection.place)
            }
            return true
        }
        if !voiceModel.candidates.isEmpty {
            let places = voiceModel.candidates
            finishVoiceSearchAndDismiss {
                self.presentVoiceResults(places: places, suggestions: [], title: "Choose Destination")
            }
            return true
        }
        if let error = voiceModel.errorMessage {
            finishVoiceSearchAndDismiss {
                self.presentAlert(title: "Voice Search", message: error)
            }
            return true
        }
        if voiceSearchModel.hasSearched && !voiceSearchModel.isSearching {
            let places = voiceSearchModel.results
            let suggestions = voiceSearchModel.suggestions
            if !places.isEmpty || !suggestions.isEmpty {
                let queryTitle = voiceModel.command?.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let title = queryTitle.isEmpty ? "Voice Results" : queryTitle
                finishVoiceSearchAndDismiss {
                    self.presentVoiceResults(places: places, suggestions: suggestions, title: title)
                }
            } else if let error = voiceSearchModel.errorMessage {
                finishVoiceSearchAndDismiss {
                    self.presentAlert(title: "Voice Search", message: error)
                }
            } else {
                finishVoiceSearchAndDismiss {
                    self.presentAlert(title: "No Places Found", message: "Try saying another place name or address.")
                }
            }
            return true
        }

        let targetID = CarPlayNavigationFormatting.voiceControlStateID(
            for: voiceModel.status,
            isSearching: voiceSearchModel.isSearching
        ).rawValue
        if template.activeStateIdentifier != targetID {
            template.activateVoiceControlState(withIdentifier: targetID)
        }
        return false
    }

    private func finishVoiceSearchAndDismiss(then action: @escaping @MainActor () -> Void) {
        voiceObservationTask?.cancel()
        voiceObservationTask = nil
        activeVoiceTemplate = nil
        voiceModel.cancel()
        voiceSearchModel.cancel()
        if let interfaceController {
            interfaceController.dismissTemplate(animated: true) { _, _ in
                Task { @MainActor in
                    action()
                }
            }
        } else {
            action()
        }
    }

    private func cancelVoiceSearch(dismissTemplate: Bool) {
        voiceObservationTask?.cancel()
        voiceObservationTask = nil
        voiceModel.cancel()
        voiceSearchModel.cancel()
        let hadActiveTemplate = activeVoiceTemplate != nil
        activeVoiceTemplate = nil
        if dismissTemplate && hadActiveTemplate {
            interfaceController?.dismissTemplate(animated: true) { _, _ in }
        }
    }

    private func presentVoiceResults(places: [Place], suggestions: [PlaceSuggestion] = [], title: String) {
        cancelSearchResultsLoading()
        let origin = bestOriginCoordinate()
        let savedIDs = Set(FamilyMapStore.shared.activeStore.places.map(\.id))
        let savedPlaces = places.filter { savedIDs.contains($0.id) }
        let otherPlaces = places.filter { !savedIDs.contains($0.id) }
        let initialOnline = otherPlaces.map(CarPlayNavigationFormatting.CarPlaySearchEntry.place)
            + suggestions.map(CarPlayNavigationFormatting.CarPlaySearchEntry.suggestion)
        let initialEntries = Array(
            CarPlayNavigationFormatting.deduplicateSearchEntries(saved: savedPlaces, online: initialOnline)
                .prefix(maxSearchListItems)
        )
        let initialItems = makeListTemplateItems(from: initialEntries, origin: origin)
        let template = CPListTemplate(title: title, sections: [CPListSection(items: initialItems)])
        activeSearchResultsTemplate = template
        interfaceController?.pushTemplate(template, animated: true) { _, _ in }

        let toResolve = CarPlayNavigationFormatting.suggestionsNeedingDetails(
            suggestions: suggestions,
            savedPlaces: places,
            limit: 6
        )
        guard !toResolve.isEmpty else { return }

        searchResultsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let resolved = (try? await self.searchService.resolve(toResolve)) ?? []
            guard self.activeSearchResultsTemplate === template,
                  !Task.isCancelled,
                  !resolved.isEmpty else {
                return
            }
            let resolvedByID = Dictionary(resolved.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let enrichedSuggestions: [CarPlayNavigationFormatting.CarPlaySearchEntry] = suggestions.map { suggestion in
                if let place = resolvedByID[suggestion.id] {
                    .place(place)
                } else {
                    .suggestion(suggestion)
                }
            }
            let enrichedOnline = otherPlaces.map(CarPlayNavigationFormatting.CarPlaySearchEntry.place) + enrichedSuggestions
            let enrichedEntries = Array(
                CarPlayNavigationFormatting.deduplicateSearchEntries(saved: savedPlaces, online: enrichedOnline)
                    .prefix(self.maxSearchListItems)
            )
            template.updateSections([CPListSection(items: self.makeListTemplateItems(from: enrichedEntries, origin: origin))])
        }
    }

    // MARK: - Trip Preview & Active Turn-by-Turn

    private func previewRoute(to destination: Place) {
        previewTask?.cancel()
        followsUserWhileBrowsing = false
        mapController.focus(on: destination)

        let originCoord = bestOriginCoordinate()
        let origin = Place(
            id: "carplay-origin",
            name: "Current Location",
            address: "",
            latitude: originCoord.latitude,
            longitude: originCoord.longitude
        )

        let capturedRouteService = routeService
        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let route = try await capturedRouteService.route(from: origin, to: destination, mode: .driving)
                guard !Task.isCancelled else { return }
                self.mapController.showRoute(route, fitBounds: true, animated: true)

                let trip = CarPlayNavigationFormatting.trip(from: origin, to: destination, route: route)
                let textConfig = CPTripPreviewTextConfiguration(
                    startButtonTitle: "Go",
                    additionalRoutesButtonTitle: nil,
                    overviewButtonTitle: nil
                )
                self.rootMapTemplate.showTripPreviews([trip], textConfiguration: textConfig)
                let estimates = CarPlayNavigationFormatting.travelEstimates(
                    distanceMeters: route.kilometers * 1_000,
                    durationSeconds: route.seconds
                )
                self.rootMapTemplate.updateEstimates(estimates, for: trip)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.presentAlert(title: "Route Unavailable", message: error.localizedDescription)
            }
        }
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, selectedPreviewFor trip: CPTrip, using routeChoice: CPRouteChoice) {
        if let route = routeChoice.userInfo as? MapRoute {
            mapController.showRoute(route, fitBounds: true, animated: true)
        }
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, startedTrip trip: CPTrip, using routeChoice: CPRouteChoice) {
        mapTemplate.hideTripPreviews()
        guard let destination = trip.userInfo as? Place else { return }
        let model = navigationSession.start(destination: destination, mode: .driving)
        beginCPNavigationSession(with: trip, for: model)
    }

    func mapTemplateDidCancelNavigation(_ mapTemplate: CPMapTemplate) {
        endNavigation()
    }

    private func endNavigation() {
        autoRecenterTask?.cancel()
        autoRecenterTask = nil
        activeCPNavigationSession?.cancelTrip()
        activeCPNavigationSession = nil
        currentCarPlayNavigationID = nil
        lastSyncedManeuverKey = ""
        shownArrivalBannerForID = nil
        navigationSession.stop()
        mapController.setNavigating(false)
        mapController.showRoute(nil, fitBounds: false)
        mapController.clearSelection()
        followsUserWhileBrowsing = true
        if let fix = locationService.fix {
            mapController.locate(fix.coordinate, heading: fix.course, animated: true)
        }
        updateMapButtons(isNavigating: false)
        updateBarButtons(isNavigating: false, isMuted: true, isEVLayerEnabled: isEVLayerEnabled)
    }

    // MARK: - Pan & Zoom Delegate

    func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        pauseFollowingOnUserInteraction()
        mapController.pan(in: direction)
    }

    func mapTemplateDidBeginPanGesture(_ mapTemplate: CPMapTemplate) {
        pauseFollowingOnUserInteraction()
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity: CGPoint) {
        pauseFollowingOnUserInteraction()
        mapController.pan(by: translation)
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didEndPanGestureWithVelocity velocity: CGPoint) {
        if navigationSession.isNavigating {
            pauseNavigationFollowingAndScheduleRecenter()
        }
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdateZoomGestureWithCenter center: CGPoint, scale: CGFloat, velocity: CGFloat) {
        pauseFollowingOnUserInteraction()
        mapController.zoom(by: scale)
    }

    private func pauseFollowingOnUserInteraction() {
        if navigationSession.isNavigating {
            pauseNavigationFollowingAndScheduleRecenter()
        } else {
            followsUserWhileBrowsing = false
        }
    }

    private func pauseNavigationFollowingAndScheduleRecenter() {
        guard let nav = navigationSession.activeNavigation else { return }
        nav.followsLocation = false
        autoRecenterTask?.cancel()
        autoRecenterTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: Self.autoRecenterDelay)
            } catch {
                return
            }
            guard let self, !Task.isCancelled,
                  let activeNav = self.navigationSession.activeNavigation,
                  activeNav.id == nav.id else { return }
            activeNav.recenter()
            if let coord = activeNav.coordinate {
                self.mapController.followNavigation(coordinate: coord, heading: activeNav.course, animated: true)
            }
        }
    }

    // MARK: - Navigation Observation Sync

    private func observeStateChanges() {
        observationTask?.cancel()
        observationTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
                withObservationTracking {
                    self.trackObservedProperties()
                } onChange: {
                    continuation.finish()
                }

                self.syncStateToCarPlay()

                await withTaskCancellationHandler {
                    for await _ in stream {}
                } onCancel: {
                    continuation.finish()
                }
            }
        }
    }

    private func trackObservedProperties() {
        _ = locationService.fix?.timestamp
        _ = locationService.fix?.course
        _ = navigationSession.lastArrival?.navigationID
        _ = evAvailability.stations.count
        _ = evAvailability.lastCheckedCoordinate?.latitude
        _ = evAvailability.lastCheckedCoordinate?.longitude
        if let nav = navigationSession.activeNavigation {
            _ = nav.id
            _ = nav.isPreparing
            _ = nav.arrived
            _ = nav.isMuted
            _ = nav.instruction
            _ = nav.maneuverSymbol
            _ = nav.maneuverDistanceMeters
            _ = nav.remainingDistanceMeters
            _ = nav.remainingDurationSeconds
            _ = nav.rerouting
            _ = nav.errorMessage
            _ = nav.coordinate?.latitude
            _ = nav.coordinate?.longitude
            _ = nav.course
            _ = nav.followsLocation
            _ = nav.directions.route?.id
            _ = nav.directions.hasRouteProgress
            _ = nav.directions.routeProgressVersion
        }
    }

    private func syncStateToCarPlay() {
        if isEVLayerEnabled {
            mapController.updateLiveEVStations(evAvailability.stations, showEVLayer: true)
            refreshEVChargersAroundUser(force: false)
        } else {
            mapController.updateLiveEVStations([], showEVLayer: false)
        }

        guard let nav = navigationSession.activeNavigation else {
            autoRecenterTask?.cancel()
            autoRecenterTask = nil
            var arrivedEvent: NavigationSession.ArrivalEvent?
            if let activeID = currentCarPlayNavigationID {
                if let event = navigationSession.lastArrival, event.navigationID == activeID {
                    if shownArrivalBannerForID != activeID {
                        arrivedEvent = event
                    }
                    activeCPNavigationSession?.finishTrip()
                } else {
                    activeCPNavigationSession?.cancelTrip()
                }
                activeCPNavigationSession = nil
                currentCarPlayNavigationID = nil
                lastSyncedManeuverKey = ""
                shownArrivalBannerForID = nil
                mapController.showRoute(nil, fitBounds: false)
                mapController.clearSelection()
                followsUserWhileBrowsing = true
            }
            mapController.setNavigating(false)
            updateMapButtons(isNavigating: false)
            updateBarButtons(isNavigating: false, isMuted: true, isEVLayerEnabled: isEVLayerEnabled)
            if let fix = locationService.fix {
                if followsUserWhileBrowsing {
                    mapController.locate(fix.coordinate, heading: fix.course, animated: true)
                } else {
                    mapController.updateUserLocation(fix.coordinate)
                }
            }
            if let arrivedEvent {
                presentArrivalAlert(for: arrivedEvent.destination)
            }
            return
        }

        if nav.arrived {
            autoRecenterTask?.cancel()
            autoRecenterTask = nil
            mapController.setNavigating(false)
            updateMapButtons(isNavigating: false)
            updateBarButtons(isNavigating: false, isMuted: true, isEVLayerEnabled: isEVLayerEnabled)
            if shownArrivalBannerForID != nav.id {
                shownArrivalBannerForID = nav.id
                activeCPNavigationSession?.finishTrip()
                activeCPNavigationSession = nil
                presentArrivalAlert(for: nav.destination)
            }
            if let fix = locationService.fix {
                mapController.updateUserLocation(fix.coordinate)
            }
            return
        }

        mapController.setNavigating(true)
        updateMapButtons(isNavigating: true)
        updateBarButtons(isNavigating: true, isMuted: nav.isMuted, isEVLayerEnabled: isEVLayerEnabled)

        if currentCarPlayNavigationID != nav.id {
            rootMapTemplate.hideTripPreviews()
            let originCoord = nav.coordinate ?? bestOriginCoordinate()
            let origin = Place(
                id: "carplay-nav-origin",
                name: "Current Location",
                address: "",
                latitude: originCoord.latitude,
                longitude: originCoord.longitude
            )
            let tripRoute = nav.directions.route ?? MapRoute(points: [], steps: [], seconds: 0, kilometers: 0)
            let trip = CarPlayNavigationFormatting.trip(from: origin, to: nav.destination, route: tripRoute)
            beginCPNavigationSession(with: trip, for: nav)
        }

        if let route = nav.directions.route {
            mapController.showRoute(
                route,
                completedPoints: nav.directions.completedRoutePoints,
                remainingPoints: nav.directions.remainingRoutePoints,
                hasProgress: nav.directions.hasRouteProgress,
                fitBounds: false,
                animated: false
            )
        }
        if let coord = nav.coordinate ?? locationService.fix?.coordinate {
            if nav.followsLocation {
                autoRecenterTask?.cancel()
                autoRecenterTask = nil
                mapController.followNavigation(coordinate: coord, heading: nav.course, animated: true)
            } else {
                mapController.updateUserLocation(coord)
            }
        }

        guard let session = activeCPNavigationSession else { return }

        if nav.rerouting {
            session.pauseTrip(for: .rerouting, description: "Recalculating route…")
            return
        }

        let maneuverDistance = nav.maneuverDistanceMeters ?? 0
        let remainingDistance = nav.remainingDistanceMeters ?? maneuverDistance
        let remainingDuration = nav.remainingDurationSeconds ?? 0
        let instruction = nav.instruction
        let secondary = nav.secondaryInstruction
        let symbol = nav.maneuverSymbol
        let maneuverKey = "\(instruction)|\(secondary ?? "")|\(symbol)"

        if maneuverKey != lastSyncedManeuverKey {
            lastSyncedManeuverKey = maneuverKey
            let maneuver = CarPlayNavigationFormatting.maneuver(
                instruction: instruction,
                secondary: secondary,
                symbolName: symbol,
                distanceMeters: maneuverDistance,
                durationSeconds: remainingDuration
            )
            session.add([maneuver])
            session.upcomingManeuvers = [maneuver]
        } else if let currentManeuver = session.upcomingManeuvers.first {
            let maneuverEstimates = CarPlayNavigationFormatting.travelEstimates(
                distanceMeters: maneuverDistance,
                durationSeconds: remainingDuration
            )
            session.updateEstimates(maneuverEstimates, for: currentManeuver)
        }

        let tripEstimates = CarPlayNavigationFormatting.travelEstimates(
            distanceMeters: remainingDistance,
            durationSeconds: remainingDuration
        )
        rootMapTemplate.updateEstimates(tripEstimates, for: session.trip)
    }

    private func beginCPNavigationSession(with trip: CPTrip, for nav: NavigationModel) {
        if activeVoiceTemplate != nil {
            cancelVoiceSearch(dismissTemplate: true)
        }
        cancelSearchResultsLoading()
        if (interfaceController?.templates.count ?? 0) > 1 {
            cancelSearchState(detachDelegate: true)
            interfaceController?.popToRootTemplate(animated: true) { _, _ in }
        }
        currentCarPlayNavigationID = nav.id
        lastSyncedManeuverKey = ""
        shownArrivalBannerForID = nil
        mapController.focus(on: nav.destination)
        activeCPNavigationSession = rootMapTemplate.startNavigationSession(for: trip)
    }

    private func presentArrivalAlert(for destination: Place) {
        let done = CPAlertAction(title: "Done", style: .default) { [weak self] _ in
            if self?.navigationSession.activeNavigation?.arrived == true {
                self?.navigationSession.stop()
            }
        }
        let alert = CPNavigationAlert(
            titleVariants: ["Arrived at \(destination.name)"],
            subtitleVariants: destination.address.isEmpty ? nil : [destination.address],
            image: symbolImage("flag.checkered"),
            primaryAction: done,
            secondaryAction: nil,
            duration: 10
        )
        rootMapTemplate.present(navigationAlert: alert, animated: true)
    }

    private func presentAlert(title: String, message: String) {
        let ok = CPAlertAction(title: "OK", style: .cancel) { _ in }
        let alert = CPNavigationAlert(
            titleVariants: [title],
            subtitleVariants: [message],
            image: symbolImage("exclamationmark.triangle"),
            primaryAction: ok,
            secondaryAction: nil,
            duration: 8
        )
        rootMapTemplate.present(navigationAlert: alert, animated: true)
    }

    private func bestOriginCoordinate() -> CLLocationCoordinate2D {
        if let coord = navigationSession.activeNavigation?.coordinate {
            return coord
        }
        if let fix = locationService.fix, abs(fix.timestamp.timeIntervalSinceNow) < 120 {
            return fix.coordinate
        }
        return mapController.centerCoordinate
    }
}
