#!/usr/bin/env bash
# Drive .github/scripts/harness-linux through every host it must handle, with
# a fake `make` and a fake `docker` that log their argv, and a PATH holding
# nothing else of the host's — so the suite needs no Docker, and can never
# reach the real `make harness`, which runs this suite and would recurse.
#
# The kernel is injected through HARNESS_LINUX_UNAME, the script's one test
# seam: a Linux host runs the native harness and never Docker; any other host
# runs it in the container whenever Docker works, an empty suite list included,
# and without Docker runs it here only for a project with no suite of its own
# (harness-native-ok), else refuses — never falls back to the native run.
#
# A copy of the script is driven from a fixture repository, so the checkout
# it resolves, its linked worktree and its image tag are known to the test
# rather than read off whichever clone this suite happens to run in.
set -uo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT_SRC="$HERE/harness-linux"
DOCKERFILE_SRC="$HERE/harness-linux.Dockerfile"
ROOT=$(cd "$(git -C "$HERE" rev-parse --show-toplevel)" && pwd -P)
PASS=0
FAIL=0
TMP=$(mktemp -d)
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT

check() {
    if [ "$1" = 0 ]; then echo "  ok   $2"; PASS=$((PASS + 1)); else echo "  FAIL $2"; FAIL=$((FAIL + 1)); fi
}

# --- fixtures ---------------------------------------------------------------

# The main checkout is named in mixed case so the image tag's folding is seen.
MAIN="$TMP/My_Repo"
WT="$TMP/linked-wt"
mkdir -p "$MAIN/.github/scripts"
cp "$SCRIPT_SRC" "$DOCKERFILE_SRC" "$MAIN/.github/scripts/"
{ git -C "$MAIN" init -q \
    && git -C "$MAIN" add .github \
    && git -C "$MAIN" -c user.name=t -c user.email=t@t commit -q -m fixture \
    && git -C "$MAIN" worktree add -q -b wt "$WT"; } >/dev/null 2>&1 \
    || { echo "  FAIL the fixture repository could not be built"; exit 1; }
MAIN_GIT=$(cd "$MAIN/.git" && pwd -P)

# A bin dir holding the tools the script needs, and nothing else of the
# host's PATH: "no docker" means none, and the only `make` is the fake.
BIN="$TMP/bin"
mkdir -p "$BIN"
for tool in bash git dirname basename id cat env tr sed mkdir; do
    p=$(command -v "$tool") && ln -s "$p" "$BIN/$tool"
done

# What the fake answers to `make -s harness-native-ok`: 1 (a suite is left to run) unless a case says 0.
set_native_ok() { printf '%s' "$1" > "$TMP/native-ok-status"; }
set_native_ok 1

# fake_make <exit status>: logs its argv and its working directory; the
# harness-native-ok question is answered apart, from set_native_ok, and logged in native.log.
fake_make() {
    cat >"$BIN/make" <<FAKE
#!/bin/sh
case "\$*" in
    *harness-native-ok*) printf '%s\n' "\$*" >> "$TMP/native.log"; exit "\$(cat "$TMP/native-ok-status")" ;;
esac
printf '%s | cwd=%s\n' "\$*" "\$(pwd -P)" >> "$TMP/make.log"
exit $1
FAKE
    chmod +x "$BIN/make"
}

# The immutable ID the fake build prints, as `docker build --quiet` does.
IMAGE_ID="sha256:$(printf '%064d' 0 | tr 0 a)"

# fake_docker <info exit status> <run exit status> [build stdout] [build exit
# status]: logs every call's argv; a build prints IMAGE_ID unless told otherwise.
fake_docker() {
    cat >"$BIN/docker" <<FAKE
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP/docker.log"
[ "\$1" = info ] && exit $1
[ "\$1" = run ] && exit $2
cat >/dev/null
[ "\$1" = build ] && { printf '%s' '${3-$IMAGE_ID}'; [ -n '${3-$IMAGE_ID}' ] && echo; exit ${4:-0}; }
exit 0
FAKE
    chmod +x "$BIN/docker"
}

