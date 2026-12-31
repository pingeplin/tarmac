import TarmacKit
import XCTest

/// The time the window was visible and the time it was not (spec 2611.0004).
final class WindowTimeTests: XCTestCase {
    /// "Time goes to the state the window was in".
    func testEachStretchCountsForTheStateTheWindowWasIn() {
        var time = WindowTime(isVisible: false, atNs: 100)

        time.observe(isVisible: true, atNs: 103)
        time.observe(isVisible: false, atNs: 120)
        time.observe(isVisible: true, atNs: 220)

        XCTAssertEqual(time.visibleNs, 17)
        XCTAssertEqual(time.hiddenNs, 103)
    }

    /// "The same state again only counts on".
    func testTheSameStateSeenAgainCountsEachStretchOnce() {
        var time = WindowTime(isVisible: true, atNs: 0)

        time.observe(isVisible: true, atNs: 5)
        time.observe(isVisible: true, atNs: 12)

        XCTAssertEqual(time.visibleNs, 12)
        XCTAssertEqual(time.hiddenNs, 0)
    }
}
