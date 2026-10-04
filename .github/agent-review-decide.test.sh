#!/usr/bin/env bash
# Self-check for .github/agent-review-decide: what publish builds, on which
# parent, and whether it opens ready, over the paths the review loop can take
# — a clean gate, a failed one and its fallback, a conflict resolved or not,
# the kill switch, a salvaged build, a failed step and a finding left to a
# human. No network, no model. Run: bash .github/agent-review-decide.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DECIDE="$HERE/agent-review-decide"
VALIDATE="$HERE/agent-review-validate"
STAMP="$HERE/agent-review-stamp"
RENDER="$HERE/agent-review-render"
CYCLE="$HERE/agent-review-cycle"
CLASSES="$HERE/agent-review-cycle.classes"  # the shipped map; the project tunes its own
SCHEMA="$HERE/agent-review-schema.json"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

BASE=$(printf 'a%.0s' $(seq 1 40))
MAIN=$(printf 'b%.0s' $(seq 1 40))
JOBS="REVIEW_C1 OPENROUTER_C1 OPENROUTER_REFUTE_C1 REFEREE_C1 CLASSIFY_C1 REVIEW_C2 REFEREE_C2 CLASSIFY_C2
      REVIEW_C3 REFEREE_C3 FINAL_VERIFY CONFLICT_RESOLVE REVIEW_CONFLICT FINAL_VERIFY_CONFLICT"

