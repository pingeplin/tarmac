/// What a `restore` means for a board that is already built: the daemon's
/// `live_terms` is reconciled against the terminals the board believes are
/// running. Nothing is respawned.
public enum ReconnectRestore {
    public enum Pty: Equatable, Sendable {
        /// The card exists but its spawn has not been sent.
        case unspawned
        case live
        case dead
    }

    public struct Term: Equatable, Sendable {
        public var termID: String
        public var pty: Pty
        /// The card was lost to a daemon restart (spec 2612.0003, D7): it
        /// reopens by itself when its board is shown.
        public var lostToRestart: Bool

        public init(termID: String, pty: Pty, lostToRestart: Bool = false) {
            self.termID = termID
            self.pty = pty
            self.lostToRestart = lostToRestart
        }
    }

    public struct Outcome: Equatable, Sendable {
        /// Terminals to hold open as dead cards, in card order.
        public var lost: [String]
        /// Every PTY on every board is gone.
        public var daemonRestarted: Bool
        /// Surviving terminals whose history the daemon is about to send again.
        public var replayed: [String]
        /// `lost` when the daemon restarted, else none (spec 2612.0003, D7):
        /// a terminal missing from a non-empty list keeps the manual strip.
        public var restartLost: [String]

        public init(lost: [String], daemonRestarted: Bool, replayed: [String], restartLost: [String] = []) {
            self.lost = lost
            self.daemonRestarted = daemonRestarted
            self.replayed = replayed
            self.restartLost = restartLost
        }
    }

    public static let restartToastTitle = "daemon restarted — terminals lost"
    /// A reopen with no record starts in `$HOME`, so the body names no folder (D12).
    public static let restartToastBody = "terminals reopen as each board is shown"

    /// `terms` is the board's terminals in card order. A live terminal missing
    /// from `liveTerms` is lost. An empty `liveTerms` for a board that had a
    /// live terminal is a full daemon restart — a socket blip the daemon
    /// survived lists the survivors.
    ///
    /// `replayFollows` is true for the board's first restore on a connection,
    /// which the daemon follows with each live terminal's whole scrollback ring.
    /// A card that already shows that history must replace it, not append to it.
    ///
    /// `anyBoardRunning` is true when the latest `board_list` gives some board
    /// a `running` count above 0 (spec 2612.0003, D14). `live_terms` is per
    /// board: a blip in which every terminal of this board exited would look
    /// like a restart, but a restart leaves no board running.
    public static func reconcile(
        _ terms: [Term], liveTerms: Set<String>, replayFollows: Bool, anyBoardRunning: Bool
    ) -> Outcome {
        let live = terms.filter { $0.pty == .live }.map(\.termID)
        let lost = live.filter { !liveTerms.contains($0) }
        let restarted = liveTerms.isEmpty && !live.isEmpty && !anyBoardRunning
        return Outcome(
            lost: lost,
            daemonRestarted: restarted,
            replayed: replayFollows ? live.filter(liveTerms.contains) : [],
            restartLost: restarted ? lost : []
        )
    }

    /// A daemon restart kills every board's PTYs, but only the active board is
    /// sent a restore: the terminals to hold open as dead on any other board.
    public static func lostToRestart(_ terms: [Term]) -> [String] {
        terms.filter { $0.pty == .live }.map(\.termID)
    }

    /// The dead cards lost to a restart that reopen now, in card order (D8).
    /// One the daemon lists is live elsewhere: a reopen would start a second
    /// shell beside it.
    public static func toReopen(_ terms: [Term], liveTerms: Set<String>) -> [String] {
        terms.filter { $0.pty == .dead && $0.lostToRestart && !liveTerms.contains($0.termID) }.map(\.termID)
    }

    /// The spawn that replaces a card lost to a restart, and the command its
    /// successor runs. No folder: the daemon starts a spawn that succeeds a
    /// dead id in that id's record, and with no record where it starts any
    /// spawn.
    public static func reopen(record: TermRecord?, deadID: String) -> (spawn: SpawnRequest, resume: String?) {
        (SpawnRequest(cwd: nil, succeeds: deadID), DeadCardOffer.resume(record: record, endedHere: false))
    }

    /// Where the keyboard was before a restore's reopens: on a terminal, on the
    /// board, or elsewhere (a doc card, an overlay, the switcher, the inbox).
    public enum KeysAt: Equatable, Sendable {
        case terminal(String)
        case board
        case other
    }

    /// The prime, the selection and the keyboard after one restore's reopens
    /// (D10). A reopened selected card hands both to its successor; else the
    /// selection stays and the first successor is prime. The keyboard moves
    /// only off a reopened terminal or the board: elsewhere it was put on
    /// purpose.
    public static func afterReopen(
        reopened: [(dead: String, successor: String)], selected: String?, keys: KeysAt
    ) -> (prime: String?, select: String?, takeKeys: Bool) {
        guard let first = reopened.first else { return (nil, nil, false) }
        let selectedSuccessor = reopened.first { $0.dead == selected }?.successor
        let takeKeys: Bool
        switch keys {
        case .board: takeKeys = true
        case .terminal(let id): takeKeys = reopened.contains { $0.dead == id }
        case .other: takeKeys = false
        }
        return (selectedSuccessor ?? first.successor, selectedSuccessor, takeKeys)
    }
}
