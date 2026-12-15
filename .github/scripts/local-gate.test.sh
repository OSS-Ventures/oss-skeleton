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
# A real ~/.gitconfig never reaches a case: every git call reads this file instead
# (GIT_CONFIG_GLOBAL needs git 2.32 or later), empty unless a case writes it.
export GIT_CONFIG_GLOBAL=$TMP/gitconfig
: > "$GIT_CONFIG_GLOBAL"
GIT_VERSION=$(command git version | sed 's/[^0-9]*\([0-9]*\)\.\([0-9]*\).*/\1 \2/')
set -- $GIT_VERSION
if [ "$1" -lt 2 ] || { [ "$1" = 2 ] && [ "$2" -lt 32 ]; }; then
    echo "local-gate.test.sh needs git 2.32 or later (GIT_CONFIG_GLOBAL), found $(command git version)"; exit 1
fi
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
        -u SKELETON_HARNESS_JOB -u GITHUB_ACTIONS ${LGSET:+"$LGSET"} GIT_CONFIG_GLOBAL="$TMP/gitconfig" \
        PATH="$TMP/bin:$PATH" "$@"
}
# lg <dir> <args…>: local-gate in <dir>; sets out (stdout and stderr) and rc.
lg() {
    local dir=$1; shift
    out=$(cd "$dir" && python3 -c "$BOUND" "$BOUND_SECONDS" env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL \
        -u MAKEOVERRIDES -u PARALLEL -u SKELETON_HARNESS_JOB -u GITHUB_ACTIONS ${LGSET:+"$LGSET"} \
        GIT_CONFIG_GLOBAL="$TMP/gitconfig" PATH="$TMP/bin:$PATH" "${LGBASH:-bash}" "$SCRIPT" "$@" 2>&1)
    rc=$?
}
log_lines() { wc -l < "$LG_LOG" | tr -d ' '; }
lock_free() { python3 -c "$LOCK_FREE" "$1/skeleton-local-gate.lock" 60; }
# set_slots <value>: the machine's global key; no_slots clears it.
set_slots() { git config --file "$TMP/gitconfig" skeleton.localGateSlots "$1"; }
no_slots() { : > "$TMP/gitconfig"; }
# wt <repo> <name>: a linked worktree at $TMP/<name> with a committed file of its own,
# so no two worktrees share a tree (a recorded tree makes the next run say already passed).
wt() {
    git -C "$1" worktree add -q -b "$2" "$TMP/$2" >/dev/null 2>&1 || return 1
    echo "$2" > "$TMP/$2/own.txt" && save "$TMP/$2" "own $2"
}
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
# The surviving child: holds fds 8 (the worktree lock) and 9 (the slot) until released.
# GNU make 3.81 under -j waits for any process still holding its jobserver pipe, so the
# child lets those descriptors go (the locks are the only thing it must keep); make 4.4
# has no such descriptors.
cat > "$TMP/child.sh" <<'CHILD'
jf=${MAKEFLAGS#*--jobserver-fds=}; jf=${jf%% *}
case $jf in [0-9]*,[0-9]*) eval "exec ${jf%,*}>&- ${jf#*,}>&-" ;; esac
read go < "$LG_GO"
exec 8>&- 9>&-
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
# A Makefile that prints while it parses must not put words in PARALLEL (skeleton.mk: a file, never stdout).
makefile "$TMP/nh" 'PARALLEL = ok'$'\n''$(info Skipping harness for this project)'; save "$TMP/nh" noisy
lg "$TMP/nh" check
check "a Makefile printing 'harness' while parsing, PARALLEL = ok: still exit 1 naming the harness" '[ "$rc" = 1 ] && grep -q "^skip: .*harness" <<<"$out"'
makefile "$TMP/nh" 'PARALLEL = ok harness-linux'$'\n''$(info Skipping harness for this project)'; save "$TMP/nh" noisyhl
lg "$TMP/nh" check
check "a Makefile printing while parsing, PARALLEL = ok harness-linux: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'
fixture nm
git -C "$TMP/nm" rm -q Makefile skeleton.mk; git -C "$TMP/nm" commit -q -m nomake
lg "$TMP/nm" check
check "no Makefile: exit 2" '[ "$rc" = 2 ]'

# The exact "next" block local-gate run prints: $1 repo, $2 the introduction after the land pointer.
next_block() { printf '%s\n%s\n%s\n' "next (the land skill, where installed, § Ready for review): $2" "  bash .github/scripts/gate-attest post $(head_of "$1")" "  gh pr ready <n>"; }
STILL_HEAD="is still the pull request's head, then"; NL=$'\n'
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
check "pass: the next block is exact and the closing line follows it" \
    '[[ "$out" == *"$(next_block "$R" "wait for the draft-era runs of $(head_of "$R"), check it $STILL_HEAD")"$NL"A default branch that moves from here is left to CI: never run this again to catch up."* ]]'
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
set_slots 1   # the N=1 lines are today's; the default of 3 is under "run, slots"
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
no_slots

# The wrapper killed alone: make still holds fd 9.
fixture w || exit 1; W=$TMP/w; WCD=$(common_dir "$W"); wt "$W" ww2 || exit 1
open_fifos
LG_FIXTURE=block bg "$W" wa run
wait_ready
kill -9 "$(pid_of wa)"; wait_alldone
LG_FIXTURE=pass lg "$W" run
check "the wrapper SIGKILLed alone, make still blocked: run B is 1 at the worktree lock make inherited" '[ "$rc" = 1 ] && grep -q "skeleton-local-gate.worktree.lock" <<<"$out"'
# The slot side, with one slot and another worktree: make still holds fd 9 too.
set_slots 1
LG_FIXTURE=pass lg "$TMP/ww2" run
check "the wrapper SIGKILLed alone, one slot: a run in another worktree is 1 at the slot make inherited" \
    '[ "$rc" = 1 ] && grep -qF "another local-gate run holds $WCD/skeleton-local-gate.lock" <<<"$out"'
