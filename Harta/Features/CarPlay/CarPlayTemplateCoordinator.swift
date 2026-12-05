import CarPlay
import CoreLocation
import Foundation
import UIKit

/// Coordinates CarPlay templates, search, EV chargers, trip previews, and turn-by-turn sessions.
@MainActor
final class CarPlayTemplateCoordinator: NSObject, CPMapTemplateDelegate, CPSearchTemplateDelegate {
    private weak var interfaceController: CPInterfaceController?
    private let mapController: CarPlayMapViewController
    private let rootMapTemplate = CPMapTemplate()
    private let locationService = LocationService()
    private let searchService: any PlaceSearching
    private let routeService: any RouteProviding
    private let evService: any EVAvailabilityProviding
    private let navigationSession = NavigationSession.shared

    private var activeCPNavigationSession: CPNavigationSession?
    private var currentCarPlayNavigationID: UUID?
    private var lastSyncedManeuverKey = ""
    private var shownArrivalBannerForID: UUID?
    private var isPanning = false
    private var followsUserWhileBrowsing = true

    private var searchTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var chargersTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?

    init(
        interfaceController: CPInterfaceController,
        mapController: CarPlayMapViewController,
        searchService: any PlaceSearching = StadiaSearchService(),
        routeService: any RouteProviding = ValhallaRoutingService(),
        evService: any EVAvailabilityProviding = TomTomEVAvailabilityService()
    ) {
        self.interfaceController = interfaceController
        self.mapController = mapController
        self.searchService = searchService
        self.routeService = routeService
        self.evService = evService
        super.init()
    }

    func start() {
        rootMapTemplate.mapDelegate = self
        rootMapTemplate.automaticallyHidesNavigationBar = false
        rootMapTemplate.hidesButtonsWithNavigationBar = false
        configureMapButtons()
        updateBarButtons(isNavigating: navigationSession.isNavigating, isMuted: navigationSession.activeNavigation?.isMuted ?? true)

        interfaceController?.setRootTemplate(rootMapTemplate, animated: false) { _, _ in }

        locationService.startTracking(requestPermission: true)
        observeStateChanges()
    }

    func stop() {
        searchTask?.cancel()
        searchTask = nil
        previewTask?.cancel()
        previewTask = nil
        chargersTask?.cancel()
        chargersTask = nil
        observationTask?.cancel()
        observationTask = nil
        activeCPNavigationSession = nil
        locationService.stop()
        rootMapTemplate.mapDelegate = nil
        mapController.teardown()
    }

    // MARK: - Chrome Configuration

    private func configureMapButtons() {
        let panButton = CPMapButton { [weak self] _ in
            guard let self else { return }
            if self.isPanning {
                self.isPanning = false
                self.rootMapTemplate.dismissPanningInterface(animated: true)
            } else {
                self.followsUserWhileBrowsing = false
                self.isPanning = true
                self.rootMapTemplate.showPanningInterface(animated: true)
            }
        }
        panButton.image = symbolImage("hand.draw.fill")

        let recenterButton = CPMapButton { [weak self] _ in
            guard let self else { return }
            self.followsUserWhileBrowsing = true
            if let nav = self.navigationSession.activeNavigation {
                nav.recenter()
                if let coord = nav.coordinate {
                    self.mapController.locate(coord, zoom: 16, animated: true)
                }
            } else if let coord = self.locationService.fix?.coordinate {
                self.mapController.locate(coord, zoom: 15, animated: true)
            }
        }
        recenterButton.image = symbolImage("location.fill")

        let zoomInButton = CPMapButton { [weak self] _ in
            self?.followsUserWhileBrowsing = false
            self?.mapController.zoomIn()
        }
        zoomInButton.image = symbolImage("plus")

        let zoomOutButton = CPMapButton { [weak self] _ in
            self?.followsUserWhileBrowsing = false
            self?.mapController.zoomOut()
        }
        zoomOutButton.image = symbolImage("minus")

        rootMapTemplate.mapButtons = [panButton, recenterButton, zoomInButton, zoomOutButton]
    }

