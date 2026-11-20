"""The gate job's shape in .skeleton/project.json: `runs_on`, `shards` (each with its optional `profile`) and
`gate`, validated and rendered.

Loaded by `.skeleton/render` from its own directory, which hands over the
helpers this module shares with the rest of the schema through `bind` — one
derivation of a refusal's shape and of a quoted scalar, never a second copy here.
"""
import re

_fail = _require_list = _require_object = _refuse_unknown = _yaml_quote = _role_if = None
_role_profiles = _retired_profiles = _host = None


def bind(host):
    """Take the renderer's shared helpers; called once, before anything here is used."""
    global _fail, _require_list, _require_object, _refuse_unknown, _yaml_quote, _role_if
    global _role_profiles, _retired_profiles, _host
    _host = host
    _fail = host["_fail"]
    _require_list = host["_require_list"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]
    _yaml_quote = host["yaml_quote"]
    _role_if = host["ROLE_IF"]
    _role_profiles = host["PROFILES"]
    _retired_profiles = host["RETIRED_PROFILES"]


DEFAULT_RUNS_ON = "ubuntu-latest"
RUNS_ON_LABELS = (DEFAULT_RUNS_ON, "ubuntu-24.04", "ubuntu-22.04", "ubuntu-24.04-arm")
# gate.small_runs_on: the runner of the gate's one-minute jobs alone (the decision, the action pins, the tested tree
# recorder, the shard aggregator). Never in RUNS_ON_LABELS: that runner has no Docker, so the harness job and the
# jobs that run `make all` must never land on it.
SMALL_RUNS_ON = "small_runs_on"
SMALL_RUNS_ON_LABELS = ("ubuntu-slim",)
# GitHub kills a job of that runner at 15 minutes: the jobs without a timeout of their own get half of that.
SMALL_JOB_TIMEOUT_MINUTES = 10
SMALL_RUNNER_MAX_TIMEOUT_MINUTES = 15
# gate.timeouts: an optional `timeout-minutes` per heavy job, each key absent meaning none (GitHub's own default is 360
# minutes, so a hung job bills for six hours). No default is imposed: a project picks from its own measurements.
TIMEOUTS = "timeouts"
TIMEOUT_KEYS = ("harness", "make_all", "action_pins")
MAX_TIMEOUT_MINUTES = 360
# A shard's name is matrix.shard, which a gate.cache key may expand to (render_cache.py bounds it by this length).
MAX_SHARD_NAME_LENGTH = 30
SHARD_NAME_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,%d}" % (MAX_SHARD_NAME_LENGTH - 1))
TARGET_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
ALL_TARGET = "all"
SHARD_REQUIRED_KEYS = ("name", "targets")
# A shard's optional `profile`: a key of toolchain.profiles of its own, named like a shard (SHARD_NAME_RE),
# installed on that shard's leg alone, after `base` and before `gate` (the renderer's toolchain-gate slot).
SHARD_PROFILE = "profile"
SHARD_KEYS = SHARD_REQUIRED_KEYS + (SHARD_PROFILE,)
GATE_BLOCK = "gate"
V3_TOP_KEYS = ("runs_on", "shards", GATE_BLOCK)
# One matrix leg per shard, and GitHub refuses a matrix of more than 256: held well under it.
MAX_SHARDS = 64
# The `gate` block's switches, each `false` when absent, so a project that sets none keeps its bytes.
CANCEL_SUPERSEDED = "cancel_superseded_pr_runs"
SKIP_DRAFT = "skip_draft_gate"
GATE_SWITCHES = (CANCEL_SUPERSEDED, SKIP_DRAFT)
# cancel_superseded_pr_runs: a pull request's runs share `gate-pr-<number>`, and a newer one cancels the older; every
# other run's group is `run-<run id>`, its own, so a push to main is never queued behind, replaced or cancelled.
CONCURRENCY_GROUP = ("${{ github.event_name == 'pull_request' && format('gate-pr-{0}', github.event.pull_request.number)"
                     " || format('run-{0}', github.run_id) }}")
CONCURRENCY_CANCEL = "${{ github.event_name == 'pull_request' }}"
# With skip_draft_gate on too, a run whose payload says draft (it skips both jobs) must not cancel the
# `ready_for_review` run, nor a push whose payload already says ready: three groups, the suffix after the number.
CONCURRENCY_GROUP_SPLIT = (
    "${{ github.event_name == 'pull_request' && format('gate-pr-{0}{1}', github.event.pull_request.number,"
    " github.event.pull_request.draft && '-draft' || github.event.action == 'ready_for_review' && '-ready' || '')"
    " || format('run-{0}', github.run_id) }}")
