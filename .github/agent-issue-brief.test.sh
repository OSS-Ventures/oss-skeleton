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
has_in() { grep -q -- "$2" <<<"$1"; }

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
MIGRATION_CHECK=$HERE/agent-migration-check
mcall() {  # <python expression over `m`, the migration check module>
    (cd "$TMP" && python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
m = type(sys)("m")
m.__file__ = sys.argv[1]  # the script reads its config from beside itself at import
SourceFileLoader("m", sys.argv[1]).exec_module(m)
print(eval(sys.argv[2]))' "$MIGRATION_CHECK" "$1")
}
for case in 'src/AGENT\u034fS.md' 'back-end/mig\u200brations/x.sql' 'src/\u017f.md' 'src/\uff21.md'; do
    check "the migration check's fold agrees with the boundary on $case" \
        eq "$(mcall "m.fold(\"$case\")")" "$(bcall "w.fold(\"$case\")")"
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

echo "agent-issue-brief expected_size"
SZ='Expected size: ~45 implement minutes, ~300 production lines'
check "the canonical line parses to ((minutes, lines), None)" eq "$(call 'b.expected_size("## Brief\n\n" + sys.argv[3] + "\n")' "$SZ")" "((45, 300), None)"
check "no tilde, mixed case and singular units parse" eq "$(call 'b.expected_size("expected SIZE: 1 implement minute, 1 production line")')" "((1, 1), None)"
check "a decision-style heading beside the line still parses" eq "$(call 'b.expected_size("## Questions\n1. Which?\n\n## Brief\n" + sys.argv[3])' "$SZ")" "((45, 300), None)"
check "a body with no line is size-missing" eq "$(call 'b.expected_size("## Brief\nx\n")[1][0]')" "size-missing"
check "a line only inside the recap does not count" eq "$(call 'b.expected_size("## Récap en français\n" + sys.argv[3] + "\n\n## Brief\nx\n")[1][0]' "$SZ")" "size-missing"
check "a line only inside a fenced block does not count" eq "$(call 'b.expected_size("## Brief\n```\n" + sys.argv[3] + "\n```\n")[1][0]' "$SZ")" "size-missing"
check "a line after a closed fence still counts" eq "$(call 'b.expected_size("```\nx\n```\n" + sys.argv[3])[0]' "$SZ")" "(45, 300)"
check "two lines are size-malformed" eq "$(call 'b.expected_size(sys.argv[3] + "\n" + sys.argv[3])[1][0]' "$SZ")" "size-malformed"
for bad in 'Expected size: ~0 implement minutes, ~300 production lines' 'Expected size: ~45 implement minutes, ~0 production lines' \
           'Expected size: ~-5 implement minutes, ~300 production lines' 'Expected size: ~45 implement minutes' \
           'Expected size: ~300 production lines' 'Expected size: ~lots implement minutes, ~5 production lines' 'Expected size: big' 'Expected size: TBD' 'Expected size: ~<N> implement minutes, ~<M> production lines' 'Expected size: ~ implement minutes, ~ production lines' 'Expected size: unchanged'; do
    check "'$bad' is size-malformed" eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3])[1][0]' "$bad")" "size-malformed"
done
check "the tier line parses as before beside a size line" eq "$(call 'b.reviewer_tier("Expected minimum reviewer tier: Sonnet — x\n" + sys.argv[3])' "$SZ")" "('Sonnet', None)"
echo "agent-issue-brief expected_size: what claims to be the line, fences, digits"
for claim in '- Expected size: ~600 implement minutes, ~5000 production lines' '**Expected size:** ~45 implement minutes, ~300 production lines' '> Expected size: ~9 lots' '>  - Expected size: ~9 lots' '- Expected size: big' 'Expected size: added to lot 3' '`Expected size: ~45 implement minutes, ~300 production lines' '**`Expected size`:** ~45 implement minutes, ~300 production lines' '1. EXPECTED SIZE : ~4 or 5' '`Expected size`: ~3 big'; do
    check "'$claim' is held to the grammar (size-malformed)" eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3])[1][0]' "$claim")" "size-malformed"
done
for prose in 'Expected size of an upload: 5 MB' 'Expected sizes vary by tenant' 'The expected size: ~3 rows'; do
    check "'$prose' is not a claim: the body is size-missing, not malformed (must remain allowed)" eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3])[1][0]' "$prose")" "size-missing"
done
check "a four-backtick fence holding a three-backtick example stays open past the inner fence" \
    eq "$(call 'b.expected_size("````\n```\n" + sys.argv[3] + "\n```\n````\n")[1][0]' "$SZ")" "size-missing"
