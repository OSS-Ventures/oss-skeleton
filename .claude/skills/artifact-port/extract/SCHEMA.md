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
| 4 | a dependency is missing (no `node`, no `playwright`, no Chromium) or the sandbox could not start: nothing ran |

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
  "unexplored": [{"control": 9, "why": "budget | deadline | sampled | sampled-span | depth | unreachable | unsupported | external-link | submit | input"}]
}
```

- `nodes` is flat. `i` is unique across **all** explored states; `parent` is the
  `i` of the DOM parent, `null` for the root. `role` and `name` come from
  Chromium's accessibility tree (CDP `Accessibility.getFullAXTree`), joined to each
  element by identity and never by position, never a hand-written algorithm. `own_text`
  is the node's direct text (whitespace-collapsed, at most 200 characters).
  `bbox` is `[x, y, width, height]` in CSS pixels at the render viewport; it is
  optional (the recorded goldens omit it because it differs between platforms): a tie
  is always ordered by document order (`i`), never by position; when `bbox` is absent,
  `evidence.bbox` is null.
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
  `--max-clicks` bound was hit, `depth` the depth bound; `sampled` and `sampled-span` are named in § Control classes; `deadline` means the wall-clock
  soft deadline (75% of `--timeout`) skipped the control and the render carries
  `deadline_cut: true`; `unreachable` means a replayed click path could not
  find its control or the click failed; `external-link`, `submit` and `input` are
  controls that are inventoried, never activated (`external-link` is a control whose
  activation navigates away from the file: the click may have been tried, the
  navigation is blocked and recorded, and the control keeps `navigates: true`). An unknown reason counts as
  `budget`: it makes coverage incomplete.
- **Control classes.** The controls of a state are grouped, in document order, by what a control
  is apart from where it is: its tag, role and name, the text of its whole rendered subtree and
  its state, and the tag and role (not the text) of its nearest four ancestors. The role `generic` is read as no role there, in the
  alignment of a state with the one it was reached from and in the state hash: Chromium flips a scrollable
  wrapper between `generic` and none when a side panel opens, which must not rename its subtree. The first control of a class is clicked; its twins are listed
  `sampled` and do not block `complete` once that click succeeded; when any twin was sampled, one
  coverage note says that where the result is complete it is **complete only up to sampling**:
  controls of one class (same text, name and state) were not all clicked, only sampled, and
  same-text controls with different effects are not told apart (the limit is named, not closed). If the first click failed,
  the twins carry the same failure (they block, unless it is an inventory reason); if the first
  was cut by `--max-clicks`, the deadline or the depth, the twins carry that cut. A `sampled`
  entry for a control that was clicked in another state is dropped; a `budget` entry never is, so a
  run that hit `--max-clicks` always shows it (and is never complete). A candidate under a
  framework root is, where React's `__reactProps$*` is present on elements, a node whose props
  hold a click-type handler (read through the property descriptor, never called); otherwise a
  node that looks clickable, and only the topmost of a run of pointer-cursor elements. Whether a
  click changed the page is decided against a **no-click replay** of the same path: the page just
  before the click, not the state recorded earlier. That replay is taken before the click's own
  settle, so a page that changes by itself *during* that settle (a ticker) is still read as the
  click's doing: a control that does nothing can hide behind it. A control with neither name nor
  subtree text is its own class, never sampled. **Limit:** sampling collapses controls whose rendered text,
  name and state are identical (a constant "Voir"; for an element left out under an owner, the
  names of its data-*, aria-*, class and role attributes too), with ONE text-blind exception: the texts
  under a native `button` or `a[href]` (below, reason `sampled-span`); other rows whose data text differs are separate controls, spend the click
  budget and can end in `budget` (exit 3), never in a false complete. A Design-like list of 30 rows
  with an icon, a name and a meta line under a framework root spends the default budget (the
  `budget` rows say which controls were left): at `--click-depth 1` it takes 208 clicks and is
  complete; at the default depth every delegated control is clicked again in each of the 30
  reached states, and 600 clicks were measured not to be enough (`fixtures/nested-card-rows.html`, thirty
  nested cards, spends the whole default budget of 150: `collect.test.sh`, probe nested-card-rows). No presumption that two controls
  are alike is made without evidence; raise `--max-clicks`, or lower `--click-depth`. Twins are sampled only
  once a click of their class changed the page: while the clicks so far did nothing (a row already
  open) the next twin is clicked, within the ordinary budget. A twin's own listener container
  takes the outcome of a click that changed the page. A native control (checkbox, radio, link,
  tab, `aria-expanded`) under a framework handler keeps its own kind and is clicked in every
  state. An element left out as a candidate under a
  chosen one (the topmost of a run of pointer elements, or a React parent handler) is clicked
  like any delegated control and is judged by its own click. Its class is keyed by the
  owner's shape (not the owner's text) and by what the element itself shows and carries (tag path
  below the owner, name, subtree text, state, attribute names); an element with neither a name nor
  text is never a twin. **Text inside a native `button` or `a[href]`**: once the click of one such
  element (a span under the owner) reached exactly the state its owner's click reached **in the same
  state, and that owner click changed the page** (two no-op clicks prove nothing), the later ones at the
  same owner shape, tag path and attribute names are listed `sampled-span`, whatever text they show (cell
  values differ), and one coverage note says so (`text-blind sampling`). Owners that are not a button or
  a link (a list or row with a handler that reads `e.target`) are untouched. **Limit:** a button whose
  handler dispatches on which inner span was hit is not seen; the result is complete only up to that
  sampling. A `sampled-span` control is as covered as a tried twin for the depth rows of the states reached
  from it (it carries no `depth` row there); a span never sampled keeps its own. A control with its own click listener is never sampled (each twin is clicked); React's
  no-op `onclick` (its runtime sets one on every element whose props carry onClick) is no such listener:
  an element is a click listener of its own only for a real `click` listener, or an `onclick` on an
  element whose React props hold no click handler. **Limit:** a page that sets its own `el.onclick` on an
  element that also carries React onClick props is read as a React control and sampled. Such a control
  is excused from `unsupported` only on its own evidence: some click of that very control, in
  some state, changed the page. **Limit of the depth:** `--click-depth 1` can never include an
  effect that needs two clicks (a mode switched by one control that changes what another does): such
  a run can be complete without it, and the default depth of 2 has the same limit one click later.
  A delegated control is clicked again in each state it is seen in (a mode
  toggled by another click changes what it does); a class's outcome is never carried from one state
  to another as inventory. It becomes a `control` unit only when its click reached a state its owner's click
  did not. It is listed
  `unsupported` only on the rules that apply to every control: a clicked listener-bearing control
  is unsupported when no click of its own class (same key, never another) changed the page in any
  state, unless a document or root listener exempts it; never by its owner's outcome.
- **`render.runtime_globals`** (optional, sorted strings): the names that a runtime file left on
  the window. `bundle.json` may carry `"runtime": ["<listed path>", ...]`; a capturing `load`
  listener on the document, which only observes, attributes to such a script the window names
  that appeared since the previous script load, and only when both hold, otherwise the names stay
  data: the document holds no inline script (no script without a `src`) at that load, and the
  runtime file's own served bytes define the name: a write on the global object (`window`,
  `globalThis`, `self`, or the parameter or `this` of a wrapper called with the global object),
  or a `var|let|const|function|class` declaration at the top level of the file (read by the
  collector's own lexer, which skips regex literals and template expressions). For the writes,
  comments and the contents of strings, templates and regex literals are blanked first; a `/`
  that could be a regex or a division (after `)` closing an `if`, `while`, `for` or `with` head,
  or after `}`) makes the whole file ambiguous and nothing is attributed. A bare read
  (`window.DATA || null`), a property write on another object (`node.data = 1`) or a bracket form
  (`globalThis["React"] = ...`, `defineProperty`) never counts: those names stay data. The real
  UMD form of React 18 (`(function(c,x){...})(this,function(c){...})`, `(c=c||self,x(c.React={}))`)
  is recognised. This does not prove that nothing else
  ran in between (a task or handler can publish data meanwhile); the bytes check is what keeps
  such names data. Named
  limit: a script that ran and removed itself is not seen. They are not read as data and not in
  `data_unreachable`.
- **The page clock is frozen.** It starts at a fixed instant, is paused, and advances only by the
  counted steps of the settle (16 ms per round) and of the frame waits (34 ms), never with the
  machine's speed, so two runs read the same time. Limit: only the page's JavaScript clock is
  frozen; CSS animations and transitions, `document.fonts` status and request lifetimes run on
  real time and can change a settle's round count (the same page gave 53, 47 and 51 rounds). A
  page that busy-waits on `Date` or `performance.now()` at load never ends under the paused
  clock: the load times out (`--load-timeout`, default 30 s, at most 2147483647 ms) and the render fails with a reason
  naming the page clock. `Date` is exact, and so are differences of
  `performance.now()`; its absolute value at page start was seen to differ by 1 ms between two runs.
- **`render.deadline_cut`** (optional boolean, `true` only when the soft deadline cut the
  click exploration; refused when not a boolean). The default watchdog `--timeout` is 600 s
  (`artifact-extract --timeout <seconds>` passes it to the collector), so `--max-clicks`
  (150) normally binds first and the deadline is only an emergency stop. A deadline-cut run
  is **not reproducible**: which controls were clicked depends on machine speed, so its
  units must not be used for a spec. `units.py` adds a coverage note and never calls it
  complete (exit 3).
- **`render.sandbox`** (optional, `false` only when the run used `--no-sandbox`, a flag of
  `collect.mjs` and `artifact-extract`). By default Chromium launches with its sandbox
  (`chromiumSandbox: true`; Playwright otherwise adds `--no-sandbox`) and a host that
  cannot start it fails the launch (exit 4) instead of falling back. The sandbox covers
  the renderer (and, on macOS, the GPU process) and nothing else:
  the network service (both platforms), the video capture service (both) and, on Linux,
  the audio service and the GPU process run unsandboxed (SKILL.md § The extractor's own
  boundary lists every process and its measured state, and why the extractor does not pass
  `--gpu-sandbox-failures-fatal`). On Linux, page-reachable WebGL therefore reaches an
  unsandboxed GPU process, a named residual (measured on linux/arm64 under Docker Desktop
  only). The extractor checks no process state after launch: a Linux host without
  seccomp-BPF but with user namespaces would run green with processes the host cannot sandbox left unsandboxed (not measured for the
  renderer), a named residual. The opt-out runs and blocks nothing; the key is its trace. A run without it has no key.
- **`render.webgl_unavailable`** (optional, `true` only; refused otherwise). Set when a page
  asked `getContext` for `webgl`, `webgl2` or `experimental-webgl` (top frame, `canvas` or
  `OffscreenCanvas`) and got `null`, on any page the run explored. A page may then build a
  fallback DOM that differs from the one a user sees. `units.py` adds a coverage note and
  never calls the result complete (exit 3): rerun on a host with WebGL or with
  `--no-sandbox`, on the human's answer. A page that never asked
  for WebGL has no key.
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
- `render.mode` is `render` (JavaScript on, the default) or `template` (`artifact-extract --template`):
  see § Template mode below.
- `render.ready` is `true` only when no settle capped, every explored page (the first page
  and each page after every click's settle) was checked, and none showed what an unfinished
  runtime leaves behind, counted by a read-only walk of the document and its open shadow
  roots (script, style, template and noscript skipped, visible or not): **holes**, `{{...}}`
  placeholders in an element's text (its text nodes joined) or attribute values, and **unresolved** elements, `sc-if`,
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
- **Template mode** (`--template`): JavaScript is off in the context (no page script, no clock, no
  settle: the markup as served, loaded once), nothing is clicked, `reveals` and `unexplored` are `[]` (a
  visible control is not listed: nothing was exercised), `scripts`, `globals` and `data_unreachable`
  are empty, and `render.ready` is `"unknown"`. `render.determinism` says so: no clock is installed and `random_seed` is `null`
  (no page script runs). It is for a Design canvas whose raw markup holds every
  `sc-if` branch and `{{...}}` holes. Every custom element (a tag with a `-`: `sc-if`, `dc-import`, `x-board`, defined or not)
  keeps its attributes in the node's optional `attrs` object (`{name: value}`, strings, untruncated).
  A node's optional `holes` is the list of `{{expr}}` expressions (the text between the braces, trimmed)
  found, in this order, in its untruncated own text (its text nodes joined: `Hello {{<!---->who}}` is one hole), in its `value`, `alt`, `title`, `placeholder` and
  `aria-label` attributes and, on an `sc-if`, in every attribute (its condition, each read once, a `title` included): data, never evaluated;
  **a hole ends at the first `}}`** (`{{a {{b}} c}}` is the one hole `a {{b`, `{{{x}}}` the one hole `{x`);
  a hole in any other attribute (`href`, `src`, `class`, `data-*`, a `dc-import`'s `init-*`) is on no node and is
  counted only by `render.readiness.holes`;
  `own_text` stays cut at 200 characters, a hole beyond the cut is still in `holes`. Both fields exist
  in `render` mode too, whenever the page shows them. A `dc-import` is not resolved: only the entry is
  inventoried. An empty template is still a failed render (exit 1).
- `rawcheck.py` fails closed: an unknown `mode` or `ready`, a template raw file with `ready: true`, `ready: true` with a node that carries
  a hole (the node holes and `render.readiness.holes` read one grammar), a `holes` that is not a
  list of strings, an `attrs` that is not an object of strings, `settle` out of bounds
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
| `branch` (template mode: an `sc-if`) | `condition` (`{tag, attrs}`: the element's attributes as read, a hole in one stays as written) |
| `text` | none: data-bearing or visible text that belongs to no richer unit |
| `data` | `key` (JSON path inside `globals`), `type` (`string`, `number`, `boolean` or `null`), `sample`, `source` (`global:<NAME>`), `shown_in` (unit ids whose text carries the value) |

A unit whose node, a node it covers or a node counted against it (rolled up, hidden or unassigned, with no unit of its
own) carries holes also has `holes` (the expressions, in node order); it is absent otherwise. A `table`'s `columns`, `control`'s `options`, a
`chart`'s `series`, `legend` and `axes` and a `list`'s `item_fields` are data as read: a hole in them stays as written;
only `name` and the id are free of holes.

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

### Template mode

`render.mode: "template"` raw files become units like any other, with these differences. **It is never
complete** (exit 3): one `coverage.notes` entry says the page was not rendered by its runtime, and it
replaces the `ready: "unknown"` note. Each `sc-if` is a `branch` unit whose children are the units
inside it, nested branches being child branches; **every `sc-if` is a branch whatever its own box** (a
`display: contents` one, one with only out-of-flow children or an empty inline has no width and height, and the
page was not rendered, so a box says nothing about the branch); **everything inside a branch is shown
whatever its visibility** (CSS such as `sc-if:not(:defined){display:none}` hides the content of every `sc-if` with JavaScript
off, `hidden` and `aria-hidden` do too: counting it cannot drop content), while a hidden node outside any branch stays
out (the collector's empty-render check counts them the same way, so a canvas whose content is only in hidden branches is read, not refused, in template mode only). **Hidden content outside every branch is counted in a note**: the number of hidden nodes with text, a name or a control and no `sc-if` above them (`:not(:defined){display:none}` hides undefined custom elements, the usual cause); they are on no unit. The options of a shown control (a unit reads them) and an `input type=hidden` are not counted; hidden text under a shown button or link (`<button>Inbox <x-badge>3 new</x-badge></button>`) is counted. **Known limit**: a hidden element carrying only `alt`, `aria-label` or `title` (a hidden `<img alt="Revenue chart">`) is in no count, the raw file keeps those attributes for custom elements only, and an `aria-hidden` decorative node (an icon-font ligature, in a control or not) is counted like any hidden text, and a hidden element whose content is only attributes (`<x-kpi label="Revenue">`) is in no count. An `sc-if` with `role="button"` or a `tabindex` is a branch, not a control: its condition is kept. Its slug is its
condition (the `test` attribute) then the init-* values in force, sorted by attribute name (the name, the accessible name or, when the `sc-if` is hidden and has none, its own `aria-label` then `title`, or with `role="button"` its text, is only the fallback when those give nothing, so a retitle never renames the branch). **Two exceptions, where the name leads** (then the init-* values): **a condition that carries a hole** (its text is removed from the slug: `test="{{isOpen}}"` and `test="{{isClosed}}"` under one init-* stay apart when each has a title; a lone `{{` is no hole and follows the ordinary rule), and **sibling branches with the same condition and init-* values** (`<sc-if test="isAdmin" title="Admin tools">` and `title="Admin footer"` are `admin-tools` and `admin-footer`, so a retitle of either renames it). `<sc-if test="{{solo}}" title="Solo title">` with no init-* is therefore renamed by a retitle. **Known limit**: two untitled branches whose conditions are all hole under one init-* still tie as `~2`; a pair of titled branches whose conditions differ only by punctuation that the slug folds (`isOpen` and `!isOpen`) (siblings included: `isOpen` / `!isOpen` is the commonest pair) tie too (`~2`, listed in `renumbered_ties`). Adding a twin renames the existing branch to its title. The union of the init-*
attributes along the whole chain of ancestors, the nearest value winning per key (`<x-app init-salle="S"><x-board
init-board="q"><sc-if test="v">` is `branch:v-q-s`), the walk stopping at a branch above it whose own id already carries
what it read. Nothing else is in the slug (not `class`, `style` or `id`: a restyle renames neither the branch nor what is under
it; the fingerprint still moves). Two boards that differ only in an init-* of any wrapper get two ids, not a `~2`, whatever the title of their branch. Text units
that are in no branch and share a label tie by document order like any other text, whatever the init-* above them. Its
`fingerprint` is the sha256 of the entry, the same union of init-* attributes and the condition (every attribute of the
`sc-if`): it detects a change between two pins and, like every fingerprint,
is never an identity. **A hole is never a label or a slug**: `{{...}}` (a hole ends at the first `}}`; on a node that carries holes a
trailing unterminated `{{...`, own text being cut at 200, runs to the end, while a lone `{{` on a node with no hole is plain
text, in `render` mode too: `Type {{ to open a variable` keeps its name and its id; a stray `}}` or extra `}` right after a
hole goes with it) is removed from every name and slug source. **Known limit**: the fragments of a hole split across
elements (`<span>{{left</span><span>right}}</span>`, `<b>{{</b>who<b>}}</b>`) are on no node as a hole and can
still become a label (`right}}`, `}}`); a text with an orphan `{{` or `}}` is never rewritten, because plain text
may hold one. A `name` is the first source (accessible name,
text, heading) that is not only a hole; when every source is only a hole the name is empty and the slug is the
role or tag. `coverage.holes` (template mode only) is the number of hole expressions over every node; when the
units' holes add up to less, a note says how many belong to no unit (nodes with no unit above them). **Every `sc-if`
with no child node and no text of its own gets a note naming its condition**; **every other `sc-if` just before a `table`** (its next element sibling,
other `sc-if` skipped: where the parser puts one it moved, even when it kept some content) gets a separate note saying so, which an `sc-if` authored
there gets too: the HTML parser moves or drops what the
markup holds in some contexts (an `sc-if` inside a `table`, `tbody` or `tr` is moved out in front of the table, a `template`
or a `noscript` is not walked), template mode reads the parsed page, not the markup, so the content may be missing and
may stand outside the branch as always shown. **Known limits** of those notes, pinned by the extractor's tests and not widened (it would multiply the
before-table notes): a moved `sc-if` followed by another element the parser also moved (`<sc-if>…</sc-if><dc-import>` in a `tbody`), and an `sc-if` closed
early by a block in a `p` (`<p><sc-if>text<div>…</div></sc-if></p>`), get no note; anything the HTML parser moves or closes is in this class, and the fix is
to compare against the served markup, not planned until a real artifact shows one (issue #288, closed).
**Also known, not planned** (no issue; reopen one if a real canvas shows it): an `input type=hidden` inside a branch becomes noise units; the condition attribute `test` was never checked
against a real canvas; `coverage.holes` can be below `render.readiness.holes` for holes in `<title>` or directly in a shadow root, with no note; an `sc-if` inside a `<template>` leaves no trace.
Each `dc-import` left in the raw file adds one note, `dc-import not resolved without JavaScript, only the
entry is inventoried: ` followed by its `name` and `init-*` attributes (other attributes are left out), each
value quoted as JSON. The template note says which holes are inventoried (text, `value`, `alt`, `title`,
`placeholder`, `aria-label`, an `sc-if`'s attributes) and that the others are only in `render.readiness.holes`.

In `render` mode a node that carries a hole blocks `complete` with a note: the runtime did not fill it, whatever
`render.ready` says (it cannot be `true` then). A page with no hole stays complete.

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
- Two siblings with the same id get `~2`, `~3`…, ordered by document order
  (the node index `i`: the first state's nodes in document order, later-revealed nodes after, in the
  order the exploration found them), never by position on the page, and every renumbered id is listed in
  `coverage.renumbered_ties` (a note, not a failure).
- `fingerprint` is the sha256 of the normalised `role` and `name`/`own_text` (a template branch's: § Template mode).
  It detects a change between two pins; it is never an identity.
- A unit revealed by a click is a child of the control that revealed it.

### Coverage

`coverage.notes` is always present (`[]` by default) and lists limits the run could
not close, in words. Each note is defined where its evidence is, and `units.py` writes
them (`render_notes`, `build_coverage`): the click-listener note below, `render.ready`
`"unknown"`, a capped settle, `deadline_cut`, `webgl_unavailable`, unserved paths (§ the bundle seam), sampled and text-blind sampled (`sampled-span`)
controls (§ Control classes). When the page registered a click-like listener on `document`,
`window` or `body`, or when a framework root (a root listening to five event types or more)
listens to `click` (`render.document_click_listeners: true` in the raw file), the note says its
handlers cannot be enumerated, so content they reveal may be missing. A note does not change
`complete`, except where its own definition says it blocks it: it is a named, surfaced limit,
and a reader must not treat `complete: true` as proof for such a page.

`coverage.complete` is true only when **all** hold: no visible, interactive or
data-bearing node is unassigned; no control is listed as `unexplored` for a reason
of `budget`, `deadline`, `depth`, `unreachable`, `unsupported` or an unknown reason (`sampled`, `sampled-span` and the
inventory reasons do not block);
`data_unreachable` is empty. A decorative node (no text, no
role, not interactive) rolls up into its nearest semantic ancestor and is counted
in `rolled_up`, never listed as unassigned.
