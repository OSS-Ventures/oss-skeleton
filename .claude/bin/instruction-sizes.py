"""Instruction-size measurements for .claude/bin/docs-check: what each agent pays to read a project's instructions.

    python3 -I instruction-sizes.py <repo root> <warn|report> <Codex bytes, or - to read the config>

`warn` prints one line per finding (docs-check turns each into a FAIL, or a WARN
under INSTRUCTION_CHECKS_ENFORCE=0); `report` prints the numbers behind them.
Reading never raises: a file or a git call that fails is itself a finding.

  chain      Codex reads one file per directory, root -> directory, under one
             byte budget (the override, else AGENTS.md, else a fallback name)
  on-demand  .claude/rules/**/*.md and nested CLAUDE.md / AGENTS.md, @imports
             expanded to four hops: over 40,000 characters or 200 lines
  nested     Claude Code reads a subdirectory AGENTS.md only through a
             CLAUDE.md that imports it
  unattended every skeleton-owned SKILL.md under .claude/skills and .agents/skills
             (the `owned-files --manifest` list) carries `**Unattended run:**`
             before its first `## ` heading and names "unattended run" in its
             description (docs/agent-loop.md § Unattended runs), and a description
             of at most 1024 characters; a project's own skills are not judged
"""
import json
import os
import re
import subprocess
import sys

ON_DEMAND_CHARS, ON_DEMAND_LINES, IMPORT_HOPS = 40000, 200, 4
CODEX_DEFAULT = 32768  # Codex's default project_doc_max_bytes
# Directories the project did not write, skipped in the git listing and in the walk alike (a tracked
# vendor/ carries other projects' instruction files, and a tracked tree cannot be ignored). Third-party
# wherever they sit:
ANY_DEPTH = {"node_modules", "vendor", ".venv", ".git"}
# Build outputs and worktrees, skipped only as the first path segment (tools/build/ is the project's own):
ROOT_ONLY = {"worktrees", "build", "dist", "target"}
# Never skipped under these first segments: the project's own agent configuration.
NEVER_SKIPPED_UNDER = {".claude", ".codex"}


def skipped_dirs(dirs):
    """Whether a file under these directory segments (relative to the root) is left out of every size check."""
    if dirs and dirs[0] in NEVER_SKIPPED_UNDER:
        return False
    return bool(ANY_DEPTH.intersection(dirs)) or bool(dirs and dirs[0] in ROOT_ONLY)
SPECIAL_DIRS = NEVER_SKIPPED_UNDER  # their AGENTS.md is not a subtree instruction file
CODEX_NAMES = ["AGENTS.override.md", "AGENTS.md"]
FIXED_NAMES = {"AGENTS.md", "AGENTS.override.md", "CLAUDE.md"}
IMPORT_RE = re.compile(r"(?:^|(?<=\s))@([^\s`]+)")

root = mode = cap = None
problems = {}


def problem(key, message):
    problems.setdefault(key, message)


def size_of(rel):
    try:
        return os.path.getsize(os.path.join(root, rel))
    except OSError as err:
        problem(rel, "unreadable %s: %s" % (rel, err))
        return 0


def read(rel):
    try:
        with open(os.path.join(root, rel), encoding="utf-8", errors="replace") as handle:
            return handle.read()
    except OSError as err:
        problem(rel, "unreadable %s: %s" % (rel, err))
        return ""


def fallback_names():
    """project_doc_fallback_filenames, through render_docs.py: the one reader of .codex/config.toml."""
    if not os.path.lexists(os.path.join(root, ".codex/config.toml")):
        return []
    reader = os.path.join(root, ".skeleton/render_docs.py")
    try:
        run = subprocess.run([sys.executable, "-I", reader, "--codex-fallbacks", os.path.join(root, ".codex/config.toml")],
                             capture_output=True, text=True)
    except OSError as err:
        run = None
        problem("fallbacks", "fallback filenames not read (%s)" % err)
    if run is not None and run.returncode != 0:
        problem("fallbacks", "fallback filenames not read: render_docs.py --codex-fallbacks exited %d" % run.returncode)
    return run.stdout.split("\n") if run is not None and run.returncode == 0 and run.stdout.strip() else []


def is_candidate(rel, fallbacks):
    name = os.path.basename(rel)
    return name in FIXED_NAMES or name in fallbacks or (rel.startswith(".claude/rules/") and name.endswith(".md"))


