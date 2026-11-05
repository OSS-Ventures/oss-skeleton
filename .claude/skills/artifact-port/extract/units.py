#!/usr/bin/env python3
"""units.py: artifact-raw/0 -> artifact-units/0. The contract is SCHEMA.md.

usage: python3 -I units.py <raw.json> --out units.json
       python3 -I units.py --check <raw.json>

Exit codes: 0 complete, 3 incomplete (units written), 1 the render failed (nothing
written), 2 usage error or invalid input. Output is canonical JSON, so a re-run is
byte-identical. Standard library only.
"""
import argparse
import json
import os
import re
import sys

sys.dont_write_bytecode = True  # no __pycache__ next to the skill
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))  # -I drops the script dir
from rawcheck import RawError, check_body, check_head  # noqa: E402
from unitparts import (BRANCH_TAG, CONDITION_ATTR, branch_fingerprint, chart_extra, condition_of,  # noqa: E402
                       control_extra, data_units, fingerprint, fold, init_attrs, list_extra,
                       number_ties, strip_holes, table_extra)

UNITS_SCHEMA = "artifact-units/0"
EXIT_OK, EXIT_FAILED, EXIT_USAGE, EXIT_INCOMPLETE = 0, 1, 2, 3
# Any other reason (budget, deadline, depth, unreachable, one not yet known) blocks `complete`.
DOCUMENT_LISTENER_NOTE = ("document- or root-level click listener: its handlers cannot be enumerated, "
                          "so content they reveal may be missing")
DEADLINE_NOTE = ("the click exploration was cut by the wall-clock deadline: the result depends on "
                 "machine speed and is not reproducible")
SANDBOX_NOTE = ("Chromium ran without its sandbox (--no-sandbox): a renderer exploit would have run as the user, "
                "so the egress controls of this run are not a boundary against a hostile page")
WEBGL_NOTE = ("a page asked for WebGL and got none; it may have rendered a fallback: "
              "rerun on a host with WebGL or with --no-sandbox on the human's answer")
SAMPLED_NOTE = ("sampling: where the result is complete, it is complete only up to sampling: controls of one class "
                "(same text, name and state) were not all clicked, only sampled; same-text controls with different "
                "effects are not told apart")
SPAN_NOTE = ("text-blind sampling: texts inside a native button or link were sampled once one of them reached what its owner's "
             "click reached, whatever they show; a button whose handler dispatches on which inner span was hit is not seen")
CAPPED_NOTE = "the page never stabilised before the settle deadline: captured as it stood"
UNKNOWN_READY_NOTE = ('render.ready is "unknown": no positive check for a known runtime passed, '
                      "so the page may not have been rendered by its runtime")
TEMPLATE_NOTE = ("template mode: JavaScript was off and nothing was clicked, so the page was not rendered by its "
                 "runtime; every sc-if of the markup is a branch unit and the holes of a text, of a value, alt, title, "
                 "placeholder or aria-label attribute and of an sc-if attribute are inventoried, none is resolved; a hole "
                 "in any other attribute (href, src, class, data-*, a dc-import's init-*) is on no node: "
                 "render.readiness.holes in the raw file counts every attribute")
RENDER_HOLES_NOTE = ("%d template hole(s) `{{...}}` stand in the rendered page: its runtime did not fill them, "
                     "so the page may not be fully rendered")
UNOWNED_HOLES_NOTE = ("%d of the %d holes are on nodes that no unit owns or covers (no unit is above them): "
                      "they are in coverage.holes only")
IMPORT_NOTE = "dc-import not resolved without JavaScript, only the entry is inventoried"
EMPTY_BRANCH_NOTE = ("template branch with no content in the page the browser parsed: the HTML parser may have moved or "
                     "dropped what the markup holds inside it (an sc-if in a table context, a template or a noscript "
                     "element), so its content may be missing and may stand outside the branch as always shown")
BEFORE_TABLE_NOTE = ("template branch just before a table: the HTML parser may have moved it out of the table that follows "
                     "(its rows can then stand in the table as always shown); an sc-if written just before a table gets "
                     "this note too")
HIDDEN_OUTSIDE_NOTE = ("%d node(s) with text, a name or a control are hidden and outside any branch, so they are on no unit: "
                       "CSS such as `:not(:defined){display:none}` hides undefined custom elements while JavaScript is "
                       "off, the usual cause")
