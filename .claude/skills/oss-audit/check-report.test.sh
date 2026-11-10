#!/usr/bin/env bash
# Tests for check-report, the oss-audit report validator, plus the pins that tie it to the agent,
# SKILL.md, grid.md and the eval repo. Hermetic: fixtures live in a mktemp directory.
# Run: bash .claude/skills/oss-audit/check-report.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
CR=$HERE/check-report
EVAL=$ROOT/.skeleton/eval/oss-audit
PASS=0; FAIL=0
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
eq() { [ "$1" = "$2" ]; }

# The fake root: a.py (10 lines), sub/b.py (8 lines), outside.py above it, link.py -> outside.py.
FR=$TMP/outer/root
mkdir -p "$FR/sub"
seq 1 10 >"$FR/a.py"; seq 1 8 >"$FR/sub/b.py"; seq 1 3 >"$TMP/outer/outside.py"
ln -s ../outside.py "$FR/link.py"

# Report builders. finding <n> <sev> <cat> <field> <path:line> prints one finding block.
finding() { printf '%s. %s %s — a thing\n   File: %s\n   %s: because\n' "$1" "$2" "$3" "$5" "$4"; }
# report <scope> <triage> <shown> <baseline> <load> <findings-text> <setaside-text> <notchecked-line>
report() {
    printf '# oss-audit report\nScope: %s\nBaseline: %s\nAssumed load: %s\nTriage: %s\nShown: %s findings\n\n## Findings\n%s\n\n## Considered and set aside\n%s\n\n%s\n' \
        "$1" "$4" "$5" "$2" "$3" "$6" "$7" "$8"
}
F1=$(finding 1 🟡 hidden-link Evidence a.py:3)
F2=$(finding 2 💡 other Hunch sub/b.py:4)
BASE="make test — passed=12 failed=0"
NC="Not checked: the rest"
VALID=$(report . light "2 of 2" "$BASE" "one user" "$F1
$F2" "- a.py:2 — fine" "$NC")

# run <report text> [extra args]: writes the report, runs check-report, sets RC, OUT, ERR.
run() {
    local text=$1; shift
    printf '%s\n' "$text" >"$TMP/r.md"
    OUT=$(python3 -I "$CR" --root "$FR" "$@" "$TMP/r.md" 2>"$TMP/err"); RC=$?
    ERR=$(cat "$TMP/err")
}
rc() {  # <label> <expected rc> <report text>
    run "$3"; check "$1" eq "$RC" "$2"
}

echo "check-report: a valid report and the totals"
check "check-report is executable" test -x "$CR"
run "$VALID"; check "two findings and one set-aside line: exit 0" eq "$RC" 0
check "...with no stderr" eq "$ERR" ""
Z=$(report . none "0 of 0" "$BASE" "x" "None." "- none" "$NC")
rc "zero findings, Triage none: exit 0" 0 "$Z"
rc "zero findings, Triage light: exit 1" 1 "${Z/Triage: none/Triage: light}"
mk() {  # <n> <shown> <total-words>: n light findings
    local out="" i
    for i in $(seq 1 "$1"); do out+="$(finding "$i" 🟡 other Evidence a.py:1)"$'\n'; done
    report . light "$2" "$BASE" x "${out%$'\n'}" "- none" "$NC"
}
rc "Shown 20 of 25 over 20 findings: exit 0" 0 "$(mk 20 '20 of 25')"
rc "Shown 19 of 25 over 19 findings: exit 1" 1 "$(mk 19 '19 of 25')"
rc "Shown 21 of 21 over 21 findings: exit 1" 1 "$(mk 21 '21 of 21')"
rc "Shown 3 of 3 over two findings: exit 1" 1 "${VALID/Shown: 2 of 2 findings/Shown: 3 of 3 findings}"
rc "numbering 1, 3: exit 1" 1 "${VALID/2. 💡/3. 💡}"

echo "check-report: citations"
BAD=$(report . light "2 of 2" "$BASE" x "$F1
$(finding 2 💡 other Evidence a.py:11)" "- none" "$NC")
run "$BAD"; check "a finding citing a.py:11 (10 lines): exit 1" eq "$RC" 1
check "...stderr names finding 2" grep -q "finding 2" <<<"$ERR"
rc "set-aside line citing a missing file: exit 1" 1 "$(report . light "2 of 2" "$BASE" x "$F1
$F2" "- nope.py:1 — x" "$NC")"
sa() { local i out=""; for i in $(seq 1 "$1"); do out+="- a.py:1 — why"$'\n'; done; printf '%s' "${out%$'\n'}"; }
rc "21 set-aside lines: exit 1" 1 "$(report . light "2 of 2" "$BASE" x "$F1
$F2" "$(sa 21)" "$NC")"
rc "20 set-aside lines: exit 0" 0 "$(report . light "2 of 2" "$BASE" x "$F1
$F2" "$(sa 20)" "$NC")"
cite() { report . light "1 of 1" "$BASE" x "$(finding 1 💡 other Evidence "$1")" "- none" "$NC"; }
rc "../outside.py:1: exit 1" 1 "$(cite ../outside.py:1)"
rc "an absolute path: exit 1" 1 "$(cite "$FR/a.py:1")"
rc "link.py:1, a symlink leaving the root: exit 1" 1 "$(cite link.py:1)"
rc "sub/../a.py:1: exit 0" 0 "$(cite sub/../a.py:1)"
mkdir -p "$TMP/outer/elsewhere/x"; seq 1 10 >"$TMP/outer/elsewhere/a.py"
ln -s ../elsewhere/x "$FR/d"
rc "d/../a.py with d a symlink out of the root: exit 1" 1 "$(cite d/../a.py:5)"
rc "a.py/../a.py (a file followed by ..): exit 1" 1 "$(cite a.py/../a.py:1)"
rc "a directory is not a regular file: exit 1" 1 "$(cite sub:1)"
printf 'a\377b\n' >"$FR/bin.dat"  # \377 is invalid UTF-8: text-mode line counting would crash
rc "a file that is not UTF-8, one line, does not crash: exit 0" 0 "$(cite bin.dat:1)"
check "...and no traceback on stderr" eq "$ERR" ""

echo "check-report: scope"
sc() {  # <scope> <file-cite> <setaside-line>
    report "$1" light "1 of 1" "$BASE" x "$(finding 1 💡 other Evidence "$2")" "${3:-- none}" "$NC"
}
rc "Scope sub, File a.py:1: exit 1" 1 "$(sc sub a.py:1)"
rc "Scope sub, File sub/b.py:1: exit 0" 0 "$(sc sub sub/b.py:1)"
rc "Scope ., File a.py:1: exit 0" 0 "$(sc . a.py:1)"
rc "Scope sub, set-aside a.py:2: exit 1" 1 "$(sc sub sub/b.py:1 '- a.py:2 — x')"
rc "Scope nowhere: exit 1" 1 "$(sc nowhere a.py:1)"
rc "Scope a.py (a file): exit 0" 0 "$(sc a.py a.py:1)"
rc "Scope nowhere with zero findings: exit 1" 1 "$(report nowhere none "0 of 0" "$BASE" x "None." "- none" "$NC")"

echo "check-report: header fields"
rb() { rc "$1" "$2" "$(report . light "2 of 2" "$3" "${4-x}" "$F1
$F2" "- none" "${5:-$NC}")"; }
rb "Baseline passed=12 failed=0: exit 0" 0 "make test — passed=12 failed=0"
rb "Baseline '12 passed': exit 1" 1 "make test — 12 passed"
rb "Baseline not run with a reason: exit 0" 0 "not run — no command found"
rb "Baseline not run without a reason: exit 1" 1 "not run — "
rb "an empty Assumed load: exit 1" 1 "$BASE" ""
rb "an empty Not checked: exit 1" 1 "$BASE" x "Not checked:"
rc "an empty Evidence: exit 1" 1 "${VALID/Evidence: because/Evidence:}"
rc "a Triage other than none, light, heavy: exit 1" 1 "${VALID/Triage: light/Triage: medium}"

echo "check-report: findings"
hu() { report . light "1 of 1" "$BASE" x "$(finding 1 "$1" other "$2" a.py:1)" "- none" "$NC"; }
rc "red with Hunch: exit 1" 1 "$(hu 🔴 Hunch)"
rc "bulb with Hunch: exit 0" 0 "$(hu 💡 Hunch)"
rc "red with Evidence: exit 0" 0 "$(hu 🔴 Evidence)"
rc "Evidence and Hunch together: exit 1" 1 "${VALID/   File: a.py:3/   File: a.py:3
   Hunch: also}"
rc "two Differs: exit 1" 1 "${VALID/   File: a.py:3/   File: a.py:3
   Differs: x
   Differs: y}"
