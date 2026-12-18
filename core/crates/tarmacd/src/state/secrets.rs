//! Spec 2612.0004: a cli's `secret_get` and `secret_list`, after its `ack`.
//! The caller is checked from the OS, the request is logged, and the
//! terminal's helper asks the password manager.

use std::sync::Arc;
use std::time::SystemTime;

use tarmac_protocol::{Msg, SECRET_MARK_AFTER};
use tokio::sync::mpsc;
use tokio::time::Instant;

use super::Daemon;
use crate::proc::{self, Pid};
use crate::secrets::broker::{Answer, Ask};
use crate::secrets::log::{self as audit, Who};
use crate::secrets::waits::Waits;
use crate::secrets::{Verb, allowed, backend};

const NO_REFERENCE: &str = "no op:// reference in the environment";

impl Daemon {
    /// The answer to a `secret_get` (`Verb::Run`, `refs`) or a `secret_list`
    /// (`Verb::List`, at most one ref) that arrived at `arrived` from the
    /// client `peer`. `gone` resolves when the client leaves.
    pub(crate) async fn secret(
        &self,
        peer: Option<Pid>,
        verb: Verb,
        term_id: &str,
        refs: Vec<String>,
        arrived: Instant,
        gone: impl Future<Output = ()>,
    ) -> Msg {
        let id = self.secret_log.next_id();
        let (who, placed) = self.secret_caller(peer, term_id).await;
        let refusal = placed
            .err()
            .or_else(|| (verb == Verb::Run && refs.is_empty()).then(|| NO_REFERENCE.to_string()))
            .or_else(|| backend().check(verb, &refs).err())
            .or_else(|| (!allowed(term_id, &refs)).then(|| format!("terminal {term_id} may not ask for these")));
        if let Some(reason) = refusal {
            self.log_or_warn(&audit::refused(id, now_ms(), verb, &who, &refs, &reason));
            return Msg::Err { msg: reason };
        }
        if let Err(msg) = self.secret_log.write(&audit::asked(id, now_ms(), verb, &who, &refs)) {
            return Msg::Err { msg };
        }
        let answer = self.ask_helper(term_id, verb, refs, arrived, gone).await;
        self.log_or_warn(&audit::ended(id, now_ms(), answer.is_ok()));
        match answer {
            Ok(Answer::Values(values)) => Msg::SecretOk { values },
            Ok(Answer::Rows(rows)) => Msg::SecretListOk { rows },
            Err(msg) => Msg::Err { msg },
        }
    }

    /// Writes a line whose loss does not change the answer: a refusal or an
    /// end. Only the `asked` line must be written before the request goes on.
    fn log_or_warn(&self, line: &serde_json::Value) {
        if let Err(e) = self.secret_log.write(line) {
            tracing::warn!("{e}");
        }
    }

    /// The client as the OS shows it, and whether it is in `term_id`: the
    /// walk from `peer` must arrive at the terminal's PTY child (no leader
    /// fallback). The folder is read on the gate (D24).
    async fn secret_caller(&self, peer: Option<Pid>, term_id: &str) -> (Who, Result<(), String>) {
        let argv = peer.and_then(proc::argv);
        let cwd = match peer {
            Some(pid) => self.gate.pid_cwd(pid).await.ok().flatten(),
            None => None,
        };
        let mut who = Who { term: term_id.to_string(), board: None, proc: None, cwd, argv };
        let Some(handle) = self.term(term_id).await else {
            return (who, Err(format!("unknown terminal: {term_id}")));
        };
        who.board = self.term_boards.lock().await.get(term_id).cloned();
        let Some(holder) = handle.walk_holder(peer) else {
            return (who, Err(format!("this process is not in terminal {term_id}")));
        };
        who.proc = proc::process_name(holder.pid());
        (who, Ok(()))
    }

    /// The helper's answer within the daemon's wait from `arrived`. The
    /// terminal's card is marked when the request has waited
    /// `SECRET_MARK_AFTER`, until no request of it waits.
    async fn ask_helper(
        &self,
        term_id: &str,
        verb: Verb,
        refs: Vec<String>,
        arrived: Instant,
        gone: impl Future<Output = ()>,
    ) -> Result<Answer, String> {
        let helper = self.secrets.helper(term_id)?;
        // A terminal that ended while its helper started: `term_ended` forgot
        // the helpers before this one was in the map.
        if self.term(term_id).await.is_none() {
            self.secrets.forget(term_id);
            return Err(format!("unknown terminal: {term_id}"));
        }
        let ask = match verb {
            Verb::Run => Ask::Get(refs),
            Verb::List => Ask::List(refs.into_iter().next()),
        };
        self.waits().begin(term_id);
        let asked = self.secrets.ask(term_id, &helper, ask, arrived + self.secrets.times.daemon, gone);
        tokio::pin!(asked);
        let answer = tokio::select! {
            answer = &mut asked => answer,
            () = tokio::time::sleep_until(arrived + SECRET_MARK_AFTER) => {
                self.note_wait(term_id, Waits::mark, waiting(term_id));
                asked.await
            }
        };
        self.note_wait(term_id, Waits::end, Msg::TermSecret { term_id: term_id.to_string(), waiting: None });
        answer
    }

    /// Applies `change` to `term_id`'s wait, and sends `mark` when it says so,
    /// under one lock.
    fn note_wait(&self, term_id: &str, change: fn(&mut Waits, &str) -> bool, mark: Msg) {
        let mut waits = self.waits();
        if change(&mut waits, term_id) {
            let _ = self.secret_marks.send(MarkNews::Change(mark));
        }
    }

    fn waits(&self) -> std::sync::MutexGuard<'_, Waits> {
        self.secret_waits.lock().unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// Gives the app that connected a mark for each terminal with a request
    /// that waits, on every board. It goes through the marks' own queue: sent
    /// by its caller, a mark read before a request ends could reach the app
    /// after that request's clear.
    pub(crate) fn resend_secret_marks(&self) {
        let _ = self.secret_marks.send(MarkNews::AppConnected);
    }
}

pub(crate) enum MarkNews {
    Change(Msg),
    AppConnected,
}

/// Pushes each mark in the order the requests sent it.
pub(crate) async fn push_marks(daemon: Arc<Daemon>, mut news: mpsc::UnboundedReceiver<MarkNews>) {
    while let Some(news) = news.recv().await {
        let marks = match news {
            MarkNews::Change(mark) => vec![mark],
            MarkNews::AppConnected => daemon.waits().marked().iter().map(|term_id| waiting(term_id)).collect(),
        };
        for mark in marks {
            daemon.push(mark).await;
        }
    }
}

fn waiting(term_id: &str) -> Msg {
    Msg::TermSecret { term_id: term_id.to_string(), waiting: Some(backend().name().into()) }
}

fn now_ms() -> u64 {
    crate::boards::epoch_ms(SystemTime::now())
}
