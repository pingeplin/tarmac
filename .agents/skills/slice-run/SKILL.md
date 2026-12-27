---
name: slice-run
description: Run a multi-slice plan on your own from issue to merge — the steps of each slice, who approves a design or a spec, the independent verification loop, when to merge, what the owner gets at each gate (a spec brief with its scenarios, a handoff doc per slice). Use when the owner hands over a plan of several slices, says to keep going without them, or asks for a slice to be verified, and before you present a spec or a report to the owner.
---

# Running a multi-slice plan

The owner hands over a plan and wants it to keep moving without them, with a
record they can read afterwards. An **advisor** is a second agent, chosen by the
owner, that you ask for a decision. Work per issue still holds (`docs/workflow.md`).

## Each slice, in order

1. **Issue.** One per feature or slice series (`Refs`/`Closes`:
   `docs/workflow.md`, *PRs*).
2. **Worktree** (`start` skill), never `main`.
3. **Spec**, reviewed by its evaluator (a spec reviewer). If the slice has no
   spec, write one.
4. **Implementation, test first** (`coding-style` skill).
5. **Referee**: a fresh reviewer against the spec (`/verify`).
6. **A cleanup pass** for reuse and simplification (`/simplify` in Claude Code)
   at least once before the PR, docs PRs too.
7. **PR**, then **CI**. When green, merge (`land-pr` skill) and start the next
   slice without asking.
8. **Handoff doc** for the owner (below).

## Who decides

- **A design or a spec is approved** when its evaluator and an independent
  advisor both find no problem. Record that in the doc's `Status` line, then
  implement. Do not wait for the owner.
- **An open decision** goes to the advisor first. Follow a clear answer. Bring it
  to the owner only when the advisor says it needs them, or when it changes the
  agreed direction. Record each decision with its reason.
- **A refactor** follows `coding-style` §1.3 item 5. A behaviour no test covers
  (lock order, race window) is behaviour too; a fix found on the way is a
  separate, test-first change.

## The verification loop

After an agent's report — spec, design, implementation, issue or PR text — start
a **fresh-context reviewer** before anything is applied or shown to the owner.

- Brief it per the `agent-brief` skill; it reports each discrepancy with
  `file:line` or `gh` evidence.
- Fix, then run the reviewer again on the new diff. **Stop only when it reports
  nothing**, or every remaining nit is accepted out loud. "Verified, with N open
  findings" is not done.
- Sort every "not verified" item per the `knockout` skill, *"Not verified" is
  a short list*.

## What the owner gets

- **At a spec gate:** each scenario's title, a one-line Given/When/Then, and
  whether it is automated (which suite) or QA. Take the titles from the spec
  file, not from an agent's summary. Group by area.
- **After each slice:** a handoff doc: what was built, the decisions made and
  why, how the parts work together, what was found and fixed, what is still not
  verified, and what needs the owner.
- **When the owner is away:** keep the loop going for work that needs no
  product judgment, up to a PR. If a step needs an interactive approval, stop
  that thread there. A PR is outward-facing: do this
  only for the work the owner named.
