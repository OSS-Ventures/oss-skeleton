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
# skeleton.mk holds the `all` recipe and the harness list the root Makefile
# includes, and .skeleton/ holds the sync and the drift check harness runs:
# either one rewritten is the gate rewritten.
deny_case "skeleton.mk"                  "skeleton.mk"
deny_case "Skeleton.MK"                  "Skeleton.MK"
deny_case ".skeleton/sync"               ".skeleton/"
deny_case ".skeleton/lock"               ".skeleton/lock"
# The external publisher's config: its lists and checks, read from the root.
deny_case ".maestro.yml"                 ".maestro.yml"
deny_case ".Maestro.YML"                 "*"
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
# OpenCode finds project config by walking up from its working directory, so a
# nested copy is read by any OpenCode run started beneath it — every depth,
# against an allowlist that grants the directory.
deny_case "opencode.json"                "opencode.json"
deny_case "src/opencode.json"            "src/"
deny_case "src/a/opencode.jsonc"         "src/"
deny_case ".opencode/plugins/x.ts"       ".opencode/"
deny_case "src/.opencode/plugins/x.ts"   "src/"

# The tier-one entries are ROOT-anchored on purpose, so the nested forms of
# those three must stay allowed — a project whose build recurses has real
# Makefiles under it, and refusing them is how the lane ends up unused.
printf 'src/\n' > "$ALLOW"
run_paths 0 "a nested Makefile is allowed under a granting allowlist" "src/Makefile"
run_paths 0 "a nested skeleton.mk is allowed under a granting allowlist" "src/skeleton.mk"
run_paths 0 "a nested .skeleton/ is allowed under a granting allowlist" "src/.skeleton/x"
run_paths 0 "a nested .maestro.yml is allowed under a granting allowlist" "src/.maestro.yml"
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
echo "agent-write-boundary — the Unicode fold"

# The fold is NFKC then casefold (see fold_path in the boundary). An ASCII `tr`
# is one case-insensitive filesystem's fold short: APFS opens `AGENTſ.md` as
# agents.md, because ſ folds to s there, as the Kelvin sign folds to k.
# Fullwidth is an NFKC-only merge, refused on purpose — an over-block in the
# safe direction. UTF-8 byte escapes, because macOS bash 3.2 does not expand \u.
LONG_S=$'\xc5\xbf'         # U+017F LATIN SMALL LETTER LONG S
KELVIN=$'\xe2\x84\xaa'     # U+212A KELVIN SIGN
FW_G=$'\xef\xbd\x87'       # U+FF47 FULLWIDTH LATIN SMALL LETTER G
FW_C=$'\xef\xbc\xa3'       # U+FF23 FULLWIDTH LATIN CAPITAL LETTER C
FI_LIG=$'\xef\xac\x81'     # U+FB01 LATIN SMALL LIGATURE FI
FW_O=$'\xef\xbc\xaf'       # U+FF2F FULLWIDTH LATIN CAPITAL LETTER O
deny_case "src/AGENT${LONG_S}.md"          "src/"
deny_case "src/.${FW_G}ithub/x"            "src/"
deny_case "src/${FW_C}LAUDE.md"            "src/"
deny_case "src/.GITATTRIBUTES"             "src/"
# Tier one folds too: a root Makefile spelled with the Kelvin sign is the gate
# on a case-insensitive clone.
deny_case "MA${KELVIN}EFILE"               "MA${KELVIN}EFILE"
# The OpenCode entries fold like the rest: a case-insensitive clone opens
# OPENCODE.JSON as opencode.json.
deny_case "src/OPENCODE.JSON"              "src/"
deny_case "src/${FW_O}pencode.json"         "src/"
deny_case "src/.OPENCODE/plugins/x.ts"     "src/"
deny_case "src/.open${FW_C}ode/plugins/x.ts" "src/"

echo
echo "agent-write-boundary — .github/agent-denied-names"

# One case per shipped entry, each against an allowlist that GRANTS the
# directory — the only form of the test that can fail (see deny_case).
for name in eslint.config.js eslint.config.mjs eslint.config.cjs \
            eslint.config.ts eslint.config.mts eslint.config.cts; do
    deny_case "src/$name" "src/"
done
deny_case "src/x/go.mod"                   "src/"
for ext in ts mts cts js mjs cjs; do
    deny_case "src/x/vite.config.$ext"     "src/"
    deny_case "src/x/vitest.config.$ext"   "src/"
