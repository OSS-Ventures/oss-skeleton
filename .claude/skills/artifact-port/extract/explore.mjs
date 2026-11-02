// The node registry and the click exploration of collect.mjs. Pure bookkeeping:
// every browser action is a callback, so nothing here can reach the network.
import { createHash } from "node:crypto";
import { alignTrees, normRole, sigOf } from "./align.mjs";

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
      ...(n.ca ? { attrs: n.ca } : {}), ...(n.holes?.length ? { holes: n.holes } : {}),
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

// What a control is, apart from where it is: its tag, role and name, the text of its whole
// rendered subtree and its state, and the tag and role of its nearest ancestors (not their texts).
// Sampling therefore collapses controls whose rendered text is identical (a constant "Voir");
// rows whose data text differs are separate controls.
const CLASS_ANCESTORS = 4;
// The text a control shows is often in a child (`<div aria-expanded><span>Shipping</span></div>`):
// its key uses the whole rendered subtree's text and its state. A control with neither a name nor
// any subtree text has nothing that tells it from another: it is its own class, never sampled.
const subtreeTexts = (nodes) => {
  const children = nodes.map(() => []);
  nodes.forEach((n, idx) => { if (n.parent !== null && n.parent !== undefined) children[n.parent].push(idx); });
  const memo = new Map();
  const text = (idx) => {
    if (memo.has(idx)) return memo.get(idx);
    const parts = [nodes[idx].own_text, ...children[idx].filter((c) => nodes[c].visible).map(text)];
    const joined = parts.filter(Boolean).join(" ");
    memo.set(idx, joined);
    return joined;
  };
  return text;
};
const shapeOf = (nodes, idx) => {
  const chain = [];
  for (let p = nodes[idx].parent, d = 0; p !== null && p !== undefined && d < CLASS_ANCESTORS; p = nodes[p].parent, d += 1) {
    chain.push(`${nodes[p].tag}|${normRole(nodes[p].role) ?? ""}`);
  }
  return `${nodes[idx].tag}|${normRole(nodes[idx].role) ?? ""}|${chain.join("<")}`;
};
// An element left out under an owner is keyed by the owner's SHAPE (not its text) and by what the
// element itself shows and carries: its tag path below the owner, name, subtree text, state and the
// names of its data-*, aria-*, class and role attributes. Twins are only elements that are identical
// in all of these; an element with neither a name nor any text is never a twin.
// The owner's shape and the tag path from it down to `idx`: what an element left out under an owner
// is, apart from what it shows.
const ownerPathOf = (nodes, idx) => {
  const owner = nodes[idx].fallbackOf;
  const path = [];
  for (let p = idx; p !== null && p !== undefined && p !== owner; p = nodes[p].parent) path.unshift(nodes[p].tag);
  return `${shapeOf(nodes, owner)}|${path.join(">")}`;
};
const leftOutKey = (nodes, idx, subtree) => {
  const n = nodes[idx];
  const shown = subtree(idx);
  if (!n.name && !shown) return `#${idx}`;
  return `lo|${ownerPathOf(nodes, idx)}|${n.name ?? ""}|${shown}|${n.state ?? ""}|${n.attrs ?? ""}`;
};
// The text inside a native `button` or `a[href]` is not a control of its own until a click of it reached
// a state its owner's click did not: `spanKey` groups such elements by owner shape and path, whatever
// they show, null for any other owner (a list or a row with handlers that read e.target is untouched).
const isNativeClickOwner = (o) => o.tag === "button" || (o.tag === "a" && o.role === "link");
const spanKeyOf = (nodes, idx) => {
  const owner = nodes[idx].fallbackOf;
  if (owner === undefined || !isNativeClickOwner(nodes[owner])) return null;
  return `span|${ownerPathOf(nodes, idx)}|${nodes[idx].attrs ?? ""}`;
};
const classKeyOf = (nodes, idx, subtree) => {
  const n = nodes[idx];
  if (n.fallbackOf !== undefined) return leftOutKey(nodes, idx, subtree);
  const shown = subtree(idx);
  if (!n.name && !shown) return `#${idx}`;
  return `${n.tag}|${normRole(n.role) ?? ""}|${n.name ?? ""}|${shown}|${n.state ?? ""}|${shapeOf(nodes, idx).split("|").slice(2).join("|")}`;
};