release
check "make released: the blocking flock returns" 'lock_free "$WCD"'
LG_FIXTURE=pass lg "$TMP/ww2" run
check "make released, one slot: the run in the other worktree exits 0 (must remain allowed)" '[ "$rc" = 0 ]'
no_slots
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
fixture k || exit 1; K=$TMP/k; KCD=$(common_dir "$K"); wt "$K" kw2 || exit 1
open_fifos
LG_FIXTURE=child lg "$K" run
check "surviving child: run A exits 0" '[ "$rc" = 0 ]'
echo z >> "$K/tracked.txt"; save "$K" edit3
LG_FIXTURE=pass lg "$K" run
check "the child holds the locks: run B is 1 at the worktree lock" '[ "$rc" = 1 ] && grep -q "skeleton-local-gate.worktree.lock" <<<"$out"'
set_slots 1
LG_FIXTURE=pass lg "$TMP/kw2" run
check "the child holds the slot too: with one slot, a run in another worktree is 1 at the slot" \
    '[ "$rc" = 1 ] && grep -qF "another local-gate run holds $KCD/skeleton-local-gate.lock" <<<"$out"'
release; wait_done
LG_FIXTURE=pass lg "$TMP/kw2" run
check "child released, one slot: the run in the other worktree exits 0 (must remain allowed)" '[ "$rc" = 0 ]'
no_slots
LG_FIXTURE=pass lg "$K" run
check "child released: run C exits 0" '[ "$rc" = 0 ]'
close_fifos

echo "run, slots"
# release_n <n>: let n blocked runs go and wait for each to finish.
release_n() { local i; for i in $(seq 1 "$1"); do release; done; for i in $(seq 1 "$1"); do wait_alldone; done; }

no_slots
fixture s1 || exit 1; S1=$TMP/s1; wt "$S1" s1w2 && wt "$S1" s1w3 && wt "$S1" s1w4 || exit 1
: > "$LG_LOG"; open_fifos
LG_FIXTURE=block bg "$S1" sa run; wait_ready
LG_FIXTURE=block bg "$TMP/s1w2" sb run; wait_ready
LG_FIXTURE=block bg "$TMP/s1w3" sc run; wait_ready
check "unset: three runs in three worktrees all reached make all" '[ "$(log_lines)" = 3 ]'
LG_FIXTURE=pass lg "$TMP/s1w4" run
check "unset: the fourth run exits 1, all 3 slots busy" '[ "$rc" = 1 ] && grep -qF "skip: all 3 local-gate slots of this clone are busy" <<<"$out"'
check "unset: the busy line names the lock glob and the key" 'grep -qF "$(common_dir "$S1")/skeleton-local-gate*.lock, git config --global skeleton.localGateSlots" <<<"$out"'
check "unset: the fourth run did not run make all" '[ "$(log_lines)" = 3 ]'
release_n 3
check "unset: A, B and C exit 0 once released" '[ "$(cat "$TMP/sa.rc")" = 0 ] && [ "$(cat "$TMP/sb.rc")" = 0 ] && [ "$(cat "$TMP/sc.rc")" = 0 ]'
close_fifos

set_slots 2
fixture s2 || exit 1; S2=$TMP/s2; wt "$S2" s2w2 && wt "$S2" s2w3 || exit 1
: > "$LG_LOG"; open_fifos
LG_FIXTURE=block bg "$S2" ta run; wait_ready
LG_FIXTURE=block bg "$TMP/s2w2" tb run; wait_ready
LG_FIXTURE=pass lg "$TMP/s2w3" run
check "global 2: the third run exits 1 naming all 2 local-gate slots" '[ "$rc" = 1 ] && grep -qF "all 2 local-gate slots" <<<"$out"'
check "global 2: the third run did not run make all" '[ "$(log_lines)" = 2 ]'
release_n 2
check "global 2: A and B exit 0 once released" '[ "$(cat "$TMP/ta.rc")" = 0 ] && [ "$(cat "$TMP/tb.rc")" = 0 ]'
close_fifos

fixture s3 || exit 1; S3=$TMP/s3
: > "$LG_LOG"; open_fifos
LG_FIXTURE=block bg "$S3" ua run; wait_ready
LG_FIXTURE=pass lg "$S3" run
check "global 2: a second run on one worktree exits 1 naming the worktree lock" '[ "$rc" = 1 ] && grep -qF "skeleton-local-gate.worktree.lock" <<<"$out" && grep -qF "never two on one worktree" <<<"$out"'
check "global 2: only A's make all ran" '[ "$(log_lines)" = 1 ]'
release_n 1
close_fifos

fixture s4 || exit 1; S4=$TMP/s4; wt "$S4" s4w2 && wt "$S4" s4w3 || exit 1
: > "$LG_LOG"; open_fifos
LG_FIXTURE=block bg "$S4" va run; wait_ready
LG_FIXTURE=block bg "$TMP/s4w2" vb run; wait_ready
kill -9 -- "-$(pid_of va)"; wait_alldone
LG_FIXTURE=pass lg "$TMP/s4w3" run
check "global 2: after A's process group is SIGKILLed, C in worktree 3 exits 0 (A's slot is free)" '[ "$rc" = 0 ]'
LG_FIXTURE=pass lg "$S4" run
check "global 2: a run in worktree 1 exits 0 (its worktree lock was freed too)" '[ "$rc" = 0 ]'
release_n 1
close_fifos

no_slots
fixture sv || exit 1; SV=$TMP/sv
for v in 0 17 abc 2x 01 ""; do
    set_slots "$v"; : > "$LG_LOG"
    LG_FIXTURE=pass lg "$SV" run
    check "value '$v': run exits 2 naming the key, before make all" \
        '[ "$rc" = 2 ] && grep -qF "cannot tell: git config --global skeleton.localGateSlots is '"'"'$v'"'"': a whole number from 1 to 16" <<<"$out" && [ "$(log_lines)" = 0 ]'
    lg "$SV" check
    check "value '$v': check still exits 0 with run:" '[ "$rc" = 0 ] && grep -q "^run: " <<<"$out"'
done
# A global config git cannot read exits 1 like "unset" but prints a warning: refused, never 3 slots.
# (An empty readable config meaning three slots is pinned by the "unset" cases above.)
if [ "$(id -u)" = 0 ]; then
    echo "  skip unreadable global config case: running as root, the file stays readable"; skipped=$((skipped + 1))
