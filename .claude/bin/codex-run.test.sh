#!/usr/bin/env bash
# Drive codex-run against a stub `codex` on PATH: no network, no real model, no
# plugin. Same discipline as the other guard suites here — every case was written
# by breaking its own rule and watching the script flip.
#
# What the stub exists to prove is not that codex-run calls codex, but that it
# refuses the three ways a run can look successful without being one: a CLI below
# the version floor, a non-zero exit, and an event stream that stops before
# turn.completed. Each of those wrote a receipt in an earlier draft.
set -uo pipefail

RUNNER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/codex-run"
PASS=0
FAIL=0

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

STUBDIR="$TMPROOT/bin"
mkdir -p "$STUBDIR"

# The runner needs a repository, and gets its own: run from the checkout, every
# case read the checkout's .git, which the host keeps rewriting. Under
# harness-linux that .git is a Docker bind mount, where the host's atomic
# replace of .git/config can show as missing for an instant, and git dies
# with "unknown error occurred while reading the configuration files".
# pwd -P: git reports the physical path, and macOS's temp dir is a symlink.
mkdir -p "$TMPROOT/repo"
git init -q "$TMPROOT/repo"
REPO=$(cd "$TMPROOT/repo" && pwd -P)

# The stub records its argv for the caller to assert on, then behaves as
# STUB_MODE dictates. `-o FILE` is honoured so the happy path looks real.
cat >"$STUBDIR/codex" <<'STUBEOF'
#!/bin/bash
printf '%s\n' "$*" >>"$STUB_ARGV"
printf '%s\n' "${CODEX_RUN_ACTIVE:-unset}" >"$STUB_ARGV.seen"
if [ "${1:-}" = "--version" ]; then
    echo "codex-cli ${STUB_VERSION:-0.146.0}"
    exit 0
fi
out=""
prev=""
for a in "$@"; do
    [ "$prev" = "-o" ] && out="$a"
    prev="$a"
done
[ -n "$out" ] && echo "stub final message" >"$out"
printf '{"type":"thread.started","thread_id":"%s"}\n' "$STUB_THREAD"
case "${STUB_MODE:-ok}" in
    ok)         echo '{"type":"turn.completed","usage":{}}' ;;
    truncated)  : ;;                       # started, never finished
    crash)      exit 3 ;;
esac
exit 0
STUBEOF
chmod +x "$STUBDIR/codex"

# Keep the real tools codex-run needs; only `codex` is stubbed.
PATH_WITH_STUB="$STUBDIR:$PATH"

# A thread id shaped like the ones Codex writes. The stub emits STUB_THREAD, so a
# case can hand codex-run an id of any other shape.
GOOD_THREAD=01a153cf-65c1-7cf3-bb4e-7d6079e0e76a

# run <label> <want-exit: 0|nonzero> [-- args...]
run() {
    local label="$1" want="$2"; shift 2
    [ "${1:-}" = "--" ] && shift
    local runs="$TMPROOT/runs-$RANDOM"
    STUB_ARGV="$TMPROOT/argv-$RANDOM"
    : >"$STUB_ARGV"
    local out rc
    # Unset unless the case sets OUTER_CODEX_RUN (empty included): this suite may itself run under codex-run.
    out=$(cd "${RUN_CWD:-$REPO}" && env -u CODEX_RUN_ACTIVE ${OUTER_CODEX_RUN+CODEX_RUN_ACTIVE=$OUTER_CODEX_RUN} \
            PATH="$PATH_WITH_STUB" CODEX_RUNS_DIR="$runs" STUB_ARGV="$STUB_ARGV" \
            STUB_MODE="${STUB_MODE:-ok}" STUB_VERSION="${STUB_VERSION:-0.146.0}" \
            STUB_THREAD="${STUB_THREAD:-$GOOD_THREAD}" \
            bash "$RUNNER" "$@" 2>&1)
    rc=$?
    LAST_OUT="$out"; LAST_RUNS="$runs"; LAST_ARGV="$STUB_ARGV"
    local got="nonzero"; [ "$rc" -eq 0 ] && got="0"
    if [ "$got" != "$want" ]; then
        echo "  FAIL $label (want exit $want, got $rc)"
        echo "       ${out:0:200}"
        FAIL=$((FAIL + 1)); return 1
    fi
    echo "  ok   $label"
    PASS=$((PASS + 1))
}

