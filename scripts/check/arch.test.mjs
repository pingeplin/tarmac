import assert from "node:assert/strict";
import { chmodSync, readFileSync, rmSync } from "node:fs";
import { join } from "node:path";
import { test } from "node:test";

import "./test-env.mjs";

import { WIRE_CODECS, atRows, runScript, scratchIn, tracked, write } from "./test-support.mjs";

const SCRIPT = join(import.meta.dirname, "arch.mjs");
const LIST = "scripts/check/arch-exceptions.json";
const CARGO = "core/Cargo.toml";
const PINNED = '[workspace.dependencies]\nserde = { version = "=1.0.228", features = ["derive"] }\nrmp-serde = "=1.3.1"\nserde_bytes = "=0.11.19"\n';
const KIT = "app/Sources/TarmacKit";
const scratch = scratchIn("arch-test-");
const MSG = "core/crates/tarmac-protocol/src/lib.rs";
const MESSAGES = `${KIT}/Messages.swift`;

/** The wire enum with `variants`, each a line or more at its indentation. */
const rustMsg = (...variants) => `#[derive(Serialize, Deserialize)]\n#[serde(tag = "t", rename_all = "snake_case")]\npub enum Msg {\n${variants.join("\n")}\n}\n`;

/** The Swift codec: a decode case for each of `decoded`, and an encode line for each of `encoded`. */
const swiftCodec = (decoded, encoded) =>
  [
    "extension Message {",
    "    public static func decode(_ value: MsgPackValue) throws -> Message {",
    "        switch t {",
    ...decoded.map((tag) => `        case "${tag}":\n            return .x`),
    "        default:",
    "            return .unknown(type: t)",
    "        }",
    "    }",
    "",
    "    public func encodedValue() -> MsgPackValue {",
    "        switch self {",
    ...encoded.map((line) => `        case .x:\n            ${line}`),
    "        }",
    "    }",
    "}",
    "",
  ].join("\n");

/** A git repository that breaks no rule, plus the listed files, all tracked. */
const repo = (files = {}) => tracked(scratch(), { [CARGO]: PINNED, [LIST]: "[]\n", ...WIRE_CODECS, ...files });

function arch(dir) {
  const run = runScript(SCRIPT, [], { cwd: dir });
  return { ...run, err: run.err.split("\n") };
}

/** The `at` rows of a run, as `path:line`. */
const places = (run) => atRows(run.err.join("\n"));
const summaries = (run) => run.err.filter((line) => line.startsWith("✗ ")).map((line) => line.slice("✗ arch: ".length));

const KIT_IMPORTS = "TarmacKit must not import AppKit, WebKit or a sibling target";
const TERM_IMPORTS = "TarmacTerm must not import TarmacKit or TarmacApp";
const SPARKLE = "Sparkle is imported outside TarmacApp";
const BUNDLE = "Bundle.module is used outside BundledResource";
const SIGNAL = "a signal is sent outside TermHandle::kill";
const SWIFT_SIGNAL = "kill(2) is called in Swift outside the app's wiring and the tests' fence";
const CLIPBOARD = "a test uses the system clipboard";
const PROFILE = "a profile sets debug-assertions";
const SERDE = "the serde stack is not pinned with =";
const KIT_TESTS = "a TarmacKit module has no paired test file, or an exception is no longer needed";

test("Tree with no broken rule exits 0 silently: a repository that breaks no rule passes and says nothing", () => {
  const run = arch(repo({ [`${KIT}/A.swift`]: "import Foundation\n", "app/Tests/TarmacKitTests/ATests.swift": "import XCTest\n" }));

  assert.deepEqual(run, { code: 0, out: "", err: [""] });
});

test("Sparkle is imported only by the app: an import of it in TarmacKit or TarmacTerm is reported at its line, and one in TarmacApp is not", () => {
  const run = arch(
    repo({
      [`${KIT}/A.swift`]: "import Foundation\nimport Sparkle\n",
      "app/Tests/TarmacKitTests/ATests.swift": "import XCTest\n",
      "app/Sources/TarmacTerm/B.swift": "import Sparkle\n",
      "app/Sources/TarmacApp/C.swift": "import Sparkle\n",
    }),
  );

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [SPARKLE]);
  assert.deepEqual(places(run), [`${KIT}/A.swift:2`, "app/Sources/TarmacTerm/B.swift:1"]);
});

test("Kit imports of UI modules are reported / Import forms are all reported: every form of a forbidden import in TarmacKit is reported at its line", () => {
  const source = [
    "import AppKit",
    "@testable import WebKit",
    "import struct AppKit.NSColor",
    "import Cocoa",
    "import SwiftUI",
    "import TarmacTerm",
    "#if canImport(AppKit)",
    "    import AppKit",
    "#elseif canImport(WebKit)",
    "#endif",
    "public import AppKit",
    "@_spi(X) import AppKit",
    "import AppKit.NSColor",
    "import TarmacApp",
  ].join("\n");

  const run = arch(repo({ [`${KIT}/A.swift`]: source, "app/Tests/TarmacKitTests/ATests.swift": "" }));

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [KIT_IMPORTS]);
  assert.deepEqual(places(run), [1, 11, 12, 13, 14, 2, 3, 4, 5, 6, 7, 8, 9].map((line) => `${KIT}/A.swift:${line}`));
});

