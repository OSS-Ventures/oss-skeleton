#!/usr/bin/env python3
"""Fail on a relative markdown link whose target does not exist on disk.

The repo's rule is that docs land in the same commit as the code
(AGENTS.md § Pipeline, step 6). A link nobody re-reads is where that rule
rots first, and it rots silently: the doc still renders, the link just leads
nowhere.

Deliberate limits:

  - File existence only, never `#anchor` resolution. GitHub's heading slugs
    would need reimplementing, and source-line anchors (`#L40-L44`) are not
    headings at all.
  - A scheme (`https:`, `mailto:`) or a root-relative path is not resolved:
    neither is a path in this tree.

A target resolving *outside* the repository fails: on GitHub it leads nowhere,
whatever happens to sit beside the clone on the machine that wrote it.

The final path component's case is checked explicitly: macOS is case-insensitive,
GitHub is not, so `os.path.exists` alone would pass a link that is dead for every
reader. Only the last component — a mis-cased *directory* still slips through.
"""

import os
import re
import subprocess
import sys
from urllib.parse import unquote

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = subprocess.run(
    ['git', 'rev-parse', '--show-toplevel'],
    capture_output=True, text=True, check=True, cwd=HERE,
).stdout.strip()

# `](<a b.md>)` first, so an angle-bracket target keeps its spaces.
LINK = re.compile(r'\]\(\s*(?:<([^>]*)>|([^)\s]+))')
SCHEME = re.compile(r'^[a-z][a-z0-9+.\-]*:', re.IGNORECASE)
FENCE = re.compile(r'^\s*(`{3,}|~{3,})(.*)$')
# `[label]: target` — a reference definition. The usage `[text][label]` carries
# no `](`, so without this a reference link's rot is invisible. Its destination
# takes the same two shapes as LINK's, angle brackets first for the same reason.
REFDEF = re.compile(r'^\s{0,3}\[[^\]]+\]:\s*(?:<([^>]*)>|(\S+))')
CODE_SPAN = re.compile(r'(`+)(?:(?!\1).)*\1')


def targets(line):
    # An inline code span is prose about markdown, not markdown: this file's own
    # AGENTS.md entry quotes `](` and was read as a link to a backtick.
    line = CODE_SPAN.sub('', line)
    ref = REFDEF.match(line)
    pairs = [ref.groups('')] if ref else LINK.findall(line)
    for angled, bare in pairs:
        target = unquote(angled or bare).split('#', 1)[0].strip()
        # A scheme (http:, mailto:, tel:) or a root-relative path is not ours.
        if not target or SCHEME.match(target) or target.startswith(('/', '#')):
            continue
        yield target


def dead_links(rel):
    """Yield `line: target` for every relative link in `rel` that resolves to nothing."""
    base = os.path.dirname(os.path.join(ROOT, rel))
    fence = None
    # errors='replace': a stray byte should not turn a link report into a
    # traceback, and a replacement char never forms a target that would resolve.
    with open(os.path.join(ROOT, rel), encoding='utf-8', errors='replace') as fh:
        for lineno, line in enumerate(fh, 1):
            marker = FENCE.match(line)
            # CommonMark: a backtick fence's info string holds no backtick, so
            # "```foo``` is inline" opens nothing and its links stay checked.
            if marker and marker.group(1)[0] == '`' and '`' in marker.group(2):
                marker = None
            if marker:
                # A fence closes only on its own character, at least as long,
                # and carrying no info string — so neither a ``` inside a ~~~
                # block nor a ``` example inside a ```` fence ends it early.
                run, rest = marker.group(1), marker.group(2)
                if fence is None:
                    fence = (run[0], len(run))
                elif fence[0] == run[0] and len(run) >= fence[1] and not rest.strip():
                    fence = None
                continue
            if fence:
                continue
            for target in targets(line):
                path = os.path.normpath(os.path.join(base, target))
                if path != ROOT and not path.startswith(ROOT + os.sep):
                    yield f'{lineno}: {target} (outside the repository)'
                    continue
                if not os.path.exists(path):
                    yield f'{lineno}: {target}'
                    continue
                parent, name = os.path.split(path)
                if name and name not in os.listdir(parent):
                    yield f'{lineno}: {target} (case mismatch on disk)'


def main():
    listing = subprocess.run(
        # `--others` because the index is not the tree: `make all` can run
        # *before* `git add`, so a doc written this session is untracked
        # and would otherwise never be checked by that run.
        # -z, so a filename with a space or a non-ASCII byte survives intact.
        ['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '*.md'],
        capture_output=True, text=True, check=True, cwd=ROOT,
    ).stdout
    # A staged deletion still lists; it is not rot, and opening it would crash.
    files = [
        f for f in listing.split('\0')
        if f and os.path.isfile(os.path.join(ROOT, f))
    ]

    dead = [
        f'{rel}:{entry}'
        for rel in files
        for entry in dead_links(rel)
    ]

    if dead:
        print(f'{len(dead)} dead relative link(s):', file=sys.stderr)
        for entry in dead:
            print(f'  {entry}', file=sys.stderr)
        return 1

    print(f'doc links: {len(files)} markdown files, every relative target resolves')
    return 0


if __name__ == '__main__':
    sys.exit(main())
