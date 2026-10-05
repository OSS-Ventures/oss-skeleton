#!/usr/bin/env bash
# Drive .github/scripts/harness-linux through every host it must handle, with
# a fake `make` and a fake `docker` that log their argv, and a PATH holding
# nothing else of the host's — so the suite needs no Docker, and can never
# reach the real `make harness`, which runs this suite and would recurse.
#
# The kernel is injected through HARNESS_LINUX_UNAME, the script's one test
# seam: a Linux host runs the native harness and never Docker; any other host
# runs it in the container, and refuses — never falls back to the native run —
# when Docker is missing or its daemon does not answer.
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

# fake_make <exit status>: logs its argv and its working directory.
fake_make() {
    cat >"$BIN/make" <<FAKE
#!/bin/sh
printf '%s | cwd=%s\n' "\$*" "\$(pwd -P)" >> "$TMP/make.log"
exit $1
FAKE
    chmod +x "$BIN/make"
}

# fake_docker <info exit status> <run exit status>: logs every call's argv.
fake_docker() {
    cat >"$BIN/docker" <<FAKE
#!/bin/sh
printf '%s\n' "\$*" >> "$TMP/docker.log"
[ "\$1" = info ] && exit $1
[ "\$1" = run ] && exit $2
cat >/dev/null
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

fake_docker 1 0
run Darwin "$MAIN"; rc=$?
[ "$rc" != 0 ] && grep -q "daemon is not reachable" "$TMP/out" && grep -q '`make harness`' "$TMP/out" \
    && [ -z "$(runline)" ] && ! grep -q '^build ' "$TMP/docker.log" && [ ! -s "$TMP/make.log" ]
check $? "an unreachable daemon refuses, naming \`make harness\`, and runs neither a container nor make (rc $rc)"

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
case "$line" in *"--env HOME=/tmp/harness-home my_repo-harness-linux bash -c "*) r=0 ;; *) r=1 ;; esac
check $r "HOME is a scratch directory in the container, and the image run is the one built"
grep -q 'git config --global safe.directory "\*"' "$TMP/docker.log"
check $? "the container marks every directory safe, since the mount's owner is the host's"
# The run's last argument is a multi-line script, so read the log's tail.
[ "$(tail -n 1 "$TMP/docker.log" | sed 's/^ *//')" = "exec make harness" ]
check $? "the container runs the native harness recipe, and only it"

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
    && case "$(runline)" in *" custom-tag bash -c "*) true ;; *) false ;; esac
check $? "HARNESS_LINUX_IMAGE names the image built and run (rc $rc)"

fake_docker 0 3
run Darwin "$MAIN"; rc=$?
[ "$rc" = 3 ]
check $? "the container's exit status is the script's (rc $rc, want 3)"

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
