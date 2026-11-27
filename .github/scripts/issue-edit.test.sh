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
# Fake gh: `issue list` prints $FIX/running.json (default []), or $FIX/epics.json for `--label epic`; `api .../issues/N/parent` prints
# $FIX/N.parent, a 404 without it, and fails on $FIX/N.parent-err; $FIX/list-err fails the list;
# `issue edit` succeeds; `issue view N` prints $FIX/N.view (default no label, no comment) and fails on $FIX/N.view-err;
# `pr list` prints $FIX/prs.json (default []) and fails on $FIX/prs-err. Every call goes to $FIX/calls.log.
echo "$*" >> "$FIX/calls.log"
case "$1 $2" in
  "issue list") [ -e "$FIX/list-err" ] && { echo "gh: boom" >&2; exit 1; }
    case "$*" in *"--label epic"*) cat "$FIX/epics.json" 2>/dev/null || echo '[]' ;;
      *) cat "$FIX/running.json" 2>/dev/null || echo '[]' ;; esac ;;
  "issue edit") exit 0 ;;
  "issue view") [ -e "$FIX/$3.view-502" ] && { echo "gh: HTTP 502 Bad Gateway" >&2; exit 1; }
    [ -e "$FIX/$3.view-err" ] && { echo "gh: Could not resolve to an issue" >&2; exit 1; }
    cat "$FIX/$3.view" 2>/dev/null || echo '{"labels":[],"comments":[]}' ;;
  "pr list") [ -e "$FIX/prs-err" ] && { echo "gh: pr boom" >&2; exit 1; }
    cat "$FIX/prs.json" 2>/dev/null || echo '[]' ;;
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
# The script reads the module selection at HEAD of its working directory, so every case runs in a fixture git
# repository: $RUNDIR, with no .skeleton/project.json (every module on) unless a case sets another.
CATALOGUE=$HERE/../../.skeleton/catalogue.json
MREV=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["modules"]["maestro"]["rev"])' "$CATALOGUE")
mkrepo() {  # <dir> [project.json content]: a fresh repository with one commit
    rm -rf "$1"; mkdir -p "$1"; git -C "$1" init -q; printf x > "$1/f"
    if [ -n "${2-}" ]; then mkdir -p "$1/.skeleton"; printf '%s\n' "$2" > "$1/.skeleton/project.json"; cp "$CATALOGUE" "$1/.skeleton/catalogue.json"; fi
    git -C "$1" add -A; git -C "$1" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base
}
RUNDIR=$TMP/rundir; mkrepo "$RUNDIR"
run() { OUT=$(cd "$RUNDIR" && "$EDIT" "$@" 2>&1); CODE=$?; }

echo "issue-edit"

reset; run 12 --body-file b.md
check "no run anywhere: the edit goes through with its arguments" edited "12 --body-file b.md"
check "  …and exits 0" [ "$CODE" = 0 ]
check "  …after checking no Maestro pull request of it is open" bash -c "grep -q '^pr list' '$FIX/calls.log'"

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
mkdir -p "$TMP/nogh"; ln -s "$(command -v python3)" "$TMP/nogh/python3"; ln -s "$(command -v git)" "$TMP/nogh/git"
reset; OUT=$(cd "$RUNDIR" && PATH="$TMP/nogh" "$EDIT" 12 --add-label x 2>&1); CODE=$?
check "gh cannot run: exit 2, not 1" [ "$CODE" = 2 ]
check "…and it is the gh failure that said so" grep -qF 'could not tell whether a Maestro run holds' <<<"$OUT"
# git absent: the selection cannot be read, so nothing is edited (fail closed).
mkdir -p "$TMP/nogit"; ln -s "$(command -v python3)" "$TMP/nogit/python3"
reset; OUT=$(cd "$RUNDIR" && PATH="$TMP/nogit" "$EDIT" 12 --add-label x 2>&1); CODE=$?
check "git cannot run: exit 2, nothing edited" [ "$CODE" = 2 ]
check "…and it names the module selection" grep -qF 'could not read the module selection' <<<"$OUT"

