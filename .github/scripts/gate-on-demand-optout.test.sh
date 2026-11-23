#!/usr/bin/env bash
# release_tags.skip_on_demand_flake_check in .github/workflows/gate-on-demand.yml, beside gate-on-demand-workflow.test.sh
# (which holds every other rule of that workflow, the opted-out renders included): with the key the flake step is one
# notice and the checkout keeps its full history; without it, or with an explicit false, the render is the bytes the
# workflow had before the key existed (goldens in .skeleton/render-fixtures/expected-on-demand, rendered by the
# renderer of the commit before the key). Hermetic: nothing here runs a job.
# Run: bash .github/scripts/gate-on-demand-optout.test.sh   (needs PyYAML and python3; exit 2 without)
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
(cd / && python3 -c 'import yaml') 2>/dev/null || { echo "gate-on-demand-optout.test.sh: PyYAML is missing: pip install pyyaml" >&2; exit 2; }
# From /, never the checkout: a yaml.py at a pull request's root must not stand in for PyYAML.
cd / && exec python3 - "$ROOT" <<'PY'
import importlib.machinery
import importlib.util
import json
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(sys.argv[1])
FX = ROOT / ".skeleton/render-fixtures"
REL = ".github/workflows/gate-on-demand.yml"
READY = "steps.targets.outputs.filled == 'true'"
NOTICE = "flake check not run on demand: release_tags.skip_on_demand_flake_check (.skeleton/project.json); the local gate runs it"
FLAKE_NAMES = ("Flake check", "Flake check not run")
OPTOUTS = (("unsharded", "on-demand-no-flake", "release-tags-tags-only"),
           ("sharded", "on-demand-no-flake-shards", "release-tags-tags-only-shards"))
passed = failed = 0


def check(ok, label):
    global passed, failed
    print(("  ok   " if ok else "  FAIL ") + label)
    passed, failed = passed + bool(ok), failed + (not ok)


sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("render", str(ROOT / ".skeleton/render"))
render = importlib.util.module_from_spec(importlib.util.spec_from_loader("render", loader))
loader.exec_module(render)
TEMPLATE_TEXT = (ROOT / ".skeleton/templates" / REL).read_text(encoding="utf-8")


def render_with(path, text=TEMPLATE_TEXT):
    return render.render_text(REL, text, render.load_config(str(path)))


def gate_steps(text):
    jobs = yaml.safe_load(text)["jobs"]
    return jobs["gate-shard" if "gate-shard" in jobs else "gate"]["steps"]


def optout_problems(text, shards):
    """No step runs a test, exactly one step named `Flake check not run` says so on the flake check's condition, and
    the checkout keeps its full history (the project's own targets may read it)."""
    st, out = gate_steps(text), []
    if any("flake-check" in str(s.get("run", "")) or "flake-ready" in str(s.get("run", "")) for s in st):
        out.append("runs the flake check")
    notices = [s for s in st if NOTICE in str(s.get("run", ""))]
    want = READY + (" && matrix.shard == '%s'" % shards[0][0] if shards else "")
    if [s.get("name") for s in notices] != ["Flake check not run"] or any(s.get("name") == "Flake check" for s in st):
        out.append("names a step Flake check, or the notice is not the one `Flake check not run`")
    if len(notices) != 1 or notices[0].get("if") != want:
        out.append("is not announced by one step on the flake check's condition")
    if (st[0].get("with") or {}).get("fetch-depth") != 0:
        out.append("the gate checkout lost its full history")
    return out


def without_flake_step(text):
    doc = yaml.safe_load(text)
    for job in doc["jobs"].values():
        job["steps"] = [s for s in job["steps"] if s.get("name") not in FLAKE_NAMES]
    return doc


print("release_tags.skip_on_demand_flake_check: one notice in the flake step's place, nothing else changes")
for label, name, twin in OPTOUTS:
    path, twin_path = FX / "configs" / (name + ".json"), FX / "configs" / (twin + ".json")
    config, text, twin_text = render.load_config(str(path)), render_with(path), render_with(twin_path)
    found = optout_problems(text, config["shards"])
    check(config["release_tags"]["skip_on_demand_flake_check"] and not found, "%s: the opted-out render holds the opt-out rules: %s" % (label, "; ".join(found)))
    check(text.count(NOTICE) == 1 and text.count("fetch-depth: 0") == twin_text.count("fetch-depth: 0") > 0, "%s: the notice is said once and the checkout depth is the key-off render's" % label)
    check(without_flake_step(text) == without_flake_step(twin_text), "%s: apart from the flake step the render is the key-off render (must remain allowed)" % label)
    check(not render.load_config(str(twin_path))["release_tags"]["skip_on_demand_flake_check"] and "make flake-check" in twin_text and NOTICE not in twin_text,
          "%s: without the key the flake check still runs (must remain allowed)" % label)
    with tempfile.TemporaryDirectory() as tmp:
        explicit = json.loads(twin_path.read_text())
        explicit["release_tags"]["skip_on_demand_flake_check"] = False
        explicit_path = Path(tmp) / "explicit.json"
        explicit_path.write_text(json.dumps(explicit))
        check(render_with(explicit_path) == twin_text, "%s: an explicit false renders byte-for-byte what an absent key renders (must remain allowed)" % label)
    if config["shards"]:
        first = config["shards"][0][0]
        check(("matrix.shard == '%s'" % first) in twin_text and twin_text.count("name: Flake check\n") == 1, "sharded, no key: the flake step is on the first leg alone (must remain allowed)")

print("refused mutants of the opted-out render")
sample, sample_shards = render_with(FX / "configs" / "on-demand-no-flake.json"), None
CHECKOUT_END = "          persist-credentials: false\n          fetch-depth: 0\n      - id: targets"
for label, old, new, want in (
        ("the notice dropped", NOTICE, "nothing to say", "announced"),
        ("a flake check kept beside the opt-out", "        name: Flake check not run\n", "        run: make flake-check\n      - if: " + READY + "\n        name: Flake check not run\n", "runs the flake check"),
        ("the notice named Flake check", "name: Flake check not run", "name: Flake check", "names a step"),
        ("the full history dropped", CHECKOUT_END, "          persist-credentials: false\n      - id: targets", "full history")):
    mutated = sample.replace(old, new, 1)
    found = optout_problems(mutated, sample_shards)
    check(mutated != sample and any(want in f for f in found), "mutant, %s, is refused (%s)" % (label, "; ".join(found) or "passed"))

print("without the key, the render is the bytes the workflow had before it existed")
for name in ("release-tags-tags-only", "release-tags-tags-only-shards", "on-demand-token", "on-demand-token-shards"):
    golden = (FX / "expected-on-demand" / (name + ".yml")).read_text(encoding="utf-8")
    check(render_with(FX / "configs" / (name + ".json")) == golden, "%s: the render equals its golden byte for byte (must remain allowed)" % name)

print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
