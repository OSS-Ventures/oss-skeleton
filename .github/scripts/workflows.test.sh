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
UNSHARDED_JOBS = {"harness", "gate", "action-pins", "flake-check"}
SHARDED_JOBS = {"harness", "gate-shard", "gate", "action-pins", "flake-check"}
# The flake check: pull requests only, never required, one job whatever the shards (no matrix, no needs),
# no token, the changed tests re-run last under its own readiness step (docs/pipeline.md § Gate).
FLAKE_JOB_KEYS = {"name", "if", "runs-on", "steps", "timeout-minutes"}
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
DRAFT_AGGREGATE_SCRIPT = '''
if [ "$SHARDS_RESULT" = skipped ] && [ "$DRAFT_PULL_REQUEST" = true ]; then
  echo "gate-shard skipped on a draft pull request: it runs once the pull request is ready for review"
  exit 0
fi''' + AGGREGATE_SCRIPT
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
P_CACHE_RESTORE = "the make all job does not restore exactly gate.cache's entries right after its readiness step"
P_CACHE_SAVE = "the make all job does not end with exactly gate.cache's saves, after its final run, on a push alone"
P_CACHE_ELSEWHERE = "a job other than the make all job holds a cache step"
P_CACHE_PIN = "a gate.cache step is not pinned to actions/cache at %s with its # %s comment" % (CACHE_SHA, CACHE_TAG)
CACHE_INPUTS = ("cache", "cache-dependency-path")
# action -> (input turning its default cache off, first major whose default is on; None: every one)
DEFAULT_CACHES = {"actions/setup-go": ("cache", None), "actions/setup-node": ("package-manager-cache", 5),
                  "astral-sh/setup-uv": ("enable-cache", None)}

def load(path):
    return yaml.safe_load(Path(path).read_text()) or {}

def switches_of(data):
    """The `gate` switches of a parsed project.json; each False or empty when absent (render validates the rest)."""
    block = (data if isinstance(data, dict) else {}).get("gate") or {}
    globs, cache = block.get(SKIP_PATHS), block.get(CACHE)
    return dict({key: block.get(key) is True for key in (CANCEL_SUPERSEDED, SKIP_DRAFT)},
                **{SKIP_PATHS: tuple(globs) if isinstance(globs, list) else (),
                   CACHE: tuple(cache) if isinstance(cache, list) else ()})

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

