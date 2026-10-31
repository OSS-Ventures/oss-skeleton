// bundle.mjs: intake of an artifact bundle (the seam of SCHEMA.md § The bundle seam).
// The supervisor reads each listed file once, hashes the bytes it captured and hands
// those bytes on; nothing here reopens a live file after readBundle returns.
import { createHash } from "node:crypto";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

export const ORIGIN = "https://artifact.invalid";
export const SINGLE_FILE_KEY = "/artifact.html";
export const MAX_FILES = 256;
export const MAX_FILE_BYTES = 8 * 1024 * 1024;
export const MAX_TOTAL_BYTES = 32 * 1024 * 1024;
const MAX_MANIFEST_BYTES = 1024 * 1024;
const MAX_LINK_HOPS = 40;

const TYPES = {
  html: "text/html; charset=utf-8",
  htm: "text/html; charset=utf-8",
  js: "text/javascript",
  mjs: "text/javascript",
  css: "text/css",
  json: "application/json",
  svg: "image/svg+xml",
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  woff2: "font/woff2",
  txt: "text/plain; charset=utf-8",
};

export class BundleError extends Error {
  constructor(message) {
    super(message);
    this.name = "BundleError";
  }
}

const sha256Of = (buf) => createHash("sha256").update(buf).digest("hex");

export function typeOf(file) {
  const ext = path.posix.extname(file).slice(1).toLowerCase();
  return TYPES[ext] ?? "application/octet-stream";
}

