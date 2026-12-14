#!/bin/bash
# Self-check for .skeleton/codex-block. Run: bash .skeleton/codex-block.test.sh
#
# Hermetic: every input is written under mktemp by this script, except the
# cases that run the skeleton's own .codex/rules/default.rules through the
# helper. When the Codex CLI is on PATH, the rule files the helper produces are
# also handed to `codex execpolicy check`, so "valid rule syntax" is Codex's
# verdict rather than this script's reading; without it those cases are skipped
# and say so.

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
run_block() { "$HELPER" "$@" >"$TMP/out" 2>"$TMP/err"; rc=$?; }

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
#
prefix_rule(pattern = ["git", "status"], decision = "allow", justification = "Repository Git workflow is allowed")

prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")
# skeleton:end
# a footer the skeleton does not own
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
#
prefix_rule(pattern = ["git", "status"], decision = "allow", justification = "Repository Git workflow is allowed")

prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")'

# --- the block is replaced, the project's lines are kept ---------------------------
run_block "$TMP/skel.rules" "$TMP/project.rules"
printf '%s\n' '# project header, kept' \
    'prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project'"'"'s own")' \
    '# skeleton:begin' "$SKEL_BLOCK" '# skeleton:end' '' '# project footer, kept' \
    'prefix_rule(pattern = ["make", "lint"], decision = "allow", justification = "project'"'"'s own")' \
    >"$TMP/want-replaced"
check "a marked project file exits 0" '[ "$rc" -eq 0 ]'
check "the block is replaced by the skeleton block and every outside line is kept verbatim" \
    'cmp -s "$TMP/out" "$TMP/want-replaced"'
check "the stale allow line inside the old block is gone" '! grep -q "stale skeleton line" "$TMP/out"'
check "lines outside the skeleton file's markers are not the skeleton's and are not copied" \
    '! grep -q "a header the skeleton does not own\|a footer the skeleton does not own" "$TMP/out"'
check "the helper never writes the project file" \
    'grep -q "stale skeleton line" "$TMP/project.rules"'

# --- lines dropped from the block are listed; a dropped guard is refused ------------
check "a stale allow line dropped from the block is listed on stderr with its file and line" \
    'grep -qxF "codex-block: dropped from the block ($TMP/project.rules:4): prefix_rule(pattern = [\"git\", \"push\"], decision = \"allow\", justification = \"stale skeleton line\")" "$TMP/err"'
check "only the dropped line is listed" '[ "$(wc -l <"$TMP/err")" -eq 1 ]'

"$HELPER" "$TMP/skel.rules" "$TMP/project.rules" >"$TMP/current.rules" 2>/dev/null
run_block "$TMP/skel.rules" "$TMP/current.rules"
check "a block already equal to the skeleton's drops nothing and prints nothing on stderr" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'

guard_case() {   # guard_case <name> <old block body, one line per arg…>
    local name=$1; shift
    printf '%s\n' '# project header' '# skeleton:begin' "$@" '# skeleton:end' '# project footer' >"$TMP/guard.rules"
    cp "$TMP/guard.rules" "$TMP/guard-before"
    run_block "$TMP/skel.rules" "$TMP/guard.rules"
    check "refused with exit 2, nothing printed: $name" \
        '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "non-allow" "$TMP/err" && cmp -s "$TMP/guard.rules" "$TMP/guard-before"'
}
guard_case "a forbidden rule the new block would drop" \
    'prefix_rule(pattern = ["git", "push"], decision = "forbidden", justification = "project guard")'
guard_case "a prompt rule the new block would drop" \
    'prefix_rule(pattern = ["git", "push"], decision = "prompt")'
guard_case "a forbidden rule written single-quoted" \
    "prefix_rule(pattern = ['npm', 'publish'], decision = 'forbidden')"
guard_case "a forbidden rule spread over several lines" \
    'prefix_rule(' '    pattern = ["npm", "publish"],' '    decision = "forbidden",' ')'
guard_case "a decision that is not a string literal" \
    'prefix_rule(pattern = ["npm", "publish"], decision = GUARD)'
check "the refusal names the guard line" 'grep -qF "decision = GUARD" "$TMP/err"'

printf '%s\n' '# skeleton:begin' 'prefix_rule(pattern = ["git", "push"], decision = "forbidden")' '# skeleton:end' >"$TMP/guard.rules"
run_block --check "$TMP/skel.rules" "$TMP/guard.rules"
check "--check exits 2, not 1, when the update would drop a guard" '[ "$rc" -eq 2 ]'

