import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { chmodSync, copyFileSync, cpSync, existsSync, readFileSync, rmSync } from "node:fs";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

import "./test-env.mjs";

import { git, scratchIn, write } from "./test-support.mjs";

const RELEASE = join(dirname(fileURLToPath(import.meta.url)), "..", "release.sh");
const scratch = scratchIn("release-test-");

const REPO = "pingeplin/tarmac";
const VERSION = "1.2.3";
const KEY = "b3VyLWtleQ==";
const APPCAST = "packaging/appcast.xml";
const DMG = `dist/Tarmac-${VERSION}.dmg`;
const TOOLS = "app/.build/artifacts/app/Sparkle/bin";
const ADDRESS = `https://github.com/${REPO}/releases/download/v${VERSION}`;
const FEED = `https://github.com/${REPO}/releases/latest/download/appcast.xml`;

const plist = (body) => `<?xml version="1.0" encoding="UTF-8"?>\n<plist version="1.0"><dict>${body}</dict></plist>\n`;

const item = ({ version = VERSION, url = `${ADDRESS}/Tarmac-${version}.dmg`, signature = ' sparkle:edSignature="dmg-ok"' } = {}) =>
  `        <item>\n            <sparkle:version>${version}</sparkle:version>\n            <enclosure url="${url}" length="4"${signature}></enclosure>\n        </item>\n`;
const APP = "com.tarmac.desktop";
const feed = (...items) => `<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">\n    <channel>\n        <sparkle:bundleIdentifier>${APP}</sparkle:bundleIdentifier>\n${items.join("")}    </channel>\n</rss><!-- sparkle-signatures:\nedSignature: feed-ok\n-->\n`;

// ------------------------------------------------------------- the stubs

const sh = (body) => `#!/bin/bash\nset -eu\necho "$(basename "$0") $*" >> "$CALLS"\n${body}\n`;
/** A tool of Sparkle's: without the account it would use the key of another one. */
const signing = (body) => sh(`case " $* " in *" --account tarmac "*) ;; *) echo "no key for this account"; exit 1 ;; esac${body}`);

/** Sparkle's tools with the rules of the real ones that release.sh depends on. */
const SPARKLE = {
  generate_keys: signing(`
case " $* " in *" -p "*) ;; *) echo made > "$STATE/new-key"; exit 0 ;; esac
[ "$KEYCHAIN" != none ] || { echo "ERROR: No existing signing key found!"; exit 1; }
echo "$KEYCHAIN"`),
  // Adds its item to a feed that is already at the output path.
  generate_appcast: signing(`
[ "\${APPCAST_TOOL:-}" != fails ] || exit 1
out= dir= prefix=
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    --download-url-prefix) prefix="$2"; shift 2 ;;
    --*) shift 2 ;;
    *) dir="$1"; shift ;;
  esac
done
ls "$dir" | grep '\\.dmg$' > "$STATE/archives"
stat -f %FB "$dir"/*.dmg >> "$STATE/dates"
out="\${out:-$dir/appcast.xml}"
old="$([ ! -f "$out" ] || sed -n '/<item>/,/<\\/item>/p' "$out")"
{ sed '/<\\/channel>/,$d' "$STATE/feed.xml"; [ -z "$old" ] || echo "$old"; sed -n '/<\\/channel>/,$p' "$STATE/feed.xml"; } > "$out.new"
mv "$out.new" "$out"`),
  sign_update: signing(`
file= signature= verify=
while [ $# -gt 0 ]; do
  case "$1" in
    --account) shift 2 ;;
    --verify) verify=1; shift ;;
    *) if [ -z "$file" ]; then file="$1"; else signature="$1"; fi; shift ;;
  esac
done
[ -n "$verify" ] || { echo "a test must not sign" >&2; exit 1; }
case "$file" in
  *.xml) grep -q 'edSignature: feed-ok' "$file" ;;
  *) [ -n "$signature" ] || { echo "needs a signature" >&2; exit 1; }
     [ "$signature" = dmg-ok ] && [ "$(cat "$file")" = dmg1 ] ;;
esac`),
};

