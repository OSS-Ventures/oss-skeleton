#!/usr/bin/env bash
# Tests for the full-review skill's own files: the Claude skill, its Codex adapter, the threshold it owns.
# Hermetic: reads files only. Run: bash .claude/skills/full-review/full-review.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REFS=$(mktemp)
trap 'rm -f "$REFS"' EXIT
ROOT=$(cd "$HERE/../../.." && pwd)
SKILL=$HERE/SKILL.md
ADAPTER=$ROOT/.agents/skills/full-review/SKILL.md
CODEX_DOC=$ROOT/docs/codex.md
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
none() { [ -z "$1" ]; }

echo "full-review: the Claude skill"
check "SKILL.md is at most 500 lines" test "$(wc -l <"$SKILL")" -le 500
check "SKILL.md carries the threshold table (a run row and an offer row)" \
    bash -c 'grep -q "(\*\*run\*\*)" "$1" && grep -q "(offer)" "$1"' _ "$SKILL"
check "agent-issue-brief's RISK_DIRS is the backticked directories of the run row of the threshold, no more no less" \
    python3 -I -c '
import re, sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
b = type(sys)("b")
SourceFileLoader("b", sys.argv[1]).exec_module(b)
row = next(l for l in open(sys.argv[2], encoding="utf-8") if l.startswith("| A change under"))
want = sorted(t for t in re.findall(r"`([^`]+)`", row.split("|")[1]) if t.endswith("/"))
sys.exit(0 if sorted(b.RISK_DIRS) == want else 1)' "$ROOT/.github/agent-issue-brief" "$SKILL"
check "SKILL.md names the three doors" bash -c 'grep -q "three doors" "$1"' _ "$SKILL"
check "SKILL.md points at the review budgets, never restates them" \
    bash -c 'grep -q "docs/standards.md. § Review budgets" "$1"' _ "$SKILL"

RECAP_OWED="The recap is owed wherever the project's AGENTS.md carries the recap rule (the pipeline module on): an old-format body gains a \`## Récap en français\` the first time it is edited, and only a project without that rule edits the body as it is."
for f in "$SKILL" "$ADAPTER"; do
    check "${f#$ROOT/} says the recap is owed by the recap rule, in the same words as the other skill" \
        grep -qF -- "$RECAP_OWED" "$f"
done

echo "full-review: fixes go to the draft, land marks it ready"
for f in "$SKILL" "$ADAPTER"; do
    check "$(basename "$(dirname "$f")") says the PR stays a draft" \
        bash -c 'tr "\n" " " < "$1" | grep -qF "stays a draft"' _ "$f"
    check "$(basename "$(dirname "$f")") never instructs gh pr ready" \
        bash -c '! grep -F "gh pr ready" "$1" | grep -vqE "[Nn]ever"' _ "$f"
done
check "SKILL.md says to open one as a draft when there is no PR" grep -qF 'open one as a draft' "$SKILL"
check "the adapter says to open one as a draft when there is no PR" grep -qF 'open one as a draft' "$ADAPTER"

echo "full-review: the project narrows the doors in § Project"
check "the skill reads § Project's Full-review doors field" bash -c 'grep -q "Full-review doors" "$1"' _ "$SKILL"
check "…where no door 3 closes the agent's judgement" bash -c 'grep -q "no door 3" "$1"' _ "$SKILL"
check "…offer: turns a named threshold row into an offer, run: into a run" \
    bash -c 'grep -q "offer: <rows>" "$1" && grep -q "run: <rows or paths>" "$1"' _ "$SKILL"
check "…and door 1, the user asking, is never closable" bash -c 'tr "\n" " " < "$1" | grep -q "Door 1 is never closable"' _ "$SKILL"
check "…an empty field leaves the three doors (must remain)" bash -c 'tr "\n" " " < "$1" | grep -q "leaves the three doors"' _ "$SKILL"
check "…clauses by ; and items by , , rows by name without the article, extra rows adding to the table" \
    bash -c 'tr "\n" " " < "$1" | grep -q "separated by \`;\`" && tr "\n" " " < "$1" | grep -q "they never replace a row"' _ "$SKILL"
