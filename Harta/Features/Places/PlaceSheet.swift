import SwiftUI
import CoreLocation

struct PlaceSheet: View {
    let place: Place
    var initialAvailability: EVStationAvailability? = nil
    var onAvailabilityLoaded: ((EVStationAvailability) -> Void)? = nil
    var onStartNavigation: ((Place, TravelMode) -> Void)? = nil
    @Bindable var store: SavedPlacesStore
    @Bindable var directionsModel: DirectionsModel
    let location: LocationService
    @Binding var detent: PresentationDetent
    @State private var lastEstimateFix: LocationFix?
    @State private var showError = false
    @State private var showingRename = false
    @State private var editedName = ""
    @State private var editingIconFor: Place?
    @State private var evAvailability = EVAvailabilityModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let savedPlace = store.place(withID: place.id)
        let currentPlace = savedPlace ?? place
        let isSaved = savedPlace != nil
        let canRename = isSaved && !store.isReadOnly
        let savedIcon = savedPlace?.icon
        let savedTint = savedPlace?.tint ?? .teal

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        if let icon = savedIcon {
                            Button { editingIconFor = place } label: {
                                Image(systemName: icon.symbol)
                                    .font(.title3)
                                    .frame(width: 44, height: 44)
                                    .background(savedTint.color.opacity(0.12), in: .circle)
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(savedTint.color)
                            .accessibilityLabel("Change icon for \(currentPlace.name)")
                            .accessibilityValue(icon.title)
                            .accessibilityIdentifier("place.icon")
                            .disabled(store.isReadOnly)
                        }
                        Text(currentPlace.name).font(.title2).bold().lineLimit(2)
                            .contentShape(.rect)
                            .onLongPressGesture {
                                beginRename(currentPlace: currentPlace, canRename: canRename)
                            }
                            .accessibilityIdentifier("place.name")
                            .accessibilityHint(canRename ? "Touch and hold to rename" : "")
                            .accessibilityActions {
                                if canRename {
                                    Button("Rename saved place") {
                                        beginRename(currentPlace: currentPlace, canRename: canRename)
                                    }
                                }
                            }
                            .alert("Rename saved place", isPresented: $showingRename) {
                                TextField("Name", text: $editedName)
                                    .textInputAutocapitalization(.words)
                                    .accessibilityIdentifier("place.rename.field")
                                Button("Cancel", role: .cancel) {}
                                Button("Save") {
                                    showError = !store.rename(place, to: editedName)
                                }
                                .disabled(editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                    }
                    if !place.address.isEmpty {
                        Text(place.address).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Picker("Travel mode", selection: $directionsModel.mode) {
                        ForEach(TravelMode.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Button {
                            if let onStartNavigation {
                                onStartNavigation(currentPlace, directionsModel.mode)
                            } else {
                                NavigationSession.shared.start(destination: currentPlace, mode: directionsModel.mode)
                                dismiss()
                            }
                        } label: {
                            Label(goLabel, systemImage: "location.north.fill")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(HartaColors.primaryButton)
                        .accessibilityIdentifier("place.go")
                        Button(action: save) {
                            Label(isSaved ? "Saved" : "Save",
                                  systemImage: isSaved ? "bookmark.fill" : "bookmark")
                                .frame(maxWidth: .infinity, minHeight: 32)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("place.save")
                        .disabled(store.isReadOnly)
                    }
                    if let trafficNote {
                        Text(trafficNote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("place.traffic")
                    }
                    if currentPlace.isEVCharger {
                        EVAvailabilityCard(state: evAvailability.state) {
                            evAvailability.refresh(for: currentPlace)
                        }
                    }
                    if detent != .height(320) {
                        Divider()
                        Text(place.coordinateLabel).font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                        ShareLink(item: place.shareURL, subject: Text(currentPlace.name), message: Text(currentPlace.name)) {
                            Label("Share place", systemImage: "square.and.arrow.up")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal).padding(.bottom)
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .alert("Couldn’t save", isPresented: $showError) {
                Button("OK", role: .cancel) { store.errorMessage = nil }
            } message: { Text(store.errorMessage ?? "Please try again.") }
        }
        .presentationDragIndicator(.visible)
        .sheet(item: $editingIconFor) { place in
            SavedPlaceIconPicker(place: place, store: store)
        }
        .onDisappear {
            evAvailability.cancel()
        }
        .onChange(of: evAvailability.state) { _, newState in
            if case .loaded(let station) = newState {
                onAvailabilityLoaded?(station)
            }
        }
        .task(id: place.id) {
            lastEstimateFix = nil
            directionsModel.clear()
            if let initialAvailability, initialAvailability.place.id == place.id {
                evAvailability.preload(initialAvailability)
            } else if place.isEVCharger {
                evAvailability.load(for: place)
            } else {
                evAvailability.cancel()
            }
            // Estimates are optional: Go is available without waiting for a preview or permission prompt.
            if let fix = location.fix, abs(fix.timestamp.timeIntervalSinceNow) < 120 {
                estimate(from: fix)
            }
        }
        .onChange(of: location.fix) { _, fix in
            if let fix, !NavigationSession.shared.isNavigating { estimate(from: fix) }
        }
        .onChange(of: directionsModel.mode) {
            if let fix = location.fix, abs(fix.timestamp.timeIntervalSinceNow) < 120 { estimate(from: fix, force: true) }
        }
    }

    private func beginRename(currentPlace: Place, canRename: Bool) {
        guard canRename else { return }
        editedName = currentPlace.name
        showingRename = true
    }

    private var goLabel: String {
        if let route = directionsModel.route, directionsModel.origin?.id == "current-location" {
            return "Go · \(max(1, Int(ceil(route.seconds / 60)))) min"
        }
        return "Go"
    }

    private var trafficNote: String? {
        guard directionsModel.mode == .driving,
              directionsModel.origin?.id == "current-location",
              let route = directionsModel.route else {
            return nil
        }
        if let minutes = route.trafficDelayMinutes {
            return "Live traffic · +\(minutes) min delay"
        }
        if route.usesLiveTraffic {
            return "Live traffic · no delays"
        }
        return nil
    }

    private func estimate(from fix: LocationFix, force: Bool = false) {
        if !force, let previous = lastEstimateFix {
            let distance = CLLocation(latitude: fix.latitude, longitude: fix.longitude)
                .distance(from: CLLocation(latitude: previous.latitude, longitude: previous.longitude))
            guard fix.timestamp.timeIntervalSince(previous.timestamp) >= 60, distance >= 100 else { return }
        }
        lastEstimateFix = fix
        directionsModel.origin = Place(id: "current-location", name: "My location", address: "", latitude: fix.latitude, longitude: fix.longitude)
        directionsModel.calculate(to: place)
    }

    private func save() { store.toggle(place); showError = store.errorMessage != nil }
}
