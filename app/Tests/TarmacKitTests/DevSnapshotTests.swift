import CoreGraphics
import XCTest

@testable import TarmacKit

/// The QA driver's snapshot (spec 2609.0015, #166; guard facts and `borrowed`
/// from 2609.0018): the app's live UI state as the JSON tree that is both sent
/// and evaluated by `--until`.
final class DevSnapshotTests: XCTestCase {
    private typealias Input = DevSnapshot.Input
    private typealias Card = DevSnapshot.Card
    private typealias Terminal = DevSnapshot.Terminal
    private typealias Guard = DevSnapshot.QuitGuard

    private let view = CGRect(x: 24, y: 40, width: 1000, height: 700)

    private func terminal(
        live: Bool = true, dead: Bool = false, proc: String? = "zsh", selection: String? = nil, tail: String = "hi",
        cursorRow: Int = 57
    ) -> Terminal {
        Terminal(
            live: live, dead: dead, cols: 80, rows: 24, proc: proc, selection: selection, scrollbackTail: tail,
            cursorRow: cursorRow
        )
    }

    private func terminal(offerAfter events: [ResumeOffer.Event]) throws -> Terminal {
        var t = terminal()
        t.resume = DevSnapshot.Resume(offer: try ResumeOffer.fixture(after: events), prime: true)
        return t
    }

    private func term(_ terminal: Terminal? = nil, screenRect: CGRect? = nil, scroll: DevSnapshot.Scroll? = nil) -> Card
    {
        Card(
            id: "t-1", content: .term(terminal ?? self.terminal()),
            frame: CGRect(x: 10, y: 20, width: 400, height: 300), screenRect: screenRect, scroll: scroll
        )
    }

    private func doc(
        _ id: String = "/Users/e/a.b.md", culled: Bool = false, loads: Int = 1, scroll: DevSnapshot.Scroll? = nil
    ) -> Card {
        Card(
            id: id, content: .doc(culled: culled, loads: loads), frame: CGRect(x: 500, y: 20, width: 300, height: 200),
            screenRect: nil,
            scroll: scroll)
    }

    private func scroll(laidOut: Bool = true, alpha: CGFloat = 1, thumb: CGRect? = nil) throws -> DevSnapshot.Scroll {
        DevSnapshot.Scroll(
            metrics: try XCTUnwrap(ScrollMetrics(offset: 30, visible: 100, total: 400)),
            laidOut: laidOut, alpha: alpha, thumb: thumb
        )
    }

    private func input(
        cards: [Card]? = nil,
        visibility: DevSnapshot.Visibility = .visible,
        viewport: DevSnapshot.Viewport = DevSnapshot.Viewport(zoom: 1, center: CGPoint(x: 500, y: 350)),
        selectedCard: String? = nil,
        borrowedCard: String? = nil,
        keyboardFocus: DevSnapshot.KeyboardFocus = .none,
        quitGuard: Guard? = nil,
        contentOrigin: CGPoint? = nil,
        fonts: DevSnapshot.Fonts? = nil,
        theme: DevSnapshot.Theme? = nil,
        restoreCard: RestoreCard? = nil,
        inbox: DevSnapshot.InboxFacts = DevSnapshot.InboxFacts(),
        hints: [DevSnapshot.Hint] = [],
        toasts: [String] = []
    ) -> Input {
        Input(
            boardID: "board-0",
            visibility: visibility,
            viewport: viewport,
            viewRect: view,
            contentOrigin: contentOrigin,
            cards: cards ?? [term(), doc()],
            selectedCard: selectedCard,
            borrowedCard: borrowedCard,
            keyboardFocus: keyboardFocus,
            quitGuard: quitGuard,
            fonts: fonts
                ?? DevSnapshot.Fonts(
                    saved: [:], terminalFace: "SystemMono-Regular", terminalSize: 16,
                    interfaceFace: "SystemMono-Regular", documentCSS: "system-ui", documentSize: 14
                ),
            theme: theme ?? DevSnapshot.Theme(choice: .standard, inEffect: .dark, name: "breeze-dark"),
            restoreCard: restoreCard,
            inbox: inbox,
            hints: hints,
            toasts: toasts
        )
    }

    private func fields(_ value: JSONValue?, file: StaticString = #filePath, line: UInt = #line) -> [String: JSONValue]
    {
        guard case .object(let fields)? = value else {
            XCTFail("not an object: \(String(describing: value))", file: file, line: line)
            return [:]
        }
        return fields
    }

    private func cards(_ snapshot: JSONValue, file: StaticString = #filePath, line: UInt = #line) -> [[String:
        JSONValue]]
    {
        guard case .array(let cards)? = fields(snapshot)["cards"] else {
            XCTFail("no cards array", file: file, line: line)
            return []
        }
        return cards.map { fields($0) }
    }

    private func card(_ snapshot: JSONValue, _ id: String) -> [String: JSONValue] {
        cards(snapshot).first { $0["id"] == .string(id) } ?? [:]
    }

    // MARK: - "Snapshot builder returns exact key names" shape

    /// "Snapshot builder returns exact key names".
    func testS1TheSnapshotCarriesExactlyTheDocumentedTopLevelKeys() {
        let snapshot = fields(DevSnapshot.build(input()))
        XCTAssertEqual(
            snapshot.keys.sorted(),
            [
                "active_element", "board_id", "cards", "content_origin", "focused_card", "fonts", "hints", "inbox",
                "quit_guard", "restore_card", "theme", "toasts", "v", "viewport", "visibility",
            ]
        )
        XCTAssertEqual(snapshot["v"], 1)
        XCTAssertEqual(snapshot["board_id"], "board-0")
        XCTAssertEqual(
            snapshot["viewport"],
            ["zoom": 1, "cx": 500, "cy": 350, "view_rect": ["x": 24, "y": 40, "w": 1000, "h": 700]]
        )
    }

    // MARK: - content_origin (2610.0002 "Display point flips Cocoa coordinates")

    /// "Display point flips Cocoa coordinates".
    /// Cocoa's screen points have their origin at the primary screen's
    /// bottom-left; a display point is measured from its top-left. Nothing is
    /// clamped: a screen above and left of the primary one is negative in both.
    func testACocoaScreenPointBecomesADisplayPoint() {
        XCTAssertEqual(
            DevSnapshot.displayPoint(cocoa: CGPoint(x: 730, y: 1218), primaryScreenHeight: 1440),
            CGPoint(x: 730, y: 222)
        )
        XCTAssertEqual(
            DevSnapshot.displayPoint(cocoa: CGPoint(x: -500, y: 1600), primaryScreenHeight: 1440),
            CGPoint(x: -500, y: -160)
        )
    }

    /// "Display point flips Cocoa coordinates".
    func testTheSnapshotSaysWhereItsContentCoordinatesStartOnTheDisplay() {
        let shown = fields(DevSnapshot.build(input(contentOrigin: CGPoint(x: 730, y: 222))))
        XCTAssertEqual(shown["content_origin"], ["x": 730, "y": 222])

        let windowless = fields(DevSnapshot.build(input()))
        XCTAssertEqual(windowless["content_origin"], .null)
    }