def git_files():
    """Tracked and untracked-but-not-ignored files, as docs-check lists them; None where git cannot say."""
    try:
        run = subprocess.run(["git", "-C", root, "ls-files", "-z", "--cached", "--others", "--exclude-standard"],
                             capture_output=True)
    except OSError as err:
        run = None
        if os.path.exists(os.path.join(root, ".git")):
            problem("git", "git not run (%s), so a directory walk stands in for git ls-files" % err)
    if run is not None and run.returncode != 0 and os.path.exists(os.path.join(root, ".git")):
        problem("git", "git ls-files failed (exit %d), so a directory walk stands in for it" % run.returncode)
    if run is None or run.returncode != 0:
        return None
    return [os.fsdecode(p) for p in run.stdout.split(b"\0") if p]


def walked_files():
    """Without git: every file, skipping ANY_DEPTH names at any depth, ROOT_ONLY names at the root and nothing under .claude/ or .codex/, and a directory it cannot read is a problem."""
    def refused(err):
        problem(err.filename, "unreadable %s: %s" % (os.path.relpath(err.filename, root), err.strerror))
    for here, dirs, files in os.walk(root, onerror=refused):
        here_parts = [] if here == root else os.path.relpath(here, root).split(os.sep)
        dirs[:] = sorted(d for d in dirs if not skipped_dirs(here_parts + [d]))
        for name in sorted(files):
            yield os.path.relpath(os.path.join(here, name), root)


def instruction_files(fallbacks):
    """The candidate files of the project: one derivation, git's when it can give it, never inside a skipped directory."""
    listed = git_files()
    found = listed if listed is not None else walked_files()
    return [p for p in found if not skipped_dirs(p.split("/")[:-1]) and is_candidate(p, fallbacks)
            and os.path.lexists(os.path.join(root, p))]


def direct_imports(rel):
    """The existing files `rel` imports with @path, as Claude Code reads them: not in code spans or fences."""
    fenced = False
    for line in read(rel).split("\n"):
        fenced ^= line.lstrip().startswith("```")
        if fenced:
            continue
        for found in IMPORT_RE.finditer(re.sub(r"`[^`]*`", "", line)):
            nxt = os.path.normpath(os.path.join(os.path.dirname(rel), found.group(1).rstrip(".,;:)")))
            if os.path.isfile(os.path.join(root, nxt)):
                yield nxt


def reached(rel, depth=0, trail=()):
    """`rel`, then every file it imports, up to IMPORT_HOPS hops; a cycle ends where it closes."""
    yield rel
    if depth >= IMPORT_HOPS:
        return
    for nxt in direct_imports(rel):
        if nxt not in trail + (rel,):
            yield from reached(nxt, depth + 1, trail + (rel,))


def expand(rel):
    out = ""
    for part in reached(rel):
        out += ("\n" if out and not out.endswith("\n") else "") + read(part)
    return out


def line_count(text):
    return text.count("\n") + (1 if text and not text.endswith("\n") else 0)


def codex_docs(paths, fallbacks):
    """directory -> the one file Codex reads there; an empty file is skipped."""
    have = {}
    for rel in paths:
        have.setdefault(os.path.dirname(rel), {})[os.path.basename(rel)] = rel
    chosen = {}
    for d, names in have.items():
        pick = next((names[n] for n in CODEX_NAMES + fallbacks if n in names and size_of(names[n]) > 0), None)
        if pick:
            chosen[d] = pick
    return chosen


def is_special(rel):
    return rel.split("/")[0] in SPECIAL_DIRS


def chains(docs):
    """(directory, [(file, bytes, cumulative)]) for the root and each directory with a Codex file."""
    for d in sorted(docs):
        if d != "" and is_special(d + "/"):
            continue
        parts = d.split("/") if d else []
        steps = [""] + ["/".join(parts[:i + 1]) for i in range(len(parts))]
        total, rows = 0, []
        for step in dict.fromkeys(steps):
            if step in docs:
                total += size_of(docs[step])
                rows.append((docs[step], size_of(docs[step]), total))
        yield d, rows


def plural(n, word):
    return "%d %s" % (n, word if n == 1 else word + "s")


def warn_chain(docs):
    seen = set()
    for d, rows in chains(docs):
        hit = next((row for row in rows if row[2] > cap), None)
        if hit and hit[0] not in seen:
            seen.add(hit[0])
            yield ("chain %s: %d bytes along root -> %s against the %d bytes Codex reads; it cuts %s from here on"
                   % (hit[0], hit[2], d or "root", cap, plural(hit[2] - cap, "byte")))


def nested_agents(paths):
    return [p for p in paths if "/" in p and os.path.basename(p) == "AGENTS.md"]