else
    : > "$LG_LOG"; chmod 000 "$TMP/gitconfig"
    LG_FIXTURE=pass lg "$SV" run
    chmod 600 "$TMP/gitconfig"
    check "an unreadable global config: run exits 2 naming could not be read, before make all" \
        '[ "$rc" = 2 ] && grep -qF "cannot tell: git config --global skeleton.localGateSlots could not be read: " <<<"$out" && [ "$(log_lines)" = 0 ]'
fi
# No HOME and no GIT_CONFIG_GLOBAL: git exits 128; HOME and XDG_CONFIG_HOME point into the temp dir.
: > "$LG_LOG"
out=$(cd "$SV" && LG_FIXTURE=pass env -u HOME -u GIT_CONFIG_GLOBAL XDG_CONFIG_HOME="$TMP/nohome" GIT_CONFIG_NOSYSTEM=1 \
    PATH="$TMP/bin:$PATH" bash "$SCRIPT" run 2>&1); rc=$?
check "no HOME and no GIT_CONFIG_GLOBAL: run exits 2 naming could not be read, before make all" \
    '[ "$rc" = 2 ] && grep -qF "could not be read: " <<<"$out" && [ "$(log_lines)" = 0 ]'
set_slots 1
LG_FIXTURE=pass lg "$SV" run
check "value 1: run exits 0 (must remain allowed)" '[ "$rc" = 0 ]'
echo sv >> "$SV/tracked.txt"; save "$SV" sv1
set_slots 16
LG_FIXTURE=pass lg "$SV" run
check "value 16: run exits 0 (must remain allowed)" '[ "$rc" = 0 ]'
no_slots

set_slots 1
fixture sl || exit 1; SL=$TMP/sl; wt "$SL" slw2 || exit 1
git -C "$SL" config skeleton.localGateSlots 2
: > "$LG_LOG"; open_fifos
LG_FIXTURE=block bg "$SL" wa run; wait_ready
LG_FIXTURE=pass lg "$TMP/slw2" run
check "global 1 with a clone-local 2: the clone's value is ignored, run in worktree 2 exits 1" '[ "$rc" = 1 ] && grep -qF "another local-gate run holds" <<<"$out"'
release_n 1
close_fifos
no_slots

fixture d || exit 1; D=$TMP/d; DCD=$(common_dir "$D")
mkdir "$DCD/skeleton-local-gate.lock"
LG_FIXTURE=pass lg "$D" run
check "the lock path is a directory: exit 2" '[ "$rc" = 2 ] && grep -q "^cannot tell: cannot open the lock" <<<"$out"'
rmdir "$DCD/skeleton-local-gate.lock"
LG_FIXTURE=pass lg "$D" run
check "directory removed: exit 0 (must remain allowed)" '[ "$rc" = 0 ]'

echo "tags-only mode"
TAGS_KEYS='"workflow": ".github/workflows/ci.yml", "kinds": ["staging"], "required_jobs": ["coverage"]'
TAGS_BLOCK="\"release_tags\": {$TAGS_KEYS, \"skip_default_branch_push\": true, \"skip_pull_requests\": true}"
TAGS_HEAD='"version": 3, "toolchain": {"profiles": {"base": []}}'
TAGS_PROJECT="{$TAGS_HEAD, $TAGS_BLOCK}"
# modefix <name> [project.json text]: a fixture with the renderer the mode asks.
modefix() {
    fixture "$1" "${2:-$TAGS_PROJECT}" || return 1
    cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/$1/.skeleton/" || return 1
    save "$TMP/$1" renderer
}
TOKEN='release_tags.skip_pull_requests'
lastline() { printf '%s\n' "$out" | tail -n 1; }
modefix m || exit 1; M=$TMP/m
lg "$M" check
check "mode, clean, no record: check 0, run: fresh" '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: " <<<"$out"'
check "mode: check prints exactly one line" '[ "$(wc -l <<<"$out" | tr -d " ")" = 1 ]'
check "mode: the gate switches are not read (skip_when_attested absent)" '[ "$rc" = 0 ]'
MCD=$(common_dir "$M"); mkdir -p "$MCD/skeleton-gate-attest"
printf 'tree=x\n' > "$MCD/skeleton-gate-attest/$(tree_of "$M")"
lg "$M" check
check "mode, record at the tree: check 1, recorded, the line ends HEAD <full sha>" \
    '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out" && [ "${out##* }" = "$(head_of "$M")" ] && grep -q " HEAD [0-9a-f]\{40\}$" <<<"$out"'
LG_FIXTURE=pass lg "$M" run
check "mode, run on a recorded tree: 1, recorded, make all never ran" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out"'
rm -f "$MCD/skeleton-gate-attest/$(tree_of "$M")"
echo x >> "$M/tracked.txt"
lg "$M" check
check "mode, tracked file edited: 1, dirty" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN dirty: " <<<"$out"'
git -C "$M" checkout -q tracked.txt
lg "$M" check
check "mode, edit undone: 0 (must remain allowed)" '[ "$rc" = 0 ]'

makefile "$M" 'PARALLEL = ok'; save "$M" noh
lg "$M" check
check "mode, PARALLEL = ok: 2, no-linux-harness" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-linux-harness: " <<<"$out"'
makefile "$M" 'PARALLEL = ok'$'\n''$(info Skipping harness for this project)'; save "$M" noisy
LGSET=HARNESS_LINUX_UNAME=Linux lg "$M" check
check "mode, a Makefile printing 'harness' while parsing, PARALLEL = ok: 2, no-linux-harness" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-linux-harness: " <<<"$out"'
makefile "$M" 'PARALLEL = ok harness-linux'$'\n''$(info Skipping harness for this project)'; save "$M" noisyhl
lg "$M" check
check "mode, a noisy Makefile with harness-linux in PARALLEL: the normal answer, 0 (must remain allowed)" '[ "$rc" = 0 ]'
makefile "$M" 'PARALLEL = ok harness'; save "$M" h
LGSET=HARNESS_LINUX_UNAME=Darwin lg "$M" check
check "mode, ok harness on Darwin: 2, no-linux-harness" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-linux-harness: " <<<"$out"'
LGSET=HARNESS_LINUX_UNAME=Linux lg "$M" check
check "mode, ok harness on Linux: 0 (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: " <<<"$out"'
makefile "$M" 'PARALLEL = ok harness-linux'; save "$M" hl

