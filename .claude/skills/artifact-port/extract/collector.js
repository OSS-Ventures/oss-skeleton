// The in-page half of the collector: ONE function expression, evaluated by
// collect.mjs through page.evaluate(`(${source})(arg)`). It is read-only: it
// injects no attribute and no node, and keeps node identity in a WeakMap that
// lives for one call. The only write a page can see is a click it is asked to
// make (op "click").
(async (arg) => {
  const MAX_TEXT = 200;
  const MAX_GLOBAL_CHARS = 1000000;
  const INTERACTIVE_TAGS = new Set(["button", "input", "select", "textarea", "summary"]);
  const INTERACTIVE_ROLES = new Set([
    "button", "link", "checkbox", "radio", "tab", "menuitem", "menuitemcheckbox",
    "menuitemradio", "switch", "textbox", "searchbox", "combobox", "option", "slider", "spinbutton",
  ]);
  const SKIPPED_TAGS = new Set(["script", "style", "template", "noscript"]);
  const CLASSIC_TYPES = new Set(["", "text/javascript", "application/javascript", "text/ecmascript", "application/ecmascript"]);

  const collapse = (s) => s.replace(/\s+/g, " ").trim();
  const stripHash = (u) => u.split("#")[0];

  // -------------------------------------------------------------- snapshot
  const isVisible = (el, rect) => {
    if (typeof el.checkVisibility === "function" && !el.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
    if (el.closest('[aria-hidden="true"]')) return false;
    const isSvgPart = el instanceof SVGElement && el.localName !== "svg";
    return isSvgPart ? rect.width > 0 || rect.height > 0 : rect.width > 0 && rect.height > 0;
  };

  const INPUT_ROLES = new Set(["textbox", "searchbox", "combobox", "slider", "spinbutton", "scrollbar"]);
  const listenerTypes = (el) => {
    const registry = window[Symbol.for("ap.listeners")];
    return (registry && registry.get(el)) || null;
  };
  const hasClickHandler = (el) => {
    const types = listenerTypes(el);
    return typeof el.onclick === "function" || Boolean(types && types.has("click"));
  };
  const isDisabled = (el) => el.disabled === true || el.getAttribute("aria-disabled") === "true";
  const isRoot = (el) => el === document.body || el === document.documentElement;
  // A container a framework listens on for every event type is a root, not a control.
  const FRAMEWORK_TYPES = 5;
  const isFrameworkRoot = (el) => {
    const types = listenerTypes(el);
    const HOVER = /^(mouse|pointer)(enter|leave|over|out|move)$/;
    return Boolean(types && Array.from(types).filter((t) => !HOVER.test(t)).length >= FRAMEWORK_TYPES);
  };
  const HINT_CLASS = /(^|[-_\s])(btn|button|link|toggle|action|click|icon)([-_\s]|$)/i;
  // What a click target looks like when nothing declares it: a pointer cursor, a
  // role, a tabindex, an aria-* or data-* attribute, or a button-like class.
  const hasHint = (el, pointer) => pointer || el.hasAttribute("role") || el.hasAttribute("tabindex") ||
    Array.from(el.attributes).some((a) => (a.name.startsWith("aria-") && a.name !== "aria-hidden") || a.name.startsWith("data-")) ||
    HINT_CLASS.test(el.getAttribute("class") || "");

  const isInteractive = (el) => {
    if (isDisabled(el)) return false;
    const tag = el.localName;
    if (tag === "input") return (el.type || "text").toLowerCase() !== "hidden";
    if (INTERACTIVE_TAGS.has(tag)) return true;
    if (tag === "a" && el.hasAttribute("href")) return true;
    const role = el.getAttribute("role");
    if (role && INTERACTIVE_ROLES.has(role)) return true;
    if (el.isContentEditable && el.getAttribute("contenteditable") !== null) return true;
    return hasClickHandler(el) && !isRoot(el) && !isFrameworkRoot(el);
  };

  const isSameDocument = (a) => {
    try {
      const url = new URL(a.getAttribute("href"), document.baseURI);
      return url.protocol === "javascript:" || stripHash(url.href) === stripHash(location.href);
    } catch (e) { return false; }
  };

  // "candidate" is clicked; the other three are inventoried, never activated.
  const controlKind = (el) => {
    const tag = el.localName;
    const role = el.getAttribute("role");
    if (isDisabled(el)) return null;
    if (tag === "a" && el.hasAttribute("href")) return isSameDocument(el) ? "candidate" : "external-link";
    if (tag === "select" || tag === "textarea") return "input";
    if (tag === "input") {
      const type = (el.type || "text").toLowerCase();
      if (type === "hidden") return null;
      if (type === "submit" || type === "image") return "submit";
      return ["button", "reset", "checkbox", "radio"].includes(type) ? "candidate" : "input";
    }
    if (tag === "button") return el.type === "submit" && el.form ? "submit" : "candidate";
    const opensSomething = role === "tab" || role === "menuitem" || tag === "summary" ||
      el.hasAttribute("aria-expanded") || el.hasAttribute("aria-controls");
    if (opensSomething) return "candidate";
    if (!isInteractive(el)) return null;
    if ((role && INPUT_ROLES.has(role)) || el.isContentEditable) return "input";
    return getComputedStyle(el).pointerEvents === "none" ? "unsupported" : "candidate";
  };

  // What a control currently is, beyond its text: a switch that only flips
  // aria-checked is a different state of the page.
  const STATE_ATTRS = ["aria-checked", "aria-pressed", "aria-selected", "aria-expanded", "aria-disabled", "aria-current"];
  const stateOf = (el) => {
    const parts = STATE_ATTRS.map((a) => (el.hasAttribute(a) ? `${a}=${el.getAttribute(a)}` : "")).filter(Boolean);
    const tag = el.localName;
    if (tag === "input") parts.push(`checked=${el.checked}`, `value=${el.value}`);
    if (tag === "select" || tag === "textarea") parts.push(`value=${el.value}`);
    if (tag === "details") parts.push(`open=${el.open}`);
    return parts.join(";");
  };

  const describeField = (el) => {
    const tag = el.localName;
    if (tag === "input") {
      const placeholder = el.getAttribute("placeholder");
      return `[input type=${(el.type || "text").toLowerCase()}${placeholder ? ` placeholder="${placeholder}"` : ""}]`;
    }
    if (tag === "select") return `[select options=${Array.from(el.options).map((o) => collapse(o.text)).join("|")}]`;
    if (tag === "textarea") {
      const placeholder = el.getAttribute("placeholder");
      return `[textarea${placeholder ? ` placeholder="${placeholder}"` : ""}]`;
    }
    return "";
  };

  // Template holes, `{{expr}}`, read as data from the UNTRUNCATED own text, the attributes that show
  // text and, on an sc-if, every attribute (its condition, each read once). Never evaluated. ONE grammar
  // (HOLE) and ONE join of a parent's text nodes (joinText) serve the nodes and the readiness count.
  const HOLE = /\{\{[\s\S]*?\}\}/g;
  const HOLE_ATTRS = ["value", "alt", "title", "placeholder", "aria-label"];
  const joinText = (parent) => {
    let text = "";
    for (const child of parent.childNodes) if (child.nodeType === 3) text += child.nodeValue;
    return text;
  };
  const holesOf = (el) => {
    const attrs = el.localName === "sc-if" ? Array.from(el.attributes, (a) => a.value) : HOLE_ATTRS.map((a) => el.getAttribute(a) || "");
    return [collapse(joinText(el)), ...attrs].flatMap((s) => s.match(HOLE) || []).map((h) => collapse(h.slice(2, -2)));
  };
  // Every custom element (a `-` in its tag name, defined or not) that has attributes keeps them in the raw file (an sc-if's condition, a dc-import's init-*).
  const customAttrs = (el) => (el.localName.includes("-") && el.attributes.length ? Object.fromEntries(Array.from(el.attributes, (a) => [a.name, a.value])) : null);

  const ownText = (el) => collapse(`${collapse(joinText(el))} ${describeField(el)}`).slice(0, MAX_TEXT);

  // A click listener on a container is tried through what in it looks like a click
  // target (kind "delegated", `via` = the container). A listener with nothing like
  // that inside is exercised by clicking its element directly. Deepest first, so
  // `via` is the nearest container.
  const DOC_HANDLERS = ["onclick", "onmousedown", "onmouseup", "onpointerdown", "onpointerup", "ontouchstart"];
  const documentListener = () => Boolean(window[Symbol.for("ap.docclick")]) || Boolean(window[Symbol.for("ap.fwclick")]) ||
    [document, document.body, document.documentElement, window].some((t) => t && DOC_HANDLERS.some((h) => typeof t[h] === "function"));

  // React keeps an element's props under __reactProps$<random>. A click handler there is read
  // through the descriptor (a getter is never invoked) and never called.
  const CLICK_PROPS = ["onClick", "onMouseDown", "onMouseUp", "onPointerDown", "onPointerUp", "onTouchStart", "onDoubleClick"];
  const reactProps = (el) => {
    const key = Object.getOwnPropertyNames(el).find((k) => k.startsWith("__reactProps$"));
    if (!key) return null;
    const holder = Object.getOwnPropertyDescriptor(el, key);
    return holder && holder.value !== null && typeof holder.value === "object" ? holder.value : null;
  };
  const hasReactClick = (props) => props !== null && CLICK_PROPS.some((h) => {
    const d = Object.getOwnPropertyDescriptor(props, h);
    return d !== undefined && typeof d.value === "function";
  });

  // A `clicker` is an element with its own click listener. React sets a no-op `onclick`
  // (`d.onclick = kd`) on every element whose props carry onClick, so an `onclick` on such an element
  // says nothing: it is a clicker only for a real `click` listener, or an `onclick` on an element whose
  // React props hold no click handler. Residual: a page that sets its own `el.onclick` on an element
  // that also carries React onClick props is read as a React control (sampled).
  const isClicker = (el) => {
    const types = listenerTypes(el);
    if (types && types.has("click")) return true;
    return typeof el.onclick === "function" && !hasReactClick(reactProps(el));
  };

  const assignDelegation = (nodes) => {
    // Where React's props are present a candidate is a node whose props hold a click handler;
    // otherwise what looks clickable, and only the topmost of a run of pointer-cursor
    // elements (a child inherits its parent's cursor and is not a target of its own).
    const react = nodes.some((m) => m.rp);
    const candidate = (m) => (react ? m.rc : m.hint);
    // The pointer-cursor ancestor (below `top`) that is itself a candidate, or -1. Not in React mode.
    const coveringCandidate = (j, top) => {
      if (react) return -1;
      for (let p = nodes[j].parent; p !== null && p > top; p = nodes[p].parent) if (nodes[p].pointer && candidate(nodes[p])) return p;
      return -1;
    };
    // An element left out as a candidate under another keeps the owner's index (`fallbackOf`):
    // explore.mjs clicks it like a delegated control and keys its class by the owner's shape.
    const excluded = (j, owner) => { nodes[j].fallbackOf = owner; };
    for (let idx = nodes.length - 1; idx >= 0; idx -= 1) {
      const n = nodes[idx];
      if (!n.clicker || !n.visible) continue;
      const hinted = [];
      for (let j = idx + 1; j < n.end; j += 1) {
        const m = nodes[j];
        if (!(m.visible && !m.kind && candidate(m) && m.via === undefined)) continue;
        const cover = coveringCandidate(j, idx);
        if (cover >= 0) excluded(j, cover); else hinted.push(j);
      }
      if (hinted.length === 0) continue;
      n.kind = "container";
      n.interactive = false;
      for (const j of hinted) { nodes[j].kind = "delegated"; nodes[j].via = idx; }
    }
    // A framework root that hears clicks resolves its targets itself: what in it
    // looks clickable is tried once each, and the page is flagged as listening
    // at the root.
    nodes.forEach((root, idx) => {
      if (!root.fwclick) return;
      Object.defineProperty(window, Symbol.for("ap.fwclick"), { value: true, configurable: true });
      for (let j = idx + 1; j < root.end; j += 1) {
        const m = nodes[j];
        if (!(m.visible && !m.kind && candidate(m) && m.via === undefined)) continue;
        const cover = coveringCandidate(j, idx);
        if (cover >= 0) excluded(j, cover); else m.kind = "delegated";
      }
    });
    if (react) {
      // A parent's handler may read e.target: what is under a handler-holding node and looks
      // clickable but holds no handler is listed under it.
      nodes.forEach((n, idx) => {
        if (!n.rc || !n.visible) return;
        for (let j = idx + 1; j < n.end; j += 1) {
          const m = nodes[j];
          if (m.visible && !m.kind && !m.rc && (m.hint || m.pointer) && m.fallbackOf === undefined) excluded(j, idx);
        }
      });
      return;
    }
    if (!documentListener()) return;
    // Selected nodes are the topmost of a run: one under an already selected node is left out
    // (an ancestor that is not selected, only pointer-styled, does not exclude it).
    const selected = new Set(nodes.flatMap((n, j) => (n.kind === "delegated" ? [j] : [])));
    nodes.forEach((n, j) => {
      if (!(n.visible && n.pointer && n.own_text && !n.kind && n.via === undefined)) return;
      let owner = -1;
      for (let p = n.parent; p !== null; p = nodes[p].parent) if (selected.has(p)) { owner = p; break; }
      if (owner >= 0) { excluded(j, owner); return; }
      n.kind = "delegated";
      selected.add(j);
    });
  };

  // Nodes in walk order; `loc` is the child-index path from <body> ("s" marks an
  // open shadow root's children). The element list is stashed for the CDP read of
  // role and name, so both describe the very same elements.
  const snapshot = () => {
    const nodes = [];
    const els = [];
    const scrollX = window.scrollX;
    const scrollY = window.scrollY;
    const walk = (el, parent, loc) => {
      if (SKIPPED_TAGS.has(el.localName)) return;
      const idx = nodes.length;
      const rect = el.getBoundingClientRect();
      const visible = isVisible(el, rect);
      els.push(el);
      nodes.push({
        parent, loc, tag: el.localName, own_text: ownText(el), visible,
        interactive: isInteractive(el), state: stateOf(el),
        bbox: [rect.x + scrollX, rect.y + scrollY, rect.width, rect.height].map(Math.round),
        kind: visible ? controlKind(el) : null, clicker: visible && isClicker(el) && !isRoot(el) && !isFrameworkRoot(el),
        fwclick: isFrameworkRoot(el) && Boolean(listenerTypes(el).has("click")),
        pointer: visible && getComputedStyle(el).cursor === "pointer", hint: false,
        rp: reactProps(el) !== null, rc: hasReactClick(reactProps(el)),
        attrs: Array.from(el.attributes).map((a) => a.name).filter((a) => /^(data-|aria-)/.test(a) || a === "class" || a === "role").sort().join(","),
        holes: holesOf(el), ca: customAttrs(el),
      });
      const step = (prefix, k) => (loc ? `${loc}.` : "") + prefix + k;
      if (el.shadowRoot) Array.from(el.shadowRoot.children).forEach((c, k) => walk(c, idx, step("s", k)));
      Array.from(el.children).forEach((c, k) => walk(c, idx, step("", k)));
      nodes[idx].end = nodes.length;
      nodes[idx].hint = visible && hasHint(el, nodes[idx].pointer);
    };
    walk(document.body, null, "");
    assignDelegation(nodes);
    Object.defineProperty(window, Symbol.for("ap.els"), { value: els, configurable: true });
    return nodes;
  };

  const resolveLoc = (loc) => {
    let el = document.body;
    for (const step of loc.split(".").filter(Boolean)) {
      if (!el) return null;
      el = step[0] === "s" ? el.shadowRoot && el.shadowRoot.children[Number(step.slice(1))] : el.children[Number(step)];
    }
    return el || null;
  };

  // --------------------------------------------------------------- globals
  const skipString = (code, start) => {
    const quote = code[start];
    let i = start + 1;
    while (i < code.length && code[i] !== quote && code[i] !== "\n") i += code[i] === "\\" ? 2 : 1;
    return i + 1;
  };

  const skipTemplate = (code, start) => {
    let i = start + 1;
    while (i < code.length && code[i] !== "`") {
      if (code[i] === "\\") { i += 2; continue; }
      if (code[i] === "$" && code[i + 1] === "{") { i = skipBraces(code, i + 1); continue; }
      i += 1;
    }
    return i + 1;
  };

  const skipBraces = (code, start) => {
    let depth = 0;
    let i = start;
    while (i < code.length) {
      const c = code[i];
      if (c === "'" || c === '"') { i = skipString(code, i); continue; }
      if (c === "`") { i = skipTemplate(code, i); continue; }
      if (c === "{") depth += 1;
      if (c === "}") { depth -= 1; if (depth === 0) return i + 1; }
      i += 1;
    }
    return i;
  };

  const skipRegex = (code, start) => {
    let i = start + 1;
    let inClass = false;
    while (i < code.length && code[i] !== "\n") {
      if (code[i] === "\\") { i += 2; continue; }
      if (code[i] === "[") inClass = true;
      else if (code[i] === "]") inClass = false;
      else if (code[i] === "/" && !inClass) return i + 1;
      i += 1;
    }
    return i;
  };

  const OPERATORS = ",=+-*/%&|^<>?:!~";
  const REGEX_PRECEDERS = "(,=:[!&|?{};+-*%<>~^";
  const REGEX_KEYWORDS = new Set(["return", "typeof", "case", "in", "of", "delete", "void", "throw", "new", "else", "do", "instanceof", "yield", "await"]);

  // Names a module binds at the top level: const/let/var, function and class declarations,
  // and exports (a list, a default). Destructuring is not followed. Never evaluates anything.
  const topLevelNames = (code) => {
    const names = [];
    let depth = 0;
    let declaring = false;
    let expectName = false;
    let previous = "";
    let lastWord = "";
    let declaringOne = false;
    // A destructuring pattern (`var {a} = data`, `var [a] = data`) and its initializer name nothing.
    let skipDeclarator = false;
    let i = 0;
    while (i < code.length) {
      const c = code[i];
      const next = code[i + 1];
      if (c === "/" && next === "/") { while (i < code.length && code[i] !== "\n") i += 1; continue; }
      if (c === "/" && next === "*") { const end = code.indexOf("*/", i + 2); i = end < 0 ? code.length : end + 2; continue; }
      if (c === "'" || c === '"') { i = skipString(code, i); previous = "s"; continue; }
      if (c === "`") { i = skipTemplate(code, i); previous = "s"; continue; }
      if (c === "/" && (previous === "" || REGEX_PRECEDERS.includes(previous) || (previous === "w" && REGEX_KEYWORDS.has(lastWord)))) { i = skipRegex(code, i); previous = "s"; continue; }
      if (c === "{" && depth === 0 && lastWord === "export" && previous === "w") {
        const end = code.indexOf("}", i);
        const list = code.slice(i + 1, end < 0 ? code.length : end);
        for (const item of list.split(",")) {
          const exported = item.trim().split(/\s+as\s+/).pop().trim();
          if (/^[\w$]+$/.test(exported)) names.push(exported);
        }
        i = end < 0 ? code.length : end + 1;
        previous = "}";
        continue;
      }
      if ((c === "{" || c === "[") && depth === 0 && expectName) { expectName = false; skipDeclarator = true; }
      if ("([{".includes(c)) { depth += 1; previous = c; i += 1; continue; }
      if (")]}".includes(c)) { depth -= 1; previous = c; i += 1; continue; }
      if (c === "\n" && depth === 0 && declaring && !expectName) {
        const following = code.slice(i).trimStart()[0] || "";
        if (!OPERATORS.includes(previous) && !OPERATORS.includes(following) && following !== ".") { declaring = false; skipDeclarator = false; }
      }
      if (depth === 0 && c === ";") { declaring = false; expectName = false; skipDeclarator = false; previous = c; i += 1; continue; }
      if (depth === 0 && c === "," && declaring) { expectName = true; skipDeclarator = false; }
      if (/[\w$]/.test(c)) {
        let end = i;
        while (end < code.length && /[\w$]/.test(code[end])) end += 1;
        const word = code.slice(i, end);
        if (depth === 0 && skipDeclarator) { /* inside a destructuring declarator: its initializer is not a name */ }
        else if (depth === 0 && declaringOne && word !== "function" && word !== "async") { names.push(word); declaringOne = false; }
        else if (depth === 0 && expectName) { names.push(word); expectName = false; }
        else if (depth === 0 && lastWord === "default" && previous === "w") { /* export default <expression or name> */ }
        else if (depth === 0 && previous !== "." && (word === "function" || word === "class") && (previous === "" || !OPERATORS.includes(previous)) && previous !== "(") declaringOne = true; // an empty predecessor is the start of the file: a declaration
        else if (depth === 0 && word === "default" && lastWord === "export") names.push("default");
        else if (depth === 0 && previous !== "." && (word === "const" || word === "let" || word === "var")) { declaring = true; expectName = true; }
        previous = "w";
        lastWord = word;
        i = end;
        continue;
      }
      if (c === "*" && declaringOne) { i += 1; continue; }
      if (!/\s/.test(c)) previous = c;
      i += 1;
    }
    return names;
  };

  // "skip" is code or DOM (not data); "bad" is a value JSON cannot carry faithfully.
  // Properties are read through their descriptors: a getter is never invoked.
  const classify = (value, nested, seen) => {
    if (value === null || typeof value === "boolean" || typeof value === "string") return "ok";
    if (typeof value === "number") return Number.isFinite(value) ? "ok" : "bad";
    if (value === undefined || typeof value === "function" || typeof value === "symbol") return nested ? "bad" : "skip";
    if (typeof value === "bigint") return "bad";
    if (!nested && (value instanceof Node || value === window)) return "skip";
    if (!nested && /^\[object Intl\./.test(Object.prototype.toString.call(value))) return "skip";
    if (seen.has(value)) return "bad";
    const proto = Object.getPrototypeOf(value);
    const plain = Array.isArray(value) || proto === Object.prototype || proto === null;
    if (!plain) return "bad";
    seen.add(value);
    const verdicts = Object.keys(value).map((key) => {
      const desc = Object.getOwnPropertyDescriptor(value, key);
      return desc.get || desc.set ? "bad" : classify(desc.value, true, seen);
    });
    seen.delete(value);
    return verdicts.every((v) => v === "ok") ? "ok" : "bad";
  };

  // A JSON string (or a flag): a deep value never crosses the protocol as an object.
  const readGlobal = (name) => {
    try {
      const own = Object.getOwnPropertyDescriptor(window, name);
      if (own && (own.get || own.set)) return { unreachable: true };
      const value = (0, eval)(name);
      if (Object.prototype.toString.call(value) === "[object Date]") return { json: JSON.stringify(Date.prototype.toISOString.call(value)) };
      const verdict = classify(value, false, new Set());
      if (verdict === "skip") return { skip: true };
      if (verdict === "bad") return { unreachable: true };
      const json = JSON.stringify(value);
      return json.length > MAX_GLOBAL_CHARS ? { unreachable: true } : { json };
    } catch (e) {
      return { unreachable: true };
    }
  };

  const readGlobals = (names) => {
    const values = {};
    const unreachable = [];
    for (const name of names) {
      const read = readGlobal(name);
      if (read.unreachable) unreachable.push(name);
      else if (!read.skip) values[name] = read.json;
    }
    return { values, unreachable };
  };

  const readScripts = () => {
    const scripts = [];
    const moduleNames = [];
    let importmap = false;
    for (const el of document.scripts) {
      const type = (el.getAttribute("type") || "").trim().toLowerCase();
      if (type === "importmap") importmap = true;
      const kind = type === "module" ? "module" : CLASSIC_TYPES.has(type) ? "classic" : null;
      if (!kind) continue;
      const src = el.getAttribute("src");
      // `url` is the src as the browser resolved it (against <base>), which the raw src is not.
      scripts.push({ index: scripts.length, kind, text: src ? null : el.textContent, src, url: src ? el.src : null });
      if (kind === "module" && !src) moduleNames.push(...topLevelNames(el.textContent));
    }
    const base = new Set(window[Symbol.for("ap.base")] || []);
    const windowNames = Object.getOwnPropertyNames(window).filter((n) => !base.has(n));
    const runtimeNames = Array.from(window[Symbol.for("ap.runtime")] || []);
    return { scripts, moduleNames, windowNames, importmap, runtimeNames };
  };

  // Positive readiness: what a runtime leaves behind when it has NOT finished rendering.
  // `holes` are {{...}} placeholders in the text of an element (its text nodes joined, the grammar of
  // holesOf: `Hello {{<!---->who}}` is one hole) and in any attribute value; `unresolved` are
  // sc-if, x-dc and dc-import elements still present (a runtime replaces them). Walks the
  // document and open shadow roots, script, style, template and noscript excluded, visible
  // or not. Read-only.
  const readiness = () => {
    const RUNTIME_TAGS = new Set(["sc-if", "x-dc", "dc-import"]);
    let holes = 0;
    let unresolved = 0;
    const countIn = (s) => (s.match(HOLE) || []).length;
    const stack = [document.documentElement];
    while (stack.length) {
      const node = stack.pop();
      if (node.nodeType !== 1 || SKIPPED_TAGS.has(node.localName)) continue;
      if (RUNTIME_TAGS.has(node.localName)) unresolved += 1;
      holes += countIn(joinText(node));
      for (const attr of node.attributes) holes += countIn(attr.value);
      if (node.shadowRoot) {
        holes += countIn(joinText(node.shadowRoot));
        stack.push(...node.shadowRoot.children);
      }
      stack.push(...node.children);
    }
    return { holes, unresolved };
  };

  // ------------------------------------------------------------------- ops
  switch (arg.op) {
    case "snapshot": return snapshot();
    case "scripts": return readScripts();
    case "readiness": return readiness();
    case "modulenames": return arg.sources.flatMap(topLevelNames);
    case "globals": return readGlobals(arg.names);
    case "html": return document.documentElement.outerHTML;
    case "docclick": return documentListener();
    case "effects": return window[Symbol.for("ap.effects")] ? window[Symbol.for("ap.effects")].n : 0;
    case "webgl": return { ...(window[Symbol.for("ap.webgl")] || { asked: 0, failed: 0 }) };
    case "attempts": return Array.from(window[Symbol.for("ap.attempts")] || []);
    case "click": {
      const el = resolveLoc(arg.loc);
      if (!el) return { ok: false };
      // The press sequence a pointer makes, then the click: a document-level
      // mousedown or pointerdown handler hears it like a user's.
      const fire = (type, Ctor) => el.dispatchEvent(new Ctor(type, { bubbles: true, cancelable: true, composed: true, view: window }));
      for (const type of ["pointerdown", "mousedown", "pointerup", "mouseup"]) fire(type, type.startsWith("pointer") ? PointerEvent : MouseEvent);
      if (el instanceof HTMLElement) el.click();
      else fire("click", MouseEvent);
      return { ok: true };
    }
    default: throw new Error(`unknown op ${arg.op}`);
  }
})
