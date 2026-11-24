"""The optional `release_tags` block of .skeleton/project.json: validated and rendered here.

    "release_tags": {"workflow": ".github/workflows/<file>.yml", "kinds": ["staging", "preprod", "production"],
                     "required_jobs": ["<job name>", ...], "skip_default_branch_push": <bool>,
                     "skip_pull_requests": <bool>, "on_demand_packages_token": <bool>,
                     "skip_on_demand_flake_check": <bool>}

The one table of tag kinds (KINDS), the validator of the block, and the one reader the scripts call.
`.skeleton/render` loads this module from its own directory and hands over the helpers it shares with the
rest of the schema through `bind`. `workflow`, `kinds` and `required_jobs` are required, in that order;
`skip_default_branch_push`, `skip_pull_requests`, `on_demand_packages_token` and `skip_on_demand_flake_check` are false when absent; any other key is refused. When `workflow` is GATE_WORKFLOW the
job list must hold VERDICT_JOB. The block is refused beside `gate.skip_make_all_job` (a tag's run must run
make all) and beside `gate.skip_tested_tree` (that switch's nightly and skipped pushes have no place here).
`skip_pull_requests` needs `skip_default_branch_push` (the mode runs gate.yml on a tag alone) and is refused beside
the eight gate keys of TAGS_ONLY_REFUSED, each named with its reason; with it true, gate.yml renders no
`pull_request` trigger and no flake check, and runs on a release tag alone.
`on_demand_packages_token` needs `skip_pull_requests` and a toolchain step with `packages_token` (the caller
passes whether one exists): the on-demand gate run then hands its own read-only token to that step, as gate.yml does.
`skip_on_demand_flake_check` needs `skip_pull_requests`: the on-demand run then renders no flake check (docs/release-tags.md).
A staging tag's eight digits are checked for their shape only, not as a calendar date. Schema v3 only.

The reader, one flag of three:

    python3 -I .skeleton/render_tags.py --declaration <project.json>
    python3 -I .skeleton/render_tags.py --kind <tag name>
    python3 -I .skeleton/render_tags.py --select <kind>     (tag names on stdin, one per line)

--declaration loads the whole file with render's own strict loader and prints one JSON line: workflow, kinds
(in KINDS order), required_jobs, skip_default_branch_push, skip_pull_requests, on_demand_packages_token, skip_on_demand_flake_check and `checks`, [[workflow, [jobs]]] followed by
[GATE_WORKFLOW, [VERDICT_JOB]] when `workflow` is another file. Exit 0 when valid; 1 when the block is absent
(nothing on stdout, one line on stderr); 2 for an invalid or unreadable file or block. --kind prints the kind of
one name and exits 0, or exits 1 with nothing on stdout; it reads no config. --select prints, in input order, the
names of stdin (UTF-8, split on newline only) whose kind is the one given: exit 0, even when none matches; 1 for a
kind outside KINDS; 2 for stdin that is not UTF-8. A usage error exits 2.
"""
import argparse
import collections
import importlib.machinery
import importlib.util
import json
import os
import re
import sys
import types

