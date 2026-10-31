// The global names a runtime file's own served text WRITES on the global object. Fail closed: a
// read, a comment, a string, a property write on another object or a bracket form never counts,
// and when the text holds a `/` that could be a regex literal or a division (so that code and
// string contents cannot be told apart for sure) nothing is attributed at all: every name stays
// data. Top-level declarations are not read here: the collector's own lexer (collector.js,
// topLevelNames, which skips regex literals and template expressions) names them in the page.
// Nothing is evaluated.

const GLOBAL_OBJECTS = ["window", "globalThis", "self"];
const REGEX_PRECEDERS = "(,=:[!&|?{;+-*%<>~^";
const REGEX_KEYWORDS = new Set(["return", "typeof", "case", "in", "of", "delete", "void", "throw", "new", "else", "do", "instanceof", "yield", "await"]);
const CONTROL_HEADS = new Set(["if", "while", "for", "with"]);

// The text with comments and the contents of strings, templates and regex literals blanked (same
// length), plus whether a `/` was ambiguous. Template expressions (`${...}`) are code again.
export function blank(code) {
  const out = [];
  const parens = [];
  const modes = ["code"];
  let ambiguous = false;
  let prev = "";
  let lastWord = "";
  let closedControl = false;
  let i = 0;
  const push = (c) => out.push(c === "\n" ? "\n" : " ");
  while (i < code.length) {
    const c = code[i];
    const mode = modes[modes.length - 1];
    if (mode === "tpl") {
      if (c === "\\" && i + 1 < code.length) { push(c); push(code[i + 1]); i += 2; continue; }
      if (c === "`") { out.push(c); modes.pop(); prev = "s"; i += 1; continue; }
      if (c === "$" && code[i + 1] === "{") { out.push("$", "{"); modes.push("code"); parens.push({ brace: true, tpl: true }); prev = "{"; i += 2; continue; }
      push(c);
      i += 1;
      continue;
    }
    if (c === "/" && code[i + 1] === "/") { while (i < code.length && code[i] !== "\n") { push(code[i]); i += 1; } continue; }
    if (c === "/" && code[i + 1] === "*") {
      const end = code.indexOf("*/", i + 2);
      const stop = end < 0 ? code.length : end + 2;
      while (i < stop) { push(code[i]); i += 1; }
      continue;
    }
    if (c === '"' || c === "'") {
      out.push(c);
      i += 1;
      while (i < code.length && code[i] !== c && code[i] !== "\n") {
        if (code[i] === "\\" && i + 1 < code.length && code[i + 1] !== "\n") { push(code[i]); push(code[i + 1]); i += 2; continue; }
        push(code[i]);
        i += 1;
      }
      if (code[i] === c) { out.push(c); i += 1; } else ambiguous = true;
      prev = "s";
      continue;
    }
    if (c === "`") { out.push(c); modes.push("tpl"); i += 1; continue; }
    if (c === "/") {
      const regexOk = prev === "" || REGEX_PRECEDERS.includes(prev) || (prev === "w" && REGEX_KEYWORDS.has(lastWord));
      const afterBrace = prev === "}";
      const afterControl = prev === ")" && closedControl;
      if (afterBrace || afterControl) ambiguous = true;
      if (regexOk) {
        out.push("/");
        i += 1;
        let inClass = false;
        while (i < code.length && code[i] !== "\n" && (inClass || code[i] !== "/")) {
          if (code[i] === "\\" && i + 1 < code.length) { push(code[i]); push(code[i + 1]); i += 2; continue; }
          if (code[i] === "[") inClass = true;
          else if (code[i] === "]") inClass = false;
          push(code[i]);
          i += 1;
        }
        if (code[i] === "/") { out.push("/"); i += 1; while (i < code.length && /[a-z]/i.test(code[i])) { push(code[i]); i += 1; } } else ambiguous = true;
        prev = "s";
        continue;
      }
      out.push("/");
      prev = "/";
      i += 1;
      continue;
    }
    if (/[\w$]/.test(c)) {
      let j = i;
      while (j < code.length && /[\w$]/.test(code[j])) j += 1;
      lastWord = code.slice(i, j);
      for (let k = i; k < j; k += 1) out.push(code[k]);
      prev = "w";
      i = j;
      continue;
    }
    if (c === "(") parens.push({ control: prev === "w" && CONTROL_HEADS.has(lastWord) });
    if (c === "{") parens.push({ brace: true });
    if (c === ")") { const top = parens.pop(); closedControl = Boolean(top && top.control); }
    if (c === "}") {
      const top = parens.pop();
      if (top && top.tpl) modes.pop();
    }
    out.push(c);
    if (!/\s/.test(c)) prev = c;
    i += 1;
  }
  return { code: out.join(""), ambiguous };
}

const escapeRe = (s) => s.replace(/[$.*+?^${}()|[\]\\]/g, "\\$&");

// Matching close of the bracket at `open` in blanked code, or -1.
function matching(code, open) {
  const opener = code[open];
  const closer = { "(": ")", "{": "}", "[": "]" }[opener];
  let depth = 0;
  for (let j = open; j < code.length; j += 1) {
    if (code[j] === opener) depth += 1;
    else if (code[j] === closer) { depth -= 1; if (depth === 0) return j; }
  }
  return -1;
}

// The call arguments (split at depth 1) of the `(` at `open`.
function callArgs(code, open) {
  const close = matching(code, open);
  if (close < 0) return [];
  const args = [];
  let depth = 0;
  let from = open + 1;
  for (let j = open + 1; j < close; j += 1) {
    if ("([{".includes(code[j])) depth += 1;
    else if (")]}".includes(code[j])) depth -= 1;
    else if (code[j] === "," && depth === 0) { args.push(code.slice(from, j).trim()); from = j + 1; }
  }
  args.push(code.slice(from, close).trim());
  return args;
}

