#!/usr/bin/env bash
# Tests for run-parallel: a failure anywhere fails the run and shows its log,
# every failing command is reported, the commands do run at once, no command
# at all is refused, and an interrupt reaches the commands themselves.
set -u
RUN="$(cd "$(dirname "$0")" && pwd)/run-parallel"
passed=0; failed=0
# An interrupt keeps its log directory: every run-parallel here makes it under
# this suite's own TMPDIR, so nothing is left in the caller's.
OWN_TMP=$(mktemp -d)
export TMPDIR="$OWN_TMP"
trap 'rm -rf "$OWN_TMP"' EXIT
# stays_quiet <file> <seconds>: true when nothing more is written to <file>
# over that long. It watches the symptom a leaked progress loop has — stderr
# still being written — rather than listing processes by name.
stays_quiet() {
    local before; before=$(wc -c <"$1")
    sleep "$2"
    [ "$(wc -c <"$1")" = "$before" ]
}
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

out=$(bash "$RUN" "true" "echo fine" 2>&1); rc=$?
check "every command green: exit 0, one ok line each" '[ $rc = 0 ] && [ "$(grep -c "^  ok " <<<"$out")" = 2 ]'

out=$(bash "$RUN" "echo quiet-line" 2>&1); rc=$?
check "a passing command without a skip prints only its ok line" '[ $rc = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = 1 ] && grep -q "^  ok " <<<"$out"'
TMP_ERR=$OWN_TMP/caller-stderr
# A command inherits none of run-parallel's own descriptors: the copy of the
# caller's stderr it keeps while launching would let a command write past its
# log, and let a process it leaves behind hold the caller's stderr open.
err=$(bash "$RUN" "echo leaked >&3 || true" 2>&1 >/dev/null); rc=$?
check "a command writing to fd 3 reaches no caller's stream" '[ $rc = 0 ] && [ -z "$err" ]'
out=$(bash "$RUN" "echo to-its-stderr >&2; exit 1" 2>"$TMP_ERR"); rc=$?
check "…while its own stderr still goes to its log, shown on a failure, never the caller's stderr (must remain allowed)" \
    '[ $rc = 1 ] && grep -q "^    | to-its-stderr$" <<<"$out" && [ ! -s "$TMP_ERR" ]'
# Many quick runs at once print nothing but their ok line either: bash's own
# job-control and trap warnings reached the caller's stderr under load. The
# progress loop is forked and stopped at once, and never due to print. This
# only catches the race when the host is contended, never wrongly fails.
contend=$(mktemp -d)
for k in 1 2 3 4 5 6 7 8; do
    ( for _ in $(seq 1 25); do
          o=$(RUN_PARALLEL_PROGRESS=3600 bash "$RUN" "echo quick" 2>&1); r=$?
          { [ "$r" = 0 ] && [ "$(grep -c . <<<"$o")" = 1 ] && grep -q "^  ok .*echo quick$" <<<"$o"; } \
              || printf 'rc=%s\n%s\n' "$r" "$o" >> "$contend/extra.$k"
      done ) &
done
wait
check "200 quick runs, 8 at a time, each exit 0 and print only their ok line" '! cat "$contend"/extra.* 2>/dev/null | grep -q .'
rm -rf "$contend"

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

# Progress: a silent run of minutes reads as a hang. A line on stderr every
# RUN_PARALLEL_PROGRESS seconds (60 by default, 0 for none) names how many
# have finished and what still runs; stdout keeps its ok/FAIL form. The held
# command waits on a release file, so the line is read while it still runs,
# whatever the host's load.
t=$(mktemp -d); errf="$t/err"; outf="$t/out"
RUN_PARALLEL_PROGRESS=1 bash "$RUN" "true" "touch '$t/started'; while [ ! -e '$t/release' ]; do sleep 0.1; done" >"$outf" 2>"$errf" &
runner=$!
for _ in $(seq 1 300); do grep -q "progress 1/2" "$errf" 2>/dev/null && break; sleep 0.1; done
touch "$t/release"; wait "$runner"; rc=$?
check "a long run prints a progress line on stderr naming what still runs" '[ $rc = 0 ] && grep "progress 1/2" "$errf" | grep -q "touch"'
check "…and stdout holds only the ok lines, as before" '[ "$(wc -l <"$outf" | tr -d " ")" = 2 ] && [ "$(grep -c "^  ok " "$outf")" = 2 ]'
check "…and no progress line follows a normal exit" 'stays_quiet "$errf" 2.5'
RUN_PARALLEL_PROGRESS=0 bash "$RUN" "sleep 2" >"$outf" 2>"$errf"; rc=$?
check "RUN_PARALLEL_PROGRESS=0 prints no progress line (must remain allowed)" '[ $rc = 0 ] && [ ! -s "$errf" ]'
rm -rf "$t"

# A normal exit leaves no log directory behind.
tmpd=$(mktemp -d)
TMPDIR="$tmpd" RUN_PARALLEL_PROGRESS=1 bash "$RUN" "sleep 2" >/dev/null 2>&1
check "a normal exit removes its log directory" '[ -z "$(ls -A "$tmpd")" ]'
rm -rf "$tmpd"

# An interrupt keeps the logs and says where, so a killed run can be read, and
# stops the progress line with the rest.
tmpd=$(mktemp -d); outf="$tmpd/out"; errf="$tmpd/err"
TMPDIR="$tmpd" RUN_PARALLEL_PROGRESS=1 bash "$RUN" "echo inlog; touch '$tmpd/a'; sleep 5" >"$outf" 2>"$errf" &
runner=$!
for _ in $(seq 1 600); do [ -e "$tmpd/a" ] && grep -q progress "$errf" 2>/dev/null && break; sleep 0.1; done
kill -TERM "$runner"; wait "$runner"; rc=$?
dir=$(grep 'interrupted' "$outf" | grep -o '/[^ ]*$' | head -1)
check "an interrupt names its log directory, and it exists" '[ $rc = 130 ] && [ -n "$dir" ] && [ -d "$dir" ]'
check "…holding the running command's log" '[ -n "$dir" ] && grep -qF inlog "$dir"/0.log'
check "…and no progress line follows it" 'stays_quiet "$errf" 2.5'
rm -rf "$tmpd"

# SIGKILL runs no trap: the progress line must still stop on its own, or it
# would loop forever and hold the caller's stderr pipe open.
tmpd=$(mktemp -d); errf="$tmpd/err"
# The held command is bounded, so no path through this case — a regression,
# a host too slow to print a line — can leave it holding the suite open.
RUN_PARALLEL_PROGRESS=1 bash "$RUN" "for _ in \$(seq 1 300); do [ -e '$tmpd/release' ] && break; sleep 0.1; done" >/dev/null 2>"$errf" &
runner=$!
for _ in $(seq 1 300); do grep -q progress "$errf" 2>/dev/null && break; sleep 0.1; done
grep -q progress "$errf" && kill -KILL "$runner"; killed=$?
[ "$killed" = 0 ] || touch "$tmpd/release"
wait "$runner" 2>/dev/null
sleep 1.5
check "a SIGKILLed run's progress line stops within seconds" '[ $killed = 0 ] && stays_quiet "$errf" 2.5'
touch "$tmpd/release"; sleep 0.5; rm -rf "$tmpd"

echo "  $passed passed, $failed failed"
[ "$failed" = 0 ]
