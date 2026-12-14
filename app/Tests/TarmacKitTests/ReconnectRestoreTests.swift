import XCTest

@testable import TarmacKit

/// The reconnect half of `applyRestore` in `desktop/src/App.tsx`.
final class ReconnectRestoreTests: XCTestCase {
    private typealias Term = ReconnectRestore.Term

    private func reconcile(
        _ terms: [Term], live: Set<String>, replayFollows: Bool = false, anyBoardRunning: Bool = false
    ) -> ReconnectRestore.Outcome {
        ReconnectRestore.reconcile(
            terms, liveTerms: live, replayFollows: replayFollows, anyBoardRunning: anyBoardRunning)
    }

    private func dead(_ id: String, lostToRestart: Bool = false) -> Term {
        Term(termID: id, pty: .dead, lostToRestart: lostToRestart)
    }

    func testTerminalsTheDaemonStillOwnsAreLeftAlone() {
        let outcome = reconcile([Term(termID: "a", pty: .live), Term(termID: "b", pty: .live)], live: ["a", "b"])
        XCTAssertEqual(outcome.lost, [])
        XCTAssertFalse(outcome.daemonRestarted)
    }

    func testATerminalTheDaemonNoLongerOwnsIsLost() {
        let outcome = reconcile(
            [Term(termID: "a", pty: .live), Term(termID: "b", pty: .live), Term(termID: "c", pty: .live)],
            live: ["b"]
        )
        XCTAssertEqual(outcome.lost, ["a", "c"])
        XCTAssertFalse(outcome.daemonRestarted, "one survivor means the daemon did not restart")
    }

    func testAnEmptyLiveListForABoardThatHadALiveTerminalIsADaemonRestart() {
        let outcome = reconcile([Term(termID: "a", pty: .live), Term(termID: "b", pty: .dead)], live: [])
        XCTAssertEqual(outcome.lost, ["a"])
        XCTAssertTrue(outcome.daemonRestarted)
    }

    func testAnEmptyLiveListForABoardWithNothingLiveIsNotARestart() {
        let outcome = reconcile([Term(termID: "a", pty: .dead), Term(termID: "b", pty: .unspawned)], live: [])
        XCTAssertEqual(outcome.lost, [])
        XCTAssertFalse(outcome.daemonRestarted)
    }

    /// A restart is an empty live list. A daemon that lists any terminal is the
    /// one that was running before, whatever this board lost to it.
    func testLosingEveryLiveTerminalToADaemonThatListsAnotherIsNotARestart() {
        let outcome = reconcile([Term(termID: "a", pty: .live)], live: ["z"])
        XCTAssertEqual(outcome.lost, ["a"])
        XCTAssertFalse(outcome.daemonRestarted)
    }

    /// A card whose spawn has not been sent has lost nothing: it still spawns.
    func testATerminalThatNeverSpawnedIsNotLost() {
        let outcome = reconcile([Term(termID: "a", pty: .live), Term(termID: "b", pty: .unspawned)], live: ["a"])
        XCTAssertEqual(outcome.lost, [])
    }

    func testADeadTerminalIsNotLostTwice() {
        XCTAssertEqual(reconcile([Term(termID: "a", pty: .dead)], live: ["b"]).lost, [])
    }

    // MARK: - replayed history

    /// The first restore of a board on a connection is followed by each live
    /// terminal's whole ring, which a card that already shows it must not append.
    func testSurvivorsAreReplayedWhenAReplayFollows() {
        let outcome = reconcile(
            [
                Term(termID: "a", pty: .live), Term(termID: "b", pty: .live),
                Term(termID: "c", pty: .dead), Term(termID: "d", pty: .unspawned),
            ],
            live: ["a", "c", "d"], replayFollows: true
        )
        XCTAssertEqual(outcome.replayed, ["a"])
        XCTAssertEqual(outcome.lost, ["b"])
    }

    func testNothingIsReplayedOnALaterRestoreOfTheSameConnection() {
        let outcome = reconcile([Term(termID: "a", pty: .live)], live: ["a"], replayFollows: false)
        XCTAssertEqual(outcome.replayed, [])
    }

    // MARK: - restart

    func testARestartLosesEveryLiveTerminalOnEveryOtherBoard() {
        XCTAssertEqual(
            ReconnectRestore.lostToRestart([
                Term(termID: "a", pty: .live), Term(termID: "b", pty: .dead),
                Term(termID: "c", pty: .unspawned), Term(termID: "d", pty: .live),
            ]),
            ["a", "d"]
        )
    }

    /// Spec 2612.0003 "Restart toast names the auto reopen" (D12).
    func testRestartToastNamesTheAutoReopen() {
        XCTAssertEqual(ReconnectRestore.restartToastTitle, "daemon restarted — terminals lost")
        XCTAssertEqual(ReconnectRestore.restartToastBody, "terminals reopen as each board is shown")
    }

    // MARK: - restart-lost (spec 2612.0003, D7, D14)

    /// "Lost in a live daemon is not restart-lost".
    func testLostInALiveDaemonIsNotRestartLost() {
        let outcome = reconcile([Term(termID: "a", pty: .live), Term(termID: "b", pty: .live)], live: ["a"])
        XCTAssertEqual(outcome.lost, ["b"])
        XCTAssertFalse(outcome.daemonRestarted)
        XCTAssertEqual(outcome.restartLost, [])
    }

