//! The helpers of the terminals that asked (spec 2612.0004, D2): one
//! `tarmacd secret-helper` for each, started at its first request and ended
//! with its terminal. A terminal's requests take its helper in turn.

use std::collections::HashMap;
use std::sync::Arc;
use std::time::Duration;

use tarmac_protocol::{SECRET_DAEMON_WAIT, SECRET_OP_WAIT, SecretValue, frame};
use tokio::process::{Child, ChildStdin, ChildStdout};
use tokio::sync::{Mutex, mpsc};
use tokio::time::Instant;
use tokio_util::sync::CancellationToken;

use super::backend;
use super::helper::{FromHelper, ToHelper, decode, encode};

pub(crate) const HELPER_ARG: &str = "secret-helper";

const LEFT: &str = "the client went away";

/// The time a request keeps for its answer's way back: the helper's own
/// limit ends this much before the daemon's.
const MARGIN: Duration = Duration::from_secs(1);

/// How long a cancelled call has to answer before its helper is ended.
const CANCEL_WAIT: Duration = Duration::from_secs(1);

/// How long a helper whose stdin was closed has to end before it is killed.
/// It ends its `op` call itself on that EOF; the kill is for a helper whose
/// stdin another process still holds.
const END_WAIT: Duration = Duration::from_secs(1);

/// The limits of D12, or in a debug build those of
/// `TARMAC_SECRET_OP_WAIT_MS`: that for `op`, and 2 s more for the daemon.
#[derive(Clone, Copy)]
pub(crate) struct Times {
    pub op: Duration,
    pub daemon: Duration,
}

impl Times {
    pub(crate) fn from_env() -> Self {
        #[cfg(debug_assertions)]
        if let Some(ms) = std::env::var("TARMAC_SECRET_OP_WAIT_MS").ok().and_then(|v| v.parse().ok()) {
            let op = Duration::from_millis(ms);
            return Times { op, daemon: op + Duration::from_secs(2) };
        }
        Times { op: SECRET_OP_WAIT, daemon: SECRET_DAEMON_WAIT }
    }
}

pub(crate) enum Ask {
    Get(Vec<String>),
    List(Option<String>),
}

pub(crate) enum Answer {
    Values(Vec<SecretValue>),
    Rows(Vec<Vec<String>>),
}

/// One helper process, which its own task (`serve`) owns.
pub(crate) struct Helper {
    /// Each frame for the helper's stdin.
    frames: mpsc::Sender<Vec<u8>>,
    /// Each answer frame the helper wrote; closed when it ended. Held for the
    /// whole of one request: the terminal's queue.
    answers: Mutex<mpsc::Receiver<FromHelper>>,
    /// Ends the helper.
    end: CancellationToken,
}

pub(crate) struct Broker {
    helpers: std::sync::Mutex<HashMap<String, Arc<Helper>>>,
    pub(crate) times: Times,
}

impl Broker {
    pub(crate) fn new(times: Times) -> Self {
        Broker { helpers: std::sync::Mutex::default(), times }
    }

    /// `term_id`'s helper, started when it has none or its helper ended
    /// while idle.
    pub(crate) fn helper(&self, term_id: &str) -> Result<Arc<Helper>, String> {
        let mut helpers = self.helpers.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(helper) = helpers.get(term_id).filter(|h| !h.frames.is_closed()) {
            return Ok(helper.clone());
        }
        let helper = Arc::new(start().map_err(|e| format!("cannot start the {} helper: {e}", backend().name()))?);
        helpers.insert(term_id.to_string(), helper.clone());
        Ok(helper)
    }

    /// Ends `term_id`'s helper, and its running call.
    pub(crate) fn forget(&self, term_id: &str) {
        let helper = self.helpers.lock().unwrap_or_else(std::sync::PoisonError::into_inner).remove(term_id);
        if let Some(helper) = helper {
            helper.end.cancel();
        }
    }

    /// Ends `helper` and forgets it, unless `term_id` already has another.
    fn drop_helper(&self, term_id: &str, helper: &Arc<Helper>) {
        let mut helpers = self.helpers.lock().unwrap_or_else(std::sync::PoisonError::into_inner);
        if helpers.get(term_id).is_some_and(|h| Arc::ptr_eq(h, helper)) {
            helpers.remove(term_id);
        }
        helper.end.cancel();
    }

