#!/usr/bin/env bash
# .github/scripts/ci-tag against a throwaway git repository (with a bare origin), a fake `make` and a logging
# `gh` on the PATH. No network, no sleep, no PyYAML. Every call runs under `env -i`. Portable to bash 3.2
# and BSD tools. Later units (green, newest) reuse the helpers below.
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

# A fake make: logs its arguments and directory, exits FAKE_MAKE_RC. A logging gh: any call is a bug.
cat > "$tmp/bin/make" <<'F'
#!/bin/sh
echo "$* dir=$(pwd -P)" >> "$FAKE_MAKE_LOG"
exit "${FAKE_MAKE_RC:-0}"
F
cat > "$tmp/bin/gh" <<'F'
#!/bin/sh
echo "$*" >> "$FAKE_GH_LOG"
exit 1
F
chmod +x "$tmp/bin/make" "$tmp/bin/gh"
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

BASE=(GITHUB_EVENT_NAME=push "GITHUB_EVENT_PATH=$tmp/event.json" "FAKE_GH_LOG=$tmp/ghlog" "FAKE_MAKE_LOG=$tmp/makelog")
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

CI_TAG_BASH=${CI_TAG_BASH} cases
portability
if [[ $CI_TAG_BASH == bash ]] && [[ -x /bin/bash ]] && [[ $(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"') == 3 ]]; then
  CI_TAG_BASH=/bin/bash cases
else
  echo "note: /bin/bash is not bash 3.x here: the 3.2 pass is static (portability grep only)"
fi

[[ $fails -eq 0 ]] || exit 1
echo "ci-tag.test: ok"
