import AppKit
import TarmacKit

/// The app's clock for a capture, in ms (spec 2612.0002).
enum CaptureClock {
    static var now: Double { CACurrentMediaTime() * 1000 }
}

/// The hand-run rounds of one HTML card (spec 2612.0002, step 4): the 16 ms
/// timer from the first capture's open to the last close, and which capture
/// hears what the document reports and what the card's session says. What each tick and report means is
/// `CaptureRounds`'.
@MainActor
final class CaptureLoop {
    struct Listener {
        /// This capture's step 4 ended.
        let roundsEnded: (CaptureRounds.Step4) -> Void
        /// The document answered this capture's ask.
        let answered: (CaptureReport) -> Void
        /// The web content process ended.
        let pageEnded: () -> Void
        /// What the card's session says of its load, data and reads changed.
        let cardChanged: (HTMLCardSession.Settle) -> Void
    }

    private var rounds = CaptureRounds()
    private var listeners: [CaptureRounds.Capture: Listener] = [:]
    private var timer: Timer?
    private let post: (CardHostMessage) -> Void

    init(post: @escaping (CardHostMessage) -> Void) {
        self.post = post
    }

    func open(_ listener: Listener) -> CaptureRounds.Capture {
        let capture = rounds.open(at: CaptureClock.now)
        listeners[capture] = listener
        if timer == nil { startTimer() }
        return capture
    }

    func close(_ capture: CaptureRounds.Capture) {
        rounds.close(capture)
        listeners[capture] = nil
        guard !rounds.isRunning else { return }
        timer?.invalidate()
        timer = nil
    }

    func startWindow(_ capture: CaptureRounds.Capture) {
        rounds.startWindow(capture, at: CaptureClock.now)
    }

    func send(_ message: CardHostMessage) {
        post(message)
    }

    func ask(_ capture: CaptureRounds.Capture, within: Double) {
        post(rounds.ask(capture, within: within))
    }

    func reported(_ report: CaptureReport, ask: Int?, round: Int?) {
        guard let ask else {
            rounds.reported(report, round: round, at: CaptureClock.now)
            tellEnded()
            return
        }
        guard let capture = rounds.answered(ask) else { return }
        listeners[capture]?.answered(report)
    }

    func pageEnded() {
        for listener in listeners.values { listener.pageEnded() }
    }

    func cardChanged(_ settle: HTMLCardSession.Settle) {
        for listener in listeners.values { listener.cardChanged(settle) }
    }

    private func startTimer() {
        let timer = Timer(timeInterval: CaptureRounds.interval / 1000, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        // Common modes: the rounds go on while a menu or a drag tracks the mouse.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fire() {
        if let tick = rounds.tick(at: CaptureClock.now) { post(tick) }
        tellEnded()
    }

    /// A step 4 ends at a report or, at its limit, at a tick.
    private func tellEnded() {
        for (capture, step) in rounds.takeEnded() { listeners[capture]?.roundsEnded(step) }
    }

    /// The run loop holds the timer.
    isolated deinit {
        timer?.invalidate()
    }
}
