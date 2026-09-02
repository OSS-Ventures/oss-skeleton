#!/usr/bin/env bash
# Feed dangerous-actions-blocker.sh the commands it must refuse and the ones it
# must let through. Same discipline as the other guard suites here: every case
# was written by breaking its own rule and watching the hook flip.
#
# This guard had the widest surface in the repo and no suite at all, which is how
# its hook-bypass check shipped matching `--no-verify` as a substring of the whole
# command — refusing `git commit -m "explain why --no-verify is banned"`. The
# false-positive cases below are the reason the suite exists, so they are cases
# and not afterthoughts.
set -uo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dangerous-actions-blocker.sh"
PASS=0
FAIL=0

# bash <want: allow|block|warn> <command>
bash_case() {
    local want="$1" cmd="$2" out rc got
    out=$(jq -n --arg c "$cmd" '{tool_name:"Bash", tool_input:{command:$c}}' | bash "$HOOK" 2>&1)
    rc=$?
    if [ "$rc" -eq 2 ]; then got="block"
    elif printf '%s' "$out" | grep -q 'systemMessage'; then got="warn"
    else got="allow"; fi

    if [ "$got" = "$want" ]; then
        echo "  ok   $want: $cmd"
        PASS=$((PASS + 1))
    else
        echo "  FAIL want $want, got $got: $cmd"
        echo "       ${out:0:130}"
        FAIL=$((FAIL + 1))
    fi
}

echo "dangerous-actions-blocker:"

# --- hook bypass, refused ------------------------------------------------
bash_case block 'git commit --no-verify -m "x"'
bash_case block 'git commit -n -m "x"'
bash_case block 'git push --no-verify'
bash_case block 'git commit -nm "x"'
bash_case block 'cd /tmp && git commit --no-verify'
# No flag at all, and the old regex missed it entirely.
bash_case block 'git -c core.hooksPath=/dev/null commit -m "x"'

# --- hook bypass, the false positives that motivated the rewrite ---------
# The flag name in a message is prose, not an argument. A guard that fires here
# teaches rewording rather than compliance.
bash_case allow 'git commit -m "explain why --no-verify is banned"'
bash_case allow 'git commit -F /tmp/msg.txt'
bash_case allow 'echo "never use --no-verify"'
bash_case allow 'grep -rn "no-verify" AGENTS.md'
# -n on a subcommand where it does not mean --no-verify.
bash_case allow 'git log -n 5'
bash_case allow 'git push -n origin feature'

# --- ordinary work -------------------------------------------------------
bash_case allow 'git commit -m "fix: thing"'
bash_case allow 'git push -u origin feature'
bash_case allow 'npm test'

# --- the other guards still bite ----------------------------------------
bash_case block 'rm -rf /'
bash_case block 'npm publish'
bash_case block 'git reset --hard origin/main'
bash_case block 'cd /tmp && rm -rf /'
bash_case warn  'rm -r build'

# --- shell patterns quoted as prose, not as commands ---------------------
# These are the cases that blocked the commit documenting this very guard.
bash_case allow 'git commit -m "explain that rm -rf / is blocked"'
bash_case allow 'echo "mkfs is on the list"'
bash_case allow 'git commit -m "and git reset --hard origin/main too"'
bash_case allow 'grep -rn "no-preserve-root" AGENTS.md'

# --- the named gap, asserted so a future fix has to update this ----------
# SQL patterns are still substrings: there is no command position to inspect.
# This case documents the false positive rather than pretending it is gone.
bash_case block 'git commit -m "never run DROP TABLE in prod"'

# --- fail open -----------------------------------------------------------
# No jq: the hook must be a no-op rather than a wall. Shadowing jq with a failing
# stub would not do — `command -v jq` would still find it.
NOJQ=$(mktemp -d)
trap 'rm -rf "$NOJQ"' EXIT
ln -sf /bin/cat "$NOJQ/cat"
out=$(jq -n '{tool_name:"Bash", tool_input:{command:"git commit --no-verify"}}' \
    | env PATH="$NOJQ" /bin/bash "$HOOK" 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "  ok   no jq allows"
    PASS=$((PASS + 1))
else
    echo "  FAIL no jq should fail open, got rc=$rc: ${out:0:120}"
    FAIL=$((FAIL + 1))
fi

# No python3, jq present: the bypass check cannot run, so it must not block.
NOPY=$(mktemp -d)
trap 'rm -rf "$NOJQ" "$NOPY"' EXIT
for tool in cat jq grep sed; do
    bin=$(command -v "$tool") && ln -sf "$bin" "$NOPY/$tool"
done
if env PATH="$NOPY" sh -c 'command -v python3' >/dev/null 2>&1; then
    echo "  SKIP no python3: python3 is reachable on the stripped PATH"
else
    out=$(jq -n '{tool_name:"Bash", tool_input:{command:"git commit --no-verify"}}' \
        | env PATH="$NOPY" /bin/bash "$HOOK" 2>&1)
    rc=$?
    if [ "$rc" -eq 0 ]; then
        echo "  ok   no python3 allows (bypass check fails open)"
        PASS=$((PASS + 1))
    else
        echo "  FAIL no python3 should fail open, got rc=$rc: ${out:0:120}"
        FAIL=$((FAIL + 1))
    fi
fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
