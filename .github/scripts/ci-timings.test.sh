#!/usr/bin/env bash
# Tests for .github/scripts/ci-timings. The pure functions run in one interpreter against the
# script loaded by path; every command-line case runs the script with a fake `gh` first on the PATH,
# in a directory this suite creates (a throwaway git repository, or a plain directory), never the
# developer's checkout. No network, no clock assertion: the report's `now` is fixed by the caller.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/ci-timings
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# The pure cases: one interpreter, one line per case.
pure=$(python3 -I - "$SCRIPT" <<'PY' 2>&1
import importlib.machinery, importlib.util, re, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("ci_timings", sys.argv[1])
M = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(M)

def check(name, ok):
    print("  %s %s" % ("ok  " if ok else "FAIL", name))

def t(x):
    return x if x is None or len(x) != 8 else "2026-10-31T%sZ" % x

def job(name="j", status="completed", conclusion="success", created=None, started=None, completed=None, steps=None):
    return {"name": name, "status": status, "conclusion": conclusion, "created_at": t(created),
            "started_at": t(started), "completed_at": t(completed), "steps": steps if steps is not None else []}

def step(name, started, completed, conclusion="success", status="completed"):
    return {"name": name, "status": status, "conclusion": conclusion, "started_at": t(started),
            "completed_at": t(completed)}

RUN = {"id": 7, "name": "gate", "event": "pull_request", "head_branch": "feat-x", "run_attempt": 1,
       "status": "completed", "conclusion": "success", "created_at": t("10:00:00"), "run_started_at": t("10:00:00")}

def rep(jobs, run=None, now="10:10:00", patterns=M.SETUP_PATTERNS):
    return M.render_report({**RUN, **(run or {})}, jobs, list(patterns), M.parse_time(t(now), "now"))

def has(report, *needles):
    return all(n in report for n in needles)

r = rep([job(started="10:00:00", completed="10:01:40", steps=[
    step("Set up job", "10:00:00", "10:00:20"), step("Build", "10:00:20", "10:01:30")])])
check("100 s job, 20 s setup, 70 s run: total 100s, setup 20s, run 70s, other 10s",
      has(r, "total 100s", "setup 20s, run 70s, other 10s"))

r = rep([job("a", started="10:00:05", completed="10:01:05"), job("b", started="10:00:05", completed="10:01:05")])
check("two 60 s jobs side by side: job time 120s over 2 job(s) shown, wall 65s",
      has(r, "job time 120s over 2 job(s) shown", "wall 65s"))

r = rep([job("a", started="10:00:00", completed="10:00:30"), job("b", started="10:00:00", completed="10:00:20"),
         job("c", conclusion="cancelled", started=None, completed="10:00:10")])
check("a job cancelled before it started adds nothing to the job time: ends , 1 without a total",
      has(r, "job time 50s over 3 job(s) shown, runner seconds, overlapping jobs each counted, 1 without a total\n"))

r = rep([job(created="10:00:00", started="10:00:04", completed="10:00:10")])
check("created 10:00:00, started 10:00:04: creation-to-start 4s", "creation-to-start 4s" in r)
r = rep([job(created=None, started="10:00:04", completed="10:00:10")])
check("no created_at: creation-to-start n/a", "creation-to-start n/a" in r)

r = rep([job(started="10:00:00", completed="10:01:00", steps=[
    step("Build a", "10:00:00", "10:00:10"), step("Build b", "10:00:10", "10:00:40"),
    step("Build c", "10:00:40", "10:00:50"), step("Build d", "10:00:50", "10:00:55")])])
names = [l.split("  ", 3)[3] for l in r.splitlines() if l.startswith("  ")]
check("steps slowest first, equal seconds in the API's order", names == ["Build b", "Build a", "Build c", "Build d"])

r = rep([job("kept", started="10:00:00", completed="10:00:10"),
         job("skip", conclusion="skipped", started="10:00:00", completed="10:00:10")])
check("a skipped job is not printed, counted in skipped: 1 job(s) not shown",
      "skip:" not in r and "skipped: 1 job(s) not shown" in r and "kept:" in r)

r = rep([job("skip", conclusion="skipped", started="10:00:10", completed="10:00:00",
             steps=[step("x", "10:00:10", "10:00:00")])])
check("a skipped job completed before it started: not shown and no warning (must remain allowed)",
      "skipped: 1 job(s)" in r and "warning" not in r)

r = rep([job(started="10:00:00", completed="10:00:20", steps=[
    step("Build", "10:00:00", "10:00:05"), step("Lint", "10:00:05", "10:00:10", conclusion="skipped"),
    step("Test", None, None, conclusion="success"), step("Set up job", None, None, status="queued")])])
check("a skipped step, or one with no started_at, is not listed and adds nothing",
      has(r, "setup 0s, run 5s") and "Lint" not in r and "Test" not in r and "Set up job" not in r)

r = rep([job(started="10:00:00", completed="10:00:30", steps=[
    step("Set up job", "10:00:00", None), step("Build", "10:00:10", "10:00:20")])])
check("a finished job whose setup step has no completed_at: setup n/a, other n/a, never 0s",
      has(r, "setup n/a, run 10s, other n/a"))

r = rep([job(started="10:00:00", completed="10:00:30", steps=[step("Build", "10:00:20", "10:00:10")])])
check("a run step ending before it starts: run n/a, other n/a, one interval warning",
      has(r, "run n/a, other n/a", "warning: 1 interval(s) ended before they started, shown as n/a")
      and "job(s) whose steps" not in r)

r = rep([job(started="10:00:00", completed="10:00:10", steps=[
    step("Set up job", "10:00:00", "10:00:06"), step("Build", "10:00:00", "10:00:06")])])
check("steps adding up to more than the total: other n/a and the other-warning",
      has(r, "other n/a", "warning: 1 job(s) whose steps add up to more than their total, other shown as n/a")
      and "interval(s)" not in r)

r = rep([job(started="10:00:00", completed="10:00:05", steps=[step("Build", "10:00:00", "10:00:05")])])
check("no setup step and a 5 s run step: setup 0s, run 5s", "setup 0s, run 5s" in r)

r = rep([job("a", conclusion="skipped"), job("b", conclusion="skipped")])
check("a completed run whose jobs are all skipped: wall n/a, job time over 0 job(s) shown",
      has(r, "wall n/a", "job time 0s over 0 job(s) shown", "skipped: 2 job(s) not shown"))

r = M.render_report({**RUN, "run_started_at": None, "created_at": t("10:00:02")},
                    [job(started="10:00:05", completed="10:00:12")], [], M.parse_time(t("10:10:00"), "now"))
check("no run_started_at: wall measured from created_at", "wall 10s" in r)

r = rep([job("none", status="completed", conclusion="cancelled", started=None),
         job("run", status="in_progress", conclusion=None, started="10:09:40"),
         job("done", started="10:09:00", completed="10:09:30")])
names = [l.split(":")[0] for l in r.splitlines() if re.match(r"(none|run|done):", l)]
check("totals 30 s, 20s+ and n/a print in that order, n/a last", names == ["done", "run", "none"])

full = rep([job("a", started="10:00:00", completed="10:00:10", steps=[step("b", "10:00:05", "10:00:01")]),
            job("e", started="10:00:00", completed="10:00:10", steps=[step("c", "10:00:00", "10:00:09"),
                                                                    step("d", "10:00:00", "10:00:09")]),
            job("s", conclusion="skipped")])
ls = full.splitlines()
shape = [ls[0].startswith("run 7: gate, pull_request on feat-x, attempt 1, completed success"),
         ls[1].startswith("wall "), ls[2].startswith("job time "), ls[3] == "", ls[4].startswith("a: ") or ls[4].startswith("e: ")]
check("the report's fixed shape: header, wall, job time, blank, jobs, skipped, interval warning, other warning",
      all(shape) and [l.split(":")[0] for l in ls[-3:]] == ["skipped", "warning", "warning"]
      and "interval(s)" in ls[-2] and "steps add up" in ls[-1])
check("no run conclusion: the header leaves it out",
      rep([], run={"status": "in_progress", "conclusion": None}).splitlines()[0].endswith("attempt 1, in_progress"))

r = rep([job(status="in_progress", conclusion=None, started="10:09:30", completed=None,
             steps=[step("Build", "10:09:50", None, status="in_progress", conclusion=None)])],
        run={"status": "in_progress", "conclusion": None})
check("an in_progress job: total 30s+, its step 10s+, run 10s+, job time 30s+, other n/a, wall ends in +",
      has(r, "total 30s+", "  10s+  run  Build", "run 10s+", "other n/a", "job time 30s+ over 1 job(s) shown")
      and re.search(r"wall \d+s\+,", r))
r = rep([job("decide", started="10:00:00", completed="10:00:05"),
         job("slow", status="in_progress", conclusion=None, started="10:00:06")],
        run={"status": "in_progress", "conclusion": None})
check("a running run with one finished job: wall runs to now with +, wall 600s+", "wall 600s+," in r)
check("a completed run still ends its wall at the latest job (must remain allowed)",
      "wall 65s," in rep([job(started="10:00:05", completed="10:01:05")]))
for bad in ["2026-13-01T00:00:00Z", "2026-02-30T00:00:00Z", "2026-10-31T25:00:00Z",
            "0000-01-01T00:00:00Z", "2026-10-31T10:00:62Z"]:
    try:
        rep([job(started=bad, completed="10:00:05")])
        ok = False
    except M.DataError as error:
        ok = "started_at" in str(error)
    check("impossible timestamp %s: a DataError naming started_at" % bad, ok)
check("a real timestamp still parses (must remain allowed)", M.parse_time("2026-10-31T10:00:00Z", "x") > 0)
ugly = "\x0b\x0c\x85\x9b\u2028\u2029"
r = rep([job("a\nb: success, total 1s", started="10:00:00", completed="10:00:05",
             steps=[step("Run\r  1s  run  x\x1b[2J" + ugly, "10:00:00", "10:00:05")])],
        run={"name": "ga\rte", "event": "pu\x0bsh", "head_branch": "fe\u2028at"})
check("control characters in a step name, the run name, the event and the branch print as visible escapes",
      all(c not in r for c in "\r\x1b" + ugly) and r.count("\n") == 5 and "a\\nb" in r and "Run\\r" in r
      and "\\x1b" in r and "ga\\rte" in r and "pu\\x0bsh" in r and "fe\\u2028at" in r)
check("…and the report is exactly six lines, whatever splits lines forges none", len(r.splitlines()) == 6)
r = rep([job("j\ud800x", started="10:00:00", completed="10:00:05")])
check("a lone surrogate in a name is escaped and the report encodes", "j\\ud800x" in r and r.encode("utf-8") is not None)
check("a clock behind the run's start prints 0s+, never a negative figure",
      "creation-to-start 0s+" in rep([job(status="queued", conclusion=None, created="10:00:10")], now="10:00:05"))
check("a unicode name prints as is (must remain allowed)",
      "été 🚀" in rep([job("été 🚀", started="10:00:00", completed="10:00:05")]))

r = rep([job(status="queued", conclusion=None, created="10:09:10", started=None)], run={"status": "queued"})
check("a queued job: total n/a, creation-to-start 50s+, setup, run and other n/a",
      has(r, "total n/a, creation-to-start 50s+, setup n/a, run n/a, other n/a"))

r = rep([job("c1", conclusion="cancelled", started=None, completed="10:00:10"),
         job("c2", conclusion="cancelled", started="10:00:00", completed="10:00:20")])
check("cancelled with no started_at: total n/a; cancelled after it started keeps its figures",
      has(r, "c1: cancelled, total n/a", "c2: cancelled, total 20s"))

steps = [step("Bootstrap toolchain", "10:00:00", "10:00:05")]
j = [job(started="10:00:00", completed="10:00:10", steps=steps)]
check("--setup-pattern Bootstrap makes Bootstrap toolchain setup; without it, run (must remain allowed)",
      "  5s  setup  Bootstrap" in rep(j, patterns=list(M.SETUP_PATTERNS) + ["Bootstrap"])
      and "  5s  run  Bootstrap" in rep(j))
check("classify_step is case-insensitive and matches the defaults",
      M.classify_step("SET UP JOB", M.SETUP_PATTERNS) == "setup" and M.classify_step("Post Run x", M.SETUP_PATTERNS) == "setup"
      and M.classify_step("make test", M.SETUP_PATTERNS) == "run")
check("interval: both ends, end absent running, end absent finished, start absent, end before start",
      M.interval(10, 15, True, 99) == (5, False, False) and M.interval(10, None, False, 25) == (15, True, False)
      and M.interval(10, None, True, 25) == (None, False, False) and M.interval(None, 15, True, 25) == (None, False, False)
      and M.interval(10, 5, True, 25) == (None, False, True))
PY
)
echo "$pure"
passed=$((passed + $(grep -c '^  ok ' <<<"$pure")))
failed=$((failed + $(grep -c '^  FAIL ' <<<"$pure")))
check "the pure cases ran to the end (no traceback)" '! grep -q Traceback <<<"$pure" && [ "$(grep -c "^  \(ok\|FAIL\) " <<<"$pure")" -ge 37 ]'

