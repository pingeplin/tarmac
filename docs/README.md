# Tarmac docs — index & classification

> **Doc status: ACTIVE** — start here.

Tarmac's docs accumulated across three UIs and five closed milestones, so a page's
*path* tells you nothing about whether it describes reality. Every doc therefore
carries a status banner under its title, and this table is the map.

## The three statuses

| Status | Means | You may |
| --- | --- | --- |
| **ACTIVE** | Describes Tarmac as it is on `main`. Kept in sync with the code. | Cite it as current behaviour. Fix it when you change the code. |
| **PROPOSED** | A design for something **not implemented**. Zero lines of it exist. | Cite it as intent. **Never** as behaviour. |
| **HISTORICAL** | A frozen record of a closed milestone or a shipped change. Describes the code *as it was then*. Not maintained. | Read it for *why* a decision was made. Never infer current behaviour. |

Grep rule: `grep -l "Doc status: ACTIVE" docs/**/*.md` is the complete set of
pages you may trust for present-tense claims.

## What is enforced

`make docs-check` (also a check on every PR, `.github/workflows/docs-check.yml`)
runs deterministic tripwires only — it never judges prose:

1. every doc carries a status banner;
2. every relative link in `docs/`, `README.md`, `AGENTS.md` and the project
   skills resolves;
3. **ACTIVE** docs and the project skills (each `.md` under
   `.agents/skills/<name>/`) may not cite a source path that doesn't exist,
   unless git ignores it (HISTORICAL docs are exempt — naming dead files is
   their job);
4. every `Msg` variant in `tarmac-protocol` appears in both `architecture.md` and
   `protocol.md`;
5. every **ACTIVE** or **PROPOSED** doc under `docs/` is linked from this page by
   its own inline link (a link to `designs/` or `archive/` covers HISTORICAL
   records only; a reference-style link or one with a title is not read);
6. `CLAUDE.md` is a symlink to `AGENTS.md`;
7. every project skill is in `.agents/skills/<name>/` (Codex and other agents
   read it there), and `.claude/skills/<name>` is a symlink to it (Claude Code
   reads it there), and no link there points at a skill that is gone. A
   Claude Code mod with no `SKILL.md` may stay in `.claude/skills/`.

On a PR it additionally *reports* (never fails) when an ACTIVE doc still names a
file the PR deleted. Prose that is merely out of date is out of scope — that
still needs a human or an agent reading the diff.

The code is enforced by a second workflow, `.github/workflows/test.yml`: the
`core` cargo suite and the app's `swift test`, both on macOS.
`.github/workflows/lint.yml` runs the formatter check (`make fmt-check`), the
Rust and Swift lints and the Swift compiler's warnings (`make lint`), the architecture check (`make arch-check`) and the tests of the check scripts; its jobs fail a pull request's run, and they block a
merge only once the ruleset lists them. `.github/workflows/mutants.yml` runs
`make mutants` on the Rust lines a pull request changed (and weekly over the
whole workspace, as a report); it too blocks a merge only once the ruleset
lists it. `.github/workflows/dco.yml` runs `scripts/dco-check.mjs` over the commits a pull
request adds, requiring the DCO sign-off `CONTRIBUTING.md` asks for.
`.github/workflows/pr.yml` (job `pr-check`) runs `scripts/check/pr.mjs` on a
pull request's title, body and branch name (`workflow.md`, *PRs*); it blocks a
merge only once the ruleset lists it.

`docs-check`, `test` and `dco` are **gates**, not just reports: the `Protect main` ruleset requires
`docs-check`, `dco-check`, `core (cargo test)` and `app (swift test)` to pass, and requires the
branch to be up to date with `main` before merging. `main` also refuses force-pushes and deletion, keeps a
linear history, and takes changes only through a pull request. There are no
bypass actors — if CI itself is broken, the way through is to relax the ruleset
in the repo settings, not to push around it.

## ACTIVE

| Doc | What it is |
| --- | --- |
| [`../README.md`](../README.md) | Product overview, status, build & run. |
| [`../AGENTS.md`](../AGENTS.md) | Agent-facing repo brief (`CLAUDE.md` is a symlink to it): architecture, build, conventions, gotchas. |
| [`architecture.md`](architecture.md) | The engineering overview. The single normative description of how Tarmac works. |
| [`protocol.md`](protocol.md) | The authoritative wire contract + frozen conformance vectors. |
| [`workflow.md`](workflow.md) | issue → branch → worktree → commit → PR conventions. |

The coding style and the mandatory TDD workflow are not a doc here: they are the
[`coding-style` skill](../.agents/skills/coding-style/SKILL.md), which an agent
loads when it writes code or tests.

### Not a doc — the agent guide and its shim

