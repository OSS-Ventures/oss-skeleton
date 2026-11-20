"""The `gate` block's proof switches in .skeleton/project.json, validated and rendered: what lets gate.yml skip
work a proof already covers, and the two jobs a project may turn off.

`skip_tested_tree` — a push to main whose exact tree a pull request run tested in full, or whose head a GitHub
App's check proved, skips its harness, action pins and (when that run ran it green) make all, and a nightly run
catches up (a local attestation is a Mac arm64 run, so it is never recorded: its push runs the harness); `skip_when_checked_by` and
`skip_when_attested` — a pull request head another gate already passed, read by a GitHub App's check run or a
developer's local attestation, skips its harness and make all; `route_harness` and `harness_inputs` — a change
touching no harness input runs the doc checks or nothing; `skip_make_all_job` and `skip_flake_check_job` — jobs a
project runs elsewhere, or not at all.

Loaded by `.skeleton/render` from its own directory, after render_gate.py, whose shapes and key names it reads
(`bind` hands it over as GATE). The scripts the rendered steps run are other files (.github/scripts/gate-verdict,
tested-tree, harness-route and harness-inputs): this module writes only the lines that run them.
"""
import re

_fail = _require_list = _require_object = _refuse_unknown = _check_text = _yaml_quote = _gate = None


def bind(host):
    """Take the renderer's shared helpers and render_gate.py; called once, before anything here is used."""
    global _fail, _require_list, _require_object, _refuse_unknown, _check_text, _yaml_quote, _gate
    _fail = host["_fail"]
    _require_list = host["_require_list"]
    _require_object = host["_require_object"]
    _refuse_unknown = host["_refuse_unknown"]
    _check_text = host["check_text"]
    _yaml_quote = host["yaml_quote"]
    _gate = host["GATE"]


# --- validation ------------------------------------------------------------------
# skip_when_checked_by: exactly a GitHub App's numeric id and the name of the check run it posts on a head.
CHECKED_BY_KEYS = ("app_id", "check")
MAX_APP_ID = 2 ** 31 - 1
MAX_CHECK_NAME_LENGTH = 100
CHECK_NAME_FIRST_RE = re.compile(r"[A-Za-z0-9]")
CHECK_NAME_CHAR_RE = re.compile(r"[A-Za-z0-9 ._/()-]")
CHECK_NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9 ._/()-]{0,%d}" % (MAX_CHECK_NAME_LENGTH - 1))
# harness_inputs: the skip_paths grammar, protected roots allowed (each is an input already).
MAX_HARNESS_INPUTS = 32


def _validate_checked_by(value, path):
    where = "%s.%s" % (_gate.GATE_BLOCK, _gate.SKIP_WHEN_CHECKED_BY)
    _require_object(value, path, where)
    _refuse_unknown(value, CHECKED_BY_KEYS, path, where)
    for key in CHECKED_BY_KEYS:
        if key not in value:
            _fail(path, where, "`%s` is required" % key)
    app_id = value["app_id"]
    if type(app_id) is not int or not 1 <= app_id <= MAX_APP_ID:
        _fail(path, where + ".app_id", "must be an integer from 1 to %d: the GitHub App's id, which a check "
                                       "run carries, never its name" % MAX_APP_ID)
    here = where + ".check"
    check = _check_text(value["check"], path, here, allow_empty=False)
    if len(check) > MAX_CHECK_NAME_LENGTH:
        _fail(path, here, "is longer than %d characters (MAX_CHECK_NAME_LENGTH)" % MAX_CHECK_NAME_LENGTH)
    if not CHECK_NAME_FIRST_RE.fullmatch(check[0]):
        _fail(path, here, "must open with a letter or digit")
    bad = next((char for char in check if not CHECK_NAME_CHAR_RE.fullmatch(char)), None)
    if bad is not None:
        _fail(path, here, "`%s` is refused: a check name holds letters, digits, spaces and `._/()-`" % bad)
    if check.endswith(" "):
        _fail(path, here, "ends with a space, which no check run's name does")
    assert CHECK_NAME_RE.fullmatch(check)
    return {"app_id": app_id, "check": check}


