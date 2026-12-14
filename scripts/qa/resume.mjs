#!/usr/bin/env node
// Auto-resume after a restart (spec 2612.0003, its "QA" cases). Stand-in
// agents record a command and the dev daemon is killed, which ends every dev
// terminal, so this is a runner of its own and not part of `smoke.mjs`.
//
//   CASE=restart (default)  two cards with a command; after the kill both
//                           reopen in their frames and run it, the viewport and
//                           a null selection stay ("QA daemon restart reopens the shown board").
//   CASE=other-board        a second board's card is not spawned until the
//                           switch, then reopens there ("QA other board reopens on switch").
//   CASE=self-exit          a terminal that exits 3 stays dead with its strip
//                           across a switch away and back ("QA self-exit keeps the manual strip").
//   CASE=guard              needs `make run SHELL_GATE=1`: keys typed into a
//                           guarded card are dropped ("QA guard drops keys before the first output").
//   CASE=give-up            needs `make run SHELL_GATE=1`: a shell held past
//                           5 s skips the run ("QA give-up after five seconds").
//   CASE=restore-setup      records, a quit through the ⌘Q guard and the
//                           daemon kill; then `make run` and CASE=cold-start
//                           at once, while its toast shows ("QA cold start resumes with no prompt").
//   CASE=quit-setup         a restart with a second board, then a quit before
//                           the switch; then `make run` and CASE=quit-other
//                           ("QA quit before the switch keeps the other board").
//
// The daemon is found only by `lsof -t` on lib.mjs's absolute DAEMON_SOCK, as
// `make kill-daemon` does, and only those pids are killed.
//
// Run:  make qa-resume [CASE=...]    (against a live `make run`; DEV_DIR= as for it)

import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";

import {
  CLI,
  DAEMON_SOCK,
  STATE,
  dev,
  eq,
  json,
  pointer,
  preflight,
  pressQuit,
  pressQuitAgain,
  runner,
  sleep,
  snapshot,
  termCard,
  typeAll,
  waitFor,
  waitGone,
} from "./lib.mjs";

const run = runner("make qa-resume");
const CASE = process.env.CASE || "restart";

/** Its output, `RESUMED`, is not in its own text: a line that is exactly
 *  `RESUMED` proves the command ran, which the echoed command line cannot. */
const CMD = "printf 'RES%s\\n' UMED";
/** `make run SHELL_GATE=1` holds each new shell while this file exists. */
const GATE = process.env.TARMAC_QA_SHELL_GATE;
/** What `quit-setup` leaves for `quit-other`, beside the channel's state. */
const HANDOFF = join(dirname(STATE), "qa-resume-handoff.json");
/** A file in each agent's folder: an `ls` there would print it. */
const LS_MARK = "QA-LS-MARK";

const state = () => JSON.parse(readFileSync(STATE, "utf8"));
const records = (boardId) => state().boards.find((b) => b.board_id === boardId)?.term_records ?? {};
const term = (snap, id) => termCard(snap, id)?.term;
const eqJson = (actual, expected, what) => eq(JSON.stringify(actual), JSON.stringify(expected), what);
const resumedLines = (tail) => (tail ?? "").split("\n").filter((l) => l.trimEnd() === "RESUMED").length;
const resumed = (snap, id) => resumedLines(term(snap, id)?.scrollback_tail);
const terminals = (snap) => snap.cards.filter((c) => c.kind === "term").map((c) => c.id);
const rectOf = (snap, id) => JSON.stringify(termCard(snap, id)?.board_rect);

async function until(what, boundMs, done) {
  const deadline = Date.now() + boundMs;
  for (;;) {
    const value = done();
    if (value) return value;
    if (Date.now() >= deadline) throw new Error(`${what} never held within ${boundMs} ms`);
    await sleep(100);
  }
}

/** The dev daemon's pids, from the socket alone. */
function daemonPids() {
  try {
    return execFileSync("lsof", ["-t", DAEMON_SOCK], { encoding: "utf8" }).split("\n").filter(Boolean).map(Number);
  } catch {
    return [];
  }
}

function killDaemon() {
  const pids = daemonPids();
  if (pids.length === 0) throw new Error(`no daemon holds ${DAEMON_SOCK}`);
  console.log(`       killing tarmacd pid(s) ${pids.join(" ")} on ${DAEMON_SOCK}`);
  for (const pid of pids) process.kill(pid, "SIGKILL");
}

const agents = [];

/** A stand-in agent in `id`: it records the command and sleeps, so the
 *  daemon's poll keeps the record. Its pid is also its group. */
