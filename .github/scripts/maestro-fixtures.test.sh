#!/usr/bin/env bash
# Tests for the contract Maestro vendors under .skeleton/maestro/: every refusal
# code its fixture corpus carries is classified here against this repo's own
# spec-check, so a contract sync that adds a code fails until someone decides
# what it means for /specify. The claim is "every code in the fixture corpus",
# not "every code Maestro has". This suite does not run spec-check: Maestro's
# admission fixtures are not spec-check fixtures (spec-check always asks for a
# `## Completeness check`, and refuses an integrator path per entry).
#
# The classification table below is the one map between Maestro's codes and
# spec-check's (docs/agent-loop.md). Each row is one of:
#   spec-check: <codes>   spec-check refuses the same mistake, with one of these
#                         codes (each must exist in .github/agent-issue-brief CODES)
#   maestro-only: <why>   admission-time or run state, not the filed text's to say
#   stricter: <why>       spec-check refuses what Maestro accepts or repairs, on
#                         purpose: skeleton policy, not drift
# A `fixture <dir>` row classifies a divergence that carries no code of its own.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

cat > "$TMP/table" <<'TABLE'
accepted | maestro-only: the success verdict, not a refusal
blocked_by_cycle | spec-check: blocked-by-cycle
epic_reproduction | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such section
epic_too_many_blockers | maestro-only: spec-check bounds the lots (max-children), not the blockers one lot lists
epic_too_many_lots | spec-check: max-children
inferred_dependency_cycle | maestro-only: Maestro infers dependencies from Reads at admission, spec-check never does
lone_lot_open_epic | maestro-only: depends on the other open epics, which the filed text does not show
lot_blocked | maestro-only: whether a blocker is open and built in this run is run state
lot_marked_blocked_on | maestro-only: a lot's state on the epic's checklist at admission
lot_marked_human | maestro-only: a lot's state on the epic's checklist at admission
lot_missing | maestro-only: a task whose lot issue cannot be read at admission
lot_open_decision | maestro-only: whether a decision is still open is run state
lot_reproduction_near_miss | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such heading
owns_grammar | spec-check: owns-path-unsafe, owns-path-component, owns-annotation, owns-glob
owns_missing | spec-check: no-owns
owns_moved_to_integrator | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro repairs a lot that owns one
owns_only_integrator_paths | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro refuses only a lot owning nothing else
owns_overlap | spec-check: owns-overlap
reads_inferred_dependency | maestro-only: Maestro infers the dependency from Reads at admission and repairs it, spec-check never does
reproduction_near_miss | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such heading
sub_issue_not_in_tasks | spec-check: sub-issue-not-task
task_names_epic | spec-check: epic-self-task
task_not_sub_issue | spec-check: task-not-sub-issue
tests_to_land_missing | maestro-only: Maestro's admission requires `## Tests to land`, spec-check reads no such section
fixture epic/tasks-foreign-ref | stricter: tasks-unreadable refuses an `owner/repo#n` task, which Maestro ignores (schema rule 12): a task it drops is a lot never built
TABLE

# classify <fixtures> <source> <table> <brief>: every problem on its own line, none when sound.
cat > "$TMP/classify.py" <<'PY'
import glob, json, os, re, sys

fixtures, source, table_path, brief = sys.argv[1:5]
problems = []


def codes_in(node, found):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "code" and isinstance(value, str):
                found.add(value)
            codes_in(value, found)
    elif isinstance(node, list):
        for value in node:
            codes_in(value, found)


spec_codes = set(re.findall(r'^    "([a-z-]+)": \(', open(brief, encoding="utf-8").read(), re.M))
rows, fixture_rows = {}, {}
for line in open(table_path, encoding="utf-8").read().splitlines():
    name, _, verdict = (part.strip() for part in line.partition("|"))
    kind, _, rest = verdict.partition(":")
    if kind not in ("spec-check", "maestro-only", "stricter") or not rest.strip():
        problems.append("table row %r is not spec-check: / maestro-only: / stricter: with a value" % line)
        continue
    if kind == "spec-check":
        unknown = [c for c in re.split(r"[,\s]+", rest.strip()) if c not in spec_codes]
        if unknown:
            problems.append("table row %s names spec-check codes that do not exist: %s" % (name, ", ".join(unknown)))
    if name.startswith("fixture "):
        fixture_rows[name.split(None, 1)[1]] = kind
    else:
        rows[name] = kind

found = set()
sha = open(source, encoding="utf-8").read().split()[0]
paths = glob.glob(os.path.join(fixtures, "**", "*verdict.json"), recursive=True)
for path in sorted(set(paths)):
    rel = os.path.relpath(path, fixtures)
    verdict = json.load(open(path, encoding="utf-8"))
    codes_in(verdict, found)
    stamp = verdict.get("maestro")
    if not isinstance(stamp, str) or not stamp or not sha.startswith(stamp):
        problems.append("%s: maestro %r is not a prefix of SOURCE's %s" % (rel, stamp, sha))
for code in sorted(found - set(rows)):
    problems.append("code %s appears in a fixture and has no row in the classification table" % code)
for code in sorted(set(rows) - found):
    problems.append("table row %s matches no code in any fixture" % code)
for rel in sorted(fixture_rows):
    if not os.path.isfile(os.path.join(fixtures, rel, "verdict.json")):
        problems.append("table row fixture %s names no fixture" % rel)
if not paths:
    problems.append("no verdict.json found under %s" % fixtures)
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY

