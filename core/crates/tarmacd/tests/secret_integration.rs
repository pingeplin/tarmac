// Spec 2612.0004: the secret broker. Each daemon's `TARMAC_OP` names a fake
// `op` (a python script) that answers from `op-fixtures.json` and records
// each call in `op-calls.jsonl`. A request comes from "the test client": `nc`
// run by a terminal's shell, so the walk from it arrives at the terminal. Its
// stdin stays open (`sleep`) until the daemon has answered: a client that
// leaves ends its request (D16).

mod common;

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use common::{Conn, FrameLog, JOB_SHELL, LONG, Spawn, TestDaemon, canon_dir, none_within};
use serde_json::{Value, json};
use tarmac_protocol::{self as proto, Msg, SecretValue, frame};

const FAKE_OP: &str = r#"#!/usr/bin/python3 -I
import json, os, sys, time
here = os.path.dirname(os.path.abspath(__file__))
fx = json.load(open(os.path.join(here, "op-fixtures.json")))
rec = {"args": sys.argv[1:], "pid": os.getpid(), "ppid": os.getppid(), "psid": os.getsid(os.getppid())}
def log(event):
    with open(os.path.join(here, "op-calls.jsonl"), "a") as f:
        f.write(json.dumps(dict(rec, event=event, at=time.time())) + "\n")
log("start")
time.sleep(fx.get("delay", 0))
if fx.get("hang"):
    time.sleep(3600)
if "fail" in fx:
    sys.stdout.write(fx.get("stdout", ""))
    sys.stdout.flush()
    sys.stderr.write("some noise\n" + fx["fail"] + "\n")
    log("end")
    sys.exit(1)
a = sys.argv[1:]
if a[:1] == ["inject"]:
    out = sys.stdin.buffer.read().decode()
    for ref, value in fx.get("values", {}).items():
        out = out.replace("{{ " + ref + " }}", value)
    out = out.encode()
elif a[:2] == ["item", "get"]:
    out = json.dumps(fx["items"][a[2]]).encode()
elif a[:2] == ["vault", "list"]:
    out = json.dumps(fx["vaults"]).encode()
elif a[:2] == ["item", "list"]:
    out = json.dumps(fx["item_lists"][a[a.index("--vault") + 1]]).encode()
sys.stdout.buffer.write(out)
log("end")
"#;

/// A daemon whose `TARMAC_OP` is a fake `op` that answers from `fixtures`.
fn daemon_with_op(fixtures: &Value) -> TestDaemon {
    let daemon = TestDaemon::start_with_dir(|cmd, dir| {
        cmd.env("TARMAC_OP", dir.join("op"));
    });
    write_fake_op(&daemon.dir, fixtures);
    daemon
}

fn write_fake_op(dir: &Path, fixtures: &Value) {
    use std::os::unix::fs::PermissionsExt;
    let op = dir.join("op");
    std::fs::write(&op, FAKE_OP).unwrap();
    std::fs::set_permissions(&op, std::fs::Permissions::from_mode(0o755)).unwrap();
    std::fs::write(dir.join("op-fixtures.json"), fixtures.to_string()).unwrap();
}

/// Each `start` line of the fake `op`'s record.
fn op_calls(daemon: &TestDaemon) -> Vec<Value> {
    let Ok(text) = std::fs::read_to_string(daemon.dir.join("op-calls.jsonl")) else { return Vec::new() };
    text.lines().map(|l| serde_json::from_str::<Value>(l).unwrap()).filter(|c| c["event"] == "start").collect()
}

/// A terminal whose job shell runs test clients, each in the background.
struct Term {
    id: String,
    sent: usize,
}

impl Term {
    /// A job shell `id` in the daemon's dir, at its prompt.
    fn new(daemon: &TestDaemon, app: &mut Conn, id: &str) -> Self {
        Self::new_with(daemon, app, id, JOB_SHELL)
    }

    fn new_with(daemon: &TestDaemon, app: &mut Conn, id: &str, cmd: &[&str]) -> Self {
        let spawn = Spawn { cwd: Some(canon_dir(&daemon.dir)), ..Spawn::default() };
        app.spawn_term_with(id, cmd, spawn);
        app.recv_output_containing(id, "%");
        Term { id: id.into(), sent: 0 }
    }

    /// Types a test client that sends `frames` after a cli `hello`.
    fn send(&mut self, daemon: &TestDaemon, app: &mut Conn, frames: &[Msg]) -> Client {
        self.sent += 1;
        let (line, client) = client_line(daemon, &format!("{}-{}", self.id, self.sent), frames, 60);
        app.type_line(&self.id, &format!("{line} &"));
        client
    }
}

/// The shell line of a test client named `name`, whose stdin stays open
/// `hold_s` seconds.
fn client_line(daemon: &TestDaemon, name: &str, frames: &[Msg], hold_s: u32) -> (String, Client) {
    let hello = Msg::Hello { role: "cli".into(), v: proto::PROTOCOL_VERSION, app_version: None };
    let mut bytes = Vec::new();
    for msg in std::iter::once(&hello).chain(frames) {
        frame::write_sync(&mut bytes, &proto::encode(msg).unwrap()).unwrap();
    }
    let input = daemon.dir.join(format!("{name}.frames"));
    let answers = daemon.dir.join(format!("{name}.answers"));
    std::fs::write(&input, bytes).unwrap();
    let line = format!(
        "(cat '{}'; sleep {hold_s}) | /usr/bin/nc -U '{}' > '{}'",
        input.display(),
        daemon.sock.display(),
        answers.display()
    );
    (line, Client { answers })
}

struct Client {
    answers: PathBuf,
}

