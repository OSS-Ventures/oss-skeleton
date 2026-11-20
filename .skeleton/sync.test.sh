#!/bin/bash
# bootstrap, update, drift, refusals — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (bootstrap, update, drift, refusals)"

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

# The lock is hashed in chunks of files: whatever the chunk size, the lock is the same bytes.
cp "$TMP/proj/.skeleton/lock" "$TMP/lock.default"
for n in 1 2 3; do
    make_project; BATCH_STAMP_MAX=$n SYNC "$TMP/proj"
    check "a lock written in chunks of $n files is the lock written in one chunk" 'cmp -s "$TMP/proj/.skeleton/lock" "$TMP/lock.default"'
done
make_project; SYNC "$TMP/proj"
check "every lock stamp starts with the file's own sha256" \
    'ok_all=1; while read -r st path; do case "$path" in *#*|.skeleton/lock) continue ;; esac; want=$(shasum -a 256 < "$TMP/proj/$path" | cut -d" " -f1); [ "${st%%:*}" = "$want" ] || ok_all=0; done < <(grep -v -e "^#" -e "^source " "$TMP/proj/.skeleton/lock"); [ $ok_all -eq 1 ]'
check "the lock stamps the executable bit of an owned hook" 'grep -q "^[0-9a-f]\{64\}:x tools/hook.sh$" "$TMP/proj/.skeleton/lock"'

# A hash tool that answers wrongly when handed files, as the batch path hands it: the
# batch is refused and the files are hashed one at a time, to the same lock. Handed stdin
# it is the real tool. The stub is named sha256sum, which sync prefers, so it is always the one used.
STUBHASH=$TMP/stubhash; mkdir -p "$STUBHASH"
if command -v sha256sum >/dev/null 2>&1; then REAL_HASH=$(command -v sha256sum); else REAL_HASH="shasum -a 256"; fi
cat > "$STUBHASH/sha256sum" <<EOF
#!/bin/bash
args=(); for a in "\$@"; do [ "\$a" = -- ] || args+=("\$a"); done
[ \${#args[@]} -gt 0 ] || { [ -z "\$HASH_STDIN" ] || echo s >> "\$HASH_STDIN"; exec $REAL_HASH; }
[ -z "\$HASH_CALLS" ] || echo "\${#args[@]}" >> "\$HASH_CALLS"
out=\$($REAL_HASH "\${args[@]}")
case "\$STUB_MODE" in
backslash) printf '\\\\%s\n' "\$(printf '%s\n' "\$out" | head -n 1)"; printf '%s\n' "\$out" | tail -n +2 ;;
short) printf '%s\n' "\$out" | tail -n +2 ;;
*) printf '%s\n' "\$out" ;;
esac
EOF
chmod +x "$STUBHASH/sha256sum"
for mode in backslash short; do
    make_project; env PATH="$STUBHASH:$PATH" STUB_MODE=$mode "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "a hash tool answering '$mode' for files is not trusted: the lock is the default lock" \
        '[ $rc -eq 0 ] && cmp -s "$TMP/proj/.skeleton/lock" "$TMP/lock.default"'
    check "…and --check is green on it ($mode)" \
        '(cd "$TMP/proj" && env PATH="$STUBHASH:$PATH" STUB_MODE=$mode .skeleton/sync --check >/dev/null 2>&1)'
done
make_project; env PATH="$STUBHASH:$PATH" STUB_MODE=plain "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "the same stand-in answering correctly gives the default lock (must remain allowed)" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/proj/.skeleton/lock" "$TMP/lock.default"'
# The batch path is the one taken: the stand-in logs each call that is handed files, and
# the owned files of the lock are hashed in ceil(files / chunk) calls, not one per file.
owned_n=$(grep -v -e "^#" -e "^source " -e "#" "$TMP/proj/.skeleton/lock" | wc -l | tr -d ' ')
for chunk in 200 2; do
    make_project; : > "$TMP/hash.calls"
    env PATH="$STUBHASH:$PATH" STUB_MODE=plain HASH_CALLS="$TMP/hash.calls" BATCH_STAMP_MAX=$chunk "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1
    calls=$(wc -l < "$TMP/hash.calls" | tr -d ' '); files=$(awk '{ n += $1 } END { print n + 0 }' "$TMP/hash.calls")
    check "the lock's $owned_n owned files are hashed in $(( (owned_n + chunk - 1) / chunk )) call(s) of up to $chunk files, not one call per file" \
        '[ "$owned_n" -gt 2 ] && [ "$calls" -eq $(( (owned_n + chunk - 1) / chunk )) ] && [ "$files" -eq "$owned_n" ]'
