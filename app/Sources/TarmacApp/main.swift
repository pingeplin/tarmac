import AppKit

// A stdout or stderr reader that has gone (an agent's pipe, #327) must not end
// the app; writes then fail with EPIPE. The daemon is spawned with every
// signal back at its default (DaemonSpawner), so the ignore stays here.
signal(SIGPIPE, SIG_IGN)

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
