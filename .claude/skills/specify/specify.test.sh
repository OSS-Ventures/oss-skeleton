#!/usr/bin/env bash
# Tests for the specify skill's own files: the three oss-spec-* agents and SKILL.md.
# Hermetic: reads files only. Run: bash .claude/skills/specify/specify.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
SKILL=$HERE/SKILL.md
AGENTS=$ROOT/.claude/agents
BRIEF=$ROOT/.github/agent-issue-brief
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
eq() { [ "$1" = "$2" ]; }
none() { [ -z "$1" ]; }

# The requested model and effort of each agent (frontmatter values are requested defaults, never proof of
# what ran). None of them may hold Bash, Edit, Write, NotebookEdit or Agent.
EXPECTED="oss-spec-planner opus xhigh
oss-spec-auditor opus xhigh
oss-spec-filed-auditor sonnet high"

# fm <file> <key>: one frontmatter value.
fm() {
    python3 -I - "$1" "$2" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
match = re.match(r"^---\n(.*?)\n---\n", text, re.S)
if not match:
    sys.exit(1)
for line in match.group(1).splitlines():
    key, _, value = line.partition(":")
    if key.strip() == sys.argv[2]:
        print(value.strip())
        break
else:
    sys.exit(1)
PY
}

echo "specify: the agent files"
listed=$(cd "$AGENTS" && ls oss-spec-*.md 2>/dev/null | sed 's/\.md$//' | tr '\n' ' ')
check "exactly the three agents exist (found: $listed)" eq "$listed" "oss-spec-auditor oss-spec-filed-auditor oss-spec-planner "
while read -r name model effort; do
    file=$AGENTS/$name.md
    check "$name parses, with a name equal to its file stem" eq "$(fm "$file" name)" "$name"
    check "$name requests model $model" eq "$(fm "$file" model)" "$model"
    check "$name requests effort $effort" eq "$(fm "$file" effort)" "$effort"
    tools=$(fm "$file" tools)
    check "$name has a tools allowlist" test -n "$tools"
    check "$name's tools hold none of Edit, Write, NotebookEdit, Agent, Bash (tools: $tools)" \
        none "$(printf '%s' "$tools" | tr ',' '\n' | tr -d ' ' | grep -xE 'Edit|Write|NotebookEdit|Agent|Bash')"
    check "$name's description is narrow: it names the specify skill" \
        grep -qi "specify skill" <<<"$(fm "$file" description)"
    check "$name has an owned line in .skeleton/manifest" \
        grep -qxF "owned .claude/agents/$name.md" "$ROOT/.skeleton/manifest"
done <<<"$EXPECTED"

echo "specify: SKILL.md pins nothing"
check "the skill has no model: or effort: token, in its frontmatter or its prose" \
    none "$(grep -nE '(^|[^A-Za-z_])(model|effort)[[:space:]]*:' "$SKILL")"
types=$(grep -oE 'subagent_type: *"[a-zA-Z0-9_-]+"' "$SKILL" | grep -oE '"[^"]+"' | tr -d '"' | sort -u)
check "the skill spawns at least one agent by subagent_type" test -n "$types"
for type in $types; do
    check "the spawned type $type has an agent file" test -f "$AGENTS/$type.md"
done
check "every one of the three agents is spawned by the skill" \
    eq "$(printf '%s\n' $types | grep -c '^oss-spec-')" 3

echo "specify: no issue number in the skill or its agents"
check "no #<digits> in SKILL.md or the agent files" \
    none "$(grep -nE '#[0-9]+' "$SKILL" "$AGENTS"/oss-spec-*.md)"
check "no other project's name or path in them" \
    none "$(grep -niE 'v[e]la|st[e]ero|worktrees/' "$SKILL" "$AGENTS"/oss-spec-*.md)"

