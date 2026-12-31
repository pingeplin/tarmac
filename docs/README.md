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

`make docs-check` runs deterministic tripwires only, never judging prose; its
rules are listed at the top of `scripts/docs-check.mjs`.

CI is in `.github/workflows/`. The `Protect main` ruleset requires the
checks it lists, takes changes only by pull request, keeps history linear,
refuses force-pushes and deletion, and has no bypass actors: if CI itself is
broken, relax the ruleset in the repo settings. The `checks` skill says what
each check does.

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
| [`designs/2612.0005_dmg_install_and_in_app_updates.md`](designs/2612.0005_dmg_install_and_in_app_updates.md) | Install from the DMG, link the CLI from a menu item, update in the app with Sparkle, retire the Homebrew tap (#619). Approved. The release plumbing and the update notice are built; the CLI menu item, the DMG window and the end of the tap are not. |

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
- `.blueprint/specs/` (repo root) — the per-issue implementation specs the design records are derived from. Same rule: historical.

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
