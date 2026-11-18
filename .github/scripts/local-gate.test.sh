#!/usr/bin/env bash
# Tests for local-gate: the developer's side of gate.skip_when_attested. Each case
# runs in a scratch git repository holding copies of the real skeleton.mk,
# gate-attest and gate-rules.awk, with a real `make`, a fake `gh` that logs its
# calls, and nothing on the network. Ordering uses FIFOs, never a sleep; every
# blocking step has a bound that fails the case when it hangs.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SCRIPT=$HERE/local-gate
TMP=$(mktemp -d) || exit 1
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0; skipped=0
BOUND_SECONDS=90
# Every git call in this suite: no signing, no hooks, whatever the host configures.
git() { command git -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
exit 0
GH
chmod +x "$TMP/bin/gh"
export FAKE_GH_LOG=$TMP/gh.log
: > "$FAKE_GH_LOG"
export LG_LOG=$TMP/make.log
: > "$LG_LOG"

# <seconds> <argv…> in its own session; a hang kills the group, exits 124.
BOUND='
import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=int(sys.argv[1])))
except subprocess.TimeoutExpired:
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
    print("killed by the watchdog", file=sys.stderr)
    sys.exit(124)
'
# Starts argv as its own session leader under the same pid, after writing that pid.
DETACH='
import os, sys
os.setsid()
with open(sys.argv[1], "w") as f:
    f.write(str(os.getpid()))
os.execvp(sys.argv[2], sys.argv[2:])
'
# A blocking flock taken and dropped: proves the lock is free (or fails after the bound).
LOCK_FREE='
import fcntl, signal, sys
signal.alarm(int(sys.argv[2]))
with open(sys.argv[1], "a") as f:
    fcntl.flock(f, fcntl.LOCK_EX)
'
# Cases pass LGSET="NAME=value" for one extra variable, LGBASH for another bash.
lgenv() {
    env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL -u MAKEOVERRIDES -u PARALLEL \
        -u SKELETON_HARNESS_JOB -u GITHUB_ACTIONS ${LGSET:+"$LGSET"} PATH="$TMP/bin:$PATH" "$@"
}
# lg <dir> <args…>: local-gate in <dir>; sets out (stdout and stderr) and rc.
lg() {
    local dir=$1; shift
    out=$(cd "$dir" && python3 -c "$BOUND" "$BOUND_SECONDS" env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL \
        -u MAKEOVERRIDES -u PARALLEL -u SKELETON_HARNESS_JOB -u GITHUB_ACTIONS ${LGSET:+"$LGSET"} \
        PATH="$TMP/bin:$PATH" "${LGBASH:-bash}" "$SCRIPT" "$@" 2>&1)
    rc=$?
}
log_lines() { wc -l < "$LG_LOG" | tr -d ' '; }
lock_free() { python3 -c "$LOCK_FREE" "$1/skeleton-local-gate.lock" 60; }
common_dir() { git -C "$1" rev-parse --path-format=absolute --git-common-dir; }
head_of() { git -C "$1" rev-parse HEAD; }
tree_of() { git -C "$1" rev-parse 'HEAD^{tree}'; }
save() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }

