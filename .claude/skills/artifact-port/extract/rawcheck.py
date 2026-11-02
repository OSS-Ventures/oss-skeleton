"""rawcheck.py: strict validation of an artifact-raw/0 document (SCHEMA.md).

Imported by units.py. Every failure is one RawError carrying one line of text.
"""
import hashlib
import re

RAW_SCHEMA = "artifact-raw/0"
ORIGIN = "https://artifact.invalid"  # the virtual origin every bundle is served from
MODES = ("render", "template")
HEX64 = re.compile(r"[0-9a-f]{64}")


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


def _is_attrs(v):
    return isinstance(v, dict) and all(_is_str(k) and _is_str(x) for k, x in v.items())


NODE_TYPES = {"i": _is_int, "parent": lambda v: v is None or _is_int(v), "tag": _is_str,
              "role": _is_str, "name": _is_str, "own_text": _is_str, "visible": _is_bool,
              "interactive": _is_bool, "bbox": _is_bbox, "state_path": _list_of(_is_int),
              "holes": _list_of(_is_str), "attrs": _is_attrs}
REVEAL_TYPES = {"control": _is_int, "path": _list_of(_is_int), "revealed": _list_of(_is_int)}
UNEXPLORED_TYPES = {"control": _is_int, "why": _is_str}


# A node may carry no geometry, no template holes (`{{expr}}` read as data, never evaluated) and,
# for a custom element, no attributes.
OPTIONAL_FIELDS = {"bbox", "holes", "attrs"}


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


def _is_hex(v):
    return _is_str(v) and HEX64.fullmatch(v) is not None


_KEY_ALLOWED = re.compile(r"/(?:[!$&'()*+,\-.0-9:;=@A-Z_a-z~\[\]^]|%[0-9A-F]{2}|/)*")
_DOT_SEGMENT = re.compile(r"(?i)(?:\.|%2e){1,2}")


def _is_key(v):
    """A manifest key in its one canonical form (what the URL parser gives the percent-encoded
    path): a leading slash; ASCII only, no raw space or control, no `"<>` or backtick or
    braces; every percent escape with two uppercase hex digits; no `?`, `#` or backslash; no
    empty segment and no segment that is a dot segment in any spelling (`.`, `..`, `%2e`,
    `.%2e`, `%2E%2E`). Being its own canonical form, exact-string uniqueness is canonical."""
    if not _is_str(v) or _KEY_ALLOWED.fullmatch(v) is None:
        return False
    return all(seg != "" and _DOT_SEGMENT.fullmatch(seg) is None for seg in v[1:].split("/"))


def _check_file(entry, where):
    _check_fields(entry, {"path": _is_key, "sha256": _is_hex,
                          "bytes": lambda v: _is_int(v) and v >= 0}, where)


def bundle_digest(files):
    """sha256 over `key NUL filesha LF` for the keys sorted by code point (SCHEMA.md)."""
    lines = "".join(f"{f['path']}\0{f['sha256']}\n" for f in sorted(files, key=lambda f: f["path"]))
    return hashlib.sha256(lines.encode("utf-8")).hexdigest()


def check_bundle(source):
    """source.bundle: the pinned files, and the entry whose hash is source.sha256."""
    bundle = source.get("bundle")
    if not isinstance(bundle, dict):
        raise RawError("source.bundle is missing or not an object")
    if not _is_hex(bundle.get("sha256")):
        raise RawError("source.bundle.sha256 is not a hex sha256")
    entry = bundle.get("entry")
    if not _is_key(entry):
        raise RawError("source.bundle.entry is not a key starting with /")
    files = bundle.get("files")
    if not isinstance(files, list) or not files:
        raise RawError("source.bundle.files is not a non-empty list")
    for n, f in enumerate(files):
        _check_file(f, f"source.bundle.files[{n}]")
    paths = [f["path"] for f in files]
    if len(set(paths)) != len(paths):
        raise RawError("source.bundle.files has a duplicate path")
    if entry not in paths:
        raise RawError(f"source.bundle.entry {entry} is not among source.bundle.files")
    if bundle["sha256"] != bundle_digest(files):
        raise RawError("source.bundle.sha256 is not the digest of source.bundle.files")
    digest = next(f["sha256"] for f in files if f["path"] == entry)
    if source["sha256"] != digest:
        raise RawError("source.sha256 is not the sha256 of the source.bundle.entry file")
    return set(paths)


