#!/bin/bash
# project.json schema refusal — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-migrate.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (project.json schema refusal)"


# --- project.json schema v1 and v2 are refused before any write -----------------------
# The renderer refuses them (`render migrate`, the sync's v3 validator, through `_check_version`); the sync
# wraps its message and writes nothing. The hand edit is in the message, so the file is the project's to fix.
V1_LANE='{"version": 1, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}], "implementer": [{"run": ["x"]}], "opencode": [], "referee": []}}, "command_permissions": {"test": ["make test"]}}'
V2_FILLED='{"version": 2, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}}'
V2_EDITED='{"version": 2, "toolchain": {"profiles": {"base": [{"name": "Our own install", "run": ["make ours"]}]}}}'
V2_MSG='`version` 2 predates schema 3: set `version` to 3; nothing else changes'
V1_MSG='delete the top-level `command_permissions`, and the profiles `implementer`, `opencode` and `referee` from `toolchain.profiles`, then set `version` to 3'
REFUSED='is refused by the schema; nothing was written'
# refused_project <name> <json> — a project holding that file, committed.
refused_project() {
    make_gen_skeleton; make_project
    mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$2" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
}
refused_project v1 "$V1_LANE"
SYNC "$TMP/proj"; rc=$?
check "a sync of a project holding a v1 file is refused with the hand edit, naming no skeleton commit" \
    '[ $rc -ne 0 ] && grep -qF "$REFUSED" "$TMP/out" && grep -qF "$V1_MSG" "$TMP/out" && ! grep -q "[0-9a-f]\{40\}" "$TMP/out"'
check "…and nothing was written, the file untouched" \
    'untouched && [ ! -e "$TMP/proj/wf" ] && [ ! -e "$TMP/proj/.skeleton/lock" ] && grep -q "\"version\": 1" "$TMP/proj/.skeleton/project.json"'
SYNC --preview "$TMP/proj"; rc=$?
check "…and so is its preview, with the same words" '[ $rc -ne 0 ] && grep -qF "$V1_MSG" "$TMP/out" && untouched'
refused_project v2 "$V2_FILLED"
SYNC "$TMP/proj"; rc=$?
check "a sync of a project holding a v2 file is refused with the one-line hand edit" \
    '[ $rc -ne 0 ] && grep -qF "$REFUSED" "$TMP/out" && grep -qF "$V2_MSG" "$TMP/out" && untouched && [ ! -e "$TMP/proj/wf" ]'
refused_project v2shards '{"version": 2, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["lint"]}]}'
SYNC "$TMP/proj"; rc=$?
check "a v2 file already holding shards gets the version refusal alone, not an unknown-key message, and nothing is written" \
    '[ $rc -ne 0 ] && grep -qF "$V2_MSG" "$TMP/out" && ! grep -q "unknown key" "$TMP/out" && untouched && [ ! -e "$TMP/proj/wf" ]'
refused_project v3shards '{"version": 3, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["lint"]}]}'
SYNC "$TMP/proj"; rc=$?
check "…while the same file at version 3 syncs (must remain allowed)" '[ $rc -eq 0 ] && [ -f "$TMP/proj/wf/a.yml" ]'
refused_project v4 '{"version": 4, "toolchain": {"profiles": {"base": []}}}'
SYNC "$TMP/proj"; rc=$?
check "a version other than 3 keeps the plain integer message" \
    '[ $rc -ne 0 ] && grep -qF "must be the integer 3" "$TMP/out" && ! grep -q "predates" "$TMP/out" && untouched'
refused_project extra '{"version": 3, "toolchain": {"profiles": {"base": []}}, "extra": 1}'
SYNC "$TMP/proj"; rc=$?
check "a v3 file with an unknown top-level key is refused, naming it" \
    '[ $rc -ne 0 ] && grep -qF "$REFUSED" "$TMP/out" && grep -q "extra" "$TMP/out"'
check "and nothing was written, the file untouched" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ]'

# The signed docs_check exception is retired: a v3 file still holding the block is refused by name, before any write.
DOCS_MSG='unknown key `docs_check`: the signed `AGENTS.md` ceiling exception is retired: delete the `docs_check` block; nothing else changes (docs/project-json.md § The `AGENTS.md` ceilings)'
refused_project docs '{"version": 3, "toolchain": {"profiles": {"base": []}}, "docs_check": {"root_max": 65536, "outside_max": 40000, "reason": "long project", "accepted_by": "Joyd", "accepted_on": "2026-10-26"}}'
SYNC "$TMP/proj"; rc=$?
check "a sync of a project still holding a docs_check block is refused in the retired-key words" \
    '[ $rc -ne 0 ] && grep -qF "$REFUSED" "$TMP/out" && grep -qF "$DOCS_MSG" "$TMP/out"'
