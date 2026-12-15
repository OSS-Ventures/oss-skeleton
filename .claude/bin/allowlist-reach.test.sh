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

# An inner `*` is any text, as --check reads it (one definition, PY_CLAUDE_RULE).
CSSH='git -c core.sshCommand=CMD fetch ssh://h/r'
tree inner 'Bash(git -c * fetch:*)'
expect "an inner-star rule reaches a form its star spans" inner "$CSSH" "YES via git -c * fetch"
expect "  …and a trailing-wildcard rule still reports as before" colon "$FETCH" "YES via git fetch"

# Report mode reads settings.local.json too, as --check does.
tree localonly 'Bash(git status:*)'
jq -n '{permissions: {allow: ["Bash(git fetch:*)"]}}' > "$TMP/localonly/.claude/settings.local.json"
expect "a rule only in settings.local.json is reported" localonly "$FETCH" "YES via git fetch"

# --- the real allowlist, narrowed -------------------------------------------
# rg and the git fetch wildcard were removed from what Claude Code auto-approves;
# the hook blocks stay as defence in depth. The real settings must reach neither.
echo "allowlist-reach on the real settings:"
mkdir -p "$TMP/real/.claude/bin"
cp "$SCRIPT" "$TMP/real/.claude/bin/allowlist-reach"
# The skeleton's own owned file, never the project's settings: a downstream project may
# widen its allowlist and this suite must still pin what the skeleton ships.
jq '{permissions: {allow: .permissions.allow}}' "$HERE/../../.skeleton/required-settings.json" \
    > "$TMP/real/.claude/settings.json"
expect "the real allowlist does not reach git fetch --upload-pack" real "$FETCH" "no"
expect "the real allowlist does not reach rg --pre" real 'rg --pre CMD needle file.txt' "no"
expect "the real allowlist does not reach rg --hostname-bin" real 'rg --hostname-bin CMD needle file.txt' "no"
jq -e '.permissions.allow | (index("Bash(git fetch origin)") != null) and (index("Bash(git fetch)") != null)' \
    "$TMP/real/.claude/settings.json" >/dev/null \
    && { echo "  ok   git fetch and git fetch origin stay auto-approved (must remain allowed)"; PASS=$((PASS + 1)); } \
    || { echo "  FAIL git fetch and git fetch origin stay auto-approved"; FAIL=$((FAIL + 1)); }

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
    cp "$HERE/gcloud-read" "$TMP/$name/.claude/bin/gcloud-read"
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

# OpenTofu's read commands are allowed by the same rule lines as terraform's: the shipped rules are probed
# for them, and the plan line rewritten back to terraform alone is refused.
sed 's/\[\["terraform", "tofu"\], "plan"\]/["terraform", "plan"]/' "$REAL_RULES" > "$TMP/no-tofu.rules"
ctree notofu "$REQ" "$REQ" "" "$TMP/no-tofu.rules"
PATH="$NOCODEX" chk notofu --check
verdict "rules without the tofu alternative on the plan line are refused" 1 "'tofu plan' is none, want allow"
PATH="$NOCODEX" chk real0 --check
verdict "  …while the shipped rules, probed for tofu plan, tofu show and tofu apply, pass (must remain allowed)" 0 "OK"

