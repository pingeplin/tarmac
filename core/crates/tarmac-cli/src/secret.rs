//! `tarmac secret` (spec 2612.0004): `run` asks the daemon for the values of
//! the secret references in this environment and execs the command with them;
//! `list` prints what a password manager holds, never a value. The daemon
//! checks that this process is in the terminal it names.

use std::ffi::{OsStr, OsString};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::net::UnixStream;
use std::os::unix::process::CommandExt;
use std::process::Command;
use std::time::{Duration, Instant};

use tarmac_protocol::{DAEMON_WAIT, Msg, SECRET_CLI_WAIT, SecretValue, secret_backend_of};

use crate::daemon::{connect_until, late_or_lost, no_answer_older_in, not_answered_in, recv_or, send, time_out_at};

const USAGE: &str = "usage: tarmac secret run -- <command> [<arg>...] | tarmac secret list [op://<vault>[/<item>]]";
const NOT_IN_TARMAC: &str = "not in a Tarmac terminal";
const OTHER_KIND: &str = "the daemon gave an answer of another kind";

pub(crate) fn run(args: &[String]) -> i32 {
    let Some((verb, rest)) = args.split_first() else { return usage() };
    match (verb.as_str(), rest) {
        ("run", [dash, cmd, cmd_args @ ..]) if dash == "--" => run_command(cmd, cmd_args),
        ("list", []) => list(None),
        ("list", [r]) if !r.starts_with('-') => list(Some(r)),
        _ => usage(),
    }
}

fn usage() -> i32 {
    eprintln!("tarmac: {USAGE}");
    2
}

fn failed(why: &str) -> i32 {
    eprintln!("tarmac: {why}");
    1
}

/// D11: the command's own exit code once it runs; 1 before it; 126 when it
/// cannot run and 127 when it is not found, as env(1) does.
fn run_command(cmd: &str, args: &[String]) -> i32 {
    let Some(term_id) = crate::calling_term() else { return failed(NOT_IN_TARMAC) };
    let found = references(std::env::vars_os());
    if found.is_empty() {
        return failed("no op:// reference in the environment");
    }
    let refs = found.iter().map(|(_, r)| r.clone()).collect();
    let vars = match ask(&Msg::SecretGet { term_id, refs }) {
        Ok(Msg::SecretOk { values }) => environment(found, values),
        Ok(_) => Err(OTHER_KIND.into()),
        Err(why) => Err(why),
    };
    match vars {
        Ok(vars) => {
            let error = Command::new(cmd).args(args).envs(vars).exec();
            eprintln!("tarmac: {cmd}: {error}");
            if error.kind() == std::io::ErrorKind::NotFound { 127 } else { 126 }
        }
        Err(why) => failed(&why),
    }
}

