#!/usr/bin/env bash
# Tests for .github/scripts/spec-audit: the filing-time check of lot bodies against the repo.
# Hermetic: each case builds a throwaway git repo; no network, no gh.
# Run: bash .github/scripts/spec-audit.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
AUDIT=${AUDIT:-$HERE/spec-audit}
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1))
         # an intermittent failure must explain itself: the exit code and the head of what was read
         printf '       rc=%s output: %s\n' "${RC-}" "$(head -c 400 < <(printf '%s' "${OUT-}") | tr '\n' '|')"; fi
}
eq() { [ "$1" = "$2" ]; }
has() { grep -q -- "$1" <<<"$OUT"; }
lacks() { ! has "$1"; }

REPO=$TMP/repo; BODIES=$TMP/bodies
mkdir -p "$BODIES"
repo() {  # fresh repo at $REPO
    rm -rf "$REPO"; mkdir -p "$REPO"
    git -C "$REPO" init -q
    put .maestro.yml $'epic:\n  integrator_paths: []'
}
put() { local dir=${REPO}/${1%/*}; [ "$1" = "${1%/*}" ] && dir=$REPO; mkdir -p "$dir"; printf '%s\n' "$2" > "$REPO/$1"; }
commit() {
    git -C "$REPO" add -A
    git -C "$REPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base
}
body() {  # <name> <owns> <reads> <creates> <seams>: each a newline-separated list of bullet lines
    printf '## Brief\n\n### Owns\n%s\n\n### Reads\n%s\n\n### Creates\n%s\n\n### Seams\n%s\n' \
        "$2" "$3" "$4" "$5" > "$BODIES/$1.md"
}
run() { OUT=$(cd "$REPO" && "$AUDIT" "$@" 2>&1); RC=$?; }
refused() { [ "$RC" = 1 ]; }
SEAM='- exists: `depends_on` in `db/seed.sql`'

echo "spec-audit: the motivating case"
repo; put src/plan/graph.py "x"; put db/seed.sql "create table nodes (id int);"; commit
body a '- src/plan/graph.py' '- db/seed.sql' '' "$SEAM"
run "$BODIES/a.md"
check "a seam symbol the file lacks is refused" refused
check "…naming the symbol" has depends_on

repo; put src/plan/graph.py "x"; put db/seed.sql "alter table n add depends_on int;"; commit
run "$BODIES/a.md"
check "the same seam is allowed once the file holds the symbol as a word" eq "$RC" 0
check "…and success is reported" has "1 lot(s), no refusal"

put db/seed.sql "depends_on_x"; commit
run "$BODIES/a.md"
check "a symbol only as part of a longer word is refused (-w)" refused

repo; put src/plan/graph.py "x"; put db/seed.sql "axb"; commit
body a '- src/plan/graph.py' '- db/seed.sql' '' '- exists: `a.b` in `db/seed.sql`'
run "$BODIES/a.md"
check "a regex metacharacter is matched literally (-F)" refused

echo "spec-audit: seams"
repo; put src/plan/graph.py "x"; put db/seed.sql "depends_on"; commit
body a '- src/plan/graph.py' '- db/' '' "$SEAM"
run "$BODIES/a.md"
check "a seam path covered only by a read directory is refused" refused
body a '- src/plan/graph.py' '- db/seed.sql' '' '- exists: `x` in `db/`'
run "$BODIES/a.md"
check "a seam naming a directory is refused" refused
check "…saying to name the file" has "name the file"
body a '- src/plan/' '' '' '- exists: `x` in `src/plan/graph.py`'
run "$BODIES/a.md"
check "a seam path inside an owned directory but not listed is refused" refused
body a '- src/plan/graph.py' '' '' '- the graph is acyclic'
run "$BODIES/a.md"
check "an untagged seam is ignored" eq "$RC" 0
check "…without a word about it" lacks acyclic
body a '- src/plan/graph.py' '' '' '- creates (`Node`) in `src/new.py`'
run "$BODIES/a.md"
check "another tag is ignored" eq "$RC" 0
body a '- `src/plan/graph.py`' '' '' '- exists: `x` in `../etc/passwd`'
run "$BODIES/a.md"
check "an unsafe seam path is refused" refused

echo "spec-audit: owns, reads, creates"
repo; put src/old.py "x"; commit
body a '- src/new.py' '' '' ''
run "$BODIES/a.md"
check "an owned file that does not exist and is not created is refused" refused
body a '- src/new.py' '' '- src/other.py' ''
run "$BODIES/a.md"
check "a created file not owned is refused" refused
body a '- src/new/' '' '- src/new/x.py' ''
run "$BODIES/a.md"
check "a new owned directory with a created file inside it is allowed" eq "$RC" 0
body a '- src/new/x.py' '' '- src/new/' ''
run "$BODIES/a.md"
check "an owned file inside a created directory does not cover the create" refused
body a '- src/new.py' '' '- src/new.py' ''
run "$BODIES/a.md"
check "an owned new file listed in Creates is allowed" eq "$RC" 0
body a '- src/old.py (note)' '' '' ''
run "$BODIES/a.md"
check "an annotated owns entry is refused" refused
body a '- src/old.py' '- src/gone.py' '' ''
run "$BODIES/a.md"
check "a read that exists nowhere is refused" refused
body a '- src/old.py' '- src/a b.py' '' ''
run "$BODIES/a.md"
check "a read outside the grammar is refused" refused
body a '- src/old.py' '- src/made.py' '' ''
body b '- src/made.py' '' '- src/made.py' ''
run "$BODIES/a.md" "$BODIES/b.md"
check "a read created by another lot is allowed" eq "$RC" 0
check "…and both lots are counted" has "2 lot(s)"
run "$BODIES/a.md"
check "…and refused when that lot is not passed" refused

echo "spec-audit: overlap between lots"
repo; put src/a/b.py x; put src/ab/c.py x; put src/a.py x; commit
body a '- src/a/' '' '' ''
body b '- src/a/b.py' '' '' ''
run "$BODIES/a.md" "$BODIES/b.md"
check "a directory and a file inside it are refused" refused
check "…as one overlap line for the pair" eq "$(printf '%s' "$OUT" | grep -c overlap)" 1
body a '- src/a.py' '' '' ''
body b '- src/ab/' '' '' ''
run "$BODIES/a.md" "$BODIES/b.md"
check "sibling names sharing a prefix are allowed" eq "$RC" 0

echo "spec-audit: the committed tree, not the local disk"
repo; put src/old.py "x"; put db/seed.sql "create table n (id int);"; commit
body a '- Src/Old.py' '' '' ''
run "$BODIES/a.md"
check "an owned path differing from the tracked one only in case is refused" refused
body a '- src/old.py' '- DB/SEED.sql' '' ''
run "$BODIES/a.md"
check "a read path differing only in case is refused" refused
put src/untracked.py "x"
body a '- src/untracked.py' '' '' ''
run "$BODIES/a.md"
check "an untracked file on disk does not exist for a lot" refused
put db/seed.sql "depends_on"
body a '- src/old.py' '- db/seed.sql' '' "$SEAM"
run "$BODIES/a.md"
check "a seam symbol only in an uncommitted edit is refused" refused
commit; run "$BODIES/a.md"
check "…and allowed once committed" eq "$RC" 0
body a '- src/old.py' '- db/seed.sql' '' '- exists: `depends_on` in `DB/Seed.sql`'
run "$BODIES/a.md"
check "a seam path is matched against Owns and Reads by its exact spelling" has "not one of this lot"

echo "spec-audit: lots and sections"
body a '- src/old.py' '- src/made/' '' ''
body b '- src/made/' '' '- src/made/x.py' ''
run "$BODIES/a.md" "$BODIES/b.md"
check "a read directory another lot creates a file in is allowed" eq "$RC" 0
printf '## Brief\n\n### Owns:\n- src/nonexistent.py\n' > "$BODIES/c.md"
run "$BODIES/c.md"
check "a lot with no ### Owns section is refused, as the lane refuses it" refused
check "…saying so" has "no \`### Owns\`"

echo "spec-audit: seam tag spellings"
body a '- src/old.py' '- db/seed.sql' '' '- **exists:** `nothere` in `db/seed.sql`'
run "$BODIES/a.md"
check "a bold exists: tag is read" refused
body a '- src/old.py' '- db/seed.sql' '' '- Exists: `nothere` in `db/seed.sql`'
run "$BODIES/a.md"
check "a capitalised Exists: tag is read" refused
body a '- src/old.py' '- db/seed.sql' '' '- **exists:** `depends_on` in `db/seed.sql`'
run "$BODIES/a.md"
check "…and refused even when the symbol is there: only the plain form is checked" has "does not read"

for tag in '**Exists**:' '_exists_:' '`exists:`' '_exists_: missing backticks'; do
    body a '- src/old.py' '- db/seed.sql' '' "- $tag \`nothere\` in \`db/seed.sql\`"
    run "$BODIES/a.md"
    check "the tag spelled $tag is read" refused
done
body a '- src/old.py' '- db/seed.sql' '' '- exists: depends_on in db/seed.sql'
run "$BODIES/a.md"
check "a seam opening with the tag that does not parse is refused, not skipped" has "does not read"
body a '- src/old.py' '- db/seed.sql' '' '- Removed, it no longer exists: `gone_fn` in `db/seed.sql`'
run "$BODIES/a.md"
check "the tag inside a sentence is not read as a claim" eq "$RC" 0
body a '- src/old.py' '- db/seed.sql' '' '- existsx: `nothere` in `db/seed.sql`'
run "$BODIES/a.md"
check "a word that only starts with exists is not the tag" eq "$RC" 0

for prefix in '1.' '- [ ]' '*'; do
    body a '- src/old.py' '- db/seed.sql' '' "$prefix exists: \`nothere\` in \`db/seed.sql\`"
    run "$BODIES/a.md"
    check "a claim after the list marker $prefix is checked" has nothere
    body a '- src/old.py' '- db/seed.sql' '' "$prefix exists: \`depends_on\` in \`db/seed.sql\` — the seed column"
    run "$BODIES/a.md"
    check "…and allowed when the symbol is there, with prose after it" eq "$RC" 0
done
printf '## Brief\n\n### Owns\n- src/old.py\n\n### Reads\n- db/seed.sql\n\n### Seams\nexists: `nothere` in `db/seed.sql`\n' > "$BODIES/c.md"
run "$BODIES/c.md"
check "a bare claim line with no list marker is checked" has nothere
body a '- src/old.py' '- db/seed.sql' '' '- exists: `depends_on` in `db/seed.sql`; exists: `nothere` in `db/seed.sql`'
run "$BODIES/a.md"
check "a second claim on one line is refused, not skipped" has "more than one"

echo "spec-audit: directories read off HEAD"
repo; put src/d/x.py x; put src/f x; put src/madex.py x; commit
body a '- src/d' '' '' ''
run "$BODIES/a.md"
check "a tracked directory owned without its / is refused" has "trailing"
rm "$REPO/src/f"; mkdir "$REPO/src/f"
body a '- src/f' '' '' ''
run "$BODIES/a.md"
check "a tracked file replaced on disk by a directory is still a file" eq "$RC" 0
body a '- src/d/x.py' '- src/made/' '' ''
body b '- src/madex.py' '' '- src/madex.py' ''
run "$BODIES/a.md" "$BODIES/b.md"
check "a read directory is not created by a sibling sharing its prefix" refused

echo "spec-audit: pathspec magic"
repo; put src/old.py x; put ':x.py' "other"; put x.py "magicsym"; commit
body a '- src/old.py' '- :x.py' '' '- exists: `magicsym` in `:x.py`'
run "$BODIES/a.md"
check "a leading : is a literal file name, not pathspec magic" refused
repo; put src/old.py x; put ':x.py' "magicsym"; put x.py "other"; commit
run "$BODIES/a.md"
check "…so the symbol in the file named :x.py is found" eq "$RC" 0

echo "spec-audit: integrator paths"
MAESTRO=$'epic:\n  integrator_paths:\n    - src/routes/'
repo; put src/routes/a.py x; put src/routesx.py x; put .maestro.yml "$MAESTRO"; commit
body a '- src/routes/a.py' '' '' ''
run "$BODIES/a.md"
check "an owned path inside an integrator directory is refused" refused
body a '- src/routesx.py' '' '' ''
run "$BODIES/a.md"
check "…and a sibling sharing its prefix is allowed" eq "$RC" 0
repo; put src/routes.py x; put src/routesx.py x; put .maestro.yml $'epic:\n  integrator_paths: [src/routes.py]'; commit
body a '- src/routes.py' '' '' ''
run "$BODIES/a.md"
check "a registry file listed as integrator is refused" refused
body a '- src/routesx.py' '' '' ''
run "$BODIES/a.md"
check "…and src/routesx.py beside src/routes.py is allowed" eq "$RC" 0
body a '- src/routes.py' '' '' ''
run --standalone "$BODIES/a.md"
check "a standalone issue owning a registry file is allowed: it is its own integrator" eq "$RC" 0
run "$BODIES/a.md"
check "…the same body as an epic's lot, the default, is refused" refused
check "…naming the integrator" has "integrator"
body b '- src/routesx.py' '' '' ''
run --standalone "$BODIES/a.md" "$BODIES/b.md"
check "standalone takes one body only: more is a usage error" eq "$RC" 2
body a '- src/missing.py' '' '' ''
run --standalone "$BODIES/a.md"
check "standalone still refuses an Owns path absent from the tree" refused
git -C "$REPO" rm -q .maestro.yml; commit
body a '- src/routesx.py' '' '' ''
run "$BODIES/a.md"
check "no .maestro.yml at HEAD and no module selection: passes, integrator paths unprotected (documented)" eq "$RC" 0
check "…printing that Maestro decides at admission" has "Maestro decides eligibility at admission"
put .maestro.yml "$MAESTRO"
run "$BODIES/a.md"
check "…and an untracked copy on disk does not stand in for it" has "Maestro decides eligibility at admission"
for cfg in $'epic: [a]' $'epic:\n  integrator_paths: src/routes/' $'epic:\n  integrator_paths: [1]' $'epic:\n  integrator_paths: [""]' $'epic: {' $'- a\n- b'; do
    repo; put src/a.py x; put .maestro.yml "$cfg"; commit
    body a '- src/a.py' '' '' ''
    run "$BODIES/a.md"
    check "a malformed .maestro.yml ($(printf '%s' "$cfg" | tr '\n' ' ')) is a usage error" eq "$RC" 2
done
echo "spec-audit: a bad integrator entry is refused, as Maestro's loader refuses it"
for entry in '../registry' '/registry' 'src/*' 'src/rou tes.py'; do
    repo; put src/a.py x; put .maestro.yml "$(printf 'epic:\n  integrator_paths:\n    - "%s"' "$entry")"; commit
    body a '- src/a.py' '' '' ''
    run "$BODIES/a.md"
    check "the integrator entry '$entry' is a usage error" eq "$RC" 2
    check "...naming the entry" has "$entry"
done
repo; put src/a.py x; put src/routes/a.py x; put .maestro.yml $'epic:\n  integrator_paths:\n    - src/registry.py\n    - src/routes/'; commit
body a '- src/a.py' '' '' ''
run "$BODIES/a.md"
check "a file entry and a directory entry still work" eq "$RC" 0

echo "spec-audit: the fault named is the actual one"
for cfg in $'epic:\n  integrator_paths:' $'epic:\n  integrator_paths: true' $'epic:\n  integrator_paths: 3' $'epic:\n  integrator_paths: {a: b}' $'epic:\n  integrator_paths: [1]'; do
    repo; put src/a.py x; put .maestro.yml "$cfg"; commit
    body a '- src/a.py' '' '' ''
    run "$BODIES/a.md"
    check "a malformed integrator_paths ($(printf '%s' "$cfg" | tr '\n' ' ')) is a usage error" eq "$RC" 2
    check "...saying it is malformed, not to add it" has "epic.integrator_paths must be a list of non-empty strings"
    check "...without the add-it advice" lacks "add epic.integrator_paths"
done
repo; put src/a.py x; rm "$REPO/.maestro.yml"; ln -s other "$REPO/.maestro.yml"; commit
body a '- src/a.py' '' '' ''
run "$BODIES/a.md"
check "a symlinked .maestro.yml at HEAD is a usage error" eq "$RC" 2
check "...saying it is a symlink" has "symlink"
repo; put src/a.py x; rm "$REPO/.maestro.yml"; put .maestro.yml/x "epic: {}"; commit
run "$BODIES/a.md"
check "a .maestro.yml directory at HEAD is a usage error" eq "$RC" 2
check "...saying it is a directory" has "directory"
repo; put src/a.py x; put .maestro.yml "epic: $(printf '[%.0s' $(seq 3000))"; commit
run "$BODIES/a.md"
check "a deeply nested .maestro.yml is a usage error, not a crash" eq "$RC" 2
check "...saying it is too deeply nested" has "too deeply nested"

repo; put src/a.py x; put .maestro.yml $'write_paths: [src/]'; commit
run "$BODIES/a.md"
check "an absent epic block is a usage error" eq "$RC" 2
check "…saying to add epic.integrator_paths" has "add epic.integrator_paths to .maestro.yml"
repo; put src/a.py x; put .maestro.yml $'epic:\n  enabled: true'; commit
run "$BODIES/a.md"
check "an epic block with no integrator_paths is a usage error" eq "$RC" 2
repo; put src/routes/a.py x; put .maestro.yml "$MAESTRO"; commit
put .maestro.yml $'epic:\n  integrator_paths: []'
body a '- src/routes/a.py' '' '' ''
run "$BODIES/a.md"
check "the committed integrator list wins over an uncommitted edit" refused
NOYAML=$TMP/noyaml; mkdir -p "$NOYAML"; printf 'raise ImportError("no yaml")\n' > "$NOYAML/yaml.py"
OUT=$(cd "$REPO" && PYTHONPATH="$NOYAML" "$AUDIT" "$BODIES/a.md" 2>&1); RC=$?
check "without PyYAML it is a usage error" eq "$RC" 2
check "…saying PyYAML" has "PyYAML"
repo
OUT=$(cd "$REPO" && "$AUDIT" "$BODIES/a.md" 2>&1); RC=$?
check "a repository with no commit is a usage error" eq "$RC" 2

echo "spec-audit: every refusal carries a stable code"
repo; put src/old.py "x"; put db/seed.sql "depends_on"; commit
printf '## Brief\n\n### Owns:\n- src/nonexistent.py\n' > "$BODIES/c.md"
run "$BODIES/c.md"
check "a line reads spec-audit: <lot>: <code>: <message>" has "^spec-audit: $BODIES/c.md: no-owns: the brief declares no"
body a '- src/old.py (note)' '' '' ''; run "$BODIES/a.md"
check "an annotated Owns entry is owns-annotation" has ": owns-annotation: "
body a '- src/*.py' '' '' ''; run "$BODIES/a.md"
check "a glob is owns-glob" has ": owns-glob: "
body a '- src/old.py' '- src/gone.py' '' ''; run "$BODIES/a.md"
check "a missing read is reads-missing" has ": reads-missing: "
body a '- src/new.py' '' '' ''; run "$BODIES/a.md"
check "an owned file nothing creates is owns-missing-creates" has ": owns-missing-creates: "
body a '- src/old.py' '' '- src/other.py' ''; run "$BODIES/a.md"
check "a created file not owned is creates-not-owned" has ": creates-not-owned: "
body a '- src/old.py' '- db/seed.sql' '' '- exists: `nothere` in `db/seed.sql`'; run "$BODIES/a.md"
check "a missing seam symbol is seam-symbol-missing" has ": seam-symbol-missing: "
body a '- src/old.py' '' '' '- exists: `x` in `db/seed.sql`'; run "$BODIES/a.md"
check "a seam path outside Owns and Reads is seam-not-listed" has ": seam-not-listed: "
body a '- src/old.py' '- db/seed.sql' '' '- exists: depends_on in db/seed.sql'; run "$BODIES/a.md"
check "a malformed tagged seam is seam-malformed" has ": seam-malformed: "
body a '- src/old.py' '' '' ''; body b '- src/old.py' '' '' ''; run "$BODIES/a.md" "$BODIES/b.md"
check "two lots on one file are owns-overlap" has ": owns-overlap: "
body a '- src/old.py' '' '' ''; run --ref nosuchref "$BODIES/a.md"
check "an unresolvable --ref is exit 2" eq "$RC" 2
check "…with the environment code ref-invalid" has "^spec-audit: ref-invalid: "
run
check "no argument is exit 2 with the code usage" has "^spec-audit: usage: "

echo "spec-audit: warnings never change the exit code"
repo; put src/old.py "x"; commit
body a '- src/old.py' '' '' ''; run "$BODIES/a.md"
check "a lot with no ### Entry points passes" eq "$RC" 0
check "…with a warning line: spec-audit: <lot>: warning <code>: <message>" has "^spec-audit: $BODIES/a.md: warning entry-points-absent: "
check "…and the success line still printed" has "1 lot(s), no refusal"
printf '## Brief\n\n### Owns\n- src/old.py\n\n### Entry points\n- src/old.py:handler — changes\n- `src/old.py:Section name` — starts here\n' > "$BODIES/c.md"
run "$BODIES/c.md"
check "entry points as path:<symbol or section> pass" eq "$RC" 0
check "…with no warning" lacks "warning"
printf '## Brief\n\n### Owns\n- src/old.py\n\n### Entry points\n- src/old.py handler\n- src/old.py: handler\n' > "$BODIES/c.md"
run "$BODIES/c.md"
check "a line that is not path:<symbol> still passes" eq "$RC" 0
check "…with a warning naming it" has "warning entry-points-malformed: .*src/old.py handler"
body a '- src/new.py' '' '' ''; run "$BODIES/a.md"
check "a refused lot keeps exit 1 whatever warnings accompany it" eq "$RC" 1
check "…and prints both the refusal and the warning" has "warning entry-points-absent"

echo "spec-audit: a Reads entry another lot creates needs that lot under Blocked by"
repo; put src/old.py "x"; commit
printf '## Brief\n\n### Owns\n- src/old.py\n\n### Reads\n- src/made.py\n\n### Blocked by\n%s\n' '- none' > "$BODIES/lot-11.md"
printf '## Brief\n\n### Owns\n- src/made.py\n\n### Creates\n- src/made.py\n' > "$BODIES/lot-12.md"
run "$BODIES/lot-11.md" "$BODIES/lot-12.md"
check "a read of another numbered lot's Creates with no Blocked by is refused" eq "$RC" 1
check "…as reads-needs-blocked-by naming the lot" has "lot-11.md: reads-needs-blocked-by: .*#12"
printf '## Brief\n\n### Owns\n- src/old.py\n\n### Reads\n- src/made.py\n\n### Blocked by\n- #12 the made file\n' > "$BODIES/lot-11.md"
run "$BODIES/lot-11.md" "$BODIES/lot-12.md"
check "the same pair is allowed once Blocked by lists that lot" eq "$RC" 0
printf '## Brief\n\n### Owns\n- src/old.py\n\n### Reads\n- src/dir/\n\n### Blocked by\n- #13\n' > "$BODIES/lot-11.md"
printf '## Brief\n\n### Owns\n- src/dir/\n\n### Creates\n- src/dir/\n' > "$BODIES/lot-12.md"
run "$BODIES/lot-11.md" "$BODIES/lot-12.md"
check "a Blocked by naming a different lot does not excuse the read of a created directory" eq "$RC" 1
body a '- src/old.py' '- src/made.py' '' ''
body b '- src/made.py' '' '- src/made.py' ''
run "$BODIES/a.md" "$BODIES/b.md"
check "drafts without numbers skip the check" eq "$RC" 0

echo "spec-audit: a migration directory holds only migrations and its checksum or append file"
repo; put src/old.py "x"; put .github/agent-migrations $'# one directory\ndb/migrations/  width=6  suffix=.up.sql  checksums=checksums.txt  append=tables.txt'
put db/migrations/000001_init.up.sql x; put db/migrations/checksums.txt x; put db/migrations/tables.txt x; commit
body a '- db/migrations/000002_add_x.up.sql' '' '- db/migrations/000002_add_x.up.sql' ''
run "$BODIES/a.md"
check "a migration file of the directory's grammar is allowed" eq "$RC" 0
body a '- db/migrations/000002_add_x.up.sql
- db/migrations/checksums.txt
- db/migrations/tables.txt' '' '- db/migrations/000002_add_x.up.sql' ''
run "$BODIES/a.md"
check "…and so are its checksum and append files" eq "$RC" 0
body a '- db/migrations/000002_add_x_test.go' '' '- db/migrations/000002_add_x_test.go' ''
run "$BODIES/a.md"
check "a test file in the directory is refused" eq "$RC" 1
check "…as migration-dir-foreign-file" has ": migration-dir-foreign-file: "
body a '- db/migrations/0002_add_x.up.sql' '' '- db/migrations/0002_add_x.up.sql' ''
run "$BODIES/a.md"
check "a migration of the wrong width is refused" eq "$RC" 1
body a '- db/' '' '' ''
run "$BODIES/a.md"
check "an Owns directory containing the migration directory is refused" has "migration-dir-foreign-file"
body a '- src/old.py' '' '- src/old.py' ''
run "$BODIES/a.md"
check "a path elsewhere is untouched" eq "$RC" 0
repo; put src/old.py "x"; put .maestro.yml $'epic:\n  integrator_paths: []\nadd_only_paths: ["db/other/*.sql"]'; put db/other/a_test.go x; commit
body a '- db/other/a_test.go' '' '' ''
run "$BODIES/a.md"
check "an add_only_paths glob that agent-migrations does not configure is not judged" eq "$RC" 0

echo "spec-audit: --ref reads the tree, .maestro.yml and the migration config from that commit"
repo; put src/old.py "x"; commit
FIRST=$(git -C "$REPO" rev-parse HEAD)
put src/new.py "x"; put .maestro.yml $'epic:\n  integrator_paths: [src/new.py]'; commit
body a '- src/new.py' '' '' ''
run "$BODIES/a.md"
check "at HEAD the registry file is refused" eq "$RC" 1
run --ref "$FIRST" "$BODIES/a.md"
check "at the earlier commit the file does not exist and nothing creates it" eq "$RC" 1
check "…as owns-missing-creates, not the registry refusal" has "owns-missing-creates"
body a '- src/old.py' '' '' ''
run --ref "$FIRST" "$BODIES/a.md"
check "a lot valid at the earlier commit passes there" eq "$RC" 0
run --ref=HEAD "$BODIES/a.md"
check "--ref=<commit> is read too" eq "$RC" 0
run --ref -x "$BODIES/a.md"
check "a ref that opens with - is refused" eq "$RC" 2

echo "spec-audit: a Blocked by cycle among numbered lots is refused"
numbered() {  # <n> <owns+creates path> <reads path or empty> <blocked-by lines>
    printf '## Brief\n\n### Owns\n- %s\n\n### Reads\n%s\n\n### Creates\n- %s\n\n### Blocked by\n%s\n' \
        "$2" "${3:+- $3}" "$2" "$4" > "$BODIES/lot-$1.md"
}
repo; commit
numbered 11 src/a.py src/b.py '- #12'; numbered 12 src/b.py src/a.py '- #11'
run "$BODIES/lot-11.md" "$BODIES/lot-12.md"
check "two lots each blocked by the other are refused" eq "$RC" 1
check "…as blocked-by-cycle naming each lot" has "lot-11.md: blocked-by-cycle: lot #11 .* #12"
check "…and the other one" has "lot-12.md: blocked-by-cycle: lot #12 .* #11"
check "…saying to merge the lots or cut the seam" has "merge the lots or cut the seam"
numbered 21 src/x.py src/z.py '- #23'; numbered 22 src/y.py src/x.py '- #21'; numbered 23 src/z.py src/y.py '- #22'
run "$BODIES/lot-21.md" "$BODIES/lot-22.md" "$BODIES/lot-23.md"
check "a three-lot cycle A to B to C to A is refused" eq "$RC" 1
check "…naming all three lots" eq "$(printf '%s' "$OUT" | grep -c blocked-by-cycle)" 3
numbered 31 src/a.py '' '- #31'
run "$BODIES/lot-31.md"
check "a lot blocked by itself is refused" has "blocked-by-cycle: lot #31 is in a .* cycle with itself"
numbered 11 src/a.py src/b.py '- #12'; numbered 12 src/b.py '' '- none'
run "$BODIES/lot-11.md" "$BODIES/lot-12.md"
check "a chain A blocked by B with no cycle is allowed" eq "$RC" 0
numbered 11 src/a.py src/b.py '- #12'; numbered 12 src/b.py src/c.py '- #13'; numbered 13 src/c.py '' '- #99'
run "$BODIES/lot-11.md" "$BODIES/lot-12.md" "$BODIES/lot-13.md"
check "a longer chain, one blocker outside the passed lots, is allowed" eq "$RC" 0

echo "spec-audit: migration directory messages fit the fault"
repo; put src/old.py "x"; put .github/agent-migrations $'db/migrations/  width=6  suffix=.up.sql  checksums=checksums.txt'
put db/migrations/000001_init.up.sql x; put db/migrations/checksums.txt x; commit
body a '- DB/migrations/000002_add_x.up.sql' '' '- DB/migrations/000002_add_x.up.sql' ''
run "$BODIES/a.md"
check "a migration directory spelled with another case is refused" eq "$RC" 1
check "…as migration-dir-spelling, naming the configured spelling" has "migration-dir-spelling: .*spells the migration directory db/migrations/ another way"
body a '- db/migrations/000002_add_x.up.sql' '' '- db/migrations/000002_add_x.up.sql' ''
run "$BODIES/a.md"
check "the exact spelling of a migration is allowed" eq "$RC" 0
body a '- db/migrations/0002_add_x.up.sql' '' '- db/migrations/0002_add_x.up.sql' ''
run "$BODIES/a.md"
check "a wrong-width name says what the directory holds" has "not a migration (6 digits, \`_\`, a lowercase slug, then \`.up.sql\`) nor its checksum or append file (\`checksums.txt\`)"
check "…and not the parent-directory advice" lacks "names the migration files"
body a '- db/' '' '' ''
run "$BODIES/a.md"
check "a parent directory of the migration directory says to name files" has "or a parent of it; a lot names the migration files, never the directory"
body a '- db/migrations/' '' '' ''
run "$BODIES/a.md"
check "the migration directory itself says the same" has "or a parent of it; a lot names the migration files"
check "…and not the wrong-width advice" lacks "6 digits"

echo "spec-audit: --ref decides the seam symbol, the migration config and the tree"
repo; put src/old.py "x"; put db/seed.sql "depends_on"; commit
FIRST=$(git -C "$REPO" rev-parse HEAD)
put db/seed.sql "other"; commit
body a '- src/old.py' '- db/seed.sql' '' "$SEAM"
run "$BODIES/a.md"
check "a seam symbol that only the first commit holds is refused at HEAD" has "seam-symbol-missing"
run --ref "$FIRST" "$BODIES/a.md"
check "…and allowed with --ref naming that commit" eq "$RC" 0
repo; put src/old.py "x"; put .github/agent-migrations $'db/migrations/  width=6  suffix=.up.sql'; put db/migrations/000001_init.up.sql x; commit
FIRST=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" rm -q .github/agent-migrations; commit
body a '- db/migrations/000002_add_x_test.go' '' '- db/migrations/000002_add_x_test.go' ''
run "$BODIES/a.md"
check "a test file in a directory the HEAD config no longer lists is allowed" eq "$RC" 0
run --ref "$FIRST" "$BODIES/a.md"
check "…and refused with --ref naming the commit whose config lists it" has "migration-dir-foreign-file"
repo; put src/old.py "x"; commit
FIRST=$(git -C "$REPO" rev-parse HEAD)
put src/new.py "x"; commit
body a '- src/new.py' '' '' ''
run "$BODIES/a.md"
check "an owned file only HEAD tracks is allowed at HEAD" eq "$RC" 0
run --ref "$FIRST" "$BODIES/a.md"
check "…and refused with --ref naming the commit before it existed" has "owns-missing-creates"

echo "spec-audit: invocation"
repo; put src/a/b.py x; commit
body a '- src/a/b.py' '' '' ''
OUT=$(cd "$REPO/src/a" && "$AUDIT" ../../../bodies/a.md 2>&1); RC=$?
check "it runs from a subdirectory of the checkout, with a relative body path" eq "$RC" 0
OUT=$(cd "$REPO" && "$AUDIT" 2>&1); RC=$?
check "no argument is a usage error" eq "$RC" 2
OUT=$(cd "$REPO" && "$AUDIT" "$BODIES/none.md" 2>&1); RC=$?
check "an unreadable body is a usage error" eq "$RC" 2

echo "spec-audit --session: every draft of a session, as one graph"
SES=$TMP/session; OPUS='Expected minimum reviewer tier: Opus — a seam others read'
SONNET='Expected minimum reviewer tier: Sonnet — mechanical'
SIZE='Expected size: ~60 implement minutes, ~300 production lines'
# sbody <id> <owns> <reads> <creates> <blocked by> [tier line]: a session body, in $SES/<id>.md, carrying $SIZEL.
sbody() {
    mkdir -p "$SES"
    printf '## Brief\n\n%s\n%s\n\n### Owns\n%s\n\n### Reads\n%s\n\n### Creates\n%s\n\n### Blocked by\n%s\n' \
        "${6-$SONNET}" "${SIZEL-$SIZE}" "$2" "$3" "$4" "${5:-- none}" > "$SES/$1.md"
}
ebody() { mkdir -p "$SES"; printf '## Plan\n\n%s\n%s\n\n## Tasks\n' "${2-$OPUS}" "${SIZEL-$SIZE}" > "$SES/$1.md"; }  # <id> [tier line]
manifest() { mkdir -p "$SES"; printf '# id kind epic body\n' > "$SES/m.txt"; printf '%s\n' "$@" >> "$SES/m.txt"; }
srun() { OUT=$(cd "$REPO" && "$AUDIT" --session "$SES/m.txt" "$@" 2>&1); RC=$?; }

repo; put src/old.py x; commit; rm -rf "$SES"
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/old.py' '- src/shared.py' '' '- LOT-seam'
manifest 'seam standalone - seam.md' 'user standalone - user.md'
srun
check "a standalone reading what the seam issue creates, blocked by it, passes" eq "$RC" 0
check "…the order puts the seam first" has "session order: seam, user"
check "…and reports the session" has "session of 2 issue(s), no refusal"
run --standalone "$SES/user.md"
check "…where the same body audited alone could not resolve its Reads" has "reads-missing"
sbody user '- src/old.py' '- src/shared.py' '' ''; srun
check "reading what another unit creates without being blocked by it is refused" has "user: reads-needs-blocked-by: "
sbody user '- src/old.py' '- src/shared.py' '' '- LOT-nope'; srun
check "a placeholder naming no issue of the session is refused" has "user: session-dangling-ref: .*LOT-nope"
sbody other '- src/other.py' '' '- src/other.py' ''
sbody user '- src/old.py' '- src/shared.py' '' $'- LOT-seam\n- LOT-other'
manifest 'seam standalone - seam.md' 'other standalone - other.md' 'user standalone - user.md'; srun
check "an edge to an issue whose Creates the body does not read is refused" has "user: blocked-by-not-seam: .*LOT-other"
printf '## Questions\n1. Which rate? — the owner\n' > "$SES/dec.md"
sbody user '- src/old.py' '- src/shared.py' '' $'- LOT-seam\n- LOT-dec'
manifest 'seam standalone - seam.md' 'dec decision - dec.md' 'user standalone - user.md'; srun
check "an edge to a decision is refused: a decision is no dependency" has "user: blocked-by-not-seam: .*LOT-dec"
check "…and a decision issue needs no tier line (must remain allowed)" lacks "dec: tier-"
sbody user '- src/old.py' '- src/shared.py' '' $'- LOT-seam\n- the owner picks the rate'; srun
check "a free-text blocker is refused: it is a question" has "user: blocked-by-not-seam: .*## Questions"

echo "spec-audit --session: cycles, inside a unit and across units"
sbody a '- src/a.py' '- src/b.py' '- src/a.py' '- LOT-b'
sbody b '- src/b.py' '- src/a.py' '- src/b.py' '- LOT-a'
manifest 'a standalone - a.md' 'b standalone - b.md'; srun
check "two standalone issues blocking each other are a cycle" has "blocked-by-cycle"
check "…and no order is printed" lacks "session order"
ebody e
sbody l1 '- src/l1.py' '- src/s.py' '- src/l1.py' '- LOT-s'
sbody l2 '- src/l2.py' '' '- src/l2.py' ''
sbody s '- src/s.py' '- src/l2.py' '- src/s.py' '- LOT-l2'
manifest 'e epic - e.md' 'l1 lot e l1.md' 'l2 lot e l2.md' 's standalone - s.md'; srun
check "an epic's lot waiting on a standalone that waits on another lot of the epic is a cycle of units" has "blocked-by-cycle: .*e"
sbody l1 '- src/l1.py' '- src/l2.py' '- src/l1.py' '- LOT-l2'
sbody s '- src/s.py' '' '- src/s.py' ''
srun
check "the same epic with its lots in order passes (must remain allowed)" eq "$RC" 0

echo "spec-audit --session: Owns overlap is refused inside an epic only"
sbody x1 '- src/old.py' '' '' ''; sbody x2 '- src/old.py' '' '' ''
manifest 'x1 standalone - x1.md' 'x2 standalone - x2.md'; srun
check "two standalone issues owning one file pass: the resync owns the conflict" eq "$RC" 0
check "…and the file is in the table" has "src/old.py: x1, x2"
check "…below the hot threshold, with no warning" lacks "hot-file"
ebody e; ebody f
manifest 'e epic - e.md' 'x1 lot e x1.md' 'f epic - f.md' 'x2 lot f x2.md'; srun
check "two lots of two epics owning one file pass" eq "$RC" 0
manifest 'e epic - e.md' 'x1 lot e x1.md' 'x2 lot e x2.md'; srun
check "two lots of one epic owning one file are refused" has "owns-overlap"
sbody x3 '- src/old.py' '' '' ''
manifest 'x1 standalone - x1.md' 'x2 standalone - x2.md' 'e epic - e.md' 'x3 lot e x3.md'; srun
check "a file three issues own is a hot-file warning naming them" has "warning hot-file: .*src/old.py.*x1, x2, x3"
check "…which never refuses" eq "$RC" 0
sbody x3 '- src/new.py' '' '- src/new.py' ''; sbody x4 '- src/new.py' '' '- src/new.py' ''
manifest 'x3 standalone - x3.md' 'x4 standalone - x4.md'; srun
check "a file issues create is not touched: no table entry for it" lacks "src/new.py:"

echo "spec-audit --session: the reviewer tier line"
sbody t '- src/old.py' '' '' '' ''
manifest 't standalone - t.md'; srun
check "an issue with no tier line is refused" has "t: tier-missing: "
sbody t '- src/old.py' '' '' '' 'Expected minimum reviewer tier: opus - lower case'; srun
check "a line out of the grammar is refused" has "t: tier-malformed: "
sbody t '- src/old.py' '' '' '' "$OPUS"; srun
check "an Opus line passes" eq "$RC" 0
ebody e "$SONNET"; sbody t '- src/old.py' '' '' ''
manifest 'e epic - e.md' 't lot e t.md'; srun
check "an epic whose tier is not Opus is refused" has "e: tier-malformed: .*Opus"

echo "spec-audit --session: the expected size line and the delivery limits"
# szrun <size line>: one standalone issue owning src/old.py, carrying that size line (none when empty).
szrun() { SIZEL=$1 sbody z '- src/old.py' '' '' ''; manifest 'z standalone - z.md'; srun; }
repo; put src/old.py x; commit; rm -rf "$SES"
szrun ''
check "a change issue with no size line is size-missing" has "z: size-missing: "
check "…and is refused" refused
szrun "$SIZE"
check "a change issue with a sound size line passes (must remain allowed)" eq "$RC" 0
check "…with no size warning" lacks "warning \(unit\|step\)-"
printf '## Questions\n1. Which rate? — the owner\n' > "$SES/dec.md"
manifest 'dec decision - dec.md'; srun
check "a decision issue with no size line is not size-missing (must remain allowed)" lacks "size-missing"
szrun 'Expected size: ~60 implement minutes'
check "a malformed size line is size-malformed" has "z: size-malformed: "
szrun $'```\n'"$SIZE"$'\n```'
check "a size line only inside a fenced block counts as missing" has "z: size-missing: "
szrun 'Expected size: ~20 implement minutes, ~120 production lines'
check "20 minutes is a unit-below-floor warning" has "z: warning unit-below-floor: "
check "…which never refuses" eq "$RC" 0
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' sbody z '- src/old.py' '' '' ''
printf '\n## Reproduction\n\nrun x\n' >> "$SES/z.md"; manifest 'z standalone - z.md'; srun
check "a 15-minute issue carrying a Reproduction has no floor warning (must remain allowed)" lacks "unit-below-floor"
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' sbody z '- src/s.py' '' '- src/s.py' ''
manifest 'z standalone - z.md'; srun
check "a 15-minute issue that merely creates files, with no issue blocked by it, is not a seam: floor warning" has "z: warning unit-below-floor: "
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' sbody z '- src/s.py' '' '- src/s.py' ''
sbody user '- src/old.py' '- src/s.py' '' '- LOT-z'
manifest 'z standalone - z.md' 'user standalone - user.md'; srun
check "…while the same 15-minute issue another issue is blocked by is a seam: no floor warning (must remain allowed)" lacks "z: warning unit-below-floor"
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' ebody e
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' sbody l1 '- src/s.py' '' '- src/s.py' ''
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' sbody l2 '- src/t.py' '- src/s.py' '' '- LOT-l1'
manifest 'e epic - e.md' 'l1 lot e l1.md' 'l2 lot e l2.md'; srun
check "an epic whose only edge is between its own lots is no seam: floor warning" has "e: warning unit-below-floor: "
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' ebody e
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' sbody l1 '- src/s.py' '' '- src/s.py' ''
sbody user '- src/old.py' '- src/s.py' '' '- LOT-l1'
manifest 'e epic - e.md' 'l1 lot e l1.md' 'user standalone - user.md'; srun
check "an issue blocked by a lot makes that lot's epic a seam too: no floor warning on the epic (must remain allowed)" lacks "e: warning unit-below-floor"
szrun 'Expected size: ~60 implement minutes, ~1200 production lines'
check "1200 production lines is a unit-above-ceiling warning (default 1000)" has "z: warning unit-above-ceiling: "
szrun 'Expected size: ~60 implement minutes, ~800 production lines'
check "800 production lines raises nothing against the default (must remain allowed)" lacks "unit-above-ceiling"
szrun 'Expected size: ~100 implement minutes, ~300 production lines'
check "a 100-minute unit is a step-above-ceiling warning" has "z: warning step-above-ceiling: "
SIZEL='Expected size: ~60 implement minutes, ~500 production lines' sbody z '- .github/x.py' '' '' ''
manifest 'z standalone - z.md'; srun
check "500 lines owning a risk path is a unit-above-ceiling warning (default 400)" has "z: warning unit-above-ceiling: .*risk"
SIZEL='Expected size: ~60 implement minutes, ~380 production lines' sbody z '- .github/x.py' '' '' ''
srun
check "380 lines owning a risk path stays under the risk ceiling (must remain allowed)" lacks "unit-above-ceiling"
repo; put src/old.py x; put .github/agent-migrations $'db/migrate/ width=3 suffix=.sql'; commit; rm -rf "$SES"
SIZEL='Expected size: ~60 implement minutes, ~500 production lines' sbody z '- db/migrate/001_a.sql' '' '- db/migrate/001_a.sql' ''
manifest 'z standalone - z.md'; srun
check "a migration directory is a risk path too" has "z: warning unit-above-ceiling: .*risk"
repo; put src/old.py x; put .skeleton/project.json '{"version": 3, "delivery": {"max_production_lines": 700}}'; commit; rm -rf "$SES"
szrun 'Expected size: ~60 implement minutes, ~800 production lines'
check "a project setting 700 lines flags an 800-line unit" has "z: warning unit-above-ceiling: "
szrun 'Expected size: ~60 implement minutes, ~650 production lines'
check "…and passes a 650-line unit (must remain allowed)" lacks "unit-above-ceiling"
repo; put src/old.py x; put .skeleton/project.json '{"version": 3, "delivery": {"max_production_lines": 5}}'; commit; rm -rf "$SES"
szrun 'Expected size: ~60 implement minutes, ~800 production lines'
check "an invalid delivery block is one warning naming it" eq "$(grep -c 'warning delivery-limits-invalid' <<<"$OUT" | tr -d ' ')" 1
check "…and the default ceilings apply (800 lines passes, no refusal)" eq "$RC" 0
check "…naming the file at the commit and the rule, not a temp path, uncut" has "warning delivery-limits-invalid: .skeleton/project.json at [A-Za-z0-9]*: delivery.max_production_lines: 5 is outside 50..2000; the default"
check "…and no temp directory leaks into it" lacks "/var/folders\|/tmp/"
repo; put src/old.py x; put .skeleton/project.json $'{"version": 3,\n "delivery": {"max_production_lines": 700,}}'; commit; rm -rf "$SES"
szrun 'Expected size: ~60 implement minutes, ~800 production lines'
check "a project.json that does not parse keeps the line number pointer, under the file's name at the commit" has "warning delivery-limits-invalid: .skeleton/project.json at [A-Za-z0-9]*:2: invalid JSON"
check "…and still no refusal (must remain allowed)" eq "$RC" 0
repo; put src/old.py x; put .skeleton/project.json '{"version": 3}'; commit; rm -rf "$SES"
szrun 'Expected size: ~60 implement minutes, ~800 production lines'
check "a project without a delivery block uses the defaults (must remain allowed)" lacks "warning \(unit\|step\|delivery\)"
repo; put src/old.py x; commit; rm -rf "$SES"
ebody e 'Expected minimum reviewer tier: Opus — x'; SIZEL='Expected size: ~60 implement minutes, ~1500 production lines' ebody e
sbody l1 '- src/old.py' '' '' ''
manifest 'e epic - e.md' 'l1 lot e l1.md'; srun
check "an epic's size line is the unit total: 1500 lines flags the epic" has "e: warning unit-above-ceiling: "
SIZEL='Expected size: ~200 implement minutes, ~1500 production lines' ebody e
srun
check "…and its total minutes are no step: no step-above-ceiling on the epic (must remain allowed)" lacks "e: warning step-above-ceiling"
SIZEL='' sbody l1 '- src/old.py' '' '' ''; srun
check "a lot with no size line is size-missing too" has "l1: size-missing: "

echo "spec-audit --session: the filed graph, after the issues exist"
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/old.py' '- src/shared.py' '' '- #11'
manifest '#11 standalone - seam.md' '#12 standalone - user.md'; srun --filed
check "the filed manifest, every id a number, passes" eq "$RC" 0
manifest '#11 standalone - seam.md' 'user standalone - user.md'; srun --filed
check "an issue still unnumbered after filing is session-partial" has "user: session-partial: "
sbody user '- src/old.py' '- src/shared.py' '' '- LOT-seam'
manifest '#11 standalone - seam.md' '#12 standalone - user.md'; srun --filed
check "a placeholder that survives the filing is session-partial" has "#12: session-partial: .*LOT-seam"
manifest '#11 standalone - seam.md' 'user standalone - user.md'; srun
check "a draft manifest with a filed issue in it is session-partial too" has "#11: session-partial: "

echo "spec-audit --session: what review of the first build found"
repo; put src/old.py x; put src/feat/a.py x; commit; rm -rf "$SES"
ebody e
sbody l1 '- src/l1.py' '' '- src/l1.py' ''
sbody l2 '- src/old.py' '- src/l1.py' '' '- LOT-e'
manifest 'e epic - e.md' 'l1 lot e l1.md' 'l2 lot e l2.md'; srun
check "a lot blocked by its own epic is refused: the order between siblings is lost" has "l2: blocked-by-not-seam: .*own epic"
sbody l2 '- src/old.py' '- src/l1.py' '' '- LOT-l1'; srun
check "…the same lot blocked by the sibling that creates what it reads passes (must remain allowed)" eq "$RC" 0
ebody e2; sbody m '- src/old.py' '- src/l1.py' '' '- LOT-e'
manifest 'e epic - e.md' 'l1 lot e l1.md' 'l2 lot e l2.md' 'e2 epic - e2.md' 'm lot e2 m.md'; srun
check "a lot of another epic blocked by the epic that ships what it reads passes" eq "$RC" 0
manifest 'e epic - e.md'; srun
check "an epic that no lot names is a usage error, not a quiet pass" eq "$RC" 2
check "…naming it" has "no lot"
manifest 'e epic - e.md' 'l1 lot e l1.md'; srun
check "an epic with a lot passes the manifest check" eq "$RC" 0
rm -rf "$SES"; ebody e
sbody h1 '- src/feat/' '' '- src/feat/new.py' ''
sbody h2 '- src/feat/a.py' '' '' ''
sbody h3 '- src/feat/a.py' '' '' ''
manifest 'h1 standalone - h1.md' 'h2 standalone - h2.md' 'h3 standalone - h3.md'; srun
check "a directory an issue owns counts toward a hot file even when the issue creates a file in it" has "src/feat/a.py: h1, h2, h3"
check "…and warns at three owners" has "warning hot-file: .*3 issues"
rm -rf "$SES"; ebody e
sbody s '- src/shared.py' '' '- src/shared.py' ''
sbody m '- src/old.py' '- src/shared.py' '' '- LOT-s'
printf '## Plan\n\n%s\n%s\n\n## Tasks\n\n### Blocked by\n- LOT-s\n' "$OPUS" "$SIZE" > "$SES/e.md"
manifest 's standalone - s.md' 'e epic - e.md' 'm lot e m.md'; srun
check "an epic blocked by the issue its lots read from passes: the edge is a seam" eq "$RC" 0
check "…and the seam ships first" has "session order: s, e"
rm -rf "$SES"
printf '## Questions\n1. Which rate? — the owner\n' > /dev/null
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/old.py' '- src/shared.py' '' '- LOT-seam'
mkdir -p "$SES"; printf '## Questions\n1. Which rate? — the owner\n' > "$SES/dec.md"
manifest 'seam standalone - seam.md' 'dec decision - dec.md' 'user standalone - user.md'; srun
check "a decision issue is not a delivery unit: the order leaves it out" has "session order: seam, user$"
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/old.py' '- src/shared.py' '' '- #11'
printf '\nSee LOT-seam for the seam.\n' >> "$SES/user.md"
manifest '#11 standalone - seam.md' '#12 standalone - user.md'; srun --filed
check "a placeholder left in the prose of a filed body is session-partial" has "#12: session-partial: .*LOT-seam"
sbody user '- src/old.py' '- src/shared.py' '' '- #11'; srun --filed
check "…and the same body without it passes (must remain allowed)" eq "$RC" 0

echo "spec-audit --session: a decision is no producer and no edge, an epic body creates nothing"
rm -rf "$SES"
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/old.py' '- src/dec.py' '' '- LOT-dec'
mkdir -p "$SES"; printf '## Questions\n1. Which rate? — the owner\n\n### Creates\n- src/dec.py\n' > "$SES/dec.md"
manifest 'seam standalone - seam.md' 'dec decision - dec.md' 'user standalone - user.md'; srun
check "an edge to a decision that lists a Creates is refused" has "user: blocked-by-not-seam: .*decision"
check "…with exit 1, never an uncaught exception" eq "$RC" 1
sbody user '- src/old.py' '- src/shared.py' '' '- LOT-seam'; srun
check "the same session without that edge passes (must remain allowed)" eq "$RC" 0
rm -rf "$SES"
sbody lx '- src/old.py' '- src/ghost.py' '' ''
mkdir -p "$SES"; printf '## Plan\n\n%s\n\n### Creates\n- src/ghost.py\n\n## Tasks\n' "$OPUS" > "$SES/ex.md"
manifest 'ex epic - ex.md' 'lx lot ex lx.md'; srun
check "an epic body's own Creates is no producer: the Reads of it stays unresolved" has "lx: reads-missing"

echo "spec-audit --session: the manifest"
manifest 'a widget - a.md'; srun
check "an unknown kind is a usage error" eq "$RC" 2
manifest 'a lot nope a.md'; srun
check "a lot naming no epic row is a usage error" eq "$RC" 2
manifest 'a standalone - a.md' 'a standalone - a.md'; srun
check "an id twice is a usage error" eq "$RC" 2
OUT=$(cd "$REPO" && "$AUDIT" --session "$SES/m.txt" "$BODIES/a.md" 2>&1); RC=$?
check "--session with body files beside it is a usage error" eq "$RC" 2

echo "spec-audit --session: the manifest's body file column"
sbody a '- src/old.py' '' '' ''; sbody b '- src/old.py' '' '' ''
manifest 'a standalone - b.md'; srun
check "a slug id whose body file is another issue's file is a usage error" eq "$RC" 2
check "…naming the expected file" has "body file of .a. is .a.md"
manifest 'a standalone - ./a.md'; srun
check "a slug id whose body file is not exactly <id>.md is a usage error" eq "$RC" 2
manifest 'a standalone - a.md'; srun
check "a slug id with its own <id>.md passes (must remain allowed)" eq "$RC" 0
mkdir -p "$SES/sub" "$TMP/out"; cp "$SES/a.md" "$TMP/out/a.md"; cp "$SES/a.md" "$SES/sub/a.md"
manifest '#11 standalone - ../out/a.md'; srun --filed
check "a body path with .. leaving the manifest directory is a usage error" eq "$RC" 2
check "…naming the confinement" has "outside the manifest's directory"
manifest "#11 standalone - $TMP/out/a.md"; srun --filed
check "an absolute body path is a usage error" eq "$RC" 2
manifest '#11 standalone - sub/a.md'; srun --filed
check "a body in a subdirectory of the manifest's is outside the directory too" eq "$RC" 2
manifest '#11 standalone - a.md'; srun --filed
check "a filed id with a body file beside the manifest passes (must remain allowed)" eq "$RC" 0

echo "spec-audit --session: Owns of a file a declared blocker creates"
repo; put src/old.py x; commit; rm -rf "$SES"
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/shared.py' '- src/shared.py' '' '- LOT-seam'
manifest 'seam standalone - seam.md' 'user standalone - user.md'; srun
check "owning a file a declared blocker creates passes" eq "$RC" 0
sbody user '- src/shared.py' '- src/shared.py' '' ''; srun
check "owning the same file with no declared blocker is owns-missing-creates" has "user: owns-missing-creates: "
sbody other '- src/other.py' '' '- src/other.py' ''
sbody user '- src/other.py' '- src/shared.py' '' '- LOT-seam'
manifest 'seam standalone - seam.md' 'other standalone - other.md' 'user standalone - user.md'; srun
check "owning a file only an undeclared issue creates stays owns-missing-creates" has "user: owns-missing-creates: .*src/other.py"
sbody user '- src/new.py' '- src/shared.py' '' '- LOT-seam'; srun
check "owning a file nobody creates stays owns-missing-creates" has "user: owns-missing-creates: .*src/new.py"

echo "spec-audit --session: Owns of a blocker's file needs a Read, filed blocker, shared body file"
repo; put src/old.py x; commit; rm -rf "$SES"
sbody seam '- src/shared.py' '' '- src/shared.py' ''
sbody user '- src/shared.py' '- src/shared.py' '' '- LOT-seam'
manifest 'seam standalone - seam.md' 'user standalone - user.md'; srun
check "a dependent that owns and reads the blocker's file passes" eq "$RC" 0
sbody user '- src/shared.py' '' '' '- LOT-seam'; srun
check "an Owns-only dependent of a declared blocker is blocked-by-not-seam" has "user: blocked-by-not-seam: "
sbody user '- src/old.py' '' '' '- LOT-seam'; srun
check "a blocker whose Creates the body neither reads nor owns is blocked-by-not-seam" has "user: blocked-by-not-seam: "
sbody user '- src/shared.py' '- src/shared.py' '' ''; srun
check "owning and reading it without the declared blocker is refused" has "user: reads-needs-blocked-by: "
sbody user '- src/shared.py' '' '' ''; srun
check "owning it with no Reads and no blocker stays owns-missing-creates" has "user: owns-missing-creates: "
sbody user '- src/shared.py' '- src/shared.py' '' '- #11'
manifest '#11 standalone - seam.md' '#12 standalone - user.md'; srun --filed
check "a filed #n blocker's Creates is accepted for Owns with a Read" eq "$RC" 0
sbody user '- src/shared.py' '- src/shared.py' '' ''; srun --filed
check "…and refused without the #n blocker (must remain refused)" has "#12: owns-missing-creates: "
sbody user '- src/old.py' '' '' ''
manifest '#11 standalone - seam.md' '#12 standalone - user.md'; srun --filed
check "two filed rows with distinct body files pass (must remain allowed)" eq "$RC" 0
manifest '#11 standalone - seam.md' '#12 standalone - seam.md'; srun --filed
check "two filed rows naming one body file are a usage error" eq "$RC" 2
check "…naming both ids" has "#11. and .#12. share the body file"
manifest '#11 standalone - seam.md' '#12 standalone - ./seam.md'; srun --filed
check "…a ./ spelling of it too" has "share the body file"
ln -sf seam.md "$SES/link.md"
manifest '#11 standalone - seam.md' '#12 standalone - link.md'; srun --filed
check "a body symlinked to a sibling counts as the same file" has "share the body file"
ln -f "$SES/seam.md" "$SES/hard.md"
manifest '#11 standalone - seam.md' '#12 standalone - hard.md'; srun --filed
check "a hard link to a sibling counts as the same file" has "share the body file"
if [ -e "$SES/SEAM.MD" ] && [ "$(stat -f %i "$SES/seam.md" 2>/dev/null || stat -c %i "$SES/seam.md")" = "$(stat -f %i "$SES/SEAM.MD" 2>/dev/null || stat -c %i "$SES/SEAM.MD")" ]; then
    manifest '#11 standalone - seam.md' '#12 standalone - SEAM.MD'; srun --filed
    check "a case variant of the same file counts as the same file" has "share the body file"
else
    echo "  skip a case variant of the same file: this filesystem is case-sensitive"
fi
mkdir -p "$TMP/elsewhere"; cp "$SES/user.md" "$TMP/elsewhere/ext.md"; ln -sf "$TMP/elsewhere/ext.md" "$SES/ext.md"
manifest 'ext standalone - ext.md'; srun
check "a draft slug id whose <id>.md is a symlink out of the directory is refused" eq "$RC" 2
check "…naming the confinement" has "outside the manifest's directory"

echo "spec-audit: a needs seam, a symbol another issue adds to a file that exists"
# nbody <id> <owns> <reads> <creates> <blocked by> <seams>: a session body with a Seams section, in $SES/<id>.md.
nbody() {
    mkdir -p "$SES"
    printf '## Brief\n\n%s\n%s\n\n### Owns\n%s\n\n### Reads\n%s\n\n### Creates\n%s\n\n### Seams\n%s\n\n### Blocked by\n%s\n' \
        "$SONNET" "${SIZEL-$SIZE}" "$2" "$3" "$4" "$6" "${5:-- none}" > "$SES/$1.md"
}
# the set of refusal codes on stderr, one line, sorted: asserted by equality so a second code beside it fails
codes() { grep -o '^spec-audit: [^:]*: [a-z-]*: ' <<<"$OUT" | sed 's/.*: \([a-z-]*\): $/\1/' | sort -u | tr '\n' ' '; }
NEED='- needs: `put` in `src/store.py` from LOT-prod'
repo; put src/old.py x; put src/other.py x; put src/a.py x; put src/b.py x; put src/store.py 'def get(): pass'; commit; rm -rf "$SES"
nbody prod '- src/store.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "$NEED"
manifest 'user standalone - user.md' 'prod standalone - prod.md'; srun
check "a session where the dependant needs a symbol the producer adds to an existing file is accepted" eq "$RC" 0
check "…the order is computed, the producer first although the manifest lists the dependant first" has "session order: prod, user"
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' ''; srun
check "(preservation) the same session without the needs line stays refused" eq "$(codes)" "blocked-by-not-seam "
nbody user '- src/old.py' '- src/store.py' '' '' "$NEED"; srun
check "a needs line with Blocked by none is needs-without-blocked-by, alone" eq "$(codes)" "needs-without-blocked-by "
check "…and exit 1" eq "$RC" 1
nbody user '- src/store.py' '' '' '- LOT-prod' "$NEED"; srun
check "a needs path listed only under Owns is seam-not-listed, alone" eq "$(codes)" "seam-not-listed "
check "…the message names Reads" has "seam-not-listed: .*Reads"
nbody user '- src/old.py' '- src/' '' '- LOT-prod' '- needs: `put` in `src/` from LOT-prod'; srun
check "a needs path naming a directory is seam-directory, alone" eq "$(codes)" "seam-directory "
nbody user '- src/old.py' '' '' '- LOT-prod' '- needs: `put` in `../etc/passwd` from LOT-prod'; srun
check "a needs path with .. is seam-path-unsafe, alone" eq "$(codes)" "seam-path-unsafe "
nbody user '- src/old.py' '- src/store.py' '' '- LOT-ghost' '- needs: `put` in `src/store.py` from LOT-ghost'; srun
check "a placeholder naming no row, also under Blocked by, is session-dangling-ref and nothing else" eq "$(codes)" "session-dangling-ref "
check "…with exit 1, no traceback" eq "$RC" 1
nbody user '- src/old.py' '- src/store.py' '' '' '- needs: `put` in `src/store.py` from LOT-ghost'; srun
check "a placeholder naming no row, not under Blocked by, is needs-without-blocked-by and nothing else" eq "$(codes)" "needs-without-blocked-by "
nbody user '- src/store.py' '- src/store.py' '' '- LOT-prod' "$NEED"; srun
check "the dependant that also owns and reads the path is accepted when needs line and Blocked by agree" eq "$RC" 0
for bad in LOT-prod_bad LOT-prodUpper lot-prod LOT-prod, 'LOT-prod)' LOT-prod.; do
    nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "- needs: \`put\` in \`src/store.py\` from $bad"; srun
    check "the target $bad is no complete token: seam-malformed, and its Blocked-by entry stays unproven" \
        eq "$(codes)" "blocked-by-not-seam seam-malformed "
    run --standalone "$SES/user.md"
    check "…and exactly seam-malformed in standalone mode" eq "$(codes)" "seam-malformed "
done
nbody user '- src/old.py' '- src/store.py' '' '- LOT-user' '- needs: `put` in `src/store.py` from LOT-user'; srun
check "a needs from the body itself keeps blocked-by-not-seam, alone" eq "$(codes)" "blocked-by-not-seam "
mkdir -p "$SES"; printf '## Questions\n1. Which store? — the owner\n' > "$SES/dec.md"
nbody user '- src/old.py' '- src/store.py' '' '- LOT-dec' '- needs: `put` in `src/store.py` from LOT-dec'
manifest 'dec decision - dec.md' 'user standalone - user.md'; srun
check "a needs from a decision row keeps blocked-by-not-seam, alone" eq "$(codes)" "blocked-by-not-seam "
ebody e; nbody lp '- src/old.py' '- src/store.py' '' '- LOT-e' '- needs: `put` in `src/store.py` from LOT-e'
manifest 'e epic - e.md' 'lp lot e lp.md'; srun
check "a needs from a lot's own epic keeps blocked-by-not-seam, alone" eq "$(codes)" "blocked-by-not-seam "
nbody prod '- src/other.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "$NEED"
manifest 'user standalone - user.md' 'prod standalone - prod.md'; srun
check "a blocker owning another file is needs-from-unknown, alone" eq "$(codes)" "needs-from-unknown "
ebody e; nbody lp '- src/store.py' '' '' '' ''; nbody user '- src/old.py' '- src/store.py' '' '- LOT-e' '- needs: `put` in `src/store.py` from LOT-e'
manifest 'user standalone - user.md' 'e epic - e.md' 'lp lot e lp.md'; srun
check "a standalone needing a symbol from an epic whose lot owns the path is accepted" eq "$RC" 0
check "…the epic ships first" has "session order: e, user"
nbody a '- src/a.py' '- src/b.py' '' '- LOT-b' '- needs: `x` in `src/b.py` from LOT-b'
nbody b '- src/b.py' '- src/a.py' '' '- LOT-a' '- needs: `y` in `src/a.py` from LOT-a'
manifest 'a standalone - a.md' 'b standalone - b.md'; srun
check "two issues each needing the other's symbol are blocked-by-cycle, alone" eq "$(codes)" "blocked-by-cycle "
check "…and no session order is printed" lacks "session order"
NEWSTORE=$'- src/new.py\n- src/store.py'
nbody prod "$NEWSTORE" '' '- src/new.py' '' ''
nbody user $'- src/old.py\n- src/store.py' '- src/new.py' '' '- LOT-prod' "$NEED"
manifest 'user standalone - user.md' 'prod standalone - prod.md'; srun
check "a needs path not under Reads is seam-not-listed, and the real Creates edge to the same target is kept: no reads-needs-blocked-by" eq "$(codes)" "seam-not-listed "
check "…and the producer ships first" has "session order: prod, user"
nbody user '- src/old.py' $'- src/new.py\n- src/store.py' '' '- LOT-prod' "$NEED"; srun
check "a valid needs line and a Creates read to one target are accepted (must remain allowed)" eq "$RC" 0
check "…the producer first (must remain allowed)" has "session order: prod, user"
nbody user '- src/old.py' $'- src/new.py\n- src/store.py' '' '- LOT-prod' "$NEED"$'\n- needs: `put` in `src/other.py` from LOT-prod'; srun
check "one valid and one failing needs line to one target: only the failing line is refused, the edge is kept" eq "$(codes)" "seam-not-listed "
check "…the producer first" has "session order: prod, user"
nbody user '- src/old.py' '- src/store.py' '' '- LOT-user' '- needs: `put` in `src/other.py` from LOT-user'
manifest 'user standalone - user.md'; srun
check "a failing needs line from the body itself keeps the self-block refusal beside it" eq "$(codes)" "blocked-by-not-seam seam-not-listed "
nbody prod '- src/other.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "$NEED"$'\n- needs: `get` in `src/store.py` from LOT-prod'
manifest 'user standalone - user.md' 'prod standalone - prod.md'; srun
check "two needs lines to a producer that owns another file are two needs-from-unknown lines" eq "$(grep -c 'needs-from-unknown' <<<"$OUT")" 2
check "…each message names its own symbol" eq "$(grep 'needs-from-unknown' <<<"$OUT" | grep -c '`put`\|`get`')" 2
check "…and the two messages differ" eq "$(grep 'needs-from-unknown' <<<"$OUT" | sort -u | wc -l | tr -d ' ')" 2
nbody prod '- src/store.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' '- exists: `put` in `src/store.py`'
manifest 'user standalone - user.md' 'prod standalone - prod.md'
run --standalone "$SES/user.md"
check "an exists line on a symbol only the blocker adds is seam-symbol-missing, alone" eq "$(codes)" "seam-symbol-missing "
check "…the message points at a needs seam" has "needs:"
SIZEL='Expected size: ~15 implement minutes, ~100 production lines' nbody prod '- src/store.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "$NEED"; srun
check "a 15-minute blocker another issue reaches only through a needs line has no unit-below-floor" lacks "unit-below-floor"
check "…and the session is accepted" eq "$RC" 0
nbody user '- src/old.py' '' '' '' ''; srun
check "(preservation) the same 15-minute issue that nobody waits on is below the floor" has "prod: warning unit-below-floor"
nbody prod '- src/store.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "$NEED"$'\n- The API needs: auth; the UI needs: data'; srun
check "prose holding two needs: words beside a valid needs line is accepted in a session" eq "$RC" 0
check "…the producer first" has "session order: prod, user"
nbody user '- src/old.py' '' '' '- LOT-prod' "$NEED; needs: \`get\` in \`src/store.py\` from LOT-prod"; srun
check "(preservation) a needs line holding a second needs claim, with no other proof of the edge, is seam-multiple and its Blocked-by entry is blocked-by-not-seam" eq "$(codes)" "blocked-by-not-seam seam-multiple "
nbody prod '- src/store.py' '' '' '' ''

echo "spec-audit: a serves seam, a wire contract that is no edge"
SERVES='- serves: `status` from LOT-prod — a JSON field; sample `{"status":"ok"}`'
nbody user '- src/old.py' '' '' '' "$SERVES"
manifest 'user standalone - user.md' 'prod standalone - prod.md'; srun
check "a consumer with a serves line, no Reads and Blocked by none is accepted" eq "$RC" 0
check "…the manifest order is kept, so no edge was inferred" has "session order: user, prod"
nbody user '- src/old.py' '' '' '' '- serves: `status` from #11 — a JSON field; sample `{"status":"ok"}`'
manifest '#12 standalone - user.md' '#11 standalone - prod.md'; srun --filed
check "the same under --filed with issue numbers is accepted" eq "$RC" 0
nbody user '- src/old.py' '' '' '' "$SERVES"; run --standalone "$SES/user.md"
check "the same serves line is accepted under --standalone" eq "$RC" 0
nbody prod $'- src/store.py\n- src/status.json' '' '- src/status.json' '' ''
nbody user '- src/old.py' '- src/status.json' '' '' "$SERVES"
manifest 'user standalone - user.md' 'prod standalone - prod.md'; srun
check "(must remain refused) a serves line does not excuse reading a file the producer creates: reads-needs-blocked-by, alone" eq "$(codes)" "reads-needs-blocked-by "
nbody prod '- src/store.py' '' '' '' ''

echo "spec-audit: needs line spellings, in standalone mode"
sn() { nbody user '- src/old.py' '- src/store.py' '' '- LOT-prod' "$1"; run --standalone "$SES/user.md"; }
sn "$NEED"
check "a plain needs line passes in standalone mode, as spec-check calls it (must remain allowed)" eq "$RC" 0
sn '- needs: put in src/store.py from LOT-prod'
check "a needs line without backticks is seam-malformed, alone" eq "$(codes)" "seam-malformed "
sn '- **needs:** `put` in `src/store.py` from LOT-prod'
check "a bold needs tag is seam-malformed, alone" eq "$(codes)" "seam-malformed "
sn '- Needs: `put` in `src/store.py` from LOT-prod'
check "a capitalised Needs: tag is read like exists: (must remain allowed)" eq "$RC" 0
sn "$NEED; needs: \`get\` in \`src/store.py\` from LOT-prod"
check "two needs claims on one line are seam-multiple, alone" eq "$(codes)" "seam-multiple "
sn '- exists: `get` in `src/store.py`; needs: `put` in `src/store.py` from LOT-prod'
check "an exists claim beside a needs claim is seam-multiple, alone" eq "$(codes)" "seam-multiple "
sn '- the reader needs: a store'
check "(preservation) needs: inside a sentence on an untagged seam line is not read" eq "$RC" 0
sn '- exists: `get` in `src/store.py` — the reader needs: a store'
check "the same words after an exists: tag on one line are seam-multiple, as exists: in prose already is" eq "$(codes)" "seam-multiple "
sn '- The API needs: auth; the UI needs: data'
check "(reproduction) two needs: words in untagged prose are not counted: accepted" eq "$RC" 0
sn '- it needs: x; it exists: y'
check "a needs: word beside one exists: word in untagged prose is accepted" eq "$RC" 0
sn '- A exists: x; B exists: y'
check "(preservation) two exists: words in untagged prose stay seam-multiple, alone" eq "$(codes)" "seam-multiple "
sn '- Seam: exists: `a` in `src/store.py`; exists: `b` in `src/store.py`'
check "(preservation) two exists: claims behind a leading word stay seam-multiple, alone" eq "$(codes)" "seam-multiple "
sn '- **needs:** `put` in `src/store.py` from LOT-prod; the UI needs: data'
check "an emphasised needs tag is read on the plain line: a second needs: word is seam-multiple, alone" eq "$(codes)" "seam-multiple "
sn '1. exists: `get` in `src/store.py`; the API needs: auth'
check "a numbered marker before the exists tag: a needs: word after it is seam-multiple, alone" eq "$(codes)" "seam-multiple "
sn '- needs: `put` in `src/store.py` from LOT-prod — the store gains it'
check "a note after the target, behind whitespace, is allowed (must remain allowed)" eq "$RC" 0
sn '- needs: `put` in `src/store.py` from LOT-prod, then more'
check "a target followed by a comma is no complete token: seam-malformed" eq "$(codes)" "seam-malformed "
nbody user '- src/old.py' '- src/store.py' '' '- #13' '- needs: `put` in `src/store.py` from #12'; run --standalone "$SES/user.md"
check "a #n target absent from Blocked by is needs-without-blocked-by, alone" eq "$(codes)" "needs-without-blocked-by "
nbody user '- src/old.py' '- src/store.py' '' '- #12' '- needs: `put` in `src/store.py` from #12'; run --standalone "$SES/user.md"
check "…and the same number under Blocked by passes (must remain allowed)" eq "$RC" 0
for num in '#011' '#0'; do
    nbody user '- src/old.py' '- src/store.py' '' '- #11' "- needs: \`put\` in \`src/store.py\` from $num"; run --standalone "$SES/user.md"
    check "a zero-padded or zero target $num is seam-malformed, alone" eq "$(codes)" "seam-malformed "
done

echo "spec-audit --session --filed: a needs seam after the issues exist"
nbody prod "$NEWSTORE" '' '- src/new.py' '' ''
nbody user '- src/old.py' $'- src/new.py\n- src/store.py' '' '- #11' '- needs: `put` in `src/store.py` from #11'
manifest '#11 standalone - prod.md' '#12 standalone - user.md'; srun --filed
check "a filed manifest, needs from #11 and blocked by #11, is accepted" eq "$RC" 0
nbody prod '- src/store.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' '- #11' "$NEED"; srun --filed
check "Blocked by rewritten to #11 while the needs line still says LOT-prod is session-partial only" eq "$(codes)" "session-partial "
nbody other '- src/other.py' '' '' '' ''
nbody user '- src/old.py' '- src/store.py' '' $'- #11\n- #13' "$NEED"
manifest '#11 standalone - prod.md' '#12 standalone - user.md' '#13 standalone - other.md'; srun --filed
check "…while an unrelated #13 that does not own the path stays refused" eq "$(codes)" "blocked-by-not-seam session-partial "
manifest '#11 standalone - prod.md' '#12 standalone - user.md'
nbody prod "$NEWSTORE" '' '- src/new.py' '' ''
nbody user '- src/old.py' $'- src/new.py\n- src/store.py' '' '- #11' "$NEED"; srun --filed
check "the same with a Creates read of #11 is session-partial only, the real edge kept (must remain allowed)" eq "$(codes)" "session-partial "
mkdir -p "$SES"; printf '## Questions\n1. Which store? — the owner\n' > "$SES/dec.md"
nbody user '- src/old.py' $'- src/new.py\n- src/store.py' '' $'- #11\n- #13' "$NEED"
manifest '#11 standalone - prod.md' '#12 standalone - user.md' '#13 decision - dec.md'; srun --filed
check "…and an unrelated refusal of the row, a decision under Blocked by, is still reported" eq "$(codes)" "blocked-by-not-seam session-partial "

echo "spec-audit: the maestro module selection at the commit"
CATALOGUE=$HERE/../../.skeleton/catalogue.json
MAESTRO_REV=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["modules"]["maestro"]["rev"])' "$CATALOGUE")
select_maestro() {  # <on|off|norev>: commit's project.json naming maestro only, with the catalogue
    case $1 in
        on) put .skeleton/project.json "{\"version\": 3, \"features\": {\"maestro\": {\"on\": true, \"rev\": $MAESTRO_REV}}}" ;;
        off) put .skeleton/project.json "{\"version\": 3, \"features\": {\"maestro\": {\"on\": false, \"rev\": $MAESTRO_REV}}}" ;;
        norev) put .skeleton/project.json '{"version": 3, "features": {"maestro": {"on": false}}}' ;;
    esac
    mkdir -p "$REPO/.skeleton"; cp "$CATALOGUE" "$REPO/.skeleton/catalogue.json"
}
nomaestroyml() { rm -f "$REPO/.maestro.yml"; }
body a '- src/a.py' '' '' ''

repo; put src/a.py x; nomaestroyml; select_maestro off; commit
run --standalone "$BODIES/a.md"
check "maestro off, no .maestro.yml committed: a lot body passes" eq "$RC" 0
check "  ...with no config-invalid" lacks config-invalid

repo; put src/a.py x; nomaestroyml; select_maestro on; commit
run --standalone "$BODIES/a.md"
check "maestro on, no .maestro.yml committed: passes with the admission line (held by Maestro)" eq "$RC" 0
check "  ...naming that Maestro decides at admission" has "spec-audit: no .maestro.yml at the audited commit; Maestro decides eligibility at admission"

repo; put src/a.py x; nomaestroyml; select_maestro on; commit; select_maestro off
run --ref HEAD --standalone "$BODIES/a.md"
check "commit scoping: on committed, working tree edited to off: the commit still reads on (admission line)" has "Maestro decides eligibility at admission"
repo; put src/a.py x; nomaestroyml; select_maestro off; commit; select_maestro on
run --ref HEAD --standalone "$BODIES/a.md"
check "commit scoping: off committed, working tree edited to on: still allowed (must remain allowed)" eq "$RC" 0

repo; put src/routes.py x; put .maestro.yml $'epic:\n  integrator_paths: [src/routes.py]'; select_maestro off; commit
body a '- src/routes.py' '' '' ''
run "$BODIES/a.md"
check "maestro off, a dormant .maestro.yml listing src/routes.py: a lot owning it passes" eq "$RC" 0
check "  ...with no owns-registry" lacks owns-registry
select_maestro on; commit
run "$BODIES/a.md"
check "  ...its maestro-on twin is refused (must remain refused)" has owns-registry

repo; put src/a.py x; put .github/agent-migrations "not a valid config ::"; select_maestro off; commit
body a '- src/a.py' '' '' ''
run --standalone "$BODIES/a.md"
check "maestro off, a malformed .github/agent-migrations: exit 0, no config-invalid" eq "$RC" 0
select_maestro on; commit
run --standalone "$BODIES/a.md"
check "  ...maestro on, the same file is config-invalid (must remain refused)" eq "$RC" 2

repo; put src/a.py x; select_maestro norev; commit
run --standalone "$BODIES/a.md"
check "a maestro entry without rev: exit 2" eq "$RC" 2
check "  ...features-unreadable, naming the file at the commit" has "spec-audit: features-unreadable: .*\.skeleton/project.json at"

echo "spec-audit: no .maestro.yml at the commit (Maestro holds the configuration)"
FAKEBIN=$TMP/fakebin; mkdir -p "$FAKEBIN"; REAL_GIT=$(command -v git)
printf '#!/bin/bash\ncase "$*" in *"$FAKE_GIT_FAIL"*) echo "fake git failure" >&2; exit 128;; esac\nexec "%s" "$@"\n' "$REAL_GIT" > "$FAKEBIN/git"
chmod +x "$FAKEBIN/git"
faulty() { OUT=$(cd "$REPO" && PATH="$FAKEBIN:$PATH" FAKE_GIT_FAIL=$1 "$AUDIT" --standalone "$BODIES/a.md" 2>&1); RC=$?; }
body a '- src/a.py' '' '' ''
repo; put src/a.py x; nomaestroyml; select_maestro on; commit
sbody t '- src/a.py' '' '' ''; manifest 't standalone - t.md'; srun
check "--session: no file, module on: exit 0" eq "$RC" 0
check "--session: the admission line, then the passing verdict" has "no refusal"
check "--session: no file, module on: the admission line, no config-invalid" has "Maestro decides eligibility at admission"
check "  ...and no config-invalid" lacks config-invalid
git -C "$REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m e
sbody prod '- src/a.py' '' '' ''; manifest '#9 standalone - prod.md'; srun --filed
check "--session --filed: exit 0" eq "$RC" 0
check "--session --filed: the passing verdict" has "no refusal"
check "--session --filed: the admission line too" has "Maestro decides eligibility at admission"

repo; put src/a.py x; put .github/agent-migrations $'db/migrations/  width=6  suffix=.up.sql'; put db/migrations/000001_init.up.sql x
nomaestroyml; select_maestro on; commit
body a '- db/migrations/0002_add_x.up.sql' '' '- db/migrations/0002_add_x.up.sql' ''
run --standalone "$BODIES/a.md"
check "module on, no file, a configured migration directory and a forbidden name: still refused" refused
check "  ...by the migration check" has "not a migration"
select_maestro off; commit
run --standalone "$BODIES/a.md"
check "  ...its module-off twin passes without it" eq "$RC" 0

repo; put src/routes.py x; put .maestro.yml $'epic:\n  integrator_paths: [src/routes.py]'; select_maestro on; commit
body a '- src/routes.py' '' '' ''
mkdir -p "$REPO/src"; OUT=$(cd "$REPO/src" && "$AUDIT" "$BODIES/a.md" 2>&1); RC=$?
check "present config, run from a subdirectory: the integrator path is still refused (never read as absent)" has owns-registry
check "  ...exit 1" eq "$RC" 1
OUT=$(cd "$REPO" && "$AUDIT" "$BODIES/a.md" 2>&1); RC=$?
check "present valid config, module on: the integrator check runs as today (must remain allowed to run)" has owns-registry

repo; put src/a.py x; select_maestro on; commit
body a '- src/a.py' '' '' ''
faulty "ls-tree --full-tree"
check "an ls-tree failure on a valid commit is config-invalid, never absent" eq "$RC" 2
check "  ...naming config-invalid" has "config-invalid"
faulty ":.maestro.yml"
check "a blob read failing after a successful listing is config-invalid, never absent" eq "$RC" 2
check "  ...naming config-invalid" has "config-invalid"

repo; put src/a.py x; nomaestroyml; ln -s ../x "$REPO/.maestro.yml"; select_maestro on; commit
run --standalone "$BODIES/a.md"
check ".maestro.yml a symlink: config-invalid, exit 2 (must remain refused)" eq "$RC" 2
repo; put src/a.py x; nomaestroyml; put .maestro.yml/inner "x"; select_maestro on; commit
run --standalone "$BODIES/a.md"
check ".maestro.yml a directory: config-invalid, exit 2 (must remain refused)" eq "$RC" 2
repo; put src/a.py x; put .maestro.yml 'epic: {'; select_maestro on; commit
run --standalone "$BODIES/a.md"
check ".maestro.yml malformed YAML: config-invalid, exit 2 (must remain refused)" eq "$RC" 2

echo "spec-audit --session: the tier line stays required under every selection"
tier_codes() { sbody t '- src/old.py' '' '' '' ''; manifest 't standalone - t.md'; srun; echo "$RC $(grep -o 'tier-[a-z]*' <<<"$OUT" | sort -u | tr '\n' ' ')"; }
SEL_OUT=
repo; put src/old.py x; commit; rm -rf "$SES"
SEL_OUT="$(tier_codes)"
check "no features block: tier-missing, exit 1" eq "$SEL_OUT" "1 tier-missing "
repo; put src/old.py x; put .skeleton/project.json "{\"version\": 3, \"features\": {\"maestro\": {\"on\": true, \"rev\": $MAESTRO_REV}}}"; cp "$CATALOGUE" "$REPO/.skeleton/catalogue.json"; commit; rm -rf "$SES"
check "a block naming only maestro on: the same refusals" eq "$(tier_codes)" "$SEL_OUT"
repo; put src/old.py x; nomaestroyml; select_maestro off; commit; rm -rf "$SES"
check "maestro off: the same refusals" eq "$(tier_codes)" "$SEL_OUT"

echo "spec-audit: the config checker is absent (maestro off ships neither it nor its schema)"
NOCHK=$TMP/nochk; rm -rf "$NOCHK"; mkdir -p "$NOCHK"; cp -R "$HERE/.." "$NOCHK/.github"
rm -f "$NOCHK/.github/scripts/maestro-config-check"
FULL_AUDIT=$AUDIT; AUDIT=$NOCHK/.github/scripts/spec-audit
body a '- src/a.py' '' '' ''
repo; put src/a.py x; commit
run --standalone "$BODIES/a.md"
check "integrator_paths: [] with the checker absent passes" eq "$RC" 0
repo; put src/a.py x; put .maestro.yml $'epic:\n  integrator_paths: [src/routes.py]'; commit
run --standalone "$BODIES/a.md"
check "a non-empty integrator_paths with the checker absent exits 2" eq "$RC" 2
check "...naming maestro-config-check, never passing silently" has "maestro-config-check"
check "...as config-invalid, the guard's own refusal, not the generic usage error" has "config-invalid"
check "...saying the checker is read from this checkout" has "is read from this checkout"
for cfg in $'epic:\n  enabled: true' $'epic:\n  integrator_paths:' $'epic:\n  integrator_paths: [1]'; do
    repo; put src/a.py x; put .maestro.yml "$cfg"; commit
    run --standalone "$BODIES/a.md"
    check "a missing key, null or malformed list still exits 2 with the checker absent ($(printf '%s' "$cfg" | tr '\n' ' '))" eq "$RC" 2
done
AUDIT=$FULL_AUDIT
repo; put src/a.py x; put .maestro.yml $'epic:\n  integrator_paths: [src/routes.py]'; commit
run --standalone "$BODIES/a.md"
check "with the checker present a non-empty list still loads and passes (must remain allowed)" eq "$RC" 0

echo "spec-audit: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
