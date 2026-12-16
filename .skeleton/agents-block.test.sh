#!/usr/bin/env bash
# Self-check for .skeleton/agents-block. Run: bash .skeleton/agents-block.test.sh
#
# Hermetic: every input is a fixture AGENTS file written under mktemp here,
# except the last cases, which run the skeleton's own AGENTS.md through it.
set -u
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELPER=$ROOT/.skeleton/agents-block
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}
# run <args…> — stdout in $TMP/out, stderr in $TMP/err, exit status in $rc.
run() { python3 -I "$HELPER" "$@" > "$TMP/out" 2> "$TMP/err"; rc=$?; }
has() { grep -qxF -- "$1" "$TMP/out"; }
lacks() { ! grep -qF -- "$1" "$TMP/out"; }
STUB_X='Off in this project: module `x` is deselected in .skeleton/project.json (docs/sync.md § Modules).'
STUB_A='Off in this project: module `a` is deselected in .skeleton/project.json (docs/sync.md § Modules).'

echo "skeleton agents-block"

check "the helper exists and is executable" '[ -x "$HELPER" ]'

# The block as .skeleton/sync's block() prints it: the marker lines and
# everything between them.
block_of() { awk 'index($0, "<!-- skeleton:begin") == 1 { on = 1 } on { print } index($0, "<!-- skeleton:end") == 1 { on = 0 }' "$1"; }

cat > "$TMP/plain" <<'EOF'
# AGENTS.md

## Project

- **Stack**: `<language>`

<!-- skeleton:begin — oss-skeleton's -->
## Rules

Always branch. <!-- rule:no-commit-on-main -->

```bash
# not a heading
```
<!-- skeleton:end -->

## After the block
EOF

run compose --features "x y" "$TMP/plain"
check "a file with no module markers composes byte-identical to its block (must remain allowed)" \
    '[ $rc -eq 0 ] && block_of "$TMP/plain" | cmp -s - "$TMP/out"'
run check "$TMP/plain"
check "and checks clean" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'
printf '# T\n<!-- skeleton:begin -->\nlast\n<!-- skeleton:end -->' > "$TMP/nonl"
run compose --features "" "$TMP/nonl"
check "an end marker with no final newline gets one, as block() prints it" \
    '[ $rc -eq 0 ] && block_of "$TMP/nonl" | cmp -s - "$TMP/out"'
printf '# T\r\n<!-- skeleton:begin -->\r\n## H\r\n<!-- skeleton:end -->\r\n' > "$TMP/crlf"
run compose --features "" "$TMP/crlf"
check "CRLF line endings are kept as they are" '[ $rc -eq 0 ] && block_of "$TMP/crlf" | cmp -s - "$TMP/out"'

cat > "$TMP/alt" <<'EOF'
# AGENTS.md

## Project

- **Stack**: `<language>`
- **Lot overrides**: `<PORT>` <!-- module:x -->
- **Without x**: `<none>` <!-- module:!x -->

<!-- skeleton:begin -->
## Always

Core text. <!-- rule:core-rule -->
<!-- module:x -->
## Review

With x. <!-- rule:x-rule -->
<!-- /module -->
<!-- module:!x -->
## Review

Without x.
<!-- /module -->
<!-- module:a+!b -->
### Both

a on and b off.
<!-- /module -->
| Tree | Rules |
| ---- | ----- |
| `terraform/` | the terraform rules | <!-- module:x -->
| `.github/` | the github rules |
<!-- skeleton:end -->
EOF

run compose --features "x a" "$TMP/alt"
check "x on: the x alternate is kept, the !x one dropped" \
    '[ $rc -eq 0 ] && has "With x. <!-- rule:x-rule -->" && lacks "Without x."'
check "a+!b with a on and b off is kept" 'has "a on and b off."'
check "a tagged line whose tag is true is kept, its tag stripped" 'has "| \`terraform/\` | the terraform rules |"'
check "every module marker is stripped" 'lacks "module:" && lacks "/module"'
check "rule markers are kept" 'has "Core text. <!-- rule:core-rule -->"'
check "the heading the kept alternate carries appears once, with no stub" \
    '[ "$(grep -cxF "## Review" "$TMP/out")" = 1 ] && lacks "Off in this project"'

run compose --features "a" "$TMP/alt"
check "x off: the !x alternate is kept, the x one dropped" \
    '[ $rc -eq 0 ] && has "Without x." && lacks "With x." && lacks "x-rule"'
check "and its heading, carried by the kept alternate, gets no stub" \
    '[ "$(grep -cxF "## Review" "$TMP/out")" = 1 ] && lacks "module \`x\`"'
check "a tagged line whose tag is false is dropped" 'lacks "terraform rules" && has "| \`.github/\` | the github rules |"'
run compose --features "x a b" "$TMP/alt"
check "a+!b with a and b on drops a heading only an on module rules out — refused, a stub would be false" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "### Both" "$TMP/err"'

run compose --features "x" "$TMP/alt"
check "a+!b with a off: its heading becomes the heading plus the stub naming a" \
    '[ $rc -eq 0 ] && has "### Both" && has "$STUB_A" && lacks "a on and b off."'
check "the stub follows its heading after one blank line" \
    'grep -A2 -xF "### Both" "$TMP/out" | sed -n 3p | grep -qxF "$STUB_A"'

cat > "$TMP/stub" <<'EOF'
# T
<!-- skeleton:begin -->
## Before

See § Codex.

<!-- module:x -->
## Codex `[Claude Code]`

Codex text.

```bash
# a comment, not a heading
```

### Plan challenge

More.
<!-- /module -->

## After
<!-- skeleton:end -->
EOF
run compose --features "" "$TMP/stub"
check "a dropped region's headings each become heading plus stub" \
    '[ $rc -eq 0 ] && has "## Codex \`[Claude Code]\`" && has "### Plan challenge" && [ "$(grep -cxF "$STUB_X" "$TMP/out")" = 2 ]'
check "and nothing else of the region survives, a fenced # line included" \
    'lacks "Codex text." && lacks "More." && lacks "a comment"'
