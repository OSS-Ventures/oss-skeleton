#!/usr/bin/env bash
# Tests for the contract Maestro vendors under .skeleton/maestro/: every code
# Maestro declares in codes.json is classified here against this repo's own
# spec-check, so a contract sync that adds a code fails until someone decides
# what it means for /specify. A code in the fixture corpus must be declared, and
# one codes.json marks admission_only (no fixture can show it) must not appear
# in any fixture. This suite does not run spec-check: Maestro's
# admission fixtures are not spec-check fixtures (spec-check always asks for a
# `## Completeness check`, and refuses an integrator path per entry).
# A verdict's `maestro` stamp is optional; when present it must be a non-empty
# prefix of SOURCE's SHA.
#
# The classification table below is the one map between Maestro's codes and
# spec-check's (docs/agent-loop.md). Each row is one of:
#   spec-check: <codes>   spec-check refuses the same mistake, with one of these
#                         codes (each must exist in .github/agent-issue-brief CODES)
#   maestro-only[: <why>] admission-time or run state, or a filed-text property
#                         spec-check deliberately leaves to Maestro. The code's meaning
#                         is Maestro's summary in codes.json; a reason only adds what
#                         it does not (why spec-check cannot see it), and a filed-text
#                         code always carries it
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
blocked_by_annotation | maestro-only: repair
blocked_by_cycle | spec-check: blocked-by-cycle
blocked_cycle | maestro-only: filed text carries no outside issue to walk; spec-check reads it live (blocker_cycles, spec-check.test.sh), a cycle inside the epic from the text (blocked_by_cycle)
body_cut_changes_reproduction | maestro-only: filed text; spec-check never measures the body against Maestro's prompt budget
config_invalid | maestro-only: spec-check raises config-invalid, an environment code; the full loader is Maestro's
epic_blockers_unreadable | maestro-only
epic_label_time_missing | maestro-only
epic_lots_unreadable | maestro-only
epic_reproduction | maestro-only: filed text; spec-check reads no Reproduction heading
epic_reproduction_near_miss | maestro-only: filed text; spec-check reads no Reproduction heading
epic_subissues_unreadable | maestro-only
epic_too_many_blockers | maestro-only: spec-check bounds the lots (max-children), not blockers
epic_too_many_lots | spec-check: max-children
inferred_creator_cut | maestro-only: depends on which lots this run builds
inferred_dependency_cycle | maestro-only: spec-check never infers dependencies from Reads
inferred_dependency_too_deep | maestro-only: spec-check never infers dependencies from Reads
issue_blocked_by_cycle | maestro-only: filed text does not show the live blockers' own Blocked by; spec-check reads them live (blocker_cycles, spec-check.test.sh)
issue_blockers_unreadable | maestro-only
issue_open_decision | maestro-only: filed text; spec-check reads the Blocked by of an epic's lots, not of a standalone issue
issue_owns_outside_write_paths | spec-check: boundary-refuses
issue_too_many_blockers | maestro-only: spec-check bounds the lots (max-children), not blockers
label_event_unrecorded | maestro-only
lone_lot_open_epic | maestro-only: depends on the other open epics, which the filed text does not show
lot_blocked | maestro-only
lot_busy | maestro-only
lot_closed | maestro-only
lot_dependency_failed | maestro-only: a run-time skip (a lot it waits on failed to build in the run), never a filed-text refusal
lot_edited_after_label | maestro-only
lot_is_pull_request | maestro-only
lot_marked_blocked_on | maestro-only: filed text; spec-check reads the mark only to warn about a free-text Blocked by, never to skip the lot
lot_marked_human | maestro-only: filed text; spec-check reads the mark only to warn about a free-text Blocked by, never to skip the lot
lot_missing | maestro-only
lot_not_by_user | maestro-only
lot_of_live_epic | maestro-only
lot_open_decision | maestro-only
lot_over_cap | maestro-only
lot_paths_held | maestro-only
lot_reproduction_near_miss | maestro-only: filed text; spec-check reads no Reproduction heading
owns_grammar | spec-check: owns-path-unsafe, owns-path-component, owns-annotation, owns-glob
owns_integrator_path | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro repairs a lot that owns one by moving the entry to the integrator and skips the lot only with repairs off
owns_missing | spec-check: no-owns
owns_moved_to_integrator | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro repairs a lot that owns one
owns_only_integrator_paths | stricter: owns-registry and owns-integrator-dir refuse any integrator path, where Maestro refuses only a lot owning nothing else
owns_outside_write_paths | spec-check: boundary-refuses
owns_overlap | spec-check: owns-overlap
pr_still_open | maestro-only
project_mismatch | maestro-only
reads_inferred_dependency | stricter: reads-needs-blocked-by refuses a Reads of what another lot creates without Blocked by, where Maestro repairs it into an ordering dependency
reproduction_near_miss | maestro-only: filed text; spec-check reads no Reproduction heading
snapshot_no_base | maestro-only
snapshot_no_title | maestro-only
sub_issue_elsewhere | spec-check: foreign-sub-issue
sub_issue_not_in_tasks | spec-check: sub-issue-not-task
task_names_epic | spec-check: epic-self-task
task_not_sub_issue | spec-check: task-not-sub-issue
fixture epic/tasks-foreign-ref | stricter: tasks-unreadable refuses an `owner/repo#n` task, which Maestro ignores (schema rule 12): a task it drops is a lot never built
TABLE