# The skeleton names `../../../` (the documented `terraform/envs/<env>`), `../` and `./`; any other depth is
# the project's, and the probes follow the tree: the project owes that form an ask entry and a prompt rule.
echo "allowlist-reach --check: Terraform directories, by depth"
D3='../../../.claude/bin/tf-apply'; D4='../../../../.claude/bin/tf-apply'
ASK3="[\"Bash(terraform apply:*)\",\"Bash(gcloud:*)\",\"Bash($D3 run:*)\"]"
ASK4="[\"Bash(terraform apply:*)\",\"Bash(gcloud:*)\",\"Bash($D3 run:*)\",\"Bash($D4 run:*)\"]"
cp "$REAL_RULES" "$TMP/deep4.rules"
printf '%s\n' "prefix_rule(pattern = [\"$D4\", \"run\"], decision = \"prompt\", justification = \"Applies a plan\")" >> "$TMP/deep4.rules"
tfdir() {  # <tree> <dir> [file]
    mkdir -p "$TMP/$1/$2"; : > "$TMP/$1/$2/${3:-main.tf}"
}
ctree depth3 "$REQ" "$ASK3" "" "$REAL_RULES"; tfdir depth3 terraform/envs/prod
PATH="$NOCODEX" chk depth3 --check
verdict "the documented terraform/envs/<env> passes on the skeleton's own forms, with no project rule" 0 "OK"
ctree depth3b "$REQ" "$REQ" "" "$REAL_RULES"; tfdir depth3b terraform/envs/prod
PATH="$NOCODEX" chk depth3b --check
verdict "…and a settings file without the ask entry the sync merges in is refused, naming the directory" 1 "terraform/envs/prod"
ctree deep0 "$REQ" "$ASK3" "" "$REAL_RULES"; tfdir deep0 infra/terraform/envs/prod
PATH="$NOCODEX" chk deep0 --check
verdict "a .tf four levels down with no ask entry for its tf-apply path is refused" 1 "$D4"
verdict "  …naming the directory" 1 "infra/terraform/envs/prod"
ctree deep1 "$REQ" "$ASK4" "" "$REAL_RULES"; tfdir deep1 infra/terraform/envs/prod
PATH="$NOCODEX" chk deep1 --check
verdict "  …with the ask entry but no prompt rule: still refused" 1 "rules: '$D4 run sha256:x' is none, want prompt"
ctree deep2 "$REQ" "$ASK4" "" "$TMP/deep4.rules"; tfdir deep2 infra/terraform/envs/prod
PATH="$NOCODEX" chk deep2 --check
verdict "  …with both: passes" 0 "OK"
ctree deep3 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir deep3 terraform
PATH="$NOCODEX" chk deep3 --check
verdict "a .tf one level down is covered by the skeleton's own forms (must remain allowed)" 0 "OK"
ctree deep4 "$REQ" "$REQ" "" "$REAL_RULES"
tfdir deep4 node_modules/x/y/z a.tf; tfdir deep4 worktrees/lot/terraform/envs/a b.tf; tfdir deep4 .worktrees/lot/terraform/envs/a b.tf; tfdir deep4 .terraform/m/n/o c.tf
PATH="$NOCODEX" chk deep4 --check
verdict "a .tf under node_modules, .terraform or a lot worktree is no Terraform directory of this project (must remain allowed)" 0 "OK"
ctree deep6 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir deep6 infra/terraform/modules/net/sub a.tf
PATH="$NOCODEX" chk deep6 --check
verdict "a .tf under a modules directory is a child module, never applied in place (must remain allowed)" 0 "OK"
ctree deep7 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir deep7 infra/terraform/examples/prod
PATH="$NOCODEX" chk deep7 --check
verdict "a root config under examples/ is still a Terraform root: refused" 1 "infra/terraform/examples/prod"
ctree deep8 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir deep8 infra/terraform/examples/demo
printf '%s\n' '# skeleton-only paths' 'skeleton-only infra/terraform/examples/demo/' > "$TMP/deep8/.skeleton/manifest"
PATH="$NOCODEX" chk deep8 --check
verdict "a path the skeleton's manifest calls skeleton-only may hold the project's own root: still refused" 1 "infra/terraform/examples/demo"
ctree deep9 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir deep9 infra/terraform/envs/prod main.tf.json
PATH="$NOCODEX" chk deep9 --check
verdict "a root written as .tf.json counts as Terraform" 1 "infra/terraform/envs/prod"
ctree deep10 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir deep10 "infra/terraform/envs/my env"
PATH="$NOCODEX" chk deep10 --check
verdict "a directory name with a space is named whole, and its prefix is the real one" 1 "infra/terraform/envs/my env holds Terraform and reaches tf-apply as ../../../../.claude/bin/tf-apply"
# OpenTofu roots: *.tofu and *.tofu.json count wherever *.tf and *.tf.json do
ctree tofu0 "$REQ" "$ASK3" "" "$REAL_RULES"; tfdir tofu0 terraform/envs/prod main.tofu
PATH="$NOCODEX" chk tofu0 --check
verdict "a .tofu at the documented terraform/envs/<env> passes on the skeleton's own forms" 0 "OK"
ctree tofu1 "$REQ" "$ASK3" "" "$REAL_RULES"; tfdir tofu1 infra/terraform/envs/prod main.tofu
PATH="$NOCODEX" chk tofu1 --check
verdict "a .tofu four levels down with only the depth-3 entry is refused, naming the tf-apply path" 1 "$D4"
verdict "  …naming the directory" 1 "infra/terraform/envs/prod"
ctree tofu2 "$REQ" "$ASK3" "" "$REAL_RULES"; tfdir tofu2 infra/terraform/envs/prod main.tofu.json
PATH="$NOCODEX" chk tofu2 --check
verdict "a .tofu.json four levels down is refused, naming the directory" 1 "infra/terraform/envs/prod"
ctree tofu3 "$REQ" "$ASK4" "" "$TMP/deep4.rules"; tfdir tofu3 infra/terraform/envs/prod main.tofu
PATH="$NOCODEX" chk tofu3 --check
verdict "a .tofu with the depth-4 ask entry and prompt rule passes (must remain allowed)" 0 "OK"
ctree tofu4 "$REQ" "$ASK4" "" "$TMP/deep4.rules"; tfdir tofu4 infra/terraform/envs/prod main.tofu.json
PATH="$NOCODEX" chk tofu4 --check
verdict "  …and so does a .tofu.json (must remain allowed)" 0 "OK"
ctree tofu5 "$REQ" "$REQ" "" "$REAL_RULES"
tfdir tofu5 node_modules/x/y/z a.tofu; tfdir tofu5 worktrees/lot/terraform/envs/a b.tofu; tfdir tofu5 .terraform/m/n/o c.tofu
tfdir tofu5 infra/terraform/modules/net/sub d.tofu
PATH="$NOCODEX" chk tofu5 --check
verdict "a .tofu under node_modules, .terraform, a lot worktree or a modules directory is no root (must remain allowed)" 0 "OK"
ctree wt0 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir wt0 .worktrees/x
PATH="$NOCODEX" chk wt0 --check
verdict "a .tf under .worktrees/ is no Terraform root (must remain allowed)" 0 "OK"
ctree wt1 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir wt1 worktrees.bak/x
PATH="$NOCODEX" chk wt1 --check
verdict "a look-alike worktrees.bak/ is a real directory: refused (must remain refused)" 1 "worktrees.bak/x"
ctree wt2 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir wt2 .worktreesX/x
PATH="$NOCODEX" chk wt2 --check
verdict "a look-alike .worktreesX/ is a real directory: refused (must remain refused)" 1 ".worktreesX/x"
ctree wt3 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir wt3 Xworktrees/x
PATH="$NOCODEX" chk wt3 --check
verdict "Xworktrees/ does not match the escaped .worktrees name: refused (must remain refused)" 1 "Xworktrees/x"
# a git tree: only what git knows counts, and a symlinked config is a config
GITBIN2="$TMP/git-bin"; mkdir -p "$GITBIN2"
for t in jq bash sed awk grep sort tr cat dirname printf cp mkdir python3 find git; do
    p=$(command -v "$t") && ln -s "$p" "$GITBIN2/$t"
