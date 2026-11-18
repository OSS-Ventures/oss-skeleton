#!/usr/bin/env bash
# Tests for .github/agent-close-done-issues, against a fake gh, and for the
# workflow that runs it, .github/workflows/close-done-issues.yml: its structure
# (each check proven able to fail by a mutant of the real file) and its `run:`
# glue, executed against the same fake gh. Hermetic: no network, no real gh.
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
SCRIPT="$HERE/agent-close-done-issues"
WORKFLOW="$HERE/workflows/close-done-issues.yml"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
refs() { printf '%s\0' "$1" >> "$TMP/corpus"; printf '%s' "$1" | python3 -I "$SCRIPT" refs | tr '\n' ' ' | sed 's/ $//'; }
eq() { [ "$1" = "$2" ]; }

echo "agent-close-done-issues refs"
check "a comma list after one keyword names every issue" eq "$(refs 'Closes #173, #174, #175 and #176')" "173 174 175 176"
check "one keyword per line, each read" eq "$(refs $'Closes #224\nfixes #225\nResolved: #226')" "224 225 226"
check "Refs closes nothing" eq "$(refs 'Refs #223 — still open: #232')" ""
check "the list stops at prose" eq "$(refs 'Closes #211 — every issue it lists is closed, see #9')" "211"
check "a keyword inside a word is not one" eq "$(refs 'encloses #5, prefixes #6')" ""
check "…while the keyword as a word, in any case, still is" eq "$(refs 'CLOSES #5, fixed #6')" "5 6"
check "a repeated number is named once" eq "$(refs 'Closes #7. Also fixes #7.')" "7"
check "an Oxford comma does not end the list" eq "$(refs 'Closes #1, #2, and #3')" "1 2 3"
check "a bare space is not a separator" eq "$(refs 'Fixes #12 #13')" "12"
check "a comma before et or & does not end the list" eq "$(refs 'Fixes #4, et #5, & #6')" "4 5 6"
check "a cross-repository reference is not this repository's issue" eq "$(refs 'Closes o/other#8')" ""
# GitHub reads no keyword inside code or an HTML comment: each form, once
# inside (not closed) and once beside the same keyword outside (closed).
check "a keyword in an inline code span is not read" eq "$(refs 'Quoting `Closes #13` here')" ""
check "…while the same keyword outside it, in the same body, is" eq "$(refs 'Quoting `Closes #13` here. Closes #12')" "12"
check "a keyword in a double-backtick code span is not read" eq "$(refs 'See ``Closes #13 `x` `` then Closes #12')" "12"
check "a keyword in a backtick-fenced block is not read" eq "$(refs $'```\nCloses #13\n```')" ""
check "…while the same keyword before the fence is" eq "$(refs $'Closes #12\n```sh\nCloses #13\n```')" "12"
check "a keyword in a tilde-fenced block is not read" eq "$(refs $'~~~\nCloses #13\n~~~')" ""
check "…while the same keyword before the fence is" eq "$(refs $'Closes #12\n~~~\nCloses #13\n~~~')" "12"
check "a shorter fence inside a longer one reads nothing after either" eq "$(refs $'Closes #12\n````\n```\nCloses #13\n````\nCloses #14')" "12"
check "a keyword in an HTML comment is not read" eq "$(refs $'<!-- Closes #13 -->')" ""
check "…while the same keyword outside it is, the comment spanning lines" eq "$(refs $'<!--\nCloses #13\n-->\nCloses #12')" "12"
# Everything refs returns must be a closing form GitHub honours: dropping a
# span or a comment never makes a keyword and a number adjacent that were not.
check "a code span between the keyword and the number does not join them" eq "$(refs 'Fixes `x` #3')" ""
check "an HTML comment between them does not join them" eq "$(refs 'Fixes <!-- a>b --> #13')" ""
check "…nor one spanning lines" eq "$(refs $'Fixes <!--\nx\n--> #14')" ""
check "…nor a span after a span" eq "$(refs 'see `x` Closes `y` #15')" ""
check "a span before the keyword does not make it one" eq "$(refs 'pre`x`Closes #16')" ""
check "…while a human list beside nothing stripped still reads whole" eq "$(refs 'Closes #5, #6')" "5 6"
check "…and a keyword on the line after a code span still reads" eq "$(refs $'Quoting `x` here\nFixes #7')" "7"
# An epic pull request's footer, in the shape the Maestro publisher writes: a
# `Closes` line per lot the change finishes, a `Refs` line for a lot it leaves
# open, and `Refs` on the epic itself, which only the epic's own closing-state
# check may close. Prose of the change's own comes before it.
FOOTER=$'Implements the export lots. Fixes `the bug` #42\n\nCloses #11\nCloses #12\nRefs #13 \xe2\x80\x94 the change leaves the paths it owns untouched, so it is not closed by this pull request\nRefs #10 \xe2\x80\x94 lots it lists are left open, so the epic is not closed by this pull request'
check "an epic pull request's footer names every lot it closes and neither a Refs lot nor the epic" eq "$(refs "$FOOTER")" "11 12"
check "…and when every lot is closed, its Closes line on the epic is read too" eq "$(refs "$FOOTER"$'\nCloses #10 \xe2\x80\x94 every lot it lists is closed')" "11 12 10"
# A line indented four columns or more is never read: an indented code block
# is code to GitHub, and telling it from a list continuation needs a Markdown
# parser — doubt goes to closing less: a missed closer leaves an issue open, as before.
check "an indented code block at the start of the body is not read" eq "$(refs $'    Closes #42')" ""
check "…nor one after a blank line" eq "$(refs $'Notes:\n\n    Closes #42\n\nCloses #8')" "8"
check "…nor one indented by a tab" eq "$(refs $'Notes:\n\n\tCloses #42')" ""
check "…nor one right after a fenced block" eq "$(refs $'text\n```\nx\n```\n    Closes #42')" ""
check "…nor one nested deep enough inside a list item" eq "$(refs $'- a\n\n      Closes #42')" ""
check "a list item still reads" eq "$(refs $'- Closes #8')" "8"
check "a normal line still reads" eq "$(refs $'Some text\nCloses #9')" "9"
check "an indented line continuing a paragraph is not read either: doubt closes less" eq "$(refs $'Some text\n    Closes #10')" ""
check "…nor an indented paragraph inside a list item" eq "$(refs $'- a\n\n    Closes #11')" ""
check "an indented line after a heading that ends a list is not read" eq "$(refs $'- item\n# Heading\n    Closes #42')" ""
check "a list item indented under three columns still reads" eq "$(refs $'   - Closes #12')" "12"
# From the first line holding a fence marker on, nothing is read: which
# container a fence belongs to, and so where it ends, needs a Markdown parser,
# and a fence closed in the wrong place reads code as a closer.
check "a closer before any fence reads" eq "$(refs $'Closes #5, #6\n\n```\nx\n```')" "5 6"
check "nothing after a fence in a blockquote is read" eq "$(refs $'> ```\n> Closes #40\n> ```\n\nCloses #5, #6')" ""
check "a quoted fence inside a fence never closes it" eq "$(refs $'```\n> ```\nCloses #42\n```')" ""
check "a deeper quoted fence never closes a shallower one" eq "$(refs $'> ```\n>> ```\n> Closes #42\n> ```')" ""
check "an unquoted fence after a quoted one opens code, never reads it" eq "$(refs $'> ```\n> x\n```\nCloses #42')" ""
check "a fence inside a list item is code" eq "$(refs $'- ```\n  Closes #42\n  ```')" ""
check "…an ordered one too" eq "$(refs $'1. ```\n   Closes #42\n   ```')" ""
check "a backtick in the info string does not flip the fence" eq "$(refs $'``` a`b\nCloses #5\n```\nCloses #42\n```')" ""
check "tildes count as a fence marker" eq "$(refs $'Closes #7\n~~~\nCloses #42')" "7"
check "a lone carriage return is a line break, never a join" eq "$(refs $'Fi\rxes #42')" ""
check "…and a CRLF body still reads its closer" eq "$(refs $'Intro\r\nCloses #13\r\n')" "13"
check "a body naming nothing prints no number and succeeds" eq "$(printf 'no keyword here' | python3 -I "$SCRIPT" refs | tr -d '[:space:]'; echo "rc=${PIPESTATUS[1]}")" "rc=0"
check "an unknown subcommand is refused" bash -c '! python3 -I "$1" frobnicate </dev/null' _ "$SCRIPT"

