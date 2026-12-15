#!/usr/bin/env bash
# Tests for the specify skill's own files: the oss-spec-* agents and SKILL.md.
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
oss-spec-filed-auditor sonnet high
oss-spec-extractor sonnet high"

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
check "exactly the four agents exist (found: $listed)" eq "$listed" "oss-spec-auditor oss-spec-extractor oss-spec-filed-auditor oss-spec-planner "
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
check "every one of the four agents is spawned by the skill" \
    eq "$(printf '%s\n' $types | grep -c '^oss-spec-')" 4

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
         "$ROOT/docs/lots.md" "$ROOT/docs/agent-loop.md"; do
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
check "agent-loop.md says the Reproduction heading is one Maestro checks at admission" \
    grep -q 'when the change fixes a bug\*\*, which Maestro checks at admission' <<<"$(flat "$ROOT/docs/agent-loop.md")"
check "docs/agent-loop.md holds no \"Every issue carries a non-empty\"" \
    none "$(grep -n 'Every issue carries a non-empty' "$ROOT/docs/agent-loop.md")"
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
maestro_on() {  # the catalogue's own reader, as the skill's step 0 reads it: no project.json is every module on
    local selected
    selected="$(python3 -I "$ROOT/.skeleton/features" selected --config "$ROOT/.skeleton/project.json" --catalogue "$ROOT/.skeleton/catalogue.json" 2>/dev/null)" || return 1
    grep -qw maestro <<<"$selected"
}
missing_paths() {  # <file...>
    local f p
    for f in "$@"; do
        grep -oE '`(\.claude|\.github|\.agents|docs)/[A-Za-z0-9_./*-]+`' "$f" | tr -d '`' | sort -u | while read -r p; do
            case $p in .github/agent-migrations) ! maestro_on || [ -e "$ROOT/$p" ] || echo "$f: $p" ;;  # the maestro module's: checked where the module is selected, whether or not a repo .maestro.yml exists (§ Without Maestro)
                *'*'*|*/) [ -e "$ROOT/${p%/}" ] || [ -d "$ROOT/${p%/}" ] || echo "$f: $p" ;; *) [ -e "$ROOT/$p" ] || echo "$f: $p" ;; esac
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
for f in "$SKILL" "$ROOT/.agents/skills/specify/SKILL.md" "$ROOT/docs/agent-loop.md"; do
    rel=${f#"$ROOT"/}
    check "$rel: no follow-up issue for a running ticket" none "$(grep -n -i 'file a follow-up' "$f")"
    check "$rel: names the relaunch preflight" grep -q 'issue-edit --relaunch' "$f"
done
check "no script, skill or adapter of the specify path names the deleted doc docs/maestro.md" \
    none "$(grep -n 'docs/maestro\.md' "$ROOT/.github/scripts/issue-edit" "$ROOT/.github/scripts/spec-check" "$SKILL" "$ROOT/.agents/skills/specify/SKILL.md")"
check "the skill's relaunch closes the pull request and relabels only on the human's go" \
    grep -q 'close its pull request unmerged.*relabel on the human.s go' "$SKILL"

echo "specify: the expected minimum reviewer tier, per issue"
check "the lot template carries the tier line" grep -q '^Expected minimum reviewer tier: <Sonnet or Opus> — ' <<<"$TEMPLATE"
check "the lot template carries the size line" grep -q '^Expected size: ~<N> implement minutes, ~<M> production lines$' <<<"$TEMPLATE"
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
check "maestro:go may also be asked for a unit whose blockers are labelled, with the held and frozen-body risks named" \
    grep -q 'carrying `maestro:go`.*queues the unit held.*as it stood at the label.*waives review before the blocker' "$SKILL"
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
check "the planner says every lot that changes behaviour carries the required section" eq "$(flat "$PLANNER" | grep -c 'every lot that changes behaviour carries `## How to test`')" 1
check "the auditor says every lot that changes behaviour without the section or the line is a gap" \
    eq "$(flat "$AUDITOR" | grep -c 'then every lot that changes behaviour with neither')" 1
check "docs/agent-loop.md says a project checker never narrows the keyword" \
    eq "$(flat "$ROOT/docs/agent-loop.md" | grep -c 'of every lot that changes behaviour, never narrowed by path or by reader-visible surface')" 1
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

echo "specify: the checkout read-only agents read is current"
FETCH_SENTENCE='Before any read-only agent is launched, fetch `origin` and fast-forward the checkout it reads (`git fetch`, then `git merge --ff-only`, never a reset or a checkout that discards work); when it cannot fast-forward, stop and tell the human; and tell the agent the commit it read.'
for f in "$SKILL" "$ROOT/.agents/skills/specify/SKILL.md"; do
    check "${f#$ROOT/} carries the fetch and fast-forward sentence" \
        bash -c 'tr -s " \n" " " < "$1" | grep -qF "$2"' _ "$f" "$FETCH_SENTENCE"
done

echo "specify: the planner's manifest example is accepted by spec-audit --session, and its variants stay refused"
PLANNER=$AGENTS/oss-spec-planner.md
AUDIT=$ROOT/.github/scripts/spec-audit
EXDIR=$REWRITTEN/example; mkdir -p "$EXDIR"
# Fences whose info string is `manifest` or `body:<slug>.md` (spec-audit's slug grammar) are the example; each is
# written to EXDIR/<file>. The opener is three or more backticks and the closer at least as long (CommonMark),
# so a body holding a three-backtick block stays whole.
python3 -I - "$PLANNER" "$EXDIR" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
for _, info, content in re.findall(r"^(`{3,})(manifest|body:[a-z0-9][a-z0-9-]*\.md)\n(.*?)^\1`*[ \t]*$", text, re.S | re.M):
    name = "manifest" if info == "manifest" else info.split(":", 1)[1]
    open(sys.argv[2] + "/" + name, "w", encoding="utf-8").write(content)
PY
check "the planner file carries a manifest fence and at least two body fences" \
    bash -c '[ -s "$1/manifest" ] && [ "$(ls "$1" | wc -l)" -ge 3 ]' _ "$EXDIR"
EXREPO=$REWRITTEN/example-repo; mkdir -p "$EXREPO/src"
git -C "$EXREPO" init -q
printf 'epic:\n  integrator_paths: []\n' > "$EXREPO/.maestro.yml"
printf 'def parse():\n    pass\n' > "$EXREPO/src/reader.py"
printf 'class Store:\n    pass\n' > "$EXREPO/src/store.py"
printf '# one directory\ndb/migrations/  width=6  suffix=.up.sql\n' > "$EXREPO/.github-agent-migrations"
mkdir -p "$EXREPO/.github" "$EXREPO/db/migrations"
mv "$EXREPO/.github-agent-migrations" "$EXREPO/.github/agent-migrations"
printf 'create table t (id int);\n' > "$EXREPO/db/migrations/000001_init.up.sql"
git -C "$EXREPO" add -A
GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t \
    git -C "$EXREPO" -c commit.gpgsign=false commit -q -m base
audit() { (cd "$EXREPO" && "$AUDIT" "$@" 2>&1); }
# refusal_codes <output>: the codes of the refusal lines (`spec-audit: <lot>: <code>: …`), warnings excluded.
refusal_codes() { sed -nE 's/^spec-audit: [^:]+: ([a-z-]+): .*/\1/p' <<<"$1" | sort -u | tr '\n' ' '; }
mentions() { grep -qF -- "\`$1\`" <(tr -s " \n" " " < "$PLANNER"); }
variant() {  # <label> <code> <body file> <sed -E expression> [<second body file> <second expression>]:
    # the example with one edit (two bodies when a second pair is given) must be refused with <code>, exit 1
    local label=$1 code=$2 file=$3 expr=$4 v out rc
    v=$EXDIR/v-$code; rm -rf "$v"; mkdir -p "$v"
    cp "$EXDIR/manifest" "$EXDIR"/schema-*.md "$v/"
    sed -E "$expr" "$EXDIR/$file" > "$v/$file"
    if [ -n "${5-}" ]; then sed -E "$6" "$EXDIR/$5" > "$v/$5"; fi
    out=$(audit --session "$v/manifest"); rc=$?
    check "$label is refused as $code" grep -qE "^spec-audit: [^:]+: $code: " <<<"$out"
    check "…with exit status 1" eq "$rc" 1
    check "…and the planner names $code" mentions "$code"
}
check "the example manifest passes spec-audit --session (rot guard)" audit --session "$EXDIR/manifest"
# the numbered-id variant: every id and the blocker's placeholder written as the issue number
mkdir -p "$EXDIR/numbered"
sed -E '1s/^[a-z][a-z0-9-]*/#1/;2s/^[a-z][a-z0-9-]*/#2/' "$EXDIR/manifest" > "$EXDIR/numbered/manifest"
cp "$EXDIR/schema-seam.md" "$EXDIR/numbered/"
sed -E 's/LOT-schema-seam/#1/' "$EXDIR/schema-reader.md" > "$EXDIR/numbered/schema-reader.md"
out=$(audit --session "$EXDIR/numbered/manifest")
check "a #<n> id in the draft manifest is refused as session-partial, and as nothing else (must remain refused)" \
    eq "$(refusal_codes "$out")" "session-partial "
out=$(audit --session --filed "$EXDIR/manifest")
check "a slug manifest under --filed is refused as session-partial (must remain refused)" \
    grep -qE "^spec-audit: [^:]+: session-partial: an issue not filed yet" <<<"$out"
check "the planner names session-partial" mentions session-partial
variant "an existing directory owned without its slash" owns-dir-slash schema-reader.md 's#^- src/reader.py$#- src#'
variant "a migration directory owned" migration-dir-foreign-file schema-reader.md 's#^- src/reader.py$#- src/reader.py\n- db/migrations/#'
variant "an exists: on a symbol the file lacks" seam-symbol-missing schema-reader.md 's#exists: `parse`#exists: `Schema`#'
variant "two exists: claims on one line" seam-multiple schema-reader.md 's#^(- exists: `parse` in `src/reader.py`)#\1, exists: `parse` in `src/reader.py`#'
variant "an edge the dependant reads nothing of" blocked-by-not-seam schema-reader.md '/^### Reads$/,/^$/d'
variant "an exists: on a file only inside an owned directory" seam-not-listed schema-reader.md 's#^- src/reader.py$#- src/#'
READS_STORE='s#^- src/schema.py$#- src/schema.py\n- src/store.py#'
NEEDS_LINE='s#^(- exists: `parse` in `src/reader.py`.*)$#\1\n- needs: `put` in `src/store.py` from LOT-@SLUG@#'
variant "a needs seam naming an issue that is not under Blocked by" needs-without-blocked-by schema-reader.md "$READS_STORE;${NEEDS_LINE/@SLUG@/other}"
variant "a needs seam on a blocker that does not own the path" needs-from-unknown schema-reader.md "$READS_STORE;${NEEDS_LINE/@SLUG@/schema-seam}"
# the accepted case reads store.py through the needs line alone, so it is refused without it (the blocker
# creates only src/schema.py): a one-body variant that keeps the schema read would be accepted either way
NEEDS_ONLY='s#^- src/schema.py$#- src/store.py#'
mkdir -p "$EXDIR/needs-ok"; cp "$EXDIR/manifest" "$EXDIR"/schema-*.md "$EXDIR/needs-ok/"
sed -E 's|^### Owns$|### Owns\n- src/store.py|' "$EXDIR/schema-seam.md" > "$EXDIR/needs-ok/schema-seam.md"
sed -E "$NEEDS_ONLY;${NEEDS_LINE/@SLUG@/schema-seam}" "$EXDIR/schema-reader.md" > "$EXDIR/needs-ok/schema-reader.md"
out=$(audit --session "$EXDIR/needs-ok/manifest"); rc=$?
check "the example with a needs seam, the blocker owning src/store.py, is accepted" eq "$rc" 0
check "…and the blocker ships first" grep -q "session order: schema-seam, schema-reader" <<<"$out"
sed -E "$NEEDS_ONLY" "$EXDIR/schema-reader.md" > "$EXDIR/needs-ok/schema-reader.md"
out=$(audit --session "$EXDIR/needs-ok/manifest")
check "(preservation) the same bodies without the needs line are blocked-by-not-seam" eq "$(refusal_codes "$out")" "blocked-by-not-seam "
phrase() {  # <file> <text>: the text, whitespace folded, is in the file
    grep -qF -- "$2" <(tr -s " \n" " " < "$1")
}
absent() { ! phrase "$@"; }
check "the planner's draft-id sentence is there" phrase "$PLANNER" '`--session` refuses an id written `#<n>` (`session-partial`)'
check "the planner's filed-id sentence is there" phrase "$PLANNER" 'any surviving `LOT-<slug>` (`session-partial`)'
for agent in oss-spec-planner oss-spec-auditor; do
    check "$agent no longer instructs an edge spec-audit refuses (tests it cannot run)" absent "$AGENTS/$agent.md" 'cannot run its tests without it'
    check "…nor the auditor's 'the test it cannot run without it'" absent "$AGENTS/$agent.md" 'the test it cannot run without it'
    check "$agent states an edge as the dependant's Reads" phrase "$AGENTS/$agent.md" "the dependant's Reads"
done
check "the planner says a blocker that only adds a symbol to an existing file is an edge through a needs seam" phrase "$PLANNER" 'A blocker that only adds a symbol to an existing file is an edge through a `needs:` seam: the dependant lists the file under `### Reads`, writes ``needs: `<symbol>` in `<path>` from LOT-<slug>`` under `### Seams`, and names the same blocker under `### Blocked by`; the blocker owns the file.'
check "…and no longer says it gives no legal edge (must remain refused)" absent "$PLANNER" 'gives no legal edge'
check "the planner gives the migration name example" phrase "$PLANNER" '`000007_add_x.up.sql`'
check "the schema-reader example lands its test in Tests to land" grep -q '^## Tests to land' "$EXDIR/schema-reader.md"
check "…and owns and creates the test file it lands" bash -c 'grep -c "^- tests/test_reader.py$" "$1" | grep -qx 2' _ "$EXDIR/schema-reader.md"
check "every code the planner names in backticks is a code of agent-issue-brief" python3 -I - "$PLANNER" "$ROOT/.github/agent-issue-brief" <<'PY2'
import re, sys
codes = set(re.findall(r'^    "([a-z-]+)":', open(sys.argv[2], encoding="utf-8").read(), re.M))
named = set(re.findall(r"`([a-z]+(?:-[a-z]+)+)`", open(sys.argv[1], encoding="utf-8").read())) - {"full-review"}
sys.exit(1 if named - codes else 0)
PY2
for body in schema-seam.md schema-reader.md; do
    check "the example body $body passes recap.py --profile issue" python3 "$ROOT/.github/scripts/recap.py" --profile issue "$EXDIR/$body"
done

echo "specify: the planner returns bounded parts, one fresh planner per fold, and bodies as files main reads"
# Each sentence is pinned by its own text: deleting it fails its check.
CLUSTER='cut a feature into clusters of 3 to 5 tickets, up to 6 to 8 when they are linked'
PARTS='**Return the plan in bounded parts, never in one message.**'
FRESH='**One fresh planner per fold and per cluster, never a resumed one**'
READONLY='The planner has no write tool and the agents stay read-only (a test pins it), so it returns its plan in bounded parts'
FILES='**Main writes each fenced block verbatim to the file its info string names, and every later step reads those files, never a regex over a message.**'
TITLE='the title of each issue is its manifest comment line `# title <slug>: <title>`'
check "the skill says to cut a feature into clusters" phrase "$SKILL" "$CLUSTER"
check "the planner says to cut a feature into clusters" phrase "$PLANNER" "$CLUSTER"
check "the planner returns bounded parts" phrase "$PLANNER" "$PARTS"
check "the planner part states its cap: one cluster, about 40 KB" phrase "$PLANNER" 'A part holds one cluster and stays under about 40 KB.'
check "the skill says one fresh planner per fold" phrase "$SKILL" "$FRESH"
check "the skill says why the planner returns parts (read-only agents)" phrase "$SKILL" "$READONLY"
check "the skill says main writes each fenced block to a file and reads files, never a regex" phrase "$SKILL" "$FILES"
check "the skill names the title carrier" phrase "$SKILL" "$TITLE"
check "the planner names the title carrier" phrase "$PLANNER" "$TITLE"
check "the planner example carries a title comment line per slug" eq "$(grep -c "^# title schema-" "$PLANNER")" 2
check "the planner agents stay without Write (must remain refused)" none "$(fm "$PLANNER" tools | tr ',' '\n' | tr -d ' ' | grep -x Write || true)"
check "the Codex adapter writes bodies to files too" phrase "$ADAPTER" 'write every body straight to its own file'

PART0='**Part 0** is the plan without bodies (items 1, 3 and 4 below), a **cluster table** (each cluster and the slugs it writes, in wave order, every lot and standalone slug in exactly one cluster) and the one session manifest with every row and every `# title` line.'
PARTK='**Part <k>**, a cluster, is given the run facts, part 0 and the slugs of its cluster, and returns only the `body:<slug>.md` blocks of exactly those slugs (item 2), with no manifest and no plan.'
BATCH='A cluster is an output batch, never a delivery unit: each body keeps its own `Expected size`, an epic is one unit, and an epic'"'"'s lots span clusters only if part 0'"'"'s cluster table says so; two tickets are linked when one'"'"'s `### Blocked by` names the other or they share a seam.'
INFO='An info string is `body:<slug>.md` with a slug of `[a-z0-9][a-z0-9-]*`, spec-audit'"'"'s own slug grammar, and nothing else; anything else, such as `body:../x`, `body:a/b.md`, an uppercase or a leading `-`, is refused.'
S_PART0='**Spawn part 0 first**, then one fresh planner per cluster of its cluster table, each given the step-3 inputs (the human'"'"'s messages verbatim and the source documents whole, the ledger, the research, and the run facts with the Spec checker field, the migration lines and the Demo data), part 0 inline and the slugs it writes.'
S_WC='A part'"'"'s size is the whole text main received for it, measured with `wc -c` on that text saved as it came; an oversize cluster is re-spawned as two clusters and part 0 is re-folded by a fresh planner to update its table, while an oversize part 0 stops the run: tell the human to split the feature into two sessions.'
S_FOLD='**One fold rule, for steps 4 and 5:** a fold spawn is given part 0 and the objections or findings, never bodies; it re-folds part 0, then only the clusters whose bodies change are re-spawned, and a fold that adds or renames a slug re-spawns its cluster, since the audit reads a file per slug.'
S_AUDIT='Main audits only part 0'"'"'s session manifest, once every body is written, never a part alone, and takes each issue'"'"'s title from its `# title` line.'
S_STEP4='Spawn `oss-spec-planner` again (`subagent_type: "oss-spec-planner"`) under the fold rule of step 3, passing part 0, the objections and the run facts'
OWNER='The cluster table lists lot and standalone slugs only; epic and decision bodies, and their titles, are main'"'"'s, written before the session audit (`epic: <feature>`, `decision: <what is to be decided>`).'
CHECK='Main compares each part'"'"'s info strings with that cluster'"'"'s slugs: an extra or a missing slug refuses the part and re-spawns that cluster, and main never overwrites a file another cluster wrote.'
FENCE='The `manifest` and `body:<slug>.md` blocks are fenced with four backticks, so a body that holds a three-backtick block stays whole; the closing fence is at least as long as the opening one.'
PATHNO='Main passes part 0 inline (under about 40 KB); a path is not used because a read-only agent'"'"'s Read of the scratchpad is unverified.'
check "step 4 spawns under the one fold rule with part 0, not the whole plan" phrase "$SKILL" "$S_STEP4"
check "the planner says the table lists lot and standalone slugs only, epic and decision bodies being main's" phrase "$PLANNER" "$OWNER"
check "the skill says the same" phrase "$SKILL" "$OWNER"
check "main checks each part's info strings against its cluster's slugs" phrase "$SKILL" "$CHECK"
check "the planner fences blocks with four backticks" phrase "$PLANNER" "$FENCE"
check "the skill fences blocks with four backticks" phrase "$SKILL" "$FENCE"
check "the skill says why part 0 is passed inline and not by path" phrase "$SKILL" "$PATHNO"
check "step 7.6 takes the title from its # title line" phrase "$SKILL" 'title from its `# title <slug>: <title>` line'
check "the manifest is in part 0 only (planner)" phrase "$PLANNER" 'in part 0 only'
check "the cluster part keeps to the table" phrase "$PLANNER" 'Keep to the table'
check "the planner states spec-audit's slug grammar, read from spec-audit itself" bash -c 'g=$(sed -nE "s/^SLUG = re.compile\(r\"(.*)\"\)/\1/p" "$1"); [ -n "$g" ] && grep -qF -- "\`$g\`" <(tr -s " \n" " " < "$2")' _ "$AUDIT" "$PLANNER"
check "an example body with an inner three-backtick block survives intact (two fence lines, the line after them kept)" \
    bash -c '[ "$(grep -c "^\`\`\`$" "$1")" = 2 ] && grep -q "^parse of a valid file" "$1" && grep -q "^## Questions\|^## Tests to land" "$1"' _ "$EXDIR/schema-reader.md"
check "the planner defines part 0 (plan, cluster table, the one session manifest)" phrase "$PLANNER" "$PART0"
check "the planner defines a cluster part (inputs and slugs only, no manifest)" phrase "$PLANNER" "$PARTK"
check "the planner says a cluster is an output batch, and what linked means" phrase "$PLANNER" "$BATCH"
check "the planner limits an info string to body:<slug>.md" phrase "$PLANNER" "$INFO"
check "the skill limits an info string and refuses body:../x" phrase "$SKILL" "$INFO"
check "the skill spawns part 0 first, then one fresh planner per cluster with the step-3 inputs, part 0 and its slugs" phrase "$SKILL" "$S_PART0"
check "the skill measures each part with wc -c and splits an oversize one" phrase "$SKILL" "$S_WC"
check "the skill says how a fold asks for parts" phrase "$SKILL" "$S_FOLD"
check "the skill audits only part 0's session manifest and takes titles from # title" phrase "$SKILL" "$S_AUDIT"
check "the planner no longer says a part can be audited alone (must remain refused)" absent "$PLANNER" 'audited alone'
check "the planner no longer says 'One answer, in this order' (must remain refused)" absent "$PLANNER" 'One answer, in this order'
check "the Codex adapter says parts and clusters do not apply to a single context" phrase "$ADAPTER" 'Parts, clusters and one fresh planner per fold do not apply to a single-context agent.'
check "the example info strings all fit the body:<slug>.md grammar" python3 -I - "$PLANNER" <<'PY3'
import re, sys
infos = re.findall(r"^`{3,}(body:\S*)$", open(sys.argv[1], encoding="utf-8").read(), re.M)
sys.exit(0 if infos and all(re.fullmatch(r"body:[a-z0-9][a-z0-9-]*\.md", i) for i in infos) else 1)
PY3

echo "specify: source documents are input, a cut one stops the run, every ask has an exit, a test whose assertion changes has an owner, an exists: seam is today's"
pin() {  # <file> <text>: the text, whitespace folded and trimmed, is in the file
    local p; p=$(tr -s ' \n' ' ' <<<"$2"); p=${p# }; p=${p% }
    phrase "$1" "$p"
}
tpin() {  # <text>: the same, in the lot body template on stdin
    local p; p=$(tr -s ' \n' ' ' <<<"$1"); p=${p# }; p=${p% }
    grep -qF -- "$p" <(tr -s ' \n' ' ' <<<"$TEMPLATE")
}
read -r -d '' E1 <<'EOF'
**Keep the human's own words, and the source documents they point to.** Every message in which they asked for something or decided something is input to steps 3 to 8, verbatim — a paraphrase is where a requirement gets lost — and so is every source document they point to (a page, a brief, a spec), whole (a step-5 fold gets the line the auditor quotes). **Read each one to its end, following any continuation or next page, before planning.** A source document looks cut when it shows an unread continuation, a last heading with nothing under it, or a reference to a part of itself it does not hold; a reference to another document is no sign, and an excerpt the human gave as one is whole as given. Fetch one that looks cut again; if it still does, stop and tell the human, who supplies the rest or says where it ends; pass their answer with the document. A source document that cannot be fetched at all stops the run the same way. **A cut source stops the run wherever it is found**, by you, the planner or an auditor: no fold, no presentation and no filing until it is whole or the human has delimited it, and its missing part never becomes an open decision or a `## Questions` entry. When it clears, the run goes back to step 3 with the whole document: a fresh part 0, then step 4 and step 5 once each on the new plan, which is not a second pass of the old one.
EOF
read -r -d '' E3A <<'EOF'
**An existing test that ranges over what the plan adds has an owner too, and so has one whose assertion or fixture must change with a literal or a behaviour a lot changes.**
EOF
read -r -d '' E3B <<'EOF'
or list it as an integrator path, and grep the same way for the literal or the symbol a lot changes, giving each test whose assertion or fixture must change with it to that lot or to an integrator path; `### Reads` grants no write. A test that only has to stay green, unedited, needs no owner.
EOF
read -r -d '' P2 <<'EOF'
**A source document that looks cut stops the run.** The signs are an unread continuation, a last
heading with nothing under it, or a reference to a part of itself it does not hold, unless the
human gave it as an excerpt or said where it ends; a reference to another document is no sign. Name the document and the sign under item 4, and plan
nothing from the missing part, a `## Questions` entry for it included. In a cluster part, write that
line before the first body block: main stops on it and never re-spawns the cluster for it.
EOF
read -r -d '' P3 <<'EOF'
So is an existing test whose assertion or fixture must change with a literal or a behaviour a lot
changes: grep for the literal or the symbol and route it the same way; a hit that stays green
unedited needs no owner.
EOF
read -r -d '' P4 <<'EOF'
the symbol itself is never checked. An `exists:` line describes the default branch as it is today, never what the lot will make of it.
EOF
read -r -d '' A2 <<'EOF'
- **Every ask, every decision and every source requirement lands somewhere.** Each thing the human
  asked for or decided, and each requirement of a source document they point to, is carried by an
  issue of this run (its brief or its seams, or, while it is open, a `## Questions` entry in every
  issue it holds back) or leaves by one of three exits, each with its citation: a non-goal, citing
  the human's words or the ledger row that settled it; the default branch, quoting the `file:line`
  that already does what it asks; an open issue you were given, with the line that carries it.
  List each with where it went. An orphan is a gap, and so is an exit without its citation; a
  non-goal no decision of the human's settled is a gap that needs their decision.
- **No source document looks cut.** The signs are an unread continuation, a last heading with
  nothing under it, or a reference to a part of itself it does not hold, unless the human gave it
  as an excerpt or said where it ends; a reference to another document is no sign. Report one first: the run stops on it until main fetches it whole or the human
  supplies the rest or delimits it, and whatever the plan made of the missing part, a
  `## Questions` entry for it included, is a gap.
EOF
read -r -d '' A3 <<'EOF'
every node of a tenant), and those whose assertion or fixture must change with a literal or a behaviour a lot changes (grep for the literal or the symbol): one that no lot owns
EOF
read -r -d '' A4 <<'EOF'
For an `exists:` seam, read the cited line and enough of the code around it to establish what it does today: a description of what a lot will make of the symbol, rather than what the code does today, is a gap.
EOF
read -r -d '' F3 <<'EOF'
- **Each ask and decision**, and each requirement of a source document the human points to, is
  listed with the issue and the line that carries it, or with the exit the plan's
  `## Completeness check` records for it (a non-goal, the default branch, an open issue) and its
  citation. You check that the exit and its citation are recorded, not that the citation holds:
  the plan's auditor checked that. An open decision is carried only by a `## Questions` entry in
  every issue it holds back or, when no issue of this run depends on it, by a decision issue you were given. Anything neither carries is a gap.
EOF
AUDITOR=$AGENTS/oss-spec-auditor.md
FILED=$AGENTS/oss-spec-filed-auditor.md
check "step 1 keeps the source documents, reads each to its end, stops on a cut one and restarts at step 3 (E1)" pin "$SKILL" "$E1"
check "step 3 owns a test whose assertion or fixture must change, opening (E3)" pin "$SKILL" "$E3A"
check "step 3 routes it to the lot or an integrator path (E3)" pin "$SKILL" "$E3B"
check "step 4 passes the source documents whole (E4)" pin "$SKILL" "passing part 0, the objections and the run facts, with the source documents whole:"
check "step 5 gives the auditor each source document whole (E5)" pin "$SKILL" "1. the human's messages verbatim, and each source document they point to, whole;"
check "step 5 gives the auditor the open issues already carrying part of the ask (E6)" pin "$SKILL" "their delivery units and the hot-file table, and the open issues step 1 found already carrying part of the ask, each with the line that carries it"
check "step 5 records each exit with its citation (E7)" pin "$SKILL" "or left open, each ask, decision or source requirement no issue of this run carries, with its exit (a non-goal, the default branch, an open issue) and its citation,"
check "step 6 shows each exit on its own line (E8)" pin "$SKILL" "the completeness check's result with each ask, decision or source requirement no issue of this run carries on its own line, with its exit and its citation,"
check "step 8 gives the filed auditor the source documents, the check and the answers (E9)" pin "$SKILL" "Give it, inline: the human's messages verbatim and the source documents whole, the ledger, the plan's \`## Completeness check\`, the closed \`decision\` issues with their answers, and those bodies."
check "the planner is given the source documents (P1)" pin "$PLANNER" "the human's own words and the source documents they point to, the decision ledger,"
check "the planner stops on a cut source (P2)" pin "$PLANNER" "$P2"
check "the planner owns a test whose assertion or fixture must change (P3)" pin "$PLANNER" "$P3"
check "the planner's exists: line is the default branch as it is today (P4)" pin "$PLANNER" "$P4"
check "the planner's worked example describes today, not the lot's work (P6)" pin "$PLANNER" '- exists: `parse` in `src/reader.py` — a function that takes no argument and returns nothing today'
check "the template's tagged seam line says what it is on the default branch today (P5)" tpin '- exists: `<symbol>` in `<path/to/file.ext>` — <what it is on the default branch today>'
check "the template's tagged seam line no longer says quoted from the epic" none "$(grep -F 'exists:' <<<"$TEMPLATE" | grep -F 'quoted from the epic')"
check "(preservation) the template's untagged seam line keeps quoted from the epic" tpin '- <a seam this plan creates, quoted from the epic>'
check "the auditor is given the source documents (A1)" pin "$AUDITOR" "the human's own messages verbatim and each source document they point to, whole, the decision ledger,"
check "the auditor is given the open issues already carrying part of the ask (A1)" pin "$AUDITOR" "human or blocked, the open issues already carrying part of the ask, each with the line that carries it, and the run facts"
check "the auditor asks for an exit with its citation and reports a cut source first (A2)" pin "$AUDITOR" "$A2"
check "the auditor owns a test whose assertion or fixture must change (A3)" pin "$AUDITOR" "$A3"
check "the auditor reads the line an exists: seam cites (A4)" pin "$AUDITOR" "$A4"
check "the filed auditor reads the exits of the completeness check (F1)" pin "$FILED" "never the plan they came from, save the exits its \`## Completeness check\` records: what an issue builds is read from its body alone."
check "the filed auditor is given the sources, the check and the answers (F2)" pin "$FILED" "with the human's own messages verbatim, each source document they point to, whole, the decision ledger, the plan's \`## Completeness check\` and the closed decision issues with their answers. You hold nothing else."
check "the filed auditor lists each ask and requirement with its issue or exit (F3)" pin "$FILED" "$F3"
check "(must remain refused) a decision issue alone does not carry a decision a lot depends on" phrase "$FILED" 'or, when no issue of this run depends on it, by a decision issue you were given'
check "(must remain refused) the old unconditional decision-issue wording is gone" absent "$FILED" 'or by a decision issue you were given'
check "(must remain allowed) a Questions entry in every held-back issue still carries an open decision" phrase "$FILED" 'An open decision is carried only by a'
check "SKILL.md no longer holds the old step-1 opening" absent "$SKILL" "**Keep the human's own words.**"
check "SKILL.md no longer holds the old step-3 test opening" absent "$SKILL" "**An existing test that ranges over what the plan adds has an owner too.**"
check "SKILL.md no longer holds the old step-4 input end" absent "$SKILL" "passing part 0, the objections and the run facts:"
check "SKILL.md no longer holds the old step-5 item 1" absent "$SKILL" "1. the human's messages verbatim;"
check "SKILL.md no longer holds the old step-8 input list" absent "$SKILL" "Give it, inline: the human's messages verbatim, the ledger,"
check "the planner no longer holds the old inputs" absent "$PLANNER" "the human's own words, the decision ledger,"
check "the planner no longer holds the old example" absent "$PLANNER" "the function to extend"
check "the auditor no longer holds the old inputs" absent "$AUDITOR" "the human's own messages verbatim, the decision ledger,"
check "the auditor no longer holds the old bullet" absent "$AUDITOR" "maps to a lot, a seam or a stated non-goal"
check "the filed auditor no longer holds the old opening" absent "$FILED" "never the plan they came from. You are read-only"
check "the filed auditor no longer holds the old inputs" absent "$FILED" "verbatim and the decision ledger. You hold nothing else."
check "the filed auditor no longer holds the old bullet" absent "$FILED" "is listed with the issue and the line that carries it. Anything no issue carries is a gap."
check "(preservation) the planner still says ranges over what the plan adds, once" eq "$(tr -s ' \n' ' ' < "$PLANNER" | grep -oF 'ranges over what the plan adds' | wc -l | tr -d ' ')" 1
check "(preservation) the skill keeps needs no owner" phrase "$SKILL" "needs no owner"
check "(preservation) the auditor keeps its route for a decision a lot would have to invent" phrase "$AUDITOR" '**A decision a lot would have to invent is a `## Questions` entry**, never a blocker.'
check "(preservation) the Codex adapter plays step 1 as written" pin "$ADAPTER" "Its steps 0, 1, 2, 6, 7, 9 and 10 are yours exactly as written"

echo "specify: the extractor lists every requirement with no plan in view, main gives each number one evidenced state"
EXTRACTOR=$AGENTS/oss-spec-extractor.md
read -r -d '' X1 <<'EOF'
**Number every requirement before planning, with a reader that never sees the plan.** Once each source is read to its end, spawn `Agent` with `subagent_type: "oss-spec-extractor"` once per source document and once for the human's own messages, all in one message, each given only its document whole and a prefix of its own for its numbers (A, B, … for the documents, M for the messages), never the plan, the ledger, the research or your restatement of the ask. The human's messages are a document like the others, and the only one when they point to none: no document is asked for when they point to none. A document over about 30 KB, measured with `wc -c` on it as saved, goes to two or more spawns, each given it whole and told which part (top-level headings, or messages) it lists. A spawn that returns no list is retried once as it was. A list that does not end on its count line was cut: give that part to two spawns, once, each with a prefix of its own (a split document's parts never share one); a part still cut, or a spawn that still returns no list after its one retry, stops the run for that part: tell the human which part could not be listed and offer to split the session, as for an oversize part 0. Past about 100 KB of lists in all, tell the human to split the session. A step-2 answer already recorded in the ledger is numbered by you with its own fragment after the last row; any other message that asks or decides something after the lists came back is listed in one spawn with a prefix of its own the same way, and a row it overturns leaves as a non-goal that cites it. A cut sign a list reports is a claim: check it against the signs above, and treat only one that holds as above. A source that clears after its list came back, because the human supplied the rest or said where it ends, is listed again, whole, by a spawn with a prefix of its own. The earlier list's rows for that source leave the record, replaced by the new list's.
EOF
read -r -d '' X2 <<'EOF'
**The lists are a net, not the universe of the ask.** A list can miss a requirement or read one backwards, and an ask with no number, a negation, a direction or a consequence the design reveals can be missing from all of them: the fragment is the requirement, a reading that differs from it is wrong, and the step-5 auditor still reads every source itself. Keep one disposition record, a file in the session scratchpad, giving every number exactly one state:

- **carried**: an open issue `#<n>` whose body you fetched holds the line, quoted verbatim, and `grep -F` finds the quote in that body file; a quote it does not find carries nothing;
- **out**: a non-goal citing the human's words or the ledger row that settled it, the default branch quoting the `file:line` that already does it, or, for a row that only informs and that no issue needs, its own fragment; a list's done or out tag says what the source says and is never the evidence, and a number the human puts off without dropping it is open, not out;
- **open**: a decision not made yet, carried by a `## Questions` entry in every issue it holds back or, when no issue of this run depends on it, by a decision issue (step 7), never by a memory file or a note, and also a ledger row marked open (step 2), which is how it reaches the planner;
- **to plan**: every other number, and every number whose state you cannot evidence in the code or a fetched body.
EOF
read -r -d '' X3 <<'EOF'
A number only partly carried, done or decided is split into `<id>a` and `<id>b`, each with its own state: partly is not a state. States are settled by reading, never by asking the human number by number; step 2 asks only what changes the plan. A follow-up promised for the rest counts only once that issue exists and its fetched body holds the line. The rows to plan go to every spawn that writes part 0 (step 3 and each fold of steps 4 and 5), whose cluster table gives each slug the numbers it carries, as ranges, and each cluster spawn gets the rows its slugs' ranges hold; exits stay in the record and part 0 lists no number by state, an open number reaching the planner as its open ledger row; a row part 0 lists as carried by no slug gets a state with its evidence from you, or part 0 is re-spawned once. A gap found after the filing goes through `issue-edit` under step 9's rules, or into a new issue through steps 3 to 9. **When the human asks whether anything was forgotten**, at any step or after the filing, re-read the sources and the bodies as fetched, the exits already claimed included, against the record; never answer from memory.
EOF
read -r -d '' X5 <<'EOF'
7. the disposition record of step 1 (every number with its fragment, its state and its evidence) and the ranges part 0 gives each slug.
EOF
read -r -d '' X6 <<'EOF'
The numbers the auditor names as not checked go, before any fold, to one more spawn of the same auditor with the same inputs, told to run the disposition-record bullet on those numbers alone (one more Opus pass, so only on the numbers named): that spawn completes this pass, it is not a second one, and a number it still leaves unchecked is shown at step 6 as unchecked.
EOF
read -r -d '' X7 <<'EOF'
The disposition record stays a file in the session scratchpad, never in a body: the section gives its count line and names by number and fragment each row no issue of this run carries.
EOF
read -r -d '' X8 <<'EOF'
the hot-file table, the disposition record's count line (`<N> numbers: <a> carried, <b> out, <c> open, <d> to plan, of which <e> unchecked`), the completeness check's result
EOF
read -r -d '' X9 <<'EOF'
4. **A decision issue per open decision whose owner is outside the session, or that the human left open in the session with no issue of this run depending on it** (`decision: <what is to be decided>`, label `decision`, who closes it), filed first.
EOF
read -r -d '' A5 <<'EOF'
- **The disposition record, when you are given one, is checked, never copied.** Main numbered every
  requirement of each source with a reader that never saw the plan, and gave each number one state:
  carried by an open issue with its line quoted, out with its citation, open, or to plan, with the
  slug whose range holds it. It stands for the list the first bullet asks for. Check each state's
  evidence against the source and the bodies: a carrying line or a citation that does not answer its
  fragment (a reading that inverts it included), a done or out tag standing as its own evidence, a
  number with no state, a number to plan that no slug's range holds or whose slug's body does not
  carry it, and a follow-up promised for it that no issue holds are each a gap, named by number with
  the line it comes from. Report defects only, and end with the numbers you did not check, or "every
  number checked". The record is a net, not the ask: you still read each source yourself, and an ask
  it gives no number is a gap. A number whose decision no issue of this run depends on is carried by the decision issue step 7 files for it; one a lot depends on also needs that lot's `## Questions` entry. Given only numbers, run this bullet on them alone.
EOF
read -r -d '' F4 <<'EOF'
- **A follow-up counts only where it is filed.** A body that sends part of an ask to a follow-up, or
  says another issue carries it, is a gap unless that issue is one of the bodies you were given or an
  exit the `## Completeness check` records with its quoted line.
EOF
read -r -d '' P7 <<'EOF'
- **When the caller gives you numbered rows to plan**, part 0's cluster table also gives each slug the
  numbers its body carries, as ranges (A12-A30, A41), and every row given sits in the ranges of at
  least one slug or is listed in part 0 with why no slug carries it; every other number stays the
  caller's. A cluster part's bodies carry every row the caller gives it.
EOF
check "the skill numbers every requirement with a reader that never sees the plan (X1)" pin "$SKILL" "$X1"
check "the skill keeps the lists a net and one disposition record, four states (X2)" pin "$SKILL" "$X2"
check "the skill triages each number to one state, never by asking (X3)" pin "$SKILL" "$X3"
check "the skill's who-does-what row names the extractor (X4)" phrase "$SKILL" '| 1 | main, and `oss-spec-extractor` once per source |'
check "step 5 hands the auditor the disposition record (X5)" pin "$SKILL" "$X5"
check "step 5 re-spawns the auditor for the numbers it did not check (X6)" pin "$SKILL" "$X6"
check "step 5 keeps the record out of every body (X7)" pin "$SKILL" "$X7"
check "step 6 shows the count line before the completeness check's result (X8)" pin "$SKILL" "$X8"
check "step 7.4 files a decision issue for an open decision no issue depends on (X9)" pin "$SKILL" "$X9"
check "step 8 fetches every lot, standalone and decision issue the run filed" pin "$SKILL" "the epic, every lot and standalone issue, and every decision issue this run filed"
check "the extractor says: you never see the plan, the ledger or the research" pin "$EXTRACTOR" "you never see the plan, the ledger or the research"
check "the extractor says: Never merge two requirements to save rows." pin "$EXTRACTOR" "Never merge two requirements to save rows."
check "the extractor says: It never replaces the fragment, and where the two differ the fragment wins" pin "$EXTRACTOR" "It never replaces the fragment, and where the two differ the fragment wins."
check "the extractor says: A tag says what the document says, never that it is true" pin "$EXTRACTOR" "A tag says what the document says, never that it is true."
check "the extractor says: You report them and go on listing what is there;" pin "$EXTRACTOR" "You report them and go on listing what is there; main checks each sign and decides whether the run stops."
check "the extractor says: Main reads a list without it as cut." pin "$EXTRACTOR" "Main reads a list without it as cut."
check "the extractor is a net, not a guarantee" phrase "$EXTRACTOR" "A net, not a guarantee."
check "the auditor checks the disposition record, never copies it (A5)" pin "$AUDITOR" "$A5"
check "the filed auditor counts a follow-up only where it is filed (F4)" pin "$FILED" "$F4"
check "the planner gives each slug the numbers it carries as ranges (P7)" pin "$PLANNER" "$P7"
check "the Codex adapter writes the lists itself and says no independent extractor ran" pin "$ADAPTER" "before you write any plan; the context that lists them then plans them, so say in the plan that no independent extractor ran"
check "the Codex adapter names the spawns that do not apply to it (C3)" phrase "$ADAPTER" 'the splits by size, the late-message spawn and the completion spawn of step 5 do not apply to you'
check "the Codex adapter reads the extractor's file" phrase "$ADAPTER" 'Read `.claude/agents/oss-spec-extractor.md`'
check "the Codex adapter's step list includes step 1" phrase "$ADAPTER" "per steps 1, 3, 5 and 8 below"
check "the Codex adapter carries no count of agents (must remain refused)" absent "$ADAPTER" "spawns three read-only agents"
check "the extractor never stops the run itself (must remain refused)" absent "$EXTRACTOR" "stop the run"
check "a reference to another document is no sign (must remain allowed)" phrase "$EXTRACTOR" "a reference to another document is no sign"
check "(preservation) the skill keeps one question at a time" phrase "$SKILL" "**One question at a time**"
check "(preservation) the skill keeps one pass, not a loop" phrase "$SKILL" "**One pass, not a loop.**"

echo "specify: the filed auditor names every kind it reads, step 3 and step 7 carry no stale count or omission, the template has no epic-only opening, a fetched page is held to its hidden content"
AUDFILED=$AGENTS/oss-spec-filed-auditor.md; AUDPLAN=$AGENTS/oss-spec-planner.md
check "the filed auditor names every issue kind it reads (AUD1)" pin "$AUDFILED" "You audit what the builders will actually read, as filed: the epic, every lot and standalone issue, and every decision issue this run filed."
check "the filed auditor old opening is gone (must remain refused)" absent "$AUDFILED" "the epic and every lot issue as filed"
check "the filed auditor placeholder check names the token (AUD2)" pin "$AUDFILED" 'No `LOT-<slug>` placeholder survives in any body'
check "the filed auditor old placeholder wording is gone (must remain refused)" absent "$AUDFILED" "No lot slug placeholder"
check "step 3 check list carries no count (AUD3)" pin "$SKILL" "These are yours to check on what comes back:"
check "step 3 stale count is gone (must remain refused)" absent "$SKILL" "Three things are yours to check"
check "step 7 names standalone issues in its recap list (AUD4)" pin "$SKILL" "the epic, each lot, each standalone issue, each decision issue — opens with the plain French recap"
check "step 7 names standalone issues in its profile clause (AUD5)" pin "$SKILL" "a lot, a standalone issue or a decision issue the four issue bullets"
check "step 7 old recap list is gone (must remain refused)" absent "$SKILL" "the epic, each lot, each decision issue — opens"
check "step 7 old profile clause is gone (must remain refused)" absent "$SKILL" "a lot or a decision issue the four issue bullets"
for f in "$SKILL" "$AGENTS/oss-spec-planner.md" "$AGENTS/oss-spec-filed-auditor.md" "$AGENTS/oss-spec-auditor.md"; do
    check "${f#$ROOT/} says the recap is owed where the project's AGENTS.md carries the recap rule" \
        bash -c 'tr "\n" " " < "$1" | grep -qE "wherever the project.s AGENTS.md carries the recap rule|Where the project.s AGENTS.md carries the recap rule|where the project.s AGENTS.md carries the recap rule"' _ "$f"
done
check "the template goal line has no epic-only opening (AUD6)" grep -qxF '<goal, two or three lines>' <<<"$TEMPLATE"
check "the planner says a lot of an epic opens its goal so and a standalone issue never does (AUD7)" pin "$AUDPLAN" 'The template serves a standalone issue and a lot alike: a lot of an epic opens its goal with "Part of the epic.", and a standalone issue, which merges alone, never does.'
read -r -d '' WEB1 <<'EOF'
A source document fetched from a web page or an app may hide content behind collapsed or nested sections, table rows and cells or lazy loading, and a fetch that misses it may show none of the signs above. For each such document the human points to (a continuation or next page is part of it, a linked document is not), capture it by expanding the interface, by an export or by a structured fetch, then check that the capture holds that hidden content, and record in the ledger what you checked: what the capture is, which hidden parts you found in it, and any omission left. If a part is still missing, or coverage still uncertain, after another fetch, stop and tell the human, as for a cut source, unless the human gave it as an excerpt.
EOF
check "step 1 closes with the web-page coverage rule (WEB1), on the same physical line as the paragraph E1 holds" grep -qxF "$E1 $WEB1" "$SKILL"

echo "specify: a wire contract is a seam, order on one file is no edge, one open blocker"
LOTSDOC=$ROOT/docs/lots.md; DECFILE=$ROOT/docs/decisions/2026-11-25-wire-seams-and-one-open-blocker.md
read -r -d '' L1 <<'EOF'
**A wire contract is a seam, never an edge.** An issue that reaches another's output only across a language or process boundary (an HTTP route, a JSON payload, a code another process reads) declares it under `### Seams` with ``serves: `<field or route>` from #<n> — <shape>; sample `<literal>` `` (`LOT-<slug>` before filing), lists none of that issue's files under `### Reads` and leaves it out of `### Blocked by`. It does so only when either merge order leaves the product usable: the feature stays inert, or the consumer shows its named absent state, until both issues have landed. A consumer that cannot work, or would show a wrong value, until the producer has landed carries a real edge: a `needs:` naming the route or payload symbol in the file that defines it, with that file under `### Reads` and the producer under `### Blocked by`, never a bare entry. Its How to test shows the absent state or the sample, never the other issue's live value. This is the one exception to a shared seam shipping first as an issue the units that read it are blocked by: here the shared part is the literal sample, not a file. Both issues pin that literal sample in a `## Tests to land` case, the sample carries the unit or the scale when the field has one, and the consumer adds a case where the field is absent, read as a named state, never as nothing declared. An import stays a `needs:` seam or a read of a file the other creates. spec-audit parses no `serves:` line and each side's tests pass on its own fixture, so a contract the two sides read differently is caught by no gate: the sample pinned in both is the only automatic guard. The rule holds across delivery units; the lots of one epic keep exclusive ownership and the registry files stay the integrator's.
EOF
check "docs/lots.md carries the wire-contract bullet (L1)" pin "$LOTSDOC" "$L1"
read -r -d '' L2 <<'EOF'
**Order on one file is no edge.** Two issues that write one file meet in the resync (`docs/agent-loop.md` § No file holds), never through a `### Blocked by` entry, nor by asking `maestro:go` for one only after the other merges; a project that holds files instead of resyncing meets the same two issues as a queue wait, not as an edge. A sentence that only orders two writers of one file is deleted, never turned into a `needs:` seam. A `needs:` seam names a symbol the dependant calls or reads (a consumer that calls a route reads the symbol that defines it); one that only says where the dependant's own line goes (a mount, a registry row, a route entry) is dropped with its Blocked-by entry. A line that registers one thing in the shared file (one route, one mount) has one owning issue, since two clean patches can both add it.
EOF
check "docs/lots.md carries the one-file bullet (L2)" pin "$LOTSDOC" "$L2"
read -r -d '' L3 <<'EOF'
**At most one open blocker that is not an ancestor of another.** An open blocker is one not yet merged, even if it carries `maestro:go`; an ancestor of a blocker is an issue that blocker is blocked by, directly or through others. Of an issue's open blockers, at most one is not an ancestor of another of them; a second is cut by a `serves:` seam, or the two are ordered on a real seam between them, and when neither applies the plan keeps both and says why. `### Blocked by` stays complete: an entry a real seam proves is never dropped because another blocker already orders it. Maestro, where the project stacks, stacks an issue on its blocker's pull request only when that blocker is the issue's only open blocker that is not an ancestor of another, so a second such blocker costs the wait for its merge.
EOF
check "docs/lots.md carries the one-open-blocker bullet (L3)" pin "$LOTSDOC" "$L3"
read -r -d '' PL1 <<'EOF'
A wire contract is no edge either: a lot that reaches another's output only across a language or process boundary, and only when either merge order leaves the product usable, writes ``serves: `<field or route>` from LOT-<slug> — <shape>; sample `<literal>` `` under `### Seams`, lists none of its files under `### Reads` and leaves it out of `### Blocked by`, and both lots pin that sample in `## Tests to land`, the consumer with a case where the field is absent, the sample carrying the unit or the scale when the field has one, and its How to test showing the absent state or the sample, never the other's live value (`docs/lots.md` § Delivery units); this is the one exception to a shared seam shipping first. A consumer that cannot work, or would show a wrong value, until the producer has landed carries a real edge: a `needs:` naming the route or payload symbol in the file that defines it, with that file under `### Reads` and the producer under `### Blocked by`, never a bare entry. A `needs:` seam names a symbol the dependant calls or reads; one that only says where its own line goes is dropped with its Blocked-by entry. A lot keeps at most one open blocker that is not an ancestor of another of its blockers: a second is cut by a `serves:` seam or the two are ordered on a real seam, and when neither applies the plan says why; `### Blocked by` stays complete.
EOF
check "the planner carries the wire, one-file and one-blocker sentences (PL1)" pin "$PLANNER" "$PL1"
read -r -d '' PL2 <<'EOF'
A `serves:` line is untagged for spec-audit; the auditor locates it in the two bodies, never in the tree.
EOF
check "the planner says a serves line is untagged (PL2)" pin "$PLANNER" "$PL2"
read -r -d '' TPL <<'EOF'
serves: `<field or route>` from LOT-<slug> — <shape>; sample `<literal>` — <a wire contract: none of that issue's files under Reads, no Blocked-by entry for it>
EOF
check "the lot body template carries a serves line (TPL)" tpin "$TPL"
read -r -d '' AU1 <<'EOF'
A lot whose how-to-test or output reads another lot's work is blocked by it even if its unit tests use a fixture, unless it reads that work only through a `serves:` seam, and its How to test shows the absent state or the sample, never the producer's live value.
EOF
check "the auditor reads a lot through a serves seam as unblocked (AU1)" pin "$AUDITOR" "$AU1"
read -r -d '' AU2 <<'EOF'
An edge whose dependant reaches the blocker only across a language or process boundary, when either merge order leaves the product usable, is a gap, cut by a `serves:` seam; so is a `needs:` that only says where the dependant's own line goes, and a plan that asks `maestro:go` for one writer of a file only after another merges. A `serves:` seam whose consumer cannot work, or would show a wrong value, until the producer has landed is a gap too. A consumer that cannot work, or would show a wrong value, until the producer has landed carries a real edge: a `needs:` naming the route or payload symbol in the file that defines it, with that file under `### Reads` and the producer under `### Blocked by`, never a bare entry. An issue with more than one open blocker that is not an ancestor of another of its blockers is a gap, unless the plan says why no `serves:` seam cuts the second and no real seam orders the two.
EOF
check "the auditor flags a wire edge, a placement needs, a late go and a second open blocker (AU2)" pin "$AUDITOR" "$AU2"
read -r -d '' AU3 <<'EOF'
A `serves:` seam is located in the two bodies, not the tree: the same literal sample in a `## Tests to land` case of each, and the consumer's case where the field is absent; a sample that differs, or no absent-field case, is a gap, and the sample carries the unit or the scale when the field has one.
EOF
check "the auditor locates a serves seam in the two bodies (AU3)" pin "$AUDITOR" "$AU3"
read -r -d '' SK1 <<'EOF'
- **A wire contract or an order on one file is no edge, and a unit keeps at most one open blocker that is not an ancestor of another** (`docs/lots.md` § Delivery units): the contract is a `serves:` seam with one literal sample (the one exception to a shared seam shipping first), the two writers of one file meet in the resync, and a second such blocker is cut by a `serves:` seam or ordered on a real seam, or the plan says why both stay.
EOF
check "the skill step 3 carries the wire-contract check (SK1)" pin "$SKILL" "$SK1"
read -r -d '' SK2 <<'EOF'
a symbol reached only across a language or process boundary, when either merge order leaves the product usable, becomes a `serves:` seam, with no `### Blocked by` entry, the file out of `### Reads` and the sample pinned in both bodies
EOF
check "the seam-symbol-missing row carries the wire clause (SK2)" pin "$SKILL" "$SK2"
read -r -d '' SK3 <<'EOF'
an entry that only orders two writers of one file leaves `### Blocked by` |
EOF
check "the blocked-by-not-seam row carries the same-file clause (SK3)" pin "$SKILL" "$SK3"
read -r -d '' FA1 <<'EOF'
- **A `serves:` seam carries its proof, and needs no `### Blocked by` entry**: the same literal sample is in a `## Tests to land` case of both bodies and the consumer has a case where the field is absent; a missing or differing sample, a sample without the unit or the scale the field has, or no absent-field case is a gap. A `serves:` line with no blocker is not a gap, and a producer outside the bodies you hold (a `serves:` line naming an issue filed in an earlier run) is reported as unverified, not as a gap.
EOF
check "the filed auditor reads a serves seam by its proof (FA1)" pin "$FILED" "$FA1"
read -r -d '' SK4 <<'EOF'
a sentence that only orders two writers of one file is deleted, never turned into a `needs:` seam
EOF
check "the label-hold-prose row carries the same-file clause (SK4)" pin "$SKILL" "$SK4"
check "the decision file carries the wire exception" pin "$DECFILE" 'A wire contract is a `serves:` seam, never an edge.'
check "the decision file carries the one-file rule" pin "$DECFILE" 'Order on one file is no edge.'
check "the decision file carries the one-open-blocker rule" pin "$DECFILE" 'An issue keeps at most one open blocker that is not an ancestor of another.'
read -r -d '' AU4 <<'EOF'
A seam several units read ships first, as one standalone issue. A wire contract is the one exception: it is a `serves:` seam, not a shared seam issue.
EOF
check "the auditor excepts a wire contract from the shared seam issue (AU4)" pin "$AUDITOR" "$AU4"
check "the decision file supersedes the shared-seam rule without editing it" pin "$DECFILE" 'for a wire contract only; that file is not edited.'
check "the old auditor sentence end no longer ends the sentence (must remain refused)" absent "$AUDITOR" 'even if its unit tests use a fixture.'
check "the auditor's rewritten sentence keeps its start" pin "$AUDITOR" "A lot whose how-to-test or output reads another lot's work is blocked by it even if its unit tests use a fixture, unless"

echo "specify: the skill runs without Maestro"
# section <file> <heading line>: the lines from the heading to the next level-2 heading, folded to one line.
section() {
    awk -v h="$2" '$0 == h { on = 1; print; next } on && /^## / { exit } on { print }' "$1" | tr -s ' \n' ' '
}
WM=$(section "$SKILL" '## Without Maestro')
check "SKILL.md holds exactly one line '## Without Maestro'" eq "$(grep -c '^## Without Maestro$' "$SKILL")" 1
for token in 'held by Maestro' 'Maestro eligibility pending' '.maestro.yml' 'agent-write-boundary' 'agent-migrations' 'integrator' 'agent-ready' 'boundary-refuses' 'migration-dir-' 'issue-edit --relaunch' 'maestro:go'; do
    check "§ Without Maestro names $token" grep -qF -- "$token" <<<"$WM"
done
check "§ Without Maestro says the module adds the steps back when it is on" \
    grep -qF 'With the maestro module on, every step runs as written' <<<"$WM"
check "§ Without Maestro keeps the tier and size lines on every change issue (H7)" \
    grep -qF 'The `Expected minimum reviewer tier` line and the `Expected size` line stay on every change issue whatever the selection' <<<"$WM"
TIERPARA=$(flat "$PLANNER" | grep -o 'The tier line is exactly.*a decision issue carries none' | sed -n 1p)
check "the planner's tier paragraph exists (must remain)" test -n "$TIERPARA"
check "…and names no module (H7)" none "$(grep -o 'maestro' <<<"$TIERPARA")"
STEP0=$(section "$SKILL" '## 0. Preflight: the run facts')
for token in 'git show HEAD:.skeleton/project.json' 'HEAD:.skeleton/catalogue.json' 'features selected --config'; do
    check "step 0 holds $token" grep -qF -- "$token" <<<"$STEP0"
done
check "step 0 reads the selection before the write boundary" python3 -I - "$SKILL" <<'PY3'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
sel = next(i for i, l in enumerate(lines) if "features selected --config" in l)
wb = next(i for i, l in enumerate(lines) if "agent-write-boundary --print" in l)
sys.exit(0 if sel < wb else 1)
PY3
check "the run facts carry the maestro module line" grep -qF 'maestro module: on' <<<"$STEP0"
for heading in '## 0. Preflight: the run facts' '## 3. Write the plan, in lots' '## 6. Present the final plan' '## 7. File the issues' '## 9. The filing audit loop' '## 10. Reconcile, then the `maestro:go` question'; do
    check "$heading points to § Without Maestro" grep -qF '§ Without Maestro' <<<"$(section "$SKILL" "$heading")"
done
check "step 10's heading is exactly the renamed one" eq "$(grep -c '^## 10. Reconcile, then the `maestro:go` question$' "$SKILL")" 1
S10=$(section "$SKILL" '## 10. Reconcile, then the `maestro:go` question')
MARK='**Only with the maestro module on: the question.**'
BEFORE=${S10%%"$MARK"*}; AFTER=${S10#*"$MARK"}
check "step 10 holds the marker line" grep -qF -- "$MARK" <<<"$S10"
check "step 10 compares before the marker" grep -qF "Before asking, compare each eligible unit's body with the latest answers" <<<"$BEFORE"
check "step 10 says every filed unit is eligible with the module off, before the marker" grep -qF 'with the maestro module off, every unit this run filed is eligible' <<<"$BEFORE"
check "…and asks per unit after it" grep -qF 'Ask per delivery unit' <<<"$AFTER"
check "…only for a unit holding work assigned to the agent" grep -qF 'asked only for a unit holding work assigned to the agent' <<<"$AFTER"
check "…an all-human unit gets no question" grep -qF 'a unit whose lots are all `human` gets no question' <<<"$AFTER"
check "…with no repo config it says local checks passed and eligibility is pending" grep -qF 'local checks passed and Maestro' <<<"$AFTER"
check "…and with the module off there is no question (must remain)" grep -qF 'With the module off there is no question at all' <<<"$AFTER"
check "…held mode reads the build list and the ban on the agent-assigned term" grep -qF 'no agent-assigned lot' <<<"$AFTER"
T='carrying neither a `human` nor a `blocked on <x>` suffix'
for step in '## 5. ' '## 7. ' '## 10. '; do  # step 5 carries the auditor's input (the issue list with its markers)
    check "the agent-assigned term appears in step ${step#\#\# }" grep -qF -- "$T" <<<"$(awk -v h="$step" 'index($0, h) == 1 { on = 1; print; next } on && /^## / { exit } on { print }' "$SKILL" | tr -s ' \n' ' ')"
done
check "…the question is never in the part every selection reads" none "$(grep -o 'Ask per delivery unit' <<<"$BEFORE")"
check "…and applies only on an explicit yes after it" grep -qF 'Apply it only on an explicit yes' <<<"$AFTER"
check "…and does not compare after it" none "$(grep -o 'Before asking, compare' <<<"$AFTER")"
check "the adapter's unasked-labels line holds no maestro:go" none "$(grep 'are the only labels set unasked' "$ADAPTER" | grep 'maestro:go')"
check "the adapter's reconciliation line is not tied to asking" none "$(grep 'compared with the latest answers' "$ADAPTER" | grep 'is asked on')"
check "the old adapter phrase is gone (must remain refused)" absent "$ADAPTER" '**`maestro:go` is asked on a body compared with the latest answers**'
check "the adapter names § Without Maestro" grep -qF '§ Without Maestro' "$ADAPTER"
check "the adapter keeps its step list (preservation)" grep -qF 'Its steps 0, 1, 2, 6, 7, 9 and 10 are yours exactly as written' "$ADAPTER"
check "the planner's Who can build a lot names the maestro module" grep -qF 'maestro module' <<<"$(section "$PLANNER" '## Who can build a lot')"
check "the auditor's agent-ready bullet names the maestro module" grep -qF 'maestro module' <<<"$(flat "$AUDITOR" | grep -o 'The agent-ready claims hold.*Data files land first')"
check "the filed auditor's project-doc bullet names the maestro module" grep -qF 'maestro module' <<<"$(flat "$FILED" | grep -o 'An incidental project-doc change is routed.*Placeholders are resolved')"
check "the planner still says a lot is agent-ready only if it passes the write boundary, now when one is printed (must remain)" \
    phrase "$PLANNER" 'A lot is agent-ready only if every file it owns passes the write boundary the run facts print'
check "the planner holds no grant claim when Maestro holds the config" phrase "$PLANNER" 'maestro config: held by Maestro'
check "the auditor makes a required printed grant a gap when Maestro holds the config" phrase "$AUDITOR" 'maestro config: held by Maestro'
check "the description holds the module condition on maestro:go" grep -qF 'with the maestro module on' <<<"$(fm "$SKILL" description)"
check "the description stays within 1024 characters" test "$(fm "$SKILL" description | wc -c)" -le 1025

echo
echo "specify: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