    /// "Snapshot builder returns exact key names".
    /// The board's own viewport, away from the defaults: `smoke.mjs` waits on
    /// `viewport.zoom` after every `zoom`.
    func testTheViewportIsTheOneSupplied() {
        let viewport = DevSnapshot.Viewport(zoom: 1.7, center: CGPoint(x: 12, y: -34))
        XCTAssertEqual(
            fields(DevSnapshot.build(input(viewport: viewport)))["viewport"],
            ["zoom": 1.7, "cx": 12, "cy": -34, "view_rect": ["x": 24, "y": 40, "w": 1000, "h": 700]]
        )
    }

    /// "Snapshot builder returns exact key names".
    func testACardCarriesItsIdKindAndWorldFrame() {
        let snapshot = DevSnapshot.build(input())
        XCTAssertEqual(card(snapshot, "t-1")["kind"], "term")
        XCTAssertEqual(card(snapshot, "/Users/e/a.b.md")["kind"], "doc")
        XCTAssertEqual(card(snapshot, "/Users/e/a.b.md")["board_rect"], ["x": 500, "y": 20, "w": 300, "h": 200])
        XCTAssertEqual(
            card(snapshot, "t-1").keys.sorted(),
            ["board_rect", "focused", "id", "kind", "screen_rect", "scroll", "term"]
        )
        XCTAssertEqual(
            card(snapshot, "/Users/e/a.b.md").keys.sorted(),
            ["board_rect", "borrowed", "culled", "focused", "id", "kind", "loads", "screen_rect", "scroll"]
        )
    }

    // MARK: - scroll (2610.0003 "Snapshot carries each card's scroll state")

    /// "Snapshot carries each card's scroll state".
    func testACardSaysWhereItsContentIsScrolledTo() throws {
        let snapshot = DevSnapshot.build(input(cards: [term(scroll: try scroll()), doc(scroll: try scroll())]))
        let expected: JSONValue = ["offset": 30, "visible": 100, "total": 400, "shown": true, "thumb": .null]
        XCTAssertEqual(card(snapshot, "t-1")["scroll"], expected)
        XCTAssertEqual(card(snapshot, "/Users/e/a.b.md")["scroll"], expected)
    }

    /// "Snapshot carries each card's scroll state".
    /// Shown is both facts: a thumb laid out, and an alpha above nothing.
    func testShownNeedsAThumbLaidOutAndAnAlphaAboveZero() throws {
        func shown(_ scroll: DevSnapshot.Scroll) -> JSONValue? {
            fields(card(DevSnapshot.build(input(cards: [term(scroll: scroll)])), "t-1")["scroll"])["shown"]
        }
        XCTAssertEqual(shown(try scroll(alpha: 0.25)), true)
        XCTAssertEqual(shown(try scroll(laidOut: false, alpha: 1)), false)
        XCTAssertEqual(shown(try scroll(laidOut: true, alpha: 0)), false)
    }

    /// 2610.0004 "Snapshot carries the thumb rectangle".
    /// Where the thumb is, for a tool that aims at it; a stale frame of a
    /// thumb that is not laid out is no thumb.
    func testACardSaysWhereItsThumbIs() throws {
        func thumb(_ scroll: DevSnapshot.Scroll) -> JSONValue? {
            fields(card(DevSnapshot.build(input(cards: [term(scroll: scroll)])), "t-1")["scroll"])["thumb"]
        }
        let rect = CGRect(x: 379, y: 33, width: 10, height: 24)
        XCTAssertEqual(thumb(try scroll(thumb: rect)), ["x": 379, "y": 33, "w": 10, "h": 24])
        XCTAssertEqual(thumb(try scroll(thumb: nil)), .null)
        XCTAssertEqual(thumb(try scroll(laidOut: false, thumb: rect)), .null)
        XCTAssertEqual(
            thumb(try scroll(alpha: 0, thumb: rect)), ["x": 379, "y": 33, "w": 10, "h": 24], "a faded thumb")
    }

    /// 2610.0004 "Snapshot carries the thumb rectangle".
    func testShownDoesNotLookAtTheThumbsRect() throws {
        let snapshot = DevSnapshot.build(input(cards: [term(scroll: try scroll(alpha: 1, thumb: nil))]))
        XCTAssertEqual(fields(card(snapshot, "t-1")["scroll"])["shown"], true)
    }

    /// "Snapshot carries each card's scroll state".
    func testACardWithNoMetricsSaysNull() {
        let snapshot = DevSnapshot.build(input())
        XCTAssertEqual(card(snapshot, "t-1")["scroll"], .null)
        XCTAssertEqual(card(snapshot, "/Users/e/a.b.md")["scroll"], .null)
    }

    /// "Snapshot carries each card's scroll state".
    /// The paths a scenario waits on: a null `scroll` resolves no `shown`.
    func testUntilCanWaitOnACardsScroll() throws {
        let snapshot = DevSnapshot.build(input(cards: [term(scroll: try scroll()), doc()]))
        func holds(_ source: String) throws -> Bool { DevUntil.evaluate(try DevUntil.parse(source), against: snapshot) }
        XCTAssertTrue(try holds("cards[t-1].scroll.shown == true"))
        XCTAssertTrue(try holds("cards[t-1].scroll.offset == 30"))
        XCTAssertTrue(try holds("cards[/Users/e/a.b.md].scroll == null"))
        XCTAssertFalse(try holds("cards[/Users/e/a.b.md].scroll.shown == false"))
    }

    // MARK: - "Doc card snapshot has no term key"

    /// "Doc card snapshot has no term key".
    /// A `term` key holding null would read as a resolvable path to `--until`.
    func testADocCardHasNoTermKeyAndATerminalHasExactlySeven() throws {
        let snapshot = DevSnapshot.build(input())
        XCTAssertEqual(
            fields(card(snapshot, "t-1")["term"]).keys.sorted(),
            ["alive", "cols", "cursor_row", "proc", "rows", "scrollback_tail", "selection"]
        )
        XCTAssertNil(card(snapshot, "/Users/e/a.b.md")["term"])
        XCTAssertFalse(try DevUntil.evaluate(DevUntil.parse("cards[/Users/e/a.b.md].term == null"), against: snapshot))
        XCTAssertFalse(try DevUntil.evaluate(DevUntil.parse("cards[/Users/e/a.b.md].term != null"), against: snapshot))
    }

    func testATerminalsFactsAreReportedAsMeasured() {
        let facts = fields(card(DevSnapshot.build(input(cards: [term(terminal(tail: "$ ls\na b"))])), "t-1")["term"])
        XCTAssertEqual(
            facts,
            [
                "alive": true, "cols": 80, "rows": 24, "proc": "zsh", "selection": .null,
                "scrollback_tail": "$ ls\na b",
                "cursor_row": 57,
            ])
    }

    /// #380: the cursor's row counted from the top of the scrollback, which
    /// keeps growing where the 40-row `scrollback_tail` stops, so a runner
    /// can tell how far a terminal moved down.
    func testTheCursorRowIsReportedAsMeasured() {
        XCTAssertEqual(facts(terminal(cursorRow: 0))["cursor_row"], 0)
        XCTAssertEqual(facts(terminal(cursorRow: 1_234))["cursor_row"], 1_234)
    }

