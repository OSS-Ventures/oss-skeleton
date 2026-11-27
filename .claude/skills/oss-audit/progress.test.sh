#!/usr/bin/env bash
# Tests for the oss-audit progress helper and the skill text that calls it.
# Hermetic: every run builds its own git repository under mktemp.
# Run: bash .claude/skills/oss-audit/progress.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
HELPER=${PROGRESS_HELPER:-$HERE/progress}  # a test of the tests may point it at a mutated copy
SKILL=$HERE/SKILL.md
GRID=$HERE/grid.md
AGENT=$ROOT/.claude/agents/oss-audit.md
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
H() { python3 -I "$HELPER" "$@"; }
run() {  # <args...>: rc, out, err of one helper call
    out=$(H "$@" 2>"$TMP/err"); rc=$?; err=$(<"$TMP/err")
}
has() { grep -qF -- "$2" <<<"$1"; }
dir_state() {  # listing and bytes of docs/audit-progress, or "absent"
    if [ -d "$1/docs/audit-progress" ]; then (cd "$1/docs/audit-progress" && ls -l . && cat -- *)
    else echo absent; fi
}

# A fixture repository: five tracked files, one of them over the budget.
new_repo() {  # <name> -> path in $REPO, revision in $REV
    REPO=$TMP/$1
    mkdir -p "$REPO" && git -C "$REPO" init -q
    for f in a b c e; do seq 1 3 > "$REPO/$f.py"; echo "$f" >> "$REPO/$f.py"; done
    seq 1 50 > "$REPO/big.py"
    git -C "$REPO" add -A
    git -C "$REPO" -c user.name=t -c user.email=t@example.invalid commit -qm init
    REV=$(git -C "$REPO" rev-parse HEAD)
    printf '4\ta.py\n4\tb.py\n4\tc.py\n4\te.py\n50\tbig.py\n' > "$REPO/../$1.enum"
    ENUM=$TMP/$1.enum
}
audit_inputs() {  # <name> <audited paths...>: candidates, audited, finding files
    local name=$1; shift
    printf '4\ta.py\n4\tb.py\n4\tc.py\n4\te.py\n' > "$TMP/$name.cand"
    : > "$TMP/$name.aud"; for p in "$@"; do echo "$p" >> "$TMP/$name.aud"; done
    : > "$TMP/$name.find"
}
RUNARGS() { echo --root "$REPO" --revision "$REV" --budget 20 --enumerated "$ENUM"; }
STATUS_RUN() {  # <name> <read-count>
    echo --candidates "$TMP/$1.cand" --audited "$TMP/$1.aud" --read-count "$2" --finding-files "$TMP/$1.find"
}
AT=20261127T101500Z

echo "progress: order"
new_repo r1
# shellcheck disable=SC2046
run order --root "$REPO" --revision "$REV" < "$ENUM"
check "order with no record directory: stdout equals stdin" test "$out" = "$(cat "$ENUM")"
check "…and the directory is not created" test ! -e "$REPO/docs"
mkdir -p "$REPO/docs/audit-progress"
printf '# oss-audit progress v1 seed\n' > "$REPO/docs/audit-progress/0-seed.tsv"
run order --root "$REPO" --revision "$REV" < "$ENUM"
check "order with a seed-only directory: stdout equals stdin" test "$out" = "$(cat "$ENUM")"
rm -rf "$REPO/docs"

echo "progress: status and record"
audit_inputs r1 a.py b.py
# shellcheck disable=SC2046
run status $(RUNARGS) $(STATUS_RUN r1 2)
check "status prints Progress: and Record: +k" \
    bash -c '[ "$1" -eq 0 ] && grep -q "^Progress: 0 of 4 files audited and unchanged (0%); never auditable (over 20 lines): 1 big.py$" <<<"$2" && grep -qx "Record: +2 files if recorded" <<<"$2"' _ "$rc" "$out"
check "…and an absent directory stays absent" test ! -e "$REPO/docs"
mkdir -p "$REPO/docs/audit-progress"; printf '# oss-audit progress v1 seed\n' > "$REPO/docs/audit-progress/0-seed.tsv"
before=$(dir_state "$REPO")
# shellcheck disable=SC2046
run status $(RUNARGS) $(STATUS_RUN r1 2)
check "…and a present directory keeps its listing and bytes" test "$before" = "$(dir_state "$REPO")"
rm -rf "$REPO/docs"
# shellcheck disable=SC2046
run record $(RUNARGS) $(STATUS_RUN r1 2) --at "$AT"
check "record without --confirm: exit 1, names the confirmation, nothing written" \
    bash -c '[ "$1" -eq 1 ] && grep -q -- "--confirm" <<<"$2" && [ ! -e "$3/docs" ]' _ "$rc" "$err" "$REPO"
