import AppKit

/// A button or a link over the board, in the Interface font. It never takes the
/// keyboard: typing stays where it is.
@MainActor
final class ChromeButton: NSView, FontFollowing, ThemeFollowing {
    enum Look {
        case main, plain
        /// Text over a dashed line.
        case link
        /// Text alone.
        case bare
    }

    private static let height: CGFloat = 24
    private static let padX: CGFloat = 12
    private static let linkGap: CGFloat = 1
    private static let barePad = NSSize(width: 5, height: 1)

    var onClick: (() -> Void)?
    /// Whether a press at this time, on the clock of `systemUptime`, counts.
    var takesPress: (TimeInterval) -> Bool = { _ in true }
    private var pressed = false
    private let look: Look
    private let label: ChromeLabel
    private let underline = CAShapeLayer()

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    init(_ text: String = "", look: Look) {
        self.look = look
        label =
            look == .main
            ? ChromeLabel(text, size: 10.5, weight: .semibold, color: Theme.text)
            : ChromeLabel(text, size: 10.5, color: Theme.muted)
        super.init(frame: .zero)
        wantsLayer = true
        if isBoxed {
            layer?.borderWidth = 1
            layer?.cornerRadius = 6
        }
        underline.lineWidth = 1
        underline.lineDashPattern = [3, 2]
        if look == .link { layer?.addSublayer(underline) }
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(look == .link ? .link : .button)
        setAccessibilityLabel(text)
        setAccessibilityEnabled(true)
        label.setAccessibilityElement(false)
        themeChanged()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var isBoxed: Bool { look == .main || look == .plain }

    var text: String {
        get { label.stringValue }
        set {
            label.stringValue = newValue
            setAccessibilityLabel(newValue)
            needsLayout = true
        }
    }

    var fittedSize: NSSize {
        let text = label.textSize
        return switch look {
        case .main, .plain: NSSize(width: (text.width + 2 * Self.padX).rounded(.up), height: Theme.chrome(Self.height))
        case .link: NSSize(width: text.width.rounded(.up), height: text.height + Self.linkGap + 1)
        case .bare:
            NSSize(
                width: (text.width + 2 * Self.barePad.width).rounded(.up), height: text.height + 2 * Self.barePad.height
            )
        }
    }

    func fontsChanged() {
        needsLayout = true
    }

    func themeChanged() {
        layer?.backgroundColor = look == .main ? Theme.bg3.cgColor : nil
        layer?.borderColor = (look == .main ? Theme.liftBorder : Theme.line).cgColor
        underline.strokeColor = Theme.faint.cgColor
    }

    override func layout() {
        super.layout()
        switch look {
        case .main, .plain: label.place(at: CGPoint(x: Self.padX, y: (bounds.height - label.textSize.height) / 2))
        case .link: label.place(at: .zero)
        case .bare: label.place(at: CGPoint(x: Self.barePad.width, y: Self.barePad.height))
        }
        let line = CGMutablePath()
        line.move(to: CGPoint(x: 0, y: bounds.height - 0.5))
        line.addLine(to: CGPoint(x: bounds.width, y: bounds.height - 0.5))
        underline.path = line
    }

    /// A layer that is added by hand keeps a scale of 1.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        underline.contentsScale = window?.backingScaleFactor ?? 1
    }

    /// The label is not a target of its own.
    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && bounds.contains(convert(point, from: superview)) ? self : nil
    }

    /// The second click of a double click is not a press of its own: the first may
    /// have put another button here.
    override func mouseDown(with event: NSEvent) {
        pressed = event.clickCount == 1 && takesPress(event.timestamp)
    }

    override func mouseUp(with event: NSEvent) {
        if pressed, bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard takesPress(ProcessInfo.processInfo.systemUptime) else { return false }
        onClick?()
        return true
    }
}

extension ChromeButton: HoverCursorProviding {
    func hoverCursor(at windowPoint: NSPoint) -> NSCursor { .pointingHand }
}
