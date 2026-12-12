import Foundation
import XCTest

@testable import TarmacKit

final class FileMtimeMsTests: XCTestCase {
    /// 2612.0002 "Mtime in ms matches the daemon rule".
    func testMtimeInMsMatchesTheDaemonRule() {
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: 1_700_000_000, tv_nsec: 123_999_000)), 1_700_000_000_123)
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: -1, tv_nsec: 999_500_000)), 0, "0.0005 s before 1970")
        let pastLimit = Int(UInt64.max / 1000) + 1
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: pastLimit, tv_nsec: 0)), 0, "past the u64 ms limit")
        XCTAssertEqual(FileMtimeMs.of(timespec(tv_sec: Int.max, tv_nsec: 999_999_999)), 0, "the largest time")
        XCTAssertEqual(
            FileMtimeMs.of(timespec(tv_sec: Int(UInt64.max / 1000), tv_nsec: 615_999_999)), UInt64.max,
            "the last ms that fits")
    }
}
