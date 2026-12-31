use std::collections::{HashMap, HashSet};
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use tarmac_protocol::{self as proto, CAPTURE_DAEMON_WAIT, MAX_FRAME_LEN, Msg, PROTOCOL_VERSION, frame};
use tokio::io::{AsyncReadExt, AsyncWrite};
use tokio::net::UnixStream;
use tokio::sync::mpsc;
use tracing::{debug, info, warn};

use crate::boards::{BoardId, Boards};
use crate::proc::Pid;
use crate::secrets::Verb;
use crate::state::{Daemon, TERM_NEW_APP_WAIT, capture_reply};
use crate::{app_writer, docs, events, term};

/// `peer_pid` is the client's pid, read at accept; only a cli session uses it.
pub(crate) async fn handle(daemon: Arc<Daemon>, stream: UnixStream, peer_pid: Option<Pid>) {
    if let Err(e) = handshake(daemon, stream, peer_pid).await {
        debug!("connection ended: {e}");
    }
}

async fn write_msg(w: &mut (impl AsyncWrite + Unpin), msg: &Msg) -> anyhow::Result<()> {
    Ok(frame::write_msg_async(w, msg).await?)
}

async fn reject(w: &mut (impl AsyncWrite + Unpin), msg: String) -> anyhow::Result<()> {
    write_msg(w, &Msg::Err { msg }).await
}

/// The daemon's handshake reply, stamping this build's version and OS pid so the
/// app can detect a post-upgrade mismatch and SIGTERM the running daemon by pid.
///
/// `app` describes the app slot for `tarmac --version`: `None` makes no claim,
/// `Some((connected, version))` reports what the daemon actually observes. Only
/// `cli` clients get a claim — telling an app that no app is connected would be
/// false while a predecessor still holds the slot.
fn hello_ok(app: Option<(bool, Option<String>)>) -> Msg {
    let (app_connected, app_version) = match app {
        Some((connected, version)) => (Some(connected), version),
        None => (None, None),
    };
    Msg::HelloOk {
        v: PROTOCOL_VERSION,
        daemon_version: Some(env!("CARGO_PKG_VERSION").into()),
        daemon_pid: Some(std::process::id()),
        app_version,
        app_connected,
    }
}

async fn handshake(daemon: Arc<Daemon>, mut stream: UnixStream, peer_pid: Option<Pid>) -> anyhow::Result<()> {
    let first = frame::read_async(&mut stream).await?;
    let (role, v, app_version) = match proto::decode(&first) {
        Ok(Msg::Hello { role, v, app_version }) => (role, v, app_version),
        Ok(other) => return reject(&mut stream, format!("expected hello, got {other:?}")).await,
        Err(e) => return reject(&mut stream, format!("malformed hello: {e}")).await,
    };
    if v != PROTOCOL_VERSION {
        return reject(&mut stream, format!("unsupported protocol version: {v}")).await;
    }
    match role.as_str() {
        "cli" => {
            let slot = daemon.app_slot_version().await;
            write_msg(&mut stream, &hello_ok(Some(slot))).await?;
            cli_session(daemon, stream, peer_pid).await
        }
        "app" => {
            write_msg(&mut stream, &hello_ok(None)).await?;
            app_session(daemon, stream, app_version).await
        }
        other => reject(&mut stream, format!("unsupported role: {other}")).await,
    }
}

