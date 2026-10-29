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
| 1 | the render failed (empty `#root`, an uncaught error before first paint, the watchdog fired): no units |
| 2 | usage error or an internal error |
| 4 | a dependency is missing (no `node`, no `playwright`, no Chromium): nothing ran |

A caller never reads "exit 4" as green. `units.py` alone exits 0, 3, 1 or 2 by the
same rules (it never sees code 4).

## `artifact-raw/0` — what the browser saw

```json
{
  "schema": "artifact-raw/0",
  "source": {"sha256": "<hex of the artifact file as read>"},
  "render": {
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
  "unexplored": [{"control": 9, "why": "budget | depth | unreachable | unsupported | external-link | submit | input"}]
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
  click or depth bound was hit; `unreachable` means a replayed click path could not
  find its control or the click failed; `external-link`, `submit` and `input` are
  controls that are inventoried, never activated (`external-link` is a control whose
  activation navigates away from the file: the click may have been tried, the
  navigation is blocked and recorded, and the control keeps `navigates: true`). An unknown reason counts as
  `budget`: it makes coverage incomplete.
- `render` may carry more evidence than the fields above (`dialogs`, `popups`,
  `downloads`, `determinism`, `dom_unchanged`, `artifact_unchanged`, `clicks`): the
  units file copies `render` whole and a reader ignores keys it does not know.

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
