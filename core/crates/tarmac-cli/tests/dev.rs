// `tarmac dev` (spec 2609.0015) against a fake app endpoint: a scratch unix
// socket that speaks the dev framing and replies exactly what each test
// prescribes. The CLI's whole contract here is argv in, one frame out, one frame
// back, `body` printed verbatim, exit code from `ok` — none of which needs a real
// app, and several of which a real app reaches only rarely (a body that is not
// JSON, a reply that takes 5.5 s, silence).

use std::path::PathBuf;
use std::time::{Duration, Instant};

use tarmac_protocol::dev;

mod common;
use common::{Double, Report, scratch, tarmac};

enum Reply {
    Now(dev::DevReply),
    /// Read the request, wait, then reply — the only way to exercise the CLI's
    /// read deadline from the slow-but-healthy side.
    After(Duration, dev::DevReply),
    /// Read the request and never reply. Outlives any deadline under test.
    Silence,
}

struct Fake(Double);

impl Fake {
    fn start(reply: Reply) -> Self {
        Fake(Double::start("tarmac-dev.sock", move |peer| {
            peer.read();
            let reply = match reply {
                Reply::Silence => return peer.hold(),
                Reply::After(d, reply) => {
                    peer.pause(d);
                    reply
                }
                Reply::Now(reply) => reply,
            };
            if peer.write(&dev::encode_reply(&reply).unwrap()) {
                peer.drain_bytes();
            }
        }))
    }

    fn run(&self, args: &[&str]) -> Report {
        Report::of(tarmac().env("TARMAC_DEV_SOCKET", &self.0.sock).arg("dev").args(args))
    }
}

fn ok_reply(body: &str) -> dev::DevReply {
    dev::DevReply { ok: true, body: body.into() }
}

/// "Ok reply prints body and exits 0" — a successful reply: exit 0, body on stdout with exactly one newline,
/// stderr empty.
#[test]
fn a_successful_reply_goes_to_stdout_and_exits_zero() {
    let fake = Fake::start(Reply::Now(ok_reply("{\"v\":1}")));
    let out = fake.run(&["snapshot"]);
    assert_eq!(out.code(), Some(0));
    assert_eq!(out.stdout, "{\"v\":1}\n");
    assert_eq!(out.stderr, "");
}

/// "Failed reply goes to stderr and exits 1" — a failing reply: exit 1, body on STDERR, stdout untouched, so
/// `tarmac dev snapshot | jq` is never fed an error object.
#[test]
fn a_failing_reply_goes_to_stderr_and_exits_one() {
    let body = "{\"error\":\"no_such_card\",\"card\":\"t-9\"}";
    let fake = Fake::start(Reply::Now(dev::DevReply { ok: false, body: body.into() }));
    let out = fake.run(&["focus", "t-9"]);
    assert_eq!(out.code(), Some(1));
    assert_eq!(out.stdout, "");
    assert_eq!(out.stderr, format!("{body}\n"));
}

/// "Non-JSON body prints verbatim" — `body` is opaque. A body that is not JSON prints verbatim and the exit
/// code still follows `ok`; the CLI never parses it.
#[test]
fn the_body_is_never_parsed() {
    let fake = Fake::start(Reply::Now(ok_reply("not json at all")));
    let out = fake.run(&["snapshot"]);
    assert_eq!(out.code(), Some(0));
    assert_eq!(out.stdout, "not json at all\n");

    let fake = Fake::start(Reply::Now(dev::DevReply { ok: false, body: "also not json".into() }));
    let out = fake.run(&["snapshot"]);
    assert_eq!(out.code(), Some(1));
    assert_eq!(out.stderr, "also not json\n");
}

/// "Missing listener gives one-line error" — no listener: exit 1 and ONE line of plain text naming the path. This is
/// the CLI's own error, not the app's, so it is not JSON.
#[test]
fn no_listener_is_a_clear_one_line_error() {
    let dir = scratch();
    let sock = dir.join("absent.sock");
    let out = Report::of(tarmac().env("TARMAC_DEV_SOCKET", &sock).args(["dev", "snapshot"]));
    assert_eq!(out.code(), Some(1));
    let err = out.one_stderr_line();
    assert!(err.contains(sock.to_str().unwrap()), "error does not name the path: {err}");
    assert!(!err.contains('{'), "CLI-side errors are plain text, got: {err}");
}

/// "Focus verb sends only one frame" — exactly one frame leaves the CLI, and it is the request.
#[test]
fn exactly_one_request_frame_is_sent() {
    let fake = Fake::start(Reply::Now(ok_reply("{}")));
    let out = fake.run(&["focus", "t-1"]);
    assert_eq!(out.code(), Some(0));
    let frames = fake.0.frames();
    assert_eq!(frames.len(), 1, "expected exactly one frame, got {}", frames.len());
    assert_eq!(dev::decode_request(&frames[0]).unwrap(), dev::DevRequest::Focus { card: Some("t-1".into()) },);
}

/// A leftward pan starts with `-`: the real binary must send it as travel, not
/// read it as a flag.
#[test]
fn a_negative_pan_is_sent_as_travel() {
    let fake = Fake::start(Reply::Now(ok_reply("{}")));
    let out = fake.run(&["pan", "-120", "40.5"]);
    assert_eq!(out.code(), Some(0), "stderr: {}", out.stderr);
    let frames = fake.0.frames();
    assert_eq!(frames.len(), 1);
    assert_eq!(dev::decode_request(&frames[0]).unwrap(), dev::DevRequest::Pan { dx: -120.0, dy: 40.5 });
}

