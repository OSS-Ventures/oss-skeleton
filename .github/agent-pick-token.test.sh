#!/bin/bash
# Self-check for the subscription-token picker.
# Run: bash .github/agent-pick-token.test.sh
#
# Hermetic: a stub `curl` goes first on PATH. It reads the token the picker
# fed it through `--config -` on stdin — the only channel the picker may use —
# and answers with a scripted status line and headers per token. Nothing here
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
MODEL=probe-model-fixture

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
if [ -f "$STUB_FIX/$tok.exit" ]; then
    echo "curl: ($(cat "$STUB_FIX/$tok.exit")) Operation timed out" >&2
    exit "$(cat "$STUB_FIX/$tok.exit")"
fi
[ -f "$STUB_FIX/$tok.resp" ] || { echo "stub: unknown token" >&2; exit 7; }
cat "$STUB_FIX/$tok.resp"
STUB
chmod +x "$BIN/curl"

# resp TOKEN STATUS [header…] — a scripted response, CRLF like the wire.
resp() {
    local tok=$P$1 status=$2; shift 2
    TOKENS+=("$tok")
    {
        printf 'HTTP/2 %s\r\n' "$status"
        for h in "$@"; do printf '%s\r\n' "$h"; done
        printf '\r\n'
    } > "$FIX/$tok.resp"
}

# measured TOKEN FIVE_H SEVEN_D — a healthy 200 carrying both utilisations.
measured() {
    resp "$1" 200 "anthropic-ratelimit-unified-status: allowed" \
        "anthropic-ratelimit-unified-5h-utilization: $2" \
        "anthropic-ratelimit-unified-7d-utilization: $3"
}

timeout_token() { TOKENS+=("$P$1"); echo 28 > "$FIX/$P$1.exit"; }

# pick CASE RUN_ID S1 S2 S3 S4 [args…] — run the picker in its own case dir.
# An empty slot argument leaves that SLOTn_TOKEN unset.
pick() {
    local case=$1 run_id=$2; shift 2
    local dir="$TMP/cases/$case"
    mkdir -p "$dir"
    local env_args=(PATH="$BIN:$PATH" STUB_FIX="$FIX" STUB_ARGV="$TMP/argv"
                    AGENT_MODEL="${PICK_MODEL-$MODEL}"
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

expect() {  # expect CASE EXIT SLOT RESERVE LABEL
    local case=$1 code=$2 slot=$3 reserve=$4 label=$5
    if [ "$(status_of "$case")" = "$code" ] && output_has "$case" "slot=$slot" \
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
timeout_token slow

pick lowest 0 high low far ""
expect lowest 0 _2 false "the lowest measured score wins"

pick tie0 0 tie-a far tie-b ""
pick tie1 1 tie-a far tie-b ""
if output_has tie0 "slot=" && output_has tie1 "slot=_3"; then
    ok "two scores within 0.05 tie, and the run id picks between them"
else
    ko "two scores within 0.05 tie, and the run id picks between them"
fi

pick tie-norunid "" tie-a far tie-b ""
expect tie-norunid 0 "" false "a missing run id counts as 0"

for kind in missing malformed dup; do
    pick "unmeasured-$kind-0" 0 "unmeasured-$kind" low "" ""
    pick "unmeasured-$kind-1" 1 "unmeasured-$kind" low "" ""
    if output_has "unmeasured-$kind-0" "slot=" && output_has "unmeasured-$kind-1" "slot=_2"; then
        ok "a $kind utilisation header leaves the slot usable but unmeasured, so every usable slot ties"
    else
        ko "a $kind utilisation header leaves the slot usable but unmeasured, so every usable slot ties"
    fi
done

pick over-0 0 over-limit low "" ""
pick over-1 1 over-limit low "" ""
if output_has over-0 "slot=_2" && output_has over-1 "slot=_2"; then
    ok "a utilisation above 1 is measured and ranks last, not unmeasured"
else
    ko "a utilisation above 1 is measured and ranks last, not unmeasured"
fi

pick interim 1 interim far "" ""
expect interim 0 "" false "only the last response's headers count, after an interim 100"

pick dup-agree 0 far dup-agree "" ""
expect dup-agree 0 _2 false "a duplicated header with one value still measures"

pick skipped 0 e401 e403 exhausted low
expect skipped 0 _4 false "401, 403 and 429 are skipped"
pick skipped2 0 throttled e500 slow low
expect skipped2 0 _4 false "a throttled 429, a 500 and a curl timeout are skipped"

pick gaps0 0 tie-a "" tie-b ""
pick gaps1 1 tie-a "" tie-b ""
if output_has gaps0 "slot=" && output_has gaps1 "slot=_3"; then
    ok "slots 1 and 3 alone yield \`\` and \`_3\`"
else
    ko "slots 1 and 3 alone yield \`\` and \`_3\`"
fi

pick reserve 0 hot "" "" ""
expect reserve 0 "" true "a chosen score of 0.8 or more sets reserve=true"
if grep -q "80" "$TMP/cases/reserve/summary"; then
    ok "the reserve is named in the job summary"
else
    ko "the reserve is named in the job summary"
fi
pick edge 0 edge "" "" ""
expect edge 0 "" true "a chosen score of exactly 0.8 sets reserve=true"
pick below 0 warm "" "" ""
expect below 0 "" false "a chosen score below 0.8 leaves reserve=false"

# The allow case: the configuration every existing single-token repository has.
pick lone 0 low "" "" ""
expect lone 0 "" false "a lone slot-1 token yields slot= (empty) and exit 0"

if grep -q '| 1 |' "$TMP/cases/lone/summary" && grep -q '0.10' "$TMP/cases/lone/summary"; then
    ok "the summary carries a per-slot table"
else
    ko "the summary carries a per-slot table"
fi

echo "agent-pick-token — refusing"

pick dead 0 exhausted e401 slow throttled
problem=$(sed -n 's/^problem=//p' "$TMP/cases/dead/output")
if [ "$(status_of dead)" = 1 ] && ! output_has dead "slot=" \
        && [[ "$problem" == "no usable subscription token: "* ]]; then
    ok "every slot dead exits 1 with a problem and no slot"
else
    ko "every slot dead exits 1 with a problem and no slot (exit $(status_of dead): $problem)"
fi
for want in "slot 1 exhausted (429)" "slot 2 invalid/expired/refused (401)" \
            "slot 3 unreachable (curl exit 28)" "slot 4 throttled (429)"; do
    case "$problem" in
        *"$want"*) ok "the problem names $want" ;;
        *) ko "the problem names $want ($problem)" ;;
    esac
done
pick dead403 0 e403 e500 e404 ""
case "$(sed -n 's/^problem=//p' "$TMP/cases/dead403/output")" in
    *"slot 1 invalid/expired/refused (403)"*"slot 2 unreachable (500)"*"slot 3 probe rejected (404)"*)
        ok "the problem names a 403, a 500 and a 404 as probe rejected" ;;
    *) ko "the problem names a 403, a 500 and a 404 as probe rejected" ;;
