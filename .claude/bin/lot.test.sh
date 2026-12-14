#!/usr/bin/env bash
# Drive .claude/bin/lot against throwaway repositories made with mktemp. Nothing
# here touches the repository the suite lives in: every case runs inside a fresh
# `git init` under $TMPROOT, with a .gitignore shaped like this skeleton's.
set -uo pipefail

LOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lot"
PASS=0; FAIL=0
TMPROOT=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$TMPROOT"' EXIT
unset LOT_ENV_STRIP LOT_HOOK_CREATE LOT_HOOK_REMOVE LOT_INDEX_WAIT CI CODEGRAPH_DIR CODEGRAPH_FORCE_WATCH CODEGRAPH_NO_WATCH

# The real codegraph never runs here: every PATH entry holding one is dropped,
# and the cases that want an indexer put the fake below in front.
NOCG_PATH=""
IFS=: read -ra PATH_DIRS <<<"$PATH"
for d in "${PATH_DIRS[@]}"; do
    # bash expands a leading ~ in a PATH entry at lookup, so the test must too.
    [ -n "$d" ] && [ ! -x "${d/#\~/$HOME}/codegraph" ] && NOCG_PATH="${NOCG_PATH:+$NOCG_PATH:}$d"
done
export PATH="$NOCG_PATH"
FAKEBIN="$TMPROOT/fakebin"; mkdir -p "$FAKEBIN"
export CG_LOG="$TMPROOT/codegraph.log"
cat >"$FAKEBIN/codegraph" <<'FAKE'
#!/bin/sh
# Fake codegraph. Logs its argv, and for `init` the watch env it was given.
# `init` makes <path>/.codegraph/codegraph.db, as the real one's isInitialized
# reads it, and follows the real watch fallback: hooks go into the git hooks
# dir when CODEGRAPH_NO_WATCH=1, or CG_WSL is set without CODEGRAPH_FORCE_WATCH=1.
#   CG_FAIL       exit 3 before anything
#   CG_PARTIAL    leave .codegraph/ without a database, exit 1
#   CG_DB_FAIL    leave a database, exit 1
#   CG_HOOK       install the hooks whatever the env says
#   CG_DIRTY      leave an untracked file in the tree, outside any hooks dir
#   CG_HANG       write the pid to $CG_HANG, then block until killed; an init
#                 first writes its database, as the real one does before indexing
printf '%s\n' "$*" >>"$CG_LOG"
[ -z "${CG_FAIL:-}" ] || { echo "fake codegraph failing" >&2; exit 3; }
for last; do :; done
if [ -n "${CG_HANG:-}" ]; then
    [ "$1" != init ] || { mkdir -p "$last/.codegraph" && : >"$last/.codegraph/codegraph.db"; }
    echo $$ >"$CG_HANG.tmp" && mv "$CG_HANG.tmp" "$CG_HANG"; exec sleep 300