done
gtree() {  # <name> : a git tree whose .gitignore names data/ and .terragrunt-cache/
    ctree "$1" "$REQ" "$ASK4" "" "$TMP/deep4.rules"
    git -C "$TMP/$1" init -q
    printf '%s\n' 'data/' '.terragrunt-cache/' > "$TMP/$1/.gitignore"
}
gtree git0; mkdir -p "$TMP/git0/data/pg"; tfdir git0 .terragrunt-cache/a/b/c/envs/x; tfdir git0 data/pg/deep/er/z
PATH="$GITBIN2" chk git0 --check
verdict "in a git tree, a .tf under an ignored directory (a cache, a volume) is no project root (must remain allowed)" 0 "OK"
gtree git0w; mkdir -p "$TMP/git0w/.worktrees/lot"; git -C "$TMP/git0w/.worktrees/lot" init -q; tfdir git0w .worktrees/lot/terraform/envs/a
PATH="$GITBIN2" chk git0w --check
verdict "in a git tree, an untracked nested repository at .worktrees/lot is opened by the walk and dropped by the filter (must remain allowed)" 0 "OK"
gtree git1; tfdir git1 infra/terraform/envs/staging
PATH="$GITBIN2" chk git1 --check
verdict "in a git tree, a new not-yet-added .tf at an uncovered depth still counts: the ask entry for its path is required" 0 "OK"
ctree git2 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/git2" init -q; tfdir git2 infra/terraform/envs/staging
PATH="$GITBIN2" chk git2 --check
verdict "  …and refused without it" 1 "infra/terraform/envs/staging"
# tracked (git add) roots are the normal case: refused without the entry, and the entry satisfies it
ctree git3 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/git3" init -q; tfdir git3 infra/terraform/envs/prod
git -C "$TMP/git3" add -A
PATH="$GITBIN2" chk git3 --check
verdict "a tracked .tf at an uncovered depth is refused without its ask entry" 1 "infra/terraform/envs/prod"
gtree git4; tfdir git4 infra/terraform/envs/prod; git -C "$TMP/git4" add -A
PATH="$GITBIN2" chk git4 --check
verdict "  …and passes with the entry and the rule (must remain allowed)" 0 "OK"
gtree git5 ; tfdir git5 infra/terraform/envs/prod main.tofu; git -C "$TMP/git5" add -A
ctree git6 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/git6" init -q; tfdir git6 infra/terraform/envs/prod main.tofu
git -C "$TMP/git6" add -A
PATH="$GITBIN2" chk git6 --check
verdict "a tracked .tofu at an uncovered depth is refused without its ask entry" 1 "infra/terraform/envs/prod"
PATH="$GITBIN2" chk git5 --check
verdict "  …and passes with the entry and the rule (must remain allowed)" 0 "OK"
# a tracked root deleted from the disk, not yet staged: git still lists it, the tree no longer has it
ctree gone1 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/gone1" init -q; tfdir gone1 infra/terraform/envs/prod
git -C "$TMP/gone1" add -A
git -C "$TMP/gone1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m x
PATH="$GITBIN2" chk gone1 --check
verdict "a tracked root at an uncovered depth, present on disk, still needs its ask entry (must remain refused)" 1 "infra/terraform/envs/prod"
rm -rf "$TMP/gone1/infra"
PATH="$GITBIN2" chk gone1 --check
verdict "  …and once deleted from the disk, unstaged, its old prefix is no longer demanded" 0 "OK"
# a directory called modules-prod, or my_modules, is no child module
ctree filt0 "$REQ" "$REQ" "" "$REAL_RULES"; tfdir filt0 infra/modules-prod/envs/x; tfdir filt0 infra/my_modules/envs/y
PATH="$NOCODEX" chk filt0 --check
verdict "a directory named modules-prod or my_modules still counts: only a directory called exactly modules is a child module" 1 "infra/modules-prod/envs/x"
# a submodule (gitlink) and an untracked nested repository are walked: git lists each as one entry
ctree sub0 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/sub0" init -q
mkdir -p "$TMP/sub0/infra/sub"; git -C "$TMP/sub0/infra/sub" init -q; tfdir sub0 infra/sub/envs/prod
git -C "$TMP/sub0/infra/sub" -c user.name=t -c user.email=t@t add -A; git -C "$TMP/sub0/infra/sub" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -q -m x
git -C "$TMP/sub0" add infra/sub 2>/dev/null
PATH="$GITBIN2" chk sub0 --check
verdict "a Terraform root inside a submodule is read: refused without its ask entry" 1 "infra/sub/envs/prod"
ctree nest0 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/nest0" init -q
mkdir -p "$TMP/nest0/ops/live"; git -C "$TMP/nest0/ops/live" init -q; tfdir nest0 ops/live/envs/prod
PATH="$GITBIN2" chk nest0 --check
verdict "a Terraform root inside an untracked nested repository is read too" 1 "ops/live/envs/prod"
ctree nest1 "$REQ" "$ASK3" "" "$REAL_RULES"; git -C "$TMP/nest1" init -q
mkdir -p "$TMP/nest1/ops/live"; git -C "$TMP/nest1/ops/live" init -q; tfdir nest1 ops/live/envs/prod main.tofu
PATH="$GITBIN2" chk nest1 --check
verdict "an OpenTofu-only root inside an untracked nested repository is read too" 1 "ops/live/envs/prod"
ctree link0 "$REQ" "$REQ" "" "$REAL_RULES"; mkdir -p "$TMP/link0/infra/terraform/envs/prod" "$TMP/link0/elsewhere"
: > "$TMP/link0/elsewhere/real.tf"; ln -s ../../../../elsewhere/real.tf "$TMP/link0/infra/terraform/envs/prod/main.tf"
PATH="$NOCODEX" chk link0 --check
verdict "a root made only of a symlinked .tf is a Terraform root" 1 "infra/terraform/envs/prod"
NOAWK="$TMP/noawk-bin"; mkdir -p "$NOAWK"
for t in jq bash sed grep sort tr cat dirname printf cp mkdir python3 find git; do
    p=$(command -v "$t") && ln -s "$p" "$NOAWK/$t"
