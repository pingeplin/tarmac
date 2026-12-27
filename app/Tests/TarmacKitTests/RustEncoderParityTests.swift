import TarmacKit
import XCTest

/// Every hex string here is what `tarmac_protocol::encode` (rmp_serde
/// `to_vec_named`) emits for the `Msg` named above it — captured from the Rust
/// crate, never hand-written. docs/protocol.md requires decode and round-trip;
/// pinning the bytes for every message means a frame the Swift app sends is
/// one the daemon's own suite already exercises: `t` first, then the struct's
/// fields in declaration order, `nil` for an `Option` the Rust side does not skip.
final class RustEncoderParityTests: XCTestCase {
    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined(separator: " ")
    }

    private func assertParity(
        _ message: Message,
        _ rustHex: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let payload = hexData(rustHex)
        XCTAssertEqual(try Message.decode(payload: payload), message, file: file, line: line)
        XCTAssertEqual(hex(message.encodedPayload()), hex(payload), file: file, line: line)
    }

    func testHandshake() {
        // Msg::Hello { role: "cli", v: 1, app_version: None }
        assertParity(
            .hello(role: "cli", v: 1),
            "83 a1 74 a5 68 65 6c 6c 6f a4 72 6f 6c 65 a3 63 6c 69 a1 76 01"
        )
        // Msg::Hello { role: "app", v: 1, app_version: Some("9.9.9") }
        assertParity(
            .hello(role: "app", v: 1, appVersion: "9.9.9"),
            """
            84 a1 74 a5 68 65 6c 6c 6f a4 72 6f 6c 65 a3 61 70 70 a1 76 01 ab 61 70
            70 5f 76 65 72 73 69 6f 6e a5 39 2e 39 2e 39
            """
        )
        // Msg::Ack
        assertParity(.ack, "81 a1 74 a3 61 63 6b")
        // Msg::Err { msg: "boom" }
        assertParity(.err(msg: "boom"), "82 a1 74 a3 65 72 72 a3 6d 73 67 a4 62 6f 6f 6d")
    }

    func testHelloOK() {
        // Msg::HelloOk { v: 1, .. all None }
        assertParity(.helloOK(v: 1), "82 a1 74 a8 68 65 6c 6c 6f 5f 6f 6b a1 76 01")
        // Msg::HelloOk { v: 1, daemon_version: Some("0.13.1"), daemon_pid: Some(4242),
        //   app_version: None, app_connected: None } — what an `app` client receives.
        assertParity(
            .helloOK(v: 1, daemonVersion: "0.13.1", daemonPid: 4242),
            """
            84 a1 74 a8 68 65 6c 6c 6f 5f 6f 6b a1 76 01 ae 64 61 65 6d 6f 6e 5f 76
            65 72 73 69 6f 6e a6 30 2e 31 33 2e 31 aa 64 61 65 6d 6f 6e 5f 70 69 64
            cd 10 92
            """
        )
        // Msg::HelloOk { v: 1, daemon_version: Some("0.13.1"), daemon_pid: Some(70000),
        //   app_version: Some("8.8.8"), app_connected: Some(true) }
        assertParity(
            .helloOK(v: 1, daemonVersion: "0.13.1", daemonPid: 70000, appVersion: "8.8.8", appConnected: true),
            """
            86 a1 74 a8 68 65 6c 6c 6f 5f 6f 6b a1 76 01 ae 64 61 65 6d 6f 6e 5f 76
            65 72 73 69 6f 6e a6 30 2e 31 33 2e 31 aa 64 61 65 6d 6f 6e 5f 70 69 64
            ce 00 01 11 70 ab 61 70 70 5f 76 65 72 73 69 6f 6e a5 38 2e 38 2e 38 ad
            61 70 70 5f 63 6f 6e 6e 65 63 74 65 64 c3
            """
        )
        // Msg::HelloOk { v: 1, daemon_version: Some("0.13.1"), daemon_pid: Some(1),
        //   app_version: None, app_connected: Some(false) }
        assertParity(
            .helloOK(v: 1, daemonVersion: "0.13.1", daemonPid: 1, appConnected: false),
            """
            85 a1 74 a8 68 65 6c 6c 6f 5f 6f 6b a1 76 01 ae 64 61 65 6d 6f 6e 5f 76
            65 72 73 69 6f 6e a6 30 2e 31 33 2e 31 aa 64 61 65 6d 6f 6e 5f 70 69 64
            01 ad 61 70 70 5f 63 6f 6e 6e 65 63 74 65 64 c2
            """
        )
    }

    func testDocVerbs() {
        // Msg::Open { path: "/a.md", term_id: None, board_id: None }
        assertParity(
            .open(path: "/a.md", termID: nil),
            "82 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64"
        )
        // Msg::Open { path: "/a.md", term_id: Some("t9"), board_id: Some("board-1") }
        assertParity(
            .open(path: "/a.md", termID: "t9", boardID: "board-1"),
            """
            84 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64 a7 74 65 72 6d
            5f 69 64 a2 74 39 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """
        )
        // Msg::Open { path: "/a.md", term_id: None, board_id: Some("board-1") }
        assertParity(
            .open(path: "/a.md", termID: nil, boardID: "board-1"),
            """
            83 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64 a8 62 6f 61 72
            64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """
        )
        // Msg::DocRead { path: "/a.md" }
        assertParity(
            .docRead(path: "/a.md"),
            "82 a1 74 a8 64 6f 63 5f 72 65 61 64 a4 70 61 74 68 a5 2f 61 2e 6d 64"
        )
        // Msg::DocClose { path: "/a.md" } — conformance vector 10.
        assertParity(
            .docClose(path: "/a.md"),
            "82 a1 74 a9 64 6f 63 5f 63 6c 6f 73 65 a4 70 61 74 68 a5 2f 61 2e 6d 64"
        )
        // Msg::DocRefresh { path: "/a.md" } — conformance vector 11.
        assertParity(
            .docRefresh(path: "/a.md"),
            "82 a1 74 ab 64 6f 63 5f 72 65 66 72 65 73 68 a4 70 61 74 68 a5 2f 61 2e 6d 64"
        )
    }

    /// 2611.0002 "Swift encoder matches Rust bytes".
    func testDataFile() {
        // Msg::DataFile { board_id: "board-0", path: "/a/dash.html", file: Some("/a/stats.json") }
        // — conformance vector 14.
        assertParity(
            .dataFile(boardID: "board-0", path: "/a/dash.html", file: "/a/stats.json"),
            """
            84 a1 74 a9 64 61 74 61 5f 66 69 6c 65 a8 62 6f 61 72 64 5f 69 64 a7 62
            6f 61 72 64 2d 30 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68 2e 68 74 6d 6c
            a4 66 69 6c 65 ad 2f 61 2f 73 74 61 74 73 2e 6a 73 6f 6e
            """
        )
        // Msg::DataFile { board_id: "board-0", path: "/a/dash.html", file: None } — conformance vector 15.
        assertParity(
            .dataFile(boardID: "board-0", path: "/a/dash.html"),
            """
            83 a1 74 a9 64 61 74 61 5f 66 69 6c 65 a8 62 6f 61 72 64 5f 69 64 a7 62
            6f 61 72 64 2d 30 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68 2e 68 74 6d 6c
            """
        )
    }

    /// 2611.0003 "Push and doc event vectors survive Swift codec". The spec's vectors 16 and 17: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testPushAndDocEvent() {
        // Msg::Push { path: "/a/dash.html", value: "{\"n\":1}" } — conformance vector 16.
        assertParity(
            .push(path: "/a/dash.html", value: #"{"n":1}"#),
            """
            83 a1 74 a4 70 75 73 68 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68 2e 68 74
            6d 6c a5 76 61 6c 75 65 a7 7b 22 6e 22 3a 31 7d
            """
        )
        // Msg::DocEvent { path: "/a/dash.html", value: "{\"n\":1}" } — conformance vector 17.
        assertParity(
            .docEvent(path: "/a/dash.html", value: #"{"n":1}"#),
            """
            83 a1 74 a9 64 6f 63 5f 65 76 65 6e 74 a4 70 61 74 68 ac 2f 61 2f 64 61
            73 68 2e 68 74 6d 6c a5 76 61 6c 75 65 a7 7b 22 6e 22 3a 31 7d
            """
        )
    }

    /// 2611.0009 "Report wire frames match in both codecs". The spec's vectors 20 to 24: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testReportTermReportAndTypedInput() {
        // Msg::Report { term_id: "t1", kind: "blocked", text: Some("ok?") } — conformance vector 20.
        assertParity(
            .report(termID: "t1", kind: "blocked", text: "ok?"),
            """
            84 a1 74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 6b 69
            6e 64 a7 62 6c 6f 63 6b 65 64 a4 74 65 78 74 a3 6f 6b 3f
            """
        )
        // Msg::Report { term_id: "t1", kind: "clear", text: None } — conformance vector 21.
        assertParity(
            .report(termID: "t1", kind: "clear", text: nil),
            """
            83 a1 74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 6b 69
            6e 64 a5 63 6c 65 61 72
            """
        )
        // Msg::TermReport { term_id: "t1", kind: Some("done"), text: Some("ok"),
        //   at_ms: Some(1700000000000), proc: Some("claude"), read: true } — conformance vector 22.
        assertParity(
            .termReport(termID: "t1", kind: "done", text: "ok", atMs: 1_700_000_000_000, proc: "claude", read: true),
            """
            87 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2
            74 31 a4 6b 69 6e 64 a4 64 6f 6e 65 a4 74 65 78 74 a2 6f 6b a5 61 74 5f
            6d 73 cf 00 00 01 8b cf e5 68 00 a4 70 72 6f 63 a6 63 6c 61 75 64 65 a4
            72 65 61 64 c3
            """
        )
        // Msg::TermReport { term_id: "t1", .. all None, read: false } — conformance vector 23.
        assertParity(
            .termReport(termID: "t1", kind: nil, text: nil, atMs: nil, proc: nil, read: false),
            "82 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31"
        )
        // Msg::Input { term_id: "t1", bytes: b"a", typed: true } — conformance vector 24.
        assertParity(
            .input(termID: "t1", bytes: Data("a".utf8), typed: true),
            """
            84 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a5 62 79 74
            65 73 c4 01 61 a5 74 79 70 65 64 c3
            """
        )
    }

    /// 2611.0007 "Term records and succeeds survive both codecs". The spec's vectors 18 and 19: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testTermRecordsAndSucceeds() {
        // Msg::Restore { docs: [], tiles: [], board: None, board_id: None, live_terms: [],
        //   term_records: {"t1": TermRecord { last_cwd: Some("/w") }} } — conformance vector 18.
        assertParity(
            .restore(
                docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [],
                termRecords: ["t1": TermRecord(lastCwd: "/w")]
            ),
            """
            84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90
            ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 81 a2 74 31 81 a8 6c 61 73 74 5f
            63 77 64 a2 2f 77
            """
        )
        // Msg::SpawnTerm { term_id: "t1", cols: 80, rows: 24, cwd: None, cmd: None,
        //   board_id: None, inherit_cwd_from: None, succeeds: Some("t0") } — conformance vector 19.
        assertParity(
            .spawnTerm(termID: "t1", cols: 80, rows: 24, cwd: nil, cmd: nil, succeeds: "t0"),
            """
            87 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d a7 74 65 72 6d 5f 69 64 a2 74
            31 a4 63 6f 6c 73 50 a4 72 6f 77 73 18 a3 63 77 64 c0 a3 63 6d 64 c0 a8
            73 75 63 63 65 65 64 73 a2 74 30
            """
        )
    }

    /// 2611.0011 "Resume wire frames match in both codecs". The spec's vectors 25 to 27: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testResumeAndTheResumeRecord() {
        // Msg::Resume { term_id: "t1", cmd: Some("claude --resume ab-12") } — conformance vector 25.
        assertParity(
            .resume(termID: "t1", cmd: "claude --resume ab-12"),
            """
            83 a1 74 a6 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31 a3 63 6d
            64 b5 63 6c 61 75 64 65 20 2d 2d 72 65 73 75 6d 65 20 61 62 2d 31 32
            """
        )
        // Msg::Resume { term_id: "t1", cmd: None } — conformance vector 26.
        assertParity(
            .resume(termID: "t1", cmd: nil),
            "82 a1 74 a6 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31"
        )
        // Msg::Restore { .., term_records: {"t1": TermRecord { last_cwd: Some("/w"),
        //   resume: Some(ResumeRecord { cmd: "claude --resume ab-12" }) }} } — conformance vector 27.
        assertParity(
            .restore(
                docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [],
                termRecords: ["t1": TermRecord(lastCwd: "/w", resume: ResumeRecord(cmd: "claude --resume ab-12"))]
            ),
            """
            84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90
            ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 81 a2 74 31 82 a8 6c 61 73 74 5f
            63 77 64 a2 2f 77 a6 72 65 73 75 6d 65 81 a3 63 6d 64 b5 63 6c 61 75 64
            65 20 2d 2d 72 65 73 75 6d 65 20 61 62 2d 31 32
            """
        )
    }

    /// 2611.0015 "Resume push wire frames match in both codecs". The spec's vectors 36 and 37: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testTermResume() {
        // Msg::TermResume { term_id: "t1", cmd: Some("claude --resume ab-12") } — conformance vector 36.
        assertParity(
            .termResume(termID: "t1", cmd: "claude --resume ab-12"),
            """
            83 a1 74 ab 74 65 72 6d 5f 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2
            74 31 a3 63 6d 64 b5 63 6c 61 75 64 65 20 2d 2d 72 65 73 75 6d 65 20 61
            62 2d 31 32
            """
        )
        // Msg::TermResume { term_id: "t1", cmd: None } — conformance vector 37.
        assertParity(
            .termResume(termID: "t1", cmd: nil),
            "82 a1 74 ab 74 65 72 6d 5f 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31"
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs". The spec's vectors 38 to 43: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testTermNew() {
        // Msg::TermNew { req_id: None, cmd: "echo hi", cwd: "/tmp", term_id: Some("t1"), board_id: None } — conformance vector 38.
        assertParity(
            .termNew(reqID: nil, cmd: "echo hi", cwd: "/tmp", termID: "t1", boardID: nil),
            """
            84 a1 74 a8 74 65 72 6d 5f 6e 65 77 a3 63 6d 64 a7 65 63 68 6f 20 68 69
            a3 63 77 64 a4 2f 74 6d 70 a7 74 65 72 6d 5f 69 64 a2 74 31
            """
        )
        // Msg::TermNew { req_id: Some(1), .., board_id: Some("board-0") } — conformance vector 39.
        assertParity(
            .termNew(reqID: 1, cmd: "echo hi", cwd: "/tmp", termID: "t1", boardID: "board-0"),
            """
            86 a1 74 a8 74 65 72 6d 5f 6e 65 77 a6 72 65 71 5f 69 64 01 a3 63 6d 64
            a7 65 63 68 6f 20 68 69 a3 63 77 64 a4 2f 74 6d 70 a7 74 65 72 6d 5f 69
            64 a2 74 31 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30
            """
        )
        // Msg::TermNewOk { req_id: Some(1), term_id: "t9" } — conformance vector 40.
        assertParity(
            .termNewOK(reqID: 1, termID: "t9"),
            """
            83 a1 74 ab 74 65 72 6d 5f 6e 65 77 5f 6f 6b a6 72 65 71 5f 69 64 01 a7
            74 65 72 6d 5f 69 64 a2 74 39
            """
        )
        // Msg::TermNewOk { req_id: None, term_id: "t9" } — conformance vector 41.
        assertParity(
            .termNewOK(reqID: nil, termID: "t9"),
            "82 a1 74 ab 74 65 72 6d 5f 6e 65 77 5f 6f 6b a7 74 65 72 6d 5f 69 64 a2 74 39"
        )
        // Msg::TermNewErr { req_id: 1, msg: "m" } — conformance vector 42.
        assertParity(
            .termNewErr(reqID: 1, msg: "m"),
            "83 a1 74 ac 74 65 72 6d 5f 6e 65 77 5f 65 72 72 a6 72 65 71 5f 69 64 01 a3 6d 73 67 a1 6d"
        )
        // Msg::Input { term_id: "t9", bytes: b"echo hi\r", typed: false, hold: true } — conformance vector 43.
        assertParity(
            .input(termID: "t9", bytes: Data("echo hi\r".utf8), hold: true),
            """
            84 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 39 a5 62 79 74
            65 73 c4 08 65 63 68 6f 20 68 69 0d a4 68 6f 6c 64 c3
            """
        )
    }

    /// 2612.0002 "Capture frames round trip in both codecs". The spec's vectors 45 to 49: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testCapture() {
        let png = Data([0x89, 0x50, 0x4E, 0x47])
        // Msg::Capture { req_id: None, board_ids: None, path: "/w/a.html", budget_ms: None } — conformance vector 45.
        assertParity(
            .capture(reqID: nil, boardIDs: nil, path: "/w/a.html", budgetMs: nil),
            "82 a1 74 a7 63 61 70 74 75 72 65 a4 70 61 74 68 a9 2f 77 2f 61 2e 68 74 6d 6c"
        )
        // Msg::Capture { req_id: Some(1), board_ids: Some(["board-0", "board-1"]), .., budget_ms: Some(8000) } — vector 46.
        assertParity(
            .capture(reqID: 1, boardIDs: ["board-0", "board-1"], path: "/w/a.html", budgetMs: 8000),
            """
            85 a1 74 a7 63 61 70 74 75 72 65 a6 72 65 71 5f 69 64 01 a9 62 6f 61 72
            64 5f 69 64 73 92 a7 62 6f 61 72 64 2d 30 a7 62 6f 61 72 64 2d 31 a4 70
            61 74 68 a9 2f 77 2f 61 2e 68 74 6d 6c a9 62 75 64 67 65 74 5f 6d 73 cd
            1f 40
            """
        )
        // Msg::CaptureOk { req_id: Some(1), board_id: "board-1", .., animating: false } — conformance vector 47.
        assertParity(
            .captureOK(reqID: 1, boardID: "board-1", png: png, width: 1196, height: 736, scale: 2, animating: false),
            """
            88 a1 74 aa 63 61 70 74 75 72 65 5f 6f 6b a6 72 65 71 5f 69 64 01 a8 62
            6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 70 6e 67 c4 04 89 50 4e
            47 a5 77 69 64 74 68 cd 04 ac a6 68 65 69 67 68 74 cd 02 e0 a5 73 63 61
            6c 65 02 a9 61 6e 69 6d 61 74 69 6e 67 c2
            """
        )
        // Msg::CaptureOk { req_id: None, board_id: "board-1", .., animating: true } — conformance vector 48.
        assertParity(
            .captureOK(reqID: nil, boardID: "board-1", png: png, width: 1196, height: 736, scale: 2, animating: true),
            """
            87 a1 74 aa 63 61 70 74 75 72 65 5f 6f 6b a8 62 6f 61 72 64 5f 69 64 a7
            62 6f 61 72 64 2d 31 a3 70 6e 67 c4 04 89 50 4e 47 a5 77 69 64 74 68 cd
            04 ac a6 68 65 69 67 68 74 cd 02 e0 a5 73 63 61 6c 65 02 a9 61 6e 69 6d
            61 74 69 6e 67 c3
            """
        )
        // Msg::CaptureErr { req_id: 1, msg: "m" } — conformance vector 49.
        assertParity(
            .captureErr(reqID: 1, msg: "m"),
            "83 a1 74 ab 63 61 70 74 75 72 65 5f 65 72 72 a6 72 65 71 5f 69 64 01 a3 6d 73 67 a1 6d"
        )
    }

    /// 2611.0013 "Inbox wire frames match in both codecs". The spec's vectors 28 to 30: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testThePlaceOfAReportAndTheBoardOfABellAndAnExit() {
        // Msg::TermReport { term_id: "t1", kind: Some("blocked"), text: None, at_ms: Some(1700000000000),
        //   proc: None, read: false, board_id: Some("board-1"), cwd: Some("/w") } — conformance vector 28.
        assertParity(
            .termReport(
                termID: "t1", kind: "blocked", text: nil, atMs: 1_700_000_000_000, proc: nil, read: false,
                boardID: "board-1", cwd: "/w"
            ),
            """
            86 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2
            74 31 a4 6b 69 6e 64 a7 62 6c 6f 63 6b 65 64 a5 61 74 5f 6d 73 cf 00 00
            01 8b cf e5 68 00 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3
            63 77 64 a2 2f 77
            """
        )
        // Msg::Bell { term_id: "t1", board_id: Some("board-1") } — conformance vector 29.
        assertParity(
            .bell(termID: "t1", boardID: "board-1"),
            """
            83 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31 a8 62 6f 61 72
            64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """
        )
        // Msg::Exit { term_id: "t1", code: Some(3), board_id: Some("board-1") } — conformance vector 30.
        assertParity(
            .exit(termID: "t1", code: 3, boardID: "board-1"),
            """
            84 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65
            03 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """
        )
    }

    /// 2611.0012 "Events wire frames match in both codecs". The spec's vectors 31 to 35, captured by `tarmac-protocol`'s
    /// own vector tests.
    func testTheFactsForScripts() {
        // Msg::Subscribe { kinds: Some(["exit", "report"]), term_id: Some("t1") } — conformance vector 31.
        assertParity(
            .subscribe(kinds: ["exit", "report"], termID: "t1"),
            """
            83 a1 74 a9 73 75 62 73 63 72 69 62 65 a5 6b 69 6e 64 73 92 a4 65 78 69
            74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            """
        )
        // Msg::Subscribe { kinds: None, term_id: None } — conformance vector 32.
        assertParity(.subscribe(kinds: nil, termID: nil), "81 a1 74 a9 73 75 62 73 63 72 69 62 65")
        // Msg::TermsList — conformance vector 33.
        assertParity(.termsList, "81 a1 74 aa 74 65 72 6d 73 5f 6c 69 73 74")
        // Msg::Terms { terms: [TermInfo { term_id: "t1", board_id: "board-0", cwd: Some("/w"),
        //   proc: Some("zsh") }] } — conformance vector 34.
        assertParity(
            .terms([TermInfo(termID: "t1", boardID: "board-0", cwd: "/w", proc: "zsh")]),
            """
            82 a1 74 a5 74 65 72 6d 73 a5 74 65 72 6d 73 91 84 a7 74 65 72 6d 5f 69
            64 a2 74 31 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30 a3 63 77
            64 a2 2f 77 a4 70 72 6f 63 a3 7a 73 68
            """
        )
        // Msg::Terms { terms: [TermInfo { term_id: "t1", board_id: "board-0", cwd: None, proc: None }] }
        //   — conformance vector 35.
        assertParity(
            .terms([TermInfo(termID: "t1", boardID: "board-0")]),
            """
            82 a1 74 a5 74 65 72 6d 73 a5 74 65 72 6d 73 91 82 a7 74 65 72 6d 5f 69
            64 a2 74 31 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30
            """
        )
    }

    /// The daemon's `BTreeMap` writes the records in key order, whatever order
    /// they were made in; the Rust capture is `term_records_are_written_in_key_order`.
    func testTermRecordsAreWrittenInKeyOrder() {
        let records = Dictionary(
            uniqueKeysWithValues: ["f", "e", "d", "c", "b", "a"].map { ($0, TermRecord(lastCwd: nil)) })
        // Msg::Restore { docs: [], tiles: [], …, term_records: {"a".."f": TermRecord { last_cwd: None }} }
        assertParity(
            .restore(docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [], termRecords: records),
            """
            84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90
            ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 86 a1 61 80 a1 62 80 a1 63 80 a1
            64 80 a1 65 80 a1 66 80
            """
        )
    }

    func testScrollback() {
        // Msg::ScrollbackRequest { term_id: "t1" } — conformance vector 12.
        assertParity(
            .scrollbackRequest(termID: "t1"),
            """
            82 a1 74 b2 73 63 72 6f 6c 6c 62 61 63 6b 5f 72 65 71 75 65 73 74 a7 74
            65 72 6d 5f 69 64 a2 74 31
            """
        )
        // Msg::Scrollback { term_id: "t1", bytes: b"hi\n" } — conformance vector 13.
        assertParity(
            .scrollback(termID: "t1", bytes: Data("hi\n".utf8)),
            """
            83 a1 74 aa 73 63 72 6f 6c 6c 62 61 63 6b a7 74 65 72 6d 5f 69 64 a2 74
            31 a5 62 79 74 65 73 c4 03 68 69 0a
            """
        )
        // Msg::Scrollback { term_id: "t1", bytes: [] } — the always-sent empty reply.
        assertParity(
            .scrollback(termID: "t1", bytes: Data()),
            """
            83 a1 74 aa 73 63 72 6f 6c 6c 62 61 63 6b a7 74 65 72 6d 5f 69 64 a2 74
            31 a5 62 79 74 65 73 c4 00
            """
        )
    }

    func testLayout() {
        // Conformance vector 6, which Rust re-encodes byte-for-byte
        // (`m3_keyless_layout_decodes_board_id_none`).
        assertParity(
            .layout(
                dock: ["/a.md"],
                tiles: [LayoutTile(kind: "term"), LayoutTile(kind: "doc", path: "/a.md")],
                board: nil,
                boardID: nil
            ),
            """
            83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64 a5 74
            69 6c 65 73 92 81 a4 6b 69 6e 64 a4 74 65 72 6d 82 a4 6b 69 6e 64 a3 64
            6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            """
        )
        // Conformance vector 8.
        assertParity(
            .layout(
                dock: ["/a.md"],
                tiles: [LayoutTile(kind: "doc", path: "/a.md", x: 120, y: 80, w: 470, h: 330, z: 2)],
                board: BoardViewport(zoom: 0.82, cx: 640, cy: 360),
                boardID: nil
            ),
            """
            84 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64 a5 74
            69 6c 65 73 91 87 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e
            6d 64 a1 78 cb 40 5e 00 00 00 00 00 00 a1 79 cb 40 54 00 00 00 00 00 00
            a1 77 cb 40 7d 60 00 00 00 00 00 a1 68 cb 40 74 a0 00 00 00 00 00 a1 7a
            02 a5 62 6f 61 72 64 83 a4 7a 6f 6f 6d cb 3f ea 3d 70 a3 d7 0a 3d a2 63
            78 cb 40 84 00 00 00 00 00 00 a2 63 79 cb 40 76 80 00 00 00 00 00
            """
        )
        // Msg::Layout { dock: ["/b.md"], tiles: [
        //   Tile { kind: "term", x: 92.0, y: 108.5, w: 470.0, h: 330.0, z: 0, term_id: "t1" },
        //   Tile { kind: "doc", path: "/c.md", z: -3, loose: true, shelf: false }],
        //   board: BoardViewport { zoom: 1.0, cx: 0.0, cy: -12.25 }, board_id: "board-1" }
        assertParity(
            .layout(
                dock: ["/b.md"],
                tiles: [
                    LayoutTile(kind: "term", x: 92, y: 108.5, w: 470, h: 330, z: 0, termID: "t1"),
                    LayoutTile(kind: "doc", path: "/c.md", z: -3, loose: true, shelf: false),
                ],
                board: BoardViewport(zoom: 1.0, cx: 0, cy: -12.25),
                boardID: "board-1"
            ),
            """
            85 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 91 a5 2f 62 2e 6d 64 a5 74
            69 6c 65 73 92 87 a4 6b 69 6e 64 a4 74 65 72 6d a1 78 cb 40 57 00 00 00
            00 00 00 a1 79 cb 40 5b 20 00 00 00 00 00 a1 77 cb 40 7d 60 00 00 00 00
            00 a1 68 cb 40 74 a0 00 00 00 00 00 a1 7a 00 a7 74 65 72 6d 5f 69 64 a2
            74 31 85 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 63 2e 6d 64 a1
            7a fd a5 6c 6f 6f 73 65 c3 a5 73 68 65 6c 66 c2 a5 62 6f 61 72 64 83 a4
            7a 6f 6f 6d cb 3f f0 00 00 00 00 00 00 a2 63 78 cb 00 00 00 00 00 00 00
            00 a2 63 79 cb c0 28 80 00 00 00 00 00 a8 62 6f 61 72 64 5f 69 64 a7 62
            6f 61 72 64 2d 31
            """
        )
    }

    func testRestore() {
        // Msg::Restore { docs: [], tiles: [], board: None, board_id: None, live_terms: [] }
        // — `tiles` has no skip, `live_terms` skips when empty.
        assertParity(
            .restore(docs: [], tiles: [], board: nil, boardID: nil, liveTerms: []),
            "83 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90"
        )
        // Msg::Restore { docs: [m0 entry "/a.md" via "cli", the full "/b.md" entry],
        //   tiles: [{kind:"term"}], board: {1.0, 0.0, 0.0}, board_id: "board-2",
        //   live_terms: ["t1", "t2"] }
        assertParity(
            .restore(
                docs: [
                    RestoreDoc(path: "/a.md", via: "cli"),
                    RestoreDoc(
                        path: "/b.md",
                        via: "user",
                        repo: "payments-api",
                        repoRoot: "/Users/x/payments-api",
                        repoColor: 3,
                        read: false,
                        lastChangedMs: 1_765_432_100_123,
                        lastOpenedMs: 1_765_432_100_456,
                        termID: "t1"
                    ),
                ],
                tiles: [LayoutTile(kind: "term")],
                board: BoardViewport(zoom: 1.0, cx: 0, cy: 0),
                boardID: "board-2",
                liveTerms: ["t1", "t2"]
            ),
            """
            86 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 92 88 a4 70 61 74 68 a5
            2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69 a4 72 65 70 6f c0 a9 72 65 70 6f
            5f 72 6f 6f 74 c0 aa 72 65 70 6f 5f 63 6f 6c 6f 72 c0 a4 72 65 61 64 c3
            af 6c 61 73 74 5f 63 68 61 6e 67 65 64 5f 6d 73 c0 ae 6c 61 73 74 5f 6f
            70 65 6e 65 64 5f 6d 73 c0 89 a4 70 61 74 68 a5 2f 62 2e 6d 64 a3 76 69
            61 a4 75 73 65 72 a4 72 65 70 6f ac 70 61 79 6d 65 6e 74 73 2d 61 70 69
            a9 72 65 70 6f 5f 72 6f 6f 74 b5 2f 55 73 65 72 73 2f 78 2f 70 61 79 6d
            65 6e 74 73 2d 61 70 69 aa 72 65 70 6f 5f 63 6f 6c 6f 72 03 a4 72 65 61
            64 c2 af 6c 61 73 74 5f 63 68 61 6e 67 65 64 5f 6d 73 cf 00 00 01 9b 0b
            f4 05 1b ae 6c 61 73 74 5f 6f 70 65 6e 65 64 5f 6d 73 cf 00 00 01 9b 0b
            f4 06 68 a7 74 65 72 6d 5f 69 64 a2 74 31 a5 74 69 6c 65 73 91 81 a4 6b
            69 6e 64 a4 74 65 72 6d a5 62 6f 61 72 64 83 a4 7a 6f 6f 6d cb 3f f0 00
            00 00 00 00 00 a2 63 78 cb 00 00 00 00 00 00 00 00 a2 63 79 cb 00 00 00
            00 00 00 00 00 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 32 aa 6c
            69 76 65 5f 74 65 72 6d 73 92 a2 74 31 a2 74 32
            """
        )
    }

    func testTerminalIO() {
        // Msg::SpawnTerm { term_id: "t2", cols: 80, rows: 24, cwd: None, cmd: None,
        //   board_id: None, inherit_cwd_from: None } — `cwd`/`cmd` have no skip.
        assertParity(
            .spawnTerm(termID: "t2", cols: 80, rows: 24, cwd: nil, cmd: nil),
            """
            86 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d a7 74 65 72 6d 5f 69 64 a2 74
            32 a4 63 6f 6c 73 50 a4 72 6f 77 73 18 a3 63 77 64 c0 a3 63 6d 64 c0
            """
        )
        // Msg::SpawnTerm { term_id: "t1", cols: 191, rows: 49, cwd: Some("/tmp"),
        //   cmd: Some(["/bin/echo", "hi"]), board_id: Some("board-1"),
        //   inherit_cwd_from: Some("t0") }
        assertParity(
            .spawnTerm(
                termID: "t1",
                cols: 191,
                rows: 49,
                cwd: "/tmp",
                cmd: ["/bin/echo", "hi"],
                boardID: "board-1",
                inheritCwdFrom: "t0"
            ),
            """
            88 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d a7 74 65 72 6d 5f 69 64 a2 74
            31 a4 63 6f 6c 73 cc bf a4 72 6f 77 73 31 a3 63 77 64 a4 2f 74 6d 70 a3
            63 6d 64 92 a9 2f 62 69 6e 2f 65 63 68 6f a2 68 69 a8 62 6f 61 72 64 5f
            69 64 a7 62 6f 61 72 64 2d 31 b0 69 6e 68 65 72 69 74 5f 63 77 64 5f 66
            72 6f 6d a2 74 30
            """
        )
        // Msg::SpawnTerm { term_id: "t3", cols: 80, rows: 24, cwd: None, cmd: None,
        //   board_id: None, inherit_cwd_from: Some("t1") }
        assertParity(
            .spawnTerm(termID: "t3", cols: 80, rows: 24, cwd: nil, cmd: nil, inheritCwdFrom: "t1"),
            """
            87 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d a7 74 65 72 6d 5f 69 64 a2 74
            33 a4 63 6f 6c 73 50 a4 72 6f 77 73 18 a3 63 77 64 c0 a3 63 6d 64 c0 b0
            69 6e 68 65 72 69 74 5f 63 77 64 5f 66 72 6f 6d a2 74 31
            """
        )
        // Msg::Input { term_id: "t1", bytes: b"ls\n" } — conformance vector 3.
        assertParity(
            .input(termID: "t1", bytes: Data("ls\n".utf8)),
            """
            83 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a5 62 79 74
            65 73 c4 03 6c 73 0a
            """
        )
        // Msg::Output { term_id: "t1", bytes: b"hello\r\n" }
        assertParity(
            .output(termID: "t1", bytes: Data("hello\r\n".utf8)),
            """
            83 a1 74 a6 6f 75 74 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a5 62 79
            74 65 73 c4 07 68 65 6c 6c 6f 0d 0a
            """
        )
        // Msg::Resize { term_id: "t1", cols: 120, rows: 40 } — conformance vector 4.
        assertParity(
            .resize(termID: "t1", cols: 120, rows: 40),
            """
            84 a1 74 a6 72 65 73 69 7a 65 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f
            6c 73 78 a4 72 6f 77 73 28
            """
        )
        // Msg::TermClose { term_id: "t1" } — conformance vector 9.
        assertParity(
            .termClose(termID: "t1"),
            "82 a1 74 aa 74 65 72 6d 5f 63 6c 6f 73 65 a7 74 65 72 6d 5f 69 64 a2 74 31"
        )
    }

    func testExit() {
        // Msg::Exit { term_id: "t1", code: Some(0) }
        assertParity(
            .exit(termID: "t1", code: 0),
            "83 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65 00"
        )
        // Msg::Exit { term_id: "t1", code: Some(-1) }
        assertParity(
            .exit(termID: "t1", code: -1),
            "83 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65 ff"
        )
        // Msg::Exit { term_id: "t1", code: None } — `code` has no skip.
        assertParity(
            .exit(termID: "t1", code: nil),
            "83 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65 c0"
        )
    }

    func testDocOpened() {
        // Msg::DocOpened(DocEntry { path: "/a.md", via: "cli", read: true, .. all None })
        assertParity(
            .docOpened(doc: RestoreDoc(path: "/a.md", via: "cli")),
            """
            89 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64 a4 70 61 74 68 a5 2f 61 2e 6d
            64 a3 76 69 61 a3 63 6c 69 a4 72 65 70 6f c0 a9 72 65 70 6f 5f 72 6f 6f
            74 c0 aa 72 65 70 6f 5f 63 6f 6c 6f 72 c0 a4 72 65 61 64 c3 af 6c 61 73
            74 5f 63 68 61 6e 67 65 64 5f 6d 73 c0 ae 6c 61 73 74 5f 6f 70 65 6e 65
            64 5f 6d 73 c0
            """
        )
        // Conformance vector 7's structure as Rust re-encodes it: the two keys the
        // vector omits (`repo_root`, `last_changed_ms`) come back as explicit nils.
        assertParity(
            .docOpened(
                doc: RestoreDoc(
                    path: "/a.md",
                    via: "cli",
                    repo: "api",
                    repoColor: 3,
                    read: false,
                    lastOpenedMs: 1_718_000_000_000
                )),
            """
            89 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64 a4 70 61 74 68 a5 2f 61 2e 6d
            64 a3 76 69 61 a3 63 6c 69 a4 72 65 70 6f a3 61 70 69 a9 72 65 70 6f 5f
            72 6f 6f 74 c0 aa 72 65 70 6f 5f 63 6f 6c 6f 72 03 a4 72 65 61 64 c2 af
            6c 61 73 74 5f 63 68 61 6e 67 65 64 5f 6d 73 c0 ae 6c 61 73 74 5f 6f 70
            65 6e 65 64 5f 6d 73 cf 00 00 01 90 00 c7 9c 00
            """
        )
        // Msg::DocOpened(DocEntry { path: "/a.md", via: "user", repo: "infra",
        //   repo_root: "/Users/x/infra", repo_color: 1, read: true,
        //   last_changed_ms: 1_765_432_100_000, last_opened_ms: 1_765_432_100_123,
        //   term_id: "term-42" })
        assertParity(
            .docOpened(
                doc: RestoreDoc(
                    path: "/a.md",
                    via: "user",
                    repo: "infra",
                    repoRoot: "/Users/x/infra",
                    repoColor: 1,
                    read: true,
                    lastChangedMs: 1_765_432_100_000,
                    lastOpenedMs: 1_765_432_100_123,
                    termID: "term-42"
                )),
            """
            8a a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64 a4 70 61 74 68 a5 2f 61 2e 6d
            64 a3 76 69 61 a4 75 73 65 72 a4 72 65 70 6f a5 69 6e 66 72 61 a9 72 65
            70 6f 5f 72 6f 6f 74 ae 2f 55 73 65 72 73 2f 78 2f 69 6e 66 72 61 aa 72
            65 70 6f 5f 63 6f 6c 6f 72 01 a4 72 65 61 64 c3 af 6c 61 73 74 5f 63 68
            61 6e 67 65 64 5f 6d 73 cf 00 00 01 9b 0b f4 04 a0 ae 6c 61 73 74 5f 6f
            70 65 6e 65 64 5f 6d 73 cf 00 00 01 9b 0b f4 05 1b a7 74 65 72 6d 5f 69
            64 a7 74 65 72 6d 2d 34 32
            """
        )
    }

    func testHonestSignals() {
        // Msg::FileEvent { path: "/a.md", mtime_ms: 1_765_432_100_123 }
        assertParity(
            .fileEvent(path: "/a.md", mtimeMs: 1_765_432_100_123),
            """
            83 a1 74 aa 66 69 6c 65 5f 65 76 65 6e 74 a4 70 61 74 68 a5 2f 61 2e 6d
            64 a8 6d 74 69 6d 65 5f 6d 73 cf 00 00 01 9b 0b f4 05 1b
            """
        )
        // Msg::TermProc { term_id: "t1", name: "zsh", pid: Some(4242) }
        assertParity(
            .termProc(termID: "t1", name: "zsh", pid: 4242),
            """
            84 a1 74 a9 74 65 72 6d 5f 70 72 6f 63 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6e 61 6d 65 a3 7a 73 68 a3 70 69 64 cd 10 92
            """
        )
        // Msg::TermProc { term_id: "t1", name: "vim", pid: None } — `pid` skips.
        assertParity(
            .termProc(termID: "t1", name: "vim", pid: nil),
            """
            83 a1 74 a9 74 65 72 6d 5f 70 72 6f 63 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6e 61 6d 65 a3 76 69 6d
            """
        )
        // Msg::Bell { term_id: "t1" }
        assertParity(.bell(termID: "t1"), "82 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31")
    }

    /// 2611.0024 "Swift encoder writes the bytes Rust writes".
    func testDocTileSidebarKeys() {
        // Msg::Layout { dock: [], tiles: [{doc, /a.md, sidebar_w: 300.5,
        //   sidebar_open: false}], board: None, board_id: None }
        assertParity(
            .layout(
                dock: [],
                tiles: [LayoutTile(kind: "doc", path: "/a.md", sidebarW: 300.5, sidebarOpen: false)],
                board: nil,
                boardID: nil
            ),
            """
            83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 90 a5 74 69 6c 65 73 91
            84 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            a9 73 69 64 65 62 61 72 5f 77 cb 40 72 c8 00 00 00 00 00
            ac 73 69 64 65 62 61 72 5f 6f 70 65 6e c2
            """
        )
        // Msg::Layout { dock: ["/c.md"], tiles: [{doc, /c.md, x 10, y 20, w 1280,
        //   h 600, z 1, loose: true, sidebar_open: true}], board: None, board_id: None }
        assertParity(
            .layout(
                dock: ["/c.md"],
                tiles: [
                    LayoutTile(
                        kind: "doc", path: "/c.md", x: 10, y: 20, w: 1280, h: 600, z: 1, loose: true, sidebarOpen: true
                    )
                ],
                board: nil,
                boardID: nil
            ),
            """
            83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 91 a5 2f 63 2e 6d 64 a5 74
            69 6c 65 73 91 89 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 63 2e
            6d 64 a1 78 cb 40 24 00 00 00 00 00 00 a1 79 cb 40 34 00 00 00 00 00 00
            a1 77 cb 40 94 00 00 00 00 00 00 a1 68 cb 40 82 c0 00 00 00 00 00 a1 7a
            01 a5 6c 6f 6f 73 65 c3 ac 73 69 64 65 62 61 72 5f 6f 70 65 6e c3
            """
        )
    }

    func test2611_0024ASidebarKeyFollowsTermID() {
        // Msg::Layout { dock: [], tiles: [{doc, /a.md, term_id: "t1",
        //   sidebar_w: 300.5}], board: None, board_id: None }
        assertParity(
            .layout(
                dock: [],
                tiles: [LayoutTile(kind: "doc", path: "/a.md", termID: "t1", sidebarW: 300.5)],
                board: nil,
                boardID: nil
            ),
            """
            83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 90 a5 74 69 6c 65 73 91
            84 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            a7 74 65 72 6d 5f 69 64 a2 74 31 a9 73 69 64 65 62 61 72 5f 77 cb 40 72 c8 00 00 00 00 00
            """
        )
    }

    func testBoards() {
        // Msg::BoardList { boards: [{board-0}, {board-1, name: "infra", running: 2},
        //   {board-2, running: 0}], active: "board-1" }
        assertParity(
            .boardList(
                boards: [
                    BoardMeta(boardID: "board-0"),
                    BoardMeta(boardID: "board-1", name: "infra", running: 2),
                    BoardMeta(boardID: "board-2", running: 0),
                ],
                active: "board-1"
            ),
            """
            83 a1 74 aa 62 6f 61 72 64 5f 6c 69 73 74 a6 62 6f 61 72 64 73 93 81 a8
            62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30 83 a8 62 6f 61 72 64 5f
            69 64 a7 62 6f 61 72 64 2d 31 a4 6e 61 6d 65 a5 69 6e 66 72 61 a7 72 75
            6e 6e 69 6e 67 02 82 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 32
            a7 72 75 6e 6e 69 6e 67 00 a6 61 63 74 69 76 65 a7 62 6f 61 72 64 2d 31
            """
        )
        // Msg::BoardSwitch { board_id: "board-1" }
        assertParity(
            .boardSwitch(boardID: "board-1"),
            """
            82 a1 74 ac 62 6f 61 72 64 5f 73 77 69 74 63 68 a8 62 6f 61 72 64 5f 69
            64 a7 62 6f 61 72 64 2d 31
            """
        )
        // Msg::BoardCreate
        assertParity(.boardCreate, "81 a1 74 ac 62 6f 61 72 64 5f 63 72 65 61 74 65")
        // Msg::BoardRename { board_id: "board-1", name: "infra" }
        assertParity(
            .boardRename(boardID: "board-1", name: "infra"),
            """
            83 a1 74 ac 62 6f 61 72 64 5f 72 65 6e 61 6d 65 a8 62 6f 61 72 64 5f 69
            64 a7 62 6f 61 72 64 2d 31 a4 6e 61 6d 65 a5 69 6e 66 72 61
            """
        )
        // Msg::BoardRename { board_id: "board-1", name: "" }
        assertParity(
            .boardRename(boardID: "board-1", name: ""),
            """
            83 a1 74 ac 62 6f 61 72 64 5f 72 65 6e 61 6d 65 a8 62 6f 61 72 64 5f 69
            64 a7 62 6f 61 72 64 2d 31 a4 6e 61 6d 65 a0
            """
        )
        // Msg::BoardDelete { board_id: "board-1" }
        assertParity(
            .boardDelete(boardID: "board-1"),
            """
            82 a1 74 ac 62 6f 61 72 64 5f 64 65 6c 65 74 65 a8 62 6f 61 72 64 5f 69
            64 a7 62 6f 61 72 64 2d 31
            """
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs". The spec's vectors 50 to 56: the Rust side's capture
    /// of them is `tarmac-protocol`'s own vector test.
    func testSecret() {
        // Msg::SecretGet { term_id: "t1", refs: ["op://v/i/f", "op://i2"] } — conformance vector 50.
        assertParity(
            .secretGet(termID: "t1", refs: ["op://v/i/f", "op://i2"]),
            """
            83 a1 74 aa 73 65 63 72 65 74 5f 67 65 74 a7 74 65 72 6d 5f 69 64 a2 74
            31 a4 72 65 66 73 92 aa 6f 70 3a 2f 2f 76 2f 69 2f 66 a7 6f 70 3a 2f 2f
            69 32
            """)
        // Msg::SecretList { term_id: "t1", ref: Some("op://v") } — conformance vector 51.
        assertParity(
            .secretList(termID: "t1", ref: "op://v"),
            """
            83 a1 74 ab 73 65 63 72 65 74 5f 6c 69 73 74 a7 74 65 72 6d 5f 69 64 a2
            74 31 a3 72 65 66 a6 6f 70 3a 2f 2f 76
            """)
        // Msg::SecretList { term_id: "t1", ref: None } — conformance vector 52.
        assertParity(
            .secretList(termID: "t1", ref: nil),
            """
            82 a1 74 ab 73 65 63 72 65 74 5f 6c 69 73 74 a7 74 65 72 6d 5f 69 64 a2
            74 31
            """)
        // Msg::SecretOk { values: [b"s1", b"s2\n"] } — conformance vector 53.
        assertParity(
            .secretOK(values: [Data("s1".utf8), Data("s2\n".utf8)]),
            """
            82 a1 74 a9 73 65 63 72 65 74 5f 6f 6b a6 76 61 6c 75 65 73 92 c4 02 73
            31 c4 03 73 32 0a
            """)
        // Msg::SecretListOk { rows: [["i1", "LOGIN", "a"], ["i2", "API_CREDENTIAL", "b"]] } — conformance vector 54.
        assertParity(
            .secretListOK(rows: [["i1", "LOGIN", "a"], ["i2", "API_CREDENTIAL", "b"]]),
            """
            82 a1 74 ae 73 65 63 72 65 74 5f 6c 69 73 74 5f 6f 6b a4 72 6f 77 73 92
            93 a2 69 31 a5 4c 4f 47 49 4e a1 61 93 a2 69 32 ae 41 50 49 5f 43 52 45
            44 45 4e 54 49 41 4c a1 62
            """)
        // Msg::TermSecret { term_id: "t1", waiting: Some("1Password") } — conformance vector 55.
        assertParity(
            .termSecret(termID: "t1", waiting: "1Password"),
            """
            83 a1 74 ab 74 65 72 6d 5f 73 65 63 72 65 74 a7 74 65 72 6d 5f 69 64 a2
            74 31 a7 77 61 69 74 69 6e 67 a9 31 50 61 73 73 77 6f 72 64
            """)
        // Msg::TermSecret { term_id: "t1", waiting: None } — conformance vector 56.
        assertParity(
            .termSecret(termID: "t1", waiting: nil),
            """
            82 a1 74 ab 74 65 72 6d 5f 73 65 63 72 65 74 a7 74 65 72 6d 5f 69 64 a2
            74 31
            """)
    }
}
