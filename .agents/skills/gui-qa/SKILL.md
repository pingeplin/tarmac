---
name: gui-qa
description: Drive Tarmac's live dev app with synthetic input (HID wheel and click, keys posted to a pid, Accessibility actions) and measure it from screen captures, without harm to the user's own session. Use before you post any CGEvent, warp the cursor, click at a screen point, hide or activate the dev app, take pixel captures, test on a 2× display, or reproduce a WebKit compositing bug — and when a QA result looks like a regression but may be the harness.
---

# Synthetic input and captures against the live dev app

The `tarmac dev` driver (`dev-channel` skill) is the first tool: it addresses the
app by its socket and touches nothing else. This skill is for what the driver
cannot do — real pointer gestures, native chords, the Settings window, pixel
captures — and for the traps that make such a run harm the user's desktop or
report a false result.

## Rules that protect the user's session

The user's installed Tarmac runs on the same desktop as the dev app. A posted
event goes to whatever is under the point or in front, not to "the app you meant".

- **Check the window owner before every global-point event.** Read the window
  list (`CGWindowListCopyWindowInfo`) for the top window at the point, and stop if
  its owner pid is not the dev app's (`lsof -t "$PWD/.dev/tarmac-dev.sock"`; the
  socket path must be absolute, a relative one returns nothing). Read positions
  again before each step: the user may have moved a window. Prefer `tarmac dev`
  verbs and `AXPress`, which address a pid, over points. Tell the user before a
  run that they must not move or cover the dev windows.
- **Never post a wheel with only the Control flag.** A wheel posted at
  `.cghidEventTap` from a `.hidSystemState` source with `flags = .maskControl`
  latches Control for the whole system: every later wheel zooms, in every app,
  until a Control key event clears it. For a Control wheel, post a Control key
  down (keycode 59, `.maskControl`) before and a key up (flags `[]`) after. After
  any synthetic run, read `CGEventSource.flagsState(.hidSystemState)` and fail if
  a modifier is still set. The same down/up pair clears a latch.
  `scripts/qa/settings-window.swift` (`wheel … ctrl`) does this already.
- **Hiding or reactivating the dev app moves the user's focus.** `NSApp.hide` or
  a miniaturise makes macOS front another app (often the installed Tarmac), and
  `activate(ignoringOtherApps:)` takes focus from whatever the user is doing.
  Tell the user before such a run. Return with `unhide` + plain `activate`, never
  `activate(ignoringOtherApps:)`, and count every frontmost change in the report.
- **Never use a global `CGEventPost` for keys.** It goes to the frontmost app.
  Use `CGEventPostToPid(<dev pid>, …)`.
- **A locked screen makes every result inconclusive.** Activation is refused and
  `-R` captures fail. Read `CGSessionCopyCurrentDictionary()["CGSSessionScreenIsLocked"]`
  before a run; when every press answers `not_key`, check the lock before you
  call it a regression, record the run as inconclusive, and run it again after
  the unlock.
- **Do not run builds or verifier agents while a dev app is up for a hand test.**
  Per-worktree cargo builds, WebKit and `claude` processes together have used up
  the memory of a development Mac, and macOS killed the dev app mid-test. Check
  `memory_pressure` before a relaunch.

## What reaches the app

| Input | Path that works | Does not work |
|---|---|---|
| Wheel, click, drag | `CGEvent` at `.cghidEventTap` after `CGWarpMouseCursorPosition` — the real window-server path, `event.window` set | a wheel handed to `NSApp.sendEvent`, or sent with `postToPid`: no window |
| Keys | `CGEventPostToPid` from another process: ⌘ taps always; plain keys only while the app is frontmost, and through the active input source (Zhuyin turns `a` into a composition) | holds: no source makes `CGEventSourceKeyState` read true, so a posted hold looks released; posted autorepeat; a ⌘Q while an IME composition is pending |
| In-app `NSApp.postEvent` of a ⌘ chord | only while the window is key — then the page sees it first | without a key window it goes straight to `NSMenu`, and the page never sees it |
| Settings window | `AXPress` on pop-ups, menu items and buttons (`scripts/qa/settings-window.swift`) | — |
| Observation | `screencapture` of a region (`-R x,y,w,h`); `-C` includes the cursor | — |

Also measured:

- **Never query `CGEventSourceKeyState(.privateState, …)`.** It deadlocks inside SkyLight.
- `NSRunningApplication.activate` from a background tool does not change the
  frontmost app. With an unrelated app in front, only the app's own
  `activateIgnoringOtherApps(true)` makes its window key.
