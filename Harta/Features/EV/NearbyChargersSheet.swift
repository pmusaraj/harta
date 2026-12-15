import SwiftUI

/// Presents nearby EV charging stations with live availability around the user or map center.
struct NearbyChargersSheet: View {
    let model: NearbyChargersModel
    let onRefresh: () -> Void
    let onSelect: (EVStationAvailability) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch model.state {
                case .idle, .loading:
                    ProgressView("Finding live chargers nearby…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .missingKey:
                    ContentUnavailableView(
                        "EV Availability Unavailable",
                        systemImage: "bolt.slash",
                        description: Text("Configure HARTA_PROXY_BASE_URL or TOMTOM_API_KEY in Configuration/Local.xcconfig to check live EV charger availability.")
                    )
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Unable to Load Chargers", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again", action: onRefresh)
                    }
                case .loaded(let stations) where stations.isEmpty:
                    ContentUnavailableView(
                        "No Chargers Found Nearby",
                        systemImage: "ev.charger",
                        description: Text("Try zooming or moving the map to another area, then refresh.")
                    )
                case .loaded(let stations):
                    List {
                        Section {
                            ForEach(stations) { station in
                                NearbyChargerRow(station: station) {
                                    onSelect(station)
                                }
                            }
                        } header: {
                            if model.usingFallbackLocation {
                                Text("Showing chargers near the current map center.")
                            }
                        } footer: {
                            Text("Live availability data © TomTom")
                        }
                    }
                }
            }
            .navigationTitle("Live EV chargers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Refresh", systemImage: "arrow.clockwise", action: onRefresh)
                        .disabled(model.state == .loading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onDisappear {
                model.cancel()
            }
        }
    }
}