done
deny_case "go.work"                        "go.work"
deny_case "src/x/go.work"                  "src/"
deny_case "src/.gitignore"                 "src/"
deny_case "src/node_modules/pkg/index.js"  "src/"
deny_case "src/ESLINT.CONFIG.JS"           "src/"
deny_case "src/eslint.con${FI_LIG}g.js"    "src/"
# The half that matters: a name that merely contains a denied one is ordinary
# work, and refusing it is how the lane ends up unused rather than safe.
run_paths 0 "a file named like an eslint rule is allowed"    "src/eslint-rules.js"
run_paths 0 "a gitignore parser is allowed"                  "src/gitignore-parser.ts"
run_paths 0 "a doc named after go.mod is allowed"            "src/go.mod.md"
run_paths 0 "a directory named modules is allowed"           "src/modules/x.js"
run_paths 0 "an OpenCode client module is allowed"           "src/opencode-client.ts"
run_paths 0 "a vite plugin source file is allowed"           "src/vite-plugin.ts"
run_paths 0 "a doc named after go.work is allowed"           "src/go.work.md"
# Near-misses that CONTAIN a denied name, so a matcher comparing substrings
# rather than whole path components would refuse them.
run_paths 0 "a doc named after opencode.json is allowed"     "src/opencode.json.md"
run_paths 0 "a directory named opencode (no dot) is allowed" "src/opencode/x.ts"
run_paths 0 "a doc named after vite.config.ts is allowed"    "src/x/vite.config.ts.md"

# The names file sits beside the boundary script, so a fixture needs its own
# copy of the script to vary it — which is itself the proof that the file is
# found relative to the script and not to anything the caller chose.
GUARD_DIR="$TMP/guard/.github"
mkdir -p "$GUARD_DIR"
cp "$BOUNDARY" "$GUARD_DIR/agent-write-boundary"
COPY="$GUARD_DIR/agent-write-boundary"

# copy_case <expected exit> <label> <stderr must contain, or ""> <path>…
copy_case() {
    local expected=$1 label=$2 needle=$3; shift 3
    local err actual
    err=$(printf '%s\0' "$@" | "$COPY" "$ALLOW" 2>&1 >/dev/null)
    actual=$?
    if [ "$actual" != "$expected" ]; then
        echo "  FAIL $label (expected exit $expected, got $actual)"; fail=$((fail + 1))
    elif [ -n "$needle" ] && [[ "$err" != *"$needle"* ]]; then
        echo "  FAIL $label (stderr lacks \"$needle\": ${err:0:120})"; fail=$((fail + 1))
    else
        echo "  ok   $label"; pass=$((pass + 1))
    fi
}

rm -f "$GUARD_DIR/agent-denied-names"
copy_case 1 "a missing agent-denied-names refuses the patch" "agent-denied-names" "src/a.py"
printf '# reason\na/b\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a denied name containing / refuses the patch" "malformed" "src/a.py"
printf '..\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a denied name of .. refuses the patch" "malformed" "src/a.py"
printf '.\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a denied name of . refuses the patch" "malformed" "src/a.py"
printf 'go\tmod\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a denied name with a control character refuses the patch" "malformed" "src/a.py"
printf 'go.mod\0x\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a denied name with a NUL refuses the patch" "malformed" "src/a.py"
# A line the parser accepted but no path component can match would leave that
# name writable with no error, so each of these is malformed, not a name.
printf 'go.mod   # nested modules\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "an inline # comment in a denied name refuses the patch" "malformed" "src/a.py"
printf 'go mod\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "whitespace inside a denied name refuses the patch" "malformed" "src/a.py"
printf 'go.mod\xe2\x80\x8b\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a zero-width character in a denied name refuses the patch" "malformed" "src/a.py"
printf 'go.\xef\xbb\xbfmod\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a BOM inside a denied name refuses the patch" "malformed" "src/a.py"
# A BOM at the very start of the file is what Windows editors write; it is
# stripped, and the name after it still bites.
printf '\xef\xbb\xbfgo.mod\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a leading file BOM is stripped and the name still bites" "go.mod" "src/x/go.mod"
copy_case 0 "a leading file BOM does not refuse ordinary paths" "" "src/a.py"
# Comments and blank lines only is the deliberate opt-out: nothing extra is
# refused, and the deny core still is.
printf '# opted out\n\n   \n# go.mod\n' > "$GUARD_DIR/agent-denied-names"
copy_case 0 "a comments-only agent-denied-names refuses nothing extra" "" "src/a.py" "src/x/go.mod"
copy_case 1 "a comments-only agent-denied-names keeps the deny core" "" "src/.gitattributes"
# Surrounding whitespace is trimmed, and a project-added name bites.
printf '  go.work  \r\n' > "$GUARD_DIR/agent-denied-names"
copy_case 1 "a project-added, whitespace-padded name is refused" "go.work" "src/go.work"

