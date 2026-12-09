---
name: knockout
description: Find a root cause or prove that a test or a measurement can see a change — single-factor knockouts, safe undo of a knockout edit, a control arm, measuring the file watcher, and turning a "not verified" list into measurements. Use when you debug a cause you cannot see directly, when you say a test "would fail if this line were wrong" for Swift (no mutation gate), when you report a number that someone will decide on, or before you write "not verified" in a PR.
---

# Knockouts, controls and measurements

A knockout switches one suspected factor off (or back to its old form) and runs the
same observation again. If the observation changes, the factor matters. Everything
below is about keeping that conclusion true.

## One knob, one factor

A switch that changes two things produces a clean matrix and a wrong root cause,
and repeating the arms does not break the confound.

- Before you trust a matrix, list what each knob changes **transitively**,
  including values computed from it downstream. A knob that feeds a conversion
  (a division by the zoom, a rounding) is two knobs until shown otherwise.
- Add the orthogonal arm: hold the knob fixed and vary only the suspect.
  (Seen on #142: a `rootzoom` switch also made a relayed scroll delta fractional;
  the fraction was the real cause.)
- Take a reviewer's "minor" note that a knob does two jobs seriously.
- Prefer the finding that explains **every** arm, including the ones you put
  down to something else.

## Apply and undo a knockout safely

The file you knock out usually holds uncommitted work. `git checkout <file>`
restores it from `HEAD` and takes that work with it, with no warning.

1. `git add` the real implementation.
2. Apply the knockout as an unstaged edit (one line when possible).
3. Build and run.
4. `git checkout -- <file>` — this restores the **staged** version, not `HEAD`.
5. `git diff --quiet -- <file>` to confirm that only the knockout went away.

Without staging, undo by the inverse edit (the same replacement with its arguments
swapped), then `git diff <file>`.

In a script that edits a file, read the bytes first and write after:
`open(p, 'w').write(f(open(p).read()))` truncates the file before it reads it.

## Swift has no mutation gate

`make mutants` covers Rust only. To show that a Swift test holds a line, knock the
line out (a one-line change, restored from a copy or the staged version), run the
test, and see it fail. Report the knockout with the result.

To show that a change alters no generated code (a refactor that must not change
behaviour): build both trees with `swift build -c release` at one fixed path and
compare each object's disassembly, `nm -u` and the defined symbols. Run a
same-tree control first, so you know the comparison is stable. This once caught
a silent overload re-binding that no test could see.

## Always run a control

A comparison that finds "no difference" proves nothing until a control shows
that it can find one: a third build or run with one value changed on purpose
must make the result differ. This applies to pixel comparisons, PNG `cmp`,
disassembly diffs and log greps.

## Numbers that someone will decide on

A finding has two parts: the mechanism and the magnitude.

- Give the mechanism with its evidence label ("read in the code", "measured in
  process", "measured over the socket").
- Measure the magnitude again on the path the product takes before it goes into
  a question to the owner: the daemon integration harness
  (`core/crates/tarmacd/tests/common/mod.rs`) or the live app. An in-process
  probe of a board delete gave about 25 ms a directory; over the real socket it
  was about 1 ms.

## Measuring the file watcher

Measure with a file that existed **minutes** before `tarmac open`, and also
with one made just before it, as the integration harness does (`write_doc`,
then open). For a new file FSEvents repeats the `ItemCreated` flag on each
append; after a 20 s wait the flag was gone in 9 of 12 trials, after several
minutes in 40 of 40. The two cases have given different event counts before
(#258, measured with the debouncer that #266 removed). State in the result which
case you measured. How the daemon spaces its looks today is `BURST` in
`core/crates/tarmacd/src/watch.rs` and `docs::watch_loop`.

**Do not make a file name that is not valid UTF-8 on disk** while a Tarmac
daemon runs on the machine. A Tarmac older than 0.20.1 (notify 8.2) aborts on
it: the FSEvents callback panics inside an `extern "C"` function, and every
terminal the daemon owns ends. #320 fixed it, but the machine may still run an
older installed copy. Test such names in unit tests over byte arrays, and do
not mount probe disk images under a folder the daemon watches (the parent
folders of the open docs).

## "Not verified" is a short list

Before you write a "not verified" section, sort each item:

- **It can be measured with the tools at hand** (another zoom level, a 2× display,
  a window move, a launch on another display): measure it now, and against a
  knockout too, so that the result shows the case can tell the two builds apart.
- **It cannot be measured**: say why — missing hardware, a missing permission, or
  a real cost.

## Tooling facts that cost time once

- macOS takes about 1 s to start a newly written executable the first time; a
  symlink to a file that already ran costs 0.03 s. A test that writes a fresh
  stand-in script per case pays this every time.
- `make` imports environment variables, so `$(if $(REPORT),…)` fires on an
  exported `REPORT`. Set such switches empty in the Makefile; the command line
  still wins.
- zsh does not word-split an unquoted variable. Build a command from a list
  with a bash script or an array.
- Two `cargo mutants` runs in one directory collide: the second, even `--list`,
  makes the running one exit 2. Run one at a time, and only through `make mutants`.
- **In a linked worktree, git gives every hook `GIT_DIR`.** A child git that a
  test or script starts (a fixture's `git init`, `commit`, `config`) then
  writes to the hook's repository, whatever its working directory: a
  `pre-push` once set `core.bare = true` in the shared `.git/config` (#502). A
  script that runs git on a fixture drops the repository variables first
  (`scripts/check/test-env.mjs`). Test a hook in a linked worktree, not only in
  a clone. After a first commit or push through new hooks, check
  `git config core.bare`, `git worktree list` and the branch tip.
- A nested `node --test` under `NODE_TEST_CONTEXT` runs nothing and exits 0.
- A shell-text heuristic (such as a guard that reads a command) converges only
  with a closed contract: write what it reads, what it does not read and what it
  does not cover first, one test per claim, and have the verifier check only that.
