import SwiftUI
@preconcurrency import MapLibre

extension MapCoordinator {
    func updateRoute(on map: MLNMapView, directions: DirectionsModel, animated: Bool) {
        routeDirections = directions
        guard let style = map.style else { return }
        let route = directions.route
        let routeChanged = routeID != route?.id
        let stepChanged = routeChanged || stepID != directions.selectedStep?.id

        if stepChanged {
            removeLine(layerIDs: ["route-highlight", "route-highlight-casing"], sourceID: "route-highlight", from: style)
        }

        if routeChanged {
            removeLine(layerIDs: ["route-line", "route-line-casing"], sourceID: "route-line", from: style)
            if let route {
                addCasedLine(
                    route.points,
                    sourceID: "route-line",
                    casingLayerID: "route-line-casing",
                    fillLayerID: "route-line",
                    casingColor: HartaColors.routeCasing(dark: isDarkStyle),
                    fillColor: HartaColors.routeFill(dark: isDarkStyle),
                    casingWidth: 10,
                    fillWidth: 6,
                    style: style
                )
            }
        }

        if stepChanged, let route, let step = directions.selectedStep {
            addCasedLine(
                Array(route.points[step.start...step.end]),
                sourceID: "route-highlight",
                casingLayerID: "route-highlight-casing",
                fillLayerID: "route-highlight",
                casingColor: HartaColors.routeCasing(dark: isDarkStyle),
                fillColor: HartaColors.routeStepFill(dark: isDarkStyle),
                casingWidth: 12,
                fillWidth: 8,
                style: style
            )
        }

        routeID = route?.id
        stepID = directions.selectedStep?.id

        guard fitsRouteCamera, let route, lastRouteCameraRequest != directions.cameraRequest else { return }
        lastRouteCameraRequest = directions.cameraRequest
        let points: [MapRoute.Point]
        if let step = directions.selectedStep {
            points = Array(route.points[step.start...step.end])
        } else { points = route.points }
        var coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        guard let first = coordinates.first else { return }
        if coordinates.count == 1 {
            map.setCenter(first, zoomLevel: 17, animated: animated)
        } else {
            let line = MLNPolyline(coordinates: &coordinates, count: UInt(coordinates.count))
            map.setVisibleCoordinateBounds(line.overlayBounds,
                edgePadding: UIEdgeInsets(top: 80, left: 35, bottom: 40, right: 35),
                animated: animated, completionHandler: nil)
        }
    }
    private func addCasedLine(
        _ points: [MapRoute.Point],
        sourceID: String,
        casingLayerID: String,
        fillLayerID: String,
        casingColor: UIColor,
        fillColor: UIColor,
        casingWidth: Double,
        fillWidth: Double,
        style: MLNStyle
    ) {
        guard points.count >= 2 else { return }
        var coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let shape = MLNPolyline(coordinates: &coordinates, count: UInt(coordinates.count))
        let source = MLNShapeSource(identifier: sourceID, shape: shape, options: nil)
        style.addSource(source)

        for (layerID, color, width) in [(casingLayerID, casingColor, casingWidth), (fillLayerID, fillColor, fillWidth)] {
            let layer = MLNLineStyleLayer(identifier: layerID, source: source)
            layer.lineColor = NSExpression(forConstantValue: color)
            layer.lineWidth = NSExpression(forConstantValue: width)
            layer.lineJoin = NSExpression(forConstantValue: "round")
            layer.lineCap = NSExpression(forConstantValue: "round")
            style.addLayer(layer)
        }
    }

    private func removeLine(layerIDs: [String], sourceID: String, from style: MLNStyle) {
        for layerID in layerIDs {
            if let layer = style.layer(withIdentifier: layerID) {
                style.removeLayer(layer)
            }
        }
        if let source = style.source(withIdentifier: sourceID) {
            style.removeSource(source)
        }
    }
}
