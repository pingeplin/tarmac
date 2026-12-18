import CoreGraphics
import XCTest

@testable import TarmacKit

final class SecretWaitsTests: XCTestCase {
    private let away = SecretWaits.Place.outOfView(title: "claude", board: "work")
    private let viewport = CGRect(x: 0, y: 0, width: 1000, height: 800)

    private func place(active: Bool = true, card: CGRect?) -> SecretWaits.Place {
        .of(activeBoard: active, card: card, viewport: viewport, title: "claude", board: "work")
    }

    // "Card shows the wait"
    func testCardShowsTheWait() {
        var waits = SecretWaits()
        let notice = waits.note(termID: "t1", waiting: "1Password") { .inView }
        XCTAssertEqual(notice, .init(mark: "waiting for 1Password", toast: nil))
    }

    // "Toast names a terminal out of view"
    func testToastNamesATerminalOutOfView() {
        var waits = SecretWaits()
        let notice = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(notice, .init(mark: "waiting for 1Password", toast: "claude on work: waiting for 1Password"))
    }

    // "Repeat wait adds no second toast"
    func testRepeatWaitAddsNoSecondToast() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        let again = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(again, .init(mark: "waiting for 1Password", toast: nil))
    }

    // "Repeat wait adds no second toast": the daemon's resend after a reconnect.
    func testTheResendAfterAReconnectAddsNoSecondToast() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        waits.linkDropped()
        let resent = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(resent, .init(mark: "waiting for 1Password", toast: nil))
    }

    // "Mark names the backend it gets"
    func testMarkNamesTheBackendItGets() {
        var waits = SecretWaits()
        let notice = waits.note(termID: "t1", waiting: "Keychain") { self.away }
        XCTAssertEqual(notice, .init(mark: "waiting for Keychain", toast: "claude on work: waiting for Keychain"))
    }

    // "No waiting gives no mark"
    func testNoWaitingGivesNoMark() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(waits.note(termID: "t1", waiting: nil) { self.away }, .init(mark: nil, toast: nil))
        XCTAssertNil(waits.mark(of: "t1"))
    }

    func testAWaitAfterAnEndedOneToastsAgain() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        _ = waits.note(termID: "t1", waiting: nil) { self.away }
        let again = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(again.toast, "claude on work: waiting for 1Password")
    }

    // "Wait on a board not built yet names its place"
    func testAWaitOnABoardNotBuiltYetNamesItsPlace() {
        var waits = SecretWaits()
        let notice = waits.note(termID: "t1", waiting: "1Password") { .unknown }
        XCTAssertEqual(notice.toast, "a terminal on another board: waiting for 1Password")
        XCTAssertEqual(waits.mark(of: "t1"), "waiting for 1Password")
    }

    // "Link drop clears every mark"
    func testALinkDropClearsEveryMark() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { .inView }
        waits.linkDropped()
        XCTAssertNil(waits.mark(of: "t1"))
    }

    func testAWaitThatEndedDuringADropToastsAgainAfterTheResend() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        let link = waits.linkDropped()
        waits.resendEnded(link: link)
        let next = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(next.toast, "claude on work: waiting for 1Password")
    }

    func testTheResendWindowOfAnEarlierLinkKeepsTheShownWaits() {
        var waits = SecretWaits()
        let first = waits.linkDropped()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        _ = waits.linkDropped()
        waits.resendEnded(link: first)
        let resent = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertNil(resent.toast)
    }

    func testAWaitResentThenEndedToastsAtItsNextStart() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        _ = waits.linkDropped()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        _ = waits.note(termID: "t1", waiting: nil) { self.away }
        let next = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertEqual(next.toast, "claude on work: waiting for 1Password")
    }

    func testASecondDropKeepsTheWaitsShownBeforeTheFirst() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { self.away }
        _ = waits.linkDropped()
        _ = waits.linkDropped()
        let resent = waits.note(termID: "t1", waiting: "1Password") { self.away }
        XCTAssertNil(resent.toast)
    }

    // A terminal's clear can come after its exit.
    func testADeadCardShowsNoMark() {
        let waiting = SecretWaits.Notice(mark: "waiting for 1Password", toast: nil)
        XCTAssertNil(waiting.mark(onDeadCard: true))
        XCTAssertEqual(waiting.mark(onDeadCard: false), "waiting for 1Password")
    }

    func testThePlaceIsNotAskedForWhenNoToastCanShow() {
        var waits = SecretWaits()
        _ = waits.note(termID: "t1", waiting: "1Password") { .inView }
        _ = waits.note(termID: "t1", waiting: "1Password") {
            XCTFail("asked for a repeat")
            return .inView
        }
        _ = waits.note(termID: "t1", waiting: nil) {
            XCTFail("asked for an end")
            return .inView
        }
    }

    // D22: a card is in view when any part of it is in the visible area of the active board.
    func testACardIsInViewWhenAnyPartOfItIsVisible() {
        XCTAssertEqual(place(card: CGRect(x: 100, y: 100, width: 300, height: 200)), .inView)
        XCTAssertEqual(place(card: CGRect(x: 990, y: 790, width: 300, height: 200)), .inView)
        XCTAssertEqual(place(card: CGRect(x: 1000, y: 0, width: 300, height: 200)), away)
        XCTAssertEqual(place(card: CGRect(x: -400, y: -300, width: 300, height: 200)), away)
    }

    func testACardOnAnotherBoardIsOutOfView() {
        XCTAssertEqual(place(active: false, card: CGRect(x: 100, y: 100, width: 300, height: 200)), away)
    }

    func testATerminalWithNoCardIsOutOfView() {
        XCTAssertEqual(place(card: nil), away)
    }
}
