// The ES modules a page's module scripts pull in, found from the served bytes alone:
// nothing is evaluated. A module's top-level bindings cannot be read by the collector, so
// collector.js names them (op "modulenames") and they are listed as data_unreachable. What
// this walk cannot follow or name is reported as a sentinel name (`module:...`) in the same
// list, so coverage never reads complete over something the walk skipped.
import { ORIGIN } from "./bundle.mjs";

export const MAX_MODULES = 64;
export const MAX_DEPTH = 16;
export const SENTINEL_TRUNCATED = "module:truncated-at-cap";
export const SENTINEL_IMPORTMAP = "module:importmap";
const MAX_TOKENS_PER_STATEMENT = 4000;

// A linear tokenizer: words, same-line strings (their value), and single punctuation
// characters; comments are skipped. This is best-effort information, never a guarantee: every
// module script is reported as a sentinel whatever this reads. A quote or a slash inside a string
// can never hide a later import (a string is read first when its quote comes first, a comment
// when its slashes do). Template literals are scanned as code for the same reason.
function tokenize(code) {
  const tokens = [];
  let i = 0;
  while (i < code.length) {
    const c = code[i];
    if (c === " " || c === "\n" || c === "\t" || c === "\r") { i += 1; continue; }
    // Comments before strings: a quote inside a comment must not open a string.
    if (c === "/" && code[i + 1] === "/") { while (i < code.length && code[i] !== "\n") i += 1; continue; }
    if (c === "/" && code[i + 1] === "*") { const end = code.indexOf("*/", i + 2); i = end < 0 ? code.length : end + 2; continue; }
    if (c === '"' || c === "'") {
      let j = i + 1;
      let value = "";
      while (j < code.length && code[j] !== c && code[j] !== "\n") {
        if (code[j] === "\\" && j + 1 < code.length && code[j + 1] !== "\n") { value += code[j + 1]; j += 2; continue; }
        value += code[j];
        j += 1;
      }
      tokens.push({ t: "s", v: value, a: i });
      i = code[j] === c ? j + 1 : j;
      continue;
    }
    if (/[\w$]/.test(c)) {
      let j = i + 1;
      while (j < code.length && /[\w$]/.test(code[j])) j += 1;
      tokens.push({ t: "w", v: code.slice(i, j), a: i, z: j });
      i = j;
      continue;
    }
    tokens.push({ t: "p", v: c, a: i, z: i + 1 });
    i += 1;
  }
  return tokens;
}

const isWord = (tok, v) => tok !== undefined && tok.t === "w" && tok.v === v;
const isPunct = (tok, v) => tok !== undefined && tok.t === "p" && tok.v === v;

// After a module specifier: `with { type: "json" }` or `assert { ... }`. The type, or null.
function attributeType(tokens, at) {
  if (!(isWord(tokens[at], "with") || isWord(tokens[at], "assert")) || !isPunct(tokens[at + 1], "{")) return null;
  for (let k = at + 2; k < tokens.length && !isPunct(tokens[k], "}"); k += 1) {
    if (isWord(tokens[k], "type") && isPunct(tokens[k + 1], ":") && tokens[k + 2]?.t === "s") return tokens[k + 2].v;
  }
  return "";
}

// The static imports and re-exports of a module's source, in order:
// {spec, binding: whether names are imported, attribute: the import attribute's type or null}.
export function staticImportDetails(code) {
  const tokens = tokenize(code);
  const found = [];
  for (let i = 0; i < tokens.length; i += 1) {
    const tok = tokens[i];
    if (tok.t !== "w" || (tok.v !== "import" && tok.v !== "export") || (isPunct(tokens[i - 1], ".") && tokens[i - 1].z === tok.a)) continue; // x.import is a member, a comment ending in a dot is not
    const next = tokens[i + 1];
    if (tok.v === "import") {
      if (next === undefined || isPunct(next, "(") || isPunct(next, ".")) continue;
      if (next.t === "s") { found.push({ spec: next.v, binding: false, attribute: attributeType(tokens, i + 2) }); continue; }
    } else if (!isPunct(next, "{") && !isPunct(next, "*")) continue;
    // Bindings (or an export list) up to `from "x"`, within one statement.
    for (let k = i + 1; k < tokens.length && k < i + MAX_TOKENS_PER_STATEMENT; k += 1) {
      if (isPunct(tokens[k], ";") || (tokens[k].t === "w" && (tokens[k].v === "import" || tokens[k].v === "export"))) break;
      if (isWord(tokens[k], "from") && tokens[k + 1]?.t === "s") {
        found.push({ spec: tokens[k + 1].v, binding: true, attribute: attributeType(tokens, k + 2) });
        break;
      }
    }
  }
  return found;
}

