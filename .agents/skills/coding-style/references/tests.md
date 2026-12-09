# Tarmac — coding style: tests and TDD exceptions

Part of the `coding-style` skill (`../SKILL.md`).

## 1.1 Where the red test goes

Pick the innermost layer that can express the failure.

| The change is… | The failing test goes… |
| --- | --- |
| A pure decision, transform, or rule in Rust | `#[cfg(test)] mod tests` at the **bottom of the same file** — `core/crates/tarmacd/src/boards.rs`, `core/crates/tarmacd/src/term.rs`. Two exceptions: the tests of `core/crates/tarmac-protocol/src/lib.rs` are in `core/crates/tarmac-protocol/src/tests.rs`, and those of `core/crates/tarmacd/src/state.rs` are in `core/crates/tarmacd/src/state/tests/`, one file per subject. A test double or helper that tests of two modules share goes in `core/crates/tarmacd/src/fixtures.rs` |
| Daemon behaviour observable over the socket | a suite in `core/crates/tarmacd/tests/` (`boards_integration.rs`, `restore_integration.rs`, …), built on the real-daemon harness in `core/crates/tarmacd/tests/common/mod.rs` |
| The wire contract | `core/crates/tarmac-protocol/src/tests.rs` — a new conformance vector, byte-exact — **and** the same vector in `app/Tests/TarmacKitTests/ConformanceTests.swift`, with the Rust encoder's bytes for the new frame in `app/Tests/TarmacKitTests/RustEncoderParityTests.swift`. Never edit an existing one; see the additive-only rule in [`docs/protocol.md`](../../../../docs/protocol.md) |
| CLI surface (exit codes, stderr, `--help`) | `core/crates/tarmac-cli/tests/cli.rs` — spawn the real binary |
| App logic — a rule, a threshold, an ordering, a state transition, a coordinate | a module in `app/Sources/TarmacKit/` plus its paired test in `app/Tests/TarmacKitTests/` — `app/Sources/TarmacKit/ToastQueue.swift` and `app/Tests/TarmacKitTests/ToastQueueTests.swift` |
| The daemon link | `app/Tests/TarmacKitTests/DaemonClientTests.swift` — the real client against a stand-in daemon on a real Unix socket |
| The terminal card — emulation, frames, drawing, key and mouse translation | a suite in `app/Tests/TarmacTermTests/`, driving a real `TerminalEngine`; `app/Tests/TarmacTermTests/TerminalRendererTests.swift` renders into a bitmap and samples its pixels |

Name a new integration suite for its subject, not a milestone.

**A test that needs wider visibility tests the wrong thing.** If a test can
reach its target only after a production item is made more visible — `pub` or
`public`, `private` to `internal` for `@testable import`, a test-only accessor,
`#[cfg(test)]` or not — do not widen it. Find the rule the test protects and
the type that owns the data for it, move the decision there, and put the test
beside it. The structure change must stand without the test: say why in the
PR. It is production work, so it does not go into a PR that only adds tests. A
test for #239 once needed `conn::close_doc` made `pub`; it pinned the glue
between the registry and the watcher, and that misplaced rule was the cause of
#235 (both fixed in #247).

## 1.2 The kit-extraction rule

The AppKit shell — the `TarmacApp` target, everything under
`app/Sources/TarmacApp/` — is not unit-tested by design (root
[`README.md`](../../../../README.md), *Tests*). That is not a licence to skip TDD there;
it is the reason for this rule:

> When a change to the shell contains a **decision** — an ordering, a threshold,
> a predicate, a state transition, a coordinate — extract that decision into
> `TarmacKit` and TDD it there. What stays in the view or the controller is
> wiring: read state, call the pure function, apply the result.

`app/Sources/TarmacKit/ClearFreshDoc.swift` and
`app/Sources/TarmacKit/ToastQueue.swift` are that move applied to a reset rule
and queue rules; the second's header records what was left in the view layer. If you cannot name what you would extract, the change is genuinely
wiring: take the exception below and say so.

## 1.3 Exceptions — the closed list

TDD is waived only where there is no *new* decision to test:

1. **Pure presentation** — colours, fonts, spacing, animation.
2. **Thin wiring** — a handler that only forwards to an already-tested pure
   function; a closure threaded through a view.
3. **Build, packaging, and CI** — `Makefile`, `scripts/`, `packaging/`,
   `.github/workflows/`.
4. **Generated or vendored code** — the staged XCFramework and the bundled
   `marked` — and the doc set itself.
5. **A behaviour-preserving refactor** — no new test; the suite must be green
   before and after. If the refactor needs a *new* test to be safe, it is not
   behaviour-preserving: write that test first. Interfaces may change —
   signatures, module layout, type shapes — but not the wire, the integration
   suites, or the behaviour that the test scenarios describe. Adapt a unit
   test only where its call site changed, keeping the scenario it asserts.
6. **A dependency bump** — no new test; the suite must be green before and after.

Every exception owes a discharge, named in the PR body. **1 and 2** owe a
verification statement — what you exercised by hand and what you observed. **5**
owes the tests that cover the moved code, green before and after, and each
changed assertion by name with its reason; **6** owes the green suite alone.
**3** owes the build it touches: `make bundle` for the bundle path, a green CI
run for a workflow change, `make test` otherwise — the signing in
`scripts/dmg.sh` and the publishing in `scripts/release.sh` are reached only by
cutting a real release, so say what you verified there by hand. **4** owes
`make docs-check` for docs, `make test` for generated or vendored code.

Work driven by a spec in `.blueprint/specs/` owes that statement per manual
scenario, in one shape: the scenario, the build it ran against, the observed
values. A record that should outlive its PR — a checklist, or a probe page
it needs — goes in `qa/` at the repo root; the ones there from before 2026-10
were run against the Tauri app.

A spike — throwaway code proving something is possible — is exempt because it is
not shipped. Delete it and redo the work test-first.

"There is no harness for this" is a claim to check before using it.
`app/Tests/TarmacKitTests/DaemonClientTests.swift` tests the connection loop
against a daemon it fakes on a real socket;
`app/Tests/TarmacKitTests/DaemonSpawnerTests.swift` observes real child
processes; `app/Tests/TarmacTermTests/TerminalRendererTests.swift` reads pixels
back from a rendered bitmap.