UNREADABLE_ROLE = "shadow-host-unreadable"
# `sampled-span`: a text under a native button or link, skipped once another reached its owner's state, whatever it shows.
# `sampled`: a twin of a control that was clicked and succeeded (an equivalence class).
INVENTORY_WHY = {"external-link", "submit", "input", "sampled", "sampled-span"}

TABLE_ROLES = {"table", "grid", "treegrid"}
CHART_TAGS, CHART_ROLES = {"svg", "canvas"}, {"chart", "graphics-document"}
REGION_ROLES = {"main", "region", "navigation", "banner", "contentinfo", "complementary",
                "form", "dialog", "tabpanel", "menu", "article", "search", "alertdialog"}
REGION_TAGS = {"main", "section", "article", "aside", "nav", "header", "footer", "dialog", "form"}
DECORATIVE_ROLES = {"", "generic", "none", "presentation", "group", "tablist", "toolbar"}
CONTAINERS = {"table", "chart", "list", "control"}
HEADING_KINDS = {"region", "table", "chart", "list"}
# main is the one landmark whose id is the bare word (SCHEMA.md example: main/region:orders).
BARE_ID_ROLE = "main"


class Model:
    """Indexed view of the raw nodes. Every iteration is in sorted `i` order."""

    def __init__(self, raw):
        self.raw = raw
        self.template = raw["render"].get("mode") == "template"
        self.nodes = {n["i"]: n for n in raw["nodes"]}
        self.children = {}
        for i in sorted(self.nodes):
            self.children.setdefault(self.nodes[i]["parent"], []).append(i)
        # Template mode: every sc-if is a branch, and everything inside one is shown, whatever its box or its
        # visibility. The page was not rendered, so a box says nothing about whether a branch or its content exists
        # in the markup: a branch left out would put its content under the parent and its condition nowhere, and
        # content hidden by CSS (`sc-if:not(:defined){display:none}`, which is the state of every sc-if with
        # JavaScript off, `hidden`, `aria-hidden`) would be on no unit and in no note. Counting it cannot drop content.
        # Mirrored in collect.mjs: `inBranch` and `failureReason` (the empty-render gate counts the same nodes).
        self.shown = {i for i in self.nodes if self.nodes[i]["visible"] or (self.template and self.in_branch(i))}
        self.visible = sorted(self.shown)
        self.revealed_by = {}
        # Content visible at load is never re-parented; the shortest click path wins.
        for r in sorted(raw["reveals"], key=lambda r: (len(r["path"]), r["control"], r["path"])):
            for i in r["revealed"]:
                if self.nodes[i]["state_path"]:
                    self.revealed_by.setdefault(i, r["control"])

    def in_branch(self, i):
        """The node is an sc-if or is below one."""
        return any(self.nodes[j]["tag"].lower() == BRANCH_TAG for j in (i, *self.ancestors(i)))

    def pos(self, i):
        """Sort key: top then left from bbox, else document order (`i`)."""
        box = self.nodes[i].get("bbox")
        return (box[1], box[0], i) if box else (i, 0, i)

    def left(self, i):
        box = self.nodes[i].get("bbox")
        return box[0] if box else i

    def parent(self, i):
        return self.nodes[i]["parent"]

    def ancestors(self, i):
        cur = self.parent(i)
        while cur is not None:
            yield cur
            cur = self.parent(cur)

    def descendants(self, i, only_visible=True):
        out, stack = [], list(self.children.get(i, []))
        while stack:
            cur = stack.pop()
            if not only_visible or cur in self.shown:
                out.append(cur)
            stack.extend(self.children.get(cur, []))
        return sorted(out, key=self.pos)

    def text_node(self, i):
        """The node whose text is i's text: i itself, or for an interactive node with none the first
        descendant that has some."""
        n = self.nodes[i]
        if n["own_text"] or n["name"] or not n["interactive"]:
            return i
        return next((d for d in self.descendants(i) if self.nodes[d]["own_text"]), i)

    def text(self, i):
        n = self.nodes[self.text_node(i)]
        return n["own_text"] or n["name"]

    def heading_node(self, i):
        for d in self.descendants(i):
            n = self.nodes[d]
            if (n["role"] == "heading" or re.fullmatch(r"h[1-6]", n["tag"])) and self.text(d):
                return d
        return None

    def heading(self, i):
        d = self.heading_node(i)
        return self.text(d) if d is not None else ""

    def carries_holes(self, i):
        return bool(self.nodes[i].get("holes"))


