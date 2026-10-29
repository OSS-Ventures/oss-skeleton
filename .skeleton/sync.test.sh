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
check "a first sync ends with the steps it cannot take" \
    'grep -q "first sync — next" "$TMP/out" && grep -q "git config core.hooksPath .githooks" "$TMP/out" && grep -q "§ Project in AGENTS.md" "$TMP/out" && grep -q "make doctor" "$TMP/out"'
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
check "a later sync does not repeat the first sync's steps (must remain allowed)" '! grep -q "first sync" "$TMP/out"'
check "the listing of changed paths never shows the staging directory" '! grep -q "skeleton-sync" "$TMP/out"'
check "but still lists the paths the update changed" 'grep -q "tools/hook.sh" "$TMP/out"'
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
# A 0644 file the system says may be run is not a changed exec bit: Docker
# Desktop's shared mount answers so inside the harness-linux container, and a
# macOS ACL does natively. Hosts without ACLs (Linux) skip it.
if [ -f "$TMP/proj/docs/guide.md" ] && chmod +a "user:$(id -un) allow execute" "$TMP/proj/docs/guide.md" 2>/dev/null; then
    (cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
    check "--check reads the exec bit off the mode, not off whether the file may be run" '[ $rc -eq 0 ]'
    chmod -a "user:$(id -un) allow execute" "$TMP/proj/docs/guide.md"
else
    echo "  skip the exec bit read off the mode: no ACL support here (chmod +a)"
fi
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

# A project's own file inside an owned directory is the project's: the manifest
# expands to skeleton-tracked files only, so a sync neither writes, deletes nor
# flags it (.githooks/pre-commit.local is the real case).
make_project
SYNC "$TMP/proj"
printf '#!/bin/sh\nexit 0\n' > "$TMP/proj/tools/pre-commit.local" && chmod +x "$TMP/proj/tools/pre-commit.local"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project file added under an owned directory survives a sync untouched" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/tools/pre-commit.local")" = "$(printf "#!/bin/sh\nexit 0")" ] && [ -x "$TMP/proj/tools/pre-commit.local" ]'
(cd "$TMP/proj" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "and --check stays green with it there" '[ $rc -eq 0 ]'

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
# Its block holds no skeleton commit's bytes, so the replacement is consented to.
printf '<!-- skeleton:begin -->\nold\n<!-- skeleton:end -->\n' > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
SYNC --replace-owned "$TMP/proj"; rc=$?
check "an AGENTS.md that opens on the begin marker is updated" '[ $rc -eq 0 ] && grep -q "rule v1" "$TMP/proj/AGENTS.md"'
# Every byte outside the block, a missing final newline included.
make_project
printf '# AGENTS.md\n<!-- skeleton:begin -->\nold\n<!-- skeleton:end -->\ntail without newline' > "$TMP/proj/AGENTS.md"
commit_all "$TMP/proj"
SYNC --replace-owned "$TMP/proj"; rc=$?
check "a missing final newline after the block survives" \
    '[ $rc -eq 0 ] && grep -q "rule v1" "$TMP/proj/AGENTS.md" && [ "$(tail -c 20 "$TMP/proj/AGENTS.md")" = "tail without newline" ]'
# The same opening on the begin marker, with nothing between the markers: no
# project content to lose, so it goes through with no flag (must remain allowed).
make_project
printf '<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "bare markers on line 1 get the block with no flag" '[ $rc -eq 0 ] && grep -q "rule v1" "$TMP/proj/AGENTS.md"'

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

# Either tool alone is enough, and a lock written by one is checked by the other: both print
# `<hex>  -` on stdin, so choosing sha256sum first changes no stamp.
only_tool() {  # only_tool <dir> <tool>: a PATH dir with everything but the sha tools, plus <tool>
    local d=$1 t=$2 f
    rm -rf "$d"; mkdir -p "$d"
    for f in /usr/bin/* /bin/*; do
        case "${f##*/}" in shasum|sha256sum) continue ;; esac
        [ -e "$d/${f##*/}" ] || ln -s "$f" "$d/${f##*/}"
    done
    ln -s "$(command -v "$t")" "$d/$t"
}
if command -v shasum >/dev/null 2>&1; then
    only_tool "$TMP/only-shasum" shasum
    make_project
    PATH=$TMP/only-shasum "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "shasum alone is enough" '[ $rc -eq 0 ] && (cd "$TMP/proj" && PATH=$TMP/only-shasum .skeleton/sync --check)'
else
    echo "  skip shasum alone: no shasum here"
fi
if command -v shasum >/dev/null 2>&1 && command -v sha256sum >/dev/null 2>&1; then
    for pair in "sha256sum shasum" "shasum sha256sum"; do
        wr=${pair% *}; rd=${pair#* }
        only_tool "$TMP/only-$wr" "$wr"; only_tool "$TMP/only-$rd" "$rd"
        make_project
        PATH=$TMP/only-$wr "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
        check "a lock written with $wr only is checked green with $rd only" \
            '[ $rc -eq 0 ] && (cd "$TMP/proj" && PATH=$TMP/only-$rd .skeleton/sync --check)'
    done
else
    echo "  skip cross-tool lock check: both sha256sum and shasum are needed"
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

# --- rendered outputs, merged settings and Codex rules -----------------------
# A skeleton whose manifest carries the three generated kinds. The renderer is
# the real one (frozen, stdlib only); the two merge helpers are stubs keeping
# the frozen CLIs and logging every call, since their own lots test them.
PH_JSON='{"version": 3, "toolchain": {"profiles": {"base": []}}}'
FILLED_JSON='{"version": 3, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}}'
GATE_ONLY_JSON='{"version": 3, "toolchain": {"profiles": {"base": [], "gate": [{"name": "Fixtures", "run": ["make fx"]}]}}}'
STUB_LOG=$TMP/helpers.log; export STUB_LOG

write_helper_stubs() {  # <dir>
    cat > "$1/settings-merge" <<'EOF'
#!/bin/bash
echo "settings-merge $*" >> "${STUB_LOG:-/dev/null}"
if [ "$1" = --check ]; then
    grep -q 'terraform init:\*' "$3" && { echo "permissions.allow: retired"; exit 1; }
    grep -q NULLMATCHER "$3" && { echo "settings-merge: $3: matcher is null" >&2; exit 2; }
    grep -q disableAllHooks "$3" && { echo "hooks disabled"; exit 1; }
    grep -q '"required"' "$3" && exit 0
    echo "missing: required"; exit 1
fi
grep -q BROKEN "$2" && { echo "settings-merge: $2 is broken" >&2; exit 2; }
grep -q 'terraform init:\*' "$2" && echo "settings-merge: removed retired permissions.allow entry Bash(terraform init:*)" >&2
grep -v 'terraform init:\*' "$2"; grep -q '"required"' "$2" || echo '"required"'
echo '// merged'
EOF
    cat > "$1/codex-block" <<'EOF'
#!/bin/bash
echo "codex-block $*" >> "${STUB_LOG:-/dev/null}"
check=0; [ "$1" = --check ] && { check=1; shift; }
if [ "$1" = --previous ]; then
    case "$2" in */.skeleton/upstream/.codex/rules/default.rules) ;; *) echo "codex-block stub: --previous is not the kept upstream copy: $2" >&2; exit 2 ;; esac
    [ -f "$2" ] || { echo "codex-block stub: --previous file is missing: $2" >&2; exit 2; }
    shift 2
fi
grep -q DENYRULE "$2" && { echo "codex-block: replacing the block would drop a deny rule in $2" >&2; exit 2; }
out=$(awk '/^# skeleton:begin/{on=1} !on{print} /^# skeleton:end/{on=0}' "$2"
      echo "# skeleton:begin"; awk '/^# skeleton:end/{on=0} on{print} /^# skeleton:begin/{on=1}' "$1"; echo "# skeleton:end")
if [ "$check" = 1 ]; then [ "$out" = "$(cat "$2")" ]; exit $?; fi
echo "codex-block: moved into the block: stub line" >&2
printf '%s\n' "$out"
EOF
    chmod +x "$1/settings-merge" "$1/codex-block"
}

make_gen_skeleton() {
    make_skeleton
    local s=$TMP/skel
    mkdir -p "$s/.skeleton/templates/wf" "$s/.claude" "$s/.codex/rules"
    cp "$ROOT"/.skeleton/render "$ROOT"/.skeleton/render_*.py "$s/.skeleton/"
    write_helper_stubs "$s/.skeleton"
    printf 'name: a\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$s/.skeleton/templates/wf/a.yml"
    printf '%s\n' "$PH_JSON" > "$s/.skeleton/project.json"
    printf '{"skeleton": "settings"}\n' > "$s/.claude/settings.json"
    printf '{"permissions": {"ask": ["Bash(terraform apply:*)"]}}\n' > "$s/.skeleton/required-settings.json"
    printf '# skeleton:begin\n# skeleton rules\n# skeleton:end\n' > "$s/.codex/rules/default.rules"
    printf 'seeded .skeleton/project.json\nrendered wf/a.yml\nmerged-settings .claude/settings.json\nmerged-codex .codex/rules/default.rules\n' \
        >> "$s/.skeleton/manifest"
    "$s/.skeleton/render" --template-dir "$s/.skeleton/templates" --config "$s/.skeleton/project.json" --output-dir "$s"
    commit_all "$s"
}

CHECK() { (cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); }
RERENDER() { (cd "$TMP/proj" && .skeleton/render --template-dir .skeleton/templates --config .skeleton/project.json --output-dir . >/dev/null 2>&1); }

# A locked path the skeleton reclassifies as merged, under another letter case,
# is a case-only rename like any other: refused with the git mv to run, though
# a merged file joins the writes only once a merge shows it is written.
make_skeleton; make_project
mkdir -p "$TMP/skel/.claude" && printf '{"required": 1}\n' > "$TMP/skel/.claude/Settings.json"
printf 'owned .claude/Settings.json\n' >> "$TMP/skel/.skeleton/manifest" && commit_all "$TMP/skel"
SYNC "$TMP/proj"; commit_all "$TMP/proj"
git -C "$TMP/skel" mv .claude/Settings.json .claude/tmp-name && git -C "$TMP/skel" mv .claude/tmp-name .claude/settings.json
write_helper_stubs "$TMP/skel/.skeleton" && printf '{"permissions": {"ask": ["Bash(terraform apply:*)"]}}\n' > "$TMP/skel/.skeleton/required-settings.json"
sed -i.bak 's|^owned .claude/Settings.json$|merged-settings .claude/settings.json|' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"
commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a locked path renamed by case into a merged kind is refused with the git mv to run" \
    '[ $rc -ne 0 ] && grep -q " mv -f -- .*.claude/Settings.json.*.claude/settings.json" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
git -C "$TMP/proj" mv -f .claude/Settings.json .claude/settings.json && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "after that git mv, the merged file syncs" '[ $rc -eq 0 ] && git -C "$TMP/proj" ls-files .claude | grep -qx .claude/settings.json'

make_gen_skeleton; make_project; : > "$STUB_LOG"
SYNC "$TMP/proj"; rc=$?
check "a rendered output is written on a first sync" \
    '[ $rc -eq 0 ] && grep -qx "name: a" "$TMP/proj/wf/a.yml" && ! grep -q "make " "$TMP/proj/wf/a.yml"'
check "and project.json is seeded from the skeleton" 'cmp -s "$TMP/skel/.skeleton/project.json" "$TMP/proj/.skeleton/project.json"'
check "the lock records the rendered output" 'grep -q " wf/a.yml$" "$TMP/proj/.skeleton/lock"'
check "an absent settings file is created through the merge helper" \
    'grep -q skeleton "$TMP/proj/.claude/settings.json" && grep -q "\"required\"" "$TMP/proj/.claude/settings.json"'
check "the settings helper got the skeleton's required settings and the project's file" \
    'grep -q "^settings-merge .*/\.skeleton/required-settings\.json .*/\.claude/settings\.json$" "$STUB_LOG"'
check "absent Codex rules are seeded with the skeleton's" 'cmp -s "$TMP/skel/.codex/rules/default.rules" "$TMP/proj/.codex/rules/default.rules"'
check "the skeleton's rules are kept for --check, locked" \
    'cmp -s "$TMP/skel/.codex/rules/default.rules" "$TMP/proj/.skeleton/upstream/.codex/rules/default.rules" && grep -q " .skeleton/upstream/.codex/rules/default.rules$" "$TMP/proj/.skeleton/lock"'
check "no staging directory is left behind" '[ -z "$(ls -A "$TMP/proj" | grep skeleton-sync)" ]'
: > "$STUB_LOG"; CHECK; rc=$?
check "--check is green right after a sync with generated files" '[ $rc -eq 0 ]'
check "--check runs both helpers' check modes" \
    'grep -q "^settings-merge --check .skeleton/required-settings.json .claude/settings.json$" "$STUB_LOG" && grep -q "^codex-block --check .skeleton/upstream/.codex/rules/default.rules .codex/rules/default.rules$" "$STUB_LOG"'
commit_all "$TMP/proj"

# The project fills project.json in: the committed output is now stale, and
# --check says to re-render — never to edit the file.
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
CHECK; rc=$?
check "--check fails when project.json no longer renders the committed output" \
    '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && grep -q "make skeleton-render" "$TMP/out" && grep -q "project.json" "$TMP/out"'
check "and does not call it an upstream edit" '! grep -q "move the change upstream" "$TMP/out"'
# Re-rendering in place, as make skeleton-render does, is the allowed path:
# the lock's stamp of the old output must not turn it red.
RERENDER; CHECK; rc=$?
check "--check passes after a re-render, before any new sync" '[ $rc -eq 0 ]'
git -C "$TMP/proj" checkout -q -- wf/a.yml
SYNC "$TMP/proj"; rc=$?
check "a sync regenerates the rendered output from the project's config" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml"'
commit_all "$TMP/proj"
printf 'name: a v2\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a template change upstream is regenerated, keeping the project's values" \
    '[ $rc -eq 0 ] && grep -q "name: a v2" "$TMP/proj/wf/a.yml" && grep -q "make deps" "$TMP/proj/wf/a.yml"'
commit_all "$TMP/proj"

# A hand edit of a rendered file is drift, named with the way out.
printf '# local\n' >> "$TMP/proj/wf/a.yml"
CHECK; rc=$?
check "--check fails on a hand edit of a rendered file" '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && grep -q "make skeleton-render" "$TMP/out"'
RERENDER; CHECK; rc=$?
check "and passes once it is re-rendered" '[ $rc -eq 0 ]'

# The mode of a rendered file is the lock's, judged apart from its content:
# the renderer compares bytes only, so an x bit gained with identical bytes is
# drift --check must name, and a sync puts back rather than records.
chmod +x "$TMP/proj/wf/a.yml"
CHECK; rc=$?
check "--check fails on a rendered file whose mode changed, bytes identical" \
    '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && grep -q "executable" "$TMP/out"'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a sync restores the rendered file's mode" '[ $rc -eq 0 ] && [ ! -x "$TMP/proj/wf/a.yml" ]'
check "and the lock records the rendered mode, not the altered one" 'grep -q ":- wf/a.yml$" "$TMP/proj/.skeleton/lock"'
CHECK; rc=$?
check "and --check is green again" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# --check on the merged files: the helpers' verdict, file named.
printf '{"project": "only"}\n' > "$TMP/proj/.claude/settings.json"
CHECK; rc=$?
check "--check fails when the settings lack what the skeleton requires" '[ $rc -ne 0 ] && grep -q ".claude/settings.json" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .claude/settings.json
sed -i.bak 's/# skeleton rules/# edited in the block/' "$TMP/proj/.codex/rules/default.rules" && rm "$TMP/proj/.codex/rules/default.rules.bak"
CHECK; rc=$?
check "--check fails when the Codex block was edited here" '[ $rc -ne 0 ] && grep -q "default.rules" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .codex/rules/default.rules
{ printf '# a project rule\n'; cat "$TMP/proj/.codex/rules/default.rules"; } > "$TMP/rules" && cat "$TMP/rules" > "$TMP/proj/.codex/rules/default.rules"
printf '{"project": "own", "required": 1}\n' > "$TMP/proj/.claude/settings.json"
CHECK; rc=$?
check "--check stays green on the project's own settings and rules" '[ $rc -eq 0 ]'
git -C "$TMP/proj" checkout -q -- .
printf 'x' >> "$TMP/proj/.skeleton/upstream/.codex/rules/default.rules"
CHECK; rc=$?
check "--check fails on an edited upstream copy" '[ $rc -ne 0 ] && grep -q "upstream/.codex/rules/default.rules" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .

# A project.json that is not valid schema v3: refused, naming it, nothing written.
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '{"version": 4}\n' > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an invalid project.json is refused, naming it" '[ $rc -ne 0 ] && grep -q ".skeleton/project.json" "$TMP/out" && grep -q "version" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ]'
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a valid one goes through" '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml"'

# A helper refusing the project's file refuses the sync, before any write.
make_project
mkdir -p "$TMP/proj/.claude" && printf '{"BROKEN": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a settings helper error refuses the sync" '[ $rc -ne 0 ] && grep -q "settings" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ]'
printf '{"own": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the project's own settings are merged, not replaced" \
    '[ $rc -eq 0 ] && grep -q own "$TMP/proj/.claude/settings.json" && grep -q required "$TMP/proj/.claude/settings.json"'
# A retired entry the merge removes is named in the sync's output, never silent.
make_project
mkdir -p "$TMP/proj/.claude" && printf '{"own": "Bash(terraform init:*)", "required": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a retired entry is removed and the sync output names it" \
    '[ $rc -eq 0 ] && ! grep -q "terraform init" "$TMP/proj/.claude/settings.json" && grep -q "removed retired permissions.allow entry Bash(terraform init:\*)" "$TMP/out"'
make_project
mkdir -p "$TMP/proj/.claude" && printf '{"own": 1, "required": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project holding no retired entry prints no removal line" '[ $rc -eq 0 ] && ! grep -q "removed retired" "$TMP/out"'
# A check that stays 1 after the merge (the project disables every hook, and a
# merge never changes the project's own keys): the merge is written, the sync
# succeeds, and --check is what reports it.
make_project
mkdir -p "$TMP/proj/.claude" && printf '{"disableAllHooks": true}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "settings still failing the check after a merge do not fail the sync" \
    '[ $rc -eq 0 ] && grep -q disableAllHooks "$TMP/proj/.claude/settings.json" && grep -q required "$TMP/proj/.claude/settings.json"'
CHECK; rc=$?
check "and --check reports them" '[ $rc -ne 0 ] && grep -q ".claude/settings.json" "$TMP/out"'
# The check mode refusing the file (exit 2) refuses the sync, naming it.
make_project
mkdir -p "$TMP/proj/.claude" && printf '{"NULLMATCHER": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a settings check refusal refuses the sync, naming the file" \
    '[ $rc -ne 0 ] && grep -q ".claude/settings.json" "$TMP/out" && grep -q "matcher is null" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# Present Codex rules go through the helper, its report shown; its refusal
