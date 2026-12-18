import CoreGraphics
import XCTest

@testable import TarmacKit

final class SecretWaitNoticeTests: XCTestCase {
    private let away = SecretWaitNotice.Place.outOfView(title: "claude", board: "work")

    // "Card shows the wait"
    func testCardShowsTheWait() {
        let notice = SecretWaitNotice.notice(previous: nil, waiting: "1Password", place: .inView)
        XCTAssertEqual(notice, .init(mark: "waiting for 1Password", toast: nil))
    }

    // "Toast names a terminal out of view"
    func testToastNamesATerminalOutOfView() {
        let notice = SecretWaitNotice.notice(previous: nil, waiting: "1Password", place: away)
        XCTAssertEqual(notice, .init(mark: "waiting for 1Password", toast: "claude on work: waiting for 1Password"))
    }

    // "Repeat wait adds no second toast"
    func testRepeatWaitAddsNoSecondToast() {
        let notice = SecretWaitNotice.notice(previous: "1Password", waiting: "1Password", place: away)
        XCTAssertEqual(notice, .init(mark: "waiting for 1Password", toast: nil))
    }

    // "Mark names the backend it gets"
    func testMarkNamesTheBackendItGets() {
        let notice = SecretWaitNotice.notice(previous: nil, waiting: "Keychain", place: away)
        XCTAssertEqual(notice, .init(mark: "waiting for Keychain", toast: "claude on work: waiting for Keychain"))
    }

    // "No waiting gives no mark"
    func testNoWaitingGivesNoMark() {
        let notice = SecretWaitNotice.notice(previous: "1Password", waiting: nil, place: away)
        XCTAssertEqual(notice, .init(mark: nil, toast: nil))
    }

    func testAWaitAfterAnEndedOneToastsAgain() {
        let ended = SecretWaitNotice.notice(previous: "1Password", waiting: nil, place: away)
        XCTAssertNil(ended.toast)
        let again = SecretWaitNotice.notice(previous: nil, waiting: "1Password", place: away)
        XCTAssertEqual(again.toast, "claude on work: waiting for 1Password")
    }

    func testATerminalOnABoardNotYetShownIsNamedByItsPlace() {
        let notice = SecretWaitNotice.notice(previous: nil, waiting: "1Password", place: .unknown)
        XCTAssertEqual(
            notice, .init(mark: "waiting for 1Password", toast: "a terminal on another board: waiting for 1Password"))
    }

    // D22: a card is in view when any part of it is in the visible area.
    func testACardIsInViewWhenAnyPartOfItIsVisible() {
        let viewport = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertTrue(
            SecretWaitNotice.isInView(card: CGRect(x: 100, y: 100, width: 300, height: 200), viewport: viewport))
        XCTAssertTrue(
            SecretWaitNotice.isInView(card: CGRect(x: 990, y: 790, width: 300, height: 200), viewport: viewport))
        XCTAssertFalse(
            SecretWaitNotice.isInView(card: CGRect(x: 1000, y: 0, width: 300, height: 200), viewport: viewport))
        XCTAssertFalse(
            SecretWaitNotice.isInView(card: CGRect(x: -400, y: -300, width: 300, height: 200), viewport: viewport))
    }
}
