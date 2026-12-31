import AppKit
import TarmacKit

/// One line of code or a path in a box, on a panel.
@MainActor
final class CodeLabel: NSView, FontFollowing, ThemeFollowing {
    /// The padding inside a border of 1.
    private static let inset = NSSize(width: 10, height: 7)

    private let label = ChromeLabel(size: 11, color: Theme.termFg)

    var text = "" {
        didSet { label.stringValue = text }
    }

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 6
        addSubview(label)
        themeChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func fontsChanged() { needsLayout = true }

    func themeChanged() {
        layer?.backgroundColor = Theme.termBg.cgColor
        layer?.borderColor = Theme.lineSoft.cgColor
    }

    var fittedHeight: CGFloat { (Theme.chrome(15) + 2 * Self.inset.height).rounded(.up) }

    override func layout() {
        super.layout()
        label.place(
            at: CGPoint(x: Self.inset.width, y: (bounds.height - label.lineHeight) / 2),
            width: bounds.width - 2 * Self.inset.width)
    }
}
