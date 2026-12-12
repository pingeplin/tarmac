# Tarmac — coding style: everywhere

Part of the `coding-style` skill (`../SKILL.md`).

## 2. Style — everywhere

- **Smallest correct diff.** Prefer the narrow change to the thorough one. Do not
  reformat, rename, or reorganise code you are not otherwise changing.
- **UI copy is English.** Every string on screen (chips, tooltips, panels,
  toasts, pills, restore cards) is English, also in a spec written in another
  language; a mockup for discussion may use any language. Localisation is a
  later, separate plan (`docs/architecture.md` §7 *Deferred by decision*).
- **Layout belongs to the formatters.** `make fmt` formats every tracked Rust
  file with rustfmt (`core/rustfmt.toml`) and every tracked Swift file with
  swift-format (`.swift-format`); the edit hook does it as an agent writes a
  file, and `make fmt-check` and CI fail on a file it would rewrite. Do not lay
  code out by hand. swift-format also rewrites a few constructs to one form
  (the order of imports, `case let`, the access level of an extension's
  members), so expect more than white space in its diff; it keeps a line break
  you wrote inside a literal. Do not add `#[rustfmt::skip]` without a reason in
  a comment beside it.
- **Rules that a tool can decide are lints.** `make lint` fails on any finding,
  and CI runs it. The rules are the lint table of `core/Cargo.toml` (§3 in
  `references/rust.md` names the lint beside each rule it holds) and the rules
  of `.swift-format`; they are not repeated here. Clear a finding by fixing
  it. Where the fix would change what the program does, or is a design
  change, keep the code with its reason, in the one form the check accepts:
  - Rust: `#[expect(lint, reason = "…")]` on the narrowest item, never
    `#[allow]` (`clippy::allow_attributes`). A stale `expect` fails by itself.
    State a bound in the reason only when the code beside it shows the bound.
    The one exception is a shared `tests/common` module that several test
    binaries include: an `expect` there is unfulfilled in each binary that
    uses the item. Such a module keeps `#![allow(dead_code, reason = "…")]`,
    an item in it `#[allow(lint, reason = "…")]`, and the module
    `#![expect(clippy::allow_attributes, reason = "…")]` (an `expect` on a
    `use` item is `clippy::useless_attribute`).
    `clippy::allow_attributes_without_reason` holds every reason, and
    `make arch-check` refuses an allow, inner or outer, in any other file
    (`allow_attributes` does not read an inner `#![allow]`).
  - Swift: a `//` comment that says why, then `// swift-format-ignore: <Rule>`,
    on the two lines before the statement or declaration and above its `///`
    doc comment (a `//` line between a doc comment and its declaration hides
    the comment from the tool, and the check does not see that). The check refuses every other form and says which. It
    **cannot** tell when such a comment is stale: when you remove the code,
    remove the comment with it.

  Three Swift rules (force unwrap, `try!`, implicitly unwrapped optional) say
  nothing in a file that imports `XCTest` or `Testing`; a test fixture with no
  such import is checked like any source. Three Rust rules have no bullet in
  §3 (`references/rust.md`): a `SAFETY:` comment on every `unsafe` block, no
  `dbg!()` outside a test, and no new integer `as` cast that can truncate, wrap
  or lose a sign without a reason (a cast to a float is not checked).
- **One responsibility per module.** Depend on the narrow contract — the `Msg`
  enum, a pure function signature — rather than reaching across a layer.
- **A comment earns its place by explaining a non-obvious *why***: a constraint,
  a workaround, an invariant, a parity requirement. Never restate the line below
  it. Three forms are in use: a header block at the top of a module saying what
  the module deliberately does *not* do; `//` immediately above the line it
  explains; and `///` doc comments on public API, in Rust and Swift alike. Worked
  examples:
  - `core/crates/tarmacd/src/conn.rs` (board delete) — states the lock invariant
    the three-step sequence exists to satisfy.
  - `core/crates/tarmacd/src/term.rs` — why `scrollback` is a `std::sync::Mutex`
    and not tokio's.
  - `app/Sources/TarmacKit/DocKind.swift` — why dotfiles and trailing-dot names
    resolve the way they do, and why `NSString.pathExtension` is not used.
  - `app/Sources/TarmacApp/BoardView.swift` (`restack`) — why cards are sorted in
    place and never re-added to restack them.
  - `app/Sources/TarmacTerm/TerminalGridLayout.swift` — why the whole-cell count
    tolerates a few ulps.
- **Name the unit in the identifier.** Durations and timestamps are integer
  milliseconds and carry `_ms` / `Ms` — on the wire (`mtime_ms`,
  `last_changed_ms` in `core/crates/tarmac-protocol/src/lib.rs`), in persisted
  state, and in local constants (`ttlMs` in
  `app/Sources/TarmacKit/ToastQueue.swift`).
