// Spec 2612.0002: `tarmac capture`, with the test as the cli and a fake app.
// The daemon's bound set short, and its frame-size check, are in
// `state/tests/captures.rs`.

mod common;

use std::path::Path;
use std::time::{Duration, Instant};

use common::{Conn, LONG, TestDaemon, cli_open, none_within, write_doc};
use tarmac_protocol::{CAPTURE_DAEMON_WAIT, Msg};

const QUIET: Duration = Duration::from_millis(500);

/// A cli connection that has sent `capture`; its answer is still unread.
fn ask(sock: &Path, path: &str) -> Conn {
    let mut cli = Conn::hello(sock, "cli");
    cli.send(&Msg::Capture { req_id: None, board_ids: None, path: path.into(), budget_ms: None });
    cli
}

fn answer(cli: &mut Conn) -> Msg {
    cli.recv(Instant::now() + LONG, "the answer to capture")
}

/// The `capture` the app gets: `(req_id, the frame)`.
fn forwarded(app: &mut Conn) -> (u64, Msg) {
    let msg = app.recv_until("capture", |m| matches!(m, Msg::Capture { .. }));
    let Msg::Capture { req_id: Some(req_id), .. } = msg else { panic!("a capture with no req_id: {msg:?}") };
    (req_id, msg)
}

fn none_forwarded(app: &mut Conn) -> bool {
    none_within(app, QUIET, |m| matches!(m, Msg::Capture { .. }))
}

fn to_app(req_id: u64, board_ids: &[&str], path: &str) -> Msg {
    Msg::Capture {
        req_id: Some(req_id),
        board_ids: Some(board_ids.iter().map(ToString::to_string).collect()),
        path: path.into(),
        budget_ms: Some(8000),
    }
}

fn picture(req_id: Option<u64>, png: &[u8]) -> Msg {
    Msg::CaptureOk {
        req_id,
        board_id: "board-1".into(),
        png: png.to_vec(),
        width: 4,
        height: 2,
        scale: 2,
        animating: true,
    }
}

fn err(msg: &str) -> Msg {
    Msg::Err { msg: msg.into() }
}

/// A daemon with a drained app and `d/doc.html` open on the active board,
/// `board-0`, under the registry's path.
fn with_open_doc() -> (TestDaemon, Conn, String) {
    let daemon = TestDaemon::start();
    let mut app = daemon.connect_app_drained();
    let doc = write_doc(&daemon.dir.join("d/doc.html"), "<p>doc</p>");
    cli_open(&daemon.sock, &doc);
    app.recv_doc_opened_for(&doc);
    (daemon, app, doc)
}

// "Daemon forwards capture with budget"
#[test]
fn the_app_gets_the_capture_with_its_number_the_boards_and_the_budget() {
    let (daemon, mut app, doc) = with_open_doc();

    let _cli = ask(&daemon.sock, &doc);

    let (req_id, msg) = forwarded(&mut app);
    assert_eq!(msg, to_app(req_id, &["board-0"], &doc));
}

// "Daemon forwards capture with budget"
#[test]
fn a_doc_on_two_boards_names_both() {
    let (daemon, mut app, doc) = with_open_doc();
    app.create_board("board-1");
    app.open_on("board-1", &doc);
    app.switch_to("board-0");

    let _cli = ask(&daemon.sock, &doc);

    let (req_id, msg) = forwarded(&mut app);
    assert_eq!(msg, to_app(req_id, &["board-0", "board-1"], &doc));
}