echo "specify: the routing table matches CODES"
# SKILL.md's routing rows read: | `code` | kind | action |
ROUTING=$(python3 -I - "$SKILL" "$BRIEF" <<'PY'
import re, sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
brief = type(sys)("b")
SourceFileLoader("b", sys.argv[2]).exec_module(brief)
rows = {}
for line in open(sys.argv[1], encoding="utf-8"):
    m = re.match(r"^\| `([a-z0-9-]+)` \| (mechanical|semantic|human|environment) \|", line)
    if m:
        rows[m.group(1)] = m.group(2)
print("rows", len(rows))
print("unknown", " ".join(sorted(c for c in rows if c not in brief.CODES)))
print("wrongkind", " ".join(sorted(c for c, k in rows.items() if c in brief.CODES and brief.CODES[c][0] != k)))
print("missing", " ".join(sorted(c for c, (k, _s) in brief.CODES.items() if k != "environment" and c not in rows)))
PY
)
check "the routing table has rows" test "$(printf '%s\n' "$ROUTING" | sed -n 's/^rows //p')" -gt 0
check "every code the routing table names is in CODES" none "$(printf '%s\n' "$ROUTING" | sed -n 's/^unknown *//p')"
check "every row states its code's kind as CODES has it" none "$(printf '%s\n' "$ROUTING" | sed -n 's/^wrongkind *//p')"
check "every non-environment code in CODES has a row" none "$(printf '%s\n' "$ROUTING" | sed -n 's/^missing *//p')"

# How to test is a hint for QA and humans, never a requirement: the recap's « Comment on saura que
# c'est fait » is the one expectation every issue carries in its recap.
HOWTO_PLAN=$(awk '/^## How to test$/ && !f {f=1} f && /^## Questions for the owner/ {exit} f' "$AGENTS/oss-spec-planner.md")
check "the planner's How to test section says it is optional and never required" \
    grep -q 'optional .*never required' <<<"$(tr '\n' ' ' <<<"$HOWTO_PLAN")"
check "the planner's How to test section never says a lot must carry it" \
    none "$(grep -n -i -E 'lot carries a|must carry|is required' <<<"$HOWTO_PLAN")"
check "the lot template's How to test heading is followed by a step, never by a note a planner could copy" \
    awk '/^## How to test$/ {h=1; next} h && NF {ok = /^1\. /; h=0} END {exit !ok}' "$AGENTS/oss-spec-planner.md"
check "the planner says to leave How to test out when the lot has no steps" \
    grep -q 'How to test` is optional' "$AGENTS/oss-spec-planner.md"
check "the auditor makes a missing How to test not a gap" grep -q 'A lot without one is not a gap' "$AGENTS/oss-spec-auditor.md"
check "the auditor never requires How to test" \
    none "$(grep -n -i -E 'how to test (is|must be) (present|required)|must carry a .## How to test' "$AGENTS/oss-spec-auditor.md")"

