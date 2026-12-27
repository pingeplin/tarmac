// Mutation testing for the Rust workspace (spec 2611.0032): cargo-mutants
// changes one expression at a time in the lines a branch changed and runs the
// tests; a change that no test saw is a finding.
//
// A mutant is the product with one wrong expression, run on this machine. So
// the tool gets a new empty home and only the variables named below: a mutated
// path, and a shell that a mutated daemon starts, cannot reach the real home.

import { spawnSync } from "node:child_process";
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, relative, resolve, sep } from "node:path";

import { repoRoot } from "./git.mjs";
import { blockedFor, failure, runCheck } from "./report.mjs";

/** The cargo-mutants this check was built on. `.github/workflows/mutants.yml` installs the same one. */
export const VERSION = "27.1.0";

const RULE = "mutants";
const THEN = "make mutants";
const INSTALL = `cargo install cargo-mutants --version ${VERSION} --locked`;
const USAGE = "usage: mutants.mjs [--base <ref>] [--all | --file <path>] [--shard <k>/<n>] [--jobs <n>] [--report] [--changed | --shards]\n";
const cannotRun = blockedFor(RULE, THEN);

// How CI cuts the mutants of a pull request into macOS jobs (#608). Each shard
// pays about 8 minutes before its first mutant, so a small diff stays in one;
// GitHub was never seen to run more than 5 of our macOS jobs at once, and a
// pull request needs 3 others, so more than 4 shards would only wait.
const MUTANTS_PER_SHARD = 60;
const MAX_SHARDS = 4;

// What the caller may hand to the tool. Every other variable is dropped: one
// that moves a path (`TARMAC_SOCKET`, `CLAUDE_CONFIG_DIR`, `ZDOTDIR`) must not
// reach a mutant, and `RUSTUP_TOOLCHAIN` would overrule rust-toolchain.toml.
const PASSED = ["PATH", "TMPDIR", "LANG", "LC_ALL", "TERM", "USER", "LOGNAME", "SHELL", "CARGO_TERM_COLOR", "NO_COLOR", "CI", "GITHUB_ACTIONS", "RUNNER_OS", "RUNNER_TEMP"];
// The diff must look the same whatever the user's git config says: the tool
// reads only a `b/` prefix, and a diff it cannot match tests nothing and passes.
// A path with a letter outside ASCII is written as it is, not as a quoted escape.
// `--text`: a file that an attribute or a NUL byte makes binary would give no lines at all.
const DIFF = ["-c", "core.quotePath=false", "diff", "--src-prefix=a/", "--dst-prefix=b/", "--no-ext-diff", "--no-textconv", "--no-color", "--text"];

/** A reason this check cannot run. Thrown where it is found, and returned as its exit-2 result in one place. */
class Blocked extends Error {
  constructor(summary, why, fix) {
    super(summary);
    this.result = cannotRun(summary, why, fix);
  }
}

/** The options of a run, or null for arguments this check does not know. */
function parse(args) {
  const options = { base: "origin/main", all: false, shard: null, file: null, jobs: "2", report: false, changed: false, shards: false };
  const flags = { "--all": "all", "--report": "report", "--changed": "changed", "--shards": "shards" };
  const valued = { "--base": ["base", /./], "--shard": ["shard", /^\d+\/[1-9]\d*$/], "--jobs": ["jobs", /^[1-9]\d*$/], "--file": ["file", /./] };
  for (let at = 0; at < args.length; at++) {
    if (args[at] in flags) options[flags[args[at]]] = true;
    else if (args[at] in valued) {
      const [name, form] = valued[args[at]];
      const value = args[++at];
      if (value === undefined || !form.test(value)) return null;
      options[name] = value;
    } else return null;
  }
  const clash = (options.file && (options.all || options.shard)) || (options.shards && (options.all || options.file || options.shard || options.changed));
  return clash ? null : options;
}

/** The output of a git command in `cwd`, or null when its exit code is none of `passes`. */
function git(cwd, args, passes = [0]) {
  const run = spawnSync("git", args, { cwd, encoding: "utf8", maxBuffer: 256 << 20 });
  return passes.includes(run.status) ? run.stdout : null;
}

/** As `git`, for a command that must work: a failure is never read as an empty diff, which would be a pass with nothing tested. */
function read(cwd, args, passes) {
  const out = git(cwd, args, passes);
  if (out === null) throw new Blocked("cannot read the changes from git", [`\`git ${args.filter((arg) => arg !== "-z").join(" ")}\` failed in core/`], "git status");
  return out;
}