def _validate_harness_inputs(globs, path, read):
    where = "%s.%s" % (_gate.GATE_BLOCK, _gate.HARNESS_INPUTS)
    _require_list(globs, path, where)
    if len(globs) > MAX_HARNESS_INPUTS:
        _fail(path, where, "holds %d globs, more than the %d a project may list (MAX_HARNESS_INPUTS)"
              % (len(globs), MAX_HARNESS_INPUTS))
    seen = {}
    for i, glob in enumerate(globs):
        here = "%s[%d]" % (where, i)
        # The skip_paths grammar, without its protected roots: a path that always runs the gate is an input already.
        _gate._validate_skip_glob(glob, path, here, protected=False)
        if glob in seen:
            _fail(path, here, "`%s` is already listed at %s" % (glob, seen[glob]))
        seen[glob] = here
    if globs and not read:
        _fail(path, where, "nothing reads it: it adds to the harness inputs `route_harness`, `skip_when_checked_by` "
                           "and `skip_when_attested` classify a change by, and none of them is set")
    return tuple(globs)


def validate_proof(block, path, switches, sharded):
    """What the `gate` block's proof keys add to render_gate.py's validated `switches` (its booleans, skip_paths
    and cache already read): SKIP_WHEN_CHECKED_BY and HARNESS_INPUTS, and every refusal across keys."""
    g = _gate
    checked = _validate_checked_by(block[g.SKIP_WHEN_CHECKED_BY], path) if g.SKIP_WHEN_CHECKED_BY in block else None
    read = switches[g.ROUTE_HARNESS] or checked is not None or switches[g.SKIP_WHEN_ATTESTED]
    inputs = _validate_harness_inputs(block[g.HARNESS_INPUTS], path, read) if g.HARNESS_INPUTS in block else ()
    if switches[g.SKIP_WHEN_ATTESTED] and not switches[g.SKIP_DRAFT]:
        _fail(path, "%s.%s" % (g.GATE_BLOCK, g.SKIP_WHEN_ATTESTED),
              "needs `skip_draft_gate`: the attestation is posted after the push, so only the run marking the pull "
              "request ready for review starts can read it")
    if switches[g.SKIP_MAKE_ALL_JOB]:
        for named, what in ((sharded, "`shards`"), (switches[g.SKIP_PATHS], "`gate.skip_paths`"),
                            (switches[g.GATE_CACHE], "`gate.cache`")):
            if named:
                _fail(path, "%s.%s" % (g.GATE_BLOCK, g.SKIP_MAKE_ALL_JOB),
                      "refused beside %s, which shapes the make all job this switch never runs" % what)
    return {g.SKIP_WHEN_CHECKED_BY: checked, g.HARNESS_INPUTS: inputs}


