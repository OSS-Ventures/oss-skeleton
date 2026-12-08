#!/bin/bash
# skeleton-only paths, spec checker, widened guards, settings-lift, path rules — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-paths.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (skeleton-only paths, spec checker, widened guards, settings-lift, path rules)"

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
SYNC --preview "$TMP/proj"; rc=$?
check "a locked project's preview lists the lock walk's deletion, no skeleton-only line for it (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qxF "  would delete: docs/hist.md (no longer shipped; only if unchanged since the last sync)" "$TMP/out" && ! grep -qF "docs/hist.md (skeleton-only" "$TMP/out" && untouched'
SYNC "$TMP/proj"; rc=$?
check "a project that was shipped it before: the sync succeeds" '[ $rc -eq 0 ]'
check "an unchanged copy the lock records is deleted" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ ! -e "$TMP/proj/docs/log/a.md" ]'
check "and the project's own file beside it stays" 'grep -qx mine "$TMP/proj/docs/log/0002-y.md"'
check "and the sync tells the project to check its own references to removed paths" 'grep -q "check this project.s own files for references to the removed paths" "$TMP/out"'
# The lock is the project's text: a line with a trailing space is still that path's line, as the lock walk reads it.
rm -rf "$TMP/proj"; cp -R "$TMP/proj.old" "$TMP/proj"
sed 's|^\([^ ]* docs/hist\.md\)$|\1 |' "$TMP/proj/.skeleton/lock" > "$TMP/lock.sp" && cp "$TMP/lock.sp" "$TMP/proj/.skeleton/lock"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"
check "a lock line with a trailing space still makes the path the lock walk's: one deletion line, no skeleton-only line" \
    'grep -q "docs/hist.md $" "$TMP/proj/.skeleton/lock" && [ "$(grep -c "would delete: docs/hist.md" "$TMP/out")" = 1 ] && ! grep -qF "docs/hist.md (skeleton-only" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "and the real sync deletes it once and succeeds" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/docs/hist.md" ] && ! grep -q "failed part-way" "$TMP/out"'
rm -rf "$TMP/proj"; cp -R "$TMP/proj.old" "$TMP/proj"; printf 'edited\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "an edited copy stays (must remain allowed)" 'grep -qx edited "$TMP/proj/docs/hist.md"'

# The lock is the project's text and one parser reads it: a trailing space on the line of a file the
# skeleton still owns must not make it "no longer owned" in the membership test while the deletion loop,
# which trims it, goes on to delete a file the sync has just written.
make_skeleton
make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
sed 's|^\([^ ]* tools/hook\.sh\)$|\1 |' "$TMP/proj/.skeleton/lock" > "$TMP/lock.sp" && cp "$TMP/lock.sp" "$TMP/proj/.skeleton/lock"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a still-owned, unchanged file whose lock line has a trailing space is kept, not deleted after being written" \
    '[ $rc -eq 0 ] && grep -q "tools/hook.sh $" "$TMP/lock.sp" && grep -qx "echo hook v1" "$TMP/proj/tools/hook.sh" && grep -q " tools/hook.sh$" "$TMP/proj/.skeleton/lock"'


# A whole family of owned files becomes skeleton-only at once (the skeleton's own
# test suites): a project locked before the change loses each unchanged one, keeps an
# edited one and says so, is asked for no --retire, and keeps its seeded files byte for byte.
# reclassified <n>: a skeleton owning tools/t1..n.test.sh, a project synced from it, then the
# skeleton marks `tools/*.test.sh` skeleton-only. Leaves the project locked at the older commit.
reclassified() {
    make_skeleton
    local i
    for i in $(seq 1 "$1"); do printf 'suite %s\n' "$i" > "$TMP/skel/tools/t$i.test.sh"; done
    commit_all "$TMP/skel"
    make_project; printf 'mine\n' > "$TMP/proj/Makefile"; commit_all "$TMP/proj"
    SYNC "$TMP/proj"; commit_all "$TMP/proj"
    printf 'skeleton-only tools/*.test.sh\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
}
reclassified 6
printf 'edited\n' > "$TMP/proj/tools/t3.test.sh"; commit_all "$TMP/proj"
cp "$TMP/proj/Makefile" "$TMP/mk.before"
SYNC "$TMP/proj"; rc=$?
check "a lock written before the family became skeleton-only: the sync succeeds with no --retire asked" \
    '[ $rc -eq 0 ] && ! grep -q -e "--retire" "$TMP/out"'