check "…bot review: cross-family spares a threshold row's bot pull request only, never an epic" \
    bash -c 'tr "\n" " " < "$1" | grep -q "bot review: cross-family" && tr "\n" " " < "$1" | grep -q "never spares an epic"' _ "$SKILL"
check "…and not a run that reports a single-family review (must remain refused)" \
    bash -c 'tr "\n" " " < "$1" | grep -q "reports a single-family review"' _ "$SKILL"
check "…the skeleton does not read the bot's configuration to check the claim" \
    bash -c 'tr "\n" " " < "$1" | grep -q "does not read the bot.s configuration"' _ "$SKILL"
# `## Autonomous agent` is a stub (`Off in this project: …`) when the maestro module is off: the section
# carries no rule there, so it points at nothing. Any other state of the section must name the field.
bot_section_points_at_field() {  # <AGENTS.md>: 0 when the section is a stub, or points at the field and no longer names the bot
    local a f; a=$(awk '/^## Autonomous agent$/ {f=1; next} f && /^## / {exit} f' "$1")
    grep -q "^Off in this project:" <<<"$a" && return 0
    f=$(awk '/^### Before a bot pull request merges$/ {f=1; next} f && /^##/ {exit} f' "$1")
    grep -q "Full-review doors" <<<"$f" && ! grep -q Maestro <<<"$f"
}
STUB_DIR=$(mktemp -d); trap 'rm -f "$REFS"; rm -rf "$STUB_DIR"' EXIT
refused() { ! "$@"; }
printf '## Autonomous agent\nOff in this project: module `maestro` is deselected.\n## Next\n' > "$STUB_DIR/off.md"
printf '## Autonomous agent\n### Before a bot pull request merges\n- merging is the human'"'"'s\n## Next\n' > "$STUB_DIR/no-pointer.md"
printf '## Autonomous agent\n### Before a bot pull request merges\n- see Full-review doors\n## Next\n' > "$STUB_DIR/pointer.md"
check "AGENTS.md § Before a bot pull request merges points at the field, and no longer names the bot" \
    bot_section_points_at_field "$ROOT/AGENTS.md"
check "…a project with maestro off renders the section as a stub, which is not a failure (must remain allowed)" \
    bot_section_points_at_field "$STUB_DIR/off.md"
check "…a section that is on and never points at the field is refused" \
    refused bot_section_points_at_field "$STUB_DIR/no-pointer.md"
check "…a section that is on and points at the field is accepted" \
    bot_section_points_at_field "$STUB_DIR/pointer.md"
# With `maestro:go` and `maestro:merge` both given the human waives the review: the rule says so, in place.
labels_waive_review() {  # <AGENTS.md>: 0 when the section is a stub, or § Before a bot pull request merges holds the waiver
    local a f; a=$(awk '/^## Autonomous agent$/ {f=1; next} f && /^## / {exit} f' "$1")
    grep -q "^Off in this project:" <<<"$a" && return 0
    f=$(awk '/^### Before a bot pull request merges$/ {f=1; next} f && /^##/ {exit} f' "$1")
    grep -q "Both labels waive the review" <<<"$f"
}
section_names_merge_label() {  # <AGENTS.md>: 0 when the section is a stub, or names the label that lets Maestro merge
    local a; a=$(awk '/^## Autonomous agent$/ {f=1; next} f && /^## / {exit} f' "$1")
    grep -q "^Off in this project:" <<<"$a" && return 0
    grep -qF 'maestro:merge' <<<"$a"
}
check "AGENTS.md § Autonomous agent names maestro:merge" section_names_merge_label "$ROOT/AGENTS.md"
check "…a project with maestro off renders the section as a stub, which is no failure (must remain allowed)" \
    section_names_merge_label "$STUB_DIR/off.md"
check "…a section that is on and never names maestro:merge is refused" \
    refused section_names_merge_label "$STUB_DIR/no-pointer.md"
check "AGENTS.md § Before a bot pull request merges holds the waiver of both labels" labels_waive_review "$ROOT/AGENTS.md"
check "…a project with maestro off renders the section as a stub, which is no failure (must remain allowed)" \
    labels_waive_review "$STUB_DIR/off.md"
