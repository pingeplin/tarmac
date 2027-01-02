import AppKit
import TarmacKit
import TarmacTerm

extension AppController {
    // MARK: - Terminal views

    /// A terminal session reporting to this controller under `termID`, not yet
    /// on a board.
    func makeSession(termID: String) -> TerminalSession {
        TerminalSession(termID: termID, view: makeTerminalView(termID: termID))
    }

    /// Three `TerminalView` hooks stay unset on purpose. `onBell`: the daemon's
    /// `bell` is the observed fact, and a view-side bell would ring twice.
    /// `onClipboardWrite`: a program may not overwrite the user's clipboard
    /// (OSC 52). `onActivity`: what clears a lit bell is bytes leaving for the
    /// PTY and the card becoming prime, not a key or click that sends nothing.
    ///
    /// The view is told the window's display scale because a card on a
    /// backgrounded board spawns its shell before it is ever in the window, and
    /// a cell measured at another scale is a different grid.
    private func makeTerminalView(termID: String) -> TerminalView {
        let frame = NSRect(x: 0, y: 0, width: 800, height: 600)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let view: TerminalView
        do {
            view = try TerminalView(
                frame: frame, theme: TerminalTheme(Theme.palette.terminal), fontSize: Theme.terminalFontSize,
                fontFamily: Theme.fontFamilies[.terminal], backingScale: scale
            )
        } catch {
            fatalError("tarmac: could not create a terminal view: \(error)")
        }
        view.onInput = { [weak self] bytes, source in self?.terminalDidSend(termID: termID, Data(bytes), source: source)
        }
        view.onResize = { [weak self] _, _ in self?.terminalSizeChanged(termID: termID) }
        view.onTitleChanged = { [weak self] title in self?.handleTermTitle(termID: termID, title: title) }
        view.onScrollChanged = { [weak self] scrollbar in self?.terminalScrolled(termID: termID, scrollbar) }
        view.onOpenLink = { link in ExternalLink.open(href: link) { NSWorkspace.shared.open($0) } }
        view.keyOverride = { chord in
            TermKeyBinding.bytes(
                keyCode: chord.keyCode,
                modifierFlags: TermKeyBinding.modifierFlags(
                    shift: chord.mods.contains(.shift), control: chord.mods.contains(.control),
                    option: chord.mods.contains(.option), command: chord.mods.contains(.command)
                ),
                composing: chord.isComposing
            )
        }
        return view
    }

    /// A terminal's place in its scrollback, for its card's scroll thumb, on
    /// whichever board holds it.
    private func terminalScrolled(termID: String, _ scrollbar: TerminalScrollbar) {
        guard let (_, board) = anySession(termID) else { return }
        board.view.card(.term(termID))?.scrollChanged(
            ScrollMetrics(
                offset: Double(scrollbar.offset), visible: Double(scrollbar.visible), total: Double(scrollbar.total)
            ))
    }

    // MARK: - Routing

    /// The board a term-keyed daemon frame belongs to. A terminal the index no
    /// longer knows — it exited, or was closed — falls back to the active board.
    private func routeBoard(ofTerm termID: String) -> Board {
        ownerBoard(ofTerm: termID) ?? activeBoard
    }

    /// The session for `termID` wherever its card is. The index forgets a
    /// terminal at exit while its dead card stays, so this looks at the boards.
    func anySession(_ termID: String) -> (session: TerminalSession, board: Board)? {
        if let board = ownerBoard(ofTerm: termID), let session = board.sessions[termID] {
            return (session, board)
        }
        for board in boards.values {
            if let session = board.sessions[termID] { return (session, board) }
        }
        return nil
    }

    // MARK: - Terminal ↔ daemon

    /// A terminal measured a new grid. It may be on a backgrounded board.
    func terminalSizeChanged(termID: String) {
        guard let s = session(ofTerm: termID), s.reachable else { return }
        reportGrid(of: s)
    }

