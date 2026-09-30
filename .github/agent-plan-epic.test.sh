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
# Answers the four reads the script makes, from $FIX: sub_issues.json (absent:
# none; a `sub_issues_404` file: the API answers 404), pulls.json (a `pulls_error` file: the API errors),
# timeline.json, and issues.json — a map of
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
elif target == "graphql":
    query = next(a[len("query="):] for a in args if a.startswith("query="))
    if "timelineItems" in query:
        print(json.dumps(load("timeline.json")))
    else:
        issues = load("issues.json", {})
        repo, errors = {}, []
        for n in re.findall(r"\bi(\d+): issueOrPullRequest\(", query):
            if n in issues:
                repo["i" + n] = dict({"__typename": "Issue"}, **issues[n])
            else:
                repo["i" + n] = None
                errors.append({"type": "NOT_FOUND", "path": ["repository", "i" + n],
                               "message": "Could not resolve to an issue or pull request with the number of %s." % n})
        answer = {"data": {"repository": repo}}
        shape = load("graphql_error.json")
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
# barrel export and `pkg/api/routes.go` for a router table.
WORK="$TMP/work"
mkdir -p "$WORK/.github"
cp "$HERE/agent-write-boundary" "$HERE/agent-denied-names" "$WORK/.github/"
INTEGRATOR_FIXTURE=$'# fixture\nsrc/index.ts\npkg/api/routes.go\n'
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
        BASE_SHA=abc123 "$@" python3 -I "$SCRIPT" route .github/agent-allowed-paths "$TMP/$name/plan" \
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
check "…having asked GitHub nothing but the sub-issues and the open pull requests" \
    bash -c "! grep -v -e sub_issues -e '/pulls?state=open' '$TMP/single/calls.log' | grep -q ."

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

fixture ordbadcap
run ordbadcap "fix: a bug" "body" AGENT_MAX_OPEN_PRS=0
check "a malformed AGENT_MAX_OPEN_PRS is refused on an ordinary issue" refused ordbadcap
check "…naming the variable" grep -q "AGENT_MAX_OPEN_PRS" "$TMP/ordbadcap.out"

fixture ordpullserr
touch "$TMP/ordpullserr/pulls_error"
run ordpullserr "fix: a bug" "body"
check "an open-PR list that cannot be read refuses an ordinary issue, it does not guess room" refused ordpullserr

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
    "21:$(issue_json 21 'feat: L' 'src/a/inner.ts' none "$TESTS")" \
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
check "a path another lot owns: the later lot is skipped" skipped epic 21 "#10 also owns"
check "an agent pull request already open for the lot: skipped" skipped epic 22 "already open"
check "blocked by a lot that was skipped: skipped too" skipped epic 23 "blocked by #15"
check "a near-miss reproduction heading on a lot: skipped" skipped epic 24 "not exactly \`## Reproduction\`"
check "the lot bodies are handed on as the briefs route read" test -s "$TMP/epic/plan/briefs/11.md"
check "…and no brief for a skipped lot" test ! -e "$TMP/epic/plan/briefs/13.md"
check "the epic body is handed on as the event carried it" grep -q "The plan." "$TMP/epic/plan/epic.md"
check "the base commit travels in the plan" grep -q '"base": "abc123"' "$TMP/epic/plan/plan.json"
SHA10=$(python3 -I -c 'import json,sys,hashlib; print(hashlib.sha256(json.load(open(sys.argv[1]))["10"]["body"].encode()).hexdigest())' "$TMP/epic/issues.json")
check "each lot's body SHA-256 is recorded" grep -q "^lot_shas=10:$SHA10 " "$TMP/epic.out"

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

fixture capped
cp "$TMP/epic/sub_issues.json" "$TMP/epic/issues.json" "$TMP/epic/pulls.json" "$TMP/capped/"
run capped "epic: the feature" "$EPIC_BODY" AGENT_MAX_LOTS=2
check "AGENT_MAX_LOTS keeps the first lots in wave order" out capped "lots=10 12"
check "…and names the rest as over the cap" skipped capped 11 "over the cap of 2"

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
    "130:$(issue_json 130 'x' 'docs/same.md' none "$TESTS")" "131:$(issue_json 131 'x' 'docs/same.md' none "$TESTS")"
