import Foundation
import TarmacKit
import XCTest

/// Spec 2612.0003: a cold spawn runs its recorded command at the shell's
/// first output, drops user bytes until then, and gives up at a deadline.
final class AutoResumeTests: XCTestCase {
    private let cmd = "claude --resume abc"
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    private func sent(_ cmd: String = "claude --resume abc") throws -> AutoResume {
        let made = try XCTUnwrap(AutoResume.make(cmd: cmd))
        return try XCTUnwrap(AutoResume.step(made, .spawnSent(at: t0)).state)
    }

    private func run(_ cmd: String) -> AutoResume.Effect {
        .run(Data(cmd.utf8) + Data([0x0D]))
    }

    // MARK: Happy path

    /// "First output runs the command once".
    func testFirstOutputRunsTheCommandOnce() throws {
        let (state, effect) = AutoResume.step(try sent(), .output(byteCount: 12))
        XCTAssertEqual(effect, run(cmd))
        XCTAssertNil(state)
        let (again, second) = AutoResume.step(state, .output(byteCount: 5))
        XCTAssertNil(again)
        XCTAssertNil(second)
    }

    /// "Guard holds until the run".
    func testGuardHoldsUntilTheRun() throws {
        let made = try XCTUnwrap(AutoResume.make(cmd: cmd))
        XCTAssertTrue(AutoResume.guards(made))
        let spawned = AutoResume.step(made, .spawnSent(at: t0)).state
        XCTAssertTrue(AutoResume.guards(spawned))
        let empty = AutoResume.step(spawned, .output(byteCount: 0)).state
        XCTAssertTrue(AutoResume.guards(empty))
        XCTAssertFalse(AutoResume.guards(AutoResume.step(empty, .output(byteCount: 3)).state))
    }

    /// "Deadline gives up after five seconds".
    func testDeadlineGivesUpAfterFiveSeconds() throws {
        let (state, effect) = AutoResume.step(try sent(), .deadline(now: t0.addingTimeInterval(5)))
        XCTAssertEqual(effect, .giveUp)
        XCTAssertNil(state)
        XCTAssertFalse(AutoResume.guards(state))
    }

    // MARK: Edge cases

    /// "Empty output does not run".
    func testEmptyOutputDoesNotRun() throws {
        let before = try sent()
        let (state, effect) = AutoResume.step(before, .output(byteCount: 0))
        XCTAssertNil(effect)
        XCTAssertEqual(state, before)
        XCTAssertTrue(AutoResume.guards(state))
    }

    /// "Deadline before five seconds waits".
    func testDeadlineBeforeFiveSecondsWaits() throws {
        let before = try sent()
        let (state, effect) = AutoResume.step(before, .deadline(now: t0.addingTimeInterval(4.9)))
        XCTAssertNil(effect)
        XCTAssertEqual(state, before)
    }

    /// "Deadline without a spawn waits".
    func testDeadlineWithoutASpawnWaits() throws {
        let made = try XCTUnwrap(AutoResume.make(cmd: cmd))
        let (state, effect) = AutoResume.step(made, .deadline(now: t0.addingTimeInterval(3600)))
        XCTAssertNil(effect)
        XCTAssertEqual(state, made)
    }

    /// "Output after give-up runs nothing".
    func testOutputAfterGiveUpRunsNothing() throws {
        let (gaveUp, effect) = AutoResume.step(try sent(), .deadline(now: t0.addingTimeInterval(6)))
        XCTAssertEqual(effect, .giveUp)
        let (state, after) = AutoResume.step(gaveUp, .output(byteCount: 10))
        XCTAssertNil(state)
        XCTAssertNil(after)
    }

    /// "Deadline after the run gives no give-up".
    func testDeadlineAfterTheRunGivesNoGiveUp() throws {
        let (ran, effect) = AutoResume.step(try sent(), .output(byteCount: 12))
        XCTAssertEqual(effect, run(cmd))
        let (state, after) = AutoResume.step(ran, .deadline(now: t0.addingTimeInterval(5)))
        XCTAssertNil(state)
        XCTAssertNil(after)
    }

    /// "Run bytes are the command's UTF-8".
    func testRunBytesAreTheCommandsUTF8() throws {
        let made = AutoResume.make(cmd: "claude --resume café")
        let (_, effect) = AutoResume.step(made, .output(byteCount: 1))
        XCTAssertEqual(effect, .run(Data("claude --resume café".utf8) + Data([0x0D])))
    }

    /// "Refused or absent command makes no guard".
    func testRefusedOrAbsentCommandMakesNoGuard() {
        XCTAssertNil(AutoResume.make(cmd: "claude --resume a\nrm -rf ~"))
        XCTAssertNil(AutoResume.make(cmd: nil))
        XCTAssertFalse(AutoResume.guards(nil))
    }

    func testTheCardAndTheGiveUpToastSayWhatHappens() {
        XCTAssertEqual(AutoResume.resumingLine, "resuming…")
        XCTAssertEqual(AutoResume.timeout, 5)
        XCTAssertEqual(AutoResume.giveUpTitle, "resume skipped")
        XCTAssertEqual(
            AutoResume.giveUpLines, ["the shell printed nothing in 5 s", "the resume chip copies the command"])
    }
}
