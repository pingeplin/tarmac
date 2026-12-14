import TarmacKit
import XCTest

/// 2611.0011 "Dead card offer shows folder and command", "Reopen succeeds the dead id" (amended by 2612.0003: no
/// command line): what a dead card offers, and what its reopen spawns.
final class DeadCardOfferTests: XCTestCase {
    private let home = "/Users/u"

    private func makeOffer(_ cwd: String?, resume: String? = nil) throws -> DeadCardOffer.Offer {
        try XCTUnwrap(
            DeadCardOffer.make(
                record: TermRecord(lastCwd: cwd, resume: resume.map { ResumeRecord(cmd: $0) }), home: home)
        )
    }

    /// "Dead card offer shows folder and command".
    func testAFolderIsOfferedWithHomeShownAsTilde() throws {
        let offer = try makeOffer("/Users/u/w")
        XCTAssertEqual(offer.lines, ["reopen here  ⏎", "in ~/w"])
    }

    /// "Dead card offer shows folder and command".
    func testHomeIsReplacedOnlyAtAPathBoundary() throws {
        let offer = try makeOffer("/Users/u2/w")
        XCTAssertEqual(offer.lines, ["reopen here  ⏎", "in /Users/u2/w"])
        let atHome = try makeOffer("/Users/u")
        XCTAssertEqual(atHome.lines, ["reopen here  ⏎", "in ~"])
    }

    /// Spec 2612.0003 "Dead card strip has no command line" (D12): a card
    /// lost to a restart reopens by itself, so no strip names a command.
    func testDeadCardStripHasNoCommandLine() throws {
        let offer = try makeOffer("/Users/u/w", resume: "claude --resume 3f2a1b9c-0000-4000-8000-000000000000")
        XCTAssertEqual(offer.lines, ["reopen here  ⏎", "in ~/w"])
    }

    /// A record with only a command is still offered (the nil rule), with no line for it.
    func testAResumeAloneIsOfferedWithNoFolderLine() throws {
        let offer = try makeOffer(nil, resume: "echo HI")
        XCTAssertEqual(offer.lines, ["reopen here  ⏎"])
    }

    /// Spec 2612.0003 "Self-exited dead card keeps the manual strip".
    func testSelfExitedDeadCardKeepsTheManualStrip() throws {
        let offer = try XCTUnwrap(
            DeadCardOffer.make(record: nil, endedHere: true, lastCwd: "/Users/u/w", home: "/Users/u"))
        XCTAssertEqual(offer.lines, ["reopen here  ⏎", "in ~/w"])
    }

    /// "Dead card offer shows folder and command".
    func testNothingToOfferGivesNoOffer() {
        XCTAssertNil(DeadCardOffer.make(record: nil, home: home))
        XCTAssertNil(DeadCardOffer.make(record: TermRecord(lastCwd: nil), home: home))
        XCTAssertNil(
            DeadCardOffer.make(
                record: TermRecord(lastCwd: nil, resume: ResumeRecord(cmd: "echo a\necho b")), home: home))
    }

    /// "Dead card offer shows folder and command".
    func testARefusedResumeIsLeftOutOfAFolderOffer() throws {
        let offer = try makeOffer("/w", resume: "echo a\necho b")
        XCTAssertEqual(offer.lines, ["reopen here  ⏎", "in /w"])
    }

    // MARK: "Reopen succeeds the dead id"

    /// "Reopen succeeds the dead id".
    func testReopenSucceedsTheDeadIdInItsFolder() throws {
        let offer = try makeOffer("/w", resume: "echo HI")
        XCTAssertEqual(DeadCardOffer.reopen(offer, deadID: "T"), SpawnRequest(cwd: "/w", succeeds: "T"))
    }

    /// "Reopen succeeds the dead id".
    func testReopenWithNoFolderStillSucceedsTheDeadId() throws {
        let offer = try makeOffer(nil, resume: "echo HI")
        XCTAssertEqual(DeadCardOffer.reopen(offer, deadID: "T"), SpawnRequest(cwd: nil, succeeds: "T"))
    }

    // MARK: #412: a card that ended in this run

    private let record = TermRecord(lastCwd: "/Users/u/a", resume: ResumeRecord(cmd: "echo HI"))

    private func endedHere(_ lastCwd: String?) throws -> DeadCardOffer.Offer {
        try XCTUnwrap(DeadCardOffer.make(record: record, endedHere: true, lastCwd: lastCwd, home: home))
    }

    /// The app's folder is the freshest it knows (a restore corrects it); the
    /// record of an older restore is not.
    func testACardThatEndedHereShowsTheAppsFolderNotTheRecords() throws {
        XCTAssertEqual(try endedHere("/Users/u/b").lines, ["reopen here  ⏎", "in ~/b"])
    }

    func testACardThatEndedHereWithNoKnownFolderIsStillOffered() throws {
        let offer = try XCTUnwrap(DeadCardOffer.make(record: nil, endedHere: true, lastCwd: nil, home: home))
        XCTAssertEqual(offer.lines, ["reopen here  ⏎"])
    }

    /// The daemon's record of the dead id is at least as fresh as anything the
    /// app saw, so the reopen asks for no folder and the daemon picks it.
    func testACardThatEndedHereReopensInTheDaemonsFolder() throws {
        let offer = try endedHere("/Users/u/b")
        XCTAssertEqual(DeadCardOffer.reopen(offer, deadID: "T"), SpawnRequest(cwd: nil, succeeds: "T"))
    }

    func testAReopenOfACardThatEndedHereResumesNothing() {
        let record = TermRecord(lastCwd: "/Users/u/b", resume: ResumeRecord(cmd: "claude --resume abc"))
        XCTAssertNil(DeadCardOffer.resume(record: record, endedHere: true))
    }

    func testAReopenOfACardFoundDeadResumesItsRecordsCheckedCommand() {
        let record = TermRecord(lastCwd: "/Users/u/b", resume: ResumeRecord(cmd: "claude --resume abc"))
        XCTAssertEqual(DeadCardOffer.resume(record: record, endedHere: false), "claude --resume abc")
        let refused = TermRecord(lastCwd: nil, resume: ResumeRecord(cmd: "a\nb"))
        XCTAssertNil(DeadCardOffer.resume(record: refused, endedHere: false))
    }

    func testACardFoundDeadAtARestoreIsOfferedItsRecordUnchanged() {
        XCTAssertEqual(
            DeadCardOffer.make(record: record, endedHere: false, lastCwd: "/Users/u/b", home: home),
            DeadCardOffer.make(record: record, home: home)
        )
        XCTAssertNil(DeadCardOffer.make(record: nil, endedHere: false, lastCwd: "/Users/u/b", home: home))
    }

    // MARK: #412: Return arms a second after the exit

    func testReturnReopensACardThatEndedHereOnlyOneSecondAfterItsExit() {
        let ended = Date(timeIntervalSinceReferenceDate: 1000)
        XCTAssertEqual(DeadCardOffer.returnKey(endedAt: ended, now: ended), .reopenArming)
        XCTAssertEqual(DeadCardOffer.returnKey(endedAt: ended, now: ended + 0.999), .reopenArming)
        XCTAssertEqual(DeadCardOffer.returnKey(endedAt: ended, now: ended + 1), .reopen)
    }

    func testReturnReopensACardFoundDeadAtARestoreAtOnce() {
        XCTAssertEqual(DeadCardOffer.returnKey(endedAt: nil, now: Date()), .reopen)
    }
}
