import TarmacKit
import XCTest

/// The memory and energy a process uses (spec 2611.0004).
final class ProcessUsageTests: XCTestCase {
    /// "Own process has a footprint".
    func testThisProcessHasAFootprint() throws {
        let usage = try XCTUnwrap(ProcessUsage.of(getpid()))
        XCTAssertGreaterThan(usage.footprint, 0)
    }

    /// "Work uses energy".
    func testWorkInThisProcessRaisesItsEnergy() throws {
        let before = try XCTUnwrap(ProcessUsage.of(getpid())).energyNJ
        let deadline = Date(timeIntervalSinceNow: 10)
        while Date() < deadline {
            if try XCTUnwrap(ProcessUsage.of(getpid())).energyNJ > before { return }
        }
        XCTFail("the energy stayed at \(before) nJ")
    }

    /// "Unknown pid has no usage".
    /// -1 names no process, and neither does a pid past macOS's `kern.maxproc`
    /// range (pids stay under 100,000).
    func testAPidThatNamesNoProcessHasNone() {
        XCTAssertNil(ProcessUsage.of(-1))
        XCTAssertNil(ProcessUsage.of(99_999_999))
    }
}
