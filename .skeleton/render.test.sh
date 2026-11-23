#!/bin/bash
# Self-check for .skeleton/render. Run: bash .skeleton/render.test.sh
#
# Hermetic: every render goes to a directory under mktemp, from the fixtures in
# .skeleton/render-fixtures/ (the rule cases are generated into mktemp first) and nothing else in this repo, so neither a real
# workflow nor a real project.json can turn it red or green.
#
# What it pins, in the order a reader would doubt it: the golden outputs, byte
# for byte; that the same inputs give the same bytes whatever the key order or
# hash seed; --check's exit codes; every schema refusal, each beside the nearest
# config that must keep rendering (generated, never committed: render-fixtures/make-rule-cases.py); the template
# rules; that hostile values render as inert data, proved by parsing the output
# with PyYAML rather than by reading it; and that a failure writes nothing.
#
# The golden outputs are the renderer's own, so they pin regressions, not
# correctness; the YAML round-trip below is the independent judge. After a
# deliberate change, re-render each into render-fixtures/expected/<config>/
# and read the diff before committing it.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
RENDER=$ROOT/.skeleton/render
FX=$ROOT/.skeleton/render-fixtures
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0

# The rule cases (invalid/, allowed/, rules.tsv) are generated, never committed: generated before any check, and
# a generator that fails stops the suite here rather than leaving every rule check to read an empty directory.
GEN=$TMP/rule-cases
python3 -I "$FX/make-rule-cases.py" "$GEN" >"$TMP/rule-cases.out" 2>&1 || {
    cat "$TMP/rule-cases.out" >&2
    echo "render.test.sh: generating the rule cases failed" >&2
    exit 1
}

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

# render_to <config> <outdir> [extra args…] — runs the renderer, keeps stderr
# in $TMP/err and the exit status in $rc.
render_to() {
    local cfg=$1 out=$2; shift 2
    mkdir -p "$out"
    "$RENDER" --template-dir "${TEMPLATES:-$FX/templates}" --config "$cfg" --output-dir "$out" "$@" \
        >"$TMP/out" 2>"$TMP/err"
    rc=$?
}

# A tree's content and modes, as one line per file, to prove "untouched".
snapshot() { (cd "$1" && find . -print0 | LC_ALL=C sort -z | xargs -0 ls -ld | awk '{print $1, $5, $NF}'; \
              find . -type f -print0 | LC_ALL=C sort -z | xargs -0 cksum 2>/dev/null); }

echo "skeleton render"

check "the renderer exists and is executable" '[ -x "$RENDER" ]'

# --- golden outputs ----------------------------------------------------------
for name in placeholder node multi tricky shards-two runs-on packages packages-shards gate-switches gate-switches-shards \
            gate-skip-paths gate-skip-paths-shards shards-profiles shards-profiles-switches \
            gate-cache gate-cache-shards gate-cache-skip-paths gate-cache-shards-profiles; do
    render_to "$FX/configs/$name.json" "$TMP/golden-$name"
    check "renders the $name config" '[ "$rc" -eq 0 ]'
    check "the $name render is byte-equal to its golden output" \
        'diff -r "$FX/expected/$name" "$TMP/golden-$name" >/dev/null'
done

# The proof switches' shapes, through a fixture laid out like gate.yml (templates-proof/): a slot that writes a
# whole job (decide-job, tested-tree-job, flake-check-job) needs a job's place to go.
PROOF_CONFIGS="gate-proofs-off gate-noop-jobs gate-draft-all gate-tested-tree gate-tested-tree-shards gate-tested-noop gate-verdict-app
               gate-verdict-attest gate-route gate-proofs-all gate-proofs-all-shards gate-proofs-noop
               gate-route-tested gate-route-tested-shards gate-route-tested-noop
               gate-small-runs-on gate-small-runs-on-shards gate-timeouts gate-timeouts-shards
               release-tags release-tags-push-off release-tags-shards
               release-tags-tags-only release-tags-tags-only-shards
               release-tags-tags-only-small release-tags-tags-only-shards-small"
for name in $PROOF_CONFIGS; do
    TEMPLATES=$FX/templates-proof render_to "$FX/configs/$name.json" "$TMP/golden-$name"
    check "renders the $name config through the proof fixture" '[ "$rc" -eq 0 ]'
    check "the $name render is byte-equal to its golden output" \
        'diff -r "$FX/expected/$name" "$TMP/golden-$name" >/dev/null'
done
# gate.small_runs_on: the four one-minute jobs take ubuntu-slim, every other job keeps the project's runner, and a
# project that sets nothing keeps its bytes (the goldens above).
runner_of() { awk '/^  [a-z-]+:$/ {job = $1} /^    runs-on:/ {print job, $2}' "$1"; }
SLIM_SOLO=$(printf '%s\n' 'decide: ubuntu-slim' 'harness: ubuntu-latest' 'gate: ubuntu-latest' 'flake-check: ubuntu-latest' \
                           'action-pins: ubuntu-slim' 'tested-tree: ubuntu-slim')
SLIM_SHARDED=$(printf '%s\n' 'decide: ubuntu-slim' 'harness: ubuntu-24.04' 'gate-shard: ubuntu-24.04' 'gate: ubuntu-slim' \
                              'flake-check: ubuntu-24.04' 'action-pins: ubuntu-slim' 'tested-tree: ubuntu-slim')
check "small_runs_on without shards: decide, action-pins and tested-tree are on ubuntu-slim, harness, gate and flake-check are not" \
    '[ "$(runner_of "$TMP/golden-gate-small-runs-on/gate-proof.yml")" = "$SLIM_SOLO" ]'
check "small_runs_on with shards: decide, the aggregator, action-pins and tested-tree are on ubuntu-slim, the harness and every leg keep runs_on" \
    '[ "$(runner_of "$TMP/golden-gate-small-runs-on-shards/gate-proof.yml")" = "$SLIM_SHARDED" ]'
# Prints each job on ubuntu-slim whose own timeout-minutes (a job-level key, four spaces in) is missing or over 15.
slim_untimed() { awk '/^  [a-z-]+:$/ {job = $1} /^    runs-on: ubuntu-slim$/ {need[job] = 1} /^    timeout-minutes: [0-9]+$/ {if ($2 <= 15) ok[job] = 1} END {for (j in need) if (!(j in ok)) print j}' "$@"; }
check "small_runs_on: every job of the small runner has a timeout of at most 15 minutes" \
    '[ -z "$(slim_untimed "$TMP/golden-gate-small-runs-on-shards/gate-proof.yml")" ] && [ -z "$(slim_untimed "$TMP/golden-gate-small-runs-on/gate-proof.yml")" ]'
# gate.small_runs_on moves `tag verdict` (a checkout and one script) to the slim runner; the harness and the make all
# job (Docker) keep runs_on, and a config without the key keeps its bytes (the release-tags goldens above).
SLIM_TAGS_SOLO=$(printf '%s\n' 'harness ubuntu-latest' 'gate ubuntu-latest' 'action-pins ubuntu-slim' 'tag-verdict ubuntu-slim')
SLIM_TAGS_SHARDED=$(printf '%s\n' 'harness ubuntu-24.04' 'gate-shard ubuntu-24.04' 'gate ubuntu-slim' 'action-pins ubuntu-slim' 'tag-verdict ubuntu-slim')
runner_pairs() { awk '/^  [a-z-]+:$/ {job = $1; sub(/:$/, "", job)} /^    runs-on:/ {print job, $2}' "$1"; }
check "small_runs_on with release_tags, no shards: tag verdict and action pins on ubuntu-slim, harness and make all keep runs_on" \
    '[ "$(runner_pairs "$TMP/golden-release-tags-tags-only-small/gate-proof.yml")" = "$SLIM_TAGS_SOLO" ]'
check "small_runs_on with release_tags and shards: tag verdict, the aggregator and action pins on ubuntu-slim, harness and the legs keep runs_on" \
    '[ "$(runner_pairs "$TMP/golden-release-tags-tags-only-shards-small/gate-proof.yml")" = "$SLIM_TAGS_SHARDED" ]'
check "small_runs_on: the tag verdict timeout stays 10, under the slim runner's 15" \
    '[ "$(awk "/^  tag-verdict:\$/ {on = 1} on && /^    timeout-minutes:/ {print \$2; exit}" "$TMP/golden-release-tags-tags-only-small/gate-proof.yml")" = 10 ]'
check "no small_runs_on: tag verdict keeps runs_on (must remain allowed)" \
    '[ "$(runner_pairs "$TMP/golden-release-tags-tags-only/gate-proof.yml" | grep tag-verdict)" = "tag-verdict ubuntu-latest" ] && [ "$(runner_pairs "$TMP/golden-release-tags-tags-only-shards/gate-proof.yml" | grep tag-verdict)" = "tag-verdict ubuntu-24.04" ]'
# gate.timeouts: a `timeout-minutes` on the harness, the make all job (each leg) and the action pins job as the project
# set them, replacing the slim runner's 10 on the pins; the aggregator, the decision and the recorder keep their own.
timeout_of() { awk '/^  [a-z-]+:$/ {job = $1} /^    timeout-minutes:/ {print job, $2}' "$1"; }
TIMEOUT_SOLO=$(printf '%s\n' 'decide: 5' 'harness: 40' 'gate: 90' 'action-pins: 45' 'tested-tree: 5')
TIMEOUT_SHARDED=$(printf '%s\n' 'decide: 5' 'harness: 40' 'gate-shard: 90' 'gate: 10' 'action-pins: 12' 'tested-tree: 5')
check "gate.timeouts without shards: the harness, the gate job and action-pins carry the project's minutes, nothing else is changed" \
    '[ "$(timeout_of "$TMP/golden-gate-timeouts/gate-proof.yml")" = "$TIMEOUT_SOLO" ]'
check "gate.timeouts with shards and small_runs_on: the harness, every leg and action-pins carry the project's minutes, the aggregator keeps 10" \
    '[ "$(timeout_of "$TMP/golden-gate-timeouts-shards/gate-proof.yml")" = "$TIMEOUT_SHARDED" ]'
check "no gate.timeouts: no job of the proof goldens but the ones the small runner and the proof jobs time has a timeout" \
    '! grep -rE "^    timeout-minutes:" "$TMP/golden-gate-proofs-off" "$TMP/golden-node" "$TMP/golden-gate-draft-all" "$TMP/golden-gate-route" >/dev/null'
check "no small_runs_on: no job of the proof goldens names ubuntu-slim" \
    '! grep -rqF ubuntu-slim "$TMP/golden-gate-proofs-all" "$TMP/golden-gate-proofs-all-shards" "$TMP/golden-gate-proofs-off" "$TMP/golden-node"'
TEMPLATES=$FX/templates-proof render_to "$FX/configs/node.json" "$TMP/proof-node"
check "every proof key off renders the proof fixture as no gate block at all does" \
    '[ "$rc" -eq 0 ] && diff -r "$FX/expected/gate-proofs-off" "$TMP/proof-node" >/dev/null'

render_to "$FX/configs/node-reordered.json" "$TMP/reordered"
check "key order in the config does not change a byte of the output" \
    'diff -r "$FX/expected/node" "$TMP/reordered" >/dev/null'

check "the outputs are LF only" '! grep -rl $'"'"'\r'"'"' "$TMP"/golden-* >/dev/null'
check "a template with no marker is copied byte for byte" \
    'cmp -s "$FX/templates/nested/plain.txt" "$TMP/golden-node/nested/plain.txt"'
check "a marker inside a line is left as it was" \
    'grep -qF "echo \"# oss-skeleton:insert toolchain-base\"" "$TMP/golden-multi/workflow.yml"'
check "no whole-line marker survives a render" \
    '! grep -rEq "^[[:space:]]*#[[:space:]]*oss-skeleton:insert" "$TMP"/golden-*'
check "\${{ in a template is left untouched" \
    'grep -qF "echo \"\${{ github.event_name }}\"" "$TMP/golden-node/workflow.yml"'

# --- determinism ---------------------------------------------------------------
for seed in 0 1 4242 random; do
    mkdir -p "$TMP/seed-$seed"
    PYTHONHASHSEED=$seed "$RENDER" --template-dir "$FX/templates" --config "$FX/configs/multi.json" \
        --output-dir "$TMP/seed-$seed" >/dev/null 2>&1
done
check "the same inputs give the same bytes under every hash seed" \
    'diff -r "$TMP/seed-0" "$TMP/seed-1" >/dev/null && diff -r "$TMP/seed-0" "$TMP/seed-4242" >/dev/null && diff -r "$TMP/seed-0" "$TMP/seed-random" >/dev/null'
render_to "$FX/configs/multi.json" "$TMP/golden-multi"
check "rendering twice into the same directory gives the same bytes" \
    'diff -r "$FX/expected/multi" "$TMP/golden-multi" >/dev/null'
check "the output names no path of this machine" '! grep -rqF "$TMP" "$TMP/golden-multi" && ! grep -rqF "$ROOT" "$TMP/golden-multi"'

# --- --check -------------------------------------------------------------------
cp -R "$FX/expected/node" "$TMP/check"
render_to "$FX/configs/node.json" "$TMP/check" --check
check "--check exits 0 on an output that matches" '[ "$rc" -eq 0 ]'
check "--check writes nothing" 'diff -r "$FX/expected/node" "$TMP/check" >/dev/null'
printf 'drift\n' >> "$TMP/check/nested/review.yml"
render_to "$FX/configs/node.json" "$TMP/check" --check
check "--check exits 1 on an output that drifted" '[ "$rc" -eq 1 ]'
check "--check names the file that drifted" 'grep -qF "nested/review.yml" "$TMP/out" "$TMP/err"'
check "--check leaves the drifted file as it was" 'tail -n 1 "$TMP/check/nested/review.yml" | grep -qx drift'
rm "$TMP/check/workflow.yml"
render_to "$FX/configs/node.json" "$TMP/check" --check
check "--check exits 1 on a missing output, and names it" '[ "$rc" -eq 1 ] && grep -qF "workflow.yml" "$TMP/out" "$TMP/err"'
render_to "$GEN/invalid/forbidden-env.json" "$TMP/check" --check
check "--check exits 2 on a config error" '[ "$rc" -eq 2 ]'
mkdir -p "$TMP/check-link" "$TMP/check-link-target"
cp "$FX/expected/node/workflow.yml" "$TMP/check-link/" && cp -R "$FX/expected/node/nested/." "$TMP/check-link-target/"
ln -s "$TMP/check-link-target" "$TMP/check-link/nested"
render_to "$FX/configs/node.json" "$TMP/check-link" --check
check "--check exits 2 on an output reached through a symlinked directory, as a write would" \
    '[ "$rc" -eq 2 ] && grep -qF "symlink" "$TMP/err"'
cp -R "$FX/expected/node" "$TMP/check-extra" && printf 'mine\n' > "$TMP/check-extra/project-file.txt"
render_to "$FX/configs/node.json" "$TMP/check-extra" --check
check "--check ignores a file no template produces" '[ "$rc" -eq 0 ]'

# --- validate ------------------------------------------------------------------
for name in placeholder node multi tricky node-reordered shards-two runs-on packages packages-shards gate-switches gate-switches-shards \
            gate-skip-paths gate-skip-paths-shards shards-profiles shards-profiles-switches \
            gate-cache gate-cache-shards gate-cache-skip-paths gate-cache-shards-profiles $PROOF_CONFIGS; do
    "$RENDER" validate --config "$FX/configs/$name.json" >/dev/null 2>&1; rc=$?
    check "validate accepts the $name config" '[ "$rc" -eq 0 ]'
done
"$RENDER" validate --config "$GEN/invalid/forbidden-env.json" >/dev/null 2>"$TMP/err"; rc=$?
check "validate exits 2 on an invalid config, naming the file" \
    '[ "$rc" -eq 2 ] &&grep -qF "forbidden-env.json" "$TMP/err"'

# --- every schema refusal, beside the input that must remain allowed ------------
listed=$TMP/listed; : > "$listed"
# One interpreter runs every rule's pair (the refusal, then the near miss) in-process: the same render code, one
# process instead of two per rule. It is the only reader of rules.tsv; a row it prints is
#   ROW rule validate-exit names-fragment render-exit fragment
# an exit status reads as CPython's would (SystemExit None 0, an int itself, anything else printed to the captured
# stderr and 1), a crash fails its own rule only (1, traceback captured), a rule listed twice prints DUP, and the
# pairs run a second time in reversed order: any row that changes prints UNSTABLE (state shared between cases).
RULES_BATCH=$TMP/rules-batch.py
cat > "$RULES_BATCH" <<'PYEOF'
import contextlib, importlib.machinery, importlib.util, io, os, sys, traceback
sys.dont_write_bytecode = True
render_path, fx, tmp, rules_file, templates = sys.argv[1:6]
loader = importlib.machinery.SourceFileLoader("render", render_path)
render = importlib.util.module_from_spec(importlib.util.spec_from_loader("render", loader))
loader.exec_module(render)

def exit_status(code, err):
    if code is None:
        return 0
    if isinstance(code, int):
        return code
    err.write("%s\n" % (code,))
    return 1

def run(argv):
    err = io.StringIO()
    with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(err):
        try:
            rc = exit_status(render.main(argv), err)
        except SystemExit as exit_:
            rc = exit_status(exit_.code, err)
        except Exception:
            traceback.print_exc(file=err)
            rc = 1
    return rc, err.getvalue()

rows = []
for line in open(rules_file, encoding="utf-8"):
    line = line.rstrip("\n")
    if not line.strip() or line.startswith("#"):
        continue
    rule, _, frag = line.partition("\t")
    rows.append((rule, frag.strip("\t")))