# skip_draft_gate: the job-level `if` of the jobs that run `make all` and of the harness job, and the pull request
# types that bring a draft back when it is marked ready — without `ready_for_review` a job skipped on a draft stays
# skipped, which a required check reads as green.
DRAFT_SKIP_IF = "github.event_name != 'pull_request' || github.event.pull_request.draft != true"
DRAFT_PULL_REQUEST = "${{ github.event_name == 'pull_request' && github.event.pull_request.draft == true }}"
PULL_REQUEST_TYPES = ("opened", "synchronize", "reopened", "ready_for_review")
# skip_paths: the `gate` block's one list, absent or [] meaning never skip. Each glob is relative to the
# repository root, `/`-separated; a segment is `**` (any number of segments) or literal characters with `*`
# (any characters but `/`); the first segment is literal, so every glob is anchored under a named entry.
SKIP_PATHS = "skip_paths"
# cache: the restore-only toolchain caches, validated and rendered by render_cache.py, which needs `shards`.
GATE_CACHE = "cache"
# The proof switches (render_proof.py validates the rest of them and renders their shapes): each `false`, absent
# or empty when the project sets none, so a project that sets none keeps its bytes.
SKIP_TESTED_TREE = "skip_tested_tree"
SKIP_MAKE_ALL_JOB = "skip_make_all_job"
SKIP_FLAKE_CHECK_JOB = "skip_flake_check_job"
SKIP_WHEN_ATTESTED = "skip_when_attested"
ROUTE_HARNESS = "route_harness"
PROOF_SWITCHES = (SKIP_TESTED_TREE, SKIP_MAKE_ALL_JOB, SKIP_FLAKE_CHECK_JOB, SKIP_WHEN_ATTESTED, ROUTE_HARNESS)
SKIP_WHEN_CHECKED_BY = "skip_when_checked_by"
HARNESS_INPUTS = "harness_inputs"
GATE_KEYS = GATE_SWITCHES + PROOF_SWITCHES + (SKIP_PATHS, GATE_CACHE, SKIP_WHEN_CHECKED_BY, HARNESS_INPUTS, SMALL_RUNS_ON, TIMEOUTS)
MAX_SKIP_PATHS = 32
MAX_SKIP_PATH_LENGTH = 128
SKIP_GLOB_CHAR_RE = re.compile(r"[A-Za-z0-9._*/-]")
DOUBLE_STAR = "**"
DOT_SEGMENTS = (".", "..")
# What always runs the gate, whatever the project lists: the renderer refuses a glob naming one (case folded),
# and the decision step treats a changed path under one as unlisted (SKIP_DECISION_SCRIPT, its `case`).
PROTECTED_ROOTS = (".github", ".skeleton", ".maestro.yml")
MAKE_FILE_NAMES = ("makefile", "gnumakefile")
MAKE_FILE_SUFFIX = ".mk"
SKIP_STEP_ID = "skip"
SKIP_STEP_NAME = "Does this pull request change only gate.skip_paths?"
# The readiness condition, plus the decision's: only an output of exactly `true` skips, so a decision step
# that wrote nothing leaves every step to run.
SKIP_CONDITION = " && steps.%s.outputs.skip != 'true'" % SKIP_STEP_ID
# The decision, run before any of the pull request's code (only the checkout precedes it). It reads the event
# name, the base, the default branch and the globs from env, skips only into the default branch (a retarget
# starts no run) and never over a path with a byte outside printable ASCII (a case-insensitive file system
# folds more than ASCII onto a protected name), and lists the changed files itself, from the merge commit GitHub checks out against
# its first parent, the base branch's tip. Every path but one proven skip writes skip=false and runs the gate;
# a changed file's name reaches only the log, quoted, never an output or the summary.
SKIP_DECISION_SCRIPT = r'''# Fail closed: make all is skipped only when every file this pull request changes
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


def validate_runs_on(value, path):
    if not isinstance(value, str):
        _fail(path, "runs_on", "must be a string")
    if value not in RUNS_ON_LABELS:
        _fail(path, "runs_on", "`%s` is not an allowed runner label (%s): GitHub-hosted runners only, so a "
                               "pull request's code never reaches a self-hosted host"
              % (value, ", ".join(RUNS_ON_LABELS)))
    return value


def validate_small_runs_on(value, path):
    where = "%s.%s" % (GATE_BLOCK, SMALL_RUNS_ON)
    if not isinstance(value, str):
        _fail(path, where, "must be a string")
    if value not in SMALL_RUNS_ON_LABELS:
        _fail(path, where, "`%s` is not an allowed label (%s): a GitHub-hosted runner only, whose jobs are cut at 15 "
                           "minutes and run in an unprivileged container with no Docker, so only the gate's "
                           "one-minute jobs may use it" % (value, ", ".join(SMALL_RUNS_ON_LABELS)))
    return value


def validate_timeouts(value, path, small):
    """gate.timeouts: an object of the optional TIMEOUT_KEYS, each an integer from 1 to MAX_TIMEOUT_MINUTES (a bool
    is no integer), `{}` meaning none. With gate.small_runs_on (`small`), action_pins is also the slim runner's, which
    cuts a job at SMALL_RUNNER_MAX_TIMEOUT_MINUTES."""
    where = "%s.%s" % (GATE_BLOCK, TIMEOUTS)
    _require_object(value, path, where)
    _refuse_unknown(value, TIMEOUT_KEYS, path, where)
    for key, minutes in value.items():
        here = "%s.%s" % (where, key)
        if type(minutes) is not int or not 1 <= minutes <= MAX_TIMEOUT_MINUTES:
            _fail(path, here, "must be an integer number of minutes from 1 to %d" % MAX_TIMEOUT_MINUTES)
        if key == "action_pins" and small and minutes > SMALL_RUNNER_MAX_TIMEOUT_MINUTES:
            _fail(path, here, "must be at most %d with gate.small_runs_on: the %s runner cuts a job at %d minutes"
                  % (SMALL_RUNNER_MAX_TIMEOUT_MINUTES, small, SMALL_RUNNER_MAX_TIMEOUT_MINUTES))
    return dict(value)


def _validate_shard_targets(targets, path, where, taken):
    """One shard's targets, refusing a repeat; `taken` maps each target seen so far to its shard's JSON path."""
    _require_list(targets, path, where)
    if not targets:
        _fail(path, where, "must hold at least one target")
    checked = []
    for i, target in enumerate(targets):
        here = "%s[%d]" % (where, i)
        if not isinstance(target, str):
            _fail(path, here, "must be a string")
        if target == ALL_TARGET:
            _fail(path, here, "`all` is refused: a shard runs the targets `all` would, never `all` itself")
        if not TARGET_RE.fullmatch(target):
            _fail(path, here, "%r is not a plain target name — a letter or digit, then letters, digits, dots, "
                              "underscores or dashes" % target)
        if target in taken:
            _fail(path, here, "`%s` is already listed in %s: a target runs in exactly one shard" % (target, taken[target]))
        taken[target] = where
        checked.append(target)
    return tuple(checked)


def _validate_shard_profile(value, path, where, profiles):
    if not isinstance(value, str):
        _fail(path, where, "must be a string")
    if not value:
        _fail(path, where, "must not be empty")
    if value in _role_profiles:
        _fail(path, where, "`%s` is refused: every leg installs `base` and `gate` already; a shard's profile is "
                           "one of its own, installed on its leg between them" % value)
    if value in _retired_profiles:
        _fail(path, where, "`%s` is a retired profile: %s" % (value, _retired_profiles[value]))
    if value not in profiles:
        _fail(path, where, "`%s` is not a key of toolchain.profiles" % value)
    return value


def validate_shards(shards, path, profiles):
    """((name, targets, profile or None), ...); `profiles` holds the validated toolchain profiles' names."""
    _require_list(shards, path, "shards")
    if not shards:
        _fail(path, "shards", "must hold at least one shard: omit `shards` for the single `make all` job")
    if len(shards) > MAX_SHARDS:
        _fail(path, "shards", "holds %d shards, more than the %d a gate may split into (MAX_SHARDS)" % (len(shards), MAX_SHARDS))
    names, taken, result = {}, {}, []
    for i, shard in enumerate(shards):
        where = "shards[%d]" % i
        _require_object(shard, path, where)
        _refuse_unknown(shard, SHARD_KEYS, path, where)
        for key in SHARD_REQUIRED_KEYS:
            if key not in shard:
                _fail(path, where, "`%s` is required" % key)
        name = shard["name"]
        if not isinstance(name, str):
            _fail(path, where + ".name", "must be a string")
        if not SHARD_NAME_RE.fullmatch(name):
            _fail(path, where + ".name", "%r must match [a-z0-9][a-z0-9-]{0,29}" % name)
        if name in names:
            _fail(path, where + ".name", "`%s` is already the name of %s" % (name, names[name]))
        names[name] = where
        targets = _validate_shard_targets(shard["targets"], path, where + ".targets", taken)
        profile = (_validate_shard_profile(shard[SHARD_PROFILE], path, where + "." + SHARD_PROFILE, profiles)
                   if SHARD_PROFILE in shard else None)
        result.append((name, targets, profile))
    return tuple(result)


def shard_profiles(shards):
    """((profile, (shard name, ...)), ...): each profile a shard names, in the order shards first name it."""
    named = {}
    for name, _, profile in shards:
        if profile is not None:
            named.setdefault(profile, []).append(name)
    return tuple((profile, tuple(names)) for profile, names in named.items())


def shard_condition(names):
    """What a shard profile's steps add to the job's condition: run on the legs of these shards alone. A name
    matches SHARD_NAME_RE, so it needs no quoting inside the expression's single quotes."""
    return " && (%s)" % " || ".join("matrix.shard == '%s'" % name for name in names)


def _refuse_protected(segments, path, where):
    """A glob that names what always runs the gate: a protected root entry, or a make file at any depth."""
    first = segments[0].lower()
    if first in PROTECTED_ROOTS:
        _fail(path, where, "names `%s`, a path that always runs the gate: the decision step runs `make all` "
                           "for it whatever the project lists" % segments[0])
    for segment in segments:
        folded = segment.lower()
        if folded in MAKE_FILE_NAMES or folded.endswith(MAKE_FILE_SUFFIX):
            _fail(path, where, "names `%s`, a path that always runs the gate: a make file decides what `make all` "
                               "runs" % segment)


def _validate_skip_glob(glob, path, where, protected=True):
    """One glob of the skip_paths grammar; `protected` False accepts a path that always runs the gate, for a list
    (gate.harness_inputs) that only ever adds to what does."""
    if not isinstance(glob, str):
        _fail(path, where, "must be a string")
    if not glob:
        _fail(path, where, "must not be empty")
    if len(glob) > MAX_SKIP_PATH_LENGTH:
        _fail(path, where, "is longer than %d characters (MAX_SKIP_PATH_LENGTH)" % MAX_SKIP_PATH_LENGTH)
    bad = next((char for char in glob if not SKIP_GLOB_CHAR_RE.fullmatch(char)), None)
    if bad is not None:
        _fail(path, where, "`%s` is refused: a glob holds only letters, digits, `.`, `_`, `-`, `*` and `/` — "
                           "no negation, class, brace, escape or space" % (bad if bad.isprintable() and bad != " " else repr(bad)))
    if glob.startswith("/"):
        _fail(path, where, "is absolute: a glob is relative to the repository root")
    segments = glob.split("/")
    if "" in segments:
        _fail(path, where, "holds an empty segment (`//` or a trailing `/`)")
    if any(segment in DOT_SEGMENTS for segment in segments):
        _fail(path, where, "holds a `.` or `..` segment")
    if any(DOUBLE_STAR in segment and segment != DOUBLE_STAR for segment in segments):
        _fail(path, where, "`**` stands alone as a whole segment")
    if "*" in segments[0]:
        _fail(path, where, "must open with a literal directory or file name, never `*` or `**`: an unanchored "
                           "glob could match a path that always runs the gate")
    if any(a == b == DOUBLE_STAR for a, b in zip(segments, segments[1:])):
        _fail(path, where, "repeats `**`")
    if protected:
        _refuse_protected(segments, path, where)
    return glob


def validate_skip_paths(globs, path):
    where = "%s.%s" % (GATE_BLOCK, SKIP_PATHS)
    _require_list(globs, path, where)
    if len(globs) > MAX_SKIP_PATHS:
        _fail(path, where, "holds %d globs, more than the %d a project may list (MAX_SKIP_PATHS)" % (len(globs), MAX_SKIP_PATHS))
    seen = {}
    for i, glob in enumerate(globs):
        here = "%s[%d]" % (where, i)
        _validate_skip_glob(glob, path, here)
        if glob in seen:
            _fail(path, here, "`%s` is already listed at %s" % (glob, seen[glob]))
        seen[glob] = here
    return tuple(globs)


def validate_gate_switches(block, path):
    """The `gate` block: GATE_SWITCHES and PROOF_SWITCHES, each `true` or `false`, an absent switch `false`; and
    SKIP_PATHS, a list of globs, absent meaning none. GATE_CACHE is render_cache.py's to validate, once shards are
    known, and SKIP_WHEN_CHECKED_BY and HARNESS_INPUTS render_proof.py's, once the cache is."""
    _require_object(block, path, GATE_BLOCK)
    _refuse_unknown(block, GATE_KEYS, path, GATE_BLOCK)
    for key in GATE_SWITCHES + PROOF_SWITCHES:
        if key in block and type(block[key]) is not bool:
            _fail(path, "%s.%s" % (GATE_BLOCK, key), "must be `true` or `false`")
    globs = validate_skip_paths(block[SKIP_PATHS], path) if SKIP_PATHS in block else ()
    small = validate_small_runs_on(block[SMALL_RUNS_ON], path) if SMALL_RUNS_ON in block else None
    timeouts = validate_timeouts(block[TIMEOUTS], path, small) if TIMEOUTS in block else {}
    return dict({key: block.get(key, False) for key in GATE_SWITCHES + PROOF_SWITCHES},
                **{SKIP_PATHS: globs, GATE_CACHE: (), SKIP_WHEN_CHECKED_BY: None, HARNESS_INPUTS: (), SMALL_RUNS_ON: small,
                   TIMEOUTS: timeouts})


DEFAULT_GATE_SWITCHES = dict(dict.fromkeys(GATE_SWITCHES + PROOF_SWITCHES, False),
                             **{SKIP_PATHS: (), GATE_CACHE: (), SKIP_WHEN_CHECKED_BY: None, HARNESS_INPUTS: (),
                                SMALL_RUNS_ON: None, TIMEOUTS: {}})


def verdict_rendered(config):
    """The gate decision's pull request half: a proof that the head already passed another gate."""
    gate = config["gate"]
    return gate[SKIP_WHEN_CHECKED_BY] is not None or gate[SKIP_WHEN_ATTESTED]


def decide_rendered(config):
    """Whether gate.yml holds the gate decision job (render_proof.py), which the heavy jobs then need."""
    return verdict_rendered(config) or config["gate"][SKIP_TESTED_TREE]


def gate_concurrency_lines(config):
    if not config["gate"][CANCEL_SUPERSEDED]:
        return ()
    group = CONCURRENCY_GROUP_SPLIT if config["gate"][SKIP_DRAFT] else CONCURRENCY_GROUP
    return ("concurrency:", "  group: " + group, "  cancel-in-progress: " + CONCURRENCY_CANCEL)


def tags_only(config):
    """Whether release_tags.skip_pull_requests is on (render_tags.py owns the key). Read through the host at call
    time: render_tags.py loads after this module."""
    return _host["TAGS"].tags_only(config)


# release_tags.skip_pull_requests: the whole `pull_request` key is replaced by this note, which also says what
# a merge waits for instead.
TAGS_ONLY_NOTE = (
    "# release_tags.skip_pull_requests (.skeleton/project.json, docs/release-tags.md): no run on a pull",
    "# request; a merge waits for the commit status skeleton/local-gate (land, or gate-on-demand.yml).")


def pull_request_trigger_lines(config):
    """The `pull_request` trigger under `on:`, key included: the bare key, with skip_draft_gate its `types`, and
    under release_tags.skip_pull_requests no key at all, only TAGS_ONLY_NOTE."""
    if tags_only(config):
        return TAGS_ONLY_NOTE
    if not config["gate"][SKIP_DRAFT]:
        return ("pull_request:",)
    return ("pull_request:", "  types: [%s]" % ", ".join(PULL_REQUEST_TYPES))


def gate_step_if(config):
    """The `if` of every toolchain step and of the final run in the job that runs `make all`: the readiness
    condition, and with skip_paths the decision's too. The flake check keeps the readiness condition alone."""
    ready = _role_if["gate"]
    return ready + SKIP_CONDITION if config["gate"][SKIP_PATHS] else ready


def gate_fetch_depth_lines(config):
    """Under the make all job's checkout `with`: the merge commit and both its parents, for the decision."""
    if not config["gate"][SKIP_PATHS]:
        return ()
    return ("# Depth 2: the merge commit GitHub checks out and both its parents, so the",
            "# gate.skip_paths decision below can list what the pull request changes.",
            "fetch-depth: 2")


def gate_skip_paths_lines(config):
    """The decision step, right after the checkout, before any of the pull request's code runs."""
    globs = config["gate"][SKIP_PATHS]
    if not globs:
        return ()
    head = ("# gate.skip_paths (.skeleton/project.json, docs/project-json.md § Cheaper pull request runs):",
            "# the steps under its condition below are skipped only when every file this pull",
            "# request changes, listed from git here and never from the event, matches a glob.",
            "- id: " + SKIP_STEP_ID, "  name: " + _yaml_quote(SKIP_STEP_NAME), "  env:",
            "    SKELETON_EVENT_NAME: ${{ github.event_name }}",
            "    SKELETON_BASE_REF: ${{ github.base_ref }}",
            "    SKELETON_DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}",
            "    SKELETON_SKIP_PATHS: " + _yaml_quote(" ".join(globs)), "  run: |")
    return head + tuple(("    " + line) if line else "" for line in SKIP_DECISION_SCRIPT.split("\n"))


# The make all job's readiness step succeeds on an unfilled gate and every later step is then skipped; on a release
# tag (release_tags) that would be a green run over work it never did, so the next step fails the job instead.
TAG_READY_IF = "github.ref_type == 'tag' && steps.targets.outputs.filled != 'true'"
TAG_READY_NAME = "A release tag runs the whole gate"
TAG_READY_SCRIPT = ('echo "::error::release_tags: a tag\'s run is a release verdict, and make gate-ready says the gate is not filled in"',
                    "exit 1")


def gate_ready_tag_lines(config):
    """With a release_tags block, the step right after the readiness step that fails a tag's run (each leg) on an
    unfilled gate; an empty or absent `filled` fails it closed. Nothing without the block."""
    if config["release_tags"] is None:
        return ()
    return ("# release_tags (.skeleton/project.json, docs/release-tags.md): a tag's run is a release verdict,",
            "# so an unfilled gate fails this job (each gate-shard leg) here instead of skipping make all.",
            "- if: " + TAG_READY_IF, "  name: " + _yaml_quote(TAG_READY_NAME), "  run: |",
            *("    " + line for line in TAG_READY_SCRIPT))


# The decision job's outputs (render_proof.py) each heavy job reads: only an exact `true` skips it.
SKIP_HARNESS_OUTPUT = "skip_harness"
SKIP_MAKE_ALL_OUTPUT = "skip_make_all"
SKIP_PINS_OUTPUT = "skip_pins"
# A job this project runs nowhere in CI: kept, so a branch protection requiring its name still finds it, and
# skipped, which that protection reads as passing. It waits on nothing (no `needs`).
OFF_IF = "${{ false }}"
CHECKOUT = "actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1"


def decided_if(config, output):
    """A heavy job's `if` beside the gate decision: always(), so a decision that failed, was skipped or was
    cancelled leaves the job to run (never skipped, which a required check reads as green); the draft term
    under skip_draft_gate; then the decision's `output`, which skips the job only when exactly `true`."""
    draft = " && (%s)" % DRAFT_SKIP_IF if config["gate"][SKIP_DRAFT] else ""
    return "${{ always()%s && needs.decide.outputs.%s != 'true' }}" % (draft, output)


def _job_head(config, output, decided):
    """A heavy job's `needs` and `if`, relative to its key column: the decision's when `decided`, else the draft
    `if` under skip_draft_gate, else nothing."""
    if decided:
        return ("needs: decide", "if: " + decided_if(config, output))
    return ("if: " + DRAFT_SKIP_IF,) if config["gate"][SKIP_DRAFT] else ()


def _make_all_head(config):
    """The job-level keys of a job that runs `make all` (the gate job, or every gate-shard leg), after its name."""
    if config["gate"][SKIP_MAKE_ALL_JOB]:
        return ("  if: " + OFF_IF,)
    head = tuple("  " + line for line in _job_head(config, SKIP_MAKE_ALL_OUTPUT, decide_rendered(config)))
    if config["gate"][SKIP_TESTED_TREE]:
        head += ("  outputs:", "    ran: ${{ steps.ran.outputs.ran }}")
    return head


def harness_head_lines(config):
    """The harness job's `needs`, `if` and `outputs`. It skips with the make all job, never alone: that job hands
    the guard suites to it (SKELETON_HARNESS_JOB), so on a draft both skip for the same cause and both run again
    at ready_for_review; beside the gate decision it reads its own output, and with skip_tested_tree it hands the
    recorder the tree it tested and whether it ran in full."""
    head = _job_head(config, SKIP_HARNESS_OUTPUT, decide_rendered(config))
    if config["gate"][SKIP_TESTED_TREE]:
        head += ("outputs:", "  tree: ${{ steps.tree.outputs.tree }}", "  full: ${{ steps.full.outputs.full }}")
        if config["gate"][ROUTE_HARNESS] and not config["gate"][SKIP_MAKE_ALL_JOB]:
            # What the router decided, for the recorder: a cut harness (none, docs) still leaves a `-route` record.
            head += ("  scope: ${{ steps.route.outputs.scope }}",)
    return head


def pins_head_lines(config):
    """The action pins job's `needs` and `if`: the draft `if` under skip_draft_gate, and the decision's own output
    with skip_tested_tree, whose push to main skips it beside the harness."""
    return _job_head(config, SKIP_PINS_OUTPUT, config["gate"][SKIP_TESTED_TREE])


# The header's sentence on what runs on a draft, which the switch changes; switch off, today's bytes.
DRAFT_NOTE_OFF = ("# required check reads as green. The harness, action pins and flake check jobs",
                  "# run on a draft as on anything else. `cancel_superseded_pr_runs` is the",
                  "# `concurrency` below.")
DRAFT_NOTE_ON = ("# required check reads as green. This project turns it on, so the harness,",
                 "# action pins and flake check jobs skip on a draft too, under the same",
                 "# condition, and all four run again when the draft is marked ready.",
                 "# `cancel_superseded_pr_runs` is the `concurrency` below.")


def draft_skip_note_lines(config):
    return DRAFT_NOTE_ON if config["gate"][SKIP_DRAFT] else DRAFT_NOTE_OFF


def runs_on_lines(config):
    return ("runs-on: " + config["runs_on"],)


def small_runs_on_lines(config):
    """The runner line of a one-minute job that already carries its own timeout: gate.small_runs_on or `runs_on`."""
    label = config["gate"][SMALL_RUNS_ON]
    return ("runs-on: " + label,) if label else runs_on_lines(config)


def small_job_lines(config):
    """The runner of a one-minute job with no timeout of its own: with gate.small_runs_on it also gets one, under
    the runner's 15 minutes; without it, `runs_on` alone, the bytes of a project that sets nothing."""
    if not config["gate"][SMALL_RUNS_ON]:
        return runs_on_lines(config)
    return small_runs_on_lines(config) + ("timeout-minutes: %d" % SMALL_JOB_TIMEOUT_MINUTES,)


def _timeout_lines(config, key):
    minutes = config["gate"][TIMEOUTS].get(key)
    return ("timeout-minutes: %d" % minutes,) if minutes is not None else ()


def harness_timeout_lines(config):
    """The harness job's gate.timeouts.harness line; nothing when the project sets none."""
    return _timeout_lines(config, "harness")


def gate_timeout_lines(config):
    """The make all job's (each gate-shard leg's) gate.timeouts.make_all line; the shard aggregator has its own."""
    return _timeout_lines(config, "make_all")


def pins_runs_on_lines(config):
    """The action pins job's runner and timeout: gate.timeouts.action_pins replaces the small runner's default."""
    own = _timeout_lines(config, "action_pins")
    return small_runs_on_lines(config) + own if own else small_job_lines(config)


def _packages_permissions(config):
    """The one widening gate.yml allows: `packages: read`, on the job whose step holds `packages_token`.
    A job-level block replaces the workflow's, so `contents: read` is repeated."""
    if not config["packages_token"]:
        return ()
    return ("  permissions:", "    contents: read", "    packages: read")


# gate.skip_make_all_job: the comment above the job it keeps, skipped.
MAKE_ALL_OFF_NOTE = ("# gate.skip_make_all_job (.skeleton/project.json, docs/project-json.md § Cheaper pull request",
                     "# runs): this project runs `make all` outside GitHub Actions, so this job never runs. It",
                     "# stays, skipped, so a branch protection requiring `make all` still finds it.")


def gate_head_lines(config):
    if not config["shards"]:
        note = MAKE_ALL_OFF_NOTE if config["gate"][SKIP_MAKE_ALL_JOB] else ()
        return note + ("gate:", "  name: make all") + _make_all_head(config) + _packages_permissions(config)
    lines = ["# One leg per shard, each running only its own targets (`make gate-shard`).",
             "gate-shard:", '  name: "gate-shard (${{ matrix.shard }})"', *_make_all_head(config),
             "  strategy:", "    fail-fast: false", "    matrix:", "      include:"]
    for name, targets in config["shards"]:
        lines.append("        - shard: " + _yaml_quote(name))
        lines.append("          targets: " + _yaml_quote(" ".join(targets)))
    return tuple(lines) + _packages_permissions(config)


def gate_run_lines(config):
    if not config["shards"]:
        return ("- if: " + gate_step_if(config), "  run: make all")
    # The leg's targets go through env, never into `run`: a matrix value
    # interpolated into a script is a script the matrix writes.
    return ("- if: " + gate_step_if(config), "  run: make gate-shard",
            "  env:", "    SKELETON_GATE_TARGETS: ${{ matrix.targets }}")


# Beside the gate decision, the aggregator's second proof that a skip of the legs passes: the decision's own
# output, read as exactly `true` (`== 'true'`, never `!= 'false'`: passing needs positive proof).
DECIDED_SKIP = "${{ needs.decide.outputs.%s == 'true' }}" % SKIP_MAKE_ALL_OUTPUT


def gate_aggregate_lines(config):
    if not config["shards"]:
        return ()
    draft, decided = config["gate"][SKIP_DRAFT], decide_rendered(config)
    head = ("", "# The one required check: it keeps the name `make all`, and succeeds only when every",
            "# leg did, which an unfilled gate's legs do, having skipped their steps.")
    if config["release_tags"] is not None:
        head += ("# On a release tag an unfilled gate fails every leg (release_tags), so this job fails with them.",)
    if draft:
        # The legs share one `if`, so on a draft pull request they are all skipped, and only there.
        head += ("# On a draft pull request the legs are skipped, and that skip alone passes too.",)
    if decided:
        head += ("# A run the gate decision proved would only repeat a passing one skips the legs, and that",
                 "# skip passes too.")
    env = ("      env:", "        SHARDS_RESULT: ${{ needs.gate-shard.result }}")
    run = ("      run: |",)
    if draft:
        env += ("        DRAFT_PULL_REQUEST: " + DRAFT_PULL_REQUEST,)
        run += ('        if [ "$SHARDS_RESULT" = skipped ] && [ "$DRAFT_PULL_REQUEST" = true ]; then',
                '          echo "gate-shard skipped on a draft pull request: it runs once the pull request is ready for review"',
                "          exit 0", "        fi")
    if decided:
        env += ("        DECIDED_SKIP: " + DECIDED_SKIP,)
        run += ('        if [ "$SHARDS_RESULT" = skipped ] && [ "$DECIDED_SKIP" = true ]; then',
                '          echo "gate-shard skipped: the gate decision found this run would only repeat one that passed"',
                "          exit 0", "        fi")
    run += ('        if [ "$SHARDS_RESULT" != success ]; then',
            '          echo "gate-shard finished as $SHARDS_RESULT" >&2',
            "          exit 1", "        fi")
    needs = "  needs: [gate-shard, decide]" if decided else "  needs: gate-shard"
    return head + ("gate:", "  name: make all", needs, "  if: ${{ always() }}",
                   *("  " + line for line in small_job_lines(config)), "  steps:", "    - name: Every shard passed") + env + run


# The flake check job never holds the packages token (gate.yml), so a toolchain that installs private packages
# could only fail there: its readiness says why and skips instead.
FLAKE_PACKAGES_SKIP = 'not_ready="private packages need a token this job never holds"'


def flake_packages_skip_lines(config):
    return (FLAKE_PACKAGES_SKIP,) if config["packages_token"] else ()


# The flake check job, whole: gate.skip_flake_check_job omits it, since it is never a required check and a job
# kept skipped would only be noise. Its lines are relative to the slot's marker, at the jobs' indentation.
FLAKE_COMMENT = (
    "# The tests a pull request adds or changes, re-run SKELETON_FLAKE_RUNS times (`make",
    "# flake-check`, docs/pipeline.md § Gate): a test that fails once in a few runs",
    "# is caught before it reaches main. Pull requests only, and never a required",
    "# check. One job whatever the gate's shards: it runs only the changed tests.",
    "# fetch-depth 2 holds the merge commit GitHub tests and its first parent, the",
    "# base branch's tip, so HEAD^1 is the pull request's base. No token: it is no",
    "# verdict job, so a project installing private packages skips it.",
)
FLAKE_IF = "github.event_name == 'pull_request'"
# skip_draft_gate: the flake check skips a draft too, and runs at ready_for_review with the rest.
FLAKE_DRAFT_IF = FLAKE_IF + " && github.event.pull_request.draft != true"
FLAKE_STEPS = (
    "  steps:",
    "    - uses: " + CHECKOUT,
    "      with:",
    "        persist-credentials: false",
    "        fetch-depth: 2",
    "    - id: targets",
    "      name: Is the flake check filled in?",
    "      run: |",
    "        # `make flake-ready` says whether the project's `test-changed` is filled",
    "        # in; a project synced before it existed has none, and skips here. A",
    "        # project installing private packages skips too: this job never holds",
    "        # the token, so its install could only fail.",
    "        not_ready=",
)
FLAKE_READY = (
    '        if [ -z "$not_ready" ] && not_ready=$(make -s flake-ready 2>&1); then',
    '          echo "filled=true" >> "$GITHUB_OUTPUT"',
    "        else",
    '          echo "filled=false" >> "$GITHUB_OUTPUT"',
    '          echo "\u23ed\ufe0f Skipped \u2014 $not_ready" >> "$GITHUB_STEP_SUMMARY"',
    "        fi",
)
FLAKE_RUN = ("    - if: steps.targets.outputs.filled == 'true'",
             '      run: make flake-check SKELETON_FLAKE_BASE="$(git rev-parse HEAD^1)"')


def flake_check_job_lines(config, toolchain):
    """The flake check job and the blank line after it, or nothing under skip_flake_check_job or the tags-only mode. `toolchain` is the
    toolchain-flake slot's lines (the gate's own toolchain, never the packages token), placed after readiness."""
    if config["gate"][SKIP_FLAKE_CHECK_JOB] or tags_only(config):
        return ()
    flake_if = FLAKE_DRAFT_IF if config["gate"][SKIP_DRAFT] else FLAKE_IF
    head = FLAKE_COMMENT + ("flake-check:", "  name: flake check", "  if: " + flake_if, "  " + runs_on_lines(config)[0])
    skip = tuple("        " + line for line in flake_packages_skip_lines(config))
    tools = tuple(("    " + line) if line else "" for line in toolchain)
    return head + FLAKE_STEPS + skip + FLAKE_READY + tools + FLAKE_RUN + ("",)
