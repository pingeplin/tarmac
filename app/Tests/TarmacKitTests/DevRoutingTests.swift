import CoreGraphics
import XCTest

@testable import TarmacKit

/// What each QA-driver verb acts on, and which preconditions are checked before
/// anything is injected (spec 2609.0015, #166; doc focus from 2609.0018).
final class DevRoutingTests: XCTestCase {
    private typealias Card = DevRouting.Card
    private typealias Route = DevRouting.Route

    private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let frame = CGRect(x: 0, y: 0, width: 400, height: 300)

    /// Only the ACTIVE board's cards: another board's are deliberately not
    /// addressable.
    private func context(
        cards: [Card]? = nil, keyboardFocus: String? = nil, borrowed: String? = nil,
        zoom: CGFloat = 1, center: CGPoint = .zero, boardIDs: [String] = ["board-0"]
    ) -> DevRouting.Context {
        DevRouting.Context(
            cards: cards ?? [
                Card(id: "t-1", kind: .term, frame: unit),
                Card(id: "/a/b.md", kind: .doc, frame: unit),
            ],
            keyboardFocusCard: keyboardFocus,
            borrowedCard: borrowed,
            zoom: zoom,
            center: center,
            viewSize: CGSize(width: 1000, height: 800),
            activeBoardID: "board-0", boardIDs: boardIDs
        )
    }

    private func docs(html: CGRect? = nil, markdown: CGRect? = nil, borrowed: String? = nil) -> DevRouting.Context {
        context(
            cards: [
                Card(id: "t-1", kind: .term, frame: frame),
                Card(id: "/a/b.md", kind: .doc, frame: markdown ?? frame),
                Card(id: "/a/c.html", kind: .doc, frame: html ?? frame),
                Card(id: "/a/C.HTM", kind: .doc, frame: frame),
            ], borrowed: borrowed)
    }

    private func route(_ request: DevRequest, _ context: DevRouting.Context? = nil) -> Route {
        DevRouting.route(request, in: context ?? self.context())
    }

    private func refusal(
        _ request: DevRequest, _ context: DevRouting.Context? = nil, file: StaticString = #filePath, line: UInt = #line
    ) -> DevError? {
        guard case .refused(let error) = route(request, context) else {
            XCTFail("\(request) was not refused: \(route(request, context))", file: file, line: line)
            return nil
        }
        return error
    }

    // MARK: - verbs that need no card

    /// "Zoom plans viewport commit without target".
    func testZoomIsTheViewportCommitWithNoTarget() {
        XCTAssertEqual(route(.zoom(z: 0.5)), .zoom(0.5))
        XCTAssertEqual(route(.zoom(z: 99), context(cards: [])), .zoom(99))
    }

    /// `pan` needs no card; the board's own pan takes the travel as it is.
    func testPanIsTheBoardsOwnPanWithNoTarget() {
        XCTAssertEqual(route(.pan(dx: 120, dy: -40.5)), .pan(CGVector(dx: 120, dy: -40.5)))
        XCTAssertEqual(route(.pan(dx: 0, dy: 3), context(cards: [])), .pan(CGVector(dx: 0, dy: 3)))
    }

    /// "Focus board plans one pointerdown".
    func testFocusWithNoCardIsThePressOnTheEmptyBoard() {
        XCTAssertEqual(route(.focus(card: nil)), .focusBoard)
        XCTAssertEqual(route(.focus(card: nil), context(cards: [])), .focusBoard)
    }

    /// `snapshot` reads state and `press` posts a chord to the window: neither
    /// has a card, so neither has a precondition here.
    func testSnapshotAndPressPassStraightThrough() {
        XCTAssertEqual(
            route(.snapshot(until: "viewport.zoom == 1", timeoutMs: 300), context(cards: [])),
            .snapshot(until: "viewport.zoom == 1", timeoutMs: 300)
        )
        XCTAssertEqual(route(.snapshot(until: nil, timeoutMs: nil)), .snapshot(until: nil, timeoutMs: nil))
        XCTAssertEqual(
            route(.press(combo: "cmd+q", holdMs: 300, ageMs: 5, busyMs: 7, repeats: 20), context(cards: [])),
            .press(combo: "cmd+q", holdMs: 300, ageMs: 5, busyMs: 7, repeats: 20)
        )
    }