check "…and a closing fence at least as long ends it, so a line after counts (must remain allowed)" \
    eq "$(call 'b.expected_size("````\nx\n`````\n" + sys.argv[3])[0]' "$SZ")" "(45, 300)"
check "a shorter fence line does not close a longer one, a tilde fence is its own" \
    eq "$(call 'b.expected_size("~~~~\n~~~\n" + sys.argv[3] + "\n~~~~\n")[1][0]' "$SZ")" "size-missing"
check "a non-ASCII digit is size-malformed" eq "$(call 'b.expected_size("Expected size: ~٤٥ implement minutes, ~300 production lines")[1][0]')" "size-malformed"
check "a seven-digit figure is size-malformed" eq "$(call 'b.expected_size("Expected size: ~45 implement minutes, ~9999999 production lines")[1][0]')" "size-malformed"
echo "agent-issue-brief expected_size: lines that quote the grammar are prose"
Q243='8. `Expected size: ~N implement minutes, ~M production lines` in every body: adopt'
check "issue 243's own list item quoting the template is no claim (size-missing, not malformed) (must remain allowed)" \
    eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3])[1][0]' "$Q243")" "size-missing"
check "…and a real line beside it still reads" eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3] + "\n" + sys.argv[4])[0]' "$Q243" "$SZ")" "(45, 300)"
for quote in '`Expected size: ~N implement minutes, ~M production lines` is the line' '``Expected size: ~45 implement minutes, ~300 production lines`` as an example' '**`Expected size:`** ~45 implement minutes, ~300 production lines' '- see ```Expected size: ~1 x``` in the docs'; do
    check "'$quote' quotes the template in a closed code span: prose, size-missing (must remain allowed)" \
        eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3])[1][0]' "$quote")" "size-missing"
done
WRONGRUN='```Expected size: ~1 x`` more'
check "a span of the wrong run length does not close (three opened, two closing), so a claim" \
    eq "$(call 'b.expected_size("## Brief\n" + sys.argv[3])[1][0]' "$WRONGRUN")" "size-malformed"
check "issue 243's whole list item, in a body with a real line after it, reads (45, 300)" \
    eq "$(call 'b.expected_size("## Plan\n" + sys.argv[3] + "\n\n" + sys.argv[4] + "\n")[0]' "$Q243" "$SZ")" "(45, 300)"
echo "agent-issue-brief fenced_lines: openers and closers"
INLINE='- ```code``` inline'
check "an opener's info string holds no backtick: an inline triple-backtick bullet opens nothing, a valid line after reads" \
    eq "$(call 'b.expected_size(sys.argv[4] + "\n" + sys.argv[3])[0]' "$SZ" "$INLINE")" "(45, 300)"
MARKED=$'```markdown\n- ```\nExpected size: ~1 x\n```\nExpected size: ~60 implement minutes, ~300 production lines'
check "a closing line cannot carry a marker the opener lacked: the real size line after the plain closer reads" \
    eq "$(call 'b.expected_size(sys.argv[3])[0]' "$MARKED")" "(60, 300)"
REPRO='- ```make x``` reproduces it'
check "a Reproduction heading above an inline-fenced bullet keeps its content" \
    eq "$(call 'b.has_reproduction("## Reproduction\n" + sys.argv[3] + "\n")' "$REPRO")" "True"
LISTFENCE=$'- ```\n  Expected size: ~1 x\n  ```\nExpected size: ~45 implement minutes, ~300 production lines'
check "a list-opened fence closes on an unmarked line (must remain allowed)" \
    eq "$(call 'b.expected_size(sys.argv[3])[0]' "$LISTFENCE")" "(45, 300)"
check "a bullet with 64000 spaces inside it still reads, as one entry" eq "$(call 'len(b.owned_paths("### Owns\n- a" + " " * 64000 + "b\n"))')" "1"
check "a bullet followed by 64000 spaces still reads" eq "$(call 'b.owned_paths("### Owns\n- a.py" + " " * 64000 + "\n")')" "['a.py']"
check "a quoted fenced example is skipped, and the real line after it reads (45, 300) (must remain allowed)" \
    eq "$(call 'b.expected_size("> ```\n> Expected size: ~1 x\n> ```\n" + sys.argv[3])[0]' "$SZ")" "(45, 300)"
check "a fence opened after a list marker is skipped too" \
    eq "$(call 'b.expected_size("- ```\n  Expected size: ~1 x\n  ```\n" + sys.argv[3])[0]' "$SZ")" "(45, 300)"
