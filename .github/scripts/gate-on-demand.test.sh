#!/usr/bin/env bash
# .github/scripts/gate-on-demand against a throwaway tree (render_tags.py, render and a fixture project.json) and a
# logging fake `gh` on the PATH. No network, no real token, no sleep. Every call runs under `env -i`. Bash 3.2 safe.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

tree=$tmp/tree
mkdir -p "$tmp/bin" "$tmp/home" "$tree/.skeleton" "$tree/.github/scripts" "$tmp/fx"
cp "$root/.skeleton/render" "$tree/.skeleton/render"
cp "$root"/.skeleton/render_*.py "$tree/.skeleton/"
cp "$here/gate-on-demand" "$tree/.github/scripts/gate-on-demand" 2> /dev/null
script=$tree/.github/scripts/gate-on-demand
FX=$tmp/fx
GHLOG=$tmp/ghlog
OUTF=$tmp/gh_output
: > "$GHLOG"

# A fake gh: logs every call, refuses (exit 2, logged `unpinned`) one without --hostname github.com. A GET answers
# from $FX, named after the repos/... path with every non-alphanumeric turned into _; a POST logs and exits
# FAKE_POST_RC.
cat > "$tmp/bin/gh" <<'F'
#!/bin/sh
echo "$*" >> "$FAKE_GH_LOG"
case " $* " in *" --hostname github.com "*) ;; *) echo unpinned >> "$FAKE_GH_LOG"; exit 2 ;; esac
[ "$1" = api ] || exit 2
path=""
post=""
for a; do
  case $a in repos/*) path=$a ;; esac
  [ "$a" = POST ] && post=1
done
if [ -n "$post" ]; then exit "${FAKE_POST_RC:-0}"; fi
f="$FX/$(printf %s "$path" | tr -c A-Za-z0-9 _)"
[ -f "$f" ] && { cat "$f"; exit 0; }
exit 1
F
chmod +x "$tmp/bin/gh"

fails=0
pass=0
fail() { fails=$((fails + 1)); echo "FAIL: $1" >&2; }

REPO=acme/app
SHA=0123456789abcdef0123456789abcdef01234567
OTHER=fedcba9876543210fedcba9876543210fedcba98
GOOD_DECL='{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["production"], "required_jobs": ["tag verdict"], "skip_default_branch_push": true, "skip_pull_requests": true}}'
decl() { printf '%s\n' "$1" > "$tree/.skeleton/project.json"; }
# pr_fx <number> <state> <base repo> <base ref> <sha>: the pull request answer.
pr_fx() {
  printf '{"state": "%s", "base": {"ref": "%s", "repo": {"full_name": "%s"}}, "head": {"sha": "%s"}}\n' "$2" "$4" "$3" "$5" \
    > "$FX/$(printf %s "repos/$REPO/pulls/$1" | tr -c A-Za-z0-9 _)"
}
reset() { : > "$GHLOG"; : > "$OUTF"; rm -f "$FX"/*; decl "$GOOD_DECL"; }
# run <var=val...> -- <args>: the script in the throwaway tree, clean environment.
run() {
  local e=()
  while [[ $1 != -- ]]; do e+=("$1"); shift; done
  shift
  (cd "$tree" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp/home" "FAKE_GH_LOG=$GHLOG" "FX=$FX" "${e[@]}" bash "$script" "$@")
}
RES=(GATE_ON_DEMAND_PR=7 DEFAULT_BRANCH=main GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main "GITHUB_OUTPUT=$OUTF")
POST=(RESOLVE_RESULT=success HARNESS_RESULT=success MAKE_ALL_RESULT=success "TESTED_SHA=$SHA" PR_NUMBER=7 DEFAULT_BRANCH=main
  GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_SERVER_URL=https://github.com GITHUB_RUN_ID=555)
# expect <name> <rc> <cmd...>: the command's exit code.
expect() {
  local n=$1 want=$2 rc
  shift 2
  "$@" > /dev/null 2> "$tmp/err"
  rc=$?
  if [[ $rc -ne $want ]]; then fail "$n: expected exit $want, got $rc"; else pass=$((pass + 1)); fi
}
nocalls() { [[ ! -s $GHLOG ]] || fail "$1: gh was called"; }
nopost() { ! grep -q -- ' POST ' "$GHLOG" || fail "$1: a POST was made"; }
rv() { run "${RES[@]}" "$@" -- resolve; }
ps() { run "${POST[@]}" "$@" -- post; }

# ---- usage ----
reset
expect "no subcommand" 2 run "${RES[@]}" --
expect "unknown subcommand" 2 run "${RES[@]}" -- frobnicate
expect "resolve without GH_TOKEN" 2 run GATE_ON_DEMAND_PR=7 DEFAULT_BRANCH=main "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main "GITHUB_OUTPUT=$OUTF" -- resolve
expect "resolve without GITHUB_OUTPUT" 2 run GATE_ON_DEMAND_PR=7 DEFAULT_BRANCH=main GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main -- resolve
expect "post without GH_TOKEN" 2 run RESOLVE_RESULT=success HARNESS_RESULT=success MAKE_ALL_RESULT=success "TESTED_SHA=$SHA" PR_NUMBER=7 DEFAULT_BRANCH=main "GITHUB_REPOSITORY=$REPO" GITHUB_SERVER_URL=https://github.com GITHUB_RUN_ID=555 -- post
nocalls usage

# ---- resolve: refused before any gh call ----
reset
expect "resolve, wrong ref" 1 rv GITHUB_REF=refs/heads/feature
expect "resolve, tag ref" 1 rv GITHUB_REF=refs/tags/main
nocalls "wrong ref"
for bad in 0 01 1a 12345678901 -1 ' 7' ''; do
  expect "resolve, input '$bad'" 1 rv "GATE_ON_DEMAND_PR=$bad"
done
nocalls "bad input"
expect "resolve, input unset" 1 run DEFAULT_BRANCH=main GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main "GITHUB_OUTPUT=$OUTF" -- resolve
nocalls "unset input"
decl '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
expect "resolve, no block" 1 rv
decl "${GOOD_DECL/\"skip_pull_requests\": true/\"skip_pull_requests\": false}"
expect "resolve, skip_pull_requests false" 1 rv
decl "${GOOD_DECL/\"skip_default_branch_push\": true, /}"
expect "resolve, invalid declaration" 1 rv
rm -f "$tree/.skeleton/project.json"
expect "resolve, no project.json" 1 rv
nocalls "declaration"
[[ ! -s $OUTF ]] || fail "refusals wrote GITHUB_OUTPUT"

# ---- resolve: the pull request ----
reset
pr_fx 7 closed "$REPO" main "$SHA"; expect "resolve, closed" 1 rv
pr_fx 7 open other/app main "$SHA"; expect "resolve, another base repository" 1 rv
pr_fx 7 open "$REPO" release "$SHA"; expect "resolve, another base ref" 1 rv
pr_fx 7 open "$REPO" main "${SHA:0:7}"; expect "resolve, short sha" 1 rv
pr_fx 7 open "$REPO" main "$(printf %s "$SHA" | tr a-f A-F)"; expect "resolve, uppercase sha" 1 rv
rm -f "$FX"/*; expect "resolve, pull request unreadable" 1 rv
[[ ! -s $OUTF ]] || fail "refusals wrote GITHUB_OUTPUT"
pr_fx 7 open "$REPO" main "$SHA"
: > "$OUTF"
: > "$GHLOG"
expect "resolve, green" 0 rv
[[ $(grep -c '^number=7$' "$OUTF") -eq 1 && $(grep -c "^sha=$SHA\$" "$OUTF") -eq 1 && $(wc -l < "$OUTF") -eq 2 ]] \
  || fail "resolve, green: GITHUB_OUTPUT is not number= and sha= once each"
[[ $(grep -c . "$GHLOG") -eq 1 ]] || fail "resolve, green: more than one gh call"

# ---- post: withheld on any result but success ----
reset
for v in RESOLVE_RESULT HARNESS_RESULT MAKE_ALL_RESULT; do
  for bad in failure skipped cancelled ''; do
    pr_fx 7 open "$REPO" main "$SHA"
    expect "post, $v=$bad" 1 ps "$v=$bad"
  done
done
nopost "results"
nocalls "results"
# ---- post: the pull request moved ----
pr_fx 7 open "$REPO" main "$OTHER"; expect "post, moved head" 1 ps
pr_fx 7 closed "$REPO" main "$SHA"; expect "post, closed" 1 ps
pr_fx 7 open "$REPO" release "$SHA"; expect "post, retargeted base ref" 1 ps
pr_fx 7 open other/app main "$SHA"; expect "post, another base repository" 1 ps
rm -f "$FX"/*; expect "post, pull request unreadable" 1 ps
expect "post, bad PR_NUMBER" 1 ps PR_NUMBER=0
expect "post, bad TESTED_SHA" 1 ps TESTED_SHA=abc
expect "post, empty TESTED_SHA" 1 ps TESTED_SHA=
expect "post, bad run id" 1 ps GITHUB_RUN_ID=5a
nopost "moved"
# ---- post: a refused POST, then the green path ----
pr_fx 7 open "$REPO" main "$SHA"
expect "post, refused POST" 1 ps FAKE_POST_RC=1
: > "$GHLOG"
expect "post, green" 0 ps
[[ $(grep -c -- ' POST ' "$GHLOG") -eq 1 ]] || fail "post, green: not exactly one POST"
post_line=$(grep -- ' POST ' "$GHLOG")
case $post_line in *"repos/$REPO/statuses/$SHA "*) ;; *) fail "post, green: wrong statuses path" ;; esac
for f in state=success context=skeleton/local-gate "description=make all passed in GitHub Actions (gate on demand)" \
  "target_url=https://github.com/$REPO/actions/runs/555"; do
  case $post_line in *"$f"*) ;; *) fail "post, green: missing field $f" ;; esac
done
case $post_line in *"-X POST"*) ;; *) fail "post, green: no -X POST" ;; esac
grep -q 'tok' "$GHLOG" && fail "the token reached a gh argument"

# ---- invariants ----
fx="state=fail"
fx="$fx""ure"
! grep -q -- "$fx" "$script" || fail "the script holds a failure state literal"
! grep -q -- "$fx" "$GHLOG" || fail "a failure state was sent"
ctx=$(sed -n 's/^CONTEXT=//p' "$script")
want=$(sed -n 's/^CONTEXT=//p' "$here/gate-attest")
[[ -n $ctx && $ctx == "$want" ]] || fail "CONTEXT differs from gate-attest's"
! grep -q unpinned "$GHLOG" || fail "an unpinned gh call"
[[ -x $script ]] || fail "the script is not executable"
[[ $(head -1 "$script") == '#!/usr/bin/env bash' ]] || fail "wrong shebang"

echo "gate-on-demand.test.sh: $pass checks passed, $fails failed"
[[ $fails -eq 0 ]]
