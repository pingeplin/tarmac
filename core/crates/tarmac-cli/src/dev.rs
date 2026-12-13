//! `tarmac dev <verb>` — the in-app QA driver's CLI half.
//!
//! One frame out, one frame back, print `body`, exit. The CLI never parses
//! `body`: the app owns what a verb means, this file only argv and exit codes.
//! The module exists in debug builds only (gated in `main.rs`), so nothing in
//! here re-checks that.

use std::io::Write;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::Duration;

use proto::dev::{AGE_MS_MAX, BUSY_MS_MAX, DevRequest, HOLD_MS_MAX, REPEATS_MAX, decode_reply, encode_request};
use tarmac_protocol::{self as proto, frame};

use crate::{Env, current_channel, home_or_root, process_env};

/// The app's own budget, plus 3 s of slack. The three deadlines nest — the
/// frontend's `--until` poll (or `press --busy`'s freeze) ends at `timeout_ms`,
/// the backend at `+2000`, the CLI at `+3000` — so the innermost one fires and
/// an expired wait is reported by the side that observed it. A fixed 5 s would
/// make `--timeout 10000` die client-side and blame a healthy app.
pub(crate) fn read_deadline_ms(timeout_ms: Option<u32>) -> u64 {
    u64::from(timeout_ms.unwrap_or(0)) + 3_000
}

/// Every form of the family, written once: `FORMS` for `--help`, and `USAGE`
/// for a usage error.
macro_rules! forms {
    ($first:literal $(, $rest:literal)* $(,)?) => {
        pub(crate) const FORMS: &[&str] = &[$first $(, $rest)*];
        const USAGE: &str = concat!("usage: ", $first $(, "\n       ", $rest)*);
    };
}

forms![
    "tarmac dev snapshot [--until <expr>] [--timeout <ms>]",
    "tarmac dev zoom <z>",
    "tarmac dev pan <dx> <dy>",
    "tarmac dev resize <card> <w>x<h> [--handle <handle>]",
    "tarmac dev focus <card>|board",
    "tarmac dev type <card> \"<text>\"",
    "tarmac dev key <card> \"<combo>\"",
    "tarmac dev board <board-id>|--new",
    "tarmac dev click <card>|restore_card <control>",
    "tarmac dev press <combo> [--hold <ms>] [--age <ms>] [--busy <ms>] [--repeat <n>]",
];

/// The names `--handle` takes; the app maps each to a card handle.
const RESIZE_HANDLES: [&str; 8] =
    ["top-left", "top", "top-right", "right", "bottom-right", "bottom", "bottom-left", "left"];

fn usage<T>(what: &str) -> Result<T, String> {
    Err(format!("{what}\n{USAGE}"))
}

