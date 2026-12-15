#!/usr/bin/env bash
# Tests for run-parallel: a failure anywhere fails the run and shows its log,
# every failing command is reported, the commands do run at once, no command
# at all is refused, and an interrupt reaches the commands themselves.
set -u
# make harness runs this suite under RUN_PARALLEL_JOBS=<HARNESS_JOBS>: each case sets the cap it means.
unset RUN_PARALLEL_JOBS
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

# The opening line on stderr (commands, cpus, cap) is not what the stderr
# checks below compare: `quiet` drops it and nothing else.
quiet() { grep -v '^run-parallel: [0-9]* commands, .* cpu(s), cap ' || true; }
# merged <args…>: run-parallel's stdout and stderr, header dropped, its exit in rc.
merged() { local f="$OWN_TMP/merged"; env "$@" > "$f" 2>&1; rc=$?; out=$(quiet < "$f"); }

out=$(bash "$RUN" "true" "echo fine" 2>&1); rc=$?
check "every command green: exit 0, one ok line each" '[ $rc = 0 ] && [ "$(grep -c "^  ok " <<<"$out")" = 2 ]'

merged RUN_PARALLEL_X=1 bash "$RUN" "echo quiet-line"
check "a passing command without a skip prints only its ok line" '[ $rc = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = 1 ] && grep -q "^  ok " <<<"$out"'
TMP_ERR=$OWN_TMP/caller-stderr
# A command inherits none of run-parallel's own descriptors: the copy of the
# caller's stderr it keeps while launching would let a command write past its
# log, and let a process it leaves behind hold the caller's stderr open.
bash "$RUN" "echo leaked >&3 || true" 2>"$OWN_TMP/e" >/dev/null; rc=$?; err=$(quiet <"$OWN_TMP/e")
check "a command writing to fd 3 reaches no caller's stream" '[ $rc = 0 ] && [ -z "$err" ]'
out=$(bash "$RUN" "echo to-its-stderr >&2; exit 1" 2>"$TMP_ERR"); rc=$?
quiet <"$TMP_ERR" >"$TMP_ERR.q"; mv "$TMP_ERR.q" "$TMP_ERR"
check "…while its own stderr still goes to its log, shown on a failure, never the caller's stderr (must remain allowed)" \
    '[ $rc = 1 ] && grep -q "^    | to-its-stderr$" <<<"$out" && [ ! -s "$TMP_ERR" ]'