# refuses the sync, naming the file.
make_project
mkdir -p "$TMP/proj/.codex/rules" && printf '# ours\nDENYRULE\n' > "$TMP/proj/.codex/rules/default.rules" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a Codex helper refusal refuses the sync, naming the file" \
    '[ $rc -ne 0 ] && grep -q "default.rules" "$TMP/out" && grep -q "deny rule" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
printf '# ours\n' > "$TMP/proj/.codex/rules/default.rules" && commit_all "$TMP/proj"
: > "$STUB_LOG"; SYNC "$TMP/proj"; rc=$?
check "present Codex rules get the block, the project's own rules kept" \
    '[ $rc -eq 0 ] && grep -q "^# ours$" "$TMP/proj/.codex/rules/default.rules" && grep -q "^# skeleton rules$" "$TMP/proj/.codex/rules/default.rules"'
check "the Codex helper got the skeleton's rules and the project's" 'grep -q "^codex-block .*/\.codex/rules/default\.rules .*/\.codex/rules/default\.rules$" "$STUB_LOG"'
check "and what it moved is shown" 'grep -q "moved into the block: stub line" "$TMP/out"'

# A file already holding every required entry is left byte for byte: a merge
# would normalise its formatting for nothing.
make_project
mkdir -p "$TMP/proj/.claude" && printf '{ "own":1,   "required": 1 }\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "complete settings are not rewritten" '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain -- .claude/settings.json)" ]'

# A merged file kept as a symlink is refused whether or not the sync would
# write it: `--check` refuses the same path (it would judge a file outside the
# repository), so a sync that passed it would leave make harness red.
make_project
mkdir -p "$TMP/elsewhere" && printf '{"own": 1, "required": 1}\n' > "$TMP/elsewhere/settings.json"
mkdir -p "$TMP/proj/.claude" && ln -s ../../elsewhere/settings.json "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlinked settings file missing nothing is refused too, the target untouched" \
    '[ $rc -ne 0 ] && grep -q symlink "$TMP/out" && [ -L "$TMP/proj/.claude/settings.json" ] && [ "$(cat "$TMP/elsewhere/settings.json")" = "{\"own\": 1, \"required\": 1}" ]'
make_project
printf '{"own": 1}\n' > "$TMP/elsewhere/settings.json"
mkdir -p "$TMP/proj/.claude" && ln -s ../../elsewhere/settings.json "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlinked settings file the merge must write is refused, the target untouched" \
    '[ $rc -ne 0 ] && grep -q ".claude/settings.json" "$TMP/out" && grep -q symlink "$TMP/out" && [ "$(cat "$TMP/elsewhere/settings.json")" = "{\"own\": 1}" ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
make_project
rm -rf "$TMP/elsewhere-codex" && mkdir -p "$TMP/elsewhere-codex/rules" && cp "$TMP/skel/.codex/rules/default.rules" "$TMP/elsewhere-codex/rules/"
ln -s ../elsewhere-codex "$TMP/proj/.codex" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "Codex rules under a symlinked directory, block current, are refused too, untouched" \
    '[ $rc -ne 0 ] && grep -q symlink "$TMP/out" && cmp -s "$TMP/skel/.codex/rules/default.rules" "$TMP/elsewhere-codex/rules/default.rules"'
make_project
printf '# ours\n' > "$TMP/elsewhere-codex/rules/default.rules"
ln -s ../elsewhere-codex "$TMP/proj/.codex" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "Codex rules under a symlinked directory the helper must rewrite are refused, untouched" \
    '[ $rc -ne 0 ] && grep -q ".codex/rules/default.rules" "$TMP/out" && grep -q symlink "$TMP/out" && [ "$(cat "$TMP/elsewhere-codex/rules/default.rules")" = "# ours" ]'

# --check never follows a symlink above a merged file: what it would judge is
# not the repository's file.
make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
rm -rf "$TMP/elsewhere-claude" && cp -R "$TMP/proj/.claude" "$TMP/elsewhere-claude"
rm -rf "$TMP/proj/.claude" && ln -s ../elsewhere-claude "$TMP/proj/.claude"
CHECK; rc=$?
check "--check refuses settings reached through a symlinked directory" \
    '[ $rc -ne 0 ] && grep -q ".claude/settings.json" "$TMP/out" && grep -q symlink "$TMP/out"'
rm "$TMP/proj/.claude" && git -C "$TMP/proj" checkout -q -- .claude
rm -rf "$TMP/elsewhere-codex" && cp -R "$TMP/proj/.codex" "$TMP/elsewhere-codex"
rm -rf "$TMP/proj/.codex" && ln -s ../elsewhere-codex "$TMP/proj/.codex"
CHECK; rc=$?
check "--check refuses Codex rules reached through a symlinked directory" \
    '[ $rc -ne 0 ] && grep -q ".codex/rules/default.rules" "$TMP/out" && grep -q symlink "$TMP/out"'
rm "$TMP/proj/.codex" && git -C "$TMP/proj" checkout -q -- .codex
CHECK; rc=$?
check "and --check is green on the real directories" '[ $rc -eq 0 ]'

# The migration guard: a hand-kept workflow about to become rendered, in a
# project with no filled project.json, is refused before anything is written.
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/wf" && printf 'name: a\nsteps: our own toolchain\n' > "$TMP/proj/wf/a.yml" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a hand-kept file becoming rendered is refused without project.json" \
    '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && grep -q ".skeleton/render" "$TMP/out" && grep -q -- "--adopt-rendered" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "our own" "$TMP/proj/wf/a.yml"'
check "and a full skeleton checkout calls it edited here" 'grep -q "was edited here" "$TMP/out"'
# From a shallow skeleton checkout the history scan could not see every commit:
# the refusal says so rather than calling the file edited here.
rm -rf "$TMP/shallow" && git clone -q --depth 1 "file://$TMP/skel" "$TMP/shallow" 2>/dev/null
"$TMP/shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "from a shallow skeleton checkout the refusal says the history scan was incomplete" \
    '[ $rc -ne 0 ] && grep -q "shallow" "$TMP/out" && grep -q -- "--adopt-rendered" "$TMP/out" && ! grep -q "was edited here" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
check "and it still warns that adopting would drop the file's toolchain steps it carries" \
    'grep -q "toolchain steps it carries" "$TMP/out"'
rm -rf "$TMP/shallow"
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$PH_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a placeholder project.json is refused too" '[ $rc -ne 0 ] && grep -q "our own" "$TMP/proj/wf/a.yml"'
# The flag is the consent, whatever the project's own project.json holds: a
# project that installs nothing has a placeholder by right.
git -C "$TMP/proj" branch -q nothing-installed
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--adopt-rendered with a project.json that installs nothing regenerates it" \
    '[ $rc -eq 0 ] && grep -qx "name: a" "$TMP/proj/wf/a.yml" && ! grep -q "make " "$TMP/proj/wf/a.yml"'
git -C "$TMP/proj" reset -q --hard nothing-installed && git -C "$TMP/proj" clean -qfd
printf '%s\n' "$GATE_ONLY_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project.json filling only the gate profile counts as filled in the refusal" \
    '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && ! grep -q "absent or" "$TMP/out" && grep -q "our own" "$TMP/proj/wf/a.yml"'
git -C "$TMP/proj" branch -q gate-only
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--adopt-rendered with a gate-only project.json regenerates it" \
    '[ $rc -eq 0 ] && grep -q "make fx" "$TMP/proj/wf/a.yml"'
git -C "$TMP/proj" reset -q --hard gate-only && git -C "$TMP/proj" clean -qfd
# Without a project.json of the project's own, the flag has nothing to consent to.
git -C "$TMP/proj" rm -q .skeleton/project.json && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--adopt-rendered without the project's own project.json is refused" \
    '[ $rc -ne 0 ] && grep -q "project.json" "$TMP/out" && grep -q "our own" "$TMP/proj/wf/a.yml" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
mkdir -p "$TMP/proj/.skeleton"
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
# A filled project.json is not consent: whether it carries what the hand-kept
# file held is the human's to say, with the flag.
SYNC "$TMP/proj"; rc=$?
check "a filled project.json without --adopt-rendered is refused too" \
    '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && grep -q -- "--adopt-rendered" "$TMP/out"'
check "and the hand-kept file and the tree are untouched" \
    '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "our own" "$TMP/proj/wf/a.yml"'
check "and the refusal does not call project.json absent" '! grep -q "absent or a placeholder" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--adopt-rendered with a filled project.json regenerates it" '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml"'
check "and it names the file it adopted" \
    'grep -qxF "sync: wf/a.yml: hand-kept, replaced by what .skeleton/project.json renders" "$TMP/out"'
# A rendered file the lock knows is regenerated without the flag, hand edit and all.
commit_all "$TMP/proj"
printf '# local\n' >> "$TMP/proj/wf/a.yml" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a locked rendered file is regenerated without the flag" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml" && ! grep -q "# local" "$TMP/proj/wf/a.yml"'
# …and so is one still holding the skeleton's bytes, with a filled project.json.
make_project
mkdir -p "$TMP/proj/wf" "$TMP/proj/.skeleton" && cp "$TMP/skel/wf/a.yml" "$TMP/proj/wf/a.yml"
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "skeleton bytes are regenerated from a filled project.json without the flag" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml"'
# Allowed without project.json: the file is still the skeleton's own bytes.
make_project
mkdir -p "$TMP/proj/wf" && cp "$TMP/skel/wf/a.yml" "$TMP/proj/wf/a.yml" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a file still holding the skeleton's bytes is not refused" '[ $rc -eq 0 ]'
# A template copy carries no lock, and its workflow may hold the bytes of any
# skeleton commit before the one being synced: still the skeleton's, so it is
# regenerated without the flag. One edited byte, and it is the project's.
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/wf" && cp "$TMP/skel/wf/a.yml" "$TMP/proj/wf/a.yml" && commit_all "$TMP/proj"
printf 'name: a later\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"
"$TMP/skel/.skeleton/render" --template-dir "$TMP/skel/.skeleton/templates" --config "$TMP/skel/.skeleton/project.json" --output-dir "$TMP/skel"
commit_all "$TMP/skel"
printf 'name: a latest\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"
"$TMP/skel/.skeleton/render" --template-dir "$TMP/skel/.skeleton/templates" --config "$TMP/skel/.skeleton/project.json" --output-dir "$TMP/skel"
commit_all "$TMP/skel"
git -C "$TMP/proj" branch -q pristine
SYNC "$TMP/proj"; rc=$?
check "a lockless file holding an older skeleton commit's bytes is regenerated without the flag" \
    '[ $rc -eq 0 ] && grep -q "name: a latest" "$TMP/proj/wf/a.yml"'
git -C "$TMP/proj" reset -q --hard pristine && git -C "$TMP/proj" clean -qfd
printf '# ours\n' >> "$TMP/proj/wf/a.yml" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a lockless file matching no skeleton commit is still refused" \
    '[ $rc -ne 0 ] && grep -q "wf/a.yml" "$TMP/out" && grep -q "# ours" "$TMP/proj/wf/a.yml"'
check "and the refusal does not claim the file is a toolchain it would drop" '! grep -q "would drop this project" "$TMP/out"'
# …or the bytes of the skeleton commit the project last synced from, when the
# file was seeded then and the skeleton has moved on since.
make_skeleton; make_project
mkdir -p "$TMP/skel/wf" && printf 'seeded v1\n' > "$TMP/skel/wf/a.yml"
printf 'seeded wf/a.yml\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; commit_all "$TMP/proj"
s=$TMP/skel
sed -i.bak '/^seeded wf\/a.yml$/d' "$s/.skeleton/manifest" && rm "$s/.skeleton/manifest.bak"
mkdir -p "$s/.skeleton/templates/wf" "$s/.claude" "$s/.codex/rules"
cp "$ROOT"/.skeleton/render "$ROOT"/.skeleton/render_*.py "$s/.skeleton/"; write_helper_stubs "$s/.skeleton"
printf '{"permissions": {"ask": ["Bash(terraform apply:*)"]}}\n' > "$s/.skeleton/required-settings.json"
printf 'name: a\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$s/.skeleton/templates/wf/a.yml"
printf '%s\n' "$PH_JSON" > "$s/.skeleton/project.json"
printf 'seeded .skeleton/project.json\nrendered wf/a.yml\n' >> "$s/.skeleton/manifest"
"$s/.skeleton/render" --template-dir "$s/.skeleton/templates" --config "$s/.skeleton/project.json" --output-dir "$s"
commit_all "$s"
SYNC "$TMP/proj"; rc=$?
check "a file holding the last synced skeleton's seeded bytes is regenerated" '[ $rc -eq 0 ] && grep -qx "name: a" "$TMP/proj/wf/a.yml" && ! grep -q "make " "$TMP/proj/wf/a.yml"'

# Manifest consistency: a rendered output with no seeded project.json would be
# rendered from a config the project never gets.
make_gen_skeleton; make_project
sed -i.bak '/^seeded .skeleton\/project.json$/d' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "rendered outputs without a seeded project.json are refused" '[ $rc -ne 0 ] && grep -q "project.json" "$TMP/out"'
make_gen_skeleton; printf 'rendered wf/none.yml\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a rendered output with no template is refused" '[ $rc -ne 0 ] && grep -q "wf/none.yml" "$TMP/out"'

# --- project.json schema v1 and v2 are migrated to v3, as a generated write --------
# The lane's keys go, the rest is the project's. The migration is the
# renderer's (`render migrate`), generated before any write and staged like the
# other generated files.
V1_LANE='{"version": 1, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}], "implementer": [{"run": ["x"]}], "opencode": [], "referee": []}}, "command_permissions": {"test": ["make test"]}}'
make_gen_skeleton; make_project
printf '%s\n' "$FILLED_JSON" > "$TMP/v3-equivalent.json"
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$V1_LANE" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v1 project.json with the lane's keys is migrated by a sync" \
    '[ $rc -eq 0 ] && grep -q "\"version\": 3" "$TMP/proj/.skeleton/project.json" && ! grep -q "command_permissions\|implementer\|opencode\|referee" "$TMP/proj/.skeleton/project.json"'
check "git status shows the rewritten file as modified" \
    'git -C "$TMP/proj" status --short | grep -q "^ M .skeleton/project.json$"'
check "the report names the rewrite and each of the four removed keys" \
    'grep -q "sync: .skeleton/project.json: schema v1 rewritten to v3" "$TMP/out" && grep -q "removed command_permissions" "$TMP/out" && grep -q "removed toolchain.profiles.implementer" "$TMP/out" && grep -q "removed toolchain.profiles.opencode" "$TMP/out" && grep -q "removed toolchain.profiles.referee" "$TMP/out"'
rm -rf "$TMP/eq-out"; mkdir -p "$TMP/eq-out"
"$TMP/skel/.skeleton/render" --template-dir "$TMP/skel/.skeleton/templates" --config "$TMP/v3-equivalent.json" --output-dir "$TMP/eq-out"
check "the rendered output is what the v3 equivalent renders" 'cmp -s "$TMP/eq-out/wf/a.yml" "$TMP/proj/wf/a.yml"'
CHECK; rc=$?
check "--check is green after the migration" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a second sync prints no migration line and changes nothing" \
    '[ $rc -eq 0 ] && ! grep -q "schema v1 rewritten" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
printf '%s\n' "$V1_LANE" > "$TMP/proj/.skeleton/project.json"
CHECK; rc=$?
check "a v1 file restored by hand makes --check fail, naming project.json" \
    '[ $rc -ne 0 ] && grep -q "project.json" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .skeleton/project.json

make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' '{"version": 1, "toolchain": {"profiles": {"base": []}}, "extra": 1}' > "$TMP/proj/.skeleton/project.json"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v1 file with an unknown top-level key is refused, naming it" \
    '[ $rc -ne 0 ] && grep -q "not valid schema v1, v2 or v3" "$TMP/out" && grep -q "extra" "$TMP/out"'
check "and nothing was written, the file untouched" \
    '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ] && grep -q "\"version\": 1" "$TMP/proj/.skeleton/project.json"'

# A v2 file becomes v3 whole: only the version changes, and the report says so.
V2_FILLED='{"version": 2, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}}'
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$V2_FILLED" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v2 project.json is migrated to v3 by a sync, base and gate untouched" \
    '[ $rc -eq 0 ] && grep -q "\"version\": 3" "$TMP/proj/.skeleton/project.json" && grep -q "make deps" "$TMP/proj/.skeleton/project.json" && ! grep -q "\"version\": 2" "$TMP/proj/.skeleton/project.json"'
check "the report says v2 was rewritten to v3, only the version changed, and names the new optional keys" \
    'grep -q "sync: .skeleton/project.json: schema v2 rewritten to v3 — only the version changed" "$TMP/out" && grep -q "runs_on and shards" "$TMP/out" && ! grep -q "removed " "$TMP/out"'
check "the rendered output is what the v3 equivalent renders" 'cmp -s "$TMP/eq-out/wf/a.yml" "$TMP/proj/wf/a.yml"'
CHECK; rc=$?
check "--check is green after the v2 migration" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a second sync prints no migration line and changes nothing" \
    '[ $rc -eq 0 ] && ! grep -q "schema v. rewritten" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# A v3 file with shards and a runner is the project's: never rewritten, byte for byte.
V3_SHARDED='{"version": 3, "runs_on": "ubuntu-24.04", "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}, "shards": [{"name": "a", "targets": ["lint"]}]}'
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$V3_SHARDED" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v3 project.json holding runs_on and shards is synced untouched, with no migration line" \
    '[ $rc -eq 0 ] && ! grep -q "schema v. rewritten" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain -- .skeleton/project.json)" ] && grep -q "\"shards\"" "$TMP/proj/.skeleton/project.json"'
mkdir -p "$TMP/v3-out"; printf '%s\n' "$V3_SHARDED" > "$TMP/v3-sharded.json"
"$TMP/skel/.skeleton/render" --template-dir "$TMP/skel/.skeleton/templates" --config "$TMP/v3-sharded.json" --output-dir "$TMP/v3-out"
check "…and renders what that v3 file renders" 'cmp -s "$TMP/v3-out/wf/a.yml" "$TMP/proj/wf/a.yml"'
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' '{"version": 2, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["lint"]}]}' > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v2 file already holding shards is refused, naming the key, and nothing is written" \
    '[ $rc -ne 0 ] && grep -q "shards" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ]'
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["all"]}]}' > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v3 file with a shard naming all is refused, nothing written" \
    '[ $rc -ne 0 ] && grep -q "shards\[0\].targets\[0\]" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ]'

make_gen_skeleton; make_project
mkdir -p "$TMP/proj/wf" "$TMP/proj/.skeleton" && printf 'name: a\nsteps: our own toolchain\n' > "$TMP/proj/wf/a.yml"
printf '%s\n' "$V1_LANE" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--adopt-rendered with a v1 file migrates it, then adopts what the migrated file renders" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml" && grep -q "\"version\": 3" "$TMP/proj/.skeleton/project.json" && grep -q "schema v1 rewritten" "$TMP/out" && grep -qxF "sync: wf/a.yml: hand-kept, replaced by what .skeleton/project.json renders" "$TMP/out"'