# decide <dir> <expected stdout, one line> [VAR=value ...] — every job skipped,
# final-verify's outputs empty, unless a VAR=value says otherwise. The
# `unverified=` line goes to <dir>/unverified, the reasons to <dir>/reasons.
decide() {
    local dir=$1 want=$2; shift 2
    local -a env=(env -i PATH="$PATH" BASE_SHA="$BASE")
    local j
    for j in $JOBS; do env+=("R_$j=skipped"); done
    env+=("$@")
    mkdir -p "$dir"
    "${env[@]}" python3 -I "$DECIDE" --dir "$dir" --cap-verdict "$dir/cap.out" --reasons-out "$dir/reasons" \
        2>"$dir/stderr" > "$dir/stdout"
    grep '^unverified=' "$dir/stdout" > "$dir/unverified"
    grep -E '^(reviewers|refereed|gated)=' "$dir/stdout" | paste -sd' ' - > "$dir/facts"
    grep -vE '^(unverified|reviewers|refereed|gated)=' "$dir/stdout" | paste -sd' ' -
}
facts() {  # <label> <want> <dir> — what ran, as report words it, from the last decide in <dir>
    local got
    got=$(cat "$3/facts")
    if [ "$got" = "$2" ]; then echo "  ok   $1"; PASS=$((PASS + 1))
    else echo "  FAIL $1 (got: $got)"; FAIL=$((FAIL + 1)); fi
}
expect() {  # <label> <want> <dir> [VAR=value ...]
    local label=$1 want=$2 dir=$3; shift 3
    local got
    got=$(decide "$dir" "$want" "$@")
    if [ "$got" = "$want" ]; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label (got: $got)"; FAIL=$((FAIL + 1)); fi
}
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
envelope() {  # <file> <reviewer-id> <severity>
    mkdir -p "$(dirname "$1")"
    printf '{"findings":[{"id":"%s-1","severity":"%s"}]}\n' "$2" "$3" > "$1"
}
ledger() {  # <file> <id> <disposition>
    mkdir -p "$(dirname "$1")"
    printf '{"entries":[{"id":"%s","disposition":"%s"}]}\n' "$2" "$3" > "$1"
}
# --- artefacts the pipeline produces --------------------------------------------
# A scratch repository and the loop's own scripts: an envelope stamped by
# agent-review-stamp, the findings a referee is handed rendered by
# agent-review-render (its cycle's, plus what the previous classifier carried
# forward), its ledger normalised by agent-review-stamp against exactly those,
# and the classifier's verdict and carry from agent-review-cycle.
REPO="$TMP/repo"
mkdir -p "$REPO/src" "$REPO/docs"
git -C "$REPO" init -q
printf 'package x\n' > "$REPO/src/app.go"
printf '# Doc\n' > "$REPO/docs/a.md"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm base
RBASE=$(git -C "$REPO" rev-parse HEAD)
mkpatch() {  # <out> <lines of src/app.go after "package x"> [<src/b.go, absent from the base>]
    (cd "$REPO" && printf 'package x\n%s\n' "$2" > src/app.go \
        && { [ -z "${3:-}" ] || printf '%s\n' "$3" > src/b.go; } && git add -A \
        && git diff --cached --binary "$RBASE" > "$1"; git reset -q --hard "$RBASE")
}
mkpatch "$TMP/p0.patch" "// impl"
mkpatch "$TMP/p1.patch" "// impl
// fix 1"
mkpatch "$TMP/p2.patch" "// impl
// fix 1
// fix 2" "package x"
mkpatch "$TMP/p3.patch" "// impl
// fix 1
// fix 2
// fix 3" "package x
// fix 3"
# stamped <dir> <cycle> <severity> [<path>] — cycle n's Opus envelope, one
# finding, on src/app.go unless named. A fixed claim is verified by whether the
# cycle's delta touched that path: src/app.go every delta touches, src/b.go
# only cycle 2's and 3's, docs/a.md none.
stamped() {
    mkdir -p "$1/work" "$1/c$2/opus"
    printf '{"findings":[{"severity":"%s","path":"%s","line":1,"claim":"c","failure":"f"}]}\n' "$3" "${4:-src/app.go}" \
        > "$1/work/model-c$2.json"
    python3 -I "$STAMP" envelope --findings-file "$1/work/model-c$2.json" --reviewer "opus-c$2" --cycle "$2" \
        --scope full --model m --base "$RBASE" --patch "$TMP/p0.patch" --usage "$1/work/none" \
        --out "$1/c$2/opus/envelope.json" >/dev/null
}
# referee <dir> <cycle> <id:disposition:file>... — what the cycle's referee is
# handed, rendered; its ledger, normalised against exactly that.
referee() {
    local dir=$1 n=$2; shift 2
    local -a carried=()
    [ "$n" -gt 1 ] && carried=(--carried "$dir/work/carry-c$((n - 1)).json")
    python3 -I "$RENDER" inputs --title "cycle $n" --findings "$dir/c$n/opus/envelope.json" ${carried[@]+"${carried[@]}"} \
        --out-md "$dir/work/inputs-c$n.md" --out-json "$dir/work/handed-c$n.json"
    python3 -I - "$dir/work/ledger-model-c$n.json" "$@" <<'PY'
import json, sys
entries = [dict(zip(("id", "disposition", "files", "duplicate_of"), spec.split(":")), reason="r")
           for spec in sys.argv[2:]]
for e in entries:
    e["files"] = [e["files"]]
json.dump({"entries": entries}, open(sys.argv[1], "w"))
PY
    python3 -I "$STAMP" ledger --model-file "$dir/work/ledger-model-c$n.json" --findings "$dir/work/handed-c$n.json" \
        --cycle "$n" --out "$dir/c$n/fix-ledger.json" >/dev/null
}
# classify <dir> <cycle> <max> — the cycle's verdict (c<n>/verdict.txt for
# cycles 1 and 2, cap.out for the last) and what it carries forward.
classify() {
    local dir=$1 n=$2 max=$3
    local -a carried=()
    [ "$n" -gt 1 ] && carried=(--findings "$dir/work/carry-c$((n - 1)).json")
    (cd "$REPO" && python3 -I "$CYCLE" --classes "$CLASSES" --base "$RBASE" --prev "$TMP/p$((n - 1)).patch" \
        --new "$TMP/p$n.patch" --ledger "$dir/c$n/fix-ledger.json" --findings "$dir/c$n/opus/envelope.json" \
        ${carried[@]+"${carried[@]}"} --cycle "$n" --max "$max" --carry-out "$dir/work/carry-c$n.json") > "$dir/work/verdict-c$n"
    [ "$n" -lt 3 ] && cp "$dir/work/verdict-c$n" "$dir/c$n/verdict.txt"
    cp "$dir/work/verdict-c$n" "$dir/cap.out"
}

CLEAN=(R_REVIEW_C1=success R_OPENROUTER_C1=success R_OPENROUTER_REFUTE_C1=success R_REFEREE_C1=success
       R_CLASSIFY_C1=success R_FINAL_VERIFY=success
       FV_PARENT="$MAIN" FV_CONFLICT=false FV_CANDIDATE=candidate-c1 FV_GATE=passed FV_FALLBACK=none)

