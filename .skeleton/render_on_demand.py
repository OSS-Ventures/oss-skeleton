"""The slots of gate-on-demand.yml, the workflow that gates one pull request when started by hand.

`.skeleton/render` loads this module and hands over its globals through `bind`; its `_build_slots` registers the
slots and its header documents them. Helpers shared with the host are read at call time, because `_steps_lines`
is defined after the siblings load. The candidate jobs run a pull request's own code: no slot renders a cache, and
a token only with `release_tags.on_demand_packages_token`: the run's own, through `_step_fields`, on the one
`packages_token` step, with `packages: read` on the gate job. Without it, a project needing it fails its readiness step.
"""

_HOST = None

# Mirrored in gate-on-demand.yml's `if` of `resolve` and `post`.
GUARD = "github.ref == format('refs/heads/{0}', github.event.repository.default_branch)"
# The aggregator's and `post`'s own bound, as the template's resolve and post jobs spell it.
AGGREGATE_TIMEOUT_MINUTES = 10


def bind(host):
    """Keep the renderer's own globals mapping, not a copy: every helper is looked up when a slot runs."""
    global _HOST
    _HOST = host


def _granted(config):
    return _HOST["TAGS"].on_demand_packages_token(config)


def _permissions(config):
    return ("  permissions:", "    contents: read") + (("    packages: read",) if _granted(config) else ())


def packages_skip_lines(config):
    """The readiness step's refusal of private packages, unless the token is accepted and handed over."""
    return () if _granted(config) else _HOST["GATE"].flake_packages_skip_lines(config)


def gate_head_lines(config):
    """The job head of the make all job, or of each leg with its matrix, up to the template's `runs-on`."""
    if not config["shards"]:
        return ("gate:", '  name: "gate on demand: make all"', "  needs: resolve") + _permissions(config)
    lines = ["# One leg per shard, each running only its own targets (`make gate-shard`).",
             "gate-shard:", '  name: "gate on demand: gate-shard (${{ matrix.shard }})"', "  needs: resolve",
             *_permissions(config), "  strategy:", "    fail-fast: false", "    matrix:", "      include:"]
    for name, targets in config["shards"]:
        lines.append("        - shard: " + _HOST["yaml_quote"](name))
        lines.append("          targets: " + _HOST["yaml_quote"](" ".join(targets)))
    return tuple(lines)


def toolchain_lines(config):
    """The make all job's steps under the readiness condition alone, never the skip_paths decision; the packages
    token only where the project accepted it."""
    return _HOST["gate_toolchain_lines"](config, _HOST["ROLE_IF"]["gate"], token=_granted(config))


def fetch_depth_lines(config):
    """The full history only the flake step's merge-base needs."""
    return () if _HOST["TAGS"].skip_on_demand_flake_check(config) else ("fetch-depth: 0",)


def _flake_lines(config, condition):
    """`make flake-check` on HEAD's merge-base with the default branch, skipped with a notice when flake-ready refuses; with the opt-out, one step saying none ran."""
    head = ("- if: " + condition, "  name: Flake check")
    if _HOST["TAGS"].skip_on_demand_flake_check(config):
        return head + ("  run: 'echo \"flake check not run on demand: release_tags.skip_on_demand_flake_check (.skeleton/project.json); the local gate runs it\"'",)
    return head + ("  env:", "    DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}", "  run: |",
                   '    if why=$(make -s flake-ready 2>&1); then',
                   '      make flake-check SKELETON_FLAKE_BASE="$(git merge-base HEAD "origin/$DEFAULT_BRANCH")"',
                   '    else echo "flake check skipped: $why"; fi')


def gate_run_lines(config):
    """The flake check (on the first leg alone under shards), then `make all`, or a leg's own targets, handed
    through `env`, after a step that fails the leg unless the candidate's `PARALLEL` is the union of every leg's
    targets: the dispatched file is the default branch's, so a pull request that adds a target would otherwise be
    posted green without it running."""
    condition = _HOST["ROLE_IF"]["gate"]
    if not config["shards"]:
        return _flake_lines(config, condition) + ("- if: " + condition, "  run: make all")
    first = "matrix.shard == '%s'" % config["shards"][0][0]
    union = " ".join(dict.fromkeys(target for _, targets in config["shards"] for target in targets))
    return _flake_lines(config, "%s && %s" % (condition, first)) + (
        "- if: " + condition, "  name: Do the default branch's shards cover this pull request?",
        "  env:", "    SHARD_TARGETS: " + _HOST["yaml_quote"](union), "  run: |",
        '    SKELETON_GATE_OUT="$RUNNER_TEMP/targets" make -s --no-print-directory gate-targets',
        '    if [ "$(tr " " "\\n" <<<"$SHARD_TARGETS" | sort -u)" != "$(sort -u "$RUNNER_TEMP/targets")" ]; then',
        '      echo "::error::this pull request changes the gate\'s targets, so the default branch\'s shards do not cover it: it needs the local gate" >&2',
        "      exit 1", "    fi",
        "- if: " + condition, "  run: make gate-shard", "  env:", "    SKELETON_GATE_TARGETS: ${{ matrix.targets }}")


def gate_aggregate_lines(config):
    """With shards, the job that keeps the name `make all` and fails unless every leg succeeded; nothing otherwise."""
    if not config["shards"]:
        return ()
    runs_on = _HOST["GATE"].runs_on_lines(config)
    return ("", "# The one name `post` reads: it fails unless every leg succeeded, and its own guard holds",
            "# because it runs whatever the legs concluded.",
            "gate:", '  name: "gate on demand: make all"', "  needs: gate-shard",
            "  if: ${{ always() && %s }}" % GUARD, *("  " + line for line in runs_on),
            "  timeout-minutes: %d" % AGGREGATE_TIMEOUT_MINUTES, "  steps:", "    - name: Every shard passed",
            "      run: |", '        if [ "$SHARDS_RESULT" != success ]; then',
            '          echo "gate-shard finished as $SHARDS_RESULT" >&2', "          exit 1", "        fi",
            "      env:", "        SHARDS_RESULT: ${{ needs.gate-shard.result }}")