def pair(rule, frag, prefix):
    rc1, err = run(["validate", "--config", "%s/invalid/%s.json" % (fx, rule)])
    out = "%s/%sallowed-%s" % (tmp, prefix, rule)
    os.makedirs(out, exist_ok=True)
    rc2, _ = run(["--template-dir", templates, "--config", "%s/allowed/%s.json" % (fx, rule),
                  "--output-dir", out])
    named = 1 if frag in err and (frag or err) else 0
    return (rule, rc1, named, rc2, frag)

forward = [pair(r, f, "") for r, f in rows]
backward = [pair(r, f, "rev-") for r, f in reversed(rows)][::-1]
seen = set()
for row, again in zip(forward, backward):
    print("ROW\t%s\t%d\t%d\t%d\t%s" % row)
    if row[0] in seen:
        print("DUP\t%s" % row[0])
    seen.add(row[0])
    if row != again:
        print("UNSTABLE\t%s" % row[0])
PYEOF
batch_rules() { python3 -I "$RULES_BATCH" "$1" "$2" "$3" "$4" "$5"; }
batch_rules "$RENDER" "$GEN" "$TMP" "$GEN/rules.tsv" "$FX/templates" > "$TMP/rules-results"
while IFS=$'\t' read -r kind rule rc1 named rc2 frag; do
    case "$kind" in
        ROW) echo "$rule.json" >> "$listed"
             check "refuses $rule (exit 2, names \"$frag\")" '[ "$rc1" -eq 2 ] && [ "$named" -eq 1 ]'
             check "still renders the near miss of $rule" '[ "$rc2" -eq 0 ]' ;;
        DUP) nok "rules.tsv lists $rule once" ;;
        UNSTABLE) nok "the pair of $rule reads the same run forwards and in reverse order" ;;
    esac
done < "$TMP/rules-results"
orphans=$(cd "$GEN/invalid" && ls | LC_ALL=C sort | comm -23 - <(LC_ALL=C sort "$listed"))
check "every invalid fixture is in rules.tsv${orphans:+ (orphans: $orphans)}" '[ -z "$orphans" ]'
orphans=$(cd "$GEN/allowed" && ls | LC_ALL=C sort | comm -23 - <(LC_ALL=C sort "$listed"))
check "every allowed fixture is in rules.tsv${orphans:+ (orphans: $orphans)}" '[ -z "$orphans" ]'
# The generator itself: deterministic, and it never writes over what is there.
python3 -I "$FX/make-rule-cases.py" "$TMP/rule-cases-again" >/dev/null 2>&1
check "two generations of the rule cases into fresh directories are byte-identical" \
    'diff -r "$GEN" "$TMP/rule-cases-again" >/dev/null'
for existing in invalid allowed rules.tsv; do
    EXISTING_GEN=$TMP/rule-cases-existing-$existing; mkdir -p "$EXISTING_GEN"
    case "$existing" in rules.tsv) : > "$EXISTING_GEN/$existing" ;; *) mkdir "$EXISTING_GEN/$existing" ;; esac
    python3 -I "$FX/make-rule-cases.py" "$EXISTING_GEN" >/dev/null 2>"$TMP/err"; rc=$?
    check "the generator refuses an output directory that already holds $existing (must remain refused)" \
        '[ "$rc" -ne 0 ] && grep -qF "refusing to overwrite" "$TMP/err" && [ -z "$(ls "$EXISTING_GEN" | grep -vx "$existing")" ]'
done
for dangling in invalid allowed rules.tsv; do
    DANGLING_GEN=$TMP/rule-cases-dangling-$dangling; mkdir -p "$DANGLING_GEN"
    ln -s "$TMP/nowhere-$dangling" "$DANGLING_GEN/$dangling"
    python3 -I "$FX/make-rule-cases.py" "$DANGLING_GEN" >/dev/null 2>"$TMP/err"; rc=$?
    check "the generator refuses a dangling symlink at $dangling and writes nothing through it (must remain refused)" \
        '[ "$rc" -ne 0 ] && grep -qF "refusing to overwrite" "$TMP/err" && [ ! -e "$TMP/nowhere-$dangling" ]'
done
python3 -I "$FX/make-rule-cases.py" "$TMP/rule-cases-fresh-parent/nested" >/dev/null 2>&1; rc=$?
check "the generator creates an output directory that does not exist yet (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ -d "$TMP/rule-cases-fresh-parent/nested/invalid" ] && [ -f "$TMP/rule-cases-fresh-parent/nested/rules.tsv" ]'
# The batch reader itself, on stub renderers and a two-row rules file: each stub's exit status must read as CPython's.
STUB_FX=$TMP/stub-fx; mkdir -p "$STUB_FX/invalid" "$STUB_FX/allowed" "$STUB_FX/templates"
printf '# header\nr1\tmust name this\n' > "$STUB_FX/rules.tsv"
stub_rows() { # <stub body> [rules file] — prints the batch's rows, fragment last
    printf 'import sys\n%s\n' "$1" > "$TMP/stub-render"
    batch_rules "$TMP/stub-render" "$STUB_FX" "$TMP/stub-out" "${2:-$STUB_FX/rules.tsv}" "$STUB_FX/templates" 2>&1
}
stub_row() { stub_rows "$1" "$2" | awk -F'\t' '$1=="ROW" {print $3, $4, $5}'; }
check "a stub that names the fragment and returns 2 reads 2 and names it" \
    '[ "$(stub_row "def main(a):
    print(\"must name this\", file=sys.stderr); return 2")" = "2 1 2" ]'
check "a stub that names the fragment then raises a bare SystemExit reads 0 (the refusal fails)" \
    '[ "$(stub_row "def main(a):
    print(\"must name this\", file=sys.stderr); raise SystemExit")" = "0 1 0" ]'
check "a stub that calls sys.exit with a message reads 1 and prints the message" \
    '[ "$(stub_row "def main(a):
    sys.exit(\"must name this\")")" = "1 1 1" ]'
check "a stub that returns a string reads 1, not a crash of the batch" \
    '[ "$(stub_row "def main(a):
    return \"oops\"")" = "1 0 1" ]'
check "a stub that raises an exception fails that case with 1 and a traceback, and the batch goes on" \
    '[ "$(stub_row "def main(a):
    raise RuntimeError(\"must name this\")")" = "1 1 1" ]'
check "a stub that keeps module state across calls is reported UNSTABLE" \
    'stub_rows "n = []
def main(a):
    n.append(1); return 2 if len(n) < 3 else 0" | grep -q "^UNSTABLE"'
printf 'r1\tmust name this\nr1\tmust name this\n' > "$STUB_FX/rules-dup.tsv"
check "a rule listed twice in rules.tsv is reported DUP" \
    'stub_rows "def main(a): return 2" "$STUB_FX/rules-dup.tsv" | grep -q "^DUP"'
check "an empty fragment is named only when stderr has something, as grep -qF would" \
    '[ "$(printf "r1\t\n" > "$STUB_FX/rules-empty.tsv"; stub_row "def main(a): return 2" "$STUB_FX/rules-empty.tsv")" = "2 0 2" ]'
check "the batch of the real renderer has no DUP and no UNSTABLE row" '! grep -qE "^(DUP|UNSTABLE)" "$TMP/rules-results"'

# --- action_pins: the validated block, and render_pins.py's --orgs reading of it -----
PINS=$ROOT/.skeleton/render_pins.py
cat > "$TMP/pins.json" <<'PINSEOF'
{"version": 3, "toolchain": {"profiles": {"base": []}},
 "action_pins": {"accepted_unverifiable": [
   {"org": "NeonDatabase", "accepted_by": "Joyd", "accepted_on": "2026-10-19", "reason": "its IP allow list refuses GitHub-hosted runners"},
   {"org": "other-org", "accepted_by": "A. N. Other", "accepted_on": "2028-02-29", "reason": "SAML"}]}}
PINSEOF
"$RENDER" validate --config "$TMP/pins.json" >/dev/null 2>&1; rc=$?
check "validate accepts an action_pins block of two orgs" '[ "$rc" -eq 0 ]'
render_to "$TMP/pins.json" "$TMP/pins-out"
render_to "$FX/configs/placeholder.json" "$TMP/pins-placeholder"
check "action_pins is never rendered: the output equals the same config without it" \
    'diff -r "$TMP/pins-out" "$TMP/pins-placeholder" >/dev/null'
python3 -I "$PINS" --orgs "$TMP/pins.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
printf 'neondatabase\tJoyd\t2026-10-19\nother-org\tA. N. Other\t2028-02-29\n' > "$TMP/pins-want"
check "render_pins --orgs prints each accepted org, lowercased, with who and when" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/pins-want" && [ ! -s "$TMP/err" ]'
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "action_pins": {"accepted_unverifiable": []}}\n' > "$TMP/pins-empty.json"
python3 -I "$PINS" --orgs "$TMP/pins-empty.json" >"$TMP/out" 2>&1; rc=$?
check "render_pins --orgs: an empty list prints nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
python3 -I "$PINS" --orgs "$FX/configs/node.json" >"$TMP/out" 2>&1; rc=$?
check "render_pins --orgs: a project with no block prints nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
python3 -I "$PINS" --orgs "$TMP/absent.json" >"$TMP/out" 2>&1; rc=$?
check "render_pins --orgs: an absent file prints nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
printf '{"version": 3,\n' > "$TMP/pins-broken.json"
python3 -I "$PINS" --orgs "$TMP/pins-broken.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_pins --orgs: a file that does not parse fails, naming it" \
    '[ "$rc" -ne 0 ] && [ ! -s "$TMP/out" ] && grep -qF "pins-broken.json" "$TMP/err" && grep -qF "invalid JSON" "$TMP/err"'
python3 -I "$PINS" --orgs "$GEN/invalid/action-pins-org-duplicate-case.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_pins --orgs: a bad block fails, naming the JSON path, the refusal render prints" \
    '[ "$rc" -ne 0 ] && [ ! -s "$TMP/out" ] && grep -qF "action_pins.accepted_unverifiable[1].org" "$TMP/err"'
sed 's/"version": 3/"version": 2/' "$TMP/pins.json" > "$TMP/pins-v2.json"
python3 -I "$PINS" --orgs "$TMP/pins-v2.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_pins --orgs: a version 2 file carrying the block fails" \
    '[ "$rc" -ne 0 ] && [ ! -s "$TMP/out" ] && grep -qF "action_pins" "$TMP/err" && grep -qF "version 2" "$TMP/err"'
printf '{"version": 2, "toolchain": {"profiles": {"base": []}}}\n' > "$TMP/pins-v2-none.json"
python3 -I "$PINS" --orgs "$TMP/pins-v2-none.json" >"$TMP/out" 2>&1; rc=$?
check "render_pins --orgs: a version 2 file with no block prints nothing, exit 0 (the rest is render's)" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
printf '[]\n' > "$TMP/pins-array.json"
python3 -I "$PINS" --orgs "$TMP/pins-array.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_pins --orgs: a file that is not an object fails" '[ "$rc" -ne 0 ] && grep -qF "must be an object" "$TMP/err"'
python3 -I "$PINS" >"$TMP/out" 2>&1; rc=$?
check "render_pins with no --orgs is a usage error" '[ "$rc" -eq 2 ]'

# --- docs_check: the signed derogation, and render_docs.py's --limits and --notice -----
DOCS=$ROOT/.skeleton/render_docs.py
DC='"docs_check": {"root_max": 131072, "outside_max": 98304, "reason": "a long § Project, split pending", "accepted_by": "Joyd", "accepted_on": "2026-10-26"}'
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, %s}\n' "$DC" > "$TMP/docs.json"
"$RENDER" validate --config "$TMP/docs.json" >/dev/null 2>&1; rc=$?
check "validate accepts a docs_check derogation" '[ "$rc" -eq 0 ]'
render_to "$TMP/docs.json" "$TMP/docs-out"
render_to "$FX/configs/placeholder.json" "$TMP/docs-placeholder"
check "docs_check is never rendered: the output equals the same config without it" \
    'diff -r "$TMP/docs-out" "$TMP/docs-placeholder" >/dev/null'
python3 -I "$DOCS" --limits "$TMP/docs.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_docs --limits prints the derogated ceilings" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "ROOT_MAX=131072 OUTSIDE_MAX=98304" ] && [ ! -s "$TMP/err" ]'
python3 -I "$DOCS" --notice "$TMP/docs.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_docs --notice names both ceilings, why, who and when, on one line" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "docs-check ceilings raised: root 131072, outside 98304 — a long § Project, split pending (Joyd, 2026-10-26)" ]'
python3 -I "$DOCS" --limits "$FX/configs/node.json" >"$TMP/out" 2>&1; rc=$?
check "render_docs --limits: a project with no block prints the defaults, exit 0" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "ROOT_MAX=32768 OUTSIDE_MAX=10768" ]'
python3 -I "$DOCS" --notice "$FX/configs/node.json" >"$TMP/out" 2>&1; rc=$?
check "render_docs --notice: a project with no block prints nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
python3 -I "$DOCS" --limits "$TMP/absent.json" >"$TMP/out" 2>&1; rc=$?
check "render_docs --limits: an absent file prints the defaults, exit 0" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "ROOT_MAX=32768 OUTSIDE_MAX=10768" ]'
python3 -I "$DOCS" --limits "$TMP/pins-broken.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_docs --limits: a file that does not parse fails, naming it, and prints no limits" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "pins-broken.json" "$TMP/err" && grep -qF "invalid JSON" "$TMP/err"'
for mode in --limits --notice; do
    python3 -I "$DOCS" "$mode" "$GEN/invalid/docs-check-root-lowers.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
    check "render_docs $mode: a derogation that would lower a ceiling fails, naming the JSON path" \
        '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "docs_check.root_max: 32767 is outside" "$TMP/err"'
    python3 -I "$DOCS" "$mode" "$GEN/allowed/docs-check-root-lowers.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
    check "render_docs $mode: …while one at exactly the defaults is read (must remain allowed)" '[ "$rc" -eq 0 ] && [ -s "$TMP/out" ]'
done
sed 's/"version": 3/"version": 2/' "$TMP/docs.json" > "$TMP/docs-v2.json"
python3 -I "$DOCS" --limits "$TMP/docs-v2.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_docs --limits: a version 2 file carrying the block fails" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "docs_check" "$TMP/err" && grep -qF "version 2" "$TMP/err"'
python3 -I "$DOCS" --limits "$TMP/pins-v2-none.json" >"$TMP/out" 2>&1; rc=$?
check "render_docs --limits: a version 2 file with no block prints the defaults (the rest is render's)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "ROOT_MAX=32768 OUTSIDE_MAX=10768" ]'
python3 -I "$DOCS" --limits "$TMP/pins-array.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_docs --limits: a file that is not an object fails" '[ "$rc" -eq 2 ] && grep -qF "must be an object" "$TMP/err"'
python3 -I "$DOCS" >"$TMP/out" 2>&1; rc=$?
check "render_docs with neither --limits nor --notice is a usage error" '[ "$rc" -eq 2 ]'
python3 -I "$DOCS" --limits "$TMP/docs.json" --notice "$TMP/docs.json" >"$TMP/out" 2>&1; rc=$?
check "render_docs with both is a usage error" '[ "$rc" -eq 2 ]'

# --- delivery: the validated block, and render_delivery.py's --limits reading of it -----
DELIVERY=$ROOT/.skeleton/render_delivery.py
delivery_json() { printf '{"version": 3, "toolchain": {"profiles": {"base": []}}%s}\n' "${1:+, \"delivery\": $1}" > "$2"; }
DEFAULT_LIMITS="MIN=45 MAX=90 LINES=1000 RISK_LINES=400"
delivery_json '{"min_implement_minutes": 30, "max_implement_minutes": 120, "max_production_lines": 700, "max_risk_production_lines": 300}' "$TMP/delivery-full.json"
delivery_json '{"max_production_lines": 700}' "$TMP/delivery-partial.json"
delivery_json '{}' "$TMP/delivery-empty.json"
delivery_json '' "$TMP/delivery-none.json"
for name in full partial empty; do
    "$RENDER" validate --config "$TMP/delivery-$name.json" >/dev/null 2>&1; rc=$?
    check "validate accepts a $name delivery block" '[ "$rc" -eq 0 ]'
done
render_to "$TMP/delivery-full.json" "$TMP/delivery-out"
render_to "$TMP/delivery-none.json" "$TMP/delivery-bare"
check "delivery is never rendered: the output equals the same config without it" 'diff -r "$TMP/delivery-out" "$TMP/delivery-bare" >/dev/null'
python3 -I "$DELIVERY" --limits "$TMP/delivery-full.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_delivery --limits prints a full block's values" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "MIN=30 MAX=120 LINES=700 RISK_LINES=300" ] && [ ! -s "$TMP/err" ]'
python3 -I "$DELIVERY" --limits "$TMP/delivery-partial.json" >"$TMP/out" 2>&1; rc=$?
check "render_delivery --limits: a partial block takes the defaults for the rest (a project's 700 lines)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "MIN=45 MAX=90 LINES=700 RISK_LINES=400" ]'
for file in "$TMP/delivery-empty.json" "$TMP/delivery-none.json" "$FX/configs/node.json" "$TMP/absent.json"; do
    python3 -I "$DELIVERY" --limits "$file" >"$TMP/out" 2>&1; rc=$?
    check "render_delivery --limits: $(basename "$file") prints the defaults, exit 0" \
        '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$DEFAULT_LIMITS" ]'
done
python3 -I "$DELIVERY" --limits "$GEN/invalid/delivery-risk-over-max.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_delivery --limits: a refused block exits 2, names the key, prints no limits" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "delivery.max_risk_production_lines: 700 is over" "$TMP/err"'
delivery_json '{"min_implement_minutes": 100}' "$TMP/delivery-minonly.json"
python3 -I "$DELIVERY" --limits "$TMP/delivery-minonly.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_delivery --limits: a min the default max cannot hold names both and says which the file left out" \
    '[ "$rc" -eq 2 ] && grep -qF "\`min_implement_minutes\` 100 and \`max_implement_minutes\` 90 must satisfy" "$TMP/err" && grep -qF "the file sets \`min_implement_minutes\` and leaves out \`max_implement_minutes\`, which takes its default: set both" "$TMP/err"'
