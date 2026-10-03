#!/usr/bin/env bash
# Self-check for .github/agent-select-runtime: which implementer an agent:go
# issue gets, and every refusal that must happen before a model is paid for.
# Run: bash .github/agent-select-runtime.test.sh
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-select-runtime"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

printf '# comment\nvendor/first-model\n\nvendor/second-model  # trailing comment\n' > "$TMP/allow"

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# run <name> <labels-json> [dev-model] [allowlist] → $TMP/<name>.{out,rc,err}
run() {
    local name=$1 labels=$2 dev=${3-} allow=${4:-$TMP/allow}
    : > "$TMP/$name.out"
    if [ -n "$dev" ]; then
        env -i PATH="$PATH" GITHUB_OUTPUT="$TMP/$name.out" ISSUE_LABELS="$labels" \
            OPENROUTER_DEV_MODEL="$dev" python3 -I "$SCRIPT" "$allow" >/dev/null 2>"$TMP/$name.err"
    else
        env -i PATH="$PATH" GITHUB_OUTPUT="$TMP/$name.out" ISSUE_LABELS="$labels" \
            python3 -I "$SCRIPT" "$allow" >/dev/null 2>"$TMP/$name.err"
    fi
    echo $? > "$TMP/$name.rc"
}
out() { grep -qxF "$2" "$TMP/$1.out"; }
refused() { grep -qx 1 "$TMP/$1.rc" && grep -q '^problem=' "$TMP/$1.out" && ! grep -q '^runtime=' "$TMP/$1.out"; }

echo "agent-select-runtime:"

# A leftover retired change-class label is ignored like any other label.
run none '["agent:go","agent:'"fix"'"]'
check "no runtime label selects claude" out none "runtime=claude"
check "the claude runtime carries no model output" bash -c "! grep -q '^model=' '$TMP/none.out'"
check "no runtime label exits 0" grep -qx 0 "$TMP/none.rc"

run explicit '["agent:go","agent:runtime:claude"]'
check "agent:runtime:claude selects claude" out explicit "runtime=claude"

run default '["agent:go","agent:runtime:openrouter"]'
check "openrouter, no model label, variable unset: the allowlist's first entry" out default "model=vendor/first-model"
check "openrouter is selected" out default "runtime=openrouter"

run devset '["agent:go","agent:runtime:openrouter"]' "vendor/second-model"
check "a variable in the allowlist is used" out devset "model=vendor/second-model"

run devbad '["agent:go","agent:runtime:openrouter"]' "vendor/not-listed"
check "a variable outside the allowlist is refused" refused devbad
check "the refusal names the variable" grep -q OPENROUTER_DEV_MODEL "$TMP/devbad.out"

run labelin '["agent:go","agent:runtime:openrouter","agent:model:vendor/second-model"]' "vendor/first-model"
check "a model label in the allowlist wins over the variable" out labelin "model=vendor/second-model"

run labelout '["agent:go","agent:runtime:openrouter","agent:model:vendor/not-listed"]'
check "a model label outside the allowlist is refused" refused labelout

run tworuntimes '["agent:go","agent:runtime:openrouter","agent:runtime:claude"]'
check "two runtime labels are refused" refused tworuntimes

run twomodels '["agent:go","agent:runtime:openrouter","agent:model:vendor/first-model","agent:model:vendor/second-model"]'
check "two model labels are refused" refused twomodels

run modelclaude '["agent:go","agent:model:vendor/first-model"]'
check "a model label under the claude runtime is refused" refused modelclaude

run unknown '["agent:go","agent:runtime:gemini"]'
check "an unknown runtime is refused" refused unknown
check "the refusal names the runtimes that exist" grep -q 'agent:runtime:openrouter' "$TMP/unknown.out"

run badjson 'not json'
check "unreadable labels are refused, not read as none" refused badjson

printf '# nothing\n' > "$TMP/empty"
run emptyallow '["agent:runtime:openrouter"]' "" "$TMP/empty"
check "an empty allowlist refuses the openrouter runtime" refused emptyallow

printf 'vendor/ok\nnot a model id\n' > "$TMP/malformed"
run malformed '["agent:runtime:openrouter"]' "" "$TMP/malformed"
check "a malformed allowlist entry is refused" refused malformed

run missingallow '["agent:runtime:openrouter"]' "" "$TMP/absent"
check "a missing allowlist is refused" refused missingallow

run claudenoallow '["agent:go"]' "" "$TMP/absent"
check "the claude runtime does not need the allowlist" out claudenoallow "runtime=claude"

REAL="$(dirname "$SCRIPT")/agent-openrouter-models"
run shipped '["agent:runtime:openrouter"]' "" "$REAL"
check "the shipped allowlist defaults to openai/gpt-5.3-codex" out shipped "model=openai/gpt-5.3-codex"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
