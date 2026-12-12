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
    /// Stands in for the settle of step 3 until it is built.
    private static let settleWait: Double = 300

    private let reqID: UInt64
    private let boardID: String
    private let view: WKWebView
    private let html: HTMLCardView?
    private let reply: (Message) -> Void
    private var settle: CaptureSettle<Data>
    private var capture: CaptureRounds.Capture?
    /// The capture ended, whichever way.
    var onEnd: (() -> Void)?

    init(
        reqID: UInt64, boardID: String, body: any DocCardBody, tile: CGSize, budgetMs: UInt64,
        reply: @escaping (Message) -> Void
    ) {
        self.reqID = reqID
        self.boardID = boardID
        self.reply = reply
        view = body.captureView
        html = body as? HTMLCardView
        let scale = CaptureSize.backingScale(
            window: view.window.map { Double($0.backingScaleFactor) },
            screen: NSScreen.main.map { Double($0.backingScaleFactor) })
        settle = CaptureSettle(
            kind: html == nil ? .markdown : .html, size: CaptureSize(tile: tile), scale: scale, budgetMs: budgetMs,
            start: CaptureClock.now)
        after(Double(budgetMs)) { $0.run($0.settle.budgetEnded()) }
    }

    func start() {
        run(settle.begin())
    }

    /// The card's view went or the daemon link dropped.
    func abandon() {
        run(settle.abandon())
    }

    private func run(_ actions: [CaptureSettle<Data>.Action]) {
        for action in actions { perform(action) }
        guard settle.isDone, let onEnd else { return }
        self.onEnd = nil
        onEnd()
    }

    private func perform(_ action: CaptureSettle<Data>.Action) {
        switch action {
        case .openCapture:
            capture = html?.openCapture(listener)
        case .settle:
            after(Self.settleWait) { $0.run($0.settle.settled(at: CaptureClock.now)) }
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
            pageEnded: { [self] in run(settle.pageEnded()) }
        )
    }

    private func snapshot(width: Double) {
        // The page lays out in floor(view) CSS px: a whole-point rect (whole
        // device pixels are not enough on 2×) leaves no strip of page background.
        let whole = CGRect(
            x: 0, y: 0, width: view.bounds.width.rounded(.down), height: view.bounds.height.rounded(.down))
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
            else { return run(settle.failed(error?.localizedDescription ?? "no image")) }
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
