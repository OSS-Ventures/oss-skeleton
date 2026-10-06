#!/usr/bin/env bash
# Tests for run-parallel: a failure anywhere fails the run and shows its log,
# every failing command is reported, the commands do run at once, no command
# at all is refused, and an interrupt reaches the commands themselves.
set -u
RUN="$(cd "$(dirname "$0")" && pwd)/run-parallel"
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

out=$(bash "$RUN" "true" "echo fine" 2>&1); rc=$?
check "every command green: exit 0, one ok line each" '[ $rc = 0 ] && [ "$(grep -c "^  ok " <<<"$out")" = 2 ]'

out=$(bash "$RUN" "echo quiet-line" 2>&1); rc=$?
check "a passing command without a skip prints only its ok line" '[ $rc = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = 1 ] && grep -q "^  ok " <<<"$out"'

out=$(bash "$RUN" "echo noise; echo '  SKIP no python3: reachable'; echo '  skip codex checks: not on PATH'; echo '  ok   (not testable: skipped)'; echo 'test_x (m.T.test_x) ... skipped \"why\"'; echo '  ok   no dir skips leg 2'" 2>&1); rc=$?
check "a passing command's skip lines show under its ok, in every form the suites print" '[ $rc = 0 ] && grep -qF "| " <<<"$out" && grep -q "SKIP no python3" <<<"$out" && grep -q "skip codex checks" <<<"$out" && grep -q ": skipped)" <<<"$out" && grep -q "\.\.\. skipped" <<<"$out"'
check "…and only those: no other line, nor a word merely containing skip" '[ "$(grep -c "^    | " <<<"$out")" = 4 ] && ! grep -q "^    | .*\(noise\|skips leg 2\)" <<<"$out"'

out=$(bash "$RUN" "true" "echo the-log-line; exit 3" "true" 2>&1); rc=$?
check "one command red: exit 1" '[ $rc = 1 ]'
check "…naming it with its exit status" 'grep -q "FAIL .*(exit 3)$" <<<"$out"'
check "…and printing its log" 'grep -qF "| the-log-line" <<<"$out"'
check "…the green ones still reported ok" '[ "$(grep -c "^  ok " <<<"$out")" = 2 ]'

out=$(bash "$RUN" "echo first-log; exit 4" "true" "echo second-log; exit 5" 2>&1); rc=$?
check "two commands red: exit 1" '[ $rc = 1 ]'
check "…each named with its own status" 'grep -q "FAIL .*(exit 4)$" <<<"$out" && grep -q "FAIL .*(exit 5)$" <<<"$out"'
check "…each log printed, not only the first" 'grep -qF "| first-log" <<<"$out" && grep -qF "| second-log" <<<"$out"'

# A barrier rather than a stopwatch: each command marks itself started and
# waits for the other two, which only ends if all three run at once. A clock
# would read a loaded host as serial; the minute is a bound, not the measure.
bar=$(mktemp -d)
barrier="touch '$bar'/\$\$; for _ in \$(seq 1 600); do [ \$(ls '$bar' | wc -l) -ge 3 ] && exit 0; sleep 0.1; done; exit 1"
bash "$RUN" "$barrier" "$barrier" "$barrier" >/dev/null 2>&1; rc=$?
check "the commands run at once, not one after another" '[ $rc = 0 ]'
rm -rf "$bar"

bash "$RUN" >/dev/null 2>&1; rc=$?
check "no command is refused, never reported green" '[ $rc != 0 ]'

out=$(bash "$RUN" "kill -9 \$\$" 2>&1); rc=$?
check "a command killed by a signal is a failure" '[ $rc = 1 ] && grep -q "FAIL" <<<"$out"'

out=$(echo typed | bash "$RUN" "read -r line && echo \"got \$line\"" 2>&1); rc=$?
check "a command reads no stdin of the caller's" '! grep -q "got typed" <<<"$out"'

# An interrupt reaches the commands themselves, not only their wrappers: the
# command below would write its file after run-parallel had exited.
# Killed only once both commands have started, read off files they write
# first, so a slow host cannot deliver the signal before the trap is set.
tmp=$(mktemp -d)
bash "$RUN" "touch '$tmp/a'; sleep 3; touch '$tmp/late'" \
    "bash -c 'touch $tmp/b; sleep 3; touch $tmp/late-child'" >/dev/null 2>&1 &
runner=$!
for _ in $(seq 1 600); do [ -e "$tmp/a" ] && [ -e "$tmp/b" ] && break; sleep 0.1; done
kill -TERM "$runner"; wait "$runner"; rc=$?
sleep 4
check "an interrupt exits 130" '[ $rc = 130 ]'
check "…and stops the commands it started" '[ ! -e "$tmp/late" ]'
check "…and what those commands started in turn" '[ ! -e "$tmp/late-child" ]'
rm -rf "$tmp"

# A hang-up is an interrupt too: a closed terminal must not orphan the suites.
tmp=$(mktemp -d)
bash "$RUN" "touch '$tmp/a'; sleep 3; touch '$tmp/late'" >/dev/null 2>&1 &
runner=$!
for _ in $(seq 1 600); do [ -e "$tmp/a" ] && break; sleep 0.1; done
kill -HUP "$runner"; wait "$runner"; rc=$?
sleep 4
check "a hang-up exits 130 and stops the commands" '[ $rc = 130 ] && [ ! -e "$tmp/late" ]'
rm -rf "$tmp"

echo "  $passed passed, $failed failed"
[ "$failed" = 0 ]