// "Daemon lists the doc's boards active first"
#[test]
fn the_active_board_comes_first_then_the_board_list_order() {
    let daemon = TestDaemon::start();
    let mut app = daemon.connect_app_drained();
    let a = write_doc(&daemon.dir.join("d/a.md"), "a");
    let b = write_doc(&daemon.dir.join("d/b.md"), "b");
    app.create_board("board-1");
    app.create_board("board-2");
    app.open_on("board-1", &a);
    app.open_on("board-2", &a);
    app.open_on("board-1", &b);
    app.open_on("board-0", &b);

    let mut on_active = ask(&daemon.sock, &a);
    let (one, msg) = forwarded(&mut app);
    assert_eq!(msg, to_app(one, &["board-2", "board-1"], &a));
    let mut off_active = ask(&daemon.sock, &b);
    let (two, msg) = forwarded(&mut app);
    assert_eq!(msg, to_app(two, &["board-0", "board-1"], &b));

    app.send(&Msg::CaptureErr { req_id: one, msg: "m".into() });
    app.send(&Msg::CaptureErr { req_id: two, msg: "m".into() });
    assert_eq!((answer(&mut on_active), answer(&mut off_active)), (err("m"), err("m")));
}

// "Path through a symlink finds the doc"
#[test]
fn a_path_through_a_link_names_the_doc_as_it_was_opened() {
    let (daemon, mut app, doc) = with_open_doc();
    let link = daemon.dir.join("link");
    std::os::unix::fs::symlink(daemon.dir.join("d"), &link).unwrap();

    let _cli = ask(&daemon.sock, link.join("doc.html").to_str().unwrap());

    let (req_id, msg) = forwarded(&mut app);
    assert_eq!(msg, to_app(req_id, &["board-0"], &doc));
}

// "App answer reaches the CLI with board id"
#[test]
fn the_cli_gets_the_apps_picture_and_board_with_no_req_id() {
    let (daemon, mut app, doc) = with_open_doc();
    let mut cli = ask(&daemon.sock, &doc);
    let (req_id, _) = forwarded(&mut app);

    app.send(&picture(Some(req_id), b"\x89PNG"));

    assert_eq!(answer(&mut cli), picture(None, b"\x89PNG"));
}

// "Concurrent captures each get their own answer"
#[test]
fn two_captures_answered_in_the_reverse_order_each_get_their_own_picture() {
    let (daemon, mut app, doc) = with_open_doc();
    let mut first = ask(&daemon.sock, &doc);
    let (one, _) = forwarded(&mut app);
    let mut second = ask(&daemon.sock, &doc);
    let (two, _) = forwarded(&mut app);
    assert_ne!(one, two);

    app.send(&picture(Some(two), b"two"));
    app.send(&picture(Some(one), b"one"));

    assert_eq!(answer(&mut first), picture(None, b"one"));
    assert_eq!(answer(&mut second), picture(None, b"two"));
}

// "Late answer is dropped"
#[test]
fn an_answer_with_no_request_is_dropped() {
    let (daemon, mut app, doc) = with_open_doc();

    app.send(&picture(Some(99), b"late"));
    app.send(&Msg::CaptureErr { req_id: 99, msg: "m".into() });

    let mut cli = ask(&daemon.sock, &doc);
    let (req_id, _) = forwarded(&mut app);
    app.send(&picture(Some(req_id), b"now"));
    assert_eq!(answer(&mut cli), picture(None, b"now"), "the daemon goes on serving");
}

// "Answer for a closed CLI is dropped"
#[test]
fn an_answer_for_a_cli_that_went_away_is_dropped() {
    let (daemon, mut app, doc) = with_open_doc();
    let cli = ask(&daemon.sock, &doc);
    let (req_id, _) = forwarded(&mut app);
    drop(cli);

    app.send(&picture(Some(req_id), b"gone"));

    let mut again = ask(&daemon.sock, &doc);
    let (next, _) = forwarded(&mut app);
    app.send(&Msg::CaptureErr { req_id: next, msg: "m".into() });
    assert_eq!(answer(&mut again), err("m"), "the daemon goes on serving");
}

