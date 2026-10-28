"""rawcheck.py: strict validation of an artifact-raw/0 document (SCHEMA.md).

Imported by units.py. Every failure is one RawError carrying one line of text.
"""
RAW_SCHEMA = "artifact-raw/0"


class RawError(Exception):
    """The raw file is not a valid artifact-raw/0 document."""


def _is_int(v):
    return isinstance(v, int) and not isinstance(v, bool)


def _is_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool)


def _is_str(v):
    return isinstance(v, str)


def _is_bool(v):
    return isinstance(v, bool)


def _list_of(pred):
    return lambda v: isinstance(v, list) and all(pred(x) for x in v)


def _is_bbox(v):
    return isinstance(v, list) and len(v) == 4 and all(_is_num(x) for x in v)


NODE_TYPES = {"i": _is_int, "parent": lambda v: v is None or _is_int(v), "tag": _is_str,
              "role": _is_str, "name": _is_str, "own_text": _is_str, "visible": _is_bool,
              "interactive": _is_bool, "bbox": _is_bbox, "state_path": _list_of(_is_int)}
REVEAL_TYPES = {"control": _is_int, "path": _list_of(_is_int), "revealed": _list_of(_is_int)}
UNEXPLORED_TYPES = {"control": _is_int, "why": _is_str}


OPTIONAL_FIELDS = {"bbox"}  # a node may carry no geometry


def _check_fields(obj, types, where):
    if not isinstance(obj, dict):
        raise RawError(f"{where} is not an object")
    for key, pred in types.items():
        if key not in obj and key in OPTIONAL_FIELDS:
            continue
        if key not in obj:
            raise RawError(f"{where}: missing field {key}")
        if not pred(obj[key]):
            raise RawError(f"{where}: wrong type or value for {key}")


def check_head(raw):
    """Schema, source and render: enough to tell a failed render from a bad file."""
    if not isinstance(raw, dict):
        raise RawError("raw file is not an object")
    if raw.get("schema") != RAW_SCHEMA:
        raise RawError(f"unknown schema {raw.get('schema')!r}, expected {RAW_SCHEMA}")
    _check_fields(raw.get("source"), {"sha256": _is_str}, "source")
    _check_fields(raw.get("render"), {"status": lambda v: v in ("ok", "failed")}, "render")
    flag = raw["render"].get("document_click_listeners", False)
    if not _is_bool(flag):
        raise RawError("render: wrong type or value for document_click_listeners")


def _check_parents(nodes):
    seen = set()
    for n in nodes:
        if n["i"] in seen:
            raise RawError(f"duplicate node i {n['i']}")
        seen.add(n["i"])
    by_i = {n["i"]: n for n in nodes}
    roots = [n["i"] for n in nodes if n["parent"] is None]
    if len(roots) != 1:
        raise RawError(f"expected exactly one root node, found {len(roots)}")
    for n in nodes:
        if n["parent"] is not None and n["parent"] not in by_i:
            raise RawError(f"node {n['i']}: parent {n['parent']} does not exist")
    for n in nodes:
        hops, cur = 0, n
        while cur["parent"] is not None:
            cur = by_i[cur["parent"]]
            hops += 1
            if hops > len(nodes):
                raise RawError(f"node {n['i']}: parent chain loops")
    return seen


def check_body(raw):
    top = {"nodes": list, "scripts": list, "globals": dict, "reveals": list,
           "unexplored": list, "data_unreachable": _list_of(_is_str)}
    for key, want in top.items():
        if key not in raw:
            raise RawError(f"missing field {key}")
        ok = want(raw[key]) if callable(want) and want not in (list, dict) else isinstance(raw[key], want)
        if not ok:
            raise RawError(f"wrong type for {key}")
    for n in raw["nodes"]:
        _check_fields(n, NODE_TYPES, f"node {n.get('i') if isinstance(n, dict) else '?'}")
    ids = _check_parents(raw["nodes"])
    for r in raw["reveals"]:
        _check_fields(r, REVEAL_TYPES, "reveals entry")
        refs = [r["control"], *r["path"], *r["revealed"]]
        if any(x not in ids for x in refs):
            raise RawError(f"reveals entry for {r['control']} names an unknown node")
    for u in raw["unexplored"]:
        _check_fields(u, UNEXPLORED_TYPES, "unexplored entry")
        if u["control"] not in ids:
            raise RawError(f"unexplored control {u['control']} is not a node")
    for n in raw["nodes"]:
        if any(x not in ids for x in n["state_path"]):
            raise RawError(f"node {n['i']}: state_path names an unknown node")