def classify(n, template=False):
    tag, role = n["tag"].lower(), n["role"].lower()
    if template and tag == BRANCH_TAG:
        return "branch"  # before the control test: an sc-if with role="button" is still a condition
    if n["interactive"]:
        return "control"  # whatever its role or tag: a clicked li, a card, a custom switch
    if tag == "table" or role in TABLE_ROLES:
        return "table"
    if tag in CHART_TAGS or role in CHART_ROLES:
        return "chart"
    if tag in ("ul", "ol") or role == "list":
        return "list"
    if role in REGION_ROLES or tag in REGION_TAGS:
        return "region"
    return None


def is_decorative(n):
    return not n["own_text"] and not n["interactive"] and n["role"].lower() in DECORATIVE_ROLES


def nearest_owner(m, kinds, i):
    return next((a for a in m.ancestors(i) if a in kinds), None)


def has_content_below(m, i):
    return any(m.nodes[d]["own_text"] or m.nodes[d]["interactive"] for d in m.descendants(i))


def assign(m):
    """Decide, per visible node: owns a unit, is covered, is rolled up or is unassigned."""
    kinds, unassigned, covered, rolled = {}, [], {}, {}
    for i in m.visible:
        if m.nodes[i]["role"] == UNREADABLE_ROLE:
            unassigned.append(i)  # a shadow root the collector could not read
        elif m.nodes[i]["state_path"] and i not in m.revealed_by:
            unassigned.append(i)  # first seen after a click that no reveals entry explains
        elif classify(m.nodes[i], m.template):
            kinds[i] = classify(m.nodes[i], m.template)
    semantic = dict(kinds)
    for i in m.visible:
        if i in kinds or i in unassigned:
            continue
        n, owner = m.nodes[i], nearest_owner(m, semantic, i)
        if is_decorative(n):
            rolled[owner] = rolled.get(owner, 0) + 1
        elif owner is not None and semantic[owner] in CONTAINERS:
            covered[i] = owner
        elif n["own_text"]:
            kinds[i] = "text"
        elif not n["interactive"] and has_content_below(m, i):
            rolled[owner] = rolled.get(owner, 0) + 1  # a structural wrapper
        else:
            unassigned.append(i)
    return kinds, covered, rolled, sorted(unassigned)


def slug_for(m, i, kind):
    n, keep = m.nodes[i], kind != "text"
    def cut(text, node):
        return strip_holes(text, m.carries_holes(node))

    # A branch is named by its condition and init-* values first: a title, an aria-label or a role=button text
    # would rename it on a retitle and tie two boards that differ only in an init-*. The name is the fallback, except
    # for a condition that carries a hole: its text is gone from the slug, so two such branches under the same
    # init-* would tie; their name, then the init-* values, tells them apart.
    name = cut(n["name"], i)
    cands = []
    if kind == "branch":
        # A hidden sc-if has no accessibility name (JavaScript off, `sc-if:not(:defined){display:none}`): its own
        # aria-label, then title (the accessible-name order), are always in the raw.
        attrs = n.get("attrs", {})
        name = name or next((c for c in (cut(attrs.get(a, ""), i) for a in ("aria-label", "title")) if c), "")
        test, inits = branch_identity(m, i)
        ident = " ".join(cut(v, i) for v in (*test, *inits))
        by_name = " ".join([name, *(cut(v, i) for v in inits)]) if name else ""
        # The name leads when the condition's text is gone from the slug (a hole in it; a lone `{{` is no hole and
        # is kept) or when a sibling branch has the same identity: otherwise the two would tie.
        holed = any(" ".join(cut(t, i).split()) != " ".join(t.split()) for t in test)
        twin = any(j != i and m.nodes[j]["tag"].lower() == BRANCH_TAG and branch_identity(m, j) == branch_identity(m, i)
                   for j in m.children.get(m.parent(i), []))
        cands = [by_name, ident] if holed or twin else [ident]
    cands.append(name)
    if kind in HEADING_KINDS:
        h = m.heading_node(i)
        cands.append(cut(m.heading(i), h) if h is not None else "")
    cands += [" ".join(cut(m.text(i), m.text_node(i)).split()[:4]), n["role"], n["tag"]]
    return next((s for s in (fold(c, keep) for c in cands) if s), kind)


