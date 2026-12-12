import XCTest

@testable import TarmacKit

final class OpenCapturesTests: XCTestCase {
    /// 2612.0002 "Removed card ends its captures without reply": the card's
    /// captures, and only those, once; a board removed ends all of its own.
    func testRemovedCardEndsItsCapturesWithoutReply() {
        var open = OpenCaptures<String>()
        _ = open.opened("a1", boardID: "board-1", path: "/a.html")
        _ = open.opened("a2", boardID: "board-1", path: "/a.html")
        _ = open.opened("b", boardID: "board-1", path: "/b.md")
        _ = open.opened("other board", boardID: "board-2", path: "/a.html")
        let closed = open.opened("closed", boardID: "board-1", path: "/a.html")
        open.closed(closed)

        XCTAssertEqual(open.cardRemoved(boardID: "board-1", path: "/a.html"), ["a1", "a2"])
        XCTAssertEqual(open.cardRemoved(boardID: "board-1", path: "/a.html"), [], "once")
        XCTAssertEqual(open.boardRemoved("board-1"), ["b"])
        XCTAssertEqual(open.boardRemoved("board-1"), [], "once")
        XCTAssertEqual(open.linkDropped(), ["other board"])
    }

    /// 2612.0002 "Removed card ends its captures without reply": a card whose
    /// path differs only in Unicode form is another card, as `DocPath` holds.
    func testARemovedCardLeavesTheCardOfTheOtherUnicodeForm() {
        var open = OpenCaptures<String>()
        _ = open.opened("composed", boardID: "board-1", path: "/caf\u{E9}.md")
        _ = open.opened("decomposed", boardID: "board-1", path: "/cafe\u{301}.md")

        XCTAssertEqual(open.cardRemoved(boardID: "board-1", path: "/caf\u{E9}.md"), ["composed"])
    }

    /// 2612.0002 "Dropped link ends every capture without reply".
    func testDroppedLinkEndsEveryCaptureWithoutReply() {
        var open = OpenCaptures<String>()
        _ = open.opened("a", boardID: "board-1", path: "/a.html")
        _ = open.opened("b", boardID: "board-2", path: "/b.md")
        let closed = open.opened("closed", boardID: "board-1", path: "/c.html")
        open.closed(closed)

        XCTAssertEqual(open.linkDropped(), ["a", "b"])
        XCTAssertEqual(open.linkDropped(), [], "once")
    }
}