[`../core/crates/tarmac-cli/src/GUIDE.md`](../core/crates/tarmac-cli/src/GUIDE.md) explains
`tarmac open` and HTML-card authoring to a coding agent: it is what
`tarmac skill` prints.
[`../core/crates/tarmac-cli/src/SKILL.md`](../core/crates/tarmac-cli/src/SKILL.md) is the
shim `tarmac skill install` copies into an agent's skills directory, frontmatter
and all. An installed copy is never refreshed, so the shim holds no rule and,
not even in its description, names a verb other than `open` and `skill` or a
card kind; it names only uses. It tells the agent to run `tarmac skill`. A new
rule or verb goes in the guide.

They carry no status banner and are not classified here because they are
**not repo docs**: both are embedded verbatim in the CLI. Edit them as product
assets — what you write there is byte-for-byte what an agent reads, on a
machine with no checkout, so both must stay self-contained: no repo-internal
paths, no relative links.

## PROPOSED — not implemented

| Doc | What it is |
| --- | --- |
| [`proposed/v4c-editable-docs.md`](proposed/v4c-editable-docs.md) | Editable doc cards, borrowed focus, write-conflict banner. Captured from mocks; never started. Doc cards are read-only today. |

## HISTORICAL

Frozen. These pages describe two apps that no longer exist: the first
**Swift/AppKit + SwiftTerm** app, replaced by **Tauri 2 + React + xterm.js** in
#27 (2026-06-29), and that Tauri app, replaced by today's native Swift app in
2026-10 — the change recorded in
[`designs/2610.0001_native_swift_ui.md`](designs/2610.0001_native_swift_ui.md).
Today's app is Swift again and shares `app/Sources/` and some file names with
the first one, so a `.swift` path on a historical page says nothing about the
present: go by the banner, and by which toolkit the page names.

- [`archive/m0/`](archive/m0), [`archive/m1/`](archive/m1) — earliest visual cribs.
- [`archive/m3/`](archive/m3) — the "strips = boards" milestone record (`plan.md`) and its P4 design spec.
- [`archive/v4/`](archive/v4) — the v3-grid → v4-whiteboard migration plan + visual crib.
- [`designs/`](designs) — one record per shipped change (numbered `YYMM.NNNN_*` plus a few named ones). These are *change* records: accurate about the change they accompanied, not about today. A design record for a change that was investigated but **not** built lives here too and carries a PROPOSED banner — read the banner, not the directory.
- [`designs/2611.0001_html_card_data_push.md`](designs/2611.0001_html_card_data_push.md) — data pushed into a loaded HTML card: the state file (phase 1, #313), `tarmac push` (phase 2, #326) and a data file in a subdirectory (phase 3, #333, which also refuses a hidden name: decision 23) are built.
- [`designs/2611.0006_agent_reports_inbox_wait_resume.md`](designs/2611.0006_agent_reports_inbox_wait_resume.md) — `tarmac report`, the inbox, `tarmac events`/`wait`, resume after a restart and `tarmac hooks install` are built (slices 1–6); slice 7, Codex hooks (#369), is not.
- [`designs/2612.0002_capture_a_doc_card_as_png.md`](designs/2612.0002_capture_a_doc_card_as_png.md) — `tarmac capture`: a PNG of a markdown or HTML doc card for agents is built (#569).
- [`designs/2612.0004_secret_broker.md`](designs/2612.0004_secret_broker.md) — `tarmac secret run`: the daemon gets secrets from 1Password for a terminal, with one approval for each terminal. PROPOSED, not built (#586).
- `.blueprint/specs/` (repo root) — the per-issue implementation specs the design records are derived from. Same rule: historical.

## Milestone vocabulary

`M0`, `M1`, `M2`, `M3`, `v4` are **closed milestone names**, kept alive only by
archived plans; the `core/crates/tarmacd/tests/` suites that once carried them
are now named for their subject (`daemon_basics`, `restore`, `honest_signals`,
`boards`). `v4c` is a **proposal that was never started**. There is no `M4`, `M4c`,
or `v5` — if you see one, it is a hallucination or a typo for `v4c`. Work after
M3 is tracked per GitHub issue; see [`workflow.md`](workflow.md).

## When you add a doc

1. Put a status banner on line 3, right under the `#` title (the check reads
   the first 12 lines).
2. ACTIVE goes at `docs/` root; PROPOSED goes in `docs/proposed/`; a record of a
   change you just shipped goes in `docs/designs/` and is **born HISTORICAL**. A
   design record for a change you investigated but did **not** build also goes in
   `docs/designs/`, born **PROPOSED** — the banner is what classifies it, and it
   flips to HISTORICAL if the change later ships.
3. Add it to the right table above (`make docs-check` fails an ACTIVE or
   PROPOSED doc that this page does not link to).
4. When a doc stops describing reality, flip it to HISTORICAL — don't leave it
   ACTIVE and stale.
5. Run `make docs-check`.
