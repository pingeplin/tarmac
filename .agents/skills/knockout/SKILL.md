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

Use a file that existed **minutes** before `tarmac open`. A file made just before
the open (as the integration harness does: `write_doc`, then open) gives
different results: for a new file FSEvents repeats the `ItemCreated` flag on
each append, and the debouncer handles that queue another way. With an old
file, continuous writes give no event until they stop for 100 ms
(`notify-debouncer-full`). A 20 s wait lost the flag in 9 of 12 trials; several
minutes in 40 of 40. State in the result which case you measured. A "silent"
watcher test is this effect before it is anything else.

**Never make a file name that is not valid UTF-8 on disk** while a Tarmac daemon
runs on the machine. notify's FSEvents callback panics on it inside an
`extern "C"` function, the daemon aborts, and every terminal it owns ends. Test
such names in unit tests over byte arrays only. Before a probe touches the file
system, know which folders the installed daemon watches: the parent folders of
the open docs.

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
- A shell-text heuristic (such as a guard that reads a command) converges only
  with a closed contract: write what it reads, what it does not read and what it
  does not cover first, one test per claim, and have the verifier check only that.