# The fake gh: issue states in $TMP/state/<n> (open|closed|closed:<reason>|pr|pr:merged|pr:closed),
# parents in $TMP/parent/<n> (a number, or <owner/repo>:<number>), sub-issues in
# $TMP/subs/<epic> (space-separated numbers), bodies in $TMP/body/<n>. Every close is appended to
# $TMP/closed and its comment to $TMP/comments.
mkdir -p "$TMP/bin" "$TMP/state" "$TMP/parent" "$TMP/subs" "$TMP/body"
cat > "$TMP/bin/gh" <<'SH'
#!/usr/bin/env bash
S="$FAKE"
if [ "$1" = issue ] && [ "$2" = close ]; then
    echo "$3" >> "$S/closed"; echo closed:completed > "$S/state/$3"
    echo "✓ Closed issue o/r#$3 (a title)"  # the real gh prints this line; it is not JSON
    while [ $# -gt 0 ]; do [ "$1" = --comment ] && echo "$2" >> "$S/comments"; shift; done
    exit 0
fi
[ "$1" = api ] || { echo "fake gh: unexpected $*" >&2; exit 2; }
st_json() {
    local v; v=$(cat "$S/state/$1")
    case "$v" in
      pr) printf '"state":"open","state_reason":null,"pull_request":{"url":"u","merged_at":null}'; return ;;
      pr:merged) printf '"state":"closed","state_reason":null,"pull_request":{"url":"u","merged_at":"2026-01-01T00:00:00Z"}'; return ;;
      pr:closed) printf '"state":"closed","state_reason":null,"pull_request":{"url":"u","merged_at":null}'; return ;;
    esac
    printf '"state":"%s","state_reason":"%s"' "${v%%:*}" "$([ "${v#*:}" = "$v" ] && echo completed || echo "${v#*:}")"
}
path=$2
case "$path" in
  */parent)
    n=$(echo "$path" | sed -E 's#.*/issues/([0-9]+)/parent#\1#')
    [ -f "$S/parent/$n" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    p=$(cat "$S/parent/$n"); repo=o/R
    case "$p" in *:*) repo=${p%%:*}; p=${p#*:} ;; esac
    printf '{"number":%s,%s,"repository_url":"https://api.github.com/repos/%s"}\n' "$p" "$(st_json "$p")" "$repo" ;;
  */sub_issues*)
    e=$(echo "$path" | sed -E 's#.*/issues/([0-9]+)/sub_issues.*#\1#')
    sep=""; printf '['; for s in $(cat "$S/subs/$e"); do printf '%s{"number":%s,%s}' "$sep" "$s" "$(st_json "$s")"; sep=,; done; printf ']\n' ;;
  */issues/*)
    n=${path##*/}
    [ -f "$S/state/$n" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
    body='""'; [ -f "$S/body/$n" ] && body=$(python3 -c 'import json,sys; print(json.dumps(open(sys.argv[1]).read()))' "$S/body/$n")
    printf '{"number":%s,%s,"body":%s}\n' "$n" "$(st_json "$n")" "$body" ;;
  *) echo "fake gh: unexpected $*" >&2; exit 2 ;;
