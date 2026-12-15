// One artifact, one browser: every page is a fresh offline context (the security
// boundary of .claude/skills/artifact-port/SKILL.md) that serves the pinned bundle
// from memory on the virtual origin and blocks and records whatever is not the
// artifact itself.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { ORIGIN } from "./bundle.mjs";
import { reachableModules } from "./modules.mjs";
import { blank, runtimeWrites } from "./runtimenames.mjs";
import { createSettler, initScript, lexicalNames, rolesAndNames, TIMER_HORIZON_MS } from "./page-support.mjs";

const COLLECTOR_SOURCE = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "collector.js"), "utf8").trim();
export const FIXED_INSTANT = "2024-01-01T00:00:00.000Z";
export const RANDOM_SEED = 1;
// The one owner of the default page-load timeout (collect.mjs takes it from here).
export const DEFAULT_LOAD_TIMEOUT_MS = 30000;
const CLICK_TIMEOUT_MS = 8000;
const FRAME_WAIT_MS = 1000;
const CLOCK_START_OFFSET_MS = 1000;
const FRAME_STEP_MS = 34;
const FAVICON_PATH = "/favicon.ico";
const MIN_SETTLE_COST_MS = 1000;
// A 404 or a load failure of one of these, on the artifact's own origin, fails the render.
const REQUIRED_TYPES = new Set(["script", "stylesheet"]);

// Beyond `offline` and the route handler: WebRTC (STUN/TURN) opens its own sockets
// and only these two close it. The artifact is served by the route handler, never
// proxied, so it still loads. Switches the launch carries are this list alone: the sandbox
// test pins it exactly. --gpu-sandbox-failures-fatal is deliberately absent (SKILL.md § The
// extractor's own boundary): it cost about 3 s per Linux launch.
export const EGRESS_ARGS = [
  "--force-webrtc-ip-handling-policy=disable_non_proxied_udp",
  "--proxy-server=socks5://127.0.0.1:9",
  "--proxy-bypass-list=<-loopback>",
];

export const sha256 = (data) => createHash("sha256").update(data).digest("hex");

const withTimeout = (promise, ms) => {
  let timer;
  const limit = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error("timeout")), ms); });
  return Promise.race([promise, limit]).finally(() => clearTimeout(timer));
};

// A popup's or a new frame's request has no frame yet: not this page's navigation.
const isMainFrame = (request, page) => {
  try { return request.frame() === page.mainFrame(); } catch (error) { return false; }
};

// What the virtual origin does with one request: serve a listed key, answer 404 to
// another path of the origin, or deny. Only a GET to exactly the origin (no
// credentials) is the artifact's own; the pathname is the WHATWG-normalised one, so
// a query, a fragment and an encoded dot segment never reach a different entry.
export function classify(url, method, files) {
  let u;
  try { u = new URL(url); } catch (error) { return { kind: "deny" }; }
  if (u.origin !== ORIGIN || u.username || u.password || method !== "GET") return { kind: "deny" };
  return files.has(u.pathname) ? { kind: "serve", path: u.pathname } : { kind: "missing", path: u.pathname };
}

// The path of a URL that is a request to the virtual origin. Only http(s): a blob: URL
// carries the origin too but is the browser's own, never a file of the bundle.
const ownPath = (url) => {
  try {
    const u = new URL(url);
    return (u.protocol === "https:" || u.protocol === "http:") && u.origin === ORIGIN ? u.pathname : null;
  } catch (error) { return null; }
};

// data: and blob: URLs are answered by the browser itself: not a denied request.
const isBrowserLocal = (url) => /^(data|blob):/i.test(url);

