#!/usr/bin/env python3
"""The plain French recap every issue and pull request body opens with (AGENTS.md pipeline step 9): its
one validator. `spec-check` and the agents-eval grader `file_recap` load this module by path and call
validate(); the `specify` skill runs the command line on its body files before anything is filed.

  validate(body, profile, lots=())   a Verdict(problems, legacy); profile is `pr`, `issue` or `epic`
  MISSING, MALFORMED                 the two problem codes, `recap-missing` and `recap-malformed`

  recap.py --profile <pr|issue|epic> <file>...
      one line per problem on stderr, `recap: <file>: <code>: <message>`, and for a body written before
      the recap format, `recap: <file>: warning recap-legacy: <message>`; exit 0 no problem, 1 a problem,
      2 usage or an unreadable file. An epic's lots are read off its own `## Tasks`.

The grammar mirrors Maestro's `run.CheckRecapSection` (OSS-Ventures/oss-maestro, internal/run/recap.go);
the epic profile is this repository's extension, which Maestro does not read yet. A change to one is a
change to the other. Stdlib only, no I/O in validate(), nothing runs on import.
"""
import collections
import importlib.machinery
import importlib.util
from pathlib import Path
import re
import sys

MISSING = "recap-missing"
MALFORMED = "recap-malformed"
HEADING = "## Récap en français"
# A body written before the recap format, in the English-then-French layout: accepted, with a warning.
LEGACY_HEADING = re.compile(r"^## 🇫🇷 Français[ \t]*$")
SECTION_END = "## "
PR_LABELS = ("Ce que ça change", "Pourquoi", "Comment le voir", "À savoir")
ISSUE_LABELS = ("Pourquoi", "Ce que ça fera", "Comment on saura que c'est fait", "À savoir")
LOTS_LABEL = "Lots"
PROFILES = {"pr": PR_LABELS, "issue": ISSUE_LABELS, "epic": ISSUE_LABELS + (LOTS_LABEL,)}
BUDGET = (4, 8)
FALLBACK_LABEL = "Récap indisponible"

# The label and its separator, in one place: before the colon exactly one plain space or one no-break space
# (U+00A0, U+202F), after it exactly one plain space and then the text.
BULLET = re.compile(r"^- \*\*(?P<label>[^*]+)\*\*(?P<rest>.*)$")
FALLBACK = re.compile(r"^%s(?P<rest>.*)$" % re.escape(FALLBACK_LABEL))
FENCE = re.compile(r"^ {0,3}(?P<run>`{3,}|~{3,})(?P<info>.*)$")
SEPARATOR = re.compile(r"^[ \u00a0\u202f]:(?: (?P<text>\S.*))?$")
# An epic's lot line, under its `Lots` bullet: `  - #12 — what it builds`. Outside the line budget.
LOT_LINE = re.compile(r"^ {2,4}- #(?P<number>\d+) — \S")
# The one optional snapshot line, `*…*` and nothing else, last.
SNAPSHOT = re.compile(r"^\*(?![*\s])(?:.*[^*\s])?\*$")

Verdict = collections.namedtuple("Verdict", "problems legacy")


def separated(rest):
    """(the text after the label, or None when the separator is not the grammar's). The text may be ''."""
    match = SEPARATOR.match(rest)
    if not match:
        return None
    return match.group("text") or ""


def section_lines(lines):
    """The lines after the heading, up to the next level-2 heading or the end, right-trimmed."""
    found = []
    for line in lines[1:]:
        if line.startswith(SECTION_END):
            break
        found.append(line.rstrip())
    return found


def plain_problems(content):
    """'Plain' is checked only as: no heading line, and no backtick."""
    found = []
    if any(line.startswith("#") for line in content):
        found.append((MALFORMED, "the recap holds a heading line; it is plain text"))
    if any("`" in line for line in content):
        found.append((MALFORMED, "the recap holds a backtick; it is plain text"))
    return found


def fallback_problems(content):
    """A PR whose recap could not be written: one `Récap indisponible : <reason>` line and nothing else."""
    text = separated(FALLBACK.match(content[0]).group("rest"))
    found = []
    if not text:
        found.append((MALFORMED, "the fallback line must read `%s : <reason>`, with a reason" % FALLBACK_LABEL))
    if len(content) > 1:
        found.append((MALFORMED, "the fallback line must stand alone in the recap"))
    return found


def line_problem(line, profile):
    """(the label of a well-formed bullet or None, a problem or None) for one top-level line."""
    match = BULLET.match(line)
    if not match:
        if profile != "pr" and FALLBACK.match(line):
            return None, (MALFORMED, "`%s` is for a pull request only; an issue carries the recap" % FALLBACK_LABEL)
        return None, (MALFORMED, "a line that is not a bullet `- **<Label>** : <text>` (`%s`)" % line.strip()[:60])
    label, text = match.group("label"), separated(match.group("rest"))
    if text is None:
        return label, (MALFORMED, "the bullet `%s` is not followed by ` : ` (one space or no-break space, a colon, "
                                  "one space)" % label[:40])
    if not text and label != LOTS_LABEL:
        return label, (MALFORMED, "the bullet `%s` has no text" % label[:40])
    return label, None


