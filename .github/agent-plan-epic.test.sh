#!/usr/bin/env bash
# Self-check for .github/agent-plan-epic: which lots one agent:go on an epic
# builds, every reason a lot is skipped, every refusal that must happen before
# a model is paid for, and the after-the-fact check that each lot stayed in
# the paths it owns. No network: `gh` is a fake on PATH answering from
# fixtures, and `git` runs on a scratch repository.
# Run: bash .github/agent-plan-epic.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/agent-plan-epic"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# --- the fake gh ---------------------------------------------------------------
# Answers the five reads the script makes, from $FIX: sub_issues.json (absent:
# none; a `sub_issues_404` file: the API answers 404), pulls.json (a `pulls_error` file: the API errors),
# parent.json (absent: the API answers 404, no parent; "error": it errors), timeline.json, and
# issues.json — a map of
# number → issue from which the aliased GraphQL answer is built. Every call is
# logged, so a test can assert what was NOT asked.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'PY'
#!/usr/bin/env python3
import json, os, re, sys
fix = os.environ["FIX"]
with open(os.path.join(fix, "calls.log"), "a") as log:
    log.write(" ".join(sys.argv[1:2] + [a.split("{")[0][:40] for a in sys.argv[2:3]]) + "\n")
def load(name, default=None):
    path = os.path.join(fix, name)
    if not os.path.exists(path):
        return default
    with open(path) as fh:
        return json.load(fh)
args = sys.argv[1:]
if args[:1] != ["api"]:
    sys.exit("fake gh: unexpected %s" % args)
target = args[1]
if target.endswith("/sub_issues?per_page=100"):
    if os.path.exists(os.path.join(fix, "hang")):
        import time; time.sleep(5)
    data = load("sub_issues.json", [])
    if os.path.exists(os.path.join(fix, "sub_issues_404")):
        sys.stderr.write("HTTP 404: Not Found\n"); sys.exit(1)
    if data == "error":
        sys.stderr.write("HTTP 502: Bad Gateway\n"); sys.exit(1)
    for item in data:
        if isinstance(item, dict):
            item.setdefault("repository_url", "https://api.github.com/repos/o/r")
    print(json.dumps(data))
elif "/pulls?state=open" in target:
    if os.path.exists(os.path.join(fix, "pulls_error")):
        sys.stderr.write("HTTP 502: Bad Gateway\n"); sys.exit(1)
    # pulls_pages.json: a list of pages; otherwise pulls.json is page 1 alone.
    page = int((re.search(r"[?&]page=(\d+)", target) or [0, 1])[1])
    with open(os.path.join(fix, "calls.log"), "a") as log:
        log.write("/pulls?state=open page=%d\n" % page)
    pages = load("pulls_pages.json") or [load("pulls.json", [])]
    print(json.dumps(pages[page - 1] if page <= len(pages) else []))
elif target.endswith("/parent"):
    data = load("parent.json")
    if data is None:
        sys.stderr.write("HTTP 404: No parent issue found\n"); sys.exit(1)
    if data == "error":
        sys.stderr.write("HTTP 502: Bad Gateway\n"); sys.exit(1)
    if isinstance(data, dict):
        data.setdefault("repository_url", "https://api.github.com/repos/o/r")
    print(json.dumps(data))
elif target == "graphql":
    query = next(a[len("query="):] for a in args if a.startswith("query="))
    if "timelineItems" in query:
        print(json.dumps(load("timeline.json")))
    else:
        issues = load("issues.json", {})
        repo, errors = {}, []
        with open(os.path.join(fix, "asked.log"), "a") as asked:
            asked.write(" ".join(re.findall(r"\bi\d+(?=: issueOrPullRequest\()", query)) + "\n")
        for n in re.findall(r"\bi(\d+): issueOrPullRequest\(", query):
            if n in issues:
                repo["i" + n] = dict({"__typename": "Issue"}, **issues[n])
            else:
                repo["i" + n] = None
                errors.append({"type": "NOT_FOUND", "path": ["repository", "i" + n],
                               "message": "Could not resolve to an issue or pull request with the number of %s." % n})
        answer = {"data": {"repository": repo}}
        shape = load("graphql_error.json")
        # `state`: only a query that does not ask for the epic (i1) fails.
        if shape == "state":
            shape = None if "1" in re.findall(r"\bi(\d+): issueOrPullRequest\(", query) else "repository"
        if shape == "repository":
            answer = {"data": {"repository": None}}
            errors = [{"type": "NOT_FOUND", "path": ["repository"], "message": "Could not resolve to a Repository."}]
        elif shape == "nested":
            alias = next(iter(repo))
            repo[alias] = dict(repo[alias], author=None)
            errors = [{"type": "NOT_FOUND", "path": ["repository", alias, "author"], "message": "x"}]
        if errors:
            answer["errors"] = errors
        print(json.dumps(answer))
        if errors:
            sys.stderr.write("gh: Could not resolve to an issue or pull request\n"); sys.exit(1)
else:
    sys.exit("fake gh: unexpected target %s" % target)
PY
chmod +x "$TMP/bin/gh"

# A working directory holding the real write boundary and an allowlist, as the
# route job's checkout does. The boundary reads agent-denied-names from beside
# its own script and refuses every path without it, so the names file travels
# with it. The integrator list is the fixture's own: the checked-in one ships
# empty, and the registry-file cases need entries. `src/index.ts` stands for a
# barrel export, `pkg/api/routes.go` for a router table, and `src/gen/` for a
# directory that is the integrator's whole.
WORK="$TMP/work"
mkdir -p "$WORK/.github"
cp "$HERE/agent-write-boundary" "$HERE/agent-denied-names" "$WORK/.github/"
INTEGRATOR_FIXTURE=$'# fixture\nsrc/index.ts\npkg/api/routes.go\nsrc/gen/\n'
printf '%s' "$INTEGRATOR_FIXTURE" > "$WORK/.github/agent-integrator-paths"
mkdir -p "$WORK/pkg/existing"
printf 'src/\npkg/\ndocs/\n' > "$WORK/.github/agent-allowed-paths"

LABELED="2026-09-29T10:00:00Z"
timeline() {  # <dir>
    printf '{"data":{"repository":{"issue":{"timelineItems":{"nodes":[{"createdAt":"2026-09-01T00:00:00Z","label":{"name":"agent:go"},"actor":{"__typename":"User"}},{"createdAt":"%s","label":{"name":"agent:go"},"actor":{"__typename":"User"}}]}}}}}\n' "$LABELED" > "$1/timeline.json"
}

# issue <number> <title> <owns> [blocked-by] [extra-section] [state] [author] [edited]
issue_json() {
    python3 -I - "$@" <<'PY'
import json, sys
n, title, owns = sys.argv[1], sys.argv[2], sys.argv[3]
blocked = sys.argv[4] if len(sys.argv) > 4 else "none"
extra = sys.argv[5] if len(sys.argv) > 5 else ""
state = sys.argv[6] if len(sys.argv) > 6 else "OPEN"
author = sys.argv[7] if len(sys.argv) > 7 else "User"
edited = sys.argv[8] if len(sys.argv) > 8 else None
body = "## English\n\nPart of #1.\n\n### Owns\n" + "".join("- `%s`\n" % p for p in owns.split(",") if p) \
    + "\n### Blocked by\n" + "".join("- %s\n" % b for b in blocked.split(",")) \
    + extra + "\n## Français\n\nPareil.\n"
print(json.dumps({"number": int(n), "title": title, "body": body, "state": state,
                  "stateReason": "COMPLETED" if state == "CLOSED" else None,
                  "createdAt": "2026-09-20T00:00:00Z", "lastEditedAt": edited,
                  "author": {"__typename": author},
                  "closedByPullRequestsReferences": {"nodes": []}}))
PY
}
TESTS=$'\n## Tests to land\n- a named case → expected\n'

# fixture <name>: an empty fixture directory with the label timeline.
fixture() { mkdir -p "$TMP/$1"; timeline "$TMP/$1"; : > "$TMP/$1/calls.log"; }
# issues <name> <json>...: issues.json from `number:json` pairs.
issues() {
    local name=$1; shift
    python3 -I -c 'import json,sys; print(json.dumps({a.split(":",1)[0]: json.loads(a.split(":",1)[1]) for a in sys.argv[1:]}))' "$@" > "$TMP/$name/issues.json"
}

# run <name> <title> <body> [env...] → $TMP/<name>.{out,rc,err}, plan in $TMP/<name>/plan
run() {
    local name=$1 title=$2 body=$3; shift 3
    : > "$TMP/$name.out"
    (cd "$WORK" && env -i PATH="$TMP/bin:$PATH" FIX="$TMP/$name" GITHUB_OUTPUT="$TMP/$name.out" \
        GH_REPO=o/r ISSUE_NUMBER=1 ISSUE_TITLE="$title" ISSUE_BODY="$body" RUNTIME=claude \
        BASE_SHA=abc123 "$@" python3 -I "${UNDER-$SCRIPT}" route .github/agent-allowed-paths "$TMP/$name/plan" \
        >/dev/null 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
out() { grep -qxF -- "$2" "$TMP/$1.out"; }
refused() { grep -qx 1 "$TMP/$1.rc" && grep -q '^problem=' "$TMP/$1.out" && ! grep -q '^epic=true' "$TMP/$1.out"; }
skipped() {  # <name> <issue> <reason substring>
    python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if any(s["issue"]==int(sys.argv[2]) and sys.argv[3] in s["reason"] for s in p["skipped"]) else 1)' \
        "$TMP/$1/plan/plan.json" "$2" "$3"
}
wave() {  # <name> <issue> <wave>
    python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if any(l["issue"]==int(sys.argv[2]) and l["wave"]==int(sys.argv[3]) for l in p["lots"]) else 1)' \
        "$TMP/$1/plan/plan.json" "$2" "$3"
}
asked() { grep -q "$2" "$TMP/$1/calls.log"; }

echo "agent-plan-epic route:"

# --- the single-issue path is left alone ------------------------------------
fixture single
run single "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "no sub-issues and no epic title: not an epic" out single "epic=false"
check "…and it exits 0" grep -qx 0 "$TMP/single.rc"
check "…having asked GitHub nothing but the sub-issues, the open pull requests and the parent" \
    bash -c "! grep -v -e sub_issues -e '/pulls?state=open' -e '/parent\$' '$TMP/single/calls.log' | grep -q . && grep -q '/parent\$' '$TMP/single/calls.log'"

fixture singleempty
echo '[]' > "$TMP/singleempty/sub_issues.json"
run singleempty "feat: a thing" $'## Tasks\n- [ ] #5 x\n\n## Tests to land\n- a case\n'
check "a Tasks list without the epic title and without sub-issues is not an epic" out singleempty "epic=false"

fixture singleopenrouter
run singleopenrouter "fix: a bug" "body" RUNTIME=openrouter
check "the openrouter runtime on an ordinary issue is not refused here" out singleopenrouter "epic=false"

# The open-PR cap holds for every issue, not only an epic: an ordinary issue
# over it would spend a model run on a pull request nobody has room to review.
fixture ordbusy
echo '[{"head":{"ref":"agent/issue-3-1"}},{"head":{"ref":"agent/issue-4-1"}},{"head":{"ref":"feature/x"}}]' > "$TMP/ordbusy/pulls.json"
run ordbusy "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "an ordinary issue over the open-PR cap is refused" refused ordbusy
check "…naming the count, agent heads only" grep -q "2 agent pull requests are already open" "$TMP/ordbusy.out"
check "…and never reported as not an epic" bash -c "! grep -q '^epic=' '$TMP/ordbusy.out'"
check "…having read no lot or label" bash -c "! grep -q graphql '$TMP/ordbusy/calls.log'"
run ordbusy "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n' AGENT_MAX_OPEN_PRS=3
check "AGENT_MAX_OPEN_PRS raises the cap for an ordinary issue too" out ordbusy "epic=false"

fixture ordfree
echo '[{"head":{"ref":"agent/issue-3-1"}},{"head":{"ref":"feature/x"}}]' > "$TMP/ordfree/pulls.json"
run ordfree "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "an ordinary issue under the open-PR cap is not an epic" out ordfree "epic=false"
check "…exits 0" grep -qx 0 "$TMP/ordfree.rc"
check "…and carries no problem" bash -c "! grep -q '^problem=' '$TMP/ordfree.out'"

# A pull request already open for this very issue refuses it, read off the head
# ref: a salvaged draft says only `Refs`, so no closing reference finds it.
fixture ordown
echo '[{"head":{"ref":"agent/issue-1-77"}}]' > "$TMP/ordown/pulls.json"
run ordown "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "an ordinary issue with its own agent pull request open is refused" refused ordown
check "…naming the head" grep -q 'already open (`agent/issue-1-77`), a draft included' "$TMP/ordown.out"
fixture ordprefix
echo '[{"head":{"ref":"agent/issue-12-77"}},{"head":{"ref":"agent/issue-10-1"}}]' > "$TMP/ordprefix/pulls.json"
run ordprefix "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n' AGENT_MAX_OPEN_PRS=3
check "…but another issue's head that merely starts with its number is not its own" out ordprefix "epic=false"

fixture ordbadcap
run ordbadcap "fix: a bug" "body" AGENT_MAX_OPEN_PRS=0
check "a malformed AGENT_MAX_OPEN_PRS is refused on an ordinary issue" refused ordbadcap
check "…naming the variable" grep -q "AGENT_MAX_OPEN_PRS" "$TMP/ordbadcap.out"

fixture ordpullserr
touch "$TMP/ordpullserr/pulls_error"
run ordpullserr "fix: a bug" "body"
check "an open-PR list that cannot be read refuses an ordinary issue, it does not guess room" refused ordpullserr

fixture ordforged
echo '[{"head":{"ref":"agent/issue-1-x`; Closes #9"}}]' > "$TMP/ordforged/pulls.json"
run ordforged "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "a head ref is quoted without its backticks, spaces or #" \
    bash -c "grep -q '^problem=.*agent/issue-1-xCloses9' '$TMP/ordforged.out' && ! grep -q 'Closes #9' '$TMP/ordforged.out'"

# A lot labelled alone while its epic's lane pull request is open: that head
# names the epic, never the lot, so the lot's own check cannot see it. Its
# epics are its GitHub parent and every `Part of #n` in its body.
fixture lotparent
echo '[{"head":{"ref":"agent/issue-86-777"}}]' > "$TMP/lotparent/pulls.json"
echo '{"number":86}' > "$TMP/lotparent/parent.json"
run lotparent "feat: a lot" $'Something.\n\n## Tests to land\n- a case\n'
check "a lot whose parent epic has an open lane pull request is refused" refused lotparent
check "…naming the epic and its branch" grep -q 'part of epic #86.*agent/issue-86-777' "$TMP/lotparent.out"
fixture lotpartof
echo '[{"head":{"ref":"agent/issue-86-777"}}]' > "$TMP/lotpartof/pulls.json"
run lotpartof "feat: a lot" $'## 🇬🇧 English\n\nPart of #86. Declare it.\n\n## Tests to land\n- a case\n'
check "a lot naming its epic by \`Part of #n\`, not a sub-issue, is refused the same way" refused lotpartof
fixture lotforeign
echo '[{"head":{"ref":"agent/issue-86-777"}}]' > "$TMP/lotforeign/pulls.json"
echo '{"number":86,"repository_url":"https://api.github.com/repos/other/r"}' > "$TMP/lotforeign/parent.json"
run lotforeign "feat: a lot" $'Something.\n\n## Tests to land\n- a case\n'
check "a parent in another repository is not this repository's #86" out lotforeign "epic=false"
fixture lotclosed
echo '[{"head":{"ref":"agent/issue-87-777"}}]' > "$TMP/lotclosed/pulls.json"
echo '{"number":86}' > "$TMP/lotclosed/parent.json"
run lotclosed "feat: a lot" $'Part of #86.\n\n## Tests to land\n- a case\n'
check "an epic with no open lane pull request does not refuse its lot" out lotclosed "epic=false"
fixture lotparenterr
echo '"error"' > "$TMP/lotparenterr/parent.json"
run lotparenterr "feat: a lot" $'Something.\n\n## Tests to land\n- a case\n'
check "a parent GitHub fails to answer refuses, rather than reading as none" refused lotparenterr
check "…naming it" grep -q "parent could not be read" "$TMP/lotparenterr.out"

# --- an epic, every skip reason ----------------------------------------------
fixture epic
echo '[{"number":10},{"number":11},{"number":12},{"number":13},{"number":14},{"number":15},{"number":16},{"number":17},{"number":18},{"number":19},{"number":20},{"number":21},{"number":22},{"number":23},{"number":24},{"number":25}]' \
    > "$TMP/epic/sub_issues.json"
echo '[{"head":{"ref":"agent/issue-22-999"}},{"head":{"ref":"feature/x"}}]' > "$TMP/epic/pulls.json"
REPRO=$'\n## Reproduction\nRun x, see y.\n'
issues epic \
    "10:$(issue_json 10 'feat: A' 'src/a/' none "$TESTS")" \
    "11:$(issue_json 11 'feat: B' 'src/b.ts' '#10' "$TESTS")" \
    "12:$(issue_json 12 'feat: C' 'pkg/c/' '#99' "$TESTS$REPRO")" \
    "13:$(issue_json 13 'feat: D' 'docs/d.md' '#98' "$TESTS")" \
    "14:$(issue_json 14 'feat: E' 'docs/e.md' none "$TESTS")" \
    "15:$(issue_json 15 'feat: F' 'docs/f.md' none "")" \
    "16:$(issue_json 16 'feat: G' 'docs/g.md' none "$TESTS" OPEN User 2026-09-29T11:00:00Z)" \
    "17:$(issue_json 17 'feat: H' 'docs/h.md' none "$TESTS" OPEN Bot)" \
    "18:$(issue_json 18 'feat: I' 'docs/i.md' none "$TESTS" CLOSED)" \
    "19:$(issue_json 19 'feat: J' 'docs/j.md' 'the pricing decision' "$TESTS")" \
    "20:$(issue_json 20 'feat: K' '.github/workflows/x.yml' none "$TESTS")" \
    "21:$(issue_json 21 'feat: L' 'docs/l.md' '#98' "$TESTS")" \
    "22:$(issue_json 22 'feat: M' 'docs/m.md' none "$TESTS")" \
    "23:$(issue_json 23 'feat: N' 'docs/n.md' '#15' "$TESTS")" \
    "24:$(issue_json 24 'fix: O' 'docs/o.md' none "$TESTS"$'\n## Steps to reproduce\nRun x.\n')" \
    "25:$(issue_json 25 'feat: P' 'docs/sub/go.mod' none "$TESTS")"