# run <kernel> <checkout> [cwd]: the copy in <checkout>, from <cwd> (default
# the checkout), under the restricted PATH. Extra env goes in RUN_ENV.
RUN_ENV=()
run() {
    : >"$TMP/docker.log"
    : >"$TMP/make.log"
    (cd "${3:-$2}" && env PATH="$BIN" HARNESS_LINUX_UNAME="$1" ${RUN_ENV[@]+"${RUN_ENV[@]}"} \
        bash "$2/.github/scripts/harness-linux") >"$TMP/out" 2>&1 </dev/null
}

runline() { grep '^run ' "$TMP/docker.log" || true; }

# --- a Linux host: the native harness, never Docker -------------------------

fake_make 0
fake_docker 0 0
run Linux "$MAIN"; rc=$?
[ "$rc" = 0 ] && grep -qxF -e "-C $MAIN harness | cwd=$MAIN" "$TMP/make.log" && [ ! -s "$TMP/docker.log" ]
check $? "a Linux host runs \`make harness\` in the checkout natively and never calls Docker (rc $rc)"

fake_make 7
run Linux "$MAIN"; rc=$?
[ "$rc" = 7 ]
check $? "a Linux host's exit status is the harness's own (rc $rc, want 7)"

fake_make 0
run Linux "$MAIN" "$TMP"; rc=$?
[ "$rc" = 0 ] && grep -q "^-C $MAIN harness " "$TMP/make.log"
check $? "a Linux host run from outside the checkout still runs the checkout's harness (rc $rc)"

fake_make 0
run Linux "$WT"; rc=$?
[ "$rc" = 0 ] && grep -q "^-C $WT harness " "$TMP/make.log" && [ ! -s "$TMP/docker.log" ]
check $? "a Linux host in a linked worktree runs that worktree's harness natively (rc $rc)"

# --- any other host: refusals -----------------------------------------------

fake_make 0
rm -f "$BIN/docker"
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "docker is not installed" "$TMP/out" && grep -q '`make harness`' "$TMP/out" \
    && [ ! -s "$TMP/make.log" ]
check $? "no docker refuses, naming the native \`make harness\`, and never falls back to it (rc $rc)"
grep -q "never the gate: never report it as one" "$TMP/out" && ! grep -q "do not commit on it" "$TMP/out" && ! grep -q "or run the native suites" "$TMP/out"
check $? "the refusal names the native run as a diagnostic, never as an alternative gate"

fake_docker 1 0
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "daemon is not reachable" "$TMP/out" && grep -q '`make harness`' "$TMP/out" \
    && [ -z "$(runline)" ] && ! grep -q '^build ' "$TMP/docker.log" && [ ! -s "$TMP/make.log" ]
check $? "an unreachable daemon refuses, naming \`make harness\`, and runs neither a container nor make (rc $rc)"
grep -q "never the gate: never report it as one" "$TMP/out"
check $? "the daemon refusal also says the native run is no gate"

# --- any other host: the container ------------------------------------------

fake_docker 0 0
run Darwin "$MAIN"; rc=$?
line=$(runline)
[ "$rc" = 0 ] && grep -q "^build --quiet --tag my_repo-harness-linux -$" "$TMP/docker.log" && [ ! -s "$TMP/make.log" ]
check $? "a reachable daemon builds the image, tagged after the repository folded to lower case, and makes nothing on the host (rc $rc)"
case "$line" in *"--user $(id -u):$(id -g) "*) r=0 ;; *) r=1 ;; esac
check $r "the container runs as the caller's uid and gid, so it leaves nothing root-owned"
case "$line" in *"-v $MAIN:$MAIN "*"--workdir $MAIN "*) r=0 ;; *) r=1 ;; esac
check $r "the checkout is mounted at its own absolute path and worked in there"
case "$line" in "") r=1 ;; *" -v "*" -v "*) r=1 ;; *) r=0 ;; esac
check $r "a main checkout mounts nothing beside itself — its .git is inside it"
case "$line" in *"--env HOME=/tmp/harness-home $IMAGE_ID bash -c "*) r=0 ;; *) r=1 ;; esac
check $r "HOME is a scratch directory in the container, and the image run is the immutable ID the build printed"
case "$line" in *" my_repo-harness-linux "*) r=1 ;; *) r=0 ;; esac
check $r "the run never names the mutable tag, so a concurrent build of another Dockerfile cannot swap the image"
grep -q 'git config --global safe.directory "\*"' "$TMP/docker.log"
check $? "the container marks every directory safe, since the mount's owner is the host's"
# The run's last argument is a multi-line script, so read the log's tail.
[ "$(tail -n 1 "$TMP/docker.log" | sed 's/^ *//')" = "exec make harness" ]
check $? "the container runs the native harness recipe, and only it"

