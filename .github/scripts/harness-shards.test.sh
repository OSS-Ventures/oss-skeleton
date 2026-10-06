#!/usr/bin/env bash
# Tests for `make harness`'s regression shards (skeleton.mk): a HARNESS_SHARDS
# that is not a whole number from 1 to 999 is refused before anything runs,
# never skipped green; a good one launches exactly that many shards, i/n for
# each i; a failing shard fails the target; and the regression suite itself
# fails a shard that selects no test — naming the knob and the test count —
# or a malformed shard spec.
#
# The recipe runs with HARNESS_SUITES emptied and a fake standing in for the
# regression suite (HARNESS_REGRESSIONS), so this suite never reaches the real
# `make harness`, which runs this suite and would recurse.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# Every inner make starts clean: an outer `make harness HARNESS_SHARDS=2` puts
# ` -- HARNESS_SHARDS=2` in MAKEFLAGS, which beats a per-case environment, and
# `make all` hands down -j and its jobserver. Each case passes its own value.
inner_make() {
    env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL -u MAKEOVERRIDES \
        -u HARNESS_SHARDS -u HARNESS_RUN -u HARNESS_SUITES -u HARNESS_REGRESSIONS \
        "$@"
}
# inner_harness <env assignments…> -- <make variables…>: the make variables
# go on make's command line, where they beat skeleton.mk's own assignments.
inner_harness() {
    local envs=()
    while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
    shift
    inner_make "${envs[@]}" make -s -C "$ROOT" -f skeleton.mk harness HARNESS_SUITES= "$@"
}

cat >"$TMP/fake" <<'FAKE'
#!/bin/sh
echo "$AGENT_REGRESSIONS_SHARD" >> "$SHARD_LOG"
exit "${FAKE_RC:-0}"
FAKE

# harness <HARNESS_SHARDS value>: the recipe with the fake; sets rc and out.
harness() {
    rm -f "$TMP/shards.log"
    out=$(inner_harness SHARD_LOG="$TMP/shards.log" HARNESS_SHARDS="$1" -- HARNESS_REGRESSIONS="bash $TMP/fake" 2>&1)
    rc=$?
}
# A runner that only counts and records what it was handed (HARNESS_RUN), so
# the ceiling is checked without starting 999 processes.
cat >"$TMP/count" <<'COUNT'
#!/bin/sh
printf '%s\n' "$@" > "$RUN_LOG"
COUNT
counted() {
    rm -f "$TMP/run.log"
    out=$(inner_harness RUN_LOG="$TMP/run.log" HARNESS_SHARDS="$1" -- HARNESS_RUN="sh $TMP/count" 2>&1)
    rc=$?
}
launched() { if [ -f "$TMP/shards.log" ]; then sort "$TMP/shards.log" | tr '\n' ' '; fi; }

for bad in 0 -1 abc 1000 99999999999999999999 01 "4 " "2;true"; do
    harness "$bad"
    check "HARNESS_SHARDS='$bad' is refused, non-zero" '[ $rc != 0 ] && grep -q "HARNESS_SHARDS must be a whole number from 1 to 999" <<<"$out"'
    check "…and no shard ran" '[ ! -e "$TMP/shards.log" ]'
done

harness 3
check "HARNESS_SHARDS=3 passes with three green shards" '[ $rc = 0 ]'
check "…launching exactly 0/3, 1/3 and 2/3" '[ "$(launched)" = "0/3 1/3 2/3 " ]'

counted 999
check "HARNESS_SHARDS=999, the ceiling, is accepted and hands the runner 999 shards" '[ $rc = 0 ] && [ "$(grep -c "^AGENT_REGRESSIONS_SHARD=[0-9]*/999 " "$TMP/run.log")" = 999 ]'
counted 1
check "the shard runs the suite without python3 -I, which would drop the user site" \
    '[ "$(cat "$TMP/run.log")" = "AGENT_REGRESSIONS_SHARD=0/1 python3 .github/workflows/agent-regressions.test.py" ]'

rm -f "$TMP/shards.log"
out=$(inner_harness SHARD_LOG="$TMP/shards.log" -- HARNESS_REGRESSIONS="bash $TMP/fake" 2>&1); rc=$?
check "HARNESS_SHARDS unset defaults to four shards" '[ $rc = 0 ] && [ "$(launched)" = "0/4 1/4 2/4 3/4 " ]'

rm -f "$TMP/shards.log"
out=$(inner_harness SHARD_LOG="$TMP/shards.log" FAKE_RC=1 HARNESS_SHARDS=2 -- HARNESS_REGRESSIONS="bash $TMP/fake" 2>&1); rc=$?
check "a failing shard fails make harness" '[ $rc != 0 ] && grep -q "FAIL .*AGENT_REGRESSIONS_SHARD=" <<<"$out"'

# The regression suite's own side: these load the module, run no mutant.
REGRESSIONS="$ROOT/.github/workflows/agent-regressions.test.py"
AGENT_REGRESSIONS_SHARD=998/999 python3 "$REGRESSIONS" >"$TMP/empty.out" 2>&1; rc=$?
check "a shard that selects no test fails, never a green skip" '[ $rc != 0 ]'
check "…saying HARNESS_SHARDS exceeds the suite's test count" \
    'grep -qE "HARNESS_SHARDS=999 exceeds the suite.s test count \([0-9]+\)" "$TMP/empty.out"'
for spec in 4/4 -1/4 0/0 x/y 3; do
    AGENT_REGRESSIONS_SHARD=$spec python3 "$REGRESSIONS" >"$TMP/spec.out" 2>&1; rc=$?
    check "a malformed shard spec '$spec' exits non-zero, running nothing" '[ $rc != 0 ] && grep -q "AGENT_REGRESSIONS_SHARD must be i/n" "$TMP/spec.out"'
done

# The outer run's knobs never reach the cases: this suite, re-run under what
# `make harness HARNESS_SHARDS=2` and `HARNESS_SHARDS=2 make harness` hand it,
# still passes. Once, not recursively.
if [ -z "${HARNESS_SHARDS_NESTED:-}" ]; then
    HARNESS_SHARDS_NESTED=1 MAKEFLAGS=" -- HARNESS_SHARDS=2" MAKEOVERRIDES="HARNESS_SHARDS=2" MAKELEVEL=1 \
        HARNESS_SHARDS=2 bash "${BASH_SOURCE[0]}" >"$TMP/nested.out" 2>&1; rc=$?
    check "the suite passes under an outer run's HARNESS_SHARDS=2, in MAKEFLAGS and in the environment" \
        '[ $rc = 0 ] && grep -q " 0 failed$" "$TMP/nested.out"'
fi

echo "  $passed passed, $failed failed"
[ "$failed" = 0 ]