check "every unchanged file of the family is deleted" \
    '[ ! -e "$TMP/proj/tools/t1.test.sh" ] && [ ! -e "$TMP/proj/tools/t2.test.sh" ] && [ ! -e "$TMP/proj/tools/t6.test.sh" ]'
check "an edited one is kept, and named (must remain allowed)" \
    'grep -qx edited "$TMP/proj/tools/t3.test.sh" && grep -qF "tools/t3.test.sh" "$TMP/out"'
check "one summary line counts the removed files" 'grep -qx "sync: removed 5 skeleton-only file(s) the skeleton no longer ships to projects (.*" "$TMP/out" && [ "$(grep -c "skeleton-only file(s) the skeleton no longer ships" "$TMP/out")" = 1 ]'
check "the project's seeded file is byte-identical" 'cmp -s "$TMP/proj/Makefile" "$TMP/mk.before"'
check "and the lock no longer records the family, the edited file included" '! grep -q "t[0-9]*.test.sh" "$TMP/proj/.skeleton/lock"'

# The project's own files that still cite a path this sync removes are named, file and line, in the
# preview and the real run, one block; a file citing a path that stays is not, and nothing is refused or edited.
reclassified 3
printf 'all: guard-tests\n\nguard-tests:\n\tbash tools/t2.test.sh\n' > "$TMP/proj/project.mk"
printf 'run tools/hook.sh and docs\n' > "$TMP/proj/notes.txt"
commit_all "$TMP/proj"; cp "$TMP/proj/project.mk" "$TMP/mk.before"
SYNC --preview "$TMP/proj"; rc=$?
check "the preview names a project file citing a removed test, with its line" \
    '[ $rc -eq 0 ] && grep -q "^sync: this project.s own files cite paths this sync removes" "$TMP/out" && grep -qxF "  project.mk:4: tools/t2.test.sh" "$TMP/out"'
check "…and names no file citing a path that stays (must remain allowed)" '! grep -q "notes.txt" "$TMP/out" && [ "$(grep -c "this project.s own files cite paths" "$TMP/out")" = 1 ] && untouched'
SYNC "$TMP/proj"; rc=$?
check "the real run names it too, exits 0 and leaves the file as it was" \
    '[ $rc -eq 0 ] && grep -qxF "  project.mk:4: tools/t2.test.sh" "$TMP/out" && cmp -s "$TMP/proj/project.mk" "$TMP/mk.before" && [ ! -e "$TMP/proj/tools/t2.test.sh" ]'
reclassified 3
printf 'run tools/hook.sh only\n' > "$TMP/proj/project.mk"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project citing nothing it loses gets no such block (must remain allowed)" '[ $rc -eq 0 ] && ! grep -q "cite paths this sync removes" "$TMP/out"'