DEFAULT_PROJECT='{"gate": {"skip_draft_gate": true, "skip_when_attested": true}}'
# fixture <name> [project.json text]: a committed repository, switch on.
fixture() {
    local d=$TMP/$1
    git init -q "$d" && git -C "$d" config user.email t@t && git -C "$d" config user.name t || return 1
    mkdir -p "$d/.github/scripts" "$d/.skeleton"
    cp "$ROOT/skeleton.mk" "$d/skeleton.mk"
    printf '#!/bin/sh\nexit 0\n' > "$d/.github/scripts/harness-linux"  # the guard suites are not this suite's business
    cp "$ROOT/.github/scripts/gate-attest" "$ROOT/.github/scripts/gate-rules.awk" "$d/.github/scripts/"
    printf '%s\n' "${2:-$DEFAULT_PROJECT}" > "$d/.skeleton/project.json"
    printf 'a\n' > "$d/tracked.txt"
    makefile "$d" 'PARALLEL = ok harness-linux'
    save "$d" base
}
# makefile <dir> <PARALLEL line>: the fixture's Makefile, uncommitted.
makefile() {
    {
        printf 'include skeleton.mk\n%s\n.PHONY: ok ph\n' "$2"
        printf 'ok:\n'
        printf '\t@echo "$$LG_FIXTURE" >> "$$LG_LOG"\n'
        printf '\t@case "$$LG_FIXTURE" in \\\n'
        printf '\t  pass) ;; \\\n'
        printf '\t  fail) exit 1 ;; \\\n'
        printf '\t  edit) echo x >> tracked.txt ;; \\\n'
        printf '\t  commit) git -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m moved ;; \\\n'
        printf '\t  block) echo > "$$LG_READY"; read x < "$$LG_GO" ;; \\\n'
        printf '\t  child) ( exec bash "$$LG_CHILD" ) </dev/null >/dev/null 2>&1 & echo > "$$LG_READY" ;; \\\n'
        printf '\tesac\n'
        printf 'ph:\n\t$(call todo,fill me)\n'
    } > "$1/Makefile"
}
# The surviving child: holds fd 9 until released. GNU make 3.81 under -j waits for any
# process still holding its jobserver pipe, so the child lets those descriptors go
# (the lock is the only thing it must keep); make 4.4 has no such descriptors.
cat > "$TMP/child.sh" <<'CHILD'
jf=${MAKEFLAGS#*--jobserver-fds=}; jf=${jf%% *}
case $jf in [0-9]*,[0-9]*) eval "exec ${jf%,*}>&- ${jf#*,}>&-" ;; esac
read go < "$LG_GO"
exec 9>&-
echo done > "$LG_DONE"
CHILD
export LG_CHILD=$TMP/child.sh
# fifos: open the three FIFOs read-write on fds 6 (done), 7 (ready) and 8 (go), so a writer never blocks.
open_fifos() {
    rm -f "$TMP/ready" "$TMP/go" "$TMP/done" "$TMP/alldone"
    mkfifo "$TMP/ready" "$TMP/go" "$TMP/done" "$TMP/alldone"
    exec 7<>"$TMP/ready" 8<>"$TMP/go" 6<>"$TMP/alldone"
    export LG_READY=$TMP/ready LG_GO=$TMP/go LG_DONE=$TMP/done
    exec 5<>"$TMP/done"
}
close_fifos() { exec 5>&- 6>&- 7>&- 8>&-; }
wait_ready() { read -r -t 60 -u 7 _x; }
wait_done() { read -r -t 60 -u 5 _x; }
wait_alldone() { read -r -t 60 -u 6 _x; }
release() { echo go >&8; }
# bg <dir> <name> <args…>: local-gate as its own session in the background; <name>.pid, .out, .rc.
bg() {
    local dir=$1 name=$2; shift 2
    (
        cd "$dir" && lgenv python3 -c "$DETACH" "$TMP/$name.pid" "${LGBASH:-bash}" "$SCRIPT" "$@" > "$TMP/$name.out" 2>&1
        echo $? > "$TMP/$name.rc"
        echo > "$TMP/alldone"
    ) &
}
# Wait until <name>.pid exists: the detach step has run (a FIFO-free bound: the pid file is written first).
pid_of() { cat "$TMP/$1.pid"; }

NOREPO=$TMP/norepo; mkdir -p "$NOREPO"

echo "check"
fixture c || exit 1
C=$TMP/c
lg "$C" check
check "clean committed tree, switch true, no record: exit 0 run:" '[ "$rc" = 0 ] && grep -q "^run: HEAD " <<<"$out"'
check "the run line carries 12 characters of HEAD and of the tree" \
    'grep -qF "HEAD $(head_of "$C" | cut -c1-12), tree $(tree_of "$C" | cut -c1-12), no record yet" <<<"$out"'
check "check prints exactly one line" '[ "$(wc -l <<<"$out" | tr -d " ")" = 1 ]'