done
ctree deep12 "$REQ" "$ASK4" "" "$TMP/deep4.rules"; tfdir deep12 infra/terraform/envs/prod
PATH="$NOAWK" chk deep12 --check
verdict "without awk (or grep, sed, sort, tr) the listing is refused, never an empty tree" 1 "could not list the Terraform directories"
NOFIND="$TMP/nofind-bin"; mkdir -p "$NOFIND"
for t in jq bash sed awk grep sort tr cat dirname printf cp mkdir python3; do
    p=$(command -v "$t") && ln -s "$p" "$NOFIND/$t"
done
ctree deep5 "$REQ" "$ASK4" "" "$TMP/deep4.rules"; tfdir deep5 infra/terraform/envs/prod
PATH="$NOFIND" chk deep5 --check
verdict "without git or find the Terraform directories cannot be located: refused, never a quiet pass" 1 "could not list the Terraform directories"
# The gcloud read wrapper: no ask entry or prompt rule may reach it, raw gcloud must stay asked, and the
# project's narrowing file is judged by the wrapper itself.
echo "allowlist-reach --check: the gcloud read wrapper"
GR='Bash(.claude/bin/gcloud-read:*)'
ctree gr0 "$REQ" "[\"Bash(terraform apply:*)\",\"Bash(gcloud:*)\",\"$GR\"]" "" "$REAL_RULES"
PATH="$NOCODEX" chk gr0 --check
verdict "the wrapper added to the ask list is refused: every read would prompt" 1 "'.claude/bin/gcloud-read logging read' is ask via $GR, want none"
ctree gr1 "$REQ" '["Bash(terraform apply:*)","Bash(gcloud:*)","Bash(.claude/bin/*)"]' "" "$REAL_RULES"
PATH="$NOCODEX" chk gr1 --check
verdict "an ask entry wide enough to reach the wrapper is refused too" 1 "'.claude/bin/gcloud-read logging read' is ask via Bash(.claude/bin/*)"
ctree gr2 '["Bash(terraform apply:*)"]' '["Bash(terraform apply:*)"]' "" "$REAL_RULES"
PATH="$NOCODEX" chk gr2 --check
verdict "raw gcloud asked by no entry is refused, even with the required list edited to match" 1 "'gcloud projects list' is none, want ask"
ctree gr3 '["Bash(terraform apply:*)"]' '["Bash(terraform apply:*)","Bash(gcloud *)"]' "" "$REAL_RULES"
PATH="$NOCODEX" chk gr3 --check
verdict "  …and any spelling that asks for raw gcloud passes (must remain allowed)" 0 "OK"
printf '%s\n' "$(cat "$REAL_RULES")" 'prefix_rule(pattern = [".claude/bin/gcloud-read"], decision = "prompt")' > "$TMP/grprompt.rules"
ctree gr4 "$REQ" "$REQ" "" "$TMP/grprompt.rules"
PATH="$NOCODEX" chk gr4 --check
verdict "a Codex prompt rule on the wrapper is refused" 1 "rules: '.claude/bin/gcloud-read logging read' is prompt, want allow"
grep -v 'gcloud-read' "$REAL_RULES" > "$TMP/grnone.rules"
ctree gr5 "$REQ" "$REQ" "" "$TMP/grnone.rules"
PATH="$NOCODEX" chk gr5 --check
verdict "a Codex rules file that does not allow the wrapper is refused" 1 "rules: '.claude/bin/gcloud-read logging read' is none, want allow"
ctree gr6 "$REQ" "$REQ" "" "$REAL_RULES"; printf '%s\n' 'compute instances delete' > "$TMP/gr6/.skeleton/gcloud-read-narrow"
PATH="$NOCODEX" chk gr6 --check
verdict "a narrowing line that names no form (an attempt to add one) is refused, naming it" 1 "compute instances delete"
ctree gr7 "$REQ" "$REQ" "" "$REAL_RULES"; printf '%s\n' '# reads no logs' 'logging read' 'compute' > "$TMP/gr7/.skeleton/gcloud-read-narrow"
PATH="$NOCODEX" chk gr7 --check
verdict "  …and a file that only removes forms passes (must remain allowed)" 0 "OK"
ctree gr8 "$REQ" "$REQ" "" "$REAL_RULES"; rm "$TMP/gr8/.claude/bin/gcloud-read"
PATH="$NOCODEX" chk gr8 --check
verdict "a tree without the wrapper is refused: its narrowing cannot be checked" 1 "gcloud-read is missing"