def on_demand(paths):
    rules = [p for p in paths if p.startswith(".claude/rules/") and p.endswith(".md")]
    nested = [p for p in paths if "/" in p and os.path.basename(p) in ("CLAUDE.md", "AGENTS.md")
              and not p.startswith(".claude/rules/") and not (p in nested_agents(paths) and is_special(p))]
    return sorted(set(rules + nested))


def warn_on_demand(rels):
    for rel in rels:
        text = expand(rel)
        if len(text) > ON_DEMAND_CHARS:
            yield ("on-demand %s: %d characters, limit %d: Claude Code's limit for an on-demand file "
                   "(200K-context window); split it" % (rel, len(text), ON_DEMAND_CHARS))
        if line_count(text) > ON_DEMAND_LINES:
            yield ("on-demand %s: %d lines, limit %d: Claude Code's stated target; split it"
                   % (rel, line_count(text), ON_DEMAND_LINES))


def imported_by_sibling(rel):
    """Whether the CLAUDE.md beside `rel` reaches it by an import, or is a link to it."""
    claude = os.path.join(os.path.dirname(rel), "CLAUDE.md")
    if not os.path.lexists(os.path.join(root, claude)):
        return False
    if os.path.realpath(os.path.join(root, claude)) == os.path.realpath(os.path.join(root, rel)):
        return True
    return rel in reached(claude)


def warn_nested(paths):
    for rel in nested_agents(paths):
        if not is_special(rel) and not imported_by_sibling(rel):
            yield ("nested %s: no CLAUDE.md beside it imports it with `@AGENTS.md`, so Claude Code never reads it "
                   "(it reads a subdirectory AGENTS.md only through CLAUDE.md)" % rel)


def warn_unreadable():
    for key in sorted(problems):
        yield problems[key]


def sections(text):
    parts, name, fenced = {}, "(before the first ##)", False
    for line in text.splitlines(keepends=True):
        fenced ^= line.lstrip().startswith("```")
        if line.startswith("## ") and not fenced:
            name = line[3:].strip()
        parts.setdefault(name, [0, 0])
        parts[name][0] += len(line.encode("utf-8"))
        parts[name][1] += 1
    return sorted(parts.items(), key=lambda kv: -kv[1][0])


def ratio(measured, limit):
    return measured / limit if limit else float("inf") if measured else 0.0


def report(paths, docs):
    text = read("AGENTS.md") if "AGENTS.md" in paths else ""
    nbytes = len(text.encode("utf-8"))
    nearest = [(ratio(nbytes, cap), "AGENTS.md", "%d of %d bytes Codex reads" % (nbytes, cap))]
    print("Root AGENTS.md: %d bytes, %d lines (Codex reads %d)" % (nbytes, line_count(text), cap))
    print("  by H2 section, largest first:\n    %8s %6s  %s" % ("bytes", "lines", "heading"))
    for name, (size, lines) in sections(text):
        print("    %8d %6d  %s" % (size, lines, name))
    print("\nChain along root -> directory (Codex's one %d-byte budget):" % cap)
    for d, rows in chains(docs):
        for rel, size, total in rows:
            print("  %-50s %8d %8d cumulative" % (rel, size, total))
        if rows:
            nearest.append((ratio(rows[-1][2], cap), rows[-1][0], "%d of %d bytes along its chain" % (rows[-1][2], cap)))
    print("\nOn-demand files (characters and lines, @imports expanded):")
    for rel in on_demand(paths):
        body = expand(rel)
        print("  %-50s %8d %6d" % (rel, len(body), line_count(body)))
        nearest.append((ratio(len(body), ON_DEMAND_CHARS), rel, "%d of %d characters" % (len(body), ON_DEMAND_CHARS)))
        nearest.append((ratio(line_count(body), ON_DEMAND_LINES), rel, "%d of %d lines" % (line_count(body), ON_DEMAND_LINES)))
    for rel in nested_agents(paths):
        if is_special(rel):
            print("  exempt (not a subtree instruction file): %s" % rel)
    best, name, what = max(nearest)
    print("\nNearest to a limit: %s, %s (%s)" % (name, what, "over" if best == float("inf") else "%d%%" % (best * 100)))
    for found in warn_unreadable():
        print(found)


def shared_cap():
    """Codex's project_doc_max_bytes through render_docs.py, the one reader (it validates; 0 and 19 digits pass)."""
    reader = os.path.join(root, ".skeleton/render_docs.py")
    if not os.path.isfile(os.path.join(root, ".codex/config.toml")):
        return CODEX_DEFAULT
    run = subprocess.run([sys.executable, "-I", reader, "--codex-cap", os.path.join(root, ".codex/config.toml")],
                         capture_output=True, text=True)
    return int(run.stdout) if run.returncode == 0 and re.fullmatch(r"[0-9]{1,19}", run.stdout.strip()) else CODEX_DEFAULT


