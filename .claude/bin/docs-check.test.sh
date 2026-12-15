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
    cp "$HERE/instruction-sizes.py" "$HERE/docs-check-pointers" "$TMP/$1/.claude/bin/" 2>/dev/null || true
    printf '%s\n' "$3" > "$TMP/$1/AGENTS.md"
    printf '%s\n' "$4" > "$TMP/$1/README.md"
}
# A source-markup fixture (module markers in the block) needs the helper that
# composes it: install a stand-in unless the fixture asks for none (.nostub).
prep() {
    # A source tree (module markers) also needs a git tree for check 9, unless
    # the fixture asks for none (.nogit); a missing names list is skipped.
    if grep -q '<!-- module:' "$TMP/$1/AGENTS.md"; then
        mkdir -p "$TMP/$1/.skeleton"
        [ -e "$TMP/$1/.git" ] || [ -e "$TMP/$1/.nogit" ] || ( cd "$TMP/$1" && git init -q ) >/dev/null 2>&1
    fi
    [ ! -e "$TMP/$1/.nostub" ] && [ ! -e "$TMP/$1/.skeleton/agents-block" ] \
        && grep -q '<!-- module:' "$TMP/$1/AGENTS.md" || return 0
    mkdir -p "$TMP/$1/.skeleton"
    printf '#!/bin/sh\n[ "$1" = check ] && exit 0\nfor a; do f=$a; done\nsed -n "/^<!-- skeleton:begin/,/^<!-- skeleton:end/p" "$f"\n' > "$TMP/$1/.skeleton/agents-block"
    chmod +x "$TMP/$1/.skeleton/agents-block"
}
passes() { prep "$1"; bash "$TMP/$1/.claude/bin/docs-check"; }
# fails <name> <expected FAIL line fragment>: exits non-zero AND names the problem.
fails() {
    prep "$1"
    ! bash "$TMP/$1/.claude/bin/docs-check" > "$TMP/$1.out" 2>&1 \
        && grep -qF -- "$2" "$TMP/$1.out"
}

# The mutant: the apostrophe stripped from the pointer again, as it was.
# The stripping is in the pointer reader, so the mutant is a copy of that file.
POINTERS="$HERE/docs-check-pointers"
MUTANT="$TMP/docs-check-pointers.stripped"
sed -E "s/^(STRIP_CHARS = .*)\"\$/\\1'\"/" "$POINTERS" > "$MUTANT"
check "the mutant differs from the reader (the stripping line was found)" \
    bash -c "! cmp -s '$POINTERS' '$MUTANT'"

HEADINGS=$'# Index\n\n## CI on the lane\'s pull request\n\n## Gate\n'

echo "docs-check § pointers:"
tree apostrophe "$SCRIPT" "$HEADINGS" $'See § CI on the lane\'s pull request for why.'
check "a pointer to a heading carrying an apostrophe resolves" passes apostrophe
tree apostrophemut "$SCRIPT" "$HEADINGS" $'See § CI on the lane\'s pull request for why.'
cp "$MUTANT" "$TMP/apostrophemut/.claude/bin/docs-check-pointers"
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

# rawtree <name> <AGENTS.md> <README.md> [docs/z.md]: a scratch root whose files are
# printf formats, so a fixture can hold bytes a shell string cannot (not UTF-8, CR).
rawtree() {
    tree "$1" "$SCRIPT" "" ""
    printf "$2" > "$TMP/$1/AGENTS.md"; printf "$3" > "$TMP/$1/README.md"
    [ $# -lt 4 ] || { mkdir -p "$TMP/$1/docs"; printf "$4" > "$TMP/$1/docs/z.md"; }
}
S2='\xc2\xa7'
rawtree badbyte '# Index\n\n## Gate\n' "Voir $S2 Gate, caf\\xe9 inclus.\\n" "See $S2 Nowhere at all.\\n"
check "a byte that is not UTF-8 in one file does not hide a dangling pointer in another" \
    fails badbyte "dangling pointer: § Nowhere"
rawtree badbyteok '# Index\n\n## Gate\n' "Voir $S2 Gate, caf\\xe9 inclus.\\n"
check "…while a pointer followed by such a byte still resolves (must remain allowed)" passes badbyteok
rawtree accent '# Index\n\n## Caf\xc3\xa9\n' "See $S2 Caf\\xc3\\xa9 for why.\\n"
check "a pointer to a heading with an accented letter resolves" passes accent
rawtree crlf '# Index\r\n\r\n## Gate\r\n\r\n## Other\r\n' "See $S2 Gate.\\r\\nAnd $S2 Other\\r\\nend\\r\\n"
check "a CR is not a line break: a CRLF pointer is judged as the grep read it, and dangles" \
    fails crlf "dangling pointer: § Gate."
rawtree lf '# Index\n\n## Gate\n\n## Other\n' "See $S2 Gate.\\nAnd $S2 Other\\nend\\n"
check "…while the same document with LF line ends passes (must remain allowed)" passes lf
rawtree tabhead '# Index\n\n## Gate\t\n' "See $S2 Gate.\\n"
check "a heading with a trailing tab is not the heading a pointer names" fails tabhead "dangling pointer: § Gate"
rawtree dblspace '# Index\n\n##  Double space\n' "See $S2 Double space.\\n"
check "a heading after two spaces is not the heading a pointer names" fails dblspace "dangling pointer: § Double space"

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

echo "docs-check a shipped file naming a skeleton-only doc:"
# The doc exists here, as in the skeleton; a synced project never gets it.
# The block carries module markup, so the tree is the skeleton's source.
SOURCE_BLOCK=$'<!-- skeleton:begin -->\n<!-- module:alpha -->\n## Gate\n<!-- /module -->\n<!-- skeleton:end -->'
skonly() {  # <name> <README.md text> [<manifest text>]
    tree "$1" "$SCRIPT" "$SOURCE_BLOCK" "$2"
    mkdir -p "$TMP/$1/.skeleton" "$TMP/$1/docs"
    printf '# History\n' > "$TMP/$1/docs/decisions.md"
    printf '%s\n' "${3:-$'owned README.md\nskeleton-only docs/decisions.md'}" > "$TMP/$1/.skeleton/manifest"
    printf '{"version": 1, "modules": {"alpha": {"rules": [], "files": [], "active": []}}}\n' > "$TMP/$1/.skeleton/catalogue.json"
}
skonly skonlytick 'Why: `docs/decisions.md`.'
check "a shipped file backticking a skeleton-only doc fails, though the doc exists here" \
    fails skonlytick "backticks docs/decisions.md, which is skeleton-only"
skonly skonlyprose 'Why: the decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).'
check "the same doc named in prose, unbackticked, passes" passes skonlyprose
skonly skonlycrash 'Why: `docs/decisions.md`.' 'skeleton-only '
check "a manifest line the check cannot read fails it closed, never passes" \
    fails skonlycrash "the skeleton-only reference check crashed"
# A synced project: no markup in its block. Its own decision records share the
# skeleton-only path, exist, and are what check 2 asks for.
tree skonlyproject "$SCRIPT" "$HEADINGS" 'Why: `docs/decisions/0001-db.md`.'
mkdir -p "$TMP/skonlyproject/.skeleton" "$TMP/skonlyproject/docs/decisions"
printf '# DB\n' > "$TMP/skonlyproject/docs/decisions/0001-db.md"
printf 'skeleton-only docs/decisions/\n' > "$TMP/skonlyproject/.skeleton/manifest"
check "a project backticking its own docs/decisions/ record passes" passes skonlyproject

echo "docs-check the skeleton names no downstream project:"
# dn <name> <README.md text> <names file text, or - for none> [<block>]: a git
# tree, the skeleton's source unless <block> is given. Synthetic names only, so
# this file stays clean under the check it tests.
dn() {
    tree "$1" "$SCRIPT" "${4:-$SOURCE_BLOCK}" "$2"
    mkdir -p "$TMP/$1/.skeleton"
    printf '{"version": 1, "modules": {"alpha": {"rules": [], "files": [], "active": []}}}\n' > "$TMP/$1/.skeleton/catalogue.json"
    ( cd "$TMP/$1" && git init -q ) >/dev/null 2>&1
    if [ "$3" != - ]; then
        mkdir -p "$TMP/$1/.git/info"; printf '%s\n' "$3" > "$TMP/$1/.git/info/downstream-names"
    fi
    ( cd "$TMP/$1" && git add -A ) >/dev/null 2>&1
}
DNAMES=$'# downstream projects\n\nacme-downstream'
dn dnhit $'one\nBuilt for Acme-Downstream.' "$DNAMES"
check "a tracked file naming a listed project fails, with file:line" \
    fails dnhit "README.md:2"
dn dnclean 'Nothing here.' "$DNAMES"
check "a clean tree with a blank and a # line in the list passes" passes dnclean
dn dnvendored 'Nothing here.' "$DNAMES"
mkdir -p "$TMP/dnvendored/.skeleton/maestro"
printf 'acme-downstream\n' > "$TMP/dnvendored/.skeleton/maestro/schema.json"
( cd "$TMP/dnvendored" && git add -A ) >/dev/null 2>&1
check "the name under the vendored .skeleton/maestro/ passes" passes dnvendored
dn dnempty 'Nothing here.' $'# only a comment\n\n'
check "a list with no pattern fails closed" fails dnempty "holds no name"
dn dnnolist 'Nothing here.' -
check "no list anywhere passes" passes dnnolist
check "no list prints the skip line once" \
    test "$(bash "$TMP/dnnolist/.claude/bin/docs-check" 2>&1 | grep -cF 'docs-check: no downstream-names list at')" = 1
dn dnleft 'Built for acme-downstream.' -
printf 'acme-downstream\n' > "$TMP/dnleft/.skeleton/downstream-names"
check "an untracked .skeleton/downstream-names is never read: passes" passes dnleft
dn dntracked 'Nothing here.' "$DNAMES"
printf 'x\n' > "$TMP/dntracked/.skeleton/downstream-names"; ( cd "$TMP/dntracked" && git add -A ) >/dev/null 2>&1
check "a tracked .skeleton/downstream-names fails, with a list" fails dntracked ".skeleton/downstream-names is tracked"
dn dntracked2 'Nothing here.' -
printf 'x\n' > "$TMP/dntracked2/.skeleton/downstream-names"; ( cd "$TMP/dntracked2" && git add -A ) >/dev/null 2>&1
check "a tracked .skeleton/downstream-names fails, without a list" fails dntracked2 ".skeleton/downstream-names is tracked"
dn dnwt 'Nothing here.' "$DNAMES"
( cd "$TMP/dnwt" && git add -A && git -c user.name=t -c user.email=t@t commit -qm x && git worktree add -q ../dnwt-linked ) >/dev/null 2>&1
printf 'one\nBuilt for acme-downstream.\n' > "$TMP/dnwt-linked/README.md"; ( cd "$TMP/dnwt-linked" && git add README.md ) >/dev/null 2>&1
check "a linked worktree reads the clone's list: a hit fails" fails dnwt-linked "README.md:2"
dn dncomposed 'Built for acme-downstream.' "$DNAMES" "$HEADINGS"
check "a composed tree (no module markers) naming it passes: the check does not run" passes dncomposed
dn dnword 'The acme-downstreamer is another word.' "$DNAMES"
check "a word that merely contains the name passes (-w)" passes dnword
dn dncrash 'Built for acme-downstream.' "$DNAMES"
rm -rf "$TMP/dncrash/.git"; touch "$TMP/dncrash/.nogit"
check "a source tree with no .git fails closed, never passes" fails dncrash "the downstream-name check crashed"
dn dndothit 'Built for acme.d.' $'acme.d'
check "a dotted entry matches its own text under -w" fails dndothit "README.md:1"
dn dndotmiss 'Built for acmeXd.' $'acme.d'
check "a dot in a list entry is literal: acmeXd passes (-F)" passes dndotmiss
dn dntrail 'Built for acme-downstream.' $'acme-downstream \r'
check "a list entry with a trailing space and CR still matches" fails dntrail "README.md:1"
dn dnlead 'Built for acme-downstream.' $'  acme-downstream'
check "a list entry with leading spaces still matches" fails dnlead "README.md:1"
dn dnindent 'Nothing here.' $'  # a comment\nacme-downstream'
check "an indented comment line in the list is skipped and a clean tree passes" passes dnindent

echo "docs-check AGENTS.md budgets:"
# BLOCK_MAX 16000, ROOT_MAX 32768 and OUTSIDE_MAX, their difference 16768, are
# the script's; every fixture straddles its budget by one byte.
fill() {  # <name> <total bytes>: pad the fixture AGENTS.md to exactly that size
    local have; have=$(wc -c < "$TMP/$1/AGENTS.md" | tr -d ' ')
    # Short lines: one long line makes the pointer scan crawl.
    python3 -c 'import sys; n=int(sys.argv[1]); sys.stdout.write(("x"*79+"\n")*(n//80)+"x"*(n%80))' \
        $(($2 - have)) >> "$TMP/$1/AGENTS.md"
}
# padblock <name> <block bytes>: a composed tree whose skeleton block (markers
# included) is exactly that size, nothing outside it.
padblock() {
    tree "$1" "$SCRIPT" '<!-- skeleton:begin -->' 'readme'
    printf '' > "$TMP/$1/AGENTS.md"
    python3 -c 'import sys; n=int(sys.argv[1])-len(b"<!-- skeleton:begin -->\n<!-- skeleton:end -->\n"); sys.stdout.write("<!-- skeleton:begin -->\n"+("x"*79+"\n")*(n//80)+"x"*(n%80-1 if n%80 else 0)+("\n" if n%80 else "")+"<!-- skeleton:end -->\n")' "$2" > "$TMP/$1/AGENTS.md"
}
tree outsideok "$SCRIPT" 'short' 'readme'; fill outsideok 16768
check "text outside the markers of exactly OUTSIDE_MAX (ROOT_MAX - BLOCK_MAX) passes" passes outsideok
tree outsideold "$SCRIPT" 'short' 'readme'; fill outsideold 8228
check "…and so does 8228 bytes, over the old budget of 8000" passes outsideold
tree outsideover "$SCRIPT" 'short' 'readme'; fill outsideover 16769
check "…one byte over fails, naming OUTSIDE_MAX, the bytes and the budget" \
    fails outsideover "16769 bytes outside the skeleton markers, over the OUTSIDE_MAX budget of 16768"
check "…and names the remedy" fails outsideover "Move reference detail from § Project"
padblock blockok 16000
check "a composed block of exactly BLOCK_MAX passes" passes blockok
padblock blockover 16001
check "…one byte over fails, naming BLOCK_MAX, the bytes and the budget" \
    fails blockover "the skeleton block is 16001 bytes, over the BLOCK_MAX budget of 16000"
check "…and names the remedy" fails blockover "Move reference detail into the docs/ page or skill"
# ROOT_MAX cannot be reached under the two budgets above (16000 + 16768 = 32768,
# the block at its budget leaving exactly the outside budget), so a mutant with
# those two raised exercises it.
LOOSE="$TMP/docs-check.loose"   # every budget raised: for fixtures about something else
sed -e 's/^BLOCK_MAX=16000/BLOCK_MAX=999999/' -e 's/^OUTSIDE_MAX=.*/OUTSIDE_MAX=999999/' \
    -e 's/^ROOT_MAX=32768/ROOT_MAX=999999/' "$SCRIPT" > "$LOOSE"
RMUT="$TMP/docs-check.rootonly"
sed -e 's/^BLOCK_MAX=16000/BLOCK_MAX=99999/' -e 's/^OUTSIDE_MAX=.*/OUTSIDE_MAX=99999/' "$SCRIPT" > "$RMUT"
check "the root-only mutant differs from the script (both constants were found)" \
    bash -c "! cmp -s '$SCRIPT' '$RMUT'; [ \$(diff '$SCRIPT' '$RMUT' | grep -c '^>') -eq 2 ]"
tree rootok "$RMUT" 'short' 'readme'; fill rootok 32768
check "a root AGENTS.md of exactly ROOT_MAX passes" passes rootok
tree rootover "$RMUT" 'short' 'readme'; fill rootover 32769
check "…one byte over fails, naming ROOT_MAX, the bytes and the budget" \
    fails rootover "the root AGENTS.md is 32769 bytes as a project holds it, over the ROOT_MAX budget of 32768"
tree passline "$SCRIPT" 'short' 'readme'
check "the passing line reports all three budgets" \
    bash -c "bash '$TMP/passline/.claude/bin/docs-check' | grep -q 'block 0/16000, outside .*/16768, root .*/32768 bytes'"

echo "docs-check AGENTS.md budgets, no derogation (the signed docs_check exception is retired):"
SKEL="$(cd "$HERE/../.." && pwd)/.skeleton"
# A project.json holding the retired block raises nothing: the renderer refuses
# it (render.test.sh), and docs-check holds the defaults whatever it says.
codexmax() { mkdir -p "$TMP/$1/.codex" && printf 'project_doc_max_bytes = %s\n' "$2" > "$TMP/$1/.codex/config.toml"; }
tree dcretired "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/dcretired/.skeleton"; cp "$SKEL/render" "$SKEL"/render_*.py "$TMP/dcretired/.skeleton/"
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "docs_check": {"root_max": 65536, "outside_max": 40000, "reason": "r", "accepted_by": "Joyd", "accepted_on": "2026-10-26"}}\n' > "$TMP/dcretired/.skeleton/project.json"
codexmax dcretired 65536; fill dcretired 16769
check "a docs_check block raises nothing: 16769 bytes outside still fail at 16768" \
    fails dcretired "16769 bytes outside the skeleton markers, over the OUTSIDE_MAX budget of 16768"
