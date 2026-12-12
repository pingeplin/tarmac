//! Spec 2612.0002: a cli's `capture`, forwarded to the app, which takes the
//! picture of the doc card. The daemon reads no file for it.

use std::collections::HashMap;
use std::path::PathBuf;
use std::time::Duration;

use tarmac_protocol::{CAPTURE_DAEMON_WAIT, Msg};

use super::Daemon;
use super::requests::{Answer, Requests};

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
        let budget_ms = Some(APP_BUDGET.as_millis().try_into().expect("a budget of seconds"));
        let path = key.to_string_lossy().into_owned();
        self.captures
            .forward(&self.app, deadline, |req_id| Msg::Capture {
                req_id: Some(req_id),
                board_ids: Some(board_ids),
                path,
                budget_ms,
            })
            .await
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

/// The cli's frame for `answer`, encoded. A picture whose frame is over
/// `limit` would end the cli's read, so it is refused.
pub(crate) fn capture_reply(answer: Answer<Msg>, limit: usize) -> std::io::Result<Vec<u8>> {
    let reply = match answer {
        Ok(picture) => match tarmac_protocol::encode_within(&picture, limit) {
            Some(payload) => return Ok(payload),
            None => too_large(picture),
        },
        Err(msg) => Msg::Err { msg },
    };
    tarmac_protocol::encode(&reply).map_err(std::io::Error::other)
}

fn too_large(picture: Msg) -> Msg {
    let Msg::CaptureOk { width, height, .. } = picture else { return picture };
    Msg::Err { msg: format!("the picture is too large ({width}x{height} px)") }
}
