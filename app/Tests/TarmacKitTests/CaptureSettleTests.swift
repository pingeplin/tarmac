import CoreGraphics
import XCTest

@testable import TarmacKit

final class CaptureSettleTests: XCTestCase {
    private typealias Settle = CaptureSettle<String>
    private typealias Action = Settle.Action

    /// A 600 x 400 card: 1196 x 736 px, at a backing scale of 2.
    private let size = CaptureSize(tile: CGSize(width: 600, height: 400))
    /// Its web view at board zoom 1: the body, 598 x 368.
    private let view = CGSize(width: 598, height: 368)
    private let notLoaded = Action.refuse("the card did not finish loading; retry")

    private func settle(_ kind: Settle.Kind = .html, budgetMs: UInt64 = 8000) -> Settle {
        Settle(kind: kind, size: size, scale: 2, budgetMs: budgetMs, start: 0)
    }

    /// An HTML capture taken to its first snapshot at 100 ms, its rounds
    /// ended as `rounds` says; and every action it gave on the way.
    private func atSnapshots(_ rounds: CaptureRounds.Step4 = .ended(limit: false, animation: false))
        -> (Settle, [Action])
    {
        var capture = settle()
        var actions = capture.begin()
        actions += capture.settled(at: 50)
        actions += capture.roundsEnded(rounds, at: 100)
        return (capture, actions)
    }

    /// Takes each image in turn at the time the last snapshot action asked
    /// for, and gives every action after the first snapshot's.
    private func take(_ images: [String], _ capture: inout Settle, size: (Int, Int) = (1196, 736)) -> [Action] {
        var actions: [Action] = []
        var at: Double = 100
        for image in images {
            let next = capture.snapshot(image, width: size.0, height: size.1, view: view, at: at)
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
        XCTAssertEqual(actions, [.settle])
        let settled = capture.settled(at: 50)
        XCTAssertEqual(settled, [.snapshot(width: 598, at: 50)], "from the settle to the snapshots")
        actions += settled
        actions += capture.snapshot("A", width: 1196, height: 736, view: view, at: 50)
        actions += capture.snapshot("A", width: 1196, height: 736, view: view, at: 70)
        actions += capture.encoded()
        XCTAssertEqual(actions.last, .encode("A", width: 1196, height: 736, animating: false))
        XCTAssertFalse(
            actions.contains { [.openCapture, .startRounds, .closeCapture].contains($0) }, "a capture state: \(actions)"
        )
        XCTAssertFalse(actions.contains { if case .post = $0 { true } else { false } }, "a message: \(actions)")
    }

    /// 2612.0002 "Pre-snapshot message precedes each snapshot".
    func testPreSnapshotMessagePrecedesEachSnapshot() {
        var (capture, opening) = atSnapshots()
        XCTAssertEqual(
            opening,
            [.openCapture, .settle, .startRounds, .post(.preSnapshot), .snapshot(width: 598, at: 100)])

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
        let fractionalView = CGSize(width: 598.4, height: 368.6)
        var capture = Settle(kind: .html, size: fractional, scale: 1, budgetMs: 8000, start: 0)
        _ = capture.begin()
        _ = capture.settled(at: 50)
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 100).last, .snapshot(width: 1197, at: 100))
        _ = capture.snapshot("A", width: 1197, height: 737, view: fractionalView, at: 100)

        let retake = capture.snapshot("wrong", width: 1195, height: 737, view: fractionalView, at: 120)

