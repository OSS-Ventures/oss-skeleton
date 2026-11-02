// Browser-side helpers of collect.mjs that are not the read-only collector:
// the init script (a seeded Math.random, attempt and listener recording) and the
// CDP reads: role and name from Chromium's accessibility tree, and the names a
// script declared at the top level.

// Runs in every page before its own scripts (after Playwright's clock). It changes
// behaviour only to make a render repeatable and to observe: fetch, XHR and
// beacons are recorded even when Chromium refuses them before the network, and
// the event types registered per element tell a delegation root from a control.
export function initScript({ seed, docUrl, timerHorizonMs, runtime }) {
  const DOC_TYPES = new Set(["click", "mousedown", "mouseup", "pointerdown", "pointerup", "touchstart"]);
  let state = seed >>> 0;
  Math.random = function random() {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };

  const attempts = [];
  const listeners = new WeakMap();
  Object.defineProperty(window, Symbol.for("ap.attempts"), { value: attempts });
  Object.defineProperty(window, Symbol.for("ap.listeners"), { value: listeners });
  // The window's own names before any page script ran: the page's `var`s and
  // assigned globals are the names that appear afterwards.
  Object.defineProperty(window, Symbol.for("ap.base"), { value: Object.getOwnPropertyNames(window) });
  // Effects a click can have without touching the DOM: a clipboard write.
  const effects = { n: 0 };
  Object.defineProperty(window, Symbol.for("ap.effects"), { value: effects });
  const clipboard = navigator.clipboard;
  if (clipboard && typeof clipboard.writeText === "function") {
    const realWrite = clipboard.writeText.bind(clipboard);
    clipboard.writeText = function writeText(...args) { effects.n += 1; return realWrite(...args); };
  }
  const realExec = document.execCommand && document.execCommand.bind(document);
  if (realExec) document.execCommand = function execCommand(name, ...rest) { if (name === "copy" || name === "cut") effects.n += 1; return realExec(name, ...rest); };
  const absolute = (u) => {
    try { return new URL(String(u), location.href).href; } catch (e) { return String(u); }
  };
  const record = (u) => { if (absolute(u) !== docUrl) attempts.push(absolute(u)); };

  // One-shot timers the page has armed and that are due within the horizon: the
  // settle does not call the page quiet while one is pending (a late mount waits
  // behind one), but only during the first TIMER_HORIZON_MS of a settle, so a
  // self-rearming chain delays it by at most that long and never caps it. Intervals
  // and far timers are not counted. These wrappers only observe: the page's timers
  // run as they would have. Timers inside iframes and workers are not counted.
  const timers = new Set();
  Object.defineProperty(window, Symbol.for("ap.timers"), { value: timers });
  const realSetTimeout = window.setTimeout;
  const realClearTimeout = window.clearTimeout;
  window.setTimeout = function setTimeout(handler, delay, ...args) {
    if (typeof handler !== "function" || (Number(delay) || 0) > timerHorizonMs) return realSetTimeout.call(this, handler, delay, ...args);
    const id = realSetTimeout.call(this, function fire() { timers.delete(id); return handler.apply(this, args); }, delay);
    timers.add(id);
    return id;
  };
  window.clearTimeout = function clearTimeout(id) {
    timers.delete(id);
    return realClearTimeout.call(this, id);
  };
  // The clock lets clearInterval clear a timeout too, so the pending set must follow.
  const realClearInterval = window.clearInterval;
  window.clearInterval = function clearInterval(id) {
    timers.delete(id);
    return realClearInterval.call(this, id);
  };

  // Names a runtime leaves: a capturing `load` listener on the document sees every script load and
  // only observes. The names that appeared since the previous script load are attributed to the
  // script that just loaded, kept only when its path is a runtime file named in bundle.json AND
  // no other script could have run since the previous load: the document holds no inline script
  // (nor any script that is not external) besides this one. Otherwise the names stay data, as
  // before. (A script that ran and removed itself is not seen: a named limit.)
  const runtimeNames = new Set();
  Object.defineProperty(window, Symbol.for("ap.runtime"), { value: runtimeNames });
  const seenNames = new Set(Object.getOwnPropertyNames(window));
  // On the document, not the window: a `load` event of an element never reaches the window.
  document.addEventListener("load", (event) => {
    const el = event.target;
    if (!(el instanceof HTMLScriptElement)) return;
    const fresh = Object.getOwnPropertyNames(window).filter((n) => !seenNames.has(n));
    for (const n of fresh) seenNames.add(n);
    let path = null;
    try { path = new URL(el.src).pathname; } catch (e) { /* inline or odd src */ }
    const alone = Array.from(document.scripts).every((s) => s === el || s.hasAttribute("src"));
    if (path !== null && alone && runtime.includes(path)) for (const n of fresh) runtimeNames.add(n);
  }, true);

  // A page that asks for a WebGL context and gets none (the default Linux sandbox leaves WebGL
  // unavailable) may build a fallback DOM: the count of such asks is read by the collector's
  // `webgl` op. The wrappers only observe; the page gets the browser's own answer.
  const webgl = { asked: 0, failed: 0 };
  Object.defineProperty(window, Symbol.for("ap.webgl"), { value: webgl });
  const WEBGL_KINDS = new Set(["webgl", "webgl2", "experimental-webgl"]);
  for (const proto of [window.HTMLCanvasElement && HTMLCanvasElement.prototype, window.OffscreenCanvas && OffscreenCanvas.prototype]) {
    const realGetContext = proto && proto.getContext;
    if (typeof realGetContext !== "function") continue;
    proto.getContext = function getContext(kind, ...rest) {
      const context = realGetContext.call(this, kind, ...rest);
      if (WEBGL_KINDS.has(String(kind))) {
        webgl.asked += 1;
        if (context === null) webgl.failed += 1;
      }
      return context;
    };
  }

  const realFetch = window.fetch;
  window.fetch = function fetch(input, ...rest) {
    record(input instanceof Request ? input.url : input);
    return realFetch.call(this, input, ...rest);
  };
  const realOpen = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function open(method, url, ...rest) {
    record(url);
    return realOpen.call(this, method, url, ...rest);
  };
  const realBeacon = navigator.sendBeacon;
  navigator.sendBeacon = function sendBeacon(url, ...rest) {
    record(url);
    return realBeacon.call(this, url, ...rest);
  };
  const realAdd = EventTarget.prototype.addEventListener;
  EventTarget.prototype.addEventListener = function addEventListener(type, ...rest) {
    const topLevel = this === document || this === window || this === document.body || this === document.documentElement;
    if (topLevel && DOC_TYPES.has(String(type))) {
      Object.defineProperty(window, Symbol.for("ap.docclick"), { value: true, configurable: true });
    }
    if (this instanceof Element) {
      const types = listeners.get(this) || new Set();
      types.add(String(type));
      listeners.set(this, types);
    }
    return realAdd.call(this, type, ...rest);
  };
  // A form never submits: the artifact is observed, not used.
  realAdd.call(window, "submit", (event) => event.preventDefault(), true);
}

