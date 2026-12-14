use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use tarmac_protocol::{self as proto, Msg};

mod common;
use common::{Double, Report, Streamer, hello_ok, scratch, tarmac, tarmac_at};

/// `open`'s no-answer line: every daemon answers `open`, so it names no reason.
const NO_ANSWER: &str = "tarmac: no answer from the daemon in 5 s\n";

/// A daemon double for `open`: it does the handshake, records the `Open` path,
/// then answers `reply`.
struct OpenDaemon(Double);

impl OpenDaemon {
    fn start(reply: Msg) -> Self {
        OpenDaemon(Double::start("tarmacd.sock", move |peer| {
            let hello_ok = proto::encode(&hello_ok(None, None, None, None)).unwrap();
            if peer.read().is_none() || !peer.write(&hello_ok) {
                return;
            }
            if peer.read().is_some() {
                peer.write(&proto::encode(&reply).unwrap());
            }
        }))
    }

    fn open(&self, path: &str) -> Report {
        Report::of(tarmac_at(&self.0.sock).args(["open", path]))
    }

    fn open_in(&self, cwd: &Path, path: &str) -> Report {
        Report::of(tarmac_at(&self.0.sock).current_dir(cwd).args(["open", path]))
    }

    fn opened(&self) -> Option<String> {
        self.0.frames().iter().find_map(|p| match proto::decode(p) {
            Ok(Msg::Open { path, .. }) => Some(path),
            _ => None,
        })
    }
}

#[test]
fn help_exits_zero_and_documents_open() {
    let out = Report::of(tarmac().arg("--help"));
    assert!(out.status.success());
    assert!(out.stdout.contains("tarmac open <path>"));
    assert!(out.stdout.contains("TARMAC_SOCKET"));
}

/// `--help` with success, whose text holds each of `phrases`.
#[track_caller]
fn help_containing(phrases: &[&str]) -> Report {
    let out = Report::of(tarmac().arg("--help"));
    assert!(out.status.success());
    for phrase in phrases {
        assert!(out.stdout.contains(phrase), "{phrase}: {}", out.stdout);
    }
    out
}

// Spec 2611.0003: the verb, both of its modes, and its exit status.
#[test]
fn help_documents_push() {
    let out = Report::of(tarmac().arg("--help"));
    assert!(out.status.success());
    assert!(out.stdout.contains("tarmac push <path> <json>"), "{}", out.stdout);
    assert!(out.stdout.contains("tarmac push <path> -"), "{}", out.stdout);
    assert!(out.stdout.contains("as a `tarmac:push` on `window`"), "{}", out.stdout);
    assert!(out.stdout.contains("1  the daemon refused an open, a push"), "{}", out.stdout);
}

// Spec 2611.0009: the verb, its three forms, and its exit status.
#[test]
fn help_documents_report() {
    let out = help_containing(&[
        "tarmac report blocked [\"<text>\"]",
        "tarmac report done [\"<text>\"]",
        "tarmac report clear",
    ]);
    assert!(out.stdout.contains("TARMAC_TERM_ID"), "{}", out.stdout);
    assert!(out.stdout.contains("1  the daemon refused an open, a push or a report"), "{}", out.stdout);
}

// Spec 2611.0011: the verb, its two forms, and its exit status.
#[test]
fn help_documents_resume() {
    let out = help_containing(&["tarmac resume set \"<command>\"", "tarmac resume clear"]);
    assert!(out.stdout.contains("or a resume, no daemon is running"), "{}", out.stdout);
    assert!(out.stdout.contains("`report` or `resume` ran outside a"), "{}", out.stdout);
}

// Spec 2612.0003: after a restart the command runs by itself, with no key.
#[test]
fn help_says_a_resume_command_runs_by_itself_after_a_restart() {
    let out = help_containing(&["run a command in this terminal after a restart", "runs it there by itself"]);
    assert!(!out.stdout.contains("press Return"), "{}", out.stdout);
    assert!(!GUIDE.contains("restore card"), "{GUIDE}");
    assert!(GUIDE.contains("with no key press"), "{GUIDE}");
}

// Spec 2611.0012: the three verbs, `--term` with no doc changes, and 124.
#[test]
fn help_documents_terms_events_and_wait() {
    help_containing(&[
        "tarmac terms",
        "tarmac events [--term ID] [--kind exit,bell,changed,report]",
        "tarmac wait --exit ID | --bell ID | --report blocked|done --term ID",
        "tarmac wait --changed PATH [--settle MS]",
        "`--term` alone gives no `changed` events",
        "`terms`, `events` or `wait` was refused",
        "124  tarmac wait timed out",
    ]);
}

