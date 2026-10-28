#!/usr/bin/env bash
# Tests for .github/scripts/gate-verdict: is this pull request's head already gated?
# Hermetic: the script is copied into $TMP/r/.github/scripts/ beside a stub harness-inputs that
# honours its classify CLI (exit 0 no input, 1 an input, 2 cannot classify), and runs against a
# fake gh that answers from fixture files and logs every call. Every case starts from the happy
# fixture, which is the input each refusal is set against and which must remain allowed.
# Run: bash .github/scripts/gate-verdict.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

R=$TMP/r; SCRIPTS=$R/.github/scripts; FIX=$TMP/fix; BIN=$TMP/bin
mkdir -p "$SCRIPTS" "$BIN"
cp "$HERE/gate-verdict" "$SCRIPTS/gate-verdict" || { echo "  FAIL gate-verdict is missing beside this test"; exit 1; }

sha() { printf '%040d' 0 | tr 0 "$1"; }
REPO=acme/widgets
MERGE=$(sha a); HEAD_SHA=$(sha b); BASE=$(sha c); OTHER=$(sha d); TREE=$(sha e)
APP=5161763
CHECK=maestro/gate

check() {  # <label> <command...>
    local label=$1 o; shift
    if "$@"; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1))
         o=${OUT-}; o=${o//$'\n'/|}
         printf '       rc=%s output: %s\n' "${CODE-}" "${o:0:600}"; fi
}
has() { grep -qF -- "$1" <<<"$OUT"; }
called() { grep -qF -- "$1" "$FIX/calls.log" 2>/dev/null; }
not_called() { ! called "$1"; }
no_api() { [ ! -s "$FIX/calls.log" ]; }
not_classified() { [ ! -e "$FIX/classify.args" ]; }
verdict() {  # <gated> <source>: exit 0, the three lines on stdout, exactly the three in $GITHUB_OUTPUT, the summary headed
    local tree=''
    [ "$1" = true ] && tree=${WANT_TREE-$TREE}   # the merge commit's tree, only when gated
    [ "$CODE" = 0 ] || return 1
    grep -qx "gated=$1" <<<"$OUT" && grep -qx "source=$2" <<<"$OUT" && grep -qx "tree=$tree" <<<"$OUT" || return 1
    [ "$(cat "$FIX/output" 2>/dev/null)" = "$(printf 'gated=%s\nsource=%s\ntree=%s' "$1" "$2" "$tree")" ] || return 1
    grep -qx '### gate-verdict' "$FIX/summary"
}
gated() { verdict true "$1"; }                  # <source>
refused() { verdict false none && has "$1"; }   # <the reason's fragment>: refused, and for that reason
args_are() { [ "$(cat "$FIX/classify.args" 2>/dev/null)" = "$(printf '%s\n' "$@")" ]; }

# The fake gh: `api <path>` answers $FIX/<name>.json for the six paths the verdict reads, and for
# $FIX/<name>.err prints a GitHub error body on stdout, the error on stderr, and exits 1, as gh does.
# Any other path is a 404. Every call goes to $FIX/calls.log.
cat >"$BIN/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >>"$FIX/calls.log"
[ "$1" = api ] && [ $# = 2 ] || { echo "gh: unexpected call" >&2; exit 1; }
r=repos/$T_REPO
case $2 in
  "$r/commits/$T_MERGE") f=commit ;;
  "$r/git/ref/heads/$T_REF") f=ref ;;
  "$r/compare/$T_BASE...$T_HEAD") f=compare ;;
  "$r/commits/$T_HEAD/check-runs?check_name="*"&filter=all&per_page=100") f=checks ;;
  "$r/commits/$T_HEAD/statuses?per_page=100") f=statuses ;;
  "$r/collaborators/"*"/permission") f=perm ;;
  *) echo '{"message":"Not Found"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
if [ -e "$FIX/$f.err" ]; then
  echo '{"message":"error"}'; echo "gh: $(cat "$FIX/$f.err")" >&2; exit 1
fi
cat "$FIX/$f.json"
GH
chmod +x "$BIN/gh"

# The stub classifier (the CLI of harness-inputs classify): records its argv and stdin; a path is
# an input when it starts with .github/ or matches an --extra glob; $FIX/classify.exit forces a code.
cat >"$TMP/stub" <<'PY'
#!/usr/bin/env python3
import fnmatch
import os
import sys

