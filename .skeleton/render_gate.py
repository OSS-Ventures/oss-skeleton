"""The gate job's shape in .skeleton/project.json: `runs_on`, `shards` (each with its optional `profile`) and
`gate`, validated and rendered.

Loaded by `.skeleton/render` from its own directory, which hands over the
helpers this module shares with the rest of the schema through `bind` — one
derivation of a refusal's shape and of a quoted scalar, never a second copy here.
"""
import re

_fail = _require_list = _require_object = _refuse_unknown = _yaml_quote = _role_if = None
_role_profiles = _retired_profiles = None


def bind(host):
    """Take the renderer's shared helpers; called once, before anything here is used."""
    global _fail, _require_list, _require_object, _refuse_unknown, _yaml_quote, _role_if
    global _role_profiles, _retired_profiles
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
GATE_KEYS = GATE_SWITCHES + (SKIP_PATHS, GATE_CACHE)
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


def _validate_skip_glob(glob, path, where):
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
    """The `gate` block: GATE_SWITCHES, each `true` or `false`, an absent switch `false`; and SKIP_PATHS,
    a list of globs, absent meaning none. GATE_CACHE is render_cache.py's to validate, once shards are known."""
    _require_object(block, path, GATE_BLOCK)
    _refuse_unknown(block, GATE_KEYS, path, GATE_BLOCK)
    for key in GATE_SWITCHES:
        if key in block and type(block[key]) is not bool:
            _fail(path, "%s.%s" % (GATE_BLOCK, key), "must be `true` or `false`")
    globs = validate_skip_paths(block[SKIP_PATHS], path) if SKIP_PATHS in block else ()
    return dict({key: block.get(key, False) for key in GATE_SWITCHES}, **{SKIP_PATHS: globs, GATE_CACHE: ()})


DEFAULT_GATE_SWITCHES = dict(dict.fromkeys(GATE_SWITCHES, False), **{SKIP_PATHS: (), GATE_CACHE: ()})


def gate_concurrency_lines(config):
    if not config["gate"][CANCEL_SUPERSEDED]:
        return ()
    group = CONCURRENCY_GROUP_SPLIT if config["gate"][SKIP_DRAFT] else CONCURRENCY_GROUP
    return ("concurrency:", "  group: " + group, "  cancel-in-progress: " + CONCURRENCY_CANCEL)


def pull_request_types_lines(config):
    if not config["gate"][SKIP_DRAFT]:
        return ()
    return ("types: [%s]" % ", ".join(PULL_REQUEST_TYPES),)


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
    head = ("# gate.skip_paths (.skeleton/project.json, docs/sync.md § Cheaper pull request runs):",
            "# the steps under its condition below are skipped only when every file this pull",
            "# request changes, listed from git here and never from the event, matches a glob.",
            "- id: " + SKIP_STEP_ID, "  name: " + _yaml_quote(SKIP_STEP_NAME), "  env:",
            "    SKELETON_EVENT_NAME: ${{ github.event_name }}",
            "    SKELETON_BASE_REF: ${{ github.base_ref }}",
            "    SKELETON_DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}",
            "    SKELETON_SKIP_PATHS: " + _yaml_quote(" ".join(globs)), "  run: |")
    return head + tuple(("    " + line) if line else "" for line in SKIP_DECISION_SCRIPT.split("\n"))


def _draft_skip(config):
    """The job-level `if` of a job that runs `make all`: on the gate job, or on every gate-shard leg."""
    return ("  if: " + DRAFT_SKIP_IF,) if config["gate"][SKIP_DRAFT] else ()


def harness_draft_skip_lines(config):
    """The harness job takes the make all job's own draft `if`, under the same switch: the make all job hands the
    guard suites to it (SKELETON_HARNESS_JOB), so the two skip together on a draft, for the same cause, and both
    run again at ready_for_review; one skipped without the other would leave suites unrun."""
    return ("if: " + DRAFT_SKIP_IF,) if config["gate"][SKIP_DRAFT] else ()


# The header's sentence on what runs on a draft, which the switch changes; switch off, today's bytes.
DRAFT_NOTE_OFF = ("# required check reads as green. The harness, action pins and flake check jobs",
                  "# run on a draft as on anything else. `cancel_superseded_pr_runs` is the",
                  "# `concurrency` below.")
DRAFT_NOTE_ON = ("# required check reads as green. This project turns it on, so the harness job",
                 "# skips on a draft too, under the same `if`, and both run again when the draft",
                 "# is marked ready. The action pins and flake check jobs run on a draft as on",
                 "# anything else. `cancel_superseded_pr_runs` is the `concurrency` below.")


def draft_skip_note_lines(config):
    return DRAFT_NOTE_ON if config["gate"][SKIP_DRAFT] else DRAFT_NOTE_OFF


def runs_on_lines(config):
    return ("runs-on: " + config["runs_on"],)


def _packages_permissions(config):
    """The one widening gate.yml allows: `packages: read`, on the job whose step holds `packages_token`.
    A job-level block replaces the workflow's, so `contents: read` is repeated."""
    if not config["packages_token"]:
        return ()
    return ("  permissions:", "    contents: read", "    packages: read")


def gate_head_lines(config):
    if not config["shards"]:
        return ("gate:", "  name: make all") + _draft_skip(config) + _packages_permissions(config)
    lines = ["# One leg per shard, each running only its own targets (`make gate-shard`).",
             "gate-shard:", '  name: "gate-shard (${{ matrix.shard }})"', *_draft_skip(config),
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


def gate_aggregate_lines(config):
    if not config["shards"]:
        return ()
    draft = config["gate"][SKIP_DRAFT]
    head = ("", "# The one required check: it keeps the name `make all`, and succeeds only when every",
            "# leg did, which an unfilled gate's legs do, having skipped their steps.")
    if draft:
        # The legs share one `if`, so on a draft pull request they are all skipped, and only there.
        head += ("# On a draft pull request the legs are skipped, and that skip alone passes too.",)
    env = ("      env:", "        SHARDS_RESULT: ${{ needs.gate-shard.result }}")
    run = ("      run: |",)
    if draft:
        env += ("        DRAFT_PULL_REQUEST: " + DRAFT_PULL_REQUEST,)
        run += ('        if [ "$SHARDS_RESULT" = skipped ] && [ "$DRAFT_PULL_REQUEST" = true ]; then',
                '          echo "gate-shard skipped on a draft pull request: it runs once the pull request is ready for review"',
                "          exit 0", "        fi")
    run += ('        if [ "$SHARDS_RESULT" != success ]; then',
            '          echo "gate-shard finished as $SHARDS_RESULT" >&2',
            "          exit 1", "        fi")
    return head + ("gate:", "  name: make all", "  needs: gate-shard", "  if: ${{ always() }}",
                   "  " + runs_on_lines(config)[0], "  steps:", "    - name: Every shard passed") + env + run


# The flake check job never holds the packages token (gate.yml), so a toolchain that installs private packages
# could only fail there: its readiness says why and skips instead.
FLAKE_PACKAGES_SKIP = 'not_ready="private packages need a token this job never holds"'


def flake_packages_skip_lines(config):
    return (FLAKE_PACKAGES_SKIP,) if config["packages_token"] else ()
