#!/usr/bin/env bash
# Tests for gate-attest: the developer-side record that `make all` passed on a
# tree, and the commit status `post` publishes from it. Each case runs in a
# scratch git repository with a fake `gh` first on PATH that logs its calls;
# a record's age is set with os.utime, never a sleep, and nothing touches the
# network.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
# A copy beside no local-gate: `post` asks a sibling local-gate whether the tags-only mode is on (that rule is local-gate.test.sh's).
mkdir -p "$TMP/script" && cp "$HERE/gate-attest" "$TMP/script/gate-attest" || exit 1
SCRIPT=$TMP/script/gate-attest
passed=0; failed=0
# Every git call in this suite: no signing, no hooks, whatever the host configures.
git() { command git -c commit.gpgsign=false -c core.hooksPath=/dev/null "$@"; }
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# A fake gh: logs every call; `repo view` answers owner/name; a GET on a commit
# fails (404) while FAKE_GH_UNPUSHED is set.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'GH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FAKE_GH_LOG"
case "$1 $2" in
    "repo view") echo "acme/widgets"; exit 0 ;;
esac
if [ "$1" = api ] && [ -n "${FAKE_GH_UNPUSHED:-}" ]; then
    case "$*" in *"-X POST"*) ;; *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;; esac
fi
exit 0
GH
chmod +x "$TMP/bin/gh"
export FAKE_GH_LOG=$TMP/gh.log
: > "$FAKE_GH_LOG"

# Run gate-attest in <dir> with a clean CI environment and the fake gh.
ga() { local dir=$1; shift; (cd "$dir" && env -u GITHUB_ACTIONS -u GH_REPO PATH="$TMP/bin:$PATH" bash "$SCRIPT" "$@"); }
save() { git -C "$1" add -A && git -C "$1" commit -q -m "$2"; }
newrepo() {
    git init -q "$TMP/$1" && git -C "$TMP/$1" config user.email t@t && git -C "$TMP/$1" config user.name t
    printf 'ignored\n' > "$TMP/$1/.gitignore"
    printf 'a\n' > "$TMP/$1/a.txt"
    save "$TMP/$1" base
}
common_dir() { git -C "$1" rev-parse --path-format=absolute --git-common-dir; }
git_dir() { git -C "$1" rev-parse --path-format=absolute --git-dir; }
age() { python3 -c 'import os,sys,time; t=time.time()-int(sys.argv[2])*86400; os.utime(sys.argv[1],(t,t))' "$1" "$2"; }

newrepo r
R=$TMP/r

# tree: tracked and untracked files, never ignored ones; the reference is a
# scratch-index write-tree.
printf 'new\n' > "$R/untracked.txt"; printf 'x\n' > "$R/ignored"
echo changed >> "$R/a.txt"
ref=$(cd "$R" && GIT_INDEX_FILE=$TMP/ref.idx sh -c 'git read-tree HEAD && git add -A -- . && git write-tree')
got=$(ga "$R" tree); rc=$?
check "tree equals add -A && write-tree on a scratch index" '[ "$rc" = 0 ] && [ "$got" = "$ref" ]'
check "tree leaves the real index alone" '[ -z "$(git -C "$R" diff --cached --name-only)" ]'
check "tree counts an untracked file and not an ignored one" '
    git -C "$R" ls-tree -r --name-only "$got" | grep -qx untracked.txt && ! git -C "$R" ls-tree -r --name-only "$got" | grep -qx ignored'
t0=$got
(cd "$TMP" && env -u GITHUB_ACTIONS bash "$SCRIPT" tree >/dev/null 2>&1); rc=$?
check "tree outside a git worktree exits 1" '[ "$rc" = 1 ]'

# begin / record
CD=$(common_dir "$R")
ga "$R" begin --run A; rc=$?
check "begin exits 0 and writes the begin file in the git dir" '[ "$rc" = 0 ] && [ -f "$(git_dir "$R")/skeleton-gate-attest-begin.A" ]'
ga "$R" record --run A; rc=$?
rec=$CD/skeleton-gate-attest/$t0
check "record exits 0 and writes <common-dir>/skeleton-gate-attest/<tree>" '[ "$rc" = 0 ] && [ -f "$rec" ]'
check "…with the five keys tree, head, os, arch, at" '
    [ "$(cut -d= -f1 "$rec" | tr "\n" " ")" = "tree head os arch at " ] &&
    grep -qx "tree=$t0" "$rec" && grep -qx "head=$(git -C "$R" rev-parse HEAD)" "$rec" &&
    grep -qx "os=$(uname -s)" "$rec" && grep -qx "arch=$(uname -m)" "$rec" &&
    grep -Eq "^at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$" "$rec"'