delivery_json '{"min_implement_minutes": -5}' "$TMP/delivery-negmin.json"
python3 -I "$DELIVERY" --limits "$TMP/delivery-negmin.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_delivery --limits: a negative min is refused without the 'set both' hint (that is not the cause)" \
    '[ "$rc" -eq 2 ] && grep -qF "must satisfy" "$TMP/err" && ! grep -qF "set both" "$TMP/err"'
python3 -I "$DELIVERY" --limits "$GEN/allowed/delivery-risk-over-max.json" >"$TMP/out" 2>&1; rc=$?
check "render_delivery --limits: …while risk equal to the ceiling is read (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "MIN=45 MAX=90 LINES=600 RISK_LINES=600" ]'
python3 -I "$DELIVERY" --limits "$TMP/pins-broken.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_delivery --limits: a file that does not parse fails, naming it" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "pins-broken.json" "$TMP/err"'
sed 's/"version": 3/"version": 2/' "$TMP/delivery-full.json" > "$TMP/delivery-v2.json"
python3 -I "$DELIVERY" --limits "$TMP/delivery-v2.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_delivery --limits: a version 2 file carrying the block fails" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "delivery" "$TMP/err" && grep -qF "version 2" "$TMP/err"'
python3 -I "$DELIVERY" --limits "$TMP/pins-v2-none.json" >"$TMP/out" 2>&1; rc=$?
check "render_delivery --limits: a version 2 file with no block prints the defaults" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$DEFAULT_LIMITS" ]'
python3 -I "$DELIVERY" >"$TMP/out" 2>&1; rc=$?
check "render_delivery without --limits is a usage error" '[ "$rc" -eq 2 ]'
# expires_on and remediation_owner: optional, and an expired derogation is refused.
dcx() {  # <extra keys, `, "k": "v"` form>: a derogation signed 2026-10-26 plus them
    printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "docs_check": {"root_max": 65536, "outside_max": 40000, "reason": "r", "accepted_by": "Joyd", "accepted_on": "2026-10-26"%s}}\n' "$1" > "$TMP/dcx.json"
    DOCS_CHECK_TESTING=1 DOCS_CHECK_TODAY=${2:-2026-10-28} python3 -I "$DOCS" --limits "$TMP/dcx.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
}
dcx ''
check "render_docs: an existing five-key derogation still validates (back-compat)" '[ "$rc" -eq 0 ] && [ -s "$TMP/out" ]'
dcx ', "expires_on": "2026-12-31", "remediation_owner": "Joyd"'
check "render_docs: expires_on and remediation_owner are accepted together" '[ "$rc" -eq 0 ]'
dcx ', "expires_on": "2027-04-24"'
check "render_docs: expires_on exactly 180 days after accepted_on is accepted (must remain allowed)" '[ "$rc" -eq 0 ]'
dcx ', "expires_on": "2027-04-25"'
check "render_docs: expires_on 181 days after accepted_on is refused, naming the path" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "docs_check.expires_on" "$TMP/err" && grep -qF "180" "$TMP/err"'
dcx ', "expires_on": "2026-10-25"'
check "render_docs: expires_on before accepted_on is refused" '[ "$rc" -eq 2 ] && grep -qF "docs_check.expires_on" "$TMP/err"'
dcx ', "expires_on": "2026-13-45"'
check "render_docs: expires_on that is not a real date is refused" '[ "$rc" -eq 2 ] && grep -qF "docs_check.expires_on" "$TMP/err"'
dcx ', "expires_on": "2026-11-01"' 2026-11-02
check "render_docs: an expired derogation is refused, naming expires_on and the day" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "expired" "$TMP/err" && grep -qF "2026-11-01" "$TMP/err"'
dcx ', "expires_on": "2026-11-01"' 2026-11-02
DOCS_CHECK_TESTING=1 DOCS_CHECK_TODAY=2026-11-02 "$RENDER" validate --config "$TMP/dcx.json" >/dev/null 2>&1; rc=$?
check "render validate: an expired derogation still validates (the schema does not read the clock)" '[ "$rc" -eq 0 ]'
dcx ', "expires_on": "2027-04-25"' 2026-11-02
DOCS_CHECK_TESTING=1 DOCS_CHECK_TODAY=2026-11-02 "$RENDER" validate --config "$TMP/dcx.json" >/dev/null 2>&1; rc=$?
check "render validate: …while the 180-day bound is still a schema rule" '[ "$rc" -ne 0 ]'
dcx ', "expires_on": "2026-11-01"' 2026-11-01
check "render_docs: a derogation expiring today still holds (must remain allowed)" '[ "$rc" -eq 0 ]'
dcx ', "expires_on": "2026-11-01"' 2026-11-02
check "render_docs: with the clock overridden, a visible line on stderr says so" \
    'grep -qxF "docs-check: clock overridden to 2026-11-02 (DOCS_CHECK_TODAY)" "$TMP/err"'
dcx '' 2026-11-02
check "…also when the derogation is valid (--limits)" 'grep -qxF "docs-check: clock overridden to 2026-11-02 (DOCS_CHECK_TODAY)" "$TMP/err" && [ "$rc" -eq 0 ]'
DOCS_CHECK_TODAY=2099-01-01 python3 -I "$DOCS" --notice "$TMP/dcx.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "DOCS_CHECK_TODAY without DOCS_CHECK_TESTING=1 is ignored, with a one-line notice" \
    '[ "$rc" -eq 0 ] && grep -qxF "docs-check: DOCS_CHECK_TODAY ignored (DOCS_CHECK_TESTING=1 is not set)" "$TMP/err" && ! grep -q "clock overridden" "$TMP/err"'
DOCS_CHECK_TESTING=1 python3 -I "$DOCS" --notice "$TMP/dcx.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "…and DOCS_CHECK_TESTING=1 alone prints nothing about the clock (must remain allowed)" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'
# --codex-fallbacks: the one reader of project_doc_fallback_filenames, same on every Python.
fb() {  # <config.toml text>
    printf '%s' "$1" > "$TMP/fb.toml"; python3 -I "$DOCS" --codex-fallbacks "$TMP/fb.toml" >"$TMP/out" 2>"$TMP/err"; rc=$?
}
fb $'project_doc_fallback_filenames = ["A.md", \'B.md\']  # c\n'
check "render_docs --codex-fallbacks: a top-level array, both quote styles, trailing comment" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "A.md\nB.md")" ]'
fb $'[profiles.x] # my profile\nproject_doc_fallback_filenames = ["TEAM.md"]\n'
check "render_docs --codex-fallbacks: a key after a table header (with a trailing comment) is not top-level" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
fb $'project_doc_fallback_filenames = ["A.md", # first ]\n  "TEAM.md"]\n'
check "render_docs --codex-fallbacks: a comment holding ] inside the array does not end it" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "A.md\nTEAM.md")" ]'
fb $'# project_doc_fallback_filenames = ["X.md"]\nproject_doc_fallback_filenames = ["Y#.md"]\n'
check "render_docs --codex-fallbacks: a # inside a string is not a comment, a commented key is not read" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "Y#.md" ]'
fb ''
check "render_docs --codex-fallbacks: no key prints nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
dcx ', "remediation_owner": "   "'
check "render_docs: a blank remediation_owner is refused" '[ "$rc" -eq 2 ] && grep -qF "docs_check.remediation_owner" "$TMP/err"'
dcx ', "remediation_owner": "'"$(printf 'x%.0s' $(seq 101))"'"'
check "render_docs: a remediation_owner over 100 characters is refused" '[ "$rc" -eq 2 ] && grep -qF "docs_check.remediation_owner" "$TMP/err"'
dcx ', "remediation_owner": "Jo\u200byd"'
check "render_docs: a remediation_owner with a format character is refused" '[ "$rc" -eq 2 ] && grep -qF "format character" "$TMP/err"'
dcx ', "remediation_owner": "Joyd", "expires_on": "2026-12-01"'
check "render_docs --notice names the expiry and owner when present" \
    'DOCS_CHECK_TESTING=1 DOCS_CHECK_TODAY=2026-10-28 python3 -I "$DOCS" --notice "$TMP/dcx.json" | grep -qF "expires 2026-12-01" && DOCS_CHECK_TESTING=1 DOCS_CHECK_TODAY=2026-10-28 python3 -I "$DOCS" --notice "$TMP/dcx.json" | grep -qF "owner Joyd"'
# The outside budget is the root budget minus the block's, spelled as two named
# mirrors, one per consumer: render_docs.py's (the sync reads it) and docs-check's
# own over its literals (it applies it on every run): the three literals mirror,
# the two spellings agree.
check "render_docs.py's budgets mirror docs-check's ROOT_MAX, BLOCK_MAX and derived OUTSIDE_MAX" \
    'grep -qx "ROOT_MAX=32768" "$ROOT/.claude/bin/docs-check" && grep -qx "BLOCK_MAX=22000" "$ROOT/.claude/bin/docs-check" \
     && grep -qx "OUTSIDE_MAX=\$((ROOT_MAX - BLOCK_MAX))" "$ROOT/.claude/bin/docs-check" \
     && grep -qx "DEFAULT_ROOT_MAX = 32768" "$DOCS" && grep -qx "BLOCK_MAX = 22000" "$DOCS" \
     && grep -qx "DEFAULT_OUTSIDE_MAX = DEFAULT_ROOT_MAX - BLOCK_MAX" "$DOCS"'
check "…and the two spellings evaluate to the same figures: render_docs --defaults and docs-check's constants" \
    '[ "$(python3 -I "$DOCS" --defaults)" = "$(eval "$(sed -n "/^ROOT_MAX=/p;/^BLOCK_MAX=/p;/^OUTSIDE_MAX=/p" "$ROOT/.claude/bin/docs-check")"; echo "ROOT_MAX=$ROOT_MAX OUTSIDE_MAX=$OUTSIDE_MAX")" ]'
python3 -I "$DOCS" --defaults >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_docs --defaults prints the default ceilings, needing no file and no render" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "ROOT_MAX=32768 OUTSIDE_MAX=10768" ] && [ ! -s "$TMP/err" ]'
for outside in 10767 8000; do
    sed "s/\"outside_max\": 98304/\"outside_max\": $outside/" "$TMP/docs.json" > "$TMP/docs-low.json"
    python3 -I "$DOCS" --limits "$TMP/docs-low.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
    check "render_docs --limits: a docs_check outside_max of $outside, under the 10768 default, is refused naming the floor" \
        '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "docs_check.outside_max: '$outside' is outside 10768..1048576" "$TMP/err" \
         && grep -qF "the default rose from 8000 to 10768 when the outside budget became ROOT_MAX minus BLOCK_MAX" "$TMP/err" \
         && grep -qF "the sync refuses before writing anything" "$TMP/err"'
done
sed 's/"outside_max": 98304/"outside_max": 1048577/; s/"root_max": 131072/"root_max": 1048576/' "$TMP/docs.json" > "$TMP/docs-high.json"
python3 -I "$DOCS" --limits "$TMP/docs-high.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "an outside_max past the 1048576 ceiling gets the upper-bound error, with no advice to raise it" \
    '[ "$rc" -eq 2 ] && grep -qF "docs_check.outside_max: 1048577 is outside 10768..1048576" "$TMP/err" && ! grep -qF "raise outside_max" "$TMP/err" && ! grep -qF "rose from" "$TMP/err"'
sed 's/"outside_max": 98304/"outside_max": 10768/' "$TMP/docs.json" > "$TMP/docs-low.json"
python3 -I "$DOCS" --limits "$TMP/docs-low.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "…while an outside_max of exactly 10768 is read (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "ROOT_MAX=131072 OUTSIDE_MAX=10768" ]'
check "render_docs.py's Codex default mirrors docs-check's CODEX_DOC_MAX" \
    'grep -q "^CODEX_DOC_MAX=32768 " "$ROOT/.claude/bin/docs-check" && grep -qx "CODEX_DEFAULT_DOC_MAX = 32768" "$DOCS"'
# --codex-cap: the one reader of Codex's project_doc_max_bytes, needing no render.
codex_cap() {  # <config.toml text, or empty for no file>
    rm -f "$TMP/config.toml"; [ -z "$1" ] || printf '%s' "$1" > "$TMP/config.toml"
    python3 -I "$DOCS" --codex-cap "$TMP/config.toml" >"$TMP/out" 2>"$TMP/err"; rc=$?
}
codex_cap ''
check "render_docs --codex-cap: no config.toml prints Codex's default" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = 32768 ]'
codex_cap $'model = "m"\nproject_doc_max_bytes = 65_536  # raised\n[t]\nproject_doc_max_bytes = 1\n'
check "render_docs --codex-cap: a top-level value, digit separators and comment, before any table" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = 65536 ]'
codex_cap $'[t]\nproject_doc_max_bytes = 65536\n'
check "render_docs --codex-cap: a value inside a table is not Codex's" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = 32768 ]'
codex_cap $'project_doc_max_bytes = 9223372036854775807\n'
check "render_docs --codex-cap: the largest signed 64-bit integer is read whole" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = 9223372036854775807 ]'
codex_cap "project_doc_max_bytes = $(printf '9%.0s' $(seq 5000))"$'\n'
check "render_docs --codex-cap: a 5000-digit value exits 2 naming its line, without a traceback" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "line 1: project_doc_max_bytes = 999" "$TMP/err" && ! grep -q Traceback "$TMP/err"'
for bad in 9223372036854775808 065536 0x10000 +65536 '"65536"' 65536.0; do
    codex_cap "project_doc_max_bytes = $bad"$'\n'
    check "render_docs --codex-cap: $bad exits 2, naming its line, printing no number" \
        '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "line 1: project_doc_max_bytes = $bad: " "$TMP/err"'
done

# --- features: validated against .skeleton/catalogue.json, never rendered -----------------
FT=$(python3 -I -c 'import json,sys; print(json.dumps({s: {"on": True, "rev": m["rev"]} for s, m in json.load(open(sys.argv[1]))["modules"].items()}))' "$ROOT/.skeleton/catalogue.json")
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": %s}\n' "$FT" > "$TMP/features.json"
"$RENDER" validate --config "$TMP/features.json" >/dev/null 2>&1; rc=$?
check "validate accepts a features block naming every module of the catalogue" '[ "$rc" -eq 0 ]'
render_to "$TMP/features.json" "$TMP/features-out"
render_to "$FX/configs/placeholder.json" "$TMP/features-placeholder"
check "features is never rendered: the output equals the same config without it" \
    'diff -r "$TMP/features-out" "$TMP/features-placeholder" >/dev/null'

# --- gate: opt-in switches and skip_paths, and off is the bytes of no block at all ----------
# with_gate <config> <gate block json> <out> — the config with its `gate` block set.
with_gate() {
    python3 -I -c 'import json, sys; c = json.load(open(sys.argv[1])); c["gate"] = json.loads(sys.argv[2]); print(json.dumps(c))' "$1" "$2" > "$3"
}
for name in node shards-two; do
    for label in empty both-false skip-paths-empty cache-empty all-off proofs-off harness-inputs-empty; do
        case $label in
            empty) block='{}' ;;
            both-false) block='{"cancel_superseded_pr_runs": false, "skip_draft_gate": false}' ;;
            skip-paths-empty) block='{"skip_paths": []}' ;;
            cache-empty) block='{"cache": []}' ;;
            all-off) block='{"cancel_superseded_pr_runs": false, "skip_draft_gate": false, "skip_paths": [], "cache": []}' ;;
            proofs-off) block='{"skip_tested_tree": false, "skip_make_all_job": false, "skip_flake_check_job": false,
                                "skip_when_attested": false, "route_harness": false, "harness_inputs": []}' ;;
            harness-inputs-empty) block='{"harness_inputs": []}' ;;
        esac
        with_gate "$FX/configs/$name.json" "$block" "$TMP/gate-off-$name-$label.json"
        render_to "$TMP/gate-off-$name-$label.json" "$TMP/gate-off-$name-$label"
        check "gate $label on $name: the output is byte-equal to the same config without the block" \
            '[ "$rc" -eq 0 ] && diff -r "$FX/expected/$name" "$TMP/gate-off-$name-$label" >/dev/null'
    done
done
for name in node shards-two; do
    with_gate "$FX/configs/$name.json" '{"cancel_superseded_pr_runs": true}' "$TMP/gate-cancel-$name.json"
    render_to "$TMP/gate-cancel-$name.json" "$TMP/golden-gate-cancel-$name"
    check "gate.cancel_superseded_pr_runs alone renders on $name" '[ "$rc" -eq 0 ]'
    with_gate "$FX/configs/$name.json" '{"skip_draft_gate": true}' "$TMP/gate-draft-$name.json"
    render_to "$TMP/gate-draft-$name.json" "$TMP/golden-gate-draft-$name"
    check "gate.skip_draft_gate alone renders on $name" '[ "$rc" -eq 0 ]'
    with_gate "$FX/configs/$name.json" '{"skip_paths": ["docs/**"], "skip_draft_gate": true}' "$TMP/gate-skip-draft-$name.json"
    render_to "$TMP/gate-skip-draft-$name.json" "$TMP/golden-gate-skip-draft-$name"
    check "gate.skip_paths beside skip_draft_gate renders on $name" '[ "$rc" -eq 0 ]'
done