# shellcheck disable=SC2046
run order --root "$REPO" --revision "$REV" < "$ENUM"; first=$out
# shellcheck disable=SC2046
run status $(RUNARGS) $(STATUS_RUN r1 2) >/dev/null
run order --root "$REPO" --revision "$REV" < "$ENUM"
check "an unrecorded run leaves the order unchanged next time" test "$first" = "$out"
# shellcheck disable=SC2046
run record $(RUNARGS) $(STATUS_RUN r1 2) --at "$AT" --confirm
NAME=$AT-${REV:0:12}.tsv
check "record creates the directory and one file named <at>-<12 hex>.tsv" \
    bash -c '[ "$1" -eq 0 ] && [ "$(ls "$2/docs/audit-progress")" = "$3" ]' _ "$rc" "$REPO" "$NAME"
check "…printing +k this run and Recorded:" \
    bash -c 'grep -q "^Progress: 2 of 4 files audited and unchanged (50%), +2 this run; never auditable" <<<"$1" && grep -qx "Recorded: docs/audit-progress/$2" <<<"$1"' _ "$out" "$NAME"
RUNFILE=$REPO/docs/audit-progress/$NAME
check "…with the v1 header" \
    bash -c 'head -n 1 "$1" | grep -qx "# oss-audit progress v1 revision=$2 scope=. recorded=2/4 repository=2/4"' _ "$RUNFILE" "$REV"
check "…and lines sorted by path, each with its blob at the revision" \
    bash -c 'want=$(printf "a.py\t%s\nb.py\t%s\n" "$(git -C "$1" rev-parse "$2:a.py")" "$(git -C "$1" rev-parse "$2:b.py")"); [ "$(tail -n +2 "$3")" = "$want" ]' _ "$REPO" "$REV" "$RUNFILE"
run order --root "$REPO" --revision "$REV" < "$ENUM"
check "after a record, order puts the recorded files last, each group in input order" \
    test "$out" = "$(printf '4\tc.py\n4\te.py\n50\tbig.py\n4\ta.py\n4\tb.py')"
run status $(RUNARGS)
check "a status after the record shows the figure (2 of 4, the oversized file named)" \
    has "$out" "Progress: 2 of 4 files audited and unchanged (50%); never auditable (over 20 lines): 1 big.py"
# shellcheck disable=SC2046
run record $(RUNARGS) $(STATUS_RUN r1 2) --at "$AT" --confirm
check "an existing target name is refused, naming it" \
    bash -c '[ "$1" -eq 1 ] && grep -q "$2" <<<"$3"' _ "$rc" "$NAME" "$err"

echo "progress: the figure"
printf '3\ta.py\n3\tb.py\n3\tc.py\n' > "$TMP/three.enum"
new_repo r2
audit_inputs r2 a.py b.py
run record --root "$REPO" --revision "$REV" --budget 20 --enumerated "$TMP/three.enum" $(STATUS_RUN r2 2) --at "$AT" --confirm
run status --root "$REPO" --revision "$REV" --budget 20 --enumerated "$TMP/three.enum"
check "2 of 3 audited reads 66% (rounded down)" has "$out" "Progress: 2 of 3 files audited and unchanged (66%)"
printf '4\tc.py\n4\te.py\n' > "$TMP/rest.enum"
audit_inputs r2 c.py e.py
run record --root "$REPO" --revision "$REV" --budget 20 --enumerated "$ENUM" $(STATUS_RUN r2 2) --at 20261127T101600Z --confirm
check "a file over --budget is named never auditable, left out of C, and every other file recorded reads 100%" \
    has "$out" "Progress: 4 of 4 files audited and unchanged (100%), +2 this run; never auditable (over 20 lines): 1 big.py"
run status --root "$REPO" --revision "$REV" --budget 0 --enumerated "$ENUM"
check "C = 0 prints n/a" has "$out" "(n/a)"
printf '4\ta.py\n4\tb.py\n' > "$TMP/scope.enum"
run status --root "$REPO" --revision "$REV" --budget 20 --enumerated "$TMP/scope.enum" --scope sub --repo "$ENUM"
check "a scoped run shows the scope figure and the repository figure" \
    has "$out" "(100%); repository: 4 of 4 (100%); never auditable"

