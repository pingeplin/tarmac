import Darwin

/// Whether this copy of the app may start, and what it says when it may not (#634).
/// The daemon outlives the app: one that was started from the DMG keeps the DMG from
/// being ejected, serves the installed app too, and hangs once the DMG is gone.
public enum MoveFirst {
    public static let title = CommandLineTool.Message.notInApplications.panel.title
    public static let body = "Drag Tarmac onto the Applications folder, then open it from there."
    public static let button = "Quit"

    /// The DMG is read-only, and so is the path from which macOS runs a translocated
    /// app. A disk that cannot be asked does not lock the user out.
    public static func isNeeded(bundle: String) -> Bool {
        var disk = statfs()
        return statfs(bundle, &disk) == 0 && disk.f_flags & UInt32(MNT_RDONLY) != 0
    }
}
