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

# A stub `codex` (exits 0) put first on every PATH the gate-leg cases use: the
# gate opens with a reminder when no `codex` is on the hook's PATH, and the make
# harness host often has none. The stub is what makes the legs testable there.
STUB_BIN="$TMPROOT/stub-bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nexit 0\n' >"$STUB_BIN/codex"
chmod +x "$STUB_BIN/codex"
WITH_CODEX_PATH="$STUB_BIN:$PATH"

marker_for() { echo "$TMPROOT/claude-plan-challenged-$1"; }

# Thread ids shaped like Codex's own: lowercase 8-4-4-4-12 hex. The gate refuses
# anything else before it touches a path, so a fixture id that is not this shape
# would be testing the shape check rather than the leg it is written for.
tid() { printf '01a153cf-65c1-7cf3-bb4e-7d6079e0e7%02d' "$1"; }
T_ELSEWHERE=$(tid 1); T_STALE=$(tid 2); T_NOROLL=$(tid 3); T_BAD=$(tid 4)
T_REAL=$(tid 5); T_REVIEW=$(tid 6); T_ASK=$(tid 7); T_NOKIND=$(tid 8)
T_NOSESSIONS=$(tid 9); T_HOME=$(tid 10); T_COPY=$(tid 11); T_INVENTED=$(tid 12)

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

# decision_of <hook output>: "allow" for empty output, "deny" when
# .hookSpecificOutput.permissionDecision is deny, "other" for anything else (a
# reminder with no decision is not an allow the legs can claim, so it fails).
decision_of() {
    local out="$1"
    [ -z "$out" ] && { echo allow; return; }
    if [ "$(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecision // empty' 2>/dev/null)" = "deny" ]; then
        echo deny
    else
        echo other
    fi
}

