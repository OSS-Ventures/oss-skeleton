#!/bin/bash
# Self-check of the split sync self-check: every part is a harness suite, and the
# cases the parts hold are exactly the ones recorded in .skeleton/sync-cases.
# After adding, removing or rewording a case: bash .skeleton/sync-parts.sh cases > .skeleton/sync-cases
# Run: bash .skeleton/sync-parts.test.sh

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0
ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

PARTS=$ROOT/.skeleton/sync-parts.sh
RECORD=$ROOT/.skeleton/sync-cases

echo "skeleton sync parts"

check "the sync self-check has more than one part" '[ "$(bash "$PARTS" list | wc -l)" -gt 1 ]'

# Each part is one entry of HARNESS_SUITES, once (HARNESS_SLOW_FIRST repeats names, so only that block counts).
SUITES=$(awk '/^HARNESS_SUITES \+= /{on=1;next} on&&/^[^\t]/{exit} on' "$ROOT/.skeleton/harness-suites.mk")
for f in $(bash "$PARTS" list); do
    n=$(printf '%s\n' "$SUITES" | grep -cxF "	\"bash .skeleton/$(basename "$f")\" \\")
    check "$(basename "$f") is registered once in HARNESS_SUITES" '[ "$n" -eq 1 ]'
done

# …and every `.skeleton/sync*.test.sh` entry of HARNESS_SUITES is a part or this check.
stray=$(printf '%s\n' "$SUITES" | grep -oE '"bash \.skeleton/sync[^ ]*\.test\.sh"' | sort -u | tr -d '"' | sed 's/^bash \.skeleton\///' \
    | grep -vxF -e sync-parts.test.sh -e "$(bash "$PARTS" list | xargs -n1 basename)")
check "no sync*.test.sh entry of skeleton.mk names a file that is not a part" '[ -z "$stray" ]'

bash "$PARTS" cases > "$TMP/now"
check "the cases of the parts are exactly the recorded ones (a dropped case fails here; re-record with sync-parts.sh cases > sync-cases)" \
    'diff "$RECORD" "$TMP/now" >"$TMP/diff" 2>&1 || { head -20 "$TMP/diff"; false; }'

# Mutants the guard must catch, each in a fresh copy of the parts: a case call of a
# helper deleted, an assertion on a continuation line weakened, a loop list shortened.
mutant() {  # <name> <part> <awk program> — the copy's part rewritten by the program
    rm -rf "$TMP/mut"; mkdir -p "$TMP/mut"
    cp "$ROOT"/.skeleton/sync*.test.sh "$ROOT/.skeleton/sync.test.lib.sh" "$TMP/mut/"
    awk "$3" "$TMP/mut/$2" > "$TMP/mut/x" && mv "$TMP/mut/x" "$TMP/mut/$2"
    SYNC_PARTS_DIR=$TMP/mut bash "$PARTS" cases > "$TMP/mutcases"
}
mutant delete sync-ledger.test.sh '/^refused "an unknown kind" / { next } { print }'
check "a deleted helper call (refused \"an unknown kind\") no longer matches the record" '! diff -q "$RECORD" "$TMP/mutcases" >/dev/null'
mutant weaken sync.test.sh 'weak { print "    'true'"; weak = 0; next } /^check "every lock stamp is a full sha256" / { weak = 1 } { print }'
check "an assertion on a continuation line replaced by true no longer matches the record" '! diff -q "$RECORD" "$TMP/mutcases" >/dev/null'
mutant loop sync.test.sh '/^for n in 1 2 3; do/ { print "for n in 3; do"; next } { print }'
check "a shortened loop list no longer matches the record" '! diff -q "$RECORD" "$TMP/mutcases" >/dev/null'
mutant tail sync-notices.test.sh '/GI_WANT" \]/ { sub(/ \]/, " ] || true") } { print }'
check "a quoted multi-line assertion weakened on its last line no longer matches the record" '! diff -q "$RECORD" "$TMP/mutcases" >/dev/null'
# Valid bash the scanner cannot lex is a loud failure, never a quiet loss of cases: the
# insert is accepted by `bash -n`, and the guard must exit non-zero naming the part.
mutant_bad() {  # <name> <line to insert after the source line of sync.test.sh>
    rm -rf "$TMP/mut"; mkdir -p "$TMP/mut"
    cp "$ROOT"/.skeleton/sync*.test.sh "$ROOT/.skeleton/sync.test.lib.sh" "$TMP/mut/"
    INS=$2 awk '{ print } /^source / && !done { print ENVIRON["INS"]; done = 1 }' "$TMP/mut/sync.test.sh" > "$TMP/mut/x" && mv "$TMP/mut/x" "$TMP/mut/sync.test.sh"
    bash -n "$TMP/mut/sync.test.sh"; mut_syntax=$?
    SYNC_PARTS_DIR=$TMP/mut bash "$PARTS" cases > "$TMP/mutcases" 2> "$TMP/muterr"; mut_rc=$?
}
mutant_bad ansi "MSG=\$'the lane\\'s pull request'"
check "a \$'..\\'..' string is valid bash" '[ "$mut_syntax" -eq 0 ]'
check "…and the guard fails loudly on it, naming the part, instead of dropping cases" \
    '[ "$mut_rc" -ne 0 ] && grep -q "sync\.test\.sh:" "$TMP/muterr"'