/** The Rust changes under `core/` since the branch left `base`, as a diff with paths from `core/`. */
function rustDiff(core, base) {
  const since = ["the mutants are those in the lines changed since the branch left its base"];
  if (git(core, ["rev-parse", "--verify", "--quiet", `${base}^{commit}`]) === null) throw new Blocked(`${base} names no commit`, since, "git fetch origin, or name the base: make mutants BASE=<ref>");
  const from = git(core, ["merge-base", base, "HEAD"])?.trim();
  if (!from) throw new Blocked(`${base} and HEAD share no history`, since, "make mutants BASE=<ref>");
  const tracked = read(core, [...DIFF, "--relative", from, "--", "*.rs"]);
  // A file that is not yet committed is mutated like the rest. `--no-index` exits 1 when the two differ.
  const untracked = read(core, ["ls-files", "--others", "--exclude-standard", "-z", "--", "*.rs"])
    .split("\0")
    .filter(Boolean)
    .map((file) => {
      // git also exits 1, with no output, for a file it cannot read; a new file always has a header.
      const added = read(core, [...DIFF, "--no-index", "--", "/dev/null", file], [0, 1]);
      if (added === "") throw new Blocked("cannot read the changes from git", [`core/${file} is not tracked, and git could not read it`], "git status");
      return added;
    });
  return [tracked, ...untracked].join("");
}

/** The environment of the tool: the stand-in home, the real cargo and rustup, and the passed names. */
function environment(caller, home) {
  const placed = (name, directory) => {
    if (caller[name]) return caller[name];
    if (!caller.HOME) throw new Blocked("HOME is not set", ["cargo and rustup are looked for under the home directory; the tool itself gets another, empty one"], "set HOME, or CARGO_HOME and RUSTUP_HOME");
    return join(caller.HOME, directory);
  };
  const kept = Object.fromEntries(PASSED.filter((name) => caller[name] !== undefined).map((name) => [name, caller[name]]));
  return { ...kept, HOME: home, CARGO_HOME: placed("CARGO_HOME", ".cargo"), RUSTUP_HOME: placed("RUSTUP_HOME", ".rustup") };
}

function requireTool(core, env) {
  const run = spawnSync("cargo", ["mutants", "--version"], { cwd: core, env, encoding: "utf8" });
  const found = run.status === 0 ? /^cargo-mutants (\S+)/.exec(run.stdout)?.[1] : null;
  if (found === VERSION) return;
  const why = found
    ? [`cargo-mutants ${found} is installed; this check needs ${VERSION}`, "another version makes other mutants, so a run here and one in CI would not agree"]
    : [run.error?.code === "ENOENT" ? "cargo is not on the PATH" : "cargo has no `mutants` command"];
  throw new Blocked("cannot run cargo-mutants", why, INSTALL);
}

const RESULTS = ["caught.txt", "missed.txt", "timeout.txt", "unviable.txt"];
const linesOf = (out, name) => (existsSync(join(out, name)) ? readFileSync(join(out, name), "utf8").split("\n").filter(Boolean) : []);

function verdict({ status: code, signal }, out) {
  const missed = linesOf(out, "missed.txt");
  const timedOut = linesOf(out, "timeout.txt").map((line) => `${line} (the tests did not end)`);
  if (code === 0) {
    const unviable = linesOf(out, "unviable.txt").length;
    const caught = linesOf(out, "caught.txt").length;
    const tried = caught === 1 ? "1 change to the code tried, and a test saw it" : `${caught} changes to the code tried, each one seen by a test`;
    return { code: 0, text: `mutants: ${tried}${unviable ? ` (${unviable} more did not compile)` : ""}\n` };
  }
  if (code === 4) throw new Blocked("the tests fail with no mutation", ["a mutant is judged by a test that fails, so the tests must pass first"], "make test");
  if (code === 5 || code === 6) throw new Blocked("the diff does not fit the tree", ["cargo-mutants could not match the changed lines with the files on disk"], "git status");
  if (code !== 2 && code !== 3) throw new Blocked(signal ? `cargo-mutants was ended by ${signal}` : `cargo-mutants ended with exit code ${code}`, ["see its output above"], THEN);
  if ((code === 2 ? missed : timedOut).length === 0) throw new Blocked("cannot read the result of cargo-mutants", [`it ended with exit code ${code}, and its result files name no such mutant`], THEN);
  const at = [...missed, ...timedOut];
  const text = failure({
    rule: RULE,
    summary: `${at.length} ${at.length === 1 ? "change" : "changes"} to the code that no test saw`,
    at,
    why: [
      "each line is a change the tool made to the code; the tests still passed, so no test holds that behaviour",
      ...(timedOut.length ? ["a time-out is not a catch: add a test that fails fast, or exclude the mutant with its reason"] : []),
    ],
    fix: "add a test that fails with that change (see the change: core/mutants.out/diff/), or list the mutant in core/.cargo/mutants.toml with the reason it cannot be seen",
    then: THEN,
  });
  return { code: 1, text };
}

/** Calls `use` with the environment of the tool and the arguments that name `diff` (none for null), and takes the temporary files away after it. */
function withTool(core, diff, caller, use) {
  const temporary = mkdtempSync(join(tmpdir(), "tarmac-mutants-"));
  try {
    const env = environment(caller, join(temporary, "home"));
    mkdirSync(env.HOME);
    requireTool(core, env);
    const diffFile = join(temporary, "in.diff");
    if (diff !== null) writeFileSync(diffFile, diff);
    return use(env, diff === null ? [] : ["--in-diff", diffFile]);
  } finally {
    rmSync(temporary, { recursive: true, force: true });
  }
}

