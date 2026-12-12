//! The requests that the daemon forwarded to the app and that wait for its
//! answer, by `req_id`, each tied to the app connection it was pushed to.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};

use tarmac_protocol::Msg;
use tokio::sync::{Mutex, oneshot};
use tokio::time::Instant;

use super::AppSlot;

pub(super) const NO_APP: &str = "no app connected";
pub(super) const APP_WENT_AWAY: &str = "the app went away";
pub(super) const APP_DID_NOT_ANSWER: &str = "the app did not answer";

/// An answer, or the line the cli prints.
pub(crate) type Answer<T> = Result<T, String>;

/// The lock is held for a map update only.
pub(crate) struct Requests<T> {
    next: AtomicU64,
    waiting: std::sync::Mutex<HashMap<u64, Waiting<T>>>,
}

struct Waiting<T> {
    /// The app connection the request was pushed to.
    generation: u64,
    answer: oneshot::Sender<Answer<T>>,
}

impl<T> Default for Requests<T> {
    fn default() -> Self {
        Requests { next: AtomicU64::default(), waiting: std::sync::Mutex::default() }
    }
}

impl<T> Requests<T> {
    pub(super) fn wait(&self, generation: u64) -> (u64, oneshot::Receiver<Answer<T>>) {
        let req_id = self.next.fetch_add(1, Ordering::Relaxed);
        let (answer, rx) = oneshot::channel();
        self.waiting.lock().expect("requests lock").insert(req_id, Waiting { generation, answer });
        (req_id, rx)
    }

    /// The request `request(req_id)` pushed to the app in `app`, and its
    /// answer by `deadline`, which also bounds the push.
    pub(super) async fn forward(
        &self,
        app: &Mutex<Option<AppSlot>>,
        deadline: Instant,
        request: impl FnOnce(u64) -> Msg,
    ) -> Answer<T> {
        // Under the app lock: the request belongs to the connection it is
        // pushed to, which `install_app` and `remove_app` end with the lock held.
        let (req_id, rx, tx) = {
            let slot = app.lock().await;
            let Some(slot) = slot.as_ref() else { return Err(NO_APP.into()) };
            let (req_id, rx) = self.wait(slot.generation);
            (req_id, rx, slot.tx.clone())
        };
        let answer = async {
            if tx.send(request(req_id)).await.is_err() {
                return Err(NO_APP.to_string());
            }
            rx.await.unwrap_or_else(|_| Err(APP_WENT_AWAY.into()))
        };
        let answer = tokio::time::timeout_at(deadline, answer).await.unwrap_or_else(|_| Err(APP_DID_NOT_ANSWER.into()));
        // A no-op after an answer, which took the request.
        self.take(req_id);
        answer
    }

    pub(super) fn take(&self, req_id: u64) -> Option<oneshot::Sender<Answer<T>>> {
        self.waiting.lock().expect("requests lock").remove(&req_id).map(|w| w.answer)
    }

    #[cfg(test)]
    pub(super) fn waiting(&self) -> usize {
        self.waiting.lock().expect("requests lock").len()
    }

    /// Ends each request pushed to the connection `generation`.
    pub(crate) fn app_gone(&self, generation: u64) {
        let gone: Vec<Waiting<T>> = self
            .waiting
            .lock()
            .expect("requests lock")
            .extract_if(|_, w| w.generation == generation)
            .map(|(_, w)| w)
            .collect();
        for w in gone {
            let _ = w.answer.send(Err(APP_WENT_AWAY.into()));
        }
    }
}
