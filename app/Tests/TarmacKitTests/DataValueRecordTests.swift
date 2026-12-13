import XCTest

@testable import TarmacKit

final class DataValueRecordTests: XCTestCase {
    /// 2612.0002 "Data value equal to last is not delivered".
    func testDataValueEqualToLastIsNotDelivered() {
        var record = DataValueRecord()
        XCTAssertTrue(record.deliver("V", captureOnly: false), "a file_event's read")
        XCTAssertFalse(record.deliver("V", captureOnly: true), "the capture's read of the same value")
        XCTAssertTrue(record.deliver("W", captureOnly: true), "the capture's read of another value")
        XCTAssertFalse(record.deliver("W", captureOnly: true), "that value is the last now")
        XCTAssertTrue(record.deliver("W", captureOnly: false), "a file_event's read of the last value")

        record.reloaded()
        XCTAssertTrue(record.deliver("W", captureOnly: true), "the first value of a new load")
    }

    /// A refused read gives nothing: whether the page has a value is what
    /// decides a capture's refusal.
    func testTheRecordKnowsWhetherTheLoadHasAValue() {
        var record = DataValueRecord()
        XCTAssertFalse(record.hasValue)
        _ = record.deliver("V", captureOnly: true)
        XCTAssertTrue(record.hasValue)
        record.reloaded()
        XCTAssertFalse(record.hasValue)
    }
}
