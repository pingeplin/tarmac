use super::*;
use std::collections::BTreeMap;

fn unhex(s: &str) -> Vec<u8> {
    #[expect(clippy::cast_possible_truncation, reason = "to_digit(16) is below 16")]
    let digits: Vec<u8> = s.chars().filter(char::is_ascii_hexdigit).map(|c| c.to_digit(16).unwrap() as u8).collect();
    assert!(digits.len().is_multiple_of(2));
    digits.chunks(2).map(|p| (p[0] << 4) | p[1]).collect()
}

fn m0_entry(path: &str, via: &str, last_changed_ms: Option<u64>) -> DocEntry {
    DocEntry {
        path: path.into(),
        via: via.into(),
        repo: None,
        repo_root: None,
        repo_color: None,
        read: true,
        last_changed_ms,
        last_opened_ms: None,
        term_id: None,
    }
}

fn term_tile() -> Tile {
    Tile { kind: "term".into(), ..Default::default() }
}

fn doc_tile(path: &str) -> Tile {
    Tile { kind: "doc".into(), path: Some(path.into()), ..term_tile() }
}

fn layout(dock: &[&str], tiles: Vec<Tile>) -> Msg {
    Msg::Layout { dock: dock.iter().map(ToString::to_string).collect(), tiles, board: None, board_id: None }
}

/// An 80x24 spawn with no cwd and no cmd.
fn spawn_term(term_id: &str, board_id: Option<&str>, inherit_cwd_from: Option<&str>) -> Msg {
    Msg::SpawnTerm {
        term_id: term_id.into(),
        cols: 80,
        rows: 24,
        cwd: None,
        cmd: None,
        board_id: board_id.map(str::to_string),
        inherit_cwd_from: inherit_cwd_from.map(str::to_string),
        succeeds: None,
    }
}

fn hello_ok(
    daemon_version: Option<&str>,
    daemon_pid: Option<u32>,
    app_version: Option<&str>,
    app_connected: Option<bool>,
) -> Msg {
    Msg::HelloOk {
        v: 1,
        daemon_version: daemon_version.map(str::to_string),
        daemon_pid,
        app_version: app_version.map(str::to_string),
        app_connected,
    }
}

fn has(bytes: &[u8], needle: &[u8]) -> bool {
    bytes.windows(needle.len()).any(|w| w == needle)
}

fn roundtrip(m: &Msg) -> Msg {
    decode(&encode(m).unwrap()).unwrap()
}

/// Conformance vector 6: a layout with no `board`, no `board_id`, and two tiles
/// that carry no geometry.
const VECTOR_6: &str = "83 a1 74 a6 6c 61 79 6f 75 74 \
     a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64 \
     a5 74 69 6c 65 73 92 \
     81 a4 6b 69 6e 64 a4 74 65 72 6d \
     82 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64";

fn assert_vector(hex: &str, expected: &Msg) {
    let decoded = decode(&unhex(hex)).unwrap();
    assert_eq!(decoded, *expected);
    assert_eq!(roundtrip(expected), *expected);
}

#[test]
fn conformance_vector_1_ack() {
    assert_vector("81 a1 74 a3 61 63 6b", &Msg::Ack);
}

#[test]
fn conformance_vector_2_hello() {
    assert_vector(
        "83 a1 74 a5 68 65 6c 6c 6f a4 72 6f 6c 65 a3 61 70 70 a1 76 01",
        &Msg::Hello { role: "app".into(), v: 1, app_version: None },
    );
}

#[test]
fn conformance_vector_3_input() {
    assert_vector(
        "83 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a5 62 79 74 65 73 c4 03 6c 73 0a",
        &Msg::Input { term_id: "t1".into(), bytes: b"ls\n".to_vec(), typed: false, hold: false },
    );
}

#[test]
fn conformance_vector_4_resize() {
    assert_vector(
        "84 a1 74 a6 72 65 73 69 7a 65 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 63 6f 6c 73 78 a4 72 6f 77 73 28",
        &Msg::Resize { term_id: "t1".into(), cols: 120, rows: 40 },
    );
}

#[test]
fn conformance_vector_5_doc_read() {
    assert_vector(
        "82 a1 74 a8 64 6f 63 5f 72 65 61 64 a4 70 61 74 68 a5 2f 61 2e 6d 64",
        &Msg::DocRead { path: "/a.md".into() },
    );
}

#[test]
fn conformance_vector_6_layout() {
    assert_vector(
        "83 a1 74 a6 6c 61 79 6f 75 74 \
         a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64 \
         a5 74 69 6c 65 73 92 \
         81 a4 6b 69 6e 64 a4 74 65 72 6d \
         82 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64",
        &Msg::Layout {
            dock: vec!["/a.md".into()],
            tiles: vec![term_tile(), doc_tile("/a.md")],
            board: None,
            board_id: None,
        },
    );
}

#[test]
fn conformance_vector_7_doc_opened_extended() {
    assert_vector(
        "87 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64 \
         a4 70 61 74 68 a5 2f 61 2e 6d 64 \
         a3 76 69 61 a3 63 6c 69 \
         a4 72 65 70 6f a3 61 70 69 \
         aa 72 65 70 6f 5f 63 6f 6c 6f 72 03 \
         a4 72 65 61 64 c2 \
         ae 6c 61 73 74 5f 6f 70 65 6e 65 64 5f 6d 73 cf 00 00 01 90 00 c7 9c 00",
        &Msg::DocOpened(DocEntry {
            path: "/a.md".into(),
            via: "cli".into(),
            repo: Some("api".into()),
            repo_root: None,
            repo_color: Some(3),
            read: false,
            last_changed_ms: None,
            last_opened_ms: Some(1_718_000_000_000),
            term_id: None,
        }),
    );
}

#[test]
fn conformance_vector_8_v4_board_keys() {
    // docs/protocol.md vector 8: a layout whose doc tile carries x,y,w,h,z
    // and whose top level carries a board {zoom,cx,cy}. float64 (cb) values.
    assert_vector(
        "84 a1 74 a6 6c 61 79 6f 75 74 \
         a4 64 6f 63 6b 91 a5 2f 61 2e 6d 64 \
         a5 74 69 6c 65 73 91 \
         87 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64 \
         a1 78 cb 40 5e 00 00 00 00 00 00 \
         a1 79 cb 40 54 00 00 00 00 00 00 \
         a1 77 cb 40 7d 60 00 00 00 00 00 \
         a1 68 cb 40 74 a0 00 00 00 00 00 \
         a1 7a 02 \
         a5 62 6f 61 72 64 83 \
         a4 7a 6f 6f 6d cb 3f ea 3d 70 a3 d7 0a 3d \
         a2 63 78 cb 40 84 00 00 00 00 00 00 \
         a2 63 79 cb 40 76 80 00 00 00 00 00",
        &Msg::Layout {
            dock: vec!["/a.md".into()],
            tiles: vec![Tile {
                kind: "doc".into(),
                path: Some("/a.md".into()),
                x: Some(120.0),
                y: Some(80.0),
                w: Some(470.0),
                h: Some(330.0),
                z: Some(2),
                loose: None,
                shelf: None,
                term_id: None,
                sidebar_w: None,
                sidebar_open: None,
            }],
            board: Some(BoardViewport { zoom: 0.82, cx: 640.0, cy: 360.0 }),
            board_id: None,
        },
    );
}

#[test]
fn conformance_vector_9_term_close() {
    assert_vector(
        "82 a1 74 aa 74 65 72 6d 5f 63 6c 6f 73 65 \
         a7 74 65 72 6d 5f 69 64 a2 74 31",
        &Msg::TermClose { term_id: "t1".into() },
    );
}

#[test]
fn conformance_vector_10_doc_close() {
    assert_vector(
        "82 a1 74 a9 64 6f 63 5f 63 6c 6f 73 65 \
         a4 70 61 74 68 a5 2f 61 2e 6d 64",
        &Msg::DocClose { path: "/a.md".into() },
    );
}

#[test]
fn conformance_vector_11_doc_refresh() {
    assert_vector(
        "82 a1 74 ab 64 6f 63 5f 72 65 66 72 65 73 68 \
         a4 70 61 74 68 a5 2f 61 2e 6d 64",
        &Msg::DocRefresh { path: "/a.md".into() },
    );
}

#[test]
fn conformance_vector_12_scrollback_request() {
    assert_vector(
        "82 a1 74 b2 73 63 72 6f 6c 6c 62 61 63 6b 5f 72 65 71 75 65 73 74 \
         a7 74 65 72 6d 5f 69 64 a2 74 31",
        &Msg::ScrollbackRequest { term_id: "t1".into() },
    );
}

#[test]
fn conformance_vector_13_scrollback() {
    // `bytes` rides the msgpack bin family (c4), like input/output.
    assert_vector(
        "83 a1 74 aa 73 63 72 6f 6c 6c 62 61 63 6b \
         a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a5 62 79 74 65 73 c4 03 68 69 0a",
        &Msg::Scrollback { term_id: "t1".into(), bytes: b"hi\n".to_vec() },
    );
}

