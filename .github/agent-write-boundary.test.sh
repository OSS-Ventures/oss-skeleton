#!/bin/bash
# Self-check for the agent write boundary.
# Run: bash .github/agent-write-boundary.test.sh
#
# Two parts, and the second is the one that matters most.
#
# Part A checks the guard's own logic by piping paths in. Part B checks the
# ENUMERATION the workflow uses to produce those paths, end to end from a real
# patch — because a guard that is correct about the paths it is given is
# worthless if the caller hands it the wrong ones. That split is not
# hypothetical: an earlier fix enumerated paths with `git apply --numstat`,
# which silently reports only a rename's destination, so `git mv
# .github/workflows/gate.yml docs/old-gate.yml` would have deleted the CI gate
# while this suite stayed green, because the suite enumerated differently from
# production.
#
# The last two cases in Part A are the paths that MUST REMAIN ALLOWED
# (AGENTS.md § Review cycle): a boundary that refuses legitimate work is how the
# lane ends up unused rather than safe.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BOUNDARY="$ROOT/.github/agent-write-boundary"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ALLOW="$TMP/allow"
printf 'src/\ntests/\ndocs/\n' > "$ALLOW"

# paths… | boundary
run_paths() {
    local expected=$1 label=$2; shift 2
    printf '%s\0' "$@" | "$BOUNDARY" "$ALLOW" >/dev/null 2>&1
    local actual=$?
    if [ "$actual" = "$expected" ]; then
        echo "  ok   $label"; pass=$((pass + 1))
    else
        echo "  FAIL $label (expected exit $expected, got $actual)"; fail=$((fail + 1))
    fi
}

echo "agent-write-boundary — logic"

run_paths 1 "Makefile is refused"                       "Makefile"
# GNU make reads GNUmakefile first, then makefile, then Makefile: a shadow
# decides what `make all` runs without touching the protected name.
run_paths 1 "the GNUmakefile shadow is refused"         "GNUmakefile"
run_paths 1 "the lowercase makefile shadow is refused"  "makefile"
run_paths 1 "a workflow file is refused"                ".github/workflows/gate.yml"
run_paths 1 "a non-ASCII path in .github/ is refused"   ".github/workflows/gaté.yml"
run_paths 1 ".claude/bin/docs-check is refused"         ".claude/bin/docs-check"
# The agent does not get to amend the rules it is judged by in the pull request
# it wants merged.
run_paths 1 "AGENTS.md is refused"                      "AGENTS.md"
# `* linguist-generated=true` collapses a subtree in the pull request diff and
# `-diff` renders it binary. The lane leaves half its contract to the human
# reading that diff, so hiding it is the same class as weakening the gate.
run_paths 1 ".gitattributes is refused"                 ".gitattributes"
run_paths 1 "a path outside the allowlist is refused"   "vendor/thing.py"
run_paths 1 "one bad path among good ones is refused"   "src/a.py" "Makefile" "tests/b.py"
# A guard whose answer to "nothing" is "fine" fails open.
run_paths 1 "no paths at all is refused"

# EVERY deny-core entry gets a case run against an allowlist that GRANTS it.
# The cases above run under `src/ tests/ docs/`, where Makefile, AGENTS.md,
# .gitattributes and .github/ are refused as "not in the allowlist" whether or
# not a deny core exists — so they pass on a boundary with no deny core at all.
# Measured: replacing DENY_CORE with a single `__never__` entry, and deleting
# .githooks and .codex from DENY_ANYWHERE, both scored 32/32 before these.
# A deny core is exactly the thing a careless allowlist must not be able to
# grant, so the granting allowlist is the only test of it that can fail.
deny_case() {  # <path> <allowlist line that grants it>
    printf '%s\n' "$2" > "$ALLOW"
    run_paths 1 "an allowlist granting $2 cannot write $1" "$1"
    printf 'src/\ntests/\ndocs/\n' > "$ALLOW"
}