for (const form of [
  ...["public", "package", "internal", "fileprivate", "private"].map((access) => `${access} import AppKit`),
  ...["struct", "class", "enum", "protocol", "func", "var", "let", "typealias"].map((kind) => `import ${kind} AppKit.Thing`),
  "@preconcurrency @testable import AppKit",
  "import\tAppKit",
]) {
  test(`Import forms are all reported: "${form.replace("\t", "<tab>")}" in TarmacKit is a forbidden import`, () => {
    const run = arch(repo({ [`${KIT}/A.swift`]: `${form}\n`, "app/Tests/TarmacKitTests/ATests.swift": "" }));

    assert.deepEqual(places(run), [`${KIT}/A.swift:1`]);
  });
}

test("Kit imports of UI modules are reported: only Swift files are read for imports", () => {
  const run = arch(repo({ [`${KIT}/notes.md`]: "import AppKit\n", "app/Sources/TarmacTerm/notes.txt": "import TarmacKit\n" }));

  assert.equal(run.code, 0);
});

test("Kit imports of UI modules are reported / Import forms are all reported: the near misses of a forbidden import are not reported", () => {
  const kit = ["import Foundation", "import AppKitLike", "// import AppKit", "let x = 1 // import AppKit", "let importAppKit = 1"].join("\n");

  const run = arch(repo({ [`${KIT}/A.swift`]: kit, "app/Tests/TarmacKitTests/ATests.swift": "", "app/Sources/TarmacApp/B.swift": "import AppKit\nimport TarmacKit\n" }));

  assert.equal(run.code, 0);
});

test("Term imports of TarmacKit are reported / Import forms are all reported: TarmacTerm may import AppKit, and not a sibling", () => {
  const source = ["import AppKit", "import TarmacKit", "#if canImport(TarmacKit)", "#endif", "import TarmacApp"].join("\n");

  const run = arch(repo({ "app/Sources/TarmacTerm/T.swift": source }));

  assert.deepEqual(summaries(run), [TERM_IMPORTS]);
  assert.deepEqual(places(run), [2, 3, 5].map((line) => `app/Sources/TarmacTerm/T.swift:${line}`));
});

test("Bundle module outside its owner is reported / Word ends decide what a call is: Bundle.module in code is reported everywhere but in BundledResource", () => {
  const run = arch(
    repo({
      "app/Sources/TarmacApp/BundledResource.swift": "let a = Bundle.module\n",
      "app/Sources/TarmacApp/Other.swift": "/// Bundle.module traps there.\nlet b = Bundle.module.url\nlet c = Bundle.moduleURL\nlet d = 1 // Bundle.module\n",
      "scripts/qa/x.swift": "let e = Bundle.module\n",
      "app/Sources/TarmacKit/BundledResource.swift": "let f = Bundle.module\n",
      "app/Tests/TarmacKitTests/BundledResourceTests.swift": "",
    }),
  );

  assert.deepEqual(summaries(run), [BUNDLE]);
  assert.deepEqual(places(run), ["app/Sources/TarmacApp/Other.swift:2", "app/Sources/TarmacKit/BundledResource.swift:1", "scripts/qa/x.swift:1"]);
});

test("Kill call outside one site is reported / Word ends decide what a call is: a signal is sent in term.rs only, among the files under a crate's src", () => {
  const send = "fn f() {\n    unsafe { libc::kill(1, 0) };\n}\n";
  const run = arch(
    repo({
      "core/crates/tarmacd/src/term.rs": send,
      "core/crates/tarmacd/src/conn.rs": `${send}// libc::kill(1, 0)\nfn g() { libc::kill_all(); libc::killpg(1, 0); }\n`,
      "core/crates/tarmacd/src/state/deep.rs": send,
      "core/crates/tarmacd/tests/common/daemon.rs": send,
      "core/crates/tarmac-cli/src/main.rs": send,
      "core/crates/tarmac-cli/src/term.rs": send,
    }),
  );

  assert.deepEqual(summaries(run), [SIGNAL]);
  assert.deepEqual(places(run), [
    "core/crates/tarmac-cli/src/main.rs:2",
    "core/crates/tarmac-cli/src/term.rs:2",
    "core/crates/tarmacd/src/conn.rs:2",
    "core/crates/tarmacd/src/conn.rs:5",
    "core/crates/tarmacd/src/state/deep.rs:2",
  ]);
});

test("2611.0033 Arch check refuses kill calls outside two files: kill(2) in Swift is called in the app's wiring and the tests' fence only", () => {
  const send = "func f() {\n    kill(pid, SIGTERM)\n}\n";
  const forms = ["Darwin.kill(1, 0)", "killpg(1, 0)", "_ = kill (1, 0)", "Foundation.kill(1, 0)", "`kill`(1, 0)", "// kill(1, 0)", "skill(1)", "let kill = 1", "kill_all()"].join("\n");
  const run = arch(
    repo({
      "app/Sources/TarmacApp/AppController+Connection.swift": send,
      "app/Tests/TarmacKitTests/OwnChild.swift": send,
      "app/Sources/TarmacKit/DaemonClient.swift": send,
      "app/Sources/TarmacKit/Forms.swift": forms,
      "app/Sources/TarmacApp/Other.swift": send,
      "app/Sources/tarmac-smoke/main.swift": send,
      "app/Tests/TarmacKitTests/DaemonClientTests.swift": send,
      "app/Tests/TarmacTermTests/XTests.swift": send,
      "scripts/qa/x.swift": send,
      "app/Tests/TarmacKitTests/FormsTests.swift": "",
    }),
  );

  assert.deepEqual(summaries(run), [SWIFT_SIGNAL]);
  assert.deepEqual(places(run), [
    "app/Sources/TarmacApp/Other.swift:2",
    "app/Sources/TarmacKit/DaemonClient.swift:2",
    "app/Sources/TarmacKit/Forms.swift:1",
    "app/Sources/TarmacKit/Forms.swift:2",
    "app/Sources/TarmacKit/Forms.swift:3",
    "app/Sources/TarmacKit/Forms.swift:4",
    "app/Sources/TarmacKit/Forms.swift:5",
    "app/Sources/tarmac-smoke/main.swift:2",
    "app/Tests/TarmacKitTests/DaemonClientTests.swift:2",
    "app/Tests/TarmacTermTests/XTests.swift:2",
  ]);
});