const CLOSED_ROOT = "shadow-host-unreadable";
const STABLE_READS = 8;

async function withCdp(page, work) {
  const cdp = await page.context().newCDPSession(page);
  try {
    return await work(cdp);
  } finally {
    await cdp.detach().catch(() => {});
  }
}

// role and name of the elements the last snapshot stashed, joined by element
// identity (the same objects), never by position across two reads. A host whose
// shadow root is closed cannot be read: it is marked, never left to look decorative.
export function rolesAndNames(page) {
  return withCdp(page, async (cdp) => {
    await cdp.send("DOM.enable");
    await cdp.send("Accessibility.enable");
    const { result } = await cdp.send("Runtime.evaluate", { expression: "window[Symbol.for('ap.els')]" });
    const { result: props } = await cdp.send("Runtime.getProperties", { objectId: result.objectId, ownProperties: true });
    const items = props.filter((p) => /^\d+$/.test(p.name)).sort((a, b) => Number(a.name) - Number(b.name));
    const described = await Promise.all(items.map((p) => cdp.send("DOM.describeNode", { objectId: p.value.objectId })));
    const read = async () => {
      const { nodes: tree } = await cdp.send("Accessibility.getFullAXTree");
      const byBackend = new Map();
      for (const n of tree) {
        if (n.ignored || n.backendDOMNodeId === undefined) continue;
        byBackend.set(n.backendDOMNodeId, { role: n.role?.value ?? "", name: n.name?.value ?? "" });
      }
      return byBackend;
    };
    // Chromium computes names lazily after a change, and under load the first read
    // can miss them: read until two consecutive reads agree (a counted retry).
    let byBackend = await read();
    for (let attempt = 0; attempt < STABLE_READS; attempt += 1) {
      const again = await read();
      const same = again.size === byBackend.size && Array.from(again).every(([k, v]) => {
        const old = byBackend.get(k);
        return old && old.role === v.role && old.name === v.name;
      });
      byBackend = again;
      if (same) break;
    }
    return described.map(({ node }) => {
      if ((node.shadowRoots || []).some((r) => r.shadowRootType === "closed")) return { role: CLOSED_ROOT, name: "", closed: true };
      return byBackend.get(node.backendNodeId) ?? { role: "", name: "" };
    });
  });
}