esac

echo "agent-pick-token — the model probed"

: > "$TMP/argv"
pick model 0 low "" "" ""
if grep -qF "\"model\":\"$MODEL\"" "$TMP/argv"; then
    ok "the probe asks for AGENT_MODEL, the model the run will use"
else
    ko "the probe asks for AGENT_MODEL, the model the run will use"
fi
for bad in unset 'x", "max_tokens":999'; do
    : > "$TMP/argv"
    if [ "$bad" = unset ]; then PICK_MODEL="" pick "model-$bad" 0 low "" "" ""
    else PICK_MODEL="$bad" pick "model-bad" 0 low "" "" ""; bad=bad
    fi
    if [ "$(status_of "model-$bad")" = 1 ] && [ ! -s "$TMP/argv" ] \
            && grep -q '^problem=.*AGENT_MODEL' "$TMP/cases/model-$bad/output"; then
        ok "an $bad AGENT_MODEL is refused before any probe"
    else
        ko "an $bad AGENT_MODEL is refused before any probe"
    fi
done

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
env -i PATH="$BIN:$PATH" STUB_FIX="$FIX" STUB_ARGV="$TMP/argv" AGENT_MODEL="$MODEL" \
    GITHUB_STEP_SUMMARY="$dir/summary" SLOT1_TOKEN="${P}low" SLOT2_TOKEN="${P}exhausted" \
    bash "$PICK" --probe-only > "$dir/stdout" 2> "$dir/stderr"
code=$?
if [ "$code" = 0 ] && grep -q '| 2 |' "$dir/summary" && [ ! -e "$dir/output" ]; then
    ok "--probe-only probes every slot, tolerates GITHUB_OUTPUT unset and exits 0"
else
    ko "--probe-only probes every slot, tolerates GITHUB_OUTPUT unset and exits 0 (exit $code)"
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
env -i PATH="$BIN:$PATH" STUB_FIX="$FIX" STUB_ARGV="$TMP/argv" AGENT_MODEL="$MODEL" \
    bash "$PICK" --probe-only > "$dir/stdout" 2> "$dir/stderr"
code=$?
if [ "$code" = 0 ] && [ -s "$dir/stdout" ] && [ ! -s "$dir/stderr" ]; then
    ok "zero configured slots under --probe-only is a quiet skip"
else
    ko "zero configured slots under --probe-only is a quiet skip (exit $code)"
fi

pick bad-arg 0 low "" "" "" --bogus
if [ "$(status_of bad-arg)" != 0 ] && ! output_has bad-arg "slot="; then
    ok "an unknown argument is refused"
else
    ko "an unknown argument is refused"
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