run ranked "epic: ranked" $'## Tasks\n- [ ] #100\n- [ ] #10\n- [ ] #131\n- [ ] #130\n' AGENT_MAX_LOTS=1
check "AGENT_MAX_LOTS keeps the first lot of the checklist, not the lowest number" out ranked "lots=100"
check "…and marks the later one over the cap" skipped ranked 10 "over the cap of 1"
check "of two lots owning one path, the later in the checklist is skipped" skipped ranked 130 "#131 also owns"
run ranked "epic: ranked" $'## Tasks\n- [ ] #10\n- [ ] #100\n' AGENT_MAX_LOTS=1
check "…while a checklist in number order still keeps the first" out ranked "lots=10"

# git cannot hold a file and a directory at one path: that is a clash too.
fixture filedir
echo '[{"number":140},{"number":141},{"number":142},{"number":143},{"number":144}]' > "$TMP/filedir/sub_issues.json"
issues filedir "140:$(issue_json 140 'x' 'src/generated' none "$TESTS")" \
    "141:$(issue_json 141 'x' 'src/generated/' none "$TESTS")" \
    "142:$(issue_json 142 'x' 'src/generated/item.ts' none "$TESTS")" \
    "143:$(issue_json 143 'x' 'src/gen' none "$TESTS")" "144:$(issue_json 144 'x' 'src/genx/' none "$TESTS")"
run filedir "epic: filedir" $'## Tasks\n- [ ] #140\n- [ ] #141\n- [ ] #142\n- [ ] #143\n- [ ] #144\n' AGENT_MAX_LOTS=9
check "a file and a directory at one path clash" skipped filedir 141 "#140 also owns"
check "…as do a file and a path beneath it" skipped filedir 142 "#140 also owns"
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
run folded "epic: folded" $'## Tasks\n- [ ] #120\n- [ ] #121\n- [ ] #122\n- [ ] #123\n- [ ] #124\n' AGENT_MAX_LOTS=9
check "two lots owning one path in different case: the later is skipped" skipped folded 121 "#120 also owns"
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

