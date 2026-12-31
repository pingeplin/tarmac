import AppKit
import TarmacKit

/// The update panel's bar: filled as far as the download is, or with a piece
/// that moves while nothing can be measured.
@MainActor
final class UpdateProgressBar: NSView, ThemeFollowing {
    static let height: CGFloat = 4

    private static let radius: CGFloat = 2
    private static let pieceWidth: CGFloat = 0.28
    /// Where the piece rests when the user wants no motion.
    private static let pieceRest: CGFloat = 0.34
    private static let sweep: CFTimeInterval = 1.4

    private let fill = CALayer()

    var progress = UpdatePanel.Progress.moving {
        didSet { if progress != oldValue { needsLayout = true } }
    }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.radius
        layer?.masksToBounds = true
        fill.cornerRadius = Self.radius
        layer?.addSublayer(fill)
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
        themeChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func themeChanged() {
        layer?.backgroundColor = Theme.bg3.cgColor
        fill.backgroundColor = Theme.muted.cgColor
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        fill.removeAllAnimations()
        switch progress {
        case .fraction(let part):
            setAccessibilityValue(part)
            fill.frame = CGRect(x: 0, y: 0, width: bounds.width * part, height: bounds.height)
        case .moving:
            setAccessibilityValue(nil)
            let width = bounds.width * Self.pieceWidth
            fill.frame = CGRect(x: bounds.width * Self.pieceRest, y: 0, width: width, height: bounds.height)
            if !Theme.reduceMotion {
                fill.add(Self.sweep(from: -width / 2, to: bounds.width + width / 2), forKey: "sweep")
            }
        }
    }

    private static func sweep(from start: CGFloat, to end: CGFloat) -> CAAnimation {
        let animation = CABasicAnimation(keyPath: "position.x")
        animation.fromValue = start
        animation.toValue = end
        animation.duration = sweep
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        return animation
    }
}
