import SwiftUI

struct SettingsSheet: View {
    private enum Destination: Hashable {
        case mapStyleLicenses
    }

    @Bindable var family: FamilyMapStore
    var speechEngines: SpeechEngineStore = .shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage(MapStyle.preferenceKey) private var mapStyle: MapStyle = .everyday

    var body: some View {
        NavigationStack {
            List {
                if CloudKitEnvironment.current == .development {
                    Section {
                        Label("Development build · iCloud Development", systemImage: "info.circle")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                FamilyMapSettings(family: family)
                Section {
                    ForEach(MapStyle.allCases) { style in
                        Button {
                            mapStyle = style
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(style.title).font(.headline)
                                    Text(style.detail)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: mapStyle == style ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(mapStyle == style ? HartaColors.accent : Color.secondary)
                                    .font(.title3)
                                    .accessibilityHidden(true)
                            }
                            .padding(.vertical, 4)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("settings.style.\(style.rawValue)")
                        .accessibilityValue(mapStyle == style ? "Selected" : "Not selected")
                        .accessibilityAddTraits(mapStyle == style ? .isSelected : [])
                    }
                } header: {
                    Text("Map style")
                } footer: {
                    Text("Applies to browsing and navigation. Colors follow your device’s appearance.")
                }
                VoiceModelSettings(store: speechEngines)
                Section("Privacy") {
                    Text("Voice search records only while you ask a question. Speech recognition and command extraction run on this device; audio and transcripts are not saved. Built-in speech language support may need an initial download from Apple; optional Parakeet and Cohere models are downloaded from Hugging Face only if you choose them in Settings. Unmatched destination searches go to Stadia Maps, and route requests use the routing service.")
                    Text("Personal saved places stay on this device unless you enable family sharing. Shared saved places are stored in iCloud and downloaded to invited members’ devices. Recent searches and live location are not shared. Location updates while the app is active and pauses in the background. During navigation, precise location updates continue while the phone is locked. Ending navigation stops background tracking.")
                    Text(privacyServicesCopy)
                }
                Section("Map credits") {
                    Link("© OpenStreetMap contributors · ODbL", destination: AppConfiguration.osmCredit)
                    Link("© OpenMapTiles", destination: AppConfiguration.tilesCredit)
                    Link("OpenFreeMap", destination: AppConfiguration.mapsCredit)
                    Text("Map styles adapted from OpenFreeMap’s Positron and Dark Matter styles, by OpenMapTiles / MapTiler, derived from CartoDB basemaps by Stamen and Paul Norman. Harta adjusts colors, labels, and map detail.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Link("Map style design · CC BY 4.0", destination: AppConfiguration.url("https://creativecommons.org/licenses/by/4.0/"))
                    NavigationLink("Map style licenses", value: Destination.mapStyleLicenses)
                    Link("MapLibre Native · BSD 2-Clause", destination: AppConfiguration.mapLibreCredit)
                    Link("Stadia Maps search", destination: AppConfiguration.searchCredit)
                    Link("Valhalla routing · Stadia Maps", destination: AppConfiguration.routingCredit)
                    Link("Traffic routing & EV availability · TomTom", destination: AppConfiguration.tomTomCredit)
                    Link("Ferrostar navigation · BSD 3-Clause", destination: AppConfiguration.url("https://github.com/stadiamaps/ferrostar"))
                    Link("FluidAudio · Apache 2.0", destination: AppConfiguration.fluidAudioCredit)
                    Link("Parakeet Redux · FluidInference / NVIDIA", destination: AppConfiguration.parakeetCredit)
                    Link("Cohere Transcribe 2.0 Nano · Apache 2.0", destination: AppConfiguration.cohereTranscribeCredit)
                }
                Section {
                    Text("Maps and search need an internet connection. Public map and search services may be temporarily unavailable.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) } }
            .navigationDestination(for: Destination.self) { destination in
                switch destination {
                case .mapStyleLicenses:
                    MapStyleLicensesView()
                }
            }
        }
        // Keep the presentation outside List's lazily managed sections. Bind to the
        // share itself so the system controller is created with its data in place.
        .sheet(item: $family.presentedShare) { presentation in
            CloudSharingSheet(share: presentation.share, family: family)
        }
    }

    private var privacyServicesCopy: String {
        if AppConfiguration.proxyBaseURL != nil {
            "Map requests go to OpenFreeMap. Search text (including partial queries) and selected place identifiers go to Stadia Maps. Searches prefer your current location when available; an explicit map-area search uses the map center. Searches for a named locality omit the location bias. Walking and cycling routes send your starting point, destination, and travel mode to the Stadia Maps Valhalla service. Navigation rerouting sends your updated position. OpenFreeMap and Stadia Maps receive your IP address. Driving routes with live traffic estimates and live EV charger availability requests go through Harta’s proxy to TomTom (falling back to Stadia Maps Valhalla for driving routes), so TomTom does not receive your IP address."
        } else {
            "Map requests go to OpenFreeMap. Search text (including partial queries) and selected place identifiers go to Stadia Maps. Searches prefer your current location when available; an explicit map-area search uses the map center. Searches for a named locality omit the location bias. Driving routes with live traffic estimates send your starting point and destination to TomTom when configured (falling back to Stadia Maps Valhalla). Walking and cycling routes send your starting point, destination, and travel mode to the Stadia Maps Valhalla service. Navigation rerouting sends your updated position. When you open an EV charger or check live chargers nearby, the charger coordinates or search area go to TomTom for live connector availability. These providers receive your IP address."
        }
    }

    private func close() { dismiss() }
}
