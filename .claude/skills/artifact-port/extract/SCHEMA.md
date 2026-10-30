# The extractor's two schemas

`artifact-extract` turns one pinned artifact (a single HTML file) into the
semantic units a spec step reviews. It is split in two, joined by a JSON seam, so
the browser half and the logic half are tested on their own:

```
artifact.html --collect.mjs (Node + Playwright, Chromium)--> raw.json  (artifact-raw/0)
raw.json      --units.py   (python3, stdlib only)---------> units.json (artifact-units/0)
```

Both schemas are **unstable until a real artifact has been run through them**
(`"schema"` carries `/0`); a field may change before `/1`.

## Exit codes of `artifact-extract`

| Code | Meaning |
| ---- | ------- |
| 0 | units written, coverage complete |
| 3 | units written, coverage **incomplete** (`coverage.complete` false): something visible, interactive or data-bearing is unassigned, a control was not explored, or a data constant is unreachable |
| 1 | the render failed (empty `#root`, an uncaught error before first paint, the watchdog fired, a script, module or stylesheet of the artifact's own origin missing from the bundle or failing to load): no units |
| 2 | usage error, an internal error, or a bundle refused at intake (`BundleError`: a file not listed, a symlink or special file, a dot segment, a name starting with `.`, a path outside the root, a limit exceeded, an output overlapping a bundle file) |
| 4 | a dependency is missing (no `node`, no `playwright`, no Chromium): nothing ran |

A caller never reads "exit 4" as green. `units.py` alone exits 0, 3, 1 or 2 by the
same rules (it never sees code 4).

## `artifact-raw/0` — what the browser saw

```json
{
  "schema": "artifact-raw/0",
  "source": {
    "sha256": "<hex of the entry file as read>",
    "bundle": {"sha256": "<hex over the sorted lines key NUL filesha>", "entry": "/artifact.html",
               "files": [{"path": "/artifact.html", "sha256": "<hex>", "bytes": 12345}]}
  },
  "render": {
    "origin": "https://artifact.invalid", "mode": "render",
    "served": ["/artifact.html"], "unserved": [],
    "ready": "unknown", "settle": {"rounds": 3, "deadline_ms": 10000, "capped": false},
    "viewport": "1440x900", "playwright": "1.x.y", "chromium": "<version>",
    "status": "ok | failed", "reason": "<why, when failed>",
    "console_errors": ["…"], "blocked_requests": ["http://…"]
  },
  "nodes": [
    {"i": 0, "parent": null, "tag": "main", "role": "main", "name": "",
     "own_text": "", "visible": true, "interactive": false,
     "bbox": [0, 0, 1440, 900], "state_path": []}
  ],
  "scripts": [{"index": 0, "kind": "classic | module", "sha256": "<hex>"}],
  "globals": {"DATA": {"rows": [{"id": 1}]}},
  "data_unreachable": ["<name of a top-level constant the page defines but the collector could not read>"],
  "reveals": [{"control": 7, "path": [], "revealed": [12, 13]}],
  "unexplored": [{"control": 9, "why": "budget | deadline | depth | unreachable | unsupported | external-link | submit | input"}]
}
```

- `nodes` is flat. `i` is unique across **all** explored states; `parent` is the
  `i` of the DOM parent, `null` for the root. `role` and `name` come from
  Chromium's accessibility tree (CDP `Accessibility.getFullAXTree`), joined to each
  element by identity and never by position, never a hand-written algorithm. `own_text`
  is the node's direct text (whitespace-collapsed, at most 200 characters).
  `bbox` is `[x, y, width, height]` in CSS pixels at the render viewport; it is
  optional (the recorded goldens omit it because it differs between platforms): when it
  is absent a tie is ordered by document order (`i`) and `evidence.bbox` is null.
- `state_path` is the list of control `i` values clicked, in order, to reach the
  state in which this node first appeared; `[]` is the initial render.
- `visible` is the node's computed visibility (display, visibility, size, opacity
  and `aria-hidden` ancestors considered); `interactive` is true for a button,
  link, input, select, textarea, `summary`, or an element with an interactive ARIA
  role, or a click handler the collector could detect. A `tabindex` alone does not
  make an element interactive. A checkbox or radio is activated like a button; only
  text-like inputs, `select` and `textarea` are inventoried and never activated.
