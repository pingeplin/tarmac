import Foundation

/// The ⌘K boards switcher's view-model: the prefix filter, the ⌘1..9 / ⏎
/// ordinal map over the *visible* (filtered) rows, the selection clamp and the
/// meta line. The app gathers each board's facts into a `BoardSummary`
/// (`BoardMeta` carries no counts) and renders the rows it gets back.
public enum BoardSwitcher {
    /// One board's live facts, gathered by the app for the switcher. The app can
    /// derive these locally for boards it has visited (their cards + signals stay
    /// alive while backgrounded); a never-visited board reports `cards == 0` and
    /// `isLive == false` until its first restore.
    public struct BoardSummary: Equatable {
        public let boardID: String
        /// User-given display name, or nil → falls back to the slug `boardID`.
        public let name: String?
        /// Terminal cards with a live (cyan) foreground signal.
        public let running: Int
        /// Cards with an unacked bell (amber) signal.
        public let bell: Int
        /// Total cards on the board; nil for a board never shown.
        public let cards: Int?
        /// Whether the board has any live pty — drives the cyan-vs-faint glyph.
        public let isLive: Bool
        /// Unread reports in the inbox (2611.0013), visited board or not.
        public let report: Int

        public init(boardID: String, name: String?, running: Int, bell: Int, cards: Int?, isLive: Bool, report: Int = 0)
        {
            self.boardID = boardID
            self.name = name
            self.running = running
            self.bell = bell
            self.cards = cards
            self.isLive = isLive
            self.report = report
        }

        /// What the row shows: the display name, else the slug.
        public var display: String { name ?? boardID }
    }

    /// A switcher row ready to render: the resolved display label, the active
    /// flag (selected-style highlight is separate, driven by keyboard), the
    /// glyph/spinner inputs, and the formatted meta line.
    public struct BoardRow: Equatable {
        public let boardID: String
        public let display: String
        public let isActive: Bool
        public let isLive: Bool
        public let running: Int
        public let bell: Int
        public let cards: Int?
        public let meta: String
        public let report: Int

        public init(
            boardID: String, display: String, isActive: Bool, isLive: Bool, running: Int, bell: Int, cards: Int?,
            meta: String, report: Int = 0
        ) {
            self.boardID = boardID
            self.display = display
            self.isActive = isActive
            self.isLive = isLive
            self.running = running
            self.bell = bell
            self.cards = cards
            self.meta = meta
            self.report = report
        }
    }

    /// Builds the visible rows from the summaries, an `active` board id, and the
    /// typed `filter`. The filter is a case-insensitive **prefix** match on the
    /// display label (plan §6.2: prefix + row-order; fuzzy deferred); an empty
    /// filter keeps every board. Display order is preserved.
    public static func rows(summaries: [BoardSummary], active: String, filter: String) -> [BoardRow] {
        let q = filter.lowercased()
        return
            summaries
            .filter { q.isEmpty || $0.display.lowercased().hasPrefix(q) }
            .map { s in
                BoardRow(
                    boardID: s.boardID,
                    display: s.display,
                    isActive: s.boardID == active,
                    isLive: s.isLive,
                    running: s.running,
                    bell: s.bell,
                    cards: s.cards,
                    meta: meta(running: s.running, bell: s.bell, report: s.report, cards: s.cards),
                    report: s.report
                )
            }
    }

    /// The board id at 1-based ordinal `n` among the *visible* rows (⌘1..9 jump /
    /// ⏎ when the panel maps Enter to the highlighted row). nil when out of range.
    public static func boardID(forOrdinal n: Int, in rows: [BoardRow]) -> String? {
        guard n >= 1, n <= rows.count else { return nil }
        return rows[n - 1].boardID
    }

