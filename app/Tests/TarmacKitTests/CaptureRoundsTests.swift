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
            guard rounds.tick(at: now) != nil else { continue }
            asked.append(now)
            if let answer = report(now) { rounds.reported(answer, at: now) }
        }
        return asked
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

        XCTAssertEqual(rounds.tick(at: 992), .tick(within: 8))
        rounds.reported(CaptureReport(frame: true), at: 1001)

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

        XCTAssertEqual(rounds.tick(at: 0), .tick(within: 1000))
        rounds.reported(CaptureReport(timer: true), at: 0)
        XCTAssertEqual(rounds.tick(at: 96), .tick(within: 904))
        rounds.reported(CaptureReport(timer: true), at: 96)
        XCTAssertEqual(rounds.step4(capture), .running(end: 1000, animation: false), "a timer due in the window")
        XCTAssertEqual(rounds.tick(at: 112), .tick(within: 888))
        rounds.reported(CaptureReport(), at: 112)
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

        XCTAssertEqual(rounds.tick(at: 304), .tick(within: 996))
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

    /// 2612.0002: the document answers its asks in the order they were
    /// posted, so each answer is the oldest ask's; the answer to a capture
    /// that closed meanwhile is no one's.
    func testEachAnswerGoesToTheOldestAsk() {
        var rounds = CaptureRounds()
        let first = rounds.open(at: 0)
        let second = rounds.open(at: 0)
        let third = rounds.open(at: 0)
        rounds.asked(second)
        rounds.asked(first)
        rounds.asked(third)
        rounds.close(first)

        XCTAssertEqual(rounds.answered(), second)
        XCTAssertNil(rounds.answered(), "the closed capture's answer")
        XCTAssertEqual(rounds.answered(), third)
        XCTAssertNil(rounds.answered(), "an answer no capture asked for")
    }

    /// 2612.0002: a step 4 that ended, by a report or at its limit at a
    /// tick, is given once.
    func testAnEndedStepFourIsTakenOnce() {
        var rounds = CaptureRounds()
        let reported = rounds.open(at: 0)
        let limited = rounds.open(at: 0)
        let waiting = rounds.open(at: 0)
        rounds.startWindow(reported, at: 0)
        XCTAssertEqual(rounds.takeEnded(), [:], "running")

        rounds.reported(CaptureReport(), at: 10)
        XCTAssertEqual(rounds.takeEnded(), [reported: .ended(limit: false, animation: false)])
        XCTAssertEqual(rounds.takeEnded(), [:], "taken")

        rounds.startWindow(limited, at: 10)
        _ = rounds.tick(at: 1010)
        XCTAssertEqual(rounds.takeEnded(), [limited: .ended(limit: true, animation: false)])
        XCTAssertEqual(rounds.takeEnded(), [:], "taken")
        XCTAssertEqual(rounds.step4(waiting), .waiting)
    }
}
