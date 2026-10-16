#!/usr/bin/env bash
# Tests for the contract Maestro vendors under .skeleton/maestro/: every code
# Maestro declares in codes.json is classified here against this repo's own
# spec-check, so a contract sync that adds a code fails until someone decides
# what it means for /specify. A code in the fixture corpus must be declared, and
# one codes.json marks admission_only (no fixture can show it) must not appear
# in any fixture. This suite does not run spec-check: Maestro's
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
# `accepted`, the success verdict, is the one row codes.json does not declare.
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
blocked_cycle | maestro-only: a SKIP, not a refusal: the lot's Blocked-by chain leaves the epic through an open issue and leads back to the lot; a cycle wholly inside the epic is blocked_by_cycle (spec-check: blocked-by-cycle), and the cross-epic check is queued for spec-check
body_cut_changes_reproduction | maestro-only: a run's cut of the issue body at admission, not the filed text's to say
config_invalid | maestro-only: Maestro's loader refusing .maestro.yml (missing at the ref, declaring another repo, or failing the loader), at admission and when a stranded run is re-checked; spec-check raises config-invalid, an environment code, for a missing, unparsable or non-mapping .maestro.yml, a bad epic.integrator_paths, or a malformed agent-migrations; the full loader is Maestro's
epic_blockers_unreadable | maestro-only: a blocker list the API could not be read for, at admission
epic_label_time_missing | maestro-only: the label event's time on the epic, run state
epic_lots_unreadable | maestro-only: an epic's lots the API could not be read for, at admission
epic_reproduction | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such section
epic_reproduction_near_miss | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such heading
epic_subissues_unreadable | maestro-only: an epic's sub-issues the API could not be read for, at admission
epic_too_many_blockers | maestro-only: spec-check bounds the lots (max-children), not the blockers one lot lists
epic_too_many_lots | spec-check: max-children
inferred_creator_cut | maestro-only: admission-time inference from Reads and creators, spec-check never infers
inferred_dependency_cycle | maestro-only: Maestro infers dependencies from Reads at admission, spec-check never does
inferred_dependency_too_deep | maestro-only: an advisory, never a refusal; an inferred Reads edge is dropped because it would push the plan past 16 waves
label_event_unrecorded | maestro-only: whether the label event was recorded is run state
lone_lot_open_epic | maestro-only: depends on the other open epics, which the filed text does not show
lot_blocked | maestro-only: whether a blocker is open and built in this run is run state
lot_busy | maestro-only: whether a run already holds the lot is run state
lot_closed | maestro-only: whether the lot issue is open is run state
lot_edited_after_label | maestro-only: epics only; the lot body's last edit is after the epic's maestro:go label time, run state
lot_is_pull_request | maestro-only: whether an issue number is a pull request is what the API says at admission
lot_marked_blocked_on | maestro-only: a lot's state on the epic's checklist at admission
lot_marked_human | maestro-only: a lot's state on the epic's checklist at admission
lot_missing | maestro-only: a task whose lot issue cannot be read at admission
lot_not_by_user | maestro-only: the lot's author is not a GitHub User (a bot or an app), run state
lot_of_live_epic | maestro-only: whether the lot belongs to an epic a run holds is run state
lot_open_decision | maestro-only: whether a decision is still open is run state
lot_over_cap | maestro-only: not a size cap; after wave ordering, lots beyond the first epic.max_lots are skipped, and it only appears next to a built lot
lot_paths_held | maestro-only: whether another run holds the lot's paths is run state
lot_reproduction_near_miss | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such heading
owns_grammar | spec-check: owns-path-unsafe, owns-path-component, owns-annotation, owns-glob
owns_integrator_path | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro repairs a lot that owns one by moving the entry to the integrator and skips the lot only with repairs off
owns_missing | spec-check: no-owns
owns_moved_to_integrator | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro repairs a lot that owns one
owns_only_integrator_paths | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro refuses only a lot owning nothing else
owns_outside_write_paths | spec-check: boundary-refuses
owns_overlap | spec-check: owns-overlap
pr_still_open | maestro-only: whether the pull request is still open is run state
project_mismatch | maestro-only: nothing about the issue; it strands an already-admitted run whose recorded project differs from the one .maestro.yml declares at the run's base commit
reads_inferred_dependency | maestro-only: Maestro infers the dependency from Reads at admission and repairs it, spec-check never does
reproduction_near_miss | maestro-only: the Reproduction rules belong to Maestro's admission, spec-check reads no such heading
snapshot_no_base | maestro-only: the admission snapshot lacks a base, run state
snapshot_no_title | maestro-only: the admission snapshot lacks a title, run state
sub_issue_elsewhere | spec-check: foreign-sub-issue
sub_issue_not_in_tasks | spec-check: sub-issue-not-task
task_names_epic | spec-check: epic-self-task
task_not_sub_issue | spec-check: task-not-sub-issue
tests_to_land_missing | maestro-only: Maestro's admission requires `## Tests to land`, spec-check reads no such section
fixture epic/tasks-foreign-ref | stricter: tasks-unreadable refuses an `owner/repo#n` task, which Maestro ignores (schema rule 12): a task it drops is a lot never built
TABLE