echo "progress: changed, renamed and deleted files"
new_repo r3
audit_inputs r3 a.py b.py
run record $(RUNARGS) $(STATUS_RUN r3 2) --at "$AT" --confirm
echo changed >> "$REPO/a.py"; git -C "$REPO" mv b.py moved.py; git -C "$REPO" rm -q c.py
git -C "$REPO" add -A; git -C "$REPO" -c user.name=t -c user.email=t@example.invalid commit -qm change
REV2=$(git -C "$REPO" rev-parse HEAD)
printf '5\ta.py\n4\tmoved.py\n4\te.py\n' > "$TMP/r3b.enum"
run order --root "$REPO" --revision "$REV2" < "$TMP/r3b.enum"
check "a changed blob is first in order, a renamed path is not audited" \
    test "$out" = "$(printf '5\ta.py\n4\tmoved.py\n4\te.py')"
run status --root "$REPO" --revision "$REV2" --budget 20 --enumerated "$TMP/r3b.enum"
check "…and neither is counted; the deleted file is ignored" has "$out" "Progress: 0 of 3 files audited"
# two run files, same path, different blobs: counted once, and only if one matches
printf '# oss-audit progress v1 revision=%s scope=. recorded=1/3 repository=1/3\na.py\t%s\n' "$REV2" "$(git -C "$REPO" rev-parse "$REV2:a.py")" > "$REPO/docs/audit-progress/20261127T110000Z-x.tsv"
run status --root "$REPO" --revision "$REV2" --budget 20 --enumerated "$TMP/r3b.enum"
check "two run files with one path and different blobs count it once, because one matches" has "$out" "Progress: 1 of 3 files audited"

echo "progress: the checks on the agent's report"
new_repo r4
refused_run() {  # <label> <reason text> <audited> <read-count> <finding lines> <candidates lines>
    audit_inputs r4
    printf '%b' "$3" > "$TMP/r4.aud"; printf '%b' "$5" > "$TMP/r4.find"; printf '%b' "$6" > "$TMP/r4.cand"
    run record $(RUNARGS) $(STATUS_RUN r4 "$4") --at "$AT" --confirm
    local rec_rc=$rc rec_err=$err
    run status $(RUNARGS) $(STATUS_RUN r4 "$4")
    check "$1: record exits 1 with '$2', nothing written; status says so and exits 0" \
        bash -c '[ "$1" -eq 1 ] && grep -qF -- "$6" <<<"$2" && [ ! -e "$3/docs" ] && [ "$4" -eq 0 ] && grep -q "^Progress:" <<<"$5" && grep -qF -- "Record: not possible — " <<<"$5" && grep -qF -- "$6" <<<"$5"' _ "$rec_rc" "$rec_err" "$REPO" "$rc" "$out" "$2"
}
CAND='4\ta.py\n4\tb.py\n'
refused_run "a tracked path outside the candidates" "is not among the Candidates: c.py" 'c.py\n' 1 '' "$CAND"
refused_run "a duplicate audited path" "listed twice" 'a.py\na.py\n' 2 '' "$CAND"
refused_run "a count other than Read" "Audited holds 1 paths but Read says 2" 'a.py\n' 2 '' "$CAND"
refused_run "a finding file that was not audited" "a finding's file was not audited: b.py" 'a.py\n' 1 'b.py\n' "$CAND"
refused_run "an audited candidate not tracked at the revision" "is not tracked at the revision: gone.py" 'gone.py\n' 1 '' "$CAND"'4\tgone.py\n'
new_repo tab1
printf 'x\n' > "$REPO/t$(printf '\t')ab.py"; git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@example.invalid commit -qm tab; REV=$(git -C "$REPO" rev-parse HEAD)
printf '4\tt\tab.py\n' > "$TMP/tab.cand"; printf 't\tab.py\n' > "$TMP/tab.aud"; : > "$TMP/tab.find"
run record $(RUNARGS) --candidates "$TMP/tab.cand" --audited "$TMP/tab.aud" --read-count 1 --finding-files "$TMP/tab.find" --at "$AT" --confirm
check "a tracked path holding a TAB is refused as a control character, nothing written" \
    bash -c '[ "$1" -eq 1 ] && grep -qF "control character" <<<"$2" && [ ! -e "$3/docs" ]' _ "$rc" "$err" "$REPO"
audit_inputs r4
: > "$TMP/r4.aud"
run record $(RUNARGS) $(STATUS_RUN r4 0) --at "$AT" --confirm
check "a none line with --read-count 0 is accepted and records nothing to add" \
    bash -c '[ "$1" -eq 0 ] && [ ! -e "$2/docs" ]' _ "$rc" "$REPO"
run status $(RUNARGS) $(STATUS_RUN r4 0)
check "…and status says +0" has "$out" "Record: +0 files if recorded"

