#!/usr/bin/env bash
# Tests for .github/scripts/issue-edit: `gh issue edit`, refused while a Maestro run holds the issue.
# Hermetic: a fake gh answers from fixture files and logs every call.
# Run: bash .github/scripts/issue-edit.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
EDIT=${EDIT:-$HERE/issue-edit}
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1))
         # an intermittent failure must explain itself: the exit code and the head of what was read
         printf '       rc=%s output: %s\n' "${CODE-}" "$(head -c 400 < <(printf '%s' "${OUT-}") | tr '\n' '|')"; fi
}
has() { grep -q -- "$1" <<<"$OUT"; }
edited() { grep -qx "issue edit $1" "$FIX/calls.log"; }
not_edited() { ! grep -q '^issue edit' "$FIX/calls.log"; }

FIX=$TMP/fix; BIN=$TMP/bin
mkdir -p "$BIN"
cat > "$BIN/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh: `issue list` prints $FIX/running.json (default []); `api .../issues/N/parent` prints
# $FIX/N.parent, a 404 without it, and fails on $FIX/N.parent-err; $FIX/list-err fails the list;
# `issue edit` succeeds. Every call goes to $FIX/calls.log.
echo "$*" >> "$FIX/calls.log"
case "$1 $2" in
  "issue list") [ -e "$FIX/list-err" ] && { echo "gh: boom" >&2; exit 1; }
    cat "$FIX/running.json" 2>/dev/null || echo '[]' ;;
  "issue edit") exit 0 ;;
  "repo view") echo "acme/widgets" ;;
  "api "*) n=$(printf '%s' "$2" | sed -n 's#.*/issues/\([0-9]*\)/parent$#\1#p')
    [ -e "$FIX/$n.parent-err" ] && { echo "gh: Server Error (HTTP 502)" >&2; exit 1; }
    [ -f "$FIX/$n.parent" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    cat "$FIX/$n.parent" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$BIN/gh"
export PATH="$BIN:$PATH" FIX
reset() { rm -rf "$FIX"; mkdir -p "$FIX"; }
run() { OUT=$("$EDIT" "$@" 2>&1); CODE=$?; }

echo "issue-edit"

reset; run 12 --body-file b.md
check "no run anywhere: the edit goes through with its arguments" edited "12 --body-file b.md"
check "  …and exits 0" [ "$CODE" = 0 ]
check "  …without asking for the parent" bash -c "! grep -q parent '$FIX/calls.log'"

reset; echo '[{"number":12,"body":""}]' > "$FIX/running.json"; run 12 --body-file b.md
check "the issue itself carries maestro:go: refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
check "  …naming the procedure" has "/maestro stop"

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; echo '{"number":10,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"; run 12 --add-label x
check "the parent epic carries maestro:go, its body naming no task: refused" [ "$CODE" = 1 ]
check "  …naming the epic" has "#10"
check "  …and nothing edited" not_edited

reset; printf '[{"number":10,"body":"## Tasks\\n- [x] #12 first\\n- [ ] #13\\n"}]' > "$FIX/running.json"; run 12 --add-label x
check "a running epic lists it as a task, with no sub-issue link: refused" [ "$CODE" = 1 ]

reset; printf '[{"number":10,"body":"## Tasks\\n- [ ] #120 first\\n- [ ] #13\\n"}]' > "$FIX/running.json"; run 12 --add-label x
check "another running epic naming #120, not #12: the edit goes through" edited "12 --add-label x"

reset; printf '[{"number":10,"body":"see #12 for context\\n"}]' > "$FIX/running.json"; run 12 --add-label x
check "a running issue naming #12 outside a task line: the edit goes through" edited "12 --add-label x"

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; echo '{"number":11,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"; run 12 --add-label x
check "a run elsewhere, a parent that is not running: the edit goes through" edited "12 --add-label x"

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; : > "$FIX/12.parent-err"; run 12 --add-label x
check "the parent cannot be read: refused, exit 2" [ "$CODE" = 2 ]
check "  …and nothing edited" not_edited

reset; : > "$FIX/list-err"; run 12 --add-label x
check "the running list cannot be read: exit 2" [ "$CODE" = 2 ]
check "  …and nothing edited" not_edited

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; run --check 9 10
check "--check, one of them running: exit 1" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
reset; run --check 9 10
check "--check, none running: exit 0" [ "$CODE" = 0 ]

for line in '-[ ] #12' '-  [ ] #12' '- [ ] GH-12' '> - [ ] #12' '1. [ ] #12' '- [ ] https://github.com/acme/widgets/issues/12'; do
    reset; python3 -c 'import json,sys; print(json.dumps([{"number":10,"body":"## Tasks\n"+sys.argv[1]+"\n"}]))' "$line" > "$FIX/running.json"; run 12 --add-label x
    check "a running epic's task written as '$line': refused" [ "$CODE" = 1 ]
done

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; echo '{"number":10,"repository_url":"https://api.github.com/repos/other/repo"}' > "$FIX/12.parent"; run 12 --add-label x
check "a parent #10 in another repository, this one's #10 running: the edit goes through" edited "12 --add-label x"

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; echo '{"number":10,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"; run --check 12
check "--check, a lot held through its parent: exit 1" [ "$CODE" = 1 ]
reset; echo '[{"number":10,"body":"## Tasks\n- [ ] #12\n"}]' > "$FIX/running.json"; run --check 12
check "--check, a lot held through a task line: exit 1" [ "$CODE" = 1 ]

reset; echo '[{"number":13,"body":""}]' > "$FIX/running.json"; run 12 13 --add-label x
check "a second issue number passed to gh, that one running: refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
reset; echo '[{"number":13,"body":""}]' > "$FIX/running.json"; run 12 https://github.com/acme/widgets/issues/13 --add-label x
check "a second issue as this repository's URL, running: refused" [ "$CODE" = 1 ]
reset; run 12 https://github.com/other/repo/issues/13 --add-label x
check "an issue URL of another repository: refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
for flag in '-R' '--repo' '--repo=o/r' '-Ro/r'; do
    reset; run 12 "$flag" o/r --add-label x
    check "$flag: refused, nothing edited" bash -c "[ $CODE = 1 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
done
for args in '--add-sub-issue 9,13' '--add-sub-issue=13' '--parent https://github.com/acme/widgets/issues/13' '--remove-sub-issue 13'; do
    reset; echo '[{"number":13,"body":""}]' > "$FIX/running.json"; run 12 $args
    check "a link change naming running #13 ($args): refused" [ "$CODE" = 1 ]
done
for ref in '#13' '--add-sub-issue=#13' 'https://github.com/acme/widgets/issues/13/' 'https://github.com/acme/widgets/issues/13?x=1' 'https://github.com/acme/widgets/pull/13' 'github.com/acme/widgets/issues/13'; do
    reset; echo '[{"number":13,"body":""}]' > "$FIX/running.json"; run 12 "$ref"
    check "running #13 referenced as '$ref': refused" [ "$CODE" = 1 ]
done
for ref in 'https://ghe.example.com/acme/widgets/issues/13' '#x' 'https://github.com/acme/widgets/projects/1'; do
    reset; run 12 "$ref"
    check "an issue-like reference this check cannot read, '$ref': refused, nothing edited" bash -c "[ $CODE = 1 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
done
reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; run 12 --body-file notes/issues/b.md --title 'fix #9 later'
check "a body path and a title naming no running issue: the edit goes through" edited "12 --body-file notes/issues/b.md --title fix #9 later"
for args in '+13' '--add-sub-issue +13' '--add-sub-issue=#+13'; do
    reset; echo '[{"number":13,"body":""}]' > "$FIX/running.json"; run 12 $args
    check "running #13 written signed ($args): refused" [ "$CODE" = 1 ]
done
reset; echo '[{"number":13,"body":""}]' > "$FIX/running.json"; run 12 --title v+13
check "a title holding v+13: the edit goes through" edited "12 --title v+13"
reset; python3 -c 'import json; print(json.dumps([{"number":n,"body":""} for n in range(100, 1100)]))' > "$FIX/running.json"; run 12 --add-label x
check "the running list reaches its cap: exit 2, nothing edited" bash -c "[ $CODE = 2 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; run 12 --milestone 3
check "a flag's numeric value naming no running issue: the edit goes through" edited "12 --milestone 3"

reset; echo '[{"number":10,"body":""}]' > "$FIX/running.json"; echo 'not json' > "$FIX/12.parent"; run 12 --add-label x
check "a parent answer that is not JSON: exit 2" [ "$CODE" = 2 ]
# gh absent: a PATH holding python3 alone, so no gh further down it can answer.
mkdir -p "$TMP/nogh"; ln -s "$(command -v python3)" "$TMP/nogh/python3"
reset; OUT=$(PATH="$TMP/nogh" "$EDIT" 12 --add-label x 2>&1); CODE=$?
check "gh cannot run: exit 2, not 1" [ "$CODE" = 2 ]

reset; run; check "no argument: usage, exit 2" [ "$CODE" = 2 ]
reset; run abc; check "a non-number: usage, exit 2" [ "$CODE" = 2 ]
reset; run --check; check "--check with no number: usage, exit 2" [ "$CODE" = 2 ]

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