check "the lines around the region are kept" 'has "## Before" && has "See § Codex." && has "## After"'
run compose --features "x" "$TMP/stub"
check "the same region with x on keeps everything, the fenced # line not taken for a heading" \
    '[ $rc -eq 0 ] && has "Codex text." && has "# a comment, not a heading" && lacks "Off in this project"'

cat > "$TMP/negonly" <<'EOF'
# T
<!-- skeleton:begin -->
<!-- module:!x -->
## Only without x

Text.
<!-- /module -->
<!-- skeleton:end -->
EOF
run compose --features "x" "$TMP/negonly"
check "a heading dropped only because a module is on, with no alternate, is refused — a stub would be false" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "Only without x" "$TMP/err"'
run compose --features "" "$TMP/negonly"
check "and the same file with x off composes (must remain allowed)" '[ $rc -eq 0 ] && has "Text."'

# A line tag inside a region: the line is kept only when the region and its
# tag both hold.
cat > "$TMP/nested-tag" <<'EOF2'
# T
<!-- skeleton:begin -->
<!-- module:review+lots -->
| Row | Who |
| --- | --- |
| with codex | both reviewers | <!-- module:codex -->
| without codex | oss-reviewer alone | <!-- module:!codex -->
| always | the integrator |
<!-- /module -->
<!-- skeleton:end -->
EOF2
run compose --features "review lots codex" "$TMP/nested-tag"
check "in a kept region, a tagged line whose tag holds is kept" \
    '[ $rc -eq 0 ] && has "| with codex | both reviewers |" && has "| always | the integrator |"'
check "in a kept region, a tagged line whose tag is false is dropped" 'lacks "without codex"'
run compose --features "review lots" "$TMP/nested-tag"
check "the alternate row swaps with the tag's module, the region still kept" \
    '[ $rc -eq 0 ] && has "| without codex | oss-reviewer alone |" && lacks "with codex |" && has "| always | the integrator |"'
run compose --features "review codex" "$TMP/nested-tag"
check "in a dropped region, a line whose tag holds is dropped too" \
    '[ $rc -eq 0 ] && lacks "with codex" && lacks "always"'

# project-template: § Project's template, every line after the title up to
# the begin marker, minus the lines tagged with an off module.
run project-template --features "a" "$TMP/alt"
check "project-template drops an off module's field and keeps its alternate" \
    '[ $rc -eq 0 ] && lacks "Lot overrides" && has "- **Without x**: \`<none>\`"'
check "project-template strips tags and stops before the block" \
    'lacks "module:" && lacks "skeleton:begin" && lacks "## Always" && has "## Project" && lacks "# AGENTS.md"'
run project-template --features "x" "$TMP/alt"
check "project-template with x on keeps its field, untagged" 'has "- **Lot overrides**: \`<PORT>\`" && lacks "Without x"'
run project-template --features "" "$TMP/plain"
check "project-template of an untagged file is its lines between title and block (must remain allowed)" \
    '[ $rc -eq 0 ] && sed -n "2,6p" "$TMP/plain" | cmp -s - "$TMP/out"'

# A field the skeleton fills for itself declares its template text with a trailing
# `<!-- template: TEXT -->`: a fresh project's § Project gets TEXT in place of the value.
cat > "$TMP/tpl" <<'EOF2'
# AGENTS.md

## Project

- **Stack**: `<language>`
- **What CI gates** (pipeline step 3): the skeleton's own value <!-- template: `<which workflow, which trigger>` -->
- **Lots**: own <!-- template: `<lot value>` --> <!-- module:x -->

<!-- skeleton:begin -->
## Rules
<!-- skeleton:end -->
EOF2
run project-template --features "x" "$TMP/tpl"
check "project-template puts a field's template text in place of the skeleton's own value, head kept" \
    '[ $rc -eq 0 ] && has "- **What CI gates** (pipeline step 3): \`<which workflow, which trigger>\`" && lacks "skeleton'"'"'s own value" && lacks "template:"'
check "…and a field that also carries a module tag gets it, the tag stripped" 'has "- **Lots**: \`<lot value>\`"'
run project-template --features "" "$TMP/tpl"
check "…an off module's templated field is dropped, not filled" 'lacks "Lots" && has "- **Stack**: \`<language>\`"'
run fill-templates "$TMP/tpl"
check "fill-templates fills the field and keeps a module tag, the block and everything else as they are" \
    '[ $rc -eq 0 ] && has "- **Lots**: \`<lot value>\` <!-- module:x -->" && has "<!-- skeleton:begin -->" && has "# AGENTS.md" && lacks "template:"'
run check "$TMP/tpl"
check "check accepts a template marker in § Project (must remain allowed)" '[ $rc -eq 0 ]'
{ cat "$TMP/tpl"; printf 'late <!-- template: `<x>` -->\n'; } > "$TMP/tpl-late"
run check "$TMP/tpl-late"
check "check refuses a template marker after the block, naming the line" '[ $rc -eq 2 ] && grep -q "tpl-late:12: .*template" "$TMP/err"'
printf '# T\n\n## Project\n\nfree text <!-- template: `<x>` -->\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/tpl-nofield"
run check "$TMP/tpl-nofield"
check "check refuses a template marker on a line that is no field, naming the line" '[ $rc -eq 2 ] && grep -q "tpl-nofield:5: .*template" "$TMP/err"'

# check: the grammar.
run check "$TMP/alt"
check "check accepts alternates, a+!b, line tags and a rule marker in a single-slug region" '[ $rc -eq 0 ]'

refused() {  # <name> <grep pattern for the reason> <block body>
    printf '# T\n<!-- skeleton:begin -->\n%s\n<!-- skeleton:end -->\n' "$3" > "$TMP/bad"
    local reason=$2 c
    run check "$TMP/bad"; c=$rc
    run compose --features "x" "$TMP/bad"
    check "$1" '[ $c -eq 2 ] && [ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qi -- "$reason" "$TMP/err" && grep -q ":[0-9]" "$TMP/err"'
}
refused "a rule marker in a negated region is refused" "rule marker" \
    $'<!-- module:!x -->\nText <!-- rule:r -->\n<!-- /module -->'
refused "a rule marker in a two-slug region is refused" "rule marker" \
    $'<!-- module:x+y -->\nText <!-- rule:r -->\n<!-- /module -->'