# classify <fixtures> <source> <table> <brief> <codes>: every problem on its own line, none when sound.
cat > "$TMP/classify.py" <<'PY'
import glob, json, os, re, sys

fixtures, source, table_path, brief, codes_path = sys.argv[1:6]
problems = []
SUCCESS = {"accepted"}  # the success verdict: a fixture carries it, codes.json declares refusals only


def codes_in(node, found):
    if isinstance(node, dict):
        for key, value in node.items():
            if key == "code" and isinstance(value, str):
                found.add(value)
            codes_in(value, found)
    elif isinstance(node, list):
        for value in node:
            codes_in(value, found)


declared = {}
try:
    entries = json.load(open(codes_path, encoding="utf-8"))
    if not isinstance(entries, list):
        raise ValueError("the top level is not a list")
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("entry %r is not an object" % (entry,))
        if not {"code", "admission_only"} <= set(entry) <= {"code", "admission_only", "summary"}:
            raise ValueError("entry %r does not have exactly the keys code and admission_only, and optionally summary" % (entry,))
        if "summary" in entry and not (isinstance(entry["summary"], str) and entry["summary"]):
            raise ValueError("entry %r has a summary that is not a non-empty string" % (entry,))
        code = entry["code"]
        if not isinstance(code, str) or not code:
            raise ValueError("entry %r has a code that is not a non-empty string" % (entry,))
        if not isinstance(entry["admission_only"], bool):
            raise ValueError("entry %r has an admission_only that is not a boolean" % (entry,))
        if code in declared:
            problems.append("codes.json declares code %s more than once" % code)
        declared[code] = entry["admission_only"]
except (OSError, ValueError, AttributeError) as error:
    problems.append("codes.json at %s is missing or malformed: %s" % (codes_path, error))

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
for code in sorted(found - set(declared) - SUCCESS):
    problems.append("code %s appears in a fixture and is not declared in codes.json" % code)
for code in sorted(found & {c for c, only in declared.items() if only}):
    problems.append("code %s is admission_only in codes.json yet appears in a fixture" % code)
for code in sorted(set(declared) - set(rows)):
    problems.append("code %s is declared in codes.json and has no row in the classification table" % code)
for code in sorted(SUCCESS - set(rows)):
    problems.append("success code %s has no row in the classification table" % code)
for code in sorted(c for c, only in declared.items() if not only and c not in found):
    problems.append("code %s is not admission_only in codes.json and no fixture shows it" % code)
for code in sorted(set(rows) - set(declared) - SUCCESS):
    problems.append("table row %s is not a code in codes.json" % code)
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
CODES=$ROOT/.skeleton/maestro/codes.json
classify() { python3 "$TMP/classify.py" "$1" "$2" "$3" "$BRIEF" "${4:-$CODES}" 2>&1; }

echo "maestro-fixtures"

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table"); rc=$?
check "every code codes.json declares is classified, each row is live, every fixture code is declared, and every verdict is stamped with SOURCE's commit" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- negative cases: what the table must refuse ------------------------------
cp -R "$FIXTURES" "$TMP/fx"

mkdir "$TMP/fx/epic/novel"
printf '{"verdict":"refused","code":"novel_code","maestro":"df58fe1"}\n' > "$TMP/fx/epic/novel/verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a fixture code that codes.json does not declare fails, naming it" '[ $rc = 1 ] && grep -q "code novel_code appears in a fixture and is not declared" <<<"$out"'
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
check "a table row for a code absent from codes.json fails, so the table cannot rot" \
    '[ $rc = 1 ] && grep -q "table row ghost_code is not a code in codes.json" <<<"$out"'

grep -v '^owns_overlap ' "$TMP/table" > "$TMP/table-dropped"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-dropped"); rc=$?
check "dropping a row fails: the declared code is unclassified" '[ $rc = 1 ] && grep -q "code owns_overlap is declared in codes.json and has no row" <<<"$out"'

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