UNATTENDED_LINE = "**Unattended run:**"
DESC_MAX = 1024  # Claude Code truncates a skill description past this many characters
SKILL_GLOBS = (".claude/skills", ".agents/skills")


def skill_files():
    """Every SKILL.md the two skill trees hold, project's own included."""
    found = []
    for tree in SKILL_GLOBS:
        base = os.path.join(root, tree)
        for name in (sorted(os.listdir(base)) if os.path.isdir(base) else []):
            if os.path.isfile(os.path.join(base, name, "SKILL.md")):
                found.append("%s/%s/SKILL.md" % (tree, name))
    return found


def owned_skills():
    """The skill files the manifest marks skeleton-owned: a project's own are never judged.

    The manifest list works with or without a lock. When it cannot be had, nothing is judged and the
    failure is itself a finding, so a broken listing never reads as a pass."""
    found = skill_files()
    if not found:
        return []
    run = subprocess.run(["bash", ".github/scripts/owned-files", "--manifest"], cwd=root, capture_output=True, text=True)
    if run.returncode != 0:
        problem("unattended-list", "the owned files could not be listed (owned-files --manifest exit %d: %s), so no skill "
                "was checked for its %s line" % (run.returncode, (run.stderr.strip().splitlines() or ["no message"])[-1], UNATTENDED_LINE))
        return []
    owned = set(run.stdout.split("\n"))
    return [rel for rel in found if rel in owned]


def decoded_description(desc, rel):
    """The description as Claude Code reads it, so equivalent YAML forms get one verdict: a folded or literal
    block joined with spaces and trimmed, a quoted value without its quotes. A plain scalar that YAML cannot
    parse (": " or " #" inside it) is a finding of its own."""
    if not desc:
        return ""
    lines = [part.strip() for part in desc.group(2).split("\n") if part.strip()]
    text = " ".join(lines)
    if desc.group(1):
        return text
    if len(text) > 1 and text[0] == text[-1] == '"':
        try:
            return json.loads(text)  # \uXXXX, \n, \" and \\ read as YAML reads them
        except ValueError:
            return text[1:-1]
    if len(text) > 1 and text[0] == text[-1] == "'":
        return text[1:-1].replace("''", "'")
    if ": " in text:
        problem("desc-yaml:" + rel, "%s: its description is a plain YAML scalar containing \": \", which is not valid YAML: "
                "quote it or fold it with >" % rel)
    elif " #" in text:
        problem("desc-yaml:" + rel, "%s: its description has ' #', which YAML reads as a comment: the rest is dropped" % rel)
    return text


def check_unattended(rels):
    """A skeleton-owned skill says what an unattended run does: the line before its first ## heading and a
    description clause (docs/agent-loop.md § Unattended runs)."""
    for rel in rels:
        parts = re.match(r"---\n(.*?)\n---\n(.*)", read(rel), re.S)
        front, body = parts.groups() if parts else ("", read(rel))
        desc = re.search(r"^description:[ \t]*((?:>|\|)[-+]?)?(.*(?:\n[ \t]+.*)*)", front, re.M)
        text = decoded_description(desc, rel)
        if UNATTENDED_LINE not in body.partition("\n## ")[0]:
            problem("unattended:" + rel, "%s has no %s line before its first ## heading (docs/agent-loop.md § Unattended runs)" % (rel, UNATTENDED_LINE))
        if "unattended run" not in text.lower():
            problem("unattended-desc:" + rel, "%s: its description does not say \"unattended run\" (docs/agent-loop.md § Unattended runs)" % rel)
        if len(text) > DESC_MAX:
            problem("desc-length:" + rel, "%s: its description is %d characters, over the %d a skill description may hold" % (rel, len(text), DESC_MAX))


def main(argv):
    global root, mode, cap
    if len(argv) != 3:
        print("usage: instruction-sizes.py <root> <report|warn|...> <cap|->", file=sys.stderr)
        return 2
    root, mode = argv[0], argv[1]
    cap = shared_cap() if argv[2] == "-" else int(argv[2])
    fallbacks = fallback_names()
    paths = instruction_files(fallbacks)
    docs = codex_docs(paths, fallbacks)
    if mode == "report":
        report(paths, docs)
        return 0
    found = list(warn_chain(docs)) + list(warn_on_demand(on_demand(paths))) + list(warn_nested(paths))
    check_unattended(owned_skills())
    for line in found + list(warn_unreadable()):
        print(line)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