refused "a rule marker on a line tagged !x is refused" "rule marker" \
    $'Text <!-- rule:r --> <!-- module:!x -->'
refused "a nested region is refused" "nested" \
    $'<!-- module:x -->\n<!-- module:y -->\n<!-- /module -->\n<!-- /module -->'
refused "an unclosed region is refused" "unclosed" \
    $'<!-- module:x -->\nText'
refused "a close with no open region is refused" "no open region" \
    $'Text\n<!-- /module -->'
refused "an unknown EXPR syntax is refused" "expr" \
    $'<!-- module:x|y -->\nText\n<!-- /module -->'
refused "an empty literal is refused" "expr" \
    $'<!-- module:x+ -->\nText\n<!-- /module -->'
refused "a slug not in [a-z][a-z0-9-]* is refused" "expr" \
    $'Text <!-- module:X_1 -->'
refused "a module marker in the middle of a line is refused" "stray" \
    $'Text <!-- module:x --> more'

printf '# T\n- **F**: x <!-- module:x -->\n<!-- module:x -->\n<!-- /module -->\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/outside"
run check "$TMP/outside"
check "a region outside the block is refused; a line tag there is not the reason" \
    '[ $rc -eq 2 ] && grep -q ":3:" "$TMP/err" && ! grep -q ":2:" "$TMP/err"'

printf '{"version": 1, "modules": {"x": {}, "a": {}, "b": {}}}\n' > "$TMP/cat.json"
run check --catalogue "$TMP/cat.json" "$TMP/alt"
check "check --catalogue accepts the catalogue's slugs" '[ $rc -eq 0 ]'
printf '# T\n<!-- skeleton:begin -->\nText <!-- module:nope -->\n<!-- skeleton:end -->\n' > "$TMP/unknown"
run check --catalogue "$TMP/cat.json" "$TMP/unknown"
check "check --catalogue refuses a slug the catalogue lacks" '[ $rc -eq 2 ] && grep -q "nope" "$TMP/err"'
run check "$TMP/unknown"
check "without --catalogue any well-formed slug is accepted (must remain allowed)" '[ $rc -eq 0 ]'
run compose --features "x Bad" "$TMP/alt"
check "a malformed slug in --features is refused" '[ $rc -eq 2 ] && grep -q "Bad" "$TMP/err"'

printf '# T\nno block\n' > "$TMP/noblock"
run compose --features "" "$TMP/noblock"
check "a file without the skeleton markers is refused" '[ $rc -eq 2 ] && grep -qi "marker" "$TMP/err"'
run compose --features "" "$TMP/missing"
check "an unreadable file is an error naming it" '[ $rc -eq 2 ] && grep -q missing "$TMP/err" && ! grep -q Traceback "$TMP/err"'
printf '# T\n<!-- skeleton:begin -->\n\xff\n<!-- skeleton:end -->\n' > "$TMP/latin1"
run check "$TMP/latin1"
check "a file that is not UTF-8 is an error naming it" '[ $rc -eq 2 ] && grep -q latin1 "$TMP/err" && ! grep -q Traceback "$TMP/err"'
run frobnicate "$TMP/plain"
check "an unknown subcommand is a usage error" '[ $rc -eq 2 ]'

# The skeleton's own AGENTS.md: it checks clean, and every module on composes
# a block with no marker left in it.
run check "$ROOT/AGENTS.md"
check "the skeleton's AGENTS.md checks clean" '[ $rc -eq 0 ]'
slugs=$(grep -o '<!-- module:[^ ]*' "$ROOT/AGENTS.md" | sed 's/<!-- module://; s/[+]/ /g; s/!//g' | tr ' ' '\n' | sort -u | tr '\n' ' ')
run compose --features "$slugs" "$ROOT/AGENTS.md"
check "and with every module on composes with no module marker left" '[ $rc -eq 0 ] && lacks "<!-- module:" && lacks "<!-- /module"'

# Rule extents (a marker line to a close line), --drop-rules, check --ledger,
# overrides.
cat > "$TMP/ext" <<'EOF2'
# T
<!-- skeleton:begin -->
## Rules

Before.
Stage by path. <!-- rule:explicit-staging -->
More about staging.
<!-- /rule -->
After the extent.
Tagged. <!-- rule:tagged --> <!-- module:x -->
Tagged detail.
<!-- /rule -->
Last line. <!-- rule:keep-me -->
<!-- skeleton:end -->
EOF2
run compose --features "x" "$TMP/ext"
check "a close line is never printed" '[ $rc -eq 0 ] && lacks "<!-- /rule -->" && has "More about staging." && has "Tagged detail."'
cp "$TMP/out" "$TMP/ext.plain"
run compose --features "x" --drop-rules explicit-staging "$TMP/ext"
check "--drop-rules drops exactly the extent's lines, no stub" \
    '[ $rc -eq 0 ] && diff <(grep -vxF -e "Stage by path. <!-- rule:explicit-staging -->" -e "More about staging." "$TMP/ext.plain") "$TMP/out" >/dev/null'
run compose --features "" "$TMP/ext"
check "an extent whose marker line carries a false tag is dropped whole" \
    '[ $rc -eq 0 ] && lacks "Tagged" && has "Last line. <!-- rule:keep-me -->" && has "More about staging."'
run compose --features "x" --drop-rules "nope" "$TMP/ext"
check "--drop-rules naming no extent is refused, naming it" '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "nope" "$TMP/err"'
run compose --features "x" --drop-rules "keep-me" "$TMP/ext"
check "a rule marker that opens no extent cannot be dropped" '[ $rc -eq 2 ] && grep -q "keep-me" "$TMP/err"'
run compose --features "x" --drop-rules "explicit-staging, tagged" "$TMP/ext"
check "--drop-rules takes spaces and commas" '[ $rc -eq 0 ] && lacks "staging" && lacks "Tagged"'
run compose --features "x" "$TMP/plain"; cp "$TMP/out" "$TMP/plain.base"
run compose --features "x" --drop-rules "" "$TMP/plain"
check "a source with no close line, --drop-rules empty, equals the composition without the flag (must remain allowed)" \
    '[ $rc -eq 0 ] && cmp -s "$TMP/plain.base" "$TMP/out"'