    /// Clamps a selection index into `[0, count-1]` (0 when empty) after a
    /// filter change or an ↑/↓ move — selection does not wrap.
    public static func clampSelection(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, index), count - 1)
    }

    // MARK: - Rename / delete validation (mirrors the daemon's authority)

    /// Whether a board may be deleted: only when more than one exists (a board set
    /// is never empty). Mirrors the daemon's last-board refusal so the switcher
    /// never even arms the delete confirm for the last board.
    public static func canDelete(boardCount: Int) -> Bool {
        boardCount > 1
    }

    /// Normalizes a typed rename: trims surrounding whitespace; a blank/whitespace-
    /// only name collapses to "" — which the daemon maps to "clear the name back to
    /// the slug" rather than setting a blank visible name.
    public static func sanitizedName(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether a typed scalar should feed the switcher filter / rename buffer — a
    /// real printable character. Excludes control chars (< 0x20), DEL (0x7f), and
    /// the AppKit function/arrow/navigation keys, which `NSEvent.characters`
    /// delivers as private-use scalars in 0xF700–0xF8FF (e.g. NSUpArrowFunctionKey
    /// = 0xF700): without this they would otherwise be appended as garbage glyphs.
    public static func isTypable(scalar value: UInt32) -> Bool {
        value >= 0x20 && value != 0x7f && !(0xF700...0xF8FF).contains(value)
    }

    /// Resolve a board's switcher liveness from the app's local card signals and
    /// the daemon's reported live-pty count (`BoardMeta.running`). For a board
    /// the app has **visited** this session the local signals are authoritative —
    /// its cards and terminal views stay alive while backgrounded, so they do
    /// not flicker against the daemon's count. For a **never-visited** board (no
    /// local view yet — e.g. a board whose shells survived an app relaunch) the
    /// daemon's `running` count is the only honest source of liveness.
    public static func liveness(
        visited: Bool, localRunning: Int, localIsLive: Bool, daemonRunning: Int?
    ) -> (running: Int, isLive: Bool) {
        if visited { return (localRunning, localIsLive) }
        let r = max(0, daemonRunning ?? 0)
        return (r, r > 0)
    }

    /// One terminal card as a board's row counts it.
    public struct TermFact: Equatable, Sendable {
        /// Its shell is running: live and not dead.
        public var running: Bool
        /// Its bell is lit.
        public var bell: Bool

        public init(running: Bool, bell: Bool) {
            self.running = running
            self.bell = bell
        }
    }

    /// A board's row facts. A board that has had its restore counts its own
    /// cards: running shells, lit bells (a terminal can be both) and every
    /// card. One that has not shows the daemon's running count and no card count,
    /// whatever placeholder it holds meanwhile. `reports` is the inbox's count
    /// of unread reports, which it knows for either.
    public static func summary(
        boardID: String, name: String?, visited: Bool, terms: [TermFact], cards: Int, daemonRunning: Int?,
        reports: Int = 0
    ) -> BoardSummary {
        let localRunning = terms.filter(\.running).count
        let (running, isLive) = liveness(
            visited: visited, localRunning: localRunning, localIsLive: localRunning > 0, daemonRunning: daemonRunning
        )
        return BoardSummary(
            boardID: boardID, name: name, running: running, bell: visited ? terms.filter(\.bell).count : 0,
            cards: visited ? cards : nil, isLive: isLive, report: reports
        )
    }

    /// Whether the open switcher cancels a key it has no handler for. ⌘ presses
    /// pass, so AppKit's menu — not a character comparison — decides what the
    /// Quit shortcut is. The caller still keeps the key from the focused terminal.
    public static func cancelsUnhandledKey(commandHeld: Bool) -> Bool {
        !commandHeld
    }

    /// The row meta line: `"N running · M bell · R report · K cards"`, dropping
    /// the running, bell and report segments when zero, and the card count of
    /// a board never shown (nil); a shown board's card count is always there,
    /// zero included (singular "1 card"). Matches B5's faint meta text — the leading ⠧ spinner and the
    /// glyph colors are the view's job.
    public static func meta(running: Int, bell: Int, report: Int = 0, cards: Int?) -> String {
        var parts: [String] = []
        if running > 0 { parts.append("\(running) running") }
        if bell > 0 { parts.append("\(bell) bell") }
        if report > 0 { parts.append("\(report) report") }
        if let cards { parts.append(ChromeText.cardCount(cards)) }
        return parts.joined(separator: " · ")
    }
}

extension BoardSwitcher {
    /// The running terminals of all boards, visited or not.
    public static func runningTerminals(_ boards: [BoardSummary]) -> Int {
        boards.reduce(0) { $0 + $1.running }
    }
}
