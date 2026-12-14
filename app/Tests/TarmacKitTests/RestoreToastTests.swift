import TarmacKit
import XCTest

/// Spec 2612.0003 (D6): the toast that says what a first-visit restore
/// brought back, counted over its cold spawns.
final class RestoreToastTests: XCTestCase {
    private func term(_ id: String, spawn: SpawnRequest?, resume: String? = nil) -> BoardRestore.Term {
        .fixture(id, spawn: spawn, resume: resume)
    }

    private func plan(_ terms: [BoardRestore.Term]) -> BoardRestore.Plan {
        BoardRestore.Plan(terms: terms, docs: [], droppedDocPaths: [])
    }

    /// "Restore toast counts folders and sessions".
    func testRestoreToastCountsFoldersAndSessions() {
        let toast = RestoreToast.make(
            plan: plan([
                term("a", spawn: SpawnRequest(cwd: "/a", succeeds: "A"), resume: "claude --resume a"),
                term("b", spawn: SpawnRequest(cwd: "/b", succeeds: "B")),
                term("c", spawn: SpawnRequest(succeeds: "C"), resume: "claude --resume c"),
                term("d", spawn: nil, resume: "claude --resume d"),
            ]))
        XCTAssertEqual(toast?.title, "restored")
        XCTAssertEqual(toast?.lines, ["2 terminals back in their folders", "2 agent sessions resuming"])
    }

    /// "Toast singular and zero lines".
    func testToastSingularAndZeroLines() {
        let one = RestoreToast.make(
            plan: plan([term("a", spawn: SpawnRequest(cwd: "/a", succeeds: "A"), resume: "claude --resume a")]))
        XCTAssertEqual(one?.lines, ["1 terminal back in its folder", "1 agent session resuming"])
        XCTAssertNil(
            RestoreToast.make(
                plan: plan([term("a", spawn: SpawnRequest(succeeds: "A")), term("b", spawn: SpawnRequest())])))
    }

    /// "Toast leaves out a zero-count line".
    func testToastLeavesOutAZeroCountLine() {
        XCTAssertEqual(
            RestoreToast.make(plan: plan([term("a", spawn: SpawnRequest(cwd: "/a", succeeds: "A"))]))?.lines,
            ["1 terminal back in its folder"]
        )
        XCTAssertEqual(
            RestoreToast.make(plan: plan([term("a", spawn: SpawnRequest(succeeds: "A"), resume: "claude --resume a")]))?
                .lines,
            ["1 agent session resuming"]
        )
    }
}
