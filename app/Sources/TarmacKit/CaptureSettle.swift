import CoreGraphics

/// One capture of a card, from its open to its close (spec 2612.0002, steps
/// 2–6 of the design's *How the app takes it*): the settle, the hand-run
/// rounds, the snapshots until two in a row are equal, the `animating`
/// verdict, and the close on every way out, inside the budget. `Image` is a
/// snapshot as the app compares it. Times are ms on the app's clock.
public struct CaptureSettle<Image: Equatable & Sendable>: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case html, markdown }

    public enum Action: Equatable, Sendable {
        /// Open the card's capture state and join its rounds (HTML).
        case openCapture
        /// Wait for the settle, then `settled(at:)`.
        case settle
        /// Start this capture's step 4 in the rounds, then `roundsEnded(_:at:)`.
        case startRounds
        /// Tell the card's document.
        case post(CardHostMessage)
        /// Ask the card's document to report, with a timer due within
        /// `within` ms counted; then `reported(_:at:)` with its answer.
        case ask(within: Double)
        /// Take a snapshot at `width` points, no sooner than `at`.
        case snapshot(width: Double, at: Double)
        /// Encode the image, `width` x `height` px, and reply; then
        /// `encoded()`, `failed(_:)` or `refuse(_:)`.
        case encode(Image, width: Int, height: Int, animating: Bool)
        /// The capture ends: close the card's capture state and leave its rounds (HTML).
        case closeCapture
        case refuse(String)
    }

    public static var snapshotGap: Double { 20 }
    public static var maxSnapshots: Int { 5 }
    /// The ask after the last snapshot counts a timer due within 1 s.
    public static var askWithin: Double { 1000 }
    public static var notLoaded: String { "the card did not finish loading; retry" }
    public static var noSize: String { "the picture could not be taken: the card has no size" }

    private let kind: Kind
    private let size: CaptureSize
    private let deadline: Double
    private var width: Double
    /// Every `snapshotWidth` this capture has used.
    private var widths: Set<Double>
    private var rounds: CaptureRounds.Step4 = .waiting
    /// A snapshot taken at the target size, and its size in px.
    private struct Shot: Equatable, Sendable {
        let image: Image
        let width: Int
        let height: Int
    }

    private var last: Shot?
    private var taken = 0
    private var stable = false
    private var done = false

    public init(kind: Kind, size: CaptureSize, scale: Double, budgetMs: UInt64, start: Double) {
        self.kind = kind
        self.size = size
        deadline = start + Double(budgetMs)
        width = size.snapshotWidth(scale: scale)
        widths = [width]
    }

    private var html: Bool { kind == .html }

    public mutating func begin() -> [Action] {
        (html ? [.openCapture] : []) + [.settle]
    }

    public mutating func settled(at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        return html ? [.startRounds] : snapshotNext(at: now)
    }

    public mutating func roundsEnded(_ end: CaptureRounds.Step4, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        rounds = end
        return snapshotNext(at: now)
    }

    /// A snapshot of `rect`, the whole-point rect it named, came back. One not within
    /// 1 px of the target starts step 5 again at the width its scale gives,
    /// and is refused when that width was used before, since the same
    /// pictures would come back; otherwise the run ends at two equal in a
    /// row, or at the fifth.
    public mutating func snapshot(_ image: Image, width: Int, height: Int, rect: CGSize, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        guard size.accepts(width: width, height: height, rect: rect, snapshotWidth: self.width) else {
            let next = size.snapshotWidth(scale: CaptureSize.scale(imageWidth: width, snapshotWidth: self.width))
            guard widths.insert(next).inserted else {
                let expected = CaptureSize.height(width: size.width, rect: rect, snapshotWidth: self.width) ?? 0
                return failed("the snapshot is \(width)x\(height) px, not \(size.width)x\(expected)")
            }
            self.width = next
            (last, taken) = (nil, 0)
            return snapshotNext(at: now)
        }
        taken += 1
        stable = image == last?.image
        last = Shot(image: image, width: width, height: height)
        guard stable || taken == Self.maxSnapshots else { return snapshotNext(at: now + Self.snapshotGap) }
        return html
            ? [.ask(within: Self.askWithin)] : [.encode(image, width: width, height: height, animating: !stable)]
    }

    /// The shim's report after the last snapshot (HTML).
    public mutating func reported(_ report: CaptureReport, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        guard let last else { return [] }
        return [.encode(last.image, width: last.width, height: last.height, animating: animating(report))]
    }

    /// The reply was sent.
    public mutating func encoded() -> [Action] { finish([]) }

    /// A snapshot or the encode failed.
    public mutating func failed(_ reason: String) -> [Action] {
        refuse("the picture could not be taken: \(reason)")
    }

    public mutating func refuse(_ message: String) -> [Action] { finish([.refuse(message)]) }

    /// The card's view has no size.
    public mutating func hasNoSize() -> [Action] { refuse(Self.noSize) }

    /// The card's view went or the daemon link dropped (`OpenCaptures`):
    /// the capture ends with no reply. A reply would answer a card that is
    /// gone, or carry a `req_id` of a daemon that is gone.
    public mutating func abandon() -> [Action] { finish([]) }

    /// The capture has ended, whichever way.
    public var isDone: Bool { done }

    /// The web content process ended.
    public mutating func pageEnded() -> [Action] { refuse(Self.notLoaded) }

    /// The budget's timer fired: the capture ends, whatever the clock it
    /// compares says.
    public mutating func budgetEnded() -> [Action] { refuse(Self.notLoaded) }

    private func animating(_ report: CaptureReport) -> Bool {
        let roundsLeft: Bool
        switch rounds {
        case .ended(let limit, let animation): roundsLeft = limit || animation
        case .waiting, .running: roundsLeft = false
        }
        return roundsLeft || report.frame || report.timer || report.animation || !stable
    }

    private func snapshotNext(at time: Double) -> [Action] {
        (html ? [.post(.preSnapshot)] : []) + [.snapshot(width: width, at: time)]
    }

    private mutating func outOfBudget(_ now: Double) -> [Action]? {
        guard !done else { return [] }
        return now >= deadline ? refuse(Self.notLoaded) : nil
    }

    private mutating func finish(_ actions: [Action]) -> [Action] {
        guard !done else { return [] }
        done = true
        return (html ? [.closeCapture] : []) + actions
    }
}
