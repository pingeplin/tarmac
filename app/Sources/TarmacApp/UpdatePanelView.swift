import AppKit
import TarmacKit

/// The one panel of an update (spec 2612.0006) and of the command line tool
/// (2612.0007), at the board's bottom left. It
/// draws an `UpdatePanel` and reports presses. The views are made once and
/// hidden when unused, so a press is not lost when the text changes under it.
@MainActor
final class UpdatePanelView: NSView, FontFollowing, ThemeFollowing {
    private static let width: CGFloat = 400
    /// The padding inside a border of 1.
    private static let inset = NSSize(width: 17, height: 15)
    private static let gap: CGFloat = 10
    /// More room above the buttons.
    private static let buttonsGap: CGFloat = 14
    private static let buttonGap: CGFloat = 8
    private static let lineHeight: CGFloat = 17

    var onPress: ((UpdatePanel.Button) -> Void)?
    var onLink: ((String) -> Void)?

    private let title = ChromeLabel(size: 12, weight: .semibold, color: Theme.text)
    private let body = NSTextField(wrappingLabelWithString: "")
    private let bar = UpdateProgressBar()
    private let detail = ChromeLabel(size: 10, color: Theme.faint)
    private let path = CodeLabel()
    private let link = ChromeButton(look: .link)
    private let buttons: [(id: UpdatePanel.Button, view: ChromeButton)] =
        [.update, .later, .skip, .cancel, .ok].map { ($0, ChromeButton($0.title, look: $0.isMain ? .main : .plain)) }
    private var content: UpdatePanel?
    private var gate = PressGate()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1
        layer?.cornerRadius = 12
        shadow = OverlayPalette.dropShadow(y: 16, blur: 44)
        body.isSelectable = false
        for view in [title, body, bar, detail, path, link] as [NSView] { addSubview(view) }
        for (id, view) in buttons {
            view.onClick = { [weak self] in self?.onPress?(id) }
            view.takesPress = { [weak self] in self?.gate.takes(at: $0) ?? false }
            addSubview(view)
        }
        link.onClick = { [weak self] in
            if let url = self?.content?.link?.url { self?.onLink?(url) }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        themeChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Nil closes the panel.
    func show(_ panel: UpdatePanel?) {
        gate.show(panel?.buttons ?? [], at: ProcessInfo.processInfo.systemUptime)
        isHidden = panel == nil
        // A message covers a download, which goes on reporting.
        guard panel != content else { return }
        // A download reports many times a second, mostly only a longer bar.
        if let progress = panel?.progress, onlyTheBarMoves(to: panel) {
            bar.progress = progress
            content = panel
            return
        }
        content = panel
        if let panel { fill(panel) }
        styleBody()
    }

    private func onlyTheBarMoves(to panel: UpdatePanel?) -> Bool {
        guard content?.progress != nil else { return false }
        var moved = content
        moved?.progress = panel?.progress
        return moved == panel
    }

    private func fill(_ panel: UpdatePanel) {
        title.stringValue = panel.title
        body.isHidden = panel.body == nil
        bar.isHidden = panel.progress == nil
        if let progress = panel.progress { bar.progress = progress }
        detail.isHidden = panel.detail == nil
        detail.stringValue = panel.detail ?? ""
        path.isHidden = panel.path == nil
        path.text = panel.path ?? ""
        for (id, view) in buttons { view.isHidden = !panel.buttons.contains(id) }
        link.isHidden = panel.link == nil
        link.text = panel.link?.title ?? ""
        setAccessibilityLabel(panel.title)
    }

    func fontsChanged() {
        styleBody()
    }

    func themeChanged() {
        layer?.backgroundColor = Theme.bg2.cgColor
        layer?.borderColor = Theme.line.cgColor
        styleBody()
    }

    private func styleBody() {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = Theme.chrome(Self.lineHeight)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        body.attributedStringValue = NSAttributedString(
            string: content?.body ?? "",
            attributes: [.font: Theme.mono(11), .foregroundColor: Theme.muted, .paragraphStyle: paragraph])
        needsLayout = true
        superview?.needsLayout = true
    }

    private var contentWidth: CGFloat { Theme.chrome(Self.width).rounded() - 2 * Self.inset.width }

    private var bodyHeight: CGFloat {
        let room = NSSize(width: contentWidth + 2 * ChromeLabel.cellInset, height: .greatestFiniteMagnitude)
        return body.cell?.cellSize(forBounds: NSRect(origin: .zero, size: room)).height.rounded(.up) ?? 0
    }

    /// The rows from the top, each with its height and the gap over it.
    private var rows: [(view: NSView, height: CGFloat, gap: CGFloat)] {
        let all: [(view: NSView, height: CGFloat)] = [
            (title, Theme.chrome(Self.lineHeight)), (body, bodyHeight), (bar, UpdateProgressBar.height),
            (detail, detail.lineHeight), (path, path.fittedHeight),
        ]
        return all.filter { !$0.view.isHidden }.map { ($0.view, $0.height, $0.view === title ? 0 : Self.gap) }
    }

    private var buttonsHeight: CGFloat { buttons.first?.view.fittedSize.height ?? 0 }

    var fittedSize: NSSize {
        let text = rows.reduce(0) { $0 + $1.gap + $1.height }
        let below = content?.buttons.isEmpty == false ? Self.buttonsGap + buttonsHeight : 0
        return NSSize(
            width: Theme.chrome(Self.width).rounded(), height: (2 * Self.inset.height + text + below).rounded(.up))
    }

    override func layout() {
        super.layout()
        let left = Self.inset.width
        var y = Self.inset.height
        for (view, height, gap) in rows {
            y += gap
            if let label = view as? ChromeLabel {
                label.place(at: CGPoint(x: left, y: y + (height - label.lineHeight) / 2), width: contentWidth)
            } else if view === body {
                view.frame = NSRect(
                    x: left - ChromeLabel.cellInset, y: y, width: contentWidth + 2 * ChromeLabel.cellInset,
                    height: height)
            } else {
                view.frame = NSRect(x: left, y: y, width: contentWidth, height: height)
            }
            y += height
        }
        y += Self.buttonsGap
        var x = left
        for (_, view) in buttons where !view.isHidden {
            view.frame = NSRect(origin: CGPoint(x: x, y: y), size: view.fittedSize)
            x = view.frame.maxX + Self.buttonGap
        }
        let size = link.fittedSize
        link.frame = NSRect(
            x: left + contentWidth - size.width, y: (y + (buttonsHeight - size.height) / 2).rounded(),
            width: size.width, height: size.height)
    }

    /// A press beside the buttons ends here and does not reach the board.
    override func mouseDown(with event: NSEvent) {}
}
