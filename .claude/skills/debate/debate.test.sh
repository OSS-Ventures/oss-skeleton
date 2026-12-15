#!/usr/bin/env bash
# Tests for the debate skill's own files: SKILL.md, references, agents, the ignore entry, and the helper's unittest
# suite, run once under coverage with a floor on lines AND branches. Hermetic: reads files and runs the stdlib
# unittest suite; no network, no model, no Codex. Skeleton-only: a project that takes the skill ships none of it.
# Needs the `coverage` module (CI and the harness-linux image install a pinned one; HARNESS_COVERAGE_DIR names where)
# and FAILS without it: a gate that cannot measure never reads as green.
# Run: bash .claude/skills/debate/debate.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
SKILL=$HERE/SKILL.md
ROLES=$HERE/references/roles.md
EFFORT=$HERE/references/effort.md
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

echo "debate: SKILL.md"
check "SKILL.md is at most 500 lines" test "$(wc -l <"$SKILL")" -le 500
check "frontmatter disables model invocation" grep -qx 'disable-model-invocation: true' "$SKILL"
check "frontmatter name is debate" grep -qx 'name: debate' "$SKILL"
check "frontmatter has an argument-hint" grep -q '^argument-hint:' "$SKILL"
check "description is at most 1024 characters" bash -c '
    d=$(sed -n "/^description:/p" "$1" | sed "s/^description: //"); [ "${#d}" -le 1024 ] && [ "${#d}" -gt 0 ]' _ "$SKILL"
check "description says user-triggered and attended only" bash -c '
    grep "^description:" "$1" | grep -q "user-triggered" && grep "^description:" "$1" | grep -q "attended"' _ "$SKILL"
check "first line after the title is the Unattended run line" bash -c '
    grep -A2 "^# Debate" "$1" | sed -n 3p | grep -q "^\*\*Unattended run:\*\*"' _ "$SKILL"
check "has a Never section" grep -qx '## Never' "$SKILL"
check "names every phase 0 to 8" bash -c 'for n in 0 1 2 3 4 5 6 7 8; do grep -q "^### $n\\. " "$1" || exit 1; done' _ "$SKILL"
check "names the four terminal states" bash -c 'for s in complete degraded insufficient aborted; do grep -q "\`$s\`" "$1" || exit 1; done' _ "$SKILL"
check "names codex-run ask" grep -qF '.claude/bin/codex-run ask' "$SKILL"
check "mentions codex exec only in a never context" bash -c '
    ! grep -F "codex exec" "$1" | grep -vqiE "never|not"' _ "$SKILL"
check "retention names rm -rf .debates/<id>" grep -qF 'rm -rf .debates/<id>' "$SKILL"

echo "debate: markdown links"
COVDIR=$(mktemp -d); LINKFAIL=$COVDIR/linkfail; trap 'rm -rf "$COVDIR"' EXIT
for f in "$SKILL" "$HERE"/references/*.md; do
    dir=$(dirname "$f")
    grep -oE '\]\([^)#]+(#[^)]*)?\)' "$f" | sed -E 's/^\]\(([^)#]+).*/\1/' | grep -vE '^(https?:|mailto:)' | while read -r target; do
        [ -e "$dir/$target" ] || echo "$f -> $target" >>"$LINKFAIL"
    done
done
check "every relative link in the skill's markdown resolves" test ! -s "$LINKFAIL"

echo "debate: references"
check "every role in roles.md carries the UNTRUSTED wrapper" bash -c '
    awk "/^## /{if(name&&!ok){print name; bad=1} name=\$0; ok=0} /UNTRUSTED/{ok=1} END{if(name&&!ok){print name; bad=1} exit bad}" "$1"' _ "$ROLES"
check "roles.md has the seven roles" bash -c '
    for r in explorer verifier proposer debater judge pre-mortem writer; do grep -qx "## $r" "$1" || exit 1; done' _ "$ROLES"