function startAgent(id) {
  pointer("focus", id);
  typeAll(id, `( '${CLI}' resume set "${CMD}"; sleep 600 ) & echo QA""PID=$!\n`);
  const snap = waitFor(id, `cards[${id}].term.scrollback_tail contains "QAPID="`, "--timeout", "5000");
  const tail = term(snap, id).scrollback_tail;
  const pid = Number([...tail.matchAll(/QAPID=(\d+)/g)].at(-1)?.[1]) || null;
  if (!pid) throw new Error(`the stand-in agent's pid in ${id} was not printed; end its \`sleep 600\` by hand (jobs -l)`);
  agents.push(pid);
  console.log(`       stand-in agent ${pid} in ${id}`);
}

function endAgents() {
  for (const pid of agents.splice(0)) {
    try {
      process.kill(-pid, "SIGTERM");
      console.log(`       ended the stand-in agent's process group ${pid}`);
    } catch {
      console.log(`       the stand-in agent's process group ${pid} is already gone`);
    }
  }
}

/** A folder of its own, with the mark an `ls` would print. */
function folder() {
  const f = realpathSync(mkdtempSync(join(tmpdir(), "tarmac-qa-resume-")));
  writeFileSync(join(f, LS_MARK), "");
  return f;
}

/** `press cmd+t` and the id of the terminal it made. */
async function newTerminal() {
  const before = new Set(terminals(snapshot()));
  eq(dev("press", "cmd+t").code, 0, "press cmd+t");
  const snap = await until("a new terminal", 5000, () => {
    const s = snapshot();
    return terminals(s).some((id) => !before.has(id) && term(s, id)?.alive) ? s : null;
  });
  return terminals(snap).find((id) => !before.has(id));
}

/** `ids` each record the command in a folder of their own; state.json has
 *  every record before the step ends. */
async function record(boardId, ids) {
  for (const id of ids) {
    pointer("focus", id);
    typeAll(id, `cd '${folder()}' && sleep 1\n`);
    startAgent(id);
  }
  await until(`the records of ${ids.join(", ")} in state.json`, 10000, () =>
    ids.every((id) => records(boardId)[id]?.resume?.cmd === CMD),
  );
}

/** The board `board --new` made, and its live terminal, after a `cmd+t` if it has none. */
async function newBoard() {
  const made = dev("board", "--new");
  eq(made.code, 0, `board --new (${made.err.trim()})`);
  const boardId = json(made).board_id;
  await sleep(500);
  const snap = snapshot();
  const live = terminals(snap).find((id) => term(snap, id)?.alive);
  return { boardId, id: live ?? (await newTerminal()) };
}

function switchTo(boardId) {
  const r = dev("board", boardId);
  eq(r.code, 0, `board ${boardId} (${r.err.trim()})`);
}

/** After a kill, each card of `ids` in `before` (a snapshot) has a live
 *  successor: a card with a new id in the same frame. Returns dead id →
 *  successor. */
async function successors(before, ids, boundMs = 20000) {
  const frames = new Map(ids.map((id) => [rectOf(before, id), id]));
  return until(`live successors of ${ids.join(", ")}`, boundMs, () => {
    const s = snapshot();
    if (terminals(s).some((id) => ids.includes(id))) return null;
    const found = new Map();
    for (const id of terminals(s)) {
      const dead = frames.get(rectOf(s, id));
      if (dead && term(s, id)?.alive) found.set(dead, id);
    }
    return found.size === ids.length ? found : null;
  });
}

function ranOnce(id) {
  const snap = waitFor(id, `cards[${id}].term.scrollback_tail contains "RESUMED"`, "--timeout", "10000");
  eq(resumed(snap, id), 1, `RESUMED lines in ${id}`);
}

async function quitByDoubleTap() {
  await pressQuit();
  waitFor(null, 'quit_guard.phase == "idle"', "--timeout", "1000");
  const r = await pressQuitAgain("--hold", "400");
  await waitGone(r.exitedAt + 2000 - Date.now());
}

// ---------------------------------------------------------------- restart

async function restart() {
  const { term: a, boardId } = preflight(run);
  let b;
  let before;
  await run.checkAsync("two terminals record the command; nothing is selected", async () => {
    b = await newTerminal();
    await record(boardId, [a, b]);
    pointer("focus", "board");
    before = waitFor(null, "focused_card == null", "--timeout", "2000");
  });
  await run.checkAsync("after the kill both cards are live successors in their frames, and each runs once", async () => {
    killDaemon();
    const next = await successors(before, [a, b]);
    console.log(`       successors ${JSON.stringify(Object.fromEntries(next))}`);
    for (const id of next.values()) ranOnce(id);
    const snap = snapshot();
    eq(terminals(snap).filter((id) => !term(snap, id).alive).length, 0, "dead terminal cards on the board");
  });
  await run.checkAsync("the viewport and the null selection are as before the kill (D10)", async () => {
    const snap = snapshot();
    eqJson(snap.viewport, before.viewport, "viewport");
    eq(snap.focused_card, null, "focused_card");
  });
}