make_gen_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "an absent project.json is seeded as v3, with no migration line" \
    '[ $rc -eq 0 ] && grep -q "\"version\": 3" "$TMP/proj/.skeleton/project.json" && ! grep -q "schema v. rewritten" "$TMP/out"'
commit_all "$TMP/proj"
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && RERENDER && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v3 project syncs with no project.json line and no change to it" \
    '[ $rc -eq 0 ] && ! grep -q "schema v. rewritten" "$TMP/out" && ! grep -q "project.json" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain -- .skeleton/project.json)" ]'

make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" "$TMP/elsewhere-pj" && printf '%s\n' "$V1_LANE" > "$TMP/elsewhere-pj/project.json"
ln -s ../../elsewhere-pj/project.json "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlinked v1 project.json is refused before the migration writes, the target untouched" \
    '[ $rc -ne 0 ] && grep -q symlink "$TMP/out" && grep -q "\"version\": 1" "$TMP/elsewhere-pj/project.json"'

# A move failing half-way: the moves already made are undone, nothing is left.
make_gen_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'echo hook v9\n' > "$TMP/skel/tools/hook.sh"
printf 'name: a v9\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"; commit_all "$TMP/skel"
FAILMV=$TMP/failmv; mkdir -p "$FAILMV"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in */new/wf/a.yml) exit 1 ;; esac; done\nexec /bin/mv "$@"\n' > "$FAILMV/mv" && chmod +x "$FAILMV/mv"
PATH=$FAILMV:$PATH "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a failed move refuses the sync and says it rolled back" '[ $rc -ne 0 ] && grep -qi "rolled back" "$TMP/out"'
check "and the files moved before it are restored" \
    '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "hook v1" "$TMP/proj/tools/hook.sh"'
check "and no staging directory is left behind" '[ -z "$(ls -A "$TMP/proj" | grep skeleton-sync)" ]'
SYNC "$TMP/proj"; rc=$?
check "the same sync goes through once moves work" '[ $rc -eq 0 ] && grep -q "hook v9" "$TMP/proj/tools/hook.sh" && grep -q "a v9" "$TMP/proj/wf/a.yml"'

# A restore that fails during the rollback leaves a half-written tree: the sync
# says how to revert rather than "nothing was written", and keeps the files it
# set aside, since they may be the only copy.
make_gen_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'echo hook v9\n' > "$TMP/skel/tools/hook.sh"
printf 'name: a v9\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"; commit_all "$TMP/skel"
FAILRST=$TMP/failrst; mkdir -p "$FAILRST"
printf '#!/bin/sh\n[ "$1" = -f ] && shift\ncase "$1" in */new/wf/a.yml|*/old/tools/hook.sh) exit 1 ;; esac\nexec /bin/mv -f "$@"\n' > "$FAILRST/mv" && chmod +x "$FAILRST/mv"
PATH=$FAILRST:$PATH "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a failed restore is reported with the git revert command" \
    '[ $rc -ne 0 ] && grep -q "checkout -- ." "$TMP/out" && ! grep -q "nothing was written" "$TMP/out"'
check "and the files set aside are kept for inspection" \
    'ls "$TMP"/proj/.skeleton-sync.*/old/tools/hook.sh >/dev/null 2>&1 && grep -q "hook v1" "$TMP"/proj/.skeleton-sync.*/old/tools/hook.sh'
rm -rf "$TMP"/proj/.skeleton-sync.*

# A failed move after a NEW file was placed: the rollback deletes the new file.
make_gen_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
mkdir -p "$TMP/skel/extra" && printf 'one\n' > "$TMP/skel/extra/one.txt" && printf 'two\n' > "$TMP/skel/extra/two.txt"
printf 'seeded extra/one.txt\nseeded extra/two.txt\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
FAILNEW=$TMP/failnew; mkdir -p "$FAILNEW"
printf '#!/bin/sh\nfor a in "$@"; do case "$a" in */new/extra/two.txt) exit 1 ;; esac; done\nexec /bin/mv "$@"\n' > "$FAILNEW/mv" && chmod +x "$FAILNEW/mv"
PATH=$FAILNEW:$PATH "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a failed move after a new file was placed rolls back" '[ $rc -ne 0 ] && grep -qi "rolled back" "$TMP/out"'
check "and the new file is removed again" '[ ! -e "$TMP/proj/extra/one.txt" ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
SYNC "$TMP/proj"; rc=$?
check "and the same sync seeds both once moves work" '[ $rc -eq 0 ] && [ -f "$TMP/proj/extra/one.txt" ] && [ -f "$TMP/proj/extra/two.txt" ]'

# Overlapping manifest patterns name one path twice: it is staged and moved
# once, so a later failure restores it and a normal update writes it.
make_gen_skeleton
printf 'owned tools/hook.sh\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
make_project
SYNC "$TMP/proj"; rc=$?
check "a path two owned patterns match is synced" '[ $rc -eq 0 ] && grep -q "hook v1" "$TMP/proj/tools/hook.sh"'
check "and locked once" '[ "$(grep -c " tools/hook.sh$" "$TMP/proj/.skeleton/lock")" -eq 1 ]'
commit_all "$TMP/proj"
printf 'echo hook v9\n' > "$TMP/skel/tools/hook.sh"
printf 'name: a v9\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"; commit_all "$TMP/skel"
PATH=$FAILMV:$PATH "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a later failed move restores a path two patterns match" \
    '[ $rc -ne 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "hook v1" "$TMP/proj/tools/hook.sh"'
SYNC "$TMP/proj"; rc=$?
check "and a normal update writes it" '[ $rc -eq 0 ] && grep -q "hook v9" "$TMP/proj/tools/hook.sh"'

# --- modules: .skeleton/features, withheld files, the composed block --------
# The catalogue's CLI, agents-block and settings-merge are other lots'; these
# are stubs keeping their seams (docs/sync.md § Modules) and logging each call.
# The sync must code against those seams only, so a stub is all it may need.
write_module_stubs() {  # <skeleton .skeleton dir>
    cat > "$1/features" <<'EOF'
import fnmatch, json, os, sys
args = sys.argv[1:]
cmd = args.pop(0)
opts, rest = {}, []
while args:
    a = args.pop(0)
    if a.startswith("--") and a != "--":
        opts[a] = args.pop(0) if a not in ("--",) else None
    else:
        rest.append(a)
with open(os.environ.get("STUB_LOG", os.devnull), "a") as log:
    log.write("features " + cmd + " " + " ".join(f"{k} {v}" for k, v in opts.items()) + "\n")
here = os.path.dirname(os.path.abspath(sys.argv[0]))
cat = json.load(open(opts.get("--catalogue", os.path.join(here, "catalogue.json"))))["modules"]
cfg = json.load(open(opts.get("--config", ".skeleton/project.json")))
feats = cfg.get("features")
slugs = sorted(cat)
def on(s):
    return feats is None or feats.get(s, {}).get("on", False)
def check():
    if feats is not None and sorted(feats) != slugs:
        sys.exit("features: all modules or none (partial keys)")
    for s in slugs:
        for r in cat[s].get("requires", []):
            if on(s) and not on(r):
                sys.exit(f"« {s} » nécessite « {r} », désactivé : activez {r} ou désactivez {s}.")
if cmd == "check":
    check()
elif cmd == "selected":
    check()
    print(" ".join(["core"] + [s for s in slugs if on(s)]))
elif cmd == "pending":
    for s in slugs:
        if feats is None or s not in feats:
            print(s + "\tnew")
elif cmd == "questions":
    for s in slugs:
        if feats is None or s not in feats:
            print(f"Question: {s} ?")
elif cmd == "apply":
    ans = json.load(open(opts["--answers"]))
    if sorted(ans) != slugs or not all(isinstance(v, bool) for v in ans.values()):
        sys.exit("features: the answers file must hold every module, true or false")
    cfg["features"] = {s: {"on": ans[s], "rev": 1} for s in slugs}
    with open(opts["--config"], "w") as out:  # in place, as the real apply writes
        out.write(json.dumps(cfg, indent=2) + "\n")
elif cmd == "withheld":
    for p in sys.stdin.read().splitlines():
        for s in slugs:
            if not on(s) and any(p.startswith(a) if a.endswith("/") else fnmatch.fnmatchcase(p, a) for a in cat[s].get("active", [])):
                print(p)
else:
    sys.exit("features: unknown subcommand " + cmd)
EOF
    cat > "$1/agents-block" <<'EOF'
#!/usr/bin/env python3
import os, re, sys
cmd, flag, on, path = sys.argv[1:5]
with open(os.environ.get("STUB_LOG", os.devnull), "a") as log:
    log.write(f"agents-block {cmd} {flag} {on}\n")
on = on.split()
lines = open(path).read().splitlines()
b = next(i for i, l in enumerate(lines) if l.startswith("<!-- skeleton:begin"))
e = next(i for i, l in enumerate(lines) if l.startswith("<!-- skeleton:end"))
part = lines[b:e + 1] if cmd == "compose" else lines[1:b]
keep = True
for l in part:
    m = re.match(r"<!-- module:(\S+) -->$", l)
    if m:
        keep = m.group(1) in on
        continue
    if l == "<!-- /module -->":
        keep = True
        continue
    t = re.match(r"(.*) <!-- module:(\S+) -->$", l)
    if t:
        if keep and t.group(2) in on:
            print(t.group(1))
        continue
    if keep:
        print(l)
EOF
    chmod +x "$1/agents-block"
    write_module_settings_stub "$1"
    printf '%s\n' '{"version": 1, "modules": {
  "codex":  {"requires": ["review"], "active": ["tools/codex/skill.md", "tools/config.json"], "files": ["tools/codex/"]},
  "review": {"requires": [], "active": ["tools/review.md"], "files": ["tools/review.md"]},
  "lots":   {"requires": [], "active": [], "files": []}}}' > "$1/catalogue.json"
}
# settings-merge with a codex module block (MODCODEX): required while codex is
# on, or when no --features says otherwise; removed, and said, once it is off.
write_module_settings_stub() {  # <dir>
    cat > "$1/settings-merge" <<'EOF'
#!/bin/bash
echo "settings-merge $*" >> "${STUB_LOG:-/dev/null}"
check=0 features=""
while [ $# -gt 2 ]; do
    case "$1" in --check) check=1; shift ;; --features) features=$2; shift 2 ;; --lift) shift 2 ;; *) break ;; esac
done
off=0; [ -n "$features" ] && case ",$features," in *,codex,*) ;; *) off=1 ;; esac
# --check exits 1 on anything to add or remove; a merge prints the result.
if [ "$check" = 1 ]; then
    grep -q '"required"' "$2" || { echo "missing: required"; exit 1; }
    [ "$off" = 1 ] && grep -q MODCODEX "$2" && { echo "off module entry: MODCODEX"; exit 1; }
    [ "$off" = 0 ] && ! grep -q MODCODEX "$2" && { echo "missing: MODCODEX"; exit 1; }
    exit 0
fi
if [ "$off" = 1 ]; then grep -v MODCODEX "$2"; else cat "$2"; fi | grep -v '^// merged'
grep -q '"required"' "$2" || echo '"required"'
if [ "$off" = 1 ]; then grep -q MODCODEX "$2" && echo "settings-merge: removed hooks entry MODCODEX of module codex, which is off" >&2
elif ! grep -q MODCODEX "$2"; then echo '"MODCODEX"'; fi
echo '// merged'
EOF
    chmod +x "$1/settings-merge"
}

# The plain skeleton plus a module's files, a seeded project.json, merged
# settings and a project-fields stub — no catalogue yet: the files a skeleton
# before modules ships too.
make_mod_base() {
    make_skeleton
    local s=$TMP/skel
    mkdir -p "$s/tools/codex" "$s/.claude" "$s/.github/scripts"
    printf 'codex skill v1\n' > "$s/tools/codex/skill.md"
    printf 'echo dormant\n' > "$s/tools/codex/dormant.sh"
    printf 'review agent\n' > "$s/tools/review.md"
    printf '{"version": 3, "toolchain": {"profiles": {"base": []}}}\n' > "$s/.skeleton/project.json"
    printf '{"skeleton": "settings", "required": 1}\n' > "$s/.claude/settings.json"
    printf '{"permissions": {}}\n' > "$s/.skeleton/required-settings.json"
    write_module_settings_stub "$s/.skeleton"
    cat > "$s/.github/scripts/project-fields" <<'EOF'
import os, sys
with open(os.environ.get("STUB_LOG", os.devnull), "a") as log:
    log.write("project-fields " + " ".join(sys.argv[1:]) + "\n")
EOF
    printf 'owned .github/\nseeded .skeleton/project.json\nmerged-settings .claude/settings.json\n' >> "$s/.skeleton/manifest"
    commit_all "$s"
}
# …then the catalogue, its CLI and the composition helper, and a block with a
# codex region.
add_modules() {
    write_module_stubs "$TMP/skel/.skeleton"
    commit_all "$TMP/skel"
}
add_codex_region() {
    printf '# AGENTS.md\n\n## Project\n\n<stack>\n- **Codex floor**: `<x>` <!-- module:codex -->\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- module:codex -->\ncodex rule\n<!-- /module -->\n<!-- skeleton:end -->\n' \
        > "$TMP/skel/AGENTS.md"
    commit_all "$TMP/skel"
}
make_mod_skeleton() { make_mod_base; add_modules; add_codex_region; }
answers() {  # <file> <codex> <review> <lots>
    printf '{"codex": %s, "review": %s, "lots": %s}\n' "$2" "$3" "$4" > "$1"
}
ALL_ON=$TMP/all-on.json CODEX_OFF=$TMP/codex-off.json BAD_DEPS=$TMP/bad-deps.json
answers "$ALL_ON" true true true; answers "$CODEX_OFF" false true true; answers "$BAD_DEPS" true false true
lock_has() { grep -q " $1$" "$TMP/proj/.skeleton/lock"; }

# Compatibility: a skeleton with no .skeleton/features is the sync of before.
make_mod_base; make_project; : > "$STUB_LOG"
SYNC "$TMP/proj"; rc=$?
check "without .skeleton/features a sync needs no answers and ships every file (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/codex/skill.md" ] && [ -f "$TMP/proj/tools/review.md" ]'
check "…writes no features entry to the lock" '! grep -q "features#skeleton" "$TMP/proj/.skeleton/lock"'
check "…asks settings-merge with no --features and project-fields with no --off" \
    'grep -q "^settings-merge " "$STUB_LOG" && ! grep -q -- "--features" "$STUB_LOG" && grep -q "^project-fields " "$STUB_LOG" && ! grep -q -- "--off" "$STUB_LOG"'
check "…and copies AGENTS.md byte for byte" 'cmp -s "$TMP/skel/AGENTS.md" "$TMP/proj/AGENTS.md"'
CHECK; rc=$?
check "…and --check is green" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "without .skeleton/features, --features-from is refused, nothing written" \
    '[ $rc -ne 0 ] && grep -q "no module catalogue" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
"$TMP/skel/.skeleton/sync" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "without .skeleton/features, --retire module-<slug> is refused" '[ $rc -ne 0 ] && grep -q "no module catalogue" "$TMP/out"'
cp -R "$TMP/proj" "$TMP/proj-before-modules"

# All on with the catalogue is the sync of before, apart from the lock entry
# and the answers recorded in project.json.
add_modules
make_project; : > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "all modules on through --features-from syncs" '[ $rc -eq 0 ]'
check "…naming no module's files as shipped unused (must remain allowed)" '! grep -q "is off:" "$TMP/out"'
lock_body() { grep -v -e '^#' -e '^source ' -e ' features#skeleton$' -e ' .skeleton/features$' -e ' .skeleton/catalogue.json$' -e ' .skeleton/agents-block$' "$1/.skeleton/lock"; }
check "all on: every file but the helpers, the lock and project.json equals the sync without the catalogue" \
    'diff -r -x .git -x lock -x project.json -x features -x catalogue.json -x agents-block "$TMP/proj-before-modules" "$TMP/proj" >/dev/null'
check "all on: the lock differs only by the features entry and the helpers' own stamps" \
    '[ "$(lock_body "$TMP/proj-before-modules")" = "$(lock_body "$TMP/proj")" ]'
want=$(printf '%s' "core codex lots review" | shasum -a 256 | cut -d" " -f1)
check "the lock stamps the selection as <sha256 of selected>:- features#skeleton" \
    'grep -qx "$want:- features#skeleton" "$TMP/proj/.skeleton/lock"'
check "the answers are merged into project.json through features apply" \
    'grep -q "^features apply .*--answers .*/all-on.json$" "$STUB_LOG" && python3 -c "import json,sys; f=json.load(open(sys.argv[1]))[\"features\"]; sys.exit(0 if f[\"codex\"][\"on\"] else 1)" "$TMP/proj/.skeleton/project.json"'