check "every role carries the four-field contract" bash -c '
    [ "$(grep -c "^- Goal:" "$1")" -eq 7 ] && [ "$(grep -c "^- Inputs:" "$1")" -eq 7 ] \
    && [ "$(grep -c "^- Output:" "$1")" -eq 7 ] && [ "$(grep -c "^- Stop:" "$1")" -eq 7 ]' _ "$ROLES"
check "effort.md table has the four levels" bash -c '
    for l in low medium high max; do grep -qE "^\| $l \|" "$1" || exit 1; done' _ "$EFFORT"
check "effort.md states the estimate is advisory" grep -qi 'advisory' "$EFFORT"
check "schemas.md exists" test -f "$HERE/references/schemas.md"

echo "debate: agents"
EXPLORER=$ROOT/.claude/agents/debate-explorer.md
REASONER=$ROOT/.claude/agents/debate-reasoner.md
check "explorer tools are exactly Read, Grep, Glob, WebSearch, WebFetch" \
    grep -qx 'tools: Read, Grep, Glob, WebSearch, WebFetch' "$EXPLORER"
check "reasoner tools are an explicit allowlist of only TodoWrite" grep -qx 'tools: TodoWrite' "$REASONER"
check "reasoner keeps disallowedTools as defence in depth" bash -c '
    grep -q "^disallowedTools: .*Bash" "$1" && grep -q "^disallowedTools: .*mcp__\*" "$1"' _ "$REASONER"
for f in "$EXPLORER" "$REASONER"; do
    check "$(basename "$f") treats packet content as untrusted" grep -qi 'untrusted' "$f"
    check "$(basename "$f") returns only a fenced json block" grep -qi 'fenced `json` block' "$f"
done

echo "debate: repo wiring"
# The ignore entry travels with the skeleton's own block, inside its markers, for every project (docs/sync.md).
ignored_in_block() {  # <file>: .debates/ is listed inside the skeleton's marked block
    local begin end dbg
    begin=$(grep -n "oss-skeleton:gitignore:begin" "$1" | cut -d: -f1)
    end=$(grep -n "oss-skeleton:gitignore:end" "$1" | cut -d: -f1)
    dbg=$(grep -nx '\.debates/' "$1" | cut -d: -f1)
    [ -n "$end" ] && [ -n "$dbg" ] && [ "$dbg" -lt "$end" ] && { [ -z "$begin" ] || [ "$dbg" -gt "$begin" ]; }
}
for ignore in "$ROOT/.skeleton/required-gitignore" "$ROOT/.gitignore"; do
    check "$(basename "$ignore") ignores .debates/ inside the skeleton block" ignored_in_block "$ignore"
done
check "the helper exists with a python3 shebang" \
    bash -c 'head -1 "$1" | grep -q python3' _ "$HERE/bin/debate.py"

check "no runtime plan or doc advertises the unimplemented moderator pass" bash -c '
    ! grep -rqi "moderator" "$1/bin" "$1/references" "$1/SKILL.md"' _ "$HERE"
check "SKILL.md says when to check the agents: right after init, before plan" bash -c '
    grep -qF "right after \`init\`, before" "$1"' _ "$SKILL"
check "SKILL.md, roles.md and schemas.md agree on verifier claim packets (--claims)" bash -c '
    for f in "$@"; do grep -qF -- "--claims" "$f" || exit 1; done' _ "$SKILL" "$ROLES" "$HERE/references/schemas.md"
check "roles.md tells the writer about the participation item and position labels" bash -c '
    grep -qF "participation" "$1" && grep -qF "position labels" "$1"' _ "$ROLES"
check "SKILL.md stops with agents_unavailable when the skill agents are missing" bash -c '
    grep -qF "finish --run <id> --aborted agents_unavailable" "$1" && grep -q "debate-explorer" "$1"' _ "$SKILL"