echo "issue-edit --relaunch: cancel and relaunch a running ticket"
# status <n> <headline>...: the issue's Maestro status comments, oldest first, each as Maestro writes it.
status() {
    local n=$1; shift
    python3 -c 'import json,sys
print(json.dumps({"labels": [], "comments": [{"body": "**Maestro** run `p-%s-%d`\n\n%s\n\nLogs: x" % (sys.argv[1], i, h)}
      for i, h in enumerate(sys.argv[2:], 1)]}))' "$n" "$@" > "$FIX/$n.view"
}
maestro_pr() {  # <pr> <closes>: an open pull request on a maestro/ branch closing that issue
    printf '[{"number":%s,"headRefName":"maestro/p-%s-1","body":"Work.\\n\\n---\\n\\nCloses #%s\\n"}]' "$1" "$2" "$2" > "$FIX/prs.json"
}
reset; run --relaunch 12 --body-file b.md
check "no run, no PR, no status comment (a stop that produced nothing): the edit goes through" edited "12 --body-file b.md"
check "  …saying the relabel needs the human's go" has "needs the human's go"
reset; status 12 '**Stopped** by `/maestro stop`.'; run --relaunch 12 --body-file b.md
check "a run stopped, with no PR: the edit goes through (must remain allowed)" edited "12 --body-file b.md"
reset; status 12 '**Running.** This comment is rewritten as the run moves on.'; run --relaunch 12 --body-file b.md
check "the run is still live (the stop has not reached it): refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
check "  …saying the run is not released yet" has "not released"
reset; status 12 '**Running.** This comment is rewritten as the run moves on.' '**Stopped** by `/maestro stop`.'; run --relaunch 12 --body-file b.md
check "only the newest status comment counts: a stopped later run lets the edit through" edited "12 --body-file b.md"
reset; status 12 '**Stopped** by `/maestro stop`.'; maestro_pr 77 12; run --relaunch 12 --body-file b.md
check "the label is gone but its Maestro PR is still open: refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
check "  …naming the PR to close" has "#77"
reset; maestro_pr 77 120; run --relaunch 12 --body-file b.md
check "an open Maestro PR closing #120, not #12: the edit goes through" edited "12 --body-file b.md"
reset; printf '[{"number":78,"headRefName":"feat/x","body":"Closes #12\\n"}]' > "$FIX/prs.json"; run --relaunch 12 --body-file b.md
check "an open PR closing #12 from a branch that is not Maestro's: the edit goes through" edited "12 --body-file b.md"
reset; echo '{"labels":[{"name":"maestro:pr-open"}],"comments":[]}' > "$FIX/12.view"; run --relaunch 12 --body-file b.md
check "maestro:pr-open still on the issue: refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
reset; echo '{"number":10,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"
status 10 '**Running.** This comment is rewritten as the run moves on.'; run --relaunch 12 --body-file b.md
check "a lot whose epic's run is still live: refused" [ "$CODE" = 1 ]
check "  …naming the epic" has "#10"
reset; echo '{"number":10,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"; maestro_pr 77 10; run --relaunch 12 --body-file b.md
check "a lot's epic still has an open Maestro PR that closes only the epic: refused" [ "$CODE" = 1 ]
check "  …naming the epic's PR" has "#77"
check "  …and nothing edited" not_edited
reset; echo '{"number":10,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"; run --relaunch 12 --body-file b.md
check "a lot whose epic has no open PR: the edit goes through (must remain allowed)" edited "12 --body-file b.md"
reset; echo '[{"number":10,"body":"## Tasks\n- [ ] #12 the lot\n"}]' > "$FIX/epics.json"
status 10 '**Running.** This comment is rewritten as the run moves on.'; run --relaunch 12 --body-file b.md
check "a lot linked to its epic only by the epic's task list: the epic's live run refuses the edit" [ "$CODE" = 1 ]
check "  …naming the epic" has "#10"
reset; echo '[{"number":10,"body":"## Tasks\n- [ ] #13 another lot\n"}]' > "$FIX/epics.json"
status 10 '**Running.** This comment is rewritten as the run moves on.'; run --relaunch 12 --body-file b.md
check "an epic whose task list does not name the lot is no business of the edit (must remain allowed)" edited "12 --body-file b.md"
reset; echo '[{"number":12,"body":""}]' > "$FIX/running.json"; run --relaunch 12 --body-file b.md
check "maestro:go still on the issue: refused as before" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
reset; : > "$FIX/prs-err"; run --relaunch 12 --body-file b.md
check "the pull requests cannot be read: exit 2, nothing edited" bash -c "[ $CODE = 2 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; run --relaunch; check "--relaunch with no number: usage, exit 2" [ "$CODE" = 2 ]