/// Parse everything after `dev`. `Err` is a usage error (exit 2) that names
/// `tarmac dev` via `USAGE`.
pub(crate) fn parse_verb(args: &[String]) -> Result<DevRequest, String> {
    let Some(verb) = args.first().map(String::as_str) else {
        return usage("tarmac dev: no verb");
    };
    let rest = &args[1..];
    match verb {
        "snapshot" => parse_snapshot(rest),
        "zoom" => match rest {
            [z] => match z.parse::<f64>() {
                // No range check: the board clamps and the reply reports what it
                // settled on; a second definition of the limits could only drift.
                Ok(z) if z.is_finite() => Ok(DevRequest::Zoom { z }),
                _ => usage(&format!("tarmac dev zoom: not a number: {z}")),
            },
            _ => usage("tarmac dev zoom: expected exactly one argument"),
        },
        "pan" => match rest {
            [dx, dy] => match (dx.parse::<f64>(), dy.parse::<f64>()) {
                (Ok(dx), Ok(dy)) if dx.is_finite() && dy.is_finite() => Ok(DevRequest::Pan { dx, dy }),
                _ => usage(&format!("tarmac dev pan: not a finite number: {dx} {dy}")),
            },
            _ => usage("tarmac dev pan: expected exactly two arguments, <dx> <dy>"),
        },
        "focus" => match rest {
            [target] if target == "board" => Ok(DevRequest::Focus { card: None }),
            [card] => Ok(DevRequest::Focus { card: Some(card.clone()) }),
            _ => usage("tarmac dev focus: expected <card> or board"),
        },
        "resize" => {
            let handle = match rest.get(2..) {
                Some([]) => None,
                Some([flag, name]) if flag == "--handle" && RESIZE_HANDLES.contains(&name.as_str()) => {
                    Some(name.clone())
                }
                _ => return usage("tarmac dev resize: expected <card> <w>x<h> [--handle <handle>]"),
            };
            let (w, h) = parse_size(&rest[1])?;
            Ok(DevRequest::Resize { card: rest[0].clone(), w, h, handle })
        }
        "type" => match rest {
            [card, text] => Ok(DevRequest::Type { card: card.clone(), text: text.clone() }),
            _ => usage("tarmac dev type: expected <card> <text>"),
        },
        "key" => match rest {
            [card, combo] => Ok(DevRequest::Key { card: card.clone(), combo: combo.clone() }),
            _ => usage("tarmac dev key: expected <card> <combo>"),
        },
        "board" => match rest {
            [flag] if flag == "--new" => Ok(DevRequest::Board { board_id: None }),
            [id] if !id.is_empty() && !id.starts_with("--") => Ok(DevRequest::Board { board_id: Some(id.clone()) }),
            _ => usage("tarmac dev board: expected <board-id> or --new"),
        },
        "click" => match rest {
            [target, control] => Ok(DevRequest::Click {
                card: (target != "restore_card").then(|| target.clone()),
                control: control.clone(),
            }),
            _ => usage("tarmac dev click: expected <card>|restore_card <control>"),
        },
        "press" => parse_press(rest),
        other => usage(&format!("tarmac dev: unknown verb '{other}'")),
    }
}

const DEFAULT_TIMEOUT_MS: u32 = 5_000;

fn parse_snapshot(mut rest: &[String]) -> Result<DevRequest, String> {
    let mut until = None;
    let mut timeout_ms = DEFAULT_TIMEOUT_MS;
    while let Some(flag) = rest.first().map(String::as_str) {
        let Some(value) = rest.get(1) else {
            return usage(&format!("tarmac dev snapshot: {flag} needs a value"));
        };
        match flag {
            "--until" => until = Some(value.clone()),
            // 0 is valid: evaluate once, and the app answers `timeout` unless the
            // expression already holds.
            "--timeout" => match value.parse::<u32>() {
                Ok(ms) => timeout_ms = ms,
                Err(_) => {
                    return usage(&format!("tarmac dev snapshot: --timeout is not a number: {value}"));
                }
            },
            other => return usage(&format!("tarmac dev snapshot: unknown flag {other}")),
        }
        rest = &rest[2..];
    }
    Ok(DevRequest::Snapshot { until, timeout_ms: Some(timeout_ms) })
}

/// The combo is not checked (the app parses it, as for `key`); the flags are
/// range-checked here so a typo fails before anything is posted. `--busy` with
/// `--age` is refused in either order, even at `--age 0`: their sum could cross
/// the freshness bound and really quit.
fn parse_press(rest: &[String]) -> Result<DevRequest, String> {
    let Some(combo) = rest.first() else {
        return usage("tarmac dev press: expected <combo>");
    };
    if combo.starts_with("--") {
        return usage(&format!("tarmac dev press: expected <combo> before {combo}"));
    }
    let mut hold_ms = None;
    let mut age_ms = None;
    let mut busy_ms = None;
    let mut repeats = None;
    let mut rest = &rest[1..];
    while let Some(flag) = rest.first().map(String::as_str) {
        let (slot, lo, hi) = match flag {
            "--hold" => (&mut hold_ms, 1, HOLD_MS_MAX),
            "--age" => (&mut age_ms, 0, AGE_MS_MAX),
            "--busy" => (&mut busy_ms, 1, BUSY_MS_MAX),
            "--repeat" => (&mut repeats, 1, REPEATS_MAX),
            other if other.starts_with("--") => {
                return usage(&format!("tarmac dev press: unknown flag {other}"));
            }
            other => return usage(&format!("tarmac dev press: unexpected argument {other}")),
        };
        if slot.is_some() {
            return usage(&format!("tarmac dev press: {flag} given twice"));
        }
        let Some(value) = rest.get(1) else {
            return usage(&format!("tarmac dev press: {flag} needs a value"));
        };
        match value.parse::<u32>() {
            Ok(ms) if (lo..=hi).contains(&ms) => *slot = Some(ms),
            _ => return usage(&format!("tarmac dev press: {flag} must be {lo}..={hi}, got {value}")),
        }
        rest = &rest[2..];
    }
    if busy_ms.is_some() && age_ms.is_some() {
        return usage("tarmac dev press: --busy cannot be combined with --age");
    }
    // The freeze would hold the repeats and the keyUp back and post them together.
    if busy_ms.is_some() && repeats.is_some() {
        return usage("tarmac dev press: --busy cannot be combined with --repeat");
    }
    Ok(DevRequest::Press { combo: combo.clone(), hold_ms, age_ms, busy_ms, repeats })
}