printf 'id\towner\theading\tdelivery\ttrigger\tmirrors\tenforcement\toverride\n' > "$TMP/led.tsv"
{
    printf 'explicit-staging\tAGENTS.md\tRules\tcore\talways\t-\t-\toverridable\n'
    printf 'locked-one\tAGENTS.md\tRules\tcore\talways\t-\t-\tlocked\n'
    printf 'seven\tAGENTS.md\tRules\tcore\talways\t-\t-\n'
    printf 'gone\t-\t-\tretired\tdecision: x\t-\t-\t-\n'
    printf 'noext\tAGENTS.md\tRules\tcore\talways\t-\t-\toverridable\n'
} >> "$TMP/led.tsv"
extent_refused() {  # <name> <reason pattern> <block body>
    printf '# T\n<!-- skeleton:begin -->\n%s\n<!-- skeleton:end -->\n' "$3" > "$TMP/bad"
    local reason=$2
    run check "$TMP/bad"
    check "$1" '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qi -- "$reason" "$TMP/err" && grep -q ":[0-9]" "$TMP/err"'
}
extent_refused "two close lines in a row: the second is stray" "no open" \
    $'A <!-- rule:a -->\n<!-- /rule -->\n<!-- /rule -->'
extent_refused "a close after a marker that opened no extent is stray" "no open" \
    $'A <!-- rule:a -->\nB <!-- rule:b -->\nb text\n<!-- /rule -->\n<!-- /rule -->'
extent_refused "a close line with no open extent is refused" "no open" \
    $'Text\n<!-- /rule -->'
extent_refused "an extent crossing a region marker is refused" "crossing\|region" \
    $'A <!-- rule:a -->\n<!-- module:x -->\nT\n<!-- /module -->\n<!-- /rule -->'
extent_refused "a region closing inside an extent that opened outside it is refused" "crossing\|region" \
    $'<!-- module:x -->\nA <!-- rule:a -->\n<!-- /module -->\n<!-- /rule -->'
printf '# T\n<!-- /rule -->\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/bad"
run check "$TMP/bad"
check "a close line outside the block is a stray marker" '[ $rc -eq 2 ] && grep -qi "stray\|outside" "$TMP/err" && grep -q ":2:" "$TMP/err"'
cat > "$TMP/between" <<'EOF2'
# T
<!-- skeleton:begin -->
First. <!-- rule:first -->
First detail.
<!-- /rule -->
Locked guard. <!-- rule:locked-one -->
Locked detail.
Second. <!-- rule:second -->
Second detail.
<!-- /rule -->
<!-- skeleton:end -->
EOF2
run check "$TMP/between"
check "a locked marker between two extents is accepted, never read as opening one (must remain allowed)" '[ $rc -eq 0 ]'
run compose --features "" "$TMP/between"
check "and every composition keeps its lines" '[ $rc -eq 0 ] && has "Locked guard. <!-- rule:locked-one -->" && has "Locked detail." && has "Second detail."'
run compose --features "" --drop-rules second "$TMP/between"
check "dropping the second extent leaves the locked marker's lines" \
    '[ $rc -eq 0 ] && has "Locked guard. <!-- rule:locked-one -->" && has "Locked detail." && lacks "Second" && has "First detail."'
run compose --features "" --drop-rules locked-one "$TMP/between"
check "the locked marker opens no extent, so it cannot be dropped" '[ $rc -eq 2 ] && grep -q "locked-one" "$TMP/err"'
run check --ledger "$TMP/led.tsv" "$TMP/ext"
check "check --ledger refuses an overridable row whose marker opens no extent, naming it" \
    '[ $rc -eq 2 ] && grep -q "overridable-without-extent" "$TMP/err" && grep -q "noext" "$TMP/err" && ! grep -q "explicit-staging" "$TMP/err"'
run check "$TMP/ext"
check "check without --ledger accepts the extents (must remain allowed)" '[ $rc -eq 0 ]'

# overrides: § Project's Rule overrides field, by ledger id.
ov() {  # <name> <field lines…>: a source AGENTS file whose § Project holds them
    local name=$1; shift
    { printf '# T\n\n## Project\n\n- **Stack**: `x`\n'; printf '%s\n' "$@"; printf '\n<!-- skeleton:begin -->\n## Rules\n<!-- skeleton:end -->\n'; } > "$TMP/$name"
}
ov o-ok '- **Rule overrides**: `none`' '  - `explicit-staging`: Stage with git add -p only.' '    A deeper line.'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-ok"
check "an entry on an overridable row prints its id (a deeper line is that entry's text, must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-two '- **Rule overrides**:' '  - `explicit-staging`: a' '- **Next**: field'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-two"
check "the field ends at the next unindented line" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov_refuses() {  # <name> <reason> <id> <field lines…>
    local name=$1 reason=$2 id=$3; shift 3
    ov "$name" "$@"
    run overrides --ledger "$TMP/led.tsv" "$TMP/$name"
    check "overrides refuses an entry that is $reason" \
        '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/$name: $id: $reason" "$TMP/err"'
}
ov_refuses o-lock locked locked-one '- **Rule overrides**:' '  - `locked-one`: x'
ov_refuses o-seven locked seven '- **Rule overrides**:' '  - `seven`: x'
ov_refuses o-unk unknown ghost '- **Rule overrides**:' '  - `ghost`: x'
ov_refuses o-ret retired gone '- **Rule overrides**:' '  - `gone`: x'
ov_refuses o-dup duplicate explicit-staging '- **Rule overrides**:' '  - `explicit-staging`: a' '  - `explicit-staging`: b'
ov_refuses o-empty empty explicit-staging '- **Rule overrides**:' '  - `explicit-staging`:'
ov o-mal '- **Rule overrides**:' '  - explicit-staging: no backticks'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-mal"
check "overrides refuses a first-level bullet with no backticked id, naming the line" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/o-mal: 7: malformed" "$TMP/err"'
ov o-none '- **Rule overrides**: `none`'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-none"
check "a field reading none prints nothing (must remain allowed)" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'
ov o-absent
run overrides --ledger "$TMP/led.tsv" "$TMP/o-absent"
check "no field prints nothing (must remain allowed)" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'
run overrides "$TMP/o-absent"
check "overrides without --ledger is a usage error" '[ $rc -eq 2 ]'

