#!/bin/bash
# Self-check for .skeleton/update: a project updates from a pinned skeleton commit fetched into a
# per-machine cache, and every refusal leaves the project untouched.
# Hermetic: the remote is a file:// bare repository under mktemp; XDG_CACHE_HOME, HOME and
# GIT_CONFIG_GLOBAL are under mktemp too. No network, no sleep, no wall-clock assertion.
# Reads only owned files. Run: bash .skeleton/update.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton update (pinned commit, per-machine cache, lineage)"

export HOME=$TMP/home XDG_CACHE_HOME=$TMP/cache GIT_CONFIG_GLOBAL=$TMP/gitconfig GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"; : > "$GIT_CONFIG_GLOBAL"
# A proxy in the environment would carry the unreachable-remote cases off this machine.
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy GIT_PROXY_COMMAND
REMOTE=$TMP/remote.git
URL=file://$REMOTE
P=$TMP/proj
CACHE=$XDG_CACHE_HOME/oss-skeleton

rev() { git -C "$1" rev-parse "$2"; }
key_of() { printf '%s' "$1" | shasum -a 256 | cut -c1-16; }
KEY=$(key_of "$URL")
C=$CACHE/$KEY

# Commits c1 then c2 on main, a side commit s off c1, an orphan commit u on its own root: all pushed.
build_remote() {
    local s=$TMP/skel
    make_skeleton
    mkdir -p "$s/.github/scripts"
    cp "$ROOT/.skeleton/update" "$s/.skeleton/update"
    cp "$ROOT/.github/scripts/is-skeleton" "$s/.github/scripts/is-skeleton"
    cp "$ROOT/skeleton.mk" "$s/skeleton.mk"
    chmod +x "$s/.skeleton/update" "$s/.github/scripts/is-skeleton"
    printf 'owned .github/scripts/\nowned skeleton.mk\n' >> "$s/.skeleton/manifest"
    commit_all "$s"; git_q "$s" branch -M main
    rm -rf "$REMOTE"; git init -q --bare "$REMOTE"; git -C "$REMOTE" symbolic-ref HEAD refs/heads/main
    git_q "$s" remote add origin "$URL"; git_q "$s" push -q origin main
    C1=$(rev "$s" HEAD)
    printf 'echo hook v2\n' > "$s/tools/hook.sh"; commit_all "$s"; git_q "$s" push -q origin main
    C2=$(rev "$s" HEAD)
    git_q "$s" checkout -q -b side "$C1"; printf 'side\n' > "$s/docs/guide.md"; commit_all "$s"
    git_q "$s" push -q origin side; SIDE=$(rev "$s" HEAD)
    git_q "$s" checkout -q --orphan other; commit_all "$s"; git_q "$s" push -q origin other
    U=$(rev "$s" HEAD)
    git_q "$s" checkout -q main
}

new_project() {  # a lockless project holding the two helper files the sync would ship
    rm -rf "$P"; mkdir -p "$P/.skeleton" "$P/.github/scripts"; git_q "$P" init -q
    cp "$ROOT/.skeleton/update" "$P/.skeleton/update"
    cp "$ROOT/.github/scripts/is-skeleton" "$P/.github/scripts/is-skeleton"
    chmod +x "$P/.skeleton/update" "$P/.github/scripts/is-skeleton"
    commit_all "$P"
}

UPD() { "$P/.skeleton/update" --remote "$URL" "$@" >"$TMP/out" 2>&1; }
refused() { grep -q '^skeleton-update: ' "$TMP/out"; }
lock_says() { grep -qx "source $1" "$P/.skeleton/lock"; }
no_cache() { [ ! -e "$CACHE" ]; }

build_remote
new_project

