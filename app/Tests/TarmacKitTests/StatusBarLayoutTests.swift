import XCTest

@testable import TarmacKit

final class StatusBarLayoutTests: XCTestCase {
    func testTheLinksReasonGivesWayToTheMark() {
        func width(_ text: Double, room: Double, mark: Double?) -> Double {
            StatusBarLayout.linkWidth(text: text, room: room, gap: 8, mark: mark)
        }
        XCTAssertEqual(width(300, room: 400, mark: 120), 272)
        XCTAssertEqual(width(50, room: 400, mark: 120), 50)
        XCTAssertEqual(width(50, room: 100, mark: 120), 0)
        XCTAssertEqual(width(500, room: 400, mark: nil), 400)
        XCTAssertEqual(width(50, room: -10, mark: nil), 0)
    }
}
