import AppKit
import TarmacKit
import TarmacTerm

extension AppController {
    // MARK: - Daemon link

    /// The version is the daemon's own string or nothing (`AppVersion`): a
    /// guessed one would make every launch replace the daemon.
    static func daemonClient() -> DaemonClient {
        DaemonClient(
            appVersion: AppVersion.resolve(
                bundleShortVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                env: ProcessInfo.processInfo.environment
            ),
            signal: { pid, signal in kill(pid, signal) })
    }

    /// Handlers first, then the connection: the daemon's `board_list` and
    /// `restore` follow its `hello_ok` at once, and must find them installed.
    func connectToDaemon() {
        client.onMessage = { [weak self] message in
            MainActor.assumeIsolated { self?.handle(message) }
        }
        client.onStatus = { [weak self] status in
            MainActor.assumeIsolated { self?.handle(status) }
        }
        client.start()
    }

    func handle(_ status: ConnectionStatus) {
        let dropped = status.endsLink(handshook: connected)
        connectionStatus = status
        showConnectionStatus()
        if dropped { handleDisconnect(status.reason) }
    }

    // MARK: - Daemon messages

    func handle(_ message: Message) {
        feedInbox(message)
        switch message {
        case .helloOK(_, _, let daemonPid, _, _):
            connected = true
            showConnectionStatus()
            daemonSession.daemonPid = daemonPid.flatMap { Int32(exactly: $0) }
            forgetSecretWaitsShownBefore()
            // The daemon keeps what a card reads in memory only: a daemon
            // that was restarted knows none of it.
            dataFiles.resent.forEach(client.send)
        case .boardList(let metas, let active):
            boardMetas = metas
            let liveBoardIDs = Set(metas.map(\.boardID))
            // Before the switch below sends what is owed: a deleted board is
            // still in `boards` then, and its snapshot would go out (#383).
            layoutPersister.keep(liveBoardIDs)
            // Sync each visited board's local display name from the daemon's
            // authoritative list, so a rename reflects in the window title +
            // status bar (which read `activeBoard.name`), not just the switcher rows.
            for meta in metas { boards[meta.boardID]?.name = meta.name }
            // The daemon changed the active board out from under us (board_create
            // auto-activates the new board): follow it — leave the current board
            // so the restore that follows mounts the new one. An app-initiated
            // switch already set activeBoardID = active, so this is a no-op then.
            if active != activeBoardID, !switching {
                beginArrivingSwitch(to: active)
            }
            // A board the daemon's list no longer carries (deleted here or by
            // another app) is dropped locally — its detached cards/sessions go and
            // routing to it stops. Never the active board: the daemon fixes active
            // before sending this, so `activeBoardID` always names a live board.
            for id in Array(boards.keys) where id != activeBoardID && !liveBoardIDs.contains(id) {
                removeBoard(id)
            }
            refreshChrome()
            // Keep an open switcher in sync with board adds/removes/active-change.
            refreshSwitcherIfOpen()
        case .restore(let docs, let tiles, let board, let restoredBoardID, let liveTerms, let termRecords):
            applyRestore(
                docs: docs, tiles: tiles, viewport: board, boardID: restoredBoardID, liveTerms: liveTerms,
                termRecords: termRecords
            )
        case .output(let termID, let bytes):
            // Shown whatever board the terminal is on: a backgrounded board's
            // shell keeps progressing and is current on switch-back.
            scrollback.output(termID, bytes)
        case .scrollback(let termID, let bytes):
            scrollback.reply(termID, bytes)
        case .exit(let termID, let code, _):
            handleExit(termID: termID, code: code)
        case .docOpened(let doc):
            handleDocOpened(doc)
        case .fileEvent(let path, let mtimeMs):
            handleFileEvent(path: path, mtimeMs: mtimeMs)
        case .docEvent(let path, let value):
            handleDocEvent(path: path, value: value)
        case .termProc(let termID, let name, _):
            handleTermProc(termID: termID, name: name)
        case .bell(let termID, _):
            handleBell(termID: termID)
        case .termReport:
            if let frame = TermReport.frame(message) { handleTermReport(frame) }
        case .termResume(let termID, let cmd):
            handleTermResume(termID: termID, cmd: cmd)
        case .termSecret(let termID, let waiting):
            handleTermSecret(termID: termID, waiting: waiting)
        case .termNew(let reqID?, let cmd, let cwd, let termID, let boardID?):
            handleTermNew(TermNewPlan.Request(reqID: reqID, cmd: cmd, cwd: cwd, ownerTermID: termID, boardID: boardID))
        case .capture(let reqID?, let boardIDs?, let path, let budgetMs?):
            handleCapture(reqID: reqID, boardIDs: boardIDs, path: path, budgetMs: budgetMs)
        default:
            break
        }
    }

    /// The link went from connected to not. The client reconnects by itself;
    /// this is only what the board owes the user meanwhile.
    private func handleDisconnect(_ reason: String?) {
        connected = false
        for capture in captures.linkDropped() { capture.abandon() }
        terminalsLostConnection()
        secretsLostConnection()
        rootView.toasts.show(title: "tarmacd connection lost", bodyLines: reason.map { [$0] } ?? [])
        // Every board's glyph goes faint (no live pty); refresh an open switcher.
        refreshSwitcherIfOpen()
    }
}
