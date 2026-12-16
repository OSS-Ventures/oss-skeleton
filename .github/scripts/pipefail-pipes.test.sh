#!/usr/bin/env bash
# Tests for pipefail-pipes: in a shell script that turns on pipefail, a pipe
# into a reader that can exit before its input ends — grep -q/-m/-l, head,
# sed with q, awk with exit — is refused, since the writer then dies of
# SIGPIPE and the pipeline's status is 141 on a schedule the kernel picks. A
# here-string, a process substitution, a reader given the file, a string, a
# heredoc body, a comment, a marked line and a script without pipefail are
# allowed. Without arguments it checks the skeleton's owned files only.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}
git_q() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "${@:2}" >/dev/null 2>&1; }

echo "pipefail-pipes"

# script <name> <body>: a bash script turning pipefail on, then <body>.
script() { printf '#!/usr/bin/env bash\nset -euo pipefail\n%s\n' "$2" > "$TMP/$1"; }
run() { out=$(python3 "$HERE/pipefail-pipes" "$@" 2>&1); rc=$?; }
refused() { script t "$1"; run "$TMP/t"; [ "$rc" = 1 ] && grep -qF "$TMP/t:${2:-3}:" <<<"$out"; }
allowed() { script t "$1"; run "$TMP/t"; [ "$rc" = 0 ]; }

# Refused: each early-exit reader at the end of a pipe.
check "printf into grep -q is refused, with the reader's file and line" \
    "refused 'printf \"%s\\n\" \"\$x\" | grep -q foo'"
check "…grep with q among other flags (-qxF)" "refused 'printf x | grep -qxF -- \"\$low\" || continue'"
check "…grep -m1 and grep -m 1" "refused 'cat f | grep -m1 x' && refused 'cat f | grep -m 1 x'"
check "…grep -l and the long forms" \
    "refused 'cat f | grep -l x' && refused 'cat f | grep --quiet x' && refused 'cat f | grep --max-count=1 x'"
check "…grep -E then -q, and egrep -q" "refused 'cat f | grep -E -q x' && refused 'cat f | egrep -q x'"
check "…head, any form" "refused 'sed -n p f | head -n 1' && refused 'find . | head -1'"
check "…sed with a q command" "refused 'cat f | sed -n \"/x/{p;q;}\"' && refused 'cat f | sed 1q'"
check "…awk with exit" "refused 'cat f | awk \"{ print; exit }\"'"
check "…inside a command substitution" \
    "refused 'n=\$(paste a b | awk -F\"\\t\" \"\\\$2 == l { print \\\$1; exit }\")'"
check "…inside a command substitution in double quotes" "refused 'echo \"\$(cat f | head -1)\"'"
check "…a reader in the middle of the pipe, whose writer dies all the same" \
    "refused 'grep -n x f | head -1 | cut -d: -f1'"
check "…a pipe continued on the next line, at the reader's line" "refused \$'cat f |\\n    head -1' 4"
check "…a leading pipe on a continuation line, at the reader's line" "refused \$'cat f \\\\\\n    | grep -q x' 4"
check "…under set -o pipefail and set -uo pipefail alike" \
    "printf '#!/bin/bash\nset -o pipefail\ncat f | head -1\n' > \"\$TMP/o\" && run \"\$TMP/o\" && [ \$rc = 1 ]"
check "…a script that turns pipefail on inside an if, then a later pipe" \
    "printf '#!/bin/bash\nif [ -n \"\$CI\" ]; then set -o pipefail; fi\ncat f | head -1\n' > \"\$TMP/ifpf\" && run \"\$TMP/ifpf\" && [ \$rc = 1 ] && grep -qF \"\$TMP/ifpf:3:\" <<<\"\$out\""
check "…the refusal names the remedies" \
    "refused 'cat f | head -1' && grep -qF 'here-string' <<<\"\$out\" && grep -qF 'pipefail-ok' <<<\"\$out\""