esac
SH
chmod +x "$TMP/bin/gh"
reset() { : > "$TMP/closed"; : > "$TMP/comments"; }
run() { reset; PATH="$TMP/bin:$PATH" FAKE="$TMP" GH_REPO=o/r PR=9 python3 -I "$SCRIPT" close "$@" > "$TMP/out" 2>&1; echo $? > "$TMP/rc"; }
closed() { [ "$(sort -n "$TMP/closed" | tr '\n' ' ' | sed 's/ $//')" = "$1" ]; }
rc() { grep -qx "$1" "$TMP/rc"; }

echo "agent-close-done-issues close"
# Epic 1 with lots 2, 3; lot 3 already closed; lot 2 still open.
for n in 1 2; do echo open > "$TMP/state/$n"; done; echo closed > "$TMP/state/3"
echo 1 > "$TMP/parent/2"; echo 1 > "$TMP/parent/3"; echo "2 3" > "$TMP/subs/1"
run 2
check "the open lot is closed, then its epic once every sub-issue is closed" closed "1 2"
check "…and the run is green" rc 0
check "…and the comment names the merge that did it" grep -q "the merge of #9" "$TMP/comments"

# Epic 10 with lots 11, 12, both open; only 11 is named.
for n in 10 11 12; do echo open > "$TMP/state/$n"; done
echo 10 > "$TMP/parent/11"; echo 10 > "$TMP/parent/12"; echo "11 12" > "$TMP/subs/10"
run 11
check "an epic with a sub-issue still open stays open" closed "11"

