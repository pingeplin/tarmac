---
name: dev-channel
description: Bring up, drive, inspect and tear down Tarmac's dev channel — `make run`, the per-worktree sockets it pins, the `tarmac dev` QA driver, `make qa`, and the rules that keep a dev build from touching the user's installed app. Use when the user says "run the app", "start a dev build", "drive the app", "take a snapshot", "check the UI", "run the QA scenarios", "why is my dev app not answering", or when hand-testing anything that needs a live window.
---

# Tarmac's dev channel

A dev build and an installed Tarmac **coexist on purpose**. Everything below
exists so a dev build can be driven and inspected without ever reaching the app
the user actually works in.

Real pointer gestures, keys posted to a pid, the Settings window and pixel
captures are in the `gui-qa` skill; the rules for a subagent that runs a dev
channel are in the `agent-brief` skill.

## The two rules that matter

**Never `pkill tarmacd`, `pkill tarmac-app`, or `killall` anything by name.**
Every daemon is called `tarmacd`, and a `make bundle` build has the installed
app's executable name (`tarmac-app`) and bundle id (`com.tarmac.desktop`), so a
name-based kill takes down the user's real app and every terminal its daemon
owns.

- Stop the dev **daemon**: `make kill-daemon` — it resolves the pid with `lsof`
  on *this worktree's* socket and cannot touch anything else.
- Stop the dev **app**: stop the task running `make run` (the app is its
  foreground process), or kill the pid that owns this worktree's driver socket:
  `lsof -t "$PWD/.dev/tarmac-dev.sock"` (the path must be absolute).
- Addressing a window with a GUI tool: **always by pid**, never by name. The
  `make run` binary is an unbundled `TarmacApp` with no bundle id at all; its
  window title ends in ` · ` and `TARMAC_DEV_LABEL` (below).

**Never launch `dist/Tarmac.app`, or a release build of the app, without
`TARMAC_SOCKET` and `TARMAC_STATE` pinned, and pin `TARMAC_CONFIG_DIR` with
them.** A release build resolves the *installed* channel: it attaches to the
user's real daemon and, if its version differs, SIGTERMs and replaces it —
every terminal the user has open dies with it. Without its own
`TARMAC_CONFIG_DIR` it reads the user's theme files, or uses the config
directory that its shell inherited (`docs/architecture.md`, *A theme from a
file*). `make run` is the only launch that pins them for you.

## Bringing it up

```sh
make run          # builds core + the Swift package, then runs the debug app in the foreground
```

In a fresh worktree the first build downloads the pinned libghostty-vt
XCFramework into the gitignored `app/Vendor/` (`make ghostty-vt`); nothing else
needs staging.

`make run` sets these, which is what makes a dev build harmless:

