import AppKit
import Sparkle
import TarmacKit
import os

/// The updater of the installed app (spec 2612.0006): when a check starts, what
/// the mark and the panel show, and the switch of the Settings pane. What a
/// state means is `UpdateNotice`'s.
@MainActor
final class UpdateController: NSObject, NSMenuItemValidation {
    static let checkAction = #selector(checkForUpdates(_:))

    private static let logger = Logger(subsystem: "com.tarmac.desktop", category: "update")

    private let rootView: RootView
    private let version: String
    private let runningTerminals: () -> Int
    private let showWindow: () -> Void
    private var notice: UpdateNotice
    private var shared = SharedPanel()
    private lazy var driver = UpdateDriver(
        tell: { [weak self] in
            self?.handle($0)
            return self?.notice ?? UpdateNotice(current: "")
        },
        isCancelled: { [weak self] in self?.notice.isCancelled ?? true }
    )
    /// Nil in a build that must not update itself, and when Sparkle refused.
    private var updater: SPUUpdater?
    private var session: NSKeyValueObservation?

    /// The app's one updater setting, which Sparkle keeps (D8); nil without an
    /// updater, whose setting would be the installed app's.
    var checksDaily: Bool? {
        get { updater?.automaticallyChecksForUpdates }
        set { if let newValue { updater?.automaticallyChecksForUpdates = newValue } }
    }

    init(
        version: String, rootView: RootView, runningTerminals: @escaping () -> Int, showWindow: @escaping () -> Void
    ) {
        self.version = version
        notice = UpdateNotice(current: version)
        self.rootView = rootView
        self.runningTerminals = runningTerminals
        self.showWindow = showWindow
        super.init()
        rootView.statusBar.onUpdateMark = { [weak self] in self?.ask() }
        rootView.updatePanel.onPress = { [weak self] in self?.press($0) }
        rootView.updatePanel.onLink = { link in ExternalLink.open(href: link) { NSWorkspace.shared.open($0) } }
    }

    func start(environment: [String: String]) {
        #if DEBUG
            if let state = environment["TARMAC_DEV_UPDATE"], let shown = UpdateNotice.dev(state, current: version) {
                notice = shown
                render()
            }
        #endif
        guard UpdaterGate.allows(channel: .build, env: environment) else { return }
        let updater = SPUUpdater(
            hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: self)
        do {
            try updater.start()
        } catch {
            Self.log(error)
            return
        }
        self.updater = updater
        session = updater.observe(\.sessionInProgress) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.sessionChanged() }
        }
    }

    /// A message of the command line tool over the update's panel; nil takes it away.
    func say(_ message: CommandLineTool.Message?) {
        shared.message = message
        render()
    }

    private func press(_ button: UpdatePanel.Button) {
        if shared.takes(button) { render() } else { driver.press(button) }
    }

    /// The number of running terminals may have changed.
    func terminalsChanged() {
        if notice.isOffering { render() }
    }

    @objc func checkForUpdates(_ sender: Any?) {
        showWindow()
        ask()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        updater != nil
    }

    private func ask() {
        guard updater != nil else { return }
        say(nil)
        handle(.asked)
        startKeptCheck()
    }

    private func sessionChanged() {
        guard updater?.sessionInProgress == false else { return }
        driver.sessionEnded()
        // Sparkle may open the next session in this same turn.
        DispatchQueue.main.async { [weak self] in self?.startKeptCheck() }
    }

    /// Sparkle ignores a request while it has a session open (D4), so the
    /// request is kept until there is none.
    private func startKeptCheck() {
        guard notice.keepsRequest, let updater, !updater.sessionInProgress else { return }
        handle(.checkStarted)
        updater.checkForUpdates()
    }

    private func handle(_ event: UpdateNotice.Event) {
        let before = notice
        notice.handle(event)
        if notice != before { render() }
    }

    private func render() {
        rootView.statusBar.setUpdateMark(notice.mark)
        let update = notice.panel(runningTerminals: notice.isOffering ? runningTerminals() : 0)
        rootView.updatePanel.show(shared.panel(over: update))
    }

    /// To the system's log: an app that Finder started has no stderr.
    private static func log(_ error: any Error) {
        let error = error as NSError
        let codes = UpdateNotice.codes(of: error).map(String.init).joined(separator: ", ")
        logger.error("\(codes, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
}

extension UpdateController: SPUUpdaterDelegate {
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        handle(.notFound)
    }

    /// Every failure, one of a background check too. *Nothing newer* also ends
    /// here and is none.
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        guard (error as NSError).code != Int(SUError.noUpdateError.rawValue) else { return }
        Self.log(error)
    }
}
