import XCTest

@testable import TarmacKit

final class LoadCountTests: XCTestCase {
    func testOnlyTheLastLoadIsCurrent() {
        var loads = LoadCount()
        let first = loads.next()
        XCTAssertTrue(loads.isCurrent(first))

        let second = loads.next()
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(loads.isCurrent(first), "the load that was replaced")
        XCTAssertTrue(loads.isCurrent(second))
    }

    /// A word that comes before anything was loaded is for no load.
    func testNothingIsCurrentBeforeTheFirstLoad() {
        let loads = LoadCount()
        for number in [-1, 0, 1] {
            XCTAssertFalse(loads.isCurrent(number), "\(number)")
        }
    }

    /// 2612.0002 "Dev snapshot reports cull state and loads": the number of
    /// the current load, 0 before the first.
    func testTheCurrentNumberIsTheCountOfLoads() {
        var loads = LoadCount()
        XCTAssertEqual(loads.current, 0)
        _ = loads.next()
        _ = loads.next()
        XCTAssertEqual(loads.current, 2)
    }
}