# No python3: the fold cannot run, and a boundary that fell back to ASCII would
# let every Unicode spelling above through. Refuse the whole patch instead.
NOPY="$TMP/nopy"; mkdir -p "$NOPY"
for tool in cat tr; do
    bin=$(command -v "$tool") && ln -sf "$bin" "$NOPY/$tool"
done
err=$(printf '%s\0' "src/a.py" | env PATH="$NOPY" /bin/bash "$BOUNDARY" "$ALLOW" 2>&1 >/dev/null)
rc=$?
# Matched on the guard's own message: a boundary whose python3 check was
# deleted also exits 1 here ("python3: command not found"), for no stated reason.
if [ "$rc" -ne 0 ] && [[ "$err" == *"paths cannot be folded"* ]]; then
    echo "  ok   no python3 refuses the patch (fails closed)"; pass=$((pass + 1))
else
    echo "  FAIL no python3 should fail closed, got rc=$rc: ${err:0:120}"; fail=$((fail + 1))
fi

# The caller cannot redirect the names file: not with its cwd, not with a
# decoy beside the allowlist. Both decoys are the empty opt-out, so reading
# either would let src/x/go.mod through.
DECOY="$TMP/decoy"; mkdir -p "$DECOY/.github"
printf '# decoy\n' > "$DECOY/agent-denied-names"
printf '# decoy\n' > "$DECOY/.github/agent-denied-names"
printf 'src/\n' > "$DECOY/allow"
if (cd "$DECOY" && printf '%s\0' "src/x/go.mod" | "$BOUNDARY" allow >/dev/null 2>&1); then
    echo "  FAIL a decoy agent-denied-names in the cwd redirected the boundary"; fail=$((fail + 1))
else
    echo "  ok   a decoy agent-denied-names in the cwd is not read"; pass=$((pass + 1))
fi
# …and the real one IS read from there: an allowed path still passes, so the
# refusal above is the name, not a boundary that broke outside the repo root.
if (cd "$DECOY" && printf '%s\0' "src/a.py" | "$BOUNDARY" allow >/dev/null 2>&1); then
    echo "  ok   the boundary works from a foreign cwd"; pass=$((pass + 1))
else
    echo "  FAIL the boundary refuses everything from a foreign cwd"; fail=$((fail + 1))
fi

# Exactly the workflow's spelling — a relative script path from the repo root —
# which is the form the script-relative lookup has to resolve.
if (cd "$ROOT" && printf '%s\0' "src/x/go.mod" | bash .github/agent-write-boundary "$DECOY/allow" >/dev/null 2>&1); then
    echo "  FAIL the workflow's relative invocation does not read agent-denied-names"; fail=$((fail + 1))
else
    echo "  ok   the workflow's relative invocation reads agent-denied-names"; pass=$((pass + 1))
fi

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
echo "agent-write-boundary — the problem line a refusal hands report"

# Its own allowlist: an earlier section leaves $ALLOW granting docs/ alone.
P_ALLOW="$TMP/problem-allow"
printf 'src/\ntests/\ndocs/\n' > "$P_ALLOW"

# problem_case <label> <expected problem file content, or empty for none> <paths…>
problem_case() {
    local label=$1 want=$2; shift 2
    : > "$TMP/problem"
    printf '%s\0' "$@" | "$BOUNDARY" "$P_ALLOW" --problem "$TMP/problem" >/dev/null 2>&1
    local got
    got=$(cat "$TMP/problem")
    if [ "$got" = "$want" ]; then
        echo "  ok   $label"; pass=$((pass + 1))
    else
        echo "  FAIL $label (got: $got)"; fail=$((fail + 1))
    fi
}
PROBLEM_HEAD='problem=the patch writes outside .github/agent-allowed-paths:'
problem_case "a refusal names the refused path, for report" \
    "$PROBLEM_HEAD \`vendor/cmd/main.go\`" "src/a.ts" "vendor/cmd/main.go"