# #99 is a closed blocker outside the epic, #98 an open one.
python3 -I - "$TMP/epic/issues.json" <<'PY'
import json, sys
path = sys.argv[1]
data = json.load(open(path))
data["99"] = {"number": 99, "title": "done", "body": "", "state": "CLOSED", "stateReason": "COMPLETED"}
data["97"] = {"number": 97, "title": "dropped", "body": "", "state": "CLOSED", "stateReason": "NOT_PLANNED"}
data["96"] = {"number": 96, "title": "dup", "body": "", "state": "CLOSED", "stateReason": "DUPLICATE"}
data["98"] = {"number": 98, "title": "open", "body": "", "state": "OPEN"}
json.dump(data, open(path, "w"))
PY
EPIC_BODY=$'The plan.\n\n## Tasks\n- [ ] #10 A — agent-ready\n- [ ] #11 B — blocked on #10\n- [ ] #14 E, for a human reader — human\n'
for n in 12 13 15 16 17 18 19 20 21 22 23 24 25; do EPIC_BODY+="- [ ] #$n x — agent-ready"$'\n'; done
run epic "epic: the feature" "$EPIC_BODY"
check "sub-issues make an epic" out epic "epic=true"
check "…built in wave order, the cap applied after readiness" out epic "lots=10 12 11"
check "…a lot owing a RED run is named" out epic "red_lots=12"
check "a lot blocked by a lot of the same epic is a later wave, not a skip" wave epic 11 2
check "a lot blocked by a closed issue outside the epic is wave 1" wave epic 12 1
check "blocked by an open issue outside the epic: skipped" skipped epic 13 "blocked by #98"
check "marked human on the epic: skipped" skipped epic 14 "human"
check "no ## Tests to land: skipped" skipped epic 15 "Tests to land"
check "edited after the label: skipped" skipped epic 16 "edited after the epic was labelled"
check "not written by a user: skipped" skipped epic 17 "not written by a user"
check "closed: skipped" skipped epic 18 "closed"
check "blocked by an open decision: skipped" skipped epic 19 "open decision"
check "an owned path the write boundary refuses: skipped" skipped epic 20 "write boundary refuses"
check "…a name agent-denied-names refuses too, under a granted directory" skipped epic 25 "write boundary refuses an owned path (docs/sub/go.mod)"
check "blocked by the same open issue as another lot: skipped" skipped epic 21 "blocked by #98"
check "an agent pull request already open for the lot: skipped" skipped epic 22 "already open"
check "blocked by a lot that was skipped: skipped too" skipped epic 23 "blocked by #15"
check "a near-miss reproduction heading on a lot: skipped" skipped epic 24 "not exactly \`## Reproduction\`"
check "the lot bodies are handed on as the briefs route read" test -s "$TMP/epic/plan/briefs/11.md"
check "…and no brief for a skipped lot" test ! -e "$TMP/epic/plan/briefs/13.md"
check "the epic body is handed on as the event carried it" grep -q "The plan." "$TMP/epic/plan/epic.md"
check "the base commit travels in the plan" grep -q '"base": "abc123"' "$TMP/epic/plan/plan.json"
SHA10=$(python3 -I -c 'import json,sys,hashlib; print(hashlib.sha256(json.load(open(sys.argv[1]))["10"]["body"].encode()).hexdigest())' "$TMP/epic/issues.json")
check "each lot's body SHA-256 is recorded" grep -q "^lot_shas=10:$SHA10 " "$TMP/epic.out"
# The claim deny-list: the Owns of every skipped lot still due, beside the
# plan and never in it, for `lots` alone. A closed lot's and an unauthorised
# body's decide nothing.
denied() {  # <name> <issue>: the issue reserves something in the deny-list
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if any(r[0]==int(sys.argv[2]) for r in d["reserved"]) else 1)' \
        "$TMP/$1/plan/claims-deny.json" "$2"
}
check "the deny-list reserves a human lot's file, as the file and as a directory" \
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if [14,"exact","docs/e.md"] in d["reserved"] and [14,"prefix","docs/e.md/"] in d["reserved"] else 1)' "$TMP/epic/plan/claims-deny.json"
for n in 13 15 19 20 21 22 23 24 25; do check "…and a lot skipped as still due (#$n)" denied epic "$n"; done
check "…never a closed lot's" bash -c "! grep -q '\"docs/i.md' '$TMP/epic/plan/claims-deny.json'"
check "…nor one edited after the label" bash -c "! grep -q '\"docs/g.md' '$TMP/epic/plan/claims-deny.json'"
check "…nor one not written by a user" bash -c "! grep -q '\"docs/h.md' '$TMP/epic/plan/claims-deny.json'"
check "…nor a built lot's, which the plan already names" bash -c "! grep -q '\"src/b.ts' '$TMP/epic/plan/claims-deny.json'"
check "…and the plan the model reads carries none of it" bash -c "! grep -q 'docs/e.md' '$TMP/epic/plan/plan.json'"

# An exact `## Reproduction` whose first line is `# on staging` reads as an
# H1 that ends the section: empty, so the RED run it owes would be dropped.
# Skipped instead; one with a content line — an NBSP-only one included, as
# route's awk reads it — still owes the run.
fixture emptyrepro
echo '[{"number":30},{"number":31},{"number":32},{"number":33}]' > "$TMP/emptyrepro/sub_issues.json"
NBSP=$(printf '\302\240')
PAYLOAD='![x](https://e.invalid/i.png) <img src=x> <picture> @octocat ``` done'
issues emptyrepro \
    "30:$(issue_json 30 'fix: Q' 'docs/q.md' none "$TESTS"$'\n## Reproduction\n# on staging, run the July import\nsee the 500\n')" \
    "31:$(issue_json 31 'fix: R' 'docs/r.md' none "$TESTS"$'\n## Reproduction\nRun x, see y.\n')" \
    "32:$(issue_json 32 'fix: S' 'docs/s.md' none "$TESTS"$'\n## Reproduction\n'"$NBSP"$'\n')" \
    "33:$(issue_json 33 'feat: T' 'docs/t.md' "$PAYLOAD" "$TESTS")"
run emptyrepro "epic: the feature" $'## Tasks\n- [ ] #30\n- [ ] #31\n- [ ] #32\n- [ ] #33\n' GITHUB_STEP_SUMMARY="$TMP/emptyrepro.md"
check "an exact Reproduction with no content on a lot: skipped" skipped emptyrepro 30 "has no content"
check "…the reason points at a leading #" skipped emptyrepro 30 "leading \`#\`"
check "an exact Reproduction with a content line still owes a RED run" out emptyrepro "red_lots=31 32"
check "the job summary shows a lot body's image, HTML and mention inert" \
    bash -c "grep -qF '!\\[x](https://e.invalid/i.png) &lt;img src=x> &lt;picture> @$(printf '\342\200\213')octocat' '$TMP/emptyrepro.md' && ! grep -qE '(^|[^\\\\])!\\[|<|(^|[^A-Za-z0-9_])@octocat' '$TMP/emptyrepro.md'"
check "…and still shows the ordinary text" grep -qF "blocked by an open decision" "$TMP/emptyrepro.md"

# Two exact `## Reproduction` headings: route's awk reads every one of them and
# section() only the first, so the two readers would disagree on the RED run
# owed. Skipped, with a reason saying to merge them; one heading still builds.
fixture tworepro
echo '[{"number":40},{"number":41}]' > "$TMP/tworepro/sub_issues.json"
issues tworepro \
    "40:$(issue_json 40 'fix: U' 'docs/u.md' none "$TESTS"$'\n## Reproduction\n\n## Reproduction\nRun x, see y.\n')" \
    "41:$(issue_json 41 'fix: V' 'docs/v.md' none "$TESTS"$'\n## Reproduction\nRun x, see y.\n')"
run tworepro "epic: the feature" $'## Tasks\n- [ ] #40\n- [ ] #41\n'
check "a lot with two exact Reproduction headings: skipped" skipped tworepro 40 "more than one \`## Reproduction\`"
check "…the reason says to merge them" skipped tworepro 40 "merge them"
check "a lot with one Reproduction heading still owes a RED run" out tworepro "red_lots=41"

# No lot buildable: route's `problem=` names every skip reason, and `report`
# posts it on the issue, so a lot body's image, HTML and mention there come
# out inert while the reason itself still reads.
fixture problemmd
echo '[{"number":34}]' > "$TMP/problemmd/sub_issues.json"
issues problemmd "34:$(issue_json 34 'feat: U' 'docs/u.md' "$PAYLOAD" "$TESTS")"
run problemmd "epic: the feature" $'## Tasks\n- [ ] #34\n'
check "a problem quoting a lot body is refused" refused problemmd
check "…with its image, HTML and mention inert" \
    bash -c "grep -qF '!\\[x](https://e.invalid/i.png) &lt;img src=x> &lt;picture> @$(printf '\342\200\213')octocat' '$TMP/problemmd.out' && ! grep -qE '(^|[^\\\\])!\\[|<|(^|[^A-Za-z0-9_])@octocat' '$TMP/problemmd.out'"
check "…and still names the reason" grep -qF "no lot of the epic can be built now: #34 blocked by an open decision" "$TMP/problemmd.out"

# Two lots owning a common file is a plan error, not a lot to drop: skipping
# the later one ships the epic without it, and the later lot is almost always
# the integration lot. The whole run refuses before any model; lots whose
# owns are disjoint still plan.
fixture epicclash
echo '[{"number":30},{"number":31},{"number":32}]' > "$TMP/epicclash/sub_issues.json"
echo '[]' > "$TMP/epicclash/pulls.json"
issues epicclash \
    "30:$(issue_json 30 'feat: A' 'src/a/' none "$TESTS")" \
    "31:$(issue_json 31 'feat: B' 'docs/b.md' none "$TESTS")" \
    "32:$(issue_json 32 'docs: C' 'docs/c.md,src/a/acceptance.test.ts' '#30,#31' "$TESTS")"
run epicclash "epic: clash" $'## Tasks\n- [ ] #30 A — agent-ready\n- [ ] #31 B — agent-ready\n- [ ] #32 C — agent-ready\n'
check "two lots owning a common file refuse the whole epic" refused epicclash
check "…naming both lots and the path" bash -c "grep -q '^problem=.*#32.*src/a/acceptance.test.ts.*#30' '$TMP/epicclash.out'"
check "…and saying to give it one owner and label the epic again" bash -c "grep -q '^problem=.*give the file one owner.*label the epic again' '$TMP/epicclash.out'"
fixture epicdisjoint
cp "$TMP/epicclash/sub_issues.json" "$TMP/epicclash/pulls.json" "$TMP/epicdisjoint/"
issues epicdisjoint \
    "30:$(issue_json 30 'feat: A' 'src/a/' none "$TESTS")" \
    "31:$(issue_json 31 'feat: B' 'docs/b.md' none "$TESTS")" \
    "32:$(issue_json 32 'docs: C' 'docs/c.md,src/c/acceptance.test.ts' '#30,#31' "$TESTS")"
run epicdisjoint "epic: disjoint" $'## Tasks\n- [ ] #30 A — agent-ready\n- [ ] #31 B — agent-ready\n- [ ] #32 C — agent-ready\n'
check "lots whose owns are disjoint still plan, every one of them" out epicdisjoint "lots=30 31 32"
# The clash check reads the lots left after the per-lot skips: a lot already
# closed is delivered, so an open lot owning the same file is no clash.
fixture epicclosedclash
cp "$TMP/epicclash/sub_issues.json" "$TMP/epicclash/pulls.json" "$TMP/epicclosedclash/"
issues epicclosedclash \
    "30:$(issue_json 30 'feat: A' 'src/a/acceptance.test.ts' none "$TESTS" CLOSED)" \
    "31:$(issue_json 31 'feat: B' 'docs/b.md' none "$TESTS")" \
    "32:$(issue_json 32 'docs: C' 'docs/c.md,src/a/acceptance.test.ts' none "$TESTS")"
run epicclosedclash "epic: closed clash" $'## Tasks\n- [ ] #30 A — agent-ready\n- [ ] #31 B — agent-ready\n- [ ] #32 C — agent-ready\n'
check "a closed lot owning the file an open lot owns does not refuse the epic: the open lot builds" \
    out epicclosedclash "lots=31 32"
check "…and the closed lot is skipped as closed" skipped epicclosedclash 30 "closed"

fixture capped
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/epic/pulls.json" "$TMP/capped/"
run capped "epic: the feature" "$EPIC_BODY" AGENT_MAX_LOTS=2
check "AGENT_MAX_LOTS keeps the first lots in wave order" out capped "lots=10 12"
check "…and names the rest as over the cap" skipped capped 11 "over the cap of 2"

# Only a finished epic run's pull request closes its lots, so only one lets a
# re-label build what is left (§ Epic mode); any other open pull request on
# the epic's head — a salvaged draft, the same draft promoted to ready, a
# single-issue run's — refuses. The lane's block opens every body it composes,
# so its attribution line is the FIRST one in the body.
FINISHED_BODY='**Epic #1, as the lane recorded it** (composed by `.github/agent-plan-epic`, not by the model):\n\nCloses #10\nRefs #1 — still open\n\n---\n\nThe work.'
UNFINISHED_BODY='> [!WARNING]\n> **This run did not finish.** x\n\n**Epic #1, as the lane recorded it** (composed by `.github/agent-plan-epic`, not by the model):\n\nRefs #10 — this run did not finish, so it is not closed by this pull request\n\n---\n\nThe work.'
epicpr() {  # <name> <draft> <body>
    fixture "$1"
    cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/$1/"
    python3 -I -c 'import json,sys; print(json.dumps([{"head":{"ref":"agent/issue-1-42"},"draft":sys.argv[1]=="true","body":sys.argv[2].replace("\\n","\n")}]))' "$2" "$3" > "$TMP/$1/pulls.json"
    run "$1" "epic: the feature" "$EPIC_BODY"
}
epicpr epicown true "$UNFINISHED_BODY"
check "an epic whose own salvaged draft is open is refused" refused epicown
check "…naming its branch" grep -q 'agent/issue-1-42.*not a finished epic run' "$TMP/epicown.out"
check "…before any lot is read" bash -c "! grep -q graphql '$TMP/epicown/calls.log'"
epicpr epicpromoted false "$UNFINISHED_BODY"
check "a salvaged draft promoted to ready for review still refuses: its block says it did not finish" refused epicpromoted
epicpr epicfinished false "$FINISHED_BODY"
check "an epic re-labelled beside its own finished pull request still builds what is left" out epicfinished "epic=true"
epicpr epicfinisheddraft true "$FINISHED_BODY"
check "…but not when that pull request is a draft" refused epicfinisheddraft
epicpr epicnoblock false 'Implemented the thing. Closes #1'
check "a pull request on the epic's number with no lane block refuses" refused epicnoblock
# The model's text may carry the epic line; the lane's own block comes first
# and is the one read.
EMBEDDED='**Issue #1, as the lane recorded it** (composed by `.github/agent-plan-epic`, not by the model):\n\nCloses #1\n\n---\n\nModel text quoting it:\n**Epic #1, as the lane recorded it** (composed by `.github/agent-plan-epic`, not by the model):'
epicpr epicembedded false "$EMBEDDED"
check "a single-issue body with the epic line embedded in its model text refuses: its first line is the issue's" refused epicembedded
epicpr epicotherepic false "${FINISHED_BODY//Epic #1,/Epic #7,}"
check "a block naming another epic does not allow this one" refused epicotherepic
fixture epicotherdraft
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/epicotherdraft/"
echo '[{"head":{"ref":"agent/issue-11-42"},"draft":true}]' > "$TMP/epicotherdraft/pulls.json"
run epicotherdraft "epic: the feature" "$EPIC_BODY"
check "another issue's draft does not refuse the epic" out epicotherdraft "epic=true"

# With no AGENT_MAX_LOTS, the cap is DEFAULT_MAX_LOTS: six lots build, the seventh is over it.
fixture defcap
echo '[{"number":201},{"number":202},{"number":203},{"number":204},{"number":205},{"number":206},{"number":207}]' > "$TMP/defcap/sub_issues.json"
DEFCAP=()
for n in 201 202 203 204 205 206 207; do DEFCAP+=("$n:$(issue_json "$n" x "docs/c$n.md" none "$TESTS")"); done
issues defcap "${DEFCAP[@]}"
run defcap "epic: default cap" $'## Tasks\n- [ ] #201\n- [ ] #202\n- [ ] #203\n- [ ] #204\n- [ ] #205\n- [ ] #206\n- [ ] #207\n'
check "with no AGENT_MAX_LOTS, six lots build" out defcap "lots=201 202 203 204 205 206"
check "…and the seventh is over the default cap of 6" skipped defcap 207 "over the cap of 6"

fixture badcap
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/badcap/"
run badcap "epic: the feature" "$EPIC_BODY" AGENT_MAX_LOTS=many
check "a malformed AGENT_MAX_LOTS is refused" refused badcap

check "no title reaches the plan the model reads" bash -c "! grep -q '\"title\"' '$TMP/epic/plan/plan.json'"
check "…a skipped lot is its number and reason only" python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if all(set(s)=={"issue","reason"} for s in p["skipped"]) else 1)' "$TMP/epic/plan/plan.json"

# The cap and the clash order follow the epic's checklist, not issue numbers.
fixture ranked
echo '[{"number":10},{"number":100},{"number":130},{"number":131}]' > "$TMP/ranked/sub_issues.json"
issues ranked "10:$(issue_json 10 'x' 'docs/r10.md' none "$TESTS")" "100:$(issue_json 100 'x' 'docs/r100.md' none "$TESTS")" \
    "130:$(issue_json 130 'x' 'docs/r130.md' none "$TESTS")" "131:$(issue_json 131 'x' 'docs/r131.md' none "$TESTS")"
run ranked "epic: ranked" $'## Tasks\n- [ ] #100\n- [ ] #10\n- [ ] #131\n- [ ] #130\n' AGENT_MAX_LOTS=1
check "AGENT_MAX_LOTS keeps the first lot of the checklist, not the lowest number" out ranked "lots=100"
check "…and marks the later one over the cap" skipped ranked 10 "over the cap of 1"
fixture rankedclash
cp "$TMP/ranked/sub_issues.json" "$TMP/rankedclash/"
issues rankedclash "10:$(issue_json 10 'x' 'docs/r10.md' none "$TESTS")" "100:$(issue_json 100 'x' 'docs/r100.md' none "$TESTS")" \
    "130:$(issue_json 130 'x' 'docs/same.md' none "$TESTS")" "131:$(issue_json 131 'x' 'docs/same.md' none "$TESTS")"
run rankedclash "epic: ranked" $'## Tasks\n- [ ] #100\n- [ ] #10\n- [ ] #131\n- [ ] #130\n'
check "of two lots owning one path, the epic is refused" refused rankedclash
check "…naming the later lot in the checklist as the one that clashes" \
    grep -q '^problem=.*lot #130 owns `docs/same.md`, which lot #131 also owns' "$TMP/rankedclash.out"
run ranked "epic: ranked" $'## Tasks\n- [ ] #10\n- [ ] #100\n' AGENT_MAX_LOTS=1
check "…while a checklist in number order still keeps the first" out ranked "lots=10"

# git cannot hold a file and a directory at one path: that is a clash too.
fixture filedir
echo '[{"number":140},{"number":141},{"number":142},{"number":143},{"number":144}]' > "$TMP/filedir/sub_issues.json"
issues filedir "140:$(issue_json 140 'x' 'src/generated' none "$TESTS")" \
    "141:$(issue_json 141 'x' 'src/generated/' none "$TESTS")" \
    "142:$(issue_json 142 'x' 'src/generated/item.ts' none "$TESTS")" \
    "143:$(issue_json 143 'x' 'src/gen' none "$TESTS")" "144:$(issue_json 144 'x' 'src/genx/' none "$TESTS")"
run filedir "epic: filedir" $'## Tasks\n- [ ] #140\n- [ ] #141\n' AGENT_MAX_LOTS=9
check "a file and a directory at one path clash: the epic is refused" \
    grep -q '^problem=.*lot #141 owns `src/generated/`, which lot #140 also owns' "$TMP/filedir.out"
