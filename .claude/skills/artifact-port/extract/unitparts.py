"""unitparts.py: the kind-specific pieces of units.py (tables, charts, lists, controls, data).

Imported by units.py; every function takes the indexed Model it reads from.
"""
import hashlib
import json
import re
import unicodedata

CONTROL_ROLES = {"button": "button", "link": "link", "tab": "tab", "checkbox": "checkbox",
                 "radio": "radio", "switch": "switch", "slider": "slider", "menuitem": "menuitem",
                 "textbox": "input", "searchbox": "input", "spinbutton": "input", "combobox": "select"}
CONTROL_TAGS = {"button": "button", "a": "link", "input": "input", "select": "select",
                "textarea": "input", "summary": "summary"}


def fold(s, keep_digits):
    ascii_s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().lower()
    return re.sub(r"[^a-z0-9]+" if keep_digits else r"[^a-z]+", "-", ascii_s).strip("-")


CONDITION_ATTR = "test"  # the attribute of an sc-if that holds its condition
BRANCH_TAG = "sc-if"  # template mode: each conditional branch of the markup is a unit of its own
HOLE_TAIL = r"(?:[^{}]*\}\})*\}*"  # what a hole leaves behind: a stray `}}` (`{{a {{b}} c}}`) and extra braces (`{{{x}}}`)


def strip_holes(s, unterminated=False):
    """A label never carries a template hole. A hole ends at the first `}}` (the collector's rule). With
    `unterminated` (the text is of a node that carries holes: its own text is cut at 200, so a hole can be
    cut) a `{{...` with no end runs to the end of the text. Without it a lone `{{` is plain text, as on a page
    that has no hole (`Type {{ to open a variable`)."""
    if "{{" not in s:
        return s
    end = r"(?:\}\}|$)" if unterminated else r"\}\}"
    return " ".join(re.sub(r"\{\{.*?" + end + HOLE_TAIL, "", s, flags=re.S).split())


def fingerprint(role, text):
    norm = f"{role.strip().lower()}\n{' '.join(text.split()).lower()}"
    return hashlib.sha256(norm.encode("utf-8")).hexdigest()


def condition_of(n):
    return {"tag": n["tag"], "attrs": n.get("attrs", {})}


def init_attrs(m, i, below_branch=False):
    """The init-* attributes in force at node i: the union along the whole chain of ancestors, the nearest
    value winning per key (`<x-app init-salle=S><x-board init-board=q><sc-if>` is salle and board, not board
    alone). With `below_branch` the walk stops at the nearest branch above i, whose own id already carries
    what it read."""
    found = {}
    for j in (i, *m.ancestors(i)):
        if below_branch and j != i and m.nodes[j]["tag"].lower() == BRANCH_TAG:
            break
        for k, v in m.nodes[j].get("attrs", {}).items():
            if k.startswith("init-"):
                found.setdefault(k, v)
    return found


def init_state(m, i):
    return sorted(init_attrs(m, i).items())


def branch_fingerprint(m, i):
    """A branch is the entry's, under its initialisation state, with its condition: boards that share
    labels but not init-* are not one unit."""
    ident = [m.raw["source"]["bundle"]["entry"], init_state(m, i), condition_of(m.nodes[i])]
    return hashlib.sha256(json.dumps(ident, sort_keys=True, ensure_ascii=False).encode("utf-8")).hexdigest()


def control_kind(n):
    role, tag = n["role"].lower(), n["tag"].lower()
    return CONTROL_ROLES.get(role) or CONTROL_TAGS.get(tag) or (role if role not in ("", "generic") else tag)


def number_ties(groups):
    """groups: {base id: [(sort key, token)]} -> ({token: id}, [renumbered ids])."""
    ids, ties = {}, []
    for base in sorted(groups):
        for rank, (_, token) in enumerate(sorted(groups[base]), 1):
            ids[token] = base if rank == 1 else f"{base}~{rank}"
            if rank > 1:
                ties.append(ids[token])
    return ids, ties


def table_extra(m, i):
    desc = m.descendants(i)
    heads = [d for d in desc if m.nodes[d]["role"] == "columnheader" or m.nodes[d]["tag"] == "th"]

    def is_row(d):
        return m.nodes[d]["role"] == "row" or m.nodes[d]["tag"] == "tr"

    def has_head(d):
        return any(c in heads for c in m.children.get(d, []))

    rows = [d for d in desc if is_row(d) and not has_head(d)]
    cells = []
    if rows:
        cells = sorted((c for c in m.children.get(rows[0], []) if c in m.shown),
                       key=m.pos)
    columns = []
    for k, h in enumerate(sorted(heads, key=lambda d: (m.left(d), d))):
        columns.append({"header": m.text(h), "sample": m.text(cells[k]) if k < len(cells) else ""})
    return {"columns": columns, "rows": len(rows)}


