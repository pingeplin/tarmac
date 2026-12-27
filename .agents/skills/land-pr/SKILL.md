---
name: land-pr
description: Take a Tarmac pull request from "pushed" to "merged" — read a CI failure correctly (macOS runner capacity vs a real failure), update a branch that is behind main without losing the DCO sign-off, rescue a stacked PR after its base was squash-merged, and clean up after the merge. Use when CI is red or stuck, when a PR is behind main or conflicts, before you push again to a pushed branch, when you merge, and before you remove a worktree.
---

# From an open PR to the merge

`docs/workflow.md` (*PRs*) has the rules for the title, the body and the branch.
This skill is what happens after the push.

## Before the push

- **Swift change (tests included): run `make lint ONLY=swiftc`** (about 22 s),
  with `make fmt-check` and `make lint ONLY=swift`. No hook and not `make test`
  runs the compiler lint, and `lint (swiftc)` is a step of the required
  `macOS checks` job: a new warning in a test file has failed a PR after every
  local check passed.
- **Rust change: run `make mutants`** and handle every survivor.
- **Sign-off from the git identity.** Use `git commit -s`, or write the
  `Signed-off-by:` line by hand from `git config user.name` and
  `git config user.email` (this keeps it above other trailers). Never use another
  address, such as the one an agent session shows, and never use both forms in
  one commit: that gives two sign-offs. `make dco-check` checks the branch.
- **Public text.** The repository is public. Before `gh issue create|edit`,
  `gh pr create|edit` or a commit, check the text for home paths (`/Users/`,
  `~/`), account emails and the names of other local projects or their files.
  GitHub keeps the first version of an edited body in its history.
- **Keep two or three PRs open at most.** More fill the macOS runner queue, and
  jobs have waited an hour.

## A red or stuck CI job

`gh pr checks` lists a cancelled job as `fail`. Before you call a failure real,
read the job's annotations:

```
gh api repos/{owner}/{repo}/check-runs/<job id>/annotations
```

If it says `The job was not acquired by Runner of type hosted even after multiple attempts`
(often with a notice about macOS arm64 capacity), the job's `conclusion` is
`cancelled` and its `runner_name` is empty: it is GitHub's capacity, not the
code. Run `gh run rerun <run id> --failed`, and give the raw message in the
report, not a guess. Ubuntu jobs have not been hit. There is deliberately no
workflow that reruns such jobs by itself; keep the number of macOS jobs low.

The CI layout: `fmt (swift)` and `lint (swift)` run on Ubuntu in a `swift:6.3-noble`
container; `macOS checks` runs `lint (swiftc)`, `lint (rust)` and the tests of the
check scripts. For `mutants`, the Ubuntu job `mutants (how many shards)` counts the
mutants in the diff, zero to four macOS jobs `mutants (rust, in diff, shard)`
share them, and the Ubuntu job `mutants (rust, in diff)` is the verdict and the
required check. The verdict is red also when a shard was cancelled because no
runner was free: read the shard's annotations as above, and
`gh run rerun <run id> --failed` runs that shard and the verdict again. A
survivor is in the summary on the run's page. The check scripts
cannot run in a Linux container as they are (root reads files with mode 000,
and GNU make 4 adds "Leaving directory" lines to `make -n`).

## A branch that is behind `main`

The `Protect main` ruleset does **not** require a branch to be up to date: a PR
whose required checks are green merges even when it is behind. The `push: main`
runs of `test.yml` and `lint.yml` catch a semantic conflict between two PRs that
were each green, after the merge. So:

- After you merge several PRs in a row, watch the `main` runs of the last merge
  commit (`gh run list --branch main --commit <sha>`) and report the result.
- Before you merge the second of two PRs that touch related logic, update it and
  let CI run again.

To update a branch:

```
git merge --signoff origin/main
git push
```

- Do not use GitHub's "Update branch" button: its merge commit has no
  `Signed-off-by:`, and the DCO check refuses it.
- **Never amend or rebase a pushed branch.** The next push is then a
  non-fast-forward, and a force push is refused. Add a new commit (or
  `git reset --soft <remote tip>`, then commit); the squash merge hides it. A
  branch that was never pushed may still be rebased.
- If `origin/main` may be stale, refresh it explicitly
  (`git fetch origin main:refs/remotes/origin/main`). A `git pull` from a URL
  does not move the remote-tracking ref, and a worktree made from it later
  starts at an old commit.

## A stacked PR after its base was squash-merged

A squash merge breaks the ancestry, so `git merge --signoff origin/main` in the
stacked branch can conflict although the content matches. **Do not take the
stacked side** (`checkout --ours`): if the base PR got commits after the stack
branched, they are silently dropped.

1. In a scratch worktree at the new `main`, `git cherry-pick` the stacked PR's
   own commits, and note the resulting tree `C` (`git rev-parse HEAD^{tree}`).
2. In the PR's worktree: `git merge --signoff --no-edit origin/main`, then
   `git read-tree -u --reset C`.
3. Check that `git write-tree` prints `C`, commit, and push (no force).

The result is exactly `main` plus the PR's own change, with the DCO intact.

## The merge and after

- Squash-merge, keeping the `(#N)` suffix (`gh pr merge <N> --squash`).
- **Read the PR state after `gh pr merge`** (`gh pr view <N> --json state`): a
  failed required check leaves the PR open. Remove the worktree only when it says
  `MERGED`.
- The repository deletes the remote branch on merge. Remove the local branch and
  the worktree; stop the worktree's dev daemon first (`make kill-daemon`), or it
  is left running with no tree under it.