run filedir "epic: filedir" $'## Tasks\n- [ ] #140\n- [ ] #142\n' AGENT_MAX_LOTS=9
check "…as do a file and a path beneath it" \
    grep -q '^problem=.*lot #142 owns `src/generated/item.ts`, which lot #140 also owns' "$TMP/filedir.out"
run filedir "epic: filedir" $'## Tasks\n- [ ] #140\n- [ ] #143\n- [ ] #144\n' AGENT_MAX_LOTS=9
check "…while \`src/gen\` beside \`src/generated\` and \`src/genx/\` all build" out filedir "lots=140 143 144"
fixture filedir2
echo '[{"number":143},{"number":141}]' > "$TMP/filedir2/sub_issues.json"
cp "$TMP/filedir/issues.json" "$TMP/filedir2/"
run filedir2 "epic: filedir" $'## Tasks\n- [ ] #143\n- [ ] #141\n'
check "\`src/gen\` beside \`src/generated/\` both build" out filedir2 "lots=143 141"

# A sub-issue in another repository keeps its repository: its #5 is not ours.
fixture foreign
echo '[{"number":5,"repository_url":"https://api.github.com/repos/other/repo"},{"number":5}]' > "$TMP/foreign/sub_issues.json"
issues foreign "5:$(issue_json 5 'x' 'docs/f5.md' none "$TESTS")"
run foreign "epic: foreign" $'## Tasks\n- [ ] #5\n'
check "a local #5 beside a foreign #5 is built" out foreign "lots=5"
check "…and the foreign one is skipped under its own repository" python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if p["skipped"]==[{"issue":5,"repo":"other/repo","reason":"in another repository"}] else 1)' "$TMP/foreign/plan/plan.json"

# The label authorised the epic's Tasks as the event carried them: a sub-issue
# attached afterwards is not built, nor one from another repository whose
# number means something else here.
fixture scoped
echo '[{"number":10},{"number":12},{"number":40},{"number":41,"repository_url":"https://api.github.com/repos/other/repo"}]' \
    > "$TMP/scoped/sub_issues.json"
cp "$TMP/epic/issues.json" "$TMP/scoped/"
python3 -I - "$TMP/scoped/issues.json" "$(issue_json 40 'feat: late' 'docs/late.md' none "$TESTS")" "$(issue_json 41 'feat: there' 'docs/there.md' none "$TESTS")" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
data["40"] = json.loads(sys.argv[2]); data["41"] = json.loads(sys.argv[3])
json.dump(data, open(sys.argv[1], "w"))
PY
run scoped "epic: scoped" $'## Tasks\n- [ ] #10 A\n- [ ] #12 C\n- [ ] #41 there\n- [ ] #77 nowhere\n'
check "the lots are the sub-issues the epic's Tasks named when labelled" out scoped "lots=10 12"
check "a sub-issue attached after the label is skipped" skipped scoped 40 "not listed in the epic when it was labelled"
check "a sub-issue in another repository is skipped" skipped scoped 41 "in another repository"
check "a Tasks line that is not a sub-issue is skipped" skipped scoped 77 "not a sub-issue of the epic"
# A lot skipped before decide() ever saw it is still a lot of this epic, due
# to be built by a later run: its Owns are reserved against a claim like any
# other skipped lot's. A Tasks line naming an issue GitHub does not return
# (#77 here) reserves nothing.
check "…and the sub-issue attached after the label reserves its Owns against a claim" \
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if [40,"exact","docs/late.md"] in d["reserved"] else 1)' "$TMP/scoped/plan/claims-deny.json"
check "…while a Tasks line naming no issue GitHub returns reserves nothing" \
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(1 if any(r[0]==77 for r in d["reserved"]) else 0)' "$TMP/scoped/plan/claims-deny.json"
check "…and the plan the model reads carries none of it" bash -c "! grep -q 'docs/late.md' '$TMP/scoped/plan/plan.json'"

# A closed lot of the epic satisfies the lots it blocks.
fixture closedchild
echo '[{"number":18},{"number":50}]' > "$TMP/closedchild/sub_issues.json"
cp "$TMP/epic/issues.json" "$TMP/closedchild/"
python3 -I - "$TMP/closedchild/issues.json" "$(issue_json 50 'feat: after' 'docs/after.md' '#18' "$TESTS")" <<'PY'
import json, sys
data = json.load(open(sys.argv[1])); data["50"] = json.loads(sys.argv[2])
json.dump(data, open(sys.argv[1], "w"))
PY
run closedchild "epic: closed" $'## Tasks\n- [ ] #18 I\n- [ ] #50 after\n'
check "a lot blocked by a closed lot of the same epic is built" out closedchild "lots=50"
check "…in wave 1" wave closedchild 50 1

# A blocker closed as not planned or as a duplicate did not do the work.
fixture notdone
echo '[{"number":60},{"number":61}]' > "$TMP/notdone/sub_issues.json"
cp "$TMP/epic/issues.json" "$TMP/notdone/"
python3 -I - "$TMP/notdone/issues.json" "$(issue_json 60 'feat: a' 'docs/a60.md' '#97' "$TESTS")" "$(issue_json 61 'feat: b' 'docs/b61.md' '#96' "$TESTS")" <<'PY'
import json, sys
data = json.load(open(sys.argv[1])); data["60"] = json.loads(sys.argv[2]); data["61"] = json.loads(sys.argv[3])
json.dump(data, open(sys.argv[1], "w"))
PY
run notdone "epic: not done" $'## Tasks\n- [ ] #60 a\n- [ ] #61 b\n'
check "a blocker closed as not planned does not satisfy" bash -c "grep -q 'blocked by #97, closed without being completed' '$TMP/notdone.out'"
check "…nor one closed as a duplicate" bash -c "grep -q 'blocked by #96, closed without being completed' '$TMP/notdone.out'"

# An Owns entry is a literal file or a directory ending in `/`; anything
# else is refused before any spend, as is an entry covering a registry file.
fixture grammar
echo '[{"number":70},{"number":71},{"number":72},{"number":73},{"number":74},{"number":75},{"number":76},{"number":77},{"number":78},{"number":79},{"number":69}]' > "$TMP/grammar/sub_issues.json"
python3 -I - "$TMP/grammar/issues.json" \
    "$(issue_json 70 'x' 'src/*.ts' none "$TESTS")" \
    "$(issue_json 71 'x' 'pkg/existing' none "$TESTS")" \
    "$(issue_json 72 'x' 'src/' none "$TESTS")" \
    "$(issue_json 73 'x' 'docs/ok.md' none "$TESTS")" \
    "$(issue_json 74 'x' 'docs/ok.md' '#74' "$TESTS")" \
    "$(issue_json 75 'x' 'docs/other.md' none "$TESTS")" \
    "$(issue_json 76 'x' 'pkg/api/' none "$TESTS")" \
    "$(issue_json 77 'x' 'docs//double.md' none "$TESTS")" \
    "$(issue_json 78 'x' './docs/dot.md' none "$TESTS")" \
    "$(issue_json 79 'x' 'pkg/api/routes.go' none "$TESTS")" \
    "$(issue_json 69 'x' 'docs/trailing//' none "$TESTS")" <<'PY'
import json, sys
data = {}
for raw in sys.argv[2:]:
    issue = json.loads(raw); data[str(issue["number"])] = issue
data["75"]["body"] = data["75"]["body"].replace("- `docs/other.md`", "- `docs/other.md` — the table")
json.dump(data, open(sys.argv[1], "w"))
PY
run grammar "epic: grammar" $'## Tasks\n- [ ] #70\n- [ ] #71\n- [ ] #72\n- [ ] #73\n- [ ] #75\n- [ ] #76\n- [ ] #77\n- [ ] #78\n- [ ] #79\n- [ ] #69\n'
check "a glob in Owns: skipped" skipped grammar 70 "is a glob"
check "a directory named without its trailing /: skipped" skipped grammar 71 "without its trailing"
check "a directory holding an integrator path is ownable" wave grammar 72 1
check "an annotated Owns bullet: skipped" skipped grammar 75 "whitespace or an annotation"
check "a literal file is owned" out grammar "lots=72 73 76"
check "an empty path component: skipped" skipped grammar 77 "empty or \`.\` component"
check "a \`.\` path component: skipped" skipped grammar 78 "empty or \`.\` component"
check "an entry ending in //: skipped" skipped grammar 69 "empty or \`.\` component"
check "an entry that is a registry file: skipped" skipped grammar 79 "names a registry file, which is the integrator's"
fixture selfref
echo '[{"number":74}]' > "$TMP/selfref/sub_issues.json"
cp "$TMP/grammar/issues.json" "$TMP/selfref/"
run selfref "epic: self" $'## Tasks\n- [ ] #74\n'
check "a lot naming itself in Blocked by is built, not a cycle" out selfref "lots=74"

# A blocker may be a pull request — satisfied once merged — or a number that
# is nothing, which GitHub answers with a NOT_FOUND error on that alias alone.
fixture blockers
echo '[{"number":80},{"number":81},{"number":82}]' > "$TMP/blockers/sub_issues.json"
python3 -I - "$TMP/blockers/issues.json" \
    "$(issue_json 80 'x' 'docs/p80.md' '#90' "$TESTS")" \
    "$(issue_json 81 'x' 'docs/p81.md' '#91' "$TESTS")" \
    "$(issue_json 82 'x' 'docs/p82.md' '#999' "$TESTS")" <<'PY'
import json, sys
data = {}
for raw in sys.argv[2:]:
    issue = json.loads(raw); data[str(issue["number"])] = issue
data["90"] = {"__typename": "PullRequest", "number": 90, "state": "MERGED"}
data["91"] = {"__typename": "PullRequest", "number": 91, "state": "OPEN"}
json.dump(data, open(sys.argv[1], "w"))
PY
run blockers "epic: blockers" $'## Tasks\n- [ ] #80\n- [ ] #81\n- [ ] #82\n'
check "a merged pull request satisfies a blocker" out blockers "lots=80"
check "an open pull request does not" skipped blockers 81 "blocked by #91, a pull request not merged"
check "a blocker that does not exist skips, and does not refuse the epic" skipped blockers 82 "blocked by #999, which does not exist"
for shape in repository nested; do
    fixture "gq$shape"
    cp "$TMP/blockers/sub_issues.json" "$TMP/blockers/issues.json" "$TMP/gq$shape/"
    echo "\"$shape\"" > "$TMP/gq$shape/graphql_error.json"
    run "gq$shape" "epic: blockers" $'## Tasks\n- [ ] #80\n- [ ] #81\n- [ ] #82\n'
    check "a $shape-level NOT_FOUND refuses rather than reading data as missing" \
        bash -c "grep -qx 1 '$TMP/gq$shape.rc' && grep -q 'could not be read from GitHub' '$TMP/gq$shape.out'"
done

# What the label authorised is the last `agent:go` a user applied: a later
# label of another name, or a later agent:go by a bot, moves nothing. A lot
# edited between the human's label and those events was edited after it.
fixture labels
echo '[{"number":110},{"number":111},{"number":112},{"number":113},{"number":114},{"number":115}]' > "$TMP/labels/sub_issues.json"
python3 -I - "$TMP/labels" \
    "$(issue_json 110 'x' 'docs/l110.md' none "$TESTS" OPEN User 2026-09-29T11:00:00Z)" \
    "$(issue_json 111 'x' 'docs/l111.md' none "$TESTS" OPEN User 2026-09-29T09:00:00Z)" \
    "$(issue_json 112 'x' 'docs/l112.md' none "$TESTS")" \
    "$(issue_json 113 'x' 'docs/l113.md' none "$TESTS")" \
    "$(issue_json 114 'x' 'docs/l114.md' none "$TESTS")" \
    "$(issue_json 115 'x' 'docs/l115.md' 'resolve o/r#12 first' "$TESTS")" <<'PY'
import json, os, sys
fix = sys.argv[1]
ev = lambda t, name, actor: {"createdAt": t, "label": {"name": name}, "actor": {"__typename": actor}}
nodes = [ev("2026-09-29T10:00:00Z", "agent:go", "User"), ev("2026-09-29T12:00:00Z", "agent:runtime:claude", "User"),
         ev("2026-09-29T13:00:00Z", "agent:go", "Bot")]
json.dump({"data": {"repository": {"issue": {"timelineItems": {"nodes": nodes}}}}}, open(os.path.join(fix, "timeline.json"), "w"))
data = {}
for raw in sys.argv[2:]:
    issue = json.loads(raw); data[str(issue["number"])] = issue
pr = lambda state, head: {"number": 500, "state": state, "headRefName": head}
data["112"]["closedByPullRequestsReferences"] = {"nodes": [pr("OPEN", "agent/issue-999-1")]}
data["113"]["closedByPullRequestsReferences"] = {"nodes": [pr("OPEN", "feature/x")]}
data["114"]["closedByPullRequestsReferences"] = {"nodes": [pr("MERGED", "agent/issue-114-1")]}
json.dump(data, open(os.path.join(fix, "issues.json"), "w"))
PY
run labels "epic: labels" $'## Tasks\n- [ ] #110\n- [ ] #111\n- [ ] #112\n- [ ] #113\n- [ ] #114\n- [ ] #115\n' AGENT_MAX_LOTS=9
check "a later label of another name and a later agent:go by a bot move nothing: edited after the user's label, skipped" \
    skipped labels 110 "edited after the epic was labelled"
check "…while a lot edited before that label is built" wave labels 111 1
check "an open agent pull request found only by its closing reference, whatever its head: skipped" skipped labels 112 "already open"
check "…an open pull request that is not the lane's does not skip" wave labels 113 1
check "…nor a merged agent pull request" wave labels 114 1
check "a cross-repository reference in Blocked by is read as a decision, not a lot" \
    skipped labels 115 "blocked by an open decision: resolve o/r#12 first"

# Exclusivity and the registry list compare paths as the boundary does, by
# NFKC then casefold: on a case-insensitive clone `src/A.ts` is `src/a.ts`.
fixture folded
echo '[{"number":120},{"number":121},{"number":122},{"number":123},{"number":124}]' > "$TMP/folded/sub_issues.json"
issues folded \
    "120:$(issue_json 120 'x' 'src/a.ts' none "$TESTS")" \
    "121:$(issue_json 121 'x' 'src/A.ts' none "$TESTS")" \
    "122:$(issue_json 122 'x' 'src/Index.ts' none "$TESTS")" \
    "123:$(issue_json 123 'x' 'src/c.ts' none "$TESTS")" \
    "124:$(issue_json 124 'x' 'src/ca.ts' none "$TESTS")"
run folded "epic: folded" $'## Tasks\n- [ ] #120\n- [ ] #121\n' AGENT_MAX_LOTS=9
check "two lots owning one path in different case: the epic is refused" \
    grep -q '^problem=.*lot #121 owns `src/A.ts`, which lot #120 also owns' "$TMP/folded.out"
run folded "epic: folded" $'## Tasks\n- [ ] #120\n- [ ] #122\n- [ ] #123\n- [ ] #124\n' AGENT_MAX_LOTS=9
check "a lot owning a registry file in different case: skipped" skipped folded 122 "names a registry file"
check "…while distinct paths all build" out folded "lots=120 123 124"

# The open pull requests are read to the last page, for the cap and per lot.
pages() {  # <dir> <page-2 head>...: a full first page with one agent head, then the rest
    python3 -I - "$@" <<'PY'
import json, os, sys
first = [{"head": {"ref": "agent/issue-3-1"}}] + [{"head": {"ref": "feature/%d" % i}} for i in range(99)]
json.dump([first, [{"head": {"ref": h}} for h in sys.argv[2:]]], open(os.path.join(sys.argv[1], "pulls_pages.json"), "w"))
PY
}
fixture ordpaged
pages "$TMP/ordpaged" agent/issue-4-1
run ordpaged "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "an agent pull request on the second page counts toward the open-PR cap" refused ordpaged
check "…having read that page" asked ordpaged "page=2"
fixture epicpaged
pages "$TMP/epicpaged" agent/issue-111-7
cp "$TMP/labels/sub_issues.json" "$TMP/labels/issues.json" "$TMP/labels/timeline.json" "$TMP/epicpaged/"
run epicpaged "epic: labels" $'## Tasks\n- [ ] #111\n- [ ] #113\n' AGENT_MAX_OPEN_PRS=5
check "a lot whose agent pull request is on the second page is skipped" skipped epicpaged 111 "already open"
check "…while the others build" out epicpaged "lots=113"

# The sub-issue API failing is not an answer, a 404 included: only a list is.
fixture sub404
touch "$TMP/sub404/sub_issues_404"
run sub404 "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "a sub-issue read answering 404 refuses, it does not read as no sub-issues" refused sub404
check "…naming it" grep -q "sub-issues could not be read" "$TMP/sub404.out"
fixture sub200
echo '[]' > "$TMP/sub200/sub_issues.json"
run sub200 "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "a sub-issue read answering an empty list is not an epic" out sub200 "epic=false"
fixture apierror
echo '"error"' > "$TMP/apierror/sub_issues.json"
run apierror "fix: a bug" $'Fix it.\n\n## Tests to land\n- a case\n'
check "a sub-issue read that errors refuses, it does not guess single" refused apierror
fixture hung
touch "$TMP/hung/hang"
run hung "epic: slow" "$EPIC_BODY" GH_TIMEOUT_S=1
check "a sub-issue read that times out refuses with a problem, not a traceback" refused hung
check "…naming it" grep -q "did not answer (TimeoutExpired)" "$TMP/hung.out"

# --- detection without sub-issues --------------------------------------------
fixture titled
issues titled "10:$(issue_json 10 'feat: A' 'src/a/' none "$TESTS")"
run titled "epic: by title" $'## Tasks\n- [ ] #10 A — agent-ready\n'
check "no sub-issues: an \`epic:\` title with Tasks references is an epic" out titled "epic=true"
check "…building its referenced lots" out titled "lots=10"

# A human lot's raw Owns, read for the widest thing each could mean, since
# owns_problem never ran on them.
fixture denyshape
issues denyshape \
    "10:$(issue_json 10 'feat: A' 'src/a.ts' none "$TESTS")" \
    "11:$(issue_json 11 'feat: B' 'src/features/plan/*,src/features/plan2,docs/x.md — the table,docs/dir/,/abs/x,../up/x,a/**/b.ts' none "$TESTS")"
run denyshape "epic: shapes" $'## Tasks\n- [ ] #10 A — agent-ready\n- [ ] #11 B — human\n'
check "deny shapes: the epic builds its one ready lot" out denyshape "lots=10"
check "deny shapes: each raw entry reserves the widest thing it could mean, and nothing unsafe" \
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); want=[[11,"prefix","src/features/plan/"],[11,"exact","src/features/plan2"],[11,"prefix","src/features/plan2/"],[11,"prefix","docs/"],[11,"prefix","docs/dir/"],[11,"exact","abs/x"],[11,"prefix","abs/x/"],[11,"prefix","a/"]]; print(d["reserved"]); sys.exit(0 if d["reserved"]==want else 1)' \
    "$TMP/denyshape/plan/claims-deny.json"

