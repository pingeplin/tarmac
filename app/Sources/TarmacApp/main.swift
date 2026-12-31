import AppKit
import TarmacKit

if CommandLine.arguments.dropFirst() == [CommandLineTool.askArgument] {
    // Read by macOS when the script registers this process: without it a second
    // Tarmac is in the Dock while the password window is open.
    let info = CFBundleGetInfoDictionary(CFBundleGetMainBundle()) as NSDictionary as? NSMutableDictionary
    info?["LSUIElement"] = true
    FileHandle.standardError.write(Data(CommandLineTool.linkAsRoot(bundle: Bundle.main.bundlePath).utf8))
    exit(0)
}

// A stdout or stderr reader that has gone (an agent's pipe, #327) must not end
// the app; writes then fail with EPIPE. The daemon is spawned with every
// signal back at its default (DaemonSpawner), so the ignore stays here.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
