#!/usr/bin/env bash
# Tests for maestro-config-check's check_verify, schema rule (14): steps.verify
# and the verify block, both or neither; no model or if_reproduction on the
# verify step; at least one test_paths list; each glob valid and, read as a
# path, writable under the write boundary's own refusal.
#
# The vendored fixtures under .skeleton/maestro/fixtures/config/verify-* are
# replayed here. A fixture carries only Maestro's focused config, which the
# skeleton refuses for unrelated reasons (no deny core, no publish_checks, no
# epic), so each is overlaid onto a fully valid filled template: its verify
# step, its verify block, its write_paths and its deny_paths extras. An
# accepted fixture gives no problem; a refused one exactly the problem mapped
# to it below, and no other, so an unrelated refusal can never pass for it.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# From /, so a yaml.py in a checkout cannot stand in for PyYAML.
py() { (cd / && python3 "$@"); }
if ! py -c 'import yaml' 2>/dev/null; then
    echo "maestro-config-check-verify.test.sh needs PyYAML (pip install pyyaml); refusing to report green with no checks run" >&2
    exit 1
fi

# A scratch repository holding the real check, boundary, migration check,
# schema and seeded migrations config, so a drift between them fails here.
REPO=$TMP/repo
mkdir -p "$REPO/.github/scripts" "$REPO/.skeleton/maestro"
cp "$ROOT/.github/scripts/maestro-config-check" "$REPO/.github/scripts/"
cp "$ROOT/.github/agent-write-boundary" "$ROOT/.github/agent-migration-check" "$REPO/.github/"
cp "$ROOT/.skeleton/seeded/agent-migrations" "$REPO/.github/agent-migrations"
cp "$ROOT/.skeleton/maestro/schema.json" "$REPO/.skeleton/maestro/"

# The driver: imports the check by path and judges config dicts built from the
# filled template, through problems_of, the function the CLI runs.
cat > "$TMP/driver.py" <<'PY'
import copy, glob, importlib.machinery, importlib.util, json, os, sys
import yaml

repo, root, case = sys.argv[1], sys.argv[2], sys.argv[3]
loader = importlib.machinery.SourceFileLoader("mcc", os.path.join(repo, ".github/scripts/maestro-config-check"))
spec = importlib.util.spec_from_loader(loader.name, loader)
mcc = importlib.util.module_from_spec(spec)
loader.exec_module(mcc)

def baseline():
    c = yaml.safe_load(open(os.path.join(root, ".skeleton/seeded/maestro.yml")))
    c.update(project="demo", repo="o/demo", claude_code_version="2.1.296",
             workdir="/opt/work/demo", image_family="maestro-sandbox-demo")
    c["gate"]["setup"] = ["make setup"]
    c["steps"]["gate"]["machine"] = "c3d-standard-16"
    c["write_paths"] = ["src/**", "e2e/**"]
    c["epic"]["integrator_paths"] = ["src/registry.ts"]
    return c

def with_verify(c, step=None, block=None):
    c = copy.deepcopy(c)
    if step is not None:
        c["steps"]["verify"] = step
    if block is not None:
        c["verify"] = block
    return c

STEP = {"machine": "e2-standard-8"}
BLOCK = {"test_paths": {"gate": ["src/**/*.test.ts"], "qa": ["e2e/**/*.spec.ts"]}, "collect": "./collect.sh"}

PAIR = "steps.verify and the verify block go together: both or neither"
FIXED = "the verify step's model is fixed by Maestro"
ONE = "verify.test_paths: at least one of gate and qa is required"
def path_problem(key, entry):
    return 'verify.test_paths.%s: "%s", read as a path, matches no write_paths entry or matches a deny_paths entry' % (key, entry)
def glob_problem(key, entry):
    return 'verify.test_paths.%s: "%s" is not a glob Maestro accepts' % (key, entry)

# Each vendored verify fixture, by name, to the one problem it must give (None:
# accepted). A fixture whose refusal only Maestro's loader can judge goes in
# MAESTRO_ONLY with why; none does today. A fixture in neither fails the suite,
# so a contract sync adding one is classified before it is trusted.
EXPECTED = {
    "verify-accepted": None,
    # verify.collect: the schema's pattern \S says it; check_verify adds no second line.
    "verify-blank-collect": 'verify.collect: " " does not match \\S',
    "verify-block-without-step": PAIR,
    "verify-step-without-block": PAIR,
    "verify-empty-test-paths": ONE,
    "verify-glob-denied": path_problem("gate", "src/vite.config.ts"),
    "verify-glob-outside-write-paths": path_problem("gate", "scripts/**/*.test.ts"),
    "verify-step-with-if-reproduction": "steps.verify.if_reproduction: " + FIXED,
    "verify-step-with-model": "steps.verify.model: " + FIXED,
}
MAESTRO_ONLY = {}

