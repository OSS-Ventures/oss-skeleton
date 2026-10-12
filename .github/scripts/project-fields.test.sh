#!/usr/bin/env bash
# Tests for project-fields: the fields of the skeleton's § Project a project's
# § Project lacks, named by their key and never their value, with a field the
# project removed since its last sync left alone.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}
fields() { python3 "$HERE/project-fields" "$@" > "$TMP/out" 2> "$TMP/err"; }
listed() { grep -qxF -- "$1" "$TMP/out"; }

echo "project-fields"

# The skeleton's § Project, one commit before and at the commit being synced.
cat > "$TMP/old" <<'EOF'
# AGENTS.md

## Project

- **Stack**: `<language>`
- **Setup**: `<install>`

### Project docs

| Doc | Covers |
| --- | ------ |
| `<a>` | `<b>` |

<!-- skeleton:begin -->
## Rules
- **Inside the block**: never a field
<!-- skeleton:end -->
EOF
cat > "$TMP/new" <<'EOF'
# AGENTS.md

## Project

- **Stack**: `<language>`
- **Setup**: `<install>`
- **Registry**: `<npm | PyPI>`

### Project docs

| Doc | Covers |
| --- | ------ |
| `<a>` | `<b>` |

### Project libraries

- **Pinned**: `<a library>`

| Library | URL |
| ------- | --- |

```
- **In a fence**: never a field
```

<!-- skeleton:begin -->
## Rules
- **Inside the block**: never a field
<!-- skeleton:end -->
EOF
# A project that filled its fields in and dropped Setup on purpose.
cat > "$TMP/proj" <<'EOF'
# AGENTS.md

## Project

- **Stack**: Go 1.24, chi

### Project docs

| Doc | Covers |
| --- | ------ |
| docs/arch.md | layout |

## Our own section

- **Registry**: a bullet outside § Project does not count

<!-- skeleton:begin -->
## Rules
<!-- skeleton:end -->
EOF

fields "$TMP/new" "$TMP/proj" "$TMP/old"; rc=$?
check "a bullet new upstream is listed with the skeleton's line" '[ $rc -eq 0 ] && listed "- **Registry**: \`<npm | PyPI>\`"'
check "a subsection new upstream is listed by its heading" 'listed "### Project libraries"'
check "and what sits under it is not listed apart" '! grep -q "Pinned" "$TMP/out" && ! grep -q "Library" "$TMP/out"'
check "a field the project filled in is present (must remain allowed)" '! grep -q "Stack" "$TMP/out" && ! grep -q "Doc" "$TMP/out"'
check "a field removed here since the last sync is not raised again (must remain allowed)" '! grep -q "Setup" "$TMP/out"'
check "nothing in a fence or in the block is a field" '! grep -q "In a fence" "$TMP/out" && ! grep -q "Inside the block" "$TMP/out"'
check "and nothing else is listed" '[ "$(wc -l < "$TMP/out" | tr -d " ")" = 2 ]'

fields "$TMP/new" "$TMP/proj"; rc=$?
check "without the previous skeleton, every missing field is listed" '[ $rc -eq 0 ] && listed "- **Setup**: \`<install>\`" && listed "### Project libraries"'

fields "$TMP/new" "$TMP/new" "$TMP/old"; rc=$?
check "a project carrying every field gets nothing" '[ $rc -eq 0 ] && [ ! -s "$TMP/out" ]'

# A subsection the project has gains a field upstream: the field is listed.
sed 's/^### Project libraries$/### Project docs extra/' "$TMP/new" > "$TMP/new2"
printf '## Project\n\n- **Stack**: Go\n\n### Project docs\n\n| Doc | Covers |\n\n### Project docs extra\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/proj2"
fields "$TMP/new2" "$TMP/proj2" "$TMP/old"
check "a field new under a subsection the project has is listed" 'listed "- **Pinned**: \`<a library>\`" && listed "| Library | URL |"'

# A project AGENTS.md without markers gets the skeleton's § Project appended
# after its own: every § Project outside the block counts.
{ printf '# Ours\n\n## Project\n\n- **Registry**: npm\n\n'; cat "$TMP/new"; } > "$TMP/appended"
fields "$TMP/new" "$TMP/appended" "$TMP/old"
check "every § Project outside the block counts" '[ ! -s "$TMP/out" ]'

# A `## ` line inside a fence does not end § Project: the field after it counts.
printf '## Project\n\n- **Stack**: x\n\n```md\n## Example\n```\n\n- **After**: `<y>`\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/fenced"
printf '## Project\n\n- **Stack**: Go\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/proj3"
fields "$TMP/fenced" "$TMP/proj3"
check "a fenced ## line does not end § Project" 'listed "- **After**: \`<y>\`"'
check "and a filled field before it is still present (must remain allowed)" '! grep -q Stack "$TMP/out"'

printf '## Project\n\n- **Stack**: \xff\n' > "$TMP/latin1"
fields "$TMP/new" "$TMP/latin1"; rc=$?
check "a file that is not UTF-8 is an error naming it" '[ $rc -eq 2 ] && grep -q latin1 "$TMP/err" && ! grep -q Traceback "$TMP/err"'

fields "$TMP/new" "$TMP/missing"; rc=$?
check "an unreadable file is an error, not an empty answer" '[ $rc -eq 2 ] && grep -q missing "$TMP/err"'

echo "project-fields: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