# --- the gate decision (decide) ----------------------------------------------------
DECIDE_JOB = "decide"
DECIDE_NAME = "gate decision"
VERDICT_SCRIPT = ".github/scripts/gate-verdict"
TESTED_SCRIPT = ".github/scripts/tested-tree"
# What the verdict reads, from the event's base commit and nothing else: never a file the pull request changed.
VERDICT_FILES = (VERDICT_SCRIPT, ".github/scripts/harness-inputs", ".skeleton/manifest", ".skeleton/project.json")
SCRIPT_TIMEOUT_MINUTES = 2
DECISION_TIMEOUT_MINUTES = 5
PR_EVENT = "github.event_name == 'pull_request'"
NOT_PR_EVENT = "github.event_name != 'pull_request'"
DRAFT_READY = " && github.event.pull_request.draft != true"
# The run's own token, read-only by the decision job's permissions; the same expression on both scripts' steps.
TOKEN = "${{ github.token }}"
VERDICT_ENV = (
    ("GH_TOKEN", TOKEN),
    ("VERDICT_HEAD_SHA", "${{ github.event.pull_request.head.sha }}"),
    ("VERDICT_HEAD_REPO", "${{ github.event.pull_request.head.repo.full_name }}"),
    ("VERDICT_BASE_REF", "${{ github.base_ref }}"),
    ("VERDICT_BASE_SHA", "${{ github.event.pull_request.base.sha }}"),
    ("VERDICT_DEFAULT_BRANCH", "${{ github.event.repository.default_branch }}"),
)
TESTED_ENV = (
    ("GH_TOKEN", TOKEN),
    ("BEFORE", "${{ github.event.before }}"),
    ("SKELETON_DEFAULT_BRANCH", "${{ github.event.repository.default_branch }}"),
    ("SKELETON_SKIP_TESTED_TREE", "${{ vars.SKELETON_SKIP_TESTED_TREE }}"),
)
BASE_REF_EXPRESSION = "${{ github.event.pull_request.base.sha }}"


def _decide_if(config):
    """The decision job's own `if`: the events its halves read, and never a draft under skip_draft_gate."""
    draft = config["gate"][_gate.SKIP_DRAFT]
    verdict, tested = _gate.verdict_rendered(config), config["gate"][_gate.SKIP_TESTED_TREE]
    if verdict and tested:
        return _gate.DRAFT_SKIP_IF if draft else None
    if verdict:
        return PR_EVENT + (DRAFT_READY if draft else "")
    return NOT_PR_EVENT


def _env_lines(pairs, indent):
    return ["%s%s: %s" % (indent, key, value) for key, value in pairs]


def _verdict_steps(config):
    gate = config["gate"]
    checked = gate[_gate.SKIP_WHEN_CHECKED_BY]
    env = list(VERDICT_ENV)
    if checked is not None:
        env += [("VERDICT_APP_ID", _yaml_quote(str(checked["app_id"]))), ("VERDICT_APP_CHECK", _yaml_quote(checked["check"]))]
    if gate[_gate.SKIP_WHEN_ATTESTED]:
        env.append(("VERDICT_ATTEST", _yaml_quote("true")))
    if gate[_gate.HARNESS_INPUTS]:
        env.append(("VERDICT_EXTRA_INPUTS", _yaml_quote(" ".join(gate[_gate.HARNESS_INPUTS]))))
    lines = ["    # A pull request: is its head already gated (.github/scripts/gate-verdict)? The script and",
             "    # what it classifies by come from the event's base commit, never from the pull request.",
             "    - if: " + PR_EVENT,
             "      uses: " + _gate.CHECKOUT,
             "      with:",
             "        ref: " + BASE_REF_EXPRESSION,
             "        sparse-checkout: |"]
    lines += ["          " + name for name in VERDICT_FILES]
    lines += ["        sparse-checkout-cone-mode: false",
              "        persist-credentials: false",
              "    - id: verdict",
              "      if: " + PR_EVENT,
              "      continue-on-error: true",
              "      timeout-minutes: %d" % SCRIPT_TIMEOUT_MINUTES,
              "      run: bash " + VERDICT_SCRIPT,
              "      env:"]
    return lines + _env_lines(env, "        ")


def _tested_steps():
    lines = ["    # A push or the nightly: was this exact tree tested in full by its pull request (.github/scripts/",
             "    # tested-tree)? The pushed commit's own copy, which refuses a commit changing the mechanism.",
             "    - if: " + NOT_PR_EVENT,
             "      uses: " + _gate.CHECKOUT,
             "      with:",
             "        fetch-depth: 2",
             "        persist-credentials: false",
             "    - id: tested",
             "      if: " + NOT_PR_EVENT,
             "      continue-on-error: true",
             "      timeout-minutes: %d" % SCRIPT_TIMEOUT_MINUTES,
             "      run: bash " + TESTED_SCRIPT,
             "      env:"]
    return lines + _env_lines(TESTED_ENV, "        ")