def cache_steps_for(cache, condition):
    """(restores, saves): the steps gate.cache's entries render to under the make all job's `condition`."""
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
        saves.append({"name": "Save the %s cache" % entry.get("name"), "if": condition + CACHE_SAVE_IF,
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

def gate_problems(path, pin_tags=None, switches=None, project=None):
    """Every way the gate workflow at `path` breaks its structural contract; [] when none. `switches` are the
    project's `gate` switches (project_switches), all off when not given; with `project` (project_toolchain),
    each leg's toolchain is also compared with what its shard's profile renders to."""
    pin_tags = pin_tags or {}
    switches = switches or {}
    cancel, draft = bool(switches.get(CANCEL_SUPERSEDED)), bool(switches.get(SKIP_DRAFT))
    globs = tuple(switches.get(SKIP_PATHS) or ())
    ready_if = SKIP_READY_IF if globs else READY_IF
    restores, saves = cache_steps_for(tuple(switches.get(CACHE) or ()), ready_if)
    cache_steps = restores + saves
    wf, bad = load(path), []
    jobs = jobs_of(wf)
    on = wf.get("on", wf.get(True)) or {}
    if not (isinstance(on, dict) and set(on) == {"pull_request", "push"} and on.get("push") == {"branches": ["main"]}):
        bad.append("triggers are not exactly pull_request and push to main")
    elif on.get("pull_request") != (DRAFT_TYPES if draft else None):
        bad.append("the pull_request trigger is not exactly what gate.skip_draft_gate asks for")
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
    # The one job-level `if` the jobs that run `make all` may carry, and only when the project asked for it;
    # the aggregator keeps its always() (shard_problems), and the harness job takes the same one under the same
    # switch, or none (harness_problems): each is pinned to the switch, so neither skips on a draft without the other.
    if (jobs.get(leg_name) or {}).get("if", None) != (DRAFT_SKIP_IF if draft else None):
        bad.append("the make all job (each gate-shard leg) carries a job-level if other than what gate.skip_draft_gate asks for")
    if "if" in (jobs.get("action-pins") or {}):
        bad.append("the action pins job carries a job-level if")
    widened = [n for n, j in jobs.items() if "permissions" in (j or {})]
    if wf.get("permissions") != {"contents": "read"} or any(
            n != leg_name or jobs[n]["permissions"] != PACKAGES_PERMISSIONS for n in widened):
        bad.append("permissions are not contents: read, or a job widens them")
    if set(jobs) not in (UNSHARDED_JOBS, SHARDED_JOBS):
        bad.append("jobs are not exactly harness, gate, action-pins and flake-check, or harness, gate-shard, gate, action-pins and flake-check")
    labels = {str((j or {}).get("runs-on")) for j in jobs.values()}
    if len(labels) != 1 or not labels <= RUNNERS:
        bad.append("the jobs do not all run on one GitHub-hosted runner label of ubuntu-latest, ubuntu-24.04, ubuntu-22.04 and ubuntu-24.04-arm")
    if not secret_names(wf) <= {"GITHUB_TOKEN"}:
        bad.append("a secret other than GITHUB_TOKEN is referenced")
    holders = [(n, s) for n, j in jobs.items() for s in steps(j)
               if secret_names(s) or holds_token(s)]
    verifiers = [h for h in holders if h[0] == "action-pins"]
    packages = [h for h in holders if h[0] != "action-pins"]
    if not (len(verifiers) == 1
            and norm(verifiers[0][1].get("run", "")) == READ_VERIFIER
            and set(verifiers[0][1]) == {"run", "env"}
            and verifiers[0][1].get("env") == {"GH_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}
            and len(packages) <= 1):
        bad.append("the token is not held by exactly the action-pin verifier step")
    bad.extend(packages_problems(jobs, leg_name, [s for _, s in packages], ready_if))
    scopes = [{k: v for k, v in j.items() if k != "steps"} for j in jobs.values()] + [{k: v for k, v in wf.items() if k != "jobs"}]
    if any(secret_names(s) or holds_token(s) for s in scopes):
        bad.append("the token is set at job or workflow scope")
    pip = [s for s in every if re.search(r"(?:-m\s*|(?<![\w-]))pip3?(?![\w-])", str(s.get("run", "")))]
    if not pip or any(norm(s.get("working-directory", "")) != "${{ runner.temp }}" for s in pip):
        bad.append("a pip install does not run from runner.temp")
    bad.extend(harness_problems(jobs.get("harness"), draft))
    bad.extend(hand_off_problems(wf, jobs))
    leg = jobs.get("gate-shard" if sharded else "gate")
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
    bad.extend(skip_problems(jobs, leg_name, globs, cache_steps))
    bad.extend(leg_problems(jobs, leg_name, ready_if, project, cache_steps))
    bad.extend(cache_problems(jobs, leg_name, restores, saves, Path(path).read_text()))
    for st in gate_steps:
        why = None if st in cache_steps else step_cache(st, pin_tags)
        if why:
            bad.append("the gate job caches (%s)" % why)
    if sharded:
        bad.extend(shard_problems(jobs["gate-shard"], jobs.get("gate"), gate_steps, runs, full, draft))
    bad.extend(flake_problems(jobs.get("flake-check"), pin_tags))
    return bad

def cache_problems(jobs, leg_name, restores, saves, text):
    """gate.cache: the make all job (each leg) holds exactly its restores, right after `targets`, and ends with
    exactly its saves, right after the final run; no other job holds a cache step; every one is pinned with its
    tag comment. Without entries, none of it, and nothing runs after the final run."""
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
    if final is None or leg[final + 1:] != saves:
        bad.append(P_CACHE_SAVE)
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

def flake_problems(job, pin_tags):
    """The flake check job: named `flake check`, on pull requests only, never more than one run (no
    strategy, no needs: an allowlist of keys), a checkout of depth 2 so HEAD^1 is the base, no token,
    no cache, and `make flake-check` last, under the readiness condition `make -s flake-ready` sets."""
    if not isinstance(job, dict):
        return []  # its absence is the job set's problem
    bad = []
    if not set(job) <= FLAKE_JOB_KEYS or job.get("name") != "flake check" or job.get("if") != FLAKE_IF:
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

def harness_problems(job, draft=False):
    """The required `make harness` job always runs it: gate.yml's make all job hands the harness to it
    (SKELETON_HARNESS_JOB), so nothing may let this job report green without running every step. The one
    exception is gate.skip_draft_gate's: the make all job's own draft `if`, exactly, so on a draft the two skip
    together for the same cause and both run again at ready_for_review, leaving no suite unrun."""
    bad = []
    # Allowlisted, never denylisted: a job-level if, needs or continue-on-error lets the job report green
    # without running its steps.
    allowed = HARNESS_JOB_KEYS | ({"if"} if draft else set())
    if not isinstance(job, dict) or not set(job) <= allowed:
        bad.append("the harness job carries a key beyond %s" % ", ".join(sorted(allowed)))
    elif draft and job.get("if") != DRAFT_SKIP_IF:
        bad.append(P_HARNESS_IF)
    if not any(norm(s.get("run", "")) == "make harness" and not {"if", "continue-on-error"} & set(s) for s in steps(job)):
        bad.append("the harness job has no step running exactly `make harness`")
    return bad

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

def shard_problems(leg, aggregate, leg_steps, runs, full, draft=False):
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
    if not (isinstance(aggregate, dict) and aggregate.get("name") == "make all" and aggregate.get("needs") == "gate-shard"
            and aggregate.get("if") == "${{ always() }}"):
        bad.append("the gate aggregator is not named make all, needing gate-shard, under if: ${{ always() }}")
    agg_run = norm(agg_steps[0].get("run", "")) if agg_steps else ""
    want_env, want_run = (DRAFT_AGGREGATE_ENV, DRAFT_AGGREGATE_SCRIPT) if draft else (AGGREGATE_ENV, AGGREGATE_SCRIPT)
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
P_CONCURRENCY = "declares a concurrency group"
P_CHECKOUT = "a checkout persists credentials"
P_PINNED = "an action is not pinned to a commit SHA"
P_PERMISSIONS = "permissions are not contents: read, or a job widens them"
P_JOBS = "jobs are not exactly harness, gate, action-pins and flake-check, or harness, gate-shard, gate, action-pins and flake-check"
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
P_HARNESS_IF = "the harness job does not carry exactly the make all job's draft if gate.skip_draft_gate asks for"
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
check(not gate_problems(mutant("harness-timeout", "    name: make harness\n", "    name: make harness\n    timeout-minutes: 30\n")),
      "a harness job with a timeout-minutes passes")
check(not gate_problems(mutant("flake-timeout", FLAKE_HEAD, FLAKE_HEAD + "    timeout-minutes: 30\n")),
      "a flake check job with a timeout-minutes passes")
check(FLAKE_PACKAGES_SKIP not in GATE_TEXT and FLAKE_PACKAGES_SKIP not in GATE.read_text(),
      "no packages_token: the flake check's readiness carries no skip, so it runs (must remain allowed)")
check("flake check" not in REQUIRED_NAMES and "flake-check" not in REQUIRED_JOBS,
      "the flake check is never a name a branch protection requires")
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
    # The nested run is also a project with `shards`, whose gate.yml no unsharded mutant anchor matches.
    tree = TMP / "sharded-tree"
    for part in (".github", ".skeleton"):
        shutil.copytree(ROOT / part, tree / part, symlinks=True)
    # …with both gate switches on and a shard's profile, so its real-file check reads them off its own project.json.
    (tree / ".skeleton/project.json").write_text(json.dumps({"version": 3, "toolchain": {"profiles": {"base": [],
        "tools": [{"name": "Install shard tools", "run": ["make tools"]}]}},
        "shards": [{"name": "a", "targets": ["harness-linux", "lint"], "profile": "tools"}, {"name": "b", "targets": ["types", "coverage", "iac"]}],
        "gate": {CANCEL_SUPERSEDED: True, SKIP_DRAFT: True, SKIP_PATHS: ["docs/**", "README.md"],
                 CACHE: [{"name": "go", "paths": ["~/go/pkg/mod"], "key": "go-{os}-{shard}-{hash:**/go.sum}"}]}}))
    res = subprocess.run([str(tree / ".skeleton/render"), "--template-dir", str(tree / ".skeleton/templates"),
                          "--config", str(tree / ".skeleton/project.json"), "--output-dir", str(tree)], capture_output=True, text=True)
    assert res.returncode == 0, res.stderr
    nested = subprocess.run(["bash", str(tree / ".github/scripts/workflows.test.sh")],
                            cwd=shadow, env=dict(os.environ, WORKFLOWS_TEST_NESTED="1"), capture_output=True, text=True)
    check(re.search(r"\d+ passed, 0 failed", nested.stdout) is not None and nested.returncode == 0,
          "the suite run from a directory holding a yaml.py, on a project with shards, a shard's profile, both gate switches, skip_paths and a cache, still runs its checks (exit %d)" % nested.returncode)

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
SLOT_ORDER = ["draft-skip-note", "pull-request-types", "gate-concurrency", "harness-draft-skip", "runs-on", "gate-head", "runs-on", "gate-fetch-depth", "gate-skip-paths", "gate-cache-restore", "toolchain-gate", "gate-run", "gate-cache-save", "gate-aggregate", "runs-on", "flake-packages-skip", "toolchain-flake", "runs-on"]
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
bad = gate_problems(path, PROFILED_PINS, project=PROFILED)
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
check(not bad, "…while a quoted }} before a read of nothing sensitive passes (must remain allowed; %s)" % ("; ".join(bad) or "ok"))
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
P_LEG_IF = "the make all job (each gate-shard leg) carries a job-level if other than what gate.skip_draft_gate asks for"
P_PINS_IF = "the action pins job carries a job-level if"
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
        check("if" not in wjobs["action-pins"] and wjobs["flake-check"].get("if") == FLAKE_IF
              and wjobs["harness"].get("if") == draft_if == wjobs[leg].get("if")
              and (not shards or wjobs["gate"].get("if") == "${{ always() }}"),
              "%s, %s: the harness job carries the make all job's if (%s), action pins none, the flake check its own, the aggregator its always()"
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
SUFFIX = "github.event.pull_request.draft && '-draft' || github.event.action == 'ready_for_review' && '-ready' || ''"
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
    ("both", "the draft if on the action pins job", "    name: action pins\n", "    name: action pins\n" + LEG_IF_LINE, P_PINS_IF),
    ("both", "the draft if on the flake check", "    if: github.event_name == 'pull_request'\n", LEG_IF_LINE, P_FLAKE_JOB),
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
    "    name: make all\n", "    name: make all\n" + LEG_IF_LINE, 1).replace("    name: make harness\n", HARNESS_IF, 1)
problems = gate_problems(mutant("by-hand-harness-draft-if", GATE_TEXT, by_hand), switches={SKIP_DRAFT: True})
check(not problems, "unsharded, draft alone, by hand: the draft if on both the harness and the make all job passes (must remain allowed; %s)"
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

print("\n  %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