# denyfixture <name> <owns...>: a ready lot #10 and a human lot #11 owning
# exactly these raw bullets, written to issues.json by hand since an entry may
# carry a comma.
denyfixture() {
    local name=$1; shift
    fixture "$name"
    python3 -I - "$TMP/$name/issues.json" "$TESTS" "$@" <<'PY'
import json, sys
path, tests, owns = sys.argv[1], sys.argv[2], sys.argv[3:]
def issue(n, entries):
    body = ("## English\n\n### Owns\n" + "".join("- `%s`\n" % e for e in entries)
            + "\n### Blocked by\n- none\n" + tests)
    return {"number": n, "title": "x", "body": body, "state": "OPEN", "stateReason": None,
            "createdAt": "2026-09-20T00:00:00Z", "lastEditedAt": None,
            "author": {"__typename": "User"}, "closedByPullRequestsReferences": {"nodes": []}}
json.dump({"10": issue(10, ["src/a.ts"]), "11": issue(11, owns)}, open(path, "w"))
PY
    run "$name" "epic: shapes" $'## Tasks\n- [ ] #10 A — agent-ready\n- [ ] #11 B — human\n'
}
denyfixture denyshapes2 'src/plan*.ts' 'docs/e?.md' 'src/{a,b}.ts' './docs/e.md' \
    '"docs/e.md"' '[docs/e.md](docs/e.md)' '/docs/e.md' 'docs//e.md'
check "deny shapes: a cut entry reserves up to its last slash; ./, / and // are normalised; quoted or linked reserves all" \
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); want=[[11,"prefix","src/"],[11,"prefix","docs/"],[11,"prefix","src/"],[11,"exact","docs/e.md"],[11,"prefix","docs/e.md/"],[11,"prefix",""],[11,"prefix",""],[11,"exact","docs/e.md"],[11,"prefix","docs/e.md/"],[11,"exact","docs/e.md"],[11,"prefix","docs/e.md/"]]; print(d["reserved"]); sys.exit(0 if d["reserved"]==want else 1)' \
    "$TMP/denyshapes2/plan/claims-deny.json"
denyfixture denystar '*'
check "deny shapes: an entry that reduces to nothing reserves the empty prefix" \
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d["reserved"]==[[11,"prefix",""]] else 1)' \
    "$TMP/denystar/plan/claims-deny.json"
denyfixture denyglobonly 'src/plan*.ts'

# An integrator entry may be a directory ending in `/`, the integrator's whole:
# a lot owning a path inside it is skipped, as one naming a registry file is.
fixture integdir
echo '[{"number":150},{"number":151},{"number":152}]' > "$TMP/integdir/sub_issues.json"
issues integdir "150:$(issue_json 150 'x' 'src/gen/x.ts' none "$TESTS")" \
    "151:$(issue_json 151 'x' 'src/Gen/sub/' none "$TESTS")" "152:$(issue_json 152 'x' 'src/generated.ts' none "$TESTS")"
run integdir "epic: integrator dir" $'## Tasks\n- [ ] #150\n- [ ] #151\n- [ ] #152\n'
check "a lot owning a path inside an integrator directory: skipped" skipped integdir 150 "inside an integrator directory"
check "…compared by fold, as a case-insensitive clone would" skipped integdir 151 "inside an integrator directory"
check "…while a path that merely starts with its name builds" out integdir "lots=152"

# --- refusals before any spend -------------------------------------------------
fixture router
cp "$TMP/epic/sub_issues.json" "$TMP/router/"
run router "epic: the feature" "$EPIC_BODY" RUNTIME=openrouter
check "an epic under agent:runtime:openrouter is refused" refused router
check "…before any lot is read" bash -c "! grep -q graphql '$TMP/router/calls.log'"

fixture busy
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/busy/"
echo '[{"head":{"ref":"agent/issue-3-1"}},{"head":{"ref":"agent/issue-4-1"}}]' > "$TMP/busy/pulls.json"
run busy "epic: the feature" "$EPIC_BODY"
check "the open-PR cap is checked before spend" refused busy
check "…naming the count" grep -q "2 agent pull requests are already open" "$TMP/busy.out"
run busy "epic: the feature" "$EPIC_BODY" AGENT_MAX_OPEN_PRS=3
check "AGENT_MAX_OPEN_PRS raises that cap" out busy "epic=true"

fixture nearepic
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/nearepic/"
run nearepic "epic: the feature" "$EPIC_BODY"$'\n### Reproduction\nRun x.\n'
check "a near-miss reproduction heading on the epic refuses the run" refused nearepic
check "…before any lot is read" bash -c "! grep -q graphql '$TMP/nearepic/calls.log'"

# A bilingual body mirrors the English `## Reproduction` as `### Reproduction`
# under its French heading (AGENTS.md step 9 writes `## 🇫🇷 Français`): the
# French block is not read for a near miss beside an English `## Reproduction`
# with content, which still decides the RED run; beside none, or an empty one,
# it is a near miss. route's awk reads it the same way
# (agent-regressions.test.py holds the two together).
FRENCH_REPRO=$'\n## 🇫🇷 Français\n\n### Reproduction\nLancer x.\n'
frenchlot() {  # <name> <extra sections of lot #40> [script]
    fixture "$1"
    echo '[{"number":40}]' > "$TMP/$1/sub_issues.json"
    issues "$1" "40:$(issue_json 40 'fix: Q' 'docs/q.md' none "$TESTS$2")"
    UNDER="${3-$SCRIPT}" run "$1" "epic: the feature" $'## Tasks\n- [ ] #40 Q — agent-ready\n'
}
frenchlot frenchlot "$REPRO$FRENCH_REPRO"
check "a lot mirroring its ## Reproduction in the French block is built" out frenchlot "lots=40"
check "…and still owes the RED run its English heading asks" out frenchlot "red_lots=40"
frenchlot frenchplain "$REPRO"$'\n## Français\n\n### Reproduction\nLancer x.\n'
check "…and so does one under a plain \`## Français\` heading" out frenchplain "red_lots=40"
frenchlot frenchenglish "$REPRO"$'\n## French\n\n### Reproduction\nRun x.\n'
check "…or \`## French\`" out frenchenglish "red_lots=40"
frenchlot frenchdeep "$REPRO"$'\n### Français\n\n### Reproduction\nLancer x.\n'
check "a French heading that is not at level 2 is no block: its reproduction is a near miss" refused frenchdeep
frenchlot frenchnear "$TESTS"$'\n## Reproduction steps\nRun x.\n'"$FRENCH_REPRO"
check "a malformed English heading beside a French one still refuses its lot" refused frenchnear
check "…naming the heading" grep -q "#40 .*not exactly \`## Reproduction\`" "$TMP/frenchnear.out"
frenchlot frenchafter "$REPRO$FRENCH_REPRO"$'\n## Notes\n\n### Repro\nRun x.\n'
check "the French block ends at the next ## heading: a near miss past it refuses" refused frenchafter
frenchlot frenchalone "$FRENCH_REPRO"
check "a French reproduction heading with no English one is a near miss, refused" refused frenchalone
check "…naming the heading" grep -q "#40 .*not exactly \`## Reproduction\`" "$TMP/frenchalone.out"
frenchlot frenchempty $'\n## Reproduction\n'"$FRENCH_REPRO"
check "an empty English ## Reproduction does not excuse the French one: a near miss" \
    bash -c "grep -qx 1 '$TMP/frenchempty.rc' && grep -q 'not exactly' '$TMP/frenchempty.out'"
fixture frenchepic
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/frenchepic/"
run frenchepic "epic: the feature" "$EPIC_BODY$FRENCH_REPRO"
check "a French ### Reproduction alone on the epic is a near miss, refusing the run" refused frenchepic
check "…before any lot is read" bash -c "! grep -q graphql '$TMP/frenchepic/calls.log'"

# An epic's body is a plan and owes no RED run of its own: an exact
# `## Reproduction` on it would be read by nothing, so it is refused, and the
# problem says where it belongs. The allow case is the `epic` fixture above —
# no Reproduction on the epic, an exact one on lot #12, which is in red_lots.
fixture reproepic
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/reproepic/"
run reproepic "epic: the feature" "$EPIC_BODY"$'\n## Reproduction\nRun x.\n'
check "an exact reproduction heading on the epic refuses the run" refused reproepic
check "…saying it belongs in the lot it concerns" grep -q '^problem=.*belongs in the lot it concerns' "$TMP/reproepic.out"
check "…before any lot is read" bash -c "! grep -q graphql '$TMP/reproepic/calls.log'"
fixture fencedepic
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/fencedepic/"
run fencedepic "epic: the feature" "$EPIC_BODY"$'\n```md\n## Reproduction\n```\n'
check "a lot template quoting the heading in a fence is not the epic's own" out fencedepic "red_lots=12"

fixture cycle
echo '[{"number":30},{"number":31},{"number":32}]' > "$TMP/cycle/sub_issues.json"
issues cycle \
    "30:$(issue_json 30 'feat: P' 'docs/p.md' '#31' "$TESTS")" \
    "31:$(issue_json 31 'feat: Q' 'docs/q.md' '#32' "$TESTS")" \
    "32:$(issue_json 32 'feat: R' 'docs/r.md' '#30' "$TESTS")"
run cycle "epic: cyclic" $'## Tasks\n- [ ] #30 P\n- [ ] #31 Q\n- [ ] #32 R\n'
check "a cycle in Blocked by refuses the run" refused cycle
check "…and names it" grep -q "form a cycle" "$TMP/cycle.out"

fixture nothing
echo '[{"number":15},{"number":18}]' > "$TMP/nothing/sub_issues.json"
cp "$TMP/epic/issues.json" "$TMP/nothing/"
run nothing "epic: nothing ready" $'## Tasks\n- [ ] #15 F\n- [ ] #18 I\n'
check "zero buildable lots refuses the run" refused nothing
check "…naming why each was skipped" grep -q "#15 no \`## Tests to land\`" "$TMP/nothing.out"

fixture nolabel
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/nolabel/"
echo '{"data":{"repository":{"issue":{"timelineItems":{"nodes":[]}}}}}' > "$TMP/nolabel/timeline.json"
run nolabel "epic: the feature" "$EPIC_BODY"
check "no agent:go label event on the epic refuses the run" refused nolabel

fixture broken
cp "$TMP/epic/sub_issues.json" "$TMP/broken/"
echo '{"errors":[{"message":"boom"}]}' > "$TMP/broken/timeline.json"
run broken "epic: the feature" "$EPIC_BODY"
check "a GitHub read that fails refuses the run, it does not build a guess" refused broken

# --- lots: after the implementer ------------------------------------------------
echo "agent-plan-epic lots:"

# A checkout of main as `lots` has one: the boundary is not needed here, the
# integrator list is.
REPO="$TMP/repo"
mkdir -p "$REPO/.github" "$REPO/src"
printf '%s' "$INTEGRATOR_FIXTURE" > "$REPO/.github/agent-integrator-paths"
git -C "$REPO" init -q
for f in a b c; do printf '%s\n' "$f" > "$REPO/src/$f.ts"; done
printf 'index\n' > "$REPO/src/index.ts"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm base

# patch <file>... → the assembled diff of those files against the base.
patch() {
    local f
    for f in "$@"; do printf '%s2\n' "$f" > "$REPO/$f"; done
    git -C "$REPO" diff --binary -- "$@"
    git -C "$REPO" checkout -q -- "$@"
}

# lotcase <name> <assembled> [model body] — lot 10 owns a.ts, lot 11 the
# directory src/b/ and b.ts; #13 to #16 and other/repo#10 were skipped. Every
# case name is used once, so its directory starts empty. Env: EPIC_MD, route's
# epic.md (unset: none, so the epic is never closed); MODEL_OUTCOME (default
# success), STOP_REASON; NO_BODY=1 writes no pr-body.md; CLAIMS, when set, is
# written byte for byte to the agent's claims.txt; DENY, a deny-list file to put
# beside the plan, or `absent` (default: an empty one). The fake gh answers
# from $TMP/<name>.
lotcase() {
    local name=$1
    mkdir -p "$TMP/$name/epic" "$TMP/$name/agent"
    if [ -n "${EPIC_MD+x}" ]; then printf '%s' "$EPIC_MD" > "$TMP/$name/epic/epic.md"; fi
    cat > "$TMP/$name/epic/plan.json" <<'JSON'
{"epic": 1, "lots": [
  {"issue": 10, "owns": ["src/a.ts"]},
  {"issue": 11, "owns": ["src/b.ts", "src/b/"]}],
 "skipped": [{"issue": 13, "reason": "blocked by #98, which is open and not built in this run"},
  {"issue": 14, "reason": "blocked by an open decision: resolve o/r#12 first"},
  {"issue": 15, "reason": "blocked by an open decision: closes https://github.com/o/r/issues/5"},
  {"issue": 16, "reason": "blocked by an open decision: Closes #5 then <b>Fixes</b> #6"},
  {"issue": 10, "repo": "other/repo", "reason": "in another repository"}]}
JSON
    printf '%s\n' "$2" > "$TMP/$name/agent/agent.patch"
    [ -n "${NO_BODY:-}" ] || printf '%s' "${3:-$MODEL_BODY}" > "$TMP/$name/agent/pr-body.md"
    if [ "${DENY-}" = absent ]; then rm -f "$TMP/$name/epic/claims-deny.json"
    elif [ -n "${DENY-}" ]; then cp "$DENY" "$TMP/$name/epic/claims-deny.json"
    else printf '{"reserved": []}\n' > "$TMP/$name/epic/claims-deny.json"; fi
    if [ -n "${CLAIMS+set}" ]; then printf '%s' "$CLAIMS" > "$TMP/$name/agent/claims.txt"; fi
    lotrun "$name" "$SCRIPT"
}
# lotrun <name> <script>: run `lots` on the case's files, logs fresh.
lotrun() {
    : > "$TMP/$1/calls.log"; : > "$TMP/$1/asked.log"; : > "$TMP/$1.out"
    (cd "$REPO" && env -i PATH="$TMP/bin:$PATH" FIX="$TMP/$1" GH_REPO=o/r GITHUB_OUTPUT="$TMP/$1.out" \
        GITHUB_STEP_SUMMARY="$TMP/$1.summary" FINISHED="${FINISHED-true}" MODEL_OUTCOME="${MODEL_OUTCOME-success}" STOP_REASON="${STOP_REASON-}" \
        python3 -I "$2" lots "$TMP/$1/epic" "$TMP/$1/agent" "$TMP/$1/lots" >/dev/null 2>"$TMP/$1.err")
    echo $? > "$TMP/$1.rc"
}
body() { grep -qxF -- "$2" "$TMP/$1/lots/pr-body.md"; }
# closers <file>: the live closing phrases in a body, counted by a reader of
# its own — a verb, then any run of whitespace, `:`, markup, tags (raw or
# escaped) or HTML entities, then a reference — not by the script's regex.
closers() {
    python3 -I - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
sep = r"(?:\s|:|\\|[*_~`]|<[^<>\n]*>|&lt;[^<>&\n]*>|&#?[A-Za-z0-9]+;)*"
ref = r"(?:[\w.-]+/[\w.-]+)?#\d|GH-\d|https?://(?:www\.)?github\.com/[\w.-]+/[\w.-]+/(?:issues|pull)/\d"
print(len(re.findall(r"(?i)(?<![A-Za-z0-9])(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)(?=" + sep + "(?:" + ref + "))", text)))
PY
}
# live <name> <n> [dir]: exactly n live closing phrases in the body.
live() { [ "$(closers "$TMP/$1/${3:-lots}/pr-body.md")" = "$2" ]; }
MODEL_BODY=$'Body. Fixes #3, closes: o/r#4, RESOLVED https://github.com/o/r/issues/5 and fixed #6.\nA fix for #7 stays prose. _Closes #8_, **Closes** #9, `Fixes` #10, ~~Resolves~~: #11.\nEntities: Closes&#32;#12, Closes&nbsp;#13, Fixes&#x20;#14, Resolves&#160;#15. Markup: <b>Closes</b> #16, **Fixes**: #17.\nForms: Fixes GH-18, Closes https://www.github.com/o/r/issues/19, Fixes \\#20, Fixes\\: #21. See GH-22 for context.\nAnd this fixes the layout bug.\n'
# lane_first <name>: the body opens with the lane's whole block, then `---`,
# then the model's text — so nothing the model writes can swallow it.
lane_first() {
    python3 -I - "$TMP/$1/lots/pr-body.md" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
lane, sep, model = text.partition("\n---\n")
want = ["**Epic #1, as the lane recorded it** (composed by `.github/agent-plan-epic`, not by the model):",
        "Closes #10", "Closes #11", "- #13 — blocked by #98, which is open and not built in this run",
        "- #15 — blocked by an open decision: refs https://github.com/o/r/issues/5"]
sys.exit(0 if sep and model.strip() and all(w in lane.split("\n") for w in want) and "Body" not in lane else 1)
PY
}

lotcase clean "$(patch src/a.ts src/b.ts)"
check "every path owned by a built lot passes" grep -qx 0 "$TMP/clean.rc"
check "the model's own text is carried" grep -q "^Body\\." "$TMP/clean/lots/pr-body.md"
check "the body opens with the lane's whole block, before the model's text" lane_first clean
check "a lot the patch touches in its own paths is closed by the PR" body clean "Closes #10"
check "…both of them" body clean "Closes #11"
check "with no labelled epic body to read, the epic is referenced, not closed" body clean "Refs #1 — the epic's body as it was labelled did not reach this job, so the epic is not closed by this pull request"
check "the only live closers are the lane's two lot lines" live clean 2
check "the skipped lots are listed with their reasons" body clean "- #13 — blocked by #98, which is open and not built in this run"
check "a skip reason's cross-repository closing phrase is neutralised" body clean "- #14 — blocked by an open decision: refs o/r#12 first"
check "…and its closing URL" body clean "- #15 — blocked by an open decision: refs https://github.com/o/r/issues/5"
check "…and a plain \`Closes #5\` or a tagged verb in it" body clean "- #16 — blocked by an open decision: refs #5 then &lt;b>refs&lt;/b> #6"
check "a foreign skipped sub-issue is shown under its own repository" body clean "- other/repo#10 — in another repository"
check "…never as a local number beside the local lot it shares" bash -c "! grep -q '^- #10 ' '$TMP/clean/lots/pr-body.md' && [ \$(grep -c '^Closes #10\$' '$TMP/clean/lots/pr-body.md') = 1 ]"
check "the model's closing keywords are neutralised, as references" grep -q "Body. refs #3, refs: o/r#4, refs https://github.com/o/r/issues/5 and refs #6." "$TMP/clean/lots/pr-body.md"
check "…wrapped in emphasis or code as well" grep -qF '_refs #8_, **refs** #9, `refs` #10, ~~refs~~: #11.' "$TMP/clean/lots/pr-body.md"
check "…with an HTML entity for the space" grep -qF 'Entities: refs&#32;#12, refs&nbsp;#13, refs&#x20;#14, refs&#160;#15.' "$TMP/clean/lots/pr-body.md"
check "…inside a tag, or bold before a colon" grep -qF 'Markup: &lt;b>refs&lt;/b> #16, **refs**: #17.' "$TMP/clean/lots/pr-body.md"
check "…and prose that is not a closing phrase is left alone" grep -q "A fix for #7 stays prose." "$TMP/clean/lots/pr-body.md"
check "…nor a verb with no reference after it" grep -qx "And this fixes the layout bug." "$TMP/clean/lots/pr-body.md"
check "…nor a GH-n reference with no verb before it" grep -qF "See GH-22 for context." "$TMP/clean/lots/pr-body.md"
check "the job summary names what closes and what the epic does" \
    grep -qF "Closed by the PR: #10, #11. Not closed: none. The epic: left open (the epic's body as it was labelled did not reach this job)." "$TMP/clean.summary"