# lotcase <name> <assembled> <lots.txt content> — lot 10 owns a.ts, lot 11 the
# directory src/b/ and b.ts, lot 13 was skipped.
lotcase() {
    local name=$1
    mkdir -p "$TMP/$name/epic" "$TMP/$name/agent"
    cat > "$TMP/$name/epic/plan.json" <<'JSON'
{"epic": 1, "lots": [
  {"issue": 10, "owns": ["src/a.ts"]},
  {"issue": 11, "owns": ["src/b.ts", "src/b/"]}],
 "skipped": [{"issue": 13, "reason": "blocked by #98, which is open and not built in this run"},
  {"issue": 14, "reason": "blocked by an open decision: resolve o/r#12 first"},
  {"issue": 15, "reason": "blocked by an open decision: closes https://github.com/o/r/issues/5"},
  {"issue": 10, "repo": "other/repo", "reason": "in another repository"}]}
JSON
    printf '%s\n' "$2" > "$TMP/$name/agent/agent.patch"
    printf '%s' "$3" > "$TMP/$name/agent/lots.txt"
    printf '%s' "${4:-$MODEL_BODY}" > "$TMP/$name/agent/pr-body.md"
    : > "$TMP/$name.out"
    (cd "$REPO" && env -i PATH="$PATH" GITHUB_OUTPUT="$TMP/$name.out" \
        python3 -I "$SCRIPT" lots "$TMP/$name/epic" "$TMP/$name/agent" "$TMP/$name/lots" \
        >/dev/null 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
body() { grep -qxF -- "$2" "$TMP/$1/lots/pr-body.md"; }
# no_closing <name>: not one live closing keyword anywhere in the body — the
# lane references every lot, and a human closes each after reading.
no_closing() { ! grep -qiE '(close[sd]?|fix(e[sd])?|resolve[sd]?)[*_~`]*(:? +|: *)[*_~`]*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[0-9]|(close[sd]?|fix(e[sd])?|resolve[sd]?)[*_~`]*(:? +|: *)[*_~`]*https?://github\.com/' "$TMP/$1/lots/pr-body.md"; }
MODEL_BODY=$'Body. Fixes #3, closes: o/r#4, RESOLVED https://github.com/o/r/issues/5 and fixed #6.\nA fix for #7 stays prose. _Closes #8_, **Closes** #9, `Fixes` #10, ~~Resolves~~: #11.\n'
# lane_first <name>: the body opens with the lane's whole block, then `---`,
# then the model's text — so nothing the model writes can swallow it.
lane_first() {
    python3 -I - "$TMP/$1/lots/pr-body.md" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
lane, sep, model = text.partition("\n---\n")
want = ["Refs #10 — built by this run; the lane cannot verify it is complete, so a human closes it", "Refs #11 — built by this run; the lane cannot verify it is complete, so a human closes it", "Refs #1", "- #13 — blocked by #98, which is open and not built in this run",
        "- #15 — blocked by an open decision: refs https://github.com/o/r/issues/5"]
sys.exit(0 if text.startswith("**Epic #1, as the lane recorded it**") and sep and model.strip()
         and all(w in lane.split("\n") for w in want) and "Body" not in lane else 1)
PY
}
BUILT=$'10 unverified\n11 unverified\n'

lotcase clean "$(patch src/a.ts src/b.ts)" "$BUILT"
check "every path owned by a built lot passes" grep -qx 0 "$TMP/clean.rc"
check "the model's own text is carried" grep -q "^Body\\." "$TMP/clean/lots/pr-body.md"
check "the body opens with the lane's whole block, before the model's text" lane_first clean
check "a built lot the patch touches is referenced, for a human to close" body clean "Refs #10 — built by this run; the lane cannot verify it is complete, so a human closes it"
check "…both of them" body clean "Refs #11 — built by this run; the lane cannot verify it is complete, so a human closes it"
check "the epic is referenced, never closed" body clean "Refs #1"
check "not one live closing keyword anywhere in the body" no_closing clean
check "the skipped lots are listed with their reasons" body clean "- #13 — blocked by #98, which is open and not built in this run"
check "a skip reason's cross-repository closing phrase is neutralised" body clean "- #14 — blocked by an open decision: refs o/r#12 first"
check "…and its closing URL" body clean "- #15 — blocked by an open decision: refs https://github.com/o/r/issues/5"
check "a foreign skipped sub-issue is shown under its own repository" body clean "- other/repo#10 — in another repository"
check "…never as a local number beside the local lot it shares" bash -c "! grep -q '^- #10 ' '$TMP/clean/lots/pr-body.md' && [ \$(grep -c '^Refs #10 — ' '$TMP/clean/lots/pr-body.md') = 1 ]"
check "the model's closing keywords are neutralised" bash -c "! sed -n '/^---\$/,\$p' '$TMP/clean/lots/pr-body.md' | grep -qiE '(fix(e[sd])?|close[sd]?|resolve[sd]?)[*_~\\\`]*:? +[*_~\\\`]*(o/r)?#[0-9]|resolved https'"
check "…as references" grep -q "Body. refs #3, refs: o/r#4, refs https://github.com/o/r/issues/5 and refs #6." "$TMP/clean/lots/pr-body.md"
check "…wrapped in emphasis or code as well" grep -qF '_refs #8_, **refs** #9, `refs` #10, ~~refs~~: #11.' "$TMP/clean/lots/pr-body.md"
check "…and prose that is not a closing phrase is left alone" grep -q "A fix for #7 stays prose." "$TMP/clean/lots/pr-body.md"

# Under CommonMark a trailing unclosed `<!--` or code fence swallows what
# follows it, so the model's text goes after the lane's block, never before.
lotcase comment "$(patch src/a.ts src/b.ts)" "$BUILT" $'Body.\n\n**Epic #1** Closes #99\n\n<!--\n'
check "a trailing unclosed HTML comment in the model's body leaves the lane's block first and whole" lane_first comment
lotcase fence "$(patch src/a.ts src/b.ts)" "$BUILT" $'Body.\n\n```\n'
check "…and so does a trailing unclosed code fence" lane_first fence
BIG=$(python3 -I -c 'print("Body. " + "x" * 100000)')
lotcase big "$(patch src/a.ts src/b.ts)" "$BUILT" "$BIG"
check "an oversize model body is cut so the whole body stays under the cap" \
    python3 -I -c 'import sys; sys.exit(0 if len(open(sys.argv[1], encoding="utf-8").read()) <= 60000 else 1)' "$TMP/big/lots/pr-body.md"
check "…with the lane's block whole" lane_first big
check "…and the cut said" grep -q "cut here by the lane" "$TMP/big/lots/pr-body.md"
check "a body under the cap is not cut" bash -c "! grep -q 'cut here by the lane' '$TMP/clean/lots/pr-body.md'"
# publish neutralises the body again before `gh pr create`, and every `<`
# grows by three and every mention by one: the cap is measured on the
# neutralised text, or a body under it here is over GitHub's 65536 there.
GROWS=$(python3 -I -c 'print("Body. " + "<@x " * 15000)')
lotcase grows "$(patch src/a.ts src/b.ts)" "$BUILT" "$GROWS"
mkdir -p "$TMP/grown/lots"
python3 -I "$HERE/agent-neutralise" < "$TMP/grows/lots/pr-body.md" > "$TMP/grown/lots/pr-body.md"
check "a near-cap body of < and mentions stays inside GitHub's limit after publish neutralises it" \
    python3 -I -c 'import sys; sys.exit(0 if len(open(sys.argv[1], encoding="utf-8").read()) <= 65536 else 1)' "$TMP/grown/lots/pr-body.md"
check "…because the body is already neutralised, so publish's pass changes nothing" cmp -s "$TMP/grows/lots/pr-body.md" "$TMP/grown/lots/pr-body.md"
check "…with the lane's block whole" lane_first grown
check "…and the cut said, in full" bash -c "tail -n 1 '$TMP/grown/lots/pr-body.md' | grep -qx '_(the implementer.s body was cut here by the lane, at the body-size cap)_'"
lotcase short "$(patch src/a.ts src/b.ts)" "$BUILT" $'A short body, with nothing to escape.\n'
check "a short body is carried unchanged" bash -c "sed -n '/^---\$/,\$p' '$TMP/short/lots/pr-body.md' | tail -n +3 | cmp -s - <(printf 'A short body, with nothing to escape.\n')"

lotcase stray "$(patch src/a.ts src/c.ts)" "$BUILT"
check "a path no lot owns refuses the publish" refused stray
check "…with a fixed problem that names no path" bash -c "grep -q 'no lot built in this run owns' '$TMP/stray.out' && ! grep -q 'c.ts' '$TMP/stray.out'"
check "…while the log names it" grep -q "src/c.ts" "$TMP/stray.err"
check "…and no body is written" test ! -e "$TMP/stray/lots/pr-body.md"

lotcase integrator "$(patch src/a.ts src/index.ts)" "$BUILT"
check "an integrator path owned by no lot is accepted" grep -qx 0 "$TMP/integrator.rc"
check "…and a lot the patch never touches is not closed" body integrator "Refs #11 — the patch touches none of the paths it owns, so it is not closed by this pull request"

lotcase dir "$(mkdir -p "$REPO/src/b"; printf 'x\n' > "$REPO/src/b/new.ts"; git -C "$REPO" add -N src/b/new.ts; git -C "$REPO" diff --binary; git -C "$REPO" rm -q --cached src/b/new.ts; rm -rf "$REPO/src/b")" "$BUILT"
check "a new file under a lot's owned directory is that lot's" body dir "Refs #11 — built by this run; the lane cannot verify it is complete, so a human closes it"

# A lot's status comes from the lots job's trusted step, and no status closes
# a lot: nothing there can tell a complete lot from a partial one. Anything
# but the three words it may say reads as unknown — `merged` included.
lotcase statuses "$(patch src/a.ts src/b.ts)" $'10 empty\n11 garbage\n'
check "a lot whose branch carries no commit is referenced, not closed" body statuses "Refs #10 — its branch carries no commit of its own, so it is not closed by this pull request"
check "a status Collect may not write reads as unknown" body statuses "Refs #11 — the run did not say whether its branch was merged, so it is not closed by this pull request"
lotcase unmerged "$(patch src/a.ts)" $'10 not-merged\n'
check "a lot whose branch was not merged is referenced" body unmerged "Refs #10 — its branch was not merged into the change, so it is not closed by this pull request"
check "…and one with no status at all too" body unmerged "Refs #11 — the run did not say whether its branch was merged, so it is not closed by this pull request"
lotcase oldmerged "$(patch src/a.ts src/b.ts)" $'10 merged\n11 unverified\n'
check "\`merged\` is no longer a status: it reads as unknown, never as a close" body oldmerged "Refs #10 — the run did not say whether its branch was merged, so it is not closed by this pull request"
for c in clean integrator dir statuses unmerged oldmerged; do
    check "no status closes a lot ($c)" no_closing "$c"
done

# A rename is its delete and its add, so a lot cannot move a file it does not
# own into a path it does.
mkdir -p "$REPO/src/b"
git -C "$REPO" mv src/c.ts src/b/c.ts
RENAME=$(git -C "$REPO" diff --cached -M --binary)
git -C "$REPO" reset -q --hard
lotcase renamed "$RENAME" "$BUILT"
check "a rename out of a path no lot owns refuses, whatever its destination" refused renamed

lotcase twoowners "$(patch src/a.ts)" "$BUILT"
python3 -I - "$TMP/twoowners/epic/plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1])); plan["lots"][1]["owns"].append("src/")
json.dump(plan, open(sys.argv[1], "w"))
PY
(cd "$REPO" && env -i PATH="$PATH" GITHUB_OUTPUT="$TMP/twoowners.out" \
    python3 -I "$SCRIPT" lots "$TMP/twoowners/epic" "$TMP/twoowners/agent" "$TMP/twoowners/lots" >/dev/null 2>&1)
echo $? > "$TMP/twoowners.rc"
check "a path two lots own refuses, rather than going to the first" refused twoowners
check "…with a fixed problem" grep -q "owned by more than one lot" "$TMP/twoowners.out"

# A lot may own a directory holding a registry file; the file stays the
# integrator's, so a change to it alone does not close the lot.
mkdir -p "$REPO/pkg/api"
printf 'routes\n' > "$REPO/pkg/api/routes.go"
printf 'h\n' > "$REPO/pkg/api/handler.go"
git -C "$REPO" add -A && git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm api
apicase() {  # <name> <assembled>
    lotcase "$1" "$2" $'10 unverified\n11 unverified\n12 unverified\n'
    python3 -I - "$TMP/$1/epic/plan.json" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1])); plan["lots"].append({"issue": 12, "owns": ["pkg/api/"]})
