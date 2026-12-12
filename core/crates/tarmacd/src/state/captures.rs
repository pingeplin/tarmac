//! Spec 2612.0002: a cli's `capture`, forwarded to the app, which takes the
//! picture of the doc card. The daemon reads no file for it.

use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Duration;

use tarmac_protocol::{CAPTURE_DAEMON_WAIT, Msg};

use super::Daemon;
use super::requests::{APP_WENT_AWAY, Answer, Requests};
use super::term_news::{APP_DID_NOT_ANSWER, NO_APP};

/// The `capture` requests forwarded to the app; an answer is the cli's
/// `capture_ok`.
pub(crate) type Captures = Requests<Msg>;

/// The app's whole budget: the daemon's wait less a margin for the forward's
/// send and the answer's way back.
const APP_BUDGET: Duration = CAPTURE_DAEMON_WAIT.saturating_sub(Duration::from_secs(1));

impl Daemon {
    /// The answer to a cli `capture`. One bound, `wait`, covers the request
    /// from its arrival: the forward's send and the app's answer. The lookup
    /// is bounded by the path gate's own limit, as `push`'s is.
    pub(crate) async fn capture(
        &self,
        resolved: &mut HashMap<PathBuf, PathBuf>,
        path: &str,
        wait: Duration,
    ) -> Answer<Msg> {
        let deadline = tokio::time::Instant::now() + wait;
        let key = crate::docs::open_doc_key(self, resolved, path).await?;
        let board_ids = self.boards.lock().await.holders(&key);
        if board_ids.is_empty() {
            return Err(format!("not an open doc: {path}"));
        }
        // Under the app lock: the request belongs to the connection it is
        // pushed to, which `install_app` and `remove_app` end with the lock held.
        let (req_id, rx, tx) = {
            let slot = self.app.lock().await;
            let Some(slot) = slot.as_ref() else { return Err(NO_APP.into()) };
            let (req_id, rx) = self.captures.wait(slot.generation);
            (req_id, rx, slot.tx.clone())
        };
        let msg = Msg::Capture {
            req_id: Some(req_id),
            board_ids: Some(board_ids),
            path: key.to_string_lossy().into_owned(),
            budget_ms: Some(APP_BUDGET.as_millis().try_into().expect("a budget of seconds")),
        };
        let answer = async {
            if tx.send(msg).await.is_err() {
                return Err(NO_APP.to_string());
            }
            rx.await.unwrap_or_else(|_| Err(APP_WENT_AWAY.into()))
        };
        let answer = tokio::time::timeout_at(deadline, answer).await.unwrap_or_else(|_| Err(APP_DID_NOT_ANSWER.into()));
        // A no-op after an answer, which took the request.
        self.captures.take(req_id);
        answer
    }

    /// The app's answer to request `req_id`, the cli's `capture_ok` or the
    /// app's refusal. One with no request waiting is dropped.
    pub(crate) fn capture_answered(&self, req_id: u64, answer: Answer<Msg>) {
        let Some(tx) = self.captures.take(req_id) else {
            tracing::debug!("capture answer {req_id} has no request waiting");
            return;
        };
        let _ = tx.send(answer);
    }
}

/// The cli's frame for `answer`. A picture whose frame is over `limit` would
/// end the cli's read, so it is refused.
pub(crate) fn capture_reply(answer: Answer<Msg>, limit: usize) -> Msg {
    let picture = match answer {
        Ok(picture) => picture,
        Err(msg) => return Msg::Err { msg },
    };
    if tarmac_protocol::encode_within(&picture, limit).is_some() {
        return picture;
    }
    let Msg::CaptureOk { width, height, .. } = picture else { return picture };
    Msg::Err { msg: format!("the picture is too large ({width}x{height} px)") }
}