# The citation scan reads regular tracked files only: a tracked link to /dev/zero or a FIFO never ends
# when read, and one to a file outside the repository is not the project's text. Timed, so a hang is a
# failure and not a stalled suite (rc 124).
timed_sync() {  # <sync args...>: SYNC under a 60 s bound
    python3 -c 'import subprocess, sys
try:
    r = subprocess.run(sys.argv[1:], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
except subprocess.TimeoutExpired:
    sys.exit(124)
sys.stdout.buffer.write(r.stdout)
sys.exit(r.returncode)' "$TMP/skel/.skeleton/sync" "$@" >"$TMP/out" 2>&1
}
reclassified 3
mkfifo "$TMP/fifo" && printf 'tools/t2.test.sh\n' > "$TMP/outside.txt"
printf 'guard-tests:\n\tbash tools/t2.test.sh\n' > "$TMP/proj/project.mk"
ln -s /dev/zero "$TMP/proj/zero-link"; ln -s "$TMP/fifo" "$TMP/proj/fifo-link"; ln -s "$TMP/outside.txt" "$TMP/proj/outside-link"
commit_all "$TMP/proj"
timed_sync --preview "$TMP/proj"; rc=$?
check "the preview finishes with tracked links to /dev/zero, a FIFO and an outside file, and still names the regular file citing a removed test" \
    '[ $rc -eq 0 ] && grep -qxF "  project.mk:2: tools/t2.test.sh" "$TMP/out" && ! grep -q "zero-link\|fifo-link\|outside-link" "$TMP/out" && ! grep -q "could not complete" "$TMP/out"'
timed_sync "$TMP/proj"; rc=$?
check "…and so does the real run, leaving the links alone (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qxF "  project.mk:2: tools/t2.test.sh" "$TMP/out" && [ -L "$TMP/proj/zero-link" ] && [ -L "$TMP/proj/outside-link" ]'

# The list follows the lock walk's own decision: a skeleton-only file the project edited is kept, so a
# reference to it is no reference to a removed path; a file name holding a colon prints whole.
reclassified 3
printf 'edited\n' > "$TMP/proj/tools/t3.test.sh"
printf 'bash tools/t2.test.sh\nbash tools/t3.test.sh\n' > "$TMP/proj/we:ird.mk"
commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"; rc=$?
check "a reference to an edited, so kept, skeleton-only file is not listed; one to a removed file is, under a name holding a colon" \
    '[ $rc -eq 0 ] && grep -qxF "  we:ird.mk:1: tools/t2.test.sh" "$TMP/out" && ! grep -q "tools/t3.test.sh$" "$TMP/out" && grep -q "check it belongs to may go red" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "…and the real run lists the same and keeps the edited file (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qxF "  we:ird.mk:1: tools/t2.test.sh" "$TMP/out" && ! grep -q "we:ird.mk:2" "$TMP/out" && grep -qx edited "$TMP/proj/tools/t3.test.sh"'

# AGENTS.md is scanned outside its skeleton block only, line numbers kept: § Project and a tail are the
# project's, the block is not.
reclassified 3
printf '# AGENTS.md\n\n## Project\n\nRun tools/t2.test.sh before pushing.\n\n<!-- skeleton:begin -->\n## Rules\n\nsee tools/t2.test.sh\n<!-- skeleton:end -->\n\ntail: tools/t1.test.sh\n' > "$TMP/proj/AGENTS.md"
commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"; rc=$?
check "AGENTS.md: a § Project line and a tail citing removed suites are named with their own line numbers, the skeleton block's citation is not" \
    '[ $rc -eq 0 ] && grep -qxF "  AGENTS.md:5: tools/t2.test.sh" "$TMP/out" && grep -qxF "  AGENTS.md:13: tools/t1.test.sh" "$TMP/out" && ! grep -q "AGENTS.md:10:" "$TMP/out"'

# A template copy has no lock: the skeleton's own files in it, owned and about to be overwritten, are not the
# project's references; its own files still are.
make_skeleton
printf 'see tools/t1.test.sh\n' > "$TMP/skel/docs/guide.md"
printf 'suite\n' > "$TMP/skel/tools/t1.test.sh"
printf 'skeleton-only tools/*.test.sh\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
make_project; git -C "$TMP/skel" archive HEAD | tar -xf - -C "$TMP/proj"
printf 'guard-tests:\n\tbash tools/t1.test.sh\n' > "$TMP/proj/project.mk"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a template copy: the project's own file citing a removed test is named, the skeleton's owned guide is not" \
    '[ $rc -eq 0 ] && grep -qxF "  project.mk:2: tools/t1.test.sh" "$TMP/out" && ! grep -q "docs/guide.md:" "$TMP/out" && [ ! -e "$TMP/proj/tools/t1.test.sh" ]'

# A template copy holds many skeleton-only files: past the listing limit the sync prints the one summary
# and no per-file line; a few are still named (the cases above), summary after them.
make_skeleton
mkdir -p "$TMP/skel/docs/hist"
for i in $(seq 1 25); do printf 'h%s\n' "$i" > "$TMP/skel/docs/hist/h$i.md"; done
printf 'skeleton-only docs/hist/\n' >> "$TMP/skel/.skeleton/manifest"; commit_all "$TMP/skel"
make_project; mkdir -p "$TMP/proj/docs/hist"; for i in $(seq 1 25); do printf 'h%s\n' "$i" > "$TMP/proj/docs/hist/h$i.md"; done; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a template copy holding 25 skeleton-only files: all removed, one summary line, no per-file line" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/docs/hist/h25.md" ] && grep -qx "sync: removed 25 skeleton-only file(s) .*" "$TMP/out" && ! grep -q "removed a skeleton-only file" "$TMP/out"'

