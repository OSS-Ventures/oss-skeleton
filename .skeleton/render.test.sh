#!/bin/bash
# Self-check for .skeleton/render. Run: bash .skeleton/render.test.sh
#
# Hermetic: every render goes to a directory under mktemp, from the fixtures in
# .skeleton/render-fixtures/ and nothing else in this repo, so neither a real
# workflow nor a real project.json can turn it red or green.
#
# What it pins, in the order a reader would doubt it: the golden outputs, byte
# for byte; that the same inputs give the same bytes whatever the key order or
# hash seed; --check's exit codes; every schema refusal, each beside the nearest
# config that must keep rendering (render-fixtures/rules.tsv); the template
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
for name in placeholder node multi tricky; do
    render_to "$FX/configs/$name.json" "$TMP/golden-$name"
    check "renders the $name config" '[ "$rc" -eq 0 ]'
    check "the $name render is byte-equal to its golden output" \
        'diff -r "$FX/expected/$name" "$TMP/golden-$name" >/dev/null'
done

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
render_to "$FX/invalid/forbidden-env.json" "$TMP/check" --check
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
for name in placeholder node multi tricky node-reordered; do
    "$RENDER" validate --config "$FX/configs/$name.json" >/dev/null 2>&1; rc=$?
    check "validate accepts the $name config" '[ "$rc" -eq 0 ]'
done
"$RENDER" validate --config "$FX/invalid/forbidden-env.json" >/dev/null 2>"$TMP/err"; rc=$?
check "validate exits 2 on an invalid config, naming the file" \
    '[ "$rc" -eq 2 ] &&grep -qF "forbidden-env.json" "$TMP/err"'

# --- every schema refusal, beside the input that must remain allowed ------------
listed=$TMP/listed; : > "$listed"
while IFS=$'\t' read -r rule frag; do
    case "$rule" in ''|'#'*) continue ;; esac
    echo "$rule.json" >> "$listed"
    "$RENDER" validate --config "$FX/invalid/$rule.json" >/dev/null 2>"$TMP/err"
    rc=$?
    check "refuses $rule (exit 2, names \"$frag\")" '[ "$rc" -eq 2 ] && grep -qF -- "$frag" "$TMP/err"'
    render_to "$FX/allowed/$rule.json" "$TMP/allowed-$rule"
    check "still renders the near miss of $rule" '[ "$rc" -eq 0 ]'
done < "$FX/rules.tsv"
orphans=$(cd "$FX/invalid" && ls | LC_ALL=C sort | comm -23 - <(LC_ALL=C sort "$listed"))
check "every invalid fixture is in rules.tsv${orphans:+ (orphans: $orphans)}" '[ -z "$orphans" ]'
orphans=$(cd "$FX/allowed" && ls | LC_ALL=C sort | comm -23 - <(LC_ALL=C sort "$listed"))
check "every allowed fixture is in rules.tsv${orphans:+ (orphans: $orphans)}" '[ -z "$orphans" ]'

printf '\xef\xbb\xbf{"version": 1, "toolchain": {"profiles": {"base": []}}}\n' > "$TMP/bom.json"
"$RENDER" validate --config "$TMP/bom.json" >/dev/null 2>"$TMP/err"; rc=$?
check "refuses a config that opens with a byte-order mark" '[ "$rc" -eq 2 ] && grep -qF "UTF-8" "$TMP/err"'
printf '{"version": 1, "toolchain": {"profiles": {"base": [{"run": ["echo \xff"]}]}}}\n' > "$TMP/latin1.json"
"$RENDER" validate --config "$TMP/latin1.json" >/dev/null 2>"$TMP/err"; rc=$?
check "refuses a config that is not UTF-8" '[ "$rc" -eq 2 ] && grep -qF "UTF-8" "$TMP/err"'
printf '{"version": 1,\r\n "toolchain": {"profiles": {"base": []}}}\r\n' > "$TMP/crlf.json"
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
template_case good '      # oss-skeleton:insert toolchain-implementer'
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
printf 'ok: 1\n# oss-skeleton:insert flag-can-run-tests\n' > "$TMP/partial-t/a/first.yml"
printf 'bad: 1\n# oss-skeleton:insert no-such-slot\n' > "$TMP/partial-t/z-last.yml"
printf 'previous\n' > "$TMP/partial-out/a/first.yml"
printf 'unrelated\n' > "$TMP/partial-out/keep.txt"
before=$(snapshot "$TMP/partial-out")
TEMPLATES=$TMP/partial-t render_to "$FX/configs/node.json" "$TMP/partial-out"
check "a template error in a later file exits 2" '[ "$rc" -eq 2 ]'
check "…and leaves the output directory exactly as it was" '[ "$(snapshot "$TMP/partial-out")" = "$before" ]'
TEMPLATES=$TMP/partial-t render_to "$FX/invalid/expr-in-run.json" "$TMP/partial-out"
check "a config error leaves the output directory exactly as it was" \
    '[ "$rc" -eq 2 ] && [ "$(snapshot "$TMP/partial-out")" = "$before" ]'
