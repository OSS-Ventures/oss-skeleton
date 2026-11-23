#!/bin/bash
# rendered outputs, merged settings, Codex rules — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-render.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (rendered outputs, merged settings, Codex rules)"

# --- rendered outputs, merged settings and Codex rules -----------------------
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
mkdir -p "$s/.skeleton/seeded" && cp "$s/.skeleton/project.json" "$s/.skeleton/seeded/project.json"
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


# --- the seed: a first import and a never-synced template copy ---------------
# The skeleton's own project.json is its own config, never a project's: a new
# project is seeded from .skeleton/seeded/project.json. This skeleton's own file
# declares a tags-only release_tags block, committed over a version equal to the
# seed, as the skeleton's own file will.
TAGS_JSON='{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["staging"], "required_jobs": ["tag verdict"], "skip_default_branch_push": true, "skip_pull_requests": true}}'
make_tags_skeleton() {
    make_gen_skeleton
    printf '%s\n' "$TAGS_JSON" > "$TMP/skel/.skeleton/project.json"; commit_all "$TMP/skel"
}
# A template copy: the skeleton's commit, exported, made a repository, no lock.
make_template_copy() {
    rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"
    git -C "$TMP/skel" archive HEAD | tar -xf - -C "$TMP/proj"
    git_q "$TMP/proj" init -q; commit_all "$TMP/proj"
}
seed_has_no_tags() { ! grep -q release_tags "$TMP/proj/.skeleton/project.json"; }

make_tags_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "a first import is seeded from .skeleton/seeded/project.json, never from the skeleton's own file" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/seeded/project.json" "$TMP/proj/.skeleton/project.json" && seed_has_no_tags'

make_tags_skeleton; make_template_copy
SYNC --preview "$TMP/proj"; rc=$?
check "the preview of a never-synced template copy names the replacement of its project.json" \
    '[ $rc -eq 0 ] && grep -q "would write: .skeleton/project.json.*replaced by the seed" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
SYNC "$TMP/proj"; rc=$?
check "a never-synced template copy holding the skeleton's own file gets the seed instead" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/seeded/project.json" "$TMP/proj/.skeleton/project.json" && seed_has_no_tags'
check "…and the sync says so in one line" '[ "$(grep -c "project.json.*replaced by the seed" "$TMP/out")" -eq 1 ]'

# A copy made at an older skeleton commit holds a version the skeleton shipped, not its current one.
make_tags_skeleton
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["production"], "required_jobs": ["tag verdict"], "skip_default_branch_push": true, "skip_pull_requests": true}}\n' > "$TMP/skel/.skeleton/project.json"
commit_all "$TMP/skel"
git -C "$TMP/skel" archive HEAD~1 | tar -xf - -C "$TMP/skel-old" 2>/dev/null || { rm -rf "$TMP/skel-old"; mkdir -p "$TMP/skel-old"; git -C "$TMP/skel" archive HEAD~1 | tar -xf - -C "$TMP/skel-old"; }
rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"; cp -R "$TMP/skel-old/." "$TMP/proj/"; git_q "$TMP/proj" init -q; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a copy made at an older commit, holding a version the skeleton shipped, gets the seed too" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/seeded/project.json" "$TMP/proj/.skeleton/project.json"'

# --- must remain allowed ----------------------------------------------------
make_tags_skeleton; make_template_copy
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a template copy whose project.json was edited keeps it, and nothing is said of a replacement" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.skeleton/project.json")" = "$FILLED_JSON" ] && ! grep -q "replaced by the seed" "$TMP/out"'
check "…but says it was kept as the project's own, and that a CRLF checkout looks the same" \
    'grep -q "kept .skeleton/project.json as the project.s own.*CRLF" "$TMP/out"'

make_tags_skeleton; make_template_copy
printf '%s\n' "$PH_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a template copy whose project.json already equals the seed gets no replacement line" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/seeded/project.json" "$TMP/proj/.skeleton/project.json" && ! grep -q "replaced by the seed" "$TMP/out"'
check "…and no kept line either" '! grep -q "kept .skeleton/project.json" "$TMP/out"'

