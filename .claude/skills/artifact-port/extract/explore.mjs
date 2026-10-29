// The node registry and the click exploration of collect.mjs. Pure bookkeeping:
// every browser action is a callback, so nothing here can reach the network.
import { createHash } from "node:crypto";
import { alignTrees, sigOf } from "./align.mjs";

const INVENTORY_KINDS = new Set(["external-link", "input", "submit", "unsupported"]);

// `i` is assigned on first sight. The first state records every node; a later
// state records only the visible nodes it could not align with the state it was
// reached from, so a changed text or a shown panel is a NEW entry, never an edit.
export function createRegistry() {
  const records = [];
  // A visible node found again in another state (same parent, same content, same
  // occurrence among its twins) is the entry that was already recorded.
  const byContent = new Map();

  const create = (n, parentI, path) => {
    const record = {
      i: records.length, parent: parentI, tag: n.tag, role: n.role, name: n.name, own_text: n.own_text,
      visible: n.visible, interactive: n.interactive, bbox: n.bbox, state_path: [...path],
    };
    records.push(record);
    return record.i;
  };
  const parentOf = (nodes, is, idx) => {
    for (let p = nodes[idx].parent; p !== null; p = nodes[p].parent) if (is[p] !== null) return is[p];
    return null;
  };
  const contentKeys = () => {
    const twins = new Map();
    return (n, parentI) => {
      const base = `${parentI}|${sigOf(n)}`;
      const occurrence = twins.get(base) ?? 0;
      twins.set(base, occurrence + 1);
      return `${base}|${occurrence}`;
    };
  };

  const initial = (nodes) => {
    const is = [];
    const keyOf = contentKeys();
    nodes.forEach((n, idx) => {
      const parentI = n.parent === null ? null : is[n.parent];
      is[idx] = create(n, parentI, []);
      if (n.visible) byContent.set(keyOf(n, parentI), is[idx]);
    });
    return is;
  };

  const after = (prev, nodes, path) => {
    const match = alignTrees(prev.nodes, nodes);
    const keyOf = contentKeys();
    const is = [];
    const revealed = [];
    nodes.forEach((n, idx) => {
      const m = match[idx];
      // Twins are counted over every visible sibling, matched or not.
      const parentI = n.visible ? parentOf(nodes, is, idx) : null;
      const key = n.visible ? keyOf(n, parentI) : null;
      if (m && m.exact) { is[idx] = prev.is[m.prev]; return; }
      if (!n.visible) { is[idx] = null; return; }
      if (!byContent.has(key)) byContent.set(key, create(n, parentI, path));
      is[idx] = byContent.get(key);
      revealed.push(is[idx]);
    });
    return { is, revealed };
  };

  const markInteractive = (i) => { records[i] = { ...records[i], interactive: true }; };

  return { records, initial, after, markInteractive };
}

// The state's identity is what is visible in it, by content, not by position.
const stateHash = (nodes) => {
  const hash = createHash("sha256");
  for (const n of nodes) if (n.visible) hash.update(`${sigOf(n)}\u0000${n.state}\n`);
  return hash.digest("hex");
};

const controlsOf = (state) => {
  const controls = [];
  state.nodes.forEach((n, idx) => {
    if (!n.visible || (n.kind !== "candidate" && n.kind !== "delegated")) return;
    const via = n.via === undefined ? null : state.is[n.via];
    controls.push({ i: state.is[idx], loc: n.loc, via, delegated: n.kind === "delegated", clicker: Boolean(n.clicker) });
  });
  return controls;
};

// A click-listening container is exercised when something inside it was clicked
// (a candidate) or a delegated click changed the page; else it fails closed.
const noteContainers = (state, containers) => {
  state.nodes.forEach((n, idx) => {
    if (n.visible && n.kind === "container" && !containers.has(state.is[idx])) containers.set(state.is[idx], false);
  });
};

const inventoryOf = (state, inventory) => {
  state.nodes.forEach((n, idx) => {
    if (n.visible && INVENTORY_KINDS.has(n.kind)) inventory.set(`${state.is[idx]}:${n.kind}`, { control: state.is[idx], why: n.kind });
  });
};