// The specifiers alone.
export const staticImports = (code) => staticImportDetails(code).map((d) => d.spec);

// A path (./, ../, /) or an absolute URL of the virtual origin can name a file of the
// bundle; a bare specifier ("lodash") or another origin is not looked for.
const isLookedFor = (spec) => /^\.{0,2}\//.test(spec) || spec.startsWith(`${ORIGIN}/`);

function keyOf(spec, from, files) {
  try {
    const u = new URL(spec, from);
    return u.origin === ORIGIN && files.has(u.pathname) ? u.pathname : null;
  } catch (error) { return null; }
}

const isJavaScript = (file) => /javascript|ecmascript/i.test(file.type);

// The sentinels every module script owes, however much of it could be read: a module cannot be
// proven free of data. Inline: `module:inline#<n>` (n counts inline modules in order); external:
// `module:<src as written>`, plus `module:<key>` when it resolves to a served file.
// What a page's module scripts reach, once each, within the caps: `sources` is the text of
// every JavaScript module reachable from the external module scripts and from the static
// imports of all module scripts (an inline module's own text is not returned: the collector
// reads its names); `sentinels` names what could not be followed or named:
//   module:<key>            a served JSON or CSS module (or any non-JavaScript file with a
//                           binding or an import attribute): its bindings are unreadable
//   module:truncated-at-cap a cap stopped the walk
//   module:importmap        the page has an import map: bare specifiers resolve through it
// A module that is not in the manifest is simply not found: the unserved rules cover its load.
export function reachableModules({ scripts, docUrl, files, importMap = false }) {
  const visited = new Set();
  const queue = [];
  const sentinels = new Set(importMap ? [SENTINEL_IMPORTMAP] : []);
  const enqueue = (key, depth) => {
    if (key === null || visited.has(key)) return;
    if (visited.size >= MAX_MODULES || depth > MAX_DEPTH) { sentinels.add(SENTINEL_TRUNCATED); return; }
    visited.add(key);
    sentinels.add(`module:${key}`);
    queue.push({ key, depth });
  };
  const follow = (code, from, depth) => {
    for (const d of staticImportDetails(code)) {
      if (!isLookedFor(d.spec)) continue;
      const key = keyOf(d.spec, from, files);
      if (key === null) continue;
      if (!isJavaScript(files.get(key)) && !visited.has(key)) {
        // Not JavaScript: never lexed as such; unreadable if anything is bound from it.
        if (d.binding || d.attribute !== null) sentinels.add(`module:${key}`);
        continue;
      }
      if (d.attribute) sentinels.add(`module:${key}`);
      enqueue(key, depth);
    }
  };
  let inline = 0;
  for (const s of scripts) {
    if (s.kind !== "module") continue;
    if (s.src) {
      // `url` is what the browser resolved (against <base>); the raw src resolved here is a fallback.
      const key = keyOf(s.url || s.src, docUrl, files);
      sentinels.add(`module:${s.src}`);
      if (key !== null) sentinels.add(`module:${key}`);
      enqueue(key, 0);
    } else {
      inline += 1;
      sentinels.add(`module:inline#${inline}`);
      if (typeof s.text === "string") follow(s.text, docUrl, 1);
    }
  }
  const sources = [];
  for (let i = 0; i < queue.length; i += 1) {
    const { key, depth } = queue[i];
    const code = files.get(key).body.toString("utf8");
    sources.push(code);
    follow(code, `${ORIGIN}${key}`, depth + 1);
  }
  return { sources, sentinels: [...sentinels].sort() };
}