test("#490: the system clipboard is named in no test", () => {
  const use = "func f() {\n    NSPasteboard.general.clearContents()\n    // NSPasteboard.general\n    let p = NSPasteboard .general\n    let own = NSPasteboard.withUniqueName()\n    let other = NSPasteboard.generalPurpose\n    let named = NSPasteboard(name: .general)\n    let typed: NSPasteboard = .general\n    let name = NSPasteboard.Name.general\n}\n";
  const run = arch(
    repo({
      "app/Tests/TarmacTermTests/TerminalViewTests.swift": use,
      "app/Tests/TarmacKitTests/ATests.swift": use,
      "app/Sources/TarmacKit/A.swift": "",
      "app/Sources/TarmacTerm/TerminalView.swift": use,
      "scripts/qa/x.swift": use,
    }),
  );

  assert.deepEqual(summaries(run), [CLIPBOARD]);
  assert.deepEqual(places(run), [2, 4, 7, 8, 9].map((line) => `app/Tests/TarmacKitTests/ATests.swift:${line}`).concat([2, 4, 7, 8, 9].map((line) => `app/Tests/TarmacTermTests/TerminalViewTests.swift:${line}`)));
});

test("Debug assertions override is reported / Profile override forms are reported: debug-assertions in any profile table is reported at its line, and nowhere else", () => {
  const workspace = [PINNED, "[profile.release]", "lto = true", "debug-assertions = true", "[profile.dev]", "# debug-assertions = false", "opt-level = 1", "[profile.dev.package.foo]", "debug-assertions = false"].join("\n");
  const crate = "[package]\nname = \"x\"\ndebug-assertions = false\n[profile.dev]\ndebug-assertions = false\n";

  const config = "[profile.dev]\ndebug-assertions = false\n";
  const run = arch(repo({ [CARGO]: workspace, "core/crates/x/Cargo.toml": crate, "core/.cargo/config.toml": config, ".cargo/config.toml": config }));

  assert.deepEqual(summaries(run), [PROFILE]);
  assert.deepEqual(places(run), [".cargo/config.toml:2", "core/.cargo/config.toml:2", "core/Cargo.toml:13", "core/Cargo.toml:8", "core/crates/x/Cargo.toml:5"]);
});

test("Profile override forms are reported: a table header with a comment after it is still a header", () => {
  const run = arch(repo({ [CARGO]: `${PINNED}[profile.dev] # for local builds\ndebug-assertions = false\n` }));

  assert.deepEqual(places(run), ["core/Cargo.toml:6"]);
});

test("Profile override forms are reported: an array-of-tables header ends a profile table, and a header may have spaces inside", () => {
  const ended = `${PINNED}[profile.dev]\nopt-level = 1\n[[bin]]\ndebug-assertions = false\n`;
  const spaced = `${PINNED}[ profile.dev ]\ndebug-assertions = false\n`;

  assert.equal(arch(repo({ [CARGO]: ended })).code, 0);
  assert.deepEqual(places(arch(repo({ [CARGO]: spaced }))), ["core/Cargo.toml:6"]);
});

test("Debug assertions override is reported: a profile with no debug-assertions key passes", () => {
  assert.equal(arch(repo({ [CARGO]: `${PINNED}[profile.release]\nlto = true\n` })).code, 0);
});

test("Unpinned serde stack is reported / Serde near misses are not reported: each of the three serde crates must be there, with a version that starts with =", () => {
  const loose = '[workspace.package]\nversion = "1"\n\n[workspace.dependencies]\nserde = "1.0"\nrmp-serde = { version = "1.3.1" }\nserde_json = "1"\n\n[other]\nserde_bytes = "=0.11.19"\n';

  const run = arch(repo({ [CARGO]: loose }));

  assert.deepEqual(summaries(run), [SERDE]);
  assert.deepEqual(places(run), ["core/Cargo.toml:4", "core/Cargo.toml:5", "core/Cargo.toml:6"]);
});

test("Unpinned serde stack is reported / Serde near misses are not reported: a path dependency has no version to pin, and a missing table is reported at line 1", () => {
  const byPath = '[workspace.dependencies]\nserde = { path = "../serde" }\nrmp-serde = "=1.3.1"\nserde_bytes = "=0.11.19"\n';

  assert.deepEqual(places(arch(repo({ [CARGO]: byPath }))), ["core/Cargo.toml:2"]);
  assert.deepEqual(places(arch(repo({ [CARGO]: "[workspace]\n" }))), ["core/Cargo.toml:1"]);
});

test("Serde near misses are not reported: a key that only ends in version is not the version", () => {
  const sly = '[workspace.dependencies]\nserde = { default-version = "=1", version = "1.0" }\nrmp-serde = "=1.3.1"\nserde_bytes = "=0.11.19"\n';

  assert.deepEqual(places(arch(repo({ [CARGO]: sly }))), ["core/Cargo.toml:2"]);
});