# The command line: a fake gh logs every argv and answers from $FAKE.
FAKE=$TMP/fake; mkdir -p "$FAKE" "$TMP/bin"
cat > "$TMP/bin/gh" <<'F'
#!/usr/bin/env bash
echo "$*" >> "$FAKE/calls"
echo "$*" >> "$FAKE/all-calls"
if [ -f "$FAKE/fail" ]; then cat "$FAKE/fail" >&2; exit 1; fi
case "$*" in
  "run list"*) cat "$FAKE/runlist" ;;
  "api "*/jobs\?*) cat "$FAKE/jobs" ;;
  "api "*) cat "$FAKE/run" ;;
  *) exit 2 ;;
esac
F
chmod +x "$TMP/bin/gh"
export GIT_CEILING_DIRECTORIES=$TMP
REPO=$TMP/repo; PLAIN=$TMP/plain
git init -q -b feat-x "$REPO" && git -C "$REPO" -c user.email=t@t -c user.name=t -c commit.gpgsign=false commit -q --allow-empty -m init
mkdir -p "$PLAIN"
NOGH=$TMP/nogh; mkdir -p "$NOGH"; ln -s "$(command -v python3)" "$NOGH/python3"; ln -s "$(command -v git)" "$NOGH/git"

RUN_JSON='{"name":"gate","event":"push","head_branch":"feat-x","run_attempt":1,"status":"completed","conclusion":"success","created_at":"2026-10-31T10:00:00Z","run_started_at":"2026-10-31T10:00:00Z"}'
JOB_A='{"name":"make all","status":"completed","conclusion":"success","created_at":"2026-10-31T10:00:01Z","started_at":"2026-10-31T10:00:03Z","completed_at":"2026-10-31T10:00:33Z","steps":[{"name":"Set up job","status":"completed","conclusion":"success","started_at":"2026-10-31T10:00:03Z","completed_at":"2026-10-31T10:00:05Z"},{"name":"make all","status":"completed","conclusion":"success","started_at":"2026-10-31T10:00:05Z","completed_at":"2026-10-31T10:00:30Z"}]}'
JOB_B='{"name":"make harness","status":"completed","conclusion":"success","created_at":"2026-10-31T10:00:01Z","started_at":"2026-10-31T10:00:03Z","completed_at":"2026-10-31T10:00:13Z","steps":[]}'
reset() { rm -f "$FAKE/calls" "$FAKE/fail"; : > "$FAKE/calls"; printf '%s\n' "$RUN_JSON" > "$FAKE/run"; printf '%s\n%s\n' "$JOB_A" "$JOB_B" > "$FAKE/jobs"; echo 4242 > "$FAKE/runlist"; }
# ci <dir> <args…>: out, err, rc.
ci() {
    local dir=$1; shift
    ( cd "$dir" && PATH="$TMP/bin:$PATH" FAKE_DIR=$FAKE FAKE=$FAKE "$SCRIPT" "$@" ) > "$TMP/out" 2> "$TMP/err"; rc=$?
    out=$(<"$TMP/out"); err=$(<"$TMP/err")
}
: > "$FAKE/all-calls"