# Review fixes: near-miss closes, fences, composed-project overrides, line numbers, field edges.
for near in $'Text\n<!-- /rule --> <!-- module:x -->' $'Text\n  <!-- /rule -->' $'Text\n<!-- /rule --> ' $'Text\n<!--/rule-->'; do
    extent_refused "a near-miss close line (${near#*$'\n'}) is refused as stray" "stray" "$near"
done
printf '# T\n<!-- skeleton:begin -->\nT\n<!-- skeleton:end -->\n  <!-- /rule -->\n' > "$TMP/bad"
run check "$TMP/bad"
check "a near-miss close after the block is refused as stray" '[ $rc -eq 2 ] && grep -qi "stray" "$TMP/err" && grep -q ":5:" "$TMP/err"'
printf '# T\n\n```md\n  <!-- /rule --> and <!-- /rule -->\n```\n<!-- skeleton:begin -->\nT\n<!-- skeleton:end -->\n' > "$TMP/fenced-example"
run check "$TMP/fenced-example"
check "close-looking text in a fenced example outside the block is allowed (must remain allowed)" '[ $rc -eq 0 ]'

cat > "$TMP/fext" <<'EOF2'
# T
<!-- skeleton:begin -->
Staging. <!-- rule:explicit-staging -->
```md
<!-- /rule -->
```
Still the extent.
<!-- /rule -->
After.
<!-- skeleton:end -->
EOF2
FENCE3='```'
run compose --features "" --drop-rules explicit-staging "$TMP/fext"
check "a close line inside a fenced block does not close the extent" \
    '[ $rc -eq 0 ] && lacks "Still the extent." && lacks "$FENCE3" && has "After."'
printf '# T\n<!-- skeleton:begin -->\nA <!-- rule:a -->\n```\n<!-- /rule -->\n```\n<!-- skeleton:end -->\n' > "$TMP/fonly"
run compose --features "" --drop-rules a "$TMP/fonly"
check "a marker whose only later close line is fenced opens no extent" '[ $rc -eq 2 ] && grep -q "no rule extent opens at the marker of: a$" "$TMP/err"'

# overrides on a composed project: module-marker text outside the block is not a grammar error.
{ printf '# T\n\n## Project\n\n- **Stack**: `<!-- module:x -->` is how a tag reads\n- **Rule overrides**:\n  - `explicit-staging`: mine\n\n<!-- skeleton:begin -->\n## Rules\n<!-- skeleton:end -->\n\nAfter: `<!-- module:y -->`\n'; } > "$TMP/o-comp"
run overrides --ledger "$TMP/led.tsv" "$TMP/o-comp"
check "overrides ignores module-marker text in § Project and after the block (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

# A fenced example of the field is not the field.
ov o-fence '```md' '- **Rule overrides**:' '  - `explicit-staging`: example' '```' '- **Rule overrides**:' '  - `explicit-staging`: live'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-fence"
check "a fenced example of the field is skipped, the live field read" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-fence2 '```md' '- **Rule overrides**:' '  - `locked-one`: example' '```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-fence2"
check "a fenced example alone is no field" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'
ov o-tilde '~~~md' '- **Rule overrides**:' '  - `locked-one`: example' '~~~'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-tilde"
check "a ~~~ fenced example alone is no field" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'
ov o-tilde2 '~~~md' '- **Rule overrides**:' '  - `locked-one`: example' '~~~' '- **Rule overrides**:' '  - `explicit-staging`: live'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-tilde2"
check "a ~~~ example before the live field: only the live field is read (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-tilde3 '~~~md' '```' '- **Rule overrides**:' '  - `locked-one`: example' '```' '~~~'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-tilde3"
check "a backtick-fence line inside a tilde fence does not close it" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'
ov o-indfence '- **Rule overrides**:' '  - `explicit-staging`: a' '    ```' '    - `locked-one`: inside a fence' '    ```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-indfence"
check "a fence under an entry hides what it holds" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

ov o-twice '- **Rule overrides**:' '  - `explicit-staging`: a' '' '- **Stack**: x' '- **Rule overrides**:' '  - `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-twice"
check "a second Rule overrides field is refused, naming its line" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/o-twice: 10: duplicate field" "$TMP/err"'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-ok"
check "a single field still reads (must remain allowed)" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

for marker in '+' '1.' '2)' '*'; do
    ov o-list '- **Rule overrides**:' "  - \`explicit-staging\`: a" "  $marker \`locked-one\`: b"
    run overrides --ledger "$TMP/led.tsv" "$TMP/o-list"
    check "an entry written with '$marker' is malformed, never silently ignored" \
        '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/o-list: 8: malformed" "$TMP/err"'
done
ov o-prose '- **Rule overrides**:' '  - `explicit-staging`: a' '    continues with 3 items, 2) of them' '  wrapped prose that is no list item'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-prose"
check "deeper or non-list lines stay the entry's text (must remain allowed)" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

# Line numbers come from one split of the file.
printf '# T\n\n## Project\n\n- **Stack**: a\x0cb \xe2\x80\xa8 c\r d\n- **Rule overrides**:\n  - bad\n  - bad\n\n<!-- skeleton:begin -->\n  - bad\n<!-- skeleton:end -->\n' > "$TMP/o-ctl"
run overrides --ledger "$TMP/led.tsv" "$TMP/o-ctl"
check "odd separator characters in § Project do not crash, and each malformed line keeps its own number" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-ctl: 7: malformed" "$TMP/err" && grep -qF -- "$TMP/o-ctl: 8: malformed" "$TMP/err" && ! grep -q Traceback "$TMP/err"'

# Field edges.
ov o-blank '- **Rule overrides**:' '  - `explicit-staging`: a' '' '  - `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-blank"
check "a blank line inside the field does not end it: the later entry is read (and refused here)" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-blank: locked-one: locked" "$TMP/err"'
ov o-wrap '- **Rule overrides**: `none` for now, because a long' '  wrapped note continues here' '  - `explicit-staging`: a' '    and more'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-wrap"
check "a wrapped line of the field's own text is not malformed (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-tab '- **Rule overrides**:' $'\t- `explicit-staging`: a' $'\t\tdeeper line'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-tab"
check "a tab counts as indentation" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

