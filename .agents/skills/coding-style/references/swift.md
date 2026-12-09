# Tarmac — coding style: Swift

Part of the `coding-style` skill (`../SKILL.md`).

## 4. Style — Swift

- **The layering is one-way.** `TarmacApp` imports `TarmacKit` and `TarmacTerm`;
  `TarmacTerm` imports neither; `TarmacKit` imports no AppKit, no WebKit and
  neither sibling. Tools hold all of it: the SwiftPM target graph, the compiler
  settings of `app/Package.swift` (a file uses only what it imports itself, and
  a protocol used as a type says `any`), and `make arch-check`. One trap stays:
  a member whose module the file did not import is an error — unless a module
  the file can see has a member of the same name that fits, and then the call
  takes that one with no message (it happened once; see the comment in
  `app/Package.swift`). That a decision does not stay behind in the shell is
  still convention — a reviewer checks it.
- **`TarmacKit` takes its world by argument.** No ambient clock, no environment,
  no timer: `app/Sources/TarmacKit/ScrollbackGate.swift` and
  `app/Sources/TarmacKit/PendingPersists.swift` hand out a generation or a token
  and are told when the caller's timer fired; `QuitGuard` is passed the event's
  bits, the time and the key state; `ChannelPaths` is passed the override and
  the home directory. The few modules that do I/O — the daemon link, the dev
  socket, file reads — keep every decision in a pure sibling, as `DaemonLaunch`
  does for `DaemonClient`.
- **Shape.** A rule is a caseless `enum` of static functions (`KeyLadder`, `Cull`,
  `Placement`); a rule with state is a small value `struct` with `mutating`
  methods (`ScrollbackGate`, `QuitGuard`, `CardBorrow`). One main type per file,
  the file named for it; a slice of the controller is an
  `AppController+<Area>.swift` extension. **Every new kit module ships with its
  paired `<Module>Tests.swift`.** `make arch-check` holds this: a module with no
  test file fails unless `scripts/check/arch-exceptions.json` lists it, and an
  entry that is no longer needed fails too (a `<Module>+<Part>.swift` slice needs
  no file of its own; the check sees that a test file exists, not what it
  tests). The list is empty today; an entry names its issue and its reason. A
  suite that spans modules is named for its subject (`ConformanceTests`,
  `RustEncoderParityTests`, `BoardPersistenceTests`).
- **Access and isolation.** `public` is what the shell calls; tests reach the
  rest with `@testable import`. The package builds in Swift 6 language mode:
  views and controllers are `@MainActor`, a kit value type is `Sendable`, and
  `@unchecked Sendable` is for a class that guards its own state with a lock
  (`DaemonClient`, `DevRelay`) — say what guards it.
- **Errors.** A pure kit function returns a value and does not throw for an
  expected condition: `nil` for "nothing to do" (`TermGrid.resize`), a `Result`
  where the caller branches on the failure (`DevPress.plan`, `DevSocket.claim`),
  a decision `enum` otherwise. `throws` is for malformed input
  (`Message.decode(payload:)`) and a failed libghostty-vt call
  (`TerminalEngineError`). An unknown message type decodes to `.unknown` and is
  ignored, never an error — the wire is additive-only. The shell reserves
  `fatalError` for what a correct build cannot reach, such as a missing bundled
  resource.
- **Tests.** XCTest: one `final class <Module>Tests: XCTestCase` per module, test
  names as camelCase sentences —
  `testAddEvictsTheOldestBeyondMaxToastsKeepingTheRestInOrder`; a scenario-driven
  test names its scenario by the spec's title, in the name or in the comment
  above it — `/// "Bad chords are unsupported or malformed".` — never by a number. Build
  state with a small private factory inside the class; `setUp`/`tearDown` are for
  a test that owns a real resource — a socket, a temp directory, a child process
  — as `app/Tests/TarmacKitTests/DevSocketTests.swift` does. A `TarmacTerm` test
  class that drives a main-actor type (engine, renderer, view) is `@MainActor`. Pin a cross-language contract
  with bytes captured from the other side, never hand-written, as
  `app/Tests/TarmacKitTests/RustEncoderParityTests.swift` does.