PROOF_OUTPUTS = ("gated", "source", "tree")


def decide_outputs(config):
    """((output, expression), ...): each skip the decision job hands the jobs that need it. A step that did not run
    leaves its output empty, so `||` takes the one that ran, and an empty value runs every job."""
    verdict, tested = _gate.verdict_rendered(config), config["gate"][_gate.SKIP_TESTED_TREE]
    outputs = []
    for output, tested_output in ((_gate.SKIP_HARNESS_OUTPUT, "skip"), (_gate.SKIP_MAKE_ALL_OUTPUT, "skip_make_all")):
        reads = (["steps.verdict.outputs.gated"] if verdict else []) + (["steps.tested.outputs." + tested_output] if tested else [])
        outputs.append((output, "${{ %s }}" % " || ".join(reads)))
    if tested:
        outputs.append((_gate.SKIP_PINS_OUTPUT, "${{ steps.tested.outputs.skip }}"))
    if tested and verdict:
        # What the recorder reads when the harness was skipped behind a proof: the verdict, its source and the tree.
        outputs += [(name, "${{ steps.verdict.outputs.%s }}" % name) for name in PROOF_OUTPUTS]
    return tuple(outputs)


def decide_permissions(config):
    """The decision job's read-only permissions, each one only with the switch whose script needs it."""
    gate = config["gate"]
    perms = ["contents: read"]
    if gate[_gate.SKIP_TESTED_TREE]:
        perms += ["actions: read", "pull-requests: read"]
    if gate[_gate.SKIP_WHEN_CHECKED_BY] is not None:
        perms.append("checks: read")
    if gate[_gate.SKIP_WHEN_ATTESTED]:
        perms.append("statuses: read")
    return tuple(perms)


def decide_job_lines(config):
    """The gate decision job, first in `jobs`, rendered when a switch reads a proof; nothing otherwise."""
    if not _gate.decide_rendered(config):
        return ()
    lines = ["# gate.skip_tested_tree, gate.skip_when_checked_by, gate.skip_when_attested (.skeleton/project.json,",
             "# docs/project-json.md § Cheaper pull request runs): may this run skip work a proof already covers? It",
             "# reads the change, never runs it. Never a required check, and only an output of exactly `true`",
             "# skips: a decision that failed, was skipped or was cancelled leaves its outputs empty, and every",
             "# job reading them runs (each opens its condition with always()).",
             DECIDE_JOB + ":",
             "  name: " + DECIDE_NAME]
    condition = _decide_if(config)
    if condition:
        lines.append("  if: " + condition)
    lines += ["  " + _gate.small_runs_on_lines(config)[0],
              "  timeout-minutes: %d" % DECISION_TIMEOUT_MINUTES,
              "  # A job's permissions replace the workflow's: each read below only with the switch that needs it.",
              "  permissions:"]
    lines += ["    " + perm for perm in decide_permissions(config)]
    lines.append("  outputs:")
    lines += ["    %s: %s" % pair for pair in decide_outputs(config)]
    lines.append("  steps:")
    if _gate.verdict_rendered(config):
        lines += _verdict_steps(config)
    if config["gate"][_gate.SKIP_TESTED_TREE]:
        lines += _tested_steps()
    return tuple(lines) + ("",)