printf '\xef\xbb\xbf{"version": 3, "toolchain": {"profiles": {"base": []}}}\n' > "$TMP/bom.json"
"$RENDER" validate --config "$TMP/bom.json" >/dev/null 2>"$TMP/err"; rc=$?
check "refuses a config that opens with a byte-order mark" '[ "$rc" -eq 2 ] && grep -qF "UTF-8" "$TMP/err"'
printf '{"version": 3, "toolchain": {"profiles": {"base": [{"run": ["echo \xff"]}]}}}\n' > "$TMP/latin1.json"
"$RENDER" validate --config "$TMP/latin1.json" >/dev/null 2>"$TMP/err"; rc=$?
check "refuses a config that is not UTF-8" '[ "$rc" -eq 2 ] && grep -qF "UTF-8" "$TMP/err"'
printf '{"version": 3,\r\n "toolchain": {"profiles": {"base": []}}}\r\n' > "$TMP/crlf.json"
"$RENDER" validate --config "$TMP/crlf.json" >/dev/null 2>&1; rc=$?
check "still accepts CRLF between JSON tokens (whitespace, not a value)" '[ "$rc" -eq 0 ]'
"$RENDER" validate --config "$TMP/absent.json" >/dev/null 2>"$TMP/err"; rc=$?
check "exits 2 on a config that does not exist" '[ "$rc" -eq 2 ]'

# --- template rules ------------------------------------------------------------
# template_case <name> <template line> — a one-file template set around the line.
template_case() {
    rm -rf "$TMP/t-$1"; mkdir -p "$TMP/t-$1"
    printf 'jobs:\n  x:\n    steps:\n%s\n      - run: true\n' "$2" > "$TMP/t-$1/w.yml"
    TEMPLATES=$TMP/t-$1 render_to "$FX/configs/node.json" "$TMP/t-out-$1"
}
template_case unknown '      # oss-skeleton:insert toolchain-deploy'
check "refuses an unknown slot, naming the file and line" \
    '[ "$rc" -eq 2 ] && grep -qF "w.yml:4" "$TMP/err" && grep -qF "toolchain-deploy" "$TMP/err"'
template_case tab $'\t# oss-skeleton:insert toolchain-base'
check "refuses a marker indented with a tab (a marker left unrendered)" '[ "$rc" -eq 2 ] && grep -qF "w.yml:4" "$TMP/err"'
template_case trailing '      # oss-skeleton:insert toolchain-base '
check "refuses a marker with trailing space" '[ "$rc" -eq 2 ] && grep -qF "w.yml:4" "$TMP/err"'
template_case upper '      # oss-skeleton:insert Toolchain-Base'
check "refuses a marker whose slot is not lowercase" '[ "$rc" -eq 2 ]'
template_case nospace '      #oss-skeleton:insert toolchain-base'
check "refuses a marker missing its space after #" '[ "$rc" -eq 2 ]'
template_case bare '      # oss-skeleton:insert'
check "refuses a marker with no slot" '[ "$rc" -eq 2 ]'
template_case substring '      - run: echo "# oss-skeleton:insert toolchain-deploy"'
check "still renders a marker-shaped substring inside a line, untouched" \
    '[ "$rc" -eq 0 ] && grep -qF "echo \"# oss-skeleton:insert toolchain-deploy\"" "$TMP/t-out-substring/w.yml"'
template_case good '      # oss-skeleton:insert toolchain-gate'
check "still renders a well-formed marker at any space indent" '[ "$rc" -eq 0 ]'

mkdir -p "$TMP/t-cr" && printf 'a: 1\r\n' > "$TMP/t-cr/w.yml"
TEMPLATES=$TMP/t-cr render_to "$FX/configs/node.json" "$TMP/t-out-cr"
check "refuses a template carrying CR" '[ "$rc" -eq 2 ] && grep -qF "w.yml" "$TMP/err"'
mkdir -p "$TMP/t-bin" && printf 'a: \xff\n' > "$TMP/t-bin/w.yml"
TEMPLATES=$TMP/t-bin render_to "$FX/configs/node.json" "$TMP/t-out-bin"
check "refuses a template that is not UTF-8" '[ "$rc" -eq 2 ] && grep -qF "UTF-8" "$TMP/err"'
mkdir -p "$TMP/t-link" && printf 'a: 1\n' > "$TMP/elsewhere.yml" && ln -s "$TMP/elsewhere.yml" "$TMP/t-link/w.yml"
TEMPLATES=$TMP/t-link render_to "$FX/configs/node.json" "$TMP/t-out-link"
check "refuses a symlink in the template directory" '[ "$rc" -eq 2 ]'
TEMPLATES=$TMP/no-such-dir render_to "$FX/configs/node.json" "$TMP/t-out-none"
check "exits 2 on a template directory that does not exist" '[ "$rc" -eq 2 ]'

mkdir -p "$TMP/t-locked/open" "$TMP/t-locked/shut"
printf 'a: 1\n' > "$TMP/t-locked/open/w.yml"; printf 'b: 1\n' > "$TMP/t-locked/shut/w.yml"
TEMPLATES=$TMP/t-locked render_to "$FX/configs/node.json" "$TMP/t-out-unlocked"
check "still renders a template tree whose every directory is readable" '[ "$rc" -eq 0 ] && [ -f "$TMP/t-out-unlocked/shut/w.yml" ]'
if [ "$(id -u)" -eq 0 ]; then
    echo "  skip the unreadable template directory: root reads through mode 000"
else
    chmod 000 "$TMP/t-locked/shut"
    TEMPLATES=$TMP/t-locked render_to "$FX/configs/node.json" "$TMP/t-out-locked"
    chmod 755 "$TMP/t-locked/shut"
    check "refuses a template directory it cannot read, rather than skipping it" \
        '[ "$rc" -eq 2 ] && grep -qF "shut" "$TMP/err" && [ -z "$(ls -A "$TMP/t-out-locked")" ]'
fi

# --- usage ---------------------------------------------------------------------
"$RENDER" >/dev/null 2>&1; rc=$?
check "exits 2 with no arguments" '[ "$rc" -eq 2 ]'
"$RENDER" frobnicate --config "$FX/configs/node.json" >/dev/null 2>&1; rc=$?
check "exits 2 on an unknown subcommand" '[ "$rc" -eq 2 ]'
"$RENDER" --template-dir "$FX/templates" --config "$FX/configs/node.json" --output-dir "$TMP/no-such-out" >/dev/null 2>&1; rc=$?
check "exits 2 on an output directory that does not exist" '[ "$rc" -eq 2 ] && [ ! -e "$TMP/no-such-out" ]'

# --- nothing is written unless everything rendered -----------------------------
mkdir -p "$TMP/partial-t/a" "$TMP/partial-out/a"
printf 'ok: 1\n# oss-skeleton:insert toolchain-gate\n' > "$TMP/partial-t/a/first.yml"
printf 'bad: 1\n# oss-skeleton:insert no-such-slot\n' > "$TMP/partial-t/z-last.yml"
printf 'previous\n' > "$TMP/partial-out/a/first.yml"
printf 'unrelated\n' > "$TMP/partial-out/keep.txt"
before=$(snapshot "$TMP/partial-out")
TEMPLATES=$TMP/partial-t render_to "$FX/configs/node.json" "$TMP/partial-out"
check "a template error in a later file exits 2" '[ "$rc" -eq 2 ]'
check "…and leaves the output directory exactly as it was" '[ "$(snapshot "$TMP/partial-out")" = "$before" ]'
TEMPLATES=$TMP/partial-t render_to "$GEN/invalid/expr-in-run.json" "$TMP/partial-out"
check "a config error leaves the output directory exactly as it was" \
    '[ "$rc" -eq 2 ] && [ "$(snapshot "$TMP/partial-out")" = "$before" ]'
rm "$TMP/partial-t/z-last.yml"
TEMPLATES=$TMP/partial-t render_to "$FX/configs/node.json" "$TMP/partial-out"
check "a good render replaces the file it produces" \
    '[ "$rc" -eq 0 ] && grep -qF "uses: actions/setup-node@" "$TMP/partial-out/a/first.yml"'
check "…leaves every other file alone" 'grep -qx unrelated "$TMP/partial-out/keep.txt"'
check "…and leaves no temporary directory behind" '[ "$(ls -A "$TMP/partial-out" | LC_ALL=C sort | tr "\n" " ")" = "a keep.txt " ]'

mkdir -p "$TMP/link-out" "$TMP/link-target"
ln -s "$TMP/link-target" "$TMP/link-out/nested"
before=$(snapshot "$TMP/link-out")
render_to "$FX/configs/node.json" "$TMP/link-out"
check "refuses to write through a symlink in the output directory" \
    '[ "$rc" -eq 2 ] && [ "$(snapshot "$TMP/link-out")" = "$before" ] && [ -z "$(ls -A "$TMP/link-target")" ]'

# --- the slot, read off the placeholder and the node project -------------------
P=$TMP/golden-placeholder/workflow.yml
N=$TMP/golden-node/workflow.yml
check "placeholder: no toolchain step is rendered, and the marker line is gone" \
    '! grep -q "setup-node" "$P" && ! grep -q "working-directory" "$P" && ! grep -q "oss-skeleton:insert toolchain-gate" "$P"'
check "node: the base steps are rendered into both templates" \
    'grep -qF "name: \"Set up Node\"" "$N" && grep -qF "name: \"Set up Node\"" "$TMP/golden-node/nested/review.yml"'
check "the gate role's steps carry the readiness condition, and nothing else carries one" \
    '[ "$(grep -c "if: \"steps.targets.outputs.filled == '"'"'true'"'"'\"" "$N")" -eq 2 ]'
check "no flag, grant or route slot exists any more" \
    '! grep -rqE "AGENT_(TOOLCHAIN|CAN_RUN_TESTS)|Bash\(|OPENCODE" "$TMP"/golden-*'
template_case flag '      # oss-skeleton:insert flag-can-run-tests'
check "refuses the retired flag-can-run-tests slot, naming the file and line" \
    '[ "$rc" -eq 2 ] && grep -qF "w.yml:4" "$TMP/err" && grep -qF "flag-can-run-tests" "$TMP/err"'
template_case flagtc '      # oss-skeleton:insert flag-toolchain-gate'
check "refuses the retired flag-toolchain-gate slot" '[ "$rc" -eq 2 ]'

# --- a v3 base whose actions/setup-go turns its default cache off still renders --
printf '{"version": 3, "toolchain": {"profiles": {"base": [{"uses": "actions/setup-go", "sha": "%s", "tag": "v5.5.0", "with": {"go-version": "1.24", "cache": "false"}}]}}}\n' \
    49933ea5288caeca8642d1e84afbd3f7d6820020 > "$TMP/go-off.json"
render_to "$TMP/go-off.json" "$TMP/go-off-out"
check "a v3 base with actions/setup-go and cache \"false\" renders" '[ "$rc" -eq 0 ] && grep -qF "\"cache\": \"false\"" "$TMP/go-off-out/workflow.yml"'
printf '{"version": 3, "toolchain": {"profiles": {"base": [{"uses": "actions/setup-go", "sha": "%s", "tag": "v5.5.0", "with": {"go-version": "1.24"}}]}}}\n' \
    49933ea5288caeca8642d1e84afbd3f7d6820020 > "$TMP/go-on.json"
"$RENDER" validate --config "$TMP/go-on.json" >/dev/null 2>"$TMP/err"; rc=$?
check "…and the same step without it is refused: the gate job's no-cache rule survives" \
    '[ "$rc" -eq 2 ] && grep -qF "turns on a cache by default" "$TMP/err"'

# --- release_tags: render_tags.py's table of kinds, its block, and its one reader -----
TAGS=$ROOT/.skeleton/render_tags.py
RT_BLOCK='{"workflow": ".github/workflows/ci.yml", "kinds": ["production", "staging"], "required_jobs": ["coverage"]}'
rt_json() { printf '{"version": 3, "toolchain": {"profiles": {"base": []}}%s}\n' "${1:+, $1}" > "$2"; }
rt_json "\"release_tags\": $RT_BLOCK" "$TMP/rt-ok.json"
rt_json '' "$TMP/rt-none.json"
render_to "$TMP/rt-ok.json" "$TMP/rt-out"
check "validate accepts a release_tags block" '[ "$rc" -eq 0 ]'
render_to "$TMP/rt-none.json" "$TMP/rt-bare"
check "release_tags is never rendered: the output equals the same config without it" 'diff -r "$TMP/rt-out" "$TMP/rt-bare" >/dev/null'
render_to "$FX/configs/placeholder.json" "$TMP/rt-placeholder"
check "release_tags: the placeholder config still renders (must remain allowed)" '[ "$rc" -eq 0 ]'
# --kind: one name, the kind it is, no config and no renderer.
for pair in staging-20261118-1:staging staging-20261118-12:staging v1.2.3-rc1:preprod v10.20.30-rc12:preprod v1.2.3:production v0.1.0:production; do
    python3 -I "$TAGS" --kind "${pair%%:*}" >"$TMP/out" 2>&1; rc=$?
    check "render_tags --kind ${pair%%:*} prints ${pair##*:}, exit 0" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "${pair##*:}" ]'
done
for name in staging-2026111-1 staging-20261118-0 staging-20261118-01 staging-20261118-1x v01.2.3 v1.2 v1.2.3-rc0 v1.2.3-rc1x V1.2.3 release-1; do
    python3 -I "$TAGS" --kind "$name" >"$TMP/out" 2>/dev/null; rc=$?
    check "render_tags --kind $name exits 1 with nothing on stdout" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ]'
done
# --select: names on stdin, the ones of one kind, in input order.
RT_NAMES=$(printf 'v1.2.3\nv1.2.3-rc1\nstaging-20261118-1\nv1.2\nv01.2.3\nrelease-1\n')
for pair in production:v1.2.3 preprod:v1.2.3-rc1 staging:staging-20261118-1; do
    printf '%s\n' "$RT_NAMES" | python3 -I "$TAGS" --select "${pair%%:*}" >"$TMP/out" 2>&1; rc=$?
    check "render_tags --select ${pair%%:*} prints only ${pair##*:}, exit 0" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "${pair##*:}" ]'
done
printf 'v1.2.3\nv1.2.4\n' | python3 -I "$TAGS" --select production >"$TMP/out" 2>&1; rc=$?
check "render_tags --select keeps the input order" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "v1.2.3\nv1.2.4")" ]'
python3 -I "$TAGS" --select production </dev/null >"$TMP/out" 2>&1; rc=$?
check "render_tags --select on an empty stdin prints nothing, exit 0" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
printf 'v1.2.3\n' | python3 -I "$TAGS" --select nightly >"$TMP/out" 2>/dev/null; rc=$?
check "render_tags --select nightly exits 1 with nothing on stdout" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ]'
printf 'v1.2.3\n\377\n' | python3 -I "$TAGS" --select production >"$TMP/out" 2>/dev/null; rc=$?
check "render_tags --select on stdin that is not UTF-8 exits 2" '[ "$rc" -eq 2 ]'
python3 -I "$TAGS" --kind v1.2.3 >"$TMP/out" 2>&1; rc=$?
check "render_tags --kind still answers in the same run (must remain allowed)" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "production" ]'
# --declaration: the block, read through render's strict loader.
python3 -I "$TAGS" --declaration "$TMP/rt-ok.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration prints one line, kinds in table order, the gate check added" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ] && [ "$(cat "$TMP/out")" = "{\"workflow\": \".github/workflows/ci.yml\", \"kinds\": [\"staging\", \"production\"], \"required_jobs\": [\"coverage\"], \"skip_default_branch_push\": false, \"skip_pull_requests\": false, \"on_demand_packages_token\": false, \"skip_on_demand_flake_check\": false, \"checks\": [[\".github/workflows/ci.yml\", [\"coverage\"]], [\".github/workflows/gate.yml\", [\"tag verdict\"]]]}" ]'
rt_json '"release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["preprod"], "required_jobs": ["tag verdict", "make all"], "skip_default_branch_push": true}' "$TMP/rt-gate.json"
python3 -I "$TAGS" --declaration "$TMP/rt-gate.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration with gate.yml as the workflow holds one check" \
    '[ "$rc" -eq 0 ] && grep -qF "\"checks\": [[\".github/workflows/gate.yml\", [\"tag verdict\", \"make all\"]]]}" "$TMP/out" && grep -qF "\"skip_default_branch_push\": true" "$TMP/out"'
rt_json '"release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["staging"], "required_jobs": ["coverage"], "skip_default_branch_push": true, "skip_pull_requests": true}' "$TMP/rt-tags-only.json"
python3 -I "$TAGS" --declaration "$TMP/rt-tags-only.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration prints skip_pull_requests true after skip_default_branch_push" \
    '[ "$rc" -eq 0 ] && grep -qF "\"skip_default_branch_push\": true, \"skip_pull_requests\": true" "$TMP/out"'
printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": [{"run": ["npm ci"], "packages_token": true}]}}, "release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["staging"], "required_jobs": ["coverage"], "skip_default_branch_push": true, "skip_pull_requests": true, "on_demand_packages_token": true}}' > "$TMP/rt-token.json"
python3 -I "$TAGS" --declaration "$TMP/rt-token.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration prints on_demand_packages_token true after skip_pull_requests" \
    '[ "$rc" -eq 0 ] && grep -qF "\"skip_pull_requests\": true, \"on_demand_packages_token\": true, \"skip_on_demand_flake_check\": false, \"checks\"" "$TMP/out"'
printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/ci.yml", "kinds": ["staging"], "required_jobs": ["coverage"], "skip_default_branch_push": true, "skip_pull_requests": true, "skip_on_demand_flake_check": true}}' > "$TMP/rt-noflake.json"
python3 -I "$TAGS" --declaration "$TMP/rt-noflake.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration prints skip_on_demand_flake_check true after on_demand_packages_token" \
    '[ "$rc" -eq 0 ] && grep -qF "\"on_demand_packages_token\": false, \"skip_on_demand_flake_check\": true, \"checks\"" "$TMP/out"'