modefix md || exit 1
printf '#!/bin/sh\necho "no daemon" >&2\nexit 1\n' > "$TMP/md/.github/scripts/harness-linux"; save "$TMP/md" nodocker
lg "$TMP/md" check
check "mode, harness-linux check fails: 2, no-docker" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-docker: " <<<"$out"'
LG_FIXTURE=pass lg "$TMP/md" run
check "mode, no-docker: run exits 2 too and make all never ran" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-docker: " <<<"$out"'

# The real harness-linux, off Linux (HARNESS_LINUX_UNAME=Darwin), with a fake docker first on PATH: Docker when it
# is available, this machine's project check when it is not and the project has no suite of its own, else no-docker.
modefix mn || exit 1
cp "$ROOT/.github/scripts/harness-linux" "$ROOT/.github/scripts/harness-linux.Dockerfile" "$TMP/mn/.github/scripts/"; save "$TMP/mn" realhl
printf '#!/bin/sh\nexit 1\n' > "$TMP/bin/docker"; chmod +x "$TMP/bin/docker"
LGSET=HARNESS_LINUX_UNAME=Darwin lg "$TMP/mn" check
check "mode, off Linux, no Docker, an empty suite list: check 0, run: fresh, not no-docker" '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: " <<<"$out" && ! grep -q "no-docker" <<<"$out"'
makefile "$TMP/mn" 'PARALLEL = ok harness-linux'$'\n''HARNESS_SUITES += "true"'; save "$TMP/mn" suite
LGSET=HARNESS_LINUX_UNAME=Darwin lg "$TMP/mn" check
check "mode, off Linux, no Docker, a suite appended: 2, no-docker (must remain refused)" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-docker: " <<<"$out"'
printf '#!/bin/sh\nexit 0\n' > "$TMP/bin/docker"
LGSET=HARNESS_LINUX_UNAME=Darwin lg "$TMP/mn" check
check "mode, off Linux, Docker up, a suite appended: 0, run: fresh (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: " <<<"$out"'
rm -f "$TMP/bin/docker"

# A record outranks Docker: the tree is already gated, so a stopped daemon changes nothing for land (post the record).
MDCD=$(common_dir "$TMP/md"); mkdir -p "$MDCD/skeleton-gate-attest"
printf 'tree=x\n' > "$MDCD/skeleton-gate-attest/$(tree_of "$TMP/md")"
lg "$TMP/md" check
check "mode, a record for HEAD's tree and a harness-linux check that fails: 1, recorded, never no-docker" \
    '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out" && ! grep -q "no-docker" <<<"$out"'
LG_FIXTURE=pass lg "$TMP/md" run
check "mode, run on that recorded tree with Docker stopped: 1, recorded, make all never ran" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out"'
rm -f "$MDCD/skeleton-gate-attest/$(tree_of "$TMP/md")"
lg "$TMP/md" check
check "mode, no record and a harness-linux check that fails: still 2, no-docker (must remain allowed)" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN no-docker: " <<<"$out"'
echo x >> "$TMP/md/tracked.txt"
lg "$TMP/md" check
check "mode, a dirty tree is read before Docker: 1, dirty" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN dirty: " <<<"$out"'
git -C "$TMP/md" checkout -q tracked.txt

modefix mp || exit 1
makefile "$TMP/mp" 'PARALLEL = ok ph harness-linux'; save "$TMP/mp" ph
lg "$TMP/mp" check
check "mode, a placeholder target: 2, not-ready" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN not-ready: " <<<"$out"'
git -C "$M" update-index --assume-unchanged tracked.txt
lg "$M" check
check "mode, assume-unchanged entry: 2, git" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: " <<<"$out"'
git -C "$M" update-index --no-assume-unchanged tracked.txt
git init -q "$TMP/mempty"; mkdir -p "$TMP/mempty/.skeleton"
cp "$M/.skeleton/project.json" "$TMP/mempty/.skeleton/"; cp "$M/skeleton.mk" "$M/Makefile" "$TMP/mempty/"
cp -R "$M/.github" "$TMP/mempty/"; cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/mempty/.skeleton/"
lg "$TMP/mempty" check
check "mode, no HEAD commit: 2, git" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: no HEAD commit" <<<"$out"'

modefix mc "{$TAGS_HEAD, \"release_tags\": {$TAGS_KEYS, \"skip_pull_requests\": true}}" || exit 1
: > "$LG_LOG"
lg "$TMP/mc" check
check "raw true without skip_default_branch_push: check 2, config" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN config: " <<<"$out"'
LG_FIXTURE=pass lg "$TMP/mc" run
check "raw true without skip_default_branch_push: run 2, config, make all never ran" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN config: " <<<"$out" && [ "$(log_lines)" = 0 ]'
modefix mf "{$TAGS_HEAD, \"gate\": {\"skip_draft_gate\": true, \"skip_when_attested\": true}, \"release_tags\": {$TAGS_KEYS, \"skip_default_branch_push\": true, \"skip_pull_requests\": false}}" || exit 1
lg "$TMP/mf" check
check "false: today's skip_when_attested line, no token (must remain allowed)" '[ "$rc" = 0 ] && ! grep -qF "$TOKEN" <<<"$out" && grep -q "^run: HEAD " <<<"$out"'
modefix mg "{$TAGS_HEAD, \"release_tags\": {$TAGS_KEYS, \"skip_default_branch_push\": true, \"skip_pull_requests\": \"true\"}}" || exit 1
lg "$TMP/mg" check
check "the string \"true\": today's line, no token (must remain allowed)" '[ "$rc" = 1 ] && grep -q "^skip: gate.skip_when_attested is not true" <<<"$out" && ! grep -qF "$TOKEN" <<<"$out"'

modefix mr || exit 1; MR=$TMP/mr; MRCD=$(common_dir "$MR")
: > "$LG_LOG"; : > "$FAKE_GH_LOG"
LG_FIXTURE=pass lg "$MR" run
check "mode, run pass: 0, the last line is the recorded token line ending HEAD <full sha>" \
    '[ "$rc" = 0 ] && [ "$(lastline)" = "local-gate: $TOKEN recorded: make all passed and recorded tree $(tree_of "$MR") for HEAD $(head_of "$MR")" ]'