# Allowed: the remedies, and what only looks like a pipe into a reader.
check "a here-string into grep -q is allowed (must remain allowed)" "allowed 'grep -qxF -- \"\$low\" <<<\"\$NAMED\"'"
check "…a process substitution, read through < or as a file" \
    "allowed 'grep -qxF -- x < <(sed -n p f)' && allowed 'awk \"{exit}\" <(paste a b)' && allowed 'x=\$(head -1 < <(grep -oE y <<<\"\$z\"))'"
check "…the reader reading the file itself" "allowed 'grep -m1 x f | cut -d: -f1' && allowed 'sed -n \"/x/{p;q;}\" f'"
check "…readers that read their whole input" \
    "allowed 'cat f | grep -c x' && allowed 'cat f | grep -v x' && allowed 'cat f | sed s/q/x/' && allowed 'cat f | awk \"{print}\"' && allowed 'cat f | tail -1' && allowed 'cat f | wc -l'"
check "…|| and && are not pipes" "allowed 'grep -q x f || head -1 f' && allowed 'true && head -1 f'"
check "…a pipe inside a string or a single-quoted eval body" \
    "allowed 'echo \"env | head\"' && allowed \"check x 'a | grep -q b'\" && allowed 'bash -c \"a | head -1\"'"
check "…a pipe in a comment" "allowed '# cat f | head -1'"
check "…a pipe in a heredoc body, quoted or not" \
    "allowed \$'cat <<\\'SH\\'\\ncat f | head -1\\nSH\\necho done' && allowed \$'cat <<-EOF\\n\\tcat f | grep -q x\\n\\tEOF'"
check "…a line marked pipefail-ok with a reason" "allowed 'yes | head -1  # pipefail-ok: status unused, yes never ends'"
check "…but a marker with no reason is not one" "refused 'yes | head -1  # pipefail-ok:'"
printf '#!/usr/bin/env bash\nset -u\ncat f | head -1\n' > "$TMP/nopf"
run "$TMP/nopf"
check "…a script that never turns pipefail on" '[ "$rc" = 0 ]'
printf '#!/bin/bash\nif [ -n "$CI" ]; then echo set; fi\ncat f | head -1\n' > "$TMP/ifnopf"
run "$TMP/ifnopf"
check "…and an if whose body does not turn pipefail on stays out of scope" '[ "$rc" = 0 ]'
printf 'cat f | head -1\n' > "$TMP/text"
run "$TMP/text"
check "…a file that is not a shell script" '[ "$rc" = 0 ]'
run "$TMP/no-such-file"
check "an unreadable file exits 2" '[ "$rc" = 2 ]'

# expect <refused|allowed> <label>: the script body on stdin, after a pipefail line.
expect() {
    { printf '#!/usr/bin/env bash\nset -euo pipefail\n'; cat; } > "$TMP/t"
    run "$TMP/t"
    if [ "$1" = refused ]; then check "$2" '[ "$rc" = 1 ]'; else check "$2" '[ "$rc" = 0 ]'; fi
}
# expect_whole <refused|allowed> <label>: the whole script on stdin.
expect_whole() {
    cat > "$TMP/t"
    run "$TMP/t"
    if [ "$1" = refused ]; then check "$2" '[ "$rc" = 1 ]'; else check "$2" '[ "$rc" = 0 ]'; fi
}

# A wrapper before the reader does not hide it.
expect refused "env with an assignment before grep -q is refused" <<'SH'
cat f | env LC_ALL=C grep -q x
SH
expect refused "…env -u X -i before grep -q" <<'SH'
cat f | env -u X -i grep -q x
SH
expect refused "…timeout 5 before head" <<'SH'
cat f | timeout 5 head -1
SH
expect refused "…timeout -s KILL 5, nice -n 5, stdbuf -oL, nohup and exec before head" <<'SH'
cat f | timeout -s KILL 5 head -1
cat f | nice -n 5 head -1
cat f | stdbuf -oL head -1
cat f | nohup head -1
cat f | exec head -1
SH
check "…every one of those five lines is refused" '[ "$(grep -c ":[3-7]: " <<<"$out")" = 5 ]'
expect allowed "env X=1 before grep -c is allowed (must remain allowed)" <<'SH'
cat f | env X=1 grep -c x
cat f | timeout 5 grep -c x
SH

