#!/usr/bin/env bash
# Self-check for .github/agent-review-validate and .github/agent-review-synthesis
# against .github/agent-review-schema.json: every malformed envelope field is
# refused, and the synthesis comment says who found what, what became of it,
# when the run was degraded or single-family, and what it cost — inert and
# capped. No network, no model: fixtures are built with jq.
# Run: bash .github/agent-review-synthesis.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VALIDATE="$HERE/agent-review-validate"
SYNTH="$HERE/agent-review-synthesis"
SCHEMA="$HERE/agent-review-schema.json"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

BASE=$(printf 'a%.0s' $(seq 1 40))
PSHA=$(printf 'b%.0s' $(seq 1 64))
OR_MODEL="openai/gpt-5.3-codex"
# Stamped from AGENT_REVIEW_MODEL in the workflow: any id, never one the script knows.
REVIEW_MODEL="claude-review-test-1"

finding() {  # <id> <severity> <path> <line|null> <claim>
    jq -nc --arg id "$1" --arg sev "$2" --arg path "$3" --argjson line "$4" --arg claim "$5" \
        '{id:$id, severity:$sev, path:$path, side:"target", line:$line, claim:$claim,
          failure:"input X → wrong result Y"}'
}

envelope() {  # <file> <reviewer-id> <findings-json-array> [cost|null]
    local id=$2 provider=anthropic model=$REVIEW_MODEL family=anthropic cycle scope
    case "$id" in
        openrouter-c1) provider=openrouter; model=$OR_MODEL; family=openai; cycle=1; scope=full ;;
        opus-c1) cycle=1; scope=full ;;
        opus-c2) cycle=2; scope=delta ;;
        opus-c3) cycle=3; scope=delta ;;
        opus-conflict) cycle='"conflict"'; scope=conflict ;;
    esac
    mkdir -p "$(dirname "$1")"
    # The findings go through stdin (printf is a builtin): the cap fixture is
    # larger than Linux's 128 KiB limit on one exec argument.
    printf '%s' "$3" | jq --arg id "$id" --arg p "$provider" --arg m "$model" --arg f "$family" --argjson c "$cycle" \
        --arg s "$scope" --arg b "$BASE" --arg h "$PSHA" --argjson cost "${4:-0.5}" \
        '. as $fs | {v:1, reviewer:{id:$id, provider:$p, model:$m, family:$f}, cycle:$c, scope:$s,
          base_sha:$b, patch_sha256:$h, findings:$fs,
          usage:{input_tokens:1000, output_tokens:200, wall_seconds:125, cost_usd:$cost}}' > "$1"
}

entry() {  # <id> <disposition> <reason> [duplicate_of]
    jq -nc --arg id "$1" --arg d "$2" --arg r "$3" --arg dup "${4:-}" \
        '{id:$id, disposition:$d, reason:$r, files:(if $d == "fixed" then ["src/a.ts"] else [] end),
          duplicate_of:(if $dup == "" then null else $dup end)}'
}

ledger() {  # <file> <cycle> <entries-json-array>
    mkdir -p "$(dirname "$1")"
    printf '%s' "$3" | jq --argjson c "$2" '. as $es | {v:1, cycle:$c, entries:$es}' > "$1"
}

synth() {  # <dir> <degraded> → $1.md, rc in $1.rc
    python3 "$SYNTH" --dir "$1" --out "$1.md" --degraded "$2" 2>"$1.err"; echo $? > "$1.rc"
}

# Text of the bullet whose claim matches, plus its sub-bullets.
item() {  # <md> <claim>
    awk -v c="$2" 'index($0, c) && /^- / {on=1; print; next} on && /^  - / {print; next} {on=0}' "$1"
}
# The section a claim was filed under.
section_of() {  # <md> <claim>
    awk -v c="$2" '/^### /{s=$0} index($0, c) && /^- /{print s; exit}' "$1"
}

export -f item section_of

echo "agent-review-validate:"

envelope "$TMP/valid.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 3 'A claim.')]"
check "a valid envelope passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/valid.json"
check "…against its named definition too" python3 "$VALIDATE" "$SCHEMA#envelope" "$TMP/valid.json"
check "…and the \$defs pointer form" python3 "$VALIDATE" "$SCHEMA#/\$defs/envelope" "$TMP/valid.json"
check "an envelope is not a ledger" bash -c "! python3 '$VALIDATE' '$SCHEMA#ledger' '$TMP/valid.json'"
envelope "$TMP/valid-or.json" openrouter-c1 "[$(finding openrouter-c1-1 consider docs/x.md null 'B.')]" null
check "an OpenRouter envelope with a null cost and a null line passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/valid-or.json"
jq '.usage = {input_tokens:null, output_tokens:null, wall_seconds:null, cost_usd:null}' "$TMP/valid.json" > "$TMP/nullusage.json"
check "an envelope whose usage is unknown (every figure null) passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/nullusage.json"
envelope "$TMP/valid-cf.json" opus-conflict "[]"
check "a conflict-review envelope passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/valid-cf.json"

# Each malformed field, one at a time, on the valid envelope.
while IFS='|' read -r label mutation; do
    [ -z "$label" ] && continue
    jq "$mutation" "$TMP/valid.json" > "$TMP/bad.json"
    check "refused: $label" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
done <<'CASES'
v is not 1|.v = 2
v is a boolean|.v = true
an unknown top-level property|.extra = 1
reviewer missing|del(.reviewer)
reviewer.id unknown|.reviewer.id = "gpt-c1"
reviewer.provider unknown|.reviewer.provider = "openai"
reviewer.model empty|.reviewer.model = ""
reviewer.model with a space|.reviewer.model = "claude opus"
reviewer.family unknown|.reviewer.family = "meta"
reviewer has an extra property|.reviewer.extra = 1
cycle out of range|.cycle = 4
cycle as a string number|.cycle = "1"
cycle disagreeing with the reviewer id|.cycle = 2 | .scope = "delta"
scope unknown|.scope = "partial"
scope disagreeing with the cycle|.scope = "delta"
base_sha too short|.base_sha = "abc"
base_sha in uppercase|.base_sha = (.base_sha | ascii_upcase)
patch_sha256 not hex|.patch_sha256 = ("z" * 64)
findings not an array|.findings = {}
finding id malformed|.findings[0].id = "opus-c1-x"
finding id of another reviewer|.findings[0].id = "opus-c2-1"
finding ids duplicated|.findings += [.findings[0]]
severity unknown|.findings[0].severity = "critical"
path absolute|.findings[0].path = "/etc/passwd"
path climbing out|.findings[0].path = "src/../../x"
path empty|.findings[0].path = ""
path with a control character|.findings[0].path = "a\nb"
side not target|.findings[0].side = "base"
line zero|.findings[0].line = 0
line as a string|.findings[0].line = "3"
line fractional|.findings[0].line = 2.5
claim empty|.findings[0].claim = ""
claim too long|.findings[0].claim = ("x" * 1001)
failure missing|del(.findings[0].failure)
finding has an extra property|.findings[0].extra = 1
usage missing|del(.usage)
usage missing a field|del(.usage.wall_seconds)
usage tokens negative|.usage.input_tokens = -1
usage tokens fractional|.usage.output_tokens = 1.5
usage cost as a string|.usage.cost_usd = "0.5"
usage cost negative|.usage.cost_usd = -0.1
an OpenRouter id on an anthropic provider|.reviewer.id = "openrouter-c1" | .findings[0].id = "openrouter-c1-1"
an OpenRouter reviewer of the anthropic family|.reviewer = {"id":"openrouter-c1","provider":"openrouter","model":"anthropic/claude-opus","family":"anthropic"} | .findings[0].id = "openrouter-c1-1"
an Anthropic reviewer of another family|.reviewer.family = "openai"
CASES

