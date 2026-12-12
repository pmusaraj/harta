import UIKit
@preconcurrency import MapLibre

extension MapCoordinator {
    static let userLocationImage = "harta-user-location"
    static let userLocationSourceID = "harta-user-location-source"
    static let userLocationLayerID = "harta-user-location-layer"

    private static let cachedLightOverlayImages: [String: UIImage] = buildOverlayImages(dark: false)
    private static let cachedDarkOverlayImages: [String: UIImage] = buildOverlayImages(dark: true)

    func updateOverlays(on map: MLNMapView) {
        guard let style = map.style, lastOverlaySelection != overlaySelection else { return }
        for overlay in MapOverlay.allCases {
            style.layer(withIdentifier: overlay.layerIdentifier)?.isVisible = overlay.isEnabled(in: overlaySelection)
        }
        lastOverlaySelection = overlaySelection
    }

    func installOverlayImages(in style: MLNStyle, isDark: Bool) {
        let images = isDark ? Self.cachedDarkOverlayImages : Self.cachedLightOverlayImages
        for (name, image) in images {
            style.setImage(image, forName: name)
        }
    }

    private static func buildOverlayImages(dark: Bool) -> [String: UIImage] {
        var images: [String: UIImage] = [:]
        let uncheckedChargerColor = HartaColors.overlayNeutral(dark: dark)
        for overlay in MapOverlay.allCases where overlay != .cycling && overlay != .transit && overlay != .essentials {
            let color: UIColor = switch overlay {
            case .chargers: uncheckedChargerColor
            case .parking: HartaColors.overlayBlue(dark: dark)
            default: HartaColors.overlayPetrol(dark: dark)
            }
            images[overlay.layerIdentifier] = renderMarker(symbol: overlay.symbol, color: color, dark: dark)
        }
        images[Self.liveEVAvailableImage] = renderMarker(
            symbol: MapOverlay.chargers.symbol,
            color: HartaColors.overlayGreen(dark: dark),
            dark: dark
        )
        images[Self.liveEVOccupiedImage] = renderMarker(
            symbol: MapOverlay.chargers.symbol,
            color: HartaColors.overlayOchre(dark: dark),
            dark: dark
        )
        images[Self.liveEVOutOfServiceImage] = renderMarker(
            symbol: "ev.charger.slash.fill",
            color: HartaColors.overlayRed(dark: dark),
            dark: dark
        )
        images[Self.liveEVUnknownImage] = renderMarker(
            symbol: MapOverlay.chargers.symbol,
            color: uncheckedChargerColor,
            dark: dark
        )

        for kind in EssentialKind.allCases {
            let color: UIColor = switch kind {
            case .pharmacy: HartaColors.overlayGreen(dark: dark)
            case .convenience: HartaColors.overlayBlue(dark: dark)
            case .grocery: HartaColors.overlayOchre(dark: dark)
            case .atm: HartaColors.overlayPetrol(dark: dark)
            }
            images[kind.imageName] = renderMarker(symbol: kind.symbol, color: color, dark: dark)
        }
        for kind in TransitKind.allCases {
            images[kind.imageName] = renderMarker(
                symbol: kind.symbol,
                color: kind == .bus ? HartaColors.overlayBlue(dark: dark) : HartaColors.overlayPlum(dark: dark),
                dark: dark
            )
        }
        images[Self.userLocationImage] = renderUserLocationImage(dark: dark)
        return images
    }

