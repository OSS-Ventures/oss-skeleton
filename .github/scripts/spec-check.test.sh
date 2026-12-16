#!/usr/bin/env bash
# Tests for .github/scripts/spec-check: the filing audit, run on issues already filed.
# Hermetic: a fake gh answers from fixture files, and a throwaway git repo stands in for HEAD.
# Run: bash .github/scripts/spec-check.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CHECK=${CHECK:-$HERE/spec-check}
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1))
         # an intermittent failure must explain itself: the exit code and the head of what was read
         printf '       rc=%s output: %s\n' "${RC-}" "$(head -c 400 < <(printf '%s' "${OUT-}") | tr '\n' '|')"; fi
}
eq() { [ "$1" = "$2" ]; }
lacks() { ! has "$1"; }
has() { grep -q -- "$1" <<<"$OUT"; }

REPO=$TMP/repo; FIX=$TMP/fix; BIN=$TMP/bin
mkdir -p "$FIX" "$BIN"
cat > "$BIN/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh, keyed on its arguments: `issue view N` prints $FIX/N.md as JSON (title from N.title, a null
# body when N.null exists), `api .../issues/N/sub_issues` prints N.subs (default []), wrapped as
# --slurp wraps pages; `api graphql` answers issue n's parent from N.parent (a number; default none) in the
# state N.parent-state holds (default OPEN), and
# fails when parent.fail exists; `issue list` prints $FIX/open-lots.json (default []), and fails when list.fail exists;
# N.state sets the state (default OPEN); every `issue view N` appends N to views.log;
# $FIX/fail makes every call fail.
[ -e "$FIX/fail" ] && { echo "gh: boom" >&2; exit 1; }
case "$1 $2" in
  "repo view") echo "acme/widgets" ;;
  "issue list") [ -e "$FIX/list.fail" ] && { echo "gh: list boom" >&2; exit 1; }
    if [ -f "$FIX/open-lots.json" ]; then cat "$FIX/open-lots.json"; else echo '[]'; fi ;;
  "issue view") echo "$3" >> "$FIX/views.log"; [ -f "$FIX/$3.md" ] || { echo "gh: no issue $3" >&2; exit 1; }
    # No python launch for the common case: a numeric issue whose files hold no control character beyond
    # newline and tab (a CR reads differently through python's text mode) is spelled in bash; anything else takes the json.dumps path below.
    if [[ $3 =~ ^[0-9]+$ ]]; then
        t=t; st=OPEN; body=; ok=1
        [ -f "$FIX/$3.title" ] && { IFS= read -r -d "" t < "$FIX/$3.title"; t=${t#"${t%%[![:space:]]*}"}; t=${t%"${t##*[![:space:]]}"}; }
        [ -f "$FIX/$3.state" ] && { IFS= read -r -d "" st < "$FIX/$3.state"; st=${st#"${st%%[![:space:]]*}"}; st=${st%"${st##*[![:space:]]}"}; }
        [ -e "$FIX/$3.null" ] || IFS= read -r -d "" body < "$FIX/$3.md"
        esc() { local s=$1; s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\n'/\\n}; s=${s//$'\t'/\\t}
                [[ $s =~ [[:cntrl:]] ]] && ok=; ESC=$s; }
        esc "$t"; jt=$ESC; esc "$st"; js=$ESC
        if [ -e "$FIX/$3.null" ]; then jb=null; else esc "$body"; jb="\"$ESC\""; fi
        if [ -n "$ok" ]; then printf '{"number": %s, "title": "%s", "body": %s, "state": "%s"}\n' "$((10#$3))" "$jt" "$jb" "$js"; exit 0; fi
    fi
    python3 -c 'import json,os,sys
n, fix = sys.argv[1], sys.argv[2]
def read(name, default):
    try: return open(os.path.join(fix, name)).read().strip()
    except OSError: return default
body = None if os.path.exists(os.path.join(fix, n + ".null")) else open(os.path.join(fix, n + ".md")).read()
print(json.dumps({"number": int(n), "title": read(n + ".title", "t"), "body": body, "state": read(n + ".state", "OPEN")}))' "$3" "$FIX" ;;
  "api graphql") [ -e "$FIX/parent.fail" ] && { echo "gh: parent boom" >&2; exit 1; }
    n=; for a in "$@"; do case "$a" in n=*) n=${a#n=} ;; esac; done
    [ -n "$n" ] || exit 1
    pstate=$( [ -f "$FIX/$n.parent-state" ] && cat "$FIX/$n.parent-state" || echo OPEN)
    if [ -f "$FIX/$n.parent" ]; then parent="{\"number\":$(cat "$FIX/$n.parent"),\"state\":\"$pstate\"}"; else parent=null; fi
    printf '{"data":{"repository":{"issue":{"number":%s,"parent":%s}}}}\n' "$n" "$parent" ;;
  "api "*) n=$(printf '%s' "${!#}" | sed -n 's#.*/issues/\([0-9]*\)/sub_issues.*#\1#p')
    [ -n "$n" ] || exit 1
    subs=$( [ -f "$FIX/$n.subs" ] && cat "$FIX/$n.subs" || echo '[]')
    printf '[%s]\n' "$subs" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$BIN/gh"

rm -rf "$REPO"; mkdir -p "$REPO/.github" "$REPO/src"
printf 'depends_on\n' > "$REPO/src/a.py"; printf 'x\n' > "$REPO/src/b.py"
mkdir -p "$REPO/docs"; printf 'x\n' > "$REPO/docs/x.md"
printf 'write_paths: ["src/**"]\ndeny_paths: []\nepic:\n  integrator_paths: []\n' > "$REPO/.maestro.yml"
git -C "$REPO" init -q
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base

# The plain French recap every body opens with (recap.py): the four issue bullets, which an epic follows
# with its Lots bullet and one line per task line.
recap() {
    printf '## Récap en français\n- **Pourquoi** : une raison\n- **Ce que ça fera** : un effet\n'
    printf -- "- **Comment on saura que c'est fait** : un test passe\n- **À savoir** : rien\n"
}
lot() {  # <n> <owns> <seams>
    { recap; printf '\n## Brief\n\n### Owns\n- %s\n\n### Reads\n\n### Creates\n\n### Seams\n%s\n' "$2" "$3"; } > "$FIX/$1.md"
}
epic() {  # <n> <completeness: yes|no> [tasks, default two plain lines]; titled `epic:` as the lane reads it
    local tasks=${3-$'- [ ] #11 first\n- [ ] #12 second'}
    { recap; printf -- '- **Lots** :\n'
      printf '%s\n' "$tasks" | sed -nE 's/^[[:space:]]*[-*][[:space:]]*\[[ xX]\][[:space:]]*#([0-9]+).*/  - #\1 — un lot/p'
      printf '\n## Plan\n\n## Tasks\n%s\n\n' "$tasks"
      [ "$2" = yes ] && printf '## Completeness check\n\nEvery ask maps to a lot.\n'; } > "$FIX/$1.md"
    echo "Epic: the plan" > "$FIX/$1.title"
}
reset() { rm -f "$FIX"/*; }
run() { OUT=$(cd "${RUNREPO:-$REPO}" && PATH="$BIN:$PATH" FIX=$FIX "${SCRIPT:-$CHECK}" "$@" 2>&1); RC=$?; }

echo "spec-check: epics"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
run 10
check "a sound epic passes" eq "$RC" 0
check "…and reports its lots" has "#10: no refusal (2 lot(s))"
epic 10 no; run 10
check "an epic without a Completeness check is refused" eq "$RC" 1
check "…naming the section" has "Completeness check"
epic 10 yes; lot 12 'src/b.py' '- exists: `nope` in `src/b.py`'; run 10
check "a lot whose seam symbol HEAD lacks is refused" eq "$RC" 1
check "…with that lot's issue number on the line" has "#12:"
lot 12 'src/a.py' ''; run 10
check "two lots owning one file are refused" eq "$RC" 1

echo "spec-check: what makes an epic (Maestro's epic route)"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''
lot 30 'src/missing.py' ''; printf '\n## Tasks\n- [ ] #11 first\n\n## Completeness check\n\nAll.\n' >> "$FIX/30.md"; run 30
check "a titled-ordinary issue with a Tasks list is audited itself, not its task" eq "$RC" 1
check "…naming its own missing path under its own number" has "#30: .*src/missing.py"
lot 30 'src/a.py' ''; printf '\n## Tasks\n- [ ] #11 first\n' >> "$FIX/30.md"; lot 11 'src/b.py' ''; run 30
check "the same shape with sound own paths is allowed, as one lot" has "#30: no refusal (1 lot(s))"
reset; epic 10 yes ''; run 10
check "an epic-titled issue with no readable task line is refused" eq "$RC" 1
check "…saying so" has "no readable task line"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; echo "plan" > "$FIX/10.title"
printf '[{"number":11,"repository_url":"https://api.github.com/repos/acme/widgets"},{"number":12,"repository_url":"https://api.github.com/repos/acme/widgets"}]' > "$FIX/10.subs"; run 10
check "an epic by sub-issues, tasks matching them, is allowed" eq "$RC" 0
printf '[{"number":11,"repository_url":"https://api.github.com/repos/acme/widgets"},{"number":12,"repository_url":"https://api.github.com/repos/acme/widgets"},{"number":13,"repository_url":"https://api.github.com/repos/acme/widgets"}]' > "$FIX/10.subs"; run 10
check "a sub-issue the Tasks list omits is refused" eq "$RC" 1
check "…naming it" has "#13"
printf '[{"number":11,"repository_url":"https://api.github.com/repos/acme/widgets"}]' > "$FIX/10.subs"; run 10
check "a task that is not a sub-issue is refused" eq "$RC" 1
check "…naming it" has "#12"

echo "spec-check: every reference on a task line"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes $'- [ ] #11 first; related #12'; run 10
check "a second reference on a task line is refused" eq "$RC" 1
check "…naming it" has "#12"
reset; lot 11 'src/a.py' ''; epic 10 yes $'- [ ] https://github.com/other/repo/issues/5'; run 10
check "a foreign issue URL on a task line is refused" eq "$RC" 1
reset; lot 11 'src/a.py' ''; epic 10 yes $'- [ ] #10 itself\n- [ ] #11 first'; run 10
check "a task naming the epic itself is refused" eq "$RC" 1
check "…saying so" has "the epic itself"

echo "spec-check: the write boundary"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; run 10
check "paths inside write_paths pass the boundary" eq "$RC" 0
lot 12 'docs/x.md' ''; run 10
check "an owned path outside write_paths is refused" eq "$RC" 1
check "…under that lot's number" has "#12:"

echo "spec-check: spec-audit's exit code decides"
STUB=$TMP/stub; mkdir -p "$STUB/.github/scripts"
cp "$CHECK" "$STUB/.github/scripts/spec-check"
cp "$HERE/../agent-issue-brief" "$HERE/../agent-write-boundary" "$STUB/.github/"
cp "$HERE/recap.py" "$STUB/.github/scripts/"
mkdir -p "$STUB/.skeleton"; cp "$HERE/../../.skeleton/render" "$HERE"/../../.skeleton/render_*.py "$STUB/.skeleton/"  # the reader loads render and its siblings
stub() { printf '#!/usr/bin/env bash\n%s\n' "$1" > "$STUB/.github/scripts/spec-audit"; chmod +x "$STUB/.github/scripts/spec-audit"; }
reset; lot 20 'src/a.py' ''; SCRIPT=$STUB/.github/scripts/spec-check
stub 'echo "noise" >&2; exit 0'; run 20
check "exit 0 passes whatever is on stderr" eq "$RC" 0
stub 'exit 1'; run 20
check "exit 1 with no line is an error, not a pass" eq "$RC" 2
check "…saying it refused without saying why" has "without saying why"
stub 'echo "Traceback: boom" >&2; exit 1'; run 20
check "exit 1 with a traceback and no spec-audit line is an error" eq "$RC" 2
stub 'echo "spec-audit: #20: no-owns: no" >&2; exit 1'; run 20
check "exit 1 with a spec-audit line is a refusal" eq "$RC" 1
stub 'echo "spec-audit: x: no" >&2; exit 1'; run 20
check "exit 1 with a line that carries no code is an error, not a refusal" eq "$RC" 2
stub 'echo "spec-audit: x: not-a-code: no" >&2; exit 1'; run 20
check "exit 1 with a code outside the table is an error, not a refusal" eq "$RC" 2
check "…the environment code audit-failed" has "audit-failed"
stub 'echo "bad usage" >&2; exit 2'; run 20
check "exit 2 is an error" eq "$RC" 2
check "…carrying its stderr" has "bad usage"
stub 'echo "spec-audit: config-invalid: .maestro.yml is not YAML" >&2; exit 2'; run 20
check "exit 2 with an environment code keeps that code" has "^spec-check: config-invalid: .maestro.yml is not YAML"
check "…and not audit-failed" lacks "audit-failed"
stub 'echo "bad directory: db/migrations width=6" >&2; echo "spec-audit: config-invalid: migration config refused" >&2; exit 2'; run 20
check "exit 2 with a detail line keeps the code" has "^spec-check: config-invalid: migration config refused"
check "…and the detail line before it" has "bad directory: db/migrations width=6"
stub 'echo "spec-audit: no-owns: a refusal code is not an environment fault" >&2; exit 2'; run 20
check "exit 2 naming a refusal code stays audit-failed" has "^spec-check: audit-failed: "
stub 'echo "spec-audit: made-up-code: x" >&2; exit 2'; run 20
check "exit 2 naming an unknown code stays audit-failed" has "^spec-check: audit-failed: "
stub 'kill -9 $$'; run 20
check "a signal death is an error" eq "$RC" 2
stub 'printf "%s\n" "$@" > "'"$TMP"'/audit.args"; exit 0'; run 20
check "a standalone issue is audited in standalone mode" grep -qx -- --standalone "$TMP/audit.args"
reset; lot 11 'src/a.py' ''; epic 10 yes $'- [ ] #11 only'; run 10
check "an epic with a single open lot audits it as a lot, not standalone" eq "$(grep -cx -- --standalone "$TMP/audit.args")" 0
check "…and the lot is still audited" grep -q "lot-11.md" "$TMP/audit.args"
echo 10 > "$FIX/11.parent"; run 11
check "a lot checked by its own number is audited as a lot: it has a parent" eq "$(grep -cx -- --standalone "$TMP/audit.args")" 0
echo CLOSED > "$FIX/11.parent-state"; run 11
check "a lone lot of a closed epic is audited standalone, as Maestro builds it" grep -qx -- --standalone "$TMP/audit.args"
echo OPEN > "$FIX/11.parent-state"; run 11
check "…while a lot of an open epic stays a lot (must remain allowed)" eq "$(grep -cx -- --standalone "$TMP/audit.args")" 0
unset SCRIPT

echo "spec-check: a standalone issue is its own integrator"
RUNREPO=$TMP/repo5; rm -rf "$RUNREPO"; cp -R "$REPO" "$RUNREPO"
printf 'write_paths: ["src/**"]\ndeny_paths: []\nepic:\n  integrator_paths: [src/a.py]\n' > "$RUNREPO/.maestro.yml"
git -C "$RUNREPO" add .maestro.yml
git -C "$RUNREPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m registry
reset; lot 20 'src/a.py' ''; run 20
check "a standalone issue owning a registry file passes" eq "$RC" 0
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; run 10
check "an epic's lot owning the same registry file is refused" eq "$RC" 1
check "…under the lot's number, naming the integrator" has "^spec-check: #11: .*integrator"
echo 10 > "$FIX/11.parent"; run 11
check "an epic's lot checked by its own number, owning a registry file, is refused: it has a parent" eq "$RC" 1
check "…naming the integrator" has "^spec-check: #11: .*integrator"
reset; lot 20 'src/a.py' ''; touch "$FIX/parent.fail"; run 20
check "an issue whose parent cannot be read is audited as a lot, failing closed" eq "$RC" 1
check "…and says the parent was unread" has "warning parent-unread: "
unset RUNREPO

echo "spec-check: --ref pins the audit to that commit"
RUNREPO=$TMP/repo4; rm -rf "$RUNREPO"; cp -R "$REPO" "$RUNREPO"
FIRST=$(git -C "$RUNREPO" rev-parse HEAD)
git -C "$RUNREPO" rm -q src/b.py
git -C "$RUNREPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m dropb
reset; lot 20 'src/b.py' ''
run 20
check "a lot owning a file HEAD no longer tracks is refused at HEAD" has "^spec-check: #20: owns-missing-creates: "
run --ref "$FIRST" 20
check "…and passes with --ref naming the commit that tracked it" eq "$RC" 0
lot 20 'src/a.py' ''
run --ref "$FIRST" 20
check "a lot valid at both commits passes with --ref" eq "$RC" 0
unset RUNREPO

echo "spec-check: unpinned paths"
RUNREPO=$TMP/repo2; rm -rf "$RUNREPO"; cp -R "$REPO" "$RUNREPO"
printf 'write_paths: ["src/**"]\ndeny_paths: []\n' > "$RUNREPO/.maestro.yml"; git -C "$RUNREPO" add .maestro.yml
git -C "$RUNREPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m nolist
reset; lot 20 'src/a.py' ''; run 20
check "spec-audit's own usage error (no integrator list) is exit 2" eq "$RC" 2
unset RUNREPO
reset; lot 11 'src/a.py' ''; epic 10 yes; run 10
check "an epic whose lot fetch fails is an error, not a refusal" eq "$RC" 2
reset; lot 21 'src/a.py' ''; touch "$FIX/21.null"; run 21
check "a null body is refused as a lot with no Owns, not a crash" eq "$RC" 1

echo "spec-check: foreign sub-issues, as Maestro counts them"
FOREIGN='{"number":3,"repository_url":"https://api.github.com/repos/other/repo"}'
HERE_SUBS='{"number":11,"repository_url":"https://api.github.com/repos/acme/widgets"},{"number":12,"repository_url":"https://api.github.com/repos/acme/widgets"}'
reset; lot 20 'src/a.py' ''; printf '[%s]' "$FOREIGN" > "$FIX/20.subs"; run 20
check "an ordinary issue whose only sub-issue is foreign is refused, not audited as one lot" eq "$RC" 1
check "…naming the foreign item" has "other/repo#3 is in another repository"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; printf '[%s]' "$FOREIGN" > "$FIX/10.subs"; run 10
check "with only foreign sub-issues, both tasks are refused as not sub-issues" has "task #11 is not a sub-issue"
check "…and the other task too" has "task #12 is not a sub-issue"
check "…and the foreign item" has "other/repo#3"
printf '[%s,%s]' "$HERE_SUBS" "$FOREIGN" > "$FIX/10.subs"; run 10
check "a mixed epic is refused" eq "$RC" 1
check "…for the foreign item" has "other/repo#3"
check "…and for nothing else" lacks "is not a sub-issue"

echo "spec-check: references per task line"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes $'- [ ] #11 first, depends on #12\n- [ ] #12 second'; run 10
check "a line referencing another task is refused" eq "$RC" 1
check "…naming the line's task and the extra reference" has "task line #11 also references #12"
epic 10 yes $'- [ ] #11 first (see #10)\n- [ ] #12 second'; run 10
check "a line mentioning the epic's own number is refused" eq "$RC" 1
epic 10 yes $'- [ ] #11 first lot\n- [ ] #12 second lot'; run 10
check "plain task lines stay allowed" eq "$RC" 0
epic 10 yes $'- [ ] #11 first lot\n- [ ] #12 second lot\n- [x] shipped in #14'; run 10
check "a ticked prose line referencing a non-task is refused" has "references #14, which is not a task"
epic 10 yes $'- [ ] #11 first lot\n- [ ] #12 second lot\n> - [ ] #14 quoted'; run 10
check "a quoted task line task_hints cannot see is refused" has "references #14, which is not a task"
epic 10 yes $'- [ ] #11 first lot\n- [ ] #12 second lot\n- [x] delivered in (#99)'; run 10
check "a ticked noncanonical item is refused" has "references #99, which is not a task"

echo "spec-check: the write_paths are HEAD's .maestro.yml"
reset; lot 20 'src/a.py' ''
RUNREPO=$TMP/repo3; rm -rf "$RUNREPO"; cp -R "$REPO" "$RUNREPO"
git -C "$RUNREPO" rm -q .maestro.yml
git -C "$RUNREPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m noconfig
run 20
check "a .maestro.yml missing at HEAD (module on by default) passes: Maestro decides at admission" eq "$RC" 0
check "…spec-check printing the admission line in its own output" has "^spec-check: no .maestro.yml at the audited commit; Maestro decides eligibility at admission"
check "…and spec-audit's own line is not the only one" eq "$(grep -c 'Maestro decides eligibility at admission' <<<"$OUT")" 1
lot 20 'docs/x.md' ''; run 20
check "…a path the old boundary would refuse is not checked here (no boundary without a file)" eq "$RC" 0
lot 20 'src/a.py' ''
printf '#!/bin/bash\ncase "$*" in *"$FAKE_GIT_FAIL"*) echo "fake git failure" >&2; exit 128;; esac\nexec "%s" "$@"\n' "$(command -v git)" > "$TMP/gitbin-git"
mkdir -p "$TMP/gitbin"; mv "$TMP/gitbin-git" "$TMP/gitbin/git"; chmod +x "$TMP/gitbin/git"
OUT=$(cd "$RUNREPO" && PATH="$TMP/gitbin:$BIN:$PATH" FAKE_GIT_FAIL="ls-tree --full-tree" FIX=$FIX "$CHECK" 20 2>&1); RC=$?
check "a failed ls-tree on a valid commit is exit 2 config-invalid, never absent (through spec-audit's helper call)" eq "$RC" 2
check "…naming config-invalid" has "config-invalid"
# spec-check's OWN helper call: a copy of the scripts with spec-audit stubbed to pass, so only boundary_problems lists the tree
OWNSTUB=$TMP/own-stub; rm -rf "$OWNSTUB"; mkdir -p "$OWNSTUB/scripts"; cp "$HERE/../agent-issue-brief" "$OWNSTUB/"; cp -R "$HERE/../../.skeleton" "$OWNSTUB/../.skeleton" 2>/dev/null
cp "$HERE/spec-check" "$OWNSTUB/scripts/"; cp "$HERE"/recap.py "$OWNSTUB/scripts/" 2>/dev/null
printf '#!/bin/sh\nexit 0\n' > "$OWNSTUB/scripts/spec-audit"; chmod +x "$OWNSTUB/scripts/spec-audit"
OUT=$(cd "$RUNREPO" && PATH="$TMP/gitbin:$BIN:$PATH" FAKE_GIT_FAIL="ls-tree --full-tree" FIX=$FIX "$OWNSTUB/scripts/spec-check" 20 2>&1); RC=$?
check "spec-check's own helper call, spec-audit stubbed: a failed ls-tree is exit 2 config-invalid, never absent" eq "$RC" 2
check "…naming config-invalid" has "config-invalid"
unset RUNREPO
lot 20 'docs/x.md' ''
OUT=$(cd "$REPO/src" && PATH="$BIN:$PATH" FIX=$FIX "$CHECK" 20 2>&1); RC=$?
check "present config, run from a subdirectory: a denied path is still refused (never read as absent)" eq "$RC" 1
check "…by the write boundary" has "boundary-refuses"
lot 20 'src/a.py' ''
printf 'write_paths: ["docs/**"]\ndeny_paths: []\nepic:\n  integrator_paths: []\n' > "$REPO/.maestro.yml"; run 20
check "an uncommitted .maestro.yml edit does not change the verdict" eq "$RC" 0
lot 20 'docs/x.md' ''; run 20
check "…and a path only the edit grants is still refused" eq "$RC" 1
git -C "$REPO" checkout -q -- .maestro.yml
lot 20 'src/a.py' ''; run 20
check "a lot within write_paths still passes" eq "$RC" 0
lot 20 'src/AGENTS.md' ''; run 20
check "a lot owning a deny-core file inside write_paths is refused" eq "$RC" 1
check "…naming the deny core" has "deny core"

echo "spec-check: a boundary that fails is the environment, not a refusal"
reset; lot 20 'src/a.py' ''; SCRIPT=$STUB/.github/scripts/spec-check
stub 'exit 0'
printf '#!/usr/bin/env bash\necho "boundary: PyYAML is required" >&2; exit 2\n' > "$STUB/.github/agent-write-boundary"; chmod +x "$STUB/.github/agent-write-boundary"
run 20
check "a boundary exiting 2 makes spec-check exit 2, not 1" eq "$RC" 2
check "…saying it is not a refusal" has "not a refusal"
printf '#!/usr/bin/env bash\necho "boundary: refused" >&2; exit 1\n' > "$STUB/.github/agent-write-boundary"
run 20
check "a boundary exiting 1 is a refusal" eq "$RC" 1
check "…under that lot's number" has "#20: boundary-refuses: the write boundary refuses"
cp "$HERE/../agent-write-boundary" "$STUB/.github/"
unset SCRIPT

echo "spec-check: only an epic's open lots are audited"
reset; lot 11 'src/a.py' '- exists: `gone_symbol` in `src/a.py`'; lot 12 'src/b.py' ''; epic 10 yes; echo CLOSED > "$FIX/11.state"; run 10
check "a closed lot with a stale exists seam is not audited" eq "$RC" 0
check "…and no seam refusal is printed" lacks "seam-symbol-missing"
echo OPEN > "$FIX/11.state"; run 10
check "the same stale seam on an open lot is still refused" eq "$RC" 1
check "…under that lot" has "^spec-check: #11: seam-symbol-missing"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; echo CLOSED > "$FIX/11.state"
printf '[{"number":12,"repository_url":"https://api.github.com/repos/acme/widgets"}]' > "$FIX/10.subs"; run 10
check "a closed task that is not a sub-issue is still refused" has "^spec-check: #10: task-not-sub-issue: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; echo CLOSED > "$FIX/11.state"; echo CLOSED > "$FIX/12.state"; run 10
check "an epic whose lots are all closed is refused" eq "$RC" 1
check "…against the epic's number" has "^spec-check: #10: epic-no-open-lots: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; echo CLOSED > "$FIX/11.state"; run 10
check "an epic with one closed and one open lot is not refused" eq "$RC" 0

echo "spec-check: every refusal carries a stable code"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 no; run 10
check "a line reads spec-check: #<n>: <code>: <message>" has "^spec-check: #10: epic-no-completeness: "
epic 10 yes; lot 12 'src/a.py' ''; run 10
check "spec-audit's refusal keeps its code, under the lot's number" has "^spec-check: #1[12]: owns-overlap: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes $'- [ ] #11 first, depends on #12\n- [ ] #12 second'; run 10
check "a task line naming another issue is task-line-refs" has "^spec-check: #10: task-line-refs: "
reset; lot 11 'src/a.py' ''; lot 12 'docs/x.md' ''; epic 10 yes; run 10
check "a boundary refusal is boundary-refuses" has "^spec-check: #12: boundary-refuses: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '[{"number":11,"repository_url":"https://api.github.com/repos/acme/widgets"}]' > "$FIX/10.subs"; run 10
check "a task that is not a sub-issue is task-not-sub-issue" has "^spec-check: #10: task-not-sub-issue: "
touch "$FIX/fail"; run 10
check "a failing gh is exit 2 with the environment code gh-failed" has "^spec-check: gh-failed: "
rm -f "$FIX/fail"
run abc
check "a usage fault is exit 2 with the code usage" has "^spec-check: usage: "

echo "spec-check: Maestro's maxChildren"
reset; epic 10 yes "$(for i in $(seq 11 60); do printf -- '- [ ] #%d lot\n' "$i"; done)"
for i in $(seq 11 60); do { recap; printf '\n## Brief\n\n### Owns\n- src/n%d.py\n\n### Creates\n- src/n%d.py\n' "$i" "$i"; } > "$FIX/$i.md"; done
run 10
check "an epic naming exactly 50 lots is allowed" eq "$RC" 0
check "…reporting all fifty" has "50 lot(s)"
epic 10 yes "$(for i in $(seq 11 61); do printf -- '- [ ] #%d lot\n' "$i"; done)"
{ recap; printf '\n## Brief\n\n### Owns\n- src/n61.py\n\n### Creates\n- src/n61.py\n'; } > "$FIX/61.md"
run 10
check "an epic naming 51 is refused" eq "$RC" 1
check "…as max-children" has "^spec-check: #10: max-children: "

echo "spec-check: warnings never change the exit code"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; run 10
check "a clean epic still passes with entry-point warnings on its lots" eq "$RC" 0
check "…relayed as spec-check: #<n>: warning <code>: <message>" has "^spec-check: #11: warning entry-points-absent: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '[{"number":40,"body":"### Owns\\n- src/a.py\\n"},{"number":11,"body":"### Owns\\n- src/a.py\\n"}]' > "$FIX/open-lots.json"; run 10
check "a lot overlapping another open lot issue is a warning, exit 0" eq "$RC" 0
check "…naming both" has "^spec-check: #11: warning open-lot-overlap: .*#40"
check "…and the epic's own lots are not another epic's" lacks "overlap: .*#11"
check "…saying the resync owns the resolution" has "open-lot-overlap: .*resync owns the resolution"
check "…and never to order the two with a Blocked by" has "open-lot-overlap: .*never add a .### Blocked by. for it"
check "…no longer advising to list the owner under Blocked by" lacks "list the owner under"
printf '[{"number":40,"body":"### Owns\\n- src/zzz.py\\n"}]' > "$FIX/open-lots.json"; run 10
check "an open lot owning something else raises no overlap warning" lacks "open-lot-overlap"
python3 -c 'import json; print(json.dumps([{"number": 1000 + i, "body": "### Owns\n- zz/%d.py\n" % i} for i in range(1000)]))' > "$FIX/open-lots.json"; run 10
check "exactly 1000 open lots warns the list may be truncated" has "warning open-lots-truncated: "
check "…and still passes" eq "$RC" 0
rm -f "$FIX/open-lots.json"; touch "$FIX/list.fail"; run 10
check "an unreadable open-lot list is a warning, not an error" has "warning open-lots-unread: "
check "…and does not change the verdict" eq "$RC" 0
rm -f "$FIX/list.fail"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''
printf '\n### Blocked by\n- the owner decides the rate\n' >> "$FIX/12.md"
epic 10 yes $'- [ ] #11 first\n- [ ] #12 second — human'; run 10
check "a human lot whose Blocked by is free text warns" has "^spec-check: #12: warning blocker-free-text: "
check "…and the epic still passes" eq "$RC" 0
check "…saying the question belongs in a Questions section" has "blocker-free-text: .*## Questions"
check "…never advising to name a decision issue under Blocked by" lacks "file a decision issue and name its"
lot 12 'src/b.py' ''; printf '\n### Blocked by\n- #11\n' >> "$FIX/12.md"; run 10
check "a human lot with a real #N blocker has no such warning" lacks "blocker-free-text"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''
printf '\n### Blocked by\n- the owner decides the rate\n' >> "$FIX/12.md"
epic 10 yes $'- [ ] #11 first\n- [ ] #12 second — agent-ready'; run 10
check "free text on a lot not marked human or blocked is not warned" lacks "blocker-free-text"

echo "spec-check: an open Questions section"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''
printf '\n## Questions\n1. Which rate applies? — the owner\n' >> "$FIX/12.md"; epic 10 yes; run 10
check "a lot with an open Questions section warns" has "^spec-check: #12: warning questions-open: "
check "…and the epic still passes: it is /specify's gate, not Maestro's" eq "$RC" 0
lot 12 'src/b.py' ''; printf '\n## Questions\n\n## How to test\n1. a → b\n' >> "$FIX/12.md"; run 10
check "an empty Questions section is not open (must remain allowed)" lacks "questions-open"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '\n## Questions\n1. Which rate applies? — the owner\n' >> "$FIX/10.md"; run 10
check "an epic body with an open Questions section warns, under the epic's own number" has "^spec-check: #10: warning questions-open: "
epic 10 yes; run 10
check "…and the same epic without it does not (must remain allowed)" lacks "questions-open"
reset; lot 20 'src/a.py' ''; printf '\n## Questions\n- Which rate? — the owner\n' >> "$FIX/20.md"; run 20
check "a standalone issue with an open Questions section warns too" has "^spec-check: #20: warning questions-open: "

echo "spec-check: a label order written as prose"
hold() { reset; lot 20 'src/a.py' ''; printf '\n%s\n' "$1" >> "$FIX/20.md"; }  # <a line of prose for #20>
hold 'Sequencing (label order, not an edge): Joyd labels this unit only after #2259 merges'; run 20
check "a label order after an issue outside Blocked by warns" has "^spec-check: #20: warning label-hold-prose: "
check "…and the audit still passes: a warning never changes the exit code" eq "$RC" 0
check "…saying to make it a real seam or let the human decide at step 10" has "label-hold-prose: .*needs: seam.*step 10"
hold 'Sequencing (label order, not an edge): Joyd labels this unit only after #2259 merges'
printf '\n### Blocked by\n- #2259\n' >> "$FIX/20.md"; echo CLOSED > "$FIX/2259.md"; echo CLOSED > "$FIX/2259.state"; run 20
check "the same sentence with the issue under Blocked by is silent (must remain allowed)" lacks "label-hold-prose"
hold 'Label: `standalone`'; run 20
check "a Label line with no cited issue is silent (must remain allowed)" lacks "label-hold-prose"
hold 'Joyd se labellise après #2259, qui pose la couture.'; run 20
check "a French label order warns" has "^spec-check: #20: warning label-hold-prose: "
hold "#2289 et #2300 ne sont labellisés qu'après."; run 20
check "a French label order that cites the issues first warns, with the neutral message" has "^spec-check: #20: warning label-hold-prose: a sentence orders a label around #2289, .*whichever issue the sentence says waits"
hold 'These are label holds, not edges (decision 3 of #2251).'; run 20
check "a line naming a label hold and an issue warns" has "^spec-check: #20: warning label-hold-prose: "
hold 'The label is documented in #2259; the unit builds after review.'; run 20
check "a line citing an issue near the word label, with no order, is silent (must remain allowed)" lacks "label-hold-prose"
hold '#30 is labelled only after #20 merges.'; run 20
check "a sentence citing the body's own number as the blocker never names that number" lacks "label-hold-prose: .*#20,"
check "…and still warns, naming the other issue it orders a label around" has "^spec-check: #20: warning label-hold-prose: a sentence orders a label around #30,"
hold '#30 is labelled only after this unit merges.'; run 20
check "a reverse-direction sentence warns with the neutral message" has "^spec-check: #20: warning label-hold-prose: a sentence orders a label around #30, .*whichever issue the sentence says waits"
hold 'This unit is labelled after the epic merges, unlike #31.'; run 20
check "a citation outside the ordering still warns with the neutral message, not a forward one" has "label-hold-prose: a sentence orders a label around #31,"
hold 'Il se labellise seulement après #20 et #2259.'; run 20
check "a French line citing the body's own number and another warns on the other only" has "around #2259,"
hold '- After #2226, which owns `demo-sites.txt` (a label hold, decision 3).'; run 20
check "a label hold line with a file name's dot still warns" has "^spec-check: #20: warning label-hold-prose: a sentence orders a label around #2226,"
hold '#2223 has merged, so `a.tsx` has no open owner and there is no label hold.'; run 20
check "a negated label hold is silent (must remain allowed)" lacks "label-hold-prose"
hold 'Il se labellise après #20. Puis label après #2259.'; run 20
check "a second hold on a line is not lost behind a self-citation" has "label-hold-prose: a sentence orders a label around #2259,"
hold 'Label after #12 merges. Label after #2259 merges.'; printf '\n### Blocked by\n- #12\n' >> "$FIX/20.md"; echo CLOSED > "$FIX/12.md"; echo CLOSED > "$FIX/12.state"; run 20
check "a second hold on a line is not lost behind a declared blocker" has "label-hold-prose: a sentence orders a label around #2259,"
hold 'Label after #12 merges. Label after #12 again.'; printf '\n### Blocked by\n- #12\n' >> "$FIX/20.md"; run 20
check "every hold on a line citing only declared blockers stays silent (must remain allowed)" lacks "label-hold-prose"
hold '#2259 is not a label hold.'; run 20
check "a hold negated by 'not a' is silent (must remain allowed)" lacks "label-hold-prose"
hold 'There is no label hold on #2259.'; run 20
check "a hold negated by 'no' is silent (must remain allowed)" lacks "label-hold-prose"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes $'- [ ] #11 Show the field label after the save\n- [ ] #12 second'; run 10
check "an epic task line that says label after is not a hold (must remain allowed)" lacks "label-hold-prose"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '\nJoyd labels this lot only after #2259 merges\n' >> "$FIX/12.md"; run 10
check "an epic's lot with a label order warns under the lot's own number" has "^spec-check: #12: warning label-hold-prose: "

echo "spec-check: the expected minimum reviewer tier line"
tier() { printf '\nExpected minimum reviewer tier: %s\n' "$2" >> "$FIX/$1.md"; }  # <n> <rest of the line>
reset; lot 20 'src/a.py' ''; tier 20 'Sonnet — copy only'; run 20
check "a standalone issue with a Sonnet line in the grammar passes (must remain allowed)" eq "$RC" 0
lot 20 'src/a.py' ''; tier 20 'sonnet - copy only'; run 20
check "a standalone issue whose line breaks the grammar is refused" has "^spec-check: #20: tier-malformed: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; tier 12 'Opus — a parser'; tier 12 'Opus — again'; epic 10 yes; run 10
check "a lot carrying two lines is refused" has "^spec-check: #12: tier-malformed: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; tier 10 'Sonnet — small lots'; run 10
check "an epic whose line is not Opus is refused" has "^spec-check: #10: tier-malformed: .*Opus"
epic 10 yes; tier 10 'Opus — the assembled diff'; tier 11 'Sonnet — mechanical'; run 10
check "an epic on Opus with a Sonnet lot passes (must remain allowed)" eq "$RC" 0

echo "spec-check: the expected size line and the delivery limits"
szl() { printf '\nExpected size: %s\n' "$2" >> "$FIX/$1.md"; }  # <n> <rest of the line>
reset; lot 20 'src/a.py' ''; run 20
check "an already-filed change issue with no size line is not size-missing (the session audit owns it)" lacks "size-missing"
check "…and still passes (must remain allowed)" eq "$RC" 0
reset; lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~300 production lines'; run 20
check "a sound size line passes with no size warning (must remain allowed)" lacks "warning \(unit\|step\|delivery\)"
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes'; run 20
check "a malformed size line is size-malformed" has "^spec-check: #20: size-malformed: "
check "…and refused" eq "$RC" 1
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~300 production lines'; szl 20 '~60 implement minutes, ~300 production lines'; run 20
check "two size lines are size-malformed" has "^spec-check: #20: size-malformed: "
for bad in 'big' 'TBD' '~<N> implement minutes, ~<M> production lines'; do
    lot 20 'src/a.py' ''; szl 20 "$bad"; run 20
    check "'Expected size: $bad' is a malformed claim, refused" has "^spec-check: #20: size-malformed: "
done
lot 20 'src/a.py' ''; printf '\n8. `Expected size: ~N implement minutes, ~M production lines` in every body: adopt\n' >> "$FIX/20.md"; run 20
check "a list item quoting the template in a code span is prose, not malformed (must remain allowed)" lacks "size-malformed"
lot 20 'src/a.py' ''; printf '\n```\nExpected size: big\n```\n' >> "$FIX/20.md"; run 20
check "an Expected size line inside a fenced block is ignored, not malformed (must remain allowed)" lacks "size-malformed"
lot 20 'src/a.py' ''; szl 20 '~20 implement minutes, ~120 production lines'; run 20
check "20 minutes is a unit-below-floor warning" has "^spec-check: #20: warning unit-below-floor: "
check "…which never refuses" eq "$RC" 0
lot 20 'src/a.py' ''; szl 20 '~15 implement minutes, ~100 production lines'; printf '\n## Reproduction\n\nrun x\n' >> "$FIX/20.md"; run 20
check "a 15-minute issue carrying a Reproduction has no floor warning (must remain allowed)" lacks "unit-below-floor"
lot 20 'src/a.py' ''; szl 20 '~15 implement minutes, ~100 production lines'; sed -i.bak 's/^### Creates$/### Creates\n- src\/new.py/' "$FIX/20.md"; run 20
check "a 15-minute seam (it creates files) has no floor warning (must remain allowed)" lacks "unit-below-floor"
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~1200 production lines'; run 20
check "1200 production lines is a unit-above-ceiling warning (default 1000)" has "^spec-check: #20: warning unit-above-ceiling: "
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~800 production lines'; run 20
check "800 production lines raises nothing against the default (must remain allowed)" lacks "unit-above-ceiling"
lot 20 'src/a.py' ''; szl 20 '~100 implement minutes, ~300 production lines'; run 20
check "a 100-minute unit is a step-above-ceiling warning" has "^spec-check: #20: warning step-above-ceiling: "
lot 20 '.github/x.py' ''; szl 20 '~60 implement minutes, ~500 production lines'; run 20
check "500 lines owning a risk path is a unit-above-ceiling warning (default 400)" has "warning unit-above-ceiling: .*risk"
lot 20 '.github/x.py' ''; szl 20 '~60 implement minutes, ~380 production lines'; run 20
check "380 lines owning a risk path stays under the risk ceiling (must remain allowed)" lacks "unit-above-ceiling"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; szl 10 '~60 implement minutes, ~1500 production lines'; run 10
check "an epic's size line is the unit total: 1500 lines flags the epic" has "^spec-check: #10: warning unit-above-ceiling: "
epic 10 yes; szl 10 '~200 implement minutes, ~900 production lines'; szl 12 '~100 implement minutes, ~300 production lines'; run 10
check "an epic's total minutes are no step (must remain allowed)" lacks "#10: warning step-above-ceiling"
check "…while a lot of it over the step ceiling is flagged" has "^spec-check: #12: warning step-above-ceiling: "
epic 10 yes; szl 11 '~50 implement minutes'; run 10
check "a lot's malformed size line is size-malformed under the lot's number" has "^spec-check: #11: size-malformed: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; szl 10 '~15 implement minutes, ~100 production lines'; run 10
check "a small epic none of whose lots creates a file warns under the floor" has "^spec-check: #10: warning unit-below-floor: "
sed -i.bak 's/^### Creates$/### Creates\n- src\/new.py/' "$FIX/11.md"; run 10
check "…while one whose lot creates a file is exempt: spec-check reads a seam off the lots' own Creates, a proxy the session audit replaces with its edges (must remain allowed)" lacks "#10: warning unit-below-floor"
# A copy of the repo whose HEAD carries a project.json.
PROJ=$TMP/proj
projrun() {  # <project.json text> <issue>
    rm -rf "$PROJ"; cp -R "$REPO" "$PROJ"; mkdir -p "$PROJ/.skeleton"; printf '%s\n' "$1" > "$PROJ/.skeleton/project.json"
    git -C "$PROJ" add -A
    git -C "$PROJ" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m project
    RUNREPO=$PROJ run "$2"; RUNREPO=
}
reset; lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~800 production lines'
projrun '{"version": 3, "delivery": {"max_production_lines": 700}}' 20
check "a project setting 700 lines flags an 800-line unit" has "^spec-check: #20: warning unit-above-ceiling: "
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~650 production lines'
projrun '{"version": 3, "delivery": {"max_production_lines": 700}}' 20
check "…and passes a 650-line unit (must remain allowed)" lacks "unit-above-ceiling"
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~800 production lines'
projrun '{"version": 3, "delivery": {"max_production_lines": 5}}' 20
check "an invalid delivery block is one warning naming it" eq "$(grep -c 'warning delivery-limits-invalid' <<<"$OUT" | tr -d ' ')" 1
check "…with the defaults used, and no refusal" eq "$RC" 0
check "…naming the file at the commit and the rule, not a temp path, uncut" has "warning delivery-limits-invalid: .skeleton/project.json at [A-Za-z0-9]*: delivery.max_production_lines: 5 is outside 50..2000; the default"
check "…and no temp directory leaks into it" lacks "/var/folders\|/tmp/"
projrun '{"version": 3}' 20
check "a project without a delivery block uses the defaults (must remain allowed)" lacks "warning \(unit\|step\|delivery\)"
# A project whose .github/agent-migrations lists db/migrate/: a unit owning one is a risk unit.
MIGPROJ=$TMP/migproj
rm -rf "$MIGPROJ"; cp -R "$REPO" "$MIGPROJ"; printf 'db/migrate/ width=3 suffix=.sql\n' > "$MIGPROJ/.github/agent-migrations"
git -C "$MIGPROJ" add -A; git -C "$MIGPROJ" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m mig
lot 20 'db/migrate/001_a.sql' ''; szl 20 '~60 implement minutes, ~500 production lines'; RUNREPO=$MIGPROJ run 20
check "a unit owning a configured migration directory is a risk unit: 500 lines flags" has "warning unit-above-ceiling: .*risk"
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes, ~500 production lines'; RUNREPO=$MIGPROJ run 20
check "…while 500 lines outside any risk path stays allowed (must remain allowed)" lacks "unit-above-ceiling"

echo "spec-check: --ref reads the commit named, not HEAD"
reset; lot 20 'src/a.py' ''
FIRST=$(git -C "$REPO" rev-parse HEAD)
printf 'write_paths: ["docs/**"]\ndeny_paths: []\nepic:\n  integrator_paths: []\n' > "$REPO/.maestro.yml"
git -C "$REPO" add .maestro.yml
git -C "$REPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m narrow
run 20
check "at HEAD the narrower write_paths refuses the lot" eq "$RC" 1
run --ref "$FIRST" 20
check "--ref names the commit whose .maestro.yml the boundary reads" eq "$RC" 0
run --ref nosuchref 20
check "a --ref that is no commit is exit 2" eq "$RC" 2
check "…with the code ref-invalid" has "^spec-check: ref-invalid: "
run --ref "$FIRST"
check "--ref with no issue number is a usage error" eq "$RC" 2
git -C "$REPO" reset -q --hard "$FIRST"

echo "spec-check: single issue"
reset; lot 20 'src/missing.py' ''; run 20
check "a missing owned path is refused" eq "$RC" 1
lot 20 'src/a.py' ''; run 20
check "the same issue fixed passes" eq "$RC" 0
check "…as one lot" has "#20: no refusal (1 lot(s))"

echo "spec-check: a foreign Tasks reference, where Maestro is laxer"
# Maestro ignores an `owner/repo#n` task (its schema rule 12); a task it silently drops is a lot
# that is never built, so this audit refuses it (maestro-fixtures.test.sh classifies it `stricter`).
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes $'- [ ] #11 first\n- [ ] #12 second\n- [ ] owner/repo#7 elsewhere'; run 10
check "a Tasks line naming owner/repo#7 is refused" eq "$RC" 1
check "…as tasks-unreadable" has "tasks-unreadable"

echo "spec-check: the recap policy at the audited commit"
polproj() {  # <project.json text or ->: commits it (or removes it) in a copy of the repo, which becomes $PROJ
    rm -rf "$PROJ"; cp -R "$REPO" "$PROJ"; mkdir -p "$PROJ/.skeleton"
    if [ "$1" = - ]; then rm -f "$PROJ/.skeleton/project.json"; else printf '%s\n' "$1" > "$PROJ/.skeleton/project.json"; fi
    git -C "$PROJ" add -A
    git -C "$PROJ" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q --allow-empty -m policy
}
RECAP_OFF='{"version": 3, "overrides": {"recap": "off"}}'; RECAP_FR='{"version": 3, "overrides": {"recap": "fr"}}'
reset; lot 20 'src/a.py' ''; sed -i.bak '1,5d' "$FIX/20.md"; rm -f "$FIX/20.md.bak"
polproj "$RECAP_OFF"; RUNREPO=$PROJ run 20; RUNREPO=
check "a lot with no recap draws no recap refusal when the commit's policy is off" lacks "recap-missing"
check "...and exits 0" eq "$RC" 0
polproj "$RECAP_FR"; RUNREPO=$PROJ run 20; RUNREPO=
check "the same lot is recap-missing when the policy is fr (must remain refused)" has "^spec-check: #20: recap-missing: "
polproj -; RUNREPO=$PROJ run 20; RUNREPO=
check "...and when the commit holds no project.json, with no warning (must remain refused)" has "^spec-check: #20: recap-missing: "
check "...no recap-policy warning there" lacks "recap-policy-invalid"
polproj "$RECAP_OFF"; OFFSHA=$(git -C "$PROJ" rev-parse HEAD)
printf '%s\n' "$RECAP_FR" > "$PROJ/.skeleton/project.json"; git -C "$PROJ" add -A
git -C "$PROJ" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m fr
RUNREPO=$PROJ run --ref "$OFFSHA" 20; RUNREPO=
check "off at the audited commit and fr at HEAD: no recap refusal" lacks "recap-missing"
polproj "$RECAP_FR"; FRSHA=$(git -C "$PROJ" rev-parse HEAD)
printf '%s\n' "$RECAP_OFF" > "$PROJ/.skeleton/project.json"; git -C "$PROJ" add -A
git -C "$PROJ" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m off
RUNREPO=$PROJ run --ref "$FRSHA" 20; RUNREPO=
check "fr at the audited commit and off at HEAD: recap-missing (the reverse case)" has "^spec-check: #20: recap-missing: "
polproj '{"version": 3, "overrides": {"recap": "en"}}'; BADSHA=$(git -C "$PROJ" rev-parse --short=12 HEAD); RUNREPO=$PROJ run 20; RUNREPO=
check "an invalid recap value is exactly one recap-policy-invalid warning" eq "$(grep -c 'warning recap-policy-invalid' <<<"$OUT" | tr -d ' ')" 1
check "...naming the file at the commit and overrides.recap" has "warning recap-policy-invalid: .skeleton/project.json at $BADSHA: overrides.recap"
check "...with the recap still refused" has "^spec-check: #20: recap-missing: "

echo "spec-check: the plain French recap"
reset; lot 20 'src/a.py' ''; sed -i.bak '1,5d' "$FIX/20.md"; rm -f "$FIX/20.md.bak"; run 20
check "a lot body with no recap is refused" eq "$RC" 1
check "…as recap-missing under its number" has "^spec-check: #20: recap-missing: "
lot 20 'src/a.py' ''; sed -i.bak 's/^- \*\*Pourquoi\*\* :/- **Pourquoi**:/' "$FIX/20.md"; rm -f "$FIX/20.md.bak"; run 20
check "a recap with no space before a colon is refused" eq "$RC" 1
check "…as recap-malformed" has "^spec-check: #20: recap-malformed: "
lot 20 'src/a.py' ''; sed -i.bak 's/^- \*\*À savoir\*\* : rien$/- **À savoir** : voir `x`/' "$FIX/20.md"; rm -f "$FIX/20.md.bak"; run 20
check "a recap holding a backtick is refused" has "^spec-check: #20: recap-malformed: .*backtick"
lot 20 'src/a.py' ''; sed -i.bak '/^- \*\*Pourquoi\*\*/d' "$FIX/20.md"; rm -f "$FIX/20.md.bak"; run 20
check "a recap missing a label is refused" has "^spec-check: #20: recap-malformed: .*labels"
lot 20 'src/a.py' ''; run 20
check "the same lot with its recap whole passes" eq "$RC" 0
printf '## 🇬🇧 English\n\n### Owns\n- src/a.py\n\n## 🇫🇷 Français\n\nLe lot.\n' > "$FIX/20.md"; run 20
check "an old-format body is refused" eq "$RC" 1
check "…as recap-missing" has "^spec-check: #20: recap-missing: "
lot 20 'src/a.py' ''; printf '\n```\n## 🇫🇷 Français\n```\n' >> "$FIX/20.md"; run 20
check "a recap'd body quoting the old heading in a code fence passes" eq "$RC" 0
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '## 🇬🇧 English\n\n### Owns\n- src/b.py\n\n## 🇫🇷 Français\n\nLe lot.\n' > "$FIX/12.md"; run 10
check "an epic with an open old-format lot is refused" eq "$RC" 1
check "…as recap-missing naming the lot" has "^spec-check: #12: recap-missing: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '## 🇬🇧 English\n\n### Owns\n- src/b.py\n\n## 🇫🇷 Français\n\nLe lot.\n' > "$FIX/12.md"; echo CLOSED > "$FIX/12.state"; run 10
check "…while a closed old-format lot is not read" eq "$RC" 0
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
sed -i.bak '/^  - #12 /d' "$FIX/10.md"; rm -f "$FIX/10.md.bak"; run 10
check "an epic whose Lots line omits a lot its Tasks name is refused" eq "$RC" 1
check "…as recap-malformed on the epic, naming the lot" has "^spec-check: #10: recap-malformed: .*#12"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; echo CLOSED > "$FIX/11.state"
sed -i.bak '/^  - #11 /d' "$FIX/10.md"; rm -f "$FIX/10.md.bak"; run 10
check "…a closed lot included: the recap lists every lot" has "^spec-check: #10: recap-malformed: .*#11"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; sed -i.bak '1,5d' "$FIX/12.md"; rm -f "$FIX/12.md.bak"; run 10
check "an epic's open lot with no recap is refused under the lot's number" has "^spec-check: #12: recap-missing: "
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; sed -i.bak '/^- \*\*Lots\*\* :$/d' "$FIX/10.md"; rm -f "$FIX/10.md.bak"; run 10
check "an epic recap without its Lots bullet is refused" has "^spec-check: #10: recap-malformed: "

echo "spec-check: errors"
run
check "no argument is a usage error" eq "$RC" 2
run abc
check "a non-numeric argument is a usage error" eq "$RC" 2
touch "$FIX/fail"; run 20
check "a failing gh is an error, not a refusal" eq "$RC" 2

echo "spec-check: the project's checker (.skeleton/project-spec-check)"
REC=$TMP/rec; CK=.skeleton/project-spec-check
gc() { git -C "$RUNREPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
newrc() { RUNREPO=$TMP/rc; rm -rf "${RUNREPO:?}" "${REC:?}"; cp -R "$REPO" "$RUNREPO"; mkdir -p "$REC"; }
# <mode: x|plain|link> <body of the sh script>; commits it
setchecker() {
    mkdir -p "$RUNREPO/.skeleton"; rm -f "${RUNREPO:?}/${CK:?}"
    case $1 in
      link) ln -s /bin/true "$RUNREPO/$CK" ;;
      *) printf '#!/bin/sh\n%s\n' "$2" > "$RUNREPO/$CK"
         if [ "$1" = x ]; then chmod 755 "$RUNREPO/$CK"; else chmod 644 "$RUNREPO/$CK"; fi ;;
    esac
    gc add -f "$CK"
    [ "$1" = x ] && gc update-index --chmod=+x "$CK"
    [ "$1" = plain ] && gc update-index --chmod=-x "$CK"
    gc commit -q -m "checker $1"
}
# a checker that records what it was given, per issue number, under $REC
RECORD="cat > '$REC/stdin.'\$2; printf '%s\n' \"\$@\" > '$REC/argv.'\$2; env > '$REC/env.'\$2; pwd > '$REC/pwd.'\$2; ls -A . > '$REC/ls.'\$2; [ -x ./$CK ] && echo present > '$REC/self.'\$2"
rv() { RC=0; OUT=$(cd "$RUNREPO" && PATH="$BIN:$PATH" FIX=$FIX GH_TOKEN=hunter2secret "$@" 2>&1) || RC=$?; }
runck() { rv "$CHECK" "$@"; }
# Whether pid $1 is still running: a counted poll (no sleep), where a zombie awaiting its reaper is gone.
ALIVE_POLLS=500
alive() {
    local n
    for ((n = 0; n < ALIVE_POLLS; n++)); do
        kill -0 "$1" 2>/dev/null || return 1
        case $(ps -o stat= -p "$1" 2>/dev/null) in Z*|"") return 1 ;; esac
    done
    return 0
}
rcheck() { python3 -I -c "$1" "$OUT"; }
nonexist() { ! "$@"; }

newrc; reset; lot 20 'src/a.py' ''
runck 20
check "no checker committed: nothing changes" eq "$RC" 0
newrc; setchecker x "$RECORD"; printf 'x\n' > "$RUNREPO/untracked.txt"
runck 20
check "a passing checker leaves the verdict at exit 0" eq "$RC" 0
check "it is called with --issue <n> --ref <sha>, and no --epic for a single issue" \
    eq "$(tr '\n' ' ' < "$REC/argv.20")" "--issue 20 --ref $(git -C "$RUNREPO" rev-parse HEAD) "
check "it reads the body on stdin, byte for byte" cmp -s "$FIX/20.md" "$REC/stdin.20"
check "it runs from an extraction of the ref, not the checkout" test "$(cat "$REC/pwd.20")" != "$RUNREPO" -a -f "$REC/self.20"
check "…which holds tracked files only" eq "$(grep -c untracked "$REC/ls.20")" 0
check "its environment carries no credential" eq "$(grep -c hunter2secret "$REC/env.20")" 0
check "…and no variable beyond PATH, LANG, HOME, TMPDIR and the shell's own" \
    eq "$(cut -d= -f1 "$REC/env.20" | grep -Evx 'PATH|LANG|HOME|TMPDIR|PWD|SHLVL|_|OLDPWD' | wc -l | tr -d ' ')" 0
check "HOME and TMPDIR are a private directory, not the caller's" test "$(grep '^HOME=' "$REC/env.20")" != "HOME=$HOME"

echo "spec-check: the checker is read at the ref"
newrc; setchecker x 'exit 0'
printf '#!/bin/sh\necho "no" >&2; exit 1\n' > "$RUNREPO/$CK"
runck 20
check "a working-tree edit of the checker does not change the verdict" eq "$RC" 0
newrc; WITHOUT=$(git -C "$RUNREPO" rev-parse HEAD); setchecker x 'echo "stop" >&2; exit 1'
runck 20
check "a checker committed at HEAD refuses" eq "$RC" 1
mkdir -p "$RUNREPO/src"
RC=0; OUT=$(cd "$RUNREPO/src" && PATH="$BIN:$PATH" FIX=$FIX GH_TOKEN=hunter2secret "$CHECK" 20 2>&1) || RC=$?
check "…and still refuses when spec-check runs from a subdirectory" eq "$RC" 1
newrc; setchecker x 'exit 0'
RC=0; OUT=$(cd "$RUNREPO/src" && PATH="$BIN:$PATH" FIX=$FIX GH_TOKEN=hunter2secret "$CHECK" 20 2>&1) || RC=$?
check "a passing checker run from a subdirectory passes (must remain allowed)" eq "$RC" 0
newrc; WITHOUT=$(git -C "$RUNREPO" rev-parse HEAD); setchecker x 'echo "stop" >&2; exit 1'
runck --ref "$WITHOUT" 20
check "absent at --ref but present locally: no check" eq "$RC" 0
WITHREF=$(git -C "$RUNREPO" rev-parse HEAD)
gc rm -q "$CK"; gc commit -q -m drop
mkdir -p "$RUNREPO/.skeleton"; printf '#!/bin/sh\nexit 1\n' > "$RUNREPO/$CK"; chmod 755 "$RUNREPO/$CK"
runck 20
check "absent at HEAD but present untracked: no check" eq "$RC" 0
runck --ref "$WITHREF" 20
check "present at --ref but absent at HEAD: the check runs" eq "$RC" 1

echo "spec-check: the tree is the ref's, whatever its archive attributes, and fresh per lot"
newrc; reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
setchecker x "$RECORD; [ -e state.txt ] && echo leaked > '$REC/leak.'\$2; echo x > state.txt; exit 0"
printf '/.skeleton export-ignore\n' > "$RUNREPO/.gitattributes"; gc add .gitattributes; gc commit -q -m attrs
runck 10
check "an export-ignore on the checker's directory does not hide it" eq "$RC" 0
check "…the checker ran for both lots" test -f "$REC/argv.11" -a -f "$REC/argv.12"
check "a file one lot writes in its tree is absent from the next lot's" test ! -e "$REC/leak.11" -a ! -e "$REC/leak.12"
newrc; reset; lot 20 'src/a.py' ''
setchecker x "$RECORD; [ -L ./link ] && echo symlink > '$REC/link.'\$2; exit 0"
ln -s /etc/hostname "$RUNREPO/link"; gc add link; gc commit -q -m link
runck 20
check "a tracked symlink pointing outside stays a symlink" test -f "$REC/link.20"
git -C "$RUNREPO" config core.symlinks false
rm -f "$REC/link.20"; runck 20
check "…even when the caller's repository has core.symlinks=false" test -f "$REC/link.20"
newrc; reset; lot 20 'src/a.py' ''
setchecker x "cat src/a.py > '$REC/bytes.'\$2; exit 0"
printf '* text eol=crlf\n' > "$RUNREPO/.gitattributes"
runck 20
check "a caller's uncommitted .gitattributes does not rewrite the ref's bytes" cmp -s "$REPO/src/a.py" "$REC/bytes.20"
rm -f "$RUNREPO/.gitattributes"; rm -f "$REC/bytes.20"; runck 20
check "…and without it the bytes are the same" cmp -s "$REPO/src/a.py" "$REC/bytes.20"
newrc; reset; lot 20 'src/a.py' ''
setchecker x "cat data.txt > '$REC/data.'\$2; [ -x ./run.sh ] && echo x > '$REC/exec.'\$2; exit 0"
printf 'data.txt filter=x\n' > "$RUNREPO/.gitattributes"; printf 'raw\n' > "$RUNREPO/data.txt"
printf '#!/bin/sh\n' > "$RUNREPO/run.sh"; chmod 755 "$RUNREPO/run.sh"
gc add .gitattributes data.txt run.sh; gc commit -q -m filter
git -C "$RUNREPO" config filter.x.smudge "touch '$REC/smudged'; cat"
git -C "$RUNREPO" config core.eol crlf
printf '* text eol=crlf\n' > "$RUNREPO/.git/info/attributes"
runck 20
check "a smudge filter named by the ref's attributes is never run" test ! -e "$REC/smudged"
check "a caller's info/attributes and core.eol leave the committed bytes alone" cmp -s "$RUNREPO/data.txt" "$REC/data.20"
check "…and the executable bit survives" test -f "$REC/exec.20"
rm -f "$RUNREPO/.git/info/attributes"

echo "spec-check: exit codes and messages"
newrc; setchecker x 'printf "\033[31mred\033[0m \033]0;t\007 a\342\200\256b \001c\n" >&2; exit 1'
runck 20
check "exit 1 is a refusal" eq "$RC" 1
check "…as project-check under the lot's number" has "^spec-check: #20: project-check: red"
check "…with ANSI, OSC, controls and bidi controls stripped" rcheck 'import sys,unicodedata
line=[l for l in sys.argv[1].splitlines() if "project-check" in l][0]
assert "red" in line and "ab" in line and "c" in line
assert "]0;" not in line and "[31m" not in line, repr(line)
assert not any(unicodedata.category(c)=="Cc" or c in "\u202e" for c in line), repr(line)'
newrc; setchecker x 'printf "%0300d\n" 0 >&2; exit 1'
runck 20
check "the message is cut to 200 characters" rcheck 'import sys
line=[l for l in sys.argv[1].splitlines() if "project-check" in l][0]
assert len(line.split("project-check: ",1)[1]) == 200, len(line)'
newrc; setchecker x 'printf "\n  \nfirst\nsecond\n" >&2; exit 1'
runck 20
check "only the first non-empty stderr line is shown" has "project-check: first$"
check "…and not the second" lacks "second"
newrc; setchecker x 'exit 1'
runck 20
check "a refusal with no message still refuses" has "^spec-check: #20: project-check: "
newrc; setchecker x 'echo "bad" >&2; exit 1'; reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; runck 10
check "on an epic each refused lot is named on its own line" eq "$(grep -c 'project-check: bad' <<<"$OUT")" 2
for how in 'exit 2' 'exit 127' 'kill -9 $$' 'kill -TERM $$' 'echo oops >&2; exit 3'; do
    newrc; reset; lot 20 'src/a.py' ''; setchecker x "$how"; runck 20
    check "'$how' is the check failing: exit 2, never a pass" eq "$RC" 2
    check "…as project-check-failed" has "^spec-check: project-check-failed: "
done
newrc; reset; lot 20 'src/a.py' ''; setchecker x 'exit 0'
printf '#!/nonexistent/interpreter\nexit 0\n' > "$RUNREPO/$CK"; gc add "$CK"; gc commit -q -m badshebang
runck 20
check "a checker that cannot start is project-check-failed" has "^spec-check: project-check-failed: "

echo "spec-check: timeout, process group, bounded output"
newrc; setchecker x "echo \$\$ > '$REC/pid'; sleep 300 & echo \$! > '$REC/pid2'; sleep 300"
# The checker must start and record its child before the deadline: a few seconds is
# not enough on a host running the profiles side by side, so the window is wide.
SPEC_CHECKER_TIMEOUT=15 rv "$CHECK" 20
check "a checker running past the timeout is project-check-failed" eq "$RC" 2
check "…saying it timed out" has "timed out"
check "the checker recorded its pid before the deadline" test -s "$REC/pid2"
check "the background child it left does not survive" nonexist alive "$(cat "$REC/pid2")"
newrc; setchecker x "sleep 300 & echo \$! > '$REC/pid'; exit 0"
SPEC_CHECKER_TIMEOUT=30 rv "$CHECK" 20
check "a checker that exits leaving a child is still a pass" eq "$RC" 0
check "the child it left was recorded" test -s "$REC/pid"
check "…and the child is killed" nonexist alive "$(cat "$REC/pid")"
newrc; setchecker x "exec >/dev/null 2>&1; sleep 1; exit 1"
SPEC_CHECKER_TIMEOUT=30 rv "$CHECK" 20
check "a checker that closes its pipes and then refuses is a refusal" eq "$RC" 1
check "…as project-check, not a kill" has "project-check"
check "…and not as a failed check" lacks "project-check-failed"
newrc; setchecker x "exec >/dev/null 2>&1; sleep 1; exit 0"
SPEC_CHECKER_TIMEOUT=30 rv "$CHECK" 20
check "a checker that closes its pipes and then passes is a pass" eq "$RC" 0
newrc; setchecker x "exec >/dev/null 2>&1; sleep 300"
SPEC_CHECKER_TIMEOUT=2 rv "$CHECK" 20
check "a checker that closes its pipes and outlives the deadline timed out" eq "$RC" 2
check "…saying it timed out" has "timed out"
newrc; setchecker x "python3 -c 'import os,time; os.setsid(); open(\"$REC/up\", \"w\").write(str(os.getpid())); time.sleep(300)' & until [ -s '$REC/up' ]; do sleep 0.1; done; exit 0"
# spec-check can only return while the escaped child still runs if it did not wait on the pipes the child holds:
# a pump that waited would return once the child was gone (300 s on), so "still alive" is the no-wait check.
SPEC_CHECKER_TIMEOUT=30 rv "$CHECK" 20
check "a child that left the session holding the pipes is abandoned: it still runs when spec-check returns" alive "$(cat "$REC/up" 2>/dev/null)"
kill "$(cat "$REC/up" 2>/dev/null)" 2>/dev/null
check "…and the leader's exit still decides the verdict" eq "$RC" 0
check "SPEC_CHECKER_TIMEOUT only ever shortens the limit" python3 -I -c '
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("sc", sys.argv[1])
mod = importlib.util.module_from_spec(importlib.util.spec_from_loader("sc", loader)); loader.exec_module(mod)
def asked(v):
    os.environ["SPEC_CHECKER_TIMEOUT"] = v; return mod.checker_timeout()
assert asked("2") == 2.0 and asked("999") == 60.0 and asked("abc") == 60.0 and asked("0") == 60.0 and asked("-1") == 60.0' "$CHECK"
newrc; setchecker x 'head -c 5000000 /dev/zero | tr "\0" a; head -c 70000 /dev/zero | tr "\0" "\n" >&2; echo late >&2; exit 1'
runck 20
check "output past 64 KiB is dropped, not fatal" has "refused the lot without saying why"
check "…the late line is never read" lacks "late"
newrc; setchecker x 'head -c 5000000 /dev/zero | tr "\0" a >&2; exit 1'
runck 20
check "a 5 MB stderr line is a bounded message" rcheck 'import sys
assert max(len(l) for l in sys.argv[1].splitlines()) < 400'

echo "spec-check: a hostile body reaches stdin, never argv"
newrc; reset; setchecker x "$RECORD"
{ recap; printf '\n## Brief\n\n### Owns\n- src/a.py\n\n$(touch %s/pwn1) `touch %s/pwn2` "q" '"'"'s'"'"' ; rm -rf x \033[31m \033]0;t\007 \342\200\256 %%s \\n\n' "$REC" "$REC"; } > "$FIX/20.md"
runck 20
check "the checker runs on a body full of shell syntax" has "no refusal"
check "the body arrives byte for byte" cmp -s "$FIX/20.md" "$REC/stdin.20"
check "nothing in the body was executed" test ! -e "$REC/pwn1" -a ! -e "$REC/pwn2"
check "argv holds the fixed arguments and nothing of the body" eq "$(wc -l < "$REC/argv.20" | tr -d ' ')" 4

echo "spec-check: epics"
newrc; reset; setchecker x "$RECORD"; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; runck 10
check "an epic's open lots are each checked" test -f "$REC/argv.11" -a -f "$REC/argv.12"
check "…with --epic <m> for each" eq "$(sed -n 5,6p "$REC/argv.11" | tr '\n' ' ')" "--epic 10 "
check "…and the epic itself is not run as a lot" test ! -e "$REC/argv.10"
newrc; setchecker x "$RECORD"; echo CLOSED > "$FIX/11.state"; runck 10
check "a closed lot is not checked" test ! -e "$REC/argv.11" -a -f "$REC/argv.12"
newrc; reset; setchecker x "$RECORD"; lot 11 'src/a.py' ''; echo 10 > "$FIX/11.parent"; runck 11
check "a lot checked by its own number is checked with --epic <its parent>" eq "$(sed -n 5,6p "$REC/argv.11" | tr '\n' ' ')" "--epic 10 "
newrc; setchecker x "$RECORD"; echo CLOSED > "$FIX/11.parent-state"; runck 11
check "a lone lot of a closed epic is checked as a single issue, no --epic" eq "$(wc -l < "$REC/argv.11" | tr -d ' ')" 4
newrc; reset; setchecker x "$RECORD"; lot 20 'src/a.py' ''; touch "$FIX/parent.fail"; runck 20
check "a parent that cannot be read: no --epic, and the warning" \
    eval '[ "$(wc -l < "$REC/argv.20" | tr -d " ")" = 4 ] && has "warning parent-unread: "'
newrc; setchecker x "$RECORD"; reset; epic 10 yes "$(for i in $(seq 11 61); do printf -- '- [ ] #%d lot\n' "$i"; done)"
for i in $(seq 11 61); do { recap; printf '\n## Brief\n\n### Owns\n- src/n%d.py\n\n### Creates\n- src/n%d.py\n' "$i" "$i"; } > "$FIX/$i.md"; done
runck 10
check "an epic over 50 lots is refused for max-children" has "^spec-check: #10: max-children: "
check "…and runs no checker" eq "$(ls "$REC" | grep -c '^argv')" 0

echo "spec-check: a checker that is not a regular executable"
for kind in link plain; do
    newrc; reset; lot 20 'src/a.py' ''; setchecker $kind 'exit 0'; runck 20
    check "a $kind checker is exit 2" eq "$RC" 2
    check "…as project-check-config" has "^spec-check: project-check-config: "
    rv "$CHECK" --doctor
    check "--doctor agrees: a ✗ line" has "^✗ project spec checker: "
    check "…and exit 1" eq "$RC" 1
done
newrc; setchecker x 'exit 0'; rv "$CHECK" --doctor
check "--doctor prints a · line for a valid checker" has "^· project spec checker: .skeleton/project-spec-check$"
check "…and exits 0" eq "$RC" 0
newrc; rv "$CHECK" --doctor
check "--doctor prints nothing when no checker is committed" eq "$OUT" ""
check "…and exits 0" eq "$RC" 0
# The shipped checker is read only in the skeleton itself: in a project
# .skeleton/project-spec-check is seeded, the project's own check, and refusing
# a body is its job.
shipped_checker() {  # <root>: skip in a project, else pass or refused for the body "x"
    bash "$HERE/is-skeleton" "$1" || { echo skip; return; }
    # A here-string, not a pipe: the checker may exit without reading its input, and under pipefail a printf
    # that loses that race dies of SIGPIPE and turns a pass into `refused` (seen once on a loaded CI runner).
    if sh "$1/.skeleton/project-spec-check" --issue 1 --ref abc >/dev/null 2>&1 <<<x; then echo pass; else echo refused; fi
}
verdict=$(shipped_checker "$HERE/../..")
if [ "$verdict" = skip ]; then echo "  skip the checker the skeleton ships: this tree's .skeleton/project-spec-check is the project's own"
else check "the checker the skeleton ships passes any body" eq "$verdict" pass; fi
CKPROJ=$TMP/ckproj; mkdir -p "$CKPROJ/.skeleton" && git -C "$CKPROJ" init -q
printf '#!/bin/sh\necho "refused: no How to test" >&2\nexit 1\n' > "$CKPROJ/.skeleton/project-spec-check"
check "a project whose own checker refuses the body is skipped, never failed" eq "$(shipped_checker "$CKPROJ")" skip
git -C "$CKPROJ" remote add origin https://github.com/OSS-Ventures/oss-skeleton.git
check "…while the skeleton's own checker refusing it is still caught (must remain refused)" eq "$(shipped_checker "$CKPROJ")" refused
unset RUNREPO

echo "spec-check: the snapshot refuses what it cannot extract faithfully"
# A git on PATH that passes everything through except `cat-file --batch`, whose replies it bends per $CATFILE_FAULT.
REALGIT=$(command -v git); GITBIN=$TMP/gitbin; mkdir -p "$GITBIN"
cat > "$GITBIN/fault.py" <<'PY'
import subprocess, sys
mode, real = sys.argv[1], sys.argv[2]
proc = subprocess.Popen([real, "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
out = sys.stdout.buffer
for line in sys.stdin.buffer:
    proc.stdin.write(line); proc.stdin.flush()
    head = proc.stdout.readline(); oid, kind, size = head.split(); size = int(size)
    data = proc.stdout.read(size + 1)
    if mode == "missing":
        out.write(oid + b" missing\n")
    elif mode == "type":
        out.write(oid + b" tree " + str(size).encode() + b"\n" + data)
    elif mode == "short":
        out.write(head + data[: max(size - 1, 0)]); out.flush(); sys.exit(0)
    elif mode == "die":
        out.write(head + data); out.flush(); sys.exit(0)
    elif mode == "badterm":
        out.write(head + data[:-1] + b"X")
    else:
        out.write(head + data)
    out.flush()
proc.stdin.close(); proc.wait()
sys.exit(1 if mode == "exit1" else 0)
PY
printf '#!/bin/sh\nif [ "$1" = ls-tree ] && [ "$2" = -r ] && [ -n "$LSTREE_FAULT" ]; then printf "garbage-without-a-tab\\0"; exit 0; fi\nif [ "$1" = cat-file ] && [ -n "$CATFILE_FAULT" ]; then exec python3 "%s/fault.py" "$CATFILE_FAULT" "%s"; fi\nexec "%s" "$@"\n' "$GITBIN" "$REALGIT" "$REALGIT" > "$GITBIN/git"
chmod +x "$GITBIN/git"
snap() { rv env PATH="$GITBIN:$BIN:$PATH" CATFILE_FAULT="$1" "$CHECK" 20; }
newrc; reset; lot 20 'src/a.py' ''; setchecker x 'exit 0'
snap ""
check "the shim passes everything through untouched" eq "$RC" 0
for mode in missing type short badterm exit1 die; do
    snap "$mode"
    check "a cat-file reply of kind '$mode' is an environment fault, not a quiet pass" eq "$RC" 2
    check "…named as the extraction failing" has "git-failed: could not extract"
done
rv env PATH="$GITBIN:$BIN:$PATH" LSTREE_FAULT=1 "$CHECK" 20
check "an ls-tree record with no tab is an environment fault, not a traceback" eq "$RC" 2
check "…named as the extraction failing" has "git-failed: could not extract"
# two tree paths one case-insensitive filesystem writes to the same place; the index is built without a working tree
addpath() { gc -c core.precomposeunicode=false update-index --add --cacheinfo "100644,$oidx,$1"; }
fresh() { newrc; reset; lot 20 'src/a.py' ''; setchecker x 'exit 0'; oidx=$(printf 'x\n' | git -C "$RUNREPO" hash-object -w --stdin); }
fresh; addpath docs/Guide.md; addpath docs/guide.md; gc commit -q -m collide
runck 20
check "two paths that differ only in case are refused, whatever this filesystem is" eq "$RC" 2
check "…naming both" has "docs/Guide.md.*docs/guide.md"
fresh; addpath Docs/a.md; addpath docs/b.md; gc commit -q -m dircase
runck 20
check "two directories that differ only in case are refused, so the verdict does not depend on the host" eq "$RC" 2
check "…as the extraction failing, not a crash" has "git-failed: could not extract"
fresh; addpath Docs; addpath docs/x.md; gc commit -q -m filedir
runck 20
check "a file and a directory that differ only in case are refused" eq "$RC" 2
check "…as the extraction failing, not a crash" has "git-failed: could not extract"
fresh; addpath "caf$(printf '\303\251').md"; addpath "cafe$(printf '\314\201').md"; gc commit -q -m nfc
runck 20
check "two paths that differ only in Unicode normalisation are refused" eq "$RC" 2
check "…as the extraction failing, not a crash" has "git-failed: could not extract"
fresh; addpath docs/Guide.md; addpath docs/guide2.md; addpath Docs2/guide.md; gc commit -q -m distinct
runck 20
check "paths that look alike but differ by more than case are allowed" eq "$RC" 0
unset RUNREPO

echo "spec-check: a Blocked by cycle that leaves the epic"
blockedby() {  # <issue> <blocker>: a `### Blocked by` entry on an issue already written
    grep -q '^### Blocked by' "$FIX/$1.md" 2>/dev/null || printf '\n### Blocked by\n' >> "$FIX/$1.md"
    printf -- '- #%s\n' "$2" >> "$FIX/$1.md"
}
chain() {  # <k>: lot 11 blocked by outside #101, each #10n by the next, the last of k by #11
    local i
    for ((i = 1; i <= $1; i++)); do : > "$FIX/$((100 + i)).md"; blockedby $((100 + i)) $([ "$i" -eq "$1" ] && echo 11 || echo $((101 + i))); done
    blockedby 11 101
}
cyc() { reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes; }
cyc; lot 20 'src/a.py' ''; blockedby 11 20; blockedby 20 11; run 10
check "a lot blocked by an open issue outside the epic that is blocked by that lot is refused" eq "$RC" 1
check "…as a Blocked by cycle" has "#11: blocked-by-cycle"
check "…naming the issue outside the audit" has "through #20"
cyc; lot 20 'src/a.py' ''; lot 21 'src/a.py' ''; blockedby 11 20; blockedby 20 21; blockedby 21 11; run 10
check "a cycle through two outside issues is refused" eq "$RC" 1
check "…naming both" has "#20, #21"
cyc; lot 20 'src/a.py' ''; blockedby 11 20; run 10
check "an outside blocker that blocks nothing back is allowed" eq "$RC" 0
cyc; lot 20 'src/a.py' ''; blockedby 11 20; blockedby 20 11; echo CLOSED > "$FIX/20.state"; run 10
check "a closed outside blocker is satisfied, so it makes no cycle" eq "$RC" 0
cyc; blockedby 11 12; blockedby 12 11; run 10
check "a cycle inside the epic is still spec-audit's alone" eq "$(grep -c 'blocked-by-cycle' <<<"$OUT" | tr -d ' ')" 2
cyc; blockedby 11 20; run 10
check "an outside blocker that cannot be read warns and refuses nothing" eq "$RC" 0
check "…saying it was not read" has "warning blocker-unread"
cyc; lot 20 'src/a.py' ''; lot 21 'src/a.py' ''; blockedby 11 20; run 10
check "the walk reads only the issues a Blocked by names: #21 is never read" eq "$(grep -cx 21 "$FIX/views.log")" 0
check "…and reads each named blocker once" eq "$(grep -cx 20 "$FIX/views.log")" 1
cyc; lot 20 'src/a.py' ''; lot 21 'src/a.py' ''; lot 22 'src/a.py' ''; blockedby 11 20; blockedby 11 21; blockedby 20 22; blockedby 21 22; run 10
check "an outside issue two blockers both name is read once (a diamond)" eq "$(grep -cx 22 "$FIX/views.log")" 1
cyc; blockedby 11 12; blockedby 12 11; lot 20 'src/a.py' ''; blockedby 11 20; blockedby 20 11; run 10
check "an outside cycle is named even when the lot also has a cycle inside the audit" has "#11: blocked-by-cycle: .*through #20"
reset; lot 30 'src/a.py' ''; lot 31 'src/b.py' ''; blockedby 30 31; blockedby 31 30; run 30
check "a standalone issue in a cycle with another open issue is refused" eq "$RC" 1
check "…through that issue" has "#30: blocked-by-cycle: .*through #31"
reset; lot 30 'src/a.py' ''; lot 31 'src/b.py' ''; blockedby 30 31; run 30
check "a standalone issue blocked by an open issue that blocks nothing back is allowed" eq "$RC" 0
reset; lot 30 'src/a.py' ''
{ recap; printf '\n## Brief\n\n### Owns\n- src/a.py\n\n### Reads\n- src/b.py\n\n### Creates\n\n### Seams\n- needs: `put` in `src/b.py` from #99\n'; } > "$FIX/30.md"; run 30
check "a standalone issue with a needs line and no Blocked by entry is refused" eq "$RC" 1
check "…as needs-without-blocked-by, under its number" has "^spec-check: #30: needs-without-blocked-by: "
cyc; chain 40; run 10
check "a cycle through exactly 40 outside issues is still refused" eq "$RC" 1
cyc; chain 41; run 10
check "a cycle through 41 outside issues stops the walk: nothing is refused" eq "$RC" 0
check "…with one warning that the walk was truncated" eq "$(grep -c 'warning blockers-truncated' <<<"$OUT" | tr -d ' ')" 1

echo "spec-check: one resolution of the commit per run"
COUNT=$TMP/count; mkdir -p "$COUNT"
printf '#!/bin/sh\ncase "$1" in rev-parse) echo "$*" >> "%s/revparse.log" ;; esac\nexec "%s" "$@"\n' "$COUNT" "$REALGIT" > "$COUNT/git"
chmod +x "$COUNT/git"
reset; lot 20 'src/a.py' ''; : > "$COUNT/revparse.log"
OLDPATH=$PATH; PATH="$COUNT:$PATH"; run 20; PATH=$OLDPATH
check "a run with a lot still passes under the counting git" eq "$RC" 0
check "…and resolves HEAD once, not once per check that needs the hash" eq "$(grep -c -- '--verify' "$COUNT/revparse.log" | tr -d ' ')" 1

echo "spec-check: the maestro module selection at the commit"
CATALOGUE=$HERE/../../.skeleton/catalogue.json
MREV=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["modules"]["maestro"]["rev"])' "$CATALOGUE")
# selproj <name> <on|off|norev> [file content for .github/agent-migrations]: a copy of $REPO committed with that selection
selproj() {
    local dir=$TMP/sel-$1 flag=$2
    rm -rf "$dir"; cp -R "$REPO" "$dir"; mkdir -p "$dir/.skeleton"; cp "$CATALOGUE" "$dir/.skeleton/catalogue.json"
    case $flag in
        on) printf '{"version": 3, "features": {"maestro": {"on": true, "rev": %s}}}\n' "$MREV" ;;
        off) printf '{"version": 3, "features": {"maestro": {"on": false, "rev": %s}}}\n' "$MREV" ;;
        norev) printf '{"version": 3, "features": {"maestro": {"on": false}}}\n' ;;
    esac > "$dir/.skeleton/project.json"
    [ -n "${3-}" ] && printf '%s\n' "$3" > "$dir/.github/agent-migrations"
    git -C "$dir" add -A; git -C "$dir" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m sel
    SELDIR=$dir
}
reset; lot 20 'src/a.py' ''
selproj off off 'not a valid config ::'; RUNREPO=$SELDIR run 20
check "maestro off, a malformed .github/agent-migrations: a sound lot exits 0" eq "$RC" 0
selproj on on 'not a valid config ::'; RUNREPO=$SELDIR run 20
check "  ...maestro on, the same file exits 2 (must remain refused)" eq "$RC" 2
lot 20 'src/a.py' ''; szl 20 '~60 implement minutes'
selproj off off; RUNREPO=$SELDIR run 20
check "maestro off, a malformed size line: size-malformed (must remain refused)" has "^spec-check: #20: size-malformed: "
check "  ...exit 1" eq "$RC" 1
lot 20 'src/a.py' ''; tier 20 'sonnet - lower case'
RUNREPO=$SELDIR run 20
check "maestro off, a malformed tier line: tier-malformed (must remain refused)" has "^spec-check: #20: tier-malformed: "
check "  ...exit 1" eq "$RC" 1
lot 20 'docs/x.md' ''
RUNREPO=$SELDIR run 20
check "maestro off, a lot outside the dormant write_paths: no boundary-refuses" lacks boundary-refuses
check "  ...exit 0" eq "$RC" 0
selproj on on; RUNREPO=$SELDIR run 20
check "  ...the same project with maestro on: boundary-refuses (must remain refused)" has "^spec-check: #20: boundary-refuses: "
check "  ...exit 1" eq "$RC" 1
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
printf '[{"number":40,"body":"### Owns\\n- src/a.py\\n"}]' > "$FIX/open-lots.json"
selproj off off; RUNREPO=$SELDIR run 10
check "maestro off, a lot overlapping another open lot issue: the warning is still printed" has "warning open-lot-overlap"
reset; lot 20 'src/a.py' ''
selproj bad norev; RUNREPO=$SELDIR run 20
check "a maestro entry without rev: exit 2 features-unreadable" has "^spec-check: features-unreadable: "
check "  ...exit 2" eq "$RC" 2
reset; lot 20 'src/a.py' ''; SCRIPT=$STUB/.github/scripts/spec-check
stub 'echo "spec-audit: features-unreadable: x" >&2; exit 2'; run 20
check "spec-audit's features-unreadable keeps its code" has "^spec-check: features-unreadable: x"
check "  ...exit 2" eq "$RC" 2
unset SCRIPT

echo "spec-check: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
