import Foundation
import Testing
import UIKit
@testable import Harta

@MainActor
struct SavedPlacesStoreTests {
    private let place = Place(id: "test", name: "Test", address: "", latitude: 43, longitude: -79)

    @Test func renamePersistsWithoutChangingIdentityOrCustomization() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SavedPlacesStore(fileURL: file)
        store.toggle(place)
        #expect(store.setIcon(.home, for: place))
        #expect(store.setTint(.blue, for: place))
        #expect(store.receiveCloud(store.places, uploadedLocal: store.places))
        #expect(store.rename(place, to: "  My home \n"))
        let restored = SavedPlacesStore(fileURL: file)
        #expect(restored.places.first?.name == "My home")
        #expect(restored.places.first?.id == place.id)
        #expect(restored.places.first?.latitude == place.latitude)
        #expect(restored.icon(for: place) == .home)
        #expect(restored.tint(for: place) == .blue)
        #expect(restored.cloudBaseline.first?.name == place.name)
        #expect(PlaceMerge.merge(baseline: restored.cloudBaseline, local: restored.places,
                                remote: restored.cloudBaseline).first?.name == "My home")
        #expect(!restored.rename(place, to: " \n "))
        #expect(restored.places.first?.name == "My home")
        let viewer = SavedPlacesStore(fileURL: file, isReadOnly: true)
        #expect(!viewer.rename(place, to: "Not allowed"))
        #expect(viewer.places.first?.name == "My home")
    }

    @Test func savesAndRemovesAcrossLaunches() throws {
        let directory = URL.temporaryDirectory.appending(path: "Saved Places \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "places.json")
        let store = SavedPlacesStore(fileURL: file)
        store.toggle(place)
        #expect(store.errorMessage == nil)
        let restored = SavedPlacesStore(fileURL: file)
        #expect(restored.places == [place])
        restored.remove(ids: [place.id])
        #expect(SavedPlacesStore(fileURL: file).places.isEmpty)
    }

    @Test func preservesCorruptData() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = Data("not valid JSON".utf8)
        try original.write(to: file)
        let store = SavedPlacesStore(fileURL: file)
        #expect(store.errorMessage != nil)
        store.toggle(place)
        #expect(try Data(contentsOf: file) == original)
        #expect(store.places.isEmpty)
    }

    @Test func legacyPlacesDefaultToBookmarkAndIconChangesSurviveRelaunch() throws {
        let directory = URL.temporaryDirectory.appending(path: "Saved Icons \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "places.json")
        let legacy = Data(#"[{"id":"test","name":"Test","address":"","latitude":43,"longitude":-79}]"#.utf8)
        try legacy.write(to: file)
        let store = SavedPlacesStore(fileURL: file)
        #expect(store.icon(for: place) == .bookmark)
        #expect(store.setIcon(.home, for: place))

        let restored = SavedPlacesStore(fileURL: file)
        // A fresh search result has no icon metadata; resolve customization by place ID.
        #expect(restored.icon(for: place) == .home)
        #expect(restored.places.first?.name == place.name)
        #expect(restored.places.first?.latitude == place.latitude)
        #expect(restored.setIcon(.bookmark, for: place))
        #expect(SavedPlacesStore(fileURL: file).icon(for: place) == .bookmark)
    }

    @Test func tintDefaultsAndChangesSurviveRelaunch() throws {
        let file = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let legacy = Data(#"[{"id":"test","name":"Test","address":"","latitude":43,"longitude":-79}]"#.utf8)
        try legacy.write(to: file)
        let store = SavedPlacesStore(fileURL: file)
        #expect(store.tint(for: place) == .teal)
        #expect(store.setTint(.purple, for: place))
        #expect(store.setIcon(.home, for: place))
        let restored = SavedPlacesStore(fileURL: file)
        #expect(restored.tint(for: place) == .purple)
        #expect(restored.icon(for: place) == .home)
        #expect(restored.places.first?.latitude == place.latitude)
        var unknown = place
        unknown.savedTint = "future-color"
        #expect(unknown.tint == .teal)
    }

    @Test func failedTintWriteKeepsPreviousSelection() throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "places.json")
        let store = SavedPlacesStore(fileURL: file)
        store.toggle(place)
        #expect(store.setTint(.blue, for: place))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(!store.setTint(.pink, for: place))
        #expect(store.tint(for: place) == .blue)
        #expect(store.errorMessage != nil)
    }

    @Test func unknownIconFallsBackWithoutLosingThePlace() throws {
        let data = Data(#"{"id":"test","name":"Test","address":"","latitude":43,"longitude":-79,"savedIcon":"future-icon"}"#.utf8)
        let decoded = try JSONDecoder().decode(Place.self, from: data)
        #expect(decoded.icon == .bookmark)
        #expect(decoded.id == place.id)
    }

    @Test func failedIconWriteKeepsPreviousSelection() throws {
        let directory = URL.temporaryDirectory.appending(path: "Saved Icons \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "places.json")
        let store = SavedPlacesStore(fileURL: file)
        store.toggle(place)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)

        #expect(!store.setIcon(.home, for: place))
        #expect(store.icon(for: place) == .bookmark)
        #expect(store.errorMessage != nil)
    }

    @Test func detectsSportNamesWithoutMatchingAddressOrPartialWords() {
        let examples: [(String, SavedPlaceIcon)] = [
            ("West-End Tennis Club", .tennis), ("SOCCER Centre", .soccer),
            ("Basketball Courts", .basketball), ("American Football Club", .football),
            ("Club de fútbol", .soccer), ("Baseball Park", .baseball),
            ("Hockey Arena", .hockey), ("Golf Club", .golf),
            ("Piscine municipale", .swimming), ("Volleyball Club", .volleyball),
            ("Badminton Club", .badminton), ("Pickleball Courts", .pickleball),
            ("Cricket Ground", .cricket), ("Rugby Club", .rugby)
        ]
        for (name, expected) in examples {
            let venue = Place(id: name, name: name, address: "", latitude: 43, longitude: -79)
            #expect(venue.icon == expected)
        }
        let unrelated = Place(id: "other", name: "Golford Café", address: "1 Tennis Road",
                              latitude: 43, longitude: -79)
        #expect(unrelated.suggestedIcon == nil)
        #expect(unrelated.icon == .bookmark)
        for icon in SavedPlaceIcon.allCases {
            #expect(UIImage(systemName: icon.symbol) != nil)
        }
    }

    @Test func explicitSportOverrideSurvivesRelaunch() {
        let directory = URL.temporaryDirectory.appending(path: "Sport Icons \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "places.json")
        let venue = Place(id: "tennis", name: "Tennis Club", address: "", latitude: 43, longitude: -79)
        let store = SavedPlacesStore(fileURL: file)
        store.toggle(venue)
        #expect(SavedPlacesStore(fileURL: file).icon(for: venue) == .tennis)
        #expect(store.setIcon(.bookmark, for: venue))
        #expect(SavedPlacesStore(fileURL: file).icon(for: venue) == .bookmark)
        #expect(store.setIcon(.basketball, for: venue))
        #expect(SavedPlacesStore(fileURL: file).icon(for: venue) == .basketball)
    }

    @Test func customSymbolPersistsAndOverridesDetectedSport() throws {
        let directory = URL.temporaryDirectory.appending(path: "Custom Symbols \(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "places.json")
        let venue = Place(id: "tennis", name: "Tennis Club", address: "", latitude: 43, longitude: -79)
        let store = SavedPlacesStore(fileURL: file)
        let icon = try #require(SavedPlaceIcon(systemName: "bicycle"))
        store.toggle(venue)
        #expect(store.setIcon(icon, for: venue))
        let restored = SavedPlacesStore(fileURL: file)
        #expect(restored.icon(for: venue)?.symbol == "bicycle")
        #expect(restored.places.first?.savedIcon == "symbol:bicycle")
        #expect(SavedPlaceIcon(systemName: "house.fill") == .home)
        #expect(SavedPlaceIcon(rawValue: "symbol:not-a-real-system-symbol") == nil)
    }

    @Test func symbolSearchSupportsNamesKeywordsAndDiacritics() async throws {
        let matches = try await SymbolCatalog.shared.matching("bicycle")
        #expect(matches.contains { $0.symbol == "bicycle" })
        let cafe = try await SymbolCatalog.shared.matching("cafe")
        #expect(cafe.contains(.cafe))
        let keyword = try await SymbolCatalog.shared.matching("date")
        #expect(keyword.contains { $0.symbol == "calendar" })
        let noMatch = try await SymbolCatalog.shared.matching("zzzzunknownsymbol")
        #expect(noMatch.isEmpty)
        let all = try await SymbolCatalog.shared.matching("")
        #expect(all.count > 1000)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.first == .bookmark)
    }

    @Test func localEditVersionAndLookupTrackOnlyLocalMutations() throws {
        let file = URL.temporaryDirectory.appending(path: "edit-version-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let store = SavedPlacesStore(fileURL: file)
        #expect(store.localEditVersion == 0)
        #expect(store.place(withID: place.id) == nil)

        store.toggle(place)
        #expect(store.localEditVersion == 1)
        #expect(store.place(withID: place.id) == place)

        #expect(store.rename(place, to: "Renamed"))
        #expect(store.localEditVersion == 2)
        #expect(store.place(withID: place.id)?.name == "Renamed")

        // Cloud synchronization must not bump localEditVersion or re-trigger refresh loops.
        #expect(store.receiveCloud(store.places, uploadedLocal: store.places))
        #expect(store.localEditVersion == 2)

        // Identical cloud receive succeeds without dirtying state.
        #expect(store.receiveCloud(store.places))
        #expect(store.localEditVersion == 2)
        #expect(!store.hasPendingChanges)
    }

}
