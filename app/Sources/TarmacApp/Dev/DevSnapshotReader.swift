#if DEBUG
    import AppKit
    import TarmacKit
    import TarmacTerm

    /// Reads the facts `tarmac dev snapshot` reports off the live views. Every
    /// decision about them is `DevSnapshot`'s; this only measures.
    @MainActor
    struct DevSnapshotReader {
        let controller: AppController
        let quitGuard: QuitGuardController?

        private var board: BoardView { controller.activeBoard.view }

        /// The active board's cards, in the order they are reported.
        var cards: [CardView] {
            DevSnapshot.cardOrder(
                terminals: controller.activeBoard.sessionOrder,
                listedDocs: controller.store.docs.map(\.path),
                onBoard: Set(board.cards.keys.map(\.wireRef))
            ).compactMap { board.card(CardID($0)) }
        }

        /// Where the root view's origin — its top-left: it is flipped — lies on
        /// the display. The primary screen is the one Cocoa's screen coordinates
        /// are measured from, which is not always the one the window is on.
        private var contentOrigin: CGPoint? {
            guard let window = controller.window, let primary = NSScreen.screens.first else { return nil }
            let root = controller.rootView
            return DevSnapshot.displayPoint(
                cocoa: window.convertPoint(toScreen: root.convert(root.bounds.origin, to: nil)),
                primaryScreenHeight: primary.frame.height
            )
        }

        func snapshot() -> JSONValue {
            DevSnapshot.build(
                DevSnapshot.Input(
                    boardID: controller.activeBoardID,
                    visibility: DevSnapshot.Visibility(
                        windowVisible: controller.window?.isVisible ?? false,
                        miniaturized: controller.window?.isMiniaturized ?? false
                    ),
                    viewport: DevSnapshot.Viewport(
                        zoom: board.viewport.zoom, center: board.viewport.center
                    ),
                    viewRect: controller.rootView.convert(board.bounds, from: board),
                    contentOrigin: contentOrigin,
                    cards: cards.map(fact),
                    selectedCard: board.selectedID?.wireID,
                    borrowedCard: controller.borrow.id?.wireID,
                    keyboardFocus: keyboardFocus,
                    quitGuard: quitGuard?.facts,
                    fonts: fonts,
                    theme: DevSnapshot.Theme(
                        choice: controller.theme.choice, inEffect: controller.theme.inEffect.variant,
                        name: controller.theme.inEffect.id, folder: controller.theme.folder,
                        available: controller.theme.library.all.map(\.id),
                        refused: controller.theme.library.refused.map(\.detail),
                        findings: ThemeBrowser.contrastDetail(controller.theme.inEffect.palette)
                    ),
                    restoreCard: controller.restoreCard,
                    inbox: DevSnapshot.InboxFacts(
                        open: controller.inboxOpen, unread: controller.inbox.unreadCount,
                        filter: controller.inboxState.filter, selected: controller.inboxState.selected,
                        items: controller.inbox.items(controller.inboxState.filter)
                    ),
                    hints: controller.rootView.placedHints.map {
                        DevSnapshot.Hint(card: $0.cardID, signal: $0.signal, edge: $0.edge)
                    },
                    toasts: controller.rootView.toasts.titles
                ))
        }

        /// What the roles resolve to now, read the way the views read them.
        private var fonts: DevSnapshot.Fonts {
            DevSnapshot.Fonts(
                saved: controller.fonts.saved,
                terminalFace: TerminalFace.name(family: Theme.fontFamilies[.terminal]),
                terminalSize: Theme.terminalFontSize,
                interfaceFace: Theme.mono(10.5).fontName,
                documentCSS: FontCSS.document(Theme.fontFamilies[.document]),
                documentSize: Theme.proseFontSize
            )
        }

        var routingContext: DevRouting.Context {
            DevRouting.Context(
                cards: cards.map { card in
                    DevRouting.Card(
                        id: card.id.wireID, kind: card.id.wireRef.kind, frame: card.worldFrame.rect,
                        controls: controls(of: card)
                    )
                },
                keyboardFocusCard: keyboardFocus.card,
                borrowedCard: controller.borrow.id?.wireID,
                zoom: board.viewport.zoom,
                center: board.viewport.center,
                viewSize: board.bounds.size,
                activeBoardID: controller.activeBoardID,
                boardIDs: controller.boardMetas.map(\.boardID),
                restoreCard: controller.restoreCard?.choices.map(\.action)
            )
        }

        /// The `click` controls a card shows, from the models that draw them.
        private func controls(of card: CardView) -> [DevClick.Control] {
            guard case .term(let termID) = card.id, let (s, board) = controller.anySession(termID) else { return [] }
            return DevClick.present(panel: panel(s, on: board), chip: chip(s, card: card))
        }

        private func panel(_ s: TerminalSession, on board: Board) -> ResumePanel.Model? {
            s.resumeOffer.map { ResumePanel.model(offer: $0, prime: controller.isPrime(s, on: board)) }
        }

        private func chip(_ s: TerminalSession, card: CardView) -> ResumeHeaderChip.Model? {
            ResumeHeaderChip.model(cmd: s.recordedResume, dead: card.dead)
        }

        /// Keyboard focus is the first responder's whether or not the window is
        /// key, as `activeElement` is the document's. While the switcher, the
        /// restore card or the inbox holds the keys, it is that overlay, with the
        /// card it hands them back to.
        var keyboardFocus: DevSnapshot.KeyboardFocus {
            let responder = controller.window?.firstResponder
            let holding = responder as? KeyHoldingView
            let root = controller.rootView
            let overlay: DevSnapshot.Overlay? =
                switch holding {
                case root.boardSwitcher?: .switcher
                case root.restoreCard?: .restoreCard
                case root.inboxPanel?: .inbox
                default: nil
                }
            return DevSnapshot.KeyboardFocus(
                responder: holder(of: responder), overlay: overlay, overlayOwner: holder(of: holding?.keysOwner)
            )
        }

        /// The card whose view is, or contains, `responder`.
        private func holder(of responder: NSResponder?) -> DevSnapshot.KeyHolder? {
            guard let view = responder as? NSView else { return nil }
            for (termID, session) in controller.sessions where view.isDescendant(of: session.view) {
                return .terminal(card: termID, hasSelection: session.view.hasSelection)
            }
            for card in board.cards.values {
                guard case .doc(let path) = card.id else { continue }
                // An HTML card's console can hold a selection, and so the keys,
                // without its document having them.
                let holds = card.htmlBody.map { $0.documentHoldsKeys(view) } ?? view.isDescendant(of: card)
                if holds { return .doc(path: path.string) }
            }
            return nil
        }

        private func fact(_ card: CardView) -> DevSnapshot.Card {
            DevSnapshot.Card(
                id: card.id.wireID,
                content: content(of: card),
                frame: card.worldFrame.rect,
                screenRect: card.superview.map { controller.rootView.convert(card.frame, from: $0) },
                scroll: card.scrollFacts(in: controller.rootView)
            )
        }

        private func content(of card: CardView) -> DevSnapshot.Card.Content {
            guard case .term(let termID) = card.id else {
                return .doc(culled: card.isHidden, loads: card.docBody?.loads ?? 0)
            }
            // The board whose view holds the card: its session and its prime.
            let board = controller.boards.values.first { $0.view.card(card.id) === card } ?? controller.activeBoard
            let session = board.sessions[termID]
            let view = session?.view
            return .term(
                DevSnapshot.Terminal(
                    live: session?.live ?? false,
                    dead: card.dead,
                    cols: view?.cols ?? 0,
                    rows: view?.rows ?? 0,
                    proc: session?.procName,
                    selection: view?.selectedText,
                    scrollbackTail: view?.engine.tail(lines: DevSnapshot.scrollbackTailLines) ?? "",
                    cursorRow: view?.engine.cursorRow ?? 0,
                    resume: session.flatMap { s in
                        s.resumeOffer.map { DevSnapshot.Resume(offer: $0, prime: controller.isPrime(s, on: board)) }
                    },
                    reopen: card.dead && session?.deadOffer != nil,
                    resumeChip: session.flatMap { chip($0, card: card)?.toolTip }
                ))
        }
    }

    extension CardID {
        init(_ ref: DevSnapshot.CardRef) {
            switch ref.kind {
            case .term: self = .term(ref.id)
            case .doc: self = .doc(DocPath(ref.id))
            }
        }

        /// The card as the driver's callers address it.
        var wireRef: DevSnapshot.CardRef {
            switch self {
            case .term(let termID): DevSnapshot.CardRef(kind: .term, id: termID)
            case .doc(let path): DevSnapshot.CardRef(kind: .doc, id: path.string)
            }
        }

        var wireID: String { wireRef.id }
    }
#endif