fi
[ "$1" = init ] || exit 0
printf 'env force=%s nowatch=%s\n' "${CODEGRAPH_FORCE_WATCH-unset}" "${CODEGRAPH_NO_WATCH-unset}" >>"$CG_LOG"
mkdir -p "$last/.codegraph"
[ -z "${CG_PARTIAL:-}" ] || exit 1
: >"$last/.codegraph/codegraph.db"
[ -z "${CG_DB_FAIL:-}" ] || exit 1
[ -z "${CG_DIRTY:-}" ] || : >"$last/stray.txt"
if [ -n "${CG_HOOK:-}" ] || [ "${CODEGRAPH_NO_WATCH:-}" = 1 ] \
   || { [ -n "${CG_WSL:-}" ] && [ "${CODEGRAPH_FORCE_WATCH:-}" != 1 ]; }; then
    hooks=$(cd "$last" && git rev-parse --git-path hooks)
    case "$hooks" in /*) ;; *) hooks="$last/$hooks" ;; esac
    mkdir -p "$hooks" && printf '#!/bin/sh\ncodegraph sync\n' >"$hooks/post-commit"
fi
exit 0
FAKE
chmod +x "$FAKEBIN/codegraph"
CG_PATH="$FAKEBIN:$NOCG_PATH"

ok()   { PASS=$((PASS + 1)); }
bad()  { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$1"; [ -n "${OUT:-}" ] && printf '  output: %s\n' "$OUT"; }
check() { if eval "$2"; then ok; else bad "$1"; fi; }

new_repo() {                              # new_repo <dir> [with-env]
    local d="$TMPROOT/$1"
    mkdir -p "$d" && git -C "$d" init -q -b main
    git -C "$d" config user.email t@example.invalid; git -C "$d" config user.name t
    printf 'worktrees/\n.env\n.env.*\n!.env.example\n.codegraph/\n' >"$d/.gitignore"
    printf 'PORT=1\n' >"$d/.env.example"
    git -C "$d" add .gitignore .env.example && git -C "$d" commit -qm init
    if [ "${2:-}" = with-env ]; then
        printf 'PORT=8080\nSECRET=s3cret\n  DATABASE_URL = postgres://dev\nexport PORT=9090\nPORTAL=keep\n' >"$d/.env"
        chmod 600 "$d/.env"
        printf 'API_KEY=k\n' >"$d/.env.local"
    fi
    REPO="$d"
}

run() {                                   # run <args...>  — sets OUT and RC
    OUT=$(cd "$REPO" && bash "$LOT" "$@" 2>&1); RC=$?
}

# --- refused before acting -------------------------------------------------
new_repo refuse with-env
for bad_name in "" "Up" "a/b" "x;rm" "-lead" "a b"; do
    run create "$bad_name" 1
    check "name '$bad_name' is refused" '[ "$RC" -ne 0 ]'
done
for bad_n in "" 0 10 abc -1 "1 "; do
    run create good "$bad_n"
    check "n '$bad_n' is refused" '[ "$RC" -ne 0 ]'
done
check "nothing was created by a refused create" '[ ! -e "$REPO/worktrees" ] && ! git -C "$REPO" rev-parse -q --verify refs/heads/lot/good >/dev/null'
run create good 1 no-such-ref
check "an unknown base is refused" '[ "$RC" -ne 0 ] && [ ! -e "$REPO/worktrees/good" ]'
run bogus
check "an unknown subcommand is refused" '[ "$RC" -ne 0 ]'

# --- create ----------------------------------------------------------------
new_repo create with-env
run create alpha 3
check "create succeeds" '[ "$RC" -eq 0 ]'
W="$REPO/worktrees/alpha"
check "worktree exists" '[ -f "$W/.gitignore" ]'
check "branch lot/alpha exists and is checked out there" '[ "$(git -C "$W" rev-parse --abbrev-ref HEAD)" = lot/alpha ]'
check ".env copied with unstripped keys" 'grep -qx "SECRET=s3cret" "$W/.env" && grep -qx "PORTAL=keep" "$W/.env"'
check "PORT and DATABASE_URL stripped (incl. spaces and export)" '! grep -qE "^[[:space:]]*(export[[:space:]]+)?(PORT|DATABASE_URL)[[:space:]]*=" "$W/.env"'
check "the copy keeps the source's mode" '[ "$(ls -l "$W/.env" | cut -c1-10)" = "-rw-------" ]'
check ".env.local copied" 'grep -qx "API_KEY=k" "$W/.env.local"'
check "the lot env file names the lot" 'grep -qx "LOT_NAME=alpha" "$W/.env.lot" && grep -qx "LOT_N=3" "$W/.env.lot" && grep -qx "LOT_PORT_OFFSET=3" "$W/.env.lot"'
check "the source .env is untouched" 'grep -qx "PORT=8080" "$REPO/.env"'
check "output names the absolute path" 'grep -qF "$W" <<<"$OUT"'

run create alpha 4
check "an existing name is refused" '[ "$RC" -ne 0 ] && grep -q "lot remove alpha" <<<"$OUT"'
git -C "$REPO" branch lot/beta
run create beta 4
check "an existing branch is refused before a worktree is made" '[ "$RC" -ne 0 ] && [ ! -e "$REPO/worktrees/beta" ]'

LOT_ENV_STRIP="SECRET" run create gamma 5
check "LOT_ENV_STRIP replaces the default list" '! grep -q SECRET "$REPO/worktrees/gamma/.env" && grep -qx "PORT=8080" "$REPO/worktrees/gamma/.env"'
LOT_ENV_STRIP="BAD(KEY" run create delta 6
check "an invalid key in LOT_ENV_STRIP is refused before acting" '[ "$RC" -ne 0 ] && [ ! -e "$REPO/worktrees/delta" ]'

# --- list ------------------------------------------------------------------
run list
check "list shows the lot with its n" '[ "$RC" -eq 0 ] && grep -qE "alpha.*n=3|n=3.*alpha" <<<"$OUT"'

# --- list prints LOT_INFO, allow-listed only --------------------------------
new_repo info
info_lot() {                              # info_lot <name> <n> [LOT_INFO value] — a lot whose .env.lot holds it
    run create "$1" "$2"
    [ $# -lt 3 ] || printf 'LOT_INFO=%s\n' "$3" >>"$REPO/worktrees/$1/.env.lot"
}
line_of() { grep -E "^  $1 " <<<"$OUT"; }
V120=$(printf 'a%.0s' $(seq 1 120)); V121="${V120}a"
info_lot plain 1
run list; PLAIN_LINE=$(line_of plain)
check "a lot with no LOT_INFO keeps today's line" \
    '[ "$PLAIN_LINE" = "$(printf "  %-20s n=%s  ports +%s  %s" plain 1 1 lot/plain)" ] || [ "$PLAIN_LINE" = "$(printf "  %-20s n=%s  ports +%s  %s" plain 1 1 "$(git -C "$REPO/worktrees/plain" rev-parse --abbrev-ref HEAD)")" ]'
info_lot ok 2 "api:8081,db:app_lot_alpha"
run list
check "list ends an allowed LOT_INFO's line with its value" \
    'line_of ok | grep -qE "  api:8081,db:app_lot_alpha$"'
info_lot url 3 "postgres://u:secret@h/db"
info_lot sp 4 "a b"
info_lot esc 5 "$(printf 'a\033[31mb')"
info_lot long 6 "$V121"
info_lot edge 7 "$V120"
run list
check "a URL with a password is refused, never printed" \
    'line_of url | grep -qF "(LOT_INFO refused)" && ! grep -qF secret <<<"$OUT" && ! grep -qF "@" <<<"$OUT"'
check "a value with a space is refused" 'line_of sp | grep -qF "(LOT_INFO refused)"'
check "a value with an escape character is refused and prints no ESC" \
    'line_of esc | grep -qF "(LOT_INFO refused)" && ! grep -q "$(printf "\033")" <<<"$OUT"'
check "a 121-character value is refused" \
    'line_of long | grep -qF "(LOT_INFO refused)" && ! grep -qF "$V121" <<<"$OUT"'
check "a 120-character value is printed" 'line_of edge | grep -qF "  $V120"'
info_lot blank 8 ""
run list
check "an empty LOT_INFO keeps today's line, with no trailing space" \
    '[ "$(line_of blank)" = "$(printf "  %-20s n=%s  ports +%s  %s" blank 8 8 lot/blank)" ]'

# --- hooks -----------------------------------------------------------------
new_repo hooks
LOG="$TMPROOT/hook.log"
LOT_HOOK_CREATE='echo "create $LOT_NAME $LOT_N $LOT_DIR" >>'"$LOG" run create h1 2
check "create hook ran with LOT_NAME, LOT_N, LOT_DIR" '[ "$RC" -eq 0 ] && grep -qx "create h1 2 $REPO/worktrees/h1" "$LOG"'
LOT_HOOK_CREATE='exit 7' run create h2 3
check "a failing create hook fails create" '[ "$RC" -ne 0 ]'
check "and prints the exact cleanup command" 'grep -qF ".claude/bin/lot remove h2" <<<"$OUT"'
check "and leaves the worktree for that command to remove" '[ -d "$REPO/worktrees/h2" ]'

LOT_HOOK_REMOVE='echo "remove $LOT_NAME $LOT_N $LOT_DIR" >>'"$LOG" run remove h1
check "remove succeeds on a merged lot" '[ "$RC" -eq 0 ]'
check "remove hook ran with LOT_NAME, LOT_N, LOT_DIR" 'grep -qx "remove h1 2 $REPO/worktrees/h1" "$LOG"'
check "remove deleted the worktree" '[ ! -e "$REPO/worktrees/h1" ]'
check "remove deleted the branch" '! git -C "$REPO" rev-parse -q --verify refs/heads/lot/h1 >/dev/null'
check "git no longer lists the worktree" '! grep -q "worktrees/h1" <<<"$(git -C "$REPO" worktree list)"'

LOT_HOOK_REMOVE='exit 3' run remove h2
check "a failing remove hook stops before the worktree goes" '[ "$RC" -ne 0 ] && [ -d "$REPO/worktrees/h2" ]'

# --- remove refuses what is in use or unmerged ------------------------------
new_repo guard
run create u1 1
( cd "$REPO/worktrees/u1" && echo x >new.txt && git add new.txt && git commit -qm wip )
LOT_HOOK_REMOVE="echo ran >>$TMPROOT/unmerged.log" run remove u1
check "an unmerged branch is refused" '[ "$RC" -ne 0 ] && [ -d "$REPO/worktrees/u1" ] && grep -q "git branch -D" <<<"$OUT"'
check "and its remove hook did not run" '[ ! -e "$TMPROOT/unmerged.log" ]'

run create u2 2
echo dirty >"$REPO/worktrees/u2/untracked.txt"
run remove u2
check "a worktree with uncommitted changes is refused" '[ "$RC" -ne 0 ] && [ -f "$REPO/worktrees/u2/untracked.txt" ]'

run create u3 3
OUT=$(cd "$REPO/worktrees/u3" && bash "$LOT" remove u3 2>&1); RC=$?
check "removing the lot you are standing in is refused" '[ "$RC" -ne 0 ] && [ -d "$REPO/worktrees/u3" ]'

run remove nope
check "removing an unknown lot is refused" '[ "$RC" -ne 0 ]'

# --- list flags two live lots sharing an n -----------------------------------
new_repo dup
run list
check "list with no lots succeeds and says so" '[ "$RC" -eq 0 ] && grep -q "no lots" <<<"$OUT"'
run create d1 4; run create d2 4
run list
check "list warns when two live lots share an n" 'grep -q "n=4 is used by two live lots" <<<"$OUT"'

# --- must remain allowed ----------------------------------------------------
new_repo plain
run create p1 9
check "a repo with no env files and no hooks still creates" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/p1/.env.lot" ] && [ ! -e "$REPO/worktrees/p1/.env" ]'
check "the tracked .env.example is not treated as an env file to copy" '[ "$(cat "$REPO/worktrees/p1/.env.example")" = "PORT=1" ]'
OUT=$(cd "$REPO/worktrees/p1" && bash "$LOT" create p2 8 2>&1); RC=$?
check "create from inside a lot places the new lot under the main repo root" '[ "$RC" -eq 0 ] && [ -d "$REPO/worktrees/p2" ] && [ ! -e "$REPO/worktrees/p1/worktrees" ]'
run create p3 7 main
check "an explicit base is accepted" '[ "$RC" -eq 0 ]'
run list
check "list shows several lots" 'grep -q p1 <<<"$OUT" && grep -q p3 <<<"$OUT"'
run remove p1
check "a clean, merged lot with no hooks removes" '[ "$RC" -eq 0 ] && [ ! -e "$REPO/worktrees/p1" ]'

# --- review findings ------------------------------------------------------
# A lot whose directory was deleted by hand: git still registers the worktree,
# so the branch cannot go until the stale entry is pruned — and the remove hook
# must not run on a remove that then fails.
new_repo gone
run create g1 1
rm -rf "$REPO/worktrees/g1"
LOT_HOOK_REMOVE='echo x >> "$LOT_DIR.hooklog"' run remove g1
check "a lot whose directory was deleted by hand is removed" \
    '[ "$RC" -eq 0 ] && ! git -C "$REPO" rev-parse -q --verify refs/heads/lot/g1 >/dev/null'
# A plain directory at worktrees/<name> that git does not register is refused
# before the hook, and git status never runs against the main repo for it.
mkdir -p "$REPO/worktrees/d1"
LOT_HOOK_REMOVE='touch "$LOT_DIR.hookran"' run remove d1
check "a directory that is not a registered worktree is refused before the hook" \
    '[ "$RC" -ne 0 ] && [ ! -e "$REPO/worktrees/d1.hookran" ]'

# A project whose .gitignore does not cover .env.lot: refused before acting,
# with the line to add, or every lot would be "dirty" and unremovable.
new_repo noignore
printf 'worktrees/\n.env\n' > "$REPO/.gitignore"
git -C "$REPO" add .gitignore && git -C "$REPO" commit -q -m "ignore less"
run create n1 1
check "an unignored .env.lot is refused before a worktree is made" \
    '[ "$RC" -ne 0 ] && [ ! -e "$REPO/worktrees/n1" ] && grep -q ".env.lot" <<<"$OUT"'

# An env file that cannot be copied fails create, never "env copied".
new_repo unreadable with-env
chmod 000 "$REPO/.env"
run create u1 1
chmod 600 "$REPO/.env"
if [ "$(id -u)" -ne 0 ]; then   # root reads a mode-000 file
    check "an env file that cannot be copied fails create" \
        '[ "$RC" -ne 0 ] && ! grep -q "env copied" <<<"$OUT"'
fi

# Keys stripped with no create hook to put them back: said, not implied.
new_repo nohook with-env
run create h1 1
check "stripping with no create hook warns that the defaults apply" \
    '[ "$RC" -eq 0 ] && grep -qi "no LOT_HOOK_CREATE" <<<"$OUT"'

# --- the code index (docs/lots.md § Worktrees and isolation) ------------------
cg_log() { cat "$CG_LOG" 2>/dev/null; }
cg_reset() { rm -f "$CG_LOG"; }
features_say() {                          # features_say <repo> <stdout> [exit]
    mkdir -p "$1/.skeleton"
    printf 'import sys\nprint(%s)\nsys.exit(%s)\n' "'$2'" "${3:-0}" >"$1/.skeleton/features"
}

check "the suite's PATH reaches no real codegraph" '! PATH="$NOCG_PATH" command -v codegraph >/dev/null'
new_repo cgon; cg_reset
PATH="$CG_PATH" run create c1 1
W="$REPO/worktrees/c1"
check "with codegraph on PATH, create indexes the new worktree" \
    '[ "$RC" -eq 0 ] && [ -f "$W/.codegraph/codegraph.db" ] && grep -qxF "init -y $W" <<<"$(cg_log)"'
check "and the brief says how to keep the index fresh" 'grep -qF "lot sync $W" <<<"$OUT"'
check "the index lock is released after the index" '[ ! -e "$REPO/.git/codegraph-index.lock" ]'
check "an indexed lot still removes cleanly" 'run remove c1; [ "$RC" -eq 0 ] && [ ! -e "$W" ]'

new_repo cgabsent; cg_reset
run create c1 1
check "without codegraph on PATH, create is unchanged and says nothing of it" \
    '[ "$RC" -eq 0 ] && [ ! -e "$REPO/worktrees/c1/.codegraph" ] && ! grep -qi "codegraph\|code index" <<<"$OUT"'
run index "$REPO/worktrees/c1"
check "lot index without codegraph refuses, naming why" '[ "$RC" -ne 0 ] && grep -qF "not on PATH" <<<"$OUT"'

new_repo cgoff; cg_reset
features_say "$REPO" "core lots"
PATH="$CG_PATH" run create c1 1
check "with the codegraph module off, create neither indexes nor mentions it" \
    '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ] && ! grep -qi "codegraph\|code index" <<<"$OUT"'
features_say "$REPO" "" 1
PATH="$CG_PATH" run create c2 2
check "a features reader that fails reads as the module off" '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ]'
features_say "$REPO" "core lots codegraph"
PATH="$CG_PATH" run create c3 3
check "a features reader listing codegraph indexes" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/c3/.codegraph/codegraph.db" ]'

new_repo cgci; cg_reset
CI=true PATH="$CG_PATH" run create c1 1
check "with CI set, create succeeds and never indexes" '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ] && [ ! -e "$REPO/worktrees/c1/.codegraph" ]'
CI=true PATH="$CG_PATH" run index "$REPO/worktrees/c1"
check "with CI set, lot index refuses" '[ "$RC" -ne 0 ] && grep -qF "CI" <<<"$OUT" && [ -z "$(cg_log)" ]'

new_repo cgexist; cg_reset
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/rev" HEAD
mkdir -p "$REPO/worktrees/rev/.codegraph" && echo mine >"$REPO/worktrees/rev/.codegraph/codegraph.db"
PATH="$CG_PATH" run index "$REPO/worktrees/rev"
check "an existing .codegraph is left untouched by lot index" \
    '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ] && [ "$(cat "$REPO/worktrees/rev/.codegraph/codegraph.db")" = mine ]'

new_repo cgfail; cg_reset
CG_FAIL=1 PATH="$CG_PATH" run create c1 1
check "a failing codegraph does not fail the lot" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/c1/.env.lot" ] && grep -q "lot c1 ready" <<<"$OUT"'
check "and leaves a single line naming the retry" '[ "$(grep -c "lot index" <<<"$OUT")" -eq 1 ]'
check "and releases the lock" '[ ! -e "$REPO/.git/codegraph-index.lock" ]'
CG_FAIL=1 PATH="$CG_PATH" run index "$REPO/worktrees/c1"
check "lot index with a failing codegraph fails" '[ "$RC" -ne 0 ]'

new_repo cglock; cg_reset
LOCK="$REPO/.git/codegraph-index.lock"
mkdir "$LOCK" && echo "$$" >"$LOCK/pid"
LOT_INDEX_WAIT=0 PATH="$CG_PATH" run create c1 1
check "a lock held by a live process skips the index, not the lot" \
    '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ] && [ ! -e "$REPO/worktrees/c1/.codegraph" ] && grep -q "lot index" <<<"$OUT"'
check "and the live holder keeps its lock" '[ "$(cat "$LOCK/pid")" = "$$" ]'
LOT_INDEX_WAIT=0 PATH="$CG_PATH" run index "$REPO/worktrees/c1"
check "lot index refuses while a live process holds the lock" '[ "$RC" -ne 0 ] && [ -z "$(cg_log)" ]'
sh -c 'exit 0' & DEAD=$!; wait "$DEAD"
echo "$DEAD" >"$LOCK/pid"
LOT_INDEX_WAIT=0 PATH="$CG_PATH" run index "$REPO/worktrees/c1"
check "a lock left by a dead process is taken over" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/c1/.codegraph/codegraph.db" ] && [ ! -e "$LOCK" ]'
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/w2" HEAD
LOT_INDEX_WAIT=x PATH="$CG_PATH" run index "$REPO/worktrees/w2"
check "a non-numeric LOT_INDEX_WAIT is refused" '[ "$RC" -ne 0 ] && grep -qF "LOT_INDEX_WAIT" <<<"$OUT" && [ ! -e "$REPO/worktrees/w2/.codegraph" ]'

new_repo cgverbs; cg_reset
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/rev" HEAD
PATH="$CG_PATH" run index "$REPO/worktrees/rev"
check "lot index builds an index for a worktree make lot did not make" \
    '[ "$RC" -eq 0 ] && grep -qxF "init -y $REPO/worktrees/rev" <<<"$(cg_log)"'
PATH="$CG_PATH" run index "$REPO/worktrees/nope"
check "lot index refuses a path that is not a directory" '[ "$RC" -ne 0 ]'
mkdir -p "$REPO/worktrees/rev/sub"
PATH="$CG_PATH" run index "$REPO/worktrees/rev/sub"
check "lot index refuses a directory that is not a working tree's root" '[ "$RC" -ne 0 ] && [ ! -e "$REPO/worktrees/rev/sub/.codegraph" ]'
# A working tree of another repository is no lot of this one: nothing runs, no lock is left.
MAIN_REPO="$REPO"; new_repo cgother; OTHER_REPO="$REPO"; REPO="$MAIN_REPO"
mkdir -p "$OTHER_REPO/.codegraph"; : >"$OTHER_REPO/.codegraph/codegraph.db"; cg_reset
for verb in index sync; do
    PATH="$CG_PATH" run "$verb" "$OTHER_REPO"
    check "lot $verb refuses a working tree of another repository, running nothing" \
        '[ "$RC" -ne 0 ] && grep -qF "another repository" <<<"$OUT" && [ -z "$(cg_log)" ] && [ ! -e "$REPO/.git/codegraph-index.lock" ]'
done
cg_reset
for verb in index sync; do
    OUT=$(cd "$REPO" && GIT_DIR="$REPO/.git" PATH="$CG_PATH" bash "$LOT" "$verb" "$OTHER_REPO" 2>&1); RC=$?
    check "an exported GIT_DIR does not let lot $verb take another repository's tree" \
        '[ "$RC" -ne 0 ] && grep -qF "another repository" <<<"$OUT" && [ -z "$(cg_log)" ]'
done
cg_reset
for verb in index sync; do
    OUT=$(cd "$REPO" && GIT_COMMON_DIR="$REPO/.git" PATH="$CG_PATH" bash "$LOT" "$verb" "$OTHER_REPO" 2>&1); RC=$?
    check "an exported GIT_COMMON_DIR does not let lot $verb take another repository's tree" \
        '[ "$RC" -ne 0 ] && grep -qF "another repository" <<<"$OUT" && [ -z "$(cg_log)" ]'
done
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/gd" HEAD; cg_reset
OUT=$(cd "$REPO" && GIT_DIR="$REPO/.git" PATH="$CG_PATH" bash "$LOT" index "$REPO/worktrees/gd" 2>&1); RC=$?
check "  …and with GIT_DIR exported lot index still accepts a worktree of this repository" '[ "$RC" -eq 0 ] && grep -qxF "init -y $REPO/worktrees/gd" <<<"$(cg_log)"'
cg_reset
PATH="$CG_PATH" run index "$REPO"
check "lot index still accepts the main clone itself" '[ "$RC" -eq 0 ] && grep -qxF "init -y $REPO" <<<"$(cg_log)"'
cg_reset
PATH="$CG_PATH" run sync "$REPO/worktrees/rev"
check "lot sync refreshes an indexed tree" '[ "$RC" -eq 0 ] && grep -qxF "sync -q $REPO/worktrees/rev" <<<"$(cg_log)"'
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/bare" HEAD; cg_reset
PATH="$CG_PATH" run sync "$REPO/worktrees/bare"
check "lot sync refuses a tree with no index, naming lot index" '[ "$RC" -ne 0 ] && [ -z "$(cg_log)" ] && grep -qF "lot index" <<<"$OUT"'
CI=1 PATH="$CG_PATH" run sync "$REPO/worktrees/rev"
check "lot sync refuses in CI" '[ "$RC" -ne 0 ] && [ -z "$(cg_log)" ]'

new_repo cgunignored; cg_reset
printf 'worktrees/\n.env\n.env.*\n!.env.example\n' >"$REPO/.gitignore"
git -C "$REPO" add .gitignore && git -C "$REPO" commit -qm "no codegraph ignore"
PATH="$CG_PATH" run create c1 1
check "a repo that does not ignore .codegraph/ gets no index, so the lot stays removable" \
    '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ] && grep -qF ".codegraph/" <<<"$OUT"'

# --- review findings on the code index ---------------------------------------
# codegraph's watch fallback installs git hooks when watching is off; the
# one-shot init must never take it, and a change it makes anyway is reported.
new_repo cghooks; cg_reset
HOOKS="$REPO/.git/hooks"
CODEGRAPH_NO_WATCH=1 PATH="$CG_PATH" run create c1 1
check "init runs with the watch fallback forced off, whatever the caller's env" \
    'grep -qx "env force=1 nowatch=unset" <<<"$(cg_log)"'
check "so CODEGRAPH_NO_WATCH=1 installs no hook and the lot stays clean" \
    '[ "$RC" -eq 0 ] && [ ! -e "$HOOKS/post-commit" ] && [ -z "$(git -C "$REPO/worktrees/c1" status --porcelain)" ]'
CG_WSL=1 PATH="$CG_PATH" run create c2 2
check "a WSL-style watch refusal installs no hook either" '[ "$RC" -eq 0 ] && [ ! -e "$HOOKS/post-commit" ]'
check "and a clean index reports no change" '! grep -qF "codegraph changed" <<<"$OUT"'
CG_HOOK=1 PATH="$CG_PATH" run create c3 3
check "hooks codegraph installs anyway are reported in one line, the lot still made" \
    '[ "$RC" -eq 0 ] && [ "$(grep -c "changed" <<<"$OUT")" -eq 1 ] && grep -qF "$HOOKS" <<<"$OUT"'
rm -f "$HOOKS/post-commit"
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/tracked" HEAD
git -C "$REPO/worktrees/tracked" config core.hooksPath .githooks
CG_HOOK=1 PATH="$CG_PATH" run index "$REPO/worktrees/tracked"
check "hooks written into a tracked hooks dir dirty the tree, and the note names that hooks dir" \
    'grep -qF "codegraph changed" <<<"$OUT" && grep -qF "$REPO/worktrees/tracked/.githooks" <<<"$OUT" \
     && grep -qx "?? .githooks/" <<<"$(git -C "$REPO/worktrees/tracked" status --porcelain)"'
git -C "$REPO/worktrees/tracked" config --unset core.hooksPath
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/dirty" HEAD
CG_DIRTY=1 PATH="$CG_PATH" run index "$REPO/worktrees/dirty"
check "a status change with the hooks dir untouched is reported on its own" \
    '[ "$RC" -eq 0 ] && grep -qF "codegraph changed" <<<"$OUT" && [ ! -e "$HOOKS/post-commit" ]'

# A partial .codegraph/ (no database) is no index: rebuilt, never synced.
new_repo cgpartial; cg_reset
CG_PARTIAL=1 PATH="$CG_PATH" run create c1 1
W="$REPO/worktrees/c1"
check "an init that fails half-way does not fail the lot" '[ "$RC" -eq 0 ] && grep -q "lot index" <<<"$OUT" && [ -d "$W/.codegraph" ]'
cg_reset
PATH="$CG_PATH" run sync "$W"
check "lot sync refuses a partial index instead of reporting it refreshed" \
    '[ "$RC" -ne 0 ] && [ -z "$(cg_log)" ] && grep -qF "lot index" <<<"$OUT"'
PATH="$CG_PATH" run index "$W"
check "lot index rebuilds a partial index rather than calling it built" \
    '[ "$RC" -eq 0 ] && grep -qxF "init -y $W" <<<"$(cg_log)" && [ -f "$W/.codegraph/codegraph.db" ]'
CG_DB_FAIL=1 PATH="$CG_PATH" run create c2 2
check "a failed init leaves no database to pass for an index" '[ "$RC" -eq 0 ] && [ ! -e "$REPO/worktrees/c2/.codegraph/codegraph.db" ]'
cg_reset
PATH="$CG_PATH" run index "$REPO/worktrees/c2"
check "so the retry builds it" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/c2/.codegraph/codegraph.db" ]'

# CODEGRAPH_DIR moves the data dir away from what the checks validate.
new_repo cgdir; cg_reset
CODEGRAPH_DIR=.codegraph-alt PATH="$CG_PATH" run create c1 1
check "with CODEGRAPH_DIR set, create skips the index with a one-line note" \
    '[ "$RC" -eq 0 ] && [ -z "$(cg_log)" ] && [ "$(grep -c "CODEGRAPH_DIR" <<<"$OUT")" -eq 1 ]'
CODEGRAPH_DIR=.codegraph-alt PATH="$CG_PATH" run index "$REPO/worktrees/c1"
check "with CODEGRAPH_DIR set, lot index refuses" '[ "$RC" -ne 0 ] && grep -qF "CODEGRAPH_DIR" <<<"$OUT" && [ -z "$(cg_log)" ]'
CODEGRAPH_DIR= PATH="$CG_PATH" run index "$REPO/worktrees/c1"
check "an empty CODEGRAPH_DIR is no obstacle" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/c1/.codegraph/codegraph.db" ]'
CODEGRAPH_DIR=.codegraph-alt PATH="$CG_PATH" run sync "$REPO/worktrees/c1"
check "with CODEGRAPH_DIR set, lot sync refuses" '[ "$RC" -ne 0 ] && grep -qF "CODEGRAPH_DIR" <<<"$OUT"'

# A lock with no pid: stale once old, held while fresh (its owner is writing it).
new_repo cgnopid; cg_reset
LOCK="$REPO/.git/codegraph-index.lock"
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/t" HEAD
mkdir "$LOCK"
LOT_INDEX_WAIT=0 PATH="$CG_PATH" run index "$REPO/worktrees/t"
check "a fresh lock with no pid yet is respected" '[ "$RC" -ne 0 ] && [ -z "$(cg_log)" ] && [ -d "$LOCK" ]'
touch -t 200001010000 "$LOCK"
LOT_INDEX_WAIT=0 PATH="$CG_PATH" run index "$REPO/worktrees/t"
check "an old lock with no pid is taken over" '[ "$RC" -eq 0 ] && [ -f "$REPO/worktrees/t/.codegraph/codegraph.db" ] && [ ! -e "$LOCK" ]'

# A signal while codegraph runs kills it and frees the lock.
new_repo cgsignal; cg_reset
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/t" HEAD
HANG="$TMPROOT/hang.pid"; rm -f "$HANG"
( cd "$REPO" && CG_HANG="$HANG" PATH="$CG_PATH" exec bash "$LOT" index "$REPO/worktrees/t" ) >/dev/null 2>&1 &
LOTPID=$!
for _ in $(seq 1 500); do [ -s "$HANG" ] && break; sleep 0.02; done
kill -TERM "$LOTPID"; wait "$LOTPID"; LOTRC=$?
CGPID=$(cat "$HANG" 2>/dev/null)
for _ in $(seq 1 500); do kill -0 "$CGPID" 2>/dev/null || break; sleep 0.02; done
check "TERM during an index exits non-zero" '[ "$LOTRC" -ne 0 ]'
check "and kills the codegraph child" '[ -n "$CGPID" ] && ! kill -0 "$CGPID" 2>/dev/null'
check "and releases the lock" '[ ! -e "$REPO/.git/codegraph-index.lock" ]'
check "and drops the half-built database, so a retry indexes again" '[ ! -e "$REPO/worktrees/t/.codegraph/codegraph.db" ]'
PATH="$CG_PATH" run index "$REPO/worktrees/t"
echo good >"$REPO/worktrees/t/.codegraph/codegraph.db"
rm -f "$HANG"
( cd "$REPO" && CG_HANG="$HANG" PATH="$CG_PATH" exec bash "$LOT" sync "$REPO/worktrees/t" ) >/dev/null 2>&1 &
LOTPID=$!
for _ in $(seq 1 500); do [ -s "$HANG" ] && break; sleep 0.02; done
kill -TERM "$LOTPID"; wait "$LOTPID"; LOTRC=$?
check "TERM during a sync leaves the existing index intact" \
    '[ "$LOTRC" -ne 0 ] && [ "$(cat "$REPO/worktrees/t/.codegraph/codegraph.db")" = good ] && [ ! -e "$REPO/.git/codegraph-index.lock" ]'
check "…and the sync really ran, so that is not a refusal read as a pass" '[ -s "$HANG" ]'

# --- the lot directory: overrides.worktrees_dir -------------------------------
set_dir_key() {                           # set_dir_key <repo> <json-value>: project.json with that key
    mkdir -p "$1/.skeleton"
    printf '{"version": 3, "overrides": {"worktrees_dir": %s}}\n' "$2" >"$1/.skeleton/project.json"
}
ignore_dot_worktrees() { printf '.worktrees/\n' >>"$REPO/.gitignore"; }
branch_exists() { git -C "$REPO" rev-parse -q --verify "refs/heads/$1" >/dev/null; }
ROOT_FOR_HOOK=$(cd "$(dirname "$LOT")/../.." && pwd)

new_repo dotdir with-env
set_dir_key "$REPO" '".worktrees"'; ignore_dot_worktrees
run create w1 1
check "a project naming .worktrees gets its lot there, on lot/w1, with the env file copied" \
    '[ "$RC" -eq 0 ] && grep -qx "SECRET=s3cret" "$REPO/.worktrees/w1/.env" && [ "$(git -C "$REPO/.worktrees/w1" rev-parse --abbrev-ref HEAD)" = lot/w1 ] && grep -qF "$REPO/.worktrees/w1" <<<"$OUT" && [ ! -e "$REPO/worktrees" ]'
HOOKIN() { jq -n --arg p "$1" '{tool_name:"Write", tool_input:{file_path:$p, content:"x"}}' \
    | CLAUDE_PROJECT_DIR="$REPO" HOME=/nonexistent-home bash "$ROOT_FOR_HOOK/.claude/hooks/dangerous-actions-blocker.sh" >/dev/null 2>&1; }
HOOKIN "$REPO/.worktrees/w1/.env"; HRC=$?
check "the real hook allows a Write of the secret file in a lot under .worktrees" '[ "$HRC" -ne 2 ]'
HOOKIN "$REPO/.env"; HRC=$?
check "and still blocks a Write of the main checkout's secret file (must remain refused)" '[ "$HRC" -eq 2 ]'

new_repo dotnoignore with-env
set_dir_key "$REPO" '".worktrees"'
run create w1 1
check ".worktrees not ignored is refused before acting, naming the line to add" \
    '[ "$RC" -ne 0 ] && grep -qF ".worktrees/" <<<"$OUT" && [ ! -e "$REPO/.worktrees" ] && ! branch_exists lot/w1'
new_repo defnoignore
printf '.env\n.env.*\n' >"$REPO/.gitignore"; git -C "$REPO" add .gitignore; git -C "$REPO" commit -qm x
run create w1 1
check "the default directory is refused too when git does not ignore it" \
    '[ "$RC" -ne 0 ] && grep -qF "worktrees/" <<<"$OUT" && [ ! -e "$REPO/worktrees" ] && ! branch_exists lot/w1'

new_repo badval with-env
set_dir_key "$REPO" '"lots"'
run create w1 1
check "a worktrees_dir outside the closed list is refused, naming the key, nothing made" \
    '[ "$RC" -ne 0 ] && grep -qF "worktrees_dir" <<<"$OUT" && [ ! -e "$REPO/lots" ] && [ ! -e "$REPO/worktrees" ] && ! branch_exists lot/w1'
set_dir_key "$REPO" '"../out"'
run create w1 1
check "a traversing value is refused, nothing made" '[ "$RC" -ne 0 ] && [ ! -e "$REPO/../out" ] && ! branch_exists lot/w1'
printf '{ not json\n' >"$REPO/.skeleton/project.json"
run create w1 1
check "a project.json that does not parse is refused, nothing made" '[ "$RC" -ne 0 ] && ! branch_exists lot/w1 && [ ! -e "$REPO/worktrees" ]'

# list and remove read no key: a lot is found where git registers it.
new_repo switch with-env
ignore_dot_worktrees
run create old 1
set_dir_key "$REPO" '".worktrees"'
run create new 2
run list
check "list shows each lot under its own directory line" \
    'grep -qxF "lots under $REPO/worktrees:" <<<"$OUT" && grep -qxF "lots under $REPO/.worktrees:" <<<"$OUT" && grep -qE "^  old +n=1" <<<"$OUT" && grep -qE "^  new +n=2" <<<"$OUT"'
run remove old
check "a lot made before the switch is removed, worktree and branch" \
    '[ "$RC" -eq 0 ] && [ ! -e "$REPO/worktrees/old" ] && ! branch_exists lot/old'
run remove new
check "a lot made after the switch is removed too" '[ "$RC" -eq 0 ] && [ ! -e "$REPO/.worktrees/new" ] && ! branch_exists lot/new'
run list
check "list with no lots keeps its line (must remain allowed)" '[ "$RC" -eq 0 ] && grep -q "no lots" <<<"$OUT"'

new_repo detach with-env
ignore_dot_worktrees; set_dir_key "$REPO" '".worktrees"'
run create dt 3
git -C "$REPO/.worktrees/dt" checkout -q --detach
run list
check "a lot detached by hand is still listed" 'grep -qE "^  dt +n=3" <<<"$OUT"'
run remove dt
check "and removed through its lot file" '[ "$RC" -eq 0 ] && [ ! -e "$REPO/.worktrees/dt" ]'

new_repo switched with-env
run create sw 1
git -C "$REPO/worktrees/sw" switch -q -c feat/x
run list
check "a lot whose branch was switched is still listed, with its branch" 'grep -qE "^  sw +n=1 .*feat/x" <<<"$OUT"'
git -C "$REPO" worktree add -q --detach "$REPO/worktrees/stray"
run list
check "a stray registered entry with no lot file is listed as not made by lot" 'grep -qE "^  stray .*not made by" <<<"$OUT"'
run remove stray
check "removing the stray stays refused (must remain refused)" '[ "$RC" -ne 0 ] && [ -d "$REPO/worktrees/stray" ] && grep -q "not a registered lot worktree" <<<"$OUT"'
run remove sw
check "a lot whose branch was switched is removed, worktree included" '[ "$RC" -eq 0 ] && [ ! -e "$REPO/worktrees/sw" ]'
run list
check "the stray is still listed after, and never removed" 'grep -qE "^  stray " <<<"$OUT" && ! grep -qE "^  sw " <<<"$OUT"'

# The four copies of the closed list are one list.
KEYS_VALUES=$(python3 -I "$ROOT_FOR_HOOK/.skeleton/render_overrides.py" --keys | awk -F'\t' '$1 == "worktrees_dir" {print $3}' | tr ',' '\n' | sort)
names_of() { sed -n 's/^ *\(local \)\{0,1\}WORKTREE_DIRS=(\(.*\))$/\2/p' "$1" | tr ' ' '\n' | sort; }
check "the reader's worktrees_dir values equal WORKTREE_DIRS in the hook" \
    '[ -n "$KEYS_VALUES" ] && [ "$KEYS_VALUES" = "$(names_of "$ROOT_FOR_HOOK/.claude/hooks/dangerous-actions-blocker.sh")" ]'
check "and in allowlist-reach" '[ "$KEYS_VALUES" = "$(names_of "$ROOT_FOR_HOOK/.claude/bin/allowlist-reach")" ]'
check "and in lot itself" '[ "$KEYS_VALUES" = "$(names_of "$ROOT_FOR_HOOK/.claude/bin/lot")" ]'

# --- docs/lots.md owns the lots rules AGENTS.md points at ---------------------
ROOT=$(cd "$(dirname "$LOT")/../.." && pwd)
DOC="$ROOT/docs/lots.md"
section() { awk -v h="## $1" '$0 == h {on=1; next} /^## / {on=0} on' "$DOC"; }
for h in "Planning in lots" "The lot brief" "Worktrees and isolation" "Building a wave" "Reviewing lots" "After the merge"; do
    check "docs/lots.md has the section '$h'" 'grep -qxF "## $h" "$DOC"'
done
BRIEF=$(section "The lot brief")
for need in "the goal" "the files it owns" "the files it may" "the seams it must honour" "the tests it must land" "file:function" "stops and says so"; do
    check "the lot brief names '$need'" 'grep -qF "$need" <<<"$BRIEF"'
done
check "the registry files stay the integrator's, in the plan rules" \
    'grep -qF "stay the integrator" <<<"$(section "Planning in lots")"'
check "the cleanup section names lot-list and lot-remove" \
    'S=$(section "After the merge"); grep -qF "make lot-list" <<<"$S" && grep -qF "make lot-remove" <<<"$S"'
# docs/lots.md ships with the lots module whether or not codex is on, so it
# never assumes the full-review skill exists, and still says the assembled diff is on Opus.
check "the review section does not assume full-review, and keeps the assembled diff on Opus" \
    'S=$(section "Reviewing lots"); ! grep -qF "door to \`full-review\`" <<<"$S" && grep -qF "on Opus" <<<"$S"'

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