check "…and docs-check says nothing of a derogation" bash -c "! bash '$TMP/dcretired/.claude/bin/docs-check' 2>&1 | grep -qi 'derogat\|docs_check'"
tree dcout "$SCRIPT" 'short' 'readme'; fill dcout 16768
check "exactly 16768 bytes outside the markers pass (must remain allowed)" passes dcout
tree dcnonepass "$SCRIPT" 'short' 'readme'
check "the passing line says nothing of a derogation" \
    bash -c "bash '$TMP/dcnonepass/.claude/bin/docs-check' | grep -q 'block 0/16000, outside .*/16768, root .*/32768 bytes\$'"


echo "docs-check wider scan:"
tree rulesdangling "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/rulesdangling/.claude/rules" && printf 'See § Nowhere rules.\n' > "$TMP/rulesdangling/.claude/rules/r.md"
check "a dangling § pointer inside .claude/rules/r.md fails" \
    fails rulesdangling "dangling pointer: § Nowhere rules"
tree rulesheading "$SCRIPT" "$HEADINGS" $'See § Only in a rule.'
mkdir -p "$TMP/rulesheading/.claude/rules" && printf '## Only in a rule\n' > "$TMP/rulesheading/.claude/rules/r.md"
check "a § pointer resolving to a heading in .claude/rules/r.md passes" passes rulesheading
tree nestedclaude "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/nestedclaude/sub/deep" && printf 'See § Nowhere nested claude.\n' > "$TMP/nestedclaude/sub/deep/CLAUDE.md"
check "a dangling § pointer inside a nested CLAUDE.md fails" \
    fails nestedclaude "dangling pointer: § Nowhere nested claude"
tree nestedagents "$SCRIPT" $'See § Nested only.' 'plain'
mkdir -p "$TMP/nestedagents/sub" && printf '## Nested only\n' > "$TMP/nestedagents/sub/AGENTS.md"; printf '@AGENTS.md\n' > "$TMP/nestedagents/sub/CLAUDE.md"
check "a pointer resolving only to a heading in a nested AGENTS.md passes" passes nestedagents
tree nestedagentsbad "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/nestedagentsbad/sub" && printf 'See § Nowhere nested agents.\n' > "$TMP/nestedagentsbad/sub/AGENTS.md"
check "a dangling § pointer inside a nested AGENTS.md fails" \
    fails nestedagentsbad "dangling pointer: § Nowhere nested agents"
tree adapter "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/adapter/.agents/skills/a" && printf 'See § Nowhere adapter.\n' > "$TMP/adapter/.agents/skills/a/SKILL.md"
check "a dangling § pointer inside .agents/skills/a/SKILL.md fails" \
    fails adapter "dangling pointer: § Nowhere adapter"

echo "docs-check owner-scoped pointers:"
OWN=$'# Index\n\n## Gate\n'
tree scopedbad "$SCRIPT" "$OWN"$'\nSee `docs/a.md` § Gate for it.' 'plain'
mkdir -p "$TMP/scopedbad/docs" && printf '## Other\n' > "$TMP/scopedbad/docs/a.md"
check "a path-qualified pointer whose heading is only in another file fails" \
    fails scopedbad "pointer not in docs/a.md: § Gate"
tree scopedok "$SCRIPT" "$OWN"$'\nSee `docs/a.md` § Other for it.' 'plain'
mkdir -p "$TMP/scopedok/docs" && printf '## Other\n' > "$TMP/scopedok/docs/a.md"
check "a path-qualified pointer whose heading is in that file passes" passes scopedok
tree scopedbare "$SCRIPT" "$OWN"$'\nSee § Other for it.' 'plain'
mkdir -p "$TMP/scopedbare/docs" && printf '## Other\n' > "$TMP/scopedbare/docs/a.md"
check "a bare pointer still resolves against any file" passes scopedbare
tree scopedunscanned "$SCRIPT" "$OWN"$'\nSee `elsewhere/a.md` § Gate for it.' 'plain'
check "a qualifier that is not a scanned file falls back to global resolution" passes scopedunscanned