check "…and nothing was written: git status clean, no lock, no workflow" \
    '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/.skeleton/lock" ] && [ ! -e "$TMP/proj/wf" ]'
SYNC --preview "$TMP/proj"; rc=$?
check "…and so is its preview, with the same words" '[ $rc -ne 0 ] && grep -qF "$DOCS_MSG" "$TMP/out" && untouched'
refused_project docsv2 '{"version": 2, "toolchain": {"profiles": {"base": []}}, "docs_check": {"root_max": 65536, "outside_max": 40000, "reason": "r", "accepted_by": "Joyd", "accepted_on": "2026-10-26"}}'
SYNC "$TMP/proj"; rc=$?
check "a v2 file holding the block gets the version message, not the retired-key one" \
    '[ $rc -ne 0 ] && grep -qF "$V2_MSG" "$TMP/out" && ! grep -qF "is retired" "$TMP/out" && untouched'
refused_project docsgone '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
SYNC "$TMP/proj"; rc=$?
check "…while the same v3 file without the block syncs (must remain allowed)" '[ $rc -eq 0 ] && [ -f "$TMP/proj/.skeleton/lock" ]'

# The sync names a retired group before it reads the config: a v1 project holding one is told the group first,
# and `--retire` then meets the v1 refusal. Nothing is written either way.
make_gen_skeleton
printf 'owned tools/old.sh\n' >> "$TMP/skel/.skeleton/manifest"; printf 'a\n' > "$TMP/skel/tools/old.sh"; commit_all "$TMP/skel"
make_project; SYNC "$TMP/proj"; commit_all "$TMP/proj"
git -C "$TMP/skel" rm -q tools/old.sh
sed -i.bak '/tools\/old.sh/d' "$TMP/skel/.skeleton/manifest" && rm "$TMP/skel/.skeleton/manifest.bak"
printf '# header\n\ng owned tools/old.sh\n' > "$TMP/skel/.skeleton/retired"; commit_all "$TMP/skel"
printf '%s\n' "$V1_LANE" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v1 project holding a retired group is told the group first, with its flag, nothing written" \
    '[ $rc -ne 0 ] && grep -q "g: tools/old.sh" "$TMP/out" && grep -q -- "--retire g" "$TMP/out" && ! grep -qF "$V1_MSG" "$TMP/out" && untouched'
SYNC --retire g "$TMP/proj"; rc=$?
check "…and with --retire the same project meets the v1 refusal, nothing written" \
    '[ $rc -ne 0 ] && grep -qF "$V1_MSG" "$TMP/out" && untouched && [ -f "$TMP/proj/tools/old.sh" ]'

# --check names a v2 file the same way and writes nothing; a v3 project is green.
make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; commit_all "$TMP/proj"
CHECK; rc=$?
check "--check is green on a v3 project (must remain allowed)" '[ $rc -eq 0 ]'
printf '%s\n' "$V2_FILLED" > "$TMP/proj/.skeleton/project.json"
CHECK; rc=$?
check "--check on a project whose file went back to v2 fails with the same text" \
    '[ $rc -ne 0 ] && grep -qF "$V2_MSG" "$TMP/out" && [ "$(git -C "$TMP/proj" status --porcelain)" = " M .skeleton/project.json" ]'
git -C "$TMP/proj" checkout -q -- .skeleton/project.json

# A template copy whose project.json the project edited is kept as its own, and so refused at v2; an untouched
# file of an older skeleton commit is the skeleton's, and the seed replaces it before the refusal could speak.
make_gen_skeleton
printf '%s\n' "$V2_FILLED" > "$TMP/skel/.skeleton/project.json"; commit_all "$TMP/skel"
rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"
git -C "$TMP/skel" archive HEAD | tar -xf - -C "$TMP/proj"; git_q "$TMP/proj" init -q; commit_all "$TMP/proj"
printf '%s\n' "$PH_JSON" > "$TMP/skel/.skeleton/project.json"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "an untouched older skeleton v2 file in a template copy is replaced by the seed, exit 0 (must remain allowed)" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/seeded/project.json" "$TMP/proj/.skeleton/project.json" && grep -q "replaced by the seed" "$TMP/out"'
rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"
git -C "$TMP/skel" archive HEAD | tar -xf - -C "$TMP/proj"; git_q "$TMP/proj" init -q
printf '%s\n' "$V2_EDITED" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a template copy whose v2 project.json the project edited is refused with the hand edit, nothing written" \
    '[ $rc -ne 0 ] && grep -qF "$V2_MSG" "$TMP/out" && untouched && [ ! -e "$TMP/proj/.skeleton/lock" ]'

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
mkdir -p "$TMP/proj/.skeleton" && printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["all"]}]}' > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v3 file with a shard naming all is refused, nothing written" \
    '[ $rc -ne 0 ] && grep -q "shards\[0\].targets\[0\]" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/wf" ]'