reset
for bad in '12;x' '-5' 'abc' '0'; do
    ci "$PLAIN" "$bad"
    check "RUN_ID $bad: exit 2, no gh call" '[ $rc = 2 ] && [ ! -s "$FAKE/calls" ]'
done
ci "$PLAIN" 1 2
check "two run ids: exit 2" '[ $rc = 2 ]'
ci "$PLAIN" --setup-pattern '(' 5
check "--setup-pattern '(': exit 2, no gh call" '[ $rc = 2 ] && [ ! -s "$FAKE/calls" ]'
ci "$PLAIN" --setup-pattern
check "--setup-pattern without a regex: exit 2" '[ $rc = 2 ]'
ci "$PLAIN" --bogus 5
check "an unknown option: exit 2" '[ $rc = 2 ]'

reset
ci "$REPO"
check "no RUN_ID on feat-x: the first call is the run list, the next ones name the id it printed" \
    '[ $rc = 0 ] && [ "$(sed -n 1p "$FAKE/calls")" = "run list --branch feat-x --limit 1 --json databaseId --jq .[0].databaseId" ] \
     && sed -n 2p "$FAKE/calls" | grep -q "actions/runs/4242\$" && sed -n 3p "$FAKE/calls" | grep -q "actions/runs/4242/jobs"'