def branch_identity(m, i):
    """What a branch's slug says: (its condition (`test`) as a list of 0 or 1, the init-* values in force sorted by name).
    Never its class, style or id: a restyle must not rename the branch and every id under it."""
    test = m.nodes[i].get("attrs", {}).get(CONDITION_ATTR)
    return ([test] if test is not None else []), [v for _, v in sorted(init_attrs(m, i, below_branch=True).items())]


def parent_unit(m, owners, i):
    """(unit node above i, control that revealed it or None)."""
    x = i
    while True:
        c = m.revealed_by.get(x)
        same = m.parent(x) is not None and m.revealed_by.get(m.parent(x)) == c
        if c is not None and c != x and owners.get(c) == "control" and not same \
                and x not in m.ancestors(c):
            return c, c
        x = m.parent(x)
        if x is None:
            return None, None
        if x in owners:
            return x, None


def unit_depths(owners, parents):
    """Depth of every unit in the parent graph; a reveal cycle is cut where it closes."""
    depth = {}
    for start in sorted(owners):
        path, cur = [], start
        while cur is not None and cur not in depth:
            if cur in path:
                parents[path[-1]] = None
                cur = None
                break
            path.append(cur)
            cur = parents[cur]
        level = -1 if cur is None else depth[cur]
        for node in reversed(path):
            level += 1
            depth[node] = level
    return depth


def base_id(parent_id, kind, role, slug):
    head = BARE_ID_ROLE if (kind == "region" and role == BARE_ID_ROLE) else f"{kind}:{slug}"
    return f"{parent_id}/{head}" if parent_id else head


def build_ids(m, owners, parents, depth):
    ids, ties = {}, []
    for level in sorted(set(depth.values())):
        groups = {}
        for i in sorted(o for o in owners if depth[o] == level):
            n, kind = m.nodes[i], owners[i]
            pid = ids[parents[i]] if parents[i] is not None else ""
            base = base_id(pid, kind, n["role"].lower(), slug_for(m, i, kind))
            # Equal ids are numbered in document order (the node index), not by position.
            groups.setdefault(base, []).append(((i,), i))
        got, more = number_ties(groups)
        ids.update(got)
        ties += more
    return ids, ties


def attach(m, owners):
    parents, via = {}, {}
    for i in sorted(owners):
        parents[i], via[i] = parent_unit(m, owners, i)
    return parents, via


def match_texts(m, owners, covered, ids):
    """Text each unit can show, for data units' shown_in: its own, plus what it covers."""
    texts = {ids[i]: f"{m.nodes[i]['own_text']} {m.nodes[i]['name']}" for i in owners}
    for node, owner in covered.items():
        texts[ids[owner]] += " " + m.nodes[node]["own_text"]
    return texts


def kind_fields(m, i, kind, uid, revealed, navigating):
    if kind == "table":
        return table_extra(m, i)
    if kind == "chart":
        return chart_extra(m, i)
    if kind == "list":
        return list_extra(m, i)
    if kind == "control":
        return control_extra(m, i, revealed.get(uid, []), i in navigating)
    if kind == "branch":
        return {"condition": condition_of(m.nodes[i])}
    return {"item_fields": []} if kind == "region" else {}


def holes_by_owner(m, owners, covered):
    """The holes of each unit's node, of the nodes it covers and of the nodes rolled up or left out under it
    (a decorative div with a title, a hidden input's value), in node order: the owner is the unit the node
    is counted against, else the nearest unit above it. A node with no unit above it has none."""
    found = {i: [] for i in owners}
    for i in sorted(m.nodes):
        holes = m.nodes[i].get("holes", [])
        owner = i if i in owners else covered.get(i)
        if owner is None and holes:
            owner = next((a for a in m.ancestors(i) if a in owners), None)
        if owner is not None:
            found[owner] += holes
    return found


def first_label(*sources, m):
    """The first source, (text, the node it comes from), that still says something once its holes are
    stripped (as slug_for picks its slug); empty when every source is only a hole."""
    return next((s for s in (strip_holes(c, m.carries_holes(node)) for c, node in sources) if s), "")