    /// Tells the daemon `s`'s grid when it differs from what it was last told.
    private func reportGrid(of s: TerminalSession) {
        let measured = TermGrid.Size(cols: s.view.cols, rows: s.view.rows)
        guard let grid = TermGrid.resize(measured, onScreen: s.view.window != nil, lastSent: s.sentGrid) else { return }
        s.sentGrid = grid
        client.resize(termID: s.termID, cols: grid.cols, rows: grid.rows)
    }

    /// A terminal whose board was in the background reported nothing while it
    /// was there; catch its PTY up now that the board is shown.
    func syncGrids(on board: Board) {
        for s in board.sessions.values where s.reachable {
            reportGrid(of: s)
        }
    }

    /// Bytes for the PTY: what the user typed, pasted or clicked, and what the
    /// terminal answers a program by itself (DA1, a cursor report, a focus
    /// report). A dead or unspawned terminal has no PTY to send to.
    ///
    /// While a card is resuming its user bytes are dropped, not held
    /// (2612.0003 D3): sent after the command they would reach the agent. The
    /// engine's own answers still go: a shell can wait for one before its
    /// first output.
    func terminalDidSend(termID: String, _ bytes: Data, source: InputSource) {
        guard let s = session(ofTerm: termID), s.reachable else { return }
        if source == .user, AutoResume.guards(s.autoResume) { return }
        client.input(termID: termID, bytes: bytes, typed: source == .user)
        if source == .user { clearBell(termID: termID) }
    }

    // MARK: - Resume and reopen (2611.0011, 2612.0003)

    /// Feeds `event` to `s`'s auto-resume and performs its effect. A run goes
    /// as typed input, which the daemon takes as the first key that drops the
    /// record (2611.0011 D6). A give-up sends nothing: the record stays, and
    /// the chip still copies it.
    func stepResume(_ s: TerminalSession, _ event: AutoResume.Event) {
        let wasGuarded = AutoResume.guards(s.autoResume)
        let (state, effect) = AutoResume.step(s.autoResume, event)
        s.autoResume = state
        switch effect {
        case .run(let bytes)?: client.input(termID: s.termID, bytes: bytes, typed: true)
        case .giveUp?: rootView.toasts.show(title: AutoResume.giveUpTitle, bodyLines: AutoResume.giveUpLines)
        case nil: break
        }
        if wasGuarded != AutoResume.guards(state), let (_, board) = anySession(s.termID) {
            refreshOffer(s, on: board)
        }
    }

    /// The clock of a resume's deadline: monotonic, as the dispatch timer's
    /// is, so a wall-clock step back cannot leave the deadline unmet with no
    /// timer left to try again.
    private static func resumeClock() -> Date {
        Date(timeIntervalSinceReferenceDate: ProcessInfo.processInfo.systemUptime)
    }

    /// Steps `s`'s deadline once, a margin after `timeout`, on `resumeClock`.
    private func scheduleResumeDeadline(_ s: TerminalSession) {
        DispatchQueue.main.asyncAfter(deadline: .now() + AutoResume.timeout + 0.1) { [weak self, weak s] in
            MainActor.assumeIsolated {
                guard let self, let s, AutoResume.guards(s.autoResume) else { return }
                self.stepResume(s, .deadline(now: Self.resumeClock()))
            }
        }
    }

    // MARK: - The resume chip (2611.0015)

    /// Keeps `cmd` as `s`'s recorded command and shows it on the header chip.
    func setRecordedResume(_ s: TerminalSession, _ cmd: String?, on board: Board) {
        s.recordedResume = cmd
        refreshOffer(s, on: board)
    }

    /// The chip only copies: it never runs anything, and the keys stay where
    /// they were.
    private func copyResumeCommand(_ cmd: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(cmd, forType: .string)
        rootView.toasts.show(title: ResumeHeaderChip.copiedToast, bodyLines: [])
    }