echo "-- first sync, update, re-sync"
UPD --ref "$C1" "$P"; rc=$?
check "a lockless project, --ref c1: exit 0" '[ $rc -eq 0 ]'
check "the lock says source c1" 'lock_says "$C1"'
check "clone/ and trees/c1 exist" '[ -d "$C/clone" ] && [ -d "$C/trees/$C1" ]'
commit_all "$P"
UPD --ref "$C2" "$P"; rc=$?
check "then --ref c2: exit 0" '[ $rc -eq 0 ]'
check "the lock says source c2" 'lock_says "$C2"'
check "trees/c1 is untouched" '[ "$(rev "$C/trees/$C1" HEAD)" = "$C1" ] && [ -z "$(git -C "$C/trees/$C1" status --porcelain)" ]'
commit_all "$P"
UPD --ref "$C2" "$P"; rc=$?
check "--ref c2 again (a re-sync) is allowed" '[ $rc -eq 0 ]'
commit_all "$P"

echo "-- lineage refusals"
UPD --ref "$C1" "$P"; rc=$?
check "going back to c1 is refused" '[ $rc -eq 1 ] && refused && grep -q "never goes back" "$TMP/out"'
check "…naming c2 as the remote's default branch, in the way through" 'grep -q "Pass REF=$C2" "$TMP/out"'
check "…the project is clean and the lock still says c2" 'untouched && lock_says "$C2"'
git -C "$REMOTE" symbolic-ref HEAD refs/heads/other
UPD --ref "$C1" "$P"; rc=$?
git -C "$REMOTE" symbolic-ref HEAD refs/heads/main
check "a default branch switched to one that does not descend from the lock: refused, naming no commit" \
    '[ $rc -eq 1 ] && grep -q "never goes back" "$TMP/out" && ! grep -q "Pass REF=" "$TMP/out" && lock_says "$C2"'
UPD --ref "$SIDE" "$P"; rc=$?
check "a side branch is refused with the same message" '[ $rc -eq 1 ] && grep -q "never goes back" "$TMP/out" && untouched'
new_project; UPD --ref "$U" "$P"; commit_all "$P"
UPD --ref "$C2" "$P"; rc=$?
check "a project synced at an unrelated root: refused as unrelated history" \
    '[ $rc -eq 1 ] && refused && grep -q "no history" "$TMP/out" && untouched && lock_says "$U"'
new_project
OTHER=$TMP/other; mkdir -p "$OTHER"; git_q "$OTHER" init -q; printf x > "$OTHER/f"; commit_all "$OTHER"
mkdir -p "$P/.skeleton"; printf 'source %s\n' "$(rev "$OTHER" HEAD)" > "$P/.skeleton/lock"; commit_all "$P"
UPD --ref "$C2" "$P"; rc=$?
check "a lock naming another repository's commit: refused, pointing at /skeleton-sync from a full checkout" \
    '[ $rc -eq 1 ] && refused && grep -q "/skeleton-sync" "$TMP/out" && grep -q "full checkout" "$TMP/out" && untouched'

echo "-- arguments"
new_project; rm -rf "$CACHE"
bad_ok=1
for r in abc "${C1%?}" "$(printf '%s' "$C1" | tr a-f A-F)" main; do
    UPD --ref "$r" "$P" || true
    grep -q '^skeleton-update: ' "$TMP/out" && [ -z "$(ls -A "$P/.skeleton" | grep -v '^update$')" ] || bad_ok=0
done
check "abc, 39 hex, uppercase hex and main are each refused, the project untouched" '[ $bad_ok -eq 1 ] && untouched'
UPD --ref "$(printf '%s' "$C1" | tr a-f A-F)" "$P"
check "the uppercase refusal says lowercase" 'grep -q "lowercase" "$TMP/out"'
check "no cache directory exists after a malformed REF" no_cache
UPD --ref "" "$P"; rc=$?
check "an empty REF is refused, naming c2" '[ $rc -eq 1 ] && refused && grep -q "$C2" "$TMP/out"'
UPD --ref; rc=$?
check "--ref with no value is refused" '[ $rc -eq 1 ]'
"$P/.skeleton/update" --remote -x --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "--remote -x is refused" '[ $rc -eq 1 ] && refused'
"$P/.skeleton/update" --remote "" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "an empty --remote is refused" '[ $rc -eq 1 ] && refused'
UPD --ref "$C1" --prepare -x "$P"; rc=$?
check "--prepare -x is refused" '[ $rc -eq 1 ] && refused'
UPD --ref "$C1" --prepare "" "$P"; rc=$?
check "an empty --prepare is refused" '[ $rc -eq 1 ] && refused'
UPD --ref "$C1" "$TMP/nope"; rc=$?
check "a project that is not a directory is refused" '[ $rc -eq 1 ] && refused'
check "…and none of those made a cache" no_cache

