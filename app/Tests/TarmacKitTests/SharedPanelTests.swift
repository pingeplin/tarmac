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
        let downloading = UpdatePanel(title: "downloading", progress: .moving, buttons: [.cancel])
        for update in [nil, latest, offer, downloading] {
            XCTAssertEqual(shared(.blocked).panel(over: update), CommandLineTool.Message.blocked.panel)
        }
    }

    func testOKOnAMessageDoesNotCloseTheResultUnderIt() {
        var panel = shared(.installed)

        XCTAssertTrue(panel.takes(.ok))
        XCTAssertEqual(panel.panel(over: latest), latest)
        XCTAssertFalse(panel.takes(.ok))
    }

    func testTheUpdateGoesOnUnderAMessage() {
        var notice = UpdateNotice(current: "0.29.0")
        notice.handle(.asked)
        notice.handle(.checkStarted)
        var panel = shared(.installed)

        notice.handle(.found(version: "0.30.0", byUser: true))
        XCTAssertEqual(
            panel.panel(over: notice.panel(runningTerminals: 1)), CommandLineTool.Message.installed.panel)

        XCTAssertTrue(panel.takes(.ok))
        XCTAssertEqual(panel.panel(over: notice.panel(runningTerminals: 1))?.buttons, [.update, .later, .skip])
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