# --- the tested-tree recorder and the nightly ----------------------------------------
NIGHTLY_CRON = "23 4 * * *"
RECORDER_JOB = "tested-tree"
RECORDER_NAME = "tested tree"
UPLOAD_ARTIFACT = "actions/upload-artifact@043fb46d1a93c77aae656e7c1c64a875d1fc6a0a # v7.0.1"
ARTIFACT_PREFIX = "gate-tested-"
ARTIFACT_RETENTION_DAYS = 7
RECORDER_TIMEOUT_MINUTES = 5
# Only a pull request whose harness ran in full (or, with a proof switch, was skipped behind an App check) and whose
# action pins passed leaves a record: anything less, and the push to main runs everything. `== 'true'` here, never `!= 'false'`: recording needs positive proof.
# make all must have passed too (the sharded form: its legs as well): a "Re-run failed jobs" after a red make all
# would otherwise leave this attempt's `-a1` beside the first attempt's `-a0`, and the push needs exactly one record.
# Except with skip_make_all_job: that job never runs, so the recorder waits for nothing of it and records `-a0`.
RECORD_IF_HEAD = ("${{ always() && github.event_name == 'pull_request' && needs.harness.result == 'success'"
                  " && needs.harness.outputs.full == 'true' && needs.action-pins.result == 'success'")


def make_all_job_off(config):
    return bool(config["gate"][_gate.SKIP_MAKE_ALL_JOB])


def _make_all_ok(config):
    if make_all_job_off(config):
        return ""
    return " && needs.gate.result == 'success'" + (" && needs.gate-shard.result == 'success'" if config["shards"] else "")


# With a proof switch (the decision reads one), a pull request whose harness was skipped behind the App's check records
# its tree too: decide succeeded, said `gated` with exactly `true`, named `app` as its source, and the harness did not
# run. A local attestation is never recorded (a Mac arm64 run, not CI's amd64 one): gate-verdict names `app` first when
# both sources hold, so `source == 'app'` means the App's check really proved the head. `needs.decide.result` is a job
# result, never PR-controlled; a decision that failed, was skipped or was cancelled records nothing.
PROOF_RECORD = ("needs.decide.result == 'success' && needs.decide.outputs.gated == 'true'"
                " && needs.decide.outputs.source == 'app' && needs.harness.result == 'skipped'")
RECORD_IF_PROOF_HEAD = ("${{ always() && github.event_name == 'pull_request' && needs.action-pins.result == 'success'"
                        " && ((needs.harness.result == 'success' && needs.harness.outputs.full == 'true'")


# gate.route_harness: a pull request whose harness the router cut (scope exactly `none` or `docs`, read off the harness
# job's output, never PR-controlled) ran `make all` in full, which alone proves the tree: it records `-route`, and the push
# skips make all alone. Only with the make all job on (an off job leaves no proof, so no `-a0-route` exists), only after a
# harness job that succeeded, and never beside a gated App proof (decide said exactly `false`).
ROUTE_CUT = "needs.harness.outputs.scope == 'none' || needs.harness.outputs.scope == 'docs'"
ROUTE_DECIDED = "needs.decide.result == 'success' && needs.decide.outputs.gated == 'false'"


def route_ran(config):
    """make all really ran (not an unfilled gate, not a skip_paths run): the route record is only `-a1`, so a run where it did not
    is skipped here rather than left to the name script's guard, which would fail the job."""
    return "needs.%s.outputs.ran == 'true'" % ("gate-shard" if config["shards"] else "gate")


def route_record_on(config):
    return bool(config["gate"][_gate.ROUTE_HARNESS]) and not make_all_job_off(config)


def record_if(config):
    route = route_record_on(config)
    if not _gate.verdict_rendered(config):
        if route:
            return ("${{ always() && github.event_name == 'pull_request' && needs.harness.result == 'success'"
                    " && (needs.harness.outputs.full == 'true' || ((" + ROUTE_CUT + ") && " + route_ran(config) + ")) && needs.action-pins.result == 'success'"
                    + _make_all_ok(config) + " }}")
        return RECORD_IF_HEAD + _make_all_ok(config) + " }}"
    cut = (") || (needs.harness.result == 'success' && (" + ROUTE_CUT + ") && " + ROUTE_DECIDED + _make_all_ok(config)
           + " && " + route_ran(config)) if route else ""
    return RECORD_IF_PROOF_HEAD + _make_all_ok(config) + cut + ") || (" + PROOF_RECORD + ")) }}"