echo "docs-check rule ledger:"
TAB=$'\t'
LHEAD="id${TAB}owner${TAB}heading${TAB}delivery${TAB}trigger${TAB}mirrors${TAB}enforcement"
LROW="alpha${TAB}AGENTS.md${TAB}Gate${TAB}core${TAB}always${TAB}docs/m.md § Mirror${TAB}tool.sh"
GOODA=$'# Index\n\n## Gate\n\nThe rule. <!-- rule:alpha -->'
# ledger <name> <AGENTS.md text> <row...>: a tree with a mirror doc, an
# enforcement file and a ledger of the header plus the given rows.
ledger() {
    local n=$1 a=$2; shift 2
    tree "$n" "$SCRIPT" "$a" 'plain'
    mkdir -p "$TMP/$n/docs" "$TMP/$n/.skeleton"
    printf '## Mirror\n' > "$TMP/$n/docs/m.md"; : > "$TMP/$n/tool.sh"
    { printf '%s\n' "$LHEAD"; printf '%s\n' "$@"; } > "$TMP/$n/.skeleton/rules.tsv"
}
tree noledger "$SCRIPT" $'# Index\n\n## Gate\n' 'plain'
check "a tree with no ledger and no marker passes, and says it is skipped" \
    bash -c "bash '$TMP/noledger/.claude/bin/docs-check' | grep -qF 'no rule ledger'"
tree nolmark "$SCRIPT" "$GOODA" 'plain'
check "a tree with markers and no ledger fails, naming the missing ledger" \
    fails nolmark "rule markers exist but .skeleton/rules.tsv is missing"
ledger lgood "$GOODA" "$LROW"
check "a ledger whose row, marker, heading, mirror and enforcement all resolve passes" passes lgood
ledger lnone "$GOODA" "$LROW" "dash${TAB}AGENTS.md${TAB}Gate${TAB}doc${TAB}always${TAB}-${TAB}-"
check "a row with no marker fails" fails lnone "rule dash: no marker"
ledger lfields "$GOODA" "$LROW" "short${TAB}AGENTS.md${TAB}Gate"
check "a row without seven or eight fields fails, with the new message" \
    fails lfields "ledger row 'short' needs 7 or 8 fields, all non-empty; has 3"
ledger ldeliv "$GOODA" "${LROW/core/bogus}"
check "an unknown delivery fails" fails ldeliv "unknown delivery: bogus"
ledger ldup "$GOODA"$' <!-- rule:alpha -->' "$LROW"
check "a marker appearing twice fails" fails ldup "rule alpha: marker appears 2 times"
ledger lrowdup "$GOODA" "$LROW" "$LROW"
check "an id on two rows fails" fails lrowdup "rule alpha: id on more than one row"
ledger lowner "$GOODA" "${LROW/AGENTS.md/docs/m.md}"
check "a marker outside the owner file fails" fails lowner "rule alpha: marker in AGENTS.md, owner is docs/m.md"
ledger lheading "$GOODA" "${LROW/Gate/Missing}"
check "an owner without the heading fails" fails lheading "rule alpha: owner AGENTS.md has no heading Missing"
ledger lmirror "$GOODA" "${LROW/docs\/m.md/docs/none.md}"
check "a mirror file that does not exist fails" fails lmirror "rule alpha: mirror docs/none.md does not exist"
ledger lmirrorh "$GOODA" "${LROW/§ Mirror/§ Nope}"
check "a mirror heading that does not exist fails" fails lmirrorh "rule alpha: mirror docs/m.md has no heading Nope"
ledger lenf "$GOODA" "${LROW/tool.sh/gone.sh}"
check "an enforcement file that does not exist fails" fails lenf "rule alpha: enforcement gone.sh does not exist"
ledger lorphan "$GOODA"$' <!-- rule:ghost -->' "$LROW"
check "a marker with no row fails" fails lorphan "rule ghost: marker without a row"
ledger ldash "$GOODA" "${LROW/docs\/m.md § Mirror/-}"
check "a row with no mirrors and the enforcement file present passes" passes ldash
ledger lmulti "$GOODA" "${LROW/docs\/m.md § Mirror/docs/m.md § Mirror,docs/m.md}"
check "a comma-separated list of mirrors, with and without a heading, passes" passes lmulti

ledger lmoved $'# Index\n\n## Gate\n\nText.\n\n## Other\n\nThe rule. <!-- rule:alpha -->' "$LROW"
check "a marker moved under another heading fails, naming both" \
    fails lmoved "rule alpha: marker sits under heading 'Other', ledger says 'Gate'"
ledger lfence $'# Index\n\n## Gate\n\n```\nThe rule. <!-- rule:alpha -->\n```' "$LROW"
check "a marker inside a code fence fails" fails lfence "rule alpha: marker in AGENTS.md sits inside a code fence"
ledger lfenceok $'# Index\n\n## Gate\n\n```\n## Fake\n```\n\nThe rule. <!-- rule:alpha -->' "$LROW"
check "a fenced fake heading does not move the marker's heading" passes lfenceok

echo "docs-check retired rules:"
RET="gone${TAB}-${TAB}-${TAB}retired${TAB}decision: folded into alpha${TAB}-${TAB}-"
ledger lret "$GOODA" "$LROW" "$RET"
check "a retired row with a decision reference and no marker passes" passes lret
ledger lretdoc "$GOODA" "$LROW" "${RET/decision: folded into alpha/docs/m.md}"
check "a retired row referencing an existing docs path passes" passes lretdoc
ledger lretnoref "$GOODA" "$LROW" "${RET/decision: folded into alpha/always}"
check "a retired row with no reference fails" fails lretnoref "rule gone: retired needs a decision reference"
ledger lretempty "$GOODA" "$LROW" "${RET/decision: folded into alpha/decision:}"
check "a retired row with an empty decision fails" fails lretempty "rule gone: retired needs a decision reference"
ledger lretmark "$GOODA"$' <!-- rule:gone -->' "$LROW" "$RET"
check "a retired row whose marker is still present fails" fails lretmark "rule gone: retired but its marker is still present"

echo "docs-check project ledger:"
PROW="mine${TAB}AGENTS.md${TAB}Gate${TAB}core${TAB}always${TAB}-${TAB}-"
ledger lproj "$GOODA"$' <!-- rule:mine -->' "$LROW"
printf '%s\n%s\n' "$LHEAD" "$PROW" > "$TMP/lproj/.skeleton/rules.project.tsv"
check "a project row with its marker passes" passes lproj
ledger lprojdup "$GOODA" "$LROW"
printf '%s\n%s\n' "$LHEAD" "$LROW" > "$TMP/lprojdup/.skeleton/rules.project.tsv"
check "an id on both ledgers fails" fails lprojdup "rule alpha: id on more than one row"
ledger lprojhead "$GOODA" "$LROW"
printf '%s\n' "$LHEAD" > "$TMP/lprojhead/.skeleton/rules.project.tsv"
check "a header-only project ledger passes" passes lprojhead

echo "docs-check ledger field 8 and overrides:"
OVER="${LROW}${TAB}overridable"
ledger l8ok "$GOODA" "${LROW}${TAB}locked"
check "an eight-field row whose override is locked passes" passes l8ok
ledger l8over "$GOODA" "$OVER"
check "an eight-field row whose override is overridable passes" passes l8over
ledger l8bad "$GOODA" "${LROW}${TAB}maybe"
check "an override of maybe fails" fails l8bad "rule alpha: override must be overridable, locked or - (retired rows only), is maybe"
ledger l8dash "$GOODA" "${LROW}${TAB}-"
check "a dash override on a live row fails" fails l8dash "rule alpha: override must be overridable, locked or - (retired rows only), is -"
ledger l8ret "$GOODA" "$LROW" "${RET}${TAB}-"
check "a dash override on a retired row passes" passes l8ret
ledger l8nine "$GOODA" "${LROW}${TAB}locked${TAB}extra"
check "a nine-field row fails" fails l8nine "needs 7 or 8 fields, all non-empty; has 9"
ledger l8empty "$GOODA" "${LROW}${TAB}"
check "an eight-field row whose eighth is empty fails" fails l8empty "needs 7 or 8 fields, all non-empty; has 8"

# A composed tree: no module markers, the helper and the ledger present. § Project
# overrides a rule by id; the helper decides which ids it may.
OVERRIDES_AGENTS=$'# Index\n\n## Project\n\n- **Rule overrides**:\n  - `alpha`: mine\n\n<!-- skeleton:begin -->\n## Gate\n\nBody.\n<!-- skeleton:end -->'
MARKED_AGENTS=$'# Index\n\n## Project\n\n- **Rule overrides**:\n  - `alpha`: mine\n\n<!-- skeleton:begin -->\n## Gate\n\nThe rule. <!-- rule:alpha -->\n<!-- skeleton:end -->'
composed() {  # <name> <AGENTS.md text> <row…>: a ledger tree with the real helper installed
    local n=$1 a=$2; shift 2
    ledger "$n" "$a" "$@"
    mkdir -p "$TMP/$n/.github/scripts"
    cp "$HERE/../../.skeleton/agents-block" "$TMP/$n/.skeleton/agents-block"
    cp "$HERE/../../.github/scripts/project-fields" "$TMP/$n/.github/scripts/project-fields"
}
composed cover "$OVERRIDES_AGENTS" "$OVER"
check "a composed tree overriding an overridable rule whose marker is gone passes (must remain allowed)" passes cover
composed ckept "$MARKED_AGENTS" "$OVER"
check "…and fails while the rule's marker is still present, naming the rule" \
    fails ckept "rule alpha: overridden by § Project, but its marker is still present in AGENTS.md"
composed clock "$OVERRIDES_AGENTS" "${LROW}${TAB}locked"
check "overriding a locked rule fails, naming locked" fails clock "alpha: locked"
composed cunk "${OVERRIDES_AGENTS/alpha/ghost}" "$OVER"
check "overriding an unknown id fails, naming unknown" fails cunk "ghost: unknown"
composed cnone $'# Index\n\n## Project\n\n- **Rule overrides**: `none`\n\n<!-- skeleton:begin -->\n## Gate\n\nThe rule. <!-- rule:alpha -->\n<!-- skeleton:end -->' "$OVER"
check "a composed tree with no override keeps its marker and passes (must remain allowed)" passes cnone

composed cmark $'# Index\n\n## Project\n\n- **Stack**: `<!-- module:x -->` shows a tag\n- **Rule overrides**:\n  - `alpha`: mine\n\n<!-- skeleton:begin -->\n## Gate\n\nBody.\n<!-- skeleton:end -->' "$OVER"
check "a composed tree whose § Project quotes a module marker still reads its overrides (must remain allowed)" passes cmark

