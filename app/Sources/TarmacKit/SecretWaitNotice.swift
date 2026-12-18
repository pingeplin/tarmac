import CoreGraphics

/// What a terminal's `term_secret` shows (spec 2612.0004, D5, D22): a mark on
/// its card while a request waits for the password manager, and a toast when
/// a wait starts on a card the user cannot see. The password manager's prompt
/// does not name the terminal, so these are how the user knows which one asks.
public enum SecretWaitNotice {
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
    }

    public enum Place: Equatable, Sendable {
        case inView
        case outOfView(title: String, board: String)
        /// The terminal's board is not built yet, so the app does not know it.
        case unknown
    }

    /// The notice for `waiting`, the password manager's name or nil, after
    /// `previous`. A wait that was already shown raises no second toast: the
    /// daemon sends a wait again when the app reconnects.
    public static func notice(previous: String?, waiting: String?, place: Place) -> Notice {
        guard let waiting else { return Notice(mark: nil, toast: nil) }
        let mark = "waiting for \(waiting)"
        guard waiting != previous else { return Notice(mark: mark, toast: nil) }
        switch place {
        case .inView: return Notice(mark: mark, toast: nil)
        case .outOfView(let title, let board): return Notice(mark: mark, toast: "\(title) on \(board): \(mark)")
        case .unknown: return Notice(mark: mark, toast: "a terminal on another board: \(mark)")
        }
    }

    /// D22: a card is in view when any part of it is in the visible area.
    public static func isInView(card: CGRect, viewport: CGRect) -> Bool {
        Placement.rectsIntersect(card, viewport)
    }
}
