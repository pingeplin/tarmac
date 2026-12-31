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
        try XCTSkipIf(isVirtualMachine, "macOS counts no energy in a virtual machine")
        let before = try XCTUnwrap(XCTUnwrap(ProcessUsage.of(getpid())).energyNJ)
        let deadline = Date(timeIntervalSinceNow: 10)
        while Date() < deadline {
            if try XCTUnwrap(XCTUnwrap(ProcessUsage.of(getpid())).energyNJ) > before { return }
        }
        XCTFail("the energy stayed at \(before) nJ")
    }

    /// "Energy that is not counted is not 0". It can fail only where macOS
    /// counts none, as on a CI runner.
    func testTheEnergyIsNeverGivenAs0() throws {
        XCTAssertNotEqual(try XCTUnwrap(ProcessUsage.of(getpid())).energyNJ, 0)
    }

    private var isVirtualMachine: Bool {
        var present: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("kern.hv_vmm_present", &present, &size, nil, 0) == 0 && present == 1
    }

    /// "Unknown pid has no usage".
    /// -1 names no process, and neither does a pid past macOS's `kern.maxproc`
    /// range (pids stay under 100,000).
    func testAPidThatNamesNoProcessHasNone() {
        XCTAssertNil(ProcessUsage.of(-1))
        XCTAssertNil(ProcessUsage.of(99_999_999))
    }
}
