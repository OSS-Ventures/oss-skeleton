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

# --- --check: the ask half of the infrastructure guard -----------------------
REAL_RULES="$HERE/../../.codex/rules/default.rules"
ALLOW_ONLY_RULES='prefix_rule(pattern = ["terraform", "plan"], decision = "allow")
prefix_rule(pattern = ["terraform", "show"], decision = "allow")'

# ctree <name> <required ask json> <settings ask json> <defaultMode or ""> <rules file or "">
ctree() {
    local name=$1 mode=$4
    tree "$name"
    mkdir -p "$TMP/$name/.skeleton" "$TMP/$name/.codex/rules"
    jq -n --argjson a "$2" '{permissions: {ask: $a}}' > "$TMP/$name/.skeleton/required-settings.json"
    jq -n --argjson a "$3" --arg m "$mode" \
        '{permissions: ({allow: [], ask: $a} + (if $m == "" then {} else {defaultMode: $m} end))}' \
        > "$TMP/$name/.claude/settings.json"
    [ -z "$5" ] || cp "$5" "$TMP/$name/.codex/rules/default.rules"
}

# chk <name> <args...>: output in $TMP/chk.out, status in $rc.
chk() {
    local name=$1; shift
    bash "$TMP/$name/.claude/bin/allowlist-reach" "$@" > "$TMP/chk.out" 2>&1; rc=$?
}

# verdict <label> <want rc> <grep pattern or "">
verdict() {
    if [ "$rc" -eq "$2" ] && { [ -z "$3" ] || grep -qF -- "$3" "$TMP/chk.out"; }; then
        echo "  ok   $1"; PASS=$((PASS + 1))
    else echo "  FAIL $1 (rc=$rc: $(tr '\n' '|' < "$TMP/chk.out"))"; FAIL=$((FAIL + 1)); fi
}

# A PATH with the tools the script needs and no codex: jq, bash and coreutils
# are linked into a scratch bin so `command -v codex` fails whatever the host has.
NOCODEX="$TMP/nocodex-bin"
mkdir -p "$NOCODEX"
for t in jq bash sed awk grep sort tr cat dirname printf cp mkdir; do
    p=$(command -v "$t" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$NOCODEX/$t"
done

REQ='["Bash(terraform apply:*)","Bash(gcloud:*)"]'
echo "allowlist-reach --check:"

ctree miss "$REQ" '["Bash(gcloud:*)"]' "" ""
chk miss --check
verdict "a required ask entry missing from settings is refused, named" 1 "Bash(terraform apply:*)"

ctree ok "$REQ" '["Bash(gcloud:*)","Bash(terraform apply:*)","Bash(own:*)"]' "" ""
PATH="$NOCODEX" chk ok --check
verdict "every required ask entry present passes with a one-line OK" 0 "OK"

ctree bypass "$REQ" "$REQ" bypassPermissions ""
chk bypass --check
verdict "defaultMode bypassPermissions is refused" 1 "bypassPermissions"

ctree accept "$REQ" "$REQ" acceptEdits ""
PATH="$NOCODEX" chk accept --check
verdict "defaultMode acceptEdits is allowed" 0 "OK"

PATH="$NOCODEX" chk ok --check
verdict "the codex part is skipped, not failed, when codex is not on PATH" 0 "skip"

if command -v codex >/dev/null 2>&1; then
    printf '%s\n' "$ALLOW_ONLY_RULES" > "$TMP/allow-only.rules"
    ctree norules "$REQ" "$REQ" "" "$TMP/allow-only.rules"
    chk norules --check
    verdict "a rules file without the prompt rules is refused" 1 "terraform apply"

    ctree rules "$REQ" "$REQ" "" "$REAL_RULES"
    chk rules --check
    verdict "the skeleton's rules file passes the codex probes" 0 "OK"

    printf '%s\n' "$ALLOW_ONLY_RULES" 'prefix_rule(pattern = ["terraform"], decision = "prompt")' > "$TMP/over.rules"
    ctree overprompt "$REQ" "$REQ" "" "$TMP/over.rules"
    chk overprompt --check
    verdict "a read-only command that no longer comes back allow is refused" 1 "terraform plan"
else
    echo "  skip codex-backed --check tests: codex is not on PATH"
fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
