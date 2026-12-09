# Tarmac — coding style: Rust

Part of the `coding-style` skill (`../SKILL.md`).

## 3. Style — Rust

- **Errors follow the crate's role.** `tarmacd` returns `anyhow::Result` from
  fallible top-level and setup functions. `tarmac-cli` returns string
  errors, or a small local enum where the caller must distinguish cases
  (`NoHandshake` in `core/crates/tarmac-cli/src/daemon.rs`). `tarmac-protocol`
  exposes precise library types — `io::Result` for framing, `rmp_serde`'s own
  error types for the codec. There is no repo-wide error enum, and no
  `thiserror`: `make arch-check` refuses the dependency. Do not introduce an
  error enum for a single call site.
- **Never `.unwrap()` in `tarmacd` production code.** Where a failure is
  genuinely impossible, say why in a short lowercase string:
  `.expect("active board present")`, `.expect("watcher lock")`. Reserve
  `.unwrap()` for tests. (`clippy::unwrap_used`, on `tarmacd` only; a `#[test]`
  function, a `#[cfg(test)]` module and the integration tests are exempt, a
  `#[cfg(all(test, …))]` module is not.)
- **`let _ =` only for best-effort work** — a channel send whose receiver may be
  gone, cleanup on the way out. Never to silence a failure that matters.
- **Ids are `String` aliases, not newtypes** — `pub type BoardId = String;` in
  `core/crates/tarmacd/src/boards.rs`. Do not add a trait to get a seam for
  mocking either: the integration harness spawns the real daemon instead. A
  trait is for a part that the design means to replace. `WakeSource` in
  `core/crates/tarmacd/src/watch.rs` is the one there is: what wakes the daemon
  can change with no change to the rest (#258). Its tests use an implementation
  that never wakes; that follows from the seam and is not the reason for it.
- **Getters read as nouns** (`active_board`, `state_path`) — no `get_` prefix.
  Mutators read as verbs (`apply_layout`, `acquire_watch`, `mark_dirty`).
- **`std::sync::Mutex` must never span an `.await`** — lock, do the synchronous
  thing, drop; clone what the slow call needs first. `tokio::sync::Mutex` may be
  held across `.await`. The full rule, and why it is load-bearing, is in
  [`docs/architecture.md`](../../../../docs/architecture.md) (*Lock discipline*).
  (`clippy::await_holding_lock` sees a guard bound to a local, also one a helper
  returned. It does **not** see a guard stored in a struct field, so that case
  is still yours to check.)
- **Logging follows the binary's lifetime.** The long-running daemon uses
  `tracing` (`debug!`/`info!`/`warn!`/`error!`). The short-lived CLI writes
  results to stdout unprefixed and errors to stderr prefixed `tarmac: ` — a
  usage or help block printed to stderr keeps its own formatting. The protocol
  crate logs nothing. (`clippy::print_stdout` and `clippy::print_stderr`, on
  `tarmacd` and `tarmac-protocol`.)
- **Name test functions as sentences** — `respects_posix_precedence_lc_all_over_lang`,
  not a `test_` prefix. Integration tests drive a real daemon over a real socket
  through `core/crates/tarmacd/tests/common/mod.rs`; add helpers to the file of
  their subject beside it rather than re-implementing a handshake.