test("Kit module without tests is reported / Exception entries are checked for staleness: a kit module needs its test file or an entry; a slice needs neither", () => {
  const run = arch(
    repo({
      [`${KIT}/Tested.swift`]: "",
      "app/Tests/TarmacKitTests/TestedTests.swift": "",
      [`${KIT}/Bare.swift`]: "",
      [`${KIT}/Listed.swift`]: "",
      [`${KIT}/OffscreenHintLayout+PillStack.swift`]: "",
      [`${KIT}/Nested/Deep.swift`]: "",
      [LIST]: JSON.stringify([{ module: "Listed", issue: "#1", reason: "r" }]),
    }),
  );

  assert.deepEqual(summaries(run), [KIT_TESTS]);
  assert.deepEqual(places(run), [`${KIT}/Bare.swift:1`, `${KIT}/Nested/Deep.swift:1`], "a module in a subfolder is a module too");
});

test("Kit module without tests is reported / Exception entries are checked for staleness: an entry that is no longer needed is reported at the line of its module", () => {
  const list = '[\n  {\n    "module": "Tested",\n    "issue": "#1",\n    "reason": "r"\n  },\n  {\n    "module": "Gone",\n    "issue": "#1",\n    "reason": "r"\n  }\n]\n';

  const run = arch(repo({ [`${KIT}/Tested.swift`]: "", "app/Tests/TarmacKitTests/TestedTests.swift": "", [LIST]: list }));

  assert.deepEqual(summaries(run), [KIT_TESTS]);
  assert.deepEqual(places(run), [`${LIST}:3`, `${LIST}:8`]);
});

test("Two broken rules give two blocks in order: two broken rules give two blocks, in the order of the rules, each with its reason and next step", () => {
  const run = arch(repo({ [CARGO]: `${PINNED}[profile.dev]\ndebug-assertions = false\n`, [`${KIT}/A.swift`]: "import AppKit\n", "app/Tests/TarmacKitTests/ATests.swift": "" }));

  assert.equal(run.code, 1);
  assert.equal(run.out, "");
  assert.deepEqual(run.err, [
    `✗ arch: ${KIT_IMPORTS}`,
    `  at   ${KIT}/A.swift:1`,
    "  why  TarmacKit holds the pure decisions and is the only layer with unit tests",
    "  fix  move the code that needs the module into TarmacApp, and pass the value in",
    "  then make arch-check",
    `✗ arch: ${PROFILE}`,
    "  at   core/Cargo.toml:6",
    "  why  the daemon and the CLI pick their channel from debug_assertions; a profile that changes it moves a debug build onto the installed app's socket and state",
    "  fix  remove the debug-assertions key",
    "  then make arch-check",
    "",
  ]);
});

test("Several places give one sorted block: several places of one rule are one block, in byte order", () => {
  const pad = (n) => "\n".repeat(n - 1);
  const run = arch(
    repo({
      [`${KIT}/Zeta.swift`]: `${pad(9)}import AppKit\n`,
      [`${KIT}/Alpha.swift`]: `${pad(10)}import AppKit\n`,
      "app/Tests/TarmacKitTests/ZetaTests.swift": "",
      "app/Tests/TarmacKitTests/AlphaTests.swift": "",
    }),
  );

  assert.deepEqual(summaries(run), [KIT_IMPORTS]);
  assert.deepEqual(places(run), [`${KIT}/Alpha.swift:10`, `${KIT}/Zeta.swift:9`]);
});

for (const [name, files, why] of [
  ["missing", { [LIST]: null }, `${LIST} is missing`],
  ["not JSON", { [LIST]: "[ nope" }, `${LIST} is not valid JSON`],
  ["not a list", { [LIST]: "{}" }, `${LIST} is not a list`],
  ["an entry with no reason", { [LIST]: '[{"module": "A", "issue": "#1"}]' }, `${LIST} entry 1 needs module, issue, reason, each a text that is not empty`],
  ["an entry with no module", { [LIST]: '[{"issue": "#1", "reason": "r"}]' }, `${LIST} entry 1 needs module, issue, reason, each a text that is not empty`],
  ["an entry with an empty issue", { [LIST]: '[{"module": "A", "issue": "", "reason": "r"}]' }, `${LIST} entry 1 needs module, issue, reason, each a text that is not empty`],
  ["two entries for one module", { [LIST]: '[{"module": "A", "issue": "#1", "reason": "r"}, {"module": "A", "issue": "#1", "reason": "r"}]' }, `${LIST} names A twice`],
]) {
  test(`Bad exceptions list or no repository exits 2 / Exception entries are checked for staleness: an exceptions list that is ${name} cannot run the check`, () => {
    const run = arch(repo({ ...files, [`${KIT}/A.swift`]: "import AppKit\n" }));

    assert.equal(run.code, 2);
    assert.equal(run.out, "");
    assert.deepEqual(run.err.slice(0, 2), ["✗ arch: cannot run the architecture check", `  why  ${why}`]);
    assert.deepEqual(summaries(run), ["cannot run the architecture check"], "no rule runs");
  });
}

test("Bad exceptions list or no repository exits 2: with no core/Cargo.toml, and outside a git repository, the check cannot run", () => {
  const noCargo = arch(repo({ [CARGO]: null }));
  const outside = arch(scratch());

  assert.deepEqual([noCargo.code, noCargo.err[1]], [2, `  why  ${CARGO} is missing`]);
  assert.deepEqual([outside.code, outside.err[0]], [2, "✗ arch: not in a git repository"]);
});