check "…a section that is on and points at the field but has no waiver is refused" \
    refused labels_waive_review "$STUB_DIR/pointer.md"
check "…a row under both offer: and run: is an offer, and the field's own contradiction is reported" \
    bash -c 'tr "\n" " " < "$1" | grep -q "treated as an offer, and the report says the field contradicts itself"' _ "$SKILL"
check "…the rows made offers are offers for a bot pull request too" \
    bash -c 'tr "\n" " " < "$1" | grep -q "offers for a bot pull request too"' _ "$SKILL"
check "the Codex adapter reads the same field" bash -c 'grep -q "Full-review doors" "$1"' _ "$ADAPTER"
# § Project is read only in the skeleton itself: in a project it is the
# project's, free to fill in or delete the field, and the sync's project-fields
# tells it what it lacks.
project_field_checks() {  # <root>
    if ! bash "$ROOT/.github/scripts/is-skeleton" "$1"; then
        echo "  skip AGENTS.md § Project's Full-review doors field: this tree's § Project is the project's own"; return 0
    fi
    check "AGENTS.md § Project's field line says it overrides the block's three doors" \
        bash -c 'grep -q "overrides the three doors of the block above" "$1"' _ "$1/AGENTS.md"
    check "AGENTS.md § Project carries the field, so the sync tells a project it lacks it" \
        bash -c 'grep -q "^- \*\*Full-review doors\*\*" "$1"' _ "$1/AGENTS.md"
}
project_field_checks "$ROOT"
FIELDLESS=$(mktemp -d); trap 'rm -f "$REFS"; rm -rf "$FIELDLESS" "$STUB_DIR"' EXIT
git -C "$FIELDLESS" init -q && printf '# AGENTS.md\n\n## Project\n\n- **Stack**: Go\n' > "$FIELDLESS/AGENTS.md"
out=$(project_field_checks "$FIELDLESS")
check "a project that deleted the field is skipped, never failed" bash -c 'grep -q "^  skip" <<<"$1" && ! grep -q FAIL <<<"$1"' _ "$out"
git -C "$FIELDLESS" remote add origin git@github.com:OSS-Ventures/oss-skeleton.git
out=$(project_field_checks "$FIELDLESS")
check "…while the skeleton's own § Project without it still fails (must remain refused)" \
    bash -c '[ "$(grep -c "^  FAIL" <<<"$1")" = 2 ]' _ "$out"

echo "full-review: the Codex adapter"
check "the adapter exists at .agents/skills/full-review/SKILL.md" test -f "$ADAPTER"
check "the adapter refuses to run under codex-run (CODEX_RUN_ACTIVE), so a Codex run never launches itself" \
    grep -qF "Never run this skill when the environment variable \`CODEX_RUN_ACTIVE\` is set" "$ADAPTER"
check "the adapter has frontmatter naming full-review" \
    bash -c 'head -5 "$1" | grep -qx "name: full-review"' _ "$ADAPTER"
check "the adapter never uses the Agent tool" none "$(grep -n 'Agent(' "$ADAPTER" 2>/dev/null; [ -f "$ADAPTER" ] || echo missing)"
check "the adapter never calls codex directly" \
    none "$(grep -nE '(^|[^-/A-Za-z.])codex +[a-z-]+' "$ADAPTER" 2>/dev/null | grep -vE 'codex-run|the codex |Codex ' )"
subs=$(grep -oE 'codex-run +[a-z]+' "$ADAPTER" 2>/dev/null | awk '{print $2}' | sort -u | tr '\n' ' ')
check "the adapter calls codex-run review and ask (found: $subs)" test "$subs" = "ask review "
check "the adapter has a lot exit before it runs the gate" \
    bash -c 'grep -qE "lot review exits here.*only the lot.s own tests.*Otherwise run no gate here" "$1"' _ "$ADAPTER"
check "the adapter no longer runs the gate on the tree you commit (must remain refused)" \
    bash -c '! grep -qF "run the gate once on the tree you are about to commit" "$1"' _ "$ADAPTER"
