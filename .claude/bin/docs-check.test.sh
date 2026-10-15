#!/usr/bin/env bash
# Self-check for .claude/bin/docs-check, on scratch trees: the script resolves
# its root from its own path, so a copy under <tmp>/.claude/bin/ checks the
# fixture docs beside it and nothing of this repository. Every check the script
# makes has a fixture here that must FAIL it — a check no input can fail checks
# nothing — and the apostrophe reading runs against a mutant of the script that
# undoes it, which must report the pointer dangling.
# Run: bash .claude/bin/docs-check.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/docs-check"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# tree <name> <script> <AGENTS.md text> <README.md text>: a scratch root
# holding the two docs and a copy of <script> as its docs-check.
tree() {
    mkdir -p "$TMP/$1/.claude/bin"
    cp "$2" "$TMP/$1/.claude/bin/docs-check"
    printf '%s\n' "$3" > "$TMP/$1/AGENTS.md"
    printf '%s\n' "$4" > "$TMP/$1/README.md"
}
passes() { bash "$TMP/$1/.claude/bin/docs-check"; }
# fails <name> <expected FAIL line fragment>: exits non-zero AND names the problem.
fails() {
    ! bash "$TMP/$1/.claude/bin/docs-check" > "$TMP/$1.out" 2>&1 \
        && grep -qF -- "$2" "$TMP/$1.out"
}

# The mutant: the apostrophe stripped from the pointer again, as it was.
MUTANT="$TMP/docs-check.stripped"
sed "s/tr -d '\`\*\"')/tr -d '\`*\"'\"'\")/" "$SCRIPT" > "$MUTANT"
check "the mutant differs from the script (the stripping line was found)" \
    bash -c "! cmp -s '$SCRIPT' '$MUTANT'"

HEADINGS=$'# Index\n\n## CI on the lane\'s pull request\n\n## Gate\n'

echo "docs-check § pointers:"
tree apostrophe "$SCRIPT" "$HEADINGS" $'See § CI on the lane\'s pull request for why.'
check "a pointer to a heading carrying an apostrophe resolves" passes apostrophe
tree apostrophemut "$MUTANT" "$HEADINGS" $'See § CI on the lane\'s pull request for why.'
check "…and the mutant stripping it from the pointer alone reports it dangling" \
    fails apostrophemut "dangling pointer: § CI on the lane"

tree quoted "$SCRIPT" "$HEADINGS" $'echo \'§ Gate\' in a recipe, and § Gate\'s own rules.'
check "a pointer closed by a single quote, and a possessive, still resolve" passes quoted

tree bold "$SCRIPT" "$HEADINGS" $'**§ Gate** is the one.'
check "a pointer ending a bold run still resolves" passes bold

tree dangling "$SCRIPT" "$HEADINGS" $'See § Nowhere at all.'
check "a pointer to no heading is still reported dangling" \
    fails dangling "dangling pointer: § Nowhere"

tree linkform "$SCRIPT" "$HEADINGS" $'See [§ Gate](#gate) and [§ CI on the lane\'s pull request](#ci).'
check "a pointer written as a markdown link to an existing heading resolves" passes linkform
tree linkdangling "$SCRIPT" "$HEADINGS" $'See [§ Nowhere](#nowhere) for why.'
check "a link-form pointer to a missing heading is still reported dangling" \
    fails linkdangling "dangling pointer: § Nowhere"

echo "docs-check referenced docs:"
tree docpath "$SCRIPT" "$HEADINGS" $'Detail in `docs/present.md`.'
mkdir -p "$TMP/docpath/docs" && printf '# Present\n' > "$TMP/docpath/docs/present.md"
check "a referenced docs/ page that exists passes" passes docpath
tree docmissing "$SCRIPT" "$HEADINGS" $'Detail in `docs/absent.md`.'
check "a referenced docs/ page that does not exist fails" \
    fails docmissing "referenced file does not exist: docs/absent.md"

echo "docs-check documented self-tests:"
tree script "$SCRIPT" "$HEADINGS" $'Run `bash .claude/bin/docs-check` to check.'
check "a documented script that exists passes" passes script
tree scriptmissing "$SCRIPT" "$HEADINGS" $'Run `bash .githooks/absent.test.sh` to check.'
check "a documented script that does not exist fails" \
    fails scriptmissing "documented script does not exist: .githooks/absent.test.sh"

echo "docs-check nested docs:"
tree nesteddangling "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/nesteddangling/docs/x" && printf 'See § Nowhere nested.\n' > "$TMP/nesteddangling/docs/x/y.md"
check "a dangling § pointer inside docs/x/y.md fails" \
    fails nesteddangling "dangling pointer: § Nowhere nested"
tree nestedheading "$SCRIPT" "$HEADINGS" $'See § Only in a nested doc.'
mkdir -p "$TMP/nestedheading/docs/x" && printf '## Only in a nested doc\n' > "$TMP/nestedheading/docs/x/y.md"
check "a § pointer resolving to a heading in docs/x/y.md passes" passes nestedheading

echo "docs-check directory references:"
tree dirpresent "$SCRIPT" "$HEADINGS" $'Entries in `docs/things/`.'
mkdir -p "$TMP/dirpresent/docs/things"
check "a backticked docs/ directory that exists passes" passes dirpresent
tree dirmissing "$SCRIPT" "$HEADINGS" $'Entries in `docs/things/`.'
check "a backticked docs/ directory that does not exist fails" \
    fails dirmissing "referenced directory does not exist: docs/things/"
tree dirisfile "$SCRIPT" "$HEADINGS" $'Entries in `docs/things/`.'
mkdir -p "$TMP/dirisfile/docs" && printf 'x\n' > "$TMP/dirisfile/docs/things"
check "a path that is a file, not a directory, fails" \
    fails dirisfile "referenced directory does not exist: docs/things/"
tree dirplaceholder "$SCRIPT" "$HEADINGS" $'Entries in `docs/<name>/`.'
check "a docs/<placeholder>/ directory reference is skipped" passes dirplaceholder

echo "docs-check a project's own decisions records:"
tree ownrecord "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/ownrecord/docs/decisions" && printf '# Notes\n\nNo pointers here.\n' > "$TMP/ownrecord/docs/decisions/notes.md"
check "an undated, arbitrarily named docs/decisions/notes.md passes" passes ownrecord

echo "docs-check AGENTS.md budget:"
# 140 000 is AGENTS_MAX in the script; fixtures straddle it by one byte.
fill() {  # <name> <total bytes>: pad the fixture AGENTS.md to exactly that size
    local have; have=$(wc -c < "$TMP/$1/AGENTS.md" | tr -d ' ')
    # Short lines: one 140 KB line makes the pointer scan crawl.
    python3 -c 'import sys; n=int(sys.argv[1]); sys.stdout.write(("x"*79+"\n")*(n//80)+"x"*(n%80))' \
        $(($2 - have)) >> "$TMP/$1/AGENTS.md"
}
tree underbudget "$SCRIPT" "$HEADINGS" 'short'
fill underbudget 140000
check "an AGENTS.md of exactly the budget passes" passes underbudget
tree overbudget "$SCRIPT" "$HEADINGS" 'short'
fill overbudget 140001
check "an AGENTS.md one byte over the budget fails, naming size and budget" \
    fails overbudget "AGENTS.md is 140001 bytes, over the 140000 budget"
check "…and names the remedy" fails overbudget "Move reference detail into the docs/ page"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