// let, const and class names of the global lexical scope (every classic script),
// looked up in the page's own (default) execution context of the top frame.
export function lexicalNames(page) {
  return withCdp(page, async (cdp) => {
    const contexts = [];
    cdp.on("Runtime.executionContextCreated", ({ context }) => contexts.push(context));
    await cdp.send("Runtime.enable");
    const main = contexts.find((c) => c.auxData && c.auxData.isDefault && c.auxData.type === "default");
    const params = main ? { executionContextId: main.id } : {};
    return (await cdp.send("Runtime.globalLexicalScopeNames", params)).names;
  });
}

// ------------------------------------------------------------------- settle
// The render signal, counted in Node. One round is: one real frame and then the
// browser's real requestIdleCallback fired (from a CDP isolated world: Playwright's
// clock fakes the page's own; the frame makes a round last long enough to see a
// 60 Hz animation move), no request in flight, no near one-shot timer pending, and an evidence
// hash equal to the previous round's. Three rounds in a row settle the page. Every
// awaited operation has a Node-side deadline, and a timeout never counts as an idle
// hit: it ends the round, and the loop ends capped when the total deadline passes.
export const TIMER_HORIZON_MS = 5000;
const STABLE_ROUNDS = 3;
// The page clock is paused: each round steps it by one frame, so the page's time is counted
// in rounds, never in the machine's milliseconds.
const ROUND_STEP_MS = 16;
const ROUND_EXPR = "new Promise((resolve) => requestAnimationFrame(() => requestIdleCallback(() => resolve(true))))";
const TIMERS_EXPR = "(() => { const t = window[Symbol.for('ap.timers')]; return t ? t.size : 0; })()";

// Runs once per isolated world: a MutationObserver counts every DOM change the page
// makes from now on. Equal hashes at two sample points do not mean nothing changed
// in between (a toggle every 3 ms aliases), so a round is stable only when no
// mutation was counted since the previous read.
const INSTALL_MUTATION_COUNTER = `(() => {
  if (globalThis.__apMutations) return true;
  const state = { count: 0, seen: new WeakSet() };
  const observer = new MutationObserver((records) => { state.count += records.length; });
  const options = { childList: true, attributes: true, characterData: true, subtree: true };
  state.watch = (root) => { if (!state.seen.has(root)) { state.seen.add(root); observer.observe(root, options); } };
  state.watch(document);
  globalThis.__apMutations = state;
  return true;
})()`;