python3 -I "$TAGS" --declaration "$GEN/invalid/release-tags-skip-prs-beside-cache.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration: skip_pull_requests beside gate.cache exits 2" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "refused beside \`gate.cache\`" "$TMP/err"'
# The real templates, not the fixture ones: only they hold the slots release_tags renders into.
TEMPLATES="$ROOT/.skeleton/templates" render_to "$TMP/rt-tags-only.json" "$TMP/rt-tags-only-out"
sed 's/"skip_pull_requests": true/"skip_pull_requests": false/' "$TMP/rt-tags-only.json" > "$TMP/rt-tags-off.json"
TEMPLATES="$ROOT/.skeleton/templates" render_to "$TMP/rt-tags-off.json" "$TMP/rt-tags-off-out"
check "…that render holds what release_tags renders, so the comparison below is not empty-handed" \
    'grep -qF "tag verdict" "$TMP/rt-tags-only-out/.github/workflows/gate.yml"'
check "skip_pull_requests true renders the mode: the push trigger alone, no pull_request key and no flake-check job" \
    '! grep -q "^  pull_request:" "$TMP/rt-tags-only-out/.github/workflows/gate.yml" && ! grep -q "flake-check:" "$TMP/rt-tags-only-out/.github/workflows/gate.yml"'
check "skip_pull_requests false renders today's gate.yml: the pull_request trigger and the flake-check job (must remain allowed)" \
    'grep -q "^  pull_request:" "$TMP/rt-tags-off-out/.github/workflows/gate.yml" && grep -q "flake-check:" "$TMP/rt-tags-off-out/.github/workflows/gate.yml"'
sed 's/, "skip_pull_requests": false//' "$TMP/rt-tags-off.json" > "$TMP/rt-tags-absent.json"
TEMPLATES="$ROOT/.skeleton/templates" render_to "$TMP/rt-tags-absent.json" "$TMP/rt-tags-absent-out"
check "skip_pull_requests false renders what the key's absence renders (must remain allowed)" \
    '[ "$rc" -eq 0 ] && ! grep -q skip_pull_requests "$TMP/rt-tags-absent.json" && diff -r "$TMP/rt-tags-absent-out" "$TMP/rt-tags-off-out" >/dev/null'
python3 -I "$TAGS" --declaration "$TMP/rt-none.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration with no block exits 1, stdout empty, one line on stderr" \
    '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ] && [ "$(wc -l < "$TMP/err" | tr -d " ")" -eq 1 ]'
python3 -I "$TAGS" --declaration "$GEN/invalid/release-tags-kind-duplicate.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration: an invalid block exits 2 naming its JSON path" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "release_tags.kinds[1]" "$TMP/err"'
python3 -I "$TAGS" --declaration "$GEN/invalid/release-tags-beside-skip-tested-tree.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration: a block beside gate.skip_tested_tree exits 2" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "release_tags: refused beside \`gate.skip_tested_tree\`" "$TMP/err"'
python3 -I "$TAGS" --declaration "$TMP/absent.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration: an absent file exits 2" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && [ -s "$TMP/err" ]'
# A crash is never exit 1, which means "no block": callers read 1 as an answer. Two trees whose sibling `render`
# is missing, or raises, hold only the reader.
mkdir -p "$TMP/rt-nosib" "$TMP/rt-raises"
cp "$TAGS" "$TMP/rt-nosib/render_tags.py"
cp "$TAGS" "$TMP/rt-raises/render_tags.py"
printf 'raise RuntimeError("boom")\n' > "$TMP/rt-raises/render"
for tree in rt-nosib rt-raises; do
    python3 -I "$TMP/$tree/render_tags.py" --declaration "$TMP/rt-ok.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
    check "render_tags --declaration with a crashing reader ($tree) exits 2, one line on stderr, no traceback" \
        '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && [ "$(wc -l < "$TMP/err" | tr -d " ")" -eq 1 ] && grep -q "^render_tags: unexpected" "$TMP/err"'
done
python3 -I "$TMP/rt-raises/render_tags.py" --kind v1.2.3 >"$TMP/out" 2>&1; rc=$?
check "render_tags --kind needs no render, so a render that raises does not touch it (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "production" ]'
python3 -I "$TAGS" --declaration "$TMP/rt-none.json" >/dev/null 2>&1; rc=$?
check "…and a valid file with no block still exits 1 (must remain allowed)" '[ "$rc" -eq 1 ]'
sed 's/"version": 3/"version": 2/' "$TMP/rt-ok.json" > "$TMP/rt-v2.json"
python3 -I "$TAGS" --declaration "$TMP/rt-v2.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "render_tags --declaration: a version 2 file exits 2" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
python3 -I "$TAGS" >/dev/null 2>&1; rc=$?
check "render_tags with no flag is a usage error, exit 2" '[ "$rc" -eq 2 ]'
python3 -I "$TAGS" --kind v1.2.3 --select production >/dev/null 2>&1; rc=$?
check "render_tags with two flags is a usage error, exit 2" '[ "$rc" -eq 2 ]'

# --- migrate: v1 and v2 to v3, an envelope migration --------------------------------
# migrate_case <name> <json> — writes $TMP/m-<name>.json and runs `render migrate`;
# stdout in $TMP/mout, stderr in $TMP/merr, status in $rc.
migrate_case() {
    printf '%s' "$2" > "$TMP/m-$1.json"
    "$RENDER" migrate --config "$TMP/m-$1.json" >"$TMP/mout" 2>"$TMP/merr"; rc=$?
}
STEP='{"name": "Set up Node", "uses": "actions/setup-node", "sha": "49933ea5288caeca8642d1e84afbd3f7d6820020", "tag": "v4.4.0", "with": {"node-version": "22"}}'
V1_ALL='{"version": 1, "toolchain": {"profiles": {"base": ['"$STEP"'], "gate": [{"run": ["make deps"]}],
  "implementer": [{"run": ["x"]}], "opencode": "malformed", "referee": 7}}, "command_permissions": {"test": [1]}}'
migrate_case all "$V1_ALL"
check "migrate: a v1 file with all four lane keys exits 0" '[ "$rc" -eq 0 ]'
check "migrate: stderr lists exactly the four removed keys, one line each" \
    '[ "$(wc -l < "$TMP/merr" | tr -d " ")" -eq 4 ] && grep -qx "removed command_permissions" "$TMP/merr" \
     && grep -qx "removed toolchain.profiles.implementer" "$TMP/merr" && grep -qx "removed toolchain.profiles.opencode" "$TMP/merr" \
     && grep -qx "removed toolchain.profiles.referee" "$TMP/merr"'
python3 - "$TMP/mout" "$TMP/m-all.json" <<'PY'
import json, sys
out = open(sys.argv[1], encoding="utf-8").read()
src = json.load(open(sys.argv[2], encoding="utf-8"))
got = json.loads(out)
want = {"version": 3, "toolchain": {"profiles": {"base": src["toolchain"]["profiles"]["base"], "gate": src["toolchain"]["profiles"]["gate"]}}}
sys.exit(0 if got == want and out == json.dumps(got, indent=2, ensure_ascii=False) + "\n" else 1)
PY
rc=$?
check "migrate: stdout is version 3 with base and gate unchanged, indent 2, one trailing newline, malformed removed fields dropped" '[ "$rc" -eq 0 ]'
cp "$TMP/mout" "$TMP/m-all-out.json"; "$RENDER" validate --config "$TMP/m-all-out.json" >/dev/null 2>&1; rc=$?
check "migrate: the output validates as v3" '[ "$rc" -eq 0 ]'
migrate_case none '{"version": 1, "toolchain": {"profiles": {"base": []}}}'
check "migrate: a v1 file with none of the keys only bumps the version (exit 0, empty stderr)" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && grep -qx "  \"version\": 3," "$TMP/mout"'
V3_RAW='{ "toolchain":{"profiles":{"base":[]}},   "version" : 3 }'
migrate_case v3raw "$V3_RAW"
check "migrate: a v3 input comes back byte for byte with an empty stderr" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3raw.json"'
V3_SHARDS='{"version":3,"runs_on":"ubuntu-24.04","toolchain":{"profiles":{"base":[]}},"shards":[{"name":"a","targets":["lint"]}]}'
migrate_case v3shards "$V3_SHARDS"
check "migrate: a v3 file holding runs_on and shards comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3shards.json"'
migrate_case v2 '{"version": 2, "toolchain": {"profiles": {"base": ['"$STEP"'], "gate": [{"run": ["make deps"]}]}}}'
check "migrate: a v2 file becomes version 3 with base and gate unchanged, nothing removed (exit 0, empty stderr)" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && grep -qx "  \"version\": 3," "$TMP/mout" && ! grep -q "\"version\": 2" "$TMP/mout"'
cp "$TMP/mout" "$TMP/m-v2-out.json"; "$RENDER" validate --config "$TMP/m-v2-out.json" >/dev/null 2>&1; rc=$?
check "migrate: the v2 output validates as v3" '[ "$rc" -eq 0 ]'
migrate_case v2golden '{"version": 2, "toolchain": {"profiles": {"base": []}}}'
check "migrate: a v2 file migrates to its golden, byte for byte" 'cmp -s "$TMP/mout" "$FX/migrate/v2-to-v3.json"'
migrate_case v1golden '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {}}'
check "migrate: a v1 file migrates directly to its v3 golden, byte for byte" 'cmp -s "$TMP/mout" "$FX/migrate/v1-to-v3.json"'
migrate_case v2shards '{"version": 2, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["lint"]}]}'
check "migrate: a v2 file holding shards exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`shards\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
rt_json "\"release_tags\": $RT_BLOCK" "$TMP/rt-v3.json"
migrate_case rtv3 "$(cat "$TMP/rt-v3.json")"
check "migrate: a v3 file holding release_tags comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-rtv3.json"'
migrate_case rtv2 '{"version": 2, "toolchain": {"profiles": {"base": []}}, "release_tags": '"$RT_BLOCK"'}'
check "migrate: a v2 file holding release_tags exits 2, naming the key and the version" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`release_tags\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case rtv1 '{"version": 1, "toolchain": {"profiles": {"base": []}}, "release_tags": '"$RT_BLOCK"'}'
check "migrate: a v1 file holding release_tags exits 2 naming the key" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`release_tags\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1runs '{"version": 1, "toolchain": {"profiles": {"base": []}}, "runs_on": "ubuntu-latest"}'
check "migrate: a v1 file holding runs_on exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`runs_on\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
PV='"preview": {"neon": {"project_id": "p", "base_branch": "main", "database": "d", "role": "r"}, "env": {}, "services": [{"name": "web", "context": "."}]}'
V3_PREVIEW='{"version":3,"toolchain":{"profiles":{"base":[]}},'"$PV"'}'
migrate_case v3preview "$V3_PREVIEW"
check "migrate: a v3 file holding a valid preview comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3preview.json"'
migrate_case v2preview '{"version": 2, "toolchain": {"profiles": {"base": []}}, '"$PV"'}'
check "migrate: a v2 file holding a valid preview exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`preview\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1preview '{"version": 1, "toolchain": {"profiles": {"base": []}}, '"$PV"'}'
check "migrate: a v1 file holding a valid preview exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`preview\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
AP='"action_pins": {"accepted_unverifiable": [{"org": "neondatabase", "accepted_by": "Joyd", "accepted_on": "2026-10-19", "reason": "its IP allow list refuses GitHub-hosted runners"}]}'
migrate_case v3pins '{"version":3,"toolchain":{"profiles":{"base":[]}},'"$AP"'}'
check "migrate: a v3 file holding a valid action_pins comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3pins.json"'
migrate_case v2pins '{"version": 2, "toolchain": {"profiles": {"base": []}}, '"$AP"'}'
check "migrate: a v2 file holding a valid action_pins exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`action_pins\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1pins '{"version": 1, "toolchain": {"profiles": {"base": []}}, '"$AP"'}'
check "migrate: a v1 file holding a valid action_pins exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`action_pins\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v3docs '{"version":3,"toolchain":{"profiles":{"base":[]}},'"$DC"'}'
check "migrate: a v3 file holding a valid docs_check comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3docs.json"'
migrate_case v2docs '{"version": 2, "toolchain": {"profiles": {"base": []}}, '"$DC"'}'
check "migrate: a v2 file holding a valid docs_check exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`docs_check\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1docs '{"version": 1, "toolchain": {"profiles": {"base": []}}, '"$DC"'}'
check "migrate: a v1 file holding a valid docs_check exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`docs_check\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v3features '{"version":3,"toolchain":{"profiles":{"base":[]}},"features":'"$FT"'}'
check "migrate: a v3 file holding a valid features block comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3features.json"'
FT_LAST=$(python3 -I -c 'import json,sys; b=json.loads(sys.argv[1]); del b[list(b)[-1]]; print(json.dumps(b))' "$FT")
migrate_case v3features-partial '{"version":3,"toolchain":{"profiles":{"base":[]}},"features":'"$FT_LAST"'}'
check "migrate: a v3 file whose features block lacks the catalogue's last module comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3features-partial.json"'
FT_ZZZ=$(python3 -I -c 'import json,sys; b=json.loads(sys.argv[1]); b["zzz"]={"on": True, "rev": 1}; print(json.dumps(b))' "$FT_LAST")
migrate_case v3features-partial-zzz '{"version":3,"toolchain":{"profiles":{"base":[]}},"features":'"$FT_ZZZ"'}'
check "migrate: a partial features block plus an unknown module exits 2, naming it, nothing passed through" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown module" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v2features '{"version": 2, "toolchain": {"profiles": {"base": []}}, "features": '"$FT"'}'
check "migrate: a v2 file holding a valid features block exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`features\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1features '{"version": 1, "toolchain": {"profiles": {"base": []}}, "features": '"$FT"'}'
check "migrate: a v1 file holding a valid features block exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`features\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
GT='"gate": {"cancel_superseded_pr_runs": true, "skip_draft_gate": false}'
migrate_case v3gate '{"version":3,"toolchain":{"profiles":{"base":[]}},'"$GT"'}'
check "migrate: a v3 file holding a valid gate block comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3gate.json"'
migrate_case v2gate '{"version": 2, "toolchain": {"profiles": {"base": []}}, '"$GT"'}'
check "migrate: a v2 file holding a valid gate block exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`gate\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1gate '{"version": 1, "toolchain": {"profiles": {"base": []}}, '"$GT"'}'
check "migrate: a v1 file holding a valid gate block exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`gate\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
DL='"delivery": {"max_production_lines": 700}'
migrate_case v3delivery '{"version":3,"toolchain":{"profiles":{"base":[]}},'"$DL"'}'
check "migrate: a v3 file holding a valid delivery block comes back byte for byte" \
    '[ "$rc" -eq 0 ] && [ ! -s "$TMP/merr" ] && cmp -s "$TMP/mout" "$TMP/m-v3delivery.json"'
migrate_case v2delivery '{"version": 2, "toolchain": {"profiles": {"base": []}}, '"$DL"'}'
check "migrate: a v2 file holding a valid delivery block exits 2, naming the key and the version (it predates it)" \
    '[ "$rc" -eq 2 ] && grep -qF "unknown key \`delivery\`" "$TMP/merr" && grep -qF "version 2" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v1delivery '{"version": 1, "toolchain": {"profiles": {"base": []}}, '"$DL"'}'
check "migrate: a v1 file holding a valid delivery block exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`delivery\`" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case v3badshard '{"version": 3, "toolchain": {"profiles": {"base": []}}, "shards": [{"name": "a", "targets": ["all"]}]}'
check "migrate: a v3 file that does not validate exits 2, nothing passed through" '[ "$rc" -eq 2 ] && grep -qF "shards[0].targets[0]" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case cache '{"version": 1, "toolchain": {"profiles": {"base": [], "gate": [{"uses": "actions/cache", "sha": "49933ea5288caeca8642d1e84afbd3f7d6820020", "tag": "v4"}]}}}'
check "migrate: a v1 gate profile with actions/cache exits 2, naming the JSON path: the migration never lets a cache through" \
    '[ "$rc" -eq 2 ] && grep -qF "toolchain.profiles.gate[0].uses" "$TMP/merr" && [ ! -s "$TMP/mout" ]'
migrate_case final '{"version": 1, "toolchain": {"profiles": {"base": [], "final": []}}}'
check "migrate: a v1 file with a final profile exits 2" '[ "$rc" -eq 2 ] && grep -qF "toolchain.profiles" "$TMP/merr" && grep -qF "final" "$TMP/merr"'
migrate_case badbase '{"version": 1, "toolchain": {"profiles": {"base": {"run": ["x"]}}}}'
check "migrate: a malformed base exits 2, naming toolchain.profiles.base" '[ "$rc" -eq 2 ] && grep -qF "toolchain.profiles.base" "$TMP/merr"'
migrate_case badgate '{"version": 1, "toolchain": {"profiles": {"base": [], "gate": [{"run": []}]}}}'
check "migrate: a malformed gate exits 2, naming toolchain.profiles.gate" '[ "$rc" -eq 2 ] && grep -qF "toolchain.profiles.gate[0]" "$TMP/merr"'
migrate_case topkey '{"version": 1, "toolchain": {"profiles": {"base": []}}, "extra": 1}'
check "migrate: an unknown top-level key exits 2" '[ "$rc" -eq 2 ] && grep -qF "unknown key \`extra\`" "$TMP/merr"'
migrate_case nan '{"version": NaN}'
check "migrate: NaN exits 2" '[ "$rc" -eq 2 ]'
migrate_case dup '{"version": 1, "version": 1, "toolchain": {"profiles": {"base": []}}}'
check "migrate: a duplicate key exits 2" '[ "$rc" -eq 2 ] && grep -qF "duplicate key" "$TMP/merr"'
migrate_case notjson '{"version": 1,'
check "migrate: not JSON exits 2" '[ "$rc" -eq 2 ]'
migrate_case v4 '{"version": 4, "toolchain": {"profiles": {"base": []}}}'
check "migrate: version 4 exits 2, naming version" '[ "$rc" -eq 2 ] && grep -qF "version" "$TMP/merr"'
migrate_case v2bad '{"version": 2, "toolchain": {"profiles": {"base": [], "referee": []}}}'
check "migrate: a v2 file that does not validate exits 2 (nothing is passed through)" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/mout" ]'
"$RENDER" migrate --config "$TMP/absent.json" >/dev/null 2>&1; rc=$?
check "migrate: a config that does not exist exits 2" '[ "$rc" -eq 2 ]'
"$RENDER" validate --config "$TMP/m-none.json" >/dev/null 2>"$TMP/err"; rc=$?
check "validate refuses a v1 file, naming .skeleton/sync and migrate" \
    '[ "$rc" -eq 2 ] && grep -qF ".skeleton/sync" "$TMP/err" && grep -qF "render migrate --config" "$TMP/err"'