printf '{"v":1,"v":1}' > "$TMP/dupkey.json"
check "refused: a duplicate key" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/dupkey.json'"
sed 's/"cost_usd": 0.5/"cost_usd": NaN/' "$TMP/valid.json" > "$TMP/nan.json"
check "refused: NaN" bash -c "grep -q NaN '$TMP/nan.json' && ! python3 '$VALIDATE' '$SCHEMA' '$TMP/nan.json'"
printf 'not json' > "$TMP/junk.json"
check "refused: not JSON" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/junk.json'"
check "refused: a missing file" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/absent.json'"
jq '.findings[0].claim = "SECRET-VALUE " * 200' "$TMP/valid.json" > "$TMP/leak.json"
python3 "$VALIDATE" "$SCHEMA" "$TMP/leak.json" 2>"$TMP/leak.err"
check "an error names the field, never the model-written value" bash -c "grep -q 'claim' '$TMP/leak.err' && ! grep -q SECRET-VALUE '$TMP/leak.err'"

# A pattern is ECMA's: `$` ends the string, a trailing newline does not slip by.
while IFS='|' read -r label mutation; do
    [ -z "$label" ] && continue
    jq "$mutation" "$TMP/valid.json" > "$TMP/bad.json"
    check "refused: $label followed by a newline" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
done <<'CASES'
a finding id|.findings[0].id += "\n"
base_sha|.base_sha += "\n"
patch_sha256|.patch_sha256 += "\n"
a path|.findings[0].path += "\n"
reviewer.model|.reviewer.model += "\n"
CASES
printf '{"review-c1\\n": "success"}' > "$TMP/steps-nl.json"
check "refused: a step name followed by a newline" bash -c "! python3 '$VALIDATE' '$SCHEMA#steps' '$TMP/steps-nl.json'"
printf '{"review-c1": "success", "final_verify": "failure"}' > "$TMP/steps-us.json"
check "a step name with an underscore passes" python3 "$VALIDATE" "$SCHEMA#steps" "$TMP/steps-us.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(json.dumps(d).replace("\"input_tokens\": 1000", "\"input_tokens\": 1" + "0" * 400))' \
    "$TMP/valid.json" > "$TMP/bigint.json"
python3 "$VALIDATE" "$SCHEMA" "$TMP/bigint.json" 2>"$TMP/bigint.err"; echo $? > "$TMP/bigint.rc"
check "a 400-digit token count is an integer, checked without a float overflow" \
    bash -c "grep -q '0000000000' '$TMP/bigint.json' && grep -qx 0 '$TMP/bigint.rc' && ! grep -q Traceback '$TMP/bigint.err'"
sed 's/"cost_usd": 0.5/"cost_usd": 1e400/' "$TMP/valid.json" > "$TMP/inf.json"
python3 "$VALIDATE" "$SCHEMA" "$TMP/inf.json" 2>"$TMP/inf.err"; echo $? > "$TMP/inf.rc"
check "refused: a number literal overflowing to infinity" \
    bash -c "grep -q 1e400 '$TMP/inf.json' && grep -qx 1 '$TMP/inf.rc' && grep -q 'non-finite' '$TMP/inf.err'"
printf '{"$defs":{"envelope":{"type":"object"},"unused":{"type":"string","format":"date"}}}' > "$TMP/deep-unsupported.json"
python3 "$VALIDATE" "$TMP/deep-unsupported.json#envelope" "$TMP/valid.json" 2>"$TMP/deep-unsupported.err"
check "an unimplemented keyword in a branch no document reaches is still refused, at load" \
    grep -q 'unsupported keyword(s) format' "$TMP/deep-unsupported.err"
printf '{"$defs":{"envelope":{"type":"object","properties":{"zz":{"$ref":"#/$defs/missing"}}}}}' > "$TMP/deep-ref.json"
python3 "$VALIDATE" "$TMP/deep-ref.json#envelope" "$TMP/valid.json" 2>"$TMP/deep-ref.err"
check "an unresolvable \$ref is refused at load, whatever the document" grep -q 'unresolvable' "$TMP/deep-ref.err"

# The other three documents.
ledger "$TMP/ledger.json" 1 "[$(entry opus-c1-1 fixed 'done'), $(entry openrouter-c1-1 refuted 'no' opus-c1-1)]"
check "a valid ledger passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/ledger.json"
jq '.entries += [.entries[0]]' "$TMP/ledger.json" > "$TMP/bad.json"
check "refused: a ledger listing an id twice" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
jq '.entries[0].duplicate_of = .entries[0].id' "$TMP/ledger.json" > "$TMP/bad.json"
check "refused: a finding its own duplicate" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
ledger "$TMP/chain.json" 1 "[$(entry opus-c1-1 fixed 'r'), $(entry opus-c1-2 fixed 'r' opus-c1-1), $(entry openrouter-c1-1 fixed 'r' opus-c1-2)]"
check "refused: a duplicate of a duplicate (a chain, not a root)" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/chain.json'"
ledger "$TMP/loop.json" 1 "[$(entry opus-c1-1 fixed 'r' openrouter-c1-1), $(entry openrouter-c1-1 fixed 'r' opus-c1-1)]"
check "refused: two findings each the other's duplicate (a cycle)" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/loop.json'"
ledger "$TMP/rootless.json" 1 "[$(entry openrouter-c1-1 fixed 'r' opus-c1-9)]"
check "a duplicate of a finding the ledger leaves out is a root, and passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/rootless.json"
jq '.cycle = "conflict"' "$TMP/ledger.json" > "$TMP/conflict-ledger.json"
check "a ledger of the conflict cycle passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/conflict-ledger.json"
jq '.entries[0].disposition = "unresolved"' "$TMP/ledger.json" > "$TMP/bad.json"
check "refused: a disposition outside the four" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
jq -n --arg m "$OR_MODEL" '{v:1, by:{id:"openrouter-c1",provider:"openrouter",model:$m,family:"openai"},
    verdicts:[{id:"opus-c1-1",verdict:"refuted",reason:"r"}],
    usage:{input_tokens:1,output_tokens:1,wall_seconds:1,cost_usd:null}}' > "$TMP/verdicts.json"