# The allow half: no allow grant, Claude's or Codex's, may reach tf-apply in a mode other than plan or
# check, whatever its spelling. Each refusal has an input beside it that must remain allowed.
echo "allowlist-reach --check: allow grants that reach tf-apply"
REAL_ALLOW=$(jq -c '.permissions.allow' "$HERE/../settings.json")
atree() {  # <name> <allow json> [rules file]: the skeleton's ask list and rules, this allow list
    ctree "$1" "$REQ" "$REQ" "" "${3:-$REAL_RULES}"
    jq --argjson a "$2" '.permissions.allow = $a' "$TMP/$1/.claude/settings.json" > "$TMP/$1/s.json" \
        && mv "$TMP/$1/s.json" "$TMP/$1/.claude/settings.json"
}
absroot() { (cd "$TMP/$1" && pwd -P); }  # the root tf-apply plan prints its run line from
refuse_allow() {  # <label> <allow entry> <pattern>
    atree al "[\"$2\"]"; PATH="$NOCODEX" chk al --check; verdict "$1" 1 "$3"
}
accept_allow() {  # <label> <allow json>
    atree al "$2"; PATH="$NOCODEX" chk al --check; verdict "$1" 0 "OK"
}
accept_allow "the skeleton's own shipped allow list passes, gcloud-read and tf-apply plan/check included" "$REAL_ALLOW"
ABS="$(absroot al)/.claude/bin/tf-apply"; atree al0 '[]'; OTHER="$(absroot al0)/.claude/bin/tf-apply"
refuse_allow "an allow on the absolute launcher path tf-apply plan prints, mode run, is refused" "Bash($ABS run:*)" "Bash($ABS run:*)"
refuse_allow "  …and so is one on another checkout's absolute path, no candidate of this tree" "Bash($OTHER run:*)" "Bash($OTHER run:*)"
accept_allow "  …and the same path in mode plan or check passes" "[\"Bash($ABS plan:*)\",\"Bash($ABS check:*)\"]"
refuse_allow "an allow on bash <path> with no mode is refused" "Bash(bash ../../../.claude/bin/tf-apply:*)" "bash ../../../.claude/bin/tf-apply"
refuse_allow "  …and so is bash <launcher> plan: a shell is accepted only before a fixed script, never the launcher" "Bash(bash ../../../.claude/bin/tf-apply plan:*)" "command runner"
accept_allow "  …while <path> plan with no runner passes" '["Bash(../../../.claude/bin/tf-apply plan:*)"]'
refuse_allow "an allow on ./ with no mode is refused" "Bash(./.claude/bin/tf-apply:*)" "Bash(./.claude/bin/tf-apply:*)"
refuse_allow "an allow on env <path> run is refused" "Bash(env ../.claude/bin/tf-apply run:*)" "Bash(env ../.claude/bin/tf-apply run:*)"
refuse_allow "an allow on sh <path> run is refused" "Bash(sh ../../.claude/bin/tf-apply run sha256:abc)" "sh ../../.claude/bin/tf-apply run"
refuse_allow "an allow on a ../ depth the skeleton does not ship, mode run, is refused" "Bash(../../../../../.claude/bin/tf-apply run:*)" "tf-apply run:*)"
accept_allow "  …and that depth in mode check passes" '["Bash(../../../../../.claude/bin/tf-apply check:*)"]'
refuse_allow "a prefix allow on the launcher, every mode, is refused" "Bash(.claude/bin/tf-apply:*)" "Bash(.claude/bin/tf-apply:*)"
refuse_allow "a space-star allow on the launcher is refused" "Bash(.claude/bin/tf-apply *)" "Bash(.claude/bin/tf-apply *)"
refuse_allow "an allow on any other mode (apply) is refused" "Bash(.claude/bin/tf-apply apply)" "Bash(.claude/bin/tf-apply apply)"
refuse_allow "Bash(*) is refused: it reaches the absolute run line no ask entry matches" "Bash(*)" "Bash(*)"
refuse_allow "a bare Bash grant is refused the same way" "Bash" "Bash"
refuse_allow "a wildcard over ../ is refused" "Bash(../*)" "Bash(../*)"
refuse_allow "a wildcard over the root path is refused" "Bash($(absroot al)/*)" "/*)"
refuse_allow "a bash prefix allow is refused: bash <path> run is under it" "Bash(bash:*)" "Bash(bash:*)"
accept_allow "  …and a launcher whose name only starts with tf-apply passes" '["Bash(bash .claude/bin/tf-apply.test.sh)","Bash(shellcheck .claude/bin/tf-apply.test.sh)","Bash(.claude/bin/tf-apply-lint:*)","Bash(.claude/bin/TF-APPLY.test.sh)"]'
# An inner * in a :* rule is any text, as in every other rule: these reach the absolute run line.
for e in '*:*' '* run:*' '*tf-apply run:*' '.claude/bin/tf-* run:*' '../*:*' './*:*'; do
    refuse_allow "an inner * in a :* rule is any text: Bash($e) is refused" "Bash($e)" "Bash($e)"
