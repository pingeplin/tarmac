import XCTest

@testable import TarmacKit

final class MoveFirstTests: XCTestCase {
    func testACopyOnAReadOnlyDiskMustBeMoved() {
        XCTAssertTrue(MoveFirst.isNeeded(bundle: "/bin"), "the system disk is read-only on every Mac")
    }

    func testACopyOnAWritableDiskStarts() {
        XCTAssertFalse(MoveFirst.isNeeded(bundle: NSTemporaryDirectory()))
    }

    func testACopyWhoseDiskCannotBeReadStarts() {
        XCTAssertFalse(MoveFirst.isNeeded(bundle: "/no/such/Tarmac.app"))
    }

    func testWhatItSays() {
        XCTAssertEqual(MoveFirst.title, CommandLineTool.Message.notInApplications.panel.title)
        XCTAssertEqual(MoveFirst.title, "Move Tarmac to the Applications folder first.")
        XCTAssertEqual(MoveFirst.body, "Drag Tarmac onto the Applications folder, then open it from there.")
        XCTAssertEqual(MoveFirst.button, "Quit")
    }
}
