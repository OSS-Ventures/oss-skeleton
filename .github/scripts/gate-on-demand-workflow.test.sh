#!/usr/bin/env bash
# Structural tests for .github/workflows/gate-on-demand.yml, the workflow a person starts by hand to gate one
# pull request: the real template rendered against every fixture config must hold each rule below, and one
# mutant of a render per rule must be refused. Hermetic: nothing here runs a job or reaches GitHub, so what
# GitHub does with the file (who may dispatch, what a fork's head allows, what the cache does) is read off its
# documentation, not observed.
# Run: bash .github/scripts/gate-on-demand-workflow.test.sh   (needs PyYAML and python3; exit 2 without)
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
(cd / && python3 -c 'import yaml') 2>/dev/null || { echo "gate-on-demand-workflow.test.sh: PyYAML is missing: pip install pyyaml" >&2; exit 2; }
# From /, never the checkout: a yaml.py at a pull request's root must not stand in for PyYAML.
cd / && exec python3 - "$ROOT" <<'PY'
import importlib.machinery
import importlib.util
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(sys.argv[1])
FX = ROOT / ".skeleton/render-fixtures"
REL = ".github/workflows/gate-on-demand.yml"
TEMPLATE = ROOT / ".skeleton/templates" / REL
NAMED = ("node", "shards-profiles", "packages", "packages-shards", "gate-proofs-all-shards")
GUARD = "github.ref == format('refs/heads/{0}', github.event.repository.default_branch)"
READY = "steps.targets.outputs.filled == 'true'"
PACKAGES_LINE = 'not_ready="private packages need a token this job never holds"'
SHA_EXPR = "${{ needs.resolve.outputs.sha }}"
STATUS_FN = re.compile(r"\b(always|success|failure|cancelled)\s*\(", re.IGNORECASE)
# The one fixture action whose name holds "cache" and is no cache (.skeleton/render-fixtures/allowed/cache-action-in-gate.json):
# a fixture that proves the renderer allows an unrelated name, so exactly this name is excused, never a pattern.
NOT_A_CACHE = "actions/cachet"
POST_ENV = {"RESOLVE_RESULT": "${{ needs.resolve.result }}", "HARNESS_RESULT": "${{ needs.harness.result }}",
            "MAKE_ALL_RESULT": "${{ needs.gate.result }}", "TESTED_SHA": SHA_EXPR,
            "PR_NUMBER": "${{ needs.resolve.outputs.number }}",
            "DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}", "GH_TOKEN": "${{ github.token }}"}
AGGREGATOR_STEP = {"name": "Every shard passed", "env": {"SHARDS_RESULT": "${{ needs.gate-shard.result }}"},
                   "run": 'if [ "$SHARDS_RESULT" != success ]; then\n  echo "gate-shard finished as $SHARDS_RESULT" >&2\n  exit 1\nfi\n'}