done
# A rule of assignments only, or with an empty program word, reaches every program.
for e in 'CI=1:*' 'NODE_ENV=test:*' 'A=1;bash:*' 'A=$(true):*' ':*' ' :*' 'CI=1 :*' 'A=1 \"\":*' "A=1 '':*"; do
    refuse_allow "assignments alone or an empty program word are refused: Bash($e)" "Bash($e)" "Bash("
done
refuse_allow "  …named as such" "Bash(CI=1 :*)" "empty program word"
refuse_allow "  …and an assignments-only rule says so" "Bash(CI=1:*)" "assignments only"
# Shell syntax anywhere in the rule text is refused, fail closed, with its own message.
for e in 'git status;bash:*' 'echo x;bash:*' 'echo x && bash:*' 'echo x | bash:*' '`true`:*' '$EMPTY:*' 'echo\nbash:*' \
         'make test 2>&1' 'echo $HOME'; do
    refuse_allow "shell syntax in the rule text is refused: Bash($e)" "Bash($e)" "shell syntax whose matching is not modelled"
done
accept_allow "  …and an assignment before a real program passes" '["Bash(CI=1 npm test:*)","Bash(NODE_ENV=test make check:*)"]'
accept_allow "  …and a first word with a dot, hyphen or slash passes: shell syntax is searched, not just at its start" '["Bash(git status:*)","Bash(.claude/bin/lot list:*)","Bash(docs-check:*)","Bash(./a-b.c/d:*)"]'
accept_allow "  …and an inner * that cannot reach the launcher passes" '["Bash(git log *:*)","Bash(.claude/bin/tf-apply plan:*)","Bash(gh * view:*)"]'
# A command runner reaches tf-apply run whatever its arguments: the first program word decides.
for e in '/bin/bash:*' '/usr/bin/env:*' 'env -i:*' 'env FOO=1:*' 'env TF_IN_AUTOMATION=1:*' 'bash -e:*' \
         'bash --:*' 'bash -c:*' 'exec:*' 'zsh:*' 'dash:*' 'ksh:*' 'sudo:*' 'xargs:*' 'FOO=1 bash:*' '\"/bin/BASH\":*'; do
    refuse_allow "a command runner is refused whatever its arguments: Bash($e)" "Bash($e)" "command runner"