check "mode, run pass: names land and gate-attest post, never left to CI" \
    'grep -q "§ Ready for review" <<<"$out" && grep -q "gate-attest post $(head_of "$MR")" <<<"$out" && ! grep -q "left to CI" <<<"$out"'
check "mode, run pass: the next block is exact and precedes the recorded line" \
    '[[ "$out" == *"$(next_block "$MR" "check $(head_of "$MR") $STILL_HEAD")"$NL"local-gate: $TOKEN recorded: make all passed"* ]]'
check "mode, run pass: the gh log is empty" '[ ! -s "$FAKE_GH_LOG" ]'
modefix mx || exit 1
LG_FIXTURE=fail lg "$TMP/mx" run
check "mode, run fail: 3, red, last line" '[ "$rc" = 3 ] && [ "$(lastline)" != "${out%%$'"'"'\n'"'"'*}" ] && grep -q "^local-gate: $TOKEN red: " <<<"$(lastline)"'
modefix me || exit 1
LG_FIXTURE=edit lg "$TMP/me" run
check "mode, run edit: 4, unrecorded, names the on-demand run, never CI runs everything" \
    '[ "$rc" = 4 ] && grep -q "^local-gate: $TOKEN unrecorded: " <<<"$(lastline)" && grep -q "on-demand" <<<"$(lastline)" && ! grep -q "CI runs everything" <<<"$out"'

# The flake check, in the mode only: it runs before make all, and a red one records nothing.
# flakefix <dir> [recipe]: a committed test-changed (logging each run to LG_FLAKE_LOG, red when LG_FLAKE=fail,
# or the given recipe) and an origin/main one commit back, the pull request's base.
LG_FLAKE_LOG=$TMP/flake.log; export LG_FLAKE_LOG
flakefix() {
    printf 'test-changed:\n\t%s\n' "${2:-@echo run >> \"\$\$LG_FLAKE_LOG\"; test \"\$\$LG_FLAKE\" != fail}" >> "$1/Makefile"
    save "$1" flake && git -C "$1" update-ref refs/remotes/origin/main "$(git -C "$1" rev-parse HEAD~1)"
}
flake_runs() { if [ -f "$LG_FLAKE_LOG" ]; then wc -l < "$LG_FLAKE_LOG" | tr -d ' '; else echo 0; fi; }
modefix mfr || exit 1; flakefix "$TMP/mfr"
: > "$LG_LOG"; rm -f "$LG_FLAKE_LOG"
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfr" run
check "mode, a flake check that fails: 3, red naming the flake check, make all never ran, nothing recorded" \
    '[ "$rc" = 3 ] && grep -q "^local-gate: $TOKEN red: .*flake check" <<<"$(lastline)" && [ "$(log_lines)" = 0 ] && [ ! -f "$(common_dir "$TMP/mfr")/skeleton-gate-attest/$(tree_of "$TMP/mfr")" ]'
lg "$TMP/mfr" check
check "mode, after the red flake check: check still says run:, fresh" '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: " <<<"$out"'
rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mfr" run
check "mode, a flake check that passes: 0, recorded, the flake check ran before make all (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -q "^local-gate: $TOKEN recorded: " <<<"$(lastline)" && [ "$(flake_runs)" = 3 ] && [ "$(log_lines)" = 1 ]'
# release_tags.skip_on_demand_flake_check opts the on-demand run out only: the local gate still runs the flake check.
OPTOUT_PROJECT="{$TAGS_HEAD, \"release_tags\": {$TAGS_KEYS, \"skip_default_branch_push\": true, \"skip_pull_requests\": true, \"skip_on_demand_flake_check\": true}}"
modefix mfo2 "$OPTOUT_PROJECT" || exit 1; flakefix "$TMP/mfo2"
: > "$LG_LOG"; rm -f "$LG_FLAKE_LOG"
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfo2" run
check "mode with skip_on_demand_flake_check true, a failing flake check: 3, red, make all never ran (the local gate ignores the key)" \
    '[ "$rc" = 3 ] && grep -q "^local-gate: $TOKEN red: .*flake check" <<<"$(lastline)" && [ "$(log_lines)" = 0 ]'
rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mfo2" run
check "mode with skip_on_demand_flake_check true, a passing flake check: 0, recorded, 3 flake runs before make all" \
    '[ "$rc" = 0 ] && grep -q "^local-gate: $TOKEN recorded: " <<<"$(lastline)" && [ "$(flake_runs)" = 3 ] && [ "$(log_lines)" = 1 ]'
modefix mfp || exit 1; flakefix "$TMP/mfp" '$(call todo,fill me)'
rm -f "$LG_FLAKE_LOG"; : > "$LG_LOG"
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfp" run
check "mode, test-changed still a placeholder: 0, recorded, a notice that the flake check was skipped, none run" \
    '[ "$rc" = 0 ] && grep -q "^local-gate: flake check skipped" <<<"$out" && grep -q "^local-gate: $TOKEN recorded: " <<<"$(lastline)" && [ "$(flake_runs)" = 0 ]'
modefix mfg || exit 1; flakefix "$TMP/mfg"; git -C "$TMP/mfg" update-ref -d refs/remotes/origin/main
: > "$LG_LOG"
LG_FIXTURE=pass lg "$TMP/mfg" run
check "mode, a ready flake check and no default branch to take the base from: 2, git, make all never ran" \
    '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: .*flake check" <<<"$out" && [ "$(log_lines)" = 0 ]'
fixture mfo || exit 1; flakefix "$TMP/mfo"
rm -f "$LG_FLAKE_LOG"
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfo" run
check "outside the mode, a failing test-changed: 0, recorded as today, the flake check is never run (must remain allowed)" \
    '[ "$rc" = 0 ] && [ "$(flake_runs)" = 0 ] && ! grep -qi "flake" <<<"$out"'