    /// The view's rows as it hands them over: a blank row inside the tail is
    /// output too, and `scrollback_tail == <an earlier tail>` compares them all.
    func testTheTailIsReportedExactlyBlankRowsIncluded() {
        let tail = "\n\n$ ls\n\na b\n  \n"
        XCTAssertEqual(facts(terminal(tail: tail))["scrollback_tail"], .string(tail))
        XCTAssertEqual(facts(terminal(tail: ""))["scrollback_tail"], "")
    }

    // MARK: - 2611.0011 "Dev snapshot reports offers" the resume and reopen offers

    /// "Dev snapshot reports offers".
    func testAResumeOfferIsReportedWithWhetherItIsArmed() throws {
        let armed = try terminal(offerAfter: [.output(byteCount: 5)])
        XCTAssertEqual(fields(facts(armed)["resume"])["armed"], true)
        let waiting = try terminal(offerAfter: [])
        XCTAssertEqual(
            facts(waiting)["resume"],
            [
                "cmd": "echo HI", "armed": false, "queued": false, "title": "resume last agent session?",
                "buttons": ["resume", "skip"],
            ])
        XCTAssertNil(facts(armed)["reopen"])
    }

    /// "Dev snapshot reports offers".
    func testADeadCardWithAnOfferIsReportedAsReopen() {
        var dead = terminal(live: false, dead: true)
        dead.reopen = true
        XCTAssertEqual(facts(dead)["reopen"], true)
        XCTAssertNil(facts(dead)["resume"])
    }

    /// "Dev snapshot reports offers".
    func testATerminalWithNoOfferHasNeither() {
        let plain = facts(terminal())
        XCTAssertNil(plain["resume"])
        XCTAssertNil(plain["reopen"])
    }

    // MARK: - 2611.0015 "Dev snapshot reports panel chip and choices": the panel, the header chip, the choices and the toasts

    /// "Dev snapshot reports panel chip and choices".
    func testAQueuedAndAnArmedOfferAreReportedWithTheirPanel() throws {
        let queued = try terminal(offerAfter: [.request])
        XCTAssertEqual(
            facts(queued)["resume"],
            [
                "cmd": "echo HI", "armed": false, "queued": true, "title": "resumes when the shell is ready",
                "buttons": ["skip"],
            ])
        let armed = try terminal(offerAfter: [.output(byteCount: 5)])
        XCTAssertEqual(
            facts(armed)["resume"],
            [
                "cmd": "echo HI", "armed": true, "queued": false, "title": "resume last agent session?",
                "buttons": ["⏎ resume", "esc skip"],
            ])
    }

    /// "Dev snapshot reports panel chip and choices".
    func testAHeaderChipIsReportedAsItsCommandAndNoChipHasNoKey() {
        var chip = terminal()
        chip.resumeChip = "echo HI"
        XCTAssertEqual(facts(chip)["resume_chip"], "echo HI")
        XCTAssertNil(facts(terminal())["resume_chip"])
    }

    /// "Dev snapshot reports panel chip and choices".
    func testTheRestoreCardReportsItsChoicesOrNone() throws {
        func card(resume: String?) throws -> RestoreCard {
            try XCTUnwrap(
                RestoreCard.make(
                    plan: BoardRestore.Plan(
                        terms: [
                            BoardRestore.Term(
                                termID: "a", frame: .zero, z: 0, spawn: SpawnRequest(cwd: "/a", succeeds: "A"),
                                resume: resume)
                        ],
                        docs: [], droppedDocPaths: []
                    )))
        }
        let choices = fields(
            fields(DevSnapshot.build(input(restoreCard: try card(resume: "echo HI"))))["restore_card"])["choices"]
        XCTAssertEqual(choices, ["⏎ resume all", "decide per card", "esc skip all"])
        let none = fields(fields(DevSnapshot.build(input(restoreCard: try card(resume: nil))))["restore_card"])[
            "choices"]
        XCTAssertEqual(none, .array([]))
    }

    /// "Dev snapshot reports panel chip and choices".
    func testTheToastsOnScreenAreListedOldestFirst() {
        XCTAssertEqual(
            fields(DevSnapshot.build(input(toasts: [ResumeHeaderChip.copiedToast])))["toasts"],
            ["resume command copied"])
        XCTAssertEqual(fields(DevSnapshot.build(input(toasts: ["a", "b"])))["toasts"], ["a", "b"])
        XCTAssertEqual(fields(DevSnapshot.build(input()))["toasts"], .array([]))
    }

    // MARK: - "Culled card has null screen rect" screen_rect is the measurement, or null

    /// "Culled card has null screen rect".
    func testAnUnmeasuredCardReportsNullAndKeepsItsBoardRect() {
        let card = card(DevSnapshot.build(input()), "t-1")
        XCTAssertEqual(card["screen_rect"], .null)
        XCTAssertEqual(card["board_rect"], ["x": 10, "y": 20, "w": 400, "h": 300])
    }

    /// "Culled card has null screen rect".
    /// The two deliberately disagree. Reporting the projection would make the
    /// suite's "painted where the transform says" check compare it with itself.
    func testTheMeasuredRectIsReportedNotTheProjectionOfTheBoardRect() {
        let measured = CGRect(x: 999, y: 888, width: 77, height: 66)
        let source = input(cards: [term(screenRect: measured)])
        let card = card(DevSnapshot.build(source), "t-1")
        XCTAssertEqual(card["screen_rect"], ["x": 999, "y": 888, "w": 77, "h": 66])
        XCTAssertEqual(card["board_rect"], ["x": 10, "y": 20, "w": 400, "h": 300])
        XCTAssertNotEqual(
            DevSnapshot.screenRect(of: source.cards[0].frame, viewport: source.viewport, viewRect: view), measured)
    }

    /// "Culled card has null screen rect".
    /// A view that measured zero is an observation and must survive as one.
    func testAZeroSizeMeasurementIsMeasuredNotAbsent() {
        let zero = CGRect(x: 12, y: 34, width: 0, height: 0)
        let card = card(DevSnapshot.build(input(cards: [term(screenRect: zero)])), "t-1")
        XCTAssertEqual(card["screen_rect"], ["x": 12, "y": 34, "w": 0, "h": 0])
    }

    // MARK: - "Missing proc and selection are null" absent facts are null, never empty strings

    private func facts(_ terminal: Terminal) -> [String: JSONValue] {
        fields(card(DevSnapshot.build(input(cards: [term(terminal)])), "t-1")["term"])
    }

    /// "Missing proc and selection are null".
    func testNoProcIsNull() {
        XCTAssertEqual(facts(terminal(proc: nil))["proc"], .null)
    }

    /// "Missing proc and selection are null".
    /// `""` would make `contains ""` match vacuously, so the normalisation is a
    /// decision and lives in the builder, not in the view that reads it.
    func testAnEmptySelectionIsNull() {
        XCTAssertEqual(facts(terminal(selection: ""))["selection"], .null)
        XCTAssertEqual(facts(terminal(selection: nil))["selection"], .null)
        XCTAssertEqual(facts(terminal(selection: "hi"))["selection"], "hi")
    }

    // MARK: - "Snapshot lists only active board cards"

    /// "Snapshot lists only active board cards".
    func testOnlyTheCardsPassedAreReportedInTheirOrder() {
        XCTAssertEqual(cards(DevSnapshot.build(input(cards: [term()]))).map { $0["id"] }, ["t-1"])
        XCTAssertEqual(
            cards(DevSnapshot.build(input(cards: [doc(), term()]))).map { $0["id"] },
            ["/Users/e/a.b.md", "t-1"]
        )
    }

