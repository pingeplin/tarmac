import Foundation

/// *Install Command Line Tool…* (spec 2612.0007): whether the link may be made,
/// the shell text that makes it, and what the user is told.
public enum CommandLineTool {
    public static let path = folder + "/" + name
    public static let folder = "/usr/local/bin"
    private static let name = "tarmac"
    private static let inBundle = "/Contents/MacOS/" + name

    public enum Found: Equatable, Sendable {
        case nothing
        case link(to: String)
        /// Also something that cannot be read.
        case other
    }

    public enum Message: Equatable, Sendable {
        case installed, alreadyInstalled, blocked, notInApplications
        case failed(String)

        public var panel: UpdatePanel {
            var panel = UpdatePanel(title: title, buttons: [.ok])
            switch self {
            case .installed:
                panel.body = "Open a new terminal window to use it."
                panel.path = CommandLineTool.path
            case .alreadyInstalled: panel.path = CommandLineTool.path
            case .blocked:
                panel.body = "\(CommandLineTool.path) already exists and is not Tarmac's. It was not changed."
            case .notInApplications: panel.body = "Then choose Install Command Line Tool… again."
            case .failed(let reason): panel.body = "macOS said: \(reason)"
            }
            return panel
        }

        private var title: String {
            switch self {
            case .installed: "The tarmac command is installed."
            case .alreadyInstalled: "The tarmac command is already installed."
            case .blocked: "The tarmac command was not installed."
            case .notInApplications: "Move Tarmac to the Applications folder first."
            case .failed: "The tarmac command could not be installed."
            }
        }
    }

    public static func target(bundle: String) -> String { bundle + inBundle }

    /// A link is read and not followed.
    public static func look(at path: String) -> Found {
        var info = stat()
        guard lstat(path, &info) == 0 else { return [ENOENT, ENOTDIR].contains(errno) ? .nothing : .other }
        guard info.st_mode & S_IFMT == S_IFLNK,
            let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path)
        else { return .other }
        return .link(to: target)
    }

    /// What to say in place of making the link; nil when it may be made.
    public static func refusal(bundle: String, home: String, found: () -> Found) -> Message? {
        guard ["/Applications/", home + "/Applications/"].contains(where: { isPrefix($0, of: bundle) }) else {
            return .notInApplications
        }
        switch found() {
        case .nothing: return nil
        case .link(target(bundle: bundle)): return .alreadyInstalled
        case .link(let other) where other.hasSuffix("/Tarmac.app" + inBundle): return nil
        case .link, .other: return .blocked
        }
    }

    /// macOS lets the user write the folder's name in any case.
    private static func isPrefix(_ folder: String, of path: String) -> Bool {
        path.range(of: folder, options: [.anchored, .caseInsensitive]) != nil
    }

    /// The folder needs an administrator.
    public static let needsPassword: Int32 = 77

    /// For `sh -c`; `$1` is the target and `$2` the folder. It may run as root, after
    /// a password window that was open for minutes, so it looks again and removes
    /// only a link into a Tarmac.app. `ln` gets the folder: with the path it would
    /// put the link inside a folder of that name.
    public static let shellText = """
        umask 022
        [ -d "$2" ] || /bin/mkdir -p -- "$2" || exit \(needsPassword)
        [ -w "$2" ] || exit \(needsPassword)
        case "$(/usr/bin/readlink -- "$2/\(name)")" in
        */Tarmac.app\(inBundle)) /bin/rm -- "$2/\(name)" || exit 1 ;;
        esac
        /bin/ln -s -- "$1" "$2/"
        """

    /// The app starts itself with this one argument for the step that needs a password:
    /// macOS names the asking process in the window, and waiting there would hold the
    /// main thread. It takes no path: it links the CLI of its own bundle.
    public static let askArgument = "--install-command-line-tool"

    static let privilegedScript = """
        on run {shellText, target, folder}
        do shell script "/bin/sh -c " & quoted form of shellText & " sh " & quoted form of target \
        & " " & quoted form of folder \
        with prompt "Tarmac wants to install the tarmac command in \(folder)." with administrator privileges
        end run
        """

    /// Asks for the password and holds the thread until the user has answered.
    /// Empty, or what went wrong.
    public static func linkAsRoot(bundle: String, home: String) -> String {
        rootArguments(bundle: bundle, home: home).map { run(privilegedScript, $0) } ?? ""
    }

    /// Nil for an app that may not make the link, however it was started.
    static func rootArguments(bundle: String, home: String) -> [String]? {
        guard refusal(bundle: bundle, home: home, found: { .nothing }) == nil else { return nil }
        return [shellText, target(bundle: bundle), folder]
    }

    static func run(_ script: String, _ arguments: [String]) -> String {
        let list = NSAppleEventDescriptor.list()
        for argument in arguments { list.insert(NSAppleEventDescriptor(string: argument), at: 0) }
        // The event that `osascript` sends for `on run {…}`.
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenApplication), targetDescriptor: nil,
            returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(list, forKeyword: keyDirectObject)
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAppleEvent(event, error: &error)
        guard let error else { return "" }
        let message = error[NSAppleScript.errorMessage] as? String ?? ""
        return "\(message) (\(error[NSAppleScript.errorNumber] as? Int ?? 0))"
    }

    /// Nil when the user refused the password.
    public static func result(found: Found, bundle: String, stderr: String) -> Message? {
        if found == .link(to: target(bundle: bundle)) { return .installed }
        let message = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.hasSuffix("(-128)") ? nil : .failed(reason(message))
    }

    /// `ln: <path>: File exists (1)` gives `File exists.` macOS's own errors are in the
    /// user's language and can end in a full stop already.
    private static func reason(_ message: String) -> String {
        let said = message.replacing(/\s*\(-?\d+\)$/, with: "").components(separatedBy: ": ").last ?? ""
        guard let end = said.last else { return "The command failed." }
        return ".。!！?？".contains(end) ? said : said + "."
    }
}