FIXTURES=$ROOT/.skeleton/maestro/fixtures
SOURCE=$ROOT/.skeleton/maestro/SOURCE
BRIEF=$ROOT/.github/agent-issue-brief
classify() { python3 "$TMP/classify.py" "$1" "$2" "$3" "$BRIEF" 2>&1; }

echo "maestro-fixtures"

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table"); rc=$?
check "every code in the vendored fixtures is classified, each row is live, and every verdict is stamped with SOURCE's commit" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- negative cases: what the table must refuse ------------------------------
cp -R "$FIXTURES" "$TMP/fx"

mkdir "$TMP/fx/epic/novel"
printf '{"verdict":"refused","code":"novel_code","maestro":"df58fe1"}\n' > "$TMP/fx/epic/novel/verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a fixture code with no row fails, naming it" '[ $rc = 1 ] && grep -q "code novel_code appears in a fixture" <<<"$out"'
rm -r "$TMP/fx/epic/novel"

mkdir "$TMP/fx/epic/nested"
printf '{"verdict":"repaired","code":"accepted","repairs":[{"code":"nested_repair"}],"advisories":[{"code":"nested_advisory"}],"maestro":"df58fe1"}\n' > "$TMP/fx/epic/nested/verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a code inside repairs[] or advisories[] is inventoried too" \
    '[ $rc = 1 ] && grep -q "code nested_repair" <<<"$out" && grep -q "code nested_advisory" <<<"$out"'
rm -r "$TMP/fx/epic/nested"

cp "$FIXTURES/issue/tests-to-land-ok.verdict.json" "$TMP/fx/issue/zz.verdict.json"
sed -i.bak 's/"accepted"/"zz_issue_code"/' "$TMP/fx/issue/zz.verdict.json"; rm -f "$TMP/fx/issue/zz.verdict.json.bak"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a code in fixtures/issue/*.verdict.json is inventoried too" '[ $rc = 1 ] && grep -q "code zz_issue_code" <<<"$out"'
rm "$TMP/fx/issue/zz.verdict.json"

mkdir "$TMP/fx/epic/newshape"
printf '{"verdict":"refused","code":"zz_new_shape","maestro":"df58fe1"}\n' > "$TMP/fx/epic/newshape/step-verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a code in any *verdict.json under fixtures, whatever its directory or name, is inventoried" \
    '[ $rc = 1 ] && grep -q "code zz_new_shape" <<<"$out"'
rm -r "$TMP/fx/epic/newshape"

{ cat "$TMP/table"; echo 'ghost_code | maestro-only: nothing carries it'; } > "$TMP/table-stale"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-stale"); rc=$?
check "a table row matching no fixture code fails, so the table cannot rot" \
    '[ $rc = 1 ] && grep -q "table row ghost_code matches no code" <<<"$out"'

grep -v '^owns_overlap ' "$TMP/table" > "$TMP/table-dropped"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-dropped"); rc=$?
check "dropping a row fails: the code is unclassified" '[ $rc = 1 ] && grep -q "code owns_overlap appears in a fixture" <<<"$out"'

sed 's/^owns_overlap | spec-check: owns-overlap/owns_overlap | spec-check: no-such-code/' "$TMP/table" > "$TMP/table-flip"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-flip"); rc=$?
check "a spec-check row naming a code spec-check does not have fails" \
    '[ $rc = 1 ] && grep -q "owns_overlap names spec-check codes that do not exist: no-such-code" <<<"$out"'

sed 's/^owns_overlap | spec-check: owns-overlap/owns_overlap | maybe: owns-overlap/' "$TMP/table" > "$TMP/table-kind"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-kind"); rc=$?
check "a row that is none of the three kinds fails" '[ $rc = 1 ] && grep -q "is not spec-check: / maestro-only: / stricter:" <<<"$out"'

sed 's/^lot_blocked | maestro-only: .*/lot_blocked | maestro-only:/' "$TMP/table" > "$TMP/table-why"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-why"); rc=$?
check "a maestro-only row with no reason fails" '[ $rc = 1 ] && grep -q "lot_blocked" <<<"$out"'

sed 's#^fixture epic/tasks-foreign-ref#fixture epic/no-such-fixture#' "$TMP/table" > "$TMP/table-fx"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-fx"); rc=$?
check "a fixture row naming no fixture fails" '[ $rc = 1 ] && grep -q "names no fixture" <<<"$out"'

printf '0000000000000000000000000000000000000000 2026-10-16\n' > "$TMP/source-other"
out=$(classify "$FIXTURES" "$TMP/source-other" "$TMP/table"); rc=$?
check "a verdict whose maestro is not a prefix of SOURCE's SHA fails (provenance mismatch)" \
    '[ $rc = 1 ] && grep -q "is not a prefix of SOURCE" <<<"$out"'

sed -i.bak 's/"maestro": *"[0-9a-f]*"/"maestro": ""/' "$TMP/fx/epic/accepted/verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "an empty maestro stamp fails: the empty string is a prefix of everything" '[ $rc = 1 ] && grep -q "epic/accepted/verdict.json: maestro" <<<"$out"'

out=$(classify "$TMP/empty" "$SOURCE" "$TMP/table"); rc=$?
check "a fixtures directory with no verdicts fails rather than passing on nothing" \
    '[ $rc = 1 ] && grep -q "no verdict.json found" <<<"$out"'

echo "maestro-fixtures: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
