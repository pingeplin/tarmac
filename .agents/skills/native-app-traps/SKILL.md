---
name: native-app-traps
description: AppKit, CoreText and WebKit traps found while building Tarmac's native Swift app — a window that silently never appears, a hidden view that never gets its mouseUp, mirrored italics, blurry layers on 2×, IME key names, slow JavaScript calls, the page scripts' tests, and shared card chrome. Use before you edit `app/Sources/TarmacApp`, `app/Sources/TarmacTerm` or a page script under `app/Sources/TarmacApp/Resources/Web/`, and when a Swift UI change "works in tests" but not on screen.
---

# Traps in the native app

The `TarmacApp` shell has no unit tests by design (the `coding-style` skill), so a
green suite proves little there. Each trap below cost a debugging session once.

## AppKit

- **Activate a constraint only after both views share a view tree.** Activated
  earlier (for example, above the line that builds the `NSStackView` that holds
  both), AppKit throws inside the lazy `makeView`/`makeWindow` chain, the menu
  action swallows it, and the window is never made — no exception, no log line.
  After a layout edit in a Settings pane, open the window once in a live
  `make run`. If a window does not appear while the app answers snapshots,
  suspect a constraint before the event path.
- **A hidden view gets no `mouseDragged` and no `mouseUp`**, even mid-press, and
  also when an ancestor is hidden. A "pressed" state then hangs for good. Read
  the release from a local monitor held from the press
  (`NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp)`). A tracking loop
  of its own (a menu's) can still swallow one.
- **A `makeBackingLayer()` layer keeps `contentsScale` 1.0 on a 2× display.**
  Set it in `viewDidChangeBackingProperties`.
- **`NSTextView` clips a layout manager's background drawing** to the line
  fragments it draws: a box from `NSLayoutManager.drawBackground(forGlyphRange:at:)`
  that reaches above the first line or left of the text is cut off. Draw such a
  box in the text view's `drawBackground(in:)`, with a `textContainerInset` as
  wide as its reach. This also avoids a nonisolated `NSLayoutManager` subclass
  under Swift 6.

## Text and keys

- **Fonts**: a machine that has the shipped font family installed hides
  font-fallback bugs. Test on a clean machine, or with a renamed copy of the
  shipped fonts.
- **CoreText slant**: a font-matrix slant is right with `CTFontDrawGlyphs` under
  a flipped text matrix but mirrored by `CTLineDraw`. Flip the CTM instead.
- **Name keys by the ASCII-capable layout**, not by
  `event.characters(byApplyingModifiers:)`: under Zhuyin that gives bopomofo
  (⌥B → ㄖ). What the IME asks a text client is in the `gui-qa` skill
  (`references/harnesses.md`).

## WebKit

- **Pass JSON to `callAsyncJavaScript` as a string** and parse it in the page.
  10 MB as a string took under 3 ms; the same data as a dictionary took
  165–186 ms.
- WebKit keeps a served `WKURLSchemeTask` answer in the app process for
  seconds, so serialising the reads does not bound memory.
- Each doc card gets a `WKWebView` and its own WebContent process at restore:
  about 15 MB footprint / 34 MB RSS each, measured on a release build (30 cards
  ≈ 1 GB RSS).

## The page scripts have tests

Most scripts under `app/Sources/TarmacApp/Resources/Web/` run as shipped inside
`TarmacKitTests`, through JavaScriptCore with a stand-in page:
`CardHostScriptTests.swift` (`card-host.js`), `CardShimTests.swift`
(`card_shim.js`), `DocLayoutScriptTests.swift` (`doc-layout.js`) and
`DocRenderScriptTests.swift` (`doc-render.js`, whose stand-in page parses only
the `<img>` tags of a render). They pin the exact messages the scripts post.
So a change to a page script is test-first, like kit
code: before the edit, grep `app/Tests/TarmacKitTests` for `JSContext` and the
file's name. A
new global the script reads (for example `location`) must be added to the
stand-in page in the test's setup.

## Chrome shared by every card kind

A piece of chrome drawn over content Tarmac does not control (an HTML page, a
terminal, a markdown page) must look the same on each. A translucent fill does
not: the scroll thumb read grey on a white HTML page and dark on a terminal.
Use opaque colours (`Theme.scrollThumb`, `Theme.scrollThumbLine`), check the
result on a white page as well as on the dark ones, and name in the PR the
constant to change.

## Performance work

- An isolated draw benchmark missed a cost that a knockout in the app found.
  Measure in the app: `swift build -c release -Xswiftc -DDEBUG --build-path <dir>`
  gives an optimised app that keeps the dev driver; a file-existence knob
  switches a code path at run time; `ps -o cputime` over 200 `tarmac dev zoom`
  steps gives the cost.