const ON_PATH = {
  gh: sh(`
case "$1 $2" in
  "auth status") exit 0 ;;
  "release view") [ -f "$STATE/released" ] && echo false || exit 1 ;;
  "release create")
    touch "$STATE/released"
    for arg in "$@"; do case "$arg" in *.dmg|*.xml) cp "$arg" "$STATE/asset-$(basename "$arg")" ;; esac; done ;;
  "pr list") [ ! -f "$STATE/pr-$4" ] 2>/dev/null || echo 7 ;;
  "pr create") echo "https://github.com/x/y/pull/7" ;;
  "pr checks") [ ! -f "$STATE/checks-fail" ] || { echo "a check failed"; exit 1; }; echo ok ;;
  "pr merge")
    git -C "$REMOTE" update-ref refs/heads/main "refs/heads/release-$VERSION_UNDER_TEST" ;;
  "pr view") echo MERGED ;;
esac`),
  curl: sh(`
url= out=
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2 ;; -*) shift ;; *) url="$1"; shift ;; esac; done
case "$url" in
  ${FEED}) file="$STATE/published.xml"; [ -f "$file" ] || file="$STATE/asset-appcast.xml"; [ ! -f "$STATE/no-feed" ] || exit 22 ;;
  *.dmg) file="$STATE/published.dmg"; [ -f "$file" ] || file="$STATE/asset-$(basename "$url")" ;;
  *) exit 22 ;;
esac
if [ -n "$out" ]; then cp "$file" "$out"; else cat "$file"; fi`),
  swift: sh(`
case " $* " in *" resolve "*) [ -d "${TOOLS}" ] || { mkdir -p "$(dirname "${TOOLS}")"; cp -R "$STATE/tools" "${TOOLS}"; } ;; esac`),
  xcrun: sh("exit 0"),
  spctl: sh('echo "source=Notarized Developer ID"'),
  hdiutil: sh(`
[ "$1" = attach ] || exit 0
while [ "$1" != -mountpoint ]; do shift; done
mkdir -p "$2/Tarmac.app/Contents"
cp "$STATE/app.plist" "$2/Tarmac.app/Contents/Info.plist"`),
};

// ----------------------------------------------------------- the fixture

function executables(dir, files) {
  write(dir, files);
  for (const name of Object.keys(files)) chmodSync(join(dir, name), 0o755);
}

const lock = (version) => `[[package]]\nname = "tarmacd"\nversion = "${version}"\n`;

const placesIn = (root) => ["remote.git", "checkout", "state", "bin"].map((name) => join(root, name));

/** A checkout level with its bare remote, and every tool a stub. */
function makeTemplate() {
  const root = scratch();
  const [remote, checkout, state, bin] = placesIn(root);
  git(root, "init", "-q", "--bare", "-b", "main", remote);
  git(root, "init", "-q", "-b", "main", checkout);
  git(checkout, "config", "user.email", "me@example.invalid");
  git(checkout, "config", "user.name", "Me");
  write(state, { "feed.xml": feed(item()), "app.plist": plist(`<key>CFBundleShortVersionString</key><string>${VERSION}</string>`), calls: "" });
  executables(join(state, "tools"), SPARKLE);
  executables(bin, ON_PATH);
  write(checkout, {
    ".gitignore": "/dist/\n/app/.build/\n",
    "core/Cargo.toml": '[workspace.package]\nversion = "1.2.2"\n',
    "core/Cargo.lock": lock("1.2.2"),
    "packaging/Info.plist": plist(`<key>CFBundleIdentifier</key><string>${APP}</string><key>SUPublicEDKey</key><string>${KEY}</string>`),
    [APPCAST]: feed(item({ version: "1.2.2" })),
  });
  executables(checkout, {
    "scripts/fetch-ghostty-vt.sh": sh("exit 0"),
    "scripts/dmg.sh": sh(`
sed -i '' 's/1\\.2\\.2/${VERSION}/' core/Cargo.toml core/Cargo.lock
mkdir -p dist; printf dmg1 > "${DMG}"; git rev-parse HEAD > "${DMG}.src"`),
  });
  copyFileSync(RELEASE, join(checkout, "scripts/release.sh"));
  executables(join(checkout, TOOLS), SPARKLE);
  git(checkout, "add", "-A");
  git(checkout, "commit", "-q", "-m", "start");
  git(checkout, "push", "-q", remote, "main");
  return root;
}