COVER_ENV = "SHARD_TARGETS"
# The one widening a project may accept in writing (release_tags.on_demand_packages_token): the run's own token on
# the one packages_token step of the gate job (or of each leg), and `packages: read` on that job.
TOKEN_ENV = {"GITHUB_PACKAGES_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}
GRANTED_PERMS = {"contents": "read", "packages": "read"}
SHA_USE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+@[0-9a-f]{40}")
passed = failed = 0


def check(ok, label):
    global passed, failed
    print(("  ok   " if ok else "  FAIL ") + label)
    passed, failed = passed + bool(ok), failed + (not ok)


sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("render", str(ROOT / ".skeleton/render"))
render = importlib.util.module_from_spec(importlib.util.spec_from_loader("render", loader))
loader.exec_module(render)

TEMPLATE_TEXT = TEMPLATE.read_text(encoding="utf-8")
PINNED_CHECKOUT = re.search(r"actions/checkout@[0-9a-f]{40}", (ROOT / ".skeleton/templates/.github/workflows/gate.yml").read_text()).group(0)


GATE_TEXT = (ROOT / ".skeleton/templates/.github/workflows/gate.yml").read_text()
RUFF_PIN = re.compile(r"ruff==[0-9][0-9.]*")


def render_with(config_path, text=TEMPLATE_TEXT):
    return render.render_text(REL, text, render.load_config(str(config_path)))


def jobs_of(doc):
    return doc["jobs"]


def steps(job):
    return job.get("steps", [])


def guarded(doc, jid):
    """The guard is in the job's own `if`, or in a `needs` ancestor's; a status function in the job's own `if`
    (`always()` and its kin) makes the job run whatever it needs concluded, so it must hold the guard itself."""
    job = jobs_of(doc)[jid]
    own = str(job.get("if", ""))
    if GUARD in own:
        return True
    if STATUS_FN.search(own):
        return False
    needs = job.get("needs", [])
    needs = [needs] if isinstance(needs, str) else needs
    return bool(needs) and all(guarded(doc, n) for n in needs)


def opted_out_of(config):
    block = config["release_tags"]
    return bool(block and block["skip_on_demand_flake_check"])


def granted_of(config):
    block = config["release_tags"]
    return bool(block and block["on_demand_packages_token"])


def toolchain_order(config):
    """The config's toolchain steps in the order the renderer emits them into the gate job: each role profile, and
    after `base` the shard-named profiles."""
    order = []
    for profile in render.ROLE_PROFILES["gate"]:
        order.extend(config["profiles"][profile])
        if profile == render.BASE_PROFILE:
            for named, _ in config["shard_profiles"]:
                order.extend(config["profiles"][named])
    return order


def step_fields(step):
    """What identifies a step apart from its condition and env, as rendered: name, uses, run text, working directory."""
    if "uses" in step:
        return (step.get("name"), "%s@%s" % (step["uses"], step["sha"]), None, None)
    # YAML's `|` reads a run back without its trailing blank lines, so the configured text is clipped the same way.
    return (step.get("name"), None, "\n".join(step["run"]).rstrip("\n") + "\n", step.get("cwd"))


def rendered_fields(step):
    return (step.get("name"), step.get("uses"), step.get("run"), step.get("working-directory"))


def configured_position(config, rendered):
    """The index, in the gate job's steps, of the rendered step the config marks `packages_token`: the toolchain
    block is found by every step's rendered fields in order, and the marked step is at its offset in that block.
    None when the block is not there exactly once as configured, or two steps of the config carry the mark."""
    order = toolchain_order(config)
    marked = [i for i, s in enumerate(order) if s.get("packages_token")]
    wanted = [step_fields(s) for s in order]
    fields = [rendered_fields(s) for s in rendered]
    starts = [i for i in range(len(fields) - len(wanted) + 1) if fields[i:i + len(wanted)] == wanted]
    if len(marked) != 1 or len(starts) != 1:
        return None
    return starts[0] + marked[0]


def strip_token(doc, config, sharded):
    """The doc with the one pinned env removed from the configured step of the gate job, and what is wrong with
    that env. The substring scans then run on the copy, so every other secret or token is still refused."""
    if not granted_of(config):
        return doc, []
    doc = json.loads(json.dumps(doc))
    jid = "gate-shard" if sharded else "gate"
    rendered = steps(jobs_of(doc)[jid])
    holders = [s for j in jobs_of(doc).values() for s in steps(j) if "GITHUB_PACKAGES_TOKEN" in json.dumps(s.get("env", {}))]
    own = [s for s in rendered if s.get("env") == TOKEN_ENV]
    out = []
    if len(holders) != 1 or len(own) != 1 or own[0] != holders[0]:
        out.append("the packages token env is not on exactly one step of the %s job" % jid)
    elif not [i for i, s in enumerate(rendered) if s is own[0]] == [configured_position(config, rendered)]:
        out.append("the packages token env is not on the configured packages_token step")
    for step in own[:1]:
        del step["env"]
    return doc, out


def problems(text, config):
    """Every rule of this suite that the rendered `text` breaks, each as one short sentence."""
    out = []
    lines = text.split("\n")
    if not lines[0].startswith("# Generated by .skeleton/render"):
        out.append("the first line is not the banner")
    try:
        doc = yaml.safe_load(text)
    except yaml.YAMLError as err:
        return out + ["not YAML: %s" % err]
    trigger = doc.get("on", doc.get(True))
    if doc.get("name") != "gate on demand":
        out.append("name is not `gate on demand`")
    if list(trigger or {}) != ["workflow_dispatch"]:
        out.append("the trigger is not workflow_dispatch alone")
    else:
        inputs = (trigger["workflow_dispatch"] or {}).get("inputs", {})
        spec = inputs.get("pull_request", {})
        if list(inputs) != ["pull_request"] or spec.get("required") is not True or spec.get("type") != "string":
            out.append("the one input is not a required string `pull_request`")
    if doc.get("permissions") != {}:
        out.append("top-level permissions are not {}")
    sharded = bool(config["shards"])
    expected = {"resolve", "harness", "gate", "post"} | ({"gate-shard"} if sharded else set())
    jobs = jobs_of(doc)
    if set(jobs) != expected:
        out.append("job ids are %s, not %s" % (sorted(jobs), sorted(expected)))
        return out
    granted = granted_of(config)
    doc, token_out = strip_token(doc, config, sharded)
    jobs = jobs_of(doc)
    out.extend(token_out)
    names = {"resolve": "gate on demand: resolve", "harness": "gate on demand: make harness",
             "gate": "gate on demand: make all", "post": "gate on demand: post"}
    if sharded:
        names["gate-shard"] = "gate on demand: gate-shard (${{ matrix.shard }})"
    for jid, name in names.items():
        if jobs[jid].get("name") != name:
            out.append("job %s is not named %r" % (jid, name))
    if {j.get("name") for j in jobs.values()} & {"make harness", "make all", "action pins", "tag verdict"}:
        out.append("a job carries a required name of gate.yml")
    for jid in jobs:
        if not guarded(doc, jid):
            out.append("job %s holds no guard in its if or needs chain" % jid)
        if jobs[jid].get("runs-on") != config["runs_on"]:
            out.append("job %s does not run on the runs-on slot's label" % jid)
    for jid in ("post",) + (("gate",) if sharded else ()):
        cond = str(jobs[jid].get("if", ""))
        if "always()" not in cond or GUARD not in cond:
            out.append("job %s does not hold always() and the guard itself" % jid)
    for jid in ("resolve", "post") + (("gate",) if sharded else ()):
        if jobs[jid].get("timeout-minutes") != 10:
            out.append("job %s has no 10-minute timeout" % jid)
    wanted = {"resolve": {"contents": "read", "pull-requests": "read"}, "harness": {"contents": "read"},
              "post": {"contents": "read", "pull-requests": "read", "statuses": "write"}}
    wanted["gate-shard" if sharded else "gate"] = dict(GRANTED_PERMS if granted else {"contents": "read"})
    for jid, perms in wanted.items():
        if jobs[jid].get("permissions") != perms:
            out.append("job %s permissions are %s, not %s" % (jid, jobs[jid].get("permissions"), perms))
    if sharded and jobs["gate"].get("permissions") not in (None, {}):
        out.append("the aggregator holds a permission")
    if jobs["post"].get("needs") != ["resolve", "harness", "gate"]:
        out.append("post does not need resolve, harness and gate")
    for jid in ("harness", "gate-shard" if sharded else "gate"):
        out.extend(candidate_problems(jid, jobs[jid], granted and jid != "harness"))
    for jid in ("harness", "gate") + (("gate-shard",) if sharded else ()):
        out.extend(candidate_shape_problems(jid, jobs[jid]))
    for jid in ("harness", "gate-shard" if sharded else "gate"):
        if STATUS_FN.search(str(jobs[jid].get("if", ""))):
            out.append("candidate job %s holds a status function, so it could run when resolve failed" % jid)
    out.extend(coverage_problems(jobs, config))
    out.extend(flake_problems(jobs, config))
    if sharded:
        if jobs["gate"].get("needs") != "gate-shard" or steps(jobs["gate"]) != [AGGREGATOR_STEP]:
            out.append("the aggregator is not the pinned step reading gate-shard's result")
    for jid, job in jobs.items():
        for step in steps(job):
            uses = str(step.get("uses", ""))
            # `cache: "false"` turns a default cache off, which the renderer allows (render_cache.py).
            caching = [k for k, v in (step.get("with") or {}).items() if "cache" in str(k).lower() and str(v).lower() != "false"]
            action = uses.split("@")[0].lower()
            if (re.search("cache|artifact", action) and action != NOT_A_CACHE) or caching:
                out.append("job %s has a cache or artifact step" % jid)
            if uses and not SHA_USE.fullmatch(uses):
                out.append("job %s uses %s without a full SHA" % (jid, uses))
            if uses.startswith("actions/checkout@"):
                if uses != PINNED_CHECKOUT:
                    out.append("job %s checkout is not gate.yml's pin" % jid)
                if (step.get("with") or {}).get("persist-credentials") is not False:
                    out.append("job %s has a checkout that persists credentials" % jid)
                ref = (step.get("with") or {}).get("ref")
                if jid in ("resolve", "post"):
                    if "ref" in (step.get("with") or {}):
                        out.append("job %s checkout takes a ref, so candidate code could run with its token" % jid)
                elif ref != SHA_EXPR:
                    out.append("job %s checkout ref is not the resolved sha" % jid)
            if "${{" in str(step.get("run", "")):
                out.append("job %s has an expression inside a run" % jid)
    dumped = json.dumps(doc)
    if "secrets" in dumped or "id-token" in dumped:
        out.append("a secret or id-token appears in the workflow")
    if "github.sha" in dumped:
        out.append("github.sha appears in the workflow")
    if re.findall(r"inputs\.", dumped) != ["inputs."] or "decide" in dumped:
        out.append("`inputs.` is read more than once, or a gate decision leaked in")
    out.extend(resolve_post_problems(jobs))
    return out


def shard_union(config):
    """Every shard's targets once, in the order the shards list them: what the default branch's legs run between them."""
    return " ".join(dict.fromkeys(t for _, targets in config["shards"] for t in targets))


def coverage_problems(jobs, config):
    """Each leg of a sharded render compares the union of all the matrix's targets, handed through `env`, with the
    candidate's own `make gate-targets`, before its run; the unsharded `make all` runs the candidate's whole PARALLEL."""
    if not config["shards"]:
        return ["the unsharded gate job carries the shard coverage step"] if any(COVER_ENV in json.dumps(s) for s in steps(jobs["gate"])) else []
    st = steps(jobs["gate-shard"])
    cover = [i for i, s in enumerate(st) if COVER_ENV in json.dumps(s.get("env", {}))]
    if len(cover) != 1:
        return ["a gate-shard leg has no single step comparing every shard's targets with the candidate's"]
    step, out = st[cover[0]], []
    if step.get("env") != {COVER_ENV: shard_union(config)}:
        out.append("the coverage step's union is not every shard's targets: %r" % (step.get("env"),))
    run = step.get("run", "")
    if "make -s --no-print-directory gate-targets" not in run or "::error::" not in run or "exit 1" not in run or "local gate" not in run:
        out.append("the coverage step does not run gate-targets and fail with an ::error:: naming the local gate")
    if cover[0] != len(st) - 2 or st[-1].get("run") != "make gate-shard":
        out.append("the coverage step is not the one just before the leg's gate run")
    return out


FLAKE_ENV = {"DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}"}
FLAKE_RUN_PARTS = ("make -s flake-ready", 'make flake-check SKELETON_FLAKE_BASE="$(git merge-base HEAD "origin/$DEFAULT_BRANCH")"',
                   "flake check skipped")


OPTOUT_NOTICE = "flake check not run on demand: release_tags.skip_on_demand_flake_check (.skeleton/project.json); the local gate runs it"


def optout_problems(jid, st, config):
    """release_tags.skip_on_demand_flake_check: no step runs a test, one step says so, and the checkout is the shallow one."""
    out = []
    if any("flake-check" in str(s.get("run", "")) or "flake-ready" in str(s.get("run", "")) for s in st):
        out.append("job %s runs the flake check although the project opted out" % jid)
    notices = [s for s in st if OPTOUT_NOTICE in str(s.get("run", ""))]
    want = READY + (" && matrix.shard == '%s'" % config["shards"][0][0] if config["shards"] else "")
    if any(s.get("name") == "Flake check" for s in st) or [s.get("name") for s in notices] != ["Flake check not run"]:
        out.append("the opted-out gate job has a step named `Flake check`, or its notice step is not named `Flake check not run`")
    if len(notices) != 1 or notices[0].get("if") != want:
        out.append("the opt-out is not announced by exactly one step, on the flake check's condition")
    if "fetch-depth" in (st[0].get("with") or {}):
        out.append("the opted-out gate job's checkout still takes the full history")
    return out


def flake_problems(jobs, config):
    """The gate job (the first leg alone under shards) re-runs the tests the pull request adds or changes before its gate
    run, on a full-history checkout, skipping only when flake-ready refuses; its failure fails the job post waits on."""
    jid = "gate-shard" if config["shards"] else "gate"
    st = steps(jobs[jid])
    if opted_out_of(config):
        return optout_problems(jid, st, config)
    flakes = [i for i, s in enumerate(st) if "make flake-check" in str(s.get("run", ""))]
    if len(flakes) != 1:
        return ["job %s does not run the flake check in exactly one step" % jid]
    step, out = st[flakes[0]], []
    if any(part not in step.get("run", "") for part in FLAKE_RUN_PARTS) or step.get("env") != FLAKE_ENV:
        out.append("the flake check step is not the one the script describes: its run or env differs")
    if (st[0].get("with") or {}).get("fetch-depth") != 0:
        out.append("the gate job's checkout does not take the full history the merge-base needs")
    gate_run = [i for i, s in enumerate(st) if s.get("run") in ("make all", "make gate-shard")]
    if not gate_run or flakes[0] > gate_run[0]:
        out.append("the flake check does not run before the gate run")
    want = READY + (" && matrix.shard == '%s'" % config["shards"][0][0] if config["shards"] else "")
    if step.get("if") != want:
        out.append("the flake check is conditioned on %r, not %r" % (step.get("if"), want))
    return out


def candidate_problems(jid, job, packages_granted=False):
    out = []
    text = json.dumps(job)
    for bad in ("secrets", "github.token", "GITHUB_TOKEN", "GH_TOKEN", "id-token", "write"):
        if bad in text:
            out.append("candidate job %s holds %s" % (jid, bad))
    if "packages" in (job.get("permissions") or {}) and not packages_granted:
        out.append("candidate job %s holds packages permission" % jid)
    st = steps(job)
    if st[0].get("uses") != PINNED_CHECKOUT or (st[0].get("with") or {}).get("ref") != "${{ needs.resolve.outputs.sha }}":
        out.append("candidate job %s does not check out the resolved sha first" % jid)
    # The harness job has no toolchain slot: its check follows its checkout. The gate job's is the last step
    # before the first gate-run or shard-coverage step, so a profile step cannot check out another commit after it.
    if jid == "harness":
        at = 1
    else:
        runs = [i for i, s in enumerate(st) if s.get("run") in ("make all", "make gate-shard") or COVER_ENV in (s.get("env") or {})
                or "make flake-check" in str(s.get("run", "")) or OPTOUT_NOTICE in str(s.get("run", ""))]
        at = runs[0] - 1 if runs else 1
    verify = st[at] if 0 <= at < len(st) else {}
    if '"$(git rev-parse HEAD)" != "$TESTED_SHA"' not in verify.get("run", "") or (verify.get("env") or {}) != {"TESTED_SHA": "${{ needs.resolve.outputs.sha }}"}:
        out.append("candidate job %s has no SHA check fed through env" % jid)
    if jid == "harness":
        if not any(s.get("run") == "make harness" for s in st):
            out.append("harness does not run make harness")
        return out
    ready = [s for s in st if s.get("id") == "targets"]
    run = ready[0].get("run", "") if ready else ""
    if not ready or "make -s gate-ready" not in run or "exit 1" not in run:
        out.append("candidate job %s readiness does not fail unless gate-ready passes" % jid)
    final = st[-1]
    if jid == "gate-shard":
        want = final.get("run") == "make gate-shard" and final.get("env") == {"SKELETON_GATE_TARGETS": "${{ matrix.targets }}"}
    else:
        want = final.get("run") == "make all"
    if not want:
        out.append("candidate job %s does not end on its gate run" % jid)
    if not any("SKELETON_HARNESS_JOB=1" in str(s.get("run", "")) for s in st):
        out.append("candidate job %s does not leave the harness to the harness job" % jid)
    return out


def candidate_shape_problems(jid, job):
    """A candidate job hands nothing to another job, never masks a failure and sets no shared default."""
    out = ["candidate job %s declares %s" % (jid, key) for key in ("outputs", "env", "defaults", "continue-on-error") if key in job]
    if any("continue-on-error" in step for step in steps(job)):
        out.append("candidate job %s has a step with continue-on-error" % jid)
    return out


def resolve_post_problems(jobs):
    out = []
    resolve, post = jobs["resolve"], jobs["post"]
    env = steps(resolve)[1].get("env", {})
    if env != {"GATE_ON_DEMAND_PR": "${{ inputs.pull_request }}",
               "DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}", "GH_TOKEN": "${{ github.token }}"}:
        out.append("resolve env is not the three names the script reads")
    if steps(resolve)[1].get("run") != "bash .github/scripts/gate-on-demand resolve":
        out.append("resolve does not run the script by its fixed name")
    if set(resolve.get("outputs", {})) != {"number", "sha"}:
        out.append("resolve does not output number and sha")
    if steps(post)[1].get("env") != POST_ENV:
        out.append("post env is not the names and values the script reads")
    if steps(post)[1].get("run") != "bash .github/scripts/gate-on-demand post":
        out.append("post does not run the script by its fixed name")
    return out


print("the template and its banner")
check(TEMPLATE_TEXT.split("\n")[0].startswith("# Generated by .skeleton/render from .skeleton/templates/" + REL), "the template's first line is the banner")
check("pull_request:" not in TEMPLATE_TEXT.split("jobs:")[0].replace("pull_request:\n        description", ""), "the template's trigger section names no pull_request event")

print("every fixture config renders a workflow that holds every rule")
configs = sorted((FX / "configs").glob("*.json")) + sorted((FX / "allowed").glob("*.json"))
check(len(configs) > 0 and any(p.parent.name == "allowed" for p in configs), "the suite found fixture configs (%d)" % len(configs))
broken = []
for path in configs:
    try:
        text = render_with(path)
        config = render.load_config(str(path))
        found = problems(text, config)
    except Exception as err:  # a render error aborts every project's sync, so it is a failure here
        found, text = ["render raised: %s" % err], ""
    if found:
        broken.append("%s/%s: %s" % (path.parent.name, path.name, "; ".join(found[:3])))
check(not broken, "all %d renders hold the rules%s" % (len(configs), (" (first: " + broken[0] + ")") if broken else ""))
for name in NAMED:
    path = FX / "configs" / (name + ".json")
    found = problems(render_with(path), render.load_config(str(path)))
    check(not found, "%s renders a workflow that holds every rule%s" % (name, (": " + "; ".join(found)) if found else ""))
for name, want in (("packages", True), ("packages-shards", True), ("node", False), ("gate-proofs-all-shards", False)):
    check((PACKAGES_LINE in render_with(FX / "configs" / (name + ".json"))) is want,
          "%s: the readiness step %s the not_ready= packages line" % (name, "carries" if want else "does not carry"))
check(all("- if: %s" % READY in render_with(FX / "configs" / (n + ".json")) for n in ("node", "shards-profiles")),
      "the gate run is conditioned on readiness alone")
shard_text = render_with(FX / "configs" / "shards-profiles.json")
leg_ifs = [str(st.get("if", "")) for st in yaml.safe_load(shard_text)["jobs"]["gate-shard"]["steps"]]
check(any(i.startswith(READY + " && (matrix.shard ==") for i in leg_ifs) and any(i == READY for i in leg_ifs),
      "a shard's profile is installed on its legs alone, beside steps on readiness alone (shards-profiles)")

print("one refused mutant per rule")
BASE_PATH = FX / "configs" / "node.json"
BASE_CONFIG = render.load_config(str(BASE_PATH))
BASE = render_with(BASE_PATH)
check(not problems(BASE, BASE_CONFIG), "the unmutated node render holds every rule (control)")


def mutant(label, old, new, expect, text=BASE, config=BASE_CONFIG):
    if old not in text:
        check(False, "%s: the anchor is not in the render" % label)
        return
    found = problems(text.replace(old, new, 1), config)
    check(any(expect in f for f in found), "%s is refused (%s)" % (label, "; ".join(found) or "passed"))


HARNESS_RUN = "      - run: make harness\n"
mutant("a secret in the harness job", HARNESS_RUN, HARNESS_RUN + "        env:\n          X: ${{ secrets.X }}\n", "secret")
mutant("a pull_request trigger", "on:\n  workflow_dispatch:", "on:\n  pull_request:\n    branches: [main]\n  workflow_dispatch:", "trigger")
mutant("a persisted credential", "          persist-credentials: false\n", "          persist-credentials: true\n", "persists credentials")
mutant("github.sha as the tested sha", "ref: ${{ needs.resolve.outputs.sha }}", "ref: ${{ github.sha }}", "github.sha")
mutant("a cache step", HARNESS_RUN, "      - uses: actions/cache@3d3c42e5aac5ba805825da76410c181273ba90b1 # v4\n" + HARNESS_RUN, "cache or artifact")
mutant("an artifact step", HARNESS_RUN, "      - uses: actions/upload-artifact@3d3c42e5aac5ba805825da76410c181273ba90b1 # v4\n" + HARNESS_RUN, "cache or artifact")
mutant("statuses: write on a candidate job", 'make harness"\n    needs: resolve\n    permissions:\n      contents: read\n',
       'make harness"\n    needs: resolve\n    permissions:\n      contents: read\n      statuses: write\n', "permissions")
mutant("the guard dropped from post", "    needs: [resolve, harness, gate]\n    if: ${{ always() && " + GUARD + " }}\n",
       "    needs: [resolve, harness, gate]\n    if: ${{ always() }}\n", "post does not hold")
mutant("a job named make all", 'name: "gate on demand: make all"', "name: make all", "named")
mutant("an inputs expression inside a run", "gate-on-demand resolve\n", "gate-on-demand resolve ${{ inputs.pull_request }}\n", "expression inside a run")
mutant("a needs expression inside a run", "          if [ \"$(git rev-parse HEAD)\" != \"$TESTED_SHA\" ]; then",
       "          if [ \"$(git rev-parse HEAD)\" != \"${{ needs.resolve.outputs.sha }}\" ]; then", "expression inside a run")
mutant("id-token on a job", "      pull-requests: read\n    runs-on", "      pull-requests: read\n      id-token: write\n    runs-on", "id-token")
mutant("the SHA check made inert", 'if [ "$(git rev-parse HEAD)" != "$TESTED_SHA" ]; then', "if false; then", "SHA check")
mutant("an unpinned checkout", PINNED_CHECKOUT, "actions/checkout@v7", "without a full SHA")
mutant("the guard dropped from resolve", "    if: ${{ " + GUARD + " }}\n", "", "holds no guard")

print("the trust boundary, one refused mutant each, on the unsharded render and on a sharded one")
SHARDED_PATH = FX / "configs" / "gate-proofs-all-shards.json"
SHARDED_CONFIG = render.load_config(str(SHARDED_PATH))
SHARDED = render_with(SHARDED_PATH)
check(bool(SHARDED_CONFIG["shards"]) and not problems(SHARDED, SHARDED_CONFIG), "the unmutated sharded render holds every rule (control)")
SHAPES = (("unsharded", BASE, BASE_CONFIG), ("sharded", SHARDED, SHARDED_CONFIG))


def both(label, old, new, expect):
    """One mutant on each shape: refused on both, so the rule is not an accident of one render."""
    for shape, text, config in SHAPES:
        mutant("%s (%s)" % (label, shape), old, new, expect, text, config)


CHECK_BLOCK = """      - name: Check out exactly the tested commit
        run: |
          if [ "$(git rev-parse HEAD)" != "$TESTED_SHA" ]; then
            echo "checked out $(git rev-parse HEAD), not the tested commit $TESTED_SHA" >&2
            exit 1
          fi
        env:
          TESTED_SHA: ${{ needs.resolve.outputs.sha }}
"""


def check_before_toolchain(text):
    """The gate job's check back at its old place, right after the checkout and before the readiness step."""
    head, _, tail = text.partition("      - id: targets\n")
    moved = tail.replace(CHECK_BLOCK, "", 1)
    return head + CHECK_BLOCK + "      - id: targets\n" + moved


for shape_name, shape_path in (("unsharded", BASE_PATH), ("sharded", SHARDED_PATH)):
    shape_config, shape_text = render.load_config(str(shape_path)), render_with(shape_path)
    early = check_before_toolchain(shape_text)
    check(early != shape_text, "the check-before-toolchain mutant changes the %s render" % shape_name)
    found = problems(early, shape_config)
    check(any("SHA check" in f for f in found), "a gate job whose check precedes the toolchain slot is refused (%s): %s" % (shape_name, "; ".join(found) or "passed"))

REFLESS = {"version": 3, "toolchain": {"profiles": {"base": [{"name": "Full history", "uses": "actions/checkout", "sha": "3d3c42e5aac5ba805825da76410c181273ba90b1", "tag": "v7.0.1", "with": {"fetch-depth": "0"}}]}}}
with tempfile.TemporaryDirectory() as tmp:
    for shape_name, shards in (("unsharded", None), ("sharded", json.loads((SHARDED_PATH).read_text())["shards"])):
        cfg = json.loads(json.dumps(REFLESS))
        if shards:
            cfg = json.loads(SHARDED_PATH.read_text())
            cfg.setdefault("toolchain", {}).setdefault("profiles", {})["base"] = REFLESS["toolchain"]["profiles"]["base"]
        cfg_path = Path(tmp) / (shape_name + ".json")
        cfg_path.write_text(json.dumps(cfg))
        text = render_with(cfg_path)
        jobs = yaml.safe_load(text)["jobs"]
        check(("gate-shard" in jobs) == bool(shards), "the ref-less profile fixture renders the %s shape" % shape_name)
        gate_steps = steps(jobs["gate-shard" if shards else "gate"])
        names = [s.get("name") for s in gate_steps]
        slot = names.index("Full history")
        verify = names.index("Check out exactly the tested commit")
        check(verify > slot, "a ref-less checkout profile step renders before the check on the %s shape" % shape_name)

HARNESS_NEEDS = 'make harness"\n    needs: resolve\n'
POST_TESTED_SHA = "          TESTED_SHA: ${{ needs.resolve.outputs.sha }}\n          PR_NUMBER:"
both("a: post takes its SHA from a candidate job", POST_TESTED_SHA, "          TESTED_SHA: ${{ needs.gate.outputs.sha }}\n          PR_NUMBER:", "post env")
both("a: post takes a result from a candidate job", "MAKE_ALL_RESULT: ${{ needs.gate.result }}", "MAKE_ALL_RESULT: ${{ needs.gate.outputs.result }}", "post env")
both("a: post's harness result hardcoded", "HARNESS_RESULT: ${{ needs.harness.result }}", "HARNESS_RESULT: success", "post env")
both("b: the checkout of resolve takes a ref", "          persist-credentials: false\n          sparse-checkout: |\n",
     "          ref: refs/pull/1/head\n          persist-credentials: false\n          sparse-checkout: |\n", "resolve checkout takes a ref")
both("b: the checkout of post takes a ref", "          sparse-checkout: .github/scripts\n",
     "          ref: ${{ needs.resolve.outputs.sha }}\n          sparse-checkout: .github/scripts\n", "post checkout takes a ref")
both("b: a later candidate checkout at another ref", HARNESS_RUN,
     "      - uses: " + PINNED_CHECKOUT + " # v7.0.1\n        with:\n          ref: refs/heads/main\n          persist-credentials: false\n" + HARNESS_RUN,
     "checkout ref is not the resolved sha")
EXIT_FAIL = "            exit 1\n          fi\n        env:\n          SHARDS_RESULT"
mutant("c: the aggregator tests = failure, not != success (sharded)", 'if [ "$SHARDS_RESULT" != success ]; then', 'if [ "$SHARDS_RESULT" = failure ]; then', "aggregator", SHARDED, SHARDED_CONFIG)
mutant("c: the aggregator exits 0 (sharded)", EXIT_FAIL, EXIT_FAIL.replace("exit 1", "exit 0"), "aggregator", SHARDED, SHARDED_CONFIG)
both("d: a candidate job declares outputs", HARNESS_NEEDS, HARNESS_NEEDS + "    outputs:\n      sha: ${{ steps.x.outputs.sha }}\n", "declares outputs")
both("d: a candidate job continues on error", HARNESS_NEEDS, HARNESS_NEEDS + "    continue-on-error: true\n", "continue-on-error")
both("d: a candidate step continues on error", HARNESS_RUN, HARNESS_RUN + "        continue-on-error: true\n", "step with continue-on-error")
both("d: a candidate job carries env", HARNESS_NEEDS, HARNESS_NEEDS + "    env:\n      X: y\n", "declares env")
both("d: a candidate job carries defaults", HARNESS_NEEDS, HARNESS_NEEDS + "    defaults:\n      run:\n        shell: bash\n", "declares defaults")
LEG_NEEDS = 'gate-shard (${{ matrix.shard }})"\n    needs: resolve\n'
mutant("d: a gate-shard leg declares outputs (sharded)", LEG_NEEDS, LEG_NEEDS + "    outputs:\n      x: y\n", "declares outputs", SHARDED, SHARDED_CONFIG)
mutant("d: the aggregator declares outputs (sharded)", "    needs: gate-shard\n", "    needs: gate-shard\n    outputs:\n      x: y\n", "declares outputs", SHARDED, SHARDED_CONFIG)
mutant("d: the aggregator continues on error (sharded)", "    needs: gate-shard\n", "    needs: gate-shard\n    continue-on-error: true\n", "continue-on-error", SHARDED, SHARDED_CONFIG)
both("e: a third-party cache action", HARNESS_RUN, "      - uses: acme/fast-cache@3d3c42e5aac5ba805825da76410c181273ba90b1 # v1\n" + HARNESS_RUN, "cache or artifact")
both("e: a third-party artifact action", HARNESS_RUN, "      - uses: acme/share-Artifacts@3d3c42e5aac5ba805825da76410c181273ba90b1 # v1\n" + HARNESS_RUN, "cache or artifact")
both("f: always() on a candidate job", HARNESS_NEEDS, HARNESS_NEEDS + "    if: ${{ always() }}\n", "holds no guard")
both("f: failure() on a candidate job", HARNESS_NEEDS, HARNESS_NEEDS + "    if: ${{ failure() || cancelled() }}\n", "holds no guard")
mutant("f: always() on a gate-shard leg (sharded)", LEG_NEEDS, LEG_NEEDS + "    if: always()\n", "holds no guard", SHARDED, SHARDED_CONFIG)

print("the accepted packages token (release_tags.on_demand_packages_token), on the granted renders")
GRANTED = (("unsharded", "on-demand-token"), ("sharded, shared gate profile", "on-demand-token-shards"),
           ("sharded, named profile", "on-demand-token-shards-profile"))
GRANT_TEXT = {}
for label, name in GRANTED:
    path = FX / "configs" / (name + ".json")
    config, text = render.load_config(str(path)), render_with(path)
    GRANT_TEXT[name] = (text, config)
    gjobs = yaml.safe_load(text)["jobs"]
    gate_id = "gate-shard" if config["shards"] else "gate"
    check(granted_of(config) and not problems(text, config), "%s: the granted render holds every rule (must remain allowed): %s" % (label, "; ".join(problems(text, config))))
    check(gjobs[gate_id]["permissions"] == GRANTED_PERMS and [j for j, v in gjobs.items() if "packages" in (v.get("permissions") or {})] == [gate_id],
          "%s: only %s holds packages: read" % (label, gate_id))
    holders = [st for j in gjobs.values() for st in j.get("steps", []) if "env" in st and "GITHUB_PACKAGES_TOKEN" in st["env"]]
    check(len(holders) == 1 and holders[0]["env"] == TOKEN_ENV, "%s: one step holds the env, GITHUB_PACKAGES_TOKEN: secrets.GITHUB_TOKEN" % label)
    check("not_ready=\"" not in text and "not_ready=\n" in text and "make -s gate-ready" in text,
          "%s: the readiness step keeps its not_ready initialisation and its gate-ready capture, and has no packages refusal line" % label)
    check(text.count("secrets.") == 1 and "github.token" not in "".join(json.dumps(j) for k, j in gjobs.items() if k not in ("resolve", "post")),
          "%s: exactly one secrets reference, no github.token on a candidate job" % label)
leg_text, leg_config = GRANT_TEXT["on-demand-token-shards-profile"]
check(len(leg_config["shard_profiles"]) > 0 and not any(st.get("packages_token") for st in leg_config["profiles"]["gate"]) and any(st.get("packages_token") for st in leg_config["profiles"]["node"]),
      "the named-profile fixture holds the packages_token step in a named profile, not in gate")
check(yaml.safe_load(leg_text)["jobs"]["gate-shard"]["permissions"] == GRANTED_PERMS,
      "every leg holds packages: read, a leg whose profile holds no packages_token step included")
for name in ("packages", "packages-shards"):
    text = render_with(FX / "configs" / (name + ".json"))
    check(PACKAGES_LINE in text and "packages:" not in text and "secrets." not in text,
          "%s: no key: the not_ready= packages line stays, no permission, no env (must remain refused at run time)" % name)

print("the granted render, one refused mutant each, on the unsharded render and on a sharded one")
G_BASE, G_BASE_CONFIG = GRANT_TEXT["on-demand-token"]
G_SHARD, G_SHARD_CONFIG = GRANT_TEXT["on-demand-token-shards"]
G_SHAPES = (("unsharded", G_BASE, G_BASE_CONFIG), ("sharded", G_SHARD, G_SHARD_CONFIG))


def granted_both(label, old, new, expect, only=None):
    for shape, text, config in G_SHAPES:
        if only in (None, shape):
            mutant("%s (%s)" % (label, shape), old, new, expect, text, config)


PERM_GRANT = "      contents: read\n      packages: read\n"
ENV_BLOCK = "        env:\n          GITHUB_PACKAGES_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n"
granted_both("packages: write", "      packages: read\n", "      packages: write\n", "permissions")
granted_both("the grant without the step", ENV_BLOCK, "", "exactly one step")
granted_both("the step without the grant", PERM_GRANT, "      contents: read\n", "permissions")
granted_both("a second step holding the env", HARNESS_RUN, HARNESS_RUN + ENV_BLOCK, "exactly one step")
granted_both("another env key beside it", ENV_BLOCK, ENV_BLOCK + "          OTHER: value\n", "exactly one step")
granted_both("another secret", ENV_BLOCK, ENV_BLOCK + "          OTHER: ${{ secrets.OTHER }}\n", "secrets")
granted_both("github.token on a candidate step", HARNESS_RUN, HARNESS_RUN + "        env:\n          X: ${{ github.token }}\n", "github.token")
granted_both("id-token on the gate job", PERM_GRANT, PERM_GRANT + "      id-token: write\n", "id-token")
granted_both("packages: read on harness", 'make harness"\n    needs: resolve\n    permissions:\n      contents: read\n',
             'make harness"\n    needs: resolve\n    permissions:\n      contents: read\n      packages: read\n', "holds packages permission")
granted_both("packages: read on resolve", "      pull-requests: read\n    runs-on", "      pull-requests: read\n      packages: read\n    runs-on", "permissions")
granted_both("packages: read on post", "      statuses: write\n", "      statuses: write\n      packages: read\n", "permissions")
granted_both("the env on a harness step", HARNESS_RUN, HARNESS_RUN + ENV_BLOCK, "secrets")
MOVE_AT = '        run: echo "SKELETON_HARNESS_JOB=1" >> "$GITHUB_ENV"\n'
for shape, text, config in G_SHAPES:
    moved = text.replace(ENV_BLOCK, "", 1).replace(MOVE_AT, MOVE_AT + ENV_BLOCK, 1)
    found = problems(moved, config)
    check(moved != text and any("configured packages_token step" in f for f in found),
          "the env moved to another step of the gate job is refused (%s): %s" % (shape, "; ".join(found) or "passed"))
mutant("packages: read on the aggregator (sharded)", "    needs: gate-shard\n", "    needs: gate-shard\n    permissions:\n      packages: read\n",
       "aggregator holds a permission", G_SHARD, G_SHARD_CONFIG)
granted_both("a status function beside the guard on harness", HARNESS_NEEDS,
             HARNESS_NEEDS + "    if: ${{ always() && " + GUARD + " }}\n", "status function")
mutant("a status function beside the guard on a gate-shard leg (sharded)", LEG_NEEDS,
       LEG_NEEDS + "    if: ${{ always() && " + GUARD + " }}\n", "status function", G_SHARD, G_SHARD_CONFIG)
GATE_NEEDS = 'gate on demand: make all"\n    needs: resolve\n'
mutant("a status function beside the guard on the unsharded gate job", GATE_NEEDS, GATE_NEEDS + "    if: ${{ always() && " + GUARD + " }}\n",
       "status function", G_BASE, G_BASE_CONFIG)
ungranted_gate = BASE.replace('gate on demand: make all"\n    needs: resolve\n    permissions:\n      contents: read\n',
                              'gate on demand: make all"\n    needs: resolve\n    permissions:\n      contents: read\n      packages: read\n', 1)
check(ungranted_gate != BASE and any("packages permission" in f for f in problems(ungranted_gate, BASE_CONFIG)),
      "on the ungranted render, packages: read on the gate job is still refused")

# Two steps share one name and one command and differ only in their working directory: the env belongs to the one the
# config marks, and the same env on its twin is a different step holding the token.
TWIN_PATH = FX / "configs" / "on-demand-token-twin.json"
TWIN_CONFIG, TWIN_TEXT = render.load_config(str(TWIN_PATH)), render_with(TWIN_PATH)
check(granted_of(TWIN_CONFIG) and not problems(TWIN_TEXT, TWIN_CONFIG),
      "two identical-command steps: the unmutated render holds every rule (must remain allowed): %s" % "; ".join(problems(TWIN_TEXT, TWIN_CONFIG)))
TWIN_WEB = '        working-directory: "web"\n'
moved_twin = TWIN_TEXT.replace(ENV_BLOCK, "", 1).replace(TWIN_WEB, TWIN_WEB + ENV_BLOCK, 1)
found = problems(moved_twin, TWIN_CONFIG)
check(moved_twin != TWIN_TEXT and any("configured packages_token step" in f for f in found),
      "the env moved to the other identical-command step is refused: %s" % ("; ".join(found) or "passed"))

# A `run` list may end in an empty line: the renderer writes a blank line, and YAML's `|` reads it back without it.
TRAIL = json.loads((FX / "configs" / "on-demand-token.json").read_text())
TRAIL["toolchain"]["profiles"]["base"][1]["run"].append("")
with tempfile.TemporaryDirectory() as td:
    trail_path = Path(td) / "trail.json"
    trail_path.write_text(json.dumps(TRAIL), encoding="utf-8")
    TRAIL_CONFIG, TRAIL_TEXT = render.load_config(str(trail_path)), render_with(trail_path)
check(TRAIL_CONFIG["profiles"]["base"][1]["run"][-1] == "" and not problems(TRAIL_TEXT, TRAIL_CONFIG),
      "a toolchain step whose run ends with an empty line: the granted render holds every rule (must remain allowed): %s" % "; ".join(problems(TRAIL_TEXT, TRAIL_CONFIG)))

# A renderer regression emitting the toolchain block twice must not pass on its first copy.
TOOL_START = '      - name: "pnpm"\n'
TOOL_END = "      - if: steps.targets.outputs.filled == 'true'\n        name: Leave the harness"
t0, t1 = G_BASE.index(TOOL_START), G_BASE.index(TOOL_END)
block = G_BASE[t0:t1]
twice = G_BASE[:t1] + block.replace(ENV_BLOCK, "", 1) + G_BASE[t1:]
found = problems(twice, G_BASE_CONFIG)
check(twice != G_BASE and block in G_BASE and any("configured packages_token step" in f for f in found),
      "the toolchain block emitted twice, token on the first copy only, is refused: %s" % ("; ".join(found) or "passed"))

print("a status function in any letter case beside the guard is refused")
for fn in ("Always()", "ALWAYS()", "aLwAyS ()"):
    granted_both("%s beside the guard on harness" % fn, HARNESS_NEEDS, HARNESS_NEEDS + "    if: ${{ %s && %s }}\n" % (fn, GUARD), "status function")
    mutant("%s beside the guard on the unsharded gate job" % fn, GATE_NEEDS, GATE_NEEDS + "    if: ${{ %s && %s }}\n" % (fn, GUARD), "status function", G_BASE, G_BASE_CONFIG)

print("the sharded legs check the candidate's targets against the default branch's shards")
COVER_UNION_LINE = re.search(r"SHARD_TARGETS: .*", SHARDED).group(0)
check(SHARDED.count(COVER_UNION_LINE) == 1, "the union %r is rendered once, in the one leg definition" % shard_union(SHARDED_CONFIG))
check(COVER_ENV not in BASE, "the unsharded render carries no coverage step: it runs make all, the candidate's whole PARALLEL (must remain allowed)")
COVER_STEP = re.search(r"      - if: [^\n]*\n        name: [^\n]*\n        env:\n          SHARD_TARGETS: [^\n]*\n        run: \|\n(?:          [^\n]*\n)+", SHARDED)
check(COVER_STEP is not None, "the sharded render's coverage step is found for the mutants")
if COVER_STEP:
    mutant("the coverage step removed (sharded)", COVER_STEP.group(0), "", "no single step comparing", SHARDED, SHARDED_CONFIG)
    mutant("a wrong union in the coverage step (sharded)", COVER_UNION_LINE, 'SHARD_TARGETS: "lint"', "union is not every shard's targets", SHARDED, SHARDED_CONFIG)
UNSHARDED_RUN = "      - if: %s\n        run: make all\n" % READY
mutant("a coverage step on the unsharded gate job", UNSHARDED_RUN, "      - env:\n          SHARD_TARGETS: lint\n        run: echo\n" + UNSHARDED_RUN, "carries the shard coverage step", BASE, BASE_CONFIG)

print("the coverage step's run body, executed under bash -e against a stub gate-targets")
# The stub writes the lines STUB_TARGETS names (as skeleton.mk's gate-targets does: printf '%s\n' $(PARALLEL), to the
# file SKELETON_GATE_OUT names), or fails first when STUB_FAIL is set.
STUB_MAKEFILE = (".PHONY: gate-targets\ngate-targets:\n\t@test -z \"$$STUB_FAIL\" || { echo gate-targets failed >&2; exit 1; }\n"
                 "\t@printf '%s\\n' $$STUB_TARGETS > \"$$SKELETON_GATE_OUT\"\n")


def cover_run_body(text):
    """The `run` of the one step of the first gate-shard leg that carries SHARD_TARGETS in its env."""
    leg = yaml.safe_load(text)["jobs"]["gate-shard"]["steps"]
    return [st for st in leg if COVER_ENV in (st.get("env") or {})][0]["run"]


def run_cover(body, shard_targets, stub_targets, fail=False):
    """Execute `body` as GitHub does (bash -e) in a scratch directory: (exit code, combined output)."""
    with tempfile.TemporaryDirectory() as work:
        Path(work, "Makefile").write_text(STUB_MAKEFILE)
        env = {"PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin", "RUNNER_TEMP": work,
               "SHARD_TARGETS": shard_targets, "STUB_TARGETS": stub_targets, "STUB_FAIL": "1" if fail else ""}
        done = subprocess.run(["bash", "-e", "-c", body], cwd=work, env=env, capture_output=True, text=True)
        return done.returncode, done.stdout + done.stderr


def cover_failures(body):
    """Each case of the coverage rule the `body` gets wrong, as a label."""
    wrong = []
    cases = (("a target added in the candidate", "lint test", "lint test build", False, True),
             ("a target removed in the candidate", "lint test build", "lint test", False, True),
             ("an empty candidate", "lint test", "", False, True),
             ("gate-targets failing", "lint test", "lint test", True, True),
             ("the same set in another order", "lint test build", "build lint test", False, False),
             ("the exact union", "lint test build", "lint test build", False, False),
             ("a duplicate on the candidate's side", "lint test", "lint test lint", False, False),
             ("a duplicate on the union's side", "lint test lint", "lint test", False, False))
    for label, union, candidate, fail, refused in cases:
        code, out = run_cover(body, union, candidate, fail)
        ok = (code != 0) if refused else (code == 0)
        if refused and not fail:
            ok = ok and "::error::" in out and "local gate" in out
        if fail:
            ok = ok and "::error::" not in out  # it stopped before the comparison
        if not ok:
            wrong.append("%s (exit %s)" % (label, code))
    return wrong


cover_body = cover_run_body(SHARDED)
wrong = cover_failures(cover_body)
check(not wrong, "the rendered coverage step refuses a target added or removed or a failing gate-targets and allows another order, the exact union and duplicates%s" % ((": " + "; ".join(wrong)) if wrong else ""))
ALWAYS_EQUAL = cover_body.replace('"$(sort -u "$RUNNER_TEMP/targets")"', '"$(tr " " "\\n" <<<"$SHARD_TARGETS" | sort -u)"')
check(ALWAYS_EQUAL != cover_body, "the always-equal mutant's anchor is in the run body")
mutant_wrong = cover_failures(ALWAYS_EQUAL)
check(len(mutant_wrong) > 0, "a coverage step comparing SHARD_TARGETS with itself fails the executed cases (%s)" % "; ".join(mutant_wrong))
NO_EXIT = cover_body.replace("  exit 1\n", "  true\n")
check(NO_EXIT != cover_body and len(cover_failures(NO_EXIT)) > 0, "a coverage step that no longer exits non-zero on a difference fails the executed cases")

print("the flake check: refused mutants, and its run body executed against a stub make")
FLAKE_STEP_HEAD = "      - if: steps.targets.outputs.filled == 'true'\n        name: Flake check\n"
both("the flake check step dropped", "make flake-check SKELETON_FLAKE_BASE", "echo SKELETON_FLAKE_BASE", "exactly one step")
both("a checkout without the full history", "          persist-credentials: false\n          fetch-depth: 0\n", "          persist-credentials: false\n", "full history")
both("a flake check that cannot fail", 'make flake-check SKELETON_FLAKE_BASE="$(git merge-base', 'make flake-check SKELETON_FLAKE_BASE=HEAD "$(git merge-base', "run or env differs")
both("a flake check that is never skipped on a placeholder", "flake check skipped", "flake check", "run or env differs")
mutant("a flake check on the wrong condition (unsharded)", FLAKE_STEP_HEAD, "      - if: always()\n        name: Flake check\n", "conditioned on")
FIRST_LEG = " && matrix.shard == '%s'\n        name: Flake check\n" % SHARDED_CONFIG["shards"][0][0]
mutant("a flake check on every leg (sharded)", FIRST_LEG, "\n        name: Flake check\n", "conditioned on", SHARDED, SHARDED_CONFIG)
FLAKE_STUB = (".PHONY: flake-ready flake-check\nflake-ready:\n\t@test -z \"$$STUB_NOT_READY\" || { echo \"$$STUB_NOT_READY\" >&2; exit 1; }\n"
              "flake-check:\n\t@echo \"base=$$SKELETON_FLAKE_BASE\" >> flake.log; test -z \"$$STUB_FLAKY\"\n")


def run_flake(body, **stub):
    """Execute the flake step's run as GitHub does (bash -e) in a scratch repository whose origin/main is its first
    commit: (exit code, output, the lines flake-check logged, that first commit)."""
    with tempfile.TemporaryDirectory() as work:
        Path(work, "Makefile").write_text(FLAKE_STUB)
        git = ["git", "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"]
        subprocess.run(git + ["init", "-q"], cwd=work, check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "base"], cwd=work, check=True)
        first = subprocess.run(["git", "rev-parse", "HEAD"], cwd=work, capture_output=True, text=True, check=True).stdout.strip()
        subprocess.run(["git", "update-ref", "refs/remotes/origin/main", first], cwd=work, check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "head"], cwd=work, check=True)
        env = {"PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin", "DEFAULT_BRANCH": "main", **stub}
        done = subprocess.run(["bash", "-e", "-c", body], cwd=work, env=env, capture_output=True, text=True)
        log = Path(work, "flake.log")
        return done.returncode, done.stdout + done.stderr, (log.read_text().splitlines() if log.exists() else []), first