# An already-closed lot (closed by GitHub's own keyword) still cascades.
echo open > "$TMP/state/20"; echo closed > "$TMP/state/21"
echo 20 > "$TMP/parent/21"; echo "21" > "$TMP/subs/20"
run 21
check "a lot GitHub already closed still closes its finished epic" closed "20"

# An epic already closed is not closed again.
echo closed > "$TMP/state/25"; echo closed > "$TMP/state/26"
echo 25 > "$TMP/parent/26"; echo "26" > "$TMP/subs/25"
run 26
check "an epic already closed is left alone" closed ""

# A number that does not exist is reported, the rest still handled, the run red.
echo open > "$TMP/state/30"
run 999 30
check "an unreadable issue does not stop the others" closed "30"
check "…and turns the run red" rc 1

# A lot closed as not planned is not delivered: the epic stays open.
echo open > "$TMP/state/40"; echo open > "$TMP/state/41"; echo closed:not_planned > "$TMP/state/42"
echo 40 > "$TMP/parent/41"; echo 40 > "$TMP/parent/42"; echo "41 42" > "$TMP/subs/40"
run 41
check "an epic with a lot closed as not planned stays open" closed "41"

# A number that is a pull request is not closed; an issue beside it is.
echo pr > "$TMP/state/50"; echo open > "$TMP/state/51"
run 50 51
check "a pull request named by a keyword is left alone, the issue beside it closed" closed "51"
check "…and the run is green" rc 0

# A parent in another repository is not ours to close; one in ours, whatever
# the case of its name, is.
echo open > "$TMP/state/60"; echo open > "$TMP/state/61"
echo "x/other:60" > "$TMP/parent/61"; echo "61" > "$TMP/subs/60"
run 61
check "a parent epic in another repository is left alone" closed "61"
echo open > "$TMP/state/62"; echo open > "$TMP/state/63"
echo "O/r:62" > "$TMP/parent/63"; echo "63" > "$TMP/subs/62"
run 63
check "…while one in this repository, named in another case, is closed" closed "62 63"

# gh issue close prints a human line, not JSON: a second close in the same run
# still happens.
for n in 85 86; do echo open > "$TMP/state/$n"; done
run 85 86
check "two issues closed in one run are both closed" closed "85 86"
check "…and the run is green" rc 0

