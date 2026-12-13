import AppKit
import TarmacKit
import WebKit

/// A markdown doc card's body: the doc rendered by marked into a page laid out
/// at the card's on-screen size. The page keeps the doc's raw HTML and never
/// runs it. The text can be selected and copied the usual way, so the web view
/// takes keyboard focus when it is pressed.
@MainActor
final class DocWebView: NSView, DocCardBody, FontFollowing, ThemeFollowing, DocSidebarSideFollowing,
    WKNavigationDelegate
{
    /// Where a clicked http(s) link goes.
    var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }

    /// The pointer is on a link of the doc, as the page last reported it. A
    /// press is judged before the page sees it, so this is known ahead of one.
    private(set) var pointerIsOverLink = false

    /// A text control of the doc's raw HTML has the page's focus.
    private(set) var isEditingText = false

    var onScrollChanged: ((ScrollMetrics?) -> Void)?
    let scrollCover: CGFloat = 0
    var webProcessID: Int32? { webView.webProcessID }
    var captureView: WKWebView { webView }
    var loads: Int { reads.settle.page }
    /// The card's open captures, told of each change of its reads and renders.
    let captureWatch = CaptureWatch<MarkdownReads.Settle>()
    var onScrollCoverChanged: (() -> Void)?

    /// The card's sidebar choice, which the card holds (spec 2611.0022 D21).
    var stored: () -> DocSidebar.Stored = { DocSidebar.Stored() }
    var onStoredChanged: (DocSidebar.Stored) -> Void = { _ in }

    private let path: String
    private let webView: WKWebView
    private let host: ScreenSpaceHost
    private let images = ScriptRequestRelay()
    private let links = ScriptMessageRelay()
    private let hover = ScriptMessageRelay()
    private let editing = ScriptMessageRelay()
    private let scrolled = ScriptMessageRelay()
    private let sidebarActions = ScriptMessageRelay()

    private var pageLoaded = false
    /// What the page was last given: a font change that is not this card's
    /// sends it nothing. A new page has been given nothing.
    private var fontsGiven: [String: String]?
    /// The theme the page holds: the one it was loaded with, or was given
    /// since.
    private var themeGiven: PageTheme?
    private var loadingPage = false
    /// The web view carries `DocFrameRule`, so a web page the doc frames is
    /// kept off the img host.
    private var framesGuarded = false
    private var doc: (fields: [DocFrontMatter.Field], body: String)?
    /// A narrow card's open overlay, never stored.
    private var overlayOpen = false
    private var lastChangedMs: UInt64?
    /// Reads answer off the main thread and only the latest is taken; a
    /// render, or a word that a page is drawn, can come for a page that was replaced.
    private var reads = MarkdownReads() {
        didSet { if reads != oldValue { captureWatch.changed(reads.settle) } }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }

    // Read once: every doc card loads the same page and scripts.
    private static let scripts = [
        BundledResource.web("marked.umd.js").text, BundledResource.web("doc-layout.js").text,
        BundledResource.web("doc-render.js").text,
    ]
    private static let template = BundledResource.docTemplate.text

    init(path: String) {
        self.path = path
        webView = CardWebView.make(scripts: Self.scripts, served: .docImages)
        host = ScreenSpaceHost(content: webView)
        super.init(frame: .zero)
        wantsLayer = true
        themeChanged()
        coverPage()

        webView.navigationDelegate = self
        webView.configuration.userContentController.addScriptMessageHandler(
            images, contentWorld: CardWebView.world, name: "docImages"
        )
        images.onRequest = { [weak self] message in self?.imageSources(for: message.body) }
        webView.configuration.userContentController.add(links, contentWorld: CardWebView.world, name: "docLink")
        links.onMessage = { [weak self] message in self?.linkClicked(message) }
        webView.configuration.userContentController.add(hover, contentWorld: CardWebView.world, name: "docOverLink")
        hover.onMessage = { [weak self] message in self?.pointerIsOverLink = message.body as? Bool ?? false }
        webView.configuration.userContentController.add(editing, contentWorld: CardWebView.world, name: "docEditing")
        editing.onMessage = { [weak self] message in self?.isEditingText = message.body as? Bool ?? false }
        webView.configuration.userContentController.add(scrolled, contentWorld: CardWebView.world, name: "docScroll")
        scrolled.onMessage = { [weak self] message in self?.scrollReported(message) }
        webView.configuration.userContentController.add(
            sidebarActions, contentWorld: CardWebView.world, name: "docSidebar")
        sidebarActions.onMessage = { [weak self] message in self?.sidebarReported(message) }
        host.onResize = { [weak self] size in self?.layoutPage(viewport: size) }
        addSubview(host)
        DocFrameRules.shared.whenSettled { [weak self] rules in self?.start(guardedBy: rules) }
    }

    /// Loads the page, once the web view has the rule its frames load under.
    private func start(guardedBy rules: WKContentRuleList?) {
        if let rules {
            webView.configuration.userContentController.add(rules)
            framesGuarded = true
        }
        loadPage()
    }

    private func loadPage() {
        pageLoaded = false
        fontsGiven = nil
        pointerIsOverLink = false
        isEditingText = false
        loadingPage = true
        onScrollChanged?(nil)
        // The page holds its colours from its first paint.
        themeGiven = PageTheme(Theme.palette)
        reads.pageLoading()
        coverPage()
        webView.loadHTMLString(ThemeCSS.page(Self.template, Theme.palette), baseURL: nil)
    }

    /// Until its page is drawn the web view shows the system's canvas, which
    /// is not the theme's and can be white. So the web view is out of sight
    /// from the moment it is made, and again when a page is asked for, until
    /// the page has been drawn; what shows is this view's own backdrop (#213).
    private func coverPage() {
        webView.alphaValue = 0
    }

    /// Two frames, as the HTML card's host page waits: the first is drawn with
    /// the page in it. A script that fails still uncovers. A page that is
    /// hidden or culled draws no frame, and is uncovered two frames after it
    /// is in view again.
    private func uncoverWhenDrawn() {
        let page = reads.settle.page
        webView.callAsyncJavaScript(
            "await new Promise(drawn => requestAnimationFrame(() => requestAnimationFrame(drawn)))",
            arguments: [:], in: nil, in: CardWebView.world
        ) { [weak self] _ in
            guard let self, page == self.reads.settle.page else { return }
            self.webView.alphaValue = 1
        }
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        host.frame = bounds
    }

    // MARK: - DocCardBody

    func refresh(lastChangedMs: UInt64?) {
        self.lastChangedMs = lastChangedMs
        read(capture: false)
    }

    /// A capture's own read of the doc (spec 2612.0002); its number.
    func captureRead() -> Int {
        read(capture: true)
    }

    var captureSettle: MarkdownReads.Settle { reads.settle }

    @discardableResult
    private func read(capture: Bool) -> Int {
        let read = reads.read(capture: capture)
        let path = self.path
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let outcome = MarkdownReads.Outcome(FileBytes.read(path: path), path: path)
            let split = DocFrontMatter.split(outcome.text)
            DispatchQueue.main.async { [weak self] in
                guard let self, case .render = reads.ended(read, outcome) else { return }
                doc = split
                render()
            }
        }
        return read
    }

    func setBoardZoom(_ zoom: CGFloat) {
        host.setBoardZoom(zoom)
    }

    func placementChanged() {
        host.placementChanged()
    }

    // MARK: - Page

    /// The page lays it out by the state of the layout `didFinish` sent first.
    /// It answers once the render's images are in, naming the read.
    private func render() {
        guard pageLoaded, let doc else { return }
        let (read, page) = (reads.settle.shown, reads.settle.page)
        webView.callAsyncJavaScript(
            "return await tarmacDoc.render(markdown, fields, read)",
            arguments: ["markdown": doc.body, "fields": DocFrontMatter.page(doc.fields), "read": read], in: nil,
            in: CardWebView.world
        ) { [weak self] result in
            guard case .success(let done) = result, (done as? NSNumber)?.intValue == read else { return }
            self?.reads.rendered(read: read, page: page)
        }
    }

    private var cardWidth: Double { Double(CardBox.cardSize(ofBody: bounds.size).width) }

    private func sidebarState() -> DocSidebar.PageState {
        DocSidebar.pageState(
            cardWidth: cardWidth, stored: stored(), overlayOpen: overlayOpen, side: Theme.docSidebarSide
        )
    }

    /// A page not loaded yet takes the state in `didFinish`.
    private func sendSidebar() {
        guard pageLoaded else { return }
        webView.runInCardWorld("tarmacDoc.sidebar(state)", arguments: ["state": sidebarState().arguments])
    }

    /// The card keeps its width and its open state on the other side.
    func docSidebarSideChanged() {
        sendSidebar()
    }

    /// An action of the page's sidebar; one the page cannot have meant changes nothing.
    private func sidebarReported(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let action = DocSidebar.Action(report: message.body) else { return }
        let stored = stored()
        let changes = DocSidebar.storesChange(action, stored: stored, overlayOpen: overlayOpen, cardWidth: cardWidth)
        let applied = DocSidebar.apply(action, stored: stored, overlayOpen: overlayOpen, cardWidth: cardWidth)
        overlayOpen = applied.overlayOpen
        if changes { onStoredChanged(applied.stored) }
        sendSidebar()
    }

    /// Passed as arguments, never spliced into the script: a family name is
    /// the user's text.
    func fontsChanged() {
        let fonts = [
            "chrome": FontCSS.interface(Theme.fontFamilies[.interface]),
            "prose": FontCSS.document(Theme.fontFamilies[.document]),
            "size": FontCSS.proseSize(Theme.proseFontSize),
        ]
        guard pageLoaded, fonts != fontsGiven else { return }
        fontsGiven = fonts
        webView.runInCardWorld("tarmacDoc.fonts(chrome, prose, size)", arguments: fonts)
    }

    /// The page is given the declarations and is not loaded again, so it
    /// keeps its place. A hidden page does not restyle itself.
    func themeChanged() {
        layer?.backgroundColor = Theme.bg1.cgColor
        webView.underPageBackgroundColor = Theme.bg1
        guard pageLoaded, themeGiven?.take(Theme.palette) == true else { return }
        webView.runInCardWorld(
            "tarmacDoc.theme(properties)",
            arguments: ["properties": ThemeCSS.properties(Theme.palette).map { [$0.name, $0.value] }]
        )
    }

    func scroll(to offset: Double) {
        guard pageLoaded, offset.isFinite else { return }
        webView.runInCardWorld("tarmacDoc.scrollTo(\(offset))")
    }

    /// Tells the page the zoom and the card width it is laid out for, the
    /// viewport height it is about to have, and the sidebar's state.
    private func layoutPage(viewport: CGSize) {
        overlayOpen = DocSidebar.overlayOpen(overlayOpen, cardWidth: cardWidth)
        guard pageLoaded else { return }
        webView.runInCardWorld(
            "tarmacDoc.layout(zoom, cardWidth, height, state)",
            arguments: [
                "zoom": Double(host.settledZoom), "cardWidth": cardWidth, "height": Double(viewport.height),
                "state": sidebarState().arguments,
            ])
    }

    /// The `src` and `srcset` each image of a render is loaded from: a local
    /// file through the card scheme, anything else as written.
    private func imageSources(for body: Any) -> [String] {
        DocImage.address(body, docPath: path, mtimeMs: lastChangedMs)
    }

    /// A report the page cannot have meant is dropped: the card keeps what it had.
    private func scrollReported(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let metrics = ScrollMetrics(report: message.body) else { return }
        onScrollChanged?(metrics)
    }

    /// A link in the doc was clicked; the message is its `href` as written.
    /// Only an absolute http(s) one opens, and every other is inert.
    private func linkClicked(_ message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let href = message.body as? String else { return }
        ExternalLink.open(href: href, using: openExternal)
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        reads.pageLoaded()
        fontsChanged()
        themeChanged()
        layoutPage(viewport: webView.frame.size)
        render()
        uncoverWhenDrawn()
    }

    /// The system reclaimed the page's process; the page is gone with it.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        captureWatch.pageEnded()
        loadPage()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        let request = navigationAction.cardRequest(pageLoad: loadingPage)
        loadingPage = false
        decisionHandler(CardNavigation.doc(request, framesGuarded: framesGuarded) == .allow ? .allow : .cancel)
    }
}
