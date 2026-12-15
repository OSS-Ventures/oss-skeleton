#!/usr/bin/env bash
# Self-check for .github/agent-migration-check: what a Maestro run may do in a
# migration directory configured in .github/agent-migrations — add a
# migration, its checksum line and its list entries, never edit what is there.
# No network: `git` runs on a scratch repository whose `main` has gained a
# migration the base does not have, which is the race the number check exists
# for.
#
# The script reads its config from beside itself, so every case runs a copy of
# it in a scratch directory holding the config under test. The shipped config
# is run once, through the real script, to prove it is inert.
# Run: bash .github/agent-migration-check.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/agent-migration-check"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# configured <dir> <config text>: a copy of the script beside that config.
configured() {
    mkdir -p "$1"
    cp "$SCRIPT" "$1/agent-migration-check" 2>/dev/null || : > "$1/agent-migration-check"
    cp "$HERE/agent-write-boundary" "$1/agent-write-boundary"
    printf '%s' "$2" > "$1/agent-migrations"
}

M=back-end/migrations
O=db/other
CONFIG="# the test config
$M/  width=6  suffix=.up.sql  checksums=checksums.txt  append=expected_tables.txt
$O/  width=4  suffix=.sql
"
CFG="$TMP/cfg"
configured "$CFG" "$CONFIG"

REPO="$TMP/repo"
mkdir -p "$REPO/$M" "$REPO/$O" "$REPO/src"
git -C "$REPO" init -q
git -C "$REPO" config user.name t; git -C "$REPO" config user.email t@t
printf 'CREATE TABLE a ();\n' > "$REPO/$M/000001_first.up.sql"
printf 'CREATE TABLE b ();\n' > "$REPO/$M/000002_second_table.up.sql"
printf 'DROP TABLE b;\n' > "$REPO/$M/000002_second_table.down.sql"
printf 'package migrations\n' > "$REPO/$M/migrations.go"
printf 'package migrations\n\nfunc TestOld(t *testing.T) {}\n' > "$REPO/$M/existing_test.go"
printf '# header\na\nb\nschema_migrations\n' > "$REPO/$M/expected_tables.txt"
printf 'CREATE TABLE o ();\n' > "$REPO/$O/0001_init.sql"
printf 'x\n' > "$REPO/src/a.ts"
sum() { printf '%s  %s\n' "$(shasum -a 256 "$1" | cut -d' ' -f1)" "$(basename "$1")"; }
{ sum "$REPO/$M/000001_first.up.sql"; sum "$REPO/$M/000002_second_table.up.sql"; } > "$REPO/$M/checksums.txt"
git -C "$REPO" add -A && git -C "$REPO" commit -qm base
BASE=$(git -C "$REPO" rev-parse HEAD)
# main, as publish fetches it: one migration ahead of the base.
printf 'CREATE TABLE c ();\n' > "$REPO/$M/000003_landed.up.sql"
sum "$REPO/$M/000003_landed.up.sql" >> "$REPO/$M/checksums.txt"
git -C "$REPO" add -A && git -C "$REPO" commit -qm landed
MAIN=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q "$BASE"

# Helpers for a case's worktree edit, all relative to the repo root.
add() { mkdir -p "$(dirname "$REPO/$1")"; printf '%s\n' "${2:-SELECT 1;}" > "$REPO/$1"; }
append_sum() { sum "$REPO/$M/$1" >> "$REPO/$M/checksums.txt"; }
migration() { add "$M/$1"; append_sum "$1"; }

