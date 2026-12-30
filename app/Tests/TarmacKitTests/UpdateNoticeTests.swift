import XCTest

@testable import TarmacKit

/// Spec 2612.0006.
final class UpdateNoticeTests: XCTestCase {
    private typealias Event = UpdateNotice.Event

    private static let found = Event.found(version: "0.30.0", byUser: true)
    private static let foundInBackground = Event.found(version: "0.30.0", byUser: false)
    private static let checking: [Event] = [.asked, .checkStarted]
    private static let offered = checking + [found]
    private static let downloading = offered + [.accepted]
    private static let installing = downloading + [.unpacking]
    private static let latest = checking + [.notFound]
    private static let failed = checking + [.failed(codes: [2001])]
    private static let mark = "↑ 0.30.0 available"

    private func notice(_ events: [Event]) -> UpdateNotice {
        var notice = UpdateNotice(current: "0.29.0")
        for event in events { notice.handle(event) }
        return notice
    }

    private func panel(_ events: [Event], terminals: Int = 0) -> UpdatePanel? {
        notice(events).panel(runningTerminals: terminals)
    }

    private func title(_ events: [Event]) -> String? { panel(events)?.title }

    // MARK: the mark

    func testABackgroundFindSetsTheMarkAndOpensNothing() {
        let notice = notice([Self.foundInBackground])

        XCTAssertEqual(notice.mark, Self.mark)
        XCTAssertNil(notice.panel(runningTerminals: 0))
        XCTAssertFalse(notice.isOffering)
        XCTAssertNil(self.notice([]).mark)
    }

    func testALaterBackgroundFindReplacesTheMark() {
        XCTAssertEqual(
            notice([Self.foundInBackground, .found(version: "0.31.0", byUser: false)]).mark, "↑ 0.31.0 available")
    }

    func testABackgroundFindDoesNotDisturbAnOpenPanel() {
        for events in [Self.latest, Self.failed] {
            let after = notice(events + [Self.foundInBackground])
            XCTAssertNotNil(panel(events))
            XCTAssertEqual(after.panel(runningTerminals: 0), panel(events))
            XCTAssertEqual(after.mark, Self.mark)
        }
    }

    func testLaterKeepsTheMark() {
        let notice = notice(Self.offered + [.later])

        XCTAssertNil(notice.panel(runningTerminals: 0))
        XCTAssertEqual(notice.mark, Self.mark)
    }

    func testSkipRemovesTheMark() {
        let notice = notice(Self.offered + [.skipped])

        XCTAssertNotNil(panel(Self.offered))
        XCTAssertNil(notice.panel(runningTerminals: 0))
        XCTAssertNil(notice.mark)
    }

    func testOnlyAnOfferCanBeSkipped() {
        for events in [
            [Self.foundInBackground], [Self.foundInBackground] + Self.checking, Self.downloading, Self.installing,
        ] {
            XCTAssertEqual(notice(events + [.skipped]), notice(events))
            XCTAssertEqual(notice(events).mark, Self.mark)
        }
    }

    func testNothingNewerClearsTheMark() {
        let asked = notice([Self.foundInBackground] + Self.latest)
        XCTAssertEqual(
            asked.panel(runningTerminals: 0),
            UpdatePanel(title: "Tarmac 0.29.0 is the latest version.", buttons: [.ok]))
        XCTAssertNil(asked.mark)

        XCTAssertEqual(notice([Self.foundInBackground]).mark, Self.mark)
        let background = notice([Self.foundInBackground, .notFound])
        XCTAssertNil(background.mark)
        XCTAssertNil(background.panel(runningTerminals: 0))
    }

    // MARK: asking

    func testACheckThatTheUserAskedForOffersTheUpdate() {
        XCTAssertEqual(
            panel(Self.checking), UpdatePanel(title: "Checking for updates", progress: .moving, buttons: [.cancel]))
        XCTAssertFalse(notice(Self.checking).isOffering)

        let offer = notice(Self.offered)
        XCTAssertEqual(
            offer.panel(runningTerminals: 0),
            UpdatePanel(
                title: "Tarmac 0.30.0 is available", body: "Updating restarts Tarmac.",
                buttons: [.update, .later, .skip],
                link: .init(
                    title: "What's new ↗", url: "https://github.com/pingeplin/tarmac/releases/tag/v0.30.0")))
        XCTAssertTrue(offer.isOffering)
        XCTAssertEqual(offer.mark, Self.mark)
    }

