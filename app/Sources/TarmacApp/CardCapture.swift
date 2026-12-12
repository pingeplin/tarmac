import AppKit
import TarmacKit
import WebKit

/// One `capture` request of the daemon (spec 2612.0002): it runs
/// `CaptureSettle`'s actions on a doc card and answers the daemon. The card's
/// view is never shown, moved or laid out for it. The app's `OpenCaptures`
/// holds it while it is open; its timers hold it weakly, so one that ended
/// lets go of its card's web view.
@MainActor
final class CardCapture {
    /// Off the main thread: a file can be on a slow volume.
    private static let stats = DispatchQueue(
        label: "tarmac.capture-stat", qos: .userInitiated, attributes: .concurrent)

    private let reqID: UInt64
    private let boardID: String
    private let view: WKWebView
    private let path: String
    private let html: HTMLCardView?
    private let markdown: DocWebView?
    private var watch: Int?
    private let bringUp: (UInt64) -> Void
    private let reply: (Message) -> Void
    private var settle: CaptureSettle<Data>
    private var capture: CaptureRounds.Capture?
    /// The capture ended, whichever way.
    var onEnd: (() -> Void)?

    /// `bringUp` takes the card on its board up to the doc's mtime.
    init(
        reqID: UInt64, boardID: String, path: String, body: any DocCardBody, tile: CGSize, budgetMs: UInt64,
        bringUp: @escaping (UInt64) -> Void, reply: @escaping (Message) -> Void
    ) {
        self.reqID = reqID
        self.boardID = boardID
        self.path = path
        self.bringUp = bringUp
        self.reply = reply
        view = body.captureView
        html = body as? HTMLCardView
        markdown = body as? DocWebView
        let scale = CaptureSize.backingScale(
            window: view.window.map { Double($0.backingScaleFactor) },
            screen: NSScreen.main.map { Double($0.backingScaleFactor) })
        settle = CaptureSettle(
            kind: html == nil ? .markdown : .html, path: path, size: CaptureSize(tile: tile), scale: scale,
            budgetMs: budgetMs,
            start: CaptureClock.now)
        after(Double(budgetMs)) { $0.run($0.settle.budgetEnded()) }
    }

    func start() {
        watch = markdown?.captureWatch.add(
            CaptureWatch.Watcher(
                changed: { [weak self] reads in self?.readsChanged(reads) },
                pageEnded: { [weak self] in self?.pageEnded() }))
        if let markdown { readsChanged(markdown.captureSettle) }
        run(settle.begin())
    }

    private func readsChanged(_ reads: MarkdownReads.Settle) {
        run(settle.readsChanged(reads, at: CaptureClock.now))
    }

    private func pageEnded() {
        run(settle.pageEnded())
    }

    /// The card's view went or the daemon link dropped.
    func abandon() {
        run(settle.abandon())
    }

    private func run(_ actions: [CaptureSettle<Data>.Action]) {
        for action in actions { perform(action) }
        guard settle.isDone, let onEnd else { return }
        self.onEnd = nil
        if let watch { markdown?.captureWatch.remove(watch) }
        onEnd()
    }

    private func perform(_ action: CaptureSettle<Data>.Action) {
        switch action {
        case .openCapture:
            capture = html?.openCapture(listener)
            // It can end inside `openCapture`, whose `.closeCapture` found no capture.
            if settle.isDone, let capture { html?.closeCapture(capture) }
        case .stat:
            stat()
        case .bringUp(let mtimeMs):
            bringUp(mtimeMs)
        case .readData:
            guard let ask = html?.askCaptureRead() else { return }
            run(settle.dataAsked(ask, at: CaptureClock.now))
        case .readDoc:
            guard let read = markdown?.captureRead() else { return }
            run(settle.docAsked(read, at: CaptureClock.now))
        case .startRounds:
            if let capture { html?.captureLoop.startWindow(capture) }
        case .ask(let within):
            if let capture { html?.captureLoop.ask(capture, within: within) }
        case .post(let message):
            html?.captureLoop.send(message)
        case .snapshot(let width, let at):
            after(at - CaptureClock.now) { $0.snapshot(width: width) }
        case .encode(let png, let width, let height, let animating):
            answer(png, width: width, height: height, animating: animating)
        case .closeCapture:
            if let capture { html?.closeCapture(capture) }
        case .refuse(let message):
            reply(.captureErr(reqID: reqID, msg: message))
        }
    }

    private var listener: CaptureLoop.Listener {
        CaptureLoop.Listener(
            roundsEnded: { [self] step in run(settle.roundsEnded(step, at: CaptureClock.now)) },
            answered: { [self] report in run(settle.reported(report, at: CaptureClock.now)) },
            pageEnded: { [self] in pageEnded() },
            cardChanged: { [self] card in run(settle.cardChanged(card, at: CaptureClock.now)) }
        )
    }

    private func stat() {
        let path = self.path
        Self.stats.async { [weak self] in
            let mtimeMs = FileMtimeMs.ofFile(atPath: path)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.run(self.settle.statted(mtimeMs, at: CaptureClock.now))
                }
            }
        }
    }

    private func snapshot(width: Double) {
        let whole = CGRect(origin: .zero, size: CaptureSize.snapshotRect(bounds: view.bounds.size))
        guard !whole.isEmpty else { return run(settle.hasNoSize()) }
        let configuration = WKSnapshotConfiguration()
        configuration.rect = whole
        configuration.snapshotWidth = NSNumber(value: width)
        view.takeSnapshot(with: configuration) { [weak self] image, error in
            guard let self else { return }
            // With a nil rect AppKit sometimes renders the snapshot again at
            // 2× when its point height is fractional; the image's own rect
            // gives the snapshot's own bitmap (measured on 1634 view and width pairs).
            var rect = CGRect(origin: .zero, size: image?.size ?? .zero)
            guard let image = image?.cgImage(forProposedRect: &rect, context: nil, hints: nil),
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return run(settle.snapshotFailed(error?.localizedDescription ?? "no image")) }
            run(settle.snapshot(png, width: image.width, height: image.height, rect: whole.size, at: CaptureClock.now))
        }
    }

    private func answer(_ png: Data, width: Int, height: Int, animating: Bool) {
        switch CaptureSize.reply(
            reqID: reqID, boardID: boardID, png: png, width: width, height: height, animating: animating)
        {
        case .send:
            reply(
                .captureOK(
                    reqID: reqID, boardID: boardID, png: png, width: width, height: height,
                    scale: CaptureSize.pixelsPerPoint, animating: animating))
            run(settle.encoded())
        case .refuse(let message):
            run(settle.refuse(message))
        }
    }

    private func after(_ ms: Double, _ work: @escaping @MainActor (CardCapture) -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, ms) / 1000) { [weak self] in
            MainActor.assumeIsolated {
                if let self { work(self) }
            }
        }
    }
}