# classify <fixtures> <source> <table> <brief> <codes>: every problem on its own line, none when sound.
cat > "$TMP/classify.py" <<'PY'
import glob, json, os, re, sys

fixtures, source, table_path, brief, codes_path = sys.argv[1:6]
problems = []
KNOWN_KINDS = {"refusal", "epic refusal", "lot skip", "strand of an admitted run", "refusal or strand",
               "advisory", "repair", "refusal of an issue, or skip of a lot"}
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


declared, summaries = {}, {}
try:
    entries = json.load(open(codes_path, encoding="utf-8"))
    if not isinstance(entries, list):
        raise ValueError("the top level is not a list")
    for entry in entries:
        if not isinstance(entry, dict):
            raise ValueError("entry %r is not an object" % (entry,))
        if not {"code", "admission_only"} <= set(entry) <= {"code", "admission_only", "summary"}:
            raise ValueError("entry %r does not have exactly the keys code, admission_only and summary" % (entry,))
        if "summary" not in entry:
            raise ValueError("entry %r has no summary" % (entry,))
        summary = entry["summary"]
        if not (isinstance(summary, str) and summary):
            raise ValueError("entry %r has a summary that is not a non-empty string" % (entry,))
        if summary.splitlines() != [summary]:
            raise ValueError("entry %r has a summary that spans more than one line" % (entry,))
        if len(summary.encode("utf-8")) > 160 or summary.endswith("."):
            raise ValueError("entry %r has a summary over 160 bytes or ending in a period" % (entry,))
        kind, separator, text = summary.partition(": ")
        if not separator or not text.strip():
            raise ValueError("entry %r has a summary that is not a kind, ': ' and text" % (entry,))
        if kind not in KNOWN_KINDS:
            raise ValueError("code %s has a summary of unknown kind %r: classify it" % (entry.get("code"), kind))
        code = entry["code"]
        if not isinstance(code, str) or not code:
            raise ValueError("entry %r has a code that is not a non-empty string" % (entry,))
        if not isinstance(entry["admission_only"], bool):
            raise ValueError("entry %r has an admission_only that is not a boolean" % (entry,))
        if code in declared:
            problems.append("codes.json declares code %s more than once" % code)
        declared[code] = entry["admission_only"]
        summaries[code] = entry["summary"]
