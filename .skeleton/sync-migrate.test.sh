#!/bin/bash
# project.json schema migration — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-migrate.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (project.json schema migration)"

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


# A features block that answered every module the catalogue held before its last one: the sync stops
# on the question of that module, and never on the schema. The real features CLI, catalogue and
# agents-block run here; settings-merge is a stub that understands --features.
write_flagged_settings_stub() {  # <dir>
    cat > "$1/settings-merge" <<'EOF'
#!/bin/bash
check=0
while [ $# -gt 2 ]; do
    case "$1" in --check) check=1; shift ;; --features|--lift) shift 2 ;; *) break ;; esac
done
if [ "$check" = 1 ]; then grep -q '"required"' "$2" && exit 0; echo "missing: required"; exit 1; fi
cat "$2"; grep -q '"required"' "$2" || echo '"required"'
EOF
    chmod +x "$1/settings-merge"
}
make_features_skeleton() {
    make_gen_skeleton
    local s=$TMP/skel
    cp "$ROOT/.skeleton/features" "$ROOT/.skeleton/catalogue.json" "$ROOT/.skeleton/agents-block" "$s/.skeleton/"
    chmod +x "$s/.skeleton/agents-block" "$s/.skeleton/features"
    write_flagged_settings_stub "$s/.skeleton"
    commit_all "$s"
}
CAT_REAL=$ROOT/.skeleton/catalogue.json
LAST=$(python3 -I -c 'import json,sys; print(list(json.load(open(sys.argv[1]))["modules"])[-1])' "$CAT_REAL")
# write_block <file> <python applied to b, the block of every module but the last>
write_block() {
    python3 -I - "$CAT_REAL" "$1" "$2" <<'PY'
import json, sys
mods = json.load(open(sys.argv[1]))["modules"]
b = {s: {"on": True, "rev": m["rev"]} for s, m in mods.items()}
del b[list(b)[-1]]
exec(sys.argv[3])
cfg = {"version": 3, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}, "features": b}
open(sys.argv[2], "w").write(json.dumps(cfg, indent=2) + "\n")
PY
}
python3 -I -c 'import json,sys; print(json.dumps({s: True for s in json.load(open(sys.argv[1]))["modules"]}))' "$CAT_REAL" > "$TMP/all-answers.json"
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" ""; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a block that answered every module but the newest stops the sync on that module question" \
    '[ $rc -ne 0 ] && grep -q "have no answer" "$TMP/out" && grep -qF "$LAST (new)" "$TMP/out" && grep -qF "[nouveau] $LAST" "$TMP/out" && ! grep -q "not valid schema" "$TMP/out"'
check "and that sync wrote nothing" 'untouched && [ ! -e "$TMP/proj/wf" ]'
SYNC --preview --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "a preview with answers over every module lists what the sync would write" \
    '[ $rc -eq 0 ] && grep -q "would write: .skeleton/project.json" "$TMP/out" && untouched'
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "the sync with answers over every module goes through" '[ $rc -eq 0 ]'
check "and the block then names every module at the catalogue rev, as the answers say" \
    'python3 -I -c "