echo "progress: refusals on the records"
bad_record() {  # <label> <content> <reason text>
    new_repo "bad$((++N))"; mkdir -p "$REPO/docs/audit-progress"
    printf '%b' "$2" > "$REPO/docs/audit-progress/1-bad.tsv"
    audit_inputs "bad$N" a.py
    local ok=1
    run order --root "$REPO" --revision "$REV" < "$ENUM"; { [ "$rc" -eq 1 ] && has "$err" "1-bad.tsv" && has "$err" "$3"; } || ok=0
    run status $(RUNARGS); { [ "$rc" -eq 1 ] && has "$err" "1-bad.tsv" && has "$err" "$3"; } || ok=0
    run record $(RUNARGS) $(STATUS_RUN "bad$N" 1) --at "$AT" --confirm; { [ "$rc" -eq 1 ] && has "$err" "1-bad.tsv" && has "$err" "$3"; } || ok=0
    check "$1: refused naming the file by order, status and record" test "$ok" -eq 1
}
N=0
HEX40=0123456789abcdef0123456789abcdef01234567
bad_record "an unknown version" "# oss-audit progress v2 revision=$HEX40 scope=. recorded=0/0 repository=0/0\n" "unknown header or version"
bad_record "an unknown header" "hello\n" "unknown header or version"
bad_record "a malformed line" "# oss-audit progress v1 revision=$HEX40 scope=. recorded=0/0 repository=0/0\nnot-a-row\n" "malformed line"
bad_record "a short blob id" "# oss-audit progress v1 revision=$HEX40 scope=. recorded=0/0 repository=0/0\na.py\tabc123\n" "malformed line"
bad_record "conflict markers" "# oss-audit progress v1 revision=$HEX40 scope=. recorded=0/0 repository=0/0\n<<<<<<< HEAD\na.py\t$HEX40\n=======\n>>>>>>> x\n" "conflict marker"
new_repo link1; mkdir -p "$REPO/docs/audit-progress"; printf '# oss-audit progress v1 seed\n' > "$TMP/real.tsv"
ln -s "$TMP/real.tsv" "$REPO/docs/audit-progress/2-link.tsv"
run status $(RUNARGS)
check "a symlinked run file is refused by status, naming it" bash -c '[ "$1" -eq 1 ] && grep -q "2-link.tsv" <<<"$2"' _ "$rc" "$err"
run order --root "$REPO" --revision "$REV" < "$ENUM"
check "…and by order" test "$rc" -eq 1
new_repo link2; mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$REPO/docs"
audit_inputs link2 a.py
run record $(RUNARGS) $(STATUS_RUN link2 1) --at "$AT" --confirm
check "a symlinked docs is refused, nothing written" bash -c '[ "$1" -eq 1 ] && [ -z "$(ls "$2")" ]' _ "$rc" "$TMP/elsewhere"
new_repo link3; mkdir -p "$REPO/docs" "$TMP/elsewhere3"; ln -s "$TMP/elsewhere3" "$REPO/docs/audit-progress"
audit_inputs link3 a.py
run record $(RUNARGS) $(STATUS_RUN link3 1) --at "$AT" --confirm
check "a symlinked docs/audit-progress is refused, nothing written" bash -c '[ "$1" -eq 1 ] && [ -z "$(ls "$2")" ]' _ "$rc" "$TMP/elsewhere3"
new_repo at1; audit_inputs at1 a.py
for bad in 2026-11-27 20261127T101500 20261127t101500z "../x"; do
    run record $(RUNARGS) $(STATUS_RUN at1 1) --at "$bad" --confirm
    check "a malformed --at ($bad) is refused, nothing written" bash -c '[ "$1" -eq 1 ] && [ ! -e "$2/docs" ]' _ "$rc" "$REPO"
done
run record $(RUNARGS) $(STATUS_RUN at1 1) --at 20260101T000000Z --confirm
check "the run file's name carries exactly --at" test -f "$REPO/docs/audit-progress/20260101T000000Z-${REV:0:12}.tsv"
new_repo sha1; mkdir -p "$REPO/docs/audit-progress"
H64=$(printf '%064d' 7)
printf '# oss-audit progress v1 revision=%s scope=. recorded=1/4 repository=1/4\na.py\t%s\n' "$REV" "$H64" > "$REPO/docs/audit-progress/1-sha256.tsv"
run status $(RUNARGS)
check "a run file whose blob ids are 64 hex parses" bash -c '[ "$1" -eq 0 ] && grep -q "^Progress:" <<<"$2"' _ "$rc" "$out"
mkdir -p "$REPO/docs/audit-progress/sub.tsv" ; : > "$REPO/docs/audit-progress/notes.txt"
run status $(RUNARGS)
check "a directory named *.tsv and a non-tsv file are ignored" test "$rc" -eq 0
run status --root "$REPO" --revision "$REV" --budget 20 --enumerated "$ENUM" --scope sub
check "--scope without --repo is a usage error (2)" test "$rc" -eq 2

