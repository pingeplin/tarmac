// `tarmac secret` (spec 2612.0004) against a daemon double: what the cli
// sends, what the command gets, and the exit codes of env(1).

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use tarmac_protocol::{Msg, SecretValue};

mod common;
use common::{OneAnswer, Report, Step, Streamer, Then, scratch, start, tarmac, untouched};

const NOT_IN_TARMAC: &str = "tarmac: not in a Tarmac terminal\n";

/// `tarmac secret <args>` on `sock`, with only `vars` in its environment.
fn secret(sock: &Path, vars: &[(&str, &str)], args: &[&str]) -> Command {
    let mut cmd = tarmac();
    cmd.env_clear().env("TARMAC_SOCKET", sock).envs(vars.iter().copied()).arg("secret").args(args);
    cmd
}

fn answering(values: &[&[u8]]) -> Streamer {
    Streamer::writing(vec![
        Msg::Ack,
        Msg::SecretOk { values: values.iter().map(|v| SecretValue(v.to_vec())).collect() },
    ])
}

/// A file that the command `touch`es: its absence shows that the command did
/// not run.
fn marker() -> PathBuf {
    scratch().join("ran")
}

fn touching(marker: &Path) -> Vec<String> {
    ["--", "/usr/bin/touch", marker.to_str().unwrap()].map(String::from).to_vec()
}

fn args_of(v: &[String]) -> Vec<&str> {
    v.iter().map(String::as_str).collect()
}

// "Secret run execs with the value"
#[test]
fn secret_run_execs_with_the_value() {
    let daemon = answering(&[b"x"]);
    let vars = [("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f"), ("L", "plain")];

    let child = start(&mut secret(
        &daemon.double.sock,
        &vars,
        &["run", "--", "/bin/sh", "-c", "printf '%s %s' \"$K-$L\" \"$$\""],
    ));
    let pid = child.id();
    let out = child.wait_with_output().unwrap();

    assert_eq!(String::from_utf8_lossy(&out.stderr), "");
    assert_eq!(
        (out.status.code(), String::from_utf8_lossy(&out.stdout).into_owned()),
        (Some(0), format!("x-plain {pid}"))
    );
    assert_eq!(daemon.request().0, Msg::SecretGet { term_id: "t1".into(), refs: vec!["op://v/i/f".into()] });
}

/// The references go in the order of their variables' names, and the values
/// come back in that order.
#[test]
fn each_reference_gets_its_own_value_with_its_exact_bytes() {
    let daemon = answering(&[b"a\nb \n", b"2"]);
    let vars = [("TARMAC_TERM_ID", "t1"), ("B", "op://i2"), ("A", "op://v/i/a")];

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &vars,
        &["run", "--", "/bin/sh", "-c", "printf '[%s][%s]' \"$A\" \"$B\""],
    ));

    assert_eq!((out.code(), out.stdout.as_str()), (Some(0), "[a\nb \n][2]"));
    assert_eq!(
        daemon.request().0,
        Msg::SecretGet { term_id: "t1".into(), refs: vec!["op://v/i/a".into(), "op://i2".into()] }
    );
}

// "Secret run keeps the exit code"
#[test]
fn secret_run_keeps_the_exit_code() {
    let daemon = answering(&[b"x"]);
    let vars = [("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f")];

    let out = Report::of(&mut secret(&daemon.double.sock, &vars, &["run", "--", "/bin/sh", "-c", "exit 3"]));

    assert_eq!(out.code(), Some(3));
}

