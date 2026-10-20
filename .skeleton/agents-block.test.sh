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

echo "agents-block: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