deny_case "Makefile"                     "Makefile"
deny_case "GNUmakefile"                  "GNUmakefile"
deny_case "makefile"                     "makefile"
# Case-folded, same reasoning as the tier-two entries below: GNU Make's own
# lookup for GNUmakefile resolves a root GNUMakefile just as well on a
# case-insensitive clone, so a spelling one hop from the three above must
# still be caught.
deny_case "MAKEFILE"                     "MAKEFILE"
deny_case "GNUMakefile"                  "GNUMakefile"
deny_case ".gitattributes"               ".gitattributes"
deny_case "src/.gitattributes"           "src/"
deny_case "AGENTS.md"                    "AGENTS.md"
deny_case "AGENTS.override.md"           "AGENTS.override.md"
deny_case "CLAUDE.md"                    "CLAUDE.md"
deny_case "CLAUDE.local.md"              "CLAUDE.local.md"
deny_case ".github/workflows/gate.yml"   ".github/"
deny_case ".githooks/pre-push"           ".githooks/"
deny_case ".claude/bin/docs-check"       ".claude/"
deny_case ".codex/rules/default.rules"   ".codex/"
deny_case ".agents/plugins/marketplace.json" ".agents/"

# The tier-one entries are ROOT-anchored on purpose, so the nested forms of
# those three must stay allowed — a project whose build recurses has real
# Makefiles under it, and refusing them is how the lane ends up unused.
printf 'src/\n' > "$ALLOW"
run_paths 0 "a nested Makefile is allowed under a granting allowlist" "src/Makefile"
printf 'src/\ntests/\ndocs/\n' > "$ALLOW"

# A nested control file DEFEATS the root one rather than duplicating it, so an
# exact-name deny core only protected the root copy. Demonstrated: with
# `* -diff` in src/.gitattributes, git renders every file under src/ as
# "Binary files differ", and the human reviewing the pull request sees no code
# at all. Same shape for the instructions files and for directory-scoped agent
# definitions under a nested .claude/.
run_paths 1 "a nested .gitattributes is refused"        "src/.gitattributes"
run_paths 1 "a deeply nested .gitattributes is refused" "src/a/b/.gitattributes"
run_paths 1 "a nested AGENTS.md is refused"             "src/AGENTS.md"
# AGENTS.override.md is AGENTS.md's own precedence sibling: Codex reads it
# FIRST when both are present, so a scoped override the deny core misses
# outranks the sibling entry right above it for every later Codex run — the
# reviews this lane depends on included.
run_paths 1 "a nested AGENTS.override.md is refused"    "src/AGENTS.override.md"
run_paths 1 "a nested CLAUDE.md is refused"             "src/CLAUDE.md"
# CLAUDE.local.md is CLAUDE.md's own sibling, loaded the same way.
run_paths 1 "a nested CLAUDE.local.md is refused"       "src/CLAUDE.local.md"
run_paths 1 "a nested .claude/ is refused"              "src/.claude/agents/x.md"
run_paths 1 "a nested .agents/ is refused"              "src/.agents/plugins/marketplace.json"
run_paths 1 "a nested .github/ is refused"              "tests/.github/workflows/x.yml"

# --- must remain allowed ---------------------------------------------------
run_paths 0 "an allowlisted source path is allowed"     "src/thing.py"
run_paths 0 "allowlisted tests and docs are allowed"    "tests/test_a.py" "docs/note.md"
# The half that matters: refusing at every depth must not start refusing
# ordinary names that merely contain a denied one, or a directory that shares a
# word with one. A boundary that refuses legitimate work is how the lane ends up
# unused rather than safe.
run_paths 0 "a source file named after a control file is allowed" \
    "src/gitattributes_helper.py"