# A fence's delimiter decides where § Project ends, and an entry outside the entry slot is refused.
for fence in '~~~' '```'; do
    ov_refuses "o-hfence-$fence" locked locked-one "${fence}md" '## Example' "$fence" '- **Rule overrides**:' '  - `locked-one`: x'
done
ov o-hfence-ok '~~~md' '## Example' '~~~' '- **Rule overrides**:' '  - `explicit-staging`: a'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hfence-ok"
check "a ~~~ fence holding a heading keeps § Project open for an allowed entry (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-flat '- **Rule overrides**:' '- `locked-one`: x'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-flat"
check "a flat entry at the head's own indent is malformed, never dropped" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-flat: 7: malformed" "$TMP/err"'
ov o-nest '- **Rule overrides**:' '  - `explicit-staging`: a' '    - `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-nest"
check "an entry nested under another entry is malformed" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-nest: 8: malformed" "$TMP/err"'
for inline in '- **Rule overrides**: - `locked-one`: x' '- **Rule overrides**: `locked-one`: x'; do
    ov o-inline "$inline" '  - `explicit-staging`: a'
    run overrides --ledger "$TMP/led.tsv" "$TMP/o-inline"
    check "an entry inline on the head line is malformed ($inline)" \
        '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-inline: 6: malformed" "$TMP/err"'
done
ov o-wrap2 '- **Rule overrides**: `none`, or entries' '  - `explicit-staging`: a' '    wrapped text, with `code`: in it'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-wrap2"
check "a plain wrapped continuation stays allowed (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

# A fence is read inside the field; an earlier field's fence never bleeds in.
ov_refuses o-bleed locked locked-one '- **Setup**: run' '    ```sh' '- **Rule overrides**:' '  - `locked-one`: x'
ov o-bleed2 '- **Setup**: run' '' '        ```' '- **Rule overrides**:' '  - `locked-one`: real' '' '```md' '  - `explicit-staging`: example only' '```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-bleed2"
check "a deep-indented fence line of an earlier field neither hides the field nor counts a later example" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-bleed2: locked-one: locked" "$TMP/err" && ! grep -q explicit-staging "$TMP/err"'
ov o-bleed3 '- **Setup**: run' '    ```sh' '- **Rule overrides**:' '  - `explicit-staging`: a'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-bleed3"
check "an open fence of an earlier field leaves the field's entry read (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-deepfence '- **Rule overrides**:' '  - `explicit-staging`: a' '        ```' '  - `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-deepfence"
check "a fence indented past the content column is prose, so the entry after it is read" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-deepfence: locked-one: locked" "$TMP/err"'

# Every entry-shaped line out of place is malformed, whatever its marker.
ov o-flat-star '- **Rule overrides**:' '* `locked-one`: x'
ov o-nest-star '- **Rule overrides**:' '  - `explicit-staging`: a' '    * `locked-one`: b'
ov o-flat-after '- **Rule overrides**:' '  - `explicit-staging`: a' '- `locked-one`: x'
ov o-inline-text '- **Rule overrides** (see docs): `locked-one`: x' '  - `explicit-staging`: a'
for shape in o-flat-star:7 o-nest-star:8 o-flat-after:8 o-inline-text:6; do
    run overrides --ledger "$TMP/led.tsv" "$TMP/${shape%%:*}"
    check "${shape%%:*}: an out-of-place entry-shaped line is malformed" \
        '[ $rc -eq 2 ] && grep -qF -- "$TMP/${shape%%:*}: ${shape##*:}: malformed" "$TMP/err"'
done

# A fence is CommonMark's: its run length and its list item bound it.
ov_refuses o-cm-A locked locked-one '- **Setup**: run' '    ```sh' '- **Rule overrides**:' '  - `locked-one`: x'
ov_refuses o-cm-G1 locked locked-one '- **Setup**: run' '  ```sh' '- **Rule overrides**:' '  - `locked-one`: x'
ov_refuses o-cm-G2 locked locked-one '- **Setup**: run' '   ~~~' '- **Rule overrides**:' '  - `locked-one`: x'
ov_refuses o-cm-B2 locked locked-one '- **Setup**: example' '' '        ```' '' '- **Rule overrides**:' '  - `locked-one`: real? no, this is fine' '' '```' '  - `explicit-staging`: example only' '```'
ov_refuses o-cm-C locked locked-one '- **Rule overrides**:' '  - `locked-one`: foo, e.g.' '  ```' '      ```' '  - `explicit-staging`: example only' '  ```'
ov_refuses o-cm-C3 locked locked-one '- **Rule overrides**:' '  - `explicit-staging`: real' '    Example of what NOT to do:' '    ```' '        ```' '  - `locked-one`: example only' '    ```'
ov_refuses o-cm-G4 locked locked-one '- **Rule overrides**:' '  - `explicit-staging`: a' '    ````md' '    ```' '    ````' '  - `locked-one`: b'
ov_refuses o-cm-G23 locked locked-one '````md' '```' '## Example heading' '```' '````' '' '- **Rule overrides**:' '  - `locked-one`: x'
ov o-cm-G25 '- **Setup**: run' '  ```sh' '- **Rule overrides**:' '  - `explicit-staging`: x'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-G25"
check "an entry after a list item's unclosed fence is counted, not dropped" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-cm-G21b '- **Rule overrides**:' '  ````md' '  ```' '  - `explicit-staging`: example only' '  ```' '  ````'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-G21b"
check "a 3-backtick line inside a 4-backtick fence does not close it, so its example counts for nothing" \
    '[ $rc -eq 0 ] && ! grep -q explicit-staging "$TMP/out"'
ov o-cm-G7 '- **Rule overrides**:' '  - `explicit-staging`: a' '  ```' '- `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-G7"
check "an entry-shaped line at the head's indent after an unclosed fence is malformed" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-cm-G7: 9: malformed" "$TMP/err"'
# **bold** at a line start is a paragraph, not a `*` list item: its indented fence
# is top-level code, so the example head inside it is no field.
ov o-cm-R3 '' '**Example** of a filled Rule overrides field:' '  ```md' '- **Rule overrides**:' '  - `explicit-staging`: example' '  ```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-R3"
check "a fence under a **bold** paragraph holds its example head, so nothing is overridden" \
    '[ $rc -eq 0 ] && ! grep -q explicit-staging "$TMP/out"'
