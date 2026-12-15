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

# --off: the skeleton's § Project fields line-tagged with a module the
# project turned off are not listed; the tag never reaches a listed line.
cat > "$TMP/tagged" <<'EOF2'
## Project

- **Stack**: `<language>`
- **Per-lot overrides**: `<PORT>` <!-- module:lots -->
- **Coverage threshold**: `<x>` <!-- module:tdd -->
- **Without lots**: `<y>` <!-- module:!lots -->

### Cloud data <!-- module:terraform -->

- **Under terraform**: `<z>`

<!-- skeleton:begin -->
<!-- skeleton:end -->
EOF2
fields --off "lots terraform" "$TMP/tagged" "$TMP/proj3"; rc=$?
check "--off: a field tagged with an off module is not listed" \
    '[ $rc -eq 0 ] && ! grep -q "Per-lot" "$TMP/out" && ! grep -q "Cloud data" "$TMP/out"'
check "--off: a field tagged with an on module is listed, its tag stripped" \
    'listed "- **Coverage threshold**: \`<x>\`"'
check "--off: a field tagged !slug of an off module is listed" 'listed "- **Without lots**: \`<y>\`"'
check "--off: a field under an off subsection is not listed either" '! grep -q "Under terraform" "$TMP/out"'
check "--off: nothing listed carries a module tag" '! grep -q "module:" "$TMP/out"'
fields "$TMP/tagged" "$TMP/proj3"; rc=$?
check "without --off every tagged field is listed, untagged (must remain allowed)" \
    '[ $rc -eq 0 ] && listed "- **Per-lot overrides**: \`<PORT>\`" && listed "### Cloud data" && ! grep -q "Without lots" "$TMP/out" && ! grep -q "module:" "$TMP/out"'
check "and without --off a !slug field is not listed, every module being on" '! grep -q "Without lots" "$TMP/out"'
# A project that filled a tagged field in carries it untagged: it is present.
printf '## Project\n\n- **Stack**: Go\n- **Coverage threshold**: 80\n\n### Cloud data\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n' > "$TMP/proj4"
fields "$TMP/tagged" "$TMP/proj4"
check "a tagged field the project carries untagged is present" '! grep -q "Coverage" "$TMP/out" && ! grep -q "Cloud data" "$TMP/out"'
# A field tagged in the previous skeleton may have been off then: a module
# turned on since brings its field, so a tagged old field is not "removed here".
fields "$TMP/tagged" "$TMP/proj3" "$TMP/tagged"
check "a field tagged in the previous skeleton is still listed when missing" 'listed "- **Per-lot overrides**: \`<PORT>\`"'
check "and an untagged one the previous skeleton had is not (must remain allowed)" '! grep -q "Stack" "$TMP/out"'
fields --off "Bad_slug" "$TMP/tagged" "$TMP/proj3"; rc=$?
check "--off with a malformed slug is a usage error" '[ $rc -eq 2 ] && grep -q Bad_slug "$TMP/err"'

# The grammar is .skeleton/agents-block's, loaded only when a tag or --off
# needs it: a tree carrying this script alone still compares untagged fields.
mkdir -p "$TMP/alone/.github/scripts" && cp "$HERE/project-fields" "$TMP/alone/.github/scripts/"
# A fence is read by agents-block's predicate too, so only a fence-free tree is that lean.
for f in new proj old; do sed '/^ *```/d' "$TMP/$f" > "$TMP/$f-nofence"; done
python3 "$TMP/alone/.github/scripts/project-fields" "$TMP/new-nofence" "$TMP/proj-nofence" "$TMP/old-nofence" > "$TMP/out" 2> "$TMP/err"; rc=$?
check "without agents-block beside it, untagged fenceless fields still compare (must remain allowed)" \
    '[ $rc -eq 0 ] && listed "### Project libraries"'
python3 "$TMP/alone/.github/scripts/project-fields" "$TMP/new" "$TMP/proj" "$TMP/old" > "$TMP/out" 2> "$TMP/err"; rc=$?
check "without agents-block, a fence is an error naming it, never a guessed boundary" \
    '[ $rc -eq 2 ] && grep -q "agents-block" "$TMP/err" && ! grep -q Traceback "$TMP/err"'
python3 "$TMP/alone/.github/scripts/project-fields" "$TMP/tagged" "$TMP/proj3" > "$TMP/out" 2> "$TMP/err"; rc=$?
check "without agents-block, a tagged field is an error naming it, never an untagged guess" \
    '[ $rc -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "agents-block" "$TMP/err" && ! grep -q Traceback "$TMP/err"'

# § Project does not end inside a ~~~ fence holding a heading.
printf '## Project\n\n~~~md\n## Example\n~~~\n\n- **Kept**: x\n\n## Other\n\n- **Dropped**: y\n' > "$TMP/tilde"
python3 "$HERE/project-fields" "$TMP/tilde" "$TMP/tilde" > "$TMP/out" 2> "$TMP/err"; rc=$?
check "a ~~~ fence holding a heading does not end § Project (the field after it is read)" \
    '[ $rc -eq 0 ] && ! grep -q Traceback "$TMP/err"'
python3 - "$HERE" "$TMP/tilde" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("pf", sys.argv[1] + "/project-fields")
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("pf", loader)); loader.exec_module(mod)
keys = [k for k, *_ in mod.fields(open(sys.argv[2]).read())]
sys.exit(0 if ("b", "Kept") in keys and ("b", "Dropped") not in keys else 1)
PY
check "fields() reads the field after a ~~~ fence and none of the next section" '[ $? -eq 0 ]'

# A 4-backtick fence holding a 3-backtick block with a heading does not end § Project.
printf '## Project\n\n````md\n```\n## Example heading\n```\n````\n\n- **Kept**: x\n\n## Other\n\n- **Dropped**: y\n' > "$TMP/long"
python3 - "$HERE" "$TMP/long" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("pf", sys.argv[1] + "/project-fields")
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("pf", loader)); loader.exec_module(mod)
keys = [k for k, *_ in mod.fields(open(sys.argv[2]).read())]
sys.exit(0 if ("b", "Kept") in keys and ("b", "Dropped") not in keys else 1)
PY
check "a 3-backtick block inside a 4-backtick fence does not end it, so its heading does not end § Project" '[ $? -eq 0 ]'

# A fence opened on a list-marker line hides the field it holds; the field after it is read.
printf '## Project\n\n- ```md\n  - **Fake**: x\n  ```\n- 1. ```md\n     - **Fake2**: y\n     ```\n- **Real**: z\n\n## Other\n' > "$TMP/mfence"
python3 - "$HERE" "$TMP/mfence" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("pf", sys.argv[1] + "/project-fields")
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("pf", loader)); loader.exec_module(mod)
keys = [k for k, *_ in mod.fields(open(sys.argv[2]).read())]
sys.exit(0 if ("b", "Real") in keys and ("b", "Fake") not in keys and ("b", "Fake2") not in keys else 1)
PY
check "a fence opened on a list-marker line holds its example field; the real field after it is read" '[ $? -eq 0 ]'

echo "project-fields: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
