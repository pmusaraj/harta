import SwiftUI
import CloudKit

struct MapScreen: View {
    @State private var model = MapModel()
    @State private var directions = DirectionsModel()
    @State private var location = LocationService()
    @State private var family = FamilyMapStore.shared
    private var saved: SavedPlacesStore { family.activeStore }
    @State private var search = SearchModel()
    @State private var recents = RecentPlacesStore()
    @State private var searching = false
    @State private var startVoiceOnSearch = false
    @State private var navigationSession = NavigationSession.shared
    @State private var presentedNavigation: NavigationModel?
    @State private var placeDetent: PresentationDetent = .height(320)
    @State private var sheet: MapSheet?
    @State private var pendingPlace: Place?
    @State private var pendingSheet: MapSheet?
    @State private var selectedEVStation: EVStationAvailability?
    @State private var nearbyChargers = NearbyChargersModel()
    @State private var mapEV = MapEVAvailabilityModel()
    @AppStorage(MapOverlay.preferenceKey) private var overlays = 0
    @State private var locationError: LocationError?
    @State private var alertMessage: String?
    @State private var showLocationError = false
    @Environment(\.scenePhase) private var scenePhase

    private var isNavigating: Bool { navigationSession.isNavigating }
    private var shouldSync: Bool { scenePhase == .active && !isNavigating }