/// `<w>x<h>` in board units. One spelling only, so a typo fails loudly instead
/// of resizing to something else.
fn parse_size(size: &str) -> Result<(f64, f64), String> {
    let bad = || format!("tarmac dev resize: expected <w>x<h> in board units, got {size:?}");
    let Some((w, h)) = size.split_once('x') else {
        return usage(&bad());
    };
    match (w.parse::<f64>(), h.parse::<f64>()) {
        (Ok(w), Ok(h)) if w.is_finite() && h.is_finite() => Ok((w, h)),
        _ => usage(&bad()),
    }
}

pub(crate) fn dev_socket_path() -> PathBuf {
    dev_socket_path_from(&process_env, current_channel())
}

fn dev_socket_path_from(env: Env, channel: proto::Channel) -> PathBuf {
    proto::dev::resolve_dev_socket_path(env("TARMAC_DEV_SOCKET").filter(|v| !v.is_empty()), &home_or_root(env), channel)
}

/// Send one request, print the reply, and return the process exit code.
///
/// The CLI's own errors are one-line plain text on stderr, like `tarmac open`.
/// The app's arrive as a `body` and print verbatim — stdout when `ok`, stderr
/// when not, so `tarmac dev snapshot | jq` is never fed an error object.
pub(crate) fn run(args: &[String]) -> i32 {
    let req = match parse_verb(args) {
        Ok(req) => req,
        Err(msg) => {
            eprintln!("{msg}");
            return 2;
        }
    };
    match exchange(&req) {
        Ok(reply) => {
            if reply.ok {
                println!("{}", reply.body);
                0
            } else {
                eprintln!("{}", reply.body);
                1
            }
        }
        Err(line) => {
            eprintln!("tarmac: {line}");
            1
        }
    }
}