check() {
    local label="$1"; shift
    if "$@"; then
        echo "  ok   $label"; PASS=$((PASS + 1))
    else
        echo "  FAIL $label"; FAIL=$((FAIL + 1))
    fi
}

receipts_count() { ls "$LAST_RUNS/receipts" 2>/dev/null | wc -l | tr -d ' '; }

echo "codex-run:"

# --- refusals -------------------------------------------------------------
# A version floor that is checked but not enforced is decoration.
STUB_VERSION=0.145.0 STUB_MODE=ok run 'a CLI below the version floor refuses' nonzero -- ask "hi"
check 'and writes no receipt' [ "$(receipts_count)" = "0" ]
case "$LAST_OUT" in *"below the"*) echo "  ok   and says which version it found"; PASS=$((PASS+1));;
  *) echo "  FAIL refusal did not name the version: ${LAST_OUT:0:120}"; FAIL=$((FAIL+1));; esac

STUB_VERSION=0.146.0 STUB_MODE=crash run 'a non-zero codex exit refuses' nonzero -- ask "hi"
check 'and writes no receipt' [ "$(receipts_count)" = "0" ]

# The case the whole receipt design exists for: thread.started is written when the
# thread opens, so a run that dies mid-turn still looks started.
STUB_MODE=truncated run 'a stream with no terminal turn.completed refuses' nonzero -- ask "hi"
check 'and writes no receipt' [ "$(receipts_count)" = "0" ]

# Without `set -e` a failed redirection leaves the trailing printf returning 0, so
# the run reported success with no receipt written — success the gate cannot see.
if [ "$(id -u)" = "0" ]; then
    echo "  SKIP unwritable receipts dir: running as root, chmod would not bite"
else
    RO_RUNS="$TMPROOT/runs-readonly"
    mkdir -p "$RO_RUNS/receipts"
    chmod 500 "$RO_RUNS/receipts"
    ro_out=$(cd "$REPO" && env -u CODEX_RUN_ACTIVE PATH="$PATH_WITH_STUB" CODEX_RUNS_DIR="$RO_RUNS" \
        STUB_ARGV="$TMPROOT/argv-ro" STUB_MODE=ok STUB_VERSION=0.146.0 STUB_THREAD="$GOOD_THREAD" \
        bash "$RUNNER" ask "hi" 2>&1)
    ro_rc=$?
    chmod 700 "$RO_RUNS/receipts"
    if [ "$ro_rc" -ne 0 ] && [ "$(ls "$RO_RUNS/receipts" | wc -l | tr -d ' ')" = "0" ]; then
        echo "  ok   an unwritable receipts dir fails the run"
        PASS=$((PASS + 1))
    else
        echo "  FAIL unwritable receipts dir returned $ro_rc: ${ro_out:0:120}"
        FAIL=$((FAIL + 1))
    fi
fi

# --- no repository: say git's own reason ----------------------------------
# the one failure in harness-linux printed only "not inside a git
# repository" while git had said why — a config file it could not read. The
# refusal carries git's stderr, so the next one names its cause.
mkdir -p "$TMPROOT/norepo"
GIT_CEILING_DIRECTORIES="$TMPROOT" RUN_CWD="$TMPROOT/norepo" STUB_MODE=ok \
    run 'outside any repository refuses' nonzero -- ask "hi"
case "$LAST_OUT" in *"not inside a git repository: "*"not a git repository"*) echo "  ok   and repeats git's own reason"; PASS=$((PASS+1));;
  *) echo "  FAIL git's reason was dropped: ${LAST_OUT:0:160}"; FAIL=$((FAIL+1));; esac

git init -q "$TMPROOT/badcfg"
chmod 000 "$TMPROOT/badcfg/.git/config"
if [ -r "$TMPROOT/badcfg/.git/config" ]; then
    echo "  skip unreadable .git/config: the file stays readable here (running as root), chmod would not bite"