    /// A newer CLI meeting this app: saying which verbs exist is more use than a
    /// routing error that blames the spelling of a card.
    func testAVerbThisBuildDoesNotKnowIsUnsupportedVerb() {
        let error = refusal(.unknown(type: "teleport"))
        XCTAssertEqual(error?.code, .unsupportedVerb)
        XCTAssertEqual(error?.message.contains("`teleport`"), true)
        XCTAssertEqual(
            error?.message.contains("snapshot, zoom, pan, focus, resize, type, key, press, board, click"), true)
    }

    // MARK: - board

    private var boards: DevRouting.Context { context(cards: [], boardIDs: ["board-0", "board-1"]) }

    /// The active board is answered before the known list is consulted.
    func testTheActiveBoardIsNotRefusedWhenTheKnownListIsEmpty() {
        var empty = boards
        empty.boardIDs = []
        XCTAssertEqual(route(.board(boardID: "board-0"), empty), .activeBoard("board-0"))
    }

    func testABoardThatIsKnownAndNotActiveIsSwitchedTo() {
        XCTAssertEqual(route(.board(boardID: "board-1"), boards), .switchBoard(to: "board-1"))
    }

    func testTheActiveBoardIsNotSwitchedTo() {
        XCTAssertEqual(route(.board(boardID: "board-0"), boards), .activeBoard("board-0"))
    }

    func testNoBoardIDMakesANewBoardFromTheActiveOne() {
        XCTAssertEqual(route(.board(boardID: nil), boards), .createBoard(from: "board-0"))
    }

    func testABoardTheAppDoesNotKnowIsRefusedNamingTheOnesItDoes() {
        for id in ["board-9", "", "Board-1", "board-1 ", "--new"] {
            let error = refusal(.board(boardID: id), boards)
            XCTAssertEqual(error?.code, .noSuchBoard, "\"\(id)\"")
            XCTAssertEqual(error?.extra, ["board_id": .string(id), "boards": ["board-0", "board-1"]], "\"\(id)\"")
        }
    }

    // MARK: - "Focus term plans pointer and mouse events"

    /// "Focus term plans pointer and mouse events".
    func testFocusOnATerminalIsThePressOnItsBody() {
        XCTAssertEqual(route(.focus(card: "t-1")), .focusTerminal(card: "t-1", takesKeys: true))
    }

    /// The Tauri driver does not refuse a culled terminal: the press selects
    /// its card, and the terminal's hidden text area ignores `focus()`, so the
    /// reply names the card as selected and the keys where they already were.
    /// A culled card is hidden here too, and the keys stay off it.
    func testACulledTerminalIsSelectedButDoesNotTakeTheKeys() {
        let terminal = { (frame: CGRect) in [Card(id: "t-1", kind: .term, frame: frame)] }
        let onScreen = CGRect(x: -200, y: -150, width: 400, height: 300)
        let pastTheEdge = CGRect(x: 600, y: 0, width: 400, height: 300)
        let aViewportAway = CGRect(x: 1_501, y: 0, width: 400, height: 300)
        let focus = DevRequest.focus(card: "t-1")
        XCTAssertEqual(route(focus, context(cards: terminal(onScreen))), .focusTerminal(card: "t-1", takesKeys: true))
        XCTAssertEqual(
            route(focus, context(cards: terminal(pastTheEdge))), .focusTerminal(card: "t-1", takesKeys: true))
        XCTAssertEqual(
            route(focus, context(cards: terminal(aViewportAway))), .focusTerminal(card: "t-1", takesKeys: false)
        )
    }

    /// A press on a terminal card's resize handle is a press on the card: the
    /// app selects it and hands its terminal the keys. On a culled card the
    /// drag still resizes, and the keys stay where they were.
    func testAResizeOfACulledCardDoesNotGiveItTheKeys() {
        let size = CGSize(width: 400, height: 300)
        let to = CGSize(width: 500, height: 350)
        let resize = DevRequest.resize(card: "t-1", w: 500, h: 350)
        let near = [Card(id: "t-1", kind: .term, frame: CGRect(origin: CGPoint(x: 600, y: 0), size: size))]
        let far = [Card(id: "t-1", kind: .term, frame: CGRect(origin: CGPoint(x: 1_501, y: 0), size: size))]
        XCTAssertEqual(route(resize, context(cards: near)), .resize(card: "t-1", from: size, to: to, takesKeys: true))
        XCTAssertEqual(route(resize, context(cards: far)), .resize(card: "t-1", from: size, to: to, takesKeys: false))
    }