check "the skill says the review runs no make all of its own" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "The review runs no \`make all\` of its own"' _ "$SKILL"
check "the skill no longer says then run make all once (must remain refused)" \
    bash -c '! tr "\n" " " < "$1" | grep -qF "then run \`make all\` once"' _ "$SKILL"
check "the adapter refuses a mixed tree (committed changes plus a dirty tree)" \
    bash -c 'grep -qi "mixed tree" "$1" && grep -q -- "--base <base>" "$1"' _ "$ADAPTER"
check "the adapter says both reviewers are one model family" \
    bash -c 'grep -qi "one model family" "$1" && grep -qi "second opinion is absent" "$1"' _ "$ADAPTER"
check "the adapter runs codex-run review in the foreground, after its own review" \
    none "$(grep -niE 'in the background' "$ADAPTER" 2>/dev/null)"
check "the adapter names no 'Three doors' section of the Claude skill" \
    none "$(grep -nE 'Three doors. and .The threshold. sections' "$ADAPTER" 2>/dev/null)"
check "the adapter points at the threshold in the Claude skill" \
    bash -c 'grep -q ".claude/skills/full-review/SKILL.md" "$1"' _ "$ADAPTER"
check "the adapter points at the review budgets" \
    bash -c 'grep -q "docs/standards.md. § Review budgets" "$1"' _ "$ADAPTER"

echo "full-review: every path and § pointer the two skills name resolves"
paths=$(cat "$SKILL" "$ADAPTER" 2>/dev/null | grep -oE '`(\.claude|\.agents|\.github|docs|\.codex)/[A-Za-z0-9_./*-]+`' | tr -d '`' | sort -u)
# A module that is off withholds its active files, so a path of one is skipped, never failed: the skill names
# `land`'s file whether or not the pipeline module is on. The skeleton's own tree withholds nothing.
withheld=$(printf '%s\n' "$paths" | python3 -I "$ROOT/.skeleton/features" withheld --config "$ROOT/.skeleton/project.json" 2>/dev/null)
missing=""
for p in $paths; do
    grep -qxF "$p" <<<"$withheld" && continue
    case "$p" in *'*'*) ls $ROOT/$p >/dev/null 2>&1 || missing="$missing $p" ;; *) [ -e "$ROOT/$p" ] || missing="$missing $p" ;; esac
done
check "no named path is missing (missing:$missing)" none "$missing"
bad=""
while IFS= read -r ref; do
    doc=${ref%% § *}; heading=${ref#* § }
    [ -f "$ROOT/$doc" ] || { bad="$bad [$ref]"; continue; }
    grep -qE "^#{1,6} +$(printf '%s' "$heading" | sed 's/[][\.*^$/]/\\&/g')\$" "$ROOT/$doc" || bad="$bad [$ref]"
done < <(cat "$SKILL" "$ADAPTER" 2>/dev/null | grep -oE '`docs/[a-z-]+\.md` § [A-Za-z][A-Za-z -]*[A-Za-z]' | tr -d '`' | sort -u | tee "$REFS")
nrefs=$(wc -l <"$REFS")
check "the § pointer regex extracts at least one pointer (got $nrefs)" test "$nrefs" -ge 1
check "no docs § pointer is dangling (dangling:$bad)" none "$bad"

echo "full-review: docs/codex.md owns the launcher detail"
check "docs/codex.md has a '## When to reach for Codex' section" \
    bash -c 'grep -qx "## When to reach for Codex" "$1"' _ "$CODEX_DOC"
check "docs/codex.md has a '## Challenging a plan' section" \
    bash -c 'grep -qx "## Challenging a plan" "$1"' _ "$CODEX_DOC"

echo "full-review: the rule the ledger relies on stays visible in AGENTS.md (the plan-challenge rule is pinned by the codex-owned plan gate suite)"
check "the full-review-doors marker is in AGENTS.md" bash -c 'grep -q "rule:full-review-doors " "$1"' _ "$ROOT/AGENTS.md"
check "no other project's name in the skill, the adapter or this test" \
    none "$(grep -niE 'v[e]la|st[e]ero' "$SKILL" "$ADAPTER" "$HERE/full-review.test.sh" 2>/dev/null)"

echo
echo "full-review: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