else
    RUN_CWD="$TMPROOT/badcfg" STUB_MODE=ok run 'a repository whose config git cannot read refuses' nonzero -- ask "hi"
    case "$LAST_OUT" in *"not inside a git repository: "*".git/config"*) echo "  ok   and names the file git could not read"; PASS=$((PASS+1));;
      *) echo "  FAIL the config failure was not named: ${LAST_OUT:0:160}"; FAIL=$((FAIL+1));; esac
fi
chmod 600 "$TMPROOT/badcfg/.git/config"

STUB_MODE=ok run 'an unknown mode shows usage' nonzero -- frobnicate
for sub in review ask challenge check; do
    case "$LAST_OUT" in *"codex-run $sub"*) echo "  ok   usage names $sub"; PASS=$((PASS+1));;
      *) echo "  FAIL usage does not name $sub: ${LAST_OUT:0:200}"; FAIL=$((FAIL+1));; esac
done
STUB_MODE=ok run 'ask with no prompt refuses' nonzero -- ask
STUB_MODE=ok run 'challenge with no prompt refuses' nonzero -- challenge
STUB_MODE=ok run 'review with a bogus scope refuses' nonzero -- review --sideways

# --- the thread id is a shape, not a path ---------------------------------
# The id comes from Codex's event stream and names the receipt file, so `../x`
# wrote one level above receipts/, and a glob or a prefix named a receipt the plan
# gate would later match against another thread's rollout. Mirrors the gate's own
# check (.claude/hooks/plan-challenge-gate.sh).
# Nothing but receipts/ and the run's own directory may hold a file.
stray_files() {
    find "$LAST_RUNS" -type f 2>/dev/null \
        | grep -vE "^$LAST_RUNS/(receipts/|[0-9]{8}T[0-9]{6}Z-[0-9]+/)"
}
for bad in '../x' '*' '01a153cf' "$(printf '%s' "$GOOD_THREAD" | tr 'a-f' 'A-F')" \
           "${GOOD_THREAD:0:13} ${GOOD_THREAD:13}"; do
    STUB_THREAD="$bad" STUB_MODE=ok run "a thread id of \"$bad\" refuses" nonzero -- challenge "hi"
    check '  and writes no receipt' [ "$(receipts_count)" = "0" ]
    check '  and nothing outside receipts/' [ -z "$(stray_files)" ]
done

# --- the happy path -------------------------------------------------------
STUB_MODE=ok run 'a finished ask succeeds' 0 -- ask "hi"
check 'and writes exactly one receipt' [ "$(receipts_count)" = "1" ]
RECEIPT="$LAST_RUNS/receipts/$GOOD_THREAD"
check 'named by thread id, so the gate needs no glob' [ -f "$RECEIPT" ]
check 'recording cwd, the repository it ran in'  grep -qxF "cwd=$REPO" "$RECEIPT"
check 'recording kind' grep -q '^kind=ask$' "$RECEIPT"
check 'recording a finished_at' grep -qE '^finished_at=[0-9]+$' "$RECEIPT"
case "$LAST_OUT" in *"thread_id=$GOOD_THREAD"*) echo "  ok   and prints the thread id"; PASS=$((PASS+1));;
  *) echo "  FAIL thread id not printed: ${LAST_OUT:0:120}"; FAIL=$((FAIL+1));; esac

# --- the flag contract ----------------------------------------------------
# ask must be read-only: .codex/config.toml sets workspace-write, so the flag is
# the only thing standing between a challenge pass and a writable session.
check 'ask forces --sandbox read-only' grep -q -- '--sandbox read-only' "$LAST_ARGV"

# --- the challenge mode --------------------------------------------------
# It is `ask` with one difference, and that difference is the only thing the plan
# gate reads: a receipt saying what the run was for. Assert the line, not the
# behaviour it shares with ask.
STUB_MODE=ok run 'a finished challenge succeeds' 0 -- challenge "attack this plan"
CHALLENGE_RECEIPT="$LAST_RUNS/receipts/$GOOD_THREAD"
check 'recording kind=challenge, which is what the plan gate reads' \
    grep -q '^kind=challenge$' "$CHALLENGE_RECEIPT"
check 'challenge forces --sandbox read-only, like ask' \
    grep -q -- '--sandbox read-only' "$LAST_ARGV"