// The manifest key of a path: the pathname the URL parser gives its percent-encoded
// segments, so the key is exactly what a request for the file parses to (the parser
// leaves @ + , = ; & $ : [ ] alone; Chromium requests `|` as %7C, so it is encoded). Only the characters that would end or alter a
// path are encoded first: %, ?, #, controls and space.
export function urlPathOf(segments) {
  const encoded = segments.map((s) => s.replace(/[%?#|\x00-\x20\x7f]/g, encodeURIComponent));
  return new URL(`${ORIGIN}/${encoded.join("/")}`).pathname;
}

// A listed path as a segment array, or a BundleError naming why it is refused.
function parseListedPath(p) {
  if (typeof p !== "string" || p === "") throw new BundleError(`bundle path ${JSON.stringify(p)} is not a non-empty string`);
  if (p.includes("\0") || p.includes("\\")) throw new BundleError(`bundle path ${JSON.stringify(p)} holds a NUL or a backslash`);
  if (p.startsWith("/")) throw new BundleError(`bundle path ${p} is absolute`);
  const segments = p.split("/");
  for (const s of segments) {
    if (s === "" || s === "." || s === "..") throw new BundleError(`bundle path ${p} has an empty or dot segment`);
    if (s.startsWith(".")) throw new BundleError(`bundle path ${p} names a dot file: ${s}`);
  }
  return segments;
}

function describe(st) {
  if (st.isSymbolicLink()) return "a symlink";
  if (st.isDirectory()) return "a directory";
  return "a special file";
}

// Refuse a symlink anywhere between the root and the file.
function assertPlainDirs(root, segments, p) {
  let cur = root;
  for (const s of segments.slice(0, -1)) {
    cur = path.join(cur, s);
    let st;
    try { st = fs.lstatSync(cur); } catch { throw new BundleError(`bundle file ${p} is missing (no directory ${s})`); }
    if (!st.isDirectory()) throw new BundleError(`bundle path ${p} crosses ${describe(st)}: ${s}`);
  }
}

// One read of one regular file: lstat, open O_NOFOLLOW, fstat the descriptor, read
// the bytes. `budget` is the total bytes still allowed.
function captureFile(abs, label, budget, maxBytes = MAX_FILE_BYTES) {
  let before;
  try { before = fs.lstatSync(abs); } catch { throw new BundleError(`bundle file ${label} is missing`); }
  if (!before.isFile()) throw new BundleError(`bundle file ${label} is ${describe(before)}, not a regular file`);
  const flags = fs.constants.O_RDONLY | fs.constants.O_NOFOLLOW | fs.constants.O_NONBLOCK;
  let fd;
  try { fd = fs.openSync(abs, flags); } catch (e) { throw new BundleError(`bundle file ${label} cannot be opened (${e.code})`); }
  try {
    const st = fs.fstatSync(fd);
    if (!st.isFile() || st.dev !== before.dev || st.ino !== before.ino) {
      throw new BundleError(`bundle file ${label} changed while it was opened`);
    }
    if (st.size > maxBytes) throw new BundleError(`bundle file ${label} is over ${maxBytes} bytes`);
    if (st.size > budget) throw new BundleError(`bundle is over ${MAX_TOTAL_BYTES} bytes in total`);
    const body = Buffer.alloc(st.size);
    let got = 0;
    while (got < st.size) {
      const n = fs.readSync(fd, body, got, st.size - got, got);
      if (n === 0) break;
      got += n;
    }
    if (got !== st.size) throw new BundleError(`bundle file ${label} shrank while it was read`);
    if (fs.readSync(fd, Buffer.alloc(1), 0, 1, got) !== 0) throw new BundleError(`bundle file ${label} grew while it was read`);
    return { body, dev: st.dev, ino: st.ino, nlink: st.nlink };
  } finally {
    fs.closeSync(fd);
  }
}

function parseManifest(root) {
  const abs = path.join(root, "bundle.json");
  const { body, dev, ino } = captureFile(abs, "bundle.json", MAX_MANIFEST_BYTES, MAX_MANIFEST_BYTES);
  let manifest;
  try { manifest = JSON.parse(body.toString("utf8")); } catch (e) { throw new BundleError(`bundle.json is not valid JSON (${e.message})`); }
  if (manifest === null || typeof manifest !== "object" || Array.isArray(manifest)) throw new BundleError("bundle.json is not an object");
  if (typeof manifest.entry !== "string") throw new BundleError("bundle.json has no string entry");
  if (!Array.isArray(manifest.files) || manifest.files.length === 0) throw new BundleError("bundle.json has no files list");
  if (manifest.files.length > MAX_FILES) throw new BundleError(`bundle lists ${manifest.files.length} files, more than ${MAX_FILES}`);
  if (!manifest.files.includes(manifest.entry)) throw new BundleError(`bundle entry ${manifest.entry} is not in files`);
  if (manifest.runtime !== undefined) {
    const ok = Array.isArray(manifest.runtime) && manifest.runtime.every((p) => typeof p === "string" && manifest.files.includes(p));
    if (!ok) throw new BundleError("bundle.json runtime is not a list of listed paths");
  }
  // The manifest is never served, but an output must not be it nor an alias of it.
  Object.defineProperty(manifest, "source", { value: { abs, dev, ino }, enumerable: false });
  return manifest;
}

// A listed name must be spelled byte for byte as its directory entry: a filesystem that folds
// case or Unicode normalisation (APFS) would otherwise open one file under several spellings,
// slip past the hard-link count, or serve the manifest as "Bundle.json".
function assertExactNames(root, segments, p) {
  let cur = root;
  for (const segment of segments) {
    if (!fs.readdirSync(cur).includes(segment)) {
      throw new BundleError(`bundle path ${p}: ${segment} is not spelled as its directory entry (case or Unicode form differs)`);
    }
    cur = path.join(cur, segment);
  }
}

// A hard link is allowed only when every one of its names is itself listed.
function assertLinksListed(captured) {
  const seen = new Map();
  for (const f of captured) seen.set(`${f.dev}:${f.ino}`, (seen.get(`${f.dev}:${f.ino}`) ?? 0) + 1);
  for (const f of captured) {
    if (f.nlink > 1 && seen.get(`${f.dev}:${f.ino}`) !== f.nlink) {
      throw new BundleError(`bundle file ${f.path} is a hard link whose other name is outside the list`);
    }
  }
}

function assemble(entries, entryPath, extraSources = []) {
  const files = new Map();
  const lines = [];
  for (const e of entries) {
    if (files.has(e.urlPath)) throw new BundleError(`two bundle files share the key ${e.urlPath}`);
    files.set(e.urlPath, { body: e.body, type: typeOf(e.path), sha256: e.sha256 });
    lines.push(`${e.urlPath}\0${e.sha256}\n`);
  }
  lines.sort();
  const digest = sha256Of(lines.join(""));
  const sorted = [...entries].sort((a, b) => (a.urlPath < b.urlPath ? -1 : 1));
  const entryKey = entries.find((e) => e.path === entryPath).urlPath;
  const bundle = {
    origin: ORIGIN,
    entryKey,
    files,
    sha256: digest,
    bundle: {
      sha256: digest,
      entry: entryKey,
      files: sorted.map((e) => ({ path: e.urlPath, sha256: e.sha256, bytes: e.body.length })),
    },
  };
  // Where the bytes came from, for the output-overlap check only; never serialised.
  Object.defineProperty(bundle, "sources", {
    value: [...entries.map((e) => ({ abs: e.abs, dev: e.dev, ino: e.ino })), ...extraSources],
    enumerable: false,
  });
  return bundle;
}

export function readBundle(dir) {
  let root;
  try { root = fs.realpathSync(dir); } catch { throw new BundleError(`${dir} is not a readable directory`); }
  if (!fs.statSync(root).isDirectory()) throw new BundleError(`${dir} is not a directory`);
  const manifest = parseManifest(root);
  const entries = [];
  let budget = MAX_TOTAL_BYTES;
  for (const p of manifest.files) {
    const segments = parseListedPath(p);
    assertPlainDirs(root, segments, p);
    const abs = path.join(root, ...segments);
    const got = captureFile(abs, p, budget);
    assertExactNames(root, segments, p);
    if (got.dev === manifest.source.dev && got.ino === manifest.source.ino) {
      throw new BundleError(`bundle file ${p} is the manifest (bundle.json), which is never served`);
    }
    budget -= got.body.length;
    entries.push({ ...got, path: p, abs, urlPath: urlPathOf(segments), sha256: sha256Of(got.body) });
  }
  assertLinksListed(entries);
  const bundle = assemble(entries, manifest.entry, [manifest.source]);
  // The runtime file(s) the manifest names, as manifest keys: what lets the collector tell the
  // names a runtime leaves from the page's own data.
  bundle.runtime = (manifest.runtime ?? []).map((p) => urlPathOf(parseListedPath(p)));
  return bundle;
}

export function singleFileBundle(file) {
  let abs;
  try { abs = fs.realpathSync(file); } catch { throw new BundleError(`${file} is not a readable file`); }
  const got = captureFile(abs, file, MAX_TOTAL_BYTES);
  const entry = { ...got, path: "artifact.html", abs, urlPath: SINGLE_FILE_KEY, sha256: sha256Of(got.body) };
  const bundle = assemble([entry], "artifact.html");
  // A one-file bundle is always served as HTML: the name on disk is not.
  bundle.files.get(SINGLE_FILE_KEY).type = TYPES.html;
  return bundle;
}

export function resolveBundle(p) {
  let st;
  try { st = fs.statSync(p); } catch { throw new BundleError(`${p} does not exist`); }
  if (st.isDirectory()) return readBundle(p);
  if (st.isFile()) return singleFileBundle(p);
  throw new BundleError(`${p} is neither a directory nor a regular file`);
}

// The location a path will really have, whether or not it exists yet: symlinks
// followed where they are met (so a `..` after a symlink climbs out of the link's
// target, as the kernel does), a dangling one by its target, the missing tail kept as
// written.
function realish(p) {
  const start = path.isAbsolute(p) ? p : `${process.cwd()}${path.sep}${p}`;
  const pending = start.split(path.sep).filter(Boolean).reverse();
  let cur = path.sep;
  let hops = 0;
  let exists = true;
  while (pending.length) {
    const part = pending.pop();
    if (part === ".") continue;
    if (part === "..") { cur = path.dirname(cur); continue; }
    const next = path.join(cur, part);
    let st = null;
    if (exists) {
      try { st = fs.lstatSync(next); } catch { exists = false; }
    }
    if (st !== null && st.isSymbolicLink()) {
      hops += 1;
      if (hops > MAX_LINK_HOPS) throw new BundleError(`${p}: too many symlinks`);
      const target = fs.readlinkSync(next);
      if (path.isAbsolute(target)) cur = path.sep;
      pending.push(...target.split(path.sep).filter(Boolean).reverse());
      continue;
    }
    cur = next;
  }
  return cur;
}

// Inside the root by identity, not by spelling: some ancestor of the path (the deepest that
// exists and every one above it) is the root's own dev:ino, so another spelling of the root
// on a case-folding filesystem is caught.
function insideRoot(where, rootStat) {
  for (let cur = where; ; cur = path.dirname(cur)) {
    try {
      const st = fs.statSync(cur);
      if (st.dev === rootStat.dev && st.ino === rootStat.ino) return true;
    } catch { /* does not exist: look higher */ }
    if (path.dirname(cur) === cur) return false;
  }
}

export function assertOutputsClear(bundle, rootDir, outPaths) {
  const root = rootDir ? fs.realpathSync(rootDir) : null;
  const rootStat = root ? fs.statSync(root) : null;
  const sources = bundle.sources ?? [];
  for (const out of outPaths) {
    if (!out) continue;
    for (const candidate of [out, `${out}.tmp`]) {
      const where = realish(candidate);
      if (root && (where === root || where.startsWith(root + path.sep) || insideRoot(where, rootStat))) {
        throw new BundleError(`${candidate} is inside the bundle root ${root}`);
      }
      let st = null;
      try { st = fs.statSync(candidate); } catch { /* absent or dangling: the path check covers it */ }
      for (const src of sources) {
        if (where === src.abs || (st !== null && st.dev === src.dev && st.ino === src.ino)) {
          throw new BundleError(`${candidate} is a bundle file or an alias of one: ${src.abs}`);
        }
      }
    }
  }
}

function main(argv) {
  const [cmd, target, ...rest] = argv;
  if (cmd !== "check" || !target) {
    process.stderr.write("usage: bundle.mjs check <artifact> [<output> ...]\n");
    return 2;
  }
  try {
    const bundle = resolveBundle(target);
    assertOutputsClear(bundle, fs.statSync(target).isDirectory() ? target : null, rest);
    return 0;
  } catch (e) {
    if (!(e instanceof BundleError)) throw e;
    process.stderr.write(`artifact-extract: ${e.message}\n`);
    return 2;
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  process.exitCode = main(process.argv.slice(2));
}
