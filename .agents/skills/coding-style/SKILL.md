---
name: coding-style
description: Tarmac's coding style and mandatory TDD — red, green, refactor; where a failing test goes; the closed list of TDD exceptions and what each owes in the PR; and the rules for Rust and Swift that no tool holds. Use before you write or change Rust or Swift code or a test in this repo, when you decide where a decision or a test belongs, and before you open a PR.
---

# Tarmac — coding style & TDD

Normative: the rules new code on `main` is held to. See
[`docs/workflow.md`](../../../docs/workflow.md) for issue → branch → commit → PR
mechanics. `AGENTS.md` carries the summary every agent session loads. This is
the reference behind it: the rules you cannot infer from the summary, each
anchored to code that already does it. Rules bind **new code**; where the tree
predates a rule, that is said inline. What each check does, and where its rules
are, is in the `checks` skill.

Read this file whole. Read a reference file when the task needs it:

| Section | File | Read it when you… |
| --- | --- | --- |
| §1 TDD, §5 Traps, §6 Before the PR | this file | write any code or test |
| §1.1 Where the red test goes, §1.2 The kit-extraction rule, §1.3 Exceptions | `references/tests.md` | add a test, change the `TarmacApp` shell, or claim a TDD exception |
| §2 Style — everywhere | `references/general.md` | write or change code in any language |
| §3 Style — Rust | `references/rust.md` | write or change Rust |
| §4 Style — Swift | `references/swift.md` | write or change Swift |

## 1. TDD is mandatory

**Red → green → refactor.** Write the failing test first, watch it fail, make it
pass with the smallest change, then clean up under a green suite. A PR whose test
was written after the code it tests is not done, even if the suite is green.

**Red means observed-red, for the reason you predicted.** Run the new test
against the unmodified tree and read the failure. A test that passes before your
change tests something else that happened to be true.

Test-first fails to *compile* or resolve before it ever fails an assertion, and
that is not yet red. Introduce the symbol under test as a stub — `todo!()` in
Rust, a function returning a placeholder in Swift — then observe the assertion
fail. The stub is for the red phase only: `cargo test` runs it, and `make lint`
and CI (`clippy::todo`) fail while one is left. Run just the test you
are driving:

| Suite | Command (from the repo root) |
| --- | --- |
| Rust | `cd core && cargo test -p <crate> <name>` — `<crate>` is `tarmacd`, `tarmac-protocol`, or `tarmac-cli`; the wrong one reports a green "0 passed" |
| Swift | `cd app && swift test --filter <target>.<class>` (or `<target>.<class>/<test>`) — `<target>` is `TarmacKitTests` or `TarmacTermTests`, e.g. `swift test --filter TarmacKitTests.KeyLadderTests`. The package needs `make ghostty-vt` once first |

**Green means the smallest change that turns it green** — not the change you
already had in mind. **Refactor only under green**, and change structure or
behaviour, never both in one step.

**A test that would still pass if the behaviour were wrong does not count.** Ask
of each behaviour: what is the smallest change that breaks it, and would this
test catch it?

## 5. Traps

- **Two codecs.** A wire change that passes `cargo test` is half done: the Swift
  codec carries its own copy of every conformance vector, and `make test` runs
  both.
- **`swift test` needs `app/Vendor/`.** It is gitignored; until `make
  ghostty-vt` has staged it the package does not resolve, whatever you changed.
- **A wrong `cargo test -p` or `--filter` is green.** Both report zero tests run
  as a pass. Read the count.
- **Docs are gated.** `make docs-check` enforces the banner, link integrity, and
  that an ACTIVE doc or a project skill names no path that does not exist, and
  that an ACTIVE or PROPOSED doc is linked from the index. See
  [`docs/README.md`](../../../docs/README.md).

## 6. Before the PR

1. The test you added was **seen failing** before the code that makes it pass —
   or the change is on the exception list and you have discharged what §1.3 owes
   it.
2. `make test` passes (docs-check, arch-check, the check scripts' tests and both
   suites), and
   `make fmt-check` and `make lint` (Rust, Swift, and the Swift compiler's
   warnings) report nothing.
3. Commits are Conventional and carry both trailers named in
   [`docs/workflow.md`](../../../docs/workflow.md) — the DCO `Signed-off-by:` and `Co-Authored-By:`.
   `make dco-check` verifies the branch.
4. The PR body says `Closes #N`.
