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
EXPRESSION_OPEN, EXPRESSION_CLOSE = "${{", "}}"
SECRET_USE = re.compile(r"(?<![\w.-])secrets\b\s*(?:\.\s*([\w-]+)|\[\s*(['\"])([^'\"]*)\2\s*\])?", re.I)
GITHUB_TOKEN_USE = re.compile(r"(?<![\w.-])github\b\s*(?:\.\s*token\b|\[\s*(['\"])token\1\s*\]|(?![\s.\[]))", re.I)
READY_IF = "steps.targets.outputs.filled == 'true'"
GATE_READY_BRANCH = "if not_ready=$(make -s gate-ready 2>&1); then"
HARNESS_JOB_KEYS = {"name", "runs-on", "steps", "timeout-minutes"}
HAND_OFF_VAR = "SKELETON_HARNESS_JOB"
HAND_OFF_STEP = {"if": "steps.targets.outputs.filled == 'true'", "name": "Leave the harness to the make harness job",
                 "run": 'echo "SKELETON_HARNESS_JOB=1" >> "$GITHUB_ENV"'}
READ_VERIFIER = "bash .github/scripts/verify-action-pins.sh --require-resolution"
RUNNERS = {"ubuntu-latest", "ubuntu-24.04", "ubuntu-22.04", "ubuntu-24.04-arm"}
# gate.small_runs_on: the one runner of the gate's one-minute jobs alone. It has no Docker and cuts a job at 15
# minutes, so it never joins RUNNERS: the harness, the make all job and the flake check stay on the project's runner.
SMALL_RUNS_ON = "small_runs_on"
SMALL_RUNNER = "ubuntu-slim"
SMALL_TIMEOUT_MAX = 15
# gate.timeouts: a timeout-minutes on the harness, the make all job (each leg) and the action pins job, each only as
# the project sets it (an integer from 1 to 360); the flake check, the decision and the recorder never take one of it.
TIMEOUTS = "timeouts"
MAX_TIMEOUT = 360
P_TIMEOUT = "the harness, make all or action pins job carries a timeout-minutes other than exactly gate.timeouts' (an integer from 1 to 360), or a job it does not name does"
P_SMALL_RUNNER = "a one-minute job is not on the gate.small_runs_on runner with a timeout of at most 15 minutes, or another job is"
UNSHARDED_JOBS = {"harness", "gate", "action-pins", "flake-check"}
SHARDED_JOBS = {"harness", "gate-shard", "gate", "action-pins", "flake-check"}
# The flake check: pull requests only, never required, one job whatever the shards (no matrix, no needs),
# no token, the changed tests re-run last under its own readiness step (docs/pipeline.md § Gate).
FLAKE_JOB_KEYS = {"name", "if", "runs-on", "steps"}
FLAKE_IF = "github.event_name == 'pull_request'"
FLAKE_READY_BRANCH = 'if [ -z "$not_ready" ] && not_ready=$(make -s flake-ready 2>&1); then'
# A project whose toolchain installs private packages: the flake check, which never holds the token, skips.
FLAKE_PACKAGES_SKIP = 'not_ready="private packages need a token this job never holds"'
FLAKE_RUN = 'make flake-check SKELETON_FLAKE_BASE="$(git rev-parse HEAD^1)"'
LEG_ENV = {"SKELETON_GATE_TARGETS": "${{ matrix.targets }}"}
AGGREGATE_ENV = {"SHARDS_RESULT": "${{ needs.gate-shard.result }}"}
# The one widening a project may opt into (`packages_token` in .skeleton/project.json): its verdict job
# reads packages, and exactly one of its steps receives the token, through this one env key.
PACKAGES_PERMISSIONS = {"contents": "read", "packages": "read"}
PACKAGES_TOKEN_ENV = {"GITHUB_PACKAGES_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}
PACKAGES_STEP_KEYS = {"name", "if", "run", "working-directory", "env"}
# The names a branch protection can require: each is the name of gate.yml's job of that id (`gate` is the
# one verdict job, the aggregator once sharded), and one job of one workflow, repo-wide.
REQUIRED_JOBS = {"harness": "make harness", "gate": "make all", "action-pins": "action pins"}
REQUIRED_NAMES = tuple(REQUIRED_JOBS.values())
# .skeleton/project.json's `gate` switches, each off unless the project turns it on, and exactly what each may add
# (render_gate.py): cancel_superseded_pr_runs a workflow-level concurrency whose group no push to main shares,
# skip_draft_gate the ready_for_review type and one job-level if on the jobs that run `make all` and on the harness job, nowhere else.
CANCEL_SUPERSEDED, SKIP_DRAFT = "cancel_superseded_pr_runs", "skip_draft_gate"
SUPERSEDED_CONCURRENCY = {
    "group": "${{ github.event_name == 'pull_request' && format('gate-pr-{0}', github.event.pull_request.number) || format('run-{0}', github.run_id) }}",
    "cancel-in-progress": "${{ github.event_name == 'pull_request' }}"}
# Both switches on: the group is split by the payload (draft run, ready_for_review run, every other run).
SPLIT_CONCURRENCY = dict(SUPERSEDED_CONCURRENCY, group="${{ github.event_name == 'pull_request' && format('gate-pr-{0}{1}', github.event.pull_request.number, github.event.pull_request.draft && '-draft' || github.event.action == 'ready_for_review' && '-ready' || '') || format('run-{0}', github.run_id) }}")
DRAFT_TYPES = {"types": ["opened", "synchronize", "reopened", "ready_for_review"]}
DRAFT_SKIP_IF = "github.event_name != 'pull_request' || github.event.pull_request.draft != true"
DRAFT_AGGREGATE_ENV = dict(AGGREGATE_ENV, DRAFT_PULL_REQUEST="${{ github.event_name == 'pull_request' && github.event.pull_request.draft == true }}")
# The aggregator's script, whole, so nothing can run before or around its verdict: it fails unless every leg
# succeeded, and under skip_draft_gate a skip passes too, only beside the draft flag.
AGGREGATE_SCRIPT = '''
if [ "$SHARDS_RESULT" != success ]; then
  echo "gate-shard finished as $SHARDS_RESULT" >&2
  exit 1
fi'''
DRAFT_SKIP_BLOCK = '''
if [ "$SHARDS_RESULT" = skipped ] && [ "$DRAFT_PULL_REQUEST" = true ]; then
  echo "gate-shard skipped on a draft pull request: it runs once the pull request is ready for review"
  exit 0
fi'''
DRAFT_AGGREGATE_SCRIPT = DRAFT_SKIP_BLOCK + AGGREGATE_SCRIPT
# Beside the gate decision (render_gate.py's DECIDED_SKIP): a skip passes too, only beside the decision's exact `true`.
DECIDED_AGGREGATE_ENV = {"DECIDED_SKIP": "${{ needs.decide.outputs.skip_make_all == 'true' }}"}
DECIDED_SKIP_BLOCK = '''
if [ "$SHARDS_RESULT" = skipped ] && [ "$DECIDED_SKIP" = true ]; then
  echo "gate-shard skipped: the gate decision found this run would only repeat one that passed"
  exit 0
fi'''
# skip_paths (render_gate.py): with globs, the make all job (each gate-shard leg) opens with a checkout of depth 2
# and exactly this decision step, and every step of it under the readiness condition takes the decision's too;
# without, none of it. The script is SKIP_DECISION_SCRIPT, mirrored whole: the guard accepts no other.
SKIP_PATHS = "skip_paths"
SKIP_READY_IF = READY_IF + " && steps.skip.outputs.skip != 'true'"
# A shard's profile (.skeleton/render, the toolchain-gate slot): its steps take the job's condition, then the shards
# whose legs install it, written as exactly this disjunction; no other `if` of the make all job reads the matrix.
SHARD_TERM = r"matrix\.shard == '([a-z0-9][a-z0-9-]{0,29})'"
SHARD_IF = re.compile(r" && \((%s(?: \|\| %s)*)\)" % (SHARD_TERM, SHARD_TERM))
# A read of a per-leg context, matrix or strategy (job-index, job-total, fail-fast): case-insensitive, as GitHub
# folds contexts, in dotted, index or toJSON form. needs, steps and github are the same on every leg.
MATRIX_READ = re.compile(r"(?<![\w.-])(?:matrix|strategy)(?![\w-])", re.I)
LEG_NAME = "gate-shard (${{ matrix.shard }})"
P_INCLUDE = "the gate-shard matrix does not carry the project's shards, each with its targets, in order"
P_JOB_MATRIX = "the make all job reads the matrix in a job-level key other than a leg's name and strategy"
P_SHARD_IF = "a step of the make all job reads the matrix other than through a toolchain step's readiness condition and list of shards"
SKIP_STEP_NAME = "Does this pull request change only gate.skip_paths?"
SKIP_EVENT = "${{ github.event_name }}"
SKIP_BASE_REF = "${{ github.base_ref }}"
SKIP_DEFAULT_BRANCH = "${{ github.event.repository.default_branch }}"
SKIP_SCRIPT = r'''# Fail closed: make all is skipped only when every file this pull request changes
# matches a glob of gate.skip_paths and none is a path that always runs the gate.
export LC_ALL=C
skip=false
why=
count=0
path=
globs=()
regexes=()
hits=()
read -ra listed <<<"$SKELETON_SKIP_PATHS"
for glob in "${listed[@]}"; do
  regex=^
  sep=
  rest=$glob/
  while [ -n "$rest" ]; do
    segment=${rest%%/*}
    rest=${rest#*/}
    if [ "$segment" = '**' ]; then
      if [ -n "$rest" ]; then regex+='(/.*)?'; else regex+='/.*'; fi
      sep=/
      continue
    fi
    regex+=$sep
    sep=/
    while [ -n "$segment" ]; do
      char=${segment:0:1}
      segment=${segment:1}
      case $char in
        [A-Za-z0-9_-]) regex+=$char ;;
        .) regex+='\.' ;;
        '*') regex+='[^/]*' ;;
        *) regex=; break 2 ;;
      esac
    done
  done
  if [ -n "$regex" ]; then
    globs+=("$glob")
    regexes+=("$regex\$")
  fi
done
changed=$RUNNER_TEMP/skeleton-skip-paths-changed
if [ "$SKELETON_EVENT_NAME" != pull_request ]; then
  why="a $SKELETON_EVENT_NAME run always runs it"
elif [ -z "$SKELETON_BASE_REF" ] || [ "$SKELETON_BASE_REF" != "$SKELETON_DEFAULT_BRANCH" ]; then
  why="the pull request's base is not the default branch, and retargeting it later runs nothing"
elif [ "${#regexes[@]}" -eq 0 ]; then
  why="gate.skip_paths holds no usable glob"
elif ! git rev-parse --quiet --verify 'HEAD^1^{commit}' >/dev/null 2>&1 ||
    ! git rev-parse --quiet --verify 'HEAD^2^{commit}' >/dev/null 2>&1; then
  why="the checkout is not a pull request merge commit with both parents fetched"
elif ! git diff --no-renames --no-ext-diff --no-textconv --name-only -z 'HEAD^1' HEAD -- >"$changed" 2>/dev/null; then
  why="git diff could not list the changed files"
else
  while IFS= read -r -d '' path; do
    count=$((count + 1))
    case $path in
      *[![:print:]]*)
        why="a changed path holds a byte outside printable ASCII, which a case-insensitive file system could fold onto a path that always runs the gate"
        printf 'outside printable ASCII: %q\n' "$path"
        break ;;
    esac
    shopt -s nocasematch
    case $path in
      .github | .github/* | .skeleton | .skeleton/* | .maestro.yml | makefile | */makefile | gnumakefile | */gnumakefile | *.mk)
        why="it changes a path that always runs the gate" ;;
    esac
    shopt -u nocasematch
    if [ -n "$why" ]; then
      printf 'always runs the gate: %q\n' "$path"
      break
    fi
    hit=
    i=0
    while [ "$i" -lt "${#regexes[@]}" ]; do
      if [[ $path =~ ${regexes[i]} ]]; then
        hit=${globs[i]}
        break
      fi
      i=$((i + 1))
    done
    if [ -z "$hit" ]; then
      why="a changed file matches no glob of gate.skip_paths"
      printf 'matches no glob: %q\n' "$path"
      break
    fi
    case " ${hits[*]} " in
      *" $hit "*) ;;
      *) hits+=("$hit") ;;
    esac
  done <"$changed"
  if [ -n "$why" ]; then
    :
  elif [ -n "$path" ]; then
    why="the changed-file list ended inside a name"
  elif [ "$count" -eq 0 ]; then
    why="git diff listed no changed file"
  else
    skip=true
  fi
fi
echo "skip=$skip" >>"$GITHUB_OUTPUT"
if [ "$skip" = true ]; then
  summary="⏭️ \`make all\` skipped: every file this pull request changes ($count) matches gate.skip_paths in .skeleton/project.json, through"
  for hit in "${hits[@]}"; do
    summary+=" \`$hit\`"
  done
else
  summary="▶️ \`make all\` runs: $why (gate.skip_paths)."
fi
echo "$summary"
echo "$summary" >>"$GITHUB_STEP_SUMMARY"'''
# gate.cache (.skeleton/render_cache.py): the one cache gate.yml holds, the renderer's. Each entry renders one
# actions/cache/restore step right after the make all job's readiness step, under that job's condition, and one
# actions/cache/save step after its final run, under that condition and a push's, both pinned here and compared
# whole, so neither may read anything else, the matrix included. The save takes its key from the restore's
# cache-primary-key output, never a second hashFiles after make all rewrote a hashed file. Mirrors
# CACHE_ACTION_SHA, CACHE_ACTION_TAG, KEY_TOKENS, HASH_EXPRESSION, RUN_KEY_SUFFIX, RESTORE_STEP_ID,
# SAVED_KEY_EXPRESSION and SAVE_CONDITION; no other job holds a cache step.
CACHE = "cache"
CACHE_SHA = "5a3ec84eff668545956fd18022155c47e93e2684"
CACHE_TAG = "v4.2.3"
CACHE_KEY_TOKEN = re.compile(r"\{(os|shard|hash:[^}]*)\}")
CACHE_KEY_EXPRESSIONS = {"os": "${{ runner.os }}", "shard": "${{ matrix.shard }}"}
CACHE_SAVE_IF = " && github.event_name == 'push'"
CACHE_NIGHTLY_SAVE_IF = " && github.event_name != 'pull_request'"
P_CACHE_RESTORE = "the make all job does not restore exactly gate.cache's entries right after its readiness step"
P_CACHE_SAVE = "the make all job does not end with exactly gate.cache's saves, after its final run, on a push alone"
P_CACHE_ELSEWHERE = "a job other than the make all job holds a cache step"
P_CACHE_PIN = "a gate.cache step is not pinned to actions/cache at %s with its # %s comment" % (CACHE_SHA, CACHE_TAG)
CACHE_INPUTS = ("cache", "cache-dependency-path")

# release_tags (.skeleton/project.json, .skeleton/render_tags.py): the optional block that adds the tag filters of the
# declared kinds to the push trigger, the tag verdict job, one readiness step per make all leg, and a branch-only cache
# save. Mirrored whole here, never imported (the guard judges the renderer's output): a change to a source moves its
# mirror in the same commit. Mirrors KINDS' push filters (TAG_PUSH_FILTERS), BRANCH_SAVE_CONDITION
# (CACHE_BRANCH_SAVE_IF), tag_verdict_job_lines (TAG_VERDICT_EXPECTED), gate_ready_tag_lines (TAG_READY_STEP), and
# cache_save_lines' rule of no save at all under skip_default_branch_push.
RELEASE_TAGS, SKIP_DEFAULT_BRANCH_PUSH = "release_tags", "skip_default_branch_push"
SKIP_PULL_REQUESTS = "skip_pull_requests"
TAG_PUSH_FILTERS = {"staging": "staging-[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]-[1-9]*",
                    "preprod": "v[0-9]+.[0-9]+.[0-9]+-rc[1-9]*", "production": "v[0-9]+.[0-9]+.[0-9]+"}
CACHE_BRANCH_SAVE_IF = " && github.ref_type == 'branch'"
TAG_READY_STEP = {"if": "github.ref_type == 'tag' && steps.targets.outputs.filled != 'true'",
                  "name": "A release tag runs the whole gate",
                  "run": 'echo "::error::release_tags: a tag\'s run is a release verdict, and make gate-ready says the gate is not filled in"\nexit 1\n'}
TAG_VERDICT_EXPECTED = {"name": "tag verdict", "needs": ["harness", "gate", "action-pins"],
                        "if": "${{ always() && github.ref_type == 'tag' }}", "timeout-minutes": 10,
                        "steps": [{"uses": "actions/checkout@<pinned>", "with": {"fetch-depth": 0, "persist-credentials": False}},
                                  {"run": "bash .github/scripts/ci-tag verdict",
                                   "env": {"TAG_HARNESS": "${{ needs.harness.result }}", "TAG_MAKE_ALL": "${{ needs.gate.result }}",
                                           "TAG_PINS": "${{ needs.action-pins.result }}"}}]}
P_TAG_READY = "the make all job (each gate-shard leg) does not fail a tag's run on an unfilled gate exactly as release_tags renders it, right after targets, or does so without release_tags"
P_TAG_VERDICT = "the tag verdict job is not exactly release_tags' own, last: needs harness, gate and action-pins, on a tag alone, ci-tag verdict reading their three results, no permissions, token or cache"
# action -> (input turning its default cache off, first major whose default is on; None: every one)
DEFAULT_CACHES = {"actions/setup-go": ("cache", None), "actions/setup-node": ("package-manager-cache", 5),
                  "astral-sh/setup-uv": ("enable-cache", None)}

# The proof switches (.skeleton/render_proof.py): each renders exactly its shape, and only when the project asks.
# Mirrored whole here, never imported: the guard judges the renderer's output, not its intent.
SKIP_TESTED_TREE, SKIP_MAKE_ALL_JOB, SKIP_FLAKE_CHECK_JOB = "skip_tested_tree", "skip_make_all_job", "skip_flake_check_job"
SKIP_WHEN_CHECKED_BY, SKIP_WHEN_ATTESTED = "skip_when_checked_by", "skip_when_attested"
ROUTE_HARNESS, HARNESS_INPUTS = "route_harness", "harness_inputs"
PROOF_SWITCHES = (SKIP_TESTED_TREE, SKIP_MAKE_ALL_JOB, SKIP_FLAKE_CHECK_JOB, SKIP_WHEN_ATTESTED, ROUTE_HARNESS)
NIGHTLY = [{"cron": "23 4 * * *"}]
# A job the project runs nowhere in CI: kept under exactly this `if`, waiting on nothing.
OFF_IF = "${{ false }}"
FLAKE_DRAFT_IF = FLAKE_IF + " && github.event.pull_request.draft != true"
PINNED_CHECKOUT = re.compile(r"actions/checkout@[0-9a-f]{40}")
PR_EVENT, NOT_PR_EVENT = "github.event_name == 'pull_request'", "github.event_name != 'pull_request'"
TOKEN = "${{ github.token }}"
BASE_SHA = "${{ github.event.pull_request.base.sha }}"
VERDICT_FILES = ".github/scripts/gate-verdict\n.github/scripts/harness-inputs\n.skeleton/manifest\n.skeleton/project.json\n"
VERDICT_ENV = {"GH_TOKEN": TOKEN, "VERDICT_HEAD_SHA": "${{ github.event.pull_request.head.sha }}",
               "VERDICT_HEAD_REPO": "${{ github.event.pull_request.head.repo.full_name }}",
               "VERDICT_BASE_REF": "${{ github.base_ref }}", "VERDICT_BASE_SHA": BASE_SHA,
               "VERDICT_DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}"}
TESTED_ENV = {"GH_TOKEN": TOKEN, "BEFORE": "${{ github.event.before }}",
              "SKELETON_DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}",
              "SKELETON_SKIP_TESTED_TREE": "${{ vars.SKELETON_SKIP_TESTED_TREE }}"}
UPLOAD_SHA, UPLOAD_TAG = "043fb46d1a93c77aae656e7c1c64a875d1fc6a0a", "v7.0.1"
RECORD_IF = ("${{ always() && github.event_name == 'pull_request' && needs.harness.result == 'success'"
             " && needs.harness.outputs.full == 'true' && needs.action-pins.result == 'success'")
# With a proof switch the recorder also records a pull request whose harness a proof skipped: decide's own result and
# its `gated` output, exactly `true`, its `source`, exactly `app` (a local attestation is never recorded), and a
# harness that did not run. Its tree comes from decide's outputs.
RECORD_IF_PROOF = ("${{ always() && github.event_name == 'pull_request' && needs.action-pins.result == 'success'"
                   " && ((needs.harness.result == 'success' && needs.harness.outputs.full == 'true'")
RECORD_PROOF_TERM = ("needs.decide.result == 'success' && needs.decide.outputs.gated == 'true'"
                     " && needs.decide.outputs.source == 'app' && needs.harness.result == 'skipped'")
RECORD_SCRIPT_PROOF = """case $SOURCE in
  ci) TREE=$CI_TREE; SUFFIX= ;;
  app) TREE=$PROOF_TREE; SUFFIX=-$SOURCE ;;
  *) echo "no valid source: nothing to record"; exit 1 ;;
esac
[[ $TREE =~ ^[0-9a-f]{40}$ ]] || { echo "no valid tree: nothing to record"; exit 1; }
case $RAN in 1) ;; *) RAN=0 ;; esac
echo "name=gate-tested-$TREE-a$RAN$SUFFIX" >> "$GITHUB_OUTPUT"
echo "$TREE" > "$RUNNER_TEMP/gate-tested-tree.txt"
"""
# With route_harness (and the make all job on) a cut harness records `-route`: scope exactly none or docs, make all green,
# and beside a decision only when it said exactly gated=false. `-route` is only ever `-a1`: the script refuses it otherwise.
ROUTE_CUT = "needs.harness.outputs.scope == 'none' || needs.harness.outputs.scope == 'docs'"
ROUTE_RAN = "needs.%s.outputs.ran == 'true'"
ROUTE_GUARD = '[[ $RAN == 1 ]] || { echo "make all did not run: no route record"; exit 1; }'
RECORD_SCRIPT_PROOF_ROUTE = RECORD_SCRIPT_PROOF.replace(
    "  *) echo", "  route) TREE=$CI_TREE; SUFFIX=-route; " + ROUTE_GUARD + " ;;\n  *) echo", 1)
RECORD_SCRIPT_ROUTE = """case $SOURCE in
  ci) SUFFIX= ;;
  route) SUFFIX=-route; """ + ROUTE_GUARD + """ ;;
  *) echo "no valid source: nothing to record"; exit 1 ;;
esac
[[ $TREE =~ ^[0-9a-f]{40}$ ]] || { echo "no valid tree: nothing to record"; exit 1; }
case $RAN in 1) ;; *) RAN=0 ;; esac
echo "name=gate-tested-$TREE-a$RAN$SUFFIX" >> "$GITHUB_OUTPUT"
echo "$TREE" > "$RUNNER_TEMP/gate-tested-tree.txt"
"""
RECORD_SCRIPT = """[[ $TREE =~ ^[0-9a-f]{40}$ ]] || { echo "no valid tree: nothing to record"; exit 1; }
case $RAN in 1) ;; *) RAN=0 ;; esac
echo "name=gate-tested-$TREE-a$RAN" >> "$GITHUB_OUTPUT"
echo "$TREE" > "$RUNNER_TEMP/gate-tested-tree.txt"
"""
TREE_STEP = {"id": "tree", "name": "Which tree does this run test?",
             "run": "t=$(git rev-parse 'HEAD^{tree}' 2>/dev/null) || t=\n"
                    'if [[ $t =~ ^[0-9a-f]{40}$ ]]; then echo "tree=$t" >> "$GITHUB_OUTPUT"; fi\n'}
ROUTE_INSTALL_IF = "steps.route.outputs.scope != 'none'"
ROUTE_RUN_IF = "steps.route.outputs.scope != 'docs' && steps.route.outputs.scope != 'none'"
ROUTE_DOCS_IF = "steps.route.outputs.scope == 'docs'"
DOCS_STEP = {"if": ROUTE_DOCS_IF, "name": "The doc checks alone", "run": "make harness-docs"}
RAN_RUN = 'echo "ran=true" >> "$GITHUB_OUTPUT"'
FULL_RUN = 'echo "full=true" >> "$GITHUB_OUTPUT"'
ROUTE_ENV = {"SKELETON_EVENT_NAME": "${{ github.event_name }}", "SKELETON_BASE_REF": "${{ github.base_ref }}",
             "SKELETON_DEFAULT_BRANCH": "${{ github.event.repository.default_branch }}",
             "SKELETON_BEFORE": "${{ github.event.before }}"}
ROUTE_SCRIPT = r"""# gate.route_harness: the router, the classifier, the manifest and project.json are read
# from HEAD^1 (the base tip, or the pushed commit's parent), never from the change itself.
set -u
scope=full
dir=$RUNNER_TEMP/skeleton-route
for f in .github/scripts/harness-route .github/scripts/harness-inputs .skeleton/manifest .skeleton/project.json; do
  mkdir -p "$dir/$(dirname "$f")" && git show "HEAD^1:$f" >"$dir/$f" 2>/dev/null || { dir=; break; }
done
if [ -n "$dir" ]; then
  scope=$(python3 -I "$dir/.github/scripts/harness-route" 2>"$RUNNER_TEMP/skeleton-route.log") || scope=full
fi
case $scope in full | docs | none) ;; *) scope=full ;; esac
echo "scope=$scope" >>"$GITHUB_OUTPUT"
echo "harness scope: $scope ($(tail -n 1 "$RUNNER_TEMP/skeleton-route.log" 2>/dev/null))" >>"$GITHUB_STEP_SUMMARY"
"""
ROUTE_STEP = {"id": "route", "name": "Does this change touch a harness input?", "env": ROUTE_ENV, "run": ROUTE_SCRIPT}
P_DECIDE = "the gate decision job is not exactly what the project's proof switches ask for"
P_RECORDER = "the tested tree job is not exactly what gate.skip_tested_tree asks for"
P_UPLOAD_PIN = "the tested tree upload is not pinned to actions/upload-artifact at %s with its # %s comment" % (UPLOAD_SHA, UPLOAD_TAG)
P_SCHEDULE = "the schedule is not exactly gate.skip_tested_tree's nightly"
P_HARNESS_STEPS = "the harness job's tree, route, full or doc steps are not exactly what its gate switches ask for"
P_WF_KEYS = "the workflow carries a key beyond name, on, permissions, concurrency and jobs"
P_JOB_KEYS = "a required job (harness, make all, action pins) carries a job-level env, defaults or continue-on-error"
P_STEP_KEYS = "a step of a required job carries a key beyond what the render gives it (a shell, say)"
P_RAN = "the make all job's ran step is not exactly what gate.skip_tested_tree asks for, right after its final run"
P_LEG_OUTPUTS = "the make all job (each gate-shard leg) carries outputs other than what gate.skip_tested_tree asks for"


def load(path):
    return yaml.safe_load(Path(path).read_text()) or {}


def verdict_on(sw):
    return bool(sw.get(SKIP_WHEN_CHECKED_BY)) or bool(sw.get(SKIP_WHEN_ATTESTED))


def decide_on(sw):
    return verdict_on(sw) or bool(sw.get(SKIP_TESTED_TREE))


def heavy_head(sw, output, decided):
    """(needs, if) a job the gate decision may skip must carry: the decision's, opening with always() so a failed,
    skipped or cancelled decision runs it, and skipping only on an exact `true`; else the draft if, else none."""
    draft = bool(sw.get(SKIP_DRAFT))
    if decided:
        term = " && (%s)" % DRAFT_SKIP_IF if draft else ""
        return "decide", "${{ always()%s && needs.decide.outputs.%s != 'true' }}" % (term, output)
    return None, DRAFT_SKIP_IF if draft else None


def leg_head(sw):
    """(needs, if) of the job that runs make all (each gate-shard leg): an off job waits on nothing."""
    return (None, OFF_IF) if sw.get(SKIP_MAKE_ALL_JOB) else heavy_head(sw, "skip_make_all", decide_on(sw))


def decide_expected(sw):
    """The gate decision job, every key but runs-on, as render_proof.py writes it for these switches."""
    tested, verdict, draft = bool(sw.get(SKIP_TESTED_TREE)), verdict_on(sw), bool(sw.get(SKIP_DRAFT))
    checked = sw.get(SKIP_WHEN_CHECKED_BY)
    perms = {"contents": "read"}
    perms.update({"actions": "read", "pull-requests": "read"} if tested else {})
    perms.update({"checks": "read"} if checked else {})
    perms.update({"statuses": "read"} if sw.get(SKIP_WHEN_ATTESTED) else {})
    outputs = {}
    for output, own in (("skip_harness", "skip"), ("skip_make_all", "skip_make_all")):
        reads = (["steps.verdict.outputs.gated"] if verdict else []) + (["steps.tested.outputs." + own] if tested else [])
        outputs[output] = "${{ %s }}" % " || ".join(reads)
    if tested:
        outputs["skip_pins"] = "${{ steps.tested.outputs.skip }}"
    if tested and verdict:
        outputs.update({name: "${{ steps.verdict.outputs.%s }}" % name for name in ("gated", "source", "tree")})
    steps_ = []
    if verdict:
        env = dict(VERDICT_ENV)
        if checked:
            env.update(VERDICT_APP_ID=str(checked.get("app_id")), VERDICT_APP_CHECK=str(checked.get("check")))
        if sw.get(SKIP_WHEN_ATTESTED):
            env["VERDICT_ATTEST"] = "true"
        if sw.get(HARNESS_INPUTS):
            env["VERDICT_EXTRA_INPUTS"] = " ".join(sw[HARNESS_INPUTS])
        steps_ += [{"if": PR_EVENT, "uses": "actions/checkout@<pinned>",
                    "with": {"ref": BASE_SHA, "sparse-checkout": VERDICT_FILES, "sparse-checkout-cone-mode": False,
                             "persist-credentials": False}},
                   {"id": "verdict", "if": PR_EVENT, "continue-on-error": True, "timeout-minutes": 2,
                    "run": "bash .github/scripts/gate-verdict", "env": env}]
    if tested:
        steps_ += [{"if": NOT_PR_EVENT, "uses": "actions/checkout@<pinned>", "with": {"fetch-depth": 2, "persist-credentials": False}},
                   {"id": "tested", "if": NOT_PR_EVENT, "continue-on-error": True, "timeout-minutes": 2,
                    "run": "bash .github/scripts/tested-tree", "env": dict(TESTED_ENV)}]
    job = {"name": "gate decision", "timeout-minutes": 5, "permissions": perms, "outputs": outputs, "steps": steps_}
    if verdict and tested:
        condition = DRAFT_SKIP_IF if draft else None
    elif verdict:
        condition = PR_EVENT + (" && github.event.pull_request.draft != true" if draft else "")
    else:
        condition = NOT_PR_EVENT
    if condition:
        job["if"] = condition
    return job


def pin_free(job):
    """The job, runs-on aside, with each checkout pinned to a commit written as `<pinned>`: the pin itself is
    checked repo-wide (an action pinned to a SHA, its tag resolved by the action pins job)."""
    out = {k: v for k, v in (job or {}).items() if k != "runs-on"}
    out["steps"] = [dict(s, uses="actions/checkout@<pinned>") if PINNED_CHECKOUT.fullmatch(str(s.get("uses", ""))) else s
                    for s in steps(job)]
    return out


def decide_problems(jobs, sw):
    """The gate decision: exactly decide_expected for these switches when one reads a proof, absent otherwise."""
    if not decide_on(sw):
        return [P_DECIDE] if "decide" in jobs else []
    return [] if pin_free(jobs.get("decide")) == decide_expected(sw) else [P_DECIDE]


def recorder_expected(sw, sharded):
    leg = "gate-shard" if sharded else "gate"
    ran = "${{ needs.gate.result == 'success' && needs.%s.outputs.ran == 'true' && '1' || '0' }}" % leg
    # With skip_make_all_job the make all job never runs: the recorder does not wait for it and records `-a0`.
    off = bool(sw.get(SKIP_MAKE_ALL_JOB))
    gate_if = "" if off else " && needs.gate.result == 'success'" + (" && needs.gate-shard.result == 'success'" if sharded else "")
    proof = verdict_on(sw)
    route = bool(sw.get(ROUTE_HARNESS)) and not off
    if proof:
        cut = (") || (needs.harness.result == 'success' && (" + ROUTE_CUT + ") && needs.decide.result == 'success'"
               " && needs.decide.outputs.gated == 'false'" + gate_if + " && " + ROUTE_RAN % leg) if route else ""
        cond = RECORD_IF_PROOF + gate_if + cut + ") || (" + RECORD_PROOF_TERM + ")) }}"
        script = RECORD_SCRIPT_PROOF_ROUTE if route else RECORD_SCRIPT_PROOF
        source = "needs.harness.outputs.full == 'true' && 'ci' || " + (
            "needs.decide.outputs.source == 'app' && 'app' || 'route'" if route else "needs.decide.outputs.source")
        env = {"SOURCE": "${{ %s }}" % source,
               "CI_TREE": "${{ needs.harness.outputs.tree }}", "PROOF_TREE": "${{ needs.decide.outputs.tree }}", "RAN": "0" if off else ran}
    elif route:
        cond = ("${{ always() && github.event_name == 'pull_request' && needs.harness.result == 'success'"
                " && (needs.harness.outputs.full == 'true' || ((" + ROUTE_CUT + ") && " + ROUTE_RAN % leg + ")) && needs.action-pins.result == 'success'" + gate_if + " }}")
        script = RECORD_SCRIPT_ROUTE
        env = {"SOURCE": "${{ needs.harness.outputs.full == 'true' && 'ci' || 'route' }}",
               "TREE": "${{ needs.harness.outputs.tree }}", "RAN": ran}
    else:
        cond, script = RECORD_IF + gate_if + " }}", RECORD_SCRIPT
        env = {"TREE": "${{ needs.harness.outputs.tree }}", "RAN": "0" if off else ran}
    return {"name": "tested tree", "needs": ["harness"] + (["gate-shard"] if sharded else []) + ([] if off else ["gate"]) + ["action-pins"] + (["decide"] if proof else []),
            "if": cond, "timeout-minutes": 5, "continue-on-error": True,
            "steps": [{"id": "name", "name": "Name the record", "run": script, "env": env},
                      {"uses": "actions/upload-artifact@" + UPLOAD_SHA,
                       "with": {"name": "${{ steps.name.outputs.name }}", "path": "${{ runner.temp }}/gate-tested-tree.txt",
                                "retention-days": 7, "if-no-files-found": "error", "overwrite": True}}]}


def recorder_problems(jobs, sw, sharded, text):
    """The tested tree recorder: exactly recorder_expected under skip_tested_tree, its upload pinned with its tag
    comment; absent otherwise."""
    if not sw.get(SKIP_TESTED_TREE):
        return [P_RECORDER] if "tested-tree" in jobs else []
    bad = [] if pin_free(jobs.get("tested-tree")) == recorder_expected(sw, sharded) else [P_RECORDER]
    if text.count("uses: actions/upload-artifact@%s # %s\n" % (UPLOAD_SHA, UPLOAD_TAG)) != 1:
        bad.append(P_UPLOAD_PIN)
    return bad

def switches_of(data):
    """The `gate` switches of a parsed project.json; each False or empty when absent (render validates the rest)."""
    block = (data if isinstance(data, dict) else {}).get("gate") or {}
    globs, cache, inputs = block.get(SKIP_PATHS), block.get(CACHE), block.get(HARNESS_INPUTS)
    checked = block.get(SKIP_WHEN_CHECKED_BY)
    return dict({key: block.get(key) is True for key in (CANCEL_SUPERSEDED, SKIP_DRAFT) + PROOF_SWITCHES},
                **{SKIP_PATHS: tuple(globs) if isinstance(globs, list) else (),
                   CACHE: tuple(cache) if isinstance(cache, list) else (),
                   HARNESS_INPUTS: tuple(inputs) if isinstance(inputs, list) else (),
                   SKIP_WHEN_CHECKED_BY: checked if isinstance(checked, dict) else None,
                   SMALL_RUNS_ON: block.get(SMALL_RUNS_ON) if isinstance(block.get(SMALL_RUNS_ON), str) else None,
                   TIMEOUTS: dict(block[TIMEOUTS]) if isinstance(block.get(TIMEOUTS), dict) else {},
                   RELEASE_TAGS: release_tags_of(data)})

def release_tags_of(data):
    """The release_tags declaration of a parsed project.json: None when the block is absent or not an object, else its
    kinds as listed, whether a push of main is skipped and whether pull requests are (render validates the rest)."""
    block = data.get(RELEASE_TAGS) if isinstance(data, dict) else None
    if not isinstance(block, dict):
        return None
    kinds = block.get("kinds")
    return {"kinds": tuple(kinds) if isinstance(kinds, list) else (), SKIP_DEFAULT_BRANCH_PUSH: block.get(SKIP_DEFAULT_BRANCH_PUSH) is True,
            SKIP_PULL_REQUESTS: block.get(SKIP_PULL_REQUESTS) is True}

def tag_push_expected(switches):
    """The `on.push` the switches ask for: main alone without release_tags; with it the declared kinds' filters in
    KINDS order, and main too unless skip_default_branch_push. None, which nothing equals, for no kind or an unknown one."""
    block = switches.get(RELEASE_TAGS)
    if block is None:
        return {"branches": ["main"]}
    kinds = block["kinds"]
    if not kinds or any(kind not in TAG_PUSH_FILTERS for kind in kinds):
        return None
    tags = [TAG_PUSH_FILTERS[kind] for kind in TAG_PUSH_FILTERS if kind in kinds]
    return {"tags": tags} if block[SKIP_DEFAULT_BRANCH_PUSH] else {"branches": ["main"], "tags": tags}

def timeout_problems(jobs, switches, leg_name):
    """The timeout-minutes of the three jobs gate.timeouts names: exactly the project's integer when it sets one, and
    absent when it does not (the action pins job, with the small runner and no key, has the small-job rule's own)."""
    asked = switches.get(TIMEOUTS) or {}
    small = switches.get(SMALL_RUNS_ON) == SMALL_RUNNER
    for job_id, key in (("harness", "harness"), (leg_name, "make_all"), ("action-pins", "action_pins")):
        job = jobs.get(job_id)
        if not isinstance(job, dict):
            continue
        want = asked.get(key)
        if type(want) is not int or not 1 <= want <= MAX_TIMEOUT:
            want = None
        if key == "action_pins" and small and want is None:
            continue
        got = job.get("timeout-minutes")
        if (want is None and "timeout-minutes" in job) or (want is not None and not (type(got) is int and got == want)):
            return [P_TIMEOUT]
    # The shard aggregator is named by no key: it takes a timeout only on the small runner, whose own rule pins it.
    aggregator = jobs.get("gate") if leg_name != "gate" else None
    if isinstance(aggregator, dict) and not small and "timeout-minutes" in aggregator:
        return [P_TIMEOUT]
    return []

def project_switches(root):
    """The `gate` switches of the project.json under `root` (switches_of)."""
    path = Path(root) / ".skeleton/project.json"
    return switches_of(json.loads(path.read_text()) if path.is_file() else {})

def cache_prefix(key):
    """A gate.cache key as gate.yml writes it: each token its expression, the rest literal."""
    def expand(m):
        token = m.group(1)
        return "${{ hashFiles('%s') }}" % token[len("hash:"):] if token.startswith("hash:") else CACHE_KEY_EXPRESSIONS[token]
    return CACHE_KEY_TOKEN.sub(expand, str(key))

def cache_steps_for(cache, condition, nightly=False, branch_only=False, pushless=False):
    """(restores, saves): the steps gate.cache's entries render to under the make all job's `condition`; with
    `nightly` (skip_tested_tree), a save runs on any event but a pull request, the nightly included; with
    `branch_only` (release_tags), a save also wants a branch ref; with `pushless` (skip_default_branch_push) there is none."""
    restores, saves = [], []
    for entry in cache:
        entry = entry if isinstance(entry, dict) else {}
        prefix = cache_prefix(entry.get("key", ""))
        paths = "".join(str(p) + "\n" for p in entry.get("paths") or [])
        key = prefix + "-${{ github.run_id }}"
        step_id = "restore-%s" % entry.get("name")
        restores.append({"id": step_id, "name": "Restore the %s cache" % entry.get("name"), "if": condition,
                         "uses": "actions/cache/restore@" + CACHE_SHA,
                         "with": {"key": key, "path": paths, "restore-keys": prefix + "-"}})
        save_if = (CACHE_NIGHTLY_SAVE_IF if nightly else CACHE_SAVE_IF) + (CACHE_BRANCH_SAVE_IF if branch_only else "")
        if pushless:
            continue
        saves.append({"name": "Save the %s cache" % entry.get("name"), "if": condition + save_if,
                      "uses": "actions/cache/save@" + CACHE_SHA,
                      "with": {"key": "${{ steps.%s.outputs.cache-primary-key }}" % step_id, "path": paths}})
    return restores, saves

def is_cache_step(st):
    uses = str(st.get("uses", "")).partition("@")[0].lower()
    return uses == "actions/cache" or uses.startswith("actions/cache/")

def project_toolchain(root):
    """The profiles and the shards of the project.json under `root`, for the per-leg comparison; None when the file
    holds neither in the shape render validates (render refuses it there)."""
    path = Path(root) / ".skeleton/project.json"
    data = json.loads(path.read_text()) if path.is_file() else {}
    profiles = ((data.get("toolchain") or {}).get("profiles")) if isinstance(data, dict) else None
    shards = data.get("shards", []) if isinstance(data, dict) else None
    if not isinstance(profiles, dict) or not isinstance(shards, list):
        return None
    return {"toolchain": {"profiles": profiles}, "shards": shards}

def expected_step(step, condition=READY_IF):
    """The gate-job step a profile step must render to: what .skeleton/render's step layout says, read off the config."""
    want = {"if": condition}
    if "name" in step:
        want["name"] = step["name"]
    if "uses" in step:
        want["uses"] = "%s@%s" % (step["uses"], step["sha"])
        if step.get("with"):
            want["with"] = {k: str(v) for k, v in step["with"].items()}
    else:
        # A `|` block scalar keeps one final line break and drops the blank lines before it.
        want["run"] = "\n".join(step["run"]).rstrip("\n") + "\n"
        if "cwd" in step:
            want["working-directory"] = step["cwd"]
        if step.get("packages_token"):
            want["env"] = dict(PACKAGES_TOKEN_ENV)
    return want

def shard_if(names):
    return " && (%s)" % " || ".join("matrix.shard == '%s'" % n for n in names)

def leg_toolchain(project, shard, condition):
    """The steps one leg (`shard`, or the single make all job for None) must install, in order, each under its
    `if`: `base`, the shard's own `profile` under `condition` and every shard naming it, then `gate`
    (.skeleton/render, the toolchain-gate slot)."""
    profiles, shards = project["toolchain"]["profiles"], project.get("shards") or []
    own = next((s.get("profile") for s in shards if s.get("name") == shard), None) if shard else None
    sharing = shard_if([s.get("name") for s in shards if own and s.get("profile") == own])
    return ([expected_step(st, condition) for st in profiles.get("base") or []]
            + [expected_step(st, condition + sharing) for st in (profiles.get(own) or [] if own else [])]
            + [expected_step(st, condition) for st in profiles.get("gate") or []])

def legs_of(st, condition):
    """() when a step's `if` is `condition`, the legs it runs on when SHARD_IF follows it, None otherwise."""
    cond = st.get("if")
    if cond == condition:
        return ()
    if isinstance(cond, str) and cond.startswith(condition):
        found = SHARD_IF.fullmatch(cond[len(condition):])
        if found:
            return tuple(re.findall(SHARD_TERM, found.group(1)))
    return None

def jobs_of(wf):
    return wf.get("jobs") or {}

def steps(job):
    return [s for s in (job or {}).get("steps") or [] if isinstance(s, dict)]

def norm(s):
    return " ".join(str(s).split())

def expression_bodies(text):
    """Every `${{ }}` body in `text`, read as GitHub reads it: the closing `}}` is the first one outside a
    single-quoted string, `''` an escaped quote inside one. An unterminated string or expression makes the whole
    remainder its body, so more text counts as read, never less."""
    bodies, at = [], 0
    while (start := text.find(EXPRESSION_OPEN, at)) >= 0:
        i, quoted, end = start + len(EXPRESSION_OPEN), False, None
        while i < len(text):
            if quoted and text.startswith("''", i):
                i += 2
                continue
            if text[i] == "'":
                quoted = not quoted
            elif not quoted and text.startswith(EXPRESSION_CLOSE, i):
                end = i
                break
            i += 1
        if end is None:
            bodies.append(text[start + len(EXPRESSION_OPEN):])
            break
        bodies.append(text[start + len(EXPRESSION_OPEN):end])
        at = end + len(EXPRESSION_CLOSE)
    return bodies

def expressions(x):
    """Every `${{ }}` body in every string, key or value, of a parsed YAML value."""
    if isinstance(x, str):
        yield from expression_bodies(x)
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

WORKFLOW_KEYS = {"name", "on", True, "permissions", "concurrency", "jobs"}
REQUIRED_JOB_IDS = ("harness", "gate", "gate-shard", "action-pins")
LEG_STEP_KEYS = {"if", "run", "env"}

def required_surface_problems(wf, jobs, leg_name):
    """What turns every required check green with nothing run: a workflow `env` or `defaults` (a shell that
    exits 0, MAKEFLAGS=-n, a verdict input injected into the decision), a job-level `env`, `defaults` or
    `continue-on-error` on a required job, a `shell:` on any of its steps, and any step key of the make all
    step beyond what the render gives it (allowlisted, never denylisted)."""
    bad = []
    if set(wf) - WORKFLOW_KEYS:
        bad.append(P_WF_KEYS)
    required = [jobs[n] or {} for n in REQUIRED_JOB_IDS if n in jobs]
    if any({"env", "defaults", "continue-on-error"} & set(j) for j in required):
        bad.append(P_JOB_KEYS)
    if any("shell" in s for j in required for s in steps(j)):
        bad.append(P_STEP_KEYS)
    final = "make gate-shard" if leg_name == "gate-shard" else "make all"
    if any(set(s) - LEG_STEP_KEYS for s in steps(jobs.get(leg_name)) if norm(s.get("run", "")) == final):
        bad.append(P_STEP_KEYS)
    return bad

def gate_problems(path, pin_tags=None, switches=None, project=None):
    """Every way the gate workflow at `path` breaks its structural contract; [] when none. `switches` are the
    project's `gate` switches (project_switches), all off when not given; with `project` (project_toolchain),
    each leg's toolchain is also compared with what its shard's profile renders to."""
    pin_tags = pin_tags or {}
    switches = switches or {}
    cancel, draft = bool(switches.get(CANCEL_SUPERSEDED)), bool(switches.get(SKIP_DRAFT))
    tested = bool(switches.get(SKIP_TESTED_TREE))
    globs = tuple(switches.get(SKIP_PATHS) or ())
    ready_if = SKIP_READY_IF if globs else READY_IF
    release = switches.get(RELEASE_TAGS)
    restores, saves = cache_steps_for(tuple(switches.get(CACHE) or ()), ready_if, nightly=tested, branch_only=release is not None,
                                      pushless=bool(release and release[SKIP_DEFAULT_BRANCH_PUSH]))
    cache_steps = restores + saves
    wf, bad = load(path), []
    jobs = jobs_of(wf)
    on = wf.get("on", wf.get(True)) or {}
    # release_tags.skip_pull_requests: the tag push alone, so no pull_request trigger (and, below, no flake check).
    tags_only = bool(release and release.get(SKIP_PULL_REQUESTS))
    triggers = ({"push"} if tags_only else {"pull_request", "push"}) | ({"schedule"} if tested else set())
    if not (isinstance(on, dict) and set(on) == triggers and on.get("push") == tag_push_expected(switches)):
        bad.append("triggers are not exactly pull_request and push to main, and the nightly schedule with gate.skip_tested_tree, and the tags release_tags declares, and with release_tags.skip_pull_requests the tags alone")
    elif tags_only:
        pass
    elif on.get("pull_request") != (DRAFT_TYPES if draft else None):
        bad.append("the pull_request trigger is not exactly what gate.skip_draft_gate asks for")
    elif tested and on.get("schedule") != NIGHTLY:
        bad.append(P_SCHEDULE)
    if any("concurrency" in (j or {}) for j in jobs.values()) or ("concurrency" in wf and not cancel):
        bad.append("declares a concurrency group")
    elif cancel and wf.get("concurrency") != (SPLIT_CONCURRENCY if draft else SUPERSEDED_CONCURRENCY):
        bad.append("the concurrency is not exactly the superseded pull request run group")
    every = [s for j in jobs.values() for s in steps(j)]
    checkouts = [s for s in every if str(s.get("uses", "")).startswith("actions/checkout@")]
    if not checkouts or not all((s.get("with") or {}).get("persist-credentials") is False for s in checkouts):
        bad.append("a checkout persists credentials")
    if not all(re.fullmatch(r"[^@]+@[0-9a-f]{40}", str(s["uses"])) for s in every if "uses" in s):
        bad.append("an action is not pinned to a commit SHA")
    sharded = "gate-shard" in jobs
    leg_name = "gate-shard" if sharded else "gate"
    # The leg checks below read the make all job without release_tags' readiness step, which this check owns.
    leg_jobs, tag_bad = tag_ready_split(jobs, leg_name, switches)
    bad.extend(tag_bad)
    # The job-level `if` and `needs` the jobs that run `make all` may carry, and only what the project asked for
    # (leg_head); the aggregator keeps its always() (shard_problems), and the harness job takes the same draft if,
    # or the decision's own, under the same switches (harness_problems): neither skips without the other.
    leg_job = jobs.get(leg_name) or {}
    if (leg_job.get("needs"), leg_job.get("if")) != leg_head(switches):
        bad.append(P_LEG_IF)
    ran_out = {"ran": "${{ steps.ran.outputs.ran }}"} if tested and not switches.get(SKIP_MAKE_ALL_JOB) else None
    if leg_job.get("outputs") != ran_out:
        bad.append(P_LEG_OUTPUTS)
    pins = jobs.get("action-pins") or {}
    if (pins.get("needs"), pins.get("if")) != heavy_head(switches, "skip_pins", tested):
        bad.append(P_PINS_IF)
    widened = [n for n, j in jobs.items() if "permissions" in (j or {})]
    if wf.get("permissions") != {"contents": "read"} or any(
            not ((n == leg_name and jobs[n]["permissions"] == PACKAGES_PERMISSIONS) or n == "decide") for n in widened):
        bad.append("permissions are not contents: read, or a job widens them")
    bad.extend(decide_problems(jobs, switches))
    bad.extend(recorder_problems(jobs, switches, "gate-shard" in jobs, Path(path).read_text()))
    proof_jobs = (({"decide"} if decide_on(switches) else set()) | ({"tested-tree"} if tested else set())
                  | ({"tag-verdict"} if release is not None else set()))
    flake_job = set() if switches.get(SKIP_FLAKE_CHECK_JOB) or tags_only else {"flake-check"}
    if set(jobs) not in ((UNSHARDED_JOBS - {"flake-check"}) | flake_job | proof_jobs,
                         (SHARDED_JOBS - {"flake-check"}) | flake_job | proof_jobs):
        bad.append("jobs are not exactly the gate's jobs for its switches: harness, gate (and gate-shard), action-pins, flake-check, decide, tested-tree, tag-verdict")
    bad.extend(tag_verdict_problems(jobs, switches))
    bad.extend(required_surface_problems(wf, jobs, leg_name))
    # The one-minute jobs (the decision, the action pins, the recorder, the tag verdict, the shard aggregator) alone
    # may take the small runner, and only when the project asks; every other job shares one label of RUNNERS.
    small_on = switches.get(SMALL_RUNS_ON) == SMALL_RUNNER
    small_ids = ({"decide", "action-pins", "tested-tree"} | ({"gate"} if sharded else set())
                 | ({"tag-verdict"} if release is not None else set()))
    small_jobs = {n: j or {} for n, j in jobs.items() if small_on and n in small_ids}
    labels = {str((j or {}).get("runs-on")) for n, j in jobs.items() if n not in small_jobs}
    if len(labels) > 1 or not labels <= RUNNERS:
        bad.append("the jobs do not all run on one GitHub-hosted runner label of ubuntu-latest, ubuntu-24.04, ubuntu-22.04 and ubuntu-24.04-arm")
    if any(j.get("runs-on") != SMALL_RUNNER or type(j.get("timeout-minutes")) is not int
           or not 0 < j["timeout-minutes"] <= SMALL_TIMEOUT_MAX for j in small_jobs.values()):
        bad.append(P_SMALL_RUNNER)
    bad.extend(timeout_problems(jobs, switches, "gate-shard" if sharded else "gate"))
    if not secret_names(wf) <= {"GITHUB_TOKEN"}:
        bad.append("a secret other than GITHUB_TOKEN is referenced")
    # The gate decision's two script steps hold the run's read-only token: decide_problems compares them whole.
    holders = [(n, s) for n, j in jobs.items() for s in steps(j)
               if (secret_names(s) or holds_token(s)) and not (n == "decide" and decide_on(switches))]
    verifiers = [h for h in holders if h[0] == "action-pins"]
    packages = [h for h in holders if h[0] != "action-pins"]
    if not (len(verifiers) == 1
            and norm(verifiers[0][1].get("run", "")) == READ_VERIFIER
            and set(verifiers[0][1]) == {"run", "env"}
            and verifiers[0][1].get("env") == {"GH_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}
            and len(packages) <= 1):
        bad.append("the token is not held by exactly the action-pin verifier step")
    bad.extend(packages_problems(leg_jobs, leg_name, [s for _, s in packages], ready_if))
    scopes = [{k: v for k, v in j.items() if k != "steps"} for j in jobs.values()] + [{k: v for k, v in wf.items() if k != "jobs"}]
    if any(secret_names(s) or holds_token(s) for s in scopes):
        bad.append("the token is set at job or workflow scope")
    pip = [s for s in every if re.search(r"(?:-m\s*|(?<![\w-]))pip3?(?![\w-])", str(s.get("run", "")))]
    if not pip or any(norm(s.get("working-directory", "")) != "${{ runner.temp }}" for s in pip):
        bad.append("a pip install does not run from runner.temp")
    bad.extend(harness_problems(jobs.get("harness"), switches))
    bad.extend(hand_off_problems(wf, jobs))
    leg = leg_jobs.get("gate-shard" if sharded else "gate")
    final = "make gate-shard" if sharded else "make all"
    gate_steps = steps(leg)
    runs = [norm(s.get("run", "")) for s in gate_steps]
    targets = [i for i, s in enumerate(gate_steps) if s.get("id") == "targets"]
    full = next((i for i, r in enumerate(runs) if r == final), None)
    if len(targets) != 1 or GATE_READY_BRANCH not in runs[targets[0]]:
        bad.append("the `targets` step does not branch on the exit status of `make -s gate-ready`")
    elif full is None or targets[0] >= full:
        bad.append("`make -s gate-ready` does not precede `%s`" % final)
    if not all(s.get("if") == ready_if for s, r in zip(gate_steps, runs) if r == final):
        bad.append("`%s` does not run under the readiness condition" % final)
    bad.extend(skip_problems(leg_jobs, leg_name, globs, cache_steps))
    bad.extend(leg_problems(leg_jobs, leg_name, ready_if, project, cache_steps))
    ran_steps = [{"id": "ran", "if": ready_if, "name": "make all ran", "run": RAN_RUN}] if ran_out else []
    bad.extend(cache_problems(leg_jobs, leg_name, restores, saves, Path(path).read_text(), ran_steps))
    for st in gate_steps:
        why = None if st in cache_steps else step_cache(st, pin_tags)
        if why:
            bad.append("the gate job caches (%s)" % why)
    if sharded:
        bad.extend(shard_problems(leg_jobs["gate-shard"], jobs.get("gate"), gate_steps, runs, full, draft, decide_on(switches)))
    bad.extend(flake_problems(jobs.get("flake-check"), pin_tags, draft))
    return bad

def tag_ready_split(jobs, leg_name, switches):
    """(jobs for the leg checks, problems). With release_tags the make all leg holds TAG_READY_STEP once, right after
    `targets`, and no other job holds it; the leg checks then run on a new mapping without that step. Without it, that
    step or any non-cache step reading github.ref_type is a problem and nothing is removed."""
    leg = jobs.get(leg_name) or {}
    lsteps = steps(leg)
    block = switches.get(RELEASE_TAGS)
    if block is None:
        named = any(s == TAG_READY_STEP or "github.ref_type" in str(s.get("if", ""))
                    for j in jobs.values() for s in steps(j) if not is_cache_step(s))
        return jobs, [P_TAG_READY] if named else []
    targets = [i for i, s in enumerate(lsteps) if s.get("id") == "targets"]
    held = [i for i, s in enumerate(lsteps) if s == TAG_READY_STEP]
    elsewhere = any(s == TAG_READY_STEP for n, j in jobs.items() if n != leg_name for s in steps(j))
    bad = [] if len(held) == 1 and len(targets) == 1 and held[0] == targets[0] + 1 and not elsewhere else [P_TAG_READY]
    kept = [s for s in (leg.get("steps") or []) if not (isinstance(s, dict) and s == TAG_READY_STEP)]
    return dict(jobs, **{leg_name: dict(leg, steps=kept)}) if leg else jobs, bad

def tag_verdict_problems(jobs, switches):
    """release_tags' verdict job: exactly TAG_VERDICT_EXPECTED, last in `jobs`; nothing to say without the block (an
    undeclared tag-verdict is the job set's problem)."""
    if switches.get(RELEASE_TAGS) is None:
        return []
    ids = list(jobs)
    return [] if ids and ids[-1] == "tag-verdict" and pin_free(jobs["tag-verdict"]) == TAG_VERDICT_EXPECTED else [P_TAG_VERDICT]

def cache_problems(jobs, leg_name, restores, saves, text, ran_steps=()):
    """gate.cache: the make all job (each leg) holds exactly its restores, right after `targets`, and ends with
    exactly its saves, right after the final run and skip_tested_tree's ran step (`ran_steps`); no other job holds
    a cache step; every one is pinned with its tag comment. Without entries, none of it, and nothing but the ran
    step runs after the final run."""
    leg = steps(jobs.get(leg_name))
    final_run = "make gate-shard" if leg_name == "gate-shard" else "make all"
    targets = next((i for i, s in enumerate(leg) if s.get("id") == "targets"), None)
    final = next((i for i, s in enumerate(leg) if norm(s.get("run", "")) == final_run), None)
    bad = []
    elsewhere = sorted(n for n, j in jobs.items() if n != leg_name and any(is_cache_step(s) for s in steps(j)))
    if elsewhere:
        bad.append("%s (%s)" % (P_CACHE_ELSEWHERE, ", ".join(elsewhere)))
    before = [s for s in leg[:final] if is_cache_step(s)] if final is not None else None
    if targets is None or leg[targets + 1:targets + 1 + len(restores)] != restores or before != restores:
        bad.append(P_CACHE_RESTORE)
    if final is None:
        bad.append(P_CACHE_SAVE)
    elif leg[final + 1:] != list(ran_steps) + saves:
        ran_seen = [s for s in leg[final + 1:] if s.get("id") == "ran"]
        bad.append(P_RAN if ran_seen != list(ran_steps) else P_CACHE_SAVE)
    for action, want in (("restore", restores), ("save", saves)):
        if text.count("uses: actions/cache/%s@%s # %s\n" % (action, CACHE_SHA, CACHE_TAG)) != len(want):
            bad.append(P_CACHE_PIN)
            break
    return bad

def skip_problems(jobs, leg_name, globs, cache_steps=()):
    """gate.skip_paths: with globs, the make all job (each leg) opens with a checkout of depth 2 then exactly the
    decision step, no `if` on it, the globs and the event through env alone; every step after `targets` but the
    harness hand-off carries SKIP_READY_IF. Without globs, none of it. Nothing outside that job reads the decision."""
    leg = jobs.get(leg_name) or {}
    lsteps = steps(leg)
    others = json.dumps({n: j for n, j in jobs.items() if n != leg_name})
    bad = []
    if "steps.skip" in others or "SKELETON_SKIP_PATHS" in others:
        bad.append("the skip_paths decision is read outside the make all job (each gate-shard leg)")
    first = (lsteps[0].get("with") or {}) if lsteps else {}
    deciding = [s for s in lsteps if s.get("id") == "skip" or "SKELETON_SKIP_PATHS" in json.dumps(s)]
    if not globs:
        if deciding or "fetch-depth" in first or "steps.skip" in json.dumps(leg):
            bad.append("the make all job carries a skip_paths decision gate.skip_paths does not ask for")
        return bad
    want = {"id": "skip", "name": SKIP_STEP_NAME, "run": SKIP_SCRIPT + "\n",
            "env": {"SKELETON_EVENT_NAME": SKIP_EVENT, "SKELETON_BASE_REF": SKIP_BASE_REF,
                    "SKELETON_DEFAULT_BRANCH": SKIP_DEFAULT_BRANCH, "SKELETON_SKIP_PATHS": " ".join(globs)}}
    if not (len(lsteps) > 2 and first == {"persist-credentials": False, "fetch-depth": 2}
            and lsteps[1] == want and deciding == [lsteps[1]] and lsteps[2].get("id") == "targets"):
        bad.append("the make all job does not open with a checkout of depth 2 then exactly the skip_paths decision step gate.skip_paths asks for")
    gated = [s for s in lsteps[3:] if s != HAND_OFF_STEP and s not in cache_steps]
    if not gated or not all(legs_of(s, SKIP_READY_IF) is not None for s in gated):
        bad.append("a toolchain or make all step of the make all job does not run under the readiness and skip_paths condition")
    return bad

P_LEG_TOOLCHAIN = "does not install exactly `base`, its shard's profile, then `gate`, each under its condition"

def reads_matrix(x, condition=None):
    """Whether `x` reads a per-leg context (MATRIX_READ): inside a `${{ }}` of any string in it, or anywhere in `condition`,
    an `if`, which is an expression whole. The word in a name, a path or a package is no read."""
    return any(MATRIX_READ.search(e) for e in expressions(x)) or bool(condition and MATRIX_READ.search(str(condition)))

def leg_problems(jobs, leg_name, ready_if, project=None, cache_steps=()):
    """A shard's profile: a step on some legs only sits between `targets` and the final run, under the job's
    condition then SHARD_IF naming each shard once, every one in the matrix; no other step of the make all job
    reads the matrix but the final run's env, and no job-level key but the leg's name and its strategy. With
    `project`, the matrix is the project's shards, in order, and each leg (the single job for none) installs exactly
    `base`, its shard's profile, then `gate`, compared step for step, `if` included."""
    leg = jobs.get(leg_name) or {}
    lsteps = steps(leg)
    final = "make gate-shard" if leg_name == "gate-shard" else "make all"
    strategy = leg.get("strategy") if leg_name == "gate-shard" else None
    include = ((strategy.get("matrix") or {}).get("include") if isinstance(strategy, dict) else None) or []
    names = [i.get("shard") for i in include if isinstance(i, dict)]
    targets = next((i for i, s in enumerate(lsteps) if s.get("id") == "targets"), None)
    last = next((i for i, s in enumerate(lsteps) if norm(s.get("run", "")) == final), None)
    bad = []
    sharded = leg_name == "gate-shard"
    job_keys = {k: v for k, v in leg.items() if k not in ("steps", "if") and not (k == "strategy" and sharded)
                and not (k == "name" and sharded and v == LEG_NAME)}
    if (reads_matrix(job_keys, leg.get("if")) or (sharded and leg.get("name") != LEG_NAME)
            or (not sharded and "strategy" in leg)):
        bad.append(P_JOB_MATRIX)
    for i, st in enumerate(lsteps):
        # gate.cache's steps, compared whole by cache_problems, read matrix.shard in their key alone.
        if st in cache_steps:
            continue
        if reads_matrix({k: v for k, v in st.items() if k != "if" and not (i == last and k == "env")}):
            bad.append(P_SHARD_IF)
            break
        if not reads_matrix(None, st.get("if")):
            continue
        legs = legs_of(st, ready_if)
        if not (legs and len(set(legs)) == len(legs) and set(legs) <= set(names)
                and targets is not None and last is not None and targets < i < last):
            bad.append(P_SHARD_IF)
            break
    if project is None:
        return bad
    if leg_name == "gate-shard" and include != [{"shard": s.get("name"), "targets": " ".join(s.get("targets") or [])}
                                                for s in project.get("shards") or []]:
        bad.append(P_INCLUDE)
    if targets is None or last is None:
        return bad
    window = [s for s in lsteps[targets + 1:last] if s != HAND_OFF_STEP and s not in cache_steps]
    for shard in names or [None]:
        got = [s for s in window if legs_of(s, ready_if) in ((), None) or shard in legs_of(s, ready_if)]
        if got != leg_toolchain(project, shard, ready_if):
            bad.append("%s %s" % ("the gate-shard leg `%s`" % shard if shard else "the make all job", P_LEG_TOOLCHAIN))
    return bad

def flake_problems(job, pin_tags, draft=False):
    """The flake check job: named `flake check`, on pull requests only, never more than one run (no
    strategy, no needs: an allowlist of keys), a checkout of depth 2 so HEAD^1 is the base, no token,
    no cache, and `make flake-check` last, under the readiness condition `make -s flake-ready` sets."""
    if not isinstance(job, dict):
        return []  # its absence is the job set's problem
    bad = []
    if not set(job) <= FLAKE_JOB_KEYS or job.get("name") != "flake check" or job.get("if") != (FLAKE_DRAFT_IF if draft else FLAKE_IF):
        bad.append("the flake check job is not named flake check, on pull requests only, with no key beyond %s"
                   % ", ".join(sorted(FLAKE_JOB_KEYS)))
    fsteps = steps(job)
    first = fsteps[0] if fsteps else {}
    if not (str(first.get("uses", "")).startswith("actions/checkout@") and (first.get("with") or {}).get("fetch-depth") == 2):
        bad.append("the flake check job does not open with a checkout of fetch-depth 2")
    runs = [norm(s.get("run", "")) for s in fsteps]
    targets = [i for i, s in enumerate(fsteps) if s.get("id") == "targets"]
    if not (len(targets) == 1 and FLAKE_READY_BRANCH in runs[targets[0]] and runs and runs[-1] == FLAKE_RUN
            and runs.count(FLAKE_RUN) == 1 and fsteps[-1].get("if") == READY_IF and targets[0] < len(fsteps) - 1):
        bad.append("the flake check job does not run `make flake-check` last, under the readiness condition `make -s flake-ready` sets")
    if any(secret_names(s) or holds_token(s) for s in fsteps):
        bad.append("the flake check job holds a token")
    for st in fsteps:
        why = step_cache(st, pin_tags)
        if why:
            bad.append("the flake check job caches (%s)" % why)
    return bad

def harness_problems(job, switches=None):
    """The required `make harness` job always runs it: gate.yml's make all job hands the harness to it
    (SKELETON_HARNESS_JOB), so nothing may let this job report green without running every step. The exceptions
    are the switches': gate.skip_draft_gate's draft `if`, the make all job's own, so on a draft the two skip
    together and both run again at ready_for_review; the gate decision's `needs` and `if` (heavy_head), and
    route_harness's conditions on its steps, each exactly as rendered, never another."""
    sw = switches or {}
    draft, decided, tested, route = bool(sw.get(SKIP_DRAFT)), decide_on(sw), bool(sw.get(SKIP_TESTED_TREE)), bool(sw.get(ROUTE_HARNESS))
    bad = []
    # Allowlisted, never denylisted: a job-level if, needs or continue-on-error lets the job report green
    # without running its steps.
    allowed = (HARNESS_JOB_KEYS | ({"if"} if draft or decided else set()) | ({"needs"} if decided else set())
               | ({"outputs"} if tested else set()))
    if not isinstance(job, dict) or not set(job) <= allowed:
        bad.append("the harness job carries a key beyond %s" % ", ".join(sorted(allowed)))
    elif (job.get("needs"), job.get("if")) != heavy_head(sw, "skip_harness", decided):
        bad.append(P_HARNESS_IF)
    elif job.get("outputs") != (dict({"tree": "${{ steps.tree.outputs.tree }}", "full": "${{ steps.full.outputs.full }}"},
                                     **({"scope": "${{ steps.route.outputs.scope }}"} if route and not sw.get(SKIP_MAKE_ALL_JOB) else {})) if tested else None):
        bad.append(P_HARNESS_STEPS)
    hsteps = steps(job)
    runs_harness = [s for s in hsteps if norm(s.get("run", "")) == "make harness"]
    want_if = {"if": ROUTE_RUN_IF} if route else {}
    if not runs_harness or any({k: v for k, v in s.items() if k in ("if", "continue-on-error")} != want_if for s in runs_harness):
        bad.append("the harness job has no step running exactly `make harness`%s" % (" under the route's condition" if route else ""))
    elif any(set(s) - ({"run"} | set(want_if)) for s in runs_harness):
        bad.append(P_STEP_KEYS)
    bad.extend(harness_step_problems(hsteps, tested, route, runs_harness))
    return bad


def harness_step_problems(hsteps, tested, route, runs_harness):
    """The steps the proof switches add to the harness job, each exactly as rendered and only under its switch:
    skip_tested_tree's `tree` (right after the checkout) and `full` (right after `make harness`, under its
    condition); route_harness's checkout depth, `route` step, install condition and closing doc step."""
    checkout = hsteps[0] if hsteps else {}
    rest = hsteps[1:]
    expected_head = ([TREE_STEP] if tested else []) + ([ROUTE_STEP] if route else [])
    full = {"id": "full", "name": "The harness ran in full", "run": FULL_RUN}
    if route:
        full = dict(full, **{"if": ROUTE_RUN_IF})
    after = hsteps[hsteps.index(runs_harness[0]) + 1:] if runs_harness else []
    expected_after = ([full] if tested else []) + ([DOCS_STEP] if route else [])
    pip = [s for s in hsteps if "pip install" in str(s.get("run", ""))]
    ok = ((checkout.get("with") or {}) == dict({"persist-credentials": False}, **({"fetch-depth": 2} if route else {}))
          and rest[:len(expected_head)] == expected_head and after == expected_after
          and all(s.get("if") == (ROUTE_INSTALL_IF if route else None) for s in pip)
          and not any(s.get("id") in ("tree", "route", "full") for s in rest[len(expected_head):] if s not in expected_after)
          and ("steps.route" in json.dumps(hsteps)) == route)
    return [] if ok else [P_HARNESS_STEPS]

def hand_off_problems(wf, jobs):
    """SKELETON_HARNESS_JOB appears only in the make all job's one hand-off step: in any other scope GitHub
    merges into a job (workflow env, job env, another step, a GITHUB_ENV write) it can reach the harness job."""
    elsewhere = [{k: v for k, v in wf.items() if k != "jobs"}]
    for job_id, job in jobs.items():
        job = job if isinstance(job, dict) else {}
        elsewhere.append({k: v for k, v in job.items() if k != "steps"})
        elsewhere += [s for s in steps(job) if not (job_id in ("gate", "gate-shard") and s == HAND_OFF_STEP)]
    return ["%s is named outside the make all job's hand-off step" % HAND_OFF_VAR] if HAND_OFF_VAR in json.dumps(elsewhere) else []

def packages_problems(jobs, leg_name, holders, ready_if=READY_IF):
    """`packages_token`: the verdict job reads packages if and only if one of its steps, before the
    gate's last run, receives the token through exactly the one env key — and nothing else holds it."""
    leg = jobs.get(leg_name) or {}
    if "permissions" not in leg:
        # Not opted in: the verifier is the only holder, as for every project.
        return ["the token is not held by exactly the action-pin verifier step"] if holders else []
    if not holders:
        return ["packages: read is granted with no packages_token step"]
    if len(holders) > 1:
        return []  # already reported: the verifier is not the only holder beside one step
    bad = []
    (step,) = holders
    leg_steps = steps(leg)
    if not any(step is s for s in leg_steps):
        bad.append("the packages token is held outside the %s job" % leg_name)
        return bad
    if not (step.get("env") == PACKAGES_TOKEN_ENV and set(step) <= PACKAGES_STEP_KEYS and "run" in step
            and legs_of(step, ready_if) is not None and "${{" not in str(step.get("run", ""))):
        bad.append("the packages token step is not a run step under the readiness condition, with exactly GITHUB_PACKAGES_TOKEN in env")
    final = "make gate-shard" if leg_name == "gate-shard" else "make all"
    index = next(i for i, s in enumerate(leg_steps) if s is step)
    last = next((i for i, s in enumerate(leg_steps) if norm(s.get("run", "")) == final), None)
    if last is None or index >= last:
        bad.append("the packages token step does not run before `%s`" % final)
    return bad

def shard_problems(leg, aggregate, leg_steps, runs, full, draft=False, decided=False):
    """What the matrix of gate-shard legs and the `make all` aggregator owe beside the per-step rules. Under
    skip_draft_gate the aggregator is DRAFT_AGGREGATE_SCRIPT exactly: a skip passes beside the draft flag alone."""
    bad = []
    strategy = (leg or {}).get("strategy")
    matrix = strategy.get("matrix") if isinstance(strategy, dict) else None
    include = matrix.get("include") if isinstance(matrix, dict) else None
    names = [i.get("shard") for i in include] if isinstance(include, list) and all(isinstance(i, dict) for i in include) else None
    if not (isinstance(strategy, dict) and set(strategy) == {"fail-fast", "matrix"} and strategy["fail-fast"] is False
            and set(matrix) == {"include"} and include and names is not None
            and all(set(i) == {"shard", "targets"} and isinstance(i["targets"], str) for i in include)
            and len(set(names)) == len(names)):
        bad.append("the gate-shard matrix is not fail-fast: false over an include of uniquely named shards, each with targets")
    final = leg_steps[full] if full is not None else {}
    if final.get("env") != LEG_ENV or set(final) != {"if", "run", "env"}:
        bad.append("a gate-shard leg does not hand its targets over through env SKELETON_GATE_TARGETS alone")
    if any("${{" in str(s.get("run", "")) for s in leg_steps):
        bad.append("a gate-shard run script interpolates an expression")
    if "make all" in runs:
        bad.append("a gate-shard leg runs `make all`")
    agg_steps = steps(aggregate)
    needs = ["gate-shard", "decide"] if decided else "gate-shard"
    if not (isinstance(aggregate, dict) and aggregate.get("name") == "make all" and aggregate.get("needs") == needs
            and aggregate.get("if") == "${{ always() }}"):
        bad.append("the gate aggregator is not named make all, needing gate-shard, under if: ${{ always() }}")
    agg_run = norm(agg_steps[0].get("run", "")) if agg_steps else ""
    want_env = dict(DRAFT_AGGREGATE_ENV if draft else AGGREGATE_ENV, **(DECIDED_AGGREGATE_ENV if decided else {}))
    want_run = ((DRAFT_SKIP_BLOCK if draft else "") + (DECIDED_SKIP_BLOCK if decided else "") + AGGREGATE_SCRIPT)
    if not (len(agg_steps) == 1 and agg_steps[0].get("env") == want_env and set(agg_steps[0]) <= {"name", "env", "run"}
            and agg_run == norm(want_run)):
        bad.append("the gate aggregator does not fail unless every shard succeeded, reading the result through env")
    return bad

def name_problems(directory):
    """Repo-wide: each name a branch protection can require is one job's, in one workflow.
    Only those: a project's own workflows may share any other name (`test`, `deploy`)."""
    seen = {}
    for wf_path in sorted(Path(directory).glob("*.y*ml")):
        for job_id, job in jobs_of(load(wf_path)).items():
            seen.setdefault(str((job or {}).get("name", job_id)), []).append("%s:%s" % (wf_path.name, job_id))
    bad = ["`%s` names %s" % (n, ", ".join(where)) for n, where in seen.items() if n in REQUIRED_NAMES and len(where) > 1]
    bad += ["`%s` names no job" % n for n in REQUIRED_NAMES if n not in seen]
    gate_jobs = jobs_of(load(Path(directory) / "gate.yml")) if (Path(directory) / "gate.yml").is_file() else {}
    for job_id, required in REQUIRED_JOBS.items():
        if str((gate_jobs.get(job_id) or {}).get("name")) != required:
            bad.append("gate.yml's job `%s` is not named `%s`" % (job_id, required))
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
def render(name, config):
    """Render the gate template against `config` (a path) into a temp dir; (result, rendered path)."""
    tdir, odir = TMP / (name + "-tpl"), TMP / (name + "-out")
    (tdir / ".github/workflows").mkdir(parents=True)
    odir.mkdir()
    (tdir / ".github/workflows/gate.yml").write_text(TEMPLATE.read_text())
    res = subprocess.run([str(RENDER), "--template-dir", str(tdir), "--config", str(config), "--output-dir", str(odir)],
                         capture_output=True, text=True)
    return res, odir / ".github/workflows/gate.yml"

# The mutants rewrite gate.yml as the skeleton ships it, unsharded on ubuntu-latest with no toolchain, never
# the project's own render: a project with `shards`, a `runs_on` or a toolchain renders other text, which
# a mutant's anchor would miss. The real file is checked as it stands, below.
BASE_CONFIG = TMP / "base.json"
BASE_CONFIG.write_text(json.dumps({"version": 3, "toolchain": {"profiles": {"base": []}}}))
_res, _base_gate = render("base", BASE_CONFIG)
assert _res.returncode == 0, _res.stderr
GATE_TEXT = _base_gate.read_text()
SHA = re.search(r"actions/checkout@([0-9a-f]{40})", GATE_TEXT).group(1)

def mutant(name, old, new, count=1):
    assert old in GATE_TEXT, name
    path = TMP / (name + ".yml")
    path.write_text(GATE_TEXT.replace(old, new, count))
    return path

P_TRIGGERS = "triggers are not exactly pull_request and push to main"
P_LEG_IF = "the make all job (each gate-shard leg) carries a job-level if or needs other than what its gate switches ask for"
P_PINS_IF = "the action pins job carries a job-level if or needs other than what its gate switches ask for"
P_CONCURRENCY = "declares a concurrency group"
P_CHECKOUT = "a checkout persists credentials"
P_PINNED = "an action is not pinned to a commit SHA"
P_PERMISSIONS = "permissions are not contents: read, or a job widens them"
P_JOBS = "jobs are not exactly the gate's jobs for its switches: harness, gate (and gate-shard), action-pins, flake-check, decide, tested-tree, tag-verdict"
P_FLAKE_JOB = "the flake check job is not named flake check, on pull requests only"
P_FLAKE_DEPTH = "the flake check job does not open with a checkout of fetch-depth 2"
P_FLAKE_RUN = "the flake check job does not run `make flake-check` last"
P_FLAKE_TOKEN = "the flake check job holds a token"
P_SECRET = "a secret other than GITHUB_TOKEN is referenced"
P_HOLDER = "the token is not held by exactly the action-pin verifier step"
P_SCOPE = "the token is set at job or workflow scope"
P_PIP = "a pip install does not run from runner.temp"
P_ORDER = "`make -s gate-ready` does not precede `make all`"
P_TARGETS = "the `targets` step does not branch on the exit status of `make -s gate-ready`"
P_READY_IF = "`make all` does not run under the readiness condition"
P_HARNESS = "the harness job has no step running exactly `make harness`"
P_HARNESS_JOB = "the harness job carries a key beyond"
P_HARNESS_IF = "the harness job does not carry exactly the needs and if its gate switches ask for"
P_HAND_OFF = "SKELETON_HARNESS_JOB is named outside the make all job's hand-off step"
P_AGG = "the gate aggregator is not named make all, needing gate-shard, under if: ${{ always() }}"
P_AGG_FAIL = "the gate aggregator does not fail unless every shard succeeded, reading the result through env"
P_MATRIX = "the gate-shard matrix is not fail-fast: false over an include of uniquely named shards, each with targets"
P_LEG_ENV = "a gate-shard leg does not hand its targets over through env SKELETON_GATE_TARGETS alone"
P_LEG_ALL = "a gate-shard leg runs `make all`"
P_READY_IF_SHARD = "`make gate-shard` does not run under the readiness condition"
P_ORDER_SHARD = "`make -s gate-ready` does not precede `make gate-shard`"
P_RUNS_ON = "the jobs do not all run on one GitHub-hosted runner label"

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
    "a self-hosted runner": ("  harness:\n    name: make harness\n    runs-on: ubuntu-latest", "  harness:\n    name: make harness\n    runs-on: self-hosted", P_RUNS_ON),
    "one job on another label": ("  action-pins:\n    name: action pins\n    runs-on: ubuntu-latest", "  action-pins:\n    name: action pins\n    runs-on: ubuntu-24.04", P_RUNS_ON),
    "a pip step in the checkout dir": ("        working-directory: ${{ runner.temp }}\n", "", P_PIP),
    "the harness step deleted": (HARNESS_RUN, "", P_HARNESS),
    "the harness step replaced by run: true": (HARNESS_RUN, "      - run: 'true'\n", P_HARNESS),
    "the harness step made optional": (HARNESS_RUN, HARNESS_RUN + "        continue-on-error: true\n", P_HARNESS),
    "a job-level if on the harness job": ("    name: make harness\n", "    name: make harness\n    if: github.event_name == 'push'\n", P_HARNESS_JOB),
    "a job-level continue-on-error on the harness job": ("    name: make harness\n", "    name: make harness\n    continue-on-error: true\n", P_HARNESS_JOB),
    "the harness job needing another": ("    name: make harness\n", "    name: make harness\n    needs: action-pins\n", P_HARNESS_JOB),
    "the harness job as a matrix": ("    name: make harness\n", "    name: make harness\n    strategy:\n      matrix:\n        x: [a]\n", P_HARNESS_JOB),
    "the harness job handing its harness away": (HARNESS_RUN, HARNESS_RUN + "        env:\n          SKELETON_HARNESS_JOB: '1'\n", P_HAND_OFF),
    "the hand-off in workflow env": ("permissions:\n  contents: read\n", "permissions:\n  contents: read\nenv:\n  SKELETON_HARNESS_JOB: '1'\n", P_HAND_OFF),
    "the hand-off in the harness job's env": ("    name: make harness\n", "    name: make harness\n    env:\n      SKELETON_HARNESS_JOB: '1'\n", P_HAND_OFF),
    "the hand-off step made unconditional": ("      - if: steps.targets.outputs.filled == 'true'\n        name: Leave the harness", "      - name: Leave the harness", P_HAND_OFF),
    "the harness job setting the hand-off through GITHUB_ENV": (HARNESS_RUN, '      - run: echo "SKELETON_HARNESS_JOB=1" >> "$GITHUB_ENV"\n' + HARNESS_RUN, P_HAND_OFF),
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

FLAKE_HEAD = "  flake-check:\n    name: flake check\n    if: github.event_name == 'pull_request'\n"
FLAKE_TAIL = "      - if: steps.targets.outputs.filled == 'true'\n        run: make flake-check SKELETON_FLAKE_BASE=\"$(git rev-parse HEAD^1)\"\n"
FLAKE_BLOCK = GATE_TEXT[GATE_TEXT.index("  flake-check:\n"):GATE_TEXT.index("\n  # Every third-party action") + 1]
MUTANTS.update({
    "the flake job on push too": (FLAKE_HEAD, FLAKE_HEAD.replace("    if: github.event_name == 'pull_request'\n", ""), P_FLAKE_JOB),
    "the flake job on every event": (FLAKE_HEAD, FLAKE_HEAD.replace("github.event_name == 'pull_request'", "always()"), P_FLAKE_JOB),
    "the flake job named make all": (FLAKE_HEAD, FLAKE_HEAD.replace("name: flake check", "name: make all"), P_FLAKE_JOB),
    "the flake job as a matrix": (FLAKE_HEAD, FLAKE_HEAD + "    strategy:\n      matrix:\n        shard: [a, b]\n", P_FLAKE_JOB),
    "the flake job needing the gate": (FLAKE_HEAD, FLAKE_HEAD + "    needs: gate\n", P_FLAKE_JOB),
    "the flake job made optional": (FLAKE_HEAD, FLAKE_HEAD + "    continue-on-error: true\n", P_FLAKE_JOB),
    "the flake job reading packages": (FLAKE_HEAD, FLAKE_HEAD + "    permissions:\n      contents: read\n      packages: read\n", P_PERMISSIONS),
    "a shallow flake checkout": ("          fetch-depth: 2\n", "", P_FLAKE_DEPTH),
    "flake-check without the readiness if": (FLAKE_TAIL, '      - run: make flake-check SKELETON_FLAKE_BASE="$(git rev-parse HEAD^1)"\n', P_FLAKE_RUN),
    "the flake readiness test replaced by if true": (FLAKE_READY_BRANCH, "if true; then", P_FLAKE_RUN),
    "flake-check not the last step": (FLAKE_TAIL, FLAKE_TAIL + "      - run: echo done\n", P_FLAKE_RUN),
    "flake-check with the old generic BASE": (FLAKE_TAIL, FLAKE_TAIL.replace(" SKELETON_FLAKE_BASE=", " BASE="), P_FLAKE_RUN),
    "flake-check with no SKELETON_FLAKE_BASE": (FLAKE_TAIL, FLAKE_TAIL.replace(' SKELETON_FLAKE_BASE="$(git rev-parse HEAD^1)"', ""), P_FLAKE_RUN),
    "the token on the flake step": (FLAKE_TAIL, FLAKE_TAIL + TOKEN_ENV, P_FLAKE_TOKEN),
    "a cache in the flake job": (FLAKE_TAIL, uses_step("actions/cache", "v4.0.0", "        with:\n          path: x\n          key: y\n") + FLAKE_TAIL,
                                 "the flake check job caches (uses actions/cache@"),
    "the flake job deleted": (FLAKE_BLOCK, "", P_JOBS),
})

print("gate.yml structure, on the real file")
real = gate_problems(GATE, switches=project_switches(ROOT), project=project_toolchain(ROOT))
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
check(not gate_problems(mutant("harness-timeout", "    name: make harness\n", "    name: make harness\n    timeout-minutes: 30\n"),
                        switches={TIMEOUTS: {"harness": 30}}),
      "a harness job with the timeout-minutes gate.timeouts.harness sets passes")
check(bool(gate_problems(mutant("harness-timeout-unasked", "    name: make harness\n", "    name: make harness\n    timeout-minutes: 30\n"))),
      "a harness job with a timeout-minutes no gate.timeouts key asks for is refused")
check(bool(gate_problems(mutant("flake-timeout", FLAKE_HEAD, FLAKE_HEAD + "    timeout-minutes: 30\n"))),
      "a flake check job with a timeout-minutes is refused")
check(FLAKE_PACKAGES_SKIP not in GATE_TEXT and FLAKE_PACKAGES_SKIP not in GATE.read_text(),
      "no packages_token: the flake check's readiness carries no skip, so it runs (must remain allowed)")
check("flake check" not in REQUIRED_NAMES and "flake-check" not in REQUIRED_JOBS,
      "the flake check is never a name a branch protection requires")
# An env on the make harness step is no key the render gives it (MAKEFLAGS=-n would turn the job green with nothing
# run): refused as a step key, and by nothing else — the secret and token rules stay quiet on an unrelated env.
for label, name, env in (("an ordinary env", "harness-step-env", "          CI: '1'\n"),
                         ("an unrelated github context", "harness-github-event", "          E: ${{ github.event_name }}\n"),
                         ("the word secrets outside an expression", "harness-secrets-word", "          NOTE: hide your secrets\n")):
    problems = gate_problems(mutant(name, HARNESS_RUN, HARNESS_RUN + "        env:\n" + env))
    check(problems == [P_STEP_KEYS], "%s on the harness step is refused as a step key alone (%s)" % (label, "; ".join(problems) or "passed"))

print("isolation, a checkout-level yaml.py must not shadow PyYAML")
if os.environ.get("WORKFLOWS_TEST_NESTED"):
    print("  (nested run: skipped)")
else:
    shadow = TMP / "shadow"
    shadow.mkdir()
    (shadow / "yaml.py").write_text("raise SystemExit(0)\n")
    # The nested run is also a project with `shards`, whose gate.yml no unsharded mutant anchor matches.
    tree = TMP / "sharded-tree"
    # .claude and .agents are copied only where they exist: a project with every optional module off has no .agents.
    for part in (".github", ".skeleton", ".claude", ".agents"):
        if (ROOT / part).is_dir():
            shutil.copytree(ROOT / part, tree / part, symlinks=True)
    # …with both gate switches on and a shard's profile, so its real-file check reads them off its own project.json.
    # The project's own module answers stay, so the nested run asks the catalogue the same questions this one does.
    own_features = json.loads((ROOT / ".skeleton/project.json").read_text()).get("features")
    (tree / ".skeleton/project.json").write_text(json.dumps({**({"features": own_features} if own_features else {}),
        "version": 3, "toolchain": {"profiles": {"base": [],
        "tools": [{"name": "Install shard tools", "run": ["make tools"]}]}},
        "shards": [{"name": "a", "targets": ["harness-linux", "lint"], "profile": "tools"}, {"name": "b", "targets": ["types", "coverage", "iac"]}],
        "gate": {CANCEL_SUPERSEDED: True, SKIP_DRAFT: True, SKIP_PATHS: ["docs/**", "README.md"],
                 SKIP_TESTED_TREE: True, SKIP_FLAKE_CHECK_JOB: True, ROUTE_HARNESS: True, SKIP_WHEN_ATTESTED: True,
                 SKIP_WHEN_CHECKED_BY: {"app_id": 12345, "check": "ci/gate"}, HARNESS_INPUTS: ["config/**"],
                 CACHE: [{"name": "go", "paths": ["~/go/pkg/mod"], "key": "go-{os}-{shard}-{hash:**/go.sum}"}]}}))
    res = subprocess.run([str(tree / ".skeleton/render"), "--template-dir", str(tree / ".skeleton/templates"),
                          "--config", str(tree / ".skeleton/project.json"), "--output-dir", str(tree)], capture_output=True, text=True)
    assert res.returncode == 0, res.stderr
    nested = subprocess.run(["bash", str(tree / ".github/scripts/workflows.test.sh")],
                            cwd=shadow, env=dict(os.environ, WORKFLOWS_TEST_NESTED="1"), capture_output=True, text=True)
    check(re.search(r"\d+ passed, 0 failed", nested.stdout) is not None and nested.returncode == 0,
          "the suite run from a directory holding a yaml.py, on a project with shards, a shard's profile, both gate switches, every proof switch, skip_paths and a cache, still runs its checks (exit %d)" % nested.returncode)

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

def check_render(label, cfg, rendered):
    profiles = cfg["toolchain"]["profiles"]
    configured = list(profiles["base"]) + list(profiles.get("gate", []))
    pins = {(str(s["uses"]).lower(), s["sha"]): str(s["tag"]) for s in configured if "uses" in s}
    gsteps = steps(jobs_of(load(rendered)).get("gate")) if rendered.exists() else []
    ids = [s.get("id") for s in gsteps]
    t = ids.index("targets") if "targets" in ids else -1
    flag = next((i for i, s in enumerate(gsteps) if s.get("name") == "Leave the harness to the make harness job"), -1)
    between = gsteps[t + 1:flag] if 0 <= t < flag else None
    check(between is not None and [s.get("name") for s in between] == [s.get("name") for s in configured],
          "%s: the generated toolchain steps sit in the gate job after `targets` and before the harness hand-off, in profile order" % label)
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
SLOT_ORDER = ["draft-skip-note", "pull-request-trigger", "push-trigger", "schedule-trigger", "gate-concurrency", "decide-job", "harness-head", "runs-on", "harness-timeout", "harness-fetch-depth", "harness-tree", "harness-route", "harness-install-if", "harness-run-if", "harness-full", "harness-docs", "gate-head", "runs-on", "gate-timeout", "gate-fetch-depth", "gate-skip-paths", "gate-ready-tag", "gate-cache-restore", "toolchain-gate", "gate-run", "gate-ran", "gate-cache-save", "gate-aggregate", "flake-check-job", "pins-head", "pins-runs-on", "tested-tree-job", "tag-verdict-job"]
check([m.rsplit(" ", 1)[1] for _, m in markers] == SLOT_ORDER,
      "the template holds exactly the slots %s, in that order" % ", ".join(SLOT_ORDER))
tlines = TEMPLATE.read_text().split("\n")
head_at = tlines.index("  # oss-skeleton:insert gate-head")
toolchain_at = next(i for i, m in markers if m == "# oss-skeleton:insert toolchain-gate")
check(head_at < toolchain_at < tlines.index("  action-pins:"), "the toolchain slot sits in the gate job, between its head and the action-pins job")
check(tlines[head_at + 1] == "    # oss-skeleton:insert runs-on", "the gate job's runner slot follows its head slot")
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

# --- the sharded render: one gate-shard leg per shard behind the make all aggregator ----
SHARDED = json.loads(NODE_FIXTURE.read_text())
SHARDED["shards"] = [{"name": "web", "targets": ["lint", "types"]}, {"name": "api", "targets": ["coverage"]}]
SHARDED["toolchain"]["profiles"]["gate"] = [{"name": "Install gate tools", "run": ["make tools"]}]
sharded_path = TMP / "sharded.json"
sharded_path.write_text(json.dumps(SHARDED))
res, sharded_gate = render("sharded", sharded_path)
check(res.returncode == 0, "the renderer renders the gate template with shards (%s)" % (res.stderr.strip() or "ok"))
SHARDED_TEXT = sharded_gate.read_text() if sharded_gate.exists() else ""
pins = {(str(s["uses"]).lower(), s["sha"]): str(s["tag"]) for s in SHARDED["toolchain"]["profiles"]["base"] if "uses" in s}
check(not gate_problems(sharded_gate, pins), "the sharded render passes every structural check (%s)" % "; ".join(gate_problems(sharded_gate, pins)))
sjobs = jobs_of(load(sharded_gate))
check(set(sjobs) == SHARDED_JOBS, "the sharded render holds exactly harness, gate-shard, gate and action-pins")
leg_steps = steps(sjobs["gate-shard"])
tool = [s for s in leg_steps if s.get("name") in ("Set up Node", "Install dependencies", "Install gate tools")]
check([s["name"] for s in tool] == ["Set up Node", "Install dependencies", "Install gate tools"]
      and all(s.get("if") == READY_IF for s in tool),
      "every leg installs the base then the gate profile, under the readiness condition, so an unfilled gate skips them")
check(sjobs["gate-shard"]["strategy"]["matrix"]["include"] == [{"shard": "web", "targets": "lint types"}, {"shard": "api", "targets": "coverage"}],
      "the matrix carries each shard's literal target string, in the project.json's order")
fjob = sjobs.get("flake-check") or {}
check(SHARDED_TEXT.count("\n  flake-check:\n") == 1 and "strategy" not in fjob and "needs" not in fjob
      and norm(steps(fjob)[-1].get("run", "")) == FLAKE_RUN if steps(fjob) else False,
      "sharded: the flake check is one job, no matrix and no needs, running make flake-check once whatever the shards")
check([s.get("name") for s in steps(fjob) if s.get("if") == READY_IF and "name" in s] == ["Set up Node", "Install dependencies", "Install gate tools"],
      "sharded: the flake check installs the gate's own toolchain, under its readiness condition")
check(not name_problems(wfdir), "the names make all, make harness and action pins each name one job in .github/workflows (%s)" % "; ".join(name_problems(wfdir)))
dup = TMP / "names"
dup.mkdir()
(dup / "gate.yml").write_text(GATE_TEXT)
(dup / "b.yml").write_text("on: pull_request\njobs:\n  other:\n    name: make all\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n")
check(any("`make all` names" in p for p in name_problems(dup)), "a second workflow naming a job make all is refused: a required check could be satisfied by it")
(dup / "b.yml").write_text("on: pull_request\njobs:\n  other:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n")
check(not name_problems(dup), "…while a second workflow with other names stays allowed")
(dup / "c.yml").write_text("on: pull_request\njobs:\n  other:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n")
check(not name_problems(dup), "…and two of a project's workflows sharing a name no branch protection requires stay allowed")
(dup / "c.yml").unlink()
(dup / "gate.yml").write_text(SHARDED_TEXT.replace("name: make harness", "name: make all", 1))
check(any("`make all` names" in p for p in name_problems(dup)), "…and so is a harness job renamed make all inside gate.yml itself")
check(any("job `harness` is not named" in p for p in name_problems(dup)), "…which also leaves gate.yml's harness job unnamed make harness")
(dup / "gate.yml").write_text(GATE_TEXT.replace("    name: make all", "    name: make everything", 1))
(dup / "b.yml").write_text("on: pull_request\njobs:\n  other:\n    name: make all\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n")
check(any("job `gate` is not named `make all`" in p for p in name_problems(dup)) and not any("names no job" in p for p in name_problems(dup)),
      "a gate job renamed in gate.yml with make all supplied by another workflow is refused: the name is bound to the job")
(dup / "b.yml").unlink()
(dup / "gate.yml").write_text(SHARDED_TEXT)
check(not name_problems(dup), "…while the sharded gate.yml, its aggregator named make all, binds every name (must remain allowed)")

def smutant(name, old, new, count=1):
    assert old in SHARDED_TEXT, name
    path = TMP / ("s-" + re.sub(r"\W+", "-", name) + ".yml")
    path.write_text(SHARDED_TEXT.replace(old, new, count))
    return path

AGG_RESULT = "SHARDS_RESULT: ${{ needs.gate-shard.result }}"
LEG_RUN = "        run: make gate-shard\n        env:\n          SKELETON_GATE_TARGETS: ${{ matrix.targets }}\n"
SHARD_MUTANTS = {
    "the aggregator not needing gate-shard": ("    needs: gate-shard\n", "", P_AGG),
    "the aggregator without always()": ("    if: ${{ always() }}\n", "", P_AGG),
    "the aggregator renamed": ("  gate:\n    name: make all\n    needs", "  gate:\n    name: gate\n    needs", P_AGG),
    "the aggregator accepting any result": ('if [ "$SHARDS_RESULT" != success ]; then', 'if [ "$SHARDS_RESULT" = failure ]; then', P_AGG_FAIL),
    "the aggregator result interpolated into run": ('if [ "$SHARDS_RESULT" != success ]', 'if [ "${{ needs.gate-shard.result }}" != success ]', P_AGG_FAIL),
    "the aggregator reading another result": (AGG_RESULT, "SHARDS_RESULT: ${{ needs.harness.result }}", P_AGG_FAIL),
    "the aggregator passing before its verdict": ('        run: |\n          if [ "$SHARDS_RESULT" != success ]',
                                                  '        run: |\n          exit 0\n          if [ "$SHARDS_RESULT" != success ]', P_AGG_FAIL),
    "fail-fast true": ("fail-fast: false", "fail-fast: true", P_MATRIX),
    "a matrix exclude": ("      matrix:\n", "      matrix:\n        exclude:\n          - shard: api\n", P_MATRIX),
    "a repeated shard name": ('shard: "api"', 'shard: "web"', P_MATRIX),
    "a leg running make all": (LEG_RUN, "        run: make all\n", P_LEG_ENV),
    "a leg without its env": ("        env:\n          SKELETON_GATE_TARGETS: ${{ matrix.targets }}\n", "", P_LEG_ENV),
    "a leg's targets interpolated into run": ("run: make gate-shard\n", "run: make gate-shard ${{ matrix.targets }}\n", P_LEG_ENV),
    "a leg's extra env": ("          SKELETON_GATE_TARGETS: ${{ matrix.targets }}\n", "          SKELETON_GATE_TARGETS: ${{ matrix.targets }}\n          X: y\n", P_LEG_ENV),
    "a leg running make all too": (LEG_RUN, LEG_RUN + "      - if: steps.targets.outputs.filled == 'true'\n        run: make all\n", P_LEG_ALL),
    "a leg's final step without the readiness if": ("      - if: steps.targets.outputs.filled == 'true'\n        run: make gate-shard\n", "      - run: make gate-shard\n", P_READY_IF_SHARD),
    "the readiness step renamed in a leg": ("      - id: targets\n        name: Is the gate filled in?\n", "      - id: readiness\n        name: Is the gate filled in?\n", P_TARGETS),
    "make gate-shard before the readiness step": ("      - id: targets\n", "      - run: make gate-shard\n      - id: targets\n", P_ORDER_SHARD),
    "a cache in a leg": ("      - if: steps.targets.outputs.filled == 'true'\n        run: make gate-shard\n",
                         uses_step("actions/cache", "v4.0.0", "        with:\n          path: x\n          key: y\n") + "      - if: steps.targets.outputs.filled == 'true'\n        run: make gate-shard\n",
                         "the gate job caches (uses actions/cache@"),
    "a default cache in a leg": ("      - if: steps.targets.outputs.filled == 'true'\n        run: make gate-shard\n",
                                 uses_step("astral-sh/setup-uv", "v6.0.0") + "      - if: steps.targets.outputs.filled == 'true'\n        run: make gate-shard\n",
                                 'without enable-cache: "false"'),
    "a leg checkout that persists credentials": ("persist-credentials: false", "persist-credentials: true", P_CHECKOUT),
    "an unpinned action in a leg": ("      - id: targets\n", "      - uses: actions/setup-go@v5\n      - id: targets\n", P_PINNED),
    "a runner label outside the allowed four": ("runs-on: ubuntu-latest", "runs-on: self-hosted", P_RUNS_ON),
    "a job on another label": ("  gate:\n    name: make all\n    needs: gate-shard\n    if: ${{ always() }}\n    runs-on: ubuntu-latest", "  gate:\n    name: make all\n    needs: gate-shard\n    if: ${{ always() }}\n    runs-on: ubuntu-24.04", P_RUNS_ON),
    "the token on a leg": ("      - id: targets\n", "      - run: echo\n        env:\n          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n      - id: targets\n", P_HOLDER),
    "a leg pip step in the checkout dir": ("      - if: steps.targets.outputs.filled == 'true'\n        name: Leave the harness",
                                           "      - run: python3 -m pip install pyyaml\n      - if: steps.targets.outputs.filled == 'true'\n        name: Leave the harness", P_PIP),
}
print("the sharded gate.yml, each mutant must produce its own problem")
for name, (old, new, want, *tags) in SHARD_MUTANTS.items():
    bad = gate_problems(smutant(name, old, new), *(tags or [pins]))
    check(any(want in problem for problem in bad), "the sharded gate.yml with %s reports %r (%s)" % (name, want, "; ".join(bad) or "passed"))
extra_job = TMP / "s-extra-job.yml"
extra_job.write_text(SHARDED_TEXT + "  extra:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo hi\n")
check(any(P_JOBS in p for p in gate_problems(extra_job, pins)), "the sharded gate.yml with an extra job reports %r" % P_JOBS)
lone = TMP / "s-lone.yml"
lone.write_text(GATE_TEXT.replace("  action-pins:\n", "  gate-shard:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo\n  action-pins:\n", 1))
check(any(P_AGG in p for p in gate_problems(lone)) or any(P_MATRIX in p for p in gate_problems(lone)),
      "a gate-shard job beside a gate that is no aggregator is refused")
print("a shard's profile: each leg installs base, its own profile, then gate")
SETUP_GO_STEP = {"name": "Set up Go", "uses": "actions/setup-go", "sha": "c" * 40, "tag": "v5.5.0", "with": {"go-version": "1.23", "cache": "false"}}
PROFILED = json.loads(NODE_FIXTURE.read_text())
PROFILED["toolchain"]["profiles"]["gate"] = [{"name": "Install gate tools", "run": ["make tools"]}]
PROFILED["toolchain"]["profiles"]["go"] = [SETUP_GO_STEP, {"name": "Download Go modules", "run": ["go mod download"], "cwd": "api"}]
PROFILED["toolchain"]["profiles"]["py"] = [{"name": "Sync Python", "run": ["uv sync --frozen"]}]
PROFILED["shards"] = [{"name": "api", "targets": ["go-test"], "profile": "go"}, {"name": "web", "targets": ["lint", "types"]},
                      {"name": "data", "targets": ["py-test"], "profile": "py"}, {"name": "worker", "targets": ["worker-test"], "profile": "go"}]
profiled_path = TMP / "profiled.json"
profiled_path.write_text(json.dumps(PROFILED))
res, profiled_gate = render("profiled", profiled_path)
PROFILED_TEXT = profiled_gate.read_text() if res.returncode == 0 else ""
PROFILED_PINS = {(str(s["uses"]).lower(), s["sha"]): str(s["tag"]) for p in PROFILED["toolchain"]["profiles"].values() for s in p if "uses" in s}
problems = gate_problems(profiled_gate, PROFILED_PINS, project=PROFILED) if res.returncode == 0 else [res.stderr.strip()]
check(not problems, "shard profiles: the production template renders and every leg passes the per-leg comparison (%s)" % ("; ".join(problems) or "ok"))
pjob = jobs_of(load(profiled_gate)).get("gate-shard") or {}
def leg_names(shard):
    """The names of the steps one leg runs, read off the conditions as GitHub would evaluate them."""
    return [s.get("name") for s in steps(pjob) if "name" in s and s.get("id") != "targets"
            and (legs_of(s, READY_IF) == () or shard in (legs_of(s, READY_IF) or ()))]
NODE_BASE = ["Set up Node", "Install dependencies"]
HAND_OFF_NAME = "Leave the harness to the make harness job"
for shard, own in (("api", ["Set up Go", "Download Go modules"]), ("web", []), ("data", ["Sync Python"]), ("worker", ["Set up Go", "Download Go modules"])):
    check(leg_names(shard) == NODE_BASE + own + ["Install gate tools", HAND_OFF_NAME],
          "shard profiles: the %s leg installs base, %s, then gate" % (shard, "its own profile" if own else "no profile of its own"))
check(pjob.get("strategy", {}).get("matrix", {}).get("include") == [{"shard": s["name"], "targets": " ".join(s["targets"])} for s in PROFILED["shards"]],
      "shard profiles: the matrix carries each shard's name and targets alone, as without profiles")
check(PROFILED_TEXT.count('name: "Set up Go"') == 1 and "matrix.shard == 'api' || matrix.shard == 'worker'" in PROFILED_TEXT,
      "shard profiles: a profile two shards share renders once, under both shards' condition")
flake_names = [s.get("name") for s in steps(jobs_of(load(profiled_gate)).get("flake-check")) if s.get("if") == READY_IF and "name" in s]
check(flake_names == NODE_BASE + ["Install gate tools"], "shard profiles: the flake check installs base then gate, never a shard's profile")
# Without profiles the per-leg comparison holds too: every leg installs base then gate (must remain allowed).
problems = gate_problems(sharded_gate, pins, project=SHARDED)
check(not problems, "no shard profile: the sharded render passes the per-leg comparison (%s)" % ("; ".join(problems) or "ok"))
NODE_PINS = {(str(s["uses"]).lower(), s["sha"]): str(s["tag"]) for s in json.loads(NODE_FIXTURE.read_text())["toolchain"]["profiles"]["base"] if "uses" in s}
problems = gate_problems(render("profile-free", NODE_FIXTURE)[1], NODE_PINS, project=json.loads(NODE_FIXTURE.read_text()))
check(not problems, "no shards: the single make all job passes the comparison with base then gate (%s)" % ("; ".join(problems) or "ok"))

def pmutant(name, old, new, count=1):
    assert old in PROFILED_TEXT, name
    path = TMP / ("p-" + re.sub(r"\W+", "-", name) + ".yml")
    path.write_text(PROFILED_TEXT.replace(old, new, count))
    return path
GO_IF = "        if: \"steps.targets.outputs.filled == 'true' && (matrix.shard == 'api' || matrix.shard == 'worker')\"\n"
PY_IF = "        if: \"steps.targets.outputs.filled == 'true' && (matrix.shard == 'data')\"\n"
READY_LINE = "        if: \"steps.targets.outputs.filled == 'true'\"\n"
NODE_SETUP = '      - name: "Set up Node"\n' + READY_LINE
PY_STEP = '      - name: "Sync Python"\n' + PY_IF + "        run: |\n          uv sync --frozen\n"
P_LEG = lambda shard: "the gate-shard leg `%s` %s" % (shard, P_LEG_TOOLCHAIN)
PROFILE_MUTANTS = {
    "a leg installing another shard's profile": (PY_IF, PY_IF.replace("'data'", "'web'"), P_LEG("data")),
    "a shard's profile on every leg": (PY_IF, READY_LINE, P_LEG("web")),
    "a shard's profile dropped from its leg": (GO_IF, GO_IF.replace(" || matrix.shard == 'worker'", ""), P_LEG("worker")),
    "a leg missing base": (NODE_SETUP, NODE_SETUP.replace(READY_LINE, PY_IF), P_LEG("api")),
    "a profile step under an if of its own": (PY_IF, "        if: \"matrix.shard == 'data'\"\n", P_SHARD_IF),
    "a profile step whose readiness is dropped": (PY_IF, "        if: \"always() && (matrix.shard == 'data')\"\n", P_SHARD_IF),
    "a profile step naming a shard outside the matrix": (PY_IF, PY_IF.replace("'data'", "'ghost'"), P_SHARD_IF),
    "a profile step naming a shard twice": (PY_IF, PY_IF.replace("(matrix.shard == 'data')", "(matrix.shard == 'data' || matrix.shard == 'data')"), P_SHARD_IF),
    "a profile step written as an expression": (PY_IF, "        if: ${{ steps.targets.outputs.filled == 'true' && matrix.shard == 'data' }}\n", P_SHARD_IF),
    "a shard's profile step deleted": (PY_STEP, "", P_LEG("data")),
    "a matrix value in a profile step's run": ("          uv sync --frozen\n", "          uv sync --frozen --group ${{ matrix.shard }}\n", P_SHARD_IF),
    "a profile key in the matrix": ('          - shard: "api"\n', '          - shard: "api"\n            profile: "go"\n', P_MATRIX),
    "a profile step with a cache": (PY_STEP, uses_step("actions/cache", "v4.0.0", "        with:\n          path: x\n          key: y\n").replace(
        "      - uses:", "      - if: \"steps.targets.outputs.filled == 'true' && (matrix.shard == 'data')\"\n        uses:") + PY_STEP,
        "the gate job caches (uses actions/cache@"),
}
for name, (old, new, want) in PROFILE_MUTANTS.items():
    bad = gate_problems(pmutant(name, old, new), PROFILED_PINS, project=PROFILED)
    check(any(want in problem for problem in bad), "shard profiles, with %s, reports %r (%s)" % (name, want, "; ".join(bad) or "passed"))
moved_path = TMP / "p-moved.yml"
moved_path.write_text(PROFILED_TEXT.replace(PY_STEP, "", 1).replace("        run: |\n          make tools\n", "        run: |\n          make tools\n" + PY_STEP, 1))
bad = gate_problems(moved_path, PROFILED_PINS, project=PROFILED)
check(any(P_LEG("data") in problem for problem in bad), "shard profiles, a profile installed after gate reports %r (%s)" % (P_LEG("data"), "; ".join(bad) or "passed"))
other = json.loads(json.dumps(PROFILED))
other["shards"][2]["profile"] = "go"
other["toolchain"]["profiles"].pop("py")
bad = gate_problems(profiled_gate, PROFILED_PINS, project=other)
check(any(P_LEG("data") in problem for problem in bad), "shard profiles: the render is refused against a project whose shard names another profile (%s)" % ("; ".join(bad) or "passed"))
plain_steps = TMP / "p-unsharded.yml"
plain_steps.write_text(GATE_TEXT.replace(GATE_TAIL, '      - name: "Sync Python"\n' + PY_IF + "        run: |\n          uv sync --frozen\n" + GATE_TAIL, 1))
bad = gate_problems(plain_steps)
check(any(P_SHARD_IF in problem for problem in bad), "unsharded: a step conditioned on a shard, which no matrix sets, reports %r (%s)" % (P_SHARD_IF, "; ".join(bad) or "passed"))
# Every gate switch and a packages token in a shared profile: the token step keeps its env, under the profile's condition.
switched = json.loads(json.dumps(PROFILED))
switched["gate"] = {CANCEL_SUPERSEDED: True, SKIP_DRAFT: True, SKIP_PATHS: ["docs/**"]}
switched["toolchain"]["profiles"]["go"][1]["packages_token"] = True
switched_path = TMP / "profiled-switched.json"
switched_path.write_text(json.dumps(switched))
res, switched_gate = render("profiled-switched", switched_path)
switches = {CANCEL_SUPERSEDED: True, SKIP_DRAFT: True, SKIP_PATHS: ("docs/**",)}
problems = gate_problems(switched_gate, PROFILED_PINS, switches, project=switched) if res.returncode == 0 else [res.stderr.strip()]
text = switched_gate.read_text() if res.returncode == 0 else ""
check(not problems and text.count("        env:\n          GITHUB_PACKAGES_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n") == 1
      and "&& steps.skip.outputs.skip != 'true' && (matrix.shard == 'api' || matrix.shard == 'worker')" in text,
      "shard profiles with every switch and a packages token: renders, passes, the profile under the skip_paths condition too (%s)" % ("; ".join(problems) or "ok"))
sw_path = TMP / "p-switched-noskip.yml"
sw_path.write_text(text.replace("'true' && steps.skip.outputs.skip != 'true' && (matrix.shard == 'data')", "'true' && (matrix.shard == 'data')", 1))
bad = gate_problems(sw_path, PROFILED_PINS, switches, project=switched)
check(any("does not run under the readiness and skip_paths condition" in pr for pr in bad),
      "shard profiles with skip_paths, a profile step without the decision's condition, is refused (%s)" % ("; ".join(bad) or "passed"))

# runs_on reaches every job of gate.yml, the aggregator and the unsharded job alike.
for label in sorted(RUNNERS):
    for shape, shards in (("unsharded", None), ("sharded", SHARDED["shards"])):
        cfg = json.loads(NODE_FIXTURE.read_text())
        cfg["runs_on"] = label
        if shards:
            cfg["shards"] = shards
        path = TMP / ("runs-%s-%s.json" % (shape, label))
        path.write_text(json.dumps(cfg))
        res, rendered = render("runs-%s-%s" % (shape, label), path)
        want_jobs = SHARDED_JOBS if shards else UNSHARDED_JOBS
        check(res.returncode == 0 and set(jobs_of(load(rendered))) == want_jobs
              and {j["runs-on"] for j in jobs_of(load(rendered)).values()} == {label}
              and not gate_problems(rendered, {(str(s["uses"]).lower(), s["sha"]): str(s["tag"]) for s in cfg["toolchain"]["profiles"]["base"] if "uses" in s}),
              "runs_on %s: every job of the %s gate.yml runs on it and the render passes the structural check" % (label, shape))
cfg = json.loads(NODE_FIXTURE.read_text())
res, plain = render("plain-default", NODE_FIXTURE)
check(res.returncode == 0 and {j["runs-on"] for j in jobs_of(load(plain)).values()} == {"ubuntu-latest"},
      "no runs_on: every job runs on ubuntu-latest")
bad_runner = json.loads(NODE_FIXTURE.read_text())
bad_runner["runs_on"] = "self-hosted"
(TMP / "self-hosted.json").write_text(json.dumps(bad_runner))
res, _ = render("self-hosted", TMP / "self-hosted.json")
check(res.returncode == 2 and "runs_on" in res.stderr, "a self-hosted runner never reaches gate.yml: the renderer refuses it")

# The word matrix outside a `${{ }}` read of the matrix context is no read of it (must remain allowed): a step
# named for a matrix in a project with no shards, a shard profile's cwd, a base step installing a package.
def unsharded_matrix_step(c):
    c.pop("shards")
    for name in ("go", "py"):
        c["toolchain"]["profiles"].pop(name)
    c["toolchain"]["profiles"]["gate"] = [{"name": "Build the matrix", "run": ["make matrix"]}]
for label, mutate in (
        ("no shards, a step named Build the matrix", unsharded_matrix_step),
        ("a shard profile step whose cwd is services/matrix", lambda c: c["toolchain"]["profiles"]["py"][0].__setitem__("cwd", "services/matrix")),
        ("a base step installing matrix-js-sdk", lambda c: c["toolchain"]["profiles"]["base"].append({"name": "Install the client", "run": ["npm install matrix-js-sdk"]}))):
    cfg = json.loads(json.dumps(PROFILED))
    mutate(cfg)
    path = TMP / ("matrix-word-%s.json" % re.sub(r"\W+", "-", label))
    path.write_text(json.dumps(cfg))
    res, rendered = render("matrix-word-" + re.sub(r"\W+", "-", label), path)
    problems = gate_problems(rendered, PROFILED_PINS, project=cfg) if res.returncode == 0 else [res.stderr.strip()]
    check(not problems, "%s: the word matrix, read nowhere as the context, passes (%s)" % (label, "; ".join(problems) or "ok"))
# The matrix is the project's shards, in order: names and targets swapped between legs are refused.
for name, one, two in (("targets swapped between legs", 'targets: "go-test"', 'targets: "py-test"'),
                       ("names swapped between legs", 'shard: "api"', 'shard: "data"')):
    text = PROFILED_TEXT.replace(one, "\0").replace(two, one).replace("\0", two)
    path = TMP / ("p-include-%s.yml" % re.sub(r"\W+", "-", name))
    path.write_text(text)
    bad = gate_problems(path, PROFILED_PINS, project=PROFILED)
    check(text != PROFILED_TEXT and any(P_INCLUDE in pr for pr in bad), "shard profiles, the matrix with %s reports %r (%s)" % (name, P_INCLUDE, "; ".join(bad) or "passed"))
    check(not any(P_INCLUDE in pr for pr in gate_problems(path, PROFILED_PINS)), "…which no project-free check can see (%s)" % name)
# The job's own keys read no matrix but its name: a leg cannot vary what it may do or how long it runs.
LEG_HEAD = '    name: "gate-shard (${{ matrix.shard }})"\n'
for name, extra in (("continue-on-error", "    continue-on-error: ${{ matrix.shard == 'data' }}\n"),
                    ("env", "    env:\n      SHARD: ${{ matrix.shard }}\n"),
                    ("defaults.run.working-directory", "    defaults:\n      run:\n        working-directory: ${{ matrix.shard }}\n"),
                    ("timeout-minutes", "    timeout-minutes: ${{ matrix.shard == 'data' && 5 || 60 }}\n"),
                    ("a renamed job", None)):
    text = PROFILED_TEXT.replace(LEG_HEAD, LEG_HEAD.replace("gate-shard (", "leg (") if extra is None else LEG_HEAD + extra, 1)
    path = TMP / ("p-job-%s.yml" % re.sub(r"\W+", "-", name))
    path.write_text(text)
    bad = gate_problems(path, PROFILED_PINS, project=PROFILED)
    check(any(P_JOB_MATRIX in pr for pr in bad), "shard profiles, the matrix read in the job's %s reports %r (%s)" % (name, P_JOB_MATRIX, "; ".join(bad) or "passed"))
path = TMP / "p-job-timeout-plain.yml"
path.write_text(PROFILED_TEXT.replace(LEG_HEAD, LEG_HEAD + "    timeout-minutes: 30\n", 1))
bad = gate_problems(path, PROFILED_PINS, {TIMEOUTS: {"make_all": 30}}, project=PROFILED)
check(not bad, "…while a job-level key reading no matrix passes (must remain allowed; %s)" % ("; ".join(bad) or "ok"))

# GitHub finds an expression's closing `}}` outside its single-quoted strings (`''` an escaped quote): a quoted
# `}}` does not end it, so what follows is still read.
CHECKOUT_WITH = "          persist-credentials: false\n      - id: targets\n"
QUOTED_MUTANTS = (
    ("a matrix read after a quoted }} in the checkout's with", CHECKOUT_WITH,
     "          persist-credentials: false\n          ref: ${{ format('}}', matrix.shard) }}\n      - id: targets\n"),
    ("a matrix read after a quoted }} in a working-directory before targets", "      - id: targets\n",
     "      - run: echo ready\n        working-directory: ${{ format('}}', matrix.shard) }}\n      - id: targets\n"),
    ("an escaped quote then a quoted }} before a matrix read", "      - id: targets\n",
     "      - run: echo ready\n        working-directory: ${{ format('it''s }}', matrix.shard) }}\n      - id: targets\n"),
    ("an unterminated expression reading the matrix", "      - id: targets\n",
     "      - run: echo ready\n        working-directory: \"${{ format('}}, matrix.shard\"\n      - id: targets\n"),
    ("strategy.job-index in the if of a step before targets", "      - id: targets\n",
     "      - if: strategy.job-index == 0\n        run: echo first\n      - id: targets\n"),
    ("strategy.job-total read in a run", "      - id: targets\n",
     "      - run: echo ${{ strategy.job-total }}\n      - id: targets\n"),
)
for name, old, new in QUOTED_MUTANTS:
    assert PROFILED_TEXT.count(old) >= 1, name
    path = TMP / ("p-quoted-%s.yml" % re.sub(r"\W+", "-", name))
    path.write_text(PROFILED_TEXT.replace(old, new, 1))
    bad = gate_problems(path, PROFILED_PINS, project=PROFILED)
    check(any(P_SHARD_IF in pr for pr in bad), "shard profiles, with %s, reports %r (%s)" % (name, P_SHARD_IF, "; ".join(bad) or "passed"))
bad = gate_problems(mutant("quoted-secret", HARNESS_RUN, HARNESS_RUN + "        env:\n          X: ${{ format('}}', secrets.SOME_PAT) }}\n"))
check(any(P_SECRET in pr for pr in bad), "a secret read after a quoted }} reports %r (%s)" % (P_SECRET, "; ".join(bad) or "passed"))
bad = gate_problems(mutant("quoted-sha", HARNESS_RUN, HARNESS_RUN + "        env:\n          X: ${{ format('}}', github.sha) }}\n"))
check(bad == [P_STEP_KEYS], "…while a quoted }} before a read of nothing sensitive trips only the step-key rule (%s)" % ("; ".join(bad) or "ok"))
path = TMP / "p-strategy-plain.yml"
path.write_text(PROFILED_TEXT.replace("      - id: targets\n", "      - if: steps.targets.outputs.filled != 'true'\n        run: echo unfilled\n      - id: targets\n", 1))
bad = gate_problems(path, PROFILED_PINS, project=PROFILED)
check(not any(P_SHARD_IF in pr for pr in bad), "…and a step reading only steps, never matrix or strategy, is no per-leg read (must remain allowed; %s)" % ("; ".join(bad) or "ok"))
# The unsharded make all job is no matrix: a strategy there is refused, matrix or not.
for name, extra in (("a strategy matrix", "    strategy:\n      matrix:\n        os: [a, b]\n"), ("a strategy without matrix", "    strategy:\n      fail-fast: false\n")):
    bad = gate_problems(mutant("unsharded-" + re.sub(r"\W+", "-", name), "    name: make all\n", "    name: make all\n" + extra))
    check(any(P_JOB_MATRIX in pr for pr in bad), "unsharded, %s on the make all job reports %r (%s)" % (name, P_JOB_MATRIX, "; ".join(bad) or "passed"))

print("packages_token: the one widening, in both shapes, and every way out of it")
PACKAGES_FIXTURE = ROOT / ".skeleton/render-fixtures/configs/packages.json"
PACKAGES_P_PERM = "permissions are not contents: read, or a job widens them"
PACKAGES_P_HOLDER = "the token is not held by exactly the action-pin verifier step"
PACKAGES_P_ALONE = "packages: read is granted with no packages_token step"
PACKAGES_P_SHAPE = "the packages token step is not a run step under the readiness condition, with exactly GITHUB_PACKAGES_TOKEN in env"
PACKAGES_P_ORDER = "the packages token step does not run before"
PACKAGES_P_OUTSIDE = "the packages token is held outside"
INSTALL = ('      - name: "Install dependencies"\n        if: "steps.targets.outputs.filled == \'true\'"\n        run: |\n'
           '          env "pnpm_config_//npm.pkg.github.com/:_authToken=$GITHUB_PACKAGES_TOKEN" pnpm install --frozen-lockfile\n')
TOKEN_LINES = "        env:\n          GITHUB_PACKAGES_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n"
GRANT = "    permissions:\n      contents: read\n      packages: read\n"
for shape, shards in (("unsharded", None), ("sharded", [{"name": "web", "targets": ["lint"]}, {"name": "api", "targets": ["coverage"]}])):
    cfg = json.loads(PACKAGES_FIXTURE.read_text())
    if shards:
        cfg["shards"] = shards
    path = TMP / ("packages-%s.json" % shape)
    path.write_text(json.dumps(cfg))
    res, rendered = render("packages-" + shape, path)
    pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
    check(res.returncode == 0 and not gate_problems(rendered, pins),
          "packages_token, %s: the production template renders and passes the structural check (%s)"
          % (shape, res.stderr.strip() or "; ".join(gate_problems(rendered, pins)) or "ok"))
    text = rendered.read_text()
    check(text.count(GRANT) == 1 and text.count(TOKEN_LINES) == 1,
          "packages_token, %s: one job reads packages and one step holds the token" % shape)
    flake_steps = steps(jobs_of(load(rendered)).get("flake-check"))
    flake_install = [st for st in flake_steps if st.get("name") == "Install dependencies"]
    check(len(flake_install) == 1 and "env" not in flake_install[0],
          "packages_token, %s: the flake check renders the install step without the token" % shape)
    ready = next((st.get("run", "") for st in flake_steps if st.get("id") == "targets"), "")
    check(FLAKE_PACKAGES_SKIP in ready and ready.index(FLAKE_PACKAGES_SKIP) < ready.index(FLAKE_READY_BRANCH),
          "packages_token, %s: the flake check's readiness skips, saying private packages need a token it never holds" % shape)
    final = "        run: make gate-shard\n" if shards else "        run: make all\n"
    leg = "gate-shard" if shards else "gate"
    def packages_mutant(name, old, new):
        assert old in text, name
        out = TMP / ("packages-%s-%s.yml" % (shape, name))
        out.write_text(text.replace(old, new, 1))
        return gate_problems(out, pins)
    for label, old, new, want in (
        ("packages: write", "      packages: read\n", "      packages: write\n", PACKAGES_P_PERM),
        ("the grant on harness too", "  harness:\n    name: make harness\n", "  harness:\n    name: make harness\n" + GRANT, PACKAGES_P_PERM),
        ("the token step without the grant", GRANT, "", PACKAGES_P_HOLDER),
        ("the grant without the token step", TOKEN_LINES, "", PACKAGES_P_ALONE),
        ("a second env key on the token step", TOKEN_LINES, TOKEN_LINES + "          EXTRA: x\n", PACKAGES_P_SHAPE),
        ("the token step without the readiness if", INSTALL, INSTALL.replace("        if: \"steps.targets.outputs.filled == 'true'\"\n", ""), PACKAGES_P_SHAPE),
        ("the token interpolated into run", "pnpm install --frozen-lockfile\n", "pnpm install --frozen-lockfile ${{ github.token }}\n", PACKAGES_P_SHAPE),
        ("a second holder", INSTALL + TOKEN_LINES, INSTALL + TOKEN_LINES + INSTALL + TOKEN_LINES, PACKAGES_P_HOLDER),
        ("the token step after the gate's last run", INSTALL + TOKEN_LINES, "", None),
    ):
        if want is None:
            moved = text.replace(INSTALL + TOKEN_LINES, "", 1)
            last_step = "      - if: steps.targets.outputs.filled == 'true'\n" + final
            if shards:
                last_step += "        env:\n          SKELETON_GATE_TARGETS: ${{ matrix.targets }}\n"
            assert last_step in moved, shape
            moved = moved.replace(last_step, last_step + INSTALL + TOKEN_LINES, 1)
            out = TMP / ("packages-%s-after.yml" % shape)
            out.write_text(moved)
            problems = gate_problems(out, pins)
            want = PACKAGES_P_ORDER
        else:
            problems = packages_mutant(label.replace(" ", "-").replace(":", ""), old, new)
        check(any(want in pr for pr in problems), "packages_token, %s: %s is refused (%s)" % (shape, label, "; ".join(problems) or "no problem"))
    out = TMP / ("packages-%s-elsewhere.yml" % shape)
    out.write_text(text.replace(INSTALL + TOKEN_LINES, INSTALL, 1).replace(
        "      - run: make harness\n", "      - run: make harness\n" + TOKEN_LINES.replace("        env:", "        env:", 1), 1))
    problems = gate_problems(out, pins)
    check(any(PACKAGES_P_OUTSIDE in pr or PACKAGES_P_ALONE in pr for pr in problems),
          "packages_token, %s: the token on a harness step, the grant still on %s, is refused (%s)" % (shape, leg, "; ".join(problems) or "no problem"))

print("gate switches: each renders exactly its shape, only when the project asked for it")
P_PR_TYPES = "the pull_request trigger is not exactly what gate.skip_draft_gate asks for"
P_CONCURRENCY_SHAPE = "the concurrency is not exactly the superseded pull request run group"

BOTH = {CANCEL_SUPERSEDED: True, SKIP_DRAFT: True}
SWITCH_SHAPES = (("both", BOTH), ("cancel alone", {CANCEL_SUPERSEDED: True}), ("draft alone", {SKIP_DRAFT: True}))
SWITCHED = {}
for shape, shards in (("unsharded", None), ("sharded", SHARDED["shards"])):
    for label, switches in SWITCH_SHAPES:
        cfg = json.loads(NODE_FIXTURE.read_text())
        cfg["gate"] = switches
        if shards:
            cfg["shards"] = shards
        tag = re.sub(r"\W+", "-", "%s-%s" % (shape, label))
        path = TMP / ("switch-%s.json" % tag)
        path.write_text(json.dumps(cfg))
        res, rendered = render("switch-" + tag, path)
        node_pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
        problems = gate_problems(rendered, node_pins, switches) if res.returncode == 0 else [res.stderr.strip()]
        check(not problems, "%s, %s: the production template renders and passes the structural check (%s)"
              % (shape, label, "; ".join(problems) or "ok"))
        unasked = gate_problems(rendered, node_pins) if res.returncode == 0 else []
        wants = ([P_CONCURRENCY] if switches.get(CANCEL_SUPERSEDED) else []) + ([P_PR_TYPES, P_LEG_IF] if switches.get(SKIP_DRAFT) else [])
        check(all(any(w in pr for pr in unasked) for w in wants),
              "%s, %s: the same file is refused for a project that did not ask for it (%s)" % (shape, label, "; ".join(unasked) or "passed"))
        wf = load(rendered)
        wjobs = jobs_of(wf)
        leg = "gate-shard" if shards else "gate"
        draft_if = DRAFT_SKIP_IF if switches.get(SKIP_DRAFT) else None
        flake_if = FLAKE_DRAFT_IF if draft_if else FLAKE_IF
        check(wjobs["action-pins"].get("if") == draft_if and wjobs["flake-check"].get("if") == flake_if
              and wjobs["harness"].get("if") == draft_if == wjobs[leg].get("if")
              and (not shards or wjobs["gate"].get("if") == "${{ always() }}"),
              "%s, %s: the harness, make all and action pins jobs carry the draft if (%s), the flake check its draft form, the aggregator its always()"
              % (shape, label, "the draft if" if draft_if else "none"))
        SWITCHED[(shape, label)] = (rendered.read_text(), node_pins, switches)

def switched_mutant(shape, label, name, old, new):
    text, node_pins, switches = SWITCHED[(shape, label)]
    assert old in text, (shape, label, name)
    out = TMP / ("sw-%s.yml" % re.sub(r"\W+", "-", "%s-%s-%s" % (shape, label, name)))
    out.write_text(text.replace(old, new, 1))
    return gate_problems(out, node_pins, switches)

GROUP = SPLIT_CONCURRENCY["group"]
PLAIN_GROUP = SUPERSEDED_CONCURRENCY["group"]
CANCEL = SUPERSEDED_CONCURRENCY["cancel-in-progress"]
LEG_IF_LINE = "    if: " + DRAFT_SKIP_IF + "\n"
TYPES_LINE = "    types: [opened, synchronize, reopened, ready_for_review]\n"
HARNESS_IF = "    name: make harness\n" + LEG_IF_LINE
# The make all job's own `if`, anchored on the line above it: the harness job's, the same line, comes first.
LEG_HEAD = {"unsharded": "    name: make all\n", "sharded": '    name: "gate-shard (${{ matrix.shard }})"\n'}
SWITCH_MUTANTS = (
    ("both", "a group without the run-id fallback", "  group: " + GROUP,
     "  group: ${{ format('gate-pr-{0}', github.event.pull_request.number) }}", P_CONCURRENCY_SHAPE),
    ("both", "a pull request group not prefixed with the workflow", "format('gate-pr-{0}{1}'", "format('pr-{0}{1}'", P_CONCURRENCY_SHAPE),
    ("both", "the unsplit group with both switches on", "  group: " + GROUP, "  group: " + PLAIN_GROUP, P_CONCURRENCY_SHAPE),
    ("both", "a different suffix", "'-draft'", "'-wip'", P_CONCURRENCY_SHAPE),
    ("both", "the draft and ready suffixes swapped", "draft && '-draft' || github.event.action == 'ready_for_review' && '-ready'",
     "draft && '-ready' || github.event.action == 'ready_for_review' && '-draft'", P_CONCURRENCY_SHAPE),
    ("both", "the ready_for_review run left in the plain group", "github.event.action == 'ready_for_review' && '-ready' || ''", "''", P_CONCURRENCY_SHAPE),
    ("both", "a ready-payload push in the ready_for_review group", "github.event.action == 'ready_for_review' && '-ready'",
     "github.event.pull_request.draft != true && '-ready'", P_CONCURRENCY_SHAPE),
    ("cancel alone", "the split group with only cancel on", "  group: " + PLAIN_GROUP, "  group: " + GROUP, P_CONCURRENCY_SHAPE),
    ("both", "a fallback shared by every push","format('run-{0}', github.run_id)", "'main'", P_CONCURRENCY_SHAPE),
    ("both", "a fallback on the ref", "format('run-{0}', github.run_id)", "github.ref", P_CONCURRENCY_SHAPE),
    ("both", "one fixed group", "  group: " + GROUP, "  group: gate", P_CONCURRENCY_SHAPE),
    ("both", "cancel-in-progress unconditional", "  cancel-in-progress: " + CANCEL, "  cancel-in-progress: true", P_CONCURRENCY_SHAPE),
    ("both", "cancel-in-progress true on push", "  cancel-in-progress: " + CANCEL, "  cancel-in-progress: ${{ github.event_name != 'workflow_dispatch' }}", P_CONCURRENCY_SHAPE),
    ("both", "the concurrency dropped though asked for", "concurrency:\n  group: " + GROUP + "\n  cancel-in-progress: " + CANCEL + "\n", "", P_CONCURRENCY_SHAPE),
    ("both", "a job-level concurrency beside it", "  harness:\n    name: make harness\n",
     "  harness:\n    name: make harness\n    concurrency: harness\n", P_CONCURRENCY),
    ("cancel alone", "the group moved onto the gate job", "concurrency:\n  group: " + PLAIN_GROUP + "\n  cancel-in-progress: " + CANCEL + "\n", "", P_CONCURRENCY_SHAPE),
    ("both", "ready_for_review dropped", TYPES_LINE, "    types: [opened, synchronize, reopened]\n", P_PR_TYPES),
    ("both", "an extra pull request type", TYPES_LINE, "    types: [opened, synchronize, reopened, ready_for_review, edited]\n", P_PR_TYPES),
    ("both", "the types dropped though asked for", TYPES_LINE, "", P_PR_TYPES),
    ("cancel alone", "types nobody asked for", "  pull_request:\n", "  pull_request:\n" + TYPES_LINE, P_PR_TYPES),
    ("both", "the draft if dropped from the harness job, make all still skipping", HARNESS_IF, "    name: make harness\n", P_HARNESS_IF),
    ("draft alone", "the draft if dropped from the harness job, make all still skipping", HARNESS_IF, "    name: make harness\n", P_HARNESS_IF),
    ("both", "another if on the harness job", HARNESS_IF, "    name: make harness\n    if: github.event.pull_request.draft != true\n", P_HARNESS_IF),
    ("both", "the harness job under if: always()", HARNESS_IF, "    name: make harness\n    if: always()\n", P_HARNESS_IF),
    ("both", "the harness job under if: false", HARNESS_IF, "    name: make harness\n    if: false\n", P_HARNESS_IF),
    ("both", "continue-on-error beside the harness job's draft if", HARNESS_IF, HARNESS_IF + "    continue-on-error: true\n", P_HARNESS_JOB),
    ("both", "needs beside the harness job's draft if", HARNESS_IF, HARNESS_IF + "    needs: action-pins\n", P_HARNESS_JOB),
    ("cancel alone", "the draft if on the harness job nobody asked for", "    name: make harness\n", HARNESS_IF, P_HARNESS_JOB),
    ("both", "the draft if dropped from the action pins job", "    name: action pins\n" + LEG_IF_LINE, "    name: action pins\n", P_PINS_IF),
    ("draft alone", "the draft if dropped from the action pins job", "    name: action pins\n" + LEG_IF_LINE, "    name: action pins\n", P_PINS_IF),
    ("cancel alone", "the draft if on the action pins job nobody asked for", "    name: action pins\n", "    name: action pins\n" + LEG_IF_LINE, P_PINS_IF),
    ("both", "the draft term dropped from the flake check", "    if: " + FLAKE_DRAFT_IF + "\n", "    if: " + FLAKE_IF + "\n", P_FLAKE_JOB),
    ("draft alone", "the draft term dropped from the flake check", "    if: " + FLAKE_DRAFT_IF + "\n", "    if: " + FLAKE_IF + "\n", P_FLAKE_JOB),
    ("both", "the flake check on a draft the same as a ready run", "    if: " + FLAKE_DRAFT_IF + "\n", LEG_IF_LINE, P_FLAKE_JOB),
    ("cancel alone", "the flake check's draft term nobody asked for", "    if: " + FLAKE_IF + "\n", "    if: " + FLAKE_DRAFT_IF + "\n", P_FLAKE_JOB),
    ("both", "the draft if dropped from the make all job, the harness still skipping", LEG_IF_LINE, "", P_LEG_IF),
    ("draft alone", "the draft if dropped from the make all job, the harness still skipping", LEG_IF_LINE, "", P_LEG_IF),
    ("both", "the draft if without its push guard", LEG_IF_LINE, "    if: github.event.pull_request.draft != true\n", P_LEG_IF),
    ("both", "the make all job under if: always()", LEG_IF_LINE, "    if: always()\n", P_LEG_IF),
    ("cancel alone", "a draft if nobody asked for", "    name: make all\n", "    name: make all\n" + LEG_IF_LINE, P_LEG_IF),
)
for shape in ("unsharded", "sharded"):
    for label, name, old, new, want in SWITCH_MUTANTS:
        if name == "a draft if nobody asked for" and shape == "sharded":
            old, new = '    name: "gate-shard (${{ matrix.shard }})"\n', '    name: "gate-shard (${{ matrix.shard }})"\n' + LEG_IF_LINE
        elif old.startswith(LEG_IF_LINE):
            old, new = LEG_HEAD[shape] + old, LEG_HEAD[shape] + new
        problems = switched_mutant(shape, label, name, old, new)
        check(any(want in pr for pr in problems), "%s, %s with %s reports %r (%s)" % (shape, label, name, want, "; ".join(problems) or "passed"))
for shape in ("unsharded", "sharded"):
    for label in ("both", "draft alone"):
        problems = switched_mutant(shape, label, "the harness job's draft if as rendered", HARNESS_IF, HARNESS_IF)
        check(not problems, "%s, %s: the harness job under exactly the make all job's draft if passes (must remain allowed; %s)"
              % (shape, label, "; ".join(problems) or "ok"))
# The same allowed input by hand, off the switch-off file, so the guard is judged apart from the renderer.
by_hand = GATE_TEXT.replace("  pull_request:\n", "  pull_request:\n" + TYPES_LINE, 1).replace(
    "    name: make all\n", "    name: make all\n" + LEG_IF_LINE, 1).replace("    name: make harness\n", HARNESS_IF, 1).replace(
    "    name: action pins\n", "    name: action pins\n" + LEG_IF_LINE, 1).replace(
    "    if: " + FLAKE_IF + "\n", "    if: " + FLAKE_DRAFT_IF + "\n", 1)
problems = gate_problems(mutant("by-hand-harness-draft-if", GATE_TEXT, by_hand), switches={SKIP_DRAFT: True})
check(not problems, "unsharded, draft alone, by hand: the draft if on the harness, make all and action pins jobs, and its flake form, pass (must remain allowed; %s)"
      % ("; ".join(problems) or "ok"))

DRAFT_ENV_LINE = "          DRAFT_PULL_REQUEST: " + DRAFT_AGGREGATE_ENV["DRAFT_PULL_REQUEST"] + "\n"
SKIP_BRANCH = 'if [ "$SHARDS_RESULT" = skipped ] && [ "$DRAFT_PULL_REQUEST" = true ]; then'
AGG_MUTANTS = (
    ("the draft flag always true", DRAFT_ENV_LINE, "          DRAFT_PULL_REQUEST: ${{ true }}\n"),
    ("the draft flag read off the pull request alone", DRAFT_ENV_LINE,
     "          DRAFT_PULL_REQUEST: ${{ github.event.pull_request.draft }}\n"),
    ("the draft flag dropped", DRAFT_ENV_LINE, ""),
    ("a skip passing on either condition", SKIP_BRANCH, 'if [ "$SHARDS_RESULT" = skipped ] || [ "$DRAFT_PULL_REQUEST" = true ]; then'),
    ("any result passing on a draft", SKIP_BRANCH, 'if [ "$DRAFT_PULL_REQUEST" = true ]; then'),
    ("a skip passing without the draft flag", SKIP_BRANCH, 'if [ "$SHARDS_RESULT" = skipped ]; then'),
    ("the draft flag interpolated into run", '[ "$DRAFT_PULL_REQUEST" = true ]', '[ "${{ github.event.pull_request.draft }}" = true ]'),
    ("the failing branch accepting any result", 'if [ "$SHARDS_RESULT" != success ]; then', 'if [ "$SHARDS_RESULT" = failure ]; then'),
)
for name, old, new in AGG_MUTANTS:
    for label in ("both", "draft alone"):
        problems = switched_mutant("sharded", label, name, old, new)
        check(any(P_AGG_FAIL in pr for pr in problems), "sharded, %s: the aggregator with %s reports %r (%s)" % (label, name, P_AGG_FAIL, "; ".join(problems) or "passed"))
text = SWITCHED[("sharded", "both")][0]
plain_text = SWITCHED[("sharded", "cancel alone")][0]
draft_step = steps(jobs_of(yaml.safe_load(text))["gate"])[0]
plain_step = steps(jobs_of(yaml.safe_load(plain_text))["gate"])[0]
FAIL_BRANCH = '          if [ "$SHARDS_RESULT" != success ]; then\n'
problems = switched_mutant("sharded", "cancel alone", "a draft skip nobody asked for", FAIL_BRANCH,
                           "          " + SKIP_BRANCH + "\n            exit 0\n          fi\n" + FAIL_BRANCH)
check(any(P_AGG_FAIL in pr for pr in problems), "sharded, cancel alone: a draft skip in the aggregator nobody asked for is refused (%s)" % ("; ".join(problems) or "passed"))

def aggregate_exit(step, result, draft):
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "SHARDS_RESULT": result}
    if draft is not None:
        env["DRAFT_PULL_REQUEST"] = draft
    return subprocess.run(["bash", "-c", step["run"]], env=env, capture_output=True).returncode
for result, draft, passes, why in (("skipped", "true", True, "legs skipped on a draft pull request pass"),
                                   ("success", "false", True, "legs that succeeded pass"),
                                   ("skipped", "false", False, "legs skipped on a pull request that is no draft fail"),
                                   ("failure", "true", False, "a failed leg on a draft fails"),
                                   ("failure", "false", False, "a failed leg fails"),
                                   ("cancelled", "true", False, "a cancelled leg on a draft fails")):
    got = aggregate_exit(draft_step, result, draft)
    check((got == 0) == passes, "the production aggregator under skip_draft_gate: %s (exit %d)" % (why, got))
check(aggregate_exit(plain_step, "skipped", "true") != 0 and aggregate_exit(plain_step, "success", None) == 0,
      "the production aggregator without skip_draft_gate fails on skipped legs, draft or not")

print("proof switches: each shape accepted only under its switch, each mutant of a real render refused")
APP = {"app_id": 5161763, "check": "maestro/gate"}
PROOF_SHAPES = (
    ("tested", {SKIP_TESTED_TREE: True}),
    ("app", {SKIP_WHEN_CHECKED_BY: APP, HARNESS_INPUTS: ("infra/**",)}),
    ("attest", {SKIP_DRAFT: True, SKIP_WHEN_ATTESTED: True}),
    ("tested-attest", {SKIP_DRAFT: True, SKIP_TESTED_TREE: True, SKIP_WHEN_ATTESTED: True}),
    ("route", {ROUTE_HARNESS: True}),
    ("route-tested", {SKIP_TESTED_TREE: True, ROUTE_HARNESS: True, HARNESS_INPUTS: ("infra/**",)}),
    ("route-tested-noop", {SKIP_TESTED_TREE: True, ROUTE_HARNESS: True, SKIP_MAKE_ALL_JOB: True, HARNESS_INPUTS: ("infra/**",)}),
    ("all", {CANCEL_SUPERSEDED: True, SKIP_DRAFT: True, SKIP_TESTED_TREE: True, SKIP_WHEN_CHECKED_BY: APP, SKIP_WHEN_ATTESTED: True,
             ROUTE_HARNESS: True, HARNESS_INPUTS: ("infra/**",), SKIP_PATHS: ("docs/**",)}),
    ("noop", {SKIP_MAKE_ALL_JOB: True, SKIP_FLAKE_CHECK_JOB: True}),
    ("tested-noop", {SKIP_TESTED_TREE: True, SKIP_MAKE_ALL_JOB: True}),
    ("proof-noop", {SKIP_TESTED_TREE: True, SKIP_MAKE_ALL_JOB: True, SKIP_WHEN_CHECKED_BY: APP}),
)
# What each key asks for, dropped one at a time: the same file must then be refused.
PROOF_KEYS = (SKIP_TESTED_TREE, SKIP_WHEN_CHECKED_BY, SKIP_WHEN_ATTESTED, ROUTE_HARNESS, SKIP_MAKE_ALL_JOB, SKIP_FLAKE_CHECK_JOB)
PROOF_TEXT = {}
for shape, shards in (("unsharded", None), ("sharded", SHARDED["shards"])):
    for label, switches in PROOF_SHAPES:
        if shards and label in ("noop", "tested-noop", "proof-noop", "route-tested-noop"):
            continue  # skip_make_all_job is refused beside shards
        cfg = json.loads(NODE_FIXTURE.read_text())
        cfg["gate"] = {k: (list(v) if isinstance(v, tuple) else v) for k, v in switches.items()}
        if shards:
            cfg["shards"] = shards
        tag = re.sub(r"\W+", "-", "proof-%s-%s" % (shape, label))
        path = TMP / (tag + ".json")
        path.write_text(json.dumps(cfg))
        res, rendered = render(tag, path)
        pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
        problems = gate_problems(rendered, pins, switches) if res.returncode == 0 else [res.stderr.strip()]
        check(not problems, "%s, %s: the production template renders and passes the structural check (%s)" % (shape, label, "; ".join(problems) or "ok"))
        if res.returncode != 0:
            continue
        for key in PROOF_KEYS:
            if key in switches:
                dropped = {k: v for k, v in switches.items() if k != key}
                refused = gate_problems(rendered, pins, dropped)
                check(bool(refused), "%s, %s: the same file is refused for a project without %s (%s)" % (shape, label, key, "; ".join(refused)[:120] or "passed"))
        for key in PROOF_KEYS:
            if key not in switches:
                asked = gate_problems(rendered, pins, dict(switches, **{key: True if key != SKIP_WHEN_CHECKED_BY else APP}))
                check(bool(asked), "%s, %s: the same file is refused for a project asking for %s too (%s)" % (shape, label, key, "; ".join(asked)[:120] or "passed"))
        PROOF_TEXT[(shape, label)] = (rendered.read_text(), pins, switches)

def proof_mutant(shape, label, name, old, new, count=1):
    text, pins, switches = PROOF_TEXT[(shape, label)]
    assert old in text, (shape, label, name)
    out = TMP / ("pf-%s.yml" % re.sub(r"\W+", "-", "%s-%s-%s" % (shape, label, name)))
    out.write_text(text.replace(old, new, count))
    return gate_problems(out, pins, switches)

HARNESS_COND = "needs.decide.outputs.skip_harness != 'true'"
LEG_COND = "needs.decide.outputs.skip_make_all != 'true'"
PINS_COND = "needs.decide.outputs.skip_pins != 'true'"
ALWAYS = "${{ always() && "
HARNESS_HEAD = "    name: make harness\n    needs: decide\n"
RECORDER_HEAD = "    name: tested tree\n"
UPLOAD_LINE = "uses: actions/upload-artifact@" + UPLOAD_SHA + " # " + UPLOAD_TAG + "\n"
OTHER_SHA = "0" * 40
ROUTE_FALLBACK = "|| scope=full\n"
PERMS_HEAD = "    permissions:\n      contents: read\n"
PROOF_MUTANTS = (
    # decision 1 of the addendum: always(), never !cancelled(), never a bare condition
    ("all", "a heavy job (harness) without always()", "if: " + ALWAYS + "(github.event_name != 'pull_request' || github.event.pull_request.draft != true) && " + HARNESS_COND,
     "if: ${{ (github.event_name != 'pull_request' || github.event.pull_request.draft != true) && " + HARNESS_COND, P_HARNESS_IF),
    ("tested", "the harness job under !cancelled()", ALWAYS + HARNESS_COND, "${{ !cancelled() && " + HARNESS_COND, P_HARNESS_IF),
    ("tested", "the make all job under !cancelled()", ALWAYS + LEG_COND, "${{ !cancelled() && " + LEG_COND, P_LEG_IF),
    ("tested", "the action pins job under !cancelled()", ALWAYS + PINS_COND, "${{ !cancelled() && " + PINS_COND, P_PINS_IF),
    ("tested", "the make all job without always()", ALWAYS + LEG_COND, "${{ " + LEG_COND, P_LEG_IF),
    ("tested", "the action pins job without always()", ALWAYS + PINS_COND, "${{ " + PINS_COND, P_PINS_IF),
    ("tested", "the harness skip read as == 'false' (a skip needs positive proof)", HARNESS_COND, "needs.decide.outputs.skip_harness == 'false'", P_HARNESS_IF),
    ("tested", "the harness skip read as != 'false'", HARNESS_COND, "needs.decide.outputs.skip_harness != 'false'", P_HARNESS_IF),
    ("tested", "the harness run read as == 'true'", HARNESS_COND, "needs.decide.outputs.skip_harness == 'true'", P_HARNESS_IF),
    ("tested", "the make all skip read as != 'false'", LEG_COND, "needs.decide.outputs.skip_make_all != 'false'", P_LEG_IF),
    ("tested", "the pins skip read as == 'false'", PINS_COND, "needs.decide.outputs.skip_pins == 'false'", P_PINS_IF),
    ("tested", "the harness skipping on the make all output", HARNESS_COND, LEG_COND, P_HARNESS_IF),
    ("tested", "the harness job without needs", HARNESS_HEAD, "    name: make harness\n", P_HARNESS_IF),
    ("app", "the make all job without needs: decide", "    name: make all\n    needs: decide\n", "    name: make all\n", P_LEG_IF),
    # the gate decision's own shape
    ("all", "a write permission on decide", PERMS_HEAD, "    permissions:\n      contents: write\n", P_DECIDE),
    ("tested", "a permission the switches do not need (checks)", PERMS_HEAD, PERMS_HEAD + "      checks: read\n", P_DECIDE),
    ("tested", "packages: write on decide", PERMS_HEAD, PERMS_HEAD + "      packages: write\n", P_DECIDE),
    ("all", "statuses: write on decide", "      statuses: read\n", "      statuses: write\n", P_DECIDE),
    ("app", "a permission the app source does not need (statuses)", PERMS_HEAD, PERMS_HEAD + "      statuses: read\n", P_DECIDE),
    ("all", "a decide checkout of the default branch, not the event's base commit", "ref: ${{ github.event.pull_request.base.sha }}\n",
     "ref: ${{ github.event.repository.default_branch }}\n", P_DECIDE),
    ("all", "a decide checkout of the pull request's own head", "ref: ${{ github.event.pull_request.base.sha }}\n",
     "ref: ${{ github.event.pull_request.head.sha }}\n", P_DECIDE),
    ("all", "a fifth file in the sparse checkout", "            .skeleton/project.json\n          sparse-checkout-cone-mode: false\n",
     "            .skeleton/project.json\n            Makefile\n          sparse-checkout-cone-mode: false\n", P_DECIDE),
    ("all", "the sparse checkout dropped", "          sparse-checkout-cone-mode: false\n", "", P_DECIDE),
    ("all", "the push half at depth 1", "          fetch-depth: 2\n          persist-credentials: false\n      - id: tested\n",
     "          fetch-depth: 1\n          persist-credentials: false\n      - id: tested\n", P_DECIDE),
    ("all", "the push half persisting credentials", "          fetch-depth: 2\n          persist-credentials: false\n      - id: tested\n",
     "          fetch-depth: 2\n      - id: tested\n", P_DECIDE),
    ("all", "decide running another script after the verdict", "        run: bash .github/scripts/gate-verdict\n",
     "        run: bash .github/scripts/gate-verdict && bash .github/scripts/harness-inputs\n", P_DECIDE),
    ("all", "decide running the pull request's own script", "        run: bash .github/scripts/gate-verdict\n", "        run: bash ./gate-verdict\n", P_DECIDE),
    ("all", "decide interpolating an expression into run", "        run: bash .github/scripts/tested-tree\n",
     "        run: bash .github/scripts/tested-tree ${{ github.event.pull_request.title }}\n", P_DECIDE),
    ("all", "a verdict without VERDICT_BASE_SHA", "          VERDICT_BASE_SHA: ${{ github.event.pull_request.base.sha }}\n", "", P_DECIDE),
    ("all", "a verdict reading its base from the moving default branch", "          VERDICT_BASE_SHA: ${{ github.event.pull_request.base.sha }}\n",
     "          VERDICT_BASE_SHA: ${{ github.event.repository.default_branch }}\n", P_DECIDE),
    ("all", "a verdict that cannot fail soft", "        continue-on-error: true\n        timeout-minutes: 2\n        run: bash .github/scripts/gate-verdict\n",
     "        timeout-minutes: 2\n        run: bash .github/scripts/gate-verdict\n", P_DECIDE),
    ("all", "a verdict output read as the skip of pins", "      skip_pins: ${{ steps.tested.outputs.skip }}\n",
     "      skip_pins: ${{ steps.verdict.outputs.gated || steps.tested.outputs.skip }}\n", P_DECIDE),
    ("all", "a harness skip that ignores the tested tree", "skip_harness: ${{ steps.verdict.outputs.gated || steps.tested.outputs.skip }}",
     "skip_harness: ${{ steps.verdict.outputs.gated }}", P_DECIDE),
    ("tested", "a decide job on a pull request too", "    name: gate decision\n    if: github.event_name != 'pull_request'\n", "    name: gate decision\n", P_DECIDE),
    ("tested", "the shared token read from a secret", "          GH_TOKEN: ${{ github.token }}\n", "          GH_TOKEN: ${{ secrets.SOME_PAT }}\n", P_DECIDE),
    # the recorder
    ("tested", "the recorder without continue-on-error", "    timeout-minutes: 5\n    continue-on-error: true\n", "    timeout-minutes: 5\n", P_RECORDER),
    ("tested", "the recorder recording on any harness output", "needs.harness.outputs.full == 'true'", "needs.harness.outputs.full != 'false'", P_RECORDER),
    ("tested", "the recorder without the full condition", " && needs.harness.outputs.full == 'true'", "", P_RECORDER),
    ("tested", "the recorder without always()", "if: ${{ always() && github.event_name == 'pull_request'", "if: ${{ github.event_name == 'pull_request'", P_RECORDER),
    ("tested", "the recorder recording on a push", "&& github.event_name == 'pull_request' && needs.harness.result", "&& needs.harness.result", P_RECORDER),
    ("tested", "the recorder not waiting for action pins", " && needs.action-pins.result == 'success'", "", P_RECORDER),
    # the recorder with a proof switch: a pull request whose harness a proof skipped records too, on positive proof only
    ("all", "the recorder recording on a gated that is not exactly true", "needs.decide.outputs.gated == 'true'", "needs.decide.outputs.gated != 'false'", P_RECORDER),
    ("proof-noop", "the recorder recording on a gated that is not exactly true (make all off)", "needs.decide.outputs.gated == 'true'", "needs.decide.outputs.gated != 'false'", P_RECORDER),
    ("all", "the recorder recording whatever the decision ended as", "needs.decide.result == 'success' && ", "", P_RECORDER),
    ("all", "the recorder recording a gated pull request whose harness ran", " && needs.harness.result == 'skipped'", "", P_RECORDER),
    ("all", "the recorder not needing the decision", "needs: [harness, gate, action-pins, decide]", "needs: [harness, gate, action-pins]", P_RECORDER),
    ("all", "the recorder not waiting for action pins on a gated pull request", " && needs.action-pins.result == 'success'", "", P_RECORDER),
    ("all", "the recorder reading its source off the pull request", "|| needs.decide.outputs.source == 'app' && 'app' || 'route' }}", "|| github.head_ref }}", P_RECORDER),
    ("all", "the recorder reading its tree off the pull request", "PROOF_TREE: ${{ needs.decide.outputs.tree }}", "PROOF_TREE: ${{ github.event.pull_request.head.sha }}", P_RECORDER),
    ("all", "the recorder naming any source", "app) TREE=", "app | *) TREE=", P_RECORDER),
    ("all", "the recorder's closed set widened back to attest", "app) TREE=", "app | attest) TREE=", P_RECORDER),
    ("all", "the recorder recording without checking the source is app", " && needs.decide.outputs.source == 'app'", "", P_RECORDER),
    ("all", "the recorder recording an attest source", "needs.decide.outputs.source == 'app'", "needs.decide.outputs.source != 'none'", P_RECORDER),
    ("tested-attest", "an attestation-only recorder recording on its source (attest)", "needs.decide.outputs.source == 'app'", "needs.decide.outputs.source == 'attest'", P_RECORDER),
    ("all", "the recorder dropping the source from the name", "SUFFIX=-$SOURCE", "SUFFIX=", P_RECORDER),
    ("all", "the recorder recording a proof as a harness run in full", "ci) TREE=$CI_TREE; SUFFIX= ;;", "ci) TREE=$CI_TREE; SUFFIX= ;;\n          app) TREE=$CI_TREE; SUFFIX= ;;", P_RECORDER),
    ("all", "the decision not handing the recorder its verdict", "      gated: ${{ steps.verdict.outputs.gated }}\n", "", P_DECIDE),
    ("all", "the decision reading the tree off the pull request", "      tree: ${{ steps.verdict.outputs.tree }}\n", "      tree: ${{ github.event.pull_request.head.sha }}\n", P_DECIDE),
    ("proof-noop", "the recorder recording a make all that never ran as a1 (proof)", "RAN: '0'", "RAN: '1'", P_RECORDER),
    ("tested", "the recorder not waiting for make all", "needs: [harness, gate, action-pins]", "needs: [harness, action-pins]", P_RECORDER),
    ("tested", "the recorder recording whatever make all ended as", " && needs.gate.result == 'success' }}", " }}", P_RECORDER),
    # skip_tested_tree with skip_make_all_job: the off make all job never runs, so the recorder waits for no result of it
    ("tested-noop", "the recorder still requiring the off make all job's result", "needs.action-pins.result == 'success' }}", "needs.action-pins.result == 'success' && needs.gate.result == 'success' }}", P_RECORDER),
    ("tested-noop", "the recorder needing the off make all job", "needs: [harness, action-pins]", "needs: [harness, gate, action-pins]", P_RECORDER),
    ("tested-noop", "the recorder reading the off make all job's ran", "RAN: '0'", "RAN: ${{ needs.gate.result == 'success' && needs.gate.outputs.ran == 'true' && '1' || '0' }}", P_RECORDER),
    ("tested-noop", "the recorder recording a make all that never ran as a1", "RAN: '0'", "RAN: '1'", P_RECORDER),
    # gate.route_harness: a cut harness (scope exactly none or docs) records `-route`, with make all green, and only then
    ("route-tested", "the recorder without the scope term (route_harness on)", " || ((" + ROUTE_CUT + ") && needs.gate.outputs.ran == 'true')", "", P_RECORDER),
    ("route-tested", "the route record not needing make all to have really run", " && needs.gate.outputs.ran == 'true'", "", P_RECORDER),
    ("all", "the route record not needing make all to have really run (proof)", " && needs.gate.result == 'success' && needs.gate.outputs.ran == 'true'", " && needs.gate.result == 'success'", P_RECORDER),
    ("route-tested", "the recorder recording any scope but full", ROUTE_CUT, "needs.harness.outputs.scope != 'full'", P_RECORDER),
    ("route-tested", "the recorder recording any non-empty scope", ROUTE_CUT, "needs.harness.outputs.scope != ''", P_RECORDER),
    ("route-tested", "the recorder recording a docs scope only", " || needs.harness.outputs.scope == 'docs'", "", P_RECORDER),
    ("route-tested", "the route recorder ignoring make all's result", " && needs.gate.result == 'success' }}", " }}", P_RECORDER),
    ("route-tested", "the recorder not waiting for action pins", " && needs.action-pins.result == 'success'", "", P_RECORDER),
    ("route-tested", "the recorder without the route source", "'ci' || 'route'", "'ci' || needs.harness.outputs.scope", P_RECORDER),
    ("route-tested", "the route record without its make all guard", " " + ROUTE_GUARD, "", P_RECORDER),
    ("route-tested", "the harness job not handing the recorder its scope", "      scope: ${{ steps.route.outputs.scope }}\n", "", P_HARNESS_STEPS),
    ("route-tested", "the harness job handing the recorder another step's scope", "steps.route.outputs.scope }}\n    runs-on", "steps.full.outputs.scope }}\n    runs-on", P_HARNESS_STEPS),
    ("tested", "a recorder carrying the scope term without route_harness", " && needs.harness.outputs.full == 'true'",
     " && (needs.harness.outputs.full == 'true' || ((" + ROUTE_CUT + ") && needs.gate.outputs.ran == 'true'))", P_RECORDER),
    ("tested", "a harness job carrying the scope output without route_harness", "      full: ${{ steps.full.outputs.full }}\n",
     "      full: ${{ steps.full.outputs.full }}\n      scope: ${{ steps.route.outputs.scope }}\n", P_HARNESS_STEPS),
    ("route-tested-noop", "an unused scope output with the make all job off", "      full: ${{ steps.full.outputs.full }}\n",
     "      full: ${{ steps.full.outputs.full }}\n      scope: ${{ steps.route.outputs.scope }}\n", P_HARNESS_STEPS),
    ("route-tested-noop", "a route record with the make all job off", " && needs.action-pins.result == 'success' }}",
     " && needs.action-pins.result == 'success' && (" + ROUTE_CUT + ") }}", P_RECORDER),
    ("all", "the route record beside a decision that did not say gated=false", "needs.decide.outputs.gated == 'false'", "needs.decide.outputs.gated != 'true'", P_RECORDER),
    ("all", "the route record without the decision's result", "needs.decide.result == 'success' && needs.decide.outputs.gated == 'false'", "needs.decide.outputs.gated == 'false'", P_RECORDER),
    ("all", "the route record without make all", "&& needs.decide.outputs.gated == 'false' && needs.gate.result == 'success'", "&& needs.decide.outputs.gated == 'false'", P_RECORDER),
    ("tested", "the upload pinned to another SHA", UPLOAD_SHA, OTHER_SHA, P_RECORDER),
    ("tested", "the upload pinned by tag alone", "uses: actions/upload-artifact@" + UPLOAD_SHA + " # " + UPLOAD_TAG + "\n", "uses: actions/upload-artifact@v7\n", P_RECORDER),
    ("tested", "the upload's tag comment changed", UPLOAD_LINE, UPLOAD_LINE.replace(UPLOAD_TAG, "v7.0.2"), P_UPLOAD_PIN),
    ("tested", "a record kept for 90 days", "retention-days: 7", "retention-days: 90", P_RECORDER),
    ("tested", "a record written without overwrite", "          overwrite: true\n", "", P_RECORDER),
    ("tested", "the record's tree read off the pull request", "TREE: ${{ needs.harness.outputs.tree }}", "TREE: ${{ github.event.pull_request.head.sha }}", P_RECORDER),
    ("tested", "the recorder holding a write permission", RECORDER_HEAD, RECORDER_HEAD + "    permissions:\n      contents: write\n", P_RECORDER),
    ("tested", "the recorder checking out the pull request", "    steps:\n      - id: name\n",
     "    steps:\n      - uses: actions/checkout@" + SHA + " # v7.0.1\n      - id: name\n", P_RECORDER),
    # the harness's steps
    ("tested", "a tree step reading the pull request head", "t=$(git rev-parse 'HEAD^{tree}' 2>/dev/null) || t=", "t=${{ github.event.pull_request.head.sha }}", P_HARNESS_STEPS),
    ("tested", "the full step before make harness", "      - run: make harness\n", "      - id: full\n        run: echo \"full=true\" >> \"$GITHUB_OUTPUT\"\n      - run: make harness\n", P_HARNESS_STEPS),
    ("tested", "continue-on-error on the make harness step", "      - run: make harness\n", "      - run: make harness\n        continue-on-error: true\n", P_HARNESS),
    ("tested", "a make harness step under an if without route_harness", "      - run: make harness\n",
     "      - run: make harness\n        if: steps.route.outputs.scope != 'none'\n", P_HARNESS),
    ("tested", "make harness under if: false", "      - run: make harness\n", "      - run: make harness\n        if: false\n", P_HARNESS),
    ("route", "make harness without the route's condition", "      - run: make harness\n        if: steps.route.outputs.scope != 'docs' && steps.route.outputs.scope != 'none'\n",
     "      - run: make harness\n", P_HARNESS),
    ("route", "make harness skipped on a doc scope only", "steps.route.outputs.scope != 'docs' && steps.route.outputs.scope != 'none'",
     "steps.route.outputs.scope != 'docs'", P_HARNESS),
    ("route", "make harness run when the scope is full only", "steps.route.outputs.scope != 'docs' && steps.route.outputs.scope != 'none'",
     "steps.route.outputs.scope == 'full'", P_HARNESS),
    ("route", "the route script's fallback edited", ROUTE_FALLBACK, "|| scope=none\n", P_HARNESS_STEPS),
    ("route", "the route script reading the change itself", 'git show "HEAD^1:$f"', 'git show "HEAD:$f"', P_HARNESS_STEPS),
    ("route", "the route script's default scope edited", "          scope=full\n          dir=", "          scope=none\n          dir=", P_HARNESS_STEPS),
    ("route", "an unknown scope accepted", "case $scope in full | docs | none) ;; *) scope=full ;; esac", "case $scope in full | docs | none) ;; *) ;; esac", P_HARNESS_STEPS),
    ("route", "the route's base read from the head", "SKELETON_BASE_REF: ${{ github.base_ref }}", "SKELETON_BASE_REF: ${{ github.head_ref }}", P_HARNESS_STEPS),
    ("route", "the checkout at depth 1", "          fetch-depth: 2\n", "", P_HARNESS_STEPS),
    ("route", "the doc checks under every scope", "      - if: steps.route.outputs.scope == 'docs'\n        name: The doc checks alone\n",
     "      - name: The doc checks alone\n", P_HARNESS_STEPS),
    ("route", "the install running on a none scope", "        if: steps.route.outputs.scope != 'none'\n", "", P_HARNESS_STEPS),
    # the make all job's ran step, the trigger, the off jobs
    ("tested", "the ran step dropped", "      - id: ran\n        if: steps.targets.outputs.filled == 'true'\n        name: make all ran\n        run: echo \"ran=true\" >> \"$GITHUB_OUTPUT\"\n",
     "", P_RAN),
    ("tested", "the ran step unconditional", "      - id: ran\n        if: steps.targets.outputs.filled == 'true'\n", "      - id: ran\n", P_RAN),
    ("tested", "the make all job's ran output dropped", "    outputs:\n      ran: ${{ steps.ran.outputs.ran }}\n", "", P_LEG_OUTPUTS),
    ("tested", "the nightly cron changed", "- cron: '23 4 * * *'", "- cron: '0 * * * *'", P_SCHEDULE),
    ("tested", "the nightly dropped though asked for", "  schedule:\n    - cron: '23 4 * * *'\n", "", "triggers are not exactly"),
    ("noop", "an off make all job waiting on another job", "    if: ${{ false }}\n    runs-on", "    if: ${{ false }}\n    needs: harness\n    runs-on", P_LEG_IF),
    ("noop", "an off make all job under another if", "    if: ${{ false }}\n", "    if: ${{ always() }}\n", P_LEG_IF),
    ("noop", "an off make all job dropped from the file", "  gate:\n    name: make all\n", "  gate-off:\n    name: make all\n", P_JOBS),
)
# The mutants whose unsharded anchor reads otherwise when sharded: the sharded one.
SHARDED_ANCHORS = {"the recorder not needing the decision": ("needs: [harness, gate-shard, gate, action-pins, decide]", "needs: [harness, gate-shard, gate, action-pins]"),
                   "the recorder not waiting for make all": ("needs: [harness, gate-shard, gate, action-pins]", "needs: [harness, gate-shard, action-pins]"),
                   "the recorder recording whatever make all ended as": (" && needs.gate.result == 'success' && needs.gate-shard.result == 'success' }}", " }}"),
                   "the recorder without the scope term (route_harness on)": (" || ((" + ROUTE_CUT + ") && needs.gate-shard.outputs.ran == 'true')", ""),
                   "the route record not needing make all to have really run": (" && needs.gate-shard.outputs.ran == 'true'", ""),
                   "the route record not needing make all to have really run (proof)": (" && needs.gate-shard.result == 'success' && needs.gate-shard.outputs.ran == 'true'", " && needs.gate-shard.result == 'success'"),
                   "the route recorder ignoring make all's result": (" && needs.gate.result == 'success' && needs.gate-shard.result == 'success' }}", " }}")}
SKIPPED_SHARDED = []
for label_shape in ("unsharded", "sharded"):
    for label, name, old, new, want in PROOF_MUTANTS:
        if label_shape == "sharded" and label in ("noop", "proof-noop"):
            continue
        if label_shape == "sharded" and label not in ("all", "tested", "route", "route-tested"):
            continue
        if label_shape == "sharded" and name in SHARDED_ANCHORS:
            old, new = SHARDED_ANCHORS[name]
        try:
            problems = proof_mutant(label_shape, label, name, old, new)
        except AssertionError:
            if label_shape == "sharded":
                SKIPPED_SHARDED.append(name)  # an anchor of the unsharded job
                continue
            raise
        check(any(want in pr for pr in problems), "%s, %s, with %s reports %r (%s)" % (label_shape, label, name, want[:70], "; ".join(problems)[:160] or "passed"))
print("proof switches: an anchor that vanishes is a failure, never a silent skip")
# Mutants whose anchor lives only in the unsharded make all job; each is exercised unsharded above. A renderer change
# that makes another mutant's anchor vanish must fail here, never leave the run green with a mutant gone.
EXPECTED_SKIPPED_SHARDED = {"the make all job without always()", "the make all job under !cancelled()", "the ran step dropped",
                            "the ran step unconditional", "the make all job's ran output dropped"}
check(set(SKIPPED_SHARDED) <= EXPECTED_SKIPPED_SHARDED and not [n for n in SKIPPED_SHARDED if "recorder" in n],
      "the sharded proof mutants skip only the expected anchors (skipped beyond them: %s)" % (sorted(set(SKIPPED_SHARDED) - EXPECTED_SKIPPED_SHARDED) or "none"))
problems = proof_mutant("sharded", "tested", "the recorder not requiring its shard legs' success", " && needs.gate-shard.result == 'success' }}", " }}")
check(any(P_RECORDER in pr for pr in problems), "sharded, tested, with the recorder not requiring its shard legs' success reports %r (%s)" % (P_RECORDER[:70], "; ".join(problems)[:160] or "passed"))
print("proof switches: an unasked schedule, and the keys that would turn a required check green with nothing run")
SCHEDULE_BLOCK = "  push:\n    branches: [main]\n"
for shape in ("unsharded", "sharded"):
    for label in ("app", "route"):
        problems = proof_mutant(shape, label, "an unasked schedule", SCHEDULE_BLOCK, SCHEDULE_BLOCK + "  schedule:\n    - cron: '23 4 * * *'\n")
        check(any(P_TRIGGERS in pr for pr in problems), "%s, %s: a schedule without gate.skip_tested_tree reports %r (%s)" % (shape, label, P_TRIGGERS, "; ".join(problems)[:160] or "passed"))
LEG_ANCHOR = {"unsharded": "    name: make all\n", "sharded": '    name: "gate-shard (${{ matrix.shard }})"\n'}
LEG_RUN_ANCHOR = {"unsharded": "        run: make all\n", "sharded": "        run: make gate-shard\n"}
SHELL_NOOP = '        shell: "true {0}"\n'
HARDEN_MUTANTS = (
    ("workflow env VERDICT_APP_ID", "\non:\n", '\nenv:\n  VERDICT_APP_ID: "1"\n  VERDICT_APP_CHECK: "x"\n\non:\n', P_WF_KEYS),
    ("workflow env MAKEFLAGS", "\non:\n", "\nenv:\n  MAKEFLAGS: -n\n\non:\n", P_WF_KEYS),
    ("workflow defaults.run.shell", "\non:\n", '\ndefaults:\n  run:\n    shell: "true {0}"\n\non:\n', P_WF_KEYS),
    ("job defaults on the make all job", "LEG", "LEG    defaults:\n      run:\n        shell: \"true {0}\"\n", P_JOB_KEYS),
    ("job env on the make all job", "LEG", "LEG    env:\n      MAKEFLAGS: -n\n", P_JOB_KEYS),
    ("job continue-on-error on the make all job", "LEG", "LEG    continue-on-error: true\n", P_JOB_KEYS),
    ("job defaults on the action pins job", "    name: action pins\n", '    name: action pins\n    defaults:\n      run:\n        shell: "true {0}"\n', P_JOB_KEYS),
    ("job env on the action pins job", "    name: action pins\n", "    name: action pins\n    env:\n      MAKEFLAGS: -n\n", P_JOB_KEYS),
    ("job continue-on-error on the action pins job", "    name: action pins\n", "    name: action pins\n    continue-on-error: true\n", P_JOB_KEYS),
    ("job continue-on-error on the harness job", "    name: make harness\n", "    name: make harness\n    continue-on-error: true\n", P_JOB_KEYS),
    ("job env on the harness job", "    name: make harness\n", "    name: make harness\n    env:\n      MAKEFLAGS: -n\n", P_JOB_KEYS),
    ("a shell on the make harness step", "      - run: make harness\n", "      - run: make harness\n" + SHELL_NOOP, P_STEP_KEYS),
    ("a name on the make harness step", "      - run: make harness\n", "      - run: make harness\n        name: harness\n", P_STEP_KEYS),
    ("a shell on the make all step", "RUN", "RUN" + SHELL_NOOP, P_STEP_KEYS),
    ("a shell on the action pins verifier", "      - run: bash .github/scripts/verify-action-pins.test.sh\n",
     "      - run: bash .github/scripts/verify-action-pins.test.sh\n" + SHELL_NOOP, P_STEP_KEYS),
)
for shape, label in (("unsharded", "tested"), ("sharded", "tested")):
    for name, old, new, want in HARDEN_MUTANTS:
        if old == "LEG":
            old, new = LEG_ANCHOR[shape], new.replace("LEG", LEG_ANCHOR[shape], 1)
        elif old == "RUN":
            old, new = LEG_RUN_ANCHOR[shape], new.replace("RUN", LEG_RUN_ANCHOR[shape], 1)
        problems = proof_mutant(shape, label, name, old, new)
        check(any(want in pr for pr in problems), "%s, %s with %s reports %r (%s)" % (shape, label, name, want[:60], "; ".join(problems)[:160] or "passed"))
print("proof switches: the shapes that must remain allowed")
for shape in ("unsharded", "sharded"):
    for label in ("tested", "all", "route"):
        text, pins, switches = PROOF_TEXT[(shape, label)]
        out = TMP / ("pf-allowed-%s-%s.yml" % (shape, label))
        out.write_text(text.replace("  harness:\n    name: make harness\n", "  # a comment between the jobs\n  harness:\n    name: make harness\n", 1))
        problems = gate_problems(out, pins, switches)
        check(not problems, "%s, %s: a comment between the jobs passes (must remain allowed; %s)" % (shape, label, "; ".join(problems) or "ok"))
text, _pins, _switches = PROOF_TEXT[("unsharded", "noop")]
check("flake-check:" not in text and "name: flake check" not in text, "skip_flake_check_job omits the flake check job entirely, not under an if")
check("    name: make all\n    if: ${{ false }}\n" in text and "decide:" not in text and "tested-tree:" not in text,
      "skip_make_all_job keeps make all under if: ${{ false }}, with no decide and no recorder")
for shape in ("unsharded", "sharded"):
    for label in ("tested", "app", "attest", "route", "all"):
        if (shape, label) not in PROOF_TEXT:
            continue
        names = [j.get("name") for j in jobs_of(yaml.safe_load(PROOF_TEXT[(shape, label)][0])).values()]
        check(all(n in names for n in ("make harness", "action pins")) and ("make all" in names or shape == "sharded")
              and names.count("make harness") == 1 and names.count("action pins") == 1 and names.count("make all") <= 1,
              "%s, %s: the required names make harness, make all and action pins are kept once, and decide and tested tree are named otherwise" % (shape, label))

print("proof switches: the aggregator beside the gate decision")
agg_text = PROOF_TEXT[("sharded", "all")][0]
agg_step = steps(jobs_of(yaml.safe_load(agg_text))["gate"])[0]
DECIDED_LINE = "          DECIDED_SKIP: ${{ needs.decide.outputs.skip_make_all == 'true' }}\n"
DECIDED_BRANCH = 'if [ "$SHARDS_RESULT" = skipped ] && [ "$DECIDED_SKIP" = true ]; then'
AGG_PROOF_MUTANTS = (
    ("the decided flag read as != 'false'", DECIDED_LINE, "          DECIDED_SKIP: ${{ needs.decide.outputs.skip_make_all != 'false' }}\n"),
    ("the decided flag always true", DECIDED_LINE, "          DECIDED_SKIP: ${{ true }}\n"),
    ("the decided flag dropped", DECIDED_LINE, ""),
    ("a skip passing on either condition", DECIDED_BRANCH, 'if [ "$SHARDS_RESULT" = skipped ] || [ "$DECIDED_SKIP" = true ]; then'),
    ("any result passing when decided", DECIDED_BRANCH, 'if [ "$DECIDED_SKIP" = true ]; then'),
    ("a skip passing without the flag", DECIDED_BRANCH, 'if [ "$SHARDS_RESULT" = skipped ]; then'),
)
for name, old, new in AGG_PROOF_MUTANTS:
    problems = proof_mutant("sharded", "all", name, old, new)
    check(any(P_AGG_FAIL in pr for pr in problems), "sharded, all: the aggregator with %s reports %r (%s)" % (name, P_AGG_FAIL, "; ".join(problems)[:160] or "passed"))
P_AGG_NEEDS = "the gate aggregator is not named make all, needing gate-shard"
problems = proof_mutant("sharded", "all", "the aggregator waiting for the shards alone", "    needs: [gate-shard, decide]\n", "    needs: gate-shard\n")
check(any(P_AGG_NEEDS in pr for pr in problems), "sharded, all: the aggregator without needs: decide reports %r (%s)" % (P_AGG_NEEDS, "; ".join(problems)[:160] or "passed"))
named = TMP / "proof-names"
named.mkdir()
(named / "gate.yml").write_text(PROOF_TEXT[("unsharded", "noop")][0].replace("    name: make all\n", "    name: all\n", 1))
check(any("job `gate` is not named `make all`" in p for p in name_problems(named)), "an off make all job renamed is refused: the required name is kept")
(named / "gate.yml").write_text(PROOF_TEXT[("unsharded", "all")][0].replace("    name: gate decision\n", "    name: make harness\n", 1))
check(any("`make harness` names" in p for p in name_problems(named)), "a decide job named make harness is refused: the required names are never reused")
(named / "gate.yml").write_text(PROOF_TEXT[("unsharded", "all")][0].replace("    name: tested tree\n", "    name: action pins\n", 1))
check(any("`action pins` names" in p for p in name_problems(named)), "a recorder named action pins is refused: the required names are never reused")
(named / "gate.yml").write_text(PROOF_TEXT[("unsharded", "all")][0])
check(not name_problems(named), "…while decide and tested tree under their own names pass (must remain allowed)")

def decided_exit(result, draft, decided):
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "SHARDS_RESULT": result, "DRAFT_PULL_REQUEST": draft, "DECIDED_SKIP": decided}
    return subprocess.run(["bash", "-c", agg_step["run"]], env=env, capture_output=True).returncode
