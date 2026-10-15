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
         printf '       rc=%s output: %s\n' "${RC-}" "$(printf '%s' "${OUT-}" | head -c 400 | tr '\n' '|')"; fi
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
# --slurp wraps pages; `issue list` prints $FIX/open-lots.json (default []), and fails when list.fail exists;
# N.state sets the state (default OPEN);
# $FIX/fail makes every call fail.
[ -e "$FIX/fail" ] && { echo "gh: boom" >&2; exit 1; }
case "$1 $2" in
  "repo view") echo "acme/widgets" ;;
  "issue list") [ -e "$FIX/list.fail" ] && { echo "gh: list boom" >&2; exit 1; }
    if [ -f "$FIX/open-lots.json" ]; then cat "$FIX/open-lots.json"; else echo '[]'; fi ;;
  "issue view") [ -f "$FIX/$3.md" ] || { echo "gh: no issue $3" >&2; exit 1; }
    python3 -c 'import json,os,sys
n, fix = sys.argv[1], sys.argv[2]
def read(name, default):
    try: return open(os.path.join(fix, name)).read().strip()
    except OSError: return default
body = None if os.path.exists(os.path.join(fix, n + ".null")) else open(os.path.join(fix, n + ".md")).read()
print(json.dumps({"number": int(n), "title": read(n + ".title", "t"), "body": body, "state": read(n + ".state", "OPEN")}))' "$3" "$FIX" ;;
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

lot() {  # <n> <owns> <seams>
    printf '## Brief\n\n### Owns\n- %s\n\n### Reads\n\n### Creates\n\n### Seams\n%s\n' "$2" "$3" > "$FIX/$1.md"
}
epic() {  # <n> <completeness: yes|no> [tasks, default two plain lines]; titled `epic:` as the lane reads it
    local tasks=${3-$'- [ ] #11 first\n- [ ] #12 second'}
    { printf '## Plan\n\n## Tasks\n%s\n\n' "$tasks"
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
unset SCRIPT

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
check "a .maestro.yml missing at HEAD is exit 2" eq "$RC" 2
check "…naming the file" has ".maestro.yml is not committed at HEAD\\|no committed .maestro.yml"
unset RUNREPO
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
for i in $(seq 11 60); do printf '## Brief\n\n### Owns\n- src/n%d.py\n\n### Creates\n- src/n%d.py\n' "$i" "$i" > "$FIX/$i.md"; done
run 10
check "an epic naming exactly 50 lots is allowed" eq "$RC" 0
check "…reporting all fifty" has "50 lot(s)"
epic 10 yes "$(for i in $(seq 11 61); do printf -- '- [ ] #%d lot\n' "$i"; done)"
printf '## Brief\n\n### Owns\n- src/n61.py\n\n### Creates\n- src/n61.py\n' > "$FIX/61.md"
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
lot 12 'src/b.py' ''; printf '\n### Blocked by\n- #11\n' >> "$FIX/12.md"; run 10
check "a human lot with a real #N blocker has no such warning" lacks "blocker-free-text"
reset; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''
printf '\n### Blocked by\n- the owner decides the rate\n' >> "$FIX/12.md"
epic 10 yes $'- [ ] #11 first\n- [ ] #12 second — agent-ready'; run 10
check "free text on a lot not marked human or blocked is not warned" lacks "blocker-free-text"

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

echo "spec-check: errors"
run
check "no argument is a usage error" eq "$RC" 2
run abc
check "a non-numeric argument is a usage error" eq "$RC" 2
touch "$FIX/fail"; run 20
check "a failing gh is an error, not a refusal" eq "$RC" 2

echo "spec-check: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
