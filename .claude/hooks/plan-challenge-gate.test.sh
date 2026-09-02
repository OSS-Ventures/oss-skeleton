#!/usr/bin/env bash
# Feed plan-challenge-gate.sh the states it must deny and the ones it must let
# through. Same discipline as the other guard suites here: every case was written
# by breaking its own rule and watching the hook flip.
#
# The Codex CLI is stubbed through CODEX_COMPANION, so "does this job exist" is
# deterministic and the suite needs neither the plugin nor a network.
#
# That stub is also this suite's blind spot, and worth knowing before adding a
# case: it is a .mjs the hook runs *through* node, so every `run_case` silently
# depends on node being on PATH. A fail-open leg for a tool the suite itself
# needs can only be tested by stripping it from PATH by hand — see the last two
# cases.
set -uo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/plan-challenge-gate.sh"
PASS=0
FAIL=0

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

# A stub companion: `status job-real` succeeds, every other job fails — which is
# what Codex does for an id it never issued.
STUB="$TMPROOT/codex-companion.mjs"
cat >"$STUB" <<'STUBEOF'
const [, , verb, job] = process.argv
process.exit(verb === 'status' && job === 'job-real' ? 0 : 1)
STUBEOF

marker_for() { echo "$TMPROOT/claude-plan-challenged-$1"; }

# run_case <label> <session> <want: allow|deny> [want-output substring] [companion]
run_case() {
  local label="$1" session="$2" want="$3" want_out="${4:-}" cc="${5:-$STUB}"
  local out
  out=$(printf '{"session_id":"%s"}' "$session" \
    | env TMPDIR="$TMPROOT" CODEX_COMPANION="$cc" bash "$HOOK" 2>&1)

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
run_case 'no marker denies, with the commands' s1 deny 'task --background'

# The case the job id exists for. An empty marker is what `touch` leaves, and
# accepting it taught that a deny is cleared by manufacturing the evidence file.
: >"$(marker_for s2)"
run_case 'an empty marker denies' s2 deny 'must contain the id'
[ -f "$(marker_for s2)" ] && { echo "  FAIL an empty marker survived"; FAIL=$((FAIL + 1)); } \
  || { echo "  ok   an empty marker is cleared"; PASS=$((PASS + 1)); }

# A plausible-looking id Codex never issued.
echo "job-invented" >"$(marker_for s3)"
run_case 'a job Codex does not know denies' s3 deny 'does not know job'

# The real thing.
echo "job-real" >"$(marker_for s4)"
run_case 'a job Codex confirms allows' s4 allow
[ -f "$(marker_for s4)" ] && { echo "  FAIL the marker survived, so the gate would never deny again"; FAIL=$((FAIL + 1)); } \
  || { echo "  ok   the marker is consumed"; PASS=$((PASS + 1)); }

# Whitespace around the id is the shape `echo` leaves; it must not read as empty.
printf '  job-real \n' >"$(marker_for s5)"
run_case 'a padded id still allows' s5 allow

# Fails open, both legs: a broken hook must never strand anyone in plan mode.
run_case 'no companion resolvable allows' s6 allow '' "$TMPROOT/does-not-exist.mjs"

# A PATH holding only what the hook needs before its jq check, and no jq. Shadowing
# jq with a failing stub would not do: `command -v jq` would still find it.
NOJQ="$TMPROOT/nojq"
mkdir -p "$NOJQ"
ln -sf /bin/cat "$NOJQ/cat"
out=$(printf '{"session_id":"s7"}' | env PATH="$NOJQ" TMPDIR="$TMPROOT" /bin/bash "$HOOK" 2>&1)
if [ -z "$out" ]; then
  echo "  ok   no jq allows"
  PASS=$((PASS + 1))
else
  echo "  FAIL no jq should fail open, got: ${out:0:120}"
  FAIL=$((FAIL + 1))
fi

# No node, but jq present — the leg the rest of this suite structurally cannot
# reach, because `run_case` stubs the companion as a .mjs the hook runs *through*
# node, and the shell running the suite always has node on PATH. That blind spot
# is why the hook shipped denying every plan under a real hook PATH: node exited
# 127, and the hook reported "Codex does not know job <id>".
#
# Everything the hook touches before and after the node probe has to be on this
# PATH, or the case passes for the wrong reason: without jq the jq check fires
# first, and without tr the marker read dies at line 69 — either way the node leg
# is never evaluated and the test proves something other than its own name.
NONODE="$TMPROOT/nonode"
mkdir -p "$NONODE"
for tool in cat jq tr rm; do
  bin=$(command -v "$tool") && ln -sf "$bin" "$NONODE/$tool"
done
if env PATH="$NONODE" sh -c 'command -v node' >/dev/null 2>&1; then
  echo "  SKIP no node: node is reachable on the stripped PATH"
else
  echo "job-real" >"$(marker_for s8)"
  out=$(printf '{"session_id":"s8"}' \
    | env PATH="$NONODE" TMPDIR="$TMPROOT" CODEX_COMPANION="$STUB" /bin/bash "$HOOK" 2>&1)
  if [ -z "$out" ]; then
    echo "  ok   no node allows"
    PASS=$((PASS + 1))
  else
    echo "  FAIL no node should fail open, got: ${out:0:120}"
    FAIL=$((FAIL + 1))
  fi
fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