    // MARK: - "Type and key target the right elements"

    /// "Type and key target the right elements".
    func testTypeAndKeyGoToTheFocusedTerminal() {
        let focused = context(keyboardFocus: "t-1")
        XCTAssertEqual(route(.type(card: "t-1", text: "hi"), focused), .type(card: "t-1", text: "hi"))
        guard case .key(card: "t-1", combo: "ctrl+c", let stroke) = route(.key(card: "t-1", combo: "ctrl+c"), focused)
        else {
            return XCTFail("ctrl+c did not route to a key stroke")
        }
        XCTAssertEqual(DevKeyCombo.parse("ctrl+c"), .stroke(stroke))
    }

    /// "Type and key target the right elements".
    /// A right-click is a mouse action on the terminal's grid, not a key: routing
    /// it as one would leave a caret where the scenario needs a Range.
    func testContextMenuIsARightClickNotAKey() {
        XCTAssertEqual(
            route(.key(card: "t-1", combo: "contextmenu"), context(keyboardFocus: "t-1")),
            .contextMenu(card: "t-1")
        )
    }

    // MARK: - "Resize targets the bottom-right handle"

    /// "Resize targets the bottom-right handle".
    func testResizeDragsTheCardFromItsCurrentSizeToTheRequestedOne() {
        XCTAssertEqual(
            route(.resize(card: "t-1", w: 800, h: 600), docs()),
            .resize(
                card: "t-1", from: CGSize(width: 400, height: 300), to: CGSize(width: 800, height: 600), takesKeys: true
            )
        )
    }

    /// #296: the request names the handle; the action carries it.
    func testAResizeDragsTheHandleItNames() {
        XCTAssertEqual(
            route(.resize(card: "t-1", w: 800, h: 600, handle: "top-left"), docs()),
            .resize(
                card: "t-1", from: CGSize(width: 400, height: 300), to: CGSize(width: 800, height: 600),
                takesKeys: true, handle: .topLeft
            )
        )
        XCTAssertEqual(
            route(.resize(card: "t-1", w: 800, h: 600), docs()),
            .resize(
                card: "t-1", from: CGSize(width: 400, height: 300), to: CGSize(width: 800, height: 600),
                takesKeys: true, handle: .bottomRight
            )
        )
    }

    func testAResizeNamingNoHandleIsRefused() {
        guard case .refused(let error) = route(.resize(card: "t-1", w: 800, h: 600, handle: "middle"), docs()) else {
            return XCTFail("an unknown handle was not refused")
        }
        XCTAssertEqual(error.code, .badRequest)
        XCTAssertTrue(error.message.contains("middle"), error.message)
    }

    // MARK: - "Card ids drop their kind prefix" the wire speaks bare ids

    /// "Card ids drop their kind prefix".
    /// The Tauri app's internal `term:`/`doc:` prefix is not an alias here: an id
    /// is the term id or the doc's path, or it names no card.
    func testABareIdResolvesAndAPrefixedOneDoesNot() {
        XCTAssertEqual(route(.focus(card: "t-1")), .focusTerminal(card: "t-1", takesKeys: true))
        XCTAssertEqual(refusal(.focus(card: "term:t-1"))?.code, .noSuchCard)
        XCTAssertEqual(refusal(.focus(card: "doc:/a/b.md"), docs())?.code, .noSuchCard)
    }

    // MARK: - "Unknown or hidden board card is refused"

    /// "Unknown or hidden board card is refused".
    func testAnUnknownCardIsRefusedForEveryVerbThatTakesOne() {
        let requests: [DevRequest] = [
            .focus(card: "t-9"),
            .type(card: "t-9", text: "x"),
            .key(card: "t-9", combo: "enter"),
            .resize(card: "t-9", w: 1, h: 1),
        ]
        for request in requests {
            let error = refusal(request)
            XCTAssertEqual(error?.code, .noSuchCard, "\(request)")
            XCTAssertEqual(error?.extra, ["card": "t-9"], "\(request)")
        }
    }

    /// "Unknown or hidden board card is refused".
    func testACardOnAnotherBoardIsRefusedTheSameWay() {
        XCTAssertEqual(refusal(.focus(card: "t-on-another-board"))?.code, .noSuchCard)
    }