for result in ("success", "failure", "cancelled", "skipped"):
    for draft in ("true", "false"):
        for decided in ("true", "false", ""):
            want_pass = result == "success" or (result == "skipped" and (draft == "true" or decided == "true"))
            got = decided_exit(result, draft, decided)
            check((got == 0) == want_pass, "the aggregator beside the decision: result %s, draft %s, decided %r passes only on proof (exit %d)" % (result, draft, decided, got))

print("gate switches: off, the files carry none of it")
SHARDED_PINS = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in SHARDED["toolchain"]["profiles"]["base"] if "uses" in st}
for shape, text_, base_pins in (("unsharded", GATE_TEXT, {}), ("sharded", SHARDED_TEXT, SHARDED_PINS)):
    off = TMP / ("off-%s.yml" % shape)
    off.write_text(text_)
    check(not gate_problems(off, base_pins, {CANCEL_SUPERSEDED: False, SKIP_DRAFT: False}),
          "%s, both switches off: the render passes (must remain allowed)" % shape)
    parsed = json.dumps(load(off))
    check(not any(k in parsed for k in ('"concurrency"', "ready_for_review", DRAFT_SKIP_IF, "DRAFT_PULL_REQUEST")),
          "%s, both switches off: no concurrency, no pull request types, no draft if, no draft flag" % shape)