make_gen_skeleton; make_project
mkdir -p "$TMP/proj/wf" "$TMP/proj/.skeleton" && printf 'name: a\nsteps: our own toolchain\n' > "$TMP/proj/wf/a.yml"
printf '%s\n' "$V1_LANE" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--adopt-rendered with a v1 file is refused before adopting anything, with the hand edit" \
    '[ $rc -ne 0 ] && grep -qF "$V1_MSG" "$TMP/out" && untouched && grep -q "our own toolchain" "$TMP/proj/wf/a.yml"'
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --adopt-rendered "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…while --adopt-rendered with a v3 file adopts what it renders (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/wf/a.yml" && grep -qxF "sync: wf/a.yml: hand-kept, replaced by what .skeleton/project.json renders" "$TMP/out"'


make_gen_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "an absent project.json is seeded as v3," \
    '[ $rc -eq 0 ] && grep -q "\"version\": 3" "$TMP/proj/.skeleton/project.json"'
commit_all "$TMP/proj"
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json" && RERENDER && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a v3 project syncs with no project.json line and no change to it" \
    '[ $rc -eq 0 ] && ! grep -q "project.json" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain -- .skeleton/project.json)" ]'

make_gen_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton" "$TMP/elsewhere-pj" && printf '%s\n' "$FILLED_JSON" > "$TMP/elsewhere-pj/project.json"
ln -s ../../elsewhere-pj/project.json "$TMP/proj/.skeleton/project.json" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlinked project.json is refused before anything is written, the target untouched" \
    '[ $rc -ne 0 ] && grep -q symlink "$TMP/out" && [ "$(cat "$TMP/elsewhere-pj/project.json")" = "$FILLED_JSON" ]'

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
    '[ $rc -ne 0 ] && grep -q "have no answer" "$TMP/out" && grep -qF "$LAST (new)" "$TMP/out" && grep -qF "[nouveau] $LAST" "$TMP/out" && ! grep -q "refused by the schema" "$TMP/out"'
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

# The preview says whether the seed is used apart from whether the file is written: a project's own v3 file that
# the module answers rewrite is written, and the seed is not used, as the real sync does.
make_features_skeleton
rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"
git -C "$TMP/skel" archive HEAD | tar -xf - -C "$TMP/proj"; git_q "$TMP/proj" init -q
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --preview --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "the preview of a project-owned file the module answers rewrite says it would write it, not keep it, and that the seed is not used" \
    '[ $rc -eq 0 ] && grep -q "would write: .skeleton/project.json (the module answers recorded)" "$TMP/out" && ! grep -q "would keep: .skeleton/project.json" "$TMP/out" && grep -q "note: .skeleton/project.json is the project.s own.*the seed is not used" "$TMP/out" && untouched'
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "…as the real sync does: the answers recorded, the project's own steps kept, the seed not used" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/.skeleton/project.json" && grep -q "\"features\"" "$TMP/proj/.skeleton/project.json" && grep -q "kept .skeleton/project.json as the project.s own (the seed was not used" "$TMP/out"'

# What stays refused: an unknown module beside the partial block.
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" 'b["zzz"] = {"on": True, "rev": 1}'; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a block naming an unknown module is still refused by the schema, and nothing is written" \
    '[ $rc -ne 0 ] && grep -q "is refused by the schema" "$TMP/out" && grep -q "unknown module" "$TMP/out" && untouched'