check "and the sync says so" 'grep -q "module answers in .* were recorded" "$TMP/out"'
check "settings-merge is asked with the on modules" 'grep -q "^settings-merge --check --features core,codex,lots,review " "$STUB_LOG"'
CHECK; rc=$?
check "--check is green right after a sync with modules" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a later sync with every answer stored needs no --features-from (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# Pending: a module with no answer refuses the sync, writing nothing.
make_project; : > "$STUB_LOG"
SYNC "$TMP/proj"; rc=$?
check "a module with no stored answer refuses the sync without --features-from" \
    '[ $rc -ne 0 ] && grep -q "have no answer" "$TMP/out" && grep -q "codex (new), lots (new), review (new)" "$TMP/out"'
check "the refusal prints the questions, as features questions --format text gives them" \
    'grep -q "^Question: codex ?$" "$TMP/out" && grep -q "^features questions --project .*--format text" "$STUB_LOG"'
check "and the answers file's shape: every module, true or false, no core" \
    'grep -qF "{\"codex\": true|false, \"lots\": true|false, \"review\": true|false}" "$TMP/out" && grep -q -- "--features-from" "$TMP/out" && ! grep -q "\"core\"" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/AGENTS.md" ]'
"$TMP/skel/.skeleton/sync" --features-from "$BAD_DEPS" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "answers features check refuses (a missing dependency) refuse the sync, nothing written" \
    '[ $rc -ne 0 ] && grep -q "nécessite" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# A module off from the first sync: its region composed out, its active file
# withheld, its dormant file shipped, a seeded file untouched.
add_codex_region
make_project; : > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a first sync with codex off goes through" '[ $rc -eq 0 ]'
check "its active file is withheld, never copied nor locked" '[ ! -e "$TMP/proj/tools/codex/skill.md" ] && ! lock_has tools/codex/skill.md'
check "its dormant file still ships (must remain allowed)" '[ -f "$TMP/proj/tools/codex/dormant.sh" ] && lock_has tools/codex/dormant.sh'
check "a seeded file the module names is seeded all the same (must remain allowed)" 'cmp -s "$TMP/skel/tools/config.json" "$TMP/proj/tools/config.json"'
check "the first sync writes the composed block: no codex region, no module marker" \
    'grep -q "rule v1" "$TMP/proj/AGENTS.md" && ! grep -q "codex rule" "$TMP/proj/AGENTS.md" && ! grep -q "<!-- /\{0,1\}module" "$TMP/proj/AGENTS.md"'
check "…with the title and the composed § Project template" \
    '[ "$(head -n1 "$TMP/proj/AGENTS.md")" = "# AGENTS.md" ] && grep -q "<stack>" "$TMP/proj/AGENTS.md" && ! grep -q "Codex floor" "$TMP/proj/AGENTS.md"'
check "agents-block is asked with the on modules" 'grep -q "^agents-block compose --features core lots review$" "$STUB_LOG"'
check "…and it says how many of the off module's files still ship, unused" \
    'grep -q "^sync: module codex is off: 1 of its files still ship, unused" "$TMP/out"'
CHECK; rc=$?
check "--check is green with codex off" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# An AGENTS.md without markers gets the composed template and block appended.
make_project
printf '# AGENTS.md\n\nOur own rules.\n' > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an AGENTS.md without markers gets the composed § Project and block appended" \
    '[ $rc -eq 0 ] && grep -q "Our own rules." "$TMP/proj/AGENTS.md" && grep -q "rule v1" "$TMP/proj/AGENTS.md" && ! grep -q "codex rule\|module:" "$TMP/proj/AGENTS.md" && grep -q "<stack>" "$TMP/proj/AGENTS.md"'
check "…and, with no module markup outside the block, lists none (must remain allowed)" \
    '! grep -q "still carries the skeleton.s module markup" "$TMP/out"'

# A template copy: its AGENTS.md is the skeleton's source, § Project tagged.
# The sync composes the block, never writes § Project, and lists its markup.
make_project
printf '# AGENTS.md\n\n## Project\n\n- **Codex floor**: <x> <!-- module:codex -->\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- skeleton:end -->\n' \
    > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a template copy's tagged § Project line is listed after its sync, with the off modules" \
    '[ $rc -eq 0 ] && grep -q "still carries the skeleton.s module markup.*(off: codex)" "$TMP/out" && grep -q "^      5: - \*\*Codex floor\*\*: <x> <!-- module:codex -->$" "$TMP/out"'
check "…and § Project is left as it was" 'grep -q "^- \*\*Codex floor\*\*: <x> <!-- module:codex -->$" "$TMP/proj/AGENTS.md"'

# The AGENTS.md budgets, read from the docs-check the skeleton ships, are said at
# sync time: § Project over OUTSIDE_MAX is named, by --preview and by the sync.
mkdir -p "$TMP/skel/.claude/bin"
printf 'OUTSIDE_MAX=200 # stand-in\nROOT_MAX=100000\n' > "$TMP/skel/.claude/bin/docs-check" && commit_all "$TMP/skel"
make_project
{ printf '# AGENTS.md\n\n## Project\n\n'; head -c 300 /dev/zero | tr '\0' x; printf '\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n'; } \
    > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "--preview names a § Project over the outside budget, with the budget docs-check holds" \
    'grep -q "^  would fail docs-check: AGENTS.md holds [0-9]* bytes outside the skeleton block (§ Project and any tail), over the 200 " "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…and the sync writes all the same, then names it" \
    '[ $rc -eq 0 ] && grep -q "rule v1" "$TMP/proj/AGENTS.md" && grep -q "^sync: AGENTS.md holds [0-9]* bytes outside the skeleton block .*over the 200 docs-check allows" "$TMP/out"'
check "…and a whole file within ROOT_MAX draws no root line (must remain allowed)" '! grep -q "Codex reads of it" "$TMP/out"'
make_project
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a § Project within the budget draws no budget line (must remain allowed)" '! grep -q "bytes outside the skeleton block" "$TMP/out"'
# A signed docs_check derogation in the project's project.json raises the
# ceilings the sync measures against, through the reader the skeleton ships.
cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/skel/.skeleton/" && commit_all "$TMP/skel"
# derog_project <§ Project bytes> <docs_check json, or empty for no project.json>
derog_project() {
    make_project
    { printf '# AGENTS.md\n\n## Project\n\n'; head -c "$1" /dev/zero | tr '\0' x; printf '\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n'; } \
        > "$TMP/proj/AGENTS.md"
    if [ -n "$2" ]; then
        mkdir -p "$TMP/proj/.skeleton"
        printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "docs_check": %s}\n' "$2" > "$TMP/proj/.skeleton/project.json"
    fi
    commit_all "$TMP/proj"
}
dcj() { printf '{"root_max": %s, "outside_max": %s, "reason": "long project", "accepted_by": "Joyd", "accepted_on": "2026-10-26"}' "$1" "$2"; }
derog_project 300 "$(dcj 32768 8000)"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a derogated § Project over the default but under its raised ceiling draws no --preview budget line" \
    '! grep -q "bytes outside the skeleton block" "$TMP/out" && ! grep -q "docs_check" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…nor a line from the sync itself" '[ $rc -eq 0 ] && ! grep -q "bytes outside the skeleton block" "$TMP/out"'
derog_project 8100 "$(dcj 32768 8000)"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…while one over its own raised ceiling still draws one, naming the derogation" \
    'grep -q "^sync: AGENTS.md holds [0-9]* bytes outside the skeleton block .*over the 8000 its docs_check derogation allows" "$TMP/out"'
derog_project 300 "$(dcj 32768 100)"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a derogation that does not read is named, and the default budget holds under it" \
    'grep -qF "would fail docs-check: .skeleton/project.json'"'"'s docs_check derogation does not read" "$TMP/out" && grep -qF "docs_check.outside_max: 100 is outside" "$TMP/out" && grep -q "bytes outside the skeleton block .*over the 200 docs-check allows" "$TMP/out"'
derog_project 300 ''
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; grep -E 'bytes outside the skeleton block|AGENTS.md is [0-9]+ bytes|docs_check' "$TMP/out" > "$TMP/budget-nofile"
derog_project 300 x; printf '{"version": 3, "toolchain": {"profiles": {"base": []}}}\n' > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; grep -E 'bytes outside the skeleton block|AGENTS.md is [0-9]+ bytes|docs_check' "$TMP/out" > "$TMP/budget-noblock"
check "no derogation: a project.json without docs_check gives the budget lines no project.json does, byte for byte" \
    'cmp -s "$TMP/budget-nofile" "$TMP/budget-noblock" && grep -q "over the 200 docs-check allows" "$TMP/budget-noblock"'
printf 'OUTSIDE_MAX=200 # stand-in\nROOT_MAX=1000\n' > "$TMP/skel/.claude/bin/docs-check" && commit_all "$TMP/skel"
derog_project 5000 "$(dcj 32768 8000)"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a derogation raises the root ceiling too: a 5000-byte file under root_max 32768 draws no root line" '! grep -q "AGENTS.md is [0-9]* bytes" "$TMP/out"'
derog_project 33000 "$(dcj 32768 32768)"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…and a file over its raised root ceiling draws one, naming the derogation" \
    'grep -q "^sync: AGENTS.md is [0-9]* bytes, over the 32768 its docs_check derogation allows" "$TMP/out"'
derog_project 300 "$(dcj 65536 8000)"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a root_max past Codex's default project_doc_max_bytes draws docs-check's Codex line from --preview" \
    'grep -qF "would fail docs-check: the docs_check derogation raises ROOT_MAX to 65536, past the 32768 bytes Codex reads of AGENTS.md" "$TMP/out" && grep -qF "Raise project_doc_max_bytes in .codex/config.toml to at least 65536 too" "$TMP/out"'
derog_project 300 "$(dcj 65536 8000)"; mkdir -p "$TMP/proj/.codex"; printf 'project_doc_max_bytes = 65_536\n' > "$TMP/proj/.codex/config.toml"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…and none once project_doc_max_bytes reaches it (must remain allowed)" '! grep -q "Codex reads of AGENTS.md\|AGENTS.md is [0-9]* bytes" "$TMP/out"'
derog_project 2000 "$(dcj 65536 8000)"; mkdir -p "$TMP/proj/.codex"; printf 'project_doc_max_bytes = 500\n' > "$TMP/proj/.codex/config.toml"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a Codex cap under docs-check's default is the figure the root line gives for what Codex reads, never the default" \
    'grep -qF "past the 500 bytes Codex reads of AGENTS.md" "$TMP/out" && grep -q "AGENTS.md is [0-9]* bytes, over the 1000 docs-check allows (Codex reads only 500 of it)" "$TMP/out" && ! grep -q "over the 1000 Codex reads of it" "$TMP/out"'
derog_project 33000 "$(dcj 65536 32768)"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…while a cap above the default keeps the root line's wording (must remain allowed)" \
    'grep -q "AGENTS.md is [0-9]* bytes, over the 32768 Codex reads of it" "$TMP/out"'
derog_project 300 "$(dcj 65536 8000)"; mkdir -p "$TMP/proj/.codex"; printf 'project_doc_max_bytes = 0x10000\n' > "$TMP/proj/.codex/config.toml"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…and a project_doc_max_bytes the reader refuses is named, not read as a number" \
    'grep -qF "would fail docs-check: .codex/config.toml: " "$TMP/out" && grep -qF "docs-check cannot tell how many bytes Codex reads" "$TMP/out"'
# A skeleton with modules refuses a symlinked project.json before measuring
# anything; one without them reaches the budget lines, where a dangling link
# reads as docs-check reads it: a derogation that does not read.
derog_project 300 ''; mkdir -p "$TMP/proj/.skeleton"; ln -s nowhere.json "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a dangling symlink for project.json is refused by a skeleton with modules, never measured as no derogation" \
    '[ $rc -ne 0 ] && grep -qF "a symlink sits on its path" "$TMP/out"'
rm -rf "$TMP/skelnf"; cp -R "$TMP/skel" "$TMP/skelnf"
git_q "$TMP/skelnf" rm -q .skeleton/features && commit_all "$TMP/skelnf"
"$TMP/skelnf/.skeleton/sync" --preview "$TMP/proj" >"$TMP/out" 2>&1
check "…and draws the does-not-read line from one without modules, as docs-check fails on it" \
    'grep -qF "would fail docs-check: .skeleton/project.json'"'"'s docs_check derogation does not read" "$TMP/out"'
derog_project 300 "$(dcj 32768 8000)"
"$TMP/skelnf/.skeleton/sync" --preview "$TMP/proj" >"$TMP/out" 2>&1
check "…while a regular project.json there is read, drawing no line (must remain allowed)" \
    '! grep -q "docs_check\|bytes outside the skeleton block" "$TMP/out"'
rm -rf "$TMP/skelnf"
git -C "$TMP/skel" rm -q .skeleton/render .skeleton/render_*.py && commit_all "$TMP/skel"
git -C "$TMP/skel" rm -q .claude/bin/docs-check && commit_all "$TMP/skel"

# Turning codex off in a project that had it on.
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
printf '{"own": 1, "required": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
check "with codex on, its settings entry is merged and its region kept, markers stripped" \
    'grep -q MODCODEX "$TMP/proj/.claude/settings.json" && grep -q "codex rule" "$TMP/proj/AGENTS.md" && ! grep -q "module:" "$TMP/proj/AGENTS.md" && [ -f "$TMP/proj/tools/codex/skill.md" ]'
git -C "$TMP/proj" branch -q codex-on
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--preview without --retire writes nothing and says the real sync would refuse" \
    '[ $rc -ne 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "would refuse" "$TMP/out"'
check "…naming the locked active file and the --retire module-codex it needs, on one line" \
    'grep -q "^  needs --retire module-codex: tools/codex/skill.md " "$TMP/out"'
: > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--preview with --retire writes nothing, the tree untouched" \
    '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ -f "$TMP/proj/tools/codex/skill.md" ] && [ ! -e "$TMP/proj/.skeleton-sync."* ]'
check "…lists what it would write, withhold, delete and remove from the settings" \
    'grep -q "^  would write: .skeleton/project.json (the module answers recorded)" "$TMP/out" && grep -q "^  would write: AGENTS.md" "$TMP/out" && grep -q "^  would withhold: tools/codex/skill.md (module codex, present here)" "$TMP/out" && grep -q "^  would delete: tools/codex/skill.md (active file of module codex" "$TMP/out" && grep -q "^  would remove from settings: .*MODCODEX" "$TMP/out" && grep -q "^  modules off: codex$" "$TMP/out"'
check "…and how many of the off module's files would still ship, unused" \
    'grep -q "^  would ship unused: 1 file(s) of module codex, which is off" "$TMP/out"'
check "…and never names a seeded file to delete or withhold (must remain allowed)" '! grep -q "would delete: tools/config.json\|needs --retire.*tools/config.json" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "turning codex off without --retire refuses, nothing written" \
    '[ $rc -ne 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "tools/codex/skill.md (module codex)" "$TMP/out" && grep -q -- "--retire module-codex" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-zzz "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--retire naming a module that is not off is refused" '[ $rc -ne 0 ] && grep -q "module-zzz" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
: > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "with --retire module-codex the locked, unchanged active file is deleted" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ] && ! lock_has tools/codex/skill.md && grep -q "retired with module codex, which is off: tools/codex/skill.md" "$TMP/out"'
check "…the dormant file and the seeded file stay (must remain allowed)" \
    '[ -f "$TMP/proj/tools/codex/dormant.sh" ] && [ -f "$TMP/proj/tools/config.json" ]'
check "…the region is composed out and the module's settings entry removed, said so" \
    '! grep -q "codex rule" "$TMP/proj/AGENTS.md" && ! grep -q MODCODEX "$TMP/proj/.claude/settings.json" && grep -q "removed hooks entry MODCODEX" "$TMP/out"'
check "…project-fields is told which modules are off" 'grep -q "^project-fields --off codex " "$STUB_LOG"'
CHECK; rc=$?
check "--check is green after turning a module off, its dormant file present" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# --check: a hand edit of features, and a withheld file put back.
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["features"]["codex"]["on"]=True; open(p,"w").write(json.dumps(c))' "$TMP/proj/.skeleton/project.json"
CHECK; rc=$?
check "--check fails on a features key edited by hand since the sync" '[ $rc -ne 0 ] && grep -q "module selection in .skeleton/project.json changed" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .skeleton/project.json
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["features"]["review"]["on"]=False; c["features"]["codex"]["on"]=True; open(p,"w").write(json.dumps(c))' "$TMP/proj/.skeleton/project.json"
CHECK; rc=$?
check "--check fails on a selection features check refuses, saying why" '[ $rc -ne 0 ] && grep -q "nécessite" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .skeleton/project.json
cp "$TMP/skel/tools/codex/skill.md" "$TMP/proj/tools/codex/skill.md" && commit_all "$TMP/proj"
CHECK; rc=$?
check "--check fails on a withheld active file still present, naming it and the flag" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/skill.md is an active file of module codex" "$TMP/out" && grep -q -- "--retire module-codex" "$TMP/out"'
# The same file, unlocked but holding skeleton bytes: the flag deletes it too.
SYNC "$TMP/proj"; rc=$?
check "an unlocked active file holding skeleton bytes refuses the sync without the flag" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/skill.md (module codex)" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
"$TMP/skel/.skeleton/sync" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…and is deleted with it" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ]'
CHECK; rc=$?
check "…and --check is green again" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# An edited active file refuses the off, flag or not.
git -C "$TMP/proj" checkout -q codex-on
printf 'our own codex notes\n' >> "$TMP/proj/tools/codex/skill.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an edited active file refuses turning its module off, even with --retire, naming it" \
    '[ $rc -ne 0 ] && grep -q "edited here" "$TMP/out" && grep -q "tools/codex/skill.md (module codex)" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "our own" "$TMP/proj/tools/codex/skill.md"'
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--preview lists the edited file as refusing the off, one line" \
    '[ $rc -ne 0 ] && grep -q "^  refuses to turn off module codex: tools/codex/skill.md was edited here" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# BLOCK_EDITED reads the composed block: a block already holding what this
# sync composes is no local edit, and any other edit still is.
make_project
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
sed -i.bak 's/rule v1/rule v2/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak" && commit_all "$TMP/skel"
sed -i.bak 's/rule v1/rule v2/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a block already equal to the composed block is not called a local edit" \
    '[ $rc -eq 0 ] && ! grep -q "discarded a local edit to the AGENTS.md block" "$TMP/out"'
commit_all "$TMP/proj"
sed -i.bak 's/rule v2/rule edited/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "but another edit of the block still is (must remain flagged)" \
    '[ $rc -eq 0 ] && grep -q "discarded a local edit to the AGENTS.md block" "$TMP/out" && grep -q "rule v2" "$TMP/proj/AGENTS.md"'
rm -rf "$TMP/proj-before-modules"

# What --check reads, the sync reads: a project's own file under an off
# module's active path refuses the off, flag or not, and a file elsewhere does not.
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["codex"]["active"].append("tools/codex/own/"); open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
mkdir -p "$TMP/proj/tools/codex/own" && printf 'our notes\n' > "$TMP/proj/tools/codex/own/notes.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a project's own file under an off module's active path refuses the off, even with --retire, naming it" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/own/notes.md (the project.s own file, under the module.s path) (module codex)" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ -f "$TMP/proj/tools/codex/own/notes.md" ]'
git -C "$TMP/proj" mv tools/codex/own/notes.md tools/notes.md && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…moved out of that path, it no longer blocks the off, and stays (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/notes.md" ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ]'
CHECK; rc=$?
check "…and --check is green after it" '[ $rc -eq 0 ]'

# A lockless tree: an active file it edited, or one that is a symlink, refuses
# the off with --retire; nothing is deleted.
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1
rm "$TMP/proj/.skeleton/lock"; printf 'ours now\n' >> "$TMP/proj/tools/codex/skill.md"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an unlocked active file edited here refuses the off even with --retire, its bytes kept" \
    '[ $rc -ne 0 ] && grep -q "edited here" "$TMP/out" && grep -q "ours now" "$TMP/proj/tools/codex/skill.md" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
rm "$TMP/proj/tools/codex/skill.md" && ln -s ../hook.sh "$TMP/proj/tools/codex/skill.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an active path that is a symlink refuses the off, the link kept" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/skill.md (not a tracked plain file) (module codex)" "$TMP/out" && [ -L "$TMP/proj/tools/codex/skill.md" ]'

# The real manifest, in the skeleton itself (a project has its own files, which
# no manifest lists): every entry matches a tracked file, and every tracked file
# is owned, seeded, AGENTS.md or README.md. A file added to the skeleton without
# a manifest line would otherwise never reach a project, silently.
#
# --- merged-gitignore: the required block, the project's lines untouched ------
# The real helper, since the block's placement is the point: appended after
# the project's lines, replaced where it is on every later sync.
make_gi_skeleton() {
    make_skeleton
    local s=$TMP/skel
    cp "$ROOT/.skeleton/codex-block" "$s/.skeleton/codex-block"
    printf '%s\n' '# outside: not copied' '# oss-skeleton:gitignore:begin' 'worktrees/' '.env.*' '!.env.example' '# oss-skeleton:gitignore:end' \
        > "$s/.skeleton/required-gitignore"
    printf '%s\n' '# oss-skeleton:gitignore:begin' 'worktrees/' '.env.*' '!.env.example' '# oss-skeleton:gitignore:end' > "$s/.gitignore"
    printf 'merged-gitignore .gitignore\n' >> "$s/.skeleton/manifest"
    commit_all "$s"
}
GI_WANT=$'# oss-skeleton:gitignore:begin\nworktrees/\n.env.*\n!.env.example\n# oss-skeleton:gitignore:end'
make_gi_skeleton; make_project
printf '%s\n' 'node_modules/' '!.env.local' '.env.*' > "$TMP/proj/.gitignore" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an existing .gitignore gets the required block appended after its own lines, every one kept in place" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.gitignore")" = "node_modules/
!.env.local
.env.*