rc "one Differs: exit 0" 0 "${VALID/   File: a.py:3/   File: a.py:3
   Differs: x}"
rc "category spaghetti: exit 1" 1 "${VALID/hidden-link/spaghetti}"
rc "category other: exit 0" 0 "${VALID/hidden-link/other}"
tr3() {  # <count> <sev>
    local out="" i
    for i in $(seq 1 "$1"); do out+="$(finding "$i" "$2" other Evidence a.py:1)"$'\n'; done
    report . none "$1 of $1" "$BASE" x "${out%$'\n'}" "- none" "$NC"
}
rc "Triage none with four bulbs: exit 1" 1 "$(tr3 4 💡)"
rc "Triage none with one yellow: exit 1" 1 "$(tr3 1 🟡)"
rc "Triage none with three bulbs: exit 0" 0 "$(tr3 3 💡)"

echo "check-report: structure"
rc "no set-aside section: exit 1" 1 "${VALID/\#\# Considered and set aside/## Other}"
rc "no Not checked line: exit 1" 1 "${VALID/$NC/}"
rc "a line after Not checked: exit 1" 1 "$VALID
trailing"
rc "a missing Findings heading: exit 1" 1 "${VALID/\#\# Findings/## Stuff}"

run "${BAD/Assumed load: x
/}"
check "a missing Assumed load AND a bad citation: exit 1" eq "$RC" 1
check "...stderr names the missing label" grep -q "Assumed load" <<<"$ERR"
check "...and the out-of-range citation" grep -q "out of range" <<<"$ERR"
run "${BAD/\#\# Considered and set aside/## Other}"
check "a missing set-aside heading AND a bad citation: exit 1" eq "$RC" 1
check "...stderr names the heading" grep -q "Considered and set aside" <<<"$ERR"
check "...and the out-of-range citation" grep -q "out of range" <<<"$ERR"

