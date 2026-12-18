//! Which terminals have a request that waits for the password manager, and
//! which of them the app was told of (spec 2612.0004, D13). Pure: the caller
//! pushes `term_secret` when a method says so, under the same lock.

use std::collections::HashMap;

#[derive(Default)]
pub(crate) struct Waits(HashMap<String, Wait>);

struct Wait {
    open: usize,
    marked: bool,
}

impl Waits {
    /// A request of `term_id` begins to wait.
    pub(crate) fn begin(&mut self, term_id: &str) {
        self.0.entry(term_id.to_string()).or_insert(Wait { open: 0, marked: false }).open += 1;
    }

    /// A request of `term_id` has waited `SECRET_MARK_AFTER`. True when the
    /// app is to be told that the terminal waits: the first time only.
    pub(crate) fn mark(&mut self, term_id: &str) -> bool {
        self.0.get_mut(term_id).is_some_and(|wait| !std::mem::replace(&mut wait.marked, true))
    }

    /// A request of `term_id` has its answer. True when the app is to be told
    /// that the terminal no longer waits: no request of it waits, and the
    /// app was told that it did.
    pub(crate) fn end(&mut self, term_id: &str) -> bool {
        let Some(wait) = self.0.get_mut(term_id) else { return false };
        wait.open -= 1;
        if wait.open > 0 {
            return false;
        }
        self.0.remove(term_id).is_some_and(|wait| wait.marked)
    }

    /// The terminals the app was told of, for an app that connects.
    pub(crate) fn marked(&self) -> Vec<String> {
        self.0.iter().filter(|(_, wait)| wait.marked).map(|(term_id, _)| term_id.clone()).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// "Waiting request marks its card" and "Fast request sends no mark".
    #[test]
    fn a_marked_wait_is_cleared_at_its_end_and_an_unmarked_one_is_not() {
        let mut waits = Waits::default();
        waits.begin("t");
        assert!(waits.mark("t"));
        assert_eq!(waits.marked(), vec!["t".to_string()]);
        assert!(waits.end("t"));
        assert!(waits.marked().is_empty());
        waits.begin("t");
        assert!(!waits.end("t"), "a fast request was never marked");
    }

    /// "Mark stays while a request of the terminal waits".
    #[test]
    fn the_mark_stays_while_another_request_waits() {
        let mut waits = Waits::default();
        waits.begin("t");
        waits.begin("t");
        assert!(waits.mark("t"));
        assert!(!waits.mark("t"), "told once");
        assert!(!waits.end("t"));
        assert_eq!(waits.marked(), vec!["t".to_string()]);
        assert!(waits.end("t"));
    }

    #[test]
    fn terminals_wait_apart() {
        let mut waits = Waits::default();
        waits.begin("a");
        waits.begin("b");
        assert!(waits.mark("a"));
        assert!(!waits.end("b"));
        assert_eq!(waits.marked(), vec!["a".to_string()]);
    }
}
