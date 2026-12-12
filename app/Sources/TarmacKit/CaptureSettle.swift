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
        /// Find the doc's mtime off the main thread (HTML), then `statted(_:at:)`.
        case stat
        /// Do what a `file_event` with this mtime does, and load the card's
        /// document even at the address it has (HTML).
        case bringUp(mtimeMs: UInt64)
        /// Ask the card's data feed for this capture's own read (HTML), then
        /// `dataAsked(_:at:)`.
        case readData
        /// Ask the card for this capture's own read of the doc (markdown),
        /// then `docAsked(_:at:)`.
        case readDoc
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
    private let path: String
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

    private enum Phase: Equatable, Sendable { case settling, rounds, snapshots, asking }
    private var phase = Phase.settling
    /// A snapshot was asked for and has not come back, and how many that
    /// come back are of a run that went back to the settle.
    private var snapshotOut = false
    private var staleSnapshots = 0

    /// Step 3, HTML: the doc's mtime the capture found (nil: not back yet),
    /// whether the card's load has been compared with it, the load before
    /// a bring-up, the load whose data the capture asked for and that ask.
    private var mtimeMs: UInt64?
    private var compared = false
    private var bringUpFrom: Int?
    private var dataLoad: Int?
    private var dataAsk: Int?
    private var card = HTMLCardSession.Settle()
    /// Step 3, markdown: the capture's own read, and the card's reads.
    private var docRead: Int?
    private var reads = MarkdownReads.Settle()
    /// The load (HTML) or the page and read (markdown) at the settle.
    private var settledAt: [Int] = []

    public init(kind: Kind, path: String, size: CaptureSize, scale: Double, budgetMs: UInt64, start: Double) {
        self.kind = kind
        self.path = path
        self.size = size
        deadline = start + Double(budgetMs)
        width = size.snapshotWidth(scale: scale)
        widths = [width]
    }

    private var html: Bool { kind == .html }

    public mutating func begin() -> [Action] {
        html ? [.openCapture, .stat] : [.readDoc]
    }

    /// The doc's mtime now (HTML); nil when the stat found no file.
    public mutating func statted(_ mtimeMs: UInt64?, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        guard let mtimeMs else { return refuse("\(path) is gone") }
        self.mtimeMs = mtimeMs
        return step3(at: now)
    }

    /// What the HTML card's session says of its load, data and reads.
    public mutating func cardChanged(_ card: HTMLCardSession.Settle, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        self.card = card
        return changed(at: now)
    }

    /// The card's data feed took this capture's ask for a read.
    public mutating func dataAsked(_ ask: Int, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        dataAsk = ask
        return step3(at: now)
    }

    /// The markdown card took this capture's read as `read`.
    public mutating func docAsked(_ read: Int, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        docRead = read
        return step3(at: now)
    }

    /// What the markdown card says of its reads and renders.
    public mutating func readsChanged(_ reads: MarkdownReads.Settle, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        self.reads = reads
        return changed(at: now)
    }

    public mutating func roundsEnded(_ end: CaptureRounds.Step4, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        guard phase == .rounds else { return [] }
        rounds = end
        phase = .snapshots
        return snapshotNext(at: now)
    }

    /// After the settle, a new load or read goes back to it (step 5): what
    /// was taken is of a document that is no longer the card's.
    private mutating func changed(at now: Double) -> [Action] {
        guard phase != .settling else { return step3(at: now) }
        guard settledAt != current else { return [] }
        phase = .settling
        if snapshotOut { staleSnapshots += 1 }
        snapshotOut = false
        (last, taken, rounds) = (nil, 0, .waiting)
        return step3(at: now)
    }

    /// The load (HTML) or the page and read (markdown) the card is at.
    private var current: [Int] {
        html ? [card.starting ? -1 : card.load] : [reads.pageUp ? reads.page : -1, reads.shown]
    }

    /// Step 3: what is still to ask for, or the settle.
    private mutating func step3(at now: Double) -> [Action] {
        guard phase == .settling else { return [] }
        if html {
            guard let mtimeMs, card.load > 0, !card.starting else { return [] }
            if !compared {
                compared = true
                if card.mtimeMs != mtimeMs {
                    bringUpFrom = card.load
                    return [.bringUp(mtimeMs: mtimeMs)]
                }
            }
            if let from = bringUpFrom {
                guard card.load > from else { return [] }
                bringUpFrom = nil
            }
            guard card.ready else { return [] }
            if card.dataFile != nil {
                guard dataLoad == card.load else {
                    (dataLoad, dataAsk) = (card.load, nil)
                    return [.readData]
                }
                guard let dataAsk, card.dataEnded >= dataAsk, card.dataIdle else { return [] }
                if let refusal = card.dataRefusal { return refuse(refusal) }
            }
            guard card.loaded else { return [] }
            settledAt = current
            // A document with no shim runs nothing and cannot answer.
            guard !card.bare else {
                phase = .snapshots
                return snapshotNext(at: now)
            }
            phase = .rounds
            return [.startRounds]
        }
        guard let docRead else { return [] }
        guard reads.ended >= docRead, reads.ended == reads.asked else { return [] }
        if reads.gone == reads.ended { return refuse("\(path) is gone") }
        guard reads.pageUp, reads.rendered else { return [] }
        settledAt = current
        phase = .snapshots
        return snapshotNext(at: now)
    }

    /// A snapshot of `rect`, the whole-point rect it named, came back. One not within
    /// 1 px of the target starts step 5 again at the width its scale gives,
    /// and is refused when that width was used before, since the same
    /// pictures would come back; otherwise the run ends at two equal in a
    /// row, or at the fifth.
    public mutating func snapshot(_ image: Image, width: Int, height: Int, rect: CGSize, at now: Double) -> [Action] {
        guard snapshotBack() else { return [] }
        if let out = outOfBudget(now) { return out }
        guard size.accepts(width: width, height: height, rect: rect, snapshotWidth: self.width) else {
            let next = size.snapshotWidth(scale: CaptureSize.scale(imageWidth: width, snapshotWidth: self.width))
            guard widths.insert(next).inserted else {
                let expected = CaptureSize.height(width: size.width, rect: rect, snapshotWidth: self.width) ?? 0
                return refuse(
                    "the picture could not be taken: the snapshot is \(width)x\(height) px, not \(size.width)x\(expected)"
                )
            }
            self.width = next
            (last, taken) = (nil, 0)
            return snapshotNext(at: now)
        }
        taken += 1
        stable = image == last?.image
        last = Shot(image: image, width: width, height: height)
        guard stable || taken == Self.maxSnapshots else { return snapshotNext(at: now + Self.snapshotGap) }
        guard html, !card.bare else { return [.encode(image, width: width, height: height, animating: !stable)] }
        phase = .asking
        return [.ask(within: Self.askWithin)]
    }

    /// Whether a snapshot that came back is of this run: one asked for
    /// before a return to the settle is not.
    private mutating func snapshotBack() -> Bool {
        guard staleSnapshots == 0 else {
            staleSnapshots -= 1
            return false
        }
        snapshotOut = false
        return phase == .snapshots
    }

    /// The shim's report after the last snapshot (HTML).
    public mutating func reported(_ report: CaptureReport, at now: Double) -> [Action] {
        if let out = outOfBudget(now) { return out }
        guard phase == .asking, let last else { return [] }
        return [.encode(last.image, width: last.width, height: last.height, animating: animating(report))]
    }

    /// The reply was sent.
    public mutating func encoded() -> [Action] { finish([]) }

    /// A snapshot failed, or its PNG could not be made.
    public mutating func snapshotFailed(_ reason: String) -> [Action] {
        guard snapshotBack() else { return [] }
        return refuse("the picture could not be taken: \(reason)")
    }

    public mutating func refuse(_ message: String) -> [Action] { finish([.refuse(message)]) }

    /// The card's view has no size, when a snapshot was to be taken.
    public mutating func hasNoSize() -> [Action] {
        guard snapshotBack() else { return [] }
        return refuse(Self.noSize)
    }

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
    public mutating func budgetEnded() -> [Action] { refuse(budgetMessage) }

    /// A read of step 3 that has not come back is named; else the card did
    /// not settle in time.
    private var budgetMessage: String {
        guard phase == .settling else { return Self.notLoaded }
        if html {
            if mtimeMs == nil { return Self.cannotRead(path) }
            if let file = card.dataFile, dataLoad == card.load, card.dataEnded < (dataAsk ?? .max) {
                return Self.cannotRead(file)
            }
        } else if reads.ended < (docRead.map { max($0, reads.asked) } ?? .max) {
            return Self.cannotRead(path)
        }
        return Self.notLoaded
    }

    static func cannotRead(_ file: String) -> String { "cannot read \(file) now; retry" }

    private func animating(_ report: CaptureReport) -> Bool {
        let roundsLeft: Bool
        switch rounds {
        case .ended(let limit, let animation): roundsLeft = limit || animation
        case .waiting, .running: roundsLeft = false
        }
        return roundsLeft || report.frame || report.timer || report.animation || !stable
    }

    private mutating func snapshotNext(at time: Double) -> [Action] {
        snapshotOut = true
        return (html ? [.post(.preSnapshot)] : []) + [.snapshot(width: width, at: time)]
    }

    private mutating func outOfBudget(_ now: Double) -> [Action]? {
        guard !done else { return [] }
        return now >= deadline ? refuse(budgetMessage) : nil
    }

    private mutating func finish(_ actions: [Action]) -> [Action] {
        guard !done else { return [] }
        done = true
        return (html ? [.closeCapture] : []) + actions
    }
}