    /// A `term_resume` push (2611.0015 D10): a term on no built board is
    /// dropped, and that board's first restore carries its record.
    func handleTermResume(termID: String, cmd: String?) {
        guard let (s, board) = anySession(termID) else { return }
        setRecordedResume(s, ResumeCommand.accepted(cmd), on: board)
    }

    /// Shows what `s`'s card offers: the `resuming…` line, a dead card's
    /// reopen strip, or nothing, and the header's `resume` chip.
    func refreshOffer(_ s: TerminalSession, on board: Board) {
        guard let card = board.view.card(.term(s.termID)) else { return }
        let chip = ResumeHeaderChip.model(cmd: s.recordedResume, dead: card.dead)
        card.header.setResumeChip(chip) { [weak self] in
            guard let chip else { return }
            self?.copyResumeCommand(chip.toolTip)
        }
        if AutoResume.guards(s.autoResume) {
            card.setOffer(lines: [AutoResume.resumingLine])
        } else if card.dead, let offer = s.deadOffer {
            let termID = s.termID
            card.setOffer(lines: offer.lines, onPress: { [weak self] in self?.reopenDead(termID) })
        } else {
            card.setOffer(lines: nil)
        }
    }

    /// Gives each dead card of `board` its offer after a restore.
    func offerReopens(on board: Board) {
        for termID in board.sessionOrder {
            guard let s = board.sessions[termID], board.view.card(.term(termID))?.dead == true else { continue }
            s.deadOffer = deadOffer(s, on: board)
            refreshOffer(s, on: board)
        }
    }

    func deadOffer(_ s: TerminalSession, on board: Board) -> DeadCardOffer.Offer? {
        DeadCardOffer.make(
            record: board.termRecords[s.termID], endedHere: s.endedAt != nil, lastCwd: s.lastCwd,
            home: NSHomeDirectory()
        )
    }

    /// Return or a press on a dead card's strip: it reopens in place, selected,
    /// prime and with the keys before the next key event, so a repeat of the
    /// same Return meets the new card's facts. Its successor resumes what
    /// `DeadCardOffer.resume` gives.
    func reopenDead(_ termID: String) {
        let board = activeBoard
        guard let s = board.sessions[termID], let offer = s.deadOffer else { return }
        let resume = DeadCardOffer.resume(record: board.termRecords[termID], endedHere: s.endedAt != nil)
        guard
            let fresh = replaceDead(
                termID, spawn: DeadCardOffer.reopen(offer, deadID: termID), resume: resume, on: board)
        else { return }
        board.view.select(.term(fresh.termID))
        setPrime(fresh.termID)
        spawnPending(on: board)
        persistLayout(for: board)
        refreshSwitcherIfOpen()
    }

    /// Replaces the dead card `deadID` in place with a cold spawn that
    /// succeeds it and resumes `resume`. Nothing is sent for the dead id: the
    /// spawn's `succeeds` moves its record. The spawn is not sent here.
    func replaceDead(_ deadID: String, spawn: SpawnRequest, resume: String?, on board: Board) -> TerminalSession? {
        guard let card = board.view.card(.term(deadID)), card.dead else { return nil }
        let frame = card.worldFrame
        removeTerminalCard(deadID, on: board)
        board.termRecords[deadID] = nil
        let fresh = addTerminal(BootTerminal.mint(), frame: frame, spawn: spawn, resume: resume, on: board)
        setRecordedResume(fresh, resume, on: board)
        return fresh
    }

    /// `output` and `scrollback` bytes the gate let through. A ring is the
    /// card's whole history, so the card is cleared first — that keeps a
    /// reconnect's replay from being appended to the history it repeats — and
    /// it is replayed, not fed: its queries were answered when they were live.
    func showOutput(termID: String, _ release: ScrollbackGate.Release) {
        guard let (s, _) = anySession(termID) else { return }
        switch release {
        case .replace(let ring):
            s.view.reset()
            s.view.replay(ring)
            if AutoResume.guards(s.autoResume) { stepResume(s, .output(byteCount: ring.count)) }
        case .append(let chunks):
            // With the link down an answer would queue and reach the program
            // stale, after the reconnect.
            for chunk in chunks {
                if connected { s.feed(chunk) } else { s.view.replay(chunk) }
                if AutoResume.guards(s.autoResume) { stepResume(s, .output(byteCount: chunk.count)) }
            }
        }
    }