fix = os.environ["FIX"]
argv = sys.argv[1:]
data = sys.stdin.buffer.read()
with open(os.path.join(fix, "classify.args"), "w") as f:
    f.write("\n".join(argv) + "\n")
with open(os.path.join(fix, "classify.stdin"), "wb") as f:
    f.write(data)
forced = os.path.join(fix, "classify.exit")
if os.path.exists(forced):
    with open(forced) as f:
        sys.exit(int(f.read().strip()))
if argv[:1] != ["classify"]:
    sys.exit(2)
extra = argv[argv.index("--extra") + 1].split() if "--extra" in argv else []
for path in data.decode("ascii").split("\0"):
    if path.startswith(".github/") or any(fnmatch.fnmatchcase(path, g) for g in extra):
        print("input\tstub\t%r" % path)
        sys.exit(1)
sys.exit(0)
PY

export PATH="$BIN:$PATH" FIX T_REPO=$REPO T_MERGE=$MERGE T_HEAD=$HEAD_SHA T_BASE=$BASE T_REF=main

happy() {
    cat >"$FIX/commit.json" <<EOF
{"sha":"$MERGE","commit":{"tree":{"sha":"$TREE"}},"parents":[{"sha":"$BASE"},{"sha":"$HEAD_SHA"}]}
EOF
    cat >"$FIX/ref.json" <<EOF
{"ref":"refs/heads/main","object":{"type":"commit","sha":"$BASE"}}
EOF
    cat >"$FIX/compare.json" <<'EOF'
{"status":"ahead","ahead_by":1,"behind_by":0,
 "files":[{"filename":"src/app.py","status":"modified"},{"filename":"docs/guide.md","status":"added"}]}
EOF
    cat >"$FIX/checks.json" <<EOF
{"total_count":1,"check_runs":[{"name":"$CHECK","status":"completed","conclusion":"success","head_sha":"$HEAD_SHA","app":{"id":$APP}}]}
EOF
    cat >"$FIX/statuses.json" <<'EOF'
[{"context":"skeleton/local-gate","state":"success","creator":{"login":"dev1"}}]
EOF
    cat >"$FIX/perm.json" <<'EOF'
{"permission":"write","role_name":"write","user":{"login":"dev1"}}
EOF
}
reset() {
    rm -rf "$FIX"; mkdir -p "$FIX"
    cp "$TMP/stub" "$SCRIPTS/harness-inputs"
    E_TOKEN=t0ken E_REPO=$REPO E_EVENT=pull_request E_SHA=$MERGE E_HEAD=$HEAD_SHA E_HEAD_REPO=$REPO
    E_BASE_REF=main E_DEFAULT=main E_BASE=$BASE E_APP_ID=$APP E_CHECK=$CHECK E_ATTEST= E_EXTRA=
    E_OUTPUT=$FIX/output
    happy
}
attest_only() { E_APP_ID=; E_CHECK=; E_ATTEST=true; }
edit() {  # <fixture> <jq filter> [jq args...]: rewrite one fixture
    local f=$1 prog=$2; shift 2
    jq "$@" "$prog" "$FIX/$f.json" >"$FIX/$f.tmp" && mv "$FIX/$f.tmp" "$FIX/$f.json"
}
run() {
    OUT=$(cd "$R" && env GH_TOKEN="$E_TOKEN" GITHUB_REPOSITORY="$E_REPO" GITHUB_EVENT_NAME="$E_EVENT" \
        GITHUB_SHA="$E_SHA" VERDICT_HEAD_SHA="$E_HEAD" VERDICT_HEAD_REPO="$E_HEAD_REPO" \
        VERDICT_BASE_REF="$E_BASE_REF" VERDICT_BASE_SHA="$E_BASE" VERDICT_DEFAULT_BRANCH="$E_DEFAULT" \
        VERDICT_APP_ID="$E_APP_ID" VERDICT_APP_CHECK="$E_CHECK" VERDICT_ATTEST="$E_ATTEST" \
        VERDICT_EXTRA_INPUTS="$E_EXTRA" GITHUB_OUTPUT="$E_OUTPUT" GITHUB_STEP_SUMMARY="$FIX/summary" \
        bash "$SCRIPTS/gate-verdict" "$@" 2>&1)
    CODE=$?
}