impl Client {
    /// The frames the client got after `hello_ok`, once there are `n`.
    fn answers(&self, n: usize) -> Vec<Msg> {
        let deadline = Instant::now() + LONG;
        loop {
            let got = decode_all(&std::fs::read(&self.answers).unwrap_or_default());
            if got.len() > n {
                return got[1..].to_vec();
            }
            assert!(Instant::now() < deadline, "the client got {got:?}, not {n} answers");
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    /// The answer after the `ack`.
    fn answer(&self) -> Msg {
        let got = self.answers(2);
        assert_eq!(got[0], Msg::Ack, "{got:?}");
        got[1].clone()
    }

    /// The time from the `ack`, which the daemon sends on arrival, to the
    /// answer, polled every 10 ms.
    fn ack_to_answer(&self) -> Duration {
        let deadline = Instant::now() + LONG;
        while self.got() < 1 {
            assert!(Instant::now() < deadline, "no ack");
            std::thread::sleep(Duration::from_millis(10));
        }
        let acked = Instant::now();
        while self.got() < 2 {
            assert!(Instant::now() < deadline, "no answer");
            std::thread::sleep(Duration::from_millis(10));
        }
        acked.elapsed()
    }

    /// The frames got so far after `hello_ok`.
    fn got(&self) -> usize {
        decode_all(&std::fs::read(&self.answers).unwrap_or_default()).len().saturating_sub(1)
    }

    fn has_answer(&self) -> bool {
        decode_all(&std::fs::read(&self.answers).unwrap_or_default()).len() > 2
    }
}

fn decode_all(mut bytes: &[u8]) -> Vec<Msg> {
    let mut msgs = Vec::new();
    while let Ok(payload) = frame::read_sync(&mut bytes) {
        msgs.push(proto::decode(&payload).unwrap());
    }
    msgs
}

fn get(term_id: &str, refs: &[&str]) -> Msg {
    Msg::SecretGet { term_id: term_id.into(), refs: refs.iter().map(ToString::to_string).collect() }
}

fn values(v: &[&str]) -> Msg {
    Msg::SecretOk { values: v.iter().map(|s| SecretValue(s.as_bytes().to_vec())).collect() }
}

fn list(term_id: &str, reference: Option<&str>) -> Msg {
    Msg::SecretList { term_id: term_id.into(), r#ref: reference.map(str::to_string) }
}

fn err(msg: &str) -> Msg {
    Msg::Err { msg: msg.into() }
}

/// The wall clock in the log's form, `2026-12-17T10:02:11Z`, which sorts as
/// text.
fn utc_now() -> String {
    let out = std::process::Command::new("/bin/date").args(["-u", "+%Y-%m-%dT%H:%M:%SZ"]).output().unwrap();
    String::from_utf8(out.stdout).unwrap().trim().to_string()
}

/// The lines of `secrets.jsonl`.
fn log_lines(daemon: &TestDaemon) -> Vec<Value> {
    let text = std::fs::read_to_string(daemon.dir.join("secrets.jsonl")).unwrap_or_default();
    text.lines().map(|l| serde_json::from_str(l).unwrap()).collect()
}

/// The `event` of each line of `secrets.jsonl`, once it has `n` lines.
fn log_events(daemon: &TestDaemon, n: usize) -> Vec<String> {
    let deadline = Instant::now() + LONG;
    loop {
        let lines = log_lines(daemon);
        if lines.len() >= n {
            return lines.iter().map(|l| l["event"].as_str().unwrap().to_string()).collect();
        }
        assert!(Instant::now() < deadline, "the log has {lines:?}, not {n} lines");
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn alive(pid: i64) -> bool {
    // SAFETY: kill(2) with signal 0 only checks that the pid exists.
    unsafe { libc::kill(libc::pid_t::try_from(pid).unwrap(), 0) == 0 }
}

/// Waits for `pid` to be gone, and reads the app meanwhile, as a real app
/// does: unread output would hold a terminal's exit.
#[track_caller]
fn gone_within_reading(app: &mut Conn, pid: i64, wait: Duration) {
    let deadline = Instant::now() + wait;
    while alive(pid) {
        assert!(Instant::now() < deadline, "process {pid} is still there after {wait:?}");
        app.log_for(&mut FrameLog::default(), Duration::from_millis(20));
    }
}

#[track_caller]
fn gone_within(pid: i64, wait: Duration) {
    let deadline = Instant::now() + wait;
    while alive(pid) {
        assert!(Instant::now() < deadline, "process {pid} is still there after {wait:?}");
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// The parent pid of `pid`, from `ps`.
fn parent_of(pid: i64) -> i64 {
    let out = std::process::Command::new("/bin/ps").args(["-o", "ppid=", "-p", &pid.to_string()]).output().unwrap();
    String::from_utf8_lossy(&out.stdout).trim().parse().unwrap()
}

/// The daemon's children that run the secret helper.
fn helpers_of(daemon: &TestDaemon) -> Vec<String> {
    let out = std::process::Command::new("/bin/ps").args(["-A", "-o", "ppid=,command="]).output().unwrap();
    let me = daemon.child.id().to_string();
    String::from_utf8_lossy(&out.stdout)
        .lines()
        .filter(|l| l.split_whitespace().next() == Some(me.as_str()) && l.contains("secret-helper"))
        .map(str::to_string)
        .collect()
}

fn item(id: &str, vault: &str, fields: &Value) -> Value {
    json!({"id": id, "vault": {"id": vault, "name": "V"}, "fields": fields})
}

fn field(id: &str, kind: &str, purpose: Option<&str>, value: &str) -> Value {
    let mut f = json!({"id": id, "label": id, "type": kind, "value": value});
    if let Some(p) = purpose {
        f["purpose"] = json!(p);
    }
    f
}

/// Items: `i1` with a password, another concealed field and a string field;
/// `i2` with one concealed field; `i3` with two; `i4` with none.
fn item_fixtures() -> Value {
    json!({
        "values": {"op://v1/i1/password": "s3cret-value", "op://v1/i1/k": "k-value"},
        "items": {
            "i1": item("i1", "v1", &json!([
                field("password", "CONCEALED", Some("PASSWORD"), "pw-value"),
                field("k", "CONCEALED", None, "k-value"),
                field("username", "STRING", Some("USERNAME"), "user-value"),
            ])),
            "i2": item("i2", "v1", &json!([field("token", "CONCEALED", None, "token-value")])),
            "i3": item("i3", "v9", &json!([
                field("a", "CONCEALED", None, "a-value"),
                field("b", "CONCEALED", None, "b-value"),
            ])),
            "i4": item("i4", "v1", &json!([field("note", "STRING", None, "note-value")])),
        },
        "vaults": [{"id": "v1", "name": "Dev"}, {"id": "v2", "name": "Ops"}],
        "item_lists": {"v1": [
            {"id": "i1", "category": "LOGIN", "title": "web"},
            {"id": "i2", "category": "API_CREDENTIAL", "title": "a\tb\nc"},
        ]},
    })
}

/// One request from a new terminal `T`, and its answer.
fn one(daemon: &TestDaemon, request: Msg) -> Msg {
    let mut app = daemon.connect_app_drained();
    Term::new(daemon, &mut app, "T").send(daemon, &mut app, &[request]).answer()
}

// "Run resolves a full reference"
#[test]
fn run_resolves_a_full_reference() {
    let daemon = daemon_with_op(&item_fixtures());
    assert_eq!(one(&daemon, get("T", &["op://v1/i1/password"])), values(&["s3cret-value"]));
    let calls = op_calls(&daemon);
    assert_eq!(calls.len(), 1, "{calls:?}");
    assert_eq!(calls[0]["args"], json!(["inject"]));
}

// "Run chooses the password field"
#[test]
fn run_chooses_the_password_field() {
    let daemon = daemon_with_op(&item_fixtures());
    assert_eq!(one(&daemon, get("T", &["op://i1"])), values(&["pw-value"]));
    assert_eq!(op_calls(&daemon)[0]["args"], json!(["item", "get", "i1", "--format", "json"]));
}

// "Run chooses the only concealed field"
#[test]
fn run_chooses_the_only_concealed_field() {
    let daemon = daemon_with_op(&item_fixtures());
    assert_eq!(one(&daemon, get("T", &["op://v1/i2"])), values(&["token-value"]));
    assert_eq!(op_calls(&daemon)[0]["args"], json!(["item", "get", "i2", "--vault", "v1", "--format", "json"]));
}

// "Several references take one op call"
#[test]
fn several_references_take_one_op_call() {
    let daemon = daemon_with_op(&item_fixtures());
    let answer = one(&daemon, get("T", &["op://v1/i1/k", "op://v1/i1/password"]));
    assert_eq!(answer, values(&["k-value", "s3cret-value"]));
    assert_eq!(op_calls(&daemon).len(), 1);
}

// "Full and field-less references mix in order"
#[test]
fn full_and_field_less_references_mix_in_order() {
    let daemon = daemon_with_op(&item_fixtures());
    assert_eq!(one(&daemon, get("T", &["op://i1", "op://v1/i1/k"])), values(&["pw-value", "k-value"]));
}

// "Values keep their exact bytes"
#[test]
fn values_keep_their_exact_bytes() {
    let daemon = daemon_with_op(&json!({"values": {"op://v/i/a": "x\ny", "op://v/i/b": "z\n", "op://v/i/c": "w "}}));
    let answer = one(&daemon, get("T", &["op://v/i/a", "op://v/i/b", "op://v/i/c"]));
    assert_eq!(answer, values(&["x\ny", "z\n", "w "]));
}

// "One helper serves a terminal"
#[test]
fn one_helper_serves_a_terminal() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    for _ in 0..3 {
        let client = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/password"])]);
        assert_eq!(client.answer(), values(&["s3cret-value"]));
    }
    let parents: Vec<i64> = op_calls(&daemon).iter().map(|c| c["ppid"].as_i64().unwrap()).collect();
    assert_eq!(parents.len(), 3);
    assert!(parents.iter().all(|p| *p == parents[0]), "{parents:?}");
    assert_eq!(parent_of(parents[0]), i64::from(daemon.child.id()));
}

// "Terminals get separate helpers"
#[test]
fn terminals_get_separate_helpers() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    for id in ["A", "B"] {
        let client = Term::new(&daemon, &mut app, id).send(&daemon, &mut app, &[get(id, &["op://v1/i1/k"])]);
        assert_eq!(client.answer(), values(&["k-value"]));
    }
    let calls = op_calls(&daemon);
    let parents: Vec<i64> = calls.iter().map(|c| c["ppid"].as_i64().unwrap()).collect();
    assert_ne!(parents[0], parents[1]);
    for call in &calls {
        assert_eq!(call["psid"], call["ppid"], "each helper leads its own session: {call}");
    }
}

// "List shows vaults items and fields", "List rows stay one line"
#[test]
fn list_shows_vaults_items_and_fields() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let rows = |r: &[&[&str]]| Msg::SecretListOk {
        rows: r.iter().map(|row| row.iter().map(ToString::to_string).collect()).collect(),
    };
    let answers: Vec<Msg> = [None, Some("op://v1"), Some("op://v1/i1")]
        .into_iter()
        .map(|r| term.send(&daemon, &mut app, &[list("T", r)]).answer())
        .collect();
    assert_eq!(answers[0], rows(&[&["v1", "Dev"], &["v2", "Ops"]]));
    assert_eq!(answers[1], rows(&[&["i1", "LOGIN", "web"], &["i2", "API_CREDENTIAL", "a b c"]]));
    assert_eq!(answers[2], rows(&[&["password", "CONCEALED", "password"], &["k", "CONCEALED", "k"]]));
    let shown = format!("{answers:?}");
    assert!(!shown.contains("-value"), "a value is in a listing: {shown}");
    assert_eq!(op_calls(&daemon).len(), 3);
}

// "Each request is logged"
#[test]
fn each_request_is_logged() {
    use std::os::unix::fs::PermissionsExt;
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let before = utc_now();
    term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer();
    term.send(&daemon, &mut app, &[list("T", Some("op://v1"))]).answer();
    let after = utc_now();
    let lines = log_lines(&daemon);
    for line in &lines {
        let at = line["at"].as_str().unwrap();
        assert!(before.as_str() <= at && at <= after.as_str(), "{at} is not between {before} and {after}");
    }
    let events: Vec<&str> = lines.iter().map(|l| l["event"].as_str().unwrap()).collect();
    assert_eq!(events, ["asked", "ok", "asked", "ok"]);
    let asked = &lines[0];
    assert_eq!(asked["verb"], "run");
    assert_eq!(asked["term"], "T");
    assert_eq!(asked["board"], "board-0");
    assert_eq!(asked["refs"], json!(["op://v1/i1/k"]));
    assert_eq!(asked["argv"], json!(["/usr/bin/nc", "-U", daemon.sock.to_str().unwrap()]));
    assert_eq!(asked["cwd"], json!(canon_dir(&daemon.dir)));
    assert_eq!(lines[1]["id"], asked["id"]);
    assert_eq!(lines[2]["verb"], "list");
    assert_eq!(lines[2]["refs"], json!(["op://v1"]));
    assert_eq!(lines[2]["id"].as_u64(), asked["id"].as_u64().map(|id| id + 1));
    let mode = std::fs::metadata(daemon.dir.join("secrets.jsonl")).unwrap().permissions().mode();
    assert_eq!(mode & 0o777, 0o600);
}

// "Log names the agent the walk finds"
#[test]
fn log_names_the_agent_the_walk_finds() {
    // A terminal with no `cmd` (a login `/bin/sh`), so the walk names the
    // member just below the shell, not the terminal's own child.
    let daemon = TestDaemon::start_with_dir(|cmd, dir| {
        let home = dir.join("home");
        std::fs::create_dir_all(&home).unwrap();
        cmd.env("TARMAC_OP", dir.join("op")).env("SHELL", "/bin/sh").env("HOME", home);
    });
    write_fake_op(&daemon.dir, &item_fixtures());
    let mut app = daemon.connect_app_drained();
    app.spawn_term_with("T", &[], Spawn { login_shell: true, ..Spawn::default() });
    app.recv_output_containing("T", "$ ");
    let agent = daemon.dir.join("agent-x");
    std::os::unix::fs::symlink("/bin/zsh", &agent).unwrap();
    let (line, client) = client_line(&daemon, "T-1", &[get("T", &["op://v1/i1/k"])], 60);
    // `; true` keeps agent-x from exec-ing the client in its own place.
    app.type_line("T", &format!("'{}' -f -c \"{line}; true\" &", agent.display()));
    client.answer();
    let asked = &log_lines(&daemon)[0];
    assert_eq!(asked["proc"], "agent-x");
    assert_eq!(asked["argv"][0], "/usr/bin/nc");
}

fn is_term_secret(msg: &Msg, term_id: &str, want: Option<&str>) -> bool {
    matches!(msg, Msg::TermSecret { term_id: t, waiting } if t == term_id && waiting.as_deref() == want)
}

// "Waiting request marks its card"
#[test]
fn waiting_request_marks_its_card() {
    let mut fixtures = item_fixtures();
    fixtures["delay"] = json!(3);
    let daemon = daemon_with_op(&fixtures);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let sent = Instant::now();
    let client = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]);
    app.recv_until("the waiting mark", |m| is_term_secret(m, "T", Some("1Password")));
    assert!(sent.elapsed() >= proto::SECRET_MARK_AFTER, "marked after {:?}", sent.elapsed());
    assert!(!client.has_answer(), "the mark came after the answer");
    app.recv_until("the cleared mark", |m| is_term_secret(m, "T", None));
    assert_eq!(client.answer(), values(&["k-value"]));
}

// "Fast request sends no mark"
#[test]
fn fast_request_sends_no_mark() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer();
    assert!(none_within(&mut app, Duration::from_secs(3), |m| matches!(m, Msg::TermSecret { .. })));
}

// "Mark stays while a request of the terminal waits"
#[test]
fn mark_stays_while_a_request_of_the_terminal_waits() {
    let mut fixtures = item_fixtures();
    fixtures["delay"] = json!(3);
    let daemon = daemon_with_op(&fixtures);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]);
    term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/password"])]);
    app.recv_until("the waiting mark", |m| is_term_secret(m, "T", Some("1Password")));
    app.recv_until("the cleared mark", |m| is_term_secret(m, "T", None));
    // Each fake `op` records its end before it answers; the clear may pass
    // the clients' answers, but not the second call's end.
    let ends = std::fs::read_to_string(daemon.dir.join("op-calls.jsonl")).unwrap().matches(r#""event": "end""#).count();
    assert_eq!(ends, 2, "the mark was cleared while a request waited");
}