    // MARK: - Creating and spawning

    /// Puts a terminal card on `board` and asks the daemon for its history. A
    /// card with a `spawn` gets its shell from `spawnPending`; one without is
    /// bound to a PTY the daemon already runs.
    @discardableResult
    func addTerminal(
        _ termID: String, frame: CardFrame, spawn: SpawnRequest?, resume: String? = nil, on board: Board
    ) -> TerminalSession {
        let s = makeSession(termID: termID)
        s.pendingSpawn = spawn
        s.autoResume = AutoResume.make(cmd: resume)
        board.sessions[termID] = s
        board.sessionOrder.append(termID)
        termIndex.assign(termID: termID, to: board.boardID)
        board.view.setTerminal(termID: termID, s.view, worldFrame: frame)
        let card = board.view.card(.term(termID))
        card?.onScrollTo = { [weak view = s.view] offset in view?.scroll(to: offset) }
        card?.setTermLabel(s.label)
        card?.setLive(true)
        card?.header.setSecretMark(secretWaits.mark(of: termID))
        // The view enters the window at its default frame and measures a grid
        // there. Only once the card has given it its real size does the session
        // go live, so that first grid is never sent to a running PTY.
        card?.layoutSubtreeIfNeeded()
        s.live = true
        // Before any spawn: the daemon answers in order, so the (empty) ring of
        // a terminal it has not spawned yet arrives ahead of that shell's output.
        scrollback.mount(termID)
        if spawn == nil { reportGrid(of: s) }
        refreshOffer(s, on: board)
        return s
    }

    /// Sends the spawn of every card still waiting for one, once the view has
    /// laid out: a spawn carries the card's grid. A board restored later spawns
    /// from its own restore.
    func maybeSpawn() {
        for board in boards.values {
            spawnPending(on: board)
        }
    }

    /// The one readiness rule for a spawn on `board`: connected, the view laid
    /// out, and the board built and restored on this connection.
    func canSpawn(on board: Board) -> Bool {
        SpawnReadiness.ready(
            connected: connected, viewReady: viewReady, built: board.didInitialRestore,
            restored: daemonSession.restoredBoards.contains(board.boardID)
        )
    }

    /// Nothing is spawned for a board before its restore on this connection:
    /// that restore lists the live terminals, and a shell spawned just ahead of
    /// it would be missing from the list and so be taken for lost.
    func spawnPending(on board: Board) {
        guard canSpawn(on: board) else { return }
        for termID in board.sessionOrder {
            guard let s = board.sessions[termID], let request = s.pendingSpawn else { continue }
            spawn(s, request, on: board)
        }
    }

    /// No `cmd`: the daemon starts `$SHELL` in a restored terminal's last
    /// folder, else in the directory of `inherit_cwd_from`, else in `$HOME`.
    /// `board_id` files the PTY under its own board even when that board is in
    /// the background.
    private func spawn(_ s: TerminalSession, _ request: SpawnRequest, on board: Board) {
        // The card is laid out at its world size whether or not its board is
        // mounted, so the PTY starts at the card's grid and not at the view's
        // default frame.
        board.view.card(.term(s.termID))?.layoutSubtreeIfNeeded()
        let grid = TermGrid.spawn(cols: s.view.cols, rows: s.view.rows)
        s.pendingSpawn = nil
        s.sentGrid = grid
        client.spawnTerm(
            termID: s.termID, cols: grid.cols, rows: grid.rows, cwd: request.cwd, cmd: nil,
            boardID: board.boardID, inheritCwdFrom: request.inheritCwdFrom, succeeds: request.succeeds
        )
        // The deadline counts from here (2612.0003 D4), not from the card's
        // creation: a spawn waits for the connection and its board's restore.
        if s.autoResume != nil {
            stepResume(s, .spawnSent(at: Self.resumeClock()))
            scheduleResumeDeadline(s)
        }
    }

