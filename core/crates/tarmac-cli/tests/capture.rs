// `tarmac capture` (spec 2612.0002) against a daemon double: what the cli
// sends, writes, prints and exits with.

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::Instant;

use tarmac_protocol::{self as proto, CAPTURE_CLI_WAIT, Msg};

mod common;
use common::{Answer, OneAnswer, Report, no_daemon_line, scratch, tarmac, tarmac_at, untouched};

const USAGE: &str = "tarmac: usage: tarmac capture <path> [-o <file>]\n";
const PNG: &[u8] = b"\x89PNG\r\n\x1a\nB";

fn picture(animating: bool) -> Msg {
    Msg::CaptureOk {
        req_id: None,
        board_id: "board-1".into(),
        png: PNG.to_vec(),
        width: 1196,
        height: 736,
        scale: 2,
        animating,
    }
}

fn answering(animating: bool) -> OneAnswer {
    OneAnswer::start(Answer::Reply(picture(animating)))
}

fn refusing(msg: &str) -> OneAnswer {
    OneAnswer::start(Answer::Reply(Msg::Err { msg: msg.into() }))
}

/// A real folder `/…/w`, as the cli reads its own: resolved.
fn folder() -> PathBuf {
    let dir = scratch().join("w");
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::canonicalize(dir).unwrap()
}

/// `tarmac capture <args>` run in `cwd`.
fn run_in(sock: &Path, cwd: &Path, args: &[&str]) -> Report {
    Report::of(tarmac_at(sock).current_dir(cwd).arg("capture").args(args))
}

fn sent(daemon: &OneAnswer) -> Msg {
    proto::decode(&daemon.sent()).unwrap()
}

fn capture(path: &Path) -> Msg {
    Msg::Capture { req_id: None, board_ids: None, path: path.to_str().unwrap().into(), budget_ms: None }
}

fn line(file: &Path, animating: bool) -> String {
    format!(
        "{{\"file\":\"{}\",\"board\":\"board-1\",\"width\":1196,\"height\":736,\"scale\":2,\"animating\":{animating}}}\n",
        file.display()
    )
}

/// The names in `dir`, sorted.
fn names(dir: &Path) -> Vec<String> {
    let mut names: Vec<String> =
        std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
    names.sort();
    names
}

// "CLI writes the PNG and prints one line"
#[test]
fn the_png_is_written_beside_the_cli_and_one_json_line_is_printed() {
    let daemon = answering(false);
    let w = folder();

    let out = run_in(&daemon.double.sock, &w, &["doc.html"]);

    let file = w.join("doc.html.png");
    assert_eq!((out.code(), out.stdout, out.stderr.as_str()), (Some(0), line(&file, false), ""));
    assert_eq!(sent(&daemon), capture(&w.join("doc.html")));
    assert_eq!(std::fs::read(&file).unwrap(), PNG);
    assert_eq!(names(&w), ["doc.html.png"]);
}

// "Default file takes the doc's name only"
#[test]
fn the_default_file_takes_the_docs_name_only() {
    let daemon = answering(false);
    let w = folder();

    let out = run_in(&daemon.double.sock, &w, &["sub/doc.md"]);

    assert_eq!(out.code(), Some(0), "{}", out.stderr);
    assert_eq!(std::fs::read(w.join("doc.md.png")).unwrap(), PNG);
    assert!(!w.join("sub").exists());
}

// "Output flag names the file"
#[test]
fn the_output_flag_names_the_file_and_nothing_else_is_left_beside_it() {
    let daemon = answering(false);
    let w = folder();
    std::fs::create_dir(w.join("out")).unwrap();

    let out = run_in(&daemon.double.sock, &w, &["doc.html", "-o", "out/x.png"]);

    let file = w.join("out/x.png");
    assert_eq!((out.code(), out.stdout), (Some(0), line(&file, false)));
    assert_eq!(std::fs::read(&file).unwrap(), PNG);
    assert_eq!(names(&w.join("out")), ["x.png"]);
}