// Breadth-first. Every candidate is tried in every distinct state reachable within
// the bounds; each click is a fresh context replaying the click path (never an
// undo). `clickFrom(steps, loc)` resolves to {nodes} or {failed: why}.
export async function explore({ registry, nodes, clickDepth, maxClicks, expired, clickFrom, documentListener }) {
  const first = { path: [], steps: [], nodes, is: registry.initial(nodes) };
  const queue = [first];
  const seenStates = new Map([[stateHash(nodes), first]]);
  const tried = new Set();
  const inventory = new Map();
  const cut = new Map();
  const failures = new Map();
  const containers = new Map();
  const triedDelegated = new Set();
  const listenerEffect = new Map();
  const reveals = [];
  let clicks = 0;
  // Set when the wall-clock soft deadline (not max-clicks) skipped a control: the explored
  // set then depends on machine speed, and the run says so.
  let deadlineCut = false;
  const cutBy = (why, control) => cut.set(`${control}:${why}`, { control, why });

  for (let q = 0; q < queue.length; q += 1) {
    const state = queue[q];
    inventoryOf(state, inventory);
    noteContainers(state, containers);
    for (const { i: control, loc, via, delegated, clicker } of controlsOf(state)) {
      if (delegated && triedDelegated.has(control)) continue;
      if (state.path.length >= clickDepth) { cutBy("depth", control); continue; }
      // A path costs a load, one settle per replayed step and one for the click.
      if (clicks >= maxClicks) { cutBy("budget", control); continue; }
      if (expired(state.steps.length + 2)) { deadlineCut = true; cutBy("deadline", control); continue; }
      clicks += 1;
      tried.add(control);
      if (delegated) triedDelegated.add(control);
      const result = await clickFrom(state.steps, loc);
      if (result.failed) { failures.set(`${control}:${result.failed}`, { control, why: result.failed }); continue; }
      const path = [...state.path, control];
      const { is, revealed } = registry.after(state, result.nodes, path);
      reveals.push({ control, path: state.path, revealed });
      const hash = stateHash(result.nodes);
      const changed = revealed.length > 0 || hash !== stateHash(state.nodes) || result.effect === true;
      if (via !== null && delegated && changed) containers.set(via, true);
      if (delegated && changed) registry.markInteractive(control);
      if (clicker) listenerEffect.set(control, Boolean(listenerEffect.get(control)) || changed);
      if (seenStates.has(hash)) continue;
      const next = { path, steps: [...state.steps, loc], nodes: result.nodes, is };
      seenStates.set(hash, next);
      queue.push(next);
    }
  }
  // A depth cut matters only for a control never tried anywhere, nor an identical
  // twin (same content under a parent of the same content): a list item that brings
  // its own button is the same control again.
  // Fail closed: an element that listens for clicks, was clicked, and never changed
  // the page is a listener this tool could not exercise (unless the page listens at
  // the document, which the evidence flag reports instead).
  for (const [control, effect] of listenerEffect) {
    if (!effect && !documentListener) failures.set(`${control}:unsupported`, { control, why: "unsupported" });
  }
  const twin = (i) => {
    const r = registry.records[i];
    const p = r.parent === null ? null : registry.records[r.parent];
    const of = (x) => (x ? `${x.tag}|${x.role}|${x.name}|${x.own_text}` : "");
    return `${of(r)}<${of(p)}`;
  };
  const triedTwins = new Set(Array.from(tried, twin));
  const cuts = Array.from(cut.values()).filter((c) => c.why !== "depth" || (!tried.has(c.control) && !triedTwins.has(twin(c.control))));
  for (const [control, exercised] of containers) {
    if (exercised || documentListener) continue;
    registry.markInteractive(control);
    failures.set(`${control}:unsupported`, { control, why: "unsupported" });
  }
  const unexplored = [...inventory.values(), ...cuts, ...failures.values()]
    .sort((a, b) => a.control - b.control || a.why.localeCompare(b.why));
  return { reveals, unexplored, clicks, deadlineCut };
}