fixture sw0 '{"gate": {"skip_draft_gate": true}}'
lg "$TMP/sw0" check
check "switch absent: exit 1 naming skip_when_attested" '[ "$rc" = 1 ] && grep -q "^skip: gate.skip_when_attested is not true" <<<"$out"'
fixture sw1 '{"gate": {"skip_draft_gate": true, "skip_when_attested": false}}'
lg "$TMP/sw1" check
check "switch false: exit 1" '[ "$rc" = 1 ] && grep -q "skip_when_attested" <<<"$out"'
fixture sw2 '{"gate": {"skip_draft_gate": true, "skip_when_attested": "true"}}'
lg "$TMP/sw2" check
check "switch the string \"true\": exit 1" '[ "$rc" = 1 ]'
fixture sw3 '{"gate": {"skip_draft_gate": true, "skip_when_attested": true}}'
lg "$TMP/sw3" check
check "switch true: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'
fixture sw4 '{"gate": {"skip_make_all_job": true}}'
lg "$TMP/sw4" check
check "skip_make_all_job true with the switch off: run, CI has no make all job" '[ "$rc" = 0 ] && grep -q "^run: " <<<"$out"'
fixture sw6 '{"gate": {"skip_draft_gate": true, "skip_when_attested": true, "skip_make_all_job": true}}'
makefile "$TMP/sw6" 'PARALLEL = ok'; save "$TMP/sw6" noharness
lg "$TMP/sw6" check
check "attested, skip_make_all_job true, no harness in PARALLEL: exit 2, make all would run nowhere" \
    '[ "$rc" = 2 ] && grep -q "^cannot tell: CI has no make all job here and the gate runs no guard suite" <<<"$out"'
LG_FIXTURE=pass lg "$TMP/sw6" run
check "the same project: run stops at exit 2 and runs nothing" '[ "$rc" = 2 ] && [ ! -s "$LG_LOG" ]'
fixture sw7 '{"gate": {"skip_make_all_job": true}}'
makefile "$TMP/sw7" 'PARALLEL = ok'; save "$TMP/sw7" noharness
lg "$TMP/sw7" check
check "skip_make_all_job true, not attested, no harness: run (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^run: " <<<"$out"'
fixture sw8 '{"gate": {"skip_draft_gate": true, "skip_when_attested": true, "skip_make_all_job": true}}'
lg "$TMP/sw8" check
check "attested, skip_make_all_job true, harness-linux in PARALLEL: run (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^run: " <<<"$out"'
fixture sw5 '{"gate": "yes"}'
lg "$TMP/sw5" check
check "gate present and not an object: exit 2" '[ "$rc" = 2 ] && grep -q "^cannot tell: .skeleton/project.json" <<<"$out"'

mv "$C/.skeleton/project.json" "$TMP/project.json.moved"
lg "$C" check
check "project.json missing: exit 2" '[ "$rc" = 2 ] && grep -q "^cannot tell: .skeleton/project.json" <<<"$out"'
printf '{not json' > "$C/.skeleton/project.json"
lg "$C" check
check "project.json not JSON: exit 2" '[ "$rc" = 2 ]'
printf '[1]\n' > "$C/.skeleton/project.json"
lg "$C" check
check "project.json not an object: exit 2" '[ "$rc" = 2 ]'
cp "$TMP/project.json.moved" "$C/.skeleton/project.json"
lg "$C" check
check "project.json restored: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

echo x >> "$C/tracked.txt"
lg "$C" check
check "tracked.txt edited and not committed: exit 1 commit and push first" '[ "$rc" = 1 ] && grep -q "commit and push first" <<<"$out"'
save "$C" edit
lg "$C" check
check "the edit committed: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

echo n > "$C/untracked.txt"
lg "$C" check
check "an untracked file: exit 1" '[ "$rc" = 1 ] && grep -q "commit and push first" <<<"$out"'
echo untracked.txt > "$C/.gitignore"; save "$C" ignore
lg "$C" check
check "the same file listed in .gitignore: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

