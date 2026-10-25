"""The gate job's shape in .skeleton/project.json: `runs_on`, `shards` and `gate`, validated and rendered.

Loaded by `.skeleton/render` from its own directory, which hands over the
helpers this module shares with the rest of the schema through `bind` — one
derivation of a refusal's shape and of a quoted scalar, never a second copy here.
"""
import re

_fail = _require_list = _require_object = _refuse_unknown = _yaml_quote = _role_if = None


def bind(host):
    """Take the renderer's shared helpers; called once, before anything here is used."""
    global _fail, _require_list, _require_object, _refuse_unknown, _yaml_quote, _role_if
    _fail = host["_fail"]
    _require_list = host["_require_list"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]
    _yaml_quote = host["yaml_quote"]
    _role_if = host["ROLE_IF"]


DEFAULT_RUNS_ON = "ubuntu-latest"
RUNS_ON_LABELS = (DEFAULT_RUNS_ON, "ubuntu-24.04", "ubuntu-22.04", "ubuntu-24.04-arm")
SHARD_NAME_RE = re.compile(r"[a-z0-9][a-z0-9-]{0,29}")
TARGET_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]*")
ALL_TARGET = "all"
SHARD_KEYS = ("name", "targets")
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
# skip_draft_gate: the job-level `if` of the jobs that run `make all`, and the pull request types that bring a
# draft back when it is marked ready — without `ready_for_review` a job skipped on a draft stays skipped, which a
# required check reads as green.
DRAFT_SKIP_IF = "github.event_name != 'pull_request' || github.event.pull_request.draft != true"
DRAFT_PULL_REQUEST = "${{ github.event_name == 'pull_request' && github.event.pull_request.draft == true }}"
PULL_REQUEST_TYPES = ("opened", "synchronize", "reopened", "ready_for_review")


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


def validate_shards(shards, path):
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
        for key in SHARD_KEYS:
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
        result.append((name, _validate_shard_targets(shard["targets"], path, where + ".targets", taken)))
    return tuple(result)


def validate_gate_switches(block, path):
    """The `gate` block: an object of GATE_SWITCHES, each `true` or `false`; an absent switch is `false`."""
    _require_object(block, path, GATE_BLOCK)
    _refuse_unknown(block, GATE_SWITCHES, path, GATE_BLOCK)
    for key in GATE_SWITCHES:
        if key in block and type(block[key]) is not bool:
            _fail(path, "%s.%s" % (GATE_BLOCK, key), "must be `true` or `false`")
    return {key: block.get(key, False) for key in GATE_SWITCHES}


DEFAULT_GATE_SWITCHES = dict.fromkeys(GATE_SWITCHES, False)


def gate_concurrency_lines(config):
    if not config["gate"][CANCEL_SUPERSEDED]:
        return ()
    return ("concurrency:", "  group: " + CONCURRENCY_GROUP, "  cancel-in-progress: " + CONCURRENCY_CANCEL)


def pull_request_types_lines(config):
    if not config["gate"][SKIP_DRAFT]:
        return ()
    return ("types: [%s]" % ", ".join(PULL_REQUEST_TYPES),)


def _draft_skip(config):
    """The job-level `if` of a job that runs `make all`: on the gate job, or on every gate-shard leg."""
    return ("  if: " + DRAFT_SKIP_IF,) if config["gate"][SKIP_DRAFT] else ()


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
        return ("- if: " + _role_if["gate"], "  run: make all")
    # The leg's targets go through env, never into `run`: a matrix value
    # interpolated into a script is a script the matrix writes.
    return ("- if: " + _role_if["gate"], "  run: make gate-shard",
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