except (OSError, ValueError, AttributeError) as error:
    problems.append("codes.json at %s is missing or malformed: %s" % (codes_path, error))

spec_codes = set(re.findall(r'^    "([a-z-]+)": \(', open(brief, encoding="utf-8").read(), re.M))
rows, fixture_rows = {}, {}
for line in open(table_path, encoding="utf-8").read().splitlines():
    name, _, verdict = (part.strip() for part in line.partition("|"))
    kind, _, rest = verdict.partition(":")
    if kind not in ("spec-check", "maestro-only", "stricter") or not (rest.strip() or kind == "maestro-only"):
        problems.append("table row %r is not spec-check: / maestro-only[: why] / stricter: with a value" % line)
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
    if "maestro" not in verdict:
        continue  # no stamp: a verdict need not carry one; a present one must still be SOURCE's
    stamp = verdict["maestro"]
    if not isinstance(stamp, str) or not stamp or not sha.startswith(stamp):
        problems.append("%s: maestro %r is not a prefix of SOURCE's %s" % (rel, stamp, sha))
for code in sorted(found - set(declared) - SUCCESS):
    problems.append("code %s appears in a fixture and is not declared in codes.json" % code)
for code in sorted(found & {c for c, only in declared.items() if only}):
    problems.append("code %s is admission_only in codes.json yet appears in a fixture" % code)
for code in sorted(set(declared) - set(rows)):
    problems.append("code %s is declared in codes.json and has no row in the classification table (%s)" % (code, summaries[code]))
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

# restamp <name> <mode> [json]: copy the corpus to $TMP/<name> and rewrite every
# *verdict.json's maestro key, so a stamp case never depends on what the vendored
# corpus carries. strip: delete it; set: that value on every verdict; one: that
# value only on epic/accepted/verdict.json, every other verdict stripped.
cat > "$TMP/restamp.py" <<'PY'
import glob, json, os, shutil, sys
src, dst, mode = sys.argv[1:4]
value = json.loads(sys.argv[4]) if len(sys.argv) > 4 else None
shutil.copytree(src, dst)
for path in glob.glob(os.path.join(dst, "**", "*verdict.json"), recursive=True):
    verdict = json.load(open(path, encoding="utf-8"))
    verdict.pop("maestro", None)
    if mode == "set" or (mode == "one" and os.path.relpath(path, dst) == "epic/accepted/verdict.json"):
        verdict["maestro"] = value
    json.dump(verdict, open(path, "w", encoding="utf-8"))
PY
restamp() { python3 "$TMP/restamp.py" "$FIXTURES" "$TMP/$1" "${@:2}"; }
SHA7=$(cut -c1-7 "$SOURCE")

echo "maestro-fixtures"

out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table"); rc=$?
check "every code codes.json declares is classified, each row is live, every fixture code is declared, and every verdict's maestro stamp, when present, is a prefix of SOURCE's commit" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- negative cases: what the table must refuse ------------------------------
cp -R "$FIXTURES" "$TMP/fx"

mkdir "$TMP/fx/epic/novel"
printf '{"verdict":"refused","code":"novel_code"}\n' > "$TMP/fx/epic/novel/verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a fixture code that codes.json does not declare fails, naming it" '[ $rc = 1 ] && grep -q "code novel_code appears in a fixture and is not declared" <<<"$out"'
rm -r "$TMP/fx/epic/novel"

mkdir "$TMP/fx/epic/nested"
printf '{"verdict":"repaired","code":"accepted","repairs":[{"code":"nested_repair"}],"advisories":[{"code":"nested_advisory"}]}\n' > "$TMP/fx/epic/nested/verdict.json"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a code inside repairs[] or advisories[] is inventoried too" \
    '[ $rc = 1 ] && grep -q "code nested_repair" <<<"$out" && grep -q "code nested_advisory" <<<"$out"'
rm -r "$TMP/fx/epic/nested"

