import XCTest

@testable import TarmacKit

/// Spec 2612.0006, *What the panel says*: the buttons.
final class UpdatePanelTests: XCTestCase {
    func testTheButtonsReadAsApprovedAndTheAnswerIsTheStrongOne() {
        let buttons: [UpdatePanel.Button] = [.update, .later, .skip, .cancel, .ok]

        XCTAssertEqual(buttons.map(\.title), ["Update", "Later", "Skip This Version", "Cancel", "OK"])
        XCTAssertEqual(buttons.filter(\.isMain), [.update, .ok])
    }
}
