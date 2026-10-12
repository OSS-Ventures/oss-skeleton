#!/usr/bin/env bash
# Self-check for .github/agent-migration-renumber: publish renumbers the
# migrations a patch adds above the default branch's when that branch gained
# one while the run built, in every directory .github/agent-migrations lists,
# at that directory's width and suffix, and refuses everything else exactly as
# before. No network: `git` runs on a scratch repository whose default branch
# is one migration ahead of the commit the patch was made on.
# Run: bash .github/agent-migration-renumber.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# sha <file> | sha - — a SHA-256 in hex, on GNU and BSD alike.
sha() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1
}
export -f sha

# The three trusted copies side by side, as publish reads them out of the
# default branch: the script, the check it runs, and the check's config — two
# directories, at two widths and two suffixes, one with neither a checksum
# file nor a list — and a third at the first one's width, whose checksum file
# is tracked executable.
M=db/migrations
S=db/seeds
V=db/views
mkdir "$TMP/trusted"
cp "$HERE/agent-migration-renumber" "$HERE/agent-migration-check" "$TMP/trusted/"
printf '# test config\n%s/  width=6  suffix=.up.sql  checksums=checksums.txt  append=expected_tables.txt\n%s/  width=4  suffix=.sql\n%s/  width=6  suffix=.sql  checksums=sums.txt\n' \
    "$M" "$S" "$V" > "$TMP/trusted/agent-migrations"
SUT="$TMP/trusted/agent-migration-renumber"
CHECK="$TMP/trusted/agent-migration-check"

REPO="$TMP/repo"
mkdir -p "$REPO/$M" "$REPO/$S" "$REPO/src" "$REPO/docs"
git -C "$REPO" init -q
git -C "$REPO" config user.name t; git -C "$REPO" config user.email t@t
sum() { printf '%s  %s\n' "$(sha "$1")" "$(basename "$1")"; }
printf 'CREATE TABLE a ();\n' > "$REPO/$M/000001_first.up.sql"
printf 'CREATE TABLE b ();\n' > "$REPO/$M/000002_second.up.sql"
printf '# header\na\nb\nschema_migrations\n' > "$REPO/$M/expected_tables.txt"
{ sum "$REPO/$M/000001_first.up.sql"; sum "$REPO/$M/000002_second.up.sql"; } > "$REPO/$M/checksums.txt"
printf 'INSERT 1;\n' > "$REPO/$S/0001_first.sql"
mkdir -p "$REPO/$V"
printf 'VIEW 1;\n' > "$REPO/$V/000001_first.sql"
printf 'VIEW 2;\n' > "$REPO/$V/000002_second.sql"
{ sum "$REPO/$V/000001_first.sql"; sum "$REPO/$V/000002_second.sql"; } > "$REPO/$V/sums.txt"
chmod 755 "$REPO/$V/sums.txt"
printf 'x\n' > "$REPO/src/a.txt"
printf 'doc\n' > "$REPO/docs/a.md"
git -C "$REPO" add -A && git -C "$REPO" commit -qm gated
GATED=$(git -C "$REPO" rev-parse HEAD)

# The default branch, as publish fetches it: 000003 landed (with a table), a
# seed 0002 landed, and a doc moved.
git -C "$REPO" checkout -q -b ahead
printf 'CREATE TABLE c ();\n' > "$REPO/$M/000003_landed.up.sql"
sum "$REPO/$M/000003_landed.up.sql" >> "$REPO/$M/checksums.txt"
printf 'c\n' >> "$REPO/$M/expected_tables.txt"
printf 'INSERT 2;\n' > "$REPO/$S/0002_landed.sql"
printf 'main\n' > "$REPO/docs/main.md"
git -C "$REPO" add -A && git -C "$REPO" commit -qm landed
MAIN=$(git -C "$REPO" rev-parse HEAD)
# One two migrations ahead, and one that moved nothing under the directories.
printf 'SELECT 4;\n' > "$REPO/$M/000004_also.up.sql"
sum "$REPO/$M/000004_also.up.sql" >> "$REPO/$M/checksums.txt"
git -C "$REPO" add -A && git -C "$REPO" commit -qm also
MAIN2=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q "$GATED"
git -C "$REPO" checkout -q -b quiet
printf 'quiet\n' > "$REPO/docs/quiet.md"
git -C "$REPO" add -A && git -C "$REPO" commit -qm quiet
QUIET=$(git -C "$REPO" rev-parse HEAD)
# One whose migrations directory moved and whose seeds did not.
git -C "$REPO" checkout -q "$GATED"
git -C "$REPO" checkout -q -b migrations-only
printf 'CREATE TABLE c ();\n' > "$REPO/$M/000003_landed.up.sql"
sum "$REPO/$M/000003_landed.up.sql" >> "$REPO/$M/checksums.txt"
git -C "$REPO" add -A && git -C "$REPO" commit -qm migrations-only
MONLY=$(git -C "$REPO" rev-parse HEAD)
# One whose views directory moved alone.
git -C "$REPO" checkout -q "$GATED"
git -C "$REPO" checkout -q -b views-only
printf 'VIEW 3;\n' > "$REPO/$V/000003_landed.sql"
sum "$REPO/$V/000003_landed.sql" >> "$REPO/$V/sums.txt"
git -C "$REPO" add -A && git -C "$REPO" commit -qm views-only
VONLY=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q "$GATED"

