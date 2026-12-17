#!/bin/bash
# Rule overrides — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-overrides.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (rule overrides)"

# A skeleton holding the real composer and field lister, a fixture ledger with
# an overridable row (alpha, with an extent) and a locked one (beta), and a stub
# reader for the keys bound to rules: it prints alpha for a project.json holding
# FIXTURE_KEY, and exits 2 on one holding BROKEN.
make_ov_skeleton() {
    make_skeleton
    local s=$TMP/skel
    cp "$ROOT/.skeleton/agents-block" "$s/.skeleton/agents-block"
    mkdir -p "$s/.github/scripts"
    cp "$ROOT/.github/scripts/project-fields" "$s/.github/scripts/project-fields"
    printf 'owned .github/scripts/project-fields\n' >> "$s/.skeleton/manifest"
    printf 'id\towner\theading\tdelivery\ttrigger\tmirrors\tenforcement\toverride\n' > "$s/.skeleton/rules.tsv"
    {
        printf 'alpha\tAGENTS.md\tRules\tcore\talways\t-\t-\toverridable\n'
        printf 'beta\tAGENTS.md\tRules\tcore\talways\t-\t-\tlocked\n'
    } >> "$s/.skeleton/rules.tsv"
    cat > "$s/.skeleton/render_overrides.py" <<'PY'
import sys
if sys.argv[1:2] == ["--keys"]:
    print("fixture_key\toff\toff,on\talpha")
    sys.exit(0)
if len(sys.argv) != 3 or sys.argv[1] != "--bound":
    sys.exit(2)
try:
    text = open(sys.argv[2], encoding="utf-8").read()
except FileNotFoundError:
    sys.exit(0)
if "BROKEN" in text:
    print("render_overrides: the fixture block is broken", file=sys.stderr)
    sys.exit(2)
if "FIXTURE_KEY" in text:
    print("alpha")
PY
    cat > "$s/AGENTS.md" <<'EOF2'
# AGENTS.md

## Project

- **Stack**: `<stack>`
- **Rule overrides**: `none`

<!-- skeleton:begin -->
## Rules

Alpha rule line. <!-- rule:alpha -->
Alpha extent detail.
<!-- /rule -->
Beta rule line. <!-- rule:beta -->
Beta extent detail.
<!-- /rule -->
Kept line.
<!-- skeleton:end -->
EOF2
    commit_all "$s"
}

block_of() { awk 'index($0, "<!-- skeleton:begin") == 1 { on = 1 } on { print } index($0, "<!-- skeleton:end") == 1 { on = 0 }' "$1"; }

