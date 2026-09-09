#!/usr/bin/env bash
# Feed plan-challenge-gate.sh the states it must deny and the ones it must let
# through. Same discipline as the other guard suites here: every case was written
# by breaking its own rule and watching the hook flip.
#
# Both evidence legs are stubbed as directories — CODEX_RECEIPTS_DIR for the
# receipts codex-run writes, CODEX_SESSIONS_DIR for the rollouts Codex writes —
# so the suite needs neither Codex, nor the plugin, nor a network.
#
# The suite this replaces stubbed the Codex CLI as a .mjs the hook ran *through*
# node, which meant every case silently depended on node being on PATH. Under a
# real hook PATH node is absent, the probe exited 127, and the hook read that as
# "Codex does not know this job" and denied every plan. Nothing here shells out
# at all now, which is why that class of case is gone rather than covered.
set -uo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/plan-challenge-gate.sh"
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0
FAIL=0

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

RECEIPTS="$TMPROOT/receipts"
SESSIONS="$TMPROOT/sessions/2026/09/02"
mkdir -p "$RECEIPTS" "$SESSIONS"

marker_for() { echo "$TMPROOT/claude-plan-challenged-$1"; }

# receipt <thread> [cwd] [age-seconds] [kind]
# `kind` defaults to the one the gate accepts. Every other value is a case, not
# a variation: the gate's job is to tell a plan challenge from any other Codex
# run that happened to finish here.
receipt() {
    local thread="$1" cwd="${2:-$PROJECT_DIR}" age="${3:-60}" kind="${4:-challenge}"
    {
        echo "thread_id=$thread"
        echo "kind=$kind"
        echo "cwd=$cwd"
        echo "finished_at=$(( $(date -u +%s) - age ))"
    } >"$RECEIPTS/$thread"
}

rollout() { : >"$SESSIONS/rollout-2026-09-02T10-00-00-$1.jsonl"; }

# run_case <label> <session> <want: allow|deny> [want-output substring]
run_case() {
    local label="$1" session="$2" want="$3" want_out="${4:-}"
    local out
    out=$(printf '{"session_id":"%s"}' "$session" \
        | env TMPDIR="$TMPROOT" CLAUDE_PROJECT_DIR="$PROJECT_DIR" \
              CODEX_RECEIPTS_DIR="$RECEIPTS" CODEX_SESSIONS_DIR="$TMPROOT/sessions" \
              bash "$HOOK" 2>&1)

    local got="allow"
    [ -n "$out" ] && got="deny"

    if [ "$got" != "$want" ]; then
        echo "  FAIL $label (want $want, got $got)"
        echo "       ${out:0:160}"
        FAIL=$((FAIL + 1))
        return
    fi
    if [ -n "$want_out" ] && [[ "$out" != *"$want_out"* ]]; then
        echo "  FAIL $label (output missing '$want_out')"
        echo "       ${out:0:200}"
        FAIL=$((FAIL + 1))
        return
    fi
    echo "  ok   $label"
    PASS=$((PASS + 1))
}

echo "plan-challenge-gate:"

# No marker at all: the ordinary first call.
run_case 'no marker denies, with the commands' s1 deny 'codex-run challenge'

# The case the thread id exists for. An empty marker is what `touch` leaves, and
# accepting it taught that a deny is cleared by manufacturing the evidence file.
: >"$(marker_for s2)"
run_case 'an empty marker denies' s2 deny 'must contain the thread id'
[ -f "$(marker_for s2)" ] && { echo "  FAIL an empty marker survived"; FAIL=$((FAIL + 1)); } \
    || { echo "  ok   an empty marker is cleared"; PASS=$((PASS + 1)); }

# A plausible-looking id with nothing behind it.
echo "thread-invented" >"$(marker_for s3)"
run_case 'a thread with no receipt denies' s3 deny 'No codex-run receipt'

# A receipt whose run happened somewhere else. Receipts are per-clone, but a
# shared CODEX_RECEIPTS_DIR or a copied file would otherwise let another
# checkout's challenge stand in for this one.
receipt thread-elsewhere /somewhere/else
rollout thread-elsewhere
echo "thread-elsewhere" >"$(marker_for s4)"
run_case 'a receipt from another checkout denies' s4 deny 'not in this project'

# Old enough to have argued against a different plan.
receipt thread-stale "$PROJECT_DIR" 99999
rollout thread-stale
echo "thread-stale" >"$(marker_for s5)"
run_case 'a receipt outside the age window denies' s5 deny 'outside the'