test("Bad exceptions list or no repository exits 2 / Working tree content of tracked files is read: an untracked file is not read; a tracked file is read as it is in the working tree; a deleted one is skipped", () => {
  const dir = repo({ [`${KIT}/Tracked.swift`]: "import Foundation\n", "app/Tests/TarmacKitTests/TrackedTests.swift": "", [`${KIT}/Deleted.swift`]: "import AppKit\n" });
  write(dir, { [`${KIT}/Untracked.swift`]: "import AppKit\n", [`${KIT}/Tracked.swift`]: "import AppKit\n" });
  rmSync(join(dir, `${KIT}/Deleted.swift`));

  const run = arch(dir);

  assert.equal(run.code, 1);
  assert.deepEqual(places(run), [`${KIT}/Tracked.swift:1`]);
});

test("Exception entries are checked for staleness: a stale entry is placed at its module's line, whatever characters the name has and however the entry is laid out", () => {
  const list = '[\n  { "issue": "#1",\n    "module":\n      "A(",\n    "reason": "r" }\n]\n';

  const run = arch(repo({ [LIST]: list }));

  assert.equal(run.code, 1);
  assert.deepEqual(places(run), [`${LIST}:4`]);
});

test("a file that cannot be read cannot run the check: it is not a broken rule", () => {
  const dir = repo({ [`${KIT}/A.swift`]: "import Foundation\n", "app/Tests/TarmacKitTests/ATests.swift": "" });
  chmodSync(join(dir, `${KIT}/A.swift`), 0o000);

  const run = arch(dir);
  chmodSync(join(dir, `${KIT}/A.swift`), 0o644);

  assert.equal(run.code, 2);
  assert.equal(run.err[0], "✗ arch: cannot run the architecture check");
});

test("a rule that throws is reported in arch's own words: the error, what to correct, and the next command", () => {
  const dir = repo({ [`${KIT}/A.swift`]: "import Foundation\n", "app/Tests/TarmacKitTests/ATests.swift": "" });
  chmodSync(join(dir, `${KIT}/A.swift`), 0o000);

  const run = arch(dir);
  chmodSync(join(dir, `${KIT}/A.swift`), 0o644);

  assert.equal(run.code, 2);
  assert.equal(run.out, "");
  assert.match(run.err[1], /^ {2}why {2}\S/);
  assert.deepEqual(run.err.slice(2), ["  fix  correct what the line above names", "  then make arch-check", ""]);
});

const SKIP = "#[rustfmt::skip] has no reason in a // comment beside it";
const NAMES = "a Rust function is named get_…, or a test function test_…";
const THISERROR = "a crate depends on thiserror";
const MILESTONE = "an integration suite is named for a milestone";
const UNCHECKED = "@unchecked Sendable has no comment directly above it";
const TEST_CLASS = "a Swift test file does not declare final class <its name>: XCTestCase";

test("#496: #[rustfmt::skip] needs a // reason on the line above it, over other attributes, or after it on its line", () => {
  const source = [
    "#[rustfmt::skip]",
    "fn a() {}",
    "// the table reads as a grid",
    "#[rustfmt::skip]",
    "const B: [u8; 2] = [1, 2];",
    "#[rustfmt::skip] // the table reads as a grid",
    "const C: u8 = 1;",
    "/// The item's doc, not a reason for the skip.",
    "#[rustfmt::skip]",
    "fn d() {}",
    "// the table reads as a grid",
    "#[cfg(test)]",
    "#[rustfmt::skip]",
    "mod e {}",
    "#![rustfmt::skip]",
    "// #[rustfmt::skip]",
    "fn g() {}",
    'const F: &str = "#[rustfmt::skip]";',
    "#[rustfmt::skip::macros(vec)]",
    "#[rustfmt::skip] //",
  ].join("\n");

  const run = arch(repo({ "core/crates/x/src/lib.rs": source }));

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [SKIP]);
  assert.deepEqual(places(run), [1, 15, 19, 20, 9].map((line) => `core/crates/x/src/lib.rs:${line}`));
});

test("#496: a function named get_… is reported, and test_… only on a function a test attribute marks", () => {
  const source = [
    "fn get_board() {}",
    "pub(crate) async fn get_x() {}",
    "fn board() {}",
    "#[test]",
    "fn test_board() {}",
    '#[tokio::test(flavor = "multi_thread", worker_threads = 2)]',
    "/// Its doc.",
    "async fn test_restore() {}",
    "fn test_dir() -> u8 { 1 }",
    "#[cfg(test)]",
    "fn test_helper() {}",
    "// fn get_x() {}",
    '    "fn get_x() {}",',
    "fn getter() {}",
    "#[test] fn test_inline() {}",
    "fn budget_x() {}",
    "#[test]",
    "fn shows_the_board() {}",
  ].join("\n");

  const run = arch(repo({ "core/crates/x/src/lib.rs": source }));

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [NAMES]);
  assert.deepEqual(places(run), [1, 15, 2, 5, 8].map((line) => `core/crates/x/src/lib.rs:${line}`));
});