// Runs in the isolated world: what a user could see change on the page.
function readEvidence(horizonMs) {
  const MAX_BOXES = 20000;
  const parts = [document.documentElement.outerHTML];
  const roots = [document];
  const elements = [];
  for (let i = 0; i < roots.length; i += 1) {
    for (const el of roots[i].querySelectorAll("*")) {
      elements.push(el);
      if (el.shadowRoot) { globalThis.__apMutations.watch(el.shadowRoot); roots.push(el.shadowRoot); parts.push(`shadow|${el.shadowRoot.innerHTML}`); }
    }
  }
  for (const el of elements) {
    const tag = el.localName;
    if (tag === "input" || tag === "textarea" || tag === "select") parts.push(`field|${el.value}|${el.checked}|${el.selectedIndex}`);
  }
  for (const root of roots) {
    for (const sheet of [...root.styleSheets, ...(root.adoptedStyleSheets || [])]) {
      let count = "x";
      try { count = sheet.cssRules.length; } catch (e) { /* cross-origin sheet: not countable */ }
      parts.push(`sheet|${count}`);
    }
  }
  // An animation that never ends (a CSS spinner, a slide on `infinite`) moves its target
  // and everything under it for ever: those boxes are not evidence of a page still
  // changing. Finite animations still count; a rAF-driven move cannot be told apart.
  // A finite one that is still running and ends within the horizon keeps the round open
  // (`animating`): it may flip visibility without moving anything the hash sees.
  const endless = new Set();
  let animating = false;
  for (const a of document.getAnimations()) {
    let end = 0;
    try { end = a.effect.getComputedTiming().endTime; } catch (e) { /* no timing: counts */ }
    if (end === Infinity && a.effect.target) endless.add(a.effect.target);
    else if (a.playState === "running" && end - (a.currentTime || 0) <= horizonMs) animating = true;
  }
  const underEndless = (el) => {
    for (let n = el; n; n = n.parentElement || (n.getRootNode() instanceof ShadowRoot ? n.getRootNode().host : null)) if (endless.has(n)) return true;
    return false;
  };
  for (const el of elements.slice(0, MAX_BOXES)) {
    if (endless.size && underEndless(el)) continue;
    const r = el.getBoundingClientRect();
    if (r.width > 0 && r.height > 0) parts.push(`box|${Math.round(r.x)},${Math.round(r.y)},${Math.round(r.width)},${Math.round(r.height)}`);
  }
  const text = parts.join("\u0001");
  let h1 = 0xdeadbeef;
  let h2 = 0x41c6ce57;
  for (let i = 0; i < text.length; i += 1) {
    const ch = text.charCodeAt(i);
    h1 = Math.imul(h1 ^ ch, 2654435761);
    h2 = Math.imul(h2 ^ ch, 1597334677);
  }
  h1 = Math.imul(h1 ^ (h1 >>> 16), 2246822507) ^ Math.imul(h2 ^ (h2 >>> 13), 3266489909);
  h2 = Math.imul(h2 ^ (h2 >>> 16), 2246822507) ^ Math.imul(h1 ^ (h1 >>> 13), 3266489909);
  // document.fonts.status is supporting evidence only: a font can fail and still read loaded.
  return JSON.stringify({ hash: `${text.length}:${h1 >>> 0}:${h2 >>> 0}`, mutations: globalThis.__apMutations.count, animating, fonts: document.fonts ? document.fonts.status : "loaded" });
}
const EVIDENCE_EXPR = (horizonMs) => `(${readEvidence.toString()})(${horizonMs})`;

function withDeadline(promise, ms, what) {
  let timer;
  promise.catch(() => {});
  const limit = new Promise((_, reject) => { timer = setTimeout(() => reject(new Error(`${what} timed out`)), Math.max(1, ms)); });
  return Promise.race([promise, limit]).finally(() => clearTimeout(timer));
}