render_to "$TMP/m-none.json" "$TMP/v1-out"
check "render refuses a v1 file and writes nothing" '[ "$rc" -eq 2 ] && [ -z "$(ls -A "$TMP/v1-out")" ]'
"$RENDER" validate --config "$TMP/m-v2golden.json" >/dev/null 2>"$TMP/err"; rc=$?
check "validate refuses a v2 file, naming .skeleton/sync and migrate" \
    '[ "$rc" -eq 2 ] && grep -qF "version\` 2 is the previous schema" "$TMP/err" && grep -qF ".skeleton/sync" "$TMP/err" && grep -qF "render migrate --config" "$TMP/err"'
render_to "$TMP/m-v2golden.json" "$TMP/v2-out"
check "render refuses a v2 file and writes nothing" '[ "$rc" -eq 2 ] && [ -z "$(ls -A "$TMP/v2-out")" ]'

# --- hostile values render as inert data, judged by a YAML parser --------------
if python3 -c 'import yaml' 2>/dev/null; then
    python3 - "$FX" "$TMP" <<'PY' > "$TMP/yaml.out" 2>&1
import json, shlex, sys, yaml
fx, tmp = sys.argv[1], sys.argv[2]
failures = []
def expect(cond, what):
    print(("ok   " if cond else "FAIL ") + what)

def load(name, path):
    with open("%s/golden-%s/%s" % (tmp, name, path), encoding="utf-8") as f:
        return yaml.safe_load(f)

def steps(doc, job):
    return doc["jobs"][job]["steps"]

for name in ("placeholder", "node", "multi", "tricky"):
    cfg = json.load(open("%s/configs/%s.json" % (fx, name), encoding="utf-8"))
    prof = cfg["toolchain"]["profiles"]
    # The gate role renders `base` then `gate`, read apart from the renderer.
    want = [s for p in ("base", "gate") for s in prof.get(p, [])]
    for path, job in (("workflow.yml", "gate"), ("nested/review.yml", "second-gate")):
        doc = load(name, path)
        got = steps(doc, job)
        got = got[2:-1] if path == "workflow.yml" else got[:-2]
        good = len(got) == len(want)
        for g, e in zip(got, want):
            if "run" in e:
                good &= g.get("run") == "\n".join(e["run"]).rstrip("\n") + "\n"
                good &= g.get("working-directory") == e.get("cwd")
            else:
                good &= g.get("uses") == "%s@%s" % (e["uses"], e["sha"])
                good &= g.get("with") == e.get("with")
            good &= g.get("name") == e.get("name")
            good &= g.get("if") == "steps.targets.outputs.filled == 'true'"
            good &= set(g) <= {"name", "if", "run", "working-directory", "uses", "with"}
        expect(good, "%s: the gate steps in %s parse back to exactly the config's values" % (name, path))
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
    done < "$TMP/yaml.out"
else
    nok "the YAML round-trip needs PyYAML, as make harness does (python3 -m pip install pyyaml)"
fi

# --- the gate job's shape: one job without shards, a matrix and an aggregator with them
if python3 -c 'import yaml' 2>/dev/null; then
    python3 - "$TMP" <<'PY' > "$TMP/shape.out" 2>&1
