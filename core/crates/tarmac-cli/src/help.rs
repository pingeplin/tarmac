//! The `--help` text. The `dev` family is a debug-build affordance, so a release
//! binary does not advertise it, as `README.md` and `GUIDE.md` do not. A release
//! `tarmac dev` still exits 1 with "driver unavailable": the verb is recognised,
//! just not advertised to someone who can never run it.

use crate::agents;

#[cfg(debug_assertions)]
const DEV_SOCKET: &str =
    " The dev driver's socket sits beside it as\ntarmac-dev.sock; override with TARMAC_DEV_SOCKET.";
#[cfg(not(debug_assertions))]
const DEV_SOCKET: &str = "";

#[cfg(debug_assertions)]
const DEV_USAGE: &str = "    tarmac dev <verb>       drive and inspect the running app (dev builds only)\n";
#[cfg(not(debug_assertions))]
const DEV_USAGE: &str = "";

#[cfg(debug_assertions)]
const DEV_HELP: &str = "`tarmac dev` talks to the app, not the daemon, over its own socket
(TARMAC_DEV_SOCKET). It exists so an agent or a script can drive and read the
cockpit without a keyboard, and it is available in dev builds only — a release
binary exits 1 with \"driver unavailable in release builds\".

{DEV_FORMS}
<card> is a terminal's term id or a doc's absolute path. dev board makes a board
active, or with --new makes one, and answers {\"board_id\": ...} with the board
that is active once the app has switched; snapshot then shows that board.
snapshot prints JSON on
stdout; every other verb prints a small JSON object describing what it observed.
A failing verb prints the app's JSON error on stderr and exits 1.

dev pan moves the board as a wheel pan does, by <dx> <dy> screen points the
content travels: a positive dx moves the content right, a positive dy moves it
down, so the viewport's centre moves by -dx/zoom, -dy/zoom. It answers the
viewport it ended at, {\"zoom\": ..., \"cx\": ..., \"cy\": ...}, named as in snapshot.

`dev press` is the one verb that reaches AppKit: it posts a native ⌘ chord
(cmd plus shift/alt/ctrl, then one lowercase letter or digit) to the cockpit
window, activating the app if it is not key, and the snapshot's quit_guard
reports what the ⌘Q guard did with it. A chord that would reach a native
terminate: item is refused. It steals focus, so keep your hands off other apps;
a ⌘Q --hold of 500 or more, two ⌘Q within 1 s, or --age past 2000 ms really
quit the app.

Three things `dev key` cannot do, by design rather than by omission:
  - ⌘C and ⌘V cannot be driven through `key`. They rely on WebKit's native
    Edit-menu action, which an untrusted dispatched event never triggers;
    `press` posts them, but nothing in the snapshot shows what they did.
  - A bare printable character is refused; use `tarmac dev type` for text.
    xterm stands aside for such a key, so dispatching one would send nothing.
  - `focus` and `key` go through the real mouse and key paths, so a program with
    mouse reporting on (Claude Code, vim) also receives a button-press report
    when a card is focused.

One combo leaves the cockpit somewhere else, which is worth knowing before a
scenario blames the next verb:
  - `contextmenu` right-clicks the last written cell to make a selection. xterm
    moves its helper textarea to 20x20 px under the cursor and refocuses it, and
    leaves it there; that is what makes the selection real, and a following
    `type` still lands.

`dev type` sends printable characters through the editing path — the one a real
keystroke takes — and control characters as key events: LF and CR are Enter, TAB
is Tab, ESC and DEL are Escape and Backspace, and 0x01-0x1a are the ctrl chords
they stand for, so 0x03 is ctrl+c. (0x00 and 0x1c-0x1f have no spelling in the
combo grammar and take the editing path like any other character.) Under a program that asked for every key as an escape code (kitty flag
8) the editing path would deliver each character twice, so `type` sends key
events for those too and its reply reports mode: key.

One trap comes with that mode: while flag 8 is set, `dev key <card> ctrl+c`
cannot interrupt a program that does not speak the kitty protocol. xterm encodes
it as an escape code instead of a raw 0x03, so the line discipline never raises
SIGINT; ctrl+d behaves the same. The flags also survive an app reload, because
the replayed scrollback re-applies them. If a program leaves them set, nothing
can be sent as raw bytes and the pop sequence has to come from the program side
— write it to that terminal's own tty, e.g.
`printf '\\033[>0u' > /dev/ttysNNN`.

";
#[cfg(not(debug_assertions))]
const DEV_HELP: &str = "";

const HELP_HEAD_FMT: &str = "\
tarmac — agent cockpit CLI

USAGE:
    tarmac open <path>      register a file with the running tarmac app
    tarmac push <path> <json>
                            send one JSON value to the loaded cards of an open doc
    tarmac push <path> -
                            send one JSON value per line of stdin, in order
    tarmac report blocked [\"<text>\"]
    tarmac report done [\"<text>\"]
    tarmac report clear
                            set or clear this terminal's report on its card
    tarmac resume set \"<command>\"
    tarmac resume clear
                            run a command in this terminal after a restart
    tarmac terms            list the live terminals, one JSON line each
    tarmac term new [--cwd DIR] \"<command>\"
                            open a terminal card that types the command
    tarmac capture <path> [-o <file>]
                            write a PNG of an open doc card, as the app draws it
    tarmac events [--term ID] [--kind exit,bell,changed,report]
                            print the daemon's facts as JSON lines
    tarmac wait --exit ID | --bell ID | --report blocked|done --term ID
    tarmac wait --changed PATH [--settle MS]
                            wait for one fact; each takes [--timeout MS]
    tarmac secret run -- <command> [<arg>...]
                            run a command with the op:// values of its environment
    tarmac secret list [op://<vault>[/<item>]]
                            list vaults, items or secret fields, never a value
    tarmac --version        report the cli, daemon, and app versions
    tarmac skill            print the agent-facing Tarmac guide
    tarmac skill install    install a SKILL.md that points coding agents at it
    tarmac hooks install   [--target claude-code|codex|all] [--scope user|project] [--dry-run]
    tarmac hooks uninstall [--target claude-code|codex|all] [--scope user|project] [--dry-run]
    tarmac hooks status
    tarmac hooks run <agent>
                            make Claude Code report blocked and done on its card
{DEV_USAGE}    tarmac --help           show this help

`tarmac open` is fire-and-forget: anything (you, an agent, a Makefile, a git
hook) can run it to surface a doc in the cockpit. A relative path works;
Tarmac checks the file.

`tarmac push` hands a value to an HTML card that is loaded now: the document
gets it as a `tarmac:push` on `window`, with the parsed value as `detail`.
Nothing is kept for a card that is not loaded. The doc must be open; the daemon
checks that the value is one JSON value. It prints nothing on success. With `-`
it reads stdin on one connection, skips blank lines, and names each refused line
on stderr (`line <n>: <reason>`) and goes on; it ends at a lost connection or
when the daemon does not answer in 5 s.

`tarmac report` runs inside a Tarmac terminal (it reads TARMAC_TERM_ID) and
says that the agent there is blocked or done, with an optional text of at most
280 characters; the card shows it as a chip. The report lasts while the process
that made it runs: the daemon finds that process, so a report from an agent's
hook ends when the agent exits. One typed at the prompt ends at the next
command that runs for longer than 750 ms. `clear` removes it. It prints
nothing on success.

`tarmac resume set` runs inside a Tarmac terminal and records the command that
resumes the agent session there, such as `claude --resume <id>`: one line of at
most 256 characters, with no control or invisible characters. It lasts while
the process that set it runs. If the daemon restarts first, the terminal comes
back in its folder and runs it there by itself, at the shell's first output;
keys typed before then are dropped. `clear` removes it. It prints nothing on
success.

`tarmac terms` prints one JSON line for each live terminal, in board order,
then by id as text (`t10` before `t2`):
{\"term\":\"t1\",\"board\":\"board-0\",\"cwd\":\"/w\",\"proc\":\"zsh\"}. `cwd` and `proc` are
the daemon's fresh reads of the foreground process, left out when it could not
read them. It is how a script outside a terminal names one.

`tarmac term new` opens a terminal card beside the calling terminal, on its
board (outside Tarmac, on the active board), and types the command into its
login shell, which stays after the command ends. The command is one line of at
most 4096 characters, with no control or invisible characters. The folder is
this one, or --cwd DIR, which a relative DIR is taken from. It prints
{\"term\":\"t9\"}. After \"the app did not answer\" the card can still open:
check `tarmac terms` before a retry.

`tarmac capture` asks the app for a PNG of the card of an open markdown or HTML
doc, at 2 px per board point, without showing, moving or focusing the card. It
writes <doc file name>.png in this folder, or -o FILE, through a temporary file
beside it, and prints
{\"file\":\"/w/doc.html.png\",\"board\":\"board-1\",\"width\":1196,\"height\":736,\"scale\":2,\"animating\":false}.
\"animating\":true means the page still moved when the picture was taken. A
board not shown since Tarmac started cannot be captured. It waits 10 s for the
daemon.

`tarmac events` prints a JSON line for each exit, bell, doc change and report,
as the daemon tells the app, until it is killed or the daemon goes (exit 1):
{\"event\":\"exit\",\"term\":\"t1\",\"code\":3,\"received_ms\":...}. `--term` keeps one
terminal and `--kind` some kinds; `--term` alone gives no `changed` events,
since a doc change has no terminal, and `--term` with `--kind changed` is a
usage error. `changed` covers the open docs of the active board and their data
files, and can repeat an `mtime_ms`. With `--term`, the terminal's current
report and its exit, if it has ended, come first, marked \"snapshot\":true. A
report that ends at its terminal's exit has no report line: take `exit` too.

`tarmac wait` blocks until one fact. `--exit ID` prints {\"code\":N} or
{\"signal\":true}, at once for one of the last 64 terminals that ended.
`--bell ID` prints nothing. `--report KIND --term ID` prints the report, and
takes a current one at once, read or unread: a loop compares `at_ms`. A bell or
report wait whose terminal exits first exits 1. `--changed PATH` never talks
to the daemon: it stats PATH every 100 ms for 2 s, then every 250 ms, and ends
at the first change after its start, or once --settle MS pass with none; it
prints {\"deleted\":false} or {\"deleted\":true}. --timeout MS counts from the
start and exits 124; pass it in an unattended script.

`tarmac hooks install` merges four hooks into Claude Code's settings
(Notification, Stop, UserPromptSubmit, SessionStart), each a call to
`tarmac hooks run claude || true` with a 5 s timeout, so a permission prompt
shows blocked, the end of a turn shows done, a new prompt clears the chip, and
a session's start records `claude --resume <session_id>` for `tarmac resume`.
User scope writes ~/.claude/settings.json ($CLAUDE_CONFIG_DIR/settings.json when
set); --scope project writes the personal .claude/settings.local.json, unlike
`skill install --scope project`, which writes the shared .claude/skills. A write
keeps the rest of the file, copies the old file to <file>.tarmac-backup first,
and goes through a symlink to its target. A re-run writes nothing; a handler of
ours that was edited by hand is replaced. `|| true` keeps an older or a missing
tarmac from blocking a prompt. `uninstall` removes only our handlers. `status`
shows both scopes and the first tarmac on PATH: the PATH of `status`, which a
hook sees only when claude started from the same shell. codex is skipped for now.
`tarmac hooks run` reads the hook's JSON on stdin and sends the report; outside
a Tarmac terminal it does nothing. It never writes to stdout.

`tarmac secret run` runs inside a Tarmac terminal. It takes each environment
variable whose value starts with op://, asks the daemon for the values, and
runs the command with each variable set to its value; the command's exit code
is its own. The daemon asks 1Password once for each terminal: the first
request shows 1Password's prompt, and the next ones use that approval until
1Password's idle limit. A reference is op://<vault>/<item>/<field>, or
op://<item> or op://<vault>/<item>, which take the item's password field or its
only secret field. The card shows \"waiting for 1Password\" when a request
waits more than 2 s, and a toast names the terminal when its card is not in
view. Each request is logged, with no value, in secrets.jsonl beside the
daemon's state. `tarmac secret list` prints the vaults, the items of
op://<vault> or the secret fields of op://<vault>/<item>, one tab-separated
line each, and never a value.

{DEV_HELP}`tarmac skill` never talks to the daemon. After the guide it names, on
stderr, each installed SKILL.md that differs from this binary's, at either
scope. `install` writes one SKILL.md per target — claude-code (~/.claude/skills)
and codex (~/.agents/skills) — and accepts:
";

const HELP_TAIL_FMT: &str = "
The daemon socket defaults to ~/Library/Application Support/tarmac/tarmacd.sock
(release builds) or ~/Library/Application Support/tarmac/dev/tarmacd.sock (dev
builds); override with TARMAC_SOCKET.{DEV_SOCKET}

`tarmac --version` reports three versions that drift independently — this cli
binary, the running daemon, and the app connected to that daemon — plus the
channel and socket it resolved, so a shadowing dev build is self-evident. It
exits 0 whether or not a daemon is running.

EXIT STATUS:
    0  success; also `tarmac --version` with no daemon running
    1  the daemon refused an open, a push or a report (with -, any line),
       or a resume, no daemon is running, `report` or `resume` ran outside a
       Tarmac terminal, `term new` was refused or its terminal did not start,
       `capture` was refused or could not write its file,
       `terms`, `events` or `wait` was refused or lost the
       daemon, a bell or report wait saw its terminal exit, `wait --changed`
       could not stat its path, an install failed, `hooks install` or `hooks
       uninstall` refused a settings file, `hooks status` found one
       unreadable, or `secret` was refused, failed before its command ran,
       or ran outside a Tarmac terminal
    2  usage error, or a command that `resume set` or `term new` refused
  124  tarmac wait timed out
  126  the command of `secret run` could not run
  127  the command of `secret run` was not found
`tarmac secret run` exits with its command's code once the command runs.
`tarmac hooks run` always exits 0, so that a hook never blocks Claude.
";

/// The forms of `tarmac dev`, one indented line each: the list `dev` itself
/// prints on a usage error.
#[cfg(debug_assertions)]
fn dev_forms() -> String {
    crate::dev::FORMS.iter().map(|form| format!("    {form}\n")).collect()
}
#[cfg(not(debug_assertions))]
fn dev_forms() -> String {
    String::new()
}

pub(crate) fn text() -> String {
    let head = HELP_HEAD_FMT
        .replace("{DEV_USAGE}", DEV_USAGE)
        .replace("{DEV_HELP}", DEV_HELP)
        .replace("{DEV_FORMS}", &dev_forms());
    let tail = HELP_TAIL_FMT.replace("{DEV_SOCKET}", DEV_SOCKET);
    format!("{head}{}{tail}", agents::FLAGS_USAGE)
}

#[cfg(all(test, debug_assertions))]
mod tests {
    #[test]
    fn the_help_says_which_way_a_pan_moves_the_board() {
        assert!(super::text().contains("positive dx moves the content right"));
    }

    #[test]
    fn the_help_lists_every_dev_form_as_the_usage_error_does() {
        let help = super::text();
        for form in crate::dev::FORMS {
            assert!(help.contains(&format!("\n    {form}\n")), "the help lacks: {form}");
        }
    }
}