check "valid verdicts pass" python3 "$VALIDATE" "$SCHEMA" "$TMP/verdicts.json"
jq '.verdicts[0].verdict = "maybe"' "$TMP/verdicts.json" > "$TMP/bad.json"
check "refused: a verdict outside the three" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
jq -n --arg b "$BASE" --arg h "$PSHA" '{v:1, cycle:1, base_sha:$b, patch_sha256:$h, prev_patch_sha256:$h,
    attribution:"ok", status:"good"}' > "$TMP/manifest.json"
check "a valid manifest passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/manifest.json"
jq '.cycle = "conflict"' "$TMP/manifest.json" > "$TMP/conflict-manifest.json"
check "a manifest of the conflict cycle passes" python3 "$VALIDATE" "$SCHEMA" "$TMP/conflict-manifest.json"
jq '.attribution = "src/x.ts is owned by no lot"' "$TMP/manifest.json" > "$TMP/bad.json"
check "refused: a good manifest whose attribution is not ok" bash -c "! python3 '$VALIDATE' '$SCHEMA' '$TMP/bad.json'"
jq '.status = "invalid"' "$TMP/bad.json" > "$TMP/inv.json"
check "…while an invalid one may carry the problem" python3 "$VALIDATE" "$SCHEMA" "$TMP/inv.json"
printf '{"type":"object","patternProperties":{}}' > "$TMP/unsupported-schema.json"
check "a schema using an unimplemented keyword is refused, not half-applied" \
    bash -c "! python3 '$VALIDATE' '$TMP/unsupported-schema.json' '$TMP/valid.json'"

echo "agent-review-synthesis:"

# --- one full run: c1 both reviewers + refute + ledger, c2 Opus + ledger -------
D="$TMP/full"
envelope "$D/c1/opus/envelope.json" opus-c1 "[
  $(finding opus-c1-1 must src/a.ts 10 'OPUS-ONLY claim fixed.'),
  $(finding opus-c1-2 should src/b.ts 20 'SHARED claim seen by both.'),
  $(finding opus-c1-3 must src/c.ts 30 'REFUTED claim.'),
  $(finding opus-c1-4 should src/d.ts 40 'MISSING claim left out of the ledger.'),
  $(finding opus-c1-5 must src/e.ts 50 'HUMAN claim, a trade-off.')]"
envelope "$D/c1/openrouter/envelope.json" openrouter-c1 "[
  $(finding openrouter-c1-1 consider docs/x.md null 'OR-ONLY claim deferred.'),
  $(finding openrouter-c1-2 should src/b.ts 21 'Duplicate of the shared one.')]" null
jq -n --arg m "$OR_MODEL" '{v:1, by:{id:"openrouter-c1",provider:"openrouter",model:$m,family:"openai"},
    verdicts:[{id:"opus-c1-3",verdict:"refuted",reason:"VERDICT-REASON the guard exists"},
              {id:"opus-c1-1",verdict:"upheld",reason:"real"}],
    usage:{input_tokens:300,output_tokens:40,wall_seconds:61,cost_usd:0.02}}' > "$D/c1/verdicts.json"
ledger "$D/c1/fix-ledger.json" 1 "[
  $(entry opus-c1-1 fixed 'FIX-REASON guarded.'),
  $(entry opus-c1-2 fixed 'shared fix.'),
  $(entry openrouter-c1-2 fixed 'same as opus-c1-2.' opus-c1-2),
  $(entry opus-c1-3 refuted 'REFUTE-REASON line 30 already checks it.'),
  $(entry opus-c1-5 needs_human 'HUMAN-REASON latency against cost.'),
  $(entry openrouter-c1-1 deferred 'later.')]"
envelope "$D/c2/opus/envelope.json" opus-c2 "[$(finding opus-c2-1 should src/f.ts 5 'CYCLE-TWO claim.')]"
ledger "$D/c2/fix-ledger.json" 2 "[$(entry opus-c2-1 fixed 'c2 fix.')]"
mkdir -p "$D/c1/referee"
jq -n '{input_tokens:5000,output_tokens:900,wall_seconds:1800,cost_usd:3.5}' > "$D/c1/referee/usage.json"
jq -n '{"review-c1":"success","openrouter-c1":"success","openrouter-refute-c1":"success",
        "referee-c1":"success","review-c2":"success","referee-c2":"success","review-c3":"skipped"}' > "$D/steps.json"
synth "$D" false
M="$D.md"
check "the synthesis exits 0" grep -qx 0 "$D.rc"
check "an Opus-only finding is attributed to Opus" bash -c "item '$M' 'OPUS-ONLY' | grep -q 'found by \*\*Opus\*\*'"
check "an OpenRouter-only finding is attributed to provider:model" \
    bash -c "item '$M' 'OR-ONLY' | grep -qF 'found by **openrouter:$OR_MODEL**'"
check "a duplicate_of pair is one item tagged both" \
    bash -c "item '$M' 'SHARED' | grep -q 'found by \*\*both\*\*' && item '$M' 'SHARED' | grep -q openrouter-c1-2"
check "…and the duplicate is not listed again" bash -c "! grep -q 'Duplicate of the shared one' '$M'"
check "a fixed finding is under Fixed" bash -c "section_of '$M' 'OPUS-ONLY' | grep -q '^### Fixed'"
check "…with the referee's reason and files" bash -c "item '$M' 'OPUS-ONLY' | grep -q 'Fixed by the referee (Opus) in .src/a.ts.: FIX-REASON'"
check "a refuted finding is under Refuted" bash -c "section_of '$M' 'REFUTED claim' | grep -q '^### Refuted'"
check "…naming its refuter and reason" bash -c "item '$M' 'REFUTED claim' | grep -q 'Refuted by the referee (Opus): REFUTE-REASON'"
check "…and the cross-challenge's refuter and reason" \
    bash -c "item '$M' 'REFUTED claim' | grep -qF 'Cross-challenge by openrouter:$OR_MODEL on \`opus-c1-3\`: **refuted** — VERDICT-REASON'"