// `assert_vector` decodes only. Vector 15 is the form with no `file`, so the
// encoder's bytes are pinned too: a `file: nil` key would decode the same.
#[test]
fn conformance_vector_14_data_file() {
    let hex = "84 a1 74 a9 64 61 74 61 5f 66 69 6c 65 a8 62 6f 61 72 64 5f \
               69 64 a7 62 6f 61 72 64 2d 30 a4 70 61 74 68 ac 2f 61 2f 64 \
               61 73 68 2e 68 74 6d 6c a4 66 69 6c 65 ad 2f 61 2f 73 74 61 \
               74 73 2e 6a 73 6f 6e";
    let msg =
        Msg::DataFile { board_id: "board-0".into(), path: "/a/dash.html".into(), file: Some("/a/stats.json".into()) };
    assert_vector(hex, &msg);
    assert_eq!(encode(&msg).unwrap(), unhex(hex));
}

#[test]
fn conformance_vector_15_data_file_with_no_file() {
    let hex = "83 a1 74 a9 64 61 74 61 5f 66 69 6c 65 a8 62 6f 61 72 64 5f \
               69 64 a7 62 6f 61 72 64 2d 30 a4 70 61 74 68 ac 2f 61 2f 64 \
               61 73 68 2e 68 74 6d 6c";
    let msg = Msg::DataFile { board_id: "board-0".into(), path: "/a/dash.html".into(), file: None };
    assert_vector(hex, &msg);
    assert_eq!(encode(&msg).unwrap(), unhex(hex));
}

