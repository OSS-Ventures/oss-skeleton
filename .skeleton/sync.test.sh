#!/bin/bash
# Self-check for .skeleton/sync. Run: bash .skeleton/sync.test.sh
#
# Hermetic: builds a throwaway skeleton and a throwaway project under mktemp,
# never reads this repo's own manifest, so a manifest edit cannot turn it red
# and a broken script cannot pass because the real manifest happens to be kind.
#
# The cases that matter most are the "must remain allowed" ones: project text
# outside the markers survives a sync byte for byte, and a seeded file the
# project has edited is never overwritten. A sync that loses either is how a
# project stops syncing.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

git_q() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "${@:2}" >/dev/null 2>&1; }

# A skeleton with one owned directory, one owned file, two seeded files, and a
# seeded file inside the owned directory (seeded must win over the prefix).
make_skeleton() {
    local s=$TMP/skel
    rm -rf "$s"; mkdir -p "$s/.skeleton" "$s/tools" "$s/docs"
    cp "$ROOT/.skeleton/sync" "$s/.skeleton/sync"
    printf 'owned .skeleton/\nowned tools/\nowned docs/guide.md\nseeded Makefile\nseeded tools/config.json\n' \
        > "$s/.skeleton/manifest"
    printf 'echo hook v1\n' > "$s/tools/hook.sh"
    chmod +x "$s/tools/hook.sh"
    printf 'old\n' > "$s/tools/retired.sh"
    mkdir -p "$s/tools/my dir" && printf 'accent\n' > "$s/tools/my dir/é.txt"
    printf '{"skeleton": true}\n' > "$s/tools/config.json"
    printf 'guide v1\n' > "$s/docs/guide.md"
    printf 'include skeleton.mk\n' > "$s/Makefile"
    printf '# AGENTS.md\n\n## Project\n\n<stack>\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- skeleton:end -->\n' \
        > "$s/AGENTS.md"
    git_q "$s" init -q && git_q "$s" add -A && git_q "$s" commit -qm skel
}

make_project() {
    local p=$TMP/proj
    rm -rf "$p"; mkdir -p "$p"
    git_q "$p" init -q
}

commit_all() { git_q "$1" add -A && git_q "$1" commit -qm wip; }

SYNC() { "$TMP/skel/.skeleton/sync" "$@" >"$TMP/out" 2>&1; }

# Every line of AGENTS.md outside the marker pair, markers excluded.
outside() { awk 'index($0, "<!-- skeleton:begin") == 1 { on = 1 } !on { print } index($0, "<!-- skeleton:end") == 1 { on = 0 }' "$1"; }

echo "skeleton sync"

# --- bootstrap ---------------------------------------------------------------
make_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "bootstrap into an empty project succeeds" '[ $rc -eq 0 ]'
check "bootstrap copies owned files" 'cmp -s "$TMP/skel/tools/hook.sh" "$TMP/proj/tools/hook.sh"'
check "bootstrap seeds absent seeded files" 'cmp -s "$TMP/skel/Makefile" "$TMP/proj/Makefile"'
check "bootstrap copies the whole AGENTS.md" 'cmp -s "$TMP/skel/AGENTS.md" "$TMP/proj/AGENTS.md"'
check "bootstrap writes a lock" '[ -f "$TMP/proj/.skeleton/lock" ]'
check "bootstrap keeps the executable bit" '[ -x "$TMP/proj/tools/hook.sh" ]'
check "a non-ASCII owned path is copied under its real name" '[ -f "$TMP/proj/tools/my dir/é.txt" ]'
check "every lock stamp is a full sha256" \
    '! grep -v -e "^#" -e "^source " "$TMP/proj/.skeleton/lock" | grep -qvE "^[0-9a-f]{64}(:[x-])? "'
check "the sync output lists new files too, not only a diff" 'grep -q "?? " "$TMP/out"'
check "the lock names the source commit" \
    'grep -q "^source $(git -C "$TMP/skel" rev-parse HEAD)$" "$TMP/proj/.skeleton/lock"'