// Spec 2611.0010: the four forms, what install writes, and the exit status of run.
#[test]
fn help_documents_hooks() {
    help_containing(&[
        "tarmac hooks install",
        "tarmac hooks uninstall",
        "tarmac hooks status",
        "tarmac hooks run <agent>",
        "tarmac hooks run claude || true",
        "settings.local.json",
        ".tarmac-backup",
        "`tarmac hooks run` always exits 0",
    ]);
}

#[test]
fn no_args_exits_with_usage_error() {
    let out = Report::of(&mut tarmac());
    assert_eq!(out.code(), Some(2));
}

#[test]
fn unknown_command_exits_with_usage_error() {
    let out = Report::of(tarmac().arg("frobnicate"));
    assert_eq!(out.code(), Some(2));
    assert!(out.stderr.contains("unknown command"));
}

// "CLI without daemon says no daemon running": the daemon owns the missing-file text; the cli relays it.
#[test]
fn missing_file_is_a_clear_one_line_error() {
    let daemon = OpenDaemon::start(Msg::Err {
        msg: "cannot open /definitely/not/here.md: No such file or directory (os error 2)".into(),
    });
    let out = daemon.open("/definitely/not/here.md");
    assert_eq!(out.code(), Some(1));
    assert!(out.one_stderr_line().contains("cannot open"));
    assert_eq!(daemon.opened().as_deref(), Some("/definitely/not/here.md"));
}

// "CLI without daemon says no daemon running": with no file-system call in the cli, no daemon is what it reports.
#[test]
fn missing_file_with_no_daemon_says_no_daemon() {
    let out = Report::of(tarmac().args(["open", "/definitely/not/here.md"]));
    assert_eq!(out.code(), Some(1));
    assert!(out.one_stderr_line().contains("no tarmac daemon running"), "got: {}", out.stderr);
}

// "CLI sends the symlinked path as given": the path is sent as given, not resolved through the symlink.
#[test]
fn open_sends_a_symlinked_path_as_given() {
    let dir = scratch();
    std::fs::create_dir(dir.join("real")).unwrap();
    std::fs::write(dir.join("real/a.md"), "# hi\n").unwrap();
    std::os::unix::fs::symlink(dir.join("real"), dir.join("link")).unwrap();
    let given = dir.join("link/a.md").to_str().unwrap().to_string();

    let daemon = OpenDaemon::start(Msg::Ack);
    let out = daemon.open(&given);

    assert_eq!(out.code(), Some(0), "stderr: {}", out.stderr);
    assert_eq!(daemon.opened().as_deref(), Some(given.as_str()));
    assert_eq!(out.stdout, format!("opened {given}\n"));
}

// "CLI sends relative path as absolute": getcwd gives /private/var for /var.
#[test]
fn open_makes_a_relative_path_absolute_against_the_cwd() {
    let dir = scratch();
    let expected = std::fs::canonicalize(&dir).unwrap().join("rel/a.md").to_str().unwrap().to_string();

    let daemon = OpenDaemon::start(Msg::Ack);
    let out = daemon.open_in(&dir, "rel/a.md");

    assert_eq!(out.code(), Some(0), "stderr: {}", out.stderr);
    assert_eq!(daemon.opened().as_deref(), Some(expected.as_str()));
    assert_eq!(out.stdout, format!("opened {expected}\n"));
}

// "CLI prints daemon error as one line": the daemon's error text is relayed as one line, exit 1.
#[test]
fn open_relays_the_daemons_error_text() {
    let daemon = OpenDaemon::start(Msg::Err { msg: "cannot open /x: did not answer in 1s".into() });
    let out = daemon.open("/x");
    assert_eq!(out.code(), Some(1));
    assert_eq!(out.one_stderr_line(), "tarmac: cannot open /x: did not answer in 1s\n");
}

#[test]
fn no_daemon_is_a_clear_one_line_error() {
    let dir = scratch();
    let file = dir.join("doc.md");
    std::fs::write(&file, "# hi\n").unwrap();

    let out = Report::of(tarmac_at(dir.join("absent.sock")).args(["open", file.to_str().unwrap()]));
    assert_eq!(out.code(), Some(1));
    assert!(out.one_stderr_line().contains("no tarmac daemon running"));
}