# A project whose § Project carries the given Rule overrides entries.
make_ov_project() {  # <entry id>…
    make_project
    local p=$TMP/proj id
    {
        printf '# AGENTS.md\n\n## Project\n\n- **Stack**: `mine`\n- **Rule overrides**:'
        if [ $# -eq 0 ]; then printf ' `none`\n'; else printf '\n'; fi
        for id in "$@"; do printf '  - `%s`: the project does otherwise.\n' "$id"; done
        printf '\n'; block_of "$TMP/skel/AGENTS.md"
    } > "$p/AGENTS.md"
    commit_all "$p"
}

lock_has_entry() { grep -q ' overrides#skeleton$' "$TMP/proj/.skeleton/lock"; }

# --- an override drops the extent --------------------------------------------
make_ov_skeleton; make_ov_project alpha
SYNC "$TMP/proj"; rc=$?
check "an override of an overridable rule syncs" '[ $rc -eq 0 ]'
check "the overridden rule's whole extent is gone from the written block" \
    '! grep -q "Alpha" "$TMP/proj/AGENTS.md" && grep -q "Beta extent detail" "$TMP/proj/AGENTS.md" && grep -q "Kept line" "$TMP/proj/AGENTS.md"'
check "the project's own § Project text survives" 'grep -q "the project does otherwise" "$TMP/proj/AGENTS.md"'
check "the lock records the overrides entry" 'lock_has_entry'
commit_all "$TMP/proj"
CHECK; rc=$?
check "--check is green right after the sync" '[ $rc -eq 0 ]'
SYNC "$TMP/proj"; rc=$?
check "a second sync writes nothing" '[ $rc -eq 0 ] && untouched'

# --- --check: the field edited since the last sync ---------------------------
sed -i.bak '/`alpha`: the project/d; s/Rule overrides\*\*:/Rule overrides**: `none`/' "$TMP/proj/AGENTS.md" && rm -f "$TMP/proj/AGENTS.md.bak"
CHECK; rc=$?
check "--check reports an id removed from the field since the last sync, naming Rule overrides" \
    '[ $rc -ne 0 ] && grep -q "Rule overrides" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- AGENTS.md
grep -v ' overrides#skeleton$' "$TMP/proj/.skeleton/lock" > "$TMP/lock.new" && cp "$TMP/lock.new" "$TMP/proj/.skeleton/lock"
CHECK; rc=$?
check "--check reports a lock with no entry while the set is non-empty" '[ $rc -ne 0 ] && grep -q "Rule overrides" "$TMP/out"'

# --- --preview ---------------------------------------------------------------
make_ov_skeleton; make_ov_project alpha
SYNC --preview "$TMP/proj"; rc=$?
check "--preview with an override exits 0" '[ $rc -eq 0 ]'
check "and writes nothing" 'untouched && [ ! -e "$TMP/proj/.skeleton/lock" ]'

# --- refusals, before any write ----------------------------------------------
make_ov_skeleton; make_ov_project beta
SYNC "$TMP/proj"; rc=$?
check "an override of a locked rule is refused, naming locked and the rule" \
    '[ $rc -ne 0 ] && grep -q "locked" "$TMP/out" && grep -q "beta" "$TMP/out" && grep -q "nothing was written" "$TMP/out"'
check "and nothing was written" 'untouched && [ ! -e "$TMP/proj/.skeleton/lock" ]'

make_ov_skeleton; make_ov_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
mkdir -p "$TMP/proj/.skeleton"; printf '{"FIXTURE_KEY": true}\n' > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a key set away from its default with no override of its rule is refused, naming the rule and the way out" \
    '[ $rc -ne 0 ] && grep -q "alpha" "$TMP/out" && grep -q "project.json" "$TMP/out" && grep -q "§ Overriding a rule" "$TMP/out" && grep -q "nothing was written" "$TMP/out"'
check "and nothing was written" 'untouched'
CHECK; rc=$?
check "--check reports the same key as drift" '[ $rc -ne 0 ] && grep -q "alpha" "$TMP/out"'

make_ov_skeleton; make_ov_project alpha
mkdir -p "$TMP/proj/.skeleton"; printf '{"FIXTURE_KEY": true}\n' > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the same key with the rule overridden is accepted, and the extent is gone" \
    '[ $rc -eq 0 ] && ! grep -q "Alpha" "$TMP/proj/AGENTS.md"'

make_ov_skeleton; make_ov_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
mkdir -p "$TMP/proj/.skeleton"; printf 'BROKEN\n' > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a reader that fails refuses the sync with its reason, before any write" \
    '[ $rc -ne 0 ] && grep -q "fixture block is broken" "$TMP/out" && untouched'
CHECK; rc=$?
check "and --check reports it as drift with the reader's reason" '[ $rc -ne 0 ] && grep -q "fixture block is broken" "$TMP/out"'

# --- what must remain as it was ----------------------------------------------
make_ov_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "a project with no AGENTS.md syncs (must remain allowed)" '[ $rc -eq 0 ] && ! lock_has_entry'

make_ov_skeleton; make_ov_project
SYNC "$TMP/proj"; rc=$?
check "an empty set writes no entry (must remain allowed)" '[ $rc -eq 0 ] && ! lock_has_entry'
check "and the block is the skeleton's, byte for byte (must remain allowed)" \
    'block_of "$TMP/proj/AGENTS.md" | cmp -s - <(block_of "$TMP/skel/AGENTS.md")'
commit_all "$TMP/proj"
CHECK; rc=$?
check "--check is green on an old lock with no entry and no override (must remain allowed)" '[ $rc -eq 0 ]'
SYNC "$TMP/proj"; rc=$?
check "and the next sync writes nothing, no entry either (must remain allowed)" '[ $rc -eq 0 ] && untouched && ! lock_has_entry'

make_ov_skeleton; rm -f "$TMP/skel/.skeleton/rules.tsv"; commit_all "$TMP/skel"
make_ov_project alpha
SYNC "$TMP/proj"; rc=$?
check "a skeleton with no ledger syncs as before: no entry, the extent stays (must remain allowed)" \
    '[ $rc -eq 0 ] && ! lock_has_entry && grep -q "Alpha extent detail" "$TMP/proj/AGENTS.md"'

make_ov_skeleton; make_project
printf '# AGENTS.md\n\n## Project\n\n- **Rule overrides**:\n  - `beta`: mine.\n' > "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project AGENTS.md with no skeleton markers imports, its set empty, with a ledger present (must remain allowed)" \
    '[ $rc -eq 0 ] && ! lock_has_entry && grep -q "Alpha extent detail" "$TMP/proj/AGENTS.md"'

# Marker-like text outside the block, and no Rule overrides field: nothing to read, nothing refused.
make_ov_skeleton; make_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
printf '\nA note: write `<!-- module:x -->` to tag a line.\n' >> "$TMP/proj/AGENTS.md"
sed -i.bak '/Rule overrides/d' "$TMP/proj/AGENTS.md" && rm -f "$TMP/proj/AGENTS.md.bak"
printf '\nAfter the block: `<!-- module:x -->` and `<!-- /module -->`.\n' >> "$TMP/proj/AGENTS.md"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "marker-like text outside the block and no Rule overrides field: the sync passes (must remain allowed)" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
CHECK; rc=$?
check "and --check is green (must remain allowed)" '[ $rc -eq 0 ]'

# A first import cannot override anything yet: the advice says how to get there.
make_ov_skeleton; make_project
printf '# AGENTS.md\n\n## Project\n\nmine\n' > "$TMP/proj/AGENTS.md"
mkdir -p "$TMP/proj/.skeleton"; printf '{"FIXTURE_KEY": true}\n' > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a first import with a bound key set is refused, telling to put the key back first, then override and set it again" \
    '[ $rc -ne 0 ] && grep -q "first import" "$TMP/out" && grep -q "fixture_key" "$TMP/out" && grep -q "add the override" "$TMP/out" && grep -q "nothing was written" "$TMP/out" && untouched'

# --- the loaders leave no bytecode in the tree ---------------------------------
# Linux CI's python writes __pycache__ beside a module loaded by path unless told
# not to; a sync that leaves one there is a second sync that dirties the tree.
BC=$TMP/bytecode; mkdir -p "$BC/.skeleton" "$BC/.github/scripts"
cp "$ROOT/.skeleton/agents-block" "$ROOT/.skeleton/rules.tsv" "$BC/.skeleton/"
cp "$ROOT/.github/scripts/project-fields" "$BC/.github/scripts/"
{ printf '# AGENTS.md\n\n## Project\n\n- **Rule overrides**: `none`\n\n'; block_of "$ROOT/AGENTS.md"; } > "$BC/AGENTS.md"
env -u PYTHONDONTWRITEBYTECODE python3 -I "$BC/.skeleton/agents-block" overrides --ledger "$BC/.skeleton/rules.tsv" "$BC/AGENTS.md" >/dev/null 2>&1; rc=$?
check "reading the overrides writes no __pycache__ beside project-fields or agents-block" \
    '[ $rc -eq 0 ] && [ ! -e "$BC/.github/scripts/__pycache__" ] && [ ! -e "$BC/.skeleton/__pycache__" ]'
check "and the field is still read: an empty set exits 0 (must remain allowed)" '[ $rc -eq 0 ]'

# --- the prose rules of the real ledger are overridable; the rest stay locked
ALL=$(python3 -I -c 'import json,sys; m = json.load(open(sys.argv[1]))["modules"]; print(" ".join(["core"] + [k for k in m if k != "core"]))' "$ROOT/.skeleton/catalogue.json")
BLOCK_ALL=$TMP/block-all.md
python3 -I "$ROOT/.skeleton/agents-block" compose --features "$ALL" "$ROOT/AGENTS.md" > "$BLOCK_ALL"
# The real AGENTS.md with its Rule overrides field replaced by one override line.
ov_fixture() {
    awk -v id="$1" -v txt="$2" '/^- \*\*Rule overrides\*\*:/ { print "- **Rule overrides**:"; print "  - `" id "`: " txt; next } { print }' "$ROOT/AGENTS.md" > "$TMP/ov-$1.md"
}
PROSE_ROWS=("review-agent|oss-reviewer" "explicit-staging|git add -A" "gate-before-ready|A commit runs no" "review-cap|Three cycles maximum" "fix-lands-two-inputs|two inputs" "docs-after-freeze|Docs are not in that loop" "full-review-doors|Three doors" "post-deploy-runbook|Post-deploy runbook runs" "plans-not-committed|never committed" "project-instructions-location|Never write project instructions" "agent-push|pre-push hook blocks" "coverage-floor|Coverage floor 80%" "build-delegated|Build is delegated" "tf-apply-only|Apply through")
for row in "${PROSE_ROWS[@]}"; do
    id=${row%%|*}; lit=${row#*|}
    ov_fixture "$id" "the project's rule"
    check "the composed block carries $id's literal before any drop" 'grep -qF "$lit" "$BLOCK_ALL"'
    out=$(python3 -I "$ROOT/.skeleton/agents-block" overrides --ledger "$ROOT/.skeleton/rules.tsv" "$TMP/ov-$id.md" 2>&1); rc=$?
    check "an override of $id is accepted and printed" '[ $rc -eq 0 ] && [ "$out" = "$id" ]'
    dropped=$(python3 -I "$ROOT/.skeleton/agents-block" compose --features "$ALL" --drop-rules "$id" "$ROOT/AGENTS.md" 2>&1); rc=$?
    check "dropping $id leaves no marker and none of its text" \
        '[ $rc -eq 0 ] && ! printf "%s" "$dropped" | grep -qF "<!-- rule:$id -->" && ! printf "%s" "$dropped" | grep -qF "$lit"'
    others=$(grep -o '<!-- rule:[a-z0-9_-]* -->' "$BLOCK_ALL" | grep -vF "<!-- rule:$id -->" | sort -u)
    kept=$(printf '%s' "$dropped" | grep -o '<!-- rule:[a-z0-9_-]* -->' | sort -u)
    check "dropping $id keeps every other rule marker (must remain allowed)" '[ "$others" = "$kept" ]'
done
FOUR=$(python3 -I "$ROOT/.skeleton/agents-block" compose --features "$ALL" --drop-rules agent-push,tf-apply-only,coverage-floor,build-delegated "$ROOT/AGENTS.md" 2>&1); rc=$?
check "dropping agent-push, tf-apply-only, coverage-floor and build-delegated together removes the four lines" \
    '[ $rc -eq 0 ] && ! printf "%s" "$FOUR" | grep -qE "pre-push hook blocks|Coverage floor 80%|Build is delegated|Apply through"'
check "and with no override the block keeps all four (must remain allowed)" 'grep -qF "pre-push hook blocks" "$BLOCK_ALL" && grep -qF "Coverage floor 80%" "$BLOCK_ALL" && grep -qF "Build is delegated" "$BLOCK_ALL" && grep -qF "Apply through" "$BLOCK_ALL"'
CF=$(python3 -I "$ROOT/.skeleton/agents-block" compose --features "$ALL" --drop-rules coverage-floor "$ROOT/AGENTS.md" 2>&1); rc=$?
check "overriding coverage-floor drops the floor but keeps the never-weaken sentence" \
    '[ $rc -eq 0 ] && ! printf "%s" "$CF" | grep -qF "Coverage floor 80%" && printf "%s" "$CF" | grep -qF "Never weaken a test, delete an assertion or soften a guard to pass the gate."'
for id in no-no-verify; do
    ov_fixture "$id" mine
    out=$(python3 -I "$ROOT/.skeleton/agents-block" overrides --ledger "$ROOT/.skeleton/rules.tsv" "$TMP/ov-$id.md" 2>&1); rc=$?
    check "an override of $id is refused as locked (must remain refused)" '[ $rc -eq 2 ] && printf "%s" "$out" | grep -q locked'
done
BOUND=$(python3 -I "$ROOT/.skeleton/render_overrides.py" --keys | awk -F'\t' '$4 != "-" {print $4}')
BAD=$(awk -F'\t' 'NR > 1 && $8 == "overridable" && $7 == "-" {print $1}' "$ROOT/.skeleton/rules.tsv" | wc -l | tr -d ' ')
check "the ledger has exactly sixteen overridable rows: thirteen prose rules, unenforced, tf-apply-only (a human prompt guards it), and two bound rules, worktrees-under-worktrees and pr-body-recap-three-sections" \
    '[ "$(awk -F"\t" "NR > 1 && \$8 == \"overridable\"" "$ROOT/.skeleton/rules.tsv" | wc -l | tr -d " ")" = 16 ] && [ "$BAD" = 13 ] && printf "%s\n" "$BOUND" | grep -qxF worktrees-under-worktrees && printf "%s\n" "$BOUND" | grep -qxF pr-body-recap-three-sections'
check "every overridable row is unenforced, named by a bound key, or tf-apply-only (a human prompt guards it)" \
    '! awk -F"\t" "NR > 1 && \$8 == \"overridable\" && \$7 != \"-\" {print \$1}" "$ROOT/.skeleton/rules.tsv" | grep -vxF "$BOUND" | grep -vxF tf-apply-only | grep -q .'
(cd "$ROOT" && out=$(python3 -I .skeleton/features meaning 2>&1); rc=$?; [ $rc -eq 0 ] && [ -z "$out" ]); rc=$?
check "the catalogue's meaning is current" '[ $rc -eq 0 ]'

# --- the real ledger: worktrees_dir is bound to worktrees-under-worktrees ---------
RULE_ID=worktrees-under-worktrees
RD="$ROOT/.skeleton/render_overrides.py"
echo '{"version": 3, "overrides": {"worktrees_dir": ".worktrees"}}' > "$TMP/wd-dot.json"
echo '{"version": 3, "overrides": {"worktrees_dir": "worktrees"}}' > "$TMP/wd-def.json"
check "the reader's --bound prints the rule for .worktrees" '[ "$(python3 -I "$RD" --bound "$TMP/wd-dot.json")" = "$RULE_ID" ]'
check "and nothing for worktrees (must remain allowed)" '[ -z "$(python3 -I "$RD" --bound "$TMP/wd-def.json")" ]'

# The real ledger, block composer, AGENTS.md and reader, with the files the reader loads.
make_real_skeleton() {
    make_skeleton
    local s=$TMP/skel f
    cp "$ROOT/.skeleton/agents-block" "$ROOT/.skeleton/rules.tsv" "$ROOT/.skeleton/render" "$ROOT/.skeleton/render_overrides.py" "$s/.skeleton/"
    for f in "$ROOT"/.skeleton/render_*.py; do cp "$f" "$s/.skeleton/"; done
    mkdir -p "$s/.github/scripts"
    cp "$ROOT/.github/scripts/project-fields" "$s/.github/scripts/project-fields"
    printf 'owned .github/scripts/project-fields\n' >> "$s/.skeleton/manifest"
    cp "$ROOT/AGENTS.md" "$s/AGENTS.md"
    commit_all "$s"
}
make_real_skeleton; make_ov_project
SYNC "$TMP/proj"; commit_all "$TMP/proj"
mkdir -p "$TMP/proj/.skeleton"; cp "$TMP/wd-dot.json" "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project setting .worktrees with no override is refused, naming the rule, and writes nothing" \
    '[ $rc -ne 0 ] && grep -q "$RULE_ID" "$TMP/out" && grep -q "nothing was written" "$TMP/out" && untouched'

make_real_skeleton; make_ov_project "$RULE_ID"
mkdir -p "$TMP/proj/.skeleton"; cp "$TMP/wd-dot.json" "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "the same project with the rule overridden is accepted" '[ $rc -eq 0 ]'
check "the composed block holds no marker of the rule" '! grep -q "rule:$RULE_ID" "$TMP/proj/AGENTS.md"'
check "and the lock carries an overrides entry for the set (its stamp hashes the id)" 'lock_has_entry'
# --- the recap key, with the real reader and the real ledger row ---------------
RECAP_ID=pr-body-recap-three-sections
printf '{"version": 3, "overrides": {"recap": "off"}}\n' > "$TMP/recap-off.json"
printf '{"version": 3, "overrides": {"recap": "fr"}}\n' > "$TMP/recap-fr.json"
check "the real reader --bound prints the recap rule for off" \
    '[ "$(python3 -I "$ROOT/.skeleton/render_overrides.py" --bound "$TMP/recap-off.json")" = "$RECAP_ID" ]'
check "...and nothing for fr (must remain allowed)" \
    '[ -z "$(python3 -I "$ROOT/.skeleton/render_overrides.py" --bound "$TMP/recap-fr.json")" ]'
make_recap_skeleton() {
    make_ov_skeleton
    local s=$TMP/skel
    cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$s/.skeleton/"
    { head -1 "$ROOT/.skeleton/rules.tsv"; awk -F'\t' -v id="$RECAP_ID" '$1 == id' "$ROOT/.skeleton/rules.tsv"; } > "$s/.skeleton/rules.tsv"
    { sed -n '1,/^<!-- skeleton:begin -->$/p' "$s/AGENTS.md"
      printf '## Rules\n\nRecap rule line. <!-- rule:%s -->\nRecap extent detail.\n<!-- /rule -->\nKept line.\n<!-- skeleton:end -->\n' "$RECAP_ID"
    } > "$s/AGENTS.md.new" && mv "$s/AGENTS.md.new" "$s/AGENTS.md"
    commit_all "$s"
}
make_recap_project() {  # [override: yes]
    make_project
    local p=$TMP/proj
    {
        printf '# AGENTS.md\n\n## Project\n\n- **Stack**: `mine`\n- **Rule overrides**:'
        if [ $# -eq 0 ]; then printf ' `none`\n'; else printf '\n  - `%s`: this project writes no French recap.\n' "$RECAP_ID"; fi
        printf '\n'; block_of "$TMP/skel/AGENTS.md"
    } > "$p/AGENTS.md"
    mkdir -p "$p/.skeleton"; cp "$TMP/recap-off.json" "$p/.skeleton/project.json"
    commit_all "$p"
}
make_recap_skeleton; make_recap_project
SYNC "$TMP/proj"; rc=$?
check "recap off with no override of the recap rule is refused, naming the rule, before any write" \
    '[ $rc -ne 0 ] && grep -q "$RECAP_ID" "$TMP/out" && grep -q "nothing was written" "$TMP/out" && untouched'
make_recap_skeleton; make_recap_project yes
SYNC "$TMP/proj"; rc=$?
check "recap off with the rule overridden is accepted" '[ $rc -eq 0 ]'
check "...the lock records the overrides#skeleton entry for that id's set" 'lock_has_entry'
check "...and the recap rule's extent is gone from the block" '! grep -q "Recap extent detail" "$TMP/proj/AGENTS.md" && grep -q "Kept line" "$TMP/proj/AGENTS.md"'

# --- a field the skeleton fills for itself: its template text travels, never its value ---------
SK_VALUE='the skeleton'"'"'s own gate claim'
tpl_skeleton() {
    make_ov_skeleton
    cat > "$TMP/skel/AGENTS.md" <<EOF2
# AGENTS.md

## Project

- **Stack**: \`<stack>\`
- **What CI gates** (pipeline step 3): $SK_VALUE <!-- template: \`<which workflow, which trigger, what it skips>\` -->

<!-- skeleton:begin -->
## Rules

Kept line v1.
<!-- skeleton:end -->
EOF2
    commit_all "$TMP/skel"
}
tpl_skeleton; make_project
SYNC "$TMP/proj"; rc=$?
check "a first sync without modules gives a fresh project the field's template text, not the skeleton's value" \
    '[ $rc -eq 0 ] && grep -qF -- "- **What CI gates** (pipeline step 3): \`<which workflow, which trigger, what it skips>\`" "$TMP/proj/AGENTS.md" && ! grep -qF "$SK_VALUE" "$TMP/proj/AGENTS.md" && ! grep -q "template:" "$TMP/proj/AGENTS.md"'
check "…the other fields and the block come as the skeleton's (must remain allowed)" \
    'grep -qF -- "- **Stack**: \`<stack>\`" "$TMP/proj/AGENTS.md" && grep -q "Kept line v1." "$TMP/proj/AGENTS.md"'
commit_all "$TMP/proj"
sed -i.bak 's/^- \*\*What CI gates\*\* (pipeline step 3):.*$/- **What CI gates** (pipeline step 3): the project'"'"'s own value/' "$TMP/proj/AGENTS.md" && rm -f "$TMP/proj/AGENTS.md.bak"
commit_all "$TMP/proj"
sed -i.bak 's/Kept line v1/Kept line v2/' "$TMP/skel/AGENTS.md" && rm -f "$TMP/skel/AGENTS.md.bak"; commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "a later sync updates the block and never rewrites the project's § Project value" \
    '[ $rc -eq 0 ] && grep -q "Kept line v2" "$TMP/proj/AGENTS.md" && grep -qF "the project'"'"'s own value" "$TMP/proj/AGENTS.md" && ! grep -qF "$SK_VALUE" "$TMP/proj/AGENTS.md"'
# A field the project lacks is listed with the template text too.
tpl_skeleton; make_project
printf '# AGENTS.md\n\n## Project\n\n- **Stack**: `mine`\n\n' > "$TMP/proj/AGENTS.md"; block_of "$TMP/skel/AGENTS.md" >> "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a field the project lacks is listed with its template text, never the skeleton's value" \
    '[ $rc -eq 0 ] && grep -qF "      - **What CI gates** (pipeline step 3): \`<which workflow, which trigger, what it skips>\`" "$TMP/out" && ! grep -qF "$SK_VALUE" "$TMP/out"'
check "…and the project's file is unchanged outside the block (must remain allowed)" \
    '! grep -q "What CI gates" "$TMP/proj/AGENTS.md"'

# A template copy's AGENTS.md is the skeleton's own: its templated field keeps the skeleton's value and the
# marker. The sync never writes § Project, so it lists the marker; a project that already rewrote the field
# (no marker, its own value) is not listed. A field still holding the skeleton's value word for word is noticed.
tpl_skeleton; make_project
cp "$TMP/skel/AGENTS.md" "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a template copy's templated field is listed, naming its line, with what to do" \
    '[ $rc -eq 0 ] && grep -q "still carries the skeleton.s template marker" "$TMP/out" && grep -q "^      6: - \*\*What CI gates\*\* (pipeline step 3): the skeleton.s own gate claim <!-- template:" "$TMP/out"'
check "…and § Project is left as it was" 'grep -qF "<!-- template:" "$TMP/proj/AGENTS.md" && grep -qF "$SK_VALUE" "$TMP/proj/AGENTS.md"'
check "…and the verbatim-value notice stays quiet for it: the marker notice covers it" '! grep -q "still holds the skeleton.s own value" "$TMP/out"'
tpl_skeleton; make_project
printf '# AGENTS.md\n\n## Project\n\n- **Stack**: `mine`\n- **What CI gates** (pipeline step 3): our own workflow\n\n' > "$TMP/proj/AGENTS.md"; block_of "$TMP/skel/AGENTS.md" >> "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a project that rewrote the field, with no marker, is not listed nor noticed (must remain allowed)" \
    '[ $rc -eq 0 ] && ! grep -q "template marker" "$TMP/out" && ! grep -q "skeleton.s own value" "$TMP/out"'
tpl_skeleton; make_project
printf '# AGENTS.md\n\n## Project\n\n- **Stack**: `mine`\n- **What CI gates** (pipeline step 3): %s\n\n' "$SK_VALUE" > "$TMP/proj/AGENTS.md"; block_of "$TMP/skel/AGENTS.md" >> "$TMP/proj/AGENTS.md"; commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a field still holding the skeleton's value word for word is noticed, never rewritten" \
    '[ $rc -eq 0 ] && grep -q "\*\*What CI gates\*\* still holds the skeleton.s own value" "$TMP/out" && grep -qF "$SK_VALUE" "$TMP/proj/AGENTS.md"'

sync_test_done