check "a finding missing from the ledger is Unresolved" bash -c "section_of '$M' 'MISSING claim' | grep -q '^### Unresolved'"
check "needs_human gets its own section" bash -c "section_of '$M' 'HUMAN claim' | grep -q '^### Needs a human' && item '$M' 'HUMAN claim' | grep -q HUMAN-REASON"
check "a deferred finding is under Deferred" bash -c "section_of '$M' 'OR-ONLY' | grep -q '^### Deferred'"
check "a later cycle's finding is shown" bash -c "section_of '$M' 'CYCLE-TWO' | grep -q '^### Fixed'"
check "path:line is shown" grep -q '`src/a.ts:10`' "$M"
check "no degraded banner on a complete run" bash -c "! grep -q 'Review degraded' '$M'"
check "no single-family banner when OpenRouter reviewed" bash -c "! grep -q 'Single model family' '$M'"
check "English comes first, then French" bash -c "grep -n '^## ' '$M' | head -1 | grep -q 'synthesis' && grep -q '^## Français' '$M'"
check "the French block counts each section" grep -q '^- Corrigés : \*\*3\*\*' "$M"
check "the footer gives the cycle count" grep -q 'Cycles: \*\*2\*\*' "$M"
check "the footer counts raised and merged findings" grep -q 'findings raised \*\*8\*\* (7 once duplicates are merged)' "$M"
check "the footer counts the upheld verdicts" grep -q 'upheld by the cross-challenge \*\*1\*\*' "$M"
check "usage footer: one row per review step" bash -c "grep -q '^| \`opus-c1\` | \`$REVIEW_MODEL\` | 1000 | 200 | 2m05s | \$0.50 |' '$M' && grep -qF '| \`openrouter-c1\` | \`openrouter:$OR_MODEL\` | 1000 | 200 | 2m05s | n/a |' '$M'"
check "usage footer: the refute step" grep -q '^| `openrouter-refute-c1` | .* | 300 | 40 | 1m01s | \$0.02 |' "$M"
check "usage footer: a referee's usage when present" grep -q '^| `referee-c1` | `Opus` | 5000 | 900 | 30m00s | \$3.50 |' "$M"
check "usage footer: totals, a missing cost making the total a floor" \
    grep -q '^| \*\*Total\*\* | | 8300 | 1540 | .* | ≥ \$4.52' "$M"

# --- a failed step: Not reviewed + degraded banner ---------------------------
D="$TMP/failed"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 'Lone claim.')]"
jq -n '{"review-c1":"success","openrouter-c1":"failure","referee-c1":"success"}' > "$D/steps.json"
synth "$D" true
check "a failed step is listed under Not reviewed" bash -c "awk '/^### Not reviewed/,/^### Usage/' '$D.md' | grep -q 'Step .openrouter-c1. failed'"
check "…with the degraded banner naming it" grep -q '^> \*\*Review degraded\*\*.*openrouter-c1' "$D.md"
check "…in French too" grep -q '^> \*\*Revue dégradée\*\*' "$D.md"
check "a referee that succeeded but left no ledger is named" grep -q 'Step `referee-c1` succeeded but left no `c1/fix-ledger.json`' "$D.md"
check "a finding with no ledger at all is Unresolved" bash -c "section_of '$D.md' 'Lone claim' | grep -q '^### Unresolved'"
check "a failed OpenRouter step is not mistaken for single-family" bash -c "! grep -q 'Single model family' '$D.md'"
jq -n '{"review-c1":"cancelled"}' > "$D/steps.json"
synth "$D" false
check "a cancelled step shows the degraded banner even with --degraded false" grep -q 'Review degraded' "$D.md"
check "…and a cancelled review keeps the plain cancelled line" grep -qxF -- '- Step `review-c1` was cancelled.' "$D.md"

# --- a failed review job: none of its findings reached the comment ----------
# A review job fails before its stamp, at its stamp, or after a stamp that
# accepted the envelope (a later check in the same job): in every case none of
# its findings reaches this comment, which a bare "failed" does not say, and the
# line claims nothing about how far the job got.
UNFINISHED='none of its findings reached this comment, so what it was handed went unreviewed by it.'
for job in review-c1 review-c2 review-c3 review-conflict; do
    D="$TMP/unfinished-$job"
    mkdir -p "$D"
    jq -n --arg j "$job" '{($j):"failure"}' > "$D/steps.json"
    synth "$D" true
    check "a failed $job says none of its findings reached the comment" \
        bash -c "awk '/^### Not reviewed/,/^### Usage/' '$D.md' | grep -qxF -- '- Step \`$job\` failed: $UNFINISHED'"
done
check "…under the degraded banner naming it" grep -q '^> \*\*Review degraded\*\*.*review-conflict' "$D.md"
D="$TMP/unfinished-others"
mkdir -p "$D"
jq -n '{"openrouter-c1":"failure","referee-c1":"failure","review-c2":"cancelled"}' > "$D/steps.json"
synth "$D" true
check "a failed OpenRouter review keeps the plain failed line" grep -qxF -- '- Step `openrouter-c1` failed.' "$D.md"
check "…as does a failed referee" grep -qxF -- '- Step `referee-c1` failed.' "$D.md"
check "…and a cancelled review job" grep -qxF -- '- Step `review-c2` was cancelled.' "$D.md"
check "…none of them claiming its findings were lost" bash -c "! grep -q 'none of its findings reached' '$D.md'"

# --- OpenRouter skipped (no key): single family, not degraded ----------------
D="$TMP/single"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 should src/a.ts 1 'Single claim.')]"
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 fixed 'ok')]"
mkdir -p "$D/c1/openrouter"
echo "OpenRouter review not configured: set the OPENROUTER_API_KEY secret" > "$D/c1/openrouter/skipped"
echo "OpenRouter review not configured: set the OPENROUTER_API_KEY secret" > "$D/c1/verdicts-skipped"
# The refutation ran too, and skipped as the review did: its step succeeded
# with no verdicts.json, which only its own marker excuses.
jq -n '{"review-c1":"success","openrouter-c1":"success","openrouter-refute-c1":"success","referee-c1":"success"}' > "$D/steps.json"
synth "$D" false
check "single-family banner when OpenRouter was skipped" grep -q '^> \*\*Single model family\*\*' "$D.md"
check "…in French too" grep -q '^> \*\*Une seule famille de modèles\*\*' "$D.md"
check "…the skip is named under Not reviewed, with its reason" grep -q 'The OpenRouter reviewer did not run: OpenRouter review not configured' "$D.md"
check "…and the run is not called degraded" bash -c "! grep -q 'degraded' '$D.md'"
check "…nor the skipped step called a missing envelope" bash -c "! grep -q 'left no' '$D.md'"
check "…the skipped cross-challenge is named, with its reason" grep -q 'The OpenRouter cross-challenge did not run: OpenRouter review not configured' "$D.md"
rm "$D/c1/verdicts-skipped"
synth "$D" false
check "…while a refutation that succeeded with neither verdicts nor its marker is named" \
    grep -q 'Step `openrouter-refute-c1` succeeded but left no `c1/verdicts.json`' "$D.md"