- `globals` holds the JSON-serialisable value of each **classic-script top-level
  `const`/`let`/`var`** the collector could read, keyed by name. A name the page
  defines but the collector cannot read (a module-scoped constant, a bundled one,
  a non-serialisable value) goes in `data_unreachable`: it makes coverage
  incomplete, it is never silently dropped.
- `reveals` records, per clicked control, which node `i` values appeared after the
  click (new visible nodes, compared with the state before it).
- **Every visible interactive element is either clicked or listed in `unexplored`**,
  never silently skipped: a custom `role=button`/`switch`/`checkbox` or a plain
  element with a click handler is a candidate like a `<button>`; one the collector
  cannot activate is listed with `why: unsupported`. A delegation root (a node that
  is interactive only because a framework registered its listener there, such as the
  app root) is not a control.
- `unexplored` lists every control that was not clicked and why. `budget` means the
  `--max-clicks` bound was hit, `depth` the depth bound; `deadline` means the wall-clock
  soft deadline (75% of `--timeout`) skipped the control and the render carries
  `deadline_cut: true`; `unreachable` means a replayed click path could not
  find its control or the click failed; `external-link`, `submit` and `input` are
  controls that are inventoried, never activated (`external-link` is a control whose
  activation navigates away from the file: the click may have been tried, the
  navigation is blocked and recorded, and the control keeps `navigates: true`). An unknown reason counts as
  `budget`: it makes coverage incomplete.
- **`render.deadline_cut`** (optional boolean, `true` only when the soft deadline cut the
  click exploration; refused when not a boolean). The default watchdog `--timeout` is 600 s
  (`artifact-extract --timeout <seconds>` passes it to the collector), so `--max-clicks`
  (150) normally binds first and the deadline is only an emergency stop. A deadline-cut run
  is **not reproducible**: which controls were clicked depends on machine speed, so its
  units must not be used for a spec. `units.py` adds a coverage note and never calls it
  complete (exit 3).
- `render` may carry more evidence than the fields above (`dialogs`, `popups`,
  `downloads`, `determinism`, `dom_unchanged`, `clicks`): the
  units file copies `render` whole and a reader ignores keys it does not know.

## The bundle seam (`artifact-raw/0`, additive)

An artifact is always a **bundle**: a directory plus a `bundle.json` listing the
files to serve (`{"entry": "<path>", "files": ["<path>", ...]}`, paths relative to
the root, POSIX, no leading `./`). A single HTML file is a one-file bundle keyed
`/artifact.html`; its directory is never served. The pin step writes `bundle.json`;
**the list is the authorisation**: nothing else in the directory is read.

`bundle.mjs` exports `readBundle(dir)` returning
`{origin, entryKey, files: Map<key, {body: Buffer, type, sha256}>, sha256}` and
throws `BundleError` (exit 2) for: an entry or file not in `files`, a symlink, a
special file, a hard link whose other name is outside the list, a name starting
with `.`, a path with a dot segment or outside the root, a duplicate canonical key,
more than 256 files, a file over 8 MiB, a total over 32 MiB. The supervisor reads
each file once, hashes the bytes it captured, and hands those bytes to the worker:
the worker never reopens a live file. `--raw`, `--out` and the `<out>.tmp` file may
not overlap a bundle file or an alias of one, nor sit inside the bundle root.

Named residual: the intake (`readBundle`, and `bundle.mjs check` in `artifact-extract`) runs
before the watchdog is armed and reads synchronously, so a stalled mount (a dead FUSE or
network filesystem) can hang it; there is no portable way to bound it from a shell, so pin
bundles on a local disk. A listed name must be byte for byte a directory entry (a filesystem
that folds case or Unicode normalisation would otherwise open one file under several
spellings), and a listed name may not be the manifest.

Named residual: the intake opens each file with `O_NOFOLLOW`, which protects only the
last path component, so a local actor that rewrites an intermediate directory of the
bundle while the intake runs could redirect a read. It needs write access to the bundle
during intake.