# A receipt is self-issued, so leg 2 is what an agent cannot author: no rollout,
# no pass — even with a perfectly shaped receipt.
receipt thread-noroll
echo "thread-noroll" >"$(marker_for s6)"
run_case 'a receipt with no Codex rollout denies' s6 deny 'no session rollout'

# Malformed rather than absent: must deny, and must not crash on the arithmetic.
{ echo "thread_id=thread-bad"; echo "kind=challenge"; echo "cwd=$PROJECT_DIR"; echo "finished_at=soon"; } >"$RECEIPTS/thread-bad"
rollout thread-bad
echo "thread-bad" >"$(marker_for s7)"
run_case 'an unparseable finish time denies' s7 deny 'no readable finish time'

# The real thing: both legs satisfied.
receipt thread-real
rollout thread-real
echo "thread-real" >"$(marker_for s8)"
run_case 'a finished challenge in this project allows' s8 allow
[ -f "$(marker_for s8)" ] && { echo "  FAIL the marker survived, so the gate would never deny again"; FAIL=$((FAIL + 1)); } \
    || { echo "  ok   the marker is consumed"; PASS=$((PASS + 1)); }

# Whitespace around the id is the shape `echo` leaves; it must not read as empty.
printf '  thread-real \n' >"$(marker_for s9)"
run_case 'a padded id still allows' s9 allow

# The hole this suite was written blind to: the gate read the receipt's checkout
# and its age but never what the run *was*, so a `codex-run review` finished in
# the same session satisfied a plan challenge. 12 such receipts were on disk in
# the clone where this was found.
receipt thread-review "$PROJECT_DIR" 60 review
rollout thread-review
echo "thread-review" >"$(marker_for s14)"
run_case 'a review receipt is not a plan challenge' s14 deny 'kind=review'

# `ask` is refused for the same reason one step smaller. AGENTS.md § Codex uses
# it for refuting review findings and for second opinions, so accepting it would
# make any free-form turn count as a challenge.
receipt thread-ask "$PROJECT_DIR" 60 ask
rollout thread-ask
echo "thread-ask" >"$(marker_for s15)"
run_case 'a free-form ask receipt is not a plan challenge' s15 deny 'kind=ask'

# A receipt with the line absent rather than wrong — a hand-written one, or one
# from before codex-run recorded the mode. Absent must not read as acceptable.
{ echo "thread_id=thread-nokind"; echo "cwd=$PROJECT_DIR"; echo "finished_at=$(date -u +%s)"; } >"$RECEIPTS/thread-nokind"
rollout thread-nokind
echo "thread-nokind" >"$(marker_for s16)"
run_case 'a receipt with no kind at all denies' s16 deny 'kind=<none>'

# Fails open on leg 2 only: --ephemeral runs, or a custom CODEX_HOME, persist no
# session to look at. The receipt checks still stand.
receipt thread-nosessions
echo "thread-nosessions" >"$(marker_for s10)"
out=$(printf '{"session_id":"s10"}' \
    | env TMPDIR="$TMPROOT" CLAUDE_PROJECT_DIR="$PROJECT_DIR" \
          CODEX_RECEIPTS_DIR="$RECEIPTS" CODEX_SESSIONS_DIR="$TMPROOT/no-such-sessions" \
          bash "$HOOK" 2>&1)
if [ -z "$out" ]; then
    echo "  ok   no sessions dir skips leg 2 rather than denying"
    PASS=$((PASS + 1))
else
    echo "  FAIL missing sessions dir should skip leg 2, got: ${out:0:120}"
    FAIL=$((FAIL + 1))
fi

# A PATH holding only what the hook needs before its jq check, and no jq. Shadowing
# jq with a failing stub would not do: `command -v jq` would still find it.
NOJQ="$TMPROOT/nojq"
mkdir -p "$NOJQ"
ln -sf /bin/cat "$NOJQ/cat"
out=$(printf '{"session_id":"s11"}' | env PATH="$NOJQ" TMPDIR="$TMPROOT" /bin/bash "$HOOK" 2>&1)
if [ -z "$out" ]; then
    echo "  ok   no jq allows"
    PASS=$((PASS + 1))
else
    echo "  FAIL no jq should fail open, got: ${out:0:120}"
    FAIL=$((FAIL + 1))
fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