    static func renderUserLocationImage(dark: Bool) -> UIImage {
        let diameter: CGFloat = 36
        let trait = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let blue = UIColor.systemBlue.resolvedColor(with: trait)
        return UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter)).image { _ in
            blue.withAlphaComponent(0.22).setFill()
            UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: diameter, height: diameter)).fill()

            if let context = UIGraphicsGetCurrentContext() {
                context.saveGState()
                context.setShadow(
                    offset: CGSize(width: 0, height: 1),
                    blur: 3,
                    color: UIColor.black.withAlphaComponent(0.28).cgColor
                )
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 7, y: 7, width: 22, height: 22)).fill()
                context.restoreGState()
            } else {
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 7, y: 7, width: 22, height: 22)).fill()
            }

            blue.setFill()
            UIBezierPath(ovalIn: CGRect(x: 10, y: 10, width: 16, height: 16)).fill()
        }.withRenderingMode(.alwaysOriginal)
    }

    func updateUserLocationLayer(on map: MLNMapView, coordinate: CLLocationCoordinate2D?) {
        setUserLocationCoordinate(coordinate)
        guard let style = map.style else { return }
        guard rendersUserLocationInStyleLayer, let coordinate, CLLocationCoordinate2DIsValid(coordinate) else {
            if let layer = style.layer(withIdentifier: Self.userLocationLayerID) {
                style.removeLayer(layer)
            }
            if let source = style.source(withIdentifier: Self.userLocationSourceID) {
                style.removeSource(source)
            }
            return
        }

        if style.image(forName: Self.userLocationImage) == nil {
            style.setImage(Self.renderUserLocationImage(dark: isDarkStyle), forName: Self.userLocationImage)
        }

        let feature = MLNPointFeature()
        feature.coordinate = coordinate

        let source: MLNShapeSource
        if let existingSource = style.source(withIdentifier: Self.userLocationSourceID) as? MLNShapeSource {
            existingSource.shape = feature
            source = existingSource
        } else {
            source = MLNShapeSource(identifier: Self.userLocationSourceID, shape: feature, options: nil)
            style.addSource(source)
        }

        if style.layer(withIdentifier: Self.userLocationLayerID) == nil {
            let layer = MLNSymbolStyleLayer(identifier: Self.userLocationLayerID, source: source)
            layer.iconImageName = NSExpression(forConstantValue: Self.userLocationImage)
            layer.iconScale = NSExpression(forConstantValue: 1.0)
            layer.iconAllowsOverlap = NSExpression(forConstantValue: true)
            layer.iconIgnoresPlacement = NSExpression(forConstantValue: true)
            layer.iconPitchAlignment = NSExpression(forConstantValue: "viewport")
            layer.iconRotationAlignment = NSExpression(forConstantValue: "viewport")
            style.addLayer(layer)
        }
        bringUserLocationLayerToFront(in: style)
    }

    func bringUserLocationLayerToFront(in style: MLNStyle) {
        guard let layer = style.layer(withIdentifier: Self.userLocationLayerID),
              style.layers.last !== layer else { return }
        style.removeLayer(layer)
        style.addLayer(layer)
    }

    private static func renderMarker(symbol: String, color: UIColor, dark: Bool) -> UIImage {
        let diameter: CGFloat = 22
        let trait = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        return UIGraphicsImageRenderer(size: CGSize(width: diameter, height: diameter)).image { _ in
            color.resolvedColor(with: trait).setFill()
            let circle = UIBezierPath(ovalIn: CGRect(x: 1, y: 1, width: diameter - 2, height: diameter - 2))
            circle.fill()
            let strokeColor: UIColor = dark ? .white.withAlphaComponent(0.42) : .white
            strokeColor.setStroke()
            circle.lineWidth = dark ? 1.25 : 1.5
            circle.stroke()
            if let icon = UIImage(systemName: symbol,
                                  withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let scale = min(1, 14 / max(icon.size.width, icon.size.height))
                let size = CGSize(width: icon.size.width * scale, height: icon.size.height * scale)
                icon.draw(in: CGRect(x: (diameter - size.width) / 2, y: (diameter - size.height) / 2,
                                     width: size.width, height: size.height))
            }
        }
    }

    @objc func selectOverlay(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended, let map = gesture.view as? MLNMapView else { return }
        let point = gesture.location(in: map)
        if let selected = model.selectedPlace {
            let marker = map.convert(selected.coordinate, toPointTo: map)
            if hypot(marker.x - point.x, marker.y - point.y) <= 22 {
                onSelect(selected)
                return
            }
        }
        if let saved = savedPlace(at: point, on: map) {
            onSelect(saved)
            return
        }
        if let station = liveEVStation(at: point, on: map) {
            onSelectEVStation?(station)
            return
        }
        let enabled = MapOverlay.allCases.filter { $0 != .cycling && $0.isEnabled(in: overlaySelection) }
        guard !enabled.isEmpty else {
            onDeselect?()
            return
        }
        let area = CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44)
        let features = map.visibleFeatures(in: area, styleLayerIdentifiers: Set(enabled.map(\.layerIdentifier)))
        guard let feature = features.compactMap({ $0 as? MLNPointFeature }).min(by: {
            let a = map.convert($0.coordinate, toPointTo: map)
            let b = map.convert($1.coordinate, toPointTo: map)
            return hypot(a.x - point.x, a.y - point.y) < hypot(b.x - point.x, b.y - point.y)
        }) else {
            onDeselect?()
            return
        }
        let subclass = feature.attribute(forKey: "subclass") as? String ?? "Place"
        let kind = EssentialKind.from(subclass: subclass)?.title
            ?? TransitKind.from(subclass: subclass)?.title
            ?? subclass.replacing("_", with: " ").capitalized
        let preferredLanguage = Locale.preferredLanguages.first?
            .split(whereSeparator: { $0 == "-" || $0 == "_" })
            .first
            .map(String.init)
        let localizedName = preferredLanguage.flatMap { feature.attribute(forKey: "name:\($0)") as? String }
        let name = localizedName
            ?? feature.attribute(forKey: "name:en") as? String
            ?? feature.attribute(forKey: "name") as? String
        let coordinate = feature.coordinate
        onSelect(Place(id: "overlay:\(coordinate.latitude):\(coordinate.longitude):\(kind)",
                       name: name.flatMap { $0.isEmpty ? nil : $0 } ?? kind, address: kind,
                       latitude: coordinate.latitude, longitude: coordinate.longitude))
    }
}
