#!/usr/bin/env bash
# Tests for .github/agent-issue-brief: the readers of a Maestro-shaped issue body,
# each called directly as a module. Hermetic: no network, no gh.
# Run: bash .github/agent-issue-brief.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BRIEF=${BRIEF:-$HERE/agent-issue-brief}
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
eq() { [ "$1" = "$2" ]; }
fails() { ! "$@"; }

# call <python expression over `b`, the module>: prints its value; the module is
# loaded by path under python3 -I, as the lane's scripts load it.
call() {
    (cd "$TMP" && python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("b", sys.argv[1])
b = type(sys)("b")
loader.exec_module(b)
print(eval(sys.argv[2]))' "$BRIEF" "$@")
}

echo "agent-issue-brief section / owned_paths"
check "section reads the first anchored heading only, to the next one of its level" \
    eq "$(call 'b.section("## A\nx\n## B\ny\n## A\nz", "A", 2)')" "['x']"
check "…and a deeper heading does not end a level-2 section" \
    eq "$(call 'b.section("## A\nx\n### s\ny\n## B", "A", 2)')" "['x', '### s', 'y']"
check "owned_paths strips one backtick pair and nothing else" \
    eq "$(call 'b.owned_paths("### Owns\n- `src/a.py`\n* src/b/\n- src/c.py (note)\n")')" "['src/a.py', 'src/b/', 'src/c.py (note)']"
check "owned_paths ignores bullets outside ### Owns" \
    eq "$(call 'b.owned_paths("### Reads\n- src/a.py\n")')" "[]"

echo "agent-issue-brief owns_problem / overlap"
check "a brace group is refused as a glob" eq "$(call 'b.owns_problem("src/{a,b}.py", set())' | grep -c glob)" "1"
check "…while a plain file next to it is in the grammar" eq "$(call 'b.owns_problem("src/a.py", set())')" "None"
check "a literal file is in the grammar" eq "$(call 'b.owns_problem("src/a.py", set())')" "None"
check "a directory ending in / is in the grammar" eq "$(call 'b.owns_problem("src/api/", set())')" "None"
check "an annotation is refused" eq "$(call 'b.owns_problem("src/a.py (one line)", set())' | grep -c whitespace)" "1"
check "a glob is refused" eq "$(call 'b.owns_problem("src/*.py", set())' | grep -c glob)" "1"
check "a climbing path is refused" eq "$(call 'b.owns_problem("../x", set())' | grep -c absolute)" "1"
check "a registry file is the integrator's, even case-folded" \
    eq "$(call 'b.owns_problem("SRC/Registry.ts", {"src/registry.ts"})' | grep -c registry)" "1"
check "a path inside an integrator directory is refused" \
    eq "$(call 'b.owns_problem("src/routes/a.ts", {"src/routes/"})' | grep -c integrator)" "1"
check "overlap: a file inside an owned directory clashes" eq "$(call 'b.overlap("src/", "src/a.py")')" "True"
check "overlap: compared case-folded" eq "$(call 'b.overlap("SRC/A.py", "src/a.py")')" "True"
check "overlap: siblings sharing a name prefix do not clash" eq "$(call 'b.overlap("src/a", "src/ab")')" "False"

echo "agent-issue-brief task_hints / listed_refs"
check "task_hints maps each epic task line to its hint, in order" \
    eq "$(call 'b.task_hints("## Tasks\n- [ ] #4 a — human\n- [x] #5 b\n")')" "{4: ' a — human', 5: ' b'}"
check "task_hints ignores lines outside ## Tasks" eq "$(call 'b.task_hints("## Notes\n- [ ] #4 a\n")')" "{}"
check "listed_refs reads every checklist number, ticked or not" \
    eq "$(call 'b.listed_refs("## Tasks\n- [ ] #4 a\n- [x] #5 b\n", "o/r")')" "([4, 5], None)"
check "listed_refs counts a same-repository qualified reference, but it is not a task line it can read" \
    eq "$(call 'b.listed_refs("## Tasks\n- [ ] o/r#6 c\n", "o/r")')" "([6], '- [ ] o/r#6 c')"
check "listed_refs flags another repository as unreadable work" \
    eq "$(call 'b.listed_refs("## Tasks\n- [ ] x/y#9 a\n", "o/r")[1]')" "- [ ] x/y#9 a"
check "listed_refs flags a numbered item with no checkbox, but still reads its number" \
    eq "$(call 'b.listed_refs("## Tasks\n1. #7 later\n", "o/r")')" "([7], '1. #7 later')"
check "listed_refs excuses a ticked line it cannot parse" \
    eq "$(call 'b.listed_refs("## Tasks\n[x] done (#8)\n", "o/r")')" "([8], None)"
check "line_refs reads an issue URL of this repository" \
    eq "$(call 'b.line_refs("see https://github.com/o/r/issues/12", "o/r")')" "([12], False)"

echo "agent-issue-brief fold matches the write boundary's"
BOUNDARY=$HERE/agent-write-boundary
bcall() {  # <python expression over `w`, the boundary module>
    (cd "$TMP" && python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
w = type(sys)("w")
SourceFileLoader("w", sys.argv[1]).exec_module(w)
print(eval(sys.argv[2]))' "$BOUNDARY" "$1")
}
for case in 'src/AGENT\u034fS.md' 'src/AGENT\U000E0100S.md' 'src/AGENT\u017f.md' 'SRC/Go.Mod' 'src/\uff21.md'; do
    check "fold agrees with the boundary on $case" \
        eq "$(call "b.fold(\"$case\")")" "$(bcall "w.fold(\"$case\")")"
done
check "fold drops an invisible character, so an owned AGENTS.md overlaps its spelling" \
    eq "$(call 'b.overlap("src/AGENT\u034fS.md", "src/agents.md")')" "True"

echo "agent-issue-brief has_content"
check "an empty section has no content" eq "$(call 'b.has_content([])')" "False"
check "blank and whitespace-only lines are no content" eq "$(call 'b.has_content(["", "  ", "\t"])')" "False"
check "a line with text is content" eq "$(call 'b.has_content(["", "x"])')" "True"
check "an NBSP-only line is content, as awk's NF reads it" eq "$(call 'b.has_content([" "])')" "True"

echo "agent-issue-brief safe_path / owns_problem grammar"
mkdir -p "$TMP/realdir"
check "an absolute path is refused" eq "$(call 'b.owns_problem("/etc/x", set())' | grep -c absolute)" "1"
check "a backslash path is refused" eq "$(call 'b.owns_problem("a\\\\b", set())' | grep -c absolute)" "1"
check "a . component is refused" eq "$(call 'b.owns_problem("a/./b", set())' | grep -c "empty or")" "1"
check "an empty component (a//b) is refused" eq "$(call 'b.owns_problem("a//b", set())' | grep -c "empty or")" "1"
check "an existing directory named without its trailing / is refused" \
    eq "$(call 'b.owns_problem("realdir", set())' | grep -c "trailing")" "1"
check "…while the same directory with its trailing / is in the grammar" eq "$(call 'b.owns_problem("realdir/", set())')" "None"
check "a name merely sharing an integrator directory's prefix is allowed" \
    eq "$(call 'b.owns_problem("src/routesx/a.ts", {"src/routes/"})')" "None"
check "…beside the refusal of a path inside that directory" \
    eq "$(call 'b.owns_problem("src/routes/a.ts", {"src/routes/"})' | grep -c integrator)" "1"

echo "agent-issue-brief line_refs / listed_refs forms"
check "line_refs reads a GH-n reference" eq "$(call 'b.line_refs("fixes GH-12", "o/r")')" "([12], False)"
check "listed_refs reads a blockquoted Tasks line" \
    eq "$(call 'b.listed_refs("## Tasks\n> - [ ] #4 a\n", "o/r")')" "([4], None)"
check "a github.com link that is not an issue or pull URL sets foreign" \
    eq "$(call 'b.line_refs("see https://github.com/o/r/tree/main", "o/r")')" "([], True)"

echo "agent-issue-brief blocked_by"
check "blocked_by reads #N entries and ignores none" \
    eq "$(call 'b.blocked_by("### Blocked by\n- #12\n- none\n")')" "([12], [])"
check "blocked_by keeps free text apart from the numbers" \
    eq "$(call 'b.blocked_by("### Blocked by\n- #3 the schema\n- the owner decides the rate\n")')" "([3], ['the owner decides the rate'])"
check "blocked_by of a body with no section is empty" eq "$(call 'b.blocked_by("## Brief\n")')" "([], [])"

echo "agent-issue-brief reviewer_tier"
check "a standalone or lot body's Sonnet line is read" eq "$(call 'b.reviewer_tier("## Brief\n\nExpected minimum reviewer tier: Sonnet — copy only\n")')" "('Sonnet', None)"
check "an epic body's Opus line, under its plan, is read" eq "$(call 'b.reviewer_tier("## Plan\n\nExpected minimum reviewer tier: Opus — the assembled diff\n\n## Tasks\n")')" "('Opus', None)"
check "no line is (None, None): a decision issue carries none" eq "$(call 'b.reviewer_tier("## Questions\n1. Which rate?\n")')" "(None, None)"
for bad in 'Expected minimum reviewer tier: opus — lower case' 'Expected minimum reviewer tier: Opus - a hyphen' \
           'Expected minimum reviewer tier: Haiku — cheaper' '- Expected minimum reviewer tier: Opus — a bullet' \
           '**Expected minimum reviewer tier**: Opus — bold' 'Expected minimum reviewer tier: Opus —'; do
    check "'$bad' is malformed" eq "$(call 'b.reviewer_tier("## Brief\n\n" + sys.argv[3] + "\n")[1] is not None' "$bad")" "True"
done
check "two lines are malformed" eq "$(call 'b.reviewer_tier("Expected minimum reviewer tier: Opus — a\nExpected minimum reviewer tier: Opus — b\n")[1] is not None')" "True"

echo "agent-issue-brief the code tables"
check "every code names a known kind and a summary" eq "$(call 'all(k in ("mechanical","semantic","human","environment") and s for k, s in b.CODES.values())')" "True"
check "problem() returns the (code, message) pair for a known code" eq "$(call 'b.problem("no-owns", "m")')" "('no-owns', 'm')"
check "problem() refuses a code outside the table, as a programming error" fails call 'b.problem("not-a-code", "m")'
check "warning() refuses a code outside its table" fails call 'b.warning("not-a-code", "m")'
check "EnvError refuses a code that is not an environment code" fails call 'b.EnvError("no-owns", "m")'
check "owns_problem_coded names the code of each grammar failure" \
    eq "$(call '[b.owns_problem_coded(e, set())[0] for e in ("../x", "a/./b", "a.py (n)", "a/*.py")]')" "['owns-path-unsafe', 'owns-path-component', 'owns-annotation', 'owns-glob']"
check "…and none for an entry in the grammar" eq "$(call 'b.owns_problem_coded("src/a.py", set())')" "None"
check "a warning code is in WARNINGS, apart from CODES" eq "$(call '"entry-points-absent" in b.WARNINGS and "entry-points-absent" not in b.CODES')" "True"
check "open-lot-overlap is information: its description never sends a Blocked by" \
    eq "$(call '"Blocked by" not in b.WARNINGS["open-lot-overlap"] and "resync" in b.WARNINGS["open-lot-overlap"]')" "True"
check "blocker-free-text points the question at a Questions section" eq "$(call '"## Questions" in b.WARNINGS["blocker-free-text"]')" "True"
check "warning() returns the pair for a known warning code and refuses an unknown one" \
    eq "$(call 'b.warning("entry-points-absent", "m")')" "('entry-points-absent', 'm')"

# Every code a script spells is in its table, and every code in a table is spelled somewhere.
SRC_CODES=$(cd "$HERE" && python3 -I - <<'PY'
import re, sys
files = ["agent-issue-brief", "scripts/spec-audit", "scripts/spec-check"]
text = "".join(open(f, encoding="utf-8").read() for f in files)
out = {"problem": set(), "warning": set(), "EnvError": set()}
for kind, code in re.findall(r'\b(problem|warning|EnvError)\(\s*"([a-z0-9-]+)"', text):
    out[kind].add(code)
print(" ".join(sorted("%s=%s" % (k, c) for k, v in out.items() for c in v)))
PY
)
check "the scripts spell at least one code" test -n "$SRC_CODES"
unknown=$(call "[c for c in '$SRC_CODES'.split() if c.split('=')[1] not in (b.WARNINGS if c.startswith('warning=') else b.CODES) or (c.startswith('EnvError=') and b.CODES[c.split('=')[1]][0] != 'environment')]")
check "every code the scripts spell is in its table (unknown: $unknown)" eq "$unknown" "[]"
unused=$(call "[c for c in list(b.CODES) + list(b.WARNINGS) if not any(t.endswith('=' + c) for t in '$SRC_CODES'.split())]")
check "every code in a table is spelled by a script (unused: $unused)" eq "$unused" "[]"

echo
echo "agent-issue-brief: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