async fn cli_session(daemon: Arc<Daemon>, mut stream: UnixStream, peer_pid: Option<Pid>) -> anyhow::Result<()> {
    // The pushes of this connection: each path given, resolved once.
    let mut resolved = HashMap::new();
    loop {
        let Ok(payload) = frame::read_async(&mut stream).await else {
            return Ok(()); // client closed (normal) or protocol error: drop
        };
        match proto::decode(&payload) {
            Ok(Msg::Open { path, term_id, board_id }) => {
                let done = docs::handle_open(&daemon, &path, "cli", term_id, board_id).await;
                write_msg(&mut stream, &reply(done)).await?;
            }
            Ok(Msg::Push { path, value }) => {
                let done = docs::handle_push(&daemon, &mut resolved, &path, value).await;
                write_msg(&mut stream, &reply(done)).await?;
            }
            Ok(Msg::Report { term_id, kind, text }) => {
                let done = daemon.report(peer_pid, &term_id, &kind, text).await;
                write_msg(&mut stream, &reply(done)).await?;
            }
            Ok(Msg::Resume { term_id, cmd }) => {
                let done = daemon.set_resume(peer_pid, &term_id, cmd).await;
                write_msg(&mut stream, &reply(done)).await?;
            }
            Ok(Msg::Subscribe { kinds, term_id }) => return subscribe(&daemon, stream, kinds, term_id).await,
            Ok(Msg::TermsList) => write_msg(&mut stream, &Msg::Terms { terms: daemon.terms_list().await }).await?,
            Ok(Msg::TermNew { cmd, cwd, term_id, .. }) => {
                let answer = match daemon.term_new(cmd, cwd, term_id, TERM_NEW_APP_WAIT).await {
                    Ok(term_id) => Msg::TermNewOk { req_id: None, term_id },
                    Err(msg) => Msg::Err { msg },
                };
                write_msg(&mut stream, &answer).await?;
            }
            Ok(Msg::Capture { path, .. }) => {
                let answer = daemon.capture(&mut resolved, &path, CAPTURE_DAEMON_WAIT).await;
                frame::write_async(&mut stream, &capture_reply(answer, MAX_FRAME_LEN as usize)?).await?;
            }
            Ok(Msg::SecretGet { term_id, refs }) => {
                return secret(&daemon, stream, peer_pid, Verb::Run, term_id, refs).await;
            }
            Ok(Msg::SecretList { term_id, r#ref }) => {
                return secret(&daemon, stream, peer_pid, Verb::List, term_id, r#ref.into_iter().collect()).await;
            }
            Ok(Msg::Unknown) => debug!("ignoring unknown message type from cli"),
            Ok(other) => debug!("ignoring unexpected cli message: {other:?}"),
            Err(e) => reject(&mut stream, format!("malformed frame: {e}")).await?,
        }
    }
}

/// The rest of a cli session that sent `secret_get` or `secret_list` (spec
/// 2612.0004): `ack` at once (D18), then the answer, and the session ends.
/// The client sends nothing more, so a read that ends means it left (D16).
async fn secret(
    daemon: &Daemon,
    mut stream: UnixStream,
    peer_pid: Option<Pid>,
    verb: Verb,
    term_id: String,
    refs: Vec<String>,
) -> anyhow::Result<()> {
    let arrived = tokio::time::Instant::now();
    write_msg(&mut stream, &Msg::Ack).await?;
    let (mut read, mut write) = stream.split();
    let gone = async move {
        let mut byte = [0u8; 1];
        while matches!(read.read(&mut byte).await, Ok(n) if n > 0) {}
    };
    let answer = daemon.secret(peer_pid, verb, &term_id, refs, arrived, gone).await;
    write_msg(&mut write, &answer).await
}

/// The rest of a cli session that sent `subscribe` (spec 2611.0012): `err`,
/// or the snapshot, `ack` and the live frames, until the client goes.
async fn subscribe(
    daemon: &Daemon,
    mut stream: UnixStream,
    kinds: Option<Vec<String>>,
    term_id: Option<String>,
) -> anyhow::Result<()> {
    let sub = match daemon.subscribe(kinds, term_id).await {
        Ok(sub) => sub,
        Err(msg) => return reject(&mut stream, msg).await,
    };
    for msg in sub.snapshot.iter().chain([&Msg::Ack]) {
        write_msg(&mut stream, msg).await?;
    }
    let (read, write) = stream.split();
    events::serve(sub.rx, &sub.filter, read, write).await;
    Ok(())
}

/// The answer to a cli `open`, `push`, `report` or `resume`.
fn reply(done: Result<(), String>) -> Msg {
    match done {
        Ok(()) => Msg::Ack,
        Err(msg) => Msg::Err { msg },
    }
}

struct AppConn {
    tx: mpsc::Sender<Msg>,
    // Boards whose restore (and thus scrollback replay) has already been sent on
    // THIS connection. A board is replayed at most once per connection — the very
    // first time its restore is emitted (connect for the active board, the first
    // switch for the rest). A switch-back does not replay: the app kept its
    // backgrounded views fed live, so a second replay would duplicate.
    replayed: HashSet<BoardId>,
    // The reports of every other board went out with this connection's first
    // restore (spec 2611.0013); live pushes keep the app current after it.
    told_elsewhere: bool,
}

// Each ring is copied under its std::sync::Mutex, never held across an await.
// Empty rings are skipped.
async fn snapshot_scrollback(daemon: &Daemon, term_ids: &[String]) -> Vec<(String, Vec<u8>)> {
    let mut out = Vec::new();
    for tid in term_ids {
        if let Some(h) = daemon.term(tid).await {
            let data = h.scrollback_snapshot();
            if !data.is_empty() {
                out.push((tid.clone(), data));
            }
        }
    }
    out
}

async fn send_active_board(daemon: &Daemon, conn: &mut AppConn) {
    change_and_send_active_board(daemon, conn, |_| true).await;
}

// Sends board_list, then the active board's restore, then — the first time this
// connection sees the board — each live term's scrollback. Replay bypasses the
// BEL scan (frames are built here, not in the pump), so a 0x07 in history never
// re-rings.
//
// `change` runs under the boards lock that builds both frames, so the reply
// describes the board it made active whatever another connection does next.
// When it returns false nothing is sent.
//
// Lock sequence: terms, term_boards (each released before the next), then one
// `Daemon::look` (boards two times, under its own lock), then terms once per
// live term (the scrollback snapshot).
async fn change_and_send_active_board(
    daemon: &Daemon,
    conn: &mut AppConn,
    change: impl FnOnce(&mut Boards) -> bool,
) -> bool {
    let by_board = daemon.live_terms_by_board().await;
    // Every board's docs and data files are read, since `change` decides
    // which board is shown.
    let sent = daemon
        .look(Boards::watched_paths, |boards, now| {
            if !change(boards) {
                return None;
            }
            // What changed while this board was in the background, taken
            // before the restore is built so that it carries each new
            // `last_changed_ms`.
            let tell = docs::take_to_tell(daemon, boards.active_registry_mut(), now);
            let active_id = boards.active_id().to_string();
            let live_terms = by_board.get(&active_id).cloned().unwrap_or_default();
            Some((
                boards.board_list_msg(&by_board),
                boards.active_restore_msg(live_terms.clone()),
                active_id,
                live_terms,
                tell,
            ))
        })
        .await;
    let Some((board_list, restore, active_id, live_terms, tell)) = sent else { return false };
    let first = conn.replayed.insert(active_id.clone());
    // Snapshot before sending the restore: a chunk produced after this is
    // delivered live and arrives before the restore (FIFO) while the term is
    // still unbound app-side, so the app drops it — replay + live never dup.
    let replay = if first { snapshot_scrollback(daemon, &live_terms).await } else { Vec::new() };
    let _ = conn.tx.send(board_list).await;
    let _ = conn.tx.send(restore).await;
    // After the restore: the app reads a doc of a board it has already built
    // again on a `file_event` only. The report replays below are not
    // changes, and are not published.
    for (path, mtime_ms) in tell {
        if conn.tx.send(daemon.published(docs::file_event(&path, mtime_ms))).await.is_err() {
            daemon.boards.lock().await.hold(&active_id, &path);
        }
    }
    // On every restore, not only a board's first: the app drops a frame for a
    // card it has not built, so a background board shows its reports when
    // shown. Sent with `reports` held: a later change is pushed after them.
    {
        let reports = daemon.reports.lock().await;
        for msg in reports.restore_frames(&live_terms, !conn.told_elsewhere) {
            let _ = conn.tx.send(msg).await;
        }
    }
    conn.told_elsewhere = true;
    for (tid, data) in replay {
        for chunk in data.chunks(term::OUTPUT_CHUNK) {
            let _ = conn.tx.send(Msg::Output { term_id: tid.clone(), bytes: chunk.to_vec() }).await;
        }
    }
    true
}

async fn app_session(daemon: Arc<Daemon>, stream: UnixStream, app_version: Option<String>) -> anyhow::Result<()> {
    let (mut rd, wr) = stream.into_split();
    let (tx, rx) = mpsc::channel::<Msg>(256);
    let (generation, cancel) = daemon.install_app(tx.clone(), app_version).await;
    info!("app connected (generation {generation})");

    let writer = tokio::spawn(app_writer::write_frames(wr, rx, cancel.clone(), app_writer::APP_WRITE_LIMIT));

    let mut conn = AppConn { tx, replayed: HashSet::new(), told_elsewhere: false };
    send_active_board(&daemon, &mut conn).await;
    daemon.resend_secret_marks();

    let read_error = loop {
        let payload = tokio::select! {
            _ = cancel.cancelled() => break None,
            res = frame::read_async(&mut rd) => match res {
                Ok(p) => p,
                Err(e) => break Some(e),
            },
        };
        match proto::decode(&payload) {
            Ok(msg) => dispatch_app_msg(&daemon, &mut conn, msg).await,
            Err(e) => {
                daemon.push(Msg::Err { msg: format!("malformed frame: {e}") }).await;
            }
        }
    };

    daemon.remove_app(generation).await;
    let reason = match read_error {
        Some(e) if e.kind() == ErrorKind::UnexpectedEof => "the app closed the connection".into(),
        Some(e) => format!("a read from the app failed: {e}"),
        // Cancelled, by the writer or by `install_app`: the writer has ended too.
        None => match writer.await? {
            Err(e) => format!("{e:#}"),
            Ok(()) => "a newer app connection took its place".into(),
        },
    };
    info!("app disconnected (generation {generation}): {reason}");
    Ok(())
}

#[expect(clippy::too_many_lines, reason = "predates the lint; a design change, not part of #468")]
async fn dispatch_app_msg(daemon: &Arc<Daemon>, conn: &mut AppConn, msg: Msg) {
    match msg {
        Msg::SpawnTerm { term_id, cols, rows, cwd, cmd, board_id, inherit_cwd_from, succeeds } => {
            spawn_requested(daemon, term_id, (cols, rows), cwd, cmd, board_id, inherit_cwd_from, succeeds).await;
        }
        Msg::Input { term_id, bytes, typed, hold } => {
            if let Some(h) = daemon.term(&term_id).await {
                let _ = h.input_tx.send(term::Input { bytes, hold }).await;
                if typed {
                    daemon.typed_input(&term_id, &h).await;
                }
            } else {
                debug!("input for unknown term {term_id}");
            }
        }
        Msg::Resume { term_id, cmd: None } => daemon.skip_resume(&term_id).await,
        // Only a cli caller can be tied to a process, so only the cli sets one.
        Msg::Resume { term_id, cmd: Some(_) } => debug!("app resume with a cmd for {term_id} ignored"),
        Msg::Resize { term_id, cols, rows } => {
            if let Some(h) = daemon.term(&term_id).await {
                if let Err(e) = h.resize(cols, rows) {
                    warn!("{e}");
                }
            } else {
                debug!("resize for unknown term {term_id}");
            }
        }
        // Deletes the terminal's record, and kills its process group (SIGHUP)
        // so a single card can close. The handle is cloned and the terms lock
        // dropped before kill(), as in board delete; the pump's wait thread then
        // runs the normal exit cleanup.
        Msg::TermClose { term_id } => daemon.close_term(&term_id).await,
        Msg::Open { path, term_id, board_id } => {
            // No reply frame for an app open; doc_opened is still pushed.
            if let Err(e) = docs::handle_open(daemon, &path, "user", term_id, board_id).await {
                daemon.push(Msg::Err { msg: e }).await;
            }
        }
        Msg::DocRead { path } => {
            // Fire-and-forget and idempotent; an unknown path is not an error.
            if daemon.boards.lock().await.active_registry_mut().mark_read(Path::new(&path)) {
                daemon.mark_dirty();
            } else {
                debug!("doc_read for unknown path {path}");
            }
        }
        Msg::Layout { dock, tiles, board, board_id } => {
            if daemon.boards.lock().await.apply_layout(board_id.as_deref(), dock, tiles, board) {
                daemon.mark_dirty();
            } else {
                debug!("layout for unknown board {board_id:?}");
            }
        }
        // mark_dirty runs inside `change`, before any frame is queued: a send
        // can wait on a slow reader, and the save must not wait with it.
        Msg::BoardSwitch { board_id } => {
            let switch = |b: &mut Boards| {
                let known = b.set_active(&board_id);
                if known {
                    daemon.mark_dirty();
                }
                known
            };
            if !change_and_send_active_board(daemon, conn, switch).await {
                debug!("board_switch to unknown board {board_id}");
            }
        }
        Msg::BoardCreate => {
            let create = |b: &mut Boards| {
                b.create();
                daemon.mark_dirty();
                true
            };
            change_and_send_active_board(daemon, conn, create).await;
        }
        Msg::BoardRename { board_id, name } => {
            // An empty name clears it. The boards lock is released before the
            // board_list re-push, which locks it again after the term maps.
            let renamed = daemon.boards.lock().await.rename(&board_id, (!name.is_empty()).then_some(name));
            if renamed {
                daemon.mark_dirty();
                daemon.push(daemon.board_list_msg().await).await;
            } else {
                debug!("board_rename for unknown board {board_id}");
            }
        }
        Msg::BoardDelete { board_id } => delete_board(daemon, conn, &board_id).await,
        Msg::DocClose { path } => {
            if !daemon.close_doc(Path::new(&path)).await {
                debug!("doc_close for unknown path {path}");
            }
        }
        Msg::DocRefresh { path } => {
            if !docs::stat_and_push(daemon, Path::new(&path)).await {
                debug!("doc_refresh no-op for {path} (not on the active board, or unreadable)");
            }
        }
        Msg::DataFile { board_id, path, file } => {
            if !docs::record_data(daemon, &board_id, Path::new(&path), file.map(PathBuf::from)).await {
                debug!(
                    "data_file ignored for {path} on {board_id} (an unknown board or doc, or a data file not under the doc's directory)"
                );
            }
        }
        Msg::TermNewOk { req_id: Some(req_id), term_id } => daemon.term_new_answered(req_id, Ok(term_id)).await,
        Msg::TermNewErr { req_id, msg } => daemon.term_new_answered(req_id, Err(msg)).await,
        Msg::CaptureOk { req_id: Some(req_id), board_id, png, width, height, scale, animating } => {
            let picture = Msg::CaptureOk { req_id: None, board_id, png, width, height, scale, animating };
            daemon.capture_answered(req_id, Ok(picture));
        }
        Msg::CaptureErr { req_id, msg } => daemon.capture_answered(req_id, Err(msg)),
        Msg::ScrollbackRequest { term_id } => {
            // `conn.replayed` is deliberately neither read nor written here: the
            // per-board one-time replay is a separate guarantee.
            let bytes = daemon.term(&term_id).await.map(|h| h.scrollback_snapshot()).unwrap_or_default();
            let _ = conn.tx.send(Msg::Scrollback { term_id, bytes }).await;
        }
        Msg::Unknown => debug!("ignoring unknown message type from app"),
        other => debug!("ignoring unexpected app message: {other:?}"),
    }
}

#[expect(clippy::too_many_arguments, reason = "predates the lint; a design change, not part of #468")]
pub(crate) async fn spawn_requested(
    daemon: &Arc<Daemon>,
    term_id: String,
    (cols, rows): (u16, u16),
    cwd: Option<String>,
    cmd: Option<Vec<String>>,
    board_id: Option<String>,
    inherit_cwd_from: Option<String>,
    succeeds: Option<String>,
) {
    // Before the cwd, whose read can take the gate's limit. term::spawn checks
    // again, for a spawn of the same id in that time.
    if let Err(e) = term::check_free(daemon, &term_id).await {
        return spawn_failed(daemon, e).await;
    }
    let board = owning_board(daemon, board_id).await;
    let cwd = spawn_cwd(daemon, cwd, inherit_cwd_from, &board, succeeds.as_deref()).await;
    // No board_list re-push on a successful spawn: the app initiated it for a
    // board it is building and already knows the new running count. Only the
    // exit re-push (term.rs) is load-bearing, for a term dying on a board the
    // app has not rebuilt.
    let plan = term::SpawnPlan { term_id, size: (cols, rows), cwd, cmd, board, succeeds };
    if let Err(e) = term::spawn(daemon.clone(), plan).await {
        spawn_failed(daemon, e).await;
    }
}

// An explicit, known board_id wins, else the active board.
async fn owning_board(daemon: &Daemon, board_id: Option<String>) -> BoardId {
    let boards = daemon.boards.lock().await;
    board_id.filter(|id| boards.contains(id)).unwrap_or_else(|| boards.active_id().to_string())
}

// A new terminal inherits its source's LIVE cwd, not its spawn cwd. An explicit
// `cwd` always wins. With neither, a spawn that succeeds a dead term starts in
// its record's folder (#412). Both reads go through the gate, since a cwd on a volume
// that is gone does not answer: an unknown/dead source, a cwd that is not a
// directory, or a read that is out falls through to term::spawn's own $HOME
// default — never an error. $HOME itself is not checked.
async fn spawn_cwd(
    daemon: &Daemon,
    cwd: Option<String>,
    inherit_cwd_from: Option<String>,
    board: &BoardId,
    succeeds: Option<&str>,
) -> Option<String> {
    let cwd = match (cwd, inherit_cwd_from) {
        (Some(cwd), _) => cwd,
        (None, Some(source)) => daemon.term(&source).await?.foreground_read(daemon.gate()).await?.1?,
        (None, None) => daemon.succeeded_cwd(board, succeeds?).await?,
    };
    daemon.is_dir(Path::new(&cwd)).await.then_some(cwd)
}

async fn spawn_failed(daemon: &Daemon, e: String) {
    warn!("spawn_term failed: {e}");
    daemon.push(Msg::Err { msg: e }).await;
}

async fn delete_board(daemon: &Arc<Daemon>, conn: &mut AppConn, board_id: &str) {
    // Refuse early, killing nothing, when the board can't be deleted — the last
    // board or an unknown id; delete() re-checks authoritatively.
    let deletable = {
        let boards = daemon.boards.lock().await;
        boards.contains(board_id) && boards.iter().count() > 1
    };
    if !deletable {
        debug!("board_delete refused for {board_id} (last board or unknown)");
        return;
    }
    // Lock discipline: each map is locked alone and dropped before the next;
    // kill runs with NO lock held; std::sync::Mutex never spans an await.
    // 1) snapshot the board's term_ids (term_boards).
    let term_ids: Vec<String> = daemon
        .term_boards
        .lock()
        .await
        .iter()
        .filter(|(_, b)| b.as_str() == board_id)
        .map(|(t, _)| t.clone())
        .collect();
    // 2) clone their handles (terms), dropping the lock before kill.
    let handles: Vec<_> = {
        let terms = daemon.terms.lock().await;
        term_ids.iter().filter_map(|t| terms.get(t).cloned()).collect()
    };
    // 3) kill the groups with no lock held; each pump's wait thread then runs
    //    the normal exit cleanup (terms/term_boards removal, Exit + board_list
    //    push). This path never touches those maps.
    for h in &handles {
        h.kill();
    }
    // 4) remove the board (active is fixed if it was the active one).
    if daemon.delete_board(board_id).await {
        // 5) re-push board_list + the now-active board's restore: the app needs
        //    the list either way, and a restore when the active board changed.
        send_active_board(daemon, conn).await;
    }
}