for name, old, new, want in (
        ("the superseded-run group nobody asked for", "jobs:\n  harness:", "concurrency:\n  group: " + PLAIN_GROUP + "\n  cancel-in-progress: " + CANCEL + "\njobs:\n  harness:", P_CONCURRENCY),
        ("ready_for_review nobody asked for", "  pull_request:\n", "  pull_request:\n" + TYPES_LINE, P_PR_TYPES),
        ("the draft if nobody asked for", "    name: make all\n", "    name: make all\n" + LEG_IF_LINE, P_LEG_IF),
        ("the draft if on the harness job nobody asked for", "    name: make harness\n", HARNESS_IF, P_HARNESS_JOB),
        ("an if: false on the make all job", "    name: make all\n", "    name: make all\n    if: false\n", P_LEG_IF),
        ("an if on the action pins job", "    name: action pins\n", "    name: action pins\n    if: github.event_name == 'push'\n", P_PINS_IF)):
    problems = gate_problems(mutant(re.sub(r"\W+", "-", "off " + name), old, new))
    check(any(want in pr for pr in problems), "unsharded, both off, with %s reports %r (%s)" % (name, want, "; ".join(problems) or "passed"))
problems = gate_problems(smutant("off a leg if", '    name: "gate-shard (${{ matrix.shard }})"\n',
                                 '    name: "gate-shard (${{ matrix.shard }})"\n' + LEG_IF_LINE), SHARDED_PINS)