case "$line" in *"HARNESS_JOBS"*) r=1 ;; *) r=0 ;; esac
check $r "no HARNESS_JOBS on the host: none is passed to the container (must remain allowed)"
RUN_ENV=(HARNESS_JOBS=3); run Darwin "$MAIN"; rc=$?; RUN_ENV=()
case "$(runline)" in *"--env HARNESS_JOBS=3 "*) r=0 ;; *) r=1 ;; esac
check $r "a HARNESS_JOBS on the host reaches the container's make harness"
fake_docker 0 0

run Darwin "$WT"; rc=$?
line=$(runline)
case "$line" in *"-v $WT:$WT "*"-v $MAIN_GIT:$MAIN_GIT "*"--workdir $WT "*) r=0 ;; *) r=1 ;; esac
[ "$rc" = 0 ] && [ "$r" = 0 ] && grep -q "^build --quiet --tag my_repo-harness-linux -$" "$TMP/docker.log"
check $? "a linked worktree also mounts the main .git its .git file points at, and shares the repository's image (rc $rc)"

run Darwin "$MAIN" "$TMP"; rc=$?
line=$(runline)
case "$line" in *"-v $MAIN:$MAIN "*"--workdir $MAIN "*) r=0 ;; *) r=1 ;; esac
[ "$rc" = 0 ] && [ "$r" = 0 ]
check $? "run from outside the checkout, the container still mounts and works in the checkout (rc $rc)"

RUN_ENV=(HARNESS_LINUX_IMAGE=custom-tag)
run Darwin "$MAIN"; rc=$?
RUN_ENV=()
[ "$rc" = 0 ] && grep -q "^build --quiet --tag custom-tag -$" "$TMP/docker.log" \
    && case "$(runline)" in *" $IMAGE_ID bash -c "*) true ;; *) false ;; esac
check $? "HARNESS_LINUX_IMAGE names the tag built, and the ID that build printed is the one run (rc $rc)"

fake_docker 0 0 "" 0
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "printed no image ID" "$TMP/out" && [ -z "$(runline)" ] && [ ! -s "$TMP/make.log" ]
check $? "a build that prints no sha256 image ID refuses, and nothing is run (rc $rc)"

fake_docker 0 0 "" 1
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "building the image my_repo-harness-linux failed" "$TMP/out" \
    && grep -q "HARNESS_LINUX_IMAGE" "$TMP/out" && [ -z "$(runline)" ] && [ ! -s "$TMP/make.log" ]
check $? "a failed build refuses, naming the image and the HARNESS_LINUX_IMAGE escape, and runs nothing (rc $rc)"

fake_docker 0 3
run Darwin "$MAIN"; rc=$?
[ "$rc" = 3 ]
check $? "the container's exit status is the script's (rc $rc, want 3)"

# --- check: will it run here? -----------------------------------------------

# make doctor asks `harness-linux check` rather than spelling the detection a
# second time: exit 0 when the gate's harness can run on this host, else 1
# with the reason. It never builds, runs a container or makes anything.

# runcheck <kernel>: `harness-linux check` in the main checkout.
runcheck() {
    : >"$TMP/docker.log"
    : >"$TMP/make.log"
    (cd "$MAIN" && env PATH="$BIN" HARNESS_LINUX_UNAME="$1" bash "$MAIN/.github/scripts/harness-linux" check) \
        >"$TMP/out" 2>&1 </dev/null
}