    /// ⌘T. The new card is selected, prime and has the keys before the next key
    /// event, and the board pans if the card is not fully on screen.
    func spawnNewTerminal() {
        let board = activeBoard
        // Before its first restore a board is a placeholder the restore rebuilds.
        guard board.didInitialRestore else { return }
        let cards = Array(board.view.cards.values)
        let frame = TermPlacement.newTerminalFrame(
            prime: board.primeTermCard?.worldFrame.rect,
            existing: cards.map(\.worldFrame.rect)
        )
        let z = ZOrder.raised(above: cards.map(\.worldFrame.z))
        let candidates = board.sessionOrder.compactMap { id -> CwdInherit.Candidate? in
            guard let s = board.sessions[id] else { return nil }
            return CwdInherit.Candidate(
                termID: id, prime: id == board.primeTermID, live: s.live,
                dead: board.view.card(.term(id))?.dead ?? false
            )
        }
        let s = addTerminal(
            BootTerminal.mint(), frame: CardFrame(rect: frame, z: z),
            spawn: SpawnRequest(inheritCwdFrom: CwdInherit.source(in: candidates)), on: board
        )
        board.view.select(.term(s.termID))
        setPrime(s.termID)
        spawnPending(on: board)
        board.view.reveal(.term(s.termID))
        persistLayout(for: board)
        refreshSwitcherIfOpen()
    }

    /// A daemon `term_new` (2611.0016): the card goes beside its owner, which
    /// stays prime and keeps the keys, and its shell gets the command. The
    /// answer goes after the spawn and the input, on the same connection, so
    /// the daemon holds the terminal when it reads it.
    func handleTermNew(_ request: TermNewPlan.Request) {
        let board = boards[request.boardID]
        let cards = board?.view.cards.values
        let decision = TermNewPlan.plan(
            request,
            on: TermNewPlan.Board(
                ready: board.map(canSpawn(on:)) ?? false,
                ownerFrame: request.ownerTermID.flatMap { board?.view.card(.term($0))?.worldFrame.rect },
                primeFrame: board?.primeTermCard?.worldFrame.rect,
                existing: cards?.map(\.worldFrame.rect) ?? [],
                zs: cards?.map(\.worldFrame.z) ?? []
            ))
        switch decision {
        case .refuse(let msg):
            client.send(.termNewErr(reqID: request.reqID, msg: msg))
        case .place(let place):
            guard let board else { return }
            let s = addTerminal(
                BootTerminal.mint(), frame: CardFrame(rect: place.frame, z: place.z), spawn: place.spawn, on: board
            )
            board.view.card(.term(s.termID))?.ownerTermID = place.owner.map(CardID.term)
            board.view.recomputeEdges()
            spawnPending(on: board)
            client.send(place.input(termID: s.termID))
            client.send(.termNewOK(reqID: request.reqID, termID: s.termID))
            persistLayout(for: board)
            refreshSwitcherIfOpen()
        }
    }

    /// A fresh shell in the place of the board's last live terminal, which just
    /// went away: same frame and z, a new id, prime.
    private func replaceTerminal(at frame: CardFrame, on board: Board) {
        let s = addTerminal(BootTerminal.mint(), frame: frame, spawn: SpawnRequest(), on: board)
        board.primeTermID = s.termID
        spawnPending(on: board)
    }

    // MARK: - Exit and close