check(any(P_LEG_IF in pr for pr in problems), "sharded, both off, with the draft if on the legs reports %r (%s)" % (P_LEG_IF, "; ".join(problems) or "passed"))

print("gate.skip_paths: exactly its shape, only when the project lists globs")
P_SKIP_STEP = "the make all job does not open with a checkout of depth 2 then exactly the skip_paths decision step gate.skip_paths asks for"
P_SKIP_IF = "a toolchain or make all step of the make all job does not run under the readiness and skip_paths condition"
P_SKIP_OUTSIDE = "the skip_paths decision is read outside the make all job (each gate-shard leg)"
P_SKIP_UNASKED = "the make all job carries a skip_paths decision gate.skip_paths does not ask for"
GLOBS = ("docs/**", "README.md")
SKIP_SHAPES = (("skip alone", {SKIP_PATHS: GLOBS}), ("skip and draft", {SKIP_DRAFT: True, SKIP_PATHS: GLOBS}),
               ("all three", dict(BOTH, **{SKIP_PATHS: GLOBS})))
for shape, shards in (("unsharded", None), ("sharded", SHARDED["shards"])):
    for label, switches in SKIP_SHAPES:
        cfg = json.loads(NODE_FIXTURE.read_text())
        cfg["gate"] = dict(switches, **{SKIP_PATHS: list(GLOBS)})
        cfg["toolchain"]["profiles"]["gate"] = [{"name": "Install gate tools", "run": ["make tools"]}]
        if shards:
            cfg["shards"] = shards
        tag = re.sub(r"\W+", "-", "%s-%s" % (shape, label))
        path = TMP / ("skip-%s.json" % tag)
        path.write_text(json.dumps(cfg))
        res, rendered = render("skip-" + tag, path)
        node_pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
        problems = gate_problems(rendered, node_pins, switches) if res.returncode == 0 else [res.stderr.strip()]
        check(not problems, "%s, %s: the production template renders and passes the structural check (%s)" % (shape, label, "; ".join(problems) or "ok"))
        unasked = gate_problems(rendered, node_pins, dict(switches, **{SKIP_PATHS: ()})) if res.returncode == 0 else []
        check(any(P_SKIP_UNASKED in pr for pr in unasked), "%s, %s: the same file is refused for a project that lists no glob (%s)" % (shape, label, "; ".join(unasked) or "passed"))
        other = gate_problems(rendered, node_pins, dict(switches, **{SKIP_PATHS: ("docs/**", "src/**")})) if res.returncode == 0 else []
        check(any(P_SKIP_STEP in pr for pr in other), "%s, %s: the same file is refused for a project listing other globs (%s)" % (shape, label, "; ".join(other) or "passed"))
        SWITCHED[(shape, label)] = (rendered.read_text(), node_pins, switches)