rm "$TMP/partial-t/z-last.yml"
TEMPLATES=$TMP/partial-t render_to "$FX/configs/node.json" "$TMP/partial-out"
check "a good render replaces the file it produces" \
    '[ "$rc" -eq 0 ] && grep -qx "AGENT_CAN_RUN_TESTS: \"true\"" "$TMP/partial-out/a/first.yml"'
check "…leaves every other file alone" 'grep -qx unrelated "$TMP/partial-out/keep.txt"'
check "…and leaves no temporary directory behind" '[ "$(ls -A "$TMP/partial-out" | LC_ALL=C sort | tr "\n" " ")" = "a keep.txt " ]'

mkdir -p "$TMP/link-out" "$TMP/link-target"
ln -s "$TMP/link-target" "$TMP/link-out/nested"
before=$(snapshot "$TMP/link-out")
render_to "$FX/configs/node.json" "$TMP/link-out"
check "refuses to write through a symlink in the output directory" \
    '[ "$rc" -eq 2 ] && [ "$(snapshot "$TMP/link-out")" = "$before" ] && [ -z "$(ls -A "$TMP/link-target")" ]'

# --- the OpenCode rule form ---------------------------------------------------
# OpenCode's wildcard (v1.18.33) turns a trailing " *" into "( .*)?", so
# "make test *" matches `make test` and `make test -x` but not `make test-release`.
mkdir -p "$TMP/oc-t"
printf '{\n  "*": "deny"\n  # oss-skeleton:insert grants-opencode-test\n}\n' > "$TMP/oc-t/oc.json"
printf '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {"test": ["make test"]}}\n' > "$TMP/oc.json"
TEMPLATES=$TMP/oc-t render_to "$TMP/oc.json" "$TMP/oc-out"
check "the OpenCode rule for prefix \`make test\` is exactly \"make test *\"" \
    '[ "$rc" -eq 0 ] && grep -qxF "  , \"make test *\": \"allow\"" "$TMP/oc-out/oc.json"'
check "…and no rule without the space, which would also allow \`make test-release\`" \
    '! grep -qF "\"make test*\"" "$TMP/oc-out/oc.json"'

# --- the flags and grants, read off the placeholder and the node project -------
P=$TMP/golden-placeholder/workflow.yml
N=$TMP/golden-node/workflow.yml
check "placeholder: every toolchain flag is placeholder" \
    '[ "$(grep -c "TOOLCHAIN[A-Z_]*: \"placeholder\"" "$P")" -eq 8 ] && ! grep -q "configured" "$P"'
check "placeholder: no implementer can run tests" \
    '[ "$(grep -c "CAN_RUN_TESTS[A-Z_]*: \"false\"" "$P")" -eq 5 ] && ! grep -q "CAN_RUN_TESTS[A-Z_]*: \"true\"" "$P"'
check "placeholder: no grant line and no toolchain step is rendered" \
    '! grep -q "Bash(" "$P" && ! grep -q "\": \"allow\"" "$P" && ! grep -q "working-directory" "$P"'
check "node: a base-only toolchain configures every role but the fallback, which runs its own profile alone" \
    '[ "$(grep -c "TOOLCHAIN[A-Z_]*: \"configured\"" "$N")" -eq 8 ] && grep -qx "      AGENT_TOOLCHAIN: \"placeholder\"" "$TMP/golden-node/nested/review.yml"'