// "Requests in one terminal wait in turn"
#[test]
fn requests_in_one_terminal_wait_in_turn() {
    let mut fixtures = item_fixtures();
    fixtures["delay"] = json!(1);
    let daemon = daemon_with_op(&fixtures);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let a = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]);
    let b = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/password"])]);
    a.answer();
    b.answer();
    let text = std::fs::read_to_string(daemon.dir.join("op-calls.jsonl")).unwrap();
    let events: Vec<String> =
        text.lines().map(|l| serde_json::from_str::<Value>(l).unwrap()["event"].to_string()).collect();
    assert_eq!(events, [r#""start""#, r#""end""#, r#""start""#, r#""end""#], "the calls overlapped");
}

/// A daemon whose `op` limit is `op_wait_ms` (its own wait is 2 s more).
fn daemon_with_op_wait(fixtures: &Value, op_wait_ms: u64) -> TestDaemon {
    let daemon = TestDaemon::start_with_dir(|cmd, dir| {
        cmd.env("TARMAC_OP", dir.join("op")).env("TARMAC_SECRET_OP_WAIT_MS", op_wait_ms.to_string());
    });
    write_fake_op(&daemon.dir, fixtures);
    daemon
}

// "Queued request times out in the queue"
#[test]
fn queued_request_times_out_in_the_queue() {
    let daemon = daemon_with_op_wait(&json!({"hang": true}), 1000);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let clients = [
        term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]),
        term.send(&daemon, &mut app, &[get("T", &["op://v/i/b"])]),
    ];
    // The `ack` is sent on arrival, so its sight starts each request's time.
    let mut acked = [None, None];
    let mut answered = [None, None];
    let deadline = Instant::now() + LONG;
    while answered.iter().any(Option::is_none) {
        assert!(Instant::now() < deadline, "no answers in {LONG:?}");
        for (i, client) in clients.iter().enumerate() {
            let got = client.got();
            if got >= 1 && acked[i].is_none() {
                acked[i] = Some(Instant::now());
            }
            if got >= 2 && answered[i].is_none() {
                answered[i] = Some(Instant::now());
            }
        }
        std::thread::sleep(Duration::from_millis(10));
    }
    assert_eq!(clients[0].answer(), err("1Password did not answer in 1 s"));
    let second = clients[1].answer();
    assert!(
        [err("1Password did not answer in 1 s"), err("another request of this terminal is waiting for 1Password")]
            .contains(&second),
        "{second:?}"
    );
    let daemon_wait = Duration::from_secs(3);
    for i in 0..2 {
        let took = answered[i].unwrap() - acked[i].unwrap();
        assert!(
            took < daemon_wait,
            "request {i} was answered {took:?} after its ack; calls {}; log {:?}; acked {acked:?} answered {answered:?}",
            std::fs::read_to_string(daemon.dir.join("op-calls.jsonl")).unwrap_or_default(),
            log_lines(&daemon)
        );
    }
}

