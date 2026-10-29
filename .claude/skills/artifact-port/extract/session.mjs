// One artifact, one browser: every page is a fresh offline context (the security
// boundary of .claude/skills/artifact-port/SKILL.md), wired to block and record
// whatever is not the artifact itself.
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { initScript, lexicalNames, rolesAndNames } from "./page-support.mjs";

const COLLECTOR_SOURCE = readFileSync(join(dirname(fileURLToPath(import.meta.url)), "collector.js"), "utf8").trim();
export const FIXED_INSTANT = "2024-01-01T00:00:00.000Z";
export const RANDOM_SEED = 1;
const QUIET_MS = 100;
const FIRST_QUIET_MS = 300;
const SETTLE_CAP_MS = 1000;
const NOISY_CAP_MS = 250;
const LOAD_TIMEOUT_MS = 30000;
const CLICK_TIMEOUT_MS = 8000;
const FRAME_WAIT_MS = 1000;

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

export function createSession({ browser, opts, tmpDir }) {
  const docUrl = pathToFileURL(join(tmpDir, "artifact.html")).href;
  const tmpUrl = pathToFileURL(tmpDir).href;
  const clean = (url) => (url.startsWith(tmpUrl) ? `file://[artifact-dir]${url.slice(tmpUrl.length)}` : url);
  const rec = { blocked: new Set(), errors: new Set(), dialogs: [], popups: [], downloads: [] };
  // A page that never goes quiet (an endless animation) gets a short settle.
  const settleState = { capMs: SETTLE_CAP_MS };

  const evaluate = (page, arg) => page.evaluate(
    `${COLLECTOR_SOURCE}(${JSON.stringify({ quietMs: QUIET_MS, capMs: settleState.capMs, ...arg })})`,
  );

  const wire = async (context, page, state) => {
    await context.route(/.*/, (route) => {
      const request = route.request();
      const url = request.url();
      if (url === docUrl) return route.continue();
      if (request.isNavigationRequest() && isMainFrame(request, page)) state.navigatedAway = true;
      rec.blocked.add(clean(url));
      return route.abort("blockedbyclient");
    });
    await context.routeWebSocket(/.*/, (ws) => { rec.blocked.add(clean(ws.url())); ws.close(); });
    context.on("page", (popup) => {
      if (popup === page) return;
      rec.popups.push(clean(popup.url()));
      popup.close().catch(() => {});
    });
    page.on("dialog", (d) => { rec.dialogs.push(`${d.type()}: ${d.message()}`); d.dismiss().catch(() => {}); });
    page.on("download", (d) => { rec.downloads.push(d.suggestedFilename()); d.cancel().catch(() => {}); });
    page.on("console", (m) => { if (m.type() === "error") rec.errors.add(m.text()); });
    page.on("pageerror", (e) => { rec.errors.add(e.message); if (state.loading) state.early.push(e.message); });
    page.on("framenavigated", (frame) => {
      if (frame === page.mainFrame() && frame.url().split("#")[0] !== docUrl) state.navigatedAway = true;
    });
  };

  // A fresh context per call: nothing is shared between click paths, or with the host.
  const openPage = async () => {
    const [width, height] = opts.viewport.split("x").map(Number);
    const context = await browser.newContext({
      viewport: { width, height }, offline: true, serviceWorkers: "block", acceptDownloads: false,
      permissions: [], locale: "en-US", timezoneId: "UTC", reducedMotion: "reduce",
    });
    const page = await context.newPage();
    const state = { loading: true, early: [], navigatedAway: false };
    await context.clock.install({ time: new Date(FIXED_INSTANT) });
    await context.addInitScript(initScript, { seed: RANDOM_SEED, docUrl });
    await wire(context, page, state);
    const close = () => context.close().catch(() => {});
    try {
      await page.goto(docUrl, { waitUntil: "load", timeout: LOAD_TIMEOUT_MS });
      const capped = await evaluate(page, { op: "settle", quietMs: FIRST_QUIET_MS });
      if (capped) settleState.capMs = NOISY_CAP_MS;
    } catch (error) {
      state.loadError = error.message.split("\n")[0];
    }
    state.loading = false;
    return { page, state, close };
  };

  // Let layout and the accessibility tree catch up with the last DOM change.
  const frames = (page) => withTimeout(
    page.evaluate("new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))"),
    FRAME_WAIT_MS,
  ).catch(() => false);

  const snapshot = async (page) => {
    await frames(page);
    const raw = await evaluate(page, { op: "snapshot" });
    const ax = await rolesAndNames(page);
    return raw.map((n, idx) => {
      const { role, name, closed } = ax[idx];
      return { ...n, role, name, ...(closed ? { own_text: "" } : {}) };
    });
  };

  const harvest = async (page) => {
    const attempts = await evaluate(page, { op: "attempts" }).catch(() => []);
    for (const url of attempts) if (url !== docUrl) rec.blocked.add(clean(url));
  };

  const click = async (page, loc) => {
    const result = await withTimeout(evaluate(page, { op: "click", loc }), CLICK_TIMEOUT_MS);
    if (result.capped) settleState.capMs = NOISY_CAP_MS;
    return result.ok;
  };

  // Dialogs, downloads, popups and clipboard writes seen so far: a click that moves
  // this count did something even though the DOM did not change.
  const visibleEffects = async (page) => {
    const copies = await evaluate(page, { op: "effects" }).catch(() => 0);
    return rec.dialogs.length + rec.downloads.length + rec.popups.length + copies;
  };

  const clickFrom = async (steps, loc) => {
    const { page, state, close } = await openPage();
    try {
      for (const step of steps) if (!(await click(page, step))) return { failed: "unreachable" };
      const before = await visibleEffects(page);
      if (!(await click(page, loc))) return { failed: "unreachable" };
      if (state.navigatedAway) return { failed: "external-link" };
      const nodes = await snapshot(page);
      await harvest(page);
      return { nodes, effect: before !== (await visibleEffects(page)) };
    } catch (error) {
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
    const names = Array.from(new Set([...(await lexicalNames(page)), ...meta.windowNames])).filter((n) => !ours.test(n)).sort();
    const read = await evaluate(page, { op: "globals", names });
    const globals = {};
    const unreachable = [...meta.moduleNames, ...read.unreachable];
    for (const name of Object.keys(read.values).sort()) {
      try { globals[name] = JSON.parse(read.values[name]); } catch (error) { unreachable.push(name); }
    }
    return { scripts: meta.scripts, globals, data_unreachable: Array.from(new Set(unreachable)).sort() };
  };

  const firstRender = async (page) => {
    const before = sha256(await evaluate(page, { op: "html" }));
    const nodes = await snapshot(page);
    const after = sha256(await evaluate(page, { op: "html" }));
    await harvest(page);
    const docClick = await evaluate(page, { op: "docclick" });
    return { nodes, domUnchanged: before === after, docClick };
  };

  return { docUrl, rec, openPage, firstRender, clickFrom, readScripts, settleState };
}