echo "gate-verdict"

echo " accepted"
reset; run
check "the app path: a green maestro/gate from the app on the head, no input touched: gated by app" gated app
check "  …the merge commit read by GITHUB_SHA" called "api repos/$REPO/commits/$MERGE"
check "  …compared from the event's base sha to the head" called "api repos/$REPO/compare/$BASE...$HEAD_SHA"
check "  …the check runs read with the name URL-encoded, every run, one page" \
    called "api repos/$REPO/commits/$HEAD_SHA/check-runs?check_name=maestro%2Fgate&filter=all&per_page=100"
check "  …and no status read: (b) is off" not_called statuses
printf 'src/app.py\0docs/guide.md' >"$FIX/want.stdin"
check "  …the classifier read the changed names NUL-separated, no trailing NUL" cmp -s "$FIX/want.stdin" "$FIX/classify.stdin"
check "  …called as classify --root <the checkout>, no --extra when none is set" args_are classify --root "$R"

reset; E_EXTRA='vendor/** *.lock'; run
check "VERDICT_EXTRA_INPUTS names globs the diff does not touch: still gated by app" gated app
check "  …the globs handed whole to --extra" args_are classify --root "$R" --extra 'vendor/** *.lock'
reset; E_EXTRA='vendor/** src/*'; run
check "an extra glob the diff touches: refused" refused "harness input"

while read -r role perm; do
    reset; attest_only; edit perm '.role_name = $r | .permission = $p' --arg r "$role" --arg p "$perm"; run
    check "the attest path, role_name $role, permission $perm: gated by attest" gated attest
done <<'EOF'
write write
maintain write
admin admin
Developer write
EOF
check "  …the custom role named in the reason, for diagnostics" has "role Developer"
check "  …the permission read for the status's creator" called "api repos/$REPO/collaborators/dev1/permission"
check "  …and no check run read: (a) is off" not_called check-runs
reset; attest_only; edit perm 'del(.role_name) | .permission = "write"'; run
check "the attest path, permission write and no role_name: gated by attest" gated attest

reset; E_ATTEST=true; run
check "both sources on, the app check green: gated by app" gated app
check "  …and the statuses read too: a red attestation would veto the green check" called statuses
reset; E_ATTEST=true; edit checks '.check_runs = [] | .total_count = 0'; run
check "both sources on, no app check, the attestation good: gated by attest" gated attest
reset; E_ATTEST=true; edit checks '.check_runs[0].app.id = 42'; run
check "both sources on, only another app's check, the attestation good: gated by attest (absent falls through)" gated attest

reset; edit compare '.files = [range(299) | {filename: "src/f\(.).py", status: "modified"}]'; run
check "299 changed files: gated" gated app
reset; edit checks '.total_count = 100 | .check_runs += [range(99) | {name: "other", status: "completed", conclusion: "failure", app: {id: 1}}]'; run
check "total_count 100, other checks failing beside the app's: gated" gated app
reset; edit checks '.check_runs += [.check_runs[0]] | .total_count = 2'; run
check "two runs of the check from the app, both green (a re-run): gated" gated app
reset; edit checks '.check_runs += [.check_runs[0] | .app.id = 42 | .conclusion = "failure"] | .total_count = 2'; run
check "another app's red check of the same name beside the app's green one: gated" gated app
reset; E_CHECK='ci/make all (linux)'; edit checks '.check_runs[0].name = "ci/make all (linux)"'; run
check "a check name with a slash, spaces and parentheses: gated" gated app
check "  …each encoded in the query" called "check_name=ci%2Fmake%20all%20%28linux%29&"
reset; edit compare '.files = [{filename: "docs/new.md", previous_filename: "docs/old.md", status: "renamed"}]'; run
check "a rename between two names that are no input: gated" gated app
printf 'docs/new.md\0docs/old.md' >"$FIX/want.stdin"
check "  …the classifier saw both names" cmp -s "$FIX/want.stdin" "$FIX/classify.stdin"
reset; edit compare '.files = [{filename: "docs/a b~!.md", status: "added"}]'; run
check "a name with a space and punctuation, all printable ASCII: gated" gated app
reset; attest_only; edit statuses '[{context: "skeleton/local-gate", state: "success", creator: {login: "dev1"}},
    {context: "skeleton/local-gate", state: "failure", creator: {login: "dev1"}}]'; run