fake_make 0
fake_docker 0 0
runcheck Linux; rc=$?
[ "$rc" = 0 ] && [ ! -s "$TMP/docker.log" ] && [ ! -s "$TMP/make.log" ]
check $? "check on a Linux host passes without asking Docker or running make (rc $rc)"

rm -f "$BIN/docker"
runcheck Linux; rc=$?
[ "$rc" = 0 ]
check $? "check on a Linux host with no docker at all still passes (rc $rc)"

runcheck Darwin; rc=$?
[ "$rc" = 1 ] && grep -q "docker is not installed" "$TMP/out" && [ ! -s "$TMP/make.log" ]
check $? "check off Linux with no docker fails, naming why, and runs nothing (rc $rc)"

fake_docker 1 0
runcheck Darwin; rc=$?
[ "$rc" = 1 ] && grep -q "daemon is not reachable" "$TMP/out" && [ "$(cat "$TMP/docker.log")" = info ]
check $? "check off Linux with an unreachable daemon fails after docker info alone (rc $rc)"

fake_docker 0 0
runcheck Darwin; rc=$?
[ "$rc" = 0 ] && [ "$(cat "$TMP/docker.log")" = info ] && [ ! -s "$TMP/make.log" ]
check $? "check off Linux with a reachable daemon passes, and builds and runs nothing (rc $rc)"

# --- Docker when it is available, this machine otherwise (a project with no suite of its own) ---

fake_make 0
fake_docker 0 0
set_native_ok 0
run Darwin "$MAIN"; rc=$?
[ "$rc" = 0 ] && grep -q "^build " "$TMP/docker.log" && [ -n "$(runline)" ] && [ ! -s "$TMP/make.log" ] && ! grep -q "this project has no suite" "$TMP/out"
check $? "off Linux with Docker up and an empty suite list: the container runs it, never this machine (rc $rc)"

rm -f "$BIN/docker"
run Darwin "$MAIN"; rc=$?
[ "$rc" = 0 ] && grep -qxF -e "-C $MAIN harness | cwd=$MAIN" "$TMP/make.log" && grep -q "this project has no suite of its own to run" "$TMP/out" && grep -q "docker is not installed" "$TMP/out"
check $? "off Linux with no Docker and an empty suite list: make harness runs here, saying why (rc $rc)"
[ "$(grep -c . "$TMP/out")" = 1 ]
check $? "…and that is the only line the script adds"

fake_docker 1 0
run Darwin "$MAIN"; rc=$?
[ "$rc" = 0 ] && grep -q "daemon is not reachable" "$TMP/out" && grep -q "harness | cwd=$MAIN" "$TMP/make.log" && [ -z "$(runline)" ]
check $? "an unreachable daemon is no Docker either: the empty list runs here (rc $rc)"

rm -f "$BIN/docker"
set_native_ok 1
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "docker is not installed" "$TMP/out" && [ ! -s "$TMP/make.log" ]
check $? "no Docker and a suite left to run still refuses, running nothing (must remain refused) (rc $rc)"

set_native_ok 2
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "docker is not installed" "$TMP/out" && [ ! -s "$TMP/make.log" ]
check $? "a make that errors on the question refuses without Docker, never the native run (rc $rc)"

fake_docker 0 0
run Darwin "$MAIN"; rc=$?
[ "$rc" = 0 ] && grep -q "^build " "$TMP/docker.log" && [ ! -s "$TMP/make.log" ]
check $? "…and with Docker it builds and runs the container as before (rc $rc)"
set_native_ok 1

fake_make 0
fake_docker 0 0
set_native_ok 1
runcheck Darwin; rc=$?
[ "$rc" = 0 ] && [ ! -s "$TMP/make.log" ]
check $? "check with Docker up passes whatever the list holds (rc $rc)"
rm -f "$BIN/docker"
set_native_ok 0
runcheck Darwin; rc=$?
[ "$rc" = 0 ] && [ ! -s "$TMP/make.log" ] && [ ! -s "$TMP/out" ]
check $? "check with an empty suite list and no Docker passes, silently (rc $rc)"
set_native_ok 1
runcheck Darwin; rc=$?
[ "$rc" = 1 ] && grep -q "docker is not installed" "$TMP/out"
check $? "check with a suite left to run and no Docker fails, naming why (must remain refused) (rc $rc)"
set_native_ok 2
runcheck Darwin; rc=$?
[ "$rc" = 1 ] && grep -q "docker is not installed" "$TMP/out"
check $? "check with a make that errors and no Docker fails (must remain refused) (rc $rc)"
set_native_ok 1

