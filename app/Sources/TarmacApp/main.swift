import AppKit
import TarmacKit

if CommandLine.arguments.dropFirst() == [CommandLineTool.askArgument] {
    // Read by macOS when the script registers this process: without it a second
    // Tarmac is in the Dock while the password window is open.
    let info = CFBundleGetInfoDictionary(CFBundleGetMainBundle()) as NSDictionary as? NSMutableDictionary
    info?["LSUIElement"] = true
    // It must not outlive the app: macOS would take it for the running Tarmac and start no
    // other, also after an update. The app holds the other end of stdin.
    Thread.detachNewThread {
        _ = FileHandle.standardInput.readDataToEndOfFile()
        _exit(0)
    }
    let problem = CommandLineTool.linkAsRoot(bundle: Bundle.main.bundlePath, home: NSHomeDirectory())
    FileHandle.standardError.write(Data(problem.utf8))
    exit(0)
}

// A stdout or stderr reader that has gone (an agent's pipe, #327) must not end
// the app; writes then fail with EPIPE. The daemon is spawned with every
// signal back at its default (DaemonSpawner), so the ignore stays here.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
app.setActivationPolicy(.regular)
if MoveFirst.isNeeded(bundle: Bundle.main.bundlePath) {
    // Before the delegate, which starts the daemon or replaces the one that runs.
    app.finishLaunching()
    app.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.messageText = MoveFirst.title
    alert.informativeText = MoveFirst.body
    alert.addButton(withTitle: MoveFirst.button)
    // Without this the open alert refuses a Quit from the Dock and stops a logout.
    alert.window.preventsApplicationTerminationWhenModal = false
    alert.runModal()
    exit(0)
}
let delegate = AppDelegate()
app.delegate = delegate
app.run()
