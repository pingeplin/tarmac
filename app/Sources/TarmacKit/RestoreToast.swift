/// What a first-visit restore with cold spawns brought back (spec 2612.0003,
/// D6; it replaces #358's restore card): a toast, so it takes no key. A
/// folder is counted as asked for, not as found: a gone folder gives `$HOME`
/// silently. A plan's `resume` is already one `ResumeCommand.check` accepts.
public struct RestoreToast: Equatable, Sendable {
    public let title: String
    public let lines: [String]

    /// Nil when no line has a count: a toast that says nothing is not shown.
    public static func make(plan: BoardRestore.Plan) -> RestoreToast? {
        let spawned = plan.terms.filter(\.needsSpawn)
        let inFolders = spawned.filter { $0.spawn?.cwd != nil }.count
        let resuming = spawned.filter { $0.resume != nil }.count
        var lines: [String] = []
        if inFolders == 1 { lines.append("1 terminal back in its folder") }
        if inFolders > 1 { lines.append("\(inFolders) terminals back in their folders") }
        if resuming == 1 { lines.append("1 agent session resuming") }
        if resuming > 1 { lines.append("\(resuming) agent sessions resuming") }
        guard !lines.isEmpty else { return nil }
        return RestoreToast(title: "restored", lines: lines)
    }
}