import sys, yaml
tmp = sys.argv[1]
def expect(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
def jobs(name):
    with open("%s/golden-%s/gate-shape.yml" % (tmp, name), encoding="utf-8") as f:
        return yaml.safe_load(f)["jobs"]

plain = jobs("node")
expect(list(plain) == ["setup", "gate", "flake", "last"], "no shards: the jobs are setup, gate, flake, last — one gate job, no gate-shard")
expect(plain["gate"]["name"] == "make all" and "strategy" not in plain["gate"] and "needs" not in plain["gate"],
       "no shards: the gate job is named make all and has no strategy or needs")
expect(plain["gate"]["steps"][-1] == {"if": "steps.targets.outputs.filled == 'true'", "run": "make all"},
       "no shards: its last step is make all under the readiness condition")
expect({j["runs-on"] for j in plain.values()} == {"ubuntu-latest"}, "no runs_on: every job runs on ubuntu-latest")

arm = jobs("runs-on")
expect({j["runs-on"] for j in arm.values()} == {"ubuntu-24.04-arm"} and list(arm) == list(plain), "runs_on alone: every job takes the label, the shape is unchanged")

two = jobs("shards-two")
expect(list(two) == ["setup", "gate-shard", "gate", "flake", "last"], "shards: the jobs are setup, gate-shard, gate, flake, last in that order")
expect({j["runs-on"] for j in two.values()} == {"ubuntu-24.04"}, "shards with runs_on: every job, the aggregator included, takes the label")
shard = two["gate-shard"]
expect(shard["strategy"] == {"fail-fast": False, "matrix": {"include": [
    {"shard": "web", "targets": "lint types"}, {"shard": "api", "targets": "coverage"}]}},
       "shards: fail-fast is off and the matrix include carries each shard's name and its literal targets, in order")
leg = shard["steps"][-1]
expect(leg == {"if": "steps.targets.outputs.filled == 'true'", "run": "make gate-shard",
               "env": {"SKELETON_GATE_TARGETS": "${{ matrix.targets }}"}},
       "shards: a leg ends with make gate-shard under the readiness condition, its targets handed over in env")
expect(not any("matrix" in str(s.get("run", "")) for s in shard["steps"]), "shards: no matrix value is interpolated into a run script")
expect(shard["steps"][1].get("id") == "targets" and shard["steps"][2]["name"] == "Set up Node",
       "shards: a leg opens like the single job does — checkout, the readiness step, then the toolchain")
agg = two["gate"]
expect(agg["name"] == "make all" and agg["needs"] == "gate-shard" and agg["if"] == "${{ always() }}",
       "shards: the aggregator keeps the name make all, needs gate-shard and runs always()")
(step,) = agg["steps"]
expect(step["env"] == {"SHARDS_RESULT": "${{ needs.gate-shard.result }}"} and "${{" not in step["run"],
       "shards: the aggregator reads the legs' result through env, never interpolated into run")
expect('!= success' in step["run"] and "exit 1" in step["run"], "shards: the aggregator fails unless the legs' result is success")

def toolchain(job):
    """The steps under the readiness condition, the gate's own last run aside."""
    return [st for st in job["steps"] if st.get("if") == "steps.targets.outputs.filled == 'true'"
            and st.get("run") not in ("make all", "make gate-shard")]
for name in ("node", "shards-two"):
    j = jobs(name)
    gate_job = j["gate-shard" if "gate-shard" in j else "gate"]
    expect(toolchain(j["flake"]) == toolchain(gate_job),
           "%s: toolchain-flake renders the gate's own toolchain steps, under the same readiness condition" % name)
expect("strategy" not in two["flake"] and "needs" not in two["flake"], "shards: the flake job is still one job, with no matrix")
expect(not any("permissions" in j for j in list(plain.values()) + list(two.values())),
       "no packages_token: no job carries its own permissions")
TOKEN_ENV = {"GITHUB_PACKAGES_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}
WIDENED = {"contents": "read", "packages": "read"}
for name, verdict in (("packages", "gate"), ("packages-shards", "gate-shard")):
    pk = jobs(name)
    expect([n for n, j in pk.items() if "permissions" in j] == [verdict] and pk[verdict]["permissions"] == WIDENED,
           "%s: only the %s job widens its permissions, to contents: read and packages: read" % (name, verdict))
    holders = [s for j in pk.values() for s in j["steps"] if "env" in s and "GITHUB_PACKAGES_TOKEN" in s["env"]]
    expect(len(holders) == 1 and holders[0]["env"] == TOKEN_ENV and holders[0]["name"] == "Install dependencies",
           "%s: the token reaches exactly the packages_token step, through that one env key" % name)
    expect("GITHUB_PACKAGES_TOKEN" not in holders[0]["run"].replace("$GITHUB_PACKAGES_TOKEN", "") and "${{" not in holders[0]["run"],
           "%s: the token is never interpolated into the run script" % name)
    flake_install = [st for st in pk["flake"]["steps"] if st.get("name") == "Install dependencies"]
    expect(len(flake_install) == 1 and "env" not in flake_install[0] and "permissions" not in pk["flake"],
           "%s: toolchain-flake renders the packages_token step without the token, and the job reads no packages" % name)
    expect('not_ready="private packages need a token this job never holds"' in pk["flake"]["steps"][0]["run"],
           "%s: flake-packages-skip makes the flake readiness skip, naming why" % name)
expect(all("private packages" not in st.get("run", "") for st in jobs("node")["flake"]["steps"]),
       "no packages_token: flake-packages-skip renders nothing")

# --- a shard's profile: installed on its own leg alone, between `base` and `gate` --------------
READY = "steps.targets.outputs.filled == 'true'"
SKIP_READY = READY + " && steps.skip.outputs.skip != 'true'"
def named(job):
    return [(st.get("name"), st.get("if")) for st in job["steps"] if "name" in st and st.get("id") != "targets"]
pr = jobs("shards-profiles")
expect(named(pr["gate-shard"]) == [
    ("Show the runner", READY),
    ("Set up Go", READY + " && (matrix.shard == 'api')"), ("Download Go modules", READY + " && (matrix.shard == 'api')"),
    ("Set up Node", READY + " && (matrix.shard == 'web')"), ("Install dependencies", READY + " && (matrix.shard == 'web')"),
    ("Install gate tools", READY)],
       "shard profiles: base, then each profile under its own shards' condition in the order shards first name it, then gate")
expect(pr["gate-shard"]["strategy"]["matrix"]["include"] == [
    {"shard": "api", "targets": "go-test"}, {"shard": "web", "targets": "lint types"}, {"shard": "docs", "targets": "docs-check"}],
       "shard profiles: the matrix carries each shard's name and targets alone, never its profile")
expect(named(pr["flake"]) == [("Show the runner", READY), ("Install gate tools", READY)],
       "shard profiles: the flake check installs base then gate, never a shard's profile")
expect(pr["gate-shard"]["steps"][-1] == leg, "shard profiles: a leg still ends with make gate-shard, its targets in env")
sw = jobs("shards-profiles-switches")
GO_IF = SKIP_READY + " && (matrix.shard == 'api' || matrix.shard == 'worker')"
expect(named(sw["gate-shard"]) == [("Does this pull request change only gate.skip_paths?", None), ("Show the runner", SKIP_READY),
                                   ("Set up Go", GO_IF), ("Download private Go modules", GO_IF)],
       "a profile two shards share: one copy of its steps, under the readiness, skip_paths and both shards' condition")
(holder,) = [st for st in sw["gate-shard"]["steps"] if "GITHUB_PACKAGES_TOKEN" in st.get("env", {})]
expect(holder["env"] == TOKEN_ENV and holder["name"] == "Download private Go modules" and sw["gate-shard"]["permissions"] == WIDENED,
       "packages_token in a shard's profile: that step holds the token and the legs read packages")
expect(sw["gate-shard"].get("if") == "github.event_name != 'pull_request' || github.event.pull_request.draft != true",
       "shard profiles beside skip_draft_gate: the legs keep the job-level draft if")

# --- gate: cancel_superseded_pr_runs and skip_draft_gate, each alone and together ---------
import subprocess
def doc(name):
    with open("%s/golden-%s/gate-shape.yml" % (tmp, name), encoding="utf-8") as f:
        return yaml.safe_load(f)
def on(d):
    return d.get("on", d.get(True))
DRAFT_IF = "github.event_name != 'pull_request' || github.event.pull_request.draft != true"
TYPES = {"types": ["opened", "synchronize", "reopened", "ready_for_review"]}
CONCURRENCY = {"group": "${{ github.event_name == 'pull_request' && format('gate-pr-{0}', github.event.pull_request.number) || format('run-{0}', github.run_id) }}",
               "cancel-in-progress": "${{ github.event_name == 'pull_request' }}"}
SPLIT_CONCURRENCY = dict(CONCURRENCY, group="${{ github.event_name == 'pull_request' && format('gate-pr-{0}{1}', github.event.pull_request.number, github.event.pull_request.draft && '-draft' || github.event.action == 'ready_for_review' && '-ready' || '') || format('run-{0}', github.run_id) }}")
VERDICT = {"node": "gate", "shards-two": "gate-shard"}
for name in ("node", "shards-two"):
    d = doc(name)
    expect(on(d) == {"pull_request": None} and "concurrency" not in d and not any("if" in j and n != "gate" for n, j in d["jobs"].items())
           and "if" not in d["jobs"][VERDICT[name]],
           "%s, no gate block: pull_request takes no types, no concurrency, and the verdict job no if" % name)
def header(name):
    with open("%s/golden-%s/gate-shape.yml" % (tmp, name), encoding="utf-8") as f:
        return f.read().split("\nname:", 1)[0]
OFF_NOTE = "The harness, action pins and flake check jobs\n# run on a draft as on anything else."
for name in ("node", "shards-two", "gate-cancel-node", "gate-cancel-shards-two"):
    expect(OFF_NOTE in header(name) and "skips on a draft too" not in header(name),
           "%s, no skip_draft_gate: the header says the harness runs on a draft" % name)
DRAFT_NOTE = "so the harness,\n# action pins and flake check jobs skip on a draft too"
for name in ("gate-draft-node", "gate-draft-shards-two", "gate-switches", "gate-switches-shards"):
    expect(OFF_NOTE not in header(name) and DRAFT_NOTE in header(name),
           "%s, skip_draft_gate: the header says the harness, action pins and flake check jobs skip on a draft too" % name)
for name in ("node", "shards-two"):
    for shape, d, cancel, draft in (("cancel alone", doc("gate-cancel-" + name), True, False),
                                    ("draft alone", doc("gate-draft-" + name), False, True),
                                    ("both", doc("gate-switches" if name == "node" else "gate-switches-shards"), True, True)):
        jobs_ = d["jobs"]
        verdict = VERDICT[name]
        expect(d.get("concurrency") == ((SPLIT_CONCURRENCY if draft else CONCURRENCY) if cancel else None) and not any("concurrency" in j for j in jobs_.values()),
               "%s, %s: the workflow-level concurrency is %s, and no job has one" % (name, shape, ("the superseded-run shape split by draft state" if draft else "exactly the superseded-run shape") if cancel else "absent"))
        expect(on(d) == {"pull_request": TYPES if draft else None},
               "%s, %s: pull_request %s" % (name, shape, "lists opened, synchronize, reopened and ready_for_review" if draft else "takes no types"))
        expect(jobs_[verdict].get("if") == (DRAFT_IF if draft else None),
               "%s, %s: the %s job %s" % (name, shape, verdict, "skips on a draft pull request" if draft else "carries no if"))
        expect(jobs_["setup"].get("if") == jobs_[verdict].get("if"),
               "%s, %s: the harness stand-in carries exactly the %s job's if, so the two skip together" % (name, shape, verdict))
        expect(all("if" not in jobs_[j] for j in ("flake", "last")),
               "%s, %s: no other job carries a job-level if" % (name, shape))
        if verdict == "gate-shard":
            agg = jobs_["gate"]
            expect(agg.get("if") == "${{ always() }}" and agg.get("needs") == "gate-shard",
                   "%s, %s: the aggregator still needs gate-shard under always()" % (name, shape))

def aggregator(d):
    (st,) = d["jobs"]["gate"]["steps"]
    return st
AGG_ENV_DRAFT = {"SHARDS_RESULT": "${{ needs.gate-shard.result }}",
                 "DRAFT_PULL_REQUEST": "${{ github.event_name == 'pull_request' && github.event.pull_request.draft == true }}"}
def verdict(st, result, draft):
    env = {"PATH": "/usr/bin:/bin", "SHARDS_RESULT": result}
    if draft is not None:
        env["DRAFT_PULL_REQUEST"] = draft
    return subprocess.run(["bash", "-c", st["run"]], env=env, capture_output=True).returncode
draft_agg = aggregator(doc("gate-switches-shards"))
expect(draft_agg["env"] == AGG_ENV_DRAFT and "${{" not in draft_agg["run"],
       "skip_draft_gate, sharded: the aggregator reads the legs' result and whether the pull request is a draft through env alone")
expect(aggregator(doc("gate-draft-shards-two"))["env"] == AGG_ENV_DRAFT, "skip_draft_gate alone, sharded: the same aggregator")
for result, draft, want, why in (("skipped", "true", 0, "legs skipped on a draft pull request pass"),
                                 ("success", "false", 0, "legs that succeeded pass"),
                                 ("success", "true", 0, "legs that succeeded on a draft pass"),
                                 ("skipped", "false", 1, "legs skipped on a pull request that is no draft fail"),
                                 ("failure", "true", 1, "a failed leg on a draft fails"),
                                 ("failure", "false", 1, "a failed leg fails"),
                                 ("cancelled", "true", 1, "a cancelled leg on a draft fails"),
                                 ("skipped", "", 1, "legs skipped with the draft flag empty fail"),
                                 ("skipped", "TRUE", 1, "legs skipped with the draft flag in another case fail")):
    got = verdict(draft_agg, result, draft)
    expect((got == 0) == (want == 0), "skip_draft_gate aggregator: %s (result %s, draft %r: exit %d)" % (why, result, draft, got))
for name in ("shards-two", "gate-cancel-shards-two"):
    plain_agg = aggregator(doc(name))
    expect(plain_agg["env"] == {"SHARDS_RESULT": "${{ needs.gate-shard.result }}"} and verdict(plain_agg, "skipped", "true") != 0
           and verdict(plain_agg, "success", None) == 0,
           "%s, no skip_draft_gate: the aggregator fails on skipped legs, draft or not" % name)

# --- gate: skip_paths, one decision step and one condition on the job that runs make all --
import json
READY = "steps.targets.outputs.filled == 'true'"
SKIP_READY = READY + " && steps.skip.outputs.skip != 'true'"
for name, verdict, globs in (("gate-skip-paths", "gate", "docs/** README.md CHANGELOG.md site/content/**/*.md"),
                             ("gate-skip-paths-shards", "gate-shard", "docs/** README.md"),
                             ("gate-skip-draft-node", "gate", "docs/**"), ("gate-skip-draft-shards-two", "gate-shard", "docs/**")):
    j = jobs(name)
    st = j[verdict]["steps"]
    expect(st[0].get("with") == {"persist-credentials": False, "fetch-depth": 2},
           "%s: the %s checkout fetches depth 2, the merge commit and both its parents" % (name, verdict))
    expect(st[1].get("id") == "skip" and set(st[1]) == {"id", "name", "env", "run"}
           and st[1]["env"] == {"SKELETON_EVENT_NAME": "${{ github.event_name }}", "SKELETON_BASE_REF": "${{ github.base_ref }}",
                                "SKELETON_DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}", "SKELETON_SKIP_PATHS": globs}
           and "${{" not in st[1]["run"],
           "%s: the decision step follows the checkout, reads the event, the base, the default branch and the globs through env alone, and carries no if" % name)
    expect(st[2].get("id") == "targets" and len(st) > 3 and all(s.get("if") == SKIP_READY for s in st[3:]),
           "%s: every toolchain step and the final run carry the readiness and skip_paths condition" % name)
    expect(all(s.get("if") == READY for s in j["flake"]["steps"] if "if" in s)
           and not any("steps.skip" in json.dumps(job) for n, job in j.items() if n != verdict),
           "%s: no other job reads the decision; the flake check keeps the plain readiness condition" % name)
    expect(j[verdict].get("if") == (DRAFT_IF if "draft" in name or name.endswith("shards") else None),
           "%s: skip_paths adds no job-level if; skip_draft_gate's stays its own" % name)
expect(aggregator(doc("gate-skip-paths-shards"))["env"] == AGG_ENV_DRAFT,
       "gate-skip-paths-shards: the aggregator is skip_draft_gate's, unchanged by skip_paths")
for name, verdict in (("node", "gate"), ("shards-two", "gate-shard"), ("gate-switches", "gate"), ("gate-switches-shards", "gate-shard")):
    st = jobs(name)[verdict]["steps"]
    expect(st[0].get("with") == {"persist-credentials": False} and st[1].get("id") == "targets"
           and all(s.get("if") == READY for s in st[2:]),
           "%s, no skip_paths: a shallow checkout, no decision step, the plain readiness condition" % name)

# --- gate: cache, restored after the readiness step on every run, saved after make all on a push alone --
CACHE_PIN = "5a3ec84eff668545956fd18022155c47e93e2684"
GO_PATHS = "~/go/pkg/mod\n~/.cache/go-build\n"
def cache_pair(name, prefix, paths, cond):
    # The save takes the key its restore computed: make all may create or rewrite a hashed file.
    restore = {"id": "restore-" + name, "name": "Restore the %s cache" % name, "if": cond, "uses": "actions/cache/restore@" + CACHE_PIN,
               "with": {"key": prefix + "-${{ github.run_id }}", "path": paths, "restore-keys": prefix + "-"}}
    save = {"name": "Save the %s cache" % name, "if": cond + " && github.event_name == 'push'",
            "uses": "actions/cache/save@" + CACHE_PIN,
            "with": {"key": "${{ steps.restore-%s.outputs.cache-primary-key }}" % name, "path": paths}}
    return restore, save
GO_OS = "go-${{ runner.os }}-"
NPM = ("npm", "npm-${{ runner.os }}-${{ hashFiles('web/package-lock.json') }}", "~/.npm\n")
for name, verdict, cond, wanted in (
        ("gate-cache", "gate", READY, [("go", GO_OS + "${{ hashFiles('**/go.sum') }}", GO_PATHS)]),
        ("gate-cache-shards", "gate-shard", READY, [("go", GO_OS + "${{ matrix.shard }}-${{ hashFiles('**/go.sum') }}", GO_PATHS), NPM]),
        ("gate-cache-skip-paths", "gate", SKIP_READY, [("go", GO_OS + "${{ hashFiles('**/go.sum') }}", GO_PATHS)]),
        ("gate-cache-shards-profiles", "gate-shard", SKIP_READY, [("go", GO_OS + "${{ matrix.shard }}-${{ hashFiles('api/go.sum') }}", GO_PATHS), NPM])):
    j = jobs(name)
    st = j[verdict]["steps"]
    pairs = [cache_pair(n, p, paths, cond) for n, p, paths in wanted]
    targets = next(i for i, s in enumerate(st) if s.get("id") == "targets")
    final = next(i for i, s in enumerate(st) if s.get("run") in ("make all", "make gate-shard"))
    n = len(pairs)
    expect(st[targets + 1:targets + 1 + n] == [r for r, _ in pairs],
           "%s: one restore per entry right after the readiness step, before the toolchain, under the job's condition" % name)
    expect(st[final + 1:] == [s for _, s in pairs],
           "%s: one save per entry right after the final run, the job's last steps, on a push alone" % name)
    expect(all("fail-on-cache-miss" not in r["with"] for r, _ in pairs),
           "%s: no restore fails the job on a miss" % name)
    saves = st[final + 1:]
    expect(saves and all("hashFiles" not in s["with"]["key"] and "steps.restore-" in s["with"]["key"] for s in saves),
           "%s: no save re-derives its key after make all; each takes its restore's cache-primary-key" % name)
    got_restores = st[targets + 1:targets + 1 + n]
    expect(got_restores and any("hashFiles" in r.get("with", {}).get("key", "") for r in got_restores) and
           all(r.get("with", {}).get("key", "").endswith("-${{ github.run_id }}") for r in got_restores),
           "%s: the restore still computes the key, the run id included (must remain allowed)" % name)
    others = [s for jn, job in j.items() for s in job["steps"] if jn != verdict and "actions/cache" in str(s.get("uses", "")).lower()]
    expect(not others, "%s: no job but the %s job holds a cache step, the flake check included" % (name, verdict))
    raw = open("%s/golden-%s/gate-shape.yml" % (tmp, name), encoding="utf-8").read()
    expect(raw.count("uses: actions/cache/restore@%s # v4.2.3\n" % CACHE_PIN) == n
           and raw.count("uses: actions/cache/save@%s # v4.2.3\n" % CACHE_PIN) == n,
           "%s: every cache step is pinned by SHA with its tag comment" % name)
for name in ("node", "shards-two", "gate-skip-paths", "shards-profiles"):
    j = jobs(name)
    expect(not any("actions/cache" in str(s.get("uses", "")).lower() for job in j.values() for s in job["steps"]),
           "%s, no gate.cache: no cache step anywhere" % name)
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; "FAIL "*) nok "${line#FAIL }" ;; esac
    done < "$TMP/shape.out"
else
    nok "the gate shape check needs PyYAML, as make harness does (python3 -m pip install pyyaml)"
fi

# --- the proof switches: each shape only under its switch, read off the goldens with a YAML parser ----------
if python3 -c 'import yaml' 2>/dev/null; then
    python3 - "$TMP" <<'PY' > "$TMP/proof.out" 2>&1
import json, subprocess, sys, yaml
tmp = sys.argv[1]
def expect(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
def doc(name):
    with open("%s/golden-%s/gate-proof.yml" % (tmp, name), encoding="utf-8") as f:
        return yaml.safe_load(f)
def on(d):
    return d.get("on", d.get(True))
DRAFT_IF = "github.event_name != 'pull_request' || github.event.pull_request.draft != true"
FLAKE_IF = "github.event_name == 'pull_request'"
OFF_IF = "${{ false }}"
def decided(output, draft):
    return "${{ always()%s && needs.decide.outputs.%s != 'true' }}" % (" && (%s)" % DRAFT_IF if draft else "", output)
def head(job, output, draft, decide):
    """(needs, if) a heavy job must carry."""
    if decide:
        return "decide", decided(output, draft)
    return None, DRAFT_IF if draft else None
# name -> the switches it sets (draft, tested, checked, attested, route, flake off, make all off, sharded)
CASES = {
    "gate-proofs-off": "", "gate-noop-jobs": "make-all-off flake-off", "gate-draft-all": "draft",
    "gate-tested-tree": "tested", "gate-tested-tree-shards": "tested sharded", "gate-tested-noop": "tested make-all-off", "gate-verdict-app": "checked",
    "gate-verdict-attest": "draft attested", "gate-route": "route",
    "gate-proofs-all": "draft tested checked attested route flake-off",
    "gate-proofs-all-shards": "draft tested checked attested route sharded",
    "gate-proofs-noop": "draft tested checked attested make-all-off",
    "gate-route-tested": "tested route", "gate-route-tested-shards": "tested route sharded", "gate-route-tested-noop": "tested route make-all-off",
}
for name, words in CASES.items():
    s = set(words.split())
    d, draft, tested, sharded = doc(name), "draft" in s, "tested" in s, "sharded" in s
    verdict = "checked" in s or "attested" in s
    decide = tested or verdict
    jobs = d["jobs"]
    want = {"harness", "gate", "action-pins"} | ({"gate-shard"} if sharded else set()) | (set() if "flake-off" in s else {"flake-check"}) \
        | ({"decide"} if decide else set()) | ({"tested-tree"} if tested else set())
    expect(set(jobs) == want, "%s: the jobs are exactly %s" % (name, ", ".join(sorted(want))))
    expect(list(jobs)[0] == ("decide" if decide else "harness") and (not tested or list(jobs)[-1] == "tested-tree"),
           "%s: the gate decision comes first and the recorder last, each only when rendered" % name)
    expect(on(d).get("schedule") == ([{"cron": "23 4 * * *"}] if tested else None),
           "%s: the nightly schedule %s" % (name, "is there" if tested else "is absent"))
    h = jobs["harness"]
    expect((h.get("needs"), h.get("if")) == head(h, "skip_harness", draft, decide)
           and h.get("outputs") == (dict({"tree": "${{ steps.tree.outputs.tree }}", "full": "${{ steps.full.outputs.full }}"},
                                         **({"scope": "${{ steps.route.outputs.scope }}"} if "route" in s and "make-all-off" not in s else {})) if tested else None),
           "%s: the harness job's needs, if and outputs are its switches' alone" % name)
    leg = jobs["gate-shard" if sharded else "gate"]
    marks = tested and "make-all-off" not in s  # an off make all job never runs, so it marks nothing
    want_leg = (None, OFF_IF) if "make-all-off" in s else head(leg, "skip_make_all", draft, decide)
    expect((leg.get("needs"), leg.get("if")) == want_leg
           and leg.get("outputs") == ({"ran": "${{ steps.ran.outputs.ran }}"} if marks else None),
           "%s: the make all job's needs, if and outputs are its switches' alone (an off job: if: ${{ false }}, nothing else)" % name)
    ran = [st for st in leg["steps"] if st.get("id") == "ran"]
    expect(len(ran) == (1 if marks else 0) and (not ran or leg["steps"][leg["steps"].index(ran[0]) - 1].get("run") in ("make all", "make gate-shard")),
           "%s: the make all job %s" % (name, "marks that make all ran, right after it" if marks else "marks nothing"))
    p = jobs["action-pins"]
    expect((p.get("needs"), p.get("if")) == head(p, "skip_pins", draft, tested),
           "%s: the action pins job takes the draft if, and the decision only with skip_tested_tree" % name)
    if "flake-check" in jobs:
        expect(jobs["flake-check"]["if"] == FLAKE_IF + (" && github.event.pull_request.draft != true" if draft else ""),
               "%s: the flake check runs on pull requests%s" % (name, ", never a draft" if draft else ""))
    ids = [st.get("id") for st in h["steps"]]
    expect(("tree" in ids) == tested and ("full" in ids) == tested and ("route" in ids) == ("route" in s)
           and any(st.get("run") == "make harness-docs" for st in h["steps"]) == ("route" in s),
           "%s: the harness job's tree, full, route and doc steps are its switches' alone" % name)
    text = json.dumps(d)
    expect("!cancelled()" not in text and all(j.get("if", "").startswith("${{ always() && ") for n, j in jobs.items()
                                                 if j.get("needs") == "decide"),
           "%s: every job needing the decision opens its if with always(), never !cancelled()" % name)
    if decide:
        dj = jobs["decide"]
        perms = {"contents": "read"}
        perms.update({"actions": "read", "pull-requests": "read"} if tested else {})
        perms.update({"checks": "read"} if "checked" in s else {})
        perms.update({"statuses": "read"} if "attested" in s else {})
        expect(dj["permissions"] == perms and dj["name"] == "gate decision",
               "%s: the gate decision reads exactly what its switches need, and writes nothing" % name)
        both = verdict and tested
        want_if = (DRAFT_IF if draft else None) if both else (
            ("github.event_name == 'pull_request'" + (" && github.event.pull_request.draft != true" if draft else "")) if verdict
            else "github.event_name != 'pull_request'")
        expect(dj.get("if") == want_if, "%s: the gate decision runs on the events its halves read (%s)" % (name, want_if))
        runs = [st.get("run") for st in dj["steps"] if "run" in st]
        expect(runs == (["bash .github/scripts/gate-verdict"] if verdict else []) + (["bash .github/scripts/tested-tree"] if tested else []),
               "%s: the gate decision runs its scripts and nothing else" % name)
        if verdict:
            (co,) = [st for st in dj["steps"] if st.get("if") == "github.event_name == 'pull_request'" and "uses" in st]
            env = next(st for st in dj["steps"] if st.get("id") == "verdict")["env"]
            expect(co["with"]["ref"] == "${{ github.event.pull_request.base.sha }}"
                   and env["VERDICT_BASE_SHA"] == "${{ github.event.pull_request.base.sha }}",
                   "%s: the verdict reads its script at the event's base commit, and is told that commit" % name)
            expect(("VERDICT_APP_ID" in env) == ("checked" in s) and ("VERDICT_ATTEST" in env) == ("attested" in s),
                   "%s: the verdict's sources are its switches' alone" % name)
        if tested:
            rec = jobs["tested-tree"]
            off = "make-all-off" in s
            base_needs = ["harness", "action-pins"] if off else ["harness", "gate-shard", "gate", "action-pins"] if sharded else ["harness", "gate", "action-pins"]
            expect(rec["needs"] == base_needs + (["decide"] if verdict else [])
                   and rec["continue-on-error"] is True and "needs.harness.outputs.full == 'true'" in rec["if"],
                   "%s: the recorder needs the jobs it reads, never fails the run, and records a harness run in full%s" % (name, " or one a proof gated" if verdict else ""))
            proof_term = "needs.decide.result == 'success' && needs.decide.outputs.gated == 'true' && needs.decide.outputs.source == 'app' && needs.harness.result == 'skipped'"
            env = rec["steps"][0]["env"]
            routed = "route" in s and not off  # a -route record needs make all to have run: an off job leaves none
            want_source = "needs.harness.outputs.full == 'true' && 'ci' || " + (
                "needs.decide.outputs.source == 'app' && 'app' || 'route'" if routed else "needs.decide.outputs.source")
            expect((proof_term in rec["if"]) == verdict
                   and (not verdict or (env["SOURCE"] == "${{ %s }}" % want_source
                                        and env["PROOF_TREE"] == "${{ needs.decide.outputs.tree }}" and "TREE" not in env
                                        and all(out in dj["outputs"] for out in ("gated", "source", "tree")))),
                   "%s: the recorder records a gated pull request only with a proof switch, its source and tree read from the decision" % name)
            cut = "needs.harness.outputs.scope == 'none' || needs.harness.outputs.scope == 'docs'"
            expect((cut in rec["if"]) == routed and rec["if"].count("needs.harness.outputs.scope") == (2 if routed else 0)
                   and "scope !=" not in rec["if"] and "contains(" not in rec["if"] and "needs.harness.outputs.full == 'true'" in rec["if"]
                   and ("route) TREE=$CI_TREE; SUFFIX=-route;" in rec["steps"][0]["run"] or "route) SUFFIX=-route;" in rec["steps"][0]["run"]) == routed
                   and ("[[ $RAN == 1 ]]" in rec["steps"][0]["run"]) == routed
                   and ("-route" in rec["steps"][0]["run"]) == routed
                   and ("SOURCE" in env) == (verdict or routed),
                   "%s: the recorder records a cut harness (scope exactly none or docs) as -route only with route_harness and a make all job, and never without make all having run" % name)
            if routed:
                ran_term = "needs.%s.outputs.ran == 'true'" % ("gate-shard" if sharded else "gate")
                expect(rec["if"].count(ran_term) == 1
                       and (ran_term in rec["if"].split("gated == 'false'")[1].split(") || (")[0] if verdict else "(" + cut + ") && " + ran_term in rec["if"]),
                       "%s: a -route record also needs make all to have really run (its ran output), so a docs-only or unfilled run is skipped, never a red job" % name)
                gate_term = "needs.gate.result == 'success'"
                expect(rec["if"].count(gate_term) == (2 if verdict else 1)
                       and (not verdict or ("needs.decide.outputs.gated == 'false'" in rec["if"] and "needs.harness.result == 'success' && (" + cut + ")" in rec["if"])),
                       "%s: a -route record also waits for make all's result, and beside a decision only when it said exactly gated=false" % name)
            expect("attest" not in "\n".join(str(v) for v in (rec["if"], rec["steps"][0]["run"])),
                   "%s: the recorder never records a local attestation (only ci and app are recordable sources)" % name)
            expect(verdict or ("decide" not in rec["if"] and "gated" not in dj["outputs"] and ("SOURCE" in env) == routed),
                   "%s: without a proof switch the recorder is the one that records a harness run in full alone" % name)
            expect(("needs.gate.result" in rec["if"]) == (not off) and rec["steps"][0]["env"]["RAN"] == ("0" if off else rec["steps"][0]["env"]["RAN"])
                   and (off or "needs.gate.result == 'success'" in rec["if"]),
                   "%s: the recorder waits for make all's result, except with the make all job off, where it records -a0" % name)
saves = [st for st in doc("gate-tested-tree")["jobs"]["gate"]["steps"] if str(st.get("uses", "")).startswith("actions/cache/save@")]
expect(len(saves) == 1 and saves[0]["if"].endswith(" && github.event_name != 'pull_request'"),
       "skip_tested_tree with gate.cache: the nightly saves the cache too, a pull request still never")

def aggregator(name):
    (st,) = doc(name)["jobs"]["gate"]["steps"]
    return st
def verdict_of(st, result, draft, decided_skip):
    env = {"PATH": "/usr/bin:/bin", "SHARDS_RESULT": result}
    for key, value in (("DRAFT_PULL_REQUEST", draft), ("DECIDED_SKIP", decided_skip)):
        if value is not None:
            env[key] = value
    return subprocess.run(["bash", "-c", st["run"]], env=env, capture_output=True).returncode
for name, draft_on in (("gate-proofs-all-shards", True), ("gate-tested-tree-shards", False)):
    st = aggregator(name)
    expect(doc(name)["jobs"]["gate"]["needs"] == ["gate-shard", "decide"]
           and st["env"].get("DECIDED_SKIP") == "${{ needs.decide.outputs.skip_make_all == 'true' }}" and "${{" not in st["run"],
           "%s: the aggregator needs the decision and reads its skip through env alone" % name)
    for result in ("success", "skipped", "failure", "cancelled"):
        for draft in (("true", "false", None) if draft_on else (None,)):
            for decided_skip in ("true", "false", "", "TRUE", None):
                passes = result == "success" or (result == "skipped" and (draft == "true" or decided_skip == "true"))
                got = verdict_of(st, result, draft, decided_skip)
                expect((got == 0) == passes, "%s aggregator: legs %s, draft %r, decided skip %r %s (exit %d)"
                       % (name, result, draft, decided_skip, "passes" if passes else "fails", got))
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; "FAIL "*) nok "${line#FAIL }" ;; *) nok "proof shapes: $line" ;; esac
    done < "$TMP/proof.out"