echo "-- the skeleton itself"
new_project; git_q "$P" remote add origin https://github.com/OSS-Ventures/oss-skeleton.git
UPD --ref "$C2" "$P"; rc=$?
check "a project whose origin is the skeleton is refused, with no clone made" \
    '[ $rc -eq 1 ] && refused && grep -q "skeleton itself" "$TMP/out" && no_cache'
UPD --ref "" "$P"; rc=$?
check "with an empty REF it is still refused as the skeleton" '[ $rc -eq 1 ] && grep -q "skeleton itself" "$TMP/out" && no_cache'
git_q "$P" remote set-url origin file:///nowhere/other-origin
UPD --ref "$C1" "$P"; rc=$?
check "the same project under another origin passes" '[ $rc -eq 0 ] && lock_says "$C1"'
rm -rf "$P/.skeleton/update.gone"
mv "$P/.github/scripts/is-skeleton" "$TMP/is-skeleton.away"; rm -rf "$CACHE"
UPD --ref "$C1" "$P"; rc=$?
check "a missing is-skeleton is refused: the script cannot tell" '[ $rc -eq 1 ] && refused && no_cache'

echo "-- the remote and the cache"
new_project; rm -rf "$CACHE"
BAD=$TMP/not-a-remote.git
"$P/.skeleton/update" --remote "file://$BAD" --ref "$C2" "$P" >"$TMP/out" 2>&1; rc=$?
check "a remote that does not exist is refused with git's line" '[ $rc -eq 1 ] && refused && grep -qi "fatal\|not\|repository" "$TMP/out"'
check "…the project is clean" 'untouched'
new_project; rm -rf "$CACHE"
s=$TMP/skel
git_q "$s" checkout -q -b gone "$C2"; printf g > "$s/g.txt"; git_q "$s" add g.txt; git_q "$s" commit -qm g
git_q "$s" push -q origin gone; G=$(rev "$s" HEAD); git_q "$s" checkout -q main
UPD --ref "$G" "$P"; rc=$?
check "a commit on an advertised branch passes" '[ $rc -eq 0 ]'
git_q "$s" push -q origin --delete gone
new_project
UPD --ref "$G" "$P"; rc=$?
check "after the branch is deleted the commit is refused as on no advertised branch or tag" \
    '[ $rc -eq 1 ] && refused && grep -q "no branch or tag" "$TMP/out" && untouched'
UPD --ref "$C2" "$P"; rc=$?
check "…while c2 still passes" '[ $rc -eq 0 ]'
git_q "$s" checkout -q -b tmp "$C2"; printf t1 > "$s/t1.txt"; git_q "$s" add t1.txt; git_q "$s" commit -qm t1
T1=$(rev "$s" HEAD); git_q "$s" tag vT1; git_q "$s" checkout -q -B tmp "$C2"; printf t2 > "$s/t2.txt"; git_q "$s" add t2.txt; git_q "$s" commit -qm t2
T2=$(rev "$s" HEAD); git_q "$s" tag vT2; git_q "$s" push -q origin vT1 vT2; git_q "$s" checkout -q main; git_q "$s" branch -qD tmp
new_project; rm -rf "$CACHE"
UPD --ref "$T1" "$P"; rc=$?
check "a commit reachable only through a tag passes, and is cached" '[ $rc -eq 0 ]'
git_q "$s" push -q origin --delete vT1
new_project
UPD --ref "$T1" "$P"; rc=$?
check "after the remote deletes that tag, a warm cache refuses it as on no advertised branch or tag" \
    '[ $rc -eq 1 ] && refused && grep -q "no branch or tag" "$TMP/out" && untouched'
