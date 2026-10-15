#!/usr/bin/env bash
# Tests for maestro-config-check: an absent or unfilled .maestro.yml is a skip
# line that passes; a filled one passes only when it is a config Maestro will
# load and its deny_paths carry the write boundary's built-in core, and every
# problem is named at once with the fix. Each case runs in its own scratch
# repository holding the real boundary, migration check and template, so a
# drift between those and this check fails here.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# From /, as agent-workflows.test.sh runs Python, so a yaml.py in a checkout
# cannot stand in for PyYAML.
py() { (cd / && python3 "$@"); }
if ! py -c 'import yaml' 2>/dev/null; then
    echo "maestro-config-check.test.sh needs PyYAML (pip install pyyaml); refusing to report green with no checks run" >&2
    exit 1
fi

# The skeleton's seeded template, an owned copy: the repository's own .maestro.yml is
# the project's once seeded, so nothing here reads it as "the template".
TEMPLATE=$ROOT/.skeleton/seeded/maestro.yml

# A scratch repository: the real script, boundary, migration check and
# template, with a fixture migrations config. No lane list file: .maestro.yml
# is the one source of the path lists.
fixture() {
    local d=$TMP/$1
    mkdir -p "$d/.github/scripts"
    cp "$ROOT/.github/scripts/maestro-config-check" "$d/.github/scripts/"
    cp "$ROOT/.github/agent-write-boundary" "$ROOT/.github/agent-migration-check" "$d/.github/"
    cp "$TEMPLATE" "$d/.maestro.yml"
    mkdir -p "$d/.skeleton/maestro"; cp "$ROOT/.skeleton/maestro/schema.json" "$d/.skeleton/maestro/"
    printf '# one directory\ndb/migrations/  width=4  suffix=.up.sql  checksums=checksums.txt\n' > "$d/.github/agent-migrations"
    echo "$d"
}

# Fills the template in d with placeholders replaced and the lists matching
# the fixture, then runs the Python statements given against `c`, the dict.
cat > "$TMP/fill.py" <<'PY'
import sys, yaml
path, stmts = sys.argv[1], sys.argv[2]
c = yaml.safe_load(open(path))
c.update(project="demo", repo="o/demo", claude_code_version="2.1.296",
         workdir="/opt/work/demo", image_family="maestro-sandbox-demo")
c["gate"]["setup"] = ["make setup"]
c["steps"]["gate"]["machine"] = "c3d-standard-16"
c["write_paths"] = ["src/**", "tests/*.py", "db/migrations/**"]
c["add_only_paths"] = ["db/migrations/*.up.sql"]
c["epic"] = {"enabled": True, "max_lots": 16, "concurrency": 5,
             "integrator_paths": ["src/registry.ts", "src/routes/"]}
exec(stmts)
yaml.safe_dump(c, open(path, "w"), sort_keys=False)
PY
fill() { py "$TMP/fill.py" "$1/.maestro.yml" "${2:-pass}"; }
run() { (cd / && python3 "$1/.github/scripts/maestro-config-check") 2>&1; }

echo "maestro-config-check"

# --- skips ---------------------------------------------------------------
d=$(fixture absent); rm "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "no .maestro.yml at the root is one skip line that passes" \
    '[ $rc = 0 ] && grep -q "^  skip maestro-config-check: no .maestro.yml" <<<"$out" && [ "$(wc -l <<<"$out")" -eq 1 ]'

d=$(fixture unfilled)
out=$(run "$d"); rc=$?
check "the unfilled template is one skip line that passes, though the fixture's lists differ from it" \
    '[ $rc = 0 ] && grep -q "^  skip maestro-config-check: .maestro.yml is the unfilled template" <<<"$out" && [ "$(wc -l <<<"$out")" -eq 1 ]'

# --- the shipped template ------------------------------------------------
cat > "$TMP/shape.py" <<'PY'
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))
known = {"version", "project", "repo", "claude_code_version", "workdir", "image_family", "gate", "qa",
         "steps", "epic", "write_paths", "deny_paths", "add_only_paths", "publish_checks", "caps", "cross_family_review"}