fn exchange(req: &DevRequest) -> Result<proto::dev::DevReply, String> {
    let sock = dev_socket_path();
    proto::check_socket_path_len(&sock)?;
    let mut stream = UnixStream::connect(&sock)
        .map_err(|_| format!("no tarmac app driver at {} (is `make run` up?)", sock.display()))?;
    let deadline = Duration::from_millis(read_deadline_ms(req.timeout_ms()));
    let _ = stream.set_read_timeout(Some(deadline));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(5)));

    let payload = encode_request(req).map_err(|e| format!("encode failed: {e}"))?;
    frame::write_sync(&mut stream, &payload).map_err(|e| format!("app connection lost: {e}"))?;
    let _ = stream.flush();
    let reply = frame::read_sync(&mut stream).map_err(|e| format!("app connection lost: {e}"))?;
    decode_reply(&reply).map_err(|e| format!("bad frame from app: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::fixtures::{args, socket_rows};
    use proto::dev::DevRequest;

    fn parse(a: &[&str]) -> Result<DevRequest, String> {
        parse_verb(&args(a))
    }

    #[track_caller]
    fn parses_to(args: &[&str], want: &DevRequest) {
        assert_eq!(parse(args).unwrap(), *want);
    }

    /// The 5000 ms default is pinned here, not read back from the source.
    #[test]
    fn snapshot_defaults_to_a_five_second_budget() {
        parses_to(&["snapshot"], &DevRequest::Snapshot { until: None, timeout_ms: Some(5000) });
    }

    #[test]
    fn snapshot_flags_parse_and_reject() {
        parses_to(
            &["snapshot", "--until", "viewport.zoom == 0.5", "--timeout", "1500"],
            &DevRequest::Snapshot { until: Some("viewport.zoom == 0.5".into()), timeout_ms: Some(1500) },
        );
        for bad in [
            vec!["snapshot", "--timeout", "abc"],
            vec!["snapshot", "--timeout", "-1"],
            vec!["snapshot", "--until"],
            vec!["snapshot", "--timeout"],
            vec!["snapshot", "--nope", "1"],
        ] {
            assert!(parse(&bad).is_err(), "expected a usage error for {bad:?}");
        }
    }

    /// A `> 0` guard would make `--timeout 0` a usage error; this is the boundary
    /// that catches one.
    #[test]
    fn a_zero_timeout_is_valid_and_means_evaluate_once() {
        parses_to(&["snapshot", "--timeout", "0"], &DevRequest::Snapshot { until: None, timeout_ms: Some(0) });
    }

    #[test]
    fn each_verb_parses_to_its_variant() {
        parses_to(&["zoom", "0.5"], &DevRequest::Zoom { z: 0.5 });
        parses_to(&["pan", "120", "-40.5"], &DevRequest::Pan { dx: 120.0, dy: -40.5 });
        parses_to(&["focus", "board"], &DevRequest::Focus { card: None });
        parses_to(&["focus", "t-1"], &DevRequest::Focus { card: Some("t-1".into()) });
        parses_to(&["type", "t-1", "hi"], &DevRequest::Type { card: "t-1".into(), text: "hi".into() });
        parses_to(&["key", "t-1", "ctrl+c"], &DevRequest::Key { card: "t-1".into(), combo: "ctrl+c".into() });
    }

    /// "Dev click CLI parses and rejects usage": two arguments, `restore_card` is the absent card, and the control
    /// is sent as it is: the app owns the names.
    #[test]
    fn click_parses_a_card_or_the_restore_card_and_any_control_name() {
        parses_to(
            &["click", "t-1", "resume"],
            &DevRequest::Click { card: Some("t-1".into()), control: "resume".into() },
        );
        parses_to(
            &["click", "restore_card", "skip_all"],
            &DevRequest::Click { card: None, control: "skip_all".into() },
        );
        parses_to(
            &["click", "t-1", "nonsense"],
            &DevRequest::Click { card: Some("t-1".into()), control: "nonsense".into() },
        );
        for bad in [vec!["click"], vec!["click", "t-1"], vec!["click", "t-1", "resume", "extra"]] {
            let err = parse(&bad).expect_err(&format!("expected a usage error for {bad:?}"));
            assert!(err.contains("tarmac dev"), "{err}");
        }
        assert!(USAGE.contains("tarmac dev click <card>|restore_card <control>"));
    }

    /// An out-of-range zoom is not an error: the app clamps it, and a range check
    /// here would be a second definition of the board's zoom limits.
    #[test]
    fn zoom_rejects_non_numbers_but_not_out_of_range_values() {
        assert!(parse(&["zoom", "abc"]).is_err());
        parses_to(&["zoom", "99"], &DevRequest::Zoom { z: 99.0 });
        parses_to(&["zoom", "0.001"], &DevRequest::Zoom { z: 0.001 });
    }

    /// `f64` parses `inf` and `NaN`; neither is a zoom.
    #[test]
    fn zoom_rejects_a_number_that_is_not_finite() {
        for bad in ["inf", "-inf", "NaN"] {
            assert!(parse(&["zoom", bad]).is_err(), "expected a usage error for {bad:?}");
        }
    }

    /// A leftward or upward pan starts with `-`, which must not read as a flag.
    #[test]
    fn pan_takes_negative_travel() {
        parses_to(&["pan", "-120", "0"], &DevRequest::Pan { dx: -120.0, dy: 0.0 });
        parses_to(&["pan", "0", "-0.5"], &DevRequest::Pan { dx: 0.0, dy: -0.5 });
    }

    /// Each side is checked on its own, so one good side does not pass the other.
    #[test]
    fn pan_rejects_a_wrong_count_or_a_side_that_is_not_a_finite_number() {
        for bad in [
            vec!["pan"],
            vec!["pan", "1"],
            vec!["pan", "1", "2", "3"],
            vec!["pan", "abc", "0"],
            vec!["pan", "0", "abc"],
            vec!["pan", "inf", "0"],
            vec!["pan", "0", "-inf"],
            vec!["pan", "NaN", "0"],
            vec!["pan", "0", "NaN"],
        ] {
            let err = parse(&bad).expect_err(&format!("expected a usage error for {bad:?}"));
            assert!(err.starts_with("tarmac dev pan:"), "{bad:?}: {err}");
            assert!(err.contains("tarmac dev pan <dx> <dy>"), "usage lacks the pan line: {err}");
        }
    }

    /// Each side is checked on its own: one finite side does not pass the other.
    #[test]
    fn resize_rejects_a_side_that_is_not_finite() {
        for bad in ["infx600", "800xinf", "NaNx600", "800xNaN"] {
            assert!(parse(&["resize", "t-1", bad]).is_err(), "expected a usage error for {bad:?}");
        }
    }

    /// An empty text is a present argument, so it parses; the app answers it.
    #[test]
    fn an_empty_type_text_parses() {
        parses_to(&["type", "t-1", ""], &DevRequest::Type { card: "t-1".into(), text: String::new() });
    }

    #[test]
    fn resize_parses_wxh_and_rejects_every_other_spelling() {
        parses_to(
            &["resize", "t-1", "800x600"],
            &DevRequest::Resize { card: "t-1".into(), w: 800.0, h: 600.0, handle: None },
        );
        for bad in ["800", "800x", "x600", "800X600", "800x600x2", "axb", ""] {
            assert!(parse(&["resize", "t-1", bad]).is_err(), "expected a usage error for {bad:?}");
        }
    }

    #[test]
    fn resize_names_any_of_the_eight_handles() {
        for name in ["top-left", "top", "top-right", "right", "bottom-right", "bottom", "bottom-left", "left"] {
            parses_to(
                &["resize", "t-1", "800x600", "--handle", name],
                &DevRequest::Resize { card: "t-1".into(), w: 800.0, h: 600.0, handle: Some(name.into()) },
            );
        }
    }

    #[test]
    fn a_resize_handle_outside_the_eight_is_a_usage_error() {
        for bad in [
            vec!["resize", "t-1", "800x600", "--handle"],
            vec!["resize", "t-1", "800x600", "--handle", "middle"],
            vec!["resize", "t-1", "800x600", "--handle", "TOP-LEFT"],
            vec!["resize", "t-1", "800x600", "--handle", "topLeft"],
            vec!["resize", "t-1", "800x600", "--grip", "left"],
            vec!["resize", "t-1", "800x600", "--handle", "left", "extra"],
        ] {
            let err = parse(&bad).expect_err(&format!("expected a usage error for {bad:?}"));
            assert!(err.contains("tarmac dev"), "usage line does not name `tarmac dev`: {err}");
        }
    }

    #[test]
    fn board_takes_an_id_or_new() {
        parses_to(&["board", "board-1"], &DevRequest::Board { board_id: Some("board-1".into()) });
        parses_to(&["board", "--new"], &DevRequest::Board { board_id: None });
    }

    #[test]
    fn board_rejects_every_other_spelling() {
        for bad in [
            vec!["board"],
            vec!["board", "board-1", "extra"],
            vec!["board", "--new", "board-1"],
            vec!["board", "board-1", "--new"],
            vec!["board", "--New"],
            vec!["board", "--nope"],
            vec!["board", ""],
        ] {
            let err = parse(&bad).expect_err(&format!("expected a usage error for {bad:?}"));
            assert!(err.starts_with("tarmac dev board:"), "{bad:?}: {err}");
            assert!(err.contains("tarmac dev board <board-id>"), "usage lacks the board line: {err}");
        }
    }

    #[test]
    fn the_deadline_reads_the_board_wait_off_a_board_request() {
        assert_eq!(read_deadline_ms(DevRequest::Board { board_id: None }.timeout_ms()), 8_000);
    }

    #[test]
    fn unknown_verbs_and_wrong_arity_are_usage_errors() {
        for bad in [
            vec![],
            vec!["teleport"],
            vec!["zoom"],
            vec!["zoom", "1", "extra"],
            vec!["focus"],
            vec!["focus", "t-1", "extra"],
            vec!["type", "t-1"],
            vec!["key", "t-1"],
            vec!["resize", "t-1"],
        ] {
            let err = parse(&bad).expect_err(&format!("expected a usage error for {bad:?}"));
            assert!(err.contains("tarmac dev"), "usage line does not name `tarmac dev`: {err}");
        }
    }

    /// The read deadline is the app's budget plus 3 s, so the innermost deadline
    /// is the one that fires.
    #[test]
    fn the_read_deadline_is_the_app_budget_plus_three_seconds() {
        assert_eq!(read_deadline_ms(None), 3_000);
        assert_eq!(read_deadline_ms(Some(0)), 3_000);
        assert_eq!(read_deadline_ms(Some(10_000)), 13_000);
    }

    /// The budget is derived from the request, so no caller can forget it. The rule
    /// lives on `DevRequest` because both ends of the socket need it.
    #[test]
    fn the_deadline_reads_the_budget_off_the_request() {
        assert_eq!(DevRequest::Snapshot { until: None, timeout_ms: Some(10_000) }.timeout_ms(), Some(10_000),);
        assert_eq!(DevRequest::Zoom { z: 1.0 }.timeout_ms(), None);
    }

    fn press(combo: &str, hold_ms: Option<u32>, age_ms: Option<u32>, busy_ms: Option<u32>) -> DevRequest {
        DevRequest::Press { combo: combo.into(), hold_ms, age_ms, busy_ms, repeats: None }
    }

    /// #380: `--repeat` is the count of autorepeat keyDowns, `1..=REPEATS_MAX`.
    #[test]
    fn press_parses_repeat() {
        let held = |repeats| DevRequest::Press {
            combo: "enter".into(),
            hold_ms: Some(1000),
            age_ms: None,
            busy_ms: None,
            repeats,
        };
        parses_to(&["press", "enter", "--hold", "1000", "--repeat", "20"], &held(Some(20)));
        parses_to(&["press", "enter", "--repeat", "1", "--hold", "1000"], &held(Some(1)));
        parses_to(&["press", "enter", "--hold", "1000", "--repeat", "100"], &held(Some(100)));
    }

    /// The combo itself is not checked here; the app parses it.
    #[test]
    fn press_parses_its_combo_and_flags() {
        parses_to(&["press", "cmd+q"], &press("cmd+q", None, None, None));
        parses_to(&["press", "cmd+q", "--hold", "1000"], &press("cmd+q", Some(1000), None, None));
        parses_to(&["press", "cmd+q", "--age", "2500"], &press("cmd+q", None, Some(2500), None));
        parses_to(
            &["press", "alt+cmd+q", "--age", "0", "--hold", "10000"],
            &press("alt+cmd+q", Some(10000), Some(0), None),
        );
        parses_to(&["press", "nonsense"], &press("nonsense", None, None, None));
        parses_to(&["press", "cmd+q", "--busy", "1000"], &press("cmd+q", None, None, Some(1000)));
    }

    #[test]
    fn press_flag_bounds_parse() {
        parses_to(&["press", "cmd+q", "--hold", "1"], &press("cmd+q", Some(1), None, None));
        parses_to(&["press", "cmd+q", "--age", "60000"], &press("cmd+q", None, Some(60000), None));
        parses_to(&["press", "cmd+q", "--busy", "1"], &press("cmd+q", None, None, Some(1)));
        parses_to(&["press", "cmd+q", "--busy", "1800"], &press("cmd+q", None, None, Some(1800)));
    }

    #[test]
    fn the_usage_text_lists_every_form_under_one_heading() {
        assert_eq!(
            USAGE,
            "usage: tarmac dev snapshot [--until <expr>] [--timeout <ms>]
       tarmac dev zoom <z>
       tarmac dev pan <dx> <dy>
       tarmac dev resize <card> <w>x<h> [--handle <handle>]
       tarmac dev focus <card>|board
       tarmac dev type <card> \"<text>\"
       tarmac dev key <card> \"<combo>\"
       tarmac dev board <board-id>|--new
       tarmac dev click <card>|restore_card <control>
       tarmac dev press <combo> [--hold <ms>] [--age <ms>] [--busy <ms>] [--repeat <n>]"
        );
    }

    /// Only the first line can name the offending flag: `usage()` appends the
    /// whole USAGE text, which names every flag.
    #[test]
    fn press_usage_errors_name_the_flag_or_argument() {
        let first_line = |args: &[&str]| -> String {
            let err = parse(args).expect_err(&format!("expected a usage error for {args:?}"));
            err.lines().next().unwrap_or_default().to_string()
        };
        let names = |args: &[&str], wants: &[&str]| {
            let line = first_line(args);
            assert!(line.starts_with("tarmac dev press:"), "{args:?}: {line}");
            for want in wants {
                assert!(line.contains(want), "{args:?}: first line {line:?} does not name {want}");
            }
        };
        names(&["press"], &["<combo>"]);
        names(&["press", "--hold", "5", "cmd+q"], &["--hold"]);
        names(&["press", "cmd+q", "--hold"], &["--hold"]);
        names(&["press", "cmd+q", "--hold", "0"], &["--hold"]);
        names(&["press", "cmd+q", "--hold", "10001"], &["--hold"]);
        names(&["press", "cmd+q", "--hold", "x"], &["--hold"]);
        names(&["press", "cmd+q", "--age", "-1"], &["--age"]);
        names(&["press", "cmd+q", "--age", "60001"], &["--age"]);
        names(&["press", "cmd+q", "--now"], &["unknown flag --now"]);
        names(&["press", "cmd+q", "extra"], &["unexpected argument extra"]);
        names(&["press", "cmd+q", "--hold", "5", "--hold", "6"], &["--hold"]);
        names(&["press", "enter", "--repeat", "0"], &["--repeat"]);
        names(&["press", "enter", "--repeat", "101"], &["--repeat"]);
        names(&["press", "enter", "--repeat"], &["--repeat"]);
        names(&["press", "enter", "--repeat", "2", "--repeat", "3"], &["--repeat"]);
        names(&["press", "enter", "--busy", "100", "--repeat", "2"], &["--busy", "--repeat"]);
        names(&["press", "enter", "--repeat", "2", "--busy", "100"], &["--busy", "--repeat"]);
        names(&["press", "cmd+q", "--busy", "0"], &["--busy"]);
        names(&["press", "cmd+q", "--busy", "1801"], &["--busy"]);
        names(&["press", "cmd+q", "--busy", "500", "--age", "10"], &["--busy", "--age"]);
        names(&["press", "cmd+q", "--age", "0", "--busy", "500"], &["--busy", "--age"]);
    }

    /// `--busy` reaches the read deadline through `timeout_ms()`, as `--timeout`
    /// does.
    #[test]
    fn the_deadline_reads_busy_off_a_press() {
        assert_eq!(read_deadline_ms(press("cmd+q", None, None, Some(1000)).timeout_ms()), 4_000);
        assert_eq!(read_deadline_ms(press("cmd+q", None, None, None).timeout_ms()), 3_000);
    }

    /// This module exists only under `#[cfg(debug_assertions)]`, so the channel it
    /// resolves is necessarily `Dev`; a release build can only be checked from
    /// outside.
    #[test]
    fn the_dev_family_resolves_the_dev_channel() {
        assert_eq!(current_channel(), proto::Channel::Dev);
    }

    /// The `dev_socket` rows, which the Swift `ChannelPaths.devSocketPath` runs too.
    #[test]
    fn each_row_of_the_shared_dev_socket_table() {
        let rows = socket_rows("dev_socket");
        assert_eq!(rows.len(), 8);
        for row in rows {
            assert_eq!(
                dev_socket_path_from(&|name| row.var(name), row.channel).to_str(),
                Some(row.path.as_str()),
                "{row:?}"
            );
        }
    }
}