// "Helper ends with its terminal"
#[test]
fn helper_ends_with_its_terminal() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut closed = Term::new(&daemon, &mut app, "A");
    closed.send(&daemon, &mut app, &[get("A", &["op://v1/i1/k"])]).answer();
    let mut exited = Term::new(&daemon, &mut app, "B");
    exited.send(&daemon, &mut app, &[get("B", &["op://v1/i1/k"])]).answer();
    let helpers: Vec<i64> = op_calls(&daemon).iter().map(|c| c["ppid"].as_i64().unwrap()).collect();
    app.send(&Msg::TermClose { term_id: "A".into() });
    gone_within_reading(&mut app, helpers[0], Duration::from_secs(2));
    app.type_line("B", "kill -9 $$");
    gone_within_reading(&mut app, helpers[1], Duration::from_secs(2));
}

// "Helpers started at once end with their terminals"
#[test]
fn helpers_started_at_once_end_with_their_terminals() {
    let mut fixtures = item_fixtures();
    fixtures["delay"] = json!(0.5);
    let daemon = daemon_with_op(&fixtures);
    let mut app = daemon.connect_app_drained();
    let mut a = Term::new(&daemon, &mut app, "A");
    let mut b = Term::new(&daemon, &mut app, "B");
    let first = [
        a.send(&daemon, &mut app, &[get("A", &["op://v1/i1/k"])]),
        b.send(&daemon, &mut app, &[get("B", &["op://v1/i1/k"])]),
    ];
    first.iter().for_each(|c| assert_eq!(c.answer(), values(&["k-value"])));
    let parents: Vec<i64> = op_calls(&daemon).iter().map(|c| c["ppid"].as_i64().unwrap()).collect();
    app.send(&Msg::TermClose { term_id: "A".into() });
    let deadline = Instant::now() + Duration::from_secs(2);
    // The app is read while it waits, as a real app is: unread output would
    // hold terminal A's exit until the daemon drops the app.
    while parents.iter().all(|p| alive(*p)) {
        assert!(Instant::now() < deadline, "no helper ended with terminal A");
        app.log_for(&mut FrameLog::default(), Duration::from_millis(20));
    }
    assert_eq!(b.send(&daemon, &mut app, &[get("B", &["op://v1/i1/password"])]).answer(), values(&["s3cret-value"]));
    assert_eq!(parents.iter().filter(|p| alive(**p)).count(), 1, "terminal B's helper still runs");
}