json.dump(plan, open(sys.argv[1], "w"))
PY
    (cd "$REPO" && env -i PATH="$PATH" GITHUB_OUTPUT="$TMP/$1.out" \
        python3 -I "$SCRIPT" lots "$TMP/$1/epic" "$TMP/$1/agent" "$TMP/$1/lots" >/dev/null 2>"$TMP/$1.err")
    echo $? > "$TMP/$1.rc"
}
apicase apionly "$(patch pkg/api/routes.go)"
check "a registry file under an owned directory is accepted" grep -qx 0 "$TMP/apionly.rc"
check "…and a change to it alone does not close the lot" body apionly "Refs #12 — the patch touches none of the paths it owns, so it is not closed by this pull request"
apicase apiboth "$(patch pkg/api/routes.go pkg/api/handler.go)"
check "a registry file beside a lot file: the lot is built by its own file" body apiboth "Refs #12 — built by this run; the lane cannot verify it is complete, so a human closes it"

lotcase noapply "garbage that is not a patch" "$BUILT"
check "an assembled patch that does not apply refuses" refused noapply

# --- the checked-in integrator list ------------------------------------------
echo "agent-integrator-paths:"

# The invariant, for a project that names its own registry files: every entry
# is a literal file path, listed once, that the lane's real write boundary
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
bad = [e for e in listed if e.endswith("/") or set("*?[]") & set(e) or e.startswith("/")
       or any(part in ("", ".", "..") for part in e.split("/"))]
if bad or len(listed) != len(set(listed)):
    print("not literal file paths, or listed twice: %s" % sorted(bad or listed))
    sys.exit(1)
if not listed:
    sys.exit(0)
run = subprocess.run(["bash", ".github/agent-write-boundary", ".github/agent-allowed-paths"],
                     input="\0".join(listed) + "\0", capture_output=True, text=True, timeout=60)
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
integrator $'src/\n'
check "…nor a directory" inconsistent "$CROOT"
integrator $'src/*.ts\n'
check "…nor a glob" inconsistent "$CROOT"
integrator $'src/index.ts\nsrc/index.ts\n'
check "…nor a path listed twice" inconsistent "$CROOT"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