# --- an invalid envelope contributes nothing and is named --------------------
D="$TMP/invalid"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 'GOOD claim.')]"
envelope "$D/c1/openrouter/envelope.json" openrouter-c1 "[$(finding openrouter-c1-1 must src/a.ts 1 'FORGED claim.')]"
jq '.reviewer.family = "anthropic"' "$D/c1/openrouter/envelope.json" > "$D/x" && mv "$D/x" "$D/c1/openrouter/envelope.json"
synth "$D" false
check "an invalid envelope is named under Not reviewed" grep -q '`c1/openrouter/envelope.json` is invalid' "$D.md"
check "…and none of its findings is shown" bash -c "! grep -q 'FORGED claim' '$D.md' && grep -q 'GOOD claim' '$D.md'"
D="$TMP/consider"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 consider src/a.ts 1 'SOFT claim.')]"
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 needs_human 'eh')]"
synth "$D" false
check "a consider filed needs_human, which the ledger forbids, is Unresolved" \
    bash -c "section_of '$D.md' 'SOFT claim' | grep -q '^### Unresolved'"

# --- inert text ---------------------------------------------------------------
D="$TMP/inert"
KEY="sk-ant-""oat01-ABCdef123_xyz"
CLAIM='See ![x](https://evil.example/leak.png?d=1) and <img src=https://evil.example/a> and <details> ping @octocat'
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must 'src/`x`.ts' 1 "$CLAIM")]"
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 refuted "token $KEY
### Fixed (99)
- **must** forged item")]"
synth "$D" false
check "an inline image is defused: its text and its URL, the scheme broken" \
    bash -c "grep -qF 'x (https[:]//evil.example/leak.png?d=1)' '$D.md' && ! grep -qF '![x]' '$D.md' && ! grep -qF '](' '$D.md'"
check "an HTML tag is escaped" bash -c "! grep -q '<img' '$D.md' && ! grep -q '<details>' '$D.md' && grep -q '&lt;img' '$D.md'"
ZWSP=$(printf '\342\200\213')
check "an @mention is broken" bash -c "! grep -qE '(^|[^A-Za-z0-9_])@octocat' '$D.md' && grep -qF '@${ZWSP}octocat' '$D.md'"
check "a newline in a reason cannot forge a section or an item" bash -c "[ \"\$(grep -c '^### Fixed (' '$D.md')\" -eq 1 ] && ! grep -q '^- \*\*must\*\* forged' '$D.md'"
check "a key in a reason is redacted" bash -c "! grep -q '$KEY' '$D.md' && grep -qF 'sk-ant-\\[redacted\\]' '$D.md'"
check "a backtick in a path cannot close its code span" grep -q "\`src/'x'.ts:1\`" "$D.md"
# The key charset agent-pick-token and agent-diagnose redact with: a setup
# token's + / = leaves no tail behind.
D="$TMP/pluskey"
PLUSKEY="sk-ant-""oat01-AAAA+BBBB/CCCC=="
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 "PLUS claim $PLUSKEY tail")]"
synth "$D" false
check "a key with + / = is redacted whole" bash -c "! grep -qF 'BBBB' '$D.md' && grep -qF 'sk-ant-\\[redacted\\] tail' '$D.md'"

# --- links, references and invisible characters ------------------------------
D="$TMP/links"
LINKY='LINKY [click](https://evil.example/a) bare https://evil.example/b <https://evil.example/c> www.evil.example/d ftp://evil.example/e see #123 and OSS-Ventures/downstream-project#45 and GH-7 &#64;octocat &#x40;hubot &commat;monalisa \#9'
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 "$LINKY")]"
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 fixed 'see [the docs](http://evil.example/f)')]"
jq -n '{"review-c1":"success","referee-c1":"success"}' > "$D/steps.json"
synth "$D" false
check "a Markdown link becomes its text and its URL, unlinked" bash -c "item '$D.md' LINKY | grep -qF 'click (https[:]//evil.example/a)' && item '$D.md' LINKY | grep -qF 'the docs (http[:]//evil.example/f)'"
check "…no URL keeps a clickable scheme, bare or in angle brackets" bash -c "! item '$D.md' LINKY | grep -q '://'"
check "…www. is broken" bash -c "item '$D.md' LINKY | grep -qF 'www[.]evil.example/d' && ! item '$D.md' LINKY | grep -q 'www\.evil'"
check "…an issue reference, local or owner/repo, is escaped" bash -c "item '$D.md' LINKY | grep -qF 'see \#123' && item '$D.md' LINKY | grep -qF 'downstream-project\#45' && ! item '$D.md' LINKY | grep -qE '(^|[^\\\\])#[0-9]'"
check "…a GH- reference is escaped" bash -c "item '$D.md' LINKY | grep -qF 'GH\-7'"
# Inert text goes through the skeleton's shared .github/agent-neutralise: a
# decimal reference is no reference once its `#` is escaped, and the forms
# agent-neutralise knows (`&#x40;`, `&commat;`) become an @ that does not ping.
check "…a decimal HTML entity cannot spell a mention: its # is escaped" bash -c "item '$D.md' LINKY | grep -qF '&\#64;octocat'"
check "…nor a hex or named one: each is an @ that does not ping" bash -c \
    "item '$D.md' LINKY | grep -qF \"@$(printf '\342\200\213')hubot\" && item '$D.md' LINKY | grep -qF \"@$(printf '\342\200\213')monalisa\" && ! item '$D.md' LINKY | grep -qiE '&#x40;|&commat;'"
check "…a backslash already in the text cannot cancel an escape" bash -c "item '$D.md' LINKY | grep -qF '\\\\\#9'"
# An HTML entity spelling a reference character renders as that character on
# GitHub, so it is escaped as an entity: `&` becomes `&amp;` and the entity
# shows as its own text.
D="$TMP/entities"
ENTY='ENTY see &#x23;46 and owner/repo&#x23;1 and &num;46 and GH&hyphen;12 and https&colon;//evil.example/x and www&period;evil.example and a & b'
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 "$ENTY")]"
synth "$D" false
check "an entity spelling # cannot make a reference, local or owner/repo" bash -c \
    "item '$D.md' ENTY | grep -qF 'see &amp;#x23;46' && item '$D.md' ENTY | grep -qF 'repo&amp;#x23;1' && item '$D.md' ENTY | grep -qF '&amp;num;46'"