python3 - "$CODES" "$TMP" <<'PY'
import json, sys
codes = json.load(open(sys.argv[1]))
out = sys.argv[2]
json.dump(codes + [{"code": "zz_declared", "admission_only": False}], open(out + "/codes-extra.json", "w"))
json.dump([c for c in codes if c["code"] != "owns_overlap"], open(out + "/codes-less.json", "w"))
json.dump([dict(c, admission_only=True) if c["code"] == "owns_overlap" else c for c in codes], open(out + "/codes-only.json", "w"))
open(out + "/codes-bad.json", "w").write("{not json")
first = codes[0]
variants = {
    "str-flag": [dict(first, admission_only="true")] + codes[1:],
    "null-flag": [dict(first, admission_only=None)] + codes[1:],
    "dup": codes + [dict(first)],
    "extra-key": [dict(first, note="x")] + codes[1:],
    "missing-key": [{"code": first["code"]}] + codes[1:],
    "int-code": [dict(first, code=7)] + codes[1:],
    "int-summary": [dict(first, summary=7)] + codes[1:],
    "empty-summary": [dict(first, summary="")] + codes[1:],
    "with-summary": [dict(c, summary="refusal: x") for c in codes],
    "not-list": {"codes": codes},
    "int-top": 5,
    "null-top": None,
    "int-flag": [dict(first, admission_only=1)] + codes[1:],
    "non-object": ["owns_overlap"] + codes[1:],
    "empty-code": [dict(first, code="")] + codes[1:],
}
for name, value in variants.items():
    json.dump(value, open(out + "/codes-" + name + ".json", "w"))
PY
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-extra.json"); rc=$?
check "a declared code with no table row fails, naming it" \
    '[ $rc = 1 ] && grep -q "code zz_declared is declared in codes.json and has no row" <<<"$out"'

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-less.json"); rc=$?
check "a fixture code codes.json does not declare fails" \
    '[ $rc = 1 ] && grep -q "code owns_overlap appears in a fixture and is not declared" <<<"$out"'

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-only.json"); rc=$?
check "an admission_only code that appears in a fixture fails" \
    '[ $rc = 1 ] && grep -q "code owns_overlap is admission_only in codes.json yet appears in a fixture" <<<"$out"'

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-bad.json"); rc=$?
check "a malformed codes.json fails" '[ $rc = 1 ] && grep -q "codes.json at .* is missing or malformed" <<<"$out"'

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/no-such-codes.json"); rc=$?
check "a missing codes.json fails" '[ $rc = 1 ] && grep -q "codes.json at .* is missing or malformed" <<<"$out"'

shape_case() { # <variant> <expected message>
    out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-$1.json"); rc=$?
    check "a codes.json that is not a list of {code: non-empty str, admission_only: bool} fails ($1)" \
        "[ \$rc = 1 ] && grep -q \"codes.json at .* is missing or malformed: $2\" <<<\"\$out\" && ! grep -q Traceback <<<\"\$out\""
}
shape_case str-flag "entry .* has an admission_only that is not a boolean"
shape_case int-flag "entry .* has an admission_only that is not a boolean"
shape_case null-flag "entry .* has an admission_only that is not a boolean"
shape_case extra-key "entry .* does not have exactly the keys"
shape_case empty-code "entry .* has a code that is not a non-empty string"
shape_case not-list "the top level is not a list"
shape_case int-top "the top level is not a list"
shape_case null-top "the top level is not a list"
shape_case non-object "entry .* is not an object"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-with-summary.json"); rc=$?
check "a codes.json whose entries carry a summary passes" '[ $rc = 0 ] && [ -z "$out" ]'
shape_case missing-key "entry .* does not have exactly the keys"
shape_case int-code "entry .* has a code that is not a non-empty string"
shape_case int-summary "entry .* has a summary that is not a non-empty string"
shape_case empty-summary "entry .* has a summary that is not a non-empty string"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-dup.json"); rc=$?
check "a duplicate code in codes.json fails, naming it" \
    '[ $rc = 1 ] && grep -q "codes.json declares code .* more than once" <<<"$out"'

python3 - "$CODES" "$TMP" <<'PY'
import json, sys
codes = json.load(open(sys.argv[1]))
json.dump(codes + [{"code": "zz_unshown", "admission_only": False}], open(sys.argv[2] + "/codes-unshown.json", "w"))
PY
{ cat "$TMP/table"; echo 'zz_unshown | maestro-only: synthetic, no fixture carries it'; } > "$TMP/table-unshown"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-unshown" "$TMP/codes-unshown.json"); rc=$?
check "a declared non-admission-only code no fixture shows fails" \
    '[ $rc = 1 ] && grep -q "code zz_unshown is not admission_only in codes.json and no fixture shows it" <<<"$out"'

grep -v '^accepted ' "$TMP/table" > "$TMP/table-noacc"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-noacc"); rc=$?
check "dropping the accepted row fails: the success verdict needs its row" \
    '[ $rc = 1 ] && grep -q "success code accepted has no row" <<<"$out"'

echo "maestro-fixtures: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
