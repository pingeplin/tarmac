//! The helper process (spec 2612.0004, D10, D20): `tarmacd secret-helper`,
//! one for each terminal that asks. It is the parent of each `op` call, so
//! 1Password keeps one authorization for it. It reads requests on stdin and
//! writes one answer for each on stdout, in the protocol's frames; a
//! `cancel` ends the running call. It ends at EOF on stdin.

use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use tarmac_protocol::{SecretValue, frame};

use super::onepassword::op_candidates;
use super::{Call, CallError, backend};

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub(crate) enum ToHelper {
    /// `wait_ms` bounds the whole request; `limit_ms` is the limit its
    /// time-out message names.
    Get {
        refs: Vec<String>,
        wait_ms: u64,
        limit_ms: u64,
    },
    List {
        reference: Option<String>,
        wait_ms: u64,
        limit_ms: u64,
    },
    /// Ends the running call, which then answers `Failed`. Between requests
    /// it is ignored: every request gets exactly one answer.
    Cancel,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(tag = "t", rename_all = "snake_case")]
pub(crate) enum FromHelper {
    Values { values: Vec<SecretValue> },
    Rows { rows: Vec<Vec<String>> },
    Failed { msg: String },
}

pub(crate) fn encode(msg: &impl Serialize) -> Vec<u8> {
    rmp_serde::to_vec_named(msg).expect("a helper frame encodes")
}

pub(crate) fn decode<'a, T: Deserialize<'a>>(payload: &'a [u8]) -> Option<T> {
    rmp_serde::from_slice(payload).ok()
}

/// Closes every descriptor above 2. On macOS a pipe or a PTY is close-on-exec
/// only after it is made, so one the daemon made while it forked this helper
/// came with it, and would stay open as long as the helper lives.
fn close_inherited() {
    let Ok(dir) = std::fs::read_dir("/dev/fd") else { return };
    let fds: Vec<libc::c_int> =
        dir.filter_map(|e| e.ok()?.file_name().to_str()?.parse().ok()).filter(|&fd| fd > 2).collect();
    for fd in fds {
        // SAFETY: close(2) of a descriptor number; the one `read_dir` used is
        // already closed, and a closed one gives EBADF.
        unsafe { libc::close(fd) };
    }
}

/// What the stdin thread hands to the main loop.
enum Inbox {
    Msg(ToHelper),
    /// EOF or an unreadable frame: the daemon is gone.
    Gone,
}

const POLL: Duration = Duration::from_millis(20);

pub(crate) fn run() {
    close_inherited();
    let (tx, inbox) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut stdin = std::io::stdin().lock();
        loop {
            let msg = frame::read_sync(&mut stdin).ok().and_then(|p| decode::<ToHelper>(&p));
            let gone = msg.is_none();
            if tx.send(msg.map_or(Inbox::Gone, Inbox::Msg)).is_err() || gone {
                return;
            }
        }
    });
    let candidates = op_candidates(std::env::var_os("TARMAC_OP"));
    let mut stdout = std::io::stdout().lock();
    loop {
        let request = match inbox.recv() {
            Ok(Inbox::Msg(request)) => request,
            Ok(Inbox::Gone) | Err(_) => return,
        };
        let (ToHelper::Get { wait_ms, limit_ms, .. } | ToHelper::List { wait_ms, limit_ms, .. }) = request else {
            continue;
        };
        let mut op = OpCall {
            candidates: &candidates,
            inbox: &inbox,
            deadline: Instant::now() + Duration::from_millis(wait_ms),
            limit: Duration::from_millis(limit_ms),
            gone: false,
        };
        let answer = match request {
            ToHelper::Get { refs, .. } => backend().get(&refs, &mut op).map(|values| FromHelper::Values { values }),
            ToHelper::List { reference, .. } => {
                backend().list(reference.as_deref(), &mut op).map(|rows| FromHelper::Rows { rows })
            }
            ToHelper::Cancel => continue,
        }
        .unwrap_or_else(|msg| FromHelper::Failed { msg });
        if op.gone {
            return;
        }
        if frame::write_sync(&mut stdout, &encode(&answer)).and_then(|()| stdout.flush()).is_err() {
            return;
        }
    }
}

/// The calls of one request: each is ended at the request's deadline, by a
/// `cancel`, or when the daemon is gone.
struct OpCall<'a> {
    candidates: &'a [PathBuf],
    inbox: &'a Receiver<Inbox>,
    deadline: Instant,
    limit: Duration,
    gone: bool,
}

impl Call for OpCall<'_> {
    fn call(&mut self, args: &[&str], stdin: Option<&[u8]>) -> Result<Vec<u8>, CallError> {
        let path = self
            .candidates
            .iter()
            .find(|p| p.is_file())
            .ok_or_else(|| CallError::NotFound(self.candidates.to_vec()))?;
        let mut child = Command::new(path)
            .args(args)
            .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|e| CallError::Failed(format!("cannot start {}: {e}", path.display())))?;
        if let (Some(bytes), Some(mut pipe)) = (stdin, child.stdin.take()) {
            let bytes = bytes.to_vec();
            std::thread::spawn(move || pipe.write_all(&bytes));
        }
        // Drained while the call runs: a full pipe would stop `op`.
        let out = drain(child.stdout.take());
        let err = drain(child.stderr.take());
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) => {}
                Err(e) => return Err(end(&mut child, CallError::Failed(format!("cannot wait for 1Password: {e}")))),
            }
            if Instant::now() >= self.deadline {
                return Err(end(&mut child, CallError::TimedOut(self.limit)));
            }
            match self.inbox.recv_timeout(POLL) {
                Ok(Inbox::Msg(ToHelper::Cancel)) => return Err(end(&mut child, CallError::Cancelled)),
                Ok(Inbox::Gone) | Err(RecvTimeoutError::Disconnected) => {
                    self.gone = true;
                    return Err(end(&mut child, CallError::Cancelled));
                }
                Ok(Inbox::Msg(_)) | Err(RecvTimeoutError::Timeout) => {}
            }
        };
        let stdout = out.join().unwrap_or_default();
        if status.success() {
            return Ok(stdout);
        }
        let stderr = err.join().unwrap_or_default();
        let last = String::from_utf8_lossy(&stderr).lines().rev().find(|l| !l.trim().is_empty()).map(str::to_string);
        Err(CallError::Failed(last.unwrap_or_else(|| status.to_string())))
    }
}

fn drain(pipe: Option<impl Read + Send + 'static>) -> std::thread::JoinHandle<Vec<u8>> {
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(mut pipe) = pipe {
            let _ = pipe.read_to_end(&mut bytes);
        }
        bytes
    })
}

/// Ends `child` and waits for it; its drains are left to end with its pipes.
fn end(child: &mut Child, error: CallError) -> CallError {
    let _ = child.kill();
    let _ = child.wait();
    error
}