check "a size line after 60000 spaces is still read as a claim (long whitespace is handled linearly)" \
    eq "$(call 'b.expected_size(" " * 60000 + sys.argv[3])[0]' "$SZ")" "(45, 300)"
check "a tier line after 60000 spaces is still a claim, held to the grammar" \
    eq "$(call 'b.reviewer_tier(" " * 60000 + "Expected minimum reviewer tier: Opus — x")[1] is not None')" "True"
echo "agent-issue-brief delivery_limits: reader messages"
echo "agent-issue-brief size_findings: exemptions, kinds and risk"
LIM='{"MIN": 45, "MAX": 90, "LINES": 1000, "RISK_LINES": 400}'
SF='lambda body, kind, **kw: [w[0] for w in b.size_findings(body, kind, '"$LIM"', **kw)[1]]'
SZ20='Expected size: ~20 implement minutes, ~120 production lines\n'
check "a 20-minute issue warns under the floor" eq "$(call "($SF)(\"$SZ20\", \"standalone\")")" "['unit-below-floor']"
check "…but a 20-minute LOT raises no unit warning: a lot is no unit (must remain allowed)" eq "$(call "($SF)(\"$SZ20\", \"lot\")")" "[]"
check "…and a 1200-line LOT raises no unit warning (must remain allowed)" eq "$(call "($SF)(\"Expected size: ~60 implement minutes, ~1200 production lines\", \"lot\")")" "[]"
check "a 100-minute epic raises no step warning (must remain allowed)" eq "$(call "($SF)(\"Expected size: ~100 implement minutes, ~300 production lines\", \"epic\")")" "[]"
check "an epic's risk is read off its lots: 500 lines flags when a lot owns .github/" \
    eq "$(call "($SF)(\"Expected size: ~60 implement minutes, ~500 production lines\", \"epic\", risk_bodies=[\"### Owns\n- .github/x\n\"])")" "['unit-above-ceiling']"
check "…and does not when no lot owns a risk path (must remain allowed)" \
    eq "$(call "($SF)(\"Expected size: ~60 implement minutes, ~500 production lines\", \"epic\", risk_bodies=[\"### Owns\n- src/x\n\"])")" "[]"
check "a Reproduction heading with no content does not exempt the floor" \
    eq "$(call "($SF)(\"$SZ20\" + \"## Reproduction\n\n\", \"standalone\")")" "['unit-below-floor']"
check "…one with content does (must remain allowed)" eq "$(call "($SF)(\"$SZ20\" + \"## Reproduction\n\n\`\`\`\nrun x\n\`\`\`\n\", \"standalone\")")" "[]"
check "a Reproduction heading inside a fence exempts nothing" \
    eq "$(call "($SF)(\"$SZ20\" + \"\`\`\`\n## Reproduction\nx\n\`\`\`\n\", \"standalone\")")" "['unit-below-floor']"
check "an explicit seam=False overrides the Creates proxy" \
    eq "$(call "($SF)(\"$SZ20\" + \"### Creates\n- a.py\n\", \"standalone\", seam=False)")" "['unit-below-floor']"
check "…and seam=True exempts without any Creates (must remain allowed)" eq "$(call "($SF)(\"$SZ20\", \"standalone\", seam=True)")" "[]"
check "the size codes are CODES, mechanical" eq "$(call '[b.CODES[c][0] for c in ("size-missing", "size-malformed")]')" "['mechanical', 'mechanical']"
check "the three size warnings exist and carry a message" eq "$(call 'all(b.WARNINGS.get(w) for w in ("unit-below-floor", "unit-above-ceiling", "step-above-ceiling"))')" "True"

echo "agent-issue-brief recap_policy"
RPDIR=$TMP/recappol; mkdir -p "$RPDIR"
printf '{"version": 3, "overrides": {"recap": "off"}}\n' > "$RPDIR/off.json"
printf '{"version": 3, "overrides": {"recap": "fr"}}\n' > "$RPDIR/fr.json"
printf '{"version": 3, "overrides": {"recap": "en"}}\n' > "$RPDIR/bad.json"
check "recap_policy_at: no file is (fr, None), without running the reader" \
    eq "$(call 'b.recap_policy_at(sys.argv[3] + "/absent.json", "L")' "$RPDIR")" "('fr', None)"