    var body: some View {
        ZStack {
            if !isNavigating {
                MapCanvas(model: model, directions: directions, userCoordinate: location.fix?.coordinate,
                          isShowingPlace: sheet == .place, onSelect: selectFromMap,
                          onPan: model.stopLocationCentering,
                          onDeselect: dismissMapPanes,
                          compactPlaceCard: placeDetent == .height(320), savedPlaces: saved.places,
                          liveEVStations: mapEV.stations, onSelectEVStation: selectEVStationFromMap)
            } else {
                Color.clear
            }
        }
            .ignoresSafeArea()
            .accessibilityAction(named: "Drop pin here", dropCenterPin)
            .overlay {
                if searching {
                    Button(action: dismissMapPanes) {
                        Color.clear.contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss search")
                    .accessibilityIdentifier("search.dismiss")
                }
            }
            .overlay(alignment: .top) {
                if searching {
                    SearchPanel(model: search, store: saved, recents: recents,
                                latitude: model.latitude, longitude: model.longitude,
                                onSelect: selectFromSearch,
                                onClose: {
                                    startVoiceOnSearch = false
                                    searching = false
                                },
                                location: location, onDirections: selectVoiceDirections,
                                autoStartVoice: startVoiceOnSearch)
                        .padding()
                } else {
                    GlassEffectContainer(spacing: 10) {
                        HStack(spacing: 10) {
                            if family.showingFamily, family.joined != nil {
                                Label(family.family.isReadOnly ? "Shared map · View only" : "Shared map · Can edit", systemImage: "person.2")
                                    .font(.subheadline)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .glassEffect(.regular, in: .capsule)
                            }
                            Spacer()
                            Button("Settings", systemImage: "gearshape", action: openSettings)
                                .labelStyle(.iconOnly)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(.circle)
                                .glassEffect(.regular.interactive(), in: .circle)
                                .accessibilityIdentifier("map.settings")
                        }
                        .buttonStyle(.plain)
                        .padding()
                    }
                }
            }
            .overlay(alignment: .leading) {
                MapCredits()
                    .padding(.leading, 2)
            }
            .overlay(alignment: .bottom) {
                if !searching {
                    MapControls(
                        isLocating: location.isLocating,
                        chargersState: mapEV.buttonState(
                            layerEnabled: MapOverlay.chargers.isEnabled(in: overlays),
                            latitude: model.latitude,
                            longitude: model.longitude
                        ),
                        isCheckingChargers: mapEV.isChecking,
                        onChargers: toggleOrRefreshChargers,
                        onSaved: openSaved,
                        onLocate: locateUser,
                        onSearch: openSearch,
                        onVoiceSearch: openVoiceSearch,
                        onLayers: { sheet = .layers }
                    )
                    .padding(.horizontal)
                    .padding(.bottom, 2)
                }
            }
            .overlay(alignment: .top) {
                if let error = model.mapError {
                    MapErrorBanner(message: error, retry: model.retryMap)
                        .padding(.top, 80)
                        .padding(.horizontal)
                } else if let error = family.errorMessage {
                    MapErrorBanner(message: error, retry: { Task { await family.refresh() } })
                        .padding(.top, 80)
                        .padding(.horizontal)
                } else if let error = mapEV.errorMessage {
                    MapErrorBanner(message: error, retry: {
                        mapEV.checkArea(latitude: model.latitude, longitude: model.longitude, zoom: model.zoom)
                    })
                        .padding(.top, 80)
                        .padding(.horizontal)
                }
            }
            .sheet(item: $sheet, onDismiss: finishDismissal) { activeSheet in
                Group {
                    switch activeSheet {
                    case .saved:
                        SavedPlacesSheet(store: saved, onSelect: selectFromSheet)
                            .presentationDetents([.medium, .large])
                    case .place:
                        if let place = model.selectedPlace {
                            PlaceSheet(place: place, initialAvailability: selectedEVStation,
                                       onAvailabilityLoaded: { mapEV.record($0) },
                                       onStartNavigation: startNavigation,
                                       store: saved, directionsModel: directions,
                                       location: location, detent: $placeDetent)
                                .presentationDetents([.height(320), .medium, .large], selection: $placeDetent)
                        }
                    case .layers:
                        MapLayersSheet {
                            pendingSheet = .liveChargers
                            sheet = nil
                        }
                        .presentationDetents([.medium, .large])
                    case .liveChargers:
                        NearbyChargersSheet(
                            model: nearbyChargers,
                            onRefresh: loadNearbyChargers,
                            onSelect: selectEVStation
                        )
                        .presentationDetents([.medium, .large])
                    case .settings:
                        SettingsSheet(family: family)
                            .presentationDetents([.medium, .large])
                    }
                }
                .tint(HartaColors.accent)
                .presentationBackgroundInteraction(.enabled)
            }
            .fullScreenCover(item: $presentedNavigation, onDismiss: handleNavigationDismiss) { navigation in
                NavigationScreen(model: navigation)
            }
            .onChange(of: navigationSession.activeNavigation?.id) { _, _ in
                syncPresentedNavigation()
            }
            .task {
                if model.beginStartupLocation() { location.startTracking(requestPermission: true) }
            }
            .task(id: shouldSync) {
                guard shouldSync else { return }
                while !Task.isCancelled {
                    await family.refresh()
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .CKAccountChanged)) { _ in
                Task { await family.refresh() }
            }
            .onChange(of: family.personal.localEditVersion) {
                Task { await family.refresh() }
            }
            .onChange(of: family.family.localEditVersion) {
                Task { await family.refresh() }
            }
            .onChange(of: isNavigating) { _, navigating in
                if navigating {
                    location.stop()
                } else if scenePhase == .active {
                    location.startTracking()
                }
            }
            .onChange(of: location.fix) { _, fix in
                if let fix {
                    if sheet != .place { model.receiveLocation(fix.coordinate) }
                    if locationError == .timedOut {
                        showLocationError = false
                        locationError = nil
                        alertMessage = nil
                    }
                }
            }
            .onChange(of: location.errorMessage) { _, message in
                if let message {
                    model.stopLocationCentering()
                    locationError = location.error
                    alertMessage = message
                    showLocationError = true
                    location.errorMessage = nil
                }
            }
            .onChange(of: scenePhase) { _, phase in
                // Permission prompts temporarily make the scene inactive. Keep the request alive.
                if phase == .background { location.stop(); search.cancel() }
                if phase == .active && !isNavigating { location.startTracking() }
            }
            .onChange(of: overlays) { _, newValue in
                if !MapOverlay.chargers.isEnabled(in: newValue) {
                    mapEV.clear()
                }
            }
            .onChange(of: nearbyChargers.state) { _, newState in
                if case .loaded(let stations) = newState, !stations.isEmpty {
                    overlays |= MapOverlay.chargers.rawValue
                    mapEV.recordAll(stations, checkedAt: nearbyChargers.lastLoadedCoordinate)
                }
            }
            .alert("Location", isPresented: $showLocationError) {
                Button("OK", role: .cancel) {
                    locationError = nil
                    alertMessage = nil
                }
            } message: {
                Text(alertMessage ?? "")
            }
    }

    private func toggleOrRefreshChargers() {
        if !MapOverlay.chargers.isEnabled(in: overlays) {
            overlays |= MapOverlay.chargers.rawValue
            mapEV.checkArea(latitude: model.latitude, longitude: model.longitude, zoom: model.zoom)
        } else if mapEV.shouldRefresh(for: model.latitude, longitude: model.longitude) {
            mapEV.checkArea(latitude: model.latitude, longitude: model.longitude, zoom: model.zoom)
        } else {
            overlays &= ~MapOverlay.chargers.rawValue
            mapEV.clear()
        }
    }

    private func locateUser() {
        if let fix = location.fix, abs(fix.timestamp.timeIntervalSinceNow) < 120 {
            model.locate(fix.coordinate)
            location.startTracking()
        } else {
            model.requestLocationCentering()
            location.locate()
        }
    }

    private func openSearch() {
        model.stopLocationCentering()
        search.query = ""; search.queryChanged()
        startVoiceOnSearch = false
        searching = true
    }
    private func openVoiceSearch() {
        model.stopLocationCentering()
        search.query = ""; search.queryChanged()
        startVoiceOnSearch = true
        searching = true
    }
    private func selectFromSearch(_ place: Place) {
        startVoiceOnSearch = false
        searching = false
        selectFromMap(place)
    }
    private func selectVoiceDirections(_ place: Place, mode: TravelMode?) {
        selectFromMap(place)
        if let mode { directions.mode = mode }
    }
    private func openSaved() { sheet = .saved }
    private func openSettings() { sheet = .settings }
    private func dropCenterPin() { selectFromMap(model.centerPin()) }

    private func selectFromMap(_ place: Place) {
        startVoiceOnSearch = false
        searching = false
        selectedEVStation = nil
        placeDetent = place.isEVCharger ? .medium : .height(320)
        directions.clear()
        model.focus(on: place)
        sheet = .place
    }

    private func selectFromSheet(_ place: Place) {
        selectedEVStation = nil
        pendingSheet = nil
        pendingPlace = place
        sheet = nil
    }

    private func selectEVStation(_ station: EVStationAvailability) {
        selectedEVStation = station
        pendingSheet = nil
        pendingPlace = station.place
        sheet = nil
    }

    private func selectEVStationFromMap(_ station: EVStationAvailability) {
        searching = false
        selectedEVStation = station
        placeDetent = .medium
        directions.clear()
        model.focus(on: station.place)
        sheet = .place
    }

    private func loadNearbyChargers() {
        if let fix = location.fix, abs(fix.timestamp.timeIntervalSinceNow) < 120 {
            nearbyChargers.load(latitude: fix.latitude, longitude: fix.longitude, isFallbackLocation: false)
        } else {
            nearbyChargers.load(latitude: model.latitude, longitude: model.longitude, isFallbackLocation: true)
        }
    }

    private func dismissMapPanes() {
        startVoiceOnSearch = false
        searching = false
        pendingPlace = nil
        pendingSheet = nil
        selectedEVStation = nil
        model.selectedPlace = nil
        directions.clear()
        sheet = nil
    }

    private func startNavigation(to destination: Place, mode: TravelMode) {
        startVoiceOnSearch = false
        searching = false
        sheet = nil
        navigationSession.start(destination: destination, mode: mode)
    }

    private func syncPresentedNavigation() {
        if let active = navigationSession.activeNavigation {
            if sheet == nil {
                presentedNavigation = active
            } else {
                sheet = nil
            }
        } else {
            presentedNavigation = nil
        }
    }

    private func handleNavigationDismiss() {
        if navigationSession.activeNavigation != nil {
            navigationSession.stop()
        }
    }

    private func finishDismissal() {
        directions.clear()
        if let active = navigationSession.activeNavigation {
            presentedNavigation = active
            return
        }
        if let place = pendingPlace {
            pendingPlace = nil
            pendingSheet = nil
            placeDetent = place.isEVCharger ? .medium : .height(320)
            model.focus(on: place)
            sheet = .place
            return
        }
        if let nextSheet = pendingSheet {
            pendingSheet = nil
            if nextSheet == .liveChargers {
                loadNearbyChargers()
            }
            sheet = nextSheet
        }
    }
}