$GI_WANT" ]'
check "the sync names the negation it left above the block" 'grep -q "!.env.local" "$TMP/out" && grep -q "below the end marker" "$TMP/out"'
check "lines outside required-gitignore's markers are not copied" '! grep -q "outside: not copied" "$TMP/proj/.gitignore"'
CHECK; rc=$?
check "--check is green right after it" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a second sync changes nothing in it" '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
printf '!.env.development\n' >> "$TMP/proj/.gitignore"
CHECK; rc=$?
check "a project line below the end marker is the project's, and --check stays green (must remain allowed)" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
sed -i.bak 's|^worktrees/$|# worktrees/|' "$TMP/proj/.gitignore" && rm "$TMP/proj/.gitignore.bak"
CHECK; rc=$?
check "--check fails when a line of the block was edited here, naming the file" '[ $rc -ne 0 ] && grep -q "\.gitignore: the skeleton block" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .gitignore
printf '%s\n' 'node_modules/' > "$TMP/proj/.gitignore"
CHECK; rc=$?
check "--check fails when the block is missing" '[ $rc -ne 0 ] && grep -q "\.gitignore" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .gitignore
sed -i.bak 's|^worktrees/$|worktrees/\n.codex-runs/|' "$TMP/skel/.skeleton/required-gitignore" && rm "$TMP/skel/.skeleton/required-gitignore.bak"
commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a block grown upstream is replaced in place, the project's lines above and below it untouched" \
    '[ $rc -eq 0 ] && [ "$(head -3 "$TMP/proj/.gitignore")" = "node_modules/
!.env.local
.env.*" ] && grep -qx ".codex-runs/" "$TMP/proj/.gitignore" && [ "$(tail -1 "$TMP/proj/.gitignore")" = "!.env.development" ]'
make_gi_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "an absent .gitignore becomes the block alone" '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.gitignore")" = "$GI_WANT" ]'
CHECK; rc=$?
check "and --check is green on it" '[ $rc -eq 0 ]'

# A project section between the generic Codex markers is the project's own.
make_gi_skeleton; make_project
printf '%s\n' '# skeleton:begin' 'node_modules/' '# skeleton:end' > "$TMP/proj/.gitignore" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a .gitignore section between generic skeleton markers is kept, the block appended after it" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.gitignore")" = "# skeleton:begin
node_modules/
# skeleton:end

$GI_WANT" ]'

# Tracked files the merged block now matches are listed; one the project's own
# rules already matched is not, and neither is one the block leaves alone.
make_gi_skeleton; make_project
printf 'x\n' > "$TMP/proj/.env.development"; printf 'x\n' > "$TMP/proj/old.log"; printf 'x\n' > "$TMP/proj/app.py"
printf '%s\n' '*.log' > "$TMP/proj/.gitignore"
git_q "$TMP/proj" add -f .env.development old.log app.py .gitignore && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the sync lists a tracked file the merged block now matches" \
    '[ $rc -eq 0 ] && grep -q "now matches these tracked files" "$TMP/out" && grep -qx "      .env.development" "$TMP/out"'
check "but not one the project's own rules matched before, nor one nothing matches (must remain allowed)" \
    '! grep -qx "      old.log" "$TMP/out" && ! grep -qx "      app.py" "$TMP/out"'
commit_all "$TMP/proj"; SYNC "$TMP/proj"
check "a sync with no new match lists none" '! grep -q "now matches these tracked files" "$TMP/out"'

