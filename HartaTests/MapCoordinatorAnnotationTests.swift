import CoreLocation
@preconcurrency import MapLibre
import Testing
import UIKit
@testable import Harta

@MainActor
struct MapCoordinatorAnnotationTests {
    @Test func userLocationRendersAsNonInteractiveAnnotationViewAboveMarkers() throws {
        let model = MapModel()
        let coordinator = MapCoordinator(model: model) { _ in }
        let mapView = MLNMapView(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
        mapView.delegate = coordinator

        let userCoord = CLLocationCoordinate2D(latitude: 45.5088, longitude: -73.554)
        let savedPlace = Place(
            id: "saved-home",
            name: "Home",
            address: "100 Rue Peel",
            latitude: 45.509,
            longitude: -73.555,
            savedIcon: SavedPlaceIcon.home.rawValue,
            savedTint: SavedPlaceTint.teal.rawValue
        )
        let selectedPlace = Place(
            id: "selected-pin",
            name: "Cafe Olimpico",
            address: "124 Rue Saint-Viateur O",
            latitude: 45.523,
            longitude: -73.601
        )

        coordinator.updateAnnotations(
            on: mapView,
            selected: selectedPlace,
            user: userCoord,
            isDark: false,
            saved: [savedPlace]
        )

        let annotations = try #require(mapView.annotations)
        let userAnnotations = annotations.filter { !($0 is PlaceMapAnnotation) }
        #expect(userAnnotations.count == 1)

        let locationAnnotation = try #require(userAnnotations.first)
        let locationView = try #require(
            coordinator.mapView(mapView, viewFor: locationAnnotation) as? UserLocationAnnotationView
        )
        #expect(!locationView.isEnabled)
        #expect(!locationView.isUserInteractionEnabled)
        #expect(locationView.layer.zPosition >= 1000)
        #expect(locationView.bounds.size == CGSize(width: 36, height: 36))
        #expect(locationView.hitTest(CGPoint(x: 18, y: 18), with: nil) == nil)
        #expect(coordinator.mapView(mapView, imageFor: locationAnnotation) == nil)

        let placeAnnotations = annotations.compactMap { $0 as? PlaceMapAnnotation }
        #expect(placeAnnotations.count == 2)
        for placeAnnotation in placeAnnotations {
            #expect(coordinator.mapView(mapView, viewFor: placeAnnotation) == nil)
            #expect(coordinator.mapView(mapView, imageFor: placeAnnotation) != nil)
        }

        let movedCoord = CLLocationCoordinate2D(latitude: 45.512, longitude: -73.562)
        coordinator.updateAnnotations(
            on: mapView,
            selected: selectedPlace,
            user: movedCoord,
            isDark: false,
            saved: [savedPlace]
        )

        let movedUserAnnotations = (mapView.annotations ?? []).filter { !($0 is PlaceMapAnnotation) }
        #expect(movedUserAnnotations.count == 1)
        let updatedLocation = try #require(movedUserAnnotations.first)
        #expect(updatedLocation.coordinate.latitude == movedCoord.latitude)
        #expect(updatedLocation.coordinate.longitude == movedCoord.longitude)

        coordinator.updateAnnotations(
            on: mapView,
            selected: selectedPlace,
            user: nil,
            isDark: false,
            saved: [savedPlace]
        )
        let clearedUserAnnotations = (mapView.annotations ?? []).filter { !($0 is PlaceMapAnnotation) }
        #expect(clearedUserAnnotations.isEmpty)
    }

    @Test func styleLayerUserLocationSkipsAnnotationViewsAndRendersPuckImage() throws {
        let model = MapModel()
        let coordinator = MapCoordinator(model: model) { _ in }
        coordinator.rendersUserLocationInStyleLayer = true
        let mapView = MLNMapView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
        mapView.delegate = coordinator

        let userCoord = CLLocationCoordinate2D(latitude: 45.5088, longitude: -73.554)
        let savedPlace = Place(
            id: "saved-home",
            name: "Home",
            address: "100 Rue Peel",
            latitude: 45.509,
            longitude: -73.555,
            savedIcon: SavedPlaceIcon.home.rawValue,
            savedTint: SavedPlaceTint.teal.rawValue
        )

        coordinator.updateAnnotations(
            on: mapView,
            selected: nil,
            user: userCoord,
            isDark: false,
            saved: [savedPlace]
        )

        let annotations = mapView.annotations ?? []
        #expect(annotations.filter { !($0 is PlaceMapAnnotation) }.isEmpty)
        #expect(annotations.compactMap { $0 as? PlaceMapAnnotation }.count == 1)
        #expect(coordinator.userLocationCoordinate?.latitude == userCoord.latitude)
        #expect(coordinator.userLocationCoordinate?.longitude == userCoord.longitude)

        coordinator.updateAnnotations(
            on: mapView,
            selected: nil,
            user: nil,
            isDark: true,
            saved: [savedPlace]
        )
        #expect(coordinator.userLocationCoordinate == nil)
        #expect((mapView.annotations ?? []).filter { !($0 is PlaceMapAnnotation) }.isEmpty)

        for dark in [false, true] {
            let puck = MapCoordinator.renderUserLocationImage(dark: dark)
            #expect(puck.size == CGSize(width: 36, height: 36))
            #expect(puck.renderingMode == .alwaysOriginal)
            #expect(puck.cgImage != nil)
        }
    }

    @Test func solid24PointSavedMarkersRenderForAllTintsAndStates() throws {
        var darkFillHexes: Set<String> = []
        var lightFillHexes: Set<String> = []

        for tint in SavedPlaceTint.allCases {
            let lightHex = try hexString(for: tint.markerFillColor(dark: false))
            let darkHex = try hexString(for: tint.markerFillColor(dark: true))
            lightFillHexes.insert(lightHex)
            darkFillHexes.insert(darkHex)

            for dark in [false, true] {
                for selected in [false, true] {
                    let marker = SavedPlaceMarker.image(icon: .home, selected: selected, dark: dark, tint: tint)
                    #expect(marker.size == CGSize(width: 38, height: 38))
                    #expect(marker.renderingMode == .alwaysOriginal)
                    #expect(marker.cgImage != nil)
                }
            }
        }

        #expect(lightFillHexes.count == SavedPlaceTint.allCases.count)
        #expect(darkFillHexes.count == SavedPlaceTint.allCases.count)
    }

    private func hexString(for color: UIColor) throws -> String {
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        let converted = try #require(color.getRed(&r, green: &g, blue: &b, alpha: &a) ? color : nil)
        _ = converted
        return String(
            format: "#%02X%02X%02X",
            Int((r * 255).rounded()),
            Int((g * 255).rounded()),
            Int((b * 255).rounded())
        )
    }
}