    // MARK: - "Snapshot reports page visibility" visibility is reported, not assumed

    /// "Snapshot reports page visibility".
    func testVisibilityIsTheSuppliedState() {
        XCTAssertEqual(fields(DevSnapshot.build(input(visibility: .hidden)))["visibility"], "hidden")
        XCTAssertEqual(fields(DevSnapshot.build(input(visibility: .visible)))["visibility"], "visible")
    }

    /// "Snapshot reports page visibility".
    /// Hidden is a window nobody can see — ordered out or in the Dock — and not
    /// one merely behind another app's, which still draws.
    func testAWindowOrderedOutOrMiniaturizedIsHidden() {
        XCTAssertEqual(DevSnapshot.Visibility(windowVisible: true, miniaturized: false), .visible)
        XCTAssertEqual(DevSnapshot.Visibility(windowVisible: false, miniaturized: false), .hidden)
        XCTAssertEqual(DevSnapshot.Visibility(windowVisible: true, miniaturized: true), .hidden)
        XCTAssertEqual(DevSnapshot.Visibility(windowVisible: false, miniaturized: true), .hidden)
    }

    // MARK: - "Term alive is false for dead cards" term.alive is live && !dead

    /// "Term alive is false for dead cards".
    /// A dead card still draws and takes focus, then swallows every `type`.
    func testAHeldOpenDeadCardIsNotAlive() {
        XCTAssertEqual(facts(terminal(live: true, dead: false))["alive"], true)
        XCTAssertEqual(facts(terminal(live: true, dead: true))["alive"], false)
        XCTAssertEqual(facts(terminal(live: false, dead: false))["alive"], false)
        XCTAssertEqual(facts(terminal(live: false, dead: true))["alive"], false)
    }

    // MARK: - "Card ids drop their kind prefix" ids are the bare wire ids

    /// "Card ids drop their kind prefix".
    func testTheSelectedCardIsFocusedCardAndTheOnlyFocusedOne() {
        let snapshot = DevSnapshot.build(input(selectedCard: "t-1"))
        XCTAssertEqual(cards(snapshot).map { $0["id"] }, ["t-1", "/Users/e/a.b.md"])
        XCTAssertEqual(fields(snapshot)["focused_card"], "t-1")
        XCTAssertEqual(card(snapshot, "t-1")["focused"], true)
        XCTAssertEqual(card(snapshot, "/Users/e/a.b.md")["focused"], false)
    }

    func testNothingSelectedIsANullFocusedCardAndNoFocusedCard() {
        let snapshot = DevSnapshot.build(input())
        XCTAssertEqual(fields(snapshot)["focused_card"], .null)
        XCTAssertEqual(cards(snapshot).map { $0["focused"] }, [false, false])
    }

    // MARK: - the projection agrees with the board transform

    /// "Board rect projects with view origin".
    func testTheProjectionMatchesWorldToViewAtBothCorners() {
        let rect = CGRect(x: 120, y: 60, width: 200, height: 100)
        let center = CGPoint(x: 500, y: 350)
        let viewportCenter = CGPoint(x: view.midX, y: view.midY)
        for zoom: CGFloat in [0.5, 1, 2.37] {
            let got = DevSnapshot.screenRect(
                of: rect, viewport: DevSnapshot.Viewport(zoom: zoom, center: center), viewRect: view)
            let topLeft = BoardTransform.worldToView(
                rect.origin, zoom: zoom, center: center, viewportCenter: viewportCenter)
            let bottomRight = BoardTransform.worldToView(
                CGPoint(x: rect.maxX, y: rect.maxY), zoom: zoom, center: center, viewportCenter: viewportCenter
            )
            XCTAssertEqual(got.minX, topLeft.x, accuracy: 1e-9)
            XCTAssertEqual(got.minY, topLeft.y, accuracy: 1e-9)
            XCTAssertEqual(got.width, bottomRight.x - topLeft.x, accuracy: 1e-9)
            XCTAssertEqual(got.height, bottomRight.y - topLeft.y, accuracy: 1e-9)
        }
    }

    /// "Board rect projects with view origin".
    /// Independent of `worldToView`, so a shared convention error cannot hide.
    /// View centre = (24 + 500, 40 + 350) = (524, 390); zoom 2.
    /// x = (120 − 500)·2 + 524 = −236; y = (60 − 350)·2 + 390 = −190.
    func testTheProjectionMatchesAHandComputedLiteral() {
        let got = DevSnapshot.screenRect(
            of: CGRect(x: 120, y: 60, width: 200, height: 100),
            viewport: DevSnapshot.Viewport(zoom: 2, center: CGPoint(x: 500, y: 350)),
            viewRect: view
        )
        XCTAssertEqual(got, CGRect(x: -236, y: -190, width: 400, height: 200))
    }