make_tags_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf '%s\n' "$TAGS_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"; rc=$?
check "a locked project whose project.json equals a version the skeleton shipped: the preview names no replacement" \
    '[ $rc -eq 0 ] && ! grep -q "project.json" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "…and a sync leaves that file byte for byte, saying nothing of it" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.skeleton/project.json")" = "$TAGS_JSON" ] && ! grep -q "project.json" "$TMP/out"'

make_tags_skeleton; make_template_copy
mv "$TMP/proj/.skeleton/project.json" "$TMP/real-project.json"; ln -s "$TMP/real-project.json" "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a symlinked project.json in a template copy is refused as before, never replaced" \
    '[ $rc -ne 0 ] && grep -q "symlink" "$TMP/out" && [ -L "$TMP/proj/.skeleton/project.json" ] && grep -q release_tags "$TMP/real-project.json"'

# --adopt-rendered adopts the project's own config. A template copy's file the seed replaces is not one.
make_tags_skeleton; make_template_copy
SYNC --adopt-rendered "$TMP/proj"; rc=$?
check "--adopt-rendered on a template copy whose project.json the seed replaces is refused, naming the config to supply first" \
    '[ $rc -ne 0 ] && grep -q "adopt-rendered" "$TMP/out" && grep -q "seed" "$TMP/out" && grep -q "Nothing was written\|nothing was written" "$TMP/out" && [ ! -e "$TMP/proj/.skeleton/lock" ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
make_tags_skeleton; make_template_copy
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --adopt-rendered "$TMP/proj"; rc=$?
check "…while --adopt-rendered with a project-owned config still works (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.skeleton/project.json")" = "$FILLED_JSON" ]'

# The preview says whether the seed is used apart from whether the file is written: a project's own file the
# sync still rewrites (here a schema migration) is written, and the seed is not used, as the real sync does.
V2_OWN='{"version": 2, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}}'
make_tags_skeleton; make_template_copy
printf '%s\n' "$V2_OWN" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC --preview "$TMP/proj"; rc=$?
check "the preview of a project-owned file the sync migrates says it would write it, not keep it, and that the seed is not used" \
    '[ $rc -eq 0 ] && grep -q "would write: .skeleton/project.json (migrated to schema v3)" "$TMP/out" && ! grep -q "would keep: .skeleton/project.json" "$TMP/out" && grep -q "note: .skeleton/project.json is the project.s own.*the seed is not used" "$TMP/out"'
SYNC "$TMP/proj"; rc=$?
check "…as the real sync does: migrated, the project's own steps kept, the seed not used" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/.skeleton/project.json" && grep -q "\"version\": 3" "$TMP/proj/.skeleton/project.json" && grep -q "kept .skeleton/project.json as the project.s own (the seed was not used" "$TMP/out"'
make_tags_skeleton; make_template_copy
SYNC --preview "$TMP/proj"; rc=$?
check "…while a replaced file's preview says nothing of a project's own (must remain allowed)" '! grep -q "note: .skeleton/project.json" "$TMP/out"'

# A shallow skeleton checkout cannot tell an older skeleton file from an edit. A sync that went on would write
# the lock, and the retry would no longer be a first sync: it refuses before anything is written.
make_tags_skeleton
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["production"], "required_jobs": ["tag verdict"], "skip_default_branch_push": true, "skip_pull_requests": true}}\n' > "$TMP/skel/.skeleton/project.json"
commit_all "$TMP/skel"
rm -rf "$TMP/proj"; mkdir -p "$TMP/proj"
git -C "$TMP/skel" archive HEAD~1 | tar -xf - -C "$TMP/proj"; git_q "$TMP/proj" init -q; commit_all "$TMP/proj"
rm -rf "$TMP/skel-shallow"; git clone -q --depth 1 "file://$TMP/skel" "$TMP/skel-shallow" >/dev/null 2>&1
"$TMP/skel-shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a shallow skeleton checkout that cannot match a template copy's file refuses, naming the full clone" \
    '[ $rc -ne 0 ] && grep -q "shallow" "$TMP/out" && grep -q "unshallow" "$TMP/out" && grep -q "Nothing was written" "$TMP/out"'
check "…before the lock or anything else is written: the tree is untouched" \
    '[ ! -e "$TMP/proj/.skeleton/lock" ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
