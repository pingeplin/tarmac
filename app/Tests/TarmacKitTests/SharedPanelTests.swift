import XCTest

@testable import TarmacKit

/// Spec 2612.0007, D10.
final class SharedPanelTests: XCTestCase {
    private let latest = UpdatePanel(title: "latest", buttons: [.ok])
    private let offer = UpdatePanel(title: "offer", buttons: [.update, .later, .skip])

    private func shared(_ message: CommandLineTool.Message?) -> SharedPanel {
        var shared = SharedPanel()
        shared.message = message
        return shared
    }

    func testAMessageLiesOverEveryUpdatePanel() {
        for update in [nil, latest, offer] {
            XCTAssertEqual(shared(.blocked).panel(over: update), CommandLineTool.Message.blocked.panel)
        }
    }

    func testOKOnAMessageDoesNotCloseTheResultUnderIt() {
        var panel = shared(.installed)

        XCTAssertTrue(panel.takes(.ok))
        XCTAssertEqual(panel.panel(over: latest), latest)
        XCTAssertFalse(panel.takes(.ok))
    }

    func testWithoutAMessageThePanelIsTheUpdates() {
        var panel = shared(nil)

        XCTAssertEqual(panel.panel(over: offer), offer)
        XCTAssertNil(panel.panel(over: nil))
        for button: UpdatePanel.Button in [.update, .later, .skip, .cancel, .ok] {
            XCTAssertFalse(panel.takes(button))
        }
    }
}