// The state's controls in document order, each with its equivalence class: a pure function of
// the snapshot. The first of a class is the one that gets clicked.
const controlsOf = (state) => {
  const controls = [];
  const subtree = subtreeTexts(state.nodes);
  state.nodes.forEach((n, idx) => {
    // An element left out as a candidate under another (the topmost of a run of pointer elements,
    // a React parent handler: `fallbackOf`) is clicked like any delegated control, judged by its own
    // click, never by its owner's. A native control under a handler keeps its own kind instead.
    const leftOut = n.fallbackOf !== undefined;
    if (!n.visible || (n.kind !== "candidate" && n.kind !== "delegated" && !leftOut)) return;
    const via = n.via === undefined ? null : state.is[n.via];
    controls.push({
      i: state.is[idx], loc: n.loc, via, delegated: n.kind === "delegated" || leftOut, clicker: Boolean(n.clicker),
      key: classKeyOf(state.nodes, idx, subtree), owner: leftOut ? state.is[n.fallbackOf] : null,
      spanKey: spanKeyOf(state.nodes, idx),
    });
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
  const first = { path: [], steps: [], nodes, is: registry.initial(nodes), outcomes: new Map(), results: new Map(), exactSpans: new Set() };
  const queue = [first];
  const seenStates = new Map([[stateHash(nodes), first]]);
  const tried = new Set();
  const inventory = new Map();
  const cut = new Map();
  const failures = new Map();
  const containers = new Map();
  // Listener-bearing controls: did any click of the control itself, in any state, change the page? A
  // control is excused only on its own evidence, never because another control did something.
  const listenerControl = new Map();
  const resultHash = new Map();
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
    // What became of the first control of each class in this state: its twins share it.
    const classOutcome = state.outcomes;
    for (const { i: control, loc, via, delegated, clicker, key, owner, spanKey } of controlsOf(state)) {
      const outcome = classOutcome.get(key);
      // A twin is sampled only once a click of its class changed the page; while the clicks so far did
      // nothing (a row already open), the next twin is clicked, within the ordinary budget.
      // A control with its own click listener is never sampled: each twin is clicked, so each has its own
      // evidence that its listener does something.
      if (outcome !== undefined && !(outcome.ok && (!outcome.changed || clicker))) {
        if (outcome.ok) {
          cutBy("sampled", control);
          // The twin's own listener container behaves as the first one's did.
          if (via !== null) containers.set(via, true);
        }
        else if (outcome.failed) failures.set(`${control}:${outcome.failed}`, { control, why: outcome.failed });
        else cutBy(outcome.cut, control);
        continue;
      }
      if (state.path.length >= clickDepth) { classOutcome.set(key, { cut: "depth" }); cutBy("depth", control); continue; }
      // A path costs a load, one settle per replayed step and one for the click.
      if (clicks >= maxClicks) { classOutcome.set(key, { cut: "budget" }); cutBy("budget", control); continue; }
      if (expired(state.steps.length + 2)) {
        deadlineCut = true;
        classOutcome.set(key, { cut: "deadline" });
        cutBy("deadline", control);
        continue;
      }
      // Once one text under a native button or link reached exactly what its owner's click reached in this
      // state (and that click changed the page), the others at the same owner shape, path and attribute
      // names are sampled, whatever text they show (`sampled-span`, with its own note). Limit: a button whose handler
      // dispatches on which inner span was hit is not seen.
      if (spanKey !== null && state.exactSpans.has(spanKey)) {
        cutBy("sampled-span", control);
        if (via !== null) containers.set(via, true);
        continue;
      }
      clicks += 1;
      tried.add(control);
      const result = await clickFrom(state.steps, loc);
      if (result.failed) {
        failures.set(`${control}:${result.failed}`, { control, why: result.failed });
        classOutcome.set(key, { failed: result.failed });
        continue;
      }
      const outcomeOfClick = { ok: true, changed: false };
      classOutcome.set(key, outcomeOfClick);
      const path = [...state.path, control];
      const { is, revealed } = registry.after(state, result.nodes, path);
      const hash = stateHash(result.nodes);
      // An element left out under an owner is a control of its own (a reveal, an interactive node)
      // only when its click reached a state the owner's click did not (the owner's click is known).
      const ownerHash = owner === null ? undefined : (state.results.get(owner)?.hash ?? resultHash.get(owner));
      const reachedMore = owner === null || (ownerHash !== undefined && ownerHash !== hash);
      if (reachedMore) reveals.push({ control, path: state.path, revealed });
      // Compared with the page just before the click (the no-click replay of the path), not with the
      // state recorded earlier. The replay is taken before the click's own settle, so a page that
      // changes by itself DURING that settle is still read as the click's doing: a named limit.
      const changed = result.baseNodes
        ? hash !== stateHash(result.baseNodes) || result.effect === true
        : revealed.length > 0 || hash !== stateHash(state.nodes) || result.effect === true;
      outcomeOfClick.changed = changed;
      resultHash.set(control, hash);
      state.results.set(control, { hash, changed });
      // Proof only when the owner's own click changed the page here: two no-op clicks (the owner's and a
      // label's) prove nothing about a handler that acts on another span.
      const ownerResult = spanKey === null ? undefined : state.results.get(owner);
      if (ownerResult !== undefined && ownerResult.changed && ownerResult.hash === hash) state.exactSpans.add(spanKey);
      if (via !== null && delegated && changed) containers.set(via, true);
      if (delegated && changed && reachedMore) registry.markInteractive(control);
      if (clicker) {
        listenerControl.set(control, Boolean(listenerControl.get(control)) || changed);
      }
      if (seenStates.has(hash)) continue;
      const next = {
        path, steps: [...state.steps, loc], nodes: result.nodes, is, outcomes: new Map(), results: new Map(), exactSpans: new Set(),
      };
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
  for (const [control, effect] of listenerControl) {
    if (effect || documentListener) continue;
    failures.set(`${control}:unsupported`, { control, why: "unsupported" });
  }
  const twin = (i) => {
    const r = registry.records[i];
    const p = r.parent === null ? null : registry.records[r.parent];
    const of = (x) => (x ? `${x.tag}|${x.role}|${x.name}|${x.own_text}` : "");
    return `${of(r)}<${of(p)}`;
  };
  const triedTwins = new Set(Array.from(tried, twin));
  // A depth cut matters only for a control never tried (nor a twin); a budget or sampled cut of a
  // control that was clicked in another state says nothing.
  // A text sampled under a native button or link (`sampled-span`) is as covered as a tried twin: its owner
  // reached the state its click reaches, in the state where it was sampled and in the states reached from it.
  const spanSampled = new Set(Array.from(cut.values(), (c) => (c.why === "sampled-span" ? c.control : null)));
  const cuts = Array.from(cut.values()).filter((c) => {
    if (c.why === "depth") return !tried.has(c.control) && !triedTwins.has(twin(c.control)) && !spanSampled.has(c.control);
    // A sampled entry for a control clicked in another state says nothing; a budget cut is never dropped
    // (a spent budget must always show).
    if (c.why === "sampled") return !tried.has(c.control);
    return true;
  });
  for (const [control, exercised] of containers) {
    if (exercised || documentListener) continue;
    registry.markInteractive(control);
    failures.set(`${control}:unsupported`, { control, why: "unsupported" });
  }
  const unexplored = [...inventory.values(), ...cuts, ...failures.values()]
    .sort((a, b) => a.control - b.control || a.why.localeCompare(b.why));
  return { reveals, unexplored, clicks, deadlineCut };
}