    /// "Unknown or hidden board card is refused".
    /// An id names a card whole or not at all: a fragment of one, or nothing,
    /// must not resolve to whichever card happens to contain it.
    func testAPartialOrEmptyIdNamesNoCard() {
        for id in ["1", "t-", "t-1 ", "T-1", "b.md", "/a", ""] {
            XCTAssertEqual(refusal(.focus(card: id))?.code, .noSuchCard, "focus \"\(id)\"")
            XCTAssertEqual(refusal(.resize(card: id, w: 1, h: 1))?.code, .noSuchCard, "resize \"\(id)\"")
            XCTAssertEqual(
                refusal(.type(card: id, text: "x"), context(keyboardFocus: id))?.code, .noSuchCard, "type \"\(id)\""
            )
        }
    }

    // MARK: - "Unfocused card gives not focused error" type/key require focus to already be right

    /// "Unfocused card gives not focused error".
    /// A passing verb proves focus rather than establishing it.
    func testTypeAndKeyAreRefusedWhenKeyboardFocusIsElsewhere() {
        let requests: [DevRequest] = [.type(card: "t-1", text: "x"), .key(card: "t-1", combo: "enter")]
        for request in requests {
            for focus in [nil, "/a/b.md", "t-2"] {
                let error = refusal(request, context(keyboardFocus: focus))
                XCTAssertEqual(error?.code, .notFocused, "\(request) with focus on \(focus ?? "nothing")")
                XCTAssertEqual(error?.extra, ["card": "t-1"])
            }
        }
    }

    /// "Unfocused card gives not focused error".
    /// The precondition outranks the argument: a caller fixing both gets one
    /// error at a time, in that order.
    func testFocusIsCheckedBeforeTheComboIsParsed() {
        XCTAssertEqual(refusal(.key(card: "t-1", combo: "frobnicate"))?.code, .notFocused)
        XCTAssertEqual(refusal(.key(card: "t-1", combo: "contextmenu"))?.code, .notFocused)
        XCTAssertEqual(refusal(.key(card: "t-1", combo: "cmd+c"))?.code, .notFocused)
    }

    func testAFocusedTerminalStillRefusesAComboOutsideTheGrammar() {
        let focused = context(keyboardFocus: "t-1")
        let bad = refusal(.key(card: "t-1", combo: "frobnicate"), focused)
        XCTAssertEqual(bad?.code, .badCombo)
        XCTAssertEqual(bad?.extra, ["combo": "frobnicate"])
        XCTAssertEqual(refusal(.key(card: "t-1", combo: "cmd+c"), focused)?.code, .unsupportedCombo)
        XCTAssertEqual(refusal(.key(card: "t-1", combo: "a"), focused)?.code, .unsupportedCombo)
    }

    // MARK: - "Doc card verbs give unsupported kind" doc cards take focus, but cannot be typed into or keyed

    /// "Doc card verbs give unsupported kind".
    func testTypeAndKeyOnADocCardAreUnsupportedCardKind() {
        let requests: [DevRequest] = [.type(card: "/a/b.md", text: "x"), .key(card: "/a/b.md", combo: "enter")]
        for request in requests {
            let error = refusal(request)
            XCTAssertEqual(error?.code, .unsupportedCardKind, "\(request)")
            XCTAssertEqual(error?.extra, ["card": "/a/b.md"])
        }
    }

    /// "Doc card verbs give unsupported kind".
    /// A doc card can legitimately hold keyboard focus, so checking focus first
    /// would make the error depend on where focus happens to be, which is not a
    /// property of the request.
    func testTheKindIsCheckedBeforeTheFocusPrecondition() {
        XCTAssertEqual(
            refusal(.type(card: "/a/b.md", text: "x"), context(keyboardFocus: "/a/b.md"))?.code,
            .unsupportedCardKind
        )
        XCTAssertEqual(
            refusal(.key(card: "/a/b.md", combo: "frobnicate"), context(keyboardFocus: "/a/b.md"))?.code,
            .unsupportedCardKind
        )
    }

    /// "Doc card verbs give unsupported kind".
    func testADocCardStillResizes() {
        XCTAssertEqual(
            route(.resize(card: "/a/b.md", w: 1, h: 2)),
            .resize(
                card: "/a/b.md", from: CGSize(width: 1, height: 1), to: CGSize(width: 1, height: 2), takesKeys: true)
        )
    }

    // MARK: - "Focus on doc cards plans and culls" (2609.0018) focus on a doc card, per kind