echo "issue-edit: Maestro's open pull request, by branch and by Refs"
pr982() {  # the shape of an epic's pull request: lots closed, one left as Refs
    printf '[{"number":982,"headRefName":"maestro/widgets-959-1","body":"Epic run.\\n\\nCloses #962\\nCloses #963\\nCloses #964\\nCloses #965\\nCloses #966\\nRefs #967\\nRefs #959\\n"}]' > "$FIX/prs.json"
}
reset; pr982; run --relaunch 967 --body-file b.md
check "a lot the epic's open PR only Refs: --relaunch refused" [ "$CODE" = 1 ]
check "  …naming the PR" has "#982"
check "  …and nothing edited" not_edited
reset; pr982; run --relaunch 959 --body-file b.md
check "the epic the PR Refs: --relaunch refused" [ "$CODE" = 1 ]
reset; printf '[{"number":919,"headRefName":"maestro/widgets-901-1","body":"Implements #901 (Refs #779 for the costs-against-revenue part)"}]' > "$FIX/prs.json"; run --relaunch 779 --body-file b.md
check "a sentence that merely mentions an issue does not hold it" [ "$CODE" = 0 ]
reset; printf '[{"number":982,"headRefName":"maestro/widgets-959-1","body":"no reference"}]' > "$FIX/prs.json"
echo '{"number":959,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/967.parent"; run --relaunch 967 --body-file b.md
check "a PR found by its branch alone, on the lot's epic: --relaunch refused" [ "$CODE" = 1 ]
check "  …naming the PR" has "#982"
reset; printf '[{"number":982,"headRefName":"maestro/widgets-9590-1","body":"no reference"}]' > "$FIX/prs.json"; run --relaunch 959 --body-file b.md
check "a branch of #9590 is not #959's (must remain allowed)" edited "959 --body-file b.md"
reset; pr982; run --relaunch 968 --body-file b.md
check "an issue the PR does not name: the edit goes through (must remain allowed)" edited "968 --body-file b.md"

echo "issue-edit: an ordinary edit while Maestro's pull request is open"
reset; pr982; run 967 --body-file b.md
check "maestro:go gone, the epic's PR open and Refs the lot: refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
check "  …pointing to --relaunch" has "issue-edit --relaunch 967"
check "  …naming the branch fix for a code finding" has "fixed on its branch"
check "  …stating a stopped run is not finished" has "a stopped run is not finished"
check "  …telling the agent to ask the human when in doubt" has "ask the human"
check "  …naming the doc bullet that owns the definition" has "A finished run is not relaunched for a code finding"
reset; status 12 '**Stopped** by `/maestro stop`.'; sed -i.bak 's/"labels": \[\]/"labels": [{"name": "maestro:pr-open"}]/' "$FIX/12.view"; run 12 --add-label x
check "a stopped run with maestro:pr-open: refused" [ "$CODE" = 1 ]
check "  …never offering the branch fix without the qualifier" has "a stopped run is not finished"
reset; echo '{"labels":[{"name":"maestro:pr-open"}],"comments":[]}' > "$FIX/12.view"; run 12 --add-label x
check "maestro:pr-open on the issue: an ordinary edit is refused" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
reset; echo '{"number":10,"repository_url":"https://api.github.com/repos/acme/widgets"}' > "$FIX/12.parent"
echo '{"labels":[{"name":"maestro:pr-open"}],"comments":[]}' > "$FIX/10.view"; run 12 --add-label x
check "maestro:pr-open on the lot's epic: an ordinary edit is refused" [ "$CODE" = 1 ]
reset; status 12 '**Running.** This comment is rewritten as the run moves on.'; run 12 --add-label x
check "a stale Running comment alone does not hold an ordinary edit (must remain allowed)" edited "12 --add-label x"
reset; pr982; run --check 967
check "--check still reads the label alone (must remain allowed)" [ "$CODE" = 0 ]

