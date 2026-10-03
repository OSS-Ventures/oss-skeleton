#!/bin/bash
# Self-check for the protected-branch Git hooks.
# Run: bash .githooks/protected-branches.test.sh

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
GUARD="$ROOT/.githooks/protected-branches"
PRE_PUSH="$ROOT/.githooks/pre-push"
TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT

pass=0
fail=0

check() {
    local expected=$1 label=$2
    shift 2
    "$@" >/dev/null 2>&1
    local actual=$?
    if [ "$actual" = "$expected" ]; then
        echo "  ok   $label"
        pass=$((pass + 1))
    else
        echo "  FAIL $label (expected exit $expected, got $actual)"
        fail=$((fail + 1))
    fi
}

check_stdin() {
    local expected=$1 label=$2 input=$3
    shift 3
    echo "$input" | "$@" >/dev/null 2>&1
    local actual=$?
    if [ "$actual" = "$expected" ]; then
        echo "  ok   $label"
        pass=$((pass + 1))
    else
        echo "  FAIL $label (expected exit $expected, got $actual)"
        fail=$((fail + 1))
    fi
}

echo "executable bit (every hook in .githooks/):"
# Git silently skips a hook it cannot execute, so a mode lost in a copy, a move
# or a checkout with core.fileMode=false is invisible: no error, no guard. Three
# of these are called by Git alone, never by this suite, so nothing else here
# would notice. The *.test.sh suites are run through `bash`, not by Git, and are
# not hooks. Whether Git is pointed at this directory at all (core.hooksPath)
# is `make doctor`'s question, not this suite's: `make harness` runs this on a
# fresh clone and in CI, where nothing has wired it yet.
#
# non_executable_hooks <dir>: print every hook in <dir> lacking the x bit.
non_executable_hooks() {
    local h
    for h in "$1"/*; do
        [ -f "$h" ] || continue
        case "$h" in *.test.sh) continue ;; esac
        [ -x "$h" ] || echo "${h##*/}"
    done
}
NOT_EXEC=$(non_executable_hooks "$ROOT/.githooks")
for h in "$ROOT"/.githooks/*; do
    case "$h" in *.test.sh) continue ;; esac
    [ -f "$h" ] || continue
    name=${h##*/}
    if printf '%s\n' "$NOT_EXEC" | grep -qxF "$name"; then
        echo "  FAIL .githooks/$name is not executable — Git would skip it silently"
        fail=$((fail + 1))
    else
        echo "  ok   .githooks/$name is executable"
        pass=$((pass + 1))
    fi
done
# The check itself must be able to fail: a scratch copy with one hook's x bit
# removed has to be reported, or the loop above passes vacuously.
MODES="$TMP_ROOT/modes"
mkdir -p "$MODES" && cp -p "$ROOT"/.githooks/* "$MODES"/ && chmod -x "$MODES/pre-push"
if [ "$(non_executable_hooks "$MODES")" = "pre-push" ]; then
    echo "  ok   a hook copied without its x bit is reported, and only that one"
    pass=$((pass + 1))
else
    echo "  FAIL a hook copied without its x bit was not reported"
    fail=$((fail + 1))
fi

echo "push guard (refs on stdin):"
check_stdin 1 "push to main blocked"          "refs/heads/x sha refs/heads/main sha"    "$PRE_PUSH"
check_stdin 1 "push to master blocked"        "refs/heads/x sha refs/heads/master sha"  "$PRE_PUSH"
check_stdin 1 "push to develop blocked"       "refs/heads/x sha refs/heads/develop sha" "$PRE_PUSH"
check_stdin 0 "push to feature branch allowed" "refs/heads/x sha refs/heads/feat/x sha" "$PRE_PUSH"
check_stdin 1 "blocked even when one ref of several is main" \
    "refs/heads/a sha refs/heads/feat/a sha
refs/heads/b sha refs/heads/main sha" "$PRE_PUSH"
# A branch merely *named* like a protected one must still push.
check_stdin 0 "'mainline' is not 'main'"      "refs/heads/x sha refs/heads/mainline sha" "$PRE_PUSH"

echo "commit guard (current branch):"
REPO="$TMP_ROOT/repo"
git init -q "$REPO" 2>/dev/null
cd "$REPO" || exit 1
git config user.email t@t.t && git config user.name t
git commit -q --allow-empty -m init 2>/dev/null

git checkout -q -B main 2>/dev/null
check 1 "commit on main blocked" "$GUARD" commit
git checkout -q -B feat/thing 2>/dev/null
check 0 "commit on feature branch allowed" "$GUARD" commit

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