    /// "Focus on doc cards plans and culls".
    func testAMarkdownCardIsSelectedAndKeyboardFocusDropped() {
        XCTAssertEqual(route(.focus(card: "/a/b.md"), docs()), .focusMarkdown(card: "/a/b.md"))
    }

    /// "Focus on doc cards plans and culls".
    func testAnHTMLCardIsSelectedBorrowedAndItsDocumentFocused() {
        XCTAssertEqual(route(.focus(card: "/a/c.html"), docs()), .focusHTML(card: "/a/c.html", borrow: true))
    }

    /// "Focus on doc cards plans and culls".
    func testTheExtensionDecidesTheKindIgnoringCase() {
        XCTAssertEqual(route(.focus(card: "/a/C.HTM"), docs()), .focusHTML(card: "/a/C.HTM", borrow: true))
    }

    /// "Focus on doc cards plans and culls".
    /// The borrow gesture on a card that is already borrowed would land inside
    /// its document, so the route says whether it is still owed.
    func testAnAlreadyBorrowedCardIsNotBorrowedAgain() {
        XCTAssertEqual(
            route(.focus(card: "/a/c.html"), docs(borrowed: "/a/c.html")),
            .focusHTML(card: "/a/c.html", borrow: false)
        )
        XCTAssertEqual(
            route(.focus(card: "/a/c.html"), docs(borrowed: "/a/C.HTM")),
            .focusHTML(card: "/a/c.html", borrow: true)
        )
    }

    /// "Focus on doc cards plans and culls".
    /// Kept region for this context: x in (−1500, 1500), y in (−1200, 1200).
    func testACulledHTMLCardIsCardHidden() {
        let far = CGRect(x: 10_000, y: 0, width: 400, height: 300)
        let error = refusal(.focus(card: "/a/c.html"), docs(html: far))
        XCTAssertEqual(error?.code, .cardHidden)
        XCTAssertEqual(error?.extra, ["card": "/a/c.html"])
    }

    /// "Focus on doc cards plans and culls".
    /// Inside ±1500 but outside ±1200 and ±500: the predicate is the one the
    /// board culls with — width and height not swapped, one-viewport margin kept.
    func testAnHTMLCardInTheCullMarginStillTakesFocus() {
        let edge = CGRect(x: 1300, y: 0, width: 400, height: 300)
        XCTAssertEqual(route(.focus(card: "/a/c.html"), docs(html: edge)), .focusHTML(card: "/a/c.html", borrow: true))
        let below = CGRect(x: 0, y: 1300, width: 400, height: 300)
        XCTAssertEqual(refusal(.focus(card: "/a/c.html"), docs(html: below))?.code, .cardHidden)
    }

    /// "Focus on doc cards plans and culls".
    /// The kept region is the board's own: it widens as the board zooms out and
    /// follows the viewport's centre, so `zoom` can bring a refused card back.
    func testTheCullFollowsTheViewportsZoomAndCentre() {
        let cards = [Card(id: "/a/c.html", kind: .doc, frame: CGRect(x: 2500, y: 0, width: 400, height: 300))]
        let focus = DevRequest.focus(card: "/a/c.html")
        XCTAssertEqual(refusal(focus, context(cards: cards, zoom: 1, center: .zero))?.code, .cardHidden)
        XCTAssertEqual(
            route(focus, context(cards: cards, zoom: 0.5, center: .zero)), .focusHTML(card: "/a/c.html", borrow: true)
        )
        XCTAssertEqual(
            route(focus, context(cards: cards, zoom: 1, center: CGPoint(x: 2500, y: 0))),
            .focusHTML(card: "/a/c.html", borrow: true)
        )
        XCTAssertEqual(
            refusal(focus, context(cards: cards, zoom: 1, center: CGPoint(x: 0, y: 2500)))?.code, .cardHidden)
    }

    /// "Focus on doc cards plans and culls".
    func testCardHiddenIsFocusOnAnHTMLCardAndNothingElse() {
        let far = CGRect(x: 10_000, y: 0, width: 400, height: 300)
        XCTAssertEqual(route(.focus(card: "/a/b.md"), docs(markdown: far)), .focusMarkdown(card: "/a/b.md"))
        XCTAssertEqual(
            route(.focus(card: "t-1"), context(cards: [Card(id: "t-1", kind: .term, frame: far)])),
            .focusTerminal(card: "t-1", takesKeys: false)
        )
        XCTAssertEqual(refusal(.type(card: "/a/c.html", text: "x"), docs(html: far))?.code, .unsupportedCardKind)
        XCTAssertEqual(refusal(.key(card: "/a/c.html", combo: "enter"), docs(html: far))?.code, .unsupportedCardKind)
        XCTAssertEqual(
            route(.resize(card: "/a/c.html", w: 1, h: 1), docs(html: far)),
            .resize(card: "/a/c.html", from: far.size, to: CGSize(width: 1, height: 1), takesKeys: false)
        )
    }