// "Secret list prints rows"
#[test]
fn secret_list_prints_rows() {
    let rows =
        vec![vec!["i1".into(), "LOGIN".into(), "Mail".into()], vec!["i2".into(), "PASSWORD".into(), "Bank".into()]];
    let daemon = Streamer::writing(vec![Msg::Ack, Msg::SecretListOk { rows }]);

    let out = Report::of(&mut secret(&daemon.double.sock, &[("TARMAC_TERM_ID", "t1")], &["list", "op://v1"]));

    assert_eq!(
        (out.code(), out.stdout.as_str(), out.stderr.as_str()),
        (Some(0), "i1\tLOGIN\tMail\ni2\tPASSWORD\tBank\n", "")
    );
    assert_eq!(daemon.request().0, Msg::SecretList { term_id: "t1".into(), r#ref: Some("op://v1".into()) });
}

#[test]
fn secret_list_with_no_reference_asks_for_the_vaults() {
    let daemon = Streamer::writing(vec![Msg::Ack, Msg::SecretListOk { rows: vec![] }]);

    let out = Report::of(&mut secret(&daemon.double.sock, &[("TARMAC_TERM_ID", "t1")], &["list"]));

    assert_eq!((out.code(), out.stdout.as_str()), (Some(0), ""));
    assert_eq!(daemon.request().0, Msg::SecretList { term_id: "t1".into(), r#ref: None });
}

// "Help and guide name the secret verbs"
#[test]
fn help_and_guide_name_the_secret_verbs() {
    let help = Report::of(tarmac().arg("--help"));
    let guide =
        Report::of(tarmac().env("HOME", scratch()).env_remove("CLAUDE_CONFIG_DIR").current_dir(scratch()).arg("skill"));

    for (what, out) in [("--help", &help), ("skill", &guide)] {
        assert_eq!(out.code(), Some(0), "{what}");
        for verb in ["tarmac secret run", "tarmac secret list"] {
            assert!(out.stdout.contains(verb), "{what} does not name {verb}");
        }
    }
}

// "Older daemon is named"
#[test]
fn older_daemon_is_named() {
    let daemon = Streamer::holding(vec![]);
    let ran = marker();
    let started = Instant::now();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f")],
        &[&["run"][..], &args_of(&touching(&ran))].concat(),
    ));

    assert_eq!(
        (out.code(), out.stderr.as_str()),
        (Some(1), "tarmac: no answer from the daemon in 5 s (an older daemon)\n")
    );
    assert!(started.elapsed() >= Duration::from_secs(5), "gave up after {:?}", started.elapsed());
    assert!(started.elapsed() < Duration::from_secs(10), "waited {:?}", started.elapsed());
    assert!(!ran.exists());
}

// "Silent daemon after ack times out"
#[cfg(debug_assertions)]
#[test]
fn silent_daemon_after_ack_times_out() {
    let daemon = Streamer::holding(vec![Msg::Ack]);
    let ran = marker();
    let started = Instant::now();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f"), ("TARMAC_SECRET_CLI_WAIT_MS", "1500")],
        &[&["run"][..], &args_of(&touching(&ran))].concat(),
    ));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: no answer from the daemon in 1 s\n"));
    assert!(started.elapsed() >= Duration::from_millis(1500), "gave up after {:?}", started.elapsed());
    assert!(started.elapsed() < Duration::from_secs(5), "waited {:?}", started.elapsed());
    assert!(!ran.exists());
}

/// The wait after the first `ack` is one deadline: another `ack` does not
/// start it again.
#[cfg(debug_assertions)]
#[test]
fn a_second_ack_does_not_extend_the_wait() {
    let mut steps = vec![Step::Write(Msg::Ack)];
    for _ in 0..10 {
        steps.extend([Step::Pause(Duration::from_millis(400)), Step::Write(Msg::Ack)]);
    }
    let daemon = Streamer::start(steps, Then::Hold);
    let started = Instant::now();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f"), ("TARMAC_SECRET_CLI_WAIT_MS", "1000")],
        &["run", "--", "/usr/bin/true"],
    ));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: no answer from the daemon in 1 s\n"));
    assert!(started.elapsed() < Duration::from_secs(3), "waited {:?}", started.elapsed());
}

// "Daemon refusal stops the run"
#[test]
fn daemon_refusal_stops_the_run() {
    for frames in [vec![Msg::Err { msg: "m".into() }], vec![Msg::Ack, Msg::Err { msg: "m".into() }]] {
        let daemon = Streamer::writing(frames);
        let ran = marker();

        let out = Report::of(&mut secret(
            &daemon.double.sock,
            &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f")],
            &[&["run"][..], &args_of(&touching(&ran))].concat(),
        ));

        assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: m\n"));
        assert!(!ran.exists());
    }
}