for shape, shards in (("unsharded", None), ("sharded", SHARDED["shards"])):
    cfg = json.loads(PACKAGES_FIXTURE.read_text())
    cfg["gate"] = {SKIP_PATHS: list(GLOBS)}
    if shards:
        cfg["shards"] = shards
    path = TMP / ("skip-packages-%s.json" % shape)
    path.write_text(json.dumps(cfg))
    res, rendered = render("skip-packages-" + shape, path)
    pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
    problems = gate_problems(rendered, pins, {SKIP_PATHS: GLOBS}) if res.returncode == 0 else [res.stderr.strip()]
    check(not problems and rendered.read_text().count(TOKEN_LINES) == 1,
          "skip_paths with packages_token, %s: the token step takes the decision's condition too and passes (%s)" % (shape, "; ".join(problems) or "ok"))

SKIP_TAIL = "      - if: steps.targets.outputs.filled == 'true' && steps.skip.outputs.skip != 'true'\n        run: make "
SKIP_IF_LINE = "        if: \"steps.targets.outputs.filled == 'true' && steps.skip.outputs.skip != 'true'\"\n"
DECIDE = "      - id: skip\n"
EVENT_LINE = "          SKELETON_EVENT_NAME: ${{ github.event_name }}\n"
BASE_LINE = "          SKELETON_BASE_REF: ${{ github.base_ref }}\n"
DEFAULT_LINE = "          SKELETON_DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}\n"
BASE_GUARD = 'elif [ -z "$SKELETON_BASE_REF" ] || [ "$SKELETON_BASE_REF" != "$SKELETON_DEFAULT_BRANCH" ]; then'
ASCII_CASE = "*[![:print:]]*)"
PUSH_GUARD = '          if [ "$SKELETON_EVENT_NAME" != pull_request ]; then\n'
PARENT_GUARD = "! git rev-parse --quiet --verify 'HEAD^2^{commit}' >/dev/null 2>&1; then"
PROTECTED_CASE = ".github | .github/* | .skeleton | .skeleton/* | .maestro.yml | makefile | */makefile | gnumakefile | */gnumakefile | *.mk)"
EMPTY_BRANCH = 'elif [ "$count" -eq 0 ]; then'
SKIP_MUTANTS = (
    ("a skip on push", PUSH_GUARD, '          if false; then\n', P_SKIP_STEP),
    ("the base check dropped", BASE_GUARD, 'elif false; then', P_SKIP_STEP),
    ("the default branch hard-coded", DEFAULT_LINE, "          SKELETON_DEFAULT_BRANCH: main\n", P_SKIP_STEP),
    ("the base read off the head instead", BASE_LINE, "          SKELETON_BASE_REF: ${{ github.head_ref }}\n", P_SKIP_STEP),
    ("the base compared case-insensitively", BASE_GUARD,
     'elif [ -z "$SKELETON_BASE_REF" ] || ! { shopt -s nocasematch; [[ $SKELETON_BASE_REF == "$SKELETON_DEFAULT_BRANCH" ]]; }; then', P_SKIP_STEP),
    ("the base compared by prefix", BASE_GUARD,
     'elif [ -z "$SKELETON_BASE_REF" ] || [[ $SKELETON_BASE_REF != "$SKELETON_DEFAULT_BRANCH"* ]]; then', P_SKIP_STEP),
    ("the non-ASCII check dropped", ASCII_CASE, "*[![:print:][:cntrl:]]*)", P_SKIP_STEP),
    ("the event read as a constant", EVENT_LINE, "          SKELETON_EVENT_NAME: ${{ 'pull_request' }}\n", P_SKIP_STEP),
    ("the event interpolated into run", '"$SKELETON_EVENT_NAME" != pull_request', '"${{ github.event_name }}" != pull_request', P_SKIP_STEP),
    ("the globs interpolated into run", '<<<"$SKELETON_SKIP_PATHS"', "<<<'${{ env.SKIP }}'", P_SKIP_STEP),
    ("the changed files read off the event", "git diff --no-renames --no-ext-diff --no-textconv --name-only -z 'HEAD^1' HEAD --",
     "printf '%s\\0' \"$CHANGED\"", P_SKIP_STEP),
    ("renames folded into one name", "--no-renames ", "", P_SKIP_STEP),
    ("the second parent unchecked", PARENT_GUARD, "false; then", P_SKIP_STEP),
    ("the empty diff skipping", EMPTY_BRANCH, 'elif false; then', P_SKIP_STEP),
    ("the protected paths unchecked", PROTECTED_CASE, ".nothing-protected)", P_SKIP_STEP),
    ("Makefile no longer protected", " | makefile | */makefile", "", P_SKIP_STEP),
    ("a step if on the decision", DECIDE, DECIDE + "        if: github.event_name == 'pull_request'\n", P_SKIP_STEP),
    ("the decision made optional", DECIDE, DECIDE + "        continue-on-error: true\n", P_SKIP_STEP),
    ("the depth dropped", "          fetch-depth: 2\n", "", P_SKIP_STEP),
    ("a second decision step", DECIDE, DECIDE.replace("skip", "skip-again") + "        run: echo skip=true >> \"$GITHUB_OUTPUT\"\n" + DECIDE, P_SKIP_STEP),
    ("make all failing open on a missing decision", SKIP_TAIL, SKIP_TAIL.replace("!= 'true'", "== 'false'"), "does not run under the readiness condition"),
    ("make all without the decision", SKIP_TAIL, SKIP_TAIL.replace(" && steps.skip.outputs.skip != 'true'", ""), "does not run under the readiness condition"),
    ("a toolchain step without the decision", SKIP_IF_LINE, SKIP_IF_LINE.replace(" && steps.skip.outputs.skip != 'true'", ""), P_SKIP_IF),
    ("the decision on the harness step", "      - run: make harness\n",
     "      - run: make harness\n        if: steps.skip.outputs.skip != 'true'\n", P_SKIP_OUTSIDE),
    ("the decision on the action pin suite", "      - run: bash .github/scripts/verify-action-pins.test.sh\n",
     "      - if: steps.skip.outputs.skip != 'true'\n        run: bash .github/scripts/verify-action-pins.test.sh\n", P_SKIP_OUTSIDE),
    ("the decision on the flake check", "      - if: steps.targets.outputs.filled == 'true'\n        run: " + FLAKE_RUN,
     "      - if: steps.skip.outputs.skip != 'true'\n        run: " + FLAKE_RUN, P_SKIP_OUTSIDE),
)
for shape in ("unsharded", "sharded"):
    for label in ("skip alone", "all three"):
        for name, old, new, want in SKIP_MUTANTS:
            problems = switched_mutant(shape, label, name, old, new)
            check(any(want in pr for pr in problems), "%s, %s with %s reports %r (%s)" % (shape, label, name, want, "; ".join(problems) or "passed"))
