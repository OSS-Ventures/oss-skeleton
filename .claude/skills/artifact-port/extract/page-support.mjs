// Browser-side helpers of collect.mjs that are not the read-only collector:
// the init script (a seeded Math.random, attempt and listener recording) and the
// CDP reads: role and name from Chromium's accessibility tree, and the names a
// script declared at the top level.

// Runs in every page before its own scripts (after Playwright's clock). It changes
// behaviour only to make a render repeatable and to observe: fetch, XHR and
// beacons are recorded even when Chromium refuses them before the network, and
// the event types registered per element tell a delegation root from a control.
export function initScript({ seed, docUrl }) {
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