"$TMP/skel-shallow/.skeleton/sync" --preview "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…and so does its preview" '[ $rc -ne 0 ] && grep -q "unshallow" "$TMP/out"'
printf '%s\n' "$PH_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
"$TMP/skel-shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a shallow checkout does not refuse a file equal to the seed (must remain allowed)" '[ $rc -eq 0 ] && [ -e "$TMP/proj/.skeleton/lock" ]'
printf '%s\n' "$FILLED_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
"$TMP/skel-shallow/.skeleton/sync" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…nor a locked project's own file (must remain allowed)" '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/.skeleton/project.json")" = "$FILLED_JSON" ]'

# The lock is read before refuse_writes looks at it: a link or a special file there is refused, never read.
# A time limit keeps a regression from hanging the suite on a named pipe.
SYNC_T() { python3 -I -c 'import subprocess, sys
try:
    r = subprocess.run(sys.argv[1:], stdout=open(sys.argv[-1] + ".out", "w"), stderr=subprocess.STDOUT, timeout=20)
    sys.exit(r.returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)' "$TMP/skel/.skeleton/sync" "$1" ; local rc=$?; cp "$1.out" "$TMP/out" 2>/dev/null; return $rc; }
make_tags_skeleton; make_template_copy
printf 'source %040d\n# outside\n' 0 > "$TMP/outside-lock"; ln -s "$TMP/outside-lock" "$TMP/proj/.skeleton/lock"; commit_all "$TMP/proj"
SYNC_T "$TMP/proj"; rc=$?
check "a symlinked lock is refused as a symlink, the tree untouched" \
    '[ $rc -ne 0 ] && [ $rc -ne 124 ] && grep -q "lock: a symlink sits on its path" "$TMP/out" && [ -L "$TMP/proj/.skeleton/lock" ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
make_tags_skeleton; make_template_copy
mkfifo "$TMP/proj/.skeleton/lock"
SYNC_T "$TMP/proj"; rc=$?
check "a named pipe as the lock is refused without being read" '[ $rc -ne 0 ] && [ $rc -ne 124 ] && grep -q "lock: something other than a file" "$TMP/out"'
rm -f "$TMP/proj/.skeleton/lock"; mkfifo "$TMP/fifo-target"; ln -s "$TMP/fifo-target" "$TMP/proj/.skeleton/lock"
commit_all "$TMP/proj"
SYNC_T "$TMP/proj"; rc=$?
check "a symlink to a named pipe is refused without being read" '[ $rc -ne 0 ] && [ $rc -ne 124 ] && grep -q "lock: a symlink sits" "$TMP/out"'
make_tags_skeleton; make_project
SYNC_T "$TMP/proj"; rc=$?
check "a first import with no lock at all still goes through (must remain allowed)" '[ $rc -eq 0 ] && [ -f "$TMP/proj/.skeleton/lock" ]'

# One rule for "has a lock", the sync's and make doctor's and .skeleton/features': a regular file with a source line.
# An empty or source-less file is no lock, so a template copy holding one is still a first sync.
for shape in empty sourceless; do
    make_tags_skeleton; make_template_copy
    case "$shape" in empty) : > "$TMP/proj/.skeleton/lock" ;; sourceless) printf '# header only\n' > "$TMP/proj/.skeleton/lock" ;; esac
    commit_all "$TMP/proj"
    SYNC "$TMP/proj"; rc=$?
    check "a $shape lock is no lock: the template copy's file is replaced by the seed" \
        '[ $rc -eq 0 ] && cmp -s "$TMP/skel/.skeleton/seeded/project.json" "$TMP/proj/.skeleton/project.json" && grep -q "^source " "$TMP/proj/.skeleton/lock"'
done

# The shipped seed is a valid config of the skeleton's own renderer, and none of the keys a project answers for itself.
check "the shipped seed validates with the renderer" '"$ROOT/.skeleton/render" validate --config "$ROOT/.skeleton/seeded/project.json" >/dev/null 2>&1'
check "…and holds no release_tags, features or preview key" \
    'python3 -I -c "import json, sys; c = json.load(open(sys.argv[1])); sys.exit(any(k in c for k in (\"release_tags\", \"features\", \"preview\")))" "$ROOT/.skeleton/seeded/project.json"'


sync_test_done