flake_body = [st for st in yaml.safe_load(BASE)["jobs"]["gate"]["steps"] if "make flake-check" in str(st.get("run", ""))][0]["run"]
code, out_text, log, first = run_flake(flake_body)
check(code == 0 and log == ["base=" + first], "a ready flake check runs once against the merge-base with origin/<default branch> and passes (must remain allowed)")
code, out_text, log, _ = run_flake(flake_body, STUB_FLAKY="1")
check(code != 0 and len(log) == 1, "a flake check that fails fails the step, so the job post waits on is not success")
code, out_text, log, _ = run_flake(flake_body, STUB_NOT_READY="flake check not ready: placeholder")
check(code == 0 and log == [] and "flake check skipped" in out_text, "a flake-ready that refuses skips the flake check with a notice and passes the step (never a failure)")

print("release_tags.skip_on_demand_flake_check: the on-demand run says it ran no flake check")
OPTOUTS = (("unsharded", "on-demand-no-flake", "release-tags-tags-only"), ("sharded", "on-demand-no-flake-shards", "release-tags-tags-only-shards"))
for label, name, twin in OPTOUTS:
    path, twin_path = FX / "configs" / (name + ".json"), FX / "configs" / (twin + ".json")
    config, text, twin_text = render.load_config(str(path)), render_with(path), render_with(twin_path)
    gate_id = "gate-shard" if config["shards"] else "gate"
    gate_steps = yaml.safe_load(text)["jobs"][gate_id]["steps"]
    check(opted_out_of(config) and not problems(text, config), "%s: the opted-out render holds every rule: %s" % (label, "; ".join(problems(text, config))))
    check(not any("flake-check" in str(s.get("run", "")) for s in gate_steps), "%s: no step runs make flake-check" % label)
    check(not any(st.get("name") == "Flake check" for st in gate_steps) and [st.get("name") for st in gate_steps if OPTOUT_NOTICE in str(st.get("run", ""))] == ["Flake check not run"],
          "%s: no step is named exactly `Flake check`; the notice step is `Flake check not run`" % label)
    check(text.count(OPTOUT_NOTICE) == 1 and "fetch-depth" not in text, "%s: the notice is said once and the checkout is not deepened" % label)
    check(not opted_out_of(render.load_config(str(twin_path))) and "Flake check" in twin_text and "fetch-depth: 0" in twin_text and OPTOUT_NOTICE not in twin_text,
          "%s: the same project without the key still runs the flake check on a full-history checkout (must remain allowed)" % label)
    check(text.replace(OPTOUT_NOTICE, "").count("make all" if not config["shards"] else "make gate-shard") == twin_text.count("make all" if not config["shards"] else "make gate-shard"),
          "%s: the gate run itself is untouched" % label)
    with tempfile.TemporaryDirectory() as tmp:
        explicit = json.loads(twin_path.read_text())
        explicit["release_tags"]["skip_on_demand_flake_check"] = False
        explicit_path = Path(tmp) / "explicit.json"
        explicit_path.write_text(json.dumps(explicit))
        check(render_with(explicit_path) == twin_text, "%s: an explicit false renders byte-for-byte what an absent key renders (must remain allowed)" % label)
    if config["shards"]:
        first = config["shards"][0][0]
        check(("matrix.shard == '%s'" % first) in twin_text and twin_text.count("name: Flake check\n") == 1, "sharded, no key: the flake step is still on the first leg alone (must remain allowed)")