echo "a clean gate"
expect "the gated candidate opens ready, on the default branch final-verify fetched" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/clean" "${CLEAN[@]}"
check "  steps.json records every job's result, and validates" \
    python3 -I "$VALIDATE" "$SCHEMA#steps" "$TMP/clean/steps.json"
check "  final-verify-conflict among them" jq -e '.["final-verify-conflict"] == "skipped" and .["referee-c1"] == "success"' \
    "$TMP/clean/steps.json"
expect "a result outside the four is read as skipped, never as success" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/odd" "${CLEAN[@]}" R_REVIEW_C2=weird
check "  in steps.json" jq -e '.["review-c2"] == "skipped"' "$TMP/odd/steps.json"

echo "a failed gate (#18)"
expect "the implementer's patch, when its fallback gate passed, as a degraded draft" \
    "artifact=agent-patch parent=$MAIN degraded=true draft=true" "$TMP/fb-pass" "${CLEAN[@]}" \
    R_FINAL_VERIFY=failure FV_GATE=failed FV_FALLBACK=passed
expect "the newest good candidate, when the fallback failed too" \
    "artifact=candidate-c1 parent=$MAIN degraded=true draft=true" "$TMP/fb-fail" "${CLEAN[@]}" \
    R_FINAL_VERIFY=failure FV_GATE=failed FV_FALLBACK=failed
expect "a gate failed on a job that still read success is degraded all the same" \
    "artifact=candidate-c1 parent=$MAIN degraded=true draft=true" "$TMP/fb-odd" "${CLEAN[@]}" FV_GATE=failed
check "  and steps.json says final-verify failed" jq -e '.["final-verify"] == "failure"' "$TMP/fb-odd/steps.json"

echo "base drift (#5, #23)"
CONFLICT=("${CLEAN[@]}" FV_CONFLICT=true FV_GATE=skipped R_CONFLICT_RESOLVE=success R_REVIEW_CONFLICT=success)
expect "a resolution gated on the default branch opens ready, on that commit" \
    "artifact=candidate-conflict parent=$MAIN degraded=false draft=false" "$TMP/res" "${CONFLICT[@]}" \
    R_FINAL_VERIFY_CONFLICT=success FVC_GATE=passed
expect "a resolution whose gate failed is a degraded draft" \
    "artifact=candidate-conflict parent=$MAIN degraded=true draft=true" "$TMP/res-fail" "${CONFLICT[@]}" \
    R_FINAL_VERIFY_CONFLICT=failure FVC_GATE=failed
expect "a resolution the stamp refused is never chosen: the candidate on the commit it started from" \
    "artifact=candidate-c1 parent=$BASE degraded=true draft=true" "$TMP/res-refused" "${CONFLICT[@]}" \
    R_FINAL_VERIFY_CONFLICT=failure FVC_GATE=refused
expect "no resolution gated: the candidate on the commit the run started from, degraded" \
    "artifact=candidate-c1 parent=$BASE degraded=true draft=true" "$TMP/unres" "${CLEAN[@]}" FV_CONFLICT=true \
    FV_GATE=skipped R_CONFLICT_RESOLVE=failure
expect "final-verify chose nothing: no candidate was vouched, so the implementer's patch on that commit, degraded" \
    "artifact=agent-patch parent=$BASE degraded=true draft=true" "$TMP/nofv" R_REVIEW_C1=success \
    R_REFEREE_C1=success R_FINAL_VERIFY=failure
facts "  and nothing claims a referee's fix or a gate" "reviewers=opus refereed=0 gated=none" "$TMP/nofv"
expect "a parent that is not a commit is never taken" \
    "artifact=agent-patch parent=$BASE degraded=true draft=true" "$TMP/badparent" "${CLEAN[@]}" FV_PARENT='HEAD~1'

echo "a candidate the manifest does not vouch for"
C2V=("${CLEAN[@]}" R_REVIEW_C2=success R_REFEREE_C2=success R_CLASSIFY_C2=success)
expect "cycle 2's refused: the older candidate vouch accepted, gated, as a degraded draft" \
    "artifact=candidate-c1 parent=$MAIN degraded=true draft=true" "$TMP/vouch-c1" "${C2V[@]}" \
    FV_CANDIDATE=candidate-c1 FV_REFUSED=candidate-c2
