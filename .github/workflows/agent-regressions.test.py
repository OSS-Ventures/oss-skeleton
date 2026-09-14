#!/usr/bin/env python3
"""Regression probes for the workflow checker; mutated publish code is NEVER run.

Only the checked-in contract and readiness steps execute, with local fixtures
and a fake make. No model, GitHub call, credential or network is needed.
Run: python3 .github/workflows/agent-regressions.test.py
"""
import contextlib
import copy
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
SUITE = ROOT / ".github/workflows/agent-workflows.test.sh"
PROGRAM = SUITE.read_text().split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
BASE = yaml.safe_load(WORKFLOW.read_text())
READ_TEXT = Path.read_text
GUARD = "bash .github/agent-write-boundary .github/agent-allowed-paths"


def evaluate(workflow):
    """Run the real checker with an in-memory YAML fixture, not a second checker."""
    raw = yaml.safe_dump(workflow)

    def read_text(path, *args, **kwargs):
        return raw if path == WORKFLOW else READ_TEXT(path, *args, **kwargs)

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
    return next(s for s in workflow["jobs"][job]["steps"]
                if s.get("id") == step_id)


class WorkflowRegressions(unittest.TestCase):
    def assert_verdict(self, workflow, allowed):
        status, output = evaluate(workflow)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertEqual(status, 0 if allowed else 1,
                         "\n".join(failures) or output.splitlines()[-1])

    def assert_fails_with(self, workflow, substring):
        """Rejected, AND for the reason under test — not just rejected somehow.
        A mutant can fail a DIFFERENT check and still "prove" this one wrong."""
        status, output = evaluate(workflow)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertNotEqual(status, 0, output)
        self.assertTrue(any(substring in line for line in failures),
                        "no FAIL line contains %r:\n%s" % (substring, "\n".join(failures)))

    def test_current_workflow_remains_allowed(self):
        self.assert_verdict(BASE, True)

    def test_class_reaches_prompt_when_only_labels_declare_it(self):
        contract = step(BASE, "agent", "contract")
        prompt = next(s["with"]["prompt"] for s in BASE["jobs"]["agent"]["steps"]
                      if "claude-code-action" in s.get("uses", ""))
        for change_class in ("agent:coverage", "agent:refactor", "agent:fix"):
            with self.subTest(change_class=change_class), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / "output"
                # The issue body deliberately contains no change-class label.
                body = "Implement the agreed change.\n\n## Tests to land\n- Named regression\n"
                env = {"PATH": os.path.dirname(shutil.which("jq") or "") + os.pathsep + os.defpath,
                       "GITHUB_OUTPUT": str(output), "ISSUE_BODY": body,
                       "ISSUE_LABELS": json.dumps(["agent:go", change_class])}
                result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", contract["run"]],
                                        env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(output.read_text().strip(), "class=" + change_class)
                rendered = prompt.replace("${{ steps.contract.outputs.class }}", change_class)
                self.assertIn("validated change class is " + change_class, rendered)

    def test_crlf_tests_to_land_section_with_no_content_is_rejected(self):
        """A web-UI-authored issue body arrives CRLF. awk splits records on \\n
        only, so a lone \\r was NF==1 — non-blank — and an empty section
        between two CRLF headings counted as a named case."""
        contract = step(BASE, "agent", "contract")
        for line_ending in ("\n", "\r\n"):
            with self.subTest(line_ending=repr(line_ending)), tempfile.TemporaryDirectory() as tmp:
                output = Path(tmp) / "output"
                lines = ["Implement the agreed change.", "",
                         "## Tests to land", "", "## Next steps", "- x"]
                body = line_ending.join(lines) + line_ending
                env = {"PATH": os.path.dirname(shutil.which("jq") or "") + os.pathsep + os.defpath,
                       "GITHUB_OUTPUT": str(output), "ISSUE_BODY": body,
                       "ISSUE_LABELS": json.dumps(["agent:go", "agent:fix"])}
                result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", contract["run"]],
                                        env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("no `## Tests to land` section naming the cases",
                              output.read_text())

    def test_missing_class_handoff_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        for s in workflow["jobs"]["agent"]["steps"]:
            if "claude-code-action" in s.get("uses", ""):
                s["with"]["prompt"] = s["with"]["prompt"].replace(
                    "${{ steps.contract.outputs.class }}", "the issue's label")
        self.assert_verdict(workflow, False)

    def test_artifact_execution_and_environment_import_are_rejected(self):
        commands = (
            '.agent/git push origin HEAD:refs/heads/agent/fake',
            './.agent/git push origin HEAD:refs/heads/agent/fake',
            '/usr/bin/git push origin HEAD:refs/heads/agent/fake',
            'bash ./.agent/setup.sh',
            'bash folder/../.agent/setup.sh',
            'bash "$GITHUB_WORKSPACE/.agent/setup.sh"',
            'bash "$SCRIPT"',
            'SCRIPT=./.agent/setup.sh',
            'cat ./.agent/extra >> "$GITHUB_ENV"',
            'cat folder/../.agent/extra >> "$GITHUB_ENV"',
            'cat "$GITHUB_WORKSPACE/.agent/extra" >> "$GITHUB_ENV"',
            'git -c core.hooksPath=./.agent/hooks push origin HEAD:refs/heads/agent/fake',
            'gh pr create --template ./.agent/template',
        )
        for command in commands:
            with self.subTest(command=command):
                workflow = copy.deepcopy(BASE)
                step(workflow, "publish", "build")["run"] += "\n" + command + "\n"
                self.assert_verdict(workflow, False)

    def test_benign_git_author_option_remains_allowed(self):
        workflow = copy.deepcopy(BASE)
        for s in workflow["jobs"]["publish"]["steps"]:
            if "run" in s:
                s["run"] = s["run"].replace("git push origin", "git -c user.name=review-test push origin")
        self.assert_verdict(workflow, True)

    def test_normalized_artifact_data_paths_remain_allowed(self):
        workflow = copy.deepcopy(BASE)
        for s in workflow["jobs"]["publish"]["steps"]:
            if "run" in s:
                s["run"] = s["run"].replace(".agent/agent.patch", "./.agent/agent.patch").replace(
                    ".agent/pr-body.md", "./.agent/pr-body.md")
        self.assert_verdict(workflow, True)

    def test_inert_or_retargeted_boundary_is_rejected(self):
        for guard in ("bash -n .github/agent-write-boundary .github/agent-allowed-paths",
                      "bash -nv .github/agent-write-boundary .github/agent-allowed-paths",
                      "echo .github/agent-write-boundary .github/agent-allowed-paths",
                      GUARD + " .agent/extra", "bash .agent/guard .github/agent-allowed-paths"):
            with self.subTest(guard=guard):
                workflow = copy.deepcopy(BASE)
                for s in workflow["jobs"]["publish"]["steps"]:
                    if "run" in s:
                        s["run"] = s["run"].replace(GUARD, guard)
                self.assert_verdict(workflow, False)

    def test_decorative_readiness_step_is_rejected(self):
        for run in ("echo make -s gate-ready\n", "bash -n .github/agent-gate-ready\n"):
            with self.subTest(run=run):
                workflow = copy.deepcopy(BASE)
                step(workflow, "agent", "gate")["run"] = run
                self.assert_verdict(workflow, False)

    def test_skippable_readiness_step_is_rejected(self):
        for key, value in (("if", "false"), ("continue-on-error", True)):
            with self.subTest(key=key):
                workflow = copy.deepcopy(BASE)
                step(workflow, "agent", "gate")[key] = value
                self.assert_verdict(workflow, False)

    def test_model_cannot_ignore_readiness_failure(self):
        workflow = copy.deepcopy(BASE)
        for s in workflow["jobs"]["agent"]["steps"]:
            if "claude-code-action" in s.get("uses", ""):
                s["if"] = "always() && steps.configured.outputs.ready == 'true'"
        self.assert_verdict(workflow, False)

    def test_readiness_runs_make_and_propagates_its_verdict(self):
        for make_status in (0, 2, 127):
            with self.subTest(make_status=make_status), tempfile.TemporaryDirectory() as tmp:
                output, calls = Path(tmp) / "output", Path(tmp) / "calls"
                env = {"PATH": os.defpath, "GITHUB_OUTPUT": str(output),
                       "MAKE_STATUS": str(make_status), "MAKE_CALLS": str(calls)}
                fake_make = '''make() {
                  printf '%s\n' "$*" >> "$MAKE_CALLS"
                  echo 'gate not ready — still placeholders: coverage'
                  return "$MAKE_STATUS"
                }
                export -f make
                '''
                result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c",
                                         fake_make + step(BASE, "agent", "gate")["run"]],
                                        env=env, cwd=ROOT, capture_output=True, text=True, timeout=10)
                self.assertEqual(calls.read_text().strip(), "-s gate-ready")
                if make_status:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("problem=", output.read_text())
                    self.assertIn("refused:", result.stderr)
                else:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertFalse(output.exists())

    def test_either_credential_configures_the_lane_and_both_or_neither_refuse_it(self):
        """The test that actually proves the requirement: a subscription token
        alone is sufficient — and that a repo holding both isn't silently left
        to Claude Code's own precedence (it always prefers the API key)."""
        configured = step(BASE, "agent", "configured")
        # has_problem: only the both-set case gets a `problem=` output, so
        # `report` can comment on it — unlike neither-set, a fresh clone's
        # default state, which stays quiet by design (§ Bootstrap).
        cases = (({"MODEL_KEY": "sk-ant-fixture"}, "true", False, False),
                 ({"MODEL_TOKEN": "sk-ant-oat-fixture"}, "true", False, False),
                 ({"MODEL_KEY": "sk-ant-fixture", "MODEL_TOKEN": "sk-ant-oat-fixture"},
                  "false", True, True),
                 ({}, "false", True, False))
        for present, ready, has_summary, has_problem in cases:
            with self.subTest(present=sorted(present)), tempfile.TemporaryDirectory() as tmp:
                output, summary = Path(tmp) / "output", Path(tmp) / "summary"
                env = {"PATH": os.defpath, "GITHUB_OUTPUT": str(output),
                       "GITHUB_STEP_SUMMARY": str(summary), **present}
                result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", configured["run"]],
                                        env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode, 0, result.stderr)
                out_lines = output.read_text().splitlines()
                self.assertIn("ready=" + ready, out_lines)
                problem_lines = [l for l in out_lines if l.startswith("problem=")]
                if has_problem:
                    self.assertTrue(problem_lines)
                    self.assertIn("ANTHROPIC_API_KEY", problem_lines[0])
                    self.assertIn("CLAUDE_CODE_OAUTH_TOKEN", problem_lines[0])
                else:
                    self.assertFalse(problem_lines)
                if not has_summary:
                    self.assertFalse(summary.exists())
                else:
                    text = summary.read_text()
                    self.assertIn("ANTHROPIC_API_KEY", text)
                    self.assertIn("CLAUDE_CODE_OAUTH_TOKEN", text)

    def test_credential_skew_between_readiness_and_model_is_rejected(self):
        def drop_model_oauth_input(wf):
            for s in wf["jobs"]["agent"]["steps"]:
                if "claude-code-action" in s.get("uses", ""):
                    del s["with"]["claude_code_oauth_token"]

        def drop_gate_oauth_env(wf):
            del step(wf, "agent", "configured")["env"]["MODEL_TOKEN"]

        cases = ((drop_model_oauth_input, "is passed both model credentials"),
                 (drop_gate_oauth_env, "checks exactly the credentials the model"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                workflow = copy.deepcopy(BASE)
                mutate(workflow)
                self.assert_fails_with(workflow, expect)

    def test_an_arbitrary_secret_as_a_model_credential_is_rejected(self):
        # Each input mutated ALONE: mutating both together (as an earlier draft
        # of this test did) doesn't prove which of the two guards fired — the
        # pre-existing TOKEN_KEY identity check, or the new exact-set check.
        for key in ("anthropic_api_key", "claude_code_oauth_token"):
            with self.subTest(input=key):
                workflow = copy.deepcopy(BASE)
                for s in workflow["jobs"]["agent"]["steps"]:
                    if "claude-code-action" in s.get("uses", ""):
                        s["with"][key] = "${{ secrets.AGENT_PAT }}"
                self.assert_fails_with(workflow, "not an arbitrary one")

    def test_live_process_substitutions_are_rejected(self):
        for command in ('cat <(git push origin HEAD:refs/heads/main)',
                        'printf x >(git push origin HEAD:refs/heads/main)',
                        'echo "$(printf x <(git push origin HEAD:refs/heads/main))"'):
            with self.subTest(command=command):
                workflow = copy.deepcopy(BASE)
                step(workflow, "publish", "build")["run"] += "\n" + command + "\n"
                self.assert_verdict(workflow, False)

    def test_nested_commands_and_unsupported_syntax_fail_closed(self):
        for command in ('echo "$(echo "$(git push origin HEAD:refs/heads/main)")"',
                        'echo `git push origin HEAD:refs/heads/main`',
                        'echo "$(printf ok"', 'echo )', '( git write-tree )'):
            with self.subTest(command=command):
                workflow = copy.deepcopy(BASE)
                step(workflow, "publish", "build")["run"] += "\n" + command + "\n"
                self.assert_verdict(workflow, False)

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
                workflow = copy.deepcopy(BASE)
                step(workflow, "publish", "build")["run"] += "\n" + command + "\n"
                self.assert_verdict(workflow, True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
