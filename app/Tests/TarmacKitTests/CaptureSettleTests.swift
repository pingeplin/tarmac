import CoreGraphics
import XCTest

@testable import TarmacKit

final class CaptureSettleTests: XCTestCase {
    private typealias Settle = CaptureSettle<String>
    private typealias Action = Settle.Action

    /// A 600 x 400 card: 1196 x 736 px, at a backing scale of 2.
    private let size = CaptureSize(tile: CGSize(width: 600, height: 400))
    /// Its web view's rect at board zoom 1: the body, 598 x 368.
    private let view = CGSize(width: 598, height: 368)
    private let notLoaded = Action.refuse("the card did not finish loading; retry")

    private let htmlPath = "/w/doc.html"
    private let markdownPath = "/w/doc.md"

    private func settle(_ kind: Settle.Kind = .html, budgetMs: UInt64 = 8000) -> Settle {
        make(kind, size: size, scale: 2, budgetMs: budgetMs)
    }

    private func make(_ kind: Settle.Kind, size: CaptureSize, scale: Double, budgetMs: UInt64 = 8000) -> Settle {
        Settle(
            kind: kind, path: kind == .html ? htmlPath : markdownPath, size: size, scale: scale, budgetMs: budgetMs,
            start: 0)
    }

    /// An HTML card at load 1, current with its file at mtime 5, ready and
    /// loaded, with no data file.
    private let current = HTMLCardSession.Settle(load: 1, mtimeMs: 5, ready: true, loaded: true)
    /// A markdown card whose page is up and shows its read 1, rendered.
    private let rendered = MarkdownReads.Settle(page: 1, pageUp: true, asked: 1, ended: 1, shown: 1, rendered: true)

    /// Gives a capture just begun what settles it at `time`: the mtime and a
    /// current HTML card, or the read and a rendered markdown card.
    private func settled(_ capture: inout Settle, _ kind: Settle.Kind = .html, at time: Double) -> [Action] {
        kind == .html
            ? capture.statted(5, at: time) + capture.cardChanged(current, at: time)
            : capture.docAsked(1, at: time) + capture.readsChanged(rendered, at: time)
    }

    /// An HTML capture taken to its first snapshot at 100 ms, its rounds
    /// ended as `rounds` says; and every action it gave on the way.
    private func atSnapshots(_ rounds: CaptureRounds.Step4 = .ended(limit: false, animation: false))
        -> (Settle, [Action])
    {
        var capture = settle()
        var actions = capture.begin()
        actions += settled(&capture, at: 50)
        actions += capture.roundsEnded(rounds, at: 100)
        return (capture, actions)
    }

    /// Takes each image in turn at the time the last snapshot action asked
    /// for, and gives every action after the first snapshot's.
    private func take(_ images: [String], _ capture: inout Settle, size: (Int, Int) = (1196, 736)) -> [Action] {
        var actions: [Action] = []
        var at: Double = 100
        for image in images {
            let next = capture.snapshot(image, width: size.0, height: size.1, rect: view, at: at)
            actions += next
            for case .snapshot(_, let when) in next { at = when }
        }
        return actions
    }

    private func verdict(rounds: CaptureRounds.Step4, images: [String], report: CaptureReport) -> Action? {
        var (capture, _) = atSnapshots(rounds)
        _ = take(images, &capture)
        return capture.reported(report, at: 300).first
    }

    /// 2612.0002 "Markdown capture runs no rounds".
    func testMarkdownCaptureRunsNoRounds() {
        var capture = settle(.markdown)
        var actions = capture.begin()
        XCTAssertEqual(actions, [.readDoc])
        let toSnapshots = settled(&capture, .markdown, at: 50)
        XCTAssertEqual(toSnapshots, [.snapshot(width: 598, at: 50)], "from the settle to the snapshots")
        actions += toSnapshots
        actions += capture.snapshot("A", width: 1196, height: 736, rect: view, at: 50)
        actions += capture.snapshot("A", width: 1196, height: 736, rect: view, at: 70)
        actions += capture.encoded()
        XCTAssertEqual(actions.last, .encode("A", width: 1196, height: 736, animating: false))
        XCTAssertFalse(
            actions.contains { [.openCapture, .startRounds, .closeCapture].contains($0) }, "a capture state: \(actions)"
        )
        XCTAssertFalse(actions.contains { if case .post = $0 { true } else { false } }, "a message: \(actions)")
    }

    /// 2612.0002 "Shimless page skips rounds and ask".
    func testPageWithoutTheShimRunsNoRoundsAndNoAsk() {
        var bare = current
        bare.bare = true
        var capture = settle()
        XCTAssertEqual(
            capture.begin() + capture.statted(5, at: 50) + capture.cardChanged(bare, at: 50),
            [.openCapture, .stat, .post(.preSnapshot), .snapshot(width: 598, at: 50)])
        XCTAssertEqual(
            capture.snapshot("A", width: 1196, height: 736, rect: view, at: 50),
            [.post(.preSnapshot), .snapshot(width: 598, at: 70)])
        XCTAssertEqual(
            capture.snapshot("A", width: 1196, height: 736, rect: view, at: 70),
            [.encode("A", width: 1196, height: 736, animating: false)])

        var unequal = settle()
        _ = unequal.begin() + unequal.statted(5, at: 50) + unequal.cardChanged(bare, at: 50)
        let last = ["A", "B", "C", "D", "E"].map { unequal.snapshot($0, width: 1196, height: 736, rect: view, at: 50) }
        XCTAssertEqual(last.last, [.encode("E", width: 1196, height: 736, animating: true)], "at the fifth")
    }