printf '%s\n' '# skeleton:begin' 'prefix_rule(pattern = ["npm", "publish"])' \
    '# was: decision = "forbidden" on git push' '# skeleton:end' >"$TMP/guard.rules"
run_block "$TMP/skel.rules" "$TMP/guard.rules"
check "a dropped rule with no decision (Codex defaults it to allow) and a comment naming one are listed, not refused (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ "$(grep -c "dropped from the block" "$TMP/err")" -eq 2 ]'

printf '%s\n' '# skeleton:begin' 'prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")' \
    '# skeleton:end' 'prefix_rule(pattern = ["git", "push"], decision = "forbidden")' >"$TMP/guard.rules"
run_block "$TMP/skel.rules" "$TMP/guard.rules"
check "a forbidden rule below the end marker is the project's and survives untouched (must remain allowed)" \
    '[ "$rc" -eq 0 ] && grep -qxF "prefix_rule(pattern = [\"git\", \"push\"], decision = \"forbidden\")" "$TMP/out" && [ ! -s "$TMP/err" ]'

printf '%s\n' '# skeleton:begin' 'prefix_rule(pattern = ["git", "push"], decision = "forbidden")' '# skeleton:end' >"$TMP/guard-skel.rules"
cp "$TMP/guard-skel.rules" "$TMP/guard.rules"
run_block "$TMP/guard-skel.rules" "$TMP/guard.rules"
check "a forbidden rule the new skeleton block still carries is not dropped (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'

# --- the skeleton's real rules no longer allow rg or git fetch: a project holding them loses them
# The old block (the previous skeleton file's rg and git fetch allow lines) is replaced by
# the real shipped rules: both lines are listed as dropped, nothing is refused (they are
# allow lines, not guards), and neither is in the result.
REALRULES=$ROOT/.codex/rules/default.rules
{ echo '# skeleton:begin'
  echo 'prefix_rule(pattern = ["git", "fetch"], decision = "allow", justification = "Repository Git workflow is allowed")'
  echo 'prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")'
  echo '# skeleton:end'; } >"$TMP/old-real.rules"
run_block "$REALRULES" "$TMP/old-real.rules"
check "a project block holding the old rg and git fetch allow lines is synced without refusal, both listed as dropped" \
    '[ "$rc" -eq 0 ] && [ "$(grep -c "dropped from the block" "$TMP/err")" -eq 2 ] && grep -qF "[\"rg\"]" "$TMP/err" && grep -qF "[\"git\", \"fetch\"]" "$TMP/err"'
check "…and the synced file allows neither (the real rules still allow git status, must remain allowed)" \
    '! grep -qE "pattern = \[\"rg\"\]|pattern = \[\"git\", \"fetch\"\]" "$TMP/out" && grep -qF "[\"git\", \"status\"]" "$TMP/out"'

