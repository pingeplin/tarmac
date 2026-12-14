import Foundation

/// A cold-spawned terminal's recorded command, run by itself at the shell's
/// first output (spec 2612.0003, D1–D4). Until then the card is guarded: the
/// wiring drops every user byte, since a byte typed before the prompt would
/// be prefixed to the command. A deadline counted from the spawn's send gives
/// up. A value; the wiring stores what `step` returns and performs its effect.
public struct AutoResume: Equatable, Sendable {
    public static let timeout: TimeInterval = 5
    public static let giveUpTitle = "resume skipped"
    public static let giveUpLines = [
        "the shell printed nothing in \(Int(timeout)) s", "the resume chip copies the command",
    ]
    /// What the card shows while its guard holds; it takes no press.
    public static let resumingLine = "resuming…"

    public let cmd: String
    /// When the spawn went to the daemon: a spawn waits for the connection,
    /// the layout and its board's restore, so the card's creation is no clock.
    public private(set) var spawnSentAt: Date?

    /// Nil for no command, or one `ResumeCommand.check` refuses.
    public static func make(cmd: String?) -> AutoResume? {
        ResumeCommand.accepted(cmd).map { AutoResume(cmd: $0, spawnSentAt: nil) }
    }

    public enum Event: Equatable, Sendable {
        case spawnSent(at: Date)
        /// A chunk released to the card; the empty ring of a shell not yet
        /// spawned is zero bytes.
        case output(byteCount: Int)
        case deadline(now: Date)
    }

    public enum Effect: Equatable, Sendable {
        /// The command's UTF-8 and one carriage return, sent as typed input.
        case run(Data)
        /// No output by the deadline: the command does not run. Nothing goes
        /// to the daemon, so the record stays and the next cold spawn tries
        /// again (D11 withdrawn).
        case giveUp
    }

    /// A nil state stays nil, so the command runs at most once.
    public static func step(_ s: AutoResume?, _ e: Event) -> (state: AutoResume?, effect: Effect?) {
        guard var s else { return (nil, nil) }
        switch e {
        case .spawnSent(let at):
            s.spawnSentAt = at
            return (s, nil)
        case .output(let byteCount):
            guard byteCount > 0 else { return (s, nil) }
            return (nil, .run(Data(s.cmd.utf8) + Data([0x0D])))
        case .deadline(let now):
            guard let sent = s.spawnSentAt, now.timeIntervalSince(sent) >= timeout else { return (s, nil) }
            return (nil, .giveUp)
        }
    }

    /// True while user bytes for the card are dropped.
    public static func guards(_ s: AutoResume?) -> Bool { s != nil }
}