# case_ <name> <edit…>: the edit, staged into a throwaway index on the base —
# what `git apply --cached` leaves publish — then the worktree reset, and the
# check run with that index. $SUT is the script under test.
SUT="$CFG/agent-migration-check"
case_() {
    local name=$1; shift
    (cd "$REPO" && eval "$*")
    local idx="$TMP/$name.idx" base=${CASE_BASE:-$BASE}; rm -f "$idx"
    GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree "$base"
    GIT_INDEX_FILE="$idx" git -C "$REPO" add -A
    git -C "$REPO" reset -q --hard; git -C "$REPO" clean -fdq
    run_check "$name" "$idx" "$base"
}
run_check() {  # <name> <index> <base>
    : > "$TMP/$1.out"
    (cd "$REPO" && GIT_INDEX_FILE="$2" GITHUB_OUTPUT="$TMP/$1.out" \
        python3 -I "$SUT" "$3" "$MAIN" >"$TMP/$1.log" 2>"$TMP/$1.err")
    echo $? > "$TMP/$1.rc"
}
# case_staged <name> <path>…: each path staged as a new blob straight into a
# throwaway index on the base. The worktree cannot spell these: on a
# case-insensitive clone, `back-end/Migrations/x` IS `back-end/migrations/x`.
case_staged() {
    local name=$1; shift
    local idx="$TMP/$name.idx" path blob; rm -f "$idx"
    GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree "$BASE"
    for path in "$@"; do
        blob=$(printf 'SELECT 1;\n' | git -C "$REPO" hash-object -w --stdin)
        GIT_INDEX_FILE="$idx" git -C "$REPO" update-index --add --cacheinfo "100644,$blob,$path"
    done
    run_check "$name" "$idx" "$BASE"
}
passes() { grep -qx 0 "$TMP/$1.rc" && [ ! -s "$TMP/$1.out" ]; }
marked() { grep -qx -- "::maestro-refused::$2" "$TMP/$1.err"; }
markers_are() { [ "$(grep -c '^::maestro-refused::' "$TMP/$1.err")" -eq "$2" ]; }
refused() { grep -qx 1 "$TMP/$1.rc" && grep -qF -- "$2" "$TMP/$1.out" \
    && [ "$(wc -l < "$TMP/$1.out")" -eq 1 ]; }

echo "agent-migration-check — inert until configured"

# The skeleton's pristine template, never the project's seeded copy beside the
# script: a project that configured its directories has edited that one.
PRISTINE="$HERE/../.skeleton/seeded/agent-migrations"
mkdir -p "$TMP/shipped-cfg" && cp "$SCRIPT" "$PRISTINE" "$HERE/agent-write-boundary" "$TMP/shipped-cfg/"
SUT="$TMP/shipped-cfg/agent-migration-check"
case_ shipped "printf 'more\n' >> \"\$M/000001_first.up.sql\""
check "the shipped config configures nothing: an edit to a migration passes" passes shipped
check "…saying no directory is configured" grep -q "no migration directory is configured" "$TMP/shipped.log"
if bash "$HERE/scripts/is-skeleton" "$HERE/.."; then
    check "the skeleton's own .github/agent-migrations is identical to the owned seeded template" \
        cmp -s "$HERE/agent-migrations" "$PRISTINE"
fi
configured "$TMP/empty" "# only a comment

"
SUT="$TMP/empty/agent-migration-check"
case_ empty "rm \"\$M/000001_first.up.sql\""
check "a config of comments and blank lines is inert: a deleted migration passes" passes empty
(cd "$REPO" && env -u GIT_INDEX_FILE python3 -I "$SUT" "$BASE" "$MAIN" >/dev/null 2>&1); echo $? > "$TMP/empty_noindex.rc"
check "…and needs no throwaway index to say so" grep -qx 0 "$TMP/empty_noindex.rc"
SUT="$CFG/agent-migration-check"

echo "agent-migration-check — what may be added"

case_ one 'migration 000004_new_table.up.sql'
check "a migration numbered next above main, with its checksum line appended, passes" passes one
check "…and says what it added" grep -q "adds 000004_new_table.up.sql" "$TMP/one.log"
case_ two 'migration 000004_a.up.sql; migration 000005_b.up.sql'
check "two consecutive migrations with their lines in order pass" passes two
case_ none 'add src/a.ts y'
check "a patch touching no configured directory passes" passes none
check "…saying it adds none" grep -q "adds none" "$TMP/none.log"
case_ other_ok 'add "$O/0002_next.sql"'
check "in a directory with no checksum file, a bare next migration passes" passes other_ok
case_ both 'migration 000004_a.up.sql; add "$O/0002_next.sql"'
check "an addition to each configured directory at once passes" passes both

echo "agent-migration-check — what is never changed"

for target in 000001_first.up.sql 000002_second_table.down.sql migrations.go existing_test.go; do
    case_ "edit_$target" "printf 'more\n' >> \"\$M/$target\""
    check "modifying the existing $target is refused" refused "edit_$target" "modifies, deletes or renames"
done
case_ edit_other "printf 'more\n' >> \"\$O/0001_init.sql\""
check "modifying a migration in the second directory is refused" refused edit_other "modifies, deletes or renames"
case_ delete 'rm "$M/000002_second_table.up.sql"'
check "deleting a migration is refused" refused delete "modifies, deletes or renames"
case_ rename 'git mv "$M/000002_second_table.up.sql" "$M/000004_second_table.up.sql"; append_sum 000004_second_table.up.sql'
check "renaming a migration to a new number is refused, by its delete side" refused rename "modifies, deletes or renames"
case_ delsums 'rm "$M/checksums.txt"'
check "deleting the checksum file is refused" refused delsums "modifies, deletes or renames"
case_ chmod 'chmod +x "$M/000001_first.up.sql"'
check "a mode change on a migration is refused" refused chmod "modifies, deletes or renames"