(cd "$TMP/proj" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "--check is green right after a sync" '[ $rc -eq 0 ]'

# --- update: project text survives, block is replaced -------------------------
commit_all "$TMP/proj"
printf '# AGENTS.md\n\n## Project\n\nStack: Go 1.24, chi\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- skeleton:end -->\n\n## Local appendix\n\nkeep me\n' \
    > "$TMP/proj/AGENTS.md"
printf '{"project": true}\n' > "$TMP/proj/tools/config.json"
# A monolithic Makefile, the shape every project had before skeleton.mk.
printf 'all:\n\tgolangci-lint run\n' > "$TMP/proj/Makefile"
commit_all "$TMP/proj"
sed -i.bak 's/rule v1/rule v2/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak"
printf 'echo hook v2\n' > "$TMP/skel/tools/hook.sh"
git -C "$TMP/skel" rm -q tools/retired.sh
commit_all "$TMP/skel"
outside "$TMP/proj/AGENTS.md" > "$TMP/outside.before"
chmod 644 "$TMP/proj/AGENTS.md"
SYNC "$TMP/proj"; rc=$?
check "replacing the block keeps AGENTS.md's mode" '[ "$(ls -l "$TMP/proj/AGENTS.md" | cut -c1-10)" = "-rw-r--r--" ]'
check "update succeeds" '[ $rc -eq 0 ]'
outside "$TMP/proj/AGENTS.md" > "$TMP/outside.after"
check "every byte outside the block survives" 'cmp -s "$TMP/outside.before" "$TMP/outside.after"'
check "an owned file deleted upstream is deleted here" '[ ! -e "$TMP/proj/tools/retired.sh" ]'
check "the lock no longer lists it" '! grep -q retired "$TMP/proj/.skeleton/lock"'
check "a Makefile without the include is flagged" 'grep -q "include skeleton.mk" "$TMP/out"'
check "update replaces the block" 'grep -q "rule v2" "$TMP/proj/AGENTS.md" && ! grep -q "rule v1" "$TMP/proj/AGENTS.md"'
check "project text above the block survives" 'grep -q "Stack: Go 1.24, chi" "$TMP/proj/AGENTS.md"'
check "project text below the block survives" 'grep -q "keep me" "$TMP/proj/AGENTS.md"'
check "update overwrites owned files" 'grep -q "hook v2" "$TMP/proj/tools/hook.sh"'
check "a seeded file the project edited is never overwritten" 'grep -q golangci "$TMP/proj/Makefile"'
check "a seeded file inside an owned directory is never overwritten" 'grep -q project "$TMP/proj/tools/config.json"'
check "an edited seeded file is reported for review" 'grep -q "Makefile" "$TMP/out"'
(cd "$TMP/proj" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "--check is green after an update" '[ $rc -eq 0 ]'

# --- drift --------------------------------------------------------------------
commit_all "$TMP/proj"
printf 'echo local hack\n' > "$TMP/proj/tools/hook.sh"
(cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
check "--check fails on an edited owned file" '[ $rc -ne 0 ] && grep -q "tools/hook.sh" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- tools/hook.sh
chmod -x "$TMP/proj/tools/hook.sh"
(cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
check "--check fails on a lost executable bit" '[ $rc -ne 0 ] && grep -q "tools/hook.sh" "$TMP/out"'
chmod +x "$TMP/proj/tools/hook.sh"
sed -i.bak 's/rule v2/rule edited locally/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak"
(cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
check "--check fails on an edited block" '[ $rc -ne 0 ] && grep -q "AGENTS.md" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- AGENTS.md
printf 'Stack: Go 1.25\n' >> "$TMP/proj/AGENTS.md"
(cd "$TMP/proj" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "--check stays green on an edit outside the block" '[ $rc -eq 0 ]'
git -C "$TMP/proj" checkout -q -- AGENTS.md
(cd "$TMP/skel" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "--check is green with no lock (the skeleton itself)" '[ $rc -eq 0 ]'

# --- refusals -----------------------------------------------------------------
printf 'dirty\n' > "$TMP/proj/scratch.txt"
SYNC "$TMP/proj"; rc=$?
check "a dirty target is refused" '[ $rc -ne 0 ] && grep -qi "uncommitted" "$TMP/out"'
rm "$TMP/proj/scratch.txt"
check "a refused sync writes nothing" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

printf 'wip\n' >> "$TMP/skel/tools/hook.sh"
SYNC "$TMP/proj"; rc=$?
check "a dirty skeleton checkout is refused" '[ $rc -ne 0 ] && grep -qi "skeleton checkout" "$TMP/out"'
git -C "$TMP/skel" checkout -q -- tools/hook.sh
mkdir -p "$TMP/proj/sub" && printf 'x\n' > "$TMP/proj/sub/keep" && commit_all "$TMP/proj"
SYNC "$TMP/proj/sub"; rc=$?
check "a subdirectory of the project is refused" '[ $rc -ne 0 ] && [ ! -e "$TMP/proj/sub/AGENTS.md" ]'

printf '<!-- skeleton:begin -->\nhalf\n' > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a begin marker without an end is refused" '[ $rc -ne 0 ] && grep -q "marker" "$TMP/out"'
printf '<!-- skeleton:begin -->\na\n<!-- skeleton:end -->\n<!-- skeleton:begin -->\nb\n<!-- skeleton:end -->\n' \
    > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "two blocks are refused" '[ $rc -ne 0 ] && grep -q "marker" "$TMP/out"'
printf '<!-- skeleton:end -->\n<!-- skeleton:begin -->\n' > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an end before its begin is refused" '[ $rc -ne 0 ] && grep -q "marker" "$TMP/out"'

# A project that hand-merged the skeleton before: no markers yet. The block is
# appended and the human is told to delete the old copy once.
printf '# AGENTS.md\n\nOur own rules.\n' > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an AGENTS.md without markers gets the block appended" \
    '[ $rc -eq 0 ] && grep -q "Our own rules." "$TMP/proj/AGENTS.md" && grep -q "rule v2" "$TMP/proj/AGENTS.md"'
check "appending says so" 'grep -qi "appended" "$TMP/out"'
# The block points at § Project, so appending it alone leaves every pointer
# dangling: the section template above the block travels with it.
check "appending brings the § Project template too" 'grep -q "<stack>" "$TMP/proj/AGENTS.md"'
check "appending does not repeat the title" '[ "$(grep -c "^# AGENTS.md" "$TMP/proj/AGENTS.md")" -eq 1 ]'

# Nothing the sync writes may land outside the target: a symlinked directory
# on the way to an owned path is refused before any write.
make_skeleton; make_project
mkdir -p "$TMP/outside" && ln -s ../outside "$TMP/proj/tools" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlink on the way to an owned path is refused" '[ $rc -ne 0 ] && grep -q "symlink" "$TMP/out"'
check "and nothing was written through it" '[ -z "$(ls -A "$TMP/outside")" ]'
check "and nothing was written in the target" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# An owned path the project ignores would be copied and then never committed.
make_project
printf 'tools/\n' > "$TMP/proj/.gitignore" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an owned path the target ignores is refused" '[ $rc -ne 0 ] && grep -q "tools/hook.sh" "$TMP/out"'
check "and nothing was written" '[ ! -e "$TMP/proj/tools" ]'

# A failure part-way prints how to revert, even inside a function.
# (A cp that fails on one file: past the preflight, whatever the uid — a
# read-only directory does not stop root.)
make_project
FAILCP=$TMP/failcp; mkdir -p "$FAILCP"
printf '#!/bin/sh\ncase "$*" in *hook.sh*) exit 1 ;; esac\nexec /bin/cp "$@"\n' > "$FAILCP/cp" && chmod +x "$FAILCP/cp"
PATH=$FAILCP:$PATH "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a failure inside a copy prints the revert command" '[ $rc -ne 0 ] && grep -q "failed part-way" "$TMP/out"'

# The previous lock is the project's file: a path in it leaving the target is
# never acted on, whatever its hash.
make_project
SYNC "$TMP/proj"
printf 'victim\n' > "$TMP/victim"
v=$(shasum -a 256 < "$TMP/victim" | cut -d' ' -f1)
printf '%s:- ../victim\n' "$v" >> "$TMP/proj/.skeleton/lock"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a lock path leaving the target is never deleted" '[ -f "$TMP/victim" ]'
# Inside the tree but not git's to restore: only a tracked file is deleted.
SYNC "$TMP/proj"
h=$(shasum -a 256 < "$TMP/proj/.git/HEAD" | cut -d' ' -f1)
printf '%s:- .git/HEAD\n' "$h" >> "$TMP/proj/.skeleton/lock" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a lock entry under .git is never deleted" '[ -f "$TMP/proj/.git/HEAD" ]'

# A seeded file the project keeps as a symlink is the project's business.
make_project
mkdir -p "$TMP/proj/real" && printf 'all:\n' > "$TMP/proj/real/Makefile"
ln -s real/Makefile "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an existing seeded symlink does not block the sync" '[ $rc -eq 0 ] && [ -L "$TMP/proj/Makefile" ]'

# A dangling symlink at an absent seeded path: cp would create its referent,
# wherever it points. A link is the project's, so it is left alone, not followed.
make_project
ln -s ../dangling-target "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a dangling seeded symlink is never written through" '[ ! -e "$TMP/dangling-target" ] && [ -L "$TMP/proj/Makefile" ]'

# Seeded wins over an owned pattern that also matches it, for the preflight too:
# tools/config.json is matched by `owned tools/` and is seeded.
make_project
mkdir -p "$TMP/proj/tools" "$TMP/proj/real" && printf '{}\n' > "$TMP/proj/real/config.json"
ln -s ../real/config.json "$TMP/proj/tools/config.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a seeded symlink an owned pattern also matches does not block the sync" '[ $rc -eq 0 ] && [ -L "$TMP/proj/tools/config.json" ]'
make_project
mkdir -p "$TMP/proj/real" && printf 'all:\n' > "$TMP/proj/real/Makefile"
ln -s real/Makefile "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"

# An owned file swapped for a symlink to the same bytes is still drift.
commit_all "$TMP/proj"
cp "$TMP/proj/tools/hook.sh" "$TMP/proj/real/hook.sh"
rm "$TMP/proj/tools/hook.sh" && ln -s ../real/hook.sh "$TMP/proj/tools/hook.sh"
(cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
check "--check fails on an owned file replaced by a symlink" '[ $rc -ne 0 ] && grep -q "tools/hook.sh" "$TMP/out"'

# A seeded file the project ignores would be written and never committed too.
make_project
printf 'Makefile\n' > "$TMP/proj/.gitignore" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an absent seeded path the target ignores is refused" '[ $rc -ne 0 ] && grep -q "Makefile" "$TMP/out"'

make_project
printf '<!-- skeleton:begin -->\nold\n<!-- skeleton:end -->\n' > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an AGENTS.md that opens on the begin marker is updated" '[ $rc -eq 0 ] && grep -q "rule v1" "$TMP/proj/AGENTS.md"'
# Every byte outside the block, a missing final newline included.
make_project
printf '# AGENTS.md\n<!-- skeleton:begin -->\nold\n<!-- skeleton:end -->\ntail without newline' > "$TMP/proj/AGENTS.md"
commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a missing final newline after the block survives" '[ "$(tail -c 20 "$TMP/proj/AGENTS.md")" = "tail without newline" ]'

# No sha256 tool: refuse rather than write empty stamps that pass every check.
NOSHA=$TMP/nosha; mkdir -p "$NOSHA"
for f in /usr/bin/* /bin/*; do
    case "${f##*/}" in shasum|sha256sum) continue ;; esac
    [ -e "$NOSHA/${f##*/}" ] || ln -s "$f" "$NOSHA/${f##*/}"
done
make_project
PATH=$NOSHA "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "no sha256 tool is refused" '[ $rc -ne 0 ] && grep -qi "sha256" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
if s256=$(command -v sha256sum); then
    ln -s "$s256" "$NOSHA/sha256sum"
    PATH=$NOSHA "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "sha256sum alone is enough" '[ $rc -eq 0 ] && (cd "$TMP/proj" && PATH=$NOSHA .skeleton/sync --check)'
fi

# The bytes and modes copied are the recorded commit's, not the working tree's:
# git status cannot see a chmod under core.filemode=false, nor an edit under
# assume-unchanged, and the lock would name a commit that never produced them.
make_skeleton; make_project
git -C "$TMP/skel" config core.filemode false && chmod -x "$TMP/skel/tools/hook.sh"
git -C "$TMP/skel" update-index --assume-unchanged tools/hook.sh
printf 'echo tampered\n' > "$TMP/skel/tools/hook.sh"
SYNC "$TMP/proj"; rc=$?
check "the copy is the commit's bytes, not a hidden working-tree edit" '[ $rc -eq 0 ] && grep -q "hook v1" "$TMP/proj/tools/hook.sh"'
check "the copy is the commit's mode, not a hidden chmod" '[ -x "$TMP/proj/tools/hook.sh" ]'
make_skeleton

# export-ignore drops a file from `git archive` though ls-files lists it: the
# snapshot must be the commit's files, all of them.
make_skeleton; make_project
printf 'tools/hook.sh export-ignore\n' > "$TMP/skel/.gitattributes"
printf 'owned .gitattributes\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "an export-ignore file in the skeleton is still synced" '[ $rc -eq 0 ] && grep -q "hook v1" "$TMP/proj/tools/hook.sh"'
make_skeleton

# The hand-diff hint shows the commit's bytes, not a hidden working-tree edit.
make_project
printf 'all:\n' > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
git -C "$TMP/skel" update-index --assume-unchanged Makefile && printf 'hidden\n' >> "$TMP/skel/Makefile"
SYNC "$TMP/proj"; rc=$?
check "the hand-diff hint reads the commit, not the working tree" '[ $rc -eq 0 ] && grep -qE "show [0-9a-f]{40}:" "$TMP/out"'
make_skeleton

# A destination that exists but is not a regular file: cp would write inside a
# directory, under a name nothing checked. Refused before any write.
make_project
mkdir -p "$TMP/proj/tools/hook.sh" "$TMP/outside2" && printf 'ORIGINAL\n' > "$TMP/outside2/victim"
ln -s ../../../outside2/victim "$TMP/proj/tools/hook.sh/hook.sh" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an owned path that is a directory here is refused" '[ $rc -ne 0 ] && grep -q "tools/hook.sh" "$TMP/out"'
check "and nothing outside was written" 'grep -q ORIGINAL "$TMP/outside2/victim"'
check "and nothing in the target was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
# A file where the path needs a directory: refused too, not a half-written tree.
make_project
printf 'x\n' > "$TMP/proj/tools" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a file in the way of an owned path's directory is refused before writing" \
    '[ $rc -ne 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# Case-only rename upstream: on a case-insensitive filesystem the old and new
# names are one file, and git cannot see the change without a `git mv`. The
# sync refuses before writing and prints that one command; after it, the sync
# goes through. The same on either kind of filesystem.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
git -C "$TMP/skel" mv tools/hook.sh tools/tmp-name && git -C "$TMP/skel" mv tools/tmp-name tools/Hook.sh
commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a case-only rename upstream is refused with the git mv to run" \
    '[ $rc -ne 0 ] && grep -q " mv -f -- " "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
git -C "$TMP/proj" mv -f tools/hook.sh tools/Hook.sh && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "after that git mv, the sync goes through" '[ $rc -eq 0 ]'
check "and git tracks the new spelling only" \
    'git -C "$TMP/proj" ls-files tools | grep -qx tools/Hook.sh && ! git -C "$TMP/proj" ls-files tools | grep -qx tools/hook.sh'
(cd "$TMP/proj" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "and --check is green" '[ $rc -eq 0 ]'

# A non-ASCII path renamed by case only: git quotes it unless told not to,
# and the refusal must still fire. (ASCII-only fold: an accented capital
# changed alone is outside the bound the script states.)
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
git -C "$TMP/skel" mv "tools/my dir/é.txt" "tools/my dir/t" && git -C "$TMP/skel" mv "tools/my dir/t" "tools/my dir/é.TXT"
commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a case-only rename of a non-ASCII path is refused too" '[ $rc -ne 0 ] && grep -q " mv -f -- " "$TMP/out"'

# Two files the skeleton ships whose names differ only by case are not a rename.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
if [ ! -e "$TMP/skel/tools/HOOK.SH" ]; then   # a case-sensitive filesystem can hold both
    printf 'other\n' > "$TMP/skel/tools/HOOK.SH" && commit_all "$TMP/skel"
    SYNC "$TMP/proj"; commit_all "$TMP/proj"
    printf 'v3\n' >> "$TMP/skel/tools/hook.sh" && commit_all "$TMP/skel"
    SYNC "$TMP/proj"; rc=$?
    check "two owned files differing only by case are not taken for a rename" '[ $rc -eq 0 ]'
fi

# A symlink to an owned file, retired upstream, is never mistaken for that file.
make_skeleton; make_project
printf 'other\n' > "$TMP/skel/tools/other.sh" && commit_all "$TMP/skel"
SYNC "$TMP/proj"; commit_all "$TMP/proj"
rm "$TMP/proj/tools/other.sh" && ln -s hook.sh "$TMP/proj/tools/other.sh" && commit_all "$TMP/proj"
git -C "$TMP/skel" rm -q tools/other.sh && commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a retired path that is a symlink to an owned file leaves that file alone" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/hook.sh" ] && [ ! -L "$TMP/proj/tools/hook.sh" ]'

# An owned file that becomes seeded is not retired: it is the project's now.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'local\n' >> "$TMP/proj/tools/hook.sh"; commit_all "$TMP/proj"
printf 'seeded tools/hook.sh\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "an owned file turned seeded is not reported as retired" '[ $rc -eq 0 ] && ! grep -q "no longer ships" "$TMP/out"'
check "and keeps the project's edit" 'grep -q local "$TMP/proj/tools/hook.sh"'

# A retired owned file the project edited is kept and reported, never deleted:
# the edit may be the only copy of something.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'local edit\n' >> "$TMP/proj/tools/retired.sh"; commit_all "$TMP/proj"
git -C "$TMP/skel" rm -q tools/retired.sh; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "an edited file retired upstream is kept" '[ $rc -eq 0 ] && grep -q "local edit" "$TMP/proj/tools/retired.sh"'
check "and reported" 'grep -q "tools/retired.sh" "$TMP/out"'

make_project
SYNC "$TMP/nowhere"; rc=$?
check "a target that is not a git repository is refused" '[ $rc -ne 0 ]'
SYNC; rc=$?
check "no target at all is refused" '[ $rc -ne 0 ]'

# The real manifest, in the skeleton itself (a project has its own files, which
# no manifest lists): every entry matches a tracked file, and every tracked file
# is owned, seeded, AGENTS.md or README.md. A file added to the skeleton without
# a manifest line would otherwise never reach a project, silently.
#
# Which repository is the skeleton is read off its remote, never off a missing
# lock: a template copy has no lock either, and its own files would fail this.
is_skeleton() {
    case "$(git -C "$1" remote get-url origin 2>/dev/null)" in
        *[/:]OSS-Ventures/oss-skeleton|*[/:]OSS-Ventures/oss-skeleton.git) return 0 ;;
    esac
    return 1
}
make_project; git -C "$TMP/proj" remote add origin git@github.com:OSS-Ventures/my-app.git
check "a template copy is not taken for the skeleton" '! is_skeleton "$TMP/proj"'
git -C "$TMP/proj" remote set-url origin https://github.com/OSS-Ventures/oss-skeleton
check "the skeleton is recognised by its remote" 'is_skeleton "$TMP/proj"'

if is_skeleton "$ROOT"; then
    covered=$TMP/covered; : > "$covered"; bad=""
    while read -r kind path; do
        case "$kind" in owned|seeded) ;; *) continue ;; esac
        hits=$(git -C "$ROOT" ls-files -- "$path")
        [ -n "$hits" ] || bad="$bad $path"
        printf '%s\n' "$hits" >> "$covered"
    done < "$ROOT/.skeleton/manifest"
    check "every real manifest entry matches a tracked file" '[ -z "$bad" ]'
    printf 'AGENTS.md\nREADME.md\n' >> "$covered"
    stray=$(git -C "$ROOT" ls-files | sort | comm -23 - <(sort -u "$covered"))
    check "every tracked skeleton file is in the manifest${stray:+ (missing: $stray)}" '[ -z "$stray" ]'
fi

echo "skeleton sync: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