check "…nor one spelling the hyphen of GH-, the colon of a scheme or the dot of www." bash -c \
    "item '$D.md' ENTY | grep -qF 'GH&amp;hyphen;12' && item '$D.md' ENTY | grep -qF 'https&amp;colon;//' && item '$D.md' ENTY | grep -qF 'www&amp;period;'"
check "…no entity is left live" bash -c "! item '$D.md' ENTY | grep -qE '&(#x23|num|hyphen|colon|period);'"
check "…while a plain & still reads as & once rendered" bash -c "item '$D.md' ENTY | grep -qF 'a &amp; b'"
python3 -I "$HERE/agent-neutralise" < "$D.md" > "$D.again.md"
check "…and publish's agent-neutralise pass over it changes nothing" cmp -s "$D.md" "$D.again.md"
D="$TMP/invisible"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 "$(printf 'INVIS a\342\200\256b\357\273\277c\356\200\200d\342\201\240e')")]"
jq -n '{"review-c1":"success"}' > "$D/steps.json"
synth "$D" false
check "bidi overrides, zero-width and private-use characters are stripped (Cf, Co)" python3 -c 'import sys, unicodedata
line = [x for x in open(sys.argv[1], encoding="utf-8").read().splitlines() if "INVIS" in x][0]
assert "INVIS abcde" in line, line
assert not any(unicodedata.category(c) in ("Cf", "Co") for c in line), line' "$D.md"

# --- every path holds one reviewer --------------------------------------------
D="$TMP/mismatch"
envelope "$D/c1/opus/envelope.json" opus-c2 "[$(finding opus-c2-1 must src/a.ts 1 'MISPLACED claim.')]"
envelope "$D/c1/openrouter/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 'WRONG-SEAT claim.')]"
envelope "$D/conflict/opus/envelope.json" opus-c1 "[$(finding opus-c1-2 must src/a.ts 1 'NOT-CONFLICT claim.')]"
jq -n '{v:1, by:{id:"opus-c1",provider:"anthropic",model:"claude-review-test-1",family:"anthropic"},
    verdicts:[], usage:{input_tokens:1,output_tokens:1,wall_seconds:1,cost_usd:null}}' > "$D/c1/verdicts.json"
ledger "$D/c2/fix-ledger.json" 1 "[]"
jq -n '{"review-c1":"success"}' > "$D/steps.json"
synth "$D" false
check "an envelope under another reviewer's path is Not reviewed, and none of its findings shown" \
    bash -c "grep -qx 0 '$D.rc' && grep -qF '\`c1/opus/envelope.json\` holds reviewer \`opus-c2\` where only \`opus-c1\` may be' '$D.md' && ! grep -q 'MISPLACED' '$D.md'"
check "…an Opus envelope in the OpenRouter seat too" bash -c "grep -qF '\`c1/openrouter/envelope.json\` holds reviewer' '$D.md' && ! grep -q 'WRONG-SEAT' '$D.md'"
check "…and in the conflict seat" bash -c "grep -qF '\`conflict/opus/envelope.json\` holds reviewer' '$D.md' && ! grep -q 'NOT-CONFLICT' '$D.md'"
check "verdicts not by openrouter-c1 are Not reviewed" grep -qF '`c1/verdicts.json` holds reviewer `opus-c1` where only `openrouter-c1` may be' "$D.md"
check "a ledger under another cycle's path is Not reviewed" grep -qF '`c2/fix-ledger.json` is the ledger of another cycle' "$D.md"

# --- the conflict review is read from one path, counted once -------------------
D="$TMP/conflict"
envelope "$D/conflict/opus/envelope.json" opus-conflict "[$(finding opus-conflict-1 should src/a.ts 1 'CONFLICT claim.')]"
envelope "$D/conflict/envelope.json" opus-conflict "[$(finding opus-conflict-2 should src/a.ts 1 'ALTERNATE claim.')]"
jq -n '{"review-conflict":"success"}' > "$D/steps.json"
synth "$D" false
check "the conflict review is conflict/opus/envelope.json alone" bash -c "grep -q 'CONFLICT claim' '$D.md' && ! grep -q 'ALTERNATE claim' '$D.md'"
check "…and its usage is one row, not two" bash -c "[ \"\$(grep -c '^| \`opus-conflict\`' '$D.md')\" -eq 1 ]"

# --- steps.json absent or invalid -----------------------------------------------
D="$TMP/nosteps"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 should src/a.ts 1 'Claim.')]"
synth "$D" false
check "an absent steps.json is Not reviewed" grep -qF 'No `steps.json` reached the synthesis' "$D.md"
check "…and forces the degraded banner, --degraded false notwithstanding" grep -q '^> \*\*Review degraded\*\*' "$D.md"
echo '{"review-c1": "maybe"}' > "$D/steps.json"
synth "$D" false
check "an invalid steps.json is Not reviewed" grep -qF '`steps.json` is invalid' "$D.md"
check "…and forces the degraded banner too" grep -q '^> \*\*Review degraded\*\*' "$D.md"

# --- one document the validator chokes on stops nothing ---------------------------
D="$TMP/choke"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 'SURVIVOR claim.')]"
mkdir -p "$D/c2/opus"
python3 -c 'import sys; sys.stdout.write("[" * 200000 + "]" * 200000)' > "$D/c2/opus/envelope.json"
jq -n '{"review-c1":"success","review-c2":"success"}' > "$D/steps.json"
synth "$D" false
check "a document that raises while being read is Not reviewed, the run goes on" \
    bash -c "grep -qx 0 '$D.rc' && grep -qF '\`c2/opus/envelope.json\` could not be read' '$D.md' && grep -q 'SURVIVOR claim' '$D.md'"

# --- groups: one root, and it is a member ---------------------------------------
D="$TMP/loop"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 must src/a.ts 1 'LOOP-A claim.')]"
envelope "$D/c1/openrouter/envelope.json" openrouter-c1 "[$(finding openrouter-c1-1 should src/a.ts 2 'LOOP-B claim.')]" null
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 fixed 'a' openrouter-c1-1), $(entry openrouter-c1-1 fixed 'b')]"
ledger "$D/c2/fix-ledger.json" 2 "[$(entry openrouter-c1-1 fixed 'b' opus-c1-1)]"
jq -n '{"review-c1":"success"}' > "$D/steps.json"
synth "$D" false
check "a duplicate loop across two ledgers is one group under one root" \
    bash -c "grep -qx 0 '$D.rc' && [ \"\$(grep -c 'found by' '$D.md')\" -eq 1 ] && grep -q 'findings raised \*\*2\*\* (1 once duplicates are merged)' '$D.md'"
