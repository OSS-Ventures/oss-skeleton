"""The optional `delivery` block of .skeleton/project.json: validated, never rendered.

    "delivery": {"min_implement_minutes": <int>, "max_implement_minutes": <int>,
                 "max_production_lines": <int>, "max_risk_production_lines": <int>}

The size limits of a delivery unit (an issue or an epic lot) that /specify and
spec-check warn about: the implement-step floor and ceiling in minutes, and the
ceiling in production lines, with a lower one for a unit with a threshold row.
The block only produces warnings, and every key is optional: an absent key, or an
absent block, takes its DEFAULT below. Each value is an integer (a boolean, a
string or a float is refused); the minutes satisfy 0 <= min < max <= MINUTES_LIMIT;
both line ceilings lie in LINES_MIN..LINES_MAX, the risk one at most the other.
A key outside the four is refused. Schema v3 only.

DEFAULTS is the one place the numbers live; every other reader goes through
`--limits`:

    python3 -I .skeleton/render_delivery.py --limits <project.json>

prints `MIN=<n> MAX=<n> LINES=<n> RISK_LINES=<n>`, the defaults when the file or
the block is absent. A file that does not parse, a block that does not validate
and a block in a file whose `version` is not 3 exit 2, the problem on stderr and
nothing on stdout.

`.skeleton/render` loads this module from its own directory and hands over its
shared helpers through `bind`.
"""
import argparse
import importlib.machinery
import importlib.util
import json
import os
import sys

_fail = _require_object = _refuse_unknown = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_delivery`."""
    global _fail, _require_object, _refuse_unknown
    _fail = host["_fail"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]


BLOCK = "delivery"
DEFAULTS = {"min_implement_minutes": 45, "max_implement_minutes": 90,
            "max_production_lines": 1000, "max_risk_production_lines": 400}
MINUTES_LIMIT = 120
LINES_MIN, LINES_MAX = 50, 2000
REQUIRED_VERSION = 3
EXIT_OK, EXIT_ERROR = 0, 2


def _integer(value, path, where):
    if type(value) is not int:
        _fail(path, where, "must be an integer")
    return value


def validate_delivery(block, path):
    """The block, validated; returns the four keys, each defaulted when absent."""
    _require_object(block, path, BLOCK)
    _refuse_unknown(block, tuple(DEFAULTS), path, BLOCK)
    found = {key: _integer(block.get(key, default), path, "%s.%s" % (BLOCK, key))
             for key, default in DEFAULTS.items()}
    low, high = found["min_implement_minutes"], found["max_implement_minutes"]
    if not 0 <= low < high <= MINUTES_LIMIT:
        left_out = [key for key in ("min_implement_minutes", "max_implement_minutes") if key not in block]
        # only the ordering is fixed by setting both; a negative min or a max over the limit is its own problem
        hint = ("; the file sets %s and leaves out `%s`, which takes its default: set both" % (
            " and ".join("`%s`" % k for k in block if k.endswith("_implement_minutes")), left_out[0])) if left_out and low >= high else ""
        _fail(path, BLOCK + ".min_implement_minutes" if low >= high or low < 0 else BLOCK + ".max_implement_minutes",
              "`min_implement_minutes` %d and `max_implement_minutes` %d must satisfy 0 <= min < max <= %d%s"
              % (low, high, MINUTES_LIMIT, hint))
    for key in ("max_production_lines", "max_risk_production_lines"):
        if not LINES_MIN <= found[key] <= LINES_MAX:
            _fail(path, "%s.%s" % (BLOCK, key), "%d is outside %d..%d" % (found[key], LINES_MIN, LINES_MAX))
    if found["max_risk_production_lines"] > found["max_production_lines"]:
        _fail(path, BLOCK + ".max_risk_production_lines", "%d is over `max_production_lines` %d"
              % (found["max_risk_production_lines"], found["max_production_lines"]))
    return found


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


def limits(render, path):
    """The validated limits of project.json at `path`; the defaults when the file or the block is absent.

    Raises render.RenderError naming the file, the JSON path and the rule."""
    if not os.path.lexists(path):
        return dict(DEFAULTS)
    data = render.read_config(path)[1]
    _require_object(data, path, "(top level)")
    if BLOCK not in data:
        return dict(DEFAULTS)
    version = data.get("version")
    if type(version) is not int or version != REQUIRED_VERSION:
        _fail(path, BLOCK, "`%s` needs `version` %d, and this file is version %s: run the skeleton's "
                           "`.skeleton/sync` first" % (BLOCK, REQUIRED_VERSION, json.dumps(version)))
    return validate_delivery(data[BLOCK], path)


def limits_line(found):
    return "MIN=%d MAX=%d LINES=%d RISK_LINES=%d" % (
        found["min_implement_minutes"], found["max_implement_minutes"],
        found["max_production_lines"], found["max_risk_production_lines"])


def main(argv):
    parser = argparse.ArgumentParser(prog="render_delivery", description="Read project.json's delivery limits.")
    parser.add_argument("--limits", metavar="PROJECT_JSON", required=True)
    args = parser.parse_args(argv)
    render = _load_render()
    bind(vars(render))
    try:
        found = limits(render, args.limits)
    except render.RenderError as err:
        print("render_delivery: %s" % err, file=sys.stderr)
        return EXIT_ERROR
    print(limits_line(found))
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