# The epic's `## Tasks` counts beside its sub-issues, as a person counts them.
# Epic 90: sub-issue 91, and a Tasks-only #94 still open.
for n in 90 91 94; do echo open > "$TMP/state/$n"; done
echo 90 > "$TMP/parent/91"; echo "91" > "$TMP/subs/90"
printf '## Tasks\n- [ ] #91 the lot\n- [ ] #94 a task that is no sub-issue\n' > "$TMP/body/90"
run 91
check "an epic whose Tasks list an open issue stays open, its sub-issues all closed" closed "91"
# Epic 95: sub-issue 96, Tasks-only #97 closed as completed.
for n in 95 96; do echo open > "$TMP/state/$n"; done; echo closed > "$TMP/state/97"
echo 95 > "$TMP/parent/96"; echo "96" > "$TMP/subs/95"
printf '## Tasks\n- [x] #97 done earlier\n- [ ] #96 the lot\n' > "$TMP/body/95"
run 96
check "an epic closes once its Tasks and sub-issues are all closed as completed" closed "95 96"
# Epic 100: a Tasks-only #102 closed as not planned.
for n in 100 101; do echo open > "$TMP/state/$n"; done; echo closed:not_planned > "$TMP/state/102"
echo 100 > "$TMP/parent/101"; echo "101" > "$TMP/subs/100"
printf '## Tasks\n- [ ] #101 the lot\n- [ ] #102 dropped\n' > "$TMP/body/100"
run 101
check "an epic whose Tasks list an issue closed as not planned stays open" closed "101"
# Epic 105: a Tasks line this script cannot read as this repository's issue
# (another repository, a task never filed) is a doubt, and a doubt keeps the
# epic open: doubt closes nothing.
for n in 105 106; do echo open > "$TMP/state/$n"; done
echo 105 > "$TMP/parent/106"; echo "106" > "$TMP/subs/105"
printf '## Tasks\n- [ ] #106 the lot\n- [ ] x/other#9 upstream\n' > "$TMP/body/105"
run 106
check "a Tasks line in another repository keeps the epic open" closed "106"
# A Tasks entry that is a pull request is done once merged
# and not done while open or closed unmerged.
for n in 110 111; do echo open > "$TMP/state/$n"; done; echo pr:merged > "$TMP/state/112"
echo 110 > "$TMP/parent/111"; echo "111" > "$TMP/subs/110"
printf '## Tasks\n- [ ] #111 the lot\n- [x] #112 a merged pull request\n' > "$TMP/body/110"
run 111
check "an epic whose Tasks list a merged pull request closes" closed "110 111"
for n in 115 116; do echo open > "$TMP/state/$n"; done; echo pr:closed > "$TMP/state/117"
echo 115 > "$TMP/parent/116"; echo "116" > "$TMP/subs/115"
printf '## Tasks\n- [ ] #116 the lot\n- [ ] #117 a pull request closed unmerged\n' > "$TMP/body/115"
run 116
check "an epic whose Tasks list a pull request closed unmerged stays open" closed "116"
for n in 120 121; do echo open > "$TMP/state/$n"; done; echo pr > "$TMP/state/122"
echo 120 > "$TMP/parent/121"; echo "121" > "$TMP/subs/120"
printf '## Tasks\n- [ ] #121 the lot\n- [ ] #122 an open pull request\n' > "$TMP/body/120"
run 121
check "an epic whose Tasks list an open pull request stays open" closed "121"
echo pr:merged > "$TMP/state/125"
run 125
check "a merged pull request named by a keyword is still not closed" closed ""

# --- the workflow -------------------------------------------------------------
# Structure first: a checker run on the real file, which must pass, and on one
# mutant per rule, each of which must fail — a check no mutant can turn red is
# a check that holds nothing. From /, as agent-workflows.test.sh runs, so a
# yaml.py in the checkout cannot stand in for PyYAML.
echo "close-done-issues.yml"
cat > "$TMP/structure.py" <<'PY'
import re, sys
try:
    import yaml
except ImportError:
    sys.exit("needs PyYAML (pip install pyyaml); refusing to report green with no checks run")

GATE_IF = ("(github.event_name == 'issues' && github.event.issue.state_reason == 'completed') "
           "|| (github.event_name == 'pull_request' "
           "&& github.event.pull_request.merged == true "
           "&& github.event.pull_request.base.ref == github.event.repository.default_branch "
           "&& contains(github.event.pull_request.body, '#') "
           "&& (contains(github.event.pull_request.body, 'close') "
           "|| contains(github.event.pull_request.body, 'fix') "
           "|| contains(github.event.pull_request.body, 'resolve')))")
GROUP = "close-done-issues-${{ github.event.pull_request.number || github.event.issue.number }}"
# The script and what it loads by path: agent-issue-brief's `## Tasks` reader.
SPARSE = ".github/agent-close-done-issues\n.github/agent-issue-brief\n"
CHECKOUT_WITH = {"ref": "${{ github.event.repository.default_branch }}",
                 "sparse-checkout": SPARSE,
                 "sparse-checkout-cone-mode": False, "persist-credentials": False}