add() { mkdir -p "$(dirname "$REPO/$1")"; printf '%s\n' "${2:-SELECT 1;}" > "$REPO/$1"; }
migration() { add "$M/$1" "${2:-SELECT 1;}"; sum "$REPO/$M/$1" >> "$REPO/$M/checksums.txt"; }
table() { printf '%s\n' "$@" >> "$REPO/$M/expected_tables.txt"; }
export -f add migration table sum
view() { add "$V/$1" "${2:-VIEW 9;}"; sum "$REPO/$V/$1" >> "$REPO/$V/sums.txt"; }
export -f view
export M S V REPO

# case_ <name> <main> <edit…>: the edit made on the gated commit, taken as the
# patch publish downloads, then the script run as publish runs it — handed
# $PLAN as its plan when that is set, as on an epic run.
case_() {
    local name=$1 main=$2; shift 2
    (cd "$REPO" && eval "$*" && git add -A && git diff --cached --binary > "$TMP/$name.patch")
    git -C "$REPO" reset -q --hard; git -C "$REPO" clean -fdq
    rm -f "$TMP/$name.out.patch"
    (cd "$REPO" && GITHUB_OUTPUT="$TMP/$name.ghout" python3 -I "$SUT" "$GATED" "$main" "$TMP/$name.patch" \
        "$TMP/$name.out.patch" ${PLAN:+"$PLAN"} >"$TMP/$name.log" 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
rc() { grep -qx "$2" "$TMP/$1.rc"; }
said() { grep -qF -- "$2" "$TMP/$1.err"; }
no_patch() { [ ! -e "$TMP/$1.out.patch" ]; }
# The renumbered patch, applied to the default branch in a throwaway index as
# publish's verify step applies it, and held to that branch's migration check
# by its trusted copy. Leaves the index in $TMP/<name>.idx.
lands() {  # <name> <main>
    local idx="$TMP/$1.idx"; rm -f "$idx"
    (cd "$REPO" && export GIT_INDEX_FILE="$idx" && git read-tree "$2" \
        && git apply --cached --whitespace=nowarn "$TMP/$1.out.patch" \
        && python3 -I "$CHECK" "$2" "$2")
}
staged() { GIT_INDEX_FILE="$TMP/$1.idx" git -C "$REPO" cat-file blob ":$2"; }
listed() { GIT_INDEX_FILE="$TMP/$1.idx" git -C "$REPO" ls-files -- "$2/"; }

echo "agent-migration-renumber — the downstream-project's shape"

case_ one "$MAIN" 'migration 000003_mine.up.sql "CREATE TABLE d ();"; table d; add src/a.txt y'
check "a migration numbered as the default branch's newest is renumbered" rc one 0
check "…stdout names the old and the new number, and nothing else" grep -qx "000003:000004" "$TMP/one.log"
check "…the renumbered patch applies onto the default branch and passes its migration check" lands one "$MAIN"
check "…the migration is at its new number, the default branch's own at its own" \
    bash -c "[ \"\$(GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' ls-files -- '$M/' | grep -c '_mine\|_landed')\" = 2 ] && GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' ls-files -- '$M/' | grep -qx '$M/000004_mine.up.sql'"
check "…its content unchanged" bash -c "[ \"\$(GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' cat-file blob ':$M/000004_mine.up.sql')\" = 'CREATE TABLE d ();' ]"
printf 'CREATE TABLE d ();\n' > "$TMP/d.sql"
check "…the checksum file is the default branch's, then the new line, hashed as the check hashes" \
    bash -c "diff <(GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' cat-file blob ':$M/checksums.txt') \
        <(git -C '$REPO' cat-file blob '$MAIN:$M/checksums.txt'; printf '%s  000004_mine.up.sql\n' \"\$(sha '$TMP/d.sql')\")"
check "…the append-only list is the default branch's with the patch's entry after it" \
    bash -c "diff <(GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' cat-file blob ':$M/expected_tables.txt') <(printf '# header\na\nb\nschema_migrations\nc\nd\n')"
check "…the rest of the patch is carried over" bash -c "[ \"\$(GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' cat-file blob ':src/a.txt')\" = y ]"
check "…and the default branch's own changes are kept" bash -c "GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' cat-file -e ':docs/main.md'"
check "…and it never wrote GITHUB_OUTPUT" bash -c "[ ! -s '$TMP/one.ghout' ]"
check "…nor the worktree" test -z "$(git -C "$REPO" status --porcelain)"

case_ two "$MAIN2" 'migration 000003_a.up.sql; migration 000004_b.up.sql'
check "two migrations, the default branch two ahead, keep their order above its" \
    grep -qx "000003:000005 000004:000006" "$TMP/two.log"
check "…and land" lands two "$MAIN2"
check "…with their checksum lines in number order after the default branch's" \
    bash -c "GIT_INDEX_FILE='$TMP/two.idx' git -C '$REPO' cat-file blob ':$M/checksums.txt' | tail -2 | cut -d' ' -f3 | tr '\n' ' ' | grep -qx '000005_a.up.sql 000006_b.up.sql '"

echo "agent-migration-renumber — every configured directory, at its own width"

case_ seed "$MAIN" 'add "$S/0002_mine.sql" "INSERT 3;"'
check "a directory of four-digit .sql files is renumbered at its own width" grep -qx "0002:0003" "$TMP/seed.log"
check "…and lands, with no checksum file or list to rewrite" lands seed "$MAIN"
check "…the seed is at 0003" bash -c "GIT_INDEX_FILE='$TMP/seed.idx' git -C '$REPO' ls-files -- '$S/' | grep -qx '$S/0003_mine.sql'"
case_ both "$MAIN" 'migration 000003_mine.up.sql; add "$S/0002_mine.sql" "INSERT 3;"'
check "both directories behind at once are both renumbered" grep -qx "000003:000004 0002:0003" "$TMP/both.log"
check "…and land" lands both "$MAIN"
case_ onlyone "$MONLY" 'migration 000003_mine.up.sql; add "$S/0002_mine.sql" "INSERT 3;"'
check "a directory the default branch did not move is left at its numbers beside one renumbered" \
    grep -qx "000003:000004" "$TMP/onlyone.log"
check "…and both land" lands onlyone "$MONLY"
check "…the seed kept 0002" bash -c "GIT_INDEX_FILE='$TMP/onlyone.idx' git -C '$REPO' ls-files -- '$S/' | grep -qx '$S/0002_mine.sql'"

echo "agent-migration-renumber — the other directories' manifests"

case_ samenext "$MONLY" 'migration 000003_mine.up.sql; view 000003_mine.sql'
check "another directory's checksum line, at the same next number, is no citation: only the overtaken one moves" \
    grep -qx "000003:000004" "$TMP/samenext.log"
check "…and both land" lands samenext "$MONLY"
check "…the view kept 000003" bash -c "GIT_INDEX_FILE='$TMP/samenext.idx' git -C '$REPO' ls-files -- '$V/' | grep -qx '$V/000003_mine.sql'"
case_ vexec "$VONLY" 'view 000003_mine.sql'
check "a checksum file tracked executable is rebuilt at its mode, and the renumbered tree lands" rc vexec 0
check "…and lands" lands vexec "$VONLY"
check "…its mode still 100755" bash -c "GIT_INDEX_FILE='$TMP/vexec.idx' git -C '$REPO' ls-files -s -- '$V/sums.txt' | grep -q '^100755 '"
check "…and a 100644 checksum file stays 100644" \
    bash -c "GIT_INDEX_FILE='$TMP/one.idx' git -C '$REPO' ls-files -s -- '$M/checksums.txt' | grep -q '^100644 '"

echo "agent-migration-renumber — an epic's lots"

printf '{"lots": [{"issue": 5, "owns": ["src/"]}, {"issue": 6, "owns": ["%s/000003_mine.up.sql"]}]}\n' "$M" > "$TMP/byname.json"
printf '{"lots": [{"issue": 5, "owns": ["src/"]}, {"issue": 6, "owns": ["%s/"]}]}\n' "$M" > "$TMP/bydir.json"
printf 'not json\n' > "$TMP/badplan.json"
PLAN="$TMP/byname.json" case_ byname "$MAIN" 'migration 000003_mine.up.sql'
check "a migration a lot owns by its exact old path is not renamed out from under it" rc byname 1
check "…naming why" said byname "owns a migration renumbering would rename by its exact path"
check "…and writes no patch" no_patch byname
PLAN="$TMP/bydir.json" case_ bydir "$MAIN" 'migration 000003_mine.up.sql'
check "a migration a lot owns by its directory is renumbered" rc bydir 0
check "…and lands" lands bydir "$MAIN"
PLAN="$TMP/badplan.json" case_ badplan "$MAIN" 'migration 000003_mine.up.sql'
check "a plan that cannot be read refuses" rc badplan 1
PLAN="$TMP/byname.json" case_ byname_quiet "$QUIET" 'migration 000003_mine.up.sql'
check "…while a number the default branch did not overtake needs no rename, owned by name or not" rc byname_quiet 3

echo "agent-migration-renumber — nothing to renumber"

case_ none "$MAIN" 'add src/a.txt y'
check "a patch that adds no migration is left alone" rc none 3
check "…and writes no patch" no_patch none
case_ above "$QUIET" 'migration 000003_mine.up.sql'
check "a migration numbered above the default branch's newest already is left alone" rc above 3
check "…and writes no patch" no_patch above
cp "$TMP/trusted/agent-migrations" "$TMP/agent-migrations.saved"
printf '# nothing configured\n' > "$TMP/trusted/agent-migrations"
case_ unconfigured "$MAIN" 'migration 000003_mine.up.sql'
cp "$TMP/agent-migrations.saved" "$TMP/trusted/agent-migrations"
check "with no directory configured, nothing is renumbered" rc unconfigured 3
check "…and writes no patch" no_patch unconfigured

echo "agent-migration-renumber — what stays refused"

case_ edit "$MAIN" 'migration 000003_mine.up.sql; printf "more\n" >> "$M/000001_first.up.sql"'
check "an edit to an existing migration beside it is refused" rc edit 1
check "…as the migration check refuses it on the gated commit" said edit "do not pass the migration check on the commit it was built on"
check "…and writes no patch" no_patch edit
case_ delete "$MAIN" 'migration 000003_mine.up.sql; rm "$M/000002_second.up.sql"'
check "a deleted migration beside it is refused" rc delete 1
case_ down "$MAIN" 'migration 000003_mine.up.sql; add "$M/000003_mine.down.sql"'
check "a file of another suffix beside it is refused, never renamed" rc down 1
case_ other_file "$MAIN" 'migration 000003_mine.up.sql; add "$M/helper.sql"'
check "a file that is not a migration beside it is refused" rc other_file 1
case_ wronghash "$MAIN" 'add "$M/000003_mine.up.sql"; printf "%064d  000003_mine.up.sql\n" 0 >> "$M/checksums.txt"'
check "a checksum line that is not the file's hash is refused, not silently rewritten" rc wronghash 1
case_ rewrite "$MAIN" 'migration 000003_mine.up.sql; sed -i.bak "1y/0123456789abcdef/123456789abcdef0/" "$M/checksums.txt"; rm "$M/checksums.txt.bak"'
check "an existing checksum line rewritten beside it is refused, not silently dropped" rc rewrite 1

case_ cited "$MAIN" 'migration 000003_mine.up.sql; add src/x.test.txt "load 000003_mine.up.sql"'
check "a test naming the old filename is refused" rc cited 1
check "…naming why" said cited "names a migration number renumbering would change"
check "…the path in the log only" bash -c "grep -q 'x.test.txt' '$TMP/cited.err' && ! grep -q x.test '$TMP/cited.log'"
case_ doc "$MAIN" 'migration 000003_mine.up.sql; add docs/a.md "Migration 000003 adds d."'
check "a doc citing the old number is refused" rc doc 1
case_ own "$MAIN" 'migration 000003_mine.up.sql "-- 000003: adds d
CREATE TABLE d ();"'
check "a migration naming its own number is refused" rc own 1
case_ seedcited "$MAIN" 'add "$S/0002_mine.sql" "INSERT 3;"; add docs/a.md "Seed 0002 adds three."'
check "a doc citing a four-digit number renumbering would change is refused" rc seedcited 1
case_ other "$MAIN" 'migration 000003_mine.up.sql; add docs/a.md "See 000001 and 1000003, not ours."'
check "a doc citing other numbers, or the number inside a longer one, is renumbered" rc other 0
check "…and lands" lands other "$MAIN"

case_ conflict "$MAIN" 'migration 000003_mine.up.sql; printf "patch\n" > docs/main.md'
check "the rest of the patch not applying onto the default branch is refused" rc conflict 1
check "…naming why" said conflict "does not apply onto the default branch"
case_ dup "$MAIN" 'migration 000003_mine.up.sql; table c'
check "a list entry the default branch already holds is refused on the renumbered tree" rc dup 1
check "…by the default branch's migration check" said dup "does not pass the migration check against the default branch"

# The default branch's own migration, brought into the patch with no merge in
# the history — against a default branch that moved only that migration, so
# the rest applies cleanly and nothing but this rule stops it landing a second
# time under the next number.
case_ cherry "$MONLY" 'git cherry-pick -n "$MONLY" >/dev/null'
check "the default branch's migration cherry-picked into the patch is refused, not renumbered beside itself" rc cherry 1
check "…naming why" said cherry "adds a migration the default branch already holds"
check "…the path in the log only" bash -c "grep -q '000003_landed' '$TMP/cherry.err' && [ ! -s '$TMP/cherry.log' ]"
check "…and writes no patch" no_patch cherry
case_ squash "$MONLY" 'git merge --squash "$MONLY" >/dev/null 2>&1'
check "the default branch squash-merged into the patch is refused" rc squash 1
check "…by this rule, not by a patch that failed to build" said squash "adds a migration the default branch already holds"
check "…and writes no patch" no_patch squash
case_ copied "$MONLY" 'migration 000003_landed.up.sql "CREATE TABLE c ();"'
check "the default branch's migration copied by hand is refused" rc copied 1
check "…naming why" said copied "adds a migration the default branch already holds"
case_ copiedname "$MONLY" 'migration 000003_again.up.sql "CREATE TABLE c ();"'
check "…under another name too: its content is refused whatever the file is called" rc copiedname 1
check "…naming the default branch's file" said copiedname "holds the content of the default branch's $M/000003_landed.up.sql"
case_ samename "$MONLY" 'migration 000003_landed.up.sql "SELECT 30;"'
check "…and its filename is refused whatever it holds" rc samename 1
check "…saying it is the filename, not the content" said samename "is a filename the default branch already has"
case_ fresh "$MONLY" 'migration 000003_mine.up.sql "SELECT 33;"'
check "a migration of the patch's own against that default branch is still renumbered" rc fresh 0
check "…and lands" lands fresh "$MONLY"
case_ seedcopy "$MAIN" 'add "$S/0002_landed.sql" "INSERT 2;"'
check "the rule holds in every configured directory: a seed the default branch holds is refused" rc seedcopy 1
check "…naming that directory's file" said seedcopy "holds the content of the default branch's $S/0002_landed.sql"
case_ crossdir "$MAIN" 'add "$S/0002_mine.sql" "CREATE TABLE c ();"'
check "…per directory: a seed holding another directory's migration content is renumbered" rc crossdir 0
check "…and lands" lands crossdir "$MAIN"

echo "agent-migration-renumber — failing closed"

(cd "$REPO" && python3 -I "$SUT" "$GATED" "$MAIN" "$TMP/one.patch" >/dev/null 2>&1); echo $? > "$TMP/usage.rc"
check "a missing argument is a usage error" rc usage 2
mkdir "$TMP/alone"; cp "$SUT" "$TMP/alone/"
(cd "$REPO" && python3 -I "$TMP/alone/agent-migration-renumber" "$GATED" "$MAIN" "$TMP/one.patch" "$TMP/alone.out" \
    >/dev/null 2>&1); echo $? > "$TMP/alone.rc"
check "without the migration check beside it, it refuses" rc alone 1
mkdir "$TMP/noconfig"; cp "$SUT" "$CHECK" "$TMP/noconfig/"
(cd "$REPO" && python3 -I "$TMP/noconfig/agent-migration-renumber" "$GATED" "$MAIN" "$TMP/one.patch" \
    "$TMP/noconfig.out" >/dev/null 2>"$TMP/noconfig.err"); echo $? > "$TMP/noconfig.rc"
check "without the check's config beside it, it refuses, as the check does" rc noconfig 1
printf '%s/ width=x suffix=.sql\n' "$M" > "$TMP/trusted/agent-migrations"
case_ badconfig "$MAIN" 'migration 000003_mine.up.sql'
cp "$TMP/agent-migrations.saved" "$TMP/trusted/agent-migrations"
check "a malformed config refuses" rc badconfig 1
(cd "$REPO" && python3 -I "$SUT" "$GATED" refs/heads/nothing "$TMP/one.patch" "$TMP/nomain.out" \
    >/dev/null 2>&1); echo $? > "$TMP/nomain.rc"
check "a default branch that cannot be read refuses" rc nomain 1
printf 'not a patch\n' > "$TMP/junk.patch"
(cd "$REPO" && python3 -I "$SUT" "$GATED" "$MAIN" "$TMP/junk.patch" "$TMP/junk.out" >/dev/null 2>&1)
echo $? > "$TMP/junk.rc"
check "a patch that does not apply to the gated commit refuses" rc junk 1

echo "agent-migration-renumber — mutants"

# Each mutant drops one rule; the case it exists for must then come out
# otherwise, which is what proves the case tests that rule.
mutant() {  # <label> <old> <new> <case> <main> <want rc> <edit…>
    local label=$1 old=$2 new=$3 name=$4 main=$5 want=$6; shift 6
    python3 -I - "$HERE/agent-migration-renumber" "$TMP/trusted/mutant" "$old" "$new" <<'PY'
import sys
src = open(sys.argv[1]).read()
assert src.count(sys.argv[3]) == 1, "the mutation changed nothing"
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PY
    local keep=$SUT; SUT="$TMP/trusted/mutant"; case_ "$name" "$main" "$@"; SUT=$keep
    if rc "$name" "$want"; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label (got $(cat "$TMP/$name.rc"))"; FAIL=$((FAIL + 1)); fi
}
mutant "with the gated check skipped, a rewritten checksum line is renumbered over — the case above catches it" \
    'if not check(on_gated, gated, gated):' 'if False:' m_rewrite "$MAIN" 0 \
    'migration 000003_mine.up.sql; sed -i.bak "1y/0123456789abcdef/123456789abcdef0/" "$M/checksums.txt"; rm "$M/checksums.txt.bak"'
mutant "with references unread, a test naming the old file is renumbered under it — the case above catches it" \
    '        if hit:' '        if False:' m_cited "$MAIN" 0 \
    'migration 000003_mine.up.sql; add src/x.test.txt "load 000003_mine.up.sql"'
mutant "with only the moved directories' manifests skipped, another's checksum line reads as a citation — the same-number case catches it" \
    '    for path, line in added_lines(on_gated, gated, manifests(specs)):' \
    '    for path, line in added_lines(on_gated, gated, [spec["dir"] + spec["checksums"] for spec, _, _ in moves if "checksums" in spec]):' \
    m_samenext "$MONLY" 1 'migration 000003_mine.up.sql; view 000003_mine.sql'
mutant "with every manifest rebuilt at 100644, an executable checksum file fails the final check — the mode case catches it" \
    '"%s,%s,%s" % (mode_on(main, path), sha, path)' '"100644,%s,%s" % (sha, path)' m_vexec "$VONLY" 1 \
    'view 000003_mine.sql'
PLAN="$TMP/byname.json" mutant "with the plan unread, a migration owned by name is renamed — the epic case catches it" \
    '    refuse_owned_by_name(plan_path, moves)' '    pass' m_byname "$MAIN" 0 'migration 000003_mine.up.sql'
mutant "with the default branch's number read off the gated commit, nothing is renumbered — the first case catches it" \
    'top = highest(main, spec)' 'top = highest(gated, spec)' m_top "$MAIN" 3 'migration 000003_mine.up.sql'
mutant "with one width for every directory, the seed lands at six digits — the seed case catches it" \
    'number = "%0*d" % (width, top + 1 + i)' 'number = "%06d" % (top + 1 + i)' m_width "$MAIN" 1 \
    'add "$S/0002_mine.sql" "INSERT 3;"'
mutant "with the default branch's migrations unread, a cherry-picked one is renumbered beside itself — the cherry-pick case catches it" \
    'if name in landed or sha in by_blob:' 'if False:' m_cherry "$MONLY" 0 'git cherry-pick -n "$MONLY" >/dev/null'
mutant "with filenames unread, the default branch's filename holding other content is renumbered — the filename case catches it" \
    'if name in landed or sha in by_blob:' 'if sha in by_blob:' m_samename "$MONLY" 0 \
    'migration 000003_landed.up.sql "SELECT 30;"'
mutant "with content unread, the default branch's migration under another name is renumbered — the content case catches it" \
    'if name in landed or sha in by_blob:' 'if name in landed:' m_copiedname "$MONLY" 0 \
    'migration 000003_again.up.sql "CREATE TABLE c ();"'

echo "agent-migration-renumber --worktree — an external publisher's check"

# wt_case <name> <main> <edit…>: a throwaway clone checked out at a candidate
# head — the edit committed on the gated commit — and the script run there as
# the publisher runs it, its refs in the environment.
wt_case() {
    local name=$1 main=$2; shift 2
    local clone="$TMP/wt-$name"
    rm -rf "$clone"; git clone -q "$REPO" "$clone" && git -C "$clone" checkout -q -b cand "$GATED"
    git -C "$clone" config user.name implementer; git -C "$clone" config user.email impl@t
    (cd "$clone" && REPO="$clone" && eval "$*" && git add -A && git commit -qm "feat: the candidate")
    git -C "$clone" config user.name publisher; git -C "$clone" config user.email publisher@t
    git -C "$clone" rev-parse HEAD > "$TMP/wt-$name.before"
    [ -z "${WT_PREP:-}" ] || (cd "$clone" && eval "$WT_PREP")
    (cd "$clone" && MAESTRO_BASE_SHA="$main" MAESTRO_MERGE_BASE="$GATED" MAESTRO_HEAD="$(cat "$TMP/wt-$name.before")" \
        python3 -I "$SUT" --worktree >"$TMP/wt-$name.log" 2>"$TMP/wt-$name.err")
    echo $? > "$TMP/wt-$name.rc"
}
unmoved() { [ "$(git -C "$TMP/wt-$1" rev-parse HEAD)" = "$(cat "$TMP/wt-$1.before")" ]; }
parent_is() { [ "$(git -C "$TMP/wt-$1" rev-parse HEAD^)" = "$2" ] && ! git -C "$TMP/wt-$1" rev-parse -q --verify HEAD^2; }
# The renumbered head held to the default branch's migration check by its
# trusted copy, exactly as publish holds a patch: HEAD's tree in a throwaway
# index, the default branch as both base and main.
wt_lands() {  # <name> <main>
    local idx="$TMP/wt-$1.idx"; rm -f "$idx"
    (cd "$TMP/wt-$1" && export GIT_INDEX_FILE="$idx" && git read-tree HEAD && python3 -I "$CHECK" "$2" "$2")
}
# The patch mode's output for the same edit, as a tree: what the commit must
# hold. Reads the index `lands` left for that case.
same_tree() {  # <name> <patch-mode case>
    [ "$(git -C "$TMP/wt-$1" rev-parse HEAD^{tree})" = "$(GIT_INDEX_FILE="$TMP/$2.idx" git -C "$REPO" write-tree)" ]
}

wt_case none "$MAIN" 'add src/a.txt y'
check "a candidate that adds no migration passes" rc wt-none 0
check "…with HEAD where it was" unmoved none
wt_case above "$QUIET" 'migration 000003_mine.up.sql'
check "a candidate numbered above the default branch's newest already passes" rc wt-above 0
check "…with HEAD where it was" unmoved above

wt_case one "$MAIN" 'migration 000003_mine.up.sql "CREATE TABLE d ();"; table d; add src/a.txt y'
check "the default branch gained a migration: the candidate is renumbered and passes" rc wt-one 0
check "…stdout names the old and the new number" grep -q "000003:000004" "$TMP/wt-one.log"
check "…HEAD is one commit whose only parent is MAESTRO_BASE_SHA" parent_is one "$MAIN"
check "…holding exactly the tree the patch mode builds" same_tree one one
check "…which passes the default branch's migration check" wt_lands one "$MAIN"
check "…authored as the candidate was, its message kept and the renumbering stated" \
    bash -c "[ \"\$(git -C '$TMP/wt-one' log -1 --format=%an)\" = implementer ] \
        && git -C '$TMP/wt-one' log -1 --format=%B | head -1 | grep -qx 'feat: the candidate' \
        && git -C '$TMP/wt-one' log -1 --format=%B | grep -q '000003:000004'"
check "…and the clone is left clean" test -z "$(git -C "$TMP/wt-one" status --porcelain)"
check "…its author email and date the candidate's, its committer the candidate's" \
    bash -c "[ \"\$(git -C '$TMP/wt-one' log -1 --format='%ae %ad %cn %ce' --date=raw)\" \
        = \"\$(git -C '$TMP/wt-one' log -1 --format='%ae %ad %cn %ce' --date=raw \$(cat '$TMP/wt-one.before'))\" ]"

# The publisher's sandbox may configure no identity: the commit carries the
# candidate's, so nothing is read from the clone's config or the user's.
( unset GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL
  WT_PREP='git config --unset user.name; git config --unset user.email; git config user.useConfigOnly true' \
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    wt_case noid "$MAIN" 'migration 000003_mine.up.sql "CREATE TABLE d ();"; table d; add src/a.txt y' )
check "a clone with no committer identity configured is still renumbered" rc wt-noid 0
check "…onto MAESTRO_BASE_SHA" parent_is noid "$MAIN"

# Only HEAD's tree is committed: a staged edit and an untracked file in the
# clone stay out of it.
WT_PREP='printf "staged\n" > src/staged.txt; git add src/staged.txt; printf "loose\n" > src/loose.txt' \
    wt_case dirty "$MAIN" 'migration 000003_mine.up.sql "CREATE TABLE d ();"; table d; add src/a.txt y'
check "a dirty clone is renumbered from HEAD's tree alone" same_tree dirty one

wt_case two "$MAIN2" 'migration 000003_a.up.sql; git add -A; git commit -qm first; migration 000004_b.up.sql'
check "a candidate of two commits, the default branch two ahead, is renumbered into one commit on it" parent_is two "$MAIN2"
check "…holding the patch mode's tree" same_tree two two
check "…which passes the default branch's migration check" wt_lands two "$MAIN2"
wt_case both "$MAIN" 'migration 000003_mine.up.sql; add "$S/0002_mine.sql" "INSERT 3;"'
check "both directories behind at once are both renumbered" grep -qx "renumbered onto MAESTRO_BASE_SHA: 000003:000004 0002:0003" "$TMP/wt-both.log"
check "…into the patch mode's tree" same_tree both both
check "…which passes the default branch's migration check" wt_lands both "$MAIN"

wt_case cited "$MAIN" 'migration 000003_mine.up.sql; add src/x.test.txt "load 000003_mine.up.sql"'
check "a candidate that cannot be renumbered refuses the publish" rc wt-cited 1
check "…naming why" grep -qF "names a migration number renumbering would change" "$TMP/wt-cited.err"
check "…with HEAD where it was" unmoved cited
wt_case conflict "$MAIN" 'migration 000003_mine.up.sql; printf "patch\n" > docs/main.md'
check "a candidate whose rest does not apply onto the default branch refuses" rc wt-conflict 1
check "…with HEAD where it was" unmoved conflict
wt_case edit "$MAIN" 'migration 000003_mine.up.sql; printf "more\n" >> "$M/000001_first.up.sql"'
check "a candidate editing an existing migration refuses" rc wt-edit 1
check "…with HEAD where it was" unmoved edit

# The default branch's own migration brought into the candidate with no merge
# in its history: the merge base is the true one, so only the landed rule
# stops it.
wt_case cherry "$MONLY" 'git cherry-pick "$MONLY" >/dev/null; add docs/later.md later'
check "a candidate that cherry-picked the default branch's migration refuses the publish" rc wt-cherry 1
check "…naming why" grep -qF "adds a migration the default branch already holds" "$TMP/wt-cherry.err"
check "…with HEAD where it was" unmoved cherry
wt_case squash "$MONLY" 'git merge --squash "$MONLY" >/dev/null 2>&1'
check "a candidate that squash-merged the default branch refuses" rc wt-squash 1
check "…with HEAD where it was" unmoved squash
wt_case copied "$MONLY" 'migration 000003_landed.up.sql "CREATE TABLE c ();"'
check "a candidate that copied the default branch's migration by hand refuses" rc wt-copied 1
check "…with HEAD where it was" unmoved copied
wt_case fresh "$MONLY" 'migration 000003_mine.up.sql "SELECT 33;"'
check "…while one of its own against that default branch is renumbered" rc wt-fresh 0
check "…onto it" parent_is fresh "$MONLY"

(cd "$TMP/wt-none" && MAESTRO_BASE_SHA="$MAIN" MAESTRO_HEAD="$(git rev-parse HEAD)" python3 -I "$SUT" --worktree \
    >/dev/null 2>&1); echo $? > "$TMP/wt-noenv.rc"
check "a missing MAESTRO_MERGE_BASE is a usage error" rc wt-noenv 2
(cd "$TMP/wt-none" && MAESTRO_BASE_SHA="$MAIN" MAESTRO_MERGE_BASE="$GATED" MAESTRO_HEAD="$GATED" \
    python3 -I "$SUT" --worktree >/dev/null 2>&1); echo $? > "$TMP/wt-stale.rc"
check "a HEAD that is not MAESTRO_HEAD is a usage error" rc wt-stale 2
(cd "$TMP/wt-none" && MAESTRO_BASE_SHA="$MAIN" MAESTRO_MERGE_BASE="$QUIET" MAESTRO_HEAD="$(git rev-parse HEAD)" \
    python3 -I "$SUT" --worktree >/dev/null 2>&1); echo $? > "$TMP/wt-notbase.rc"
check "a MAESTRO_MERGE_BASE that is not an ancestor of HEAD is a usage error" rc wt-notbase 2
(cd "$TMP/wt-none" && MAESTRO_BASE_SHA="$MAIN" MAESTRO_MERGE_BASE="$GATED" MAESTRO_HEAD="$(git rev-parse HEAD)" \
    python3 -I "$SUT" --worktree "$TMP/byname.json" >/dev/null 2>&1); echo $? > "$TMP/wt-extra.rc"
check "--worktree takes no plan nor any other argument" rc wt-extra 2

# A merge base that is an ancestor of HEAD but not THE merge base: the
# candidate merged the default branch (000003 landed) after forking, and the
# fork point is passed. Read as gated..HEAD, the default branch's 000003 would
# be renumbered beside itself.
old_case() {  # <name> <main>
    local name=$1 main=$2 clone="$TMP/wt-$1"
    git clone -q "$REPO" "$clone" && git -C "$clone" checkout -q -b cand "$GATED"
    git -C "$clone" config user.name t; git -C "$clone" config user.email t@t
    git -C "$clone" merge -q --no-edit "$main" >/dev/null 2>&1
    (cd "$clone" && printf 'later\n' > docs/later.md && git add -A && git commit -qm later)
    git -C "$clone" rev-parse HEAD > "$TMP/wt-$name.before"
    (cd "$clone" && MAESTRO_BASE_SHA="$main" MAESTRO_MERGE_BASE="$GATED" MAESTRO_HEAD="$(git rev-parse HEAD)" \
        python3 -I "$SUT" --worktree >/dev/null 2>"$TMP/wt-$name.err"); echo $? > "$TMP/wt-$name.rc"
}
old_case old "$MAIN"
check "a MAESTRO_MERGE_BASE older than the real merge base is a usage error" rc wt-old 2
check "…naming why" grep -qF "is not the one merge base" "$TMP/wt-old.err"
check "…with HEAD where it was" unmoved old
# The same against a default branch that moved only its migration: nothing
# else conflicts there, so the landed rule would refuse it with 1; the usage
# refusal is demanded, which pins the merge-base rule itself.
old_case oldmig "$MONLY"
check "…and so it is when the default branch moved only a migration, where no other file conflicts" rc wt-oldmig 2
check "…with HEAD where it was" unmoved oldmig

# A merge base off the default branch's history: a side commit the candidate
# builds on, which renumbering onto that branch would silently drop.
git clone -q "$REPO" "$TMP/wt-side" && git -C "$TMP/wt-side" checkout -q -b side "$GATED"
git -C "$TMP/wt-side" config user.name t; git -C "$TMP/wt-side" config user.email t@t
(cd "$TMP/wt-side" && printf 's\n' > docs/s.md && git add -A && git commit -qm side)
SIDE=$(git -C "$TMP/wt-side" rev-parse HEAD)
(cd "$TMP/wt-side" && REPO="$TMP/wt-side" && migration 000003_mine.up.sql && git add -A && git commit -qm mine)
git -C "$TMP/wt-side" rev-parse HEAD > "$TMP/wt-side.before"
(cd "$TMP/wt-side" && MAESTRO_BASE_SHA="$MAIN" MAESTRO_MERGE_BASE="$SIDE" MAESTRO_HEAD="$(git rev-parse HEAD)" \
    python3 -I "$SUT" --worktree >/dev/null 2>&1); echo $? > "$TMP/wt-side.rc"
check "a MAESTRO_MERGE_BASE off the default branch's history is a usage error" rc wt-side 2
check "…with HEAD where it was" unmoved side

# A criss-cross: the candidate commits A1, the default branch (000003 landed)
# merges A1 and lands 000004, the candidate merges the default branch's 000003
# and commits again. HEAD and that branch then have two merge bases, A1 and
# the branch's own; passing A1 would renumber 000003 a second time, so
# neither is accepted.
cross_case() {  # <name> <main>
    local name=$1 main=$2 X="$TMP/wt-$1" a1 xmain base
    rm -f "$TMP/wt-$name.rcs"
    git clone -q "$REPO" "$X" && git -C "$X" checkout -q -b cand "$GATED"
    git -C "$X" config user.name t; git -C "$X" config user.email t@t
    (cd "$X" && printf 'a1\n' > docs/a1.md && git add -A && git commit -qm a1)
    a1=$(git -C "$X" rev-parse HEAD)
    git -C "$X" checkout -q -b crossmain "$main" && git -C "$X" merge -q --no-edit "$a1" >/dev/null 2>&1
    (cd "$X" && REPO="$X" && migration 000004_other.up.sql && git add -A && git commit -qm other)
    xmain=$(git -C "$X" rev-parse HEAD)
    git -C "$X" checkout -q cand && git -C "$X" merge -q --no-edit "$main" >/dev/null 2>&1
    (cd "$X" && printf 'later\n' > docs/later.md && git add -A && git commit -qm later)
    git -C "$X" rev-parse HEAD > "$TMP/wt-$name.before"
    for base in "$a1" "$main"; do
        (cd "$X" && MAESTRO_BASE_SHA="$xmain" MAESTRO_MERGE_BASE="$base" MAESTRO_HEAD="$(git rev-parse HEAD)" \
            python3 -I "$SUT" --worktree >/dev/null 2>"$TMP/wt-$name.err"); echo $? >> "$TMP/wt-$name.rcs"
    done
    git -C "$X" merge-base --all HEAD "$xmain" | wc -l | tr -d ' ' > "$TMP/wt-$name.bases"
}
crossed() { [ "$(sort -u "$TMP/wt-$1.rcs")" = 2 ] && [ "$(cat "$TMP/wt-$1.bases")" = 2 ]; }
cross_case cross "$MAIN"
check "a criss-cross history is a usage error, whichever merge base is passed" crossed cross
check "…naming why" grep -qF "(they have 2)" "$TMP/wt-cross.err"
check "…with HEAD where it was" unmoved cross
cross_case crossmig "$MONLY"
check "…and so it is when the default branch moved only a migration, where no other file conflicts" crossed crossmig
check "…with HEAD where it was" unmoved crossmig

# wt_mutant <label> <old> <new> <check…>: the worktree mode with one rule
# dropped; the check must then pass, which proves the case above tests it.
wt_mutant() {
    local label=$1 old=$2 new=$3; shift 3
    python3 -I - "$HERE/agent-migration-renumber" "$TMP/trusted/mutant" "$old" "$new" <<'PY'
import sys
src = open(sys.argv[1]).read()
assert src.count(sys.argv[3]) == 1, "the mutation changed nothing"
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PY
    local keep=$SUT; SUT="$TMP/trusted/mutant"
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
    SUT=$keep
}
m_parent() { wt_case m_parent "$MAIN" 'migration 000003_mine.up.sql' && rc wt-m_parent 0 && ! parent_is m_parent "$MAIN"; }
wt_mutant "with the commit parented on HEAD, the parent case above catches it" \
    '"commit-tree", tree, "-p", main]' '"commit-tree", tree, "-p", head]' m_parent
m_cross() { cross_case m_cross "$MAIN" && ! crossed m_cross; }
wt_mutant "with any one of several merge bases accepted, the criss-cross case catches it" \
    'if merge_base.returncode != 0 or bases != [gated]:' 'if merge_base.returncode != 0 or gated not in bases:' m_cross
m_old() { old_case m_old "$MAIN" && ! rc wt-m_old 2; }
wt_mutant "with the merge base unchecked, the older-merge-base case catches it" \
    'if merge_base.returncode != 0 or bases != [gated]:' 'if False:' m_old

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