test("#496: thiserror in a dependency table of any Cargo.toml is reported, in each form a manifest names it", () => {
  const crate = [
    "[package]",
    'name = "a"',
    'description = "no thiserror"',
    "[dependencies]",
    'anyhow = "1"',
    'thiserror = "2"',
    '# thiserror = "2"',
    'thiserror-impl = "2"',
    "[dev-dependencies]",
    "thiserror.workspace = true",
    "[build-dependencies]",
    'err = { package = "thiserror", version = "2" }',
    "[target.'cfg(unix)'.dependencies]",
    '"thiserror" = "2"',
    "[dependencies.thiserror]",
    'version = "2"',
    "[features]",
    "thiserror = []",
  ].join("\n");

  const run = arch(repo({ [CARGO]: `${PINNED}thiserror = "2"\n`, "core/crates/a/Cargo.toml": crate, "core/Cargo.lock": '[[package]]\nname = "thiserror"\n' }));

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [THISERROR]);
  assert.deepEqual(places(run), ["core/Cargo.toml:5", ...[10, 12, 14, 15, 6].map((line) => `core/crates/a/Cargo.toml:${line}`)]);
});

test("#496: a suite under a crate's tests/ named for a closed milestone is reported; helpers, fixtures and other names are not", () => {
  const run = arch(
    repo({
      "core/crates/tarmacd/tests/m0_basics.rs": "",
      "core/crates/tarmacd/tests/restore_m2_integration.rs": "",
      "core/crates/tarmac-cli/tests/v4c.rs": "",
      "core/crates/tarmacd/tests/M3_edit.rs": "",
      "core/crates/tarmacd/tests/boards_integration.rs": "",
      "core/crates/tarmacd/tests/v2_state.rs": "",
      "core/crates/tarmacd/tests/m0basics.rs": "",
      "core/crates/tarmacd/tests/common/m0.rs": "",
      "core/crates/tarmacd/tests/fixtures/m0.json": "",
      "core/crates/tarmacd/src/state/tests/m1.rs": "",
    }),
  );

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [MILESTONE]);
  assert.deepEqual(places(run), ["core/crates/tarmac-cli/tests/v4c.rs:1", "core/crates/tarmacd/tests/M3_edit.rs:1", "core/crates/tarmacd/tests/m0_basics.rs:1", "core/crates/tarmacd/tests/restore_m2_integration.rs:1"]);
});

test("#496: @unchecked Sendable needs a comment above its declaration, over attributes and the declaration's earlier lines", () => {
  const source = [
    "final class A: @unchecked Sendable {}",
    "/// Guarded by `lock`.",
    "final class B: @unchecked Sendable {}",
    "// `lock` guards every stored property.",
    "@available(macOS 26, *)",
    "final class C: @unchecked Sendable {}",
    "final class D: @unchecked Sendable {}  // `lock`",
    "// `lock` guards it.",
    "final class E: NSObject,",
    "    @unchecked Sendable {}",
    "// @unchecked Sendable",
    "let x = 1",
    'let s = "@unchecked Sendable"',
    "extension F: @unchecked Sendable {}",
  ].join("\n");

  const run = arch(repo({ "app/Sources/TarmacApp/A.swift": source }));

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [UNCHECKED]);
  assert.deepEqual(places(run), [1, 14, 7].map((line) => `app/Sources/TarmacApp/A.swift:${line}`));
});

test("#496: a test file that declares an XCTestCase class declares final class <its name>, under app/Tests only", () => {
  const kit = "app/Tests/TarmacKitTests";
  const run = arch(
    repo({
      [`${kit}/ATests.swift`]: "final class ATests: XCTestCase {}\n",
      [`${kit}/BTests.swift`]: "import XCTest\n\nfinal class BLayoutTests: XCTestCase {}\n",
      [`${kit}/CTests.swift`]: "class CTests: XCTestCase {}\n",
      [`${kit}/DTests.swift`]: "@MainActor\nfinal class DTests: XCTestCase {}\nfinal class DPointerTests: XCTestCase {}\n",
      [`${kit}/ETests.swift`]: "",
      [`${kit}/FTests.swift`]: "// final class FTests: XCTestCase\nfinal class Other: XCTestCase {}\n",
      [`${kit}/HTests.swift`]: "@MainActor final public class HTests: XCTestCase, Sendable {}\n",
      [`${kit}/Fixtures.swift`]: "final class Helper {}\n",
      "app/Tests/TarmacTermTests/TermTests.swift": "final class TerminalTests: XCTestCase {}\n",
      "app/Sources/TarmacApp/GTests.swift": "final class Other: XCTestCase {}\n",
    }),
  );

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [TEST_CLASS]);
  assert.deepEqual(places(run), [`${kit}/BTests.swift:3`, `${kit}/CTests.swift:1`, `${kit}/FTests.swift:2`, "app/Tests/TarmacTermTests/TermTests.swift:1"]);
});

test("#496: a tree that keeps the six rules passes", () => {
  const run = arch(
    repo({
      "core/crates/x/src/lib.rs": "// the table reads as a grid\n#[rustfmt::skip]\nconst A: u8 = 1;\nfn board() {}\n#[test]\nfn shows_the_board() {}\n",
      "core/crates/x/Cargo.toml": '[dependencies]\nanyhow = "1"\n',
      "core/crates/x/tests/boards_integration.rs": "",
      "app/Sources/TarmacApp/A.swift": "/// `lock` guards it.\nfinal class A: @unchecked Sendable {}\n",
      "app/Tests/TarmacKitTests/ATests.swift": "final class ATests: XCTestCase {}\n",
    }),
  );

  assert.deepEqual(run, { code: 0, out: "", err: [""] });
});