# A subshell stage is judged by its first command; (( … )) arithmetic is not one.
expect refused "a ( head -1 ) stage is refused like a { head -1; } one" <<'SH'
cat f | ( head -1 )
SH
expect refused "…a { head -1; } stage" <<'SH'
cat f | { head -1; }
SH
expect refused "…a (( that opens nested subshells, not arithmetic" <<'SH'
cat f | ((head -1) | cat)
SH
expect allowed "a | inside (( … )) and \$(( … )) arithmetic is no pipe (must remain allowed)" <<'SH'
(( n = 1 | 2 ))
m=$(( 1 | 2 ))
cat f | ( wc -l )
SH

# Backtick bodies are code.
expect refused "a pipe into head inside backticks is refused" <<'SH'
x=`cat f | head -1`
SH
expect refused "…inside backticks within double quotes" <<'SH'
echo "`cat f | grep -q x`"
SH
expect allowed "…a here-string inside backticks is allowed (must remain allowed)" <<'SH'
x=`grep -q x <<<"$y"`
SH

# grep -L stops at the first match too.
expect refused "grep -L is refused" <<'SH'
cat f | grep -L x
SH
expect refused "…and --files-without-match" <<'SH'
cat f | grep --files-without-match x
SH

# The marker counts only as a real comment.
expect refused "a marker inside a quoted string on the line does not count" <<'SH'
producer | head -1; echo "# pipefail-ok: x"
SH
expect allowed "…a marker as the line's trailing comment does (must remain allowed)" <<'SH'
producer | head -1; echo done  # pipefail-ok: producer is a fixed short list
SH

# Alternation in [[ … ]] and in a case pattern is reported as a pipe: a known
# false positive, whose line is marked. A bare `case` word or a [[ … ]] never
# hides a real pipe.
expect refused "a | inside [[ … ]] is reported, a KNOWN FALSE POSITIVE: mark the line" <<'SH'
[[ $x =~ a|head ]] && echo y
SH
expect refused "…and in a case pattern, a KNOWN FALSE POSITIVE: mark the line" <<'SH'
case "$x" in a|head) echo y ;; esac
SH
expect refused "…with the pattern's opening ( too, a KNOWN FALSE POSITIVE: mark the line" <<'SH'
case "$x" in (a|head) echo y ;; esac
SH
expect allowed "the same case line carrying the marker passes (must remain allowed)" <<'SH'
case "$x" in a|head) echo y ;; esac  # pipefail-ok: case alternation, not a pipe
SH
expect refused "a bare word case, then a for … in, hides no later pipe" <<'SH'
echo lower case
for f in a b; do :; done
cat f | head -1
SH
expect refused "a pipe inside \$(…) inside [[ … ]] is refused" <<'SH'
[[ -n $(cat f | head -1) ]]
SH
expect refused "…a real pipe after [[ … ]] is refused" <<'SH'
[[ -n $x ]] && cat f | head -1
SH
expect refused "…and inside a case branch" <<'SH'
case "$x" in a) cat f | head -1 ;; esac
SH

# Pipefail is turned on only by executed code.
expect_whole allowed "set -o pipefail in a heredoc body, a string or a comment does not make a pipefail script" <<'SH'
#!/usr/bin/env bash
set -u
cat <<'EOF'
set -o pipefail
EOF
echo "set -o pipefail"
# set -o pipefail
cat f | head -1
SH
expect_whole refused "…set -o pipefail after a ; or in a { } group does" <<'SH'
#!/usr/bin/env bash
true; set -o pipefail
cat f | head -1
SH
expect_whole refused "…and in a { } group" <<'SH'
#!/usr/bin/env bash
{ set -euo pipefail; }
cat f | head -1
SH