// ---------------------------------------------------------------- tarmac skill
// `skill` is a pure local file verb: every test below pins HOME (and clears
// CLAUDE_CONFIG_DIR) to a scratch dir so nothing can reach the real `~`.

fn claude_skill(root: &Path) -> PathBuf {
    root.join(".claude/skills/tarmac/SKILL.md")
}

fn codex_skill(root: &Path) -> PathBuf {
    root.join(".agents/skills/tarmac/SKILL.md")
}

fn skill_in(home: &Path) -> Command {
    let mut cmd = tarmac();
    cmd.env("HOME", home).env_remove("CLAUDE_CONFIG_DIR").arg("skill");
    cmd
}

fn install(home: &Path) -> Report {
    Report::of(skill_in(home).arg("install"))
}

#[test]
fn skill_prints_the_guide_with_no_frontmatter() {
    let home = scratch();
    let out = Report::of(&mut skill_in(&home));
    assert!(out.status.success());
    let text = &out.stdout;
    assert!(text.starts_with("# Tarmac for coding agents\n"), "got: {:?}", &text[..40.min(text.len())]);
    assert!(text.contains("tarmac open <path>"));
    assert!(text.contains("tarmac-zoom"));
}

const GUIDE: &str = include_str!("../src/GUIDE.md");

/// `tarmac skill` with HOME at `home` and the working directory at a scratch
/// dir of its own, so the project scope it checks holds no copy.
fn guide_in(home: &Path) -> Report {
    Report::of(skill_in(home).current_dir(scratch()))
}

#[track_caller]
fn assert_guide_only(out: &Report) {
    assert_eq!((out.code(), out.stdout.as_str(), out.stderr.as_str()), (Some(0), GUIDE, ""));
}

#[test]
fn skill_names_a_stale_installed_copy_on_stderr_and_keeps_stdout_the_guide() {
    let home = scratch();
    let path = claude_skill(&home);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(&path, "---\nname: tarmac\ndescription: an older shim\n---\n").unwrap();

    let out = guide_in(&home);
    assert_eq!(out.code(), Some(0));
    assert_eq!(out.stdout, GUIDE);
    assert_eq!(
        out.one_stderr_line(),
        format!("tarmac: the installed skill at {} is out of date; run tarmac skill install\n", path.display())
    );
}

#[test]
fn skill_says_nothing_on_stderr_with_a_current_copy_or_none() {
    let home = scratch();
    assert_guide_only(&guide_in(&home));
    assert!(install(&home).status.success());
    assert_guide_only(&guide_in(&home));
}

#[test]
fn skill_without_home_prints_the_guide_and_nothing_else() {
    let out =
        Report::of(tarmac().env_remove("HOME").env_remove("CLAUDE_CONFIG_DIR").current_dir(scratch()).arg("skill"));
    assert_guide_only(&out);
}

#[test]
fn skill_never_talks_to_the_daemon() {
    let home = scratch();
    for args in [vec![], vec!["install"]] {
        let out = Report::of(skill_in(&home).env("TARMAC_SOCKET", home.join("absent.sock")).args(&args));
        assert_eq!(out.code(), Some(0), "skill {args:?} must not need a daemon");
    }
}

#[test]
fn install_writes_the_shim_to_every_target() {
    let home = scratch();
    let out = install(&home);
    assert!(out.status.success());

    let claude = claude_skill(&home);
    let codex = codex_skill(&home);
    for path in [&claude, &codex] {
        assert!(path.exists(), "{} was not written", path.display());
        assert!(out.stdout.contains(&path.display().to_string()), "install must report {}", path.display());
        let written = std::fs::read_to_string(path).unwrap();
        assert!(written.starts_with("---\nname: tarmac\ndescription: "), "{} has no frontmatter", path.display());
        // The shim points at the guide and carries none of it: a rule copied
        // here goes stale with the installed file.
        assert!(written.contains("`tarmac skill`"), "{} must name the verb that prints the guide", path.display());
        assert!(!written.contains("tarmac-zoom"), "{} carries the guide", path.display());
    }
}