new_project; UPD --ref "$T2" "$P"; rc=$?
check "…while a commit under a tag the remote still has passes (must remain allowed)" '[ $rc -eq 0 ]'
new_project; UPD --ref "0000000000000000000000000000000000000001" "$P"; rc=$?
check "a well-formed sha the remote does not serve is refused as not a commit" \
    '[ $rc -eq 1 ] && grep -q "not a commit" "$TMP/out" && untouched'

echo "-- a local-path remote, and credentials in messages"
new_project; rm -rf "$CACHE"
ABSREMOTE=$(cd "$TMP" && pwd -P)/remote.git
RELUPD() { (cd "$TMP" && "$P/.skeleton/update" --remote remote.git "$@") >"$TMP/out" 2>&1; }
RELUPD --ref "$C1" "$P"; rc=$?
check "a remote given relative to the current directory passes" '[ $rc -eq 0 ] && lock_says "$C1"'
check "…its cache key is the key of the absolute path" '[ -d "$CACHE/$(key_of "$ABSREMOTE")/clone" ] && [ "$(ls "$CACHE" | wc -l | tr -d " ")" = 1 ]'
commit_all "$P"
RELUPD --ref "$C1" "$P"; rc=$?
check "…and passes again on the same cache" '[ $rc -eq 0 ]'
new_project
"$P/.skeleton/update" --remote "$TMP/not-a-dir" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "a local path that is not a directory is refused before any cache, naming it" \
    '[ $rc -eq 1 ] && refused && grep -qF "$TMP/not-a-dir is neither a URL nor an existing directory" "$TMP/out" && [ ! -e "$CACHE/$(key_of "$TMP/not-a-dir")" ]'
new_project; rm -rf "$CACHE"
(cd "$TMP" && CDPATH=$TMP && export CDPATH && "$P/.skeleton/update" --remote remote.git --ref "$C1" "$P") >"$TMP/out" 2>&1; rc=$?
check "a relative remote that CDPATH also finds passes, keyed by its absolute path" \
    '[ $rc -eq 0 ] && lock_says "$C1" && [ -d "$CACHE/$(key_of "$ABSREMOTE")/clone" ]'
new_project; rm -rf "$CACHE"
mkdir -p "$TMP/sub"; cp -R "$REMOTE" "$TMP/sub/c:d.git"
(cd "$TMP" && "$P/.skeleton/update" --remote sub/c:d.git --ref "$C1" "$P") >"$TMP/out" 2>&1; rc=$?
check "a relative local path with a colon after a slash is a local path, and passes" '[ $rc -eq 0 ] && lock_says "$C1"'
commit_all "$P"
(cd "$TMP" && "$P/.skeleton/update" --remote sub/c:d.git --ref "$C1" "$P") >"$TMP/out" 2>&1; rc=$?
check "…and passes again on the same cache" '[ $rc -eq 0 ]'
new_project
UPD --ref "$C1" "$P"; rc=$?
check "a file:// remote keeps working (must remain allowed)" '[ $rc -eq 0 ]'
new_project; rm -rf "$CACHE"
SECRETURL=https://user:SECRETTOKEN@127.0.0.1:1/x.git
"$P/.skeleton/update" --remote "$SECRETURL" --ref "" "$P" >"$TMP/out" 2>&1; rc=$?
check "an unreachable remote carrying a credential, empty REF: refused, the token never printed" \
    '[ $rc -eq 1 ] && refused && ! grep -q SECRETTOKEN "$TMP/out"'
