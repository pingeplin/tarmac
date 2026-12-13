/// What the card's shim says is still pending after a round, or when asked
/// after a snapshot (spec 2612.0002).
public struct CaptureReport: Equatable, Sendable {
    /// A frame callback waits to run.
    public let frame: Bool
    /// A timer is due before the end the round or the ask gave.
    public let timer: Bool
    /// `document.getAnimations()` lists a running animation.
    public let animation: Bool

    public init(frame: Bool = false, timer: Bool = false, animation: Bool = false) {
        self.frame = frame
        self.timer = timer
        self.animation = animation
    }
}

/// The hand-run rounds of one card (spec 2612.0002, step 4): a `tick` every
/// 16 ms from the first capture's open to the last close, shared by every
/// capture of the card. Each capture's step 4 starts after its settle and
/// ends when a report has no frame and no timer due in its 1 s window, or
/// at the end of that window. Times are ms on the app's clock.
public struct CaptureRounds: Equatable, Sendable {
    public static let interval: Double = 16
    public static let window: Double = 1000

    public typealias Capture = Int

    public enum Step4: Equatable, Sendable {
        case waiting
        case running(end: Double, animation: Bool)
        /// `limit`: it ended at the end of its window. `animation`: the last
        /// report named a running animation.
        case ended(limit: Bool, animation: Bool)
    }

    /// When the loop started, while a capture is open: the ticks are on its
    /// 16 ms grid.
    private var start: Double?
    private var next: Double = 0
    private var captures: [Capture: Step4] = [:]
    private var lastCapture = 0
    /// The captures whose ended step 4 was taken.
    private var taken: Set<Capture> = []
    /// The captures whose ask is not answered yet, by the ask's id.
    private var asks: [Int: Capture] = [:]
    private var lastAsk = 0
    /// The `tick` rounds are numbered like the asks, never again.
    private var lastRound = 0
    /// For each running step 4, the first round sent after it started: only
    /// a report of that round or a later one gives the time left in its
    /// window, so only such a report says what is due in it.
    private var firstRounds: [Capture: Int] = [:]

    public init() {}

    public var isRunning: Bool { !captures.isEmpty }

    /// A capture opened: it joins the loop, or starts it.
    public mutating func open(at now: Double) -> Capture {
        if start == nil {
            start = now
            next = now
        }
        lastCapture += 1
        captures[lastCapture] = .waiting
        return lastCapture
    }

    /// The captures whose step 4 ended since the last take, with how.
    public mutating func takeEnded() -> [Capture: Step4] {
        let ended = captures.filter { capture, step in
            guard case .ended = step else { return false }
            return !taken.contains(capture)
        }
        taken.formUnion(ended.keys)
        return ended
    }

    /// The ask a capture posts to the document. Its id is never used again,
    /// also not after the last close: a late answer is no later ask's. The
    /// ask of a capture that is not open is answered to none.
    public mutating func ask(_ capture: Capture, within: Double) -> CardHostMessage {
        lastAsk += 1
        if captures[capture] != nil { asks[lastAsk] = capture }
        return .ask(within: within, id: lastAsk)
    }

    /// The open capture whose ask a report with `ask` answers, once. An ask
    /// whose answer is dropped moves no other answer.
    public mutating func answered(_ ask: Int) -> Capture? {
        asks.removeValue(forKey: ask)
    }

    /// A capture closed: the last one stops the loop.
    public mutating func close(_ capture: Capture) {
        captures[capture] = nil
        firstRounds[capture] = nil
        taken.remove(capture)
        asks = asks.filter { $0.value != capture }
        if captures.isEmpty { start = nil }
    }

    public func step4(_ capture: Capture) -> Step4? { captures[capture] }

    /// The capture settled: its step 4 starts, with its own 1 s window. A
    /// capture that went back to the settle starts it again, inside its old
    /// window too, and its end is given again.
    public mutating func startWindow(_ capture: Capture, at now: Double) {
        guard captures[capture] != nil else { return }
        captures[capture] = .running(end: now + Self.window, animation: false)
        firstRounds[capture] = lastRound + 1
        taken.remove(capture)
    }

    /// The `tick` to send at `now`, if one is due. It gives the shim the time
    /// left in the latest window that runs: a capture that starts during the
    /// rounds moves the end. An earlier window then ends at its limit.
    public mutating func tick(at now: Double) -> CardHostMessage? {
        guard let start, now >= next else { return nil }
        for (capture, step) in captures {
            if case .running(let end, let animation) = step, now >= end {
                captures[capture] = .ended(limit: true, animation: animation)
            }
        }
        next = start + Self.interval * ((now - start) / Self.interval).rounded(.down) + Self.interval
        let ends = captures.values.compactMap { step -> Double? in
            if case .running(let end, _) = step { end } else { nil }
        }
        lastRound += 1
        return .tick(within: ends.max().map { $0 - now } ?? 0, round: lastRound)
    }

    /// The shim's report after the round `round`: a step 4 with no frame and
    /// no timer due in its window left ends. A report of a round sent before
    /// the step started, or of none, says nothing of its window.
    public mutating func reported(_ report: CaptureReport, round: Int?, at now: Double) {
        for (capture, step) in captures {
            guard case .running(let end, _) = step, let round, let first = firstRounds[capture], round >= first
            else { continue }
            if now >= end {
                captures[capture] = .ended(limit: true, animation: report.animation)
            } else if !report.frame && !report.timer {
                captures[capture] = .ended(limit: false, animation: report.animation)
            } else {
                captures[capture] = .running(end: end, animation: report.animation)
            }
        }
    }
}
