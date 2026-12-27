import TarmacKit
import XCTest

func hexData(_ hex: String) -> Data {
    let cleaned = hex.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined()
    precondition(cleaned.count % 2 == 0, "odd-length hex")
    var out = Data(capacity: cleaned.count / 2)
    var index = cleaned.startIndex
    while index < cleaned.endIndex {
        let next = cleaned.index(index, offsetBy: 2)
        out.append(UInt8(cleaned[index..<next], radix: 16)!)
        index = next
    }
    return out
}

/// The mandatory conformance vectors from docs/protocol.md.
final class ConformanceTests: XCTestCase {
    private func assertRoundTrips(_ value: MsgPackValue, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(try MsgPack.decode(MsgPack.encode(value)), value, file: file, line: line)
    }

    private func assertRoundTrips(_ message: Message, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(try Message.decode(payload: message.encodedPayload()), message, file: file, line: line)
    }

    func testVector1Ack() throws {
        let payload = hexData("81 a1 74 a3 61 63 6b")
        let expected = MsgPackValue.map(["t": .string("ack")])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .ack)
        assertRoundTrips(expected)
        assertRoundTrips(Message.ack)
        XCTAssertEqual(Message.ack.encodedPayload(), payload)
    }

    func testVector2Hello() throws {
        let payload = hexData("83 a1 74 a5 68 65 6c 6c 6f a4 72 6f 6c 65 a3 61 70 70 a1 76 01")
        let expected = MsgPackValue.map(["t": .string("hello"), "role": .string("app"), "v": .int(1)])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .hello(role: "app", v: 1))
        assertRoundTrips(expected)
        assertRoundTrips(Message.hello(role: "app", v: 1))
        // Rust pins this one byte-for-byte (`hello_app_version_additive`): a nil
        // `app_version` must leave the vector's bytes, map size included, untouched.
        XCTAssertEqual(Message.hello(role: "app", v: 1).encodedPayload(), payload)
    }

    func testVector3Input() throws {
        let payload = hexData(
            """
            83 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            a5 62 79 74 65 73 c4 03 6c 73 0a
            """)
        let bytes = Data([0x6c, 0x73, 0x0a])  // "ls\n"
        let expected = MsgPackValue.map([
            "t": .string("input"),
            "term_id": .string("t1"),
            "bytes": .binary(bytes),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .input(termID: "t1", bytes: bytes))
        assertRoundTrips(expected)
        assertRoundTrips(Message.input(termID: "t1", bytes: bytes))
        XCTAssertEqual(Message.input(termID: "t1", bytes: bytes).encodedPayload(), payload)
    }

    func testVector4Resize() throws {
        let payload = hexData(
            """
            84 a1 74 a6 72 65 73 69 7a 65 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 63 6f 6c 73 78 a4 72 6f 77 73 28
            """)
        let expected = MsgPackValue.map([
            "t": .string("resize"),
            "term_id": .string("t1"),
            "cols": .int(120),
            "rows": .int(40),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .resize(termID: "t1", cols: 120, rows: 40))
        assertRoundTrips(expected)
        assertRoundTrips(Message.resize(termID: "t1", cols: 120, rows: 40))
        XCTAssertEqual(Message.resize(termID: "t1", cols: 120, rows: 40).encodedPayload(), payload)
    }

    func testVector5DocRead() throws {
        let payload = hexData("82 a1 74 a8 64 6f 63 5f 72 65 61 64 a4 70 61 74 68 a5 2f 61 2e 6d 64")
        let expected = MsgPackValue.map(["t": .string("doc_read"), "path": .string("/a.md")])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .docRead(path: "/a.md"))
        assertRoundTrips(expected)
        assertRoundTrips(Message.docRead(path: "/a.md"))
        XCTAssertEqual(Message.docRead(path: "/a.md").encodedPayload(), payload)
    }

    func testVector6Layout() throws {
        let payload = hexData(
            """
            83 a1 74 a6 6c 61 79 6f 75 74
            a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64
            a5 74 69 6c 65 73 92
            81 a4 6b 69 6e 64 a4 74 65 72 6d
            82 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            """)
        let expected = MsgPackValue.map([
            "t": .string("layout"),
            "dock": .array([.string("/a.md")]),
            "tiles": .array([
                .map(["kind": .string("term")]),
                .map(["kind": .string("doc"), "path": .string("/a.md")]),
            ]),
        ])
        let message = Message.layout(
            dock: ["/a.md"],
            tiles: [LayoutTile(kind: "term"), LayoutTile(kind: "doc", path: "/a.md")],
            board: nil,
            boardID: nil
        )

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        // Rust pins this one byte-for-byte (`m3_keyless_layout_decodes_board_id_none`):
        // a single-board sender's wire is identical to the pre-M3 frame.
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    func testVector7DocOpenedExtended() throws {
        let payload = hexData(
            """
            87 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64
            a4 70 61 74 68 a5 2f 61 2e 6d 64
            a3 76 69 61 a3 63 6c 69
            a4 72 65 70 6f a3 61 70 69
            aa 72 65 70 6f 5f 63 6f 6c 6f 72 03
            a4 72 65 61 64 c2
            ae 6c 61 73 74 5f 6f 70 65 6e 65 64 5f 6d 73 cf 00 00 01 90 00 c7 9c 00
            """)
        let expected = MsgPackValue.map([
            "t": .string("doc_opened"),
            "path": .string("/a.md"),
            "via": .string("cli"),
            "repo": .string("api"),
            "repo_color": .int(3),
            "read": .bool(false),
            "last_opened_ms": .int(1_718_000_000_000),
        ])
        let message = Message.docOpened(
            doc: RestoreDoc(
                path: "/a.md",
                via: "cli",
                repo: "api",
                repoColor: 3,
                read: false,
                lastOpenedMs: 1_718_000_000_000
            ))

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        // The one vector that does not re-encode to its own bytes, on either side:
        // it omits `repo_root` and `last_changed_ms`, which Rust declares without a
        // skip and therefore writes back as explicit nils.
        var reencoded = try XCTUnwrap(expected.mapValue)
        reencoded["repo_root"] = .nil
        reencoded["last_changed_ms"] = .nil
        XCTAssertEqual(try MsgPack.decode(message.encodedPayload()), .map(reencoded))
    }

    /// Card geometry and viewport (docs/protocol.md "Card geometry and viewport"):
    /// a layout whose doc tile carries x,y,w,h,z and whose top level carries a
    /// board {zoom,cx,cy}. Generated by the Rust encoder (to_vec_named).
    func testVector8V4BoardKeys() throws {
        let payload = hexData(
            """
            84 a1 74 a6 6c 61 79 6f 75 74
            a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64
            a5 74 69 6c 65 73 91
            87 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            a1 78 cb 40 5e 00 00 00 00 00 00
            a1 79 cb 40 54 00 00 00 00 00 00
            a1 77 cb 40 7d 60 00 00 00 00 00
            a1 68 cb 40 74 a0 00 00 00 00 00
            a1 7a 02
            a5 62 6f 61 72 64 83
            a4 7a 6f 6f 6d cb 3f ea 3d 70 a3 d7 0a 3d
            a2 63 78 cb 40 84 00 00 00 00 00 00
            a2 63 79 cb 40 76 80 00 00 00 00 00
            """)
        let message = Message.layout(
            dock: ["/a.md"],
            tiles: [LayoutTile(kind: "doc", path: "/a.md", x: 120, y: 80, w: 470, h: 330, z: 2)],
            board: BoardViewport(zoom: 0.82, cx: 640, cy: 360),
            boardID: nil
        )

        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    /// issue #15 (additive app → daemon): the `term_close` wire vector (the same
    /// one the Rust conformance test pins — cross-language agreement); decodes by
    /// tag and round-trips through our codec.
    func testVector9TermClose() throws {
        let payload = hexData(
            """
            82 a1 74 aa 74 65 72 6d 5f 63 6c 6f 73 65
            a7 74 65 72 6d 5f 69 64 a2 74 31
            """)
        let expected = MsgPackValue.map(["t": .string("term_close"), "term_id": .string("t1")])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .termClose(termID: "t1"))
        assertRoundTrips(expected)
        assertRoundTrips(Message.termClose(termID: "t1"))
        XCTAssertEqual(Message.termClose(termID: "t1").encodedPayload(), payload)
    }

    /// issue #34 (additive app → daemon).
    func testVector10DocClose() throws {
        let payload = hexData(
            """
            82 a1 74 a9 64 6f 63 5f 63 6c 6f 73 65
            a4 70 61 74 68 a5 2f 61 2e 6d 64
            """)
        let expected = MsgPackValue.map(["t": .string("doc_close"), "path": .string("/a.md")])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .docClose(path: "/a.md"))
        assertRoundTrips(expected)
        assertRoundTrips(Message.docClose(path: "/a.md"))
        XCTAssertEqual(Message.docClose(path: "/a.md").encodedPayload(), payload)
    }

    /// issue #89 (additive app → daemon).
    func testVector11DocRefresh() throws {
        let payload = hexData(
            """
            82 a1 74 ab 64 6f 63 5f 72 65 66 72 65 73 68
            a4 70 61 74 68 a5 2f 61 2e 6d 64
            """)
        let expected = MsgPackValue.map(["t": .string("doc_refresh"), "path": .string("/a.md")])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .docRefresh(path: "/a.md"))
        assertRoundTrips(expected)
        assertRoundTrips(Message.docRefresh(path: "/a.md"))
        XCTAssertEqual(Message.docRefresh(path: "/a.md").encodedPayload(), payload)
    }

    /// issue #41 (additive app → daemon).
    func testVector12ScrollbackRequest() throws {
        let payload = hexData(
            """
            82 a1 74 b2 73 63 72 6f 6c 6c 62 61 63 6b 5f 72 65 71 75 65 73 74
            a7 74 65 72 6d 5f 69 64 a2 74 31
            """)
        let expected = MsgPackValue.map(["t": .string("scrollback_request"), "term_id": .string("t1")])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .scrollbackRequest(termID: "t1"))
        assertRoundTrips(expected)
        assertRoundTrips(Message.scrollbackRequest(termID: "t1"))
        XCTAssertEqual(Message.scrollbackRequest(termID: "t1").encodedPayload(), payload)
    }

    /// issue #41 (additive daemon → app): `bytes` rides the bin family, as in
    /// vector 3.
    func testVector13Scrollback() throws {
        let payload = hexData(
            """
            83 a1 74 aa 73 63 72 6f 6c 6c 62 61 63 6b
            a7 74 65 72 6d 5f 69 64 a2 74 31
            a5 62 79 74 65 73 c4 03 68 69 0a
            """)
        let bytes = Data([0x68, 0x69, 0x0a])  // "hi\n"
        let expected = MsgPackValue.map([
            "t": .string("scrollback"),
            "term_id": .string("t1"),
            "bytes": .binary(bytes),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), .scrollback(termID: "t1", bytes: bytes))
        assertRoundTrips(expected)
        assertRoundTrips(Message.scrollback(termID: "t1", bytes: bytes))
        XCTAssertEqual(Message.scrollback(termID: "t1", bytes: bytes).encodedPayload(), payload)
    }

    /// 2611.0002 "Doc data vectors survive both codecs" (issue #311, additive app → daemon): a doc names its data
    /// file.
    func testVector14DataFileNamesAFile() throws {
        let payload = hexData(
            """
            84 a1 74 a9 64 61 74 61 5f 66 69 6c 65 a8 62 6f 61 72 64 5f
            69 64 a7 62 6f 61 72 64 2d 30 a4 70 61 74 68 ac 2f 61 2f 64
            61 73 68 2e 68 74 6d 6c a4 66 69 6c 65 ad 2f 61 2f 73 74 61
            74 73 2e 6a 73 6f 6e
            """)
        let message = Message.dataFile(boardID: "board-0", path: "/a/dash.html", file: "/a/stats.json")
        let expected = MsgPackValue.map([
            "t": .string("data_file"),
            "board_id": .string("board-0"),
            "path": .string("/a/dash.html"),
            "file": .string("/a/stats.json"),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    /// 2611.0002 "Doc data vectors survive both codecs": with no `file` key the doc reads no file.
    func testVector15DataFileNamesNone() throws {
        let payload = hexData(
            """
            83 a1 74 a9 64 61 74 61 5f 66 69 6c 65 a8 62 6f 61 72 64 5f
            69 64 a7 62 6f 61 72 64 2d 30 a4 70 61 74 68 ac 2f 61 2f 64
            61 73 68 2e 68 74 6d 6c
            """)
        let message = Message.dataFile(boardID: "board-0", path: "/a/dash.html")
        let expected = MsgPackValue.map([
            "t": .string("data_file"),
            "board_id": .string("board-0"),
            "path": .string("/a/dash.html"),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    /// 2611.0003 "Push and doc event vectors survive Swift codec" (issue #326, additive cli → daemon): one value for the
    /// cards of a doc.
    func testVector16Push() throws {
        let payload = hexData(
            """
            83 a1 74 a4 70 75 73 68 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68 2e 68 74 6d 6c
            a5 76 61 6c 75 65 a7 7b 22 6e 22 3a 31 7d
            """)
        let message = Message.push(path: "/a/dash.html", value: #"{"n":1}"#)
        let expected = MsgPackValue.map([
            "t": .string("push"),
            "path": .string("/a/dash.html"),
            "value": .string(#"{"n":1}"#),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    /// 2611.0003 "Push and doc event vectors survive Swift codec" (daemon → app): the value, for the doc's cards.
    func testVector17DocEvent() throws {
        let payload = hexData(
            """
            83 a1 74 a9 64 6f 63 5f 65 76 65 6e 74 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68
            2e 68 74 6d 6c a5 76 61 6c 75 65 a7 7b 22 6e 22 3a 31 7d
            """)
        let message = Message.docEvent(path: "/a/dash.html", value: #"{"n":1}"#)
        let expected = MsgPackValue.map([
            "t": .string("doc_event"),
            "path": .string("/a/dash.html"),
            "value": .string(#"{"n":1}"#),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    /// 2611.0007 "Term records and succeeds survive both codecs" (daemon → app): a board's record of each terminal.
    func testVector18RestoreTermRecords() throws {
        let payload = hexData(
            """
            84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90
            ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 81 a2 74 31 81 a8 6c 61 73 74 5f
            63 77 64 a2 2f 77
            """)
        let message = Message.restore(
            docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [],
            termRecords: ["t1": TermRecord(lastCwd: "/w")]
        )
        let expected = MsgPackValue.map([
            "t": .string("restore"),
            "docs": .array([]),
            "tiles": .array([]),
            "term_records": .map(["t1": .map(["last_cwd": .string("/w")])]),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    /// 2611.0007 "Term records and succeeds survive both codecs" (app → daemon): the persisted id a cold spawn replaces.
    func testVector19SpawnTermSucceeds() throws {
        let payload = hexData(
            """
            87 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d a7 74 65 72 6d 5f 69 64 a2 74
            31 a4 63 6f 6c 73 50 a4 72 6f 77 73 18 a3 63 77 64 c0 a3 63 6d 64 c0 a8
            73 75 63 63 65 65 64 73 a2 74 30
            """)
        let message = Message.spawnTerm(termID: "t1", cols: 80, rows: 24, cwd: nil, cmd: nil, succeeds: "t0")
        let expected = MsgPackValue.map([
            "t": .string("spawn_term"),
            "term_id": .string("t1"),
            "cols": .int(80),
            "rows": .int(24),
            "cwd": .nil,
            "cmd": .nil,
            "succeeds": .string("t0"),
        ])

        XCTAssertEqual(try MsgPack.decode(payload), expected)
        XCTAssertEqual(try Message.decode(payload: payload), message)
        assertRoundTrips(expected)
        assertRoundTrips(message)
        XCTAssertEqual(message.encodedPayload(), payload)
    }

    private func assertVector(
        _ hex: String,
        _ expected: MsgPackValue,
        _ message: Message,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let payload = hexData(hex)
        XCTAssertEqual(try MsgPack.decode(payload), expected, file: file, line: line)
        XCTAssertEqual(try Message.decode(payload: payload), message, file: file, line: line)
        assertRoundTrips(expected, file: file, line: line)
        assertRoundTrips(message, file: file, line: line)
        XCTAssertEqual(message.encodedPayload(), payload, file: file, line: line)
    }

    /// 2611.0009 "Report wire frames match in both codecs" (cli → daemon): a report with a text.
    func testVector20Report() throws {
        try assertVector(
            """
            84 a1 74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6b 69 6e 64 a7 62 6c 6f 63 6b 65 64 a4 74 65 78 74 a3 6f 6b 3f
            """,
            .map(["t": .string("report"), "term_id": .string("t1"), "kind": .string("blocked"), "text": .string("ok?")]
            ),
            .report(termID: "t1", kind: "blocked", text: "ok?")
        )
    }

    /// 2611.0009 "Report wire frames match in both codecs": `clear` has no `text` key.
    func testVector21ReportClear() throws {
        try assertVector(
            """
            83 a1 74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6b 69 6e 64 a5 63 6c 65 61 72
            """,
            .map(["t": .string("report"), "term_id": .string("t1"), "kind": .string("clear")]),
            .report(termID: "t1", kind: "clear", text: nil)
        )
    }

    /// 2611.0009 "Report wire frames match in both codecs" (daemon → app): every key; `at_ms` is a uint64.
    func testVector22TermReport() throws {
        try assertVector(
            """
            87 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6b 69 6e 64 a4 64 6f 6e 65 a4 74 65 78 74 a2 6f 6b
            a5 61 74 5f 6d 73 cf 00 00 01 8b cf e5 68 00
            a4 70 72 6f 63 a6 63 6c 61 75 64 65 a4 72 65 61 64 c3
            """,
            .map([
                "t": .string("term_report"),
                "term_id": .string("t1"),
                "kind": .string("done"),
                "text": .string("ok"),
                "at_ms": .int(1_700_000_000_000),
                "proc": .string("claude"),
                "read": .bool(true),
            ]),
            .termReport(termID: "t1", kind: "done", text: "ok", atMs: 1_700_000_000_000, proc: "claude", read: true)
        )
    }

    /// 2611.0009 "Report wire frames match in both codecs": no report.
    func testVector23TermReportNone() throws {
        try assertVector(
            "82 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31",
            .map(["t": .string("term_report"), "term_id": .string("t1")]),
            .termReport(termID: "t1", kind: nil, text: nil, atMs: nil, proc: nil, read: false)
        )
    }

    /// 2611.0009 "Report wire frames match in both codecs" (app → daemon): the user's own input.
    func testVector24TypedInput() throws {
        try assertVector(
            """
            84 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            a5 62 79 74 65 73 c4 01 61 a5 74 79 70 65 64 c3
            """,
            .map([
                "t": .string("input"), "term_id": .string("t1"), "bytes": .binary(Data("a".utf8)), "typed": .bool(true),
            ]),
            .input(termID: "t1", bytes: Data("a".utf8), typed: true)
        )
    }

    /// 2611.0011 "Resume wire frames match in both codecs" (cli → daemon): set a resume command.
    func testVector25Resume() throws {
        try assertVector(
            """
            83 a1 74 a6 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31
            a3 63 6d 64 b5 63 6c 61 75 64 65 20 2d 2d 72 65 73 75 6d 65 20 61 62 2d 31 32
            """,
            .map(["t": .string("resume"), "term_id": .string("t1"), "cmd": .string("claude --resume ab-12")]),
            .resume(termID: "t1", cmd: "claude --resume ab-12")
        )
    }

    /// 2611.0011 "Resume wire frames match in both codecs": a clear has no `cmd` key.
    func testVector26ResumeClear() throws {
        try assertVector(
            "82 a1 74 a6 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31",
            .map(["t": .string("resume"), "term_id": .string("t1")]),
            .resume(termID: "t1", cmd: nil)
        )
    }

    /// 2611.0011 "Resume wire frames match in both codecs" (daemon → app): a record with a resume command.
    func testVector27RestoreResumeRecord() throws {
        try assertVector(
            """
            84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90
            ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 81 a2 74 31
            82 a8 6c 61 73 74 5f 63 77 64 a2 2f 77 a6 72 65 73 75 6d 65 81 a3 63 6d 64
            b5 63 6c 61 75 64 65 20 2d 2d 72 65 73 75 6d 65 20 61 62 2d 31 32
            """,
            .map([
                "t": .string("restore"),
                "docs": .array([]),
                "tiles": .array([]),
                "term_records": .map([
                    "t1": .map(["last_cwd": .string("/w"), "resume": .map(["cmd": .string("claude --resume ab-12")])])
                ]),
            ]),
            .restore(
                docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [],
                termRecords: ["t1": TermRecord(lastCwd: "/w", resume: ResumeRecord(cmd: "claude --resume ab-12"))]
            )
        )
    }

    /// 2611.0013 "Inbox wire frames match in both codecs" (daemon → app): a report with its place.
    func testVector28TermReportWithItsPlace() throws {
        try assertVector(
            """
            86 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6b 69 6e 64 a7 62 6c 6f 63 6b 65 64 a5 61 74 5f 6d 73 cf 00 00 01 8b cf e5 68 00
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 63 77 64 a2 2f 77
            """,
            .map([
                "t": .string("term_report"),
                "term_id": .string("t1"),
                "kind": .string("blocked"),
                "at_ms": .int(1_700_000_000_000),
                "board_id": .string("board-1"),
                "cwd": .string("/w"),
            ]),
            .termReport(
                termID: "t1", kind: "blocked", text: nil, atMs: 1_700_000_000_000, proc: nil, read: false,
                boardID: "board-1", cwd: "/w"
            )
        )
    }

    /// 2611.0013 "Inbox wire frames match in both codecs": a bell with its board.
    func testVector29BellWithItsBoard() throws {
        try assertVector(
            """
            83 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """,
            .map(["t": .string("bell"), "term_id": .string("t1"), "board_id": .string("board-1")]),
            .bell(termID: "t1", boardID: "board-1")
        )
    }

    /// 2611.0013 "Inbox wire frames match in both codecs": an exit with its board.
    func testVector30ExitWithItsBoard() throws {
        try assertVector(
            """
            84 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65 03
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """,
            .map(["t": .string("exit"), "term_id": .string("t1"), "code": .int(3), "board_id": .string("board-1")]),
            .exit(termID: "t1", code: 3, boardID: "board-1")
        )
    }

    /// 2611.0012 "Events wire frames match in both codecs" (cli → daemon): a subscribe with both keys.
    func testVector31Subscribe() throws {
        try assertVector(
            """
            83 a1 74 a9 73 75 62 73 63 72 69 62 65 a5 6b 69 6e 64 73 92 a4 65 78 69 74
            a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31
            """,
            .map([
                "t": .string("subscribe"),
                "kinds": .array([.string("exit"), .string("report")]),
                "term_id": .string("t1"),
            ]),
            .subscribe(kinds: ["exit", "report"], termID: "t1")
        )
    }

    /// 2611.0012 "Events wire frames match in both codecs": a subscribe with no keys.
    func testVector32SubscribeToEverything() throws {
        try assertVector(
            "81 a1 74 a9 73 75 62 73 63 72 69 62 65",
            .map(["t": .string("subscribe")]),
            .subscribe(kinds: nil, termID: nil)
        )
    }

    /// 2611.0012 "Events wire frames match in both codecs" (cli → daemon): the live terminals, asked.
    func testVector33TermsList() throws {
        try assertVector("81 a1 74 aa 74 65 72 6d 73 5f 6c 69 73 74", .map(["t": .string("terms_list")]), .termsList)
    }

    /// 2611.0012 "Events wire frames match in both codecs" (daemon → cli): a row with every key.
    func testVector34Terms() throws {
        try assertVector(
            """
            82 a1 74 a5 74 65 72 6d 73 a5 74 65 72 6d 73 91 84 a7 74 65 72 6d 5f 69 64 a2 74 31
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30 a3 63 77 64 a2 2f 77 a4 70 72 6f 63 a3 7a 73 68
            """,
            .map([
                "t": .string("terms"),
                "terms": .array([
                    .map([
                        "term_id": .string("t1"), "board_id": .string("board-0"), "cwd": .string("/w"),
                        "proc": .string("zsh"),
                    ])
                ]),
            ]),
            .terms([TermInfo(termID: "t1", boardID: "board-0", cwd: "/w", proc: "zsh")])
        )
    }

    /// 2611.0012 "Events wire frames match in both codecs": a row with no `cwd` and no `proc` has no key for them.
    func testVector35TermsWithNoCwdOrProc() throws {
        try assertVector(
            """
            82 a1 74 a5 74 65 72 6d 73 a5 74 65 72 6d 73 91 82 a7 74 65 72 6d 5f 69 64 a2 74 31
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30
            """,
            .map([
                "t": .string("terms"),
                "terms": .array([.map(["term_id": .string("t1"), "board_id": .string("board-0")])]),
            ]),
            .terms([TermInfo(termID: "t1", boardID: "board-0")])
        )
    }

    /// 2611.0015 "Resume push wire frames match in both codecs" (daemon → app): a terminal's recorded command changed.
    func testVector36TermResume() throws {
        try assertVector(
            """
            83 a1 74 ab 74 65 72 6d 5f 72 65 73 75 6d 65 a7 74 65 72 6d
            5f 69 64 a2 74 31 a3 63 6d 64 b5 63 6c 61 75 64 65 20 2d 2d
            72 65 73 75 6d 65 20 61 62 2d 31 32
            """,
            .map(["t": .string("term_resume"), "term_id": .string("t1"), "cmd": .string("claude --resume ab-12")]),
            .termResume(termID: "t1", cmd: "claude --resume ab-12")
        )
    }

    /// 2611.0015 "Resume push wire frames match in both codecs": no `cmd` is "no command".
    func testVector37TermResumeWithNoCmd() throws {
        try assertVector(
            """
            82 a1 74 ab 74 65 72 6d 5f 72 65 73 75 6d 65 a7 74 65 72 6d
            5f 69 64 a2 74 31
            """,
            .map(["t": .string("term_resume"), "term_id": .string("t1")]),
            .termResume(termID: "t1", cmd: nil)
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs" (cli → daemon): the cli leg carries no `req_id` and no `board_id`.
    func testVector38TermNewFromTheCLI() throws {
        try assertVector(
            """
            84 a1 74 a8 74 65 72 6d 5f 6e 65 77 a3 63 6d 64 a7 65 63 68 6f 20 68 69
            a3 63 77 64 a4 2f 74 6d 70 a7 74 65 72 6d 5f 69 64 a2 74 31
            """,
            .map([
                "t": .string("term_new"), "cmd": .string("echo hi"), "cwd": .string("/tmp"), "term_id": .string("t1"),
            ]),
            .termNew(reqID: nil, cmd: "echo hi", cwd: "/tmp", termID: "t1", boardID: nil)
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs" (daemon → app): numbered, with the board named.
    func testVector39TermNewToTheApp() throws {
        try assertVector(
            """
            86 a1 74 a8 74 65 72 6d 5f 6e 65 77 a6 72 65 71 5f 69 64 01
            a3 63 6d 64 a7 65 63 68 6f 20 68 69 a3 63 77 64 a4 2f 74 6d 70
            a7 74 65 72 6d 5f 69 64 a2 74 31 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30
            """,
            .map([
                "t": .string("term_new"), "req_id": .int(1), "cmd": .string("echo hi"), "cwd": .string("/tmp"),
                "term_id": .string("t1"), "board_id": .string("board-0"),
            ]),
            .termNew(reqID: 1, cmd: "echo hi", cwd: "/tmp", termID: "t1", boardID: "board-0")
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs" (app → daemon).
    func testVector40TermNewOKFromTheApp() throws {
        try assertVector(
            """
            83 a1 74 ab 74 65 72 6d 5f 6e 65 77 5f 6f 6b a6 72 65 71 5f 69 64 01
            a7 74 65 72 6d 5f 69 64 a2 74 39
            """,
            .map(["t": .string("term_new_ok"), "req_id": .int(1), "term_id": .string("t9")]),
            .termNewOK(reqID: 1, termID: "t9")
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs" (daemon → cli): no `req_id`.
    func testVector41TermNewOKToTheCLI() throws {
        try assertVector(
            "82 a1 74 ab 74 65 72 6d 5f 6e 65 77 5f 6f 6b a7 74 65 72 6d 5f 69 64 a2 74 39",
            .map(["t": .string("term_new_ok"), "term_id": .string("t9")]),
            .termNewOK(reqID: nil, termID: "t9")
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs" (app → daemon).
    func testVector42TermNewErr() throws {
        try assertVector(
            "83 a1 74 ac 74 65 72 6d 5f 6e 65 77 5f 65 72 72 a6 72 65 71 5f 69 64 01 a3 6d 73 67 a1 6d",
            .map(["t": .string("term_new_err"), "req_id": .int(1), "msg": .string("m")]),
            .termNewErr(reqID: 1, msg: "m")
        )
    }

    /// 2611.0016 "Conformance vectors match in both codecs", D11: the input the daemon holds until the shell takes keys.
    func testVector43HeldInput() throws {
        try assertVector(
            """
            84 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 39
            a5 62 79 74 65 73 c4 08 65 63 68 6f 20 68 69 0d a4 68 6f 6c 64 c3
            """,
            .map([
                "t": .string("input"), "term_id": .string("t9"), "bytes": .binary(Data("echo hi\r".utf8)),
                "hold": .bool(true),
            ]),
            .input(termID: "t9", bytes: Data("echo hi\r".utf8), hold: true)
        )
    }

    /// 2611.0024 "Swift decodes vector 44 with sidebar keys": a doc tile keeps its sidebar's width and open state.
    func testVector44DocTileSidebar() throws {
        try assertVector(
            """
            83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 90 a5 74 69 6c 65 73 91
            84 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            a9 73 69 64 65 62 61 72 5f 77 cb 40 72 c8 00 00 00 00 00
            ac 73 69 64 65 62 61 72 5f 6f 70 65 6e c2
            """,
            .map([
                "t": .string("layout"), "dock": .array([]),
                "tiles": .array([
                    .map([
                        "kind": .string("doc"), "path": .string("/a.md"),
                        "sidebar_w": .double(300.5), "sidebar_open": .bool(false),
                    ])
                ]),
            ]),
            .layout(
                dock: [],
                tiles: [LayoutTile(kind: "doc", path: "/a.md", sidebarW: 300.5, sidebarOpen: false)],
                board: nil,
                boardID: nil
            )
        )
    }

    private static let png = Data([0x89, 0x50, 0x4E, 0x47])

    private static func captureOKMap(reqID: Int64?, animating: Bool) -> MsgPackValue {
        var map: [String: MsgPackValue] = [
            "t": .string("capture_ok"), "board_id": .string("board-1"), "png": .binary(png),
            "width": .int(1196), "height": .int(736), "scale": .int(2), "animating": .bool(animating),
        ]
        map["req_id"] = reqID.map(MsgPackValue.int)
        return .map(map)
    }

    /// 2612.0002 "Capture frames round trip in both codecs" (cli → daemon): V45, the path only.
    func testVector45CaptureFromTheCLI() throws {
        try assertVector(
            "82 a1 74 a7 63 61 70 74 75 72 65 a4 70 61 74 68 a9 2f 77 2f 61 2e 68 74 6d 6c",
            .map(["t": .string("capture"), "path": .string("/w/a.html")]),
            .capture(reqID: nil, boardIDs: nil, path: "/w/a.html", budgetMs: nil)
        )
    }

    /// 2612.0002 "Capture frames round trip in both codecs" (daemon → app): V46, numbered, two boards and the budget.
    func testVector46CaptureToTheAppWithTwoBoards() throws {
        try assertVector(
            """
            85 a1 74 a7 63 61 70 74 75 72 65 a6 72 65 71 5f 69 64 01
            a9 62 6f 61 72 64 5f 69 64 73 92 a7 62 6f 61 72 64 2d 30 a7 62 6f 61 72 64 2d 31
            a4 70 61 74 68 a9 2f 77 2f 61 2e 68 74 6d 6c a9 62 75 64 67 65 74 5f 6d 73 cd 1f 40
            """,
            .map([
                "t": .string("capture"), "req_id": .int(1),
                "board_ids": .array([.string("board-0"), .string("board-1")]), "path": .string("/w/a.html"),
                "budget_ms": .int(8000),
            ]),
            .capture(reqID: 1, boardIDs: ["board-0", "board-1"], path: "/w/a.html", budgetMs: 8000)
        )
    }

    /// 2612.0002 "Capture frames round trip in both codecs" (app → daemon): V47, with `animating: false` on the wire.
    func testVector47CaptureOKFromTheApp() throws {
        try assertVector(
            """
            88 a1 74 aa 63 61 70 74 75 72 65 5f 6f 6b a6 72 65 71 5f 69 64 01
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 70 6e 67 c4 04 89 50 4e 47
            a5 77 69 64 74 68 cd 04 ac a6 68 65 69 67 68 74 cd 02 e0 a5 73 63 61 6c 65 02
            a9 61 6e 69 6d 61 74 69 6e 67 c2
            """,
            Self.captureOKMap(reqID: 1, animating: false),
            .captureOK(
                reqID: 1, boardID: "board-1", png: Self.png, width: 1196, height: 736, scale: 2, animating: false)
        )
    }

    /// 2612.0002 "Capture frames round trip in both codecs" (daemon → cli): V48, no `req_id`, `animating: true`.
    func testVector48CaptureOKToTheCLI() throws {
        try assertVector(
            """
            87 a1 74 aa 63 61 70 74 75 72 65 5f 6f 6b
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 70 6e 67 c4 04 89 50 4e 47
            a5 77 69 64 74 68 cd 04 ac a6 68 65 69 67 68 74 cd 02 e0 a5 73 63 61 6c 65 02
            a9 61 6e 69 6d 61 74 69 6e 67 c3
            """,
            Self.captureOKMap(reqID: nil, animating: true),
            .captureOK(
                reqID: nil, boardID: "board-1", png: Self.png, width: 1196, height: 736, scale: 2, animating: true)
        )
    }

    /// 2612.0002 "Capture frames round trip in both codecs" (app → daemon): V49.
    func testVector49CaptureErr() throws {
        try assertVector(
            "83 a1 74 ab 63 61 70 74 75 72 65 5f 65 72 72 a6 72 65 71 5f 69 64 01 a3 6d 73 67 a1 6d",
            .map(["t": .string("capture_err"), "req_id": .int(1), "msg": .string("m")]),
            .captureErr(reqID: 1, msg: "m")
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (cli → daemon): V50, two references.
    func testVector50SecretGet() throws {
        try assertVector(
            """
            83 a1 74 aa 73 65 63 72 65 74 5f 67 65 74 a7 74 65 72 6d 5f 69 64 a2 74
            31 a4 72 65 66 73 92 aa 6f 70 3a 2f 2f 76 2f 69 2f 66 a7 6f 70 3a 2f 2f
            69 32
            """,
            .map([
                "t": .string("secret_get"), "term_id": .string("t1"),
                "refs": .array([.string("op://v/i/f"), .string("op://i2")]),
            ]),
            .secretGet(termID: "t1", refs: ["op://v/i/f", "op://i2"])
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (cli → daemon): V51, with a reference.
    func testVector51SecretListWithARef() throws {
        try assertVector(
            """
            83 a1 74 ab 73 65 63 72 65 74 5f 6c 69 73 74 a7 74 65 72 6d 5f 69 64 a2
            74 31 a3 72 65 66 a6 6f 70 3a 2f 2f 76
            """,
            .map(["t": .string("secret_list"), "term_id": .string("t1"), "ref": .string("op://v")]),
            .secretList(termID: "t1", ref: "op://v")
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (cli → daemon): V52, no reference and no `ref` key.
    func testVector52SecretListWithNoRef() throws {
        try assertVector(
            """
            82 a1 74 ab 73 65 63 72 65 74 5f 6c 69 73 74 a7 74 65 72 6d 5f 69 64 a2
            74 31
            """,
            .map(["t": .string("secret_list"), "term_id": .string("t1")]),
            .secretList(termID: "t1", ref: nil)
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (daemon → cli): V53, two values as `bin`.
    func testVector53SecretOKWithTwoValues() throws {
        try assertVector(
            """
            82 a1 74 a9 73 65 63 72 65 74 5f 6f 6b a6 76 61 6c 75 65 73 92 c4 02 73
            31 c4 03 73 32 0a
            """,
            .map(["t": .string("secret_ok"), "values": .array([.binary(Data("s1".utf8)), .binary(Data("s2\n".utf8))])]),
            .secretOK(values: [Data("s1".utf8), Data("s2\n".utf8)])
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (daemon → cli): V54, two rows.
    func testVector54SecretListOKWithTwoRows() throws {
        try assertVector(
            """
            82 a1 74 ae 73 65 63 72 65 74 5f 6c 69 73 74 5f 6f 6b a4 72 6f 77 73 92
            93 a2 69 31 a5 4c 4f 47 49 4e a1 61 93 a2 69 32 ae 41 50 49 5f 43 52 45
            44 45 4e 54 49 41 4c a1 62
            """,
            .map([
                "t": .string("secret_list_ok"),
                "rows": .array([
                    .array([.string("i1"), .string("LOGIN"), .string("a")]),
                    .array([.string("i2"), .string("API_CREDENTIAL"), .string("b")]),
                ]),
            ]),
            .secretListOK(rows: [["i1", "LOGIN", "a"], ["i2", "API_CREDENTIAL", "b"]])
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (daemon → app): V55, a terminal waits for 1Password.
    func testVector55TermSecretWaiting() throws {
        try assertVector(
            """
            83 a1 74 ab 74 65 72 6d 5f 73 65 63 72 65 74 a7 74 65 72 6d 5f 69 64 a2
            74 31 a7 77 61 69 74 69 6e 67 a9 31 50 61 73 73 77 6f 72 64
            """,
            .map(["t": .string("term_secret"), "term_id": .string("t1"), "waiting": .string("1Password")]),
            .termSecret(termID: "t1", waiting: "1Password")
        )
    }

    /// 2612.0004 "Secret frames round trip in both codecs" (daemon → app): V56, no `waiting` key.
    func testVector56TermSecretNoLongerWaiting() throws {
        try assertVector(
            """
            82 a1 74 ab 74 65 72 6d 5f 73 65 63 72 65 74 a7 74 65 72 6d 5f 69 64 a2
            74 31
            """,
            .map(["t": .string("term_secret"), "term_id": .string("t1")]),
            .termSecret(termID: "t1", waiting: nil)
        )
    }

    /// 2611.0015 "Resume push wire frames match in both codecs".
    func testATermResumeWithANilCmdHasNoCmdKey() throws {
        let fields = try MsgPack.decode(Message.termResume(termID: "t1", cmd: nil).encodedPayload()).mapValue
        XCTAssertEqual(fields?.keys.sorted(), ["t", "term_id"])
    }

    /// 2611.0011 "Resume wire frames match in both codecs": a nil `resume` and a nil `cmd` put no key on the wire.
    func testANilResumeAndANilCmdHaveNoKey() throws {
        let restore = Message.restore(
            docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [], termRecords: ["t1": TermRecord(lastCwd: "/w")]
        )
        let record = try MsgPack.decode(restore.encodedPayload()).mapValue?["term_records"]?.mapValue?["t1"]?.mapValue
        XCTAssertEqual(record?.keys.sorted(), ["last_cwd"])
        XCTAssertNil(try MsgPack.decode(Message.resume(termID: "t1", cmd: nil).encodedPayload()).mapValue?["cmd"])
    }

    /// 2611.0009 "Report wire frames match in both codecs": an untyped input, an unread report and a report with no
    /// text put no key for it on the wire; a missing `read` is unread.
    func testAnUntypedInputAnUnreadReportAndATextlessReportHaveNoKeyForIt() throws {
        let input = Message.input(termID: "t1", bytes: Data("a".utf8), typed: false)
        XCTAssertNil(try MsgPack.decode(input.encodedPayload()).mapValue?["typed"])
        let unread = Message.termReport(termID: "t1", kind: "done", text: nil, atMs: 1, proc: nil, read: false)
        XCTAssertNil(try MsgPack.decode(unread.encodedPayload()).mapValue?["read"])
        let textless = Message.report(termID: "t1", kind: "done", text: nil)
        XCTAssertNil(try MsgPack.decode(textless.encodedPayload()).mapValue?["text"])
        let noRead = MsgPack.encode(
            .map([
                "t": .string("term_report"), "term_id": .string("t1"), "kind": .string("done"), "at_ms": .int(1),
            ]))
        XCTAssertEqual(
            try Message.decode(payload: noRead),
            .termReport(termID: "t1", kind: "done", text: nil, atMs: 1, proc: nil, read: false)
        )
    }

    /// 2611.0007 "Term records and succeeds survive both codecs": an empty table, a nil `succeeds` and a nil `last_cwd`
    /// put no key on the wire.
    func testAnEmptyRecordTableANilSucceedsAndANilLastCwdHaveNoKey() throws {
        let empty = Message.restore(docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [])
        XCTAssertNil(try MsgPack.decode(empty.encodedPayload()).mapValue?["term_records"])
        let spawn = Message.spawnTerm(termID: "t1", cols: 80, rows: 24, cwd: nil, cmd: nil)
        XCTAssertNil(try MsgPack.decode(spawn.encodedPayload()).mapValue?["succeeds"])
        let noCwd = Message.restore(
            docs: [], tiles: [], board: nil, boardID: nil, liveTerms: [], termRecords: ["t1": TermRecord(lastCwd: nil)]
        )
        let records = try MsgPack.decode(noCwd.encodedPayload()).mapValue?["term_records"]
        XCTAssertEqual(records, .map(["t1": .map([:])]))
    }

    /// The daemon answers every `scrollback_request`, even with an empty ring;
    /// the empty reply must survive the codec so the app can stop waiting.
    func testScrollbackReplyRoundTripsEmptyBytes() {
        assertRoundTrips(Message.scrollback(termID: "t1", bytes: Data()))
    }

    /// An M1 layout (geometry-less tiles, no `board` key) must still decode
    /// under v4 with all-nil tile geometry and a nil board (additive guarantee).
    func testM1LayoutDecodesWithNilBoardAndGeometry() throws {
        // Conformance vector 6 verbatim.
        let payload = hexData(
            """
            83 a1 74 a6 6c 61 79 6f 75 74
            a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64
            a5 74 69 6c 65 73 92
            81 a4 6b 69 6e 64 a4 74 65 72 6d
            82 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64
            """)
        let decoded = try Message.decode(payload: payload)
        XCTAssertEqual(
            decoded,
            .layout(
                dock: ["/a.md"],
                tiles: [LayoutTile(kind: "term"), LayoutTile(kind: "doc", path: "/a.md")],
                board: nil,
                boardID: nil
            )
        )
        // The decoded tiles must report nil geometry.
        guard case .layout(_, let tiles, let board, _) = decoded else { return XCTFail("not a layout") }
        XCTAssertNil(board)
        XCTAssertNil(tiles[0].x)
        XCTAssertNil(tiles[1].z)
        // Phase 3 fields default to nil on an M1 tile (additive guarantee).
        XCTAssertNil(tiles[0].loose)
        XCTAssertNil(tiles[1].shelf)
    }

    /// v4 Phase 3 (additive): a Tile with loose+shelf, a DocEntry with term_id,
    /// and an Open with term_id each survive an encode→decode round-trip; and
    /// the key-less M1 shapes still decode to nil.
    func testPhase3LooseShelfAndTermIDRoundTrip() throws {
        // A shelf-parked, gravity-detached doc tile (no geometry).
        let shelfLayout = Message.layout(
            dock: ["/a.md"],
            tiles: [LayoutTile(kind: "doc", path: "/a.md", loose: true, shelf: true)],
            board: nil,
            boardID: nil
        )
        XCTAssertEqual(try Message.decode(payload: shelfLayout.encodedPayload()), shelfLayout)

        // A doc entry carrying its opener term_id.
        let opened = Message.docOpened(
            doc: RestoreDoc(
                path: "/a.md",
                via: "cli",
                read: false,
                lastOpenedMs: 1,
                termID: "term-42"
            ))
        XCTAssertEqual(try Message.decode(payload: opened.encodedPayload()), opened)

        // An open carrying the calling term_id.
        let open = Message.open(path: "/a.md", termID: "term-42")
        XCTAssertEqual(try Message.decode(payload: open.encodedPayload()), open)

        // Encoders must emit the keys with the documented wire names.
        let tileMap = try MsgPack.decode(shelfLayout.encodedPayload())
        guard case .array(let tiles)? = tileMap["tiles"], case .map(let t0)? = tiles.first else {
            return XCTFail("layout tiles did not encode as an array of maps")
        }
        XCTAssertEqual(t0["loose"], .bool(true))
        XCTAssertEqual(t0["shelf"], .bool(true))
        let entryMap = try MsgPack.decode(opened.encodedPayload())
        XCTAssertEqual(entryMap["term_id"], .string("term-42"))
        let openMap = try MsgPack.decode(open.encodedPayload())
        XCTAssertEqual(openMap["term_id"], .string("term-42"))
    }

    /// Key-less M1/M0 shapes decode to nil for the Phase 3 fields.
    func testPhase3KeylessShapesDecodeToNil() throws {
        // {t:"open", path:"/a.md"} — an M0/M1 open with no term_id key.
        let openBytes = hexData("82 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64")
        XCTAssertEqual(try Message.decode(payload: openBytes), .open(path: "/a.md", termID: nil))

        // {t:"doc_opened", path:"/a.md", via:"cli"} — no term_id key.
        let openedBytes = hexData(
            """
            83 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64
            a4 70 61 74 68 a5 2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69
            """)
        guard case .docOpened(let doc) = try Message.decode(payload: openedBytes) else {
            return XCTFail("not doc_opened")
        }
        XCTAssertNil(doc.termID)
    }

    /// Terminal signals (docs/protocol.md "Terminal signals", daemon → app types): term_proc (with/without
    /// pid) and bell decode from the wire and survive an encode→decode trip.
    func testM2TermProcAndBell() throws {
        // {t:"term_proc", term_id:"t1", name:"vim"} — a pid-less wire shape.
        let procBytes = hexData(
            """
            83 a1 74 a9 74 65 72 6d 5f 70 72 6f 63
            a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 6e 61 6d 65 a3 76 69 6d
            """)
        XCTAssertEqual(
            try Message.decode(payload: procBytes),
            .termProc(termID: "t1", name: "vim", pid: nil)
        )

        let withPid = Message.termProc(termID: "t1", name: "claude", pid: 99)
        XCTAssertEqual(try Message.decode(payload: withPid.encodedPayload()), withPid)
        let noPid = Message.termProc(termID: "t1", name: "claude", pid: nil)
        XCTAssertEqual(try Message.decode(payload: noPid.encodedPayload()), noPid)
        // The pid key is emitted only when present (missing ⇒ nil).
        let noPidMap = try MsgPack.decode(noPid.encodedPayload())
        XCTAssertNil(noPidMap["pid"])
        let withPidMap = try MsgPack.decode(withPid.encodedPayload())
        XCTAssertEqual(withPidMap["pid"], .int(99))

        // {t:"bell", term_id:"t1"} from the wire.
        let bellBytes = hexData("82 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31")
        XCTAssertEqual(try Message.decode(payload: bellBytes), .bell(termID: "t1"))
        let bell = Message.bell(termID: "t1")
        XCTAssertEqual(try Message.decode(payload: bell.encodedPayload()), bell)
    }

    // Boards (docs/protocol.md "Boards"): the same board_list wire vector the Rust
    // conformance test pins (cross-language agreement); a name-less board omits
    // the key and decodes nil; board_switch / board_create round-trip.
    func testM3BoardMessages() throws {
        let listBytes = hexData(
            """
            83 a1 74 aa 62 6f 61 72 64 5f 6c 69 73 74
            a6 62 6f 61 72 64 73 92
            81 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30
            82 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            a4 6e 61 6d 65 a5 69 6e 66 72 61
            a6 61 63 74 69 76 65 a7 62 6f 61 72 64 2d 31
            """)
        XCTAssertEqual(
            try Message.decode(payload: listBytes),
            .boardList(
                boards: [
                    BoardMeta(boardID: "board-0", name: nil),
                    BoardMeta(boardID: "board-1", name: "infra"),
                ],
                active: "board-1"
            )
        )

        let sw = Message.boardSwitch(boardID: "board-2")
        XCTAssertEqual(try Message.decode(payload: sw.encodedPayload()), sw)
        XCTAssertEqual(try Message.decode(payload: Message.boardCreate.encodedPayload()), .boardCreate)
        // A name-less board emits no `name` key.
        let listOut = try MsgPack.decode(
            Message.boardList(boards: [BoardMeta(boardID: "board-0")], active: "board-0").encodedPayload()
        )
        if case .array(let arr)? = listOut["boards"], case .map(let m0)? = arr.first {
            XCTAssertNil(m0["name"], "a name-less board omits the name key")
            XCTAssertNil(m0["running"], "a running-less board omits the running key")
        } else {
            XCTFail("board_list did not encode a boards array")
        }
    }

    // P5 (additive): BoardMeta.running round-trips through the Swift codec, and a
    // running-less meta (the pinned M3 vector above) decodes nil.
    func testP5BoardMetaRunning() throws {
        let list = Message.boardList(
            boards: [
                BoardMeta(boardID: "board-0", name: nil, running: 2),
                BoardMeta(boardID: "board-1", name: "infra", running: 0),
            ],
            active: "board-0"
        )
        XCTAssertEqual(try Message.decode(payload: list.encodedPayload()), list)

        // running:nil omits the key (byte-shape unchanged from pre-P5).
        let listOut = try MsgPack.decode(
            Message.boardList(boards: [BoardMeta(boardID: "board-0")], active: "board-0").encodedPayload()
        )
        if case .array(let arr)? = listOut["boards"], case .map(let m0)? = arr.first {
            XCTAssertNil(m0["running"], "running:nil omits the key")
        } else {
            XCTFail("board_list did not encode a boards array")
        }
    }

    // P5.4 (additive app → daemon types): board_rename (named + cleared) /
    // board_delete round-trip through the Swift codec, and a hand-built wire frame
    // decodes by tag.
    func testP5BoardRenameAndDelete() throws {
        let rename = Message.boardRename(boardID: "board-1", name: "infra")
        XCTAssertEqual(try Message.decode(payload: rename.encodedPayload()), rename)
        let clear = Message.boardRename(boardID: "board-1", name: "")
        XCTAssertEqual(try Message.decode(payload: clear.encodedPayload()), clear)
        let delete = Message.boardDelete(boardID: "board-1")
        XCTAssertEqual(try Message.decode(payload: delete.encodedPayload()), delete)

        // {t:"board_rename", board_id:"board-1", name:"infra"} from the wire.
        let renameBytes = hexData(
            """
            83 a1 74 ac 62 6f 61 72 64 5f 72 65 6e 61 6d 65
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            a4 6e 61 6d 65 a5 69 6e 66 72 61
            """)
        XCTAssertEqual(try Message.decode(payload: renameBytes), rename)
        // {t:"board_delete", board_id:"board-1"} from the wire.
        let deleteBytes = hexData(
            """
            82 a1 74 ac 62 6f 61 72 64 5f 64 65 6c 65 74 65
            a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31
            """)
        XCTAssertEqual(try Message.decode(payload: deleteBytes), delete)
    }
}

final class MessageDecodingRulesTests: XCTestCase {
    func testKeyOrderDoesNotMatter() throws {
        // {v:1, role:"app", t:"hello"} — same fields, reversed order.
        let payload = hexData("83 a1 76 01 a4 72 6f 6c 65 a3 61 70 70 a1 74 a5 68 65 6c 6c 6f")
        XCTAssertEqual(try Message.decode(payload: payload), .hello(role: "app", v: 1))
    }

    func testUnknownKeysAreIgnored() throws {
        // {t:"ack", x:99}
        let payload = hexData("82 a1 74 a3 61 63 6b a1 78 63")
        XCTAssertEqual(try Message.decode(payload: payload), .ack)
    }

    func testUnknownMessageTypeDecodesAsUnknown() throws {
        // {t:"frobnicate"}
        let value = MsgPackValue.map(["t": .string("frobnicate")])
        XCTAssertEqual(try Message.decode(value), .unknown(type: "frobnicate"))
    }

    func testAnyCorrectIntegerWidthIsAccepted() throws {
        // resize with cols as uint16 (0xcd 0078) and rows as uint8 (0xcc 28).
        let payload = hexData(
            """
            84 a1 74 a6 72 65 73 69 7a 65 a7 74 65 72 6d 5f 69 64 a2 74 31
            a4 63 6f 6c 73 cd 00 78 a4 72 6f 77 73 cc 28
            """)
        XCTAssertEqual(try Message.decode(payload: payload), .resize(termID: "t1", cols: 120, rows: 40))
    }

    /// serde's `f64` visitor takes an integer, so the daemon decodes `x:1` as
    /// `1.0`; rejecting it here would drop a frame the other side accepts.
    func testIntegerIsAcceptedWhereAFloatIsExpected() throws {
        // {t:"layout", dock:[], tiles:[{kind:"doc", x:1}]}
        let payload = hexData(
            """
            83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 90
            a5 74 69 6c 65 73 91 82 a4 6b 69 6e 64 a3 64 6f 63 a1 78 01
            """)
        XCTAssertEqual(
            try Message.decode(payload: payload),
            .layout(dock: [], tiles: [LayoutTile(kind: "doc", x: 1.0)], board: nil, boardID: nil)
        )
    }

    func testMissingOptionalFieldsDecodeAsNil() throws {
        XCTAssertEqual(
            try Message.decode(.map(["t": .string("exit"), "term_id": .string("t1")])),
            .exit(termID: "t1", code: nil)
        )
        XCTAssertEqual(
            try Message.decode(
                .map([
                    "t": .string("spawn_term"),
                    "term_id": .string("t1"),
                    "cols": .int(80),
                    "rows": .int(24),
                ])),
            .spawnTerm(termID: "t1", cols: 80, rows: 24, cwd: nil, cmd: nil)
        )
    }

    /// 2609.0012: `hello.app_version` is additive — vector 2 decodes it nil, and
    /// a value survives the trip.
    func testHelloAppVersionIsAdditive() throws {
        let vector2 = hexData("83 a1 74 a5 68 65 6c 6c 6f a4 72 6f 6c 65 a3 61 70 70 a1 76 01")
        guard case .hello(_, _, let appVersion) = try Message.decode(payload: vector2) else {
            return XCTFail("not hello")
        }
        XCTAssertNil(appVersion)

        let named = Message.hello(role: "app", v: 1, appVersion: "9.9.9")
        XCTAssertEqual(try MsgPack.decode(named.encodedPayload())["app_version"], .string("9.9.9"))
        XCTAssertEqual(try Message.decode(payload: named.encodedPayload()), named)
    }

    /// `hello_ok`'s four optional keys are additive: a key-less frame decodes
    /// them all nil, nil omits each key, and `app_connected: false` stays
    /// distinct from an absent key (an older daemon, NOT "no app").
    func testHelloOKKeysAreAdditive() throws {
        // {t:"hello_ok", v:1}
        let keyless = hexData("82 a1 74 a8 68 65 6c 6c 6f 5f 6f 6b a1 76 01")
        XCTAssertEqual(
            try Message.decode(payload: keyless),
            .helloOK(v: 1, daemonVersion: nil, daemonPid: nil, appVersion: nil, appConnected: nil)
        )
        XCTAssertEqual(Message.helloOK(v: 1).encodedPayload(), keyless)

        let noApp = Message.helloOK(v: 1, daemonVersion: "0.1.0", daemonPid: 4242, appConnected: false)
        let wire = try MsgPack.decode(noApp.encodedPayload())
        XCTAssertEqual(wire["daemon_version"], .string("0.1.0"))
        XCTAssertEqual(wire["daemon_pid"], .int(4242))
        XCTAssertEqual(wire["app_connected"], .bool(false))
        XCTAssertNil(wire["app_version"])
        XCTAssertEqual(try Message.decode(payload: noApp.encodedPayload()), noApp)
        XCTAssertNotEqual(noApp, .helloOK(v: 1, daemonVersion: "0.1.0", daemonPid: 4242))
    }

    /// M3 / issue #77: a pre-M3 `spawn_term` and `open` decode the newer keys nil.
    func testKeylessSpawnAndOpenDecodeNewerKeysAsNil() throws {
        // {t:"spawn_term", term_id:"t1", cols:80, rows:24}
        let spawn = hexData(
            """
            84 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d
            a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 6c 73 50 a4 72 6f 77 73 18
            """)
        XCTAssertEqual(
            try Message.decode(payload: spawn),
            .spawnTerm(termID: "t1", cols: 80, rows: 24, cwd: nil, cmd: nil, boardID: nil, inheritCwdFrom: nil)
        )
        // {t:"open", path:"/a.md"}
        let open = hexData("82 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64")
        XCTAssertEqual(try Message.decode(payload: open), .open(path: "/a.md", termID: nil, boardID: nil))
    }

    func testNewerSpawnAndOpenKeysSurviveTheTrip() throws {
        let spawn = Message.spawnTerm(
            termID: "t9", cols: 80, rows: 24, cwd: nil, cmd: nil, boardID: "board-1", inheritCwdFrom: "prime"
        )
        XCTAssertEqual(try Message.decode(payload: spawn.encodedPayload()), spawn)
        let open = Message.open(path: "/a.md", termID: "t9", boardID: "board-1")
        XCTAssertEqual(try Message.decode(payload: open.encodedPayload()), open)
    }

    func testExplicitNilOptionalFieldsDecodeAsNil() throws {
        XCTAssertEqual(
            try Message.decode(.map(["t": .string("exit"), "term_id": .string("t1"), "code": .nil])),
            .exit(termID: "t1", code: nil)
        )
    }

    func testMissingRequiredFieldThrows() {
        XCTAssertThrowsError(try Message.decode(.map(["t": .string("input"), "term_id": .string("t1")])))
        XCTAssertThrowsError(try Message.decode(.map(["role": .string("app")])))
    }

    func testBytesEncodeAsBinFamily() throws {
        let payload = Message.input(termID: "t1", bytes: Data("ls\n".utf8)).encodedPayload()
        guard case .binary(let data)? = try MsgPack.decode(payload)["bytes"] else {
            return XCTFail("bytes did not decode as msgpack bin family")
        }
        XCTAssertEqual(data, Data("ls\n".utf8))
    }

    func testRestoreRoundTrip() throws {
        let message = Message.restore(
            docs: [
                RestoreDoc(path: "/tmp/a.md", via: "cli", lastChangedMs: 1_765_432_100_123),
                RestoreDoc(
                    path: "/tmp/b.md",
                    via: "user",
                    repo: "payments-api",
                    repoRoot: "/Users/x/payments-api",
                    repoColor: 3,
                    read: false,
                    lastChangedMs: nil,
                    lastOpenedMs: 1_765_432_100_456
                ),
            ],
            tiles: [LayoutTile(kind: "term"), LayoutTile(kind: "doc", path: "/tmp/b.md")],
            board: nil,
            boardID: nil,
            liveTerms: []
        )
        XCTAssertEqual(try Message.decode(payload: message.encodedPayload()), message)
    }

    func testM0ShapedDocEntryDecodesWithDefaults() throws {
        // {t:"doc_opened", path:"/a.md", via:"cli"} — exactly what an M0 daemon sends.
        let docOpened = hexData(
            """
            83 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64
            a4 70 61 74 68 a5 2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69
            """)
        XCTAssertEqual(
            try Message.decode(payload: docOpened),
            .docOpened(doc: RestoreDoc(path: "/a.md", via: "cli"))
        )

        // {t:"restore", docs:[{path:"/a.md", via:"cli", last_changed_ms:nil}]} — no tiles key.
        let restore = hexData(
            """
            82 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 91
            83 a4 70 61 74 68 a5 2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69
            af 6c 61 73 74 5f 63 68 61 6e 67 65 64 5f 6d 73 c0
            """)
        XCTAssertEqual(
            try Message.decode(payload: restore),
            .restore(docs: [RestoreDoc(path: "/a.md", via: "cli")], tiles: [], board: nil, boardID: nil, liveTerms: [])
        )
    }

    func testAllMessagesRoundTrip() throws {
        let messages: [Message] = [
            .hello(role: "cli", v: 1),
            .helloOK(v: 1),
            .ack,
            .err(msg: "nope"),
            .open(path: "/abs/x.md", termID: nil),
            .open(path: "/abs/x.md", termID: "t1"),
            .docRead(path: "/abs/x.md"),
            .layout(dock: [], tiles: [], board: nil, boardID: nil),
            .layout(
                dock: ["/abs/x.md", "/abs/y.md"],
                tiles: [LayoutTile(kind: "term"), LayoutTile(kind: "doc", path: "/abs/y.md")],
                board: nil,
                boardID: nil
            ),
            // v4 layout carrying world-frame tiles + a board viewport.
            .layout(
                dock: ["/abs/y.md"],
                tiles: [
                    LayoutTile(kind: "term", x: 92, y: 108, w: 470, h: 330, z: 0),
                    LayoutTile(kind: "doc", path: "/abs/y.md", x: 648, y: 140, w: 392, h: 310, z: 1),
                ],
                board: BoardViewport(zoom: 0.82, cx: 640, cy: 360),
                boardID: nil
            ),
            // M3 additive: a layout/restore stamped with a board_id round-trips.
            .layout(
                dock: ["/abs/y.md"],
                tiles: [LayoutTile(kind: "term", x: 1, y: 2, w: 3, h: 4, z: 0, termID: "t1")],
                board: BoardViewport(zoom: 1.0, cx: 0, cy: 0),
                boardID: "board-1"
            ),
            .restore(docs: [], tiles: [], board: nil, boardID: nil, liveTerms: []),
            .restore(
                docs: [RestoreDoc(path: "/abs/y.md", via: "user")],
                tiles: [LayoutTile(kind: "doc", path: "/abs/y.md", x: 12.5, y: 24, w: 300, h: 200, z: 2)],
                board: BoardViewport(zoom: 1.0, cx: 0, cy: 0),
                boardID: nil,
                liveTerms: []
            ),
            .restore(
                docs: [RestoreDoc(path: "/abs/y.md", via: "user", termID: "t1")],
                tiles: [LayoutTile(kind: "term", x: 0, y: 0, w: 1, h: 1, z: 0, termID: "t1")],
                board: BoardViewport(zoom: 1.0, cx: 0, cy: 0),
                boardID: "board-2",
                liveTerms: ["t1"]
            ),
            .spawnTerm(termID: "u-1", cols: 191, rows: 49, cwd: "/Users/x", cmd: ["/bin/echo", "hi"]),
            .input(termID: "u-1", bytes: Data([0x03])),
            .resize(termID: "u-1", cols: 80, rows: 24),
            .output(termID: "u-1", bytes: Data(repeating: 0xab, count: 70_000)),
            .exit(termID: "u-1", code: -1),
            .exit(termID: "u-1", code: nil),
            .docOpened(
                doc: RestoreDoc(
                    path: "/abs/x.md",
                    via: "user",
                    repo: "infra",
                    repoRoot: "/Users/x/infra",
                    repoColor: 1,
                    read: true,
                    lastOpenedMs: 1_765_432_100_123
                )),
            .fileEvent(path: "/abs/x.md", mtimeMs: 1_765_432_100_123),
            .termProc(termID: "u-1", name: "zsh", pid: 4242),
            .termProc(termID: "u-1", name: "vim", pid: nil),
            .bell(termID: "u-1"),
            .termClose(termID: "u-1"),
            .hello(role: "app", v: 1, appVersion: "9.9.9"),
            .helloOK(v: 1, daemonVersion: "0.1.0", daemonPid: 4242, appVersion: "8.8.8", appConnected: true),
            .open(path: "/abs/x.md", termID: "t9", boardID: "board-1"),
            .spawnTerm(termID: "u-2", cols: 80, rows: 24, cwd: nil, cmd: nil, boardID: "board-1"),
            .spawnTerm(termID: "u-3", cols: 80, rows: 24, cwd: nil, cmd: nil, inheritCwdFrom: "u-1"),
            .docClose(path: "/abs/x.md"),
            .docRefresh(path: "/abs/x.md"),
            .scrollbackRequest(termID: "u-1"),
            .scrollback(termID: "u-1", bytes: Data(repeating: 0xab, count: 70_000)),
            .termNew(reqID: UInt64.max, cmd: "claude", cwd: "/w", termID: nil, boardID: "board-1"),
            .termNewOK(reqID: 7, termID: "t9"),
            .termNewErr(reqID: 7, msg: "board board-1 is not ready in the app; show it, then retry"),
        ]
        for message in messages {
            XCTAssertEqual(try Message.decode(payload: message.encodedPayload()), message)
        }
    }
}
