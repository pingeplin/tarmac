---
name: agent-brief
description: Write the brief for a subagent (or a parallel agent) that works in the Tarmac repo — the HARD RULES block that keeps it away from the user's installed Tarmac, what to give it so it starts from the right tree, and the checks to run after it returns. Use every time you spawn an agent that builds, tests, runs a dev app, verifies, reviews or edits in this repo, and when an agent's report seems to contradict the tree.
---

# Briefing a subagent in this repo

A subagent knows only its brief. The rules in `AGENTS.md` (*Dev builds and the
installed Tarmac*) do not reach it unless you copy them in. The user's installed
Tarmac runs on the same machine, and its daemon owns real terminals — maybe the
one your own session runs in.

## The HARD RULES block

Paste this block into every brief, and add the lines for the agent's task.

```
HARD RULES
- Never kill a process by name (pkill, killall, kill $(pgrep …)). To stop a dev
  daemon: make kill-daemon (DEV_DIR=… for your channel). If a stop is refused,
  do not route around it: report the pid and the binary path.
- Never execute a tarmacd binary yourself, and never execute a file under
  core/target/*/deps/. A daemon starts only through the test harness
  (TestDaemon::start(), which pins socket and state to a temp dir). Run Rust
  tests only with cargo test or make targets.
- Never launch a built app or a release binary without TARMAC_SOCKET,
  TARMAC_STATE and TARMAC_CONFIG_DIR pinned. Use make run.
- Use your own dev channel: make run DEV_DIR=<your dir>. Never edit
  .dev/state.json. Stop the daemon (make kill-daemon DEV_DIR=…) before you
  remove that dir or a worktree.
- Never create a file name that is not valid UTF-8 on disk, and never mount a
  disk image under a folder a daemon watches: an installed Tarmac older than
  0.20.1 aborts on it.
- Work in your own worktree. Write no file in the main checkout (mind
  redirections such as `>0`). Temp files go in one `mktemp -d` directory, and
  remove only that directory — never delete by glob in a shared directory.
- Before any global-point click, wheel or key, follow the gui-qa skill
  (window owner check, no Control-only wheel, no activate(ignoringOtherApps:)).
- End your report with the output of:
    ps -axo pid=,command= | grep '[t]armacd'
    git worktree list
    git -C <main checkout> status --short
```

## Give it the right starting point

- **An agent with `isolation: "worktree"` starts at the tip of the default
  branch**, not at your HEAD. If its work depends on a commit you have not
  pushed (a spec), tell it to run `git merge --ff-only <sha>` first, or to read
  the file at its absolute path in your checkout. Such worktrees land in
  `.claude/worktrees/agent-<id>` and are locked: after you take their commits,
  `git worktree unlock`, `git worktree remove --force`, and delete the
  `worktree-agent-<id>` branch. Each one needs `app/Vendor/` (`make ghostty-vt`).
- **Give a verifier or an evaluator a baseline.** Do not let it read files you
  are still editing: it reports your half-applied state as findings. Wait for it
  before you edit, or commit first and give it the range (`<base>..HEAD`) or the
  SHA ("verify against `git show <sha>:<path>`").
- **A verifier gets the symptom and the method, not your hypothesis.** An agent
  told what you believe tends to confirm it.
- **A design mockup that the agent cannot open**: put its numbers in the brief
  (column widths, gaps, alignment, colours) and compare a live capture with the
  mockup yourself before the merge. Check the rendered mockup, not only its CSS
  intent.

## Task-specific lines

- **Swift changes, tests included:** the verify list must have `make fmt-check`,
  `make lint ONLY=swift` and `make lint ONLY=swiftc`. No hook and not
  `make test` runs the compiler lint, and its CI job is required.
- **Edits in the `TarmacApp` shell** have no unit tests, so a green suite proves
  nothing there: tell the agent to read its final diff again against the
  original, and to open the changed window once in a live `make run`.
- **Rust changes:** run `make mutants` before the review, and report survivors.
- **A refactor:** interfaces may change, the behaviour that the test scenarios
  describe may not. Give the baseline pass counts, keep integration suites
  untouched, and ask for every changed assertion by name with its reason.
- **A run with terminal cards**: a dev channel's terminal starts the user's real
  login shell, with the user's real start-up files. Shell start-up code that
  updates itself or fetches runs for real. Ask the agent to say how the dev shell
  started, and never accept "nothing left the machine" from a run that had a
  terminal card.
- **Heavy work in parallel**: verifiers, per-worktree cargo builds and a dev app
  at the same time have used up the memory of a development Mac. While a dev app
  is up for a hand test, run them one after the other.

- **Checking the environment of a shell the daemon spawned**: `ps eww -p <pid>`
  does not show it on macOS. Write an integration test that spawns a terminal
  through the daemon and reads its output back, as
  `core/crates/tarmacd/tests/cjk_locale_integration.rs` does.

## After it returns

1. Run the three commands of the HARD RULES block yourself, before you build or
   run anything. A `tarmacd` you did not start, a worktree left over or a stray
   file in the main checkout is a finding.
2. If the run had terminal cards, check what the shell start-up changed (for
   example, the reflog of a shell framework's git checkout).
3. A number in the report is not yet the size of a problem: see the `knockout`
   skill, *Numbers that someone will decide on*.
4. Text that will go public (issue, PR, commit, spec): the repository is public.
   Check it for home paths, user names, account emails and the names of the
   user's other local projects before it is sent.