facts "  one cycle's fixes in what is published, gated" "reviewers=opus,openrouter refereed=1 gated=passed" \
    "$TMP/vouch-c1"
expect "every candidate refused: the implementer's patch, gated, as a degraded draft" \
    "artifact=agent-patch parent=$MAIN degraded=true draft=true" "$TMP/vouch-none" "${C2V[@]}" \
    FV_CANDIDATE=agent-patch FV_REFUSED=candidate-c2,candidate-c1
facts "  no referee's fix in what is published" "reviewers=opus,openrouter refereed=0 gated=passed" "$TMP/vouch-none"
expect "  an empty refusal list degrades nothing: the newest, ready" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=false" "$TMP/vouch-ok" "${C2V[@]}" \
    FV_CANDIDATE=candidate-c2 FV_REFUSED=
facts "  two cycles' fixes, gated" "reviewers=opus,openrouter refereed=2 gated=passed" "$TMP/vouch-ok"

echo "what ran, for report's wording"
expect "a clean run" "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/facts-clean" "${CLEAN[@]}"
facts "  reviewed by both, one cycle refereed, gated" "reviewers=opus,openrouter refereed=1 gated=passed" \
    "$TMP/facts-clean"
expect "a failed gate and a failed fallback" "artifact=candidate-c1 parent=$MAIN degraded=true draft=true" \
    "$TMP/facts-fail" "${CLEAN[@]}" R_FINAL_VERIFY=failure FV_GATE=failed FV_FALLBACK=failed
facts "  gated, and failed" "reviewers=opus,openrouter refereed=1 gated=failed" "$TMP/facts-fail"
expect "the fallback passed" "artifact=agent-patch parent=$MAIN degraded=true draft=true" "$TMP/facts-fb" \
    "${CLEAN[@]}" R_FINAL_VERIFY=failure FV_GATE=failed FV_FALLBACK=passed
facts "  the implementer's patch: no referee's fix, gated and passed" \
    "reviewers=opus,openrouter refereed=0 gated=passed" "$TMP/facts-fb"
expect "a salvaged build" "artifact=agent-patch parent=$MAIN degraded=false draft=false" "$TMP/facts-salv" \
    R_FINAL_VERIFY=success FV_PARENT="$MAIN" FV_CONFLICT=false FV_CANDIDATE=agent-patch FV_GATE=skipped
facts "  no review, no referee, no gate" "reviewers= refereed=0 gated=none" "$TMP/facts-salv"
mkdir -p "$TMP/or-skip/c1/openrouter"
echo "no key" > "$TMP/or-skip/c1/openrouter/skipped"
expect "an OpenRouter review that skipped itself" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/or-skip" "${CLEAN[@]}"
facts "  is not counted as a review" "reviewers=opus refereed=1 gated=passed" "$TMP/or-skip"
expect "a resolution gated on the default branch" "artifact=candidate-conflict parent=$MAIN degraded=false draft=false" \
    "$TMP/facts-res" "${CONFLICT[@]}" R_FINAL_VERIFY_CONFLICT=success FVC_GATE=passed
facts "  the resolution of cycle 1's candidate, gated" "reviewers=opus,openrouter refereed=1 gated=passed" \
    "$TMP/facts-res"
expect "no resolution gated" "artifact=candidate-c1 parent=$BASE degraded=true draft=true" "$TMP/facts-unres" \
    "${CLEAN[@]}" FV_CONFLICT=true FV_GATE=skipped R_CONFLICT_RESOLVE=failure
facts "  on the commit it started from, ungated" "reviewers=opus,openrouter refereed=1 gated=none" "$TMP/facts-unres"

echo "the kill switch, a salvaged build, a failed step"
expect "AGENT_REVIEW_MAX_CYCLES=0: c1 reviews and the gate, findings reported, ready" \
    "artifact=agent-patch parent=$MAIN degraded=false draft=false" "$TMP/kill" R_REVIEW_C1=success \
    R_OPENROUTER_C1=success R_FINAL_VERIFY=success FV_PARENT="$MAIN" FV_CONFLICT=false FV_CANDIDATE=agent-patch \
    FV_GATE=passed FV_FALLBACK=none
