@preconcurrency import MapLibre
import UIKit

@MainActor
final class UserLocationAnnotationView: MLNAnnotationView {
    static let defaultReuseIdentifier = "user-location"
    static let diameter: CGFloat = 36

    override init(annotation: (any MLNAnnotation)?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        configure()
    }

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        configure()
    }

    required init?(coder: NSCoder) { nil }

    override func prepareForReuse() {
        super.prepareForReuse()
        isEnabled = false
        isUserInteractionEnabled = false
        layer.zPosition = 1000
        setNeedsDisplay()
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        nil
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        false
    }

    override func draw(_ rect: CGRect) {
        let blue = UIColor.systemBlue.resolvedColor(with: traitCollection)
        blue.withAlphaComponent(0.18).setFill()
        UIBezierPath(ovalIn: CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter)).fill()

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
    }

    private func configure() {
        frame = CGRect(x: 0, y: 0, width: Self.diameter, height: Self.diameter)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isEnabled = false
        isUserInteractionEnabled = false
        scalesWithViewingDistance = false
        rotatesToMatchCamera = false
        layer.zPosition = 1000
        accessibilityElementsHidden = true
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: UserLocationAnnotationView, _) in
            view.setNeedsDisplay()
        }
    }
}
