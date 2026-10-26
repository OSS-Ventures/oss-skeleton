#!/usr/bin/env bash
# Tests for ruff-check: the skeleton's own Python — the lock's files, or in the
# skeleton itself the manifest's owned entries — is linted under the explicit
# default rules and nothing else, a project's Python beside it never is, a
# finding fails it, and no ruff on PATH, or a project with no lock yet, is a
# visible skip that passes rather than a silent green. Also the owned-files
# contract the lockless case rests on.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}
git_q() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "${@:2}" >/dev/null 2>&1; }

# A fake ruff recording its argv, one per line, exiting with FAKE_RC.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/fake-ruff" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_ARGS"
exit "${FAKE_RC:-0}"
SH
chmod +x "$TMP/bin/fake-ruff"
fake() { HARNESS_RUFF="$TMP/bin/fake-ruff" FAKE_ARGS="$TMP/args" FAKE_RC=${FAKE_RC:-0} bash "$1/.github/scripts/ruff-check" 2>&1; }
linted() { grep -qx -- "$1" "$TMP/args"; }

# This checkout — unless it is a project with no lock yet, where owned-files
# refuses and ruff-check skips (the fixture below pins that).
bash "$HERE/owned-files" >/dev/null 2>&1; owned_rc=$?
if [ "$owned_rc" = 3 ]; then
    echo "  skip this checkout's own Python: no .skeleton/lock, so ruff-check skips here until the first sync writes it"
else
    out=$(FAKE_RC=0 fake "$HERE/../.."); rc=$?
    check "a clean ruff passes, linted under exactly E4, E7, E9 and F, isolated from any project config" \
        '[ $rc = 0 ] && linted --isolated && linted E4,E7,E9,F'
    check "…over the skeleton's own Python: .py files and python-shebang scripts alike" \
        'linted .github/scripts/check-doc-links.py && linted .claude/hooks/block-secret-dump.py && linted .github/agent-write-boundary && linted .github/agent-issue-brief'
    check "…and no shell script" '! linted .github/scripts/ruff-check && ! linted .github/scripts/is-skeleton'
    out=$(FAKE_RC=1 fake "$HERE/../.."); rc=$?
    check "a finding fails it" '[ $rc != 0 ]'
fi
out=$(HARNESS_RUFF="$TMP/bin/no-such-ruff" bash "$HERE/ruff-check" 2>&1); rc=$?
check "no ruff on PATH is a skip line that passes, never a silent green" \
    '[ $rc = 0 ] && grep -q "^  skip ruff: not on PATH" <<<"$out"'

# A project: the skeleton's owned files beside its own Python, one of them
# (mine.py) the project's own file inside an owned directory.
P=$TMP/proj
mkdir -p "$P/.github/scripts" "$P/.skeleton"
cp "$HERE/ruff-check" "$HERE/owned-files" "$HERE/is-skeleton" "$P/.github/scripts/"
printf 'owned .github/scripts/\nowned .github/agent-x\nseeded .github/scripts/seeded.py\n' > "$P/.skeleton/manifest"
printf 'import os\n' > "$P/.github/scripts/owned.py"
printf '#!/usr/bin/env python3\nimport os\n' > "$P/.github/agent-x"
printf 'import os  # the project keeps this, under its own ruff config\n' > "$P/.github/foo.py"
printf 'import os\n' > "$P/.github/scripts/seeded.py"
printf 'import os  # the project keeps its own, beside the owned scripts\n' > "$P/.github/scripts/mine.py"
printf '#!/usr/bin/env bash\necho hi\n' > "$P/.github/scripts/tool.sh"
git_q "$P" init -q && git_q "$P" add -A && git_q "$P" commit -qm p
SKELETON_ORIGIN=https://github.com/OSS-Ventures/oss-skeleton
OTHER_ORIGIN=https://github.com/someone/other-project