check "the newest skeleton/local-gate success over an older failure: gated by attest" gated attest
reset; attest_only; edit statuses '[{context: "ci/other", state: "failure", creator: {login: "x"}}] + .'; run
check "a newer status of another context, failing: gated by attest" gated attest
reset; edit commit '.commit.tree.sha = "not-a-tree"'; run
WANT_TREE='' check "an unreadable merge tree leaves the tree empty, still gated (the recorder then records nothing)" gated app
reset; edit commit 'del(.commit)'; run
WANT_TREE='' check "a merge commit answer with no tree object: still gated, tree empty" gated app
reset; E_OUTPUT=; run
check "GITHUB_OUTPUT unset: exit 0, the verdict on stdout" bash -c '[ "$1" = 0 ] && grep -qx gated=true <<<"$2"' _ "$CODE" "$OUT"

echo " refused before any API call"
reset; E_EVENT=push; run
check "the event is push: refused" refused "not a pull request"
check "  …with no API call" no_api
reset; E_APP_ID=; E_CHECK=; run
check "no source configured: refused" refused "no source"
check "  …with no API call" no_api
reset; E_APP_ID=; E_CHECK=; E_ATTEST=yes; run
check "VERDICT_ATTEST other than exactly true, no app: refused as no source" refused "no source"
reset; E_CHECK=; run
check "VERDICT_APP_ID without VERDICT_APP_CHECK: refused" refused "come together"
check "  …with no API call" no_api
reset; E_APP_ID=; run
check "VERDICT_APP_CHECK without VERDICT_APP_ID: refused" refused "come together"
reset; E_CHECK=; E_ATTEST=true; run
check "a half-configured app beside the attestation: refused whole" refused "come together"
for id in 0 012 12a 2147483648 -1 true; do
    reset; E_APP_ID=$id; run
    check "VERDICT_APP_ID '$id': refused" refused "VERDICT_APP_ID"
done
reset; E_APP_ID=2147483647; edit checks '.check_runs[0].app.id = 2147483647'; run
check "VERDICT_APP_ID 2147483647, the largest: gated" gated app
for name in 'bad;name' ' lead' 'trail ' '-dash' "$(printf 'x%.0s' {1..101})"; do
    reset; E_CHECK=$name; run
    check "VERDICT_APP_CHECK '${name:0:20}': refused" refused "VERDICT_APP_CHECK"
done
reset; E_BASE_REF=release; run
check "the base is not the default branch: refused" refused "not the default branch"
reset; E_BASE_REF=; E_DEFAULT=; run
check "no base and no default branch: refused" refused "not the default branch"
reset; E_HEAD_REPO=someone/widgets; run
check "a fork: refused" refused "another repository"
check "  …with no API call" no_api
reset; E_REPO=acme; E_HEAD_REPO=acme; run
check "a repository that is not owner/name: refused" refused "GITHUB_REPOSITORY"
reset; E_REPO=acme/..; E_HEAD_REPO=acme/..; run
check "a repository named ..: refused" refused "GITHUB_REPOSITORY"
for odd in acme/. acme/ /widgets acme/a/b 'acme/wid gets'; do
    reset; E_REPO=$odd; E_HEAD_REPO=$odd; run
    check "a repository '$odd': refused" refused "GITHUB_REPOSITORY"
    check "  …with no API call" no_api
done
reset; E_HEAD=${HEAD_SHA:0:39}; run
check "a head sha of 39 hex: refused" refused "VERDICT_HEAD_SHA"
reset; E_SHA=$(sha A); run
check "an upper-case GITHUB_SHA: refused" refused "GITHUB_SHA"
reset; E_BASE=; run
check "no VERDICT_BASE_SHA: refused" refused "VERDICT_BASE_SHA"
check "  …with no API call" no_api
reset; E_BASE=main; run
check "a VERDICT_BASE_SHA that is a branch name: refused" refused "VERDICT_BASE_SHA"
reset; E_TOKEN=; run
check "no GH_TOKEN: refused" refused "GH_TOKEN"