echo "issue-edit: what review of the port found"
reset; printf '[{"number":982,"headRefName":"maestro/other-name-959-1","body":"no reference"}]' > "$FIX/prs.json"; run --relaunch 959 --body-file b.md
check "a branch Maestro names after its project, not the repository: --relaunch refused" [ "$CODE" = 1 ]
check "  …naming the PR" has "#982"
reset; printf '[{"number":982,"headRefName":"maestro/other-name-9590-1","body":"no reference"}]' > "$FIX/prs.json"; run --relaunch 959 --body-file b.md
check "a branch of #9590 under another project name is not #959's (must remain allowed)" edited "959 --body-file b.md"
reset; maestro_pr 77 13; run 12 --add-sub-issue 13
check "an ordinary edit also holds an issue it names in its arguments: #13's open Maestro PR refuses it" [ "$CODE" = 1 ]
check "  …and nothing edited" not_edited
reset; run 12 --add-sub-issue 13
check "the same edit with no PR open goes through (must remain allowed)" edited "12 --add-sub-issue 13"
reset; run --relaunch 12 --body-file b.md --title maestro:go
check "--relaunch with maestro:go as a title is no relabel (must remain allowed)" edited "12 --body-file b.md --title maestro:go"
reset; run --relaunch 12 --body-file b.md --remove-label maestro:go
check "--relaunch removing maestro:go is no relabel (must remain allowed)" edited "12 --body-file b.md --remove-label maestro:go"
reset; : > "$FIX/prs-err"; run 12 --body-file b.md
check "an ordinary edit whose pull requests cannot be read: exit 2, nothing edited" bash -c "[ $CODE = 2 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; printf '[{"number":78,"headRefName":"feat/x","body":"Closes #12\\n"}]' > "$FIX/prs.json"; run 12 --body-file b.md
check "an ordinary edit with an open PR from a branch that is not Maestro's goes through (must remain allowed)" edited "12 --body-file b.md"

echo "issue-edit: what the second review found"
reset; : > "$FIX/2.view-err"; run 12 --title "Lots 1, 2"
check "a number in free text that is no issue does not fail the edit (the edited issue is checked, the extra is best effort)" edited '12 --title Lots 1, 2'
reset; maestro_pr 77 13; : > "$FIX/13.view-502"; run 12 --add-sub-issue 13
check "a held issue named in the call whose lookup fails for another reason than no-such-issue: exit 2, nothing edited" bash -c "[ $CODE = 2 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; : > "$FIX/12.view-err"; run 12 --title "x"
check "the edited issue that cannot be read still fails closed: exit 2, nothing edited" bash -c "[ $CODE = 2 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; run --relaunch 12 --body-file b.md --add-label '"maestro:go"'
check "--relaunch with a CSV-quoted maestro:go is still a relabel" bash -c "[ $CODE = 1 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; run --relaunch 12 --body-file b.md --add-label 'x,"maestro:go"'
check "  …inside a comma list too" bash -c "[ $CODE = 1 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
reset; printf '[{"number":982,"headRefName":"maestro/widgets-959-1","body":"refs #779 for the costs part, as the model wrote it.\\n\\n---\\n\\n**Epic #959, as Maestro recorded it** (composed by Maestro, not by the model):\\n\\nCloses #962\\nRefs #959 — lots left open\\n"}]' > "$FIX/prs.json"; run --relaunch 779 --body-file b.md
check "an issue only the model's neutralised prose names (refs #779 above the footer) is not held" edited "779 --body-file b.md"
reset; printf '[{"number":982,"headRefName":"maestro/widgets-959-1","body":"Prose.\\n\\n---\\n\\n**Epic #959, as Maestro recorded it** (composed by Maestro, not by the model):\\n\\nCloses #962\\nRefs #967 — its build failed\\n"}]' > "$FIX/prs.json"; run --relaunch 967 --body-file b.md
check "an issue the composed footer Refs is held" [ "$CODE" = 1 ]
reset; printf '[{"number":990,"headRefName":"maestro/widgets-12-1","isCrossRepository":true,"body":"Closes #12"}]' > "$FIX/prs.json"; run --relaunch 12 --body-file b.md
check "a pull request from a fork on a maestro/ branch holds nothing" edited "12 --body-file b.md"
reset; printf '[{"number":990,"headRefName":"maestro/widgets-12-1","isCrossRepository":false,"body":"Closes #12"}]' > "$FIX/prs.json"; run --relaunch 12 --body-file b.md
check "…while the same pull request from this repository holds the issue (must remain)" [ "$CODE" = 1 ]
reset; maestro_pr 77 12; run 12 --body-file b.md
check "the refusal for an open pull request says an epic's partial one is merged first, not closed" has "closing it unmerged discards the lots it built"