check "render_group refuses a group whose root is not a member" python3 -B -c 'import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("synth", sys.argv[1])
spec = importlib.util.spec_from_loader("synth", loader); m = importlib.util.module_from_spec(spec); loader.exec_module(m)
f = {"id": "opus-c1-1", "severity": "must", "path": "a", "line": 1, "claim": "c", "failure": "f"}
r = {"id": "opus-c1", "provider": "anthropic", "model": "m", "family": "anthropic"}
findings = {"opus-c1-1": {"finding": f, "reviewer": r}, "opus-c1-2": {"finding": dict(f, id="opus-c1-2"), "reviewer": r}}
try:
    m.render_group("opus-c1-1", ["opus-c1-2"], findings, {}, {})
except ValueError:
    sys.exit(0)
sys.exit(1)' "$SYNTH"

# --- the shared neutraliser, and publish's second pass over it -----------------
# The synthesis has no inert-markdown rules of its own for images, HTML and
# mentions: it loads agent-neutralise from beside itself, as
# agent-openrouter-review does, so the rules every posted body obeys live once.
WIRE="$TMP/wire"
mkdir -p "$WIRE"
cp "$SYNTH" "$VALIDATE" "$SCHEMA" "$WIRE/"
cat > "$WIRE/agent-neutralise" <<'PY'
def neutralise(text):
    return text + "NEUTRALISED-HERE"
PY
python3 -I "$WIRE/agent-review-synthesis" --dir "$TMP/inert" --out "$WIRE/out.md" --degraded false 2>/dev/null
check "reviewer text goes through the agent-neutralise beside the script" grep -q 'NEUTRALISED-HERE' "$WIRE/out.md"
rm "$WIRE/agent-neutralise"
python3 -I "$WIRE/agent-review-synthesis" --dir "$TMP/inert" --out "$WIRE/none.md" --degraded false 2>/dev/null
echo $? > "$WIRE/none.rc"
check "  and with none beside it the synthesis refuses rather than post raw text" \
    bash -c "grep -qx 1 '$WIRE/none.rc' && test ! -e '$WIRE/none.md'"
# publish runs agent-neutralise over every body it posts: over the synthesis
# that pass changes nothing, so the cap measured here still holds when posted.
for d in inert links full; do
    python3 -I "$HERE/agent-neutralise" < "$TMP/$d.md" > "$TMP/$d.again.md"
    check "publish's agent-neutralise pass over the $d synthesis changes nothing" cmp -s "$TMP/$d.md" "$TMP/$d.again.md"
done

# --- the 60 000-character cap -----------------------------------------------
D="$TMP/cap"
LONG=$(printf 'w%.0s' $(seq 1 990))
for n in 1 2 3; do
    id=opus-c$n; [ $n -eq 1 ] && id=opus-c1
    fs=$(for i in $(seq 1 120); do finding "$id-$i" should "src/f$i.ts" "$i" "C$n-$i $LONG"; done | jq -sc .)
    envelope "$D/c$n/opus/envelope.json" "$id" "$fs"
done
ledger "$D/c3/fix-ledger.json" 3 "[$(entry opus-c3-120 needs_human 'URGENT-HUMAN')]"
synth "$D" false
check "the comment is capped at 60 000 characters" bash -c "[ \$(python3 -c 'import sys;print(len(open(sys.argv[1],encoding=\"utf-8\").read()))' '$D.md') -le 60000 ]"
check "…with a note saying how many items were omitted" grep -q 'item(s) omitted: the synthesis is capped at 60000 characters' "$D.md"
check "…keeping what needs a human first" grep -q 'URGENT-HUMAN' "$D.md"
check "…and still ending with the footer and the French block" bash -c "grep -q '^### Usage' '$D.md' && tail -3 '$D.md' | grep -q 'artefacts du run'"
check "section counts are the true ones, not what fit" grep -q '^### Unresolved (359)' "$D.md"

# --- what is published ---------------------------------------------------------
# The full run's ledgers: OPUS-ONLY and SHARED fixed in cycle 1, CYCLE-TWO in
# cycle 2. The synthesis is told which candidate the pull request carries.
pub() {  # <name> <flags...> → $TMP/pub-<name>.md
    python3 "$SYNTH" --dir "$TMP/full" --out "$TMP/pub-$1.md" --degraded true "${@:2}" 2>/dev/null
}
pub fallback --artifact agent-patch --candidate candidate-c2 --gate failed --fallback passed
M="$TMP/pub-fallback.md"
check "fallback published: the banner says the gate failed and the implementer's patch is what is carried" \
    grep -q '^> \*\*Gate failed\*\* — the final gate failed on `candidate-c2`; the implementer.s own patch passed it' "$M"
check "…in French too" grep -q '^> \*\*Échec du gate\*\*' "$M"
check "…every referee fix moves to Not in the published patch" bash -c \
    "section_of '$M' 'OPUS-ONLY' | grep -q '^### Not in the published patch' && section_of '$M' 'CYCLE-TWO' | grep -q '^### Not in the published patch'"
check "…saying which cycle fixed it" bash -c "item '$M' 'CYCLE-TWO' | grep -q 'Not in the published patch: fixed in cycle 2'"
check "…and Fixed is empty" grep -q '^### Fixed (0)' "$M"
pub fallback-unv --artifact agent-patch --candidate candidate-c2 --gate failed --fallback passed --unverified opus-c2-1
check "…a fix not in the published patch is filed there even when it was also unverified" bash -c \
    "section_of '$TMP/pub-fallback-unv.md' 'CYCLE-TWO' | grep -q '^### Not in the published patch'"
pub older --artifact candidate-c1 --candidate candidate-c1 --gate passed --fallback none
M="$TMP/pub-older.md"
check "an older candidate published: the banner says it is not the newest" \
    grep -q '^> \*\*Not the newest candidate\*\* — this pull request carries `candidate-c1`, not the referee.s newest candidate `candidate-c2`' "$M"
check "…a fix of a later cycle is not in it, one of its own cycle is" bash -c \
    "section_of '$M' 'CYCLE-TWO' | grep -q '^### Not in the published patch' && section_of '$M' 'OPUS-ONLY' | grep -q '^### Fixed'"