`bundle.json` is never served, but `--raw`/`--out` may not be it or an alias of it (symlink or
hard link), like a listed file.

A manifest key is the percent-encoded POSIX path with a leading `/`. A request is
served only when its parsed origin is exactly `https://artifact.invalid` and its
WHATWG-normalised pathname is an exact key (query and fragment ignored); any other
path of that origin is answered 404 and listed in `render.unserved`; every other
request is aborted and listed in `render.blocked_requests`, except a main-frame
navigation to any other URL: it is refused and listed in `render.navigations` (a sorted
list of URLs, optional), never in `blocked_requests`; its control stays `external-link`
and the navigation does not block coverage. `favicon.ico` is the one 404 that is not
listed.

- `source.sha256` stays the entry file's hash. `source.bundle.sha256` is the sha256
  of the concatenation, over the keys sorted by code point, of `key`, a NUL byte, the file's sha256 (64 lowercase hex characters) and a newline (`\n`), UTF-8; `rawcheck.py` recomputes it from `source.bundle.files` and refuses a mismatch; extraction identity is
  `(source.bundle.sha256, source.bundle.entry)`.
- `render.served` is the sorted list of manifest keys that were fetched;
  `render.unserved` is the sorted list of paths answered 404. `blocked_requests`
  keeps only denied requests.
- `render.mode` is `render` (JavaScript on, the default) or, in the template
  issue, `template`.