echo " refused on the base branch's live tip"
reset; run
check "the live tip is read from the base branch ref" called "api repos/$REPO/git/ref/heads/main"
reset; edit ref '.object.sha = $o' --arg o "$OTHER"; run
check "the live tip is not the event's base (a ready event with a stale payload base): refused" refused "base moved"
check "  ...naming the tip" has "tip $OTHER"
check "  ...before the merge commit" not_called "commits/$MERGE"
check "  ...before any compare" not_called compare
check "  ...before any check run" not_called check-runs
check "  ...before any status" not_called statuses
reset; attest_only; edit ref '.object.sha = $o' --arg o "$OTHER"; run
check "the same on the attest path: refused" refused "base moved"
check "  ...no status read" not_called statuses
reset; echo 'Server Error (HTTP 502)' >"$FIX/ref.err"; run
check "the ref read fails: refused" refused "cannot read the base branch tip"
check "  ...before the merge commit" not_called "commits/$MERGE"
reset; echo '{"message":"Not Found"}' >"$FIX/ref.json"; run
check "no object in the answer: refused" refused "cannot read the base branch tip"
reset; edit ref 'del(.object.sha)'; run
check "no object.sha: refused" refused "cannot read the base branch tip"
reset; edit ref '.object.sha = "not-hex"'; run
check "an object.sha that is not hex: refused" refused "cannot read the base branch tip"
reset; edit ref '.object.type = "tag"'; run
check "an object.type that is not commit: refused" refused "cannot read the base branch tip"
reset; echo '[]' >"$FIX/ref.json"; run
check "an answer that is a list (a prefix match): refused" refused "cannot read the base branch tip"
for bad in 'ma in' 'a..b' '-main' '/main' 'main/' 'a//b' 'ma;in' 'ma~in' 'ma%2Fin' 'ma?x'; do
    reset; E_BASE_REF=$bad; E_DEFAULT=$bad; run
    check "a base branch name '$bad': refused" refused "not a plain branch name"
    check "  ...with no API call" no_api
done
reset; E_BASE_REF=release/1.2; E_DEFAULT=release/1.2; T_REF=release/1.2 run
check "a base branch with a slash and a dot (release/1.2), tip equal to the base: gated" gated app
check "  ...its ref read unencoded" called "api repos/$REPO/git/ref/heads/release/1.2"

echo " refused on the merge commit and the compare"
reset; edit commit '.parents = [.parents[1]]'; run
check "the merge commit has one parent: refused" refused "1 parent"
reset; edit commit '.parents += [{sha: $o}]' --arg o "$OTHER"; run
check "the merge commit has three parents: refused" refused "3 parent"
check "  …before any compare" not_called compare
reset; edit commit '.parents[1].sha = $o' --arg o "$OTHER"; run
check "the merge commit's second parent is not the head: refused" refused "second parent"
reset; edit commit '.parents[0].sha = $o' --arg o "$OTHER"; run
check "the default branch advanced: the first parent is not the event's base sha: refused" refused "first parent"
check "  …before any compare" not_called compare
reset; edit commit '.sha = $o' --arg o "$OTHER"; run
check "the commit answered is not GITHUB_SHA: refused" refused "not $MERGE"
reset; echo '{}' >"$FIX/commit.json"; run
check "a merge commit answer with no parents: refused" refused "parents"
reset; edit compare '.behind_by = 1'; run
check "the head is behind its base by 1: refused" refused "behind"
reset; edit compare '.status = "diverged"'; run
check "status diverged: refused" refused "diverged"
reset; edit compare '.status = "identical" | .files = []'; run
check "status identical: refused" refused "identical"
reset; edit compare '.files = []'; run
check "0 changed files: refused" refused "0 changed files"
reset; edit compare '.files = [range(300) | {filename: "src/f\(.).py", status: "modified"}]'; run
check "300 changed files, read as truncated: refused" refused "300 changed files"
check "  …before the classifier" not_classified
reset; echo '{"status":"ahead","behind_by":0}' >"$FIX/compare.json"; run
check "a compare answer with no files list: refused" refused "compare"