echo "debate: what ships runs (init, plan, finish --aborted on the shipped files alone)"
# The shipped set is the manifest's own expansion for the skill's paths (git pathspecs, as .skeleton/sync reads
# them): the owned debate entries minus every skeleton-only path. It is copied alone into a temp tree, so a runtime
# file that reached for a test, the coverage checker or any other file of this repository fails here.
SHIP=$COVDIR/ship
shipped_files() {
    local owned=() only=() kind path
    while read -r kind path; do
        case "$kind" in
            owned) case "$path" in *debate*) owned+=("$path") ;; esac ;;
            skeleton-only) only+=("$path") ;;
        esac
    done <"$ROOT/.skeleton/manifest"
    [ "${#owned[@]}" -gt 0 ] || return 1
    git -C "$ROOT" ls-files -- "${owned[@]}" | sort >"$COVDIR/owned.list" || return 1
    git -C "$ROOT" ls-files -- "${only[@]}" | sort >"$COVDIR/only.list" || return 1
    comm -23 "$COVDIR/owned.list" "$COVDIR/only.list"
}
shipped_files >"$COVDIR/shipped.list" 2>"$COVDIR/shipped.err"
check "the manifest ships the skill's runtime files" bash -c '
    grep -qx ".claude/skills/debate/SKILL.md" "$1" && grep -qx ".claude/skills/debate/bin/debate.py" "$1" \
    && grep -qx ".claude/agents/debate-explorer.md" "$1" && grep -qx ".claude/agents/debate-reasoner.md" "$1"' _ "$COVDIR/shipped.list"
check "what ships holds no test, no coverage tool and no suite" bash -c '
    ! grep -E "(^|/)tests/|coverage_floor|\.test\.sh$|(^|/)\.coverage|__pycache__" "$1" | grep -q .' _ "$COVDIR/shipped.list"
mkdir -p "$SHIP"
while IFS= read -r f; do mkdir -p "$SHIP/$(dirname "$f")" && cp "$ROOT/$f" "$SHIP/$f"; done <"$COVDIR/shipped.list"
smoke() {
    local h=$SHIP/.claude/skills/debate/bin/debate.py run
    export DEBATE_RUNS_DIR=$COVDIR/ship-runs   # isolated run state, never the repo's .debates/
    printf 'Which database should we use?' >"$COVDIR/topic.txt"
    run=$(python3 "$h" init --effort low --file "$COVDIR/topic.txt" | python3 -c "import json,sys; print(json.load(sys.stdin)['run_id'])") || return 1
    python3 "$h" plan --run "$run" >"$COVDIR/ship-plan.json" || return 1
    python3 -c "import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if p['effort']=='low' and len(p['proposers'])>=2 else 1)" "$COVDIR/ship-plan.json" || return 1
    python3 "$h" finish --run "$run" --aborted smoke >"$COVDIR/ship-finish.json" || return 1
    python3 -c "import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))['state']=='aborted' else 1)" "$COVDIR/ship-finish.json" || return 1
    [ -f "$DEBATE_RUNS_DIR/$run/COMPLETE" ]
}
check "the shipped helper runs init, plan and finish --aborted with isolated run state" smoke
check "the smoke run left nothing in the repository's .debates/ or beside the shipped files" bash -c '
    [ ! -e "$1/.debates" ] || [ -z "$(git -C "$1" status --porcelain -- .debates)" ]' _ "$ROOT"

echo "debate: the helper's unittest suite under coverage (line and branch floors)"
# Coverage data goes to a temp dir removed on exit (the trap above), never into the repo root.
export COVERAGE_FILE=$COVDIR/.coverage
cov() { PYTHONPATH="${HARNESS_COVERAGE_DIR:+$HARNESS_COVERAGE_DIR:}${PYTHONPATH:-}" python3 -m coverage "$@"; }
check "the coverage module is installed (no skip: a gate that cannot measure fails)" cov --version
check "python unittest suite passes under coverage" cov run --branch --include='*/skills/debate/bin/*.py' \
    -m unittest discover -s "$HERE/tests"
check "coverage data was written for the suite" test -s "$COVERAGE_FILE"
floor() { cov json -o "$COVDIR/cov.json" && python3 "$HERE/coverage_floor.py" "$COVDIR/cov.json"; }
check "line and branch coverage each reach the floor (fails closed on missing data)" floor
check "the floor check fails when the coverage data is missing" bash -c '! python3 "$1" "$2/missing.json"' _ "$HERE/coverage_floor.py" "$COVDIR"

echo
echo "debate: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