let template;

/** A copy of the template. `tools: false` leaves Sparkle's tools out of the checkout. */
function fixture({ tools = true } = {}) {
  template ??= makeTemplate();
  const root = scratch();
  cpSync(template, root, { recursive: true });
  const [remote, checkout, state, bin] = placesIn(root);
  if (!tools) rmSync(join(checkout, "app/.build"), { recursive: true });
  const calls = () => readFileSync(join(state, "calls"), "utf8").split("\n").filter(Boolean);
  const env = {
    ...process.env,
    PATH: `${bin}:${process.env.PATH}`,
    STATE: state,
    CALLS: join(state, "calls"),
    REMOTE: remote,
    KEYCHAIN: KEY,
    VERSION,
    VERSION_UNDER_TEST: VERSION,
    GIT_CONFIG_COUNT: "1",
    GIT_CONFIG_KEY_0: `url.${remote}.insteadOf`,
    GIT_CONFIG_VALUE_0: `https://github.com/${REPO}`,
  };
  const bash = (script, vars = {}) => {
    const run = spawnSync("bash", ["-c", `source scripts/release.sh; ${script}`], { cwd: checkout, encoding: "utf8", env: { ...env, ...vars } });
    return { code: run.status, out: run.stdout, err: run.stderr };
  };
  return {
    checkout,
    state,
    release: (vars) => bash("main", vars),
    calls,
    called: (name) => calls().filter((line) => line.startsWith(`${name} `)),
    read: (path) => readFileSync(join(checkout, path), "utf8"),
    onMain: (path) => git(remote, "show", `main:${path}`),
    branches: () => git(remote, "branch", "--format=%(refname:short)").split("\n").filter(Boolean),
    /** Puts `files` on the remote's main, as another machine's merge would. */
    land(files) {
      write(checkout, files);
      git(checkout, "add", "-A");
      git(checkout, "commit", "-q", "-m", "landed");
      git(checkout, "push", "-q", remote, "main");
    },
  };
}

const refused = (run, fixed, pattern) => {
  assert.notEqual(run.code, 0, `it must fail:\n${run.out}`);
  assert.match(run.err + run.out, pattern);
  assert.deepEqual(fixed.branches(), ["main"], "no branch is pushed");
};

// ------------------------------------------------------------- push_pr

test("push_pr gives only the PR number, though a pre-push hook prints", () => {
  const root = scratch();
  const [remote, checkout] = [join(root, "remote.git"), join(root, "checkout")];
  git(root, "init", "-q", "--bare", remote);
  git(root, "init", "-q", checkout);
  git(checkout, "config", "user.email", "me@example.invalid");
  git(checkout, "config", "user.name", "Me");
  write(checkout, { "file.txt": "x\n" });
  executables(checkout, {
    ".git/hooks/pre-push": "#!/bin/sh\necho 'hook: running make test'\n",
    "bin/gh": '#!/bin/sh\n[ "$1 $2" = "pr list" ] && echo 532\n',
  });
  git(checkout, "add", "file.txt");
  git(checkout, "commit", "-q", "-m", "x");
  git(checkout, "switch", "-q", "-c", "release-9.9.9");
  const env = {
    ...process.env,
    PATH: `${join(checkout, "bin")}:${process.env.PATH}`,
    GIT_CONFIG_COUNT: "1",
    GIT_CONFIG_KEY_0: `url.${remote}.insteadOf`,
    GIT_CONFIG_VALUE_0: `https://github.com/${REPO}`,
  };

  const run = spawnSync("bash", ["-c", 'source "$1"; BRANCH=release-9.9.9; push_pr title body', "bash", RELEASE], { cwd: checkout, encoding: "utf8", env });

  assert.equal(run.status, 0, run.stderr);
  assert.equal(run.stdout, "532\n");
  assert.ok(run.stderr.includes("hook: running make test"), "the hook's output stays visible");
});

// ------------------------------------------------- the update-signing key