def node_units(m, owners, covered, parents, via, ids):
    revealed = {}
    for i, c in via.items():
        if c is not None and parents[i] == c:
            revealed.setdefault(ids[c], []).append(ids[i])
    navigating = {u["control"] for u in m.raw["unexplored"] if u["why"] == "external-link"}
    holes = holes_by_owner(m, owners, covered)
    units = []
    for i, kind in owners.items():
        n = m.nodes[i]
        h = m.heading_node(i) if kind in HEADING_KINDS else None
        name = first_label((n["name"], i), (m.text(i), m.text_node(i)), (m.heading(i), h) if h is not None else ("", i), m=m)
        print_ = branch_fingerprint(m, i) if kind == "branch" else fingerprint(n["role"], m.text(i))
        unit = {"id": ids[i], "kind": kind, "parent": ids[parents[i]] if parents[i] is not None else "",
                "name": name, "role": n["role"], "fingerprint": print_,
                "evidence": {"tag": n["tag"], "text": m.text(i), "bbox": n.get("bbox"), "nodes": [i]}}
        if holes[i]:
            unit["holes"] = holes[i]
        unit.update(kind_fields(m, i, kind, ids[i], revealed, navigating))
        units.append(unit)
    return units


def render_notes(render):
    """Coverage notes owed to the render evidence; (notes, blocks_complete)."""
    notes = [DOCUMENT_LISTENER_NOTE] if render.get("document_click_listeners") else []
    template = render.get("mode") == "template"
    unknown = render.get("ready") == "unknown"
    if template:
        notes.append(TEMPLATE_NOTE)
    elif unknown:
        notes.append(UNKNOWN_READY_NOTE)
    capped = (render.get("settle") or {}).get("capped") is True
    if capped:
        notes.append(CAPPED_NOTE)
    deadline_cut = render.get("deadline_cut") is True
    if deadline_cut:
        notes.append(DEADLINE_NOTE)
    webgl = render.get("webgl_unavailable") is True
    if webgl:
        notes.append(WEBGL_NOTE)
    if render.get("sandbox") is False:
        notes.append(SANDBOX_NOTE)
    unserved = render.get("unserved") or []
    if unserved:
        notes.append("paths of the artifact origin answered 404 and never served: " + ", ".join(unserved))
    return notes, template or unknown or capped or deadline_cut or webgl or bool(unserved)


def import_notes(m):
    """One note per dc-import left in a template page: its name and init-* attributes, in document order."""
    notes = []
    for i in sorted(m.nodes):
        if m.nodes[i]["tag"].lower() == "dc-import":
            shown = {k: v for k, v in m.nodes[i].get("attrs", {}).items() if k == "name" or k.startswith("init-")}
            # json.dumps: a value holding a quote cannot forge another attribute in the note
            notes.append(f"{IMPORT_NOTE}: " + " ".join(f"{k}={json.dumps(v, ensure_ascii=False)}" for k, v in sorted(shown.items())))
    return notes


def empty_branch_notes(m):
    """One note per sc-if with no child node and no text of its own, then one per other sc-if just before a table (the
    HTML parser puts an sc-if it moved out of a table context there, keeping some of its content), naming its
    condition. Known limit: a moved sc-if followed by another foster-parented element, or closed early by a block
    in a `p`, gets no note (SCHEMA.md § Template mode)."""
    def before_table(i):
        later = m.children.get(m.parent(i), [])
        nxt = next((j for j in later if j > i and m.nodes[j]["tag"].lower() != BRANCH_TAG), None)
        return nxt is not None and m.nodes[nxt]["tag"].lower() == "table"
    def note(text, i):
        return f"{text}: " + json.dumps(m.nodes[i].get("attrs", {}), sort_keys=True, ensure_ascii=False)
    branches = [i for i in sorted(m.nodes) if m.nodes[i]["tag"].lower() == BRANCH_TAG]
    empty = [i for i in branches if not m.children.get(i) and not m.nodes[i]["own_text"]]
    return [*(note(EMPTY_BRANCH_NOTE, i) for i in empty),
            *(note(BEFORE_TABLE_NOTE, i) for i in branches if i not in empty and before_table(i))]


def hidden_outside_notes(m):
    """One note counting the hidden nodes with content that stand outside every branch (the template page's
    always-shown content that CSS hides): they are on no unit, so the loss must be loud."""
    def read_elsewhere(i):  # an option of a shown control: control_extra reads exactly these, nothing else under it
        n = m.nodes[i]
        return (n["role"] == "option" or n["tag"] == "option") and any(
            m.nodes[a]["visible"] and m.nodes[a]["interactive"] for a in m.ancestors(i))
    count = sum(1 for i, n in m.nodes.items()
                if not n["visible"] and not m.in_branch(i) and (n["own_text"] or n["name"] or n["interactive"])
                and not n["own_text"].startswith("[input type=hidden]") and not read_elsewhere(i))
    return [HIDDEN_OUTSIDE_NOTE % count] if count else []


