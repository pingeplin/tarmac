//! The requests that the daemon forwarded to the app and that wait for its
//! answer, by `req_id`, each tied to the app connection it was pushed to.

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};

use tokio::sync::oneshot;

pub(super) const APP_WENT_AWAY: &str = "the app went away";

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
        let req_id = self.next.fetch_add(1, Ordering::Relaxed) + 1;
        let (answer, rx) = oneshot::channel();
        self.waiting.lock().expect("requests lock").insert(req_id, Waiting { generation, answer });
        (req_id, rx)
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