# A partial epic says so first: a lot the epic lists that this PR does not
# build — skipped for any reason, or never touched — is named at the top.
check "a partial epic opens with the lane's caution" bash -c "[ \"\$(head -1 '$TMP/clean/lots/pr-body.md')\" = '> [!CAUTION]' ]"
check "…naming each lot not built here with its reason, neutralised" \
    grep -qF '> **Partial epic:** #13 (blocked by #98, which is open and not built in this run), #14 (blocked by an open decision: refs o/r#12 first)' "$TMP/clean/lots/pr-body.md"
check "…and saying to check the PR stands on its own" grep -qF 'Check that this pull request stands on its own before merging.' "$TMP/clean/lots/pr-body.md"
check "…before the closing lines" python3 -I -c 'import sys; t=open(sys.argv[1]).read(); sys.exit(0 if t.index("[!CAUTION]") < t.index("Closes #10") else 1)' "$TMP/clean/lots/pr-body.md"

# Under CommonMark a trailing unclosed `<!--` or code fence swallows what
# follows it, so the model's text goes after the lane's block, never before.
lotcase comment "$(patch src/a.ts src/b.ts)" $'Body.\n\n**Epic #1** Closes #99\n\n<!--\n'
check "a trailing unclosed HTML comment in the model's body leaves the lane's block first and whole" lane_first comment
lotcase fence "$(patch src/a.ts src/b.ts)" $'Body.\n\n```\n'
check "…and so does a trailing unclosed code fence" lane_first fence
BIG=$(python3 -I -c 'print("Body. " + "x" * 100000)')
lotcase big "$(patch src/a.ts src/b.ts)" "$BIG"
check "an oversize model body is cut so the whole body stays under the cap" \
    python3 -I -c 'import sys; sys.exit(0 if len(open(sys.argv[1], encoding="utf-8").read()) <= 60000 else 1)' "$TMP/big/lots/pr-body.md"
check "…with the lane's block whole" lane_first big
check "…and the cut said" grep -q "cut here by the lane" "$TMP/big/lots/pr-body.md"
check "a body under the cap is not cut" bash -c "! grep -q 'cut here by the lane' '$TMP/clean/lots/pr-body.md'"
# publish neutralises the body again before `gh pr create`, and every `<`
# grows by three and every mention by one: the cap is measured on the
# neutralised text, or a body under it here is over GitHub's 65536 there.
GROWS=$(python3 -I -c 'print("Body. " + "<@x " * 15000)')
lotcase grows "$(patch src/a.ts src/b.ts)" "$GROWS"
mkdir -p "$TMP/grown/lots"
python3 -I "$HERE/agent-neutralise" < "$TMP/grows/lots/pr-body.md" > "$TMP/grown/lots/pr-body.md"
check "a near-cap body of < and mentions stays inside GitHub's limit after publish neutralises it" \
    python3 -I -c 'import sys; sys.exit(0 if len(open(sys.argv[1], encoding="utf-8").read()) <= 65536 else 1)' "$TMP/grown/lots/pr-body.md"
check "…because the body is already neutralised, so publish's pass changes nothing" cmp -s "$TMP/grows/lots/pr-body.md" "$TMP/grown/lots/pr-body.md"
check "…with the lane's block whole" lane_first grown
check "…and the cut said, in full" bash -c "tail -n 1 '$TMP/grown/lots/pr-body.md' | grep -qx '_(the implementer.s body was cut here by the lane, at the body-size cap)_'"
lotcase short "$(patch src/a.ts src/b.ts)" $'A short body, with nothing to escape.\n'
check "a short body is carried unchanged" bash -c "sed -n '/^---\$/,\$p' '$TMP/short/lots/pr-body.md' | tail -n +3 | cmp -s - <(printf 'A short body, with nothing to escape.\n')"
NO_BODY=1 lotcase nobody "$(patch src/a.ts src/b.ts)"
check "a finished run with no model body refuses, it does not post an empty one" refused nobody

lotcase stray "$(patch src/a.ts src/c.ts)"
check "a path no lot owns refuses the publish" refused stray
check "…with a fixed problem that names no path" bash -c "grep -q 'no lot built in this run owns' '$TMP/stray.out' && ! grep -q 'c.ts' '$TMP/stray.out'"
check "…while the log names it" grep -q "src/c.ts" "$TMP/stray.err"
check "…and no body is written" test ! -e "$TMP/stray/lots/pr-body.md"
FINISHED=false MODEL_OUTCOME=failure lotcase straystopped "$(patch src/a.ts src/c.ts)"
check "an unfinished epic writing a path no lot owns is refused as a finished one is" refused straystopped

lotcase integrator "$(patch src/a.ts src/index.ts)"
check "an integrator path owned by no lot is accepted" grep -qx 0 "$TMP/integrator.rc"
check "…and a lot the patch never touches is referenced, not closed" body integrator "Refs #11 — the patch touches none of the paths it owns, so it is not closed by this pull request"
check "…and never closed as well" bash -c "! grep -qx 'Closes #11' '$TMP/integrator/lots/pr-body.md'"
check "…and named as not built in the caution" grep -qF '#11 (the patch touches none of the paths it owns)' "$TMP/integrator/lots/pr-body.md"

lotcase dir "$(mkdir -p "$REPO/src/b"; printf 'x\n' > "$REPO/src/b/new.ts"; git -C "$REPO" add -N src/b/new.ts; git -C "$REPO" diff --binary; git -C "$REPO" rm -q --cached src/b/new.ts; rm -rf "$REPO/src/b")"
check "a new file under a lot's owned directory is that lot's" body dir "Closes #11"

# The artefact is read as data: a lots.txt the model wrote changes nothing.
mkdir -p "$TMP/oldstatus/agent"; printf '10 merged\n11 merged\n' > "$TMP/oldstatus/agent/lots.txt"
lotcase oldstatus "$(patch src/a.ts)"
check "a lots.txt in the artefact is not read: ownership alone decides" body oldstatus "Refs #11 — the patch touches none of the paths it owns, so it is not closed by this pull request"

# An unfinished run: the same ownership check, nothing closed, and the note.
FINISHED=false MODEL_OUTCOME=failure STOP_REASON=error_max_turns lotcase lotstopped "$(patch src/a.ts src/b.ts)"
check "an unfinished epic still composes its body" grep -qx 0 "$TMP/lotstopped.rc"
check "…opening with the lane's warning, before anything else" bash -c "[ \"\$(head -1 '$TMP/lotstopped/lots/pr-body.md')\" = '> [!WARNING]' ]"
check "…naming the attribution among the checks it was held to, as ownership and not authorship" \
    grep -qF "the write boundary and every path belonging to a built lot, the integrator or a claim" "$TMP/lotstopped/lots/pr-body.md"
check "…inside the lane's block, before the separator" python3 -I -c 'import sys; t=open(sys.argv[1]).read(); sys.exit(0 if t.index("[!WARNING]") < t.index("\n---\n") else 1)' "$TMP/lotstopped/lots/pr-body.md"
check "…closing no lot it touched" body lotstopped "Refs #10 — this run did not finish, so it is not closed by this pull request"
check "…and not the epic" body lotstopped "Refs #1 — this run did not finish, so the epic is not closed by this pull request"
check "…with no live closer anywhere in it" live lotstopped 0
check "…having read nothing from GitHub" bash -c "! grep -q . '$TMP/lotstopped/calls.log'"
FINISHED=false MODEL_OUTCOME=cancelled NO_BODY=1 lotcase lotnobody "$(patch src/a.ts)"
check "an unfinished epic with no model body gets the lane's stand-in" grep -qF "_(the implementer wrote no pull request body before the run stopped)_" "$TMP/lotnobody/lots/pr-body.md"
# Finished past the turn cap: the verdict is `true` though the outcome reads `failure`.
FINISHED=true MODEL_OUTCOME=failure STOP_REASON=success lotcase lotpastcap "$(patch src/a.ts src/b.ts)"
check "an epic finished past its turn cap closes its lots, with no unfinished note" \
    bash -c "grep -qx 0 '$TMP/lotpastcap.rc' && ! grep -q 'did not finish' '$TMP/lotpastcap/lots/pr-body.md' && grep -qxF 'Closes #10' '$TMP/lotpastcap/lots/pr-body.md'"

# --- claims: a file no lot owns, given to one lot by the orchestrator ---------
# claims.txt is model-written: read to a fixed grammar, it can only move a
# path from refused to one built lot's, never take one a lot owns, the
# integrator's, or one a skipped lot still due owns. Anything else refuses the
# whole run with a fixed problem.
# newfile_patch <file>: a patch adding that file to the base.
newfile_patch() {
    mkdir -p "$(dirname "$REPO/$1")"; printf 'new\n' > "$REPO/$1"; git -C "$REPO" add -N "$1"
    git -C "$REPO" diff --binary -- "$1"
    git -C "$REPO" rm -q --cached "$1"; rm -f "$REPO/$1"
}
# claimverdict <name> <problem substring>: refused, for its own reason.
claimverdict() { refused "$1" && grep -qF -- "$2" "$TMP/$1.out"; }
CLAIMS=$'10 src/c.ts\n' lotcase claimok "$(patch src/a.ts src/c.ts)"
check "a claimed file no lot owns is accepted for the built lot that claimed it" grep -qx 0 "$TMP/claimok.rc"
check "…and the lane's block lists the claim" body claimok '- #10 claimed `src/c.ts` (modified, not in its `### Owns`)'
check "…before the model's text" python3 -I -c 'import sys; t=open(sys.argv[1]).read(); sys.exit(0 if t.index("claimed `src/c.ts`") < t.index("\n---\n") else 1)' "$TMP/claimok/lots/pr-body.md"
CLAIMS=$'11 src/c.ts\n' lotcase claimcloses "$(patch src/a.ts src/c.ts)"
check "a lot whose only change is a claimed file is not closed by it" \
    body claimcloses "Refs #11 — the patch touches none of the paths it owns, so it is not closed by this pull request"