for shape, text_, base_pins in (("unsharded", GATE_TEXT, {}), ("sharded", SHARDED_TEXT, SHARDED_PINS)):
    off = TMP / ("skip-off-%s.yml" % shape)
    off.write_text(text_)
    problems = gate_problems(off, base_pins, {SKIP_PATHS: ()})
    check(not problems and "steps.skip" not in text_ and "SKELETON_SKIP_PATHS" not in text_,
          "%s, no skip_paths: the render passes and carries no decision (must remain allowed; %s)" % (shape, "; ".join(problems) or "ok"))
    skip_text = SWITCHED[(shape, "skip alone")][0]
    decision = skip_text[skip_text.index("      # gate.skip_paths (.skeleton"):skip_text.index("      - id: targets\n")]
    planted = TMP / ("skip-unasked-%s.yml" % shape)
    planted.write_text(text_.replace("      - id: targets\n", decision + "      - id: targets\n", 1))
    problems = gate_problems(planted, base_pins)
    check(any(P_SKIP_UNASKED in pr for pr in problems), "%s, no skip_paths, with a decision step nobody asked for reports %r (%s)" % (shape, P_SKIP_UNASKED, "; ".join(problems) or "passed"))

print("gate.skip_paths: the production decision step, run against real git repositories")
SKIP_STEP = next(s for s in steps(jobs_of(yaml.safe_load(SWITCHED[("unsharded", "skip alone")][0]))["gate"]) if s.get("id") == "skip")
GIT_ENV = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1", GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid",
               GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid", GIT_AUTHOR_DATE="2026-01-01T00:00:00Z",
               GIT_COMMITTER_DATE="2026-01-01T00:00:00Z")
