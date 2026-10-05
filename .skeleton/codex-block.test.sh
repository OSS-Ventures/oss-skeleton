#!/bin/bash
# Self-check for .skeleton/codex-block. Run: bash .skeleton/codex-block.test.sh
#
# Hermetic: every input is written under mktemp by this script, except the one
# case that checks the skeleton's own .codex/rules/default.rules is already in
# the block shape. When the Codex CLI is on PATH, the rule files the helper
# produces are also handed to `codex execpolicy check`, so "valid rule syntax"
# is Codex's verdict rather than this script's reading; without it those cases
# fall back to a textual check and say so.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELPER=$ROOT/.skeleton/codex-block
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

# run_block [args…] — runs the helper, stdout in $TMP/out, stderr in $TMP/err,
# exit status in $rc.
run_block() { "${RUNNER:-$HELPER}" "$@" >"$TMP/out" 2>"$TMP/err"; rc=$?; }

HAS_CODEX=0
if command -v codex >/dev/null 2>&1 && codex execpolicy check --help >/dev/null 2>&1; then HAS_CODEX=1; fi
# codex_decision <rules> <tokens…> — prints Codex's decision for the command,
# "none" when no rule matched, "error" when the file did not parse.
codex_decision() {
    local rules=$1; shift
    local json
    json=$(codex execpolicy check --rules "$rules" "$@" 2>/dev/null) || { echo error; return; }
    python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("decision", "none"))' "$json"
}

echo "skeleton codex-block"

check "the helper exists and is executable" '[ -x "$HELPER" ]'

# --- fixtures -------------------------------------------------------------------
cat >"$TMP/skel.rules" <<'EOF'
# a header the skeleton does not own
# skeleton:begin
# skeleton rules
prefix_rule(pattern = ["git", "status"], decision = "allow", justification = "Repository Git workflow is allowed")

prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")
# skeleton:end
# a footer the skeleton does not own
EOF

cat >"$TMP/empty.json" <<'EOF'
{"version": 1, "toolchain": {"profiles": {"base": []}}}
EOF

cat >"$TMP/perms.json" <<'EOF'
{
  "version": 1,
  "toolchain": {"profiles": {"base": []}},
  "command_permissions": {
    "test": ["npm test", "npx vitest run"],
    "build": ["npm run build"],
    "lint": ["npm run lint", "npm test"]
  }
}
EOF

cat >"$TMP/project.rules" <<'EOF'
# project header, kept
prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project's own")
# skeleton:begin
prefix_rule(pattern = ["git", "push"], decision = "allow", justification = "stale skeleton line")
# skeleton:end

# project footer, kept
prefix_rule(pattern = ["make", "lint"], decision = "allow", justification = "project's own")
EOF

SKEL_BLOCK='# skeleton rules
prefix_rule(pattern = ["git", "status"], decision = "allow", justification = "Repository Git workflow is allowed")

prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")'

MIRROR='# Generated from .skeleton/project.json command_permissions by .skeleton/codex-block; edit that file, not these lines.
prefix_rule(pattern = ["npm", "test"], decision = "allow", justification = "Project test command (command_permissions)")
prefix_rule(pattern = ["npx", "vitest", "run"], decision = "allow", justification = "Project test command (command_permissions)")
prefix_rule(pattern = ["npm", "run", "build"], decision = "allow", justification = "Project build command (command_permissions)")
prefix_rule(pattern = ["npm", "run", "lint"], decision = "allow", justification = "Project lint command (command_permissions)")'

# --- the block is replaced, the project's lines are kept ---------------------------
run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/empty.json"
printf '%s\n' '# project header, kept' \
    'prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project'"'"'s own")' \
    '# skeleton:begin' "$SKEL_BLOCK" '# skeleton:end' '' '# project footer, kept' \
    'prefix_rule(pattern = ["make", "lint"], decision = "allow", justification = "project'"'"'s own")' \
    >"$TMP/want-replaced"
check "a marked project file exits 0" '[ "$rc" -eq 0 ]'
check "the block is replaced by the skeleton block and every outside line is kept verbatim" \
    'cmp -s "$TMP/out" "$TMP/want-replaced"'
check "the stale line inside the old block is gone" '! grep -q "stale skeleton line" "$TMP/out"'
check "lines outside the skeleton file's markers are not the skeleton's and are not copied" \
    '! grep -q "a header the skeleton does not own\|a footer the skeleton does not own" "$TMP/out"'
