// The ES modules a page's module scripts pull in, found from the served bytes alone:
// nothing is evaluated. A module's top-level bindings cannot be read by the collector, so
// collector.js names them (op "modulenames") and they are listed as data_unreachable.
import { ORIGIN } from "./bundle.mjs";

export const MAX_MODULES = 64;
export const MAX_DEPTH = 16;

// A `//` right after a colon, a word or a quote is a URL inside a string, not a comment.
const COMMENTS = /\/\*[\s\S]*?\*\/|(?<![:\w"'])\/\/[^\n]*/g;
// import "x" | import a, {b} from "x" | import * as n from "x" | export * from "x" | export {a} from "x".
// A dynamic import("x") has a parenthesis where these have a string or a binding: not matched.
const STATIC_IMPORT = /\bimport(?![\w$])\s*(?:[\w$*{}\s,]+?\s*from\s*)?(["'])([^"'\n]+)\1/g;
const STATIC_REEXPORT = /\bexport(?![\w$])\s*(?:\*(?:\s*as\s+[\w$]+)?|\{[^}]*\})\s*from\s*(["'])([^"'\n]+)\1/g;

// The specifiers of the static imports and re-exports of a module's source, in order.
export function staticImports(code) {
  const text = code.replace(COMMENTS, " ");
  const found = [];
  for (const pattern of [STATIC_IMPORT, STATIC_REEXPORT]) {
    for (const m of text.matchAll(pattern)) found.push({ at: m.index, spec: m[2] });
  }
  return found.sort((a, b) => a.at - b.at).map((f) => f.spec);
}

// Only a specifier that is a path (./, ../ or /) can name a file of the bundle; a bare one
// ("lodash") or an absolute URL elsewhere is not looked for.
const isPathSpecifier = (spec) => /^(\.{0,2}\/)/.test(spec);

// The manifest key a path specifier resolves to from an importing URL, or null.
function keyOf(spec, from, files) {
  try {
    const u = new URL(spec, from);
    return u.origin === ORIGIN && files.has(u.pathname) ? u.pathname : null;
  } catch (error) { return null; }
}

// Source text of every module reachable from the page's external module scripts and from the
// static imports of all module scripts (inline included), once each, within the caps. A module
// that is not in the manifest is simply not found: the unserved rules cover its load.
// `scripts` is the page's script list ({kind, src, text}); inline module text is NOT returned
// (its own names are read by the collector), only what it imports.
export function reachableModuleSources({ scripts, docUrl, files }) {
  const visited = new Set();
  const queue = [];
  const enqueue = (key, depth) => {
    if (key === null || visited.has(key) || visited.size >= MAX_MODULES || depth > MAX_DEPTH) return;
    visited.add(key);
    queue.push({ key, depth });
  };
  const follow = (code, from, depth) => {
    for (const spec of staticImports(code)) if (isPathSpecifier(spec)) enqueue(keyOf(spec, from, files), depth);
  };
  for (const s of scripts) {
    if (s.kind !== "module") continue;
    if (s.src) enqueue(keyOf(s.src, docUrl, files), 0);
    else if (typeof s.text === "string") follow(s.text, docUrl, 1);
  }
  const sources = [];
  for (let i = 0; i < queue.length; i += 1) {
    const { key, depth } = queue[i];
    const code = files.get(key).body.toString("utf8");
    sources.push(code);
    follow(code, `${ORIGIN}${key}`, depth + 1);
  }
  return sources;
}
