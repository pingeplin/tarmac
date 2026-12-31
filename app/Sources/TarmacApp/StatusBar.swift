import AppKit
import TarmacKit

/// The strip under the board: `▞ tarmac`, the daemon link, the update mark, and
/// on the right the active board's card count.
@MainActor
final class StatusBar: NSView, ThemeFollowing {
    static let height: CGFloat = 27

    private static let padX: CGFloat = 12
    private static let gap: CGFloat = 8
    private static let markGap: CGFloat = 12
    private static let borderWidth: CGFloat = 1

    private let topBorder = NSView()
    private let glyph = ChromeLabel("▞", size: 10.5, color: Theme.agent)
    private let brand = ChromeLabel("tarmac", size: 10.5, color: Theme.faint)
    private let link = ChromeLabel(size: 10.5, color: Theme.faint)
    private let mark = ChromeButton(look: .bare)
    private let count = ChromeLabel(size: 10.5, color: Theme.faint)

    /// The update mark was clicked.
    var onUpdateMark: (() -> Void)? {
        didSet { mark.onClick = onUpdateMark }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        topBorder.wantsLayer = true
        themeChanged()
        addSubview(topBorder)
        for view in [glyph, brand, link, mark, count] { addSubview(view) }
        mark.isHidden = true

        setCardCount(0)
    }

    func themeChanged() {
        layer?.backgroundColor = Theme.bg1.cgColor
        topBorder.layer?.backgroundColor = Theme.lineSoft.cgColor
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func setCardCount(_ cards: Int) {
        let text = ChromeText.cardCount(cards)
        guard text != count.stringValue else { return }
        count.stringValue = text
        needsLayout = true
    }

    /// The daemon link: `attached` while connected, else why it is not.
    func setConnection(_ status: ConnectionStatus) {
        link.stringValue = status.label
        link.setColor(status.connected ? Theme.ok : Theme.amber)
        needsLayout = true
    }

    /// `text` is the mark, nil for none.
    func setUpdateMark(_ text: String?) {
        mark.isHidden = text == nil
        mark.text = text ?? ""
        needsLayout = true
    }

    override func layout() {
        super.layout()
        topBorder.frame = NSRect(x: 0, y: 0, width: bounds.width, height: Self.borderWidth)

        let countSize = count.textSize
        let countX = bounds.width - Self.padX - countSize.width
        count.place(at: CGPoint(x: countX, y: rowY(countSize)))

        var x = Self.padX
        for label in [glyph, brand] {
            let size = label.textSize
            label.place(at: CGPoint(x: x, y: rowY(size)))
            x += size.width + Self.gap
        }
        // A long reason gives way to the mark and the count instead of running
        // under them.
        let linkSize = link.textSize
        let markSize = mark.fittedSize
        let linkWidth = StatusBarLayout.linkWidth(
            text: linkSize.width, room: countX - Self.gap - x, gap: Self.markGap,
            mark: mark.isHidden ? nil : markSize.width)
        link.place(at: CGPoint(x: x, y: rowY(linkSize)), width: linkWidth)
        mark.frame = NSRect(
            origin: CGPoint(x: (x + linkWidth + Self.markGap).rounded(), y: rowY(markSize)), size: markSize)
    }

    /// Centres a label in the strip below its top border.
    private func rowY(_ size: NSSize) -> CGFloat {
        (Self.borderWidth + (bounds.height - Self.borderWidth - size.height) / 2).rounded()
    }
}