problems = []
if type(c.get("version")) is not int or c["version"] != 1:
    problems.append("version is not 1")
problems += ["unknown key %s" % k for k in c if k not in known]
for k in ("project", "repo", "claude_code_version", "workdir", "image_family"):
    if not (isinstance(c.get(k), str) and c[k].startswith("<") and c[k].endswith(">")):
        problems.append("%s is not a <placeholder>" % k)
if c.get("gate", {}).get("command") != "make all":
    problems.append("gate.command is not make all")
steps = c.get("steps", {})
for s in ("implement", "gate"):
    if s not in steps:
        problems.append("steps.%s missing" % s)
if ("qa" in steps) != bool((c.get("qa") or {}).get("command")):
    problems.append("qa.command and steps.qa do not go together")
for s, v in steps.items():
    if not v.get("machine"):
        problems.append("steps.%s.machine missing" % s)
if steps.get("implement", {}).get("if_reproduction") != {"model": "claude-opus-5-5", "effort": "xhigh"}:
    problems.append("implement.if_reproduction")
if c.get("caps") != {"open_prs": 15, "concurrent_runs": 5, "review_cycles": 3}:
    problems.append("caps are not the maxima")
if c.get("epic") != {"enabled": True, "max_lots": 16, "concurrency": 5, "integrator_paths": []}:
    problems.append("epic is not enabled at Maestro's maxima with no integrator paths")
if c.get("cross_family_review") != {"enabled": False}:
    problems.append("cross_family_review is not disabled")
for k in ("write_paths", "deny_paths", "add_only_paths", "publish_checks"):
    if not isinstance(c.get(k), list):
        problems.append("%s is not a list" % k)
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
out=$(py "$TMP/shape.py" "$TEMPLATE" 2>&1); rc=$?
check "the shipped template parses, pins version 1, and carries every key Maestro requires and no other" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# In the skeleton itself .maestro.yml is still the template, so it must equal its owned copy;
# a project's file is its own and is never compared.
if bash "$HERE/is-skeleton" "$ROOT"; then
    check "the skeleton's own .maestro.yml is identical to the owned seeded template" \
        'cmp -s "$ROOT/.maestro.yml" "$TEMPLATE"'
fi

d=$(fixture shipped)
cp "$ROOT/.github/agent-migrations" "$d/.github/agent-migrations"
py -c '
import sys, yaml
p = sys.argv[1]; c = yaml.safe_load(open(p))
c.update(project="demo", repo="o/demo", claude_code_version="2.1.296",
         workdir="/opt/work/demo", image_family="maestro-sandbox-demo")
c["gate"]["setup"] = ["make setup"]; c["steps"]["gate"]["machine"] = "c3d-standard-16"
c["write_paths"] = ["src/**"]
c["epic"]["integrator_paths"] = ["src/registry.ts"]
yaml.safe_dump(c, open(p, "w"), sort_keys=False)' "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "the shipped template, filled in with only its own lists, passes with no lane file beside it" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- a filled file -------------------------------------------------------
d=$(fixture ok); fill "$d"
out=$(run "$d"); rc=$?
check "a filled file passes with no lane list file in the tree" '[ $rc = 0 ] && grep -q "ok" <<<"$out" || { echo "$out"; false; }'
check "…and its message does not speak of the lane" '! grep -qi "lane" <<<"$out"'

d=$(fixture write-empty); fill "$d" 'c["write_paths"] = []'
out=$(run "$d"); rc=$?
check "an empty write_paths fails: Maestro refuses it" '[ $rc = 1 ] && grep -q "write_paths is empty" <<<"$out"'

d=$(fixture write-string); fill "$d" 'c["write_paths"] = "src/"'
out=$(run "$d"); rc=$?
check "a write_paths that is not a list of strings fails" '[ $rc = 1 ] && grep -q "write_paths must be a list of strings" <<<"$out"'