echo "check-report: scoring"
EXP=$TMP/exp.txt
printf '# planted\na.py:5 hidden-link\n\na.py:9 special-case\nsub/b.py:2 needless-link\n' >"$EXP"
SC=$(report . light "3 of 3" "$BASE" x "$(finding 1 💡 other Evidence a.py:8)
$(finding 2 💡 other Evidence a.py:5)
$(finding 3 💡 other Evidence sub/b.py:6)" "- none" "$NC")
run "$SC" --expected "$EXP"
check "scoring: exit 0" eq "$RC" 0
EXPECT_OUT=$'hits 2/3\nfalse-positives 1\nmiss sub/b.py:2 needless-link\nfalse-positive 3 sub/b.py:6'
check "scoring: hits, false positives, miss and false-positive lines in order" eq "$OUT" "$EXPECT_OUT"
printf 'a.py:40 other\n' >"$TMP/exp2.txt"
run "$SC" --expected "$TMP/exp2.txt"
check "an expected entry citing a.py:40: exit 1" eq "$RC" 1
check "...and no score printed" eq "$OUT" ""
printf 'a.py:1 spaghetti\n' >"$TMP/exp3.txt"
run "$SC" --expected "$TMP/exp3.txt"; check "an unknown expected category: exit 1" eq "$RC" 1
printf 'garbage\n' >"$TMP/exp4.txt"
run "$SC" --expected "$TMP/exp4.txt"; check "a malformed expected line: exit 1" eq "$RC" 1

echo "check-report: usage"
printf '%s\n' "$VALID" >"$TMP/r.md"
python3 -I "$CR" >/dev/null 2>&1; check "no argument: exit 2" eq "$?" 2
python3 -I "$CR" --bogus "$TMP/r.md" >/dev/null 2>&1; check "--bogus: exit 2" eq "$?" 2
python3 -I "$CR" --root "$FR" "$TMP/missing.md" >/dev/null 2>&1; check "a missing report: exit 2" eq "$?" 2
python3 -I "$CR" --root "$FR/a.py" "$TMP/r.md" >/dev/null 2>&1; check "--root naming a file: exit 2" eq "$?" 2
python3 -I "$CR" --root "$FR" --expected "$TMP/none.txt" "$TMP/r.md" >/dev/null 2>&1
check "a missing expected file: exit 2" eq "$?" 2
python3 -I "$CR" --root "$FR" --expected "" "$TMP/r.md" >/dev/null 2>"$TMP/err"; RC=$?
check "an empty --expected value: exit 2" eq "$RC" 2
check "...with one stderr line" eq "$(wc -l <"$TMP/err" | tr -d ' ')" 1
printf '\377\376' >"$TMP/bin.md"
python3 -I "$CR" --root "$FR" "$TMP/bin.md" >/dev/null 2>&1; check "a report that is not UTF-8: exit 2" eq "$?" 2

echo "check-report: the agent, spawn and mirror pins (assembled branch)"
AGENT=$ROOT/.claude/agents/oss-audit.md
fm() {  # <file> <key>: one frontmatter value
    python3 -I - "$1" "$2" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
match = re.match(r"^---\n(.*?)\n---\n", text, re.S)
if not match:
    sys.exit(1)
for line in match.group(1).splitlines():
    key, _, value = line.partition(":")
    if key.strip() == sys.argv[2]:
        print(value.strip())
        break
else:
    sys.exit(1)
PY
}
check "the agent file exists" test -f "$AGENT"
check "the agent is named oss-audit" eq "$(fm "$AGENT" name)" "oss-audit"
check "the agent requests model opus" eq "$(fm "$AGENT" model)" "opus"
tools=$(fm "$AGENT" tools | tr ',' '\n' | tr -d ' ' | sort | tr '\n' ' ')
check "the agent's tools are exactly Glob, Grep, Read (tools: $tools)" eq "$tools" "Glob Grep Read "
check "SKILL.md spawns subagent_type: \"oss-audit\"" grep -qF 'subagent_type: "oss-audit"' "$HERE/SKILL.md"
GRID=$HERE/grid.md
check "grid.md exists" test -f "$GRID"
mirror_ok() {  # <grid> <name> <n>: exactly one assignment line NAME = <n>; prose mentions are free
    eq "$(grep -cE "(^|[^A-Z_])$2 = [0-9]+" "$1")" 1 &&
        eq "$(grep -oE "(^|[^A-Z_])$2 = [0-9]+" "$1" | grep -oE '[0-9]+$')" "$3"
}
G=$TMP/g.md
printf 'prose MAX_FINDINGS here\nand MAX_FINDINGS again\n- MAX_FINDINGS = 20\n' >"$G"
check "mirror: two prose mentions and one assignment pass" mirror_ok "$G" MAX_FINDINGS 20
printf -- '- MAX_FINDINGS = 20\n- MAX_FINDINGS = 20\n' >"$G"
check "mirror: two assignment lines fail" eq "$(mirror_ok "$G" MAX_FINDINGS 20 && echo y || echo n)" n
printf 'MAX_FINDINGS in prose only\n' >"$G"
check "mirror: no assignment line fails" eq "$(mirror_ok "$G" MAX_FINDINGS 20 && echo y || echo n)" n
printf -- '- MAX_FINDINGS = 21\n' >"$G"
check "mirror: a different number fails" eq "$(mirror_ok "$G" MAX_FINDINGS 20 && echo y || echo n)" n
for name in MAX_FINDINGS NONE_MAX_SUGGESTIONS MAX_SET_ASIDE; do
    mine=$(sed -nE "s/^$name = ([0-9]+).*/\1/p" "$CR")
    check "$name is assigned once in grid.md, as in check-report ($mine)" mirror_ok "$GRID" "$name" "$mine"
done
cats=$(grep -E '^CATEGORIES = ' "$CR" | grep -oE '"[a-z-]+"' | tr -d '"')
check "check-report names seven categories" eq "$(wc -w <<<"$cats" | tr -d ' ')" 7
for cat in $cats; do check "grid.md backticks the category $cat" grep -qF "\`$cat\`" "$GRID"; done

echo "check-report: the eval repo"
if ! bash "$ROOT/.github/scripts/is-skeleton" "$ROOT"; then
    echo "  skip eval: not the skeleton"
else
    check "the eval directory exists" test -d "$EVAL"
    ZE=$(report src none "0 of 0" "not run — eval" x "None." "- none" "$NC")
    for kind in toy control; do
        rm -rf "$TMP/src"; cp -R "$EVAL/$kind" "$TMP/src"
        printf '%s\n' "$ZE" >"$TMP/ze.md"
        OUT=$(python3 -I "$CR" --root "$TMP" --expected "$EVAL/$kind-expected.txt" "$TMP/ze.md" 2>&1); RC=$?
        check "$kind: the zero-findings report scores with exit 0" eq "$RC" 0
        if [ "$kind" = toy ]; then
            check "toy: hits 0/5" grep -qxF "hits 0/5" <<<"$OUT"
            for cat in hidden-link needless-link dependency-direction special-case unowned-workaround; do
                check "toy list names $cat exactly once" eq "$(grep -c " $cat\$" "$EVAL/toy-expected.txt")" 1
            done
            check "toy list names neither security nor other" eq "$(grep -cE ' (security|other)$' "$EVAL/toy-expected.txt")" 0
        else
            check "control: hits 0/0" grep -qxF "hits 0/0" <<<"$OUT"
            check "control: false-positives 0" grep -qxF "false-positives 0" <<<"$OUT"
        fi
        check "$kind: its unit tests pass" python3 -I -B -m unittest discover -s "$TMP/src" -t "$TMP/src"
    done
fi

echo "check-report: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