# The flake check's evidence: a record of make all alone is no evidence that the check ran.
plain_record() { local cd; cd=$(common_dir "$1"); mkdir -p "$cd/skeleton-gate-attest"; printf 'tree=x\n' > "$cd/skeleton-gate-attest/$(tree_of "$1")"; }
modefix mpr || exit 1; flakefix "$TMP/mpr"; plain_record "$TMP/mpr"
: > "$LG_LOG"; rm -f "$LG_FLAKE_LOG"
lg "$TMP/mpr" check
check "mode, a tree recorded by a plain make all and no flake evidence: check says run:, fresh, flake check only" \
    '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: .*only the flake check runs" <<<"$out"'
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mpr" run
check "mode, that tree, flake red: 3, red, not recorded, make all not run again" \
    '[ "$rc" = 3 ] && grep -q "^local-gate: $TOKEN red: " <<<"$(lastline)" && [ "$(log_lines)" = 0 ]'
rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mpr" run
check "mode, that tree, flake green: 0, recorded, 3 flake runs, make all run zero times" \
    '[ "$rc" = 0 ] && grep -q "^local-gate: $TOKEN recorded: " <<<"$(lastline)" && [ "$(flake_runs)" = 3 ] && [ "$(log_lines)" = 0 ]'
check "mode, that tree, flake green: the next block is exact and precedes the recorded line" \
    '[[ "$out" == *"$(next_block "$TMP/mpr" "check $(head_of "$TMP/mpr") $STILL_HEAD")"$NL"local-gate: $TOKEN recorded: the flake check passed"* ]]'
lg "$TMP/mpr" check
check "mode, then check: recorded, no second flake run" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out" && [ "$(flake_runs)" = 3 ]'
modefix mpf || exit 1; flakefix "$TMP/mpf"; rm -f "$LG_FLAKE_LOG"; : > "$LG_LOG"
LG_FIXTURE=pass lg "$TMP/mpf" run; lg "$TMP/mpf" check
check "mode, a full run then check: recorded with no second flake run (must remain allowed)" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out" && [ "$(flake_runs)" = 3 ]'
echo y > "$TMP/mpf/own.txt"; save "$TMP/mpf" newtree; rm -f "$LG_FLAKE_LOG"; : > "$LG_LOG"
lg "$TMP/mpf" check
check "mode, a commit that changes the tree: check is fresh for both, not flake only" '[ "$rc" = 0 ] && ! grep -q "only the flake check" <<<"$out"'
LG_FIXTURE=pass lg "$TMP/mpf" run
check "mode, a commit that changes the tree: the flake check and make all both run" '[ "$rc" = 0 ] && [ "$(flake_runs)" = 3 ] && [ "$(log_lines)" = 1 ]'
modefix mpp || exit 1; flakefix "$TMP/mpp" '$(call todo,fill me)'; plain_record "$TMP/mpp"
lg "$TMP/mpp" check
check "mode, a plain record and a flake-ready that refuses: recorded (a skip owes no evidence)" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN recorded: " <<<"$out"'
fixture mpo || exit 1; flakefix "$TMP/mpo"; plain_record "$TMP/mpo"; rm -f "$LG_FLAKE_LOG"
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mpo" run
check "outside the mode, a plain record is skipped as today and no flake check runs (must remain allowed)" \
    '[ "$rc" = 1 ] && grep -q "^skip: make all already passed" <<<"$out" && [ "$(flake_runs)" = 0 ]'

# The base: a dangling origin/HEAD, a valid one, an explicit one, and one equal to HEAD.
modefix mbd || exit 1; flakefix "$TMP/mbd"; git -C "$TMP/mbd" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/gone
rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mbd" run
check "a dangling origin/HEAD falls back to origin/main: 0, 3 flake runs" '[ "$rc" = 0 ] && [ "$(flake_runs)" = 3 ]'
modefix mbv || exit 1; flakefix "$TMP/mbv"
git -C "$TMP/mbv" update-ref refs/remotes/origin/dev "$(git -C "$TMP/mbv" rev-parse HEAD~1)"
git -C "$TMP/mbv" update-ref refs/remotes/origin/main "$(git -C "$TMP/mbv" rev-parse HEAD)"
git -C "$TMP/mbv" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/dev
rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mbv" run
check "a valid origin/HEAD is used over origin/main (must remain allowed): 3 flake runs" '[ "$rc" = 0 ] && [ "$(flake_runs)" = 3 ]'
modefix mbe || exit 1; flakefix "$TMP/mbe"; git -C "$TMP/mbe" update-ref -d refs/remotes/origin/main
EBASE=$(git -C "$TMP/mbe" rev-parse HEAD~1); rm -f "$LG_FLAKE_LOG"; : > "$LG_LOG"
LGSET=SKELETON_FLAKE_BASE=$EBASE LG_FIXTURE=pass lg "$TMP/mbe" run
check "an explicit SKELETON_FLAKE_BASE needs no origin: 0, run against that base" '[ "$rc" = 0 ] && grep -q "against base $EBASE" <<<"$out" && [ "$(flake_runs)" = 3 ]'
git -C "$TMP/mbe" update-ref -d refs/remotes/origin/main; modefix mbx || exit 1; flakefix "$TMP/mbx"; : > "$LG_LOG"
LGSET=SKELETON_FLAKE_BASE=abc LG_FIXTURE=pass lg "$TMP/mbx" run
check "SKELETON_FLAKE_BASE=abc: 2, git, make all never ran" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: .*SKELETON_FLAKE_BASE" <<<"$out" && [ "$(log_lines)" = 0 ]'
LGSET=SKELETON_FLAKE_BASE=0123456789012345678901234567890123456789 LG_FIXTURE=pass lg "$TMP/mbx" run
check "SKELETON_FLAKE_BASE a full id this clone lacks: 2, git" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: " <<<"$out" && [ "$(log_lines)" = 0 ]'
modefix mbh || exit 1; flakefix "$TMP/mbh"; git -C "$TMP/mbh" update-ref refs/remotes/origin/main "$(git -C "$TMP/mbh" rev-parse HEAD)"; : > "$LG_LOG"
LG_FIXTURE=pass lg "$TMP/mbh" run
check "a base equal to HEAD (origin is the pull request's own repository): 2, git naming HEAD, make all never ran" \
    '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: .*HEAD itself" <<<"$out" && [ "$(log_lines)" = 0 ]'