export function createSession({ browser, opts, snapshot }) {
  // opts.offline is true unless a test driver turns it off to prove the route handler and
  // the launch flags hold on their own (there is no CLI flag).
  const { entryKey, files, runtime = [] } = snapshot;
  // Template mode: JavaScript off, so no page script, clock, init script or settle exists; the page is the
  // markup as served, loaded once and read.
  const template = opts.template === true;
  const docUrl = `${ORIGIN}${entryKey}`;
  const rec = {
    blocked: new Set(), errors: new Set(), dialogs: [], popups: [], downloads: [],
    served: new Set(), unserved: new Set(), fatal: new Set(),
    settle: { rounds: 0, deadline_ms: opts.settleDeadline, capped: false },
    navigations: new Set(), firstErrors: new Set(),
    // Positive readiness over every explored page (see collector.js op readiness): the worst
    // page's counts; `unchecked` is set when a page could not be checked.
    readiness: { pages: 0, holes: 0, unresolved: 0, unchecked: false },
    // True once a page asked for a WebGL context and got none (page-support.mjs, op webgl).
    webglFailed: false,
  };
  let slowestSettleMs = 0;
  let firstSettle = true;
  let firstPageOpened = false;
  // What the next settle may cost at worst, for the exploration's budget: the whole deadline
  // once any settle has capped, else a few times the slowest one seen (never above it).
  const settleCostMs = () => (rec.settle.capped
    ? opts.settleDeadline
    : Math.min(opts.settleDeadline, Math.max(MIN_SETTLE_COST_MS, 3 * slowestSettleMs)));
  const noteSettle = (result) => {
    slowestSettleMs = Math.max(slowestSettleMs, result.ms);
    if (firstSettle) { rec.settle.rounds = result.rounds; firstSettle = false; }
    if (result.capped) { rec.settle.capped = true; rec.settle.rounds = result.rounds; }
    return result;
  };

  const evaluate = (page, arg) => page.evaluate(`${COLLECTOR_SOURCE}(${JSON.stringify(arg)})`);

  const requireFile = (state, reason) => { state.fatal.push(reason); rec.fatal.add(reason); };

  // The route handler is the one place that decides what the page may read. Even if it
  // had a bug, the transport controls hold on their own: `offline: true` cuts the
  // network under it, the launch flags (collect.mjs) close WebRTC's own UDP sockets and
  // send any proxied traffic to a dead SOCKS5 port, routeWebSocket closes every
  // WebSocket and service workers are blocked: nothing here opens a socket.
  const wire = async (context, page, state, isFirst) => {
    await context.route(/.*/, (route) => {
      const request = route.request();
      const url = request.url();
      if (request.isNavigationRequest() && isMainFrame(request, page) && url !== docUrl) {
        // A navigation is refused but is not a denied request: it is its own list.
        state.navigatedAway = true;
        rec.navigations.add(url);
        return route.abort("blockedbyclient");
      }
      const verdict = classify(url, request.method(), files);
      if (verdict.kind === "serve") {
        rec.served.add(verdict.path);
        const file = files.get(verdict.path);
        return route.fulfill({ status: 200, contentType: file.type, body: file.body });
      }
      if (verdict.kind === "missing") {
        if (verdict.path !== FAVICON_PATH) rec.unserved.add(verdict.path);
        if (REQUIRED_TYPES.has(request.resourceType())) requireFile(state, `required file ${verdict.path} is not in the bundle (404)`);
        return route.fulfill({ status: 404, contentType: "text/plain", body: "" });
      }
      rec.blocked.add(url);
      return route.abort("blockedbyclient");
    });
    context.on("requestfailed", (request) => {
      const path = ownPath(request.url());
      if (path === null || !REQUIRED_TYPES.has(request.resourceType())) return;
      requireFile(state, `required file ${path} failed to load: ${request.failure()?.errorText ?? "unknown error"}`);
    });
    await context.routeWebSocket(/.*/, (ws) => { rec.blocked.add(ws.url()); ws.close(); });
    context.on("page", (popup) => {
      if (popup === page) return;
      rec.popups.push(popup.url());
      popup.close().catch(() => {});
    });
    page.on("dialog", (d) => { rec.dialogs.push(`${d.type()}: ${d.message()}`); d.dismiss().catch(() => {}); });
    page.on("download", (d) => { rec.downloads.push(d.suggestedFilename()); d.cancel().catch(() => {}); });
    const noteError = (text) => { rec.errors.add(text); if (isFirst) rec.firstErrors.add(text); };
    page.on("console", (m) => { if (m.type() === "error") noteError(m.text()); });
    page.on("pageerror", (e) => { noteError(e.message); if (state.loading) state.early.push(e.message); });
    page.on("framenavigated", (frame) => {
      if (frame === page.mainFrame() && frame.url().split("#")[0] !== docUrl) state.navigatedAway = true;
    });
  };

  // A fresh context per call: nothing is shared between click paths, or with the host.
  const openPage = async () => {
    const [width, height] = opts.viewport.split("x").map(Number);
    const context = await browser.newContext({
      viewport: { width, height }, offline: opts.offline !== false, serviceWorkers: "block", acceptDownloads: false,
      permissions: [], locale: "en-US", timezoneId: "UTC", reducedMotion: "reduce", javaScriptEnabled: !template,
    });
    const page = await context.newPage();
    const state = { loading: true, early: [], navigatedAway: false, fatal: [] };
    // The page clock is frozen: it starts at a fixed instant and advances only by the counted steps
    // of the settle (and the frame waits), never with the machine's speed.
    if (!template) {
      await context.clock.install({ time: new Date(FIXED_INSTANT) });
      await context.clock.pauseAt(new Date(Date.parse(FIXED_INSTANT) + CLOCK_START_OFFSET_MS));
      await context.addInitScript(initScript, { seed: RANDOM_SEED, docUrl, timerHorizonMs: TIMER_HORIZON_MS, runtime });
    }
    const isFirst = !firstPageOpened;
    firstPageOpened = true;
    await wire(context, page, state, isFirst);
    const settler = template ? null : createSettler({ context, page, deadlineMs: opts.settleDeadline });
    const settle = () => (template ? Promise.resolve() : settler.settle().then(noteSettle));
    const close = () => context.close().catch(() => {});
    try {
      await page.goto(docUrl, { waitUntil: "load", timeout: opts.loadTimeout ?? DEFAULT_LOAD_TIMEOUT_MS });
      await settle();
    } catch (error) {
      const first = error.message.split("\n")[0];
      // The page clock is paused: a script that busy-waits on Date or performance.now at load never
      // ends, and the load times out. Say so (it fails closed either way).
      state.loadError = /Timeout/i.test(first)
        ? `${first} (the page did not finish loading: a script that waits on the page clock, such as a busy-wait on Date or performance.now, never ends under the paused page clock)`
        : first;
    }
    state.loading = false;
    return { page, state, close, settle };
  };

  // Let layout and the accessibility tree catch up with the last DOM change.
  // The page clock is paused, so its frames come from stepping it: two frames' worth.
  const frames = async (page) => {
    if (template) return true;
    const waited = page.evaluate("new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))");
    try {
      await withTimeout(page.clock.runFor(FRAME_STEP_MS), FRAME_WAIT_MS);
      return await withTimeout(waited, FRAME_WAIT_MS);
    } catch (error) {
      waited.catch(() => {});
      return false;
    }
  };

  const snapshotNodes = async (page) => {
    await frames(page);
    const raw = await evaluate(page, { op: "snapshot" });
    const ax = await rolesAndNames(page);
    return raw.map((n, idx) => {
      const { role, name, closed } = ax[idx];
      return { ...n, role, name, ...(closed ? { own_text: "" } : {}) };
    });
  };

  // Attempts the page made through fetch, XHR or a beacon. The origin's own answers
  // (served or 404) are in rec.served and rec.unserved, never in blocked.
  const harvest = async (page) => {
    const attempts = await evaluate(page, { op: "attempts" }).catch(() => { rec.readiness.unchecked = true; return []; });
    for (const url of attempts) if (url !== docUrl && ownPath(url) === null && !isBrowserLocal(url)) rec.blocked.add(url);
  };

  // One page's positive readiness counts, folded into the worst case over all pages. A page
  // that cannot be read leaves the whole render "unknown".
  const checkReadiness = async (page) => {
    try {
      const { holes, unresolved } = await withTimeout(evaluate(page, { op: "readiness" }), CLICK_TIMEOUT_MS);
      const r = rec.readiness;
      r.pages += 1;
      r.holes = Math.max(r.holes, holes);
      r.unresolved = Math.max(r.unresolved, unresolved);
      // The WebGL probe is an init script, and template mode installs none (JavaScript is off):
      // nothing was asked, so nothing can have failed, and a template raw never carries webgl_unavailable.
      if (!template) {
        const gl = await withTimeout(evaluate(page, { op: "webgl" }), CLICK_TIMEOUT_MS);
        if (gl.failed > 0) rec.webglFailed = true;
      }
    } catch (error) {
      rec.readiness.unchecked = true;
    }
  };

  const click = async (page, loc, settle) => {
    const result = await withTimeout(evaluate(page, { op: "click", loc }), CLICK_TIMEOUT_MS);
    if (!result.ok) { rec.readiness.unchecked = true; return false; }
    await settle();
    await checkReadiness(page);
    return true;
  };

  // Dialogs, downloads, popups and clipboard writes seen so far: a click that moves
  // this count did something even though the DOM did not change.
  const visibleEffects = async (page) => {
    const copies = await evaluate(page, { op: "effects" }).catch(() => { rec.readiness.unchecked = true; return 0; });
    return rec.dialogs.length + rec.downloads.length + rec.popups.length + copies;
  };

  // A required file that failed, at the replay or after a click, fails the whole render
  // (collect.mjs reads rec.fatal); this path is then unreachable.
  const clickFrom = async (steps, loc) => {
    const { page, state, close, settle } = await openPage();
    try {
      if (state.fatal.length) return { failed: "unreachable" };
      for (const step of steps) {
        if (!(await click(page, step, settle)) || state.fatal.length) return { failed: "unreachable" };
      }
      // The no-click replay: the page as it is just before the click, at the same page time.
      const baseNodes = await snapshotNodes(page);
      const before = await visibleEffects(page);
      if (!(await click(page, loc, settle)) || state.fatal.length) return { failed: "unreachable" };
      if (state.navigatedAway) return { failed: "external-link" };
      const nodes = await snapshotNodes(page);
      await harvest(page);
      return { nodes, baseNodes, effect: before !== (await visibleEffects(page)) };
    } catch (error) {
      rec.readiness.unchecked = true;
      return { failed: state.navigatedAway ? "external-link" : "unreachable" };
    } finally {
      await close();
    }
  };

  // Names come from the engine, not from parsing: let/const/class from the global
  // lexical scope, `var` and assigned globals from the window's new own names.
  const readScripts = async (page) => {
    const meta = await evaluate(page, { op: "scripts" });
    const ours = /^__(pw|playwright)/;
    // Names a runtime file named in bundle.json left (observed at its load) are not data.
    // Fail closed: a name is the runtime's only if a runtime file's own served bytes write it on the
    // global object (runtimenames.mjs) or declare it at the top level (the collector's own lexer, in
    // the page); otherwise it stays data.
    const runtimeTexts = runtime.map((key) => files.get(key)?.body.toString("utf8") ?? "");
    const written = new Set(runtimeTexts.flatMap((t) => [...runtimeWrites(t)]));
    // The same ambiguity bail-out as for the writes: a text with a `/` that could be a regex or a
    // division is not read for declarations either.
    const readable = runtimeTexts.filter((t) => !blank(t).ambiguous);
    const topLevel = new Set(readable.length ? await evaluate(page, { op: "modulenames", sources: readable }) : []);
    const runtimeNames = new Set(meta.runtimeNames.filter((n) => !ours.test(n) && (written.has(n) || topLevel.has(n))));
    const names = Array.from(new Set([...(await lexicalNames(page)), ...meta.windowNames]))
      .filter((n) => !ours.test(n) && !runtimeNames.has(n)).sort();
    const read = await evaluate(page, { op: "globals", names });
    const globals = {};
    // A module's bindings are as unreadable as an inline one's: name them from the served bytes
    // of every module reachable by static imports (never evaluated), so coverage cannot read
    // complete over them.
    const { sources, sentinels } = reachableModules({ scripts: meta.scripts, docUrl, files, importMap: meta.importmap });
    const served = sources.length ? await evaluate(page, { op: "modulenames", sources }) : [];
    const unreachable = [...meta.moduleNames, ...served, ...sentinels, ...read.unreachable];
    for (const name of Object.keys(read.values).sort()) {
      try { globals[name] = JSON.parse(read.values[name]); } catch (error) { unreachable.push(name); }
    }
    const runtime_globals = [...runtimeNames].sort();
    return { scripts: meta.scripts, globals, data_unreachable: Array.from(new Set(unreachable)).sort(), runtime_globals };
  };

  const firstRender = async (page) => {
    const before = sha256(await evaluate(page, { op: "html" }));
    const nodes = await snapshotNodes(page);
    const after = sha256(await evaluate(page, { op: "html" }));
    await harvest(page);
    const docClick = await evaluate(page, { op: "docclick" });
    return { nodes, domUnchanged: before === after, docClick };
  };

  // harvest and visibleEffects are here for session.test.sh, which drives them with a fake page.
  return { docUrl, rec, openPage, firstRender, clickFrom, readScripts, settleCostMs, checkReadiness, harvest, visibleEffects };
}