fn list(r: Option<&str>) -> i32 {
    let Some(term_id) = crate::calling_term() else { return failed(NOT_IN_TARMAC) };
    match ask(&Msg::SecretList { term_id, r#ref: r.map(str::to_string) }) {
        Ok(Msg::SecretListOk { rows }) => {
            for row in rows {
                println!("{}", row.join("\t"));
            }
            0
        }
        Ok(_) => failed(OTHER_KIND),
        Err(why) => failed(&why),
    }
}

/// Each variable whose value is a secret reference, by the variable's name.
/// The order is the names' so that a request does not depend on the order of
/// the environment.
fn references(vars: impl IntoIterator<Item = (OsString, OsString)>) -> Vec<(OsString, String)> {
    let mut found: Vec<(OsString, String)> = vars
        .into_iter()
        .filter_map(|(name, value)| {
            let value = value.into_string().ok()?;
            secret_backend_of(&value)?;
            Some((name, value))
        })
        .collect();
    found.sort();
    found
}

/// The variables to set: each reference's name with its value.
fn environment(found: Vec<(OsString, String)>, values: Vec<SecretValue>) -> Result<Vec<(OsString, OsString)>, String> {
    if values.len() != found.len() {
        return Err(format!(
            "the daemon gave {} for {}",
            counted(values.len(), "value"),
            counted(found.len(), "reference")
        ));
    }
    found
        .into_iter()
        .zip(values)
        .map(|((name, _), SecretValue(bytes))| {
            if bytes.contains(&0) {
                return Err(format!(
                    "{}: the value has a NUL byte, which no environment variable can hold",
                    name.to_string_lossy()
                ));
            }
            Ok((name, OsStr::from_bytes(&bytes).to_owned()))
        })
        .collect()
}

fn counted(n: usize, noun: &str) -> String {
    format!("{n} {noun}{}", if n == 1 { "" } else { "s" })
}

/// The daemon's answer to `msg`. D18: the daemon sends `ack` at once, so a
/// daemon with no `ack` in `DAEMON_WAIT` predates the verb; after it, the
/// answer comes within `SECRET_CLI_WAIT` (D21). Each wait is a deadline, not a
/// limit on each read. The connection stays open until the answer: by D16 a
/// client that leaves ends its request.
fn ask(msg: &Msg) -> Result<Msg, String> {
    let mut until = Instant::now() + DAEMON_WAIT;
    let mut no_answer = no_answer_older_in(DAEMON_WAIT);
    let mut stream = connect_until(until).map_err(|e| e.worded(&no_answer))?;
    wait_until(&stream, until).map_err(|e| late_or_lost(e, &no_answer))?;
    send(&mut stream, msg, &no_answer)?;
    let mut acked = false;
    loop {
        wait_until(&stream, until).map_err(|e| late_or_lost(e, &no_answer))?;
        match recv_or(&mut stream, |e| late_or_lost(e, &no_answer))? {
            Msg::Ack if !acked => {
                acked = true;
                let wait = cli_wait();
                until = Instant::now() + wait;
                no_answer = not_answered_in(wait);
            }
            Msg::Err { msg } => return Err(msg),
            answer @ (Msg::SecretOk { .. } | Msg::SecretListOk { .. }) => return Ok(answer),
            _ => {}
        }
    }
}

/// `time_out_at`, but a socket that the daemon has closed keeps its last
/// limit: macOS then refuses the option (EINVAL), and what the daemon sent
/// before it closed is still read.
fn wait_until(stream: &UnixStream, until: Instant) -> std::io::Result<()> {
    match time_out_at(stream, until) {
        Err(e) if e.kind() == std::io::ErrorKind::InvalidInput => Ok(()),
        other => other,
    }
}

/// `SECRET_CLI_WAIT`, or in a debug build `TARMAC_SECRET_CLI_WAIT_MS` when set:
/// a test seam, as the daemon's `TARMAC_SECRET_OP_WAIT_MS`.
fn cli_wait() -> Duration {
    #[cfg(debug_assertions)]
    if let Some(ms) = crate::env_override("TARMAC_SECRET_CLI_WAIT_MS").and_then(|v| v.to_str()?.parse().ok()) {
        return Duration::from_millis(ms);
    }
    SECRET_CLI_WAIT
}

#[cfg(test)]
mod tests {
    use super::*;

    fn vars(pairs: &[(&str, &str)]) -> Vec<(OsString, OsString)> {
        pairs.iter().map(|(k, v)| (k.into(), v.into())).collect()
    }

    // "Other env values are untouched"
    #[test]
    fn other_env_values_are_untouched() {
        let found =
            references(vars(&[("Z", "op://v/i"), ("B", "plain"), ("C", "xop://v/i"), ("A", "op://i2"), ("D", "")]));
        assert_eq!(found, [("A".into(), "op://i2".to_string()), ("Z".into(), "op://v/i".to_string())]);
    }

    #[test]
    fn a_value_that_is_not_utf8_is_no_reference() {
        let value = OsStr::from_bytes(b"op://v/\xff").to_owned();
        assert_eq!(references([("A".into(), value)]), []);
    }

    #[test]
    fn each_name_gets_its_value() {
        let found = references(vars(&[("A", "op://a"), ("B", "op://b")]));
        let got = environment(found, vec![SecretValue(b"1".to_vec()), SecretValue(b"\xff".to_vec())]);
        assert_eq!(got, Ok(vec![("A".into(), "1".into()), ("B".into(), OsStr::from_bytes(b"\xff").to_owned())]));
    }

    #[test]
    fn a_value_with_a_nul_byte_is_refused() {
        let got = environment(references(vars(&[("K", "op://a")])), vec![SecretValue(b"a\0b".to_vec())]);
        assert_eq!(got, Err("K: the value has a NUL byte, which no environment variable can hold".into()));
    }

    #[test]
    fn the_cli_waits_100_s_for_the_answer() {
        assert_eq!(cli_wait(), Duration::from_secs(100));
    }

    #[test]
    fn a_count_that_does_not_match_is_refused() {
        let got = environment(references(vars(&[("A", "op://a"), ("B", "op://b")])), vec![SecretValue(b"1".to_vec())]);
        assert_eq!(got, Err("the daemon gave 1 value for 2 references".into()));
    }
}