    /// "Projection scales size by zoom".
    func testAtZoomOneTheProjectionIsATranslationByTheViewOrigin() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 120)
        let viewport = DevSnapshot.Viewport(zoom: 1, center: CGPoint(x: view.width / 2, y: view.height / 2))
        XCTAssertEqual(
            DevSnapshot.screenRect(of: rect, viewport: viewport, viewRect: view),
            CGRect(x: rect.minX + view.minX, y: rect.minY + view.minY, width: rect.width, height: rect.height)
        )
    }

    /// "Projection scales size by zoom".
    /// The load-bearing row: at zoom 1 copying the size straight through passes.
    func testZoomScalesTheSizeNotOnlyTheOrigin() {
        let rect = CGRect(x: 100, y: 50, width: 200, height: 120)
        let viewport = DevSnapshot.Viewport(zoom: 2.37, center: CGPoint(x: view.width / 2, y: view.height / 2))
        let got = DevSnapshot.screenRect(of: rect, viewport: viewport, viewRect: view)
        XCTAssertEqual(got.width, 474, accuracy: 1e-9)
        XCTAssertEqual(got.height, 284.4, accuracy: 1e-9)
    }

    // MARK: - "Snapshot reports quit guard state" / "Snapshot quit guard hides alpha when hidden" (2609.0018) the quit guard's facts

    private func quitGuard(
        phase: Guard.Phase = .showing, visible: Bool = true, alpha: Double = 0.5,
        lastPress: Guard.Press? = Guard.Press(pressMs: 5, route: .guard, ageMs: 3)
    ) -> Guard {
        Guard(
            retargeted: true, enabled: true, phase: phase, noticeVisible: visible, noticeAlpha: alpha,
            lastPress: lastPress
        )
    }

    /// "Snapshot reports quit guard state".
    func testTheGuardsFactsRideAlong() {
        XCTAssertEqual(
            fields(DevSnapshot.build(input(quitGuard: quitGuard())))["quit_guard"],
            [
                "retargeted": true,
                "enabled": true,
                "phase": "showing",
                "notice": ["visible": true, "alpha": 0.5],
                "last_press": ["press_ms": 5, "route": "guard", "age_ms": 3],
            ])
    }

    func testTheGuardsOtherStatesAreSpelledAsTheSuiteReadsThem() {
        let source = Guard(
            retargeted: false, enabled: false, phase: .confirming, noticeVisible: true, noticeAlpha: 1,
            lastPress: Guard.Press(pressMs: 123_456, route: .terminate, ageMs: -2)
        )
        XCTAssertEqual(
            fields(DevSnapshot.build(input(quitGuard: source)))["quit_guard"],
            [
                "retargeted": false,
                "enabled": false,
                "phase": "confirming",
                "notice": ["visible": true, "alpha": 1],
                "last_press": ["press_ms": 123_456, "route": "terminate", "age_ms": -2],
            ])
        XCTAssertEqual(Guard.Phase.idle.rawValue, "idle")
    }

    /// The toggle and the retarget are separate facts: `smoke.mjs` refuses to
    /// press ⌘Q unless BOTH read true, so one must not stand in for the other.
    func testTheToggleAndTheRetargetAreReportedSeparately() {
        func reported(retargeted: Bool, enabled: Bool) -> [String: JSONValue] {
            let source = Guard(
                retargeted: retargeted, enabled: enabled, phase: .idle, noticeVisible: false, noticeAlpha: 0,
                lastPress: nil
            )
            return fields(fields(DevSnapshot.build(input(quitGuard: source)))["quit_guard"])
        }
        let off = reported(retargeted: true, enabled: false)
        XCTAssertEqual(off["retargeted"], true)
        XCTAssertEqual(off["enabled"], false)
        let dropped = reported(retargeted: false, enabled: true)
        XCTAssertEqual(dropped["retargeted"], false)
        XCTAssertEqual(dropped["enabled"], true)
    }

    /// `quit.mjs`'s stale case reads the route off the app's `quit-key` log
    /// line, so the logged word and the reported one must stay one spelling.
    func testTheRouteTheGuardLogsIsTheOneReportedHere() {
        for route in [QuitGuard.Route.guarded, .terminateNow] {
            XCTAssertEqual(Guard.Route(route).rawValue, route.name)
        }
    }

    func testTheGuardsPhasesAndRoutesMapOntoTheReportedOnes() {
        XCTAssertEqual(Guard.Phase(QuitGuard.Phase.idle(lastStartMs: 7)), .idle)
        XCTAssertEqual(Guard.Phase(QuitGuard.Phase.showing(startedMs: 7)), .showing)
        XCTAssertEqual(Guard.Phase(QuitGuard.Phase.confirming), .confirming)
        XCTAssertEqual(Guard.Route(QuitGuard.Route.guarded), .guard)
        XCTAssertEqual(Guard.Route(QuitGuard.Route.terminateNow), .terminate)
    }

    /// "Snapshot reports quit guard state".
    /// Null rather than a missing key: `--until` reads a missing path as
    /// unresolvable, which would make `quit_guard.retargeted == true` a silent
    /// false instead of a fact.
    func testNoGuardIsNullAndNoPressIsNull() {
        XCTAssertEqual(fields(DevSnapshot.build(input(quitGuard: nil)))["quit_guard"], .null)
        let pressless = fields(fields(DevSnapshot.build(input(quitGuard: quitGuard(lastPress: nil))))["quit_guard"])
        XCTAssertEqual(pressless["last_press"], .null)
    }

    /// "Snapshot quit guard hides alpha when hidden".
    /// A hidden panel keeps whatever alpha it was left at — AppKit resets it to
    /// 1 — which would read as a notice at full opacity.
    func testAHiddenNoticeReadsAlphaZero() {
        let snapshot = DevSnapshot.build(input(quitGuard: quitGuard(phase: .idle, visible: false, alpha: 1)))
        XCTAssertEqual(fields(fields(snapshot)["quit_guard"])["notice"], ["visible": false, "alpha": 0])
    }

    /// "Snapshot quit guard hides alpha when hidden".
    /// After a tap's release the guard is idle while the notice still fades:
    /// `visible` is the discriminator, never `phase`.
    func testAVisibleNoticeKeepsItsAlphaWhileTheGuardIsIdle() {
        let snapshot = DevSnapshot.build(input(quitGuard: quitGuard(phase: .idle, visible: true, alpha: 0.3)))
        XCTAssertEqual(fields(fields(snapshot)["quit_guard"])["notice"], ["visible": true, "alpha": 0.3])
    }

    // MARK: - "Snapshot marks the borrowed doc card" (2609.0018) borrowed is a doc card's fact

    private func mixed() -> [Card] { [doc("/a/c.html"), doc("/a/b.md"), term()] }

    /// "Snapshot marks the borrowed doc card".
    func testBorrowedIsTrueOnlyForTheBorrowedCardAndAbsentFromATerminal() {
        let snapshot = DevSnapshot.build(input(cards: mixed(), borrowedCard: "/a/c.html"))
        XCTAssertEqual(card(snapshot, "/a/c.html")["borrowed"], true)
        XCTAssertEqual(card(snapshot, "/a/b.md")["borrowed"], false)
        XCTAssertNil(card(snapshot, "t-1")["borrowed"])
    }

    /// "Snapshot marks the borrowed doc card".
    func testBorrowedIsFalseOnEveryDocCardWhenNothingIs() {
        let snapshot = DevSnapshot.build(input(cards: mixed(), borrowedCard: nil))
        XCTAssertEqual(card(snapshot, "/a/c.html")["borrowed"], false)
        XCTAssertEqual(card(snapshot, "/a/b.md")["borrowed"], false)
    }

    /// 2612.0002 "Dev snapshot reports cull state and loads", its `culled` half.
    func testADocCardSaysWhetherItIsCulledAndATerminalHasNoKey() {
        let cards = [doc("/a/c.html", culled: true), doc("/a/b.md", culled: false), term()]
        let snapshot = DevSnapshot.build(input(cards: cards))
        XCTAssertEqual(card(snapshot, "/a/c.html")["culled"], true)
        XCTAssertEqual(card(snapshot, "/a/b.md")["culled"], false)
        XCTAssertNil(card(snapshot, "t-1")["culled"])
    }

    /// 2612.0002 "Dev snapshot reports cull state and loads", its `loads`
    /// half: a culled card whose page loaded twice.
    func testDevSnapshotReportsCullStateAndLoads() {
        let cards = [doc("/a/c.html", culled: true, loads: 2), doc("/a/b.md", loads: 1), term()]
        let snapshot = DevSnapshot.build(input(cards: cards))
        XCTAssertEqual(card(snapshot, "/a/c.html")["culled"], true)
        XCTAssertEqual(card(snapshot, "/a/c.html")["loads"], 2)
        XCTAssertEqual(card(snapshot, "/a/b.md")["culled"], false)
        XCTAssertEqual(card(snapshot, "/a/b.md")["loads"], 1)
        XCTAssertNil(card(snapshot, "t-1")["loads"])
    }

    // MARK: - active_element: native focus in the suite's DOM vocabulary

    private func activeElement(_ focus: DevSnapshot.KeyboardFocus) -> JSONValue? {
        fields(DevSnapshot.build(input(keyboardFocus: focus)))["active_element"]
    }

    /// `smoke.mjs` D8 reads `card` and `tag == "TEXTAREA"`; the class is xterm's
    /// own, which is what the Tauri driver reports there.
    func testAFocusedTerminalIsATextareaWithACaret() {
        XCTAssertEqual(
            activeElement(.terminal(card: "t-1", hasSelection: false)),
            [
                "card": "t-1", "tag": "TEXTAREA", "classes": ["xterm-helper-textarea"], "selection_type": "Caret",
            ])
    }

    /// `smoke.mjs` D5 fails the run unless a right-click leaves a `Range`.
    func testAFocusedTerminalWithASelectionIsARange() {
        XCTAssertEqual(
            activeElement(.terminal(card: "t-1", hasSelection: true)),
            [
                "card": "t-1", "tag": "TEXTAREA", "classes": ["xterm-helper-textarea"], "selection_type": "Range",
            ])
    }

    /// `smoke.mjs` D18 reads `tag == "IFRAME"` after `focus <html card>`.
    func testAFocusedHTMLDocumentIsAnIframe() {
        XCTAssertEqual(
            activeElement(.htmlDocument(card: "/a/c.html")),
            [
                "card": "/a/c.html", "tag": "IFRAME", "classes": ["html-frame"], "selection_type": "None",
            ])
    }

    /// `smoke.mjs` D8 reads `card == null` after `focus board`, and D17 reads
    /// `tag == "BODY"` after `focus <markdown card>`.
    func testNoCardHoldingFocusIsTheBody() {
        XCTAssertEqual(
            activeElement(.none),
            [
                "card": .null, "tag": "BODY", "classes": [], "selection_type": "None",
            ])
    }

    // MARK: - which card holds the keys

    private typealias Focus = DevSnapshot.KeyboardFocus

    private func focus(_ responder: DevSnapshot.KeyHolder?) -> Focus {
        Focus(responder: responder, overlay: nil, overlayOwner: nil)
    }

    func testATerminalHoldingFirstResponderHoldsTheKeys() {
        XCTAssertEqual(
            focus(.terminal(card: "t-1", hasSelection: true)), .terminal(card: "t-1", hasSelection: true)
        )
        XCTAssertEqual(
            focus(.terminal(card: "t-1", hasSelection: false)), .terminal(card: "t-1", hasSelection: false)
        )
    }

    /// Only an HTML card's document takes the keys; a markdown card is a
    /// reading surface, and focus inside one reads as the page body.
    func testADocCardHoldsTheKeysOnlyWhenItIsAnHTMLCard() {
        XCTAssertEqual(focus(.doc(path: "/a/c.html")), .htmlDocument(card: "/a/c.html"))
        XCTAssertEqual(focus(.doc(path: "/a/C.HTM")), .htmlDocument(card: "/a/C.HTM"))
        XCTAssertEqual(focus(.doc(path: "/a/b.md")), Focus.none)
        XCTAssertEqual(focus(nil), Focus.none)
    }

    /// #364: while an overlay holds first responder — the switcher, the
    /// restore card, the inbox — the keys reach no card, and that is what is
    /// reported; the card it hands them back to is a separate fact.
    func testWhileAnOverlayHoldsTheKeysItIsTheOverlayAndNotTheCardBehindIt() {
        let terminal = DevSnapshot.KeyHolder.terminal(card: "t-1", hasSelection: false)
        for overlay in [DevSnapshot.Overlay.switcher, .restoreCard, .inbox] {
            let held = Focus(responder: nil, overlay: overlay, overlayOwner: terminal)
            XCTAssertEqual(held, .overlay(overlay, returnsTo: .terminal(card: "t-1", hasSelection: false)))
            XCTAssertNil(held.card)
        }
        XCTAssertEqual(Focus(responder: nil, overlay: .inbox, overlayOwner: nil), .overlay(.inbox, returnsTo: .none))
    }

    func testAnOverlayIsReportedAsADialogWithTheCardItReturnsTheKeysTo() {
        let held = Focus.overlay(.inbox, returnsTo: .terminal(card: "t-1", hasSelection: false))
        XCTAssertEqual(
            activeElement(held),
            [
                "card": .null, "tag": "DIALOG", "classes": ["tm-overlay", "inbox"], "selection_type": "None",
                "overlay": "inbox", "returns_to": "t-1",
            ])
        XCTAssertEqual(
            fields(activeElement(.overlay(.restoreCard, returnsTo: .none)))["returns_to"], .null
        )
        XCTAssertEqual(fields(activeElement(.overlay(.restoreCard, returnsTo: .none)))["overlay"], "restore_card")
    }

    /// An owner left over from an earlier opening says nothing once the
    /// overlay has given the keys back.
    func testAClosedOverlaysOwnerIsIgnored() {
        let terminal = DevSnapshot.KeyHolder.terminal(card: "t-1", hasSelection: false)
        XCTAssertEqual(Focus(responder: nil, overlay: nil, overlayOwner: terminal), Focus.none)
        XCTAssertEqual(
            Focus(responder: .doc(path: "/a/c.html"), overlay: nil, overlayOwner: terminal),
            .htmlDocument(card: "/a/c.html")
        )
    }

    // MARK: - the order cards are reported in

    private typealias Ref = DevSnapshot.CardRef

    func testCardsAreTerminalsInCardOrderThenDocsAsTheBoardListsThem() {
        XCTAssertEqual(
            DevSnapshot.cardOrder(
                terminals: ["t-2", "t-1"], listedDocs: ["/z.md", "/a.md"],
                onBoard: [
                    Ref(kind: .doc, id: "/a.md"), Ref(kind: .term, id: "t-1"),
                    Ref(kind: .doc, id: "/z.md"), Ref(kind: .term, id: "t-2"),
                ]
            ),
            [
                Ref(kind: .term, id: "t-2"), Ref(kind: .term, id: "t-1"),
                Ref(kind: .doc, id: "/z.md"), Ref(kind: .doc, id: "/a.md"),
            ]
        )
    }

    /// The orders name cards from every source; only what has a card on the
    /// active board is reported.
    func testACardThatIsNotOnTheBoardIsLeftOut() {
        XCTAssertEqual(
            DevSnapshot.cardOrder(
                terminals: ["t-1", "t-gone"], listedDocs: ["/shelved.md", "/a.md"],
                onBoard: [Ref(kind: .term, id: "t-1"), Ref(kind: .doc, id: "/a.md")]
            ),
            [Ref(kind: .term, id: "t-1"), Ref(kind: .doc, id: "/a.md")]
        )
    }

    /// A card neither order names is still on the board, and still reported —
    /// last, terminals before docs, by id, so two snapshots agree.
    func testACardNoOrderNamesIsReportedLastInAStableOrder() {
        XCTAssertEqual(
            DevSnapshot.cardOrder(
                terminals: ["t-1"], listedDocs: ["/a.md"],
                onBoard: [
                    Ref(kind: .doc, id: "/y.md"), Ref(kind: .doc, id: "/a.md"), Ref(kind: .term, id: "t-9"),
                    Ref(kind: .doc, id: "/b.md"), Ref(kind: .term, id: "t-1"), Ref(kind: .term, id: "t-3"),
                ]
            ),
            [
                Ref(kind: .term, id: "t-1"), Ref(kind: .doc, id: "/a.md"),
                Ref(kind: .term, id: "t-3"), Ref(kind: .term, id: "t-9"),
                Ref(kind: .doc, id: "/b.md"), Ref(kind: .doc, id: "/y.md"),
            ]
        )
    }

    /// A term id and a doc path that spell the same are two cards.
    func testATerminalAndADocMayShareAnId() {
        XCTAssertEqual(
            DevSnapshot.cardOrder(
                terminals: ["x"], listedDocs: ["x"], onBoard: [Ref(kind: .term, id: "x"), Ref(kind: .doc, id: "x")]
            ),
            [Ref(kind: .term, id: "x"), Ref(kind: .doc, id: "x")]
        )
    }

    // MARK: - the replies built off a snapshot

    func testTheFocusReplyIsTheSelectionAndTheKeyboardFocus() {
        XCTAssertEqual(
            DevSnapshot.focusReply(selectedCard: "t-1", keyboardFocus: .terminal(card: "t-1", hasSelection: false)),
            [
                "focused_card": "t-1",
                "active_element": [
                    "card": "t-1", "tag": "TEXTAREA", "classes": ["xterm-helper-textarea"], "selection_type": "Caret",
                ],
            ]
        )
        XCTAssertEqual(
            DevSnapshot.focusReply(selectedCard: nil, keyboardFocus: .none).jsonString,
            #"{"active_element":{"card":null,"classes":[],"selection_type":"None","tag":"BODY"},"focused_card":null}"#
        )
    }

    /// Selection and keyboard focus disagree legitimately — a selected markdown
    /// card while a terminal still holds the keys — and each is reported as itself.
    func testTheFocusReplyKeepsTheSelectedCardApartFromTheOneHoldingTheKeys() {
        XCTAssertEqual(
            DevSnapshot.focusReply(selectedCard: "/a/b.md", keyboardFocus: .terminal(card: "t-1", hasSelection: false)),
            [
                "focused_card": "/a/b.md",
                "active_element": [
                    "card": "t-1", "tag": "TEXTAREA", "classes": ["xterm-helper-textarea"], "selection_type": "Caret",
                ],
            ]
        )
        XCTAssertEqual(
            DevSnapshot.focusReply(selectedCard: nil, keyboardFocus: .htmlDocument(card: "/a/c.html")),
            [
                "focused_card": .null,
                "active_element": [
                    "card": "/a/c.html", "tag": "IFRAME", "classes": ["html-frame"], "selection_type": "None",
                ],
            ]
        )
    }

    /// The same two facts the snapshot reports, so a reply and the snapshot taken
    /// after it cannot disagree.
    func testTheFocusReplyIsTheSnapshotsOwnTwoFields() {
        let source = input(selectedCard: "/Users/e/a.b.md", keyboardFocus: .htmlDocument(card: "/Users/e/a.b.md"))
        let snapshot = fields(DevSnapshot.build(source))
        XCTAssertEqual(
            DevSnapshot.focusReply(selectedCard: source.selectedCard, keyboardFocus: source.keyboardFocus),
            [
                "focused_card": snapshot["focused_card"] ?? "missing",
                "active_element": snapshot["active_element"] ?? "missing",
            ]
        )
    }

    /// Routing's `not_focused` reads the same card the snapshot reports.
    func testTheCardHoldingKeyboardFocusIsTheOneActiveElementNames() {
        XCTAssertEqual(DevSnapshot.KeyboardFocus.terminal(card: "t-1", hasSelection: true).card, "t-1")
        XCTAssertEqual(DevSnapshot.KeyboardFocus.htmlDocument(card: "/a/c.html").card, "/a/c.html")
        XCTAssertNil(DevSnapshot.KeyboardFocus.none.card)
    }

    func testTheZoomReplyIsTheObservedZoom() {
        XCTAssertEqual(DevSnapshot.zoomReply(observed: 0.5).jsonString, #"{"zoom":0.5}"#)
        XCTAssertEqual(DevSnapshot.zoomReply(observed: 3).jsonString, #"{"zoom":3}"#)
    }

    /// Named as the snapshot names its viewport, so a reply value can be fed to
    /// `--until 'viewport.cx == …'` unchanged.
    func testThePanReplyIsTheObservedViewportUnderTheSnapshotsNames() {
        XCTAssertEqual(
            DevSnapshot.panReply(observed: DevSnapshot.Viewport(zoom: 0.5, center: CGPoint(x: -240, y: 81))).jsonString,
            #"{"cx":-240,"cy":81,"zoom":0.5}"#
        )
    }

    // MARK: - what is sent is what `--until` evaluates

    func testUntilExpressionsResolveAgainstTheBuiltTree() throws {
        let snapshot = DevSnapshot.build(
            input(
                cards: [term(terminal(proc: "sleep", tail: "$ sleep 100")), doc()],
                quitGuard: quitGuard()
            ))
        for source in [
            "viewport.zoom == 1",
            "cards[t-1].board_rect.w ~= 400",
            #"cards[t-1].term.proc == "sleep""#,
            #"cards[t-1].term.scrollback_tail contains "sleep 100""#,
            "cards[/Users/e/a.b.md].borrowed == false",
            "cards[/Users/e/a.b.md].screen_rect == null",
            "quit_guard.retargeted == true",
            "quit_guard.last_press.press_ms ~= 5",
            #"quit_guard.phase == "showing""#,
        ] {
            XCTAssertTrue(DevUntil.evaluate(try DevUntil.parse(source), against: snapshot), source)
        }
    }

    func testTheTailLengthIsDefinedOnceHere() {
        XCTAssertEqual(DevSnapshot.scrollbackTailLines, 40)
    }

    /// 2610.0005 "Snapshot reports the three font roles" — a role with nothing saved says `null`, so a reader can
    /// tell "the system default" from a key it failed to find. 2610.0006 "Snapshot reports font sizes" —
    /// Terminal and Document say their size; Interface has none.
    func testTheSnapshotReportsEachRolesSavedFamilyAndWhatItResolvedTo() {
        let fonts = DevSnapshot.Fonts(
            saved: [.terminal: "Menlo"], terminalFace: "Menlo-Regular", terminalSize: 16,
            interfaceFace: ".AppleSystemUIFontMonospaced-Regular", documentCSS: FontCSS.document(nil), documentSize: 14
        )
        XCTAssertEqual(
            fields(DevSnapshot.build(input(fonts: fonts)))["fonts"],
            [
                "terminal": ["saved": "Menlo", "face": "Menlo-Regular", "size": 16],
                "interface": ["saved": .null, "face": ".AppleSystemUIFontMonospaced-Regular"],
                "document": [
                    "saved": .null, "css": #"-apple-system, "SF Pro Text", system-ui, sans-serif"#, "size": 14,
                ],
            ]
        )
        let all = DevSnapshot.Fonts(
            saved: [.terminal: "Monaco", .interface: "Menlo", .document: "Georgia"], terminalFace: "Monaco",
            terminalSize: 13.5, interfaceFace: "Menlo-Regular", documentCSS: FontCSS.document("Georgia"),
            documentSize: 18
        )
        XCTAssertEqual(
            fields(DevSnapshot.build(input(fonts: all)))["fonts"],
            [
                "terminal": ["saved": "Monaco", "face": "Monaco", "size": 13.5],
                "interface": ["saved": "Menlo", "face": "Menlo-Regular"],
                "document": [
                    "saved": "Georgia", "css": #""Georgia", -apple-system, "SF Pro Text", system-ui, sans-serif"#,
                    "size": 18,
                ],
            ]
        )
    }

    /// 2610.0008 "Snapshot reports theme choice and name" — the choice the app holds, the variant in effect and
    /// the theme's id are three facts, and the snapshot writes each as it is
    /// given: the name is not made from the variant, and the variant is not
    /// made from the choice. The key itself is in the list of
    /// `testS1TheSnapshotCarriesExactlyTheDocumentedTopLevelKeys`.
    func testTheSnapshotReportsTheThemeChosenTheVariantAndTheName() {
        func theme(_ choice: ThemeChoice, _ inEffect: ThemeVariant, _ name: String) -> JSONValue? {
            let theme = DevSnapshot.Theme(choice: choice, inEffect: inEffect, name: name)
            return fields(DevSnapshot.build(input(theme: theme)))["theme"]
        }
        func facts(_ theme: JSONValue?) -> [JSONValue?] {
            ["choice", "in_effect", "name"].map { fields(theme)[$0] }
        }
        XCTAssertEqual(facts(theme(.auto, .dark, "catppuccin-mocha")), ["auto", "dark", "catppuccin-mocha"])
        XCTAssertEqual(facts(theme(.auto, .dark, "breeze-dark")), ["auto", "dark", "breeze-dark"])
        XCTAssertEqual(facts(theme(.light, .dark, "catppuccin-mocha")), ["light", "dark", "catppuccin-mocha"])
    }

    /// 2610.0009 "Snapshot reports folder and file theme lists" — where the theme files are, what they gave, and what
    /// the detector found in the theme in effect.
    func testTheSnapshotReportsTheThemeFiles() {
        let theme = DevSnapshot.Theme(
            choice: .dark, inEffect: .dark, name: "file:Dracula", folder: "/w/.dev/config/themes",
            available: ["breeze-light", "file:Dracula"], refused: ["broken: has no background"],
            findings: ["ansi 0 on background: 1.11 (floor 3)"]
        )

        XCTAssertEqual(
            fields(DevSnapshot.build(input(theme: theme)))["theme"],
            [
                "choice": "dark", "in_effect": "dark", "name": "file:Dracula", "folder": "/w/.dev/config/themes",
                "available": ["breeze-light", "file:Dracula"], "refused": ["broken: has no background"],
                "findings": ["ansi 0 on background: 1.11 (floor 3)"],
            ]
        )
    }

    /// 2610.0009 "Snapshot reports folder and file theme lists"
    func testAThemeWithNoFilesHasEmptyMembers() {
        let theme = DevSnapshot.Theme(choice: .dark, inEffect: .dark, name: "breeze-dark")

        XCTAssertEqual(
            fields(DevSnapshot.build(input(theme: theme)))["theme"],
            [
                "choice": "dark", "in_effect": "dark", "name": "breeze-dark", "folder": "", "available": [],
                "refused": [], "findings": [],
            ]
        )
    }

    func testTheSnapshotSerialisesAsCompactJSON() {
        let snapshot = DevSnapshot.build(input(cards: [doc("/a/b.md")]))
        XCTAssertEqual(
            snapshot.jsonString,
            #"{"active_element":{"card":null,"classes":[],"selection_type":"None","tag":"BODY"},"#
                + #""board_id":"board-0","#
                + #""cards":[{"board_rect":{"h":200,"w":300,"x":500,"y":20},"borrowed":false,"culled":false,"focused":false,"#
                + #""id":"/a/b.md","kind":"doc","loads":1,"screen_rect":null,"scroll":null}],"#
                + #""content_origin":null,"focused_card":null,"#
                + #""fonts":{"document":{"css":"system-ui","saved":null,"size":14},"#
                + #""interface":{"face":"SystemMono-Regular","saved":null},"#
                + #""terminal":{"face":"SystemMono-Regular","saved":null,"size":16}},"#
                + #""hints":[],"inbox":{"badge":"inbox","filter":"all","items":[],"open":false,"selected":null},"#
                + #""quit_guard":null,"restore_card":null,"#
                + #""theme":{"available":[],"choice":"dark","findings":[],"folder":"","in_effect":"dark","#
                + #""name":"breeze-dark","refused":[]},"toasts":[],"v":1,"#
                + #""viewport":{"cx":500,"cy":350,"view_rect":{"h":700,"w":1000,"x":24,"y":40},"zoom":1},"#
                + #""visibility":"visible"}"#
        )
    }

    // MARK: - #358: the restore card

    func testTheRestoreCardIsItsLinesWhileItIsUpAndNullOtherwise() throws {
        let plan = BoardRestore.Plan(
            terms: [BoardRestore.Term(termID: "a", frame: .zero, z: 0, spawn: SpawnRequest(cwd: "/a", succeeds: "A"))],
            docs: [], droppedDocPaths: []
        )
        let card = try XCTUnwrap(RestoreCard.make(plan: plan))
        XCTAssertEqual(
            fields(DevSnapshot.build(input(restoreCard: card)))["restore_card"],
            ["lines": ["✓ 1 terminal back in its folder"], "choices": []]
        )
        XCTAssertEqual(fields(DevSnapshot.build(input()))["restore_card"], .null)
    }

    // MARK: - 2611.0013 D18: the inbox and the pills

    func testTheInboxIsItsStateAndItsItemsInListOrder() {
        let blocked = inboxItem(.report(.blocked), proc: "claude", text: "ok?", at: 2)
        let bell = inboxItem(.bell, board: "board-0", at: 1, term: "U", read: true)
        let facts = DevSnapshot.InboxFacts(
            open: true, unread: 1, filter: .all, selected: blocked.id, items: [blocked, bell]
        )
        XCTAssertEqual(
            fields(DevSnapshot.build(input(inbox: facts)))["inbox"],
            [
                "open": true, "badge": "inbox · 1", "filter": "all",
                "selected": ["kind": "blocked", "term": "T"],
                "items": [
                    [
                        "kind": "blocked", "term": "T", "board": "board-1", "read": false,
                        "title": "report · during claude",
                    ],
                    ["kind": "bell", "term": "U", "board": "board-0", "read": true, "title": "bell"],
                ],
            ]
        )
    }

    func testSnapshotMarksOnlyTheCardOfTheSameBytes() {
        let nfc = "/v/\u{e9}/a.md"
        let nfd = "/v/e\u{301}/a.md"
        let snapshot = DevSnapshot.build(input(cards: [doc(nfc), doc(nfd)], selectedCard: nfd, borrowedCard: nfd))
        let byBytes = { (path: String) in
            self.cards(snapshot).first { card in
                guard case .string(let id)? = card["id"] else { return false }
                return Array(id.utf8) == Array(path.utf8)
            } ?? [:]
        }
        XCTAssertEqual(byBytes(nfd)["focused"], true)
        XCTAssertEqual(byBytes(nfd)["borrowed"], true)
        XCTAssertEqual(byBytes(nfc)["focused"], false)
        XCTAssertEqual(byBytes(nfc)["borrowed"], false)
    }

    func testTheHintsAreThePillsAsPlaced() {
        let hints = [DevSnapshot.Hint(card: "T", signal: .exit, edge: .right)]
        XCTAssertEqual(
            fields(DevSnapshot.build(input(hints: hints)))["hints"],
            [["card": "T", "signal": "exit", "edge": "right"]]
        )
    }
}