# --- a widened skeleton guard is a replaced guard, not a dropped one -------------------
# The previous skeleton file tells the skeleton's own earlier lines from the project's.
TF_OLD3='prefix_rule(pattern = [["tf-apply", "run"], ["./.claude/bin/tf-apply", "run"], ["../.claude/bin/tf-apply", "run"]], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
TF_NEW4='prefix_rule(pattern = [["tf-apply", "run"], ["./.claude/bin/tf-apply", "run"], ["../.claude/bin/tf-apply", "run"], ["../../../.claude/bin/tf-apply", "run"]], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
TF_PLAN='prefix_rule(pattern = [["tf-apply", "plan"]], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
TAINT='prefix_rule(pattern = ["terraform", "taint"], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
block_file() {   # block_file <path> <lines...>
    local f=$1; shift
    printf '%s\n' '# skeleton:begin' "$@" '# skeleton:end' >"$f"
}
rep_run() {   # builds on rep-skel / rep-prev (optional) / rep.rules
    cp "$TMP/rep.rules" "$TMP/rep-before"
    if [ -f "$TMP/rep-prev.rules" ]; then run_block "$@" --previous "$TMP/rep-prev.rules" "$TMP/rep-skel.rules" "$TMP/rep.rules"
    else run_block "$@" "$TMP/rep-skel.rules" "$TMP/rep.rules"; fi
}
refused() { [ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q "non-allow" "$TMP/err" && cmp -s "$TMP/rep.rules" "$TMP/rep-before"; }
block_file "$TMP/rep-skel.rules" "$TF_NEW4"; block_file "$TMP/rep-prev.rules" "$TF_OLD3"; block_file "$TMP/rep.rules" "$TF_OLD3"
rep_run
check "the real upgrade (old line in the block and in the previous skeleton, widened in the new) composes, exit 0 (must remain allowed)" \
    '[ "$rc" -eq 0 ] && grep -qF "../../../.claude/bin/tf-apply" "$TMP/out" && [ "$(grep -c "tf-apply" "$TMP/out")" -eq 1 ]'
check "the replaced guard is listed on stderr as replaced, not refused" \
    'grep -q "replaced in the block" "$TMP/err" && ! grep -q "non-allow" "$TMP/err"'
rep_run --check
check "--check on the widened guard agrees: exit 1 (a difference), not a refusal" '[ "$rc" -eq 1 ]'

rm -f "$TMP/rep-prev.rules"
rep_run
check "(D) no previous file: the same widened guard is refused" 'refused'
check "(D) the refusal says why" 'grep -q "no previous skeleton file" "$TMP/err"'

block_file "$TMP/rep-prev.rules" "$TF_OLD3"
block_file "$TMP/rep.rules" 'prefix_rule(pattern = ["terraform", "destroy"], decision = "prompt", justification = "Destroys infrastructure")'
rep_run
check "a guard with no counterpart in the new block is refused" 'refused'

block_file "$TMP/rep.rules" "$TF_OLD3"
block_file "$TMP/rep-skel.rules" "${TF_NEW4/decision = \"prompt\"/decision = \"allow\"}"
rep_run
check "a counterpart with the same justification but decision prompt turned allow is refused" 'refused'

block_file "$TMP/rep-skel.rules" "${TF_NEW4/a human confirms/anyone confirms}"
rep_run
check "a counterpart with a different justification is refused" 'refused'

block_file "$TMP/rep-skel.rules" "${TF_NEW4/decision = \"prompt\"/decision = \"forbidden\"}"
rep_run
check "a counterpart whose decision changed to another guard is refused" 'refused'

block_file "$TMP/rep-skel.rules" "$TF_OLD3"; block_file "$TMP/rep.rules" "$TF_OLD3" "$TAINT"
rep_run
check "(A) the project's own guard in the block, with a copied skeleton justification, beside the unchanged skeleton line, is refused" \
    'refused && grep -qF "terraform\", \"taint" "$TMP/err"'

block_file "$TMP/rep-skel.rules" "$TF_NEW4"; block_file "$TMP/rep-prev.rules" "$TF_OLD3"; block_file "$TMP/rep.rules" "$TAINT"
rep_run
check "(A, only membership) a project guard the previous block lacks is refused though the new block holds a fresh counterpart for its key" \
    'refused && grep -q "; move it below" "$TMP/err"'

block_file "$TMP/rep-skel.rules" "$TF_PLAN"; block_file "$TMP/rep-prev.rules" "$TF_OLD3" "$TF_PLAN"; block_file "$TMP/rep.rules" "$TF_OLD3" "$TF_PLAN"
rep_run
check "an unchanged line of the previous block is no fresh counterpart: the skeleton removed the old line, so it is refused" 'refused'

block_file "$TMP/rep-skel.rules" "${TF_OLD3/a human confirms/anyone confirms}"; block_file "$TMP/rep-prev.rules" "$TF_OLD3"; block_file "$TMP/rep.rules" "$TF_OLD3"
rep_run
check "a skeleton rewording of its own guard refuses, saying it is the skeleton's own earlier line" \
    'refused && grep -q "skeleton.s own earlier line" "$TMP/err" && grep -q "Do not move it" "$TMP/err" && ! grep -q "; move it below" "$TMP/err"'
block_file "$TMP/rep-skel.rules" '# none'; block_file "$TMP/rep-prev.rules" "$TF_OLD3"; block_file "$TMP/rep.rules" "$TF_OLD3" "$TAINT"
rep_run
check "a mix (the skeleton's own removed line and a project's own guard, both refused) keeps the move-it-below advice" \
    'refused && grep -q "terraform\", \"taint" "$TMP/err" && grep -q "tf-apply" "$TMP/err" && grep -q "; move it below" "$TMP/err" && ! grep -q "Do not move it" "$TMP/err"'

block_file "$TMP/rep-skel.rules" "$TF_NEW4"; block_file "$TMP/rep-prev.rules" "$TF_OLD3" "$TF_PLAN"
block_file "$TMP/rep.rules" "$TF_OLD3" "$TF_PLAN"
rep_run
check "(A2) one new line replaces one old line, never two: the second old line is refused" 'refused && grep -qF "tf-apply\", \"plan" "$TMP/err"'

block_file "$TMP/rep-prev.rules" "$TF_OLD3"
block_file "$TMP/rep.rules" 'prefix_rule(pattern = [["tf-apply", "run"]], decision = "prompt", justification = "Applies a plan; a human confirms the digest")'
rep_run
check "(B) a copy of the skeleton guard the project narrowed (not in the previous skeleton file) is refused" 'refused'

C_LINE='prefix_rule(pattern = ["tf-apply", "run"], decision = "prompt") # justification = "Applies a plan; a human confirms the digest"'
block_file "$TMP/rep-prev.rules" "$C_LINE"; block_file "$TMP/rep.rules" "$C_LINE"
rep_run
check "(C) a guard whose only justification is in a trailing comment never matches" 'refused'

S_LINE='prefix_rule(pattern = ["a justification = \"Applies a plan; a human confirms the digest\""], decision = "prompt")'
block_file "$TMP/rep-prev.rules" "$S_LINE"; block_file "$TMP/rep.rules" "$S_LINE"
rep_run
check "(C) a justification text inside another string never matches" 'refused'

if [ "$HAS_CODEX" -eq 1 ]; then
    check "codex execpolicy parses the replaced file and allows a skeleton command" \
        '[ "$(codex_decision "$TMP/current.rules" git status)" = allow ]'
    check "codex execpolicy still matches nothing for an ungranted command (must stay unmatched)" \
        '[ "$(codex_decision "$TMP/current.rules" npm publish)" = none ]'
else
    echo "  skip codex execpolicy checks: codex is not on PATH"
fi

# --- first conversion of an unmarked project file --------------------------------------
cat >"$TMP/unmarked.rules" <<'EOF'
# skeleton rules
prefix_rule(pattern = ["git", "status"], decision = "allow", justification = "Repository Git workflow is allowed")
prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project's own")

#
prefix_rule(pattern = ["rg"], decision = "allow", justification = "Repository search is allowed")
# a project comment
EOF
run_block "$TMP/skel.rules" "$TMP/unmarked.rules"
printf '%s\n' '# skeleton:begin' "$SKEL_BLOCK" '# skeleton:end' \
    'prefix_rule(pattern = ["make", "test"], decision = "allow", justification = "project'"'"'s own")' \
    '' '#' '# a project comment' >"$TMP/want-converted"
check "an unmarked project file converts with exit 0" '[ "$rc" -eq 0 ]'
check "lines identical to the block move into it; the rest, blank and bare # lines included, stay below it in order" \
    'cmp -s "$TMP/out" "$TMP/want-converted"'
check "stderr lists each line moved into the block, with its file and line" \
    'grep -qxF "codex-block: moved into the block ($TMP/unmarked.rules:1): # skeleton rules" "$TMP/err" && grep -qxF "codex-block: moved into the block ($TMP/unmarked.rules:6): prefix_rule(pattern = [\"rg\"], decision = \"allow\", justification = \"Repository search is allowed\")" "$TMP/err"'
check "stderr lists each line kept outside the block" \
    'grep -qF "kept outside the block ($TMP/unmarked.rules:3): prefix_rule(pattern = [\"make\", \"test\"]" "$TMP/err" && grep -qF "kept outside the block ($TMP/unmarked.rules:7): # a project comment" "$TMP/err"'
check "a blank or bare # line is never absorbed, even though the block carries one" \
    '! grep -q "moved into the block ($TMP/unmarked.rules:[45])" "$TMP/err"'
"$HELPER" "$TMP/skel.rules" "$TMP/unmarked.rules" >"$TMP/converted.rules" 2>/dev/null
run_block "$TMP/skel.rules" "$TMP/converted.rules"
check "a converted file is a fixed point" 'cmp -s "$TMP/out" "$TMP/converted.rules" && [ ! -s "$TMP/err" ]'

: >"$TMP/empty.rules"
run_block "$TMP/skel.rules" "$TMP/empty.rules"
printf '%s\n' '# skeleton:begin' "$SKEL_BLOCK" '# skeleton:end' >"$TMP/want-empty"
check "an empty project file becomes the block alone" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want-empty"'

# --- marker errors, each beside a case that must keep working ------------------------
marker_case() {   # marker_case <name> <file-role skel|project> <content>
    printf '%s\n' "$3" >"$TMP/case.rules"
    if [ "$2" = skel ]; then run_block "$TMP/case.rules" "$TMP/project.rules"
    else run_block "$TMP/skel.rules" "$TMP/case.rules"; fi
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
run_block "$TMP/skel.rules" "$TMP/case.rules"
check "the marker words inside a longer line are ordinary text (must remain allowed)" \
    '[ "$rc" -eq 0 ] && grep -qxF "x = 1  # skeleton:end is only a marker on its own line" "$TMP/out"'

# --- arguments and unreadable inputs --------------------------------------------------------
run_block "$TMP/missing.rules" "$TMP/project.rules"
check "refused with exit 2: the skeleton rules file is missing" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
run_block "$TMP/skel.rules" "$TMP/missing.rules"
check "refused with exit 2: the project rules file is missing" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
printf '\xff\xfe\n' >"$TMP/binary.rules"
run_block "$TMP/skel.rules" "$TMP/binary.rules"
check "refused with exit 2: the project rules file is not UTF-8" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
run_block "$TMP/skel.rules"
check "refused with exit 2: a missing argument" '[ "$rc" -eq 2 ] && grep -q usage "$TMP/err"'
printf '%s\n' '{"version": 1}' >"$TMP/project.json"
run_block "$TMP/skel.rules" "$TMP/project.rules" "$TMP/project.json"
check "refused with exit 2: a third argument, so a caller still on the old arity fails loudly" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -q usage "$TMP/err"'

# --- idempotence and --check ----------------------------------------------------------------
"$HELPER" "$TMP/skel.rules" "$TMP/project.rules" >"$TMP/once.rules" 2>/dev/null
"$HELPER" "$TMP/skel.rules" "$TMP/once.rules" >"$TMP/twice.rules" 2>/dev/null
check "a second run over its own output changes nothing" 'cmp -s "$TMP/once.rules" "$TMP/twice.rules"'

run_block --check "$TMP/skel.rules" "$TMP/once.rules"
check "--check exits 0 when the project file already equals the output" '[ "$rc" -eq 0 ]'
check "--check prints nothing on stdout when it passes" '[ ! -s "$TMP/out" ]'
run_block --check "$TMP/skel.rules" "$TMP/project.rules"
check "--check exits 1 when the block is stale" '[ "$rc" -eq 1 ] && [ -s "$TMP/out" ]'
run_block --check "$TMP/skel.rules" "$TMP/unmarked.rules"
check "--check exits 1 on a file not yet converted" '[ "$rc" -eq 1 ]'
run_block --check "$TMP/skel.rules" "$TMP/missing.rules"
check "--check exits 2, not 1, on an unreadable file" '[ "$rc" -eq 2 ]'
cp "$TMP/once.rules" "$TMP/once-before"
run_block --check "$TMP/skel.rules" "$TMP/once.rules"
check "--check writes nothing" 'cmp -s "$TMP/once.rules" "$TMP/once-before"'

# --- the skeleton's own rules file ----------------------------------------------------------
OWN=$ROOT/.codex/rules/default.rules
run_block --check "$OWN" "$OWN"
check "the skeleton's own default.rules, checked against itself, is a fixed point" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'
check "its block no longer claims to append a generated mirror" '! grep -q "command_permissions — the prefixes\|appends one rule" "$OWN"'
# Below the end marker the file is the project's: only in the skeleton itself
# is that tail the skeleton's placeholder, so only there is it asserted. Which
# repository is the skeleton is read off its remote, as sync.test.lib.sh does.
is_skeleton() {
    case "$(git -C "$1" remote get-url origin 2>/dev/null)" in
        *[/:]OSS-Ventures/oss-skeleton|*[/:]OSS-Ventures/oss-skeleton.git) return 0 ;;
    esac
    return 1
}
if is_skeleton "$ROOT"; then
    sed -n '/^# skeleton:end$/,$p' "$OWN" >"$TMP/own-tail"
    check "its project placeholder sits below the end marker and points at settings.json's permissions.allow" \
        'grep -qF "permissions.allow" "$TMP/own-tail" && grep -qF "skeleton-hooks.md § Codex" "$TMP/own-tail"'
    check "the placeholder names no retired grant source: no command_permissions, no CI lane" \
        '! grep -qF "command_permissions" "$TMP/own-tail" && ! grep -qF "CI lane" "$TMP/own-tail"'
else
    echo "  skip the placeholder below the end marker: this is a project, and that tail is its own"
fi
# --- the shipped rules grant Codex no rg and no git fetch -----------------------------------
# A prefix_rule cannot be exact and Codex has no hook behind --pre or --upload-pack. The
# commands themselves are evaluated against the rules with the repo's own evaluator
# (PY_LOAD_RULES in .claude/bin/allowlist-reach, executed from its text, never re-spelled),
# not a reading of how a pattern starts: `["git"]`, `["git", ["fetch", "pull"]]` and
# `[["rg", "grep"]]` all reach them. Any top-level statement that is not a bare
# prefix_rule(...) call is refused (an alias or a loop would hide a rule). In the skeleton
# itself the WHOLE file is judged, since the tail reaches new projects by template copy; in a
# project, only its block. The suite reads .claude/bin/allowlist-reach and the rules file.
cat >"$TMP/pin.py" <<'PY'
import ast, re, sys
rules_path, tool_path, whole = sys.argv[1], sys.argv[2], sys.argv[3] == "whole"
src = open(tool_path, encoding="utf-8").read()
ns = {}
exec(re.search(r"^PY_LOAD_RULES='\n(.*?)\n'$", src, re.S | re.M).group(1), ns)
lines = open(rules_path, encoding="utf-8").read().split("\n")
if not whole:
    lines = lines[lines.index("# skeleton:begin") + 1:lines.index("# skeleton:end")]
text = "\n".join(lines)
for stmt in ast.parse(text).body:
    call = stmt.value if isinstance(stmt, ast.Expr) else None
    if not (isinstance(call, ast.Call) and isinstance(call.func, ast.Name) and call.func.id == "prefix_rule"):
        sys.exit("a top-level statement is not a bare prefix_rule(...) call, line %d" % stmt.lineno)
open(sys.argv[4], "w", encoding="utf-8").write(text + "\n")
rules = ns["load_rules"](sys.argv[4])
RANK = {"allow": 0, "prompt": 1, "forbidden": 2}
def decision(argv):
    got = "none"
    for pattern, d in rules:
        if ns["prefix_matches"](pattern, argv) and (got == "none" or RANK[d] > RANK[got]):
            got = d
    return got
for cmd in ("rg --pre ./x p f", "rg --hostname-bin ./x p f", "git fetch --upload-pack=./x ./r",
            "git fetch", "git fetch origin"):
    if decision(cmd.split()) == "allow":
        sys.exit("allowed: " + cmd)
for cmd in ("tofu init", "tofu init -backend=false", "terraform init", "terraform init -backend=false"):
    if decision(cmd.split()) == "allow":
        sys.exit("allowed: " + cmd)
for verb in ("plan", "validate", "fmt", "output", "show"):
    if decision(["tofu", verb]) != "allow":
        sys.exit("tofu %s is no longer allowed" % verb)
if decision(["git", "status"]) != "allow":
    sys.exit("git status is no longer allowed")
PY
pin() {  # pin <rules file> <whole|block>
    python3 -I "$TMP/pin.py" "$1" "$ROOT/.claude/bin/allowlist-reach" "$2" "$TMP/pin-text.rules" >"$TMP/pin.out" 2>&1
}
PIN_SCOPE=block; is_skeleton "$ROOT" && PIN_SCOPE=whole
check "the shipped rules ($PIN_SCOPE) allow none of rg, rg --pre, git fetch, git fetch --upload-pack, any init, and still allow tofu plan, validate, fmt, output, show and git status (must remain allowed)" \
    'pin "$OWN" "$PIN_SCOPE"'
GS='prefix_rule(pattern = ["git", "status"], decision = "allow")
prefix_rule(pattern = [["terraform", "tofu"], ["plan", "validate", "fmt", "output", "show"]], decision = "allow")'
pin_fixture() {  # pin_fixture <label> <rule text...>: the shape must fail the pin
    local label=$1; shift
    printf '%s\n' '# skeleton:begin' "$GS" "$@" '# skeleton:end' >"$TMP/pin-fixture.rules"
    check "the pin refuses $label" '! pin "$TMP/pin-fixture.rules" block'
}
pin_fixture 'a bare ["git"] allow' 'prefix_rule(pattern = ["git"], decision = "allow")'
pin_fixture 'an alternatives list ["git", ["fetch", "pull"]]' 'prefix_rule(pattern = ["git", ["fetch", "pull"]], decision = "allow")'
pin_fixture 'an alternatives head [["git", "gh"]]' 'prefix_rule(pattern = [["git", "gh"]], decision = "allow")'
pin_fixture 'an alternatives head [["rg", "grep"]]' 'prefix_rule(pattern = [["rg", "grep"]], decision = "allow")'
pin_fixture 'an aliased prefix_rule' 'p = prefix_rule' 'p(pattern = ["rg"], decision = "allow")'
pin_fixture 'a plain ["rg"] allow' 'prefix_rule(pattern = ["rg"], decision = "allow")'
printf '%s\n' '# skeleton:begin' "$GS" '# skeleton:end' 'prefix_rule(pattern = ["rg"], decision = "allow")' >"$TMP/pin-tail.rules"
check "…whole-file scope refuses an rg allow below the end marker, block scope leaves it its own" \
    '! pin "$TMP/pin-tail.rules" whole && pin "$TMP/pin-tail.rules" block'

if [ "$HAS_CODEX" -eq 1 ]; then
    check "codex execpolicy allows none of rg --pre, git fetch --upload-pack, git fetch" \
        '[ "$(codex_decision "$OWN" rg --pre ./x p f)" != allow ] && [ "$(codex_decision "$OWN" git fetch --upload-pack=./x ./r)" != allow ] && [ "$(codex_decision "$OWN" git fetch)" != allow ]'
    check "codex execpolicy parses it and still allows git status" \
        '[ "$(codex_decision "$OWN" git status)" = allow ]'
    check "codex execpolicy still leaves codex exec unmatched" \
        '[ "$(codex_decision "$OWN" codex exec hello)" = none ]'
fi

# --- --gitignore: a .gitignore, whose later lines win -----------------------------------------
cat >"$TMP/skel.gitignore" <<'EOF'
# oss-skeleton:gitignore:begin
worktrees/
.env
.env.*
!.env.example
# oss-skeleton:gitignore:end
EOF
GI_BLOCK=$'# oss-skeleton:gitignore:begin\nworktrees/\n.env\n.env.*\n!.env.example\n# oss-skeleton:gitignore:end'
printf '%s\n' 'node_modules/' '!keep.log' '.env' '*.log' >"$TMP/project.gitignore"
cp "$TMP/project.gitignore" "$TMP/project.gitignore.before"
run_block --gitignore "$TMP/skel.gitignore" "$TMP/project.gitignore"
printf '%s\n' 'node_modules/' '!keep.log' '.env' '*.log' '' "$GI_BLOCK" >"$TMP/want-appended"
check "--gitignore on an unmarked file keeps every project line where it is, a duplicate of the block included, and appends the block after a blank line" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want-appended"'
check "--gitignore lists each negation left above the block, and nothing else" \
    'grep -qxF "codex-block: a negation above the block, which now follows it ($TMP/project.gitignore:2): !keep.log" "$TMP/err" && [ "$(wc -l <"$TMP/err")" -eq 1 ]'
check "--gitignore writes nothing" 'cmp -s "$TMP/project.gitignore" "$TMP/project.gitignore.before"'
cp "$TMP/out" "$TMP/appended.gitignore"
run_block --gitignore "$TMP/skel.gitignore" "$TMP/appended.gitignore"
check "an appended file is a fixed point" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/appended.gitignore" && [ ! -s "$TMP/err" ]'
run_block --check --gitignore "$TMP/skel.gitignore" "$TMP/appended.gitignore"
check "--check --gitignore passes on it" '[ "$rc" -eq 0 ]'
run_block --gitignore --check "$TMP/skel.gitignore" "$TMP/project.gitignore"
check "--gitignore --check fails on a file without the block, in either flag order" '[ "$rc" -eq 1 ]'
printf '%s\n' 'node_modules/' '# oss-skeleton:gitignore:begin' 'worktrees/' '# oss-skeleton:gitignore:end' '!.env.local' >"$TMP/marked.gitignore"
run_block --gitignore "$TMP/skel.gitignore" "$TMP/marked.gitignore"
printf '%s\n' 'node_modules/' "$GI_BLOCK" '!.env.local' >"$TMP/want-marked"
check "--gitignore replaces a marked block in place, the project's lines before and after it untouched" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want-marked"'
# A project's own section between the generic Codex markers is plain project
# lines here: kept, the block appended after it, nothing dropped.
printf '%s\n' '# skeleton:begin' 'node_modules/' '# skeleton:end' >"$TMP/foreign.gitignore"
run_block --gitignore "$TMP/skel.gitignore" "$TMP/foreign.gitignore"
printf '%s\n' '# skeleton:begin' 'node_modules/' '# skeleton:end' '' "$GI_BLOCK" >"$TMP/want-foreign"
check "--gitignore keeps a project section between generic skeleton markers as its own lines, the block appended after it" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want-foreign" && ! grep -q "dropped" "$TMP/err"'
run_block "$TMP/skel.rules" "$TMP/project.rules"
check "the Codex rules still use the generic markers (must remain allowed)" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want-replaced"'
printf '' >"$TMP/empty.gitignore"
run_block --gitignore "$TMP/skel.gitignore" "$TMP/empty.gitignore"
check "--gitignore on an empty file is the block alone" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$GI_BLOCK" ]'
run_block --gitignore --gitignore "$TMP/skel.gitignore" "$TMP/empty.gitignore"
check "a flag given twice is refused" '[ "$rc" -eq 2 ] && grep -q usage "$TMP/err"'

# What git makes of it: the block's ignores and its negation hold, and a
# project negation after the end marker is the project's call.
gi_repo=$TMP/gi-repo
git init -q "$gi_repo"
printf '%s\n' "$GI_BLOCK" '!.env.development' >"$gi_repo/.gitignore"
mkdir -p "$gi_repo/worktrees"
touch "$gi_repo/.env" "$gi_repo/.env.local" "$gi_repo/.env.example" "$gi_repo/.env.development" "$gi_repo/worktrees/x"
ignored() { git -C "$gi_repo" check-ignore -q "$1"; }
check "git ignores what the block ignores (.env, .env.local, worktrees/)" \
    'ignored .env && ignored .env.local && ignored worktrees/x'
check "git keeps the block's own negation (.env.example) out of it (must remain allowed)" '! ignored .env.example'
check "a project negation after the block un-ignores what the block ignores (must remain allowed)" '! ignored .env.development'
printf '%s\n' '!.env.development' "$GI_BLOCK" >"$gi_repo/.gitignore"
check "a project negation above the block is overridden by it" 'ignored .env.development'

# --- this suite in a synced project -----------------------------------------------------------
# A copy of the suite and the helper in a project whose rules tail is its own:
# green there, and red in a repository whose remote is the skeleton's, where
# the tail is the skeleton's to hold. CODEX_BLOCK_NESTED stops the copy recursing.
if [ -z "${CODEX_BLOCK_NESTED:-}" ]; then
    in_repo() {  # <dir> <origin url> — this suite, run in a copy of the helper there
        local d=$1
        mkdir -p "$d/.skeleton" "$d/.codex/rules"
        cp "$HELPER" "$ROOT/.skeleton/codex-block.test.sh" "$d/.skeleton/"
        mkdir -p "$d/.claude/bin"; cp "$ROOT/.claude/bin/allowlist-reach" "$d/.claude/bin/"
        awk '/^# skeleton:end$/ { print; exit } { print }' "$OWN" > "$d/.codex/rules/default.rules"
        printf '# this project'"'"'s own rules\nprefix_rule(pattern = ["make", "test"], decision = "allow")\n' >> "$d/.codex/rules/default.rules"
        git init -q "$d" && git -C "$d" remote add origin "$2"
        CODEX_BLOCK_NESTED=1 bash "$d/.skeleton/codex-block.test.sh" >"$d.out" 2>&1
    }
    in_repo "$TMP/converted" git@github.com:OSS-Ventures/my-app.git; rc=$?
    check "the suite passes on a converted project's rules, whose tail is its own" '[ "$rc" -eq 0 ]'
    in_repo "$TMP/as-skeleton" https://github.com/OSS-Ventures/oss-skeleton.git; rc=$?
    check "…and still asserts the placeholder where the remote is the skeleton's" \
        '[ "$rc" -ne 0 ] && grep -q "FAIL its project placeholder" "$TMP/as-skeleton.out"'
fi

echo
echo "codex-block: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
