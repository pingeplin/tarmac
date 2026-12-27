# Tarmac dev workflow

> **Doc status: ACTIVE** — normative. Docs index: [`README.md`](README.md).

## Issues

An issue is the unit of work. Title mirrors Conventional Commits so one
vocabulary spans issues, commits, and PRs.

- **Title:** `type(scope): summary` — the `type` and `scope` set of commits
  (`feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `chore`; `release` is for
  a version bump only). Scope optional.
  - `fix(board): close button on doc card is a no-op`
  - `feat: editable doc cards`
- **Labels:** keep the default `bug` / `enhancement` / `documentation` set for
  filtering. The title prefix is the source of truth for *type*; labels are for
  triage views.
- **Body:** use the templates in `.github/ISSUE_TEMPLATE/`. For bugs, lead with
  the **observed OS fact** — Tarmac's invariant is that every on-screen mark is
  backed by an observable fact, so a good bug report names the fact that's wrong
  (process state, mtime, socket call, bell, exit) and what was expected.

## Branches

`type/N-slug` — Conventional type, issue number, short kebab slug.

```
fix/34-doc-card-close
feat/40-editable-docs
chore/41-cask-bump
```

- `type` and `slug` come from the issue title; `N` is the issue number.
- Never work directly on `main`. One branch per issue. The `commit-msg` hook
  refuses a commit on `main`; a merge, a cherry-pick or revert that git
  finishes, a rebase and the first commit of a repository are not refused. A
  release is run from `main`, but `scripts/release.sh` commits the version bump
  on a `release-x.y.z` branch and lands it by PR.

## Worktrees

One worktree per in-flight issue, so an agent can churn on `fix/34` while `main`
stays clean — this is the parallel-agent workflow Tarmac is built for.

- **Location:** sibling to the repo, **outside** the working tree:
  `../tarmac-worktrees/34-doc-card-close/`. Keeping them outside avoids the
  daemon's `notify` watcher and cargo discovering sibling copies.
- **Branch name == dir slug.** Created together.
- `make run` in a worktree pins its own socket and state under that
  worktree's `.dev/`, so worktrees never share a daemon.
- **Lifecycle:** `git worktree add` on start; `git worktree remove` after the PR
  merges. Run `git worktree prune` if a dir was deleted manually.
- Worktrees are optional for small fixes — a plain branch is fine. Reach for a
  worktree when something else is occupying `main` or an agent runs unattended.

## Commits

Conventional Commits (whole history conforms): `type(scope): summary`. End the
message with **two trailers**: the DCO `Signed-off-by:` that `CONTRIBUTING.md`
requires (`git commit -s`), and the `Co-Authored-By:` the repo uses for
attribution.

Hooks and CI hold the form (the `checks` skill). The squash merge makes the
PR title the subject, so CI holds the title to the same rule.

`make test` must pass first; see the [`coding-style` skill](../.agents/skills/coding-style/SKILL.md) for the TDD
workflow it gates. For a change to Rust, run `make mutants` before the review
(the `checks` skill).

## PRs

- Open with `gh pr create`; body includes `Closes #N` so the merge closes the
  issue automatically, or `Refs #N` when the PR is one part of the issue.
- **Squash-merge**, keeping the `(#N)` suffix GitHub appends. The squashed
  commit subject should itself be a valid Conventional Commit.
- `.github/workflows/pr.yml` (job `pr-check`, `scripts/check/pr.mjs`) refuses
  a title that is not `type(scope): summary` or that ends in its own `(#N)`, a
  body with no `Closes #N` or `Refs #N` (GitHub's other closing keywords count;
  text in an HTML comment does not), and a branch that is not `type/N-slug`. The
  release PR of `scripts/release.sh` (branch `release-x.y.z`, title
  `release: …`) needs no issue line and no such branch.
- A GitHub "Revert" PR (branch `revert-N-…`, title `Revert "…"`) does not pass:
  open the revert as `fix: revert …` from a `type/N-slug` branch.
- After merge: delete the branch and `git worktree remove` the worktree.