- `render.ready` is `true` only when no settle capped, every explored page (the first page
  and each page after every click's settle) was checked, and none showed what an unfinished
  runtime leaves behind, counted by a read-only walk of the document and its open shadow
  roots (script, style, template and noscript skipped, visible or not): **holes**, `{{...}}`
  placeholders in text nodes or attribute values, and **unresolved** elements, `sc-if`,
  `x-dc` and `dc-import` tags still present (a runtime replaces them). Otherwise, and when a
  page could not be checked, it is `"unknown"` and `coverage.notes` says so. A page with no
  runtime markers and no holes stays `true` (a single file stays complete): `true` means
  "settled by the counted loop and nothing unrendered seen", not proof of hydration. Named
  gaps: a mount driven by an interval, a timer due after 5 s, delays counted in frames.
  `render.readiness` is `{pages, holes, unresolved}` (optional integers >= 0): `pages` is
  how many pages were checked, `holes` and `unresolved` are the **maximum over those pages**
  (the worst one), not a sum; `rawcheck.py` refuses `ready: true` with a non-zero count.
  `render.first_page_errors` (optional, sorted strings) is the console errors of the first
  page only, the captured frame; `console_errors` pools it with every replay page.
  `render.settle` is `{rounds, deadline_ms,
  capped}`: `capped: true` means a settle hit its Node-side deadline. A capped page
  with visible content is a render `ok` captured as it stood: `ready` is `"unknown"`,
  `coverage.notes` says the page never stabilised before the settle deadline, and
  coverage is never complete (exit 3), so it is never a quiet success. The render
  fails (exit 1) only when the page is empty. A capped "Loading..." shell also exits
  3, and only that note tells it apart.
- **The settle that decides `render.settle`** is counted in Node: a round is one real
  frame and then the browser's real `requestIdleCallback` (both from a CDP isolated
  world, because the page clock fakes the page's own), with no request in flight, no
  DOM mutation observed since the previous round (a `MutationObserver` in the isolated
  world, on the document and on every open shadow root reached), an unchanged
  evidence hash (the boxes of an element under a never-ending animation, such as an
  `infinite` CSS spinner, are left out of it; a rAF-driven move cannot be told apart
  and stays a capped settle), and no pending near timer; three rounds in a row settle. The page's
  `setTimeout`, `clearTimeout` and `clearInterval` are wrapped only to observe: a
  one-shot timer due within 5000 ms counts as pending, but only during the first
  5000 ms of a settle, so a self-rearming chain delays a settle by at most that and
  never caps it. A finite animation still running and ending within the same 5000 ms
  also holds a round (it may flip visibility without moving a box); a longer one does
  not. Intervals, far timers and timers inside iframes and workers are not
  counted. A script error after the first settle goes only to `console_errors`; it
  does not fail the render. The top-level bindings of a module script, inline or served
  from the bundle (`const`, `let`, `var`, `function`, `class`, `export`), are unreachable
  to the collector: they are named from the source bytes by a conservative lexer (nothing
  is evaluated) and listed in `data_unreachable`, so coverage is incomplete; a module that
  only has side effects lists nothing. The same goes for every module reached by static
  `import` and `export ... from` of a path specifier (followed transitively, at most 64
  modules and depth 16; bare specifiers and anything outside the bundle are ignored).
  **Any module script makes coverage incomplete**: module-scoped data cannot be read, so every
  module script (inline: `module:inline#<n>`; external: `module:<src as written>` and `module:<key>`
  when it resolves to a served file, against the document's base URL) and every file reached by
  the static-import walk (`module:<key>`) is a sentinel in `data_unreachable`, whether or not
  its names could be read; the name extraction and the walk are best-effort information, not a
  guarantee. A page with only classic scripts stays complete. Not scanned: dynamic `import()`, computed specifiers, and destructuring exports
  (`export const {a} = x`), whose names are not listed. `bundle.files[].path` and `bundle.entry` are manifest keys.
- A script, module or stylesheet of the artifact's own origin that is not in the
  bundle or fails to load fails the render (exit 1, the reason names the path); any
  other unserved path makes coverage incomplete (exit 3).
- `rawcheck.py` fails closed: an unknown `mode` or `ready`, `settle` out of bounds
  or `capped` with `ready: true`, an unsorted `navigations` or `first_page_errors`, a bad
  `readiness`, a duplicate canonical key, a `files` entry with a
  bad hash or length, a `served` key not in `bundle.files`, and a missing `bundle`
  are all refused (exit 2). A `/0` raw file without `source.bundle` is refused: the
  goldens regenerate.

The collector never writes into the page: it injects no attribute and no node, and
it keeps node identity outside the page's own objects it can enumerate (a
stashed array behind a symbol key). The collector and the request recorder run in
the page's own JavaScript world: a hostile page can corrupt the evidence they
record (not the egress block). That is a named limit until they run in an isolated
world.

## `artifact-units/0` — what the spec step reads

```json
{
  "schema": "artifact-units/0",
  "source": {"sha256": "<hex>"},
  "render": { "…": "copied from the raw file" },
  "units": [
    {"id": "main/region:orders", "kind": "region", "parent": "main",
     "name": "Orders", "role": "region", "fingerprint": "<hex>",
     "evidence": {"tag": "section", "text": "Orders", "bbox": [0, 80, 1440, 400], "nodes": [3]},
     "...kind-specific fields below": null}
  ],
  "data_unreachable": ["…"],
  "coverage": {
    "visible_nodes": 0, "assigned": 0,
    "rolled_up": {"main/region:orders": 14},
    "unassigned": [{"node": 5, "tag": "div", "text": "…"}],
    "unexplored_controls": [{"control": "main/control:export", "why": "budget"}],
    "renumbered_ties": ["main/control:save~2"],
    "notes": [],
    "complete": true
  }
}
```

Kinds and their fields (every unit has `id`, `kind`, `parent`, `name`, `role`,
`fingerprint`, `evidence`):

| `kind` | extra fields |
| ------ | ------------ |
| `region` (landmark, section, card, dialog, tabpanel, menu) | `item_fields` (names of the repeated fields when siblings repeat) |
| `list` (repeated siblings) | `item_fields`, `count` |
| `table` | `columns` (`[{header, sample}]`), `rows` (count) |
| `chart` | `render` (`svg` or `canvas`), `series`, `axes` (`{x, y}`), `legend`, `opaque` (true for canvas) |
| `control` | `control` (button, link, tab, input, select…), `reveals` (unit ids), `navigates`, `options` |
| `text` | none: data-bearing or visible text that belongs to no richer unit |
| `data` | `key` (JSON path inside `globals`), `type` (`string`, `number`, `boolean` or `null`), `sample`, `source` (`global:<NAME>`), `shown_in` (unit ids whose text carries the value) |

### Choices the schema fixes

- **`main` has the bare id `main`** (nested: `<parent>/main`); every other region is
  `region:<slug>`. At the root no id starts with `/`.
- **A node is decorative** when it has no text, is not interactive, and its role is
  one of empty, `generic`, `none`, `presentation`, `group`, `tablist`, `toolbar`.
- **A structural wrapper rolls up**: a visible node with no text and no
  interactivity, of any role, that has a visible descendant carrying text or
  interaction, rolls up into its nearest semantic ancestor (a `<p>` that only holds
  a link). Only a textless leaf with a role that is not decorative is unassigned,
  and so is a visible node with a non-empty `state_path` that no `reveals` entry
  explains.
- **`visible_nodes = assigned + sum(rolled_up) + len(unassigned)`** always holds.
  Visible descendants of a table, chart, list or control that are not units of their
  own count as `assigned`; a decorative node with no unit ancestor rolls up under
  the key `""`.
- **Chart**: `series` are descendants with role `series` or `graphics-symbol`;
  `legend` is the text of the descendants of a `legend` node; an axis is a node of
  role `axis` whose name starts with `x` or `y` (the whole name is the value, else
  null). **List** `item_fields` is the role-or-tag of each text-bearing descendant of
  the first item, in order; a region's is `[]`.
- **`navigates`** is true only for a control listed `external-link` in `unexplored`.
- **`data` units**: one per JSON path with array indices collapsed
  (`ORDERS[].total`), `sample` the first value, id `data:<slug of the path>` with
  digits dropped, `parent` empty; `shown_in` lists the units whose text, or the text
  of what they cover, contains any value of that path (boundary-safe, numbers
  tolerate thousands separators and trailing zeros). Data ties order by path.
- **`fingerprint`** is sha256 of `role\ntext`, lowercased and whitespace-collapsed,
  `text` being `name` or `own_text`; digits are kept.
- **A revealed unit's parent is the revealing control** (the first reveal in sorted
  order wins; a cycle is cut deterministically). `reveals[].path` is validated, not
  used for parenting.