# The flake record is held to make all's bar, and only the latest result counts.
modefix mfe2 || exit 1; flakefix "$TMP/mfe2" '@echo run >> "$$LG_FLAKE_LOG"; echo x >> tracked.txt'
rm -f "$LG_FLAKE_LOG"; : > "$LG_LOG"
LG_FIXTURE=pass lg "$TMP/mfe2" run
check "mode, test-changed edits a tracked file: 4, unrecorded, no flake record, make all never ran" \
    '[ "$rc" = 4 ] && grep -q "^local-gate: $TOKEN unrecorded: " <<<"$(lastline)" && [ ! -d "$(common_dir "$TMP/mfe2")/skeleton-flake-check" ] && [ "$(log_lines)" = 0 ]'
modefix mfi || exit 1; flakefix "$TMP/mfi"; rm -f "$LG_FLAKE_LOG"; : > "$LG_LOG"
LGSET=MAKEFLAGS=-i LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfi" run
check "mode, MAKEFLAGS=-i and a failing test-changed: not recorded (4, unrecorded), no flake record" \
    '[ "$rc" = 4 ] && grep -q "^local-gate: $TOKEN unrecorded: " <<<"$(lastline)" && [ ! -d "$(common_dir "$TMP/mfi")/skeleton-flake-check" ]'
modefix mfn || exit 1; flakefix "$TMP/mfn"; rm -f "$LG_FLAKE_LOG"
LGSET=SKELETON_FLAKE_RUNS=1 LG_FIXTURE=pass lg "$TMP/mfn" run
check "mode, SKELETON_FLAKE_RUNS=1 in the environment: the default 3 runs still happen, recorded" '[ "$rc" = 0 ] && [ "$(flake_runs)" = 3 ] && grep -q "^local-gate: $TOKEN recorded: " <<<"$(lastline)"'
modefix mfs || exit 1; flakefix "$TMP/mfs"; rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mfs" run; MFSCD=$(common_dir "$TMP/mfs"); rm -f "$MFSCD/skeleton-gate-attest/$(tree_of "$TMP/mfs")"
LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfs" run
plain_record "$TMP/mfs"; lg "$TMP/mfs" check
check "mode, a flake pass, then a failing re-run on the same tree and base, then a plain make all record: not recorded (the old pass is gone)" \
    '[ "$rc" = 0 ] && grep -q "only the flake check runs" <<<"$out"'
modefix mse || exit 1; flakefix "$TMP/mse"
LGSET=SKELETON_FLAKE_BASE= LG_FIXTURE=pass lg "$TMP/mse" run
check "mode, SKELETON_FLAKE_BASE set and empty: 2, git, never a fallback to origin/HEAD" '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: .*set and empty" <<<"$out"'

# gate-attest post, in the mode, needs the flake evidence too. The fake gh prints nothing, so a post that gets past every
# rule stops at "cannot tell which repository this is".
post_in() {
    out=$(cd "$1" && env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL -u MAKEOVERRIDES -u PARALLEL -u SKELETON_HARNESS_JOB \
        -u GITHUB_ACTIONS ${LGSET:+"$LGSET"} GIT_CONFIG_GLOBAL="$TMP/gitconfig" PATH="$TMP/bin:$PATH" bash .github/scripts/gate-attest post 2>&1); rc=$?
}
PAST="gate-attest: post: cannot tell which repository this is"
modefix mpo2 || exit 1; flakefix "$TMP/mpo2"; cp "$SCRIPT" "$TMP/mpo2/.github/scripts/local-gate"; save "$TMP/mpo2" lg
plain_record "$TMP/mpo2"
post_in "$TMP/mpo2"
check "mode, a plain make all record and a direct post: refused naming the flake check" '[ "$rc" = 1 ] && grep -q "flake check must have passed" <<<"$out"'
rm -f "$LG_FLAKE_LOG"; LG_FIXTURE=pass lg "$TMP/mpo2" run
post_in "$TMP/mpo2"
check "mode, flake evidence beside the record: post gets past the flake rule, to the gh step (must remain allowed)" '[ "$rc" = 1 ] && [ "$out" = "$PAST" ]'
fixture mpo3 || exit 1; flakefix "$TMP/mpo3"; cp "$SCRIPT" "$TMP/mpo3/.github/scripts/local-gate"; save "$TMP/mpo3" lg; plain_record "$TMP/mpo3"
post_in "$TMP/mpo3"
check "outside the mode, a plain record and post: gets past to the gh step (must remain allowed)" '[ "$rc" = 1 ] && [ "$out" = "$PAST" ]'
modefix mpu "not json" || exit 1; flakefix "$TMP/mpu"; cp "$SCRIPT" "$TMP/mpu/.github/scripts/local-gate"; save "$TMP/mpu" lg; plain_record "$TMP/mpu"
post_in "$TMP/mpu"
check "mode unknowable (project.json unreadable) and a plain record: post refused, naming local-gate" '[ "$rc" = 1 ] && grep -q "local-gate cannot tell whether the tags-only mode is on" <<<"$out"'
printf '#!/bin/sh\nexit 7\n' > "$TMP/mpu/.github/scripts/local-gate"; save "$TMP/mpu" crash; plain_record "$TMP/mpu"
post_in "$TMP/mpu"
check "a local-gate that gives no documented answer: post refused" '[ "$rc" = 1 ] && grep -q "no answer it documents" <<<"$out"'
LGSET=GITHUB_ACTIONS=true post_in "$TMP/mpo3"
check "inside GitHub Actions the check is skipped and post is as today (must remain allowed)" '[ "$rc" = 1 ] && [ "$out" = "$PAST" ]'

# The probe reads a file, never stdout; a noisy Makefile still records a passing flake check, -i still does not.
modefix mfq || exit 1; flakefix "$TMP/mfq"
{ printf '$(info noise while parsing)\n'; cat "$TMP/mfq/Makefile"; } > "$TMP/mfq/Makefile.n" && mv "$TMP/mfq/Makefile.n" "$TMP/mfq/Makefile"; save "$TMP/mfq" noisy2
rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mfq" run
check "mode, a Makefile printing while it parses and a passing flake check: recorded, the flake record exists" \
    '[ "$rc" = 0 ] && grep -q "^local-gate: $TOKEN recorded: " <<<"$(lastline)" && [ -n "$(ls "$(common_dir "$TMP/mfq")/skeleton-flake-check")" ]'
