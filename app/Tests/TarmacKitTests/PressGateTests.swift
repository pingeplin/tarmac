import XCTest

@testable import TarmacKit

/// Spec 2612.0006, D13.
final class PressGateTests: XCTestCase {
    private func gate(_ shown: (buttons: [UpdatePanel.Button], at: TimeInterval)...) -> PressGate {
        var gate = PressGate()
        for (buttons, now) in shown { gate.show(buttons, at: now) }
        return gate
    }

    func testAPressRightAfterTheButtonsChangeDoesNothing() {
        let found = gate(([.cancel], 0), ([.update, .later, .skip], 10))
        XCTAssertFalse(found.takes(at: 10.1), "meant for Cancel, lands on Update")
        XCTAssertFalse(found.takes(at: 10.49))
        XCTAssertTrue(found.takes(at: 10.5))

        XCTAssertFalse(
            gate(([.update, .later, .skip], 0), ([.cancel], 10)).takes(at: 10.2), "a double click on Update")
    }

    /// A click that waited in a busy app is older than the change it is handled after.
    func testAPressFromBeforeTheChangeDoesNothing() {
        let found = gate(([.cancel], 0), ([.update, .later, .skip], 10))

        XCTAssertFalse(found.takes(at: 9.9))
        XCTAssertFalse(found.takes(at: 5))
    }

    func testAPanelThatOpensAgainStartsTheTimeAgain() {
        XCTAssertFalse(gate(([.cancel], 0), ([], 10), ([.cancel], 10.1)).takes(at: 10.2))
    }

    func testNewTextOverTheSameButtonsKeepsThem() {
        let downloading = gate(([.cancel], 0), ([.cancel], 10), ([.cancel], 10.4))

        XCTAssertTrue(downloading.takes(at: 10.41))
    }
}