envelope "$TMP/kill/c1/opus/envelope.json" opus-c1 must
expect "  even with a must on record, which no referee acted on" \
    "artifact=agent-patch parent=$MAIN degraded=false draft=false" "$TMP/kill" R_REVIEW_C1=success \
    R_FINAL_VERIFY=success FV_PARENT="$MAIN" FV_CONFLICT=false FV_CANDIDATE=agent-patch FV_GATE=passed
expect "a salvaged build: the gate skipped is not a failure (publish drafts it as unfinished)" \
    "artifact=agent-patch parent=$MAIN degraded=false draft=false" "$TMP/salvaged" R_REVIEW_C1=success \
    R_FINAL_VERIFY=success FV_PARENT="$MAIN" FV_CONFLICT=false FV_CANDIDATE=agent-patch FV_GATE=skipped
expect "a failed review step is a degraded draft" \
    "artifact=candidate-c1 parent=$MAIN degraded=true draft=true" "$TMP/or-fail" "${CLEAN[@]}" R_OPENROUTER_C1=failure
expect "a cancelled one too" \
    "artifact=candidate-c1 parent=$MAIN degraded=true draft=true" "$TMP/cancel" "${CLEAN[@]}" R_REFEREE_C2=cancelled

echo "a finding left to a human (#16)"
mkdir -p "$TMP/cap"
echo "contested=opus-c1-1" > "$TMP/cap/cap.out"
expect "a must contested at the cap drafts, without degrading" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=true" "$TMP/cap" "${CLEAN[@]}"
check "  and says which" grep -q "contested at the cycle cap (opus-c1-1)" "$TMP/cap/stderr"
mkdir -p "$TMP/capbad" && printf 'next=false\n' > "$TMP/capbad/cap.out" && chmod 000 "$TMP/capbad/cap.out"
if [ -r "$TMP/capbad/cap.out" ]; then
    echo "  ok   (an unreadable cap verdict is not testable as this user: skipped)"; PASS=$((PASS + 1))
else
    expect "an unreadable cap verdict is a contest, not a pass" \
        "artifact=candidate-c1 parent=$MAIN degraded=false draft=true" "$TMP/capbad" "${CLEAN[@]}"
fi
chmod 600 "$TMP/capbad/cap.out" 2>/dev/null
expect "no cap verdict at all is no contest" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/nocap" "${CLEAN[@]}"
ledger "$TMP/human/c1/fix-ledger.json" opus-c1-1 needs_human
expect "a needs_human disposition drafts" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=true" "$TMP/human" "${CLEAN[@]}"
envelope "$TMP/unres-f/c1/openrouter/envelope.json" openrouter-c1 should
ledger "$TMP/unres-f/c1/fix-ledger.json" other-1 fixed
expect "a should the last referee left out of its ledger drafts" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=true" "$TMP/unres-f" "${CLEAN[@]}"
envelope "$TMP/consider/c1/opus/envelope.json" opus-c1 consider
ledger "$TMP/consider/c1/fix-ledger.json" other-1 fixed
expect "  a consider left out does not" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/consider" "${CLEAN[@]}"
envelope "$TMP/confl/conflict/opus/envelope.json" opus-conflict must
expect "a must on the conflict resolution, which no referee settles, drafts" \
    "artifact=candidate-conflict parent=$MAIN degraded=false draft=true" "$TMP/confl" "${CONFLICT[@]}" \
    R_FINAL_VERIFY_CONFLICT=success FVC_GATE=passed