echo "progress: write failures"
new_repo wf1; audit_inputs wf1 a.py
mkdir -p "$REPO/docs"; : > "$REPO/docs/audit-progress"
run record $(RUNARGS) $(STATUS_RUN wf1 1) --at "$AT" --confirm
check "docs/audit-progress being a regular file is refused through 'progress: refused:', exit 1" \
    bash -c '[ "$1" -eq 1 ] && grep -q "^progress: refused: " <<<"$2" && ! grep -q Traceback <<<"$2"' _ "$rc" "$err"
new_repo wf2; audit_inputs wf2 a.py
mkdir -p "$REPO/docs/audit-progress"; chmod 555 "$REPO/docs/audit-progress"
if [ "$(id -u)" -eq 0 ]; then echo "  skip an unwritable directory: running as root"
else
    run record $(RUNARGS) $(STATUS_RUN wf2 1) --at "$AT" --confirm
    check "an unwritable docs/audit-progress is refused through 'progress: refused:', exit 1" \
        bash -c '[ "$1" -eq 1 ] && grep -q "^progress: refused: " <<<"$2" && ! grep -q Traceback <<<"$2"' _ "$rc" "$err"
fi
chmod 755 "$REPO/docs/audit-progress"

echo "progress: the skill's text"
check "outside ## Progress, every line mentioning progress (a § Progress call, a Progress: line, audit-progress) contains --progress" \
    bash -c '! awk "/^## Progress/ { on = 1; next } /^## / { on = 0 } !on" "$1" | grep -iE progress | grep -vq -- "--progress"' _ "$SKILL"
check "no line of SKILL.md outside ## Progress writes the directory in backticks" \
    bash -c '! grep -q "\`docs/audit-progress" <(awk "/^## Progress/ { on = 1; next } /^## / { on = 0 } !on" "$1")' _ "$SKILL"
check "## Progress exists, before ## Guardrails" \
    bash -c 'a=$(grep -n "^## Progress" "$1" | cut -d: -f1); b=$(grep -n "^## Guardrails" "$1" | cut -d: -f1); [ -n "$a" ] && [ "$a" -lt "$b" ]' _ "$SKILL"
check "## Progress opens with the line saying it runs only with --progress" \
    bash -c 'awk "/^## Progress/ {on=1; next} on && NF {print; exit}" "$1" | grep -q "only with \`--progress\`"' _ "$SKILL"
check "SKILL.md names the calls as progress <order|status|record>, and the helper's usage lists each" \
    bash -c 'grep -qF "progress <order|status|record>" "$1" || exit 1; for s in order status record; do grep -q "^    progress $s " "$2" || exit 1; done' _ "$SKILL" "$HELPER"
check "SKILL.md names a record --confirm call, and every line with 'record --' has --confirm" \
    bash -c 'grep -q "record --confirm" "$1" && ! grep "record --" "$1" | grep -vq -- "--confirm"' _ "$SKILL"
check "SKILL.md's ## Progress has a bullet each for order, status and the record question" \
    bash -c 'for k in "**\`order\`**" "**\`status\`**" "**The record question**"; do grep -qF -- "$k" "$1" || exit 1; done' _ "$SKILL"
check "the agent file names neither --progress nor audit-progress" \
    bash -c '! grep -qE -- "--progress|audit-progress" "$1"' _ "$AGENT"
check "grid.md pins the report line: Audited: <path>, <path>, … | none" \
    grep -qF 'Audited: <path>, <path>, … | none' "$GRID"
check "SKILL.md states the Audited parse: split on ', ', none is empty" \
    bash -c 'tr "\n" " " < "$1" | grep -q "splits the \`Audited:\` line on \`, \`" && grep -q "\`none\` is an empty file" "$1"' _ "$SKILL"
check "the helper is python3 -I stdlib only (its shebang is linted by ruff-check)" \
    bash -c 'head -n 1 "$1" | grep -q "^#!/usr/bin/env python3" && ! grep -E "^(import|from) " "$1" | grep -vqE "^import (argparse|os|re|stat|subprocess|sys)$"' _ "$HELPER"

echo
echo "progress: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
