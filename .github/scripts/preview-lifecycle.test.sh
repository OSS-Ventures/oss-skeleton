#!/usr/bin/env bash
# Tests for the per-PR preview lifecycle workflow, preview-lifecycle.yml (trusted: teardown on close, nightly sweeper):
#   (a) its structure, each rule with a mutant of the real file that must break it;
#   (b) its jobs' real `run:` text executed offline through preview-harness.py, one scenario per decision,
#       each with a textual mutant of the workflow that must flip the scenario's verdict.
# Hermetic: every stub answers from a fixture, no network; the real file is only read, every mutant and every
# run lives in a temp dir. What this proves is shell-unit behaviour of the workflow text, not live IAM, the real
# APIs or GitHub's scheduling (docs/previews.md, first-apply runbook).
# Run: bash .github/scripts/preview-lifecycle.test.sh   (needs PyYAML, jq and python3; exit 2 without)
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
(cd / && python3 -c 'import yaml') 2>/dev/null || { echo "preview-lifecycle.test.sh: PyYAML is missing: pip install pyyaml" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "preview-lifecycle.test.sh: jq is missing" >&2; exit 2; }
# From /, never the checkout: a yaml.py at a pull request's root must not stand in for PyYAML.
cd / && exec python3 - "$ROOT" <<'PY'
import atexit
import hashlib
import importlib.util
import json
import os
import re
import shutil
import sys
import tempfile
import signal
import threading
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import yaml

ROOT = Path(sys.argv[1])
LIFECYCLE = ROOT / ".github/workflows/preview-lifecycle.yml"
spec = importlib.util.spec_from_file_location("preview_harness", ROOT / ".github/scripts/preview-harness.py")
harness = importlib.util.module_from_spec(spec)
spec.loader.exec_module(harness)

TMP = Path(tempfile.mkdtemp())
atexit.register(shutil.rmtree, TMP, ignore_errors=True)
passed = failed = 0


def check(ok, label):
    global passed, failed
    if ok:
        print("  ok   " + label)
        passed += 1
    else:
        print("  FAIL " + label)
        failed += 1


TEXT = LIFECYCLE.read_text()

# ------------------------------------------------------------------ (a) structure

PIN = re.compile(r"[^@]+@[0-9a-f]{40}")
EXPR = re.compile(r"\$\{\{(.*?)\}\}", re.S)
FORBIDDEN_CMD = re.compile(r"(?<![\w-])(eval|scheduler)(?![\w-])|\bsh -c\b|\bbash -c\b|\bdocker (load|run)\b|\brun jobs\b|\boci-archive:")
STATE_MKTEMP = 'mktemp -d "$RUNNER_TEMP/preview-state.XXXXXX"'
LIB_CHECK = "PREVIEW_LIB_SHA"
LIB_STEP = "Write the shared shell functions"
GH_USE = re.compile(r"(?<![\w-])(gh api|upsert_comment)\b|\$GH_TOKEN")
NEON_USE = re.compile(r"(?<![\w-])(neon_api|neon_branches)\b|\$NEON_API_KEY")
HEAD_REF = re.compile(r"head_sha|head\.sha|head\.ref")
UNTRUSTED_FIELD = re.compile(r"head_branch|display_title|\.title\b|\.body\b|head_commit|head_ref|head\.ref|\.label\b")
NEON_KEY = "PREVIEW_NEON_API_KEY"
REPORT_IF = "!cancelled() && (env.DELETED != '0' || failure())"
ON = {"pull_request_target": {"types": ["closed"]}, "schedule": [{"cron": "17 4 * * *"}], "workflow_dispatch": None}


def norm(s):
    return " ".join(str(s).split())


def walk(x, path=()):
    """Every (path, string) in a parsed YAML value, keys included."""
    if isinstance(x, str):
        yield path, x
    elif isinstance(x, dict):
        for k, v in x.items():
            yield from walk(str(k), path + (str(k),))
            yield from walk(v, path + (k,))
    elif isinstance(x, list):
        for i, v in enumerate(x):
            yield from walk(v, path + (i,))


def steps_of(job):
    return [s for s in (job or {}).get("steps") or [] if isinstance(s, dict)]


def load_text(text):
    return yaml.safe_load(text) or {}


def problems(text):
    wf = load_text(text)
    bad = set()
    jobs = wf.get("jobs") or {}
    on = wf.get("on", wf.get(True))
    if on != ON:
        bad.add("on")
    if re.search(r"labeled", json.dumps(on)):
        bad.add("label-trigger")
    if wf.get("permissions") != {}:
        bad.add("top-perms")
    if (wf.get("defaults") or {}).get("run", {}).get("shell") != "bash":
        bad.add("shell")
    if set(jobs) != {"targets", "teardown"}:
        bad.add("jobs")
    targets, td = jobs.get("targets") or {}, jobs.get("teardown") or {}
    tif = norm(targets.get("if", ""))
    if "vars.PREVIEW_ENABLED == 'true'" not in tif or "default_branch" not in tif:
        bad.add("targets-if")
    if (targets.get("permissions") != {"contents": "read", "pull-requests": "read", "id-token": "write"}
            or targets.get("environment") != "preview"):
        bad.add("targets-job")
    if td.get("needs") != "targets" or norm(td.get("if", "")) != "needs.targets.outputs.prs != '[]'":
        bad.add("teardown-if")
    if (td.get("environment") != "preview" or td.get("timeout-minutes") != 15
            or td.get("permissions") != {"contents": "read", "id-token": "write", "pull-requests": "write"}):
        bad.add("teardown-job")
    strat = td.get("strategy") or {}
    if strat.get("fail-fast") is not False or "fromJSON(needs.targets.outputs.prs)" not in str((strat.get("matrix") or {}).get("pr")):
        bad.add("teardown-matrix")
    conc = td.get("concurrency") or {}
    if (EXPR.sub("7", str(conc.get("group", ""))).lower() != "preview-7" or conc.get("queue") != "max"
            or "cancel-in-progress" in conc or "matrix.pr" not in str(conc.get("group"))):
        bad.add("teardown-lock")
    if "concurrency" in targets or "concurrency" in wf:
        bad.add("teardown-lock")
    for name, j in jobs.items():
        if "GH_TOKEN" in (j.get("env") or {}) or NEON_KEY in json.dumps(j.get("env") or {}):
            bad.add("scope")
        if isinstance(j.get("permissions"), dict) and "id-token" in j["permissions"] and name not in ("targets", "teardown"):
            bad.add("id-token-job")
        for s in steps_of(j):
            run = str(s.get("run", ""))
            if "${{" in run:
                bad.add("run-expr")
            if FORBIDDEN_CMD.search(run):
                bad.add("forbidden-cmd")
            uses = str(s.get("uses", ""))
            if uses.startswith("./"):
                bad.add("local-uses")
            if uses and not uses.startswith("./") and not PIN.fullmatch(uses):
                bad.add("pin")
            if uses.startswith("actions/checkout@"):
                w = s.get("with") or {}
                if w.get("persist-credentials") is not False:
                    bad.add("persist")
                if w.get("ref") != "${{ github.sha }}":
                    bad.add("trusted-checkout")
                if w.get("sparse-checkout-cone-mode") is not False or ".skeleton/project.json" not in str(w.get("sparse-checkout", "")):
                    bad.add("trusted-checkout")
            if "continue-on-error" in s:
                bad.add("continue-on-error")
            if any(HEAD_REF.search(t) for _, t in walk(s.get("with") or {})):
                bad.add("with-head")
            has_token, has_key = "GH_TOKEN" in (s.get("env") or {}), NEON_KEY in json.dumps(s.get("env") or {})
            if s.get("name") != LIB_STEP and (bool(GH_USE.search(run)) != has_token or bool(NEON_USE.search(run)) != has_key):
                bad.add("scope")
            if "source " in run:
                src = run.index("source ")
                if LIB_CHECK not in run[:src] or 'source "$lib"' not in run or "preview-lib.sh" in run:
                    bad.add("lib-verify")
            if "RUNNER_TEMP" in run.replace(STATE_MKTEMP, ""):
                bad.add("fixed-temp-path")
            if "label" in str(s.get("if", "")).lower():
                bad.add("label-in-if")
        if "continue-on-error" in j:
            bad.add("continue-on-error")
    if "label" in norm(td.get("if", "")).lower():
        bad.add("label-in-if")
    for path, text in walk(wf):
        if NEON_KEY in text:
            ok_place = (len(path) == 6 and path[0] == "jobs" and path[2] == "steps" and path[4] == "env"
                        and (jobs.get(path[1]) or {}).get("environment") == "preview")
            if not ok_place:
                bad.add("neon-key-scope")
    expr_text = [e for _, t in walk(wf) for e in EXPR.findall(t)]
    if any(UNTRUSTED_FIELD.search(e) for e in expr_text):
        bad.add("untrusted-field")
    secrets = {m.lower() for e in expr_text for m in re.findall(r"secrets\.([\w-]+)", e, re.I)}
    if secrets - {NEON_KEY.lower()} or re.search(r"secrets\b(?!\.)", " ".join(expr_text)):
        bad.add("secret-use")
    tsteps = steps_of(td)
    names = [s.get("name") for s in tsteps]
    if sum("run services delete" in str(s.get("run", "")) for s in tsteps) != 1 or sum("neon_api DELETE" in str(s.get("run", "")) for s in tsteps) != 1:
        bad.add("one-aggregated-step")
    agg = [s for s in tsteps if "run services delete" in str(s.get("run", ""))]
    if agg and ("neon_api DELETE" not in str(agg[0].get("run")) or agg[0].get("if") != "env.GO == 'true'"):
        bad.add("one-aggregated-step")
    after = False
    for s in tsteps:
        if after and s.get("name") not in ("Comment the result", "Comment the cancellation") and "env.GO == 'true'" not in str(s.get("if", "")):
            bad.add("go-guard")
        if s.get("name") == "Re-read the pull request":
            after = True
    report = [s for s in tsteps if s.get("name") == "Comment the result"]
    cancel = [s for s in tsteps if s.get("name") == "Comment the cancellation"]
    if not report or norm(report[0].get("if", "")) != REPORT_IF:
        bad.add("report-if")
    if not cancel or "cancelled()" not in str(cancel[0].get("if", "")) or "!cancelled" in str(cancel[0].get("if", "")):
        bad.add("cancel-if")
    if "Re-read the pull request" not in names:
        bad.add("go-guard")
    for j in jobs.values():
        if not any(str(s.get("uses", "")).startswith("google-github-actions/auth@") for s in steps_of(j)):
            bad.add("auth")
    return bad