# run_case <label> <session> <want: allow|deny> [want-output substring]
# SESSIONS_FOR_CASE, when set, replaces the sessions dir for that one call.
run_case() {
    local label="$1" session="$2" want="$3" want_out="${4:-}"
    local out
    out=$(printf '{"session_id":"%s"}' "$session" \
        | env PATH="$WITH_CODEX_PATH" TMPDIR="$TMPROOT" CLAUDE_PROJECT_DIR="$PROJECT_DIR" \
              CODEX_RECEIPTS_DIR="$RECEIPTS" CODEX_SESSIONS_DIR="${SESSIONS_FOR_CASE:-$TMPROOT/sessions}" \
              bash "$HOOK" 2>&1)

    local got
    got=$(decision_of "$out")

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
echo "$T_INVENTED" >"$(marker_for s3)"
run_case 'a thread with no receipt denies' s3 deny 'No codex-run receipt'

# A receipt whose run happened somewhere else. Receipts are per-clone, but a
# shared CODEX_RECEIPTS_DIR or a copied file would otherwise let another
# checkout's challenge stand in for this one.
receipt "$T_ELSEWHERE" /somewhere/else
rollout "$T_ELSEWHERE"
echo "$T_ELSEWHERE" >"$(marker_for s4)"
run_case 'a receipt from another checkout denies' s4 deny 'not in this project'

# Old enough to have argued against a different plan.
receipt "$T_STALE" "$PROJECT_DIR" 99999
rollout "$T_STALE"
echo "$T_STALE" >"$(marker_for s5)"
run_case 'a receipt outside the age window denies' s5 deny 'outside the'

# A receipt is self-issued, so leg 2 is what an agent cannot author: no rollout,
# no pass — even with a perfectly shaped receipt.
receipt "$T_NOROLL"
echo "$T_NOROLL" >"$(marker_for s6)"
run_case 'a receipt with no Codex rollout denies' s6 deny 'no session rollout'

# Malformed rather than absent: must deny, and must not crash on the arithmetic.
{ echo "thread_id=$T_BAD"; echo "kind=challenge"; echo "cwd=$PROJECT_DIR"; echo "finished_at=soon"; } >"$RECEIPTS/$T_BAD"
rollout "$T_BAD"
echo "$T_BAD" >"$(marker_for s7)"
run_case 'an unparseable finish time denies' s7 deny 'no readable finish time'

# The real thing: both legs satisfied.
receipt "$T_REAL"
rollout "$T_REAL"
echo "$T_REAL" >"$(marker_for s8)"
run_case 'a finished challenge in this project allows' s8 allow
[ -f "$(marker_for s8)" ] && { echo "  FAIL the marker survived, so the gate would never deny again"; FAIL=$((FAIL + 1)); } \
    || { echo "  ok   the marker is consumed"; PASS=$((PASS + 1)); }

# Whitespace around the id is the shape `echo` leaves; it must not read as empty.
printf '  %s \n' "$T_REAL" >"$(marker_for s9)"
run_case 'a padded id still allows' s9 allow

# The hole this suite was written blind to: the gate read the receipt's checkout
# and its age but never what the run *was*, so a `codex-run review` finished in
# the same session satisfied a plan challenge. 12 such receipts were on disk in
# the clone where this was found.
receipt "$T_REVIEW" "$PROJECT_DIR" 60 review
rollout "$T_REVIEW"
echo "$T_REVIEW" >"$(marker_for s14)"
run_case 'a review receipt is not a plan challenge' s14 deny 'kind=review'

# `ask` is refused for the same reason one step smaller. AGENTS.md § Codex uses
# it for refuting review findings and for second opinions, so accepting it would
# make any free-form turn count as a challenge.
receipt "$T_ASK" "$PROJECT_DIR" 60 ask
rollout "$T_ASK"
echo "$T_ASK" >"$(marker_for s15)"
run_case 'a free-form ask receipt is not a plan challenge' s15 deny 'kind=ask'

# A receipt with the line absent rather than wrong — a hand-written one, or one
# from before codex-run recorded the mode. Absent must not read as acceptable.
{ echo "thread_id=$T_NOKIND"; echo "cwd=$PROJECT_DIR"; echo "finished_at=$(date -u +%s)"; } >"$RECEIPTS/$T_NOKIND"
rollout "$T_NOKIND"
echo "$T_NOKIND" >"$(marker_for s16)"
run_case 'a receipt with no kind at all denies' s16 deny 'kind=<none>'

# --- the marker's id is a shape, not a path --------------------------------
# The marker's content went straight into "$RECEIPTS_DIR/<id>" and into a `find
# -name` pattern. Each case below forges the receipt its id would reach and a
# rollout its pattern would match, so what denies is the shape check and nothing
# after it.
#
# `../x` walks out of the receipts dir. With no sessions to check, a receipt
# planted one level up was accepted.
receipt "$T_REAL"
cp "$RECEIPTS/$T_REAL" "$TMPROOT/x"
echo "../x" >"$(marker_for s20)"
SESSIONS_FOR_CASE="$TMPROOT/no-such-sessions" \
    run_case 'a marker walking out of the receipts dir denies' s20 deny 'not a Codex thread id'
[ -f "$(marker_for s20)" ] && { echo "  FAIL a refused marker survived"; FAIL=$((FAIL + 1)); } \
    || { echo "  ok   a refused marker is cleared"; PASS=$((PASS + 1)); }

# A glob: any rollout at all matched `rollout-**.jsonl`.
receipt '*'
echo '*' >"$(marker_for s21)"
run_case 'a glob as the thread id denies' s21 deny 'not a Codex thread id'

# A short prefix globbed onto another thread's rollout.
receipt 01a153cf
echo 01a153cf >"$(marker_for s22)"
run_case 'a short prefix of a real id denies' s22 deny 'not a Codex thread id'

# Codex writes ids in lowercase; an uppercase one is not one it issued.
UPPER=$(printf '%s' "$T_REAL" | tr 'a-f' 'A-F')
receipt "$UPPER"
rollout "$UPPER"
echo "$UPPER" >"$(marker_for s23)"
run_case 'an uppercase thread id denies' s23 deny 'not a Codex thread id'

# Only the blanks around the id are trimmed: one inside used to be deleted with
# them, joining two fragments into an id the marker never held.
printf '%s %s\n' "${T_REAL:0:13}" "${T_REAL:13}" >"$(marker_for s24)"
run_case 'an id with a blank inside denies' s24 deny 'not a Codex thread id'

# The rollout must be named for the thread, not merely contain its id.
receipt "$T_COPY"
: >"$SESSIONS/rollout-2026-09-02T10-00-00-$T_COPY-copy.jsonl"
echo "$T_COPY" >"$(marker_for s25)"
run_case 'a rollout that only contains the id denies' s25 deny 'no session rollout'

# A full id with both legs still passes — the shape check must not refuse the one
# shape Codex actually writes.
echo "$T_REAL" >"$(marker_for s26)"
run_case 'a full lowercase id still allows' s26 allow

# CODEX_HOME moves Codex's sessions, and the gate followed only the default: a
# custom CODEX_HOME silently skipped leg 2. HOME points at an empty dir so the
# real ~/.codex never answers for the fixture.
CHOME="$TMPROOT/codex-home"
mkdir -p "$CHOME/sessions/2026/09/02" "$TMPROOT/empty-home"
receipt "$T_HOME"
echo "$T_HOME" >"$(marker_for s27)"
home_case() {
    printf '{"session_id":"%s"}' "$1" \
        | env -u CODEX_SESSIONS_DIR PATH="$WITH_CODEX_PATH" HOME="$TMPROOT/empty-home" CODEX_HOME="$CHOME" \
              TMPDIR="$TMPROOT" CLAUDE_PROJECT_DIR="$PROJECT_DIR" CODEX_RECEIPTS_DIR="$RECEIPTS" \
              bash "$HOOK" 2>&1
}
out=$(home_case s27)
if [[ "$out" == *"no session rollout"* ]]; then
    echo "  ok   CODEX_HOME's sessions are checked, so a missing rollout there denies"
    PASS=$((PASS + 1))
else
    echo "  FAIL CODEX_HOME sessions were not checked: ${out:0:160}"
    FAIL=$((FAIL + 1))
fi
: >"$CHOME/sessions/2026/09/02/rollout-2026-09-02T10-00-00-$T_HOME.jsonl"
echo "$T_HOME" >"$(marker_for s28)"
out=$(home_case s28)
if [ -z "$out" ]; then
    echo "  ok   a rollout under CODEX_HOME allows"
    PASS=$((PASS + 1))
else
    echo "  FAIL a rollout under CODEX_HOME should allow: ${out:0:160}"
    FAIL=$((FAIL + 1))
fi

# Fails open on leg 2 only: --ephemeral runs, or a custom CODEX_HOME, persist no
# session to look at. The receipt checks still stand.
receipt "$T_NOSESSIONS"
echo "$T_NOSESSIONS" >"$(marker_for s10)"
out=$(printf '{"session_id":"s10"}' \
    | env PATH="$WITH_CODEX_PATH" TMPDIR="$TMPROOT" CLAUDE_PROJECT_DIR="$PROJECT_DIR" \
          CODEX_RECEIPTS_DIR="$RECEIPTS" CODEX_SESSIONS_DIR="$TMPROOT/no-such-sessions" \
          bash "$HOOK" 2>&1)
if [ -z "$out" ]; then
    echo "  ok   no sessions dir skips leg 2 rather than denying"
    PASS=$((PASS + 1))
else
    echo "  FAIL missing sessions dir should skip leg 2, got: ${out:0:120}"
    FAIL=$((FAIL + 1))
fi

# --- no Codex CLI on the hook's PATH ---------------------------------------
# The gate asks for a `codex-run challenge`, which cannot run without the CLI, so
# a machine without it was stranded in plan mode. AGENTS.md § Codex already says
# to skip the challenge and say so: the gate now opens with a reminder. A PATH of
# jq and cat only has no `codex`; a stub on the same PATH brings the gate back.
NOCODEX="$TMPROOT/nocodex"
mkdir -p "$NOCODEX"
ln -sf "$(command -v jq)" "$NOCODEX/jq"
ln -sf "$(command -v cat)" "$NOCODEX/cat"
WITHSTUB="$TMPROOT/withstub"
mkdir -p "$WITHSTUB"
ln -sf "$(command -v jq)" "$WITHSTUB/jq"
ln -sf "$(command -v cat)" "$WITHSTUB/cat"
ln -sf "$STUB_BIN/codex" "$WITHSTUB/codex"

nocodex_run() {
    printf '{"session_id":"%s"}' "$1" \
        | env PATH="$2" TMPDIR="$TMPROOT" CLAUDE_PROJECT_DIR="$PROJECT_DIR" \
              CODEX_RECEIPTS_DIR="$RECEIPTS" CODEX_SESSIONS_DIR="$TMPROOT/sessions" \
              /bin/bash "$HOOK" 2>&1
    echo "$?" >"$TMPROOT/rc"
}
check() { # check <label> <condition-status>
    if [ "$2" -eq 0 ]; then echo "  ok   $1"; PASS=$((PASS + 1))
    else echo "  FAIL $1"; FAIL=$((FAIL + 1)); fi
}

out=$(nocodex_run s40 "$NOCODEX"); rc=$(cat "$TMPROOT/rc")
printf '%s' "$out" | jq -e '.hookSpecificOutput.hookEventName == "PreToolUse" and (.hookSpecificOutput.additionalContext | contains("was not challenged"))' >/dev/null 2>&1
REMINDER_OK=$?
[ "$rc" = 0 ] && [ "$REMINDER_OK" -eq 0 ]
check 'no codex on the PATH: exit 0 with a was-not-challenged reminder' $?
printf '%s' "$out" | jq -e '.hookSpecificOutput | has("permissionDecision") | not' >/dev/null 2>&1
check 'no codex on the PATH: the reminder carries no permissionDecision' $?

out=$(nocodex_run s41 "$WITHSTUB")
[ "$(decision_of "$out")" = deny ] && [[ "$out" == *"codex-run challenge"* ]]
check 'a stub codex on a jq+cat PATH still denies (a PATH lookup, not the host)' $?

out=$(nocodex_run s42 "$STUB_BIN:$PATH")
[ "$(decision_of "$out")" = deny ] && [[ "$out" == *"codex-run challenge"* ]]
check 'a stub codex first on the host PATH still denies' $?

# A PATH holding only what the hook needs before its jq check, and no jq. Shadowing
# jq with a failing stub would not do: `command -v jq` would still find it.
NOJQ="$TMPROOT/nojq"
mkdir -p "$NOJQ"
ln -sf /bin/cat "$NOJQ/cat"
# CLAUDE_PROJECT_DIR is passed so the missing jq is the only reason to exit 0: without it
# git is absent too, and the hook would fail open at the project-dir check instead.
out=$(printf '{"session_id":"s11"}' | env PATH="$NOJQ" CLAUDE_PROJECT_DIR="$PROJECT_DIR" TMPDIR="$TMPROOT" /bin/bash "$HOOK" 2>&1)
if [ -z "$out" ]; then
    echo "  ok   no jq allows"
    PASS=$((PASS + 1))
else
    echo "  FAIL no jq should fail open, got: ${out:0:120}"
    FAIL=$((FAIL + 1))
fi

# The rule this hook enforces stays in AGENTS.md under the codex module, where the ledger expects it.
# A project with the rule off (`features rules-off` lists its ledger id) has the line composed away
# while this suite still ships, so the marker is required only where the rule is on.
RULES_OFF=$(cd "$PROJECT_DIR" && python3 -I .skeleton/features rules-off 2>&1) || RULES_OFF="rules-off failed: $RULES_OFF"
case $'\n'"$RULES_OFF"$'\n' in
    *$'\n'"rules-off failed"*)
        echo "  FAIL features rules-off failed: ${RULES_OFF:0:120}"
        FAIL=$((FAIL + 1)) ;;
    *$'\n'plan-challenge$'\n'*)
        grep -q "rule:plan-challenge " "$PROJECT_DIR/AGENTS.md"; MARKER_RC=$?
        if [ "$MARKER_RC" -eq 0 ]; then
            echo "  FAIL the plan-challenge rule is off but its marker is still in AGENTS.md"
            FAIL=$((FAIL + 1))
        elif [ "$MARKER_RC" -eq 1 ]; then
            echo "  ok   the plan-challenge rule is off and its marker is absent from AGENTS.md"
            PASS=$((PASS + 1))
        else
            echo "  FAIL reading AGENTS.md for the plan-challenge marker failed (grep status $MARKER_RC)"
            FAIL=$((FAIL + 1))
        fi ;;
    *)
        if grep -q "rule:plan-challenge " "$PROJECT_DIR/AGENTS.md"; then
            echo "  ok   the plan-challenge rule marker is in AGENTS.md"
            PASS=$((PASS + 1))
        else
            echo "  FAIL the plan-challenge rule marker is missing from AGENTS.md"
            FAIL=$((FAIL + 1))
        fi ;;
esac

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