shape = OPTOUTS[0]
both_text = render_with(FX / "configs" / (shape[1] + ".json"))
both_config = render.load_config(str(FX / "configs" / (shape[1] + ".json")))
for label, old, new, want in (
        ("the notice dropped", OPTOUT_NOTICE, "nothing to say", "exactly one step"),
        ("a flake check kept beside the opt-out", "      - if: steps.targets.outputs.filled == 'true'\n        name: Flake check not run\n",
         "      - if: steps.targets.outputs.filled == 'true'\n        run: make flake-check\n      - if: steps.targets.outputs.filled == 'true'\n        name: Flake check not run\n", "runs the flake check"),
        ("a full-history checkout kept", "          persist-credentials: false\n      - id: targets", "          persist-credentials: false\n          fetch-depth: 0\n      - id: targets", "full history")):
    mutated = both_text.replace(old, new, 1)
    found = problems(mutated, both_config)
    check(mutated != both_text and any(want in f for f in found), "opt-out mutant, %s, is refused (%s)" % (label, "; ".join(found) or "passed"))

print("without the key, the render is the bytes the workflow had before it existed (goldens rendered by the previous commit's renderer)")
for name in ("release-tags-tags-only", "release-tags-tags-only-shards", "on-demand-token", "on-demand-token-shards"):
    golden = (FX / "expected-on-demand" / (name + ".yml")).read_text(encoding="utf-8")
    check(render_with(FX / "configs" / (name + ".json")) == golden, "%s: the render equals its golden byte for byte (must remain allowed)" % name)

print("the pins this file copies")
check(PINNED_CHECKOUT in TEMPLATE_TEXT, "the template pins the checkout of gate.yml's template")
gate_ruff, demand_ruff = RUFF_PIN.findall(GATE_TEXT), RUFF_PIN.findall(TEMPLATE_TEXT)
check(len(gate_ruff) == 1 and demand_ruff == gate_ruff, "the ruff pin of the harness job equals gate.yml's template's (%s, %s)" % (demand_ruff, gate_ruff))

print("the checked-in copy and the banner")
checked_in = (ROOT / REL).read_text(encoding="utf-8")
project = ROOT / ".skeleton/project.json"
check(checked_in == render_with(project), "%s equals its render from this repository's .skeleton/project.json" % REL)
check(checked_in.split("\n")[0].startswith("# Generated by .skeleton/render"), "the checked-in copy's first line is the banner")
check(render_with(BASE_PATH).split("\n")[0] == TEMPLATE_TEXT.split("\n")[0], "a render's first line is the template's")

print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