: >"$TMP/docker.log"
(cd "$MAIN" && env PATH="$BIN" HARNESS_LINUX_UNAME=Darwin bash "$MAIN/.github/scripts/harness-linux" bogus) >"$TMP/out" 2>&1 </dev/null; rc=$?
[ "$rc" = 2 ] && grep -q "usage" "$TMP/out" && [ ! -s "$TMP/docker.log" ]
check $? "an unknown argument is refused with the usage, before Docker is touched (rc $rc)"

# --- the default image name -------------------------------------------------

# image_for <directory name>: the tag a main checkout of that name builds.
image_for() {
    local repo="$TMP/names/$1"
    mkdir -p "$repo/.github/scripts"
    cp "$SCRIPT_SRC" "$DOCKERFILE_SRC" "$repo/.github/scripts/"
    git -C "$repo" init -q >/dev/null 2>&1
    run Darwin "$repo"
    sed -nE 's/^build --quiet --tag (.*) -$/\1/p' "$TMP/docker.log"
}

# Docker's repository-name component grammar, for the part before the suffix.
DOCKER_NAME='^[a-z0-9]+([._-][a-z0-9]+)*$'
fake_docker 0 0
for name in 'repo.' 'repo_' 'a..b' 'foo_ bar' 'repo..copy' '...' ; do
    tag=$(image_for "$name")
    stem=${tag%-harness-linux}
    [ "$tag" != "$stem" ] && grep -qE "$DOCKER_NAME" <<<"$stem"
    check $? "the directory name '$name' folds to a tag Docker accepts ($tag)"
done
[ "$(image_for '...')" = repo-harness-linux ]
check $? "a name with nothing left after folding falls back to repo-harness-linux"
for pair in 'my.repo=my.repo' 'my_repo=my_repo' 'My Repo=my-repo' 'repo..copy=repo-copy'; do
    want=${pair#*=}-harness-linux
    got=$(image_for "${pair%%=*}")
    [ "$got" = "$want" ]
    check $? "the directory name '${pair%%=*}' gives the tag $want (got $got)"
done

# --- the image --------------------------------------------------------------

grep -qE '^FROM ubuntu:24\.04@sha256:[0-9a-f]{64}$' "$DOCKERFILE_SRC"
check $? "the image is ubuntu-24.04, CI's ubuntu-latest, pinned by digest"
for pkg in python3 python3-yaml jq git make; do
    grep -qE "(^|[[:space:]])$pkg([[:space:]]|$)" "$DOCKERFILE_SRC" || { r=1; break; }
    r=0
done
check $r "the image installs what the harness needs: python3, PyYAML, jq, git, make"

# --- the skeleton's own gate ------------------------------------------------

# Only in oss-skeleton itself: the Makefile is seeded, so a synced project's
# PARALLEL is its own, and an owned suite pinning a seeded file would fail
# there on a choice that is the project's to make.
is_skeleton() {
    case "$(git -C "$1" remote get-url origin 2>/dev/null)" in
        *[/:]OSS-Ventures/oss-skeleton|*[/:]OSS-Ventures/oss-skeleton.git) return 0 ;;
    esac
    return 1
}
if is_skeleton "$ROOT"; then
    parallel=$(sed -nE 's/^PARALLEL[[:space:]]*[:?]?=[[:space:]]*//p' "$ROOT/Makefile")
    case " $parallel " in *" harness-linux "*) r=0 ;; *) r=1 ;; esac
    case " $parallel " in *" harness "*) r=1 ;; esac
    check $r "the skeleton's make all runs the harness under Linux, never the native run (PARALLEL = $parallel)"
    grep -qE '^harness-linux:' "$ROOT/skeleton.mk"
    check $? "skeleton.mk carries the harness-linux target PARALLEL names"
fi

echo
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
