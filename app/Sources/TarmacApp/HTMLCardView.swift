import AppKit
import TarmacKit
import WebKit

/// An HTML card's body: the file running as real JavaScript in a sandboxed
/// frame, exactly as the Tauri app hosts it. The web view holds a small host
/// page whose one element is `<iframe sandbox="allow-scripts">` pointed at
/// `tarmac-card://doc/<path>`; the scheme handler adds the shim and sets
/// the card's content policy. The shim talks to its parent, the host page,
/// which carries messages and says when the document is on screen; what
/// they mean is `HTMLCardSession`'s.
///
/// The document is shielded until it is borrowed: a press selects the card,
/// a wheel is handed on to the web view, and nothing else reaches it.
@MainActor
final class HTMLCardView: NSView, DocCardBody, ThemeFollowing, FontFollowing, WKNavigationDelegate {
    /// A double-click on the shield.
    var onBorrow: (() -> Void)?
    /// The borrowed document saw Escape.
    var onEscapeHome: (() -> Void)?
    /// The console gained an entry; the count is the header badge's.
    var onConsoleChanged: ((Int) -> Void)?
    var onScrollChanged: ((ScrollMetrics?) -> Void)?
    var onScrollCoverChanged: (() -> Void)?
    /// The document's current load names this data file, or none: the
    /// daemon is to be told (spec 2611.0002).
    var onDataFile: ((String?) -> Void)?
    /// The pending events went over `HTMLCardSession.pendingLimit`; the
    /// count is the one that did.
    var onPendingOverLimit: ((Int) -> Void)?

    /// The open console lies over the bottom of the document.
    var scrollCover: CGFloat { console.isHidden ? 0 : console.frame.height }
    private var reportedScrollCover: CGFloat = 0

    private let path: String
    private let webView: HTMLCardWebView
    private let host: ScreenSpaceHost
    private let messages = ScriptMessageRelay()
    let shield = CardShieldView()
    private let console = CardConsoleView()

    private var session: HTMLCardSession
    /// The hand-run rounds of this card's captures (spec 2612.0002).
    private(set) lazy var captureLoop = CaptureLoop { [weak self] message in self?.post(message) }
    private var consoleUpdate = CoalescedUpdate()
    private var pageLoaded = false
    /// The theme whose backdrop the host page holds: the one it was loaded
    /// with, or was given since.
    private var backdropGiven: PageTheme?
    private var loadingPage = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    private static let dataReads = DispatchQueue(
        label: "tarmac.card-data", qos: .userInitiated, attributes: .concurrent)
    /// The session has one stat of a card out at a time.
    private static let stats = DispatchQueue(
        label: "tarmac.card-stat", qos: .userInitiated, attributes: .concurrent)

    // Read once: every HTML card loads the same host page and script.
    private static let scripts = [BundledResource.web("card-host.js").text]
    private static let host = BundledResource.web("card-host.html").text