# The lock walk is linear in the lock: counted as the sync's own trace lines, never timed.
# A family of 1, 101 and 201 files (never 0: a manifest glob that matches no file is a refused sync, and
# a refused one traces nothing comparable): a constant per-file cost makes the 200 added files cost twice
# what the first 100 do, a nested membership loop makes them cost four times.
trace_lines() {  # <n>: the xtrace line count of the first sync after n files became skeleton-only, or "failed"
    reclassified "$1"
    bash -x "$TMP/skel/.skeleton/sync" "$TMP/proj" 2>"$TMP/trace" >/dev/null || { echo failed; return; }
    wc -l < "$TMP/trace" | tr -d ' '
}
t0=$(trace_lines 1); t1=$(trace_lines 101); t2=$(trace_lines 201)
check "each of the three traced syncs succeeded ($t0, $t1, $t2)" 'case "$t0$t1$t2" in *failed*|"") false ;; *) true ;; esac'
check "the lock walk's cost is linear in the reclassified paths: 200 more files cost under 2.1 times what 100 more cost ($t0, $t1, $t2 trace lines for 1, 101, 201)" \
    '[ $(( (t2 - t0) * 10 )) -lt $(( (t1 - t0) * 21 )) ] && [ "$t1" -gt "$t0" ]'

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
template_copy; SYNC --preview "$TMP/proj"; rc=$?
check "a lockless template copy's preview lists what the real sync would delete" \
    '[ $rc -eq 0 ] && grep -qxF "  would delete: docs/hist.md (skeleton-only, never shipped to projects)" "$TMP/out" && grep -qxF "  would delete: docs/log/a.md (skeleton-only, never shipped to projects)" "$TMP/out" && ! grep -qF "docs/log/0001-x.md" "$TMP/out" && untouched'
template_copy; printf 'edited\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"
check "a lockless edited copy's preview says it would keep it" \
    'grep -qxF "  would keep: docs/hist.md (skeleton-only path, the project'"'"'s own file: it matches no version the skeleton shipped)" "$TMP/out" && ! grep -qF "would delete: docs/hist.md" "$TMP/out" && untouched'
template_copy; SYNC "$TMP/proj"; rc=$?
check "a lockless template copy syncs" '[ $rc -eq 0 ]'
check "its byte-identical copy of the skeleton's history is deleted" '[ ! -e "$TMP/proj/docs/hist.md" ] && [ ! -e "$TMP/proj/docs/log/a.md" ]'
check "and the sync says which it removed" 'grep -q "docs/hist.md" "$TMP/out"'
check "a project's own file on a skeleton-only path stays (must remain allowed)" 'grep -qx mine "$TMP/proj/docs/log/0001-x.md"'
template_copy; printf 'edited\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "an edited copy on a template copy stays (must remain allowed)" 'grep -qx edited "$TMP/proj/docs/hist.md"'
check "and is printed as the project's own, matching no version the skeleton shipped" 'grep -q "kept docs/hist.md: the project.s own file — it matches no version the skeleton shipped" "$TMP/out"'