#[test]
fn install_target_flag_narrows_to_one_agent() {
    let home = scratch();
    let out = Report::of(skill_in(&home).args(["install", "--target", "codex"]));
    assert!(out.status.success());
    assert!(codex_skill(&home).exists());
    assert!(!home.join(".claude").exists(), "claude-code must be untouched");
}

#[test]
fn install_claude_config_dir_displaces_the_home_default() {
    let home = scratch();
    let cfg = home.join("xdg-claude");
    let out = Report::of(tarmac().env("HOME", &home).env("CLAUDE_CONFIG_DIR", &cfg).args([
        "skill",
        "install",
        "--target",
        "claude-code",
    ]));
    assert!(out.status.success());
    assert!(cfg.join("skills/tarmac/SKILL.md").exists());
    assert!(!home.join(".claude").exists());
}

#[test]
fn install_project_scope_is_rooted_at_the_working_directory() {
    let home = scratch();
    let repo = home.join("repo");
    std::fs::create_dir_all(&repo).unwrap();
    let out = Report::of(skill_in(&home).current_dir(&repo).args(["install", "--scope", "project"]));
    assert!(out.status.success());
    assert!(claude_skill(&repo).exists());
    assert!(codex_skill(&repo).exists());
    assert!(!home.join(".claude").exists(), "project scope must not touch the user scope");
}

#[test]
fn install_is_idempotent() {
    let home = scratch();
    let path = claude_skill(&home);
    assert!(install(&home).status.success());
    let first = std::fs::read_to_string(&path).unwrap();
    assert!(install(&home).status.success());
    assert_eq!(std::fs::read_to_string(&path).unwrap(), first);
}

#[test]
fn dry_run_reports_every_path_and_writes_nothing() {
    let home = scratch();
    let out = Report::of(skill_in(&home).args(["install", "--dry-run"]));
    assert_eq!(out.code(), Some(0));
    assert!(out.stdout.contains(&claude_skill(&home).display().to_string()));
    assert!(out.stdout.contains(&codex_skill(&home).display().to_string()));
    assert!(!home.join(".claude").exists());
    assert!(!home.join(".agents").exists());
}

#[test]
fn one_unwritable_target_fails_without_denying_the_other() {
    let home = scratch();
    // A regular file where the config dir belongs: create_dir_all cannot pass.
    std::fs::write(home.join(".claude"), "not a directory").unwrap();

    let out = install(&home);
    assert_eq!(out.code(), Some(1));
    assert!(out.stderr.contains(".claude"), "the failure must name the path: {}", out.stderr);
    assert!(codex_skill(&home).exists(), "codex must still be installed when claude-code fails");
}

#[test]
fn skill_usage_errors_exit_two() {
    let home = scratch();
    for args in [
        vec!["frobnicate"],
        vec!["install", "--target", "cursor"],
        vec!["install", "--scope", "system"],
        vec!["install", "--target"],
        vec!["install", "extra"],
    ] {
        let out = Report::of(skill_in(&home).args(&args));
        assert_eq!(out.code(), Some(2), "skill {args:?} should be a usage error");
    }
}

#[test]
fn help_documents_the_skill_verb_too() {
    let out = Report::of(tarmac().arg("--help"));
    assert!(out.stdout.contains("tarmac skill"));
    assert!(out.stdout.contains("tarmac skill install"));
    // --help splices agents::FLAGS_USAGE; without this the interpolation could be
    // dropped and every other test would stay green.
    assert!(out.stdout.contains("--dry-run"), "--help must carry install's flags");
}

/// `open` on `sock`: exit 1 with `NO_ANSWER`, no sooner than 5 s.
#[track_caller]
fn assert_open_not_answered(sock: &Path) {
    let started = Instant::now();
    let out = Report::of(tarmac_at(sock).args(["open", "/tmp/a.md"]));

    assert_eq!((out.code(), out.stderr.as_str()), (Some(1), NO_ANSWER));
    assert!(started.elapsed() >= Duration::from_secs(5), "gave up after {:?}", started.elapsed());
}

// `open` words a time-out as no answer, in the handshake and after it.
#[test]
fn open_against_a_daemon_silent_to_hello_is_the_no_answer_line_after_5_s() {
    assert_open_not_answered(&Double::start("tarmacd.sock", |peer| peer.hold()).sock);
}

#[test]
fn open_against_a_daemon_that_never_answers_is_the_no_answer_line_after_5_s() {
    assert_open_not_answered(&Streamer::holding(vec![]).double.sock);
}
