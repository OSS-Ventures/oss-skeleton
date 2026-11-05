#!/usr/bin/env node
// Collects what a browser sees of ONE pinned artifact (artifact-raw/0, see
// SCHEMA.md). The artifact is arbitrary third-party HTML, so the boundary is
// mechanical (.claude/skills/artifact-port/SKILL.md § Security boundary): the
// bundle is snapshotted once by the supervisor and served from memory on the virtual
// origin (session.mjs), a fresh offline context per click path, every other request
// blocked and recorded, a watchdog that kills the process.
//
//   node collect.mjs <artifact.html | bundle-dir> --out raw.json [--viewport 1440x900]
//     [--click-depth 2] [--max-clicks 150] [--timeout 600] [--settle-deadline 10000] [--load-timeout 30000]
//     [--template] [--playwright <dir containing node_modules>]   default: ./node_modules only, no parent walk
//     [--no-sandbox]   launch Chromium without its sandbox (default: with); render.sandbox says false
//   --template: JavaScript off, nothing clicked; render.mode is "template" (SCHEMA.md § Template mode).
// Exit: 0 collected, 1 render failed, 2 usage or internal error, 4 dependency missing or the sandbox could not start.
import { execFileSync, spawn } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, unlinkSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { tmpdir } from "node:os";
import { basename, dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { assertOutputsClear, BundleError, ORIGIN, resolveBundle } from "./bundle.mjs";
import { createRegistry, explore } from "./explore.mjs";
import { createSession, DEFAULT_LOAD_TIMEOUT_MS, EGRESS_ARGS, FIXED_INSTANT, RANDOM_SEED, sha256 } from "./session.mjs";

const SELF = fileURLToPath(import.meta.url);
const EXIT = { OK: 0, FAILED: 1, USAGE: 2, MISSING: 4 };
const DEFAULTS = { viewport: "1440x900", clickDepth: 2, maxClicks: 150, timeout: 600, settleDeadline: 10000, loadTimeout: DEFAULT_LOAD_TIMEOUT_MS };
// One day: far above any run, far below the 2^31-1 ms a Node timer can hold.
const MAX_TIMEOUT_S = 86400;
const MAX_TIMER_MS = 2147483647;
const SNAPSHOT_FILE = "snapshot.json";
const MIN_VISIBLE_NODES = 3;
const SOFT_DEADLINE_SHARE = 0.75;

class UsageError extends Error {}

const say = (message) => process.stderr.write(`collect: ${message}\n`);

// ------------------------------------------------------------------ arguments
function parseArgs(argv) {
  const opts = { ...DEFAULTS, artifact: null, out: null, playwright: null, worker: false, noSandbox: false, template: false, tmp: null };
  const intFlags = { "--click-depth": "clickDepth", "--max-clicks": "maxClicks", "--timeout": "timeout", "--settle-deadline": "settleDeadline", "--load-timeout": "loadTimeout" };
  const strFlags = { "--out": "out", "--viewport": "viewport", "--playwright": "playwright", "--tmp": "tmp" };
  for (let i = 0; i < argv.length; i += 1) {
    const arg = argv[i];
    if (arg === "--worker") { opts.worker = true; continue; }
    if (arg === "--no-sandbox") { opts.noSandbox = true; continue; }
    if (arg === "--template") { opts.template = true; continue; }
    if (arg in intFlags || arg in strFlags) {
      const value = argv[i + 1];
      if (value === undefined) throw new UsageError(`${arg} needs a value`);
      i += 1;
      if (arg in strFlags) { opts[strFlags[arg]] = value; continue; }
      if (!/^\d+$/.test(value)) throw new UsageError(`${arg} needs a whole number`);
      opts[intFlags[arg]] = Number(value);
      continue;
    }
    if (arg.startsWith("--") || opts.artifact !== null) throw new UsageError(`unexpected argument ${arg}`);
    opts.artifact = arg;
  }
  if (!opts.artifact || !opts.out) throw new UsageError("usage: collect.mjs <artifact.html | bundle-dir> --out raw.json [--viewport WxH] [--click-depth N] [--max-clicks N] [--timeout S (watchdog, default 600; 75% of it is the click exploration's emergency stop)] [--settle-deadline MS (per settle, default 10000)] [--load-timeout MS (page load, default 30000)] [--template (JavaScript off, nothing clicked)] [--playwright <dir containing node_modules; default ./node_modules only>] [--no-sandbox (Chromium without its sandbox; default: with)]");
  if (!/^\d+x\d+$/.test(opts.viewport)) throw new UsageError("--viewport needs WIDTHxHEIGHT");
  if (opts.timeout < 1) throw new UsageError("--timeout needs at least 1 second");
  if (opts.timeout > MAX_TIMEOUT_S) throw new UsageError(`--timeout is at most ${MAX_TIMEOUT_S} seconds (a larger value overflows the timer)`);
  if (opts.settleDeadline < 1) throw new UsageError("--settle-deadline needs at least 1 millisecond");
  if (opts.settleDeadline > MAX_TIMER_MS) throw new UsageError(`--settle-deadline is at most ${MAX_TIMER_MS} ms (a larger value overflows the timer)`);
  if (opts.loadTimeout < 1) throw new UsageError("--load-timeout needs at least 1 millisecond");
  if (opts.loadTimeout > MAX_TIMER_MS) throw new UsageError(`--load-timeout is at most ${MAX_TIMER_MS} ms (a larger value overflows the timer)`);
  return opts;
}

// node_modules of <dir> (or of the cwd) only: no walk up the directory tree.
function loadPlaywright(dir) {
  const base = dir ? resolve(dir) : process.cwd();
  const modules = basename(base) === "node_modules" ? base : join(base, "node_modules");
  try {
    const require = createRequire(join(modules, "noop.js"));
    const { version } = require(join(modules, "playwright", "package.json"));
    return { chromium: require(join(modules, "playwright")).chromium, version };
  } catch (error) {
    say(`playwright not found in ${modules}; install it there or pass --playwright <dir containing node_modules>`);
    process.exit(EXIT.MISSING);
  }
}

// ----------------------------------------------------------------------- raw
// A failed file carries the whole seam too: rawcheck refuses less.
function buildRaw({ seam, opts, versions, status, reason, parts }) {
  const render = {
    viewport: opts.viewport, playwright: versions.playwright, chromium: versions.chromium, status,
    ...(reason ? { reason } : {}),
    ...(opts.noSandbox ? { sandbox: false } : {}),
    origin: ORIGIN, mode: opts.template ? "template" : "render", served: [], unserved: [], ready: "unknown",
    settle: { rounds: 0, deadline_ms: opts.settleDeadline, capped: false },
    console_errors: [], first_page_errors: [], navigations: [], runtime_globals: [], blocked_requests: [],
    readiness: { pages: 0, holes: 0, unresolved: 0 }, dialogs: [], popups: [], downloads: [],
    // Template mode runs no page script: no clock is installed and no seed is set (it would have nothing to seed).
    determinism: {
      clock: opts.template
        ? "none installed: JavaScript is off in template mode, no page script runs, nothing is settled"
        : `playwright clock installed at ${FIXED_INSTANT}, paused, advanced only by counted steps (16 ms per settle round, 34 ms per frame wait); CSS animations and transitions, font status and request lifetimes run on real time and can change the round count`,
      random_seed: opts.template ? null : RANDOM_SEED, timezone: "UTC", locale: "en-US", reduced_motion: true,
    },
    dom_unchanged: true, clicks: 0,
    ...parts?.render,
  };
  return {
    schema: "artifact-raw/0", source: { sha256: seam.entrySha256, bundle: seam.bundle }, render,
    nodes: [], scripts: [], globals: {}, data_unreachable: [], reveals: [], unexplored: [],
    ...parts?.body,
  };
}

const writeRaw = (path, raw) => writeFileSync(path, `${JSON.stringify(raw, null, 2)}\n`);

// Chromium notices its dead parent a moment after the kill and may still write
// into the temp dir: remove it until it stays gone (a counted retry, then exit).
const REMOVE_ATTEMPTS = 50;
const REMOVE_INTERVAL_MS = 100;
// Chromium is in its own process group and outlives a killed worker for a moment.
// A process is ours when the private temp dir is one of its arguments (the value of
// --user-data-dir=<dir>, --tmp=<dir>, or a path under <dir>/), never merely somewhere
// in its command line, and it descends from the worker, shares its group, or was
// orphaned by it.
const argUnder = (arg, dir) => {
  const value = arg.replace(/^--[\w-]+=/, "");
  return value === dir || value.startsWith(`${dir}/`);
};

function processTable() {
  const listing = execFileSync("ps", ["-eo", "pid=,ppid=,pgid=,args="], { encoding: "utf8" });
  return listing.split("\n").map((line) => {
    const m = line.trim().match(/^(\d+)\s+(\d+)\s+(\d+)\s+(.*)$/);
    return m ? { pid: Number(m[1]), ppid: Number(m[2]), pgid: Number(m[3]), args: m[4] } : null;
  }).filter(Boolean);
}

function killStragglers(dir, workerPid) {
  try {
    const table = processTable();
    const pids = new Set(table.map((p) => p.pid));
    const byPid = new Map(table.map((p) => [p.pid, p]));
    const descends = (p) => {
      for (let cur = p, hops = 0; cur && hops < 64; cur = byPid.get(cur.ppid), hops += 1) if (cur.pid === workerPid) return true;
      return false;
    };
    for (const p of table) {
      if (p.pid === process.pid || !p.args.split(/\s+/).some((arg) => argUnder(arg, dir))) continue;
      const orphaned = p.ppid <= 1 || !pids.has(p.ppid);
      if (descends(p) || p.pgid === workerPid || orphaned) {
        try { process.kill(p.pid, "SIGKILL"); } catch (error) { /* already gone */ }
      }
    }
  } catch (error) { /* no ps: the retries below still run */ }
}

function removeThenExit(dir, code, workerPid) {
  let attempts = 0;
  let gone = 0;
  const timer = setInterval(() => {
    killStragglers(dir, workerPid);
    rmSync(dir, { recursive: true, force: true });
    gone = existsSync(dir) ? 0 : gone + 1;
    attempts += 1;
    if (gone >= 3 || attempts >= REMOVE_ATTEMPTS) { clearInterval(timer); process.exit(code); }
  }, REMOVE_INTERVAL_MS);
}

// ---------------------------------------------------------------- supervisor
// What the worker (and Chromium under it) needs to start and find its browser cache; no
// token or key of the caller's shell reaches code a renderer bug could run.
const WORKER_ENV = [
  "PATH", "HOME", "USER", "LANG", "LC_ALL", "PLAYWRIGHT_BROWSERS_PATH", "XDG_CACHE_HOME",
  "PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS", "DEBUG", // read at launch / the way to diagnose it
  "CHROME_DEVEL_SANDBOX", // a path, not a secret: a Linux host without unprivileged userns sandboxes through the setuid helper
];
const workerEnv = (env) => Object.fromEntries(WORKER_ENV.filter((name) => name in env).map((name) => [name, env[name]]));

// The watchdog is a second process: a page stuck in a loop cannot stop it.
function supervise(opts, argv, bundle) {
  const seam = { bundle: bundle.bundle, entrySha256: bundle.files.get(bundle.entryKey).sha256 };
  const tmp = mkdtempSync(join(tmpdir(), "artifact-collect-"));
  // The only copy the worker gets: the bytes captured by readBundle, in a 0600 file inside
  // the private temp dir; the worker reads it once and removes it, and never reopens a live file.
  writeFileSync(join(tmp, SNAPSHOT_FILE), JSON.stringify({
    seam, entryKey: bundle.entryKey, runtime: bundle.runtime ?? [],
    files: [...bundle.files].map(([name, f]) => ({ name, type: f.type, sha256: f.sha256, body: f.body.toString("base64") })),
  }), { mode: 0o600 });
  // The worker's own scratch (Chromium's profile) lives inside `tmp`, so a kill leaves nothing.
  const scratch = join(tmp, "scratch");
  mkdirSync(scratch);
  const child = spawn(process.execPath, [SELF, ...argv, "--worker", "--tmp", tmp], {
    stdio: "inherit", detached: true, env: { ...workerEnv(process.env), TMPDIR: scratch },
  });
  let fired = false;
  let stopping = false;
  const killGroup = () => { try { process.kill(-child.pid, "SIGKILL"); } catch (error) { /* already gone */ } };
  for (const [signal, code] of [["SIGINT", 130], ["SIGTERM", 143], ["SIGHUP", 129]]) {
    process.on(signal, () => { stopping = true; killGroup(); removeThenExit(tmp, code, child.pid); });
  }
  const timer = setTimeout(() => {
    fired = true;
    killGroup();
  }, opts.timeout * 1000);
  child.on("exit", (code) => {
    clearTimeout(timer);
    if (stopping) return;
    if (!fired) { removeThenExit(tmp, code ?? EXIT.USAGE, child.pid); return; }
    // An unwritable --out must not skip the message or the cleanup of the private temp dir.
    try {
      writeRaw(opts.out, buildRaw({ seam, opts, versions: { playwright: "", chromium: "" }, status: "failed", reason: "watchdog" }));
    } catch (error) {
      say(`cannot write ${opts.out}: ${error.message.split("\n")[0]}`);
    }
    say(`watchdog fired after ${opts.timeout}s`);
    removeThenExit(tmp, EXIT.FAILED, child.pid);
  });
}

// -------------------------------------------------------------------- worker
// A required file that failed (session.mjs) fails the render, wherever it happened: the
// first render, a replay or after a click. A settle that hit its deadline does not: the
// page is captured as it stood (settle.capped, ready "unknown", a coverage note), and
// only an empty page fails.
function sessionFailure(rec) {
  const [fatal] = [...rec.fatal].sort();
  return fatal ?? null;
}

// Template mode: a node at or under an sc-if counts whatever its visibility, as Model.shown in units.py does.
function inBranch(nodes, n) {
  for (let cur = n; cur; cur = nodes[cur.parent]) if (cur.tag.toLowerCase() === "sc-if") return true;
  return false;
}

function failureReason(state, nodes, rec, template) {
  const fatal = sessionFailure(rec);
  if (fatal) return fatal;
  if (state.loadError) return `load error: ${state.loadError}`;
  if (state.navigatedAway) return "navigated away during the first render";
  if (state.early.length) return `uncaught error before first paint: ${state.early[0]}`;
  const visible = nodes.filter((n) => n.visible || (template && inBranch(nodes, n))).length;
  if (visible < MIN_VISIBLE_NODES) return `empty render: ${visible} visible nodes (need ${MIN_VISIBLE_NODES})`;
  return null;
}

// The ONE place readiness is decided, and it is positive: `true` only when no settle capped,
// every explored page was checked (the first page and each page after every click) and none
// showed what an unfinished runtime leaves behind: a {{...}} hole in a text or an attribute,
// an sc-if or x-dc element, a dc-import element (the runtime replaces them). A page with no
// runtime markers and no holes is ready: `true` still means "settled by the counted loop and
// nothing unrendered seen", not proof of hydration; the gaps are named in SCHEMA.md.
function readiness(rec) {
  const r = rec.readiness;
  const clean = !rec.settle.capped && !r.unchecked && r.pages >= 1 && r.holes === 0 && r.unresolved === 0;
  return clean ? true : "unknown";
}

const scriptEntries = (scripts) => scripts.map((s) => ({
  index: s.index, kind: s.kind, sha256: sha256(s.src ? `src:${s.src}` : s.text),
}));

// The first context: a render that cannot be read is a failed render, never a crash.
async function renderFirst(session, template) {
  const first = await session.openPage();
  const base = { first, nodes: [], domUnchanged: true, docClick: false, reason: null };
  const { rec } = session;
  if (first.state.loadError || rec.fatal.size) return { ...base, reason: failureReason(first.state, [], rec) };
  try {
    const snap = await session.firstRender(first.page);
    const reason = failureReason(first.state, snap.nodes, rec, template);
    return { ...base, nodes: snap.nodes, domUnchanged: snap.domUnchanged, docClick: snap.docClick, reason };
  } catch (error) {
    const reason = first.state.navigatedAway ? "navigated away during the first render" : `render error: ${error.message.split("\n")[0]}`;
    return { ...base, reason };
  }
}

// Playwright adds --no-sandbox unless chromiumSandbox is true: a renderer bug would
// then run as the user. No silent fallback: a host that cannot sandbox fails the
// launch, and only --no-sandbox (named in render.sandbox) runs without it.
const SANDBOX_FAILURE = /Chromium sandboxing failed!|No usable sandbox|SUID sandbox helper/;
// Playwright prefixes each browser log line with `[pid=N][err] ` (and `  - ` under "Call log:").
const BROWSER_LINE = (level) => new RegExp(`^(?:\\s*-\\s*)?(?:\\[pid=\\d+\\]\\[\\w+\\]\\s*)?\\[?[\\d:./]*\\s*${level}\\b.*$`, "m");
// The browser's own FATAL line (else its first ERROR line) when its logs carry one, else the message's first line.
const launchReason = (message) => {
  const logs = message.split("Browser logs:")[1] ?? "";
  const line = logs.match(BROWSER_LINE("FATAL")) ?? logs.match(BROWSER_LINE("ERROR"));
  return (line?.[0] ?? message.split("\n")[0]).trim();
};
async function launch(playwright, opts) {
  try {
    return await playwright.chromium.launch({ headless: true, chromiumSandbox: !opts.noSandbox, args: EGRESS_ARGS });
  } catch (error) {
    if (!opts.noSandbox && SANDBOX_FAILURE.test(error.message)) {
      say("chromium's sandbox could not start (a container, an unprivileged-userns restriction, or running as root: use a non-root user); fix the host. Pass --no-sandbox only on the human's answer, because a renderer exploit then runs as the user");
      return null;
    }
    say(`chromium could not start (${launchReason(error.message)}); run: npx playwright install chromium`);
    return null;
  }
}

// The supervisor's snapshot, read once and removed: the worker never opens a live file.
function readSnapshot(dir) {
  const path = join(dir, SNAPSHOT_FILE);
  const raw = JSON.parse(readFileSync(path, "utf8"));
  unlinkSync(path);
  const files = new Map(raw.files.map(({ name, type, sha256: digest, body }) => [name, { body: Buffer.from(body, "base64"), type, sha256: digest }]));
  return { seam: raw.seam, snapshot: { entryKey: raw.entryKey, files, runtime: raw.runtime ?? [] } };
}

async function explorePage({ session, first, nodes, opts, softDeadline, docClick, domUnchanged }) {
  const scripts = await session.readScripts(first.page);
  const registry = createRegistry();
  const explored = await explore({
    registry, nodes, clickDepth: opts.clickDepth, maxClicks: opts.maxClicks,
    expired: (settles) => Date.now() + settles * session.settleCostMs() > softDeadline, clickFrom: session.clickFrom, documentListener: docClick,
  });
  return {
    render: {
      dom_unchanged: domUnchanged, document_click_listeners: docClick, clicks: explored.clicks,
      ...(explored.deadlineCut ? { deadline_cut: true } : {}),
      runtime_globals: scripts.runtime_globals,
    },
    body: {
      nodes: registry.records, scripts: scriptEntries(scripts.scripts), globals: scripts.globals,
      data_unreachable: scripts.data_unreachable, reveals: explored.reveals, unexplored: explored.unexplored,
    },
  };
}

async function work(opts, playwright) {
  const started = Date.now();
  const { seam, snapshot } = readSnapshot(opts.tmp);
  const browser = await launch(playwright, opts);
  if (!browser) return EXIT.MISSING;
  const versions = { playwright: playwright.version, chromium: browser.version() };
  const session = createSession({ browser, opts, snapshot });
  const softDeadline = started + opts.timeout * 1000 * SOFT_DEADLINE_SHARE;
  try {
    const { first, nodes, domUnchanged, docClick, reason: firstReason } = await renderFirst(session, opts.template);
    const { rec } = session;
    let parts = { render: { dom_unchanged: domUnchanged, document_click_listeners: docClick }, body: { nodes: [] } };
    if (!firstReason) await session.checkReadiness(first.page);
    // Template mode explores nothing: the first page, as served, is the whole inventory.
    if (firstReason || opts.template) {
      const registry = createRegistry();
      registry.initial(nodes);
      parts = { ...parts, body: { nodes: registry.records } };
    } else {
      parts = await explorePage({ session, first, nodes, opts, softDeadline, docClick, domUnchanged });
    }
    // Decided after the exploration: a click's settle may cap later than the first one.
    const ready = firstReason || opts.template ? "unknown" : readiness(rec);
    await first.close();
    const reason = firstReason ?? sessionFailure(rec);
    const raw = buildRaw({ seam, opts, versions, status: reason ? "failed" : "ok", reason, parts });
    const render = {
      ...raw.render,
      served: [...rec.served].sort(), unserved: [...rec.unserved].sort(),
      ready: reason ? "unknown" : ready, settle: { ...rec.settle },
      console_errors: Array.from(rec.errors).sort(), blocked_requests: Array.from(rec.blocked).sort(),
      first_page_errors: Array.from(rec.firstErrors).sort(), navigations: Array.from(rec.navigations).sort(),
      ...(rec.webglFailed ? { webgl_unavailable: true } : {}),
      readiness: { pages: rec.readiness.pages, holes: rec.readiness.holes, unresolved: rec.readiness.unresolved },
      dialogs: rec.dialogs, popups: rec.popups, downloads: rec.downloads,
    };
    writeRaw(opts.out, { ...raw, render });
    if (reason) say(reason);
    else process.stdout.write(`collect: ${parts.body.nodes.length} nodes, ${raw.render.clicks} clicks -> ${opts.out}\n`);
    return reason ? EXIT.FAILED : EXIT.OK;
  } finally {
    await browser.close().catch(() => {});
  }
}

// ---------------------------------------------------------------------- main
async function main() {
  const argv = process.argv.slice(2);
  let opts;
  let bundle = null;
  try {
    opts = parseArgs(argv);
    if (!opts.worker) {
      // Only the supervisor reads the artifact, once; the worker gets the snapshot.
      bundle = resolveBundle(opts.artifact);
      assertOutputsClear(bundle, statSync(opts.artifact).isDirectory() ? opts.artifact : null, [opts.out]);
    }
  } catch (error) {
    if (error instanceof UsageError) say(error.message);
    else if (error instanceof BundleError) say(`bundle refused: ${error.message}`);
    else say(`cannot read the artifact: ${error.message}`);
    return EXIT.USAGE;
  }
  const playwright = loadPlaywright(opts.playwright);
  if (!opts.worker) { supervise(opts, argv, bundle); return null; }
  try {
    return await work(opts, playwright);
  } catch (error) {
    say(`internal error: ${error.stack}`);
    return EXIT.USAGE;
  }
}

main().then((code) => { if (code !== null) process.exit(code); });