echo "agent-migration-check — naming"

NAME="is not a migration named as configured"
for bad in 0004_short.up.sql 000004_Upper.up.sql 000004_a.down.sql 000004-dash.up.sql 000004_a.sql 000004_.up.sql notes.md helper.go Bad_test.go sub/000004_a.up.sql; do
    label=${bad//[^A-Za-z0-9]/_}
    case_ "name_$label" "add \"\$M/$bad\"; append_sum '$bad' 2>/dev/null || :"
    check "adding $bad is refused" refused "name_$label" "$NAME"
done
check "…with a fixed problem that names no path" bash -c "! grep -q 'helper' '$TMP/name_helper_go.out'"
check "…while the log names it" grep -q "helper.go" "$TMP/name_helper_go.err"
case_ other_name 'add "$O/000002_wide.sql"'
check "a name of another directory's width is refused" refused other_name "$NAME"
case_ symlink 'ln -s 000001_first.up.sql "$M/000004_link.up.sql"; append_sum 000004_link.up.sql'
check "a migration that is a symbolic link is refused" refused symlink "not a regular file"
case_ exec 'migration 000004_a.up.sql; chmod +x "$M/000004_a.up.sql"'
check "an executable migration is refused" refused exec "not a regular file"

echo "agent-migration-check — another spelling of a configured directory"

FOLD="spells a configured migration directory another way"
case_staged fold_upper "back-end/Migrations/000001_x.up.sql"
check "back-end/Migrations/, the directory in another case, is refused" refused fold_upper "$FOLD"
case_staged fold_long_s "back-end/migration$(printf '\xc5\xbf')/000001_x.up.sql"
check "back-end/migrationſ/, the directory under Unicode casefold, is refused" refused fold_long_s "$FOLD"
case_staged fold_zwsp "back-end/mig$(printf '\xe2\x80\x8b')rations/000001_x.up.sql"
check "back-end/mig<U+200B>rations/, the directory with an invisible character inside, is refused" refused fold_zwsp "$FOLD"
case_staged fold_parent "Back-End/migrations/000001_x.up.sql"
check "Back-End/migrations/, a parent in another case, is refused" refused fold_parent "$FOLD"
check "…with a fixed problem that names no path" bash -c "! grep -q 'Migrations' '$TMP/fold_upper.out'"
case_staged fold_plain "back-end/migrations/000004_plain.up.sql"
check "the plain spelling is not refused as another spelling (must remain allowed)" bash -c "grep -qx 1 '$TMP/fold_plain.rc' && grep -qF 'does not gain exactly one' '$TMP/fold_plain.out' && ! grep -q '$FOLD' '$TMP/fold_plain.out'"
case_staged fold_archive "back-end/migrations_archive/x.sql"
check "a sibling sharing the directory's prefix, migrations_archive/, passes" passes fold_archive
case_staged fold_src "src/a.py"
check "a path elsewhere, src/a.py, passes" passes fold_src

echo "agent-migration-check — numbering"

case_ belowmain 'migration 000003_mine.up.sql'
check "a number above the base but not above main is refused" refused belowmain "main gained a migration"
check "…telling the human to re-apply maestro:go" refused belowmain "re-apply maestro:go"
case_ belowbase 'migration 000002_again.up.sql'
check "a number the base already holds is refused" refused belowbase "highest on the commit it was built on"
case_ gap 'migration 000004_a.up.sql; migration 000006_b.up.sql'
check "two migrations that skip a number are refused" refused gap "numbered consecutively"
case_ twice 'migration 000004_a.up.sql; migration 000004_b.up.sql'
check "two migrations sharing one number are refused" refused twice "numbered consecutively"
case_ skip 'migration 000005_a.up.sql'
check "a number above main by more than one is refused: it must be exactly next" refused skip "exactly one above"
case_ other_skip 'add "$O/0003_x.sql"'
check "each directory is numbered on its own: a skip in the second is refused" refused other_skip "exactly one above"

echo "agent-migration-check — the checksum file"

case_ nosum 'add "$M/000004_a.up.sql"'
check "a migration with no checksum line is refused" refused nosum "exactly one \`<sha256>  <file>\` line"
case_ wronghash 'add "$M/000004_a.up.sql"; printf "%064d  000004_a.up.sql\n" 0 >> "$M/checksums.txt"'
check "a checksum line that is not the file's hash is refused" refused wronghash "each that file's own hash"
case_ onespace 'add "$M/000004_a.up.sql"; sum "$M/000004_a.up.sql" | sed "s/  / /" >> "$M/checksums.txt"'
check "a checksum line in another format is refused" refused onespace "exactly one"
case_ order 'add "$M/000004_a.up.sql"; add "$M/000005_b.up.sql"; append_sum 000005_b.up.sql; append_sum 000004_a.up.sql'
check "checksum lines out of number order are refused" refused order "in number order"
case_ extra 'migration 000004_a.up.sql; printf "%064d  000009_ghost.up.sql\n" 0 >> "$M/checksums.txt"'
check "an extra checksum line beside the right one is refused" refused extra "exactly one"
case_ junk 'printf "%064d  000009_ghost.up.sql\n" 0 >> "$M/checksums.txt"'
check "a checksum line with no migration added is refused" refused junk "exactly one"
case_ prepend 'add "$M/000004_a.up.sql"; { sum "$M/000004_a.up.sql"; cat "$M/checksums.txt"; } > s; mv s "$M/checksums.txt"'
check "a checksum line inserted anywhere but the end is refused" refused prepend "other than by lines appended"
REWRITE='migration 000004_a.up.sql; sed -i.bak "1y/0123456789abcdef/123456789abcdef0/" "$M/checksums.txt"; rm "$M/checksums.txt.bak"'
case_ rewrite "$REWRITE"
check "an existing checksum line rewritten beside an append is refused" refused rewrite "other than by lines appended"
case_ nonewline 'add "$M/000004_a.up.sql"; sum "$M/000004_a.up.sql" | tr -d "\n" >> "$M/checksums.txt"'
check "an appended line with no final newline is refused" refused nonewline "exactly one"
case_ sums_mode 'migration 000004_a.up.sql; chmod +x "$M/checksums.txt"'
check "a valid checksum append that also makes the file executable is refused" refused sums_mode "changes mode"
case_ tables_mode 'migration 000004_a.up.sql; table c; chmod +x "$M/expected_tables.txt"'
check "a valid list append that also makes the list executable is refused" refused tables_mode "changes mode"
case_ mode_kept 'migration 000004_a.up.sql; table c'
check "the same appends with both modes unchanged pass" passes mode_kept

# Two more bases, each one commit on the base: the checksum file without its
# final newline, and the checksum file empty.
git -C "$REPO" checkout -q "$BASE"
printf '%s' "$(cat "$REPO/$M/checksums.txt")" > "$REPO/$M/checksums.txt"
git -C "$REPO" commit -qam nonewline; NONL=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q "$BASE"
: > "$REPO/$M/checksums.txt"
git -C "$REPO" commit -qam emptysums; EMPTYSUMS=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q "$NONL"
CASE_BASE=$NONL case_ base_nonl 'migration 000004_a.up.sql'
check "a checksum file the base left without a final newline is refused as such" refused base_nonl "does not end in a newline"
git -C "$REPO" checkout -q "$EMPTYSUMS"
CASE_BASE=$EMPTYSUMS case_ base_empty 'migration 000004_a.up.sql'
check "an empty checksum file on the base takes its first line" passes base_empty
git -C "$REPO" checkout -q "$BASE"

echo "agent-migration-check — the append-only list"

T='"$M/expected_tables.txt"'
table() { printf '%s\n' "$@" >> "$M/expected_tables.txt"; }
case_ tables_ok "migration 000004_new_table.up.sql; table new_table"
check "a migration with its list entry appended passes" passes tables_ok
case_ tables_two "migration 000004_a.up.sql; table c_one c_two"
check "two entries appended beside a migration pass" passes tables_two
case_ tables_alone "table new_table"
check "an entry appended with no migration added is refused" refused tables_alone "the patch adds no migration"
case_ tables_remove "migration 000004_a.up.sql; sed -i.bak '/^b\$/d' $T; rm $T.bak"
check "a line removed from it is refused" refused tables_remove "list changes other than by lines appended"
case_ tables_reorder "migration 000004_a.up.sql; printf '# header\nb\na\nschema_migrations\nc\n' > $T"
check "its lines reordered beside an append are refused" refused tables_reorder "list changes other than by lines appended"
case_ tables_edit "migration 000004_a.up.sql; sed -i.bak 's/^a\$/a_renamed/' $T; rm $T.bak; table c"
check "a line edited beside an append is refused" refused tables_edit "list changes other than by lines appended"
for bad in Upper new-table 1table '#comment' '' 'two words'; do
    label=${bad:-empty}; label=${label//[^a-z0-9]/_}
    case_ "tables_bad_$label" "migration 000004_a.up.sql; table '$bad'"
    check "appending '$bad' is refused" refused "tables_bad_$label" "is not a lowercase identifier"
done
case_ tables_dup "migration 000004_a.up.sql; table b"
check "appending an entry the list already holds is refused" refused tables_dup "already holds"
case_ tables_dup2 "migration 000004_a.up.sql; table c c"
check "appending one entry twice is refused" refused tables_dup2 "already holds"
case_ tables_nonl "migration 000004_a.up.sql; printf c >> $T"
check "an appended entry with no final newline is refused" refused tables_nonl "is not a lowercase identifier"
case_ tables_rm "migration 000004_a.up.sql; rm $T"
check "deleting it is refused" refused tables_rm "modifies, deletes or renames"

echo "agent-migration-check — the config, failing closed"

MALFORMED="is malformed or missing"
bad_config() {  # <name> <config text>
    configured "$TMP/cfg_$1" "$2"
    SUT="$TMP/cfg_$1/agent-migration-check" case_ "cfg_$1" 'add src/a.ts y'
    check "a config with $3 is refused (exit 1)" refused "cfg_$1" "$MALFORMED"
}
bad_config nowidth "$M/ suffix=.up.sql
" "no width"
bad_config nosuffix "$M/ width=6
" "no suffix"
bad_config unknown "$M/ width=6 suffix=.up.sql refuse=.go
" "an unknown key"
bad_config dupkey "$M/ width=6 width=4 suffix=.up.sql
" "a key given twice"
bad_config zero "$M/ width=0 suffix=.up.sql
" "a width of 0"
bad_config wide "$M/ width=13 suffix=.up.sql
" "a width over 12"
bad_config notnum "$M/ width=six suffix=.up.sql
" "a width that is not a number"
bad_config nodot "$M/ width=6 suffix=sql
" "a suffix without its leading dot"
bad_config noslash "back-end/migrations width=6 suffix=.up.sql
" "a directory without its trailing slash"
bad_config abs "/back-end/migrations/ width=6 suffix=.up.sql
" "an absolute directory"
bad_config dotdot "back-end/../migrations/ width=6 suffix=.up.sql
" "a .. segment"
bad_config glob "back-end/*/ width=6 suffix=.up.sql
" "a glob character in the directory"
bad_config twice "$M/ width=6 suffix=.up.sql
$M/ width=4 suffix=.sql
" "one directory twice"
bad_config nested "$M/ width=6 suffix=.up.sql
$M/sub/ width=4 suffix=.sql
" "one directory inside another"
bad_config samefile "$M/ width=6 suffix=.up.sql checksums=list.txt append=list.txt
" "one file as both checksum file and list"
bad_config slashfile "$M/ width=6 suffix=.up.sql checksums=sub/sums.txt
" "a checksum file that is not a plain name"
bad_config inline "$M/ width=6 suffix=.up.sql # trailing
" "an inline comment"
mkdir -p "$TMP/cfg_missing"; cp "$SCRIPT" "$TMP/cfg_missing/agent-migration-check"; cp "$HERE/agent-write-boundary" "$TMP/cfg_missing/"
SUT="$TMP/cfg_missing/agent-migration-check" case_ cfg_missing 'add src/a.ts y'
check "a missing config is refused (exit 1)" refused cfg_missing "$MALFORMED"
check "…naming the bad line in the log only" grep -q "refuse=.go" "$TMP/cfg_unknown.err"
check "…a line the problem does not quote" bash -c "! grep -q 'refuse' '$TMP/cfg_unknown.out'"

BOUNDARY_PROBLEM="the write boundary beside this script cannot be loaded"
mkdir -p "$TMP/cfg_noboundary"; cp "$SCRIPT" "$TMP/cfg_noboundary/agent-migration-check"; printf '%s' "$CONFIG" > "$TMP/cfg_noboundary/agent-migrations"
SUT="$TMP/cfg_noboundary/agent-migration-check" case_ cfg_noboundary 'add src/a.ts y'
check "a missing write boundary is refused (exit 1) with its fixed problem, never a traceback" refused cfg_noboundary "$BOUNDARY_PROBLEM"
check "…and prints no traceback" bash -c "! grep -q Traceback '$TMP/cfg_noboundary.err'"
mkdir -p "$TMP/cfg_badboundary"; cp "$SCRIPT" "$TMP/cfg_badboundary/agent-migration-check"; printf '%s' "$CONFIG" > "$TMP/cfg_badboundary/agent-migrations"
printf 'def broken(:\n' > "$TMP/cfg_badboundary/agent-write-boundary"
SUT="$TMP/cfg_badboundary/agent-migration-check" case_ cfg_badboundary 'add src/a.ts y'
check "a write boundary that does not parse is refused the same way" refused cfg_badboundary "$BOUNDARY_PROBLEM"
SUT="$CFG/agent-migration-check"

echo "agent-migration-check — failing closed"

idx="$TMP/real.idx"; GIT_INDEX_FILE="$idx" git -C "$REPO" read-tree "$BASE"
(cd "$REPO" && env -u GIT_INDEX_FILE GITHUB_OUTPUT="$TMP/noindex.out" python3 -I "$CFG/agent-migration-check" "$BASE" "$MAIN" >/dev/null 2>&1)
echo $? > "$TMP/noindex.rc"
check "with no throwaway index named, it refuses rather than read the clean checkout's" refused noindex "were not checked"
git -C "$REPO" read-tree "$BASE"
(cd "$REPO" && GIT_INDEX_FILE="$REPO/.git/index" GITHUB_OUTPUT="$TMP/realindex.out" python3 -I "$CFG/agent-migration-check" "$BASE" "$MAIN" >/dev/null 2>&1)
echo $? > "$TMP/realindex.rc"
check "GIT_INDEX_FILE naming the repository's own index is refused" refused realindex "names the repository's own index"
(cd "$REPO" && GIT_INDEX_FILE=.git/index GITHUB_OUTPUT="$TMP/realindex_rel.out" python3 -I "$CFG/agent-migration-check" "$BASE" "$MAIN" >/dev/null 2>&1)
echo $? > "$TMP/realindex_rel.rc"
check "…and so is a relative spelling of it" refused realindex_rel "names the repository's own index"
GIT_INDEX_FILE="$REPO/.git/throwaway.idx" git -C "$REPO" read-tree "$BASE"
(cd "$REPO" && GIT_INDEX_FILE=.git/throwaway.idx GITHUB_OUTPUT="$TMP/throwaway.out" python3 -I "$CFG/agent-migration-check" "$BASE" "$MAIN" >/dev/null 2>&1)
echo $? > "$TMP/throwaway.rc"; rm -f "$REPO/.git/throwaway.idx"
check "a throwaway index beside it, even inside .git, is still accepted" passes throwaway
(cd "$REPO" && GIT_INDEX_FILE="$idx" GITHUB_OUTPUT="$TMP/nomain.out" python3 -I "$CFG/agent-migration-check" "$BASE" refs/heads/nothing >/dev/null 2>&1)
echo $? > "$TMP/nomain.rc"
check "a main that cannot be read refuses" refused nomain "were not checked"
(cd "$REPO" && python3 -I "$CFG/agent-migration-check" "$BASE" >/dev/null 2>&1); echo $? > "$TMP/usage.rc"
check "a missing argument is a usage error" grep -qx 2 "$TMP/usage.rc"

echo "agent-migration-check — publish's own enumeration"

# Exactly publish's commands: the patch as a file, applied to a throwaway
# index with `git apply --cached`, the check reading that index. A rename
# travels in the patch as a rename, so this is where its delete side is seen.
e2e() {  # <name> <edit…>
    local name=$1; shift
    (cd "$REPO" && eval "$*" && git add -A && git diff --cached --binary -M > "$TMP/$name.patch")
    git -C "$REPO" reset -q --hard; git -C "$REPO" clean -fdq
    local idx="$TMP/$name.idx"; rm -f "$idx"
    (cd "$REPO" && export GIT_INDEX_FILE="$idx" && git read-tree HEAD \
        && git apply --cached --whitespace=nowarn "$TMP/$name.patch" \
        && GITHUB_OUTPUT="$TMP/$name.out" python3 -I "$CFG/agent-migration-check" HEAD "$MAIN" >/dev/null 2>&1)
    echo $? > "$TMP/$name.rc"
}
: > "$TMP/e2e_ok.out"; : > "$TMP/e2e_mv.out"
e2e e2e_ok 'migration 000004_new_table.up.sql'
check "a migration patch applied as publish applies it passes" grep -qx 0 "$TMP/e2e_ok.rc"
e2e e2e_mv 'git mv "$M/000001_first.up.sql" "$M/000004_first.up.sql"; append_sum 000004_first.up.sql'
check "a rename in the patch file is refused once applied" refused e2e_mv "modifies, deletes or renames"
check "…and checking wrote nothing to the worktree" test -z "$(git -C "$REPO" status --porcelain)"

echo "agent-migration-check — the marker line for a file-specific refusal"

check "a refused added file is named by a marker line on stderr" marked name_000004_a_down_sql "$M/000004_a.down.sql"
check "…and the marker is alone on stdout's side: the problem line is unchanged" refused name_000004_a_down_sql "$NAME"
case_ down_alone 'migration 000004_a.up.sql; add "$M/000004_a.down.sql"'
check "a refused down file beside a good migration is one problem" refused down_alone "$NAME"
check "…with one marker" markers_are down_alone 1
check "…naming the down file" marked down_alone "$M/000004_a.down.sql"
check "…and no second problem is announced" bash -c "! grep -q '^refused too:' '$TMP/down_alone.err'"
case_ two_down 'add "$M/000004_a.down.sql"; add "$M/000005_b.down.sql"'
check "two refused files give one problem line" refused two_down "$NAME"
check "…and two markers" markers_are two_down 2
check "…one for each" bash -c "grep -qx '::maestro-refused::$M/000004_a.down.sql' '$TMP/two_down.err' && grep -qx '::maestro-refused::$M/000005_b.down.sql' '$TMP/two_down.err'"
for numbering in twice gap skip belowmain belowbase other_skip; do
    check "a numbering fault ($numbering) names no file" markers_are $numbering 0
done
case_ edit_marked "printf 'more\n' >> \"\$M/000001_first.up.sql\""
check "an edited migration is named by a marker" marked edit_marked "$M/000001_first.up.sql"
check "a deleted migration is named by a marker" marked delete "$M/000002_second_table.up.sql"
check "a migration whose mode changed is named by a marker" marked chmod "$M/000001_first.up.sql"
check "a checksum file whose mode changed is named by a marker" marked sums_mode "$M/checksums.txt"
check "a list whose mode changed is named by a marker" marked tables_mode "$M/expected_tables.txt"
check "a checksum file rewritten is named by a marker" marked prepend "$M/checksums.txt"
check "a list reordered is named by a marker" marked tables_reorder "$M/expected_tables.txt"
check "a list entry appended alone names the list" marked tables_alone "$M/expected_tables.txt"
check "a bad list line names the list" marked tables_dup "$M/expected_tables.txt"
check "a wrong checksum line names the checksum file" marked wronghash "$M/checksums.txt"
check "a missing checksum line names no file" markers_are nosum 0
check "a path spelling the directory another way is named" marked fold_upper "back-end/Migrations/000001_x.up.sql"
case_ several 'add "$M/helper.go"; printf "more\n" >> "$M/000001_first.up.sql"; migration 000005_a.up.sql'
check "several problems: stdout holds only the first" refused several "modifies, deletes or renames"
check "…every file named, once" bash -c "grep -qx '::maestro-refused::$M/helper.go' '$TMP/several.err' && grep -qx '::maestro-refused::$M/000001_first.up.sql' '$TMP/several.err'"
check "…the numbering fault is detailed too" grep -q "the next number is" "$TMP/several.err"
check "…the other problems are announced" grep -q '^refused too: ' "$TMP/several.err"
check "…the refusal line comes after every detail line" bash -c "[ \"\$(grep -n '^refused: ' '$TMP/several.err' | cut -d: -f1)\" -gt \"\$(grep -n 'the next number is' '$TMP/several.err' | cut -d: -f1)\" ]"
check "the edit refusal's problem line is byte-identical to before" grep -qxF -- "problem=the patch modifies, deletes or renames a file already in a migration directory: a migration that has run is never edited, so nothing is published — add a new one instead" "$TMP/edit_000001_first.up.sql.out"
check "…and its stdout is still empty" test ! -s "$TMP/edit_000001_first.up.sql.log"
check "an allowed patch prints no marker (log)" bash -c "! grep -q maestro-refused '$TMP/one.log' '$TMP/one.err'"
check "an allowed patch with kept modes prints no marker" bash -c "! grep -q maestro-refused '$TMP/mode_kept.log' '$TMP/mode_kept.err'"
case_staged space_name "$M/000004 a.up.sql"
check "a path with a space is refused" refused space_name "$NAME"
check "…with no marker, since it cannot be named" markers_are space_name 0
NLPATH="$M/x
::maestro-refused::src/a.ts"
case_staged newline_name "$NLPATH"
check "a path carrying a newline is refused" refused newline_name "$NAME"
check "…and cannot forge a marker line" bash -c "! grep -qx '::maestro-refused::src/a.ts' '$TMP/newline_name.err'"
check "…it is shown escaped" grep -qF '\n::maestro-refused::src/a.ts' "$TMP/newline_name.err"

echo "agent-migration-check — mutants"

# Each mutant drops one rule; the case that rule exists for must then pass,
# which is what proves the case above tests that rule and not another.
make_mutant() {  # <old> <new>
    python3 -I - "$SCRIPT" "${MUTDIR:-$CFG}/mutant.py" "$1" "$2" <<'PY'
import sys
src = open(sys.argv[1]).read()
assert src.count(sys.argv[3]) == 1, "the mutation changed nothing"
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PY
}
mutant() {  # <label> <old> <new> <case-name> <edit…>
    local label=$1 old=$2 new=$3 name=$4; shift 4
    if make_mutant "$old" "$new" && SUT="${MUTDIR:-$CFG}/mutant.py" case_ "$name" "$@" && passes "$name"; then
        echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label (the mutant still refuses)"; FAIL=$((FAIL + 1)); fi
}
# Where a later rule refuses too, the mutant proves only that this rule's own
# problem is what the case was refused with: under it, the case is refused
# still, with another problem — so a crashed mutant is not a pass.
mutant_off() {  # <label> <old> <new> <case-name> <problem> <edit…>
    local label=$1 old=$2 new=$3 name=$4 problem=$5; shift 5
    if make_mutant "$old" "$new" && SUT="${MUTDIR:-$CFG}/mutant.py" case_ "$name" "$@" \
        && grep -qx 1 "$TMP/$name.rc" && grep -q '^problem=' "$TMP/$name.out" \
        && ! grep -qF -- "$problem" "$TMP/$name.out"; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label (the mutant still refuses with that problem)"; FAIL=$((FAIL + 1)); fi
}
mutant "with main's number unread, a stale number is accepted — the case above is what catches it" \
    'on_base, on_main = highest(base, spec), highest(main, spec)' 'on_base, on_main = highest(base, spec), highest(base, spec)' \
    m_main 'migration 000003_mine.up.sql'
mutant_off "with modifications allowed, an edit is no longer refused as one — the case above is what catches it" \
    'if status != "A":' 'if status not in ("A", "M"):' m_edit "modifies, deletes or renames" "printf 'more\n' >> \"\$M/existing_test.go\""
mutant "with hashes unchecked, a wrong hash is accepted — the case above is what catches it" \
    'if match.group(1) != digest:' 'if False:' m_hash 'add "$M/000004_a.up.sql"; printf "%064d  000004_a.up.sql\n" 0 >> "$M/checksums.txt"'
mutant "with the base's prefix unread, a rewritten line is accepted — the case above is what catches it" \
    'if not after.startswith(before):' 'if False:' m_prefix "$REWRITE"
mutant "with the next number unread, a skipped number is accepted — the case above is what catches it" \
    'if numbers[0] != max(on_base, on_main) + 1:' 'if False:' m_next 'migration 000005_a.up.sql'
mutant "with list appends allowed alone, a bare entry is accepted — the case above is what catches it" \
    'if not added:' 'if False:' m_tables_alone 'table new_table'
mutant "with listed entries unread, a duplicate is accepted — the case above is what catches it" \
    'or line in listed:' ':' m_tables_dup 'migration 000004_a.up.sql; table b'
mutant "with the base's prefix unread, a reorder is accepted — the case above is what catches it" \
    'if not after.startswith(before):' 'if False:' m_tables_reorder \
    "migration 000004_a.up.sql; printf '# header\nb\na\nschema_migrations\nc\n' > $T"
if make_mutant 'sys.stderr.write("::maestro-refused::%s\n" % found.path)' 'pass' \
    && SUT="$CFG/mutant.py" case_ m_marker 'add "$M/000004_a.down.sql"' \
    && grep -qx 1 "$TMP/m_marker.rc" && ! marked m_marker "$M/000004_a.down.sql"; then
    echo "  ok   with the marker write dropped, the marker is gone — the case above is what catches it"; PASS=$((PASS + 1))
else echo "  FAIL with the marker write dropped (the mutant still marks)"; FAIL=$((FAIL + 1)); fi
MUTDIR="$TMP/cfg_unknown" mutant "with the config's keys unchecked, an unknown key is accepted — the case above is what catches it" \
    'if key not in KEYS:' 'if False:' m_cfg_unknown 'add src/a.ts y'

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
