import AppKit
import TarmacKit
import WebKit

/// One `capture` request of the daemon (spec 2612.0002): it runs
/// `CaptureSettle`'s actions on a doc card and answers the daemon. The card's
/// view is never shown, moved or laid out for it. Each callback holds the
/// capture until the budget's end, so it answers whatever becomes of the card.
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
    /// The pixel size of the last snapshot, which `encode` names.
    private var pixels = (width: 0, height: 0)

    init(
        reqID: UInt64, boardID: String, body: any DocCardBody, tile: CGSize, budgetMs: UInt64,
        reply: @escaping (Message) -> Void
    ) {
        self.reqID = reqID
        self.boardID = boardID
        self.reply = reply
        view = body.captureView
        html = body as? HTMLCardView
        let scale = view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        settle = CaptureSettle(
            kind: html == nil ? .markdown : .html, size: CaptureSize(tile: tile), scale: Double(scale),
            budgetMs: budgetMs, start: CaptureClock.now)
        after(Double(budgetMs) + 1) { $0.run($0.settle.expired(at: CaptureClock.now)) }
    }

    func start() {
        run(settle.begin())
    }

    private func run(_ actions: [CaptureSettle<Data>.Action]) {
        for action in actions { perform(action) }
    }

    private func perform(_ action: CaptureSettle<Data>.Action) {
        switch action {
        case .openCapture:
            capture = html?.openCapture(listener)
        case .settle:
            after(Self.settleWait) { $0.run($0.settle.settled(at: CaptureClock.now)) }
        case .startRounds:
            if let capture { html?.captureLoop.startWindow(capture) }
        case .post(.ask(let within)):
            if let capture { html?.captureLoop.ask(capture, within: within) }
        case .post(let message):
            html?.captureLoop.send(message)
        case .snapshot(let width, let at):
            after(at - CaptureClock.now) { $0.snapshot(width: width) }
        case .encode(let png, let animating):
            answer(png, animating: animating)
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
        guard !view.bounds.isEmpty else { return run(settle.failed("the card has no size")) }
        let configuration = WKSnapshotConfiguration()
        configuration.snapshotWidth = NSNumber(value: width)
        view.takeSnapshot(with: configuration) { [self] image, error in
            guard let image = image?.cgImage(forProposedRect: nil, context: nil, hints: nil),
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return run(settle.failed(error?.localizedDescription ?? "no image")) }
            pixels = (image.width, image.height)
            run(settle.snapshot(png, width: image.width, height: image.height, at: CaptureClock.now))
        }
    }

    private func answer(_ png: Data, animating: Bool) {
        let (width, height) = pixels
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
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, ms) / 1000) { [self] in
            MainActor.assumeIsolated { work(self) }
        }
    }
}