check "node: a test permission lets every implementer run tests" \
    '[ "$(grep -c "CAN_RUN_TESTS[A-Z_]*: \"true\"" "$N")" -eq 5 ]'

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
    wf, rv = load(name, "workflow.yml"), load(name, "nested/review.yml")
    # Which profiles each role renders, read apart from the renderer: final-verify
    # runs gate.yml's toolchain, and the fallback only its own run steps.
    role_profiles = {"final": ("base", "gate"), "fallback": ("fallback",)}
    def want(role):
        return [s for p in role_profiles.get(role, ("base", role)) for s in prof.get(p, [])]
    fv = steps(rv, "final-verify")
    ids = [s.get("id") for s in fv]
    rendered = {"gate": steps(wf, "gate")[2:-1], "implementer": steps(wf, "agent")[:-1],
                "opencode": steps(wf, "agent-opencode")[1:-1], "referee": steps(rv, "referee")[:-1],
                "final": fv[:ids.index("gate")],
                "fallback": fv[ids.index("fallback") + 1:ids.index("gate-fallback")]}
    role_if = {"gate": "steps.targets.outputs.filled == 'true'",
               "fallback": "failure() && steps.fallback.outcome == 'success'"}
    for role, got in rendered.items():
        exp = want(role)
        good = len(got) == len(exp)
        for g, e in zip(got, exp):
            if "run" in e:
                good &= g.get("run") == "\n".join(e["run"]).rstrip("\n") + "\n"
                good &= g.get("working-directory") == e.get("cwd")
            else:
                good &= g.get("uses") == "%s@%s" % (e["uses"], e["sha"])
                good &= g.get("with") == e.get("with")
            good &= g.get("name") == e.get("name")
            good &= g.get("if") == role_if.get(role)
            allowed = {"name", "if", "run", "working-directory", "uses", "with"}
            good &= set(g) <= allowed
        expect(good, "%s: the %s steps parse back to exactly the config's values" % (name, role))
    args = steps(wf, "agent")[-1]["with"]["claude_args"]
    toks = shlex.split(args)
    i = toks.index("--allowedTools"); j = toks.index("--disallowedTools")
    granted = [t for tok in toks[i + 1:j] for t in tok.split(",")]
    perms = cfg["command_permissions"]
    exp = ["Read", "Glob", "Grep"] + ["Bash(%s:*)" % p for k in ("test", "build", "lint") for p in perms.get(k, [])]
    expect(granted == exp, "%s: --allowedTools reads back as the base list plus one Bash(<prefix>:*) per permission" % name)
    oc = json.loads(steps(wf, "agent-opencode")[-1]["env"]["OPENCODE_CONFIG_CONTENT"])
    bash = list(oc["permission"]["bash"].items())
    exp = [("*", "deny")] + [("%s *" % p, "allow") for k in ("test", "build", "lint") for p in perms.get(k, [])]
    expect(bash == exp, "%s: the OpenCode bash policy is valid JSON, `*` denied, one `<prefix> *` allow per permission" % name)
    env = wf["jobs"]["agent"]["env"]
    flag = "configured" if want("implementer") else "placeholder"
    expect(env == {"AGENT_TOOLCHAIN": flag, "AGENT_CAN_RUN_TESTS": "true" if perms.get("test") else "false"},
           "%s: the implementer's flags are derived, strings, and nothing else" % name)
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
    done < "$TMP/yaml.out"
else
    nok "the YAML round-trip needs PyYAML, as make harness does (python3 -m pip install pyyaml)"
fi

# --- every slot is exercised and documented ------------------------------------
python3 - "$RENDER" "$FX/templates" <<'PY' > "$TMP/slots.out" 2>&1
import importlib.machinery, importlib.util, os, re, sys
sys.dont_write_bytecode = True  # never leave a .pyc beside the renderer
loader = importlib.machinery.SourceFileLoader("render", sys.argv[1])
spec = importlib.util.spec_from_loader("render", loader)
mod = importlib.util.module_from_spec(spec)
loader.exec_module(mod)
used = set()
for d, _, files in os.walk(sys.argv[2]):
    for f in files:
        for line in open(os.path.join(d, f), encoding="utf-8"):
            m = re.fullmatch(r" *# oss-skeleton:insert ([a-z0-9-]+)\n?", line)
            if m:
                used.add(m.group(1))
doc = mod.__doc__ or ""
for slot in sorted(mod.SLOTS):
    print(("ok   " if slot in used else "FAIL ") + "slot %s is exercised by a fixture template" % slot)
    print(("ok   " if ("`%s`" % slot) in doc else "FAIL ") + "slot %s is documented in the renderer's header" % slot)
PY
while IFS= read -r line; do
    case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
done < "$TMP/slots.out"

echo "skeleton render: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
