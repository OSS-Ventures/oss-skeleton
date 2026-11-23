"""The optional `docs_check` block of .skeleton/project.json: validated, never rendered.

    "docs_check": {"root_max": <int>, "outside_max": <int>,
                   "reason": "<why>", "accepted_by": "<who>", "accepted_on": "YYYY-MM-DD"}

A signed derogation from two of .claude/bin/docs-check's AGENTS.md budgets:
ROOT_MAX, the whole root file, and OUTSIDE_MAX, the bytes outside the skeleton
markers. BLOCK_MAX, the skeleton's own block, is never derogated. Every key but the two optional ones below is
required once the block is present, and no other is accepted. Each ceiling is an
integer (a boolean or a float is refused) from its docs-check default up to
CEILING_LIMIT, since a derogation raises a ceiling and never lowers one, and
`outside_max` is at most `root_max`, the outside being part of the root.
`reason` and `accepted_by` are non-blank text of at most REASON_MAX and
ACCEPTED_BY_MAX characters, through render's `check_text`, and carry no
format character (Unicode category Cf: bidi controls, zero-width characters);
`accepted_on` is a real date. Schema v3 only.

Two optional keys, for a derogation signed before they existed and for one that
wants a deadline: `expires_on`, a real date from `accepted_on` to at most
EXPIRY_MAX_DAYS days after it, and `remediation_owner`, text under the rule of
`accepted_by`. Where the ceilings are read (`--limits`, `--notice`) an
`expires_on` earlier than today is refused like any invalid block, so the
defaults hold; `validate` does not read the clock. Today is the real date, unless
DOCS_CHECK_TODAY (YYYY-MM-DD) is set together with DOCS_CHECK_TESTING=1, which
tests do; either way a clock override puts a line on stderr, and
DOCS_CHECK_TODAY alone is ignored with one.

DEFAULT_ROOT_MAX and BLOCK_MAX mirror ROOT_MAX and BLOCK_MAX in
.claude/bin/docs-check, and DEFAULT_OUTSIDE_MAX is their difference, as docs-check's
OUTSIDE_MAX is over its own literals: the render test pins the mirrors and the
two differences equal. This module is the one owner the sync asks for the ceilings
(`--defaults`), so it never reads them off docs-check by sed.

The one validator of the block, and its one reader. `.skeleton/render` loads this
module from its own directory and hands over its shared helpers through `bind`.
docs-check and `make doctor` run it on its own:

    python3 -I .skeleton/render_docs.py --limits <project.json>
    python3 -I .skeleton/render_docs.py --notice <project.json>
    python3 -I .skeleton/render_docs.py --codex-cap <.codex/config.toml>
    python3 -I .skeleton/render_docs.py --defaults

`--limits` prints `ROOT_MAX=<n> OUTSIDE_MAX=<n>`, the defaults when there is no
block; `--notice` prints the one line naming the derogation, and nothing when
there is none. An absent file is no block. A file that does not parse, a block
that does not validate, and a block in a file whose `version` is not 3 exit 2,
the problem on stderr and nothing on stdout.

`--defaults` prints the same line as `--limits` for no block, with no file read.

`--codex-cap` prints how many bytes of AGENTS.md Codex reads: a top-level
`project_doc_max_bytes` of .codex/config.toml (before the first `[table]`), or
CODEX_DEFAULT_DOC_MAX when the file or the key is absent. It is the one reader
of that number, for docs-check and the sync alike, and it reads it strictly: a
TOML decimal integer, `_` between digits allowed, no leading zero, no sign, at
most a signed 64-bit integer. Any other value exits 2 naming its line, so a
number someone meant is never read as the default. It needs no `.skeleton/render`.
"""
import argparse
import datetime
import importlib.machinery
import importlib.util
import json
import os
import re
import sys
import unicodedata