else
    nok "the proof shape check needs PyYAML, as make harness does (python3 -m pip install pyyaml)"
fi

# --- release_tags shapes: the trigger, the verdict job and the saves, read off the three goldens -------------------
if python3 -c 'import yaml' 2>/dev/null; then
    python3 - "$TMP" "$ROOT" <<'PY' > "$TMP/release-tags.out" 2>&1
import os, re, sys, yaml
tmp = sys.argv[1]
def expect(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
def read(name):
    with open("%s/golden-%s/gate-proof.yml" % (tmp, name), encoding="utf-8") as f:
        return f.read()
def doc(name):
    return yaml.safe_load(read(name))
def on(d):
    return d.get("on", d.get(True))
STAGING = "staging-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[1-9]*"
PREPROD = "v[0-9]+.[0-9]+.[0-9]+-rc[1-9]*"
PRODUCTION = "v[0-9]+.[0-9]+.[0-9]+"
CHECKOUT = "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1"
def verdict(runs_on, gate):
    return {"name": "tag verdict", "needs": ["harness", gate, "action-pins"],
            "if": "${{ always() && github.ref_type == 'tag' }}", "runs-on": runs_on, "timeout-minutes": 10,
            "steps": [{"uses": CHECKOUT, "with": {"fetch-depth": 0, "persist-credentials": False}},
                      {"run": "bash .github/scripts/ci-tag verdict",
                       "env": {"TAG_HARNESS": "${{ needs.harness.result }}", "TAG_MAKE_ALL": "${{ needs.%s.result }}" % gate,
                               "TAG_PINS": "${{ needs.action-pins.result }}"}}]}
CASES = (("release-tags", "ubuntu-latest", {"branches": ["main"], "tags": [STAGING, PREPROD, PRODUCTION]}),
         ("release-tags-shards", "ubuntu-24.04", {"branches": ["main"], "tags": [PREPROD, PRODUCTION]}),
         ("release-tags-push-off", "ubuntu-latest", {"tags": [STAGING]}))
for name, runner, push in CASES:
    d, text = doc(name), read(name)
    expect(on(d)["push"] == push, "%s: on.push is %r" % (name, push))
    expect("schedule" not in on(d), "%s: no schedule trigger" % name)
    last = list(d["jobs"])[-1]
    expect(last == "tag-verdict", "%s: tag-verdict is the last job" % name)
    expect(d["jobs"].get("tag-verdict") == verdict(runner, "gate"), "%s: the tag-verdict job equals the spec" % name)
    expect(d["jobs"]["tag-verdict"]["runs-on"] == d["jobs"]["harness"]["runs-on"], "%s: tag-verdict runs on the harness label" % name)
    expect("permissions" not in d["jobs"]["tag-verdict"] and not any("secrets." in str(s) or "github.token" in str(s) for s in d["jobs"]["tag-verdict"]["steps"]),
           "%s: tag-verdict holds no permissions, secret or token" % name)
    expect("tag verdict" in text and "# release_tags (.skeleton/project.json, docs/release-tags.md)" in text, "%s: the comments are rendered" % name)
def steps_of(d):
    return [s for job in d["jobs"].values() for s in job.get("steps", []) if isinstance(s, dict)]
shards = doc("release-tags-shards")
expect(shards["jobs"]["gate"]["name"] == "make all" and "gate-shard" in shards["jobs"], "release-tags-shards: gate is the aggregator")
for name in ("release-tags", "release-tags-shards"):
    d = doc(name)
    saves = [s for s in steps_of(d) if str(s.get("uses", "")).startswith("actions/cache/save@")]
    restores = [s for s in steps_of(d) if str(s.get("uses", "")).startswith("actions/cache/restore@")]
    expect(len(saves) == 1 and saves[0]["if"].endswith("github.event_name == 'push' && github.ref_type == 'branch'"),
           "%s: the save ends with the push term and the branch term" % name)
    expect(len(restores) == 1 and "ref_type" not in restores[0]["if"], "%s: the restore has no branch term" % name)
    expect("# With release_tags a tag's run never saves: an entry saved there would sit in that tag's own scope." in read(name),
           "%s: the save comment is rendered" % name)
    expect("only a push to main saves one" in read(name), "%s: the restore keeps its sentence (the push is kept)" % name)
off = doc("release-tags-push-off")
off_text = read("release-tags-push-off")
expect(len([s for s in steps_of(off) if str(s.get("uses", "")).startswith("actions/cache/restore@")]) == 1
       and not [s for s in steps_of(off) if str(s.get("uses", "")).startswith("actions/cache/save@")],
       "release-tags-push-off: one restore and no save")
expect("this workflow saves none" in off_text and "only a push to main saves one" not in off_text,
       "release-tags-push-off: the restore comment says this workflow saves none")
expect("# release_tags.skip_default_branch_push: no run on a push of main." in off_text, "release-tags-push-off: the skip comment is rendered")
# The tag step of R4: an unfilled gate fails a tag's run in each leg, right after the readiness step.
TAG_READY_IF = "github.ref_type == 'tag' && steps.targets.outputs.filled != 'true'"
TAG_READY_NAME = "A release tag runs the whole gate"
TAG_READY_RUN = ('echo "::error::release_tags: a tag\'s run is a release verdict, and make gate-ready says the gate is not filled in"\n'
                 "exit 1\n")
for name, leg in (("release-tags", "gate"), ("release-tags-shards", "gate-shard"), ("release-tags-push-off", "gate")):
    d = doc(name)
    steps = d["jobs"][leg]["steps"]
    at = [i for i, s in enumerate(steps) if s.get("id") == "targets"]
    expect(len(at) == 1 and steps[at[0] + 1] == {"if": TAG_READY_IF, "name": TAG_READY_NAME, "run": TAG_READY_RUN},
           "%s: the step after targets is the tag readiness step" % name)
    step = steps[at[0] + 1] if at else {}
    expect("env" not in step and "shell" not in step and "${{" not in step.get("run", ""), "%s: the tag step has no env, shell or expression in run" % name)
    expect("# so an unfilled gate fails this job (each gate-shard leg) here instead of skipping make all." in read(name),
           "%s: the tag step's comment is rendered" % name)
    if name != "release-tags-push-off":
        expect(str(steps[at[0] + 2].get("uses", "")).startswith("actions/cache/restore@"), "%s: the cache restore follows the tag step" % name)
import subprocess
ran = subprocess.run(["bash", "-c", TAG_READY_RUN], capture_output=True, text=True)
expect(ran.returncode == 1 and ran.stdout.startswith("::error::release_tags:"), "the tag step's run exits 1 and prints an ::error::release_tags: line")
# The readiness step is the real template's (the proof fixture's is a one-line stub).
with open(sys.argv[2] + "/.skeleton/templates/.github/workflows/gate.yml", encoding="utf-8") as f:
    template = yaml.safe_load(f)
targets_run = [s for j in template["jobs"].values() for s in j.get("steps", []) if s.get("id") == "targets"][0]["run"]
bindir = tmp + "/fake-make"
os.makedirs(bindir, exist_ok=True)
with open(bindir + "/make", "w") as f:
    f.write("#!/bin/sh\necho not ready >&2\nexit 1\n")
os.chmod(bindir + "/make", 0o755)
outfile = tmp + "/targets.out"
open(outfile, "w").close()
unfilled = subprocess.run(["bash", "-c", targets_run], capture_output=True, text=True,
                          env=dict(os.environ, PATH=bindir + ":" + os.environ["PATH"], GITHUB_OUTPUT=outfile, GITHUB_STEP_SUMMARY=tmp + "/summary.out"))
expect(unfilled.returncode == 0 and open(outfile).read() == "filled=false\n",
       "the targets script with a failing make gate-ready still exits 0 and writes filled=false (must remain allowed)")
for name in ("gate-proofs-off", "gate-proofs-all", "gate-proofs-all-shards", "gate-proofs-noop"):
    expect("github.ref_type" not in "".join(str(s.get("if", "")) for s in steps_of(doc(name))), "%s: no step names github.ref_type (must remain allowed)" % name)
expect("# On a release tag an unfilled gate fails every leg (release_tags), so this job fails with them." in read("release-tags-shards"),
       "release-tags-shards: the aggregator comment is rendered")
expect("On a release tag an unfilled gate" not in read("gate-proofs-all-shards"), "gate-proofs-all-shards: no aggregator comment about tags (must remain allowed)")
agg = [s for s in shards["jobs"]["gate"]["steps"]][0]["run"]
def aggregate(result, draft, decided):
    env = dict(os.environ, SHARDS_RESULT=result, DRAFT_PULL_REQUEST=draft, DECIDED_SKIP=decided)
    return subprocess.run(["bash", "-c", agg], env=env, capture_output=True, text=True).returncode
expect(aggregate("failure", "false", "false") == 1, "the aggregator refuses a failed leg on a tag")
expect(aggregate("skipped", "false", "false") == 1, "the aggregator refuses skipped legs when neither exit applies")
expect(aggregate("success", "false", "false") == 0, "the aggregator passes success (must remain allowed)")
expect(aggregate("skipped", "true", "false") == 0, "the aggregator passes skipped legs on a draft pull request (must remain allowed)")
# The tags-only mode (release_tags.skip_pull_requests): on.push.tags alone, and nothing that reads a pull request.
for name, runner, tags, gate in (("release-tags-tags-only", "ubuntu-latest", [STAGING], "gate"),
                                 ("release-tags-tags-only-shards", "ubuntu-24.04", [PREPROD, PRODUCTION], "gate-shard")):
    d, text = doc(name), read(name)
    expect(on(d) == {"push": {"tags": tags}}, "%s: on is the tag push alone, no pull_request key, no branches" % name)
    expect("pull_request:" not in text.replace("# release_tags.skip_pull_requests", "").split("\njobs:")[0].split("\non:")[1],
           "%s: no pull_request key under on" % name)
    expect(list(d["jobs"]) == ["harness", gate] + (["gate"] if gate == "gate-shard" else []) + ["action-pins", "tag-verdict"],
           "%s: the jobs are harness, the gate, action-pins and tag-verdict, no flake-check" % name)
    expect("concurrency" not in d and "decide" not in d["jobs"] and "tested-tree" not in d["jobs"], "%s: no concurrency, decide or tested-tree" % name)
    expect(all("fetch-depth" not in (s.get("with") or {}) for j in ("harness", gate) for s in d["jobs"][j]["steps"] if str(s.get("uses", "")).startswith("actions/checkout@")),
           "%s: no fetch-depth on the harness or gate checkout" % name)
    expect("# release_tags.skip_pull_requests (.skeleton/project.json, docs/release-tags.md): no run on a pull\n  # request; a merge waits for the commit status skeleton/local-gate (land, or gate-on-demand.yml).\n" in text,
           "%s: the mode's comment is rendered" % name)
    expect("its only run" in text and "once more" not in text, "%s: the push comment says its only run" % name)
    expect(not any("cache/" in str(s.get("uses", "")) for s in steps_of(d)), "%s: no cache step" % name)
expect(doc("release-tags-tags-only-shards")["jobs"]["gate"]["name"] == "make all", "release-tags-tags-only-shards: gate is the aggregator")
plain = doc("gate-proofs-off")
expect(on(plain)["push"] == {"branches": ["main"]}, "gate-proofs-off: on.push is still the branches of main (must remain allowed)")
expect("tag-verdict" not in plain["jobs"], "gate-proofs-off: no tag-verdict job (must remain allowed)")
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; "FAIL "*) nok "${line#FAIL }" ;; *) nok "release_tags shapes: $line" ;; esac
    done < "$TMP/release-tags.out"
else
    nok "the release_tags shape check needs PyYAML, as make harness does (python3 -m pip install pyyaml)"
fi

# --- every slot is exercised and documented ------------------------------------
python3 - "$RENDER" "$FX/templates" "$FX/templates-proof" "$ROOT/.skeleton/templates" <<'PY' > "$TMP/slots.out" 2>&1
import importlib.machinery, importlib.util, os, re, sys
sys.dont_write_bytecode = True  # never leave a .pyc beside the renderer
loader = importlib.machinery.SourceFileLoader("render", sys.argv[1])
spec = importlib.util.spec_from_loader("render", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
used = set()
# Only the on-demand slots may be exercised by a real template (gate-on-demand.yml has no fixture twin);
# every other slot must appear in a fixture template.
REAL_OK = re.compile(r"on-demand-gate-head|toolchain-on-demand|on-demand-gate-run|on-demand-aggregate|on-demand-packages-skip")
for roots, only in ((sys.argv[2:4], None), (sys.argv[4:], REAL_OK)):
    for d, _, files in (entry for root in roots for entry in os.walk(root)):
        for f in files:
            for line in open(os.path.join(d, f), encoding="utf-8"):
                m = re.fullmatch(r" *# oss-skeleton:insert ([a-z0-9-]+)\n?", line)
                if m and (only is None or only.fullmatch(m.group(1))):
                    used.add(m.group(1))
doc = mod.__doc__ or ""
for slot in sorted(mod.SLOTS):
    print(("ok   " if slot in used else "FAIL ") + "slot %s is exercised by a fixture template (an on-demand slot, by the real one)" % slot)
    print(("ok   " if ("`%s`" % slot) in doc else "FAIL ") + "slot %s is documented in the renderer's header" % slot)
PY
while IFS= read -r line; do
    case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
done < "$TMP/slots.out"

# One rule, two places: the schema's CPU/memory table and the deploy workflow's
# `memok` table (.skeleton/render_preview.py names the other as its mirror).
# A project with previews off has no deploy workflow: the sync withholds it.
if [ ! -f "$ROOT/.github/workflows/preview-deploy.yml" ]; then
    echo "  skip the memok mirror: preview-deploy.yml is absent (previews off)"
    : > "$TMP/mirror.out"
else
python3 -I - "$ROOT" > "$TMP/mirror.out" <<'PY'
import json, re, sys
root = sys.argv[1]
src = open(root + "/.skeleton/render_preview.py", encoding="utf-8").read()
schema = eval(re.search(r"^CPU_MEMORY_MIB = (\{.*\})$", src, re.M).group(1))
wf = open(root + "/.github/workflows/preview-deploy.yml", encoding="utf-8").read()
deploy = json.loads(re.search(r"def memok\(\$cpu; \$mem\): \((\{.*?\})\[\$cpu\]\)", wf).group(1))
same = {k: list(v) for k, v in schema.items()} == deploy
print(("ok   " if same else "FAIL ") + "the schema's cpu/memory table equals preview-deploy.yml's memok table")
PY
fi
while IFS= read -r line; do
    case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
done < "$TMP/mirror.out"

echo "skeleton render: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