d=$(fixture deny-core); fill "$d" 'c["deny_paths"] = [x for x in c["deny_paths"] if x not in (".github", "skeleton.mk")]'
out=$(run "$d"); rc=$?
check "deny_paths missing a DENY_ANYWHERE or DENY_CORE name fails, naming each" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \".github\"" <<<"$out" && grep -q "deny_paths is missing \"skeleton.mk\"" <<<"$out"'
check "…and says why: Maestro's publisher knows only deny_paths" 'grep -q "Maestro" <<<"$out"'

d=$(fixture deny-skeleton-dir); fill "$d" 'c["deny_paths"].remove(".skeleton")'
out=$(run "$d"); rc=$?
check "the boundary's .skeleton/ core entry is required as the bare name .skeleton" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \".skeleton\"" <<<"$out"'

d=$(fixture deny-self); fill "$d" 'c["deny_paths"].remove(".maestro.yml")'
out=$(run "$d"); rc=$?
check "deny_paths missing .maestro.yml itself fails, reported once" \
    '[ $rc = 1 ] && [ "$(grep -c "deny_paths is missing \".maestro.yml\"" <<<"$out")" -eq 1 ]'

d=$(fixture deny-slash); fill "$d" 'c["deny_paths"] = [".github/" if x == ".github" else ("x/.claude" if x == ".claude" else x) for x in c["deny_paths"]]'
out=$(run "$d"); rc=$?
check "a required name given only in slash form fails: Maestro reads it as a root-anchored glob" \
    '[ $rc = 1 ] && grep -q "\".github\" is given only with a slash" <<<"$out" && grep -q "\".claude\" is given only with a slash" <<<"$out"'