done
# A wildcard or shell syntax as the first program word is refused as a class: its matching is not modelled.
for e in '/usr/bin/*:*' '/bin/*:*' 'sudo*:*' 'su*:*' 'z*:*' '*/bash:*' '*/env:*' 'b?sh:*' '[bz]sh:*' \
         '2>/dev/null bash:*' '(bash:*' '!:*' '{ bash:*' '<in bash:*' 'echo;bash:*' 'echo&bash:*' 'echo|bash:*' \
         'echo(bash:*' 'echo$(bash:*'; do
    refuse_allow "a wildcard or shell syntax first word is refused: Bash($e)" "Bash($e)" "Bash($e)"
done
# Claude matches an allow against the command and its wrapper-stripped form alike, so a grant on a
# wrapper it strips (timeout, time, nice, nohup, stdbuf, noglob) still covers `<wrapper> <launcher> run`:
# the wrapper is a runner, refused whatever follows. `timeout 60 make test` is a known false positive.
for e in 'timeout 60 bash:*' 'nice -n 5 env:*' 'nohup:*' 'time:*' 'timeout:*' 'nice:*' 'stdbuf:*' 'noglob:*' \
         'timeout 60:*' 'nice -n 5:*' 'timeout -s KILL 60 env:*' 'timeout --signal KILL 60 bash:*' \
         'stdbuf -o L env:*' 'time -f %e bash:*' 'timeout 60 make test:*' 'nice -n 5 make:*'; do
    refuse_allow "a wrapper Claude strips is a runner, refused whatever follows: Bash($e)" "Bash($e)" "command runner"
done
# More programs that exec their argument, from Claude's own wrapper and shell names.
for e in 'setsid:*' 'mksh:*' 'ash -e:*' 'hush:*' 'rbash:*' 'toybox:*' 'runuser:*' 'pkexec:*' 'ionice:*' 'chrt:*' \
         'taskset:*' 'flock:*' 'unshare:*' 'nsenter:*' 'watch:*' 'script:*' 'strace:*' 'ltrace:*'; do
    refuse_allow "a program that execs its argument is a runner: Bash($e)" "Bash($e)" "command runner"
done
# A script word is a file: never a +option, never a stdin or descriptor pseudo-path.
for e in 'bash +x:*' 'bash +e:*' 'bash +o posix:*' 'bash +O extglob:*' 'bash /dev/stdin:*' 'sh /dev/fd/0:*' 'bash /proc/self/fd/0:*'; do
    refuse_allow "a shell before a +option or a pseudo-path is no fixed script: Bash($e)" "Bash($e)" "command runner"
done
for e in 'bash -c:*' 'bash --:*' 'sh:*' 'bash *:*' 'bash FOO=1:*'; do
    refuse_allow "a shell not followed by a fixed script is refused: Bash($e)" "Bash($e)" "Bash($e)"
done
accept_allow "a shell before a fixed script, and ordinary programs, pass" \
    '["Bash(bash .githooks/protected-branches.test.sh)","Bash(bash scripts/test.sh:*)","Bash(mksh scripts/test.sh)","Bash(make test:*)","Bash(/usr/bin/make:*)","Bash(scripts/mytf-apply run:*)","Bash(bash scripts/mytf-apply:*)","Bash(scripts/watchdog:*)"]'
accept_allow "  …and ordinary programs, interpreters and names that only start like a runner pass" \
    '["Bash(make test:*)","Bash(npm run build:*)","Bash(git commit:*)","Bash(python3 -m pytest:*)","Bash(shellcheck:*)","Bash(envsubst:*)","Bash(bashate:*)"]'