test("#496 review: get_ is reported indented and behind each modifier; API-guideline names, an extern fn and a same-line reason are not; an indented test_ is", () => {
  const source = [
    "impl X {",
    "    pub fn get_x(&self) {}",
    "    pub const fn get_c() {}",
    "    unsafe fn get_u() {}",
    "    pub(crate) async fn get_a() {}",
    "    fn get_mut(&mut self) {}",
    "    fn get_unchecked(&self) {}",
    "    fn get_unchecked_mut(&mut self) {}",
    "    fn get_or_insert(&mut self) {}",
    "    fn get_or_default(&self) {}",
    "    fn get_mutable(&self) {}",
    "    fn get_name(&self) {} // the foreign trait Named fixes this name",
    "    fn get_y(&self) {} //",
    "}",
    'extern "C" fn get_version() {}',
    'unsafe extern "C" {',
    "    pub fn get_errno() -> i32;",
    "    pub fn get_pid() -> i32; // the C library names it",
    "}",
    "mod t {",
    "    #[test]",
    "    fn test_y() {}",
    "}",
  ].join("\n");

  const run = arch(repo({ "core/crates/x/src/lib.rs": source }));

  assert.deepEqual(summaries(run), [NAMES]);
  assert.deepEqual(places(run), [11, 13, 17, 2, 22, 3, 4, 5].map((line) => `core/crates/x/src/lib.rs:${line}`));
});

test("#496 review: a metadata table named dependencies is not a dependency table", () => {
  const crate = '[package]\nname = "a"\n[package.metadata.dependencies]\nthiserror = "2"\n';
  const workspace = `${PINNED}[workspace.metadata.dependencies]\nthiserror = "2"\n`;

  assert.deepEqual(arch(repo({ [CARGO]: workspace, "core/crates/a/Cargo.toml": crate })), { code: 0, out: "", err: [""] });
});

test("#496 review: a shared base case is not judged, and a misnamed class behind a same-line attribute is", () => {
  const kit = "app/Tests/TarmacKitTests";
  const run = arch(
    repo({
      [`${kit}/BaseCase.swift`]: "class BaseCase: XCTestCase {}\n",
      [`${kit}/XTests.swift`]: "@MainActor final class XOtherTests: XCTestCase {}\n",
    }),
  );

  assert.deepEqual(summaries(run), [TEST_CLASS]);
  assert.deepEqual(places(run), [`${kit}/XTests.swift:1`]);
});

test("#496 review: the comment above @unchecked Sendable may sit over a line of several attributes", () => {
  const source = "// `lock` guards it.\n@MainActor @preconcurrency\nfinal class G: @unchecked Sendable {}\n";

  assert.equal(arch(repo({ "app/Sources/TarmacApp/G.swift": source })).code, 0);
});

test("#496 review: a // reason above the item's doc comment is the skip's reason", () => {
  const source = "// the table reads as a grid\n/// The table.\n#[rustfmt::skip]\nconst A: u8 = 1;\n";

  assert.equal(arch(repo({ "core/crates/x/src/lib.rs": source })).code, 0);
});

const CODECS = "a Msg variant of the Rust codec has no decode case or no encode in the Swift codec";

test("#496: each Msg variant, unit, struct or tuple, needs a decode case and an encode in the Swift codec, or is reported at its line", () => {
  const msg = rustMsg(
    "    Ack,",
    "    /// A doc comment and a field's attribute are not variants.",
    "    Open {",
    "        #[serde(default)]",
    "        path: String,",
    "    },",
    "    DocOpened(DocEntry),",
    "    BoardCreate,",
    "    TermsList,",
  );
  const codec = swiftCodec(["ack", "open", "board_create"], ['return Self.tagged("ack")', 'return Self.tagged("doc_opened")', 'return Self.tagged("board_create")']);

  const run = arch(repo({ [MSG]: msg, [MESSAGES]: codec }));

  assert.equal(run.code, 1);
  assert.deepEqual(summaries(run), [CODECS]);
  assert.deepEqual(places(run), [10, 12, 6].map((line) => `${MSG}:${line}`));
});

test("#496: an encode through another helper counts; a field name in the encode body, or a tag outside it, does not", () => {
  const msg = rustMsg("    Ack,", "    Resume {", "        cmd: String,", "    },", "    Terms(Vec<TermInfo>),");
  const codec = swiftCodec(["ack", "resume", "terms"], ['return Self.tagged("ack")', 'return Self.resumeValue("resume", cmd: cmd)', 'return Self.tagged("list") { $0.put("terms", x) }']);

  const run = arch(repo({ [MSG]: msg, [MESSAGES]: `${codec}let other = tagged("terms")\n` }));

  assert.deepEqual(summaries(run), [CODECS]);
  assert.deepEqual(places(run), [`${MSG}:8`]);
});

test("#496: the #[serde(other)] catch-all has no tag and needs no case; #[serde(rename)] names a variant's tag", () => {
  const msg = rustMsg("    #[serde(rename = \"hi\")]", "    Hello,", "    #[serde(other)]", "    Unknown,");
  const codec = swiftCodec(["hi"], ['return Self.tagged("hi")']);

  assert.deepEqual(arch(repo({ [MSG]: msg, [MESSAGES]: codec })), { code: 0, out: "", err: [""] });
});

const READS = " (the codec rule in scripts/check/arch.mjs reads this path)";