# The Makefile: what the skeleton needs of it is the include and a PARALLEL.
make_skeleton; make_project
printf 'include skeleton.mk\n\ntest:\n\t@true\n' > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a Makefile with the include and no PARALLEL is told it needs one" \
    '[ $rc -eq 0 ] && grep -qF "no \`PARALLEL =\` line was found" "$TMP/out"'
commit_all "$TMP/proj"
printf 'all:\n\t@true\n' > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a Makefile without the include is told it needs a PARALLEL too" \
    'grep -q "include skeleton.mk" "$TMP/out" && grep -q "set PARALLEL = " "$TMP/out"'
printf 'include skeleton.mk\nPARALLEL = lint test\n\ntest:\n\t@true\n' > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a Makefile with both is neither flagged nor listed for a hand diff" \
    '! grep -q "PARALLEL" "$TMP/out" && ! grep -q "Makefile" "$TMP/out"'
printf '{"project": true}\n' > "$TMP/proj/tools/config.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "another edited seeded file is still listed beside it (must remain allowed)" 'grep -q "tools/config.json" "$TMP/out"'
for form in 'override PARALLEL = lint' 'export PARALLEL := lint' 'PARALLEL ::= lint'; do
    printf 'include skeleton.mk\n%s\n' "$form" > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
    SYNC "$TMP/proj"
    check "'$form' counts as a PARALLEL line" '! grep -q "PARALLEL" "$TMP/out" && ! grep -q "Makefile" "$TMP/out"'
done
# The skeleton's own Makefile changing upstream still reaches a set-up
# project, as the change itself; an unchanged one stays quiet.
commit_all "$TMP/proj"; SYNC "$TMP/proj"; commit_all "$TMP/proj"
old_src=$(git -C "$TMP/skel" rev-parse HEAD)
printf 'include skeleton.mk\nPARALLEL = harness-linux\n' > "$TMP/skel/Makefile" && commit_all "$TMP/skel"
new_src=$(git -C "$TMP/skel" rev-parse HEAD)
SYNC "$TMP/proj"
check "a set-up Makefile is listed when the skeleton's Makefile changed since the last sync, with that change" \
    'grep -qF "diff $old_src..$new_src -- Makefile" "$TMP/out" && ! grep -qF "show $new_src:'"'"'Makefile'"'"'" "$TMP/out"'
commit_all "$TMP/proj"
printf 'tweak\n' >> "$TMP/skel/tools/hook.sh" && commit_all "$TMP/skel"
SYNC "$TMP/proj"
check "and not listed again once the skeleton's Makefile has not changed since (must remain allowed)" '! grep -q "Makefile" "$TMP/out"'

# The first-run Makefile message names only what is there: the targets
# skeleton.mk defines that this Makefile defines too, and the PARALLEL its
# own gate steps make, never test, coverage asked for when it is missing.
make_skeleton; make_project
printf '.PHONY: all doctor harness gate-ready\n' > "$TMP/skel/skeleton.mk" && commit_all "$TMP/skel"
printf 'all: lint test\ndoctor:\n\t@true\nlint:\n\t@true\ntest:\n\t@true\nHARNESS := x\n' > "$TMP/proj/Makefile"
commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a Makefile without the include is told to delete only the clashing targets it has" \
    'grep -qx "      delete its targets skeleton.mk now defines: all doctor" "$TMP/out"'
check "…and which PARALLEL to set: its gate steps, coverage asked for, never test" \
    'grep -qF "set PARALLEL = harness-linux lint, plus a coverage target" "$TMP/out" && grep -qF "never test" "$TMP/out"'
commit_all "$TMP/proj"
printf 'lint:\n\t@true\ncoverage:\n\t@true\n' > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a Makefile with no clashing target is told nothing to delete, and coverage is not asked for (must remain allowed)" \
    '! grep -q "delete its targets" "$TMP/out" && grep -qF "set PARALLEL = harness-linux lint coverage — never test" "$TMP/out"'
commit_all "$TMP/proj"
printf 'LINT := ruff\nlint := ruff\nall ::= x\ntypes += mypy\ncoverage:\n\t@true\n' > "$TMP/proj/Makefile" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a variable assigned with :=, ::= or += is no target: neither hinted nor told to delete" \
    'grep -qF "set PARALLEL = harness-linux coverage — never test" "$TMP/out" && ! grep -q "delete its targets" "$TMP/out"'

# CLAUDE.md: the project's, but Claude Code reads AGENTS.md only through its
# @AGENTS.md import — said so when it is missing, quiet when it is there.
make_skeleton; make_project
printf 'seeded CLAUDE.md\n' >> "$TMP/skel/.skeleton/manifest"
mkdir -p "$TMP/skel/.github/scripts" && cp "$ROOT/.github/scripts/claude-md-imports" "$TMP/skel/.github/scripts/"
printf '@AGENTS.md\n' > "$TMP/skel/CLAUDE.md" && commit_all "$TMP/skel"
printf '# Our notes\n\nUse pnpm.\n' > "$TMP/proj/CLAUDE.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a project CLAUDE.md without @AGENTS.md is named for that, not for a hand diff" \
    'grep -q "CLAUDE.md does not import @AGENTS.md" "$TMP/out" && ! grep -qF "CLAUDE.md'"'"' | diff" "$TMP/out"'
commit_all "$TMP/proj"
printf '# Our notes\n\n@AGENTS.md\n' > "$TMP/proj/CLAUDE.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "one that imports it is neither flagged nor listed (must remain allowed)" \
    '! grep -q "CLAUDE.md" "$TMP/out"'
commit_all "$TMP/proj"
printf '# Our notes\n\n@./AGENTS.md\n' > "$TMP/proj/CLAUDE.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "nor one importing it as @./AGENTS.md (must remain allowed)" '! grep -q "CLAUDE.md does not import" "$TMP/out"'
commit_all "$TMP/proj"
rm "$TMP/proj/CLAUDE.md" && ln -s AGENTS.md "$TMP/proj/CLAUDE.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "nor a CLAUDE.md that is a symlink to AGENTS.md (must remain allowed)" '! grep -q "CLAUDE.md does not import" "$TMP/out"'
commit_all "$TMP/proj"
printf '# Notes\n' > "$TMP/proj/notes.md"
rm "$TMP/proj/CLAUDE.md" && ln -s notes.md "$TMP/proj/CLAUDE.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "but a symlink to another file without the import is named, as doctor names it" \
    'grep -q "CLAUDE.md does not import @AGENTS.md" "$TMP/out"'

# --- project.json: filled in per project, so not a hand diff ---------------
# A filled project.json differs from the skeleton's on every sync by design:
# listed only when the skeleton's renderer refuses it.
review_lists() { grep -q "show [0-9a-f]*:'$1' | diff" "$TMP/out"; }
make_gen_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"
printf 'all:\n\tour gate\n' > "$TMP/proj/Makefile"; RERENDER; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a filled, valid project.json is not listed for a hand diff" '[ $rc -eq 0 ] && ! review_lists .skeleton/project.json'
check "while an edited seeded file still is (must remain allowed)" 'review_lists Makefile'
# Without a rendered output the preflight never validates it: an invalid one
# is still listed, a valid one still is not.
make_gen_skeleton
sed -i.bak '/^rendered wf\/a.yml$/d' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"; commit_all "$TMP/skel"
make_project; mkdir -p "$TMP/proj/.skeleton"
printf '{"version": 4}\n' > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an invalid project.json is still listed for a hand diff" '[ $rc -eq 0 ] && review_lists .skeleton/project.json'
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "and a valid one is not, with no rendered output either" '[ $rc -eq 0 ] && ! review_lists .skeleton/project.json'

# --- a local edit the sync reverts is named, never discarded silently --------
# --check names the restore, both ways: an uncommitted edit and a committed one.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'echo local hack\n' > "$TMP/proj/tools/hook.sh"
CHECK; rc=$?
check "--check on an edited owned file names the restore, path quoted" \
    '[ $rc -ne 0 ] && grep -qF "git checkout -- '"'"'tools/hook.sh'"'"'" "$TMP/out" && grep -q "/.skeleton/sync ." "$TMP/out"'
# The project adds a line to an owned file and to the block, commits them; the
# skeleton moves both on, and one file the project left alone.
printf 'echo hook v1\nlocal line\n' > "$TMP/proj/tools/hook.sh"
sed -i.bak 's/^rule v1$/rule v1\
local rule/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak"
printf 'guide v2\n' > "$TMP/proj/docs/guide.md"
commit_all "$TMP/proj"
printf 'echo hook v2\n' > "$TMP/skel/tools/hook.sh"
printf 'guide v2\n' > "$TMP/skel/docs/guide.md"
sed -i.bak 's/rule v1/rule v2/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak"
printf 'old v2\n' > "$TMP/skel/tools/retired.sh"
commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
lost_cmd() { sed -n "s/^sync: discarded a local edit to $1.*What was lost[^:]*: //p" "$TMP/out"; }
check "a sync over a committed local edit to an owned file names it" \
    '[ $rc -eq 0 ] && grep -q "^sync: discarded a local edit to tools/hook.sh " "$TMP/out"'
cmd=$(lost_cmd "tools\/hook.sh"); bash -c "$cmd" > "$TMP/lost" 2>&1
check "and its diff command shows the local edit alone" \
    '[ -n "$cmd" ] && grep -qx -- "+local line" "$TMP/lost" && ! grep -qE "^[-+]echo hook v" "$TMP/lost"'
check "a sync over a local edit to the block names it" \
    'grep -q "^sync: discarded a local edit to the AGENTS.md block" "$TMP/out"'
cmd=$(lost_cmd "the AGENTS.md block"); bash -c "$cmd" > "$TMP/lost" 2>&1
check "and its diff command shows the local edit alone" \
    '[ -n "$cmd" ] && grep -qx -- "+local rule" "$TMP/lost" && ! grep -qE "^[-+]rule v" "$TMP/lost"'
check "an owned file the project left alone is not named (must remain allowed)" \
    '! grep -q "local edit to tools/retired.sh" "$TMP/out"'
check "nor one whose local edit is what the skeleton now ships (must remain allowed)" \
    '! grep -q "local edit to docs/guide.md" "$TMP/out"'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the next sync names nothing again" '[ $rc -eq 0 ] && ! grep -q "discarded" "$TMP/out"'
# A committed deletion of an owned file is restored, and said so.
git -C "$TMP/proj" rm -q tools/retired.sh && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a sync restoring an owned file deleted here names it" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/retired.sh" ] && grep -q "^sync: restored a file deleted here: tools/retired.sh" "$TMP/out"'
check "while an untouched owned file stays quiet (must remain allowed)" '! grep -q "discarded" "$TMP/out" && [ "$(grep -c "^sync: restored" "$TMP/out")" = 1 ]'
commit_all "$TMP/proj"
# Line endings alone are not an edit (core.autocrlf checks a file out CRLF);
# a changed line under CRLF still is.
printf 'echo hook v2\r\n' > "$TMP/proj/tools/hook.sh"; commit_all "$TMP/proj"
printf 'echo hook v3\n' > "$TMP/skel/tools/hook.sh"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a file differing from the lock by CRLF alone is not named" '[ $rc -eq 0 ] && ! grep -q "discarded" "$TMP/out"'
commit_all "$TMP/proj"
printf 'echo ours\r\n' > "$TMP/proj/tools/hook.sh"; commit_all "$TMP/proj"
printf 'echo hook v4\n' > "$TMP/skel/tools/hook.sh"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "while a changed line under CRLF still is (must remain allowed)" '[ $rc -eq 0 ] && grep -q "discarded a local edit to tools/hook.sh" "$TMP/out"'
# No lock stamp — a first sync, or a path newly owned upstream: an owned path
# holding no skeleton commit's bytes is the project's own file, and the sync
# refuses before writing anything; one holding an older skeleton's bytes is a
# template copy's, and is replaced quietly.
own_world() {  # a project holding its own tools/hook.sh and an older skeleton's guide
    make_skeleton; make_project
    mkdir -p "$TMP/proj/tools" "$TMP/proj/docs"
    printf 'echo ours\n' > "$TMP/proj/tools/hook.sh"; cp "$TMP/skel/docs/guide.md" "$TMP/proj/docs/guide.md"
    commit_all "$TMP/proj"
    printf 'guide v2\n' > "$TMP/skel/docs/guide.md"; commit_all "$TMP/skel"
}
untouched() { [ -z "$(git -C "$TMP/proj" status --porcelain)" ]; }
own_world
SYNC "$TMP/proj"; rc=$?
check "a first sync over the project's own file at an owned path refuses" \
    '[ $rc -ne 0 ] && grep -q "tools/hook.sh — the project'"'"'s own content at a path the skeleton owns" "$TMP/out"'
check "…writing nothing: the tree is clean, the file unchanged, no lock" \
    'untouched && grep -qx "echo ours" "$TMP/proj/tools/hook.sh" && [ ! -e "$TMP/proj/.skeleton/lock" ]'
check "…says how to proceed, commit included, and that nothing was written" \
    'grep -q "Then move or rename each" "$TMP/out" && grep -q "First make sure this skeleton checkout is current (git -C <skeleton> pull)" "$TMP/out" && grep -q "commit that" "$TMP/out" && grep -q -- "--replace-owned" "$TMP/out" && [ "$(tail -1 "$TMP/out")" = "    Nothing was written." ]'
check "…and does not name the older skeleton's copy (must remain allowed)" '! grep -q "docs/guide.md" "$TMP/out"'
check "…nor call a full checkout shallow" '! grep -q shallow "$TMP/out"'
# The project moves its file aside and commits: the sync then goes through.
git -C "$TMP/proj" mv tools/hook.sh tools/our-hook.sh && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "once the own file is moved aside and committed, the sync goes through" \
    '[ $rc -eq 0 ] && grep -qx "echo ours" "$TMP/proj/tools/our-hook.sh" && cmp -s "$TMP/skel/tools/hook.sh" "$TMP/proj/tools/hook.sh"'
check "…and replaces the older skeleton's copy without a word (must remain allowed)" \
    'grep -qx "guide v2" "$TMP/proj/docs/guide.md" && ! grep -q "guide.md —\|own docs/guide.md\|local edit to docs/guide.md" "$TMP/out"'
# --preview names the refusal and still exits 0, writing nothing.
own_world
SYNC --preview "$TMP/proj"; rc=$?
check "--preview names a path the sync would refuse, and exits 0" \
    '[ $rc -eq 0 ] && grep -qx "  would refuse: tools/hook.sh (the project'"'"'s own content at a path the skeleton owns; --replace-owned overwrites it)" "$TMP/out"'
check "…then says the real sync would stop there and write nothing" \
    'grep -q "^sync --preview: the real sync would stop at the paths it would refuse, and write nothing. First make sure this skeleton checkout is current" "$TMP/out" && untouched'
check "…and never names the older skeleton's copy (must remain allowed)" '! grep -q "would refuse: docs/guide.md" "$TMP/out"'
SYNC --preview --replace-owned "$TMP/proj"; rc=$?
check "--preview --replace-owned names the replacement instead" \
    '[ $rc -eq 0 ] && grep -qx "  would replace the project'"'"'s own: tools/hook.sh" "$TMP/out" && ! grep -q "would refuse" "$TMP/out" && ! grep -q "would stop" "$TMP/out" && untouched'
# --replace-owned overwrites, says so apart from a local edit, and hands over
# the diff of what was lost.
SYNC --replace-owned "$TMP/proj"; rc=$?
check "--replace-owned overwrites the project's own file with the skeleton's" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/tools/hook.sh" "$TMP/proj/tools/hook.sh"'
check "…naming it as the project's own, never as a local edit" \
    'grep -q "^sync: replaced the project'"'"'s own tools/hook.sh with the skeleton'"'"'s copy (--replace-owned). What was lost" "$TMP/out" && ! grep -q "local edit to tools/hook.sh" "$TMP/out"'
cmd=$(sed -n "s/^sync: replaced the project's own tools\/hook.sh .*What was lost[^:]*: //p" "$TMP/out"); bash -c "$cmd" > "$TMP/lost" 2>&1
check "…with a command that shows what was lost" '[ -n "$cmd" ] && grep -qx -- "-echo ours" "$TMP/lost"'
check "…said before the listing of changed paths, so it is read first" \
    '[ "$(grep -n "^sync: replaced the project" "$TMP/out" | cut -d: -f1)" -lt "$(grep -n "^sync: .* is on skeleton " "$TMP/out" | cut -d: -f1)" ]'
# A path newly owned upstream, with a lock: the project's own file there refuses too.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'our notes\n' > "$TMP/proj/docs/notes.md"; commit_all "$TMP/proj"
printf 'skeleton notes\n' > "$TMP/skel/docs/notes.md"
printf 'owned docs/notes.md\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a path newly owned upstream, holding the project's own file, refuses with a lock present" \
    '[ $rc -ne 0 ] && grep -q "docs/notes.md — the project'"'"'s own content" "$TMP/out" && untouched && grep -qx "our notes" "$TMP/proj/docs/notes.md"'
# A newly owned path whose file the skeleton held before is replaced (must remain allowed).
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'shared v1\n' > "$TMP/skel/docs/shared.md"; commit_all "$TMP/skel"
cp "$TMP/skel/docs/shared.md" "$TMP/proj/docs/shared.md"; commit_all "$TMP/proj"
printf 'shared v2\n' > "$TMP/skel/docs/shared.md"; printf 'owned docs/shared.md\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a newly owned path holding an older skeleton commit's bytes is replaced without refusal (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qx "shared v2" "$TMP/proj/docs/shared.md" && ! grep -q "shared.md —" "$TMP/out"'
# The Codex upstream copy is judged against the skeleton's rules file: a
# project's own file there, on a first sync, refuses like any owned path.
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton/upstream/.codex/rules"
printf '# our own rules\n' > "$TMP/proj/.skeleton/upstream/.codex/rules/default.rules"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a Codex upstream copy holding the project's own bytes on a first sync refuses" \
    '[ $rc -ne 0 ] && grep -q ".skeleton/upstream/.codex/rules/default.rules — the project'"'"'s own content" "$TMP/out" && untouched'
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton/upstream/.codex/rules"
cp "$TMP/skel/.codex/rules/default.rules" "$TMP/proj/.skeleton/upstream/.codex/rules/default.rules"; commit_all "$TMP/proj"
printf '# skeleton:begin\n# skeleton rules v2\n# skeleton:end\n' > "$TMP/skel/.codex/rules/default.rules"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "while one holding an older skeleton rules file is replaced (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -q "skeleton rules v2" "$TMP/proj/.skeleton/upstream/.codex/rules/default.rules"'
# A shallow skeleton checkout says the match was against what it holds.
own_world
git clone -q --depth 1 "file://$TMP/skel" "$TMP/shallow" 2>/dev/null
"$TMP/shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a shallow skeleton checkout's refusal says it may be an older skeleton copy" \
    '[ $rc -ne 0 ] && grep -q "shallow, so each was matched against the history this checkout holds only and may still be an older skeleton copy" "$TMP/out" && [ "$(tail -1 "$TMP/out")" = "    Nothing was written." ] && untouched'
for flag in "" --replace-owned; do
    "$TMP/shallow/.skeleton/sync" --preview $flag "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "--preview ${flag:-without the flag} from a shallow checkout gives the same warning, writing nothing" \
        '[ $rc -eq 0 ] && grep -q "^sync --preview: the skeleton checkout is shallow" "$TMP/out" && untouched'
done
rm -rf "$TMP/shallow"
# The AGENTS.md block with no stamp: one carrying the project's own rule is a
# collision like an owned file; a template copy's older block is not.
make_skeleton; make_project
sed 's/^rule v1$/rule v1\
our own rule/' "$TMP/skel/AGENTS.md" > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a first sync over a block carrying the project's own rule refuses, nothing written" \
    '[ $rc -ne 0 ] && grep -q "AGENTS.md (the skeleton block) — the project'"'"'s own content" "$TMP/out" && untouched && grep -qx "our own rule" "$TMP/proj/AGENTS.md" && [ ! -e "$TMP/proj/.skeleton/lock" ]'
SYNC --preview "$TMP/proj"; rc=$?
check "…--preview lists the block as one it would refuse" \
    '[ $rc -eq 0 ] && grep -q "^  would refuse: AGENTS.md (the skeleton block) " "$TMP/out" && untouched'
SYNC --replace-owned "$TMP/proj"; rc=$?
check "…and --replace-owned replaces it, the replacement named" \
    '[ $rc -eq 0 ] && ! grep -q "our own rule" "$TMP/proj/AGENTS.md" && grep -q "^sync: replaced the project'"'"'s own AGENTS.md (the skeleton block) with the skeleton'"'"'s copy (--replace-owned). What was lost" "$TMP/out"'
make_skeleton; make_project
cp "$TMP/skel/AGENTS.md" "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
sed -i.bak 's/rule v1/rule v2/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a first sync over a template copy's unedited older block goes through (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qx "rule v2" "$TMP/proj/AGENTS.md" && ! grep -q "the skeleton block) —\|own AGENTS.md" "$TMP/out"'
make_project
printf '# AGENTS.md\n\nours\n\n<!-- skeleton:begin -->\n\n<!-- skeleton:end -->\n' > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a first sync over bare markers, nothing between them, goes through (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qx "rule v2" "$TMP/proj/AGENTS.md" && grep -qx ours "$TMP/proj/AGENTS.md"'
# A stamped edit and a deletion: --preview names both, the sync puts them back
# under the local-edit notice, said before the listing.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'echo hook v1\nlocal line\n' > "$TMP/proj/tools/hook.sh"; git -C "$TMP/proj" rm -q tools/retired.sh; commit_all "$TMP/proj"
printf 'echo hook v2\n' > "$TMP/skel/tools/hook.sh"; commit_all "$TMP/skel"
SYNC --preview "$TMP/proj"; rc=$?
check "--preview names a stamped edit it would put back, and a deletion it would restore" \
    '[ $rc -eq 0 ] && grep -qx "  would put back an edit: tools/hook.sh" "$TMP/out" && grep -qx "  would restore: tools/retired.sh" "$TMP/out" && ! grep -q "would refuse" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "a stamped edit is still put back with the local-edit notice, never refused (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -q "^sync: discarded a local edit to tools/hook.sh " "$TMP/out" && ! grep -q "project'"'"'s own" "$TMP/out"'
check "the discarded and restored lines come before the listing of changed paths" \
    'h=$(grep -n "^sync: .* is on skeleton " "$TMP/out" | cut -d: -f1); [ "$(grep -n "^sync: discarded a local edit" "$TMP/out" | cut -d: -f1)" -lt "$h" ] && [ "$(grep -n "^sync: restored a file deleted here" "$TMP/out" | cut -d: -f1)" -lt "$h" ]'

# --- the notices' edges: CRLF without a lock, a mode, a rendered output ------
# No lock, CRLF: line endings alone are no edit, so a CRLF copy of an older
# skeleton file is no collision; a changed line under CRLF is the project's own.
make_skeleton; make_project
mkdir -p "$TMP/proj/docs"
printf 'guide v1\r\n' > "$TMP/proj/docs/guide.md"
commit_all "$TMP/proj"
printf 'guide v2\n' > "$TMP/skel/docs/guide.md"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a first sync over a CRLF-only copy of an older skeleton file stays quiet" \
    '[ $rc -eq 0 ] && grep -qx "guide v2" "$TMP/proj/docs/guide.md" && ! grep -q "docs/guide.md —" "$TMP/out" && ! grep -q "local edit to docs/guide.md" "$TMP/out"'
make_skeleton; make_project
mkdir -p "$TMP/proj/tools"
printf 'echo ours\r\n' > "$TMP/proj/tools/hook.sh"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "while a changed line under CRLF is the project's own, and refuses" \
    '[ $rc -ne 0 ] && grep -q "tools/hook.sh — the project'"'"'s own content" "$TMP/out" && untouched'
# A mode changed alone: the printed command shows it.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
chmod -x "$TMP/proj/tools/hook.sh"; commit_all "$TMP/proj"
printf 'echo hook v2\n' > "$TMP/skel/tools/hook.sh"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
cmd=$(lost_cmd "tools\/hook.sh"); bash -c "$cmd" > "$TMP/lost" 2>&1
check "a mode-only local change is named, and its command shows the mode" \
    '[ $rc -eq 0 ] && [ -n "$cmd" ] && grep -q 100755 "$TMP/lost" && grep -q 100644 "$TMP/lost"'
# The first sync's steps name project.json when the skeleton renders outputs.
make_gen_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "a first sync with rendered outputs names filling project.json in" \
    '[ $rc -eq 0 ] && grep -q "fill in .skeleton/project.json, then make skeleton-render" "$TMP/out"'
commit_all "$TMP/proj"
# A hand edit of a rendered output is put back with no notice, and nothing in
# the project's tree is run to tell — not even its own renderer.
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; RERENDER
printf '# by hand\n' >> "$TMP/proj/wf/a.yml"
printf '#!/bin/sh\ntouch "%s/ran"\nexit 0\n' "$TMP" > "$TMP/proj/.skeleton/render"; commit_all "$TMP/proj"
rm -f "$TMP/ran"
printf 'name: a v3\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$TMP/skel/.skeleton/templates/wf/a.yml"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a sync never runs the project's own renderer" '[ $rc -eq 0 ] && [ ! -e "$TMP/ran" ]'
check "and a hand edit of a rendered output is put back" '! grep -q "by hand" "$TMP/proj/wf/a.yml" && grep -q "name: a v3" "$TMP/proj/wf/a.yml"'
# A first sync through --adopt-rendered rendered the project's own project.json.
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/wf" "$TMP/proj/.skeleton" && printf 'name: our own\n' > "$TMP/proj/wf/a.yml"
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --adopt-rendered "$TMP/proj"; rc=$?
check "a first sync through --adopt-rendered does not ask for project.json again" \
    '[ $rc -eq 0 ] && grep -q "first sync — next" "$TMP/out" && ! grep -q "skeleton-render" "$TMP/out"'
make_skeleton; make_project
SYNC "$TMP/proj"
check "a first sync without rendered outputs does not name project.json (must remain allowed)" '! grep -q "skeleton-render" "$TMP/out"'

# --- § Project fields the skeleton added: listed, never written ---------------
fields_skeleton() {
    make_skeleton
    mkdir -p "$TMP/skel/.github/scripts" && cp "$ROOT/.github/scripts/project-fields" "$TMP/skel/.github/scripts/"
    sed -i.bak 's/^<stack>$/- **Stack**: <stack>/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak"
    commit_all "$TMP/skel"
}
FIELDS_NOTICE="sync: the skeleton's § Project has fields"
fields_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "a first sync copying the whole AGENTS.md lists no field" '[ $rc -eq 0 ] && ! grep -q "$FIELDS_NOTICE" "$TMP/out"'
commit_all "$TMP/proj"
sed -i.bak 's/^- \*\*Stack\*\*: <stack>$/- **Stack**: Go 1.24/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak"
commit_all "$TMP/proj"
sed -i.bak 's/^- \*\*Stack\*\*: <stack>$/&\
- **Registry**: <npm | PyPI>/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak"
commit_all "$TMP/skel"
outside "$TMP/proj/AGENTS.md" > "$TMP/outside.before"
SYNC "$TMP/proj"; rc=$?
check "a field the skeleton added to § Project is listed with its line" \
    '[ $rc -eq 0 ] && grep -q "$FIELDS_NOTICE" "$TMP/out" && grep -qxF "      - **Registry**: <npm | PyPI>" "$TMP/out"'
check "a field the project filled in is not (must remain allowed)" '! grep -q "Stack" "$TMP/out"'
outside "$TMP/proj/AGENTS.md" > "$TMP/outside.after"
check "and § Project itself is never written" 'cmp -s "$TMP/outside.before" "$TMP/outside.after"'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the next sync does not raise it again" '[ $rc -eq 0 ] && ! grep -q "$FIELDS_NOTICE" "$TMP/out"'
# No lock to say what is new — a template copy's first sync: every missing
# field is listed.
make_project
sed '/Registry/d; /Stack/d' "$TMP/skel/AGENTS.md" > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "with no lock, every field the project lacks is listed" \
    '[ $rc -eq 0 ] && grep -qxF "      - **Registry**: <npm | PyPI>" "$TMP/out" && grep -qxF "      - **Stack**: <stack>" "$TMP/out"'

# --- the retirement ledger: .skeleton/retired, and the opt-in ----------------
# v1 ships three files the ledger will retire (two owned, one seeded) and one
# the skeleton drops without a ledger entry; v2 drops them all. The project is
# synced at v1, then each case rewrites the v2 ledger and syncs a fresh copy.
ledger_world() {
    make_skeleton
    printf 'seeded legacy.cfg\n' >> "$TMP/skel/.skeleton/manifest"
    printf 'a\n' > "$TMP/skel/tools/old.sh"; printf 'b\n' > "$TMP/skel/tools/oldr.yml"
    printf 'c\n' > "$TMP/skel/tools/plain.sh"; printf 'd\n' > "$TMP/skel/legacy.cfg"
    commit_all "$TMP/skel"
    make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
    rm -rf "$TMP/proj.v1"; cp -R "$TMP/proj" "$TMP/proj.v1"
    git -C "$TMP/skel" rm -q tools/old.sh tools/oldr.yml tools/plain.sh legacy.cfg
    sed -i.bak '/legacy.cfg/d' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"
}
ledger() {  # <entry>... — the v2 ledger, committed
    { echo '# header'; echo; printf '%s\n' "$@"; } > "$TMP/skel/.skeleton/retired"
    commit_all "$TMP/skel"
}
fresh_proj() { rm -rf "$TMP/proj"; cp -R "$TMP/proj.v1" "$TMP/proj"; }
proj_check() { (cd "$TMP/proj" && .skeleton/sync --check >"$TMP/check" 2>&1); }

ledger_world; ledger 'g owned tools/old.sh' 'g rendered tools/oldr.yml'
fresh_proj
SYNC "$TMP/proj"; rc=$?
check "a ledger group still present without --retire is refused, naming group, paths and flag" \
    '[ $rc -ne 0 ] && grep -q "g: tools/old.sh" "$TMP/out" && grep -q "g: tools/oldr.yml" "$TMP/out" && grep -q -- "--retire g" "$TMP/out"'
check "and nothing was written" 'untouched && [ -f "$TMP/proj/tools/old.sh" ]'
SYNC --retire nope "$TMP/proj"; rc=$?
check "--retire naming no ledger group is refused" '[ $rc -ne 0 ] && grep -q "no group of that name" "$TMP/out" && untouched'
SYNC --retire g "$TMP/proj"; rc=$?
check "--retire deletes an unchanged owned file the lock records" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'
check "and an unchanged rendered-kind one" '[ ! -e "$TMP/proj/tools/oldr.yml" ]'
check "a dropped file with no ledger entry follows the old rule (must remain allowed)" '[ ! -e "$TMP/proj/tools/plain.sh" ]'
check "a seeded file off the manifest and off the ledger is left alone (must remain allowed)" '[ -f "$TMP/proj/legacy.cfg" ]'
proj_check; rc=$?
check "--check is green once the ledger paths are gone" '[ $rc -eq 0 ]'

fresh_proj; printf 'local\n' >> "$TMP/proj/tools/old.sh"; commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "an edited owned ledger file is kept" '[ $rc -eq 0 ] && grep -q local "$TMP/proj/tools/old.sh"'
check "and reported" 'grep -q "tools/old.sh (group g, owned)" "$TMP/out"'
check "an owned leftover keeps the delete-or-rename wording in the report (must remain allowed)" \
    'grep -q "delete each, or rename it" "$TMP/out" && ! grep -q "port whatever it holds" "$TMP/out"'
proj_check; rc=$?
check "--check fails naming it and the fix" '[ $rc -ne 0 ] && grep -q "tools/old.sh was retired" "$TMP/check" && grep -q "delete it, or rename it" "$TMP/check"'

# A retired rendered file is machine output: re-rendered by the project (so the
# lock's stamp no longer matches) it still goes, while one whose banner line was
# removed by hand is an edit and stays.
BANNER='# Generated by .skeleton/render from x — edit those, then run make skeleton-render.'
ledger 'g owned tools/old.sh' 'g rendered tools/oldr.yml'
fresh_proj; { echo "$BANNER"; echo rerendered; } > "$TMP/proj/tools/oldr.yml"; commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "a re-rendered retired rendered file (banner present, stamp differs) is deleted" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/oldr.yml" ]'
fresh_proj; printf 'hand written\n' > "$TMP/proj/tools/oldr.yml"; commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "a retired rendered file whose banner was removed is kept" '[ $rc -eq 0 ] && grep -q "hand written" "$TMP/proj/tools/oldr.yml"'
check "and reported" 'grep -q "tools/oldr.yml" "$TMP/out"'
fresh_proj; { echo "$BANNER"; echo local; } > "$TMP/proj/tools/old.sh"; commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "a banner on an owned (not rendered) ledger file buys nothing (must remain allowed)" '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/old.sh" ]'
ledger 'g rendered tools/oldr.yml'
make_project; mkdir -p "$TMP/proj/tools"; { echo "$BANNER"; echo x; } > "$TMP/proj/tools/oldr.yml"; commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "a lockless template copy deletes a bannered retired rendered file" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/oldr.yml" ]'
make_project; mkdir -p "$TMP/proj/tools"; printf 'mine\n' > "$TMP/proj/tools/oldr.yml"; commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "a lockless one without the banner is kept and reported (must remain allowed)" '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/oldr.yml" ] && grep -q "tools/oldr.yml (group g, rendered)" "$TMP/out"'

ledger 's seeded legacy.cfg'
fresh_proj
SYNC "$TMP/proj"; rc=$?
check "a seeded ledger file needs its group too" '[ $rc -ne 0 ] && grep -q "s: legacy.cfg" "$TMP/out"'
SYNC --retire s "$TMP/proj"; rc=$?
check "a seeded ledger file is never deleted, only reported" '[ $rc -eq 0 ] && [ -f "$TMP/proj/legacy.cfg" ] && grep -q "legacy.cfg (group s, seeded)" "$TMP/out"'
check "the report says a seeded leftover is the project's: port what it needs, then delete it, and points at the doc" \
    'grep -q "port whatever it holds" "$TMP/out" && grep -q "Retiring a file the skeleton used to ship" "$TMP/out" && ! grep -q "delete each, or rename it" "$TMP/out"'
proj_check; rc=$?
check "--check fails while it is there" '[ $rc -ne 0 ] && grep -q "legacy.cfg was retired" "$TMP/check"'
check "--check says a seeded leftover is the project's: port what it needs, then delete it, and points at the doc" \
    'grep -q "legacy.cfg was retired" "$TMP/check" && grep -q "port whatever it holds" "$TMP/check" && grep -q "Retiring a file the skeleton used to ship" "$TMP/check" && ! grep -q "delete it, or rename it" "$TMP/check"'
rm "$TMP/proj/legacy.cfg"
proj_check; rc=$?
check "and passes once the human deleted it" '[ $rc -eq 0 ]'

ledger 'g owned tools/old.sh'
make_project; mkdir -p "$TMP/proj/tools"; printf 'a\n' > "$TMP/proj/tools/old.sh"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a lockless template copy still needs the flag" '[ $rc -ne 0 ] && grep -q -- "--retire g" "$TMP/out"'
SYNC --retire g "$TMP/proj"; rc=$?
check "a lockless template copy keeps a ledger file it cannot prove unchanged" '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/old.sh" ] && grep -q "tools/old.sh (group g, owned)" "$TMP/out"'
proj_check; rc=$?
check "and --check fails on it" '[ $rc -ne 0 ] && grep -q "tools/old.sh was retired" "$TMP/check"'

fresh_proj; git -C "$TMP/proj" rm -q tools/old.sh && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a group with no path present needs no flag (must remain allowed)" '[ $rc -eq 0 ]'
proj_check; rc=$?
check "and --check is green" '[ $rc -eq 0 ]'

ledger
fresh_proj
SYNC "$TMP/proj"; rc=$?
check "an empty ledger syncs exactly as before (must remain allowed)" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'

refused() {  # <name> <entry>... — the ledger refuses the whole sync, nothing written
    ledger "${@:2}"; fresh_proj
    SYNC --retire g "$TMP/proj"; rc=$?
    check "$1 refuses the sync before it writes" '[ $rc -ne 0 ] && grep -q "retired" "$TMP/out" && untouched'
}
refused "a line missing its path" 'g owned'
refused "an unknown kind" 'g edited tools/old.sh'
refused "an uppercase group" 'G owned tools/old.sh'
refused "a group with the module- prefix --retire module-<slug> owns" 'module-foo owned tools/old.sh'
check "…naming the reserved prefix" 'grep -q "module- prefix belongs to --retire module-<slug>" "$TMP/out"'
refused "a path with .." 'g owned ../x'
refused "an absolute path" 'g owned /etc/x'
refused "a glob" 'g owned tools/*.sh'
refused "an extra field" 'g owned tools/old.sh surplus'
refused "a path still in the manifest" 'g owned tools/hook.sh'
refused "a duplicate path" 'g owned tools/old.sh' 'h seeded tools/old.sh'
refused "a path with an empty component" 'g owned tools//old.sh'
refused "a path with a . component" 'g owned tools/./old.sh'
refused "two entries differing only by case" 'g owned tools/old.sh' 'h owned Tools/Old.sh'
refused "a path equal to the manifest's, case-folded" 'g owned Tools/Hook.sh'
refused "a path naming the lock file" 'g owned .skeleton/lock'
refused "a path naming the lock file under another case" 'g owned .Skeleton/Lock'
ledger 'g owned tools/old.sh' 'g owned tools/other.sh'; fresh_proj
SYNC --retire g "$TMP/proj"; rc=$?
check "two distinct ledger paths are accepted (must remain allowed)" '[ $rc -eq 0 ]'

# A stale lock still lists a path the ledger now retires as seeded: the sync
# must not delete the unchanged file, only report it.
ledger 's seeded legacy.cfg'; fresh_proj
printf '%s:- legacy.cfg\n' "$(shasum -a 256 < "$TMP/proj/legacy.cfg" | cut -d' ' -f1)" >> "$TMP/proj/.skeleton/lock"
commit_all "$TMP/proj"
SYNC --retire s "$TMP/proj"; rc=$?
check "a seeded ledger path a stale lock lists as owned is not deleted, and is reported" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/legacy.cfg" ] && grep -q "legacy.cfg (group s, seeded)" "$TMP/out"'
ledger 'g owned tools/old.sh'; fresh_proj
printf '%s:- legacy.cfg\n' "$(shasum -a 256 < "$TMP/proj/legacy.cfg" | cut -d' ' -f1)" >> "$TMP/proj/.skeleton/lock"
commit_all "$TMP/proj"
SYNC --retire g "$TMP/proj"; rc=$?
check "an owned ledger path with an unchanged locked file is still deleted (must remain allowed)" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'

# The seeded kind is matched case-folded, as the ledger's own paths are: a stale
# lock spelling the path another way must not turn it into a deletion. The file
# is renamed to the lock's spelling so the test bites on a case-sensitive
# filesystem too, where only that spelling exists.
ledger 's seeded legacy.cfg'; fresh_proj
git -C "$TMP/proj" mv -f legacy.cfg Legacy.cfg
printf '%s:- Legacy.cfg\n' "$(shasum -a 256 < "$TMP/proj/Legacy.cfg" | cut -d' ' -f1)" >> "$TMP/proj/.skeleton/lock"
commit_all "$TMP/proj"
SYNC --retire s "$TMP/proj"; rc=$?
check "a seeded ledger path a stale lock spells in another case is not deleted" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/Legacy.cfg" ]'
check "and is reported wherever the filesystem resolves the ledger's spelling" \
    '[ ! -e "$TMP/proj/legacy.cfg" ] || grep -q "legacy.cfg (group s, seeded)" "$TMP/out"'
check "and is reported on any filesystem, under the ledger's spelling or the lock's" \
    'grep -Eq "legacy.cfg \(group s, seeded\)|Legacy.cfg \(retired as seeded by group s" "$TMP/out"'
ledger 's seeded docs/legacy.md'; fresh_proj
mkdir -p "$TMP/proj/docs"; printf 'mine\n' > "$TMP/proj/docs/Legacy.md"
printf '%s:- docs/Legacy.md\n' "$(shasum -a 256 < "$TMP/proj/docs/Legacy.md" | cut -d' ' -f1)" >> "$TMP/proj/.skeleton/lock"
commit_all "$TMP/proj"
SYNC --retire s "$TMP/proj"; rc=$?
check "the same holds under a folded directory component" '[ $rc -eq 0 ] && [ -f "$TMP/proj/docs/Legacy.md" ]'
check "and that one is reported too" \
    'grep -Eq "docs/legacy.md \(group s, seeded\)|docs/Legacy.md \(retired as seeded by group s" "$TMP/out"'
# Pinned: only the seeded kind is folded. An owned entry differing by case from
# the lock's spelling still follows the ordinary rule, which walks the lock's own
# spelling: the unchanged locked file is deleted.
ledger 'g owned Tools/Old.sh'; fresh_proj
SYNC --retire g "$TMP/proj"; rc=$?
check "an owned ledger entry differing from the lock by case follows the ordinary deletion rule (must remain allowed)" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'

# The overlap check covers every path the sync writes, not only the owned ones:
# rendered outputs, the three merged paths and the upstream copy of the rules
# file. Each entry here fails if its term is dropped from SHIPPED in the sync.
overlap_refused() {  # <name> <entry>
    make_gen_skeleton
    printf 'merged-gitignore .gitignore\n' >> "$TMP/skel/.skeleton/manifest"
    printf '# skel\n' > "$TMP/skel/.gitignore"; printf 'node_modules\n' > "$TMP/skel/.skeleton/required-gitignore"
    commit_all "$TMP/skel"; make_project
    ledger "$2"
    SYNC --retire g "$TMP/proj"; rc=$?
    check "$1 is refused before anything is written" \
        '[ $rc -ne 0 ] && grep -q "retired: .* is still listed in the manifest" "$TMP/out" && untouched'
}
overlap_refused "a rendered output" 'g owned wf/a.yml'
overlap_refused "a rendered output under another case" 'g seeded Wf/A.yml'
overlap_refused "the merged settings file" 'g owned .claude/settings.json'
overlap_refused "the merged rules file" 'g owned .codex/rules/default.rules'
overlap_refused "the merged gitignore" 'g owned .gitignore'
overlap_refused "the upstream copy of the rules file" 'g owned .skeleton/upstream/.codex/rules/default.rules'
overlap_refused "the upstream copy under another case" 'g owned .Skeleton/Upstream/.Codex/Rules/Default.Rules'
make_gen_skeleton; make_project; ledger 'g owned wf/gone.yml'
SYNC --retire g "$TMP/proj"; rc=$?
check "a ledger path beside the rendered and merged ones is accepted (must remain allowed)" '[ $rc -eq 0 ]'

# A ledger entry names a file. A directory entry that still holds shipped files
# is refused; an empty or leftover directory is never "present", so it demands
# no --retire and --check does not tell the human to delete it.
ledger_world; mkdir -p "$TMP/skel/docs"; printf 'x\n' > "$TMP/skel/docs/x.md"
printf 'owned docs/x.md\n' >> "$TMP/skel/.skeleton/manifest"
refused "a directory entry holding a shipped file" 'g owned docs'
refused "a directory entry under another case" 'g owned Docs'
ledger 'g owned olddir'; fresh_proj; mkdir -p "$TMP/proj/olddir"
SYNC "$TMP/proj"; rc=$?
check "a ledger entry naming an empty directory demands no --retire" '[ $rc -eq 0 ] && ! grep -q "olddir" "$TMP/out"'
proj_check; rc=$?
check "and --check passes with that directory still there" '[ $rc -eq 0 ]'
ledger 'g owned tools/old.sh'; fresh_proj; printf 'mine\n' > "$TMP/proj/tools/mine.txt"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a ledger file in a directory that also holds project files is still detected (must remain allowed)" \
    '[ $rc -ne 0 ] && grep -q "g: tools/old.sh" "$TMP/out" && ! grep -q "g: tools/mine.txt" "$TMP/out"'
ledger 'g owned lnk'; fresh_proj; ln -s tools "$TMP/proj/lnk"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlink to a directory is still present (must remain allowed)" '[ $rc -ne 0 ] && grep -q "g: lnk" "$TMP/out"'

# The argument loop.
ledger; fresh_proj
SYNC --bogus "$TMP/proj"; rc=$?
check "an unknown flag is refused with the usage" '[ $rc -ne 0 ] && grep -q "usage:" "$TMP/out"'
SYNC "$TMP/proj" --retire; rc=$?
check "--retire with no value is refused with the usage" '[ $rc -ne 0 ] && grep -q "usage:" "$TMP/out"'
SYNC "$TMP/proj" "$TMP/proj"; rc=$?
check "a second positional target is refused with the usage" '[ $rc -ne 0 ] && grep -q "usage:" "$TMP/out"'
ledger 'g owned tools/old.sh'
with_project_json() { mkdir -p "$TMP/proj/.skeleton"; printf '{}\n' > "$TMP/proj/$PROJECT_JSON_PATH"; commit_all "$TMP/proj"; }
PROJECT_JSON_PATH=.skeleton/project.json
fresh_proj; with_project_json
SYNC --adopt-rendered --retire g "$TMP/proj"; rc=$?
check "--adopt-rendered then --retire <group> are accepted together" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'
fresh_proj; with_project_json
SYNC --retire g --adopt-rendered "$TMP/proj"; rc=$?
check "--retire <group> then --adopt-rendered are accepted together" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'
fresh_proj
SYNC "$TMP/proj" --retire g; rc=$?
check "a flag after the target is accepted today (pinned)" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/old.sh" ]'

# Which repository is the skeleton is read off its remote, never off a missing
# lock: a template copy has no lock either, and its own files would fail this.
is_skeleton() { bash "$ROOT/.github/scripts/is-skeleton" "$1"; }
make_project; git -C "$TMP/proj" remote add origin git@github.com:OSS-Ventures/my-app.git
check "a template copy is not taken for the skeleton" '! is_skeleton "$TMP/proj"'
git -C "$TMP/proj" remote set-url origin https://github.com/OSS-Ventures/oss-skeleton
check "the skeleton is recognised by its remote" 'is_skeleton "$TMP/proj"'

# --- skeleton-only: tracked upstream, never shipped ---------------------------
# The skeleton's own history shares a conventional path (docs/decisions/) with
# a project's: a sync must neither create it nor touch the project's own files,
# and must delete a copy an earlier sync shipped when the lock proves it unchanged.
make_skeleton
printf 'owned docs/hist.md\nowned docs/log/\n' >> "$TMP/skel/.skeleton/manifest"
mkdir -p "$TMP/skel/docs/log"; printf 'h\n' > "$TMP/skel/docs/hist.md"; printf 'l\n' > "$TMP/skel/docs/log/a.md"
commit_all "$TMP/skel"
make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
rm -rf "$TMP/proj.old"; cp -R "$TMP/proj" "$TMP/proj.old"
sed -i.bak 's|^owned docs/hist.md$|skeleton-only docs/hist.md|; s|^owned docs/log/$|skeleton-only docs/log/|' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"
commit_all "$TMP/skel"
make_project; mkdir -p "$TMP/proj/docs/log"; printf 'mine\n' > "$TMP/proj/docs/log/0001-x.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a skeleton-only line is accepted" '[ $rc -eq 0 ]'
check "a skeleton-only file is not shipped to a fresh project" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ ! -e "$TMP/proj/docs/log/a.md" ]'
check "and a project's own file on a skeleton-only path survives (must remain allowed)" 'grep -qx mine "$TMP/proj/docs/log/0001-x.md"'
check "the lock does not record it" '! grep -q "docs/hist.md\|docs/log" "$TMP/proj/.skeleton/lock"'
check "and with nothing to remove, no reference warning is printed (must remain allowed)" '! grep -q "references to the removed paths" "$TMP/out"'
rm -rf "$TMP/proj"; cp -R "$TMP/proj.old" "$TMP/proj"
mkdir -p "$TMP/proj/docs/log"; printf 'mine\n' > "$TMP/proj/docs/log/0002-y.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project that was shipped it before: the sync succeeds" '[ $rc -eq 0 ]'
check "an unchanged copy the lock records is deleted" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ ! -e "$TMP/proj/docs/log/a.md" ]'
check "and the project's own file beside it stays" 'grep -qx mine "$TMP/proj/docs/log/0002-y.md"'
check "and the sync tells the project to check its own references to removed paths" 'grep -q "check this project.s own files for references to the removed paths" "$TMP/out"'
rm -rf "$TMP/proj"; cp -R "$TMP/proj.old" "$TMP/proj"; printf 'edited\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "an edited copy stays (must remain allowed)" 'grep -qx edited "$TMP/proj/docs/hist.md"'

# A template copy has no lock, but carries the skeleton's own history: byte-equal
# to the source it goes, an edited copy stays and is said, a project's own file
# on a skeleton-only path is untouched.
make_skeleton
printf 'skeleton-only docs/hist.md\nskeleton-only docs/log/\n' >> "$TMP/skel/.skeleton/manifest"
mkdir -p "$TMP/skel/docs/log"; printf 'h\n' > "$TMP/skel/docs/hist.md"; printf 'l\n' > "$TMP/skel/docs/log/a.md"
commit_all "$TMP/skel"
template_copy() {  # a lockless project already holding the skeleton's history
    make_project; mkdir -p "$TMP/proj/docs/log"
    printf 'h\n' > "$TMP/proj/docs/hist.md"; printf 'l\n' > "$TMP/proj/docs/log/a.md"
    printf 'mine\n' > "$TMP/proj/docs/log/0001-x.md"; commit_all "$TMP/proj"
}
template_copy; SYNC "$TMP/proj"; rc=$?
check "a lockless template copy syncs" '[ $rc -eq 0 ]'
check "its byte-identical copy of the skeleton's history is deleted" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ ! -e "$TMP/proj/docs/log/a.md" ]'
check "and the sync says which it removed" 'grep -q "docs/hist.md" "$TMP/out"'
check "a project's own file on a skeleton-only path stays (must remain allowed)" 'grep -qx mine "$TMP/proj/docs/log/0001-x.md"'
template_copy; printf 'edited\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "an edited copy on a template copy stays (must remain allowed)" 'grep -qx edited "$TMP/proj/docs/hist.md"'
check "and is printed as the project's own, matching no version the skeleton shipped" 'grep -q "kept docs/hist.md: the project.s own file — it matches no version the skeleton shipped" "$TMP/out"'

# A template copy made at an older skeleton commit holds bytes the source has
# since moved past: any version the skeleton shipped goes, a project's own edit
# matching none stays.
make_skeleton
printf 'skeleton-only docs/hist.md\n' >> "$TMP/skel/.skeleton/manifest"
printf 'h\n' > "$TMP/skel/docs/hist.md"; commit_all "$TMP/skel"
printf 'h2\n' > "$TMP/skel/docs/hist.md"; commit_all "$TMP/skel"
make_project; mkdir -p "$TMP/proj/docs"; printf 'h\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an older-version template copy syncs" '[ $rc -eq 0 ]'
check "its copy from an earlier skeleton commit is deleted" '[ ! -e "$TMP/proj/docs/hist.md" ]'
check "and the sync tells the project to check its own references to removed paths" 'grep -q "check this project.s own files for references to the removed paths" "$TMP/out"'
make_project; mkdir -p "$TMP/proj/docs"; printf 'my own notes\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a project's own edit matching no skeleton version stays (must remain allowed)" 'grep -qx "my own notes" "$TMP/proj/docs/hist.md"'
check "and is said to be the project's own, matching no version the skeleton shipped" 'grep -q "kept docs/hist.md: the project.s own file — it matches no version the skeleton shipped" "$TMP/out"'

# A shallow skeleton checkout cannot see older commits: a kept copy is unverified, not "matches no version".
git clone -q --depth 1 "file://$TMP/skel" "$TMP/shallow" 2>/dev/null
make_project; mkdir -p "$TMP/proj/docs"; printf 'h\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
"$TMP/shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1
check "a shallow checkout keeps a copy it cannot place" '[ -f "$TMP/proj/docs/hist.md" ]'
check "and says the history scan was incomplete, not that no version matched" 'grep -q "kept docs/hist.md: .*shallow.*history scan was incomplete.*clone the skeleton fully and sync again" "$TMP/out" && ! grep -q "matches no version" "$TMP/out"'
rm -rf "$TMP/shallow"
make_project; mkdir -p "$TMP/proj/docs"; printf 'h\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a full checkout deletes that same copy (must remain allowed)" '[ ! -e "$TMP/proj/docs/hist.md" ]'

# The seeded half of the filter: a skeleton-only path a seeded pattern covers is not shipped.
make_skeleton
printf 'seeded docs/\nskeleton-only docs/hist.md\n' >> "$TMP/skel/.skeleton/manifest"
printf 'h\n' > "$TMP/skel/docs/hist.md"; commit_all "$TMP/skel"
make_project; SYNC "$TMP/proj"; rc=$?
check "a seeded pattern covering a skeleton-only path: the sync succeeds" '[ $rc -eq 0 ]'
check "the skeleton-only file is not seeded, its seeded neighbour is" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ -f "$TMP/proj/docs/guide.md" ]'

# A path both skeleton-only and covered by an owned pattern must not ship.
make_skeleton
printf 'owned docs/\nskeleton-only docs/hist.md\n' >> "$TMP/skel/.skeleton/manifest"
printf 'h\n' > "$TMP/skel/docs/hist.md"; commit_all "$TMP/skel"
make_project; SYNC "$TMP/proj"; rc=$?
check "an owned pattern covering a skeleton-only path: the sync succeeds" '[ $rc -eq 0 ]'
check "the skeleton-only file is not shipped, its owned neighbour is" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ -f "$TMP/proj/docs/guide.md" ]'
check "and the lock does not record it" '! grep -q "docs/hist.md" "$TMP/proj/.skeleton/lock"'

# --- the project's spec checker is seeded, inside an owned directory ---------
make_skeleton; make_project
mkdir -p "$TMP/skel/.skeleton"
printf '#!/bin/sh\nexit 0\n' > "$TMP/skel/.skeleton/project-spec-check"; chmod 755 "$TMP/skel/.skeleton/project-spec-check"
printf 'seeded .skeleton/project-spec-check\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "an absent project spec checker is seeded" '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/project-spec-check" "$TMP/proj/.skeleton/project-spec-check"'
check "…keeping its executable bit" '[ -x "$TMP/proj/.skeleton/project-spec-check" ]'
printf '#!/bin/sh\necho "project rule" >&2; exit 1\n' > "$TMP/proj/.skeleton/project-spec-check"; commit_all "$TMP/proj"
printf '#!/bin/sh\n# skeleton v2\nexit 0\n' > "$TMP/skel/.skeleton/project-spec-check"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a project's own spec checker is left alone by a later sync" 'grep -q "project rule" "$TMP/proj/.skeleton/project-spec-check"'
check "…and never listed for a hand diff, however it differs from the stub" '[ $rc -eq 0 ] && ! grep -q "project-spec-check" "$TMP/out"'

# The real skeleton synced into a project with no decisions of its own: its
# docs must still pass the project's docs-check (a backticked docs/<dir>/ must exist).
if is_skeleton "$ROOT"; then
    rm -rf "$TMP/real"; mkdir -p "$TMP/real"
    git -C "$ROOT" ls-files -z | while IFS= read -r -d '' f; do
        [ -f "$ROOT/$f" ] || continue
        mkdir -p "$TMP/real/$(dirname "$f")"; cp -p "$ROOT/$f" "$TMP/real/$f"
    done
    git_q "$TMP/real" init -q && git_q "$TMP/real" add -A && git_q "$TMP/real" commit -qm real
    # With a catalogue, every module answered on: the sync asks before it writes.
    answers=()
    if [ -f "$TMP/real/.skeleton/catalogue.json" ]; then
        python3 -c 'import json,sys; print(json.dumps({s: True for s in json.load(open(sys.argv[1]))["modules"] if s != "core"}))' \
            "$TMP/real/.skeleton/catalogue.json" > "$TMP/real-answers.json"
        answers=(--features-from "$TMP/real-answers.json")
    fi
    make_project; "$TMP/real/.skeleton/sync" ${answers[@]+"${answers[@]}"} "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "the real skeleton syncs into a fresh project" '[ $rc -eq 0 ]'
    check "with no docs/decisions.md and no docs/decisions/ shipped" '[ ! -e "$TMP/proj/docs/decisions.md" ] && [ ! -e "$TMP/proj/docs/decisions" ]'
    check "and that project's docs-check passes" '(cd "$TMP/proj" && bash .claude/bin/docs-check >"$TMP/dc" 2>&1)'
fi

# Every kind a manifest line can carry covers its paths: a rendered output and
# a merged file are delivered as surely as an owned one.
audit_manifest() {  # <root> → sets bad (entries matching nothing) and stray (files no entry covers)
    local covered=$TMP/covered kind path hits
    : > "$covered"; bad=""
    while read -r kind path; do
        case "$kind" in owned|seeded|rendered|merged-settings|merged-codex|merged-gitignore|skeleton-only) ;; *) continue ;; esac
        hits=$(git -C "$1" ls-files -- "$path")
        [ -n "$hits" ] || bad="$bad $path"
        printf '%s\n' "$hits" >> "$covered"
    done < "$1/.skeleton/manifest"
    printf 'AGENTS.md\nREADME.md\n' >> "$covered"
    stray=$(git -C "$1" ls-files | sort | comm -23 - <(sort -u "$covered"))
}
make_gen_skeleton; audit_manifest "$TMP/skel"
check "the audit counts every manifest kind as coverage${stray:+ (missing: $stray)}" '[ -z "$stray" ] && [ -z "$bad" ]'
printf 'nobody\n' > "$TMP/skel/unlisted.txt" && commit_all "$TMP/skel"; audit_manifest "$TMP/skel"
check "and still names a tracked file no manifest line covers" '[ "$stray" = unlisted.txt ]'
printf 'rendered wf/gone.yml\n' >> "$TMP/skel/.skeleton/manifest" && commit_all "$TMP/skel"; audit_manifest "$TMP/skel"
check "and a generated entry matching nothing" '[ "$bad" = " wf/gone.yml" ]'

# --- a widened skeleton guard through the real helper and the real sync -------------
# The block's guard lines are the skeleton's own; the kept upstream copy is what tells
# them from the project's (--previous), and only while it is skeleton bytes.
RG_OLD='prefix_rule(pattern = [["tf-apply", "run"], ["./.claude/bin/tf-apply", "run"]], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
RG_NEW='prefix_rule(pattern = [["tf-apply", "run"], ["./.claude/bin/tf-apply", "run"], ["../.claude/bin/tf-apply", "run"]], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
RG_OWN='prefix_rule(pattern = ["terraform", "taint"], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
make_realrules_skeleton() {   # synced once with RG_OLD, then the skeleton widens it
    make_gen_skeleton
    local s=$TMP/skel
    cp "$ROOT/.skeleton/codex-block" "$s/.skeleton/codex-block"
    printf '# skeleton:begin\n%s\n# skeleton:end\n' "$RG_OLD" > "$s/.codex/rules/default.rules"
    commit_all "$s"
    make_project
    SYNC "$TMP/proj"; commit_all "$TMP/proj"
    printf '# skeleton:begin\n%s\n# skeleton:end\n' "$RG_NEW" > "$s/.codex/rules/default.rules"
    commit_all "$s"
}
make_realrules_skeleton
SYNC "$TMP/proj"; rc=$?
check "a guard the skeleton widened syncs through the real helper, the replacement noted (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qF "../.claude/bin/tf-apply" "$TMP/proj/.codex/rules/default.rules" && grep -q "replaced in the block" "$TMP/out"'

# An upstream copy edited to hold a project's guard is no skeleton bytes: no --previous, refused.
make_realrules_skeleton
RULES=$TMP/proj/.codex/rules/default.rules; UP=$TMP/proj/.skeleton/upstream/.codex/rules/default.rules
printf '# skeleton:begin\n%s\n# skeleton:end\n' "$RG_OWN" > "$RULES"; cp "$RULES" "$UP"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an upstream copy edited to hold the project's own guard refuses the sync (no previous file is trusted)" \
    '[ $rc -ne 0 ] && grep -q "non-allow" "$TMP/out" && grep -q "no previous skeleton file" "$TMP/out"'

# A symlinked upstream copy is never read as the previous file.
make_realrules_skeleton
cp "$UP" "$TMP/real-upstream-copy"; rm "$UP"; ln -s "$TMP/real-upstream-copy" "$UP"
printf '# skeleton:begin\n%s\n# skeleton:end\n' "$RG_OLD" > "$RULES"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
# The sync's own symlink check on owned paths (before the helper runs) refuses first, so the
# `! -L` test at the helper call is a second line behind it, not separately reachable here.
check "a symlinked upstream copy refuses the sync, no guard replaced" \
    '[ $rc -ne 0 ] && grep -q "a symlink sits on its path" "$TMP/out" && ! grep -q "replaced in the block" "$TMP/out"'

# --- the project's settings-lift: the real helper, a required deny it lifts -----
make_lift_skeleton() {
    make_skeleton
    local s=$TMP/skel
    cp "$ROOT/.skeleton/settings-merge" "$s/.skeleton/settings-merge"
    cp "$ROOT/.skeleton/codex-block" "$s/.skeleton/codex-block"
    printf '{"permissions": {"deny": ["Read(//**/*.tfvars)", "Read(//**/*.tfstate)"]}}\n' > "$s/.skeleton/required-settings.json"
    printf '# lifts nothing\n' > "$s/.skeleton/settings-lift"
    mkdir -p "$s/.claude" && printf '{}\n' > "$s/.claude/settings.json"
    printf 'merged-settings .claude/settings.json\nseeded .skeleton/settings-lift\n' >> "$s/.skeleton/manifest"
    commit_all "$s"
}
LIFT_ENTRY='Read(//**/*.tfvars)'
make_lift_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "no lift: the first sync adds every required deny" \
    '[ $rc -eq 0 ] && grep -qF "$LIFT_ENTRY" "$TMP/proj/.claude/settings.json" && grep -qF "*.tfstate" "$TMP/proj/.claude/settings.json" && ! grep -q "lifted by" "$TMP/out"'
check "the seeded lift file lands as the project's, lifting nothing" 'grep -q "lifts nothing" "$TMP/proj/.skeleton/settings-lift"'
commit_all "$TMP/proj"
make_lift_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" "$TMP/proj/.claude"
printf '# safe: tracked, non-secret\n%s\n' "$LIFT_ENTRY" > "$TMP/proj/.skeleton/settings-lift"
printf '{"permissions": {"deny": ["Read(//**/mine)"]}}\n' > "$TMP/proj/.claude/settings.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a lifted deny is left out of the merged settings; the other required deny and the project's own deny stay" \
    '[ $rc -eq 0 ] && ! grep -qF "$LIFT_ENTRY" "$TMP/proj/.claude/settings.json" && grep -qF "*.tfstate" "$TMP/proj/.claude/settings.json" && grep -qF "Read(//**/mine)" "$TMP/proj/.claude/settings.json"'
check "the sync prints each lifted entry" 'grep -qF "lifted by .skeleton/settings-lift: $LIFT_ENTRY" "$TMP/out"'
check "the project's lift file is not overwritten by the sync" 'grep -q "safe: tracked" "$TMP/proj/.skeleton/settings-lift"'
CHECK; rc=$?
check "--check treats the lifted entry as satisfied" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the lift survives a second sync, which still prints it and changes nothing" \
    '[ $rc -eq 0 ] && grep -qF "lifted by .skeleton/settings-lift: $LIFT_ENTRY" "$TMP/out" && ! grep -qF "$LIFT_ENTRY" "$TMP/proj/.claude/settings.json" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
printf '# typo\nRead(//**/*.tfvar)\n' > "$TMP/proj/.skeleton/settings-lift"; commit_all "$TMP/proj"
printf '{"permissions": {"deny": []}}\n' > "$TMP/proj/.claude/settings.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a lift line that is not a required deny refuses the sync, naming it" '[ $rc -ne 0 ] && grep -qF "*.tfvar)" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && ! grep -q tfstate "$TMP/proj/.claude/settings.json"'
printf '{"permissions": {"deny": ["Read(//**/*.tfstate)"]}}\n' > "$TMP/proj/.claude/settings.json"; commit_all "$TMP/proj"
printf '# ok\n%s\n' "$LIFT_ENTRY" > "$TMP/proj/.skeleton/settings-lift"; commit_all "$TMP/proj"
CHECK; rc=$?
check "--check passes on a settings file holding every non-lifted required entry, beside a valid lift (must remain allowed)" '[ $rc -eq 0 ]'
printf '# typo\nRead(//**/*.tfvar)\n' > "$TMP/proj/.skeleton/settings-lift"; commit_all "$TMP/proj"
CHECK; rc=$?
check "--check fails on the invalid lift alone, the settings holding every non-lifted entry" '[ $rc -ne 0 ] && grep -qF "*.tfvar)" "$TMP/out"'

# A lift file reached through a link is refused by the sync and --check, and nothing is written.
printf '# lifts it\n%s\n' "$LIFT_ENTRY" > "$TMP/proj/.skeleton/real-lift"
rm "$TMP/proj/.skeleton/settings-lift"; ln -s real-lift "$TMP/proj/.skeleton/settings-lift"
printf '{"permissions": {"deny": []}}\n' > "$TMP/proj/.claude/settings.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlinked lift file refuses the sync, naming the path" '[ $rc -ne 0 ] && grep -qF ".skeleton/settings-lift" "$TMP/out" && grep -qi "symlink" "$TMP/out"'
check "…and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && ! grep -q tfstate "$TMP/proj/.claude/settings.json"'
CHECK; rc=$?
check "--check fails on a symlinked lift file, naming it" '[ $rc -ne 0 ] && grep -qF "settings-lift" "$TMP/out" && grep -qi "symlink" "$TMP/out"'
rm "$TMP/proj/.skeleton/settings-lift"; mv "$TMP/proj/.skeleton/real-lift" "$TMP/proj/.skeleton/settings-lift"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the same file as a regular file works (must remain allowed)" '[ $rc -eq 0 ] && grep -qF "lifted by .skeleton/settings-lift: $LIFT_ENTRY (applies to every matching path on this machine)" "$TMP/out"'

# An entry an earlier sync put in settings.json is lifted in name only.
printf '{"permissions": {"deny": ["Read(//**/*.tfvars)", "Read(//**/*.tfstate)"]}}\n' > "$TMP/proj/.claude/settings.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an entry still held in settings.json is reported as lifted but still held, to delete by hand" \
    '[ $rc -eq 0 ] && grep -qF "still held in .claude/settings.json — delete it by hand to take effect" "$TMP/out"'

# A settings.json that does not parse is its own fault, never reported as a bad lift list.
printf '{not json' > "$TMP/proj/.claude/settings.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an unparseable settings.json under a valid lift names settings.json, not the lift list" \
    '[ $rc -ne 0 ] && grep -qF ".claude/settings.json could not be read" "$TMP/out" && ! grep -qF "is not a valid lift list" "$TMP/out"'

# --- path rules: the skeleton- prefix is the skeleton's, every other name the project's
make_skeleton
mkdir -p "$TMP/skel/.claude/rules"
printf -- '---\npaths:\n  - "terraform/**"\n---\nrule v1\n' > "$TMP/skel/.claude/rules/skeleton-tf.md"
printf 'owned .claude/rules/skeleton-*.md\n' >> "$TMP/skel/.skeleton/manifest"
commit_all "$TMP/skel"
make_project
mkdir -p "$TMP/proj/.claude/rules"
printf 'our own rule\n' > "$TMP/proj/.claude/rules/myproj-x.md"
cp "$TMP/proj/.claude/rules/myproj-x.md" "$TMP/myproj-x.before"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "an owned .claude/rules/skeleton-*.md is delivered to a project" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.claude/rules/skeleton-tf.md" "$TMP/proj/.claude/rules/skeleton-tf.md"'
check "a project's own .claude/rules/myproj-x.md survives a sync untouched (must remain allowed)" \
    'cmp -s "$TMP/myproj-x.before" "$TMP/proj/.claude/rules/myproj-x.md"'
commit_all "$TMP/proj"
printf -- '---\npaths:\n  - "terraform/**"\n---\nrule v2\n' > "$TMP/skel/.claude/rules/skeleton-tf.md"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a later sync updates the skeleton's path rule" '[ $rc -eq 0 ] && grep -q "rule v2" "$TMP/proj/.claude/rules/skeleton-tf.md"'
check "and still leaves the project's own rule alone (must remain allowed)" \
    'cmp -s "$TMP/myproj-x.before" "$TMP/proj/.claude/rules/myproj-x.md"'
(cd "$TMP/proj" && .skeleton/sync --check >/dev/null 2>&1); rc=$?
check "--check is green with a project rule beside the skeleton's" '[ $rc -eq 0 ]'
# A project file at a path the skeleton ships under its prefix is the
# skeleton's: the sync refuses until it is moved aside, or --replace-owned.
make_project
mkdir -p "$TMP/proj/.claude/rules"
printf 'ours under the reserved prefix\n' > "$TMP/proj/.claude/rules/skeleton-tf.md"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project file at a shipped skeleton-*.md path refuses the sync, nothing written" \
    '[ $rc -ne 0 ] && grep -q ".claude/rules/skeleton-tf.md — the project'"'"'s own content" "$TMP/out" && grep -q "ours under" "$TMP/proj/.claude/rules/skeleton-tf.md" && untouched'
SYNC --replace-owned "$TMP/proj"; rc=$?
check "…and --replace-owned replaces it, the replacement named" \
    '[ $rc -eq 0 ] && grep -q "rule v2" "$TMP/proj/.claude/rules/skeleton-tf.md" && grep -q "^sync: replaced the project'"'"'s own .claude/rules/skeleton-tf.md with the skeleton'"'"'s copy (--replace-owned)" "$TMP/out"'

if is_skeleton "$ROOT"; then
    audit_manifest "$ROOT"
    check "every real manifest entry matches a tracked file" '[ -z "$bad" ]'
    check "the real manifest seeds the project's spec checker, which ships executable" \
        'grep -qx "seeded .skeleton/project-spec-check" "$ROOT/.skeleton/manifest" && git -C "$ROOT" ls-files -s .skeleton/project-spec-check | grep -q "^100755"'
    check "every tracked skeleton file is in the manifest${stray:+ (missing: $stray)}" '[ -z "$stray" ]'
    check "the skeleton's .gitignore, its required block included, ignores none of its tracked files" \
        '[ -z "$(git -C "$ROOT" ls-files -ci --exclude-standard)" ]'
fi

echo "skeleton sync: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