/// "Overlong socket path exits 1" — an over-long socket path is refused before anything is dialled.
#[test]
fn an_over_long_socket_path_is_refused_before_dialling() {
    let fake = Fake::start(Reply::Now(ok_reply("{}")));
    let long = PathBuf::from(format!("/tmp/{}.sock", "x".repeat(110)));
    assert!(long.as_os_str().len() >= 104);
    let out = Report::of(tarmac().env("TARMAC_DEV_SOCKET", &long).args(["dev", "snapshot"]));
    assert_eq!(out.code(), Some(1));
    assert!(out.stderr.contains("104"));
    // The fake at the short path was never dialled.
    assert!(fake.0.received.lock().unwrap().is_empty());
}

/// A usage error is the CLI's own: exit 2 like `skill` and `--version`, the reason
/// and the usage text on stderr, and nothing dialled.
#[test]
fn a_usage_error_exits_two_before_dialling() {
    let fake = Fake::start(Reply::Now(ok_reply("{}")));
    for (args, reason) in [
        (&["teleport"][..], "tarmac dev: unknown verb 'teleport'"),
        (&["zoom"][..], "tarmac dev zoom: expected exactly one argument"),
        (&["pan", "1"][..], "tarmac dev pan: expected exactly two arguments, <dx> <dy>"),
        (&["click"][..], "tarmac dev click: expected <card>|restore_card <control>"),
        (&["click", "t-1"][..], "tarmac dev click: expected <card>|restore_card <control>"),
        (&["click", "t-1", "resume", "extra"][..], "tarmac dev click: expected <card>|restore_card <control>"),
    ] {
        let out = fake.run(args);
        assert_eq!(out.code(), Some(2), "{args:?}");
        assert_eq!(out.stdout, "", "{args:?}");
        assert!(out.stderr.starts_with(&format!("{reason}\n")), "{args:?}: {}", out.stderr);
        assert!(out.stderr.contains("tarmac dev snapshot"), "{args:?} prints no usage: {}", out.stderr);
    }
    // Not `frames()`: it joins a server thread that is still in `accept`.
    assert!(fake.0.received.lock().unwrap().is_empty());
}

/// "Round trip read deadline adds 3000 ms" (b) — the load-bearing half. The CLI's read deadline is the app's budget
/// plus 3 s, so a healthy app that takes 5.5 s to answer `--timeout 10000` is
/// still heard. An implementation that reuses the handshake path's fixed 5 s
/// passes "Round trip read deadline adds 3000 ms" (a) and fails here.
#[test]
fn a_slow_but_healthy_app_is_still_heard() {
    let fake = Fake::start(Reply::After(Duration::from_millis(5_500), ok_reply("{\"v\":1}")));
    let out = fake.run(&["snapshot", "--timeout", "10000"]);
    assert_eq!(out.code(), Some(0), "stderr: {}", out.stderr);
    assert_eq!(out.stdout, "{\"v\":1}\n");
}

/// "Round trip read deadline adds 3000 ms" (b) — and the deadline really is a deadline. With `--timeout 100` the CLI
/// gives up at 3.1 s; the 4 s bound is deliberately below a hard-coded 5 s
/// timeout's return, which "under 5 s" would sit exactly on.
#[test]
fn a_silent_app_is_given_up_on_within_the_deadline() {
    let fake = Fake::start(Reply::Silence);
    let started = Instant::now();
    let out = fake.run(&["snapshot", "--timeout", "100"]);
    let elapsed = started.elapsed();
    assert_eq!(out.code(), Some(1));
    assert!(elapsed < Duration::from_secs(4), "took {elapsed:?}");
    let err = out.one_stderr_line();
    assert!(!err.contains('{'), "CLI-side errors are plain text, got: {err}");
}

/// "Help documents the dev family" — `--help` documents the family, the dev-build gate, and the notes that are
/// otherwise folklore. This suite only ever runs in a debug build, which is the
/// build that should document it; that a RELEASE `--help` says nothing about `dev`
/// is Q1's to observe, and it does.
///
/// The needle list is also what discharges the DOCS half of "Contextmenu plans mousemove then contextmenu" and "Kitty flag 8 types as key event".
/// Each of those scenarios asks for a statement in the help text as well as a
/// plan — what `contextmenu` leaves behind, and what
/// kitty flag 8 does to `type` — and a kit test cannot see whether the statement
/// was ever written. Without these rows the whole block could be deleted and
/// `make test` would stay green.
#[test]
fn help_documents_the_dev_family_and_its_limits() {
    let out = Report::of(tarmac().arg("--help"));
    assert!(out.status.success());
    let text = &out.stdout;
    for needle in [
        "tarmac dev snapshot",
        "tarmac dev zoom",
        "tarmac dev focus",
        "tarmac dev board <board-id>|--new",
        "tarmac dev click <card>|restore_card <control>",
        "dev builds only",
        "TARMAC_DEV_SOCKET",
        "⌘C",
        "Edit-menu",
        "bare printable",
        "mouse reporting",
        // "Contextmenu plans mousemove then contextmenu": what the right-click leaves behind.
        "contextmenu",
        "helper textarea",
        // "Kitty flag 8 types as key event": the kitty flag 8 consequence for `type`.
        "kitty flag",
        "mode: key",
    ] {
        assert!(text.contains(needle), "--help does not mention {needle:?}");
    }
}

/// A quote escaped twice in the source reaches the terminal as `\"`, and the
/// usage lines then no longer match what a caller has to type.
#[test]
fn help_prints_its_quotes_without_a_backslash() {
    let out = Report::of(tarmac().arg("--help"));
    let text = &out.stdout;
    assert!(!text.contains("\\\""), "--help prints a backslash before a quote");
    for needle in [
        "tarmac dev type <card> \"<text>\"",
        "tarmac dev key <card> \"<combo>\"",
        "\"driver unavailable in release builds\"",
    ] {
        assert!(text.contains(needle), "--help does not print {needle:?}");
    }
}