# Event text reaches the step through env, never through the `run:` text.
STEP_ENV = {"GH_TOKEN": "${{ github.token }}", "GH_REPO": "${{ github.repository }}",
            "PR": "${{ github.event.pull_request.number }}",
            "PR_BODY": "${{ github.event.pull_request.body }}",
            "ISSUE": "${{ github.event.issue.number }}"}
PIN = re.compile(r"^\s*-?\s*uses:\s*(actions/checkout@[0-9a-f]{40} # \S+)\s*$", re.M)


def problems(text, gate_text):
    out = []
    w = yaml.safe_load(text) or {}
    on = w.get("on", w.get(True))
    if on != {"pull_request": {"types": ["closed"]}, "issues": {"types": ["closed"]}}:
        out.append("triggers: a closed pull request and a closed issue, no branch filter, nothing else")
    if w.get("permissions") != {}:
        out.append("permissions: {} at the top")
    c = w.get("concurrency") or {}
    if c.get("group") != GROUP or c.get("cancel-in-progress") is not False:
        out.append("one concurrency group per pull request or issue, never cancelled")
    jobs = w.get("jobs") or {}
    if list(jobs) != ["close"]:
        return out + ["exactly one job, `close`"]
    j = jobs["close"]
    if j.get("if") != GATE_IF:
        out.append("the job runs on a closed issue or a merge into the default branch, and nothing else")
    if j.get("permissions") != {"contents": "read", "issues": "write"}:
        out.append("the job holds contents: read and issues: write, nothing more")
    if j.get("runs-on") != "ubuntu-slim":
        out.append("the job runs on ubuntu-slim")
    timeout = j.get("timeout-minutes")
    if type(timeout) is not int or not 1 <= timeout <= 15:
        out.append("its timeout is an integer from 1 to 15 (the slim runner's limit)")
    st = j.get("steps") or []
    if len(st) != 2:
        return out + ["two steps: the checkout and the close"]
    pins = set(PIN.findall(gate_text))
    mine = PIN.findall(text)
    if len(pins) != 1 or mine != list(pins):
        out.append("the checkout is the skeleton's own pin of actions/checkout, tag comment included")
    if st[0].get("with") != CHECKOUT_WITH:
        out.append("the checkout is the default branch, sparse to the script, persisting no credential")
    if st[1].get("env") != STEP_ENV:
        out.append("the close step's env is exactly the event fields it reads and the job token")
    for s in st:
        if "${{" in str(s.get("run", "")):
            out.append("no expression is interpolated into a `run:`")
    if "secrets." in text:
        out.append("no secret but the job token")
    run = str(st[1].get("run", ""))
    if "python3 -I .github/agent-close-done-issues refs" not in run \
            or "python3 -I .github/agent-close-done-issues close $numbers" not in run:
        out.append("the step runs the script's refs and close, isolated")
    return out


real, gate = open(sys.argv[1]).read(), open(sys.argv[2]).read()
mode = sys.argv[3]
if mode == "real":
    p = problems(real, gate)
    print("\n".join(p))
    sys.exit(1 if p else 0)
# mutant <old> <new>: the substitution must change the file, and the checker
# must then refuse it.
old, new = sys.argv[4], sys.argv[5]
if old not in real:
    sys.exit("mutant does not apply: %r" % old)
found = problems(real.replace(old, new, 1), gate)
if mode == "allowed":  # the substitution must leave no problem
    sys.exit(1 if found else 0)