pub bothfail --artifact candidate-c2 --candidate candidate-c2 --gate failed --fallback failed
M="$TMP/pub-bothfail.md"
check "gate and fallback both failed: the draft says it carries a candidate that failed the gate" \
    grep -q '^> \*\*Gate failed\*\* — the final gate failed on `candidate-c2`, and the implementer.s patch, gated once as the fallback, failed too; this draft carries `candidate-c2`, a candidate that failed the gate' "$M"
check "…and its fixes stay Fixed: they are in what is carried" bash -c "section_of '$M' 'CYCLE-TWO' | grep -q '^### Fixed'"
pub newest --artifact candidate-c2 --candidate candidate-c2 --gate passed --fallback none
M="$TMP/pub-newest.md"
check "the newest candidate, gated: no publish banner, nothing moved" bash -c \
    "! grep -qE 'Gate failed|Not the newest' '$M' && grep -q '^### Not in the published patch (0)' '$M'"
pub conflict --artifact candidate-conflict --candidate candidate-c1 --gate passed --fallback none
check "a resolution of an older candidate carries that candidate's fixes only" bash -c \
    "section_of '$TMP/pub-conflict.md' 'CYCLE-TWO' | grep -q '^### Not in the published patch'"

# --- unknown usage ----------------------------------------------------------------
D="$TMP/nullusage"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 should src/a.ts 1 'Claim.')]"
jq '.usage = {input_tokens:null, output_tokens:null, wall_seconds:null, cost_usd:null}' "$D/c1/opus/envelope.json" > "$D/x" \
    && mv "$D/x" "$D/c1/opus/envelope.json"
envelope "$D/c2/opus/envelope.json" opus-c2 "[]"
jq -n '{"review-c1":"success","review-c2":"success"}' > "$D/steps.json"
synth "$D" false
check "a step whose usage is unknown renders as unknown, and the comment is written" \
    bash -c "grep -qx 0 '$D.rc' && grep -q '^| \`opus-c1\` | \`$REVIEW_MODEL\` | unknown | unknown | unknown | n/a |' '$D.md'"
check "…its totals a floor over what is known" grep -q '^| \*\*Total\*\* | | ≥ 1000 | ≥ 200 | ≥ 2m05s | ≥ \$0.50' "$D.md"

# --- arguments ----------------------------------------------------------------
python3 "$SYNTH" --dir "$TMP/full" --out "$TMP/x.md" --degraded maybe 2>/dev/null; echo $? > "$TMP/arg.rc"
check "--degraded other than true|false exits 1" grep -qx 1 "$TMP/arg.rc"
python3 "$SYNTH" --dir "$TMP/nowhere" --out "$TMP/x.md" --degraded false 2>/dev/null; echo $? > "$TMP/arg.rc"
check "a missing --dir exits 1" grep -qx 1 "$TMP/arg.rc"
mkdir -p "$TMP/empty"
synth "$TMP/empty" true
check "an empty directory still yields a degraded comment" bash -c "grep -qx 0 '$TMP/empty.rc' && grep -q 'Review degraded' '$TMP/empty.md' && grep -q 'No step reported its usage' '$TMP/empty.md'"

echo "agent-review-synthesis, a fix no cycle verified and why the pull request is a draft:"
D="$TMP/unv"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 should src/a.ts 1 'Unverified fix.'),$(finding opus-c1-2 should src/b.ts 2 'Verified fix.')]"
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 fixed 'said so'),$(entry opus-c1-2 fixed 'did so')]"
printf '%s\n' 'a finding marked fixed whose files the cycle-1 delta never touched (opus-c1-1)' \
    'see ![x](https://evil.example/a.png) ping @octocat' > "$D.reasons"
python3 "$SYNTH" --dir "$D" --out "$D.md" --degraded false --unverified opus-c1-1 --draft-reasons "$D.reasons" \
    2>"$D.err"; echo $? > "$D.rc"
check "a fix decide reports unverified is never filed under Fixed" bash -c \
    "section_of '$D.md' 'Unverified fix.' | grep -qx '### Fixed — not verified (the delta never touched the files it named) (1)'"
check "  and says why" bash -c "item '$D.md' 'Unverified fix.' | grep -q 'Not verified: no cycle'"
check "  a verified fix stays under Fixed" bash -c "section_of '$D.md' 'Verified fix.' | grep -qx '### Fixed (1)'"
check "the draft banner lists decide's reasons" \
    grep -q '^> \*\*Draft\*\* — this pull request opens as a draft, a finding being left to a human: a finding marked fixed whose files the cycle-1 delta never touched (opus-c1-1); ' "$D.md"
check "  in French too" grep -q '^> \*\*Brouillon\*\*' "$D.md"
check "  as inert text: no image, no mention" bash -c "! grep -qF '![x]' '$D.md' && ! grep -qE '(^|[^A-Za-z0-9_])@octocat' '$D.md'"
python3 "$SYNTH" --dir "$D" --out "$D-none.md" --degraded false --draft-reasons "$TMP/absent.reasons"
check "no reasons (or no file) is no draft banner, and with no ids every fix is Fixed" bash -c \
    "! grep -q 'Draft\*\*' '$D-none.md' && section_of '$D-none.md' 'Unverified fix.' | grep -qx '### Fixed (2)'"

# A group is settled through its root: an unverified id that is a duplicate,
# not the root, still keeps the whole group out of Fixed.
D="$TMP/unvgroup"
envelope "$D/c1/opus/envelope.json" opus-c1 "[$(finding opus-c1-1 should src/a.ts 1 'GROUP root claim.')]"
envelope "$D/c1/openrouter/envelope.json" openrouter-c1 "[$(finding openrouter-c1-1 should src/a.ts 2 'GROUP member claim.')]" null
ledger "$D/c1/fix-ledger.json" 1 "[$(entry opus-c1-1 fixed 'root fix'),$(entry openrouter-c1-1 fixed 'same' opus-c1-1)]"
python3 "$SYNTH" --dir "$D" --out "$D.md" --degraded false --unverified openrouter-c1-1 2>/dev/null
check "an unverified duplicate keeps its group, filed under its root, out of Fixed" bash -c \
    "section_of '$D.md' 'GROUP root claim.' | grep -q '^### Fixed — not verified' && grep -q '^### Fixed (0)' '$D.md'"
python3 "$SYNTH" --dir "$D" --out "$D-ok.md" --degraded false --unverified opus-c9-1 2>/dev/null
check "  while an id of no group leaves it Fixed" bash -c "section_of '$D-ok.md' 'GROUP root claim.' | grep -qx '### Fixed (1)'"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