    func testAKeptRequestOutlivesTheBackgroundCheckBeforeIt() {
        for (events, mark) in [([Self.foundInBackground, .dismissed], Self.mark), ([Event.notFound], nil)] {
            let kept = notice([.asked] + events)
            XCTAssertEqual(kept.panel(runningTerminals: 0)?.title, "Checking for updates")
            XCTAssertTrue(kept.keepsRequest)
            XCTAssertFalse(kept.isOffering)
            XCTAssertEqual(kept.mark, mark)

            let started = notice([.asked] + events + [.checkStarted])
            XCTAssertFalse(started.keepsRequest)
            XCTAssertTrue(notice([.asked] + events + [.checkStarted, Self.found]).isOffering)
        }
    }

    func testAKeptRequestIsNotAnsweredByTheSessionBeforeIt() {
        for event in [Self.found, .failed(codes: [2001]), .unpacking] {
            let kept = notice([.asked, event])
            XCTAssertTrue(kept.keepsRequest, "\(event)")
            XCTAssertEqual(kept.panel(runningTerminals: 0)?.title, "Checking for updates")
        }
    }

    func testCancelDropsAKeptRequest() {
        XCTAssertTrue(notice([.asked]).keepsRequest)
        XCTAssertFalse(notice([.asked, .cancelled]).keepsRequest)
        XCTAssertNil(panel([.asked, .cancelled]))
    }

    func testAResultAfterCancelOpensNothing() {
        let cancelled = Self.checking + [.cancelled]
        XCTAssertNotNil(panel(Self.checking))
        for event in [Self.found, .notFound, .failed(codes: [2001])] {
            let after = notice(cancelled + [event])
            XCTAssertNil(after.panel(runningTerminals: 0), "\(event)")
            XCTAssertFalse(after.isOffering)
        }
        XCTAssertEqual(notice(cancelled + [Self.found]).mark, Self.mark)
    }

    /// Sparkle can give its cancellation block after the press on Cancel.
    func testACancelIsRememberedUntilTheSessionEnds() {
        for events in [Self.checking, Self.downloading] {
            XCTAssertFalse(notice(events).isCancelled)
            XCTAssertTrue(notice(events + [.cancelled]).isCancelled)
            XCTAssertTrue(notice(events + [.cancelled, .asked]).isCancelled, "the old session is still open")
            XCTAssertTrue(notice(events + [.cancelled, .dismissed]).isCancelled)
            XCTAssertFalse(notice(events + [.cancelled, .sessionEnded]).isCancelled)
            XCTAssertFalse(notice(events + [.cancelled, .asked, .checkStarted]).isCancelled)
        }
    }

    func testCancelOfAKeptRequestCancelsNoSession() {
        XCTAssertFalse(notice([.asked, .cancelled]).isCancelled)
        XCTAssertFalse(notice(Self.installing + [.cancelled]).isCancelled)
    }

    func testABackgroundFindIsNotOfferedInAStartedCheck() {
        let after = notice(Self.checking + [Self.foundInBackground])

        XCTAssertFalse(after.isOffering)
        XCTAssertEqual(after.panel(runningTerminals: 0), panel(Self.checking))
    }

    func testAnOfferEndsWithTheSessionAndNotWithAnError() {
        XCTAssertNil(panel(Self.offered + [.dismissed]))
        XCTAssertEqual(panel(Self.offered + [.failed(codes: [2001])]), panel(Self.offered))
    }

    func testAskingAgainDoesNotDisturbACheckAnOfferOrAnUpdate() {
        for events in [Self.checking, Self.offered, Self.downloading, Self.installing] {
            XCTAssertNotNil(panel(events))
            XCTAssertEqual(panel(events + [.asked]), panel(events))
            XCTAssertFalse(notice(events + [.asked]).keepsRequest)
        }
    }

    func testAskingAgainReplacesAResult() {
        for events in [Self.latest, Self.failed] {
            XCTAssertEqual(title(events + [.asked]), "Checking for updates")
            XCTAssertTrue(notice(events + [.asked]).keepsRequest)
        }
    }

    // MARK: the offer

    func testUpdateLeavesTheOfferAtOnce() {
        let accepted = notice(Self.downloading)

        XCTAssertEqual(
            accepted.panel(runningTerminals: 3),
            UpdatePanel(title: "Downloading Tarmac 0.30.0", progress: .moving, detail: "0 MB", buttons: [.cancel]))
        XCTAssertFalse(accepted.isOffering)
    }