# `kind=` must stay AHEAD of every field whose value an invoker can influence:
# `cwd` comes from the checkout and `run_dir` from CODEX_RUNS_DIR, so a newline
# smuggled through either appends a SECOND `kind=` line. The plan gate reads
# `head -1`, so the genuine line wins — but only because it is first. Reorder
# that block and leg 0 becomes spoofable with an environment variable, which is
# why the order is a test rather than a comment.
line_of() { grep -n -m1 "^$1=" "$CHALLENGE_RECEIPT" | cut -d: -f1; }
check 'writes kind= before cwd=, which the checkout supplies' \
    [ "$(line_of kind)" -lt "$(line_of cwd)" ]
check 'writes kind= before run_dir=, which CODEX_RUNS_DIR supplies' \
    [ "$(line_of kind)" -lt "$(line_of run_dir)" ]

# Assert the whole argv, not a substring. "no prompt argument" cannot be written
# as a negative grep: `-o <file>` legitimately trails --base, so any pattern loose
# enough to catch a stray prompt also catches that. Normalise the -o path and
# compare the line exactly — then a prompt sneaking in fails by definition.
argv_is() {
    local want="$1" got
    got=$(sed 's| -o /.*| -o FILE|' "$LAST_ARGV" | tail -1)
    [ "$got" = "$want" ] || { echo "       argv was: $got" >&2; return 1; }
}

STUB_MODE=ok run 'review --base passes the scope through' 0 -- review --base main
# 0.146.0: "the argument '--base <BRANCH>' cannot be used with '[PROMPT]'". A
# prompt here would silently downgrade the run to an unscoped Custom review, and
# review also rejects --sandbox outright.
check 'as exactly --json, read-only by config, --base main, no prompt, no --sandbox' \
    argv_is 'exec review --json -c sandbox_mode="read-only" --base main -o FILE'

STUB_MODE=ok run 'review defaults to --uncommitted' 0 -- review
check 'so a bare review is still scoped, never a Custom target' \
    argv_is 'exec review --json -c sandbox_mode="read-only" --uncommitted -o FILE'

# A reviewer that can write edits the tree it reviews: the repo's config.toml is
# workspace-write, and review rejects --sandbox, so the config override pins it.
# Every run codex-run launches carries CODEX_RUN_ACTIVE, and none starts under it:
# a Codex run that discovers a repo skill calling codex-run would launch itself.
check 'the codex it launches sees CODEX_RUN_ACTIVE=1' test "$(cat "$LAST_ARGV.seen")" = 1
OUTER_CODEX_RUN=1 STUB_MODE=ok run 'review refuses to start under another codex-run' nonzero -- review --base main
check 'naming why' grep -q 'CODEX_RUN_ACTIVE' <<<"$LAST_OUT"
check 'and never launches codex exec' bash -c "! grep -q '^exec' '$LAST_ARGV'"
OUTER_CODEX_RUN=1 STUB_MODE=ok run 'ask refuses to start under another codex-run' nonzero -- ask "hello"
check 'and never launches codex exec' bash -c "! grep -q '^exec' '$LAST_ARGV'"
OUTER_CODEX_RUN= STUB_MODE=ok run 'an empty CODEX_RUN_ACTIVE is no outer run' 0 -- ask "hello"
check 'and ask, like review, hands CODEX_RUN_ACTIVE=1 to the codex it launches' test "$(cat "$LAST_ARGV.seen")" = 1
TMPDIR="$TMPROOT/no-such-dir" STUB_VERSION=0.146.0 run 'check answers with an unusable TMPDIR, for make doctor' 0 -- check
OUTER_CODEX_RUN=1 STUB_VERSION=0.146.0 run 'check still answers under another codex-run, for make doctor' 0 -- check

# --- check mode: presence AND the version floor, which is what make doctor asks
STUB_VERSION=0.146.0 run "check passes on a CLI at the floor" 0 -- check
case "$LAST_OUT" in
    *0.146.0*) echo "  ok   and reports the version it found"; PASS=$((PASS+1)) ;;
    *) echo "  FAIL check should print the version: $LAST_OUT"; FAIL=$((FAIL+1)) ;;
esac
STUB_VERSION=0.145.0 run "check refuses a CLI below the floor" nonzero -- check

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
