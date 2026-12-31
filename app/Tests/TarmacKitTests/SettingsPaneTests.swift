import XCTest

@testable import TarmacKit

/// 2610.0007, 2611.0025: the sections of the Settings window.
final class SettingsPaneTests: XCTestCase {
    /// "Settings panes are Fonts and Theme"; 2611.0025 "Settings panes list Fonts Theme Documents"; 2612.0006 "The Settings window has the Updates pane last"
    func testS19ThePanesInOrderAndTitled() {
        XCTAssertEqual(SettingsPane.allCases, [.fonts, .theme, .documents, .updates])
        XCTAssertEqual(SettingsPane.allCases.map(\.title), ["Fonts", "Theme", "Documents", "Updates"])
    }
}
