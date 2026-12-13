import XCTest

@testable import TarmacKit

final class CapturePlanTests: XCTestCase {
    private let path = "/w/doc.html"

    /// The boards the app has built, each with whether it has a card for
    /// the path; a board's card is named after the board.
    private func find(_ boardIDs: [String], built: [String: Bool]) -> CapturePlan.Outcome<String> {
        CapturePlan.find(path: path, boardIDs: boardIDs) { id in
            built[id].map { $0 ? .withCard("card on \(id)") : .withoutCard } ?? .notBuilt
        }
    }

    /// A board not built in this session is not asked whether it has the card.
    func testABoardIsNotBuiltWithCardOrWithout() {
        var asked = false
        XCTAssertEqual(
            CapturePlan.Board(
                built: false,
                card: {
                    asked = true
                    return "card"
                }()), .notBuilt)
        XCTAssertFalse(asked)
        XCTAssertEqual(CapturePlan.Board<String>(built: true, card: nil), .withoutCard)
        XCTAssertEqual(CapturePlan.Board(built: true, card: "card"), .withCard("card"))
    }

    /// 2612.0002 "App takes the first built board".
    func testAppTakesTheFirstBuiltBoard() {
        XCTAssertEqual(
            find(["board-2", "board-1", "board-0"], built: ["board-1": true, "board-0": true]),
            .card(boardID: "board-1", "card on board-1"))
        XCTAssertEqual(
            find(["board-2", "board-1", "board-0"], built: ["board-1": false, "board-0": true]),
            .card(boardID: "board-0", "card on board-0"))
    }

    /// 2612.0002 "App refuses a path with no card".
    func testAppRefusesAPathWithNoCard() {
        XCTAssertEqual(
            find(["board-0", "board-1"], built: ["board-0": false, "board-1": false]),
            .refuse("not an open doc: /w/doc.html"))
    }

    /// 2612.0002 "Built board without the card refuses".
    func testBuiltBoardWithoutTheCardRefuses() {
        XCTAssertEqual(
            find(["board-1", "board-2"], built: ["board-1": false]), .refuse("not an open doc: /w/doc.html"))
    }

    /// 2612.0002 "App refuses a board never built".
    func testAppRefusesABoardNeverBuilt() {
        XCTAssertEqual(
            find(["board-1"], built: [:]),
            .refuse(
                "/w/doc.html is on board board-1, which has not been shown since Tarmac started; show it once, then retry"
            ))
        XCTAssertEqual(
            find(["board-3", "board-1"], built: ["board-0": true]),
            .refuse(
                "/w/doc.html is on board board-3, which has not been shown since Tarmac started; show it once, then retry"
            ))
    }
}
