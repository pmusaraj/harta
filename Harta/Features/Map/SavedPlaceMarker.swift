import UIKit

enum SavedPlaceMarker {
    static let canvasSize: CGFloat = 38
    static let discDiameter: CGFloat = 24

    static func image(icon: SavedPlaceIcon, selected: Bool, dark: Bool, tint: SavedPlaceTint) -> UIImage {
        let size = canvasSize
        let traits = UITraitCollection(userInterfaceStyle: dark ? .dark : .light)
        let ringColor = tint.uiColor.resolvedColor(with: traits)
        let fillColor = tint.markerFillColor(dark: dark)
        return UIGraphicsImageRenderer(size: CGSize(width: size, height: size)).image { ctx in
            if selected {
                ringColor.setStroke()
                let ring = UIBezierPath(ovalIn: CGRect(x: 1.5, y: 1.5, width: 35, height: 35))
                ring.lineWidth = 2.5
                ring.stroke()
            }
            let discInset = (size - discDiameter) / 2
            let circle = UIBezierPath(ovalIn: CGRect(x: discInset, y: discInset, width: discDiameter, height: discDiameter))
            ctx.cgContext.saveGState()
            ctx.cgContext.setShadow(
                offset: CGSize(width: 0, height: 1.25),
                blur: 3,
                color: UIColor.black.withAlphaComponent(dark ? 0.45 : 0.24).cgColor
            )
            fillColor.setFill()
            circle.fill()
            ctx.cgContext.restoreGState()

            let rimColor: UIColor = dark ? .white.withAlphaComponent(0.42) : .white
            rimColor.setStroke()
            circle.lineWidth = dark ? 1.25 : 1.5
            circle.stroke()

            if let symbol = UIImage(systemName: icon.symbol,
                                    withConfiguration: UIImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal) {
                let scale = min(1, 15 / max(symbol.size.width, symbol.size.height))
                let symbolSize = CGSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
                symbol.draw(in: CGRect(x: (size - symbolSize.width) / 2, y: (size - symbolSize.height) / 2,
                                       width: symbolSize.width, height: symbolSize.height))
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}
