"""The AGENTS.md ceilings and Codex's read limit: the one owner the sync and docs-check ask.

The signed `docs_check` exception is retired (docs/decisions/2026-11-24-docs-check-exception-retired.md):
`.skeleton/render` refuses the key by name, and this module no longer reads project.json.

DEFAULT_ROOT_MAX and BLOCK_MAX mirror ROOT_MAX and BLOCK_MAX in
.claude/bin/docs-check, and DEFAULT_OUTSIDE_MAX is their difference, as docs-check's
OUTSIDE_MAX is over its own literals: the render test pins the mirrors and the
two differences equal. This module is the one owner the sync asks for the ceilings
(`--defaults`), so it never reads them off docs-check by sed.

It runs on its own, and needs no `.skeleton/render`:

    python3 -I .skeleton/render_docs.py --defaults
    python3 -I .skeleton/render_docs.py --codex-cap <.codex/config.toml>
    python3 -I .skeleton/render_docs.py --codex-fallbacks <.codex/config.toml>

`--defaults` prints `ROOT_MAX=<n> OUTSIDE_MAX=<n>`.

`--codex-cap` prints how many bytes of AGENTS.md Codex reads: a top-level
`project_doc_max_bytes` of .codex/config.toml (before the first `[table]`), or
CODEX_DEFAULT_DOC_MAX when the file or the key is absent. It is the one reader
of that number, for docs-check and instruction-sizes.py alike, and it reads it strictly: a
TOML decimal integer, `_` between digits allowed, no leading zero, no sign, at
most a signed 64-bit integer. Any other value exits 2 naming its line, so a
number someone meant is never read as the default.
"""
import argparse
import os
import re
import sys

DEFAULT_ROOT_MAX = 32768
# The skeleton block with every module on.
BLOCK_MAX = 16000
# What a project writes outside the markers: the rest of the root budget once the
# block is at its own. The one place this subtraction is spelled for the sync.
DEFAULT_OUTSIDE_MAX = DEFAULT_ROOT_MAX - BLOCK_MAX
CODEX_DEFAULT_DOC_MAX = 32768
CODEX_KEY_RE = re.compile(r"\s*project_doc_max_bytes\s*=")
TABLE_RE = re.compile(r"\s*\[")
TOML_DECIMAL_RE = re.compile(r"0|[1-9][0-9]*(_[0-9]+)*")
INT64_MAX = 2 ** 63 - 1
EXIT_OK, EXIT_ERROR = 0, 2


def limits_line():
    return "ROOT_MAX=%d OUTSIDE_MAX=%d" % (DEFAULT_ROOT_MAX, DEFAULT_OUTSIDE_MAX)


class CodexCapError(Exception):
    """A config.toml that cannot be read, or whose project_doc_max_bytes is not a decimal integer."""


def _statement_lines(lines):
    """(number, line) of each line that begins a TOML statement: not a continuation of a multi-line
    array, inline table or string, so a `[1],` row of an earlier value is never taken for a table header."""
    depth, multiline = 0, None
    for number, line in enumerate(lines, 1):
        if depth == 0 and multiline is None:
            yield number, line
        index = 0
        while index < len(line):
            if multiline:
                # Only a basic (""") string has escapes: \" and \\ never close it.
                if multiline == '"""' and line[index] == "\\":
                    index += 2
                elif line.startswith(multiline, index):
                    index, multiline = index + 3, None
                else:
                    index += 1
                continue
            char = line[index]
            if char == "#":
                break
            if line.startswith(('"""', "'''"), index):
                multiline = line[index:index + 3]
                index += 3
                continue
            if char == '"':
                index += 1
                while index < len(line) and line[index] != '"':
                    index += 2 if line[index] == "\\" else 1
            elif char == "'":
                end = line.find("'", index + 1)
                index = end if end >= 0 else len(line)
            elif char in "[{":
                depth += 1
            elif char in "]}":
                depth = max(0, depth - 1)
            index += 1


def codex_cap(path):
    """Codex's project_doc_max_bytes from the config.toml at `path`; the default when absent."""
    if not os.path.lexists(path):
        return CODEX_DEFAULT_DOC_MAX
    try:
        with open(path, encoding="utf-8") as handle:
            lines = handle.read().split("\n")
    except (OSError, UnicodeDecodeError) as err:
        raise CodexCapError("%s: cannot read: %s" % (path, err))
    for number, line in _statement_lines(lines):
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
    except (OSError, UnicodeDecodeError) as err:
        raise CodexCapError("%s: cannot read: %s" % (path, err))
    lines = text.split("\n")
    starts = [0]
    for line in lines:
        starts.append(starts[-1] + len(line) + 1)
    for number, line in _statement_lines(lines):
        if TABLE_RE.match(line):
            return []
        key = FALLBACK_KEY_RE.match(line)
        if key:
            return _array_strings(text[starts[number - 1] + key.end():])
    return []


def main(argv):
    parser = argparse.ArgumentParser(prog="render_docs", description="The AGENTS.md ceilings and Codex's read limit.")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--defaults", action="store_true")
    mode.add_argument("--codex-cap", metavar="CONFIG_TOML")
    mode.add_argument("--codex-fallbacks", metavar="CONFIG_TOML")
    args = parser.parse_args(argv)
    if args.defaults:
        print(limits_line())
        return EXIT_OK
    if args.codex_cap:
        try:
            print(codex_cap(args.codex_cap))
        except CodexCapError as err:
            print("render_docs: %s" % err, file=sys.stderr)
            return EXIT_ERROR
        return EXIT_OK
    try:
        names = codex_fallbacks(args.codex_fallbacks)
    except CodexCapError as err:
        print("render_docs: %s" % err, file=sys.stderr)
        return EXIT_ERROR
    for name in names:
        print(name)
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