# The record's source: `ci` when this run's harness ran in full (no suffix, the original name), `app` when the App's
# check gated it, read from decide's output and checked against this closed set before it names anything (`attest`,
# or anything else, records nothing).
RECORD_SOURCES = ("ci", "app", "route")
NAME_SCRIPT_CI = (
    '[[ $TREE =~ ^[0-9a-f]{40}$ ]] || { echo "no valid tree: nothing to record"; exit 1; }',
    "case $RAN in 1) ;; *) RAN=0 ;; esac",
    'echo "name=%s$TREE-a$RAN" >> "$GITHUB_OUTPUT"' % ARTIFACT_PREFIX,
    'echo "$TREE" > "$RUNNER_TEMP/gate-tested-tree.txt"')
NAME_SCRIPT_PROOF = (
    "case $SOURCE in",
    "  ci) TREE=$CI_TREE; SUFFIX= ;;",
    "  app) TREE=$PROOF_TREE; SUFFIX=-$SOURCE ;;",
    '  *) echo "no valid source: nothing to record"; exit 1 ;;',
    "esac",
    '[[ $TREE =~ ^[0-9a-f]{40}$ ]] || { echo "no valid tree: nothing to record"; exit 1; }',
    "case $RAN in 1) ;; *) RAN=0 ;; esac",
    'echo "name=%s$TREE-a$RAN$SUFFIX" >> "$GITHUB_OUTPUT"' % ARTIFACT_PREFIX,
    'echo "$TREE" > "$RUNNER_TEMP/gate-tested-tree.txt"')


# With gate.route_harness the closed set gains `route`: a cut harness proved nothing, so the record is only ever `-a1`
# (make all ran green on the tree); the script refuses it otherwise, whatever the condition said.
ROUTE_RAN_GUARD = '[[ $RAN == 1 ]] || { echo "make all did not run: no route record"; exit 1; }'
NAME_SCRIPT_CI_ROUTE = (
    "case $SOURCE in",
    "  ci) SUFFIX= ;;",
    "  route) SUFFIX=-route; " + ROUTE_RAN_GUARD + " ;;",
    '  *) echo "no valid source: nothing to record"; exit 1 ;;',
    "esac",) + NAME_SCRIPT_CI[:1] + NAME_SCRIPT_CI[1:2] + (
    'echo "name=%s$TREE-a$RAN$SUFFIX" >> "$GITHUB_OUTPUT"' % ARTIFACT_PREFIX,
    NAME_SCRIPT_CI[3])
NAME_SCRIPT_PROOF_ROUTE = (
    "case $SOURCE in",
    "  ci) TREE=$CI_TREE; SUFFIX= ;;",
    "  app) TREE=$PROOF_TREE; SUFFIX=-$SOURCE ;;",
    "  route) TREE=$CI_TREE; SUFFIX=-route; " + ROUTE_RAN_GUARD + " ;;",
    '  *) echo "no valid source: nothing to record"; exit 1 ;;') + NAME_SCRIPT_PROOF[4:]
SOURCE_ROUTE = "needs.harness.outputs.full == 'true' && 'ci' || "


def schedule_trigger_lines(config):
    if not config["gate"][_gate.SKIP_TESTED_TREE]:
        return ()
    return ("# gate.skip_tested_tree: a nightly run of main, a full run once pushes skip a tested tree",
            "# and nothing while that skip is not live (.github/scripts/tested-tree).",
            "schedule:",
            "  - cron: '%s'" % NIGHTLY_CRON)