    /// A shell exited (`TermExit.decide`): a failure holds the card open dead,
    /// a clean exit removes it, and the board's last live terminal is replaced.
    /// An exit for a card that is already gone is ignored; the inbox heard of
    /// it before (`feedInbox`).
    func handleExit(termID: String, code: Int?) {
        let board = routeBoard(ofTerm: termID)
        guard let s = board.sessions[termID], let card = board.view.card(.term(termID)) else { return }
        if let title = TermExitToast.title(code: code) {
            rootView.toasts.show(icon: TermExitToast.icon, title: title, bodyLines: [])
        }
        let frame = card.worldFrame
        switch TermExit.decide(code: code, otherLiveTerminals: board.otherLiveTerminals(than: termID)) {
        case .holdOpen:
            s.endedAt = Date()
            s.deadOffer = deadOffer(s, on: board)
            holdOpen(s, on: board)
            board.reassignPrime()
        case .remove:
            removeTerminalCard(termID, on: board)
            board.reassignPrime()
        case .removeAndReplace:
            removeTerminalCard(termID, on: board)
            replaceTerminal(at: frame, on: board)
        }
        termIndex.remove(termID: termID)
        updatePrimacy(on: board)
        persistLayout(for: board)
        refreshSwitcherIfOpen()
    }

    /// The card stays on the board as a dead placeholder: it keeps its label
    /// and its screen, takes no input, and is not persisted unless a restart
    /// took it (`lostToRestart`, 2612.0003 D13). A scrollback wait is left
    /// running, so a reply already in flight, or the deadline, still lands on
    /// the dead card.
    func holdOpen(_ s: TerminalSession, on board: Board) {
        s.live = false
        s.pendingSpawn = nil
        s.procName = nil
        s.bellAt = nil
        s.autoResume = nil
        board.view.card(.term(s.termID))?.setReport(nil)
        board.view.card(.term(s.termID))?.setExited()
        refreshOffer(s, on: board)
        board.view.signalsChanged()
        refreshOwnerChips(on: board)
    }

    /// Takes a terminal card off `board`, releasing its held output and any
    /// scrollback wait. Nothing is sent to the daemon. Keyboard focus is not
    /// handed to another terminal: if the card held it, the board takes it.
    private func removeTerminalCard(_ termID: String, on board: Board) {
        scrollback.unmount(termID)
        let isActive = board === activeBoard
        if isActive, focusedCardID == .term(termID) { focusedCardID = nil }
        let heldFocus = isActive && board.sessions[termID].map { window?.firstResponder === $0.view } == true
        board.sessions[termID] = nil
        board.sessionOrder.removeAll { $0 == termID }
        termIndex.remove(termID: termID)
        board.view.removeCard(id: .term(termID))
        board.view.signalsChanged()
        refreshOwnerChips(on: board)
        if inbox.removeTerm(termID: termID) { inboxChanged([termID]) }
        if heldFocus { window?.makeFirstResponder(rootView.board) }
    }

    /// ⌘W on a terminal card (`FocusedClose.decide`). The card goes at once, so
    /// the exit the daemon reports for the SIGHUP finds no card and is ignored,
    /// and the inbox, which forgot the terminal with its card, lists nothing.
    /// A dead card's close is sent too: the daemon deletes its record
    /// (2611.0011, D12).
    func closeTerminal(_ termID: String, replace: Bool) {
        let board = activeBoard
        guard let card = board.view.card(.term(termID)) else { return }
        let frame = card.worldFrame
        client.termClose(termID: termID)
        removeTerminalCard(termID, on: board)
        if replace {
            replaceTerminal(at: frame, on: board)
        } else {
            board.reassignPrime()
        }
        updatePrimacy(on: board)
        persistLayout(for: board)
        refreshSwitcherIfOpen()
    }

    // MARK: - Connection