// `assert_vector` decodes only, and key order is what the Swift parity test
// pins, so the encoder's bytes are pinned too.
#[test]
fn conformance_vector_16_push() {
    let hex = "83 a1 74 a4 70 75 73 68 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68 2e 68 74 6d 6c \
               a5 76 61 6c 75 65 a7 7b 22 6e 22 3a 31 7d";
    let msg = Msg::Push { path: "/a/dash.html".into(), value: r#"{"n":1}"#.into() };
    assert_vector(hex, &msg);
    assert_eq!(encode(&msg).unwrap(), unhex(hex));
}

#[test]
fn conformance_vector_17_doc_event() {
    let hex = "83 a1 74 a9 64 6f 63 5f 65 76 65 6e 74 a4 70 61 74 68 ac 2f 61 2f 64 61 73 68 \
               2e 68 74 6d 6c a5 76 61 6c 75 65 a7 7b 22 6e 22 3a 31 7d";
    let msg = Msg::DocEvent { path: "/a/dash.html".into(), value: r#"{"n":1}"#.into() };
    assert_vector(hex, &msg);
    assert_eq!(encode(&msg).unwrap(), unhex(hex));
}

/// V18's and V19's whole frames.
fn restore_with_records(term_records: BTreeMap<String, TermRecord>) -> Msg {
    Msg::Restore { docs: vec![], tiles: vec![], board: None, board_id: None, live_terms: vec![], term_records }
}

fn spawn_succeeding(succeeds: Option<&str>) -> Msg {
    let mut msg = spawn_term("t1", None, None);
    if let Msg::SpawnTerm { succeeds: s, .. } = &mut msg {
        *s = succeeds.map(str::to_string);
    }
    msg
}

#[test]
fn conformance_vector_18_restore_term_records() {
    let hex = "84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90 \
               ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 81 a2 74 31 \
               81 a8 6c 61 73 74 5f 63 77 64 a2 2f 77";
    let msg =
        restore_with_records(BTreeMap::from([("t1".into(), TermRecord { last_cwd: Some("/w".into()), resume: None })]));
    assert_vector(hex, &msg);
    assert_eq!(encode(&msg).unwrap(), unhex(hex));
}

#[test]
fn conformance_vector_19_spawn_term_succeeds() {
    let hex = "87 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d a7 74 65 72 6d 5f 69 64 a2 74 31 \
               a4 63 6f 6c 73 50 a4 72 6f 77 73 18 a3 63 77 64 c0 a3 63 6d 64 c0 \
               a8 73 75 63 63 65 65 64 73 a2 74 30";
    let msg = spawn_succeeding(Some("t0"));
    assert_vector(hex, &msg);
    assert_eq!(encode(&msg).unwrap(), unhex(hex));
}

// Spec 2611.0009: a terminal's report. Each vector pins the encoder's bytes
// too: a `None` key or a `false` flag would decode the same.
fn assert_frame(hex: &str, msg: &Msg) {
    assert_vector(hex, msg);
    assert_eq!(encode(msg).unwrap(), unhex(hex));
}

fn report(kind: &str, text: Option<&str>) -> Msg {
    Msg::Report { term_id: "t1".into(), kind: kind.into(), text: text.map(str::to_string) }
}

fn term_report_none() -> Msg {
    Msg::TermReport {
        term_id: "t1".into(),
        kind: None,
        text: None,
        at_ms: None,
        proc: None,
        read: false,
        board_id: None,
        cwd: None,
    }
}

#[test]
fn conformance_vector_20_report() {
    assert_frame(
        "84 a1 74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 6b 69 6e 64 a7 62 6c 6f 63 6b 65 64 a4 74 65 78 74 a3 6f 6b 3f",
        &report("blocked", Some("ok?")),
    );
}

#[test]
fn conformance_vector_21_report_clear() {
    assert_frame(
        "83 a1 74 a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 6b 69 6e 64 a5 63 6c 65 61 72",
        &report("clear", None),
    );
}

#[test]
fn conformance_vector_22_term_report() {
    assert_frame(
        "87 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 6b 69 6e 64 a4 64 6f 6e 65 a4 74 65 78 74 a2 6f 6b \
         a5 61 74 5f 6d 73 cf 00 00 01 8b cf e5 68 00 \
         a4 70 72 6f 63 a6 63 6c 61 75 64 65 a4 72 65 61 64 c3",
        &Msg::TermReport {
            term_id: "t1".into(),
            kind: Some("done".into()),
            text: Some("ok".into()),
            at_ms: Some(1_700_000_000_000),
            proc: Some("claude".into()),
            read: true,
            board_id: None,
            cwd: None,
        },
    );
}

#[test]
fn conformance_vector_23_term_report_none() {
    assert_frame("82 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31", &term_report_none());
}

#[test]
fn conformance_vector_24_typed_input() {
    assert_frame(
        "84 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a5 62 79 74 65 73 c4 01 61 a5 74 79 70 65 64 c3",
        &Msg::Input { term_id: "t1".into(), bytes: b"a".to_vec(), typed: true, hold: false },
    );
}

// Spec 2611.0013: the place of a report, and the board of a bell and an exit.
#[test]
fn conformance_vector_28_term_report_with_its_place() {
    assert_frame(
        "86 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 6b 69 6e 64 a7 62 6c 6f 63 6b 65 64 a5 61 74 5f 6d 73 cf 00 00 01 8b cf e5 68 00 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 63 77 64 a2 2f 77",
        &Msg::TermReport {
            term_id: "t1".into(),
            kind: Some("blocked".into()),
            text: None,
            at_ms: Some(1_700_000_000_000),
            proc: None,
            read: false,
            board_id: Some("board-1".into()),
            cwd: Some("/w".into()),
        },
    );
}

#[test]
fn conformance_vector_29_bell_with_its_board() {
    assert_frame(
        "83 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31",
        &Msg::Bell { term_id: "t1".into(), board_id: Some("board-1".into()) },
    );
}

#[test]
fn conformance_vector_30_exit_with_its_board() {
    assert_frame(
        "84 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65 03 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31",
        &Msg::Exit { term_id: "t1".into(), code: Some(3), board_id: Some("board-1".into()) },
    );
}

#[test]
fn a_bell_and_an_exit_with_no_board_encode_as_before() {
    assert_frame(
        "82 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31",
        &Msg::Bell { term_id: "t1".into(), board_id: None },
    );
    assert_frame(
        "83 a1 74 a4 65 78 69 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 64 65 c0",
        &Msg::Exit { term_id: "t1".into(), code: None, board_id: None },
    );
}

// Spec 2611.0012: the facts for scripts.
fn subscribe(kinds: Option<&[&str]>, term_id: Option<&str>) -> Msg {
    Msg::Subscribe {
        kinds: kinds.map(|k| k.iter().map(ToString::to_string).collect()),
        term_id: term_id.map(str::to_string),
    }
}

fn term_info(cwd: Option<&str>, proc: Option<&str>) -> TermInfo {
    TermInfo {
        term_id: "t1".into(),
        board_id: "board-0".into(),
        cwd: cwd.map(str::to_string),
        proc: proc.map(str::to_string),
    }
}

#[test]
fn conformance_vector_31_subscribe() {
    assert_frame(
        "83 a1 74 a9 73 75 62 73 63 72 69 62 65 a5 6b 69 6e 64 73 92 a4 65 78 69 74 \
         a6 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31",
        &subscribe(Some(&["exit", "report"]), Some("t1")),
    );
}

#[test]
fn conformance_vector_32_subscribe_to_everything() {
    assert_frame("81 a1 74 a9 73 75 62 73 63 72 69 62 65", &subscribe(None, None));
}

#[test]
fn conformance_vector_33_terms_list() {
    assert_frame("81 a1 74 aa 74 65 72 6d 73 5f 6c 69 73 74", &Msg::TermsList);
}

#[test]
fn conformance_vector_34_terms() {
    assert_frame(
        "82 a1 74 a5 74 65 72 6d 73 a5 74 65 72 6d 73 91 84 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30 a3 63 77 64 a2 2f 77 a4 70 72 6f 63 a3 7a 73 68",
        &Msg::Terms { terms: vec![term_info(Some("/w"), Some("zsh"))] },
    );
}

#[test]
fn conformance_vector_35_terms_with_no_cwd_or_proc() {
    assert_frame(
        "82 a1 74 a5 74 65 72 6d 73 a5 74 65 72 6d 73 91 82 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30",
        &Msg::Terms { terms: vec![term_info(None, None)] },
    );
}

// Spec 2611.0011: the resume record and its frame.
fn resume(cmd: Option<&str>) -> Msg {
    Msg::Resume { term_id: "t1".into(), cmd: cmd.map(str::to_string) }
}

fn record(last_cwd: Option<&str>, cmd: Option<&str>) -> TermRecord {
    TermRecord { last_cwd: last_cwd.map(str::to_string), resume: cmd.map(|c| ResumeRecord { cmd: c.into() }) }
}

#[test]
fn conformance_vector_25_resume() {
    assert_frame(
        "83 a1 74 a6 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a3 63 6d 64 b5 63 6c 61 75 64 65 20 2d 2d 72 65 73 75 6d 65 20 61 62 2d 31 32",
        &resume(Some("claude --resume ab-12")),
    );
}

#[test]
fn conformance_vector_26_resume_clear() {
    assert_frame("82 a1 74 a6 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31", &resume(None));
}

#[test]
fn conformance_vector_27_restore_resume_record() {
    assert_frame(
        "84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90 \
         ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 81 a2 74 31 \
         82 a8 6c 61 73 74 5f 63 77 64 a2 2f 77 a6 72 65 73 75 6d 65 81 a3 63 6d 64 \
         b5 63 6c 61 75 64 65 20 2d 2d 72 65 73 75 6d 65 20 61 62 2d 31 32",
        &restore_with_records(BTreeMap::from([("t1".into(), record(Some("/w"), Some("claude --resume ab-12")))])),
    );
}

// Spec 2611.0015: the daemon's push of a terminal's resume command.
fn term_resume(cmd: Option<&str>) -> Msg {
    Msg::TermResume { term_id: "t1".into(), cmd: cmd.map(str::to_string) }
}

#[test]
fn conformance_vector_36_term_resume() {
    assert_frame(
        "83 a1 74 ab 74 65 72 6d 5f 72 65 73 75 6d 65 a7 74 65 72 6d \
         5f 69 64 a2 74 31 a3 63 6d 64 b5 63 6c 61 75 64 65 20 2d 2d \
         72 65 73 75 6d 65 20 61 62 2d 31 32",
        &term_resume(Some("claude --resume ab-12")),
    );
}

#[test]
fn conformance_vector_37_term_resume_none() {
    assert_frame("82 a1 74 ab 74 65 72 6d 5f 72 65 73 75 6d 65 a7 74 65 72 6d 5f 69 64 a2 74 31", &term_resume(None));
}

// Spec 2611.0016: `tarmac term new`, and the held input that types its command.
fn term_new(req_id: Option<u64>, board_id: Option<&str>) -> Msg {
    Msg::TermNew {
        req_id,
        cmd: "echo hi".into(),
        cwd: "/tmp".into(),
        term_id: Some("t1".into()),
        board_id: board_id.map(str::to_string),
    }
}

#[test]
fn conformance_vector_38_term_new_from_the_cli() {
    assert_frame(
        "84 a1 74 a8 74 65 72 6d 5f 6e 65 77 a3 63 6d 64 a7 65 63 68 6f 20 68 69 \
         a3 63 77 64 a4 2f 74 6d 70 a7 74 65 72 6d 5f 69 64 a2 74 31",
        &term_new(None, None),
    );
}

#[test]
fn conformance_vector_39_term_new_to_the_app() {
    assert_frame(
        "86 a1 74 a8 74 65 72 6d 5f 6e 65 77 a6 72 65 71 5f 69 64 01 \
         a3 63 6d 64 a7 65 63 68 6f 20 68 69 a3 63 77 64 a4 2f 74 6d 70 \
         a7 74 65 72 6d 5f 69 64 a2 74 31 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30",
        &term_new(Some(1), Some("board-0")),
    );
}

#[test]
fn conformance_vector_40_term_new_ok_from_the_app() {
    assert_frame(
        "83 a1 74 ab 74 65 72 6d 5f 6e 65 77 5f 6f 6b a6 72 65 71 5f 69 64 01 \
         a7 74 65 72 6d 5f 69 64 a2 74 39",
        &Msg::TermNewOk { req_id: Some(1), term_id: "t9".into() },
    );
}

#[test]
fn conformance_vector_41_term_new_ok_to_the_cli() {
    assert_frame(
        "82 a1 74 ab 74 65 72 6d 5f 6e 65 77 5f 6f 6b a7 74 65 72 6d 5f 69 64 a2 74 39",
        &Msg::TermNewOk { req_id: None, term_id: "t9".into() },
    );
}

#[test]
fn conformance_vector_42_term_new_err() {
    assert_frame(
        "83 a1 74 ac 74 65 72 6d 5f 6e 65 77 5f 65 72 72 a6 72 65 71 5f 69 64 01 a3 6d 73 67 a1 6d",
        &Msg::TermNewErr { req_id: 1, msg: "m".into() },
    );
}

#[test]
fn conformance_vector_43_held_input() {
    assert_frame(
        "84 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 39 \
         a5 62 79 74 65 73 c4 08 65 63 68 6f 20 68 69 0d a4 68 6f 6c 64 c3",
        &Msg::Input { term_id: "t9".into(), bytes: b"echo hi\r".to_vec(), typed: false, hold: true },
    );
}

// Spec 2611.0024: a doc tile keeps its sidebar's width and open state.
const VECTOR_44: &str = "83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 90 a5 74 69 6c 65 73 91 \
     84 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64 \
     a9 73 69 64 65 62 61 72 5f 77 cb 40 72 c8 00 00 00 00 00 \
     ac 73 69 64 65 62 61 72 5f 6f 70 65 6e c2";

#[test]
fn conformance_vector_44_doc_tile_sidebar() {
    assert_frame(
        VECTOR_44,
        &Msg::Layout {
            dock: vec![],
            tiles: vec![Tile { sidebar_w: Some(300.5), sidebar_open: Some(false), ..doc_tile("/a.md") }],
            board: None,
            board_id: None,
        },
    );
}

/// 2611.0024 "Rust frame with one sidebar key matches".
#[test]
fn the_built_doc_tile_carries_one_sidebar_key_after_loose() {
    assert_frame(
        "83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 91 a5 2f 63 2e 6d 64 a5 74 \
         69 6c 65 73 91 89 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 63 2e \
         6d 64 a1 78 cb 40 24 00 00 00 00 00 00 a1 79 cb 40 34 00 00 00 00 00 00 \
         a1 77 cb 40 94 00 00 00 00 00 00 a1 68 cb 40 82 c0 00 00 00 00 00 a1 7a \
         01 a5 6c 6f 6f 73 65 c3 ac 73 69 64 65 62 61 72 5f 6f 70 65 6e c3",
        &Msg::Layout {
            dock: vec!["/c.md".into()],
            tiles: vec![Tile {
                x: Some(10.0),
                y: Some(20.0),
                w: Some(1280.0),
                h: Some(600.0),
                z: Some(1),
                loose: Some(true),
                sidebar_open: Some(true),
                ..doc_tile("/c.md")
            }],
            board: None,
            board_id: None,
        },
    );
}

#[test]
fn s2611_0024_a_sidebar_key_follows_term_id() {
    let msg = Msg::Layout {
        dock: vec![],
        tiles: vec![Tile { term_id: Some("t1".into()), sidebar_w: Some(300.5), ..doc_tile("/a.md") }],
        board: None,
        board_id: None,
    };
    assert_frame(
        "83 a1 74 a6 6c 61 79 6f 75 74 a4 64 6f 63 6b 90 a5 74 69 6c 65 73 91 \
         84 a4 6b 69 6e 64 a3 64 6f 63 a4 70 61 74 68 a5 2f 61 2e 6d 64 \
         a7 74 65 72 6d 5f 69 64 a2 74 31 a9 73 69 64 65 62 61 72 5f 77 cb 40 72 c8 00 00 00 00 00",
        &msg,
    );
}

/// 2611.0024 "Rust rejects wrong-typed sidebar keys".
#[test]
fn a_sidebar_key_of_the_wrong_type_fails_the_frame() {
    let width = "cb 40 72 c8 00 00 00 00 00";
    let open = "ac 73 69 64 65 62 61 72 5f 6f 70 65 6e c2";
    assert!(decode(&unhex(VECTOR_44)).is_ok());
    assert!(decode(&unhex(&VECTOR_44.replace(width, "a4 77 69 64 65"))).is_err(), "sidebar_w as a string");
    let int_open = "ac 73 69 64 65 62 61 72 5f 6f 70 65 6e 01";
    assert!(decode(&unhex(&VECTOR_44.replace(open, int_open))).is_err(), "sidebar_open as an integer");
}

/// "Invalid command is refused by CLI and daemon".
#[test]
fn the_term_new_command_check() {
    let refused = [
        ("", "empty"),
        ("   ", "empty"),
        ("echo a\necho b", "a control character"),
        ("echo a\rb", "a control character"),
        ("echo \u{1b}[2J", "a control character"),
        ("echo a\u{2028}b", "a control character"),
        ("echo \u{200b}x", "an invisible format character"),
    ];
    for (cmd, cause) in refused {
        assert_eq!(check_term_new_cmd(cmd), Err(cause), "{cmd:?}");
    }
    assert_eq!(check_term_new_cmd(&"x".repeat(4097)), Err("over 4096 characters"));
    assert_eq!(check_term_new_cmd(&"x".repeat(4096)), Ok(()));
    assert_eq!(check_term_new_cmd(&"中".repeat(4096)), Ok(()), "a limit in chars, not bytes");
    assert_eq!(check_term_new_cmd("claude --model opus"), Ok(()));
    assert_eq!(refuse_term_new_cmd("").unwrap_err(), "term new command refused: empty");
}

/// "Resume push is not an event".
#[test]
fn term_resume_is_not_an_event() {
    assert_eq!(EventKind::of(&term_resume(Some("echo HI"))), None);
    assert_eq!(EventKind::of(&term_resume(None)), None);
}

#[test]
fn the_frame_limit_is_16_mib() {
    assert_eq!(MAX_FRAME_LEN, 16_777_216);
}

#[test]
fn an_event_kind_has_the_name_the_cli_takes() {
    let names = [
        (EventKind::Exit, "exit"),
        (EventKind::Bell, "bell"),
        (EventKind::Changed, "changed"),
        (EventKind::Report, "report"),
    ];
    for (kind, name) in names {
        assert_eq!(kind.name(), name);
        assert_eq!(EventKind::named(name), Some(kind));
    }
    assert_eq!(EventKind::named("exits"), None);
    assert_eq!(EventKind::named(""), None);
}

#[test]
fn an_event_frame_has_its_kind_and_its_terminal() {
    let exit = Msg::Exit { term_id: "t0".into(), code: Some(0), board_id: None };
    let bell = Msg::Bell { term_id: "t2".into(), board_id: None };
    let changed = Msg::FileEvent { path: "/a.md".into(), mtime_ms: 5 };
    let report = term_report_none();

    assert_eq!(EventKind::of(&exit), Some((EventKind::Exit, Some("t0"))));
    assert_eq!(EventKind::of(&bell), Some((EventKind::Bell, Some("t2"))));
    assert_eq!(EventKind::of(&changed), Some((EventKind::Changed, None)));
    assert_eq!(EventKind::of(&report), Some((EventKind::Report, Some("t1"))));
    assert_eq!(EventKind::of(&Msg::Ack), None);
}

#[test]
fn a_refused_resume_command_says_so_with_its_cause() {
    assert_eq!(refuse_resume_cmd("claude --resume abc"), Ok(()));
    assert_eq!(refuse_resume_cmd("").unwrap_err(), "resume command refused: empty");
}

#[test]
fn an_event_is_admitted_by_its_kind_and_its_terminal() {
    let bell = |term: &str| Msg::Bell { term_id: term.into(), board_id: None };
    let changed = Msg::FileEvent { path: "/a.md".into(), mtime_ms: 5 };
    let all = &EventKind::ALL[..];

    assert!(EventKind::admits(all, None, &bell("t1")));
    assert!(EventKind::admits(all, None, &changed));
    assert!(EventKind::admits(&[EventKind::Bell], Some("t1"), &bell("t1")));
    assert!(!EventKind::admits(&[EventKind::Exit, EventKind::Report], None, &bell("t1")));
    assert!(!EventKind::admits(all, Some("t2"), &bell("t1")));
    assert!(!EventKind::admits(all, Some("t1"), &changed), "a file_event has no terminal");
    assert!(!EventKind::admits(all, None, &Msg::Ack), "not an event");
    assert!(!EventKind::admits(&[], None, &bell("t1")));
}

#[test]
fn a_report_kind_is_blocked_or_done() {
    assert_eq!(ReportKind::named("blocked"), Some(ReportKind::Blocked));
    assert_eq!(ReportKind::named("done"), Some(ReportKind::Done));
    assert_eq!(ReportKind::named(REPORT_CLEAR), None);
    assert_eq!(ReportKind::named("later"), None);
    for kind in ReportKind::ALL {
        assert_eq!(ReportKind::named(kind.name()), Some(kind));
    }
}

#[test]
fn a_nil_resume_and_a_nil_cmd_are_not_on_the_wire() {
    assert_eq!(
        rmp_serde::to_vec_named(&record(Some("/w"), None)).unwrap(),
        unhex("81 a8 6c 61 73 74 5f 63 77 64 a2 2f 77")
    );
    assert!(!has(&encode(&resume(None)).unwrap(), b"cmd"));
}

/// The table of "Command check agrees in Rust and Swift", `tests/fixtures/resume_cmd_cases.json`, which the Swift
/// `ResumeCommandTests` reads too: each command and the cause it is refused
/// for, or none.
fn resume_cmd_cases() -> Vec<(String, Result<(), String>)> {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/tests/fixtures/resume_cmd_cases.json");
    let table: serde_json::Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let case = |c: &serde_json::Value| {
        let cmd: String = c["parts"]
            .as_array()
            .unwrap()
            .iter()
            .map(|p| p[0].as_str().unwrap().repeat(usize::try_from(p[1].as_u64().unwrap()).unwrap()))
            .collect();
        (cmd, c["cause"].as_str().map_or(Ok(()), |cause| Err(cause.to_owned())))
    };
    table["cases"].as_array().unwrap().iter().map(case).collect()
}

/// "Command check agrees in Rust and Swift".
#[test]
fn the_table_has_each_kind_of_case() {
    let cases = resume_cmd_cases();
    let combining = &cases[3].0;
    assert_eq!((combining.chars().count(), combining.contains('\u{301}')), (256, true));
    assert!(cases.iter().any(|(_, w)| w.is_ok()) && cases.iter().any(|(_, w)| w.is_err()));
}

/// "Command check agrees in Rust and Swift".
#[test]
fn s31_the_resume_command_check() {
    for (cmd, want) in resume_cmd_cases() {
        assert_eq!(check_resume_cmd(&cmd).map_err(str::to_owned), want, "{cmd:?}");
    }
}

#[test]
fn an_untyped_input_an_unread_report_and_a_report_with_no_text_have_no_key_for_it() {
    let input = Msg::Input { term_id: "t1".into(), bytes: b"ls\n".to_vec(), typed: false, hold: false };
    assert_eq!(
        encode(&input).unwrap(),
        unhex("83 a1 74 a5 69 6e 70 75 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a5 62 79 74 65 73 c4 03 6c 73 0a")
    );
    let unread = Msg::TermReport {
        term_id: "t1".into(),
        kind: Some("done".into()),
        text: None,
        at_ms: Some(1),
        proc: None,
        read: false,
        board_id: None,
        cwd: None,
    };
    assert!(!has(&encode(&unread).unwrap(), b"read"));
    assert!(!has(&encode(&report("done", None)).unwrap(), b"text"));
}

#[test]
fn a_term_report_with_no_read_key_decodes_as_unread() {
    let bytes = unhex(
        "84 a1 74 ab 74 65 72 6d 5f 72 65 70 6f 72 74 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 6b 69 6e 64 a4 64 6f 6e 65 a5 61 74 5f 6d 73 01",
    );
    let Msg::TermReport { read, .. } = decode(&bytes).unwrap() else { panic!("not a term_report") };
    assert!(!read);
}

#[test]
fn a_report_text_of_exactly_the_cap_is_kept_and_one_more_is_cut_with_an_ellipsis() {
    let at_cap = "a".repeat(REPORT_TEXT_MAX);
    assert_eq!(cap_report_text(&at_cap), at_cap);
    let capped = cap_report_text(&"a".repeat(REPORT_TEXT_MAX + 1));
    assert_eq!(capped, format!("{}…", "a".repeat(REPORT_TEXT_MAX - 1)));
}

#[test]
fn a_cjk_report_text_is_cut_at_a_char_boundary() {
    let capped = cap_report_text(&"字".repeat(300));
    assert_eq!(capped.chars().count(), REPORT_TEXT_MAX);
    assert_eq!(capped, format!("{}…", "字".repeat(REPORT_TEXT_MAX - 1)));
}

#[test]
fn a_combining_sequence_at_the_cut_is_cut_between_scalars() {
    let head = "a".repeat(REPORT_TEXT_MAX - 2);
    let text = format!("{head}e\u{301}\u{1F44D}\u{1F3FD}tail");
    assert_eq!(cap_report_text(&text), format!("{head}e…"));
}

// The Swift parity test of the same frame pins the key order: sorted.
#[test]
fn term_records_are_written_in_key_order() {
    let records = ["f", "e", "d", "c", "b", "a"].map(|k| (k.to_string(), TermRecord::default()));
    let hex = "84 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 90 a5 74 69 6c 65 73 90 \
               ac 74 65 72 6d 5f 72 65 63 6f 72 64 73 86 a1 61 80 a1 62 80 a1 63 80 a1 64 80 \
               a1 65 80 a1 66 80";
    assert_eq!(encode(&restore_with_records(BTreeMap::from(records))).unwrap(), unhex(hex));
}

#[test]
fn an_empty_record_table_a_nil_succeeds_and_a_nil_last_cwd_are_not_on_the_wire() {
    let restore = encode(&restore_with_records(BTreeMap::new())).unwrap();
    assert!(!has(&restore, b"term_records"), "{restore:02x?}");
    let spawn = encode(&spawn_succeeding(None)).unwrap();
    assert!(!has(&spawn, b"succeeds"), "{spawn:02x?}");
    assert_eq!(rmp_serde::to_vec_named(&TermRecord::default()).unwrap(), vec![0x80]);
}

#[test]
fn a_payload_of_exactly_the_limit_is_within_it_and_one_byte_more_is_not() {
    let push = |n: usize| Msg::Push { path: "/p".into(), value: "x".repeat(n) };
    let limit = encode(&push(100)).unwrap().len();
    assert_eq!(encode_within(&push(100), limit), Some(encode(&push(100)).unwrap()));
    assert_eq!(encode_within(&push(101), limit), None);
}

#[test]
fn scrollback_reply_round_trips_empty_bytes() {
    // The daemon always answers, even with an empty ring — the empty reply
    // must survive the codec so the app can stop awaiting.
    let m = Msg::Scrollback { term_id: "t1".into(), bytes: Vec::new() };
    assert_eq!(roundtrip(&m), m);
}

#[test]
fn m0_shaped_doc_opened_decodes_with_defaults() {
    // {t:"doc_opened", path:"/a.md", via:"cli"} — a daemon that predates the optional keys
    let bytes = unhex(
        "83 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64 \
         a4 70 61 74 68 a5 2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69",
    );
    assert_eq!(decode(&bytes).unwrap(), Msg::DocOpened(m0_entry("/a.md", "cli", None)));
}

#[test]
fn m0_shaped_restore_decodes_with_defaults() {
    // {t:"restore", docs:[{path:"/a.md", via:"cli", last_changed_ms:nil}]} — no tiles key
    let bytes = unhex(
        "82 a1 74 a7 72 65 73 74 6f 72 65 a4 64 6f 63 73 91 \
         83 a4 70 61 74 68 a5 2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69 \
         af 6c 61 73 74 5f 63 68 61 6e 67 65 64 5f 6d 73 c0",
    );
    assert_eq!(
        decode(&bytes).unwrap(),
        Msg::Restore {
            docs: vec![m0_entry("/a.md", "cli", None)],
            tiles: vec![],
            board: None,
            board_id: None,
            live_terms: vec![],
            term_records: BTreeMap::new()
        }
    );
}

#[test]
fn m1_shaped_layout_decodes_with_nil_board_and_tile_geometry() {
    // No `board` key and geometry-less tiles must decode to all-None geometry
    // and board None.
    assert_eq!(decode(&unhex(VECTOR_6)).unwrap(), layout(&["/a.md"], vec![term_tile(), doc_tile("/a.md")]));
}

#[test]
fn v4_board_keys_decode_from_wire() {
    // {t:"layout", dock:[], tiles:[{kind:"doc", path:"/a.md", x:1.0, y:2.0,
    //  w:3.0, h:4.0, z:5}], board:{zoom:0.5, cx:10.0, cy:20.0}}
    let msg = Msg::Layout {
        dock: vec![],
        tiles: vec![Tile { x: Some(1.0), y: Some(2.0), w: Some(3.0), h: Some(4.0), z: Some(5), ..doc_tile("/a.md") }],
        board: Some(BoardViewport { zoom: 0.5, cx: 10.0, cy: 20.0 }),
        board_id: None,
    };
    assert_eq!(roundtrip(&msg), msg);
}

// A tile carrying loose + shelf, an entry carrying term_id and an open
// carrying term_id all round-trip.
#[test]
fn phase3_loose_shelf_and_term_id_roundtrip() {
    // A shelf-parked, gravity-detached doc tile (no geometry).
    let shelf_tile = Tile { loose: Some(true), shelf: Some(true), ..doc_tile("/a.md") };
    let parked = layout(&["/a.md"], vec![shelf_tile]);
    assert_eq!(roundtrip(&parked), parked);

    // A doc entry carrying its opener term_id.
    let entry = DocEntry {
        read: false,
        last_opened_ms: Some(1),
        term_id: Some("term-42".into()),
        ..m0_entry("/a.md", "cli", None)
    };
    assert_eq!(roundtrip(&Msg::DocOpened(entry.clone())), Msg::DocOpened(entry));

    // An open carrying the calling term_id.
    let open = Msg::Open { path: "/a.md".into(), term_id: Some("term-42".into()), board_id: None };
    assert_eq!(roundtrip(&open), open);
}

// A terminal tile's `term_id` round-trips, and a multi-terminal layout
// preserves two distinct term tile ids in order.
#[test]
fn phase5b_term_tile_term_id_roundtrip() {
    let t1 = Tile { term_id: Some("t1".into()), ..term_tile() };
    let t2 = Tile { term_id: Some("t2".into()), x: Some(600.0), y: Some(80.0), ..term_tile() };
    let sent = layout(&["/a.md"], vec![t1, t2, doc_tile("/a.md")]);
    let rt = roundtrip(&sent);
    assert_eq!(rt, sent);
    let Msg::Layout { tiles, .. } = rt else { panic!("expected layout") };
    assert_eq!(tiles[0].term_id.as_deref(), Some("t1"));
    assert_eq!(tiles[1].term_id.as_deref(), Some("t2"));
    assert_eq!(tiles[2].term_id, None); // a doc tile carries no term_id
}

// A keyless term tile (legacy single-terminal layout) decodes term_id == None
// and encodes to the same bytes as before the key existed.
#[test]
fn phase5b_keyless_term_tile_decodes_to_none() {
    let Msg::Layout { tiles, .. } = roundtrip(&layout(&[], vec![term_tile()])) else { panic!("expected layout") };
    assert_eq!(tiles[0].term_id, None);
    // A bare term tile serializes to {kind:"term"}: `skip_serializing_if`
    // omits every None.
    let bytes = unhex("81 a4 6b 69 6e 64 a4 74 65 72 6d");
    assert_eq!(rmp_serde::to_vec_named(&term_tile()).unwrap(), bytes);
}

// A layout / restore carrying a `board_id` round-trips with the id intact.
#[test]
fn m3_board_id_roundtrip() {
    let layout = Msg::Layout {
        dock: vec!["/a.md".into()],
        tiles: vec![term_tile()],
        board: None,
        board_id: Some("board-1".into()),
    };
    let rt = roundtrip(&layout);
    assert_eq!(rt, layout);
    let Msg::Layout { board_id, .. } = rt else { panic!("expected layout") };
    assert_eq!(board_id.as_deref(), Some("board-1"));

    let restore = Msg::Restore {
        docs: vec![m0_entry("/a.md", "cli", None)],
        tiles: vec![term_tile()],
        board: Some(BoardViewport { zoom: 1.0, cx: 0.0, cy: 0.0 }),
        board_id: Some("board-2".into()),
        live_terms: vec![],
        term_records: BTreeMap::new(),
    };
    assert_eq!(roundtrip(&restore), restore);
}

// A board_id-less layout decodes board_id == None, and a None-keyed layout
// re-encodes without a `board_id` key, so a single-board sender's frame is
// unchanged.
#[test]
fn m3_keyless_layout_decodes_board_id_none() {
    let bytes = unhex(VECTOR_6);
    let Msg::Layout { board_id, .. } = decode(&bytes).unwrap() else { panic!("not layout") };
    assert_eq!(board_id, None);

    // The re-encoded frame is byte-identical to the input (no board_id key).
    let none_keyed = layout(&["/a.md"], vec![term_tile(), doc_tile("/a.md")]);
    assert_eq!(encode(&none_keyed).unwrap(), bytes);
}

// A board_list decodes from the wire (a board with no name omits the key and
// decodes None); board_switch / board_create round-trip.
#[test]
fn m3_board_list_decodes_from_wire() {
    // {t:"board_list", boards:[{board_id:"board-0"},{board_id:"board-1",
    //  name:"infra"}], active:"board-1"}
    let bytes = unhex(
        "83 a1 74 aa 62 6f 61 72 64 5f 6c 69 73 74 \
         a6 62 6f 61 72 64 73 92 \
         81 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 30 \
         82 a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 \
         a4 6e 61 6d 65 a5 69 6e 66 72 61 \
         a6 61 63 74 69 76 65 a7 62 6f 61 72 64 2d 31",
    );
    assert_eq!(
        decode(&bytes).unwrap(),
        Msg::BoardList {
            boards: vec![
                BoardMeta { board_id: "board-0".into(), name: None, running: None },
                BoardMeta { board_id: "board-1".into(), name: Some("infra".into()), running: None },
            ],
            active: "board-1".into(),
        }
    );

    let sw = Msg::BoardSwitch { board_id: "board-2".into() };
    assert_eq!(roundtrip(&sw), sw);
    assert_eq!(roundtrip(&Msg::BoardCreate), Msg::BoardCreate);
}

// BoardMeta.running round-trips; None omits the key, distinct from an
// explicit running:0.
#[test]
fn p5_board_meta_running_roundtrips() {
    let list = Msg::BoardList {
        boards: vec![
            BoardMeta { board_id: "board-0".into(), name: None, running: Some(2) },
            BoardMeta { board_id: "board-1".into(), name: Some("infra".into()), running: Some(0) },
        ],
        active: "board-0".into(),
    };
    assert_eq!(roundtrip(&list), list);

    // running:None omits the key; an explicit running:0 is a real key, so
    // the two encodings differ.
    let none_keyed = Msg::BoardList {
        boards: vec![BoardMeta { board_id: "board-0".into(), name: None, running: None }],
        active: "board-0".into(),
    };
    let zero_keyed = Msg::BoardList {
        boards: vec![BoardMeta { board_id: "board-0".into(), name: None, running: Some(0) }],
        active: "board-0".into(),
    };
    let none_bytes = encode(&none_keyed).unwrap();
    assert!(!has(&none_bytes, b"running"), "None must omit the running key on the wire");
    assert_ne!(none_bytes, encode(&zero_keyed).unwrap());
}

// A restore carrying `live_terms` round-trips; one without omits the key, so
// earlier restores decode an empty list and re-encode byte-identically.
#[test]
fn p5_restore_live_terms_roundtrips() {
    let restore = Msg::Restore {
        docs: vec![m0_entry("/a.md", "cli", None)],
        tiles: vec![term_tile()],
        board: None,
        board_id: Some("board-1".into()),
        live_terms: vec!["t1".into(), "t2".into()],
        term_records: BTreeMap::new(),
    };
    assert_eq!(roundtrip(&restore), restore);

    // An empty live_terms omits the key; a non-empty list is a real key, so
    // the encodings differ.
    let empty = Msg::Restore {
        docs: vec![],
        tiles: vec![],
        board: None,
        board_id: None,
        live_terms: vec![],
        term_records: BTreeMap::new(),
    };
    let one = Msg::Restore {
        docs: vec![],
        tiles: vec![],
        board: None,
        board_id: None,
        live_terms: vec!["t1".into()],
        term_records: BTreeMap::new(),
    };
    let empty_bytes = encode(&empty).unwrap();
    assert!(!has(&empty_bytes, b"live_terms"), "an empty list must omit the live_terms key on the wire");
    let Msg::Restore { live_terms, .. } = decode(&empty_bytes).unwrap() else { panic!("not restore") };
    assert!(live_terms.is_empty(), "absent live_terms decodes empty");
    assert_ne!(encode(&one).unwrap(), empty_bytes);
}

// board_rename / board_delete round-trip (named and empty-name rename), and
// a hand-built wire frame decodes by tag.
#[test]
fn p5_board_rename_and_delete_roundtrip() {
    let rename = Msg::BoardRename { board_id: "board-1".into(), name: "infra".into() };
    assert_eq!(roundtrip(&rename), rename);
    // An empty name (clear-to-slug) round-trips too.
    let clear = Msg::BoardRename { board_id: "board-1".into(), name: String::new() };
    assert_eq!(roundtrip(&clear), clear);
    let delete = Msg::BoardDelete { board_id: "board-1".into() };
    assert_eq!(roundtrip(&delete), delete);

    // {t:"board_rename", board_id:"board-1", name:"infra"} from the wire.
    let bytes = unhex(
        "83 a1 74 ac 62 6f 61 72 64 5f 72 65 6e 61 6d 65 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 \
         a4 6e 61 6d 65 a5 69 6e 66 72 61",
    );
    assert_eq!(decode(&bytes).unwrap(), rename);
    // {t:"board_delete", board_id:"board-1"} from the wire.
    let del_bytes = unhex(
        "82 a1 74 ac 62 6f 61 72 64 5f 64 65 6c 65 74 65 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31",
    );
    assert_eq!(decode(&del_bytes).unwrap(), delete);
}

// A keyless spawn_term / open decodes board_id None.
#[test]
fn m3_keyless_spawn_and_open_decode_board_id_none() {
    // {t:"spawn_term", term_id:"t1", cols:80, rows:24} — no board_id key.
    let spawn = unhex(
        "84 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d \
         a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 6c 73 50 a4 72 6f 77 73 18",
    );
    assert_eq!(decode(&spawn).unwrap(), spawn_term("t1", None, None));

    // {t:"open", path:"/a.md"} — no term_id / board_id keys.
    let open = unhex("82 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64");
    assert_eq!(decode(&open).unwrap(), Msg::Open { path: "/a.md".into(), term_id: None, board_id: None });
}

// inherit_cwd_from round-trips and, unlike cwd/cmd, is on the wire only when
// Some, so a spawn that never sets it keeps its earlier bytes.
#[test]
fn inherit_cwd_from_roundtrips_and_omits_when_none() {
    let with_hint = spawn_term("t1", None, Some("prime"));
    assert_eq!(roundtrip(&with_hint), with_hint);
    let encoded = encode(&with_hint).unwrap();
    assert!(has(&encoded, b"inherit_cwd_from"), "inherit_cwd_from key missing from encoded Some: {encoded:02x?}");

    let encoded_none = encode(&spawn_term("t1", None, None)).unwrap();
    assert!(!has(&encoded_none, b"inherit_cwd_from"), "inherit_cwd_from key present despite None: {encoded_none:02x?}");
}

// Key-less shapes still decode to None: a tile with no loose/shelf, an entry
// with no term_id, an open with no term_id.
#[test]
fn phase3_keyless_shapes_decode_to_none() {
    // {t:"open", path:"/a.md"} — an open with no term_id key.
    let open_bytes = unhex("82 a1 74 a4 6f 70 65 6e a4 70 61 74 68 a5 2f 61 2e 6d 64");
    assert_eq!(decode(&open_bytes).unwrap(), Msg::Open { path: "/a.md".into(), term_id: None, board_id: None });

    // {t:"doc_opened", path:"/a.md", via:"cli"} — no term_id key.
    let opened_bytes = unhex(
        "83 a1 74 aa 64 6f 63 5f 6f 70 65 6e 65 64 \
         a4 70 61 74 68 a5 2f 61 2e 6d 64 a3 76 69 61 a3 63 6c 69",
    );
    let Msg::DocOpened(entry) = decode(&opened_bytes).unwrap() else { panic!("not doc_opened") };
    assert_eq!(entry.term_id, None);

    let Msg::Layout { tiles, .. } = decode(&unhex(VECTOR_6)).unwrap() else { panic!("not layout") };
    assert_eq!(tiles[0].loose, None);
    assert_eq!(tiles[0].shelf, None);
    assert_eq!(tiles[1].loose, None);
    assert_eq!(tiles[1].shelf, None);
}

#[test]
fn repo_color_index_matches_theme_hash() {
    // Pinned: a changed hash recolors docs users already saw.
    assert_eq!(repo_color_index("payments-api"), 3);
    assert_eq!(repo_color_index("search-svc"), 2);
    assert_eq!(repo_color_index("infra"), 1);
    assert_eq!(repo_color_index("api"), 3);
}

#[test]
fn unknown_message_type_decodes_to_unknown() {
    // {t:"frobnicate", x:1}
    let bytes = unhex("82 a1 74 aa 66 72 6f 62 6e 69 63 61 74 65 a1 78 01");
    assert_eq!(decode(&bytes).unwrap(), Msg::Unknown);
}

#[test]
fn unknown_keys_are_ignored() {
    // {t:"ack", x:1}
    let bytes = unhex("82 a1 74 a3 61 63 6b a1 78 01");
    assert_eq!(decode(&bytes).unwrap(), Msg::Ack);
}

#[test]
fn key_order_is_irrelevant_even_with_tag_last_and_bin_payload() {
    // {bytes:"ls\n", term_id:"t1", t:"input"}
    let bytes = unhex(
        "83 a5 62 79 74 65 73 c4 03 6c 73 0a \
         a7 74 65 72 6d 5f 69 64 a2 74 31 a1 74 a5 69 6e 70 75 74",
    );
    assert_eq!(
        decode(&bytes).unwrap(),
        Msg::Input { term_id: "t1".into(), bytes: b"ls\n".to_vec(), typed: false, hold: false }
    );
}

#[test]
fn missing_optional_keys_decode_as_nil() {
    // {t:"spawn_term", term_id:"t1", cols:80, rows:24} — no cwd/cmd keys
    let bytes = unhex(
        "84 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d \
         a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 6c 73 50 a4 72 6f 77 73 18",
    );
    assert_eq!(decode(&bytes).unwrap(), spawn_term("t1", None, None));
}

#[test]
fn explicit_nil_optionals_decode_as_none() {
    // {t:"spawn_term", term_id:"t1", cols:80, rows:24, cwd:nil, cmd:nil}
    let bytes = unhex(
        "86 a1 74 aa 73 70 61 77 6e 5f 74 65 72 6d \
         a7 74 65 72 6d 5f 69 64 a2 74 31 a4 63 6f 6c 73 50 a4 72 6f 77 73 18 \
         a3 63 77 64 c0 a3 63 6d 64 c0",
    );
    assert_eq!(decode(&bytes).unwrap(), spawn_term("t1", None, None));
}

#[test]
fn wide_integer_encodings_are_accepted() {
    // resize with cols as uint32 (0xce)
    let bytes = unhex(
        "84 a1 74 a6 72 65 73 69 7a 65 a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 63 6f 6c 73 ce 00 00 00 78 a4 72 6f 77 73 28",
    );
    assert_eq!(decode(&bytes).unwrap(), Msg::Resize { term_id: "t1".into(), cols: 120, rows: 40 });
}

#[test]
fn byte_fields_encode_with_bin_family() {
    let encoded =
        encode(&Msg::Input { term_id: "t1".into(), bytes: b"ls\n".to_vec(), typed: false, hold: false }).unwrap();
    let needle = [0xc4u8, 0x03, 0x6c, 0x73, 0x0a]; // bin8, len 3, "ls\n"
    assert!(has(&encoded, &needle), "bytes not bin-encoded: {encoded:02x?}");
}

#[test]
#[expect(clippy::too_many_lines, reason = "predates the lint; a design change, not part of #468")]
fn all_message_types_roundtrip() {
    let msgs = vec![
        Msg::Hello { role: "cli".into(), v: 1, app_version: None },
        Msg::Hello { role: "app".into(), v: 1, app_version: Some("9.9.9".into()) },
        hello_ok(None, None, None, None),
        Msg::Ack,
        Msg::Err { msg: "boom".into() },
        Msg::Open { path: "/tmp/a.md".into(), term_id: None, board_id: None },
        Msg::Open { path: "/tmp/a.md".into(), term_id: Some("t1".into()), board_id: None },
        Msg::DocRead { path: "/tmp/a.md".into() },
        layout(&["/a.md", "/b.md"], vec![term_tile(), doc_tile("/b.md")]),
        layout(&[], vec![]),
        // world-frame tiles + a board viewport
        Msg::Layout {
            dock: vec!["/b.md".into()],
            tiles: vec![
                Tile { x: Some(92.0), y: Some(108.0), w: Some(470.0), h: Some(330.0), z: Some(0), ..term_tile() },
                Tile {
                    x: Some(648.0),
                    y: Some(140.0),
                    w: Some(392.0),
                    h: Some(310.0),
                    z: Some(1),
                    loose: Some(true),
                    ..doc_tile("/b.md")
                },
                // A shelf doc tile: shelf:true, no geometry.
                Tile { loose: Some(true), shelf: Some(true), ..doc_tile("/c.md") },
            ],
            board: Some(BoardViewport { zoom: 0.82, cx: 640.0, cy: 360.0 }),
            board_id: None,
        },
        Msg::Restore {
            docs: vec![
                m0_entry("/a.md", "cli", None),
                DocEntry {
                    path: "/b.md".into(),
                    via: "user".into(),
                    repo: Some("payments-api".into()),
                    repo_root: Some("/Users/x/payments-api".into()),
                    repo_color: Some(repo_color_index("payments-api")),
                    read: false,
                    last_changed_ms: Some(1_765_432_100_123),
                    last_opened_ms: Some(1_765_432_100_456),
                    term_id: Some("t1".into()),
                },
            ],
            tiles: vec![term_tile()],
            board: Some(BoardViewport { zoom: 1.0, cx: 0.0, cy: 0.0 }),
            board_id: None,
            live_terms: vec!["t1".into()],
            term_records: BTreeMap::from([("t1".into(), TermRecord { last_cwd: Some("/w".into()), resume: None })]),
        },
        Msg::SpawnTerm {
            term_id: "t1".into(),
            cols: 120,
            rows: 40,
            cwd: Some("/tmp".into()),
            cmd: Some(vec!["/bin/echo".into(), "hi".into()]),
            board_id: None,
            inherit_cwd_from: None,
            succeeds: Some("t0".into()),
        },
        spawn_term("t2", None, None),
        // cwd absent but an inherit-cwd-from hint present
        spawn_term("t3", None, Some("t1")),
        Msg::Input { term_id: "t1".into(), bytes: vec![0u8; 64 * 1024], typed: false, hold: false },
        Msg::Output { term_id: "t1".into(), bytes: b"hello\r\n".to_vec() },
        Msg::Resize { term_id: "t1".into(), cols: 80, rows: 24 },
        Msg::Exit { term_id: "t1".into(), code: Some(0), board_id: None },
        Msg::Exit { term_id: "t1".into(), code: None, board_id: None },
        Msg::DocOpened(DocEntry {
            path: "/a.md".into(),
            via: "user".into(),
            repo: Some("infra".into()),
            repo_root: Some("/Users/x/infra".into()),
            repo_color: Some(repo_color_index("infra")),
            read: true,
            last_changed_ms: None,
            last_opened_ms: Some(1_765_432_100_123),
            term_id: None,
        }),
        Msg::FileEvent { path: "/a.md".into(), mtime_ms: 1_765_432_100_123 },
        Msg::TermProc { term_id: "t1".into(), name: "zsh".into(), pid: Some(4242) },
        Msg::TermProc { term_id: "t1".into(), name: "vim".into(), pid: None },
        Msg::Bell { term_id: "t1".into(), board_id: None },
        // board CRUD/list
        Msg::BoardList {
            boards: vec![
                BoardMeta { board_id: "board-0".into(), name: None, running: None },
                BoardMeta { board_id: "board-1".into(), name: Some("infra".into()), running: None },
            ],
            active: "board-1".into(),
        },
        Msg::BoardSwitch { board_id: "board-1".into() },
        Msg::BoardCreate,
        // board rename (named + cleared) / delete
        Msg::BoardRename { board_id: "board-1".into(), name: "infra".into() },
        Msg::BoardRename { board_id: "board-1".into(), name: String::new() },
        Msg::BoardDelete { board_id: "board-1".into() },
        Msg::TermClose { term_id: "t1".into() },
        // board_id on spawn/open
        spawn_term("t9", Some("board-1"), None),
        Msg::Open { path: "/a.md".into(), term_id: Some("t9".into()), board_id: Some("board-1".into()) },
        Msg::DocClose { path: "/tmp/a.md".into() },
        Msg::DocRefresh { path: "/tmp/a.md".into() },
        Msg::DataFile { board_id: "board-1".into(), path: "/tmp/a.html".into(), file: Some("/tmp/a.json".into()) },
        Msg::DataFile { board_id: "board-1".into(), path: "/tmp/a.html".into(), file: None },
        Msg::Push { path: "/tmp/a.html".into(), value: "[1,2]".into() },
        Msg::DocEvent { path: "/tmp/a.html".into(), value: String::new() },
        resume(Some("claude --resume ab-12")),
        resume(None),
        term_resume(Some("claude --resume ab-12")),
        term_resume(None),
        term_new(None, None),
        term_new(Some(u64::MAX), Some("board-1")),
        Msg::TermNewOk { req_id: Some(7), term_id: "t9".into() },
        Msg::TermNewErr { req_id: 7, msg: "board board-1 is not ready in the app; show it, then retry".into() },
    ];
    for m in msgs {
        assert_eq!(roundtrip(&m), m, "roundtrip failed for {m:?}");
    }
}

// term_proc round-trips with and without pid, a pid-less wire shape decodes
// to None, and bell round-trips.
#[test]
fn m2_term_proc_and_bell_roundtrip() {
    let with_pid = Msg::TermProc { term_id: "t1".into(), name: "claude".into(), pid: Some(99) };
    assert_eq!(roundtrip(&with_pid), with_pid);
    let no_pid = Msg::TermProc { term_id: "t1".into(), name: "claude".into(), pid: None };
    assert_eq!(roundtrip(&no_pid), no_pid);

    // {t:"term_proc", term_id:"t1", name:"vim"} — a pid-less wire shape.
    let bytes = unhex(
        "83 a1 74 a9 74 65 72 6d 5f 70 72 6f 63 \
         a7 74 65 72 6d 5f 69 64 a2 74 31 \
         a4 6e 61 6d 65 a3 76 69 6d",
    );
    assert_eq!(decode(&bytes).unwrap(), Msg::TermProc { term_id: "t1".into(), name: "vim".into(), pid: None });

    let bell = Msg::Bell { term_id: "t1".into(), board_id: None };
    assert_eq!(roundtrip(&bell), bell);
    // {t:"bell", term_id:"t1"} from the wire.
    let bell_bytes = unhex("82 a1 74 a4 62 65 6c 6c a7 74 65 72 6d 5f 69 64 a2 74 31");
    assert_eq!(decode(&bell_bytes).unwrap(), Msg::Bell { term_id: "t1".into(), board_id: None });
}

#[test]
fn large_byte_payload_uses_bin32_and_roundtrips() {
    let bytes = vec![0xabu8; 64 * 1024];
    let m = Msg::Output { term_id: "t1".into(), bytes: bytes.clone() };
    let encoded = encode(&m).unwrap();
    // bin32 marker followed by big-endian length 65536
    let needle = [0xc6u8, 0x00, 0x01, 0x00, 0x00];
    assert!(has(&encoded, &needle));
    assert_eq!(roundtrip(&m), m);
}

// HelloOk.daemon_version / daemon_pid: None omits the key on the wire, a
// key-less HelloOk decodes both as None, Some values round-trip.
#[test]
fn hello_ok_daemon_version_additive() {
    let none_keyed = hello_ok(None, None, None, None);
    let bytes = encode(&none_keyed).unwrap();
    assert!(!has(&bytes, b"daemon_version"), "None must omit the daemon_version key on the wire");
    assert!(!has(&bytes, b"daemon_pid"), "None must omit the daemon_pid key on the wire");
    assert_eq!(roundtrip(&none_keyed), none_keyed);
    let Msg::HelloOk { daemon_version, daemon_pid, .. } = decode(&bytes).unwrap() else { panic!("expected hello_ok") };
    assert_eq!(daemon_version, None);
    assert_eq!(daemon_pid, None);
    let with_vals = hello_ok(Some("0.1.0"), Some(4242), None, None);
    assert_eq!(roundtrip(&with_vals), with_vals);
    // The round trip uses one codec for both directions, so it cannot see a
    // renamed key; the bytes can.
    let bytes = encode(&with_vals).unwrap();
    assert!(has(&bytes, b"daemon_version"), "a value must use the daemon_version key on the wire");
    assert!(has(&bytes, b"daemon_pid"), "a value must use the daemon_pid key on the wire");
}

// A None `app_version` on `hello` must leave conformance vector 2's *encoded
// bytes* untouched (map size included),
// not merely omit the key string. `assert_vector` only decodes, so byte
// equality is asserted here or nowhere. Deliberately stricter than
// protocol.md, which pins Rust's bytes only from vector 14: the claim being
// pinned is additivity, not a new wire requirement.
#[test]
fn hello_app_version_additive() {
    let vector_2 = unhex("83 a1 74 a5 68 65 6c 6c 6f a4 72 6f 6c 65 a3 61 70 70 a1 76 01");
    let none_keyed = Msg::Hello { role: "app".into(), v: 1, app_version: None };
    assert_eq!(encode(&none_keyed).unwrap(), vector_2);
    assert_eq!(decode(&vector_2).unwrap(), none_keyed);
    // a value round-trips on `hello`
    let with_val = Msg::Hello { role: "app".into(), v: 1, app_version: Some("9.9.9".into()) };
    assert_eq!(roundtrip(&with_val), with_val);
}

// hello_ok's app_version + app_connected: None omits both keys, a key-less
// frame decodes both to None, and values round-trip.
#[test]
fn hello_ok_app_keys_additive() {
    let bytes = encode(&hello_ok(Some("0.1.0"), Some(1), None, None)).unwrap();
    assert!(!has(&bytes, b"app_version"), "None must omit the app_version key on the wire");
    assert!(!has(&bytes, b"app_connected"), "None must omit the app_connected key on the wire");
    let Msg::HelloOk { app_version, app_connected, .. } = decode(&bytes).unwrap() else { panic!("expected hello_ok") };
    assert_eq!(app_version, None);
    assert_eq!(app_connected, None);

    let with_vals = hello_ok(Some("0.1.0"), Some(4242), Some("8.8.8"), Some(true));
    assert_eq!(roundtrip(&with_vals), with_vals);
    // app_connected carries false distinctly from absent.
    let absent_app = hello_ok(Some("0.1.0"), Some(4242), None, Some(false));
    assert_eq!(roundtrip(&absent_app), absent_app);
}

// 2612.0002 "Capture frames round trip in both codecs": V45 to V49.
const PNG: [u8; 4] = [0x89, 0x50, 0x4e, 0x47];

fn capture_ok(req_id: Option<u64>, animating: bool) -> Msg {
    Msg::CaptureOk {
        req_id,
        board_id: "board-1".into(),
        png: PNG.to_vec(),
        width: 1196,
        height: 736,
        scale: 2,
        animating,
    }
}

#[test]
fn conformance_vector_45_capture_from_the_cli() {
    assert_frame(
        "82 a1 74 a7 63 61 70 74 75 72 65 a4 70 61 74 68 a9 2f 77 2f 61 2e 68 74 6d 6c",
        &Msg::Capture { req_id: None, board_ids: None, path: "/w/a.html".into(), budget_ms: None },
    );
}

#[test]
fn conformance_vector_46_capture_to_the_app_with_two_boards() {
    assert_frame(
        "85 a1 74 a7 63 61 70 74 75 72 65 a6 72 65 71 5f 69 64 01 \
         a9 62 6f 61 72 64 5f 69 64 73 92 a7 62 6f 61 72 64 2d 30 a7 62 6f 61 72 64 2d 31 \
         a4 70 61 74 68 a9 2f 77 2f 61 2e 68 74 6d 6c a9 62 75 64 67 65 74 5f 6d 73 cd 1f 40",
        &Msg::Capture {
            req_id: Some(1),
            board_ids: Some(vec!["board-0".into(), "board-1".into()]),
            path: "/w/a.html".into(),
            budget_ms: Some(8000),
        },
    );
}

#[test]
fn conformance_vector_47_capture_ok_from_the_app() {
    assert_frame(
        "88 a1 74 aa 63 61 70 74 75 72 65 5f 6f 6b a6 72 65 71 5f 69 64 01 \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 70 6e 67 c4 04 89 50 4e 47 \
         a5 77 69 64 74 68 cd 04 ac a6 68 65 69 67 68 74 cd 02 e0 a5 73 63 61 6c 65 02 \
         a9 61 6e 69 6d 61 74 69 6e 67 c2",
        &capture_ok(Some(1), false),
    );
}

#[test]
fn conformance_vector_48_capture_ok_to_the_cli() {
    assert_frame(
        "87 a1 74 aa 63 61 70 74 75 72 65 5f 6f 6b \
         a8 62 6f 61 72 64 5f 69 64 a7 62 6f 61 72 64 2d 31 a3 70 6e 67 c4 04 89 50 4e 47 \
         a5 77 69 64 74 68 cd 04 ac a6 68 65 69 67 68 74 cd 02 e0 a5 73 63 61 6c 65 02 \
         a9 61 6e 69 6d 61 74 69 6e 67 c3",
        &capture_ok(None, true),
    );
}

#[test]
fn conformance_vector_49_capture_err() {
    assert_frame(
        "83 a1 74 ab 63 61 70 74 75 72 65 5f 65 72 72 a6 72 65 71 5f 69 64 01 a3 6d 73 67 a1 6d",
        &Msg::CaptureErr { req_id: 1, msg: "m".into() },
    );
}

// 2612.0004 "Secret frames round trip in both codecs": V50 to V56.
fn secret_ok() -> Msg {
    Msg::SecretOk { values: vec![SecretValue(b"s1".to_vec()), SecretValue(b"s2\n".to_vec())] }
}

#[test]
fn conformance_vector_50_secret_get() {
    assert_frame(
        "83 a1 74 aa 73 65 63 72 65 74 5f 67 65 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a4 72 65 \
         66 73 92 aa 6f 70 3a 2f 2f 76 2f 69 2f 66 a7 6f 70 3a 2f 2f 69 32",
        &Msg::SecretGet { term_id: "t1".into(), refs: vec!["op://v/i/f".into(), "op://i2".into()] },
    );
}

#[test]
fn conformance_vector_51_secret_list_with_a_ref() {
    assert_frame(
        "83 a1 74 ab 73 65 63 72 65 74 5f 6c 69 73 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a3 72 \
         65 66 a6 6f 70 3a 2f 2f 76",
        &Msg::SecretList { term_id: "t1".into(), r#ref: Some("op://v".into()) },
    );
}

#[test]
fn conformance_vector_52_secret_list_with_no_ref() {
    assert_frame(
        "82 a1 74 ab 73 65 63 72 65 74 5f 6c 69 73 74 a7 74 65 72 6d 5f 69 64 a2 74 31",
        &Msg::SecretList { term_id: "t1".into(), r#ref: None },
    );
}

#[test]
fn conformance_vector_53_secret_ok_with_two_values() {
    assert_frame(
        "82 a1 74 a9 73 65 63 72 65 74 5f 6f 6b a6 76 61 6c 75 65 73 92 c4 02 73 31 c4 03 73 \
         32 0a",
        &secret_ok(),
    );
}

#[test]
fn conformance_vector_54_secret_list_ok_with_two_rows() {
    assert_frame(
        "82 a1 74 ae 73 65 63 72 65 74 5f 6c 69 73 74 5f 6f 6b a4 72 6f 77 73 92 93 a2 69 31 \
         a5 4c 4f 47 49 4e a1 61 93 a2 69 32 ae 41 50 49 5f 43 52 45 44 45 4e 54 49 41 4c a1 \
         62",
        &Msg::SecretListOk {
            rows: vec![
                vec!["i1".into(), "LOGIN".into(), "a".into()],
                vec!["i2".into(), "API_CREDENTIAL".into(), "b".into()],
            ],
        },
    );
}

#[test]
fn conformance_vector_55_term_secret_waiting() {
    assert_frame(
        "83 a1 74 ab 74 65 72 6d 5f 73 65 63 72 65 74 a7 74 65 72 6d 5f 69 64 a2 74 31 a7 77 \
         61 69 74 69 6e 67 a9 31 50 61 73 73 77 6f 72 64",
        &Msg::TermSecret { term_id: "t1".into(), waiting: Some("1Password".into()) },
    );
}

#[test]
fn conformance_vector_56_term_secret_no_longer_waiting() {
    assert_frame(
        "82 a1 74 ab 74 65 72 6d 5f 73 65 63 72 65 74 a7 74 65 72 6d 5f 69 64 a2 74 31",
        &Msg::TermSecret { term_id: "t1".into(), waiting: None },
    );
}

/// 2612.0004 "Debug prints no value".
#[test]
fn debug_of_a_secret_frame_prints_no_value() {
    let shown = format!("{:?}", Msg::SecretOk { values: vec![SecretValue(b"canary-7f3a".to_vec())] });
    assert!(!shown.contains("canary"), "{shown}");
    assert!(!shown.contains("99, 97, 110"), "{shown}");
    assert!(shown.contains("11 bytes"), "{shown}");
}

/// 2612.0004 "Scheme table finds only op references".
#[test]
fn scheme_table_finds_only_op_references() {
    assert_eq!(secret_backend_of("op://v/i"), Some("1Password"));
    for other in ["OP://v/i", "xop://v/i", "https://x", "op:/v", ""] {
        assert_eq!(secret_backend_of(other), None, "{other}");
    }
}