def tested_tree_job_lines(config):
    """The recorder, last in `jobs`: the tree a pull request run tested in full (or an App check proved), as an artifact
    a push reads back."""
    if not config["gate"][_gate.SKIP_TESTED_TREE]:
        return ()
    leg = "gate-shard" if config["shards"] else "gate"
    needs = "[harness, gate-shard, gate, action-pins]" if config["shards"] else "[harness, gate, action-pins]"
    proof = _gate.verdict_rendered(config)
    ran = "${{ needs.gate.result == 'success' && needs.%s.outputs.ran == 'true' && '1' || '0' }}" % leg
    if make_all_job_off(config):
        needs, ran = "[harness, action-pins]", "'0'"
    route = route_record_on(config)
    if proof:
        needs = needs[:-1] + ", decide]"
        script = NAME_SCRIPT_PROOF_ROUTE if route else NAME_SCRIPT_PROOF
        source = SOURCE_ROUTE + "needs.decide.outputs.source == 'app' && 'app' || 'route'" if route else SOURCE_ROUTE + "needs.decide.outputs.source"
        env = ("        SOURCE: ${{ %s }}" % source,
               "        CI_TREE: ${{ needs.harness.outputs.tree }}",
               "        PROOF_TREE: ${{ needs.decide.outputs.tree }}",
               "        RAN: " + ran)
    elif route:
        script = NAME_SCRIPT_CI_ROUTE
        env = ("        SOURCE: ${{ %s'route' }}" % SOURCE_ROUTE, "        TREE: ${{ needs.harness.outputs.tree }}", "        RAN: " + ran)
    else:
        script = NAME_SCRIPT_CI
        env = ("        TREE: ${{ needs.harness.outputs.tree }}", "        RAN: " + ran)
    what = ("# gate.skip_tested_tree: what this pull request run proved — the tree its harness tested in full, or",
            "# the head an App check proved (the source is in the name; an attestation is never recorded) — and whether",
            "# make all ran green on it — kept as an artifact the push to main reads back") if proof else (
            "# gate.skip_tested_tree: what this pull request run tested in full — the tree its harness checked",
            "# out, and whether make all ran green on it — kept as an artifact the push to main reads back")
    return ("",
            *what,
            "# (.github/scripts/tested-tree) to skip a run that would only repeat this one. It checks nothing",
            "# out and runs no code of the pull request. Never a required check: continue-on-error keeps the",
            "# run's conclusion, and no record only means the push runs everything.",
            RECORDER_JOB + ":",
            "  name: " + RECORDER_NAME,
            "  needs: " + needs,
            "  if: " + record_if(config),
            "  " + _gate.small_runs_on_lines(config)[0],
            "  timeout-minutes: %d" % RECORDER_TIMEOUT_MINUTES,
            "  continue-on-error: true",
            "  steps:",
            "    - id: name",
            "      name: Name the record",
            "      run: |") + tuple("        " + line for line in script) + ("      env:",) + env + (
            "    - uses: " + UPLOAD_ARTIFACT,
            "      with:",
            "        name: ${{ steps.name.outputs.name }}",
            "        path: ${{ runner.temp }}/gate-tested-tree.txt",
            "        retention-days: %d" % ARTIFACT_RETENTION_DAYS,
            "        if-no-files-found: error",
            "        overwrite: true")


def harness_tree_lines(config):
    """Right after the harness checkout: the tree this run tests, which the recorder names its artifact by."""
    if not config["gate"][_gate.SKIP_TESTED_TREE]:
        return ()
    note = ("# gate.skip_tested_tree: the tree this run checks out, recorded below when the harness runs in full"
            + ("; a head the App's check gated is recorded from decide's tree instead." if _gate.verdict_rendered(config) else "."))
    return (note,
            "- id: tree",
            "  name: Which tree does this run test?",
            "  run: |",
            "    t=$(git rev-parse 'HEAD^{tree}' 2>/dev/null) || t=",
            '    if [[ $t =~ ^[0-9a-f]{40}$ ]]; then echo "tree=$t" >> "$GITHUB_OUTPUT"; fi')