// ------------------------------------------------------------ other board

async function otherBoardSetup() {
  const { term: a, boardId } = preflight(run);
  const other = await newBoard();
  await record(other.boardId, [other.id]);
  const otherRect = rectOf(snapshot(), other.id);
  switchTo(boardId);
  const before = snapshot();
  killDaemon();
  await successors(before, [a]);
  return { boardId, other, otherRect };
}

/** The card in `rect` on the shown board is live, not `deadID`, and runs once. */
async function reopenedIn(deadID, rect) {
  const id = await until(`a live card in ${deadID}'s frame`, 20000, () => {
    const s = snapshot();
    return terminals(s).find((t) => t !== deadID && rectOf(s, t) === rect && term(s, t)?.alive);
  });
  console.log(`       ${deadID} → ${id}`);
  ranOnce(id);
}

async function otherBoard() {
  let setup;
  await run.checkAsync("a second board's card records the command; the daemon restarts from the first board", async () => {
    setup = await otherBoardSetup();
  });
  const { boardId, other, otherRect } = setup;
  await run.checkAsync("before the switch `tarmac terms` lists no terminal of the second board", async () => {
    const lines = execFileSync(CLI, ["terms"], { encoding: "utf8" }).split("\n").filter(Boolean).map(JSON.parse);
    eq(lines.some((t) => t.board === boardId), true, `a terminal of the shown board ${boardId} in \`tarmac terms\``);
    eq(lines.filter((t) => t.board === other.boardId).length, 0, `terminals of ${other.boardId}`);
  });
  await run.checkAsync("after the switch its card is a live successor in the same frame, and runs once", async () => {
    switchTo(other.boardId);
    await reopenedIn(other.id, otherRect);
  });
}

async function quitSetup() {
  await run.checkAsync("a second board's card records the command; the daemon restarts from the first board", async () => {
    const { other, otherRect } = await otherBoardSetup();
    writeFileSync(HANDOFF, JSON.stringify({ boardId: other.boardId, id: other.id, rect: otherRect }));
  });
  await run.checkAsync("the app quits by a double ⌘Q tap, before any switch", async () => {
    await quitByDoubleTap();
  });
  endAgents();
  console.log("\nnext: `make run` (same DEV_DIR), then `make qa-resume CASE=quit-other`");
}

async function quitOther() {
  preflight(run);
  const saved = JSON.parse(readFileSync(HANDOFF, "utf8"));
  await run.checkAsync("after the relaunch the second board's card reopens on the switch, and runs once", async () => {
    switchTo(saved.boardId);
    await reopenedIn(saved.id, saved.rect);
  });
  rmSync(HANDOFF, { force: true });
}

// --------------------------------------------------------------- self exit

async function selfExit() {
  const { boardId } = preflight(run);
  let c;
  await run.checkAsync("a terminal that exits 3 is dead and offers its strip", async () => {
    c = await newTerminal();
    pointer("focus", c);
    typeAll(c, "exit 3\n");
    const snap = waitFor(c, `cards[${c}].term.reopen == true`, "--timeout", "5000");
    eq(term(snap, c).alive, false, `${c} alive`);
  });
  await run.checkAsync("across a switch away and back it stays dead with the strip; nothing reopens", async () => {
    const before = terminals(snapshot());
    await newBoard();
    switchTo(boardId);
    await sleep(1500);
    const snap = snapshot();
    eq(term(snap, c)?.alive, false, `${c} alive`);
    eq(term(snap, c)?.reopen, true, `${c} reopen`);
    eqJson(terminals(snap), before, "the board's terminal cards");
  });
}

// ------------------------------------------------------------ the shell gate

/** The successor of `deadID` (in `rect`) that the gate holds: guarded, no
 *  output, its foreground the gate script. */
async function heldSuccessor(deadID, rect) {
  try {
    return await until(`${deadID}'s successor held by the gate`, 20000, () => {
      const s = snapshot();
      const id = terminals(s).find((t) => t !== deadID && rectOf(s, t) === rect);
      const t = id && term(s, id);
      if (!t?.alive || t.resuming !== true) return null;
      if (t.scrollback_tail.trim() !== "") throw new Error(`proc ${t.proc}, and it printed`);
      return ["sh", "sleep"].includes(t.proc) ? id : null;
    });
  } catch (e) {
    throw new Error(`no held successor (${e.message}); run \`make run SHELL_GATE=1\` (same DEV_DIR) first`);
  }
}