check "recap_policy_at: an off block is (off, None)" eq "$(call 'b.recap_policy_at(sys.argv[3] + "/off.json", "L")' "$RPDIR")" "('off', None)"
check "recap_policy_at: an fr block is (fr, None)" eq "$(call 'b.recap_policy_at(sys.argv[3] + "/fr.json", "L")' "$RPDIR")" "('fr', None)"
check "recap_policy_at: an invalid block is fr plus a recap-policy-invalid warning naming the label and the key, not the path" \
    eq "$(call 'b.recap_policy_at(sys.argv[3] + "/bad.json", "LABEL")[1][0] + "|" + str("LABEL: overrides.recap" in b.recap_policy_at(sys.argv[3] + "/bad.json", "LABEL")[1][1]) + "|" + b.recap_policy_at(sys.argv[3] + "/bad.json", "LABEL")[0] + "|" + str(sys.argv[3] in b.recap_policy_at(sys.argv[3] + "/bad.json", "LABEL")[1][1])' "$RPDIR")" "recap-policy-invalid|True|fr|False"
RPREPO=$TMP/recaprepo; mkdir -p "$RPREPO"; git -C "$RPREPO" init -q
printf 'x\n' > "$RPREPO/f"; git -C "$RPREPO" add f; git -C "$RPREPO" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m a
check "recap_policy(ref): a commit with no project.json is (fr, None)" \
    eq "$(GIT_DIR="$RPREPO/.git" call 'b.recap_policy("HEAD")')" "('fr', None)"
mkdir -p "$RPREPO/.skeleton"; cp "$RPDIR/off.json" "$RPREPO/.skeleton/project.json"; git -C "$RPREPO" add -A
git -C "$RPREPO" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m b
check "recap_policy(ref): a commit whose project.json says off is (off, None)" \
    eq "$(GIT_DIR="$RPREPO/.git" call 'b.recap_policy("HEAD")')" "('off', None)"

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

echo "agent-issue-brief maestro_selected"
CATALOGUE=$HERE/../.skeleton/catalogue.json
MREV=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["modules"]["maestro"]["rev"])' "$CATALOGUE")
# a fixture repository under $TMP: <name> <project.json or -> <with catalogue: yes|no>; prints its path
fixture() {
    local dir=$TMP/repo-$1; rm -rf "$dir"; mkdir -p "$dir/.skeleton"; git -C "$dir" init -q
    [ "$2" = - ] || printf '%s\n' "$2" > "$dir/.skeleton/project.json"
    [ "$3" = yes ] && cp "$CATALOGUE" "$dir/.skeleton/catalogue.json"
    printf x > "$dir/f"
    git -C "$dir" add -A
    git -C "$dir" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base
    echo "$dir"
}
# callat <dir> <python expression over b> [brief path]: the expression run with that repository as the working directory
callat() {
    (cd "$1" && python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
loader = SourceFileLoader("b", sys.argv[1])
b = type(sys)("b")
loader.exec_module(b)
print(eval(sys.argv[2]))' "${3:-$BRIEF}" "$2" 2>&1)
}
ON="{\"version\": 3, \"features\": {\"maestro\": {\"on\": true, \"rev\": $MREV}}}"
OFF="{\"version\": 3, \"features\": {\"maestro\": {\"on\": false, \"rev\": $MREV}}}"
check "no .skeleton/project.json at the commit: maestro is on" eq "$(callat "$(fixture a - yes)" 'b.maestro_selected("HEAD")')" "True"
check "a block with maestro on: True" eq "$(callat "$(fixture b "$ON" yes)" 'b.maestro_selected("HEAD")')" "True"
check "a block with maestro off: False" eq "$(callat "$(fixture c "$OFF" yes)" 'b.maestro_selected("HEAD")')" "False"
check "the same block off but no catalogue at the commit: True" eq "$(callat "$(fixture d "$OFF" no)" 'b.maestro_selected("HEAD")')" "True"
mkdir -p "$TMP/bare/.github"; cp "$BRIEF" "$TMP/bare/.github/agent-issue-brief"
check "the brief in a tree with no .skeleton/features: True" \
    eq "$(callat "$(fixture e "$OFF" yes)" 'b.maestro_selected("HEAD")' "$TMP/bare/.github/agent-issue-brief")" "True"
NOREV=$(callat "$(fixture f '{"version": 3, "features": {"maestro": {"on": false}}}' yes)" 'b.maestro_selected("HEAD")')
check "a maestro entry without rev raises features-unreadable" has_in "$NOREV" "features-unreadable"
check "  ...naming .skeleton/project.json at the commit" has_in "$NOREV" ".skeleton/project.json at "
NOREV_MSG=$(grep 'EnvError' <<<"$NOREV" | tail -n 1)  # the traceback above it names the checkout, which may itself sit under a temp directory
check "  ...with no temp directory in the message" fails has_in "$NOREV_MSG" "/tmp\|/var/folders"
check "features-unreadable is an environment code" eq "$(call 'b.CODES["features-unreadable"][0]')" "environment"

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