d=$(fixture deny-case); fill "$d" 'c["deny_paths"] = [x.upper() for x in c["deny_paths"]]'
out=$(run "$d"); rc=$?
check "deny_paths names compare folded, as Maestro matches them (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-superset); fill "$d" 'c["deny_paths"] += ["secrets", "eslint.config.*", "docs/guards.md"]'
out=$(run "$d"); rc=$?
check "extra deny_paths entries that are valid names and globs pass (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-extra-bad-glob); fill "$d" 'c["deny_paths"] += ["x/[unclosed"]'
out=$(run "$d"); rc=$?
check "an extra deny_paths entry that is not a valid glob fails, naming key, entry and reason: Maestro refuses the whole file" \
    '[ $rc = 1 ] && grep -q "deny_paths: \"x/\[unclosed\" is not a glob Maestro accepts" <<<"$out"'

# --- glob validity: Maestro's validGlob on every list -------------------------
for case in 'write_paths|src/' 'write_paths|lib/{a,b}/**' 'write_paths|x/[bad' 'ui_paths|src/ui/' 'add_only_paths|db/{a}/*.sql'; do
    key=${case%%|*}; entry=${case#*|}
    d=$(fixture "glob-$RANDOM")
    K=$key E=$entry fill "$d" 'import os; c[os.environ["K"]] = c[os.environ["K"]] + [os.environ["E"]] if os.environ["K"] != "ui_paths" else [os.environ["E"]]'
    out=$(run "$d"); rc=$?
    check "$key entry $entry fails, naming the key and the entry" \
        '[ $rc = 1 ] && grep -qF "$key: \"$entry\" is not a glob Maestro accepts" <<<"$out"'
done

d=$(fixture glob-ok); fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py", "db/migrations/**"]; c["ui_paths"] = ["src/ui/**"]'
out=$(run "$d"); rc=$?
check "valid globs in write_paths and ui_paths pass (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-project-names); fill "$d" 'c["deny_paths"] = [x for x in c["deny_paths"] if x != "go.mod"]'
out=$(run "$d"); rc=$?
check "a deny name the lane list used to carry is no longer required (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- add_only_paths ------------------------------------------------------
d=$(fixture addonly-wrong); fill "$d" 'c["add_only_paths"] = ["db/migrations/*.sql"]'
out=$(run "$d"); rc=$?
check "add_only_paths not equal to <dir>*<suffix> per configured directory fails, naming the expected glob" \
    '[ $rc = 1 ] && grep -q "add_only_paths is missing \"db/migrations/\*.up.sql\"" <<<"$out" && grep -q "add_only_paths has \"db/migrations/\*.sql\"" <<<"$out"'

d=$(fixture addonly-uncovered)
fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py"]'
out=$(run "$d"); rc=$?
check "an add_only_paths entry no write_paths entry covers fails" \
    '[ $rc = 1 ] && grep -q "\"db/migrations/\*.up.sql\" is not covered by any write_paths entry" <<<"$out"'

d=$(fixture addonly-covered-wide)
fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py", "db/**"]'
out=$(run "$d"); rc=$?
check "an add_only_paths entry inside a wider ** write_paths entry is covered (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

for wp in '"*.sql"' '"*"'; do
    d=$(fixture "addonly-slashless-$RANDOM")
    fill "$d" "c[\"write_paths\"] = [$wp]"
    out=$(run "$d"); rc=$?
    check "write_paths [$wp] does not cover db/migrations/ (Maestro root-anchors a slashless glob)" \
        '[ $rc = 1 ] && grep -q "is not covered by any write_paths entry" <<<"$out"'
done

d=$(fixture addonly-covered-sql)
fill "$d" 'c["write_paths"] = ["db/migrations/*.sql"]'
out=$(run "$d"); rc=$?
check "write_paths db/migrations/*.sql covers the migrations (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture addonly-checksum)
printf 'db/migrations/  width=4  suffix=.txt  checksums=checksums.txt\n' > "$d/.github/agent-migrations"
fill "$d" 'c["add_only_paths"] = ["db/migrations/*.txt"]'
out=$(run "$d"); rc=$?
check "a checksum file an add_only_paths entry covers fails: it is appended to, never add-only" \
    '[ $rc = 1 ] && grep -q "db/migrations/checksums.txt" <<<"$out"'

d=$(fixture migrations-malformed); printf 'db/migrations  width=4\n' > "$d/.github/agent-migrations"; fill "$d"
out=$(run "$d"); rc=$?
check "a malformed agent-migrations fails closed, read by agent-migration-check's own parser" \
    '[ $rc = 1 ] && grep -q "agent-migrations" <<<"$out"'

# --- publish_checks ------------------------------------------------------
d=$(fixture checks-order); fill "$d" 'c["publish_checks"].reverse()'
out=$(run "$d"); rc=$?
check "publish_checks with the two required entries out of order fails, naming both" \
    '[ $rc = 1 ] && grep -q "publish_checks must start with" <<<"$out" && grep -q "agent-migration-renumber --worktree" <<<"$out"'

d=$(fixture checks-missing); fill "$d" 'c["publish_checks"] = c["publish_checks"][:1]'
out=$(run "$d"); rc=$?
check "publish_checks without the migration check fails" '[ $rc = 1 ] && grep -q "publish_checks must start with" <<<"$out"'

d=$(fixture checks-extra); fill "$d" 'c["publish_checks"] += ["scripts/check-api   ${MAESTRO_HEAD}", "scripts/lint-sql"]'
out=$(run "$d"); rc=$?
check "project checks after the two required ones pass, up to four in all (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture checks-five); fill "$d" 'c["publish_checks"] += ["a/b", "c/d", "e/f"]'
out=$(run "$d"); rc=$?
check "a fifth publish check fails: Maestro takes at most four" '[ $rc = 1 ] && grep -q "at most 4" <<<"$out"'

# --- version and the all-at-once report ----------------------------------
d=$(fixture version); fill "$d" 'c["version"] = True'
out=$(run "$d"); rc=$?
check "a version that is not the integer 1 fails" '[ $rc = 1 ] && grep -q "version" <<<"$out"'

d=$(fixture many); fill "$d" 'c["version"] = 2; c["write_paths"] = []; c["publish_checks"] = []; c["deny_paths"].remove(".github")'
out=$(run "$d"); rc=$?
check "every problem is reported at once" \
    '[ $rc = 1 ] && grep -q "version" <<<"$out" && grep -q "write_paths" <<<"$out" && grep -q "publish_checks" <<<"$out" && grep -q "deny_paths" <<<"$out"'

# --- placeholders left once the file is filled ------------------------------
d=$(fixture setup-placeholder); fill "$d" 'c["gate"]["setup"] = ["<install deps>"]; c["steps"]["gate"]["machine"] = "<machine>"'
out=$(run "$d"); rc=$?
check "a <…> placeholder left in a filled file fails, naming where: Maestro would load it and fail at run time" \
    '[ $rc = 1 ] && grep -q "gate.setup" <<<"$out" && grep -q "steps.gate.machine" <<<"$out"'

# --- epic ----------------------------------------------------------------
FIX='add epic.integrator_paths to .maestro.yml (the template carries the block)'
d=$(fixture epic-missing); fill "$d" 'del c["epic"]'
out=$(run "$d"); rc=$?
check "a missing epic block fails, with spec-audit's own fix sentence" \
    '[ $rc = 1 ] && grep -qF "$FIX" <<<"$out" && grep -q "built as one issue" <<<"$out"'

d=$(fixture epic-no-integrator); fill "$d" 'del c["epic"]["integrator_paths"]'
out=$(run "$d"); rc=$?
check "an epic with no integrator_paths key fails, with the same fix sentence" '[ $rc = 1 ] && grep -qF "$FIX" <<<"$out"'

d=$(fixture epic-integrator-string); fill "$d" 'c["epic"]["integrator_paths"] = "src/registry.ts"'
out=$(run "$d"); rc=$?
check "an integrator_paths that is not a list of strings fails" '[ $rc = 1 ] && grep -q "epic.integrator_paths must be a list of strings" <<<"$out"'

d=$(fixture epic-empty-list); fill "$d" 'c["epic"]["integrator_paths"] = []'
out=$(run "$d"); rc=$?
check "an empty integrator_paths list passes: the template ships one (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture epic-disabled); fill "$d" 'c["epic"]["enabled"] = False'
out=$(run "$d"); rc=$?
check "epic.enabled false fails" '[ $rc = 1 ] && grep -q "epic.enabled" <<<"$out"'

d=$(fixture epic-string-true); fill "$d" 'c["epic"]["enabled"] = "true"'
out=$(run "$d"); rc=$?
check "epic.enabled must be an exact boolean true, not the string" '[ $rc = 1 ] && grep -q "epic.enabled" <<<"$out"'

d=$(fixture epic-not-mapping); fill "$d" 'c["epic"] = True'
out=$(run "$d"); rc=$?
check "an epic that is not a mapping fails" '[ $rc = 1 ] && grep -q "epic must be a mapping" <<<"$out"'

d=$(fixture epic-max-lots); fill "$d" 'c["epic"]["max_lots"] = 17'
out=$(run "$d"); rc=$?
check "epic.max_lots above Maestro's maximum fails" '[ $rc = 1 ] && grep -q "epic.max_lots" <<<"$out"'

d=$(fixture epic-concurrency); fill "$d" 'c["epic"]["concurrency"] = 10'
out=$(run "$d"); rc=$?
check "epic.concurrency above Maestro's maximum (9) fails" '[ $rc = 1 ] && grep -q "epic.concurrency" <<<"$out"'
for n in 8 9; do
    d=$(fixture "epic-concurrency-$n"); fill "$d" "c[\"epic\"][\"concurrency\"] = $n"
    out=$(run "$d"); rc=$?
    check "epic.concurrency $n is accepted" '[ $rc = 0 ] || { echo "$out"; false; }'
done
d=$(fixture epic-max-lots-16); fill "$d" 'c["epic"]["max_lots"] = 16'
out=$(run "$d"); rc=$?
check "epic.max_lots 16 is accepted" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture epic-no-schema); fill "$d" 'c["epic"].update(max_lots=17, concurrency=9)'; rm -r "$d/.skeleton/maestro"
out=$(run "$d"); rc=$?
check "without the schema the built-in maxima apply: max_lots 17 fails, concurrency 9 does not" \
    '[ $rc = 1 ] && grep -q "epic.max_lots" <<<"$out" && ! grep -q "epic.concurrency" <<<"$out"'
d=$(fixture epic-schema-lower); fill "$d" 'c["epic"].update(concurrency=6)'
sed -i.bak 's/"maximum": 9/"maximum": 5/' "$d/.skeleton/maestro/schema.json"
out=$(run "$d"); rc=$?
check "the maxima follow the schema: a schema capping concurrency at 5 refuses 6" '[ $rc = 1 ] && grep -q "epic.concurrency must be a whole number from 1 to 5" <<<"$out"'

d=$(fixture epic-bad-schema); fill "$d" 'c["epic"].update(max_lots=17, concurrency=9)'
printf '{ not json' > "$d/.skeleton/maestro/schema.json"
out=$(run "$d"); rc=$?
check "a malformed schema falls back to the built-in maxima and says so with a · line" \
    '[ $rc = 1 ] && grep -q "^· .skeleton/maestro/schema.json is unreadable" <<<"$out" && grep -q "epic.max_lots" <<<"$out" && ! grep -q "epic.concurrency" <<<"$out"'
d=$(fixture epic-schema-str-max); fill "$d" 'c["epic"].update(concurrency=6)'
sed -i.bak 's/"maximum": 9/"maximum": "5"/' "$d/.skeleton/maestro/schema.json"
out=$(run "$d"); rc=$?
check "a non-int schema maximum falls back to the built-in maxima and says so" \
    '[ $rc = 0 ] && grep -q "^· .skeleton/maestro/schema.json is unreadable" <<<"$out"'

d=$(fixture epic-glob); fill "$d" 'c["epic"]["integrator_paths"].append("src/*.ts")'
out=$(run "$d"); rc=$?
check "a glob integrator entry fails: Maestro would refuse to load the file" \
    '[ $rc = 1 ] && grep -q "\"src/\*.ts\"" <<<"$out" && grep -q "Maestro" <<<"$out"'

d=$(fixture epic-bad-segment); fill "$d" 'c["epic"]["integrator_paths"].append("src/../x")'
out=$(run "$d"); rc=$?
check "an entry with a .. segment fails" '[ $rc = 1 ] && grep -q "src/../x" <<<"$out"'

for bad in 'src/{a}.ts' '/src/abs.ts' 'src/a`b.ts'; do
    d=$(fixture "epic-bad-$RANDOM")
    BAD="$bad" fill "$d" 'import os; c["epic"]["integrator_paths"].append(os.environ["BAD"])'
    out=$(run "$d"); rc=$?
    check "an integrator entry $bad fails: Maestro would refuse it" \
        '[ $rc = 1 ] && grep -qF "$bad" <<<"$out" && grep -q "Maestro" <<<"$out"'
done

d=$(fixture epic-lowered); fill "$d" 'c["epic"].update(max_lots=8, concurrency=2)'
out=$(run "$d"); rc=$?
check "lowering max_lots and concurrency still passes: Maestro allows only lowering" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- importing the module: spec-audit loads integrator_entry_problem by path --
cat > "$TMP/import.py" <<PY
import importlib.machinery, importlib.util, sys
sys.modules["yaml"] = None
loader = importlib.machinery.SourceFileLoader("mcc", "$ROOT/.github/scripts/maestro-config-check")
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)
assert m.integrator_entry_problem("src/*.ts")
assert m.integrator_entry_problem("src/registry.ts") is None
assert m.INTEGRATOR_REFUSED
PY
out=$(cd / && python3 "$TMP/import.py" 2>&1); rc=$?
check "importing the module by path needs no PyYAML and runs nothing (spec-audit's use)" \
    '[ $rc = 0 ] && [ -z "$out" ] || { echo "$out"; false; }'

# --- --doctor: the lines `make doctor` prints ----------------------------
doctor() { (cd / && python3 "$1/.github/scripts/maestro-config-check" --doctor) 2>&1; }
# PyYAML made unimportable without touching the script: a runner that blocks
# the module, then runs the script as __main__ (-I would ignore PYTHONPATH).
cat > "$TMP/no-yaml.py" <<'PY'
import runpy, sys
sys.modules["yaml"] = None
script = sys.argv[1]
sys.argv = [script] + sys.argv[2:]
runpy.run_path(script, run_name="__main__")
PY

d=$(fixture doc-absent); rm "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: no .maestro.yml is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$out" = "· no .maestro.yml — this project does not use Maestro (docs/maestro.md)" ]'

d=$(fixture doc-unfilled)
out=$(doctor "$d"); rc=$?
check "doctor: the unfilled template is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 1 ] && grep -q "^· .maestro.yml is the unfilled template" <<<"$out"'

d=$(fixture doc-empty-write); fill "$d" 'c["write_paths"] = []'
out=$(doctor "$d"); rc=$?
check "doctor: a filled file with empty write_paths prints a cross line, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml write_paths is empty — Maestro refuses it" <<<"$out"'

d=$(fixture doc-quiet-gaps); fill "$d" 'c["epic"].update(enabled=False, integrator_paths=[])'
out=$(doctor "$d"); rc=$?
check "doctor: empty integrator_paths, epic off and no ui_paths are three dot lines, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 3 ] && grep -q "^· .maestro.yml epic.integrator_paths is empty" <<<"$out" && grep -q "^· .maestro.yml epic.enabled is off" <<<"$out" && grep -q "^· .maestro.yml ui_paths is empty" <<<"$out" && ! grep -q "✗" <<<"$out"'

d=$(fixture doc-full); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
out=$(doctor "$d"); rc=$?
check "doctor: a fully set file prints nothing, exit 0" '[ $rc = 0 ] && [ -z "$out" ]'

d=$(fixture doc-wrong-type); fill "$d" 'c["write_paths"] = "src/"; c["ui_paths"] = "src/ui/"'
out=$(doctor "$d"); rc=$?
check "doctor: a list held as a string counts as empty" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml write_paths is empty" <<<"$out" && grep -q "^· .maestro.yml ui_paths is empty" <<<"$out"'

d=$(fixture doc-bad-yaml); printf 'a: [unclosed\n' > "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: invalid YAML prints a cross line, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml cannot be read as YAML: " <<<"$out"'

d=$(fixture doc-empty); : > "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: an empty .maestro.yml says it is empty, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is empty$" <<<"$out"'

d=$(fixture doc-not-mapping); printf -- '- a\n- b\n' > "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: a YAML list is not a mapping, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is not a YAML mapping: " <<<"$out"'

d=$(fixture doc-no-yaml); fill "$d"
out=$(cd / && python3 "$TMP/no-yaml.py" "$d/.github/scripts/maestro-config-check" --doctor 2>&1); rc=$?
check "doctor: without PyYAML is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$out" = "· .maestro.yml not read: PyYAML missing" ]'
out=$(cd / && python3 "$TMP/no-yaml.py" "$d/.github/scripts/maestro-config-check" 2>&1); rc=$?
check "default mode without PyYAML still refuses with its own text, exit 1" \
    '[ $rc = 1 ] && grep -q "^maestro-config-check needs PyYAML" <<<"$out"'

# --- doctor: a lane list file the project has not ported ----------------------
LANE_FILES=".github/agent-allowed-paths .github/agent-denied-names .github/agent-integrator-paths"
d=$(fixture doc-lane-unfilled)
printf '# roots\nsrc/\n' > "$d/.github/agent-allowed-paths"
out=$(doctor "$d"); rc=$?
check "doctor: a lane list with entries beside the unfilled template is a cross line naming the file, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .github/agent-allowed-paths still holds the retired lane.s list and .maestro.yml is not filled in: port it into .maestro.yml (write_paths / deny_paths / epic.integrator_paths) before deleting it" <<<"$out"'

d=$(fixture doc-lane-absent); rm "$d/.maestro.yml"
printf 'src/registry.ts\n' > "$d/.github/agent-integrator-paths"
out=$(doctor "$d"); rc=$?
check "doctor: an integrator list with entries and no .maestro.yml at all is the same cross line, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .github/agent-integrator-paths still holds the retired lane.s list" <<<"$out"'

d=$(fixture doc-denied-unfilled)
printf 'go.mod\nvite.config.ts\n' > "$d/.github/agent-denied-names"
out=$(doctor "$d"); rc=$?
check "doctor: the shipped denied-names list beside the unfilled template is a dot line, never a cross, exit 0 (must remain allowed)" \
    '[ $rc = 0 ] && ! grep -q "✗" <<<"$out" && grep -q "^· .github/agent-denied-names is retired: port any name you added into deny_paths, then delete it" <<<"$out"'

d=$(fixture doc-denied-filled); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
printf 'go.mod\n' > "$d/.github/agent-denied-names"
out=$(doctor "$d"); rc=$?
check "doctor: denied-names with .maestro.yml filled is the same dot line, exit 0" \
    '[ $rc = 0 ] && grep -q "^· .github/agent-denied-names is retired: port any name you added into deny_paths, then delete it" <<<"$out"'

d=$(fixture doc-lane-bom); rm "$d/.maestro.yml"
printf '\xef\xbb\xbf# only a comment after a BOM\n' > "$d/.github/agent-allowed-paths"
out=$(doctor "$d"); rc=$?
check "doctor: a lane list whose only line is a comment after a UTF-8 BOM holds no entries, exit 0 (must remain allowed)" \
    '[ $rc = 0 ] && ! grep -q "lane" <<<"$out"'

d=$(fixture doc-lane-bom-entry); rm "$d/.maestro.yml"
printf '\xef\xbb\xbfsrc/\n' > "$d/.github/agent-allowed-paths"
out=$(doctor "$d"); rc=$?
check "doctor: an entry after a UTF-8 BOM still counts, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .github/agent-allowed-paths" <<<"$out"'

d=$(fixture doc-lane-comments); rm "$d/.maestro.yml"
printf '# only comments\n\n   \n' > "$d/.github/agent-integrator-paths"
out=$(doctor "$d"); rc=$?
check "doctor: a lane list holding only comments and blanks is no line, exit 0 (must remain allowed)" \
    '[ $rc = 0 ] && ! grep -q "lane" <<<"$out"'

d=$(fixture doc-lane-ported); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
printf 'src/\n' > "$d/.github/agent-allowed-paths"
printf 'src/registry.ts\n' > "$d/.github/agent-integrator-paths"
out=$(doctor "$d"); rc=$?
check "doctor: with .maestro.yml filled, a lane list is a dot line saying to delete it, exit 0" \
    '[ $rc = 0 ] && grep -q "^· .github/agent-allowed-paths is retired; delete it once ported" <<<"$out" && grep -q "^· .github/agent-integrator-paths is retired; delete it once ported" <<<"$out" && ! grep -q "✗" <<<"$out"'

d=$(fixture doc-no-lane); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
out=$(doctor "$d"); rc=$?
check "doctor: no lane file means no lane line" '[ $rc = 0 ] && [ -z "$out" ]'

d=$(fixture doc-default-unchanged)
out=$(run "$d"); rc=$?
check "default mode on the unfilled template is unchanged: the skip line" \
    '[ $rc = 0 ] && [ "$out" = "  skip maestro-config-check: .maestro.yml is the unfilled template (\`project\` is a placeholder), so its lists are not checked until it is filled in" ]'

echo "maestro-config-check: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
