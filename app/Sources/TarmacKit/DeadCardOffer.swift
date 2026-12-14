import Foundation

/// What a dead card offers (spec 2611.0011, D10, D11): reopen in place, in its
/// folder. The strip names no command (spec 2612.0003, D12): a card lost to a
/// restart reopens by itself and runs its command.
public enum DeadCardOffer {
    public struct Offer: Equatable, Sendable {
        /// The folder the reopen asks for; nil leaves it to the daemon, which
        /// starts in the record of the id it succeeds.
        public let cwd: String?
        /// The strip's lines: `reopen here  ⏎`, then the folder when there is one.
        public let lines: [String]
    }

    /// How long after its exit a card that ended in this run takes Return
    /// (#412): a stray Return keeps the failure on screen. A press on the
    /// strip is a deliberate click and works at once.
    public static let returnArmDelay: TimeInterval = 1

    /// Nil unless the record has a folder or an accepted command.
    public static func make(record: TermRecord?, home: String) -> Offer? {
        let cwd = record?.lastCwd
        let resume = ResumeCommand.accepted(record?.resume?.cmd)
        guard cwd != nil || resume != nil else { return nil }
        return Offer(cwd: cwd, lines: lines(cwd: cwd, home: home))
    }

    /// A card that ended in this run (`endedHere`, #412) is always offered, at
    /// its exit and at every later restore. Its strip shows `lastCwd`, the
    /// freshest folder the app knows (a restore corrects it), but the reopen
    /// asks for none: the daemon's record of the dead id is at least as fresh.
    /// Any other card is offered its record.
    public static func make(record: TermRecord?, endedHere: Bool, lastCwd: String?, home: String) -> Offer? {
        guard endedHere else { return make(record: record, home: home) }
        return Offer(cwd: nil, lines: lines(cwd: lastCwd, home: home))
    }

    /// What Return on the dead card does (`KeyLadder.Offer`): a card that
    /// ended at `endedAt` reopens only `returnArmDelay` after it.
    public static func returnKey(endedAt: Date?, now: Date) -> KeyLadder.Offer {
        guard let endedAt, now.timeIntervalSince(endedAt) < returnArmDelay else { return .reopen }
        return .reopenArming
    }

    private static func lines(cwd: String?, home: String) -> [String] {
        var lines = ["reopen here  ⏎"]
        if let cwd { lines.append("in \(ChromeText.tilde(cwd, home: home))") }
        return lines
    }

    /// The command the reopened card runs by itself: none for a card that
    /// ended in this run, since the daemon dropped it at that end (2611.0011
    /// D3) whatever an older restore recorded; else the record's.
    public static func resume(record: TermRecord?, endedHere: Bool) -> String? {
        endedHere ? nil : ResumeCommand.accepted(record?.resume?.cmd)
    }

    /// The spawn that replaces the dead card. It succeeds the dead id: without
    /// it the record would stay under that id with no owner.
    public static func reopen(_ offer: Offer, deadID: String) -> SpawnRequest {
        SpawnRequest(cwd: offer.cwd, succeeds: deadID)
    }
}