"$P/.skeleton/update" --remote "$SECRETURL" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "…and with a REF: refused, the token never printed" '[ $rc -eq 1 ] && refused && ! grep -q SECRETTOKEN "$TMP/out"'
"$P/.skeleton/update" --remote "https://user:SEC'RETTOKEN@127.0.0.1:1/x.git" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "a credential holding an apostrophe is never printed either" '[ $rc -eq 1 ] && refused && ! grep -q RETTOKEN "$TMP/out"'
"$P/.skeleton/update" --remote "https://user:to#SECRETTOKEN@127.0.0.1:1/x.git" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "a credential holding a raw # is never printed" '[ $rc -eq 1 ] && refused && ! grep -q SECRETTOKEN "$TMP/out"'
"$P/.skeleton/update" --remote "https://user:to?SECRETTOKEN@127.0.0.1:1/x.git" --ref "" "$P" >"$TMP/out" 2>&1; rc=$?
check "…nor one holding a raw ?, with an empty REF" '[ $rc -eq 1 ] && refused && ! grep -q SECRETTOKEN "$TMP/out"'
# A tool that is handed a host echoes it with no scheme in front: the stand-ins below fail the
# way git's own lookup does, so nothing is resolved and nothing leaves the machine.
printf '#!/bin/sh\necho "fatal: unable to look up $1" >&2\nexit 1\n' > "$TMP/gitproxy"; chmod +x "$TMP/gitproxy"
GIT_PROXY_COMMAND=$TMP/gitproxy "$P/.skeleton/update" --remote "git://SECRETTOKEN@127.0.0.1:1/x.git" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "a credential a tool echoes with no scheme in front is never printed" \
    '[ $rc -eq 1 ] && refused && grep -q "unable to look up" "$TMP/out" && ! grep -q SECRETTOKEN "$TMP/out"'
for scheme in git ssh; do
    GIT_PROXY_COMMAND=$TMP/gitproxy GIT_SSH_COMMAND=$TMP/gitproxy "$P/.skeleton/update" \
        --remote "$scheme://user:S%45CRETTOKEN@127.0.0.1:1/x.git" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
    check "a password in a $scheme:// URL is refused before any tool runs, and never printed" \
        '[ $rc -eq 1 ] && refused && grep -q "carries a password" "$TMP/out" && ! grep -q CRETTOKEN "$TMP/out" && ! grep -q "unable to look up" "$TMP/out"'
done
"$P/.skeleton/update" --remote "https://user:a b SECRETTOKEN@127.0.0.1:1/x.git" --ref "" "$P" >"$TMP/out" 2>&1; rc=$?
check "a URL holding whitespace is refused without being shown" '[ $rc -eq 1 ] && refused && ! grep -q SECRETTOKEN "$TMP/out"'
GIT_SSH_COMMAND=$TMP/gitproxy "$P/.skeleton/update" --remote "ssh://git@127.0.0.1:1/x.git" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "an ssh:// remote with a user and no password is still tried (must remain allowed)" \
    '[ $rc -eq 1 ] && grep -q "cannot clone ssh://127.0.0.1:1/x.git" "$TMP/out"'
"$P/.skeleton/update" --remote "https://127.0.0.1:1/x.git" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
check "a remote with no credential is shown unchanged (must remain allowed)" '[ $rc -eq 1 ] && grep -qF "https://127.0.0.1:1/x.git" "$TMP/out"'

new_project; rm -rf "$CACHE"
printf '[protocol "ext"]\n\tallow = always\n' > "$GIT_CONFIG_GLOBAL"
"$P/.skeleton/update" --remote "ext::sh -c touch% $TMP/ext-pwned" --ref "$C1" "$P" >"$TMP/out" 2>&1; rc=$?
: > "$GIT_CONFIG_GLOBAL"
check "an ext:: remote is refused even where the user's git allows ext, and its command never ran" \
    '[ $rc -eq 1 ] && refused && [ ! -e "$TMP/ext-pwned" ] && untouched'