    /// 2612.0002 "Pre-snapshot message precedes each snapshot".
    func testPreSnapshotMessagePrecedesEachSnapshot() {
        var (capture, opening) = atSnapshots()
        XCTAssertEqual(
            opening,
            [.openCapture, .stat, .startRounds, .post(.preSnapshot), .snapshot(width: 598, at: 100)])

        XCTAssertEqual(
            take(["A", "B", "B"], &capture),
            [
                .post(.preSnapshot), .snapshot(width: 598, at: 120), .post(.preSnapshot),
                .snapshot(width: 598, at: 140), .ask(within: 1000),
            ])
    }

    /// 2612.0002 "Snapshots repeat until two match".
    func testSnapshotsRepeatUntilTwoMatch() {
        var (capture, _) = atSnapshots()
        let times = take(["A", "B", "B"], &capture).compactMap { action -> Double? in
            if case .snapshot(_, let at) = action { at } else { nil }
        }
        XCTAssertEqual(times, [120, 140], "20 ms apart")
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 150), [.encode("B", width: 1196, height: 736, animating: false)])

        var (unequal, _) = atSnapshots()
        XCTAssertEqual(take(["A", "B", "C", "D", "E"], &unequal).last, .ask(within: 1000), "at the fifth")
        XCTAssertEqual(
            unequal.reported(CaptureReport(), at: 300).first, .encode("E", width: 1196, height: 736, animating: true))
    }

    /// 2612.0002 "Static page reports animating false".
    func testStaticPageReportsAnimatingFalse() {
        XCTAssertEqual(
            verdict(rounds: .ended(limit: false, animation: false), images: ["A", "A"], report: CaptureReport()),
            .encode("A", width: 1196, height: 736, animating: false))
    }

    /// 2612.0002 "Report after last snapshot flags animating".
    func testReportAfterLastSnapshotFlagsAnimating() {
        for report in [CaptureReport(frame: true), CaptureReport(timer: true), CaptureReport(animation: true)] {
            XCTAssertEqual(
                verdict(rounds: .ended(limit: false, animation: false), images: ["A", "A"], report: report),
                .encode("A", width: 1196, height: 736, animating: true), "\(report)")
        }
    }

    /// 2612.0002 "Running CSS animation flags animating".
    func testRunningCSSAnimationFlagsAnimating() {
        XCTAssertEqual(
            verdict(rounds: .ended(limit: false, animation: true), images: ["A", "A"], report: CaptureReport()),
            .encode("A", width: 1196, height: 736, animating: true))
    }

    /// 2612.0002 "Unequal snapshots flag animating".
    func testUnequalSnapshotsFlagAnimating() {
        XCTAssertEqual(
            verdict(
                rounds: .ended(limit: false, animation: false), images: ["A", "B", "C", "D", "E"],
                report: CaptureReport()),
            .encode("E", width: 1196, height: 736, animating: true))
    }

    /// 2612.0002 "One second limit flags animating alone".
    func testOneSecondLimitFlagsAnimatingAlone() {
        XCTAssertEqual(
            verdict(rounds: .ended(limit: true, animation: false), images: ["A", "A"], report: CaptureReport()),
            .encode("A", width: 1196, height: 736, animating: true))
    }

    /// 2612.0002 "Wrong image size retakes the snapshot".
    func testWrongImageSizeRetakesTheSnapshot() {
        let fractional = CaptureSize(tile: CGSize(width: 600.4, height: 400.6))
        let fractionalView = CGSize(width: 598, height: 368)
        var capture = make(.html, size: fractional, scale: 1)
        _ = capture.begin()
        _ = settled(&capture, at: 50)
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 100).last, .snapshot(width: 1197, at: 100))
        _ = capture.snapshot("A", width: 1197, height: 737, rect: fractionalView, at: 100)

        let retake = capture.snapshot("wrong", width: 1195, height: 737, rect: fractionalView, at: 120)

        let width = fractional.snapshotWidth(scale: CaptureSize.scale(imageWidth: 1195, snapshotWidth: 1197))
        XCTAssertEqual(retake, [.post(.preSnapshot), .snapshot(width: width, at: 120)], "back to the start of step 5")
        XCTAssertEqual(
            capture.snapshot("A", width: 1197, height: 737, rect: fractionalView, at: 120).last,
            .snapshot(width: width, at: 140),
            "the run starts over")
        _ = capture.snapshot("B", width: 1197, height: 737, rect: fractionalView, at: 140)
        _ = capture.snapshot("B", width: 1197, height: 737, rect: fractionalView, at: 160)
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 170), [.encode("B", width: 1197, height: 737, animating: false)])
    }

    /// The encode names the size of the image it encodes, which may be 1 px
    /// off the target.
    func testTheEncodeNamesTheSizeOfItsImage() {
        var (capture, _) = atSnapshots()
        _ = capture.snapshot("A", width: 1197, height: 736, rect: view, at: 100)
        _ = capture.snapshot("A", width: 1195, height: 737, rect: view, at: 120)
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 130), [.encode("A", width: 1195, height: 737, animating: false)])
    }

    /// A card whose view has no size is refused before a snapshot.
    func testACardWithNoSizeIsRefused() {
        var (capture, _) = atSnapshots()
        XCTAssertEqual(
            capture.hasNoSize(), [.closeCapture, .refuse("the picture could not be taken: the card has no size")])
    }

    /// The actions of each way out of an HTML capture.
    private func waysOut() -> [String: [Action]] {
        var ways: [String: [Action]] = [:]
        var (ok, _) = atSnapshots()
        _ = take(["A", "A"], &ok)
        _ = ok.reported(CaptureReport(), at: 200)
        ways["capture_ok"] = ok.encoded()
        var (snapshotError, _) = atSnapshots()
        ways["snapshot error"] = snapshotError.snapshotFailed("e")
        var (tooLarge, _) = atSnapshots()
        _ = take(["A", "A"], &tooLarge)
        _ = tooLarge.reported(CaptureReport(), at: 200)
        ways["too large"] = tooLarge.refuse("the picture is too large (1196x736 px)")
        var (pageEnded, _) = atSnapshots()
        ways["page ended"] = pageEnded.pageEnded()
        var budget = settle()
        _ = budget.begin()
        _ = budget.statted(5, at: 10)
        ways["budget"] = budget.budgetEnded()
        return ways
    }

    /// 2612.0002 "Close runs on every way out", the capture's half: one close
    /// on each way, and nothing after it.
    func testCloseRunsOnEveryWayOut() {
        for (way, actions) in waysOut() {
            XCTAssertEqual(actions.first, .closeCapture, way)
            XCTAssertEqual(actions.filter { $0 == .closeCapture }.count, 1, way)
        }
        var (capture, _) = atSnapshots()
        _ = capture.snapshotFailed("e")
        XCTAssertEqual(capture.budgetEnded(), [], "a second way out")
        XCTAssertEqual(capture.snapshot("A", width: 1196, height: 736, rect: view, at: 200), [], "a late snapshot")
    }

    /// 2612.0002 "Removed card ends its captures without reply", the
    /// capture's half: it closes, sends nothing, and nothing comes after.
    func testAnAbandonedCaptureClosesWithNoReply() {
        var (capture, _) = atSnapshots()
        _ = take(["A", "A"], &capture)
        XCTAssertFalse(capture.isDone)
        XCTAssertEqual(capture.abandon(), [.closeCapture])
        XCTAssertTrue(capture.isDone)
        XCTAssertEqual(capture.reported(CaptureReport(), at: 200), [], "a late answer")
        XCTAssertEqual(capture.snapshot("A", width: 1196, height: 736, rect: view, at: 200), [], "a late snapshot")
        XCTAssertEqual(capture.budgetEnded(), [], "the budget's end")
        XCTAssertEqual(capture.abandon(), [], "a second end")

        var markdown = settle(.markdown)
        _ = markdown.begin()
        XCTAssertEqual(markdown.abandon(), [])
        XCTAssertTrue(markdown.isDone)
    }

    /// 2612.0002 "Snapshot failure refuses with its reason". The app makes
    /// the PNG of a snapshot before it gives it, so an encode error is a
    /// snapshot's failure.
    func testSnapshotFailureRefusesWithItsReason() {
        let ways = waysOut()
        XCTAssertEqual(ways["snapshot error"], [.closeCapture, .refuse("the picture could not be taken: e")])
        XCTAssertEqual(ways["too large"], [.closeCapture, .refuse("the picture is too large (1196x736 px)")])
        XCTAssertEqual(ways["capture_ok"], [.closeCapture])
    }

    /// 2612.0002 "Web content end refuses as not loaded".
    func testWebContentEndRefusesAsNotLoaded() {
        var capture = settle()
        _ = capture.begin()
        XCTAssertEqual(capture.pageEnded(), [.closeCapture, notLoaded])

        var markdown = settle(.markdown)
        _ = markdown.begin()
        _ = markdown.docAsked(1, at: 10)
        XCTAssertEqual(markdown.pageEnded(), [notLoaded], "a markdown card has no capture count")
    }

    /// 2612.0002 "App uses the budget from the frame".
    func testAppUsesTheBudgetFromTheFrame() {
        var capture = settle(budgetMs: 3000)
        _ = capture.begin()
        XCTAssertEqual(settled(&capture, at: 2999), [.startRounds], "before 3 s")
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 3000), [.closeCapture, notLoaded])
    }

    /// 2612.0002 "Budget end always closes": the budget's timer is the
    /// shell's, on a clock the capture does not compare.
    func testBudgetEndAlwaysCloses() {
        var capture = settle(budgetMs: 3000)
        _ = capture.begin()
        _ = capture.statted(5, at: 10)
        XCTAssertEqual(capture.budgetEnded(), [.closeCapture, notLoaded])
        XCTAssertEqual(capture.budgetEnded(), [], "once")

        var markdown = settle(.markdown, budgetMs: 3000)
        _ = markdown.begin()
        _ = markdown.docAsked(1, at: 10)
        _ = markdown.readsChanged(MarkdownReads.Settle(page: 1, pageUp: true, asked: 1, ended: 1, shown: 1), at: 10)
        XCTAssertEqual(markdown.budgetEnded(), [notLoaded])
    }

    /// 2612.0002 "Slow page refuses as not loaded".
    func testSlowPageRefusesAsNotLoaded() {
        var capture = settle(budgetMs: 8000)
        _ = capture.begin()
        _ = capture.statted(5, at: 10)
        XCTAssertEqual(
            capture.cardChanged(current, at: 8000), [.closeCapture, notLoaded], "a settle that ends too late")
    }

    /// 2612.0002 "Retakes past the budget refuse as not loaded".
    func testRetakesPastTheBudgetRefuseAsNotLoaded() {
        var (capture, _) = atSnapshots()
        XCTAssertEqual(
            capture.snapshot("wrong", width: 2392, height: 1472, rect: view, at: 7990).last,
            .snapshot(width: 299, at: 7990))
        XCTAssertEqual(
            capture.snapshot("wrong", width: 2392, height: 1472, rect: view, at: 8000), [.closeCapture, notLoaded])
    }

    /// 2612.0002 "Height follows the view's aspect", the settle's half: a
    /// 392 x 310 card in a 98 x 69 pt view accepts a 780 x 549 snapshot,
    /// with no retake.
    func testAPictureOfTheViewsAspectIsTaken() {
        let small = CaptureSize(tile: CGSize(width: 392, height: 310))
        let zoomed = CGSize(width: 98, height: 69)
        var capture = make(.markdown, size: small, scale: 1)
        _ = capture.begin()
        XCTAssertEqual(settled(&capture, .markdown, at: 50), [.snapshot(width: 780, at: 50)])
        XCTAssertEqual(
            capture.snapshot("A", width: 780, height: 549, rect: zoomed, at: 50), [.snapshot(width: 780, at: 70)])
        XCTAssertEqual(
            capture.snapshot("A", width: 780, height: 549, rect: zoomed, at: 70),
            [.encode("A", width: 780, height: 549, animating: false)])
    }

    /// 2612.0002 "Retake that cannot help refuses": a wrong height at the
    /// right width would come back the same, so the capture refuses at once
    /// with the sizes, not at the budget as not loaded.
    func testRetakeThatCannotHelpRefuses() {
        let small = CaptureSize(tile: CGSize(width: 392, height: 310))
        var capture = make(.html, size: small, scale: 1)
        _ = capture.begin()
        _ = settled(&capture, at: 50)
        _ = capture.roundsEnded(.ended(limit: false, animation: false), at: 100)
        XCTAssertEqual(
            capture.snapshot("wrong", width: 780, height: 556, rect: CGSize(width: 98, height: 69), at: 100),
            [.closeCapture, .refuse("the picture could not be taken: the snapshot is 780x556 px, not 780x549")])

        let fractional = CaptureSize(tile: CGSize(width: 600.4, height: 400.6))
        var halfPoint = make(.markdown, size: fractional, scale: 2)
        _ = halfPoint.begin()
        XCTAssertEqual(settled(&halfPoint, .markdown, at: 50), [.snapshot(width: 598.5, at: 50)])
        XCTAssertEqual(
            halfPoint.snapshot("wrong", width: 1197, height: 745, rect: CGSize(width: 598, height: 368), at: 50),
            [.refuse("the picture could not be taken: the snapshot is 1197x745 px, not 1197x736")])
    }

    /// 2612.0002 "Retake that cannot help refuses", a cycle: measured on 1x
    /// for a 98 x 69 pt view (zoom 0.25), `snapshotWidth` 780 gives a
    /// 1560 x 1099 image and 390 gives 390 x 274, so the scale taken from
    /// the image swaps 2 and 1 for ever. A width already used refuses.
    func testARetakeToAWidthAlreadyUsedRefuses() {
        let small = CaptureSize(tile: CGSize(width: 392, height: 310))
        let zoomed = CGSize(width: 98, height: 69)
        var capture = make(.markdown, size: small, scale: 1)
        _ = capture.begin()
        XCTAssertEqual(settled(&capture, .markdown, at: 50), [.snapshot(width: 780, at: 50)])
        XCTAssertEqual(
            capture.snapshot("2x", width: 1560, height: 1099, rect: zoomed, at: 50), [.snapshot(width: 390, at: 50)])
        XCTAssertEqual(
            capture.snapshot("1x", width: 390, height: 274, rect: zoomed, at: 60),
            [.refuse("the picture could not be taken: the snapshot is 390x274 px, not 780x548")])
    }

    // MARK: - step 3, the settle (slice 3)

    private let data = "/w/stats.json"

    /// The HTML card's state, from `current` with the changes given.
    private func card(
        load: Int = 1, starting: Bool = false, mtimeMs: UInt64? = 5, ready: Bool = true, loaded: Bool = true,
        dataFile: String? = nil, dataEnded: Int = 0, dataIdle: Bool = true, dataRefusal: String? = nil
    ) -> HTMLCardSession.Settle {
        HTMLCardSession.Settle(
            load: load, starting: starting, mtimeMs: mtimeMs, ready: ready, loaded: loaded, dataFile: dataFile,
            dataEnded: dataEnded, dataIdle: dataIdle, dataRefusal: dataRefusal)
    }

    /// An HTML capture begun, its stat back with mtime 5.
    private func statted() -> Settle {
        var capture = settle()
        _ = capture.begin()
        XCTAssertEqual(capture.statted(5, at: 10), [])
        return capture
    }

    /// 2612.0002 "Current HTML card is not reloaded".
    func testCurrentHTMLCardIsNotReloaded() {
        var capture = statted()
        let actions = capture.cardChanged(card(), at: 20)
        XCTAssertEqual(actions, [.startRounds], "the settle takes the current load")
        XCTAssertFalse(actions.contains(.bringUp(mtimeMs: 5)))

        var stillLoading = statted()
        XCTAssertEqual(stillLoading.cardChanged(card(load: 0, starting: true), at: 20), [], "no load yet")
        XCTAssertEqual(stillLoading.cardChanged(card(starting: true, mtimeMs: 3), at: 20), [], "a load starts")
        XCTAssertEqual(stillLoading.cardChanged(card(), at: 30), [.startRounds])

        var session = HTMLCardSession(html: htmlPath)
        _ = session.pageLoaded()
        let versionZero = CardURL.src(path: htmlPath, mtimeMs: nil)
        XCTAssertTrue(versionZero.hasSuffix("?v=0"))
        _ = session.show(versionZero)
        _ = session.statted(5)
        _ = session.handle(.ready(meta: nil, data: nil, load: 1), borrowed: false)
        _ = session.handle(.loaded(load: 1), borrowed: false)
        var recorded = statted()
        XCTAssertEqual(recorded.cardChanged(session.settle, at: 20), [.startRounds], "a ?v=0 card is current too")
    }

    /// 2612.0002 "HTML card that missed a change reloads once".
    func testHTMLCardThatMissedAChangeReloadsOnce() {
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(card(mtimeMs: 3), at: 20), [.bringUp(mtimeMs: 5)])
        XCTAssertEqual(capture.cardChanged(card(starting: true, mtimeMs: 3), at: 30), [])
        XCTAssertEqual(capture.cardChanged(card(mtimeMs: 3), at: 30), [], "the old load is not the settle's")
        XCTAssertEqual(capture.cardChanged(card(load: 2, ready: false, loaded: false), at: 40), [])
        XCTAssertEqual(capture.cardChanged(card(load: 2, mtimeMs: 6), at: 50), [.startRounds], "once")

        var noFile = statted()
        XCTAssertEqual(
            noFile.cardChanged(card(mtimeMs: nil), at: 20), [.bringUp(mtimeMs: 5)], "the load's stat found none")
    }

    /// 2612.0002 "Capture data read waits for new load ready".
    func testCaptureDataReadWaitsForNewLoadReady() {
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(card(mtimeMs: 3, dataFile: data), at: 20), [.bringUp(mtimeMs: 5)])
        XCTAssertEqual(capture.cardChanged(card(load: 2, ready: false, loaded: false), at: 30), [])
        XCTAssertEqual(capture.cardChanged(card(load: 2, loaded: false, dataFile: data), at: 40), [.readData])
        XCTAssertEqual(capture.dataAsked(1, at: 40), [])
        XCTAssertEqual(capture.cardChanged(card(load: 2, loaded: false, dataFile: data), at: 50), [], "asked once")
    }

    /// 2612.0002 "Settle waits for the capture's own read".
    func testSettleWaitsForTheCapturesOwnRead() {
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(card(dataFile: data, dataEnded: 2), at: 20), [.readData])
        XCTAssertEqual(capture.dataAsked(3, at: 20), [], "a read that ended before the ask")
        XCTAssertEqual(
            capture.cardChanged(card(dataFile: data, dataEnded: 3, dataIdle: false), at: 30), [], "another waits")
        XCTAssertEqual(capture.cardChanged(card(dataFile: data, dataEnded: 3), at: 40), [.startRounds])
    }

    /// 2612.0002 "Data file gone before any value goes on".
    func testDataFileGoneBeforeAnyValueGoesOn() {
        var capture = statted()
        _ = capture.cardChanged(card(dataFile: data), at: 20)
        _ = capture.dataAsked(1, at: 20)
        XCTAssertEqual(capture.cardChanged(card(dataFile: data, dataEnded: 1), at: 30), [.startRounds])
    }

    /// 2612.0002 "Gone data file after a value refuses": the refusal is the
    /// read's, whatever it is.
    func testARefusedDataReadAfterAValueRefuses() {
        for refusal in ["\(data) is gone", "tarmac-data: \(data): not valid JSON"] {
            var capture = statted()
            _ = capture.cardChanged(card(dataFile: data), at: 20)
            _ = capture.dataAsked(1, at: 20)
            XCTAssertEqual(
                capture.cardChanged(card(dataFile: data, dataEnded: 1, dataRefusal: refusal), at: 30),
                [.closeCapture, .refuse(refusal)])
        }
    }

    /// 2612.0002 "Bad data file after a value refuses": a data file that is
    /// there but is not JSON, read by the capture after the load had a value.
    func testBadDataFileAfterAValueRefuses() throws {
        var session = HTMLCardSession(html: "/w/doc.html")
        _ = session.pageLoaded()
        _ = session.show("tarmac-card://doc/x?v=5")
        _ = session.statted(5)
        let named = session.handle(.ready(meta: nil, data: "stats.json", load: 1), borrowed: false)
        _ = session.handle(.loaded(load: 1), borrowed: false)
        _ = session.readEnded(try XCTUnwrap(dataRead(named + session.dataChanged())), .text("[1]"))
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(session.settle, at: 20), [.readData])
        let (ask, asked) = session.askCaptureRead()
        XCTAssertEqual(capture.dataAsked(ask, at: 20), [])
        let bad = CardDataRead.text(of: Data(#"{"a": 1,}"#.utf8))
        _ = session.readEnded(try XCTUnwrap(dataRead(asked)), bad)
        XCTAssertEqual(
            capture.cardChanged(session.settle, at: 30),
            [.closeCapture, .refuse("tarmac-data: \(data): not valid JSON")])
    }

    private func dataRead(_ effects: [HTMLCardSession.Effect]) -> HTMLCardSession.DataRead? {
        effects.lazy.compactMap {
            guard case .read(let read) = $0 else { return nil }
            return read
        }.first
    }

    /// 2612.0002 "Page with refused data name does not wait".
    func testPageWithRefusedDataNameDoesNotWait() {
        var session = HTMLCardSession(html: "/w/doc.html")
        _ = session.pageLoaded()
        _ = session.show("tarmac-card://doc/x?v=5")
        _ = session.statted(5)
        _ = session.handle(.ready(meta: nil, data: "../outside.json", load: 1), borrowed: false)
        _ = session.handle(.loaded(load: 1), borrowed: false)
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(session.settle, at: 20), [.startRounds])
    }

    /// 2612.0002 "Gone doc refuses".
    func testGoneDocRefuses() {
        var capture = settle()
        _ = capture.begin()
        XCTAssertEqual(capture.statted(nil, at: 10), [.closeCapture, .refuse("/w/doc.html is gone")])

        var markdown = settle(.markdown)
        _ = markdown.begin()
        _ = markdown.docAsked(2, at: 10)
        XCTAssertEqual(
            markdown.readsChanged(
                MarkdownReads.Settle(page: 1, pageUp: true, asked: 2, ended: 2, shown: 1, gone: 2), at: 20),
            [.refuse("/w/doc.md is gone")])
    }

    /// 2612.0002 "Slow read refuses at the budget end".
    func testSlowReadRefusesAtTheBudgetEnd() {
        var stat = settle()
        _ = stat.begin()
        XCTAssertEqual(stat.budgetEnded(), [.closeCapture, .refuse("cannot read /w/doc.html now; retry")])

        var late = settle()
        _ = late.begin()
        XCTAssertEqual(late.statted(5, at: 8000), [.closeCapture, .refuse("cannot read /w/doc.html now; retry")])

        var dataRead = statted()
        _ = dataRead.cardChanged(card(dataFile: data), at: 20)
        _ = dataRead.dataAsked(1, at: 20)
        XCTAssertEqual(dataRead.budgetEnded(), [.closeCapture, .refuse("cannot read /w/stats.json now; retry")])

        var markdown = settle(.markdown)
        _ = markdown.begin()
        _ = markdown.docAsked(2, at: 10)
        _ = markdown.readsChanged(MarkdownReads.Settle(page: 1, pageUp: true, asked: 2, ended: 1, shown: 1), at: 20)
        XCTAssertEqual(markdown.budgetEnded(), [.refuse("cannot read /w/doc.md now; retry")])
    }

    /// A card at load 2 with its stamped `ready`, through its session.
    private func readyAtLoadTwo() -> HTMLCardSession {
        var session = HTMLCardSession(html: "/w/doc.html")
        _ = session.pageLoaded()
        _ = session.show("tarmac-card://doc/x?v=5")
        _ = session.statted(5)
        _ = session.show("tarmac-card://doc/x?v=6", force: true)
        _ = session.statted(5)
        _ = session.handle(.ready(meta: nil, data: nil, load: 2), borrowed: false)
        return session
    }

    /// 2612.0002 "Old load end signal does not settle".
    func testOldLoadEndSignalDoesNotSettle() {
        var session = readyAtLoadTwo()
        var capture = statted()
        _ = session.handle(.loaded(load: 1), borrowed: false)
        XCTAssertEqual(capture.cardChanged(session.settle, at: 20), [])
        _ = session.handle(.loaded(load: 2), borrowed: false)
        XCTAssertEqual(capture.cardChanged(session.settle, at: 30), [.startRounds])
    }

    /// 2612.0002 "Settle does not wait for shown": a culled card that the
    /// capture reloaded never draws, and settles.
    func testSettleDoesNotWaitForShown() {
        var session = HTMLCardSession(html: "/w/doc.html")
        _ = session.pageLoaded()
        _ = session.show("tarmac-card://doc/x?v=3")
        _ = session.statted(3)
        _ = session.setCulled(true)
        _ = session.openCapture()
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(session.settle, at: 20), [.bringUp(mtimeMs: 5)])
        _ = session.show("tarmac-card://doc/x?v=5")
        _ = session.statted(5)
        _ = session.handle(.ready(meta: nil, data: "stats.json", load: 2), borrowed: false)
        XCTAssertEqual(capture.cardChanged(session.settle, at: 30), [.readData])
        let (ask, effects) = session.askCaptureRead()
        _ = capture.dataAsked(ask, at: 30)
        guard case .read(let read)? = effects.first else { return XCTFail("no read while culled in a capture") }
        _ = session.readEnded(read, .text("[1]"))
        _ = session.handle(.loaded(load: 2), borrowed: false)
        XCTAssertEqual(capture.cardChanged(session.settle, at: 40), [.startRounds], "no shown came")
    }

    /// An HTML capture settled on load 1 and taken to its first snapshot.
    private func atFirstSnapshot() -> Settle {
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(card(), at: 20), [.startRounds])
        _ = capture.roundsEnded(.ended(limit: true, animation: false), at: 100)
        return capture
    }

    /// 2612.0002 "New load before the snapshot starts over".
    func testNewLoadBeforeTheSnapshotStartsOver() {
        var same = atFirstSnapshot()
        _ = same.cardChanged(card(), at: 110)
        _ = take(["A", "A"], &same)
        XCTAssertEqual(
            same.reported(CaptureReport(), at: 150).first, .encode("A", width: 1196, height: 736, animating: true))

        var capture = atFirstSnapshot()
        XCTAssertEqual(
            capture.snapshot("A", width: 1196, height: 736, rect: view, at: 100).last, .snapshot(width: 598, at: 120))
        XCTAssertEqual(
            capture.cardChanged(card(load: 2, ready: false, loaded: false), at: 110), [], "back to the settle")
        XCTAssertEqual(
            capture.snapshot("A", width: 1196, height: 736, rect: view, at: 120), [], "a picture of the old load")
        XCTAssertEqual(capture.cardChanged(card(load: 2), at: 130), [.startRounds])

        var markdown = settle(.markdown)
        _ = markdown.begin()
        _ = markdown.docAsked(1, at: 10)
        _ = markdown.readsChanged(rendered, at: 20)
        var next = rendered
        (next.asked, next.ended, next.shown, next.rendered) = (2, 2, 2, false)
        XCTAssertEqual(markdown.readsChanged(next, at: 30), [], "a new read")
        XCTAssertEqual(markdown.snapshot("A", width: 1196, height: 736, rect: view, at: 50), [])
        next.rendered = true
        XCTAssertEqual(markdown.readsChanged(next, at: 60), [.snapshot(width: 598, at: 60)])
    }

    /// 2612.0002 "New load before the snapshot starts over": a snapshot
    /// asked before the return to the settle comes back after the new run
    /// asked for its own, and is not the new run's first picture.
    func testNewLoadBeforeTheSnapshotStartsOverOldSnapshotBackInTheNewRun() {
        var capture = atFirstSnapshot()
        _ = capture.cardChanged(card(load: 2, ready: false, loaded: false), at: 110)
        XCTAssertEqual(capture.cardChanged(card(load: 2), at: 130), [.startRounds])
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 200),
            [.post(.preSnapshot), .snapshot(width: 598, at: 200)])
        XCTAssertEqual(
            capture.snapshot("A", width: 1196, height: 736, rect: view, at: 205), [], "a picture of the old load")
        _ = capture.snapshot("B", width: 1196, height: 736, rect: view, at: 210)
        _ = capture.snapshot("B", width: 1196, height: 736, rect: view, at: 230)
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 240), [.encode("B", width: 1196, height: 736, animating: false)])
    }

    /// 2612.0002 "New load before the snapshot starts over": a reload while
    /// the capture waits for its ask's answer. The new document never
    /// answers the old ask, so the capture settles again rather than wait
    /// to its budget, and the new run's first snapshot is its own.
    func testNewLoadBeforeTheSnapshotStartsOverReloadDuringTheAsk() {
        var capture = atFirstSnapshot()
        _ = take(["A", "A"], &capture)
        XCTAssertEqual(capture.cardChanged(card(load: 2, starting: true), at: 200), [])
        XCTAssertEqual(capture.reported(CaptureReport(), at: 210), [], "the old ask's answer")
        XCTAssertEqual(capture.cardChanged(card(load: 2), at: 220), [.startRounds])
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 300),
            [.post(.preSnapshot), .snapshot(width: 598, at: 300)])
        XCTAssertEqual(
            capture.snapshot("B", width: 1196, height: 736, rect: view, at: 300),
            [.post(.preSnapshot), .snapshot(width: 598, at: 320)], "the new run's first picture")
        XCTAssertEqual(capture.snapshot("B", width: 1196, height: 736, rect: view, at: 320), [.ask(within: 1000)])
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 330), [.encode("B", width: 1196, height: 736, animating: false)])
    }

    /// 2612.0002 "New load before the snapshot starts over": a second new
    /// load during the rounds of the first, while the snapshot asked before
    /// both is still out. That snapshot is the only stale one, and the
    /// newest run's first snapshot is its own.
    func testNewLoadBeforeTheSnapshotStartsOverSecondLoadDuringTheRounds() {
        var capture = atFirstSnapshot()
        _ = capture.cardChanged(card(load: 2, ready: false, loaded: false), at: 110)
        XCTAssertEqual(capture.cardChanged(card(load: 2), at: 130), [.startRounds])
        XCTAssertEqual(capture.cardChanged(card(load: 3, ready: false, loaded: false), at: 140), [])
        XCTAssertEqual(capture.cardChanged(card(load: 3), at: 150), [.startRounds])
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 200),
            [.post(.preSnapshot), .snapshot(width: 598, at: 200)])
        XCTAssertEqual(
            capture.snapshot("A", width: 1196, height: 736, rect: view, at: 205), [], "a picture of the old load")
        XCTAssertEqual(
            capture.snapshot("B", width: 1196, height: 736, rect: view, at: 210),
            [.post(.preSnapshot), .snapshot(width: 598, at: 230)], "the new run's first picture")
        XCTAssertEqual(capture.snapshot("B", width: 1196, height: 736, rect: view, at: 230), [.ask(within: 1000)])
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 240), [.encode("B", width: 1196, height: 736, animating: false)])
    }

    /// 2612.0002 "Return to settle starts a new window".
    func testReturnToSettleStartsANewWindow() {
        var capture = atFirstSnapshot()
        _ = capture.cardChanged(card(load: 2, ready: false, loaded: false), at: 110)
        XCTAssertEqual(capture.snapshot("A", width: 1196, height: 736, rect: view, at: 115), [], "the old run's")
        XCTAssertEqual(capture.roundsEnded(.ended(limit: true, animation: false), at: 120), [], "the old window")
        XCTAssertEqual(capture.cardChanged(card(load: 2), at: 130), [.startRounds], "step 4 again")
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 200),
            [.post(.preSnapshot), .snapshot(width: 598, at: 200)])
        _ = capture.snapshot("B", width: 1196, height: 736, rect: view, at: 200)
        _ = capture.snapshot("B", width: 1196, height: 736, rect: view, at: 220)
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 230), [.encode("B", width: 1196, height: 736, animating: false)],
            "the verdict of the new window")
    }

    /// 2612.0002 "Markdown read equal to last is not rendered": the
    /// capture's half. Its read rendered nothing, and the settle waits for
    /// the render of the read it equals.
    func testMarkdownReadEqualToLastIsNotRendered() {
        var capture = settle(.markdown)
        XCTAssertEqual(capture.begin(), [.readDoc])
        _ = capture.docAsked(2, at: 10)
        let rendering = MarkdownReads.Settle(page: 1, pageUp: true, asked: 2, ended: 2, shown: 1, rendered: false)
        XCTAssertEqual(capture.readsChanged(rendering, at: 20), [])
        var done = rendering
        done.rendered = true
        XCTAssertEqual(capture.readsChanged(done, at: 30), [.snapshot(width: 598, at: 30)])
    }

    /// A change's read asked after the capture's own read waits the settle:
    /// the render of the capture's read is not of the file as it is now.
    func testAReadAskedAfterTheCapturesWaitsTheSettle() {
        var capture = settle(.markdown)
        _ = capture.begin()
        _ = capture.docAsked(2, at: 10)
        var reads = MarkdownReads.Settle(page: 1, pageUp: true, asked: 3, ended: 2, shown: 2, rendered: true)
        XCTAssertEqual(capture.readsChanged(reads, at: 20), [], "read 3 is out")
        (reads.ended, reads.shown) = (3, 3)
        XCTAssertEqual(capture.readsChanged(reads, at: 30), [.snapshot(width: 598, at: 30)])
    }

    /// 2612.0002 "Gone doc refuses".
    /// A change's read after the capture's own finds the file gone: the
    /// capture's read found the text, but the file is gone now, and the
    /// card's note is no picture of it. Before the settle, and after it with
    /// a snapshot out.
    func testAChangesReadThatFindsTheFileGoneRefuses() {
        let gone = MarkdownReads.Settle(page: 1, pageUp: true, asked: 3, ended: 3, shown: 3, rendered: true, gone: 3)

        var capture = settle(.markdown)
        _ = capture.begin()
        _ = capture.docAsked(2, at: 10)
        var reads = MarkdownReads.Settle(page: 1, pageUp: true, asked: 3, ended: 2, shown: 1, rendered: true)
        XCTAssertEqual(capture.readsChanged(reads, at: 20), [], "read 3 is out")
        XCTAssertEqual(capture.readsChanged(gone, at: 30), [.refuse("/w/doc.md is gone")])

        var settled = settle(.markdown)
        _ = settled.begin()
        _ = settled.docAsked(2, at: 10)
        (reads.asked, reads.ended) = (2, 2)
        XCTAssertEqual(settled.readsChanged(reads, at: 20), [.snapshot(width: 598, at: 20)])
        XCTAssertEqual(settled.readsChanged(gone, at: 30), [.refuse("/w/doc.md is gone")])
    }

    /// 2612.0002 "Gone doc refuses".
    /// A read that found the file gone while a newer read is out: the newer
    /// one may find it, so the settle waits for it.
    func testAGoneReadWaitsForANewerRead() {
        for found in [true, false] {
            var capture = settle(.markdown)
            _ = capture.begin()
            _ = capture.docAsked(2, at: 10)
            var reads = MarkdownReads.Settle(
                page: 1, pageUp: true, asked: 3, ended: 2, shown: 2, rendered: true, gone: 2)
            XCTAssertEqual(capture.readsChanged(reads, at: 20), [], "read 3 is out")
            (reads.ended, reads.shown) = (3, 3)
            if !found { reads.gone = 3 }
            XCTAssertEqual(
                capture.readsChanged(reads, at: 30),
                found ? [.snapshot(width: 598, at: 30)] : [.refuse("/w/doc.md is gone")], "found: \(found)")
        }
    }

    /// 2612.0002 "Slow read refuses at the budget end": a markdown read that
    /// is not back names the file, whether the capture's read was made stale
    /// by it or found the file gone before it.
    func testAMarkdownReadNotBackNamesTheFileAtTheBudgetEnd() {
        for capturesEnded in [true, false] {
            var capture = settle(.markdown)
            _ = capture.begin()
            _ = capture.docAsked(2, at: 10)
            let reads = MarkdownReads.Settle(
                page: 1, pageUp: true, asked: 3, ended: capturesEnded ? 2 : 1, shown: 1, rendered: true,
                gone: capturesEnded ? 2 : 0)
            XCTAssertEqual(capture.readsChanged(reads, at: 20), [])
            XCTAssertEqual(
                capture.budgetEnded(), [.refuse("cannot read /w/doc.md now; retry")], "ended: \(capturesEnded)")
        }
    }

    /// The shell's order: the card tells of its change before the ask's
    /// number is back, and a markdown card tells of its reads before the
    /// capture begins.
    func testTheCardsWordBeforeTheAsksNumberAsksNoMore() {
        var capture = statted()
        XCTAssertEqual(capture.cardChanged(card(dataFile: data), at: 20), [.readData])
        XCTAssertEqual(capture.cardChanged(card(dataFile: data, dataIdle: false), at: 20), [])
        XCTAssertEqual(capture.dataAsked(1, at: 20), [])
        XCTAssertEqual(capture.cardChanged(card(dataFile: data, dataEnded: 1), at: 30), [.startRounds])

        var markdown = settle(.markdown)
        XCTAssertEqual(markdown.readsChanged(rendered, at: 0), [], "before the capture's read")
        XCTAssertEqual(markdown.begin(), [.readDoc])
        var asked = rendered
        asked.asked = 2
        XCTAssertEqual(markdown.readsChanged(asked, at: 10), [], "the read is out, its number not back")
        XCTAssertEqual(markdown.docAsked(2, at: 10), [])
        asked.ended = 2
        XCTAssertEqual(markdown.readsChanged(asked, at: 20), [.snapshot(width: 598, at: 20)], "an equal read")
    }
}