- **A failed render** is validated for schema, source and render only, and `--check`
  returns 1; `unexplored_controls` lists every unexplored entry as inventory, and only
  `budget`, `depth`, `unreachable`, `unsupported` and any unknown reason block
  `complete`; a control that is no unit
  appears as `node:<i>`.

### Stable ids

An id is `parent_id/kind:slug`, `parent_id` empty at the root. Rules, because an id
must survive a re-pin (the same artifact edited a little) and must never collapse
two different things:

- The slug is built from, in order, the accessible `name`, the nearest heading's
  text, `aria-label`, the first four words of `own_text`, then `role`/`tag`. It is
  folded to ASCII lowercase, runs of other characters become one `-`.
- **Digits stay in the slug for `region`, `control`, `table` and `chart`** (`Q1` and
  `Q2`, `Step 1` and `Step 2` are different things). Digits are dropped from the
  slug of `text` and `data` units only, whose numbers are the mock data that
  changes between pins.
- Two siblings with the same id get `~2`, `~3`…, ordered by position (top, then
  left, from `bbox`) and then by fingerprint, never by DOM traversal order, and every renumbered id is listed in
  `coverage.renumbered_ties` (a note, not a failure).
- `fingerprint` is the sha256 of the normalised `role` and `name`/`own_text`. It
  detects a change between two pins; it is never an identity.
- A unit revealed by a click is a child of the control that revealed it.

### Coverage

`coverage.notes` is always present (`[]` by default) and lists limits the run could
not close, in words. Today one exists: when the page registered a click-like listener
on `document`, `window` or `body`, or when a framework root (a root listening to five
event types or more) listens to `click` (`render.document_click_listeners: true` in the
raw file), the note says its handlers cannot be enumerated, so content they reveal may
be missing. A note does not change `complete`: it is a named, surfaced limit, and a
reader must not treat `complete: true` as proof for such a page.

`coverage.complete` is true only when **all** hold: no visible, interactive or
data-bearing node is unassigned; no control is listed as `unexplored` for a reason
of `budget`, `depth`, `unreachable`, `unsupported` or an unknown reason;
`data_unreachable` is empty. A decorative node (no text, no
role, not interactive) rolls up into its nearest semantic ancestor and is counted
in `rolled_up`, never listed as unassigned.