async function createWorld(cdp, ms) {
  const { frameTree } = await withDeadline(cdp.send("Page.getFrameTree"), ms, "frame tree");
  const { executionContextId } = await withDeadline(
    cdp.send("Page.createIsolatedWorld", { frameId: frameTree.frame.id, worldName: "ap-settle" }), ms, "isolated world");
  return { id: executionContextId, dead: false };
}

async function evalIn(cdp, world, expression, ms) {
  const r = await withDeadline(cdp.send("Runtime.evaluate", {
    expression, contextId: world.id, awaitPromise: true, returnByValue: true,
  }), ms, "evaluate");
  if (r.exceptionDetails) throw new Error(r.exceptionDetails.text);
  return r.result.value;
}

// One round's wait (a frame, then a real requestIdleCallback), run from an isolated world.
export async function isolatedRound(page, ms) {
  const cdp = await page.context().newCDPSession(page);
  try {
    await cdp.send("Runtime.enable");
    return await evalIn(cdp, await createWorld(cdp, ms), ROUND_EXPR, ms);
  } finally {
    await cdp.detach().catch(() => {});
  }
}

const yieldTurn = () => new Promise((resolve) => setImmediate(resolve));

export function createSettler({ context, page, deadlineMs }) {
  const inflight = new Set();
  context.on("request", (r) => inflight.add(r));
  context.on("requestfinished", (r) => inflight.delete(r));
  context.on("requestfailed", (r) => inflight.delete(r));
  let cdp = null;
  let world = null;

  const ensureWorld = async (ms) => {
    if (!cdp) {
      cdp = await withDeadline(context.newCDPSession(page), ms, "cdp session");
      const mark = (id) => { if (world && (id === undefined || world.id === id)) world.dead = true; };
      cdp.on("Runtime.executionContextDestroyed", ({ executionContextId }) => mark(executionContextId));
      cdp.on("Runtime.executionContextsCleared", () => mark());
      await withDeadline(cdp.send("Runtime.enable"), ms, "runtime enable");
    }
    if (!world || world.dead) {
      world = await createWorld(cdp, ms);
      await evalIn(cdp, world, INSTALL_MUTATION_COUNTER, ms);
    }
    return world;
  };

  const round = async (end, countTimers) => {
    const left = () => end - Date.now();
    await withDeadline(page.clock.runFor(ROUND_STEP_MS), left(), "page clock");
    const w = await ensureWorld(left());
    await evalIn(cdp, w, ROUND_EXPR, left());
    const evidence = JSON.parse(await evalIn(cdp, w, EVIDENCE_EXPR(TIMER_HORIZON_MS), left()));
    const timers = await withDeadline(page.evaluate(TIMERS_EXPR), left(), "timers");
    return { hash: `${evidence.hash}|${evidence.mutations}`, quiet: inflight.size === 0 && (!countTimers || (timers === 0 && !evidence.animating)) && evidence.fonts !== "loading" };
  };

  const settle = async () => {
    const start = Date.now();
    const end = start + deadlineMs;
    let rounds = 0;
    let stable = 0;
    let last = null;
    while (Date.now() < end) {
      if (page.isClosed()) throw new Error("page closed while settling");
      rounds += 1;
      try {
        const now = await round(end, rounds * ROUND_STEP_MS < TIMER_HORIZON_MS);
        stable = now.quiet && now.hash === last ? stable + 1 : 0;
        last = now.hash;
        if (stable >= STABLE_ROUNDS) return { rounds, capped: false, ms: Date.now() - start };
      } catch (error) {
        // A timeout, a destroyed context or a dead session: not an idle hit; start over.
        stable = 0;
        last = null;
        world = null;
        await yieldTurn();
      }
    }
    return { rounds, capped: true, ms: Date.now() - start };
  };

  return { settle };
}