check "the report from the fake: header, wall, job time, a block per job" \
    'grep -q "^run 4242: gate, push on feat-x, attempt 1, completed success\$" <<<"$out" && grep -q "^make all: success, total 30s, creation-to-start 2s, setup 2s, run 25s, other 3s\$" <<<"$out"'
check "the jobs call carries --paginate and filter=latest&per_page=100" \
    'sed -n 3p "$FAKE/calls" | grep -q -- "--paginate" && sed -n 3p "$FAKE/calls" | grep -q "filter=latest&per_page=100"'
check "the jobs call asks one job per line" 'sed -n 3p "$FAKE/calls" | grep -q -- "--jq .jobs\[\] | tojson"'

reset; printf '%s\n%s\n' "$JOB_A" "$JOB_B" > "$FAKE/jobs"
ci "$PLAIN" 4242
check "two lines answered (two pages): both jobs printed" 'grep -q "^make all:" <<<"$out" && grep -q "^make harness:" <<<"$out"'

reset
git -C "$REPO" checkout -q --detach
ci "$REPO"
check "no RUN_ID on a detached HEAD: exit 2, says to pass a run id, no gh call" \
    '[ $rc = 2 ] && grep -q "pass a run id" <<<"$err" && [ ! -s "$FAKE/calls" ]'