echo " refused on the changed names"
reset; echo 1 >"$FIX/classify.exit"; run
check "the classifier exits 1: refused" refused "harness input"
reset; echo 2 >"$FIX/classify.exit"; run
check "the classifier exits 2: refused" refused "could not classify"
reset; rm "$SCRIPTS/harness-inputs"; run
check "no classifier beside the script: refused" refused "no classifier"
reset; edit compare '.files = [{filename: ".github/workflows/gate.yml", status: "modified"}]'; run
check "a harness input changed: refused" refused "harness input"
check "  …naming it" has ".github/workflows/gate.yml"
reset; edit compare '.files = [{filename: "docs/new.md", previous_filename: ".github/scripts/old", status: "renamed"}]'; run
check "a rename away from a harness input: refused" refused "harness input"
for name in 'docs/café.md' 'docs/a\tb.md' 'docs/a.md\n' 'docs/a\u007f.md' '' ; do
    reset; edit compare ".files = [{filename: \"$name\", status: \"added\"}]"; run
    check "a changed name '$name', not printable ASCII: refused" refused "printable ASCII"
    check "  …before the classifier" not_classified
done
reset; edit compare '.files = [{filename: "docs/new.md", previous_filename: "docs/café.md", status: "renamed"}]'; run
check "a previous name not printable ASCII: refused" refused "printable ASCII"
reset; edit compare '.files = [{filename: 7, status: "added"}]'; run
check "a changed name that is not a string: refused" refused "printable ASCII"

echo " refused on the app check"
reset; edit checks '.check_runs[0].app.id = 42'; run
check "the check comes from another app id: refused" refused "no maestro/gate check run from app $APP"
reset; edit checks '.check_runs[0].name = "maestro/gate-lite"'; run
check "a check of another name: refused" refused "no maestro/gate check run"
reset; edit checks '.check_runs = [] | .total_count = 0'; run
check "no check run at all: refused" refused "no maestro/gate check run"
reset; edit checks '.check_runs += [.check_runs[0] | .conclusion = "failure"] | .total_count = 2'; run
check "one of two matching runs failed: refused" refused "1 of 2"
reset; edit checks '.check_runs += [.check_runs[0] | .status = "in_progress" | .conclusion = null] | .total_count = 2'; run
check "one of two matching runs in progress: refused" refused "1 of 2"
reset; edit checks '.check_runs[0].conclusion = "neutral"'; run
check "the only matching run is neutral: refused" refused "1 of 1"
reset; edit checks '.check_runs[0].head_sha = $o' --arg o "$OTHER"; run
check "the matching run names another head sha: refused" refused "1 of 1"
reset; edit checks '.total_count = 101'; run
check "total_count 101, more than one page: refused" refused "101 check runs"
reset; echo '{"check_runs":[]}' >"$FIX/checks.json"; run
check "a check runs answer with no total_count: refused" refused "check runs answer"

echo " both sources on: a red source vetoes the other's green"
RED_STATUS='[{context: "skeleton/local-gate", state: "failure", creator: {login: "dev1"}}]'
reset; E_ATTEST=true; edit checks '.check_runs[0].conclusion = "failure"'; run
check "app check red, attestation green: refused" refused "answers red"
check "  …the red one named" has "1 of 1"
reset; E_ATTEST=true; edit statuses "$RED_STATUS"; run
check "app check green, the newest attestation red: refused" refused "answers red"
check "  …the red one named" has "failure, not success"
reset; E_ATTEST=true; edit statuses '[{context: "skeleton/local-gate", state: "failure", creator: {login: "dev1"}},
    {context: "skeleton/local-gate", state: "success", creator: {login: "dev1"}}]'; run
check "app check green, attestation newer red over an older green: refused" refused "answers red"
reset; E_ATTEST=true; edit checks '.check_runs[0].status = "in_progress" | .check_runs[0].conclusion = null'; run
check "app check in progress, attestation green: refused" refused "answers red"
reset; E_ATTEST=true; echo 'Server Error (HTTP 502)' >"$FIX/checks.err"; run
check "app check unreadable, attestation green: refused" refused "answers red"
reset; E_ATTEST=true; echo 'Server Error (HTTP 502)' >"$FIX/statuses.err"; run
check "attestation unreadable, app check green: refused" refused "answers red"
reset; E_ATTEST=true; echo 'Server Error (HTTP 502)' >"$FIX/perm.err"; run
check "app check green, the attestation's creator unreadable: refused" refused "answers red"
reset; E_ATTEST=true; edit checks '.check_runs = [] | .total_count = 0'; edit statuses "$RED_STATUS"; run
check "app check absent, attestation red: refused" refused "failure, not success"
reset; E_ATTEST=true; edit checks '.check_runs = [] | .total_count = 0'; echo '[]' >"$FIX/statuses.json"; run
check "both sources absent: refused" refused "no source holds"
reset; E_ATTEST=true; echo '[]' >"$FIX/statuses.json"; run
check "app check green, no attestation at all: gated by app (absent falls through)" gated app