#[test]
fn a_value_count_that_does_not_match_stops_the_run() {
    let daemon = answering(&[b"x", b"y"]);
    let ran = marker();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f")],
        &[&["run"][..], &args_of(&touching(&ran))].concat(),
    ));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: the daemon gave 2 values for 1 reference\n"));
    assert!(!ran.exists());
}

// "Run outside Tarmac is refused"
#[test]
fn run_outside_tarmac_is_refused() {
    let daemon = OneAnswer::acking();
    let ran = marker();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("K", "op://v/i/f")],
        &[&["run"][..], &args_of(&touching(&ran))].concat(),
    ));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), NOT_IN_TARMAC));
    assert!(untouched(&daemon.double));
    assert!(!ran.exists());
}

// "Run with no reference is refused"
#[test]
fn run_with_no_reference_is_refused() {
    let daemon = OneAnswer::acking();
    let ran = marker();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("TARMAC_TERM_ID", "t1"), ("K", "xop://v/i"), ("L", "plain")],
        &[&["run"][..], &args_of(&touching(&ran))].concat(),
    ));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), "tarmac: no op:// reference in the environment\n"));
    assert!(untouched(&daemon.double));
    assert!(!ran.exists());
}

#[track_caller]
fn assert_usage_and_no_request(args: &[&str]) {
    let daemon = OneAnswer::acking();
    let out = Report::of(&mut secret(&daemon.double.sock, &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f")], args));
    assert_eq!(out.code(), Some(2), "{args:?}: {}", out.stderr);
    assert!(out.stderr.starts_with("tarmac: usage: tarmac secret"), "{args:?}: {}", out.stderr);
    assert!(untouched(&daemon.double), "{args:?} sent a request");
}

// "Run with no command is a usage error"
#[test]
fn run_with_no_command_is_a_usage_error() {
    for args in [&["run"][..], &["run", "--"], &["run", "true"]] {
        assert_usage_and_no_request(args);
    }
    let ran = marker();
    assert_usage_and_no_request(&["run", "/usr/bin/touch", ran.to_str().unwrap()]);
    assert!(!ran.exists());
}

// "List with bad arguments is a usage error"
#[test]
fn list_with_bad_arguments_is_a_usage_error() {
    for args in [&["list", "op://a", "op://b"][..], &["list", "-x"], &[], &["get"]] {
        assert_usage_and_no_request(args);
    }
}

// "List outside Tarmac is refused"
#[test]
fn list_outside_tarmac_is_refused() {
    let daemon = OneAnswer::acking();

    let out = Report::of(&mut secret(&daemon.double.sock, &[], &["list"]));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), NOT_IN_TARMAC));
    assert!(untouched(&daemon.double));
}

// "Command not found exits 127"
#[test]
fn command_not_found_exits_127() {
    let daemon = answering(&[b"x"]);
    let vars = [("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f"), ("PATH", "/usr/bin:/bin")];

    let out = Report::of(&mut secret(&daemon.double.sock, &vars, &["run", "--", "tarmac-no-such-command"]));

    assert_eq!(out.code(), Some(127), "{}", out.stderr);
    assert!(out.stderr.starts_with("tarmac: tarmac-no-such-command: "), "{}", out.stderr);
}

// "Command that cannot run exits 126"
#[test]
fn command_that_cannot_run_exits_126() {
    let daemon = answering(&[b"x"]);
    let file = scratch().join("not-executable");
    std::fs::write(&file, "#!/bin/sh\n").unwrap();
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o644)).unwrap();

    let out = Report::of(&mut secret(
        &daemon.double.sock,
        &[("TARMAC_TERM_ID", "t1"), ("K", "op://v/i/f")],
        &["run", "--", file.to_str().unwrap()],
    ));

    assert_eq!(out.code(), Some(126), "{}", out.stderr);
}