echo "every cycle's latest disposition, not only the last referee's (downstream-project #173 integration)"
C2=("${CLEAN[@]}" R_REVIEW_C2=success R_REFEREE_C2=success R_CLASSIFY_C2=success FV_CANDIDATE=candidate-c2)
envelope "$TMP/c1def/c1/opus/envelope.json" opus-c1 must
ledger "$TMP/c1def/c1/fix-ledger.json" opus-c1-1 deferred
envelope "$TMP/c1def/c2/opus/envelope.json" opus-c2 should
ledger "$TMP/c1def/c2/fix-ledger.json" opus-c2-1 fixed
expect "a cycle-1 must deferred, a clean cycle 2 after it: still a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/c1def" "${C2[@]}"
check "  and says which" grep -q "latest disposition is deferred (opus-c1-1)" "$TMP/c1def/stderr"
envelope "$TMP/c1open/c1/openrouter/envelope.json" openrouter-c1 should
ledger "$TMP/c1open/c1/fix-ledger.json" other-1 fixed
envelope "$TMP/c1open/c2/opus/envelope.json" opus-c2 should
ledger "$TMP/c1open/c2/fix-ledger.json" opus-c2-1 fixed
expect "a cycle-1 should no ledger mentions, a clean cycle 2: a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/c1open" "${C2[@]}"
check "  read as unresolved" grep -q "latest disposition is unresolved (openrouter-c1-1)" "$TMP/c1open/stderr"
# Carried forward (downstream-project #173 integration): cycle 1 defers a must, so its
# classifier carries it into cycle 2, whose referee is handed it and settles
# it. Built by the scripts the workflow runs, so the state is one production
# can create.
stamped "$TMP/c1later" 1 must
referee "$TMP/c1later" 1 opus-c1-1:deferred:src/app.go
classify "$TMP/c1later" 1 2
check "  cycle 1 carries the deferred must forward" \
    jq -e '[.findings[] | [.id, .open_as, .reviewer]] == [["opus-c1-1","deferred","opus-c1"]]' \
    "$TMP/c1later/work/carry-c1.json"
stamped "$TMP/c1later" 2 should
referee "$TMP/c1later" 2 opus-c2-1:fixed:src/app.go opus-c1-1:fixed:src/app.go
check "  cycle 2's referee is handed it, and its ledger keeps the disposition" \
    jq -e '[.entries[].id] == ["opus-c2-1","opus-c1-1"]' "$TMP/c1later/c2/fix-ledger.json"
classify "$TMP/c1later" 2 2
expect "  cycle 2 fixes it with a delta that touches its file: the latest disposition, ready" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=false" "$TMP/c1later" "${C2[@]}"
stamped "$TMP/c1untouched" 1 must docs/a.md
referee "$TMP/c1untouched" 1 opus-c1-1:deferred:src/app.go
classify "$TMP/c1untouched" 1 2
stamped "$TMP/c1untouched" 2 should
referee "$TMP/c1untouched" 2 opus-c2-1:fixed:src/app.go opus-c1-1:fixed:docs/a.md
classify "$TMP/c1untouched" 2 2
check "  cycle 2 marking it fixed with no change behind it is reported unverified" \
    grep -qx 'unverified=opus-c1-1' "$TMP/c1untouched/cap.out"
expect "  so the pull request is a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/c1untouched" "${C2[@]}"
check "  and the unverified id is handed on" grep -qx 'unverified=opus-c1-1' "$TMP/c1untouched/unverified"
check "  with the reason, for the synthesis' banner" \
    grep -qx 'a finding marked fixed whose files the cycle-2 delta never touched (opus-c1-1)' \
    "$TMP/c1untouched/reasons"
envelope "$TMP/dupfix/c1/opus/envelope.json" opus-c1 must
envelope "$TMP/dupfix/c1/openrouter/envelope.json" openrouter-c1 should
printf '{"entries":[{"id":"opus-c1-1","disposition":"fixed"},{"id":"openrouter-c1-1","disposition":"deferred","duplicate_of":"opus-c1-1"}]}\n' \
    > "$TMP/dupfix/c1/fix-ledger.json"
expect "  a duplicate takes its root's disposition: ready" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=false" "$TMP/dupfix" "${CLEAN[@]}"
envelope "$TMP/lastdef/c1/opus/envelope.json" opus-c1 should
ledger "$TMP/lastdef/c1/fix-ledger.json" opus-c1-1 deferred
expect "a should the last referee deferred drafts" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=true" "$TMP/lastdef" "${CLEAN[@]}"
mkdir -p "$TMP/unver"
printf 'next=false\nreason=delta_no_rereview\nunverified=opus-c1-1\n' > "$TMP/unver/cap.out"
expect "a fix the last delta never touched (unverified=) drafts" \
    "artifact=candidate-c1 parent=$MAIN degraded=false draft=true" "$TMP/unver" "${CLEAN[@]}"