# `## Tests to land` is optional to Maestro (the vendored issue/tests-to-land-missing is accepted), not
# to the skeleton: a behaviour lot or a bug-fix lot still names its cases (AGENTS.md § TDD), and only a
# mechanical or docs-only lot may omit it, unless it changes untested code, which owes a
# characterization test. Every file that states the rule states all three, the filed auditor too.
echo "specify: Tests to land, optional to Maestro, required of a behaviour or bug-fix lot"
flat() { tr '\n' ' ' <"$1" | tr -s ' '; }
for f in "$SKILL" "$AGENTS/oss-spec-planner.md" "$AGENTS/oss-spec-auditor.md" "$AGENTS/oss-spec-filed-auditor.md" \
         "$ROOT/docs/lots.md" "$ROOT/docs/agent-loop.md" "$ROOT/docs/maestro.md"; do
    rel=${f#"$ROOT"/}
    check "$rel: a behaviour lot or a bug-fix lot still names its tests" \
        grep -q 'behaviour lot or a bug-fix lot' <<<"$(flat "$f")"
    check "$rel: a mechanical or docs-only lot may omit them (must remain allowed)" \
        grep -q 'mechanical or docs-only lot may' <<<"$(flat "$f")"
    check "$rel: …unless it changes untested code, which owes a characterization test" \
        grep -q 'unless it changes untested code, which owes a characterization test' <<<"$(flat "$f")"
done
check "the filed auditor refuses a behaviour or bug-fix lot filed with no Tests to land, or one naming no case" \
    grep -q 'whose filed body has no `## Tests to land`, or one that names no case, is a gap' \
    <<<"$(flat "$AGENTS/oss-spec-filed-auditor.md")"
check "agent-loop.md says Maestro checks Reproduction at admission, not every section of the brief" \
    none "$(grep -o 'as `/specify` writes them and Maestro checks at admission' <<<"$(flat "$ROOT/docs/agent-loop.md")")"
check "docs/maestro.md no longer says every issue carries a non-empty Tests to land" \
    none "$(grep -n 'Every issue carries a non-empty' "$ROOT/docs/maestro.md")"
check "docs/agent-loop.md no longer says Maestro refuses an issue with no Tests to land" \
    none "$(grep -n -A1 'Tests to land`, naming actual cases' "$ROOT/docs/agent-loop.md" | grep 'refuses')"
check "the planner no longer makes Tests to land a heading every lot carries" \
    none "$(grep -n 'Tests to land` is a level-2 heading with at least one line under it' "$AGENTS/oss-spec-planner.md")"

# The template's Reproduction heading has an empty body: a note under it would be filed as a lot's
# reproduction, and owe a RED run.
TEMPLATE=$(awk '/^## The lot body template$/ {t=1} t && /^```$/ {n++; if (n == 2) exit; next} t && n == 1' \
    "$AGENTS/oss-spec-planner.md")
check "the lot body template is found" grep -q '^## Tests to land$' <<<"$TEMPLATE"
check "the fenced template holds no (a bug-fix lot only)" none "$(grep -n 'a bug-fix lot only' <<<"$TEMPLATE")"
check "the template's Reproduction heading is followed by the next heading, nothing between" \
    awk '/^## Reproduction$/ {h=1; next} h && NF {ok = /^## How to test$/; h=0} END {exit !ok}' <<<"$TEMPLATE"
check "the prose above the template says Reproduction belongs to a bug-fix lot only" \
    grep -q '`## Reproduction` belongs to a bug-fix lot only' "$AGENTS/oss-spec-planner.md"

echo "specify: the Codex adapter and the doc the AGENTS.md pointer names"
ADAPTER=$ROOT/.agents/skills/specify/SKILL.md
LOOP=$ROOT/docs/agent-loop.md
check "the adapter exists" test -f "$ADAPTER"
check "the adapter refuses to run under codex-run (CODEX_RUN_ACTIVE), so a Codex run never launches itself" \
    grep -qF "Never run this skill when the environment variable \`CODEX_RUN_ACTIVE\` is set" "$ADAPTER"
check "the adapter parses, with a name equal to its directory" eq "$(fm "$ADAPTER" name)" "specify"
check "the adapter has a description" test -n "$(fm "$ADAPTER" description)"
check "the adapter never mentions Agent( , the Claude-only tool" none "$(grep -n 'Agent(' "$ADAPTER")"
check "the adapter never names a subagent_type" none "$(grep -n 'subagent_type' "$ADAPTER")"
check "the adapter has no #<digits>, no other project's name" \
    none "$(grep -nE '#[0-9]+|v[e]la|st[e]ero|worktrees/' "$ADAPTER")"
check "the adapter says no independent auditor ran" grep -qi 'no independent' "$ADAPTER"
# Every repo path an instruction file names must exist: `.claude/...`, `.github/...`, `docs/...md`, `.agents/...`.
missing_paths() {  # <file...>
    local f p
    for f in "$@"; do
        grep -oE '`(\.claude|\.github|\.agents|docs)/[A-Za-z0-9_./*-]+`' "$f" | tr -d '`' | sort -u | while read -r p; do
            case $p in *'*'*|*/) [ -e "$ROOT/${p%/}" ] || [ -d "$ROOT/${p%/}" ] || echo "$f: $p" ;; *) [ -e "$ROOT/$p" ] || echo "$f: $p" ;; esac
        done
    done
}
check "every repo path the skill and its adapter name exists" \
    none "$(missing_paths "$SKILL" "$ADAPTER")"