ov o-cm-R4 '- note' '  ```md' '- **Rule overrides**:' '  - `explicit-staging`: real'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-R4"
check "a real list item's fence ends with the item, so the head after it is read (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-cm-B '- **Setup**: example' '' '        ```' '' '- **Rule overrides**:' '  - `explicit-staging`: mine' '' '```' '  - `locked-one`: example' '```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-B"
check "a column-0 fence after the field hides its example (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-cm-D '- **Rule overrides**:' '  - `explicit-staging`: x' '  ```' '  - `locked-one`: example' '  ```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-D"
check "a closed fence in the head item hides its example (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-cm-C2 '- **Rule overrides**:' '  - `none`: placeholder' '  ```' '      ```' '  - `explicit-staging`: example only' '  ```'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-C2"
check "an unknown id is refused as unknown, its fence read as above (must remain allowed)" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-cm-C2: none: unknown" "$TMP/err" && ! grep -q explicit-staging "$TMP/err"'
ov o-cm-G9 '- **Rule overrides**:' '  - `explicit-staging`: a' '  ~~~' '  ```' '  - `locked-one`: b' '  ~~~~'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-G9"
check "a four-tilde run closes a three-tilde fence and a backtick run inside it is content (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-cm-G10 '- **Rule overrides**:' '  - `explicit-staging`: a' '  ```' '  - `locked-one`: b' '  ````'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-G10"
check "a longer run closes a shorter opener (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-cm-G6 '- **Rule overrides**:' "$(printf '\t- `explicit-staging`: a')" "$(printf '\t```')" "$(printf '\t- `locked-one`: b')" "$(printf '\t```')"
run overrides --ledger "$TMP/led.tsv" "$TMP/o-cm-G6"
check "a tab-indented fence under an entry hides what it holds (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
for fence in '    ```sh' '  ```sh'; do
    ov o-crlf '- **Setup**: run' "$fence" '- **Rule overrides**:' '  - `locked-one`: x'
    sed 's/$/\r/' "$TMP/o-crlf" > "$TMP/o-crlf.crlf"
    run overrides --ledger "$TMP/led.tsv" "$TMP/o-crlf.crlf"
    check "the CRLF copy of a fence opened by '$fence' under an earlier field is refused as the LF copy is" \
        '[ $rc -eq 2 ] && grep -qF -- "locked-one: locked" "$TMP/err"'
done

# A lazy continuation does not end the field; a field-shaped line the grammar cannot read is refused.
ov_refuses o-lz-H4 locked locked-one '- **Rule overrides**: this project replaces one rule,' 'see docs/x.md for why.' '  - `explicit-staging`: mine' '  - `locked-one`: mine too'
ov o-lz-ok '- **Rule overrides**: this project replaces one rule,' 'see docs/x.md for why.' '  - `explicit-staging`: mine'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-lz-ok"
check "a head hard-wrapped onto column 0 keeps its indented entries (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-lz-H13b '- **Rule overrides**:' '  - `explicit-staging`: a' 'wrapped tail of the entry above' '- `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-lz-H13b"
check "an entry-shaped line after a column-0 wrapped tail is refused, never unexamined" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/o-lz-H13b: 9: malformed" "$TMP/err"'
ov o-lz-tail '- **Rule overrides**:' '  - `explicit-staging`: a' 'wrapped tail of the entry above' '    and more'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-lz-tail"
check "a wrapped tail on column 0 with no entry after it stays allowed (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-lz-back '- **Rule overrides**:' '  - `explicit-staging`: a' '' 'Some prose.' '  - `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-lz-back"
check "after a real dedent an entry-shaped line is refused even at the entries' indent" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/o-lz-back: 10: malformed" "$TMP/err"'
ov o-lz-next '- **Rule overrides**:' '  - `explicit-staging`: a' '' 'Some prose.' '- **Next**: field' '  - `locked-one`: its own list'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-lz-next"
check "a peer field after the dedent ends the scan and keeps its own list (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-lz-head '- **Rule overrides**:' '  - `explicit-staging`: a' '' '### Notes' '  - `locked-one`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-lz-head"
check "a heading ends the scan (must remain allowed)" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

# Only paragraph text continues the field; a block that interrupts a paragraph ends it, and an HTML block's lines are no entries.
ov_none() {  # <name> <why> <field lines…>: nothing is counted, nothing refused
    local name=$1 why=$2; shift 2
    ov "$name" "$@"
    run overrides --ledger "$TMP/led.tsv" "$TMP/$name"
    check "$why" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ] && [ ! -s "$TMP/err" ]'
}
ov_malformed() {  # <name> <why> <field lines…>: refused malformed, nothing counted
    local name=$1 why=$2; shift 2
    ov "$name" "$@"
    run overrides --ledger "$TMP/led.tsv" "$TMP/$name"
    check "$why" '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/$name: " "$TMP/err" && grep -q ": malformed" "$TMP/err" && ! grep -q "locked-one: locked" "$TMP/err"'
}
ov_none o-hb-K1 "a commented-out entry after a head is no entry" '- **Rule overrides**: none yet' '<!--' '  - `locked-one`: parked' '-->'
ov_none o-hb-K2 "an entry in a <details> block is no entry" '- **Rule overrides**: see' '<details>' '  - `locked-one`: example' '</details>'
ov_none o-hb-K7 "an entry in an indented comment under the head is no entry" '- **Rule overrides**:' '  <!--' '  - `locked-one`: parked' '  -->'
ov_none o-hb-pre "a <pre> block closed by its end tag hides its entries" '- **Rule overrides**:' '<pre>' '  - `locked-one`: x' '</pre>'
ov o-hb-N4 '- **Rule overrides**:' '  - `explicit-staging`: a' '<!--' '  - `locked-one`: parked' '-->'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hb-N4"
check "a column-0 comment after a real entry hides the entry inside it, the real entry counts" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
for lead in '---' '***' '___' '> quoted' '<!-- note -->'; do
    ov_malformed o-hb-brk "an indented entry after '$lead' is refused malformed" '- **Rule overrides**: x' "$lead" '  - `locked-one`: after it'
