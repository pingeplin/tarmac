import XCTest

@testable import TarmacKit

/// 2611.0015 D16, narrowed by 2612.0003: the controls `tarmac dev click`
/// names, which of them a card shows, and what a click answers.
final class DevClickTests: XCTestCase {
    func testACardHasOneControlTheResumeChip() {
        XCTAssertEqual(DevClick.Control.allCases.map(\.rawValue), ["resume_chip"])
        for removed in ["resume", "skip", "resume_all", "decide_per_card", "skip_all", "veil"] {
            XCTAssertNil(DevClick.Control(rawValue: removed), removed)
        }
    }

    func testTheChipIsPresentOnlyWhileItShows() {
        XCTAssertEqual(DevClick.present(chip: ResumeHeaderChip.model(cmd: "echo HI", dead: false)), [.resumeChip])
        XCTAssertEqual(DevClick.present(chip: nil), [])
    }

    func testTheReplyNamesTheControlAndTheFocusAfterIt() {
        let reply = DevClick.reply(card: "t-1", control: .resumeChip, selectedCard: "t-1", keyboardFocus: .none)
        guard case .object(let fields) = reply else { return XCTFail("\(reply)") }
        XCTAssertEqual(fields["card"], "t-1")
        XCTAssertEqual(fields["control"], "resume_chip")
        XCTAssertEqual(fields["focused_card"], "t-1")
        XCTAssertNotNil(fields["active_element"])
    }
}
