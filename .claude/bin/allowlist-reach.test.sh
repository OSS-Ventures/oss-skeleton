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
    awk -v f="$2" 'index($0, f) == 1 { sub(/^.{52} /, ""); print; exit }' \
        < <(bash "$TMP/$1/.claude/bin/allowlist-reach")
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

printf '%s\n' "$ALLOW_ONLY_RULES" > "$TMP/allow-only.rules"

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
for t in jq bash sed awk grep sort tr cat dirname printf cp mkdir python3 find; do
    p=$(command -v "$t" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$NOCODEX/$t"
done

REQ='["Bash(terraform apply:*)","Bash(gcloud:*)"]'
echo "allowlist-reach --check:"

ctree miss "$REQ" '["Bash(gcloud:*)"]' "" ""
chk miss --check
verdict "a required ask entry missing from settings is refused, named" 1 "Bash(terraform apply:*)"

ctree ok "$REQ" '["Bash(gcloud:*)","Bash(terraform apply:*)","Bash(own:*)"]' "" "$REAL_RULES"
PATH="$NOCODEX" chk ok --check
verdict "every required ask entry present passes with a one-line OK" 0 "OK"

ctree bypass "$REQ" "$REQ" bypassPermissions ""
chk bypass --check
verdict "defaultMode bypassPermissions is refused" 1 "bypassPermissions"

ctree accept "$REQ" "$REQ" acceptEdits "$REAL_RULES"
PATH="$NOCODEX" chk accept --check
verdict "defaultMode acceptEdits is allowed" 0 "OK"

PATH="$NOCODEX" chk ok --check
verdict "only codex's own execpolicy is skipped when codex is not on PATH" 0 "skipped"

# The Codex half must be enforced where codex is absent (CI, the harness image).
ctree norules0 "$REQ" "$REQ" "" "$TMP/allow-only.rules"
PATH="$NOCODEX" chk norules0 --check
verdict "without codex, a rules file lacking the prompt rules is refused" 1 "terraform apply"

ctree real0 "$REQ" "$REQ" "" "$REAL_RULES"
PATH="$NOCODEX" chk real0 --check
verdict "without codex, the skeleton's rules file passes" 0 "OK"

# A Terraform directory three levels down reaches tf-apply as ../../../.claude/bin/tf-apply: the
# probes follow the tree, and the project owes an ask entry and a prompt rule for that form.
echo "allowlist-reach --check: a deep Terraform tree"
DEEPASK='["Bash(terraform apply:*)","Bash(gcloud:*)","Bash(../../../.claude/bin/tf-apply run:*)"]'
cp "$REAL_RULES" "$TMP/deep.rules"
printf '%s\n' 'prefix_rule(pattern = ["../../../.claude/bin/tf-apply", "run"], decision = "prompt", justification = "Applies a plan")' >> "$TMP/deep.rules"
ctree deep0 "$REQ" "$REQ" "" "$REAL_RULES"; mkdir -p "$TMP/deep0/terraform/envs/prod"; : > "$TMP/deep0/terraform/envs/prod/main.tf"
PATH="$NOCODEX" chk deep0 --check
verdict "a .tf three levels down with no ask entry and no rule for its tf-apply path is refused" 1 "../../../.claude/bin/tf-apply"
verdict "  …naming the directory" 1 "terraform/envs/prod"
ctree deep1 "$REQ" "$DEEPASK" "" "$REAL_RULES"; mkdir -p "$TMP/deep1/terraform/envs/prod"; : > "$TMP/deep1/terraform/envs/prod/main.tf"
PATH="$NOCODEX" chk deep1 --check
verdict "  …with the ask entry but no prompt rule: still refused" 1 "rules: '../../../.claude/bin/tf-apply run sha256:x' is none, want prompt"
ctree deep2 "$REQ" "$DEEPASK" "" "$TMP/deep.rules"; mkdir -p "$TMP/deep2/terraform/envs/prod"; : > "$TMP/deep2/terraform/envs/prod/main.tf"
PATH="$NOCODEX" chk deep2 --check
verdict "  …with both: passes" 0 "OK"
ctree deep3 "$REQ" "$REQ" "" "$REAL_RULES"; mkdir -p "$TMP/deep3/terraform"; : > "$TMP/deep3/terraform/main.tf"
PATH="$NOCODEX" chk deep3 --check
verdict "a .tf one level down is covered by the skeleton's own forms (must remain allowed)" 0 "OK"
ctree deep4 "$REQ" "$REQ" "" "$REAL_RULES"; mkdir -p "$TMP/deep4/node_modules/x/y/z" "$TMP/deep4/worktrees/lot/terraform/envs/a" "$TMP/deep4/.terraform/m/n/o"
: > "$TMP/deep4/node_modules/x/y/z/a.tf"; : > "$TMP/deep4/worktrees/lot/terraform/envs/a/b.tf"; : > "$TMP/deep4/.terraform/m/n/o/c.tf"
PATH="$NOCODEX" chk deep4 --check
verdict "a .tf under node_modules, .terraform or a lot worktree is no Terraform directory of this project (must remain allowed)" 0 "OK"
ctree deep6 "$REQ" "$REQ" "" "$REAL_RULES"; mkdir -p "$TMP/deep6/terraform/modules/net/sub" "$TMP/deep6/terraform/examples/demo/x"
: > "$TMP/deep6/terraform/modules/net/sub/a.tf"; : > "$TMP/deep6/terraform/examples/demo/x/b.tf"
PATH="$NOCODEX" chk deep6 --check
verdict "a .tf under a modules or examples directory is library code, never applied in place (must remain allowed)" 0 "OK"
NOFIND="$TMP/nofind-bin"; mkdir -p "$NOFIND"
for t in jq bash sed awk grep sort tr cat dirname printf cp mkdir python3; do
    p=$(command -v "$t") && ln -s "$p" "$NOFIND/$t"
done
ctree deep5 "$REQ" "$DEEPASK" "" "$TMP/deep.rules"; mkdir -p "$TMP/deep5/terraform/envs/prod"; : > "$TMP/deep5/terraform/envs/prod/main.tf"
PATH="$NOFIND" chk deep5 --check
verdict "without find the Terraform directories cannot be located: refused, never a quiet pass" 1 "find is required"

printf '%s\n' "$(cat "$REAL_RULES")" 'prefix_rule(pattern = [".claude/bin/tf-apply"], decision = "prompt")' > "$TMP/broad.rules"
ctree broad0 "$REQ" "$REQ" "" "$TMP/broad.rules"
PATH="$NOCODEX" chk broad0 --check
verdict "without codex, an over-broad tf-apply prompt rule is refused" 1 "tf-apply plan"

printf '%s\n' "$(cat "$REAL_RULES")" 'prefix_rule(pattern = ["npm", "test"], decision = "allow", justification = "runs the " + "suite")' > "$TMP/computed.rules"
ctree computed0 "$REQ" "$REQ" "" "$TMP/computed.rules"
PATH="$NOCODEX" chk computed0 --check
verdict "without codex, a computed justification cannot be evaluated and is refused" 1 "cannot evaluate"

printf '%s\n' "$(cat "$REAL_RULES")" 'prefix_rule(pattern = ["npm"] + ["test"], decision = "allow")' > "$TMP/computed-pattern.rules"
ctree computedp0 "$REQ" "$REQ" "" "$TMP/computed-pattern.rules"
PATH="$NOCODEX" chk computedp0 --check
verdict "without codex, a computed pattern cannot be evaluated and is refused" 1 "cannot evaluate"

ctree gone0 "$REQ" "$REQ" "" ""
PATH="$NOCODEX" chk gone0 --check
verdict "without codex, a missing rules file is refused" 1 "cannot evaluate"

# --check never fails open: every unreadable input is a problem.
NOJQ="$TMP/nojq-bin"; mkdir -p "$NOJQ"
for t in bash sed awk grep sort tr cat dirname printf cp mkdir python3 find; do
    p=$(command -v "$t" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$NOJQ/$t"
done
PATH="$NOJQ" chk real0 --check
verdict "--check without jq fails" 1 "needs jq"
PATH="$NOJQ" chk real0
verdict "report mode without jq still exits 0" 0 "needs jq"

ctree noreq "$REQ" "$REQ" "" "$REAL_RULES"; rm "$TMP/noreq/.skeleton/required-settings.json"
PATH="$NOCODEX" chk noreq --check
verdict "a missing required-settings.json is refused" 1 "required-settings.json"

ctree emptyreq '[]' "$REQ" "" "$REAL_RULES"
PATH="$NOCODEX" chk emptyreq --check
verdict "a required-settings.json with no ask entries is refused" 1 "no permissions.ask"

ctree badreq "$REQ" "$REQ" "" "$REAL_RULES"; echo '{' > "$TMP/badreq/.skeleton/required-settings.json"
PATH="$NOCODEX" chk badreq --check
verdict "an unparseable required-settings.json is refused" 1 "required-settings.json"

ctree badset "$REQ" "$REQ" "" "$REAL_RULES"; echo '{' > "$TMP/badset/.claude/settings.json"
PATH="$NOCODEX" chk badset --check
verdict "an unparseable settings.json is refused" 1 "settings.json"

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