    /// "Focus on doc cards plans and culls".
    func testTypeAndKeyAreRefusedOnEitherDocKind() {
        for card in ["/a/b.md", "/a/c.html"] {
            XCTAssertEqual(refusal(.type(card: card, text: "x"), docs())?.code, .unsupportedCardKind, card)
            XCTAssertEqual(refusal(.key(card: card, combo: "enter"), docs())?.code, .unsupportedCardKind, card)
        }
    }

    // MARK: - 2611.0015 click

    private typealias Control = DevClick.Control

    private let allChoices: [RestoreCard.Choice.Action] = [.resumeAll, .perCard, .skipAll]

    private func clickContext(
        controls: [Control] = [.panel(.resume), .panel(.skip), .resumeChip], frame: CGRect? = nil,
        restoreCard: [RestoreCard.Choice.Action]? = nil
    ) -> DevRouting.Context {
        var context = context(cards: [
            Card(id: "t-1", kind: .term, frame: frame ?? self.frame, controls: controls),
            Card(id: "/a/b.md", kind: .doc, frame: self.frame),
        ])
        context.restoreCard = restoreCard
        return context
    }

    private let culled = CGRect(x: 10_000, y: 0, width: 400, height: 300)

    private func click(_ card: String?, _ control: String) -> DevRequest { .click(card: card, control: control) }

    /// "Dev click wire frames match in both codecs".
    func testClickIsAnImplementedVerb() {
        XCTAssertTrue(DevRouting.implementedVerbs.contains("click"))
    }

    /// "Dev click routes to visible controls".
    func testEachPresentControlOfAVisibleTerminalIsClicked() {
        for control in [Control.panel(.resume), .panel(.skip), .resumeChip] {
            XCTAssertEqual(route(click("t-1", control.rawValue), clickContext()), .click(card: "t-1", control: control))
        }
    }

    /// "Dev click routes to visible controls".
    func testEachRestoreCardControlIsClickedWhileTheCardShowsItsChoices() {
        let up = clickContext(restoreCard: allChoices)
        for control in [Control.restore(.resumeAll), .restore(.perCard), .restore(.skipAll), .veil] {
            XCTAssertEqual(route(click(nil, control.rawValue), up), .click(card: nil, control: control))
        }
        let plain = clickContext(restoreCard: [])
        XCTAssertEqual(route(click(nil, "veil"), plain), .click(card: nil, control: .veil))
    }

    /// "Dev click refuses an unknown control name".
    func testAControlNotInTheTargetsSetIsABadRequestNamingTheSet() {
        let up = clickContext(restoreCard: allChoices)
        let cardSet = "resume, skip, resume_chip"
        let restoreSet = "resume_all, decide_per_card, skip_all, veil"
        for (request, names) in [
            (click("t-1", "nonsense"), cardSet), (click("t-1", "resume_all"), cardSet),
            (click(nil, "resume"), restoreSet),
        ] {
            let error = refusal(request, up)
            XCTAssertEqual(error?.code, .badRequest, "\(request)")
            XCTAssertEqual(error?.message.contains(names), true, "\(request): \(error?.message ?? "")")
        }
    }

    /// "Dev click refuses an unknown control name".
    func testTheNameIsCheckedBeforeTheCardIsLookedUp() {
        XCTAssertEqual(refusal(click("nope", "nonsense"), clickContext())?.code, .badRequest)
    }

    private func absent(
        _ request: DevRequest, _ context: DevRouting.Context, card: JSONValue, present: [String],
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let error = refusal(request, context, file: file, line: line)
        XCTAssertEqual(error?.code, .noSuchControl, file: file, line: line)
        guard case .click(_, let control) = request else { return XCTFail(file: file, line: line) }
        XCTAssertEqual(error?.extra["card"], card, file: file, line: line)
        XCTAssertEqual(error?.extra["control"], .string(control), file: file, line: line)
        XCTAssertEqual(error?.extra["present"], .array(present.map(JSONValue.string)), file: file, line: line)
    }