# The retired `previews` module: a stale answer or a stale `preview` block is refused with the hand edit, naming
# where it went and why, never as a cryptic unknown key; a project holding neither syncs clean.
PV_MSG='docs/decisions/2026-11-25-previews-removed.md'
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" 'b["previews"] = {"on": False, "rev": 2}'; commit_all "$TMP/proj"
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "a stale previews answer in features is refused, naming the answer to delete and where the module went, and nothing is written" \
    '[ $rc -ne 0 ] && grep -qF "retired module \`previews\`" "$TMP/out" && grep -qF "delete the \`previews\` answer from \`features\`" "$TMP/out" && grep -qF "$PV_MSG" "$TMP/out" && ! grep -qF "oss-maestro" "$TMP/out" && untouched'
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" ""
python3 -I -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["preview"]={}; open(p,"w").write(json.dumps(c, indent=2)+"\n")' "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "a stale preview block in project.json is refused, naming the block to delete and where the module went, and nothing is written" \
    '[ $rc -ne 0 ] && grep -qF "unknown key \`preview\`" "$TMP/out" && grep -qF "delete the \`preview\` block" "$TMP/out" && grep -qF "$PV_MSG" "$TMP/out" && ! grep -qF "oss-maestro" "$TMP/out" && untouched'
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" 'b["previews"] = {"on": True, "rev": 2}'
python3 -I -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["preview"]={}; open(p,"w").write(json.dumps(c, indent=2)+"\n")' "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "a project holding both the block and the answer is told, on the first refusal, to delete both" \
    '[ $rc -ne 0 ] && grep -qF "delete the \`preview\` block, and the \`previews\` answer from \`features\`" "$TMP/out" && untouched'
make_features_skeleton; make_project
mkdir -p "$TMP/proj/.skeleton"; write_block "$TMP/proj/.skeleton/project.json" ""; commit_all "$TMP/proj"
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "the retired previews module's English and French messages name the decision file and no private repository" \
    'python3 -I -c '"'"'import importlib.util,sys; sp=importlib.util.spec_from_file_location("rf", sys.argv[1]); m=importlib.util.module_from_spec(sp); sp.loader.exec_module(m); sys.exit(0 if all("docs/decisions/2026-11-25-previews-removed.md" in t and "oss-maestro" not in t for t in m.RETIRED_MODULES["previews"]) else 1)'"'"' "$ROOT/.skeleton/render_features.py"'
check "a project holding neither the answer nor the block syncs clean (must remain allowed)" \
    '[ $rc -eq 0 ] && ! grep -qF "previews" "$TMP/out"'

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
check "the plain sync, with no answers to apply, refuses it at the validation step, writing nothing" \
    '[ $rc -ne 0 ] && grep -qF "is refused by the schema" "$TMP/out" && grep -qF "answer \`release-tags\` on" "$TMP/out" && untouched'
SYNC --features-from "$TMP/tags-on.json" "$TMP/proj"; rc=$?
check "a stored off answer beside the block, answered on in the same sync, goes through (remedy one)" \
    '[ $rc -eq 0 ] && grep -q "\"release-tags\": {" "$TMP/proj/.skeleton/project.json" && python3 -I -c "import json,sys; sys.exit(not json.load(open(sys.argv[1]))[\"features\"][\"release-tags\"][\"on\"])" "$TMP/proj/.skeleton/project.json"'
tags_project "$PH_JSON"
SYNC --features-from "$TMP/tags-off.json" --retire module-release-tags "$TMP/proj"; rc=$?
check "release-tags answered off with no release_tags block goes through (must remain allowed)" '[ $rc -eq 0 ]'

# A field the skeleton fills for itself reaches a fresh project, through the composed § Project template, as its
# template text; the skeleton's own value never travels.
make_features_skeleton; make_project
SK_VALUE="the skeleton's own gate claim"
cat > "$TMP/skel/AGENTS.md" <<EOF2
# AGENTS.md

## Project

- **Stack**: \`<stack>\`
- **What CI gates** (pipeline step 3): $SK_VALUE <!-- template: \`<which workflow, which trigger, what it skips>\` -->

<!-- skeleton:begin -->
## Rules

Kept line.
<!-- skeleton:end -->
EOF2
commit_all "$TMP/skel"
SYNC --features-from "$TMP/all-answers.json" "$TMP/proj"; rc=$?
check "a first sync with modules gives a fresh project the field's template text, not the skeleton's value" \
    '[ $rc -eq 0 ] && grep -qF -- "- **What CI gates** (pipeline step 3): \`<which workflow, which trigger, what it skips>\`" "$TMP/proj/AGENTS.md" && ! grep -qF "$SK_VALUE" "$TMP/proj/AGENTS.md" && ! grep -q "template:" "$TMP/proj/AGENTS.md"'
check "…the other fields and the block come as the skeleton's (must remain allowed)" \
    'grep -qF -- "- **Stack**: \`<stack>\`" "$TMP/proj/AGENTS.md" && grep -q "Kept line." "$TMP/proj/AGENTS.md"'

sync_test_done