// "Output flag names the file"
#[test]
fn an_output_file_that_exists_is_replaced() {
    let daemon = answering(false);
    let w = folder();
    std::fs::write(w.join("x.png"), b"old").unwrap();

    let out = run_in(&daemon.double.sock, &w, &["-o", "x.png", "doc.html"]);

    assert_eq!(out.code(), Some(0), "{}", out.stderr);
    assert_eq!(std::fs::read(w.join("x.png")).unwrap(), PNG);
    assert_eq!(names(&w), ["x.png"]);
}

// "CLI reports animating from the answer"
#[test]
fn the_line_carries_animating_as_the_app_answered() {
    for animating in [true, false] {
        let daemon = answering(animating);
        let w = folder();

        let out = run_in(&daemon.double.sock, &w, &["doc.html"]);

        assert_eq!((out.code(), out.stdout), (Some(0), line(&w.join("doc.html.png"), animating)));
        assert_eq!(std::fs::read(w.join("doc.html.png")).unwrap(), PNG);
    }
}

// "Relative path is made absolute as given"
#[test]
fn a_relative_path_is_sent_absolute_with_its_dot_dot_and_unread() {
    let daemon = refusing("not an open doc: x");
    let w = folder();

    let out = run_in(&daemon.double.sock, &w, &["sub/../doc.md"]);

    assert_eq!(sent(&daemon), capture(&w.join("sub/../doc.md")));
    assert_eq!(out.code(), Some(1));
}

// "Path not open refuses with no file"
#[test]
fn the_daemons_refusal_is_printed_and_no_file_is_written() {
    let w = folder();
    let doc = w.join("doc.md");
    let daemon = refusing(&format!("not an open doc: {}", doc.display()));

    let out = run_in(&daemon.double.sock, &w, &["doc.md"]);

    assert_eq!(
        (out.code(), out.stdout.as_str(), out.stderr),
        (Some(1), "", format!("tarmac: not an open doc: {}\n", doc.display()))
    );
    assert!(names(&w).is_empty());
}

// "Failed write leaves no file": a refusal leaves the target as it was.
#[test]
fn a_refusal_leaves_an_existing_target_as_it_was() {
    let daemon = refusing("m");
    let w = folder();
    std::fs::write(w.join("x.png"), b"old").unwrap();

    let out = run_in(&daemon.double.sock, &w, &["doc.html", "-o", "x.png"]);

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: m\n"));
    assert_eq!(std::fs::read(w.join("x.png")).unwrap(), b"old");
    assert_eq!(names(&w), ["x.png"]);
}

// "Failed write leaves no file"
#[test]
fn a_folder_that_cannot_be_written_is_refused_and_holds_nothing() {
    let daemon = answering(false);
    let w = folder();
    let locked = w.join("locked");
    std::fs::create_dir(&locked).unwrap();
    std::fs::set_permissions(&locked, std::fs::Permissions::from_mode(0o555)).unwrap();

    let out = run_in(&daemon.double.sock, &w, &["doc.html", "-o", "locked/x.png"]);

    std::fs::set_permissions(&locked, std::fs::Permissions::from_mode(0o755)).unwrap();
    let file = locked.join("x.png");
    assert_eq!(out.code(), Some(1));
    assert!(out.one_stderr_line().starts_with(&format!("tarmac: cannot write {}: ", file.display())), "{}", out.stderr);
    assert!(names(&locked).is_empty());
}

// "Failed write leaves no file": the temporary file is written, and the rename onto a folder fails.
#[test]
fn a_rename_that_fails_leaves_no_temporary_file() {
    let daemon = answering(false);
    let w = folder();
    std::fs::create_dir_all(w.join("x.png/inside")).unwrap();

    let out = run_in(&daemon.double.sock, &w, &["doc.html", "-o", "x.png"]);

    assert_eq!(out.code(), Some(1));
    assert!(
        out.one_stderr_line().starts_with(&format!("tarmac: cannot write {}: ", w.join("x.png").display())),
        "{}",
        out.stderr
    );
    assert_eq!(names(&w), ["x.png"]);
    assert_eq!(names(&w.join("x.png")), ["inside"]);
}