    init(path: String) {
        self.path = path
        session = HTMLCardSession(html: path)
        webView = CardWebView.make(scripts: Self.scripts, served: .cards, kind: HTMLCardWebView.self)
        host = ScreenSpaceHost(content: webView)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true

        webView.navigationDelegate = self
        webView.configuration.userContentController.add(messages, contentWorld: CardWebView.world, name: "card")
        messages.onMessage = { [weak self] message in self?.received(message) }
        host.onResize = { [weak self] _ in self?.layoutDocument() }
        shield.onBorrow = { [weak self] in self?.onBorrow?() }
        shield.onScroll = { [weak self] event in self?.webView.scrollWheel(with: event) }
        webView.wheelScale = { [weak self] in self?.wheelScale ?? 1 }
        console.isHidden = true

        addSubview(host)
        addSubview(shield)
        addSubview(console)
        themeChanged()
        fontsChanged()
        loadPage()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func loadPage() {
        pageLoaded = false
        loadingPage = true
        backdropGiven = PageTheme(Theme.palette)
        coverDocument()
        webView.loadHTMLString(ThemeCSS.page(Self.host, Theme.palette), baseURL: nil)
    }

    /// The host page is given its backdrop and is not loaded again. The
    /// card's own document is sent nothing: one that follows the appearance
    /// restyles itself.
    func themeChanged() {
        layer?.backgroundColor = Theme.bg1.cgColor
        webView.underPageBackgroundColor = Theme.bg1
        showConsole()
        guard pageLoaded, backdropGiven?.take(Theme.palette) == true else { return }
        let backdrop = ThemeCSS.backdrop(Theme.palette)
        webView.runInCardWorld(
            "document.documentElement.style.setProperty(name, value)",
            arguments: ["name": backdrop.name, "value": backdrop.value]
        )
    }

    /// The document is sent the properties and is not loaded or laid out
    /// again; the session sends nothing when the values are the same.
    func fontsChanged() {
        guard let message = session.fontsChanged(Theme.cardFonts) else { return }
        post(message)
    }

    override func layout() {
        super.layout()
        host.frame = bounds
        shield.frame = bounds
        layoutConsole()
        reportScrollCover()
    }

    private func reportScrollCover() {
        guard scrollCover != reportedScrollCover else { return }
        reportedScrollCover = scrollCover
        onScrollCoverChanged?()
    }

    // MARK: - DocCardBody

    /// The document's address changes, and the document reloads, only when
    /// the file's change time does.
    func refresh(lastChangedMs: UInt64?) {
        take(session.show(CardURL.src(path: path, mtimeMs: lastChangedMs)))
    }

    func setBoardZoom(_ zoom: CGFloat) {
        host.setBoardZoom(zoom)
    }

    func placementChanged() {
        host.placementChanged()
    }

    // MARK: - Borrow

    /// Lifts or lowers the shield, which is the card's record of being
    /// borrowed. Borrowing alone does not move the keyboard.
    func setBorrowed(_ on: Bool) {
        shield.isHidden = on
    }

    /// Gives the document the keyboard.
    func focusDocument() {
        window?.makeFirstResponder(webView)
        webView.runInCardWorld("tarmacCard.focus()")
    }

    /// Whether `responder`, the view with keyboard focus, is the document —
    /// not the console, whose text can be selected and so takes the focus too.
    func documentHoldsKeys(_ responder: NSView) -> Bool {
        responder.isDescendant(of: webView)
    }

    // MARK: - Cull

    func setCulled(_ culled: Bool) {
        take(session.setCulled(culled))
    }

    // MARK: - Capture

    var captureView: WKWebView { webView }

    var loads: Int { session.loadCount }

    func openCapture(_ listener: CaptureLoop.Listener) -> CaptureRounds.Capture {
        let capture = captureLoop.open(listener)
        take(session.openCapture())
        return capture
    }

    func closeCapture(_ capture: CaptureRounds.Capture) {
        captureLoop.close(capture)
        take(session.closeCapture())
    }

    var captureSettle: HTMLCardSession.Settle { session.settle }

    /// A capture brings the card up to its file: the document loads again
    /// even at the address it has.
    func bringUp(mtimeMs: UInt64) {
        take(session.show(CardURL.src(path: path, mtimeMs: mtimeMs), force: true))
    }

    /// A capture's own read of the data file; the number of its ask.
    func askCaptureRead() -> Int {
        let (ask, effects) = session.askCaptureRead()
        take(effects)
        return ask
    }

    // MARK: - Data file

    /// The daemon saw the data file change.
    func dataChanged() {
        take(session.dataChanged())
    }

    /// Reads off the main thread: a file can be large, or on a slow volume.
    private func run(_ read: HTMLCardSession.DataRead) {
        Self.dataReads.async { [weak self] in
            let outcome = CardDataRead.read(
                file: read.file, html: read.html, resolve: FileBytes.resolved, read: FileBytes.read
            )
            DispatchQueue.main.async { [weak self] in
                self?.readEnded(read, outcome)
            }
        }
    }

    private func readEnded(_ read: HTMLCardSession.DataRead, _ outcome: CardDataRead.Outcome) {
        take(session.readEnded(read, outcome))
    }

    /// The text is an argument, never part of the script.
    private func deliver(_ text: String) {
        guard pageLoaded else { return }
        webView.runInCardWorld("tarmacCard.data(text)", arguments: ["text": text])
    }

    // MARK: - Events

    /// A pushed value for this card's doc (spec 2611.0003).
    func event(_ text: String) {
        take(session.event(text))
    }

    func takePendingPeak() -> HTMLCardSession.PendingPeak {
        session.takePendingPeak()
    }

    var webProcessID: Int32? { webView.webProcessID }

    /// The texts are an argument, never part of the script. With no host page
    /// they are dropped, as a delivery is.
    private func flushEvents() {
        let texts = session.takeEvents()
        guard pageLoaded, !texts.isEmpty else { return }
        webView.runInCardWorld("tarmacCard.events(texts)", arguments: ["texts": texts])
    }

    // MARK: - Console

    func toggleConsole() {
        console.isHidden.toggle()
        showConsole()
        reportScrollCover()
    }

    /// The console gained an entry. A card can log faster than its console
    /// can be drawn, so the badge and the panel catch up at most once per
    /// `CardConsole.refreshInterval`, and the panel only while it is open.
    private func consoleChanged() {
        guard consoleUpdate.changed() else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + CardConsole.refreshInterval) { [weak self] in
            guard let self else { return }
            self.consoleUpdate.ran()
            self.onConsoleChanged?(self.session.console.entries.count)
            self.showConsole()
        }
    }

