#!/bin/bash
# Self-check for the subscription-token picker.
# Run: bash .github/agent-pick-token.test.sh
#
# Hermetic: a stub `curl` goes first on PATH. It reads the token the picker
# fed it through `--config -` on stdin — the only channel the picker may use —
# and the model off the request body, and answers with a scripted status line
# and headers per token, or per token and model when the fixture has one. Nothing here
# reaches the network, and a fixture token appearing anywhere the picker writes
# (stdout, stderr, GITHUB_OUTPUT, the job summary) or in curl's argv fails the
# suite: a token in argv is readable by every process on the runner.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
PICK="$ROOT/.github/agent-pick-token"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
FIX="$TMP/fixtures"
BIN="$TMP/bin"
mkdir -p "$FIX" "$BIN"
TOKENS=()
# A prefix no status label or summary word contains, so a leak check can grep
# for the whole value; `exhausted` is both a fixture name and a label.
P=sk-ant-oat01-fixture-
# Two distinct models, as the Claude runtime requires: a fixture with no
# per-model file answers both alike.
DEV=probe-dev-fixture
REVIEW=probe-review-fixture

ok() { echo "  ok   $1"; pass=$((pass + 1)); }
ko() { echo "  FAIL $1"; fail=$((fail + 1)); }

# The stub. `--config -` is required, so a picker that passed the token any
# other way gets no fixture and reads as unreachable.
cat > "$BIN/curl" <<'STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$STUB_ARGV"
case " $* " in *" --config - "*) ;; *) echo "stub: no --config -" >&2; exit 2 ;; esac
tok=$(sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p')
[ -n "$tok" ] || { echo "stub: no bearer header on stdin" >&2; exit 2; }
model=$(printf '%s\n' "$*" | sed -n 's/.*"model":"\([^"]*\)".*/\1/p')
# A fixture for this token on this model, $tok@$model.<kind>, wins over the
# token's own, $tok.<kind>.
base=$tok
for k in resp resp.1 exit exit.1 body; do
    [ -f "$STUB_FIX/$tok@$model.$k" ] && { base="$tok@$model"; break; }
done
# Attempt n of a token on a model serves $base.<kind>.n when it exists, else
# $base.<kind>: a fixture can fail its first attempts and then answer.
n=$(( $(cat "$STUB_STATE/$tok@$model.n" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$STUB_STATE/$tok@$model.n"
for f in "$STUB_FIX/$base.exit.$n" "$STUB_FIX/$base.exit"; do
    [ -f "$f" ] || continue
    [ -f "$STUB_FIX/$base.resp.$n" ] && break
    echo "curl: ($(cat "$f")) Operation timed out" >&2
    exit "$(cat "$f")"
done
# The body goes where `-o` says, from $base.body when the fixture has one.
out=""; prev=""
for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
for f in "$STUB_FIX/$base.resp.$n" "$STUB_FIX/$base.resp"; do
    [ -f "$f" ] || continue
    if [ -n "$out" ] && [ "$out" != /dev/null ]; then
        if [ -f "$STUB_FIX/$base.body" ]; then cp "$STUB_FIX/$base.body" "$out"; else : > "$out"; fi
    fi
    cat "$f"; exit 0
done
echo "stub: unknown token" >&2; exit 7
STUB
chmod +x "$BIN/curl"

# resp TOKEN STATUS [header…] — a scripted response, CRLF like the wire, on
# every model; resp_on MODEL TOKEN STATUS [header…] — on that model alone.
resp() {
    local tok=$P$1 status=$2; shift 2
    TOKENS+=("$tok")
    response "$status" "$@" > "$FIX/$tok.resp"
}
resp_on() {
    local model=$1 tok=$P$2 status=$3; shift 3
    TOKENS+=("$tok")
    response "$status" "$@" > "$FIX/$tok@$model.resp"
}
response() {
    local status=$1; shift
    printf 'HTTP/2 %s\r\n' "$status"
    for h in "$@"; do printf '%s\r\n' "$h"; done
    printf '\r\n'
}

# measured TOKEN FIVE_H SEVEN_D — a healthy 200 carrying both utilisations;
# measured_on MODEL TOKEN FIVE_H SEVEN_D — on that model alone.
measured() {
    resp "$1" 200 "anthropic-ratelimit-unified-status: allowed" \
        "anthropic-ratelimit-unified-5h-utilization: $2" \
        "anthropic-ratelimit-unified-7d-utilization: $3"
}
measured_on() {
    resp_on "$1" "$2" 200 "anthropic-ratelimit-unified-status: allowed" \
        "anthropic-ratelimit-unified-5h-utilization: $3" \
        "anthropic-ratelimit-unified-7d-utilization: $4"
}

timeout_token() { TOKENS+=("$P$1"); echo 28 > "$FIX/$P$1.exit"; }

# pick CASE RUN_ID S1 S2 S3 S4 [args…] — run the picker in its own case dir.
# An empty slot argument leaves that SLOTn_TOKEN unset.
pick() {
    local case=$1 run_id=$2; shift 2
    local dir="$TMP/cases/$case"
    mkdir -p "$dir"
    mkdir -p "$dir/state"
    local env_args=(PATH="$BIN:$PATH" STUB_FIX="$FIX" STUB_ARGV="$TMP/argv"
                    STUB_STATE="$dir/state" AGENT_PICK_RETRY_DELAY=0
                    AGENT_DEV_MODEL="${PICK_DEV-$DEV}" AGENT_REVIEW_MODEL="${PICK_REVIEW-$REVIEW}"
                    AGENT_RUNTIME="${PICK_RUNTIME-claude}"
                    GITHUB_OUTPUT="$dir/output" GITHUB_STEP_SUMMARY="$dir/summary")
    [ -n "$run_id" ] && env_args+=(GITHUB_RUN_ID="$run_id")
    local n
    for n in 1 2 3 4; do
        [ -n "$1" ] && env_args+=(SLOT${n}_TOKEN="$P$1")
        shift
    done
    env -i "${env_args[@]}" bash "$PICK" "$@" > "$dir/stdout" 2> "$dir/stderr"
    echo $? > "$dir/status"
    touch "$dir/output" "$dir/summary"
}

status_of() { cat "$TMP/cases/$1/status"; }
output_has() { grep -qxF -- "$2" "$TMP/cases/$1/output"; }

# picked CASE N — slot N was chosen, in both of the picker's spellings: the
# secret-name suffix `slot=` ("" for slot 1, `_N` otherwise) the workflow
# indexes CLAUDE_CODE_OAUTH_TOKEN{slot} with, and the plain `slot_index=N`
# agent-diagnose records. Exactly one of each, so a picker writing two
# disagreeing values fails here.
picked() {
    local case=$1 n=$2 suffix
    [ "$n" = 1 ] && suffix="" || suffix="_$n"
    output_has "$case" "slot=$suffix" && output_has "$case" "slot_index=$n" \
        && [ "$(grep -c '^slot=' "$TMP/cases/$case/output")" = 1 ] \
        && [ "$(grep -c '^slot_index=' "$TMP/cases/$case/output")" = 1 ]
}

expect() {  # expect CASE EXIT SLOT RESERVE LABEL — SLOT is the index, 1-4
    local case=$1 code=$2 slot=$3 reserve=$4 label=$5
    if [ "$(status_of "$case")" = "$code" ] && picked "$case" "$slot" \
            && output_has "$case" "reserve=$reserve"; then
        ok "$label"
    else
        ko "$label (exit $(status_of "$case"); output: $(tr '\n' ' ' < "$TMP/cases/$case/output"))"
    fi
}

echo "agent-pick-token — choosing"

measured low 0.10 0.20
measured high 0.50 0.60
measured tie-a 0.30 0.30
measured tie-b 0.33 0.10
measured far 0.40 0.40
measured hot 0.85 0.10
measured warm 0.79 0.20
# Each unmeasured fixture would score 0.90 if it were wrongly measured, so a
# picker that measures it excludes it next to `low`, and one that does not
# ties the two — the tests below see the difference at both run ids.
resp unmeasured-missing 200 "anthropic-ratelimit-unified-5h-utilization: 0.90"
resp unmeasured-malformed 200 "anthropic-ratelimit-unified-5h-utilization: lots" \
    "anthropic-ratelimit-unified-7d-utilization: 0.90"
resp unmeasured-dup 200 "anthropic-ratelimit-unified-5h-utilization: 0.01" \
    "Anthropic-Ratelimit-Unified-5h-Utilization: 0.02" \
    "anthropic-ratelimit-unified-7d-utilization: 0.90"
resp over-limit 200 "anthropic-ratelimit-unified-5h-utilization: 1.5" \
    "anthropic-ratelimit-unified-7d-utilization: 0.10"
measured edge 0.80 0.10
# An interim response carrying its own headers precedes the real one; only the
# last response counts, so this measures 0.10, not a disagreeing duplicate.
TOKENS+=("${P}interim")
printf 'HTTP/1.1 100 Continue\r\nanthropic-ratelimit-unified-5h-utilization: 0.50\r\n\r\nHTTP/2 200\r\nanthropic-ratelimit-unified-5h-utilization: 0.10\r\nanthropic-ratelimit-unified-7d-utilization: 0.10\r\n\r\n' \
    > "$FIX/${P}interim.resp"
resp dup-agree 200 "anthropic-ratelimit-unified-5h-utilization: 0.02" \
    "anthropic-ratelimit-unified-5h-utilization: 0.02" \
    "anthropic-ratelimit-unified-7d-utilization: 0.03"
resp e401 401
resp e403 403
resp exhausted 429 "anthropic-ratelimit-unified-status: rejected"
resp throttled 429 "anthropic-ratelimit-unified-status: allowed"
resp e500 500
resp e404 404
resp e404b 404
resp exhausted2 429 "anthropic-ratelimit-unified-status: rejected"
timeout_token slow

pick lowest 0 high low far ""
expect lowest 0 2 false "the lowest measured score wins"

pick tie0 0 tie-a far tie-b ""
pick tie1 1 tie-a far tie-b ""
if picked tie0 1 && picked tie1 3; then
    ok "two scores within 0.05 tie, and the run id picks between them"
else
    ko "two scores within 0.05 tie, and the run id picks between them"
fi

pick tie-norunid "" tie-a far tie-b ""
expect tie-norunid 0 1 false "a missing run id counts as 0"

for kind in missing malformed dup; do
    pick "unmeasured-$kind-0" 0 "unmeasured-$kind" low "" ""
    pick "unmeasured-$kind-1" 1 "unmeasured-$kind" low "" ""
    if picked "unmeasured-$kind-0" 1 && picked "unmeasured-$kind-1" 2; then
        ok "a $kind utilisation header leaves the slot usable but unmeasured, so every usable slot ties"
    else
        ko "a $kind utilisation header leaves the slot usable but unmeasured, so every usable slot ties"
    fi
done

pick over-0 0 over-limit low "" ""
pick over-1 1 over-limit low "" ""
if picked over-0 2 && picked over-1 2; then
    ok "a utilisation above 1 is measured and ranks last, not unmeasured"
else
    ko "a utilisation above 1 is measured and ranks last, not unmeasured"
fi

pick interim 1 interim far "" ""
expect interim 0 1 false "only the last response's headers count, after an interim 100"

pick dup-agree 0 far dup-agree "" ""
expect dup-agree 0 2 false "a duplicated header with one value still measures"

pick skipped 0 e401 e403 exhausted low
expect skipped 0 4 false "401, 403 and 429 are skipped"
pick skipped2 0 throttled e500 slow low
expect skipped2 0 4 false "a throttled 429, a 500 and a curl timeout are skipped"

pick gaps0 0 tie-a "" tie-b ""
pick gaps1 1 tie-a "" tie-b ""
if picked gaps0 1 && picked gaps1 3; then
    ok "slots 1 and 3 alone yield \`\` and \`_3\`, and the indexes 1 and 3"
else
    ko "slots 1 and 3 alone yield \`\` and \`_3\`, and the indexes 1 and 3"
fi

pick reserve 0 hot "" "" ""
expect reserve 0 1 true "a chosen score of 0.8 or more sets reserve=true"
if grep -q "80" "$TMP/cases/reserve/summary"; then
    ok "the reserve is named in the job summary"
else
    ko "the reserve is named in the job summary"
fi
pick edge 0 edge "" "" ""
expect edge 0 1 true "a chosen score of exactly 0.8 sets reserve=true"
pick below 0 warm "" "" ""
expect below 0 1 false "a chosen score below 0.8 leaves reserve=false"

# The allow case: the configuration every existing single-token repository has.
pick lone 0 low "" "" ""
expect lone 0 1 false "a lone slot-1 token yields slot= (empty), slot_index=1 and exit 0"

if grep -q '| 1 |' "$TMP/cases/lone/summary" && grep -q '0.10' "$TMP/cases/lone/summary"; then
    ok "the summary carries a per-slot table"
else
    ko "the summary carries a per-slot table"
fi

echo "agent-pick-token — two models"

# Each fixture answers the two models differently; the slot's score is the
# highest utilisation over both models and both windows.
measured_on "$DEV" two-a 0.10 0.10
measured_on "$REVIEW" two-a 0.70 0.20
measured_on "$DEV" two-b 0.40 0.40
measured_on "$REVIEW" two-b 0.30 0.35
pick two-max 0 two-a two-b "" ""
expect two-max 0 2 false "both models fine: the slot is ranked by its highest utilisation over both models"
measured_on "$DEV" two-hot 0.10 0.10
measured_on "$REVIEW" two-hot 0.85 0.10
pick two-reserve 0 two-hot "" "" ""
expect two-reserve 0 1 true "the reserve reads the slot's highest model, not the model it builds on"
# The same two cases with the deciding figure on the dev model, probed first,
# so a score that kept only the last model's reading picks the wrong slot.
measured_on "$DEV" two-c 0.70 0.20
measured_on "$REVIEW" two-c 0.10 0.10
measured_on "$DEV" two-d 0.30 0.35
measured_on "$REVIEW" two-d 0.40 0.40
pick two-max-dev 0 two-c two-d "" ""
expect two-max-dev 0 2 false "the highest utilisation counts when it is on the dev model too"
measured_on "$DEV" two-hot-dev 0.85 0.10
measured_on "$REVIEW" two-hot-dev 0.10 0.10
pick two-reserve-dev 0 two-hot-dev "" "" ""
expect two-reserve-dev 0 1 true "the reserve reads the dev model when it is the slot's highest"

# Exhausted on one required model: never picked, measured or unprobed.
measured_on "$DEV" half-dead 0.01 0.01
resp_on "$REVIEW" half-dead 429 "anthropic-ratelimit-unified-status: rejected"
pick half-skip 0 half-dead high "" ""
expect half-skip 0 2 false "a slot exhausted on one required model is skipped, however idle the other"
pick half-alone 0 half-dead "" "" ""
problem=$(sed -n 's/^problem=//p' "$TMP/cases/half-alone/output")
if [ "$(status_of half-alone)" = 1 ] && ! grep -q "^slot" "$TMP/cases/half-alone/output" \
        && [[ "$problem" == *"slot 1 exhausted (429) on $REVIEW"* ]]; then
    ok "a lone slot exhausted on one required model refuses, naming the model"
else
    ko "a lone slot exhausted on one required model refuses, naming the model (exit $(status_of half-alone): $problem)"
fi
pick half-fallback 0 half-dead e401 "" ""
expect half-fallback 0 2 false "an unprobed fallback never lands on a slot exhausted on one model"
PICK_RUNTIME=openrouter pick half-openrouter 0 half-dead "" "" ""
if [ "$(status_of half-openrouter)" = 1 ] && ! grep -q "^slot" "$TMP/cases/half-openrouter/output"; then
    ok "a slot exhausted on the review model is refused under the OpenRouter runtime too"
else
    ko "a slot exhausted on the review model is refused under the OpenRouter runtime too"
fi
measured_on "$REVIEW" dev-dead 0.01 0.01
resp_on "$DEV" dev-dead 429 "anthropic-ratelimit-unified-status: rejected"
PICK_RUNTIME=openrouter pick dev-dead-or 0 dev-dead "" "" ""
expect dev-dead-or 0 1 false "under the OpenRouter runtime a slot exhausted on the dev model alone is still picked"
pick dev-dead-alone 0 dev-dead "" "" ""
problem=$(sed -n 's/^problem=//p' "$TMP/cases/dev-dead-alone/output")
if [ "$(status_of dev-dead-alone)" = 1 ] && ! grep -q "^slot" "$TMP/cases/dev-dead-alone/output" \
        && [[ "$problem" == *"slot 1 exhausted (429) on $DEV"* ]]; then
    ok "under the Claude runtime a lone slot exhausted on the dev model alone refuses, naming it"
else
    ko "under the Claude runtime a lone slot exhausted on the dev model alone refuses, naming it (exit $(status_of dev-dead-alone): $problem)"
fi
pick dev-dead-fallback 0 dev-dead e401 "" ""
expect dev-dead-fallback 0 2 false "under the Claude runtime an unprobed fallback never lands on a slot exhausted on the dev model"

# One model answers with no utilisation header: usable but unmeasured, so
# every usable slot ties — ranked by nothing, refused by nothing.
measured_on "$DEV" half-blind 0.90 0.90
resp_on "$REVIEW" half-blind 200
pick half-blind-0 0 half-blind low "" ""
pick half-blind-1 1 half-blind low "" ""
if picked half-blind-0 1 && picked half-blind-1 2 && output_has half-blind-0 "fallback=false"; then
    ok "one model without headers leaves the slot unmeasured: every usable slot ties, and nothing is refused"
else
    ko "one model without headers leaves the slot unmeasured: every usable slot ties, and nothing is refused"
fi
# One model's probe refused on every slot (its shape, not a token): the run
# still goes ahead, unprobed.
measured_on "$DEV" shape-a 0.10 0.10
resp_on "$REVIEW" shape-a 404
measured_on "$DEV" shape-b 0.20 0.20
resp_on "$REVIEW" shape-b 404
pick half-rejected 0 shape-a shape-b "" ""
if [ "$(status_of half-rejected)" = 0 ] && output_has half-rejected "fallback=true" \
        && grep -qF "slot 1 probe rejected (404) on $REVIEW" "$TMP/cases/half-rejected/summary"; then
    ok "a model whose probe is rejected on every slot falls back to an unprobed pick, naming the model"
else
    ko "a model whose probe is rejected on every slot falls back to an unprobed pick, naming the model"
fi
if [ "$(grep -c '^| 1 | probe-' "$TMP/cases/half-rejected/summary")" = 2 ] \
        && grep -qF "| 1 | $DEV | usable | 0.10 | 0.10 |" "$TMP/cases/half-rejected/summary" \
        && grep -qF "| 1 | $REVIEW | probe rejected (404) |" "$TMP/cases/half-rejected/summary"; then
    ok "the summary carries one row per slot and model"
else
    ko "the summary carries one row per slot and model"
fi
# The fallback's ranking holds per slot across models: a 401/403 on either
# model is an answer about the token, so that slot is tried after one whose
# probes only throttled — and is still tried when nothing else is left.
measured_on "$DEV" half-401 0.01 0.01
resp_on "$REVIEW" half-401 401
pick half-401-rank0 0 half-401 throttled "" ""
pick half-401-rank1 1 half-401 throttled "" ""
if picked half-401-rank0 2 && picked half-401-rank1 2 && output_has half-401-rank0 "fallback=true"; then
    ok "a slot refused (401) on one model ranks after a throttled slot in the fallback"
else
    ko "a slot refused (401) on one model ranks after a throttled slot in the fallback"
fi
pick half-401-alone 0 half-401 "" "" ""
if [ "$(status_of half-401-alone)" = 0 ] && picked half-401-alone 1 && output_has half-401-alone "fallback=true" \
        && grep -q '^::warning::.*401/403' "$TMP/cases/half-401-alone/stdout"; then
    ok "a lone slot refused on one model is still tried, with the refused-token warning"
else
    ko "a lone slot refused on one model is still tried, with the refused-token warning"
fi

echo "agent-pick-token — retrying"

# A 529, a 500 and a curl timeout on the first attempt, then a healthy answer.
for kind in 529 500 exit; do
    TOKENS+=("${P}flaky-$kind")
    if [ "$kind" = exit ]; then echo 28 > "$FIX/${P}flaky-$kind.exit.1"
    else printf 'HTTP/2 %s\r\n\r\n' "$kind" > "$FIX/${P}flaky-$kind.resp.1"
    fi
    cp "$FIX/${P}low.resp" "$FIX/${P}flaky-$kind.resp"
    pick "flaky-$kind" 0 "flaky-$kind" "" "" ""
    expect "flaky-$kind" 0 1 false "a lone slot whose first probe fails ($kind) is retried and picked"
    if output_has "flaky-$kind" "fallback=false" && ! grep -q Warning "$TMP/cases/flaky-$kind/summary"; then
        ok "a retry that succeeds is an ordinary, measured pick ($kind)"
    else
        ko "a retry that succeeds is an ordinary, measured pick ($kind)"
    fi
done
pick retries 0 e500 "" "" ""
if [ "$(cat "$TMP/cases/retries/state/${P}e500@$DEV.n")" = 3 ] \
        && [ "$(cat "$TMP/cases/retries/state/${P}e500@$REVIEW.n")" = 3 ]; then
    ok "a slot answering 5xx every time is probed exactly three times on each model"
else
    ko "a slot answering 5xx every time is probed exactly three times on each model"
fi
pick once 0 e401 "" "" ""
if [ "$(cat "$TMP/cases/once/state/${P}e401@$DEV.n")" = 1 ] \
        && [ "$(cat "$TMP/cases/once/state/${P}e401@$REVIEW.n")" = 1 ]; then
    ok "a 4xx is not retried"
else
    ko "a 4xx is not retried"
fi

echo "agent-pick-token — falling back, and refusing"

# No usable slot, and none positively exhausted: an unprobed pick with a
# warning, by run id among the slots that might still work — the 401 in slot 2
# is passed over while a 404, a timeout and a throttle remain.
pick fallback0 0 e404 e401 slow throttled
pick fallback1 1 e404 e401 slow throttled
pick fallback2 2 e404 e401 slow throttled
if [ "$(status_of fallback0)" = 0 ] && picked fallback0 1 && picked fallback1 3 && picked fallback2 4 \
        && output_has fallback0 "fallback=true" && output_has fallback0 "reserve=false" \
        && ! grep -q '^problem=' "$TMP/cases/fallback0/output"; then
    ok "no usable slot and none exhausted falls back to an unprobed pick by run id, passing over the 401"
else
    ko "no usable slot and none exhausted falls back to an unprobed pick by run id, passing over the 401 (exit $(status_of fallback0))"
fi
for want in "slot 1 probe rejected (404)" "slot 2 invalid/expired/refused (401)" \
            "slot 3 unreachable (curl exit 28)" "slot 4 throttled (429)"; do
    if grep -qF "$want" "$TMP/cases/fallback0/summary" && grep -qF "$want" "$TMP/cases/fallback0/stdout"; then
        ok "the fallback warning names $want"
    else
        ko "the fallback warning names $want"
    fi
done
if grep -q '^::warning::' "$TMP/cases/fallback0/stdout"; then
    ok "the fallback is a ::warning:: annotation, not a silent pick"
else
    ko "the fallback is a ::warning:: annotation, not a silent pick"
fi
pick fallback403 0 e403 e500 e404 ""
case "$(grep '^::warning::' "$TMP/cases/fallback403/stdout")" in
    *"slot 1 invalid/expired/refused (403)"*"slot 2 unreachable (500)"*"slot 3 probe rejected (404)"*)
        ok "the fallback warning names a 403, a 500 and a 404 as probe rejected" ;;
    *) ko "the fallback warning names a 403, a 500 and a 404 as probe rejected" ;;
esac
pick rejected-all 0 e404 e404b "" ""
if output_has rejected-all "fallback=true" && [ "$(status_of rejected-all)" = 0 ]; then
    ok "every probe rejected (the probe's own shape refused) still runs"
else
    ko "every probe rejected (the probe's own shape refused) still runs"
fi
# An exhausted slot is never a fallback, even beside dead ones.
pick skip-exhausted 0 exhausted e401 "" ""
expect skip-exhausted 0 2 false "a fallback never lands on a positively exhausted slot"

# The fallback ranks: a throttled slot before a refused one, at every run id.
pick rank0 0 e401 throttled "" ""
pick rank1 1 e401 throttled "" ""
if picked rank0 2 && picked rank1 2 && output_has rank0 "fallback=true"; then
    ok "a 401 beside a throttled slot falls back on the throttled one"
else
    ko "a 401 beside a throttled slot falls back on the throttled one"
fi
pick rank-5xx 0 e403 e500 "" ""
expect rank-5xx 0 2 false "a 403 beside a 5xx falls back on the 5xx"
# Only refused slots left: one of them is still tried, and the warning says so.
pick only401-0 0 e401 e403 "" ""
pick only401-1 1 e401 e403 "" ""
if picked only401-0 1 && picked only401-1 2 && output_has only401-0 "fallback=true" \
        && grep -q '^::warning::.*401/403' "$TMP/cases/only401-0/stdout" \
        && grep -q '401/403' "$TMP/cases/only401-0/summary"; then
    ok "only 401/403 slots left: one is picked by run id, and the warning names it a refused token"
else
    ko "only 401/403 slots left: one is picked by run id, and the warning names it a refused token"
fi
if ! grep -q '401/403' "$TMP/cases/rank0/stdout"; then
    ok "a fallback that found a non-refused slot does not warn about a refused one"
else
    ko "a fallback that found a non-refused slot does not warn about a refused one"
fi
never=""
for run_id in 0 1 2 3; do
    pick "never-$run_id" "$run_id" exhausted e401 throttled ""
    picked "never-$run_id" 1 && never="$never $run_id"
    picked "never-$run_id" 3 || never="$never $run_id(not-3)"
done
if [ -z "$never" ]; then
    ok "an exhausted slot is never chosen, and the throttled one beats the 401"
else
    ko "an exhausted slot is never chosen, and the throttled one beats the 401:$never"
fi

pick dead 0 exhausted exhausted2 "" ""
problem=$(sed -n 's/^problem=//p' "$TMP/cases/dead/output")
if [ "$(status_of dead)" = 1 ] && ! grep -q "^slot" "$TMP/cases/dead/output" \
        && [[ "$problem" == "no usable subscription token: "* ]] \
        && [[ "$problem" == *"slot 1 exhausted (429)"*"slot 2 exhausted (429)"* ]]; then
    ok "every slot positively exhausted refuses, naming each slot"
else
    ko "every slot positively exhausted refuses, naming each slot (exit $(status_of dead): $problem)"
fi
# Malformed and exhausted are the two labels no fallback may land on; together
# they still refuse, and the malformed token is still never sent.
: > "$TMP/argv"
pick dead-mixed 0 'x" -o "/tmp/y' exhausted "" ""
if [ "$(status_of dead-mixed)" = 1 ] && ! grep -q "^slot" "$TMP/cases/dead-mixed/output" \
        && grep -q '^problem=.*slot 1 malformed (not sent).*slot 2 exhausted (429)' "$TMP/cases/dead-mixed/output" \
        && ! grep -qF '/tmp/y' "$TMP/argv"; then
    ok "a malformed slot beside an exhausted one refuses, and sends neither as a fallback"
else
    ko "a malformed slot beside an exhausted one refuses, and sends neither as a fallback"
fi

echo "agent-pick-token — the alternate"

# alt CASE N LABEL — the case exited 0 and wrote exactly one alternate, slot N
# in both spellings (the secret-name suffix and the index), or none: both
# empty when N is empty. `alternate=` alone cannot say "none", since slot 1's
# suffix is empty too; alternate_index is what decides.
alt() {
    local case=$1 n=$2 suffix=""
    [ -z "$n" ] || [ "$n" = 1 ] || suffix="_$n"
    if [ "$(status_of "$case")" = 0 ] && output_has "$case" "alternate=$suffix" \
            && output_has "$case" "alternate_index=$n" \
            && [ "$(grep -c '^alternate=' "$TMP/cases/$case/output")" = 1 ] \
            && [ "$(grep -c '^alternate_index=' "$TMP/cases/$case/output")" = 1 ]; then
        ok "$3"
    else
        ko "$3 (output: $(tr '\n' ' ' < "$TMP/cases/$case/output"))"
    fi
}

# Picks `low` (slot 2); of the others `tie-a` (0.30) outranks `far` (0.40)
# and `high` (0.60), so the alternate is the next-best, not the next index.
pick alt-ranked 0 high low far tie-a
alt alt-ranked 4 "the alternate is the best-ranked usable slot after the pick"
expect alt-ranked 0 2 false "naming an alternate leaves the pick itself unchanged"
pick alt-one 0 far high "" ""
alt alt-one 2 "an alternate of slot 2 is written as the suffix _2 and the index 2"
pick alt-first 0 far low "" ""
alt alt-first 1 "an alternate of slot 1 is written as the empty suffix and the index 1"
pick alt-lone 0 low "" "" ""
alt alt-lone "" "a lone slot has no alternate, and says so with an empty index"
pick alt-exhausted 0 low exhausted "" ""
alt alt-exhausted "" "an exhausted slot is never the alternate"
pick alt-malformed 0 low 'x" -o "/tmp/x' "" ""
alt alt-malformed "" "a malformed slot, never sent, is never the alternate"
pick alt-dead 0 low e401 throttled slow
alt alt-dead "" "a refused, throttled or unreachable slot is never the alternate beside a usable pick"
# Two slots within the tie margin: whichever the run id picks, the other is
# the alternate, so the two never coincide.
pick alt-tie0 0 tie-a far tie-b ""
pick alt-tie1 1 tie-a far tie-b ""
if picked alt-tie0 1 && output_has alt-tie0 "alternate_index=3" \
        && picked alt-tie1 3 && output_has alt-tie1 "alternate_index=1"; then
    ok "within a tie, the alternate is the tied slot the run id did not pick"
else
    ko "within a tie, the alternate is the tied slot the run id did not pick"
fi
# Unmeasured: no ranking, so the run id picks among the rest.
pick alt-unmeasured 0 unmeasured-missing low far ""
if picked alt-unmeasured 1 && output_has alt-unmeasured "alternate_index=2"; then
    ok "with a slot unmeasured, the alternate is chosen by run id among the other usable slots"
else
    ko "with a slot unmeasured, the alternate is chosen by run id among the other usable slots"
fi
# A fallback draws the alternate from the fallback pool — sent, not
# exhausted — the non-refused tier first, then the refused one.
pick alt-fallback 0 e404 exhausted e401 ""
if output_has alt-fallback "fallback=true" && picked alt-fallback 1 \
        && output_has alt-fallback "alternate_index=3"; then
    ok "on a fallback with no other likely slot, the alternate is a refused one, never the exhausted"
else
    ko "on a fallback with no other likely slot, the alternate is a refused one, never the exhausted"
fi
pick alt-fallback-likely 0 e404 e401 throttled ""
if picked alt-fallback-likely 1 && output_has alt-fallback-likely "alternate_index=3"; then
    ok "on a fallback, another slot that may still work is the alternate before a refused one"
else
    ko "on a fallback, another slot that may still work is the alternate before a refused one"
fi
pick alt-fallback-lone 0 e404 exhausted "" ""
alt alt-fallback-lone "" "on a fallback with no other sendable, non-exhausted slot, there is no alternate"
if grep -qF "retries once on slot 4" "$TMP/cases/alt-ranked/summary" \
        && grep -qF "retries once on no other slot" "$TMP/cases/alt-lone/summary"; then
    ok "the job summary names the alternate, or that there is none"
else
    ko "the job summary names the alternate, or that there is none"
fi
pick alt-probe 0 low far "" "" --probe-only
if ! grep -q '^alternate' "$TMP/cases/alt-probe/output"; then
    ok "--probe-only chooses no alternate either"
else
    ko "--probe-only chooses no alternate either"
fi
pick alt-dead-all 0 exhausted exhausted2 "" ""
if [ "$(status_of alt-dead-all)" = 1 ] && ! grep -q '^alternate' "$TMP/cases/alt-dead-all/output"; then
    ok "a refusal names no alternate"
else
    ko "a refusal names no alternate"
fi

echo "agent-pick-token — the models probed"

: > "$TMP/argv"
pick model 0 low "" "" ""
if [ "$(grep -cF "\"model\":\"$DEV\"" "$TMP/argv")" = 1 ] \
        && [ "$(grep -cF "\"model\":\"$REVIEW\"" "$TMP/argv")" = 1 ]; then
    ok "under the Claude runtime each slot is probed once on the dev model and once on the review model"
else
    ko "under the Claude runtime each slot is probed once on the dev model and once on the review model"
fi
for var in DEV REVIEW; do
    for bad in unset 'x", "max_tokens":999'; do
        : > "$TMP/argv"
        name="model-$var-$([ "$bad" = unset ] && echo unset || echo bad)"
        if [ "$var" = DEV ]; then PICK_DEV="$([ "$bad" = unset ] || printf '%s' "$bad")" pick "$name" 0 low "" "" ""
        else PICK_REVIEW="$([ "$bad" = unset ] || printf '%s' "$bad")" pick "$name" 0 low "" "" ""
        fi
        if [ "$(status_of "$name")" = 1 ] && [ ! -s "$TMP/argv" ] \
                && grep -q "^problem=.*AGENT_${var}_MODEL" "$TMP/cases/$name/output"; then
            ok "$([ "$bad" = unset ] && echo an unset || echo a malformed) AGENT_${var}_MODEL is refused before any probe"
        else
            ko "$([ "$bad" = unset ] && echo an unset || echo a malformed) AGENT_${var}_MODEL is refused before any probe"
        fi
    done
done
for bad in "" opencode; do
    : > "$TMP/argv"
    PICK_RUNTIME="$bad" pick "runtime-${bad:-unset}" 0 low "" "" ""
    if [ "$(status_of "runtime-${bad:-unset}")" = 1 ] && [ ! -s "$TMP/argv" ] \
            && grep -q '^problem=.*AGENT_RUNTIME' "$TMP/cases/runtime-${bad:-unset}/output"; then
        ok "an ${bad:-unset} AGENT_RUNTIME is refused before any probe"
    else
        ko "an ${bad:-unset} AGENT_RUNTIME is refused before any probe"
    fi
done
: > "$TMP/argv"
PICK_RUNTIME=openrouter pick openrouter 0 low "" "" ""
if [ "$(status_of openrouter)" = 0 ] && picked openrouter 1 \
        && ! grep -qF "\"model\":\"$DEV\"" "$TMP/argv" \
        && [ "$(grep -cF "\"model\":\"$REVIEW\"" "$TMP/argv")" = 1 ]; then
    ok "the OpenRouter runtime probes the review model alone, its implementer not being Claude"
else
    ko "the OpenRouter runtime probes the review model alone, its implementer not being Claude"
fi
: > "$TMP/argv"
PICK_REVIEW="$DEV" pick same-model 0 low "" "" ""
if [ "$(status_of same-model)" = 0 ] && [ "$(grep -cF "\"model\":\"$DEV\"" "$TMP/argv")" = 1 ]; then
    ok "two roles on one model probe it once"
else
    ko "two roles on one model probe it once"
fi

# A quote would end the curl config string and let the value inject options.
: > "$TMP/argv"
pick quoted 0 'x" -o "/tmp/x' "" "" ""
if [ "$(status_of quoted)" = 1 ] && [ ! -s "$TMP/argv" ] \
        && grep -q '^problem=.*slot 1 malformed (not sent)' "$TMP/cases/quoted/output"; then
    ok "a token that would break the curl config is never sent"
else
    ko "a token that would break the curl config is never sent"
fi

pick none 0 "" "" "" ""
if [ "$(status_of none)" = 1 ] && grep -q '^problem=' "$TMP/cases/none/output"; then
    ok "no configured slot outside --probe-only is refused"
else
    ko "no configured slot outside --probe-only is refused"
fi

echo "agent-pick-token — --probe-only"

dir="$TMP/cases/probe-nooutput"
mkdir -p "$dir"
env -i PATH="$BIN:$PATH" STUB_FIX="$FIX" STUB_ARGV="$TMP/argv" STUB_STATE="$dir" \
    AGENT_DEV_MODEL="$DEV" AGENT_REVIEW_MODEL="$REVIEW" AGENT_RUNTIME=claude \
    GITHUB_STEP_SUMMARY="$dir/summary" SLOT1_TOKEN="${P}low" SLOT2_TOKEN="${P}exhausted" \
    bash "$PICK" --probe-only > "$dir/stdout" 2> "$dir/stderr"
code=$?
if [ "$code" = 0 ] && [ ! -e "$dir/output" ] \
        && [ "$(grep -c '^| [12] | probe-\(dev\|review\)-fixture |' "$dir/summary")" = 4 ]; then
    ok "--probe-only probes every slot on both models, a row each, tolerates GITHUB_OUTPUT unset and exits 0"
else
    ko "--probe-only probes every slot on both models, a row each, tolerates GITHUB_OUTPUT unset and exits 0 (exit $code)"
fi

pick probe-output 0 low exhausted "" "" --probe-only
if [ "$(status_of probe-output)" = 0 ] && [ ! -s "$TMP/cases/probe-output/output" ]; then
    ok "--probe-only writes nothing to GITHUB_OUTPUT"
else
    ko "--probe-only writes nothing to GITHUB_OUTPUT"
fi

pick probe-dead 0 exhausted e401 "" "" --probe-only
if [ "$(status_of probe-dead)" = 0 ]; then
    ok "--probe-only exits 0 even when every slot is dead"
else
    ko "--probe-only exits 0 even when every slot is dead"
fi

dir="$TMP/cases/probe-none"
mkdir -p "$dir"
env -i PATH="$BIN:$PATH" STUB_FIX="$FIX" STUB_ARGV="$TMP/argv" STUB_STATE="$dir" \
    AGENT_DEV_MODEL="$DEV" AGENT_REVIEW_MODEL="$REVIEW" AGENT_RUNTIME=claude \
    bash "$PICK" --probe-only > "$dir/stdout" 2> "$dir/stderr"
code=$?
if [ "$code" = 0 ] && [ -s "$dir/stdout" ] && [ ! -s "$dir/stderr" ]; then
    ok "zero configured slots under --probe-only is a quiet skip"
else
    ko "zero configured slots under --probe-only is a quiet skip (exit $code)"
fi

pick bad-arg 0 low "" "" "" --bogus
if [ "$(status_of bad-arg)" != 0 ] && ! grep -q "^slot" "$TMP/cases/bad-arg/output"; then
    ok "an unknown argument is refused"
else
    ko "an unknown argument is refused"
fi

echo "agent-pick-token — the request shape"

# The picker's own comments say where each piece was read from; a change
# here is a change to what the probe claims to imitate. The version is
# PROBE_CLAUDE_CODE_VERSION, which tracks the CLI the pinned claude-code-action
# installs.
: > "$TMP/argv"
pick shape 0 low "" "" ""
for want in "anthropic-beta: claude-code-20250219,oauth-2025-04-20" "x-app: cli" \
            "User-Agent: claude-cli/2.1.284 (external, cli)" "anthropic-version: 2023-06-01" \
            '"system":[{"type":"text","text":"You are Claude Code, Anthropic'"'"'s official CLI for Claude."}]' \
            '"max_tokens":1,' ; do
    if grep -qF -- "$want" "$TMP/argv"; then
        ok "the probe sends $want"
    else
        ko "the probe sends $want"
    fi
done
if [ "$(wc -l < "$TMP/argv" | tr -d ' ')" = 2 ] \
        && awk '{ n = gsub(/anthropic-beta/, "") } n != 1 { bad = 1 } END { exit bad }' "$TMP/argv"; then
    ok "the probe sends one anthropic-beta header, not two"
else
    ko "the probe sends one anthropic-beta header, not two"
fi

echo "agent-pick-token — saying why a probe was refused"

resp said-no 429 "anthropic-ratelimit-unified-status: allowed" "retry-after: 17" \
    "request-id: req_fixture01"
printf '%s' '{"type":"error","error":{"type":"rate_limit_error","message":"This request would exceed your account'"'"'s rate limit. Please try again later."}}' \
    > "$FIX/${P}said-no.body"
resp keyish 400
printf '%s' '{"type":"error","error":{"type":"invalid_request_error","message":"bad key sk-ant-api03-SECRETSECRET and sk-or-v1-OTHERSECRET, Bearer abc.def | x"}}' \
    > "$FIX/${P}keyish.body"
resp echoes 400
TOKENS+=("${P}echoes")
printf '{"error":{"type":"invalid_request_error","message":"token %s refused"}}' "${P}echoes" \
    > "$FIX/${P}echoes.body"
resp long 400
printf '{"error":{"type":"invalid_request_error","message":"%s"}}' "$(printf 'y%.0s' $(seq 1 400))" \
    > "$FIX/${P}long.body"
resp not-json 403
printf '<html>nope</html>' > "$FIX/${P}not-json.body"

pick said 0 said-no keyish echoes long --probe-only
sum="$TMP/cases/said/summary"
if grep -qF "| rate_limit_error | This request would exceed your account's rate limit. Please try again later. | status=allowed, retry-after=17, request-id=req_fixture01 |" "$sum"; then
    ok "a refusal's error.type, error.message and headers land in its slot's row"
else
    ko "a refusal's error.type, error.message and headers land in its slot's row"
fi
if grep -qF "slot 1 on $DEV: skipped, throttled (429) — rate_limit_error: This request" "$TMP/cases/said/stdout"; then
    ok "the log line says why the slot was skipped"
else
    ko "the log line says why the slot was skipped"
fi
if ! grep -rqE 'SECRETSECRET|OTHERSECRET|abc\.def' "$TMP/cases/said" \
        && grep -qF 'sk-ant-[redacted] and sk-or-[redacted], Bearer [redacted] \| x' "$sum"; then
    ok "a key shape, a bearer value and a pipe in the message are redacted or escaped"
else
    ko "a key shape, a bearer value and a pipe in the message are redacted or escaped"
fi
if grep -qF "token [redacted] refused" "$sum"; then
    ok "a message quoting the slot's own token is redacted"
else
    ko "a message quoting the slot's own token is redacted"
fi
row=$(grep '^| 4 |' "$sum" | head -1)
if [[ "$row" == *"$(printf 'y%.0s' $(seq 1 200))..."* ]] && [[ "$row" != *"$(printf 'y%.0s' $(seq 1 201))"* ]]; then
    ok "error.message is truncated to 200 characters"
else
    ko "error.message is truncated to 200 characters"
fi
# A header value or an error.type outside its charset is dropped, not shown:
# a `|` would split the row, anything else is not what the API sends there.
resp hdr-odd 429 "anthropic-ratelimit-unified-status: allowed|x" "retry-after: 1|2" \
    "request-id: req <b>"
printf '%s' '{"error":{"type":"rate_limit_error|x","message":"m1"}}' > "$FIX/${P}hdr-odd.body"
resp type-odd 400 "retry-after: 5"
printf '%s' '{"error":{"type":"Rate Limit","message":"m2"}}' > "$FIX/${P}type-odd.body"
pick odd 0 hdr-odd type-odd "" "" --probe-only
if grep -qxF "| 1 | $DEV | throttled (429) |  |  |  | m1 |  |" "$TMP/cases/odd/summary" \
        && grep -qxF "| 2 | $REVIEW | probe rejected (400) |  |  |  | m2 | retry-after=5 |" "$TMP/cases/odd/summary"; then
    ok "a header value or an error.type outside its charset leaves its cell empty, a clean one still shows"
else
    ko "a header value or an error.type outside its charset leaves its cell empty, a clean one still shows"
fi

# The API's error text reaches a markdown table: an image in it would be
# fetched when the summary is viewed, and raw HTML rendered. Both come out
# inert; a fence in a table cell is text already, and ordinary words show.
resp md-img 400
printf '%s' '{"error":{"type":"invalid_request_error","message":"see ![x](https://e.invalid/i.png) <img src=https://e.invalid/i.png> ``` done"}}' \
    > "$FIX/${P}md-img.body"
pick mdimg 0 md-img "" "" "" --probe-only
if grep -qF '| see !\[x](https://e.invalid/i.png) &lt;img src=https://e.invalid/i.png> ``` done |' "$TMP/cases/mdimg/summary" \
        && ! grep -qE '(^|[^\\])!\[|<' "$TMP/cases/mdimg/summary"; then
    ok "an image or raw HTML in an error message is inert in the summary, and its words still show"
else
    ko "an image or raw HTML in an error message is inert in the summary, and its words still show"
fi

pick said-nojson 0 not-json low "" ""
if [ "$(status_of said-nojson)" = 0 ] && picked said-nojson 2 \
        && grep -qF "| 1 | $REVIEW | invalid/expired/refused (403) |  |  |  |  |  |" "$TMP/cases/said-nojson/summary"; then
    ok "a body that is not JSON leaves the diagnosis empty and the pick unchanged"
else
    ko "a body that is not JSON leaves the diagnosis empty and the pick unchanged"
fi

# Another slot's token, in the full setup-token charset; this slot's own token
# split across a line; bearer values in other spellings.
resp others 400
printf '%s' '{"error":{"type":"invalid_request_error","message":"saw sk-ant-oat01-Abc+Def/Ghi== then BEARER xyzzy1 and bearer:plugh2 and bearer=abc$fnord"}}' \
    > "$FIX/${P}others.body"
resp tabZZ7 400
TOKENS+=("${P}tabZZ7")
printf '{"error":{"type":"invalid_request_error","message":"got %s\\t%s done"}}' "${P}ta" "bZZ7" \
    > "$FIX/${P}tabZZ7.body"
resp splitQQ9 400
TOKENS+=("${P}splitQQ9")
printf '{"error":{"type":"invalid_request_error","message":"got %s\\n%s done"}}' "${P}spl" "itQQ9" \
    > "$FIX/${P}splitQQ9.body"
pick redact2 0 others splitQQ9 tabZZ7 "" --probe-only
if ! grep -rqE 'Abc\+Def|Ghi==|xyzzy1|plugh2|fnord|QQ9|ZZ7' "$TMP/cases/redact2" \
        && grep -qF 'BEARER [redacted] and bearer [redacted] and bearer [redacted]' "$TMP/cases/redact2/summary" \
        && [ "$(grep -cF 'got [redacted] done' "$TMP/cases/redact2/summary")" = 4 ] \
        && grep -qF 'got [redacted] done' "$TMP/cases/redact2/summary"; then
    ok "another slot's token, a bearer in any case and separator, and a token split by a newline or a tab are redacted"
else
    ko "another slot's token, a bearer in any case and separator, and a token split by a newline or a tab are redacted"
fi

# What the API writes can never start a line of the log, where `::` is a
# workflow command GitHub would obey.
resp inject 400
printf '%s' '{"error":{"type":"invalid_request_error","message":"::warning::x\n::set-output name=slot::4\r\n::error::y"}}' \
    > "$FIX/${P}inject.body"
resp inject-cr 429
printf '%s' '{"error":{"type":"rate_limit_error","message":"a\r::add-mask::z"}}' > "$FIX/${P}inject-cr.body"
pick inject 0 inject inject-cr "" "" --probe-only
if ! cat "$TMP/cases/inject/stdout" "$TMP/cases/inject/stderr" "$TMP/cases/inject/summary" \
        | tr '\r' '\n' | grep -q '^::' \
        && grep -qF "slot 1 on $DEV: skipped, probe rejected (400) — invalid_request_error: ::warning::x::set-output" "$TMP/cases/inject/stdout"; then
    ok "a message carrying a workflow command, a newline or a CR starts no line of output"
else
    ko "a message carrying a workflow command, a newline or a CR starts no line of output"
fi

echo "agent-pick-token — secrecy"

leaked=""
for tok in "${TOKENS[@]}"; do
    if grep -rqF -- "$tok" "$TMP/cases"; then leaked="$leaked $tok"; fi
done
if [ -z "$leaked" ]; then
    ok "no token value appears in stdout, stderr, GITHUB_OUTPUT or the summary"
else
    ko "token values leaked:$leaked"
fi

leaked=""
for tok in "${TOKENS[@]}"; do
    if grep -qF -- "$tok" "$TMP/argv" 2>/dev/null; then leaked="$leaked $tok"; fi
done
if [ -s "$TMP/argv" ] && [ -z "$leaked" ]; then
    ok "no token value reaches curl's argv"
else
    ko "token values in curl argv (or curl never ran):$leaked"
fi

echo
echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