test("A keychain key that is not the plist's stops the release", () => {
  const f = fixture();

  const run = f.release({ KEYCHAIN: "b3RoZXI=" });

  refused(run, f, /b3RoZXI=/);
  assert.ok(run.err.includes(KEY), "both keys are named");
  assert.deepEqual(f.called("dmg.sh"), []);
});

test("A keychain with no key stops the release", () => {
  const f = fixture();

  const run = f.release({ KEYCHAIN: "none" });

  refused(run, f, /No existing signing key found!/);
  assert.deepEqual(f.called("dmg.sh"), []);
  assert.ok(!existsSync(join(f.state, "new-key")), "no key was made");
});

test("A fresh clone gets the tools before the key check", () => {
  const f = fixture({ tools: false });

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  const names = f.calls().map((line) => line.split(" ")[0]);
  const order = ["fetch-ghostty-vt.sh", "swift", "generate_keys", "dmg.sh"].map((name) => names.indexOf(name));
  assert.deepEqual(order, order.toSorted((a, b) => a - b));
  assert.ok(!order.includes(-1), names.join(" "));
});

for (const [name, version] of [
  ["A pre-release version", "1.2.3-beta"],
  ["A version with a v", "v1.2.3"],
]) {
  test(`${name} is refused`, () => {
    const f = fixture();

    refused(f.release({ VERSION: version }), f, /not x\.y\.z/);

    assert.deepEqual(f.calls(), []);
  });
}

// ---------------------------------------------------------- the appcast

test("The appcast is made for the DMG's version and address", () => {
  const f = fixture();
  write(f.checkout, { "dist/Tarmac-1.2.2.dmg": "old" });

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  const [call, ...more] = f.called("generate_appcast");
  assert.deepEqual(more, []);
  assert.match(call, / --account tarmac /);
  assert.ok(call.includes(` --download-url-prefix ${ADDRESS}/ `), call);
  assert.equal(readFileSync(join(f.state, "archives"), "utf8"), `Tarmac-${VERSION}.dmg\n`);
  assert.equal(f.onMain(APPCAST), feed(item()));
  assert.equal(readFileSync(join(f.state, "asset-appcast.xml"), "utf8"), feed(item()));
  const names = f.calls().map((line) => line.split(" ")[0]);
  assert.ok(names.indexOf("generate_appcast") < names.indexOf("hdiutil"), "both mount the dmg, so the appcast comes first");
});

test("The last release's item is not kept", () => {
  const f = fixture();
  write(f.checkout, { "dist/appcast/appcast.xml": feed(item({ version: "1.2.1" })) });

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  assert.deepEqual(f.onMain(APPCAST).match(/<sparkle:version>.*</g), [`<sparkle:version>${VERSION}<`]);
});

for (const [name, text, why] of [
  ["two versions", feed(item(), item({ version: "1.2.2" })), /one item/],
  ["another app", feed(item()).replace(APP, "com.example.other"), /com\.tarmac\.desktop/],
  ["another version", feed(item({ version: "1.2.4", url: `${ADDRESS}/Tarmac-${VERSION}.dmg` })), /version/],
  ["another address", feed(item({ url: `https://github.com/${REPO}/releases/download/Tarmac-${VERSION}.dmg` })), /address/],
]) {
  test(`An appcast of ${name} is refused`, () => {
    const f = fixture();
    write(f.state, { "feed.xml": text });

    refused(f.release(), f, why);
  });
}

for (const [name, text] of [
  ["whose DMG has no signature", feed(item({ signature: "" }))],
  ["whose own signature is wrong", feed(item()).replace("feed-ok", "feed-bad")],
  ["whose DMG signature is wrong", feed(item()).replace("dmg-ok", "dmg-bad")],
]) {
  test(`An appcast without a valid signature is refused: one ${name}`, () => {
    const f = fixture();
    write(f.state, { "feed.xml": text });

    refused(f.release(), f, /signature/);
  });
}

test("A failed generate_appcast stops the release", () => {
  const f = fixture();

  refused(f.release({ APPCAST_TOOL: "fails" }), f, /could not make the appcast/);
});

