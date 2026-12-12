import UIKit
@preconcurrency import MapLibre

extension MapCoordinator {
    static let liveEVAvailableImage = "harta-ev-available"
    static let liveEVOccupiedImage = "harta-ev-occupied"
    static let liveEVOutOfServiceImage = "harta-ev-out-of-service"
    static let liveEVUnknownImage = "harta-ev-unknown"

    static let liveEVUnknownSourceID = "harta-live-ev-unknown-source"
    static let liveEVUnknownLayerID = "harta-live-ev-unknown-layer"
    static let liveEVOutOfServiceSourceID = "harta-live-ev-out-of-service-source"
    static let liveEVOutOfServiceLayerID = "harta-live-ev-out-of-service-layer"
    static let liveEVOccupiedSourceID = "harta-live-ev-occupied-source"
    static let liveEVOccupiedLayerID = "harta-live-ev-occupied-layer"
    static let liveEVAvailableSourceID = "harta-live-ev-available-source"
    static let liveEVAvailableLayerID = "harta-live-ev-available-layer"

    private static let liveEVLayerSpecs: [(
        status: EVStationAvailability.AvailabilityStatus,
        sourceID: String,
        layerID: String,
        imageName: String
    )] = [
        (.unknown, liveEVUnknownSourceID, liveEVUnknownLayerID, liveEVUnknownImage),
        (.outOfService, liveEVOutOfServiceSourceID, liveEVOutOfServiceLayerID, liveEVOutOfServiceImage),
        (.occupied, liveEVOccupiedSourceID, liveEVOccupiedLayerID, liveEVOccupiedImage),
        (.available, liveEVAvailableSourceID, liveEVAvailableLayerID, liveEVAvailableImage),
    ]

    func updateLiveEVChargers(on map: MLNMapView, stations: [EVStationAvailability], isDark: Bool) {
        liveEVStations = stations
        liveEVStationsByID = Dictionary(
            stations.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        let chargersVisible = MapOverlay.chargers.isEnabled(in: overlaySelection)
        let signature = Self.liveEVSignature(
            visible: chargersVisible,
            isDark: isDark,
            stations: stations
        )
        if map.style != nil, signature == lastLiveEVSignature {
            return
        }
        guard let style = map.style else { return }
        lastLiveEVSignature = signature

        guard chargersVisible, !stations.isEmpty else {
            for spec in Self.liveEVLayerSpecs {
                removeLiveEVLayer(id: spec.layerID, sourceID: spec.sourceID, from: style)
            }
            if rendersUserLocationInStyleLayer {
                bringUserLocationLayerToFront(in: style)
            }
            return
        }

        let grouped = Dictionary(grouping: stations, by: \.availabilityStatus)
        // Render in ascending priority so green available pins always sit on top.
        for (index, spec) in Self.liveEVLayerSpecs.enumerated() {
            let higherLayerIDs = Self.liveEVLayerSpecs[(index + 1)...].map(\.layerID)
            upsertLiveEVLayer(
                stations: grouped[spec.status] ?? [],
                sourceID: spec.sourceID,
                layerID: spec.layerID,
                imageName: spec.imageName,
                higherLayerIDs: higherLayerIDs,
                in: style
            )
        }
        if rendersUserLocationInStyleLayer {
            bringUserLocationLayerToFront(in: style)
        }
    }

    func liveEVStation(at point: CGPoint, on map: MLNMapView) -> EVStationAvailability? {
        guard MapOverlay.chargers.isEnabled(in: overlaySelection) else { return nil }
        let area = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
        for spec in Self.liveEVLayerSpecs.reversed() {
            let features = map.visibleFeatures(in: area, styleLayerIdentifiers: [spec.layerID])
            if let feature = features.compactMap({ $0 as? MLNPointFeature }).min(by: {
                let a = map.convert($0.coordinate, toPointTo: map)
                let b = map.convert($1.coordinate, toPointTo: map)
                return hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
            }),
               let stationID = feature.attribute(forKey: "id") as? String,
               let station = liveEVStationsByID[stationID] {
                return station
            }
        }
        return nil
    }

    // MARK: - Helpers

    private func upsertLiveEVLayer(
        stations: [EVStationAvailability],
        sourceID: String,
        layerID: String,
        imageName: String,
        higherLayerIDs: [String],
        in style: MLNStyle
    ) {
        guard !stations.isEmpty else {
            removeLiveEVLayer(id: layerID, sourceID: sourceID, from: style)
            return
        }

        let features: [MLNPointFeature] = stations.map { station in
            let feature = MLNPointFeature()
            feature.coordinate = station.place.coordinate
            feature.attributes = ["id": station.id]
            return feature
        }
        let collection = MLNShapeCollectionFeature(shapes: features)

        let source: MLNShapeSource
        if let existingSource = style.source(withIdentifier: sourceID) as? MLNShapeSource {
            existingSource.shape = collection
            source = existingSource
        } else {
            source = MLNShapeSource(identifier: sourceID, shape: collection, options: nil)
            style.addSource(source)
        }

        if style.layer(withIdentifier: layerID) == nil {
            let layer = MLNSymbolStyleLayer(identifier: layerID, source: source)
            layer.iconImageName = NSExpression(forConstantValue: imageName)
            layer.iconScale = NSExpression(forConstantValue: 1.0)
            layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            if let sibling = higherLayerIDs.lazy.compactMap({ style.layer(withIdentifier: $0) }).first {
                style.insertLayer(layer, below: sibling)
            } else {
                style.addLayer(layer)
            }
        }
    }

    private func removeLiveEVLayer(id layerID: String, sourceID: String, from style: MLNStyle) {
        if let layer = style.layer(withIdentifier: layerID) {
            style.removeLayer(layer)
        }
        if let source = style.source(withIdentifier: sourceID) {
            style.removeSource(source)
        }
    }

    private static func liveEVSignature(
        visible: Bool,
        isDark: Bool,
        stations: [EVStationAvailability]
    ) -> String {
        guard visible else { return "hidden" }
        let items = stations.map { "\($0.id):\($0.availabilityStatus)" }
        return "\(isDark)|\(items.joined(separator: ","))"
    }
}