- JavaScript given to a page with `eval` runs as a global script: wrap it in a
  block or an IIFE, or a top-level `const` breaks the second eval in the same load.
- An HTML card's frame sees a posted ⌘Q first: a `keydown` `preventDefault`
  in the frame swallows it before the menu. The frame is cross-origin; reach it
  through `postMessage` only.
- Doc-card focus can be driven through the DOM with no native event. Markdown:
  `pointerdown`/`pointerup` on `.card-body` selects. To drop focus from a focused
  iframe, focus a temporary `tabIndex=-1` div and remove it (`.blur()`,
  `window.focus()` and `body.focus()` cannot). HTML: select, `dblclick` on
  `.html-shield`, then `iframe.focus()`. A culled card ignores `.focus()`.

## The tracked harnesses

Read each script's header comment for the full verb list.

- `scripts/qa/wheel-gesture.swift <card id> …` — a real wheel gesture at a card,
  then optionally a press, a drag, a release. It aims from `tarmac dev snapshot`
  (`content_origin` + `screen_rect`), refuses unless the dev window is on top at
  the aim, and puts the cursor back. A wheel over a card that is **not** selected
  pans the board, the only way to pan with no hand. `--select` needs
  `tarmac dev focus board` first, or the click selects nothing.
- `scripts/qa/settings-window.swift <pid> …` — the Settings window through
  Accessibility, plus `click` and `wheel` at a point. Pause between two `pick`
  calls: a menu that is still closing shows `items: 0`. `tarmac dev press`
  cannot spell `cmd+,` (its base must be a letter or a digit): the script's
  `open` posts ⌘, to the pid. The second-window trap
  for `tarmac dev key` (⌃C, ⌃F, ⌃R) is in the `dev-channel` skill.
- `qa/*.md` hold the checklists and records of earlier hand QA, and
  `qa/*.html` the probe pages (`qa/wheel-travel-probe.html` paints its own
  scroll numbers).

## Live-QA traps

- **A resuming card drops your keys** (spec 2612.0003): until its recorded
  command runs at the shell's first output, or gives up 5 s after the spawn,
  every key, paste and mouse report to it is dropped. Wait for the snapshot's
  `resuming` to go before typing into a card after a launch or a restart.
- **The dev window opens at 1100×700**, its minimum. A 1280-wide card does not fit
  at zoom 1: resize the window by pid with Accessibility, or measure at zoom 0.5.
- A terminal that takes the keys is raised over an overlapping doc card; a click
  there then lands on the terminal.
- `tarmac dev key <term> escape` answers `not_focused` once a click on a doc card
  has put the keys on the board; type Escape with `wheel-gesture.swift --key escape`.
- A dev board's shells run the user's real shell start-up. Several shells at
  once can wait on a lock in a start-up hook for up to 60 s; wait until
  `cards[<id>].term.proc == "zsh"` before `make qa`.
- A state that lasts a frame or two: sample `tarmac dev snapshot` in a tight loop
  (about every 17 ms) and `uniq -c` it. `--until` polls at 50 ms and misses it.

## Measured facts (re-check after a macOS or WebKit update)

- An HTML card's scroll units are iframe px: 1 unit = zoom/3 screen pt under
  magnify, 1 pt in reveal. WebKit moves 40 units for a notched line, and keeps a
  wheel that an HTML card does not use (nothing reaches `BoardView`).
- `CGEvent` PointDelta is an integer field. `NSEvent(cgEvent:)` of a copy of a
  real event keeps its window and location.
- A fixed overlay in a probe page takes the wheel unless it has `pointer-events: none`.

## Testing at 2×

If the dev window opens on a 1× display, move it by pid onto a Retina display:
a small Swift script that sets `kAXPositionAttribute` on every AX window of the
dev pid (the terminal process must be AX-trusted). Then aim at
`content_origin` + `screen_rect` of the card, capture with `screencapture -x -R`
(a 2× image on Retina), and read `cards[].term.selection` from the snapshot.
To check mouse reports in a terminal card: `printf '\e[?1000h\e[?1006h'; stty -icanon -echo; od -c`,
click, read the SGR column from `scrollback_tail`; restore with
`stty sane; printf '\e[?1000l\e[?1006l'`.

## Harnesses outside the app

[`references/harnesses.md`](references/harnesses.md): reproduce a WebKit
compositing bug in Safari, compare a drawing refactor with no window, run a real
`claude` in a PTY for key tests, and what the Zhuyin IME asks a text client.