def _check_key_list(render, name, keys=None):
    value = render.get(name)
    if not _list_of(_is_str)(value) or value != sorted(value):
        raise RawError(f"render.{name} is not a sorted list of key strings")
    if keys is not None and any(k not in keys for k in value):
        raise RawError(f"render.{name} names a key that is not in source.bundle.files")


def _check_settle(render):
    s = render.get("settle")
    if not isinstance(s, dict):
        raise RawError("render.settle is missing or not an object")
    if not _is_int(s.get("rounds")) or s["rounds"] < 0:
        raise RawError("render.settle.rounds is not an integer >= 0")
    if not _is_int(s.get("deadline_ms")) or s["deadline_ms"] <= 0:
        raise RawError("render.settle.deadline_ms is not an integer > 0")
    if not _is_bool(s.get("capped")):
        raise RawError("render.settle.capped is not a boolean")
    if s["capped"] and render.get("ready") is True:
        raise RawError("render.settle.capped is true but render.ready is true")


def _check_optional_lists(render):
    """navigations, first_page_errors and runtime_globals: optional sorted lists of strings."""
    for name in ("navigations", "first_page_errors", "runtime_globals"):
        if name in render and (not _list_of(_is_str)(render[name]) or render[name] != sorted(render[name])):
            raise RawError(f"render.{name} is not a sorted list of strings")


def _check_readiness(render):
    """render.readiness {pages, holes, unresolved}: optional integers >= 0; ready true needs zero counts."""
    if "readiness" not in render:
        return
    r = render["readiness"]
    if not isinstance(r, dict):
        raise RawError("render.readiness is not an object")
    for key in ("pages", "holes", "unresolved"):
        if not _is_int(r.get(key)) or r[key] < 0:
            raise RawError(f"render.readiness.{key} is not an integer >= 0")
    if render.get("ready") is True and (r["holes"] or r["unresolved"]):
        raise RawError("render.ready is true but render.readiness counts holes or unresolved elements")


def check_render_seam(render, paths):
    """origin, mode, served, unserved, ready and settle of the bundle seam (all required)."""
    if render.get("origin") != ORIGIN:
        raise RawError(f"render.origin is not {ORIGIN}")
    if not _is_str(render.get("mode")) or render["mode"] not in MODES:
        raise RawError("render.mode is not render or template")
    _check_key_list(render, "served", paths)
    _check_key_list(render, "unserved")
    if render.get("ready") is not True and render.get("ready") != "unknown":
        raise RawError('render.ready is not true or "unknown"')
    _check_settle(render)
    if render["mode"] == "template" and render["ready"] is True:
        raise RawError("render.mode is template but render.ready is true: a template page is never ready")
    _check_optional_lists(render)
    _check_readiness(render)


def check_head(raw):
    """Schema, source and render: enough to tell a failed render from a bad file."""
    if not isinstance(raw, dict):
        raise RawError("raw file is not an object")
    if raw.get("schema") != RAW_SCHEMA:
        raise RawError(f"unknown schema {raw.get('schema')!r}, expected {RAW_SCHEMA}")
    _check_fields(raw.get("source"), {"sha256": _is_str}, "source")
    _check_fields(raw.get("render"), {"status": lambda v: v in ("ok", "failed")}, "render")
    check_render_seam(raw["render"], check_bundle(raw["source"]))
    if "deadline_cut" in raw["render"] and not _is_bool(raw["render"]["deadline_cut"]):
        raise RawError("render: wrong type or value for deadline_cut")
    if "webgl_unavailable" in raw["render"] and raw["render"]["webgl_unavailable"] is not True:
        raise RawError("render: wrong type or value for webgl_unavailable")
    if "sandbox" in raw["render"] and raw["render"]["sandbox"] is not False:
        raise RawError("render: wrong type or value for sandbox")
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
        # One grammar for a hole: ready true is refused for a node hole as it is for the readiness count.
        if raw["render"].get("ready") is True and n.get("holes"):
            raise RawError(f"render.ready is true but node {n['i']} carries a template hole")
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