echo "issue-edit --relaunch: the relabel is the human's"
for args in '--add-label maestro:go' '--add-label=maestro:go' '--add-label x,maestro:go' '--add-label MAESTRO:GO'; do
    reset; run --relaunch 12 --body-file b.md $args
    check "--relaunch with $args: refused, nothing edited" bash -c "[ $CODE = 1 ] && ! grep -q '^issue edit' '$FIX/calls.log'"
done
reset; run 12 --add-label maestro:go
check "an ordinary edit adding maestro:go is not this check's (must remain allowed)" edited "12 --add-label maestro:go"

reset; run; check "no argument: usage, exit 2" [ "$CODE" = 2 ]
reset; run abc; check "a non-number: usage, exit 2" [ "$CODE" = 2 ]
reset; run --check; check "--check with no number: usage, exit 2" [ "$CODE" = 2 ]

echo "issue-edit: the maestro module selection at HEAD"
OFFB="{\"version\": 3, \"features\": {\"maestro\": {\"on\": false, \"rev\": $MREV}}}"
ONB="{\"version\": 3, \"features\": {\"maestro\": {\"on\": true, \"rev\": $MREV}}}"
no_hold_lookup() { ! grep -q '^issue list\|^pr list\|^issue view\|^api' "$FIX/calls.log"; }
mkrepo "$RUNDIR" "$OFFB"
reset; : > "$FIX/list-err"; : > "$FIX/prs-err"; run 12 --body-file b.md
check "maestro off: the edit /specify makes is logged and exits 0" edited "12 --body-file b.md"
check "  ...exit 0" [ "$CODE" = 0 ]
check "  ...with no issue list, pr list, issue view or api call" no_hold_lookup
reset; run --check 12 13
check "maestro off, --check: exit 0" [ "$CODE" = 0 ]
check "  ...no gh call logged" bash -c "[ ! -e '$FIX/calls.log' ]"
reset; run 12 -R o/r --add-label x
check "maestro off, -R: refused, exit 1" [ "$CODE" = 1 ]
check "  ...nothing edited" not_edited
reset; run 12 https://github.com/other/repo/issues/13 --add-label x
check "maestro off, another repository's issue URL: refused, exit 1" [ "$CODE" = 1 ]
check "  ...nothing edited" not_edited
reset; run 12 https://github.com/acme/widgets/issues/13 --add-label x
check "maestro off, this repository's issue URL: the edit goes through (must remain allowed)" edited "12 https://github.com/acme/widgets/issues/13 --add-label x"
reset; run --relaunch 12 --body-file b.md
check "maestro off, --relaunch: exit 2" [ "$CODE" = 2 ]
check "  ...naming the maestro module" has "maestro module is off"
check "  ...nothing edited" bash -c "[ ! -e '$FIX/calls.log' ] || ! grep -q '^issue edit' '$FIX/calls.log'"
mkrepo "$RUNDIR" "$ONB"
reset; : > "$FIX/prs-err"; run 12 --body-file b.md
check "maestro on with the pull request list failing: exit 2 (must remain refused)" [ "$CODE" = 2 ]
check "  ...nothing edited" not_edited
reset; echo '[{"number":12,"body":""}]' > "$FIX/running.json"; run 12 --body-file b.md
check "maestro on, a run holds the issue: refused (must remain refused)" [ "$CODE" = 1 ]
mkrepo "$RUNDIR" '{"version": 3, "features": {"maestro": {"on": false}}}'
reset; run 12 --body-file b.md
check "a maestro entry without rev at HEAD: exit 2" [ "$CODE" = 2 ]
check "  ...features-unreadable" has "features-unreadable"
check "  ...nothing edited" bash -c "[ ! -e '$FIX/calls.log' ] || ! grep -q '^issue edit' '$FIX/calls.log'"

echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
