#!/usr/bin/env bash
# Self-check for .claude/bin/allowlist-reach, on scratch trees: the script
# resolves its root from its own path, so a copy under <tmp>/.claude/bin/ reads
# the fixture .claude/settings.json beside it and nothing of this repository.
# Run: bash .claude/bin/allowlist-reach.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/allowlist-reach"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

command -v jq >/dev/null 2>&1 || { echo "allowlist-reach.test: needs jq"; exit 1; }

# tree <name> <rule...>: a scratch root whose allowlist is exactly <rule...>.
tree() {
    local name=$1; shift
    mkdir -p "$TMP/$name/.claude/bin"
    cp "$SCRIPT" "$TMP/$name/.claude/bin/allowlist-reach"
    jq -n '{permissions: {allow: $ARGS.positional}}' --args "$@" \
        > "$TMP/$name/.claude/settings.json"
}

# row <name> <form>: the auto-approved column allowlist-reach prints for <form>.
row() {
    bash "$TMP/$1/.claude/bin/allowlist-reach" \
        | awk -v f="$2" 'index($0, f) == 1 { sub(/^.{52} /, ""); print; exit }'
}

# expect <label> <name> <form> <want: no | YES via ...>
expect() {
    local label=$1 got
    got=$(row "$2" "$3")
    if [ "$got" = "$4" ]; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label (want '$4', got '$got')"; FAIL=$((FAIL + 1)); fi
}

FETCH='git fetch --upload-pack=CMD ./repo'
echo "allowlist-reach rule kinds:"

# A rule with no trailing wildcard is an exact match: `Bash(git fetch)`
# auto-approves `git fetch` and nothing longer.
tree exact 'Bash(git fetch)'
expect "an exact rule does not reach a longer command" exact "$FETCH" "no"

tree colon 'Bash(git fetch:*)'
expect "a :* prefix rule reaches it" colon "$FETCH" "YES via git fetch"

tree space 'Bash(git fetch *)'
expect "a space-star prefix rule reaches it" space "$FETCH" "YES via git fetch"

# A bare trailing `*` is a prefix with no word boundary: `git f*` covers fetch.
tree bare 'Bash(git f*)'
expect "a bare-star prefix rule reaches it, without a word boundary" bare "$FETCH" "YES via git f"

# The space before `:*` is a word boundary: `git fetc:*` is not `git fetch`.
tree boundary 'Bash(git fetc:*)'
expect "a :* prefix rule does not reach past its word boundary" boundary "$FETCH" "no"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