echo "an unverified fix in any cycle, not only the last (downstream-project #173 integration)"
# c1: a should marked fixed whose files c1's delta never touched; c1 goes on
# for another reason (a delta to re-review); c2 is clean. Only the last
# cycle's verdict used to be read, so this opened ready.
envelope "$TMP/unv1/c1/opus/envelope.json" opus-c1 should
ledger "$TMP/unv1/c1/fix-ledger.json" opus-c1-1 fixed
printf 'next=true\nreason=delta_rereview\nunverified=opus-c1-1\n' > "$TMP/unv1/c1/verdict.txt"
envelope "$TMP/unv1/c2/opus/envelope.json" opus-c2 should
ledger "$TMP/unv1/c2/fix-ledger.json" opus-c2-1 fixed
printf 'next=false\nreason=delta_no_rereview\n' > "$TMP/unv1/c2/verdict.txt"
cp "$TMP/unv1/c2/verdict.txt" "$TMP/unv1/cap.out"
expect "a cycle-1 fix its delta never touched, cycle 2 clean: a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/unv1" "${C2[@]}"
check "  and says which cycle and which finding" grep -q "cycle-1 delta never touched (opus-c1-1)" "$TMP/unv1/stderr"
# Built by the scripts: cycle 1's fix is unverified, so it is carried
# forward as such, and cycle 2's referee fixes it with a delta that touches it.
stamped "$TMP/unv2" 1 should src/b.go
referee "$TMP/unv2" 1 opus-c1-1:fixed:docs/a.md
classify "$TMP/unv2" 1 3
check "  a fix cycle 1's delta never touched is carried forward as unverified" \
    jq -e '[.findings[] | [.id, .open_as]] == [["opus-c1-1","unverified"]]' "$TMP/unv2/work/carry-c1.json"
stamped "$TMP/unv2" 2 should
referee "$TMP/unv2" 2 opus-c2-1:fixed:src/app.go opus-c1-1:fixed:src/app.go
classify "$TMP/unv2" 2 2
expect "  a later cycle that fixes it, its own delta touching the files: ready" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=false" "$TMP/unv2" "${C2[@]}"
check "  and nothing is handed on as unverified" grep -qx 'unverified=' "$TMP/unv2/unverified"
mkdir -p "$TMP/unv3"
cp -R "$TMP/unv2/c1" "$TMP/unv2/c2" "$TMP/unv3/"
printf 'next=false\nreason=delta_no_rereview\nunverified=opus-c1-1\n' > "$TMP/unv3/c2/verdict.txt"
cp "$TMP/unv3/c2/verdict.txt" "$TMP/unv3/cap.out"
expect "  a later ledger that marks it fixed again, unverified again: a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/unv3" "${C2[@]}"
mkdir -p "$TMP/unv4"
cp -R "$TMP/unv2/c1" "$TMP/unv2/c2" "$TMP/unv4/"
rm "$TMP/unv4/c2/verdict.txt"
expect "  a later fix whose cycle left no verdict at all is not taken as verified: a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/unv4" "${C2[@]}"
mkdir -p "$TMP/unv5"
cp -R "$TMP/unv2/c1" "$TMP/unv5/"
envelope "$TMP/unv5/c2/opus/envelope.json" opus-c2 should
printf '{"entries":[{"id":"opus-c2-1","disposition":"fixed"},{"id":"opus-c1-1","disposition":"deferred"}]}\n' \
    > "$TMP/unv5/c2/fix-ledger.json"
printf 'next=false\nreason=delta_no_rereview\n' > "$TMP/unv5/c2/verdict.txt"
expect "  a later ledger that defers it instead: a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/unv5" "${C2[@]}"
C3=("${C2[@]}" R_REVIEW_C3=success R_REFEREE_C3=success FV_CANDIDATE=candidate-c3)
# Built by the scripts: cycle 1's fix is unverified, cycle 2's referee leaves
# it out (unresolved, so carried again), and cycle 3 fixes it.
stamped "$TMP/unv6" 1 should src/b.go
referee "$TMP/unv6" 1 opus-c1-1:fixed:docs/a.md
classify "$TMP/unv6" 1 3
stamped "$TMP/unv6" 2 should
referee "$TMP/unv6" 2 opus-c2-1:fixed:src/app.go
classify "$TMP/unv6" 2 3
check "  a carried finding the next ledger leaves out is carried again, unresolved" \
    jq -e '[.findings[] | [.id, .open_as]] == [["opus-c1-1","unresolved"]]' "$TMP/unv6/work/carry-c2.json"