cp "$FIXTURES/issue/tests-to-land-ok.verdict.json" "$TMP/fx/issue/zz.verdict.json"
sed -i.bak 's/"accepted"/"zz_issue_code"/g' "$TMP/fx/issue/zz.verdict.json"; rm -f "$TMP/fx/issue/zz.verdict.json.bak"
out=$(classify "$TMP/fx" "$SOURCE" "$TMP/table"); rc=$?
check "a code in fixtures/issue/*.verdict.json is inventoried too" '[ $rc = 1 ] && grep -q "code zz_issue_code" <<<"$out"'
rm "$TMP/fx/issue/zz.verdict.json"

mkdir "$TMP/fx/epic/newshape"
printf '{"verdict":"refused","code":"zz_new_shape"}\n' > "$TMP/fx/epic/newshape/step-verdict.json"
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
check "a row that is none of the three kinds fails" '[ $rc = 1 ] && grep -q "is not spec-check: / maestro-only" <<<"$out"'

sed 's/^accepted | maestro-only: .*/accepted | maestro-only/' "$TMP/table" > "$TMP/table-why"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-why"); rc=$?
check "a maestro-only row with no reason passes" '[ $rc = 0 ] && [ -z "$out" ]'

sed 's/^lot_blocked | maestro-only$/lot_blocked | stricter/' "$TMP/table" > "$TMP/table-bare"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-bare"); rc=$?
check "a stricter row with no reason fails" '[ $rc = 1 ] && grep -q "is not spec-check: / maestro-only\[: why\] / stricter: with a value" <<<"$out"'

sed 's#^fixture epic/tasks-foreign-ref#fixture epic/no-such-fixture#' "$TMP/table" > "$TMP/table-fx"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-fx"); rc=$?
check "a fixture row naming no fixture fails" '[ $rc = 1 ] && grep -q "names no fixture" <<<"$out"'

printf '0000000000000000000000000000000000000000 2026-10-16\n' > "$TMP/source-other"
restamp stamp-real set "\"$SHA7\""
out=$(classify "$TMP/stamp-real" "$TMP/source-other" "$TMP/table"); rc=$?
check "a verdict whose maestro is not a prefix of SOURCE's SHA fails (provenance mismatch)" \
    '[ $rc = 1 ] && grep -q "is not a prefix of SOURCE" <<<"$out"'

restamp stamp-empty one '""'
out=$(classify "$TMP/stamp-empty" "$SOURCE" "$TMP/table"); rc=$?
check "an empty maestro stamp fails: the empty string is a prefix of everything" '[ $rc = 1 ] && grep -q "epic/accepted/verdict.json: maestro" <<<"$out"'

restamp stamp-none strip
out=$(classify "$TMP/stamp-none" "$SOURCE" "$TMP/table"); rc=$?
check "a corpus whose verdicts carry no maestro stamp passes" '[ $rc = 0 ] && [ -z "$out" ]'

restamp stamp-all set "\"$SHA7\""
out=$(classify "$TMP/stamp-all" "$SOURCE" "$TMP/table"); rc=$?
check "a corpus stamped with a prefix of SOURCE's commit still passes" '[ $rc = 0 ] && [ -z "$out" ]'

restamp stamp-mixed one "\"$SHA7\""
out=$(classify "$TMP/stamp-mixed" "$SOURCE" "$TMP/table"); rc=$?
check "one stamped verdict among unstamped ones passes" '[ $rc = 0 ] && [ -z "$out" ]'

for bad in '""' null 7 '"0000000"'; do
    restamp "stamp-bad-$bad" one "$bad"
    out=$(classify "$TMP/stamp-bad-$bad" "$SOURCE" "$TMP/table"); rc=$?
    check "a malformed maestro stamp ($bad) fails, naming the verdict" \
        '[ $rc = 1 ] && grep -q "epic/accepted/verdict.json: maestro" <<<"$out"'
done