echo "docs-check discovery:"
# gittree <name> <AGENTS.md text>: a git work tree, ignoring vendor/ and worktrees/.
gittree() {
    tree "$1" "$SCRIPT" "$2" 'plain'
    printf 'vendor/\nworktrees/\n' > "$TMP/$1/.gitignore"
    git -C "$TMP/$1" init -q
}
gittree gvendor "$HEADINGS"
mkdir -p "$TMP/gvendor/vendor/x" && printf 'See § Nowhere vendored.\n' > "$TMP/gvendor/vendor/x/AGENTS.md"
git -C "$TMP/gvendor" add .
check "an ignored vendor/x/AGENTS.md with a dangling pointer is not scanned" passes gvendor
gittree gtracked $'# Index\n'
mkdir -p "$TMP/gtracked/sub" && printf '## Only nested\n' > "$TMP/gtracked/sub/AGENTS.md"; printf '@AGENTS.md\n' > "$TMP/gtracked/sub/CLAUDE.md"
printf 'See § Only nested.\n' > "$TMP/gtracked/README.md"
git -C "$TMP/gtracked" add .
check "a tracked nested AGENTS.md is scanned: its heading resolves a pointer" passes gtracked
rm "$TMP/gtracked/sub/AGENTS.md"; git -C "$TMP/gtracked" rm -q --cached sub/AGENTS.md
check "…and the same pointer dangles without it" fails gtracked "dangling pointer: § Only nested"
gittree gworkt "$HEADINGS"
mkdir -p "$TMP/gworkt/worktrees/x" && printf 'See § Nowhere worktree.\n' > "$TMP/gworkt/worktrees/x/AGENTS.md"
check "worktrees/x/AGENTS.md is not scanned" passes gworkt
tree fworkt "$SCRIPT" "$HEADINGS" 'plain'
mkdir -p "$TMP/fworkt/worktrees/x" "$TMP/fworkt/vendor/y" "$TMP/fworkt/sub"
printf 'See § Nowhere worktree.\n' > "$TMP/fworkt/worktrees/x/AGENTS.md"
printf 'See § Nowhere vendored.\n' > "$TMP/fworkt/vendor/y/AGENTS.md"
printf '## Fallback nested\n' > "$TMP/fworkt/sub/AGENTS.md"; printf '@AGENTS.md\n' > "$TMP/fworkt/sub/CLAUDE.md"
printf 'See § Fallback nested.\n' > "$TMP/fworkt/README.md"
check "outside git, the find fallback prunes worktrees/ and vendor/ and scans the rest" passes fworkt
tree dedup "$SCRIPT" $'# Index\n' 'plain'
mkdir -p "$TMP/dedup/docs" "$TMP/dedup/.skeleton"
printf '## Gate\n\nThe rule. <!-- rule:alpha -->\n' > "$TMP/dedup/docs/AGENTS.md"; printf '@AGENTS.md\n' > "$TMP/dedup/docs/CLAUDE.md"
printf '## Mirror\n' > "$TMP/dedup/docs/m.md"; : > "$TMP/dedup/tool.sh"
printf '%s\nalpha\tdocs/AGENTS.md\tGate\tcore\talways\t-\t-\n' "$LHEAD" > "$TMP/dedup/.skeleton/rules.tsv"
check "docs/AGENTS.md, matched by a docs glob and the nested scan, is counted once" passes dedup
git -C "$TMP/dedup" init -q; git -C "$TMP/dedup" add .
check "…in a git work tree too" passes dedup

echo "docs-check path rules route:"
GOODFM=$'---\npaths:\n  - "terraform/**"\n  - "**/*.tf"\n---\n\n# Rule\n'
# routed <name> <AGENTS.md text> [<file> <body>]...: a tree whose AGENTS.md is
# the given text and whose .claude/rules/ holds each file with its body.
routed() {
    local n=$1; tree "$n" "$SCRIPT" "$2" 'plain'; shift 2
    mkdir -p "$TMP/$n/.claude/rules"
    while [ "$#" -ge 2 ]; do printf '%s' "$2" > "$TMP/$n/.claude/rules/$1"; shift 2; done
}
BEGIN=$'<!-- skeleton:begin -->\n'
END=$'<!-- skeleton:end -->\n'
ROUTE=$'# Index\n\n'"$BEGIN"$'## Before you touch a tree\n\n| Tree | Rules |\n| ---- | ----- |\n'
ROW_A=$'| `a/` | read `.claude/rules/skeleton-a.md` first |\n'
ROW_B=$'| `b/` | read `.claude/rules/skeleton-b.md` first |\n'
routed rgood "$ROUTE$ROW_A$ROW_B$END" skeleton-a.md "$GOODFM" skeleton-b.md "$GOODFM"
check "a block-list paths: and one row per skeleton rule file passes" passes rgood
check "…and the pass line names where the table ends" \
    bash -c "bash '$TMP/rgood/.claude/bin/docs-check' | grep -qE 'routing table ends at byte [0-9]+/32768'"
routed rflow "$ROUTE$ROW_A" skeleton-a.md $'---\npaths: ["a/**", "b/**"]\n---\n'
check "a flow-list paths: passes" passes rflow
routed rflowml "$ROUTE$ROW_A" skeleton-a.md $'---\npaths: [\n  "a/**",\n  "b/**"\n]\n---\n'
check "a flow list spread over several lines passes" passes rflowml
routed rbadyaml "$ROUTE$ROW_A" skeleton-a.md $'---\npaths:\n  - "unterminated\n---\n'
check "frontmatter that is not valid YAML fails (Claude Code would load the rule everywhere)" \
    fails rbadyaml "path rule .claude/rules/skeleton-a.md: its frontmatter is not valid YAML"
routed remptyitem "$ROUTE$ROW_A" skeleton-a.md $'---\npaths:\n  - "a/**"\n  - ""\n---\n'
check "a paths: list holding an empty string fails" fails remptyitem "paths: holds an item that is not a non-empty string"
routed rnumitem "$ROUTE$ROW_A" skeleton-a.md $'---\npaths:\n  - 42\n---\n'
check "a paths: list holding a number fails" fails rnumitem "paths: holds an item that is not a non-empty string"
mkdir -p "$TMP/noyaml" && printf 'raise ImportError("blocked by docs-check.test.sh")\n' > "$TMP/noyaml/yaml.py"
check "without PyYAML a skeleton rule file fails closed, saying PyYAML" \
    bash -c "! PYTHONPATH='$TMP/noyaml' bash '$TMP/rgood/.claude/bin/docs-check' > '$TMP/noyaml.out' 2>&1 && grep -qF 'PyYAML' '$TMP/noyaml.out'"
routed rnone "$ROUTE$ROW_A" skeleton-a.md $'# Rule\n\nno frontmatter\n'
check "a skeleton rule with no frontmatter fails" fails rnone "path rule .claude/rules/skeleton-a.md: no frontmatter block"
routed rnokey "$ROUTE$ROW_A" skeleton-a.md $'---\ndescription: x\n---\n'
check "a frontmatter with no paths: key fails" fails rnokey "its frontmatter has no paths: key"
routed rempty "$ROUTE$ROW_A" skeleton-a.md $'---\npaths:\n---\n'
check "a paths: with no items fails" fails rempty "paths: is an empty list"
routed remptyflow "$ROUTE$ROW_A" skeleton-a.md $'---\npaths: []\n---\n'
check "a paths: [] fails" fails remptyflow "paths: is an empty list"
routed rscalar "$ROUTE$ROW_A" skeleton-a.md $'---\npaths: "a/**"\n---\n'
check "a scalar paths: fails" fails rscalar "paths: is a scalar, not a list"
routed rlater "$ROUTE$ROW_A" skeleton-a.md $'---\ndescription: x\n---\n\n---\npaths:\n  - a/**\n---\n'
check "a paths: list outside the first frontmatter block does not count" fails rlater "its frontmatter has no paths: key"
routed rmissing "$ROUTE$ROW_A" skeleton-a.md "$GOODFM" skeleton-b.md "$GOODFM"
check "a skeleton rule file with no routing row fails" \
    fails rmissing ".claude/rules/skeleton-b.md has no row in the table under '## Before you touch a tree'"
routed rghost "$ROUTE$ROW_A$ROW_B" skeleton-a.md "$GOODFM"
check "a routing row for a file that does not exist fails" \
    fails rghost "routing row names .claude/rules/skeleton-b.md, which does not exist"
routed rdup "$ROUTE$ROW_A$ROW_A" skeleton-a.md "$GOODFM"
check "a skeleton rule file routed twice fails" fails rdup ".claude/rules/skeleton-a.md has more than one routing row"
routed rnoname "$ROUTE$ROW_A"$'| `c/` | read `docs/c.md` first |\n' skeleton-a.md "$GOODFM"
check "a routing row naming no skeleton rule file fails" fails rnoname "routing row names no \`.claude/rules/skeleton-<topic>.md\`"
routed rtwo "$ROUTE"$'| `a/`, `b/` | read `.claude/rules/skeleton-a.md` and `.claude/rules/skeleton-b.md` |\n' \
    skeleton-a.md "$GOODFM" skeleton-b.md "$GOODFM"
check "a routing row naming two rule files fails" fails rtwo "routing row names more than one rule file"
PROJ=$'# Index\n\n## Project\n\n## Before you touch a tree\n\n| Tree | Rules |\n| ---- | ----- |\n| `src/` | read `.claude/rules/myproj-src.md` first |\n\n'
routed rproj "$PROJ$BEGIN"$'## Before you touch a tree\n\n| Tree | Rules |\n| ---- | ----- |\n'"$ROW_A$END" \
    skeleton-a.md "$GOODFM" myproj-src.md $'# Ours\n'
check "a project's own table of the same heading in § Project is not the routing table" passes rproj
routed routside "${PROJ//myproj-src/skeleton-a}$BEGIN$END" skeleton-a.md "$GOODFM"
check "…and a table outside the skeleton block does not route a skeleton rule file" \
    fails routside "AGENTS.md has no table under '## Before you touch a tree'"
routed rnoheading $'# Index\n' skeleton-a.md "$GOODFM"
check "skeleton rule files with no routing table fail" fails rnoheading "AGENTS.md has no table under '## Before you touch a tree'"
routed rown "$ROUTE$ROW_A" skeleton-a.md "$GOODFM" myproj-x.md $'# Ours\n\nno frontmatter, no row\n'
check "a project's own .claude/rules/myproj-x.md needs neither paths: nor a row" passes rown
# The table ends where its last row's newline does; pad § Project above it.
# A command substitution drops the pad's last newline, so it is added back.
pad() {  # <bytes>: that many bytes of short lines, the last ending in a newline
    python3 -c 'import sys; n=int(sys.argv[1]); sys.stdout.write(("p"*79+"\n")*(n//80)+("p"*(n%80-1)+"\n" if n%80 else ""))' "$1"
}
HEAD_LEN=$(printf '%s' "$ROUTE$ROW_A" | wc -c | tr -d ' ')
routed rat "$(pad $((32768 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
cp "$LOOSE" "$TMP/rat/.claude/bin/docs-check"
check "a routing table ending exactly at byte 32768 passes" passes rat
routed rpast "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
check "a routing table ending at byte 32769 fails, naming the offset" \
    fails rpast "ends at byte 32769 of AGENTS.md, past the 32768 Codex reads"
check "…and names the fix" fails rpast "Shrink § Project above the skeleton block, or raise project_doc_max_bytes"
# reader <name>: the one reader of project_doc_max_bytes, beside the tree's docs-check.
reader() { mkdir -p "$TMP/$1/.skeleton" && cp "$HERE/../../.skeleton/render_docs.py" "$TMP/$1/.skeleton/"; }
routed rraised "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
mkdir -p "$TMP/rraised/.codex" && printf 'model = "m"\nproject_doc_max_bytes = 65536\n' > "$TMP/rraised/.codex/config.toml"; reader rraised
cp "$LOOSE" "$TMP/rraised/.claude/bin/docs-check"
check "…while a raised project_doc_max_bytes in .codex/config.toml lets it pass" passes rraised
routed rtable "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
mkdir -p "$TMP/rtable/.codex" && printf 'model = "m"\n[profiles.x]\nproject_doc_max_bytes = 65536\n' > "$TMP/rtable/.codex/config.toml"; reader rtable
check "…but a project_doc_max_bytes inside a [table] is not the top-level one" \
    fails rtable "ends at byte 32769 of AGENTS.md, past the 32768 Codex reads"