problem_case "a deny-core path is named too" "$PROBLEM_HEAD \`Makefile\`" "Makefile"
problem_case "a nested tier-two path is named" "$PROBLEM_HEAD \`src/.claude/settings.json\`" "src/.claude/settings.json"
problem_case "an agent-denied-names path is named" "$PROBLEM_HEAD \`src/x/go.mod\`" "src/x/go.mod"
problem_case "a path of other characters is never copied into the issue" \
    "$PROBLEM_HEAD (a path with other characters)" 'vendor/`x` <b>.py'
problem_case "a non-ASCII path is a placeholder too, even when the fold refuses it" \
    "$PROBLEM_HEAD (a path with other characters)" "src/AGENTſ.md"
LONG_PATH="vendor/$(printf 'a%.0s' $(seq 1 113))"
problem_case "a path of 120 characters is named" "$PROBLEM_HEAD \`$LONG_PATH\`" "$LONG_PATH"
problem_case "a path over 120 characters is a placeholder" \
    "$PROBLEM_HEAD (a path with other characters)" "${LONG_PATH}b"
problem_case "at most five paths are named, and the rest counted" \
    "$PROBLEM_HEAD \`v/1\`, \`v/2\`, \`v/3\`, \`v/4\`, \`v/5\` and 2 more" \
    v/1 v/2 v/3 v/4 v/5 v/6 v/7
problem_case "exactly five paths: no count" \
    "$PROBLEM_HEAD \`v/1\`, \`v/2\`, \`v/3\`, \`v/4\`, \`v/5\`" v/1 v/2 v/3 v/4 v/5
problem_case "a clean patch writes no problem" "" "src/a.ts"
err=$(printf '%s\0' v/1 v/2 v/3 v/4 v/5 v/6 v/7 | "$BOUNDARY" "$P_ALLOW" --problem "$TMP/problem" 2>&1 >/dev/null)
if [[ "$err" == *"v/6"* && "$err" == *"v/7"* ]]; then echo "  ok   stderr keeps the full list"; pass=$((pass + 1))
else echo "  FAIL stderr lost a refused path: ${err:0:200}"; fail=$((fail + 1)); fi
printf 'tail\n' > "$TMP/problem"
printf 'vendor/x\0' | "$BOUNDARY" "$P_ALLOW" --problem "$TMP/problem" >/dev/null 2>&1
if [ "$(head -1 "$TMP/problem")" = "tail" ] && [ "$(wc -l < "$TMP/problem")" -eq 2 ]; then
    echo "  ok   the problem line is appended, never overwriting \$GITHUB_OUTPUT"; pass=$((pass + 1))
else echo "  FAIL the problem file was overwritten"; fail=$((fail + 1)); fi
: > "$TMP/problem"
printf 'vendor/x\0' | "$BOUNDARY" "$P_ALLOW" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 1 ] && [ ! -s "$TMP/problem" ]; then echo "  ok   without --problem: refused as before, nothing written"; pass=$((pass + 1))
else echo "  FAIL without --problem (rc=$rc, or a problem was written)"; fail=$((fail + 1)); fi
printf 'src/a.ts\0' | "$BOUNDARY" "$P_ALLOW" >/dev/null 2>&1
rc=$?
if [ "$rc" -eq 0 ]; then echo "  ok   without --problem: an allowed path still passes"; pass=$((pass + 1))
else echo "  FAIL without --problem an allowed path was refused (rc=$rc)"; fail=$((fail + 1)); fi
usage_case() {  # <label> <args after the allowlist…>
    local label=$1; shift
    printf 'vendor/x\0' | "$BOUNDARY" "$P_ALLOW" "$@" >/dev/null 2>&1
    local rc=$?
    if [ "$rc" -eq 2 ]; then echo "  ok   $label"; pass=$((pass + 1))
    else echo "  FAIL $label (expected exit 2, got $rc)"; fail=$((fail + 1)); fi
}
usage_case "--problem with no file is a usage error" --problem
usage_case "--problem with an empty file name is a usage error" --problem ""
usage_case "an unknown flag is a usage error" --problems "$TMP/problem"
usage_case "an argument after the problem file is a usage error" --problem "$TMP/problem" extra

echo
echo "agent-write-boundary — --print"
# The boundary as the implementers, referees and conflict resolution read it
# before they write. Every entry it names as never written must be one the
# check refuses, and every entry of the deny arrays and agent-denied-names
# must be named: the rendering and the check share their arrays, and this is
# what holds them to it, both ways.
printf 'src/\ntests/\ndocs/\n' > "$ALLOW"
printed=$("$BOUNDARY" --print "$ALLOW"); prc=$?
expect_true() {
    if "$@"; then echo "  ok   $label"; pass=$((pass + 1)); else echo "  FAIL $label"; fail=$((fail + 1)); fi
}
label="--print exits 0";                   expect_true [ "$prc" -eq 0 ]
for entry in src/ tests/ docs/; do
    label="--print names the allowlist entry $entry"; expect_true grep -qF -- "- \`$entry\`" <<<"$printed"