| env | what it does |
| --- | --- |
| `TARMAC_SOCKET` | the daemon socket, under `.dev/` — a dev app never joins the installed daemon |
| `TARMAC_STATE` | `state.json`, under `.dev/` — boards and layout, never the user's |
| `TARMAC_DEV_SOCKET` | the QA driver's socket, under `.dev/` (issue #166) |
| `TARMAC_CONFIG_DIR` | the config directory, `.dev/config` — it holds `app-prefs.json` (issue #220) and `themes/`, the theme files a dev build reads (issue #218); never the user's `~/.config/tarmac`. A fresh channel (`DEV_DIR`, below) has its own, and a prepared `app-prefs.json` for a QA run goes into it |
| `TARMAC_DAEMON` | `core/target/debug/tarmacd`: the daemon binary the app auto-spawns (the daemon itself never reads it) |
| `TARMAC_APP_VERSION` | the version in `core/Cargo.toml` — an unbundled binary has no `Info.plist`, and the app must name the daemon's own version or it would replace that daemon as stale |
| `TARMAC_DEV_LABEL` | the worktree name, and for a `DEV_DIR` channel `<worktree>/<its directory>`, shown as the window-title suffix — how to tell two dev windows apart by eye (two `DEV_DIR` directories with the same name read the same: go by pid) |
| `TARMAC_DEV_ICON` | `packaging/icon/Tarmac-dev-1024.png`, the Dock and ⌘Tab icon of the dev app: the Tarmac icon with orange slashes and a DEV pill (issue #438). The app uses it only when `TARMAC_DEV_LABEL` is set; `swift packaging/icon/build-dev-icon.swift` regenerates it from `Tarmac.svg` |
| `PATH` | prefixed with `core/target/debug`, so `tarmac open` inside the app's own terminals resolves the freshly built CLI |

The app's stderr is the `make run` output. The daemon's is `.dev/tarmacd.log`,
appended to by each daemon the app spawns; past 1 MiB a spawn moves it to
`.dev/tarmacd.log.1` first. A daemon panic is in it as a timestamped `ERROR`.
The app's sample log is `.dev/tarmac-app.jsonl` (memory and pending card
events, one JSON line at the first restore and one every 300 s); `TARMAC_SAMPLE_INTERVAL_S=5 make run` makes
it every 5 s in a dev build, and a release build ignores the variable.

**A second channel in the same worktree** — a clean board, or a QA run that
must not touch your dev state — is one variable. `DEV_DIR` moves all four
paths, so the channel cannot share the config directory by mistake. Give it
as an argument of `make`, as below: one in the environment is ignored (unless
`make -e`), and the default channel is used. A path with a space, an empty
one and one that starts with `~` are refused:

```sh
QA="$PWD/.dev/qa-x"
make run DEV_DIR="$QA"                     # makes the directory; its own sockets, state and config/
make qa DEV_DIR="$QA"                      # drives that app
TARMAC_DEV_SOCKET="$QA/tarmac-dev.sock" core/target/debug/tarmac dev snapshot
kill "$(lsof -t "$QA/tarmac-dev.sock")"    # the app, by its driver socket
make kill-daemon DEV_DIR="$QA"             # BEFORE the rm: it finds the daemon by its socket file
rm -rf "$QA"
```

`DEV_SOCKET` and `DEV_ENV` can also be given by hand, but a `DEV_ENV`
without `TARMAC_CONFIG_DIR` loses that pin.

**There is no hot reload.** After a change, stop the app and `make run` again.
The daemon is detached and survives; the new app reconnects and re-binds the
terminals it finds alive.

**A rebuilt daemon is not picked up while the old one is alive.** The app
replaces a daemon only when its *version string* differs, and a rebuild keeps
the version. After changing anything under `core/crates/tarmacd`:
`make kill-daemon`, then `make run`.

**A screenshot without a GUI tool** (debug builds): `TARMAC_DEV_SHOT=<path.png>`
writes the window's content view to that file `TARMAC_DEV_SHOT_AFTER` seconds
after launch (default 4); `TARMAC_DEV_SHOT_QUIT=1` then quits.

## Driving it — `tarmac dev`

Debug builds only. A release CLI exits 1 with `driver unavailable in release
builds` and does not document the family at all; a release app binds no driver
socket.

```sh
tarmac dev snapshot [--until <expr>] [--timeout <ms>]
tarmac dev zoom <z>
tarmac dev pan <dx> <dy>
tarmac dev resize <card> <w>x<h> [--handle <handle>]
tarmac dev focus <card>|board
tarmac dev type <card> "<text>"
tarmac dev key <card> "<combo>"
tarmac dev board <board-id>|--new
tarmac dev press <combo> [--hold <ms>] [--age <ms>] [--busy <ms>] [--repeat <n>]
tarmac dev click <card> <control>
```

Use the debug CLI with the socket pinned, or nothing will answer:

```sh
export TARMAC_DEV_SOCKET="$PWD/.dev/tarmac-dev.sock"
core/target/debug/tarmac dev snapshot | jq .
```

- `<card>` is a terminal's **term id** or a doc's **absolute path** — the bare
  wire ids.
- `snapshot` prints the active board's live state: viewport, every card's
  `board_rect` and measured `screen_rect`, `content_origin` (where the content
  coordinates `screen_rect` is in start on the display, in global top-left
  points, or `null` with no window — `content_origin` plus a point of a
  `screen_rect` is where a tool outside the app finds it, as
  `scripts/qa/wheel-gesture.swift` does; that script posts a wheel at a card
  and, after it, can move the pointer to the card's scroll thumb, press, drag
  in steps, sample the snapshot, release and type Escape —
  `--then`, `--press`, `--drag`, `--sample`, `--release`, `--stay`,
  `--key escape`: see its header), every card's `scroll` (`offset`,
  `visible` and `total` in the content's own unit — a terminal's rows, a page's
  pixels — `shown`, whether its scroll thumb is up, and `thumb`, the thumb's
  rect in `screen_rect`'s coordinates or `null` when none is laid out; the
  whole `scroll` is `null` until the content has reported, so wait with
  `--until 'cards[<id>].scroll.shown == true'`), `focused_card` (the *selected* card),
  `active_element` (keyboard focus), `fonts` (for `terminal`, `interface` and
  `document`: `saved`, the family in `app-prefs.json` or `null`, and what the
  role resolved to — the PostScript `face`, or for `document` the `css`
  value its prose is given; `terminal` and `document` also have `size`, the
  size in effect), `theme` (`choice`: `auto`, `light` or `dark`, and
  `in_effect`: `light` or `dark`, the variant of the theme in effect and
  not the choice, `name`: the id of the theme in effect, as
  `catppuccin-mocha`, or `file:<name>` for a theme from a file of the
  themes folder, `folder`: where the theme files are read from, `available`:
  the id of every theme, `refused`: each file that is no theme, with the
  reason, and `findings`: what the contrast detector found in the theme in
  effect), per-terminal
  `cols`/`rows`/`proc`/`selection`/`scrollback_tail`/`cursor_row` (the cursor's
  row from the top of the scrollback, which keeps counting where the 40-row
  tail stops; #380), per-doc-card `borrowed`
  (the HTML card whose shield is lifted) and `culled` (the card is hidden
  for lying far off screen; every card of a board not shown is), and `quit_guard` — the ⌘Q guard's hold
  on the Quit item (`retargeted`, `enabled`, which `make qa`'s D11 asserts) plus
  what it last did: `phase` (`idle` | `showing` | `confirming`), `notice`
  (`visible`, `alpha`; alpha reads 0 while not visible) and `last_press`
  (`press_ms`, `route` of `guard` | `terminate`, `age_ms`, or `null` before the
  first keyboard press). A cold launch shows no card over the board: what a
  restore brought back is the `restored` toast (spec 2612.0003).
  A terminal that is resuming (its guard drops user bytes until its recorded
  command runs at the shell's first output, or 5 s after the spawn gives up)
  has `resuming: true`, and one whose header shows the `resume` chip has
  `resume_chip: <cmd>`, and one that waits for a password manager has
  `secret_mark: waiting for 1Password`; with none the key is absent, so wait for it to go
  by polling `snapshot`, not `--until` (an absent path is never true).
  `toasts` lists the titles of the toasts on screen, oldest first (a toast
  lives 7 s: read it within that; `restored`, `resume skipped`).
  `inbox` (spec 2611.0013) is `{open, badge, filter, selected, items}`: `badge`
  is the title-bar button's text (`inbox · N`), `selected` is `{kind, term}` or
  `null`, and `items` are the current filter's rows in list order, each
  `{kind, term, board, read, title}` with `kind` one of `blocked`, `done`,
  `bell`, `exit`. They are reported whether the panel is open or not; an array
  cannot be indexed by `--until`, so wait on `inbox.open` or
  `inbox.selected.term` and read the items off the reply. `hints` is each
  placed offscreen pill, `{card, signal, edge}`, `signal` one of `blocked`,
  `bell`, `exit`, `done`, `live`.
- **`active_element` speaks DOM.** The scenario suite predates the native app,
  so keyboard focus is reported in the vocabulary it reads: a focused terminal
  is `tag: "TEXTAREA"`, `classes: ["xterm-helper-textarea"]`, `selection_type`
  `Caret` (or `Range` when the terminal has a selection); a borrowed HTML
  document is `IFRAME` / `html-frame`; anything else — the board, a markdown
  card — is `BODY`. `active_element.card` is the card the keys reach now.
  While an overlay holds first responder — the ⌘K switcher, the inbox panel —
  it is `tag: "DIALOG"`, `classes: ["tm-overlay", <name>]`, `card: null`, and
  two more keys are present: `overlay` (`switcher` or `inbox`) and
  `returns_to`, the card it hands the keys back to when it closes (or `null`).
  `type` and `key` are refused then: no card has the keys. `type` into a
  resuming card is accepted, and its guard drops the bytes.
- Every other verb prints a small JSON object describing **what it observed**,
  not what you asked for — `zoom 99` answers `{"zoom": 3}` because the board
  clamps.
- **Replies say how the input got in.** A verb that injects input adds
  `activated` (the app had to be brought forward to take it) and, for a pointer
  press, `delivery`: `window` when the press went through the application's
  event path, hit test included; `target` when the point was off the window or
  under another view and the press was handed to the target view after the
  app's own press handling; or `handling` when the app's press handling ran for
  the card and **no click was sent** — every `focus` on a markdown card, on an
  HTML card that is already borrowed, on a culled terminal, and on a terminal
  with a link under every point the driver tries. `target` and `handling` are
  still passes; they tell you the hit test (and, for `handling`, the view's own
  mouse handlers) was not exercised.
- **The app logs each verb.** Its stderr (the `make run` output) gets one line
  per request, `tarmac: dev <request> -> <reply>` — `snapshot` excepted.
  `make qa` prints the `delivery` of every `focus` and `resize` under its
  scenario (`focus d17.md → handling`); the log has the whole reply.
- `board <board-id>` makes that board active and `board --new` makes one; both
  answer `{"board_id": ...}` with the board active once the app has switched
  (it waits, up to 5 s, then answers `timeout`), so `snapshot` after it shows
  that board's cards. Board ids are `board-N`. An id the app does not know
  answers `no_such_board` and sends nothing. There is no verb to delete a
  board: each `board --new` leaves one extra board in `state.json`, with a live
  boot shell. A create is answered with whichever board is active when the wait
  ends, so a hand switch or a reconnect during it can win. After a `timeout`
  answer the frame already sent may still act later.
- `click <card> <control>` presses and releases a control (spec 2611.0015,
  narrowed by 2612.0003): on a terminal card, `resume_chip` (its header chip),
  the one control there is. The app owns the names; the CLI checks only that
  there are two arguments (else exit 2) and sends the first as a card id, so
  `click restore_card resume_chip` is an unknown card (`no_such_card`), and
  `click restore_card <a removed control>` is `bad_request`, since the name is
  checked first. It answers `{card, control,
  focused_card, active_element, activated, delivery}`, and `delivery` is
  `window` or `target`, **never `handling`**: a click is what the verb is for.
  Read the effect with `snapshot`. The refusals, in order: a name not in the
  set is `bad_request`; then `no_such_card`, `unsupported_card_kind` for a doc,
  `no_such_control` (with `present`, the names the card shows now) and
  `card_hidden` for a culled card.
- A failure prints JSON on **stderr** and exits 1: `no_such_board`, `no_such_card`,
  `not_focused`, `unsupported_card_kind`, `card_hidden` (`focus` on a culled
  HTML card, `click` on a culled card), `no_such_control`,
  `unsupported_combo`, `bad_combo`, `empty_buffer`, `unsupported_verb`,
  `bad_expr`, `bad_request`, `timeout`, `not_retargeted`, `not_key`,
  `app_not_ready`, `app_unresponsive`, `driver_threw`. CLI-side failures (no
  app, a too-long socket path) stay one-line plain text.

### Input verbs take the app forward

`focus`, `resize`, `key`, `press` and `click` — and `type` when it has to press a key —
first make the dev window key, calling `NSApp.activate(ignoringOtherApps:)` if
it is not. That **steals focus** from whatever you were using, and the reply
says `activated: true`. So **do not type in other apps while a run is in
progress** — those keys land in the dev app's focused terminal. If activation is
refused (a **locked screen** refuses every activation call) the verb answers
`not_key` after 1 s and nothing is injected: the suites need an unlocked
session. `snapshot`, `zoom`, `pan`, `board` and `key <term> contextmenu` never
activate.

### Typing and keying

`type` and `key` require the card to **already** hold keyboard focus — they
answer `not_focused` rather than establishing it, so a passing verb proves focus
was right. `focus <term>` establishes it (a press on the terminal's body:
select, prime, keyboard). A **culled** terminal is the exception: `focus`
selects it and makes it prime, but the keys stay where they were (its view is
hidden; `delivery: handling`), so `type`/`key` on it still answer `not_focused`
— `zoom` out first. The suite's `reset` runs `zoom 1`, `focus board`,
`focus <term>` so every scenario starts from the same state.

```sh
tarmac dev focus board && tarmac dev focus t-1
tarmac dev type t-1 $'printf hello\n'    # $'…': the CLI sends the text verbatim, so the shell must make the newline
tarmac dev key t-1 ctrl+c
```

- `type` commits printables one code point at a time through the terminal's
  text-input path (`insertText`, where an input method's commit lands), and
  sends control characters as key events: LF/CR → Enter, TAB → Tab, ESC/DEL →
  Escape and Backspace, and `\x01`–`\x1a` → their ctrl chords, so `\x03` is
  ctrl+c. (`\x00` and `\x1c`–`\x1f` have no spelling in the combo grammar and
  take the insert path.) Its reply counts what landed:
  `{"chars": 6, "inserted": 6, "dropped": [], "mode": "insert"}`. A character is
  `dropped` when its insertion left no bytes for the PTY.
- `key` takes a closed set: `enter`, `tab`, `escape`, `backspace`, the four
  arrows, a lowercase letter or digit **as the base of a ctrl/alt chord**, or
  `contextmenu`. Lowercase only. A bare printable is refused with
  `unsupported_combo` — use `type`. So are ⌘ chords: they are menu key
  equivalents, and `press` is the verb that posts one.
- A `key` goes through the app's key ladder like a real one: `key <t> escape`
  climbs the ESC ladder.
- `contextmenu` right-clicks the last written cell of the viewport, which
  selects the word under it (`selection_type` reads `Range`); no menu is popped.
  It answers `empty_buffer` when the viewport holds no text, and also when the
  program tracks the mouse and would take the right button as a report.
- **Kitty flag 8 is a trap.** A program that pushes it (`ESC[>8u`) puts `type`
  on the key path — the reply reads `"mode": "key"`, and a character no US key
  types is dropped — and while it is set, `key ctrl+c` **cannot interrupt a
  program that does not speak kitty**: the terminal encodes it as an escape code
  instead of a raw `0x03`, so no SIGINT is raised. `ctrl+d` likewise. The flags
  survive an app relaunch too, because the daemon replays the scrollback that
  set them. If a program leaves them set there is no in-band recovery; pop them
  from the program side against that terminal's tty:
  `printf '\033[>0u' > /dev/ttysNNN`.
- **⌃C, ⌃F and ⌃R stop working through `key` once the Window menu is filled
  in.** macOS adds tiling items to it (Fill ⌃F, Center ⌃C, Return to Previous
  Size ⌃R, each with the 🌐 key). They are filled in when a second window is
  shown — the Settings window, ⌘, — or when the Window menu is read through
  Accessibility. From then on, in that app process, a `key <term> ctrl+c`
  runs *Center* and never reaches the PTY, and `ctrl+f` resizes the window to
  the screen. A real keyboard is not affected, and neither are other chords.
  So drive the Settings window (`scripts/qa/settings-window.swift`) after
  `make qa`, or relaunch between them.
- `resize` drags the bottom-right handle in board units and reports where the
  card landed, clamped to the 160×90 minimum:
  `{"from": {...}, "to": {"w": 800, "h": 600}, "delta_px": {...}, "handle": "bottom-right"}`.
  `--handle` drags another one instead: `top-left`, `top`, `top-right`,
  `right`, `bottom-right`, `bottom`, `bottom-left` or `left` (#296). The edge
  opposite the handle stays put, so `top-left` moves the card's origin; an
  edge handle changes only its own axis and ignores the other half of
  `<w>x<h>`. A doc card has no `top-right` handle (its `✕` is there), and
  asking for it answers `bad_request` and drags nothing.
  The press on the handle selects the card like any press on it, so a visible
  terminal card also takes the keys; a culled card is resized and the keys stay
  where they were.
- `focus <doc card>` works too (#183), and never clicks inside a document: a
  markdown card is selected and the keys drop to the board (`BODY`,
  `delivery: handling`); an HTML card is selected, **borrowed** by a
  double-click on its shield (`delivery` `window` or `target`;
  `cards[].borrowed` true) and its document focused (`IFRAME`). A card that is
  already borrowed has no shield left, so it is handed the keys with no click
  (`delivery: handling`). Two things to know:
  - a **culled** HTML card is refused with `card_hidden` — its web view is
    hidden and cannot take focus. `zoom` out, or bring it into view with `pan`;
  - a borrowed card **stays borrowed** after focus moves away, and the next Esc
    that no toast or fly-back claims is spent un-borrowing it (it never reaches
    the terminal). Send `key <term> escape` while `borrowed` reads true to undo
    it, as D18 does.
  `type` and `key` still refuse doc cards (`unsupported_card_kind`).
- A `focus <term>` press never lands on a link (a click would open it) and
  prefers a point two cells clear of the previous press (a second press on the
  same point inside the double-click interval selects a word). When every point
  the driver tries is on a link, the terminal is selected and focused with no
  click at all (`delivery: handling`).

### Pressing a native ⌘ chord — `press`

`press` (#183) posts a constructed keyDown to the application's **event queue**,
so the chord takes the path a typed one does — the app's key monitor, the first
responder, then the menu — and the ⌘Q guard reads it off `NSApp.currentEvent`
like any other. It is what `make qa` uses to drive the guard, and it presses any
⌘ chord: `cmd+q`, `cmd+shift+z`, `alt+cmd+q`, `cmd+1`. `cmd` plus any of
`shift`, `alt`, `ctrl`, then one lowercase letter or digit; no named keys with
a modifier (⌘⌫, ⌘Enter) and no `meta`. It also posts a closed list of plain
keys bare, for the inbox (spec 2611.0013): `enter`, `up`, `down`, `escape`,
`tab`, `shift+tab`, `backspace` — no printable key (`type` sends those, into a
terminal, and `key` never goes through the key ladder).

```sh
tarmac dev press cmd+q --hold 300      # a tap: 300 < the 500 ms hold threshold
tarmac dev snapshot --until 'quit_guard.last_press.press_ms ~= <press_ms>' --timeout 1000
```

- The reply says **what it did, not what the key caused**:
  `{"combo": "cmd+q", "press_ms": 268318196, "hold_ms": 300, "activated": false, "busy_ms": null, "repeats": 0}`.
  Read the effect off the snapshot: wait for `quit_guard.last_press.press_ms`
  to match the reply (`~=` absorbs a ±1 truncation), then read `route`,
  `age_ms`, `phase` and `notice` off the snapshot that wait returns.
- `--hold <ms>` (1–10000, default 100): how long the key **reads as held** — a
  debug-only override the guard's poller ORs into its physical key read, since
  no posted event can make `CGEventSourceKeyState` read a key as down. `--age
  <ms>` (0–60000) stamps the press that far in the past. `--busy <ms>`
  (1–1800) blocks the app's main thread behind the posted key, which is read
  only once the block ends; the reply arrives then, and `age_ms` shows it.
  `--busy` cannot be combined with `--age` or `--repeat`. `--repeat <n>` (1–100, #380)
  posts `n` keyDowns with `isARepeat: true` after the press — a held key's
  autorepeat, the first at 250 ms and then every 33 ms — and holds the key
  until 33 ms after the last, unless `--hold` is longer. They are posted in the
  app, not by the keyboard, so the user's own repeat settings play no part.
  The reply's `repeats` is the count scheduled: it is sent before the first one.
- **A posted chord fires its menu action.** `press alt+cmd+h` runs Hide Others
  and hides your other apps; `press cmd+h` / `cmd+m` hide or minimise the dev
  window. The one chord refused is a real quit: a chord that a native
  `terminate:` item would take (or a Quit item whose guard target is gone)
  answers `not_retargeted` and posts nothing.
- **These quit the app for real** — keep them to `make qa-quit`: a ⌘Q
  `--hold` of 500 or more; two ⌘Q presses within 1 s; `--age` past the 2000 ms
  freshness bound; `--age` plus `--hold` reaching ~500 ms; and a `--hold` of
  500 or more that outlasts a `--busy` block. *Warn Before Quitting* is not
  read: with the toggle off a ⌘Q press quits at once, so check
  `quit_guard.enabled` first.
- **Never `press cmd+w` while a borrowed HTML card's document has the keys** —
  the app's key ladder steps aside for a borrowed document, so ⌘W reaches the
  menu's Close Window item and hides the window.
- The chord's characters are supplied, so the input source and IME play no
  part, and a shifted digit carries the digit, not its layout's symbol.

### Panning

`pan <dx> <dy>` calls the board's own pan, the function a wheel pan ends in,
not `setViewport`. `dx` and `dy` are screen points the content travels: a
positive `dx` moves the content right, a positive `dy` moves it down, so the
viewport's centre moves by `-dx/zoom`, `-dy/zoom`. It answers the viewport it
settled at under the snapshot's names, `{"zoom": …, "cx": …, "cy": …}`.

### Waiting for something to become true

Effects are asynchronous, so assert with `--until` rather than sleeping:

```sh
tarmac dev zoom 0.5
tarmac dev snapshot --until 'viewport.zoom == 0.5'
```

Grammar is `<path> <op> <value>` with `==`, `!=`, `~=` (numeric, |Δ| ≤ 1) and
`contains`. `cards[<id>]` indexes by card id and the id runs to the **last** `]`,
so doc paths with dots and slashes work. A string value takes its own double quotes inside the
expression — `--until 'theme.name == "file:Dracula"'` — and a bare word is a
`bad_expr` (`not a value`). An unresolvable path is `false` (so
polling continues); a malformed expression is an immediate `bad_expr`. Default
timeout 5000 ms; `--timeout 0` means evaluate once. A wait keeps polling while
a board switch has no board on screen; a snapshot with no `--until`, and a
wait whose deadline passes then, answer `app_not_ready`.

### What it cannot do

- **Not a release feature.** Two build gates: `#[cfg(debug_assertions)]` on the
  CLI verb, `#if DEBUG` on the app's endpoint.
- `key` cannot send a ⌘ chord; `press` can, but its reply does not say what the
  key did, and ⌘C / ⌘V have no snapshot field yet (the clipboard, the paste), so
  nothing can assert on them.
- `type` and `key` refuse doc cards; only `focus` accepts them.
- `focus <term>` is a real mouse press unless its `delivery` reads `handling`,
  so a program with mouse reporting on (Claude Code, vim) also receives a
  button-press report.
- No verb creates a card. `board` switches boards and makes one; it cannot
  delete one.
- `click` names controls, not points: a press on a panel's command text, which
  is no control, stays hand QA. `key` always sends `isARepeat: false`; only
  `press --repeat` sends a held key's repeats.

## The scenario suite — `make qa`

```sh
make qa           # needs `make run` up in another shell
```

`scripts/qa/smoke.mjs` drives a live window entirely through `tarmac dev`.
Deliberately **not** in `make test` or CI — every scenario needs a window. It
exits non-zero with a clear message if no app is listening, and prints the board,
terminal and `visibility` it chose in its header.

It needs **a live terminal card on the active board** — no verb creates one — and
picks the first card with `term.alive`. A fresh board always boots one.

The run presses, keys and clicks natively, so it needs an **unlocked session**
and **your hands off other apps** while it runs. S21 — that a verb activates a
non-frontmost app — is exercised only when another app is in front when D12
runs (`open -a Finder` first); otherwise it is reported as skipped, never as
passed.

D4 and D5 — the #162 pair — **fail unless their resize press went through the
window**. Before each resize the suite zooms to 0.4, which puts the boot
terminal's bottom-right handle inside a default-size window at the default
viewport; if the board was panned or the window shrunk they fail with `the
resize press was delivered by "target"` — bring the terminal back inside the
window and re-run. D18 zooms to 0.3 so its borrowing double-click can take the
same path; that is printed (`focus d18.html → window`), not required.

```sh
make qa-quit CASE=hold      # "Held Cmd-Q hides windows then quits": a 2 s hold hides the window, then quits on release
make qa-quit CASE=double    # "Two quick Cmd-Q taps quit on release": two taps within 1 s quit
make qa-quit CASE=stale     # "Stale Cmd-Q press quits at once": a press stamped 2.5 s old quits at once
```

`scripts/qa/quit.mjs` holds the three scenarios that **end the app**. One
`CASE` per run, and `make run` again between cases: the app exits and `make
run` returns, the daemon survives, and the next app reconnects to it.
`CASE=stale`'s route is only visible in the `make run` output
(`tarmac: quit-key route=terminate …`); record it by hand.

```sh
make qa-resume                       # CASE=restart: no relaunch
make qa-resume CASE=other-board      # no relaunch
make qa-resume CASE=self-exit        # no relaunch
make qa-resume CASE=restore-setup    # then `make run`, then:
make qa-resume CASE=cold-start
make qa-resume CASE=quit-setup       # then `make run`, then:
make qa-resume CASE=quit-other
make run SHELL_GATE=1                # then, with no relaunch:
make qa-resume CASE=guard            # or CASE=give-up
```

`scripts/qa/resume.mjs` (spec 2612.0003, after 2611.0011 and 2611.0015) kills
the dev daemon by the pid that holds its socket, as `make kill-daemon` does,
so every dev terminal ends. `CASE=restart` (the default; `qa-quit`'s `CASE ?=
hold` is not inherited) gives two cards a recorded command, kills the daemon,
and checks that both come back as live successors (new ids) in the same
frames and run their command, with the viewport and a null `focused_card`
unchanged. `CASE=other-board` does the same restart with a second board and
checks that its card reopens only at `tarmac dev board <id>`. `CASE=self-exit`
checks that a terminal that exits 3 keeps the manual `reopen` strip across a
switch away and back. A cold launch is a board's first visit in an app
session, so `CASE=cold-start` needs `CASE=restore-setup` (records, a quit
through the ⌘Q guard, the daemon kill) and a fresh `make run` before it, and
`CASE=quit-other` needs `CASE=quit-setup` (a restart with a second board and a
quit before the switch) and a fresh `make run`; the setups want a fresh
`DEV_DIR`. An unknown `CASE` exits non-zero before any step.
`CASE=guard` and `CASE=give-up` need the app from `make run SHELL_GATE=1`: then
each shell of the channel starts through `scripts/qa/gate-shell.sh`, which
holds it while `$DEV_DIR/shell-gate` exists (about 30 s at most). The case makes
that file and acts on reopened cards whose shells have printed nothing:
`guard` types into a resuming card and opens the gate within 5 s (the typed
text must not reach the shell), `give-up` keeps it shut past 5 s (`resume
skipped`, no run when the gate opens, the chip still holds the command). It
removes the file; a card that is not held (its `proc` is not `sh` or `sleep`) stops
the case. Inside a gated channel `$SHELL` is the gate script, which `exec`s
the real shell; a gated daemon keeps it after its app quits, and a `make run`
started in a gated terminal passes it on, so `make kill-daemon` the channel
to be rid of it. `make qa-resume` removes a gate file left by a stopped run.

## When it does not answer

Work down this list before suspecting the driver:

1. **Is the app up?** `lsof -t "$PWD/.dev/tarmac-dev.sock"` prints the pid that
   owns the driver socket; nothing printed means no app is listening.
2. **Did you pin the socket?** Without `TARMAC_DEV_SOCKET` the CLI resolves the
   channel default, not this worktree's `.dev/`.
3. **Is it a debug build?** A release app binds no driver, and a release CLI
   refuses the verb.
4. **Did the driver fail to bind?** Read the `make run` output for
   `tarmac: dev driver listening on <path>`. Instead you may find `a dev driver
   is already listening on …` (another app owns that socket — it is never
   stolen) or `dev driver disabled: …` (a path too long for a socket, or a
   failed bind). A killed app leaves the socket file behind; the next `make
   run` replaces it, since it only unlinks a socket nothing answers on.
   `dev driver accept failed: …` means the listener died: the app has removed
   its socket file, so every later verb fails at once — restart `make run`.
5. **`app_not_ready`?** The board is out of the window for a moment during a
   board switch, or the driver has not attached yet. Retry.
6. **`app_unresponsive`?** Requests are served strictly one at a time; a verb
   did not answer within its own budget plus 2 s. Look for a modal state — a
   tracked menu, a stuck `--busy`.
7. **`not_key`?** The screen is locked, or activation was refused. Unlock,
   click the dev window, re-run.
8. **Is the window hidden?** Verbs still work, but the settle falls back to a
   100 ms cap because a hidden or minimised window services no display frames.
   The snapshot's `visibility` reads `"hidden"` for exactly those two states
   and `"visible"` for a window merely sitting behind another app's — which
   does *not* stall frames. So the field is the tell; read it before blaming
   the driver.

## Adding a scenario

Each `[D]` scenario in `smoke.mjs` should start `zoom 1`, then `focus board`,
then `focus <term>` — zoom persists to `state.json` between runs, and every
scenario should start from the same selection and focus. Give each its own
sentinel string: `scrollback_tail` spans 40 lines, so an earlier scenario's echo
would satisfy a repeated `contains` and turn a later check green for free.
Send `focus`/`resize` through `pointer()` so the run prints their delivery; call
`showGrip()` before a `resize`, and wrap it in `windowPress()` when the scenario
is about the press itself.

**Then knock it out.** Change one thing that should break it, confirm it fails,
revert. A `[D]` scenario that has never been observed failing is not yet known to
test anything — this is how `screen_rect` was caught reporting the projection
instead of the measurement, which made its scenario compare a formula with a copy
of itself.