REPOS = TMP / "skip-repos"
REPOS.mkdir()
def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), *args], env=GIT_ENV, capture_output=True, check=True).stdout
def write(repo, rel, text="x\n"):
    target = Path(repo) / rel
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(text)
def pr_repo(name, change, base_files=("src/app.py", "docs/a.md", "Makefile")):
    """A base commit, a pull request commit made by `change(repo)`, and the merge GitHub checks out: HEAD^1 the
    base, HEAD^2 the pull request's head."""
    repo = REPOS / name
    repo.mkdir()
    git(repo, "init", "-q", "-b", "main")
    for rel in base_files:
        write(repo, rel)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "base")
    git(repo, "checkout", "-q", "-b", "pr")
    change(repo)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "--allow-empty", "-m", "change")
    git(repo, "checkout", "-q", "main")
    git(repo, "merge", "-q", "--no-ff", "-m", "merge", "pr")
    return repo
def decide(repo, globs="docs/** README.md", event="pull_request", base="main", default="main"):
    """(exit status, the skip output, the summary) of the production decision step in `repo`; `base` and
    `default` are github.base_ref and the repository's default branch, None leaving the variable unset."""
    run_dir = Path(tempfile.mkdtemp(prefix=Path(repo).name + "-run-", dir=str(REPOS)))
    out, summary = run_dir / "output", run_dir / "summary"
    env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": str(run_dir), "SKELETON_EVENT_NAME": event,
           "SKELETON_SKIP_PATHS": globs, "GITHUB_OUTPUT": str(out), "GITHUB_STEP_SUMMARY": str(summary),
           "RUNNER_TEMP": str(run_dir), "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
    env.update({k: v for k, v in (("SKELETON_BASE_REF", base), ("SKELETON_DEFAULT_BRANCH", default)) if v is not None})
    res = subprocess.run(["bash", "-e", "-c", SKIP_STEP["run"]], cwd=str(repo), env=env, capture_output=True, text=True)
    lines = out.read_text().splitlines() if out.exists() else []
    return res.returncode, lines, summary.read_text() if summary.exists() else ""
def expect_decision(label, repo, skip, globs="docs/** README.md", event="pull_request", summary_has=(), base="main", default="main"):
    rc, lines, summary = decide(repo, globs, event, base, default)
    check(rc == 0 and lines == ["skip=%s" % ("true" if skip else "false")] and all(s in summary for s in summary_has),
          "the decision step: %s %s (exit %d, %s, summary %r)" % (label, "skips make all" if skip else "runs make all", rc, lines, summary.strip()))

docs_only = pr_repo("docs-only", lambda r: (write(r, "docs/a.md", "changed\n"), write(r, "docs/new/b.md"), write(r, "README.md")))
expect_decision("a pull request changing only listed paths", docs_only, True, summary_has=("skipped", "`docs/**`", "`README.md`", "changes (3)"))
expect_decision("the same diff on a push", docs_only, False, event="push", summary_has=("a push run always runs it",))
NOT_DEFAULT = "base is not the default branch"
expect_decision("the same diff into another base", docs_only, False, base="release", summary_has=(NOT_DEFAULT,))
expect_decision("the same diff with no base", docs_only, False, base=None, summary_has=(NOT_DEFAULT,))
expect_decision("the same diff with an empty base and default", docs_only, False, base="", default="", summary_has=(NOT_DEFAULT,))
expect_decision("the same diff when the default branch is unknown", docs_only, False, default=None, summary_has=(NOT_DEFAULT,))
expect_decision("the same diff into a base differing only by case", docs_only, False, base="Main", summary_has=(NOT_DEFAULT,))
expect_decision("the same diff into a base that only starts like the default", docs_only, False, base="main-old", summary_has=(NOT_DEFAULT,))
expect_decision("the same diff into a default branch of another name", docs_only, True, base="trunk", default="trunk")
expect_decision("the same diff with no glob listed", docs_only, False, globs="", summary_has=("no usable glob",))
expect_decision("the same diff when only one glob is listed", docs_only, False, globs="docs/**", summary_has=("matches no glob",))
expect_decision("the same diff under a glob of an unusable character", docs_only, False, globs="docs/[a]/**", summary_has=("no usable glob",))
mixed = pr_repo("docs-and-makefile", lambda r: (write(r, "docs/a.md", "changed\n"), write(r, "Makefile", "all:\n")))
expect_decision("a pull request changing docs and the Makefile", mixed, False, summary_has=("always runs the gate",))
for name, rel in (("github", ".github/x.yml"), ("github-case", ".GitHub/x.yml"), ("skeleton", ".skeleton/project.json"),
                  ("maestro", ".maestro.yml"), ("nested-makefile", "docs/sub/Makefile"), ("gnumakefile", "GNUmakefile"),
                  ("mk", "docs/rules.mk"), ("mk-case", "docs/rules.MK")):
    repo = pr_repo("protected-" + name, lambda r, rel=rel: write(r, rel))
    expect_decision("a pull request touching %s even under a glob that lists it" % rel, repo, False,
                    globs="docs/** .github/** .GitHub/** .skeleton/** .maestro.yml GNUmakefile", summary_has=("always runs the gate",))
unlisted = pr_repo("src", lambda r: write(r, "src/app.py", "changed\n"))
expect_decision("a pull request changing an unlisted path", unlisted, False, summary_has=("matches no glob",))
empty = pr_repo("empty", lambda r: None)
expect_decision("a pull request whose diff is empty", empty, False, summary_has=("listed no changed file",))
plain = REPOS / "no-merge"
plain.mkdir()
git(plain, "init", "-q", "-b", "main")
write(plain, "docs/a.md")
git(plain, "add", "-A")
git(plain, "commit", "-q", "-m", "one")
write(plain, "docs/a.md", "two\n")
git(plain, "commit", "-q", "-am", "two")
expect_decision("a checkout that is no merge commit", plain, False, summary_has=("not a pull request merge commit",))
shallow = REPOS / "shallow"
subprocess.run(["git", "clone", "-q", "--depth", "1", "file://" + str(docs_only), str(shallow)], env=GIT_ENV, capture_output=True, check=True)
expect_decision("a shallow checkout missing the merge commit's parents", shallow, False, summary_has=("not a pull request merge commit",))
depth2 = REPOS / "depth-two"
subprocess.run(["git", "clone", "-q", "--depth", "2", "file://" + str(docs_only), str(depth2)], env=GIT_ENV, capture_output=True, check=True)
expect_decision("a checkout of depth 2, as the job fetches", depth2, True)
# A byte outside printable ASCII runs the gate: a case-insensitive file system folds more than ASCII, so the
# Kelvin sign (U+212A) in docs/MaKefile, or the long s (U+017F) in a .mk name, could write a make file.
UNPRINTABLE = "outside printable ASCII"
spaced = pr_repo("spaced", lambda r: (write(r, "docs/with space.md"), write(r, "docs/a-b_c.d~e.md")))
expect_decision("listed paths named with a space and ASCII punctuation", spaced, True)
odd = pr_repo("odd-names", lambda r: write(r, "docs/caf\u00e9-\u65e5\u672c.md"))
expect_decision("a listed path named with non-ASCII letters", odd, False, summary_has=(UNPRINTABLE,))
kelvin = pr_repo("kelvin", lambda r: write(r, "docs/Ma\u212aefile"), base_files=("src/app.py",))
expect_decision("docs/MaKefile with a Kelvin sign, a make file on a folding file system", kelvin, False, summary_has=(UNPRINTABLE,))
long_s = pr_repo("long-s", lambda r: write(r, "docs/rule\u017f.mk.md"), base_files=("src/app.py",))
expect_decision("a docs name holding a long s (U+017F)", long_s, False, summary_has=(UNPRINTABLE,))
newline_in = pr_repo("newline-in", lambda r: write(r, "docs/line\nbreak.md"))
expect_decision("a listed path whose name holds a newline", newline_in, False, summary_has=(UNPRINTABLE,))
odd_out = pr_repo("odd-outside", lambda r: write(r, "src/docs/line\nbreak.md"))
expect_decision("a newline-named path outside every glob", odd_out, False, summary_has=(UNPRINTABLE,))
newline_dodge = pr_repo("newline-dodge", lambda r: write(r, "docs/x\nMakefile"))
expect_decision("a docs file whose name holds a newline then Makefile", newline_dodge, False, summary_has=(UNPRINTABLE,))
renamed_in = pr_repo("rename-in", lambda r: (git(r, "mv", "src/app.py", "docs/app.py")))
expect_decision("a rename from an unlisted path into a listed one", renamed_in, False, summary_has=("matches no glob",))
renamed_within = pr_repo("rename-within", lambda r: ((Path(r) / "docs/moved").mkdir(), git(r, "mv", "docs/a.md", "docs/moved/a.md")))
expect_decision("a rename within a listed path", renamed_within, True)
deleted = pr_repo("delete-makefile", lambda r: git(r, "rm", "-q", "Makefile"))
expect_decision("a pull request deleting the Makefile", deleted, False, summary_has=("always runs the gate",))
nested = pr_repo("nested-md", lambda r: (write(r, "site/content/a.md"), write(r, "site/content/x/y/b.md")))
expect_decision("site/content/**/*.md matching at any depth below", nested, True, globs="site/content/**/*.md")
star = pr_repo("star-depth", lambda r: write(r, "docs/sub/a.md"))
expect_decision("docs/*.md, whose * never crosses a /, on docs/sub/a.md", star, False, globs="docs/*.md", summary_has=("matches no glob",))
dot = pr_repo("dot-literal", lambda r: write(r, "READMEXmd"))
expect_decision("README.md, whose dot is literal, on READMEXmd", dot, False, globs="README.md", summary_has=("matches no glob",))
longer = pr_repo("anchored-end", lambda r: write(r, "README.md.bak"))
expect_decision("README.md on README.md.bak: a glob matches the whole path", longer, False, globs="README.md", summary_has=("matches no glob",))
# No docs/ in the base: on a case-insensitive file system DOCS/ would land in it.
case = pr_repo("case", lambda r: write(r, "DOCS/a.md"), base_files=("src/app.py",))
expect_decision("docs/** on DOCS/a.md: matching is case-sensitive", case, False, summary_has=("matches no glob",))
prefix = pr_repo("prefix", lambda r: write(r, "docs-old/a.md"))
expect_decision("docs/** on docs-old/a.md: a segment matches whole", prefix, False, summary_has=("matches no glob",))
broken = REPOS / "not-a-repo"
broken.mkdir()
expect_decision("a directory that is no git repository", broken, False, summary_has=("not a pull request merge commit",))

print("gate.cache: restored on every run, saved after make all on a push alone, each step compared whole")
GO_CACHE = {"name": "go", "paths": ["~/go/pkg/mod", "~/.cache/go-build"], "key": "go-{os}-{hash:**/go.sum}"}
NPM_CACHE = {"name": "npm", "paths": ["~/.npm"], "key": "npm-{os}"}
SHARD_GO_CACHE = dict(GO_CACHE, key="go-{os}-{shard}-{hash:**/go.sum}")
def cache_config(base, gate_block):
    cfg = json.loads(json.dumps(base))
    cfg["gate"] = gate_block
    return cfg
CACHE_CASES = {
    "unsharded": (cache_config(json.loads(NODE_FIXTURE.read_text()), {CACHE: [GO_CACHE]}), NODE_PINS),
    "sharded": (cache_config(SHARDED, {CACHE: [SHARD_GO_CACHE, NPM_CACHE]}), NODE_PINS),
    "skip_paths": (cache_config(json.loads(NODE_FIXTURE.read_text()), {SKIP_PATHS: ["docs/**"], SKIP_DRAFT: True, CACHE: [GO_CACHE]}), NODE_PINS),
    "shard profiles": (cache_config(PROFILED, {SKIP_PATHS: ["docs/**"], CACHE: [SHARD_GO_CACHE, NPM_CACHE]}), PROFILED_PINS),
}
CACHE_TEXT = {}
for shape, (cfg, case_pins) in CACHE_CASES.items():
    path = TMP / ("cache-%s.json" % re.sub(r"\W+", "-", shape))
    path.write_text(json.dumps(cfg))
    res, rendered = render("cache-" + re.sub(r"\W+", "-", shape), path)
    problems = gate_problems(rendered, case_pins, switches_of(cfg), project=cfg) if res.returncode == 0 else [res.stderr.strip()]
    check(not problems, "gate.cache, %s: the production template renders and passes every check, the per-leg comparison included (%s)"
          % (shape, "; ".join(problems) or "ok"))
    text = rendered.read_text() if res.returncode == 0 else ""
    CACHE_TEXT[shape] = text
    unasked = gate_problems(rendered, case_pins, dict(switches_of(cfg), **{CACHE: ()})) if res.returncode == 0 else []
    check(any(P_CACHE_RESTORE in pr for pr in unasked) and any(P_CACHE_SAVE in pr for pr in unasked),
          "gate.cache, %s: the same file is refused for a project that lists no cache (%s)" % (shape, "; ".join(unasked) or "passed"))
    other = dict(switches_of(cfg), **{CACHE: tuple(dict(e, key="other-" + e["key"]) for e in cfg["gate"][CACHE])})
    elsewise = gate_problems(rendered, case_pins, other) if res.returncode == 0 else []
    check(any(P_CACHE_RESTORE in pr for pr in elsewise), "gate.cache, %s: the same file is refused for a project whose key differs (%s)"
          % (shape, "; ".join(elsewise) or "passed"))
    flake = steps(jobs_of(load(rendered)).get("flake-check")) if res.returncode == 0 else []
    check(res.returncode == 0 and not any(is_cache_step(st) for st in flake),
          "gate.cache, %s: the flake check installs base and gate alone and holds no cache step" % shape)

def cache_block(text, head):
    """One rendered cache step's lines, from its `- name:` line to the next step."""
    start = text.index(head)
    return text[start:text.index("      - ", start + 1)] if text.find("      - ", start + 1) >= 0 else text[start:]
def final_run_at(text):
    at = text.index("run: make gate-shard\n") if "run: make gate-shard\n" in text else text.index("run: make all\n")
    return text.rfind("      - if: ", 0, at)
RESTORE_GO = '      - name: "Restore the go cache"\n'
SAVE_GO = '      - name: "Save the go cache"\n'
SAVE_COMMENT = "      # gate.cache: saved by a push to main alone"
def save_moved_before_final(text):
    start, end = text.index(SAVE_COMMENT), text.index("\n\n", text.index(SAVE_COMMENT)) + 1
    block, rest = text[start:end], text[:start] + text[end:]
    at = final_run_at(rest)
    return rest[:at] + block + rest[at:]
def step_after_saves(text):
    at = text.index("\n\n", text.rindex('      - name: "Save the ')) + 1
    return text[:at] + "      - run: echo after\n" + text[at:]
SAVED_GO_KEY = '          key: "${{ steps.restore-go.outputs.cache-primary-key }}"\n'
def save_rehashing(text):
    """The go save keyed by the restore's own key expression, re-evaluated after make all."""
    restore = cache_block(text, RESTORE_GO)
    key_line = next(line + "\n" for line in restore.splitlines() if line.startswith("          key: "))
    at = text.index(SAVE_GO)
    return text[:at] + text[at:].replace(SAVED_GO_KEY, key_line, 1)
def save_reading(other):
    at_of = lambda t: t.index(SAVE_GO)
    return lambda t: t[:at_of(t)] + t[at_of(t):].replace(SAVED_GO_KEY, SAVED_GO_KEY.replace("restore-go", other), 1)
def cache_in(anchor):
    return lambda t: t.replace(anchor, anchor + cache_block(t, RESTORE_GO), 1)
CACHE_MUTANTS = (
    ("a save without the push condition", lambda t: t.replace(" && github.event_name == 'push'\"", "\"", 1), P_CACHE_SAVE),
    ("a save on any event but a pull request", lambda t: t.replace("github.event_name == 'push'", "github.event_name != 'pull_request'", 1), P_CACHE_SAVE),
    ("a save on pull_request_target", lambda t: t.replace("github.event_name == 'push'", "github.event_name == 'pull_request_target'", 1), P_CACHE_SAVE),
    ("a save under always()", lambda t: t.replace(SAVE_GO + '        if: "', SAVE_GO + '        if: "always() && ', 1), P_CACHE_SAVE),
    ("a save under a bare always()", lambda t: re.sub(r'(      - name: "Save the go cache"\n        if: )"[^"\n]*"', r'\1"always()"', t, count=1), P_CACHE_SAVE),
    ("a save before make all", save_moved_before_final, P_CACHE_SAVE),
    ("the saves dropped though asked for", lambda t: t.replace(cache_block(t, SAVE_GO), "", 1), P_CACHE_SAVE),
    ("a step after the saves", step_after_saves, P_CACHE_SAVE),
    ("a save re-deriving its key after make all", save_rehashing, P_CACHE_SAVE),
    ("a save reading a step output that is no restore's", save_reading("targets"), P_CACHE_SAVE),
    ("a restore without its id", lambda t: t.replace(RESTORE_GO + "        id: restore-go\n", RESTORE_GO, 1), P_CACHE_RESTORE),
    ("a restore failing the job on a miss", lambda t: re.sub(r'(          restore-keys: "[^"\n]*"\n)', r'\1          fail-on-cache-miss: "true"\n', t, count=1), P_CACHE_RESTORE),
    ("a restore with an extra path", lambda t: t.replace("            ~/go/pkg/mod\n", "            ~/go/pkg/mod\n            ./node_modules\n", 1), P_CACHE_RESTORE),
    ("a restore key built on github.head_ref", lambda t: t.replace("${{ runner.os }}", "${{ github.head_ref }}", 1), P_CACHE_RESTORE),
    ("a restore key built on the pull request's head", lambda t: t.replace("${{ runner.os }}", "${{ github.event.pull_request.head.sha }}", 1), P_CACHE_RESTORE),
    ("a restore-keys prefix widened to anything", lambda t: re.sub(r'restore-keys: "[^"\n]*"', 'restore-keys: "go-"', t, count=1), P_CACHE_RESTORE),
    ("a restore under no condition", lambda t: t.replace(RESTORE_GO + "        id: restore-go\n        if: ", RESTORE_GO + "        id: restore-go\n        x-if: ", 1), P_CACHE_RESTORE),
    ("a restore moved after the toolchain", lambda t: t.replace(cache_block(t, RESTORE_GO), "", 1).replace(
        "      - if: steps.targets.outputs.filled == 'true'\n        name: Leave the harness",
        cache_block(t, RESTORE_GO) + "      - if: steps.targets.outputs.filled == 'true'\n        name: Leave the harness", 1), P_CACHE_RESTORE),
    ("the combined actions/cache in place of restore", lambda t: t.replace("actions/cache/restore@", "actions/cache@", 1), P_CACHE_RESTORE),
    ("the combined actions/cache in place of save", lambda t: t.replace("actions/cache/save@", "actions/cache@", 1), P_CACHE_SAVE),
    ("a restore pinned to another SHA", lambda t: t.replace("actions/cache/restore@" + CACHE_SHA, "actions/cache/restore@" + "a" * 40, 1), P_CACHE_RESTORE),
    ("a restore pinned by tag", lambda t: t.replace("actions/cache/restore@" + CACHE_SHA + " # " + CACHE_TAG, "actions/cache/restore@" + CACHE_TAG, 1), P_PINNED),
    ("a restore without its tag comment", lambda t: t.replace("actions/cache/restore@" + CACHE_SHA + " # " + CACHE_TAG, "actions/cache/restore@" + CACHE_SHA, 1), P_CACHE_PIN),
    ("a cache step in the harness job", cache_in(HARNESS_RUN), P_CACHE_ELSEWHERE),
    ("a cache step in the flake job", lambda t: t.replace(FLAKE_TAIL, cache_block(t, RESTORE_GO) + FLAKE_TAIL, 1), P_CACHE_ELSEWHERE),
    ("a cache step in the action pins job", cache_in("      - run: bash .github/scripts/verify-action-pins.test.sh\n"), P_CACHE_ELSEWHERE),
    ("permissions widened to actions: write", lambda t: t.replace("permissions:\n  contents: read\n", "permissions:\n  contents: read\n  actions: write\n", 1), P_PERMISSIONS),
)
for shape, (cfg, case_pins) in CACHE_CASES.items():
    for name, mutate, want in CACHE_MUTANTS:
        text = CACHE_TEXT[shape]
        out_text = mutate(text) if text else ""
        out = TMP / ("cache-m-%s.yml" % re.sub(r"\W+", "-", shape + " " + name))
        out.write_text(out_text)
        problems = gate_problems(out, case_pins, switches_of(cfg), project=cfg) if text else []
        check(out_text != text and any(want in pr for pr in problems),
              "gate.cache, %s, with %s, reports %r (%s)" % (shape, name, want, "; ".join(problems) or "passed"))
for shape in ("sharded", "shard profiles"):
    cfg, case_pins = CACHE_CASES[shape]
    text = CACHE_TEXT[shape]
    for name, old, new, want in (
            ("a restore reading the matrix in its path", "            ~/go/pkg/mod\n", "            ~/go/${{ matrix.shard }}\n", P_SHARD_IF),
            ("a save reading the npm restore's key", "steps.restore-go.", "steps.restore-npm.", P_CACHE_SAVE)):
        if name.startswith("a save"):
            at = text.index(SAVE_GO)
            out_text = text[:at] + text[at:].replace(old, new, 1)
        else:
            out_text = text.replace(old, new, 1)
        out = TMP / ("cache-ms-%s.yml" % re.sub(r"\W+", "-", shape + " " + name))
        out.write_text(out_text)
        problems = gate_problems(out, case_pins, switches_of(cfg), project=cfg)
        check(out_text != text and any(want in pr for pr in problems),
              "gate.cache, %s, with %s, reports %r (%s)" % (shape, name, want, "; ".join(problems) or "passed"))
# A key reading the shard without shards: the renderer refuses it; a hand-written one is refused here too.
cfg, case_pins = CACHE_CASES["unsharded"]
text = CACHE_TEXT["unsharded"].replace("go-${{ runner.os }}-", "go-${{ runner.os }}-${{ matrix.shard }}-")
out = TMP / "cache-unsharded-shard-key.yml"
out.write_text(text)
problems = gate_problems(out, case_pins, switches_of(cfg), project=cfg)
check(any(P_SHARD_IF in pr for pr in problems) and any(P_CACHE_RESTORE in pr for pr in problems),
      "gate.cache, unsharded, a key reading matrix.shard reports the matrix read and the restore (%s)" % ("; ".join(problems) or "passed"))
# Without gate.cache, nothing may follow the final run, cache or not (must remain allowed: the plain renders).
check(not gate_problems(mutant("no-cache-plain", "\n", "\n", 0)), "no gate.cache: the plain render passes (must remain allowed)")
problems = gate_problems(mutant("no-cache-after-final", GATE_TAIL, GATE_TAIL + "      - run: echo after\n"))
check(any(P_CACHE_SAVE in pr for pr in problems), "no gate.cache: a step after make all reports %r (%s)" % (P_CACHE_SAVE, "; ".join(problems) or "passed"))

print("gate.cache: every action of a cache render is pinned, its tag resolving to its SHA (verify-action-pins.sh, offline)")
PIN_VERIFIER = ROOT / ".github/scripts/verify-action-pins.sh"
pin_stub = TMP / "pin-resolver"
checkout_sha = re.search(r"actions/checkout@([0-9a-f]{40}) # (\S+)", GATE_TEXT)
node_sha = json.loads(NODE_FIXTURE.read_text())["toolchain"]["profiles"]["base"][0]
pin_stub.write_text("#!/usr/bin/env bash\ncase \"$1\" in\n"
                    "  repos/actions/cache/git/ref/tags/%s) echo \"commit %s\" ;;\n" % (CACHE_TAG, CACHE_SHA)
                    + "  repos/actions/checkout/git/ref/tags/%s) echo \"commit %s\" ;;\n" % (checkout_sha.group(2), checkout_sha.group(1))
                    + "  repos/actions/setup-node/git/ref/tags/%s) echo \"commit %s\" ;;\n" % (node_sha["tag"], node_sha["sha"])
                    + "  *) echo \"gh: Not Found (HTTP 404)\"; exit 1 ;;\nesac\n")
pin_stub.chmod(0o755)
def verify_pins(text, name):
    out = TMP / ("pins-%s.yml" % name)
    out.write_text(text)
    env = dict(os.environ, PIN_RESOLVER=str(pin_stub), PIN_PROJECT_JSON=str(TMP / "no-project.json"))
    return subprocess.run(["bash", str(PIN_VERIFIER), "--require-resolution", str(out)], env=env, capture_output=True, text=True)
for shape in ("unsharded", "sharded"):
    text = CACHE_TEXT[shape]
    res = verify_pins(text, shape)
    check(res.returncode == 0 and text.count("actions/cache/") > 0,
          "gate.cache, %s: verify-action-pins.sh --require-resolution passes the render (exit %d %s)" % (shape, res.returncode, res.stdout.strip()[-200:]))
    for name, old, new in (("restore pinned to another SHA", "actions/cache/restore@" + CACHE_SHA, "actions/cache/restore@" + "a" * 40),
                           ("save pinned by tag alone", "actions/cache/save@" + CACHE_SHA + " # " + CACHE_TAG, "actions/cache/save@" + CACHE_TAG)):
        res = verify_pins(text.replace(old, new, 1), re.sub(r"\W+", "-", shape + " " + name))
        check(res.returncode != 0, "gate.cache, %s: the verifier refuses a %s (exit %d)" % (shape, name, res.returncode))

print("gate.small_runs_on: the one-minute jobs on the small runner, every other job refused on it")
SMALL_JOBS = {"unsharded": ("decide", "action-pins", "tested-tree"), "sharded": ("decide", "action-pins", "tested-tree", "gate")}
SMALL_TEXT = {}
for shape, shards in (("unsharded", None), ("sharded", SHARDED["shards"])):
    cfg = json.loads(NODE_FIXTURE.read_text())
    small_sw = {SKIP_TESTED_TREE: True, SMALL_RUNS_ON: SMALL_RUNNER}
    cfg["gate"] = dict(small_sw)
    if shards:
        cfg["shards"] = shards
    path = TMP / ("small-%s.json" % shape)
    path.write_text(json.dumps(cfg))
    res, rendered = render("small-" + shape, path)
    pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
    problems = gate_problems(rendered, pins, small_sw) if res.returncode == 0 else [res.stderr.strip()]
    check(not problems, "small_runs_on, %s: the render passes the structural check (%s)" % (shape, "; ".join(problems) or "ok"))
    if res.returncode != 0:
        continue
    text = rendered.read_text()
    SMALL_TEXT[shape] = (text, pins, small_sw)
    on_small = {n for n, j in jobs_of(load(rendered)).items() if j.get("runs-on") == SMALL_RUNNER}
    check(on_small == set(SMALL_JOBS[shape]), "small_runs_on, %s: exactly %s are on %s (got %s)" % (shape, sorted(SMALL_JOBS[shape]), SMALL_RUNNER, sorted(on_small)))
    check(bool(gate_problems(rendered, pins, {SKIP_TESTED_TREE: True})),
          "small_runs_on, %s: the same file is refused for a project that does not ask for it" % shape)

def job_block(text, job):
    """(start, end) of a job's lines in a rendered gate.yml."""
    start = text.index("\n  %s:\n" % job) + 1
    nxt = re.search(r"\n  [a-z-]+:\n|\n# ", text[start + 1:])
    return start, (start + 1 + nxt.start()) if nxt else len(text)

def small_mutant(shape, name, job, old, new, switches=None):
    text, pins, sw = SMALL_TEXT[shape]
    start, end = job_block(text, job)
    block = text[start:end]
    assert old in block, (shape, name, job)
    out = TMP / ("small-mut-%s.yml" % re.sub(r"\W+", "-", shape + name))
    out.write_text(text[:start] + block.replace(old, new, 1) + text[end:])
    return gate_problems(out, pins, sw if switches is None else switches)

for shape in SMALL_TEXT:
    heavy = ("harness", "gate-shard" if shape == "sharded" else "gate", "flake-check")
    for job in heavy:
        check(bool(small_mutant(shape, "slim on " + job, job, "runs-on: ubuntu-latest", "runs-on: " + SMALL_RUNNER)),
              "small_runs_on, %s: the %s job on %s is refused" % (shape, job, SMALL_RUNNER))
    for job in SMALL_JOBS[shape]:
        check(bool(small_mutant(shape, "latest on " + job, job, "runs-on: " + SMALL_RUNNER, "runs-on: ubuntu-latest")),
              "small_runs_on, %s: the key set and the %s job still on ubuntu-latest is refused" % (shape, job))
    for job in ("action-pins",) + (("gate",) if shape == "sharded" else ()):
        check(bool(small_mutant(shape, "long " + job, job, "timeout-minutes: 10", "timeout-minutes: 16")),
              "small_runs_on, %s: the %s job with a timeout over 15 minutes is refused" % (shape, job))
        check(bool(small_mutant(shape, "no timeout " + job, job, "    timeout-minutes: 10\n", "")),
              "small_runs_on, %s: the %s job on the small runner with no timeout is refused" % (shape, job))
        check(not small_mutant(shape, "timeout 15 " + job, job, "timeout-minutes: 10", "timeout-minutes: 15"),
              "small_runs_on, %s: the %s job with a timeout of exactly 15 minutes remains allowed" % (shape, job))
    check(bool(small_mutant(shape, "slim without the key", "action-pins", "runs-on: " + SMALL_RUNNER, "runs-on: " + SMALL_RUNNER,
                            switches={SKIP_TESTED_TREE: True})),
          "small_runs_on, %s: a small runner with no key in project.json is refused" % shape)
    check(bool(small_mutant(shape, "foreign key", "action-pins", "runs-on: " + SMALL_RUNNER, "runs-on: " + SMALL_RUNNER,
                            switches={SKIP_TESTED_TREE: True, SMALL_RUNS_ON: "ubuntu-latest"})),
          "small_runs_on, %s: a key naming another runner is no ask for the small runner" % shape)

print("gate.timeouts: a timeout-minutes on the harness, the make all job and the action pins job, as the project sets it")
TIMEOUT_ASKED = {"harness": 40, "make_all": 90, "action_pins": 45}
TIMEOUT_SHAPES = (("unsharded", None, False, TIMEOUT_ASKED), ("sharded", SHARDED["shards"], False, TIMEOUT_ASKED),
                  ("sharded with the small runner", SHARDED["shards"], True, dict(TIMEOUT_ASKED, action_pins=12)))
