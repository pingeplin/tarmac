---
name: slice-run
description: Run a multi-slice plan on your own from issue to merge — the steps of each slice, who approves a design or a spec, the independent verification loop, when to merge, what the owner gets at each gate (a spec brief with its scenarios, a handoff doc per slice). Use when the owner hands over a plan of several slices, says to keep going without them, or asks for a slice to be verified, and before you present a spec or a report to the owner.
---

# Running a multi-slice plan

The owner hands over a plan and wants it to keep moving without them, with a
record they can read afterwards. An **advisor** is a second agent, chosen by the
owner, that you ask for a decision. Work per issue still holds (`docs/workflow.md`).

## Each slice, in order

1. **Issue.** One per feature or slice series; each slice PR says `Refs #N`, the
   last says `Closes #N`.
2. **Worktree** (`start` skill), never `main`.
3. **Spec**, with its evaluator (a spec reviewer). A slice without a spec gets one.
4. **Implementation, test first** (`coding-style` skill).
5. **Referee**: a fresh reviewer against the spec (`/verify`).
6. **A cleanup pass** for reuse and simplification (`/simplify` in Claude Code)
   at least once before the PR, docs PRs too.
7. **PR**, then **CI**. When CI is green, squash-merge with the `(#N)` suffix
   and go on to the next slice without asking (`land-pr` skill for a red or
   stuck job).
8. **Handoff doc** for the owner (below).

## Who decides

- **A design or a spec is approved** when its evaluator and an independent
  advisor both find no problem. Record that in the doc's `Status` line, then
  implement. Do not wait for the owner.
- **An open decision** goes to the advisor first. Follow a clear answer. Bring it
  to the owner only when the advisor says it needs them, or when it changes the
  agreed direction. Record each decision with its reason.
- **A refactor** may change interfaces, never the behaviour the scenarios
  describe (`coding-style` skill, `references/tests.md` §1.3 item 5). A
  behaviour that no test covers (a lock order, a race window) is behaviour too.
  A fix found on the way is a separate, test-first change.

## The verification loop

After an agent's report — spec, design, implementation, issue or PR text — start
a **fresh-context reviewer** before anything is applied or shown to the owner.

- Give it the paths, the claims to check and a fixed baseline (a SHA or a range),
  not your conclusion (`agent-brief` skill). It reports each discrepancy with
  `file:line` or `gh` evidence.
- Fix, then run the reviewer again on the new diff. **Stop only when it reports
  nothing**, or every remaining nit is accepted out loud. "Verified, with N open
  findings" is not done.
- Measure every "not verified" item the tools can reach (`knockout` skill,
  *"Not verified" is a short list*); list only what truly cannot be checked, and
  say why.

## What the owner gets

- **At a spec gate:** each scenario's title, a one-line Given/When/Then, and
  whether it is automated (which suite) or QA. Take the titles from the spec
  file, not from an agent's summary. Group by area.
- **After each slice:** a handoff doc: what was built, the decisions made and
  why, how the parts work together, what was found and fixed, what is still not
  verified, and what needs the owner.
- **When the owner is away:** keep the loop going for work that needs no
  product judgment, up to a PR. Stop cleanly on anything that waits for an
  interactive approval, and hold that thread. A PR is outward-facing: do this
  only for the work the owner named.