async function gated(body) {
  if (!GATE) run.die("TARMAC_QA_SHELL_GATE is not set; run this through `make qa-resume`");
  const { term: a, boardId } = preflight(run);
  let rect;
  await run.checkAsync("a terminal records the command in a folder with a mark file", async () => {
    await record(boardId, [a]);
    rect = rectOf(snapshot(), a);
  });
  writeFileSync(GATE, "");
  try {
    killDaemon();
    await body(await heldSuccessor(a, rect));
  } finally {
    rmSync(GATE, { force: true });
  }
}

async function guard() {
  await gated(async (id) => {
    await run.checkAsync("`type ls` into the guarded card, then the gate opens within 5 s of the spawn", async () => {
      pointer("focus", id);
      eq(dev("type", id, "ls").code, 0, `type ${id} ls`);
      eq(term(snapshot(), id).resuming, true, `${id} resuming`);
      rmSync(GATE, { force: true });
    });
    await run.checkAsync("the command line has no `ls` before it, no `ls` runs, and the guard is gone", async () => {
      ranOnce(id);
      await sleep(1000);
      const t = term(snapshot(), id);
      const line = t.scrollback_tail.split("\n").find((l) => l.includes("printf 'RES"));
      if (!line || /ls\s*printf/.test(line)) throw new Error(`the command line: ${JSON.stringify(line)}`);
      eq(t.scrollback_tail.includes(LS_MARK), false, "an `ls` listing in the card");
      eq(t.resuming, undefined, "resuming");
    });
  });
}

async function giveUp() {
  await gated(async (id) => {
    await run.checkAsync("held past 5 s: the `resume skipped` toast shows and the guard goes", async () => {
      await until("the resume skipped toast", 9000, () => snapshot().toasts.includes("resume skipped"));
      eq(term(snapshot(), id).resuming, undefined, "resuming");
    });
    await run.checkAsync("the gate opens: the command does not run, and the chip still holds it", async () => {
      rmSync(GATE, { force: true });
      await until(`${id}'s shell output`, 10000, () => term(snapshot(), id).scrollback_tail.trim() !== "");
      await sleep(2000);
      const t = term(snapshot(), id);
      eq(resumedLines(t.scrollback_tail), 0, "RESUMED lines");
      eq(t.resume_chip, CMD, "resume_chip");
    });
  });
}

// ------------------------------------------------------------- cold start

async function restoreSetup() {
  const { term: a, boardId } = preflight(run);
  if (terminals(snapshot()).length !== 1) {
    run.die("restore-setup needs a board with exactly one terminal card; use a fresh DEV_DIR");
  }
  await run.checkAsync("A and B record the command, C only a folder; state.json has both", async () => {
    const b = await newTerminal();
    const c = await newTerminal();
    await record(boardId, [a, b]);
    pointer("focus", c);
    typeAll(c, `cd '${folder()}' && sleep 1\n`);
    await until("C's folder in state.json", 10000, () => records(boardId)[c]?.last_cwd);
  });
  await run.checkAsync("the app quits by a double ⌘Q tap, then the daemon is killed by pid", async () => {
    await quitByDoubleTap();
    killDaemon();
  });
  endAgents();
  console.log("\nnext: `make run` (same DEV_DIR), then at once `make qa-resume CASE=cold-start`");
}

async function coldStart() {
  // Right after `make run` the restore is still spawning; the toast lives 7 s.
  await until("a live terminal after the relaunch", 4000, () => {
    const s = snapshot();
    return terminals(s).some((id) => term(s, id)?.alive);
  }).catch(() => {});
  preflight(run);
  run.check("no restore card, and the `restored` toast shows (it lives 7 s)", () => {
    const snap = snapshot();
    eq("restore_card" in snap, false, "a restore_card key");
    eq(snap.toasts.includes("restored"), true, `toasts ${JSON.stringify(snap.toasts)}`);
  });
  await run.checkAsync("two cards run their command once with no key sent; the third runs nothing", async () => {
    const snap = await until("two RESUMED cards", 15000, () => {
      const s = snapshot();
      return terminals(s).filter((id) => resumed(s, id) === 1).length === 2 ? s : null;
    });
    eq(terminals(snap).length, 3, "terminal cards");
    eq(terminals(snap).filter((id) => resumed(snap, id) === 0).length, 1, "cards with no RESUMED line");
  });
}

const cases = {
  restart,
  "other-board": otherBoard,
  "self-exit": selfExit,
  guard,
  "give-up": giveUp,
  "restore-setup": restoreSetup,
  "cold-start": coldStart,
  "quit-setup": quitSetup,
  "quit-other": quitOther,
};
const CASES = Object.keys(cases);
if (!CASES.includes(CASE)) run.die(`unknown CASE=${CASE}; expected one of ${CASES.join(", ")}`);

// A run stopped with the gate up leaves it, and it would hold every new shell.
if (GATE) rmSync(GATE, { force: true });
try {
  await cases[CASE]();
} finally {
  endAgents();
}
run.finish();