    func testTheRestartTextCountsTheRunningTerminals() {
        XCTAssertEqual(panel(Self.offered, terminals: 0)?.body, "Updating restarts Tarmac.")
        XCTAssertEqual(
            panel(Self.offered, terminals: 1)?.body,
            "Updating restarts Tarmac and your 1 running terminal. It reopens in its last folder, "
                + "and an agent that recorded a resume command resumes.")
        XCTAssertEqual(
            panel(Self.offered, terminals: 3)?.body,
            "Updating restarts Tarmac and your 3 running terminals. They reopen in their last folder, "
                + "and an agent that recorded a resume command resumes.")
    }

    // MARK: the download

    private func download(_ events: Event...) -> UpdatePanel? { panel(Self.downloading + events) }

    func testTheDownloadShowsItsSize() {
        let half = download(.downloadExpects(31_000_000), .downloadReceived(6_000_000), .downloadReceived(7_000_000))

        XCTAssertEqual(half?.detail, "13 MB of 31 MB")
        XCTAssertEqual(half?.progress, .fraction(13.0 / 31.0))
    }

    func testASizeIsRoundedToTheNearestMegabyte() {
        XCTAssertEqual(
            download(.downloadExpects(31_400_000), .downloadReceived(13_600_000))?.detail, "14 MB of 31 MB")
    }

    func testAMissingSizeGivesAMovingBar() {
        for panel in [
            download(.downloadReceived(13_000_000)), download(.downloadExpects(0), .downloadReceived(13_000_000)),
        ] {
            XCTAssertEqual(panel?.detail, "13 MB")
            XCTAssertEqual(panel?.progress, .moving)
        }
    }

    func testMoreBytesThanExpectedGiveAFullBar() {
        let over = download(.downloadExpects(31_000_000), .downloadReceived(40_000_000))

        XCTAssertEqual(over?.detail, "31 MB of 31 MB")
        XCTAssertEqual(over?.progress, .fraction(1))
    }

    func testASecondExpectedSizeReplacesTheFirst() {
        XCTAssertEqual(
            download(.downloadExpects(20_000_000), .downloadReceived(13_000_000), .downloadExpects(31_000_000))?.detail,
            "13 MB of 31 MB")
    }

    func testASecondDownloadStartsFromZero() {
        let first =
            Self.downloading + [.downloadExpects(31_000_000), .downloadReceived(13_000_000), .failed(codes: [2001])]

        XCTAssertEqual(title(first), "The download failed")
        XCTAssertEqual(panel(first + Self.downloading), panel(Self.downloading))
        XCTAssertEqual(panel(first + Self.downloading)?.detail, "0 MB")
    }

    // MARK: the consent

    func testCancelGoesAwayWhenUnpackingStarts() {
        XCTAssertEqual(panel(Self.checking)?.buttons, [.cancel])
        XCTAssertEqual(panel(Self.downloading)?.buttons, [.cancel])
        XCTAssertEqual(
            panel(Self.installing), UpdatePanel(title: "Installing. Tarmac will restart.", progress: .moving))
        XCTAssertEqual(panel(Self.installing + [.unpacking, .cancelled]), panel(Self.installing))
    }

    func testCancelClosesThePanelAndKeepsTheMark() {
        let cancelled = notice(Self.downloading + [.cancelled])

        XCTAssertNil(cancelled.panel(runningTerminals: 0))
        XCTAssertEqual(cancelled.mark, Self.mark)
    }

    func testACancelThatComesTooLateStillStopsTheUpdate() {
        XCTAssertTrue(notice(Self.installing).isInstalling)

        let late = notice(Self.downloading + [.cancelled, .unpacking])
        XCTAssertFalse(late.isInstalling)
        XCTAssertNil(late.panel(runningTerminals: 0))
        for events in [[], Self.checking, Self.offered, Self.downloading, [Self.foundInBackground, .unpacking]] {
            XCTAssertFalse(notice(events).isInstalling)
        }
    }

    /// Without the press on Update nothing counts as installing.
    func testUnpackingBeforeUpdateIsNoConsent() {
        XCTAssertFalse(notice(Self.offered + [.unpacking]).isInstalling)
        XCTAssertFalse(notice(Self.checking + [.unpacking]).isInstalling)
    }

    // MARK: errors and ends