/** How many mutants the tool would try for `diff`. */
function countMutants(core, diff, caller) {
  if (diff === "") return 0;
  return withTool(core, diff, caller, (env, inDiff) => {
    const list = spawnSync("cargo", ["mutants", "--list", "--workspace", ...inDiff], { cwd: core, env, encoding: "utf8", maxBuffer: 256 << 20 });
    if (list.status !== 0) throw new Blocked("cannot count the mutants", [`\`cargo mutants --list\` failed: ${list.stderr.trim()}`], THEN);
    return list.stdout.split("\n").filter(Boolean).length;
  });
}

/** The answer of `--shards`: the shards as a JSON list, each as `--shard` takes it. */
function shardsFor(mutants) {
  const count = Math.min(Math.ceil(mutants / MUTANTS_PER_SHARD), MAX_SHARDS);
  const shards = Array.from({ length: count }, (_, k) => `${k}/${count}`);
  return { code: 0, text: `mutants: ${mutants} in the diff, ${count} ${count === 1 ? "shard" : "shards"}\n`, out: `${JSON.stringify(shards)}\n` };
}

/** Starts the tool on one file, on the lines of `diff`, or on the whole workspace for neither. */
function mutate(core, diff, file, options, caller) {
  return withTool(core, diff, caller, (env, inDiff) => {
    // Slow mutants are neighbours, so a shard of neighbours (the tool's default) can take twice as long as the next.
    const shard = options.shard ? ["--shard", options.shard, "--sharding", "round-robin"] : [];
    const scope = file ? ["--file", file] : [...inDiff, ...shard];
    // The tool writes no result when it finds no mutant, and an earlier run's files would be read as this one's.
    rmSync(join(core, "mutants.out"), { recursive: true, force: true });
    // The tool's progress is for the person who waits; stdout stays empty like the other checks'.
    const tool = spawnSync("cargo", ["mutants", "--workspace", "--no-shuffle", "--jobs", options.jobs, ...scope, "--output", core], { cwd: core, env, stdio: ["ignore", 2, 2] });
    const out = join(core, "mutants.out");
    // A file of tests has no mutant, and the tool compares the case of a name where the disk does not.
    if (file && tool.status === 0 && RESULTS.every((name) => linesOf(out, name).length === 0)) {
      throw new Blocked(`--file ${file}: the tool found no mutant in it`, ["a run that tries nothing shows nothing"], "name a source file under core/ as git lists it");
    }
    return verdict(tool, out);
  });
}

/**
 * A named file as the tool wants it: a path from `core/`. The tool takes a glob
 * and passes with no mutant when nothing matches, so the path must be one Rust
 * file that is there.
 */
function fileInCore(core, cwd, named) {
  const refuse = (why) => new Blocked(`--file ${named}: ${why}`, ["the tool tests nothing, and passes, for a path that matches no file"], "name one Rust file under core/");
  const file = resolve(cwd, named);
  const stat = statSync(file, { throwIfNoEntry: false });
  if (!stat) throw refuse("no such file");
  const path = relative(realpathSync(core), realpathSync(file));
  if (path.startsWith("..")) throw refuse("not under core/");
  if (!stat.isFile() || !path.endsWith(".rs")) throw refuse("not a Rust file");
  return path.split(sep).join("/");
}

function run(options, cwd, caller) {
  const root = repoRoot(cwd);
  if (!root) throw new Blocked("not in a git repository", ["the mutants are those in the lines a branch changed"], "cd to the repository");
  const core = join(root, "core");
  if (!existsSync(core)) throw new Blocked("this repository has no core/ directory", ["the Rust workspace is core/"], "cd to the Tarmac repository");
  const file = options.file && fileInCore(core, cwd, options.file);
  const diff = options.all || file ? null : rustDiff(core, options.base);
  // `--changed` only answers whether a run would start the tool, so that CI installs no tool when it would not.
  if (options.changed) return { code: 0, text: "", out: `${diff !== ""}\n` };
  if (options.shards) return shardsFor(countMutants(core, diff, caller));
  if (diff === "") return { code: 0, text: `mutants: no Rust change against ${options.base}\n` };
  const result = mutate(core, diff, file, options, caller);
  if (result.code !== 1) return result;
  // GitHub shows the summaries of all shards on one page. With `--report` a survivor fails nothing.
  if (caller.GITHUB_STEP_SUMMARY) appendFileSync(caller.GITHUB_STEP_SUMMARY, `\`\`\`\n${result.text}\`\`\`\n`);
  return options.report ? { ...result, code: 0 } : result;
}

function main(args, cwd, caller) {
  const options = parse(args);
  if (!options) return { code: 2, text: USAGE };
  try {
    return run(options, cwd, caller);
  } catch (error) {
    // Any other exception is the shared entry's "the check itself failed".
    if (error instanceof Blocked) return error.result;
    throw error;
  }
}

await runCheck(import.meta, { rule: RULE, then: THEN }, () => main(process.argv.slice(2), process.cwd(), process.env));