def chart_extra(m, i):
    n, desc = m.nodes[i], m.descendants(i)
    series = [m.text(d) for d in desc if m.nodes[d]["role"] in ("series", "graphics-symbol") and m.text(d)]
    legend = []
    for d in desc:
        if m.nodes[d]["role"] == "legend":
            legend = [m.nodes[c]["own_text"] for c in m.descendants(d) if m.nodes[c]["own_text"]]
    axes = {"x": None, "y": None}
    for d in desc:
        key = m.text(d)[:1].lower()
        if m.nodes[d]["role"] == "axis" and key in axes and axes[key] is None:
            axes[key] = m.text(d)
    canvas = n["tag"].lower() == "canvas"
    return {"render": "canvas" if canvas else "svg", "series": series, "axes": axes,
            "legend": legend, "opaque": canvas}


def list_extra(m, i):
    items = [c for c in m.children.get(i, [])
             if c in m.shown and (m.nodes[c]["role"] == "listitem" or m.nodes[c]["tag"] == "li")]
    items.sort(key=m.pos)
    fields = []
    if items:
        first = m.nodes[items[0]]
        fields = [m.nodes[d]["role"] or m.nodes[d]["tag"]
                  for d in m.descendants(items[0]) if m.nodes[d]["own_text"]]
        if not fields and first["own_text"]:
            fields = ["text"]
    return {"item_fields": fields, "count": len(items)}


def control_extra(m, i, revealed_ids, navigates):
    options = [m.text(d) for d in m.descendants(i, only_visible=False)
               if m.nodes[d]["role"] == "option" or m.nodes[d]["tag"] == "option"]
    return {"control": control_kind(m.nodes[i]), "reveals": sorted(revealed_ids),
            "navigates": navigates, "options": [o for o in options if o]}


MAX_GLOBAL_DEPTH = 100
WORK = {"regex": 0}  # regex confirmations done by shown_in, read by the tests


def value_type(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "boolean"
    return "string" if isinstance(v, str) else "number"


def value_text(v):
    return v if isinstance(v, str) else (json.dumps(v) if v is None or isinstance(v, bool) else str(v))


def flatten_globals(globals_):
    """({path: [scalar values]}, [notes]): array indices collapse to []; a value nested
    deeper than MAX_GLOBAL_DEPTH is not read and is named in the notes."""
    found, notes = {}, []
    for name in sorted(globals_, reverse=True):
        stack = [(globals_[name], name, 0)]
        while stack:
            value, path, depth = stack.pop()
            if isinstance(value, (dict, list)) and depth >= MAX_GLOBAL_DEPTH:
                notes.append(f"{name}: nested deeper than {MAX_GLOBAL_DEPTH} levels")
            elif isinstance(value, dict):
                stack.extend((value[k], f"{path}.{k}", depth + 1) for k in sorted(value, reverse=True))
            elif isinstance(value, list):
                stack.extend((v, path + "[]", depth + 1) for v in reversed(value))
            elif value != "":
                found.setdefault(path, []).append(value)
    return found, sorted(set(notes))


def value_pattern(v):
    if isinstance(v, str):
        return r"(?<![A-Za-z0-9])" + re.escape(v) + r"(?![A-Za-z0-9])"
    s = repr(v) if isinstance(v, float) else str(v)
    tail = r"0*" if "." in s else r"(?:\.0+)?"
    return r"(?<![\d.])" + re.escape(s) + tail + r"(?!\d|\.\d)"


def literal(v):
    """The text a value must contain, as is, to be shown: a cheap filter before the regex."""
    return v if isinstance(v, str) else (repr(v) if isinstance(v, float) else str(v))


def shown_in(values, texts):
    """Ids of the units whose text (or its comma-less form) shows any of the values."""
    shown = [v for v in dict.fromkeys(values) if not (v is None or isinstance(v, bool))]
    hits = []
    for uid, text in texts.items():
        flat = text.replace(",", "")
        for v in shown:
            lit = literal(v)
            if lit not in text and lit not in flat:
                continue
            WORK["regex"] += 1
            pattern = value_pattern(v)
            if re.search(pattern, text) or re.search(pattern, flat):
                hits.append(uid)
                break
    return sorted(hits)


def data_units(m, texts):
    """(data units, renumbered ids, notes on globals that could not be read)."""
    found, notes = flatten_globals(m.raw["globals"])
    groups, info = {}, {}
    for key, values in found.items():
        sample = values[0]
        fp = fingerprint("data", f"{key}={value_text(sample)}")
        info[key] = {"values": values, "sample": sample, "fp": fp}
        groups.setdefault(f"data:{fold(key, False) or 'data'}", []).append(((key, fp), key))
    ids, ties = number_ties(groups)
    units = []
    for key, data in info.items():
        units.append({"id": ids[key], "kind": "data", "parent": "", "name": key, "role": "data",
                      "fingerprint": data["fp"], "key": key, "sample": data["sample"],
                      "type": value_type(data["sample"]),
                      "source": "global:" + key.split(".")[0].split("[")[0],
                      "shown_in": shown_in(data["values"], texts),
                      "evidence": {"tag": "", "text": value_text(data["sample"]), "bbox": None, "nodes": []}})
    return units, ties, notes
