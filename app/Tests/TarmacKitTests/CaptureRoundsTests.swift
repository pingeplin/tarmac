import XCTest

@testable import TarmacKit

final class CaptureRoundsTests: XCTestCase {
    /// The times in `range`, at 1 ms steps, at which a tick was asked for;
    /// `report` answers each tick.
    private func ticks(
        _ rounds: inout CaptureRounds, _ range: ClosedRange<Int>, report: (Double) -> CaptureReport? = { _ in nil }
    ) -> [Double] {
        var asked: [Double] = []
        for ms in range {
            let now = Double(ms)
            guard let tick = rounds.tick(at: now) else { continue }
            asked.append(now)
            if let answer = report(now) { rounds.reported(answer, round: round(tick), at: now) }
        }
        return asked
    }

    private func round(_ message: CardHostMessage) -> Int? {
        guard case .tick(_, let round) = message else { return nil }
        return round
    }

    /// 2612.0002 "Rounds tick every sixteen milliseconds".
    func testRoundsTickEverySixteenMilliseconds() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)

        XCTAssertEqual(ticks(&rounds, 0...100), [0, 16, 32, 48, 64, 80, 96], "through the settle")
        rounds.startWindow(capture, at: 100)
        XCTAssertEqual(ticks(&rounds, 101...160) { _ in CaptureReport() }, [112, 128, 144, 160], "step 4")
        XCTAssertEqual(rounds.step4(capture), .ended(limit: false, animation: false))
        XCTAssertEqual(ticks(&rounds, 161...200), [176, 192], "the snapshots")
        rounds.close(capture)
        XCTAssertEqual(ticks(&rounds, 201...300), [], "after the close")
    }

    /// 2612.0002 "Ticks run while the settle waits".
    func testTicksRunWhileTheSettleWaits() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)

        XCTAssertEqual(ticks(&rounds, 0...2999).count, 188)
        XCTAssertEqual(rounds.step4(capture), .waiting)
    }

    /// 2612.0002 "Step four ends when nothing is due".
    func testStepFourEndsWhenNothingIsDue() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 0)
        var reports = [CaptureReport(frame: true), CaptureReport(timer: true), CaptureReport(animation: true)]

        XCTAssertEqual(ticks(&rounds, 0...16) { _ in reports.removeFirst() }.count, 2)
        XCTAssertEqual(rounds.step4(capture), .running(end: 1000, animation: false), "after two")
        XCTAssertEqual(ticks(&rounds, 17...32) { _ in reports.removeFirst() }.count, 1)
        XCTAssertEqual(rounds.step4(capture), .ended(limit: false, animation: true), "after the third")
        XCTAssertEqual(ticks(&rounds, 33...80), [48, 64, 80], "the ticks go on")
    }

    /// 2612.0002 "Step four ends at one second".
    func testStepFourEndsAtOneSecond() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 200)

        _ = ticks(&rounds, 0...1199) { _ in CaptureReport(frame: true) }
        XCTAssertEqual(rounds.step4(capture), .running(end: 1200, animation: false), "before 1 s")
        _ = ticks(&rounds, 1200...1200) { _ in CaptureReport(frame: true) }
        XCTAssertEqual(rounds.step4(capture), .ended(limit: true, animation: false), "at 1 s")
        XCTAssertEqual(ticks(&rounds, 1201...1240), [1216, 1232], "the ticks go on")
    }

    /// 2612.0002 "Step four ends at one second", for the report of a tick
    /// before the end that comes back after it.
    func testStepFourEndsAtOneSecondForALateReport() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 0)

        let tick = rounds.tick(at: 992)
        XCTAssertEqual(tick, .tick(within: 8, round: 1))
        rounds.reported(CaptureReport(frame: true), round: tick.flatMap(round), at: 1001)

        XCTAssertEqual(rounds.step4(capture), .ended(limit: true, animation: false))
    }

    /// 2612.0002 "Step four ends at one second", for a page that never
    /// reports (one served without the shim).
    func testStepFourEndsAtOneSecondWithNoReport() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 200)

        _ = ticks(&rounds, 0...1199)
        XCTAssertEqual(rounds.step4(capture), .running(end: 1200, animation: false), "before 1 s")
        _ = ticks(&rounds, 1200...1200)
        XCTAssertEqual(rounds.step4(capture), .ended(limit: true, animation: false), "at 1 s")
    }

    /// 2612.0002 "Timer due in the window keeps rounds": each tick gives the
    /// shim the rest of the window, so a timer due past it is not due in it.
    func testTimerDueInTheWindowKeepsRounds() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 0)

        XCTAssertEqual(rounds.tick(at: 0), .tick(within: 1000, round: 1))
        rounds.reported(CaptureReport(timer: true), round: 1, at: 0)
        XCTAssertEqual(rounds.tick(at: 96), .tick(within: 904, round: 2))
        rounds.reported(CaptureReport(timer: true), round: 2, at: 96)
        XCTAssertEqual(rounds.step4(capture), .running(end: 1000, animation: false), "a timer due in the window")
        XCTAssertEqual(rounds.tick(at: 112), .tick(within: 888, round: 3))
        rounds.reported(CaptureReport(), round: 3, at: 112)
        XCTAssertEqual(rounds.step4(capture), .ended(limit: false, animation: false), "none due in the window")
    }

    /// 2612.0002 "Two captures share one round loop".
    func testTwoCapturesShareOneRoundLoop() {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        rounds.startWindow(first, at: 0)
        _ = ticks(&rounds, 0...299) { _ in CaptureReport(frame: true) }
        let second = rounds.open(at: 300)
        rounds.startWindow(second, at: 300)

        let asked = ticks(&rounds, 300...1300) { $0 < 1200 ? CaptureReport(frame: true) : CaptureReport() }

        XCTAssertEqual(asked.first, 304, "the second joins the grid")
        XCTAssertEqual(asked.count, 63, "one tick per 16 ms")
        XCTAssertEqual(rounds.step4(first), .ended(limit: true, animation: false), "the first: its window ended")
        XCTAssertEqual(rounds.step4(second), .ended(limit: false, animation: false), "the second")
    }

    /// 2612.0002 "Two captures share one round loop": a capture that starts
    /// during the rounds moves the end the shim counts timers to, so a timer
    /// due in its window keeps its step 4.
    func testASecondCaptureMovesTheEndOfTheWindow() {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        rounds.startWindow(first, at: 0)
        _ = ticks(&rounds, 0...299) { _ in CaptureReport(frame: true) }
        let second = rounds.open(at: 300)
        rounds.startWindow(second, at: 300)

        XCTAssertEqual(rounds.tick(at: 304), .tick(within: 996, round: 20))
    }

    /// 2612.0002 "Last close stops the rounds".
    func testLastCloseStopsTheRounds() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 0)
        _ = ticks(&rounds, 0...300) { _ in CaptureReport(frame: true) }

        rounds.close(capture)

        XCTAssertFalse(rounds.isRunning)
        XCTAssertEqual(ticks(&rounds, 301...1000), [])
    }

    func testTheRoundsGoOnUntilTheLastCaptureCloses() {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        let second = rounds.open(at: 5)
        rounds.close(first)
        XCTAssertEqual(ticks(&rounds, 0...40), [0, 16, 32])
        rounds.close(second)
        XCTAssertEqual(ticks(&rounds, 41...100), [])
    }

    private func id(_ message: CardHostMessage) -> Int? {
        guard case .ask(_, let id) = message else { return nil }
        return id
    }

    /// 2612.0002 "Answer goes to the ask with its id": an ask whose answer
    /// never comes moves no other answer.
    func testAnswerGoesToTheAskWithItsId() throws {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        let second = rounds.open(at: 0)
        let third = rounds.open(at: 0)
        XCTAssertEqual(rounds.ask(first, within: 1000), .ask(within: 1000, id: 1))
        let dropped = try XCTUnwrap(id(rounds.ask(first, within: 1000)))
        let secondAsk = try XCTUnwrap(id(rounds.ask(second, within: 1000)))
        let thirdAsk = try XCTUnwrap(id(rounds.ask(third, within: 1000)))
        XCTAssertEqual(Set([1, dropped, secondAsk, thirdAsk]).count, 4, "one id for each ask")

        XCTAssertEqual(rounds.answered(thirdAsk), third)
        XCTAssertEqual(rounds.answered(secondAsk), second)
        XCTAssertEqual(rounds.answered(1), first)
    }

    /// 2612.0002 "Stale or unknown answer is dropped": an id never given, one
    /// answered before, and one of a capture that closed, also after the
    /// last close when a new capture asks.
    func testStaleOrUnknownAnswerIsDropped() throws {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        let answered = try XCTUnwrap(id(rounds.ask(first, within: 1000)))
        let closed = try XCTUnwrap(id(rounds.ask(first, within: 1000)))
        XCTAssertNil(rounds.answered(99), "never given")
        XCTAssertEqual(rounds.answered(answered), first)
        XCTAssertNil(rounds.answered(answered), "answered before")

        rounds.close(first)
        let next = rounds.open(at: 100)
        let asked = try XCTUnwrap(id(rounds.ask(next, within: 1000)))
        let again = try XCTUnwrap(id(rounds.ask(next, within: 1000)))
        XCTAssertNil(rounds.answered(closed), "a closed capture's, after the last close")
        XCTAssertEqual(rounds.answered(again), next)
        XCTAssertEqual(rounds.answered(asked), next)
    }

    /// 2612.0002 "Stale or unknown answer is dropped": an ask of a capture
    /// that closed before it asked is no ask of an open capture.
    func testStaleOrUnknownAnswerIsDroppedAskAfterClose() throws {
        var rounds = CaptureRounds()
        let closed = rounds.open(at: 0)
        let open = rounds.open(at: 0)
        rounds.close(closed)
        let asked = try XCTUnwrap(id(rounds.ask(open, within: 1000)))
        let late = try XCTUnwrap(id(rounds.ask(closed, within: 1000)))
        XCTAssertNotEqual(late, asked, "a new id, also for a closed capture")
        XCTAssertNil(rounds.answered(late))
        XCTAssertEqual(rounds.answered(asked), open)
    }

    /// 2612.0002 "Ended step four is given once": by a report, or at its
    /// limit at a tick.
    func testAnEndedStepFourIsTakenOnce() {
        var rounds = CaptureRounds()
        let reported = rounds.open(at: 0)
        let limited = rounds.open(at: 0)
        let waiting = rounds.open(at: 0)
        rounds.startWindow(reported, at: 0)
        XCTAssertEqual(rounds.takeEnded(), [:], "running")

        rounds.reported(CaptureReport(), round: rounds.tick(at: 10).flatMap(round), at: 10)
        XCTAssertEqual(rounds.takeEnded(), [reported: .ended(limit: false, animation: false)])
        XCTAssertEqual(rounds.takeEnded(), [:], "taken")

        rounds.startWindow(limited, at: 10)
        _ = rounds.tick(at: 1010)
        XCTAssertEqual(rounds.takeEnded(), [limited: .ended(limit: true, animation: false)])
        XCTAssertEqual(rounds.takeEnded(), [:], "taken")
        XCTAssertEqual(rounds.step4(waiting), .waiting)
    }

    /// 2612.0002 "Return to settle starts a new window": the rounds' half.
    /// A capture whose step 4 ended starts it again after its new settle,
    /// with a new 1 s window, and its end is given again.
    func testReturnToSettleStartsANewWindowInTheRounds() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 0)
        _ = ticks(&rounds, 0...1010) { _ in CaptureReport(frame: true) }
        XCTAssertEqual(rounds.takeEnded(), [capture: .ended(limit: true, animation: false)])

        rounds.startWindow(capture, at: 1200)
        XCTAssertEqual(rounds.step4(capture), .running(end: 2200, animation: false))
        _ = ticks(&rounds, 1011...1300) { _ in CaptureReport() }
        XCTAssertEqual(rounds.takeEnded(), [capture: .ended(limit: false, animation: false)], "given again")
    }

    /// A capture that goes back to the settle inside its window starts a new
    /// one: the new load does not take the old deadline or animation.
    func testASettleInsideTheWindowStartsANewOne() {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        rounds.startWindow(capture, at: 0)
        _ = ticks(&rounds, 0...400) { _ in CaptureReport(frame: true) }
        rounds.startWindow(capture, at: 500)
        XCTAssertEqual(rounds.step4(capture), .running(end: 1500, animation: false))
    }

    /// 2612.0002 "Stale tick report does not end step four": the
    /// ticks of the settle give no window (`within` 0), so a report of one
    /// that comes after the window started says nothing of it; the report of
    /// a tick sent after the start does.
    func testAReportOfATickBeforeTheWindowDoesNotEndIt() throws {
        var rounds = CaptureRounds()
        let capture = rounds.open(at: 0)
        XCTAssertEqual(rounds.tick(at: 0), .tick(within: 0, round: 1))
        XCTAssertEqual(rounds.tick(at: 16), .tick(within: 0, round: 2))
        rounds.startWindow(capture, at: 20)

        rounds.reported(CaptureReport(), round: 1, at: 21)
        rounds.reported(CaptureReport(), round: 2, at: 21)
        rounds.reported(CaptureReport(), round: nil, at: 21)
        XCTAssertEqual(rounds.step4(capture), .running(end: 1020, animation: false), "the settle's reports")

        let tick = try XCTUnwrap(rounds.tick(at: 32))
        XCTAssertEqual(tick, .tick(within: 988, round: 3))
        rounds.reported(CaptureReport(), round: round(tick), at: 33)
        XCTAssertEqual(rounds.step4(capture), .ended(limit: false, animation: false), "a tick after the start")
    }

    /// 2612.0002 "Stale tick report does not end step four", for a
    /// second capture that starts during the first one's rounds.
    func testAReportOfATickBeforeASecondWindowDoesNotEndIt() throws {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        let second = rounds.open(at: 0)
        rounds.startWindow(first, at: 0)
        let before = try XCTUnwrap(rounds.tick(at: 0).flatMap(round))
        rounds.startWindow(second, at: 10)

        rounds.reported(CaptureReport(), round: before, at: 11)

        XCTAssertEqual(rounds.step4(first), .ended(limit: false, animation: false), "its tick was after its start")
        XCTAssertEqual(rounds.step4(second), .running(end: 1010, animation: false))
    }

    /// 2612.0002 "Stale tick report does not end step four", for a
    /// report of the rounds before the last close.
    func testAReportFromBeforeTheLastCloseDoesNotEndANewWindow() throws {
        var rounds = CaptureRounds()
        let old = rounds.open(at: 0)
        rounds.startWindow(old, at: 0)
        let stale = try XCTUnwrap(rounds.tick(at: 0).flatMap(round))
        rounds.close(old)
        let capture = rounds.open(at: 100)
        rounds.startWindow(capture, at: 100)

        rounds.reported(CaptureReport(), round: stale, at: 101)

        XCTAssertEqual(rounds.step4(capture), .running(end: 1100, animation: false))
    }
}
