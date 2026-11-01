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
from unitparts import (chart_extra, control_extra, data_units, fingerprint,  # noqa: E402
                       fold, list_extra, number_ties, table_extra)

UNITS_SCHEMA = "artifact-units/0"
EXIT_OK, EXIT_FAILED, EXIT_USAGE, EXIT_INCOMPLETE = 0, 1, 2, 3
# Any other reason (budget, deadline, depth, unreachable, one not yet known) blocks `complete`.
DOCUMENT_LISTENER_NOTE = ("document- or root-level click listener: its handlers cannot be enumerated, "
                          "so content they reveal may be missing")
DEADLINE_NOTE = ("the click exploration was cut by the wall-clock deadline: the result depends on "
                 "machine speed and is not reproducible")
SAMPLED_NOTE = ("sampling: where the result is complete, it is complete only up to sampling: controls of one class "
                "(same text, name and state) were not all clicked, only sampled; same-text controls with different "
                "effects are not told apart")
SPAN_NOTE = ("text-blind sampling: texts inside a native button or link were sampled once one of them reached what its owner's "
             "click reached, whatever they show; a button whose handler dispatches on which inner span was hit is not seen")
CAPPED_NOTE = "the page never stabilised before the settle deadline: captured as it stood"
UNKNOWN_READY_NOTE = ('render.ready is "unknown": no positive check for a known runtime passed, '
                      "so the page may not have been rendered by its runtime")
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
        self.nodes = {n["i"]: n for n in raw["nodes"]}
        self.children = {}
        for i in sorted(self.nodes):
            self.children.setdefault(self.nodes[i]["parent"], []).append(i)
        self.visible = [i for i in sorted(self.nodes) if self.nodes[i]["visible"]]
        self.revealed_by = {}
        # Content visible at load is never re-parented; the shortest click path wins.
        for r in sorted(raw["reveals"], key=lambda r: (len(r["path"]), r["control"], r["path"])):
            for i in r["revealed"]:
                if self.nodes[i]["state_path"]:
                    self.revealed_by.setdefault(i, r["control"])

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
            if not only_visible or self.nodes[cur]["visible"]:
                out.append(cur)
            stack.extend(self.children.get(cur, []))
        return sorted(out, key=self.pos)

    def text(self, i):
        n = self.nodes[i]
        text = n["own_text"] or n["name"]
        if text or not n["interactive"]:
            return text
        return next((self.nodes[d]["own_text"] for d in self.descendants(i) if self.nodes[d]["own_text"]), "")

    def heading(self, i):
        for d in self.descendants(i):
            n = self.nodes[d]
            if (n["role"] == "heading" or re.fullmatch(r"h[1-6]", n["tag"])) and self.text(d):
                return self.text(d)
        return ""


def classify(n):
    tag, role = n["tag"].lower(), n["role"].lower()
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
        elif classify(m.nodes[i]):
            kinds[i] = classify(m.nodes[i])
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
    cands = [n["name"]]
    if kind in HEADING_KINDS:
        cands.append(m.heading(i))
    cands += [" ".join(m.text(i).split()[:4]), n["role"], n["tag"]]
    return next((s for s in (fold(c, keep) for c in cands) if s), kind)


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
    return {"item_fields": []} if kind == "region" else {}


def node_units(m, owners, parents, via, ids):
    revealed = {}
    for i, c in via.items():
        if c is not None and parents[i] == c:
            revealed.setdefault(ids[c], []).append(ids[i])
    navigating = {u["control"] for u in m.raw["unexplored"] if u["why"] == "external-link"}
    units = []
    for i, kind in owners.items():
        n = m.nodes[i]
        name = n["name"] or m.text(i) or (m.heading(i) if kind in HEADING_KINDS else "")
        unit = {"id": ids[i], "kind": kind, "parent": ids[parents[i]] if parents[i] is not None else "",
                "name": name, "role": n["role"], "fingerprint": fingerprint(n["role"], m.text(i)),
                "evidence": {"tag": n["tag"], "text": m.text(i), "bbox": n.get("bbox"), "nodes": [i]}}
        unit.update(kind_fields(m, i, kind, ids[i], revealed, navigating))
        units.append(unit)
    return units


def render_notes(render):
    """Coverage notes owed to the render evidence; (notes, blocks_complete)."""
    notes = [DOCUMENT_LISTENER_NOTE] if render.get("document_click_listeners") else []
    unknown = render.get("ready") == "unknown"
    if unknown:
        notes.append(UNKNOWN_READY_NOTE)
    capped = (render.get("settle") or {}).get("capped") is True
    if capped:
        notes.append(CAPPED_NOTE)
    deadline_cut = render.get("deadline_cut") is True
    if deadline_cut:
        notes.append(DEADLINE_NOTE)
    unserved = render.get("unserved") or []
    if unserved:
        notes.append("paths of the artifact origin answered 404 and never served: " + ", ".join(unserved))
    return notes, unknown or capped or deadline_cut or bool(unserved)


def build_coverage(m, owners, covered, rolled, unassigned, ids, ties, unread=False):
    unexplored = sorted(({"control": ids.get(u["control"], f"node:{u['control']}"), "why": u["why"]}
                         for u in m.raw["unexplored"]), key=lambda e: (e["control"], e["why"]))
    lost = [{"node": i, "tag": m.nodes[i]["tag"], "text": m.text(i)} for i in unassigned]
    blocked = any(e["why"] not in INVENTORY_WHY for e in unexplored)
    notes, render_blocks = render_notes(m.raw["render"])
    if any(e["why"] == "sampled" for e in unexplored):
        notes = [*notes, SAMPLED_NOTE]
    if any(e["why"] == "sampled-span" for e in unexplored):
        notes = [*notes, SPAN_NOTE]
    return {"visible_nodes": len(m.visible), "assigned": len(owners) + len(covered),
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
    units = sorted(node_units(m, owners, parents, via, ids) + data, key=lambda u: u["id"])
    coverage = build_coverage(m, owners, covered, rolled, unassigned, ids, ties + data_ties, bool(notes))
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
