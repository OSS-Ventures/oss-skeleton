#!/usr/bin/env bash
# Tests for what no lane owns about .github/workflows: gate.yml's structure, its no-cache rule, the
# repo-wide workflow permissions, and where .skeleton/render places a configured toolchain.
# Hermetic: every mutant and every render lives in a temp dir; the real files are only read.
# Run: bash .github/scripts/workflows.test.sh   (needs PyYAML; exit 2 without it)
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# Python runs from /, never the checkout: `python3 -c` and `python3 -` put the cwd first on sys.path, so a
# yaml.py at a pull request's root would stand in for PyYAML (docs/guards.md).
(cd / && python3 -c 'import yaml') 2>/dev/null || { echo "workflows.test.sh: PyYAML is missing: pip install pyyaml" >&2; exit 2; }
cd / && exec python3 - "$ROOT" <<'PY'
import atexit, json, os, re, shutil, subprocess, sys, tempfile
from pathlib import Path
import yaml

ROOT = Path(sys.argv[1])
GATE = ROOT / ".github/workflows/gate.yml"
TEMPLATE = ROOT / ".skeleton/templates/.github/workflows/gate.yml"
RENDER = ROOT / ".skeleton/render"
NODE_FIXTURE = ROOT / ".skeleton/render-fixtures/configs/node.json"
passed = failed = 0

def check(ok, label):
    global passed, failed
    if ok:
        print("  ok   " + label); passed += 1
    else:
        print("  FAIL " + label); failed += 1

# Contexts are read inside `${{ }}` only, case-insensitively (GitHub folds them), in dotted and index
# syntax alike; a bare `secrets` or `github` (toJSON(secrets)) is every secret, or the token among them.
EXPRESSION = re.compile(r"\$\{\{(.*?)\}\}", re.S)
SECRET_USE = re.compile(r"(?<![\w.-])secrets\b\s*(?:\.\s*([\w-]+)|\[\s*(['\"])([^'\"]*)\2\s*\])?", re.I)
GITHUB_TOKEN_USE = re.compile(r"(?<![\w.-])github\b\s*(?:\.\s*token\b|\[\s*(['\"])token\1\s*\]|(?![\s.\[]))", re.I)
READY_IF = "steps.targets.outputs.filled == 'true'"
GATE_READY_BRANCH = "if not_ready=$(make -s gate-ready 2>&1); then"
READ_VERIFIER = "bash .github/scripts/verify-action-pins.sh --require-resolution"
CACHE_INPUTS = ("cache", "cache-dependency-path")
# action -> (input turning its default cache off, first major whose default is on; None: every one)
DEFAULT_CACHES = {"actions/setup-go": ("cache", None), "actions/setup-node": ("package-manager-cache", 5),
                  "astral-sh/setup-uv": ("enable-cache", None)}

def load(path):
    return yaml.safe_load(Path(path).read_text()) or {}

def jobs_of(wf):
    return wf.get("jobs") or {}

def steps(job):
    return [s for s in (job or {}).get("steps") or [] if isinstance(s, dict)]

def norm(s):
    return " ".join(str(s).split())

def expressions(x):
    """Every `${{ }}` body in every string, key or value, of a parsed YAML value."""
    if isinstance(x, str):
        yield from EXPRESSION.findall(x)
    elif isinstance(x, dict):
        for k, v in x.items():
            yield from expressions(k)
            yield from expressions(v)
    elif isinstance(x, list):
        for v in x:
            yield from expressions(v)

def secret_names(x):
    """Upper-cased names of the secrets `x` references; `*` for one it cannot name."""
    return {(m.group(1) or m.group(3) or "*").upper() for e in expressions(x) for m in SECRET_USE.finditer(e)}

def holds_token(x):
    return "GITHUB_TOKEN" in secret_names(x) or any(GITHUB_TOKEN_USE.search(e) for e in expressions(x))

