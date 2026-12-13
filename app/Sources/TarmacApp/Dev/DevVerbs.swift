#if DEBUG
    import AppKit
    import TarmacKit
    import TarmacTerm

    /// Answers one QA-driver request (parity rows Q8–Q21). Which verb acts on what,
    /// and every refusal, is `DevRouting`'s; each verb here only carries out its
    /// route and reads back what it observed.
    ///
    /// Where a verb can inject real input it does, so a scenario exercises the
    /// paths a user does: key strokes, and presses that hit-test to their target,
    /// go through the application's event path. The rest reach the app another
    /// way, and each says so where it does it:
    ///   - `zoom` goes through the board's own viewport commit;
    ///   - `pan` goes through the board's own pan, not a wheel event;
    ///   - a press on a target the hit test cannot reach, and a press where a
    ///     click is unsafe — a markdown doc, a borrowed HTML card, a culled
    ///     terminal — is delivered around the event path (`DevInput.deliver`);
    ///   - `type` commits text straight to the terminal, as an input method does;
    ///   - `key contextmenu` asks the terminal for its menu instead of popping it;
    ///   - `focus` on a doc moves first responder itself — to the board for a
    ///     markdown card, to the document for an HTML card already borrowed.
    @MainActor
    final class DevVerbs {
        let controller: AppController
        let quitGuard: QuitGuardController
        let window: NSWindow
        /// Where the last `focus` pressed each terminal, in that terminal's own
        /// coordinates: the next press keeps clear of it (`DevPointer.press`).
        private var lastPress: [String: CGPoint] = [:]

        init(controller: AppController, quitGuard: QuitGuardController, window: NSWindow) {
            self.controller = controller
            self.quitGuard = quitGuard
            self.window = window
        }

        var input: DevInput {
            DevInput(window: window) { [controller] target in controller.handlePress(on: target) }
        }

        private var reader: DevSnapshotReader { DevSnapshotReader(controller: controller, quitGuard: quitGuard) }
        private var board: BoardView { controller.activeBoard.view }

        func answer(_ request: DevRequest) async -> DevReply {
            // A board that is being switched away from is out of the window for a
            // moment; a snapshot's wait polls through it (`DevSnapshotWait`).
            let isSnapshot: Bool
            if case .snapshot = request { isSnapshot = true } else { isSnapshot = false }
            guard isSnapshot || boardOnScreen else { return DevSnapshotWait.noBoard.reply }
            let reply: DevReply
            do {
                reply = try await run(DevRouting.route(request, in: reader.routingContext))
            } catch let error as DevError {
                reply = error.reply
            } catch {
                reply = DevError(.driverThrew, "\(error)").reply
            }
            log(request, reply)
            return reply
        }

        /// The scenario suite reads a few fields off a reply and drops the rest,
        /// so what each verb did — which way a press was delivered, whether the
        /// app was activated — is also left in the app's own output. A snapshot is
        /// a read, and large.
        private func log(_ request: DevRequest, _ reply: DevReply) {
            if case .snapshot = request { return }
            Log.stderr("dev \(request) -> \(reply.body)")
        }

        private func run(_ route: DevRouting.Route) async throws -> DevReply {
            switch route {
            case .refused(let error):
                throw error
            case .snapshot(let until, let timeoutMs):
                return try await snapshot(until: until, timeoutMs: timeoutMs)
            case .press(let combo, let holdMs, let ageMs, let busyMs, let repeats):
                return ok(try await press(combo: combo, holdMs: holdMs, ageMs: ageMs, busyMs: busyMs, repeats: repeats))
            case .zoom(let z):
                return ok(await zoom(to: z))
            case .pan(let travel):
                return ok(await pan(by: travel))
            case .focusBoard:
                return ok(try await focusBoard())
            case .focusTerminal(let card, let takesKeys):
                return ok(try await focus(onTerminal: card, takesKeys: takesKeys))
            case .focusMarkdown(let card):
                return ok(try await focus(onMarkdown: card))
            case .focusHTML(let card, let borrow):
                return ok(try await focus(onHTML: card, borrow: borrow))
            case .resize(let card, let from, let to, let takesKeys, let handle):
                return ok(
                    try await resize(try cardView(card), from: from, to: to, takesKeys: takesKeys, handle: handle))
            case .type(let card, let text):
                return ok(try await type(text, into: try terminal(card)))
            case .key(_, let combo, let stroke):
                return ok(try await key(combo, stroke))
            case .contextMenu(let card):
                return ok(try await contextMenu(in: try terminal(card), card: card))
            case .activeBoard(let id):
                return try await arrive(.board(id))
            case .switchBoard(let id):
                controller.performSwitch(to: id)
                return try await arrive(.board(id))
            case .createBoard(let from):
                controller.createBoard()
                return try await arrive(.otherThan(from))
            case .click(let card, let control):
                return ok(try await click(control, of: card))
            }
        }

        private func ok(_ body: JSONValue) -> DevReply {
            DevReply(ok: true, body: body.jsonString)
        }

        // MARK: - snapshot

        private func snapshot(until: String?, timeoutMs: Int?) async throws -> DevReply {
            let wait = try DevSnapshotWait(until: until, timeoutMs: timeoutMs)
            return try await poll { started in
                wait.step(snapshot: boardOnScreen ? reader.snapshot() : nil, elapsedMs: Int(Uptime.nowMs - started))
            }
        }

        private var boardOnScreen: Bool { board.window === window }

        // MARK: - board

        /// The switch is asynchronous: the daemon answers, then the app mounts the
        /// board. `switching` is what stays true until that is done.
        private func arrive(_ goal: DevBoardWait.Goal) async throws -> DevReply {
            let wait = DevBoardWait(goal: goal)
            return try await poll { started in
                wait.step(
                    activeBoardID: controller.activeBoardID, switching: controller.switching,
                    elapsedMs: Int(Uptime.nowMs - started)
                )
            }
        }

        /// Steps a wait every `pollMs` until it replies. A step is given the time
        /// the wait started, so it reads the app's state before the clock.
        private func poll(_ step: (_ startedMs: UInt64) -> DevSnapshotWait.Step) async throws -> DevReply {
            let started = Uptime.nowMs
            while true {
                switch step(started) {
                case .reply(let reply): return reply
                case .pollAgain: try await Task.sleep(for: .milliseconds(DevSnapshotWait.pollMs))
                }
            }
        }

        // MARK: - zoom

        private func zoom(to z: Double) async -> JSONValue {
            var viewport = board.viewport
            viewport.zoom = z
            board.setViewport(viewport, commit: true)
            await input.settle()
            return DevSnapshot.zoomReply(observed: board.viewport.zoom)
        }

        // MARK: - pan

        private func pan(by travel: CGVector) async -> JSONValue {
            board.pan(by: travel)
            await input.settle()
            return DevSnapshot.panReply(
                observed: DevSnapshot.Viewport(zoom: board.viewport.zoom, center: board.viewport.center))
        }

        // MARK: - focus

        private func focusBoard() async throws -> JSONValue {
            let activated = try await input.takeKey()
            let board = self.board
            let press = DevPointer.boardPress(
                among: input.candidates(on: board, where: { $0 === board }), cards: board.cards.values.map(\.frame)
            )
            try input.click(at: press.point, on: board, by: press.delivery)
            return await focusReply(DevInjection(activated: activated, delivery: press.delivery))
        }

        private func focus(onTerminal termID: String, takesKeys: Bool) async throws -> JSONValue {
            let activated = try await input.takeKey()
            let view = try terminal(termID)
            lastPress = lastPress.filter { controller.sessions[$0.key] != nil }
            guard takesKeys else {
                let press = DevPointer.contentPress(in: view.bounds)
                try leavingKeys { try input.click(at: press.point, on: view, by: press.delivery) }
                return await focusReply(DevInjection(activated: activated, delivery: press.delivery))
            }
            let candidates = input.candidates(on: view, where: { $0 === view }, onLink: view.hasLink(at:))
            let cell = view.cellRect(col: 0, row: 0)?.size ?? .zero
            let press = DevPointer.press(among: candidates, last: lastPress[termID], cell: cell)
            if press.delivery != .handling { lastPress[termID] = press.point }
            try input.click(at: press.point, on: view, by: press.delivery)
            return await focusReply(DevInjection(activated: activated, delivery: press.delivery))
        }

        /// A press on a culled card. The card is hidden; the app's press handling
        /// still selects it and, for a terminal, hands its view the keys in passing.
        /// A hidden view is no place for them, so they go back where they were, or
        /// to the board if that was a hidden view too.
        private func leavingKeys(_ press: () throws -> Void) rethrows {
            let keys = window.firstResponder
            try press()
            let hidden = (keys as? NSView)?.isHiddenOrHasHiddenAncestor ?? false
            window.makeFirstResponder(hidden ? board : keys)
        }

        /// A markdown card's own press leaves the keys where they were, so its
        /// route also takes them off the terminal — the board is what holds them
        /// when no card does.
        private func focus(onMarkdown path: String) async throws -> JSONValue {
            let activated = try await input.takeKey()
            let body = try docBody(path)
            let press = DevPointer.contentPress(in: body.bounds)
            try input.click(at: press.point, on: body, by: press.delivery)
            window.makeFirstResponder(board)
            return await focusReply(DevInjection(activated: activated, delivery: press.delivery))
        }

        /// Borrowing is the double-click on the card's shield, which also hands the
        /// document the keys. A card already borrowed has no shield left: a click
        /// would land in the user's document, so it gets the press handling and the
        /// keys are given to the document directly.
        private func focus(onHTML path: String, borrow: Bool) async throws -> JSONValue {
            let activated = try await input.takeKey()
            guard let html = try docBody(path) as? HTMLCardView else {
                throw DevError(.driverThrew, "\(path) is not an HTML card")
            }
            guard borrow else {
                let press = DevPointer.contentPress(in: html.bounds)
                try input.click(at: press.point, on: html, by: press.delivery)
                html.focusDocument()
                return await focusReply(DevInjection(activated: activated, delivery: press.delivery))
            }
            let shield = html.shield
            let press = DevPointer.press(among: input.candidates(on: shield, where: { $0 === shield }))
            try input.click(at: press.point, on: shield, by: press.delivery, count: 2)
            return await focusReply(DevInjection(activated: activated, delivery: press.delivery))
        }

        private func docBody(_ path: String) throws -> any DocCardBody {
            guard let body = board.card(.doc(DocPath(path)))?.docBody else {
                throw DevError(.driverThrew, "no document behind \(path)")
            }
            return body
        }

        private func focusReply(_ injection: DevInjection) async -> JSONValue {
            await input.settle()
            return injection.annotate(
                DevSnapshot.focusReply(selectedCard: board.selectedID?.wireID, keyboardFocus: reader.keyboardFocus)
            )
        }

        // MARK: - click

        /// A down and an up on the control, through the window where a point
        /// reaches it, else on the control itself (2611.0015 D16). Each control
        /// acts on its release, with no tracking loop, so both deliveries fire it.
        private func click(_ control: DevClick.Control, of card: String?) async throws -> JSONValue {
            let activated = try await input.takeKey()
            let view = try controlView(control, of: card)
            let overlay = controller.rootView.restoreCard
            let points =
                control == .veil
                ? DevClick.veilPoints(in: overlay.bounds, card: overlay.cardFrame)
                : DevTargetPoints.candidates(in: view.bounds)
            let candidates = points.map { point in
                DevPointer.Candidate(point: point, reachable: input.hitView(at: view.convert(point, to: nil)) === view)
            }
            let press = DevPointer.controlPress(among: candidates)
            try input.click(at: press.point, on: view, by: press.delivery)
            await input.settle()
            return DevInjection(activated: activated, delivery: press.delivery).annotate(
                DevClick.reply(
                    card: card, control: control, selectedCard: board.selectedID?.wireID,
                    keyboardFocus: reader.keyboardFocus
                ))
        }

        private func controlView(_ control: DevClick.Control, of card: String?) throws -> NSView {
            let overlay = controller.rootView.restoreCard
            let view: NSView? =
                switch control {
                case .panel(let choice): board.card(.term(card ?? ""))?.offerStrip?.button(choice)
                case .resumeChip: board.card(.term(card ?? ""))?.header.resumeChip
                case .restore(let action): overlay.button(action)
                case .veil: overlay
                }
            guard let view, !view.isHiddenOrHasHiddenAncestor else {
                throw DevError(.driverThrew, "\(control.rawValue) left the screen mid-verb")
            }
            return view
        }

        // MARK: - resize

        private func resize(
            _ card: CardView, from: CGSize, to: CGSize, takesKeys: Bool, handle: CardResize.Handle
        ) async throws -> JSONValue {
            guard let press = DevResizeGrip.pressPoint(handle, of: card.frame, hasClose: card.hasCloseButton) else {
                throw DevError(.badRequest, "the card has no \(DevResizeGrip.name(of: handle)) handle")
            }
            let activated = try await input.takeKey()
            guard let cards = card.superview, let grip = card.subviews.lazy.compactMap({ $0 as? CardResizeGrip }).first
            else { throw DevError(.driverThrew, "the card has no resize handle to drag") }
            let delta = DevResizeGrip.delta(from: from, to: to, zoom: board.viewport.zoom, handle: handle)
            let events = try DevResizeGrip.drag(at: press, by: delta).map { step in
                try input.mouse(step.phase.eventType, at: cards.convert(step.location, to: nil))
            }
            let delivery = DevPointer.Delivery(
                reachable: events.first.map { input.hitView(at: $0.locationInWindow) === grip } ?? false
            )
            if takesKeys {
                input.deliver(events, to: grip, by: delivery)
            } else {
                leavingKeys { input.deliver(events, to: grip, by: delivery) }
            }
            await input.settle()
            return DevInjection(activated: activated, delivery: delivery).annotate(
                DevResizeGrip.reply(from: from, to: card.worldFrame.rect.size, delta: delta, handle: handle)
            )
        }

        // MARK: - type and key

        private func type(_ text: String, into view: TerminalView) async throws -> JSONValue {
            let plan = DevTypePlan.plan(text: text, kittyFlags: view.engine.kittyKeyboardFlags)
            let activated = plan.pressesKeys ? try await input.takeKey() : false
            var inserted: [Bool] = []
            for step in plan.steps {
                switch step {
                case .insert(_, let char): inserted.append(insert(char, into: view))
                case .key(_, _, let stroke): try input.press(stroke)
                case .drop: break
                }
            }
            await input.settle()
            return DevInjection(activated: activated).annotate(DevTypePlan.summary(of: plan, inserted: inserted))
        }

        /// Commits `char` the way an input method does, and says whether the view
        /// sent anything for it: an insertion that leaves no bytes for the PTY is a
        /// dropped character.
        private func insert(_ char: String, into view: TerminalView) -> Bool {
            let forward = view.onInput
            var sent = false
            view.onInput = { bytes, source in
                sent = true
                forward?(bytes, source)
            }
            defer { view.onInput = forward }
            view.insertText(char, replacementRange: NSRange(location: NSNotFound, length: 0))
            return sent
        }

        private func key(_ combo: String, _ stroke: DevKeyStroke) async throws -> JSONValue {
            let activated = try await input.takeKey()
            try input.press(stroke)
            await input.settle()
            return DevInjection(activated: activated).annotate(
                DevKeyCombo.reply(combo: combo, events: DevKeyCombo.strokeEvents)
            )
        }

        /// The right-click's own work — selecting the word under it — is done by
        /// `menu(for:)`, which is asked directly: sent as an event, the menu it
        /// returns would be popped up and tracked modally, and nothing could answer.
        /// Asked directly it needs no key window, so the app is not activated.
        private func contextMenu(in view: TerminalView, card: String) async throws -> JSONValue {
            guard let cell = DevCellPoint.lastWrittenCell(in: view.viewportCells()),
                let rect = view.cellRect(col: cell.col, row: cell.row)
            else { throw DevCellPoint.emptyBuffer(card: card) }
            let point = view.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            guard view.menu(for: try input.mouse(.rightMouseDown, at: point)) != nil else {
                throw DevCellPoint.mouseTracked(card: card)
            }
            await input.settle()
            return DevInjection(activated: false).annotate(
                DevKeyCombo.reply(combo: DevKeyCombo.contextMenu, events: DevKeyCombo.contextMenuEvents)
            )
        }

        // MARK: - targets

        private func cardView(_ id: String) throws -> CardView {
            guard let card = DevCardLookup.card(id, in: board.cards.values, wireID: \.id.wireID) else {
                throw DevError(.driverThrew, "card \(id) left the board mid-verb")
            }
            return card
        }

        private func terminal(_ termID: String) throws -> TerminalView {
            guard let view = controller.sessions[termID]?.view else {
                throw DevError(.driverThrew, "no terminal behind \(termID)")
            }
            return view
        }
    }

    extension DevResizeGrip.Phase {
        fileprivate var eventType: NSEvent.EventType {
            switch self {
            case .press: .leftMouseDown
            case .drag: .leftMouseDragged
            case .release: .leftMouseUp
            }
        }
    }
#endif