CD=$(common_dir "$C"); mkdir -p "$CD/skeleton-gate-attest"
printf 'tree=x\n' > "$CD/skeleton-gate-attest/$(printf 'f%.0s' $(seq 1 40))"
lg "$C" check
check "a record for another tree only: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'
printf 'tree=x\n' > "$CD/skeleton-gate-attest/$(tree_of "$C")"
lg "$C" check
check "a record at the tree: exit 1 already passed" '[ "$rc" = 1 ] && grep -q "make all already passed on this tree" <<<"$out"'
rm -f "$CD/skeleton-gate-attest/$(tree_of "$C")"

LGSET=GITHUB_ACTIONS=true lg "$C" check
check "GITHUB_ACTIONS=true: exit 1" '[ "$rc" = 1 ] && grep -q "running in GitHub Actions" <<<"$out"'
lg "$C" check
check "GITHUB_ACTIONS unset: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

lg "$NOREPO" check
check "outside any repository: exit 2" '[ "$rc" = 2 ] && grep -q "not in a git worktree" <<<"$out"'

git -C "$C" update-index --assume-unchanged tracked.txt
lg "$C" check
check "assume-unchanged entry: exit 2, gate-attest tree refuses" '[ "$rc" = 2 ] && grep -q "^cannot tell: gate-attest:" <<<"$out"'
git -C "$C" update-index --no-assume-unchanged tracked.txt
lg "$C" check
check "assume-unchanged cleared: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

git init -q "$TMP/empty"
lg "$TMP/empty" check
check "a repository with no commit: exit 2" '[ "$rc" = 2 ]'

lg "$C"
check "no subcommand: exit 2 with usage on stderr" '[ "$rc" = 2 ] && grep -q "usage" <<<"$out"'
lg "$C" frobnicate
check "an unknown subcommand: exit 2 with usage" '[ "$rc" = 2 ] && grep -q "usage" <<<"$out"'

fixture ph
makefile "$TMP/ph" 'PARALLEL = ok ph harness-linux'; save "$TMP/ph" ph
lg "$TMP/ph" check
check "an unfilled gate target: exit 2 with its reason" '[ "$rc" = 2 ] && grep -q "^cannot tell: .*placeholders" <<<"$out"'
fixture nh
makefile "$TMP/nh" 'PARALLEL = ok'; save "$TMP/nh" noharness
lg "$TMP/nh" check
check "PARALLEL with neither harness nor harness-linux: exit 1 naming the harness" '[ "$rc" = 1 ] && grep -q "^skip: .*harness" <<<"$out"'
makefile "$TMP/nh" 'PARALLEL = ok harness-linux'; save "$TMP/nh" hl
lg "$TMP/nh" check
check "PARALLEL with harness-linux: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'
fixture nm
git -C "$TMP/nm" rm -q Makefile skeleton.mk; git -C "$TMP/nm" commit -q -m nomake
lg "$TMP/nm" check
check "no Makefile: exit 2" '[ "$rc" = 2 ]'

echo "run, recording"
fixture r || exit 1
R=$TMP/r
: > "$LG_LOG"
LG_FIXTURE=pass lg "$R" run
check "pass: exit 0" '[ "$rc" = 0 ]'
RCD=$(common_dir "$R")
check "pass: the record exists with head= equal to HEAD" '[ -f "$RCD/skeleton-gate-attest/$(tree_of "$R")" ] && grep -qx "head=$(head_of "$R")" "$RCD/skeleton-gate-attest/$(tree_of "$R")"'
check "pass: output carries the full-sha line" 'grep -qxF "local-gate: make all passed and recorded tree $(tree_of "$R") for HEAD $(head_of "$R")" <<<"$out"'
check "pass: output names gate-attest post and the land step" 'grep -q "bash .github/scripts/gate-attest post $(head_of "$R")" <<<"$out" && grep -q "§ Ready for review" <<<"$out"'
check "pass: the gh log is empty, it never posts" '[ ! -s "$FAKE_GH_LOG" ]'
check "pass: make all ran once" '[ "$(log_lines)" = 1 ]'
LG_FIXTURE=pass lg "$R" run
check "a second run on the same tree: exit 1 already passed" '[ "$rc" = 1 ] && grep -q "already passed" <<<"$out"'
check "…and make all did not run again" '[ "$(log_lines)" = 1 ]'
echo more >> "$R/tracked.txt"; save "$R" edit1
LG_FIXTURE=pass lg "$R" run
check "after a committed edit: exit 0 (must remain allowed)" '[ "$rc" = 0 ] && [ "$(log_lines)" = 2 ]'

