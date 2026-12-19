import AVFoundation
import CarPlay
import CoreLocation
import Foundation
import UIKit

/// Coordinates CarPlay templates, search, EV chargers, trip previews, and turn-by-turn sessions.
@MainActor
final class CarPlayTemplateCoordinator: NSObject, CPMapTemplateDelegate, CPSearchTemplateDelegate, CPInterfaceControllerDelegate {
    private weak var interfaceController: CPInterfaceController?
    private let mapController: CarPlayMapViewController
    private let rootMapTemplate = CPMapTemplate()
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
    private var currentCarPlayNavigationID: UUID?
    private var lastSyncedManeuverKey = ""
    private var shownArrivalBannerForID: UUID?
    private var followsUserWhileBrowsing = true
    private var isEVLayerEnabled = false
    private var lastEVRequestCoordinate: CLLocationCoordinate2D?
    private var lastMapButtonsNavigating: Bool?
    private var lastBarButtonsState: (Bool, Bool, Bool)?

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
        searchTask?.cancel()
        searchTask = nil
        previewTask?.cancel()
        previewTask = nil
        evAvailability.clear()
        lastEVRequestCoordinate = nil
        observationTask?.cancel()
        observationTask = nil
        autoRecenterTask?.cancel()
        autoRecenterTask = nil
        activeCPNavigationSession = nil
        locationService.stop()
        interfaceController?.delegate = nil
        rootMapTemplate.mapDelegate = nil
        mapController.teardown()
    }

    func handleLaunchAction(_ action: CarPlayNavigationFormatting.CarPlayLaunchAction) {
        let runAction: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.cancelVoiceSearch(dismissTemplate: false)
            if (self.interfaceController?.templates.count ?? 0) > 1 {
                self.interfaceController?.popToRootTemplate(animated: false) { _, _ in }
            }
            switch action {
            case .voice:
                self.presentVoiceSearch()
            case .search:
                self.presentSearch()
            case .navigate:
                break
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
        if let lastBarButtonsState, lastBarButtonsState == (isNavigating, isMuted, isEVLayerEnabled) {
            return
        }
        lastBarButtonsState = (isNavigating, isMuted, isEVLayerEnabled)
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
        let searchButton = CPBarButton(image: symbolImage("magnifyingglass") ?? UIImage()) { [weak self] _ in
            self?.presentSearch()
        }

        rootMapTemplate.leadingNavigationBarButtons = [savedButton, chargersButton]
        rootMapTemplate.trailingNavigationBarButtons = [voiceButton, searchButton]
    }

    private func symbolImage(_ name: String) -> UIImage? {
        UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .semibold))
    }

    // MARK: - Saved Places

    private func presentSavedPlaces() {
        let savedPlaces = FamilyMapStore.shared.activeStore.places
        let items: [CPListItem] = savedPlaces.map { place in
            let item = CPListItem(
                text: place.name,
                detailText: place.address.isEmpty ? place.coordinateLabel : place.address
            )
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                self?.interfaceController?.popToRootTemplate(animated: true) { _, _ in }
                self?.previewRoute(to: place)
                completion()
            }
            return item
        }

        let emptyHint = items.isEmpty
            ? [CPListItem(text: "No saved places", detailText: "Save destinations in Harta on iPhone.")]
            : items
        emptyHint.forEach { if items.isEmpty { $0.isEnabled = false } }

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

    private func presentSearch() {
        let searchTemplate = CPSearchTemplate()
        searchTemplate.delegate = self
        interfaceController?.pushTemplate(searchTemplate, animated: true) { _, _ in }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        updatedSearchText searchText: String,
        completionHandler: @escaping ([CPListItem]) -> Void
    ) {
        searchTask?.cancel()
        let trimmed = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else {
            completionHandler([])
            return
        }

        let bias = bestOriginCoordinate()
        let savedMatches = FamilyMapStore.shared.activeStore.places.filter {
            $0.name.localizedCaseInsensitiveContains(trimmed)
                || $0.address.localizedCaseInsensitiveContains(trimmed)
        }

        let capturedSearchService = searchService
        searchTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                completionHandler([])
                return
            }
            guard !Task.isCancelled else {
                completionHandler([])
                return
            }

            var items: [CPListItem] = savedMatches.prefix(4).map { place in
                let item = CPListItem(
                    text: place.name,
                    detailText: place.address.isEmpty ? "Saved place" : place.address
                )
                item.userInfo = place
                return item
            }

            if trimmed.count >= 3 {
                do {
                    let suggestions = try await capturedSearchService.suggestions(
                        query: trimmed,
                        latitude: bias.latitude,
                        longitude: bias.longitude
                    )
                    guard !Task.isCancelled else {
                        completionHandler([])
                        return
                    }
                    let existingIDs = Set(savedMatches.map(\.id))
                    for suggestion in suggestions where !existingIDs.contains(suggestion.id) {
                        let item = CPListItem(text: suggestion.name, detailText: suggestion.address)
                        item.userInfo = suggestion
                        items.append(item)
                    }
                } catch is CancellationError {
                    completionHandler([])
                    return
                } catch {
                    // Preserve local saved matches even if network search fails.
                }
            }

            completionHandler(Array(items.prefix(12)))
        }
    }

    func searchTemplate(
        _ searchTemplate: CPSearchTemplate,
        selectedResult item: CPListItem,
        completionHandler: @escaping () -> Void
    ) {
        if let place = item.userInfo as? Place {
            interfaceController?.popToRootTemplate(animated: true) { _, _ in }
            previewRoute(to: place)
            completionHandler()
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
                self.interfaceController?.popToRootTemplate(animated: true) { _, _ in }
                self.previewRoute(to: resolved)
                completion()
            } catch is CancellationError {
                completion()
            } catch {
                completion()
                if !Task.isCancelled {
                    self.presentAlert(title: "Place Unavailable", message: error.localizedDescription)
                }
            }
        }
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        // Results stream as the user edits text.
    }

    // MARK: - Voice Search

    func templateDidDisappear(_ aTemplate: CPTemplate, animated: Bool) {
        if let activeVoiceTemplate, aTemplate === activeVoiceTemplate {
            cancelVoiceSearch(dismissTemplate: false)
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
        var items: [CPListItem] = places.map { place in
            let item = CPListItem(
                text: place.name,
                detailText: place.address.isEmpty ? place.coordinateLabel : place.address
            )
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                self?.interfaceController?.popToRootTemplate(animated: true) { _, _ in }
                self?.previewRoute(to: place)
                completion()
            }
            return item
        }
        let existingIDs = Set(places.map(\.id))
        for suggestion in suggestions where !existingIDs.contains(suggestion.id) {
            let item = CPListItem(text: suggestion.name, detailText: suggestion.address)
            item.accessoryType = .disclosureIndicator
            item.handler = { [weak self] _, completion in
                guard let self else {
                    completion()
                    return
                }
                self.resolveAndPreview(suggestion, completion: completion)
            }
            items.append(item)
        }
        let template = CPListTemplate(title: title, sections: [CPListSection(items: Array(items.prefix(12)))])
        interfaceController?.pushTemplate(template, animated: true) { _, _ in }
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