_fail = _check_text = _require_object = _refuse_unknown = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_docs_check`."""
    global _fail, _check_text, _require_object, _refuse_unknown
    _fail = host["_fail"]
    _check_text = host["check_text"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]


BLOCK = "docs_check"
BLOCK_KEYS = ("root_max", "outside_max", "reason", "accepted_by", "accepted_on")
OPTIONAL_KEYS = ("expires_on", "remediation_owner")
# A derogation lapses at most this many days after it was signed.
EXPIRY_MAX_DAYS = 180
TODAY_ENV = "DOCS_CHECK_TODAY"
TESTING_ENV = "DOCS_CHECK_TESTING"
DEFAULT_ROOT_MAX = 32768
# The skeleton block with every module on; never derogated.
BLOCK_MAX = 22000
# What a project writes outside the markers: the rest of the root budget once the
# block is at its own. The one place this subtraction is spelled for the sync.
DEFAULT_OUTSIDE_MAX = DEFAULT_ROOT_MAX - BLOCK_MAX
# Said with the outside floor: a block signed under the old default of 8000 reads as invalid.
OUTSIDE_HINT = (" (the default rose from 8000 to %d when the outside budget became ROOT_MAX minus BLOCK_MAX: "
                "raise outside_max to at least %d or delete the block; the sync refuses before writing anything)"
                % (DEFAULT_OUTSIDE_MAX, DEFAULT_OUTSIDE_MAX))
# One mebibyte: far past any AGENTS.md worth loading, small enough that a typo is caught.
CEILING_LIMIT = 1048576
REASON_MAX = 300
ACCEPTED_BY_MAX = 100
DATE_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
REQUIRED_VERSION = 3
CODEX_DEFAULT_DOC_MAX = 32768
CODEX_KEY_RE = re.compile(r"\s*project_doc_max_bytes\s*=")
TABLE_RE = re.compile(r"\s*\[")
TOML_DECIMAL_RE = re.compile(r"0|[1-9][0-9]*(_[0-9]+)*")
INT64_MAX = 2 ** 63 - 1
EXIT_OK, EXIT_ERROR = 0, 2


def _ceiling(value, floor, path, where, hint=""):
    if type(value) is not int:
        _fail(path, where, "must be an integer")
    if not floor <= value <= CEILING_LIMIT:
        # The hint is advice to raise a value: only the below-the-floor branch gets it.
        _fail(path, where, "%d is outside %d..%d: a derogation raises docs-check's default of %d, never lowers it%s"
              % (value, floor, CEILING_LIMIT, floor, hint if value < floor else ""))
    return value


def _words(value, limit, path, where):
    _check_text(value, path, where, allow_empty=False)
    for char in value:
        # A bidi control or zero-width character makes the signed text read
        # otherwise than it is written, in a diff and in docs-check's message.
        if unicodedata.category(char) == "Cf":
            _fail(path, where, "U+%04X is a format character (bidi control or zero-width), refused in signed text"
                  % ord(char))
    if not value.strip():
        _fail(path, where, "must not be blank")
    if len(value) > limit:
        _fail(path, where, "is %d characters, over the %d allowed" % (len(value), limit))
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


def validate_docs_check(block, path):
    """The block, validated; returns {root_max, outside_max, reason, accepted_by, accepted_on}."""
    _require_object(block, path, BLOCK)
    _refuse_unknown(block, BLOCK_KEYS + OPTIONAL_KEYS, path, BLOCK)
    for key in BLOCK_KEYS:
        if key not in block:
            _fail(path, BLOCK, "`%s` is required: a derogation names both ceilings, why, who and when" % key)
    root_max = _ceiling(block["root_max"], DEFAULT_ROOT_MAX, path, BLOCK + ".root_max")
    outside_max = _ceiling(block["outside_max"], DEFAULT_OUTSIDE_MAX, path, BLOCK + ".outside_max", OUTSIDE_HINT)
    if outside_max > root_max:
        _fail(path, BLOCK + ".outside_max", "%d is over `root_max` %d: the bytes outside the markers are part "
                                            "of the root file" % (outside_max, root_max))
    found = {"root_max": root_max, "outside_max": outside_max,
             "reason": _words(block["reason"], REASON_MAX, path, BLOCK + ".reason"),
             "accepted_by": _words(block["accepted_by"], ACCEPTED_BY_MAX, path, BLOCK + ".accepted_by"),
             "accepted_on": _date(block["accepted_on"], path, BLOCK + ".accepted_on")}
    if "remediation_owner" in block:
        found["remediation_owner"] = _words(block["remediation_owner"], ACCEPTED_BY_MAX, path,
                                            BLOCK + ".remediation_owner")
    if "expires_on" in block:
        found["expires_on"] = _expiry(block["expires_on"], found["accepted_on"], path)
    return found


def today():
    """Today's date; DOCS_CHECK_TODAY (YYYY-MM-DD) stands in for it only under DOCS_CHECK_TESTING=1."""
    override = os.environ.get(TODAY_ENV)
    if override and os.environ.get(TESTING_ENV) == "1":
        return datetime.date.fromisoformat(override)
    return datetime.date.today()


def clock_notice():
    """The one stderr line a clock override or a refused one owes the reader, or None."""
    override = os.environ.get(TODAY_ENV)
    if not override:
        return None
    if os.environ.get(TESTING_ENV) != "1":
        return "docs-check: %s ignored (%s=1 is not set)" % (TODAY_ENV, TESTING_ENV)
    return "docs-check: clock overridden to %s (%s)" % (override, TODAY_ENV)


def _expiry(value, accepted_on, path):
    where = BLOCK + ".expires_on"
    _date(value, path, where)
    signed = datetime.date.fromisoformat(accepted_on)
    last = datetime.date.fromisoformat(value)
    if not signed <= last <= signed + datetime.timedelta(days=EXPIRY_MAX_DAYS):
        _fail(path, where, "%s is outside %s..+%d days after `accepted_on`" % (value, accepted_on, EXPIRY_MAX_DAYS))
    return value


def refuse_expired(found, path):
    """Where the ceilings are read: a derogation past its `expires_on` is refused, the defaults holding.

    Not part of validate_docs_check: the schema must not depend on the clock, since render and the sync call it."""
    if "expires_on" in found and datetime.date.fromisoformat(found["expires_on"]) < today():
        _fail(path, BLOCK + ".expires_on", "the derogation expired on %s: remediate, or sign a new one"
              % found["expires_on"])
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


def derogation(render, path):
    """The validated block of project.json at `path`, or None when the file or the block is absent.

    Raises render.RenderError naming the file, the JSON path and the rule."""
    if not os.path.lexists(path):
        return None
    data = render.read_config(path)[1]
    _require_object(data, path, "(top level)")
    if BLOCK not in data:
        return None
    version = data.get("version")
    if type(version) is not int or version != REQUIRED_VERSION:
        _fail(path, BLOCK, "`%s` needs `version` %d, and this file is version %s: run the skeleton's "
                           "`.skeleton/sync` first" % (BLOCK, REQUIRED_VERSION, json.dumps(version)))
    return refuse_expired(validate_docs_check(data[BLOCK], path), path)


def limits_line(found):
    if found is None:
        return "ROOT_MAX=%d OUTSIDE_MAX=%d" % (DEFAULT_ROOT_MAX, DEFAULT_OUTSIDE_MAX)
    return "ROOT_MAX=%d OUTSIDE_MAX=%d" % (found["root_max"], found["outside_max"])


def notice_line(found):
    if found is None:
        return None
    extra = ""
    if "expires_on" in found:
        extra += ", expires %s" % found["expires_on"]
    if "remediation_owner" in found:
        extra += ", owner %s" % found["remediation_owner"]
    return "docs-check ceilings raised: root %d, outside %d — %s (%s, %s%s)" % (
        found["root_max"], found["outside_max"], found["reason"], found["accepted_by"], found["accepted_on"], extra)


class CodexCapError(Exception):
    """A config.toml whose project_doc_max_bytes cannot be read as a decimal integer."""


def codex_cap(path):
    """Codex's project_doc_max_bytes from the config.toml at `path`; the default when absent."""
    if not os.path.lexists(path):
        return CODEX_DEFAULT_DOC_MAX
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
    except (OSError, UnicodeDecodeError) as err:
        raise CodexCapError("%s: cannot read: %s" % (path, err))
    for number, line in enumerate(lines, 1):
        if TABLE_RE.match(line):
            break
        key = CODEX_KEY_RE.match(line)
        if not key:
            continue
        value = line[key.end():].lstrip()
        value = value[:re.search(r"\s*(#.*)?$", value).start()]
        digits = value.replace("_", "")
        # The length check comes first: int() refuses a string past its digit
        # limit with a traceback, and no value of more than 19 digits fits.
        if (not TOML_DECIMAL_RE.fullmatch(value) or len(digits) > len(str(INT64_MAX))
                or int(digits) > INT64_MAX):
            raise CodexCapError("%s line %d: %s: project_doc_max_bytes is not a plain decimal integer of at most %d"
                                % (path, number, line, INT64_MAX))
        return int(digits)
    return CODEX_DEFAULT_DOC_MAX


FALLBACK_KEY_RE = re.compile(r"\s*project_doc_fallback_filenames\s*=")


def _array_strings(text):
    """The string literals of the TOML array opening `text`, `#` comments outside strings skipped; [] if none."""
    found, depth, quote, index, current = [], 0, None, 0, ""
    while index < len(text):
        char = text[index]
        if quote:
            if char == "\\" and quote == '"':
                index += 1
            elif char == quote:
                quote = None
                found.append(current)
            else:
                current += char
        elif char in "\"'" and depth > 0:
            quote, current = char, ""
        elif char == "#":
            index = text.find("\n", index) - 1 if "\n" in text[index:] else len(text)
        elif char == "[":
            depth += 1
        elif char == "]":
            return found
        elif depth == 0 and not char.isspace():
            return []
        index += 1
    return found