// ------------------------------------------------------ a run that resumes

test("A run that stopped before the merge goes on with the same DMG and commit", () => {
  const f = fixture();
  write(f.state, { "checks-fail": "" });
  assert.notEqual(f.release().code, 0);
  const tip = git(f.checkout, "rev-parse", `release-${VERSION}`);
  assert.deepEqual(git(f.checkout, "show", "--format=", "--name-only", tip.trim()).trim().split("\n").toSorted(), ["core/Cargo.lock", "core/Cargo.toml", APPCAST].toSorted());
  rmSync(join(f.state, "checks-fail"));

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  assert.equal(f.called("dmg.sh").length, 1);
  const [first, second, ...more] = readFileSync(join(f.state, "dates"), "utf8").trim().split("\n");
  assert.deepEqual([second, more], [first, []], "the tool dates the item by its file, so both runs must give it the same one");
  assert.equal(git(f.checkout, "rev-parse", "origin/main"), tip);
});

/** A fixture whose main already offers the version and the DMG in dist/. */
function landed({ appcast = feed(item()), tools } = {}) {
  const f = fixture({ tools });
  f.land({ [APPCAST]: appcast, "core/Cargo.toml": `version = "${VERSION}"\n`, "core/Cargo.lock": lock(VERSION) });
  write(f.checkout, { [DMG]: "dmg1" });
  return f;
}

test("A run that stopped after the merge uploads the files of main", () => {
  const f = landed();
  git(f.checkout, "reset", "-q", "--hard", "HEAD~1");
  write(f.checkout, { [APPCAST]: "not main's\n" });

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  assert.deepEqual([...f.called("dmg.sh"), ...f.called("generate_appcast")], []);
  assert.equal(readFileSync(join(f.state, `asset-Tarmac-${VERSION}.dmg`), "utf8"), "dmg1");
  assert.equal(readFileSync(join(f.state, "asset-appcast.xml"), "utf8"), f.onMain(APPCAST));
});

test("A run that stopped after the merge gets the tools again in a fresh clone", () => {
  const f = landed({ tools: false });

  const run = f.release();

  assert.equal(run.code, 0, run.err);
});

for (const [name, spoil] of [
  ["another one", (f) => write(f.checkout, { [DMG]: "dmg2" })],
  ["gone", (f) => rmSync(join(f.checkout, DMG))],
]) {
  test(`A DMG that is not the one main's appcast is signed for stops the release: it is ${name}`, () => {
    const f = landed();
    spoil(f);

    refused(f.release(), f, /release a new version/);

    assert.deepEqual(f.called("gh").filter((line) => line.startsWith("gh release create")), []);
  });
}

test("An appcast of main with a broken signature is not uploaded", () => {
  const f = landed({ appcast: feed(item()).replace("feed-ok", "feed-bad") });

  refused(f.release(), f, /signature/);

  assert.deepEqual(f.called("gh").filter((line) => line.startsWith("gh release create")), []);
});

for (const [name, files] of [
  ["missing", { "no-feed": "" }],
  ["different", { "published.xml": feed(item({ version: "1.2.2" })) }],
]) {
  test(`A published appcast that is not main's fails the release: it is ${name}`, () => {
    const f = landed();
    write(f.state, files);

    refused(f.release(), f, /published appcast/);
  });
}

test("A published DMG that the appcast is not signed for fails the release", () => {
  const f = landed();
  write(f.state, { "published.dmg": "dmg2" });

  refused(f.release(), f, /published dmg/);
});

test("A published release is checked again in a fresh clone", () => {
  const f = landed({ tools: false });
  write(f.state, { released: "", "asset-appcast.xml": feed(item()), "published.dmg": "dmg1" });
  rmSync(join(f.checkout, DMG));

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  assert.match(run.out, /already published/);
});

test("The generated notes say how to install from the DMG and how to update", () => {
  const f = fixture();

  const run = f.release();

  assert.equal(run.code, 0, run.err);
  const notes = f.calls().join("\n");
  assert.match(notes, /drag Tarmac to the Applications folder/);
  assert.match(notes, /Check for Updates…/);
  assert.doesNotMatch(notes, /brew/);
});