echo " refused on the attestation"
reset; attest_only; edit statuses '[{context: "skeleton/local-gate", state: "failure", creator: {login: "dev1"}},
    {context: "skeleton/local-gate", state: "success", creator: {login: "dev1"}}]'; run
check "the newest skeleton/local-gate is failure over an older success: refused" refused "failure, not success"
check "  …and no permission read" not_called permission
reset; attest_only; edit statuses '[{context: "skeleton/local-gate", state: "pending", creator: {login: "dev1"}}]'; run
check "the newest skeleton/local-gate is pending: refused" refused "pending, not success"
reset; attest_only; echo '[{"context":"ci/other","state":"success","creator":{"login":"dev1"}}]' >"$FIX/statuses.json"; run
check "no skeleton/local-gate status: refused" refused "no skeleton/local-gate status"
reset; attest_only; edit statuses '.[0].creator.login = "github-actions[bot]"'; run
check "a status posted by a bot: refused" refused "not a user login"
check "  …and no permission read" not_called permission
while read -r role perm; do
    reset; attest_only; edit perm '.role_name = $r | .permission = $p' --arg r "$role" --arg p "$perm"; run
    check "the creator's role_name $role, permission $perm: refused" refused "permission $perm"
done <<'EOF'
triage read
read read
none none
admin read
EOF
reset; attest_only; echo '{"role_name":"write"}' >"$FIX/perm.json"; run
check "a permission answer with role_name write and no permission: refused" refused "not admin or write"
for code in 404 403; do
    reset; attest_only; echo "Not Found (HTTP $code)" >"$FIX/perm.err"; run
    check "the permission endpoint answers $code: refused" refused "cannot read the permission of dev1"
done

echo " refused on an API error, at each call"
reset; echo 'Server Error (HTTP 502)' >"$FIX/commit.err"; run
check "reading the merge commit fails: refused" refused "cannot read the merge commit"
reset; echo 'Server Error (HTTP 502)' >"$FIX/compare.err"; run
check "the compare fails: refused" refused "cannot compare"
reset; echo 'Server Error (HTTP 502)' >"$FIX/checks.err"; run
check "listing the check runs fails: refused" refused "cannot list the check runs"
reset; attest_only; echo 'Server Error (HTTP 502)' >"$FIX/statuses.err"; run
check "listing the statuses fails: refused" refused "cannot list the statuses"
reset; attest_only; echo 'Server Error (HTTP 502)' >"$FIX/perm.err"; run
check "reading the permission fails: refused" refused "cannot read the permission of dev1"
reset; attest_only; echo 'not json' >"$FIX/statuses.json"; run
check "a statuses answer that is not JSON: refused" refused "statuses answer"

echo " usage"
reset; run --bogus
check "an argument: exit 2" [ "$CODE" = 2 ]
check "  …and nothing written to GITHUB_OUTPUT" [ ! -e "$FIX/output" ]
reset; run --help
check "--help: exit 0, the contract printed" bash -c '[ "$1" = 0 ] && grep -q "VERDICT_BASE_SHA" <<<"$2"' _ "$CODE" "$OUT"
check "  …and nothing written to GITHUB_OUTPUT" [ ! -e "$FIX/output" ]
reset; run --help extra
check "--help with another argument: exit 2" [ "$CODE" = 2 ]

# The status context is spelled in two scripts (gate-verdict reads it, gate-attest writes it): one string.
verdict_ctx=$(sed -n "s/^CONTEXT='\(.*\)'.*/\1/p" "$HERE/gate-verdict")
attest_ctx=$(sed -n 's/^CONTEXT=\([^ #]*\).*/\1/p' "$HERE/gate-attest")
check "the status context is the same string in gate-verdict and gate-attest" \
    bash -c '[ -n "$1" ] && [ "$1" = "$2" ]' _ "$verdict_ctx" "$attest_ctx"

echo
echo "gate-verdict: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