git -C "$REPO" checkout -q feat-x
ci "$PLAIN"
check "no RUN_ID outside a git work tree: exit 2, says to pass a run id, no gh call" \
    '[ $rc = 2 ] && grep -q "pass a run id" <<<"$err" && [ ! -s "$FAKE/calls" ]'

reset; : > "$FAKE/runlist"
ci "$REPO"
check "gh run list printing nothing: exit 1" '[ $rc = 1 ] && grep -q "^ci-timings: " <<<"$err"'
echo null > "$FAKE/runlist"
ci "$REPO"
check "gh run list printing null: exit 1" '[ $rc = 1 ] && grep -q "^ci-timings: " <<<"$err"'
echo '1;rm' > "$FAKE/runlist"
ci "$REPO"
check "an id that is not a run id never reaches a gh api path" '[ $rc = 1 ] && [ "$(grep -c "^api" "$FAKE/calls")" = 0 ]'

reset
RUNNING_JOB='{"name":"slow","status":"in_progress","conclusion":null,"created_at":"2026-10-31T10:00:01Z","started_at":"2026-10-31T10:00:03Z","completed_at":null,"steps":[]}'
printf '%s\n' "$RUNNING_JOB" > "$FAKE/jobs"
printf '%s\n' "${RUN_JSON/completed/in_progress}" > "$FAKE/run"
ci "$PLAIN" 4242
check "a running job: a figure matching [0-9]+s+ (never its value), exit 0" '[ $rc = 0 ] && grep -Eq "^slow: in_progress, total [0-9]+s\+," <<<"$out"'

