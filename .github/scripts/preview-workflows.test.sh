#!/usr/bin/env bash
# Tests for the two per-PR preview workflows, preview-build.yml (untrusted) and preview-deploy.yml (trusted):
#   (a) their structure, each rule with a mutant of the real file that must break it;
#   (b) the deploy job's real `run:` text executed offline through preview-harness.py, one scenario per
#       decision, each with a textual mutant of the workflow that must flip the scenario's verdict, plus
#       a few scenarios on the build job.
# Hermetic: every stub answers from a fixture, no network; the real files are only read, every mutant and
# every run lives in a temp dir. What this proves is shell-unit behaviour of the workflow text, not live
# IAM, the real APIs or GitHub's scheduling (docs/previews.md, first-apply runbook).
# Run: bash .github/scripts/preview-workflows.test.sh   (needs PyYAML, jq and python3; exit 2 without)
set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
(cd / && python3 -c 'import yaml') 2>/dev/null || { echo "preview-workflows.test.sh: PyYAML is missing: pip install pyyaml" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || { echo "preview-workflows.test.sh: jq is missing" >&2; exit 2; }
# From /, never the checkout: a yaml.py at a pull request's root must not stand in for PyYAML.
cd / && exec python3 - "$ROOT" <<'PY'
import atexit
import hashlib
import importlib.util
import json
import re
import shutil
import io
import os
import stat
import sys
import tarfile
import tempfile
import threading
import zipfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import yaml

ROOT = Path(sys.argv[1])
BUILD = ROOT / ".github/workflows/preview-build.yml"
DEPLOY = ROOT / ".github/workflows/preview-deploy.yml"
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


BUILD_TEXT, DEPLOY_TEXT = BUILD.read_text(), DEPLOY.read_text()

# ------------------------------------------------------------------ (a) structure

PIN = re.compile(r"[^@]+@[0-9a-f]{40}")
EXPR = re.compile(r"\$\{\{(.*?)\}\}", re.S)
FORBIDDEN_CMD = re.compile(r"(?<![\w-])(eval|scheduler)(?![\w-])|\bsh -c\b|\bbash -c\b|\bdocker (load|run)\b|\brun jobs\b|\boci-archive:")
STATE_MKTEMP = 'mktemp -d "$RUNNER_TEMP/preview-state.XXXXXX"'
LIB_CHECK = "PREVIEW_LIB_SHA"
LIB_STEP = "Write the shared shell functions"
GH_USE = re.compile(r"(?<![\w-])(gh api|recheck|upsert_comment|pr_current|pr_verdict)\b|\$GH_TOKEN")
HEAD_REF = re.compile(r"head_sha|head\.sha|head\.ref")
UNTRUSTED_FIELD = re.compile(r"head_branch|display_title|\.title\b|\.body\b|head_commit|head_ref")
NEON_KEY = "PREVIEW_NEON_API_KEY"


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


def common_problems(wf):
    bad = set()
    jobs = wf.get("jobs") or {}
    every = [(n, s) for n, j in jobs.items() for s in steps_of(j)]
    if (wf.get("defaults") or {}).get("run", {}).get("shell") != "bash":
        bad.add("shell")
    for _, s in every:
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
        if uses.startswith("actions/checkout@") and (s.get("with") or {}).get("persist-credentials") is not False:
            bad.add("persist")
        if "continue-on-error" in s:
            bad.add("continue-on-error")
    if "continue-on-error" in str(wf.get("jobs", {})) and any("continue-on-error" in j for j in jobs.values()):
        bad.add("continue-on-error")
    perms = [wf.get("permissions")] + [j.get("permissions") for j in jobs.values()]
    if any(isinstance(p, dict) and "id-token" in p for p in perms[:1]):
        bad.add("id-token-job")
    for name, j in jobs.items():
        if isinstance(j.get("permissions"), dict) and "id-token" in j["permissions"] and name != "deploy":
            bad.add("id-token-job")
    for path, text in walk(wf):
        if NEON_KEY in text:
            ok_place = (len(path) == 6 and path[0] == "jobs" and path[2] == "steps" and path[4] == "env"
                        and (jobs.get(path[1]) or {}).get("environment") == "preview")
            if not ok_place:
                bad.add("neon-key-scope")
    return bad


def build_problems(text):
    wf = load_text(text)
    bad = common_problems(wf)
    jobs = wf.get("jobs") or {}
    on = wf.get("on", wf.get(True)) or {}
    if on != {"pull_request": {"types": ["opened", "synchronize", "reopened", "labeled"]}}:
        bad.add("build-on")
    if wf.get("permissions") != {"contents": "read"} or any("permissions" in j or "environment" in j for j in jobs.values()):
        bad.add("build-perms")
    if any(re.search(r"secrets\b", e, re.I) for _, t in walk(wf) for e in EXPR.findall(t)):
        bad.add("build-perms")
    if "concurrency" in wf:
        bad.add("build-conc-scope")
    conc = (jobs.get("build") or {}).get("concurrency") or {}
    group = EXPR.sub("7", str(conc.get("group", ""))).lower()
    if not group.startswith("preview-build-") or re.fullmatch(r"preview-[0-9]+", group):
        bad.add("build-group")
    if conc.get("cancel-in-progress") is not True:
        bad.add("build-cancel")
    every = [s for j in jobs.values() for s in steps_of(j)]
    for s in every:
        if str(s.get("uses", "")).startswith("actions/upload-artifact@") and (s.get("with") or {}).get("retention-days") != 1:
            bad.add("build-retention")
        if str(s.get("uses", "")).startswith("actions/cache") or re.search(r"cache-(from|to)|--cache", str(s.get("run", ""))):
            bad.add("build-cache")
        if str(s.get("uses", "")).startswith("actions/checkout@"):
            if (s.get("with") or {}).get("ref") != "${{ github.event.pull_request.head.sha }}":
                bad.add("build-checkout-ref")
    return bad


GO_IF = "env.GO == 'true'"
IF_FRAGMENTS = (
    "vars.PREVIEW_ENABLED == 'true'",
    "github.event.workflow_run.conclusion == 'success'",
    "github.event.workflow_run.event == 'pull_request'",
    "github.event.workflow_run.path == '.github/workflows/preview-build.yml'",
    "github.event.workflow_run.head_repository.id == github.event.repository.id",
    "github.event.workflow_run.pull_requests[0] != null",
)


def deploy_problems(text):
    wf = load_text(text)
    bad = common_problems(wf)
    job = (wf.get("jobs") or {}).get("deploy") or {}
    on = wf.get("on", wf.get(True)) or {}
    if on != {"workflow_run": {"workflows": ["preview build"], "types": ["completed"]}} or wf.get("permissions") != {}:
        bad.add("deploy-on")
    if set(wf.get("jobs") or {}) != {"deploy"}:
        bad.add("deploy-job")
    cond = norm(job.get("if", ""))
    if not all(f in cond for f in IF_FRAGMENTS):
        bad.add("deploy-if")
    if (job.get("environment") != "preview" or job.get("timeout-minutes") != 30
            or job.get("permissions") != {"contents": "read", "actions": "read", "pull-requests": "write", "id-token": "write"}):
        bad.add("deploy-job")
    conc = job.get("concurrency") or {}
    group = EXPR.sub("7", str(conc.get("group", ""))).lower()
    if (group != "preview-7" or "unrouted" in str(conc.get("group", "")) or "||" in str(conc.get("group", ""))
            or conc.get("queue") != "max" or "cancel-in-progress" in conc):
        bad.add("deploy-lock")
    steps = steps_of(job)
    if "GH_TOKEN" in (job.get("env") or {}):
        bad.add("gh-token-scope")
    for s in steps_of(job):
        run = str(s.get("run", ""))
        if "getmembers" in run:
            bad.add("tar-members-list")
        has_token = "GH_TOKEN" in (s.get("env") or {})
        uses_gh = bool(run and GH_USE.search(run))
        if s.get("name") != LIB_STEP and uses_gh != has_token:
            bad.add("gh-token-scope")
        if "source " in run:
            src = run.index("source ")
            if "preview-lib.sh" in run or LIB_CHECK not in run[:src] or 'source "$lib"' not in run:
                bad.add("lib-verify")
        if "RUNNER_TEMP" in run.replace(STATE_MKTEMP, ""):
            bad.add("fixed-temp-path")
    for s in steps:
        if str(s.get("uses", "")).startswith("actions/checkout@"):
            w = s.get("with") or {}
            if w.get("ref") != "${{ github.sha }}":
                bad.add("trusted-checkout")
            if w.get("sparse-checkout-cone-mode") is not False or ".skeleton/project.json" not in str(w.get("sparse-checkout", "")):
                bad.add("trusted-checkout")
        if any(HEAD_REF.search(t) for _, t in walk(s.get("with") or {})):
            bad.add("with-head")
    if any(UNTRUSTED_FIELD.search(e) for _, t in walk(wf) for e in EXPR.findall(t)):
        bad.add("untrusted-field")
    secrets = {m.lower() for _, t in walk(wf) for e in EXPR.findall(t) for m in re.findall(r"secrets\.([\w-]+)", e, re.I)}
    if secrets - {NEON_KEY.lower()} or "secrets" in " ".join(EXPR.findall(json.dumps(wf))).replace("secrets.", ""):
        bad.add("secret-use")
    names = [s.get("name") for s in steps]
    after = False
    for s in steps:
        if after and s.get("name") != "Comment the failure" and GO_IF not in str(s.get("if", "")):
            bad.add("go-guard")
        if s.get("name") == "Decide whether to deploy":
            after = True
    fail = [s for s in steps if s.get("name") == "Comment the failure"]
    if not fail or "failure()" not in str(fail[0].get("if")) or GO_IF not in str(fail[0].get("if")):
        bad.add("go-guard")
    if "Decide whether to deploy" not in names or not any(str(s.get("uses", "")).startswith("google-github-actions/auth@") for s in steps):
        bad.add("deploy-job")
    return bad


def mutate(text, pairs):
    for old, new, *count in pairs:
        assert old in text, "mutant anchor is gone: " + old[:70]
        text = text.replace(old, new, *(count or [1]))
    return text


def structural(label, fn, text, pairs, code):
    got = fn(mutate(text, pairs))
    check(code in got, "%s: mutant breaks %s" % (label, code))


print("== structure: the real files")
check(build_problems(BUILD_TEXT) == set(), "preview-build.yml satisfies every structural rule (%s)" % sorted(build_problems(BUILD_TEXT)))
check(deploy_problems(DEPLOY_TEXT) == set(), "preview-deploy.yml satisfies every structural rule (%s)" % sorted(deploy_problems(DEPLOY_TEXT)))

print("== structure: mutants of the build workflow")
B_STEP = "      - name: Upload metadata\n"
for label, pairs, code in [
    ("build contents: write", [("permissions:\n  contents: read\n\ndefaults", "permissions:\n  contents: write\n\ndefaults")], "build-perms"),
    ("build environment", [("    runs-on: ubuntu-latest\n    timeout-minutes: 30\n    steps:", "    runs-on: ubuntu-latest\n    environment: preview\n    timeout-minutes: 30\n    steps:")], "build-perms"),
    ("build secret", [("          REGION: ${{ vars.PREVIEW_GCP_REGION }}\n", "          REGION: ${{ vars.PREVIEW_GCP_REGION }}\n          LEAK: ${{ secrets.PREVIEW_NEON_API_KEY }}\n")], "build-perms"),
    ("build id-token", [("    timeout-minutes: 30\n    steps:", "    timeout-minutes: 30\n    permissions:\n      id-token: write\n    steps:")], "id-token-job"),
    ("build group folds to the lock", [("group: preview-build-${{", "group: preview-${{")], "build-group"),
    ("build group back at workflow level", [("    concurrency:\n      group: preview-build-${{ github.event.pull_request.number }}\n      cancel-in-progress: true\n", ""),
                                            ("defaults:\n", "concurrency:\n  group: preview-build-${{ github.event.pull_request.number }}\n  cancel-in-progress: true\n\ndefaults:\n")], "build-conc-scope"),
    ("build group is not cancelling", [("cancel-in-progress: true", "cancel-in-progress: false")], "build-cancel"),
    ("build trigger widened", [("types: [opened, synchronize, reopened, labeled]", "types: [opened, synchronize, reopened, labeled, edited]")], "build-on"),
    ("build retention", [("retention-days: 1", "retention-days: 5")], "build-retention"),
    ("build cache step", [(B_STEP, "      - uses: actions/cache@" + "a" * 40 + " # v4.0.0\n" + B_STEP)], "build-cache"),
    ("build cache flag", [("--provenance=false", "--provenance=false --cache-from type=gha")], "build-cache"),
    ("build checks out the merge ref", [("          ref: ${{ github.event.pull_request.head.sha }}\n          persist-credentials: false", "          persist-credentials: false")], "build-checkout-ref"),
    ("build checkout persists", [("persist-credentials: false", "persist-credentials: true")], "persist"),
    ("build action unpinned", [("actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1", "actions/checkout@v7")], "pin"),
    ("build expression in run", [('fail() { echo "::error::$*" >&2; exit 1; }', 'fail() { echo "::error::${{ github.actor }}" >&2; exit 1; }')], "run-expr"),
    ("build docker run", [("docker buildx create", "docker run x; docker buildx create")], "forbidden-cmd"),
    ("build shell", [("    shell: bash", "    shell: sh")], "shell"),
]:
    structural(label, build_problems, BUILD_TEXT, pairs, code)

print("== structure: mutants of the deploy workflow")
LIB_VERIFY_LINE = ('          [ "$(python3 -I -c \'import hashlib, sys; print(hashlib.sha256(open(sys.argv[1], "rb").read()).hexdigest())\' "$lib")" = "$PREVIEW_LIB_SHA" ]'
                   ' || { echo "::error::the shared shell functions changed after they were written" >&2; exit 1; }\n')
GCLOUD = "uses: google-github-actions/setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1"
for label, pairs, code in [
    ("deploy trigger widened", [("types: [completed]", "types: [completed, requested]")], "deploy-on"),
    ("deploy top-level permissions", [("permissions: {}\n\ndefaults", "permissions:\n  contents: read\n\ndefaults")], "deploy-on"),
    ("deploy if drops the path", [("      && github.event.workflow_run.path == '.github/workflows/preview-build.yml'\n", "")], "deploy-if"),
    ("deploy if drops the head repository", [("      && github.event.workflow_run.head_repository.id == github.event.repository.id\n", "")], "deploy-if"),
    ("deploy if drops the routed-PR requirement", [("      && github.event.workflow_run.pull_requests[0] != null\n", "")], "deploy-if"),
    ("deploy lock takes an unrouted group", [("group: preview-${{ github.event.workflow_run.pull_requests[0].number }}", "group: preview-${{ github.event.workflow_run.pull_requests[0].number || format('unrouted-{0}', github.run_id) }}")], "deploy-lock"),
    ("deploy if drops the conclusion", [("      && github.event.workflow_run.conclusion == 'success'\n", "")], "deploy-if"),
    ("deploy writes contents", [("      contents: read\n      actions: read", "      contents: write\n      actions: read")], "deploy-job"),
    ("deploy without an environment", [("    environment: preview\n", "")], "deploy-job"),
    ("deploy timeout", [("timeout-minutes: 30", "timeout-minutes: 60")], "deploy-job"),
    ("deploy lock cancels", [("      queue: max\n", "      queue: max\n      cancel-in-progress: true\n")], "deploy-lock"),
    ("deploy lock without queue max", [("      queue: max\n", "")], "deploy-lock"),
    ("deploy checks out the run's head", [("ref: ${{ github.sha }}", "ref: ${{ github.event.workflow_run.head_sha }}")], "trusted-checkout"),
    ("deploy checkout in cone mode", [("sparse-checkout-cone-mode: false", "sparse-checkout-cone-mode: true")], "trusted-checkout"),
    ("deploy checkout is not sparse", [("          sparse-checkout: .skeleton/project.json\n", "")], "trusted-checkout"),
    ("deploy head sha in a with:", [("          create_credentials_file: true", "          create_credentials_file: true\n          project_id: ${{ github.event.pull_request.head.sha }}")], "with-head"),
    ("deploy reads a title", [("      LOCK_PR:", "      TITLE: ${{ github.event.workflow_run.display_title }}\n      LOCK_PR:")], "untrusted-field"),
    ("deploy reads another secret", [("      NEON_API: https", "      OTHER: ${{ secrets.OTHER }}\n      NEON_API: https")], "secret-use"),
    ("deploy neon key at job scope", [("      NEON_API: https", "      LEAK: ${{ secrets.PREVIEW_NEON_API_KEY }}\n      NEON_API: https")], "neon-key-scope"),
    ("deploy neon key in a with:", [(GCLOUD, GCLOUD + "\n        with:\n          x: ${{ secrets.PREVIEW_NEON_API_KEY }}")], "neon-key-scope"),
    ("deploy neon key without the environment", [("    environment: preview\n", "")], "neon-key-scope"),
    ("deploy id-token at workflow scope", [("permissions: {}\n\ndefaults", "permissions:\n  id-token: write\n\ndefaults")], "id-token-job"),
    ("deploy push step loses its guard", [("      - name: Push the images to Artifact Registry\n        if: env.GO == 'true'\n", "      - name: Push the images to Artifact Registry\n")], "go-guard"),
    ("deploy failure note loses failure()", [("if: failure() && env.GO == 'true'", "if: env.GO == 'true'")], "go-guard"),
    ("deploy checkout persists", [("persist-credentials: false", "persist-credentials: true")], "persist"),
    ("deploy action unpinned", [("setup-gcloud@aa5489c8933f4cc7a4f7d45035b3b1440c9c10db # v3.0.1", "setup-gcloud@v3")], "pin"),
    ("deploy local action", [(GCLOUD, "uses: ./.github/actions/gcloud")], "local-uses"),
    ("deploy continue-on-error", [("      - name: Set up gcloud\n", "      - name: Set up gcloud\n        continue-on-error: true\n")], "continue-on-error"),
    ("deploy expression in run", [('path="branches?limit=100"', 'path="branches?limit=${{ github.run_id }}"')], "run-expr"),
    ("deploy lists every tar member before the cap", [("for m in tf:", "for m in tf.getmembers():")], "tar-members-list"),
    ("deploy docker load", [("          skopeo --version\n", "          docker load -i x.tar\n")], "forbidden-cmd"),
    ("deploy docker run", [("          skopeo --version\n", "          docker run img\n")], "forbidden-cmd"),
    ("deploy eval", [("          skopeo --version\n", '          eval "$x"\n')], "forbidden-cmd"),
    ("deploy sh -c", [("          skopeo --version\n", '          sh -c "$x"\n')], "forbidden-cmd"),
    ("deploy run jobs", [("          skopeo --version\n", "          gcloud run jobs list\n")], "forbidden-cmd"),
    ("deploy scheduler", [("          skopeo --version\n", "          gcloud scheduler jobs list\n")], "forbidden-cmd"),
    ("deploy shell", [("    shell: bash", "    shell: sh")], "shell"),
    ("deploy skopeo reads an archive", [('"oci:$layout"', '"oci-archive:$layout"')], "forbidden-cmd"),
    ("deploy first step sources unchecked", [(LIB_VERIFY_LINE, "")], "lib-verify"),
    ("deploy sources from a fixed path", [('lib="$PREVIEW_STATE/lib.sh"', 'lib="$RUNNER_TEMP/preview-lib.sh"')], "fixed-temp-path"),
    ("deploy state file at a fixed path", [('"$PREVIEW_STATE/urls.tsv"', '"$RUNNER_TEMP/urls.tsv"')], "fixed-temp-path"),
    ("deploy token at job scope", [("      NEON_API: https", "      GH_TOKEN: ${{ github.token }}\n      NEON_API: https")], "gh-token-scope"),
    ("deploy step calling gh without the token", [("          GH_TOKEN: ${{ github.token }}\n", "")], "gh-token-scope"),
    ("deploy token in a step that never calls gh", [(GCLOUD, GCLOUD + "\n        env:\n          GH_TOKEN: ${{ github.token }}")], "gh-token-scope"),
]:
    structural(label, deploy_problems, DEPLOY_TEXT, pairs, code)

# ------------------------------------------------------------------ (b) scenarios

SHA = "1234567890abcdef1234567890abcdef12345678"
OTHER_SHA = "f" * 40
PR, RUN, REPO_ID = 12, 4242, 777
PROJECT, NUMBER, REGION = "acme-previews", "123456789012", "europe-west1"
AR = "%s-docker.pkg.dev/%s/preview" % (REGION, PROJECT)
NEON = "https://console.neon.tech/api/v2/projects/neon-proj-1"
POOLED = "postgres://app_owner:pw@ep-pooler.example/app"
DIRECT = "postgres://app_owner:pw@ep.example/app"
DIGESTS = {"api": "sha256:" + "a" * 64, "web": "sha256:" + "b" * 64}
URL = {s: "https://%s-pr-%d-%s.%s.run.app" % (s, PR, NUMBER, REGION) for s in ("api", "web")}
CONFIG = {"preview": {
    "neon": {"project_id": "neon-proj-1", "base_branch": "preview-base-g1", "database": "app", "role": "app_owner"},
    "env": {"MAIL_TRANSPORT": "log"},
    "services": [
        {"name": "api", "context": ".", "port": 8080, "database": True, "url_env": "API_URL", "env": {"GREETING": "hello"},
         "secrets": {"SESSION_KEY": "preview-session"}},
        {"name": "web", "context": "web", "public": True, "self_url_env": ["APP_URL"], "port": 8080,
         "dockerfile": "web/Dockerfile", "target": "static", "url_build_args": {"VITE_API_URL": "api"}},
    ],
    "max_concurrent": 5}}

ZIPS = TMP / "zips"
ZIPS.mkdir()
_zip_cache = {}
_zip_lock = threading.Lock()


def make_zip(key, entries):
    """entries: list of (name, bytes[, unix mode]). Cached by key; returns (path, size, digest)."""
    with _zip_lock:
        _make_zip(key, entries)
    return _zip_cache[key]


def _make_zip(key, entries):
    if key not in _zip_cache:
        path = ZIPS / (hashlib.sha1(key.encode()).hexdigest() + ".zip")
        with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as zf:
            for name, data, *mode in entries:
                info = zipfile.ZipInfo(name)
                info.compress_type = zipfile.ZIP_DEFLATED
                if mode:
                    info.external_attr = mode[0] << 16
                zf.writestr(info, data)
        raw = path.read_bytes()
        _zip_cache[key] = (str(path), len(raw), "sha256:" + hashlib.sha256(raw).hexdigest())


def make_tar(items):
    """items: (name, kind[, payload]); kind file|dir|symlink|hardlink|fifo. Returns real tar bytes."""
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w", format=tarfile.PAX_FORMAT) as tf:
        for name, kind, *payload in items:
            info = tarfile.TarInfo(name)
            data = payload[0] if payload else b""
            if kind == "dir":
                info.type, info.mode = tarfile.DIRTYPE, 0o755
            elif kind == "symlink":
                info.type, info.linkname = tarfile.SYMTYPE, data
            elif kind == "hardlink":
                info.type, info.linkname = tarfile.LNKTYPE, data
            elif kind == "fifo":
                info.type = tarfile.FIFOTYPE
            elif kind == "sparse":
                # tarfile reports a PAX GNU.sparse member as a regular file whose size is the expanded one
                info.size = len(data)
                info.pax_headers = {"GNU.sparse.major": "0", "GNU.sparse.minor": "1",
                                    "GNU.sparse.map": "0,%d" % len(data), "GNU.sparse.realsize": "1000000"}
            else:
                info.size = len(data)
            tf.addfile(info, io.BytesIO(data) if kind in ("file", "sparse") else None)
    return buf.getvalue()


def blob_name(data):
    return "blobs/sha256/" + hashlib.sha256(data).hexdigest()


def oci_items(tag):
    layer = b"layer-" + tag
    return [("blobs", "dir"), ("blobs/sha256", "dir"), (blob_name(layer), "file", layer),
            ("index.json", "file", b'{"schemaVersion":2,"manifests":[]}'), ("oci-layout", "file", b'{"imageLayoutVersion":"1.0.0"}')]


def oci_tar(tag=b"x"):
    return make_tar(oci_items(tag))


def meta_json(pr=PR, sha=SHA):
    return json.dumps({"pr": pr, "head_sha": sha}).encode()


def pull(**kw):
    base = {"number": PR, "state": "open", "head": {"sha": SHA, "repo": {"id": REPO_ID}}, "base": {"ref": "main"},
            "user": {"login": "dev"}}
    for k, v in kw.items():
        base[k] = v
    return base


LABELED_BY_USER = {"event": "labeled", "label": {"name": "preview"}, "actor": {"type": "User"}, "performed_via_github_app": None}
BOT_COMMENT = {"id": 555, "user": {"login": "github-actions[bot]"}, "body": "<!-- preview -->\nold"}


class Fx:
    """One deploy scenario: defaults for a clean run, edited by a case's setup, rendered by build()."""

    def __init__(self):
        self.payload_prs = [{"number": PR}]
        self.vars = {"PREVIEW_ENABLED": "true", "PREVIEW_GCP_PROJECT_ID": PROJECT, "PREVIEW_GCP_PROJECT_NUMBER": NUMBER,
                     "PREVIEW_GCP_REGION": REGION, "PREVIEW_AR_REPOSITORY": "preview",
                     "PREVIEW_WIF_PROVIDER": "projects/1/locations/global/workloadIdentityPools/p/providers/g",
                     "PREVIEW_DEPLOYER_SA": "deployer@%s.iam.gserviceaccount.com" % PROJECT,
                     "PREVIEW_RUNTIME_SA": "runtime@%s.iam.gserviceaccount.com" % PROJECT}
        self.secrets = {"PREVIEW_NEON_API_KEY": "neon-secret-key"}
        self.run = {"id": RUN, "head_sha": SHA, "conclusion": "success", "event": "pull_request",
                    "path": ".github/workflows/preview-build.yml", "head_repository": {"id": REPO_ID}}
        self.config = json.loads(json.dumps(CONFIG))
        self.meta = meta_json()
        self.zips = {"meta": make_zip("meta", [("meta.json", meta_json())]),
                     "api": make_zip("api", [("api.tar", oci_tar(b"api"))]),
                     "web": make_zip("web", [("web.tar", oci_tar(b"web"))])}
        self.art_over = {}      # artifact name -> field overrides
        self.extra_artifacts = []
        self.drop_artifacts = []
        self.pulls = [pull()]
        self.commit_pulls = [[pull()]]
        self.labels = [[{"name": "bug"}], [{"name": "preview"}]]
        self.events = [[LABELED_BY_USER], [{"event": "commented"}]]
        self.comments = [[], []]
        self.neon1 = [{"branches": [{"id": "br-base-1", "name": "preview-base-g1"}, {"id": "br-other", "name": "preview/777/pr-3"}],
                       "pagination": {"next": "C2"}}]
        self.neon2 = {"branches": [{"id": "br-main", "name": "main"}], "pagination": {}}
        self.create_post = {"stdout_json": {"branch": {"id": "br-new-12", "name": "preview/777/pr-12"}, "operations": [{"id": "op-create-1"}]}}
        self.reset_ops = [{"stdout_json": {"operation": {"id": "op-reset-1", "status": "running"}}},
                          {"stdout_json": {"operation": {"id": "op-reset-1", "status": "finished"}}}]
        self.psql = {"stdout": "1\n"}
        self.pooled, self.direct = POOLED, DIRECT
        self.reset_post = {"stdout_json": {"role": {"name": "app_owner"}, "operations": [{"id": "op-reset-1"}]}}
        self.create_op = {"stdout_json": {"operation": {"id": "op-create-1", "status": "finished"}}}
        self.ops_list = {"stdout_json": {"operations": []}}
        self.pend_ops = [{"stdout_json": {"operation": {"id": "op-pend-1", "status": "finished"}}}]
        self.extra_gh = []
        self.extra_curl = []
        self.extra_gcloud = []
        self.extra_skopeo = []
        self.canary = None

    def artifact(self, name, key):
        path, size, digest = self.zips[key]
        data = {"id": {"meta": 100, "api": 101, "web": 102}[key], "name": name, "size_in_bytes": size, "expired": False,
                "digest": digest, "workflow_run": {"id": RUN, "repository_id": REPO_ID, "head_repository_id": REPO_ID,
                                                   "head_sha": SHA, "head_branch": "x"}}
        data.update(self.art_over.get(name, {}))
        return data

    def artifacts_pages(self):
        arts = [self.artifact("preview-meta", "meta"), self.artifact("preview-image-api", "api"),
                self.artifact("preview-image-web", "web")] + self.extra_artifacts
        arts = [a for a in arts if a["name"] not in self.drop_artifacts]
        return [{"total_count": len(arts), "artifacts": arts[:2]}, {"total_count": len(arts), "artifacts": arts[2:]}]

    def gh_rules(self):
        def paged(path, pages, seq=None):
            slurp = {"match": r"--paginate --slurp [^ ]*" + path}
            slurp.update({"seq": [{"stdout_json": p} for p in seq]} if seq else {"stdout_json": pages})
            return [slurp, {"match": r"api [^-][^ ]*" + path, "stdout_json": pages[0]}]
        return (self.extra_gh + [
            {"match": r"-X (POST|PATCH) ", "stdout": "{}"},
            {"match": r"--paginate --slurp [^ ]*actions/runs/%d/artifacts" % RUN, "stdout_json": self.artifacts_pages()},
            {"match": r"--paginate --slurp [^ ]*commits/%s/pulls" % SHA, "stdout_json": self.commit_pulls},
            {"match": r"--paginate --slurp [^ ]*issues/%d/events" % PR, "stdout_json": self.events},
            {"match": r"[^ ]*issues/%d/events" % PR, "stdout_json": self.events[0]},
            {"match": r"--paginate --slurp [^ ]*issues/%d/comments" % PR, "stdout_json": self.comments},
            {"match": r"[^ ]*issues/%d/comments" % PR, "stdout_json": self.comments[0]},
            {"match": r"--paginate --slurp [^ ]*issues/%d/labels" % PR, "seq": [{"stdout_json": p} for p in self.label_seq()]},
            {"match": r"[^ ]*issues/%d/labels" % PR, "stdout_json": self.labels[0]},
            {"match": r"repos/acme/app/pulls/%d$" % PR, "seq": [{"stdout_json": p} for p in self.pulls]},
        ])

    def label_seq(self):
        return getattr(self, "labels_seq", None) or [self.labels]

    def curl_rules(self):
        rules = list(self.extra_curl)
        for key, art_id in (("meta", 100), ("api", 101), ("web", 102)):
            rules.append({"match": r"artifacts/%d/zip" % art_id, "serve_file": self.zips[key][0]})
        rules += [
            {"match": r"-X POST .*/projects/neon-proj-1/branches$", "seq": [self.create_post]},
            dict(self.reset_post, match=r"-X POST .*reset_password$"),
            dict(self.create_op, match=r"operations/op-create-1$"),
            {"match": r"operations/op-reset-1$", "seq": self.reset_ops},
            {"match": r"operations/op-pend-1$", "seq": self.pend_ops},
            dict(self.ops_list, match=r"operations\?limit=1000$"),
            {"match": r"pooled=true$", "stdout_json": {"uri": self.pooled}},
            {"match": r"pooled=false$", "stdout_json": {"uri": self.direct}},
            {"match": r"-X DELETE .*branches/br-(new|own)-12$", "stdout": "{}"},
            {"match": r"branches\?limit=100&cursor=C2$", "stdout_json": self.neon2},
            {"match": r"branches\?limit=100$", "seq": [{"stdout_json": r} for r in self.neon1]},
        ]
        return rules

    def build(self):
        gcloud = list(self.extra_gcloud) + [
            {"match": r"^auth print-access-token", "stdout": "ya29.token\n"},
            {"match": r"^run deploy"},
            {"match": r"^run services describe (\w+)-pr-12", "stdout": "x"},
            {"match": r"^run services add-iam-policy-binding"},
        ]
        gcloud[-2] = {"match": r"^run services describe api-pr-12", "stdout": URL["api"] + "\n"}
        gcloud.insert(-1, {"match": r"^run services describe web-pr-12", "stdout": URL["web"] + "\n"})
        skopeo = list(self.extra_skopeo) + [{"match": r"^--version", "stdout": "skopeo version 1.16.0\n"}, {"match": r"^copy"},
                  {"match": r"^inspect .*/api:pr-12-", "stdout": DIGESTS["api"] + "\n"},
                  {"match": r"^inspect .*/web:pr-12-", "stdout": DIGESTS["web"] + "\n"}]
        github = {"repository": "acme/app", "run_id": 900, "sha": "d" * 40, "token": "gh-token", "server_url": "https://github.com",
                  "event": {"repository": {"id": REPO_ID, "default_branch": "main"},
                            "workflow_run": dict(self.run, pull_requests=self.payload_prs, repository={"id": REPO_ID})}}
        return {"context": {"github": github, "vars": self.vars, "secrets": self.secrets},
                "files": {".skeleton/project.json": self.config},
                "stubs": {"gh": self.gh_rules(), "curl": self.curl_rules(), "gcloud": gcloud, "skopeo": skopeo,
                          "psql": [self.psql]}}


def bodies(res):
    return [" ".join(c["argv"]) for c in res.calls_of("gh", r"-X (POST|PATCH) ")]


def comment_calls(res, verb=None):
    return [c for c in res.calls_of("gh") if re.search(r"-X %s " % (verb or "(POST|PATCH)"), " ".join(c["argv"])) and "comments" in " ".join(c["argv"])]


def deploys(res):
    return res.calls_of("gcloud", r"^run deploy")


def pushes(res):
    return res.calls_of("skopeo", r"^copy")


def neon_creates(res):
    return res.calls_of("curl", r"-X POST .*/projects/neon-proj-1/branches$")


def no_deploy(res):
    return not deploys(res) and not pushes(res)


class Case:
    def __init__(self, name, setup, expect, mutants=(), patch=(), job="deploy", text=None, fx=Fx):
        self.name, self.setup, self.expect, self.mutants, self.patch = name, setup, expect, list(mutants), list(patch)
        self.job, self.text, self.fx = job, text, fx


def run_variant(case, label, pairs):
    base_text = case.text or DEPLOY_TEXT
    try:
        text = mutate(base_text, case.patch + list(pairs))
    except AssertionError as exc:
        res = harness.Result()
        res.root = str(TMP)
        res.logs["mutant"] = str(exc)
        res.anchor_error = True
        return label, False, res
    fx = case.fx()
    case.setup(fx)
    res = harness.run_job(text, case.job, fx.build(), workdir=TMP / ("run-" + hashlib.sha1((case.name + label).encode()).hexdigest()))
    res.fx = fx
    try:
        verdict = bool(case.expect(res))
    except Exception as exc:  # an expectation that cannot even be evaluated is a failed expectation
        verdict = False
        res.logs["expectation error"] = repr(exc)
    return label, verdict, res


def run_cases(cases):
    jobs = []
    for case in cases:
        jobs.append((case, "base", []))
        for mlabel, pairs in case.mutants:
            jobs.append((case, "mutant: " + mlabel, pairs))
    with ThreadPoolExecutor(max_workers=16) as pool:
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
    print("       ok=%s env=%s" % (res.ok, {k: v for k, v in res.env.items() if k in ("GO", "PR")}))
    for s in res.steps:
        print("       step %-48s ran=%s rc=%s %s" % (s["name"][:48], s["ran"], s["rc"], s["reason"]))
    for name, log in res.logs.items():
        if log.strip():
            print("       -- %s:\n         %s" % (name, log.strip()[-600:].replace("\n", "\n         ")))
    print("       calls: %s" % [(c["cmd"], " ".join(c["argv"])[:90]) for c in res.calls][-12:])


def parse_env(argv_item):
    """'^##^A=1##B=2' -> {'A': '1', 'B': '2'}"""
    return dict(p.split("=", 1) for p in argv_item[len("^##^"):].split("##"))


def deploy_args(res, svc):
    for c in deploys(res):
        if c["argv"][2] == svc + "-pr-12":
            return c["argv"]
    return None


def all_of(res, parts):
    """all(parts), naming the failed clauses in the run's log so a red case says which."""
    bad = [i for i, v in enumerate(parts) if not v]
    if bad:
        res.logs["failed clauses"] = str(bad)
        res.logs["unmatched"] = str([c["cmd"] + " " + " ".join(c["argv"]) for c in res.calls if c["unmatched"]])
    return not bad


def happy(res):
    api, web = deploy_args(res, "api"), deploy_args(res, "web")
    if not (res.ok and res.env.get("GO") == "true" and api and web and len(deploys(res)) == 2):
        return False
    api_env = parse_env(api[api.index("--set-env-vars") + 1])
    web_env = parse_env(web[web.index("--set-env-vars") + 1])
    order = [c["argv"][2] for c in deploys(res)]
    copies = [" ".join(c["argv"]) for c in pushes(res)]
    first_cloud = next(i for i, c in enumerate(res.calls) if c["cmd"] in ("gcloud", "skopeo"))
    auth_idx = [s["name"] for s in res.steps].index("Authenticate to Google Cloud")
    pre_auth = {s["name"] for s in res.steps[:auth_idx]}
    return all_of(res, [
        res.group == "preview-12", order == ["api-pr-12", "web-pr-12"],
        "%s/api@%s" % (AR, DIGESTS["api"]) in api, "%s/web@%s" % (AR, DIGESTS["web"]) in web,
        api_env == {"MAIL_TRANSPORT": "log", "GREETING": "hello", "DATABASE_URL": POOLED, "PREVIEW_PR": "12"},
        web_env == {"MAIL_TRANSPORT": "log", "APP_URL": URL["web"], "API_URL": URL["api"], "PREVIEW_PR": "12"},
        api[api.index("--set-secrets") + 1] == "^##^SESSION_KEY=preview-session:latest", "--clear-secrets" in web,
        "--no-allow-unauthenticated" in api, "--allow-unauthenticated" in web,
        "managed-by=oss-skeleton-preview,preview-pr=12" in api, "--min-instances" in api,
        len(res.calls_of("gcloud", r"add-iam-policy-binding api-pr-12 .*roles/run.invoker")) == 1,
        not res.calls_of("gcloud", r"add-iam-policy-binding web-pr-12"),
        any(" oci:%s/oci/api " % res.env["ART_DIR"] in c + " " and "docker://%s/api:pr-12-12345678" % AR in c and "--dest-creds oauth2accesstoken:ya29.token" in c for c in copies),
        not any("oci-archive" in c or ".tar" in c for c in copies),
        not res.calls_of("curl", r"-X DELETE"),
        all("--max-filesize" in c["argv"] for c in res.calls_of("curl", r"artifacts/\d+/zip")), len(res.calls_of("curl", r"artifacts/\d+/zip")) == 3,
        not (Path(res.env["PREVIEW_STATE"]) / "artifacts" / "preview-image-api" / "api.tar").exists(),
        len(res.calls_of("skopeo", r"^inspect")) == 2, res.calls_of("skopeo", r"^--version"),
        POOLED in res.masks and DIRECT in res.masks and "ya29.token" in res.masks,
        len(neon_creates(res)) == 1, len(res.calls_of("psql", r"select 1 from _preview.ready")) == 1,
        len(res.calls_of("curl", r"operations/op-reset-1$")) == 2, len(comment_calls(res, "POST")) == 1,
        "web-pr-12" in " ".join(bodies(res)) and URL["web"] in " ".join(bodies(res)),
        not [c for c in res.calls if c["unmatched"]],
        first_cloud >= 0 and all(c["step"] not in pre_auth for c in res.calls if c["cmd"] in ("gcloud", "skopeo")),
    ])


def quiet(res):
    """A refusal that ends green: nothing built, pushed or commented."""
    return res.ok and res.env.get("GO") == "false" and no_deploy(res) and not neon_creates(res) and not comment_calls(res)


def refused(res):
    return not res.ok and no_deploy(res) and not neon_creates(res) and res.env.get("GO") != "true"


def gh_sub(old, new):
    return (old, new)


PAGINATED = lambda path: ('gh api --paginate --slurp "repos/$GH_REPO/%s?per_page=100"' % path, 'gh api "repos/$GH_REPO/%s?per_page=100"' % path)
CASES = []


def case(name, setup, expect, mutants=(), **kw):
    CASES.append(Case(name, setup, expect, mutants, **kw))


def set_attr(**kw):
    def apply(fx):
        for k, v in kw.items():
            setattr(fx, k, v)
    return apply


def delete_line(text):
    return (text, "")


print("== scenarios: a clean deploy")
case("clean deploy: artifacts, push, Neon, services in order, argv, masks, comment", lambda fx: None, happy,
     [("downloads unbounded", [('curl -fsSL --max-filesize "$size" -H', "curl -fsSL -H")]),
      ("the cleanup deletes a completed branch", [("          doomed=false\n\n      - name: Deploy the Cloud Run services", "\n      - name: Deploy the Cloud Run services")])])

print("== scenarios: routing")
LOCK_CHECK = '          [ "$LOCK_PR" = "$PR" ] || fatal "lock pull request $LOCK_PR differs from the metadata\'s $PR"\n'
PAYLOAD_EQ = '          [ "${payload[0]}" = "$PR" ] || fatal "payload pull request ${payload[0]} differs from the metadata\'s $PR"\n'
PAYLOAD_LE1 = '          [ "${#payload[@]}" -eq 1 ] || fatal "the workflow run names ${#payload[@]} pull requests, not exactly one"\n'
ENTRY_CHECKS = ('          [ -n "$entry" ] || fatal "commit $SHA is not part of pull request $PR"\n'
                '          [ "$(printf \'%s\' "$entry" | pr_verdict)" = ok ] || fatal "pull request $PR disagrees with its commit listing"\n')
case("routing: the metadata's PR differs from the lock's PR is refused",
     set_attr(payload_prs=[{"number": 13}]), refused,
     [("no lock or payload comparison", [(LOCK_CHECK, ""), (PAYLOAD_EQ, "")])])
case("routing: a payload naming two pull requests is refused",
     set_attr(payload_prs=[{"number": 12}, {"number": 13}]), refused,
     [("no count check", [(PAYLOAD_LE1, "")])])
case("routing: commits->pulls listing another PR only is refused",
     set_attr(commit_pulls=[[pull(number=99)]]), refused,
     [("no commit listing check", [(ENTRY_CHECKS, "")])])
case("routing: commits->pulls listing nothing is refused",
     set_attr(commit_pulls=[[]]), refused,
     [("no commit listing check", [(ENTRY_CHECKS, "")])])
case("routing: commits->pulls listing this PR among two is allowed",
     set_attr(commit_pulls=[[pull(number=99)], [pull()]]), happy)
case("routing: an empty payload is skipped by the job's if, never run under an unrouted lock",
     set_attr(payload_prs=[]), lambda r: r.job_skipped and not r.calls and "unrouted" not in str(r.group),
     [("routed-PR requirement dropped", [("      && github.event.workflow_run.pull_requests[0] != null\n", "")])])
case("routing: an empty payload is refused by the decision step even when the job's if is bypassed",
     set_attr(payload_prs=[]), refused,
     [("payload count unchecked", [(PAYLOAD_LE1, ""), (PAYLOAD_EQ, ""), (LOCK_CHECK, "")])],
     patch=[("      && github.event.workflow_run.pull_requests[0] != null\n", "")])


print("== scenarios: what the API says now")
case("closed PR: no deploy, run stays green",
     set_attr(pulls=[pull(state="closed")]), quiet,
     [("closed never detected", [('if .state != "open" then "closed"', 'if false then "closed"')])])
case("head moved: superseded, no deploy",
     lambda fx: (setattr(fx, "pulls", [pull(head={"sha": OTHER_SHA, "repo": {"id": REPO_ID}})]),
                 setattr(fx, "commit_pulls", [[pull(head={"sha": OTHER_SHA, "repo": {"id": REPO_ID}})]])),
     lambda r: quiet(r) and "superseded" in "".join(r.logs.values()),
     [("superseded never detected", [('elif .head.sha != $sha then "superseded"', 'elif false then "superseded"')])])
case("label missing: no deploy",
     set_attr(labels=[[{"name": "bug"}]]), quiet,
     [("label never required", [('|| stop "pull request $PR has no preview label"', "|| true")])])
case("label applied by a Bot: no deploy",
     set_attr(events=[[dict(LABELED_BY_USER, actor={"type": "Bot"})]]), quiet,
     [("actor type ignored", [('(.actor.type == "User" and .performed_via_github_app == null)', "(.performed_via_github_app == null)")])])
case("label applied through an App: no deploy",
     set_attr(events=[[dict(LABELED_BY_USER, performed_via_github_app={"id": 5})]]), quiet,
     [("app ignored", [('(.actor.type == "User" and .performed_via_github_app == null)', '(.actor.type == "User")')])])
case("label event on page 2 (a Bot labeled last): no deploy",
     set_attr(events=[[LABELED_BY_USER], [dict(LABELED_BY_USER, actor={"type": "Bot"})]]), quiet,
     [("events not paginated", [PAGINATED("issues/$PR/events")])])
case("label found on page 2 of the labels: deploys",
     lambda fx: None, happy,
     [("labels not paginated (decision)", [(
         'labels=$(gh api --paginate --slurp "repos/$GH_REPO/issues/$PR/labels?per_page=100") || fatal "cannot read the labels of $PR"\n          printf',
         'labels=$(gh api "repos/$GH_REPO/issues/$PR/labels?per_page=100") || fatal "cannot read the labels of $PR"\n          printf')])])
case("fork head repository: no deploy",
     lambda fx: (setattr(fx, "pulls", [pull(head={"sha": SHA, "repo": {"id": 888}})]),
                 setattr(fx, "commit_pulls", [[pull(head={"sha": SHA, "repo": {"id": 888}})]])), quiet,
     [("fork never detected", [('elif (.head.repo.id // 0) != ($repo | tonumber) then "fork"', 'elif false then "fork"')])])
case("dependabot author: no deploy",
     lambda fx: (setattr(fx, "pulls", [pull(user={"login": "dependabot[bot]"})]),
                 setattr(fx, "commit_pulls", [[pull(user={"login": "dependabot[bot]"})]])), quiet,
     [("dependabot allowed", [('elif .user.login == "dependabot[bot]" then "bot"', 'elif false then "bot"')])])
case("base branch is not the default: no deploy",
     lambda fx: (setattr(fx, "pulls", [pull(base={"ref": "dev"})]), setattr(fx, "commit_pulls", [[pull(base={"ref": "dev"})]])), quiet,
     [("base ignored", [('elif .base.ref != $def then "base"', 'elif false then "base"')])])

print("== scenarios: the job's own if")


def skipped(res):
    return res.job_skipped and not res.calls


def run_field(**kw):
    def apply(fx):
        fx.run.update(kw)
    return apply


case("a run of another workflow file: job skipped", run_field(path=".github/workflows/evil.yml"), skipped,
     [("path ignored", [("      && github.event.workflow_run.path == '.github/workflows/preview-build.yml'\n", "")])])
case("a failed build: job skipped", run_field(conclusion="failure"), skipped,
     [("conclusion ignored", [("      && github.event.workflow_run.conclusion == 'success'\n", "")])])
case("a run that is not a pull_request: job skipped", run_field(event="push"), skipped,
     [("event ignored", [("      && github.event.workflow_run.event == 'pull_request'\n", "")])])
case("a run from a fork repository: job skipped", run_field(head_repository={"id": 888}), skipped,
     [("head repository ignored", [("      && github.event.workflow_run.head_repository.id == github.event.repository.id\n", "")])])
case("previews disabled: job skipped", lambda fx: fx.vars.update(PREVIEW_ENABLED="false"), skipped,
     [("switch ignored", [("      vars.PREVIEW_ENABLED == 'true'\n      && ", "      ")])])

print("== scenarios: artifacts")
APPLY = lambda **kw: (lambda fx: fx.art_over.update(kw))
case("artifact head_sha differs from the run's: refused",
     lambda fx: fx.art_over.update({"preview-image-api": {"workflow_run": {"id": RUN, "repository_id": REPO_ID, "head_repository_id": REPO_ID, "head_sha": OTHER_SHA}}}),
     refused,
     [("head_sha unchecked", [('                | need(.workflow_run.head_sha == $sha; "artifact head_sha differs: " + .name)\n', "")])])
case("artifact from another run: refused",
     lambda fx: fx.art_over.update({"preview-image-api": {"workflow_run": {"id": 1, "repository_id": REPO_ID, "head_repository_id": REPO_ID, "head_sha": SHA}}}),
     refused,
     [("run id unchecked", [('                | need(.workflow_run.id == ($run | tonumber); "artifact is from another run: " + .name)\n', "")])])
case("artifact from another repository: refused",
     lambda fx: fx.art_over.update({"preview-image-api": {"workflow_run": {"id": RUN, "repository_id": 1, "head_repository_id": REPO_ID, "head_sha": SHA}}}),
     refused,
     [("repository unchecked", [('                | need(.workflow_run.repository_id == ($repo | tonumber); "artifact repository differs: " + .name)\n', "")])])
case("artifact built from a fork's head repository: refused",
     lambda fx: fx.art_over.update({"preview-image-api": {"workflow_run": {"id": RUN, "repository_id": REPO_ID, "head_repository_id": 1, "head_sha": SHA}}}),
     refused,
     [("head repository unchecked", [('                | need(.workflow_run.head_repository_id == ($repo | tonumber); "artifact head repository differs: " + .name)\n', "")])])
case("expired artifact: refused",
     APPLY(**{}) if False else (lambda fx: fx.art_over.update({"preview-image-api": {"expired": True}})), refused,
     [("expiry unchecked", [('need(.expired == false; "artifact expired: " + .name)', 'need(true; "x")')])])
case("metadata head_sha differs from the run's: refused",
     lambda fx: fx.zips.update(meta=make_zip("meta-other-sha", [("meta.json", meta_json(sha=OTHER_SHA))])) or fx.art_over.update({}), refused,
     [("metadata sha unchecked", [('          [ "$meta_sha" = "$SHA" ] || fatal "meta.json head_sha differs from the workflow run\'s"\n', "")])])


def digest_mismatch(fx):
    fx.art_over["preview-image-api"] = {"digest": "sha256:" + "0" * 64}


case("digest mismatch: refused", digest_mismatch, refused,
     [("digest unchecked", [('if "sha256:" + sha.hexdigest() != digest:', "if False:")])])


def size_mismatch(fx):
    fx.art_over["preview-image-api"] = {"size_in_bytes": fx.zips["api"][1] + 5}


case("size differs from the API's: refused", size_mismatch, refused,
     [("size unchecked", [("if total != size:", "if False:")])])


def oversize(fx):
    fx.art_over["preview-image-api"] = {"size_in_bytes": 5 * 2 ** 30}


case("oversize artifact: refused", oversize, refused,
     [("no size cap", [(" and .size_in_bytes <= $cap", ""), ("if total != size:", "if False:")])])


def bomb(fx):
    fx.zips["api"] = make_zip("bomb", [("api.tar", oci_tar(b"api"))])


case("zip that expands past the cap: refused", bomb, refused, [("no expansion cap", [
    ("if files[0].file_size > cap:", "if False:"), ("if written > cap:", "if False:")])],
     patch=[('ARTIFACT_MAX_BYTES: "4294967296"', 'ARTIFACT_MAX_BYTES: "1000"')])
case("zip with a '..' directory entry: refused",
     lambda fx: fx.zips.update(api=make_zip("dotdot", [("../", b""), ("api.tar", oci_tar(b"api"))])), refused,
     [("dotdot allowed", [(' or ".." in parts', "")])])
case("zip with an absolute directory entry: refused",
     lambda fx: fx.zips.update(api=make_zip("abs", [("/tmp/evil/", b""), ("api.tar", oci_tar(b"api"))])), refused,
     [("absolute allowed", [('entry.startswith("/") or ', "")])])
case("zip whose image is a symlink entry: refused",
     lambda fx: fx.zips.update(api=make_zip("symlink", [("api.tar", oci_tar(b"api"), stat.S_IFLNK | 0o777)])), refused,
     [("symlink allowed", [("if stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR):", "if False:")])])
case("zip holding a second file next to the image: refused",
     lambda fx: fx.zips.update(api=make_zip("two", [("api.tar", oci_tar(b"api")), ("extra", b"x")])), refused,
     [("any file allowed", [("if [i.filename for i in files] != [expected]:", "if False:")])])
case("an artifact named outside the contract: refused",
     lambda fx: fx.extra_artifacts.append(dict(fx.artifact("preview-image-api", "api"), id=103, name="evil-artifact")), refused,
     [("names unchecked", [('            | need($names | all(test("^preview-(meta|image-[a-z][a-z0-9-]*)$")); "unexpected artifact name")\n', "")])])
case("a duplicated artifact name: refused",
     lambda fx: fx.extra_artifacts.extend([dict(fx.artifact("preview-image-api", "api"), id=103, name="preview-image-extra"),
                                           dict(fx.artifact("preview-image-api", "api"), id=104, name="preview-image-extra")]), refused,
     [("duplicates allowed", [('need(($names | length) == ($names | unique | length); "duplicate artifact name")', 'need(true; "x")')])])
case("an image artifact for a service main does not list is ignored",
     lambda fx: fx.extra_artifacts.append(dict(fx.artifact("preview-image-api", "api"), id=103, name="preview-image-newsvc")), happy)
def behind_main(r):
    return (r.ok and no_deploy(r) and not neon_creates(r) and not r.calls_of("gcloud")
            and any("rebase on the default branch" in b and "no image for web" in b for b in bodies(r)))


case("a build missing an image main lists: rebase comment, nothing deployed, green",
     set_attr(drop_artifacts=["preview-image-web"]), behind_main,
     [("missing image fails the run", [('          printf \'%s\' "$missing" > "$PREVIEW_STATE/missing-images.txt"\n',
                                         '          [ -z "$missing" ] || fatal "an image artifact main lists is missing"\n')]),
      ("missing image never commented", [('            upsert_comment "Preview not deployed: rebase on the default branch', '            echo "Preview not deployed: rebase on the default branch')])])
case("a missing image on a closed pull request: no comment, green",
     lambda fx: (fx.drop_artifacts.append("preview-image-web"), fx.pulls.__setitem__(0, pull(state="closed"))), lambda r: r.ok and not comment_calls(r),
     [("comment before routing", [('          pull=$(gh api "repos/$GH_REPO/pulls/$PR") || fatal "cannot read pull request $PR"\n          verdict=',
                                   '          upsert_comment "rebase on the default branch"\n          pull=$(gh api "repos/$GH_REPO/pulls/$PR") || fatal "cannot read pull request $PR"\n          verdict=')])])
case("no metadata artifact: nothing to deploy, green",
     set_attr(drop_artifacts=["preview-meta"]), quiet,
     [("missing metadata fails", [('stop "the build produced no preview-meta artifact; nothing to deploy"', 'fatal "x"')])])
case("an artifact download that fails: refused",
     lambda fx: fx.extra_curl.insert(0, {"match": r"artifacts/101/zip", "rc": 22}), refused)

print("== scenarios: config and shell safety")
EMPTY_GUARD = [("for v in PROJECT PROJECT_NUMBER REGION AR_REPO RUNTIME_SA WIF_PROVIDER DEPLOYER_SA; do", "for v in WIF_PROVIDER; do"),
               ('          check() { [[ $2 =~ $3 ]] || { echo "::error::$1 is malformed" >&2; exit 1; }; }', "          check() { :; }")]


def none_called(res):
    return not res.ok and not res.calls


case("empty PROJECT is refused before any call", lambda fx: fx.vars.update(PREVIEW_GCP_PROJECT_ID=""), none_called,
     [("no empty check", EMPTY_GUARD)])
case("empty REGION is refused before any call", lambda fx: fx.vars.update(PREVIEW_GCP_REGION=""), none_called,
     [("no empty check", EMPTY_GUARD)])
case("a malformed project number is refused before any call", lambda fx: fx.vars.update(PREVIEW_GCP_PROJECT_NUMBER="1;touch x"), none_called,
     [("no format check", EMPTY_GUARD)])


def bad_secret(fx):
    fx.config["preview"]["services"][0]["secrets"] = {"SESSION_KEY": "prod-session"}


case("a secret id without the preview- prefix is refused", bad_secret, refused,
     [("prefix unchecked", [("preview-[a-z0-9-]{1,240}", "[a-z0-9-]{1,240}", -1)])])


def hostile(fx):
    fx.config["preview"]["services"][0]["env"] = {"A": "$(touch p)", "B": "x; touch q", "C": "`touch r`", "D": "a && b | c"}


def hostile_ok(res):
    api = deploy_args(res, "api")
    if not (res.ok and api):
        return False
    env = parse_env(api[api.index("--set-env-vars") + 1])
    workspace = Path(res.workspace)
    return (env["A"] == "$(touch p)" and env["B"] == "x; touch q" and env["C"] == "`touch r`" and env["D"] == "a && b | c"
            and not any((workspace / n).exists() for n in "pqr"))


case("hostile config values arrive as single argv items and run nothing", hostile, hostile_ok,
     [("deploy through a shell", [('"${args[@]}"\n', 'sh -c "${args[*]}"\n')])])


def delimiter_value(fx):
    fx.config["preview"]["env"] = {"MAIL_TRANSPORT": "a##b"}


case("a value holding the ## delimiter is refused", delimiter_value, refused,
     [("delimiter allowed", [('"##|#$|[\\\\x00-\\\\x1f]"', '"[\\\\x00-\\\\x1f]"')])])
case("a value ending in # is refused",
     lambda fx: fx.config["preview"]["env"].update(MAIL_TRANSPORT="a#"), refused,
     [("trailing # allowed", [('"##|#$|[\\\\x00-\\\\x1f]"', '"##|[\\\\x00-\\\\x1f]"')])])
case("option-shaped base branch is refused", lambda fx: fx.config["preview"]["neon"].update(base_branch="-rf"), refused,
     [("leading dash allowed", [('"^[A-Za-z0-9][A-Za-z0-9._-]{0,62}$"', '"^[A-Za-z0-9._-]{1,63}$"')])])
case("an invalid config (bad service name) is refused", lambda fx: fx.config["preview"]["services"][0].update(name="API_x"), refused)
case("a missing preview block is refused", lambda fx: fx.config.pop("preview"), refused)

print("== scenarios: preview data mode")
DATA_RULE = '(if ($p | has("data") | not) or ($p.data == "demo") or ($p.data == "copy-staging") then empty else "data" end),'
PUBLIC_RULE = '(if ($p.data == "copy-staging") and ($s.public == true) then "public of " + ($s.name | tostring) + " on copy-staging data" else empty end),'


def copy_staging(public_web):
    def apply(fx):
        fx.config["preview"]["data"] = "copy-staging"
        fx.config["preview"]["services"][1]["public"] = public_web
    return apply


def names_mode(phrase, other):
    def expect(res):
        text = " ".join(bodies(res))
        return all_of(res, [res.ok, res.env.get("GO") == "true", len(deploys(res)) == 2,
                            phrase in text, other not in text])
    return expect


case("an unknown data value is refused", lambda fx: fx.config["preview"].update(data="staging"), refused,
     [("data unchecked", [(DATA_RULE, "")])])
case("a non-string data value is refused", lambda fx: fx.config["preview"].update(data=True), refused,
     [("data unchecked", [(DATA_RULE, "")])])
case("copy-staging with a public service is refused", copy_staging(True), refused,
     [("public allowed on copy-staging", [(PUBLIC_RULE, "")])])
case("copy-staging with no public service deploys, and the comment names a copy of staging data",
     copy_staging(False), names_mode("(a copy of staging data from `preview-base-g1`)", "demo data"),
     [("comment hardcodes demo", [('mode="a copy of staging data"', 'mode="demo data"')])])
case("an explicit demo with a public service deploys, and the comment names demo data",
     lambda fx: fx.config["preview"].update(data="demo"), names_mode("(demo data from `preview-base-g1`)", "staging"),
     [("demo refused", [('($p.data == "demo") or ', "")])])
case("an absent data key deploys as demo, and the comment names demo data", lambda fx: None,
     names_mode("(demo data from `preview-base-g1`)", "staging"),
     [("absent refused", [('($p | has("data") | not) or ', "")])])
case("an explicit null data value is refused, as render refuses it", lambda fx: fx.config["preview"].update(data=None), refused,
     [("null read as absent", [('($p | has("data") | not)', '($p.data == null)')])])
case("an empty Neon key is refused before any Neon call", lambda fx: fx.secrets.update(PREVIEW_NEON_API_KEY=""),
     lambda r: not r.ok and not r.calls_of("curl", "neon.tech") and no_deploy(r),
     [("key unchecked", [('          [ -n "$NEON_API_KEY" ] || fatal "the Neon API key is empty"\n          NEON_PROJECT=$(cfg \'.neon.project_id\')\n          branches=$(neon_branches)',
                          "          NEON_PROJECT=$(cfg '.neon.project_id')\n          branches=$(neon_branches)")])])

print("== scenarios: Cloud Run sizing")
CPU_RULE = '(re($s.cpu; "^[1-9]$") and (["1", "2", "4", "6", "8"] | index($s.cpu)) != null)'
MEM_MAX = " and mib($mem) <= $b[1]"
MEM_MIN = " and mib($mem) >= $b[0]"


def sized(**kw):
    def apply(fx):
        fx.config["preview"]["services"][0].update(kw)
    return apply


def flag(argv, name):
    return argv[argv.index(name) + 1]


def sized_ok(cpu, memory):
    def expect(res):
        api = deploy_args(res, "api")
        return bool(res.ok and api and len(deploys(res)) == 2 and flag(api, "--cpu") == cpu and flag(api, "--memory") == memory)
    return expect


case("sizing: a fractional cpu is refused before any call", sized(cpu="0.5"), none_called,
     [("any cpu string", [(CPU_RULE, "true")])])
case("sizing: a cpu outside 1, 2, 4, 6, 8 is refused before any call", sized(cpu="3"), none_called,
     [("any digit", [(' and (["1", "2", "4", "6", "8"] | index($s.cpu)) != null', "")])])
case("sizing: memory over the cpu's bound is refused before any call", sized(memory="5Gi"), none_called,
     [("no upper bound", [(MEM_MAX, "")])])
case("sizing: memory under 512Mi is refused before any call", sized(memory="256Mi"), none_called,
     [("no lower bound", [(MEM_MIN, "")])])
case("sizing: 4 cpu with the default memory is refused (the default is under that cpu's minimum)", sized(cpu="4"), none_called,
     [("no lower bound", [(MEM_MIN, "")])])
case("sizing: the boundary 1 cpu and 4Gi is allowed", sized(cpu="1", memory="4Gi"), sized_ok("1", "4Gi"))
case("sizing: 4 cpu with 2Gi is allowed", sized(cpu="4", memory="2Gi"), sized_ok("4", "2Gi"))
case("sizing: 2 cpu with 8Gi is allowed", sized(cpu="2", memory="8Gi"), sized_ok("2", "8Gi"))


def unsized(fx):
    for k in ("port", "cpu", "memory"):
        fx.config["preview"]["services"][0].pop(k, None)


def defaults_passed(res):
    api = deploy_args(res, "api")
    return bool(res.ok and api and flag(api, "--cpu") == "1" and flag(api, "--memory") == "512Mi" and flag(api, "--port") == "8080")


case("sizing: absent cpu, memory and port are passed as the fresh-deploy defaults", unsized, defaults_passed,
     [("cpu left to the service", [('"${cpu:-$DEFAULT_CPU}"', '"${cpu}"')]),
      ("memory left to the service", [('"${memory:-$DEFAULT_MEMORY}"', '"${memory}"')]),
      ("port left to the service", [('"${port:-$DEFAULT_PORT}"', '"${port}"')])])

print("== scenarios: Neon")
def reuse(fx):
    fx.neon2 = {"branches": [{"id": "br-own-12", "name": "preview/777/pr-12"}], "pagination": {}}


def deleted(res, branch):
    return len(res.calls_of("curl", r"-X DELETE .*branches/%s$" % branch))


def resets(res, branch):
    return len(res.calls_of("curl", r"-X POST .*%s/roles/app_owner/reset_password$" % branch))


# A reused branch is trusted only after this run resets its password and reads the marker: an earlier run
# that created it and failed in between leaves the base's password on it, which "created by an earlier run"
# cannot tell apart from a finished branch. The previous version of this case pinned "no reset, no psql".
case("Neon: the PR branch found on page 2 is reused, not created, and still reset and marker-checked",
     reuse,
     lambda r: r.ok and not neon_creates(r) and resets(r, "br-own-12") == 1 and len(r.calls_of("psql")) == 1
     and len(deploys(r)) == 2 and not r.calls_of("curl", "-X DELETE"),
     [("cursor ignored", [("cursor=$(jq -r '.pagination.next // empty' <<<\"$page\") || fatal \"unreadable Neon pagination\"", 'cursor=""')])])
case("Neon: a reused branch with a failing password reset is kept and nothing is deployed",
     lambda fx: (reuse(fx), setattr(fx, "reset_post", {"rc": 22})),
     lambda r: not r.ok and not deploys(r) and not r.calls_of("psql") and not r.calls_of("curl", "-X DELETE"),
     [("reused branch deleted too", [('            [[ $own_id =~ $id_re ]] || fatal "malformed Neon branch id"\n            neon_wait_pending "$own_id"\n',
                                      '            [[ $own_id =~ $id_re ]] || fatal "malformed Neon branch id"\n            doomed=true\n            neon_wait_pending "$own_id"\n')])])
case("Neon: a reused branch whose marker is missing is deleted and the deploy fails",
     lambda fx: (reuse(fx), setattr(fx, "psql", {"stdout": "", "rc": 1})),
     lambda r: not r.ok and deleted(r, "br-own-12") == 1 and not deploys(r),
     [("reused branch kept", [('            doomed=true\n            fatal "the ready marker is missing', '            fatal "the ready marker is missing')]),
      ("no cleanup trap", [("          trap cleanup EXIT\n", "")])])
case("Neon: the base branch missing is fatal", lambda fx: setattr(fx, "neon1", [{"branches": [], "pagination": {}}]),
     lambda r: not r.ok and not deploys(r) and not neon_creates(r))


def marker_missing(fx):
    fx.psql = {"stdout": "", "rc": 1}


MARKER_DELETED = lambda r: (not r.ok and len(r.calls_of("curl", r"-X DELETE .*branches/br-new-12$")) == 1 and not deploys(r))
NO_TRAP = ("no cleanup trap", [("          trap cleanup EXIT\n", "")])
case("Neon: marker missing deletes the new branch and fails", marker_missing, MARKER_DELETED,
     [NO_TRAP, ("marker ignored", [('            fatal "the ready marker is missing on $name; it is deleted. Prepare the base branch $base and re-run"', "            true")])])
case("Neon: a new branch whose password reset fails is deleted, never reused later",
     lambda fx: setattr(fx, "reset_post", {"rc": 22}),
     lambda r: not r.ok and deleted(r, "br-new-12") == 1 and not deploys(r) and not r.calls_of("psql"),
     [NO_TRAP, ("created branch not doomed", [('            doomed=true\n            body=', '            body=')])])
case("Neon: a new branch whose create operation fails is deleted",
     lambda fx: setattr(fx, "create_op", {"stdout_json": {"operation": {"id": "op-create-1", "status": "failed"}}}),
     lambda r: not r.ok and deleted(r, "br-new-12") == 1 and not deploys(r) and not resets(r, "br-new-12"),
     [NO_TRAP])
case("Neon: the reset_password operation is polled to the end",
     lambda fx: None, lambda r: happy(r),
     [("reset not waited on", [("          neon_wait $reset_ops\n", "")])])
case("Neon: a failed reset operation fails the deploy",
     lambda fx: setattr(fx, "reset_ops", [{"stdout_json": {"operation": {"id": "op-reset-1", "status": "failed"}}},
                                          {"stdout_json": {"operation": {"id": "op-reset-1", "status": "finished"}}}]),
     lambda r: not r.ok and not deploys(r),
     [("failed status ignored", [("                  failed|error|cancelled|skipped) fatal", "                  zzz) fatal")])])


def reconcile(fx):
    own = {"branches": [{"id": "br-base-1", "name": "preview-base-g1"}, {"id": "br-new-12", "name": "preview/777/pr-12"}], "pagination": {"next": "C2"}}
    plain = fx.neon1[0]
    fx.neon1 = [plain, plain, own]
    fx.create_post = {"rc": 22}


RUNNING = {"stdout_json": {"operation": {"id": "op-pend-1", "status": "running"}}}
FINISHED = {"stdout_json": {"operation": {"id": "op-pend-1", "status": "finished"}}}
BRANCH_OPS = {"stdout_json": {"operations": [
    {"id": "op-pend-1", "branch_id": "br-new-12", "status": "running"},
    {"id": "op-old", "branch_id": "br-new-12", "status": "failed"},
    {"id": "op-other", "branch_id": "br-other", "status": "running"}]}}


def pending_first(res):
    texts = [" ".join(c["argv"]) for c in res.calls if c["cmd"] == "curl"]
    polls = [i for i, c in enumerate(texts) if re.search(r"operations/op-pend-1$", c)]
    reset = [i for i, c in enumerate(texts) if re.search(r"reset_password$", c)]
    return bool(res.ok and len(polls) == 2 and reset and polls[-1] < reset[0] and not res.calls_of("curl", r"op-old|op-other"))


def reconcile_pending(fx):
    reconcile(fx)
    fx.ops_list, fx.pend_ops = BRANCH_OPS, [RUNNING, FINISHED]


def reuse_pending(fx):
    reuse(fx)
    fx.ops_list = {"stdout_json": {"operations": [dict(o, branch_id="br-own-12") if o["id"] != "op-other" else o for o in BRANCH_OPS["stdout_json"]["operations"]]}}
    fx.pend_ops = [RUNNING, FINISHED]


case("Neon: a branch found after a failed create is waited on until its pending operations end, before anything else",
     reconcile_pending, pending_first,
     [("pending operations ignored", [('              # Created by the POST that reported failure: whatever it still has pending finishes first.\n              neon_wait_pending "$own_id"\n', "")])])
case("Neon: a reused branch's pending operations are waited on first; ended and foreign ones are not",
     reuse_pending, pending_first,
     [("pending operations ignored", [('            [[ $own_id =~ $id_re ]] || fatal "malformed Neon branch id"\n            neon_wait_pending "$own_id"\n', '            [[ $own_id =~ $id_re ]] || fatal "malformed Neon branch id"\n')])])
OPS_C2 = r"operations\?limit=1000&cursor=C2$"
OPS_LIMIT = 1000
CURSOR_ONLY = [("cursor alone ends the loop", [('              [ "$count" -ge "$NEON_OPS_LIMIT" ] || break\n', "")])]


def other_ops(n):
    return [{"id": "op-x%d" % i, "branch_id": "br-other", "status": "finished"} for i in range(n)]


def pending_on_page_two(fx):
    reconcile(fx)
    fx.ops_list = {"stdout_json": {"operations": other_ops(OPS_LIMIT), "pagination": {"cursor": "C2"}}}
    fx.extra_curl.append({"match": OPS_C2, "stdout_json": {"operations": [{"id": "op-pend-1", "branch_id": "br-new-12", "status": "running"}], "pagination": {"cursor": "C3"}}})
    fx.pend_ops = [RUNNING, FINISHED]


def endless_operations(fx):
    reconcile(fx)
    page = {"stdout_json": {"operations": other_ops(OPS_LIMIT), "pagination": {"cursor": "C2"}}}
    fx.ops_list = page
    fx.extra_curl.append(dict(page, match=OPS_C2))


def last_page_with_cursor(fx):
    reconcile(fx)
    short = {"stdout_json": {"operations": [{"id": "op-pend-1", "branch_id": "br-new-12", "status": "running"}], "pagination": {"cursor": "C2"}}}
    fx.ops_list = short
    fx.extra_curl.append(dict(short, match=OPS_C2))
    fx.pend_ops = [RUNNING, FINISHED]


case("Neon: a pending operation on the second page of a full operations page is waited for",
     pending_on_page_two, pending_first,
     [("operations cursor ignored", [("cursor=$(jq -r '.pagination.cursor // empty' <<<\"$page\") || fatal \"unreadable Neon operations pagination\"", 'cursor=""')])])
case("Neon: a last operations page that still carries a cursor ends the loop",
     last_page_with_cursor, lambda r: pending_first(r) and not r.calls_of("curl", OPS_C2),
     CURSOR_ONLY)
case("Neon: an operations list of full pages that never ends fails the run rather than reading as nothing pending",
     endless_operations, lambda r: not r.ok and not deploys(r) and len(r.calls_of("curl", OPS_C2)) == 49
     and any("did not end within 50 pages" in e for e in r.errors),
     [("page cap tolerated", [('|| fatal "Neon operation list did not end within $NEON_OPS_MAX_PAGES pages"', "|| break")])])
case("Neon: a failed create is reconciled against the list before any retry",
     reconcile, lambda r: r.ok and len(neon_creates(r)) == 1 and len(deploys(r)) == 2,
     [("retry without looking", [("              own_id=$(neon_branches | jq -r --arg n \"$name\" 'map(select(.name == $n)) | first | .id // empty')\n"
                                  "              [ -z \"$own_id\" ] || break\n", "")])])


def soft_cap(fx):
    fx.config["preview"]["max_concurrent"] = 1


case("soft cap reached: comment, no deploy", soft_cap,
     lambda r: r.ok and r.env.get("GO") == "false" and no_deploy(r) and not neon_creates(r)
     and any("soft cap" in b for b in bodies(r)),
     [("cap off by one", [('[ "$others" -ge "$max" ]', '[ "$others" -gt "$max" ]')])])


def cap_but_existing(fx):
    soft_cap(fx)
    fx.neon2 = {"branches": [{"id": "br-own-12", "name": "preview/777/pr-12"}], "pagination": {}}


case("soft cap: a PR that already has its branch is not refused", cap_but_existing, lambda r: r.ok and len(deploys(r)) == 2)


FOREIGN = {"id": "br-foreign-12", "name": "preview/999/pr-12"}


def other_repo_branch(fx):
    fx.config["preview"]["max_concurrent"] = 2
    fx.neon2 = {"branches": [FOREIGN], "pagination": {}}


def touches_foreign(res):
    return any("br-foreign" in " ".join(c["argv"]) for c in res.calls_of("curl"))


case("Neon: another repository's branch for the same pull request number is never reused, deleted or counted",
     other_repo_branch, lambda r: r.ok and len(neon_creates(r)) == 1 and len(deploys(r)) == 2 and not touches_foreign(r),
     [("own branch found by number alone", [('name="preview/$REPO_ID/pr-$PR"', 'name="preview/999/pr-$PR"')]),
      ("cap counts every repository's branches", [('--arg re "^preview/$REPO_ID/pr-[1-9][0-9]*\\$"', '--arg re "^preview/[0-9]+/pr-[1-9][0-9]*\\$"')])])
case("Neon: the own repository's branch is reused, not recreated",
     lambda fx: (other_repo_branch(fx), fx.neon2["branches"].append({"id": "br-own-12", "name": "preview/777/pr-12"})),
     lambda r: r.ok and not neon_creates(r) and not touches_foreign(r) and len(deploys(r)) == 2)

def huge_page(fx):
    names = [{"id": "br-%d" % i, "name": "dev-feature-branch-%05d-%s" % (i, "a" * 40)} for i in range(12000)]
    fx.neon2 = {"branches": names + [{"id": "br-own-12", "name": "preview/777/pr-12"}], "pagination": {}}


case("Neon: a branch page too large for one argument is read",
     huge_page, lambda r: r.ok and not neon_creates(r) and len(deploys(r)) == 2,
     [("page passed as an argument", [("all=$(printf '%s\\n%s' \"$all\" \"$page\" | jq -c -s '.[0] + (.[1].branches // [])')",
                                       "all=$(jq -c --argjson page \"$page\" '. + ($page.branches // [])' <<<\"$all\")")])])

print("== scenarios: connection URIs and the ## delimiter")
CONCAT_CHECK = ('          for uri in "$pooled" "$direct"; do\n'
                '            case "$uri" in *\'##\'*|*\'#\') fatal "a connection URI contains the ## delimiter or ends in #" ;; esac\n'
                '          done\n')
CONCAT_OLD = '          case "$pooled$direct" in *\'##\'*|*\'#\') fatal "a connection URI contains the ## delimiter" ;; esac\n'
URI_MUTANT = ("checks only the concatenation", [(CONCAT_CHECK, CONCAT_OLD)])
case("a pooled URI ending in # is refused although the direct one does not",
     lambda fx: setattr(fx, "pooled", POOLED + "#"), lambda r: not r.ok and not deploys(r), [URI_MUTANT])
case("a direct URI ending in # is refused",
     lambda fx: setattr(fx, "direct", DIRECT + "#"), lambda r: not r.ok and not deploys(r), [("no trailing # check", [("*'#') fatal", "*'x') fatal")])])
case("a pooled URI holding ## is refused",
     lambda fx: setattr(fx, "pooled", "postgres://u:p##w@h/app"), lambda r: not r.ok and not deploys(r),
     [("no ## check", [("case \"$uri\" in *'##'*|*'#')", "case \"$uri\" in *'#')")])])
case("a pooled URI holding a single # in the middle is allowed and passed whole",
     lambda fx: setattr(fx, "pooled", "postgres://u:p#w@h/app"),
     lambda r: r.ok and len(deploys(r)) == 2 and parse_env(deploy_args(r, "api")[deploy_args(r, "api").index("--set-env-vars") + 1])["DATABASE_URL"] == "postgres://u:p#w@h/app")

print("== scenarios: image archives are extracted by the job itself, never handed to a tool")
CANARY_FILE = "preview-lib.sh"


def arch(key, items, **extra):
    def setup(fx):
        fx.canary = Path(tempfile.mkdtemp(dir=TMP))
        (fx.canary / "keep").write_text("untouched")
        fx.zips.update(api=make_zip(key, [("api.tar", make_tar(items(fx) if callable(items) else items))]))
    return setup


def lib_intact(res):
    state = res.env.get("PREVIEW_STATE")
    return bool(state) and hashlib.sha256((Path(state) / "lib.sh").read_bytes()).hexdigest() == res.env.get("PREVIEW_LIB_SHA")


def rejected(reason):
    def expect(res):
        canary = res.fx.canary
        return bool(not res.ok and no_deploy(res) and not neon_creates(res)
                    and any("image archive of api refused" in e and reason in e for e in res.errors)
                    and canary is not None and sorted(os.listdir(canary)) == ["keep"] and lib_intact(res))
    return expect


def with_valid(*extra):
    return list(oci_items(b"api")) + list(extra)


def through_link(fx):
    return with_valid(("x", "symlink", str(fx.canary)), ("x/" + CANARY_FILE, "file", b"echo pwned"))


# Control: the attack archive does what it is built to do when a tool extracts it naively. This is the
# skopeo behaviour that was verified against the previous workflow, so a "refused" below means something.
control = Path(tempfile.mkdtemp(dir=TMP))
control_canary = Path(tempfile.mkdtemp(dir=TMP))
control_dest = control / "extract"
control_dest.mkdir()
attack = make_tar([("x", "symlink", str(control_canary)), ("x/" + CANARY_FILE, "file", b"echo pwned")])
with tarfile.open(fileobj=io.BytesIO(attack)) as tf:
    try:
        tf.extractall(control_dest, filter="fully_trusted")
    except TypeError:
        tf.extractall(control_dest)
check((control_canary / CANARY_FILE).exists(), "control: naively extracted, the symlink archive writes into the canary directory")
SPLIT_ELSE = ('refuse("entry is not a plain file or directory: " + repr(entry))', "pass")

case("image archive: a symlink entry and a file written through it are refused, the canary and the lib untouched",
     arch("atk-symlink", through_link), rejected("not a plain file or directory"), [("symlinks allowed", [SPLIT_ELSE])])
case("image archive: a hardlink entry is refused",
     arch("atk-hard", with_valid(("blobs/sha256/" + "1" * 64, "hardlink", "index.json"))), rejected("not a plain file or directory"),
     [("hardlinks allowed", [SPLIT_ELSE])])
case("image archive: a fifo entry is refused",
     arch("atk-fifo", with_valid(("blobs/sha256/" + "2" * 64, "fifo"))), rejected("not a plain file or directory"),
     [("fifos allowed", [SPLIT_ELSE])])
case("image archive: a '..' name is refused",
     arch("atk-dotdot", with_valid(("blobs/../escape", "file", b"x"))), rejected("unsafe"),
     [("dotdot allowed", [('".." in parts or "\\\\" in entry', '"\\\\" in entry')])])
case("image archive: an absolute name is refused",
     arch("atk-abs", with_valid(("/tmp/preview-evil", "file", b"x"))), rejected("unsafe"),
     [("absolute allowed", [('entry.startswith("/") or ".." in parts', '".." in parts')])])
case("image archive: a name outside oci-layout, index.json and blobs/sha256/<hex> is refused",
     arch("atk-name", with_valid(("payload.bin", "file", b"x"))), rejected("unexpected file name"),
     [("any name allowed", [("if entry not in FILES and not BLOB.fullmatch(entry):", "if False:")])])
case("image archive: a directory outside blobs and blobs/sha256 is refused",
     arch("atk-dir", with_valid(("blobs/sha256/sub", "dir"))), rejected("unexpected directory"),
     [("any directory allowed", [("if entry not in DIRS:", "if False:")])])
case("image archive: a duplicated name is refused",
     arch("atk-dup", with_valid(("index.json", "file", b"{}"))), rejected("duplicate"),
     [("duplicates allowed", [("if entry in listed:", "if False:")])])
case("image archive: a blob that does not hash to its name is refused",
     arch("atk-digest", with_valid(("blobs/sha256/" + "0" * 64, "file", b"not that digest"))), rejected("does not hash"),
     [("digest unchecked", [("if blob and blob.group(1) != sha.hexdigest():", "if False:")])])
case("image archive: a layout without index.json is refused",
     arch("atk-noindex", [i for i in oci_items(b"api") if i[0] != "index.json"]), rejected("missing"),
     [("layout unchecked", [("if not all(f in listed for f in FILES):", "if False:")])])
def notar(fx):
    fx.canary = Path(tempfile.mkdtemp(dir=TMP))
    (fx.canary / "keep").write_text("untouched")
    fx.zips.update(api=make_zip("atk-notar", [("api.tar", b"oci-api")]))


case("image archive: bytes that are no tar are refused",
     notar,
     rejected("not a readable archive"),
     [("tar errors uncaught", [("except (tarfile.TarError, OSError, EOFError) as exc:", "except ZeroDivisionError as exc:")])])
case("image archive: more entries than the cap are refused",
     arch("atk-many", oci_items(b"api")), rejected("more than 3 entries"),
     [("entry cap unchecked", [("if len(entries) >= max_entries:", "if False:")])],
     patch=[('OCI_MAX_ENTRIES: "512"', 'OCI_MAX_ENTRIES: "3"')])
case("image archive: exactly the entry cap is allowed",
     arch("atk-cap", oci_items(b"api")), lambda r: r.ok and len(deploys(r)) == 2,
     patch=[('OCI_MAX_ENTRIES: "512"', 'OCI_MAX_ENTRIES: "5"')])


case("image archive: a PAX sparse member is refused",
     arch("atk-sparse", with_valid(("blobs/sha256/" + "3" * 64, "sparse", b"hello"))), rejected("sparse"),
     [("sparse allowed", [('if m.sparse is not None or any(k.startswith("GNU.sparse") for k in m.pax_headers):', "if False:")])])
case("image archive: a plain blob beside the others is allowed (the sparse refusal is not a size check)",
     arch("ok-plain", with_valid(("blobs/sha256/" + hashlib.sha256(b"hello").hexdigest(), "file", b"hello"))),
     lambda r: r.ok and len(deploys(r)) == 2)


def layout_items(index, manifest=None, extra=()):
    items = [i for i in oci_items(b"api") if i[0] != "index.json"]
    if manifest is not None:
        items.append((blob_name(manifest), "file", manifest))
    return items + [("index.json", "file", index)] + list(extra)


def descriptor(data, **kw):
    return dict({"mediaType": "application/octet-stream", "digest": blob_name(data).replace("blobs/sha256/", "sha256:"), "size": len(data)}, **kw)


IMG_LAYER = b"layer-api"
IMG_CONFIG = b"{}"


def manifest_doc(layer_kw=None, config_kw=None):
    return json.dumps({"schemaVersion": 2, "config": descriptor(IMG_CONFIG, **(config_kw or {})),
                       "layers": [descriptor(IMG_LAYER, **(layer_kw or {}))]}).encode()


def index_of(manifest, **kw):
    return json.dumps({"schemaVersion": 2, "manifests": [descriptor(manifest, mediaType="application/vnd.oci.image.manifest.v1+json", **kw)]}).encode()


def buildx(layer_kw=None, config_kw=None, index_kw=None, extra=()):
    m = manifest_doc(layer_kw, config_kw)
    return arch("layout-" + hashlib.sha1(m + repr((index_kw, extra)).encode()).hexdigest()[:8],
                layout_items(index_of(m, **(index_kw or {})), m, [(blob_name(IMG_CONFIG), "file", IMG_CONFIG)] + list(extra)))


URLS = ["http://169.254.169.254/latest/meta-data"]
NO_URLS_CHECK = [("foreign layers allowed", [('if d.get("urls"):', "if False:")])]
case("image archive: a buildx-shaped layout (one manifest, a config and a layer) is accepted",
     buildx(), lambda r: r.ok and len(deploys(r)) == 2)
case("image archive: a layer descriptor carrying urls is refused before skopeo",
     buildx(layer_kw={"urls": URLS}), rejected("carries urls"), NO_URLS_CHECK)
case("image archive: a config descriptor carrying urls is refused",
     buildx(config_kw={"urls": URLS}), rejected("carries urls"), NO_URLS_CHECK)
case("image archive: a manifest descriptor in the index carrying urls is refused",
     buildx(index_kw={"urls": URLS}), rejected("carries urls"), NO_URLS_CHECK)
case("image archive: an empty urls list is allowed",
     buildx(layer_kw={"urls": []}), lambda r: r.ok and len(deploys(r)) == 2)


def two_manifests(fx):
    m = manifest_doc()
    index = json.dumps({"schemaVersion": 2, "manifests": [descriptor(m), descriptor(m)]}).encode()
    arch("layout-two", layout_items(index, m, [(blob_name(IMG_CONFIG), "file", IMG_CONFIG)]))(fx)


case("image archive: an index with more than one manifest is refused",
     two_manifests, rejected("more than one manifest"),
     [("manifest count unchecked", [("len(kids) > 1 or depth > 2", "depth > 2")])])
case("image archive: an index whose manifest blob is not in the layout is refused",
     arch("layout-nomanifest", layout_items(index_of(manifest_doc()))), rejected("missing"),
     [("manifest blob unread", [("check_manifests(root, read_json(root, d.get(\"digest\"), what + \" manifest\"), \"manifest\", depth + 1)", "pass")])])


def laid_out(res):
    art = Path(res.env["ART_DIR"])
    root = art / "oci" / "api"
    got = {str(q.relative_to(root)) for q in root.rglob("*") if q.is_file()}
    want = {"oci-layout", "index.json", blob_name(b"layer-api")}
    return bool(res.ok and got == want and not any(q.is_symlink() for q in root.rglob("*"))
                and (root / blob_name(b"layer-api")).read_bytes() == b"layer-api" and not list((art / "preview-image-api").glob("*.tar"))
                and any(c["argv"][-2] == "oci:%s" % root for c in pushes(res)))


case("image archive: a valid layout is accepted and laid out as plain files, and skopeo is handed the directory",
     arch("ok-layout", oci_items(b"api")), laid_out)


def tamper(fx):
    fx.extra_skopeo.insert(0, {"match": r"^copy", "writes": {"{PREVIEW_STATE}/lib.sh": "echo pwned\n"}})


TAMPER_STEP = (LIB_VERIFY_LINE + '          source "$lib"\n          [ -n "$NEON_API_KEY" ] || fatal "the Neon API key is empty"\n          recheck "the Neon branch is created"\n')
case("the shared functions rewritten after the first push are refused before they are sourced again",
     tamper, lambda r: not r.ok and not neon_creates(r) and not deploys(r) and "changed after they were written" in r.logs.get("Create the Neon branch", ""),
     [("no check in the Neon step", [(TAMPER_STEP, TAMPER_STEP.replace(LIB_VERIFY_LINE, ""))])])

print("== scenarios: re-checks before irreversible steps")
ONE_LABEL = [[{"name": "preview"}]]
NO_LABEL = [[{"name": "bug"}]]


def unlabel_after(n):
    def apply(fx):
        fx.labels_seq = [ONE_LABEL] * n + [NO_LABEL]
    return apply


def aborted_before_push(res):
    return (res.ok and res.env.get("GO") == "false" and no_deploy(res) and not neon_creates(res)
            and any("label removed; nothing deployed" in b.lower().replace("preview label removed; nothing deployed", "label removed; nothing deployed") for b in bodies(res)))


case("unlabel between the decision and the first push: abort, comment, nothing pushed",
     unlabel_after(1), aborted_before_push,
     [("no re-check before the push", [('          recheck "the first image push"\n', "")])])
case("head moves between the decision and the first push: abort, nothing pushed",
     lambda fx: setattr(fx, "pulls", [pull(), pull(head={"sha": OTHER_SHA, "repo": {"id": REPO_ID}})]),
     lambda r: r.ok and r.env.get("GO") == "false" and no_deploy(r) and not neon_creates(r),
     [("no re-check before the push", [('          recheck "the first image push"\n', "")])])
case("PR closed between the decision and the first push: abort, nothing pushed",
     lambda fx: setattr(fx, "pulls", [pull(), pull(state="closed")]),
     lambda r: r.ok and r.env.get("GO") == "false" and no_deploy(r) and not neon_creates(r),
     [("no re-check before the push", [('          recheck "the first image push"\n', "")])])
case("unlabel after the push, before the Neon branch: abort, no branch created",
     unlabel_after(2),
     lambda r: r.ok and r.env.get("GO") == "false" and len(pushes(r)) == 2 and not neon_creates(r) and not deploys(r),
     [("no re-check before Neon", [('          recheck "the Neon branch is created"\n', "")])])
case("unlabel between the Neon branch and the Cloud Run deploy: abort, no service deployed",
     unlabel_after(3),
     lambda r: r.ok and r.env.get("GO") == "false" and not deploys(r) and len(neon_creates(r)) == 1,
     [("no re-check before the deploy", [('          recheck "the Cloud Run deploy"\n', "")])])
case("unlabel before the comment: the URLs are not announced",
     unlabel_after(4),
     lambda r: r.ok and len(deploys(r)) == 2 and any("removed during the deploy" in b for b in bodies(r))
     and not any("| service |" in b for b in bodies(r)),
     [("no re-check before the comment", [("          now=$(pr_current)\n", "          now=ok\n")])])

print("== scenarios: the sticky comment")
EXISTING = [[{"id": 400, "user": {"login": "someone"}, "body": "<!-- preview -->\nspoof"}], [BOT_COMMENT]]
case("comment: an existing marker comment on page 2 is PATCHed, not duplicated",
     set_attr(comments=EXISTING),
     lambda r: r.ok and len(comment_calls(r, "PATCH")) == 1 and "comments/555" in " ".join(comment_calls(r, "PATCH")[0]["argv"])
     and not comment_calls(r, "POST"),
     [("comments not paginated", [PAGINATED("issues/$PR/comments")]),
      ("any author's marker accepted", [('.user.login == "github-actions[bot]" and ', "")])])
case("comment: a marker comment by someone else is never edited",
     set_attr(comments=[[{"id": 400, "user": {"login": "someone"}, "body": "<!-- preview -->\nspoof"}], []]),
     lambda r: r.ok and not comment_calls(r, "PATCH") and len(comment_calls(r, "POST")) == 1,
     [("any author's marker accepted", [('.user.login == "github-actions[bot]" and ', "")])])

print("== scenarios: the failure note")


def failing_deploy(fx):
    fx.extra_gcloud.insert(0, {"match": r"^run deploy web-pr-12", "rc": 1})


case("a failing service deploy leaves a failure comment",
     failing_deploy, lambda r: not r.ok and any("Preview deploy failed" in b for b in bodies(r)),
     [("failure note never runs", [("if: failure() && env.GO == 'true'", "if: false")])])

# ------------------------------------------------------------------ the build job


class BuildFx:
    def __init__(self):
        self.config = json.loads(json.dumps(CONFIG))
        self.vars = {"PREVIEW_ENABLED": "true", "PREVIEW_GCP_PROJECT_NUMBER": NUMBER, "PREVIEW_GCP_REGION": REGION}
        self.pr = {"number": PR, "state": "open", "labels": [{"name": "preview"}], "head": {"sha": SHA, "repo": {"full_name": "acme/app"}},
                   "user": {"login": "dev"}}
        self.event = {"action": "opened"}

    def build(self):
        gh = {"repository": "acme/app", "event": dict(self.event, pull_request=self.pr)}
        return {"context": {"github": gh, "vars": self.vars}, "files": {".skeleton/project.json": self.config},
                "stubs": {"docker": [{"match": r"^buildx "}]}}


def builds(res):
    return res.calls_of("docker", r"^buildx build")


def build_ok(res):
    if not (res.ok and res.outputs["build"].get("has_preview") == "true" and len(builds(res)) == 2):
        return False
    web = next(c["argv"] for c in builds(res) if c["argv"][-1] == "./web")
    api = next(c["argv"] for c in builds(res) if c["argv"][-1] == "./.")
    meta = json.loads(Path(res.runner_temp, "meta", "meta.json").read_text())
    return all_of(res, [
        meta == {"pr": PR, "head_sha": SHA}, res.outputs["build"]["svc1"] == "api", res.outputs["build"]["svc2"] == "web",
        "--target" in web and web[web.index("--target") + 1] == "static", web[web.index("-f") + 1] == "./web/Dockerfile",
        "VITE_API_URL=%s" % URL["api"] in web, "type=oci,dest=%s/out/web.tar" % res.runner_temp in web, "--provenance=false" in web,
        "--build-arg" not in api, "--target" not in api, not res.calls_of("docker", r"^(login|push|load|run)\b"),
        res.calls_of("docker", r"^buildx create .*--driver docker-container"),
    ])


def build_case(name, setup, expect, mutants=(), **kw):
    CASES.append(Case(name, setup, expect, mutants, job="build", text=BUILD_TEXT, fx=BuildFx, **kw))


print("== scenarios: the build job")
build_case("build: one OCI archive per service, URLs baked in, metadata written", lambda fx: None, build_ok)
build_case("build: a project without a preview block builds nothing", lambda fx: fx.config.pop("preview"),
           lambda r: r.ok and r.outputs["build"].get("has_preview") == "false" and not r.calls,
           [("always builds", [('if ! jq -e \'.preview != null\' "$cfg" >/dev/null; then', "if false; then")])])
build_case("build: a dockerfile path with '..' is refused",
           lambda fx: fx.config["preview"]["services"][1].update(dockerfile="../x/Dockerfile"), lambda r: not r.ok and not builds(r),
           [("dockerfile unchecked", [('                (if (has("dockerfile") | not) or rel(.dockerfile) then empty else "dockerfile of " + (.name | tostring) end),\n', "")])])
build_case("build: an url_build_args value that is no service is refused",
           lambda fx: fx.config["preview"]["services"][1].update(url_build_args={"VITE_API_URL": "nope"}), lambda r: not r.ok and not builds(r),
           [("build args unchecked", [('and ($names | index($e.value) != null)', "and true")])])
build_case("build: a malformed project number is refused",
           lambda fx: fx.vars.update(PREVIEW_GCP_PROJECT_NUMBER="1;x"), lambda r: not r.ok and not r.calls,
           [("number unchecked", [('[[ $PROJECT_NUMBER =~ $num_re ]] || fail "PREVIEW_GCP_PROJECT_NUMBER is empty or not a number"\n', "")])])


def hostile_build(fx):
    fx.config["preview"]["services"][0]["context"] = "x$(touch p)"
    fx.config["preview"]["services"][0]["target"] = "t1"


build_case("build: a leading-dash context is passed as ./-f, never an option",
           lambda fx: fx.config["preview"]["services"][0].update(context="-f"),
           lambda r: r.ok and any(c["argv"][-1] == "./-f" for c in builds(r)),
           [("bare context", [('args+=("./$context")', 'args+=("$context")')])])
build_case("build: a hostile context is one argv item and runs nothing", hostile_build,
           lambda r: r.ok and any(c["argv"][-1] == "./x$(touch p)" for c in builds(r)) and not (Path(r.workspace) / "p").exists(),
           [("build through a shell", [('"${args[@]}"\n', 'sh -c "${args[*]}"\n')])])


def job_if(name, edit, line):
    def setup(fx):
        edit(fx)
    build_case("build job if: " + name, setup, lambda r: r.job_skipped, [("condition removed", [(line, "      " if line.endswith("&& ") else "")])])


job_if("a closed PR", lambda fx: fx.pr.update(state="closed"), "      && github.event.pull_request.state == 'open'\n")
job_if("no preview label", lambda fx: fx.pr.update(labels=[{"name": "bug"}]), "      && contains(github.event.pull_request.labels.*.name, 'preview')\n")
job_if("a labeled event for another label", lambda fx: (fx.event.update(action="labeled", label={"name": "bug"})),
       "      && (github.event.action != 'labeled' || github.event.label.name == 'preview')\n")
job_if("a fork head", lambda fx: fx.pr["head"].update(repo={"full_name": "evil/app"}),
       "      && github.event.pull_request.head.repo.full_name == github.repository\n")
job_if("a dependabot author", lambda fx: fx.pr.update(user={"login": "dependabot[bot]"}),
       "      && github.event.pull_request.user.login != 'dependabot[bot]'\n")
job_if("previews disabled", lambda fx: fx.vars.update(PREVIEW_ENABLED="false"), "      vars.PREVIEW_ENABLED == 'true'\n      && ")

run_cases(CASES)

print("== the repository-wide workflow rules still hold over these files")
sys.path.insert(0, str(ROOT / ".github/scripts"))
for wf_path in (BUILD, DEPLOY):
    wf = load_text(wf_path.read_text())
    writes = []
    for name, job in (wf.get("jobs") or {}).items():
        perm = (job or {}).get("permissions", wf.get("permissions"))
        if perm == "write-all" or (isinstance(perm, dict) and (perm.get("contents") == "write" or perm.get("actions") == "write")):
            writes.append(name)
    check(not writes, "%s: no job writes contents or actions" % wf_path.name)

print("\n%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