    /// "Full restart marks every lost card restart-lost".
    func testFullRestartMarksEveryLostCardRestartLost() {
        let outcome = reconcile(
            [Term(termID: "a", pty: .live), Term(termID: "b", pty: .live), dead("c")], live: [],
            anyBoardRunning: false)
        XCTAssertEqual(outcome.lost, ["a", "b"])
        XCTAssertTrue(outcome.daemonRestarted)
        XCTAssertEqual(outcome.restartLost, ["a", "b"])
    }

    /// "Another board running is not a restart".
    func testAnotherBoardRunningIsNotARestart() {
        let outcome = reconcile(
            [Term(termID: "a", pty: .live), Term(termID: "b", pty: .live)], live: [], anyBoardRunning: true)
        XCTAssertEqual(outcome.lost, ["a", "b"])
        XCTAssertFalse(outcome.daemonRestarted)
        XCTAssertEqual(outcome.restartLost, [])
    }

    // MARK: - reopen (spec 2612.0003, D8)

    /// "Restart-lost cards are reopened in card order".
    func testRestartLostCardsAreReopenedInCardOrder() {
        let terms = [
            Term(termID: "a", pty: .live, lostToRestart: true), dead("b", lostToRestart: true), dead("c"),
            dead("d", lostToRestart: true),
        ]
        XCTAssertEqual(ReconnectRestore.toReopen(terms, liveTerms: []), ["b", "d"])
    }

    /// "Live card is never reopened".
    func testLiveCardIsNeverReopened() {
        XCTAssertEqual(ReconnectRestore.toReopen([dead("b", lostToRestart: true)], liveTerms: ["b"]), [])
    }

    /// "Self-exited dead card keeps the manual strip": a #412 card is not
    /// reopened by itself (its strip is `DeadCardOfferTests`').
    func testSelfExitedDeadCardKeepsTheManualStrip() {
        XCTAssertEqual(ReconnectRestore.toReopen([dead("c"), dead("d", lostToRestart: true)], liveTerms: []), ["d"])
    }

    /// "Reopen request carries the record's command".
    func testReopenRequestCarriesTheRecordsCommand() {
        let record = TermRecord(lastCwd: "/w", resume: ResumeRecord(cmd: "claude --resume abc"))
        let reopen = ReconnectRestore.reopen(record: record, deadID: "t-1")
        XCTAssertEqual(reopen.spawn, SpawnRequest(cwd: nil, succeeds: "t-1"))
        XCTAssertEqual(reopen.resume, "claude --resume abc")
    }

    /// "Reopen with no record has no folder or command".
    func testReopenWithNoRecordHasNoFolderOrCommand() {
        let reopen = ReconnectRestore.reopen(record: nil, deadID: "t-2")
        XCTAssertEqual(reopen.spawn, SpawnRequest(cwd: nil, succeeds: "t-2"))
        XCTAssertNil(reopen.resume)
    }

    func testAReopenDropsARefusedCommand() {
        let record = TermRecord(lastCwd: "/w", resume: ResumeRecord(cmd: "echo a\necho b"))
        XCTAssertNil(ReconnectRestore.reopen(record: record, deadID: "t-1").resume)
    }

    // MARK: - after the reopens (spec 2612.0003, D10)

    private let pairs: [(dead: String, successor: String)] = [("b", "b2"), ("d", "d2")]

    /// "Reopened selected card keeps the selection".
    func testReopenedSelectedCardKeepsTheSelection() {
        let after = ReconnectRestore.afterReopen(reopened: pairs, selected: "d", keys: .terminal("d"))
        XCTAssertEqual(after.prime, "d2")
        XCTAssertEqual(after.select, "d2")
        XCTAssertTrue(after.takeKeys)
    }

    /// "Unselected reopen keeps the selection and keys".
    func testUnselectedReopenKeepsTheSelectionAndKeys() {
        let onDoc = ReconnectRestore.afterReopen(reopened: pairs, selected: "x", keys: .other)
        XCTAssertEqual(onDoc.prime, "b2")
        XCTAssertNil(onDoc.select)
        XCTAssertFalse(onDoc.takeKeys)

        let onBoard = ReconnectRestore.afterReopen(reopened: pairs, selected: nil, keys: .board)
        XCTAssertEqual(onBoard.prime, "b2")
        XCTAssertNil(onBoard.select)
        XCTAssertTrue(onBoard.takeKeys)

        XCTAssertFalse(ReconnectRestore.afterReopen(reopened: pairs, selected: nil, keys: .terminal("a")).takeKeys)
    }

    /// "Nothing reopened changes nothing".
    func testNothingReopenedChangesNothing() {
        for keys: ReconnectRestore.KeysAt in [.board, .terminal("d"), .other] {
            for selected in [nil, "d"] {
                let after = ReconnectRestore.afterReopen(reopened: [], selected: selected, keys: keys)
                XCTAssertNil(after.prime)
                XCTAssertNil(after.select)
                XCTAssertFalse(after.takeKeys)
            }
        }
    }
}