_fail = _check_text = _require_object = _require_list = _refuse_unknown = GATE = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_release_tags`."""
    global _fail, _check_text, _require_object, _require_list, _refuse_unknown, GATE
    _fail = host["_fail"]
    _check_text = host["check_text"]
    _require_object = host["_require_object"]
    _require_list = host["_require_list"]
    _refuse_unknown = host["_refuse_unknown"]
    GATE = host["GATE"]


# `exact` is used with fullmatch; `push_filter` is the glob a workflow's `on.push.tags` carries (GitHub's
# patterns cannot say "no leading zero" in full, so the workflow filters coarsely and `exact` decides).
Kind = collections.namedtuple("Kind", ("exact", "push_filter"))
_SEMVER = r"v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)"
KINDS = types.MappingProxyType(collections.OrderedDict((
    ("staging", Kind(re.compile(r"staging-[0-9]{8}-[1-9][0-9]*"), "staging-" + "[0-9]" * 8 + "-[1-9]*")),
    ("preprod", Kind(re.compile(_SEMVER + r"-rc[1-9][0-9]*"), "v[0-9]+.[0-9]+.[0-9]+-rc[1-9]*")),
    ("production", Kind(re.compile(_SEMVER), "v[0-9]+.[0-9]+.[0-9]+")),
)))

BLOCK = "release_tags"
SKIP_PULL_REQUESTS = "skip_pull_requests"
ON_DEMAND_PACKAGES_TOKEN = "on_demand_packages_token"
SKIP_ON_DEMAND_FLAKE_CHECK = "skip_on_demand_flake_check"
BLOCK_KEYS = ("workflow", "kinds", "required_jobs", "skip_default_branch_push", SKIP_PULL_REQUESTS,
              ON_DEMAND_PACKAGES_TOKEN, SKIP_ON_DEMAND_FLAKE_CHECK)
REQUIRED_KEYS = ("workflow", "kinds", "required_jobs")
GATE_WORKFLOW = ".github/workflows/gate.yml"
VERDICT_JOB = "tag verdict"
TAG_VERDICT_JOB = "tag-verdict"
CI_TAG_SCRIPT = ".github/scripts/ci-tag"
TAG_VERDICT_TIMEOUT_MINUTES = 10
MAX_REQUIRED_JOBS = 64
MAX_JOB_NAME_LENGTH = 100
WORKFLOW_RE = re.compile(r"\.github/workflows/[A-Za-z0-9][A-Za-z0-9._-]{0,63}\.ya?ml")
EXIT_OK, EXIT_ABSENT, EXIT_ERROR = 0, 1, 2


def kind_of(name):
    """The one kind whose `exact` pattern matches the whole of `name`, or None."""
    for kind, spec in KINDS.items():
        if spec.exact.fullmatch(name):
            return kind
    return None


def _workflow(value, path):
    where = BLOCK + ".workflow"
    _check_text(value, path, where)
    if not WORKFLOW_RE.fullmatch(value):
        _fail(path, where, "%r is not a workflow file" % value)
    return value


def _unique_list(value, path, key, noun, limit=None):
    where = "%s.%s" % (BLOCK, key)
    _require_list(value, path, where)
    if not value:
        _fail(path, where, "must name at least one %s" % noun)
    if limit is not None and len(value) > limit:
        _fail(path, where, "holds %d %ss, more than the %d" % (len(value), noun, limit))
    return where


def _kinds(value, path):
    where = _unique_list(value, path, "kinds", "kind")
    seen = {}
    for i, name in enumerate(value):
        here = "%s[%d]" % (where, i)
        _check_text(name, path, here)
        if name not in KINDS:
            _fail(path, here, "`%s` is not a kind: staging, preprod or production" % name)
        if name in seen:
            _fail(path, here, "`%s` is already listed at %s[%d]" % (name, where, seen[name]))
        seen[name] = i
    return tuple(kind for kind in KINDS if kind in seen)


def _required_jobs(value, path, workflow):
    where = _unique_list(value, path, "required_jobs", "job", MAX_REQUIRED_JOBS)
    seen = {}
    for i, job in enumerate(value):
        here = "%s[%d]" % (where, i)
        _check_text(job, path, here, allow_empty=False)
        if len(job) > MAX_JOB_NAME_LENGTH:
            _fail(path, here, "is longer than %d characters" % MAX_JOB_NAME_LENGTH)
        if job != job.strip(" "):
            _fail(path, here, "starts or ends with a space")
        if job in seen:
            _fail(path, here, "`%s` is already listed at %s[%d]" % (job, where, seen[job]))
        seen[job] = i
    if workflow == GATE_WORKFLOW and VERDICT_JOB not in seen:
        _fail(path, where, "must hold `%s` when `workflow` is %s" % (VERDICT_JOB, GATE_WORKFLOW))
    return tuple(value)


def _skip_push(block, path):
    value = block.get("skip_default_branch_push", False)
    if type(value) is not bool:
        _fail(path, BLOCK + ".skip_default_branch_push", "must be `true` or `false`")
    return value


TAGS_ONLY_REFUSED = (
    ("skip_when_attested", "its verdict reads pull request runs only"),
    ("skip_when_checked_by", "its verdict reads pull request runs only"),
    ("route_harness", "a tag always runs the whole harness; on a tag it only deepens the checkout to 2"),
    ("skip_paths", "it skips on pull requests only; on a tag it only deepens the checkout to 2"),
    ("skip_flake_check_job", "the flake check runs on pull requests only, and this mode renders none"),
    ("cancel_superseded_pr_runs", "it groups pull request runs only"),
    ("skip_draft_gate", "it shapes pull request runs only"),
    ("cache", "a tag would restore what the on-demand run's candidate code can write to the default branch's "
              "cache scope"),
)


def _skip_prs(block, path, skip_push):
    where = BLOCK + "." + SKIP_PULL_REQUESTS
    value = block.get(SKIP_PULL_REQUESTS, False)
    if type(value) is not bool:
        _fail(path, where, "must be `true` or `false`")
    if value and not skip_push:
        _fail(path, where, "needs `skip_default_branch_push`: the mode runs gate.yml on a tag alone")
    return value


def _packages_token(block, path, skip_prs, has_step):
    where = BLOCK + "." + ON_DEMAND_PACKAGES_TOKEN
    value = block.get(ON_DEMAND_PACKAGES_TOKEN, False)
    if type(value) is not bool:
        _fail(path, where, "must be `true` or `false`")
    if value and not skip_prs:
        _fail(path, where, "needs `%s`: only the on-demand gate run takes the token" % SKIP_PULL_REQUESTS)
    if value and not has_step:
        _fail(path, where, "needs a toolchain step with `packages_token`: there is no token to hand over")
    return value


def _skip_on_demand_flake(block, path, skip_prs):
    where = BLOCK + "." + SKIP_ON_DEMAND_FLAKE_CHECK
    value = block.get(SKIP_ON_DEMAND_FLAKE_CHECK, False)
    if type(value) is not bool:
        _fail(path, where, "must be `true` or `false`")
    if value and not skip_prs:
        _fail(path, where, "needs `%s`: only the on-demand gate run is left out" % SKIP_PULL_REQUESTS)
    return value


def _delete_edit(keys):
    return "delete " + ", ".join("`%s.%s`" % (GATE.GATE_BLOCK, key) for key in keys)


def _refuse_beside_tags_only(switches, path):
    refused = [(key, reason) for key, reason in TAGS_ONLY_REFUSED if switches.get(key)]
    if refused:
        key, reason = refused[0]
        _fail(path, BLOCK + "." + SKIP_PULL_REQUESTS,
              "refused beside `%s.%s`: %s; %s" % (GATE.GATE_BLOCK, key, reason,
                                                  _delete_edit([k for k, _ in refused])))


def _refuse_beside_switches(switches, path):
    for switch in (GATE.SKIP_MAKE_ALL_JOB, GATE.SKIP_TESTED_TREE):
        if switches.get(switch):
            _fail(path, BLOCK, "refused beside `%s.%s`; %s" % (GATE.GATE_BLOCK, switch, _delete_edit([switch])))


def validate_release_tags(block, path, switches, has_packages_step=False):
    """The block, validated against the gate `switches` and whether a toolchain step carries `packages_token`;
    returns the read-only declaration."""
    _require_object(block, path, BLOCK)
    _refuse_unknown(block, BLOCK_KEYS, path, BLOCK)
    for key in REQUIRED_KEYS:
        if key not in block:
            _fail(path, BLOCK, "`%s` is required" % key)
    workflow = _workflow(block["workflow"], path)
    kinds = _kinds(block["kinds"], path)
    jobs = _required_jobs(block["required_jobs"], path, workflow)
    skip_push = _skip_push(block, path)
    _refuse_beside_switches(switches, path)
    skip_prs = _skip_prs(block, path, skip_push)
    if skip_prs:
        _refuse_beside_tags_only(switches, path)
    token = _packages_token(block, path, skip_prs, has_packages_step)
    no_flake = _skip_on_demand_flake(block, path, skip_prs)
    return types.MappingProxyType({"workflow": workflow, "kinds": kinds, "required_jobs": jobs,
                                   "skip_default_branch_push": skip_push, SKIP_PULL_REQUESTS: skip_prs,
                                   ON_DEMAND_PACKAGES_TOKEN: token, SKIP_ON_DEMAND_FLAKE_CHECK: no_flake})


def tags_only(config):
    """Whether the block is declared with skip_pull_requests: gate.yml then runs on a tag alone."""
    declaration = config[BLOCK]
    return declaration is not None and declaration[SKIP_PULL_REQUESTS]


def on_demand_packages_token(config):
    """Whether the on-demand gate run hands its own read-only token to the packages_token step."""
    declaration = config[BLOCK]
    return declaration is not None and declaration[ON_DEMAND_PACKAGES_TOKEN]


def skip_on_demand_flake_check(config):
    """Whether the on-demand gate run renders no flake check, the project having accepted that in writing."""
    declaration = config[BLOCK]
    return declaration is not None and declaration[SKIP_ON_DEMAND_FLAKE_CHECK]


def push_trigger_lines(config):
    """The `push` trigger under `on:`: main alone without the block, so today's bytes; with it, the declared
    kinds' tag filters too, and under skip_default_branch_push no push of main."""
    declaration = config[BLOCK]
    if declaration is None:
        return ("push:", "  branches: [main]")
    run = ", its only run" if tags_only(config) else " once more"
    lines = ["# release_tags (.skeleton/project.json, docs/release-tags.md): a tag of an accepted kind, pushed by",
             "# hand on a commit of main, runs every job of this workflow%s; `tag verdict` is its verdict." % run,
             "push:"]
    lines.append("  # release_tags.skip_default_branch_push: no run on a push of main."
                 if declaration["skip_default_branch_push"] else "  branches: [main]")
    lines.append("  tags:")
    lines.extend("    - '%s'" % KINDS[kind].push_filter for kind in declaration["kinds"])
    return tuple(lines)


def tag_verdict_job_lines(config):
    """The verdict of a tag's run, last in `jobs`; nothing without the block. With shards `gate` is the
    aggregator, so the text is the same."""
    if config[BLOCK] is None:
        return ()
    return ("",
            "# release_tags (.skeleton/project.json, docs/release-tags.md): the verdict of a tag's run. On a tag",
            "# only, once the three jobs it needs have finished whatever they concluded, `ci-tag verdict` checks",
            "# the tag (a new tag of an accepted kind, on a commit of main) and that each of the three succeeded.",
            "# Never a required check: every pull request and every push of main skips it.",
            TAG_VERDICT_JOB + ":",
            "  name: " + VERDICT_JOB,
            "  needs: [harness, gate, action-pins]",
            "  if: ${{ always() && github.ref_type == 'tag' }}",
            "  " + GATE.small_runs_on_lines(config)[0],
            "  timeout-minutes: %d" % TAG_VERDICT_TIMEOUT_MINUTES,
            "  steps:",
            "    - uses: " + GATE.CHECKOUT,
            "      with:",
            "        fetch-depth: 0",
            "        persist-credentials: false",
            "    - run: bash %s verdict" % CI_TAG_SCRIPT,
            "      env:",
            "        TAG_HARNESS: ${{ needs.harness.result }}",
            "        TAG_MAKE_ALL: ${{ needs.gate.result }}",
            "        TAG_PINS: ${{ needs.action-pins.result }}")


def _checks(declaration):
    checks = [[declaration["workflow"], list(declaration["required_jobs"])]]
    if declaration["workflow"] != GATE_WORKFLOW:
        checks.append([GATE_WORKFLOW, [VERDICT_JOB]])
    return checks


def _load_render():
    """`.skeleton/render` beside this file, loaded by path, as it loads this module."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "render")
    loader = importlib.machinery.SourceFileLoader("skeleton_render", path)
    module = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    keep, sys.dont_write_bytecode = sys.dont_write_bytecode, True
    try:
        loader.exec_module(module)
    finally:
        sys.dont_write_bytecode = keep
    return module


def _declaration(path):
    render = _load_render()
    bind(vars(render))
    try:
        declaration = render.load_config(path)[BLOCK]
    except render.RenderError as err:
        print("render_tags: %s" % err, file=sys.stderr)
        return EXIT_ERROR
    if declaration is None:
        print("render_tags: %s: no `%s` block" % (path, BLOCK), file=sys.stderr)
        return EXIT_ABSENT
    print(json.dumps({"workflow": declaration["workflow"], "kinds": list(declaration["kinds"]),
                      "required_jobs": list(declaration["required_jobs"]),
                      "skip_default_branch_push": declaration["skip_default_branch_push"],
                      SKIP_PULL_REQUESTS: declaration[SKIP_PULL_REQUESTS],
                      ON_DEMAND_PACKAGES_TOKEN: declaration[ON_DEMAND_PACKAGES_TOKEN],
                      SKIP_ON_DEMAND_FLAKE_CHECK: declaration[SKIP_ON_DEMAND_FLAKE_CHECK],
                      "checks": _checks(declaration)}, ensure_ascii=False))
    return EXIT_OK


def _kind(name):
    kind = kind_of(name)
    if kind is None:
        return EXIT_ABSENT
    print(kind)
    return EXIT_OK


def _select(kind):
    if kind not in KINDS:
        return EXIT_ABSENT
    try:
        text = sys.stdin.buffer.read().decode("utf-8")
    except UnicodeDecodeError as err:
        print("render_tags: stdin is not UTF-8: %s" % err, file=sys.stderr)
        return EXIT_ERROR
    for name in text.split("\n"):
        if kind_of(name) == kind:
            print(name)
    return EXIT_OK


def main(argv):
    """The CLI entry. Exit 1 keeps its documented meaning (no block, not a kind): an unexpected exception, which
    Python would otherwise report as exit 1 with a traceback, is one line on stderr and EXIT_ERROR. SystemExit
    (argparse's usage errors) and KeyboardInterrupt are not Exceptions and pass through."""
    try:
        return _run(argv)
    except Exception as err:
        print("render_tags: unexpected %s: %s" % (type(err).__name__, err), file=sys.stderr)
        return EXIT_ERROR


def _run(argv):
    parser = argparse.ArgumentParser(prog="render_tags", description="Read the release_tags declaration and classify tag names.")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--declaration", metavar="PROJECT_JSON")
    group.add_argument("--kind", metavar="TAG")
    group.add_argument("--select", metavar="KIND")
    args = parser.parse_args(argv)
    if args.declaration is not None:
        return _declaration(args.declaration)
    if args.kind is not None:
        return _kind(args.kind)
    return _select(args.select)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