out=$(classify "$TMP/empty" "$SOURCE" "$TMP/table"); rc=$?
check "a fixtures directory with no verdicts fails rather than passing on nothing" \
    '[ $rc = 1 ] && grep -q "no verdict.json found" <<<"$out"'

python3 - "$CODES" "$TMP" <<'PY'
import json, sys
codes = json.load(open(sys.argv[1]))
out = sys.argv[2]
json.dump(codes + [{"code": "zz_declared", "admission_only": False, "summary": "refusal: x"}], open(out + "/codes-extra.json", "w"))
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
    "bad-kind": [dict(first, summary="novelty: x")] + codes[1:],
    "long-summary": [dict(first, summary="refusal: " + "x" * 152)] + codes[1:],
    "missing-summary": [{k: v for k, v in first.items() if k != "summary"}] + codes[1:],
    "newline-summary": [dict(first, summary="refusal: x\ny")] + codes[1:],
    "cr-summary": [dict(first, summary="refusal: x\ry")] + codes[1:],
    "u2028-summary": [dict(first, summary="refusal: x\u2028y")] + codes[1:],
    "trailing-lf-summary": [dict(first, summary="refusal: x\n")] + codes[1:],
    "trailing-period-lf-summary": [dict(first, summary="refusal: x.\n")] + codes[1:],
    "trailing-u2029-summary": [dict(first, summary="refusal: x\u2029")] + codes[1:],
    "bare-kind": [dict(first, summary="advisory")] + codes[1:],
    "empty-text": [dict(first, summary="refusal: ")] + codes[1:],
    "colon-only": [dict(first, summary="refusal:")] + codes[1:],
    "ascii-160": [dict(first, summary="refusal: " + "x" * 151)] + codes[1:],
    "bytes-161": [dict(first, summary="refusal: " + "\u00e9" * 76)] + codes[1:],
    "period-summary": [dict(first, summary="refusal: x.")] + codes[1:],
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
shape_case bad-kind "code .* has a summary of unknown kind 'novelty'"
shape_case long-summary "entry .* has a summary over 160 bytes"
shape_case missing-summary "entry .* has no summary"
shape_case newline-summary "entry .* has a summary that spans more than one line"
shape_case cr-summary "entry .* has a summary that spans more than one line"
shape_case u2028-summary "entry .* has a summary that spans more than one line"
shape_case trailing-lf-summary "entry .* has a summary that spans more than one line"
shape_case trailing-period-lf-summary "entry .* has a summary that spans more than one line"
shape_case trailing-u2029-summary "entry .* has a summary that spans more than one line"
shape_case bare-kind "entry .* has a summary that is not a kind, ': ' and text"
shape_case empty-text "entry .* has a summary that is not a kind, ': ' and text"
shape_case colon-only "entry .* has a summary that is not a kind, ': ' and text"
shape_case bytes-161 "entry .* has a summary over 160 bytes"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-ascii-160.json"); rc=$?
check "an all-ASCII summary of exactly 160 bytes passes" '[ $rc = 0 ] && [ -z "$out" ]'
shape_case period-summary "entry .* has a summary over 160 bytes or ending in a period"
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table-dropped"); rc=$?
check "an unclassified code's failure carries Maestro's summary" '[ $rc = 1 ] && grep -q "owns_overlap is declared in codes.json and has no row in the classification table (epic refusal: two lots" <<<"$out"'
out=$(classify "$FIXTURES" "$SOURCE" "$TMP/table" "$TMP/codes-dup.json"); rc=$?
check "a duplicate code in codes.json fails, naming it" \
    '[ $rc = 1 ] && grep -q "codes.json declares code .* more than once" <<<"$out"'

python3 - "$CODES" "$TMP" <<'PY'
import json, sys
codes = json.load(open(sys.argv[1]))
json.dump(codes + [{"code": "zz_unshown", "admission_only": False, "summary": "refusal: x"}], open(sys.argv[2] + "/codes-unshown.json", "w"))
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