# The Maestro config is held by Maestro, not shipped: `.maestro.yml` is skeleton-only. An unlocked project's
# unmodified copy (the unfilled template) is removed, an edited or filled one is kept and said so on every sync,
# an absent file stays absent; each through preview, sync and --check.
held_skeleton() {
    make_skeleton
    printf 'skeleton-only .maestro.yml\n' >> "$TMP/skel/.skeleton/manifest"
    printf 'version: 1\n# template\n' > "$TMP/skel/.maestro.yml"; commit_all "$TMP/skel"
    make_project
}
held_check() { (cd "$TMP/proj" && .skeleton/sync --check >"$TMP/check.out" 2>&1); }
held_skeleton; printf 'version: 1\n# template\n' > "$TMP/proj/.maestro.yml"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"; rc=$?
check "an untouched .maestro.yml: the preview says it would delete it" \
    '[ $rc -eq 0 ] && grep -qxF "  would delete: .maestro.yml (skeleton-only, never shipped to projects)" "$TMP/out" && untouched'
SYNC "$TMP/proj"; rc=$?
check "an untouched .maestro.yml: the sync removes it" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/.maestro.yml" ]'
held_check; rc=$?
check "an untouched .maestro.yml: --check is green after the sync" '[ $rc -eq 0 ]'
held_skeleton; printf 'version: 1\nproject: mine\n' > "$TMP/proj/.maestro.yml"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"; rc=$?
check "an edited .maestro.yml: the preview says it would keep it (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qF "  would keep: .maestro.yml" "$TMP/out" && ! grep -qF "would delete: .maestro.yml" "$TMP/out" && untouched'
SYNC "$TMP/proj"; rc=$?
check "an edited .maestro.yml: the sync keeps it and prints a kept line (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qx "project: mine" "$TMP/proj/.maestro.yml" && grep -q "kept .maestro.yml: " "$TMP/out"'
commit_all "$TMP/proj"; SYNC "$TMP/proj"
check "an edited .maestro.yml: the next sync prints the kept line again" 'grep -q "kept .maestro.yml: " "$TMP/out"'
held_check; rc=$?
check "an edited .maestro.yml: --check is green (must remain allowed)" '[ $rc -eq 0 ]'
held_skeleton
SYNC --preview "$TMP/proj"; rc=$?
check "no .maestro.yml: the preview names nothing for it" '[ $rc -eq 0 ] && ! grep -qF ".maestro.yml" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "no .maestro.yml: the sync seeds none" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/.maestro.yml" ]'
held_check; rc=$?
check "no .maestro.yml: --check is green" '[ $rc -eq 0 ]'

# A LOCKED project: synced while `.maestro.yml` was seeded, then the skeleton makes it and its mirror
# skeleton-only; the lock walk removes an untouched copy and keeps an edited one, with the kept line.
locked_held() {
    make_skeleton
    printf 'seeded .maestro.yml\n' >> "$TMP/skel/.skeleton/manifest"
    mkdir -p "$TMP/skel/.skeleton/seeded"
    printf 'version: 1\n# template\n' > "$TMP/skel/.maestro.yml"; cp "$TMP/skel/.maestro.yml" "$TMP/skel/.skeleton/seeded/maestro.yml"
    commit_all "$TMP/skel"
    make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
    sed -i.bak 's|^seeded .maestro.yml$|skeleton-only .maestro.yml\nskeleton-only .skeleton/seeded/maestro.yml|' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"
    commit_all "$TMP/skel"
}
locked_held
check "a locked project got the seeded .maestro.yml and the mirror before the switch" '[ -f "$TMP/proj/.maestro.yml" ] && [ -f "$TMP/proj/.skeleton/seeded/maestro.yml" ] && grep -q "maestro" "$TMP/proj/.skeleton/lock"'
SYNC "$TMP/proj"; rc=$?
check "locked, untouched: the sync removes the copy and the old mirror" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/.maestro.yml" ] && [ ! -e "$TMP/proj/.skeleton/seeded/maestro.yml" ]'
held_check; rc=$?
check "locked, untouched: --check is green" '[ $rc -eq 0 ]'
locked_held; printf 'version: 1\nproject: mine\n' > "$TMP/proj/.maestro.yml"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "locked, edited: the sync keeps the file and prints a kept line (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qx "project: mine" "$TMP/proj/.maestro.yml" && grep -q "kept .maestro.yml: " "$TMP/out"'
held_check; rc=$?
check "locked, edited: --check is green (must remain allowed)" '[ $rc -eq 0 ]'