    func testEachErrorHasItsText() {
        let page = UpdatePanel.Link(
            title: "Download page ↗", url: "https://github.com/pingeplin/tarmac/releases/latest")
        let feed = "Could not check for updates"
        let unverified = "The update feed could not be verified, so it was not used."
        let silent = "The update feed did not answer. Check your connection and try again."
        let notInstalled = "The update could not be installed"
        let still = "You still have Tarmac 0.29.0."
        let rows: [([Event], [Int], String, String, UpdatePanel.Link?)] = [
            (Self.checking, [1000], feed, unverified, nil),
            (Self.checking, [2001, 3002], feed, unverified, nil),
            (Self.checking, [3001], feed, unverified, nil),
            (Self.checking, [1003], notInstalled, still, page),
            (Self.checking, [1005], notInstalled, still, page),
            (Self.checking, [2001], feed, silent, nil),
            (Self.checking, [], feed, silent, nil),
            (
                Self.downloading, [2001], "The download failed",
                "Nothing was installed. Your terminals are still running.",
                nil
            ),
            (
                Self.installing, [4005, 3002], "The update was not installed",
                "Tarmac could not verify that this update is genuine.", page
            ),
            (Self.installing, [4005], notInstalled, still, page),
        ]
        for (events, codes, title, body, link) in rows {
            let after = notice([Self.foundInBackground] + events + [.failed(codes: codes)])
            XCTAssertEqual(
                after.panel(runningTerminals: 0), UpdatePanel(title: title, body: body, buttons: [.ok], link: link),
                "\(codes)")
            XCTAssertEqual(after.mark, Self.mark)
        }
    }

    func testAFailedSignatureIsFoundAtAnyDepth() {
        func error(_ code: Int, _ domain: String = "SUSparkleErrorDomain", under: NSError? = nil) -> NSError {
            NSError(domain: domain, code: code, userInfo: under.map { [NSUnderlyingErrorKey: $0] } ?? [:])
        }
        let codes = UpdateNotice.codes(of: error(4005, under: error(4005, under: error(3002))))

        XCTAssertEqual(codes, [4005, 4005, 3002])
        XCTAssertEqual(title(Self.installing + [.failed(codes: codes)]), "The update was not installed")
        XCTAssertEqual(
            UpdateNotice.codes(of: error(2001, under: error(3002, NSURLErrorDomain, under: error(1000)))), [2001, 1000])
    }

    func testOKClosesAResult() {
        for events in [Self.latest, Self.failed] {
            XCTAssertNotNil(panel(events))
            XCTAssertNil(panel(events + [.closed]))
        }
    }

    func testSparklesOwnDismissalDoesNotCloseAResult() {
        for events in [Self.latest, Self.failed] {
            XCTAssertNotNil(panel(events))
            XCTAssertEqual(panel(events + [.dismissed]), panel(events))
        }
    }

    func testADismissalEndsACheckOrAnUpdate() {
        for events in [Self.checking, Self.downloading, Self.installing] {
            let ended = [Self.foundInBackground] + events + [.dismissed]
            XCTAssertNotNil(panel(events))
            XCTAssertNil(panel(ended))
            XCTAssertEqual(notice(ended).mark, Self.mark)
        }
    }

    // MARK: the dev states

    func testEachDevStateShowsItsScreen() {
        func dev(_ state: String) -> UpdateNotice? { UpdateNotice.dev(state, current: "0.29.0") }
        XCTAssertEqual(dev("mark")?.mark, Self.mark)
        XCTAssertNil(dev("mark")?.panel(runningTerminals: 0))
        let screens: [String: UpdatePanel?] = [
            "checking": panel(Self.checking),
            "available": panel(Self.offered),
            "downloading": download(.downloadExpects(31_000_000), .downloadReceived(13_000_000)),
            "downloading-unknown": download(.downloadReceived(13_000_000)),
            "installing": panel(Self.installing),
            "latest": panel(Self.latest),
            "error-feed": panel(Self.checking + [.failed(codes: [2001])]),
            "error-feed-verify": panel(Self.checking + [.failed(codes: [1000])]),
            "error-download": download(.failed(codes: [2001])),
            "error-verify": panel(Self.installing + [.failed(codes: [4005, 3002])]),
            "error-install": panel(Self.installing + [.failed(codes: [4005])]),
        ]
        for (state, screen) in screens {
            XCTAssertNotNil(dev(state), state)
            XCTAssertEqual(dev(state)?.panel(runningTerminals: 0), screen, state)
        }
        XCTAssertNil(dev("nonsense"))
        XCTAssertNil(dev(""))
    }
}
