#!/usr/bin/env bash
# Tests for harness-route: what the harness job must run for a change — `full`, `docs` (the doc checks
# alone) or `none` — read off the merge commit GitHub checks out (a pull request) or the pushed commit.
# Every case builds real commits in a temp repository. stdout is always exactly one word, `full` on doubt.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
# The router and its classifier run from a temp root holding a copy of the real manifest and a project.json
# with no extras, so no case reads the live project's own gate.harness_inputs.
ROUTE="$TMP/real/.github/scripts/harness-route"
mkdir -p "$TMP/real/.github/scripts" "$TMP/real/.skeleton"
cp "$HERE/harness-route" "$HERE/harness-inputs" "$TMP/real/.github/scripts/"
cp "$HERE/../../.skeleton/manifest" "$TMP/real/.skeleton/manifest"; echo '{"version": 3}' > "$TMP/real/.skeleton/project.json"
# The temp repositories read no user or system git configuration (hooks, signing, aliases).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_CONFIG_NOSYSTEM=1
# A tag run of gate.yml runs this suite through `make harness` with the runner's own ref variables set, and the
# router reads them: every case sets its own, so none inherits a tag's.
unset GITHUB_REF GITHUB_REF_TYPE
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}
g() { git -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@" >/dev/null 2>&1; }
repeat() { printf "%${2}s" '' | tr ' ' "$1"; }

# repo <name>: a repository on main holding one app file, one doc and an AGENTS.md.
repo() {
    R="$TMP/$1"; mkdir -p "$R/src" "$R/docs"; cd "$R" || exit 1
    g init -q -b main
    echo a > src/app.go; echo d > docs/guide.md; echo i > AGENTS.md
    g add -A; g commit -q -m base
}
# pr <name> <commands…>: base on main, the commands on a branch, then GitHub's merge commit on main.
pr() {
    repo "$1"; shift
    g checkout -q -b feature
    eval "$@"
    g add -A; g commit -q --allow-empty -m change
    g checkout -q main
    g merge -q --no-ff -m merge feature
}
# route <event> [before] [base] [ref] [ref_type]: the word and the exit code, in the repo `pr` or `repo` just made.
route() {
    out=$(cd "$R" && SKELETON_EVENT_NAME=$1 SKELETON_BEFORE=${2:-} SKELETON_BASE_REF=${3-main} SKELETON_DEFAULT_BRANCH=main \
        GITHUB_REF=${4:-refs/heads/main} GITHUB_REF_TYPE=${5:-branch} \
        python3 -I "${ROUTE_BIN:-$ROUTE}" 2>"$TMP/err"); rc=$?
}
word() { [ "$rc" = 0 ] && [ "$out" = "$1" ]; }
pr_word() { route pull_request; word "$1"; }

echo "harness-route"

pr app 'echo b >> src/app.go; echo n > src/new.go'
check "an app-only change routes none" "pr_word none"
check "stdout is one word and a reason goes to stderr" "[ \$(printf '%s' \"\$out\" | wc -w) = 1 ] && [ -s \"\$TMP/err\" ]"
pr appdoc 'echo b >> src/app.go; echo more >> docs/guide.md'
check "app plus a doc routes docs" "pr_word docs"
pr onlydoc 'echo more >> docs/guide.md; echo x > docs/NEW.MD'
check "docs alone (any case of .md) route docs" "pr_word docs"
pr input 'echo b >> src/app.go; echo x >> AGENTS.md'
check "a harness input routes full" "pr_word full"
pr input2 'mkdir -p infra/a/b; echo x > infra/a/b/main.tf'
check "a *.tf at depth 3 routes full" "pr_word full"
pr input3 'mkdir -p a/b; echo x > a/b/tool.mk'
check "a *.mk routes full" "pr_word full"
pr del 'git rm -q src/app.go'
check "a delete routes full" "pr_word full"
pr ren 'git mv src/app.go src/main.go'
check "a rename routes full" "pr_word full"
pr sym 'ln -s app.go src/link'
check "a symlink added routes full" "pr_word full"
pr gitlink 'git update-index --add --cacheinfo 160000,$(git rev-parse HEAD),vendor/sub'
check "a gitlink routes full" "pr_word full"
pr typechg 'rm src/app.go; ln -s docs src/app.go'
check "a file turned into a symlink routes full" "pr_word full"
pr nonascii "echo x > \$'src/caf\\303\\251.go'"
check "a non-ASCII path routes full" "pr_word full"
pr attrs 'echo "* text eol=crlf" > .gitattributes'
check "a PR adding only .gitattributes routes full, not none" "pr_word full"
pr attrs2 'mkdir -p src/sub; echo "*.sh eol=lf" > src/sub/.gitattributes'
check "a nested .gitattributes routes full" "pr_word full"
pr pymod 'echo x > json.py'
check "a root-level json.py routes full" "pr_word full"
pr pymod2 'echo x > src/json.py'
check "a nested .py file still routes none" "pr_word none"
pr empty ':'
check "an empty diff routes full" "pr_word full"

# A base .gitmodules with `ignore = all` must not hide a gitlink change from the diff.
repo subign
printf '[submodule "v"]\n\tpath = v\n\turl = ./nowhere\n\tignore = all\n' > "$R/.gitmodules"
g -C "$R" add .gitmodules; g -C "$R" update-index --add --cacheinfo "160000,$(repeat a 40),v"; g -C "$R" commit -q -m sub
g -C "$R" checkout -q -b feature; echo b >> "$R/src/app.go"; g -C "$R" add src/app.go
g -C "$R" update-index --cacheinfo "160000,$(repeat b 40),v"; g -C "$R" commit -q -m bump
g -C "$R" checkout -q main; g -C "$R" merge -q --no-ff -m merge feature
check "a gitlink change routes full though the base .gitmodules sets ignore = all" "pr_word full"

pr app2 'echo b >> src/app.go'
check "a base that is not the default branch routes full" "route pull_request '' release; word full"
check "an empty base routes full" "route pull_request '' ''; word full"
check "schedule routes full" "route schedule; word full"
check "workflow_dispatch routes full" "route workflow_dispatch; word full"
check "an unset event routes full" "route ''; word full"

repo plain
check "a pull_request checkout that is not a merge commit routes full" "route pull_request; word full"
echo b >> "$R/src/app.go"; g -C "$R" commit -q -am push1
BEFORE=$(git -C "$R" rev-parse HEAD^1)
check "a push whose before equals HEAD^1 is classified: none for app code" "route push \"\$BEFORE\"; word none"
echo x >> "$R/docs/guide.md"; g -C "$R" commit -q -am push2
BEFORE=$(git -C "$R" rev-parse HEAD^1)
check "...docs for a doc-only push" "route push \"\$BEFORE\"; word docs"
echo x >> "$R/AGENTS.md"; g -C "$R" commit -q -am push3
BEFORE=$(git -C "$R" rev-parse HEAD^1)
check "...full for an input push" "route push \"\$BEFORE\"; word full"
check "a push whose before is not HEAD^1 routes full" "route push \"\$(git -C \"\$R\" rev-parse HEAD^1^1)\"; word full"
check "a push with a short, empty or non-hex before routes full" \
    "route push abc123; word full && route push ''; word full && route push \"\$(repeat z 40)\"; word full"
check "a push with the all-zero before routes full" "route push \"\$(repeat 0 40)\"; word full"
# A tag run: its `before` equals its parent like an ordinary push, and only the runner's ref says otherwise.
echo b >> "$R/src/app.go"; g -C "$R" commit -q -am push4
BEFORE=$(git -C "$R" rev-parse HEAD^1)
check "a tag push whose before equals HEAD^1 routes full, the reason naming a tag" \
    "route push \"\$BEFORE\" main refs/tags/v1.2.3 branch; word full && grep -qi tag \"\$TMP/err\""
check "...also when only GITHUB_REF_TYPE says tag" \
    "route push \"\$BEFORE\" main refs/heads/main tag; word full && grep -qi tag \"\$TMP/err\""
check "the same push on a branch still routes none (must remain allowed)" \
    "route push \"\$BEFORE\" main refs/heads/main branch; word none"
pr app4 'echo b >> src/app.go'
check "a pull request whose ref is refs/pull/1/merge still routes none for app code (must remain allowed)" \
    "route pull_request '' main refs/pull/1/merge; word none"

# The classifier is sibling-resolved: a missing, failing or noisy one routes full.
mkbin() { mkdir -p "$TMP/$1"; cp "$ROUTE" "$TMP/$1/harness-route"; ROUTE_BIN="$TMP/$1/harness-route"; }
pr app3 'echo b >> src/app.go'
mkbin nosib
check "a missing classifier routes full" "route pull_request; word full"
mkbin exit2; printf 'import sys\nsys.exit(2)\n' > "$TMP/exit2/harness-inputs"
check "a classifier exiting 2 routes full" "route pull_request; word full"
mkbin exit1; printf 'import sys\nsys.exit(1)\n' > "$TMP/exit1/harness-inputs"
check "a classifier exiting 1 routes full" "route pull_request; word full"
mkbin crash; printf 'import os\nos.kill(os.getpid(), 9)\n' > "$TMP/crash/harness-inputs"
check "a classifier killed by a signal routes full" "route pull_request; word full"
mkbin ok; printf 'import sys\nsys.stdin.buffer.read()\nsys.exit(0)\n' > "$TMP/ok/harness-inputs"
check "a classifier exiting 0 lets the diff route none" "route pull_request; word none"
unset ROUTE_BIN
check "a router with no git repository around it prints full" \
    "out=\$(cd \"\$TMP\" && SKELETON_EVENT_NAME=pull_request SKELETON_BASE_REF=main SKELETON_DEFAULT_BRANCH=main python3 -I \"\$ROUTE\" 2>/dev/null); [ \"\$out\" = full ]"

echo "passed: $passed, failed: $failed"
[ "$failed" = 0 ]
