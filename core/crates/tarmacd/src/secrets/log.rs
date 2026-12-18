//! The audit log of the secret broker (spec 2612.0004): `secrets.jsonl` in
//! the state file's folder, mode 0600, one JSON object per line. It never
//! holds a value or the client's environment.

use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};

use serde_json::{Value, json};

use super::Verb;

/// The client of a request, as the OS shows it (D15, D19, D24). `board` is
/// `None` for a terminal the daemon does not have.
pub(crate) struct Who {
    pub term: String,
    pub board: Option<String>,
    pub proc: Option<String>,
    pub cwd: Option<String>,
    pub argv: Option<Vec<String>>,
}

pub(crate) struct AuditLog {
    path: PathBuf,
    next_id: AtomicU64,
    /// One line at a time.
    writing: std::sync::Mutex<()>,
}

impl AuditLog {
    pub(crate) fn new(path: PathBuf) -> Self {
        AuditLog { path, next_id: AtomicU64::new(1), writing: std::sync::Mutex::new(()) }
    }

    /// The next request's `id`, from 1 in each daemon.
    pub(crate) fn next_id(&self) -> u64 {
        self.next_id.fetch_add(1, Ordering::Relaxed)
    }

    /// Appends `line`; the error is the client's `err` text.
    pub(crate) fn write(&self, line: &Value) -> Result<(), String> {
        let _one = self.writing.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .mode(0o600)
            .open(&self.path)
            .and_then(|mut file| file.write_all(format!("{line}\n").as_bytes()))
            .map_err(|e| format!("cannot write the secret log: {e}"))
    }
}

/// The line written before the password manager is asked.
pub(crate) fn asked(id: u64, at_ms: u64, verb: Verb, who: &Who, refs: &[String]) -> Value {
    let mut line = json!({
        "at": rfc3339(at_ms),
        "id": id,
        "verb": match verb {
            Verb::Run => "run",
            Verb::List => "list",
        },
        "term": who.term,
        "proc": who.proc,
        "cwd": who.cwd,
        "argv": who.argv,
        "refs": refs,
        "event": "asked",
    });
    if let Some(board) = &who.board {
        line["board"] = json!(board);
    }
    line
}

/// The line of a request refused before the password manager was asked.
pub(crate) fn refused(id: u64, at_ms: u64, verb: Verb, who: &Who, refs: &[String], reason: &str) -> Value {
    let mut line = asked(id, at_ms, verb, who, refs);
    line["event"] = json!("refused");
    line["reason"] = json!(reason);
    line
}

/// The line of a request's end: `ok`, or `failed` with no reason (an error
/// of the password manager may quote what it was given).
pub(crate) fn ended(id: u64, at_ms: u64, ok: bool) -> Value {
    json!({"at": rfc3339(at_ms), "id": id, "event": if ok { "ok" } else { "failed" }})
}

/// `ms` since the Unix epoch as UTC RFC 3339 with seconds:
/// `2026-12-17T10:02:11Z`.
pub(crate) fn rfc3339(ms: u64) -> String {
    let secs = ms / 1000;
    let (days, day_secs) = (secs / 86_400, secs % 86_400);
    let (year, month, day) = civil_from_days(days);
    let (h, m, s) = (day_secs / 3600, day_secs / 60 % 60, day_secs % 60);
    format!("{year:04}-{month:02}-{day:02}T{h:02}:{m:02}:{s:02}Z")
}

/// The proleptic Gregorian date `days` after 1970-01-01 (Howard Hinnant's
/// `civil_from_days`, for days on or after the epoch).
fn civil_from_days(days: u64) -> (u64, u64, u64) {
    let z = days + 719_468;
    let era = z / 146_097;
    let doe = z % 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + u64::from(month <= 2);
    (year, month, day)
}

#[cfg(test)]
mod tests {
    use super::*;

    const AT: u64 = 1_797_501_731_000;

    fn who(board: Option<&str>, cwd: Option<&str>) -> Who {
        Who {
            term: "t1".into(),
            board: board.map(str::to_string),
            proc: Some("claude".into()),
            cwd: cwd.map(str::to_string),
            argv: Some(vec!["tarmac".into(), "secret".into(), "run".into()]),
        }
    }

    #[test]
    fn times_are_utc_rfc_3339() {
        assert_eq!(rfc3339(0), "1970-01-01T00:00:00Z");
        assert_eq!(rfc3339(951_782_400_999), "2000-02-29T00:00:00Z");
        assert_eq!(rfc3339(AT), "2026-12-17T10:02:11Z");
        assert_eq!(rfc3339(4_107_542_400_000), "2100-03-01T00:00:00Z");
    }

    /// "Each request is logged": the fields of an `asked` line.
    #[test]
    fn an_asked_line_names_the_client_and_the_references() {
        let line = asked(3, AT, Verb::Run, &who(Some("board-0"), Some("/w")), &["op://v/i".into()]);
        assert_eq!(
            line,
            json!({"at": "2026-12-17T10:02:11Z", "id": 3, "verb": "run", "term": "t1", "board": "board-0",
                   "proc": "claude", "cwd": "/w", "argv": ["tarmac", "secret", "run"], "refs": ["op://v/i"],
                   "event": "asked"})
        );
    }

    /// "Unreadable folder is logged as null".
    #[test]
    fn an_unreadable_folder_is_null() {
        let line = asked(1, AT, Verb::List, &who(Some("b"), None), &[]);
        assert_eq!(line["cwd"], Value::Null);
        assert_eq!(line["verb"], "list");
        assert_eq!(line["refs"], json!([]));
    }

    /// "Unknown terminal is refused": no `board`, and the reason.
    #[test]
    fn a_refused_line_has_its_reason_and_no_board_for_an_unknown_terminal() {
        let line = refused(2, AT, Verb::Run, &who(None, Some("/w")), &[], "unknown terminal: t1");
        assert_eq!(line["event"], "refused");
        assert_eq!(line["reason"], "unknown terminal: t1");
        assert!(line.get("board").is_none(), "{line}");
        assert_eq!(line["term"], "t1");
    }

    #[test]
    fn an_end_line_has_its_id_and_event_only() {
        assert_eq!(ended(4, AT, true), json!({"at": "2026-12-17T10:02:11Z", "id": 4, "event": "ok"}));
        assert_eq!(ended(4, AT, false)["event"], "failed");
    }
}