TIMEOUT_TEXT = {}
for shape, shards, small, asked in TIMEOUT_SHAPES:
    cfg = json.loads(NODE_FIXTURE.read_text())
    sw = dict({SKIP_TESTED_TREE: True, TIMEOUTS: asked}, **({SMALL_RUNS_ON: SMALL_RUNNER} if small else {}))
    cfg["gate"] = dict(sw)
    if shards:
        cfg["shards"] = shards
    path = TMP / ("timeouts-%s.json" % re.sub(r"\W+", "-", shape))
    path.write_text(json.dumps(cfg))
    res, rendered = render("timeouts-" + re.sub(r"\W+", "-", shape), path)
    pins = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"]) for st in cfg["toolchain"]["profiles"]["base"] if "uses" in st}
    problems = gate_problems(rendered, pins, sw) if res.returncode == 0 else [res.stderr.strip()]
    check(not problems, "gate.timeouts, %s: the render passes the structural check (%s)" % (shape, "; ".join(problems) or "ok"))
    if res.returncode != 0:
        continue
    TIMEOUT_TEXT[shape] = (rendered.read_text(), pins, sw, "gate-shard" if shards else "gate")
    timed = {n: j.get("timeout-minutes") for n, j in jobs_of(load(rendered)).items() if "timeout-minutes" in j}
    leg = "gate-shard" if shards else "gate"
    want = {"decide": 5, "tested-tree": 5, "harness": 40, leg: 90, "action-pins": asked["action_pins"]}
    want.update({"gate": 10} if shards and small else {})
    check(timed == want, "gate.timeouts, %s: exactly %s carry a timeout-minutes (got %s)" % (shape, sorted(want.items()), sorted(timed.items())))

def timeout_mutant(shape, name, job, old, new, switches=None, keep_job_name=True):
    text, pins, sw, _ = TIMEOUT_TEXT[shape]
    start, end = job_block(text, job)
    block = text[start:end]
    assert old in block, (shape, name, job, old)
    out = TMP / ("timeouts-mut-%s.yml" % re.sub(r"\W+", "-", shape + name + job))
    out.write_text(text[:start] + block.replace(old, new, 1) + text[end:])
    return gate_problems(out, pins, sw if switches is None else switches)

for shape, text_info in TIMEOUT_TEXT.items():
    text, pins, sw, leg = text_info
    asked = sw[TIMEOUTS]
    for job, key in (("harness", "harness"), (leg, "make_all"), ("action-pins", "action_pins")):
        line = "timeout-minutes: %d" % asked[key]
        for label, new in (("a value over 360", "timeout-minutes: 361"), ("a string", 'timeout-minutes: "%d"' % asked[key]),
                           ("true", "timeout-minutes: true"), ("another value", "timeout-minutes: %d" % (asked[key] + 1)),
                           ("an expression", "timeout-minutes: ${{ matrix.shard && 5 || 60 }}")):
            check(bool(timeout_mutant(shape, label, job, line, new)), "gate.timeouts, %s: the %s job with %s is refused" % (shape, job, label))
        check(bool(timeout_mutant(shape, "missing", job, "    " + line + "\n", "")),
              "gate.timeouts, %s: the %s job without its timeout-minutes while the key is set is refused" % (shape, job))
        only_others = dict(sw, **{TIMEOUTS: {k: v for k, v in asked.items() if k != key}})
        if not (key == "action_pins" and sw.get(SMALL_RUNS_ON)):  # the small runner's own rule takes a timeout there
            check(bool(timeout_mutant(shape, "unnamed", job, line, line, switches=only_others)),
                  "gate.timeouts, %s: the %s job with a timeout-minutes its own key does not ask for is refused" % (shape, job))
    check(bool(timeout_mutant(shape, "absent key", "harness", "timeout-minutes: 40", "timeout-minutes: 40", switches=dict(sw, **{TIMEOUTS: {}}))),
          "gate.timeouts, %s: every timeout-minutes with no gate.timeouts key is refused" % shape)
    flake = "\n    name: flake check\n"
    check(bool(timeout_mutant(shape, "extra", "flake-check", flake, flake + "    timeout-minutes: 30\n")),
          "gate.timeouts, %s: a timeout-minutes of 30 on the flake-check job is refused" % shape)
    if leg == "gate-shard" and not sw.get(SMALL_RUNS_ON):  # the aggregator: no key names it, the small runner's rule is not in play
        check(bool(timeout_mutant(shape, "aggregator", "gate", "    name: make all\n", "    name: make all\n    timeout-minutes: 30\n")),
              "gate.timeouts, %s: a timeout-minutes on the shard aggregator, which no key names, is refused" % shape)
    for job in ("decide", "tested-tree"):
        check(bool(timeout_mutant(shape, "other", job, "    timeout-minutes: 5\n", "    timeout-minutes: 30\n")),
              "gate.timeouts, %s: a timeout-minutes of 30 on the %s job, which has its own 5, is refused" % (shape, job))
    for key, limit in (("harness", 360), ("make_all", 1)):
        job = "harness" if key == "harness" else leg
        check(not timeout_mutant(shape, "edge" + key, job, "timeout-minutes: %d" % asked[key], "timeout-minutes: %d" % limit,
                                 switches=dict(sw, **{TIMEOUTS: dict(asked, **{key: limit})})),
              "gate.timeouts, %s: the %s job at %d minutes with the key at %d remains allowed" % (shape, job, limit, limit))
    check(bool(timeout_mutant(shape, "over", "harness", "timeout-minutes: 40", "timeout-minutes: 361",
                              switches=dict(sw, **{TIMEOUTS: dict(asked, harness=361)}))),
          "gate.timeouts, %s: 361 minutes is refused even when the key says it" % shape)
small_shape = "sharded with the small runner"
check(bool(timeout_mutant(small_shape, "slim 16", "action-pins", "timeout-minutes: 12", "timeout-minutes: 16",
                          switches=dict(TIMEOUT_TEXT[small_shape][2], **{TIMEOUTS: dict(TIMEOUT_ASKED, action_pins=16)}))),
      "gate.timeouts, with the small runner: an action pins timeout of 16 is refused")
check(not timeout_mutant(small_shape, "slim 15", "action-pins", "timeout-minutes: 12", "timeout-minutes: 15",
                         switches=dict(TIMEOUT_TEXT[small_shape][2], **{TIMEOUTS: dict(TIMEOUT_ASKED, action_pins=15)})),
      "gate.timeouts, with the small runner: an action pins timeout of exactly 15 remains allowed")

print("release_tags: the push triggers, the tag readiness step, the tag verdict job and the branch-only cache save")
TAG_CONFIGS, TAG_PATH, TAG_TEXT, TAG_PINS = {}, {}, {}, {}
for shape in ("release-tags", "release-tags-push-off", "release-tags-shards"):
    config_path = ROOT / (".skeleton/render-fixtures/configs/%s.json" % shape)
    TAG_CONFIGS[shape] = json.loads(config_path.read_text())
    res, TAG_PATH[shape] = render("tag-" + shape, config_path)
    assert res.returncode == 0, res.stderr
    TAG_TEXT[shape] = TAG_PATH[shape].read_text()
    TAG_PINS[shape] = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"])
                       for st in TAG_CONFIGS[shape]["toolchain"]["profiles"]["base"] if "uses" in st}

def tag_problems(shape, switches=None, path=None):
    """gate_problems of a declaring render, under its own switches unless `switches` say another."""
    return gate_problems(path or TAG_PATH[shape], TAG_PINS[shape], switches or switches_of(TAG_CONFIGS[shape]),
                         project=TAG_CONFIGS[shape])

for shape in TAG_CONFIGS:
    problems = tag_problems(shape)
    check(not problems, "release_tags, %s: the render passes every structural check (%s)" % (shape, "; ".join(problems) or "ok"))

def tmutant(base_text, name, old, new, count=1):
    """mutant for a declaring render: `base_text` rewritten the way mutant rewrites GATE_TEXT."""
    assert old in base_text, name
    path = TMP / (re.sub(r"\W+", "-", name) + ".yml")
    path.write_text(base_text.replace(old, new, count))
    return path

def step_block(text, head):
    """One rendered step's lines, from its `head` line to the next line at the step column."""
    start = text.index(head)
    end = re.compile(r"^      \S", re.M).search(text, start + len(head))
    return text[start:end.start() if end else len(text)]

def tag_verdict_block(text):
    return text[text.index("  tag-verdict:\n"):]

def has(problems, want):
    return any(want in problem for problem in problems)

def tag_case(label, shape, old, new, wants, count=1, switches=None):
    problems = tag_problems(shape, switches, tmutant(TAG_TEXT[shape], "tag-%s-%s" % (shape, label), old, new, count))
    check(all(has(problems, want) for want in wants), "release_tags, %s: %s reports %s (%s)"
          % (shape, label, " and ".join(repr(w[:40]) for w in wants), "; ".join(problems) or "passed"))

RT, OFF, SH = "release-tags", "release-tags-push-off", "release-tags-shards"
TAG_UNDECLARED = {shape: dict(switches_of(cfg), **{RELEASE_TAGS: None}) for shape, cfg in TAG_CONFIGS.items()}
for shape in TAG_CONFIGS:
    problems = tag_problems(shape, TAG_UNDECLARED[shape])
    check(all(has(problems, want) for want in (P_TRIGGERS, P_JOBS, P_TAG_READY, P_CACHE_SAVE)),
          "release_tags, %s: the same file without the block reports the triggers, the jobs, the readiness step and the save (%s)"
          % (shape, "; ".join(problems) or "passed"))

declared = switches_of(TAG_CONFIGS[RT])
check(declared[RELEASE_TAGS] == {"kinds": ("production", "staging", "preprod"), SKIP_DEFAULT_BRANCH_PUSH: False, SKIP_PULL_REQUESTS: False},
      "release_tags, switches_of reads the declaration's kinds as listed")
check(switches_of({"release_tags": []})[RELEASE_TAGS] is None and switches_of({})[RELEASE_TAGS] is None,
      "release_tags, switches_of reads no block as None")
tag_case("production dropped from the kinds", RT, "", "", [P_TRIGGERS],
         switches=dict(declared, **{RELEASE_TAGS: {"kinds": ("staging", "preprod"), SKIP_DEFAULT_BRANCH_PUSH: False}}))
tag_case("skip_default_branch_push declared", RT, "", "", [P_TRIGGERS],
         switches=dict(declared, **{RELEASE_TAGS: dict(declared[RELEASE_TAGS], **{SKIP_DEFAULT_BRANCH_PUSH: True})}))
check(has(tag_problems(RT, dict(declared, **{RELEASE_TAGS: {"kinds": (), SKIP_DEFAULT_BRANCH_PUSH: False}})), P_TRIGGERS)
      and has(tag_problems(RT, dict(declared, **{RELEASE_TAGS: {"kinds": ("nightly",), SKIP_DEFAULT_BRANCH_PUSH: False}})), P_TRIGGERS),
      "release_tags, an empty or unknown kind list fails closed")
PRODUCTION_LINE = "      - '%s'\n" % TAG_PUSH_FILTERS["production"]
STAGING_LINE = "      - '%s'\n" % TAG_PUSH_FILTERS["staging"]
PREPROD_LINE = "      - '%s'\n" % TAG_PUSH_FILTERS["preprod"]
tag_case("the production filter added for an undeclared kind", OFF, STAGING_LINE, STAGING_LINE + PRODUCTION_LINE, [P_TRIGGERS])
tag_case("the preprod filter dropped", RT, PREPROD_LINE, "", [P_TRIGGERS])
tag_case("two filters swapped out of KINDS order", RT, STAGING_LINE + PREPROD_LINE, PREPROD_LINE + STAGING_LINE, [P_TRIGGERS])
tag_case("branches: [main] removed", RT, "    branches: [main]\n", "", [P_TRIGGERS])
tag_case("branches: [main] in place of the skip comment", OFF,
         "    # release_tags.skip_default_branch_push: no run on a push of main.\n", "    branches: [main]\n", [P_TRIGGERS])

READY_HEAD = "      - if: github.ref_type == 'tag' && steps.targets.outputs.filled != 'true'\n"
for shape in (RT, SH):
    ready = step_block(TAG_TEXT[shape], READY_HEAD)
    tag_case("the readiness step deleted", shape, ready, "", [P_TAG_READY])
moved = TAG_TEXT[RT].replace(step_block(TAG_TEXT[RT], READY_HEAD), "")
moved = moved.replace('      - name: "Set up Node"\n', step_block(TAG_TEXT[RT], READY_HEAD) + '      - name: "Set up Node"\n', 1)
moved_path = TMP / "tag-moved-ready.yml"
moved_path.write_text(moved)
check(has(tag_problems(RT, path=moved_path), P_TAG_READY), "release_tags, release-tags: the readiness step moved after the restores reports the readiness step")
tag_case("the readiness if reduced to the filled test", RT, READY_HEAD, "      - if: steps.targets.outputs.filled != 'true'\n", [P_TAG_READY])
tag_case("the readiness step given continue-on-error", RT, '        name: "A release tag runs the whole gate"\n',
         '        name: "A release tag runs the whole gate"\n        continue-on-error: true\n', [P_TAG_READY])

tag_case("the tag verdict job deleted", RT, tag_verdict_block(TAG_TEXT[RT]), "", [P_JOBS])
for shape in (RT, SH):
    block = tag_verdict_block(TAG_TEXT[shape])
    flake_head = "  # The tests a pull request adds or changes"
    first = TAG_TEXT[shape].replace(block, "").replace(flake_head, block + "\n" + flake_head, 1)
    path = TMP / ("tag-verdict-first-%s.yml" % shape)
    path.write_text(first)
    check(has(tag_problems(shape, path=path), P_TAG_VERDICT), "release_tags, %s: the tag verdict block moved before flake-check reports the verdict job" % shape)
VERDICT_IF = "    if: ${{ always() && github.ref_type == 'tag' }}\n"
VERDICT_ENV_END = "          TAG_PINS: ${{ needs.action-pins.result }}\n"
for label, old, new, wants in (
        ("an always() if", VERDICT_IF, "    if: ${{ always() }}\n", [P_TAG_VERDICT]),
        ("a tag-only if without always()", VERDICT_IF, "    if: ${{ github.ref_type == 'tag' }}\n", [P_TAG_VERDICT]),
        ("needs harness and gate alone", "    needs: [harness, gate, action-pins]\n", "    needs: [harness, gate]\n", [P_TAG_VERDICT]),
        ("a permissions block", "    timeout-minutes: 10\n", "    timeout-minutes: 10\n    permissions:\n      contents: read\n", [P_TAG_VERDICT]),
        ("a secret in the ci-tag env", VERDICT_ENV_END, VERDICT_ENV_END + "          X: ${{ secrets.SOME_PAT }}\n", [P_SECRET, P_TAG_VERDICT]),
        ("the token in the ci-tag env", VERDICT_ENV_END, VERDICT_ENV_END + "          GH_TOKEN: ${{ github.token }}\n", [P_HOLDER]),
        ("continue-on-error on the job", "    timeout-minutes: 10\n", "    timeout-minutes: 10\n    continue-on-error: true\n", [P_TAG_VERDICT])):
    tag_case(label, RT, old, new, wants)
tag_case("the verdict's if without always() in the shards render", SH, VERDICT_IF, "    if: ${{ github.ref_type == 'tag' }}\n", [P_TAG_VERDICT])
tag_case("needs harness and gate alone in the shards render", SH, "    needs: [harness, gate, action-pins]\n", "    needs: [harness, gate]\n", [P_TAG_VERDICT])

SAVE_IF = " && github.ref_type == 'branch'"
for shape in (RT, SH):
    tag_case("the branch term stripped from the save if", shape, SAVE_IF, "", [P_CACHE_SAVE])
npm_save = step_block(TAG_TEXT[RT], '      - name: "Save the npm cache"\n')
make_all_step = "      - if: steps.targets.outputs.filled == 'true'\n        run: make all\n"
tag_case("a save copied in beside a push-off restore", OFF, make_all_step, make_all_step + npm_save, [P_CACHE_SAVE])
check("tag verdict" not in REQUIRED_NAMES and "tag-verdict" not in REQUIRED_JOBS, "release_tags, the tag verdict is never a name a branch protection requires")

# The tags-only mode (release_tags.skip_pull_requests): gate.yml holds the tag push alone and no flake check.
TO, TOS = "release-tags-tags-only", "release-tags-tags-only-shards"
TO_CONFIGS, TO_PATH, TO_TEXT, TO_PINS = {}, {}, {}, {}
for shape in (TO, TOS):
    config_path = ROOT / (".skeleton/render-fixtures/configs/%s.json" % shape)
    TO_CONFIGS[shape] = json.loads(config_path.read_text())
    res, TO_PATH[shape] = render("to-" + shape, config_path)
    assert res.returncode == 0, res.stderr
    TO_TEXT[shape] = TO_PATH[shape].read_text()
    TO_PINS[shape] = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"])
                      for st in TO_CONFIGS[shape]["toolchain"]["profiles"]["base"] if "uses" in st}

def to_problems(shape, switches=None, path=None):
    return gate_problems(path or TO_PATH[shape], TO_PINS[shape], switches or switches_of(TO_CONFIGS[shape]), project=TO_CONFIGS[shape])

def to_case(label, shape, old, new, wants, switches=None):
    problems = to_problems(shape, switches, tmutant(TO_TEXT[shape], "to-%s-%s" % (shape, label), old, new))
    check(all(has(problems, want) for want in wants), "tags-only, %s: %s reports %s (%s)"
          % (shape, label, " and ".join(repr(w[:40]) for w in wants), "; ".join(problems) or "passed"))

for shape in (TO, TOS):
    problems = to_problems(shape)
    check(not problems, "tags-only, %s: the render passes every structural check, triggers exactly {push} (%s)" % (shape, "; ".join(problems) or "ok"))
    check(switches_of(TO_CONFIGS[shape])[RELEASE_TAGS][SKIP_PULL_REQUESTS] is True, "tags-only, %s: switches_of reads skip_pull_requests true" % shape)
    declared_to = switches_of(TO_CONFIGS[shape])[RELEASE_TAGS]
    absent = {k: v for k, v in declared_to.items() if k != SKIP_PULL_REQUESTS}
    explicit_false = dict(declared_to, **{SKIP_PULL_REQUESTS: False})
    for label, block in (("the key absent", absent), ("an explicit false", explicit_false)):
        problems = to_problems(shape, dict(switches_of(TO_CONFIGS[shape]), **{RELEASE_TAGS: block}))
        check(has(problems, P_TRIGGERS) and has(problems, P_JOBS),
              "tags-only, %s: the same render under %s, no pull_request trigger, reports the triggers and the jobs (%s)" % (shape, label, "; ".join(problems) or "passed"))
    to_case("a bare pull_request trigger added", shape, "on:\n", "on:\n  pull_request:\n", [P_TRIGGERS])
    to_case("a pull_request trigger with types added", shape, "on:\n", "on:\n  pull_request:\n    types: [opened]\n", [P_TRIGGERS])
    to_case("flake-check added back", shape, "\n  action-pins:\n",
            "\n  flake-check:\n    name: flake check\n    runs-on: %s\n    steps:\n      - run: echo x\n\n  action-pins:\n"
            % TO_CONFIGS[shape].get("runs_on", "ubuntu-latest"), [P_JOBS])
# release_tags with gate.small_runs_on: `tag verdict` (a checkout and one script) may take the small runner beside the
# existing small jobs, and no heavier job may; the fixtures are the tags-only ones plus the key.
TS_SHAPES = {TO + "-small": ("tag-verdict", "action-pins"), TOS + "-small": ("tag-verdict", "action-pins", "gate")}
TS_CONFIGS, TS_PATH, TS_TEXT, TS_PINS = {}, {}, {}, {}
for shape in TS_SHAPES:
    config_path = ROOT / (".skeleton/render-fixtures/configs/%s.json" % shape)
    TS_CONFIGS[shape] = json.loads(config_path.read_text())
    res, TS_PATH[shape] = render("ts-" + shape, config_path)
    assert res.returncode == 0, res.stderr
    TS_TEXT[shape] = TS_PATH[shape].read_text()
    TS_PINS[shape] = {(str(st["uses"]).lower(), st["sha"]): str(st["tag"])
                      for st in TS_CONFIGS[shape]["toolchain"]["profiles"]["base"] if "uses" in st}

def ts_problems(shape, switches=None, path=None):
    return gate_problems(path or TS_PATH[shape], TS_PINS[shape], switches or switches_of(TS_CONFIGS[shape]), project=TS_CONFIGS[shape])

def ts_mutant(shape, name, job, old, new, switches=None):
    text = TS_TEXT[shape]
    start, end = job_block(text, job)
    block = text[start:end]
    assert old in block, (shape, name, job)
    out = TMP / ("ts-mut-%s.yml" % re.sub(r"\W+", "-", shape + name))
    out.write_text(text[:start] + block.replace(old, new, 1) + text[end:])
    return ts_problems(shape, switches, out)

for shape, small_jobs in TS_SHAPES.items():
    problems = ts_problems(shape)
    check(not problems, "release_tags with small_runs_on, %s: the render passes every structural check (%s)" % (shape, "; ".join(problems) or "ok"))
    on_small = {n for n, j in jobs_of(load(TS_PATH[shape])).items() if j.get("runs-on") == SMALL_RUNNER}
    check(on_small == set(small_jobs), "release_tags with small_runs_on, %s: exactly %s are on %s (got %s)" % (shape, sorted(small_jobs), SMALL_RUNNER, sorted(on_small)))
    heavy_leg = "gate-shard" if shape.startswith(TOS) else "gate"
    for job in ("harness", heavy_leg):
        check(bool(ts_mutant(shape, "slim on " + job, job, "runs-on: " + TS_CONFIGS[shape].get("runs_on", "ubuntu-latest"), "runs-on: " + SMALL_RUNNER)),
              "release_tags with small_runs_on, %s: the %s job on %s is refused" % (shape, job, SMALL_RUNNER))
    check(bool(ts_mutant(shape, "verdict on a foreign label", "tag-verdict", "runs-on: " + SMALL_RUNNER, "runs-on: ubuntu-22.04")),
          "release_tags with small_runs_on, %s: tag-verdict on a label that is neither runs_on nor the small runner is refused" % shape)
    check(bool(ts_mutant(shape, "verdict on runs_on", "tag-verdict", "runs-on: " + SMALL_RUNNER, "runs-on: " + TS_CONFIGS[shape].get("runs_on", "ubuntu-latest"))),
          "release_tags with small_runs_on, %s: the key set and tag-verdict still on runs_on is refused" % shape)
    check(bool(ts_mutant(shape, "verdict without timeout", "tag-verdict", "    timeout-minutes: 10\n", "")),
          "release_tags with small_runs_on, %s: tag-verdict on the small runner with no timeout is refused" % shape)
    check(bool(ts_problems(shape, dict(switches_of(TS_CONFIGS[shape]), **{SMALL_RUNS_ON: None}))),
          "release_tags with small_runs_on, %s: the same file for a project that does not ask for the small runner is refused" % shape)
# Without the key tag-verdict stays on runs_on and passes (must remain allowed; the tags-only checks above).
# gate.yml without the mode: flake-check is still a job of the gate (must remain allowed).
check(not tag_problems("release-tags-push-off"), "tags-only, the push-off render still passes with its pull_request trigger and flake-check (must remain allowed)")

# The tags-only coupling: the mode removes every pull request run, so each way of posting the merge lock's status must
# exist. Each check runs on the real tree and on a temporary copy missing its producer, where it must fail.
def lock_line(local_gate_text):
    """local-gate check, outside Actions, in a temporary repository holding the tags-only fixture's project.json."""
    repo = Path(tempfile.mkdtemp(dir=TMP))
    for sub in (".skeleton", ".github/scripts"):
        (repo / sub).mkdir(parents=True)
    subprocess.run(["git", "init", "-q", str(repo)], check=True, capture_output=True)
    shutil.copy(ROOT / (".skeleton/render-fixtures/configs/%s.json" % TO), repo / ".skeleton/project.json")
    for src in [ROOT / ".skeleton/render"] + sorted((ROOT / ".skeleton").glob("render_*.py")):
        shutil.copy(src, repo / ".skeleton" / src.name)
    (repo / ".github/scripts/local-gate").write_text(local_gate_text)
    env = {k: v for k, v in os.environ.items() if k != "GITHUB_ACTIONS"}
    ran = subprocess.run(["bash", ".github/scripts/local-gate", "check"], cwd=repo, env=env, capture_output=True, text=True)
    return ran.stdout

LOCAL_GATE_TEXT = (ROOT / ".github/scripts/local-gate").read_text()
LOCK_SWITCH = "release_tags.skip_pull_requests"
TAGS_ONLY_SWITCH_LINE = "TAGS_ONLY_SWITCH=" + LOCK_SWITCH + "\n"
assert TAGS_ONLY_SWITCH_LINE in LOCAL_GATE_TEXT, "local-gate no longer defines TAGS_ONLY_SWITCH"
check(LOCK_SWITCH in lock_line(LOCAL_GATE_TEXT), "the tags-only coupling, local producer: local-gate check prints a line naming release_tags.skip_pull_requests in the tags-only fixture")
check(LOCK_SWITCH not in lock_line(LOCAL_GATE_TEXT.replace(TAGS_ONLY_SWITCH_LINE, "TAGS_ONLY_SWITCH=\n")),
      "the tags-only coupling, local producer: a local-gate without the token prints no such line, so the check fails (must fail)")

ON_DEMAND_TEMPLATE = ".skeleton/templates/.github/workflows/gate-on-demand.yml"
ON_DEMAND_SCRIPT = ".github/scripts/gate-on-demand"
ON_DEMAND_MANIFEST = re.compile(r"^rendered \.github/workflows/gate-on-demand\.yml$", re.M)
def on_demand_ready(root):
    root = Path(root)
    manifest = root / ".skeleton/manifest"
    script = root / ON_DEMAND_SCRIPT
    return ((root / ON_DEMAND_TEMPLATE).is_file() and manifest.is_file() and bool(ON_DEMAND_MANIFEST.search(manifest.read_text()))
            and script.is_file() and os.access(script, os.X_OK))

def producer_copy(name, skip=()):
    """A temporary root holding the files the coupling checks read, minus those named in `skip`."""
    copy = TMP / ("coupling-" + name)
    for rel in (ON_DEMAND_TEMPLATE, ON_DEMAND_SCRIPT, ".skeleton/manifest", ".claude/skills/land/SKILL.md", ".agents/skills/land/SKILL.md"):
        if rel not in skip and (ROOT / rel).exists():
            (copy / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / rel, copy / rel)
    return copy

check(on_demand_ready(ROOT), "the tags-only coupling, on-demand producer: gate-on-demand.yml exists, the manifest lists it as rendered, and gate-on-demand is executable")
check(not on_demand_ready(producer_copy("no-template", skip=(ON_DEMAND_TEMPLATE,))), "the tags-only coupling, on-demand producer: without the template the check fails (must fail)")
check(not on_demand_ready(producer_copy("no-manifest-line", skip=(".skeleton/manifest",))), "the tags-only coupling, on-demand producer: without the manifest the check fails (must fail)")
unlisted = producer_copy("unlisted")
(unlisted / ".skeleton/manifest").write_text(ON_DEMAND_MANIFEST.sub("", (ROOT / ".skeleton/manifest").read_text()))
check(not on_demand_ready(unlisted), "the tags-only coupling, on-demand producer: with the manifest line removed the check fails (must fail)")
not_executable = producer_copy("not-executable")
os.chmod(not_executable / ON_DEMAND_SCRIPT, 0o644)
check(not on_demand_ready(not_executable), "the tags-only coupling, on-demand producer: with the script not executable the check fails (must fail)")

LAND_SKILLS = (".claude/skills/land/SKILL.md", ".agents/skills/land/SKILL.md")
def module_on(root, slug):
    """Whether `slug` is on in the project at `root`, asked the way skeleton.mk asks: `.skeleton/features selected`.
    No features CLI is every module on; a CLI that fails to answer counts as on, so a missing file stays a failure."""
    cli = Path(root) / ".skeleton/features"
    if not cli.is_file():
        return True
    ran = subprocess.run(["python3", "-I", str(cli), "selected"], cwd=root, capture_output=True, text=True)
    return ran.returncode != 0 or slug in ran.stdout.split()

def lands_hold_switch(root):
    if not module_on(root, "pipeline"):
        return True
    return all(LOCK_SWITCH in (Path(root) / rel).read_text() for rel in LAND_SKILLS if (Path(root) / rel).is_file()) \
        and all((Path(root) / rel).is_file() for rel in LAND_SKILLS)
def module_tree(name, pipeline):
    """A temporary project whose features block answers `pipeline` on or off (every other module off, so the block is valid), no land skill."""
    tree = TMP / ("modules-" + name)
    (tree / ".skeleton").mkdir(parents=True)
    for src in [ROOT / ".skeleton/features", ROOT / ".skeleton/catalogue.json", ROOT / ".skeleton/render"] + sorted((ROOT / ".skeleton").glob("render_*.py")):
        shutil.copy2(src, tree / ".skeleton" / src.name)
    answers = {"conventions": {"on": True, "rev": 1}}
    if pipeline:
        answers["pipeline"] = {"on": True, "rev": 2}
    (tree / ".skeleton/project.json").write_text(json.dumps({"version": 3, "toolchain": {"profiles": {"base": []}}, "features": answers}))
    return tree

if module_on(ROOT, "pipeline"):
    check(lands_hold_switch(ROOT), "the tags-only coupling, land skills: both land SKILL.md files hold release_tags.skip_pull_requests")
    for rel in LAND_SKILLS:
        without = producer_copy("land-" + rel.split("/")[0].strip("."))
        (without / rel).write_text((ROOT / rel).read_text().replace(LOCK_SWITCH, "the switch"))
        check(not lands_hold_switch(without), "the tags-only coupling, land skills: %s without the key fails the check (must fail)" % rel)
else:
    print("  skip the tags-only coupling, land skills: module `pipeline` is deselected here, so the land skills are withheld and nothing is read")
# Whatever this project runs, the rule itself is pinned on temporary trees: off needs no land skill, on needs both.
check(module_on(module_tree("off", False), "pipeline") is False and module_on(module_tree("on", True), "pipeline") is True,
      "the tags-only coupling, land skills: module_on reads the features block of the tree it is given")
check(lands_hold_switch(module_tree("off-no-land", False)), "the tags-only coupling, land skills: with `pipeline` off and no land skill the check passes (must remain allowed)")
on_one_missing = module_tree("on-one-missing", True)
(on_one_missing / LAND_SKILLS[0]).parent.mkdir(parents=True)
(on_one_missing / LAND_SKILLS[0]).write_text(LOCK_SWITCH)
check(not lands_hold_switch(on_one_missing), "the tags-only coupling, land skills: with `pipeline` on and a land skill missing the check fails (must fail)")

TAG_TREE = TMP / "tag-tree"
(TAG_TREE / ".skeleton").mkdir(parents=True)
(TAG_TREE / ".skeleton/project.json").write_text(json.dumps({
    "version": 3, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make install"]}]}},
    "shards": [{"name": "web", "targets": ["lint", "types"]}, {"name": "api", "targets": ["coverage"]}],
    "gate": {SKIP_DRAFT: True, ROUTE_HARNESS: True, SKIP_WHEN_ATTESTED: True,
             CACHE: [{"name": "go", "paths": ["~/go/pkg/mod"], "key": "go-{os}-{shard}-{hash:**/go.sum}"}]},
    RELEASE_TAGS: {"workflow": ".github/workflows/gate.yml", "kinds": ["staging", "production"], "required_jobs": ["tag verdict"]}}))
res, tag_tree_gate = render("tag-tree", TAG_TREE / ".skeleton/project.json")
tree_problems = (gate_problems(tag_tree_gate, switches=project_switches(TAG_TREE), project=project_toolchain(TAG_TREE))
                 if res.returncode == 0 else [res.stderr.strip()])
check(not tree_problems, "release_tags, a declaring project's real file passes the checks the real-file path runs (%s)" % ("; ".join(tree_problems) or "ok"))

print("\n  %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