check "record deletes the begin file" '[ ! -f "$(git_dir "$R")/skeleton-gate-attest-begin.A" ]'
check "record leaves no temp file behind" '[ "$(ls -A "$CD/skeleton-gate-attest" | wc -l | tr -d " ")" = 1 ]'

# an edit between begin and record
rm -rf "$CD/skeleton-gate-attest"
ga "$R" begin --run A; echo more >> "$R/a.txt"
out=$(ga "$R" record --run A 2>&1); rc=$?
check "a file edited between begin and record gives no record, exit 0, a reason" '
    [ "$rc" = 0 ] && [ -n "$out" ] && [ -z "$(ls -A "$CD/skeleton-gate-attest" 2>/dev/null)" ]'
git -C "$R" checkout -q a.txt
echo changed >> "$R/a.txt"

# no begin
out=$(ga "$R" record --run A 2>&1); rc=$?
check "no begin gives no record, exit 0, a reason" '[ "$rc" = 0 ] && [ -n "$out" ] && [ -z "$(ls -A "$CD/skeleton-gate-attest" 2>/dev/null)" ]'

# GITHUB_ACTIONS
out=$(cd "$R" && env GITHUB_ACTIONS=true bash "$SCRIPT" begin --run A 2>&1); rc=$?
check "begin under GITHUB_ACTIONS=true is a no-op with a note, exit 0" '[ "$rc" = 0 ] && [ -n "$out" ] && [ ! -f "$(git_dir "$R")/skeleton-gate-attest-begin.A" ]'
ga "$R" begin --run A
out=$(cd "$R" && env GITHUB_ACTIONS=true bash "$SCRIPT" record --run A 2>&1); rc=$?
check "record under GITHUB_ACTIONS=true records nothing, exit 0" '[ "$rc" = 0 ] && [ -z "$(ls -A "$CD/skeleton-gate-attest" 2>/dev/null)" ]'
rm -f "$(git_dir "$R")/skeleton-gate-attest-begin.A"

# begin outside git
out=$(cd "$TMP" && env -u GITHUB_ACTIONS bash "$SCRIPT" begin --run A 2>&1); rc=$?
check "begin outside git is a no-op with a note, exit 0" '[ "$rc" = 0 ] && [ -n "$out" ]'

# linked worktree: the record goes to the common dir, the begin file stays per worktree
save "$R" c2
git -C "$R" worktree add -q "$TMP/wt" -b wtb
W=$TMP/wt
ga "$W" begin --run A
check "a linked worktree keeps its begin file in its own git dir" '
    [ -f "$(git_dir "$W")/skeleton-gate-attest-begin.A" ] && [ "$(git_dir "$W")" != "$(git_dir "$R")" ] &&
    [ ! -f "$(git_dir "$R")/skeleton-gate-attest-begin.A" ]'
ga "$W" record --run A; wt_tree=$(ga "$W" tree)
check "…and records into the common dir" '[ -f "$CD/skeleton-gate-attest/$wt_tree" ] && [ "$(common_dir "$W")" = "$CD" ]'

# pruning
printf 'tree=old\n' > "$CD/skeleton-gate-attest/old"; age "$CD/skeleton-gate-attest/old" 31
printf 'tree=mid\n' > "$CD/skeleton-gate-attest/mid"; age "$CD/skeleton-gate-attest/mid" 29
ga "$R" begin --run A; ga "$R" record --run A
check "a record older than 30 days is pruned on record" '[ ! -e "$CD/skeleton-gate-attest/old" ]'
check "…and a fresher one is kept (must remain allowed)" '[ -e "$CD/skeleton-gate-attest/mid" ]'

