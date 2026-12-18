//! The secret broker (spec 2612.0004): `tarmac secret run` and `list` get
//! values and listings from a password manager through one long-lived helper
//! process for each terminal, which holds the manager's authorization.

pub(crate) mod broker;
pub(crate) mod helper;
pub(crate) mod log;
pub(crate) mod onepassword;
pub(crate) mod waits;

use std::path::PathBuf;
use std::time::Duration;

use tarmac_protocol::SecretValue;

/// Whether terminal `term_id` may ask for `refs` (D3): this version keeps no
/// list of allowed items, so the answer is yes. A later list decides here.
pub(crate) fn allowed(_term_id: &str, _refs: &[String]) -> bool {
    true
}

/// The password manager's backend: 1Password is the only one (D6), and no
/// other code chooses it.
pub(crate) fn backend() -> &'static dyn SecretBackend {
    &onepassword::OnePassword
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Verb {
    Run,
    List,
}

/// Why a call of a password manager's CLI gave no output.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) enum CallError {
    /// No program at any of these paths.
    NotFound(Vec<PathBuf>),
    /// It ended with a failure; the last line of its stderr.
    Failed(String),
    /// It was ended at this limit.
    TimedOut(Duration),
    /// It was ended because its request was cancelled.
    Cancelled,
}

/// One call of a password manager's CLI, which the helper starts, bounds in
/// time, can end, and waits for: the arguments and the bytes for its stdin.
pub(crate) trait Call {
    fn call(&mut self, args: &[&str], stdin: Option<&[u8]>) -> Result<Vec<u8>, CallError>;
}

/// A password manager. The owner means to add others (design 2612.0004,
/// *Backends*), so this is a seam by design. Each error is the line the
/// client gets.
pub(crate) trait SecretBackend {
    /// The name the client's errors and the card's mark show.
    fn name(&self) -> &'static str;
    /// Refuses before any call what the backend does not take.
    fn check(&self, verb: Verb, refs: &[String]) -> Result<(), String>;
    /// One value for each reference, in order.
    fn get(&self, refs: &[String], op: &mut dyn Call) -> Result<Vec<SecretValue>, String>;
    /// The rows that `reference` lists; `None` lists the vaults.
    fn list(&self, reference: Option<&str>, op: &mut dyn Call) -> Result<Vec<Vec<String>>, String>;
}