// "Path not open refuses with no file": a file that exists but is open on no board.
#[test]
fn a_file_open_on_no_board_is_not_an_open_doc_and_nothing_is_forwarded() {
    let (daemon, mut app, _) = with_open_doc();
    let other = write_doc(&daemon.dir.join("d/other.html"), "<p>other</p>");

    let mut cli = ask(&daemon.sock, &other);

    assert_eq!(answer(&mut cli), err(&format!("not an open doc: {other}")));
    assert!(none_forwarded(&mut app));
}

// "Relative path from a raw frame is refused"
#[test]
fn a_relative_path_is_refused_and_nothing_is_forwarded() {
    let (daemon, mut app, _) = with_open_doc();

    let mut cli = ask(&daemon.sock, "doc.md");

    assert_eq!(answer(&mut cli), err("path is not absolute: doc.md"));
    assert!(none_forwarded(&mut app));
}

// "Unresolvable path gets the open refusal"
#[test]
fn a_missing_file_gets_the_open_refusal_and_nothing_is_forwarded() {
    let (daemon, mut app, _) = with_open_doc();
    let missing = daemon.dir.join("d/missing.md").display().to_string();

    let mut cli = ask(&daemon.sock, &missing);

    let Msg::Err { msg } = answer(&mut cli) else { panic!("not an err") };
    assert!(msg.starts_with(&format!("cannot open {missing}: ")), "{msg}");
    assert!(none_forwarded(&mut app));
}

// "No app connected refuses capture"
#[test]
fn with_no_app_the_cli_is_refused_at_once() {
    let daemon = TestDaemon::start();
    let doc = write_doc(&daemon.dir.join("d/doc.html"), "<p>doc</p>");
    cli_open(&daemon.sock, &doc);
    let started = Instant::now();

    let mut cli = ask(&daemon.sock, &doc);

    assert_eq!(answer(&mut cli), err("no app connected"));
    assert!(started.elapsed() < Duration::from_secs(1), "answered after {:?}", started.elapsed());
}

// "App going away fails the capture"
#[test]
fn an_app_that_goes_away_ends_the_capture() {
    let (daemon, mut app, doc) = with_open_doc();
    let mut cli = ask(&daemon.sock, &doc);
    forwarded(&mut app);

    drop(app);

    assert_eq!(answer(&mut cli), err("the app went away"));
}

// "App going away fails the capture"
#[test]
fn an_app_that_takes_the_place_of_the_first_ends_its_captures() {
    let (daemon, mut first, doc) = with_open_doc();
    let mut cli = ask(&daemon.sock, &doc);
    forwarded(&mut first);

    let _second = daemon.connect_app_drained();

    assert_eq!(answer(&mut cli), err("the app went away"));
}

// "App error is relayed"
#[test]
fn the_apps_refusal_is_the_clis_err() {
    let (daemon, mut app, doc) = with_open_doc();
    let mut cli = ask(&daemon.sock, &doc);
    let (req_id, _) = forwarded(&mut app);

    app.send(&Msg::CaptureErr { req_id, msg: "m".into() });

    assert_eq!(answer(&mut cli), err("m"));
}

// "Silent app times out at the daemon deadline", at the real 9 s; the late
// answer and the bound set short are in `state/tests/captures.rs`.
#[test]
fn an_app_that_never_answers_is_no_answer_at_the_daemons_wait() {
    let (daemon, mut app, doc) = with_open_doc();
    let started = Instant::now();
    let mut cli = ask(&daemon.sock, &doc);
    let (req_id, _) = forwarded(&mut app);

    assert_eq!(answer(&mut cli), err("the app did not answer"));
    let took = started.elapsed();
    assert!(took >= CAPTURE_DAEMON_WAIT && took < tarmac_protocol::CAPTURE_CLI_WAIT, "answered after {took:?}");

    app.send(&picture(Some(req_id), b"late"));
    let mut again = ask(&daemon.sock, &doc);
    let (next, _) = forwarded(&mut app);
    app.send(&Msg::CaptureErr { req_id: next, msg: "m".into() });
    assert_eq!(answer(&mut again), err("m"), "the daemon goes on serving");
}