# Constructs that look like a heredoc or a quote and are not, in a part of their own.
mkdir -p "$TMP/lex"
cp "$ROOT/.skeleton/sync.test.lib.sh" "$TMP/lex/"
PART_SOURCE='source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"'
{ echo "$PART_SOURCE"; cat <<'LEXEOF'
x=$(( 1 << 3 ))
cat <<<"here string"
check "a <<EOF form in a title" 'true'
cat <<\EOF
it's an unbalanced ' quote in a body
check "inside a heredoc body"
EOF
cat <<-'EOF'
	another body with a " quote
	EOF
check "after the heredocs" \
    'true'
check "a quote that spans
lines" 'true'
sync_test_done
LEXEOF
} > "$TMP/lex/sync-x.test.sh"
SYNC_PARTS_DIR=$TMP/lex bash "$PARTS" cases > "$TMP/lexcases" 2>"$TMP/lexerr"; lex_rc=$?
check "bash accepts the lexer fixture" 'bash -n "$TMP/lex/sync-x.test.sh"'
check "a shift, a here-string, a quoted <<EOF, <<\\EOF and <<-'EOF' bodies are lexed as bash does (must remain allowed)" \
    '[ "$lex_rc" -eq 0 ] && [ "$(wc -l < "$TMP/lexcases" | tr -d " ")" -eq 3 ] && grep -q "^check \"after the heredocs\" .true.$" "$TMP/lexcases"'
# A part ending inside an open heredoc is the other fail-closed door.
printf '%s\ncat <<EOF\nbody\n' "$PART_SOURCE" > "$TMP/lex/sync-x.test.sh"
SYNC_PARTS_DIR=$TMP/lex bash "$PARTS" cases >/dev/null 2>"$TMP/lexerr"; lex_rc=$?
check "a part that ends inside a heredoc fails the guard, naming it" '[ "$lex_rc" -ne 0 ] && grep -q "sync-x.test.sh:" "$TMP/lexerr"'

# sync_test_done is the last non-blank line of every part: a case moved below it would not count.
for f in $(bash "$PARTS" list); do
    last=$(grep -v '^[[:space:]]*$' "$f" | tail -n 1)
    check "$(basename "$f") ends with sync_test_done" '[ "$last" = "sync_test_done" ]'
done

mutant noop sync.test.sh '{ print }'
check "an unchanged copy still matches the record (must remain allowed)" 'diff -q "$RECORD" "$TMP/mutcases" >/dev/null'

echo "skeleton sync parts: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