# The launcher read sees through quotes, backslashes and case (APFS runs TF-APPLY).
refuse_allow "a quoted launcher path in mode run is refused" 'Bash(\".claude/bin/tf-apply\" run:*)' "tf-apply in mode 'run'"
refuse_allow "a launcher path in another case is refused" "Bash(.claude/bin/TF-APPLY run:*)" "tf-apply in mode 'run'"
refuse_allow "a backslash-escaped launcher path is refused" 'Bash(\\.claude/bin/tf-apply run:*)' "tf-apply in mode 'run'"
refuse_allow "an entry that mentions tf-apply and cannot be tokenised is refused" 'Bash(\".claude/bin/tf-apply run:*)' "cannot be read"
accept_allow "  …and a quoted launcher path in mode plan passes" '["Bash(\".claude/bin/tf-apply\" plan:*)"]'
atree loc0 "$REAL_ALLOW"; printf '%s\n' '{"permissions":{"allow":["Bash(../../.claude/bin/tf-apply run:*)"]}}' > "$TMP/loc0/.claude/settings.local.json"
PATH="$NOCODEX" chk loc0 --check
verdict "an allow in settings.local.json is read too, naming the file" 1 "settings.local.json"
atree loc1 "$REAL_ALLOW"; printf '%s\n' '{"permissions":{"allow":["Bash(../../.claude/bin/tf-apply plan:*)","Bash(make test)"]}}' > "$TMP/loc1/.claude/settings.local.json"
PATH="$NOCODEX" chk loc1 --check
verdict "  …and a settings.local.json with only plan and unrelated grants passes" 0 "OK"
atree loc2 "$REAL_ALLOW"; echo '{' > "$TMP/loc2/.claude/settings.local.json"
PATH="$NOCODEX" chk loc2 --check
verdict "an unparseable settings.local.json is refused, never skipped" 1 "settings.local.json"
# Codex: the same spellings as allow rules below the end marker, read without codex.
codex_allow() {  # <name> <pattern>: the skeleton's rules plus one project allow rule
    printf '%s\n' "$(cat "$REAL_RULES")" "prefix_rule(pattern = $2, decision = \"allow\")" > "$TMP/$1.rules"
    atree "$1" "$REAL_ALLOW" "$TMP/$1.rules"
}
mkdir -p "$TMP/cx0"; ABS0="$(absroot cx0)/.claude/bin/tf-apply"
codex_allow cx0 "[\"$ABS0\"]"
PATH="$NOCODEX" chk cx0 --check
verdict "a Codex allow on the absolute launcher path is refused without codex" 1 "rules: allow"
codex_allow cx1 '["bash", "../../../.claude/bin/tf-apply"]'
PATH="$NOCODEX" chk cx1 --check
verdict "a Codex allow on bash <path> is refused" 1 "bash"
codex_allow cx2 '[["./.claude/bin/tf-apply", ".claude/bin/tf-apply"], "run"]'
PATH="$NOCODEX" chk cx2 --check
verdict "a Codex allow on run is refused even where a prompt rule outranks it" 1 "run"
codex_allow cx3 '["env"]'
PATH="$NOCODEX" chk cx3 --check
verdict "a Codex allow on env alone is refused: env <path> run is under it" 1 "env"
for pat in '["/bin/bash"]' '["env", "-i"]' '["bash", "-x"]' '[["make", "zsh"]]'; do
    codex_allow cxr "$pat"; PATH="$NOCODEX" chk cxr --check
    verdict "a Codex allow on a command runner is refused whatever follows: $pat" 1 "command runner"
done
codex_allow cxc '[".claude/bin/TF-APPLY"]'; PATH="$NOCODEX" chk cxc --check
verdict "a Codex allow on the launcher in another case is refused" 1 "tf-apply in mode"
codex_allow cxn '["nohup"]'; PATH="$NOCODEX" chk cxn --check
verdict "a Codex allow on nohup is refused: Codex strips no wrapper, so it runs whatever follows" 1 "command runner"
for pat in '["bash", "+x"]' '["sh", "/dev/stdin"]' '["setsid"]' '["noglob"]'; do
    codex_allow cxr2 "$pat"; PATH="$NOCODEX" chk cxr2 --check
    verdict "a Codex allow on a runner without a fixed script is refused: $pat" 1 "command runner"
done
codex_allow cxs '["bash", "scripts/test.sh"]'; PATH="$NOCODEX" chk cxs --check
verdict "  …and a Codex allow on a shell before a fixed script passes" 0 "OK"
codex_allow cxm '["make", "test"]'; PATH="$NOCODEX" chk cxm --check
verdict "  …and a Codex allow on an ordinary program passes" 0 "OK"
codex_allow cx4 '["../../.claude/bin/tf-apply", ["plan", "check"]]'
PATH="$NOCODEX" chk cx4 --check
verdict "  …and a Codex allow on plan and check at any depth passes" 0 "OK"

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

    chk cx0 --check
    verdict "codex execpolicy also finds the absolute-path allow reaching run" 1 "codex: '$ABS0 run sha256:x' is reached by an allow rule"
    chk cx4 --check
    verdict "  …and agrees a plan/check allow reaches nothing" 0 "codex execpolicy agrees"
else
    echo "  skip codex-backed --check tests: codex is not on PATH"
fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