    /// "Dev click reports an absent control".
    func testAnAbsentControlOfACardIsNoSuchControlNamingWhatIsPresent() {
        absent(click("t-1", "resume"), clickContext(controls: []), card: "t-1", present: [])
        absent(
            click("t-1", "resume"), clickContext(controls: [.panel(.skip), .resumeChip]), card: "t-1",
            present: ["skip", "resume_chip"])
        absent(
            click("t-1", "resume_chip"), clickContext(controls: [.panel(.resume), .panel(.skip)]), card: "t-1",
            present: ["resume", "skip"])
    }

    /// "Dev click reports an absent control".
    func testAnAbsentRestoreCardControlIsNoSuchControlWithANullCard() {
        absent(click(nil, "skip_all"), clickContext(), card: .null, present: [])
        absent(
            click(nil, "skip_all"), clickContext(restoreCard: []),
            card: .null, present: ["veil"]
        )
    }

    /// "Dev click refusal order".
    func testAnUnknownCardThenADocCardAreRefusedFirst() {
        XCTAssertEqual(refusal(click("nope", "resume"), clickContext())?.code, .noSuchCard)
        XCTAssertEqual(refusal(click("/a/b.md", "resume"), clickContext())?.code, .unsupportedCardKind)
        XCTAssertEqual(refusal(click("nope", "resume"), clickContext(restoreCard: allChoices))?.code, .noSuchCard)
        XCTAssertEqual(
            refusal(click("/a/b.md", "resume"), clickContext(restoreCard: allChoices))?.code, .unsupportedCardKind)
    }

    /// "Dev click refusal order".
    func testTheRestoreCardCoversEveryCardControlBeforeItsPresenceIsAsked() {
        let up = allChoices
        for controls in [[Control.panel(.resume), .panel(.skip)], []] {
            let error = refusal(click("t-1", "resume"), clickContext(controls: controls, restoreCard: up))
            XCTAssertEqual(error?.code, .controlCovered, "\(controls)")
            XCTAssertEqual(error?.extra["card"], "t-1")
            XCTAssertEqual(error?.extra["control"], "resume")
        }
    }

    /// "Dev click refusal order".
    func testACulledCardIsCardHiddenOnlyWhenTheControlIsPresent() {
        XCTAssertEqual(refusal(click("t-1", "resume"), clickContext(frame: culled))?.code, .cardHidden)
        XCTAssertEqual(
            refusal(click("t-1", "resume"), clickContext(controls: [.panel(.skip)], frame: culled))?.code,
            .noSuchControl)
        XCTAssertEqual(route(click("t-1", "resume"), clickContext()), .click(card: "t-1", control: .panel(.resume)))
    }

    // MARK: - messages

    func testEachRoutingRefusalSaysWhatWouldFixIt() {
        XCTAssertEqual(refusal(.focus(card: "t-9"))?.message, "no card with that id on the active board")
        XCTAssertEqual(
            refusal(.type(card: "t-1", text: "x"))?.message,
            "that card does not hold keyboard focus; `tarmac dev focus <card>` first"
        )
        XCTAssertEqual(
            refusal(.type(card: "/a/b.md", text: "x"))?.message,
            "doc cards take `focus`, but cannot be typed into or keyed"
        )
        let far = CGRect(x: 10_000, y: 0, width: 400, height: 300)
        let hidden = refusal(.focus(card: "/a/c.html"), docs(html: far))?.message
        XCTAssertEqual(hidden?.contains("zoom out"), true)
        XCTAssertEqual(hidden?.contains("`tarmac dev pan <dx> <dy>`"), true, hidden ?? "")
    }

    // MARK: - two forms of one name (spec 2611.0034)

    func testDevFocusGoesToTheCardOfTheSameBytes() {
        let htmlNFC = "/v/\u{e9}/a.html"
        let htmlNFD = "/v/e\u{301}/a.html"
        let context = context(
            cards: [Card(id: htmlNFC, kind: .doc, frame: frame), Card(id: htmlNFD, kind: .doc, frame: frame)],
            borrowed: htmlNFC
        )
        guard case .focusHTML(let card, let borrow) = route(.focus(card: htmlNFD), context) else {
            return XCTFail("not routed to an HTML focus: \(route(.focus(card: htmlNFD), context))")
        }
        XCTAssertEqual(Array(card.utf8), Array(htmlNFD.utf8))
        XCTAssertTrue(borrow)
    }
}