stamped "$TMP/unv6" 3 should
referee "$TMP/unv6" 3 opus-c3-1:fixed:src/app.go opus-c1-1:fixed:src/app.go
classify "$TMP/unv6" 3 3
expect "  cycle 3, which no classifier follows, verified by the cap verdict: ready" \
    "artifact=candidate-c3 parent=$MAIN degraded=false draft=false" "$TMP/unv6" "${C3[@]}"

echo "a later cycle answers an unverified id through its group root"
# Cycle 1's should is fixed on a file its delta never touched; cycle 2 (the
# cap) refutes it directly: a refuted should ends on the referee's word, as the
# classifier reads it.
stamped "$TMP/unv7" 1 should src/b.go
referee "$TMP/unv7" 1 opus-c1-1:fixed:docs/a.md
classify "$TMP/unv7" 1 2
stamped "$TMP/unv7" 2 should
referee "$TMP/unv7" 2 opus-c2-1:fixed:src/app.go opus-c1-1:refuted:src/app.go
classify "$TMP/unv7" 2 2
expect "  refuted later: settled, ready" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=false" "$TMP/unv7" "${C2[@]}"
# The same should filed as a duplicate of a refuted finding: the group root is
# refuted, so the verdict is the root's — the same answer as refuting it.
stamped "$TMP/unv8" 1 should src/b.go
referee "$TMP/unv8" 1 opus-c1-1:fixed:docs/a.md
classify "$TMP/unv8" 1 2
stamped "$TMP/unv8" 2 should
referee "$TMP/unv8" 2 opus-c2-1:refuted:src/app.go opus-c1-1:fixed:docs/a.md:opus-c2-1
classify "$TMP/unv8" 2 2
expect "  fixed as a duplicate of a refuted should: read through the root, ready" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=false" "$TMP/unv8" "${C2[@]}"
# A must laundered the same way stays open: a refuted must is contested at the cap.
stamped "$TMP/unv9" 1 must docs/a.md
referee "$TMP/unv9" 1 opus-c1-1:fixed:docs/a.md
classify "$TMP/unv9" 1 2
stamped "$TMP/unv9" 2 should
referee "$TMP/unv9" 2 opus-c2-1:refuted:src/app.go opus-c1-1:fixed:docs/a.md:opus-c2-1
classify "$TMP/unv9" 2 2
expect "  a must filed as a duplicate of a refuted finding: contested at the cap, draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/unv9" "${C2[@]}"
# Fixed later on a file the later delta never touched: still unverified.
stamped "$TMP/unv10" 1 should docs/a.md
referee "$TMP/unv10" 1 opus-c1-1:fixed:docs/a.md
classify "$TMP/unv10" 1 2
stamped "$TMP/unv10" 2 should
referee "$TMP/unv10" 2 opus-c2-1:fixed:src/app.go opus-c1-1:fixed:docs/b.md
classify "$TMP/unv10" 2 2
expect "  re-fixed later without touching its file: still a draft" \
    "artifact=candidate-c2 parent=$MAIN degraded=false draft=true" "$TMP/unv10" "${C2[@]}"

echo "refusals"
check "a candidate outside the lane's five refuses" bash -c "! env -i PATH='$PATH' BASE_SHA=$BASE FV_PARENT=$MAIN \
    FV_CONFLICT=false FV_CANDIDATE=synthesis python3 -I '$DECIDE' --dir '$TMP/r1' >/dev/null 2>&1"
check "a chosen candidate the vouch refused refuses" bash -c "! env -i PATH='$PATH' BASE_SHA=$BASE FV_PARENT=$MAIN \
    FV_CONFLICT=false FV_CANDIDATE=candidate-c1 FV_GATE=passed FV_REFUSED=candidate-c1 \
    python3 -I '$DECIDE' --dir '$TMP/r3' >/dev/null 2>&1"
check "no parent and no base refuses" bash -c "! env -i PATH='$PATH' python3 -I '$DECIDE' --dir '$TMP/r2' >/dev/null 2>&1"
check "no --dir refuses" bash -c "! python3 -I '$DECIDE' >/dev/null 2>&1"

echo
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