routed rsep "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
mkdir -p "$TMP/rsep/.codex" && printf 'model = "m"\nproject_doc_max_bytes = 65_536   # raised\n' > "$TMP/rsep/.codex/config.toml"; reader rsep
cp "$LOOSE" "$TMP/rsep/.claude/bin/docs-check"
check "…and one written with TOML digit separators and a trailing comment (65_536) is read as 65536" passes rsep
for bad in 0x10000 +65536 65536.0 '"65536"' 6__5536 _65536 065536 99999999999999999999 9223372036854775808; do
    tree "rbad$bad" "$SCRIPT" 'short' 'readme'
    mkdir -p "$TMP/rbad$bad/.codex" && printf 'model = "m"\nproject_doc_max_bytes = %s\n' "$bad" > "$TMP/rbad$bad/.codex/config.toml"; reader "rbad$bad"
    check "a project_doc_max_bytes of $bad fails, naming its line, rather than read as the default" \
        fails "rbad$bad" ".codex/config.toml line 2: project_doc_max_bytes = $bad: project_doc_max_bytes is not a plain decimal integer"
done
tree rplain "$SCRIPT" 'short' 'readme'
mkdir -p "$TMP/rplain/.codex" && printf 'model = "m"\nproject_doc_max_bytes = 65536\n[profiles.x]\nproject_doc_max_bytes = 0x1\n' > "$TMP/rplain/.codex/config.toml"; reader rplain
check "…while a plain integer passes, and a bad value inside a [table] is not read (must remain allowed)" passes rplain
routed rint64 "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
mkdir -p "$TMP/rint64/.codex" && printf 'project_doc_max_bytes = 9223372036854775807\n' > "$TMP/rint64/.codex/config.toml"; reader rint64
cp "$LOOSE" "$TMP/rint64/.claude/bin/docs-check"
check "…and the largest TOML integer, 9223372036854775807, is read whole: the routing table past 32768 passes" \
    bash -c "bash '$TMP/rint64/.claude/bin/docs-check' 2>&1 | grep -q 'routing table ends at byte 32769/9223372036854775807' && ! bash '$TMP/rint64/.claude/bin/docs-check' 2>&1 | grep -q 'expression expected'"
tree rnoreader "$SCRIPT" 'short' 'readme'
mkdir -p "$TMP/rnoreader/.codex" && printf 'project_doc_max_bytes = 65536\n' > "$TMP/rnoreader/.codex/config.toml"
check "a config.toml with no reader beside it fails rather than read the default" fails rnoreader "render_docs.py"

echo "docs-check module features, in a composed tree:"
# stubfeatures <name> <rules-off ids> <withheld paths> [<exit>]: a stand-in for
# .skeleton/features answering `rules-off` and `withheld` (stdin: paths, stdout:
# those withheld) with fixed answers, or failing every call with <exit>.
stubfeatures() {
    cat > "$TMP/$1/.skeleton/features" <<STUB
import sys
if ${4:-0}:
    sys.stderr.write("stub: selection is broken\n"); sys.exit(${4:-0})
cmd = sys.argv[1] if len(sys.argv) > 1 else ""
if cmd == "rules-off":
    print("$2"); sys.exit(0)
if cmd == "withheld":
    held = set("$3".split())
    print("\n".join(p for p in sys.stdin.read().split("\n") if p in held)); sys.exit(0)
sys.stderr.write("stub: unknown subcommand " + cmd + "\n"); sys.exit(1)
STUB
}
NOMARK=$'# Index\n\n## Gate\n'
ledger fnone "$NOMARK" "$LROW"
check "without .skeleton/features, a row with no marker still fails as today" fails fnone "rule alpha: no marker"
ledger foffgone "$NOMARK" "$LROW"; stubfeatures foffgone "alpha" ""
check "a row whose module is off and whose marker is gone passes" passes foffgone
check "…and the pass names how many rules the selection turned off" \
    bash -c "bash '$TMP/foffgone/.claude/bin/docs-check' | grep -qF '1 rule(s) off'"
ledger foffhere "$GOODA" "$LROW"; stubfeatures foffhere "alpha" ""
check "a row whose module is off but whose marker is still present fails" \
    fails foffhere "rule alpha: its module is off in this project, but its marker is still present in AGENTS.md"
ledger foffother "$NOMARK" "$LROW" "beta${TAB}AGENTS.md${TAB}Gate${TAB}core${TAB}always${TAB}-${TAB}-"
stubfeatures foffother "alpha" ""
check "a row of an on module with no marker still fails beside an off one" fails foffother "rule beta: no marker"
ledger fheld "$GOODA" "${LROW/docs\/m.md § Mirror/docs/gone.md § Mirror,docs/m.md § Mirror}"
sed -i.bak "s/${TAB}tool.sh\$/${TAB}gone.sh,tool.sh/" "$TMP/fheld/.skeleton/rules.tsv"
stubfeatures fheld "" "docs/gone.md gone.sh"
check "a mirror and an enforcement file on withheld paths are skipped, not failed" passes fheld
ledger fheldno "$GOODA" "${LROW/docs\/m.md § Mirror/docs/gone.md § Mirror}"
check "…while the same missing mirror fails without .skeleton/features" \
    fails fheldno "rule alpha: mirror docs/gone.md does not exist"
ledger fheldother "$GOODA" "${LROW/docs\/m.md § Mirror/docs/none.md}"
stubfeatures fheldother "" "docs/gone.md"
check "a missing mirror that is not withheld still fails" fails fheldother "rule alpha: mirror docs/none.md does not exist"
RUNX=$'\nRun `bash .claude/skills/x/x.test.sh`.\n'; RUNY=$'\nRun `bash .claude/skills/y/y.test.sh`.\n'
ledger fscript "$GOODA$RUNX" "$LROW"; stubfeatures fscript "" ".claude/skills/x/x.test.sh"
check "a documented script an off module withholds is skipped, not failed" passes fscript
ledger fscriptno "$GOODA$RUNY" "$LROW"; stubfeatures fscriptno "" ".claude/skills/x/x.test.sh"
check "…while a missing documented script it does not withhold still fails" \
    fails fscriptno "documented script does not exist: .claude/skills/y/y.test.sh"
PTR='See `.claude/rules/skeleton-gone.md` § Commands for the rest.'
ledger fptr "$GOODA" "$LROW"; printf '%s' "$PTR" > "$TMP/fptr/docs/p.md"; stubfeatures fptr "" ".claude/rules/skeleton-gone.md"
check "a pointer into a file an off module withholds is skipped, not dangling" passes fptr
ledger fptrno "$GOODA" "$LROW"; printf '%s' "$PTR" > "$TMP/fptrno/docs/p.md"; stubfeatures fptrno "" ""
check "…while the same pointer into a file nothing withholds still dangles (must remain flagged)" \
    fails fptrno "dangling pointer: § Commands for the rest"
# Many pointer rows into missing files cost one `withheld` call, not one each.
ptrfiles() {  # <tree>: three pointer files, two into skeleton-gone.md and one into skeleton-gone2.md
    printf '%s' 'See `.claude/rules/skeleton-gone.md` § Alpha.' > "$TMP/$1/docs/p1.md"
    printf '%s' 'See `.claude/rules/skeleton-gone.md` § Beta.' > "$TMP/$1/docs/p2.md"
    printf '%s' 'See `.claude/rules/skeleton-gone2.md` § Gamma.' > "$TMP/$1/docs/p3.md"
}
ledger fbatch "$GOODA" "$LROW"; ptrfiles fbatch
stubfeatures fbatch "" ".claude/rules/skeleton-gone.md .claude/rules/skeleton-gone2.md"
sed -i.bak 's|^if cmd == "withheld":|if cmd == "withheld":\n    open(sys.argv[0] + ".calls", "a").write("call\\n")|' "$TMP/fbatch/.skeleton/features"
bash "$TMP/fbatch/.claude/bin/docs-check" >/dev/null 2>&1 || true
check "pointer rows into several missing files make one withheld call beside the ledger's" \
    bash -c "[ \"\$(wc -l < '$TMP/fbatch/.skeleton/features.calls')\" -eq 2 ]"
check "…and every pointer row into a withheld path is still skipped" passes fbatch
ledger fbatchmix "$GOODA" "$LROW"; ptrfiles fbatchmix
stubfeatures fbatchmix "" ".claude/rules/skeleton-gone.md"
check "a missing path nothing withholds is still reported beside a withheld one (must remain flagged)" \
    fails fbatchmix "dangling pointer: § Gamma"
ledger fbroken "$GOODA" "$LROW"; stubfeatures fbroken "" "" 1
check "a .skeleton/features that fails is a failure, naming its reason" \
    fails fbroken "features rules-off failed: stub: selection is broken"

# Check 2: a backticked docs/x.md that is missing and withheld is absent by design, in a composed tree only.
GONE=$'See `docs/gone.md` for the rest.\n'
ledger fdocheld "$GOODA" "$LROW"; printf '%s' "$GONE" > "$TMP/fdocheld/docs/p.md"; stubfeatures fdocheld "" "docs/gone.md"
check "a missing doc an off module withholds is skipped by check 2" passes fdocheld
ledger fdocnone "$GOODA" "$LROW"; printf '%s' "$GONE" > "$TMP/fdocnone/docs/p.md"; stubfeatures fdocnone "" ""
check "…while the same missing doc nothing withholds still fails (must remain refused)" \
    fails fdocnone "referenced file does not exist: docs/gone.md"
ledger fdocsrc "$SOURCE_BLOCK"$'\n' "$LROW"; printf '%s' "$GONE" > "$TMP/fdocsrc/docs/p.md"; stubfeatures fdocsrc "" "docs/gone.md"
check "…and in the skeleton's source, with module markers, nothing is skipped" \
    fails fdocsrc "referenced file does not exist: docs/gone.md"
ledger fdocbroken "$GOODA" "$LROW"; printf '%s' "$GONE" > "$TMP/fdocbroken/docs/p.md"; stubfeatures fdocbroken "" "docs/gone.md" 1
check "a features that fails every call skips nothing: the missing doc still fails" \
    fails fdocbroken "referenced file does not exist: docs/gone.md"
ledger fdocmix "$GOODA" "$LROW"; printf '%s' $'See `docs/gone.md` and `docs/other.md`.\n' > "$TMP/fdocmix/docs/p.md"; stubfeatures fdocmix "" "docs/gone.md"
check "a missing doc nothing withholds still fails beside a withheld one (must remain refused)" \
    fails fdocmix "referenced file does not exist: docs/other.md"
ledger fdocptr "$GOODA" "$LROW"; printf '%s' $'See `docs/gone.md`, \xc2\xa7 Alpha.\n' > "$TMP/fdocptr/docs/p.md"; stubfeatures fdocptr "" "docs/gone.md"
check "a pointer into a withheld doc written as the path, a comma, then the section is still dangling (must remain flagged)" \
    fails fdocptr "dangling pointer: § Alpha"