def bullet_problems(content, profile, lots):
    """The labels, their order, the snapshot, the budget and an epic's lot lines."""
    found, labels, numbers = [], [], []
    budget, snapshot, in_lots = 0, False, False
    for line in content:
        lot = LOT_LINE.match(line)
        if lot and profile == "epic" and in_lots and not snapshot:
            numbers.append(int(lot.group("number")))
            continue
        budget += 1
        in_lots = False
        if snapshot:
            found.append((MALFORMED, "the snapshot line `*…*` must be the recap's last line"))
        if SNAPSHOT.match(line):
            if snapshot:
                found.append((MALFORMED, "the recap holds more than one snapshot line"))
            snapshot = True
            continue
        if lot:
            found.append((MALFORMED, "a lot line `  - #<n> — <text>` belongs under an epic's `%s` bullet" % LOTS_LABEL))
            continue
        label, problem = line_problem(line, profile)
        if problem:
            found.append(problem)
        if label is not None:
            labels.append(label)
            in_lots = label == LOTS_LABEL
    expected = PROFILES[profile]
    if tuple(labels) != expected:
        found.append((MALFORMED, "the labels must be exactly %s, in that order (found %s)"
                      % (" / ".join(expected), " / ".join(labels) or "none")))
    if not BUDGET[0] <= budget <= BUDGET[1]:
        found.append((MALFORMED, "the recap holds %d lines; it holds %d to %d" % (budget, BUDGET[0], BUDGET[1])))
    missing = [n for n in dict.fromkeys(lots) if n not in numbers]
    extra = [n for n in dict.fromkeys(numbers) if n not in lots]
    repeated = [n for n in dict.fromkeys(numbers) if numbers.count(n) > 1]
    if profile == "epic" and extra:
        found.append((MALFORMED, "the `%s` bullet names %s, which `## Tasks` does not" % (LOTS_LABEL, ", ".join("#%d" % n for n in extra))))
    if repeated:
        found.append((MALFORMED, "the `%s` bullet names %s more than once" % (LOTS_LABEL, ", ".join("#%d" % n for n in repeated))))
    if missing:
        found.append((MALFORMED, "the `%s` bullet has no line for %s" % (LOTS_LABEL, ", ".join("#%d" % n for n in missing))))
    return found


def validate(body, profile, lots=()):
    """A Verdict: `problems`, a tuple of (code, message), and `legacy`, True for a body that predates the recap
    (it has a `## 🇫🇷 Français` heading and no recap), which is accepted with no problem. `lots` is the issue
    numbers an epic names, each owed a lot line; ignored for another profile."""
    if profile not in PROFILES:
        raise ValueError("unknown recap profile %r" % profile)
    lines = (body or "").replace("\r\n", "\n").replace("\r", "\n").split("\n")
    if lines[0].rstrip() != HEADING:
        if any(LEGACY_HEADING.match(line) for line in unfenced(lines)):
            return Verdict((), True)
        if any(line.rstrip() == HEADING for line in lines):
            return Verdict(((MALFORMED, "`%s` must be the body's very first line" % HEADING),), False)
        return Verdict(((MISSING, "the body does not open with `%s`" % HEADING),), False)
    content = [line for line in section_lines(lines) if line.strip()]
    found = plain_problems(content)
    if profile == "pr" and content and FALLBACK.match(content[0]):
        return Verdict(tuple(found + fallback_problems(content)), False)
    return Verdict(tuple(found + bullet_problems(content, profile, lots if profile == "epic" else ())), False)


def unfenced(lines):
    """The lines outside ``` and ~~~ code fences, so a quoted old-format heading is not the body's own.

    CommonMark's fences: an opener is indented at most three spaces; a closer is the opener's
    character, at least as long, and nothing after it but spaces; a backtick run followed by a
    backtick is text.
    """
    fence = None
    for line in lines:
        mark = FENCE.match(line)
        if mark and mark.group("run")[0] == "`" and "`" in mark.group("info"):
            mark = None  # a backtick fence's info string holds no backtick: this line is text
        if fence is None and mark:
            fence = mark.group("run")
        elif fence is not None and mark and mark.group("run")[0] == fence[0] \
                and len(mark.group("run")) >= len(fence) and not mark.group("info").strip():
            fence = None
        elif fence is None:
            yield line


def epic_lots(body):
    """The lots an epic's `## Tasks` names, read by agent-issue-brief, loaded by path: the command line's only."""
    path = Path(__file__).resolve().parent.parent / "agent-issue-brief"
    loader = importlib.machinery.SourceFileLoader("agent_issue_brief", str(path))
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(module)
    return list(module.task_hints(body))


def main(args):
    if len(args) < 3 or args[0] != "--profile" or args[1] not in PROFILES:
        print("recap: usage: recap.py --profile <pr|issue|epic> <file>...", file=sys.stderr)
        return 2
    profile, refused = args[1], False
    for name in args[2:]:
        try:
            body = Path(name).read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as error:
            print("recap: %s: unreadable: %s" % (name, error), file=sys.stderr)
            return 2
        verdict = validate(body, profile, epic_lots(body) if profile == "epic" else ())
        if verdict.legacy:
            # The command line only ever checks a body being written now; the old format is accepted only on an
            # issue already filed, which spec-check reads and warns about.
            print("recap: %s: %s: the old English-then-French format; a body written now opens with `%s`"
                  % (name, MISSING, HEADING), file=sys.stderr)
            refused = True
        for code, message in verdict.problems:
            print("recap: %s: %s: %s" % (name, code, message), file=sys.stderr)
            refused = True
    return 1 if refused else 0


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.exit(main(sys.argv[1:]))
