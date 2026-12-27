---
name: coding-style
description: Tarmac's coding style and mandatory TDD — red, green, refactor; where a failing test goes; the closed list of TDD exceptions and what each owes in the PR; and the rules for Rust and Swift that no tool holds. Use before you write or change Rust or Swift code or a test in this repo, when you decide where a decision or a test belongs, and before you open a PR.
---

# Tarmac — coding style & TDD

Rules bind new code. What each check does is in the `checks` skill.

Read this file whole. Read a reference file when the task needs it:

| Section | File | Read it when you… |
| --- | --- | --- |
| §1 TDD, §5 Traps, §6 Before the PR | this file | write any code or test |
| §1.1 Where the red test goes, §1.2 The kit-extraction rule, §1.3 Exceptions | `references/tests.md` | add a test, change the `TarmacApp` shell, or claim a TDD exception |
| §2 Style — everywhere | `references/general.md` | write or change code in any language |
| §3 Style — Rust | `references/rust.md` | write or change Rust |
| §4 Style — Swift | `references/swift.md` | write or change Swift |

## 1. TDD is mandatory

**Red means observed-red, for the reason you predicted.**

Test-first fails to *compile* or resolve before it ever fails an assertion, and
that is not yet red. Introduce the symbol under test as a stub — `todo!()` in
Rust, a function returning a placeholder in Swift — then observe the assertion
fail. The stub is for the red phase only: `cargo test` runs it, and `make lint`
and CI (`clippy::todo`) fail while one is left. Run just the test you
are driving:

| Suite | Command (from the repo root) |
| --- | --- |
| Rust | `cd core && cargo test -p <crate> <name>` — `<crate>` is `tarmacd`, `tarmac-protocol`, or `tarmac-cli` |
| Swift | `cd app && swift test --filter <target>.<class>` (or `<target>.<class>/<test>`) — `<target>` is `TarmacKitTests` or `TarmacTermTests`, e.g. `swift test --filter TarmacKitTests.KeyLadderTests`. The package needs `make ghostty-vt` once first |

**Refactor only under green**, and change structure or behaviour, never both
in one step. **A test that would still pass if the behaviour were wrong does
not count.**

## 5. Traps

- **A wrong `cargo test -p` or `--filter` is green**: zero tests run reads as a
  pass. Read the count.

## 6. Before the PR

1. The test you added was **seen failing** before the code that makes it pass —
   or the change is on the exception list and you have discharged what §1.3 owes
   it.
2. `make test`, `make fmt-check` and `make lint` pass.
