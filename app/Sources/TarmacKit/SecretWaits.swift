import CoreGraphics

/// What each terminal's `term_secret` shows (spec 2612.0004, D5, D22). The
/// password manager's prompt does not name the terminal, so a mark on its card
/// and a toast for a card the user cannot see are how the user knows which one
/// asks.
public struct SecretWaits {
    public static let icon = "⋯"

    public struct Notice: Equatable, Sendable {
        /// The card header's text; nil hides the mark.
        public var mark: String?
        /// The title of a toast with no body line; nil raises none.
        public var toast: String?

        public init(mark: String?, toast: String?) {
            self.mark = mark
            self.toast = toast
        }

        /// The mark for a card: a dead one shows none, since a terminal's
        /// clear can come after its exit.
        public func mark(onDeadCard dead: Bool) -> String? { dead ? nil : mark }
    }

    public enum Place: Equatable, Sendable {
        case inView
        case outOfView(title: String, board: String)
        /// The terminal's board is not built yet, so the app does not know it.
        case unknown

        /// D22: in view when any part of the card is in the visible area of
        /// the active board.
        public static func of(activeBoard: Bool, card: CGRect?, viewport: CGRect, title: String, board: String)
            -> Place
        {
            if activeBoard, let card, Placement.rectsIntersect(card, viewport) { return .inView }
            return .outOfView(title: title, board: board)
        }
    }

    private var waits: [String: String] = [:]
    /// The waits shown before the link dropped. The daemon resends the ones
    /// still open, which must not toast again; one that ended meanwhile sends
    /// nothing, so these are forgotten when the resend is over.
    private var shownBefore: [String: String] = [:]
    /// Counts the drops, so a resend window knows the link it belongs to.
    public private(set) var link = 0

    public init() {}

    /// The notice for `waiting`, the password manager's name or nil. `place`
    /// is asked for only when the notice can raise a toast.
    public mutating func note(termID: String, waiting: String?, place: () -> Place) -> Notice {
        let previous = waits[termID] ?? shownBefore.removeValue(forKey: termID)
        waits[termID] = waiting
        guard let mark = Self.mark(waiting) else { return Notice(mark: nil, toast: nil) }
        guard waiting != previous else { return Notice(mark: mark, toast: nil) }
        switch place() {
        case .inView: return Notice(mark: mark, toast: nil)
        case .outOfView(let title, let board): return Notice(mark: mark, toast: "\(title) on \(board): \(mark)")
        case .unknown: return Notice(mark: mark, toast: "a terminal on another board: \(mark)")
        }
    }

    /// The mark of `termID`'s card, for a card built after its wait began.
    public func mark(of termID: String) -> String? { Self.mark(waits[termID]) }

    /// No mark is a fact once the link drops: a wait can end with no app to
    /// tell. The daemon resends the open ones after the reconnect.
    @discardableResult
    public mutating func linkDropped() -> Int {
        shownBefore.merge(waits) { _, new in new }
        waits = [:]
        link += 1
        return link
    }

    /// Ends the resend of `link`; the window of a link that has dropped since
    /// is not this one, and ends nothing.
    public mutating func resendEnded(link: Int) {
        if link == self.link { shownBefore = [:] }
    }

    private static func mark(_ waiting: String?) -> String? { waiting.map { "waiting for \($0)" } }
}