// "Silent daemon makes the CLI time out"
#[test]
fn a_daemon_that_never_answers_is_the_no_answer_line_after_10_s() {
    let daemon = OneAnswer::start(Answer::Silence);
    let w = folder();
    let started = Instant::now();

    let out = run_in(&daemon.double.sock, &w, &["doc.md"]);

    assert_eq!(
        (out.code(), out.stderr.as_str()),
        (Some(1), "tarmac: no answer from the daemon in 10 s (an older daemon)\n")
    );
    assert!(started.elapsed() >= CAPTURE_CLI_WAIT, "gave up after {:?}", started.elapsed());
    assert!(names(&w).is_empty());
}

// "No daemon refuses capture"
#[test]
fn no_daemon_is_the_no_daemon_line_and_no_file() {
    let sock = scratch().join("absent.sock");
    let w = folder();

    let out = run_in(&sock, &w, &["doc.md"]);

    assert_eq!((out.code(), out.stderr), (Some(1), no_daemon_line(&sock)));
    assert!(names(&w).is_empty());
}

// "Wrong usage exits with the usage line"
#[test]
fn a_usage_error_exits_2_and_does_not_connect() {
    for args in [
        &[][..],
        &["a.md", "b.md"],
        &["a.md", "-o"],
        &["-o", "x.png"],
        &["a.md", "--frob"],
        &["--frob"],
        &["a.md", "-o", "x.png", "-o", "y.png"],
    ] {
        let daemon = answering(false);

        let out = Report::of(tarmac_at(&daemon.double.sock).arg("capture").args(args));

        assert_eq!((out.code(), out.stderr.as_str()), (Some(2), USAGE), "{args:?}");
        assert!(untouched(&daemon.double), "{args:?}");
    }
}

/// `tarmac capture <args>` in a folder removed after the shell entered it.
fn in_a_removed_folder(sock: &Path, args: &str) -> Report {
    let gone = scratch().join("gone");
    std::fs::create_dir_all(&gone).unwrap();
    let script = format!("cd \"$1\" && rmdir \"$1\" && exec \"$2\" capture {args}");
    Report::of(
        Command::new("/bin/sh")
            .args(["-c", &script, "sh", gone.to_str().unwrap(), env!("CARGO_BIN_EXE_tarmac")])
            .env("TARMAC_SOCKET", sock),
    )
}

// "Removed current directory stops the CLI"
#[test]
fn with_no_readable_folder_a_relative_path_or_output_stops_the_cli_before_it_connects() {
    let out_dir = scratch();
    let absolute_out = out_dir.join("x.png");
    for (args, path) in [
        (format!("doc.md -o {}", absolute_out.display()), "doc.md"),
        ("/abs/doc.md -o x.png".to_string(), "/abs/doc.md"),
        ("/abs/doc.md".to_string(), "/abs/doc.md"),
    ] {
        let daemon = answering(false);

        let out = in_a_removed_folder(&daemon.double.sock, &args);

        assert_eq!(out.code(), Some(1), "{args}");
        assert!(out.one_stderr_line().starts_with(&format!("tarmac: cannot capture {path}: ")), "{}", out.stderr);
        assert!(untouched(&daemon.double), "{args}");
    }
    assert!(names(&out_dir).is_empty());
}

// "Removed current directory stops the CLI": absolute paths need no folder.
#[test]
fn absolute_paths_need_no_readable_folder() {
    let daemon = answering(false);
    let out_dir = scratch();
    let file = out_dir.join("x.png");

    let out = in_a_removed_folder(&daemon.double.sock, &format!("/abs/doc.md -o {}", file.display()));

    assert_eq!((out.code(), out.stdout), (Some(0), line(&file, false)));
    assert_eq!(std::fs::read(&file).unwrap(), PNG);
}

#[test]
fn the_usage_line_is_in_the_help() {
    let out = Report::of(tarmac().arg("--help"));

    assert!(out.stdout.contains("tarmac capture <path> [-o <file>]"), "{}", out.stdout);
}

// "Removed current directory stops the CLI": the same refusal for a path with no file name to take, and no `-o`.
#[test]
fn a_path_with_no_file_name_needs_an_output_file() {
    let daemon = answering(false);

    let out = run_in(&daemon.double.sock, &folder(), &["/"]);

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: cannot capture /: no file name\n"));
    assert!(untouched(&daemon.double));
}