import json, sys
mods = json.load(open(sys.argv[1]))[\"modules\"]
want = {s: {\"on\": v, \"rev\": mods[s][\"rev\"]} for s, v in json.load(open(sys.argv[3])).items()}
sys.exit(0 if json.load(open(sys.argv[2]))[\"features\"] == want else 1)" "$CAT_REAL" "$TMP/proj/.skeleton/project.json" "$TMP/all-answers.json"'
CHECK; rc=$?
check "--check is clean after that sync" '[ $rc -eq 0 ]'

# What stays refused: an unknown module beside the partial block.
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" 'b["zzz"] = {"on": True, "rev": 1}'; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a block naming an unknown module is still refused as an invalid schema, and nothing is written" \
    '[ $rc -ne 0 ] && grep -q "not valid schema v1, v2 or v3" "$TMP/out" && grep -q "unknown module" "$TMP/out" && untouched'

# A module turned off while the config still holds the block it owns: refused before any write, by the sync and by its preview.
RT_PROJECT='{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["production"], "required_jobs": ["tag verdict"]}}'
write_tags_answers() {  # <file> <true|false> — every module on, release-tags as asked
    python3 -I -c 'import json,sys; print(json.dumps({s: s != "release-tags" or sys.argv[3] == "true" for s in json.load(open(sys.argv[1]))["modules"]}))' "$CAT_REAL" "$1" "$2" > "$1"
}
write_tags_answers "$TMP/tags-off.json" false; write_tags_answers "$TMP/tags-on.json" true
tags_project() {  # <the project.json text>
    make_features_skeleton; make_project
    mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$1" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
}
tags_project "$RT_PROJECT"
SYNC --features-from "$TMP/tags-off.json" --retire module-release-tags "$TMP/proj"; rc=$?
check "release-tags answered off beside a release_tags block refuses the sync, naming both remedies, and writes nothing" \
    '[ $rc -ne 0 ] && grep -qF "answer \`release-tags\` on" "$TMP/out" && grep -qF "remove the \`release_tags\` block" "$TMP/out" && untouched'
SYNC --preview --features-from "$TMP/tags-off.json" --retire module-release-tags "$TMP/proj"; rc=$?
check "…and so does its preview, with the same words" \
    '[ $rc -ne 0 ] && grep -qF "answer \`release-tags\` on" "$TMP/out" && untouched'
tags_project "$RT_PROJECT"
SYNC --features-from "$TMP/tags-on.json" "$TMP/proj"; rc=$?
check "release-tags answered on beside a release_tags block goes through (must remain allowed)" '[ $rc -eq 0 ] && grep -q release_tags "$TMP/proj/.skeleton/project.json"'
commit_all "$TMP/proj"
SYNC --features-from "$TMP/tags-on.json" "$TMP/proj"; rc=$?
check "…and a locked project that already answers on syncs again (must remain allowed)" '[ $rc -eq 0 ] && [ -f "$TMP/proj/.skeleton/lock" ]'
commit_all "$TMP/proj"
SYNC --features-from "$TMP/tags-off.json" --retire module-release-tags "$TMP/proj"; rc=$?
check "a stored on answer, the block and answers turning it off refuse the sync before any write" \
    '[ $rc -ne 0 ] && grep -qF "answer \`release-tags\` on" "$TMP/out" && untouched'
# Hand edit after a sync: the stored answer flipped off beside the block, no sync, then the render path and --check.
python3 -I -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["features"]["release-tags"]["on"]=False; open(p,"w").write(json.dumps(c, indent=2)+"\n")' "$TMP/proj/.skeleton/project.json"
commit_all "$TMP/proj"
(cd "$TMP/proj" && .skeleton/render --template-dir .skeleton/templates --config .skeleton/project.json --output-dir . >"$TMP/out" 2>&1); rc=$?
check "the render path refuses a stored off answer beside a hand-added block, writing nothing" \
    '[ $rc -ne 0 ] && grep -qF "answer \`release-tags\` on" "$TMP/out" && untouched'
CHECK; rc=$?
check "…and sync --check says the same" '[ $rc -ne 0 ] && grep -qF "remove the \`release_tags\` block" "$TMP/out"'
"$TMP/proj/.skeleton/render" migrate --config "$TMP/proj/.skeleton/project.json" >"$TMP/out" 2>&1; rc=$?
check "standalone render migrate refuses the stored off answer beside the block, as render validate does" \
    '[ $rc -ne 0 ] && grep -qF "answer \`release-tags\` on" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "the plain sync, with no answers to apply, refuses it at the migration step, writing nothing" \
    '[ $rc -ne 0 ] && grep -qF "is not valid schema" "$TMP/out" && grep -qF "answer \`release-tags\` on" "$TMP/out" && untouched'
SYNC --features-from "$TMP/tags-on.json" "$TMP/proj"; rc=$?
check "a stored off answer beside the block, answered on in the same sync, goes through (remedy one)" \
    '[ $rc -eq 0 ] && grep -q "\"release-tags\": {" "$TMP/proj/.skeleton/project.json" && python3 -I -c "import json,sys; sys.exit(not json.load(open(sys.argv[1]))[\"features\"][\"release-tags\"][\"on\"])" "$TMP/proj/.skeleton/project.json"'
tags_project "$PH_JSON"
SYNC --features-from "$TMP/tags-off.json" --retire module-release-tags "$TMP/proj"; rc=$?
check "release-tags answered off with no release_tags block goes through (must remain allowed)" '[ $rc -eq 0 ]'

sync_test_done