fixture e || exit 1; E=$TMP/e
LG_FIXTURE=edit lg "$E" run
check "edit: exit 4 and no record" '[ "$rc" = 4 ] && [ -z "$(ls "$(common_dir "$E")/skeleton-gate-attest" 2>/dev/null)" ] && grep -q "recorded nothing" <<<"$out"'
save "$E" edited
fixture hm || exit 1; HM=$TMP/hm
LG_FIXTURE=commit lg "$HM" run
check "make all moves HEAD without changing the tree: exit 4 although the tree is recorded" \
    '[ "$rc" = 4 ] && [ -n "$(ls "$(common_dir "$HM")/skeleton-gate-attest" 2>/dev/null)" ] && grep -q "recorded nothing" <<<"$out"'
LG_FIXTURE=pass lg "$E" run
check "pass on the edited tree: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

fixture f || exit 1; F=$TMP/f
LG_FIXTURE=fail lg "$F" run
check "fail: exit 3 and no record" '[ "$rc" = 3 ] && [ -z "$(ls "$(common_dir "$F")/skeleton-gate-attest" 2>/dev/null)" ] && grep -q "make all failed (exit " <<<"$out"'
LG_FIXTURE=pass lg "$F" run
check "a retry with pass: exit 0, a failed run can be run again" '[ "$rc" = 0 ]'

fixture i || exit 1; I=$TMP/i
LGSET=MAKEFLAGS=i LG_FIXTURE=fail lg "$I" run
check "MAKEFLAGS=i with fail: make exits 0, records nothing, exit 4" '[ "$rc" = 4 ] && [ -z "$(ls "$(common_dir "$I")/skeleton-gate-attest" 2>/dev/null)" ]'
LG_FIXTURE=fail lg "$I" run
check "without MAKEFLAGS: exit 3 (must remain allowed)" '[ "$rc" = 3 ]'

fixture off || exit 1; OFF=$TMP/off
: > "$LG_LOG"
printf '{"gate": {"skip_draft_gate": true}}\n' > "$OFF/.skeleton/project.json"; save "$OFF" off
LG_FIXTURE=pass lg "$OFF" run
check "the switch turned off and committed: exit 1, make all never ran" '[ "$rc" = 1 ] && [ "$(log_lines)" = 0 ]'

echo "run, lock"
fixture l || exit 1; L=$TMP/l; LCD=$(common_dir "$L")
: > "$LG_LOG"
open_fifos
LG_FIXTURE=block bg "$L" a run
wait_ready
LG_FIXTURE=pass lg "$L" run
check "contention: B exits 1 naming the lock path" '[ "$rc" = 1 ] && grep -qF "$LCD/skeleton-local-gate.lock" <<<"$out"'
check "contention: only A's make all ran" '[ "$(log_lines)" = 1 ]'
git -C "$L" worktree add -q -b other "$TMP/lw" >/dev/null 2>&1
LG_FIXTURE=pass lg "$TMP/lw" run
check "a linked worktree of the clone shares the lock: exit 1" '[ "$rc" = 1 ] && grep -qF "$LCD/skeleton-local-gate.lock" <<<"$out"'
git clone -q "$L" "$TMP/lclone" && git -C "$TMP/lclone" config user.email t@t && git -C "$TMP/lclone" config user.name t
LG_FIXTURE=pass lg "$TMP/lclone" run
check "a separate clone is not covered, by design: exit 0" '[ "$rc" = 0 ]'
release; wait_alldone
check "releasing A through the FIFO: A exits 0" '[ "$(cat "$TMP/a.rc")" = 0 ]'
close_fifos