def build_coverage(m, owners, covered, rolled, unassigned, ids, ties, owned_holes, unread=False):
    unexplored = sorted(({"control": ids.get(u["control"], f"node:{u['control']}"), "why": u["why"]}
                         for u in m.raw["unexplored"]), key=lambda e: (e["control"], e["why"]))
    lost = [{"node": i, "tag": m.nodes[i]["tag"], "text": m.text(i)} for i in unassigned]
    blocked = any(e["why"] not in INVENTORY_WHY for e in unexplored)
    notes, render_blocks = render_notes(m.raw["render"])
    if any(e["why"] == "sampled" for e in unexplored):
        notes = [*notes, SAMPLED_NOTE]
    if any(e["why"] == "sampled-span" for e in unexplored):
        notes = [*notes, SPAN_NOTE]
    extra = {}
    holes = sum(len(n.get("holes", [])) for n in m.nodes.values())
    if m.template:
        notes = [*notes, *import_notes(m), *empty_branch_notes(m), *hidden_outside_notes(m)]
        extra["holes"] = holes
        if owned_holes < holes:
            notes = [*notes, UNOWNED_HOLES_NOTE % (holes - owned_holes, holes)]
    elif holes:
        # One grammar for a hole: a rendered page with a node hole is not rendered, whatever render.ready says.
        notes = [*notes, RENDER_HOLES_NOTE % holes]
        render_blocks = True
    return {**extra, "visible_nodes": len(m.visible), "assigned": len(owners) + len(covered),
            "rolled_up": {(ids[o] if o is not None else ""): c for o, c in rolled.items()},
            "unassigned": lost, "unexplored_controls": unexplored,
            "renumbered_ties": sorted(ties),
            "notes": notes,
            "complete": (not lost and not blocked and not m.raw["data_unreachable"] and not unread
                         and not render_blocks)}


def convert(raw):
    """Return (artifact-units/0 document, coverage.complete)."""
    m = Model(raw)
    owners, covered, rolled, unassigned = assign(m)
    parents, via = attach(m, owners)
    ids, ties = build_ids(m, owners, parents, unit_depths(owners, parents))
    data, data_ties, notes = data_units(m, match_texts(m, owners, covered, ids))
    units = sorted(node_units(m, owners, covered, parents, via, ids) + data, key=lambda u: u["id"])
    owned_holes = sum(len(u.get("holes", [])) for u in units)
    coverage = build_coverage(m, owners, covered, rolled, unassigned, ids, ties + data_ties, owned_holes, bool(notes))
    doc = {"schema": UNITS_SCHEMA, "source": raw["source"], "render": raw["render"],
           "units": units, "data_unreachable": sorted(set(raw["data_unreachable"]) | set(notes)),
           "coverage": coverage}
    return doc, coverage["complete"]


def load(path):
    try:
        with open(path, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, ValueError) as err:
        raise RawError(f"cannot read {path}: {err}".replace("\n", " "))


def write_text(path, text):
    tmp = f"{path}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(text)
    os.replace(tmp, path)


def main(argv):
    parser = argparse.ArgumentParser(prog="units.py", description=__doc__.split("\n")[0])
    parser.add_argument("raw")
    parser.add_argument("--out")
    parser.add_argument("--check", action="store_true", help="only validate the raw file")
    args = parser.parse_args(argv)
    if not args.check and not args.out:
        print("units: --out is required unless --check is given", file=sys.stderr)
        return EXIT_USAGE
    try:
        raw = load(args.raw)
        check_head(raw)
        if raw["render"]["status"] == "failed":
            print(f"units: render failed: {raw['render'].get('reason', '')}", file=sys.stderr)
            return EXIT_FAILED
        check_body(raw)
        if args.check:
            return EXIT_OK
        doc, complete = convert(raw)
        write_text(args.out, json.dumps(doc, sort_keys=True, indent=2, ensure_ascii=False) + "\n")
    except RawError as err:
        print(f"units: invalid raw file: {err}", file=sys.stderr)
        return EXIT_USAGE
    except Exception as err:  # exit 1 is reserved for a failed render
        print(f"units: internal error: {type(err).__name__}: {err}".replace("\n", " ")[:300], file=sys.stderr)
        return EXIT_USAGE
    if not complete:
        print("units: coverage incomplete", file=sys.stderr)
        return EXIT_INCOMPLETE
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