check "a marked project file prints nothing on stderr" '[ ! -s "$TMP/err" ]'
check "the helper never writes the project file" \
    'grep -q "stale skeleton line" "$TMP/project.rules"'

# --- the generated Bash mirror ----------------------------------------------------
run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/perms.json"
printf '%s\n' '# skeleton:begin' "$SKEL_BLOCK" "$MIRROR" '# skeleton:end' >"$TMP/want-block"
sed -n '/^# skeleton:begin$/,/^# skeleton:end$/p' "$TMP/out" >"$TMP/got-block"
check "command_permissions renders one rule per prefix, test then build then lint, at the end of the block" \
    'cmp -s "$TMP/got-block" "$TMP/want-block"'
check "a prefix granted under two kinds renders once" \
    '[ "$(grep -c "pattern = \[\"npm\", \"test\"\]" "$TMP/out")" -eq 1 ]'
check "the generated mirror leaves the project lines alone" \
    'grep -q "^# project footer, kept$" "$TMP/out" && grep -q "^# project header, kept$" "$TMP/out"'
run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/empty.json"
check "no command_permissions renders no mirror line, not even its comment" \
    '! grep -q "command_permissions" "$TMP/out"'

if [ "$HAS_CODEX" -eq 1 ]; then
    "$HELPER" "$TMP/skel.rules" "$TMP/project.rules" "$TMP/perms.json" >"$TMP/mirror.rules"
    check "codex execpolicy allows a mirrored test command" \
        '[ "$(codex_decision "$TMP/mirror.rules" npx vitest run --watch=false)" = allow ]'
    check "codex execpolicy allows a mirrored lint command" \
        '[ "$(codex_decision "$TMP/mirror.rules" npm run lint)" = allow ]'
    check "codex execpolicy still matches nothing for an ungranted command (must stay unmatched)" \
        '[ "$(codex_decision "$TMP/mirror.rules" npm publish)" = none ]'
else
    echo "  skip codex execpolicy checks: codex is not on PATH; the rule format is asserted textually above"
fi

# --- a prefix with every grammar-legal character -------------------------------------
cat >"$TMP/legal.json" <<'EOF'
{"version": 1, "toolchain": {"profiles": {"base": []}},
 "command_permissions": {"test": ["./bin/run_tests.sh --scope=@org/pkg+v1.2:unit -x"]}}
EOF
run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/legal.json"
check "a prefix using every character the grammar allows renders" '[ "$rc" -eq 0 ]'
check "it renders as one token per word, each a plain double-quoted string" \
    'grep -qxF "prefix_rule(pattern = [\"./bin/run_tests.sh\", \"--scope=@org/pkg+v1.2:unit\", \"-x\"], decision = \"allow\", justification = \"Project test command (command_permissions)\")" "$TMP/out"'
if [ "$HAS_CODEX" -eq 1 ]; then
    cp "$TMP/out" "$TMP/legal.rules"
    check "codex execpolicy parses that rule and allows the command" \
        '[ "$(codex_decision "$TMP/legal.rules" ./bin/run_tests.sh --scope=@org/pkg+v1.2:unit -x)" = allow ]'
fi

# --- first conversion of an unmarked project file --------------------------------------
cat >"$TMP/unmarked.rules" <<'EOF'
# skeleton rules
prefix_rule(pattern = ["git", "status"], decision = "allow", justification = "Repository Git workflow is allowed")
prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project's own")

prefix_rule(pattern = ["npm", "test"], decision = "allow", justification = "Project test command (command_permissions)")
prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")
# a project comment
EOF
run_block "$TMP/skel.rules" "$TMP/unmarked.rules" "$TMP/perms.json"
printf '%s\n' '# skeleton:begin' "$SKEL_BLOCK" "$MIRROR" '# skeleton:end' \
    'prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project'"'"'s own")' \
    '# a project comment' >"$TMP/want-converted"
check "an unmarked project file converts with exit 0" '[ "$rc" -eq 0 ]'
check "lines identical to the block (the mirror included) move into it; the rest stay below it, in order" \
    'cmp -s "$TMP/out" "$TMP/want-converted"'
check "stderr lists each line kept outside the block" \
    'grep -qF "prefix_rule(pattern = [\"make\", \"test\"]" "$TMP/err" && grep -qF "# a project comment" "$TMP/err"'