def codex_fallbacks(path):
    """Codex's project_doc_fallback_filenames from `path`: a top-level array of strings, else none.

    The one reader, a plain scan rather than tomllib so every Python agrees; it stops at the first
    `[table]` line, as codex_cap does."""
    if not os.path.lexists(path):
        return []
    try:
        with open(path, encoding="utf-8") as handle:
            text = handle.read()
    except (OSError, UnicodeDecodeError):
        return []
    offset = 0
    for line in text.split("\n"):
        if TABLE_RE.match(line):
            return []
        key = FALLBACK_KEY_RE.match(line)
        if key:
            return _array_strings(text[offset + key.end():])
        offset += len(line) + 1
    return []


def main(argv):
    parser = argparse.ArgumentParser(prog="render_docs", description="Read project.json's docs_check derogation.")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--limits", metavar="PROJECT_JSON")
    mode.add_argument("--notice", metavar="PROJECT_JSON")
    mode.add_argument("--defaults", action="store_true")
    mode.add_argument("--codex-cap", metavar="CONFIG_TOML")
    mode.add_argument("--codex-fallbacks", metavar="CONFIG_TOML")
    args = parser.parse_args(argv)
    if args.defaults:
        print(limits_line(None))
        return EXIT_OK
    if args.codex_cap:
        try:
            print(codex_cap(args.codex_cap))
        except CodexCapError as err:
            print("render_docs: %s" % err, file=sys.stderr)
            return EXIT_ERROR
        return EXIT_OK
    if args.codex_fallbacks:
        for name in codex_fallbacks(args.codex_fallbacks):
            print(name)
        return EXIT_OK
    render = _load_render()
    bind(vars(render))
    notice = clock_notice()
    if notice:
        print(notice, file=sys.stderr)
    try:
        found = derogation(render, args.limits or args.notice)
    except render.RenderError as err:
        print("render_docs: %s" % err, file=sys.stderr)
        return EXIT_ERROR
    if args.limits:
        print(limits_line(found))
    elif found is not None:
        print(notice_line(found))
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