# A template copy before its first sync: no lock, an origin that is not the
# skeleton. The manifest's owned directories hold mine.py too, so owned-files
# cannot tell it from the skeleton's: it refuses rather than claim it.
git_q "$P" remote add origin "$OTHER_ORIGIN"
out=$(bash "$P/.github/scripts/owned-files" 2>&1); rc=$?
check "owned-files with no lock off the skeleton refuses (exit 3), naming the first sync, and lists nothing" \
    '[ $rc = 3 ] && grep -q "first sync writes it" <<<"$out" && ! grep -q "^\.github/" <<<"$out"'
out=$(bash "$P/.github/scripts/owned-files" --manifest 2>&1); rc=$?
check "…while --manifest still lists the manifest's owned entries there (docs-check's reading)" \
    '[ $rc = 0 ] && grep -qx .github/scripts/owned.py <<<"$out"'
rm -f "$TMP/args"
out=$(fake "$P"); rc=$?
check "with no lock off the skeleton, ruff-check skips aloud and lints nothing: the project's own file in an owned directory is never read" \
    '[ $rc = 0 ] && grep -q "^  skip ruff: no .skeleton/lock" <<<"$out" && [ ! -e "$TMP/args" ]'
git_q "$P" remote remove origin
out=$(fake "$P"); rc=$?
check "…and so with no origin at all" '[ $rc = 0 ] && grep -q "^  skip ruff: no .skeleton/lock" <<<"$out" && [ ! -e "$TMP/args" ]'

# The skeleton itself has no lock either: there every tracked file in an owned
# directory is the skeleton's, read off the manifest.
git_q "$P" remote add origin "$SKELETON_ORIGIN"
out=$(fake "$P"); rc=$?
check "a lockless tree whose origin is the skeleton lints the manifest's owned Python, a shebang script included (must remain allowed)" \
    '[ $rc = 0 ] && linted .github/scripts/owned.py && linted .github/agent-x && ! grep -q "^  skip" <<<"$out"'
check "…and never a file outside the owned entries, a seeded file, or a shell script" \
    '! linted .github/foo.py && ! linted .github/scripts/seeded.py && ! linted .github/scripts/tool.sh'

git_q "$P" remote set-url origin "$OTHER_ORIGIN"
printf '# Written by .skeleton/sync\nsource 0123\n%064d .github/scripts/owned.py\n%064d AGENTS.md#skeleton\n' 0 0 > "$P/.skeleton/lock"
out=$(fake "$P"); rc=$?
check "with a lock, only the files it lists are linted, a project file in an owned directory not among them" \
    '[ $rc = 0 ] && linted .github/scripts/owned.py && ! linted .github/scripts/mine.py && ! linted .github/agent-x'

# The real thing, when ruff is here — HARNESS_RUFF's, as ruff-check finds it,
# or one on PATH: a project file's finding never fails it, an owned file's does.
if command -v "${HARNESS_RUFF:-ruff}" >/dev/null 2>&1; then
    rm "$P/.skeleton/lock"
    printf 'X = 1\n' > "$P/.github/scripts/owned.py"
    printf '#!/usr/bin/env python3\nX = 1\n' > "$P/.github/agent-x"
    out=$(bash "$P/.github/scripts/ruff-check" 2>&1); rc=$?
    check "ruff: with no lock off the skeleton, an unused import in the project's own .github/scripts/mine.py does not fail it" '[ $rc = 0 ]'
    git_q "$P" remote set-url origin "$SKELETON_ORIGIN"
    rm "$P/.github/scripts/mine.py"
    out=$(bash "$P/.github/scripts/ruff-check" 2>&1); rc=$?
    check "ruff: an unused import in the project's own .github/foo.py does not fail it (must remain allowed)" '[ $rc = 0 ]'
    printf 'import os\n' > "$P/.github/scripts/owned.py"
    out=$(bash "$P/.github/scripts/ruff-check" 2>&1); rc=$?
    check "ruff: an unused import in an owned file does" '[ $rc != 0 ] && grep -q "F401" <<<"$out"'
else
    echo "  skip ruff: neither HARNESS_RUFF nor PATH has one — the real-ruff cases did not run"
fi

echo "ruff-check: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
