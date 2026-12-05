import UIKit
@preconcurrency import MapLibre

extension MapCoordinator {
    static let liveEVAvailableImage = "harta-ev-available"
    static let liveEVUnavailableImage = "harta-ev-unavailable"
    static let liveEVUnavailableSourceID = "harta-live-ev-unavailable-source"
    static let liveEVUnavailableLayerID = "harta-live-ev-unavailable-layer"
    static let liveEVAvailableSourceID = "harta-live-ev-available-source"
    static let liveEVAvailableLayerID = "harta-live-ev-available-layer"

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
            removeLiveEVLayer(id: Self.liveEVAvailableLayerID, sourceID: Self.liveEVAvailableSourceID, from: style)
            removeLiveEVLayer(id: Self.liveEVUnavailableLayerID, sourceID: Self.liveEVUnavailableSourceID, from: style)
            return
        }

        let available = stations.filter { $0.hasLiveStatus && $0.availableCount > 0 }
        let unavailable = stations.filter { !$0.hasLiveStatus || $0.availableCount == 0 }

        // Add unavailable layer before available layer so green pins always render on top.
        upsertLiveEVLayer(
            stations: unavailable,
            sourceID: Self.liveEVUnavailableSourceID,
            layerID: Self.liveEVUnavailableLayerID,
            imageName: Self.liveEVUnavailableImage,
            available: false,
            isDark: isDark,
            in: style
        )
        upsertLiveEVLayer(
            stations: available,
            sourceID: Self.liveEVAvailableSourceID,
            layerID: Self.liveEVAvailableLayerID,
            imageName: Self.liveEVAvailableImage,
            available: true,
            isDark: isDark,
            in: style
        )
    }

    func liveEVStation(at point: CGPoint, on map: MLNMapView) -> EVStationAvailability? {
        guard MapOverlay.chargers.isEnabled(in: overlaySelection) else { return nil }
        let area = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
        for layerID in [Self.liveEVAvailableLayerID, Self.liveEVUnavailableLayerID] {
            let features = map.visibleFeatures(in: area, styleLayerIdentifiers: [layerID])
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
        available: Bool,
        isDark: Bool,
        in style: MLNStyle
    ) {
        guard !stations.isEmpty else {
            removeLiveEVLayer(id: layerID, sourceID: sourceID, from: style)
            return
        }

        let features: [MLNPointFeature] = stations.map { station in
            let feature = MLNPointFeature()
            feature.coordinate = station.place.coordinate
            feature.attributes = [
                "id": station.id,
                "name": station.place.name,
            ]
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

        let layer: MLNSymbolStyleLayer
        if let existingLayer = style.layer(withIdentifier: layerID) as? MLNSymbolStyleLayer {
            layer = existingLayer
        } else {
            layer = MLNSymbolStyleLayer(identifier: layerID, source: source)
            layer.iconImageName = NSExpression(forConstantValue: imageName)
            layer.iconScale = NSExpression(forConstantValue: 1.0)
            layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            layer.text = NSExpression(forKeyPath: "name")
            layer.textFontNames = NSExpression(forConstantValue: ["Noto Sans Regular"])
            layer.textFontSize = NSExpression(forConstantValue: 12)
            layer.textAnchor = NSExpression(forConstantValue: "top")
            layer.textOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: 1.2)))
            layer.maximumTextWidth = NSExpression(forConstantValue: 10)
            layer.textOptional = NSExpression(forConstantValue: true)
            layer.textHaloWidth = NSExpression(forConstantValue: 2)
            style.addLayer(layer)
        }

        let textColor: UIColor = if available {
            isDark
                ? UIColor(red: 0xF0 / 255.0, green: 0xF2 / 255.0, blue: 0xF4 / 255.0, alpha: 1)
                : UIColor(red: 0x23 / 255.0, green: 0x84 / 255.0, blue: 0x5B / 255.0, alpha: 1)
        } else {
            isDark
                ? UIColor(red: 0x9C / 255.0, green: 0xA3 / 255.0, blue: 0xAF / 255.0, alpha: 1)
                : UIColor(red: 0x6B / 255.0, green: 0x72 / 255.0, blue: 0x80 / 255.0, alpha: 1)
        }
        let haloColor: UIColor = isDark
            ? UIColor(red: 0x17 / 255.0, green: 0x1B / 255.0, blue: 0x20 / 255.0, alpha: 1)
            : .white

        layer.textColor = NSExpression(forConstantValue: textColor)
        layer.textHaloColor = NSExpression(forConstantValue: haloColor)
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
        let items = stations.map { "\($0.id):\($0.hasLiveStatus && $0.availableCount > 0)" }
        return "\(isDark)|\(items.joined(separator: ","))"
    }
}
