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
mkdir -p "$TMP/nestedagents/sub" && printf '## Nested only\n' > "$TMP/nestedagents/sub/AGENTS.md"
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
check "a row without seven fields fails" fails lfields "needs 7 fields"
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
mkdir -p "$TMP/gtracked/sub" && printf '## Only nested\n' > "$TMP/gtracked/sub/AGENTS.md"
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
printf '## Fallback nested\n' > "$TMP/fworkt/sub/AGENTS.md"
printf 'See § Fallback nested.\n' > "$TMP/fworkt/README.md"
check "outside git, the find fallback prunes worktrees/ and vendor/ and scans the rest" passes fworkt
tree dedup "$SCRIPT" $'# Index\n' 'plain'
mkdir -p "$TMP/dedup/docs" "$TMP/dedup/.skeleton"
printf '## Gate\n\nThe rule. <!-- rule:alpha -->\n' > "$TMP/dedup/docs/AGENTS.md"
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
check "a routing table ending exactly at byte 32768 passes" passes rat
routed rpast "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
check "a routing table ending at byte 32769 fails, naming the offset" \
    fails rpast "ends at byte 32769 of AGENTS.md, past the 32768 Codex reads"
check "…and names the fix" fails rpast "Shrink § Project above the skeleton block, or raise project_doc_max_bytes"
routed rraised "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
mkdir -p "$TMP/rraised/.codex" && printf 'model = "m"\nproject_doc_max_bytes = 65536\n' > "$TMP/rraised/.codex/config.toml"
check "…while a raised project_doc_max_bytes in .codex/config.toml lets it pass" passes rraised
routed rtable "$(pad $((32769 - HEAD_LEN)))"$'\n'"$ROUTE${ROW_A%$'\n'}" skeleton-a.md "$GOODFM"
mkdir -p "$TMP/rtable/.codex" && printf 'model = "m"\n[profiles.x]\nproject_doc_max_bytes = 65536\n' > "$TMP/rtable/.codex/config.toml"
check "…but a project_doc_max_bytes inside a [table] is not the top-level one" \
    fails rtable "ends at byte 32769 of AGENTS.md, past the 32768 Codex reads"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