echo "-- the lock, interrupted and shallow clones"
new_project; rm -rf "$CACHE"; mkdir -p "$C/lock"
UPD --ref "$C1" "$P"; rc=$?
check "a held lock is refused, naming it" '[ $rc -eq 1 ] && refused && grep -qF "$C/lock" "$TMP/out"'
check "…with nothing written" '[ ! -e "$C/clone" ] && untouched'
rmdir "$C/lock"
UPD --ref "$C1" "$P"; rc=$?
check "once removed the run passes" '[ $rc -eq 0 ] && [ ! -e "$C/lock" ]'
new_project; rm -rf "$CACHE"; mkdir -p "$C/clone.new"; echo x > "$C/clone.new/leftover"
UPD --ref "$C1" "$P"; rc=$?
check "an interrupted clone.new is replaced: clone/ is a clone of the remote" \
    '[ $rc -eq 0 ] && [ ! -e "$C/clone.new" ] && [ "$(git -C "$C/clone" config remote.origin.url)" = "$URL" ]'
new_project; rm -rf "$CACHE"; mkdir -p "$C"
git clone -q --no-checkout --depth 1 "$URL" "$C/clone" >/dev/null 2>&1
UPD --ref "$C1" "$P"; rc=$?
check "a shallow clone is unshallowed" '[ $rc -eq 0 ] && [ "$(git -C "$C/clone" rev-parse --is-shallow-repository)" = false ]'
new_project; mv "$C/clone" "$C/clone.keep"; git clone -q --no-checkout "file://$BAD" "$C/clone" >/dev/null 2>&1 || { mkdir -p "$C/clone"; git_q "$C/clone" init -q; git -C "$C/clone" remote add origin file:///elsewhere; }
UPD --ref "$C1" "$P"; rc=$?
check "a clone/ whose origin is another remote is refused, naming the path, and kept" \
    '[ $rc -eq 1 ] && refused && grep -qF "$C/clone" "$TMP/out" && [ -d "$C/clone" ]'

echo "-- the tree"
new_project; rm -rf "$CACHE"
OUT=$TMP/prepared
"$P/.skeleton/update" --remote "$URL" --ref "$C2" --prepare "$OUT" "$P" >"$TMP/stdout" 2>"$TMP/err"; rc=$?
T=$C/trees/$C2
check "--prepare exits 0 and prints nothing on stdout" '[ $rc -eq 0 ] && [ ! -s "$TMP/stdout" ]'
check "…the file holds exactly one line, the absolute tree path" \
    '[ "$(cat "$OUT")" = "$(cd "$T" && pwd -P)" ] && [ "$(wc -l < "$OUT" | tr -d " ")" = 1 ]'
check "…the tree is on c2 and the project is unchanged" '[ "$(rev "$T" HEAD)" = "$C2" ] && untouched'
echo "edited" > "$T/tools/hook.sh"
UPD --ref "$C2" --prepare "$OUT" "$P"; rc=$?
check "a tree with an edited file is recreated: HEAD c2, clean, exit 0" \
    '[ $rc -eq 0 ] && [ "$(rev "$T" HEAD)" = "$C2" ] && [ -z "$(git -C "$T" status --porcelain)" ]'
git_q "$T" checkout -q --detach "$C1"
UPD --ref "$C2" --prepare "$OUT" "$P"; rc=$?
check "a tree checked out at c1 is recreated too" \
    '[ $rc -eq 0 ] && [ "$(rev "$T" HEAD)" = "$C2" ] && [ -z "$(git -C "$T" status --porcelain)" ]'

echo "-- the cache key"
rm -rf "$HOME/.cache"; new_project
env -u XDG_CACHE_HOME "$P/.skeleton/update" --remote "$URL" --ref "$C1" "$P" >"$TMP/out" 2>&1
check "with XDG_CACHE_HOME unset the cache sits under \$HOME/.cache/oss-skeleton" '[ -d "$HOME/.cache/oss-skeleton/$KEY/clone" ]'
env -u XDG_CACHE_HOME "$P/.skeleton/update" --remote "$URL" --ref "$C1" "$P" >"$TMP/out" 2>&1
check "one remote run twice gives one key" '[ "$(ls "$HOME/.cache/oss-skeleton" | wc -l | tr -d " ")" = 1 ]'
git clone -q --bare "$REMOTE" "$TMP/remote2.git"
new_project
env -u XDG_CACHE_HOME "$P/.skeleton/update" --remote "file://$TMP/remote2.git" --ref "$C1" "$P" >"$TMP/out" 2>&1
check "two remotes give two keys" '[ "$(ls "$HOME/.cache/oss-skeleton" | wc -l | tr -d " ")" = 2 ]'

echo "-- through make"
new_project; rm -rf "$CACHE"; UPD --ref "$C1" "$P"; commit_all "$P"
MK() { make -s --no-print-directory -C "$P" "$@" >"$TMP/out" 2>&1; }
MK skeleton-update REF="$C2" SKELETON_REMOTE="$URL"; rc=$?
check "make skeleton-update REF=c2 exits 0 and the lock says c2" '[ $rc -eq 0 ] && lock_says "$C2"'
commit_all "$P"
MK skeleton-update REF="x'; touch $TMP/pwned; '" SKELETON_REMOTE="$URL"; rc=$?
check "a REF with a quote and a command is refused as malformed, and nothing ran" \
    '[ $rc -ne 0 ] && grep -q "40-character" "$TMP/out" && [ ! -e "$TMP/pwned" ]'
REF='$(shell touch '"$TMP/pwned2"')' MK skeleton-update SKELETON_REMOTE="$URL"; rc=$?
check "a REF holding a make function, passed in the environment, is refused as malformed and nothing ran" \
    '[ $rc -ne 0 ] && grep -q "40-character" "$TMP/out" && [ ! -e "$TMP/pwned2" ]'
printf 'show-ref:\n\t@echo "ref=$$REF"\n' >> "$P/Makefile"; commit_all "$P"
MK show-ref REF=v1; rc=$?
check "a project recipe still sees REF given on the command line (must remain allowed)" \
    '[ $rc -eq 0 ] && grep -qx "ref=v1" "$TMP/out"'
REF=v1 MK show-ref; rc=$?
check "…and REF given in the environment" '[ $rc -eq 0 ] && grep -qx "ref=v1" "$TMP/out"'
MK skeleton-update SKELETON_REMOTE="$URL"; rc=$?
check "an unset REF is refused, naming c2" '[ $rc -ne 0 ] && grep -q "$C2" "$TMP/out"'
rm -f "$TMP/mk.out"
SKELETON_UPDATE_OUT="$TMP/mk.out" MK skeleton-update-prepare REF="$C2" SKELETON_REMOTE="$URL"; rc=$?
check "skeleton-update-prepare writes the tree path into SKELETON_UPDATE_OUT" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/mk.out")" = "$(cd "$C/trees/$C2" && pwd -P)" ]'
printf '$(info parsed)\n' >> "$P/Makefile"; commit_all "$P"; rm -f "$TMP/mk.out"
SKELETON_UPDATE_OUT="$TMP/mk.out" MK skeleton-update-prepare REF="$C2" SKELETON_REMOTE="$URL"; rc=$?
check "…and still holds exactly that path when the Makefile prints while it is parsed" \
    '[ $rc -eq 0 ] && grep -q "^parsed$" "$TMP/out" && [ "$(cat "$TMP/mk.out")" = "$(cd "$C/trees/$C2" && pwd -P)" ]'
rm -rf "$CACHE"
env -u SKELETON_UPDATE_OUT make -s --no-print-directory -C "$P" skeleton-update-prepare REF="$C2" SKELETON_REMOTE="$URL" >"$TMP/out" 2>&1; rc=$?
check "skeleton-update-prepare with no SKELETON_UPDATE_OUT is refused, naming it, with no clone made" \
    '[ $rc -ne 0 ] && grep -q "SKELETON_UPDATE_OUT" "$TMP/out" && no_cache'

sync_test_done