def overlay(fixture):
    """The fixture's verify step, verify block, write_paths and deny_paths extras over the baseline."""
    c = baseline()
    c["steps"].pop("verify", None)
    c.pop("verify", None)
    if "verify" in fixture.get("steps", {}):
        c["steps"]["verify"] = fixture["steps"]["verify"]
    if "verify" in fixture:
        c["verify"] = fixture["verify"]
    c["write_paths"] = fixture["write_paths"]
    c["deny_paths"] = c["deny_paths"] + [d for d in fixture.get("deny_paths", []) if d not in c["deny_paths"]]
    return c

def judge(c, want):
    """'' when the problems are exactly `want`: None, none; a str, one starting with it; a list, one
    problem starting with each, in any order, and no other."""
    got = mcc.problems_of(c)
    wants = [] if want is None else [want] if isinstance(want, str) else list(want)
    left = list(got)
    for prefix in wants:
        hit = next((g for g in left if g.startswith(prefix)), None)
        if hit is None:
            break
        left.remove(hit)
    else:
        if not left:
            return ""
    return "want exactly the problems starting %r, got %s" % (wants, got)

def replay():
    out, seen = [], set()
    for path in sorted(glob.glob(os.path.join(root, ".skeleton/maestro/fixtures/config/verify-*.maestro.yml"))):
        name = os.path.basename(path)[:-len(".maestro.yml")]
        seen.add(name)
        verdict = json.load(open(path[:-len(".maestro.yml")] + ".verdict.json"))["verdict"]
        if name in MAESTRO_ONLY:
            continue
        if name not in EXPECTED:
            out.append("%s: not classified — map it in EXPECTED or MAESTRO_ONLY" % name)
            continue
        want = EXPECTED[name]
        if (want is None) != (verdict == "accepted"):
            out.append("%s: the map says %s, the fixture says %s" % (name, "accepted" if want is None else "refused", verdict))
            continue
        fixture = mcc.load_yaml(open(path).read())
        why = judge(overlay(fixture), want)
        if why:
            out.append("%s: %s" % (name, why))
    out += ["%s: mapped, but no such fixture" % n for n in sorted(set(EXPECTED) | set(MAESTRO_ONLY)) if n not in seen]
    if len(seen) < 2:
        out.append("found %d verify fixtures; the corpus is missing" % len(seen))
    return out

B = baseline()
CASES = {
    "baseline": (B, None),
    "accepted": (with_verify(B, STEP, BLOCK), None),
    "block-null-no-step": (dict(B, verify=None), None),
    "block-null-with-step": (with_verify(dict(B, verify=None), STEP), PAIR),
    "step-only": (with_verify(B, STEP), PAIR),
    "block-only": (with_verify(B, None, BLOCK), PAIR),
    # Maestro's loader refuses s.Model != "" and s.IfReproduction != nil (internal/config/config.go): a YAML
    # null loads as "" or nil, so a null-valued key is absent to it, and to this check.
    "model-null": (with_verify(B, dict(STEP, model=None), BLOCK), None),
    "model-empty": (with_verify(B, dict(STEP, model=""), BLOCK), None),
    "if-repro-null": (with_verify(B, dict(STEP, if_reproduction=None), BLOCK), None),
    "model-set": (with_verify(B, dict(STEP, model="claude-opus-5-5"), BLOCK), "steps.verify.model: " + FIXED),
    # {} decodes to a non-nil value in Maestro's loader: refused twice, the model it requires and the fixed model.
    "if-repro-empty-mapping": (with_verify(B, dict(STEP, if_reproduction={}), BLOCK),
                               ["steps.verify.if_reproduction.model: is required",
                                "steps.verify.if_reproduction: " + FIXED]),
    "effort-allowed": (with_verify(B, dict(STEP, effort="high", max_turns=0), BLOCK), None),
    "gate-null-qa-set": (with_verify(B, STEP, dict(BLOCK, test_paths={"gate": None, "qa": ["e2e/**/*.spec.ts"]})), None),
    "qa-absent-gate-set": (with_verify(B, STEP, dict(BLOCK, test_paths={"gate": ["src/**/*.test.ts"]})), None),
    "both-null": (with_verify(B, STEP, dict(BLOCK, test_paths={"gate": None, "qa": None})), ONE),
    "both-absent": (with_verify(B, STEP, dict(BLOCK, test_paths={})), ONE),
    "malformed-class": (with_verify(B, STEP, dict(BLOCK, test_paths={"gate": ["src/[unclosed.test.ts"]})),
                        glob_problem("gate", "src/[unclosed.test.ts")),
    "malformed-segment": (with_verify(B, STEP, dict(BLOCK, test_paths={"qa": ["e2e//x.spec.ts"]})),
                          glob_problem("qa", "e2e//x.spec.ts")),
    "valid-class": (with_verify(B, STEP, dict(BLOCK, test_paths={"gate": ["src/[ab]/*.test.ts"]})), None),
    "under-deny-name": (with_verify(B, STEP, dict(BLOCK, test_paths={"gate": ["src/node_modules/**/*.test.ts"]})),
                        path_problem("gate", "src/node_modules/**/*.test.ts")),
    "under-deny-name-folded": (with_verify(B, STEP, dict(BLOCK, test_paths={"qa": ["e2e/Node_Modules/x.spec.ts"]})),
                               path_problem("qa", "e2e/Node_Modules/x.spec.ts")),
    "under-deny-core": (with_verify(dict(B, write_paths=["**"]), STEP,
                                    dict(BLOCK, test_paths={"gate": [".github/x.test.sh"]})),
                        path_problem("gate", ".github/x.test.sh")),
    # Maestro's own example of the typo check's limit: src/**, read as a path, is two segments src/* matches.
    # A malformed write_paths or deny_paths entry is reported once, by check_globs, never a traceback.
    "malformed-write": (with_verify(dict(B, write_paths=["src/[x", "src/**", "e2e/**"]), STEP, BLOCK),
                        'write_paths: "src/[x" is not a glob Maestro accepts'),
    "malformed-deny": (with_verify(dict(B, deny_paths=B["deny_paths"] + ["src/[unclosed"]), STEP, BLOCK),
                       'deny_paths: "src/[unclosed" is not a glob Maestro accepts'),
    "wider-under-narrower-write": (with_verify(dict(B, write_paths=["src/*", "e2e/**"]), STEP,
                                               dict(BLOCK, test_paths={"gate": ["src/**"]})), None),
}