def harness_full_lines(config):
    """After `make harness`, under its condition: the harness ran in full, which alone lets the recorder record."""
    if not config["gate"][_gate.SKIP_TESTED_TREE]:
        return ()
    condition = ("  if: " + ROUTE_RUN_IF,) if config["gate"][_gate.ROUTE_HARNESS] else ()
    return ("- id: full", "  name: The harness ran in full") + condition + ('  run: echo "full=true" >> "$GITHUB_OUTPUT"',)


def gate_ran_lines(config):
    """After the make all job's final run, under its condition: make all ran, which the recorder's flag reads."""
    gate = config["gate"]
    if not gate[_gate.SKIP_TESTED_TREE] or gate[_gate.SKIP_MAKE_ALL_JOB]:
        return ()
    return ("- id: ran",
            "  if: " + _gate.gate_step_if(config),
            "  name: make all ran",
            '  run: echo "ran=true" >> "$GITHUB_OUTPUT"')


# --- routing the harness ------------------------------------------------------------
ROUTE_STEP_ID = "route"
ROUTE_STEP_NAME = "Does this change touch a harness input?"
ROUTE_INSTALL_IF = "steps.route.outputs.scope != 'none'"
ROUTE_RUN_IF = "steps.route.outputs.scope != 'docs' && steps.route.outputs.scope != 'none'"
ROUTE_DOCS_IF = "steps.route.outputs.scope == 'docs'"
ROUTE_ENV = (
    ("SKELETON_EVENT_NAME", "${{ github.event_name }}"),
    ("SKELETON_BASE_REF", "${{ github.base_ref }}"),
    ("SKELETON_DEFAULT_BRANCH", "${{ github.event.repository.default_branch }}"),
    ("SKELETON_BEFORE", "${{ github.event.before }}"),
)
# The router's step, mirrored whole by .github/scripts/workflows.test.sh (ROUTE_SCRIPT): anything it does not print
# exactly as `docs` or `none` runs the whole harness.
ROUTE_SCRIPT = r'''# gate.route_harness: the router, the classifier, the manifest and project.json are read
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
echo "harness scope: $scope ($(tail -n 1 "$RUNNER_TEMP/skeleton-route.log" 2>/dev/null))" >>"$GITHUB_STEP_SUMMARY"'''


def harness_fetch_depth_lines(config):
    if not config["gate"][_gate.ROUTE_HARNESS]:
        return ()
    return ("# Depth 2: the commit this run checks out and its first parent, which the router",
            "# below reads its scripts from.",
            "fetch-depth: 2")


def harness_route_lines(config):
    """Right after the harness checkout (and the tree step): which part of the harness this change needs."""
    if not config["gate"][_gate.ROUTE_HARNESS]:
        return ()
    head = ("# gate.route_harness (.skeleton/project.json, docs/project-json.md § Cheaper pull request runs): a change that",
            "# touches no harness input runs the doc checks when it changes a doc, and nothing otherwise; any",
            "# other change, or any doubt, runs the whole harness.",
            "- id: " + ROUTE_STEP_ID,
            "  name: " + _yaml_quote(ROUTE_STEP_NAME),
            "  env:") + tuple(_env_lines(ROUTE_ENV, "    ")) + ("  run: |",)
    return head + tuple(("    " + line) if line else "" for line in ROUTE_SCRIPT.split("\n"))


def harness_install_if_lines(config):
    """On the harness job's install step: PyYAML and ruff serve the whole harness and the doc checks alike."""
    return ("if: " + ROUTE_INSTALL_IF,) if config["gate"][_gate.ROUTE_HARNESS] else ()


def harness_run_if_lines(config):
    return ("if: " + ROUTE_RUN_IF,) if config["gate"][_gate.ROUTE_HARNESS] else ()


def harness_docs_lines(config):
    if not config["gate"][_gate.ROUTE_HARNESS]:
        return ()
    return ("- if: " + ROUTE_DOCS_IF,
            "  name: The doc checks alone",
            "  run: make harness-docs")