    private func updateBarButtons(isNavigating: Bool, isMuted: Bool) {
        if isNavigating {
            rootMapTemplate.leadingNavigationBarButtons = []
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
        let chargersButton = CPBarButton(title: "Chargers") { [weak self] _ in
            self?.presentNearbyChargers()
        }
        let searchButton = CPBarButton(image: symbolImage("magnifyingglass") ?? UIImage()) { [weak self] _ in
            self?.presentSearch()
        }

        rootMapTemplate.leadingNavigationBarButtons = [savedButton, chargersButton]
        rootMapTemplate.trailingNavigationBarButtons = [searchButton]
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

    private func presentNearbyChargers() {
        let origin = bestOriginCoordinate()
        let loadingItem = CPListItem(text: "Checking live availability…", detailText: nil)
        loadingItem.isEnabled = false
        let listTemplate = CPListTemplate(title: "EV Chargers", sections: [CPListSection(items: [loadingItem])])
        interfaceController?.pushTemplate(listTemplate, animated: true) { _, _ in }

        chargersTask?.cancel()
        let capturedEVService = evService
        chargersTask = Task { [weak self] in
            guard let self else { return }
            do {
                let stations = try await capturedEVService.nearbyChargers(
                    latitude: origin.latitude,
                    longitude: origin.longitude,
                    radiusMeters: 8_000,
                    limit: 12
                )
                guard !Task.isCancelled else { return }
                self.mapController.updateLiveEVStations(stations, showEVLayer: true)

                let items: [CPListItem]
                if stations.isEmpty {
                    let empty = CPListItem(text: "No EV chargers found nearby", detailText: "Pan the map and try again.")
                    empty.isEnabled = false
                    items = [empty]
                } else {
                    items = stations.map { station in
                        let item = CPListItem(
                            text: station.place.name,
                            detailText: CarPlayNavigationFormatting.evStationSubtitle(for: station)
                        )
                        item.accessoryType = .disclosureIndicator
                        item.handler = { [weak self] _, completion in
                            self?.interfaceController?.popToRootTemplate(animated: true) { _, _ in }
                            self?.previewRoute(to: station.place)
                            completion()
                        }
                        return item
                    }
                }
                listTemplate.updateSections([CPListSection(items: items)])
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                let failed = CPListItem(text: "Couldn’t load chargers", detailText: error.localizedDescription)
                failed.isEnabled = false
                listTemplate.updateSections([CPListSection(items: [failed])])
            }
        }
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
            let capturedSearchService = searchService
            previewTask?.cancel()
            previewTask = Task { [weak self] in
                guard let self else {
                    completionHandler()
                    return
                }
                do {
                    let resolved = try await capturedSearchService.resolve(suggestion)
                    guard !Task.isCancelled else {
                        completionHandler()
                        return
                    }
                    self.interfaceController?.popToRootTemplate(animated: true) { _, _ in }
                    self.previewRoute(to: resolved)
                    completionHandler()
                } catch {
                    completionHandler()
                }
            }
            return
        }

        completionHandler()
    }

    func searchTemplateSearchButtonPressed(_ searchTemplate: CPSearchTemplate) {
        // Results stream as the user edits text.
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
        activeCPNavigationSession?.cancelTrip()
        activeCPNavigationSession = nil
        currentCarPlayNavigationID = nil
        lastSyncedManeuverKey = ""
        shownArrivalBannerForID = nil
        navigationSession.stop()
        mapController.showRoute(nil, fitBounds: false)
        mapController.clearSelection()
    }

    // MARK: - Pan & Zoom Delegate

    func mapTemplate(_ mapTemplate: CPMapTemplate, panWith direction: CPMapTemplate.PanDirection) {
        followsUserWhileBrowsing = false
        mapController.pan(in: direction)
    }

    func mapTemplateDidBeginPanGesture(_ mapTemplate: CPMapTemplate) {
        followsUserWhileBrowsing = false
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdatePanGestureWithTranslation translation: CGPoint, velocity: CGPoint) {
        followsUserWhileBrowsing = false
        mapController.pan(by: translation)
    }

    func mapTemplate(_ mapTemplate: CPMapTemplate, didUpdateZoomGestureWithCenter center: CGPoint, scale: CGFloat, velocity: CGFloat) {
        followsUserWhileBrowsing = false
        mapController.zoom(by: scale)
    }

    func mapTemplateWillDismissPanningInterface(_ mapTemplate: CPMapTemplate) {
        isPanning = false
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
            _ = nav.directions.route?.id
        }
    }

    private func syncStateToCarPlay() {
        guard let nav = navigationSession.activeNavigation else {
            if currentCarPlayNavigationID != nil {
                activeCPNavigationSession?.cancelTrip()
                activeCPNavigationSession = nil
                currentCarPlayNavigationID = nil
                lastSyncedManeuverKey = ""
                shownArrivalBannerForID = nil
                mapController.showRoute(nil, fitBounds: false)
                mapController.clearSelection()
            }
            updateBarButtons(isNavigating: false, isMuted: true)
            if let fix = locationService.fix {
                if followsUserWhileBrowsing {
                    mapController.locate(fix.coordinate, animated: true)
                } else {
                    mapController.updateUserLocation(fix.coordinate)
                }
            }
            return
        }

        updateBarButtons(isNavigating: true, isMuted: nav.isMuted)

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
            mapController.showRoute(route, fitBounds: false, animated: false)
        }
        if let coord = nav.coordinate {
            if nav.followsLocation {
                mapController.locate(coord, zoom: 16, animated: true)
            } else {
                mapController.updateUserLocation(coord)
            }
        }

        guard let session = activeCPNavigationSession else { return }

        if nav.arrived {
            if shownArrivalBannerForID != nav.id {
                shownArrivalBannerForID = nav.id
                session.finishTrip()
                activeCPNavigationSession = nil
                presentArrivalAlert(for: nav.destination)
            }
            return
        }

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
        let done = CPAlertAction(title: "End", style: .default) { [weak self] _ in
            self?.navigationSession.stop()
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
        if let fix = locationService.fix, abs(fix.timestamp.timeIntervalSinceNow) < 120 {
            return fix.coordinate
        }
        return mapController.centerCoordinate
    }
}