# The wrapper killed alone: make still holds fd 9.
fixture w || exit 1; W=$TMP/w; WCD=$(common_dir "$W")
open_fifos
LG_FIXTURE=block bg "$W" wa run
wait_ready
kill -9 "$(pid_of wa)"; wait_alldone
LG_FIXTURE=pass lg "$W" run
check "the wrapper SIGKILLed alone, make still blocked: run B is 1" '[ "$rc" = 1 ] && grep -q "skeleton-local-gate.lock" <<<"$out"'
release
check "make released: the blocking flock returns" 'lock_free "$WCD"'
echo y >> "$W/tracked.txt"; save "$W" edit2
LG_FIXTURE=pass lg "$W" run
check "then a committed edit and run C: exit 0" '[ "$rc" = 0 ]'
close_fifos

# The whole process group killed: the kernel drops the lock.
fixture g || exit 1; G=$TMP/g; GCD=$(common_dir "$G")
open_fifos
LG_FIXTURE=block bg "$G" ga run
wait_ready
before=$(python3 -c 'import os,sys; s=os.stat(sys.argv[1]); print(s.st_ino, s.st_size)' "$GCD/skeleton-local-gate.lock")
kill -9 -- "-$(pid_of ga)"; wait_alldone
check "the process group SIGKILLed: the blocking flock returns" 'lock_free "$GCD"'
LG_FIXTURE=pass lg "$G" run
check "run C on the same tree: exit 0" '[ "$rc" = 0 ]'
after=$(python3 -c 'import os,sys; s=os.stat(sys.argv[1]); print(s.st_ino, s.st_size)' "$GCD/skeleton-local-gate.lock")
check "the lock file still exists, same inode, size 0" '[ "$before" = "$after" ] && [ "${after#* }" = 0 ]'
close_fifos

# A child of make that outlives it keeps the lock.
fixture k || exit 1; K=$TMP/k; KCD=$(common_dir "$K")
open_fifos
LG_FIXTURE=child lg "$K" run
check "surviving child: run A exits 0" '[ "$rc" = 0 ]'
echo z >> "$K/tracked.txt"; save "$K" edit3
LG_FIXTURE=pass lg "$K" run
check "the child holds the lock: run B is 1" '[ "$rc" = 1 ] && grep -q "skeleton-local-gate.lock" <<<"$out"'
release; wait_done
LG_FIXTURE=pass lg "$K" run
check "child released: run C exits 0" '[ "$rc" = 0 ]'
close_fifos

fixture d || exit 1; D=$TMP/d; DCD=$(common_dir "$D")
mkdir "$DCD/skeleton-local-gate.lock"
LG_FIXTURE=pass lg "$D" run
check "the lock path is a directory: exit 2" '[ "$rc" = 2 ] && grep -q "^cannot tell: cannot open the lock" <<<"$out"'
rmdir "$DCD/skeleton-local-gate.lock"
LG_FIXTURE=pass lg "$D" run
check "directory removed: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

echo "bash 3.2"
if /bin/bash --version 2>/dev/null | head -1 | grep -q 'version 3\.2'; then
    fixture b || exit 1; B=$TMP/b; BCD=$(common_dir "$B")
    LGBASH=/bin/bash LG_FIXTURE=pass lg "$B" run
    check "bash 3.2: pass exits 0 and records" '[ "$rc" = 0 ] && [ -f "$BCD/skeleton-gate-attest/$(tree_of "$B")" ]'
    echo q >> "$B/tracked.txt"; save "$B" edit4
    open_fifos
    LGBASH=/bin/bash LG_FIXTURE=block bg "$B" ba run
    wait_ready
    LGBASH=/bin/bash LG_FIXTURE=pass lg "$B" run
    check "bash 3.2: contention exits 1" '[ "$rc" = 1 ] && grep -q "skeleton-local-gate.lock" <<<"$out"'
    release; wait_alldone
    check "bash 3.2: A exits 0 once released" '[ "$(cat "$TMP/ba.rc")" = 0 ]'
    close_fifos
else
    echo "  skip bash 3.2 cases: /bin/bash is not 3.2"; skipped=$((skipped + 1))
fi

echo "local-gate: $passed passed, $failed failed$([ "$skipped" = 0 ] || echo ", $skipped skipped")"
[ "$failed" = 0 ]