done
ov o-hb-keep '- **Rule overrides**:' '  <!--' '  - `locked-one`: parked' '  -->' '  - `explicit-staging`: real'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hb-keep"
check "an indented comment closed under the head leaves the entry after it counted (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov_locked() {  # <name> <why> <field lines…>: the locked rule inside is read, so refused
    local name=$1 why=$2; shift 2
    ov "$name" "$@"
    run overrides --ledger "$TMP/led.tsv" "$TMP/$name"
    check "$why" '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "locked-one: locked" "$TMP/err"'
}
ov_locked o-hb-Q24 "a one-line <details> block ends with its entry, the sibling locked entry is read" '- **Rule overrides**:' '  - `other-ok`: a' '    <details><summary>Why</summary>we stage by path</details>' '  - `locked-one`: b' '  - `explicit-staging`: c'
ov_locked o-hb-Q19 "an unclosed <details> ends with its entry" '- **Rule overrides**:' '  - `explicit-staging`: a' '    <details><summary>why</summary>' '  - `locked-one`: b'
ov_locked o-hb-Q18 "a comment left open ends with its entry" '- **Rule overrides**:' '  - `explicit-staging`: a' '    <!-- c' '  - `locked-one`: b' '    -->'
ov_locked o-hb-Q1 "a comment opener 4 columns past the entry is indented code, no HTML block" '- **Rule overrides**:' '  - `explicit-staging`: a' '' '        <!-- code sample' '  - `locked-one`: b' '  - `other-ok`: c -->'
ov_locked o-hb-Q2 "a comment opener 4 columns past the head is indented code" '- **Rule overrides**:' '' '      <!-- code sample' '  - `locked-one`: b' '  -->'
ov_locked o-hb-Q21 "a <div> 4 columns past the entry is indented code" '- **Rule overrides**:' '  - `explicit-staging`: a' '' '        <div>' '  - `locked-one`: b'
ov o-hb-lazy '- **Rule overrides**: this project replaces one rule,' 'and says why in plain text.' '  - `explicit-staging`: mine'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hb-lazy"
check "a plain-text column-0 line still continues the field (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-hb-ind '- **Group**:' '  - **Rule overrides**:' '    - `explicit-staging`: a' '' '  Some prose' '  ### Docs' '  - `make`: the gate'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hb-ind"
check "an indented heading ends the field's scan, its list is no override (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-hb-list '- **Rule overrides**:' '  - `explicit-staging`: a' '' 'Useful scripts:' '' '- `make`: the gate' '' '### Project docs'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hb-list"
check "a column-0 list after a prose paragraph is an ordinary list, not malformed (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-hb-list2 '- **Rule overrides**:' '  - `explicit-staging`: a' '' 'Useful scripts:' '' '  - `locked-one`: indented past the head'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-hb-list2"
check "an entry-shaped line indented past column 0 after that paragraph is still refused" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q ": malformed" "$TMP/err"'

# A fence opened on a list-marker line is a fence.
for opener in '- ```md' '1. ```md' '- - ```md' '- ~~~md'; do
    close=${opener##* }; close=${close%%md}
    pad=$(printf '%*s' $(( ${#opener} - ${#close} - 2 )) '')  # the item's content column
    ov o-mf '- **Setup**: see the example' "$opener" "$pad- **Rule overrides**:" "$pad  - \`locked-one\`: example" "$pad$close" '- **Rule overrides**:' '  - `explicit-staging`: real'
    run overrides --ledger "$TMP/led.tsv" "$TMP/o-mf"
    check "an example inside '$opener' counts for nothing; the real field after it is read" \
        '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
done
ov o-mf2 '- **Setup**: see the example' '- ```md' '  - **Rule overrides**:' '    - `locked-one`: example' '- **Rule overrides**:' '  - `explicit-staging`: real'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-mf2"
check "a list-marker fence with no close ends with its item: the real field after it is read" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
ov o-mf3 '- `code`: not a fence ```x```' '- **Rule overrides**:' '  - `explicit-staging`: real'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-mf3"
check "an inline backtick run on a list line opens no fence (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'

# A Rule overrides head the field grammar does not read is refused, never silently no field.
for head in '1. **Rule overrides**:' '+ **Rule overrides**:' '1) **Rule overrides**:'; do
    ov o-bh '' "$head" '   - `locked-one`: b'
    run overrides --ledger "$TMP/led.tsv" "$TMP/o-bh"
    check "a '$head' head is malformed, never silently no field" \
        '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$TMP/o-bh: 7: malformed" "$TMP/err"'
done
ov o-bh2 '- **Rule overrides**:' '  - `explicit-staging`: a' '' '+ **Rule overrides**:' '  - `explicit-staging`: b'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-bh2"
check "a misshapen head beside a valid head is refused too" \
    '[ $rc -eq 2 ] && grep -qF -- "$TMP/o-bh2: 9: malformed" "$TMP/err"'
for head in '- **Rule overrides**:' '* **Rule overrides**:'; do
    ov o-bh3 '' "$head" '  - `explicit-staging`: a'
    run overrides --ledger "$TMP/led.tsv" "$TMP/o-bh3"
    check "a '$head' head stays read (must remain allowed)" '[ $rc -eq 0 ] && [ "$(cat "$TMP/out")" = "explicit-staging" ]'
done
ov o-bh4 '```md' '1. **Rule overrides**:' '```' '1. **Other**: x'
run overrides --ledger "$TMP/led.tsv" "$TMP/o-bh4"
check "a misshapen head in a fence, or another ordered field, is not refused (must remain allowed)" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'

run check --catalogue "$ROOT/.skeleton/catalogue.json" --ledger "$ROOT/.skeleton/rules.tsv" "$ROOT/AGENTS.md"
check "the skeleton's own AGENTS.md checks clean against the ledger (must remain allowed)" '[ $rc -eq 0 ]'
run overrides --ledger "$ROOT/.skeleton/rules.tsv" "$ROOT/AGENTS.md"
check "and overrides prints nothing for it (must remain allowed)" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'

echo "agents-block: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