reset
printf '%s\n' '{"name":"x","status":"completed","conclusion":"success","started_at":"2026-10-31T10:00:00Z","completed_at":"2026-10-31T10:00:05Z","steps":[{"name":"Build","status":"completed","conclusion":"success","started_at":"2026-10-31T10:00:04Z","completed_at":"2026-10-31T10:00:01Z"}]}' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "a backwards step through the command line: warning printed, exit 0" \
    '[ $rc = 0 ] && grep -q "^warning: 1 interval(s) ended before they started" <<<"$out"'
printf '%s\n' '{"name":"s","status":"completed","conclusion":"skipped","started_at":"bad","completed_at":"2026-10-31 x","steps":"no"}' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "a skipped job's fields are never read, even malformed (exit 0)" '[ $rc = 0 ] && grep -q "^skipped: 1 job" <<<"$out"'

reset; python3 -c 'print("[" * 200000)' > "$FAKE/run"
ci "$PLAIN" 4242
check "a run answer nested 200000 deep: exit 1, no traceback" '[ $rc = 1 ] && ! grep -q Traceback <<<"$err"'
reset; printf '%s\n' '{"name":"x","status":"completed","conclusion":"success","started_at":"2026-13-01T00:00:00Z","completed_at":"2026-10-31T10:00:05Z"}' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "an impossible started_at: exit 1 naming started_at, no traceback" '[ $rc = 1 ] && grep -q "started_at" <<<"$err" && ! grep -q Traceback <<<"$err"'
reset; printf '%s\n' '{"name":"j\ud800x","status":"completed","conclusion":"success","started_at":"2026-10-31T10:00:00Z","completed_at":"2026-10-31T10:00:05Z"}' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "a lone surrogate in a job name through the command line: exit 0, printed escaped" '[ $rc = 0 ] && grep -q "^j.ud800x: success" <<<"$out" && ! grep -q Traceback <<<"$err"'
reset; printf 'HTTP 404: Not Found\nsecond line\n' > "$FAKE/fail"
ci "$PLAIN" 4242
check "gh failing with HTTP 404: exit 1, stderr holds that line" '[ $rc = 1 ] && grep -q "HTTP 404: Not Found" <<<"$err" && ! grep -q "second line" <<<"$err" && ! grep -q Traceback <<<"$err"'

reset; printf '%s\n' '{"name":"x","status":"completed","conclusion":"success","started_at":"2026-10-31 10:00:00","completed_at":"2026-10-31T10:00:05Z"}' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "a started_at of 2026-10-31 10:00:00: exit 1 naming started_at" '[ $rc = 1 ] && grep -q "started_at" <<<"$err"'
printf '%s\n' '{"name":"x","status":"completed","conclusion":"success","started_at":"2026-10-31T10:00:00Z","completed_at":"2026-10-31T10:00:05Z","steps":"nope"}' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "a steps that is not a list: exit 1 naming steps" '[ $rc = 1 ] && grep -q "steps" <<<"$err" && ! grep -q Traceback <<<"$err"'
printf '%s\n' 'not json' > "$FAKE/jobs"
ci "$PLAIN" 4242
check "an answer that is not JSON: exit 1, no traceback" '[ $rc = 1 ] && ! grep -q Traceback <<<"$err"'

reset
( cd "$PLAIN" && PATH="$NOGH" "$SCRIPT" 4242 ) > "$TMP/out" 2> "$TMP/err"; rc=$?
check "a PATH without gh: exit 1, the message names the GitHub CLI" '[ $rc = 1 ] && grep -q "GitHub CLI" "$TMP/err"'

check "across every command-line case no gh argv holds a write flag" \
    '! grep -Eq "(^| )(-X|--method|-f|-F|--field|--raw-field|--input)( |=|\$)" "$FAKE/all-calls" && [ -s "$FAKE/all-calls" ]'
check "the script file is executable (mode 100755 in git)" '[ -x "$SCRIPT" ] && git -C "$HERE" ls-files -s -- ci-timings | grep -q "^100755 "'

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