run_paths 0 "a directory named agents is allowed"       "src/agents/loader.py"
# Deliberately root-anchored: the gate is the root Makefile, and a nested one is
# an ordinary build file in any project whose build recurses.
run_paths 0 "a nested Makefile is allowed"              "src/Makefile"
# Case-folded: a macOS or Windows clone resolves .GITATTRIBUTES to the file git
# reads. The leading dot is still required, so an ordinary package directory is
# not caught by folding.
run_paths 1 "an uppercase nested .GITATTRIBUTES is refused" "src/.GITATTRIBUTES"
run_paths 1 "a lowercase nested agents.md is refused"       "src/agents.md"
run_paths 1 "a mixed-case nested Claude.md is refused"      "src/Claude.md"
run_paths 1 "a mixed-case nested agents.Override.md is refused" "src/agents.Override.md"
run_paths 0 "an ordinary src/claude package is allowed"     "src/claude/__init__.py"
run_paths 0 "an ordinary src/github helper is allowed"      "src/github/api.py"
# The half that matters, for the new entries too: a name that merely contains
# "override" or "local" must not start refusing ordinary work.
run_paths 0 "a file merely named override is allowed"       "src/config/override.py"
run_paths 0 "a file merely named local is allowed"          "src/config/local.md"
# read returns non-zero on an unterminated final line while still having read
# it, so the last entry of a hand-edited allowlist was dropped.
printf 'src/' > "$ALLOW"
run_paths 0 "an allowlist line with no trailing newline still counts" "src/a.py"
printf 'src/\ntests/\ndocs/\n' > "$ALLOW"

echo
echo "agent-write-boundary — the workflow's enumeration"

# Exactly the commands agent-implement.yml runs. If they drift, this suite stops
# testing production — which is the failure the header describes.
REPO="$TMP/repo"; mkdir -p "$REPO"
git -C "$REPO" init --quiet
git -C "$REPO" config user.email t@t; git -C "$REPO" config user.name t
mkdir -p "$REPO/.github/workflows" "$REPO/src" "$REPO/docs"
printf 'gate\n' > "$REPO/.github/workflows/gate.yml"
printf 'x = 1\n' > "$REPO/src/thing.py"
git -C "$REPO" add -A >/dev/null; git -C "$REPO" commit --quiet -m base

# The agent's patch: rename the CI gate out of .github/, exactly the escape.
git -C "$REPO" mv .github/workflows/gate.yml docs/old-gate.yml >/dev/null
git -C "$REPO" add -A >/dev/null
git -C "$REPO" diff --cached --binary > "$TMP/agent.patch"
git -C "$REPO" reset --hard --quiet HEAD

enumerate() {
    local idx="$TMP/idx"; rm -f "$idx"
    GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree HEAD
    GIT_INDEX_FILE="$idx" git -C "$REPO" apply --cached --whitespace=nowarn "$TMP/agent.patch"
    GIT_INDEX_FILE="$idx" git -C "$REPO" diff-index --cached -z --no-renames --name-only HEAD
}

names=$(enumerate | tr '\0' ' ')
if [[ "$names" == *".github/workflows/gate.yml"* ]]; then
    echo "  ok   the enumeration decomposes a rename into both sides"; pass=$((pass + 1))
else
    echo "  FAIL the enumeration hides a rename's source (got: $names)"; fail=$((fail + 1))
fi

printf 'docs/\n' > "$ALLOW"
if enumerate | "$BOUNDARY" "$ALLOW" >/dev/null 2>&1; then
    echo "  FAIL renaming the CI gate into an allowlisted dir passes the boundary"; fail=$((fail + 1))
else
    echo "  ok   renaming the CI gate into an allowlisted dir is refused"; pass=$((pass + 1))
fi

# The check must not have touched the worktree: that is the whole point of the
# throwaway index, and it is what stops the agent's patch replacing the guard
# before the guard runs.
if [ -z "$(git -C "$REPO" status --porcelain)" ] && [ -f "$REPO/.github/workflows/gate.yml" ]; then
    echo "  ok   enumerating wrote nothing to the worktree"; pass=$((pass + 1))
else
    echo "  FAIL the enumeration modified the worktree"; fail=$((fail + 1))
fi

echo
echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
