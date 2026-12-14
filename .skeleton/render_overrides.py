"""The optional `overrides` block of .skeleton/project.json: validated, never rendered.

    "overrides": {"<key>": "<value>", ...}

The few settings a project may change from the skeleton's own choice. Every key is
optional and takes its default when absent; each value is a string among the key's
VALUES. A key outside KEYS is refused, and so is a value outside its list. Schema v3 only.

KEYS is the one place the keys live, each mapping to `(default, values, rule)`:
`values` is a tuple of strings holding `default`, and `rule` is the ledger id
(.skeleton/rules.tsv) the key is bound to, or None. Each key lands with the consumer that honours it. Every reader goes
through one of three modes, exactly one per call:

    python3 -I .skeleton/render_overrides.py --get <key> <project.json>
    python3 -I .skeleton/render_overrides.py --bound <project.json>
    python3 -I .skeleton/render_overrides.py --keys

`--get` prints the key's value, or its default when the file or the block is absent; a
key outside KEYS exits 2 and is named. `--bound` prints, sorted and one per line, the
rule of every key that has one and whose value is not its default. `--keys` prints one
line per key, sorted: `<key>\t<default>\t<values joined by ,>\t<rule or ->`, and reads
no file. A file that does not parse, a block that does not validate, a block in a file
whose `version` is not 3 and a usage error exit 2, the problem on stderr behind the
prefix `render_overrides: ` and nothing on stdout.

`.skeleton/render` loads this module from its own directory and hands over its
shared helpers through `bind`.
"""
import argparse
import importlib.machinery
import importlib.util
import os
import sys

_fail = _check_version = _require_object = _refuse_unknown = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_overrides`."""
    global _fail, _check_version, _require_object, _refuse_unknown
    _fail = host["_fail"]
    _check_version = host["_check_version"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]


BLOCK = "overrides"
# key -> (default, values, rule): the ledger id the key is bound to, or None.
KEYS = {
    "terraform_binary": ("terraform", ("terraform", "tofu"), None),
    # The values mirror WORKTREE_DIRS in .claude/hooks/dangerous-actions-blocker.sh and in
    # .claude/bin/allowlist-reach; .claude/bin/lot.test.sh pins all three equal.
    "worktrees_dir": ("worktrees", ("worktrees", ".worktrees"), "worktrees-under-worktrees"),
    "recap": ("fr", ("fr", "off"), "pr-body-recap-three-sections"),
}
EXIT_OK, EXIT_ERROR = 0, 2


def validate_overrides(block, path):
    """The block, validated; returns every key of KEYS, each defaulted when absent."""
    _require_object(block, path, BLOCK)
    _refuse_unknown(block, tuple(KEYS), path, BLOCK)
    found = {}
    for key, (default, values, _rule) in KEYS.items():
        value = block.get(key, default)
        if type(value) is not str or value not in values:
            _fail(path, "%s.%s" % (BLOCK, key), "`%s` is not one of %s" % (value, ", ".join("`%s`" % v for v in values)))
        found[key] = value
    return found


def _defaults():
    return {key: default for key, (default, _values, _rule) in KEYS.items()}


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


def read(render, path):
    """The validated values of project.json at `path`; every default when the file or the block is absent.

    Raises render.RenderError naming the file, the JSON path and the rule."""
    if not os.path.lexists(path):
        return _defaults()
    data = render.read_config(path)[1]
    _require_object(data, path, "(top level)")
    if BLOCK not in data:
        return _defaults()
    _check_version(data, path)
    return validate_overrides(data[BLOCK], path)


def bound_rules(found):
    """The sorted ledger ids of the keys that have a rule and are set off their default."""
    return sorted({KEYS[key][2] for key, value in found.items() if KEYS[key][2] is not None and value != KEYS[key][0]})


def keys_lines():
    return ["%s\t%s\t%s\t%s" % (key, default, ",".join(values), rule or "-")
            for key, (default, values, rule) in sorted(KEYS.items())]


class _Parser(argparse.ArgumentParser):
    def error(self, message):
        print("render_overrides: %s" % message, file=sys.stderr)
        raise SystemExit(EXIT_ERROR)


def main(argv):
    parser = _Parser(prog="render_overrides", description="Read project.json's overrides block.")
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument("--get", nargs=2, metavar=("KEY", "PROJECT_JSON"))
    modes.add_argument("--bound", metavar="PROJECT_JSON")
    modes.add_argument("--keys", action="store_true")
    args = parser.parse_args(argv)
    if args.keys:
        lines = keys_lines()
    else:
        render = _load_render()
        bind(vars(render))
        key, path = args.get if args.get else (None, args.bound)
        if key is not None and key not in KEYS:
            print("render_overrides: unknown key `%s`" % key, file=sys.stderr)
            return EXIT_ERROR
        try:
            found = read(render, path)
        except render.RenderError as err:
            print("render_overrides: %s" % err, file=sys.stderr)
            return EXIT_ERROR
        lines = [found[key]] if key is not None else bound_rules(found)
    for line in lines:
        print(line)
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
