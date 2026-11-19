#!/bin/bash
# gitignore, project.json, discarded edits, notices, fields — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-notices.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (gitignore, project.json, discarded edits, notices, fields)"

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
check "a seeded file only the project edited is not listed: its own edits are not news" '! grep -q "tools/config.json" "$TMP/out"'
commit_all "$TMP/proj"
old_cfg=$(git -C "$TMP/skel" rev-parse HEAD)
printf '{"upstream": true}\n' > "$TMP/skel/tools/config.json" && commit_all "$TMP/skel"
new_cfg=$(git -C "$TMP/skel" rev-parse HEAD)
SYNC "$TMP/proj"
check "a seeded file the skeleton changed since the last sync is listed with that change, not the whole-file diff" \
    'grep -qF "diff $old_cfg..$new_cfg -- '"'"'tools/config.json'"'"'" "$TMP/out" && ! grep -qF "show $new_cfg:'"'"'tools/config.json'"'"'" "$TMP/out"'
commit_all "$TMP/proj"
printf 'tweak\n' >> "$TMP/skel/tools/hook.sh" && commit_all "$TMP/skel"
SYNC "$TMP/proj"
check "and not listed again once the skeleton has not changed it since (must remain allowed)" '! grep -q "tools/config.json" "$TMP/out"'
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

# Seeded files and the lock's commit: what still lists a file whole.
# A path that became seeded because the manifest changed, its bytes unchanged.
make_skeleton; make_project
printf 'k=1\n' > "$TMP/skel/extra.cfg" && commit_all "$TMP/skel"
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf 'k=mine\n' > "$TMP/proj/extra.cfg" && commit_all "$TMP/proj"
printf 'seeded extra.cfg\n' >> "$TMP/skel/.skeleton/manifest" && commit_all "$TMP/skel"
new_src=$(git -C "$TMP/skel" rev-parse HEAD)
SYNC "$TMP/proj"
check "a file newly seeded by a manifest change, bytes unchanged, is listed whole when the project holds its own copy" \
    'grep -qF "show $new_src:'"'"'extra.cfg'"'"'" "$TMP/out"'
commit_all "$TMP/proj"
printf 'tweak\n' >> "$TMP/skel/tools/hook.sh" && commit_all "$TMP/skel"
SYNC "$TMP/proj"
check "and not listed again once neither the file nor the manifest changed (must remain allowed)" '! grep -q "extra.cfg" "$TMP/out"'

# A lock naming a commit the skeleton checkout lacks: the whole-file form.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
sed -i.bak 's/^source [0-9a-f]*$/source 0123456789012345678901234567890123456789/' "$TMP/proj/.skeleton/lock" && rm "$TMP/proj/.skeleton/lock.bak"
printf '{"project": true}\n' > "$TMP/proj/tools/config.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a lock commit the skeleton checkout does not hold leaves an edited seeded file listed whole (must remain allowed)" \
    'grep -q "show .*tools/config.json.* | diff - " "$TMP/out"'

# A seeded file kept as a symlink stays listed while the skeleton's copy is unchanged.
make_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
rm "$TMP/proj/tools/config.json" && printf '{}\n' > "$TMP/proj/real.json" && ln -s ../real.json "$TMP/proj/tools/config.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"
check "a seeded symlink stays listed though the skeleton's copy did not change (must remain allowed)" 'grep -q "tools/config.json" "$TMP/out"'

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
check "the notice says fields are matched by name: one kept under another name counts as missing" \
    'grep -qF "matched by name; a field kept under another name counts as missing — rename the line to the skeleton'"'"'s field name" "$TMP/out"'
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


sync_test_done