modefix mfv || exit 1; flakefix "$TMP/mfv"
{ printf '$(info noise while parsing)\n'; cat "$TMP/mfv/Makefile"; } > "$TMP/mfv/Makefile.n" && mv "$TMP/mfv/Makefile.n" "$TMP/mfv/Makefile"; save "$TMP/mfv" noisy3
LGSET=MAKEFLAGS=-i LG_FLAKE=fail LG_FIXTURE=pass lg "$TMP/mfv" run
check "mode, a noisy Makefile under MAKEFLAGS=-i: still not recorded (must remain refused)" \
    '[ "$rc" = 4 ] && [ ! -d "$(common_dir "$TMP/mfv")/skeleton-flake-check" ]'
modefix mfk || exit 1; flakefix "$TMP/mfk"; rm -f "$LG_FLAKE_LOG"
LG_FIXTURE=pass lg "$TMP/mfk" run
MFKD=$(common_dir "$TMP/mfk")/skeleton-flake-check; rm -f "$(common_dir "$TMP/mfk")/skeleton-gate-attest/$(tree_of "$TMP/mfk")"
if [ "$(id -u)" = 0 ]; then
    echo "  skip an earlier flake record that cannot be removed: running as root, chmod 555 does not stop it"; skipped=$((skipped + 1))
else
    chmod 555 "$MFKD"; : > "$LG_LOG"
    LG_FIXTURE=pass lg "$TMP/mfk" run
    chmod 755 "$MFKD"
    check "mode, an earlier flake record that cannot be removed: 2, git, nothing run" \
        '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN git: .*cannot remove" <<<"$out" && [ "$(log_lines)" = 0 ]'
fi

# Locks in the mode.
set_slots 1
modefix ml || exit 1; ML=$TMP/ml; wt "$ML" mlw2 || exit 1
open_fifos
LG_FIXTURE=block bg "$ML" ma run; wait_ready
LG_FIXTURE=pass lg "$TMP/mlw2" run
check "mode, one slot, A blocked, B in the same clone: 1, locked, never two at once" \
    '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN locked: " <<<"$(lastline)" && grep -qF "never two at once" <<<"$(lastline)"'
LG_FIXTURE=pass lg "$ML" run
check "mode, a second run in A's worktree (one slot): 1, locked" '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN locked: " <<<"$(lastline)"'
release_n 1
close_fifos
no_slots

modefix m3 || exit 1; M3=$TMP/m3; wt "$M3" m3w2 && wt "$M3" m3w3 && wt "$M3" m3w4 || exit 1
: > "$LG_LOG"; open_fifos
LG_FIXTURE=block bg "$M3" na run; wait_ready
LG_FIXTURE=block bg "$TMP/m3w2" nb run; wait_ready
LG_FIXTURE=block bg "$TMP/m3w3" nc run; wait_ready
LG_FIXTURE=pass lg "$TMP/m3w4" run
check "mode, unset (3), three runs blocked, a fourth: 1, locked naming all 3 local-gate slots" \
    '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN locked: " <<<"$(lastline)" && grep -qF "all 3 local-gate slots" <<<"$(lastline)"'
release_n 3
close_fifos
modefix m4 || exit 1; M4=$TMP/m4
open_fifos
LG_FIXTURE=block bg "$M4" nd run; wait_ready
LG_FIXTURE=pass lg "$M4" run
check "mode, a second run in A's worktree (3 slots): 1, locked naming the worktree lock" \
    '[ "$rc" = 1 ] && grep -q "^skip: $TOKEN locked: " <<<"$(lastline)" && grep -qF "skeleton-local-gate.worktree.lock" <<<"$(lastline)"'
release_n 1
close_fifos

modefix mv || exit 1
set_slots abc
: > "$LG_LOG"
LG_FIXTURE=pass lg "$TMP/mv" run
check "mode, skeleton.localGateSlots abc: run 2, config naming the key, make all never ran" \
    '[ "$rc" = 2 ] && grep -q "^cannot tell: $TOKEN config: .*skeleton.localGateSlots" <<<"$out" && [ "$(log_lines)" = 0 ]'
lg "$TMP/mv" check
check "mode, skeleton.localGateSlots abc: check still fresh" '[ "$rc" = 0 ] && grep -q "^run: $TOKEN fresh: " <<<"$out"'
no_slots

# Outside the mode and inside GitHub Actions.
set_slots 1
fixture od || exit 1; OD=$TMP/od; wt "$OD" odw2 || exit 1
open_fifos
LG_FIXTURE=block bg "$OD" oa run; wait_ready
LG_FIXTURE=pass lg "$TMP/odw2" run
check "outside the mode, contention: the busy line, with no token (must remain allowed)" \
    '[ "$rc" = 1 ] && grep -qF "skip: another local-gate run holds" <<<"$out" && ! grep -qF "$TOKEN" <<<"$out"'
LGSET=GITHUB_ACTIONS=true lg "$TMP/m" check
check "mode, GITHUB_ACTIONS=true: today's line, no token" '[ "$rc" = 1 ] && [ "$out" = "skip: running in GitHub Actions: CI'"'"'s own run is the evidence" ]'
release_n 1
close_fifos
no_slots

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
    check "bash 3.2: contention exits 1 at the worktree lock" '[ "$rc" = 1 ] && grep -q "skeleton-local-gate.worktree.lock" <<<"$out"'
    release; wait_alldone
    check "bash 3.2: A exits 0 once released" '[ "$(cat "$TMP/ba.rc")" = 0 ]'
    close_fifos
    fixture b2 || exit 1; wt "$TMP/b2" b2w2 || exit 1
    set_slots 2
    : > "$LG_LOG"; open_fifos
    LGBASH=/bin/bash LG_FIXTURE=block bg "$TMP/b2" bb run
    wait_ready
    LGBASH=/bin/bash LG_FIXTURE=pass lg "$TMP/b2w2" run
    check "bash 3.2, global 2: A blocks in worktree 1, B in worktree 2 exits 0" '[ "$rc" = 0 ]'
    release; wait_alldone
    close_fifos; no_slots
else
    echo "  skip bash 3.2 cases: /bin/bash is not 3.2"; skipped=$((skipped + 1))
fi

echo "local-gate: $passed passed, $failed failed$([ "$skipped" = 0 ] || echo ", $skipped skipped")"
[ "$failed" = 0 ]