# sed: an s command's pattern and replacement are no q command; awk: a string's exit is no exit.
expect allowed "sed s/q;/x/ and s/x/q/ are no q command (must remain allowed)" <<'SH'
cat f | sed 's/q;/x/'
cat f | sed 's/x/q/'
cat f | sed -e 's|a|q|g'
SH
expect refused "…but an s command followed by q is" <<'SH'
cat f | sed 's/a/b/;q'
SH
expect allowed "awk printing the string \"exit\" is allowed (must remain allowed)" <<'SH'
cat f | awk '{ print "exit" }'
SH
expect refused "…but awk printing a string, then exit, is refused" <<'SH'
cat f | awk '{ print "x"; exit }'
SH

# Without arguments: the skeleton's owned files, never the project's own — one
# outside the owned entries (bin/mine), one inside an owned directory
# (.github/scripts/project-bad), which only a lock tells from the skeleton's.
P=$TMP/proj
mkdir -p "$P/.github/scripts" "$P/.skeleton" "$P/bin"
cp "$HERE/pipefail-pipes" "$HERE/owned-files" "$HERE/is-skeleton" "$P/.github/scripts/"
printf 'owned .github/scripts/\n' > "$P/.skeleton/manifest"
printf '#!/usr/bin/env bash\nset -euo pipefail\ncat f | head -1\n' > "$P/.github/scripts/owned-bad"
printf '#!/usr/bin/env bash\nset -euo pipefail\ncat f | head -1\n' > "$P/.github/scripts/project-bad"
printf '#!/usr/bin/env bash\nset -euo pipefail\ncat f | head -1\n' > "$P/bin/mine"
git_q "$P" init -q && git_q "$P" add -A && git_q "$P" commit -qm p
# A template copy before its first sync: no lock, an origin that is not the skeleton.
git_q "$P" remote add origin https://github.com/someone/other-project
out=$(python3 "$P/.github/scripts/pipefail-pipes" 2>&1); rc=$?
check "with no lock off the skeleton, it skips aloud and passes, never reading the project's script in an owned directory" \
    '[ "$rc" = 0 ] && grep -q "^  skip pipefail-pipes: no .skeleton/lock" <<<"$out" && ! grep -qF "project-bad" <<<"$out"'
# The skeleton itself, lockless too: every tracked file in an owned directory is its own.
git_q "$P" remote set-url origin https://github.com/OSS-Ventures/oss-skeleton
out=$(python3 "$P/.github/scripts/pipefail-pipes" 2>&1); rc=$?
check "a lockless tree whose origin is the skeleton refuses an owned script's pipe (must remain refused)" \
    '[ "$rc" = 1 ] && grep -qF ".github/scripts/owned-bad:3:" <<<"$out" && ! grep -q "^  skip" <<<"$out"'
check "…and a script outside the owned entries is never read" '! grep -qF "bin/mine" <<<"$out"'
# A synced project: the lock's list, the project's own script beside it unread.
git_q "$P" remote set-url origin https://github.com/someone/other-project
printf '# Written by .skeleton/sync\nsource 0123\n%064d .github/scripts/owned-bad\n' 0 > "$P/.skeleton/lock"
out=$(python3 "$P/.github/scripts/pipefail-pipes" 2>&1); rc=$?
check "with a lock, the scripts it lists are checked and a project script in an owned directory is not" \
    '[ "$rc" = 1 ] && grep -qF ".github/scripts/owned-bad:3:" <<<"$out" && ! grep -qF "project-bad" <<<"$out"'

# This repository's own owned scripts.
out=$(python3 "$HERE/pipefail-pipes" 2>&1); rc=$?
if grep -q '^  skip ' <<<"$out"; then
    # A project with no lock yet: pipefail-pipes skipped aloud and checked nothing.
    echo "  skip this checkout's own scripts: $(grep -m1 '^  skip ' <<<"$out" | sed 's/^  skip //')"
else
    check "this repository's owned pipefail scripts feed no early-exit reader by a pipe" '[ "$rc" = 0 ]'
    [ "$rc" = 0 ] || printf '%s\n' "$out"
fi

echo "pipefail-pipes: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
