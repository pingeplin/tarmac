# Harnesses outside the app

None of these is in the repository as a script: each is a pattern to build in a
scratch directory. Measured on macOS 26; check again after a major update.

## A WebKit compositing bug, reproduced in Safari

Safari uses the same WebKit and CoreAnimation compositing path as a card's
`WKWebView`. Rebuild the card's DOM chain in a plain page, serve it on
`127.0.0.1`, and drive Safari with no human:

- Change arms: `osascript -e 'tell application "Safari" to set URL of current tab of window 1 to "…"'`.
  This needs no "Allow JavaScript from Apple Events".
- Size the window: `… to set bounds of window 1 to {0,0,1800,1160}`.
- Sample: `screencapture -x -t png -R x,y,w,h out.png`, then count pixels.

**A full-screen capture starves the page**: its timers hardly advance between
frames, and an animated repro seems not to reproduce. A region capture (`-R`)
is about 7× faster. `-R` fails with `could not create image from rect` when the
screen is asleep or locked, while a full-screen capture still "works" and
returns black. Check for that before you trust a run.

Headless Playwright WebKit can only rule a bug out: its screenshots repaint in
software and bypass CoreAnimation tiling, so a clean headless capture does not
clear a compositing bug.

Since the native app, a wheel or a click posted at the HID tap reaches Tarmac
itself, so try in the app first.

## A drawing refactor, compared with no window

Pure drawing code in `TarmacApp` (an `enum` of static functions that gives an
`NSImage` from a `Palette`, such as `ThemePicture`) can be checked with no app.
In a scratch directory, compile one executable per version with `swiftc`:

- `main.swift`: inside `MainActor.assumeIsolated { }`, draw each image into an
  `NSBitmapImageRep` at 2× (`rep.size = image.size`,
  `NSGraphicsContext(bitmapImageRep:)`) and write a PNG of each.
- A stub `Theme.swift` with only what the file calls (for example `Theme.srgb(_:alpha:)`).
- The drawing file with its `import TarmacKit` line removed: `git show HEAD:<path>`
  for the old version, the working tree for the new one.
- The kit sources it needs, as files of the same module (for `ThemePicture`:
  `Palette.swift`, `ThemeCatalog.swift`, `ThemeChoice.swift`, `Contrast.swift`).

`cmp` each pair of PNG files. **Always add a control**: a third build with one
number changed on purpose must make the files differ, or the comparison proves
nothing. This covers drawing that reads only a palette; drawing that reads a
system colour, the appearance or a view's state still needs a live capture.

## A real `claude` in a PTY, for key tests

What Claude Code does to the keyboard (measured with Claude Code 2.1; check again
after a major update):

- It probes `CSI ? u`. When the terminal answers, it pushes
  `CSI <u CSI >5u CSI >4;2m` (kitty flags 5).
- It binds `cmd+c` to its own selection copy.
- Under any-event SGR mouse tracking each hover report can clear a selection,
  so move the mouse before ⌘C in a harness.

To run it in a PTY: `pty.fork()` and exec `claude`; remove `TERM_PROGRAM*`,
`CLAUDE*` and `__CF*` from the environment; set `TERM=xterm-256color`; set
`ANTHROPIC_BASE_URL=http://127.0.0.1:9` so that an accidental submit cannot
reach the API. Do not name the script `pty.py`: it shadows the standard library.

Synthetic events cannot model macOS dead-key or IME state. Gate such a change on
a hand test with a raw-mode key logger (one that pushes `CSI >5u` and prints the
bytes it gets), plus `claude --debug-file`.

## What the Zhuyin IME asks a text client

A tiny AppKit app that posts key events in-process (`NSApp.postEvent` of
`NSEvent(cgEvent:)`) makes the real Zhuyin input method compose into its view.
Log every `NSTextInputClient` call, and use a plain `NSTextView` as the
reference. It takes focus for a few seconds; the screen must be unlocked.

Measured with the built-in Zhuyin:

- On ↓ (open candidates) Zhuyin calls `firstRect` for the **whole marked range**,
  then for the **last character**, wherever its caret is — `NSTextView` gets the
  same calls. It never asks about the clause it converts, and it asks *before*
  the `setMarkedText` that selects the clause. So a client that honours the
  asked range leaves the candidate window at the start of the composition.
- To make the window follow the caret, answer every `firstRect` with the
  selection last given to `setMarkedText` (what `TerminalView` does).
- `NSTextInputContext.invalidateCharacterCoordinates()` causes no new query.
- `setMarkedText` marks the selected clause with `NSUnderline: 2` and the rest
  with `1`.
- Under Zhuyin `event.characters(byApplyingModifiers:)` gives bopomofo (⌥B → ㄖ):
  name keys by the ASCII-capable layout.
- Escape on a composition **commits** it and teaches the IME's dictionary. End a
  probe by quitting mid-composition.
