import AppKit
import TarmacKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    // set in applicationDidFinishLaunching; every read without ? runs after it
    // swift-format-ignore: NeverUseImplicitlyUnwrappedOptionals
    private(set) var window: NSWindow!
    // set in applicationDidFinishLaunching; every read without ? runs after it
    // swift-format-ignore: NeverUseImplicitlyUnwrappedOptionals
    private(set) var controller: AppController!
    // set in applicationDidFinishLaunching; every read without ? runs after it
    // swift-format-ignore: NeverUseImplicitlyUnwrappedOptionals
    /// The Quit item holds its target weakly; this is what keeps it alive.
    private(set) var quitGuard: QuitGuardController!
    // set in applicationDidFinishLaunching; every read without ? runs after it
    // swift-format-ignore: NeverUseImplicitlyUnwrappedOptionals
    /// The Settings item holds its target weakly too.
    private var settings: SettingsWindowController!
    // set in applicationDidFinishLaunching; every read without ? runs after it
    // swift-format-ignore: NeverUseImplicitlyUnwrappedOptionals
    /// So does *Check for Updates…*.
    private var updates: UpdateController!
    /// The menu item holds its target weakly.
    private var commandLineTool: CommandLineToolController?
    private let closeHider = WindowCloseHider()
    /// Held for the app's life: App Nap would stop a hidden app from reading
    /// the daemon's socket for longer than the daemon waits (#617).
    private let awake = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep, reason: "live terminals"
    )
    #if DEBUG
        private let devDriver = DevDriver()
    #endif

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Before the first view is built: chrome takes its font and its
        // colours at `init`.
        let environment = ProcessInfo.processInfo.environment
        if let path = DevIcon.path(devLabel: environment["TARMAC_DEV_LABEL"], iconPath: environment["TARMAC_DEV_ICON"]),
            let icon = NSImage(contentsOfFile: path)
        {
            NSApp.applicationIconImage = icon
        }
        let configOverride = environment["TARMAC_CONFIG_DIR"]
        let configDir = ChannelPaths.configDir(
            override: configOverride, xdgConfigHome: environment["XDG_CONFIG_HOME"],
            home: ChannelPaths.home(env: environment), channel: .build
        )
        let prefsDir = ChannelPaths.prefsDir(
            configDir: configDir, configOverride: configOverride, socketOverride: environment["TARMAC_SOCKET"]
        )
        let client = AppController.daemonClient()
        DocFrameRules.install(socketPath: client.socketPath)
        let prefs = AppPrefsStore(
            path: AppPrefs.path(in: prefsDir), legacy: AppPrefs.path(besideSocket: client.socketPath)
        )
        let fonts = FontSettings(prefs: prefs)
        let theme = ThemeSettings(prefs: prefs, folder: ChannelPaths.themesDir(configDir: configDir))
        let documents = DocumentSettings(prefs: prefs)
        let rootView = RootView()
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "tarmac"
        window.backgroundColor = Theme.bg0
        window.contentMinSize = NSSize(width: 1100, height: 700)
        window.center()
        closeHider.attach(to: window)

        controller = AppController(
            window: window, rootView: rootView, client: client, fonts: fonts, theme: theme,
            documents: documents, inboxPaneHeight: InboxPaneHeight(prefs: prefs)
        )
        window.contentView = rootView

        quitGuard = QuitGuardController(window: window, warning: WarnBeforeQuit(prefs: prefs))
        updates = UpdateController(
            version: client.appVersion ?? "dev", rootView: rootView,
            runningTerminals: { [weak controller] in controller?.runningTerminals ?? 0 },
            showWindow: { [closeHider] in closeHider.show() }
        )
        controller.onTerminalsChanged = { [weak updates] in updates?.terminalsChanged() }
        settings = SettingsWindowController(fonts: fonts, theme: theme, documents: documents, updates: updates)
        let commandLineTool = CommandLineToolController(
            say: { [updates] in updates?.say($0) }, showWindow: { [closeHider] in closeHider.show() })
        self.commandLineTool = commandLineTool
        NSApp.mainMenu = MainMenu.build(
            quitGuard: quitGuard, settings: settings, updates: updates, commandLineTool: commandLineTool)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        controller.focusPrimeTerminal()

        controller.start()
        updates.start(environment: environment)
        #if DEBUG
            scheduleDevSnapshot()
            devDriver.start(DevVerbs(controller: controller, quitGuard: quitGuard, window: window))
        #endif
    }

    #if DEBUG
        /// `TARMAC_DEV_SHOT=<path>` writes the window's content view to that PNG
        /// `TARMAC_DEV_SHOT_AFTER` seconds after launch (default 4);
        /// `TARMAC_DEV_SHOT_QUIT` then quits.
        private func scheduleDevSnapshot() {
            let environment = ProcessInfo.processInfo.environment
            guard let path = environment["TARMAC_DEV_SHOT"] else { return }
            let delay = environment["TARMAC_DEV_SHOT_AFTER"].flatMap(Double.init) ?? 4
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                if let view = self?.window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                {
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                }
                if environment["TARMAC_DEV_SHOT_QUIT"] != nil { NSApp.terminate(nil) }
            }
        }
    #endif

    /// The red button hides the window (`WindowCloseHider`); a windowless
    /// Tarmac still owns live terminals.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        closeHider.restore()
    }

    /// A Dock click on an already-active Tarmac raises no activation.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        closeHider.restore()
        return true
    }

    func applicationWillResignActive(_ notification: Notification) {
        // A settling pan's persist is debounced; flush it when the app loses
        // focus so the last position survives a background/quit-from-Dock.
        controller?.flushPendingPersist()
    }

    /// The flushed layout is all that is sent on quit: the daemon and its
    /// terminals outlive the app.
    func applicationWillTerminate(_ notification: Notification) {
        controller?.flushPendingPersist()
        controller?.shutdown()
        #if DEBUG
            devDriver.stop()
        #endif
    }
}