ledger fdocptrq "$GOODA" "$LROW"; printf '%s' $'See `docs/gone.md` \xc2\xa7 Alpha.\n' > "$TMP/fdocptrq/docs/p.md"; stubfeatures fdocptrq "" "docs/gone.md"
check "…while the path-qualified form, no comma, passes" passes fdocptrq
# No missing doc, no call: the batched calls stay at the ledger's one plus check 1's one.
ledger fdoccalls "$GOODA" "$LROW"; stubfeatures fdoccalls "" "docs/gone.md"
sed -i.bak 's|^if cmd == "withheld":|if cmd == "withheld":\n    open(sys.argv[0] + ".calls", "a").write("call\\n")|' "$TMP/fdoccalls/.skeleton/features"
bash "$TMP/fdoccalls/.claude/bin/docs-check" >/dev/null 2>&1 || true
check "a tree with no missing backticked doc asks withheld for none (the ledger's call only, at most)" \
    bash -c "[ \"\$(wc -l < '$TMP/fdoccalls/.skeleton/features.calls')\" -eq 1 ]"

echo "docs-check module markers (check 7, the skeleton's source):"
# catalogue <name> <json>: the tree's .skeleton/catalogue.json.
catalogue() { mkdir -p "$TMP/$1/.skeleton"; printf '%s\n' "$2" > "$TMP/$1/.skeleton/catalogue.json"; }
# srcledger <name> <AGENTS.md text> <row>…: ledger, with the text inside the
# skeleton block, where the source's markers are read.
srcledger() { local n=$1 a=$2; shift 2; ledger "$n" "<!-- skeleton:begin -->"$'\n'"$a<!-- skeleton:end -->"$'\n' "$@"; }
CAT_LOTS='{"version":1,"modules":{"core":{"rules":["beta"]},"lots":{"rules":["alpha"],"active":[]},"terraform":{"rules":[],"active":[".claude/rules/skeleton-a.md"]}}}'
REGION=$'# Index\n\n## Gate\n\n<!-- module:lots -->\nThe rule. <!-- rule:alpha -->\n<!-- /module -->\n'
srcledger mgood "$REGION" "$LROW"; catalogue mgood "$CAT_LOTS"
check "a rule marker inside its catalogue module's region passes" passes mgood
srcledger mgoodoff "$REGION" "$LROW"; catalogue mgoodoff "$CAT_LOTS"; stubfeatures mgoodoff "alpha" ""
check "…even with that module off: the source holds every module, the filter is for composed trees" passes mgoodoff
srcledger mwrong "${REGION/module:lots/module:codex}" "$LROW"; catalogue mwrong "$CAT_LOTS"
check "a rule marker in another module's region fails, naming both" \
    fails mwrong "rule alpha: marker sits in module region 'codex', the catalogue lists it under 'lots'"
srcledger muntag $'# Index\n\n<!-- module:lots -->\nx\n<!-- /module -->\n\n## Gate\n\nThe rule. <!-- rule:alpha -->\n' "$LROW"
catalogue muntag "$CAT_LOTS"
check "a rule marker outside any region, listed under a module, fails" \
    fails muntag "rule alpha: marker sits in no module region, the catalogue lists it under 'lots'"
srcledger mstray "$REGION" "$LROW"; catalogue mstray '{"version":1,"modules":{"core":{"rules":[]},"lots":{"rules":[]}}}'
check "a rule marker in a region, listed under no module, fails" \
    fails mstray "rule alpha: marker sits in module region 'lots', the catalogue lists it under no module"
srcledger mcore $'# Index\n\n<!-- module:lots -->\nx\n<!-- /module -->\n\n## Gate\n\nThe rule. <!-- rule:beta -->\n' \
    "${LROW/alpha/beta}"
catalogue mcore "$CAT_LOTS"
check "a rule listed under core sits untagged and passes" passes mcore
srcledger mtag $'# Index\n\n## Gate\n\nThe rule. <!-- rule:alpha --> <!-- module:lots -->\n' "$LROW"
catalogue mtag "$CAT_LOTS"
check "a rule marker on a line tagged with its module passes" passes mtag
srcledger mtagwrong $'# Index\n\n## Gate\n\nThe rule. <!-- rule:alpha --> <!-- module:codex -->\n' "$LROW"
catalogue mtagwrong "$CAT_LOTS"
check "a rule marker on a line tagged with another module fails" \
    fails mtagwrong "rule alpha: marker sits in module region 'codex', the catalogue lists it under 'lots'"
srcledger mnocat "$REGION" "$LROW"
check "module markers without .skeleton/catalogue.json fail" \
    fails mnocat "module markers exist in AGENTS.md but .skeleton/catalogue.json is missing"
srcledger mbadcat "$REGION" "$LROW"; catalogue mbadcat '{"modules": '
check "an unreadable catalogue fails, naming it" fails mbadcat ".skeleton/catalogue.json"
srcledger mfenced $'# Index\n\n## Gate\n\n```\n<!-- module:lots -->\n```\n\nThe rule. <!-- rule:alpha -->\n' "$LROW"
check "a module marker inside a code fence does not make a source tree" passes mfenced
# agentsblock <name> <exit>: a stand-in .skeleton/agents-block whose check exits <exit>.
agentsblock() {
    printf '#!/bin/sh\n[ "$1" = compose ] && { for a; do f=$a; done; sed -n "/^<!-- skeleton:begin/,/^<!-- skeleton:end/p" "$f"; exit 0; }\n[ "$1" = check ] || exit 9\necho "agents-block: region opened at line 5 never closed"\nexit %s\n' "$2" \
        > "$TMP/$1/.skeleton/agents-block"
    chmod +x "$TMP/$1/.skeleton/agents-block"
}
srcledger mgram "$REGION" "$LROW"; catalogue mgram "$CAT_LOTS"; agentsblock mgram 1
check "a region grammar error reported by .skeleton/agents-block check fails, with its words" \
    fails mgram "region opened at line 5 never closed"
srcledger mgramok "$REGION" "$LROW"; catalogue mgramok "$CAT_LOTS"; agentsblock mgramok 0
check "…and a grammar it accepts passes" passes mgramok
# A source tree whose routing table names a path rule that is a module's active file.
mroute() {  # <name> <row>
    routed "$1" "$ROUTE$2"$'\n'"$REGION$END" skeleton-a.md "$GOODFM"
    mkdir -p "$TMP/$1/.skeleton"
    printf '%s\n%s\n' "$LHEAD" "${LROW/docs\/m.md § Mirror/-}" > "$TMP/$1/.skeleton/rules.tsv"
    : > "$TMP/$1/tool.sh"; catalogue "$1" "$CAT_LOTS"
}
mroute mrouteno "$ROW_A"
check "the routing row of a module's path rule without that module's line tag fails" \
    fails mrouteno "routing row for .claude/rules/skeleton-a.md needs the line tag <!-- module:terraform -->"
mroute mrouteok "${ROW_A%$'\n'} <!-- module:terraform -->"$'\n'
check "…and with it passes" passes mrouteok
# A template copy after its sync: § Project, outside the block, keeps the
# source's line tags; the block is composed. A composed tree, never the source.
ledger mcopy $'# AGENTS.md\n\n## Project\n\n- **Per-lot overrides**: `<…>` <!-- module:lots -->\n\n<!-- skeleton:begin -->\n# Index\n\n## Gate\n<!-- skeleton:end -->\n' "$LROW"
stubfeatures mcopy "alpha" ""
check "a § Project line tag outside the block leaves a composed tree composed, filtered by its selection" passes mcopy
# A misspelled slug, in a region holding no rule marker: the real agents-block,
# given the catalogue, refuses it.
srcledger mtypo "$REGION"$'\n<!-- module:lotz -->\nNo rule here.\n<!-- /module -->\n' "$LROW"; catalogue mtypo "$CAT_LOTS"
cp "$HERE/../../.skeleton/agents-block" "$TMP/mtypo/.skeleton/agents-block"
check "a region naming a module the catalogue lacks fails, naming it" fails mtypo "module \`lotz\` is not in the catalogue"
mroute mroutewrong "${ROW_A%$'\n'} <!-- module:lots -->"$'\n'
check "…and with another module's tag fails" \
    fails mroutewrong "routing row for .claude/rules/skeleton-a.md needs the line tag <!-- module:terraform -->"
mroute mrouteprefix "$ROW_A"
catalogue mrouteprefix '{"version":1,"modules":{"lots":{"rules":["alpha"]},"guards":{"rules":[],"active":[".claude/rules/"]}}}'
check "a trailing-slash active entry claims the paths under it" \
    fails mrouteprefix "routing row for .claude/rules/skeleton-a.md needs the line tag <!-- module:guards -->"

echo "docs-check AGENTS.md budgets (the skeleton's source):"
# The skeleton's source: the block is sized as composed with every catalogue slug.
# stubcompose <name> <exit> <bytes>: compose prints <bytes> bytes, or fails with <exit>.
stubcompose() {
    cat > "$TMP/$1/.skeleton/agents-block" <<STUB
#!/bin/sh
case "\$1" in
    check) exit 0 ;;
    compose)
        echo "\$*" > "\$0.args"
        if [ $2 -ne 0 ]; then echo "agents-block: stub compose broke" >&2; exit $2; fi
        head -c $3 /dev/zero | tr '\\0' x ;;
    *) exit 9 ;;
esac
STUB
    chmod +x "$TMP/$1/.skeleton/agents-block"
}
srccomposed() {  # <name> <exit> <composed bytes>
    srcledger "$1" "$REGION" "$LROW"; catalogue "$1" "$CAT_LOTS"; stubcompose "$1" "$2" "$3"
}
srccomposed sblockok 0 16000
check "a source tree whose all-on composition is exactly BLOCK_MAX passes" passes sblockok
check "…and compose was asked for every catalogue slug" \
    bash -c "grep -q -- '--features core lots terraform' '$TMP/sblockok/.skeleton/agents-block.args'"
srccomposed sblockover 0 16001
check "…one byte over fails, naming BLOCK_MAX and the composed bytes" \
    fails sblockover "the skeleton block is 16001 bytes, over the BLOCK_MAX budget of 16000"
srccomposed scompfail 3 10
check "a compose failure fails closed, with its words" \
    fails scompfail "agents-block compose failed, so the all-on block cannot be sized: agents-block: stub compose broke"
srcledger scompnone "$REGION" "$LROW"; catalogue scompnone "$CAT_LOTS"; : > "$TMP/scompnone/.nostub"
check "a source tree with no .skeleton/agents-block fails closed" \
    fails scompnone "cannot compose the all-on block to size it"