# post
git -C "$R" worktree remove --force "$TMP/wt"
rm -rf "$CD/skeleton-gate-attest"
HEAD_SHA=$(git -C "$R" rev-parse HEAD)
: > "$FAKE_GH_LOG"
echo dirty >> "$R/a.txt"
ga "$R" begin --run A; ga "$R" record --run A
check "(the dirty tree has a record of its own, so only the cleanliness check can refuse)" '[ -f "$CD/skeleton-gate-attest/$(ga "$R" tree)" ]'
out=$(ga "$R" post 2>&1); rc=$?
check "post refuses a dirty worktree even when that tree has a record: 1, a reason, no API call" '[ "$rc" = 1 ] && [ -n "$out" ] && [ ! -s "$FAKE_GH_LOG" ]'
git -C "$R" checkout -q a.txt
out=$(ga "$R" post 2>&1); rc=$?
check "post refuses a tree with no record: 1, nothing posted" '[ "$rc" = 1 ] && [ -n "$out" ] && ! grep -q "POST" "$FAKE_GH_LOG"'
ga "$R" begin --run A; ga "$R" record --run A
out=$(FAKE_GH_UNPUSHED=1 ga "$R" post 2>&1); rc=$?
check "post refuses an unpushed commit (fake 404): 1, nothing posted" '[ "$rc" = 1 ] && [ -n "$out" ] && ! grep -q "POST" "$FAKE_GH_LOG"'
: > "$FAKE_GH_LOG"
out=$(ga "$R" post 2>&1); rc=$?
check "post on a clean, recorded, pushed HEAD exits 0" '[ "$rc" = 0 ]'
post_line=$(grep "POST" "$FAKE_GH_LOG")
check "…posting exactly statuses/<sha> as success with the shared context" '
    [ "$(grep -c POST "$FAKE_GH_LOG")" = 1 ] &&
    grep -q "repos/acme/widgets/statuses/$HEAD_SHA" <<<"$post_line" &&
    grep -q "state=success" <<<"$post_line" && grep -q "context=skeleton/local-gate" <<<"$post_line"'