sys.exit(0 if found else 1)
PY
# The skeleton's own checkout pin is read off the owned gate template, never the
# rendered gate.yml: a project's .skeleton/project.json may add steps that check
# out another repository at another pin.
gate_template() { printf '%s/.skeleton/templates/.github/workflows/gate.yml' "$1"; }  # <root>
structure_in() { local root=$1; shift; (cd / && python3 "$TMP/structure.py" "$WORKFLOW" "$(gate_template "$root")" "$@"); }
structure() { structure_in "$ROOT" "$@"; }
mutant() {  # <label> <old> <new>
    check "refused: $1" structure mutant "$2" "$3"
}
check "the workflow as shipped passes every structure rule" structure real
GP=$TMP/gproj; mkdir -p "$GP/.github/workflows" "$(dirname "$(gate_template "$GP")")"
cp "$(gate_template "$ROOT")" "$(gate_template "$GP")"
SECOND_PIN='        uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803 # v6.1.0'
{ cat "$HERE/workflows/gate.yml"; printf '%s\n' "$SECOND_PIN"; } > "$GP/.github/workflows/gate.yml"
check "a project's rendered gate.yml checking out another repository at another pin leaves the verdict alone" structure_in "$GP" real
printf '%s\n' "$SECOND_PIN" >> "$(gate_template "$GP")"
check "…while a gate template with a second checkout pin is still refused (must remain refused)" eval '! structure_in "$GP" real'
if [ -f "$WORKFLOW" ]; then
mutant "a branch filter naming main" $'    types: [closed]\n  issues:' $'    types: [closed]\n    branches: [main]\n  issues:'
mutant "a dispatch trigger" $'  issues:\n    types: [closed]' $'  issues:\n    types: [closed]\n  workflow_dispatch:'
mutant "no closed-issue trigger" $'  issues:\n    types: [closed]\n' ''
mutant "the prefilter dropped" "&& contains(github.event.pull_request.body, '#') && (contains(github.event.pull_request.body, 'close') || contains(github.event.pull_request.body, 'fix') || contains(github.event.pull_request.body, 'resolve'))" ""
mutant "the issue's state_reason dropped" "github.event_name == 'issues' && github.event.issue.state_reason == 'completed'" "github.event_name == 'issues'"
mutant "the # term dropped" "&& contains(github.event.pull_request.body, '#') " ""
mutant "the close verb dropped" "contains(github.event.pull_request.body, 'close') || " ""
mutant "the fix verb dropped" "contains(github.event.pull_request.body, 'fix') || " ""
mutant "the resolve verb dropped" " || contains(github.event.pull_request.body, 'resolve')" ""
mutant "a merge into any branch" "&& github.event.pull_request.base.ref == github.event.repository.default_branch" ""
mutant "a closed, unmerged pull request" "&& github.event.pull_request.merged == true" ""
mutant "a cancelled run" "cancel-in-progress: false" "cancel-in-progress: true"
mutant "one shared concurrency group" "group: close-done-issues-\${{ github.event.pull_request.number || github.event.issue.number }}" "group: close-done-issues"
mutant "a token that writes contents" $'\n      contents: read' $'\n      contents: write'
mutant "an extra scope" $'\n      issues: write' $'\n      issues: write\n      pull-requests: write'
mutant "no deny-all at the top" "permissions: {}" "permissions: read-all"
mutant "a credential left in the checkout" "persist-credentials: false" "persist-credentials: true"
mutant "the event's ref checked out" "ref: \${{ github.event.repository.default_branch }}" "ref: \${{ github.sha }}"
mutant "a full checkout" $'          sparse-checkout: |\n            .github/agent-close-done-issues\n            .github/agent-issue-brief\n' ''
mutant "a sparse checkout missing the Tasks reader" $'            .github/agent-issue-brief\n' ''
mutant "a checkout pin not the skeleton's" "3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1" "d23441a48e516b6c34aea4fa41551a30e30af803 # v6.1.0"
mutant "the skeleton's SHA under another tag comment" "# v7.0.1" "# v6"
mutant "the pull request body in the run text" 'printf '"'"'%s'"'"' "$PR_BODY"' 'printf '"'"'%s'"'"' "${{ github.event.pull_request.body }}"'
mutant "a secret in the step" "GH_TOKEN: \${{ github.token }}" "GH_TOKEN: \${{ secrets.PAT }}"
mutant "a runner that is not ubuntu-slim" "runs-on: ubuntu-slim" "runs-on: ubuntu-latest"
mutant "a timeout past the slim runner's 15 minutes" "timeout-minutes: 5" "timeout-minutes: 16"
check "a timeout of 15 minutes, the slim runner's limit, stays allowed" structure allowed "timeout-minutes: 5" "timeout-minutes: 15"
mutant "the script run without -I" "python3 -I .github/agent-close-done-issues close" "python3 .github/agent-close-done-issues close"
fi