echo "docs-check pointers in a project:"
# ptree <name> <manifest text or -> <AGENTS.md text> <README.md text> [nolock|nogit]:
# a synced project — a git tree with a .skeleton/lock, the helper the check
# asks (owned-files) and, unless -, a manifest; every file staged, as
# owned-files lists from git. `nolock`: no lock, as the skeleton or an
# unsynced template copy; `nogit`: a lock, but no git repository.
PLOCK=$'# Written by .skeleton/sync\nsource 0\n0:- AGENTS.md#skeleton'
ptree() {
    tree "$1" "$SCRIPT" "$3" "$4"
    mkdir -p "$TMP/$1/.github/scripts" "$TMP/$1/.skeleton" "$TMP/$1/docs"
    cp "$HERE/../../.github/scripts/owned-files" "$TMP/$1/.github/scripts/"
    [ "$2" = - ] || printf '%s\n' "$2" > "$TMP/$1/.skeleton/manifest"
    [ "${5:-}" = nolock ] || printf '%s\n' "$PLOCK" > "$TMP/$1/.skeleton/lock"
    [ "${5:-}" = nogit ] || git -C "$TMP/$1" init -q
}
stage() { git -C "$TMP/$1" add -A; }
PMANIFEST=$'owned .github/scripts/\nowned docs/guide.md\nseeded Makefile'
PAGENTS=$'# AGENTS.md\n\n## Project\n\nOur notes: § Q.\n\n<!-- skeleton:begin -->\n## Gate\n\nSee § Gate.\n<!-- skeleton:end -->'
# The project's own convention: `§ Q` points at `## Q. Quality`, which the
# check's prefix match never reads as that heading.
PREADME=$'# Readme\n\n## Q. Quality\n\nSee `docs/mine.md` § Missing here.\n\nAnd § Q.'
ptree pown "$PMANIFEST" "$PAGENTS" "$PREADME"
printf '# Mine\n\n## Present\n' > "$TMP/pown/docs/mine.md"
printf '# Guide\n\nSee § Gate.\n' > "$TMP/pown/docs/guide.md"; stage pown
check "in a project, its own docs' dangling bare and path-qualified pointers pass" passes pown
check "…and § Project's own dangling pointer in AGENTS.md passes" \
    bash -c "bash '$TMP/pown/.claude/bin/docs-check' | grep -q 'pointers, paths and scripts all resolve'"
check "…and the check says it narrowed, for a synced project" \
    bash -c "bash '$TMP/pown/.claude/bin/docs-check' | grep -qF 'a synced project (.skeleton/lock): § pointers are judged in skeleton-owned files and AGENTS.md'\''s block only'"
ptree powned "$PMANIFEST" "$PAGENTS" $'# Readme'
printf '# Guide\n\nSee § Nowhere owned.\n' > "$TMP/powned/docs/guide.md"; stage powned
check "an owned doc's dangling pointer still fails" fails powned "dangling pointer: § Nowhere owned"
ptree plock "$PMANIFEST" "$PAGENTS" $'# Readme'
printf '# Guide\n\nSee § Nowhere locked.\n' > "$TMP/plock/docs/guide.md"; stage plock
check "…even where a trimmed lock leaves it out: the manifest decides, not the lock" fails plock "dangling pointer: § Nowhere locked"
ptree pqowned "$PMANIFEST" "$PAGENTS" $'# Readme'
printf '# Mine\n\n## Present\n' > "$TMP/pqowned/docs/mine.md"
printf '# Guide\n\nSee `docs/mine.md` § Absent there.\n' > "$TMP/pqowned/docs/guide.md"; stage pqowned
check "…and an owned doc's dangling path-qualified pointer too" fails pqowned "pointer not in docs/mine.md: § Absent there"
ptree pblock "$PMANIFEST" "${PAGENTS/See § Gate./See § Gate and § Nowhere blocked.}" $'# Readme'
printf '# Guide\n' > "$TMP/pblock/docs/guide.md"; stage pblock
check "a dangling pointer inside AGENTS.md's block still fails" fails pblock "dangling pointer: § Nowhere blocked"
ptree pinto "$PMANIFEST" "$PAGENTS" "$PREADME"
printf '# Mine\n' > "$TMP/pinto/docs/mine.md"
printf '# Guide\n\nSee § Q. Quality for ours.\n' > "$TMP/pinto/docs/guide.md"; stage pinto
check "an owned pointer into a project heading resolves (must remain allowed)" passes pinto
ptree pnoman - "$PAGENTS" "$PREADME"; stage pnoman
check "with no manifest, the project's pointers are judged again" fails pnoman "dangling pointer: § Q"
check "…and the check says it judged every file" \
    bash -c "bash '$TMP/pnoman/.claude/bin/docs-check' | grep -q 'no .skeleton/manifest, so the § pointers of every scanned file are judged'"
ptree pnogit "$PMANIFEST" "$PAGENTS" "$PREADME" nogit
printf '# Mine\n' > "$TMP/pnogit/docs/mine.md"; printf '# Guide\n' > "$TMP/pnogit/docs/guide.md"
check "with a lock but owned files that cannot be listed (no git), the project's pointers fail closed" \
    fails pnogit "dangling pointer: § Q"
check "…and the check says it could not list them" \
    bash -c "bash '$TMP/pnogit/.claude/bin/docs-check' | grep -q 'the owned files could not be listed (.*), so the § pointers of every scanned file are judged'"
# No lock: the skeleton, or a template copy never synced — whatever its remote
# (a fork, a local clone, an `upstream` remote), every file is judged.
ptree pskel "$PMANIFEST" "$PAGENTS" $'# Readme' nolock
printf '# Guide\n' > "$TMP/pskel/docs/guide.md"; stage pskel
git -C "$TMP/pskel" remote add origin git@github.com:someone/oss-skeleton-fork.git
check "with no lock and a non-canonical origin, AGENTS.md is judged whole, § Project included" fails pskel "dangling pointer: § Q"
check "…saying nothing of a narrowed scope" \
    bash -c "! bash '$TMP/pskel/.claude/bin/docs-check' | grep -q 'synced project'"
ptree pskelown "$PMANIFEST" "$PAGENTS" "$PREADME" nolock
printf '# Mine\n' > "$TMP/pskelown/docs/mine.md"; printf '# Guide\n' > "$TMP/pskelown/docs/guide.md"; stage pskelown
git -C "$TMP/pskelown" remote add upstream /some/local/oss-skeleton
check "…and so is README's dangling pointer, owned or not" fails pskelown "pointer not in docs/mine.md: § Missing here"

echo "docs-check unattended-run line (every skeleton-owned SKILL.md says what an unattended run does):"
UMANIFEST=$'owned .github/scripts/\nowned .claude/skills/ask/\nowned .agents/skills/ask/'
UNATT='**Unattended run:** a run never starts it; stop and say it needs an attended session.'
UDESC='Asks. Attended sessions only, an unattended run never starts it.'
# usk <name> <skill path> <description> <text before the first ##> <text after> [nolock]: a synced
# project (a lock and a stand-in manifest owning the `ask` skills) holding one skill.
usk() {
    ptree "$1" "$UMANIFEST" "$PAGENTS" $'# Readme' "${6:-}"
    mkdir -p "$TMP/$1/$(dirname "$2")"
    printf -- '---\nname: ask\ndescription: %s\n---\n\n# Ask\n\n%s\n\n## Step\n\n%s\n' "$3" "$4" "$5" > "$TMP/$1/$2"
    stage "$1"
}
ASK=.claude/skills/ask/SKILL.md; ADAPT=.agents/skills/ask/SKILL.md
usk uok $ASK "$UDESC" "$UNATT" 'Ask with AskUserQuestion.'
check "an owned skill with the line and the description clause passes" passes uok
usk unone $ASK "$UDESC" "Intro." 'Run the gate, then commit and push.'
check "an owned skill with no line fails, even one that waits on nothing (the rule has no keyword)" fails unone "Unattended run:** line"
usk ulate $ASK "$UDESC" "Intro." "Ask with AskUserQuestion. $UNATT"
check "the line placed after the first ## heading is not the line" fails ulate "Unattended run:** line"
usk ufront $ASK "$UDESC **Unattended run:** x" "Intro." 'Step.'
check "the line inside the frontmatter is not the line" fails ufront "Unattended run:** line"
usk udesc $ASK "Asks, and never says it is for attended sessions." "$UNATT" 'Step.'
check "an owned skill whose description lacks 'unattended run' fails" fails udesc "description does not say"
usk ucase $ASK "Asks. Attended only, an Unattended Run never starts it." "$UNATT" 'Step.'
check "…while the clause in another case passes (must remain allowed)" passes ucase
usk uadapt $ADAPT "$UDESC" "Intro." 'Step.'
check "an owned Codex adapter with no line fails" fails uadapt ".agents/skills/ask/SKILL.md has no"
usk uadaptok $ADAPT "$UDESC" "$UNATT" 'Step.'
check "…and one with the line passes" passes uadaptok
usk uproj .claude/skills/deploy/SKILL.md "Deploys." "Intro." 'Ask with AskUserQuestion.'
check "a project's own skill (not in the manifest) with no line passes (must remain allowed)" passes uproj
usk uproj2 .claude/skills/deploy/SKILL.md "Deploys." "Intro." 'Ask with AskUserQuestion.' nolock
printf '# AGENTS.md\n' > "$TMP/uproj2/AGENTS.md"; stage uproj2  # no lock: AGENTS.md is judged whole, so no dangling § Q
check "…also in a template copy with no lock yet" passes uproj2
usk ulist $ASK "$UDESC" "$UNATT" 'Step.'
rm "$TMP/ulist/.skeleton/manifest"; printf '# AGENTS.md\n' > "$TMP/ulist/AGENTS.md"  # no dangling § Q: only the listing may fail
check "with the manifest gone the listing failure is reported, not read as a pass" \
    fails ulist "the owned files could not be listed"
usk unolist $ASK "$UDESC" "$UNATT" 'Step.' ; rm -rf "$TMP/unolist/.git"; printf '# AGENTS.md\n' > "$TMP/unolist/AGENTS.md"
check "…and with no git to list from" fails unolist "the owned files could not be listed"

