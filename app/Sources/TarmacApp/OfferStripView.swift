import AppKit
import TarmacKit

/// A terminal card's strip: a dead card's `reopen here  ⏎` (2611.0011), or the
/// `resuming…` line of a card whose guard holds (2612.0003). It is pinned to
/// the bottom of the card's body, over the content, and wraps inside the
/// card's width. It uses the chip metrics (`ChipMetrics`), laid out at
/// the board's zoom, with a fill: it is opaque chrome over terminal text.
///
/// It is a sibling of its card in the board's card layer, stacked just above
/// it, not a subview: a dead card dims itself with `alphaValue`, which would
/// dim every subview, and the offer is drawn at full opacity.
@MainActor
final class OfferStripView: NSView, FontFollowing, ThemeFollowing {
    private static let inset: CGFloat = 6

    /// What the strip was last measured for; a pan moves it only.
    private struct Measured: Equatable {
        let bodySize: CGSize
        let scale: CardScale
        let text: String
    }

    private var measured: Measured?
    private var height: CGFloat = 0

    /// The card it belongs to, which places it and stacks it.
    private(set) weak var card: CardView?
    private let label = NSTextField(wrappingLabelWithString: "")
    private var scale = CardScale(zoom: 1, backing: 2)
    /// The press of a reopen offer, which makes the whole strip a button; nil
    /// for the `resuming…` line, which takes no press.
    var onPress: (() -> Void)?
    private var text = ""

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init(card: CardView) {
        self.card = card
        super.init(frame: .zero)
        wantsLayer = true
        label.isSelectable = false
        label.drawsBackground = false
        label.isBordered = false
        addSubview(label)
        themeChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func themeChanged() {
        layer?.borderColor = Theme.lineSoft.cgColor
        layer?.backgroundColor = Theme.termBg.cgColor
        label.textColor = Theme.text
        paintText()
    }

    /// The card places the strip again, which measures it for the new font.
    func fontsChanged() {
        measured = nil
        apply(scale)
        card?.needsLayout = true
    }

    func show(lines: [String]) {
        text = lines.joined(separator: "\n")
        paintText()
    }

    private func paintText() {
        let font = label.font ?? Theme.mono(9)
        label.attributedStringValue = NSAttributedString(
            string: text, attributes: [.font: font, .foregroundColor: Theme.text])
    }

    func apply(_ scale: CardScale) {
        self.scale = scale
        label.font = Theme.mono(scale.length(ChipMetrics.fontSize))
        paintText()
        layer?.cornerRadius = scale.length(ChipMetrics.cornerRadius)
        layer?.borderWidth = scale.line(1)
    }

    /// Lays the strip out along the bottom of `body`, a rect in the card
    /// layer's coordinates: its wrapped text. The text is measured again only
    /// when what it depends on changed.
    func place(along body: CGRect) {
        let inset = scale.length(Self.inset)
        let width = max(0, body.width - 2 * inset)
        let now = Measured(bodySize: body.size, scale: scale, text: text)
        if now != measured {
            measured = now
            let padX = scale.length(ChipMetrics.padX)
            let padY = scale.length(ChipMetrics.padY)
            let textWidth = max(0, width - 2 * padX)
            let textHeight = ceil(label.sizeThatFits(NSSize(width: textWidth, height: .greatestFiniteMagnitude)).height)
            label.frame = NSRect(x: padX, y: padY, width: textWidth, height: textHeight)
            height = min(padY + textHeight + padY, body.height)
            frame.size = NSSize(width: width, height: height)
        }
        frame.origin = NSPoint(x: body.minX + inset, y: body.maxY - inset - height)
    }

    /// A reopen strip is one button. A press on the `resuming…` line falls
    /// through to the card, which selects it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard onPress != nil, super.hitTest(point) != nil else { return nil }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
    }
}