# docs-check owns the § pointer resolution; here only the pointer to the lot brief, per file.
check "the skill points at docs/lots.md § The lot brief, never copies it" grep -q 'docs/lots.md` § The lot brief' "$SKILL"
check "the adapter points at docs/lots.md § The lot brief, never copies it" grep -q 'docs/lots.md` § The lot brief' "$ADAPTER"
check "the lot brief's five-things sentence is not copied into either" \
    none "$(grep -n 'the files it may read, the seams it must honour' "$SKILL" "$ADAPTER")"
check "the adapter says the Codex challenge is the same model family, not a second model" \
    grep -q 'same model family' "$ADAPTER"
check "the adapter says the agent-existence checks do not apply under Codex" \
    grep -q 'do not apply under Codex' "$ADAPTER"
check "the adapter's description no longer makes every multi-lot plan an epic" \
    none "$(grep -o 'plus an epic when there is more than one lot' <<<"$(fm "$ADAPTER" description)")"
check "…and defaults to standalone issues" grep -q 'standalone issues by default' <<<"$(fm "$ADAPTER" description)"
check "agent-loop.md holds the contract the AGENTS.md section points at" \
    grep -qx '## The contract a brief and a run are held to' "$LOOP"
for h in 'A maestro:go issue is a lot brief, plus its tests' 'Before a bot pull request merges'; do
    check "agent-loop.md carries the moved heading: $h" grep -qF "$h" <(grep '^### ' "$LOOP" | tr -d '`')
done
BOT=$(awk '/^### Before a bot pull request merges$/ {f=1; next} f && /^##/ {exit} f' "$LOOP")
check "agent-loop.md does not restate the bot-PR review bullets (AGENTS.md owns them)" \
    none "$(grep -n -i -E 'full-review|driven by a human|every bot pull request' <<<"$BOT")"
check "agent-loop.md points the bot-PR review at AGENTS.md § Before a bot pull request merges" \
    grep -q 'AGENTS.md` § Before a bot pull request merges' <<<"$(tr '\n' ' ' <<<"$BOT" | tr -s ' ')"
check "the write boundary has one section, no 'in short' twin" \
    none "$(grep -n 'The write boundary, in short' "$LOOP")"
check "the moved contract keeps the conftest warning" grep -q 'conftest.py' "$LOOP"
check "the moved contract keeps the RED-run rule" grep -q 'owes a RED run' "$LOOP"
check "the skill points at the contract in agent-loop.md, not at AGENTS.md § Autonomous agent" \
    none "$(grep -n 'AGENTS.md. § Autonomous agent\|§ Autonomous agent' "$SKILL")"

echo "specify: the standalone label"
check "the skill creates the standalone and decision labels with the other two" grep -q '`epic`, `lot`, `standalone` and `decision` exist' "$SKILL"
check "the skill labels a one-issue feature standalone, and names the four-way classification" grep -q 'carries exactly one of `epic`, `lot`, `standalone` and `decision`' "$SKILL"
check "a decision issue is filed with the decision label" grep -q 'label `decision`, who closes it' "$SKILL"
check "the skill no longer says a decision issue carries no label" none "$(grep -n 'carries none of the three' "$SKILL")"
check "the skill no longer says a one-issue feature gets no label" none "$(grep -n 'gets neither' "$SKILL")"
check "the Codex adapter sets the same four labels unasked" grep -q '`epic`, `lot`, `standalone` and `decision` are the only labels set unasked' "$ADAPTER"
check "…and still applies maestro:go only on the human's yes (must remain)" grep -q 'maestro:go. is applied only on the human' "$ADAPTER"