pad() { python3 -c 'import sys; b=sys.argv[1]; print(b + " " + "x" * (int(sys.argv[2]) - len(b) - 1))' "$UDESC" "$1"; }  # a description of exactly <n> characters
usk ulong $ASK "$(pad 1025)" "$UNATT" 'Step.'
check "a skill description of 1025 characters fails, naming the file and the length" fails ulong ".claude/skills/ask/SKILL.md: its description is 1025 characters"
usk uexact $ASK "$(pad 1024)" "$UNATT" 'Step.'
check "…while exactly 1024 passes (must remain allowed)" passes uexact
usk ufold $ASK "x" "$UNATT" 'Step.'
python3 - "$TMP/ufold/$ASK" "$UDESC" <<'PY'
import sys
half = "y" * 600
text = "---\nname: ask\ndescription: >\n  %s\n  %s %s\n---\n\n# Ask\n\n**Unattended run:** x\n\n## Step\n" % (sys.argv[2], half, half)
open(sys.argv[1], "w").write(text)
PY
stage ufold
check "a folded description is measured joined as Claude Code reads it, so 1200 characters over two lines fails" fails ufold "its description is"
# udf <name> <plain|quoted|folded|plainc|plaincolon|plainhash> <n>: a description of exactly <n> decoded characters, in that YAML form.
udf() {
    usk "$1" $ASK x "$UNATT" 'Step.'
    python3 - "$TMP/$1/$ASK" "$2" "$3" "$UDESC" <<'PY'
import sys
path, form, n, base = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
text = base + " " + "x" * (n - len(base) - 1)
if form == "plaincolon":
    text = "a: " + text[3:]
elif form == "plainhash":
    text = "a #" + text[3:]
elif form == "plainc":
    text = "a:b " + text[4:]
if form in ("esc", "single"):  # the last decoded characters are é written \u00e9, or apostrophes written ''
    k = 40 if n > 400 else n - 70  # a short escaped description is nearly all escapes: raw text over 1024
    text = text[:-k] + ("\u00e9" if form == "esc" else "'") * k
value = {"quoted": '"%s"' % text, "folded": ">-\n  " + text,
         "esc": '"%s"' % text.replace("\u00e9", "\\u00e9"), "single": "'%s'" % text.replace("'", "''")}.get(form, text)
open(path, "w").write("---\nname: ask\ndescription: %s\n---\n\n# Ask\n\n**Unattended run:** x\n\n## Step\n" % value)
PY
    stage "$1"
}
udf uplain1024 plain 1024; udf uquote1024 quoted 1024; udf ufold1024 folded 1024
check "exactly 1024 decoded characters as a plain scalar passes" passes uplain1024
check "…as a double-quoted scalar passes (its quotes are not counted)" passes uquote1024
check "…as a >- folded block passes (its leading newline is not counted)" passes ufold1024
udf uplain1025 plain 1025; udf uquote1025 quoted 1025; udf ufold1025 folded 1025
check "1025 as a plain scalar fails" fails uplain1025 "its description is 1025 characters"
check "1025 as a double-quoted scalar fails" fails uquote1025 "its description is 1025 characters"
check "1025 as a >- folded block fails" fails ufold1025 "its description is 1025 characters"
udf uesc207 esc 207; udf uesc1024 esc 1024; udf uesc1025 esc 1025; udf usingle1024 single 1024; udf usingle1025 single 1025
check "a 207-decoded-character double-quoted description of é escapes passes (its raw text is far longer)" passes uesc207
check "…an escaped description of exactly 1024 decoded characters passes" passes uesc1024
check "…and one of 1025 decoded characters fails" fails uesc1025 "its description is 1025 characters"
check "a single-quoted description with '' escapes passes at exactly 1024 decoded characters" passes usingle1024
check "…and fails at 1025" fails usingle1025 "its description is 1025 characters"
udf uyamlcolon plaincolon 300; udf uyamlhash plainhash 300
check "a plain description containing ': ' fails, as invalid YAML" fails uyamlcolon "not valid YAML"
check "a plain description containing ' #' fails, saying YAML reads the rest as a comment" \
    fails uyamlhash "has ' #', which YAML reads as a comment: the rest is dropped"
udf uyamlq quoted 300; sed -i.bak 's/^description: "Asks\./description: "a: Asks./' "$TMP/uyamlq/$ASK"; stage uyamlq
check "…the same text in double quotes passes" passes uyamlq
udf uyamlf folded 300; sed -i.bak 's/^  Asks\./  a: Asks./' "$TMP/uyamlf/$ASK"; stage uyamlf
check "…the same text as a > folded block passes" passes uyamlf
udf uyamlnc plainc 300
check "a plain description with a colon not followed by a space passes (must remain allowed)" passes uyamlnc
# Mutants of the reader, each applied to a scratch copy of every fixture tree above: one fixture
# must change its verdict, or the fixtures do not hold that line of the reader.
UFIX="uesc207:pass uesc1024:pass uesc1025:fail usingle1024:pass usingle1025:fail uplain1024:pass uquote1024:pass ufold1024:pass uplain1025:fail uquote1025:fail ufold1025:fail uyamlcolon:fail uyamlhash:fail uyamlq:pass uyamlf:pass uyamlnc:pass ulong:fail uexact:pass ufold:fail uok:pass unone:fail ulate:fail ufront:fail udesc:fail ucase:pass uadapt:fail uadaptok:pass uproj:pass uproj2:pass ulist:fail unolist:fail"
mutant_killed() {  # <label> <old text> <new text>
    rm -f "$TMP/mutant.py"  # never reuse the last mutant
    python3 - "$HERE/instruction-sizes.py" "$TMP/mutant.py" "$2" "$3" <<'PY' || return 1
import sys
src = open(sys.argv[1]).read()
assert sys.argv[3] in src, "mutation target not found"
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PY
    local entry name want got changed=0
    for entry in $UFIX; do
        name=${entry%%:*}; want=${entry##*:}
        rm -rf "$TMP/mut_$name"; cp -R "$TMP/$name" "$TMP/mut_$name"
        cp "$TMP/mutant.py" "$TMP/mut_$name/.claude/bin/instruction-sizes.py"
        if bash "$TMP/mut_$name/.claude/bin/docs-check" >/dev/null 2>&1; then got=pass; else got=fail; fi
        [ "$got" = "$want" ] || changed=1
    done
    [ "$changed" -eq 1 ]
}
check "mutant: the manifest filter removed is caught" mutant_killed m1 'return [rel for rel in found if rel in owned]' 'return found'
check "mutant: the case-insensitive description match dropped is caught" mutant_killed m2 'in text.lower()' 'in text'
check "mutant: the line accepted in the frontmatter is caught" mutant_killed m3 'body.partition("\n## ")[0]' 'read(rel).partition("\n## ")[0]'
check "mutant: a listing failure that judges nothing and says nothing is caught" mutant_killed m4 'problem("unattended-list",' '(lambda *a: 0)("unattended-list",'
check "mutant: the Codex adapters not scanned is caught" mutant_killed m5 'SKILL_GLOBS = (".claude/skills", ".agents/skills")' 'SKILL_GLOBS = (".claude/skills",)'
check "mutant: the double-quoted decode removed is caught" mutant_killed m8 'json.loads(text)' 'text[1:-1]'
check "mutant: the length limit raised to 2000 is caught" mutant_killed m7 'DESC_MAX = 1024' 'DESC_MAX = 2000'

# --- a synced project: the skeleton's suites are absent by design ---------------
# Only a path the skeleton itself cites is exempt: a self-test named in a skeleton-owned file, or an
# enforcement or mirror file of the skeleton's own ledger. A project's own reference stays judged.
echo "docs-check skeleton-only paths in a synced tree:"
SKMAN=$'skeleton-only *.test.sh\nskeleton-only .skeleton/render-fixtures/\nowned docs/\nowned .skeleton/rules.tsv\n'
synced() {  # <name> <owned doc text> <README text>: a git tree with a lock, the manifest and docs/owned.md owned
    tree "$1" "$SCRIPT" $'# Index\n' "$3"
    mkdir -p "$TMP/$1/.skeleton" "$TMP/$1/docs" "$TMP/$1/.github/scripts"
    cp "$HERE/../../.github/scripts/owned-files" "$TMP/$1/.github/scripts/"
    printf 'source %s\n0 docs/owned.md\n' "$(printf '0%.0s' $(seq 40))" > "$TMP/$1/.skeleton/lock"
    printf '%s' "$SKMAN" > "$TMP/$1/.skeleton/manifest"
    printf '%s\n' "$2" > "$TMP/$1/docs/owned.md"
    : > "$TMP/$1/.skeleton/rules.tsv"
    ( cd "$TMP/$1" && git init -q && git add -A && git -c user.name=t -c user.email=t@t commit -qm x ) >/dev/null 2>&1
}
CITE=$'Run `bash .githooks/protected-branches.test.sh` to check.'
synced syn_ok "$CITE" 'plain'
check "a self-test an owned file cites, the manifest marks skeleton-only and the tree lacks, passes in a synced tree" passes syn_ok
synced syn_own 'plain' "$CITE"
check "…while the project's own README citing it still fails (must remain refused)" \
    fails syn_own "documented script does not exist: .githooks/protected-branches.test.sh"
synced syn_typo 'plain' $'Run `bash .githooks/protected-branchs.test.sh` to check.'
check "…and so does a project's own misspelled suite (must remain refused)" \
    fails syn_typo "documented script does not exist: .githooks/protected-branchs.test.sh"
synced syn_both "$CITE" "$CITE"
check "…while one the skeleton also cites passes even where the project repeats it (known upstream)" passes syn_both
tree syn_nolock "$SCRIPT" $'# Index\n' "$CITE"
mkdir -p "$TMP/syn_nolock/.skeleton"; printf '%s' "$SKMAN" > "$TMP/syn_nolock/.skeleton/manifest"
check "…and without a lock the same path still fails (must remain refused)" \
    fails syn_nolock "documented script does not exist: .githooks/protected-branches.test.sh"
synced syn_owned $'Run `bash .claude/bin/absent-tool` to check.' 'plain'
check "…and a missing script the manifest does not mark skeleton-only still fails (must remain refused)" \
    fails syn_owned "documented script does not exist: .claude/bin/absent-tool"
synced syn_lenf 'plain' 'plain'
printf '%s\n' "$GOODA" > "$TMP/syn_lenf/AGENTS.md"
mkdir -p "$TMP/syn_lenf/docs"; printf '## Mirror\n' > "$TMP/syn_lenf/docs/m.md"
printf '%s\n%s\n' "$LHEAD" "${LROW/tool.sh/.skeleton/render-fixtures/case.json,x.test.sh}" > "$TMP/syn_lenf/.skeleton/rules.tsv"
check "an enforcement file of the skeleton's ledger under a skeleton-only prefix or glob passes in a synced tree" passes syn_lenf
printf '%s\n%s\n' "$LHEAD" "${LROW/tool.sh/gone.sh}" > "$TMP/syn_lenf/.skeleton/rules.tsv"
check "…while one the manifest does not name still fails (must remain refused)" \
    fails syn_lenf "rule alpha: enforcement gone.sh does not exist"
printf '%s\n' "$LHEAD" > "$TMP/syn_lenf/.skeleton/rules.tsv"
printf '%s\n%s\n' "$LHEAD" "${LROW/tool.sh/x.test.sh}" > "$TMP/syn_lenf/.skeleton/rules.project.tsv"
check "…and the project's own ledger naming such a path is not exempt (must remain refused)" \
    fails syn_lenf "rule alpha: enforcement x.test.sh does not exist"

# A scanned file the reader cannot open is a failure naming it, never a skipped one.
tree ptr_ok "$SCRIPT" $'# Index\n\nSee § Index.\n' 'readme'
check "a readable file with a valid pointer passes" passes ptr_ok
tree ptr_noreadme "$SCRIPT" $'# Index\n\nSee § Index.\n' 'readme'; rm "$TMP/ptr_noreadme/README.md"
check "a project with an AGENTS.md and no README.md passes (must remain allowed)" passes ptr_noreadme
if [ "$(id -u)" -ne 0 ]; then   # root reads a mode-000 file
    tree ptr_unread "$SCRIPT" $'# Index\n\nSee § Index.\n' 'readme'
    chmod 000 "$TMP/ptr_unread/README.md"
    check "an unreadable scanned file fails and is named" \
        fails ptr_unread "cannot read README.md"
    chmod 644 "$TMP/ptr_unread/README.md"
fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