check "stderr does not list a line that moved" '! grep -qF "[\"git\", \"status\"]" "$TMP/err"'
"$HELPER" "$TMP/skel.rules" "$TMP/unmarked.rules" "$TMP/perms.json" >"$TMP/converted.rules" 2>/dev/null
run_block "$TMP/skel.rules" "$TMP/converted.rules" "$TMP/perms.json"
check "a converted file is a fixed point" 'cmp -s "$TMP/out" "$TMP/converted.rules"'

: >"$TMP/empty.rules"
run_block "$TMP/skel.rules" "$TMP/empty.rules" "$TMP/empty.json"
printf '%s\n' '# skeleton:begin' "$SKEL_BLOCK" '# skeleton:end' >"$TMP/want-empty"
check "an empty project file becomes the block alone" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want-empty"'

# --- marker errors, each beside a case that must keep working ------------------------
marker_case() {   # marker_case <name> <file-role skel|project> <content>
    printf '%s\n' "$3" >"$TMP/case.rules"
    if [ "$2" = skel ]; then run_block "$TMP/case.rules" "$TMP/project.rules" "$TMP/empty.json"
    else run_block "$TMP/skel.rules" "$TMP/case.rules" "$TMP/empty.json"; fi
    check "refused with exit 2: $1" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ] && [ ! -s "$TMP/out" ]'
}
marker_case "the skeleton file has no markers" skel 'prefix_rule(pattern = ["rg"], decision = "allow")'
marker_case "the skeleton file has two begin markers" skel $'# skeleton:begin\n# skeleton:begin\nx\n# skeleton:end'
marker_case "the skeleton file has an end before its begin" skel $'# skeleton:end\nx\n# skeleton:begin'
marker_case "the project file has a begin and no end" project $'# skeleton:begin\nx'
marker_case "the project file has an end and no begin" project $'x\n# skeleton:end'
marker_case "the project file has two blocks" project $'# skeleton:begin\n# skeleton:end\n# skeleton:begin\n# skeleton:end'
marker_case "the project file has an end before its begin" project $'# skeleton:end\n# skeleton:begin'
marker_case "a marker with a trailing space" project $'# skeleton:begin \n# skeleton:end'
marker_case "an indented marker" project $'  # skeleton:begin\n# skeleton:end'
marker_case "a marker with a carriage return" project $'# skeleton:begin\r\n# skeleton:end'
marker_case "a marker spelled without its space" project $'#skeleton:end\n# skeleton:begin\n# skeleton:end'

printf '%s\n' '# the block opens at a "# skeleton:begin" line' '# skeleton:begin' '# skeleton:end' \
    'x = 1  # skeleton:end is only a marker on its own line' >"$TMP/case.rules"
run_block "$TMP/skel.rules" "$TMP/case.rules" "$TMP/empty.json"
check "the marker words inside a longer line are ordinary text (must remain allowed)" \
    '[ "$rc" -eq 0 ] && grep -qxF "x = 1  # skeleton:end is only a marker on its own line" "$TMP/out"'

# --- project.json errors ----------------------------------------------------------------
json_case() {   # json_case <name> <json>
    printf '%s\n' "$2" >"$TMP/case.json"
    run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/case.json"
    check "refused with exit 2: $1" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ] && [ ! -s "$TMP/out" ]'
}
json_case "project.json is not JSON" '{"version": 1,'
json_case "project.json has the wrong version" '{"version": 2, "toolchain": {"profiles": {"base": []}}}'
json_case "a prefix carrying a double quote" \
    '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {"test": ["npm \"x"]}}'
json_case "a prefix carrying a closing bracket" \
    '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {"test": ["npm ]x"]}}'
json_case "a prefix opening with a dash" \
    '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {"test": ["-rf"]}}'
json_case "an unknown permission kind" \
    '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {"deploy": ["make deploy"]}}'
json_case "a toolchain step the renderer refuses" \
    '{"version": 1, "toolchain": {"profiles": {"base": [{"run": ["x"], "env": {}}]}}}'

# Without .skeleton/render beside it, the helper falls back to its own minimal
# check, which still guards everything the rule file is built from.
mkdir -p "$TMP/alone"
cp "$HELPER" "$TMP/alone/codex-block"
RUNNER=$TMP/alone/codex-block run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/perms.json"
check "without render beside it, a valid project.json still renders (must remain allowed)" \
    '[ "$rc" -eq 0 ] && grep -qF "[\"npx\", \"vitest\", \"run\"]" "$TMP/out"'