for (const [name, files, why] of [
  ["the Rust codec is missing", { [MSG]: null }, `${MSG} is missing`],
  ["the Swift codec is missing", { [MESSAGES]: null }, `${MESSAGES} is missing`],
  ["no Msg enum is found", { [MSG]: "pub enum Other {\n}\n" }, `${MSG} has no pub enum Msg`],
  ["the Msg enum names its tags another way", { [MSG]: rustMsg("    Ack,").replace(', rename_all = "snake_case"', "") }, `${MSG}: pub enum Msg is not #[serde(tag = "t", rename_all = "snake_case")]`],
  ["the Swift codec has no decode", { [MESSAGES]: swiftCodec([], []).replace("func decode", "func read") }, `${MESSAGES} has no static func decode(_: MsgPackValue)`],
  ["the Swift codec has no encodedValue", { [MESSAGES]: swiftCodec([], []).replace("encodedValue", "value") }, `${MESSAGES} has no func encodedValue()`],
  ["encodedValue has no end", { [MESSAGES]: swiftCodec(["ack"], ['return Self.tagged("ack")']).replace(/\n {4}\}\n\}\n$/, "\n}\n") }, `${MESSAGES} has no end of func encodedValue()`],
  ["decode has no switch", { [MESSAGES]: swiftCodec(["ack"], ['return Self.tagged("ack")']).replace("switch t {", "if t {") }, `${MESSAGES} has no switch in static func decode(_: MsgPackValue)`],
]) {
  test(`#496: the check cannot run when ${name}`, () => {
    const run = arch(repo(files));

    assert.equal(run.code, 2);
    assert.deepEqual(run.err.slice(0, 2), ["✗ arch: cannot run the architecture check", `  why  ${why}${READS}`]);
  });
}

test("#496: the real codecs, as they are in this tree, pass", () => {
  const root = join(import.meta.dirname, "..", "..");
  const real = (path) => readFileSync(join(root, path), "utf8");

  assert.deepEqual(arch(repo({ [MSG]: real(MSG), [MESSAGES]: real(MESSAGES) })), { code: 0, out: "", err: [""] });
});

test("#496 review: a tag in a // comment is neither a decode case nor an encode", () => {
  const msg = rustMsg("    Ack,", "    NewX,");
  const codec = swiftCodec(["ack"], ['return Self.tagged("ack") // Self.tagged("new_x")']).replace('        case "ack":', '        // case "new_x":\n        case "ack":');

  const run = arch(repo({ [MSG]: msg, [MESSAGES]: codec }));

  assert.deepEqual(summaries(run), [CODECS]);
  assert.deepEqual(places(run), [`${MSG}:5`]);
});

test("#496 review: a case of a switch nested in decode is not a decode case; a // inside a tag's string is not a comment", () => {
  const msg = rustMsg("    Ack,", "    BoardSwitch,", "    #[serde(rename = \"a//b\")]", "    Slashed,");
  const nested = ['        case "ack":', "            switch kind {", '            case "board_switch":', "                return .x", "            default:", "                return .x", "            }"].join("\n");
  const codec = swiftCodec(["a//b"], ['return Self.tagged("ack")', 'return Self.tagged("board_switch")', 'return Self.tagged("a//b")']).replace("        switch t {", `        switch t {\n${nested}`);

  const run = arch(repo({ [MSG]: msg, [MESSAGES]: codec }));

  assert.deepEqual(summaries(run), [CODECS]);
  assert.deepEqual(places(run), [`${MSG}:5`]);
});

test("#496 review: only a call of Self.<helper> is an encode, not another helper of the fields", () => {
  const msg = rustMsg("    Ack,", "    BoardSwitch,");
  const codec = swiftCodec(["ack", "board_switch"], ['return Self.tagged("ack")', 'return Self.tagged("x") { $0.putOpt("board_switch", y) }']);

  const run = arch(repo({ [MSG]: msg, [MESSAGES]: codec }));

  assert.deepEqual(summaries(run), [CODECS]);
  assert.deepEqual(places(run), [`${MSG}:5`]);
});

const ALLOW = "#[allow] or #![allow] is used outside a shared tests/common harness";

test("#496 review: an inner or outer allow is reported in src and in a test file, at its line", () => {
  const source = '#![allow(dead_code, reason = "r")]\nfn a() {}\n#[allow(unused)]\nfn b() {}\n  #[ allow (x)]\nfn c() {}\n';

  const run = arch(repo({ "core/crates/x/src/lib.rs": source, "core/crates/x/tests/y.rs": source, "core/crates/x/tests/common/other.rs": source }));

  assert.deepEqual(summaries(run), [ALLOW]);
  assert.deepEqual(
    places(run),
    ["core/crates/x/src/lib.rs", "core/crates/x/tests/common/other.rs", "core/crates/x/tests/y.rs"].flatMap((path) => [1, 3, 5].map((line) => `${path}:${line}`)),
  );
});

test("#496 review: the two shared harnesses may allow; an expect, a comment and a string are not an allow", () => {
  const harness = '#![allow(dead_code, reason = "r")]\n#[allow(unused_imports, reason = "r")]\npub(crate) use a::*;\n';
  const source = '#[expect(dead_code, reason = "r")]\nfn a() {}\n// #[allow(x)] is refused\nconst S: &str = "#[allow(x)]";\n';

  const run = arch(repo({ "core/crates/tarmacd/tests/common/mod.rs": harness, "core/crates/tarmac-cli/tests/common/mod.rs": harness, "core/crates/x/src/lib.rs": source }));

  assert.deepEqual(run, { code: 0, out: "", err: [""] });
});
