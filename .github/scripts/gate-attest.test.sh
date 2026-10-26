#!/usr/bin/env bash
# Tests for gate-attest: the developer-side record that `make all` passed on a
# tree, and the commit status `post` publishes from it. Each case runs in a
# scratch git repository with a fake `gh` first on PATH that logs its calls;
# a record's age is set with os.utime, never a sleep, and nothing touches the
# network.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/gate-attest
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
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
ga "$R" begin; rc=$?
check "begin exits 0 and writes the begin file in the git dir" '[ "$rc" = 0 ] && [ -f "$(git_dir "$R")/skeleton-gate-attest-begin" ]'
ga "$R" record; rc=$?
rec=$CD/skeleton-gate-attest/$t0
check "record exits 0 and writes <common-dir>/skeleton-gate-attest/<tree>" '[ "$rc" = 0 ] && [ -f "$rec" ]'
check "…with the five keys tree, head, os, arch, at" '
    [ "$(cut -d= -f1 "$rec" | tr "\n" " ")" = "tree head os arch at " ] &&
    grep -qx "tree=$t0" "$rec" && grep -qx "head=$(git -C "$R" rev-parse HEAD)" "$rec" &&
    grep -qx "os=$(uname -s)" "$rec" && grep -qx "arch=$(uname -m)" "$rec" &&
    grep -Eq "^at=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$" "$rec"'
check "record deletes the begin file" '[ ! -f "$(git_dir "$R")/skeleton-gate-attest-begin" ]'
check "record leaves no temp file behind" '[ "$(ls -A "$CD/skeleton-gate-attest" | wc -l | tr -d " ")" = 1 ]'

# an edit between begin and record
rm -rf "$CD/skeleton-gate-attest"
ga "$R" begin; echo more >> "$R/a.txt"
out=$(ga "$R" record 2>&1); rc=$?
check "a file edited between begin and record gives no record, exit 0, a reason" '
    [ "$rc" = 0 ] && [ -n "$out" ] && [ -z "$(ls -A "$CD/skeleton-gate-attest" 2>/dev/null)" ]'
git -C "$R" checkout -q a.txt
echo changed >> "$R/a.txt"

# no begin
out=$(ga "$R" record 2>&1); rc=$?
check "no begin gives no record, exit 0, a reason" '[ "$rc" = 0 ] && [ -n "$out" ] && [ -z "$(ls -A "$CD/skeleton-gate-attest" 2>/dev/null)" ]'

# GITHUB_ACTIONS
out=$(cd "$R" && env GITHUB_ACTIONS=true bash "$SCRIPT" begin 2>&1); rc=$?
check "begin under GITHUB_ACTIONS=true is a no-op with a note, exit 0" '[ "$rc" = 0 ] && [ -n "$out" ] && [ ! -f "$(git_dir "$R")/skeleton-gate-attest-begin" ]'
ga "$R" begin
out=$(cd "$R" && env GITHUB_ACTIONS=true bash "$SCRIPT" record 2>&1); rc=$?
check "record under GITHUB_ACTIONS=true records nothing, exit 0" '[ "$rc" = 0 ] && [ -z "$(ls -A "$CD/skeleton-gate-attest" 2>/dev/null)" ]'
rm -f "$(git_dir "$R")/skeleton-gate-attest-begin"

# begin outside git
out=$(cd "$TMP" && env -u GITHUB_ACTIONS bash "$SCRIPT" begin 2>&1); rc=$?
check "begin outside git is a no-op with a note, exit 0" '[ "$rc" = 0 ] && [ -n "$out" ]'

# linked worktree: the record goes to the common dir, the begin file stays per worktree
save "$R" c2
git -C "$R" worktree add -q "$TMP/wt" -b wtb
W=$TMP/wt
ga "$W" begin
check "a linked worktree keeps its begin file in its own git dir" '
    [ -f "$(git_dir "$W")/skeleton-gate-attest-begin" ] && [ "$(git_dir "$W")" != "$(git_dir "$R")" ] &&
    [ ! -f "$(git_dir "$R")/skeleton-gate-attest-begin" ]'
ga "$W" record; wt_tree=$(ga "$W" tree)
check "…and records into the common dir" '[ -f "$CD/skeleton-gate-attest/$wt_tree" ] && [ "$(common_dir "$W")" = "$CD" ]'

# pruning
printf 'tree=old\n' > "$CD/skeleton-gate-attest/old"; age "$CD/skeleton-gate-attest/old" 31
printf 'tree=mid\n' > "$CD/skeleton-gate-attest/mid"; age "$CD/skeleton-gate-attest/mid" 29
ga "$R" begin; ga "$R" record
check "a record older than 30 days is pruned on record" '[ ! -e "$CD/skeleton-gate-attest/old" ]'
check "…and a fresher one is kept (must remain allowed)" '[ -e "$CD/skeleton-gate-attest/mid" ]'

# post
git -C "$R" worktree remove --force "$TMP/wt"
rm -rf "$CD/skeleton-gate-attest"
HEAD_SHA=$(git -C "$R" rev-parse HEAD)
: > "$FAKE_GH_LOG"
echo dirty >> "$R/a.txt"
out=$(ga "$R" post 2>&1); rc=$?
check "post refuses a dirty worktree: 1, a reason, no API call" '[ "$rc" = 1 ] && [ -n "$out" ] && [ ! -s "$FAKE_GH_LOG" ]'
git -C "$R" checkout -q a.txt
out=$(ga "$R" post 2>&1); rc=$?
check "post refuses a tree with no record: 1, nothing posted" '[ "$rc" = 1 ] && [ -n "$out" ] && ! grep -q "POST" "$FAKE_GH_LOG"'
ga "$R" begin; ga "$R" record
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
# a sha whose tree is not the worktree's is refused
: > "$FAKE_GH_LOG"
printf 'b\n' > "$R/b.txt"; save "$R" c3
out=$(ga "$R" post "$HEAD_SHA" 2>&1); rc=$?
check "post <sha> refuses when the worktree's tree is not <sha>'s tree" '[ "$rc" = 1 ] && ! grep -q POST "$FAKE_GH_LOG"'

# usage
ga "$R" frobnicate >/dev/null 2>&1; rc=$?
check "an unknown subcommand exits 2" '[ "$rc" = 2 ]'
ga "$R" >/dev/null 2>&1; rc=$?
check "no subcommand exits 2" '[ "$rc" = 2 ]'

echo "gate-attest: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