printf '%s\n' '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {"test": ["npm \"x"]}}' >"$TMP/case.json"
RUNNER=$TMP/alone/codex-block run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/case.json"
check "without render beside it, a prefix outside the grammar is still refused" '[ "$rc" -eq 2 ]'
printf '%s\n' '{"version": 2}' >"$TMP/case.json"
RUNNER=$TMP/alone/codex-block run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/case.json"
check "without render beside it, the wrong version is still refused" '[ "$rc" -eq 2 ]'
printf '%s\n' '{"version": 1, "version": 1, "toolchain": {"profiles": {"base": []}}}' >"$TMP/case.json"
RUNNER=$TMP/alone/codex-block run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/case.json"
check "without render beside it, a duplicate key is still refused" '[ "$rc" -eq 2 ]'

# --- unreadable inputs -------------------------------------------------------------------
run_block "$TMP/missing.rules" "$TMP/project.rules" "$TMP/empty.json"
check "refused with exit 2: the skeleton rules file is missing" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
run_block "$TMP/skel.rules" "$TMP/missing.rules" "$TMP/empty.json"
check "refused with exit 2: the project rules file is missing" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/missing.json"
check "refused with exit 2: project.json is missing" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
printf '\xff\xfe\n' >"$TMP/binary.rules"
run_block "$TMP/skel.rules" "$TMP/binary.rules" "$TMP/empty.json"
check "refused with exit 2: the project rules file is not UTF-8" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
run_block "$TMP/skel.rules" "$TMP/project.rules"
check "refused with exit 2: a missing argument" '[ "$rc" -eq 2 ]'

# --- idempotence and --check ----------------------------------------------------------------
"$HELPER" "$TMP/skel.rules" "$TMP/project.rules" "$TMP/perms.json" >"$TMP/once.rules"
"$HELPER" "$TMP/skel.rules" "$TMP/once.rules" "$TMP/perms.json" >"$TMP/twice.rules"
check "a second run over its own output changes nothing" 'cmp -s "$TMP/once.rules" "$TMP/twice.rules"'

run_block --check "$TMP/skel.rules" "$TMP/once.rules" "$TMP/perms.json"
check "--check exits 0 when the project file already equals the output" '[ "$rc" -eq 0 ]'
check "--check prints nothing on stdout when it passes" '[ ! -s "$TMP/out" ]'
run_block --check "$TMP/skel.rules" "$TMP/project.rules" "$TMP/perms.json"
check "--check exits 1 when the block is stale" '[ "$rc" -eq 1 ] && [ -s "$TMP/out" ]'
run_block --check "$TMP/skel.rules" "$TMP/once.rules" "$TMP/empty.json"
check "--check exits 1 when command_permissions changed under an unchanged block" '[ "$rc" -eq 1 ]'
run_block --check "$TMP/skel.rules" "$TMP/unmarked.rules" "$TMP/perms.json"
check "--check exits 1 on a file not yet converted" '[ "$rc" -eq 1 ]'
run_block --check "$TMP/skel.rules" "$TMP/missing.rules" "$TMP/perms.json"
check "--check exits 2, not 1, on an unreadable file" '[ "$rc" -eq 2 ]'
cp "$TMP/once.rules" "$TMP/once-before"
run_block --check "$TMP/skel.rules" "$TMP/once.rules" "$TMP/perms.json"
check "--check writes nothing" 'cmp -s "$TMP/once.rules" "$TMP/once-before"'

# --- the skeleton's own rules file ----------------------------------------------------------
OWN=$ROOT/.codex/rules/default.rules
run_block --check "$OWN" "$OWN" "$TMP/empty.json"
check "the skeleton's own default.rules is in the block shape and a fixed point" '[ "$rc" -eq 0 ]'
check "its project placeholder line sits outside the block" \
    '[ "$(tail -n 1 "$OWN")" = "# <lint / typecheck / test / coverage commands go here once the stack exists>" ]'
if [ "$HAS_CODEX" -eq 1 ]; then
    check "codex execpolicy parses it and still allows git status" \
        '[ "$(codex_decision "$OWN" git status)" = allow ]'
    check "codex execpolicy still leaves codex exec unmatched" \
        '[ "$(codex_decision "$OWN" codex exec hello)" = none ]'
fi

echo
echo "codex-block: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