# The prefilter is a superset of what refs reads: a body refs finds a number in
# must pass the job-level `if`'s body terms, or a run the script would act on is
# skipped. A Python model of those terms (contains() is case-insensitive) is run
# over every body the refs checks above fed the script.
cat > "$TMP/superset.py" <<'PY'
import subprocess, sys
script, corpus = sys.argv[1], sys.argv[2]
def model(body):  # the `if`'s body terms; a null body is false
    if body is None:
        return False
    b = body.lower()
    return "#" in b and any(v in b for v in ("close", "fix", "resolve"))
bodies = open(corpus, "rb").read().decode().split("\0")[:-1]
bad = [b for b in bodies
       if subprocess.run(["python3", "-I", script, "refs"], input=b.encode(),
                         capture_output=True).stdout.strip() and not model(b)]
assert len(bodies) > 40, "the corpus was not collected"
assert not model("No issue.") and model("Fixes #12") and not model(None)
assert model("CLOSES #5") and not model("Refs #5")
sys.exit("prefilter would skip: %r" % bad if bad else 0)
PY
check "every body refs reads a number from passes the prefilter's body terms, and a null body does not" python3 -I "$TMP/superset.py" "$SCRIPT" "$TMP/corpus"

# Then the glue: the close step's own `run:`, executed in a directory shaped
# like its sparse checkout, against the fake gh.
# Only the files the sparse checkout lists are there, so a module the script
# loads and the list leaves out fails here as it would on the runner.
mkdir -p "$TMP/co/.github"
(cd / && python3 -c '
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
print(w["jobs"]["close"]["steps"][0]["with"]["sparse-checkout"])' "$WORKFLOW") 2>/dev/null |
    while read -r f; do [ -n "$f" ] && cp "$ROOT/$f" "$TMP/co/$f"; done
(cd / && python3 -c '
import sys, yaml
w = yaml.safe_load(open(sys.argv[1]))
print(w["jobs"]["close"]["steps"][-1]["run"])' "$WORKFLOW") > "$TMP/step.sh" 2>/dev/null
step() {  # env assignments, then the step runs
    reset; (cd "$TMP/co" && env PATH="$TMP/bin:$PATH" FAKE="$TMP" GH_REPO=o/r "$@" bash -e "$TMP/step.sh") > "$TMP/out" 2>&1
    echo $? > "$TMP/rc"
}
for n in 70 71 72; do echo open > "$TMP/state/$n"; done
step PR=9 PR_BODY=$'Closes #70, #71 and #72\n' ISSUE=
check "a merged pull request's whole closing list is closed" closed "70 71 72"
for n in 73; do echo open > "$TMP/state/$n"; done
step PR=9 PR_BODY='Refs #73 — nothing closed' ISSUE=
check "a pull request that closes nothing closes nothing" closed ""
check "…and the run is green, saying so" bash -c 'grep -qx 0 "$1/rc" && grep -q "nothing to close" "$1/out"' _ "$TMP"
echo open > "$TMP/state/74"
step PR=9 PR_BODY='Closes #74 $(touch pwned) `touch pwned`' ISSUE=
check "a body carrying shell syntax runs none of it" test ! -e "$TMP/co/pwned"
check "…while the number it names is still closed" closed "74"
echo open > "$TMP/state/80"; echo closed > "$TMP/state/81"
echo 80 > "$TMP/parent/81"; echo "81" > "$TMP/subs/80"
step PR= PR_BODY= ISSUE=81
check "a closed issue closes the epic it finishes" closed "80"
echo open > "$TMP/state/82"; echo closed > "$TMP/state/83"; echo open > "$TMP/state/84"
echo 82 > "$TMP/parent/83"; echo "83" > "$TMP/subs/82"
printf '## Tasks\n- [x] #83 the lot\n- [ ] #84 not a sub-issue\n' > "$TMP/body/82"
step PR= PR_BODY= ISSUE=83
check "from the sparse checkout, an epic whose Tasks list an open issue stays open" closed ""
check "…and the run is green, its Tasks reader loaded" rc 0

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