# Two skeleton-only entries matching one file (a directory and a file under it,
# the same file twice) queue it once: one preview line, and a real sync that
# removes it without failing on a second rm.
make_skeleton
printf 'skeleton-only docs/hist.md\nskeleton-only docs/hist.md\nskeleton-only docs/log/\nskeleton-only docs/log/a.md\n' >> "$TMP/skel/.skeleton/manifest"
mkdir -p "$TMP/skel/docs/log"; printf 'h\n' > "$TMP/skel/docs/hist.md"; printf 'l\n' > "$TMP/skel/docs/log/a.md"
commit_all "$TMP/skel"
template_copy; SYNC --preview "$TMP/proj"; rc=$?
check "overlapping skeleton-only entries: the preview lists each file once" \
    '[ $rc -eq 0 ] && [ "$(grep -c "would delete: docs/log/a.md" "$TMP/out")" = 1 ] && [ "$(grep -c "would delete: docs/hist.md" "$TMP/out")" = 1 ] && untouched'
template_copy; SYNC "$TMP/proj"; rc=$?
check "…and the real sync exits 0 and removes both" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/docs/log/a.md" ] && [ ! -e "$TMP/proj/docs/hist.md" ]'

# A template copy made at an older skeleton commit holds bytes the source has
# since moved past: any version the skeleton shipped goes, a project's own edit
# matching none stays.
make_skeleton
printf 'skeleton-only docs/hist.md\n' >> "$TMP/skel/.skeleton/manifest"
printf 'h\n' > "$TMP/skel/docs/hist.md"; commit_all "$TMP/skel"
printf 'h2\n' > "$TMP/skel/docs/hist.md"; commit_all "$TMP/skel"
make_project; mkdir -p "$TMP/proj/docs"; printf 'h\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"
check "an older-version copy's preview says it would delete it" 'grep -qxF "  would delete: docs/hist.md (skeleton-only, never shipped to projects)" "$TMP/out" && untouched'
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
"$TMP/shallow/.skeleton/sync" --preview "$TMP/proj" >"$TMP/out" 2>&1
check "a shallow checkout's preview says the history scan was incomplete, not that no version matched" \
    'grep -qF "  would keep: docs/hist.md (the skeleton checkout is shallow" "$TMP/out" && ! grep -qF "matches no version" "$TMP/out" && untouched'
"$TMP/shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1
check "a shallow checkout keeps a copy it cannot place" '[ -f "$TMP/proj/docs/hist.md" ]'
check "and says the history scan was incomplete, not that no version matched" 'grep -q "kept docs/hist.md: .*shallow.*history scan was incomplete.*clone the skeleton fully and sync again" "$TMP/out" && ! grep -q "matches no version" "$TMP/out"'
rm -rf "$TMP/shallow"
make_project; mkdir -p "$TMP/proj/docs"; printf 'h\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a full checkout deletes that same copy (must remain allowed)" '[ ! -e "$TMP/proj/docs/hist.md" ]'

# A skeleton-only path the ledger retires as seeded is the project's: never deleted, though it holds skeleton bytes.
make_skeleton
printf 'skeleton-only docs/hist.md\n' >> "$TMP/skel/.skeleton/manifest"
printf 'h\n' > "$TMP/skel/docs/hist.md"
printf '# header\n\nold-hist seeded docs/hist.md\n' > "$TMP/skel/.skeleton/retired"; commit_all "$TMP/skel"
make_project; mkdir -p "$TMP/proj/docs"; printf 'h\n' > "$TMP/proj/docs/hist.md"; commit_all "$TMP/proj"
SYNC --preview --retire old-hist "$TMP/proj"; rc=$?
check "a seeded-ledger skeleton-only path: the preview prints no skeleton-only line, and still the would retire line" \
    '[ $rc -eq 0 ] && ! grep -qF "docs/hist.md (skeleton-only" "$TMP/out" && grep -qF "would retire: docs/hist.md" "$TMP/out" && untouched'
