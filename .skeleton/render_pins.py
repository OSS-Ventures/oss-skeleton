"""The optional `action_pins` block of .skeleton/project.json: validated, never rendered.

    "action_pins": {"accepted_unverifiable": [
      {"org": "<owner>", "accepted_by": "<who>", "accepted_on": "YYYY-MM-DD", "reason": "<why>"}, ...]}

The orgs whose plain 403 .github/scripts/verify-action-pins.sh accepts, under
--require-resolution, as unverifiable rather than failed. `org` is a GitHub owner
name, compared case-insensitively, listed once; `accepted_by` and `reason` are
non-empty; `accepted_on` is a real date. An unknown key is refused at every
level; an empty list is the same as no block. Schema v3 only.

The one validator of the block, and its one reader. `.skeleton/render` loads this
module from its own directory and hands over the helpers it shares with the rest
of the schema through `bind`. verify-action-pins.sh runs it on its own:

    python3 -I .skeleton/render_pins.py --orgs <project.json>

which reads the file with render's own strict loader and prints one line per
accepted org, `<org lowercased>\\t<accepted_by>\\t<accepted_on>`, exit 0. An
absent file prints nothing, exit 0. A file that does not parse, a block that does
not validate, and a block in a file whose `version` is not 3 exit 2, the problem
on stderr: the verifier never trusts that render ran.
"""
import argparse
import datetime
import importlib.machinery
import importlib.util
import json
import os
import re
import sys

_fail = _check_text = _require_object = _require_list = _refuse_unknown = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_action_pins`."""
    global _fail, _check_text, _require_object, _require_list, _refuse_unknown
    _fail = host["_fail"]
    _check_text = host["check_text"]
    _require_object = host["_require_object"]
    _require_list = host["_require_list"]
    _refuse_unknown = host["_refuse_unknown"]


BLOCK = "action_pins"
BLOCK_KEYS = ("accepted_unverifiable",)
ENTRY_KEYS = ("org", "accepted_by", "accepted_on", "reason")
# A GitHub owner name: alphanumerics and hyphens, not starting with a hyphen, at most 39 characters.
ORG_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]{0,38}")
DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
REQUIRED_VERSION = 3
EXIT_OK, EXIT_ERROR = 0, 2


def _org(value, path, where):
    _check_text(value, path, where)
    if not ORG_RE.fullmatch(value):
        _fail(path, where, "%r is not a GitHub owner name: [A-Za-z0-9][A-Za-z0-9-]{0,38}" % value)
    return value


def _date(value, path, where):
    _check_text(value, path, where)
    try:
        if not DATE_RE.fullmatch(value):
            raise ValueError
        datetime.date.fromisoformat(value)
    except ValueError:
        _fail(path, where, "%r is not a date written YYYY-MM-DD" % value)
    return value


def _words(value, path, where):
    _check_text(value, path, where, allow_empty=False)
    if not value.strip():
        _fail(path, where, "must not be blank")
    return value


def _entry(entry, path, where):
    _require_object(entry, path, where)
    _refuse_unknown(entry, ENTRY_KEYS, path, where)
    for key in ENTRY_KEYS:
        if key not in entry:
            _fail(path, where, "`%s` is required" % key)
    return (_org(entry["org"], path, where + ".org"),
            _words(entry["accepted_by"], path, where + ".accepted_by"),
            _date(entry["accepted_on"], path, where + ".accepted_on"),
            _words(entry["reason"], path, where + ".reason"))


def validate_action_pins(block, path):
    """The block, validated; returns ((org lowercased, accepted_by, accepted_on), ...) in file order."""
    _require_object(block, path, BLOCK)
    _refuse_unknown(block, BLOCK_KEYS, path, BLOCK)
    if "accepted_unverifiable" not in block:
        _fail(path, BLOCK, "`accepted_unverifiable` is required")
    where = BLOCK + ".accepted_unverifiable"
    entries = block["accepted_unverifiable"]
    _require_list(entries, path, where)
    seen, accepted = {}, []
    for i, raw in enumerate(entries):
        org, accepted_by, accepted_on, _ = _entry(raw, path, "%s[%d]" % (where, i))
        folded = org.lower()
        if folded in seen:
            _fail(path, "%s[%d].org" % (where, i), "%r is listed already, as %r (orgs compare case-insensitively)"
                  % (org, seen[folded]))
        seen[folded] = org
        accepted.append((folded, accepted_by, accepted_on))
    return tuple(accepted)


def _load_render():
    """`.skeleton/render` beside this file, loaded by path, as it loads this module."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "render")
    loader = importlib.machinery.SourceFileLoader("skeleton_render", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


def accepted_orgs(render, path):
    """The accepted orgs of project.json at `path`, read with `render`'s strict loader; () when the file is absent.

    Raises render.RenderError naming the file, the JSON path and the rule."""
    if not os.path.lexists(path):
        return ()
    data = render.read_config(path)[1]
    _require_object(data, path, "(top level)")
    if BLOCK not in data:
        return ()
    version = data.get("version")
    if type(version) is not int or version != REQUIRED_VERSION:
        _fail(path, BLOCK, "`%s` needs `version` %d, and this file is version %s: run the skeleton's "
                           "`.skeleton/sync` first" % (BLOCK, REQUIRED_VERSION, json.dumps(version)))
    return validate_action_pins(data[BLOCK], path)


def main(argv):
    parser = argparse.ArgumentParser(prog="render_pins", description="Print the orgs project.json accepts as unverifiable.")
    parser.add_argument("--orgs", required=True, metavar="PROJECT_JSON")
    args = parser.parse_args(argv)
    render = _load_render()
    bind(vars(render))
    try:
        accepted = accepted_orgs(render, args.orgs)
    except render.RenderError as err:
        print("render_pins: %s" % err, file=sys.stderr)
        return EXIT_ERROR
    for folded, accepted_by, accepted_on in accepted:
        print("%s\t%s\t%s" % (folded, accepted_by, accepted_on))
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
