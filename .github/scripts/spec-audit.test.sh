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
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
eq() { [ "$1" = "$2" ]; }
has() { printf '%s' "$OUT" | grep -q -- "$1"; }
lacks() { ! has "$1"; }

REPO=$TMP/repo; BODIES=$TMP/bodies
mkdir -p "$BODIES"
repo() {  # fresh repo at $REPO
    rm -rf "$REPO"; mkdir -p "$REPO"
    git -C "$REPO" init -q
    put .maestro.yml $'epic:\n  integrator_paths: []'
}
put() { mkdir -p "$(dirname "$REPO/$1")"; printf '%s\n' "$2" > "$REPO/$1"; }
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
git -C "$REPO" rm -q .maestro.yml; commit
body a '- src/routesx.py' '' '' ''
run "$BODIES/a.md"
check "no .maestro.yml at HEAD is a usage error" eq "$RC" 2
check "…naming the fix" has "integrator_paths"
put .maestro.yml "$MAESTRO"
run "$BODIES/a.md"
check "…and an untracked copy on disk does not stand in for it" eq "$RC" 2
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

echo "spec-audit: invocation"
repo; put src/a/b.py x; commit
body a '- src/a/b.py' '' '' ''
OUT=$(cd "$REPO/src/a" && "$AUDIT" ../../../bodies/a.md 2>&1); RC=$?
check "it runs from a subdirectory of the checkout, with a relative body path" eq "$RC" 0
OUT=$(cd "$REPO" && "$AUDIT" 2>&1); RC=$?
check "no argument is a usage error" eq "$RC" 2
OUT=$(cd "$REPO" && "$AUDIT" "$BODIES/none.md" 2>&1); RC=$?
check "an unreadable body is a usage error" eq "$RC" 2

echo "spec-audit: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