    /// Whether `responder`, the view with keyboard focus, is the console's
    /// text: a press there gives it the keyboard so that it can be selected
    /// and copied, and it takes no typing.
    func consoleHoldsKeys(_ responder: NSView) -> Bool {
        responder.isDescendant(of: console)
    }

    private func showConsole() {
        guard !console.isHidden else { return }
        console.show(session.console.entries)
        needsLayout = true
    }

    private func layoutConsole() {
        guard !console.isHidden else { return }
        let height = console.height(
            forWidth: bounds.width, atMost: (bounds.height * CardConsoleView.maxFraction).rounded(.down)
        )
        console.frame = NSRect(x: 0, y: bounds.height - height, width: bounds.width, height: height)
    }

    // MARK: - Document

    /// Before its document is on screen the web view has white to show: the
    /// host page for a frame or two before it is first drawn, then the frame
    /// with no document in it. The document may be dark, so the web view is
    /// out of sight from the moment a page or a document is asked for until
    /// the host page says the document is on screen, and what shows is this
    /// view's own backdrop (spec 2610.0007).
    private func coverDocument() {
        webView.alphaValue = 0
    }

    /// Off the main thread: a file can be on a slow volume.
    private func stat() {
        let path = self.path
        Self.stats.async { [weak self] in
            let mtimeMs = FileMtimeMs.ofFile(atPath: path)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                take(session.statted(mtimeMs))
            }
        }
    }

    private func loadDocument(_ source: String, _ load: Int) {
        coverDocument()
        webView.resetWheel()
        onScrollChanged?(nil)
        layoutDocument()
        webView.runInCardWorld("tarmacCard.load(source, load)", arguments: ["source": source, "load": load])
    }

    /// Sizes the frame the document is laid out in. Magnified, it is laid out
    /// once at `CardZoom.magnifyK` and scaled down to the zoom; otherwise it
    /// is laid out at the card's on-screen size.
    private func layoutDocument() {
        guard pageLoaded else { return }
        let box = CardBox.documentBox(of: CardBox.cardSize(ofBody: bounds.size))
        let magnified = session.mode == .magnify
        let size = CardZoom.iframePx(frame: box, zoom: magnified ? CardZoom.magnifyK : host.settledZoom)
        let scale = magnified ? host.settledZoom / CardZoom.magnifyK : 1
        webView.runInCardWorld("tarmacCard.layout(\(size.width), \(size.height), \(scale))")
    }

    private func post(_ message: CardHostMessage) {
        guard pageLoaded else { return }
        webView.runInCardWorld("tarmacCard.post(\(message.json))")
    }

    func scroll(to offset: Double) {
        post(.scrollTo(offset))
    }

    private func received(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let parsed = CardConsole.parse(message.body) else { return }
        take(session.handle(parsed, borrowed: shield.isHidden))
    }

    /// Every change of the session is told to the card's open captures.
    private func take(_ effects: [HTMLCardSession.Effect]) {
        effects.forEach(apply)
        if session.captures > 0 { captureLoop.cardChanged(session.settle) }
    }

    private func apply(_ effect: HTMLCardSession.Effect) {
        switch effect {
        case .post(let reply): post(reply)
        case .escapeHome: onEscapeHome?()
        case .consoleChanged: consoleChanged()
        case .modeChanged: layoutDocument()
        case .scrollChanged(let metrics): onScrollChanged?(metrics)
        case .documentShown: webView.alphaValue = 1
        case .dataFile(let file): onDataFile?(file)
        case .read(let read): run(read)
        case .deliver(let text): deliver(text)
        // The events of one main-loop turn go to the document in one call:
        // the flush is queued behind the frames already on the main queue.
        case .flushEvents: DispatchQueue.main.async { [weak self] in self?.flushEvents() }
        case .pendingOverLimit(let count): onPendingOverLimit?(count)
        case .reported(let report, let ask): captureLoop.reported(report, ask: ask)
        case .stat: stat()
        case .load(let source, let load): loadDocument(source, load)
        }
    }

    /// The zoom is the live one: while it settles, the card's stretch carries
    /// the difference, so a document unit is `zoom / magnifyK` of a point
    /// throughout.
    private var wheelScale: CGFloat {
        CardZoom.wheelScale(zoom: host.zoom, magnify: session.mode == .magnify)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        themeChanged()
        take(session.pageLoaded())
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        captureLoop.pageEnded()
        session.pageGone()
        onScrollChanged?(nil)
        loadPage()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let request = navigationAction.cardRequest(pageLoad: loadingPage)
        loadingPage = false
        decisionHandler(CardNavigation.htmlCard(request) == .allow ? .allow : .cancel)
    }
}