# Many quick runs at once print nothing but their ok line either: bash's own
# job-control and trap warnings reached the caller's stderr under load. The
# progress loop is forked and stopped at once, and never due to print. This
# only catches the race when the host is contended, never wrongly fails.
contend=$(mktemp -d)
for k in 1 2 3 4 5 6 7 8; do
    ( for _ in $(seq 1 25); do
          RUN_PARALLEL_PROGRESS=3600 bash "$RUN" "echo quick" >"$contend/o.$k" 2>&1; r=$?; o=$(quiet <"$contend/o.$k")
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

# An interrupt that lands before the first launch finds no pid: the handler expands an empty array under
# set -u, an error on bash < 4.4 (macOS /bin/bash 3.2) instead of exit 130. The real handler's text is run on its
# own, since no signal can be timed to arrive before the first launch without a sleep.
handler=$(sed -n '/^interrupt()/,/^}/p' "$RUN")
bare='"${pids[@]}"'; guarded='+"${pids[@]}"'
unguarded=${handler//"$guarded"/}
check "the interrupt handler has no bare \"\${pids[@]}\" expansion, whatever the bash (guarded as count_running is)" \
    '[ -n "$handler" ] && [[ $unguarded != *"$bare"* ]]'
pre_launch_interrupt() {  # <bash> <pids initialisation>
    "$1" -c 'set -u; '"$2"'; logs=/nonexistent; ppid_=; stop_progress() { :; }; '"$handler"'; interrupt' >/dev/null 2>&1
}
if /bin/bash -c '[ "${BASH_VERSINFO[0]}" -lt 4 ] || { [ "${BASH_VERSINFO[0]}" = 4 ] && [ "${BASH_VERSINFO[1]}" -lt 4 ]; }'; then
    pre_launch_interrupt /bin/bash 'pids=()'; rc=$?
    check "an interrupt before the first launch exits 130 on /bin/bash" '[ $rc = 130 ]'
    pre_launch_interrupt /bin/bash 'pids=(999999)'; rc=$?
    check "…and with a launched pid it still exits 130 (must remain allowed)" '[ $rc = 130 ]'
else
    echo "  skip pre-launch interrupt on /bin/bash: it is bash 4.4 or newer, where an empty array expands under set -u"
fi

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
check "RUN_PARALLEL_PROGRESS=0 prints no progress line (must remain allowed)" '[ $rc = 0 ] && [ -z "$(quiet <"$errf")" ]'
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

# The progress loop's sleep holds none of the caller's descriptors: a sleep that kept
# fd 3 (the caller's stderr) would hold `$(run-parallel … 2>&1)` open a second past the
# exit. A stub sleep on PATH records whether fd 3 is open in it, and returns at once, so
# no clock is involved; the command waits (forking, so the loop gets to run) for that record.
t=$(mktemp -d); mkdir "$t/bin"
printf '#!/bin/bash\nif { : >&3; } 2>/dev/null; then echo open; else echo closed; fi >> "%s/seen"\nexit 0\n' "$t" > "$t/bin/sleep"
chmod +x "$t/bin/sleep"
PATH="$t/bin:$PATH" RUN_PARALLEL_PROGRESS=1 bash "$RUN" "for _ in \$(seq 1 20000); do /bin/test -e '$t/seen' && break; done" >/dev/null 2>&1
check "the progress loop's sleep runs with the caller's stderr closed" '[ -s "$t/seen" ] && ! grep -q open "$t/seen" && grep -q closed "$t/seen"'
rm -rf "$t"

# The opening line: commands, cpus (a number or ?), the cap.
err=$(bash "$RUN" "true" "true" 2>&1 >/dev/null)
check "stderr opens with the command count, the cpus and cap none" 'grep -Eq "^run-parallel: 2 commands, ([0-9]+|\?) cpu\(s\), cap none$" <<<"$err"'
err=$(RUN_PARALLEL_JOBS=3 bash "$RUN" "true" 2>&1 >/dev/null)
check "…and the cap when one is set" 'grep -Eq "cpu\(s\), cap 3$" <<<"$err"'

# The cap. Each command takes a slot file, records how many slots are taken
# (the concurrency it saw), holds until a counted barrier of its own wave
# opens, and frees the slot: no clock decides anything. With N=2 and five
# commands the peak is exactly 2: the third cannot start before one ends.
capped() {  # capped <jobs> <n>: peak concurrency over <n> commands, in $peak; rc, out set
    local jobs=$1 n=$2 d k cmds=()
    d=$(mktemp -d)
    for k in $(seq 1 "$n"); do
        cmds+=("touch '$d/slot.$k'; ls '$d' | grep -c '^slot\.' >> '$d/seen'; for _ in \$(seq 1 200); do [ -e '$d/go' ] && break; sleep 0.05; done; echo \$k >> '$d/ran'; rm '$d/slot.$k'")
    done
    ( for _ in $(seq 1 400); do [ "$(ls "$d" | grep -c '^slot\.')" -ge "$jobs" ] && break; sleep 0.05; done; touch "$d/go" ) &
    out=$(RUN_PARALLEL_JOBS=$jobs bash "$RUN" "${cmds[@]}" 2>&1); rc=$?
    wait
    peak=$(sort -n "$d/seen" | tail -1); ran=$(wc -l < "$d/ran" | tr -d ' ')
    rm -rf "$d"
}
capped 2 5
check "RUN_PARALLEL_JOBS=2: never more than 2 at once, and 2 do run together" '[ $rc = 0 ] && [ "$peak" = 2 ]'
check "…and all 5 commands ran, 5 ok lines" '[ "$ran" = 5 ] && [ "$(grep -c "^  ok " <<<"$out")" = 5 ]'
capped 1 3
check "RUN_PARALLEL_JOBS=1 runs one at a time" '[ $rc = 0 ] && [ "$peak" = 1 ] && [ "$ran" = 3 ]'
bar=$(mktemp -d)
barrier="touch '$bar'/\$\$; for _ in \$(seq 1 600); do [ \$(ls '$bar' | wc -l) -ge 4 ] && exit 0; sleep 0.1; done; exit 1"
for bad in "" 0 abc -2 1.5; do
    rm -f "$bar"/*
    RUN_PARALLEL_JOBS=$bad bash "$RUN" "$barrier" "$barrier" "$barrier" "$barrier" >/dev/null 2>&1; rc=$?
    check "RUN_PARALLEL_JOBS='$bad' is no cap: all 4 start at once (must remain allowed)" '[ $rc = 0 ]'
done
rm -rf "$bar"
out=$(RUN_PARALLEL_JOBS=2 bash "$RUN" "true" "echo capped-log; exit 6" "true" "true" 2>&1); rc=$?
check "a failing command under a cap: exit 1, its status and its log" '[ $rc = 1 ] && grep -q "FAIL .*(exit 6)$" <<<"$out" && grep -qF "| capped-log" <<<"$out" && [ "$(grep -c "^  ok " <<<"$out")" = 3 ]'
# Results stay in the order given, whatever the order they finished in.
out=$(RUN_PARALLEL_JOBS=2 bash "$RUN" "echo a" "echo b" "echo c" 2>/dev/null)
check "ok lines keep the order the commands were given" '[ "$(sed "s/.*  //" <<<"$out" | tr "\n" " ")" = "echo a echo b echo c " ]'

# An interrupt under a cap kills the running commands and starts no queued one.
tmp=$(mktemp -d)
RUN_PARALLEL_JOBS=1 bash "$RUN" "touch '$tmp/a'; sleep 3; touch '$tmp/late'" "touch '$tmp/queued'" >/dev/null 2>&1 &
runner=$!
for _ in $(seq 1 600); do [ -e "$tmp/a" ] && break; sleep 0.1; done
kill -TERM "$runner"; wait "$runner"; rc=$?
sleep 4
check "an interrupt under a cap exits 130, stops the running command and starts no queued one" '[ $rc = 130 ] && [ ! -e "$tmp/late" ] && [ ! -e "$tmp/queued" ]'
rm -rf "$tmp"

# Ctrl-C from a terminal: the INT reaches the trap even while a capped run waits in its
# foreground poll, at cap 1 (saturated), cap 2 and none. Run under a real pty, the runner
# a session leader, ^C typed once the first command has started. The child resets INT and
# QUIT to default first: a parent started in the background by a non-interactive shell
# (Maestro's gate VM, no controlling tty) hands them down ignored, and bash cannot trap an
# inherited-ignored INT, so the check would depend on how the suite was launched.
# When no pty can be allocated (RUN_PARALLEL_TEST_NO_PTY=1 forces that) the check is a visible skip.
pty_problem() {
    python3 -I -c '
import os, pty, sys
if os.environ.get("RUN_PARALLEL_TEST_NO_PTY"):
    sys.exit("forced by RUN_PARALLEL_TEST_NO_PTY")
pty.openpty()' 2>&1 | tail -n 1
    return "${PIPESTATUS[0]}"
}
if ! command -v python3 >/dev/null 2>&1; then
    echo "  skip ^C on a pty: no python3"
elif why=$(pty_problem); then
    for jobs in 1 2 ""; do
        tmp=$(mktemp -d)
        rc=$(python3 -I - "$RUN" "$tmp" "$jobs" <<'PY'
import os, pty, signal, sys, time
run, tmp, jobs = sys.argv[1:4]
env = dict(os.environ)
env["RUN_PARALLEL_JOBS"] = jobs
cmds = ["touch %s/a; sleep 30; touch %s/late" % (tmp, tmp), "touch %s/b; sleep 30; touch %s/late" % (tmp, tmp)] if jobs != "1" else \
       ["touch %s/a; sleep 30; touch %s/late" % (tmp, tmp), "touch %s/queued" % tmp]
pid, fd = pty.fork()
if pid == 0:
    signal.signal(signal.SIGINT, signal.SIG_DFL)
    signal.signal(signal.SIGQUIT, signal.SIG_DFL)
    os.execvpe("bash", ["bash", run] + cmds, env)
for _ in range(600):
    if os.path.exists(tmp + "/a") and (jobs == "1" or os.path.exists(tmp + "/b")):
        break
    time.sleep(0.1)
time.sleep(0.5)
os.write(fd, b"\x03")
status = None
for _ in range(100):
    try:
        done, st = os.waitpid(pid, os.WNOHANG)
    except ChildProcessError:
        break
    if done:
        status = os.waitstatus_to_exitcode(st) if hasattr(os, "waitstatus_to_exitcode") else (st >> 8)
        break
    try:
        os.read(fd, 4096)
    except OSError:
        pass
    time.sleep(0.1)
if status is None:
    os.kill(pid, 9)
print(status)
PY
)
        check "^C on a pty (cap '${jobs:-none}') exits 130, starts no queued command and runs none to its end" \
            '[ "$rc" = 130 ] && [ ! -e "$tmp/late" ] && [ ! -e "$tmp/queued" ]'
        rm -rf "$tmp"
    done
else
    echo "  skip ^C on a pty: no pty can be allocated here ($why)"
fi
if command -v python3 >/dev/null 2>&1; then
    why=$(RUN_PARALLEL_TEST_NO_PTY=1 pty_problem); rc=$?
    check "the pty probe fails with its reason when no pty can be allocated, and passes when one can" \
        '[ $rc != 0 ] && [ "$why" = "forced by RUN_PARALLEL_TEST_NO_PTY" ] && RUN_PARALLEL_TEST_NO_PTY= pty_problem >/dev/null'
fi

echo "  $passed passed, $failed failed"
[ "$failed" = 0 ]