desc=${post_line#*description=}
check "…with a description of at most 140 characters" '[ "${#desc}" -le 140 ] && grep -q "make all passed locally" <<<"$desc"'
long_os=$(printf 'x%.0s' $(seq 1 200))
head_rec=$CD/skeleton-gate-attest/$(ga "$R" tree)
{ printf 'tree=%s\nhead=%s\nos=%s\narch=a\nat=2026-01-01T00:00:00Z\n' "$(ga "$R" tree)" "$HEAD_SHA" "$long_os"; } > "$head_rec"
: > "$FAKE_GH_LOG"
ga "$R" post >/dev/null 2>&1
desc=$(grep POST "$FAKE_GH_LOG"); desc=${desc#*description=}
check "a record with a 200-character os= posts a description of exactly 140 characters" '[ "${#desc}" = 140 ]'
# a sha whose tree is not the worktree's is refused — with the worktree's own tree
# recorded and clean, so the tree mismatch is the only reason left to refuse
: > "$FAKE_GH_LOG"
printf 'b\n' > "$R/b.txt"; save "$R" c3
ga "$R" begin --run A; ga "$R" record --run A
check "(c3's tree is recorded and clean: posting it would be accepted)" '
    [ -f "$CD/skeleton-gate-attest/$(git -C "$R" rev-parse "HEAD^{tree}")" ] && [ "$(ga "$R" tree)" = "$(git -C "$R" rev-parse "HEAD^{tree}")" ]'
out=$(ga "$R" post "$HEAD_SHA" 2>&1); rc=$?
check "post <sha> refuses when the worktree's tree is not <sha>'s tree" '[ "$rc" = 1 ] && ! grep -q POST "$FAKE_GH_LOG"'

# A and B: one note per run
RR=$TMP/runs; newrepo runs; RR=$TMP/runs
CDR=$(common_dir "$RR")
rm -rf "$CDR/skeleton-gate-attest"
ga "$RR" begin --run A; t1=$(ga "$RR" tree)
echo edit >> "$RR/a.txt"
ga "$RR" begin --run B; t2=$(ga "$RR" tree)
ga "$RR" record --run A
check "run A's record after run B's begin records nothing, not even B's tree (A/B interleaving)" '
    [ "$t1" != "$t2" ] && [ ! -e "$CDR/skeleton-gate-attest/$t2" ] && [ ! -e "$CDR/skeleton-gate-attest/$t1" ]'
ga "$RR" record --run B
check "…while B, whose tree did not move, records (must remain allowed)" '[ -f "$CDR/skeleton-gate-attest/$t2" ]'
git -C "$RR" checkout -q a.txt
rm -rf "$CDR/skeleton-gate-attest"
ga "$RR" begin --run X       # a run that failed: its note is left behind
out=$(ga "$RR" record 2>&1); rc=$?
check "a bare record (no --run) records nothing even with a leftover note, exit 0, a reason" '
    [ "$rc" = 0 ] && [ -n "$out" ] && [ -z "$(ls -A "$CDR/skeleton-gate-attest" 2>/dev/null)" ]'
out=$(ga "$RR" record --run Y 2>&1); rc=$?
check "record --run Y with no note of Y records nothing though X's note is left, exit 0" '
    [ "$rc" = 0 ] && [ -z "$(ls -A "$CDR/skeleton-gate-attest" 2>/dev/null)" ]'
out=$(ga "$RR" begin 2>&1); rc=$?
check "a bare begin notes nothing, exit 0, a reason" '[ "$rc" = 0 ] && [ -n "$out" ] && [ ! -e "$(git_dir "$RR")/skeleton-gate-attest-begin." ]'
age "$(git_dir "$RR")/skeleton-gate-attest-begin.X" 2
ga "$RR" begin --run Z
check "begin prunes a note older than a day and keeps the fresh one" '
    [ ! -e "$(git_dir "$RR")/skeleton-gate-attest-begin.X" ] && [ -f "$(git_dir "$RR")/skeleton-gate-attest-begin.Z" ]'

# the index's view must be the disk's: refuse when it could lie
refuse_case() {  # <name> <setup in repo $RX>: tree, record and post all refuse
    local n=$1 rx=$TMP/rf_$1 cdx out rc
    newrepo "rf_$1"
    cdx=$(common_dir "$rx")
    ga "$rx" begin --run A; ga "$rx" record --run A       # a good record of the clean tree first
    ga "$rx" begin --run B                                 # a run begun while clean
    RX=$rx; eval "$2"
    out=$(ga "$rx" tree 2>&1); rc=$?
    check "$n: tree exits 1 with a reason" '[ "$rc" = 1 ] && [ -n "$out" ] && ! grep -Eq "^[0-9a-f]{40}$" <<<"$out"'
    rm -rf "$cdx/skeleton-gate-attest"
    ga "$rx" record --run B; rc=$?
    check "$n: record records nothing and exits 0" '[ "$rc" = 0 ] && [ -z "$(ls -A "$cdx/skeleton-gate-attest" 2>/dev/null)" ]'
    ga "$rx" begin --run C
    check "$n: begin notes nothing" '[ ! -e "$(git_dir "$rx")/skeleton-gate-attest-begin.C" ]'
    mkdir -p "$cdx/skeleton-gate-attest"
    printf 'tree=%s\nhead=h\nos=o\narch=a\nat=t\n' "$(git -C "$rx" rev-parse 'HEAD^{tree}')" > "$cdx/skeleton-gate-attest/$(git -C "$rx" rev-parse 'HEAD^{tree}')"
    : > "$FAKE_GH_LOG"
    ga "$rx" post >/dev/null 2>&1; rc=$?
    check "$n: post exits 1 and posts nothing, though the commit's tree has a record" '[ "$rc" = 1 ] && ! grep -q POST "$FAKE_GH_LOG"'
}
refuse_case assume-unchanged 'git -C "$RX" update-index --assume-unchanged a.txt'
refuse_case skip-worktree 'git -C "$RX" update-index --skip-worktree a.txt'
refuse_case sparse-config 'git -C "$RX" config core.sparseCheckout true'
refuse_case sparse-file 'mkdir -p "$(git_dir "$RX")/info"; echo "/*" > "$(git_dir "$RX")/info/sparse-checkout"'
refuse_case ignoreStat 'git -C "$RX" config core.ignoreStat true'
refuse_case nested-repo 'git init -q "$RX/sub" && git -C "$RX/sub" -c user.email=t@t -c user.name=t commit -q --allow-empty -m s'
refuse_case committed-gitlink 'git init -q "$RX/sub" && git -C "$RX/sub" -c user.email=t@t -c user.name=t commit -q --allow-empty -m s && git -C "$RX" add sub && git -C "$RX" commit -q -m g'

# the ordinary clean repo with an untracked, non-ignored file is still attested
newrepo ok; OK=$TMP/ok
printf 'u\n' > "$OK/untracked.txt"
ga "$OK" begin --run A; ga "$OK" record --run A
check "an ordinary repo with an untracked non-ignored file is still attested (must remain allowed)" '
    [ -f "$(common_dir "$OK")/skeleton-gate-attest/$(ga "$OK" tree)" ]'

# usage
ga "$R" frobnicate >/dev/null 2>&1; rc=$?
check "an unknown subcommand exits 2" '[ "$rc" = 2 ]'
ga "$R" >/dev/null 2>&1; rc=$?
check "no subcommand exits 2" '[ "$rc" = 2 ]'

echo "gate-attest: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