SYNC --retire old-hist "$TMP/proj"; rc=$?
check "and the real sync keeps the file" '[ $rc -eq 0 ] && grep -qx h "$TMP/proj/docs/hist.md" && ! grep -qF "removed a skeleton-only file" "$TMP/out"'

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
    check "the project holds .skeleton/LICENSE, byte for byte the skeleton's LICENSE" \
        'cmp -s "$ROOT/LICENSE" "$TMP/proj/.skeleton/LICENSE"'
    check "…and none of the root LICENSE, CONTRIBUTING.md or SECURITY.md" \
        '[ ! -e "$TMP/proj/LICENSE" ] && [ ! -e "$TMP/proj/CONTRIBUTING.md" ] && [ ! -e "$TMP/proj/SECURITY.md" ]'

    # A lockless project tracking the skeleton's own copies loses them; one with
    # its own LICENSE keeps it.
    make_project
    for f in LICENSE CONTRIBUTING.md SECURITY.md; do cp "$TMP/real/$f" "$TMP/proj/$f"; done
    commit_all "$TMP/proj"
    "$TMP/real/.skeleton/sync" ${answers[@]+"${answers[@]}"} "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "a template copy's LICENSE, CONTRIBUTING.md and SECURITY.md are deleted, each named" \
        '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/LICENSE" ] && [ ! -e "$TMP/proj/CONTRIBUTING.md" ] && [ ! -e "$TMP/proj/SECURITY.md" ] && grep -qx "sync: removed a skeleton-only file, never shipped to projects: LICENSE" "$TMP/out" && grep -qx "sync: removed a skeleton-only file, never shipped to projects: CONTRIBUTING.md" "$TMP/out" && grep -qx "sync: removed a skeleton-only file, never shipped to projects: SECURITY.md" "$TMP/out"'
    make_project
    printf 'Proprietary, all rights reserved.\n' > "$TMP/proj/LICENSE"; commit_all "$TMP/proj"
    "$TMP/real/.skeleton/sync" ${answers[@]+"${answers[@]}"} "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
    check "a project's own LICENSE is kept and printed as its own (must remain allowed)" \
        '[ $rc -eq 0 ] && grep -qx "Proprietary, all rights reserved." "$TMP/proj/LICENSE" && grep -q "^sync: kept LICENSE: the project'"'"'s own file" "$TMP/out"'
fi

# The shipped notice is a byte copy of the root file.
if is_skeleton "$ROOT"; then
    check "LICENSE is the MIT text, copyright OSS Ventures" \
        '[ "$(sed -n 1p "$ROOT/LICENSE")" = "MIT License" ] && grep -qx "Copyright (c) 2026 OSS Ventures" "$ROOT/LICENSE"'
    check ".skeleton/LICENSE is byte for byte LICENSE" 'cmp -s "$ROOT/LICENSE" "$ROOT/.skeleton/LICENSE"'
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
    check "the real manifest holds the Maestro config and its mirror skeleton-only, with no retirement entry" \
        'grep -qx "skeleton-only .maestro.yml" "$ROOT/.skeleton/manifest" && grep -qx "skeleton-only .skeleton/seeded/maestro.yml" "$ROOT/.skeleton/manifest" && ! grep -q "maestro.yml" "$ROOT/.skeleton/retired" && cmp -s "$ROOT/.maestro.yml" "$ROOT/.skeleton/seeded/maestro.yml"'
    check "every tracked skeleton file is in the manifest${stray:+ (missing: $stray)}" '[ -z "$stray" ]'
    check "the skeleton's .gitignore, its required block included, ignores none of its tracked files" \
        '[ -z "$(git -C "$ROOT" ls-files -ci --exclude-standard)" ]'
fi


sync_test_done
