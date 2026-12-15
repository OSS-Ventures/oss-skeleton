#!/usr/bin/env bash
# .github/scripts/ci-tag against a throwaway git repository (with a bare origin), a fake `make` and a logging
# `gh` on the PATH. No network, no sleep, no PyYAML. Every call runs under `env -i`. Portable to bash 3.2
# and BSD tools. Later units (newest) reuse the helpers below.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

script=$here/ci-tag
CI_TAG_BASH=${CI_TAG_BASH:-bash}
mkdir -p "$tmp/bin" "$tmp/home"
: > "$tmp/ghlog"
: > "$tmp/makelog"
SUMMARY=$tmp/summary
OUTF=$tmp/gh_output

# A fake make: logs its arguments and directory, exits FAKE_MAKE_RC.
cat > "$tmp/bin/make" <<'F'
#!/bin/sh
echo "$* dir=$(pwd -P)" >> "$FAKE_MAKE_LOG"
exit "${FAKE_MAKE_RC:-0}"
F
# A fake gh that answers from files under $FX, named after the API path with every non-alphanumeric turned into _.
# It logs every call with GH_HOST, refuses (exit 2, logged `unpinned`) any call without --hostname github.com, and
# with --paginate concatenates the path's page files .1, .2, ... (FAKE_FAIL_PAGE=n prints the pages before n, then fails).
cat > "$tmp/bin/gh" <<'F'
#!/bin/sh
echo "host=${GH_HOST:-} $*" >> "$FAKE_GH_LOG"
case " $* " in *" --hostname github.com "*) ;; *) echo unpinned >> "$FAKE_GH_LOG"; exit 2 ;; esac
[ -z "${FAKE_GH_FAIL:-}" ] || exit 1
if [ "$1" = auth ]; then [ -z "${FAKE_GH_LOGGEDOUT:-}" ] || exit 1; exit 0; fi
[ "$1" = api ] || exit 2
pag=""
for a; do [ "$a" = --paginate ] && pag=1; last=$a; done
case $last in *matching-refs/tags* | *git/ref/tags* | *git/tags*) echo "forbidden $last" >> "$FAKE_GH_LOG"; exit 1 ;; esac
f="$FX/$(printf %s "$last" | tr -c A-Za-z0-9 _)"
if [ -z "$pag" ]; then
  [ -f "$f" ] && { cat "$f"; exit 0; }
  case $last in */git/matching-refs/heads/*) echo '[]'; exit 0 ;; esac
  exit 1
fi
n=1
while [ -f "$f.$n" ]; do
  [ "${FAKE_FAIL_PAGE:-0}" != "$n" ] || exit 1
  cat "$f.$n"
  n=$((n + 1))
done
[ "$n" -gt 1 ]
F
chmod +x "$tmp/bin/make" "$tmp/bin/gh"
FX=$tmp/fx
mkdir -p "$FX"
export PATH="$tmp/bin:$PATH"

# ---- the repository: main = c1, c2, merge m1 (second parent f1), c3; side holds s1 ----
origin=$tmp/origin.git
work=$tmp/work
git init -q --bare -b main "$origin"
git init -q -b main "$work"
g() { git -C "$work" "$@"; }
g config user.email t@example.com
g config user.name t
g config commit.gpgsign false
g config tag.gpgsign false
mkdir -p "$work/.skeleton"
cfgpath=$work/.skeleton/project.json
cat > "$tmp/good.json" <<'J'
{"version": 3, "toolchain": {"profiles": {"base": []}},
 "release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["production"], "required_jobs": ["build", "shard (rest)"]}}
J
cp "$tmp/good.json" "$cfgpath"
g add .skeleton/project.json
g commit -q -m c1
c1=$(g rev-parse HEAD)
g checkout -q -b feat
echo f > "$work/f"; g add f; g commit -q -m f1
f1=$(g rev-parse HEAD)
g checkout -q main
echo c > "$work/c"; g add c; g commit -q -m c2
c2=$(g rev-parse HEAD)
g merge -q --no-ff feat -m m1
m1=$(g rev-parse HEAD)
echo d > "$work/d"; g add d; g commit -q -m c3
c3=$(g rev-parse HEAD)
g checkout -q -b side "$c1"
echo s > "$work/s"; g add s; g commit -q -m s1
s1=$(g rev-parse HEAD)
g checkout -q main
g remote add origin "$origin"
g push -q origin main
g fetch -q origin

g tag v1.0.0 "$c3"
g tag -a v1.1.0 -m annotated "$c2"
g tag v1.2.0 "$f1"
g tag v1.3.0 "$s1"
g tag v1.4.0-rc1 "$c3"
g tag v1.5.0 "$m1"
g tag v0.9.0 "$c1"
g tag staging-20261118-1 "$c3"
g tag staging-20261118-1x "$c3"
g tag v01.2.3 "$c3"
g tag v1.2.3-rc1x "$c3"

fails=0
fail() { fails=$((fails + 1)); echo "FAIL: $1" >&2; }

# event_fx <ref> <created> <deleted> <forced>: the push event payload, at $tmp/event.json.
event_fx() { printf '{"ref": "%s", "created": %s, "deleted": %s, "forced": %s}\n' "$1" "$2" "$3" "$4" > "$tmp/event.json"; }

BASE=(GITHUB_EVENT_NAME=push "GITHUB_EVENT_PATH=$tmp/event.json" "FAKE_GH_LOG=$tmp/ghlog" "FAKE_MAKE_LOG=$tmp/makelog" "FX=$FX")
# cienv VAR=val... -- args: the script in the work tree (or $CIDIR) with a clean environment.
cienv() {
  local e=()
  while [[ $1 != -- ]]; do e+=("$1"); shift; done
  shift
  (cd "${CIDIR:-$work}" && env -i PATH="$PATH" HOME="$tmp/home" "${e[@]}" "$CI_TAG_BASH" "$script" "$@")
}
ci() { cienv "${BASE[@]}" -- "$@"; }
ok() { local n=$1; shift; "$@" > /dev/null 2>&1 || fail "$n: expected exit 0"; }
no() { local n=$1; shift; "$@" > /dev/null 2>&1 && fail "$n: expected exit 1"; return 0; }
out() { "$@" 2> /dev/null; }
# errs <cmd...>: stderr only
errs() { "$@" 2>&1 > /dev/null; }

# vrf name sha ref refname [VAR=val...]: a standard created-tag event (unless KEEPEV), HEAD at HEADAT (default: sha).
vrf() {
  local sha=$2 ref=$3 name=$4 head
  shift 4
  [[ -n ${KEEPEV:-} ]] || event_fx "$ref" true false false
  : > "$OUTF"
  head=${HEADAT:-$sha}
  g checkout -q --detach "$head" 2> /dev/null || g checkout -q --detach "$c3"
  cienv "${BASE[@]}" "GITHUB_SHA=$sha" "GITHUB_REF=$ref" "GITHUB_REF_NAME=$name" "GITHUB_OUTPUT=$OUTF" "$@" -- verify
  local rc=$?
  g checkout -q main
  return $rc
}
vok() { local n=$1; shift; vrf "$n" "$@" > /dev/null 2>&1 || fail "verify $n: expected exit 0"; }
vno() { local n=$1; shift; vrf "$n" "$@" > /dev/null 2>&1 && fail "verify $n: expected exit 1"; return 0; }
# vdc name sha ref refname [VAR=val...]: verdict with all three results success unless overridden.
vdc() {
  local sha=$2 ref=$3 name=$4
  shift 4
  [[ -n ${KEEPEV:-} ]] || event_fx "$ref" true false false
  : > "$SUMMARY"; : > "$tmp/makelog"
  g checkout -q --detach "${HEADAT:-$sha}" 2> /dev/null || g checkout -q --detach "$c3"
  cienv "${BASE[@]}" "GITHUB_SHA=$sha" "GITHUB_REF=$ref" "GITHUB_REF_NAME=$name" "GITHUB_STEP_SUMMARY=$SUMMARY" \
    TAG_HARNESS=success TAG_MAKE_ALL=success TAG_PINS=success "$@" -- verdict
  local rc=$?
  g checkout -q main
  return $rc
}

portability() {
  local f=$script
  if grep -nE 'declare -A|local -A|mapfile|readarray|\$\{[A-Za-z_0-9]+,,\}|\$\{[A-Za-z_0-9]+\^\^\}|\|&|coproc|declare -n' "$f" > /dev/null; then
    fail "ci-tag uses a bash 4 construct"
  fi
  python3 -I "$root/.github/scripts/pipefail-pipes" "$f" > /dev/null 2>&1 || fail "pipefail-pipes refuses ci-tag"
  if grep -nE 'matching-refs/tags|git/ref/tags|git/tags' "$f" > /dev/null; then fail "ci-tag names a tag ref endpoint"; fi
}

cases() {
  local bad name v
  # ---- kind ----
  [[ $(out ci kind v1.2.3) == production ]] || fail "kind v1.2.3"
  [[ $(out ci kind v0.4.0-rc23) == preprod ]] || fail "kind v0.4.0-rc23"
  [[ $(out ci kind staging-20261119-2) == staging ]] || fail "kind staging-20261119-2"
  [[ $(cd / && env -i PATH="$(dirname "$(command -v python3)"):/usr/bin:/bin" "$CI_TAG_BASH" "$script" kind v2.0.0 2> /dev/null) == production ]] \
    || fail "kind needs nothing: no repository, no config"
  for bad in v1.2 v01.2.3 v1.2.3-rc0 v1.2.3-rc1x v1.2.3.4 staging-2026-11-19 staging-20261119-0 staging-20261118-1x \
    -v1.2.3 "v1.2.3
x" ""; do
    [[ -z $(out ci kind "$bad") ]] || fail "kind '$bad' printed something"
    no "kind '$bad'" ci kind "$bad"
  done
  no "kind no argument" ci kind
  no "kind two arguments" ci kind v1.2.3 v1.2.4
  # the script's own sibling reader answers, not the current repository's
  local decoy=$tmp/decoy
  mkdir -p "$decoy/.skeleton"
  printf 'print("production")\n' > "$decoy/.skeleton/render_tags.py"
  git -C "$decoy" init -q 2> /dev/null || { git init -q "$decoy"; }
  [[ $(cd "$decoy" && env -i PATH="$PATH" "$CI_TAG_BASH" "$script" kind v1.2.3 2> /dev/null) == production ]] || fail "kind v1.2.3 in a foreign repository"
  [[ -z $(cd "$decoy" && env -i PATH="$PATH" "$CI_TAG_BASH" "$script" kind release-1 2> /dev/null) ]] || fail "kind used the foreign repository's reader"
  (cd "$decoy" && env -i PATH="$PATH" "$CI_TAG_BASH" "$script" kind release-1 > /dev/null 2>&1) && fail "kind release-1 in a foreign repository: expected exit 1"

  # ---- dispatch ----
  no "unknown subcommand" ci frobnicate
  no "no subcommand" ci
  no "verify extra" ci verify extra
  [[ $(errs ci kind v1.2) == *"::error::"* ]] || fail "kind refusal prints no ::error:: line"

  # ---- verify, allowed ----
  vok light "$c3" refs/tags/v1.0.0 v1.0.0
  [[ $(cat "$OUTF") == kind=production ]] || fail "verify did not write kind=production"
  [[ -z $(vrf x "$c3" refs/tags/v1.0.0 v1.0.0 2> /dev/null) ]] || fail "verify wrote to stdout"
  vok annotated "$c2" refs/tags/v1.1.0 v1.1.0
  [[ $(cat "$OUTF") == kind=production ]] || fail "verify annotated: no kind output"
  vok merge "$m1" refs/tags/v1.5.0 v1.5.0
  vok oldest "$c1" refs/tags/v0.9.0 v0.9.0

  # ---- verify, the event ----
  KEEPEV=1
  local ref=refs/tags/v1.0.0
  event_fx "$ref" true false false
  vok "event allowed" "$c3" "$ref" v1.0.0
  event_fx "$ref" false false false; vno "created false" "$c3" "$ref" v1.0.0
  [[ ! -s $OUTF ]] || fail "created false: GITHUB_OUTPUT touched"
  [[ $(errs vrf x "$c3" "$ref" v1.0.0) == *"did not create"* ]] || fail "created false: the cause must say the push did not create the tag"
  event_fx "$ref" true true false; vno "deleted true" "$c3" "$ref" v1.0.0
  event_fx "$ref" true false true; vno "forced true" "$c3" "$ref" v1.0.0
  printf '{"ref": "%s", "created": true, "deleted": false}\n' "$ref" > "$tmp/event.json"; vno "forced missing" "$c3" "$ref" v1.0.0
  event_fx refs/tags/v1.1.0 true false false; vno "other ref in payload" "$c3" "$ref" v1.0.0
  printf 'not json' > "$tmp/event.json"; vno "payload not JSON" "$c3" "$ref" v1.0.0
  event_fx "$ref" true false false
  vno "event path unset" "$c3" "$ref" v1.0.0 GITHUB_EVENT_PATH=
  vno "event path names no file" "$c3" "$ref" v1.0.0 "GITHUB_EVENT_PATH=$tmp/nope.json"
  vno "workflow_dispatch" "$c3" "$ref" v1.0.0 GITHUB_EVENT_NAME=workflow_dispatch
  vno "pull_request" "$c3" "$ref" v1.0.0 GITHUB_EVENT_NAME=pull_request
  KEEPEV=""

  # ---- verify, the name ----
  printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["staging", "production"], "required_jobs": ["build"]}}' > "$cfgpath"
  for name in staging-20261118-1x v01.2.3 v1.2.3-rc1x; do
    vno "glob-only $name" "$c3" "refs/tags/$name" "$name"
    [[ $(errs vrf x "$c3" "refs/tags/$name" "$name") != *"$name"* ]] || fail "stderr holds the glob-only name $name"
  done
  vok "staging under the same declaration" "$c3" refs/tags/staging-20261118-1 staging-20261118-1
  vok "production under the same declaration" "$c3" refs/tags/v1.0.0 v1.0.0
  cp "$tmp/good.json" "$cfgpath"
  rm -f "$work/pwned" "$tmp/pwned"
  vno "injection" "$c3" 'refs/tags/v1.0.0;touch pwned' 'v1.0.0;touch pwned'
  [[ ! -e $work/pwned && ! -e $tmp/pwned ]] || fail "the injected command ran"
  [[ $(errs vrf x "$c3" 'refs/tags/v1.0.0;touch pwned' 'v1.0.0;touch pwned') != *pwned* ]] || fail "stderr holds the injected name"
  vno "branch ref" "$c3" refs/heads/v1.0.0 v1.0.0
  vno "ref and name differ" "$c3" refs/tags/v1.1.0 v1.0.0

  # ---- verify, the commit ----
  vno "rc while kinds is production only" "$c3" refs/tags/v1.4.0-rc1 v1.4.0-rc1
  printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["preprod", "production"], "required_jobs": ["build"]}}' > "$cfgpath"
  vok "rc once the declaration adds preprod" "$c3" refs/tags/v1.4.0-rc1 v1.4.0-rc1
  cp "$tmp/good.json" "$cfgpath"
  vno "inner commit of a merged branch" "$f1" refs/tags/v1.2.0 v1.2.0
  vno "side-branch commit" "$s1" refs/tags/v1.3.0 v1.3.0
  vno "sha is not the tag's commit" "$c2" refs/tags/v1.0.0 v1.0.0
  HEADAT=$c3 vno "short sha" "${c3:0:12}" refs/tags/v1.0.0 v1.0.0
  HEADAT=$c3 vno "uppercase sha" "$(printf '%s' "$c3" | tr a-f A-F)" refs/tags/v1.0.0 v1.0.0
  HEADAT=$c2 vno "HEAD at another commit" "$c3" refs/tags/v1.0.0 v1.0.0
  HEADAT=$c3 vok "HEAD at the tagged commit" "$c3" refs/tags/v1.0.0 v1.0.0
  # no origin/main, a shallow clone, a full clone
  rm -rf "$tmp/nomain" "$tmp/shallow" "$tmp/full"
  git clone -q "$origin" "$tmp/nomain" 2> /dev/null && git -C "$tmp/nomain" update-ref -d refs/remotes/origin/main
  git -C "$tmp/nomain" tag v1.0.0 "$c3"
  event_fx refs/tags/v1.0.0 true false false
  CIDIR=$tmp/nomain
  : > "$OUTF"
  [[ $(errs cienv "${BASE[@]}" "GITHUB_SHA=$c3" GITHUB_REF=refs/tags/v1.0.0 GITHUB_REF_NAME=v1.0.0 "GITHUB_OUTPUT=$OUTF" -- verify) == *fetch* ]] \
    || fail "missing origin/main: stderr must say to fetch it"
  no "missing origin/main" cienv "${BASE[@]}" "GITHUB_SHA=$c3" GITHUB_REF=refs/tags/v1.0.0 GITHUB_REF_NAME=v1.0.0 "GITHUB_OUTPUT=$OUTF" -- verify
  git clone -q --depth 1 "file://$origin" "$tmp/shallow" 2> /dev/null
  git -C "$tmp/shallow" tag v1.0.0 "$c3"
  CIDIR=$tmp/shallow
  no "shallow clone" cienv "${BASE[@]}" "GITHUB_SHA=$c3" GITHUB_REF=refs/tags/v1.0.0 GITHUB_REF_NAME=v1.0.0 "GITHUB_OUTPUT=$OUTF" -- verify
  [[ $(errs cienv "${BASE[@]}" "GITHUB_SHA=$c3" GITHUB_REF=refs/tags/v1.0.0 GITHUB_REF_NAME=v1.0.0 "GITHUB_OUTPUT=$OUTF" -- verify) == *"fetch-depth: 0"* ]] \
    || fail "shallow clone: stderr must name fetch-depth: 0"
  git clone -q "$origin" "$tmp/full" 2> /dev/null
  git -C "$tmp/full" tag v1.0.0 "$c3"
  CIDIR=$tmp/full
  ok "full clone" cienv "${BASE[@]}" "GITHUB_SHA=$c3" GITHUB_REF=refs/tags/v1.0.0 GITHUB_REF_NAME=v1.0.0 "GITHUB_OUTPUT=$OUTF" -- verify
  CIDIR=""
  # declarations
  badcfg() { # name content
    printf '%s\n' "$2" > "$cfgpath"
    vno "declaration: $1" "$c3" refs/tags/v1.0.0 v1.0.0
    [[ ! -s $OUTF ]] || fail "declaration $1: GITHUB_OUTPUT touched"
    cp "$tmp/good.json" "$cfgpath"
  }
  local pre='"version": 3, "toolchain": {"profiles": {"base": []}}'
  badcfg "unknown key" "{$pre, \"release_tags\": {\"workflow\": \".github/workflows/ci.yml\", \"kinds\": [\"production\"], \"required_jobs\": [\"a\"], \"x\": 1}}"
  badcfg "empty kinds" "{$pre, \"release_tags\": {\"workflow\": \".github/workflows/ci.yml\", \"kinds\": [], \"required_jobs\": [\"a\"]}}"
  badcfg "no block" "{$pre}"
  badcfg "not JSON" '{'
  badcfg "skip_tested_tree beside the block" "{$pre, \"gate\": {\"skip_tested_tree\": true}, \"release_tags\": {\"workflow\": \".github/workflows/ci.yml\", \"kinds\": [\"production\"], \"required_jobs\": [\"a\"]}}"
  printf '%s\n' "{$pre}" > "$cfgpath"
  [[ $(errs vrf x "$c3" refs/tags/v1.0.0 v1.0.0) == *"no release_tags block"* ]] || fail "no block: the cause must say none is declared"
  cp "$tmp/good.json" "$cfgpath"
  for v in GITHUB_SHA GITHUB_REF GITHUB_REF_NAME GITHUB_OUTPUT; do
    vno "$v unset" "$c3" refs/tags/v1.0.0 v1.0.0 "$v="
  done

  # ---- shadowing and rerouting ----
  g tag origin/main "$s1" 2> /dev/null
  vno "tag named origin/main: s1" "$s1" refs/tags/v1.3.0 v1.3.0
  vok "tag named origin/main: c3" "$c3" refs/tags/v1.0.0 v1.0.0
  g tag -d origin/main > /dev/null
  g branch origin/main "$s1" 2> /dev/null
  vno "branch named origin/main: s1" "$s1" refs/tags/v1.3.0 v1.3.0
  vok "branch named origin/main: c3" "$c3" refs/tags/v1.0.0 v1.0.0
  g branch -D origin/main > /dev/null 2>&1
  vok "git variables pointing nowhere" "$c3" refs/tags/v1.0.0 v1.0.0 \
    "GIT_DIR=$tmp/nowhere" "GIT_WORK_TREE=$tmp/nowhere" "GIT_COMMON_DIR=$tmp/nowhere" "GIT_OBJECT_DIRECTORY=$tmp/nowhere" \
    "GIT_ALTERNATE_OBJECT_DIRECTORIES=$tmp/nowhere" "GIT_CONFIG_GLOBAL=$tmp/nowhere" "GIT_CONFIG_PARAMETERS='core.bare=true'" \
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.bare GIT_CONFIG_VALUE_0=true
  local tree c3x
  tree=$(g rev-parse "$c3^{tree}")
  c3x=$(g commit-tree -p "$s1" -m fake "$tree")
  g replace "$c3" "$c3x" 2> /dev/null
  vno "replace gives c3 the parent s1" "$s1" refs/tags/v1.3.0 v1.3.0
  g replace -d "$c3" > /dev/null 2>&1
  printf '%s %s\n' "$c3" "$s1" > "$tmp/grafts"
  vno "graft gives c3 the parent s1" "$s1" refs/tags/v1.3.0 v1.3.0 "GIT_GRAFT_FILE=$tmp/grafts"
  : > "$tmp/ghlog"
  vrf x "$c3" refs/tags/v1.0.0 v1.0.0 > /dev/null 2>&1
  vdc x "$c3" refs/tags/v1.0.0 v1.0.0 > /dev/null 2>&1
  [[ ! -s $tmp/ghlog ]] || fail "verify or verdict called gh"

  # ---- verdict ----
  mkdir -p "$work/sub"
  CIDIR=$work/sub
  vdc green "$c3" refs/tags/v1.0.0 v1.0.0 > "$tmp/stdout" 2> /dev/null || fail "verdict green: expected exit 0"
  CIDIR=""
  [[ ! -s $tmp/stdout ]] || fail "verdict wrote to stdout"
  [[ $(cat "$tmp/makelog") == "-s gate-ready dir=$(cd "$work" && pwd -P)" ]] || fail "make call: $(cat "$tmp/makelog")"
  [[ $(cat "$SUMMARY") == "tag verdict v1.0.0: green" ]] || fail "green summary: $(cat "$SUMMARY")"
  vdc nosummary "$c3" refs/tags/v1.0.0 v1.0.0 GITHUB_STEP_SUMMARY= > /dev/null 2>&1 || fail "verdict without a summary file: expected exit 0"
  vdc badsummary "$c3" refs/tags/v1.0.0 v1.0.0 "GITHUB_STEP_SUMMARY=$tmp/nodir/summary" > /dev/null 2>&1 || fail "verdict with an unwritable summary: expected exit 0"
  red() { # name cause-fragment, then vdc args
    local n=$1 frag=$2
    shift 2
    vdc "$n" "$@" > /dev/null 2>&1 && fail "verdict $n: expected exit 1"
    [[ $(wc -l < "$SUMMARY" | tr -d ' ') == 1 && $(cat "$SUMMARY") == *"red: "*"$frag"* ]] || fail "verdict $n: summary '$(cat "$SUMMARY")'"
  }
  red pins TAG_PINS "$c3" refs/tags/v1.0.0 v1.0.0 TAG_PINS=skipped
  red harness-unset TAG_HARNESS "$c3" refs/tags/v1.0.0 v1.0.0 TAG_HARNESS=
  red capital TAG_MAKE_ALL "$c3" refs/tags/v1.0.0 v1.0.0 TAG_MAKE_ALL=Success
  red cancelled TAG_MAKE_ALL "$c3" refs/tags/v1.0.0 v1.0.0 TAG_MAKE_ALL=cancelled
  red make-red gate-ready "$c3" refs/tags/v1.0.0 v1.0.0 FAKE_MAKE_RC=1
  red s1 "" "$s1" refs/tags/v1.3.0 v1.3.0
  [[ $(cat "$SUMMARY") == "tag verdict v1.3.0: red: "* ]] || fail "red summary names the tag: $(cat "$SUMMARY")"
  KEEPEV=1; event_fx refs/tags/v1.0.0 false false false
  red not-created "" "$c3" refs/tags/v1.0.0 v1.0.0
  KEEPEV=""
  red glob-only "" "$c3" refs/tags/v01.2.3 v01.2.3
  [[ $(cat "$SUMMARY") == "tag verdict: red: "* && $(cat "$SUMMARY") != *v01.2.3* ]] || fail "glob-only summary: $(cat "$SUMMARY")"
  for v in "$c3 refs/tags/v1.0.0 v1.0.0 TAG_PINS=skipped" "$s1 refs/tags/v1.3.0 v1.3.0" "$c3 refs/tags/v01.2.3 v01.2.3"; do
    # shellcheck disable=SC2086
    vdc x $v > /dev/null 2>&1
    [[ ! -s $tmp/makelog ]] || fail "make ran for a refused tag or result ($v)"
  done
}

# ---- green: the fake GitHub ----
GBASE=("${BASE[@]}" GITHUB_REPOSITORY=acme/app GH_TOKEN=x)
RUNS=$tmp/runs
PRE='"version": 3, "toolchain": {"profiles": {"base": []}}'
DECL3="{$PRE, \"release_tags\": {\"workflow\": \".github/workflows/ci.yml\", \"kinds\": [\"staging\", \"preprod\", \"production\"], \"required_jobs\": [\"build\", \"shard (rest)\"]}}"
CIWF=.github/workflows/ci.yml
GATEWF=.github/workflows/gate.yml

fname() { printf '%s' "$1" | tr -c 'A-Za-z0-9' _; }
fx() { printf '%s' "$2" > "$FX/$(fname "$1")"; }
fx_page() { printf '%s' "$3" > "$FX/$(fname "$1").$2"; }
serve_main() {
  fx repos/acme/app/git/ref/heads/main "{\"ref\": \"refs/heads/main\", \"object\": {\"type\": \"commit\", \"sha\": \"$(g rev-parse "refs/remotes/origin/main^{commit}")\"}}"
}
# reset: a clean fake GitHub, main's declaration back to the work tree's, GitHub's main served as origin/main.
reset() {
  rm -rf "$FX" "$RUNS"
  mkdir -p "$FX" "$RUNS"
  : > "$tmp/ghlog"
  g update-ref refs/remotes/origin/main "$c3"
  serve_main
}
# decl_commit <json>: a commit on top of c3 whose project.json is <json>; prints its id.
decl_commit() {
  local blob tree idx=$tmp/idx
  printf '%s\n' "$1" > "$tmp/decl.json"
  blob=$(g hash-object -w "$tmp/decl.json")
  rm -f "$idx"
  GIT_INDEX_FILE=$idx g read-tree "$c3"
  GIT_INDEX_FILE=$idx g update-index --add --cacheinfo "100644,$blob,.skeleton/project.json"
  tree=$(GIT_INDEX_FILE=$idx g write-tree)
  g commit-tree -p "$c3" -m decl "$tree"
}
# decl_main <json>: main's project.json becomes <json> (refs/remotes/origin/main moves one commit up from c3).
decl_main() { g update-ref refs/remotes/origin/main "$(decl_commit "$1")"; serve_main; }

tags_fx() { # page name:sha...
  local page=$1 body="" t
  shift
  for t in "$@"; do body=$body${body:+, }"{\"name\": \"${t%%:*}\", \"commit\": {\"sha\": \"${t#*:}\"}}"; done
  fx_page "repos/acme/app/tags?per_page=100" "$page" "[$body]"
}
heads_fx() { # tag ref...
  local tag=$1 body="" r
  shift
  for r; do body=$body${body:+, }"{\"ref\": \"$r\"}"; done
  fx "repos/acme/app/git/matching-refs/heads/$tag" "[$body]"
}
# runobj id tag sha [path= event= status= conclusion= repo= hrepo= attempt=]
runobj() {
  local id=$1 tag=$2 sha=$3 path=$CIWF ev=push st=completed co=success repo=acme/app hrepo=acme/app att=1 a
  shift 3
  for a; do
    case $a in
      path=*) path=${a#path=} ;; event=*) ev=${a#event=} ;; status=*) st=${a#status=} ;; conclusion=*) co=${a#conclusion=} ;;
      repo=*) repo=${a#repo=} ;; hrepo=*) hrepo=${a#hrepo=} ;; attempt=*) att=${a#attempt=} ;;
    esac
  done
  [[ $co == null ]] || co="\"$co\""
  printf '{"id": %s, "head_branch": "%s", "head_sha": "%s", "path": "%s", "event": "%s", "status": "%s", "conclusion": %s, "run_attempt": %s, "repository": {"full_name": "%s"}, "head_repository": {"full_name": "%s"}}' \
    "$id" "$tag" "$sha" "$path" "$ev" "$st" "$co" "$att" "$repo" "$hrepo"
}
runs_fx() { # basename sha runjson... (RUNS_TOTAL overrides total_count)
  local bn=$1 sha=$2 body="" n=0 r
  shift 2
  for r; do body=$body${body:+, }$r; n=$((n + 1)); done
  fx_page "repos/acme/app/actions/workflows/$bn/runs?event=push&head_sha=$sha&per_page=100" 1 "{\"total_count\": ${RUNS_TOTAL:-$n}, \"workflow_runs\": [$body]}"
}
# jobobj name runid attempt conclusion: a conclusion of exactly `null` is written as the JSON null, not a string.
jobobj() {
  local co=$4
  [[ $co == null ]] || co="\"$co\""
  printf '{"name": "%s", "run_id": %s, "run_attempt": %s, "status": "completed", "conclusion": %s}' "$1" "$2" "$3" "$co"
}
# jobs_fx runid name... [skip=n] [conclude=n:c] [attempt=n] [jobattempt=n:a] [jobrun=id] [filler=n] [total=n]
jobs_fx() {
  local id=$1 skip="" conc="" att=1 jatt="" jrun=$1 filler=0 total="" a i c ja n start p body all=() names=()
  shift
  for a; do
    case $a in
      skip=*) skip=${a#skip=} ;; conclude=*) conc=${a#conclude=} ;; attempt=*) att=${a#attempt=} ;; jobattempt=*) jatt=${a#jobattempt=} ;;
      jobrun=*) jrun=${a#jobrun=} ;; filler=*) filler=${a#filler=} ;; total=*) total=${a#total=} ;; *) names+=("$a") ;;
    esac
  done
  for ((i = 1; i <= filler; i++)); do all+=("$(jobobj "filler $i" "$jrun" "$att" success)"); done
  for a in "${names[@]}"; do
    c=success
    [[ $a != "$skip" ]] || c=skipped
    [[ $a != "${conc%%:*}" ]] || c=${conc#*:}
    ja=$att
    [[ $a != "${jatt%%:*}" ]] || ja=${jatt#*:}
    all+=("$(jobobj "$a" "$jrun" "$ja" "$c")")
  done
  n=${#all[@]}
  start=0; p=1
  while [[ $start -lt $n ]]; do
    body=""
    for ((i = start; i < start + 100 && i < n; i++)); do body=$body${body:+, }${all[$i]}; done
    fx_page "repos/acme/app/actions/runs/$id/jobs?filter=latest&per_page=100" "$p" "{\"total_count\": ${total:-$n}, \"jobs\": [$body]}"
    p=$((p + 1)); start=$((start + 100))
  done
}
runs_acc() { # basename sha: serve the accumulated runs of that listing
  local list=() r
  while IFS= read -r r; do list+=("$r"); done < "$RUNS/$1.$2"
  runs_fx "$1" "$2" "${list[@]}"
}
# good_tag tag sha ciid gateid [red]: the tag's push runs join that sha's listings; both job listings are served.
good_tag() {
  local tag=$1 sha=$2 ci=$3 gate=$4 red=${5:-}
  printf '%s\n' "$(runobj "$ci" "$tag" "$sha")" >> "$RUNS/ci.yml.$sha"
  printf '%s\n' "$(runobj "$gate" "$tag" "$sha" "path=$GATEWF")" >> "$RUNS/gate.yml.$sha"
  runs_acc ci.yml "$sha"
  runs_acc gate.yml "$sha"
  jobs_fx "$ci" build "shard (rest)"
  if [[ -n $red ]]; then jobs_fx "$gate" "tag verdict" "conclude=tag verdict:failure"; else jobs_fx "$gate" "tag verdict"; fi
}
# one_tag: v1.0.0 on c3, green.
one_tag() { reset; tags_fx 1 "v1.0.0:$c3"; good_tag v1.0.0 "$c3" 101 102; }

gr() { local k=$1 s=$2; shift 2; cienv "${GBASE[@]}" "$@" -- green "$k" "$s"; }
gok() {
  local n=$1 o rc
  shift
  o=$(gr "$@" 2> "$tmp/gerr"); rc=$?
  [[ $rc -eq 0 ]] || fail "green $n: expected exit 0 ($(cat "$tmp/gerr"))"
  [[ -z $o ]] || fail "green $n: stdout not empty"
}
gno() {
  local n=$1 rc
  shift
  gr "$@" > "$tmp/gout" 2> "$tmp/gerr"; rc=$?
  [[ $rc -eq 1 ]] || fail "green $n: expected exit 1 (got $rc)"
  [[ ! -s $tmp/gout ]] || fail "green $n: stdout not empty"
}
gwhy() { [[ $(cat "$tmp/gerr") == *"$2"* ]] || fail "green $1: stderr lacks '$2': $(cat "$tmp/gerr")"; }
nocalls() { [[ ! -s $tmp/ghlog ]] || fail "$1: a gh call was made: $(cat "$tmp/ghlog")"; }
clean_log() {
  ! grep -qE 'forbidden|unpinned|host=evil' "$tmp/ghlog" || fail "$1: a forbidden, unpinned or rerouted call: $(cat "$tmp/ghlog")"
}

green_cases() {
  local a i url suf bad o

  # ---- per tag, never across tags ----
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "staging-20261118-1:$c3"
  good_tag v1.0.0 "$c3" 101 102 red; good_tag staging-20261118-1 "$c3" 103 104
  gno "red production beside green staging" production "$c3"
  gok "staging beside a red production" staging "$c3"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "staging-20261118-1:$c3"
  good_tag v1.0.0 "$c3" 101 102; good_tag staging-20261118-1 "$c3" 103 104
  runs_fx gate.yml "$c3" "$(runobj 102 v1.0.0 "$c3" "path=$GATEWF" status=in_progress conclusion=null)" "$(runobj 104 staging-20261118-1 "$c3" "path=$GATEWF")"
  gno "production gate run in progress beside green staging" production "$c3"
  gok "staging with its own runs" staging "$c3"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "staging-20261118-1:$c3"
  good_tag staging-20261118-1 "$c3" 103 104
  gno "production without runs beside green staging" production "$c3"
  gwhy "production without runs" "no run of $CIWF for tag v1.0.0"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "v1.0.0-rc1:$c3"
  good_tag v1.0.0 "$c3" 101 102 red; good_tag v1.0.0-rc1 "$c3" 103 104
  gno "red production beside green rc" production "$c3"
  gok "rc beside a red production" preprod "$c3"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "v1.0.1:$c3"
  good_tag v1.0.0 "$c3" 101 102 red; good_tag v1.0.1 "$c3" 103 104
  gok "second production tag green" production "$c3"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "v1.0.1:$c3"
  good_tag v1.0.0 "$c3" 101 102 red; good_tag v1.0.1 "$c3" 103 104 red
  gno "both production tags red" production "$c3"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "v1.0.1:$c3"
  runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c3")"
  runs_fx gate.yml "$c3" "$(runobj 102 v1.0.1 "$c3" "path=$GATEWF")"
  jobs_fx 101 build "shard (rest)"; jobs_fx 102 "tag verdict"
  gno "ci run is A's and gate run is B's" production "$c3"
  reset; decl_main "$DECL3"
  tags_fx 1 "v1.0.0:$c3" "v1.0.1:$c3"
  good_tag v1.0.0 "$c3" 101 102
  gok "both runs are A's" production "$c3"

  # ---- allowed ----
  one_tag
  gok "live production tag, two green runs" production "$c3"
  clean_log "allowed"
  [[ $(sed -n 1p "$tmp/ghlog") == "host= api --hostname github.com repos/acme/app/git/ref/heads/main" ]] || fail "first call: $(sed -n 1p "$tmp/ghlog")"
  one_tag; tags_fx 1 "v1.0.0:$c3" "v1.0.0:$c3"
  gok "a name listed twice with one commit" production "$c3"
  one_tag
  gok "annotated tag peeled by the listing" production "$c3"
  ! grep -qE 'git/tags|git/ref/tags' "$tmp/ghlog" || fail "annotated: a tag object was fetched"
  reset; decl_main "{$PRE, \"release_tags\": {\"workflow\": \"$GATEWF\", \"kinds\": [\"production\"], \"required_jobs\": [\"tag verdict\"]}}"
  tags_fx 1 "v1.0.0:$c3"; good_tag v1.0.0 "$c3" 101 102
  gok "gate.yml itself is declared" production "$c3"
  [[ $(grep -c '/runs?' "$tmp/ghlog") == 1 ]] || fail "gate.yml declared: not one runs listing read"
  reset; a=()
  for ((i = 1; i <= 100; i++)); do a+=("v9.$i.0:$c1"); done
  tags_fx 1 "${a[@]}"; a=()
  for ((i = 1; i <= 29; i++)); do a+=("v8.$i.0:$c1"); done
  tags_fx 2 "${a[@]}" "v1.0.0:$c3"; good_tag v1.0.0 "$c3" 101 102
  gok "130 tags over two pages" production "$c3"
  one_tag; jobs_fx 101 build "shard (rest)" filler=128
  gok "130 jobs over two pages" production "$c3"
  one_tag
  runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c3" attempt=2)"
  jobs_fx 101 build "shard (rest)" attempt=2 jobattempt=build:1
  gok "run_attempt 2 with a carried-over job" production "$c3"
  one_tag; heads_fx v1.0.0 refs/heads/v1.0.0-hotfix
  gok "a prefix branch is not the name" production "$c3"

  # ---- where it runs ----
  reset; tags_fx 1 "v1.0.0:$c2"; good_tag v1.0.0 "$c2" 101 102
  gok "workflow_run on main" production "$c2" GITHUB_EVENT_NAME=workflow_run GITHUB_REF=refs/heads/main "GITHUB_SHA=$c3"
  gok "schedule" production "$c2" GITHUB_EVENT_NAME=schedule
  gok "GITHUB_RUN_ID unset" production "$c2"
  gok "another run's id" production "$c2" GITHUB_RUN_ID=999
  rm -f "$cfgpath"
  gok "no declaration in the work tree" production "$c2"
  cp "$tmp/good.json" "$cfgpath"

  # ---- the runs, refused ----
  one_tag
  runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c3")" "$(runobj 201 v1.0.0 "$c3")"
  gno "a branch run beside the tag's run" production "$c3"; gwhy "branch run" ambiguous
  one_tag; heads_fx v1.0.0 refs/heads/v1.0.0
  gno "a branch of the tag's name exists" production "$c3"
  one_tag; jobs_fx 101 build
  gno "required job missing" production "$c3"
  one_tag; jobs_fx 101 build "shard (rest)" "skip=shard (rest)"
  gno "required job skipped" production "$c3"
  one_tag; jobs_fx 101 build "shard (rest)" conclude=build:failure
  gno "required job failed" production "$c3"
  one_tag; jobs_fx 102 "tag verdict" "skip=tag verdict"
  gno "tag verdict skipped" production "$c3"
  one_tag; jobs_fx 101 build "shard (rest)" attempt=2
  gno "a job newer than the run" production "$c3"
  one_tag; jobs_fx 101 build "shard (rest)" jobrun=999
  gno "a job of another run" production "$c3"
  one_tag; fx_page "repos/acme/app/actions/runs/101/jobs?filter=latest&per_page=100" 1 '[]'
  gno "jobs page is not an object" production "$c3"
  one_tag; jobs_fx 101 build "shard (rest)" total=5
  gno "fewer jobs than total_count" production "$c3"
  for bad in "path=.github/workflows/other.yml" "repo=evil/app" "hrepo=fork/app" "event=workflow_dispatch" "conclusion=failure" "status=in_progress"; do
    one_tag
    runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c3" "$bad")"
    gno "run with $bad" production "$c3"
  done
  one_tag
  gno "the only run is GITHUB_RUN_ID" production "$c3" GITHUB_RUN_ID=101
  one_tag; RUNS_TOTAL=3 runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c3")"
  gno "fewer runs than total_count" production "$c3"
  one_tag; runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c1")"
  gno "run of another sha" production "$c3"

  # ---- the tags, refused ----
  reset; tags_fx 1 "v1.0.0:$c2"; good_tag v1.0.0 "$c3" 101 102
  gno "tag points at c2" production "$c3"; gwhy "tag at c2" "no live production tag points at $c3"
  reset; tags_fx 1 "v1.5.0:$c1"
  gno "tag absent from the listing" production "$c3"
  reset; tags_fx 1 "v1.0.0:$c3"; tags_fx 2 "v1.1.0:$c1"; good_tag v1.0.0 "$c3" 101 102
  gno "second page fails" production "$c3" FAKE_FAIL_PAGE=2
  gok "both pages served" production "$c3"
  one_tag; fx_page "repos/acme/app/tags?per_page=100" 1 '{}'
  gno "tag page is not a list" production "$c3"
  one_tag; rm -f "$FX"/repos_acme_app_tags_per_page_100.*
  gno "no listing" production "$c3"
  one_tag; fx_page "repos/acme/app/tags?per_page=100" 1 '[{"name": "v1.0.0", "commit": {}}]'
  gno "element without a commit sha" production "$c3"
  one_tag; tags_fx 1 "v1.0.0:$c3" "v1.0.0:$c2"
  gno "one name with two commits" production "$c3"

  # ---- before any API call ----
  one_tag
  for bad in prod Production ""; do
    : > "$tmp/ghlog"; gno "kind '$bad'" "$bad" "$c3"; nocalls "kind '$bad'"
  done
  : > "$tmp/ghlog"; gno "short sha" production "${c3:0:12}"; nocalls "short sha"
  gno "uppercase sha" production "$(printf '%s' "$c3" | tr a-f A-F)"; nocalls "uppercase sha"
  cienv "${GBASE[@]}" -- green production > /dev/null 2>&1 && fail "green with one argument: expected exit 1"
  cienv "${GBASE[@]}" -- green production "$c3" extra > /dev/null 2>&1 && fail "green with three arguments: expected exit 1"
  nocalls "argument count"
  reset; tags_fx 1 "v1.2.0:$f1"; good_tag v1.2.0 "$f1" 101 102
  gno "inner commit of a merge with a green tag" production "$f1"; nocalls "inner commit"
  rm -rf "$tmp/gnomain" "$tmp/gshallow"
  git clone -q "$origin" "$tmp/gnomain" 2> /dev/null && git -C "$tmp/gnomain" update-ref -d refs/remotes/origin/main
  git clone -q --depth 1 "file://$origin" "$tmp/gshallow" 2> /dev/null
  CIDIR=$tmp/gnomain
  gno "no origin/main" production "$c3"; gwhy "no origin/main" fetch; nocalls "no origin/main"
  CIDIR=$tmp/gshallow
  gno "shallow clone" production "$c3"; nocalls "shallow clone"
  CIDIR=""

  # ---- main's copy only ----
  one_tag; fx repos/acme/app/git/ref/heads/main "{\"ref\": \"refs/heads/main\", \"object\": {\"type\": \"commit\", \"sha\": \"$c2\"}}"
  gno "GitHub's main is c2" production "$c3"; gwhy "stale main" "fetch it"
  one_tag; decl_main "{$PRE}"
  gno "main declares no block" production "$c3"; gwhy "no block" "declares no release_tags"
  one_tag; decl_main "{$PRE, \"release_tags\": {\"workflow\": \"$CIWF\", \"kinds\": [\"production\"], \"required_jobs\": [\"a\"], \"x\": 1}}"
  gno "main's block is invalid" production "$c3"; gwhy "invalid block" invalid
  reset; tags_fx 1 "staging-20261118-1:$c3"; good_tag staging-20261118-1 "$c3" 101 102
  gno "a kind main does not accept" staging "$c3"
  printf '%s\n' "$DECL3" > "$cfgpath"
  gno "work-tree declaration adds staging" staging "$c3"
  gno "TAG_KIND=staging" staging "$c3" TAG_KIND=staging
  cp "$tmp/good.json" "$cfgpath"
  reset; tags_fx 1 "staging-20261118-1:$c3" "v1.0.0:$c3"
  good_tag staging-20261118-1 "$c3" 101 102; good_tag v1.0.0 "$c3" 103 104
  g tag origin/main "$(decl_commit "$DECL3")" 2> /dev/null
  gno "tag named origin/main adds staging" staging "$c3"
  gok "tag named origin/main: production" production "$c3"
  g tag -d origin/main > /dev/null
  g branch origin/main "$(decl_commit "$DECL3")" 2> /dev/null
  gno "branch named origin/main adds staging" staging "$c3"
  gok "branch named origin/main: production" production "$c3"
  g branch -D origin/main > /dev/null 2>&1

  # ---- rerouting ----
  one_tag
  gok "hostile environment" production "$c3" GH_HOST=evil GH_REPO=evil/x GH_ENTERPRISE_TOKEN=x GITHUB_ENTERPRISE_TOKEN=x \
    "GIT_DIR=$tmp/nowhere" "GIT_WORK_TREE=$tmp/nowhere" "GIT_COMMON_DIR=$tmp/nowhere" GIT_NAMESPACE=evil \
    "GIT_CONFIG_GLOBAL=$tmp/nowhere" "GIT_CONFIG_SYSTEM=$tmp/nowhere" "GIT_OBJECT_DIRECTORY=$tmp/nowhere"
  clean_log "hostile environment"
  while IFS= read -r a; do
    [[ $a == *"--hostname github.com"* ]] || fail "a call without --hostname github.com: $a"
  done < "$tmp/ghlog"

  # ---- workstation ----
  one_tag
  for url in https://github.com/acme/app https://me@github.com/acme/app git@github.com:acme/app ssh://git@github.com/acme/app; do
    for suf in "" .git / .git/; do
      g remote set-url origin "$url$suf"
      : > "$tmp/ghlog"
      o=$(cienv "${BASE[@]}" -- green production "$c3" 2>&1) || fail "workstation $url$suf: expected exit 0 ($o)"
      grep -qF 'auth status --hostname github.com' "$tmp/ghlog" || fail "workstation $url$suf: no gh auth status"
    done
  done
  for url in https://example.com/acme/app https://github.com:acme/app ssh://git@github.com:22/acme/app "$origin"; do
    g remote set-url origin "$url"
    : > "$tmp/ghlog"
    cienv "${BASE[@]}" -- green production "$c3" > /dev/null 2>&1 && fail "workstation $url: expected exit 1"
    nocalls "workstation $url"
  done
  g config --unset remote.origin.url
  cienv "${BASE[@]}" -- green production "$c3" > /dev/null 2>&1 && fail "workstation without origin: expected exit 1"
  nocalls "workstation without origin"
  g remote set-url origin https://github.com/acme/app
  cienv "${BASE[@]}" FAKE_GH_LOGGEDOUT=1 -- green production "$c3" > /dev/null 2>&1 && fail "workstation logged out: expected exit 1"
  g remote set-url origin "$origin"
  gno "GITHUB_RUN_ID is not digits" production "$c3" GITHUB_RUN_ID=12x
  gno "GITHUB_REPOSITORY is not owner/name" production "$c3" GITHUB_REPOSITORY=acme
  gno "GITHUB_REPOSITORY name is ." production "$c3" GITHUB_REPOSITORY=acme/.
  gno "GITHUB_REPOSITORY name is .." production "$c3" GITHUB_REPOSITORY=acme/..
  reset
}

# ---- newest ----
nr() { local k=$1; shift; cienv "${GBASE[@]}" "$@" -- newest "$k"; }
# nok name kind sha tag [VAR=val...]: exit 0, stdout exactly the sha, the tag's name stderr's last line.
nok() {
  local n=$1 k=$2 want=$3 tag=$4 o rc
  shift 4
  o=$(nr "$k" "$@" 2> "$tmp/gerr"); rc=$?
  [[ $rc -eq 0 ]] || fail "newest $n: expected exit 0 ($(cat "$tmp/gerr"))"
  [[ $o == "$want" ]] || fail "newest $n: stdout '$o', want $want"
  [[ $(tail -n 1 "$tmp/gerr") == "$tag" ]] || fail "newest $n: stderr's last line is not $tag: $(cat "$tmp/gerr")"
}
# nno name kind [VAR=val...]: exit 1 and an empty stdout.
nno() {
  local n=$1 k=$2 rc
  shift 2
  nr "$k" "$@" > "$tmp/gout" 2> "$tmp/gerr"; rc=$?
  [[ $rc -eq 1 ]] || fail "newest $n: expected exit 1 (got $rc)"
  [[ ! -s $tmp/gout ]] || fail "newest $n: stdout not empty"
}
# nerr name kind [VAR=val...]: exit 2 (a newer tag could not be read) and an empty stdout.
nerr() {
  local n=$1 k=$2 rc
  shift 2
  nr "$k" "$@" > "$tmp/gout" 2> "$tmp/gerr"; rc=$?
  [[ $rc -eq 2 ]] || fail "newest $n: expected exit 2 (got $rc)"
  [[ ! -s $tmp/gout ]] || fail "newest $n: stdout not empty"
}
errlines() { grep -c '::error::' "$tmp/gerr"; }

newest_cases() {
  local a i o

  # ---- the order, and what is skipped ----
  reset
  tags_fx 1 "v1.0.0:$c1" "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.0.0 "$c1" 201 202
  nok "nearest wins over newest" production "$c3" v1.2.0
  [[ $(wc -l < "$tmp/gerr" | tr -d ' ') == 1 ]] || fail "newest output: stderr is more than the tag name: $(cat "$tmp/gerr")"
  [[ $(sed -n 1p "$tmp/ghlog") == "host= api --hostname github.com repos/acme/app/git/ref/heads/main" ]] || fail "newest first call: $(sed -n 1p "$tmp/ghlog")"
  clean_log "newest"
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102 red; good_tag v1.1.0 "$c2" 201 202
  nok "a red newer tag is skipped" production "$c2" v1.1.0
  [[ $(cat "$tmp/gerr") == *"note:"* && $(errlines) == 0 ]] || fail "newest skipped tag: cause is not a note: $(cat "$tmp/gerr")"
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  rm -f "$FX/$(fname "repos/acme/app/actions/runs/101/jobs?filter=latest&per_page=100").1"
  nerr "an unreadable newer tag (its jobs) is never skipped" production
  [[ $(errlines) == 1 && $(cat "$tmp/gerr") == *"::error::cannot tell whether the newer production tag v1.2.0 is green"* ]] \
    || fail "newest unreadable newer tag: cause is not one error naming it: $(cat "$tmp/gerr")"
  gno "green on that unreadable tag still fails" production "$c3"
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  rm -f "$FX/$(fname "repos/acme/app/actions/workflows/ci.yml/runs?event=push&head_sha=$c3&per_page=100").1"
  nerr "an unreadable newer tag (its runs) is never skipped" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  fx "repos/acme/app/git/matching-refs/heads/v1.2.0" 'not json'
  nerr "a malformed branch lookup of the newer tag is never skipped" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  heads_fx v1.2.0 refs/heads/v1.2.0
  nerr "a branch shadowing the newer tag is never skipped" production
  gno "green on a tag shadowed by a branch still fails" production "$c3"
  reset
  tags_fx 1 "v1.0.0:$c3"; good_tag v1.0.0 "$c3" 101 102; heads_fx v1.0.0 refs/heads/v1.0.0-hotfix
  nok "a prefix branch is not the name (newest)" production "$c3" v1.0.0
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" | sed 's/"id": 101, //')"
  nerr "a completed run with no id on the newer tag is never skipped" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" | sed 's/"status": "completed"/"status": 7/')"
  nerr "a run whose status is not a string on the newer tag is never skipped" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  jobs_fx 101 build "shard (rest)" "conclude=build:failure"
  nok "a newer tag with a genuinely failed job is skipped" production "$c2" v1.1.0
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  jobs_fx 101 build "shard (rest)"
  fx_page "repos/acme/app/actions/runs/101/jobs?filter=latest&per_page=100" 1 \
    "{\"total_count\": 2, \"jobs\": [$(jobobj build 101 1 success), $(jobobj "shard (rest)" 101 1 success | sed 's/"conclusion": "success"/"conclusion": 5/')]}"
  nerr "a required job whose conclusion is neither string nor null is never skipped" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" status=in_progress conclusion=null)"
  nok "a newer tag still running (first attempt, JSON null conclusion) is skipped" production "$c2" v1.1.0
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  jobs_fx 101 build "shard (rest)" "conclude=build:null"
  nok "a required job with a JSON null conclusion is not green, skipped" production "$c2" v1.1.0
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" status=in_progress conclusion=null attempt=2)"
  nerr "a re-run in progress (attempt 2) on the newer tag pauses newest" production
  [[ $(cat "$tmp/gerr") == *"is being re-run"* ]] || fail "newest re-run: cause: $(cat "$tmp/gerr")"
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" attempt=2)"
  jobs_fx 101 build "shard (rest)" attempt=2 "conclude=build:failure"
  nok "a completed red re-run on the newer tag is skipped" production "$c2" v1.1.0
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" attempt=2)"
  jobs_fx 101 build "shard (rest)" attempt=2
  nok "a completed green re-run on the newer tag is returned" production "$c3" v1.2.0
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" | sed 's/"conclusion": "success", //')"
  nerr "a completed run with no conclusion key on the newer tag" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  jobs_fx 101 build "shard (rest)"
  fx_page "repos/acme/app/actions/runs/101/jobs?filter=latest&per_page=100" 1 \
    "{\"total_count\": 2, \"jobs\": [$(jobobj build 101 1 success), $(jobobj "shard (rest)" 101 1 success | sed 's/, "conclusion": "success"//')]}"
  nerr "a required job with no conclusion key" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.1.0 "$c2" 201 202; good_tag v1.2.0 "$c3" 101 102
  runs_fx ci.yml "$c3" "$(runobj 101 v1.2.0 "$c3" | sed 's/"status": "completed", //')"
  nerr "a run with no status key on the newer tag" production
  reset
  tags_fx 1 "v1.1.0:$c2" "v1.2.0:$c3"
  good_tag v1.2.0 "$c3" 101 102; good_tag v1.1.0 "$c2" 201 202
  rm -f "$FX/$(fname "repos/acme/app/actions/runs/201/jobs?filter=latest&per_page=100").1"
  nok "an unreadable older tag after a green newer one is not reached" production "$c3" v1.2.0
  reset
  tags_fx 1 "v1.0.0:$c3" "v1.0.1:$c3"
  good_tag v1.0.0 "$c3" 101 102 red; good_tag v1.0.1 "$c3" 103 104
  nok "per tag on one commit" production "$c3" v1.0.1
  reset
  tags_fx 1 "v1.0.0:$c3" "v1.1.0:$c2"
  runs_fx ci.yml "$c3" "$(runobj 101 v1.0.0 "$c3")"
  runs_fx gate.yml "$c3" "$(runobj 102 v9.9.9 "$c3" "path=$GATEWF")"
  jobs_fx 101 build "shard (rest)"; jobs_fx 102 "tag verdict"
  good_tag v1.1.0 "$c2" 201 202
  nok "another tag's runs never count" production "$c2" v1.1.0
  reset; decl_main "$DECL3"
  tags_fx 1 "staging-20261118-1:$c3" "v1.0.0:$c1"
  good_tag staging-20261118-1 "$c3" 101 102; good_tag v1.0.0 "$c1" 201 202
  nok "production is c1" production "$c1" v1.0.0
  nok "staging is c3" staging "$c3" staging-20261118-1
  reset
  tags_fx 1 "v1.0.0:$c3"
  runs_fx ci.yml "$c3"
  nno "none green" production
  [[ $(errlines) == 1 && $(cat "$tmp/gerr") == *"::error::no green production tag among the nearest 1 on origin/main"* ]] \
    || fail "newest none green: $(cat "$tmp/gerr")"
  reset
  tags_fx 1 "v1.2.0:$f1" "v1.3.0:$s1" "v1.4.0-rc1:$c3" "other:$c3"
  nno "ignored tags" production
  reset
  tags_fx 1 "v1.0.0:$c3"
  heads_fx v1.0.0 refs/heads/v1.0.0
  nerr "a branch of the tag's name" production

  # ---- pages and the bound ----
  reset; a=()
  for ((i = 1; i <= 100; i++)); do a+=("v9.$i.0:$c1"); done
  tags_fx 1 "${a[@]}"; a=()
  for ((i = 1; i <= 29; i++)); do a+=("v8.$i.0:$c1"); done
  tags_fx 2 "${a[@]}" "v1.0.0:$c3"; good_tag v1.0.0 "$c3" 101 102
  nok "130 tags over two pages" production "$c3" v1.0.0
  nerr "a failed second page" production FAKE_FAIL_PAGE=2
  reset; tags_fx 1 "v1.0.0:$c3"; good_tag v1.0.0 "$c3" 101 102
  nerr "the tag listing fails on its first page" production FAKE_FAIL_PAGE=1
  reset; tags_fx 1
  nno "no tag at all" production
  [[ $(cat "$tmp/gerr") == *"no green production tag among the nearest 0"* ]] || fail "newest no tag: $(cat "$tmp/gerr")"
  reset; a=()
  for ((i = 10; i <= 30; i++)); do a+=("v1.$i.0:$c3"); done
  tags_fx 1 "${a[@]}"; good_tag v1.30.0 "$c3" 101 102
  nno "the 21st nearest is green" production
  [[ $(cat "$tmp/gerr") == *"among the nearest 20 on origin/main"* ]] || fail "newest bound: $(cat "$tmp/gerr")"
  reset; good_tag v1.29.0 "$c3" 101 102; tags_fx 1 "${a[@]}"
  nok "the 20th nearest is green" production "$c3" v1.29.0

  # ---- bad input ----
  one_tag
  nerr "a gh failure" production FAKE_GH_FAIL=1
  : > "$tmp/ghlog"; nno "kind qa" qa; nocalls "kind qa"
  nno "kind prod" prod; nno "kind empty" ""
  cienv "${GBASE[@]}" -- newest > /dev/null 2>&1 && fail "newest with no argument: expected exit 1"
  cienv "${GBASE[@]}" -- newest production extra > /dev/null 2>&1 && fail "newest with two arguments: expected exit 1"
  nocalls "newest argument count"
  nno "a kind main does not accept" staging
  one_tag; fx_page "repos/acme/app/tags?per_page=100" 1 '{}'
  nerr "a listing page that is not a list" production
  one_tag; rm -f "$FX"/repos_acme_app_tags_per_page_100.*
  nerr "no listing" production
  rm -rf "$tmp/gnomain" "$tmp/gshallow"
  git clone -q "$origin" "$tmp/gnomain" 2> /dev/null && git -C "$tmp/gnomain" update-ref -d refs/remotes/origin/main
  git clone -q --depth 1 "file://$origin" "$tmp/gshallow" 2> /dev/null
  one_tag; CIDIR=$tmp/gnomain; : > "$tmp/ghlog"
  nerr "no origin/main" production; gwhy "newest no origin/main" fetch; nocalls "newest no origin/main"
  CIDIR=$tmp/gshallow; nerr "shallow clone" production; nocalls "newest shallow clone"
  CIDIR=""
  one_tag; fx repos/acme/app/git/ref/heads/main "{\"ref\": \"refs/heads/main\", \"object\": {\"type\": \"commit\", \"sha\": \"$c2\"}}"
  nerr "GitHub's main is c2" production; gwhy "newest stale main" "fetch it"

  # ---- main's declaration: absent is the module turned off, invalid is unreadable ----
  one_tag; decl_main "{$PRE}"
  nno "no release_tags block on main (the module is off)" production
  [[ $(errlines) == 1 && $(cat "$tmp/gerr") == *"declares no release_tags"* ]] || fail "newest no block: $(cat "$tmp/gerr")"
  gno "green with no release_tags block on main still fails" production "$c3"
  one_tag; g update-ref refs/remotes/origin/main "$(g commit-tree -p "$c3" -m nofile "$(g mktree < /dev/null)")"; serve_main
  nno "no project.json on main is the same as no block" production
  one_tag; decl_main "{$PRE, \"release_tags\": {\"kinds\": 5}}"
  nerr "an invalid release_tags block on main" production
  one_tag
  nerr "a malformed GITHUB_REPOSITORY" production GITHUB_REPOSITORY=acme
  reset

  # ---- main's declaration only ----
  reset; tags_fx 1 "staging-20261118-1:$c3" "v1.0.0:$c3"
  good_tag staging-20261118-1 "$c3" 101 102; good_tag v1.0.0 "$c3" 103 104
  printf '%s\n' "$DECL3" > "$cfgpath"
  nno "work-tree declaration adds staging" staging
  nno "TAG_KIND=staging" staging TAG_KIND=staging
  cp "$tmp/good.json" "$cfgpath"
  g tag origin/main "$(decl_commit "$DECL3")" 2> /dev/null
  nno "tag named origin/main adds staging" staging
  nok "tag named origin/main: production" production "$c3" v1.0.0
  g tag -d origin/main > /dev/null
  g branch origin/main "$(decl_commit "$DECL3")" 2> /dev/null
  nno "branch named origin/main adds staging" staging
  g branch -D origin/main > /dev/null 2>&1

  # ---- where it runs ----
  one_tag
  nok "schedule, no run id" production "$c3" v1.0.0 GITHUB_EVENT_NAME=schedule
  g remote set-url origin https://github.com/acme/app
  : > "$tmp/ghlog"
  o=$(cienv "${BASE[@]}" -- newest production 2> /dev/null) || fail "newest workstation: expected exit 0"
  [[ $o == "$c3" ]] || fail "newest workstation: '$o'"
  grep -qF 'auth status --hostname github.com' "$tmp/ghlog" || fail "newest workstation: no gh auth status"
  g remote set-url origin "$origin"
  reset
}

# fwd <name> <exit> <sha> <serving> [more args]: `forward` in the work tree (or $CIDIR), no token: the exact exit, an
# empty stdout and no gh call. The cause stays in $tmp/gerr.
FWDENV=()
fwd() {
  local n=$1 want=$2 rc
  shift 2
  : > "$tmp/ghlog"
  cienv "${BASE[@]}" ${FWDENV[@]+"${FWDENV[@]}"} -- forward "$@" > "$tmp/gout" 2> "$tmp/gerr"; rc=$?
  [[ $rc -eq $want ]] || fail "forward $n: expected exit $want (got $rc): $(cat "$tmp/gerr")"
  [[ ! -s $tmp/gout ]] || fail "forward $n: stdout not empty: $(cat "$tmp/gout")"
  nocalls "forward $n"
}
fwdwhy() { [[ $(cat "$tmp/gerr") == *"$2"* ]] || fail "forward $1: stderr lacks '$2': $(cat "$tmp/gerr")"; }
fwdnot() { [[ $(cat "$tmp/gerr") != *"$2"* ]] || fail "forward $1: stderr has '$2': $(cat "$tmp/gerr")"; }

forward_cases() {
  local a v1_1_tag none40
  none40=$(printf 'a%.0s' $(seq 1 40))
  v1_1_tag=$(g rev-parse v1.1.0)

  # ---- older is refused, equal and newer pass ----
  fwd "c2 over c3" 1 "$c2" "$c3"; fwdwhy "c2 over c3" "older"
  fwd "c3 over c2" 0 "$c3" "$c2"
  fwd "c1 over c3 (two behind)" 1 "$c1" "$c3"; fwdwhy "c1 over c3" "older"
  fwd "c3 over c3 (equal)" 0 "$c3" "$c3"
  fwd "c2 over m1 (behind a merge)" 1 "$c2" "$m1"; fwdwhy "c2 over m1" "older"
  fwd "m1 over c2" 0 "$m1" "$c2"
  fwd "c3 over m1" 0 "$c3" "$m1"

  # ---- off the first-parent chain: cannot tell, never older ----
  fwd "in service f1, a merged feature commit" 2 "$c3" "$f1"; fwdnot "f1 in service" "older"
  fwd "in service s1, a side branch" 2 "$c3" "$s1"; fwdnot "s1 in service" "older"
  fwd "c3 over c1" 0 "$c3" "$c1"
  fwd "to deploy s1" 2 "$s1" "$c1"
  fwd "to deploy f1" 2 "$f1" "$c1"
  fwd "c1 over c1" 0 "$c1" "$c1"
  fwd "in service absent" 2 "$c3" "$none40"; fwdwhy "absent" "unknown"; fwdnot "absent" "older"

  # ---- malformed ids and none ----
  for a in "" "${c2:0:7}" "$(printf %s "$c2" | tr a-f A-F)" v1.0.0 None NONE; do
    fwd "in service '$a'" 2 "$c3" "$a"
  done
  fwd "nothing in service" 0 "$c3" none
  [[ $(cat "$tmp/gerr") != *"::error::"* ]] || fail "forward none: an error annotation: $(cat "$tmp/gerr")"
  fwd "to deploy empty" 2 "" "$c2"
  fwd "to deploy a tag name" 2 v1.0.0 "$c2"
  fwd "an annotated tag's object id in service" 2 "$c3" "$v1_1_tag"
  fwd "its peeled commit in service" 0 "$c3" "$c2"

  # ---- the history it reads ----
  rm -rf "$tmp/gnomain" "$tmp/gshallow"
  git clone -q "$origin" "$tmp/gnomain" 2> /dev/null && git -C "$tmp/gnomain" update-ref -d refs/remotes/origin/main
  git clone -q --depth 1 "file://$origin" "$tmp/gshallow" 2> /dev/null
  CIDIR=$tmp/gshallow; fwd "shallow clone" 2 "$c3" "$c2"
  CIDIR=$tmp/gnomain; fwd "no origin/main" 2 "$c3" "$c2"; fwdwhy "no origin/main" fetch
  CIDIR=""
  fwd "full clone, origin/main" 0 "$c3" "$c2"
  g update-ref refs/remotes/origin/main "$c2"
  fwd "in service newer than the fetch" 2 "$c2" "$c3"
  fwd "same ref, c2 over c1" 0 "$c2" "$c1"
  g update-ref refs/remotes/origin/main "$c3"

  # ---- no writable temporary directory (bash 3.2 backs a here-string with a temp file) ----
  mkdir -p "$tmp/ro" "$tmp/rw"; chmod 500 "$tmp/ro"
  FWDENV=("TMPDIR=$tmp/ro"); fwd "unwritable TMPDIR, newer" 0 "$c3" "$c2"; fwd "unwritable TMPDIR, older" 1 "$c2" "$c3"
  FWDENV=("TMPDIR=/nonexistent"); fwd "TMPDIR=/nonexistent, newer" 0 "$c3" "$c2"; fwd "TMPDIR=/nonexistent, older" 1 "$c2" "$c3"
  FWDENV=("TMPDIR=$tmp/rw"); fwd "writable TMPDIR, newer" 0 "$c3" "$c2"; fwd "writable TMPDIR, older" 1 "$c2" "$c3"
  FWDENV=(); chmod 700 "$tmp/ro"

  # ---- a partial clone is refused (exit 2), whatever it holds: git before 2.44 cannot be told not to fetch lazily ----
  rm -rf "$tmp/porigin.git" "$tmp/gpartial" "$tmp/trace"
  git clone -q --bare "$origin" "$tmp/porigin.git" 2> /dev/null
  git -C "$tmp/porigin.git" config uploadpack.allowFilter true
  git -C "$tmp/porigin.git" config uploadpack.allowAnySHA1InWant true
  git -C "$tmp/porigin.git" update-ref refs/heads/main "$c2"
  git clone -q --no-checkout --filter=blob:none "file://$tmp/porigin.git" "$tmp/gpartial" 2> /dev/null
  git -C "$tmp/porigin.git" update-ref refs/heads/main "$c3"
  CIDIR=$tmp/gpartial; FWDENV=("GIT_TRACE_PACKET=$tmp/trace")
  fwd "partial clone, even with the history it needs" 2 "$c2" "$c1"; fwdwhy "partial clone" "partial clone"
  [[ ! -s $tmp/trace ]] || fail "forward partial clone (history present): the promisor remote was contacted"
  CIDIR=""; fwd "the must-remain-allowed twin: a full clone, unchanged" 0 "$c2" "$c1"; CIDIR=$tmp/gpartial
  # a ref to a commit the clone lacks (written by hand: update-ref would fetch it)
  mkdir -p "$tmp/gpartial/.git/refs/remotes/origin"
  echo "$c3" > "$tmp/gpartial/.git/refs/remotes/origin/main"
  rm -f "$tmp/gpartial/.git/packed-refs"
  fwd "partial clone, a missing commit is refused and never fetched" 2 "$c3" "$c2"
  [[ ! -s $tmp/trace ]] || fail "forward partial clone: the promisor remote was contacted: $(head -c 300 "$tmp/trace")"
  CIDIR=""; FWDENV=()

  # ---- arguments ----
  fwd "no argument" 1
  fwd "one argument" 1 "$c3"
  fwd "three arguments" 1 "$c3" "$c2" "$c1"
  fwd "two arguments" 0 "$c3" "$c2"
}

CI_TAG_BASH=${CI_TAG_BASH} cases
green_cases
newest_cases
forward_cases
portability
if [[ $CI_TAG_BASH == bash ]] && [[ -x /bin/bash ]] && [[ $(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"') == 3 ]]; then
  CI_TAG_BASH=/bin/bash cases
  CI_TAG_BASH=/bin/bash green_cases
  CI_TAG_BASH=/bin/bash newest_cases
  CI_TAG_BASH=/bin/bash forward_cases
else
  echo "note: /bin/bash is not bash 3.x here: the 3.2 pass is static (portability grep only)"
fi

[[ $fails -eq 0 ]] || exit 1
echo "ci-tag.test: ok"
