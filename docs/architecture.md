# Tarmac — Architecture

> **Doc status: ACTIVE** — normative. Describes Tarmac as it is on `main`; keep
> it in sync with the code. Anything designed-but-unbuilt belongs in a
> GitHub issue or [`proposed/`](proposed/), never here. See the
> [docs index](README.md) for how the doc set is classified.

This is the engineering overview of how Tarmac is built. For what Tarmac *is*
and how to run it, see the [root README](../README.md). For the exact wire
contract, see [`protocol.md`](protocol.md).

Tarmac is two programs that share nothing in-process and communicate only over a
Unix socket:

- **`tarmacd`** — a Rust/Tokio background daemon. The *observatory and PTY
  owner*: it spawns and owns every terminal, watches every opened doc, observes
  OS facts (process names, file changes, bells, exits), holds all the boards,
  and persists everything to disk.
- **`TarmacApp`** — a native Swift/AppKit application (`app/`, a SwiftPM
  package). The *cockpit glass*: it renders the boards and cards, hosts terminal
  cards (libghostty-vt for emulation and key/mouse encoding; drawing, IME and
   event handling are Tarmac's own) and
  doc cards, and turns human input into requests to the daemon.

A third tiny binary, the **`tarmac` CLI**, is the universal doorbell: `tarmac
open <path>` connects to the daemon, names a doc, and exits. `open`, `push`,
`report`, `resume`, `term new`, `capture`, `terms`, `events`, `wait`, `secret`, `--version` and
`hooks run` are its verbs that talk to the daemon (`tarmac secret run` gets the
values of the `op://` references of its environment through the daemon's secret
broker and execs its command with them, and `tarmac secret list` lists vaults,
items and secret fields, spec 2612.0004; `tarmac term new` has the app
open a terminal card that types a command, spec 2611.0016; `tarmac capture` has
the app take a PNG of an open doc card and writes it to a file, spec 2612.0002; `tarmac terms`, `events` and `wait` read the
daemon's live terminals and its exits, bells, doc changes and reports, spec
2611.0012, except `wait --changed`, which stats a path in a helper process of the CLI; `tarmac push` hands one JSON value, or one for each line of stdin, to the
loaded HTML cards of an open doc; `tarmac report` sets or clears the calling
terminal's report, spec 2611.0009; `tarmac resume` sets or clears the command
that resumes its agent session, spec 2611.0011; `--version` only completes
the handshake, to report the daemon's and the connected app's versions);
`tarmac hooks install`, `uninstall` and `status` are local: they merge four
Claude Code hooks into Claude's settings file, each a fixed call to
`tarmac hooks run claude || true`, and `hooks run claude` maps the hook's input
on stdin to a `report`, or at `SessionStart` to a `resume` of
`claude --resume <session_id>`, and always exits 0 (spec 2611.0010, 2611.0011).
Only the CLI knows an agent; the daemon and the app see plain `report` and
`resume` frames. For this the CLI
depends on `serde_json`, and on nothing else beyond the protocol crate and
`serde`;
`tarmac skill` is a purely local verb that
prints the agent-facing guide (`core/crates/tarmac-cli/src/GUIDE.md`, embedded in
the binary); `tarmac skill install` copies a shim (`SKILL.md` beside it) into
each supported agent's skills directory, which tells the agent to run
`tarmac skill`. Its description and trigger name no verb but `open` and
`skill` and no card kind, only uses, so a new verb leaves an installed copy
current; `tarmac skill` names on stderr each installed copy that differs from
the binary's.
Another family, `tarmac dev <verb>`, talks to the **app** rather than the daemon,
over a second socket the app owns (`tarmac-dev.sock`, beside the daemon's in the
same per-channel dir; override `TARMAC_DEV_SOCKET`). It is the in-app QA driver
— `snapshot`, `zoom`, `pan`, `resize`, `focus`, `type`, `key`,
`press`, `board` and `click` — so an agent or a script can drive and read the cockpit
without a keyboard ([§4](#the-qa-driver-tarmac-dev)). It is compiled out of release builds
at two gates: `#[cfg(debug_assertions)]` on the CLI verb
(`core/crates/tarmac-cli/src/main.rs`) and `#if DEBUG` on the app's endpoint
(`app/Sources/TarmacApp/Dev/DevDriver.swift`) — the same predicate that maps a
build to its channel, so availability and channel cannot disagree. Its requests
are a separate `DevRequest` enum in `tarmac-protocol`'s `dev` module —
deliberately **not** `Msg` variants, so the wire contract below is untouched. Its
scenario suite is `scripts/qa/smoke.mjs`, run by `make qa` against a live
`make run` app and never by `make test`.

```
   +----------------------------+         +----------------------------------+
   |TarmacApp (Swift / AppKit)  |         |tarmacd (Rust / Tokio)            |
   |the cockpit glass           |         |Daemon (Arc, shared):             |
   |app/ (SwiftPM package)      |  unix   |  boards: Mutex<Boards>           |
   | - boards / cards           | socket  |  terms:  Mutex<HashMap>          |
   | - terminal cards           |<------->|  term_boards: Mutex<...>         |
   |   (libghostty-vt)          | msgpack |  watcher (notify)                |
   | - doc / HTML cards (WebKit)| frames  |  persistence (state.json)        |
   +----------------------------+         +----------------------------------+
                                                       |
                                                       |  spawns ptys (sets TARMAC_TERM_ID)
                                                       v
   $ tarmac open <path>   ------------------->  tarmac CLI (Rust)
   (run inside a tarmac pty)                    names a doc, then exits
```

---

## 1 · Design principles

1. **No-harness honesty.** Tarmac never wraps, parses, or impersonates the
   agent. Every UI signal maps to one observable OS-level fact. The interface
   never claims "the agent is working / waiting"; copy is temporal-correlative
   ("during claude"), never causal. This is *why* `tarmac open` is a plain CLI +
   socket and not MCP — any caller can ring the doorbell, so the signal stays
   universal and single-sourced.

2. **The terminal keeps focus.** Typing always reaches the prime terminal.
   Agent-driven events, while you work, may only *mark* (dots, pulses, toasts) —
   they never switch your view or take your keystrokes.

3. **Position is memory.** Card frames, z-order, each doc's attachment to its
   terminal, and the board viewport are persisted per board; the exact spatial
   layout returns on restart.

4. **The protocol grows by additive keys only** (the rule:
   [`protocol.md`](protocol.md)). So persistence and new features never break
   an older client, and a daemon restart produces a restore indistinguishable
   from no restart.

5. **Never block the user for performance.** There is no hard card cap per
   board. Cost is managed by offloading offscreen work (viewport culling hides
   far-offscreen cards without removing them, skips their chrome layout, and
   pauses a culled HTML card's schedulers), never by refusing the user.

6. **The daemon owns facts; the app owns the moment.** Anything that must
   survive a restart, or is an observed OS fact, lives in the daemon. Live,
   in-the-moment view state lives in the app.

---

## 2 · The wire protocol

The full contract — with byte-exact conformance vectors — is
[`protocol.md`](protocol.md). The essentials:

**Transport.** One Unix stream socket, resolved identically by daemon, CLI, and
app **per build channel** (override `TARMAC_SOCKET`). A *release* build uses
`~/Library/Application Support/tarmac/tarmacd.sock` (unchanged); a *debug* build
uses `~/Library/Application Support/tarmac/dev/tarmacd.sock`, so a `make run` dev
build and the installed release app never collide. State (`state.json`) sits
beside the socket under the same per-channel dir.

Framing, encoding and the handshake keys: [`protocol.md`](protocol.md).

**The single-app slot.** The daemon serves a **single app at a time**: a newly
connecting app evicts the previous one (its cancellation token is fired). Every
daemon→app frame funnels through one bounded mpsc channel drained FIFO by one
writer task; with no app attached, `Daemon::push` drops the frame silently — so
the PTY pump keeps running and filling scrollback even with the UI gone.
`HelloOk.daemon_version` carries `env!("CARGO_PKG_VERSION")` — the workspace
version in `core/Cargo.toml`, which `scripts/dmg.sh` stamps before the build —
so the app can detect a stale daemon after an update and restart it.
(`make release` commits that bump, so an ad-hoc build carries the last released
version.) The app names the same
string in `Hello.app_version` (`AppVersion`,
`app/Sources/TarmacKit/AppVersion.swift`): a bundle reads its
`CFBundleShortVersionString`, which `scripts/bundle.sh` stamps with the version
of the daemon it carries; `make run` passes `TARMAC_APP_VERSION` to the unbundled
binary; an app that has neither names no version.

**The message set** (one tagged `Msg` enum; unknown tags decode to `Unknown`):

| Group | Message | Dir | Purpose |
| --- | --- | --- | --- |
| Lifecycle | `Hello {role, v, app_version?}` | C→D | handshake |
| | `HelloOk {v, daemon_version?, daemon_pid?, app_version?, app_connected?}` | D→C | accept |
| | `Ack` | D→cli | generic success (reply to `open`, `push`, `report` and `resume`); the end of a `subscribe` snapshot |
| | `Err {msg}` | D→C | error notice (closes the link on a handshake error) |
| Docs | `Open {path, term_id?, board_id?}` | cli/app→D | surface a doc |
| | `DocRead {path}` | app→D | mark a doc read |
| | `DocOpened(DocEntry)` | D→app | a doc was opened/updated |
| | `FileEvent {path, mtime_ms}` | D→app | a doc of the active board, or a data file that one of them reads, changed on disk |
| | `DocRefresh {path}` | app→D | re-stat a doc now and push its `file_event` |
| | `DataFile {board_id, path, file?}` | app→D | name (or, with no `file`, clear) the data file a doc reads; the daemon reports it with `file_event`s |
| | `Push {path, value}` | cli→D | one JSON value, as text, for the loaded HTML cards of an open doc; `ack` once it is queued for the app, else `err` |
| | `DocEvent {path, value}` | D→app | that value, for each card of the doc (`path` is the registry's key); no reply |
| Terminal I/O | `SpawnTerm {term_id, cols, rows, cwd?, cmd?, board_id?, inherit_cwd_from?}` | app→D | create a PTY card |
| | `Input {term_id, bytes, typed?, hold?}` | app→D | keystrokes and mouse reports; `typed` marks the user's own input, which reads a report; `hold` has the daemon write the bytes once the shell takes keys |
| | `Output {term_id, bytes}` | D→app | raw PTY output (≤64 KiB chunks) |
| | `Resize {term_id, cols, rows}` | app→D | resize the PTY |
| | `Exit {term_id, code?, board_id?}` | D→app | the PTY exited (nil code = signal death); `board_id` is its board |
| | `TermProc {term_id, name, pid?}` | D→app | foreground process name changed |
| | `Bell {term_id, board_id?}` | D→app | a BEL (0x07) outside an escape string was seen |
| | `Report {term_id, kind, text?}` | cli→D | a terminal's report, `blocked`, `done` or `clear`; `ack` or `err` |
| | `TermReport {term_id, kind?, text?, at_ms?, proc?, read?, board_id?, cwd?}` | D→app | a terminal's current report, and its board and folder; no `kind` is none |
| | `Resume {term_id, cmd?}` | cli→D, app→D | a terminal's resume command; no `cmd` clears it; `ack` or `err`. From the app, only the clear acts (a skip), with no reply |
| | `TermResume {term_id, cmd?}` | D→app | a live terminal's recorded resume command changed; no `cmd` is none |
| | `Subscribe {kinds?, term_id?}` | cli→D | stream the `Exit`, `Bell`, `FileEvent` and `TermReport` frames that pass the filter: `err`, or a snapshot, `ack`, then live frames |
| | `TermsList` | cli→D | ask for the live terminals |
| | `Terms {terms}` | D→cli | one `{term_id, board_id, cwd?, proc?}` per live terminal, in board order |
| | `TermNew {req_id?, cmd, cwd, term_id?, board_id?}` | cli→D→app | a terminal card that types `cmd` into a login shell; the daemon numbers it and names the board |
| | `TermNewOk {req_id?, term_id}` | app→D→cli | the new card's terminal; the cli leg has no `req_id` |
| | `TermNewErr {req_id, msg}` | app→D | the app refused; the cli gets `Err {msg}` |
| | `Capture {req_id?, board_ids?, path, budget_ms?}` | cli→D→app | a PNG of the doc card `path`; the daemon numbers it, names the boards that hold the doc and sets the app's budget |
| | `CaptureOk {req_id?, board_id, png, width, height, scale, animating}` | app→D→cli | the picture and the board it came from; the cli leg has no `req_id` |
| | `CaptureErr {req_id, msg}` | app→D | the app refused; the cli gets `Err {msg}` |
| | `SecretGet {term_id, refs}` | cli→D | the values of `op://` references for a command in the terminal; `ack`, then `SecretOk` or `Err` |
| | `SecretList {term_id, ref?}` | cli→D | the vaults, a vault's items or an item's secret fields; `ack`, then `SecretListOk` or `Err` |
| | `SecretOk {values}` | D→cli | one value per reference, in order, as bytes |
| | `SecretListOk {rows}` | D→cli | the listing's rows; no value |
| | `TermSecret {term_id, waiting?}` | D→app | a request of the terminal waits for the password manager `waiting`; no `waiting` is none |
| | `ScrollbackRequest {term_id}` | app→D | re-send one term's scrollback ring now |
| | `Scrollback {term_id, bytes}` | D→app | that ring, one frame per request |
| Layout | `Layout {dock, tiles, board?, board_id?}` | app→D | layout snapshot for a board |
| | `Restore {docs, tiles?, board?, board_id?, live_terms?}` | D→app | full board state to mount |
| Boards | `BoardList {boards, active}` | D→app | all boards + active id |
| | `BoardSwitch {board_id}` | app→D | make a board active |
| | `BoardCreate` | app→D | mint a fresh board |
| | `BoardRename {board_id, name}` | app→D | set/clear display name |
| | `BoardDelete {board_id}` | app→D | remove a board (refuses the last); a directory of its docs stays watched while any board has a doc there |
| Teardown | `TermClose {term_id}` | app→D | kill a terminal's pty and forget it |
| | `DocClose {path}` | app→D | drop a doc from the active board; its directory stays watched while any board has a doc there |

Supporting structs: `DocEntry`, `Tile` (kind + optional `path,x,y,w,h,z,loose,
shelf,term_id,sidebar_w,sidebar_open`), `BoardMeta {board_id, name?, running?}`, `BoardViewport {zoom,
cx, cy}`.

**Conformance vectors are the tripwire.** Both codecs — `tarmac-protocol` (Rust)
and the hand-written `MsgPack` / `Message` codec in `TarmacKit` (Swift) — carry
the hex vectors of [`protocol.md`](protocol.md) as mandatory tests, and the
Swift encoder is pinned byte for byte to `rmp_serde::to_vec_named`
(`RustEncoderParityTests.swift`). The serde stack is pinned to exact versions
because the tagged-enum + `serde_bytes` interaction is fragile.

---

## 3 · The daemon (`tarmacd`)

### Process & connection model

`main()` claims the socket, builds one shared `Arc<Daemon>`, and accepts
connections on a `tokio::net::UnixListener`, spawning `conn::handle` per
connection. A SIGHUP/SIGTERM/SIGINT handler removes the socket and `exit(0)`s (so live
shells die with a full daemon restart — see [§6](#6--what-survives-what)).

A debug build launched with `TARMAC_EXIT_ON_STDIN_EOF=1` takes the same path
at EOF on its stdin (`stdin_eof.rs`; a read error counts as EOF). The
integration harness (`core/crates/tarmacd/tests/common/daemon.rs`) sets it and
keeps the write end of the pipe, so a test process that dies with no `Drop`
run (SIGKILL, a `panic = "abort"` build) leaves no daemon behind. It
spawns its daemons one at a time: std on macOS marks a new pipe close-on-exec
only after it made it, and a daemon forked in between would hold another's
write end. The variable is opt-in because the app's daemon has `/dev/null`
for stdin (`DaemonSpawner`), and a `make run` daemon must outlive its app; a
shell that exports it would end that daemon at once. A terminal's shell gets
the pty on fds 0–2 and no other descriptor of the daemon (portable-pty closes
the rest), so it never holds the pipe.

The accept loop reads each client's pid with `UnixStream::peer_cred()`
(`LOCAL_PEEREPID`) before the connection's first `await`, since the pid can be
read only while the client's end is open; only a cli session uses it (a
`report`, below).

After an accept error the loop waits 100 ms before the next accept, so that
out of descriptors (`EMFILE`) it does not retry at once. There is no cap
on subscribers.

At start-up, before the socket, the watcher and any terminal,
`fd_limit::raise` lifts the soft
`RLIMIT_NOFILE` from launchd's 256 to `OPEN_MAX` (10240), clamped to the hard
limit and `kern.maxfilesperproc`, and never lowers it. A child inherits the
limit, so `ulimit -n` in a Tarmac terminal is at least 10240 unless the hard
limit is lower; a user who wants another value sets `ulimit -n` in the shell's
start-up file.

The CLI gets a short-lived `cli_session`. The app gets a long-lived
`app_session` that installs the single-app slot, creates the bounded
`mpsc::channel::<Msg>(256)`, and spawns the one writer task that owns the socket
write half (`app_writer::write_frames`). One frame may take at most
`APP_WRITE_LIMIT` (10 s) to write. An app that stops reading but keeps its
socket open would fill the channel, and every sender would wait on it, some with
the `reports` lock held. At the limit, or when the session is cancelled,
the writer ends: a waiting send returns an error, and the session ends, so the
app reconnects and gets a full restore. A frame still in the channel is lost,
as on any disconnect. The limit is for one frame, not for a send: an app that
reads each frame within the limit is never cut off, and a sender can wait for
each frame ahead of it. The daemon logs why each app connection ended: the
limit, a failed read or write, the app closed it, or a newer app took its place.
A monotonic generation guard ensures a late teardown of an evicted
connection can't clobber the new app's slot.

**Subscribers** (spec 2611.0012). A `cli` session that sends `Subscribe` stays
open as a subscriber; there is no new role. Every `Exit`, `Bell`, `FileEvent`
and `TermReport` for the app passes `Daemon::published`, the one place that
hands it to `Daemon::events`, one bounded `tokio::sync::broadcast` fan-out
(`events::Fanout`, 1024 frames). `Daemon::emit` publishes and then pushes; its
return is `push`'s, "the app's channel took it", so a `FileEvent` that reached
only a subscriber is still held for the app, and `push` itself is the app's
alone. The board-switch tell loop (`conn::change_and_send_active_board`) sends
published frames on its own channel; the `TermReport` replays of a restore and
of a connection's first restore are not published. With no
subscriber, `publish` clones nothing. `Daemon::subscribe` takes the receiver
first, then (with a `term_id`) the terminal's report and its exit from the
ring as the snapshot; `events::serve` writes the frames its `Filter` admits
until the client closes, and a subscriber more than 1024 frames behind gets
`Err {msg: "lagged"}` and is closed. The daemon never waits for a subscriber,
and the app slot, its generation and `hello_ok.app_connected` know nothing of
them. `TermsList` is answered by `Daemon::terms_list`: the live terminals in
board order, each one's process name and gated cwd read at the same time.

A cli `TermNew` (spec 2611.0016) is answered by `Daemon::term_new`
(`state/term_news.rs`). The daemon spawns nothing: it checks the command, that
an app is connected (before the folder, whose read can take the bound), and
the folder (absolute, and a directory on the gate), takes the caller's board
(`Daemon::caller_board`; the active board when the caller is not filed under
a board, as for `open`), and pushes the
request to the app with a new `req_id`. The request is filed in `TermNews`
under the app slot's generation, with the `app` lock held, before the push, so
a fast answer finds it, and `install_app` and `remove_app` end the requests of
the connection they replace or remove (`the app went away`). One bound, `TERM_NEW_APP_WAIT` (4 s, inside the cli's
5 s `DAEMON_WAIT`), covers the whole request from its arrival: the folder's
read, the push and the app's answer. The app's
`TermNewOk` is accepted only for a terminal the daemon holds, live or in the
exit ring (`the terminal did not start`); an answer with no request waiting is
dropped. The app sends `SpawnTerm`, the held `Input` and then `TermNewOk` on
its one connection, and the daemon handles them in order, so the terminal is
in `terms` before the cli gets its id.

A cli `Capture` (spec 2612.0002) is answered by `Daemon::capture`
(`state/captures.rs`), the same relay. The request map of both is
`state/requests.rs`'s `Requests`, keyed by `req_id` and tied to the app slot's
generation; `TermNews` and `Captures` are two of it, and `install_app` and
`remove_app` end both. The daemon checks that the path is absolute, finds the
doc as `push` does (`docs::open_doc_key`: the key as given, else as resolved
on the gate), takes the boards that hold it (`Boards::holders`: the active
board first when it does, then the board list order; a doc on none is
`not an open doc`), checks that an app is connected, and forwards
`Capture {req_id, board_ids, path: the registry key, budget_ms: 8000}`. One
bound, `CAPTURE_DAEMON_WAIT` (9 s, below the cli's 10 s `CAPTURE_CLI_WAIT`),
covers the request from its arrival, the forward's send on the bounded app
channel included (`the app did not answer`). The app's `CaptureOk` loses its
`req_id` on the way to the cli; `CaptureErr` becomes `Err {msg}`; an answer
with no request waiting is dropped. `capture_reply` refuses a cli frame over
`MAX_FRAME_LEN` (`the picture is too large (<w>x<h> px)`). The daemon reads no
file for a capture: the app reads the doc and its data itself.

A cli `SecretGet` or `SecretList` (spec 2612.0004, design 2612.0004) gets
`Ack` at once, before any check, then its answer, and the session ends
(`conn::secret`). `Daemon::secret` (`state/secrets.rs`) checks the caller from
the OS: the terminal must be live (`unknown terminal: <id>`), and the walk
from the peer pid must arrive at its PTY child (`TermHandle::walk_holder`,
`Holder::walk` with no leader fallback; `this process is not in terminal
<id>`). The backend then checks each reference (`SecretBackend::check`;
`secrets/onepassword.rs` holds the 1Password forms and the field choice),
and `secrets::allowed` decides, which in this version always says yes. Each
request is logged in `secrets.jsonl` beside `state.json`, mode 0600
(`secrets/log.rs`): an `asked` or `refused` line with the client's argv and
folder as the OS shows them, then `ok` or `failed`. A log that cannot be
written refuses the request. No value or environment is logged, and
`SecretValue`'s `Debug` prints only a length.

The password manager is asked by a helper process, one for each terminal
that asked (`secrets/broker.rs`): `tarmacd secret-helper`, which `main`
runs before the runtime starts (`secrets/helper.rs`). It first closes every
descriptor above 2: on macOS a pipe or a PTY is close-on-exec only after it
is made, so one made while the daemon forked would stay open in it. It leads
its own session, is the parent of each `op` call, and so keeps 1Password's
authorization for its terminal. Daemon and helper exchange their own msgpack
frames (`ToHelper`, `FromHelper`), not `Msg`s. A terminal's requests take its
helper in turn (a `tokio` mutex): one still queued 1 s before
`SECRET_DAEMON_WAIT` (90 s from arrival) gets `another request of this
terminal is waiting for 1Password`, and one whose client leaves while queued
asks nothing. The helper ends a call at `SECRET_OP_WAIT` (85 s) or 1 s before
the request's own limit. A client that leaves during its call sends
`cancel`, and the call's answer is still read, so the next request gets its
own. 1Password keeps its prompt open after the `op` call ends, and a late
approval still authorizes the helper (spec 2612.0004, slice 4 QA). A helper still silent at the request's limit does not work: it is dropped
at once, and an `op` call it started runs on. A helper that ends during a
request gives `the 1Password helper of this terminal ended`, and the next
request starts a new one; one found ended when a request comes is replaced
then. One task owns each helper (`serve`). `term_ended` has it close the
helper's stdin: the helper ends its `op` call and exits at that EOF, and is
killed (`Child::start_kill`, its own child only) when it has not ended in
1 s. A helper whose daemon is gone sees the same EOF. `op` is `TARMAC_OP` when set, else
`/opt/homebrew/bin/op`, then `/usr/local/bin/op`; never a path from a
request. A debug build reads `TARMAC_SECRET_OP_WAIT_MS` for its limits, and a
debug cli `TARMAC_SECRET_CLI_WAIT_MS` for its wait after the `ack`.

A request that has waited `SECRET_MARK_AFTER` (2 s) marks its card:
`TermSecret {term_id, waiting: "1Password"}`, then `TermSecret {term_id}` when
no request of the terminal waits (`secrets/waits.rs`). The marks go through
one queue to their own task (`push_marks`), so a request never waits for an
app that does not read. An app that connects gets the marks of every
terminal that waits, after its restore, through the same queue
(`resend_secret_marks`), so no clear can pass a mark read before it.

The app (`AppController+Secrets.swift`) keeps each terminal's wait in
`SecretWaits` (TarmacKit), so a card built later still shows it. The card
header shows the mark `waiting for <waiting>` (`CardHeaderView.setSecretMark`).
A wait that starts on a card with no part in the active board's visible area,
or on another board, raises one toast, `<label> on <board>: waiting for
<waiting>`, with no body line; a terminal on a board the app has not built yet
is named `a terminal on another board`. Neither moves focus or the view, and a
dead card shows no mark (its clear can come after its exit). On a narrow card
the mark is the right item that gives way after the label
(`CardHeaderLayout.givingWay`). When
the link drops every mark goes, since a wait can end with no app to tell; the
daemon's resend after the reconnect brings back the open ones with no second
toast, and a wait not resent within 5 s of the `hello_ok` is forgotten (a
window that a newer drop has replaced ends nothing).

### State model

```
Daemon
 ├─ app:         Mutex<Option<AppSlot>>          single-app slot + writer tx
 ├─ boards:      Mutex<Boards>                   N boards, ONE coarse lock
 │                └─ Vec<Board { id, name?, Registry }>  + active: BoardId
 │                     └─ Registry { docs, dock, tiles, board: viewport }
 ├─ terms:       Mutex<HashMap<term_id, Arc<TermHandle>>>   all live PTYs, global
 ├─ term_boards: Mutex<HashMap<term_id, BoardId>>           which board owns a term
 ├─ events:      events::Fanout                             the broadcast to subscribers (spec 2611.0012)
 ├─ exits:       std::sync::Mutex<ExitRing>                 the last 64 exits, for a subscriber's snapshot
 ├─ doc_counts:  std::sync::Mutex<HashMap<dir, usize>>      docs per directory
 └─ watcher:     watch::Watcher                             asks of the watcher thread, which owns the wake source
```

A board is the unit that became N in M3. The N boards sit behind **one coarse
async mutex** (N is single-digit; a `Vec` preserves `⌘1`–`9` order). Terminals
live in a **global** map keyed by globally-unique `term_id`, with a separate
`term_id → board_id` index set at spawn — so terminal I/O stays board-agnostic
while `tarmac open` provenance, per-board teardown, and restore can all scope by
board. A board is never term-less (an empty layout is seeded with one terminal
tile). `delete()` refuses the last board and, if the deleted board was active,
fixes `active` to the board now at the clamped deleted index.

**Lock discipline (load-bearing).** Each mutex is held for the least work it
guards, and most are taken **one statement at a time, dropped before the
next**. Where one lock is taken while another is held, the order is fixed and
**never reversed**: `looking` → `boards`; `reports` → `app`; and `app` →
`boards`, only in `install_app` and `remove_app`. `boards` and `terms` are
never taken while `reports` is held. A
`std::sync::Mutex` (`busy`, `resume_holder`, a terminal's `master` and its
scrollback ring, `term_news`, `captures`, `doc_counts`) is a leaf: taken last and released before any `.await`; the one
pair of them is `batch` → `busy` in the reader. A closure that runs under
`boards` is synchronous, so it takes no other async lock. The clearest example
of the first rule is `BoardDelete`: snapshot the board's term_ids under `term_boards` and
drop; clone their `Arc<TermHandle>`s under `terms` and drop; **kill with no lock
held**; then `Daemon::delete_board`; then recompute counts and re-push. No
notify or file-system call is made under `doc_counts` or any other lock; notify
is called on the watcher thread alone. `Daemon::look` takes its own lock before
`boards`, never while `boards` is held, and releases it before any push.

### Terminal sessions

PTYs run on `portable-pty`. `term::spawn` builds the command (explicit `cmd`
argv, else `$SHELL -il`), sets `cwd`, `TERM=xterm-256color`, and
`TARMAC_TERM_ID=<term_id>` in the child env — which is exactly what the CLI reads
back for `open` attribution.

The cwd is read before that, through the gate (`conn::spawn_cwd`; the gate is
in *Docs & file watching*), because a cwd on a volume that is gone would block
the spawn. An `inherit_cwd_from` reads the source terminal's live cwd
(`PathFs::pid_cwd` of its foreground process-group leader, keyed by the pid),
and an explicit `cwd` wins over it. Then that cwd is checked with
`PathFs::is_dir`, keyed by the cwd path. A cwd that is not a directory, or a
call that is out, starts the shell in `$HOME` with no error; `$HOME` itself is
not checked. Each call waits at most `READ_LIMIT`, so a spawn with
`inherit_cwd_from` waits at most twice that. Not closed: a volume that dies
after `is_dir` answered and before the child's `chdir` still blocks the spawn,
in portable-pty's own `is_dir`, its `search_path` (which reads the cwd only for
a `./x` cmd or a relative `PATH` entry), or the `chdir`. A duplicate `term_id`
is refused before the cwd is read, at once.

Each terminal fans out into three blocking threads (reader → 64 KiB chunks,
writer, `child.wait()` → exit code via oneshot) plus two async tasks that hold
the daemon handle: a 750 ms **poll** (`term::proc_loop`) and one **pump**. They
are the only places with a strong daemon reference, so they are where the three
honest signals are sourced (the poll gives `TermProc`, the pump `Bell` and `Exit`):

- **`TermProc`** — poll the master's `process_group_leader` pid, name it by
  the basename of its argv[0] (`sysctl(KERN_PROCARGS2)`, macOS; a login
  shell's `-` dropped, so `-zsh` is `zsh`), push only when the name *changes*.
  argv[0] is not resolved through a symlink, so Claude Code's `claude` link is
  `claude`, not its version file. When argv is unreadable (another
  user's process gives `EINVAL`), the name is the `proc_pidpath` basename.
  This becomes the card's title, and the doc owner chip shows it.
- **`Bell`** — a `0x07` outside an escape string, debounced to one per ~250 ms;
  the BEL ending oh-my-zsh's per-prompt title (`ESC ]2;…BEL`) is not a bell.
- **`Exit`** — `child.wait()`; a signal death sends `code: None` (the protocol's
  nil marker), never a fabricated code. The app turns it into a *dead card*; the
  daemon does **not** auto-respawn. `Daemon::term_ended` records `(term_id,
  code)` in the exit ring (`events::ExitRing`, the last 64, by count, in memory
  only) **before** the term leaves `terms`, so a subscriber always finds an id
  live, in the ring, or unknown (spec 2611.0012, D4).

The writer takes the terminal's `Input`s in order (`term::write_inputs`). One
with `hold` (spec 2611.0016, D11) waits until the master's termios
(`MasterPty::get_termios`) shows ICANON off: a fresh pty is canonical until the
shell's line editor starts, and macOS keeps at most 1024 bytes of a canonical
line, dropping the rest, `\r` included, with no error. It polls every 20 ms,
taking the master lock for each read only, and inputs behind it wait with it,
in the writer's own queue: during a hold the writer drains the input channel,
so the app connection's dispatch does not wait on a hold. Outside a hold the
inputs stay in the 256-slot channel; while a write blocks on a full pty, the
channel can fill and the dispatch waits, as before.
At `HOLD_DEADLINE` (10 s) a still-canonical tty gets the bytes when they are at
most `HOLD_CANON_SAFE` (1000); a larger input is dropped, and the app gets an
`Err` notice. The writer holds the `TermHandle` and the daemon weakly: the
handle owns the input sender, so a strong one would keep the writer, and the
runtime's shutdown, waiting forever. A failed upgrade is the terminal's end,
and a held input is then not written.

`kill()` signals the whole **process group** (`libc::kill(-pid, SIGHUP)`) — the
child is its own group leader, so a SIGHUP lets a shell exit cleanly as on a
terminal close.

The same poll records the terminal's folder (spec 2611.0007).
When the foreground pid changes (and once for the first pid), it reads that
pid's cwd on the gate and stores it as `last_cwd` in the term's record, in the
`term_records` table of its own board (`Daemon::note_cwd`). An idle terminal
makes no read. A read that is out, or gives nothing, keeps the value before
it, and a read never marks the state dirty. The record is made at spawn, before
the poll starts (`Daemon::adopt_term`), and a read only fills a record that is
there, so a read that returns after a `TermClose`, a clean exit or a board
delete makes none again. The record's lifetime: a `TermClose` deletes it, live
or not, on whichever board has it; an exit with `code: Some(0)` deletes it; any
other exit keeps it for the dead card; a spawn with `succeeds` takes the record
of the persisted id from its own board when that id is not live, and with no
`cwd` and no `inherit_cwd_from` of its own starts in that record's folder
(`Daemon::succeeded_cwd`).

**A terminal's report** (spec 2611.0009). A `Report` from a cli names a
terminal and `blocked`, `done` or `clear`, with an optional text (capped at 280
chars by the cli and again by the daemon). The daemon keeps one current report
per live terminal in `Daemon::reports` (`reports::Reports`, pure), in memory
only. `Daemon::report` ties it to a holder with `Holder::resolve` (pure), which
`TermHandle::resolve_holder` calls with the terminal's own facts:

- **The walk** follows the client's pid up its
  parents (`proc::proc_facts`, one `sysctl(KERN_PROC_PID)` read, never
  `proc_pidinfo`) until it reaches the PTY child. A terminal spawned with a
  `cmd` (the `spawned_with_cmd` field of `TermHandle`) has its child as the agent; else the
  member just below the child is the agent, or the shell itself when the
  caller's parent is the shell (a report typed at the prompt). A caller that is
  re-parented, gone or unreadable, or whose chain to the child has more than
  32 members (caller and child included), is unattributed.
- **The holder**: `Agent {pid, started}`,
  `Shell {pid, caller}`, or, for an unattributed caller, `Leader {pid}`, the
  foreground leader; with none, `err`. `proc` is the holder's
  name, by the same lookup as `TermProc`.
- **The lifetime.** Each 750 ms poll reads the leader once and, before the
  `continue` on a failed read, runs `Holder::alive` for a terminal with a
  report: an agent while its pid is live
  with the same start time; a shell while the leader is the shell or the
  reporting cli; a leader while it is the leader. A failed read keeps it for
  that tick. A removal pushes `TermReport` with no `kind`. An exit forgets the
  report with no frame; the handler checks `terms` again after it stores one,
  so a report never outlives its terminal.
- **Read.** An `Input` with `typed: true` marks the report read, and pushes it
  again. `TermHandle` keeps one atomic (no report, read, unread), written only
  under the `reports` lock, so a key, or a poll tick of a terminal with no
  report, costs one load.
- **Restore.** After each `Restore` and its `file_event`s, the daemon sends
  one `TermReport` for every live terminal of that board, on every restore, not
  only a board's first on the connection.
- **The place** (spec 2611.0013). `Daemon::report` reads the terminal's board
  from `term_boards` and that board's `last_cwd` record, each lock released
  before the next and before `reports`, and the report keeps them
  (`reports::Place`): every frame with a `kind` carries `board_id` and `cwd`.
- **The connect replay** (spec 2611.0013). An app connection's first restore
  also sends, inside the same `reports` block, one frame for each terminal on
  another board that has a report (`Reports::elsewhere`, sorted by term id), so
  the app's inbox knows every board's reports from its connect. `AppConn`
  remembers it was sent (`told_elsewhere`); later restores send the shown
  board's frames only.

Each change and its push happen under the `reports` lock, so one terminal's
frames keep their order (the lock order is in *Lock discipline*).

A `Bell` carries the board its terminal is filed under, read from
`term_boards` by the pump, and an `Exit` the board that `Daemon::term_ended`
returns from its own `term_boards.remove`: after it the daemon no longer knows
the terminal (spec 2611.0013).

**A terminal's resume command** (spec 2611.0011). A `Resume` from a cli
names a terminal and a command, or none to clear it. The command is checked by
`check_resume_cmd` (one line, no control, format or bidi character, at most
256 chars) in the cli, the daemon and the app. `Daemon::set_resume` stores it as
`resume: {cmd}` in the terminal's record, beside `last_cwd`, so it is saved and
sent in every `Restore`. Its holder is found by the report's walk and is always
a pid with its start time (`holder::tie`: the agent, the shell itself for a
command set at the prompt, or the leader of the fallback); it lives in memory
only, on the terminal's handle, beside a `resume::Flag` atomic (none, held,
unclaimed). Both are written only with `boards` held, in the step that changes
the record, and every drop goes through one `Daemon::drop_resume`; the flag is
read with no lock, so an idle tick or a key costs one load, and the poll reads
the holder from the handle with no board lock. The drops while the daemon lives:

- the poll's `check_resume`, before the `continue` on a failed leader read,
  drops it when the holder's pid is gone or has another start time; it checks
  a copy with no lock held and removes it only if it is still the holder it
  checked;
- a terminal's end drops it at any exit code; a non-zero or signal exit still
  keeps the record and its `last_cwd`;
- a command with no holder — one that `succeeds` moved to a new terminal,
  which is how a command loaded from disk gets a terminal — is
  dropped by the first `Input` with `typed: true` to its terminal; a new set
  gives it a holder.

`final_save` first sets `shutting_down`, which stops exactly the first two
drops, so a command whose agent still ran when the daemon was signalled is
saved, and offered by the next restore. A set with the stored command does not
save; every other change does.

The app's skip (spec 2611.0015) is a `Resume` with no `cmd` on the app
session (no app caller since spec 2612.0003; the route stays on the wire): `Daemon::skip_resume` drops the command by the typed-input rule, so
only a command with no holder goes, and one an agent set since the restore is
kept. A `Resume` with a `cmd` from the app is ignored. Each change of a live
terminal's stored command — a new or different set, and a clear, the poll's
drop, the typed-input drop or the skip that removed one — is pushed to the app
as `TermResume` with `Daemon::push`, after `boards` is released; it is not an
event, so `tarmac events` never sees it. The end of a terminal, a `succeeds`
move and `TermClose` push nothing.

Each terminal keeps a byte-capped **scrollback ring** (256 KiB, front-eviction),
appended unconditionally even with no app connected. On (re)connect the daemon
replays it so the app can re-bind to the live shell instead of cold-spawning.

### Docs & file watching

The daemon finds a change by **state, not by event**. Each (board, doc) keeps
the file as the daemon last saw it for that board (`DocInfo.seen`, a
`FileStamp`: mtime, length and inode; in memory only, taken when the doc is
registered, at startup, and by a `DocRefresh`). A change is
a file that *differs* from it (`Registry::take_changes`). "Differs", not "is
newer": a file put back from a backup is a change, and a file with an mtime in
the future is not. The length and the inode are there for a change that keeps
the mtime — a writer that puts the mtime back, two writes in one tick of a
coarse clock, a save that replaces the file by one of the same length. Its
`FileEvent` has the mtime of the one before, so a markdown card reads the file
again and an HTML card, whose address is the mtime, does not reload. (On a
volume whose inode numbers were not stable, each look would be a change. APFS,
FAT and exFAT keep them; a network volume was not tried.) For a change the
daemon records `last_changed_ms` **before** it pushes (so a crash never loses
the fact), and pushes `FileEvent`. A file that is gone pushes nothing, and is a
change when it is back.

A subscriber's `changed` event (spec 2611.0012) is a `FileEvent` the daemon
told the app, from a look, a `DocRefresh`, a `DataFile` or the tell of a board
made active, so it can repeat an `mtime_ms`; it covers open docs and their data
files only. `tarmac wait --changed` never connects and adds no watch: it stats
its path in one helper process, the same binary run with an internal argument,
which writes a line for each sample on a pipe. The CLI hands the path on
as typed and does no path work itself, not even making it absolute, which reads
the cwd. So on a volume that does not answer, where a stat blocks
uninterruptibly for minutes, `--timeout` and Ctrl-C still end the wait. The
CLI kills the helper and never waits for it; a helper stuck in the kernel is
left behind and ends when the stat returns.

A **look** compares the docs of the active board, and the data files they
read (below), with their files (`docs::report_changes`). The
daemon looks:

- `BURST` (100 ms) after a wake of the watcher (`docs::watch_loop`), and
  again `BURST` after it while wakes keep coming: a save shorter than `BURST`
  is read when it is done, and a file that keeps changing is read each
  `BURST` while it does;
- after each call of the watcher thread to notify, which wakes `watch_loop`
  whether the call succeeded or not (see below): the watch of an open,
  the unwatch of a close or a `BoardDelete`, the watch or unwatch of a data
  file's directory. An open, or a `DataFile`, that watched also looks itself
  once it has registered the doc or the name. Any other open of a doc that is new
  to its board wakes the watcher once it has registered the doc: its stamp
  was read before that, and a change in between may have woken the watcher
  too early. A re-open of a doc already on its board causes no look of its
  own;
- when the active board is sent — connect, `BoardSwitch`, `BoardCreate`,
  `BoardDelete` (`conn::change_and_send_active_board`): before the `Restore` is
  built, so that it carries each new `last_changed_ms`, with a `FileEvent` for
  each change after it. The app reads a doc of a board it has already built
  again on a `FileEvent` only. (A look of the watcher that runs just before
  can send a `FileEvent` ahead of the `Restore`. The app takes it for every
  board it has built that has the doc. For a board it has not built yet it
  drops it, and builds the card from the `Restore` and the file: the content
  is current, and the change time can be one change old.)

There is no timer. A board in the background is not looked at until it is
shown: a change of its doc is reported at the switch, to that board, whether
or not another board was told of the same change before.

A change is recorded, and saved, with or without an app. When its `FileEvent`
reaches no app — none is connected, or the daemon already knows that it is
gone — the doc is held for its board (`DocInfo.untold`, in memory), and the
next look of that board tells it: at the connect, as a rule. A held change is
dropped when the file changes again (that change is told) or is gone. After a
daemon restart the `Restore` still carries the time, and no `FileEvent` comes,
since what was held is gone and startup takes each file as it is. A restored
doc whose file did not answer in time at startup is **unread**
(`DocInfo.unread`, in memory): the first reading of it, by a look, is taken
the same way, with no `FileEvent` and `last_changed_ms` as restored. Each look
of the active board also reads the unread docs of every other board and takes
only that first reading there, so a change after the volume answers is told at
the switch, not swallowed by it. A reading of no file ends `unread` too (the
doc is then like one whose file is gone), and so does a `DocRefresh` that
finds the file, which pushes as for any doc; one that finds no file pushes
nothing and leaves the doc unread. Not
covered: a `FileEvent` that was queued for an app whose connection then
closed before it was written. It is not held, and an app that connects again
with its cards in place keeps the old content until the next change or `↻`.

A doc can name a **data file** (`DataFile`): a file in the doc's own
directory or in one under it, at any depth (2611.0005), judged on the bytes of
the path as given — `docs::is_under` follows no link, works nothing out (a
`.`, `..` or empty component is refused, as `Path` would drop the first and
the last when it compares), and refuses a hidden component (one that starts
with `.`) below the doc's directory. The doc's directory is taken from its
registry key, not from the path the app sent, which `Path` matches to the key
with `//` in it. `docs::record_data` ignores an unknown board (no fall-back to
the active one), an unknown doc, or a refused path, and keeps the registration
that stood before. It is kept with the doc entry (`DocInfo.data`, in memory
only, never saved), so a `DocClose` or a `BoardDelete` forgets it, and every
registration of every board is dropped when the app's connection ends or
another connection takes its place (`Daemon::install_app`,
`Daemon::remove_app`, with the place held, so the end of a connection that
lost the place drops nothing of the one that took it). Its stamp is one per
(board, path): every doc of a board that names the path sees it as one
(`Registry::see_data`). On the active
board the `DataFile` is answered at once, in a look of its own: the file is
taken as seen and a `FileEvent` for it is pushed, the same name again
included. Each look of the active board reads the data files of the board
too, and a look of a board switch reads those of every board
(`Boards::watched_paths`); `docs::take_to_tell` adds a `FileEvent` for each data
file that differs from what was seen (`Registry::take_data_changes`), one for
a path that is also a doc or that two docs name. A `DataFile` for a board in
the background starts from nothing seen, so its file is reported after the
`Restore` of that board's switch. A data change records nothing to save and
is not held when no app is connected: the app sends `DataFile` again after it
connects. `DocRefresh` does not read data files.

A data file beside its doc needs no watch: the doc's directory is watched. For
one in a directory under it, `Daemon::count_data_dir` resolves that directory
on the gate (`PathFs::resolve_dir`) and counts the **resolved** directory as a
doc counts its own, before the look that records the name, since the look's
`apply` holds the `boards` lock. The counts and the watcher thread are keyed by
a path's text and notify by the resolved path: counted by its text, a link
(`self -> .`) gives one watch two texts, and the unwatch of one ends the other.
A directory that resolves to the doc's own, out of the doc's tree, or to a
hidden name below it is counted for nothing; each look still stats the file,
and the app's read refuses what is outside. What a registration counted is
kept with it (`DataRead.dir`, a `DataDir`) and given back for that same
directory, never for a new resolve, when the name is replaced or cleared, the
doc closed, its board deleted, or the app goes; the same name again counts
nothing more. A count that made a new watch is followed by a look before the
`DataFile` handling ends, as an open's is. A directory that cannot be resolved
(not there, not a directory, or out on the gate) takes no count, and one whose
watch fails gives its count back at once; both are `DataDir::Wanted`:
`watch_loop` tries it again at a wake of the file system only (`watch::Wake`:
a source event, or the gate's `returned`), and a `DataFile` that names the file
again tries it too. A try whose registration was replaced, cleared or dropped
meanwhile gives its count back. A name that was held, and so took no count, is
`Wanted` too when the look finds it no longer held (another connection took
the app's place and dropped it meanwhile). The watcher thread's own wake after
a call of the source brings a look and no try: a watch that fails would else
be tried at every look.

`Daemon::look` is the one place that reads a doc's file or a data file for a change. It reads
with no `boards` lock held, gives the reading to its caller under that lock,
and runs one at a time: an older reading must not be applied after a newer
one. Nothing is pushed from inside it.

A file that is not read in time (`reader::PathGate`) — a stat on a
network volume that is gone — is not in the reading: that doc gets no
`FileEvent` from that look, and the other docs, a connect, a board switch and a
`DocRefresh` still answer. The look waits at most twice `READ_LIMIT` (1 s),
whatever the number of such docs, and a later look skips a doc whose read has
not returned yet.

`PathGate` runs every file-system call that it is given on a blocking thread
(`PathFs`: the resolve of an opened path, a stamp, the `.git` walk, and a
new terminal's cwd), and its
caller waits at most `READ_LIMIT`. A key (a path) has one call at a time,
for the opens and the looks alike. An open that finds its key busy waits for
that call within its own limit, then makes its own; a look gives a busy key no
entry and does not wait. A stat cannot be stopped, so a caller that stops
waiting leaves its call on its thread. A call that is left is out once it has
had a full limit: its caller's, or, for an open that waited for an earlier
call first, a limit from the call's own start, so a slow call is not taken
for a dead one. A read of a look's batch has the batch's limit: one
that the batch started just before its deadline is out as soon as the batch
leaves it, as before. An open or a look that comes to an out key gets `Out`
at once until the call returns, and an open that was waiting for the call
already waits to its own limit. A dead path so holds one blocking thread,
however many opens and looks ask for it. When a call that was left returns,
the gate notifies the watcher's wake, so a look runs and reads the doc. Each
call is one flight: a claim (wait for a busy key, or skip it), the call on a
blocking thread, and a landing that leaves the call at its caller's deadline.
A look's batch runs its flights one after the other on one thread, waits
once for that thread or its deadline, then takes each answer that is there
and leaves the read in flight. A stamp that panics gives its doc no entry
(not known, which is not gone), and the rest of the batch is read apart. An open's
resolve is keyed by the path as given and a look by the canonical path, so a
doc opened through a symlink can hold two calls.

Two limits of a look. It can come in the middle of a doc's own save: a save
that takes longer than `BURST`, or one that another file of a watched
directory woke the daemon for just before. The app then reads the file as it
is at that moment, and the next look corrects it. And a file that takes longer
than `READ_LIMIT` to read each time is never reported by a look.

An open (`docs::handle_open`) reads through the gate too: the resolve of
its path (canonicalize and stat, keyed by the path as given), and the `.git`
walk of a doc that is new to its board (keyed by the canonical path), before
the `boards` lock is taken. An open whose resolve does not answer in time
fails with `cannot open {path}: did not answer in 1s`, and is not finished
later. A walk that does not answer gives the doc no repo, and a re-open does
not walk again. The doc's `seen` is the stamp of the resolve.

Startup (`Daemon::new`, before the daemon accepts) reads through the gate too.
`persist::load` builds the boards with no file-system call; then, all at once,
one stamp batch for every restored doc and one `.git` walk for each directory
that has a doc (keyed by the directory, and made from one of its docs, since
the walk starts at a doc's parent): at most twice `READ_LIMIT` in all. A doc
whose stamp is out is restored unread (above), and a directory whose walk is
out leaves its docs with no repo until the next startup. Only then is each
directory sent its `Reconcile`, so that a directory whose read is out is not
asked of notify.

The watcher is behind `WakeSource` (`watch.rs`): `watch(dir)`, `unwatch(dir)`,
and a wake that carries no detail. So a change whose wake was lost is reported
at the next look, not never. `NotifySource` is its one implementation: a
`notify` watcher that wakes the daemon on each event, on the **parent
directory** (non-recursive) of every registered doc — editors and agents
replace files atomically, so a watch on the inode misses rewrites. It has no
debouncer: `notify-debouncer-full` 0.7 gives a path's events only when they
have stopped for its timeout, so a file written with shorter gaps got no
`FileEvent` until the writes stopped. `watch_loop` spaces the looks.

The watch set is one per daemon, not per board. The daemon counts the
registered docs in each directory (`Daemon.doc_counts`), one for each board
that has the doc, and a directory is watched while it has a count.
`Daemon::new` counts each restored doc. After that, three `Daemon` methods
are the only code that changes the count, with the `boards` lock released:
`open_doc` adds one **before** it registers the doc (and takes it off again
when the doc was already on that board), `close_doc` and `delete_board` take
one off for each doc **after** they removed it. So the count is never below
the number of registered docs.

notify's `watch` and `unwatch` read the directory themselves, so they are
called on one thread of their own, the **watcher thread** (`watch::Asks`),
which owns the `WakeSource` and the set of the directories in the stream.
It takes one request, `Reconcile(dir)`, which is level-triggered: it compares
"`dir` has a count" with "`dir` is in the stream" when it comes to it, not
when it was sent, and calls the source only when they differ. So an open and
a close in one directory end with the same watch in each order, and a re-open
that comes before the unwatch of its close was run keeps the watch. A
directory with an out call of the gate (`PathGate::is_out_dir`: the
directory itself or a file in it; the thread asks it inside the runtime's
context, so that it reads the runtime's clock, which is the gate's) is not
asked of notify; it waits in the thread's `retry` set, and the gate's
`returned` sends the thread `Retry`, which reconciles each such directory
again. A directory whose `unwatch`
fails still leaves the set: with the daemon's one watcher and a soft
`RLIMIT_NOFILE` that it only raises, notify takes the path out of the stream
before it can fail, so keeping it would mean it is never watched again. A
directory whose `watch` fails is unwatched again at once: notify 9 can fail a
watch after taking the path into the stream, when FSEvents does not create or
start the new stream, and a directory not in the set is never unwatched. A
watch over notify's FSEvents path budget (a twelfth of the soft
`RLIMIT_NOFILE`) fails with the path taken back and the stream left running. If the thread panics, it logs an error and is not
restarted; every open that needs a new watch then fails at its limit.

Every open sends `Reconcile`. Only the first doc of a directory waits for
the answer, within `READ_LIMIT`: no answer, a directory that is out, or a
watch that fails makes the open fail (`cannot watch {dir}: did not answer
in 1s`, or the error of the watch) and takes its count off again. Any other
open does not wait, so a directory whose watch failed at startup (it was
gone) is watched by the next open in it. A close or a `BoardDelete` that
takes a count to zero sends `Reconcile` and answers at once. At startup the
restored docs are counted and, after their reads, each directory gets a
`Reconcile` that nobody waits for. If notify does not return, only this thread waits: the opens that
need a new watch fail at their limit, and every other open, close and look
goes on.

A `watch` or `unwatch` that changes the watched paths restarts the FSEvents
stream. A restart can lose events that the old stream had not delivered;
notify 9 resumes at the last delivered one. So the watcher thread
wakes `watch_loop` after each call of the source, whether it succeeded or
not. `open_doc` also looks itself when its watch ran, since only that look
is sure to come after the doc is registered.
What is left of the gap: a change made after that look and before the new
stream delivers is seen at the next look.

`delete_board` takes the board's docs off the counts; the thread drops the
watch of each directory that is left with none and wakes a look.
`watch_loop`'s one permit folds the wakes of many unwatches into one look, or
two. Its one caller, the `BoardDelete` handler, also sends the active board
next, and that send looks at the docs of every board
(`conn::change_and_send_active_board`).

`tarmac open` end-to-end: the CLI makes the path absolute (see `protocol.md`,
*CLI session*), connects, reads `TARMAC_TERM_ID` from its env, and sends
`Open`. The daemon canonicalizes
(FSEvents reports resolved paths) and validates it's a regular file, through
the gate, **resolves the target board** (explicit `board_id` → caller term's
board → active), derives repo metadata for a doc new to that board (walks
parents for `.git`, through the gate; an FNV-1a color index, which the app maps
onto its palette without hashing anything itself), counts the doc toward its
parent dir's watch, upserts the doc into that board's registry, and pushes
`DocOpened`.

### Persistence

State is atomic JSON at `~/Library/Application Support/tarmac/state.json`
(override `TARMAC_STATE`). The shape is nested: `{ boards: [{ board_id, name?,
docs, tiles, board?, term_records? }], active }`. Durable: the board set + active id + names;
each board's docs in dock order with read flags / timestamps / `term_id`
provenance; the tile layout (v4 geometry + per-term tile ids); the viewport;
each terminal's record (`term_records: { term_id: { last_cwd?, resume?: { cmd } } }`,
omitted when empty), which a `Layout` never touches. No pid is saved: the
holder of a resume command is in memory only.
Repo metadata is written for inspectability but **recomputed at startup**, on
the gate (*Docs & file watching*) — a `.git` appearing or vanishing between
runs is treated as an observed fact, not trusted from disk.

The save loop waits on a `dirty` notify, sleeps 150 ms to coalesce a burst,
snapshots under the lock, and writes via a temp file + fsync + rename so a crash
never swaps in a truncated file. A missing/corrupt file is never fatal (fall
back to a default single board). A pre-M3 *flat* file (no `boards` key) is
migrated once into a single `board-0` verbatim; writes always emit the nested
shape — lossless and one-way.

The save loop is the only writer of the file, and writes on a blocking
thread. A SIGTERM, SIGHUP or SIGINT (or EOF on a test daemon's stdin,
*Process & connection model*) asks it for one last save before the socket
goes (`Daemon::final_save`): it reads the cwd of every live terminal at once, within `SHUTDOWN_CWD_BUDGET` (500 ms, well inside the app's 2 s
restart wait), writes the state, answers and stops, so no write follows. A
SIGKILL (or `make kill-daemon`) skips it, and loses any `cd` since the last
save.

---

## 4 · The app (`TarmacApp`)

The cockpit glass is a native AppKit application built from the SwiftPM package
in `app/` (Swift 6, macOS 26). There is no storyboard and no nib: `main.swift`
starts the application, and `AppDelegate` reads the preferences and builds one
window (1100×700, also its minimum content size), the menu bar, and an
`AppController`. The app carries no font file: every face is one the Mac has.

**A copy on a read-only disk does not start** (`MoveFirst`, #634): the DMG, or the path
from which macOS runs a translocated app. `main.swift` asks before it makes the
`AppDelegate`, shows one alert that says to move Tarmac to the Applications folder, and
ends. So no daemon runs from the DMG. It would outlive the app, keep the DMG from being
ejected, serve the installed app too, and hang once the DMG is gone. A newer DMG does
not replace the daemon of the installed app either.

### Layering

Three targets with one-way dependencies (`app/Package.swift`):

| Target | What it holds | Tests |
| --- | --- | --- |
| `TarmacKit` | No AppKit, no WebKit. The msgpack codec and `Message` types, `DaemonClient`, and every decision that can be a pure function — one small module per rule (`KeyLadder`, `ReconnectRestore`, `Placement`, `Cull`, …). | `app/Tests/TarmacKitTests/` |
| `TarmacTerm` | The terminal card, usable without the rest of the app: `TerminalEngine`, `FrameReader`, `TerminalRenderer`, `TerminalView`. Links `GhosttyVt`. | `app/Tests/TarmacTermTests/` |
| `TarmacApp` | The AppKit shell: wiring, views, event routing. Depends on both. | none, by design — see the [`coding-style` skill](../.agents/skills/coding-style/SKILL.md) |

Two more executables live beside them: `tarmac-smoke` drives a real daemon over
the socket and asserts the M0 contract end to end, and `tarmac-term-demo` binds
one `TerminalView` to a daemon PTY so the terminal card can be checked alone.

`GhosttyVt` is libghostty-vt as a prebuilt XCFramework — a binary target at
`app/Vendor/` (gitignored), staged by `scripts/fetch-ghostty-vt.sh`
(`make ghostty-vt`). Where it comes from and what pins it:
[The libghostty-vt dependency](#the-libghostty-vt-dependency).

`AppController` is the coordinator: it owns the `DaemonClient`, the event
monitors and the `Board`s. It gathers facts, asks a `TarmacKit` rule, and
applies the answer; the rule is where the test is.

### The libghostty-vt dependency

libghostty-vt is the terminal-emulation library of
[Ghostty](https://github.com/ghostty-org/ghostty) (MIT), and one of the Swift
package's two dependencies outside the SDK; the other is
[Sparkle](#the-sparkle-dependency). Tarmac does not build it: it downloads the
archive Ghostty's own CI compiled.

**What is linked.** The XCFramework holds static archives. The package links
its macOS slice (`libghostty-vt.a`, arm64 and x86_64; the bundle is arm64-only)
into the executable, so a built `Tarmac.app` has no dynamic reference to the
library; nothing is fetched at install or run time.
Every build stages it through the one script — `make app`, `make test`, CI
(`.github/workflows/test.yml`, cached on the script's hash) and
`scripts/dmg.sh` by way of `scripts/bundle.sh` — so a released `.dmg`
carries object code Ghostty compiled.

**Where it comes from.** Ghostty's `release-tip.yml` workflow builds the
XCFramework for each tip release and publishes it in two places, both named as
consumer channels by the commit that added them
([90b706b97](https://github.com/ghostty-org/ghostty/commit/90b706b97),
[PR #12149](https://github.com/ghostty-org/ghostty/pull/12149)):

- the `ghostty-vt.xcframework.zip` asset of the
  [`tip` GitHub release](https://github.com/ghostty-org/ghostty/releases/tag/tip),
  replaced on every tip build, so it cannot be pinned;
- `https://tip.files.ghostty.org/<commit>/ghostty-vt.xcframework.zip`, keyed by
  the full commit hash. The script downloads this one. A commit whose tip run
  skipped the build — one that changed nothing that ships — has no file.

**Why a commit and not a version.** libghostty has no version and its C API is
unstable, so the pin is a commit. It is one commit on `main`:
`GHOSTTY_COMMIT` and `GHOSTTY_VT_SHA256` in the script move together, a bump can
break `TarmacTerm`, and one is to be followed by `make test` and a live
`make qa`. No bump has happened yet.

**What is checked.** The zip's SHA-256 against the value recorded in the
script, at download time, and nothing else; an `app/Vendor/` that is already
staged is trusted on its commit stamp. Ghostty signs the zip with minisign
(public key in its `PACKAGING.md`), but publishes the `.minisig` only beside the
`tip` release asset, not at the per-commit address. The signature is therefore
reachable only while the pinned build is still the tip asset, so the repo keeps
it: `scripts/ghostty-vt-33da6848d63b.xcframework.zip.minisig`, taken from the
tip release on 2026-10-02 while that asset was still the pinned build — the
same SHA-256. The hash says the file is the one the pin was made against; the
signature says Ghostty's key signed that file:

```sh
minisign -Vm ghostty-vt.xcframework.zip \
  -x scripts/ghostty-vt-33da6848d63b.xcframework.zip.minisig \
  -P RWQlAjJC23149WL2sEpT/l0QKy7hMIFhYdQOFy0Z7z7PbneUgvlsnYcV
```

The script does not run this — minisign is not a build requirement — and the
signature here was checked with a plain Ed25519 verification, not with that
command. A bump replaces the signature file, or removes it when the new pin's
signature is no longer published.

**How long the file stays.** Retention is undocumented; a fresh checkout needs
the pinned file or a mirror. Ways out: mirror the zip, build from
`libghostty-vt-source.tar.gz`, or pin a tag.

### The Sparkle dependency

[Sparkle](https://sparkle-project.org) 2.11.2 (MIT) is the updater framework.
What the user sees of it is Tarmac's own (*Updates*, below).

- **Where it comes from.** A `binaryTarget` in `app/Package.swift`: the release
  zip Sparkle publishes, pinned by its checksum. SwiftPM downloads it. The same
  zip holds the tools `scripts/release.sh` signs updates with. Only `TarmacApp`
  depends on it; `make arch-check` refuses an import of it in `TarmacKit` and
  `TarmacTerm`.
- **Where it is found.** `scripts/bundle.sh` puts it in `Contents/Frameworks`
  without its XPC services, which only a sandboxed app uses. The executable gets
  a run path for the bundle and one for an unbundled build, where SwiftPM puts the
  framework beside the binary.
- **What an installed copy trusts.** `packaging/Info.plist` names the feed
  (`releases/latest/download/appcast.xml`) and the public key. The feed and the
  `.dmg` must both be signed with that key. The private key is only in the
  maintainer's login keychain, and a release stops before it builds when the two
  do not match.
- **The feed.** `appcast.xml` in `packaging/` holds one item, the newest version.
  `scripts/release.sh` makes it from the stapled `.dmg`, commits it in the release
  PR, and uploads the bytes that are on `main`. It is signed over its exact
  bytes, so it is never edited by hand. Its version and its signature for the
  `.dmg` are also how a release that stopped knows what it had built.

### The daemon link

`DaemonClient` (`app/Sources/TarmacKit/DaemonClient.swift`) is the one long-lived
connection. It runs on a thread of its own and delivers `Message`s and
`ConnectionStatus` changes to the main queue, in order.

The app holds a `ProcessInfo` activity for its whole life (`AppDelegate`), which
keeps App Nap off. With App Nap, macOS lowers the priority of a hidden app, and
on a busy Mac its reads then stop for longer than the daemon's `APP_WRITE_LIMIT`
(#617). The activity does not stop the Mac's idle sleep.

- **Connect.** Resolve the socket (`ChannelPaths`: `TARMAC_SOCKET`, else the
  per-channel default); a path too long for `sockaddr_un` fails with a reason
  instead of being truncated. On a miss, spawn the daemon — `TARMAC_DAEMON`
  verbatim, else the `tarmacd` beside the running executable — and retry every
  100 ms for 3 s. A daemon this client started that is still alive is never
  doubled.
- **Spawn.** `DaemonSpawner` uses `posix_spawn` with `POSIX_SPAWN_SETSID`: the
  daemon gets its own session, none of the app's descriptors, a clean signal
  state, stdin from `/dev/null`, and stdout/stderr appended to `tarmacd.log`
  beside the socket, so a crashed daemon's panic (logged as a timestamped
  `ERROR`) survives the respawns after it. A spawn first moves a log over 1 MiB
  to `tarmacd.log.1`; a failed move never stops the spawn. Its `PATH` has the
  daemon's own directory prepended, which is how `tarmac open` resolves inside a
  terminal card even under a Finder launch (`DaemonLaunch`). The daemon outlives
  the app.
- **Handshake.** `Hello {role: "app", v: 1, app_version?}`, then `HelloOk`.
- **Version-mismatch restart.** If `HelloOk.daemon_version` differs from the
  app's own version (or is absent), the client reports
  `version mismatch / restarting`, SIGTERMs `daemon_pid` (falling back to the
  child it spawned), waits up to 2 s for the socket file to disappear, and
  reconnects with no backoff. At most once per process: a respawn that still
  mismatches is proceeded against. An app that knows no version of its own never
  restarts a daemon.
- **Backoff.** After a drop or a failed connect: 0.5 → 1 → 2 → 4 → 8 s, then
  15 s, ten attempts in all (`Reconnect`); then `could not reconnect to tarmacd`
  and nothing more.
- **Requests** are fire-and-forget. While no handshake has completed they are
  queued, unbounded and in order, and go out after the next one does.
- A frame that does not decode is skipped; only a stream that can no longer be
  read ends the connection.

`ConnectionStatus.connected` turns true as soon as the socket connects; the
controller's own `connected` flag — what gates a spawn — turns true on
`HelloOk`. The daemon has 5 s to start its answer to `hello`
(`Timing.handshakeTimeout`); after that the client closes the link and connects
again after the reconnect delay. Connection state is app-local: the status bar
prints `attached` once the handshake has completed, `connecting…` while it is
pending (`ConnectionStatus.shown`), or the reason. On the drop of a link that
completed its handshake (`ConnectionStatus.endsLink`) the app toasts `tarmacd
connection lost` and changes no card — there is no "detached" card state. The
end of a link that did not, such as the restart of a daemon of another version,
is not a drop. The reconnect's `Restore` is what
reconciles the cards ([*Restore and reconnect*](#restore-and-reconnect)).

### The sample log

The app writes stderr only, and an app started from Finder has `/dev/null`
there. So the app keeps a record of its own beside `tarmacd.log`:
`tarmac-app.jsonl` in the socket's directory, one file for each channel
(`SampleLogFile`, spec 2611.0004). It is local, and nothing is sent.

- **Lines.** One JSON object for each line, keys sorted (`SampleLine`), in the
  shape of the OpenTelemetry log data model: `ts` (UTC, RFC 3339, milliseconds,
  `Z`), `severity`, `event`, `attrs` and `resource` (`process.pid`,
  `service.name` `tarmac-app`, and `service.version` when the app names one).
- **`tarmac.sample`** (`INFO`): one line every 300 s from when the controller
  starts, and one more, once, when the first `restore` of the active board
  was applied, so that the first line has the daemon's keys and the boards. A
  reconnect adds no line. Its `attrs`: the memory of the app, of the daemon
  (`hello_ok.daemon_pid`, forgotten with the link) and of the web content
  processes (their count of distinct pids, the sum, and the largest with its
  card's path); the boards the daemon lists and the boards the app has built;
  the terminal, markdown and HTML cards on those boards; and the largest count
  of pending pushed events of one HTML card since the sample before, with its
  path. Each memory value is a footprint in bytes (`ri_phys_footprint`, which
  is what Activity Monitor shows), not a resident size (`ProcessUsage`). A
  value that cannot be read is left out, with its partner keys.
- **Energy and window time**, in the same line, to compare what the app uses
  while its window is hidden and while it is not (#617 keeps App Nap off).
  `tarmac.app.energy_nj` and `tarmac.daemon.energy_nj` are the nanojoules the
  process has used since it started (`ri_energy_nj`);
  `tarmac.webcontent.energy_nj` is an object of the same by pid, since a sum
  would fall when a process ends. `tarmac.window.visible_ms` and
  `tarmac.window.hidden_ms` count from the app's start and only while the Mac is
  awake (`WindowTime`); hidden is a window with no part on screen: hidden,
  minimized, fully covered or on another Space. All of them only grow, so the
  use between two lines is their difference, taken for one `process.pid`
  (`tarmac.daemon.pid` for the daemon). Where macOS counts no energy, as in a
  virtual machine, those keys are left out. Apple does not document what
  `ri_energy_nj` counts: compare with it, do not bill with it. WebKit's GPU and
  Networking processes are not in it.
- **`tarmac.card.pending_events.over_limit`** (`WARN`): one line when the
  pending events of one HTML card go over 1,000 (`HTMLCardSession.pendingLimit`).
  A card gives it once at most between two sample lines, so a card that goes
  over in each turn of the main loop cannot fill the file. The sample
  line's `tarmac.card.pending_events.over_limit.times` is how many times the
  HTML cards went over the limit since the sample before, 0 for none.
- **Growth.** Before each append, not only at launch, a file over 1 MiB moves
  to `tarmac-app.jsonl.1`, which replaces an older one. A failed move or open
  drops the line. No directory is made.
- **Web content pids.** WebKit has no public API for them. The app reads the
  SPI `_webProcessIdentifier`, and only when the web view `responds(to:)` it;
  0 (before the first load commits) is unknown. Without the SPI, the four
  `tarmac.webcontent.*` keys are left out and nothing else changes.
- **Threads.** The counts and pids are gathered on the main actor; the
  footprints are read and the line is appended on one serial utility queue
  (`app/Sources/TarmacApp/SampleLog.swift`). In a DEBUG build only,
  `TARMAC_SAMPLE_INTERVAL_S` (a number of seconds, at least 1) replaces the
  300 s.

### The board

A board is one `BoardView` (`app/Sources/TarmacApp/BoardView.swift`). The app
holds one `Board` per daemon board; only the active board's view is in the
window. A backgrounded board keeps its cards and terminal views alive
off-window, so its shells keep taking output and are current on switch-back.

**Viewport.** `Viewport {zoom, cx, cy}` is a zoom and the world point at the
middle of the view: `view = (world − center)·zoom + viewportCenter`, both spaces
top-down. Zoom is clamped to 0.1…3.0 on every path. The surface is a flat fill.
A board with no persisted viewport opens at 100 % on its boot terminal
(`Placement.openingViewport`).

**Zoom is a pure view transform.** A card's `frame` is its rect on screen. Its
chrome — border, header, shadow, ring — is laid out at zoomed metrics
(`CardScale`, `CardBox`), so it is drawn sharp at every zoom rather than
stretched. The body alone is not: it keeps its world size inside a container
whose frame is the body's place on screen and whose bounds are the body's world
size. So a terminal's cols×rows and a doc's wrap points never change with the
zoom; only a card resize changes them. Above 100 % the body's layers are
rasterised denser by the zoom, up to 3× (`CardRaster`).

**Device-pixel snapping.** Each card's on-screen origin and size are rounded to
whole device pixels (`backingAlignedRect`) — the size by itself, so a pan never
changes it. A border is whole device pixels and never thinner than one
(`CardScale`). Moving the window to a display of another density re-snaps
everything.

**Culling.** A card whose world frame does not intersect the viewport grown by
one full viewport on every side is hidden (`Cull`) but stays in the hierarchy: a
terminal keeps taking output, a doc keeps its scroll. A culled card takes only
its place and its body size; its chrome is not laid out until it is shown
again. A board that is not in the window has no viewport and culls every card.
Each flip is reported once (`CullLedger`), and a culled HTML card's document is
told, so that it pauses.

**Pan, zoom, fly.** The wheel is routed before it is dispatched (`BoardWheel`):
over the body of the *selected* card it scrolls that card's content; anywhere
else on the board it pans; with `⌃` held, or as a trackpad pinch, it zooms about
the pointer. A fly eases the viewport over 300 ms (`BoardFly`; instant under
Reduce Motion) and is cancelled by any pan, zoom or viewport jump; only a fly
that lands is persisted. `⌘T` flies by the shortest pan that shows the whole new
card, at the same zoom, and not at all when the card is on screen. On an axis
where the card is bigger than the view, its left or top edge goes to the view's
(`BoardFly.destination(revealing:from:viewSize:)`).

### Cards

A card (`CardView`) is a 30-high header over a body inside a 1-wide border
(`CardBox`), identified as a terminal by `term_id` or a doc by path (`CardID`),
and placed by a world-space `CardFrame {x, y, w, h, z}`.

- **A new card's size.** A new doc is 840×640. A new terminal, from `⌘T` or
  `tarmac term new`, takes the size of the terminal it is placed beside, so a
  size the user chose carries on (`TermPlacement.newTerminalFrame`). With no
  terminal to take it from, as for a board's first one, it is 960×640
  (`Placement.termFrame`, `Placement.docSize`). A card with a saved frame
  keeps it. A new card takes the first slot that overlaps no card
  (`Placement.firstFreeSlot`).
- **Selection.** One card per board can be selected: it wears the teal border
  and its body takes the wheel. A press on a card selects and raises it —
  except on a header control or a doc's link, which act by themselves
  (`CardPress`); a press on the bare board clears the selection. Raising sets `z` above every other
  card and re-sorts the card views in place — a card is never taken out of the
  hierarchy to restack, which would resign its first responder, sever a press in
  flight and reload a web view.
- **Move.** Dragging the header moves the card: it follows the pointer from the
  first point of travel. The press counts as a *move* — the card lifts, and on
  release a doc detaches — only once the pointer has gone more than 3 points on
  either axis (`CardDrag`); short of that it is a click, which selects. **Gravity:** moving or resizing a terminal carries its attached docs (`CardCarry`):
  on each axis a doc follows the terminal edge it faces, and one between the
  edges follows only a move;
  a completed move of a doc detaches it (persisted as `loose`) and clears its
  fresh mark. A resize never detaches.
- **Resize.** Eight invisible handles — corners and edges — that keep a fixed
  size on screen at every zoom (`CardHandles`); the cursor is the affordance.
  The minimum is 160×90 world units (`CardResize`). A doc card has no top-right
  handle: its `✕` is there.
- **States.** `prime` (the board's prime terminal: tinted header, deeper
  shadow), `quiet` (a live non-prime terminal steps back while a prime exists;
  docs are never dimmed), `dead` (an exited terminal held open), `fresh` (a doc
  an agent just opened: a teal ring and `✚ now`), `selected`, and `borrowed` (an
  HTML card holding the keyboard: amber border and ring). `CardChrome`,
  `CardDim` and `CardRing` decide how they combine.
- **Scroll thumb.** Every card kind says where its content is scrolled to as
  one value, `ScrollMetrics {offset, visible, total}`, in its own unit — a
  terminal's rows, a page's pixels — and the card draws one thumb from it, the
  same on all three (`ScrollIndicator`). It is chrome, laid out on screen like
  the header: 10 wide and 2 in from the body's right edge, never shorter than
  24, clear of the rounded bottom corner; a dark fill with a light hairline,
  both opaque, so it is the same on every page. It shows when the wheel router
  gives the card a wheel and fades a second after the last; a pointer over it,
  or a press on it, holds it, and the hold starts again when the last of the
  two lets go (`ScrollIndicator.Visibility`). Hover alone shows nothing,
  deselecting the card hides it at once, and a card whose content fits has
  none. While it shows it can be dragged: a point on it is the thumb's ahead
  of the resize strip (`CardHit`), and a faded thumb is not there at all. A
  drag keeps how far below the thumb's top the press landed and asks the
  content for the offset that holds the thumb there (`ScrollDrag`, the
  inverse of the thumb's place); the content scrolls and reports, and the
  thumb is drawn from the report, as for a wheel. A wheel over the thumb is
  still the card's (`BoardWheel.route`), and the thumb hands it to the body
  under it. A press on it reaches nothing under it and takes no keyboard
  focus.
- **Doc header.** Glyph, repo dot (only when the daemon gave a `repo_color`),
  the file's basename, `← <owner>` chip, `✚ now`, `✎ Ns` recency (for 30 s after
  a change), `↻`, the console badge (HTML cards), `✕`. A terminal header has a
  glyph and a label; it has no close button. It shows the `resume` chip, before
  its report chip, while its terminal has a recorded resume command (below).

### Terminal cards

`TarmacTerm` is four pieces with one job each.

- **`TerminalEngine`** wraps one libghostty-vt terminal: feed bytes, resize,
  read modes, and encode host events — keys, mouse, paste, focus — from the
  terminal's live state. Through `TerminalEffects` it also answers what
  libghostty-vt leaves to the embedder: device attributes, size and
  colour-scheme reports, title, working directory, bell, clipboard writes and
  the synchronized-output hold. Shells block on some of those replies.
- **`FrameReader`** copies the render state into a value `TerminalFrame`,
  re-reading only the rows the library marks dirty, and every row when a
  default colour changed: a program that sets one (`OSC 10`, `OSC 11`) makes
  no row dirty.
- **`TerminalRenderer`** draws a frame with CoreText. Layout is in points and
  every fill is snapped to the context's device pixels, so the grid is seamless
  at any zoom. A character the terminal face lacks is shaped as a CoreText
  line, which brings font fallback (CJK, emoji). The terminal face is the
  family the user chose, or the system's monospaced font (`TerminalFonts`). A
  family with no italic has its upright face slanted, and one with no bold
  gives its regular face; box-drawing, block and Powerline characters are
  never set italic, so their rules still meet. Setting `fontFamily` or
  `fontSize` rebuilds the renderer, and the new cell size reaches the program
  as a resize.
- **`TerminalView`** is the `NSView`. It owns no PTY: output comes in through
  `feed`, and everything the user does leaves through `onInput`. The
  terminal's own replies and reports (engine answers to a program, focus and
  colour-scheme reports, a hover report) leave there too, each tagged with its
  source (`InputSource`: `.user` or `.terminal`). Policy stays
  out of it — key bindings, link opening and clipboard permission are closures
  the host sets.

**Grid.** The view lays out in its own bounds (`TerminalGridLayout`): the whole
cells that fit inside the padding, anchored to the bottom. Because the board
scales the body's container and not the view, zoom never changes cols×rows. The
daemon is told a size only when the measured grid differs from the last one sent
and the card is on screen (`TermGrid`), so a backgrounded board never shrinks a
live PTY; its terminals are caught up when the board is shown.

**Keys.** `keyDown` first offers the chord to the host's `keyOverride` — the
line-editing keys `⌘⌫`, `⌘←`, `⌘→`, `⌥←`, `⌥→`, `⌥↑`, `⌥↓` (`TermKeyBinding`) —
then runs the input context and hands the result to libghostty-vt's key
encoder, which speaks the kitty keyboard protocol when a program asks for it.
`⌥` is Alt: the key's letter is read from the ASCII-capable layout, so
`ESC`-prefixed chords work under a CJK input source. `⌘` chords belong to the
menu — except plain `⌘C` with nothing selected while a kitty-keyboard program
runs, which is that program's own key.

**IME.** `TerminalView` is an `NSTextInputClient`: the input context composes
into marked text, drawn as a preedit at the cursor, and a commit goes out as one
key event. Control chords and `⌥`-as-Alt skip the input method unless a
composition is in flight. The preedit carries the input method's own caret, and
the candidate window is anchored at that caret whatever range the input method
asks about — Zhuyin asks about the whole composition, which would leave the
window at its start. A key is named to the program by the Latin letter on it
(`KeyTranslation`), so `⌥B` is alt+b under a non-Latin input source too.

**Mouse and selection.** While the program tracks the mouse it gets the reports
(libghostty-vt's mouse encoder); `⌥` hands a drag back to selection. Otherwise
libghostty-vt's selection gesture decides what a click sequence selects —
cells, a word, a line, a rectangle with `⌥` — and the selection is the
terminal's own, so it tracks its text through scrolling. A drag past the edge
autoscrolls. Copy, Paste and Select All are the Edit menu's; a right-click
selects the word under it and offers the same three. The wheel scrolls the
scrollback (5000 lines), walks the alternate screen as arrow keys, or is
reported to a mouse-tracking program. The view tells its card where the
viewport is in the scrollback whenever that changes (`onScrollChanged`), for
the scroll thumb; the alternate screen has no history, so no thumb. A dragged
thumb sends the viewport to a row (`scroll(to:)`, the engine's absolute-row
scroll); at the last row it can start at, the viewport follows output again. A click on an OSC 8 hyperlink or a
spelled-out URL opens it in the browser — `http(s)` only in both cases; a URL the
terminal wrapped over several rows is one link, from any of them. So is one the
program broke over rows itself, which nothing marks and Claude Code always does:
the one place the terminal reads layout rather than a fact (`TerminalLinks`) — a
row that ends in a word at its last column goes on with the next row's first
word when the two are too long to have fitted on one row. Two words that happen
to lie that way are taken for one, so a URL nearly as wide as its row that ends
at the edge can take the word below it; a row that stops short of the edge is
never joined. A link opens
under a program that tracks the mouse too, which is still reported the click;
a `⌃` or `⇧` click is that program's alone (Claude Code opens a `⌃`-clicked URL
itself), and so is a drag.

**Honest signals.** The label starts as `shell`; each `TermProc` and each
non-blank OSC title overwrites it, last writer wins (`TermLabel`). `Bell` turns
the header's glyph amber and shows an amber `●` there until the user sends
input to that PTY (a key, a paste, text, a mouse click, drag or wheel step) or
the card becomes prime by a press. Engine replies, focus reports, colour-scheme
reports and hover motion never clear it. The view's own bell and OSC 52
clipboard hooks are left unset on purpose: the daemon's `Bell` is the observed
fact, and a program may not overwrite the user's clipboard.

A `TermReport` shows a **report chip** before the bell dot: `report · <age>`
(`<1m`, `Nm`, `Nh`, `Nd`), amber for `blocked`, `Theme.ok` green for `done`,
read again every 30 s (`ReportChip`, `TarmacKit`). It is the doc card's owner
chip form (`ChipView`: mono, a 1 px border, no fill); a read report keeps the
kind's colour on its border and its text goes faint. It has no tool tip: the edge pill and the inbox quote the text in `“”`, as a claim of
whatever process sent it. The app sends `Input.typed`
for the user's own input only, so a hover report or an engine reply never reads
it. A dead card drops its report (`holdOpen`), and a lost connection clears
every chip; the next restore brings the shown board's back. The inbox
(below, *Wayfinding and overlays*) lists the same report, from every board.

A cold spawn whose record kept a resume command **resumes by itself** (spec
2612.0003, `AutoResume`): there is no panel and no key press, and every command
that `ResumeCommand.check` accepts runs, not only the hook form. From the
card's creation the card is *guarded*: it shows one line, `resuming…`, pinned
to the bottom of its body over its content (it takes no press; a press on it
reaches the card), and every user byte for that PTY — a key, a paste, a mouse
report — is dropped, not held (`terminalDidSend`). The engine's own answers
(DA1, cursor and focus reports) still go: a shell can wait for one before its
first output. At the card's first non-empty output the command goes once, with
one carriage return, as typed input, so the daemon drops the record (2611.0011
D6); the guard opens. If no output came 5 s after the spawn was sent (the
deadline counts from the send, not from the card's creation, and keeps running
across a lost connection), the guard gives up: the command does not run, the
guard opens, and a toast says `resume skipped` / `the shell printed nothing in
5 s` / `the resume chip copies the command`. A give-up sends nothing to the
daemon, so the record stays unclaimed and the next cold spawn tries again. The
app→daemon `resume` with no command has no caller now; it stays on the wire.
A held card's death (`holdOpen`) clears its guard.

A live terminal whose recorded command is known shows a **`resume` chip** in
its header (`ResumeHeaderChip`), also while it runs as usual and while it is
resuming; a dead card has none. Its tool tip is the whole command. A click puts
the command on the pasteboard and toasts `resume command copied`; it never runs
anything, and it neither selects the card nor moves the keyboard. The app keeps
one recorded command for each terminal (`TerminalSession.recordedResume`,
`RecordedResume`): from each restore's `term_records`, live terminals included,
and from each `term_resume` push. Every value passes `ResumeCommand.check`.

A dead card with a record, or one that died of its own exit while the app ran,
shows a strip of `reopen here  ⏎` and `in <folder>` (`DeadCardOffer`; it names
no command, spec 2612.0003 D12; a press or Return reopens it: *Restore and
reconnect*, *The records*).
`↻` means refresh only: no resume or reopen text uses
it. The `resuming…` line and the strip are one view (`OfferStripView`), a sibling of its card in the card layer,
stacked just above it, so it is drawn at full opacity on a dimmed dead card,
and it wraps inside the card's width. It takes the chip metrics (`ChipMetrics`)
and a border, but unlike a header chip it is filled with the terminal's
background (`termBg`) and drawn in `Theme.text`: it lies over terminal text,
which a chip with no fill would let show through.

**Exit.** `TermExit` decides: a non-zero or signal `Exit` toasts and holds the
card open *dead* — dimmed, taking no input, never persisted (only a card lost
to a daemon restart is, spec 2612.0003 D13); a clean exit
removes the card; a clean exit of the board's last live terminal replaces it
with a fresh shell at the same frame. Nothing is respawned after a failure.
`⌘W` on the selected terminal card removes it at once, sending `TermClose`,
for a dead card too, whose record the daemon then deletes (spec 2611.0011,
D12), and — as with a clean exit — replaces the board's last live terminal
with a fresh shell (`FocusedClose`).

**Scrollback restore.** Every terminal card, when it is created, sends
`ScrollbackRequest` and holds that terminal's live `Output` — up to 256 KiB —
until the `Scrollback` reply arrives (`ScrollbackGate`, run by
`app/Sources/TarmacKit/ScrollbackRestore.swift`). The ring *replaces* what the
card shows: the view is reset, then the ring is *replayed* — fed with the PTY
reply, bell and clipboard hooks muted, since its queries were answered when
they were live. What was held is discarded, because the ring is a superset. An empty ring —
the daemon's answer for a terminal that has exited — replaces nothing, so a dead
card keeps its screen. The
hold has no time limit: what is held can be the daemon's own replay of the
ring, and to feed it as live output would answer its queries into the shell
(#618). The daemon always replies; one older than v0.10.0 does not know the
request, and against it a terminal card stays blank. A lost connection releases
the held bytes in order, muted like a replay. On a board's first `Restore` on a new connection — the active
board at the reconnect, any other when it is next switched to — the gate is
armed again for each of its surviving terminals, so the daemon's one-time
`Output` replay is never appended to history the card already shows.

### Doc cards (markdown)

A markdown doc card's body is `DocWebView`: one `WKWebView` per doc, loading a
bundled page (`DocTemplate.html`) whose content policy forbids script. The doc's
raw HTML is kept as written and never runs. The app's own scripts — `marked`,
`doc-layout.js` and `doc-render.js` — are injected into a separate content world
(`CardWebView`), where nothing the doc carries can reach them or the message
handlers they post to. No cookies, cache or storage outlive the app.

- **Render.** The app reads the file off the main thread — a read error renders
  as an inline message — and the page renders it with `marked` on arrival, on
  restore, and on every `FileEvent` for that path, on every board that has the
  doc.
- **Front matter** (spec 2611.0022). The read splits a YAML-like block at the
  doc's top (`DocFrontMatter`: a `---` line, then only key, `- item`,
  indented and `#` lines, then `---` or `...`) into fields, a text or a list
  each, and the page renders only the body after it. It is not a YAML
  parser: a line it does not know joins the field above it.
- **Sidebar** (spec 2611.0022). The page shows the fields (a list as chips)
  and the outline — the doc's `#`–`###` headings from marked's tokens, a raw
  HTML heading not among them — in a sidebar on the card's left, or on its
  right when the *Documents* pane says so (spec 2611.0025), laid out at
  3× with its own scaler like the prose, so a zoom does not re-wrap it. The
  entry of the current section (the last heading above a reading line 24px
  below the view's top, or the last one at the doc's end) is marked in the
  agent colour, and a click on an entry scrolls its heading to 8px below the
  top. The mode is `DocSidebar`'s: a card of 632 or wider, as a new one is,
  docks it (160–420, standard 240) and the text re-wraps beside it; a
  narrower card shows a 30px strip with `{}`, `≡` and a tick per `#`/`##`
  heading, whose icon slides the panel over the text, with no re-wrap, until
  a press on the text or the icon again. A drag of the grip on its inner
  edge resizes it live, below 160 collapses it, and a double-click sets 240;
  a doc with no fields and no heading has none, which the page alone decides
  from what it rendered.
  `CardView` holds the card's choice (`DocSidebar.Stored`: a width and open),
  and the doc tile keeps it as `sidebar_w`/`sidebar_open` (spec 2611.0024): a
  restore seeds the card through `DocSidebar.restored`, which drops a width
  outside 160–420, and a report that changes the choice
  (`DocSidebar.storesChange`) schedules a layout. A narrow card's open overlay
  is never kept. `DocWebView` sends the page its state
  (`DocSidebar.pageState`) with each layout and action, and applies the page's
  `docSidebar` reports (`DocSidebar.Action`, `apply`). Every decision of the
  page's is a DOM-free rule of `doc-layout.js`.
- **Layout** (spec 2611.0021). The text is a column of 46em of the prose's own
  size, centred in the card. A markdown table (in a `.doc-table` box) and a
  code block of the prose itself may be wider, up to 1040px, centred on the
  column; content wider than that scrolls sideways inside its own box, with a
  visible scroll bar. `doc-layout.js` renders through its own `marked`
  instance, DOM-free so XCTest runs it in JavaScriptCore: it wraps each table
  token and gives the cells of a column whose body text reaches a width of 40
  (an East Asian wide character counts 2; inline code does not count) the
  class `doc-text-col`, which keeps that column at least 220px wide.
- **Zoom.** The web view is kept at the card's on-screen size
  (`ScreenSpaceHost` undoes the body container's scale for it), so WebKit lays
  out and rasterises at real screen points. The page carries the zoom itself:
  prose is laid out once at a fixed 3× and scaled by `zoom/3`, so a board zoom
  never moves a wrap point and the scale is never an upsample. While the zoom
  is changing the web view is left alone; it takes its new size once the zoom
  has held still for 150 ms. WebKit draws a resized web view in its own
  process and presents that frame a few display frames later, so the host's
  bounds wait for it (`PresentedResize`, through WebKit's private
  `_doAfterNextPresentationUpdate:`, with a 250 ms fallback): a shrink sends
  the layout first, a grow takes the new frame under the bounds it was last
  fitted under. So after a zoom the old frame stays stretched, as it was while
  the zoom moved, until the new one is drawn, and a web view that grows never
  shows WebKit's default colour beside its old frame. One resize waits at a
  time: a size asked for meanwhile (the latest only) is staged when it is
  presented, so a grip drag follows at WebKit's presentation pace. The same
  host and the same wait carry an HTML card's web view, on a card resize as
  on a zoom.
- **Scroll.** The reading position is kept as `scrollTop / scrollHeight`, so it
  survives a re-render, a zoom and a card resize. The page reports the
  scroller's position to the card on every scroll and layout, for the scroll
  thumb, and its own scrollbar is hidden. A dragged thumb sets the scroller's
  position (`tarmacDoc.scrollTo`).
- **Images.** A local `<img src>` — doc-relative, absolute, or `file://` —
  and each local URL of the `srcset` of an `<img>` or of a `<source>` in
  `<picture>` are re-addressed (`DocImage`) to the `img` host of
  `tarmac-card://` before they are fetched; other schemes are left as
  written. Only the doc's own top frame loads from that host: every doc web
  view carries a content rule
  (`DocFrameRule`, compiled once by `DocFrameRules`) that blocks
  `tarmac-card://img/` in child frames, and the page is not loaded until the
  rule is attached.
- **Links.** Only an absolute `http(s)` link opens, in the system browser; the
  page itself never navigates (`CardNavigation`, `ExternalLink`). A frame the
  doc's raw HTML embeds may hold an `http(s)` page or inline content
  (`about:blank`, `srcdoc`), never a local file or a `tarmac-card://` document,
  and nothing in a frame loads a local image. If WebKit refuses the content
  rule, no `http(s)` page is framed at all
  (`CardNavigation.doc(_:framesGuarded:)`).
- **Header.** `↻` sends `DocRefresh`; the daemon's `FileEvent` is what reloads.
  `✕`, or `⌘W` on the selected doc, removes the card, its registry entry and any
  borrow, and sends `DocClose`.

### HTML cards

A doc whose path ends `.html`/`.htm` is an HTML card (`DocKind` — derived from
the path, never stored, so the wire protocol knows nothing about it). Its body
is `HTMLCardView`: a web view holding a small host page (`card-host.html`) whose
one element is `<iframe sandbox="allow-scripts" allow="">` pointed at
`tarmac-card://doc/<percent-encoded path>?v=<mtime>`. The document runs real
JavaScript at an opaque origin: no load that its CSP governs, no forms, popups
or top navigation, no permission-policy feature, and no handle on the app. The
CSP is not a network boundary: Tarmac closes no path that a CSP does not govern,
so the script of a card is to be trusted no more than that of a page in a
browser.

- **Scheme handler.** `CardSchemeHandler` answers `tarmac-card://`; what to
  serve is `CardSchemeRouter`'s decision, and the file is read off the main
  thread. The `doc` host serves the file as `text/html` with a strict response CSP
  (`CardProtocol`: `default-src 'none'`, inline script and style only,
  `data:`/`blob:` media) and the shim's `<script>` at `ShimPlacement`'s offset,
  after the file's leading doctype. A file with a doctype is in the mode that
  doctype gives, and one with none is in quirks mode, as in a browser.
  A request that carries an `Origin` header — XHR, `fetch`, a `crossorigin`
  load — is answered 403 on either host before the disk is touched: no page
  the app loads reads the scheme by script. The `img` host serves bytes for
  allow-listed image types only, never HTML (`ImageProtocol`); the path is
  resolved with `realpath` and the file it leads to is the one judged, typed
  and read, so a name that is an image's and leads to anything else is refused
  unopened. A file over 64 MiB is refused on either host
  (`FileBytes.sizeCap`), from its size at open and again while it is read.
  Each web view is served only its own host — an HTML card's
  the `doc` host, a markdown doc's the `img` host — so a markdown doc cannot
  frame a local file as an unsandboxed card document.
- **The shim** (`card_shim.js`) is everything a document can observe of its
  host: it gives the document a default colour scheme, so that a document
  that states none follows the app's appearance (one
  `<meta name="color-scheme" content="light dark">`, which any `color-scheme`
  in the author's CSS beats, and which the shim removes when the author's own
  meta is parsed); it tells its parent that the document has started
  (`started`, its second act, before any author script runs); it
  relays `console.log`/`info`/`warn`/`error`, uncaught errors, unhandled
  rejections and `Escape` to its parent,
  declares `--tarmac-prose-size`, `--tarmac-prose-font` and
  `--tarmac-mono-font` on the root, in one `:root` rule of a constructed
  stylesheet (so that the author's `<html style>` is kept and the author's own
  `:root` rule does not win), from values filled in at load and from `fonts`
  messages (from the parent only; `started` stays its second act),
  caps the width of media (a constructed stylesheet adopted at boot, before
  the font sheet, in every HTML card: an `img`, `canvas`, `video` or an `svg`
  with a `viewBox` is at most 1080 px wide and is scaled, not cropped; its
  `:where()` rules lose to any author rule of non-zero specificity, or an
  inline style, on the same property; spec 2611.0023),
  applies the zoom, and in a magnified card draws the list markers it can
  reproduce itself (it marks such an `li` with `data-tarmac-marker` and adds
  one more constructed stylesheet, because WebKit draws a native outside marker
  and the item's first line too far left under a root zoom; spec 2611.0019),
  gates the document's schedulers, scrolls the root where
  the host says while the card's scroll thumb is dragged (`scrollTo`, a
  finite number, from the parent only), and reports where the
  document's root is scrolled to — as the event happens, with no frame or
  timer asked for — while hiding the root's own scrollbar. A document can
  forge that report as it can a console line; `ScrollMetrics` refuses what
  describes no scroller. Its parent is the host
  page, whose script (`card-host.js`, in the app's content world) carries
  messages and bounds them: a console entry is cut to the 1000-character line
  the app keeps and posted with the count of what was cut, and any other
  message is carried only if its JSON is at most 1000 characters. What they
  mean is `HTMLCardSession`'s. Two messages are the host page's own business:
  `started` stops there, and `shown` is carried from no card.
- **First paint.** Before its document is on screen a card's web view has
  white to show, whatever the theme: the host page for a frame or two before
  it is first drawn, then the frame with no document in it. So `HTMLCardView`
  keeps the web view out of sight, and the card shows its own `bg1`, from the
  moment the host page or a document is asked for (a first load, a live
  reload, a web process that died) until the host page says `shown`. The host
  page says it two of its own frames after the document started — the
  shim's `started`, or the frame's `load` for what is served with no shim (a
  file that cannot be read) — and not for a source that was replaced in
  between. The app can have asked for a newer source than the page knows of,
  so the app numbers each load (`LoadCount`), the page returns the number in
  `shown`, and `HTMLCardSession` obeys only the word for the current load.
  The shim's `started` names its document's address, and the page does not
  count a start that names the source the frame had before, when that was
  another address. A frame `load` names no document, but a new source stops
  the old document's load, so it is the one of the source last given; it
  can come before what that document posted while it loaded, so the page
  decides it behind a word it posts to itself (spec 2612.0002). A culled card's
  page draws no frames, so its word comes when the card is in view again. A
  request that is never answered leaves the card at `bg1`. A markdown card's
  web view (`DocWebView`) is kept out of sight the same way, from the moment
  it is made until two frames after its page has loaded: in view before
  that, it would show the system's canvas, not the theme's.
- **Shield and borrow.** A transparent shield covers the document: a press
  selects the card, a wheel over the selected card is handed on to the web
  view, and nothing else reaches it. A double-click *borrows* the card —
  app-wide, one at a time (`CardBorrow`): the shield comes off and the document
  takes the keyboard. `ESC` un-borrows and
  returns the keyboard to the prime terminal, whether the document (through the
  shim's relay) or the app saw the key.
- **Wheel.** The document scrolls natively, shielded or borrowed. The card's
  web view (`HTMLCardWebView`) rewrites each wheel event's delta into the
  document's own units before WebKit sees it (`CardWheel`): `3 / zoom` units a
  screen point under magnify, whole units with the residue carried for a
  trackpad, scaled lines for a notched wheel; in reveal the event passes as it
  is. So the content moves with the finger at every zoom, and what scrolls is
  what is under the pointer, a nested scroller included. A selected card's
  document therefore sees `wheel` events; it sees no press and no key until it
  is borrowed.
- **Zoom.** Two modes, chosen per document load from
  `<meta name="tarmac-zoom">` (`ZoomMode`). **Magnify**, the default: the
  document is laid out once at root zoom 3 in a box 3× the card's and shown
  scaled by `zoom/3`, so a board zoom never re-wraps it (the shim then draws
  the list markers itself, *The shim* above). **Reveal**
  (`content="reveal"`): the document is laid out at the card's real on-screen
  pixels and sized again once the zoom has settled. Either way the web view
  takes a new size as a doc card's does (*Zoom* above): it keeps its old frame
  until WebKit has presented one at the new size.
- **Live reload.** A `FileEvent` with a new mtime changes `?v=` and reloads the
  document — its JS state is lost, its console kept; an unchanged mtime reloads
  nothing.
- **Data file**. A document names one JSON file with
  `<meta name="tarmac-data">`, and each change of that file reaches the loaded
  document with no reload. The shim puts the name in its `ready` (`data`,
  null for none; left out, with a console line, when it alone would take the
  message over the host page's 1000 characters) with the document's address
  (`source`). The host page takes `source` and any `load` of the card's off
  before it measures, and stamps the first `ready` it carries after a load
  has started with that load's number — never one from the source the frame
  had before — so a card cannot stamp a load, and one document names one
  file. `HTMLCardSession` takes the name only from a `ready` stamped with the
  current load and judges it in the text (`CardDataPath`): a file in the
  HTML file's own directory or in one under it, at any depth, or a refusal
  (outside, no file, or a hidden name below that directory) that is one
  console line. An accepted name, or the clearing of one, is a
  `data_file` the controller sends for the card's board and doc, and
  `CardDataRegistrations` keeps it, so that a `file_event` for a data path
  reaches each card that reads it, on every built board, and every
  registration is sent again at `hello_ok`; a closed card and a removed board
  are forgotten. A card that is told of a change reads the file off the main
  thread, one read at a time, and none while culled (it reads once when back
  in view): `CardDataRead` resolves both files, refuses a data file that is
  not under the resolved HTML file's directory by whole components, as bytes,
  or that has a hidden name below it, reads the resolved file within
  `FileBytes.sizeCap` and takes it only as UTF-8 that passes `StrictJSON`. A
  result is delivered only to the load and the file it was read for: the
  view hands the text to `tarmacCard.data` as an argument of
  `callAsyncJavaScript`, the host page posts `{tarmac:"data", text}` into the
  frame, and the shim parses it, sets `window.tarmac.data` (its own object,
  so a page's own `window.tarmac` is kept) and dispatches `tarmac:data`. A
  failed read is one console line, `tarmac-data: <path>: <reason>`, not
  written twice in a row.
- **Events**. `tarmac push` gives a loaded document one value at a
  time, in order, with no file and no reload. A `doc_event` goes, on every
  built board, to the doc's card with an HTML body (a markdown card takes
  nothing). `HTMLCardSession.event` keeps the text only when the card heard
  the stamped `ready` of its current load, culled or not. Nothing is kept for
  a card that is not ready (before that `ready`, between a reload and the next
  one). The first text the session keeps since the last take asks the view
  for one flush (`flushEvents`), which the view queues on the main queue: the
  events that came in the frames queued before it go in one
  `tarmacCard.events(texts)` call (`takeEvents`), with the texts as an
  argument of `callAsyncJavaScript`. A reload empties what was not taken, and
  a flush with no host page (after the web process ended, until the new page
  asks for the document) posts nothing.
  The host page posts `{tarmac:"events", texts}` into the frame. For each
  text that is a string, the shim does `JSON.parse` and dispatches a
  `tarmac:push` on `window` with the value as `detail`. Each text has its own
  guard: a text that does not parse is one console error, `tarmac:push: not
  valid JSON`, sent through the shim's own relay, and a listener that throws
  stops none of the texts after it. `window.tarmac.data` is not touched.
- **Cull pause.** A culled card's document is sent `cull`, and the shim pauses
  its `requestAnimationFrame`, `setInterval` and `setTimeout` schedulers until
  the card is shown again.
- **Console.** Relayed output collects in a per-card buffer of the last 500
  entries (`CardConsole`), each kept to a 1000-character line that ends in
  `… (+N more)` when it was cut; the badge and the panel catch up at most every
  0.1 s. Once the buffer is non-empty the header shows a badge that toggles a
  panel over the bottom of the body, at most 40 % of it high; its text can be
  selected and copied.

### Provenance edges

One edge per card with an owner terminal card on the same board, whether
or not the card is still attached (`Provenance.edges`): a doc and its opener,
and a `tarmac term new` card and its caller (spec 2611.0016). The term card's
owner is kept for the app run only, is never persisted, and the card is made
not attached (`Provenance.startsAttached`: a terminal card never is), so an owner's drag, which carries
the attached cards it made (`Provenance.carried`), leaves it.
Each edge is a straight dashed teal segment
between the two cards' centres, drawn in a layer beneath every card
(`EdgeLayerView`), so only the gap between them shows. Edges are rebuilt from
the cards' on-screen frames on every pan, zoom and drag.

### Focus and keys

Three notions are kept apart: the **selected** card (border, wheel target, `⌘W`
target), the **prime** terminal (one per board — home for focus, cwd
inheritance and doc placement), and the view that holds **keyboard focus** (the
window's first responder).

- A press on a live terminal card — body or header — selects it, makes it prime
  and gives it the keyboard. A press on a dead terminal card selects it and
  gives it the keyboard, for its reopen offer; a dead card is never prime. A press on a doc card selects it — except on a
  link or a header control (`CardPress`); a markdown doc's web view takes the
  keyboard, so its text can be selected and copied the usual
  way. A press in an HTML card's console gives its text the keyboard for the
  same reason; the next key that is typing hands it back (rung 8). A press on
  the bare board clears the selection and leaves the keyboard
  with the board.
- Keyboard focus is put on the board's prime terminal after the active board's
  first restore, on arriving at a board, after un-borrowing an
  HTML card, and when a key is typed while a console holds the keys and no card
  is borrowed.
- `⌘T` selects the new terminal, makes it prime and gives it the keyboard, so
  the next key reaches its shell. If the card is not fully on screen, the board
  pans to it (*Pan, zoom, fly*). `tarmac term new` moves neither focus, selection
  nor the viewport (principle 2).
- Prime falls to the first live terminal in card order when the prime exits or
  dies (`TermPrime`).

**The key ladder.** One local key-down monitor sees every key before the focused
view; `KeyLadder` says which ones the app takes, in this order:

1. An IME composition in flight, or a borrowed HTML document holding the keys →
   the key passes through.
2. `⌘K` toggles the switcher; `⌘I` toggles the inbox (spec 2611.0013), from
   any focus, a terminal's included, so a program never sees `⌘I`. `⌘W`
   closes the selected card, after closing an open switcher or inbox — always
   consumed, so it never reaches Close Window.
3. While the switcher is open it owns the keyboard (`SwitcherKeys`); an
   unhandled `⌘` chord is left for the menu.
4. While the inbox is open it owns every other key (`InboxKeys`): `↑`/`↓`
   move the selection, which is an item id, so a new item never changes what
   `Return` or `⌫` acts on; `Return` jumps, `⌫` hides the row, `Tab`/`⇧Tab`
   cycle the filters, `ESC` closes; an unhandled `⌘` chord is left for the
   menu and any other key is dropped. The `Return` flight and `EscLadder`
   never see a key then. The switcher and the inbox never show together.
5. `⌘T` opens a terminal in the first free slot around the prime one (the
   same ring rule a fresh doc follows, `Placement.firstFreeSlot`), inheriting
   its current directory (`inherit_cwd_from`).
   Then plain `Return` on a terminal (spec 2611.0011): a repeat while a
   reopen offer shows is dropped (`.swallow`); else on a dead terminal with a
   reopen offer it reopens it (`.reopenDead`), unless the card ended in this
   run less than 1 s ago (`.reopenArming`, dropped). A repeat is
   decided first (`NSEvent.isARepeat`), so a held key reopens once. A resuming
   card has no rung and no latch (spec 2612.0003): its `Return` passes
   through, and the card's guard drops it.
6. Plain `Return`, when no terminal holds the keys, no text control in a
   markdown doc's raw HTML is being typed into, and a signalling card is off
   screen, remembers the viewport and flies to that card.
7. `ESC` climbs `EscLadder`; the first rung that applies consumes it: dismiss
   toasts → fly back to the remembered viewport → un-borrow → clear `fresh` on
   every doc of the board → deselect a selected doc. With none, `ESC` reaches
   the terminal.
8. While an HTML card's console holds the keys, a `⌘` chord and a shifted
   arrow, Home, End or Page key stay with its text. Any other key first returns
   the keyboard — to the borrowed card's document, else the prime terminal —
   and is then dispatched there.

Everything else goes to the first responder and then the menu. AppKit's menu,
not a character comparison, decides which chord is Quit, Copy or Paste.

### Boards and the ⌘K switcher

The app follows `BoardList`: it stores the list, follows the daemon's `active`,
and drops local state for any board no longer listed. A switch flushes the
leaving board's pending layout, takes its view out of the window, sends
`BoardSwitch`, and mounts the target when its `Restore` arrives; focus lands on
the target's prime terminal. Each visited board keeps its own live viewport and
cards across switches.

The switcher (`BoardSwitcherView`; rules in `BoardSwitcher` and `SwitcherKeys`)
lists boards in daemon order, filtered by a case-insensitive prefix as you type,
each with running / bell / report / card counts — local facts for a visited
board, `BoardMeta.running` for one never visited, which shows no card count
(the app has counted none); the report count is the inbox's unread reports,
which it knows for either (spec 2611.0013). `↑`/`↓` move, `Return` switches,
`⌘1`–`9` jump to the *visible* rows, `⌘N` sends `BoardCreate`, `⌘E` renames
(`BoardRename`), `⌘⌫` twice deletes (`BoardDelete`; never the last board), `ESC`
closes. It holds first responder while it is open, so the menu's Paste cannot
land in the terminal behind it.

### Wayfinding and overlays

Layered over the board, back to front (`OverlayStack`): offscreen hint pills
(one per signalling terminal whose centre is off screen, on the edge it
overshoots, at most 10 (see below); a pill that cannot clear a card is drawn
under the cards), the zoom
control (bottom-left: `−`, percent, `+`, fit — steps of ×1.2 about the viewport
centre; fit frames every card with a 10 % margin), the minimap (bottom-right;
cards coloured by signal, click to re-centre), the update panel (*Updates*,
below), the inbox panel, toasts (at
most three, 7 s each, stacked upward from 8 points above the minimap, so the
two never overlap — `ToastStackLayout`), and the switcher. A first-visit
restore with cold spawns shows a **`restored` toast** (`RestoreToast`, spec
2612.0003 D6): it takes no key and no
click, and its lines are below (*Restore and reconnect*). A 27-point status bar sits below
the board: `attached` or the link's reason, the update mark (a long reason gives
way to it, `StatusBarLayout`), and the card count. The window
title names the active board.

Only terminals signal, one signal each (`CardSignal.of`, spec
2611.0013), the first that holds of: an unread `blocked` report, a lit `bell`,
an unread inbox `exit` item, an unread `done` report, `live` while the PTY is
alive. A read report makes no signal. The ⏎ flight takes the highest
`(rank, z)`: blocked 4, bell 3, exit 2, done 1, live 0. A report pill quotes
the start of its text as one line of inline markdown (spec 2611.0017:
`InlineMarkdown` parses it once into `TermReport.quote`, and the 24 Unicode
scalars count the rendered text; `InlineTextLabel` draws it), an exit pill reads
`exited`; blocked and bell are amber, done `Theme.ok`, exit
`Theme.consoleError`, and the minimap uses the same colours.

At most 10 pills show (`OffscreenHintLayout.maxPills`, `select`),
chosen before they are placed: the highest rank first, then the newest
signal, then the higher `z`, then card order. The chosen pills keep card
order. A report's time is its `at_ms`, on the daemon's clock; a bell's and an
exit's time are on the app's clock. Times are compared only within one rank,
so the two clocks never meet. Live has no time, so `z` alone decides. The ⏎
flight still takes the highest `(rank, z)` of every hint, so it can go to a
card with no pill, and within one rank it can pick an older, higher-`z` card
than the pills show. No pill counts the rest: the inbox lists every signal.

A pill keeps clear of the visible cards and of the corner chrome drawn over
it — the zoom control, the minimap, an open update panel and the shown toasts
(`OverlayStack.pillChrome`; `OffscreenHintLayout.stackPills`): it
moves along its edge to the nearest free gap; in the first placing, a bottom
pill tries the nearest one on its left first. An edge that still leaves a pill
under the chrome is placed again from its far end, stacking toward its start,
each pill starting where the first placing put it and moving to the nearest
free gap on either side (so a bottom pill may move right). Each edge is
placed that way twice: once with the last free gap of the band cut one pill
length short, and once with it running to the band's end. The full last gap holds a pill the short one cannot, but it can also let
an early pill take it and push its siblings off the view. Of the up to four
placings (forward and backward, short and full, in that order), a later one
replaces the best so far only when it leaves fewer pills covered, by the
chrome or by a card, pushes no more past the view's margins and leaves no
more fully off the view; a tie keeps the earlier one. A pill that finds no
free gap is left where it wanted to be; if that is on a card, it is drawn under
the cards: cards win. A pill left under the chrome but clear of every
card is drawn over the cards and under the chrome.

A click on a pill (a `PressControl`, pointing-hand cursor) jumps to its card as
`Return` on an inbox row does, with no board switch: it closes an open inbox,
flies, and primes a live card or selects a dead one (`InboxJump.land`). Either
card takes the keyboard: a dead one, as a press on it does, for its reopen offer.

**The inbox** (spec 2611.0013, `InboxPanelView`; rules in `Inbox`,
`InboxCopy`, `InboxKeys`, `InboxJump`, `InboxPanelLayout`, `InboxPreviewSplit`). A store of report
items (from `TermReport`, of every board, built or not), and bell and exit
items (the app's own, from `Bell` and `Exit`, fed before any card check), one
of each per terminal, newest first, at most 200. `⌘I` or the title-bar button
(`InboxTitlebarButton`, a trailing `NSTitlebarAccessoryViewController`,
`inbox · N`, in the system's colours) opens a transient panel flush right,
`min(360, width / 3)` wide and the board area's height, at z 60. It is never
docked: the board keeps its frame, nothing pans, and the off-screen test, the
pills, the minimap and the toasts keep to the area it leaves uncovered. Each
row reads its kind tag (the `ChipView` form), `report · during <proc>`, `bell`
or the exit toast's words, its age, the quote (one line of inline markdown, cut
to the row's width by `InlineText.prefix(fitting:measure:)`), and `<board> › <terminal> ·
<cwd>`, and no tool tip. A click on a row selects it and shows it in the
**preview pane** at the panel's foot (spec 2611.0018, `InboxPreviewView`):
the kind tag, title, age and a `go ↵` button, then the whole text as blocks
(`MarkdownBlocks.parse`: paragraphs, headings, lists, code blocks, drawn by
`MarkdownTextView`, a TextKit 1 text view that draws the code boxes itself;
a code span's box has the row's look, `CodeSpanBox`)
between corner quote marks, scrolling inside the pane, then the place; a bell
or exit says `no text`. A drag bar (`InboxSplitGrip`) between the list and the
pane resizes it within `InboxPreviewSplit`'s bounds, a double-click resets it,
and after a press on it ↑↓ resize (`InboxKeys.State.focus`; the panel keeps
first responder). The height the user set is `inbox_preview_height` in
`app-prefs.json`. A selected row is `bg3` with a `focus-border` outline, a
hovered one the quieter `Palette.rowHover` (both overlays: `OverlayRowView`).
`Return`, a double-click on the selected row or a `go ↵` jumps: on another board, one switch, landed in
`finishArrive`; then a live card becomes prime and takes the keys, a dead one
is selected and takes the keys for its reopen offer, and one that went removes
its row; an exit of a board not built yet lands on the shell that `succeeds`
it, recorded when the board is first built. A jump reads nothing: typed input marks a report read, and a press, a
key or a jump marks a bell or exit item read (`clearBell`, the one "the user
touched it" entry). `⌫` and `clear all read` hide rows in the panel only,
until a newer event; the chip, the bell dot and the report pill stay. A card
the user closes takes its rows with it, and the store remembers the terminal
(`Inbox.removeTerm`): the daemon's `exit` for a `⌘W`'s SIGHUP comes after the
card is gone and makes no row. The store's operations say whether they changed
it, so the pills, the button and an open panel redraw only then, and only the
boards that hold the terminal; a card's exit pill reads the store
(`BoardView.exitUnread`). A board switch, a press outside the panel, `ESC` and
`⌘I` close it; it holds first responder while it is up (`KeyHoldingView`).

### Quitting and closing

**The ⌘Q guard** (`QuitGuard`, wired by `QuitGuardController`). The Quit menu
item's target is the guard, so only the Quit *shortcut* is held: a mouse click
on Quit, Dock ▸ Quit and logout terminate at once. A keyboard `⌘Q` shows a
centred "Hold ⌘Q to Quit" notice. Holding the key 500 ms, or pressing it
again within 1 s, commits the quit: the window hides at once and the app exits
when the key is released. Release is detected by polling the triggering key's
state every 50 ms, since its keyUp never arrives while `⌘` is held. The app
menu carries *Warn Before Quitting (⌘Q)*, on by default and saved in
`app-prefs.json` in the config directory (`AppPrefs`, below); a file that
cannot be read means the guard is on.

**The red button hides the window** (`WindowCloseHider`): terminals keep
running, and the window returns on the next activation or Dock click, once per
close. `⌘Q` stays guarded while it is hidden.

Quitting sends nothing but the flushed layout. The daemon and its terminals
outlive the app.

### Updates

Spec 2612.0006. `UpdateController` owns Sparkle's `SPUUpdater`, `UpdateDriver` is
its `SPUUserDriver`, and `UpdateNotice` in `TarmacKit` is the state: it takes
events and gives the mark and the panel, and knows nothing of Sparkle.

- **Who updates.** `UpdaterGate`: only a release build with none of
  `TARMAC_SOCKET`, `TARMAC_STATE`, `TARMAC_CONFIG_DIR`, `TARMAC_DEV_SOCKET` and
  `TARMAC_DAEMON` set. The app that an update relaunches does not inherit them, so
  a pinned one would come back on the installed app's daemon. Without an updater
  *Check for Updates…* and the switch in Settings are disabled, and Sparkle's
  settings are not read, because they would be the installed app's.
- **The daily check only sets the mark**, `↑ 0.30.0 available` in the status bar.
  Its find is answered with *dismiss* at once: an offer that waits keeps Sparkle's
  session open, and then no later daily check runs. A click on the mark, and *Check
  for Updates…*, start a new check, so the panel offers what is newest then.
- **A request waits for Sparkle.** Sparkle ignores a check while it has a session
  open, and it opens one for its own searches too. The panel shows *Checking for
  updates* at once, and the check starts when `sessionInProgress` turns false.
- **Update is the only consent.** Nothing is downloaded before it, and the panel
  says how many terminals restart, on all boards. After it Tarmac installs and
  restarts with no second question; Cancel is there until unpacking starts. The
  panel's buttons take no press for half a second after they changed (`PressGate`),
  because Update comes up where Cancel was. An
  update restarts the daemon, whose version is always the app's.
- **The panel takes no key.** Neither it nor the mark takes first responder.
- **Failures** are worded by the phase and by whether a signature failed; the codes
  go to the system's log (`/usr/bin/log show --predicate 'category == "update"'`). A
  refused administrator password closes the panel.
- **The daily check's switch** is Sparkle's own setting, in the app's user defaults,
  not in `app-prefs.json`.
- **In a debug build** `TARMAC_DEV_UPDATE=<state>` shows one state
  (`UpdateNotice.dev`), since such a build has no updater.

### The command line tool

Spec 2612.0007. *Install Command Line Tool…* links `/usr/local/bin/tarmac` to the
CLI in the running bundle, for shells outside Tarmac; its own terminals find the CLI
without it. `CommandLineTool` in `TarmacKit` decides, `CommandLineToolController`
runs it.

- **Only an app in `/Applications` or `~/Applications` makes the link.** That is
  checked before the disk, so a dev build and an app in Downloads are told to move and
  never ask for a password.
- **It replaces only a link into a `Tarmac.app`.** Any other `tarmac` stays, and the
  message names it.
- **One shell text** makes the link, first as the user. Code 77 says that the folder
  needs an administrator, and only then the same text runs again as `root`, from a
  second process of the app (`askArgument`, read in `main.swift` before anything else).
  In the app itself `NSAppleScript` would hold the main thread, and with it every
  terminal, while the password window is open; from `osascript` the window would not
  say *Tarmac*. The second process takes no path: it links the CLI of its own
  bundle, after the same check of the place. It ends with the app (EOF on its stdin),
  because macOS would take it for the running Tarmac and start no other.
- **The result is read from the disk**, not from the exit code. A refused password
  shows nothing.
- **The messages lie over the update's panel** (`SharedPanel`). OK takes the message
  away and does not reach the update; *Check for Updates…* takes it away too.

### Settings

**Fonts and the Settings window** (`FontSettings`, `SettingsWindowController`).
*Settings…* (`⌘,`) in the app menu opens one window. A sidebar lists its
panes (`SettingsPane`): *Fonts*, *Theme*, *Documents* and *Updates*. The window opens on *Fonts* the
first time in a session and later on the pane it last showed. The *Fonts*
pane has a row for each `FontRole`:

| Role | What it sets | With nothing chosen |
| --- | --- | --- |
| `terminal` | terminal cards | the system's monospaced font |
| `interface` | card headers, status bar, switcher, zoom control, toasts, hints, the HTML card console; the chrome and code of doc cards; `--tarmac-mono-font` of HTML cards | the system's monospaced font |
| `document` | the prose of markdown doc cards; `--tarmac-prose-font` and, with the Document size, `--tarmac-prose-size` of HTML cards | the system UI font |

Each row lists the Mac's font families, *System Default* first; Terminal and
Interface list only fixed-pitch ones (`FontMenu`). Each row also has a size,
a number field with a stepper, in half steps: 8 to 32 for Terminal (16 with
nothing chosen), 8 to 16 for Interface (10.5) and 10 to 24 for Document (14).
The chrome keeps its design sizes (8 to 13 pt) in code; `Theme.mono` scales
each by the Interface size over its standard (`Theme.chrome`), so at
10.5 nothing changes. Fixed bar heights (a card header's 30, the status bar's
27) do not scale, which is why the top is 16. A size and a family are independent: a change of one
keeps the other. A typed number goes to the nearest size the role has, and
text that is no number puts the field back (`FontSizeRule`). A choice is
saved in `app-prefs.json`, whose keys are `warn_before_quit`, a family name
in `terminal_font`, `interface_font` and `document_font`, a number in
`terminal_font_size`, `interface_font_size` and `document_font_size`, and `theme`, `theme_light` and
`theme_dark` (below), `inbox_preview_height` (the inbox, above), and
`doc_sidebar_side`, written only as `"right"` (the *Documents* pane, below); a size
the role does not have reads as nothing chosen. `AppPrefsStore` is the
one owner of the file and saves all of it each time, so no preference drops
another's key. A saved family the Mac does not have, or one a fixed-pitch role
cannot take, is not used: the role falls back to its default and the file is
left as it is (`FontRole.familyInEffect`). The families and the sizes in
effect sit in `Theme.fontFamilies` and `Theme.fontSizes`, which every view
reads. A change is broadcast down the view tree of the window and of every
board that is not mounted (`FontFollowing`): terminals rebuild their
renderer, chrome takes `Theme.mono` again, and doc cards are handed their
chrome and prose families and their prose size (`FontCSS`) as script
arguments. An HTML card is given the same three values as CSS custom
properties (`--tarmac-mono-font`, `--tarmac-prose-font`,
`--tarmac-prose-size`; `CardFontVariables`): the scheme handler fills them
into the shim for each request, and a `fonts` message carries a change, which
the card's session sends only when the values differ, so a Terminal size step
sends an HTML card nothing. The whole font list is read only when the window
opens; launch asks the Mac for the saved families alone.

**Theme** (`ThemeSettings`, `ThemeCatalog`, `Palette`). The *Theme* pane has
three groups. *Appearance* has three tiles in the order of `ThemeChoice`:
*Auto*, *Light* and *Dark*. Under it is a list of all the themes and, beside
it, a showcase of the theme that is selected in the list (`ThemeList`,
`ThemePicture`). Under that is one line about the user's theme files. A row of the list has a swatch, the theme's title and a mark
*Light* or *Dark*, or both, when the theme is the one chosen for that
appearance. A selected row changes the showcase and nothing else. The
showcase has the theme's title, the words "light theme" or "dark theme" (and
then ", from a file" for a theme of the user), a picture of a board drawn from
the theme's palette, two boxes and a note about contrast, which has the room
of two lines. The boxes, *Apply to Light* and *Apply to Dark*, choose the
shown theme for an appearance; a cleared box gives the appearance its
standard theme back. Any theme can be chosen for either appearance, and one
theme for both. The state of a box, the theme it gives, the marks of a row
and the words are the pure rules of `ThemeBrowser`. The theme that is shown
is the pane's own state: it is not saved, and it is the theme in effect each
time the window opens.

*Light* is the theme chosen for the light appearance and *Dark* the one
chosen for the dark appearance; *Auto* is the one of the two that fits the
macOS appearance, and changes when macOS does (`ThemeLibrary.inEffect`). The
*Light* and *Dark* tiles draw the theme chosen for them. The appearance is
the key `theme` of `app-prefs.json`: `"auto"`, `"light"` or `"dark"`. No key,
and any other value, is `dark`, and `dark` is not written. The theme of each
appearance is the key `theme_light` or `theme_dark`: the id of a theme. No
key is the standard theme of that appearance, Breeze Light or Breeze Dark,
and a standard theme is not written under its own key. An id that no theme
has also gives the standard theme, and it stays in the file: an id is
resolved when it is used (`ThemeLibrary.entry`), so a theme whose file is
away for a time keeps its key.

The built-in themes are the entries of `ThemeCatalog`, in `TarmacKit`, in the
order of the list: Breeze, Catppuccin (Latte, Mocha), GitHub and Solarized, a
light and a dark one of each. An entry is an id, a title and a `Palette`. Every
colour of a theme is in that one value: the chrome tokens, the four repo
colours and the terminal's colours. A theme is light or dark by what its
terminal reports to a program (`Palette.variant`, the rule of
`TerminalTheme.isDark`). That variant says what a theme is, not where it can
be chosen. The terminal colours of a theme that is not Breeze are the
upstream values, with no change for contrast; its chrome tokens are Tarmac's
choice. `PaletteCheck.findings` is the detector that lists the pairs
of a palette with less contrast than their floor. The tests hold every built-in theme
to no finding in its chrome, and the showcase's contrast note
(`ThemeBrowser.contrastNote`) gives the number of terminal colours of the
shown theme that have a finding, and then the number of chrome colours when
there is one. Its tooltip names each finding (`ThemeBrowser.contrastDetail`).
The note warns and blocks nothing.

**A theme from a file** (`ThemeFile`, `ThemeLibrary`, `ThemeFolder`). Tarmac
ships no theme file. It reads the files the user put in `themes/` of its
config directory, and each file that can be read is one more theme, in the
list after the built-in ones, by title. The config directory is
`TARMAC_CONFIG_DIR`, or else `$XDG_CONFIG_HOME/tarmac` when that variable is
an absolute path, or else `~/.config/tarmac`; a debug build adds `/dev` to
the last two, and never to `TARMAC_CONFIG_DIR` (`ChannelPaths.configDir`).
`make run` pins it to `<worktree>/.dev/config`.
Only the app uses it.

`app-prefs.json` is there too. At launch, when the config directory has no
`app-prefs.json` and one sits beside the socket, it is copied
(`AppPrefs.migrate`); the config file wins when both exist, and the old file
is never written again.

One launch keeps the file beside the socket: one that pins `TARMAC_SOCKET`
and not `TARMAC_CONFIG_DIR` (`ChannelPaths.prefsDir`). It is taken as a
scratch launch. Its config directory is the installed app's, or the one that
all debug builds share, and it must not write its preferences there; it
reads the theme files of that directory, as before. A pin can be inherited:
a terminal of an app that was started with these variables, as a `make run`
app is, carries them. So a scratch launch from such a terminal that does not
set `TARMAC_CONFIG_DIR` itself uses that app's file: the launch recipes set
all three.

A theme file is a Ghostty theme file. The keys that are read:

| Key | Gives |
| --- | --- |
| `background`, `foreground` | The terminal's two colours. A file must have both |
| `cursor-color` | The cursor; not set, it is the foreground |
| `palette = N=colour` | ANSI colour `N`, 0 to 15; an entry for 16 to 255 is read and not used |
| `tarmac-bg0`, `tarmac-bg1`, `tarmac-bg2`, `tarmac-bg3`, `tarmac-line`, `tarmac-line-soft`, `tarmac-lift-border`, `tarmac-prime-header-bg`, `tarmac-text`, `tarmac-muted`, `tarmac-faint`, `tarmac-prose`, `tarmac-agent`, `tarmac-amber`, `tarmac-ok`, `tarmac-console-error` | That chrome token |
| `tarmac-repo = N=colour` | Repo colour `N`, 0 to 3 |

A colour is `#rrggbb`, `rrggbb`, `#rgb` or `rgb`. Every other key is ignored,
the file's selection colours among them: the selection is the theme's `agent`
at 0.3, as in a built-in theme. The lines are read as Ghostty 1.3.1 reads
them (`ThemeFile.parse`). A used key with a value that is not read refuses
the whole file, and so does a file with no `background` or no `foreground`, a
file of more than 64 KiB and one that is not UTF-8 text. A file whose name
starts with `.` or ends with `~` is not read at all, and neither is a
subfolder.

A colour that the file does not give is derived (`ThemeFile.palette(from:)`):
a missing ANSI colour is Breeze's, each fill and line is a fixed mix of the
terminal background and foreground, and each text and mark that has a floor
in `PaletteCheck` (`text`, `muted`, the four marks, and the repo colours with
the marks' floor) starts from the foreground or from an ANSI colour and is
moved towards white (a dark theme) or black (a light one) until it has that
floor on the three fills. A colour the file gave is never changed. The detector warns about a
theme and never refuses one. The scroll thumb and the terminal colours 16 to
255 do not come from a file.

The id of a file theme is `file:` and then the file's name, and its title is
the name, so a file with the title of a built-in theme is a second row with
an id of its own. `ThemeSettings` reads the folder before the first view is
made, and again at each change in it (`ThemeFolderWatch`, an `FSEventStream`
on the folder's path): a file that is added shows in the list, a file that is
changed draws every view again when its palette differs, and a file that is
removed or refused gives its appearance the standard theme while
`app-prefs.json` keeps the id. Nothing is saved when the folder changes. A
line under the list says how many themes came from files and how many files
were not read, with the reason for each in its tooltip, and *Open Themes
Folder* makes the folder and shows it in the Finder: the launch makes none.

Each colour token of `Theme` reads the palette in effect. `ThemeSettings`
resolves the entry in effect and sets `NSApp.appearance` from that entry's
variant, under *Auto* too. So the Settings window, a menu opened in a window
and what a page sees as `prefers-color-scheme` follow the theme in effect:
with a dark theme chosen for the light appearance, the choice *Light* gives a
dark app. No window sets an appearance of its own. With an appearance set on
the app, the app no longer reports the Mac's, so the Mac's appearance is read
from the global preference `AppleInterfaceStyle`
(`ThemeChoice.systemIsDark`), and `ThemeSettings` observes that key of
`UserDefaults.standard`. When the entry changed, `ThemeSettings` tells the
views by the same walk a font change uses (`ThemeFollowing`): the window's
view tree, then every board that is not mounted. Each view takes its colours again, with
the colours of the state it is in. A theme chosen for the appearance that is
not in effect is saved and changes its tile and its mark, and no view.

- A terminal card sets `TerminalView.theme`. The text on screen is drawn in
  the new palette with nothing fed, the grid does not change, and a program
  is answered from the new theme: `OSC 10`, `OSC 11` and `OSC 4` queries by
  libghostty-vt, and `CSI ? 996 n` as light or dark. A program that set mode
  2031 is sent one report when dark and light change. A colour a program set
  itself stays until the program resets it, and indices 16 to 255 are the
  same in every theme.
- A doc card's page is loaded with the theme's CSS declarations in place
  (`ThemeCSS.page` fills a marker in `DocTemplate.html`), and a change hands
  a loaded page the new declarations as script arguments, with no reload,
  when the palette is not the one the page has (`PageTheme`).
  The page also states its `color-scheme`.
- An HTML card's native chrome follows the theme. Its document follows it
  too, unless the author states a colour scheme (see the shim, above): the
  app sends the document nothing.

The shadows, the board switcher's veil, the scroll thumb and the quit notice
are the same in every theme.

**Documents** (`DocumentSettings`, `DocumentsPane`, spec 2611.0025). The
*Documents* pane has the group *Markdown cards* with one row, *Sidebar side*:
two picture tiles, *Left* (the standard) and *Right*, drawn in the theme in
effect, and the help text "The sidebar holds the front matter and the
outline." A choice is saved as `doc_sidebar_side` and resolved into
`Theme.docSidebarSide`; `DocWebView` reads it each time it builds its
sidebar state, and `DocSidebarSideFollowing` tells every markdown card at
once, on every board, mounted or not. A change moves the sidebar and nothing
else: each card keeps its width and its open state, and the text keeps its
width, so no line re-wraps. On the Right the page mirrors the sidebar's
places (`data-sidebar-side`), the docked close mark shows `⇥`, and the
strip's icons and the panel's content keep `thumbReach` (12 world px) clear
of the card's scroll thumb, which stays at the body's right edge over the
sidebar. A narrow card's overlay ends 1 px clear of the thumb on either side
(`DocSidebar.thumbClear`, 15 from the card's edge).

### Layout persistence

Any change to a board — a card's frame or stacking, the card set, the viewport —
schedules a `Layout` snapshot for *that* board on a 200 ms trailing debounce,
one timer per board (`PendingPersists`), so a background board's change is
neither lost nor delayed. Pending snapshots are flushed on a board switch, when
the app resigns active, and at quit. A board is never persisted before its first
restore, and a board that the daemon's `BoardList` no longer has owes none
(`PendingPersists.keep`): the daemon ignores a `Layout` for a board it does not
have. The snapshot
(`LayoutTiles`) carries `dock` (doc paths in open order),
live terminal tiles with `x, y, w, h, z, term_id` (dead cards are left out), doc
tiles with `loose` = not attached and the markdown card's sidebar choice
(`sidebar_w`, `sidebar_open`, each only when set), the live viewport, and `board_id`. A
`Layout` replaces the board's tiles only: the daemon's `term_records` stay.

### Restore and reconnect

The daemon sends `Restore` for its active board on connect, and after every
`BoardSwitch`, `BoardCreate` and successful `BoardDelete`.

- **First visit** (`BoardRestore`). A terminal tile whose `term_id` is in
  `live_terms` is re-bound to that PTY; any other gets a freshly minted id and a
  cold spawn at the same frame and `z` — a persisted id is never reused for a
  new shell. A cold spawn of a persisted tile starts in that terminal's
  `last_cwd` from `restore.term_records` and names the persisted id in
  `spawn_term.succeeds`, so the daemon moves the record to the new id; a
  folder that is gone gives `$HOME`. A board always ends up with at least one terminal. Doc tiles are
  joined with `restore.docs`; a doc follows its recorded owner to whatever that
  terminal was restored as, and an owner that was not restored leaves it
  ownerless. The newly minted ids are persisted by that restore,
  through the usual debounce.
- **Later restores** — a switch back, or a reconnect (`ReconnectRestore`).
  Terminals still in `live_terms` stay as they are; the rest become dead cards;
  nothing is respawned by the reconcile itself. An empty `live_terms` for a
  board that had a live terminal, while no board of the latest `board_list`
  has a `running` count above 0 (spec 2612.0003 D14; the daemon sends that
  list just before the restore), is a daemon restart: one toast (`daemon
  restarted — terminals lost` / `terminals reopen as each board is shown`),
  and every other visited board's live terminals are marked dead too. Each
  card the restart took is marked *lost to restart*
  (`TerminalSession.lostToRestart`, `ReconnectRestore.Outcome.restartLost`,
  D7); a terminal missing from a non-empty `live_terms` is not, and keeps the
  manual strip. A restart-lost card stays in the saved layout under its id
  (`LayoutTiles`, D13), so a quit before its board is shown does not lose it:
  the next launch cold-spawns it with `succeeds` and resumes it.
- **Auto-reopen** (spec 2612.0003 D5, D8–D10). The active board's restore —
  at the reconnect for the shown board, at the first switch for any other —
  reopens in place every dead restart-lost card that is not in its
  `live_terms` (`ReconnectRestore.toReopen`): the dead card goes, its record
  is dropped, and a successor with a new id takes its frame, spawned with
  `succeeds` and no `cwd` (the daemon starts it in the dead id's record's
  folder, or where it starts any spawn), and resumes the record's command
  (`ReconnectRestore.reopen`). A stale restore of a board that is not active
  reopens nothing. Then `ReconnectRestore.afterReopen`: a reopened selected
  card hands the selection and the prime to its successor; else the selection
  stays and the first successor is prime. On a reconnect in place the new
  prime takes the keyboard only if it was on a reopened terminal or on the
  board; on a switch `finishArrive` decides it. The viewport does not move. A
  card that died of its own exit is never reopened by itself.
- **The records.** The app keeps each restore's `term_records` for its board,
  on the first visit and on every later restore (spec 2611.0011, D11). After a
  later restore each dead card of that board gets the reopen offer its record
  allows. A press on the offer, or Return, replaces the card in place with a
  cold spawn in the record's folder that succeeds the dead id and resumes the dead
  id's recorded command, if any (none for a card that ended in this run). A
  card that dies of its own exit gets an offer at once
  (`DeadCardOffer.make(record:endedHere:lastCwd:home:)`), and each later
  restore gives it again. Its strip shows the folder the app last saw, but
  the reopen sends no `cwd`: the daemon uses the folder of the record it
  succeeds, which is never older. It never offers a command: the daemon
  dropped it at the end. Return reopens it only 1 s after the exit
  (`DeadCardOffer.returnArmDelay`; before that `KeyLadder` swallows it), so a
  stray Return keeps the failure on screen; a press on the strip works at
  once. A first-visit restore shows the `restored` toast
  ([*Wayfinding and overlays*](#wayfinding-and-overlays)) when its plan has
  a line: `N terminals back in their folders` (N counts the cold spawns
  that asked for a folder) and `M agent sessions resuming` (M counts the
  cold spawns with an accepted resume command), singular for 1, no glyph, in
  `RestoreToast`. Each restore's `term_records` carries the
  records of live terminals too: it is the baseline of the `resume` chip, which
  `term_resume` pushes keep current. A line whose count
  is 0 is left out, and with no line there is no toast. A cold spawn comes
  from any tile whose terminal is not live: most often after a daemon
  restart, but also when a tile's shell exited while the app was closed. The
  `RestartNotice` toast still shows its own line beside it.
- **Spawn gating.** Nothing is spawned for a board before its restore on the
  current connection: that restore lists the live terminals, and a shell
  spawned just ahead of it would be taken for lost.
- **Version-mismatch restart.** The first-visit restore after one toasts
  `tarmacd restarted: <from> → <to>` when a persisted terminal id came back not
  live (`RestartNotice`).

### The QA driver (`tarmac dev`)

Debug builds bind a second socket (`DevSocket`: `TARMAC_DEV_SOCKET`, else
`tarmac-dev.sock` in the channel dir) and serve one request per connection,
strictly one at a time (`DevRelay`), so each reply describes the state its own
verb produced. A live sibling's socket is never stolen: the app logs and runs
without a driver.

`DevRouting` decides what each verb acts on and every refusal;
`app/Sources/TarmacApp/Dev/DevVerbs.swift` carries the route out and reads back
what it observed. Where a verb can inject real input it does — `NSEvent`s
through the application's event path (the key monitor, the hit test,
first-responder handling) — so a scenario exercises the paths a user does. The
rest go around that path, and a reply's `delivery` key says which way a pointer
press went: `window` (the event path); `target` — a press whose target the hit
test cannot reach, off the window or under another view, is handed to the
target view after the app's own press handling; or `handling` — the app's press
handling alone, with no click, where a click is unsafe: a markdown card and an
already-borrowed HTML card (a click would land in the user's document; `focus`
then moves the keys itself, to the board or to the document), a culled terminal
(selected, but the keys stay where they were) and a terminal with a link under
every point tried. Borrowing an HTML card is a real double-click on its shield.
Two inputs go to the terminal view directly: `type`'s printables through
`insertText`, and `key`'s `contextmenu` through the view's own menu request. `zoom`
goes through the board's own viewport commit, and `pan` through the board's own
pan (`BoardView.pan(by:)`, where a wheel pan ends); `pan` answers the viewport it
settled at as `zoom`, `cx` and `cy`, the snapshot's names. A reply also says whether the app
had to be activated to take the input (`activated`). If `accept` fails the
driver closes the socket and removes its file, so callers fail at once. `press`
posts a native `⌘` chord to the application's event queue, with a debug-only
"held" override for the ⌘Q guard's release poll; it also posts a closed list
of plain keys the inbox takes (`enter`, `up`, `down`, `escape`, `tab`,
`shift+tab`, `backspace`), so the key ladder sees them (spec 2611.0013).

`board <id>` and `board --new` send the board switcher's own `board_switch` and
`board_create` (`client.boardSwitch` / `boardCreate`), then wait until the app's
active board has changed and its `switching` flag has dropped (`DevBoardWait`,
bounded by `BOARD_WAIT_MS`), and answer `{"board_id": ...}`. An id the app has not
heard of in a `board_list` is `no_such_board` and nothing is sent.

`click <card> <control>` (spec 2611.0015, narrowed by 2612.0003) presses and
releases a control: a terminal card's header `resume_chip`, the one control
there is. The app owns the names (`DevClick`), so the CLI checks only the
arity and sends any first argument as a card id (`restore_card` included).
`DevRouting` refuses in a fixed order: a click with no card, or a name not in
the set, is `bad_request`; then `no_such_card`, then `unsupported_card_kind`
for a doc, then `no_such_control` with the names `present`, then
`card_hidden` for a culled card. The click goes through the window where a
point reaches the control, else to the control after the app's press
handling; never `handling`. The control acts on a release inside it with no
tracking loop, so both deliveries fire it. The reply
is `{card, control, focused_card, active_element, activated, delivery}`.

`snapshot` reports the active board (`DevSnapshot`): the viewport, each card's
world `board_rect` and measured `screen_rect`, `content_origin` — where those
window-content coordinates start on the display — each card's `scroll`
(`{offset, visible, total, shown, thumb}`, or `null` before its content has
reported; `thumb` is the scroll thumb's rect beside `screen_rect`, or `null`
when none is laid out), each doc card's `culled` and `loads` (the number of
its current load: the document's for an HTML card, the page's for a markdown
card), the selected card, keyboard
focus (`active_element`: the card the keys reach; while the switcher or the
inbox holds them, `card` is null and `overlay` and
`returns_to` name the overlay and the card it gives them back to),
per-terminal `cols`/`rows`/`proc`/`selection`/`scrollback_tail`/`cursor_row` (the
cursor's row from the top of the scrollback) (and,
only while its guard holds, `resuming: true`, only when the card offers one,
`reopen: true`, `resume_chip: <cmd>` while its header chip shows, and
`secret_mark: <text>` while it waits for a password manager),
`toasts`: the titles on
screen, oldest first, the
quit guard's state, `fonts`: for each font role the family saved in
`app-prefs.json` and what the role resolved to (a PostScript `face`, or the
`css` value for doc prose), and for `terminal` and `document` the `size` in
effect; `inbox`: `{open, badge, filter, selected, items}`, each item's `kind`,
`term`, `board`, `read` and `title`; `hints`: each placed pill's `card`,
`signal` and `edge`; and `theme`: the `choice`, the variant `in_effect` and the `name` (the id) of the theme in effect, the `folder` the theme files are read from, the ids of the themes that are `available`, each file that was `refused` with its reason, and the detector's `findings` for the theme in effect. `--until` re-evaluates an expression every 50 ms, and keeps polling while a
board switch has no board on screen; only a plain snapshot, or the deadline,
answers `app_not_ready` then
(`DevUntil`). The scenario suites are `scripts/qa/smoke.mjs` (`make qa`) and
`scripts/qa/quit.mjs` (`make qa-quit`), and `scripts/qa/resume.mjs`
(`make qa-resume`), which kills the dev daemon by the pid that holds its socket.

---

## 5 · Key data flows

**`tarmac open` → a card.** Agent runs `tarmac open plan.md` inside a tarmac pty
→ CLI makes the path absolute + reads `TARMAC_TERM_ID` + sends `Open` → daemon resolves the
caller's board, counts the doc toward its parent dir's watch, upserts the doc, derives repo
metadata, pushes `DocOpened` → app lands a `fresh` card in the first free slot
around the caller terminal — right of it first, then clockwise (below, left,
above, then the corners), ring by ring outward — with a provenance edge → agent edits the file →
daemon `FileEvent` → the card re-renders and its header shows `✎ Ns`.

**App disconnect → reconnect.** Daemon stays up; ptys keep running and filling
scrollback. The app toasts, the status bar prints the reason, and the client
ramps its reconnect; the cards are left as they are. On reconnect the daemon
sends `BoardList` + the active board's `Restore` (stamped with `live_terms`) +
a `FileEvent` for each of its docs that changed with no app connected + each
live term's scrollback as `Output` frames. The app leaves each surviving
card in place, arms its scrollback gate again so the ring replaces — rather than
repeats — the history it shows, marks any terminal the daemon no longer lists
dead, and the status bar reads `attached` again. A doc card is read again for
its `FileEvent`.

**Board switch (`⌘K` → Enter).** App flushes the leaving board's layout, takes
its view out of the window and sends `BoardSwitch` → daemon sets active and
replies `BoardList` + that board's `Restore` + a `FileEvent` for each of its
docs that changed while it was in the background (+ scrollback for its live
terms, the first time on a connection) → app mounts the target board, builds it
on a first visit, reads the changed docs again, and re-binds the chrome to its
viewport.

---

## 6 · What survives what

| Event | Terminals | Layout / docs / viewport |
| --- | --- | --- |
| **App reconnect** (daemon stays up) | **Survive** — the cards stay bound to their ptys; history is replaced from the scrollback ring. A terminal's report and its read flag survive: the chips go at the disconnect and come back with the restore | Untouched — the app's own state stands; only terminals are reconciled |
| **App relaunch** (daemon stays up) | **Survive** — re-bound on the first restore, history from the scrollback ring; reports and their read flags come back, every board's at the connect. The inbox's bell and exit items and its dismissals are lost | Restored from daemon memory |
| **Daemon restart** | Lost — live shells, and their reports, died with the daemon. A running app marks their cards dead and toasts, and reopens each in place, with its recorded command, when its board is shown (spec 2612.0003); a freshly launched app cold-spawns new shells at the persisted frames, in their last folder. A resume command survives only when its agent was still running when the daemon went down; the cold-spawned card then runs it by itself at its shell's first output | Restored exactly from `state.json` |
| **Red button / hide** | **Survive** — the app keeps running with its window hidden, and comes back on the next activation or Dock click | Untouched |
| **Version-mismatch restart** (an update) | Cold-spawned on the new daemon, in their last folder (same as above). The app toasts the version change (`tarmacd restarted: <from> → <to>`) when a first-visit board has lost terminals; otherwise the existing reconnect toast is what the user sees | Restored from `state.json` via `Msg::Restore` on reconnect |

---

## 7 · Milestones & status

Milestone plans: [`archive/`](archive/).

### After the milestones (issue-tracked, on `main`)

The two largest changes post-M3 are **not** numbered milestones: the UI was
rebuilt twice. First from Swift/AppKit + SwiftTerm onto Tauri 2 + React +
xterm.js (#27, 2026-06-29); then from Tauri onto the native Swift/AppKit app of
[§4](#4--the-app-tarmacapp)
([`designs/2610.0001_native_swift_ui.md`](designs/2610.0001_native_swift_ui.md),
2026-10).

### Not built

**Editable docs (v4c)** remains the largest proposed-but-unstarted piece —
captured in [`proposed/v4c-editable-docs.md`](proposed/v4c-editable-docs.md),
still needing a design round and the write-honesty model. It is a proposal, not
scheduled work. Other unbuilt work is tracked as GitHub issues.

### Deferred by decision

Settled: do not propose these again or file them as missing.

- **Real tmux / bare-terminal attach** (`tmux -CC`, `tarmac attach <strip>`,
  detached `$ tarmac attach` empty state) — M3 decision 1 ("no tmux"); daemon-native
  sessions only. Reconsidered only in isolation if real bare-attach is ever wanted.
  (Code: zero `tmux` references.)
- **Auto board-naming** (born `board-N`, auto-rename to the cwd repo) — M3 decision
  3; manual naming (⌘E) ships first. Unresolved cross-repo collision questions.
- **Daemon-restart PTY re-parenting** (true restart survival) — M3 decision 2;
  cold layout-only restore ships, reconnect-survival covers the common case.
- **The full libghostty surface** (GhosttyKit: Ghostty's Metal renderer and its
  input handling) — terminal cards take libghostty-vt for emulation only and
  draw with CoreText, because the board has to scale, clip and composite a
  terminal card like any other view and decide key routing itself
  ([`designs/2610.0001_native_swift_ui.md`](designs/2610.0001_native_swift_ui.md)).
- **Localised UI copy** (2026-11-14) — every string on screen (chips, tooltips,
  panels, toasts, pills) is English. Localisation will be a
  separate plan. Until then, do not ship UI copy in another language, even
  when the discussion is in that language (the `coding-style` skill §2).
- **Network hardening of HTML cards** (2026-11-11) — WebRTC, preconnect, DNS
  and similar exits that a CSP does not govern stay open. A fix was merged and
  reverted before any release (#307, #310): a browser has the same exits, and
  Tarmac does not carry code and upkeep for a wall that a browser does not have. An HTML card is not a network boundary
  (*HTML cards*). If a new feature makes this exposure
  worse (a card that reads more files), say so once and let the owner decide.
- **A setting that lifts the hidden-name rule of card data** (2026-11-13) — a
  data path with a component that starts with `.` below the card's directory
  is never read (spec 2611.0005). Because a card is not a network boundary, a
  card that could read a dot-file in the home directory could send it away.
- **Doc identity by inode or by normalised name** (#314, 2026-11-25) — the
  daemon decides a doc's identity (its canonical path), and the app compares
  doc paths as bytes (`DocPath`), never with Swift `String ==`. There is no
  `(dev, inode)` join and no Unicode normalisation on any volume: only the
  file system knows its own name rule, an atomic save changes the inode,
  SMB and FUSE inode numbers can collide, and a join would merge hard links.
  The accepted cost: a file that is deleted, then made again under its other
  NFC/NFD form, then opened, shows as two cards. Reconsider only if that case
  is seen in use.
- **Semantic-zoom "locards"** — a zoomed-out card shows its real content,
  scaled; zoom is a pure view transform and never re-flows content
  (*Pan, zoom, fly*). Terminal cols×rows and the terminal
  font stay fixed under zoom, and clipping at a far zoom-out is accepted.
  Do not bring back zoom-driven reflow or per-zoom summaries.
- **A docked right rail** (the v3 STRIPS / PROCESSES / FILE EVENTS rail) — card-header
  signals and wayfinding (minimap, zoom control, offscreen pills) took its place.
  The inbox panel (owner decision 2026-11-14, design 2611.0006 §2, spec 2611.0013)
  lists reports, bells and exits over the board's right edge while open; it is
  not a docked rail and never resizes the board.

### Removed on purpose

These shipped once, are described in older docs, and were deliberately deleted.
An agent finding them referenced in `docs/archive/` is reading history:

- **The shelf** — parked/unplaced doc chips. `⌘W` on a doc card now removes the
  card outright rather than parking it. Residue: `Tile.shelf` survives on the
  wire as a **legacy field only** — `LayoutTiles`
  (`app/Sources/TarmacKit/LayoutTiles.swift`) drops incoming `shelf:true` tiles
  and never emits the key.
- **The terminal dock pane** (dock/undock reparenting) — removed in #74.
- **`TitleBarChip`** — dropped (#52); the window title carries the board name.
- **Peek (`⌘P`)** — the transient read-without-focus overlay. Doc cards on an
  infinite board already give you the content without moving focus, so the
  overlay was a second surface for the same job. Residue: `Msg::DocRead` and its
  daemon route survive on the wire with **no caller** in the app
  (`DaemonClient.docRead` is never called), so the daemon's per-doc `read` flag
  is never set. Either wire `docRead` into the existing open/`ESC` path or
  retire the flag — but do not re-file peek itself as a missing feature.
- **The design-sync UI-kit export** (`make kit`, and the `.design-sync/` previews
  it fed) — it bundled the web frontend's components and went with them.
- **The `⌥Tab` terminal cycle and its HUD** — removed 2026-10-03: unused, and
  what it did with a terminal that was off screen depended on whether that
  card had been shown since launch. `⌥Tab` now reaches the terminal like any
  other key. Prime still moves by a press on a terminal card.

### Known shortfalls

Known shortfalls of the native app, each with the file a fix would start in.

- **OSC 52 clipboard writes are ignored.** `TerminalView.onClipboardWrite` is
  left unset on purpose — a program may not overwrite the user's clipboard — so
  there is no opt-in either. `app/Sources/TarmacApp/AppController+Terminals.swift`.
- **Grapheme clustering (mode 2027) is not enabled by the app.** A program gets
  it only by setting the mode itself. `app/Sources/TarmacTerm/TerminalEngine.swift`.
- **Scrollback is fixed at 5000 lines**, the `scrollbackLines` default; there is
  no setting. `app/Sources/TarmacTerm/TerminalView.swift`.
- **`tarmac dev key` loses ⌃C, ⌃F and ⌃R once the app has shown a second
  window.** The system's tiling items in the Window menu then claim those
  chords from the driver's constructed events; a real keyboard is not
  affected. Found with the Settings window (spec 2610.0005); the same
  happens on a build without it once the Window menu is read through
  Accessibility. `app/Sources/TarmacApp/Dev/DevInput.swift`.
- **A font role takes a family's regular face**, so one weight of a family
  cannot be chosen over another. The Interface size scales the chrome's fonts
  only: its paddings and fixed bar heights stay as they are.
  `app/Sources/TarmacApp/SettingsWindowController.swift`.
- **The size field of the Settings window reads `.` as the decimal mark** in
  every locale, and Escape does not cancel a typed text: it is applied, or
  dropped, when the field's editing ends.
  `app/Sources/TarmacKit/FontSizeRule.swift`.
- **Prompt and Powerline icons need a Nerd Font chosen in Settings.** The app
  ships no font, and no system font has those glyphs.
- **The Settings window's font list is read when the window opens**, about
  190 ms on the main thread, and no test covers that it is read again: a font
  installed while the window is open shows the next time it opens.
  `app/Sources/TarmacApp/InstalledFonts.swift`.
- **Synthesised italic slants more than a real italic would.** Where no italic
  of the terminal face is installed, the slant also shears fallback characters
  (CJK, emoji), Braille and geometric shapes, and Latin ink overhangs its cell
  by up to 2.5 pt. Only box drawing, blocks and the Powerline separators are
  kept upright. `variant` and `joinsItsNeighbours` in
  `app/Sources/TarmacTerm/TerminalFonts.swift`.
- **A focused terminal that gets culled loses the keys.** AppKit hands the
  keyboard to the window, the board swallows the keys, and typing is dropped
  until a click. `app/Sources/TarmacApp/AppController+Keys.swift`.
- **Reconnect loses terminal modes older than the ring.** A surviving terminal's
  history is replaced — reset, then replay — from the daemon's 256 KiB
  scrollback ring, so a mode a program set before the ring's first byte is gone.
  `showOutput` in `app/Sources/TarmacApp/AppController+Terminals.swift`.
- **A terminal that dies inside the scrollback wait keeps a blank dead card.**
  The output held for it is dropped when the daemon answers with an empty ring.
  `app/Sources/TarmacKit/ScrollbackGate.swift`.
- **A zoom step costs more with every visible card.** Chrome is laid out at
  zoomed metrics, so each step re-lays out the header of every card on screen.
  `project` in `app/Sources/TarmacApp/CardView.swift`.
- **A press on a terminal card's header gives that terminal the keyboard.**
  Prime and focus move together; a header press cannot make a terminal prime
  without focusing it. `select` in `app/Sources/TarmacApp/AppController+Focus.swift`.
- **A markdown doc can tell a server about a local image it names.** With no
  frame and no script, its own markup — a lazy remote image below a local one,
  or container queries around it — reveals whether the image exists and how
  wide it is; never its content.
  `app/Sources/TarmacApp/Resources/DocTemplate.html`.
- **The img host resolves a path, then opens it.** A local process that swaps
  the path in between is served the swapped file under an image type; a hard
  link named like an image is served too, and so is an image named with a
  trailing slash. `resolved` and `openRegular` in
  `app/Sources/TarmacKit/FileBytes.swift`.
- **The 64 MiB cap is per file.** A doc that names one large image by many
  addresses has each read and held whole at once — about 0.5 GB for eight, for
  the seconds WebKit keeps a served answer. Reading them one at a time does not
  help: the answers are WebKit's by then. `reads` in
  `app/Sources/TarmacApp/CardSchemeHandler.swift`.
- **A console entry of many small args is costly.** The host page bounds an
  entry's characters, not its arg count. `cutArgs` in
  `app/Sources/TarmacApp/Resources/Web/card-host.js`.
- **Closing the console while its text holds the keys drops typing until a
  click.** Same path as the culled terminal above. `toggleConsole` in
  `app/Sources/TarmacApp/HTMLCardView.swift`.
- **The link-hover report goes stale when a card moves under a resting
  pointer**, until the pointer next moves.
  `app/Sources/TarmacApp/Resources/Web/doc-render.js`.
- **No in-repo test drives `CardSchemeHandler` or compiles `DocFrameRule` with
  WebKit**; the address-reuse rule and the content rule were checked only with
  an off-screen harness.
- **Nothing checks `NOTICE` against what the bundle ships.** Its lists — what
  Ghostty builds into libghostty-vt, the Rust crates linked into the two
  binaries (`cargo tree -e normal,no-proc-macro`) — were written by hand on
  2026-10-02, so a new dependency or a Ghostty bump needs them updated by
  hand; so does a Sparkle bump, whose licence file lists the parts it carries.
  It does not cover an x86_64 build, which would link simdutf's CPU detection,
  with a BSD notice of its own. `NOTICE`, `THIRD-PARTY-LICENSES`.
- **libghostty-vt is a download that only Ghostty keeps.** The build fetches one
  pinned commit's prebuilt archive, its retention is undocumented, and the build
  checks its hash but not Ghostty's signature, which the repo keeps for a check
  by hand. Kept as is by decision on 2026-10-02; the ways out — mirror the zip,
  build it from source, or pin a tag once a Ghostty release publishes the
  library — are in
  [*The libghostty-vt dependency*](#the-libghostty-vt-dependency).
  `scripts/fetch-ghostty-vt.sh`.


## 8 · Further reading

Start at the [docs index](README.md) — it classifies every doc as ACTIVE,
PROPOSED, or HISTORICAL, which is the difference between "this is how Tarmac
works" and "this is how someone once planned it".

- [`README.md`](README.md) — the docs index + classification rules. **ACTIVE**
- [`protocol.md`](protocol.md) — authoritative wire contract + conformance
  vectors. **ACTIVE**
- [`proposed/v4c-editable-docs.md`](proposed/v4c-editable-docs.md) — the editable-docs
  proposal. **PROPOSED — none of it is implemented.**
- [`archive/m3/plan.md`](archive/m3/plan.md),
  [`archive/v4/migration-plan.md`](archive/v4/migration-plan.md) — closed
  milestone records. **HISTORICAL — the pre-Tauri Swift app; do not cite as
  current.**