def mutate(text, pairs):
    for old, new, *count in pairs:
        assert old in text, "mutant anchor is gone: " + old[:70]
        text = text.replace(old, new, *(count or [1]))
    return text


def structural(label, pairs, code):
    got = problems(mutate(TEXT, pairs))
    check(code in got, "%s: mutant breaks %s" % (label, code))


print("== structure: the real file")
check(problems(TEXT) == set(), "preview-lifecycle.yml satisfies every structural rule (%s)" % sorted(problems(TEXT)))

print("== structure: mutants")
LIB_VERIFY_LINE = ('          [ "$(python3 -I -c \'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())\' "$lib")" = "$PREVIEW_LIB_SHA" ]'
                   ' || { echo "::error::the shared shell functions changed after they were written" >&2; exit 1; }\n')
AUTH = "uses: google-github-actions/auth@7c6bc770dae815cd3e89ee6cdf493a5fab2cc093 # v3.0.0"
GCLOUD = "uses: google-github-actions/setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1"
for label, pairs, code in [
    ("trigger labeled added", [("types: [closed]", "types: [closed, labeled]")], "label-trigger"),
    ("trigger unlabeled added", [("types: [closed]", "types: [closed, unlabeled]")], "label-trigger"),
    ("trigger closed widened", [("types: [closed]", "types: [closed, reopened]")], "on"),
    ("cron changed", [("'17 4 * * *'", "'*/5 * * * *'")], "on"),
    ("dispatch dropped", [("  workflow_dispatch:\n", "")], "on"),
    ("workflow-level permissions", [("permissions: {}\n\ndefaults", "permissions:\n  contents: read\n\ndefaults")], "top-perms"),
    ("targets if drops the enable switch", [("      vars.PREVIEW_ENABLED == 'true'\n      && ", "      ")], "targets-if"),
    ("targets if drops the default-branch ref", [("\n      && github.ref == format('refs/heads/{0}', github.event.repository.default_branch)", "")], "targets-if"),
    ("targets writes pull requests", [("      pull-requests: read\n", "      pull-requests: write\n")], "targets-job"),
    ("targets without an environment", [("    environment: preview\n    timeout-minutes: 15\n    permissions:\n      contents: read\n      pull-requests: read", "    timeout-minutes: 15\n    permissions:\n      contents: read\n      pull-requests: read")], "targets-job"),
    ("teardown if drops the empty check", [("    if: needs.targets.outputs.prs != '[]'\n", "")], "teardown-if"),
    ("teardown timeout", [("timeout-minutes: 15\n    permissions:\n      contents: read\n      id-token: write", "timeout-minutes: 60\n    permissions:\n      contents: read\n      id-token: write")], "teardown-job"),
    ("teardown writes contents", [("      contents: read\n      id-token: write\n      pull-requests: write", "      contents: write\n      id-token: write\n      pull-requests: write")], "teardown-job"),
    ("teardown without an environment", [("    environment: preview\n    timeout-minutes: 15\n    permissions:\n      contents: read\n      id-token: write", "    timeout-minutes: 15\n    permissions:\n      contents: read\n      id-token: write")], "teardown-job"),
    ("teardown matrix fails fast", [("      fail-fast: false\n", "")], "teardown-matrix"),
    ("teardown lock cancels", [("      queue: max\n", "      queue: max\n      cancel-in-progress: true\n")], "teardown-lock"),
    ("teardown lock without queue max", [("      queue: max\n", "")], "teardown-lock"),
    ("teardown lock group renamed", [("group: preview-${{ matrix.pr }}", "group: lifecycle-${{ matrix.pr }}")], "teardown-lock"),
    ("targets takes a lock", [("    timeout-minutes: 15\n    permissions:\n      contents: read\n      pull-requests: read", "    concurrency:\n      group: x\n    timeout-minutes: 15\n    permissions:\n      contents: read\n      pull-requests: read")], "teardown-lock"),
    ("label in the teardown if", [("    if: needs.targets.outputs.prs != '[]'", "    if: needs.targets.outputs.prs != '[]' && github.event.label.name == 'preview'")], "label-in-if"),
    ("label in a step if", [("      - name: Set up gcloud\n        if: env.GO == 'true'", "      - name: Set up gcloud\n        if: env.GO == 'true' && github.event.label.name == 'preview'")], "label-in-if"),
    ("a third job holding id-token", [("\n  teardown:\n", "\n  extra:\n    runs-on: ubuntu-latest\n    permissions:\n      id-token: write\n    steps:\n      - run: echo\n\n  teardown:\n")], "jobs"),
    ("expression in run", [('path="branches?limit=100"', 'path="branches?limit=${{ github.run_id }}"', -1)], "run-expr"),
    ("eval", [('printf \'%s\\n\' "$nums" > "$PREVIEW_STATE/neon.nums"', 'eval "$nums"')], "forbidden-cmd"),
    ("sh -c", [('printf \'%s\\n\' "$nums" > "$PREVIEW_STATE/neon.nums"', 'sh -c "$nums"')], "forbidden-cmd"),
    ("docker load", [('printf \'%s\\n\' "$nums" > "$PREVIEW_STATE/neon.nums"', "docker load -i x.tar")], "forbidden-cmd"),
    ("run jobs", [('printf \'%s\\n\' "$nums" > "$PREVIEW_STATE/neon.nums"', "gcloud run jobs list")], "forbidden-cmd"),
    ("checkout persists", [("persist-credentials: false", "persist-credentials: true", -1)], "persist"),
    ("checkout at the run's head", [("ref: ${{ github.sha }}", "ref: ${{ github.event.pull_request.head.sha }}", -1)], "trusted-checkout"),
    ("checkout in cone mode", [("sparse-checkout-cone-mode: false", "sparse-checkout-cone-mode: true", -1)], "trusted-checkout"),
    ("checkout not sparse", [("          sparse-checkout: .skeleton/project.json\n", "", -1)], "trusted-checkout"),
    ("head sha in a with:", [("          create_credentials_file: true", "          create_credentials_file: true\n          project_id: ${{ github.event.pull_request.head.sha }}", -1)], "with-head"),
    ("pull request title read", [("      NEON_API: https://console.neon.tech/api/v2\n    steps:", "      NEON_API: https://console.neon.tech/api/v2\n      T: ${{ github.event.pull_request.title }}\n    steps:")], "untrusted-field"),
    ("another secret", [("      NEON_API: https://console.neon.tech/api/v2\n    steps:", "      NEON_API: https://console.neon.tech/api/v2\n      O: ${{ secrets.OTHER }}\n    steps:")], "secret-use"),
    ("neon key at job scope", [("      NEON_API: https://console.neon.tech/api/v2\n    steps:", "      NEON_API: https://console.neon.tech/api/v2\n      K: ${{ secrets.PREVIEW_NEON_API_KEY }}\n    steps:")], "neon-key-scope"),
    ("neon key in a with:", [(GCLOUD, GCLOUD + "\n        with:\n          x: ${{ secrets.PREVIEW_NEON_API_KEY }}")], "neon-key-scope"),
    ("neon key in a step that never calls Neon", [("      - name: Re-read the pull request\n        env:\n          GH_TOKEN: ${{ github.token }}", "      - name: Re-read the pull request\n        env:\n          GH_TOKEN: ${{ github.token }}\n          NEON_API_KEY: ${{ secrets.PREVIEW_NEON_API_KEY }}")], "scope"),
    ("neon step without the key", [("        env:\n          NEON_API_KEY: ${{ secrets.PREVIEW_NEON_API_KEY }}\n        run: |\n          set -euo pipefail\n          lib=\"$PREVIEW_STATE/lib.sh\"\n          [ \"$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], \"rb\").read()).hexdigest())' \"$lib\")\" = \"$PREVIEW_LIB_SHA\" ] || { echo \"::error::the shared shell functions changed after they were written\" >&2; exit 1; }\n          source \"$lib\"\n          [ -n \"$NEON_API_KEY\" ] || fatal \"the Neon API key is empty\"", "        run: |\n          set -euo pipefail\n          lib=\"$PREVIEW_STATE/lib.sh\"\n          [ \"$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], \"rb\").read()).hexdigest())' \"$lib\")\" = \"$PREVIEW_LIB_SHA\" ] || { echo \"::error::the shared shell functions changed after they were written\" >&2; exit 1; }\n          source \"$lib\"\n          [ -n \"$NEON_API_KEY\" ] || fatal \"the Neon API key is empty\"")], "scope"),
    ("token at job scope", [("      NEON_API: https://console.neon.tech/api/v2\n    steps:", "      NEON_API: https://console.neon.tech/api/v2\n      GH_TOKEN: ${{ github.token }}\n    steps:")], "scope"),
    ("step calling gh without the token", [("        env:\n          GH_TOKEN: ${{ github.token }}\n        run: |\n          set -euo pipefail\n          lib=\"$PREVIEW_STATE/lib.sh\"\n          [ \"$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], \"rb\").read()).hexdigest())' \"$lib\")\" = \"$PREVIEW_LIB_SHA\" ] || { echo \"::error::the shared shell functions changed after they were written\" >&2; exit 1; }\n          source \"$lib\"\n          pull=$(gh api \"repos/$GH_REPO/pulls/$PR\")", "        run: |\n          set -euo pipefail\n          lib=\"$PREVIEW_STATE/lib.sh\"\n          [ \"$(python3 -I -c 'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], \"rb\").read()).hexdigest())' \"$lib\")\" = \"$PREVIEW_LIB_SHA\" ] || { echo \"::error::the shared shell functions changed after they were written\" >&2; exit 1; }\n          source \"$lib\"\n          pull=$(gh api \"repos/$GH_REPO/pulls/$PR\")")], "scope"),
    ("token in a step that never calls gh", [(GCLOUD, GCLOUD + "\n        env:\n          GH_TOKEN: ${{ github.token }}")], "scope"),
    ("first source unchecked", [(LIB_VERIFY_LINE, "")], "lib-verify"),
    ("sources from a fixed path", [('lib="$PREVIEW_STATE/lib.sh"', 'lib="$RUNNER_TEMP/preview-lib.sh"')], "fixed-temp-path"),
    ("state file at a fixed path", [('"$PREVIEW_STATE/neon.nums"', '"$RUNNER_TEMP/neon.nums"', -1)], "fixed-temp-path"),
    ("action unpinned", [("setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1", "setup-gcloud@v3")], "pin"),
    ("checkout unpinned", [("actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "actions/checkout@v7")], "pin"),
    ("local action", [(GCLOUD, "uses: ./.github/actions/gcloud")], "local-uses"),
    ("continue-on-error", [("      - name: Set up gcloud\n", "      - name: Set up gcloud\n        continue-on-error: true\n")], "continue-on-error"),
    ("job continue-on-error", [("    runs-on: ubuntu-latest\n    environment: preview\n    timeout-minutes: 15\n    permissions:\n      contents: read\n      id-token: write", "    runs-on: ubuntu-latest\n    continue-on-error: true\n    environment: preview\n    timeout-minutes: 15\n    permissions:\n      contents: read\n      id-token: write")], "continue-on-error"),
    ("shell", [("    shell: bash", "    shell: sh")], "shell"),
    ("a second deleting step", [("      - name: Comment the result\n", "      - name: Delete more\n        if: env.GO == 'true'\n        run: gcloud run services delete extra\n\n      - name: Comment the result\n")], "one-aggregated-step"),
    ("an unguarded step after the re-read", [("      - name: Set up gcloud\n        if: env.GO == 'true'\n        uses: google-github-actions/setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1\n\n      # One step", "      - name: Set up gcloud\n        uses: google-github-actions/setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1\n\n      # One step")], "go-guard"),
    ("report if loses failure()", [('"!cancelled() && (env.DELETED != \'0\' || failure())"', '"!cancelled() && env.DELETED != \'0\'"')], "report-if"),
    ("cancellation step runs always", [("        if: cancelled() && env.GO == 'true'", "        if: always()")], "cancel-if"),
    ("targets has no auth", [(AUTH, "uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n        with:\n          persist-credentials: false", 1)], "auth"),
]:
    structural(label, pairs, code)

# ------------------------------------------------------------------ (b) scenarios

SHA = "d" * 40
PR, REPO_ID = 12, 777
PROJECT, REGION = "acme-previews", "europe-west1"
NEON = "https://console.neon.tech/api/v2/projects/neon-proj-1"
CONFIG = {"preview": {
    "neon": {"project_id": "neon-proj-1", "base_branch": "preview-base-g1", "database": "app", "role": "app_owner"},
    "env": {},
    "services": [{"name": "api", "context": "."}, {"name": "web", "context": "web", "public": True}]}}
VARS = {"PREVIEW_ENABLED": "true", "PREVIEW_GCP_PROJECT_ID": PROJECT, "PREVIEW_GCP_REGION": REGION,
        "PREVIEW_WIF_PROVIDER": "projects/1/locations/global/workloadIdentityPools/p/providers/g",
        "PREVIEW_DEPLOYER_SA": "deployer@%s.iam.gserviceaccount.com" % PROJECT}
BOT_COMMENT = {"id": 555, "user": {"login": "github-actions[bot]"}, "body": "<!-- preview -->\nold"}
TAB = "\t"


def branch(name, bid=None):
    return {"id": bid or "br-" + name.replace("/", "-"), "name": name}


class Fx:
    """One scenario: defaults for a clean run, edited by a case's setup, rendered by build()."""

    def __init__(self):
        self.vars = dict(VARS)
        self.secrets = {"PREVIEW_NEON_API_KEY": "neon-secret-key"}
        self.config = json.loads(json.dumps(CONFIG))
        self.event_name, self.ref = "schedule", "refs/heads/main"
        self.event = {}
        self.pr = PR
        # Neon: a list of snapshots; each snapshot is a list of pages; the n-th listing serves snapshot n (the last repeats).
        self.neon = [[[branch("main"), branch("preview-base-g1")]]]
        self.neon_fail = False
        self.neon_delete = {"stdout": "{}"}
        self.rows = ""            # gcloud run services list output
        self.list_rc = 0
        self.delete_rc = {}       # service name -> rc
        self.pulls = {}           # number -> state, or None for a failing lookup
        self.comments = [[], []]
        self.comment_fail = False
        self.extra = {"gh": [], "curl": [], "gcloud": []}
        self.cancelled = False

    def neon_rules(self):
        rules = []
        if self.neon_fail:
            return [{"match": r"neon\.tech", "rc": 22, "stderr": "curl: (22) 500"}]
        npages = max(len(s) for s in self.neon)
        for p in range(npages - 1, -1, -1):
            seq = []
            for snap in self.neon:
                page = snap[p] if p < len(snap) else []
                body = {"branches": page, "pagination": ({"next": "C%d" % (p + 2)} if p + 1 < len(snap) else {})}
                seq.append({"stdout_json": body})
            suffix = "" if p == 0 else r"&cursor=C%d" % (p + 1)
            rules.append({"match": r"-X GET .*/branches\?limit=100%s$" % suffix, "seq": seq})
        rules.append(dict(self.neon_delete, match=r"-X DELETE .*/branches/br-[A-Za-z0-9._-]+$"))
        return rules

    def gh_rules(self):
        rules = list(self.extra["gh"])
        for n, state in self.pulls.items():
            if state is None:
                rules.append({"match": r"repos/acme/app/pulls/%d$" % n, "rc": 1, "stderr": "gh: HTTP 500"})
            elif state == "notfound":
                rules.append({"match": r"repos/acme/app/pulls/%d$" % n, "rc": 1, "stderr": "gh: Not Found (HTTP 404)"})
            else:
                rules.append({"match": r"repos/acme/app/pulls/%d$" % n, "stdout_json": {"number": n, "state": state}})
        if self.comment_fail:
            rules.append({"match": r"issues/%s/comments|issues/comments" % re.escape(str(self.pr)), "rc": 1, "stderr": "gh: HTTP 403"})
        rules += [
            {"match": r"-X (POST|PATCH) ", "stdout": "{}"},
            {"match": r"--paginate --slurp [^ ]*issues/%s/comments" % re.escape(str(self.pr)), "stdout_json": self.comments},
            {"match": r"[^ ]*issues/%s/comments" % re.escape(str(self.pr)), "stdout_json": self.comments[0]},
        ]
        return rules

    def gcloud_rules(self):
        rules = list(self.extra["gcloud"])
        for name, rc in self.delete_rc.items():
            rules.append({"match": r"^run services delete %s " % re.escape(name), "rc": rc, "stderr": "ERROR: denied"})
        rules += [{"match": r"^run services delete "},
                  {"match": r"^run services list ", "stdout": self.rows, "rc": self.list_rc, "stderr": "ERROR: list failed" if self.list_rc else ""}]
        return rules

    def build(self):
        github = {"repository": "acme/app", "run_id": 900, "sha": SHA, "token": "gh-token", "server_url": "https://github.com",
                  "event_name": self.event_name, "ref": self.ref,
                  "event": dict({"repository": {"id": REPO_ID, "default_branch": "main"}}, **self.event)}
        return {"context": {"github": github, "vars": self.vars, "secrets": self.secrets, "matrix": {"pr": self.pr},
                            "needs": {"targets": {"outputs": {"prs": "[%s]" % self.pr}}}},
                "files": {".skeleton/project.json": self.config}, "cancelled": self.cancelled,
                "stubs": {"gh": self.gh_rules(), "curl": self.neon_rules() + self.extra["curl"], "gcloud": self.gcloud_rules()}}


def closed_event(number=PR, head_repo=REPO_ID):
    def apply(fx):
        fx.event_name, fx.ref = "pull_request_target", "refs/heads/main"
        fx.event["pull_request"] = {"number": number, "head": {"repo": ({"id": head_repo} if head_repo is not None else None)}}
    return apply


class Case:
    def __init__(self, name, setup, expect, mutants=(), job="targets"):
        self.name, self.setup, self.expect, self.mutants, self.job = name, setup, expect, list(mutants), job


def run_variant(case, label, pairs):
    try:
        text = mutate(TEXT, pairs)
    except AssertionError as exc:
        res = harness.Result()
        res.root = str(TMP)
        res.logs["mutant"] = str(exc)
        res.anchor_error = True
        return label, False, res
    fx = Fx()
    case.setup(fx)
    scenario = fx.build()
    if fx.cancelled:
        text = always_run(text)
    res = harness.run_job(text, case.job, scenario, workdir=TMP / ("run-" + hashlib.sha1((case.name + label).encode()).hexdigest()))
    res.fx = fx
    try:
        verdict = bool(case.expect(res))
    except Exception as exc:  # an expectation that cannot even be evaluated is a failed expectation
        verdict = False
        res.logs["expectation error"] = repr(exc)
    return label, verdict, res


def always_run(text):
    """A cancelled run executes the steps that name a status function: let every plain step run so the state exists, as it would have before the cancel."""
    wf = yaml.safe_load(text)
    for job in wf["jobs"].values():
        job["if"] = "always()"
        for step in job["steps"]:
            if "if" not in step and "uses" not in step:
                step["if"] = "always()"
    return yaml.safe_dump(wf, sort_keys=False)


def run_cases(cases):
    jobs = []
    for case in cases:
        jobs.append((case, "base", []))
        for mlabel, pairs in case.mutants:
            jobs.append((case, "mutant: " + mlabel, pairs))
    with ThreadPoolExecutor(max_workers=8) as pool:
        futures = [pool.submit(run_variant, c, l, p) for c, l, p in jobs]
        outcomes = [f.result() for f in futures]
    for (case, label, _), (_, verdict, res) in zip(jobs, outcomes):
        if label == "base":
            check(verdict, case.name)
            if not verdict:
                dump(res)
        else:
            flipped = not verdict and not getattr(res, "anchor_error", False)
            check(flipped, "%s: %s flips the verdict" % (case.name, label))
            if not flipped:
                dump(res)
        shutil.rmtree(res.root, ignore_errors=True)


def dump(res):
    print("       ok=%s env=%s outputs=%s" % (res.ok, {k: v for k, v in res.env.items() if k in ("GO", "DELETED", "FAILURES", "NEON_STATE")}, res.outputs))
    for s in res.steps:
        print("       step %-48s ran=%s rc=%s %s" % (s["name"][:48], s["ran"], s["rc"], s["reason"]))
    for name, log in res.logs.items():
        if log.strip():
            print("       -- %s:\n         %s" % (name, log.strip()[-600:].replace("\n", "\n         ")))
    print("       calls: %s" % [(c["cmd"], " ".join(c["argv"])[:100]) for c in res.calls][-14:])


CASES = []


def case(name, setup, expect, mutants=(), job="targets"):
    CASES.append(Case(name, setup, expect, mutants, job))


def both(*setups):
    def apply(fx):
        for s in setups:
            s(fx)
    return apply


def with_attr(**kw):
    def apply(fx):
        for k, v in kw.items():
            setattr(fx, k, v)
    return apply


def prs_out(res):
    return (res.outputs.get("closed") or res.outputs.get("sweep") or {}).get("prs")


def no_calls(res):
    return not res.calls


def deleted_services(res):
    return sorted(c["argv"][3] for c in res.calls_of("gcloud", r"^run services delete "))


def neon_deletes(res):
    return sorted(c["argv"][-1].rsplit("/", 1)[1] for c in res.calls_of("curl", r"-X DELETE "))


def posts(res, verb):
    return [" ".join(c["argv"]) for c in res.calls_of("gh", r"-X %s " % verb)]


def unmatched(res):
    return [c["cmd"] + " " + " ".join(c["argv"]) for c in res.calls if c["unmatched"]]


def all_of(res, parts):
    bad = [i for i, v in enumerate(parts) if not v]
    if bad:
        res.logs["failed clauses"] = str(bad)
        res.logs["unmatched"] = str(unmatched(res))
    return not bad


def dotdot_branch(fx):
    teardown_base(fx)
    fx.neon = [[[branch("preview/777/pr-12", "..")]]]


case("teardown: a Neon branch id of .. is refused and never requested", dotdot_branch,
     lambda r: not r.ok and not neon_deletes(r) and not [c for c in r.calls_of("curl") if "DELETE" in " ".join(c["argv"])],
     [("loose id pattern", [("^br-[a-z0-9-]{1,60}$", "^[A-Za-z0-9._-]{1,64}$")])], job="teardown")

# ---- targets: a close

print("== scenarios: targets on a close")
PR_NUM_RE = "[[ $PR_NUMBER =~ ^[1-9][0-9]{0,6}$ ]]"
case("close: the payload's number is the one target", closed_event(),
     lambda r: r.ok and prs_out(r) == "[12]" and no_calls(r) and not [a for a in r.actions if a["uses"].startswith("google-github-actions/auth@")],
     [("auth runs on a close", [("name: Authenticate to Google Cloud\n        if: github.event_name != 'pull_request_target'\n", "name: Authenticate to Google Cloud\n")])])
case("close: a malformed payload number is refused", closed_event(number="1;touch p"),
     lambda r: not r.ok and prs_out(r) is None and not (Path(r.workspace) / "p").exists(),
     [("no number check", [(PR_NUM_RE, "true")])])
case("close: a number with a leading zero is refused", closed_event(number="012"),
     lambda r: not r.ok and prs_out(r) is None,
     [("no number check", [(PR_NUM_RE, "true")])])
case("close: a fork's pull request yields []", closed_event(head_repo=999),
     lambda r: r.ok and prs_out(r) == "[]",
     [("fork not compared", [('if [ "$HEAD_REPO_ID" = "$REPO_ID" ]; then', "if true; then")])])
case("close: a deleted fork (no head repo) yields []", closed_event(head_repo=None),
     lambda r: r.ok and prs_out(r) == "[]",
     [("fork not compared", [('if [ "$HEAD_REPO_ID" = "$REPO_ID" ]; then', "if true; then")])])
case("close: previews disabled skips the job", both(closed_event(), lambda fx: fx.vars.update(PREVIEW_ENABLED="false")),
     lambda r: r.job_skipped and not r.calls,
     [("enable switch dropped", [("      vars.PREVIEW_ENABLED == 'true'\n      && ", "      ")])])
case("dispatch from a non-default branch skips the job", with_attr(event_name="workflow_dispatch", ref="refs/heads/feature"),
     lambda r: r.job_skipped and not r.calls,
     [("ref check dropped", [("\n      && github.ref == format('refs/heads/{0}', github.event.repository.default_branch)", "")])])

# ---- targets: the sweeper

print("== scenarios: targets on the sweeper")


def sweep_fx(fx):
    fx.neon = [[[branch("main"), branch("preview/777/pr-1"), branch("preview/777/pr-10"), branch("preview/777/pr-5-extra"), branch("preview/777/pr-x"), branch("preview/999/pr-2"), branch("preview/pr-4"),
                 branch("preview/777/pr-01"), branch("preview-base-g1")],
                [branch("preview/777/pr-20")]]]
    fx.rows = "\n".join(["api-pr-3" + TAB + "3", "web-pr-3" + TAB + "3", "web-pr-3" + TAB + "7", "x-pr-8" + TAB, "Listed 4 items."]) + "\n"
    fx.pulls = {1: "closed", 2: "closed", 3: "closed", 4: "closed", 5: "closed", 7: "closed", 8: "closed", 10: "open", 20: "closed"}


def sweep_ok(res):
    looked = sorted(int(c["argv"][-1].rsplit("/", 1)[1]) for c in res.calls_of("gh", r"/pulls/\d+$"))
    return all_of(res, [res.ok, prs_out(res) == "[1,3,20]", looked == [1, 3, 10, 20], not unmatched(res),
                        len(res.calls_of("curl", r"cursor=C2$")) == 1,
                        res.calls_of("gcloud", r"--filter=metadata\.labels\.managed-by=oss-skeleton-preview"),
                        not res.calls_of("gh", r"-X ")])


SWEEP_CAPTURE = '--arg re "^preview/$REPO_ID/pr-(?<n>[1-9][0-9]*)\\$"'
case("sweeper: closed numbers from Neon and Cloud Run, open, noise and other repositories' ones dropped", sweep_fx, sweep_ok,
     [("unanchored Neon branch pattern", [(SWEEP_CAPTURE, '--arg re "preview/$REPO_ID/pr-(?<n>[1-9][0-9]*)"')]),
      ("any repository's Neon branches swept", [(SWEEP_CAPTURE, '--arg re "^preview/[0-9]+/pr-(?<n>[1-9][0-9]*)\\$"')]),
      ("the pre-id branch name still swept", [(SWEEP_CAPTURE, '--arg re "^preview/(?:$REPO_ID/)?pr-(?<n>[1-9][0-9]*)\\$"')]),
      ("label not checked against the name", [(' && substr($1, length($1) - length($2) - 3) == "-pr-" $2', "")]),
      ("open pull requests kept", [('closed) kept="$kept$n"$\'\\n\' ;;', 'closed|open) kept="$kept$n"$\'\\n\' ;;')]),
      ("Neon cursor ignored", [('[ -n "$cursor" ] || break', "break", -1)])])
case("sweeper: a failed Neon list fails the job and looks nothing up", both(sweep_fx, with_attr(neon_fail=True)),
     lambda r: not r.ok and prs_out(r) is None and not r.calls_of("gh") and not r.calls_of("gcloud"),
     [("Neon list failure ignored", [('page=$(neon_api GET "$path") || fatal "cannot list the Neon branches"', 'page=$(neon_api GET "$path" || true)', -1)])])
case("sweeper: a failed Cloud Run list fails the job and looks nothing up", both(sweep_fx, with_attr(list_rc=1)),
     lambda r: not r.ok and prs_out(r) is None and not r.calls_of("gh"),
     [("Cloud Run list failure ignored", [('--format=\'value(metadata.name,metadata.labels.preview-pr)\') || fatal "cannot list the Cloud Run services"', "--format='value(metadata.name,metadata.labels.preview-pr)') || true")])])
case("sweeper: a failed pull request lookup fails the run and keeps no number",
     both(sweep_fx, lambda fx: fx.pulls.update({3: None})),
     lambda r: not r.ok and prs_out(r) is None,
     [("lookup failure skipped", [('fatal "cannot look up pull request $n"', "continue")])])
case("sweeper: a 404 number is skipped with a warning while a closed PR in the same sweep is still kept",
     both(sweep_fx, lambda fx: fx.pulls.update({3: "notfound"})),
     lambda r: all_of(r, [r.ok, prs_out(r) == "[1,20]", "3 is not a pull request in this repository; its resources are left alone" in r.logs.get("Keep the closed pull requests", "")]),
     [("404 fatal", [("grep -q '(HTTP 404)'", "grep -q '(HTTP 404x)'")]),
      ("404 kept as a target", [('echo "::warning::$n is not a pull request in this repository; its resources are left alone"\n                continue', 'kept="$kept$n"$\'\\n\'')])])
case("sweeper: a 500 lookup still fails the run",
     both(sweep_fx, lambda fx: fx.pulls.update({3: None})),
     lambda r: not r.ok and prs_out(r) is None,
     [("every failure treated as a 404", [("grep -q '(HTTP 404)'", "true")])])


def many_closed(fx):
    fx.neon = [[[branch("preview/777/pr-%d" % n) for n in range(1, 151)]]]
    fx.pulls = {n: "closed" for n in range(1, 151)}


case("sweeper: 150 closed pull requests emit the first 100 and a notice for the rest", many_closed,
     lambda r: all_of(r, [r.ok, json.loads(prs_out(r)) == list(range(1, 101)),
                          "50 more closed pull request(s) remain for the next sweep" in r.logs.get("Keep the closed pull requests", "")]),
     [("bound removed", [(".[:$max]", ".")])])
case("sweeper: nothing listed yields []", with_attr(),
     lambda r: r.ok and prs_out(r) == "[]" and not r.calls_of("gh"))
# The empty check and the format check both refuse an empty value; the mutant removes both so the empty check alone is judged.
EMPTY_GUARD = [('[ -n "${!v}" ] ||', "true ||", -1), ("check() { [[ $2 =~ $3 ]] ||", "check() { true ||", -1)]
case("sweeper: an empty PROJECT is refused before any call", both(sweep_fx, lambda fx: fx.vars.update(PREVIEW_GCP_PROJECT_ID="")),
     lambda r: not r.ok and no_calls(r) and prs_out(r) is None,
     [("no empty check", EMPTY_GUARD)])
case("sweeper: an empty REGION is refused before any call", both(sweep_fx, lambda fx: fx.vars.update(PREVIEW_GCP_REGION="")),
     lambda r: not r.ok and no_calls(r),
     [("no empty check", EMPTY_GUARD)])
case("sweeper: a malformed project id is refused before any call", both(sweep_fx, lambda fx: fx.vars.update(PREVIEW_GCP_PROJECT_ID="a;touch p")),
     lambda r: not r.ok and no_calls(r),
     [("no format check", [("check PROJECT \"$PROJECT\" '^[a-z][a-z0-9-]{4,28}[a-z0-9]$'\n          check REGION", "check REGION")])])
case("sweeper: an empty Neon key is refused before any Neon call", both(sweep_fx, lambda fx: fx.secrets.update(PREVIEW_NEON_API_KEY="")),
     lambda r: not r.ok and not r.calls_of("curl"),
     [("key unchecked", [('          [ -n "$NEON_API_KEY" ] || fatal "the Neon API key is empty"\n          NEON_PROJECT=$(cfg \'.neon_project\')\n          branches=$(neon_branches)\n          nums',
                          "          NEON_PROJECT=$(cfg '.neon_project')\n          branches=$(neon_branches)\n          nums")])])


def hostile_config(fx):
    fx.config["preview"]["services"][0]["name"] = "$(touch p)"


case("sweeper: a hostile service name in the config is refused and runs nothing", both(sweep_fx, hostile_config),
     lambda r: not r.ok and no_calls(r) and not (Path(r.workspace) / "p").exists(),
     [("name unchecked", [('re($n; "^[a-z][a-z0-9]*(-[a-z0-9]+)*$") and ($n | length) <= 30', "true", -1)])])
case("sweeper: a config without a preview block is refused", both(sweep_fx, lambda fx: fx.config.pop("preview")),
     lambda r: not r.ok and no_calls(r))

# ---- teardown

print("== scenarios: teardown")


def td(fx, pr=PR):
    fx.pr = pr
    fx.event_name = "pull_request_target"
    fx.pulls = {pr: "closed"}
    fx.comments = [[], []]


def teardown_base(fx):
    td(fx)
    fx.rows = "\n".join(["api-pr-12" + TAB + "12", "web-pr-12" + TAB + "12", "old-pr-12" + TAB + "12", "api-pr-1" + TAB + "1",
                         "api-pr-120" + TAB + "120", "Listed 5 items."]) + "\n"
    fx.neon = [[[branch("main"), branch("preview/777/pr-12", "br-own-12"), branch("preview/777/pr-1", "br-one"), branch("preview/777/pr-120", "br-big")]],
               [[branch("main"), branch("preview/777/pr-1", "br-one"), branch("preview/777/pr-120", "br-big")]]]


def clean(res):
    comment = " ".join(posts(res, "POST"))
    return all_of(res, [
        res.ok, res.group == "preview-12", deleted_services(res) == ["api-pr-12", "old-pr-12", "web-pr-12"],
        neon_deletes(res) == ["br-own-12"], res.env.get("DELETED") == "4", res.env.get("FAILURES") == "0",
        res.env.get("NEON_STATE") == "gone", len(posts(res, "POST")) == 1, "no longer an active branch (Neon may keep it recoverable for a period)" in comment,
        "3 service(s)" in comment, not unmatched(res), "NEON_API_KEY" not in " ".join(" ".join(c["argv"]) for c in res.calls),
        all("--project %s --region %s --quiet" % (PROJECT, REGION) in " ".join(c["argv"]) for c in res.calls_of("gcloud", r"^run services delete")),
        len(res.calls_of("curl", r"-X GET .*branches\?limit=100$")) == 2,
        all("Bearer neon-secret-key" in " ".join(c["argv"]) for c in res.calls_of("curl")),
        [s["name"] for s in res.steps if s["ran"]][-1] == "Comment the result", not res.calls_of("gh", r"/issues/\d+/labels"),
    ])


case("teardown: closed PR, services and Neon branch deleted, comment posted", teardown_base, clean,
     [("report if is always", [('"!cancelled() && (env.DELETED != \'0\' || failure())"', '"!cancelled() && false"')]),
      ("services not deleted", [('gcloud run services delete "$c" --project', 'gcloud run services describe "$c" --project')])], job="teardown")

# Cleanup reads no data mode, so no data value can stop it: a refusal here would keep copied data alive.
DATA_REFUSAL = [("            | {neon_project:", '            | if ($p.data // "demo") != "demo" then error("data") else . end\n            | {neon_project:', -1)]
for value in ("copy-staging", "an-unknown-mode"):
    def with_data(fx, value=value):
        fx.config["preview"]["data"] = value
    case("teardown: a data value of %s never stops the cleanup" % value, both(teardown_base, with_data), clean,
         [("cleanup refuses the data mode", DATA_REFUSAL)], job="teardown")
    case("sweeper: a data value of %s never stops the sweep" % value, both(sweep_fx, with_data), sweep_ok,
         [("sweep refuses the data mode", DATA_REFUSAL)])


def one_fx(fx):
    td(fx, 1)
    fx.rows = "\n".join(["api-pr-1" + TAB + "1", "api-pr-10" + TAB + "10", "web-pr-10" + TAB + "10", "old-pr-1" + TAB + "1", "rogue-pr-10" + TAB + "1", "ghost-pr-1" + TAB + "10",
                         "warning: api-pr-1 is slow", "", "Listed 5 items."]) + "\n"
    fx.neon = [[[branch("preview/777/pr-1", "br-one"), branch("preview/777/pr-10", "br-ten")]], [[branch("preview/777/pr-10", "br-ten")]]]
    fx.extra["gh"] = []


def one_ok(res):
    return all_of(res, [res.ok, deleted_services(res) == ["api-pr-1", "old-pr-1"], neon_deletes(res) == ["br-one"], res.group == "preview-1",
                        not unmatched(res)])


case("teardown: pr-1 deletes pr-1 only, never pr-10", one_fx, one_ok,
     [("name regex unanchored", [("name_re='^[a-z][a-z0-9-]*-pr-'\"$PR\"'$'", "name_re='^[a-z][a-z0-9-]*-pr-'\"$PR\"")]),
      ("label compared as a pattern", [("$2 == pr { print $1 }", "$2 ~ pr { print $1 }")]),
      ("existence matched as a substring", [('grep -qxF -- "$c" <<<"$names"', 'grep -qF -- "$c" <<<"$names"')]),
      ("Neon name matched as a prefix", [('select(.name == $n) | .id', 'select(.name | startswith($n)) | .id')])], job="teardown")


def noise_only(fx):
    td(fx, 1)
    fx.rows = "warning: api-pr-1 is slow\nERROR: quota for web-pr-1\n  \nListed 0 items.\n"
    fx.neon = [[[branch("main")]]]


case("teardown: noise lines naming a candidate delete nothing and pass", noise_only,
     lambda r: r.ok and not deleted_services(r) and not neon_deletes(r) and r.env.get("NEON_STATE") == "absent" and not posts(r, "POST"),
     [("existence matched as a substring", [('grep -qxF -- "$c" <<<"$names"', 'grep -qF -- "$c" <<<"$names"')])], job="teardown")
case("teardown: nothing existed, nothing deleted, no comment", noise_only,
     lambda r: r.ok and r.env.get("DELETED") == "0" and not posts(r, "POST") and not posts(r, "PATCH"),
     [("report always runs", [('"!cancelled() && (env.DELETED != \'0\' || failure())"', '"!cancelled()"')])], job="teardown")


def failed_service_list(fx):
    teardown_base(fx)
    fx.list_rc = 1


def failed_list_ok(res):
    return all_of(res, [not res.ok, not deleted_services(res), neon_deletes(res) == ["br-own-12"], res.env.get("FAILURES") == "1",
                        "did not finish" in " ".join(posts(res, "POST"))])


case("teardown: a failed service list deletes no service, still deletes Neon, then fails", failed_service_list, failed_list_ok,
     [("list failure not counted", [('echo "::error::cannot list the Cloud Run services; none was deleted" >&2\n            failures=$((failures + 1))', 'echo "::error::cannot list the Cloud Run services; none was deleted" >&2')])], job="teardown")


def one_delete_fails(fx):
    teardown_base(fx)
    fx.delete_rc = {"api-pr-12": 1}


def keeps_going(res):
    return all_of(res, [not res.ok, deleted_services(res) == ["api-pr-12", "old-pr-12", "web-pr-12"], neon_deletes(res) == ["br-own-12"],
                        res.env.get("FAILURES") == "1", res.env.get("DELETED") == "3", "did not finish" in " ".join(posts(res, "POST")),
                        "(1 deletion(s) failed)" in " ".join(posts(res, "POST"))])


case("teardown: one deletion failing still attempts the rest, then fails", one_delete_fails, keeps_going,
     [("first failure exits", [('echo "::error::cannot delete the service $c" >&2\n                failures=$((failures + 1))', 'echo "::error::cannot delete the service $c" >&2\n                exit 1')])], job="teardown")


def neon_delete_fails(fx):
    teardown_base(fx)
    fx.neon_delete = {"rc": 22, "stderr": "curl: (22) 403"}


case("teardown: a failed Neon DELETE fails the job after the services were deleted", neon_delete_fails,
     lambda r: not r.ok and len(deleted_services(r)) == 3 and r.env.get("NEON_STATE") == "failed" and r.env.get("FAILURES") == "1",
     [("delete failure ignored", [('if ! neon_api DELETE "branches/$id" >/dev/null; then', "if false; then")])], job="teardown")


def neon_still_listed(fx):
    teardown_base(fx)
    fx.neon = [[[branch("preview/777/pr-12", "br-own-12")]]]


case("teardown: a Neon branch still listed after the polls fails", neon_still_listed,
     lambda r: not r.ok and neon_deletes(r) == ["br-own-12"] and r.env.get("NEON_STATE") == "listed"
     and len(r.calls_of("curl", r"-X GET .*branches\?limit=100$")) == 13 and any("still listed" in e for e in r.errors),
     [("still listed passes", [('if [ "$neon_state" != gone ]; then', "if false; then")]),
      ("one poll only", [('NEON_POLL_ATTEMPTS: "12"', 'NEON_POLL_ATTEMPTS: "1"')])], job="teardown")


def neon_absent(fx):
    teardown_base(fx)
    fx.neon = [[[branch("main"), branch("preview/777/pr-1", "br-one")]]]


case("teardown: a Neon branch that never existed passes", neon_absent,
     lambda r: r.ok and not neon_deletes(r) and r.env.get("NEON_STATE") == "absent" and r.env.get("DELETED") == "3"
     and "no longer an active branch" not in " ".join(posts(r, "POST")),
     [("absent read as a deletion", [('if [ -z "$ids" ]; then', "if false; then")])], job="teardown")


def neon_other_repo(fx):
    teardown_base(fx)
    fx.neon = [[[branch("main"), branch("preview/999/pr-12", "br-foreign-12"), branch("preview/pr-12", "br-legacy-12")]]]


case("teardown: another repository's branch for the same pull request number is never deleted", neon_other_repo,
     lambda r: r.ok and not neon_deletes(r) and r.env.get("NEON_STATE") == "absent",
     [("branch found by number alone", [('target="preview/$REPO_ID/pr-$PR"', 'target="preview/999/pr-$PR"')])], job="teardown")
case("teardown: the own repository's branch is deleted among another's", lambda fx: (neon_other_repo(fx), setattr(fx, "neon", [[[branch("main"), branch("preview/999/pr-12", "br-foreign-12"), branch("preview/777/pr-12", "br-own-12")]],
                                                          [[branch("main"), branch("preview/999/pr-12", "br-foreign-12")]]])),
     lambda r: r.ok and neon_deletes(r) == ["br-own-12"], job="teardown")


def neon_page_two(fx):
    teardown_base(fx)
    fx.neon = [[[branch("main")], [branch("preview/777/pr-12", "br-own-12")]], [[branch("main")], []]]


case("teardown: a Neon branch found on page 2 is deleted and polled away", neon_page_two,
     lambda r: r.ok and neon_deletes(r) == ["br-own-12"] and r.env.get("NEON_STATE") == "gone"
     and len(r.calls_of("curl", r"cursor=C2$")) == 2,
     [("cursor ignored", [('[ -n "$cursor" ] || break', "break", -1)])], job="teardown")


def neon_list_fails(fx):
    teardown_base(fx)
    fx.neon_fail = True


case("teardown: a failed Neon list deletes no branch, services still go, then fails", neon_list_fails,
     lambda r: not r.ok and len(deleted_services(r)) == 3 and not neon_deletes(r) and r.env.get("FAILURES") == "1",
     [("list failure not counted", [('echo "::error::cannot list the Neon branches; none was deleted" >&2\n            failures=$((failures + 1))', 'echo "::error::cannot list the Neon branches; none was deleted" >&2')])], job="teardown")


def no_key(fx):
    teardown_base(fx)
    fx.secrets["PREVIEW_NEON_API_KEY"] = ""


case("teardown: an empty Neon key skips Neon, deletes the services, then fails", no_key,
     lambda r: not r.ok and len(deleted_services(r)) == 3 and not r.calls_of("curl") and r.env.get("FAILURES") == "1",
     [("key unchecked", [('if [ -z "$NEON_API_KEY" ]; then', "if false; then")])], job="teardown")


def open_pr(fx):
    teardown_base(fx)
    fx.pulls = {PR: "open"}


case("teardown: an open pull request deletes nothing and comments nothing", open_pr,
     lambda r: r.ok and r.env.get("GO") == "false" and r.env.get("DELETED") == "0" and not r.calls_of("gcloud") and not r.calls_of("curl")
     and not posts(r, "POST") and not posts(r, "PATCH") and not [a for a in r.actions if "auth" in a["uses"]],
     [("open read as closed", [('open) stop "pull request $PR is open; deleting nothing" ;;', 'open) echo "GO=true" >> "$GITHUB_ENV" ;;')])], job="teardown")


def pull_read_fails(fx):
    teardown_base(fx)
    fx.pulls = {PR: None}


case("teardown: a failed re-read deletes nothing and fails", pull_read_fails,
     lambda r: not r.ok and not r.calls_of("gcloud") and not r.calls_of("curl") and r.env.get("GO") != "true",
     [("re-read failure ignored", [('pull=$(gh api "repos/$GH_REPO/pulls/$PR") || fatal "cannot read pull request $PR"', 'pull=$(gh api "repos/$GH_REPO/pulls/$PR" || echo \'{"state":"closed"}\')')])], job="teardown")
case("teardown: a malformed matrix value is refused before any call", both(teardown_base, lambda fx: setattr(fx, "pr", "1;touch p")),
     lambda r: not r.ok and no_calls(r) and not (Path(r.workspace) / "p").exists(),
     [("PR unchecked", [("check PR \"$PR\" '^[1-9][0-9]{0,6}$'\n", "")])], job="teardown")
case("teardown: an empty PROJECT is refused before any call", both(teardown_base, lambda fx: fx.vars.update(PREVIEW_GCP_PROJECT_ID="")),
     lambda r: not r.ok and no_calls(r),
     [("no empty check", EMPTY_GUARD)], job="teardown")
case("teardown: an empty REGION is refused before any call", both(teardown_base, lambda fx: fx.vars.update(PREVIEW_GCP_REGION="")),
     lambda r: not r.ok and no_calls(r),
     [("no empty check", EMPTY_GUARD)], job="teardown")
case("teardown: a hostile service name in the config is refused and runs nothing", both(teardown_base, hostile_config),
     lambda r: not r.ok and no_calls(r) and not (Path(r.workspace) / "p").exists(),
     [("name unchecked", [('re($n; "^[a-z][a-z0-9]*(-[a-z0-9]+)*$") and ($n | length) <= 30', "true", 2)])], job="teardown")


def hostile_list(fx):
    td(fx)
    fx.rows = "\n".join(["$(touch p)-pr-12" + TAB + "12", "x; touch q-pr-12" + TAB + "12", "`touch r`-pr-12" + TAB + "12", "api-pr-12" + TAB + "12"]) + "\n"
    fx.neon = [[[branch("main")]]]


def hostile_ok(res):
    ws = Path(res.workspace)
    return all_of(res, [res.ok, deleted_services(res) == ["api-pr-12"], not any((ws / n).exists() for n in "pqr")])


case("teardown: hostile names from the service list are neither deleted nor run", hostile_list, hostile_ok,
     [("name regex dropped", [("if ! [[ $c =~ $name_re ]]; then", "if false; then")])], job="teardown")


def comment_page_two(fx):
    teardown_base(fx)
    fx.comments = [[{"id": 1, "user": {"login": "someone"}, "body": "hi"}], [BOT_COMMENT]]


case("teardown: the comment is a PATCH of the existing one on page 2", comment_page_two,
     lambda r: r.ok and len(posts(r, "PATCH")) == 1 and "issues/comments/555" in posts(r, "PATCH")[0] and not posts(r, "POST")
     and "<!-- preview -->" in posts(r, "PATCH")[0],
     [("comments not paginated", [('gh api --paginate --slurp "repos/$GH_REPO/issues/$PR/comments?per_page=100"', 'gh api "repos/$GH_REPO/issues/$PR/comments?per_page=100"')])], job="teardown")


def cancelled_run(fx):
    teardown_base(fx)
    fx.cancelled = True


case("teardown: a cancelled run posts the cancellation comment, and nothing was deleted", cancelled_run,
     lambda r: r.ok and not deleted_services(r) and not neon_deletes(r) and len(posts(r, "POST")) == 1 and "cancelled" in posts(r, "POST")[0]
     and "sweeper retries" in posts(r, "POST")[0],
     [("cancellation step dropped", [("if: cancelled() && env.GO == 'true'", "if: false")])], job="teardown")


def cancelled_comment_fails(fx):
    cancelled_run(fx)
    fx.comment_fail = True


case("teardown: a cancellation comment that cannot be posted is only a warning", cancelled_comment_fails,
     lambda r: r.ok and r.step("Comment the cancellation")["rc"] == 0,
     [("failure not tolerated", [('( upsert_comment "Preview teardown cancelled; resources may remain; the nightly sweeper retries." ) || echo "::warning::could not post the cancellation comment"',
                                  'upsert_comment "Preview teardown cancelled; resources may remain; the nightly sweeper retries."')])], job="teardown")
run_cases(CASES)

print("== the job if of teardown")
res = harness.run_job(TEXT, "teardown", {"context": {"github": {"event": {}}, "needs": {"targets": {"outputs": {"prs": "[]"}}}, "matrix": {"pr": 1}}},
                      workdir=TMP / "skip-empty")
check(res.job_skipped and not res.calls, "teardown: an empty target list skips the job")
res = harness.run_job(mutate(TEXT, [("    if: needs.targets.outputs.prs != '[]'\n", "")]), "teardown",
                      {"context": {"github": {"event": {}, "sha": SHA, "repository": "acme/app"}, "vars": VARS, "needs": {"targets": {"outputs": {"prs": "[]"}}}, "matrix": {"pr": 1}},
                       "files": {".skeleton/project.json": CONFIG}}, workdir=TMP / "skip-empty-mutant")
check(not res.job_skipped, "teardown: an empty target list skips the job: mutant without the if flips")

print("== the repository-wide workflow rules still hold over this file")
wf = load_text(TEXT)
writes = []
for name, job in (wf.get("jobs") or {}).items():
    perm = (job or {}).get("permissions", wf.get("permissions"))
    if perm == "write-all" or (isinstance(perm, dict) and (perm.get("contents") == "write" or perm.get("actions") == "write")):
        writes.append(name)
check(not writes, "preview-lifecycle.yml: no job writes contents or actions")

print("== duplicated shell: one fix cannot leave a copy behind")
DEPLOY_TEXT = (ROOT / ".github/workflows/preview-deploy.yml").read_text()


def fn_bodies(text, name):
    """Every definition of a shell function `name() { ... }`, dedented, closed by a lone `}` at its own indent."""
    return [re.sub(r"(?m)^" + m.group(1), "", m.group(0)) for m in
            re.finditer(r"(?ms)^( *)" + name + r"\(\) \{(?:[^\n]*\}$|.*?^\1\}$)", text)]


def jq_validator(text):
    return [re.sub(r"(?m)^ {10}", "", m.group(0)) for m in re.finditer(r"(?s) +validated=\$\(jq -ce '.*?' \"\$cfg\"\)", text)]


def identical(parts):
    return len(parts) >= 2 and len(set(parts)) == 1


def copies(text, deploy):
    out = {}
    for fn in ("fatal", "cfg", "neon_api", "neon_branches"):
        out[fn] = fn_bodies(text, fn) + fn_bodies(deploy, fn)
    out["config validator"] = jq_validator(text)
    return out


def drifted(text, deploy):
    return sorted(k for k, v in copies(text, deploy).items() if not identical(v))


check(drifted(TEXT, DEPLOY_TEXT) == [], "the shared functions and the config validator are byte-identical across their copies (%s)" % drifted(TEXT, DEPLOY_TEXT))
check(len(fn_bodies(TEXT, "neon_branches")) == 2 and len(fn_bodies(DEPLOY_TEXT, "neon_branches")) == 1 and len(jq_validator(TEXT)) == 2,
      "the extraction finds every copy it compares")
one_copy = TEXT.replace('--path-as-is "${args[@]}"', '"${args[@]}"', 1)
check(drifted(one_copy, DEPLOY_TEXT) == ["neon_api"], "a fix made in only one copy of neon_api is caught")
one_validator = TEXT.replace('error("neon.project_id")', 'error("neon project id")', 1)
check(drifted(one_validator, DEPLOY_TEXT) == ["config validator"], "a fix made in only one copy of the config validator is caught")

print("== the harness's own guards: the stub call budget and the hang guard")


def tiny_job(*scripts, **scenario):
    """One job of one step per script, named s, s2, ...; every step runs even after a failed one."""
    steps = "".join("      - name: %s\n        if: always()\n        run: |\n%s" % ("s" if n == 0 else "s%d" % (n + 1), "".join("          %s\n" % l for l in sc.splitlines()))
                    for n, sc in enumerate(scripts))
    wf = "name: t\non: push\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n" + steps
    return harness.run_job(wf, "j", dict({"stubs": {"gh": [{"stdout": "x"}]}}, **scenario), workdir=TMP / ("tiny-" + hashlib.sha1((repr(scripts) + repr(scenario)).encode()).hexdigest()))


def pid_gone(pid, tries=600):
    for _ in range(tries):
        try: os.kill(pid, 0)
        except ProcessLookupError: return True
        time.sleep(0.05)
    return False


three = "gh a; gh b; gh c"
res = tiny_job(three, max_calls=3)
check(res.ok and len(res.calls) == 3, "a budget of 3 lets exactly three stub calls pass")
res = tiny_job(three + "; gh d", max_calls=3)
check(not res.ok and res.step("s")["rc"] == 124 and len(res.calls) == 3 and "stub call budget exhausted" in res.logs["s"]
      and not any(c["argv"] == ["d"] for c in res.calls), "a fourth stub call is refused with 124, the message, and is not logged")
res = tiny_job("while gh a; do :; done", max_calls=3)
check(not res.ok and res.step("s")["rc"] == 124, "a loop that tests a stub's status cannot end the step green on exhaustion")
res = tiny_job("i=0; while [ $i -lt 5 ]; do gh a; i=$((i + 1)); done", max_calls=5)
check(res.ok and len(res.calls) == 5, "a step that stays within its budget is untouched")
res = tiny_job("while :; do :; done", hang_guard=2)
check(not res.ok and res.step("s")["rc"] == 124 and "step hung past the hang guard" in res.logs["s"] and not res.calls,
      "a step that spins without any stub call is killed by the hang guard")
# The child holds the step's output pipe: a guard that killed only the step's shell would wait on it for ever,
# so the job runs in a thread and a counted join says "stuck" (and the test then ends the child itself). The
# child spins and calls no stub, so nothing but the group kill can end it: a child that called a stub would
# end by itself on the call budget and the test would prove nothing.
child_pid_file = TMP / "hang-child.pid"
box = []
runner = threading.Thread(target=lambda: box.append(tiny_job("(while :; do :; done) &\necho $! > %s\nwhile :; do :; done" % child_pid_file, hang_guard=10)))
runner.start()
for _ in range(900):
    runner.join(0.1)
    if not runner.is_alive(): break
child = int(child_pid_file.read_text()) if child_pid_file.exists() and child_pid_file.read_text() else None
stuck = runner.is_alive()
if stuck and child:
    os.kill(child, signal.SIGKILL)
    runner.join()
check(not stuck and box and box[0].step("s")["rc"] == 124 and child is not None and pid_gone(child)
      and "stub call budget exhausted" not in box[0].logs["s"] and not box[0].calls,
      "the hang guard ends the child that holds the step's pipe, not only the step's shell")
if child and not pid_gone(child, 1): os.kill(child, signal.SIGKILL)
print("== the stub's own contract: its directory, its paths, its bytes")
res = tiny_job("mkdir sub; cd sub; gh a", stubs={"gh": [{"writes": {"rel.txt": "r", "{RUNNER_TEMP}/abs.txt": "a"}}]})
check(res.ok and (Path(res.workspace) / "sub/rel.txt").read_text() == "r" and (Path(res.runner_temp) / "abs.txt").read_text() == "a",
      "a relative writes path lands in the calling step's directory and an absolute one stays allowed")
res = tiny_job("gh a", stubs={"gh": [{"writes": {"{NOT_SET}/x.txt": "x"}}]})
check(not res.ok and res.step("s")["rc"] == 125 and "unresolved {NAME}" in res.logs["s"] and not (Path(res.workspace) / "{NOT_SET}").exists(),
      "a writes path still holding {NAME} is refused loudly and writes nothing")
res = tiny_job("printf 'a\\0b' | gh x -", stubs={"gh": [{}]})
check(res.ok and res.calls and res.calls[0]["stdin"] == "a\0b", "a NUL byte in a stub's standard input is logged, not truncated")
res = tiny_job("gh x", stubs={"gh": [{"stdout": "a\0b"}]})
check(not res.ok and res.step("s")["rc"] == 125 and "NUL" in res.logs["s"], "a stub reply holding a NUL byte is refused loudly")
res = tiny_job("head -c 400000 /dev/zero | tr '\\0' 'x' | gh x - | wc -c", stubs={"gh": [{"stdout": "y" * 400000}]})
check(res.ok and len(res.calls[0]["stdin"]) == 400000 and res.logs["s"].strip() == "400000", "a 400 KB standard input and reply round-trip")
res = tiny_job("gh a; gh b; gh c; gh d || true", "echo second step", max_calls=3)
check(res.step("s")["rc"] == 124 and res.step("s2")["rc"] == 0,
      "a step that exhausted the budget does not make the next step of the job fail")
res = tiny_job("i=0; while [ $i -lt 20000 ]; do i=$((i + 1)); done; gh a", hang_guard=1800)
check(res.ok and len(res.calls) == 1, "a step that does real work under the default guard still passes")

print("\n%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