// "Helper ends with the daemon"
#[test]
fn helper_ends_with_the_daemon() {
    let mut daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    for id in ["A", "B"] {
        Term::new(&daemon, &mut app, id).send(&daemon, &mut app, &[get(id, &["op://v1/i1/k"])]).answer();
    }
    let helpers: Vec<i64> = op_calls(&daemon).iter().map(|c| c["ppid"].as_i64().unwrap()).collect();
    daemon.child.kill().unwrap();
    daemon.child.wait().unwrap();
    for helper in helpers {
        gone_within(helper, Duration::from_secs(2));
    }
}

// "Busy helper ends its op call with the daemon"
#[test]
fn busy_helper_ends_its_op_call_with_the_daemon() {
    let mut daemon = daemon_with_op(&json!({"hang": true}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let call = op_calls_n(&daemon, 1)[0].clone();
    let _reap = Reap(vec![pid_of(&call, "ppid"), pid_of(&call, "pid")]);
    daemon.child.kill().unwrap();
    daemon.child.wait().unwrap();
    gone_within(pid_of(&call, "pid"), Duration::from_secs(2));
}

// "Idle helper that died is replaced"
#[test]
fn idle_helper_that_died_is_replaced() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    assert_eq!(term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer(), values(&["k-value"]));
    let helper = pid_of(&op_calls(&daemon)[0], "ppid");
    let reap = Reap(vec![helper]);
    reap.signal(helper, libc::SIGKILL);
    gone_within(helper, Duration::from_secs(2));
    assert_eq!(term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer(), values(&["k-value"]));
    assert_ne!(pid_of(&op_calls(&daemon)[1], "ppid"), helper);
    assert_eq!(log_events(&daemon, 4), ["asked", "ok", "asked", "ok"]);
}

/// The fake `op` calls, `start` lines only, once there are `n`.
fn op_calls_n(daemon: &TestDaemon, n: usize) -> Vec<Value> {
    let deadline = Instant::now() + LONG;
    loop {
        let calls = op_calls(daemon);
        if calls.len() >= n {
            return calls;
        }
        assert!(Instant::now() < deadline, "the fake op saw {calls:?}, not {n} calls");
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn pid_of(call: &Value, key: &str) -> i64 {
    call[key].as_i64().unwrap()
}

// "Client that leaves ends the op call"
#[test]
fn client_that_leaves_ends_the_op_call() {
    let daemon = daemon_with_op(&json!({"hang": true}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    app.recv_until("the waiting mark", |m| is_term_secret(m, "T", Some("1Password")));
    let op = pid_of(&op_calls_n(&daemon, 1)[0], "pid");
    app.type_line("T", "kill %1");
    gone_within(op, Duration::from_secs(2));
    app.recv_until("the cleared mark", |m| is_term_secret(m, "T", None));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
}

// "Helper outlives an ended op call"
#[test]
fn helper_outlives_an_ended_op_call() {
    let daemon = daemon_with_op(&json!({"hang": true}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let first = op_calls_n(&daemon, 1)[0].clone();
    app.type_line("T", "kill %1");
    gone_within(pid_of(&first, "pid"), Duration::from_secs(2));
    write_fake_op(&daemon.dir, &item_fixtures());
    let client = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]);
    assert_eq!(client.answer(), values(&["k-value"]));
    assert_eq!(pid_of(&op_calls(&daemon)[1], "ppid"), pid_of(&first, "ppid"));
}

// "Dead helper is replaced"
#[test]
fn dead_helper_is_replaced() {
    let daemon = daemon_with_op(&json!({"hang": true}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let client = term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let call = op_calls_n(&daemon, 1)[0].clone();
    let helper = pid_of(&call, "ppid");
    // The op call of a killed helper runs on: the guard ends it.
    let reap = Reap(vec![helper, pid_of(&call, "pid")]);
    reap.signal(helper, libc::SIGKILL);
    assert_eq!(client.answer(), err("the 1Password helper of this terminal ended"));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
    write_fake_op(&daemon.dir, &item_fixtures());
    let next = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]);
    assert_eq!(next.answer(), values(&["k-value"]));
    assert_ne!(pid_of(&op_calls(&daemon)[1], "ppid"), helper);
}

// "Mark is sent again on reconnect"
#[test]
fn mark_is_sent_again_on_reconnect() {
    let daemon = daemon_with_op(&json!({"hang": true}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    app.recv_until("the waiting mark", |m| is_term_secret(m, "T", Some("1Password")));
    app.create_board("board-1");
    let mut again = daemon.connect_app();
    let mut restored = false;
    again.recv_until("the mark after the restore", |m| {
        restored |= matches!(m, Msg::Restore { .. });
        is_term_secret(m, "T", Some("1Password"))
    });
    assert!(restored, "the mark came before the restore");
}

// "No value reaches any log"
#[test]
fn no_value_reaches_any_log() {
    const CANARY: &str = "CANARY-7f3a91";
    let mut daemon = TestDaemon::start_with_dir(|cmd, dir| {
        cmd.env("TARMAC_OP", dir.join("op")).stderr(std::process::Stdio::piped());
    });
    let mut stderr = daemon.child.stderr.take().unwrap();
    let reader = std::thread::spawn(move || {
        let mut text = String::new();
        std::io::Read::read_to_string(&mut stderr, &mut text).unwrap();
        text
    });
    write_fake_op(&daemon.dir, &json!({"values": {"op://v/i/a": CANARY}}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    assert_eq!(term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]).answer(), values(&[CANARY]));
    write_fake_op(&daemon.dir, &json!({"stdout": CANARY, "fail": "[ERROR] denied"}));
    let failed = term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]).answer();
    assert_eq!(failed, err("1Password: [ERROR] denied"));
    let mut raw = Conn::hello(&daemon.sock, "cli");
    raw.send(&Msg::SecretOk { values: vec![SecretValue(CANARY.as_bytes().to_vec())] });
    raw.send(&Msg::TermsList);
    raw.recv(Instant::now() + LONG, "the terms after the stray secret_ok");
    // SIGTERM, not a kill: the daemon saves state.json at its end.
    // SAFETY: kill(2) on the daemon this test started.
    unsafe { libc::kill(libc::pid_t::try_from(daemon.child.id()).unwrap(), libc::SIGTERM) };
    let _ = daemon.child.wait();
    let stderr = reader.join().unwrap();
    assert!(stderr.contains("ignoring unexpected cli message: SecretOk"), "the stray frame was not logged");
    for (name, text) in [
        ("stderr", stderr),
        ("secrets.jsonl", std::fs::read_to_string(daemon.dir.join("secrets.jsonl")).unwrap()),
        ("state.json", std::fs::read_to_string(daemon.dir.join("state.json")).unwrap()),
    ] {
        assert!(!text.contains(CANARY), "the value is in {name}");
    }
}

// "Client environment is not logged"
#[test]
fn client_environment_is_not_logged() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    app.type_line("T", "export TARMAC_TEST_CANARY=canary-env-5c2e");
    term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer();
    let log = std::fs::read_to_string(daemon.dir.join("secrets.jsonl")).unwrap();
    assert!(log.contains("/usr/bin/nc"), "the argv is in the log");
    assert!(!log.contains("canary-env-5c2e"), "the environment is in the log");
}

// "Caller outside the terminal is refused"
#[test]
fn caller_outside_the_terminal_is_refused() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut a = Term::new(&daemon, &mut app, "A");
    Term::new(&daemon, &mut app, "B");
    let mut cli = Conn::hello(&daemon.sock, "cli");
    cli.send(&get("B", &["op://v1/i1/k"]));
    assert_eq!(cli.recv(Instant::now() + LONG, "ack"), Msg::Ack);
    assert_eq!(cli.recv(Instant::now() + LONG, "err"), err("this process is not in terminal B"));
    let client = a.send(&daemon, &mut app, &[get("B", &["op://v1/i1/k"])]);
    assert_eq!(client.answer(), err("this process is not in terminal B"));
    assert!(op_calls(&daemon).is_empty());
    assert!(helpers_of(&daemon).is_empty(), "{:?}", helpers_of(&daemon));
    assert_eq!(log_events(&daemon, 2), ["refused", "refused"]);
}

// "Unknown terminal is refused"
#[test]
fn unknown_terminal_is_refused() {
    let daemon = daemon_with_op(&item_fixtures());
    let before = utc_now();
    assert_eq!(one(&daemon, get("nobody", &["op://v1/i1/k"])), err("unknown terminal: nobody"));
    let after = utc_now();
    let refused = &log_lines(&daemon)[0];
    assert_eq!(refused["event"], "refused");
    let at = refused["at"].as_str().unwrap();
    assert!(before.as_str() <= at && at <= after.as_str(), "{at} is not between {before} and {after}");
    assert_eq!(refused["term"], "nobody");
    assert!(refused.get("board").is_none(), "{refused}");
}

// "Several secret fields are refused"
#[test]
fn several_secret_fields_are_refused() {
    let daemon = daemon_with_op(&item_fixtures());
    let answer = one(&daemon, get("T", &["op://i3"]));
    assert_eq!(answer, err("item i3 has 2 secret fields: a, b\nname one, as in op://v9/i3/a"));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
}

// "Item with no secret field is refused"
#[test]
fn item_with_no_secret_field_is_refused() {
    let daemon = daemon_with_op(&item_fixtures());
    assert_eq!(one(&daemon, get("T", &["op://i4"])), err("item i4 has no secret field"));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
}

// "Bad reference is refused before op"
#[test]
fn bad_reference_is_refused_before_op() {
    let daemon = daemon_with_op(&item_fixtures());
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let run = term.send(&daemon, &mut app, &[get("T", &["op://v/i}}/f"])]).answer();
    assert_eq!(run, err("op://v/i}}/f: not a reference that Tarmac takes"));
    let listed = term.send(&daemon, &mut app, &[list("T", Some("op://a/b/c"))]).answer();
    assert_eq!(listed, err("op://a/b/c: not a reference that Tarmac takes"));
    assert_eq!(log_events(&daemon, 2), ["refused", "refused"]);
    assert!(op_calls(&daemon).is_empty());
}

// "Run with no reference is refused" (the daemon's side)
#[test]
fn run_with_no_reference_is_refused_by_the_daemon() {
    let daemon = daemon_with_op(&item_fixtures());
    assert_eq!(one(&daemon, get("T", &[])), err("no op:// reference in the environment"));
}

// "Missing op is reported"
#[test]
fn missing_op_is_reported() {
    let daemon = TestDaemon::start_with_dir(|cmd, dir| {
        cmd.env("TARMAC_OP", dir.join("no-op"));
    });
    let path = daemon.dir.join("no-op");
    let want = format!("1Password CLI not found (looked in {})", path.display());
    assert_eq!(one(&daemon, get("T", &["op://v/i/a"])), err(&want));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
}

// "Op failure is passed on"
#[test]
fn op_failure_is_passed_on() {
    let daemon = daemon_with_op(&json!({"fail": "[ERROR] denied"}));
    assert_eq!(one(&daemon, get("T", &["op://v/i/a"])), err("1Password: [ERROR] denied"));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
    assert!(!std::fs::read_to_string(daemon.dir.join("secrets.jsonl")).unwrap().contains("denied"));
}

// "Op that never answers is ended"
#[test]
fn op_that_never_answers_is_ended() {
    // 3 s, not 1: under a loaded test run the fake op may take over 1 s to
    // start, and it would be ended before it records its call.
    let daemon = daemon_with_op_wait(&json!({"hang": true}), 3000);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let client = term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let call = op_calls_n(&daemon, 1)[0].clone();
    let answer = client.answer();
    assert!(matches!(&answer, Msg::Err { msg } if msg.starts_with("1Password did not answer in")), "{answer:?}");
    gone_within(pid_of(&call, "pid"), Duration::from_secs(2));
    assert_eq!(log_events(&daemon, 2), ["asked", "failed"]);
    write_fake_op(&daemon.dir, &item_fixtures());
    assert_eq!(term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer(), values(&["k-value"]));
    assert_eq!(pid_of(&op_calls(&daemon)[1], "ppid"), pid_of(&call, "ppid"), "the helper was replaced");
}

// "Unwritable log refuses the request"
#[test]
fn unwritable_log_refuses_the_request() {
    let daemon = daemon_with_op(&item_fixtures());
    std::fs::create_dir(daemon.dir.join("secrets.jsonl")).unwrap();
    let answer = one(&daemon, get("T", &["op://v1/i1/k"]));
    assert!(matches!(&answer, Msg::Err { msg } if msg.starts_with("cannot write the secret log:")), "{answer:?}");
    assert!(op_calls(&daemon).is_empty());
}

// "Unread app does not delay the answer"
#[test]
fn unread_app_does_not_delay_the_answer() {
    let mut fixtures = item_fixtures();
    fixtures["delay"] = json!(3);
    let daemon = daemon_with_op(&fixtures);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    // Output that the app never reads: its socket and its frame queue fill.
    app.type_line("T", "head -c 4000000 /dev/zero | tr '\\0' x &");
    let client = term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]);
    let took = client.ack_to_answer();
    assert!(took < Duration::from_secs(6), "answered {took:?} after the ack");
    assert_eq!(client.answer(), values(&["k-value"]));
}

// "Queued client that leaves asks nothing"
#[test]
fn queued_client_that_leaves_asks_nothing() {
    let daemon = daemon_with_op(&json!({"hang": true}));
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let first = op_calls_n(&daemon, 1)[0].clone();
    let queued = term.send(&daemon, &mut app, &[get("T", &["op://v/i/b"])]);
    let deadline = Instant::now() + LONG;
    while queued.got() < 1 {
        assert!(Instant::now() < deadline, "no ack for the queued request");
        std::thread::sleep(Duration::from_millis(10));
    }
    app.type_line("T", "kill %2");
    let left = Instant::now();
    assert_eq!(log_events(&daemon, 3), ["asked", "asked", "failed"]);
    assert!(
        left.elapsed() < Duration::from_secs(2),
        "the queued request ended {:?} after its client left",
        left.elapsed()
    );
    app.type_line("T", "kill %1");
    gone_within(pid_of(&first, "pid"), Duration::from_secs(2));
    std::thread::sleep(Duration::from_millis(500));
    assert_eq!(op_calls(&daemon).len(), 1, "the request whose client left asked op");
}

/// Processes this test signals, killed when it ends, even by a failed
/// assert: a stopped helper holds the test binary's stderr open.
struct Reap(Vec<i64>);

impl Reap {
    fn signal(&self, pid: i64, sig: libc::c_int) {
        assert!(self.0.contains(&pid));
        // SAFETY: kill(2) on a process this test's daemon started.
        unsafe { libc::kill(libc::pid_t::try_from(pid).unwrap(), sig) };
    }
}

impl Drop for Reap {
    fn drop(&mut self) {
        for &pid in &self.0 {
            if alive(pid) {
                self.signal(pid, libc::SIGKILL);
            }
        }
    }
}

/// The fake `op` call and the helper of a request that `op` holds, with the
/// helper stopped.
fn stopped_call(daemon: &TestDaemon) -> (Value, Reap) {
    let call = op_calls_n(daemon, 1)[0].clone();
    let reap = Reap(vec![pid_of(&call, "ppid"), pid_of(&call, "pid")]);
    reap.signal(pid_of(&call, "ppid"), libc::SIGSTOP);
    (call, reap)
}

// "Stopped helper is answered at the daemon wait"
#[test]
fn stopped_helper_is_answered_at_the_daemon_wait() {
    let daemon = daemon_with_op_wait(&json!({"hang": true}), 1000);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let client = term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let (call, _reap) = stopped_call(&daemon);
    let took = client.ack_to_answer();
    assert_eq!(client.answer(), err("1Password did not answer in 1 s"));
    assert!(took < Duration::from_millis(3500), "answered {took:?} after the ack; the daemon's wait is 3 s");
    let helper = pid_of(&call, "ppid");
    gone_within(helper, Duration::from_secs(4));
    write_fake_op(&daemon.dir, &item_fixtures());
    assert_eq!(term.send(&daemon, &mut app, &[get("T", &["op://v1/i1/k"])]).answer(), values(&["k-value"]));
    assert_ne!(pid_of(&op_calls(&daemon)[1], "ppid"), helper);
}

// "Request still queued at its time gets the queue error"
#[test]
fn request_still_queued_at_its_time_gets_the_queue_error() {
    let daemon = daemon_with_op_wait(&json!({"hang": true}), 1000);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    let first = term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    let _reap = stopped_call(&daemon).1;
    let queued = term.send(&daemon, &mut app, &[get("T", &["op://v/i/b"])]);
    let took = queued.ack_to_answer();
    assert_eq!(queued.answer(), err("another request of this terminal is waiting for 1Password"));
    assert!(took < Duration::from_millis(2500), "answered {took:?} after the ack; its queue time is 2 s");
    first.answer();
    assert_eq!(op_calls(&daemon).len(), 1);
}

// "Queued call gets only the time left"
#[test]
fn queued_call_gets_only_the_time_left() {
    let daemon = daemon_with_op_wait(&json!({"hang": true}), 3000);
    let mut app = daemon.connect_app_drained();
    let mut term = Term::new(&daemon, &mut app, "T");
    term.send(&daemon, &mut app, &[get("T", &["op://v/i/a"])]);
    op_calls_n(&daemon, 1);
    let queued = term.send(&daemon, &mut app, &[get("T", &["op://v/i/b"])]);
    let took = queued.ack_to_answer();
    assert_eq!(queued.answer(), err("1Password did not answer in 3 s"));
    assert!(took < Duration::from_millis(4600), "answered {took:?} after the ack; its call must end at 4 s");
}

// "Helper keeps no inherited descriptor"
#[test]
fn helper_keeps_no_inherited_descriptor() {
    use std::os::unix::process::CommandExt;
    let mut ends = [0; 2];
    // SAFETY: pipe(2) writes two descriptors into `ends`.
    assert_eq!(unsafe { libc::pipe(ends.as_mut_ptr()) }, 0);
    let [read, write] = ends;
    for fd in ends {
        // SAFETY: fcntl(2) on a descriptor this test owns; close-on-exec keeps
        // it from the processes that other tests start at the same time.
        unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) };
    }
    let mut helper = std::process::Command::new(env!("CARGO_BIN_EXE_tarmacd"));
    helper
        .arg("secret-helper")
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::piped());
    // SAFETY: fcntl(2) in the child only: the write end is inherited as a
    // daemon's pipe that was made while the helper forked would be.
    unsafe {
        helper.pre_exec(move || {
            libc::fcntl(write, libc::F_SETFD, 0);
            Ok(())
        });
    }
    let mut helper = helper.spawn().unwrap();
    // SAFETY: closes this test's own copy of the write end.
    unsafe { libc::close(write) };
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut byte = 0u8;
        // SAFETY: read(2) of one byte into `byte`, from the test's read end.
        let n = unsafe { libc::read(read, (&raw mut byte).cast(), 1) };
        let _ = tx.send(n);
    });
    let eof = rx.recv_timeout(Duration::from_secs(5));
    let running = helper.try_wait().unwrap().is_none();
    let mut stderr = helper.stderr.take().unwrap();
    // SAFETY: fcntl(2) on the test's own read end of the helper's stderr.
    unsafe { libc::fcntl(std::os::fd::AsRawFd::as_raw_fd(&stderr), libc::F_SETFL, libc::O_NONBLOCK) };
    let stderr_open =
        std::io::Read::read(&mut stderr, &mut [0u8; 1]).is_err_and(|e| e.kind() == std::io::ErrorKind::WouldBlock);
    let _ = helper.kill();
    let _ = helper.wait();
    assert_eq!(eof, Ok(0), "the helper keeps the inherited write end open");
    assert!(running, "the helper ended, so its EOF proves nothing");
    assert!(stderr_open, "the helper closed its stderr, where its errors go");
}