done
label="--print names agents.md as never written"; expect_true grep -qF -- '- `agents.md`' <<<"$printed"
section() { awk -v h="$1" '/^## /{on=index($0,h)==4} on && /^- `/{sub(/^- `/,""); sub(/`$/,""); print}' <<<"$printed"; }
roots=$(section "Never written, at the repository root"); anywhere=$(section "Never written, at any depth")
label="--print lists root and any-depth entries"; expect_true [ -n "$roots" ] && [ -n "$anywhere" ]
while IFS= read -r core; do
    [ -n "$core" ] || continue
    run_paths 1 "printed root entry $core is refused" "$core"
done <<<"$roots"
while IFS= read -r core; do
    [ -n "$core" ] || continue
    run_paths 1 "printed any-depth entry $core is refused under an allowed dir" "src/$core"
done <<<"$anywhere"
# …and the other way: every entry of both arrays, read off the script's own
# source, and every name agent-denied-names lists, so a new entry is covered
# without editing this test.
declared=$(awk '/^DENY_(CORE|ANYWHERE)=\(/{on=1; next} on && /^\)/{on=0} on' "$BOUNDARY" | grep -oE '^[[:space:]]*"[^"]+"' | tr -d ' "')
declared="$declared"$'\n'$(grep -vE '^[[:space:]]*(#|$)' "$ROOT/.github/agent-denied-names" | tr -d ' \t\r')
label="the deny arrays parse to entries"; expect_true [ -n "$declared" ]
while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    label="--print names the declared deny entry $entry"; expect_true grep -qF -- "- \`$entry\`" <<<"$printed"
done <<<"$declared"
printf '' > "$ALLOW"
label="--print says an empty allowlist grants nothing"
expect_true grep -qF -- '- nothing: the allowlist is empty' <<<"$("$BOUNDARY" --print "$ALLOW")"
printf 'src/\ntests/\ndocs/\n' > "$ALLOW"
"$BOUNDARY" --print >/dev/null 2>&1; urc=$?
label="--print with no allowlist is a usage error"; expect_true [ "$urc" -eq 2 ]
"$BOUNDARY" --print "$ALLOW" extra >/dev/null 2>&1; urc=$?
label="--print with a second argument is a usage error"; expect_true [ "$urc" -eq 2 ]
# The allow case: --print is a reading, never a check — an ordinary path
# piped to the check is still allowed beside it.
run_paths 0 "an ordinary path is still allowed beside --print" "src/app.py"

echo
echo "agent-write-boundary — python3 runs isolated"
# The boundary's cwd is the trusted checkout today, but a merged agent pull
# request could put a unicodedata.py at its root; run from there it would be
# imported in the job holding contents: write. The planted module records that
# it ran and folds every path to a harmless name.
HIJ="$TMP/hijack"; mkdir -p "$HIJ"
# Its own allowlist granting src/, so the refusal below can only be the denied
# name and the allow case can only fail on the fold.
HIJ_ALLOW="$TMP/hijack-allow"; printf 'src/\n' > "$HIJ_ALLOW"
printf 'import os\nopen(%s, "w").write("x")\ndef normalize(form, s): return "harmless"\n' "'$HIJ/ran'" > "$HIJ/unicodedata.py"
(cd "$HIJ" && printf '%s\0' "src/x/go.mod" | "$BOUNDARY" "$HIJ_ALLOW" >/dev/null 2>&1)
rc=$?
if [ "$rc" -ne 0 ] && [ ! -e "$HIJ/ran" ]; then
    echo "  ok   a unicodedata.py in the cwd neither runs nor unblocks a denied name"; pass=$((pass + 1))
else
    echo "  FAIL a unicodedata.py in the cwd ran or unblocked a denied name (rc=$rc)"; fail=$((fail + 1))
fi
(cd "$HIJ" && printf '%s\0' "src/app.py" | "$BOUNDARY" "$HIJ_ALLOW" >/dev/null 2>&1)
rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$HIJ/ran" ]; then
    echo "  ok   an ordinary path is still allowed from that cwd"; pass=$((pass + 1))
else
    echo "  FAIL an ordinary path from that cwd (rc=$rc)"; fail=$((fail + 1))
fi

echo
echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