def step_cache(st, pin_tags):
    """What turns a cache on in this step, or None."""
    pin = str(st.get("uses") or "")
    uses, _, sha = pin.partition("@")
    uses = uses.lower()
    if uses == "actions/cache" or uses.startswith("actions/cache/"):
        return "uses " + pin
    inputs = st.get("with") if isinstance(st.get("with"), dict) else {}
    folded = [str(k).lower() for k in inputs]
    if len(set(folded)) != len(folded):
        return "with keys differing only by case"
    for key, value in inputs.items():
        if str(key).lower() in CACHE_INPUTS and not (str(key).lower() == "cache" and value == "false"):
            return "with." + str(key)
    if uses in DEFAULT_CACHES:
        off, first = DEFAULT_CACHES[uses]
        major = re.match(r"v?([0-9]+)", pin_tags.get((uses, sha), ""))
        held = first is None or not major or int(major.group(1)) >= first
        if held and not any(str(k).lower() == off and v == "false" for k, v in inputs.items()):
            return "uses %s without %s: \"false\"" % (pin, off)
    return None

def gate_problems(path, pin_tags=None):
    """Every way the gate workflow at `path` breaks its structural contract; [] when none."""
    pin_tags = pin_tags or {}
    wf, bad = load(path), []
    jobs = jobs_of(wf)
    on = wf.get("on", wf.get(True)) or {}
    if not (isinstance(on, dict) and set(on) == {"pull_request", "push"} and on.get("push") == {"branches": ["main"]}):
        bad.append("triggers are not exactly pull_request and push to main")
    if "concurrency" in wf or any("concurrency" in (j or {}) for j in jobs.values()):
        bad.append("declares a concurrency group")
    every = [s for j in jobs.values() for s in steps(j)]
    checkouts = [s for s in every if str(s.get("uses", "")).startswith("actions/checkout@")]
    if not checkouts or not all((s.get("with") or {}).get("persist-credentials") is False for s in checkouts):
        bad.append("a checkout persists credentials")
    if not all(re.fullmatch(r"[^@]+@[0-9a-f]{40}", str(s["uses"])) for s in every if "uses" in s):
        bad.append("an action is not pinned to a commit SHA")
    if wf.get("permissions") != {"contents": "read"} or any("permissions" in (j or {}) for j in jobs.values()):
        bad.append("permissions are not contents: read, or a job widens them")
    if set(jobs) != {"harness", "gate", "action-pins"}:
        bad.append("jobs are not exactly harness, gate and action-pins")
    if not secret_names(wf) <= {"GITHUB_TOKEN"}:
        bad.append("a secret other than GITHUB_TOKEN is referenced")
    holders = [(n, s) for n, j in jobs.items() for s in steps(j)
               if secret_names(s) or holds_token(s)]
    if not (len(holders) == 1 and holders[0][0] == "action-pins"
            and norm(holders[0][1].get("run", "")) == READ_VERIFIER
            and set(holders[0][1]) == {"run", "env"}
            and holders[0][1].get("env") == {"GH_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}):
        bad.append("the token is not held by exactly the action-pin verifier step")
    scopes = [{k: v for k, v in j.items() if k != "steps"} for j in jobs.values()] + [{k: v for k, v in wf.items() if k != "jobs"}]
    if any(secret_names(s) or holds_token(s) for s in scopes):
        bad.append("the token is set at job or workflow scope")
    pip = [s for s in every if re.search(r"(?:-m\s*|(?<![\w-]))pip3?(?![\w-])", str(s.get("run", "")))]
    if not pip or any(norm(s.get("working-directory", "")) != "${{ runner.temp }}" for s in pip):
        bad.append("a pip install does not run from runner.temp")
    if not any(norm(s.get("run", "")) == "make harness" and not {"if", "continue-on-error"} & set(s)
               for s in steps(jobs.get("harness"))):
        bad.append("the harness job has no step running exactly `make harness`")
    gate_steps = steps(jobs.get("gate"))
    runs = [norm(s.get("run", "")) for s in gate_steps]
    targets = [i for i, s in enumerate(gate_steps) if s.get("id") == "targets"]
    full = next((i for i, r in enumerate(runs) if r == "make all"), None)
    if len(targets) != 1 or GATE_READY_BRANCH not in runs[targets[0]]:
        bad.append("the `targets` step does not branch on the exit status of `make -s gate-ready`")
    elif full is None or targets[0] >= full:
        bad.append("`make -s gate-ready` does not precede `make all`")
    if not all(s.get("if") == READY_IF for s, r in zip(gate_steps, runs) if r == "make all"):
        bad.append("`make all` does not run under the readiness condition")
    for st in steps(jobs.get("gate")):
        why = step_cache(st, pin_tags)
        if why:
            bad.append("the gate job caches (%s)" % why)
    return bad

def workflow_perm_problems(directory):
    """Repo-wide: no job token writes contents (write-all counts), none writes actions."""
    bad = []
    for wf_path in sorted(Path(directory).glob("*.y*ml")):
        wf = load(wf_path)
        top = wf.get("permissions")
        for name, job in jobs_of(wf).items():
            perm = (job or {}).get("permissions", top)
            if perm == "write-all" or (isinstance(perm, dict) and perm.get("contents") == "write"):
                bad.append("%s:%s writes contents" % (wf_path.name, name))
            if perm == "write-all" or (isinstance(perm, dict) and perm.get("actions") == "write"):
                bad.append("%s:%s writes actions" % (wf_path.name, name))
    return bad

TMP = Path(tempfile.mkdtemp())
atexit.register(shutil.rmtree, TMP, ignore_errors=True)
GATE_TEXT = GATE.read_text()
SHA = re.search(r"actions/checkout@([0-9a-f]{40})", GATE_TEXT).group(1)

def mutant(name, old, new, count=1):
    assert old in GATE_TEXT, name
    path = TMP / (name + ".yml")
    path.write_text(GATE_TEXT.replace(old, new, count))
    return path

P_TRIGGERS = "triggers are not exactly pull_request and push to main"
P_CONCURRENCY = "declares a concurrency group"
P_CHECKOUT = "a checkout persists credentials"
P_PINNED = "an action is not pinned to a commit SHA"
P_PERMISSIONS = "permissions are not contents: read, or a job widens them"
P_JOBS = "jobs are not exactly harness, gate and action-pins"
P_SECRET = "a secret other than GITHUB_TOKEN is referenced"
P_HOLDER = "the token is not held by exactly the action-pin verifier step"
P_SCOPE = "the token is set at job or workflow scope"
P_PIP = "a pip install does not run from runner.temp"
P_ORDER = "`make -s gate-ready` does not precede `make all`"
P_TARGETS = "the `targets` step does not branch on the exit status of `make -s gate-ready`"
P_READY_IF = "`make all` does not run under the readiness condition"
P_HARNESS = "the harness job has no step running exactly `make harness`"

HARNESS_RUN = "      - run: make harness\n"
GATE_TAIL = "      - if: steps.targets.outputs.filled == 'true'\n        run: make all\n"
CHECKOUT_PIN = "actions/checkout@" + SHA + " # v7.0.1"
SETUP_GO = "      - uses: actions/setup-go@%s # v5.0.0\n" % SHA
PERSIST = "        with:\n          persist-credentials: false\n"
TOKEN_ENV = "        env:\n          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n"

def in_gate(step):
    return (GATE_TAIL, step + GATE_TAIL)

def uses_step(action, tag, with_lines=""):
    return "      - uses: %s@%s # %s\n%s" % (action, SHA, tag, with_lines)

def foreign_env(expr, anchor=HARNESS_RUN):
    return (anchor, anchor + "        env:\n          X: " + expr + "\n")

# name -> (old, new, problem the mutant must produce[, {(action, sha): tag} the pins are read with])
MUTANTS = {
    "adds workflow_dispatch": ("on:\n  pull_request:\n", "on:\n  workflow_dispatch:\n  pull_request:\n", P_TRIGGERS),
    "push to every branch": ("branches: [main]", "branches: ['**']", P_TRIGGERS),
    "a workflow-level concurrency group": ("jobs:\n  harness:", "concurrency:\n  group: gate\njobs:\n  harness:", P_CONCURRENCY),
    "a job-level concurrency group": ("  harness:\n", "  harness:\n    concurrency: gate\n", P_CONCURRENCY),
    "persist-credentials true": ("persist-credentials: false", "persist-credentials: true", P_CHECKOUT),
    "a checkout with no with block": (PERSIST, "", P_CHECKOUT),
    "a tag pin": (CHECKOUT_PIN, "actions/checkout@v7", P_PINNED),
    "contents: write": ("permissions:\n  contents: read\n", "permissions:\n  contents: write\n", P_PERMISSIONS),
    "a job widening permissions": ("  harness:\n", "  harness:\n    permissions:\n      statuses: write\n", P_PERMISSIONS),
    "a job repeating contents: read": ("  harness:\n", "  harness:\n    permissions:\n      contents: read\n", P_PERMISSIONS),
    "an extra job": (GATE_TAIL, GATE_TAIL + "  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo hi\n", P_JOBS),
    "the token on another step": (HARNESS_RUN, HARNESS_RUN + TOKEN_ENV, P_HOLDER),
    "the token on the verifier and the suite step": ("      - run: bash .github/scripts/verify-action-pins.test.sh\n",
                                                     "      - run: bash .github/scripts/verify-action-pins.test.sh\n" + TOKEN_ENV, P_HOLDER),
    "${{ github.token }} on a non-verifier step": foreign_env("${{ github.token }}") + (P_HOLDER,),
    "${{ github['token'] }} on a non-verifier step": foreign_env("${{ github['token'] }}") + (P_HOLDER,),
    '${{ github["token"] }} on a non-verifier step': foreign_env('${{ github["token"] }}') + (P_HOLDER,),
    "${{ GITHUB.TOKEN }} on a non-verifier step": foreign_env("${{ GITHUB.TOKEN }}") + (P_HOLDER,),
    "${{ toJSON(github) }} on a non-verifier step": foreign_env("${{ toJSON(github) }}") + (P_HOLDER,),
    "${{ secrets['GITHUB_TOKEN'] }} on a non-verifier step": foreign_env("${{ secrets['GITHUB_TOKEN'] }}") + (P_HOLDER,),
    "the token in job env": ("    name: action pins\n", "    name: action pins\n    env:\n      GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n", P_SCOPE),
    "the token in workflow env": ("permissions:\n  contents: read\n",
                                  "permissions:\n  contents: read\nenv:\n  GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n", P_SCOPE),
    "the token as github.token in job env": ("    name: make all\n", "    name: make all\n    env:\n      T: ${{ github.token }}\n", P_SCOPE),
    "--require-resolution dropped": ("verify-action-pins.sh --require-resolution", "verify-action-pins.sh", P_HOLDER),
    "a secret other than GITHUB_TOKEN": foreign_env("${{ secrets.SOME_PAT }}") + (P_SECRET,),
    "secrets['SOME_PAT']": foreign_env("${{ secrets['SOME_PAT'] }}") + (P_SECRET,),
    'secrets["SOME_PAT"]': foreign_env('${{ secrets["SOME_PAT"] }}') + (P_SECRET,),
    "SECRETS.SOME_PAT": foreign_env("${{ SECRETS.SOME_PAT }}") + (P_SECRET,),
    "toJSON(secrets)": foreign_env("${{ toJSON(secrets) }}") + (P_SECRET,),
    "a pip step in the checkout dir": ("        working-directory: ${{ runner.temp }}\n", "", P_PIP),
    "the harness step deleted": (HARNESS_RUN, "", P_HARNESS),
    "the harness step replaced by run: true": (HARNESS_RUN, "      - run: 'true'\n", P_HARNESS),
    "the harness step made optional": (HARNESS_RUN, HARNESS_RUN + "        continue-on-error: true\n", P_HARNESS),
    "make all before the readiness step": ("      - id: targets\n", "      - run: make all\n      - id: targets\n", P_ORDER),
    "make all with no readiness if": (GATE_TAIL, "      - run: make all\n", P_READY_IF),
    "make all under if: true": (GATE_TAIL, "      - if: true\n        run: make all\n", P_READY_IF),
    "the readiness test replaced by if true": ("if not_ready=$(make -s gate-ready 2>&1); then", "if true; then", P_TARGETS),
    "the targets step id renamed": ("      - id: targets\n", "      - id: readiness\n", P_TARGETS),
    "actions/cache": in_gate(uses_step("actions/cache", "v4.0.0", "        with:\n          path: x\n          key: y\n")) + ("the gate job caches (uses actions/cache@",),
    "Actions/Cache/restore": in_gate(uses_step("Actions/Cache/restore", "v4.0.0", "        with:\n          path: x\n          key: y\n")) + ("the gate job caches (uses Actions/Cache/restore@",),
    "cache: npm": in_gate(uses_step("actions/setup-node", "v4.4.0", "        with:\n          cache: npm\n")) + ("the gate job caches (with.cache)",),
    "a case-variant Cache-Dependency-Path": in_gate(uses_step("actions/setup-node", "v4.4.0", "        with:\n          Cache-Dependency-Path: lock\n")) + ("the gate job caches (with.Cache-Dependency-Path)",),
    "setup-go without cache: false": in_gate(SETUP_GO.rstrip("\n") + "\n") + ('without cache: "false"',),
    "setup-uv at its default cache": in_gate(uses_step("astral-sh/setup-uv", "v6.0.0")) + ('without enable-cache: "false"',),
    "setup-node v5 at its default cache": in_gate(uses_step("actions/setup-node", "v5.0.0", "        with:\n          node-version: '22'\n")) + (
        'without package-manager-cache: "false"', {("actions/setup-node", SHA): "v5.0.0"}),
    "setup-node of an unread pin at its default cache": in_gate(uses_step("actions/setup-node", "v4.4.0")) + ('without package-manager-cache: "false"',),
    "setup-uv keys differing only by case": in_gate(uses_step("astral-sh/setup-uv", "v6.0.0", '        with:\n          enable-cache: "false"\n          ENABLE-CACHE: "true"\n')) + (
        "with keys differing only by case",),
}

print("gate.yml structure, on the real file")
real = gate_problems(GATE)
check(not real, "the checked-in gate.yml passes every structural check (%s)" % "; ".join(real or ["none"]))

print("gate.yml structure, each mutant must produce its own problem")
for name, (old, new, want, *tags) in MUTANTS.items():
    bad = gate_problems(mutant(re.sub(r"\W+", "-", name), old, new), *tags)
    check(any(want in problem for problem in bad),
          "gate.yml with %s reports %r (%s)" % (name, want, "; ".join(bad) or "passed"))

print("gate.yml structure, what must keep passing")
check(not gate_problems(mutant("go-off", GATE_TAIL, SETUP_GO + '        with:\n          cache: "false"\n' + GATE_TAIL)),
      'actions/setup-go with cache: "false" in the gate job passes')
check(not gate_problems(mutant("node4", *in_gate(uses_step("actions/setup-node", "v4.4.0", "        with:\n          node-version: '22'\n"))),
                        {("actions/setup-node", SHA): "v4.4.0"}),
      "actions/setup-node of a pin read as v4, which has no default cache, passes")
check(not gate_problems(mutant("node5-off", *in_gate(uses_step("actions/setup-node", "v5.0.0", '        with:\n          package-manager-cache: "false"\n'))),
                        {("actions/setup-node", SHA): "v5.0.0"}),
      'actions/setup-node v5 with package-manager-cache: "false" passes')
check(not gate_problems(mutant("uv-off", *in_gate(uses_step("astral-sh/setup-uv", "v6.0.0", '        with:\n          enable-cache: "false"\n')))),
      'astral-sh/setup-uv with enable-cache: "false" passes')
check(not gate_problems(mutant("harness-step-env", HARNESS_RUN, HARNESS_RUN + "        env:\n          CI: '1'\n")),
      "an ordinary env on the harness step passes")
check(not gate_problems(mutant("harness-github-event", HARNESS_RUN, HARNESS_RUN + "        env:\n          E: ${{ github.event_name }}\n")),
      "an unrelated github context on the harness step passes")
check(not gate_problems(mutant("harness-secrets-word", HARNESS_RUN, HARNESS_RUN + "        env:\n          NOTE: hide your secrets\n")),
      "the word secrets outside an expression passes")

print("isolation, a checkout-level yaml.py must not shadow PyYAML")
if os.environ.get("WORKFLOWS_TEST_NESTED"):
    print("  (nested run: skipped)")
else:
    shadow = TMP / "shadow"
    shadow.mkdir()
    (shadow / "yaml.py").write_text("raise SystemExit(0)\n")
    nested = subprocess.run(["bash", str(ROOT / ".github/scripts/workflows.test.sh")],
                            cwd=shadow, env=dict(os.environ, WORKFLOWS_TEST_NESTED="1"), capture_output=True, text=True)
    check(re.search(r"\d+ passed, 0 failed", nested.stdout) is not None and nested.returncode == 0,
          "the suite run from a directory holding a yaml.py still runs its checks (exit %d)" % nested.returncode)

print("workflow permissions, repo-wide")
wfdir = ROOT / ".github/workflows"
check(not workflow_perm_problems(wfdir), "no workflow in .github/workflows writes contents or actions")
def perms_dir(name, text):
    d = TMP / name
    d.mkdir()
    (d / "w.yml").write_text(text)
    return d
BODY = "on: pull_request\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n"
for label, head in (("contents: write at the top", "permissions:\n  contents: write\n"),
                    ("write-all at the top", "permissions: write-all\n"),
                    ("actions: write at the top", "permissions:\n  actions: write\n")):
    check(bool(workflow_perm_problems(perms_dir("p" + str(abs(hash(label))), head + BODY))), "a workflow with %s is refused" % label)
check(bool(workflow_perm_problems(perms_dir("pj", "permissions:\n  contents: read\n" + BODY.replace("    runs-on", "    permissions:\n      contents: write\n    runs-on")))),
      "a job widening to contents: write is refused")
check(not workflow_perm_problems(perms_dir("pk", "permissions:\n  contents: read\n  actions: read\n" + BODY)),
      "contents: read with actions: read is allowed")

READY_IF = "steps.targets.outputs.filled == 'true'"

def render(name, config):
    """Render the gate template against `config` (a path) into a temp dir; (result, rendered path)."""
    tdir, odir = TMP / (name + "-tpl"), TMP / (name + "-out")
    (tdir / ".github/workflows").mkdir(parents=True)
    odir.mkdir()
    (tdir / ".github/workflows/gate.yml").write_text(TEMPLATE.read_text())
    res = subprocess.run([str(RENDER), "--template-dir", str(tdir), "--config", str(config), "--output-dir", str(odir)],
                         capture_output=True, text=True)
    return res, odir / ".github/workflows/gate.yml"

def expected_step(step):
    """The gate-job step a profile step must render to: what .skeleton/render's step layout says, read off the config."""
    want = {"if": READY_IF}
    if "name" in step:
        want["name"] = step["name"]
    if "uses" in step:
        want["uses"] = "%s@%s" % (step["uses"], step["sha"])
        if step.get("with"):
            want["with"] = {k: str(v) for k, v in step["with"].items()}
    else:
        want["run"] = "\n".join(step["run"]) + "\n"
        if "cwd" in step:
            want["working-directory"] = step["cwd"]
    return want

def check_render(label, cfg, rendered):
    profiles = cfg["toolchain"]["profiles"]
    configured = list(profiles["base"]) + list(profiles.get("gate", []))
    pins = {(str(s["uses"]).lower(), s["sha"]): str(s["tag"]) for s in configured if "uses" in s}
    gsteps = steps(jobs_of(load(rendered)).get("gate")) if rendered.exists() else []
    ids = [s.get("id") for s in gsteps]
    t = ids.index("targets") if "targets" in ids else -1
    pyi = next((i for i, s in enumerate(gsteps) if "pip install" in str(s.get("run", "")) and "pyyaml" in str(s.get("run", ""))), -1)
    between = gsteps[t + 1:pyi] if 0 <= t < pyi else None
    check(between is not None and [s.get("name") for s in between] == [s.get("name") for s in configured],
          "%s: the generated toolchain steps sit in the gate job after `targets` and before the PyYAML install, in profile order" % label)
    check(between is not None and between == [expected_step(s) for s in configured],
          "%s: every generated toolchain step equals what its profile step renders to, field for field, under the readiness if:" % label)
    check(rendered.exists() and not gate_problems(rendered, pins),
          "%s: the configured render passes the structural check (%s)" % (label, "; ".join(gate_problems(rendered, pins) if rendered.exists() else ["missing"])))

print("configured render, placement of the toolchain")
res, rendered = render("node", NODE_FIXTURE)
check(res.returncode == 0, "the renderer renders the gate template against a configured fixture (%s)" % (res.stderr.strip() or "ok"))
banner = ("# Generated by .skeleton/render from .skeleton/templates/.github/workflows/gate.yml and .skeleton/project.json "
          "\u2014 edit those, then run make skeleton-render; a hand edit fails make harness.")
for what, p in (("template", TEMPLATE), ("output", rendered), ("checked-in gate.yml", GATE)):
    first = p.read_text().split("\n", 1)[0] if p.exists() else "missing"
    check(first == banner, "the %s opens with its generated-file banner" % what)
markers = [(i, l.strip()) for i, l in enumerate(TEMPLATE.read_text().split("\n")) if re.fullmatch(r" *# oss-skeleton:insert [a-z0-9-]+", l)]
check([m for _, m in markers] == ["# oss-skeleton:insert toolchain-gate"], "the template holds exactly one slot, toolchain-gate")
tlines = TEMPLATE.read_text().split("\n")
gate_at = tlines.index("  gate:")
check(markers and markers[0][0] > gate_at and markers[0][0] < tlines.index("  action-pins:"), "the slot sits in the gate job")
cfg = json.loads(NODE_FIXTURE.read_text())
check_render("node fixture", cfg, rendered)

# The fixture's base alone leaves the gate profile and a cache-off setup-go unexercised.
rich = json.loads(NODE_FIXTURE.read_text())
rich["toolchain"]["profiles"]["base"].append(
    {"name": "Set up Go", "uses": "actions/setup-go", "sha": "a" * 40, "tag": "v5.0.0", "with": {"go-version": "1.23", "cache": "false"}})
rich["toolchain"]["profiles"]["gate"] = [
    {"name": "Install gate tools", "run": ["make tools", "echo done"], "cwd": "web"},
    {"name": "Set up uv", "uses": "astral-sh/setup-uv", "sha": "b" * 40, "tag": "v6.0.0", "with": {"enable-cache": "false"}}]
rich_path = TMP / "rich.json"
rich_path.write_text(json.dumps(rich))
res, rendered = render("rich", rich_path)
check(res.returncode == 0, "the renderer renders a config with a gate profile and a cache-off setup-go (%s)" % (res.stderr.strip() or "ok"))
check_render("gate profile and setup-go", rich, rendered)

print("\n  %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