done
# Hashing by batch is not the same as hashing one at a time after a refused batch: the
# fallback hashes every owned file over stdin, the batch hashes none of them there.
stdin_calls() {  # <mode> → the number of stdin hashes a default-chunk sync makes under that stand-in mode
    make_project; : > "$TMP/hash.stdin"
    env PATH="$STUBHASH:$PATH" STUB_MODE=$1 HASH_STDIN="$TMP/hash.stdin" "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1
    wc -l < "$TMP/hash.stdin" | tr -d ' '
}
stdin_batch=$(stdin_calls plain); stdin_fallback=$(stdin_calls short)
check "a batch the tool answers correctly makes $owned_n fewer stdin hashes than a run forced onto the per-file fallback" \
    '[ "$((stdin_fallback - stdin_batch))" -eq "$owned_n" ]'
# An unchanged re-sync hashes the owned files of each side once, in chunks, never one call per file.
resync_calls() {  # <chunk> [--preview] → "<calls> <files>" the stand-in was handed
    : > "$TMP/hash.calls"
    env PATH="$STUBHASH:$PATH" STUB_MODE=plain HASH_CALLS="$TMP/hash.calls" BATCH_STAMP_MAX=$1 "$TMP/skel/.skeleton/sync" ${2:+"$2"} "$TMP/proj" >"$TMP/out" 2>&1
    echo "$(wc -l < "$TMP/hash.calls" | tr -d ' ') $(awk '{ n += $1 } END { print n + 0 }' "$TMP/hash.calls")"
}
make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
set -- $(resync_calls 2); rs_calls=$1 rs_files=$2
check "an unchanged re-sync is handed 3 x $owned_n files in 3 x $(( (owned_n + 1) / 2 )) calls: raw pass on each side plus the lock" \
    '[ "$rs_calls" -eq $(( 3 * ((owned_n + 1) / 2) )) ] && [ "$rs_files" -eq $(( 3 * owned_n )) ]'
set -- $(resync_calls 2 --preview); rp_calls=$1 rp_files=$2
check "the same re-sync under --preview is handed 2 x $owned_n files in 2 x $(( (owned_n + 1) / 2 )) calls" \
    '[ "$rp_calls" -eq $(( 2 * ((owned_n + 1) / 2) )) ] && [ "$rp_files" -eq $(( 2 * owned_n )) ]'
# A mode-only change is still an edit the sync names; a CR-only change is not.
chmod -x "$TMP/proj/tools/hook.sh"; commit_all "$TMP/proj"
SYNC "$TMP/proj" --preview
check "a mode-only change to a locked owned file is previewed as a write and as an edit put back" \
    'grep -qx "  would write: tools/hook.sh" "$TMP/out" && grep -qx "  would put back an edit: tools/hook.sh" "$TMP/out"'
SYNC "$TMP/proj"
check "the real sync names the mode-only edit it discards and restores the bit" \
    'grep -q "sync: discarded a local edit to tools/hook.sh" "$TMP/out" && [ -x "$TMP/proj/tools/hook.sh" ]'
make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
SYNC "$TMP/proj" --preview
check "the preview of an unchanged re-sync prints no would write: tools/hook.sh (must remain allowed)" \
    '! grep -q "would write: tools/hook.sh" "$TMP/out"'
printf 'guide v1\r\n' > "$TMP/proj/docs/guide.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj" --preview
check "a CR-only change is previewed as a write but not as an edit" \
    'grep -qx "  would write: docs/guide.md" "$TMP/out" && ! grep -q "would put back an edit: docs/guide.md" "$TMP/out"'
SYNC "$TMP/proj"
check "a CR-only change names no discarded edit in the real sync (must remain allowed)" \
    '! grep -q "discarded a local edit" "$TMP/out"'
# Stdin hashes of an unchanged re-sync do not grow with the owned files (run last).
resync_stdin() {
    make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"; : > "$TMP/hash.stdin"
    env PATH="$STUBHASH:$PATH" STUB_MODE=plain HASH_STDIN="$TMP/hash.stdin" "$TMP/skel/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1
    wc -l < "$TMP/hash.stdin" | tr -d ' '
}
stdin_before=$(resync_stdin)
for k in 1 2 3; do printf 'extra %s\n' "$k" > "$TMP/skel/tools/extra$k.txt"; done
commit_all "$TMP/skel"
stdin_after=$(resync_stdin)
check "the stdin hashes of an unchanged re-sync do not grow with three more owned files ($stdin_before, $stdin_after)" \
    '[ "$stdin_before" -eq "$stdin_after" ]'
make_skeleton
for bad in 0 08 abc -1; do
    make_project; BATCH_STAMP_MAX=$bad SYNC "$TMP/proj"; rc=$?
    check "BATCH_STAMP_MAX='$bad' is refused before anything is written" \
        '[ $rc -ne 0 ] && grep -q "BATCH_STAMP_MAX must be a positive integer" "$TMP/out" && [ ! -e "$TMP/proj/.skeleton/lock" ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
done
make_project; SYNC "$TMP/proj"   # the state the update section below starts from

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


sync_test_done
