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
# from $FX (a --jq filter is applied to a JSON object fixture), named after the repos/... path with every non-alphanumeric turned into _; a POST logs and exits
# FAKE_POST_RC. A set FAKE_GET_RC makes a GET answer a 403 error body and exit with it.
cat > "$tmp/bin/gh" <<'F'
#!/bin/sh
echo "$*" >> "$FAKE_GH_LOG"
case " $* " in *" --hostname github.com "*) ;; *) echo unpinned >> "$FAKE_GH_LOG"; exit 2 ;; esac
[ "$1" = api ] || exit 2
path=""
post=""
jqf=""
prev=""
for a; do
  case $a in repos/*) path=$a ;; esac
  [ "$a" = POST ] && post=1
  [ "$prev" = --jq ] && jqf=$a
  prev=$a
done
if [ -n "$post" ]; then exit "${FAKE_POST_RC:-0}"; fi
if [ -n "${FAKE_GET_RC:-}" ]; then echo '{"message": "Forbidden", "status": "403"}'; exit "$FAKE_GET_RC"; fi
f="$FX/$(printf %s "$path" | tr -c A-Za-z0-9 _)"
# a --jq filter applies to a JSON object answer, as the real gh does; any other fixture is the printed answer
if [ -f "$f" ]; then
  if [ -n "$jqf" ] && [ "$(head -c1 "$f")" = "{" ]; then jq -r "$jqf" "$f"; exit $?; fi
  cat "$f"; exit 0
fi
exit 1
F
chmod +x "$tmp/bin/gh"

fails=0
pass=0
fresh() { : > "$GHLOG"; : > "$OUTF"; }
nl=$'\n'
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
# The on-demand workflow's text at the default branch's commit: without and with the `packages: read` grant.
WF_PLAIN=$'name: gate on demand\njobs:\n  gate:\n    permissions:\n      contents: read\n'
WF_GRANT=$'name: gate on demand\njobs:\n  gate:\n    permissions:\n      contents: read\n      packages: read\n'
BASEWF=$WF_PLAIN
fx_path() { printf %s "repos/$REPO/contents/$WF?ref=$1" | tr -c A-Za-z0-9 _; }
# blob_fx <ref> <answer>: for the head, what the contents API's `--jq .sha` prints for the on-demand workflow at <ref>
# (the fake gh applies --jq to a JSON object fixture, so a bare printed answer is stored as it is). For the default branch's commit the run reads the
# whole answer, so the fixture is {"sha": <answer>, "content": <base64 of $BASEWF>}; basefx_raw writes any answer.
# A ref with no fixture is a failed read (exit 1).
blob_fx() {
  if [[ $1 == "$DEFAULT_SHA" ]]; then
    jq -n --arg s "$2" --arg c "$(printf %s "$BASEWF" | base64)" '{sha: $s, content: $c}' > "$FX/$(fx_path "$1")"
  else
    printf '%s\n' "$2" > "$FX/$(fx_path "$1")"
  fi
}
basefx_raw() { printf '%s\n' "$1" > "$FX/$(fx_path "$DEFAULT_SHA")"; }
base_rm() { rm -f "$FX/$(fx_path "$DEFAULT_SHA")"; }
# same_blobs: the default branch's commit and the head both hold the one blob.
same_blobs() { blob_fx "$DEFAULT_SHA" "$BLOB"; blob_fx "$SHA" "$BLOB"; }
reset() { : > "$GHLOG"; : > "$OUTF"; rm -f "$FX"/*; decl "$GOOD_DECL"; BASEWF=$WF_PLAIN; blob_fx "$DEFAULT_SHA" "$BLOB"; }
# run <var=val...> -- <args>: the script in the throwaway tree, clean environment.
run() {
  local e=()
  while [[ $1 != -- ]]; do e+=("$1"); shift; done
  shift
  (cd "$tree" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp/home" "FAKE_GH_LOG=$GHLOG" "FX=$FX" "${e[@]}" bash "$script" "$@")
}
DEFAULT_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
BLOB=1111111111111111111111111111111111111111
WF=.github/workflows/gate-on-demand.yml
RES=(GATE_ON_DEMAND_PR=7 DEFAULT_BRANCH=main GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main "GITHUB_OUTPUT=$OUTF" "GITHUB_SHA=$DEFAULT_SHA")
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
expect "resolve, input unset" 1 run DEFAULT_BRANCH=main GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main "GITHUB_SHA=$DEFAULT_SHA" "GITHUB_OUTPUT=$OUTF" -- resolve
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
rm -f "$FX"/*; blob_fx "$DEFAULT_SHA" "$BLOB"; expect "resolve, pull request unreadable" 1 rv
[[ ! -s $OUTF ]] || fail "refusals wrote GITHUB_OUTPUT"
pr_fx 7 open "$REPO" main "$SHA"
same_blobs
: > "$OUTF"
: > "$GHLOG"
expect "resolve, green" 0 rv
[[ $(grep -c '^number=7$' "$OUTF") -eq 1 && $(grep -c "^sha=$SHA\$" "$OUTF") -eq 1 && $(wc -l < "$OUTF") -eq 2 ]] \
  || fail "resolve, green: GITHUB_OUTPUT is not number= and sha= once each"
[[ $(grep -c . "$GHLOG") -eq 3 ]] || fail "resolve, green: not one pull request read and two contents reads"
[[ $(grep -c "/pulls/7\$" "$GHLOG") -eq 1 ]] || fail "resolve, green: the pull request is not read exactly once"
[[ $(sed -n 1p "$GHLOG") == *"contents/$WF?ref=$DEFAULT_SHA"* && $(sed -n 2p "$GHLOG") == *"/pulls/7" && $(sed -n 3p "$GHLOG") == *"contents/$WF?ref=$SHA "* ]] \
  || fail "resolve, green: the reads are not the default branch's workflow, the pull request, then the head's workflow"
grep -q -- '--jq .sha' "$GHLOG" || fail "resolve, green: the head's blob id is not read through --jq .sha"

# ---- resolve: the on-demand workflow of the head is the default branch's ----
reset; pr_fx 7 open "$REPO" main "$SHA"
blob_fx "$DEFAULT_SHA" "$BLOB"; blob_fx "$SHA" "$OTHER"
expect "resolve, workflow differs" 1 rv
grep -q 'changes the on-demand workflow' "$tmp/err" || fail "resolve, workflow differs: the reason does not name the on-demand workflow"
grep -q 'needs the local gate' "$tmp/err" || fail "resolve, workflow differs: the reason does not name the local gate"
[[ ! -s $OUTF ]] || fail "resolve, workflow differs: wrote GITHUB_OUTPUT"
reset; pr_fx 7 open "$REPO" main "$SHA"; blob_fx "$DEFAULT_SHA" "$BLOB"
expect "resolve, head's workflow missing (404)" 1 rv
[[ ! -s $OUTF ]] || fail "resolve, head's workflow missing: wrote GITHUB_OUTPUT"
reset; pr_fx 7 open "$REPO" main "$SHA"; base_rm; blob_fx "$SHA" "$BLOB"
expect "resolve, default branch's read failing" 1 rv
[[ ! -s $OUTF ]] || fail "resolve, default branch's read failing: wrote GITHUB_OUTPUT"
for bad in '' 'null' "${BLOB:0:39}" "${BLOB}0" "$(printf %s "$BLOB" | tr 1 A)" '[{"sha": "x"}]'; do
  reset; pr_fx 7 open "$REPO" main "$SHA"; blob_fx "$DEFAULT_SHA" "$bad"; blob_fx "$SHA" "$bad"
  expect "resolve, malformed blob '$bad' on both" 1 rv
  reset; pr_fx 7 open "$REPO" main "$SHA"; blob_fx "$DEFAULT_SHA" "$bad"; blob_fx "$SHA" "$BLOB"
  expect "resolve, malformed blob '$bad' on the default branch's" 1 rv
  reset; pr_fx 7 open "$REPO" main "$SHA"; blob_fx "$DEFAULT_SHA" "$BLOB"; blob_fx "$SHA" "$bad"
  expect "resolve, malformed blob '$bad' on the head's" 1 rv
  [[ ! -s $OUTF ]] || fail "resolve, malformed blob '$bad': wrote GITHUB_OUTPUT"
done
reset; pr_fx 7 open "$REPO" main "$SHA"; same_blobs
expect "resolve, GITHUB_SHA missing" 2 run DEFAULT_BRANCH=main GH_TOKEN=tok "GITHUB_REPOSITORY=$REPO" GITHUB_REF=refs/heads/main "GITHUB_OUTPUT=$OUTF" GATE_ON_DEMAND_PR=7 -- resolve
nocalls "GITHUB_SHA missing"
for bad in "${DEFAULT_SHA:0:39}" "$(printf %s "$DEFAULT_SHA" | tr a A)" "${DEFAULT_SHA}0" "$DEFAULT_SHA$nl" 'main'; do
  fresh
  expect "resolve, GITHUB_SHA '$bad'" 1 rv "GITHUB_SHA=$bad"
  nocalls "resolve, GITHUB_SHA '$bad'"
  [[ ! -s $OUTF ]] || fail "resolve, GITHUB_SHA '$bad': wrote GITHUB_OUTPUT"
done
# no contents call before the earlier checks pass: a closed pull request is read once and nothing else
reset; pr_fx 7 closed "$REPO" main "$SHA"; same_blobs
expect "resolve, closed, no contents read" 1 rv
[[ $(grep -c . "$GHLOG") -eq 2 && $(grep -c "ref=$SHA" "$GHLOG") -eq 0 ]] || fail "resolve, closed: a head's contents call followed a refused pull request"
reset; pr_fx 7 open "$REPO" main "${SHA:0:7}"; same_blobs
expect "resolve, short head sha, no contents read" 1 rv
[[ $(grep -c . "$GHLOG") -eq 2 && $(grep -c "ref=${SHA:0:7}" "$GHLOG") -eq 0 ]] || fail "resolve, short head sha: a head's contents call followed a refused head"

# ---- resolve: a fork's head, when the project accepted the packages token ----
# head_fx <number> <head repository: owner/name, or null> <sha>: a pull request answer with its head repository.
head_fx() {
  local repo=null
  [[ $2 == null ]] || repo="{\"full_name\": \"$2\"}"
  printf '{"state": "open", "base": {"ref": "main", "repo": {"full_name": "%s"}}, "head": {"sha": "%s", "repo": %s}}\n' "$REPO" "$3" "$repo" \
    > "$FX/$(printf %s "repos/$REPO/pulls/$1" | tr -c A-Za-z0-9 _)"
}
TOKEN_DECL='{"version": 3, "toolchain": {"profiles": {"base": [{"run": ["npm ci"], "packages_token": true}]}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["production"], "required_jobs": ["tag verdict"], "skip_default_branch_push": true, "skip_pull_requests": true, "on_demand_packages_token": true}}'
GRANTED_RESET() { reset; decl "$TOKEN_DECL"; BASEWF=$WF_GRANT; }
GRANTED_RESET; head_fx 7 other/app "$SHA"; same_blobs; : > "$GHLOG"
expect "resolve, token accepted, a fork's head" 1 rv
grep -q 'local gate' "$tmp/err" && grep -q 'fork' "$tmp/err" || fail "resolve, a fork's head: the line does not name the fork and the local gate"
[[ $(grep -c . "$GHLOG") -eq 2 && $(sed -n 1p "$GHLOG") == *"contents/$WF?ref=$DEFAULT_SHA"* && $(sed -n 2p "$GHLOG") == *"/pulls/7" ]] \
  || fail "resolve, a fork's head: not exactly the base workflow read then the pull request read (no read of the head's content)"
[[ ! -s $OUTF ]] || fail "resolve, a fork's head: wrote GITHUB_OUTPUT"
GRANTED_RESET; head_fx 7 null "$SHA"; same_blobs; : > "$GHLOG"
expect "resolve, token accepted, a null head repository" 1 rv
[[ $(grep -c . "$GHLOG") -eq 2 && $(grep -c "ref=$SHA" "$GHLOG") -eq 0 && ! -s $OUTF ]] || fail "resolve, a null head repository: a head's contents call or an output followed"
GRANTED_RESET; pr_fx 7 open "$REPO" main "$SHA"; same_blobs
expect "resolve, token accepted, a head with no repository field" 1 rv
GRANTED_RESET; head_fx 7 "$REPO" "$SHA"; same_blobs
expect "resolve, token accepted, a same-repository head (must remain allowed)" 0 rv
[[ $(grep -c '^number=7$' "$OUTF") -eq 1 && $(grep -c "^sha=$SHA\$" "$OUTF") -eq 1 ]] || fail "resolve, same-repository head: no number= and sha="
reset; head_fx 7 other/app "$SHA"; same_blobs
expect "resolve, no token key, a fork's head resolves as today (must remain allowed)" 0 rv
[[ $(grep -c "^sha=$SHA\$" "$OUTF") -eq 1 ]] || fail "resolve, no token key, a fork's head: no sha="
reset; head_fx 7 null "$SHA"; same_blobs
expect "resolve, no token key, a null head repository resolves as today (must remain allowed)" 0 rv

# ---- resolve: the grant is read from the executing workflow, and must agree with the declaration ----
drift() { grep -q 'drift' "$tmp/err" && grep -q 'make skeleton-render' "$tmp/err"; }
reset; BASEWF=$WF_GRANT; head_fx 7 other/app "$SHA"; same_blobs; : > "$GHLOG"
expect "resolve, workflow grants, declaration off, a fork's head" 1 rv
drift || fail "resolve, grant without declaration, fork: the line does not name the drift and make skeleton-render"
[[ $(grep -c . "$GHLOG") -eq 1 && ! -s $OUTF ]] || fail "resolve, grant without declaration, fork: a call after the base read, or an output"
reset; BASEWF=$WF_GRANT; head_fx 7 "$REPO" "$SHA"; same_blobs; : > "$GHLOG"
expect "resolve, workflow grants, declaration off, a same-repository head (drift refuses everything)" 1 rv
drift || fail "resolve, grant without declaration, same repository: the line does not name the drift"
[[ $(grep -c . "$GHLOG") -eq 1 && ! -s $OUTF ]] || fail "resolve, grant without declaration, same repository: a call after the base read, or an output"
GRANTED_RESET; BASEWF=$WF_PLAIN; head_fx 7 "$REPO" "$SHA"; same_blobs; : > "$GHLOG"
expect "resolve, declaration on, workflow not granting" 1 rv
drift || fail "resolve, declaration without grant: the line does not name the drift"
[[ $(grep -c . "$GHLOG") -eq 1 && ! -s $OUTF ]] || fail "resolve, declaration without grant: a call after the base read, or an output"
for bad in '' 'null' 'not base64 !!!'; do
  reset; head_fx 7 "$REPO" "$SHA"; same_blobs
  jq -n --arg s "$BLOB" --arg c "$bad" '{sha: $s, content: $c}' > "$FX/$(fx_path "$DEFAULT_SHA")"
  expect "resolve, workflow content '$bad'" 1 rv
  grep -q 'could not be read' "$tmp/err" || fail "resolve, workflow content '$bad': the line does not say the workflow could not be read"
  [[ ! -s $OUTF ]] || fail "resolve, workflow content '$bad': wrote GITHUB_OUTPUT"
done
reset; head_fx 7 "$REPO" "$SHA"; same_blobs
jq -n --arg s "$BLOB" '{sha: $s}' > "$FX/$(fx_path "$DEFAULT_SHA")"
expect "resolve, workflow content missing" 1 rv
grep -q 'could not be read' "$tmp/err" || fail "resolve, workflow content missing: the line does not say the workflow could not be read"
# both on: a same-repository head resolves, a fork's head is refused
GRANTED_RESET; head_fx 7 "$REPO" "$SHA"; same_blobs
expect "resolve, declaration on and workflow granting, a same-repository head (must remain allowed)" 0 rv
[[ $(grep -c "^sha=$SHA\$" "$OUTF") -eq 1 ]] || fail "resolve, both on, same repository: no sha="
GRANTED_RESET; head_fx 7 other/app "$SHA"; same_blobs
expect "resolve, declaration on and workflow granting, a fork's head" 1 rv
# both off: a fork's head resolves as today
reset; head_fx 7 other/app "$SHA"; same_blobs
expect "resolve, declaration off and workflow not granting, a fork's head (must remain allowed)" 0 rv
# a wrapped (multi-line) base64 content decodes
reset; head_fx 7 "$REPO" "$SHA"; same_blobs
jq -n --arg s "$BLOB" --arg c "$(printf %s "$WF_PLAIN" | base64 | fold -w 8)" '{sha: $s, content: $c}' > "$FX/$(fx_path "$DEFAULT_SHA")"
expect "resolve, wrapped base64 content (must remain allowed)" 0 rv
# the grant is a job's permission entry, at the six spaces the renderer writes it: a step's script line sits deeper
WF_DEEP=$'name: gate on demand\njobs:\n  gate:\n    steps:\n      - run: |\n          cat > p.yml <<EOT\n            packages: read\n          EOT\n'
reset; BASEWF=$WF_DEEP; head_fx 7 other/app "$SHA"; same_blobs
expect "resolve, 'packages: read' only in a step's script, declaration off, a fork's head (must remain allowed)" 0 rv
[[ $(grep -c "^sha=$SHA\$" "$OUTF") -eq 1 ]] || fail "resolve, packages line in a script: no sha="
GRANTED_RESET; BASEWF=$WF_GRANT; head_fx 7 "$REPO" "$SHA"; same_blobs
expect "resolve, six-space grant, declaration on, a same-repository head" 0 rv
reset; BASEWF=$WF_GRANT; head_fx 7 "$REPO" "$SHA"; same_blobs
expect "resolve, six-space grant, declaration off" 1 rv
drift || fail "resolve, six-space grant, declaration off: not the drift line"
GRANTED_RESET; BASEWF=$WF_DEEP; head_fx 7 "$REPO" "$SHA"; same_blobs
expect "resolve, deep packages line only, declaration on" 1 rv
drift || fail "resolve, deep packages line only, declaration on: not the drift line"
# a grant the renderer would never spell this way still counts as a grant: unknown reads as granted, never as absent
for odd in '      packages: read ' '      packages: "read"' '      packages: read # why' '      packages: write' \
           '      "packages": read' '    permissions: {contents: read, packages: read}' '  packages: read'; do
  reset; BASEWF=$'name: gate on demand\njobs:\n  gate:\n    permissions:\n'"$odd"$'\n'; head_fx 7 other/app "$SHA"; same_blobs
  expect "resolve, a grant spelled '$odd', declaration off, a fork's head" 1 rv
  drift || fail "resolve, a grant spelled '$odd': not the drift line"
  [[ ! -s $OUTF ]] || fail "resolve, a grant spelled '$odd': wrote GITHUB_OUTPUT"
done
# a decoder that fails after a valid prefix refuses, whatever it printed before failing
good64=$(printf %s "$WF_PLAIN" | base64 | tr -d '\n')
for tail in '!!!!' '=' 'A' 'AAA' '@'; do
  reset; head_fx 7 "$REPO" "$SHA"; same_blobs
  jq -n --arg s "$BLOB" --arg c "$good64$tail" '{sha: $s, content: $c}' > "$FX/$(fx_path "$DEFAULT_SHA")"
  expect "resolve, valid base64 prefix then '$tail'" 1 rv
  grep -q 'could not be read' "$tmp/err" || fail "resolve, valid prefix then '$tail': not 'could not be read' ($(cat "$tmp/err"))"
  [[ ! -s $OUTF ]] || fail "resolve, valid prefix then '$tail': wrote GITHUB_OUTPUT"
done
# the declaration's key must be exactly true or false: a reader answering anything else is refused
real_reader=$tree/.skeleton/render_tags.py
cp "$real_reader" "$tmp/render_tags.real"
for val in '"maybe"' '1' 'None' '[]' '"true"' '"false"'; do
  printf 'import json\nprint(json.dumps({"skip_pull_requests": True, "on_demand_packages_token": %s}))\n' "$val" > "$real_reader"
  reset; head_fx 7 "$REPO" "$SHA"; same_blobs; : > "$GHLOG"
  expect "resolve, declaration key is $val" 1 rv
  grep -q 'neither true nor false' "$tmp/err" || fail "resolve, declaration key $val: the refusal line is not 'neither true nor false' ($(cat "$tmp/err"))"
  [[ ! -s $OUTF ]] || fail "resolve, declaration key $val: wrote GITHUB_OUTPUT"
done
printf 'import json\nprint(json.dumps({"skip_pull_requests": True, "on_demand_packages_token": False}))\n' > "$real_reader"
reset; head_fx 7 "$REPO" "$SHA"; same_blobs
expect "resolve, declaration key literally false (must remain allowed)" 0 rv
cp "$tmp/render_tags.real" "$real_reader"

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
# The message names the job whose result failed, never an env var name
for pair in "RESOLVE_RESULT:resolve" "HARNESS_RESULT:make harness" "MAKE_ALL_RESULT:make all"; do
  v=${pair%%:*}; job=${pair##*:}
  pr_fx 7 open "$REPO" main "$SHA"
  expect "post, $v=failure names the $job job" 1 ps "$v=failure"
  grep -q "the $job job did not succeed" "$tmp/err" || fail "post, $v=failure: stderr does not name the $job job: $(cat "$tmp/err")"
  grep -q "_RESULT" "$tmp/err" && fail "post, $v=failure: stderr leaks the variable name"
done
# make all is an aggregator on a sharded run: its message points at the failed shard, the others' do not
pr_fx 7 open "$REPO" main "$SHA"; expect "post, MAKE_ALL_RESULT=failure points at the shard" 1 ps MAKE_ALL_RESULT=failure
grep -q "gate-shard" "$tmp/err" || fail "post, MAKE_ALL_RESULT=failure: no pointer to the gate-shard job: $(cat "$tmp/err")"
pr_fx 7 open "$REPO" main "$SHA"; expect "post, RESOLVE_RESULT=failure carries no shard hint" 1 ps RESOLVE_RESULT=failure
grep -q "gate-shard" "$tmp/err" && fail "post, RESOLVE_RESULT=failure: a shard hint on a job that has none"
nopost "named results"
# hint is assigned in cmd_post's loop: declared local, so it never leaks into the shell that sourced the script
local_line=$(awk '/^cmd_post\(\)/{f=1} f&&/^  local /{print; exit}' "$here/gate-on-demand")
grep -qw hint <<< "$local_line" \
  || fail "cmd_post: hint is assigned but not declared in its local line"
# must remain allowed: every job green posts
pr_fx 7 open "$REPO" main "$SHA"; expect "post, every job green (must remain allowed)" 0 ps
grep -q ' POST ' "$GHLOG" || fail "post, every job green: no POST made"
: > "$GHLOG"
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

# ---- refusals pinned one by one: each case fails when its check is removed ----
# raw_pr <number> <body>: the pull request answer, byte for byte (printf %s, no trailing newline added).
raw_pr() { printf %s "$2" > "$FX/$(printf %s "repos/$REPO/pulls/$1" | tr -c A-Za-z0-9 _)"; }
# no_err_body <name>: a refusal says nothing of the response body.
no_err_body() { ! grep -q Forbidden "$tmp/err" || fail "$1: the response body reached stderr"; }
GOOD_PR='{"state": "open", "base": {"ref": "main", "repo": {"full_name": "acme/app"}}, "head": {"sha": "'$SHA'"}}'
reset

# GITHUB_REPOSITORY malformed: refused before any gh call, in both subcommands
for bad in acme acme/app/extra 'ac me/app' 'acme/ap p' '/app' 'acme/' ".acme/app" "acme/.." "acme/." "acme/app$nl"; do
  fresh; pr_fx 7 open "$REPO" main "$SHA"
  expect "resolve, repository '$bad'" 1 rv "GITHUB_REPOSITORY=$bad"
  nocalls "resolve, repository '$bad'"
  [[ ! -s $OUTF ]] || fail "resolve, repository '$bad': wrote GITHUB_OUTPUT"
  expect "post, repository '$bad'" 1 ps "GITHUB_REPOSITORY=$bad"
  nocalls "post, repository '$bad'"
  nopost "post, repository '$bad'"
done

# GITHUB_SERVER_URL malformed: refused, no POST; empty is a missing variable (2)
for bad in http://github.com https://github.com/path https://github.com/ https://github.com:80a 'https://git hub.com' \
  "https://github.com$nl" https:// github.com; do
  fresh; pr_fx 7 open "$REPO" main "$SHA"
  expect "post, server url '$bad'" 1 ps "GITHUB_SERVER_URL=$bad"
  nopost "post, server url '$bad'"
done
fresh; expect "post, empty server url" 2 ps GITHUB_SERVER_URL=
nocalls "empty server url"

# GITHUB_RUN_ID not digits: refused, no POST; empty is a missing variable (2)
for bad in abc 5.5 ' 5' '5 5' -1 "55$nl" 0x1f; do
  fresh; pr_fx 7 open "$REPO" main "$SHA"
  expect "post, run id '$bad'" 1 ps "GITHUB_RUN_ID=$bad"
  nopost "post, run id '$bad'"
done
fresh; expect "post, empty run id" 2 ps GITHUB_RUN_ID=
nocalls "empty run id"

# A result with whitespace is not success: exit 1, no gh call, no POST
for v in RESOLVE_RESULT HARNESS_RESULT MAKE_ALL_RESULT; do
  for bad in 'success ' ' success' "success$nl" "${nl}success" Success; do
    fresh; pr_fx 7 open "$REPO" main "$SHA"
    expect "post, $v='$bad'" 1 ps "$v=$bad"
    nocalls "post, $v='$bad'"
    nopost "post, $v='$bad'"
  done
done

# Inputs with a trailing newline, a leading space or an uppercase SHA: refused before any gh call
for bad in "7$nl" ' 7' "${nl}7" '7 '; do
  fresh; pr_fx 7 open "$REPO" main "$SHA"
  expect "resolve, input '$bad'" 1 rv "GATE_ON_DEMAND_PR=$bad"
  nocalls "resolve, input '$bad'"
  [[ ! -s $OUTF ]] || fail "resolve, input '$bad': wrote GITHUB_OUTPUT"
  expect "post, PR_NUMBER '$bad'" 1 ps "PR_NUMBER=$bad"
  nocalls "post, PR_NUMBER '$bad'"
  nopost "post, PR_NUMBER '$bad'"
done
for bad in "$SHA$nl" " $SHA" "$SHA " "$(printf %s "$SHA" | tr a-f A-F)" "${SHA}0" "${SHA:0:39}"; do
  fresh; pr_fx 7 open "$REPO" main "$SHA"
  expect "post, TESTED_SHA '$bad'" 1 ps "TESTED_SHA=$bad"
  nocalls "post, TESTED_SHA '$bad'"
  nopost "post, TESTED_SHA '$bad'"
done

# A malformed pull request answer, byte for byte: nothing written, nothing posted
for body in '' 'not json' '[]' '"open"' 'null' \
  '{"state": "open", "base": {"ref": "main", "repo": {"full_name": "acme/app"}}}' \
  '{"state": "open", "base": {"ref": "main", "repo": {"full_name": "acme/app"}}, "head": {"sha": 7}}' \
  "$GOOD_PR$nl$GOOD_PR" "$GOOD_PR$GOOD_PR"; do
  fresh; raw_pr 7 "$body"
  expect "resolve, answer '$body'" 1 rv
  [[ ! -s $OUTF ]] || fail "resolve, answer '$body': wrote GITHUB_OUTPUT"
  expect "post, answer '$body'" 1 ps
  nopost "post, answer '$body'"
done
fresh; raw_pr 7 "$GOOD_PR"; same_blobs
expect "resolve, answer well-formed raw" 0 rv
[[ $(wc -l < "$OUTF") -eq 2 ]] || fail "resolve, answer well-formed raw: GITHUB_OUTPUT is not two lines"

# The API refusing: a 403 on the GET, in both; a refused POST (403 or other code) in post
fresh; pr_fx 7 open "$REPO" main "$SHA"
expect "resolve, GET refused" 1 rv FAKE_GET_RC=1
no_err_body "resolve, GET refused"
[[ ! -s $OUTF ]] || fail "resolve, GET refused: wrote GITHUB_OUTPUT"
expect "post, GET refused" 1 ps FAKE_GET_RC=1
no_err_body "post, GET refused"
nopost "post, GET refused"
fresh
for rc in 1 22 126; do
  expect "post, POST refused rc $rc" 1 ps FAKE_POST_RC=$rc
  no_err_body "post, POST refused rc $rc"
done

# gh missing from PATH: refused (exit 1, the pull request cannot be read), no output written, no crash
nogh() { local e=(); while [[ $1 != -- ]]; do e+=("$1"); shift; done; shift
  (cd "$tree" && env -i PATH="$NOGH" HOME="$tmp/home" "FAKE_GH_LOG=$GHLOG" "FX=$FX" "${e[@]}" bash "$script" "$@"); }
# A directory of links to exactly what the script needs, gh aside: a system directory may hold gh (a hosted runner does).
NOGH=$tmp/nogh; mkdir -p "$NOGH"
for t in bash dirname python3 jq; do ln -s "$(command -v "$t")" "$NOGH/$t"; done
PATH=$NOGH command -v gh > /dev/null && fail "the no-gh PATH still holds gh"
fresh
expect "resolve, gh missing" 1 nogh "${RES[@]}" -- resolve
[[ ! -s $OUTF ]] || fail "resolve, gh missing: wrote GITHUB_OUTPUT"
expect "post, gh missing" 1 nogh "${POST[@]}" -- post
nocalls "gh missing"

# Boundaries that stay allowed
fresh; pr_fx 9999999999 open "$REPO" main "$SHA"; same_blobs
expect "resolve, ten-digit number" 0 rv GATE_ON_DEMAND_PR=9999999999
grep -q '^number=9999999999$' "$OUTF" || fail "resolve, ten-digit number: number= missing"
fresh; pr_fx 9999999999 open "$REPO" main "$SHA"
expect "post, ten-digit PR_NUMBER" 0 ps PR_NUMBER=9999999999
[[ $(grep -c -- ' POST ' "$GHLOG") -eq 1 ]] || fail "post, ten-digit PR_NUMBER: not exactly one POST"
# the edges the regexes allow: a leading dot-free repository name with every allowed character, an explicit port
OLDREPO=$REPO
REPO=_A-b/c.d_e-F
fresh; pr_fx 7 open "$REPO" main "$SHA"
expect "post, edge repository and port" 0 ps "GITHUB_REPOSITORY=$REPO" GITHUB_SERVER_URL=https://github.com:443
post_line=$(grep -- ' POST ' "$GHLOG")
case $post_line in *"target_url=https://github.com:443/$REPO/actions/runs/555"*) ;; *) fail "post, edge: wrong target_url" ;; esac
fresh; pr_fx 7 open "$REPO" main "$SHA"; same_blobs
expect "resolve, edge repository" 0 rv "GITHUB_REPOSITORY=$REPO"
REPO=$OLDREPO

# green again, so the invariants below read a real POST
reset; pr_fx 7 open "$REPO" main "$SHA"
expect "post, green again" 0 ps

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