echo "specify: Blocked by names a real seam, never a decision or a shared file"
for f in "$SKILL" "$AGENTS/oss-spec-planner.md" "$AGENTS/oss-spec-auditor.md" "$AGENTS/oss-spec-filed-auditor.md"; do
    rel=${f#"$ROOT"/}
    check "$rel: a question goes in a Questions section" grep -q '`## Questions`' "$f"
    check "$rel: never advises a decision issue as a blocker" \
        none "$(grep -n -i -E 'blocked by a decision issue|decision issue is the better blocker|is a decision issue, not a free-text blocker' <<<"$(flat "$f")")"
done
check "the skill's owns-overlap repair never orders the two lots" \
    none "$(grep -n '^| `owns-overlap`' "$SKILL" | grep -i 'blocked by it')"
check "…and still offers to combine them (must remain)" grep -q '^| `owns-overlap` | semantic | Combine' "$SKILL"
check "the skill's warnings paragraph never proposes a Blocked by for an open-lot overlap" \
    none "$(grep -n 'propose a `### Blocked by` on the owner' "$SKILL")"
check "the planner never blocks a second writer of a file on its owner" \
    none "$(grep -n -i 'blocked by the owner' <<<"$(flat "$AGENTS/oss-spec-planner.md")")"
check "the planner's template has a Questions section" grep -q '^## Questions$' <<<"$TEMPLATE"
check "the template's Blocked by names an issue whose Creates the lot reads" \
    grep -q 'whose Creates this lot reads' <<<"$TEMPLATE"

echo "specify: a running ticket is cancelled and relaunched, never followed up"
for f in "$SKILL" "$ROOT/.agents/skills/specify/SKILL.md" "$ROOT/docs/maestro.md"; do
    rel=${f#"$ROOT"/}
    check "$rel: no follow-up issue for a running ticket" none "$(grep -n -i 'file a follow-up' "$f")"
    check "$rel: names the relaunch preflight" grep -q 'issue-edit --relaunch' "$f"
done
check "the skill's relaunch closes the pull request and relabels only on the human's go" \
    grep -q 'close its pull request unmerged.*relabel on the human.s go' "$SKILL"

echo "specify: the expected minimum reviewer tier, per issue"
check "the lot template carries the tier line" grep -q '^Expected minimum reviewer tier: <Sonnet or Opus> — ' <<<"$TEMPLATE"
check "the planner says an epic's tier is always Opus and a decision issue has none" \
    grep -q "an epic's always Opus; a decision issue carries none" <<<"$(flat "$AGENTS/oss-spec-planner.md")"
check "the skill files the epic with an Opus line" grep -q '`Expected minimum reviewer tier: Opus — <why>`' "$SKILL"
check "the filed auditor checks the line's presence and grammar" \
    grep -q 'Every issue that describes a change carries its tier line' "$AGENTS/oss-spec-filed-auditor.md"
check "docs/standards.md owns the rule: the higher of the line and the diff's tier" \
    grep -q 'the higher of the line and the tier the real diff earns' <<<"$(flat "$ROOT/docs/standards.md")"

echo "specify: delivery units, the session audit and the order of the labels"
RULE='Use an epic only when merging any of its lots alone would leave the default branch invalid or behaviourally incomplete in a way that cannot be made inert, or to group independent tasks whose grouped standalone issue would exceed the per-step ceiling'
for f in "$SKILL" "$AGENTS/oss-spec-planner.md" "$ROOT/docs/lots.md"; do
    check "${f#"$ROOT"/} states the operational definition of an epic" grep -qF "$RULE" <<<"$(flat "$f")"
    check "${f#"$ROOT"/} still says a dependency or a preferred order alone gives standalone units" \
        grep -qF 'a dependency or a preferred order alone gives standalone units' <<<"$(flat "$f")"
done
check "docs/agent-loop.md states it too" grep -qF 'and an epic only when merging any of its lots alone would leave the default branch invalid or behaviourally incomplete in a way that cannot be made inert' <<<"$(flat "$LOOP")"
check "docs/agent-loop.md no longer says a multi-PR plan is an epic" \
    none "$(grep -n 'several pull requests is an epic' <<<"$(flat "$LOOP")")"
check "the shared seam ships first, as one standalone issue" grep -q 'A shared seam ships first, as one standalone issue' "$SKILL"
check "the skill runs the session audit before the first issue is created" \
    grep -q 'Pre-audit every body before the first `gh issue create`.*spec-audit --ref <default-branch-head> --session <manifest>' "$SKILL"
check "…rechecks the filed graph once the numbers exist" grep -q 'spec-audit --ref <default-branch-head> --session --filed <manifest>' "$SKILL"
check "…recomputes it after the repairs, before any maestro:go question" \
    grep -q 'recompute the session audit once more.*before any `maestro:go` question' "$SKILL"
check "a failed write stops the filing and reports what was filed" grep -q 'If any create or edit fails, stop' "$SKILL"
check "maestro:go is asked per unit, in order, only once its predecessors merged" \
    grep -q 'Ask per delivery unit, in the order the audit printed.*already \*\*merged\*\*, not merely filed' "$SKILL"
check "…and never for a unit with an open Questions section" grep -q 'no open `## Questions`' "$SKILL"
check "the auditor checks delivery units and hot files across the whole session" \
    grep -q 'Check the whole session: every epic and issue of the run' "$AGENTS/oss-spec-auditor.md"
check "the planner tables hot files and flags three or more" grep -q 'one owned by three or more is flagged' <<<"$(flat "$AGENTS/oss-spec-planner.md")"

echo "specify: an existing test that ranges over what the plan adds is owned"
PLANNER=$ROOT/.claude/agents/oss-spec-planner.md; AUDITOR=$ROOT/.claude/agents/oss-spec-auditor.md
check "the skill tells the plan to find and own the tests that range over what it adds" grep -q 'ranges over what the plan adds' "$SKILL"
check "the planner owns them under One owner per file" eq "$(flat "$PLANNER" | grep -c 'ranges over what the plan adds')" 1
check "the auditor makes an unowned one a gap" eq "$(flat "$AUDITOR" | grep -c 'edit a file it does not own')" 1
check "the skill puts it in the Owns of the lot it turns red, or an integrator path" eq "$(flat "$SKILL" | grep -c 'in the `### Owns` of the lot whose addition turns it red, or list it as an integrator path')" 1
check "Reads is no way to own it: the skill says it grants no write" grep -q '`### Reads` grants no write' "$SKILL"
check "a test that only has to stay green needs no owner (must remain allowed)" grep -q 'needs no owner' "$SKILL"

echo "specify: a body is compared with the latest answers before maestro:go is asked"
FILED=$ROOT/.claude/agents/oss-spec-filed-auditor.md
check "step 10 re-reads closed decisions, newest answers and updatedAt before asking" eq "$(flat "$SKILL" | grep -c 'Before asking, compare each eligible unit'"'"'s body with the latest answers')" 1
check "…and names the stale-build risk" eq "$(flat "$SKILL" | grep -c 'a body Maestro will build stale')" 1
check "…and folds a missing answer in with issue-edit, an issue a run holds following step 9's cancel and relaunch" eq "$(flat "$SKILL" | grep -c "follows step 9's cancel and relaunch")" 1
check "…and proposes a scope-changing answer to the human first" eq "$(flat "$SKILL" | grep -c 'proposed to the human first as a semantic repair')" 1
check "step 8 hands the filed auditor the closed decision issues with their answers" eq "$(flat "$SKILL" | grep -c 'the closed `decision` issues with their answers')" 1
check "…and says where the answers are read: gh issue list on closed decision issues" eq "$(flat "$SKILL" | grep -c 'gh issue list --label decision --state closed')" 1
check "the filed auditor flags a body that predates an answer it does not carry" eq "$(flat "$FILED" | grep -c 'predates a later answer')" 1
check "the Codex adapter keeps the same rule" eq "$(flat "$ADAPTER" | grep -c 'compared with the latest answers')" 1
check "the question still waits for an explicit yes (must remain)" eq "$(flat "$SKILL" | grep -c 'Apply it only on an explicit yes')" 1

echo "specify: a project can make ## How to test required"
check "the planner reads how-to-test: required from § Project's Spec checker field" eq "$(flat "$PLANNER" | grep -c 'how-to-test: required')" 1
check "…the lot then carries the section and its spec in Owns, or the No reader-visible change line" \
    eq "$(flat "$PLANNER" | grep -c 'No reader-visible change: <reason>')" 1
check "the auditor makes a missing required section a gap" eq "$(flat "$AUDITOR" | grep -c 'how-to-test: required')" 1
check "the skill says the section is optional unless the project requires it" eq "$(flat "$SKILL" | grep -c 'how-to-test: required')" 1
check "an absent keyword leaves the section optional (must remain allowed)" eq "$(flat "$PLANNER" | grep -c 'Without the keyword, the section stays optional')" 1
# § Project is read only in the skeleton itself: in a project it is the
# project's, free to rewrite or delete the Spec checker field.
keyword_field_check() {  # <root>
    if ! bash "$ROOT/.github/scripts/is-skeleton" "$1"; then
        echo "  skip AGENTS.md § Project's Spec checker field: this tree's § Project is the project's own"; return 0
    fi
    check "AGENTS.md § Project says where the keyword goes" bash -c 'grep -q "how-to-test: required" "$1"' _ "$1/AGENTS.md"
}
keyword_field_check "$ROOT"
REWRITTEN=$(mktemp -d); trap 'rm -rf "$REWRITTEN"' EXIT
git -C "$REWRITTEN" init -q && printf '# AGENTS.md\n\n## Project\n\n- **Spec checker**: Owns paths exist\n' > "$REWRITTEN/AGENTS.md"
out=$(keyword_field_check "$REWRITTEN")
check "a project that rewrote the field is skipped, never failed" bash -c 'grep -q "^  skip" <<<"$1" && ! grep -q FAIL <<<"$1"' _ "$out"
git -C "$REWRITTEN" remote add origin https://github.com/OSS-Ventures/oss-skeleton
out=$(keyword_field_check "$REWRITTEN")
check "…while the skeleton's own § Project without the keyword still fails (must remain refused)" bash -c 'grep -q "^  FAIL" <<<"$1"' _ "$out"

echo "specify: the size floor mirrors docs/lots.md § Delivery units"
FLOOR='at least about 45 estimated implement minutes'
for f in "$SKILL" "$AGENTS/oss-spec-planner.md" "$AGENTS/oss-spec-auditor.md" "$AGENTS/oss-spec-filed-auditor.md"; do
    check "$(basename "$f") carries the phrase: $FLOOR" bash -c 'tr -s " \n" " " < "$1" | grep -qF "$2"' _ "$f" "$FLOOR"
    check "$(basename "$f") points at docs/lots.md § Delivery units" \
        bash -c 'tr -s " \n" " " < "$1" | grep -qF "docs/lots.md\` § Delivery units"' _ "$f"
done
check "docs/lots.md § Delivery units carries the phrase (the integrator's edit)" \
    bash -c 'tr -s " \n" " " < "$1" | grep -qF "$2"' _ "$ROOT/docs/lots.md" "$FLOOR"

echo
echo "specify: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