    /// The answer of `term_id`'s `helper` to `ask`, by `deadline`. A request
    /// still in the queue 1 s before it is refused, and one whose client goes
    /// (`gone`) leaves the queue or has its call ended (D16, D17).
    pub(crate) async fn ask(
        &self,
        term_id: &str,
        helper: &Arc<Helper>,
        ask: Ask,
        deadline: Instant,
        gone: impl Future<Output = ()>,
    ) -> Result<Answer, String> {
        tokio::pin!(gone);
        let last_call_end = deadline - MARGIN;
        let mut answers = tokio::select! {
            answers = tokio::time::timeout_at(last_call_end, helper.answers.lock()) => {
                answers.map_err(|_| format!("another request of this terminal is waiting for {}", backend().name()))?
            }
            () = &mut gone => return Err(LEFT.into()),
        };
        let wait_ms = millis(self.times.op.min(last_call_end.saturating_duration_since(Instant::now())));
        let limit_ms = millis(self.times.op);
        let request = match ask {
            Ask::Get(refs) => ToHelper::Get { refs, wait_ms, limit_ms },
            Ask::List(reference) => ToHelper::List { reference, wait_ms, limit_ms },
        };
        if helper.frames.send(encode(&request)).await.is_err() {
            self.drop_helper(term_id, helper);
            return Err(ended());
        }
        let answer = tokio::select! {
            answer = answers.recv() => answer,
            () = &mut gone => {
                self.cancel(term_id, helper, &mut answers).await;
                return Err(LEFT.into());
            }
            // The helper ends its own call 1 s before this, so a helper still
            // silent here does not work, and is dropped now.
            () = tokio::time::sleep_until(deadline) => {
                self.drop_helper(term_id, helper);
                return Err(format!("{} did not answer in {} s", backend().name(), self.times.op.as_secs()));
            }
        };
        match answer {
            None => {
                self.drop_helper(term_id, helper);
                Err(ended())
            }
            Some(FromHelper::Failed { msg }) => Err(msg),
            Some(FromHelper::Values { values }) => Ok(Answer::Values(values)),
            Some(FromHelper::Rows { rows }) => Ok(Answer::Rows(rows)),
        }
    }

    /// Ends the running call and reads its answer, which keeps the next
    /// request's answer its own; a helper that does not answer is ended.
    async fn cancel(&self, term_id: &str, helper: &Arc<Helper>, answers: &mut mpsc::Receiver<FromHelper>) {
        let sent = helper.frames.send(encode(&ToHelper::Cancel)).await.is_ok();
        if !sent || !matches!(tokio::time::timeout(CANCEL_WAIT, answers.recv()).await, Ok(Some(_))) {
            self.drop_helper(term_id, helper);
        }
    }
}

fn millis(d: Duration) -> u64 {
    u64::try_from(d.as_millis()).unwrap_or(u64::MAX)
}

fn ended() -> String {
    format!("the {} helper of this terminal ended", backend().name())
}

/// Starts a helper in a session of its own, so that a terminal's hangup
/// does not reach it, and the task that serves it.
fn start() -> std::io::Result<Helper> {
    let mut cmd = tokio::process::Command::new(std::env::current_exe()?);
    cmd.arg(HELPER_ARG)
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::inherit());
    // SAFETY: setsid is async-signal-safe and touches no memory of the
    // parent; it runs in the child between fork and exec.
    unsafe {
        cmd.pre_exec(|| {
            if libc::setsid() == -1 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
    let mut child = cmd.spawn()?;
    let stdin = child.stdin.take().ok_or_else(|| std::io::Error::other("no stdin"))?;
    let stdout = child.stdout.take().ok_or_else(|| std::io::Error::other("no stdout"))?;
    let (frames, to_helper) = mpsc::channel(1);
    let (from_helper, answers) = mpsc::channel(1);
    let end = CancellationToken::new();
    tokio::spawn(serve(child, stdin, stdout, to_helper, from_helper, end.clone()));
    Ok(Helper { frames, answers: Mutex::new(answers), end })
}

/// Writes the frames to the helper and passes on its answers, until it ends
/// or `end`. Then its stdin is closed, and it is waited for: killed when it
/// has not ended in `END_WAIT`.
async fn serve(
    mut child: Child,
    mut stdin: ChildStdin,
    mut stdout: ChildStdout,
    mut frames: mpsc::Receiver<Vec<u8>>,
    answers: mpsc::Sender<FromHelper>,
    end: CancellationToken,
) {
    let read = async {
        while let Ok(payload) = frame::read_async(&mut stdout).await {
            let Some(answer) = decode::<FromHelper>(&payload) else { return };
            if answers.send(answer).await.is_err() {
                return;
            }
        }
    };
    tokio::pin!(read);
    loop {
        tokio::select! {
            () = end.cancelled() => break,
            () = &mut read => break,
            frame = frames.recv() => match frame {
                Some(frame) if frame::write_async(&mut stdin, &frame).await.is_ok() => {}
                _ => break,
            },
        }
    }
    drop(stdin);
    if tokio::time::timeout(END_WAIT, child.wait()).await.is_err() {
        let _ = child.start_kill();
        let _ = child.wait().await;
    }
}
