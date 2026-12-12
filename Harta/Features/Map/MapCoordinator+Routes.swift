import SwiftUI
@preconcurrency import MapLibre

extension MapCoordinator {
    static let completedRouteLineOpacity: Double = 0.5

    func updateRoute(on map: MLNMapView, directions: DirectionsModel, animated: Bool) {
        routeDirections = directions
        let route = directions.route
        let selectedStep = directions.selectedStep
        let hasProgress = directions.hasRouteProgress
        let completedPoints = directions.completedRoutePoints
        let remainingPoints = directions.remainingRoutePoints
        let progressVersion = directions.routeProgressVersion
        guard let style = map.style else { return }

        let routeChanged = routeID != route?.id
        let progressChanged = routeChanged || lastRouteProgressVersion != progressVersion
        let stepChanged = routeChanged || stepID != selectedStep?.id

        if stepChanged {
            removeLine(layerIDs: ["route-highlight", "route-highlight-casing"], sourceID: "route-highlight", from: style)
        }

        if let route {
            if routeChanged || progressChanged {
                if routeChanged {
                    removeLine(layerIDs: ["route-completed-line", "route-completed-casing"], sourceID: "route-completed-line", from: style)
                    removeLine(layerIDs: ["route-line", "route-line-casing"], sourceID: "route-line", from: style)
                }

                let completedPointsToDraw = hasProgress ? completedPoints : []
                let remainingPointsToDraw = hasProgress ? remainingPoints : route.points

                upsertCasedLine(
                    completedPointsToDraw,
                    sourceID: "route-completed-line",
                    casingLayerID: "route-completed-casing",
                    fillLayerID: "route-completed-line",
                    casingColor: HartaColors.routeCasing(dark: isDarkStyle),
                    fillColor: HartaColors.routeFill(dark: isDarkStyle),
                    casingWidth: 10,
                    fillWidth: 6,
                    opacity: Self.completedRouteLineOpacity,
                    belowLayerID: "route-line-casing",
                    forceRecreate: routeChanged,
                    style: style
                )

                upsertCasedLine(
                    remainingPointsToDraw,
                    sourceID: "route-line",
                    casingLayerID: "route-line-casing",
                    fillLayerID: "route-line",
                    casingColor: HartaColors.routeCasing(dark: isDarkStyle),
                    fillColor: HartaColors.routeFill(dark: isDarkStyle),
                    casingWidth: 10,
                    fillWidth: 6,
                    opacity: 1.0,
                    belowLayerID: nil,
                    forceRecreate: routeChanged,
                    style: style
                )
            }
        } else if routeChanged {
            removeLine(layerIDs: ["route-completed-line", "route-completed-casing"], sourceID: "route-completed-line", from: style)
            removeLine(layerIDs: ["route-line", "route-line-casing"], sourceID: "route-line", from: style)
        }

        if stepChanged, let route, let step = selectedStep {
            addCasedLine(
                Array(route.points[step.start...step.end]),
                sourceID: "route-highlight",
                casingLayerID: "route-highlight-casing",
                fillLayerID: "route-highlight",
                casingColor: HartaColors.routeCasing(dark: isDarkStyle),
                fillColor: HartaColors.routeStepFill(dark: isDarkStyle),
                casingWidth: 12,
                fillWidth: 8,
                opacity: 1.0,
                belowLayerID: nil,
                style: style
            )
        }

        routeID = route?.id
        stepID = selectedStep?.id
        lastRouteProgressVersion = progressVersion
        if rendersUserLocationInStyleLayer {
            bringUserLocationLayerToFront(in: style)
        }

        guard fitsRouteCamera, let route, lastRouteCameraRequest != directions.cameraRequest else { return }
        lastRouteCameraRequest = directions.cameraRequest
        let points: [MapRoute.Point]
        if let step = selectedStep {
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

    private func upsertCasedLine(
        _ points: [MapRoute.Point],
        sourceID: String,
        casingLayerID: String,
        fillLayerID: String,
        casingColor: UIColor,
        fillColor: UIColor,
        casingWidth: Double,
        fillWidth: Double,
        opacity: Double,
        belowLayerID: String?,
        forceRecreate: Bool,
        style: MLNStyle
    ) {
        guard points.count >= 2 else {
            removeLine(layerIDs: [fillLayerID, casingLayerID], sourceID: sourceID, from: style)
            return
        }

        var coordinates = points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let shape = MLNPolyline(coordinates: &coordinates, count: UInt(coordinates.count))

        if !forceRecreate,
           let source = style.source(withIdentifier: sourceID) as? MLNShapeSource,
           style.layer(withIdentifier: fillLayerID) != nil {
            source.shape = shape
            return
        }

        removeLine(layerIDs: [fillLayerID, casingLayerID], sourceID: sourceID, from: style)
        addCasedLine(
            points,
            sourceID: sourceID,
            casingLayerID: casingLayerID,
            fillLayerID: fillLayerID,
            casingColor: casingColor,
            fillColor: fillColor,
            casingWidth: casingWidth,
            fillWidth: fillWidth,
            opacity: opacity,
            belowLayerID: belowLayerID,
            style: style
        )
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
        opacity: Double,
        belowLayerID: String?,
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
            layer.lineOpacity = NSExpression(forConstantValue: opacity)
            layer.lineJoin = NSExpression(forConstantValue: "round")
            layer.lineCap = NSExpression(forConstantValue: "round")
            if let belowLayerID, let sibling = style.layer(withIdentifier: belowLayerID) {
                style.insertLayer(layer, below: sibling)
            } else {
                style.addLayer(layer)
            }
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
