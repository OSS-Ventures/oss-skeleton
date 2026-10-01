#!/usr/bin/env bash
# Feed agent-neutralise the payloads a posted body could carry and check each
# comes out inert, that ordinary markdown comes out unchanged, and that a
# second pass changes nothing. Hermetic: stdin to stdout, no network.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-neutralise"
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

n() { printf '%s' "$1" | python3 -I "$SCRIPT"; }
# same INPUT EXPECTED — one pass gives EXPECTED, and a second pass over it too.
same() { [ "$(n "$1")" = "$2" ] && [ "$(n "$2")" = "$2" ]; }

ZW=$(printf '\342\200\213')
echo "agent-neutralise:"

check "a markdown image loses its bang-bracket" same '![x](https://e.invalid/i.png)' '!\[x](https://e.invalid/i.png)'
check "a reference image too" same 'see ![x][ref]' 'see !\[x][ref]'
check "an image after an escaped backslash is still live, so escaped" same '\\![x](u)' '\\!\[x](u)'
check "an already escaped bang is left alone" same '\![x](u)' '\![x](u)'
check "an <img> tag is escaped" same '<img src=https://e.invalid/i.png>' '&lt;img src=https://e.invalid/i.png>'
check "a <picture> tag is escaped" same '<picture><source srcset=u></picture>' '&lt;picture>&lt;source srcset=u>&lt;/picture>'
check "an HTML comment cannot hide what follows" same '<!-- hidden' '&lt;!-- hidden'
check "a mention does not ping" same 'thanks @octocat and @org/team' "thanks @${ZW}octocat and @${ZW}org/team"
check "a mention at the start of a line does not ping" same '@octocat' "@${ZW}octocat"
check "an e-mail address is left alone" same 'mail a@b.com' 'mail a@b.com'
check "a bare @ is left alone" same 'at @ noon' 'at @ noon'
# GitHub matches a mention on rendered text: emphasis and a character
# reference are gone by then, so each hides a live `@`.
check "a mention inside underscore emphasis does not ping" same '_@octocat_' "_@${ZW}octocat_"
check "a mention inside star emphasis does not ping" same '*@octocat*' "*@${ZW}octocat*"
for ref in '&#64;' '&#064;' '&#0000064;' '&#x40;' '&#X40;' '&#x0040;' '&commat;' '&COMMAT;' '&Commat;'; do
    check "the reference $ref becomes an @ that does not ping" same "${ref}octocat" "@${ZW}octocat"
done
check "…before anything, not only a name" same 'a &#64; b' "a @${ZW} b"
# downstream-project's inputs (its OpenRouter review's own neutraliser): a run of `!`
# before an image, nested brackets, and a mention behind `@`, a code span, a
# non-ASCII letter or an underscore. Each was inert here already.
check "a reference image after two bangs is escaped" same '!![ref][r]' '!!\[ref][r]'
check "an image with nested brackets after two bangs is escaped" same '!![a [b]](u)' '!!\[a [b]](u)'
check "an image after three bangs is escaped" same '!!![x](u)' '!!!\[x](u)'
check "a mention after another @ does not ping" same '@@user' "@@${ZW}user"
check "a mention in a code span does not ping" same '`@user`' "\`@${ZW}user\`"
check "a mention after a non-ASCII letter does not ping" same 'é@octocat' "é@${ZW}octocat"
check "a mention after an intraword underscore does not ping" same 'x_@y_' "x_@${ZW}y_"
check "an underscore with no @ is left alone" same 'a_b' 'a_b'
check "another character reference is left alone" same '&amp; &#65; &#x41; &lt;' '&amp; &#65; &#x41; &lt;'
check "…and so is one that only ends in 64" same '&#164;x &#x140;x' '&#164;x &#x140;x'

ordinary=$'## Heading\n\nSome *text* with a [link](https://e.invalid/x) and `code`.\n\n```bash\nmake test\n```\n\n- a bullet'
check "ordinary markdown is unchanged" same "$ordinary" "$ordinary"

mixed=$'![a](u) <img> @user\n\\\\![b](u) <picture> _@x_ &#64;y &#x40;z &commat;w'
once=$(n "$mixed")
check "two passes equal one" test "$(n "$once")" = "$once"
check "the mixed payload is inert" bash -c '[ -n "$1" ] && ! printf "%s" "$1" | grep -qiE "(^|[^\\\\])!\[|<|(^|[^A-Za-z0-9])@[A-Za-z0-9]|&(#0*64|#x0*40|commat);"' _ "$once"

printf 'a\r\nb\n' | python3 -I "$SCRIPT" > "${TMPDIR:-/tmp}/neutralise.$$"
check "line endings pass through unchanged" test "$(od -c < "${TMPDIR:-/tmp}/neutralise.$$" | head -1)" = "$(printf 'a\r\nb\n' | od -c | head -1)"
rm -f "${TMPDIR:-/tmp}/neutralise.$$"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