    /// The daemon connection dropped. Cards are left as they are — the next
    /// restore reconciles them — but no scrollback request will be answered now.
    /// Every report chip goes, on every board: the restore after the reconnect
    /// brings the shown board's reports back, so none is left stale.
    func terminalsLostConnection() {
        scrollback.socketLost()
        daemonSession = DaemonSession()
        for board in boards.values {
            for termID in board.sessions.keys {
                board.view.card(.term(termID))?.setReport(nil)
            }
            board.view.signalsChanged()
        }
        if inbox.lostConnection() { inboxChanged() }
    }

    // MARK: - Label, bell

    /// `term_proc`: the foreground process name becomes the label.
    func handleTermProc(termID: String, name: String) {
        let board = routeBoard(ofTerm: termID)
        guard let s = board.sessions[termID] else { return }
        s.procName = name
        setLabel(TermLabel.afterProc(name), of: s, on: board)
    }

    /// A program set its OSC 0/1/2 title.
    func handleTermTitle(termID: String, title: String?) {
        guard let (s, board) = anySession(termID) else { return }
        setLabel(TermLabel.afterTitle(title, current: s.label), of: s, on: board)
    }

    private func setLabel(_ label: String, of s: TerminalSession, on board: Board) {
        guard label != s.label else { return }
        s.label = label
        board.view.card(.term(s.termID))?.setTermLabel(label)
        board.view.signalsChanged()
        refreshOwnerChips(on: board)
        refreshSwitcherIfOpen()
    }

    /// `term_report`: the terminal's current report, or nil for none. A frame
    /// for a terminal with no card, or a dead one, puts no chip; the inbox
    /// took it before (`feedInbox`).
    func handleTermReport(_ frame: TermReportFrame) {
        let termID = frame.termID
        guard let (_, board) = anySession(termID),
            let card = board.view.card(.term(termID)), !card.dead
        else { return }
        card.setReport(frame.report)
        board.view.signalsChanged()
    }

    /// `bell`: light the card amber and note when.
    func handleBell(termID: String) {
        let board = routeBoard(ofTerm: termID)
        guard let s = board.sessions[termID], let card = board.view.card(.term(termID)), !card.dead else { return }
        s.bellAt = Date()
        card.setBell(true)
        board.view.signalsChanged()
        refreshSwitcherIfOpen()
    }

    /// The user touched the terminal — sent it input, pressed its card, or
    /// jumped to it: its inbox bell and exit rows are read, and a lit bell
    /// goes out.
    func clearBell(termID: String) {
        touchInbox(termID: termID)
        guard let (s, board) = anySession(termID),
            let card = board.view.card(.term(termID)), card.bellActive
        else { return }
        s.bellAt = nil
        card.setBell(false)
        board.view.signalsChanged()
        refreshSwitcherIfOpen()
    }

    // MARK: - Offscreen hints

    /// The active board's signalling terminals, in card order, the order
    /// that settles which of two equal signals ⏎ flies to.
    func signalHints() -> [OffscreenHintLayout.Hint] {
        let board = activeBoard
        return board.sessionOrder.compactMap { termID in
            guard let s = board.sessions[termID], let card = board.view.card(.term(termID)),
                let signal = card.signal(exitUnread: inbox.exitUnread(termID: termID))
            else { return nil }
            return OffscreenHintLayout.Hint(
                cardID: termID,
                centerView: board.view.worldToView(
                    CGPoint(x: card.worldFrame.rect.midX, y: card.worldFrame.rect.midY)
                ),
                signal: signal,
                label: OffscreenHintLayout.pillLabel(
                    signal: signal, name: s.label, hhmm: hhmm(s.bellAt ?? Date()), quote: card.report?.quote
                ),
                z: card.worldFrame.z,
                signalAt: OffscreenHintLayout.signalAt(
                    signal,
                    reportAtMs: card.report?.atMs,
                    bellAtMs: s.bellAt.map(WallClock.ms),
                    exitAtMs: inbox.item(Inbox.ItemID(termID: termID, family: .exit))?.atMs
                )
            )
        }
    }

    private func hhmm(_ date: Date) -> String {
        Self.hhmmFormatter.string(from: date)
    }
}