if case == "replay":
    problems = replay()
elif case == "keys":
    print("\n".join(sorted(CASES)))
    sys.exit(0)
elif case == "cli-accepted":
    with open(os.path.join(repo, ".maestro.yml"), "w") as fh:
        yaml.safe_dump(with_verify(B, STEP, BLOCK), fh, sort_keys=False)
    sys.exit(0)
else:
    config, want = CASES[case]
    why = judge(config, want)
    problems = [why] if why else []
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
drive() { py "$TMP/driver.py" "$REPO" "$ROOT" "$1" 2>&1; }

echo "maestro-config-check: verify (schema rule 14)"

out=$(drive replay); rc=$?
check "every vendored verify fixture, overlaid on a valid config, gives exactly its mapped problem or none" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# Every CASES key is driven by one case_check below; one never driven fails the suite.
driven=""
case_check() {
    driven="$driven $1"
    out=$(drive "$1"); rc=$?
    check "$2" '[ $rc = 0 ] || { echo "$out"; false; }'
}
case_check baseline "the filled template with no verify step and no verify block passes (must remain allowed)"
case_check accepted "a verify step with its block, both test lists inside write_paths, passes (must remain allowed)"
case_check block-null-no-step "verify: null with no verify step is neither, and passes (must remain allowed)"
case_check block-null-with-step "verify: null with a verify step is the step alone, and fails as a pair"
case_check step-only "a verify step without the verify block fails as a pair"
case_check block-only "a verify block without the verify step fails as a pair"
case_check model-null "a null model on the verify step is absent, as Maestro's loader reads it (must remain allowed)"
case_check model-empty "an empty model on the verify step is absent, as Maestro's loader reads it (must remain allowed)"
case_check if-repro-null "a null if_reproduction on the verify step is absent, as Maestro's loader reads it (must remain allowed)"
case_check model-set "a model on the verify step fails: its model is fixed"
case_check if-repro-empty-mapping "an empty if_reproduction mapping is refused twice: its model is required, and fixed"
case_check effort-allowed "effort and max_turns on the verify step pass (must remain allowed)"
case_check gate-null-qa-set "test_paths.gate null with qa set passes: null is an empty list (must remain allowed)"
case_check qa-absent-gate-set "test_paths.qa absent with gate set passes (must remain allowed)"
case_check both-null "test_paths gate and qa both null fails: at least one is required"
case_check both-absent "test_paths with neither list fails: at least one is required"
case_check malformed-class "an unclosed character class is not a glob Maestro accepts, and is reported once"
case_check malformed-segment "an empty segment is not a glob Maestro accepts, and is reported once"
case_check valid-class "a closed character class passes (must remain allowed)"
case_check under-deny-name "a test glob under a deny_paths name fails"
case_check under-deny-name-folded "a test glob under a deny_paths name in another case fails: names compare folded"
case_check under-deny-core "a test glob under the boundary's core fails though write_paths grants **"
case_check malformed-write "a malformed write_paths entry beside a verify block is one glob problem, not a traceback"
case_check malformed-deny "a malformed deny_paths extra beside a verify block is one glob problem, not a traceback"
case_check wider-under-narrower-write "src/** under write_paths src/* passes: read as a path, as Maestro reads it (must remain allowed)"

keys=$(drive keys); rc=$?
orphans=""
for k in $keys; do
    [[ " $driven " == *" $k "* ]] || orphans="$orphans $k"
done
check "every case in the driver's table is driven by a case_check (never driven: ${orphans:-none})" \
    '[ $rc = 0 ] && [ -n "$keys" ] && [ -z "$orphans" ]'

drive cli-accepted >/dev/null
out=$( (cd / && python3 "$REPO/.github/scripts/maestro-config-check") 2>&1); rc=$?
check "the CLI passes a filled .maestro.yml carrying a verify step and its block" \
    '[ $rc = 0 ] && grep -q "ok" <<<"$out" || { echo "$out"; false; }'

echo "maestro-config-check-verify: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