        let width = fractional.snapshotWidth(scale: CaptureSize.scale(imageWidth: 1195, snapshotWidth: 1197))
        XCTAssertEqual(retake, [.post(.preSnapshot), .snapshot(width: width, at: 120)], "back to the start of step 5")
        XCTAssertEqual(
            capture.snapshot("A", width: 1197, height: 737, view: fractionalView, at: 120).last,
            .snapshot(width: width, at: 140),
            "the run starts over")
        _ = capture.snapshot("B", width: 1197, height: 737, view: fractionalView, at: 140)
        _ = capture.snapshot("B", width: 1197, height: 737, view: fractionalView, at: 160)
        XCTAssertEqual(
            capture.reported(CaptureReport(), at: 170), [.encode("B", width: 1197, height: 737, animating: false)])
    }

    /// The encode names the size of the image it encodes, which may be 1 px
    /// off the target.
    func testTheEncodeNamesTheSizeOfItsImage() {
        var (capture, _) = atSnapshots()
        _ = capture.snapshot("A", width: 1197, height: 736, view: view, at: 100)
        _ = capture.snapshot("A", width: 1195, height: 737, view: view, at: 120)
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
        ways["snapshot error"] = snapshotError.failed("e")
        var (encodeError, _) = atSnapshots()
        _ = take(["A", "A"], &encodeError)
        _ = encodeError.reported(CaptureReport(), at: 200)
        ways["encode error"] = encodeError.failed("e")
        var (tooLarge, _) = atSnapshots()
        _ = take(["A", "A"], &tooLarge)
        _ = tooLarge.reported(CaptureReport(), at: 200)
        ways["too large"] = tooLarge.refuse("the picture is too large (1196x736 px)")
        var (pageEnded, _) = atSnapshots()
        ways["page ended"] = pageEnded.pageEnded()
        var budget = settle()
        _ = budget.begin()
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
        _ = capture.failed("e")
        XCTAssertEqual(capture.budgetEnded(), [], "a second way out")
        XCTAssertEqual(capture.snapshot("A", width: 1196, height: 736, view: view, at: 200), [], "a late snapshot")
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
        XCTAssertEqual(capture.snapshot("A", width: 1196, height: 736, view: view, at: 200), [], "a late snapshot")
        XCTAssertEqual(capture.budgetEnded(), [], "the budget's end")
        XCTAssertEqual(capture.abandon(), [], "a second end")

        var markdown = settle(.markdown)
        _ = markdown.begin()
        XCTAssertEqual(markdown.abandon(), [])
        XCTAssertTrue(markdown.isDone)
    }

    /// 2612.0002 "Snapshot failure refuses with its reason".
    func testSnapshotFailureRefusesWithItsReason() {
        let ways = waysOut()
        XCTAssertEqual(ways["snapshot error"], [.closeCapture, .refuse("the picture could not be taken: e")])
        XCTAssertEqual(ways["encode error"], [.closeCapture, .refuse("the picture could not be taken: e")])
        XCTAssertEqual(ways["too large"], [.closeCapture, .refuse("the picture is too large (1196x736 px)")])
        XCTAssertEqual(ways["capture_ok"], [.closeCapture])
    }

    /// 2612.0002 "Web content end refuses as not loaded".
    func testWebContentEndRefusesAsNotLoaded() {
        var capture = settle()
        _ = capture.begin()
        XCTAssertEqual(capture.pageEnded(), [.closeCapture, notLoaded])
    }

    /// 2612.0002 "App uses the budget from the frame".
    func testAppUsesTheBudgetFromTheFrame() {
        var capture = settle(budgetMs: 3000)
        _ = capture.begin()
        XCTAssertEqual(capture.settled(at: 2999), [.startRounds], "before 3 s")
        XCTAssertEqual(
            capture.roundsEnded(.ended(limit: false, animation: false), at: 3000), [.closeCapture, notLoaded])
    }

    /// 2612.0002 "Budget end always closes": the budget's timer is the
    /// shell's, on a clock the capture does not compare.
    func testBudgetEndAlwaysCloses() {
        var capture = settle(budgetMs: 3000)
        _ = capture.begin()
        XCTAssertEqual(capture.budgetEnded(), [.closeCapture, notLoaded])
        XCTAssertEqual(capture.budgetEnded(), [], "once")

        var markdown = settle(.markdown, budgetMs: 3000)
        _ = markdown.begin()
        XCTAssertEqual(markdown.budgetEnded(), [notLoaded])
    }

    /// 2612.0002 "Slow page refuses as not loaded".
    func testSlowPageRefusesAsNotLoaded() {
        var capture = settle(budgetMs: 8000)
        _ = capture.begin()
        XCTAssertEqual(capture.settled(at: 8000), [.closeCapture, notLoaded], "a settle that ends too late")
    }

    /// 2612.0002 "Retakes past the budget refuse as not loaded".
    func testRetakesPastTheBudgetRefuseAsNotLoaded() {
        var (capture, _) = atSnapshots()
        XCTAssertEqual(
            capture.snapshot("wrong", width: 2392, height: 1472, view: view, at: 7990).last,
            .snapshot(width: 299, at: 7990))
        XCTAssertEqual(
            capture.snapshot("wrong", width: 2392, height: 1472, view: view, at: 8000), [.closeCapture, notLoaded])
    }

    /// 2612.0002 "Height follows the view's aspect", the settle's half: a
    /// 392 x 310 card in a 98 x 69 pt view accepts a 780 x 549 snapshot,
    /// with no retake.
    func testAPictureOfTheViewsAspectIsTaken() {
        let small = CaptureSize(tile: CGSize(width: 392, height: 310))
        let zoomed = CGSize(width: 98, height: 69)
        var capture = Settle(kind: .markdown, size: small, scale: 1, budgetMs: 8000, start: 0)
        _ = capture.begin()
        XCTAssertEqual(capture.settled(at: 50), [.snapshot(width: 780, at: 50)])
        XCTAssertEqual(
            capture.snapshot("A", width: 780, height: 549, view: zoomed, at: 50), [.snapshot(width: 780, at: 70)])
        XCTAssertEqual(
            capture.snapshot("A", width: 780, height: 549, view: zoomed, at: 70),
            [.encode("A", width: 780, height: 549, animating: false)])
    }

    /// 2612.0002 "Retake that cannot help refuses": a wrong height at the
    /// right width would come back the same, so the capture refuses at once
    /// with the sizes, not at the budget as not loaded.
    func testRetakeThatCannotHelpRefuses() {
        let small = CaptureSize(tile: CGSize(width: 392, height: 310))
        var capture = Settle(kind: .html, size: small, scale: 1, budgetMs: 8000, start: 0)
        _ = capture.begin()
        _ = capture.settled(at: 50)
        _ = capture.roundsEnded(.ended(limit: false, animation: false), at: 100)
        XCTAssertEqual(
            capture.snapshot("wrong", width: 780, height: 556, view: CGSize(width: 98, height: 69), at: 100),
            [.closeCapture, .refuse("the picture could not be taken: the snapshot is 780x556 px, not 780x549")])

        let fractional = CaptureSize(tile: CGSize(width: 600.4, height: 400.6))
        var halfPoint = Settle(kind: .markdown, size: fractional, scale: 2, budgetMs: 8000, start: 0)
        _ = halfPoint.begin()
        XCTAssertEqual(halfPoint.settled(at: 50), [.snapshot(width: 598.5, at: 50)])
        XCTAssertEqual(
            halfPoint.snapshot("wrong", width: 1197, height: 745, view: CGSize(width: 598.4, height: 368.6), at: 50),
            [.refuse("the picture could not be taken: the snapshot is 1197x745 px, not 1197x737")])
    }

    /// 2612.0002 "Retake that cannot help refuses", a cycle: measured on 1x
    /// for a 98 x 69 pt view (zoom 0.25), `snapshotWidth` 780 gives a
    /// 1560 x 1099 image and 390 gives 390 x 274, so the scale taken from
    /// the image swaps 2 and 1 for ever. A width already used refuses.
    func testARetakeToAWidthAlreadyUsedRefuses() {
        let small = CaptureSize(tile: CGSize(width: 392, height: 310))
        let zoomed = CGSize(width: 98, height: 69)
        var capture = Settle(kind: .markdown, size: small, scale: 1, budgetMs: 8000, start: 0)
        _ = capture.begin()
        XCTAssertEqual(capture.settled(at: 50), [.snapshot(width: 780, at: 50)])
        XCTAssertEqual(
            capture.snapshot("2x", width: 1560, height: 1099, view: zoomed, at: 50), [.snapshot(width: 390, at: 50)])
        XCTAssertEqual(
            capture.snapshot("1x", width: 390, height: 274, view: zoomed, at: 60),
            [.refuse("the picture could not be taken: the snapshot is 390x274 px, not 780x549")])
    }
}