check "…the claim still listed" body claimcloses '- #11 claimed `src/c.ts` (modified, not in its `### Owns`)'
check "…and the caution names the lot as not built here" grep -qF '#11 (the patch touches none of the paths it owns)' "$TMP/claimcloses/lots/pr-body.md"
CLAIMS=$'10 src/new.ts\n' lotcase claimadded "$(newfile_patch src/new.ts)"
check "a claimed file the patch adds is listed as added" body claimadded '- #10 claimed `src/new.ts` (added, not in its `### Owns`)'
# Against route's own deny-lists: the epic fixture's and the shapes'.
for pair in "docs/e.md:the human lot's file" "docs/d.md:a blocked lot's file" \
            "src/features/plan/x.ts:a file under a human lot's glob" \
            "src/features/plan2/y.ts:a file under a human lot's slash-less directory" \
            "src/features/plan2:a human lot's slash-less entry itself" \
            "DOCS/E.md:the human lot's file, in another case"; do
    path=${pair%%:*}; what=${pair#*:}
    case "$path" in docs/*|DOCS/*) deny="$TMP/epic/plan/claims-deny.json" ;; *) deny="$TMP/denyshape/plan/claims-deny.json" ;; esac
    name="claimdeny$(printf '%s' "$path" | tr -c 'a-zA-Z0-9' '_')"
    DENY="$deny" CLAIMS="10 $path"$'\n' lotcase "$name" "$(patch src/a.ts)"
    check "a claim on $what refuses the run" claimverdict "$name" "a lot not built in this run owns"
done
for pair in "docs/i.md:a closed lot's file" "docs/g.md:the file of a lot edited after the label" \
            "docs/h.md:the file of a lot not written by a user"; do
    path=${pair%%:*}; what=${pair#*:}
    name="claimfree$(printf '%s' "$path" | tr -c 'a-z0-9' '_')"
    DENY="$TMP/epic/plan/claims-deny.json" CLAIMS="10 $path"$'\n' lotcase "$name" "$(patch src/a.ts)"
    check "a claim on $what is accepted" grep -qx 0 "$TMP/$name.rc"
done
DENY="$TMP/scoped/plan/claims-deny.json" CLAIMS=$'10 docs/late.md\n' lotcase claimpreskipped "$(patch src/a.ts)"
check "a claim on a file a lot skipped before planning owns refuses the run" \
    claimverdict claimpreskipped "a lot not built in this run owns"
DENY="$TMP/scoped/plan/claims-deny.json" CLAIMS=$'10 src/c.ts\n' lotcase claimpreskippedfree "$(patch src/a.ts src/c.ts)"
check "…and a claim on a file nobody owns is still accepted beside that deny-list" grep -qx 0 "$TMP/claimpreskippedfree.rc"
DENY="$TMP/denyglobonly/plan/claims-deny.json" CLAIMS=$'10 src/plan-x.ts\n' lotcase claimglobmatch "$(patch src/a.ts)"
check "a claim on a file a skipped lot's glob names refuses the run" claimverdict claimglobmatch "a lot not built in this run owns"
DENY="$TMP/denyglobonly/plan/claims-deny.json" CLAIMS=$'10 src/other.ts\n' lotcase claimglobdir "$(patch src/a.ts)"
check "…and so does one beside it, in the directory the glob was cut in" claimverdict claimglobdir "a lot not built in this run owns"
DENY="$TMP/denyglobonly/plan/claims-deny.json" CLAIMS=$'10 lib/other.ts\n' lotcase claimglobelse "$(patch src/a.ts)"
check "…while one outside that directory is accepted" grep -qx 0 "$TMP/claimglobelse.rc"
DENY="$TMP/denystar/plan/claims-deny.json" CLAIMS=$'10 src/c.ts\n' lotcase claimstar "$(patch src/a.ts src/c.ts)"
check "a skipped lot owning \`*\` refuses every claim" claimverdict claimstar "a lot not built in this run owns"
for row in '[13, "prefix", "src/plan"]' '[13, "exact", "../x"]' '[13, "exact", "docs/"]' '[13, "prefix", "/x/"]' '[13, "glob", "x"]' '["13", "exact", "x"]'; do
    printf '{"reserved": [%s]}\n' "$row" > "$TMP/baddenyrow.json"
    name="claimbadrow$(printf '%s' "$row" | tr -c 'a-z0-9' '_')"
    DENY="$TMP/baddenyrow.json" CLAIMS=$'10 src/c.ts\n' lotcase "$name" "$(patch src/a.ts src/c.ts)"
    check "a deny-list row out of shape refuses the run ($row)" claimverdict "$name" "not in its own shape"
done
printf 'not json\n' > "$TMP/baddenyjson.json"
DENY="$TMP/baddenyjson.json" CLAIMS=$'10 src/c.ts\n' lotcase claimbaddenyjson "$(patch src/a.ts src/c.ts)"
check "a deny-list that is not JSON refuses the run" claimverdict claimbaddenyjson "not in its own shape"
DENY=absent CLAIMS=$'10 src/c.ts\n' lotcase claimnodeny "$(patch src/a.ts src/c.ts)"
check "with no deny-list beside the plan, a claim refuses the run" claimverdict claimnodeny "deny-list did not reach this job"
DENY=absent lotcase noclaimnodeny "$(patch src/a.ts)"
check "…while a run claiming nothing needs none" grep -qx 0 "$TMP/noclaimnodeny.rc"
CLAIMS=$'10 src/c.ts\n' lotcase claimunused "$(patch src/a.ts)"
check "a claim on a path the patch does not touch is accepted, and not listed" \
    bash -c "grep -qx 0 '$TMP/claimunused.rc' && ! grep -q 'claimed' '$TMP/claimunused/lots/pr-body.md'"
CLAIMS='' lotcase claimempty "$(patch src/a.ts)"
check "an empty claims file is no claim" grep -qx 0 "$TMP/claimempty.rc"
FINISHED=false MODEL_OUTCOME=failure CLAIMS=$'10 src/c.ts\n' lotcase claimstopped "$(patch src/a.ts src/c.ts)"
check "an unfinished epic's claim is honoured as a finished one's, closing nothing" \
    bash -c "grep -qx 0 '$TMP/claimstopped.rc' && grep -qxF -- '- #10 claimed \`src/c.ts\` (modified, not in its \`### Owns\`)' '$TMP/claimstopped/lots/pr-body.md' && ! grep -q '^Closes' '$TMP/claimstopped/lots/pr-body.md'"

# claimrefused <name> <claims> <problem substring> [files...]
claimrefused() {
    local name=$1 claims=$2 why=$3; shift 3
    CLAIMS="$claims" lotcase "$name" "$(patch src/a.ts src/c.ts "$@")"
    check "$name: refused — $why" refused "$name"
    check "…with a fixed problem that names no path" \
        bash -c 'grep -qF -- "$1" "$2" && ! grep -q "src/" "$2"' _ "$why" "$TMP/$name.out"
    check "…and no body is written" test ! -e "$TMP/$name/lots/pr-body.md"
}
claimrefused claimother $'10 src/b.ts\n10 src/c.ts\n' "claims a path a lot's \`### Owns\` already covers" src/b.ts
claimrefused claimownown $'10 src/a.ts\n10 src/c.ts\n' "claims a path a lot's \`### Owns\` already covers"
claimrefused claimownfold $'10 src/A.ts\n10 src/c.ts\n' "claims a path a lot's \`### Owns\` already covers"
claimrefused claimunderdir $'10 src/b/x.ts\n10 src/c.ts\n' "claims a path a lot's \`### Owns\` already covers"
claimrefused claimintegrator $'10 src/index.ts\n10 src/c.ts\n' "claims an integrator path" src/index.ts
claimrefused claimintegdir $'10 src/gen/x.ts\n10 src/c.ts\n' "claims an integrator path"
claimrefused claimdir $'10 src/d/\n10 src/c.ts\n' "claims a directory"
claimrefused claimdirnoslash $'10 src\n10 src/c.ts\n' "outside the \`### Owns\` grammar"
claimrefused claimclimb $'10 src/../src/c.ts\n' "outside the \`### Owns\` grammar"
claimrefused claimglob $'10 src/*.ts\n' "a line that is not exactly"
claimrefused claimunknown $'99 src/c.ts\n' "names an issue that is not a lot of this epic"
claimrefused claimskipped $'13 src/c.ts\n' "names a lot not built in this run"
claimrefused claimtwice $'10 src/c.ts\n11 src/c.ts\n' "claims one path twice"
claimrefused claimtwicefold $'10 src/c.ts\n11 src/C.ts\n' "claims one path twice"
i=0
for bad in $'10  src/c.ts\n' $'#10 src/c.ts\n' $'10 src/c.ts extra\n' \
           $'src/c.ts\n' $'10 src/c.ts\r\n' $'10 src/c.ts\n\n' \
           $'\n10 src/c.ts\n' $'010 src/c.ts\n' $' 10 src/c.ts\n' \
           $'10 src/c.ts # mine\n' $'10\tsrc/c.ts\n' $'10 src/c.ts`\n' \
           $'10 src/fixes:#3.ts\n'; do
    i=$((i + 1))
    claimrefused "claimmalformed$i" "$bad" "a line that is not exactly"
done
CLAIMS="$(python3 -I -c 'print("\n".join("10 src/f%04d.ts" % n for n in range(700)))')" \
    lotcase claimoversize "$(patch src/a.ts src/c.ts)"
check "a claims file over its byte bound refuses the run" \
    bash -c "grep -qx 1 '$TMP/claimoversize.rc' && grep -q '^problem=.*larger than 8192 bytes' '$TMP/claimoversize.out'"
CLAIMS="$(python3 -I -c 'print("\n".join("10 f/g%d.ts" % n for n in range(65)))')" \
    lotcase claimtoomany "$(patch src/a.ts src/c.ts)"
check "a claims file over its line bound refuses the run" \
    bash -c "grep -qx 1 '$TMP/claimtoomany.rc' && grep -q '^problem=.*more than 64 claims' '$TMP/claimtoomany.out'"
CLAIMS=$'10 src/\xff.ts\n' lotcase claimnotutf8 "$(patch src/a.ts src/c.ts)"
check "a claims file that is not UTF-8 refuses the run" \
    bash -c "grep -qx 1 '$TMP/claimnotutf8.rc' && grep -q '^problem=.*not UTF-8' '$TMP/claimnotutf8.out'"
lotcase claimlink "$(patch src/a.ts src/c.ts)"
printf '10 src/c.ts\n' > "$TMP/claimlink-target.txt"
ln -s "$TMP/claimlink-target.txt" "$TMP/claimlink/agent/claims.txt"
lotrun claimlink "$SCRIPT"
check "a claims file that is a symbolic link refuses the run" \
    bash -c "grep -qx 1 '$TMP/claimlink.rc' && grep -q '^problem=.*not a regular file' '$TMP/claimlink.out'"

# A rename is its delete and its add, so a lot cannot move a file it does not
# own into a path it does.
mkdir -p "$REPO/src/b"
git -C "$REPO" mv src/c.ts src/b/c.ts
RENAME=$(git -C "$REPO" diff --cached -M --binary)
git -C "$REPO" reset -q --hard
lotcase renamed "$RENAME"
check "a rename out of a path no lot owns refuses, whatever its destination" refused renamed

lotcase twoowners "$(patch src/a.ts)"
python3 -I - "$TMP/twoowners/epic/plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1])); plan["lots"][1]["owns"].append("src/")
json.dump(plan, open(sys.argv[1], "w"))
PY
lotrun twoowners "$SCRIPT"
check "a path two lots own refuses, rather than going to the first" refused twoowners
check "…with a fixed problem" grep -q "owned by more than one lot" "$TMP/twoowners.out"

# A lot may own a directory holding a registry file; the file stays the
# integrator's, so a change to it alone does not close the lot.
mkdir -p "$REPO/pkg/api"
printf 'routes\n' > "$REPO/pkg/api/routes.go"
printf 'h\n' > "$REPO/pkg/api/handler.go"
git -C "$REPO" add -A && git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm api
apicase() {  # <name> <assembled>
    lotcase "$1" "$2"
    python3 -I - "$TMP/$1/epic/plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1])); plan["lots"].append({"issue": 12, "owns": ["pkg/api/"]})
json.dump(plan, open(sys.argv[1], "w"))
PY
    lotrun "$1" "$SCRIPT"
}
apicase apionly "$(patch pkg/api/routes.go)"
check "a registry file under an owned directory is accepted" grep -qx 0 "$TMP/apionly.rc"
check "…and a change to it alone does not close the lot" body apionly "Refs #12 — the patch touches none of the paths it owns, so it is not closed by this pull request"
apicase apiboth "$(patch pkg/api/routes.go pkg/api/handler.go)"
check "a registry file beside a lot file: the lot is closed by its own file" body apiboth "Closes #12"

lotcase noapply "garbage that is not a patch"
check "an assembled patch that does not apply refuses" refused noapply

# --- lots: whether the epic closes with this pull request ----------------------
# The epic closes only when nothing it lists is open when the body is
# composed: its Tasks as labelled and as they stand now, its sub-issues, and
# every issue route's plan names — bar the ones this PR closes. A pull
# request not merged, a missing number, another repository, a task line the
# lane cannot read or a failed read is doubt, and doubt is `Refs`.
EPIC_TASKS=$'## Tasks\n- [ ] #10 A — agent-ready\n- [ ] #11 B — agent-ready\n- [ ] #13 C — agent-ready\n- [ ] #14 D — human\n'
# epiccase <name> <labelled epic body> <number:state>... — the issues' state
# at `lots` time; PR is a merged pull request, PROPEN an open one. Env:
# PATCHED (default: a.ts and b.ts, so lots 10 and 11 land); LIVE, the epic's
# current body (default: the labelled one); SUBS, the sub-issue answer;
# ALLBUILT=1 empties route's skipped list; UNDER, the script to run.
epiccase() {
    local name=$1 epicbody=$2; shift 2
    mkdir -p "$TMP/$name"
    python3 -I -c 'import json,sys
d = {"1": {"number": 1, "state": "OPEN", "body": sys.argv[2]}}
for a in sys.argv[3:]:
    n, st = a.split(":")
    pr = {"PR": "MERGED", "PROPEN": "OPEN"}.get(st)
    d[n] = {"__typename": "PullRequest", "number": int(n), "state": pr} if pr else {"number": int(n), "state": st}
json.dump(d, open(sys.argv[1], "w"))' "$TMP/$name/issues.json" "${LIVE-$epicbody}" "$@"
    if [ -n "${SUBS:-}" ]; then printf '%s' "$SUBS" > "$TMP/$name/sub_issues.json"; fi
    # shellcheck disable=SC2086
    EPIC_MD="$epicbody" lotcase "$name" "$(patch ${PATCHED:-src/a.ts src/b.ts})"
    python3 -I - "$TMP/$name/epic/plan.json" "${ALLBUILT:-}" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1]))
plan["skipped"] = [] if sys.argv[2] else [{"issue": 13, "reason": "blocked by #98, which is open and not built in this run"},
                                          {"issue": 14, "reason": "marked `human` on the epic"}]
json.dump(plan, open(sys.argv[1], "w"))
PY
    lotrun "$name" "${UNDER:-$SCRIPT}"
}
# Exactly one lane line names the epic, and it carries this text.
epic_line() {  # <name> <text>
    local f="$TMP/$1/lots/pr-body.md"
    grep -qx 0 "$TMP/$1.rc" && [ "$(grep -cE '^(Closes|Refs|Fixes|Resolves) #1( |$)' "$f")" = 1 ] \
        && grep -qF -- "$2" <<<"$(grep -E '^(Closes|Refs) #1( |$)' "$f")"
}
CLOSES1="Closes #1 — every issue it lists is closed, or closed by this pull request"
open_line() {  # <name> <numbers>
    epic_line "$1" "Refs #1 — still open when this pull request was composed: $2, so the epic is not closed by this pull request"
}
unreadable_line() {  # <name> <labelled|current>
    epic_line "$1" "Refs #1 — its $2 \`## Tasks\` carries a task line the lane cannot read"
}

epiccase epicdone "$EPIC_TASKS" 13:CLOSED 14:CLOSED
check "every listed issue closed, or closed by this PR: the PR closes the epic" epic_line epicdone "$CLOSES1"
check "…the lane's three live closers and no other" live epicdone 3
check "…having re-read the epic itself" grep -qx "i1" "$TMP/epicdone/asked.log"
check "…and asked about the listed issues this PR does not close, and only those" grep -qx "i13 i14" "$TMP/epicdone/asked.log"
check "…and its current sub-issues" asked epicdone "sub_issues"
check "…and the job summary says the epic closes" grep -qF "The epic: closed." "$TMP/epicdone.summary"

epiccase epichuman "$EPIC_TASKS" 13:CLOSED 14:OPEN
check "one listed issue still open (a human's lot): the epic is referenced, naming it, on one line" open_line epichuman "#14"
check "…and the job summary says why the epic is left open" grep -qF "The epic: left open (still open when this pull request was composed: #14)." "$TMP/epichuman.summary"

PATCHED=src/b.ts epiccase epicpartial "$EPIC_TASKS" 10:OPEN 13:CLOSED 14:CLOSED
check "a lot this PR does not close keeps the epic open" open_line epicpartial "#10"

epiccase epicpr "$EPIC_TASKS"$'- [ ] #90 a pull request\n' 13:CLOSED 14:CLOSED 90:PROPEN
check "a Tasks reference to a pull request not merged keeps the epic open, named as one" \
    epic_line epicpr "Refs #1 — a pull request not merged: #90, so the epic"
epiccase epicprmerged "$EPIC_TASKS"$'- [x] Update the runbook (#88)\n' 13:CLOSED 14:CLOSED 88:PR
check "a ticked task citing the merged pull request that did it counts as done" epic_line epicprmerged "$CLOSES1"
epiccase epicmissing "$EPIC_TASKS"$'- [ ] #999 nothing\n' 13:CLOSED 14:CLOSED
check "a Tasks reference to a number that is nothing keeps the epic open, and does not refuse" \
    epic_line epicmissing "Refs #1 — not an issue or pull request here: #999, so the epic"

SUBS='[{"number":10},{"number":11},{"number":13},{"number":14},{"number":20}]' \
    epiccase epicsub "$EPIC_TASKS" 13:CLOSED 14:CLOSED 20:OPEN
check "an open sub-issue the labelled Tasks never listed keeps the epic open" open_line epicsub "#20"
LIVE="$EPIC_TASKS"$'- [ ] #21 added after the label\n' epiccase epiclive "$EPIC_TASKS" 13:CLOSED 14:CLOSED 21:OPEN
check "a task added to the live epic after the label, still open, keeps the epic open" open_line epiclive "#21"

SUBS='[{"number":41,"repository_url":"https://api.github.com/repos/other/repo"}]' \
    epiccase epicforeignsub "$EPIC_TASKS" 13:CLOSED 14:CLOSED
check "a current sub-issue in another repository keeps the epic open" epic_line epicforeignsub "Refs #1 — a sub-issue of it lives in another repository"

epiccase epicforeignref "$EPIC_TASKS"$'- [x] other/repo#5\n' 13:CLOSED 14:CLOSED
check "a Tasks reference to another repository keeps the epic open, ticked or not" unreadable_line epicforeignref labelled
epiccase epicunreadable "$EPIC_TASKS"$'- [ ] write the AGENTS.md line\n' 13:CLOSED 14:CLOSED
check "an unticked task line the lane cannot read keeps the epic open" unreadable_line epicunreadable labelled
LIVE="$EPIC_TASKS"$'- [ ] write the AGENTS.md line\n' epiccase epicliveunreadable "$EPIC_TASKS" 13:CLOSED 14:CLOSED
check "…and on the live body" unreadable_line epicliveunreadable current
epiccase epicticked "$EPIC_TASKS"$'- [x] write the AGENTS.md line\n' 13:CLOSED 14:CLOSED
check "a ticked task line with no reference is the human's own mark of done" epic_line epicticked "$CLOSES1"
epiccase epicnamed "$EPIC_TASKS"$'- [ ] Closes #5 in `docs/x.md` and then a very long tail that runs on past the eighty characters\n' 13:CLOSED 14:CLOSED
check "the unreadable line is named, neutralised, its backticks inert, cut at 80" \
    epic_line epicnamed "cannot read (\`- [ ] refs #5 in 'docs/x.md' and then a very long tail that runs on past the ei…\`), so the epic"
check "…and no closing keyword of it survives" bash -c "! grep -q 'Closes #5' '$TMP/epicnamed/lots/pr-body.md'"

OVER=$'## Tasks\n'; for n in $(seq 100 150); do OVER+="- [ ] #$n x"$'\n'; done
epiccase epicover "$OVER"
check "an epic listing more than MAX_CHILDREN issues is referenced, not refused" epic_line epicover "Refs #1 — it lists more than 50 issues"

epiccase epicreadfail "$EPIC_TASKS" 13:CLOSED 14:CLOSED
echo '"repository"' > "$TMP/epicreadfail/graphql_error.json"
lotrun epicreadfail "$SCRIPT"
check "a read GitHub refuses keeps the epic open, and still composes the body" \
    epic_line epicreadfail "Refs #1 — the epic's current body or sub-issues could not be read from GitHub"
epiccase epicstatefail "$EPIC_TASKS" 13:CLOSED 14:CLOSED
echo '"state"' > "$TMP/epicstatefail/graphql_error.json"
lotrun epicstatefail "$SCRIPT"
check "the epic re-read answers but the state read fails: the epic stays open" \
    epic_line epicstatefail "Refs #1 — the state of the issues it lists could not be read from GitHub"
SUBS='"error"' epiccase epicsubfail "$EPIC_TASKS" 13:CLOSED 14:CLOSED
check "a sub-issue read that errors keeps the epic open" \
    epic_line epicsubfail "Refs #1 — the epic's current body or sub-issues could not be read from GitHub"

# The caution is about this PR, not the epic's state: present while a lot is
# skipped, absent once every lot the epic lists is built here.
check "a skipped human lot puts the caution first" grep -qF '> **Partial epic:** #13 (blocked by #98, which is open and not built in this run), #14 (marked `human` on the epic) are not built here.' "$TMP/epichuman/lots/pr-body.md"
ALLBUILT=1 epiccase epicallbuilt $'## Tasks\n- [ ] #10 A\n- [ ] #11 B\n'
check "every lot built here: no caution" bash -c "grep -qx 0 '$TMP/epicallbuilt.rc' && ! grep -q 'CAUTION\|Partial epic' '$TMP/epicallbuilt/lots/pr-body.md'"
check "…and the epic closes" epic_line epicallbuilt "$CLOSES1"

# Mutants: each drops one half of the rule, and a case above must lose it.
# A mutant sits beside copies of agent-neutralise and agent-issue-brief, which the script loads from its own directory.
MUT="$TMP/mutants"
mkdir -p "$MUT"
cp "$HERE/agent-neutralise" "$HERE/agent-issue-brief" "$MUT/"
mutant() {  # <name> <old> <new>: $MUT/<name>, the script with <old>, found exactly once, replaced
    python3 -I - "$SCRIPT" "$MUT/$1" "$2" "$3" <<'PY'
import sys
src = open(sys.argv[1]).read()
assert src.count(sys.argv[3]) == 1, "the mutation does not match exactly once"
open(sys.argv[2], "w").write(src.replace(sys.argv[3], sys.argv[4], 1))
PY
    check "the $1 mutation matches the script exactly once" test -s "$MUT/$1"
}
mutant alwayscloses '    return still_open_reason(unknown, states)' '    return None'
UNDER="$MUT/alwayscloses" epiccase alwayscloses "$EPIC_TASKS" 13:CLOSED 14:OPEN
check "the always-closes mutant runs" grep -qx 0 "$TMP/alwayscloses.rc"
if open_line alwayscloses "#14"; then echo "  FAIL a mutant that always closes the epic still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that always closes the epic fails the verdict"; PASS=$((PASS + 1)); fi
mutant closesevery '    closes = [lot["issue"] for lot in plan["lots"] if touched[lot["issue"]]]' \
    '    closes = [lot["issue"] for lot in plan["lots"]]'
mkdir -p "$TMP/closesevery"
cp -R "$TMP/integrator/." "$TMP/closesevery/"
lotrun closesevery "$MUT/closesevery"
check "the closes-every-lot mutant runs" grep -qx 0 "$TMP/closesevery.rc"
if ! grep -qx 'Closes #11' "$TMP/closesevery/lots/pr-body.md"; then
    echo "  FAIL a mutant that closes a lot the patch never touched passes the never-closed case"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that closes a lot the patch never touched fails the never-closed case"; PASS=$((PASS + 1)); fi

# claimmutant <name> <case to replay> <old> <new>: the claim rules, each
# dropped in turn, replayed on the case that must lose its verdict — refused,
# for its own reason, since a neighbouring rule may still refuse it for another.
claimmutant() {
    mutant "$1" "$3" "$4"
    mkdir -p "$TMP/$1"
    cp -R "$TMP/$2/." "$TMP/$1/"
    rm -rf "$TMP/$1/lots"
    lotrun "$1" "$MUT/$1"
}
claimmutant claimsteals claimother \
    '    if any(covers(o, path) for ln in plan["lots"] for o in ln["owns"]):' '    if False:'
if claimverdict claimsteals "already covers"; then echo "  FAIL a mutant that lets a claim take an owned path still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that lets a claim take an owned path fails the another-lot's-file case"; PASS=$((PASS + 1)); fi
claimmutant claimsunfolded claimownfold \
    '    return owns_path(fold(entry), fold(path))' '    return owns_path(entry, path)'
if claimverdict claimsunfolded "already covers"; then echo "  FAIL a mutant that compares claims case-sensitively still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that compares claims case-sensitively fails the other-case case"; PASS=$((PASS + 1)); fi
claimmutant claimsregistry claimintegrator \
    '    if any(covers(entry, path) for entry in integrator):' '    if False:'
if claimverdict claimsregistry "claims an integrator path"; then echo "  FAIL a mutant that lets a claim name an integrator path still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that lets a claim name an integrator path fails the integrator case"; PASS=$((PASS + 1)); fi
claimmutant claimsloose claimmalformed10 '        match = CLAIM_LINE.fullmatch(line)' '        match = re.match(r"([0-9]+) (\S+)", line)'
if claimverdict claimsloose "not exactly"; then echo "  FAIL a mutant that reads the claim grammar loosely still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that reads the claim grammar loosely fails the trailing-comment case"; PASS=$((PASS + 1)); fi
claimmutant claimsunlisted claimok '    if claimed:
        lane +=' '    if False:
        lane +='
check "the unlisted-claim mutant runs" grep -qx 0 "$TMP/claimsunlisted.rc"
if body claimsunlisted '- #10 claimed `src/c.ts` (modified, not in its `### Owns`)'; then
    echo "  FAIL a mutant that leaves claims out of the lane's block still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that leaves claims out of the lane's block fails the listed-claim case"; PASS=$((PASS + 1)); fi
claimmutant claimsignored claimok '        elif path in claims:' '        elif False:'
if grep -qx 0 "$TMP/claimsignored.rc"; then echo "  FAIL a mutant that ignores claims still accepts the claimed file"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that ignores claims refuses the accepted-claim case"; PASS=$((PASS + 1)); fi
claimmutant claimscloses claimcloses '            claimed.append((claims[path], path, CHANGE_WORDS.get(status, "changed")))' \
    '            claimed.append((claims[path], path, CHANGE_WORDS.get(status, "changed"))); touched[claims[path]].append(path)'
if grep -qx 'Closes #11' "$TMP/claimscloses/lots/pr-body.md"; then
    echo "  ok   a mutant that lets a claim close its lot fails the claim-only case"; PASS=$((PASS + 1))
else echo "  FAIL a mutant that lets a claim close its lot is not caught"; FAIL=$((FAIL + 1)); fi
claimmutant claimsskipped claimdenydocs_e_md \
    '    if reserving_lot(path, deny) is not None:' '    if False:'
if claimverdict claimsskipped "a lot not built in this run owns"; then echo "  FAIL a mutant that ignores the deny-list still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that ignores the deny-list fails the human-lot case"; PASS=$((PASS + 1)); fi
claimmutant claimsnodeny claimnodeny '    if lines and deny is None:' '    if False:'
if claimverdict claimsnodeny "deny-list did not reach this job"; then echo "  FAIL a mutant that honours a claim with no deny-list still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that honours a claim with no deny-list fails the absent-list case"; PASS=$((PASS + 1)); fi
# denymutant <name> <old> <new> <claimed path> <why>: route mutated, its
# deny-list replayed under the real `lots`, which must stop refusing.
denymutant() {
    mutant "$1" "$2" "$3"
    fixture "$1"
    cp "$TMP/${FROM-denyshape}/issues.json" "$TMP/$1/"
    UNDER="$MUT/$1" run "$1" "epic: shapes" $'## Tasks\n- [ ] #10 A — agent-ready\n- [ ] #11 B — human\n'
    DENY="$TMP/$1/plan/claims-deny.json" CLAIMS="10 $4"$'\n' lotcase "$1lots" "$(patch src/a.ts)"
    if claimverdict "$1lots" "a lot not built in this run owns"; then echo "  FAIL a mutant that $5 still passes"; FAIL=$((FAIL + 1))
    else echo "  ok   a mutant that $5 loses its case"; PASS=$((PASS + 1)); fi
}
denymutant denyglob '        cut = next((i for i, c in enumerate(raw) if not CLAIM_CHAR.match(c)), None)' '        cut = None' \
    src/features/plan/x.ts "keeps a glob whole instead of cutting it"
FROM=denyglobonly denymutant denyatglob '            forms = [["prefix", head[:head.rfind("/") + 1]]]' '            forms = [["prefix", head]]' \
    src/other.ts "cuts at the glob character instead of the last slash"
denymutant denybare '            forms = [["exact", head], ["prefix", head + "/"]]' '            forms = [["exact", head]]' \
    src/features/plan2/y.ts "reads a slash-less entry as a file only"
# authorised() dropped: an edited lot's Owns would reserve its file, refusing a claim that is free.
mutant denyauth '    return not (edited and parse_time(edited) > labeled_at)' '    return True'
fixture denyauth
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/epic/pulls.json" "$TMP/denyauth/"
UNDER="$MUT/denyauth" run denyauth "epic: the feature" "$EPIC_BODY"
DENY="$TMP/denyauth/plan/claims-deny.json" CLAIMS=$'10 docs/g.md\n' lotcase denyauthlots "$(patch src/a.ts)"
if grep -qx 0 "$TMP/denyauthlots.rc"; then echo "  FAIL a mutant that reserves an edited lot's Owns still accepts the free claim"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that reserves an edited lot's Owns refuses the free claim"; PASS=$((PASS + 1)); fi

# Route mutants: the open-pull-request refusals and the French block, each dropped.
mutant noepicpr '        refuse_open_epic_pr(heads, repo, number, body)
' ''
fixture noepicpr
cp "$TMP/lotparent/pulls.json" "$TMP/lotparent/parent.json" "$TMP/noepicpr/"
UNDER="$MUT/noepicpr" run noepicpr "feat: a lot" $'Something.\n\n## Tests to land\n- a case\n'
if refused noepicpr; then echo "  FAIL a mutant that drops the epic pull request refusal still refuses the lot"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that drops the epic pull request refusal builds the lot of an open epic"; PASS=$((PASS + 1)); fi
mutant lastfooter '    first = footers[0] if footers else None' '    first = footers[-1] if footers else None'
fixture lastfooter
cp "$TMP/epicembedded/sub_issues.json" "$TMP/epicembedded/issues.json" "$TMP/epicembedded/pulls.json" "$TMP/lastfooter/"
UNDER="$MUT/lastfooter" run lastfooter "epic: the feature" "$EPIC_BODY"
if refused lastfooter; then echo "  FAIL a mutant that reads the last attribution line still refuses the embedded case"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that reads the last attribution line lets the model's embedded epic line through"; PASS=$((PASS + 1)); fi
mutant draftonly '            and NOT_FINISHED not in body.lower())' '            )'
fixture draftonly
cp "$TMP/epicpromoted/sub_issues.json" "$TMP/epicpromoted/issues.json" "$TMP/epicpromoted/pulls.json" "$TMP/draftonly/"
UNDER="$MUT/draftonly" run draftonly "epic: the feature" "$EPIC_BODY"
if refused draftonly; then echo "  FAIL a mutant that trusts the draft flag alone still refuses the promoted draft"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that trusts the draft flag alone builds again beside a promoted draft"; PASS=$((PASS + 1)); fi
mutant alwaysexcused '            french = english and bool(FRENCH_BLOCK.match(line))' '            french = bool(FRENCH_BLOCK.match(line))'
frenchlot alwaysexcused "$FRENCH_REPRO" "$MUT/alwaysexcused"
if refused alwaysexcused; then echo "  FAIL a mutant that excuses the French block without the English heading still refuses"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that excuses the French block without the English heading builds the French-only lot"; PASS=$((PASS + 1)); fi
mutant headingonly '    english = has_content(section(body, "Reproduction", 2))' \
    '    english = any(EXACT_REPRODUCTION.match(l) for l in (body or "").split("\n"))'
frenchlot headingonly $'\n## Reproduction\n'"$FRENCH_REPRO" "$MUT/headingonly"
if grep -q 'not exactly' "$TMP/headingonly.out"; then echo "  FAIL a mutant that excuses the French block on the English heading alone still names a near miss"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that excuses the French block on the English heading alone loses the near miss"; PASS=$((PASS + 1)); fi
mutant nofrench '        if french:
            continue
' ''
frenchlot nofrench "$REPRO$FRENCH_REPRO" "$MUT/nofrench"
if out nofrench "lots=40"; then echo "  FAIL a mutant that reads the French block for a near miss still builds"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that reads the French block for a near miss refuses the bilingual lot"; PASS=$((PASS + 1)); fi

echo "agent-plan-epic attribution:"

# attrcase <name> <patch> — lot 10 owns src/a.ts, lot 11 src/b.ts and the
# directory src/b/; #13 was skipped. The integrator list is the lots fixture's
# (src/index.ts, pkg/api/routes.go and the directory src/gen/). Env: DENY, the
# deny-list JSON beside the plan, or `absent` (default: none reserved); CLAIMS,
# written to claims.txt beside the patch; PLAN, a plan.json to use instead. No
# gh on PATH at all: the subcommand reads nothing from GitHub.
ATTR_PATH="/usr/bin:/bin:$(dirname "$(command -v git)")"
PY3=$(command -v python3)
ATTR_PLAN='{"epic": 1, "lots": [{"issue": 10, "owns": ["src/a.ts"]}, {"issue": 11, "owns": ["src/b.ts", "src/b/"]}], "skipped": [{"issue": 13, "reason": "marked `human` on the epic"}]}'
ATTR_DENY='{"reserved": []}'
attrcase() {
    local name=$1
    mkdir -p "$TMP/$name/plan" "$TMP/$name/cand"
    printf '%s\n' "${PLAN-$ATTR_PLAN}" > "$TMP/$name/plan/plan.json"
    if [ "${DENY-}" != absent ]; then printf '%s\n' "${DENY-$ATTR_DENY}" > "$TMP/$name/plan/claims-deny.json"; fi
    if [ -n "${CLAIMS+set}" ]; then printf '%s' "$CLAIMS" > "$TMP/$name/cand/claims.txt"; fi
    printf '%s\n' "$2" > "$TMP/$name/cand/agent.patch"
    : > "$TMP/$name.gho"
    (cd "$REPO" && env -i PATH="$ATTR_PATH" GITHUB_OUTPUT="$TMP/$name.gho" \
        "$PY3" -I "$SCRIPT" attribution "$TMP/$name/cand/agent.patch" "$TMP/$name/plan/plan.json" \
        >"$TMP/$name.out" 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
attr_ok() { grep -qx 0 "$TMP/$1.rc" && grep -qx ok "$TMP/$1.out"; }
attr_refused() { grep -qx 1 "$TMP/$1.rc" && grep -qxF -- "$2" "$TMP/$1.out"; }
attr_says() { grep -qx 1 "$TMP/$1.rc" && grep -qF -- "$2" "$TMP/$1.out" && ! grep -qx ok "$TMP/$1.out"; }

attrcase attrclean "$(patch src/a.ts src/b.ts src/index.ts)"
check "attribution: owned and integrator paths → exit 0, ok" attr_ok attrclean
check "…writing nothing to \$GITHUB_OUTPUT" bash -c "[ ! -s '$TMP/attrclean.gho' ]"
attrcase attrdirs "$(newfile_patch src/b/new.ts; newfile_patch src/gen/client.ts)"
check "attribution: a file under an owned directory and one under an integrator directory → ok" attr_ok attrdirs
attrcase attrstray "$(patch src/a.ts src/c.ts)"
check "attribution: a path no lot owns → exit 1 naming it" attr_refused attrstray "a path no built lot owns: src/c.ts"
DENY='{"reserved": [[13, "exact", "src/c.ts"]]}' attrcase attrdormant "$(patch src/c.ts)"
check "attribution: a dormant lot's file touched → exit 1 naming the lot and the path" \
    attr_refused attrdormant "a path dormant lot #13 owns: src/c.ts"
DENY='{"reserved": [[13, "exact", "src/C.ts"]]}' attrcase attrdormantfold "$(patch src/c.ts)"
check "attribution: the dormant reservation is compared case-folded, as a claim is" \
    attr_refused attrdormantfold "a path dormant lot #13 owns: src/c.ts"
DENY='{"reserved": [[13, "prefix", "src/"]]}' attrcase attrdormantdir "$(patch src/a.ts src/c.ts)"
check "attribution: a built lot's path under a dormant lot's directory is still the built lot's; the rest is dormant" \
    attr_refused attrdormantdir "a path dormant lot #13 owns: src/c.ts"
DENY='{"reserved": [[13, "prefix", "src/"]]}' attrcase attrdormantdirok "$(patch src/a.ts src/index.ts)"
check "…and a patch touching only the built lot's and the integrator's paths there is ok" attr_ok attrdormantdirok
DENY='{"reserved": [[13, "prefix", ""]]}' attrcase attrdormantall "$(patch src/a.ts src/c.ts)"
check "attribution: a skipped lot owning \`*\` makes every stray path dormant" \
    attr_refused attrdormantall "a path dormant lot #13 owns: src/c.ts"
DENY='{"reserved": [[13, "exact", "docs/x.md"]]}' attrcase attrdormantelse "$(patch src/a.ts src/c.ts)"
check "attribution: a dormant reservation elsewhere leaves a stray path unowned" \
    attr_refused attrdormantelse "a path no built lot owns: src/c.ts"
CLAIMS=$'10 src/c.ts\n' attrcase attrclaim "$(patch src/a.ts src/c.ts)"
check "attribution: a path claimed beside the patch is honoured, as lots honours it" attr_ok attrclaim
DENY='{"reserved": [[13, "exact", "src/c.ts"]]}' CLAIMS=$'10 src/c.ts\n' attrcase attrclaimdenied "$(patch src/c.ts)"
check "attribution: a claim on a dormant lot's path is refused" attr_says attrclaimdenied "a lot not built in this run owns"
CLAIMS=$'10 src/index.ts\n' attrcase attrclaimintegrator "$(patch src/a.ts src/index.ts)"
check "attribution: a claim on an integrator path is refused" attr_says attrclaimintegrator "claims an integrator path"
CLAIMS=$'10 src/gen/x.ts\n' attrcase attrclaimintegratordir "$(patch src/a.ts)"
check "…and one under an integrator directory" attr_says attrclaimintegratordir "claims an integrator path"
CLAIMS=$'13 src/c.ts\n' attrcase attrclaimskipped "$(patch src/c.ts)"
check "attribution: a claim for a lot not built in this run is refused" attr_says attrclaimskipped "names a lot not built in this run"
DENY=absent CLAIMS=$'10 src/c.ts\n' attrcase attrclaimnodeny "$(patch src/a.ts src/c.ts)"
check "attribution: with no deny-list beside the plan, a claim is refused" attr_says attrclaimnodeny "deny-list did not reach this job"
DENY=absent attrcase attrnodeny "$(patch src/a.ts)"
check "…while a run claiming nothing needs none" attr_ok attrnodeny
DENY=absent attrcase attrnodenystray "$(patch src/c.ts)"
check "…and with none, a stray path is named as no lot's, never as a dormant one's" \
    attr_refused attrnodenystray "a path no built lot owns: src/c.ts"
PLAN='{"epic": 1, "lots": [{"issue": 10, "owns": ["src/a.ts"]}, {"issue": 11, "owns": ["src/"]}], "skipped": []}' \
    attrcase attroverlap "$(patch src/a.ts)"
check "attribution: a path two lots own → exit 1 naming it" attr_refused attroverlap "a path more than one lot owns: src/a.ts"
attrcase attrnoapply "$(printf 'diff --git a/src/a.ts b/src/a.ts\n--- a/src/a.ts\n+++ b/src/a.ts\n@@ -1 +1 @@\n-nope\n+x\n')"
check "attribution: a patch that does not apply → exit 1" attr_refused attrnoapply "the candidate patch does not apply to the base"
# rawnew <path>: a patch adding <path>, whatever characters it holds.
rawnew() { printf 'diff --git a/%s b/%s\nnew file mode 100644\n--- /dev/null\n+++ b/%s\n@@ -0,0 +1 @@\n+x\n' "$1" "$1" "$1"; }
attrcase attrmention "$(rawnew 'src/@everyone.ts')"
check "attribution: a path with an @ is never printed, only the placeholder" \
    attr_refused attrmention "a path no built lot owns: a path outside the safe character set"
check "…its raw path goes to stderr, JSON-quoted" grep -qF '"src/@everyone.ts"' "$TMP/attrmention.err"
check "…and nowhere on stdout" bash -c "! grep -qF '@everyone' '$TMP/attrmention.out'"
attrcase attrhash "$(rawnew 'src/x#123.ts')"
check "attribution: a path with a # is never printed" \
    attr_refused attrhash "a path no built lot owns: a path outside the safe character set"
attrcase attrsafe "$(rawnew 'src/x_y-z+1.ts')"
check "…while one in the safe set is printed as it is" attr_refused attrsafe "a path no built lot owns: src/x_y-z+1.ts"
attrcase attrbadplan "$(patch src/a.ts)"
printf 'not json' > "$TMP/attrbadplan/plan/plan.json"
(cd "$REPO" && env -i PATH="$ATTR_PATH" "$PY3" -I "$SCRIPT" attribution "$TMP/attrbadplan/cand/agent.patch" "$TMP/attrbadplan/plan/plan.json" \
    >"$TMP/attrbadplan.out" 2>/dev/null); echo $? > "$TMP/attrbadplan.rc"
check "attribution: an unreadable plan → exit 1, never ok" bash -c "grep -qx 1 '$TMP/attrbadplan.rc' && ! grep -qx ok '$TMP/attrbadplan.out'"
(cd "$REPO" && env -i PATH="$ATTR_PATH" "$PY3" -I "$SCRIPT" attribution "$TMP/attrclean/cand/agent.patch" \
    >/dev/null 2>&1); echo $? > "$TMP/attrusage.rc"
check "attribution: a missing argument is a usage error, never ok" bash -c "! grep -qx 0 '$TMP/attrusage.rc'"
# Each attribution rule dropped in turn, replayed on the case that must lose its verdict.
mutant attrnoclaims '        if kind != "unowned" or path in claims:' '        if kind != "unowned":'
CLAIMS=$'10 src/c.ts\n' SCRIPT="$MUT/attrnoclaims" attrcase attrnoclaimsrun "$(patch src/a.ts src/c.ts)"
if attr_ok attrnoclaimsrun; then echo "  FAIL a mutant whose attribution ignores claims still accepts the claimed file"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant whose attribution ignores claims refuses the claimed-file case"; PASS=$((PASS + 1)); fi
mutant attrnodormant '        dormant = reserving_lot(path, deny)' '        dormant = None'
DENY='{"reserved": [[13, "exact", "src/c.ts"]]}' SCRIPT="$MUT/attrnodormant" attrcase attrnodormantrun "$(patch src/c.ts)"
if attr_refused attrnodormantrun "a path dormant lot #13 owns: src/c.ts"; then echo "  FAIL a mutant that never names the dormant lot still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that never names the dormant lot fails the dormant case"; PASS=$((PASS + 1)); fi
mutant attrnointegrator '    if any(owns_path(entry, path) for entry in integrator):
        return "integrator", None' '    if False:
        return "integrator", None'
SCRIPT="$MUT/attrnointegrator" attrcase attrnointegratorrun "$(patch src/a.ts src/index.ts)"
if attr_ok attrnointegratorrun; then echo "  FAIL a mutant that forgets the integrator paths still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that forgets the integrator paths refuses the integrator case"; PASS=$((PASS + 1)); fi

# --- single: one issue's pull request body -------------------------------------
echo "agent-plan-epic single:"
# The model's body names issues it has no business closing; only the lane's
# line, from the event's number, may close one — and exactly one.
SINGLE_BODY=$'Body. Closes #99, fixes #3 and **Closes** #3.\nClosing forms: Closes&#32;#3, Closes&nbsp;#3, <b>Closes</b> #3, **Fixes**: #3.\nA fix for #7 stays prose, and this fixes the layout bug.\n'
# singlecase <name> [script] — env ISSUE (default 29), MODEL_OUTCOME (default
# success), STOP_REASON, REPRODUCTION, NO_BODY=1, SBODY (the model's body).
# No gh and no git on PATH: `single` needs neither.
SINGLE_BIN="$TMP/singlebin"
mkdir -p "$SINGLE_BIN"
ln -s "$(command -v python3)" "$SINGLE_BIN/python3"
singlecase() {
    local name=$1 script=${2:-$SCRIPT}
    mkdir -p "$TMP/$name/agent"
    [ -n "${NO_BODY:-}" ] || printf '%s' "${SBODY-$SINGLE_BODY}" > "$TMP/$name/agent/pr-body.md"
    : > "$TMP/$name.out"
    (cd "$TMP" && env -i PATH="$SINGLE_BIN" GITHUB_OUTPUT="$TMP/$name.out" \
        ISSUE_NUMBER="${ISSUE-29}" FINISHED="${FINISHED-true}" MODEL_OUTCOME="${MODEL_OUTCOME-success}" STOP_REASON="${STOP_REASON-}" \
        REPRODUCTION="${REPRODUCTION-false}" python3 -I "$script" single "$TMP/$name/agent" "$TMP/$name/body" \
        >/dev/null 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
sbody() { grep -qxF -- "$2" "$TMP/$1/body/pr-body.md"; }
single_ok() {
    local f="$TMP/$1/body/pr-body.md"
    grep -qx 0 "$TMP/$1.rc" && grep -q "^Body\\." "$f" && live "$1" 1 body \
        && [ "$(grep -cxF 'Closes #29' "$f")" = 1 ] \
        && grep -qF 'Body. refs #99, refs #3 and **refs** #3.' "$f" \
        && grep -qF 'Closing forms: refs&#32;#3, refs&nbsp;#3, &lt;b>refs&lt;/b> #3, **refs**: #3.' "$f" \
        && grep -qF 'A fix for #7 stays prose, and this fixes the layout bug.' "$f"
}
single_lane_first() {  # <name>: the lane's block, whole, before the model's text
    python3 -I - "$TMP/$1/body/pr-body.md" <<'PY'
import sys
lane, sep, model = open(sys.argv[1], encoding="utf-8").read().partition("\n---\n")
lines = lane.split("\n")
sys.exit(0 if sep and model.strip() and "Body" not in lane
         and "**Issue #29, as the lane recorded it** (composed by `.github/agent-plan-epic`, not by the model):" in lines
         and "Closes #29" in lines else 1)
PY
}

singlecase single
check "one issue: exactly one live closer, the event's issue, from the lane" single_ok single
check "…the lane's block first, then the model's text" single_lane_first single
check "…with no warning on a finished run" bash -c "! grep -q 'WARNING' '$TMP/single/body/pr-body.md'"
check "…and no draft flag written beside it" bash -c "[ \"\$(ls '$TMP/single/body')\" = pr-body.md ]"
SBODY=$'Body.\n\n**Issue #29** Closes #99\n\n<!--\n' singlecase singlecomment
check "a trailing unclosed HTML comment leaves the lane's block first and whole" single_lane_first singlecomment
SBODY=$'Body.\n\n```\n' singlecase singlefence
check "…and so does a trailing unclosed code fence" single_lane_first singlefence
ISSUE="" singlecase singlenonum
check "no issue number from the event refuses, and writes no body" \
    bash -c "grep -qx 1 '$TMP/singlenonum.rc' && test ! -e '$TMP/singlenonum/body/pr-body.md'"
ISSUE="29 #3" singlecase singlebadnum
check "an issue number that is not a whole number refuses" grep -qx 1 "$TMP/singlebadnum.rc"
NO_BODY=1 singlecase singlenobody
check "a finished run with no model body refuses" grep -qx 1 "$TMP/singlenobody.rc"
check "…saying why on stderr" grep -q "pull request body" "$TMP/singlenobody.err"

# An unfinished run: salvaged as a draft that says so, and closes nothing.
unfinished_ok() {  # <name>
    local f="$TMP/$1/body/pr-body.md"
    grep -qx 0 "$TMP/$1.rc" && [ "$(head -1 "$f")" = "> [!WARNING]" ] \
        && grep -qF '> **This run did not finish.**' "$f" && grep -qF 'it closes no issue' "$f" \
        && live "$1" 0 body && sbody "$1" 'Refs #29 — this run did not finish, so it is not closed by this pull request' \
        && python3 -I -c 'import sys; t=open(sys.argv[1]).read(); sys.exit(0 if t.index("[!WARNING]") < t.index("**Issue #29") < t.index("\n---\n") else 1)' "$f"
}
FINISHED=false MODEL_OUTCOME=failure STOP_REASON=error_max_turns singlecase singlestopped
check "a model step that failed: the warning inside the lane block, the issue referenced, never closed" unfinished_ok singlestopped
check "…the note names the outcome and the result subtype" grep -qF '`failure` (result `error_max_turns`)' "$TMP/singlestopped/body/pr-body.md"
check "…owing no RED run, the note does not mention one" bash -c "! grep -q 'RED run' '$TMP/singlestopped/body/pr-body.md'"
FINISHED=false MODEL_OUTCOME=cancelled REPRODUCTION=true singlecase singlecancelled
check "a cancelled model step is unfinished too" unfinished_ok singlecancelled
check "…and one that owed a RED run says it was not held to it" \
    grep -qF 'It was not held to the RED run a `## Reproduction` section owes' "$TMP/singlecancelled/body/pr-body.md"
check "…and with no subtype, it says no result was recorded" grep -qF 'no result recorded' "$TMP/singlecancelled/body/pr-body.md"
FINISHED=false MODEL_OUTCOME=failure NO_BODY=1 singlecase singlestandin
check "an unfinished run with no model body gets the lane's stand-in" \
    bash -c "grep -qx 0 '$TMP/singlestandin.rc' && grep -qF '_(the implementer wrote no pull request body before the run stopped)_' '$TMP/singlestandin/body/pr-body.md'"
check "…and still opens with the warning" bash -c "head -1 '$TMP/singlestandin/body/pr-body.md' | grep -qxF '> [!WARNING]'"
FINISHED=false MODEL_OUTCOME= singlecase singlenooutcome
check "no outcome at all reads as unfinished, never as finished" unfinished_ok singlenooutcome
FINISHED='true ' MODEL_OUTCOME=success singlecase singlespaced
check "only the exact word true is a finished run, whatever the outcome says" unfinished_ok singlespaced
FINISHED= MODEL_OUTCOME=success singlecase singlenoverdict
check "no verdict at all reads as unfinished, a successful outcome notwithstanding" unfinished_ok singlenoverdict
# Finished past the turn cap: the outcome reads `failure`, the run's own result `success`, and the
# implementer's verdict `true`. The body closes the issue with no note: the verdict, not the outcome, decides.
FINISHED=true MODEL_OUTCOME=failure STOP_REASON=success singlecase singlepastcap
check "a run finished past its turn cap closes the issue, with no unfinished note" \
    bash -c "grep -qx 0 '$TMP/singlepastcap.rc' && grep -qxF 'Closes #29' '$TMP/singlepastcap/body/pr-body.md' && ! grep -q 'did not finish' '$TMP/singlepastcap/body/pr-body.md'"
FINISHED=false MODEL_OUTCOME=failure STOP_REASON=$'abc\n' singlecase singlenewline
check "a subtype with a trailing newline is not a word, and is dropped" \
    bash -c "! grep -qF 'result \`abc' '$TMP/singlenewline/body/pr-body.md' && grep -qF 'no result recorded' '$TMP/singlenewline/body/pr-body.md'"
FINISHED=false MODEL_OUTCOME=failure STOP_REASON="$(printf 'a%.0s' $(seq 41))" singlecase singlelong
check "a subtype of 41 characters is dropped" \
    bash -c "! grep -q 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' '$TMP/singlelong/body/pr-body.md' && grep -qF 'no result recorded' '$TMP/singlelong/body/pr-body.md'"
FINISHED=false MODEL_OUTCOME=failure STOP_REASON=$(printf 'a%.0s' $(seq 40)) singlecase singleforty
check "…while one of 40 is printed (the allow case)" grep -qF "result \`$(printf 'a%.0s' $(seq 40))\`" "$TMP/singleforty/body/pr-body.md"
FINISHED=false MODEL_OUTCOME=failure STOP_REASON='x`; Closes #5' singlecase singleforged
check "a forged subtype is never echoed" bash -c "! grep -qF 'Closes #5' '$TMP/singleforged/body/pr-body.md'"
FINISHED=false MODEL_OUTCOME=$'failure\n' singlecase singlenewlineoutcome
check "an outcome with a trailing newline is printed as unknown" grep -qF '`unknown` (' "$TMP/singlenewlineoutcome/body/pr-body.md"

mutant noneutral '    model = neutralise(neutralised(model).rstrip("\n"))' '    model = neutralise(model.rstrip("\n"))'
singlecase noneutral "$MUT/noneutral"
check "the no-neutralise mutant runs" grep -qx 0 "$TMP/noneutral.rc"
if single_ok noneutral; then echo "  FAIL a mutant that skips neutralisation still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that skips neutralisation fails the verdict"; PASS=$((PASS + 1)); fi
mutant alwaysdone '    if os.environ.get("FINISHED", "") == "true":' '    if True:'
FINISHED=false MODEL_OUTCOME=failure singlecase alwaysdone "$MUT/alwaysdone"
check "the always-finished mutant runs" grep -qx 0 "$TMP/alwaysdone.rc"
if unfinished_ok alwaysdone; then echo "  FAIL a mutant that reads every run as finished still passes"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that reads every run as finished fails the verdict"; PASS=$((PASS + 1)); fi

# --- writes outside the issue's `### Owns`: named, never refused ---------------
# The write boundary already held the patch to what the lane may write; an
# issue's Owns is a brief, so a path beyond it is named in the lane's block,
# read off the patch against the checkout (git, from $REPO), and the run goes on.
# newfiles <file>…: a patch adding those files to the base.
newfiles() {
    local f
    for f in "$@"; do mkdir -p "$REPO/$(dirname "$f")"; printf 'new\n' > "$REPO/$f"; done
    git -C "$REPO" add -N -- "$@"
    git -C "$REPO" diff --binary -- "$@"
    git -C "$REPO" rm -q --cached -- "$@" >/dev/null
    for f in "$@"; do rm -f "$REPO/$f"; done
}
# ownscase <name> <issue body> <patch> [script]: `single` from $REPO with git on PATH.
ownscase() {
    local name=$1 script=${4:-$SCRIPT}
    mkdir -p "$TMP/$name/agent"
    printf '%s' "$SINGLE_BODY" > "$TMP/$name/agent/pr-body.md"
    printf '%s\n' "$3" > "$TMP/$name/agent/agent.patch"
    : > "$TMP/$name.out"
    (cd "$REPO" && env -i PATH="$PATH" GITHUB_OUTPUT="$TMP/$name.out" ISSUE_NUMBER=29 ISSUE_BODY="$2" \
        FINISHED=true MODEL_OUTCOME=success python3 -I "$script" single "$TMP/$name/agent" "$TMP/$name/body" \
        >/dev/null 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
OWNS_A=$'Fix it.\n\n### Owns\n- `src/a.ts`\n- their colocated tests\n\n## Tests to land\n- a case\n'
OUTSIDE="> **Written outside the issue's \`### Owns\`**"
owns_has() { grep -qx 0 "$TMP/$1.rc" && grep -qF -- "$OUTSIDE" "$TMP/$1/body/pr-body.md"; }
owns_none() { grep -qx 0 "$TMP/$1.rc" && ! grep -qF -- "$OUTSIDE" "$TMP/$1/body/pr-body.md"; }
owns_line() { grep -F -- "$OUTSIDE" "$TMP/$1/body/pr-body.md"; }
ownscase ownsout "$OWNS_A" "$(patch src/a.ts src/b.ts)"
check "a patch writing beyond the issue's Owns names the path in the body, and still succeeds" owns_has ownsout
check "…naming the path outside" bash -c 'grep -qF "\`src/b.ts\`" <<<"$1"' _ "$(owns_line ownsout)"
check "…not the path it owns" bash -c '! grep -qF "src/a.ts" <<<"$1"' _ "$(owns_line ownsout)"
check "…in French too" grep -qF "Écrit hors du \`### Owns\` de l'issue" "$TMP/ownsout/body/pr-body.md"
check "…inside the lane's block, before the model's text" \
    python3 -I -c 'import sys; t=open(sys.argv[1]).read(); sys.exit(0 if 0 <= t.find("Written outside") < t.find("\n---\n") else 1)' \
    "$TMP/ownsout/body/pr-body.md"
check "…and still closes the issue, and only it" bash -c "[ \"\$(grep -cxF 'Closes #29' '$TMP/ownsout/body/pr-body.md')\" = 1 ]"
ownscase ownsdir $'Fix it.\n\n### Owns\n- src/\n' "$(patch src/a.ts src/b.ts)"
check "a directory in Owns covers every file under it: no note" owns_none ownsdir
ownscase ownsnone $'Fix it.\n\n## Tests to land\n- a case\n' "$(patch src/a.ts src/b.ts)"
check "an issue with no Owns gets no note" owns_none ownsnone
ownscase ownstest "$OWNS_A" "$(patch src/a.ts; newfiles src/a.test.ts)"
check "a colocated test of an owned file is covered by it: no note" owns_none ownstest
ownscase ownsgo $'Fix it.\n\n### Owns\n- `src/x.go`\n' "$(newfiles src/x.go src/x_test.go)"
check "…a Go test beside an owned Go file too" owns_none ownsgo
# A path is the model's text: one that would read as markup or a closing
# keyword is shown as the placeholder, never raw.
ODD='src/a` Fixes #12 `b.ts'
ownscase ownsodd "$OWNS_A" "$(patch src/a.ts; newfiles "$ODD")"
check "a path outside the safe character set is named by the placeholder" \
    bash -c 'grep -qx 0 "$1.rc" && grep -qF "a path outside the safe character set" "$1/body/pr-body.md"' _ "$TMP/ownsodd"
check "…never raw" bash -c '! grep -qF "Fixes #12" "$1/body/pr-body.md"' _ "$TMP/ownsodd"
# Twenty paths at most, and the rest counted, in both languages.
MANY=(); for i in $(seq 1 21); do MANY+=("src/m$i.ts"); done
ownscase ownsmany "$OWNS_A" "$(patch src/a.ts; newfiles "${MANY[@]}")"
check "twenty-one paths outside: twenty named, and one more counted, in English and French" \
    bash -c 'f="$1/body/pr-body.md"; grep -qx 0 "$1.rc" && grep -qF " and 1 more." "$f" && grep -qF " et 1 de plus." "$f" && [ "$(grep -F "Written outside" "$f" | grep -o "\`src/m[0-9]*\.ts\`" | wc -l | tr -d " ")" = 20 ]' _ "$TMP/ownsmany"
# An Owns the grammar ignores whole leaves no note, and says why on stderr.
ownscase ownsbad $'Fix it.\n\n### Owns\n- the front-end files\n' "$(patch src/a.ts)"
check "an Owns entry outside the grammar is ignored, and stderr says so" \
    bash -c 'grep -qx 0 "$1.rc" && grep -qF "owns note: an entry is ignored" "$1.err"' _ "$TMP/ownsbad"
# Some entries outside the grammar, one inside: the paths are still named, but
# the note says those entries were not compared rather than that the issue did
# not list the paths — `src/b.ts (the parser)` may be what the issue meant.
ownscase ownspartial $'Fix it.\n\n### Owns\n- `src/a.ts`\n- src/b.ts (the parser)\n' "$(patch src/a.ts src/b.ts)"
check "an Owns with an entry outside the grammar still names the path outside" owns_has ownspartial
check "…saying the entry was not compared" grep -qF '1 `### Owns` entry was not in the grammar and was not compared' "$TMP/ownspartial/body/pr-body.md"
check "…in French too" grep -qF "1 entrée du \`### Owns\` hors de la grammaire n'a pas été comparée" "$TMP/ownspartial/body/pr-body.md"
check "…and never that the issue did not list it" bash -c '! grep -qF "the issue did not list them" "$1"' _ "$TMP/ownspartial/body/pr-body.md"
ownscase ownsclean $'Fix it.\n\n### Owns\n- `src/a.ts`\n' "$(patch src/a.ts src/b.ts)"
check "…while an Owns read whole still says the issue did not list them" \
    bash -c 'grep -qF "the issue did not list them" "$1" && ! grep -qF "not compared" "$1"' _ "$TMP/ownsclean/body/pr-body.md"
# A patch that does not apply leaves no note, says so, and refuses nothing:
# publish refuses such a patch itself.
ownscase ownsnoapply "$OWNS_A" $'diff --git a/src/zz.ts b/src/zz.ts\n--- a/src/zz.ts\n+++ b/src/zz.ts\n@@ -1 +1 @@\n-x\n+y'
check "a patch that does not apply gets no note, and the body is still composed" owns_none ownsnoapply
check "…and stderr says why" grep -qF "owns note: the patch does not apply" "$TMP/ownsnoapply.err"
# The note read wholesale away, and every path shown raw: the cases above are
# what must notice.
mutant noowns '    lane += owns_note(os.environ.get("ISSUE_BODY", ""), agent_dir)' '    lane += []'
ownscase noowns "$OWNS_A" "$(patch src/a.ts src/b.ts)" "$MUT/noowns"
check "the no-Owns-note mutant runs" grep -qx 0 "$TMP/noowns.rc"
if owns_has noowns; then echo "  FAIL a mutant that drops the Owns note still names the path"; FAIL=$((FAIL + 1))
else echo "  ok   a mutant that drops the Owns note fails the verdict"; PASS=$((PASS + 1)); fi
mutant rawpath '"`%s`" % p if SHOWN_PATH.fullmatch(p) else UNSHOWN_PATH' '"`%s`" % p'
ownscase rawpath "$OWNS_A" "$(patch src/a.ts; newfiles "$ODD")" "$MUT/rawpath"
check "a mutant that shows every path raw prints the model's closing keyword" \
    bash -c 'grep -qx 0 "$1.rc" && grep -qF "Fixes #12" "$1/body/pr-body.md"' _ "$TMP/rawpath"

# --- the checked-in integrator list ------------------------------------------
echo "agent-integrator-paths:"

# The invariant, for a project that names its own registry files: every entry
# is a literal file path or a directory ending in `/`, listed once, that the lane's real write boundary
# lets the agent write under the checked-in allowlist. An entry the boundary
# refuses — not granted, or in the deny core or agent-denied-names — is dead:
# `publish` refuses a patch touching it whatever this list says. AGENTS.md
# names the registry files by role (pipeline step 1: "the shared registry
# files stay the integrator's"), not by path, so which paths they are is the
# project's call; this checks their shape and their reachability, not their
# names. Both lists ship empty, and an empty list is consistent.
consistent() {  # <root>: <root>/.github's integrator list against its own boundary
    (cd "$1" && python3 -I - <<'PY'
import subprocess, sys
def entries(path):
    text = open(path, encoding="utf-8").read()
    return [e for e in ("".join(l.split("#", 1)[0].split()) for l in text.splitlines()) if e]
listed = entries(".github/agent-integrator-paths")
bad = [e for e in listed if set("*?[]") & set(e) or e.startswith("/")
       or any(part in ("", ".", "..") for part in (e[:-1] if e.endswith("/") else e).split("/"))]
if bad or len(listed) != len(set(listed)):
    print("not literal paths, or listed twice: %s" % sorted(bad or listed))
    sys.exit(1)
if not listed:
    sys.exit(0)
run = subprocess.run(["bash", ".github/agent-write-boundary", ".github/agent-allowed-paths"],
                     input="\0".join(listed) + "\0", capture_output=True, text=True, timeout=600)
print(run.stderr)
sys.exit(run.returncode)
PY
    )
}
inconsistent() { ! consistent "$1"; }
check "the checked-in integrator list is consistent with the checked-in allowlist" consistent "$HERE/.."

# The same check on fixtures, so it is shown able to fail.
CROOT="$TMP/consistency"
mkdir -p "$CROOT/.github"
cp "$HERE/agent-write-boundary" "$HERE/agent-denied-names" "$CROOT/.github/"
printf 'src/\npkg/api/routes.go\n' > "$CROOT/.github/agent-allowed-paths"
integrator() { printf '%s' "$1" > "$CROOT/.github/agent-integrator-paths"; }
integrator $'# none yet\n'
check "an empty integrator list is consistent" consistent "$CROOT"
integrator $'src/index.ts\npkg/api/routes.go  # the router table\n'
check "literal paths the allowlist grants are consistent" consistent "$CROOT"
integrator $'lib/index.ts\n'
check "an integrator path the allowlist does not grant is not" inconsistent "$CROOT"
integrator $'src/.github/x.yml\n'
check "…nor one the deny core refuses under a granted directory" inconsistent "$CROOT"
integrator $'src/go.mod\n'
check "…nor one agent-denied-names refuses" inconsistent "$CROOT"
integrator $'src/gen/\n'
check "a directory ending in / that the allowlist grants is consistent" consistent "$CROOT"
integrator $'lib/gen/\n'
check "…one it does not grant is not" inconsistent "$CROOT"
integrator $'src/gen//\n'
check "…nor one with an empty component" inconsistent "$CROOT"
integrator $'src/*.ts\n'
check "…nor a glob" inconsistent "$CROOT"
integrator $'src/index.ts\nsrc/index.ts\n'
check "…nor a path listed twice" inconsistent "$CROOT"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