const BLOCK_HEADS = new Set(["if", "for", "while", "switch", "catch", "with"]);

// The wrapper body (open..close) with every nested function, method, arrow function and class body
// blanked: what is left is the code at the wrapper's own function level, where its parameter and its
// `this` mean what the call gave them. A nested function may rebind the name or have another `this`.
function ownLevel(code, open, close) {
  const chars = Array.from(code);
  const blankRange = (from, to) => { for (let k = from; k <= to; k += 1) if (chars[k] !== "\n") chars[k] = " "; };
  for (let j = open + 1; j < close; j += 1) {
    if (chars[j] === "{") {
      let k = j - 1;
      while (k > open && /\s/.test(chars[k])) k -= 1;
      let nested = false;
      if (chars[k] === ")") {
        let depth = 0;
        let m = k;
        for (; m > open; m -= 1) { if (chars[m] === ")") depth += 1; else if (chars[m] === "(") { depth -= 1; if (depth === 0) break; } }
        let w = m - 1;
        while (w > open && /\s/.test(chars[w])) w -= 1;
        let start = w;
        while (start > open && /[\w$]/.test(chars[start - 1])) start -= 1;
        nested = !BLOCK_HEADS.has(chars.slice(start, w + 1).join(""));
      } else if (chars[k] === ">" && chars[k - 1] === "=") nested = true;
      else nested = /\bclass\b[^{}]*$/.test(chars.slice(open, j).join("").slice(-200));
      if (nested) { const end = matching(chars.join(""), j); if (end > j) { blankRange(j, end); j = end; } }
    } else if (chars[j] === "=" && chars[j + 1] === ">" && !/\{/.test(chars[j + 2 + code.slice(j + 2).search(/\S/)] ?? "")) {
      let depth = 0;
      let m = j + 2;
      for (; m < close; m += 1) {
        if ("([{".includes(chars[m])) depth += 1;
        else if (")]}".includes(chars[m])) { if (depth === 0) break; depth -= 1; }
        else if ((chars[m] === ";" || chars[m] === ",") && depth === 0) break;
      }
      blankRange(j, m - 1);
      j = m - 1;
    }
  }
  return chars.slice(open + 1, close).join("");
}

// Names written through an alias of the global object by an immediately invoked wrapper, at the
// wrapper's own function level: `!function(e){...}(self)`, `(function(root){...})(window)`,
// `(function(g,f){...})(this,function(){...})`, `(function(){...}).call(this)`. A parameter is an alias
// when the call gives it the global object or `this`; `this` is an alias inside the body only for
// a wrapper at the top level of the file called with `.call(<global or this>)`.
function wrapperWrites(code) {
  const names = new Set();
  const head = /function\s*[\w$]*\s*\(([^()]*)\)\s*\{/g;
  for (const m of code.matchAll(head)) {
    const params = m[1].split(",").map((p) => p.trim());
    const bodyOpen = m.index + m[0].length - 1;
    const bodyClose = matching(code, bodyOpen);
    if (bodyClose < 0) continue;
    const after = code.slice(bodyClose + 1).match(/^\s*\)?\s*(\.call)?\s*\(/);
    if (!after) continue;
    const args = callArgs(code, bodyClose + 1 + after[0].length - 1);
    const dotCall = Boolean(after[1]);
    const isGlobal = (a) => GLOBAL_OBJECTS.includes(a) || a === "this";
    const aliases = new Set();
    if (dotCall && isGlobal(args[0]) && depthAt(code, m.index) === 0) aliases.add("this");
    params.forEach((p, k) => {
      const arg = dotCall ? args[k + 1] : args[k];
      if (p && arg !== undefined && isGlobal(arg)) aliases.add(p);
    });
    if (!aliases.size) continue;
    const own = ownLevel(code, bodyOpen, bodyClose);
    const owners = [...aliases].map(escapeRe).join("|");
    for (const w of own.matchAll(new RegExp(String.raw`(?<![\w$.])(?:${owners})\s*\.\s*([\w$]+)\s*=(?!=)`, "g"))) names.add(w[1]);
  }
  return names;
}

// How many braces are open at a position of blanked code.
function depthAt(code, index) {
  let depth = 0;
  for (let j = 0; j < index; j += 1) { if (code[j] === "{") depth += 1; else if (code[j] === "}") depth -= 1; }
  return depth;
}

// Names written on the global object by the file: `window.NAME =` anywhere, a wrapper alias's
// `NAME =` at the wrapper's own level, and `(a = a || self).NAME =`. Empty when the text is ambiguous.
export function runtimeWrites(text) {
  const { code, ambiguous } = blank(text);
  const names = new Set();
  if (ambiguous) return names;
  const direct = new RegExp(String.raw`(?<![\w$.])(?:${GLOBAL_OBJECTS.join("|")})\s*\.\s*([\w$]+)\s*=(?!=)`, "g");
  for (const m of code.matchAll(direct)) names.add(m[1]);
  for (const n of wrapperWrites(code)) names.add(n);
  const defaulted = /\(\s*([\w$]+)\s*=\s*\1\s*\|\|\s*(?:window|self|globalThis)\s*\)\s*\.\s*([\w$]+)\s*=(?!=)/g;
  for (const m of code.matchAll(defaulted)) names.add(m[2]);
  return names;
}
