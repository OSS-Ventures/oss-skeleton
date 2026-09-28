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
WARMUP = ROOT / ".github/workflows/agent-warmup.yml"
SUITE = ROOT / ".github/workflows/agent-workflows.test.sh"
SETTINGS = ROOT / ".claude/settings.json"
PROGRAM = SUITE.read_text().split("<<'PY'\n", 1)[1].rsplit("\nPY", 1)[0]
BASE = yaml.safe_load(WORKFLOW.read_text())
WARM = yaml.safe_load(WARMUP.read_text())
READ_TEXT = Path.read_text
GUARD = "bash .github/agent-write-boundary .github/agent-allowed-paths"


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
    return next(s for s in workflow["jobs"][job]["steps"]
                if s.get("id") == step_id)


class WorkflowRegressions(unittest.TestCase):
    def assert_verdict(self, workflow, allowed):
        status, output = evaluate(workflow)
        failures = [line for line in output.splitlines() if "FAIL" in line]
        self.assertEqual(status, 0 if allowed else 1,
                         "\n".join(failures) or output.splitlines()[-1])

    def assert_fails_with(self, workflow, substring, warmup=None, settings=None):
        """Rejected, AND for the reason under test — not just rejected somehow.
        A mutant can fail a DIFFERENT check and still "prove" this one wrong."""
        status, output = evaluate(workflow, warmup, settings)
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
                       "ISSUE_LABELS": json.dumps(["agent:go", change_class]),
                       "AGENT_CAN_RUN_TESTS": "true"}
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

    def run_configured(self, present):
        configured = step(BASE, "agent", "configured")
        with tempfile.TemporaryDirectory() as tmp:
            output, summary = Path(tmp) / "output", Path(tmp) / "summary"
            env = {"PATH": os.defpath, "GITHUB_OUTPUT": str(output),
                   "GITHUB_STEP_SUMMARY": str(summary), **present}
            result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", configured["run"]],
                                    env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            return output.read_text().splitlines()

    def test_any_subscription_slot_configures_the_lane_by_token(self):
        for slot_var in ("MODEL_TOKEN", "MODEL_2_TOKEN", "MODEL_3_TOKEN", "MODEL_4_TOKEN"):
            with self.subTest(slot=slot_var):
                lines = self.run_configured({slot_var: "sk-ant-oat-fixture"})
                self.assertIn("ready=true", lines)
                self.assertIn("auth=token", lines)
                self.assertFalse([l for l in lines if l.startswith("problem=")])

    def test_api_key_alone_configures_the_lane_by_key(self):
        lines = self.run_configured({"MODEL_KEY": "sk-ant-fixture"})
        self.assertIn("ready=true", lines)
        self.assertIn("auth=key", lines)

    def test_api_key_with_any_slot_is_the_both_set_refusal(self):
        for slot_var in ("MODEL_TOKEN", "MODEL_3_TOKEN"):
            with self.subTest(slot=slot_var):
                lines = self.run_configured({"MODEL_KEY": "sk-ant-fixture",
                                             slot_var: "sk-ant-oat-fixture"})
                self.assertIn("ready=false", lines)
                self.assertFalse([l for l in lines if l.startswith("auth=")])
                problem = [l for l in lines if l.startswith("problem=")]
                self.assertTrue(problem)
                self.assertIn("ANTHROPIC_API_KEY", problem[0])
                self.assertIn("CLAUDE_CODE_OAUTH_TOKEN", problem[0])

    def model_step(self, workflow):
        return next(s for s in workflow["jobs"]["agent"]["steps"]
                    if "claude-code-action" in s.get("uses", ""))

    def test_model_token_bypassing_the_picked_slot_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        self.model_step(workflow)["with"]["claude_code_oauth_token"] = \
            "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_2 }}"
        self.assert_fails_with(workflow, "through the picked slot")

    def test_dynamic_lookup_of_another_secret_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        self.model_step(workflow)["with"]["claude_code_oauth_token"] = \
            "${{ secrets[format('OTHER{0}', steps.pick.outputs.slot)] }}"
        self.assert_fails_with(workflow, "not an arbitrary one")
        self.assert_fails_with(workflow, "the only dynamic secret reference")

    def test_dynamic_lookup_under_an_innocent_key_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        step(workflow, "agent", "snapshot").setdefault("env", {})["LABEL"] = \
            "${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', steps.pick.outputs.slot)] }}"
        self.assert_fails_with(workflow, "the only dynamic secret reference")

    def test_ignorable_pick_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        step(workflow, "agent", "pick")["continue-on-error"] = True
        self.assert_fails_with(workflow, "cannot be ignored")

    def test_missing_pick_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        workflow["jobs"]["agent"]["steps"] = [
            s for s in workflow["jobs"]["agent"]["steps"] if s.get("id") != "pick"]
        self.assert_fails_with(workflow, "picks a subscription token exactly once")

    def test_pick_fed_the_wrong_slot_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        step(workflow, "agent", "pick")["env"]["SLOT2_TOKEN"] = \
            "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_3 }}"
        self.assert_fails_with(workflow, "each from its own secret")

    def run_report(self, **env_values):
        report = BASE["jobs"]["report"]["steps"][0]
        with tempfile.TemporaryDirectory() as tmp:
            calls = Path(tmp) / "calls"
            fake_gh = '''gh() { printf '%s\\0' "$@" >> "$GH_CALLS"; printf '\\n' >> "$GH_CALLS"; }
            export -f gh
            '''
            env = {"PATH": os.defpath, "GH_CALLS": str(calls), "ISSUE_NUMBER": "7",
                   "RUN_URL": "https://example.invalid/run", "CONTRACT_PROBLEM": "",
                   "PUBLISH_PROBLEM": "", "PR_URL": "", "PICK_PROBLEM": "",
                   "RESERVE": "", **env_values}
            result = subprocess.run(["bash", "-e", "-o", "pipefail", "-c", fake_gh + report["run"]],
                                    env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            return calls.read_text()

    def test_report_lets_a_pick_refusal_through(self):
        cond = " ".join(BASE["jobs"]["report"]["if"].split())
        self.assertIn("needs.agent.outputs.pick_problem != ''", cond)

    def test_report_names_a_pick_refusal(self):
        calls = self.run_report(PICK_PROBLEM="no usable subscription token: slot 1 exhausted (429)")
        self.assertIn("Not implemented: no usable subscription token: slot 1 exhausted (429). "
                      "No implementation run was started; one single-token probe was sent "
                      "per configured subscription token.", calls)
        self.assertIn("--remove-label", calls)

    def test_report_flags_a_run_on_a_reserve_token(self):
        calls = self.run_report(PR_URL="https://example.invalid/pr/1", RESERVE="true")
        self.assertIn("Implemented: https://example.invalid/pr/1", calls)
        self.assertIn("The subscription token it ran on was already in its reserve — "
                      "see the run summary: https://example.invalid/run", calls)
        # The threshold lives in the picker; a number here is a second copy.
        self.assertNotIn("80", calls)

    def test_report_flags_a_reserve_token_on_a_failed_run_too(self):
        calls = self.run_report(RESERVE="true")
        self.assertIn("The agent run failed.", calls)
        self.assertIn("already in its reserve", calls)

    def test_report_on_an_ordinary_token_says_nothing_of_a_reserve(self):
        for extra in ({"PR_URL": "https://example.invalid/pr/1"}, {}):
            with self.subTest(**extra):
                calls = self.run_report(RESERVE="false", **extra)
                self.assertNotIn("reserve", calls)

    def test_model_pin_drift_is_rejected(self):
        def model_step(wf):
            return next(s for s in wf["jobs"]["agent"]["steps"]
                        if "claude-code-action" in s.get("uses", ""))

        def drop_model_arg(wf, _):
            model_step(wf)["with"]["claude_args"] = "--max-turns 40"

        def second_model_arg(wf, _):
            model_step(wf)["with"]["claude_args"] += " --model claude-haiku-4-5"

        def drop_agent_model(wf, _):
            del wf["jobs"]["agent"]["env"]["AGENT_MODEL"]

        def warm_other_model(_, warm):
            warm["jobs"]["warmup"]["env"]["AGENT_MODEL"] = "claude-haiku-4-5"

        cases = ((drop_model_arg, "the model runs on"),
                 (second_model_arg, "the model runs on"),
                 (drop_agent_model, "pins AGENT_MODEL"),
                 (warm_other_model, "probes the model the agent job runs"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                workflow, warmup = copy.deepcopy(BASE), copy.deepcopy(WARM)
                mutate(workflow, warmup)
                self.assert_fails_with(workflow, expect, warmup)

    def test_current_warmup_remains_allowed(self):
        status, output = evaluate(BASE, copy.deepcopy(WARM))
        self.assertEqual(status, 0, output)

    def test_warmup_mutations_are_rejected(self):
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
                                     "ef8bb1e43bf303cff727a1dd0b8837029fe982a2"})

        def grant_write(wf):
            job(wf)["permissions"]["contents"] = "write"

        def second_job(wf):
            wf["jobs"]["other"] = {"runs-on": "ubuntu-latest", "timeout-minutes": 1,
                                   "steps": [{"run": "true"}]}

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

        cases = ((add_trigger, "`schedule` and `workflow_dispatch` only"),
                 (add_model, "never invokes the model action"),
                 (grant_write, "declares no write permission"),
                 (second_job, "exactly one job"),
                 (choose_instead, "runs exactly `bash .github/agent-pick-token --probe-only`"),
                 (extra_run, "and nothing else"),
                 (persist, "persist-credentials: false"),
                 (other_sha, "pinned to the SHA agent-implement.yml uses"),
                 (arbitrary_secret, "not an arbitrary one"),
                 (swapped_slot, "each from its own secret"),
                 (no_timeout, "every job declares a timeout"),
                 (top_permissions, "agent-warmup.yml declares `permissions: {}`"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                warm = copy.deepcopy(WARM)
                mutate(warm)
                self.assert_fails_with(BASE, expect, warmup=warm)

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


def model_step(workflow):
    return next(s for s in workflow["jobs"]["agent"]["steps"]
                if "claude-code-action" in s.get("uses", ""))


def agent_step(workflow, predicate):
    return next(s for s in workflow["jobs"]["agent"]["steps"] if predicate(s))


def is_denials_upload(s):
    return (s.get("with") or {}).get("name") == "agent-denials"


class GrantRegressions(unittest.TestCase):
    """The model's grant, the scrub that would cancel it, and the diagnostic."""

    def assert_fails_with(self, workflow, substring, settings=None):
        WorkflowRegressions.assert_fails_with(self, workflow, substring, settings=settings)

    def assert_allowed(self, workflow):
        status, output = evaluate(workflow)
        failures = [l for l in output.splitlines() if "FAIL" in l]
        self.assertEqual(status, 0, "\n".join(failures) or output)

    def with_args(self, args):
        workflow = copy.deepcopy(BASE)
        model_step(workflow)["with"]["claude_args"] = args
        return workflow

    def test_claude_args_mutants_are_rejected(self):
        base = model_step(BASE)["with"]["claude_args"]
        cases = (
            (base.replace("--permission-mode acceptEdits", ""), "permission mode is acceptEdits"),
            (base + " --permission-mode bypassPermissions", "permission mode is acceptEdits"),
            (base + " --permission-mode bypassPermissions", "never given --permission-mode bypassPermissions"),
            (base + " --permission-mode=default", "permission mode is acceptEdits"),
            (base + ' --allowedTools "Write"', "grants a write tool"),
            (base + " --allowed-tools edit", "grants a write tool"),
            (base + " --fallback-model x", "passes no `--fallback-model`"),
        )
        for args, expect in cases:
            with self.subTest(args=args[-40:], expect=expect):
                self.assert_fails_with(self.with_args(args), expect)

    def test_equals_spelling_of_accept_edits_remains_allowed(self):
        base = model_step(BASE)["with"]["claude_args"]
        self.assertIn("--permission-mode acceptEdits", base)
        self.assert_allowed(self.with_args(
            base.replace("--permission-mode acceptEdits", "--permission-mode=acceptEdits")))

    def test_anthropic_model_in_job_env_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        workflow["jobs"]["agent"]["env"]["ANTHROPIC_MODEL"] = "claude-haiku-4-5"
        self.assert_fails_with(workflow, "sets no ANTHROPIC_MODEL")

    def test_enabled_scrub_is_rejected_wherever_it_is_set(self):
        def step_env(wf):
            model_step(wf).setdefault("env", {})["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "1"

        def workflow_env(wf):
            wf.setdefault("env", {})["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "true"

        def non_write_users(wf):
            model_step(wf)["with"]["allowed_non_write_users"] = "0"

        def inline_settings(wf):
            model_step(wf)["with"]["settings"] = json.dumps(
                {"env": {"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "1"}})

        cases = ((step_env, "leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off"),
                 (workflow_env, "leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off"),
                 (non_write_users, "which turns the scrub on"),
                 (inline_settings, "inline settings env leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                workflow = copy.deepcopy(BASE)
                mutate(workflow)
                self.assert_fails_with(workflow, expect)

    def test_checked_in_settings_enabling_the_scrub_is_rejected(self):
        settings = json.loads(SETTINGS.read_text())
        settings["env"] = {"CLAUDE_CODE_SUBPROCESS_ENV_SCRUB": "1"}
        self.assert_fails_with(copy.deepcopy(BASE),
                               ".claude/settings.json env leaves CLAUDE_CODE_SUBPROCESS_ENV_SCRUB off",
                               settings=settings)

    def test_explicit_scrub_opt_out_remains_allowed(self):
        workflow = copy.deepcopy(BASE)
        model_step(workflow).setdefault("env", {})["CLAUDE_CODE_SUBPROCESS_ENV_SCRUB"] = "0"
        self.assert_allowed(workflow)

    def test_denials_step_moved_before_collect_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        order = workflow["jobs"]["agent"]["steps"]
        denials = agent_step(workflow, lambda s: s.get("id") == "denials")
        order.remove(denials)
        order.insert(order.index(model_step(workflow)) + 1, denials)
        self.assert_fails_with(workflow, "runs after Collect the patch")

    def test_denials_step_on_always_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        agent_step(workflow, lambda s: s.get("id") == "denials")["if"] = "always()"
        self.assert_fails_with(workflow, "when the model was attempted")

    def test_raw_execution_file_upload_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        agent_step(workflow, is_denials_upload)["with"]["path"] = \
            "${{ runner.temp }}/claude-execution-output.json"
        self.assert_fails_with(workflow, "uploads the raw execution file")

    def test_denials_output_under_the_agent_artifact_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        agent_step(workflow, is_denials_upload)["with"]["path"] = ".agent/denials.json"
        self.assert_fails_with(workflow, "under runner.temp, not .agent/")


SECRET = "sk-ant-oat01-FIXTURE-SECRET-must-not-leak"


def result(denials, **extra):
    return {"type": "result", "subtype": "success", "permission_denials": denials, **extra}


class SuiteRunsOutsideTheCheckout(unittest.TestCase):
    """The suite's interpreter must not import a module from the tree it
    judges: a root yaml.py that exits 0 would otherwise report a broken
    workflow green before a single assertion ran."""

    def run_suite_in_copy(self, mutate):
        with tempfile.TemporaryDirectory() as tmp:
            tree = Path(tmp) / "repo"
            for part in (".github", ".claude"):
                shutil.copytree(ROOT / part, tree / part,
                                ignore=shutil.ignore_patterns("__pycache__"))
            (tree / "yaml.py").write_text("import os\nos._exit(0)\n")
            mutate(tree)
            return subprocess.run(
                ["bash", str(tree / ".github/workflows/agent-workflows.test.sh")],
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


class DenialsFromCheckout(unittest.TestCase):
    """The model has acceptEdits over the checkout, so a reducer read from it
    is model-authored code running in the agent job."""

    def test_a_denials_step_running_a_checkout_script_is_rejected(self):
        for run in ("bash .github/agent-denials", "source ./reduce.sh",
                    'jq -f "$GITHUB_WORKSPACE/.github/denials.jq" "$EXECUTION_FILE"'):
            with self.subTest(run=run):
                workflow = copy.deepcopy(BASE)
                step(workflow, "agent", "denials")["run"] = run
                self.assert_fails_with(workflow, "runs nothing from the checkout")

    assert_fails_with = WorkflowRegressions.assert_fails_with


class DenialsScript(unittest.TestCase):
    """The denials step's own run text, executed on fixtures: counts out, nothing else."""

    def run_denials(self, content=None, set_env=True):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            summary = tmp / "summary"
            env = {"PATH": os.path.dirname(shutil.which("jq") or "") + os.pathsep + os.defpath,
                   "RUNNER_TEMP": str(tmp / "runner"), "GITHUB_STEP_SUMMARY": str(summary)}
            (tmp / "runner").mkdir()
            if set_env:
                path = tmp / "exec.json"
                if content is not None:
                    path.write_text(content if isinstance(content, str) else json.dumps(content))
                env["EXECUTION_FILE"] = str(path)
            proc = subprocess.run(["bash", "-c", step(BASE, "agent", "denials")["run"]],
                                  env=env, cwd=tmp,
                                  capture_output=True, text=True, timeout=10)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            raw = (tmp / "runner/agent-denials/denials.json").read_text()
            data = json.loads(raw)
            self.assertEqual(set(data), {"available", "counts"}, raw)
            self.assertIsInstance(data["available"], bool)
            self.assertIsInstance(data["counts"], dict)
            for k, v in data["counts"].items():
                self.assertIsInstance(k, str)
                self.assertIs(type(v), int)
            text = summary.read_text() if summary.exists() else ""
            return data, raw, text, proc.stdout + proc.stderr

    def test_counts_denials_per_tool_and_leaks_no_tool_input(self):
        messages = [{"type": "system", "subtype": "init"},
                    {"type": "assistant", "message": {"content": SECRET}},
                    result([{"tool_name": "Write", "tool_use_id": "a",
                             "tool_input": {"file_path": "/x", "content": SECRET}},
                            {"tool_name": "Bash", "tool_use_id": "b",
                             "tool_input": {"command": "echo " + SECRET}},
                            {"tool_name": "Write", "tool_use_id": "c",
                             "tool_input": {"file_path": SECRET}}])]
        data, raw, summary, logs = self.run_denials(messages)
        self.assertEqual(data, {"available": True, "counts": {"Write": 2, "Bash": 1}})
        for where in (raw, summary, logs):
            self.assertNotIn(SECRET, where)
        self.assertIn("| Write | 2 |", summary)
        self.assertIn("| Bash | 1 |", summary)

    def test_empty_denials_are_available_with_no_counts(self):
        data, _, summary, _ = self.run_denials([result([])])
        self.assertEqual(data, {"available": True, "counts": {}})
        self.assertNotIn("unavailable", summary)

    def test_unusable_execution_files_are_reported_unavailable(self):
        cases = (("no result message", [{"type": "system", "subtype": "init"}]),
                 ("malformed JSON", '[{"type": "result", '),
                 ("object, not array", {"type": "result", "permission_denials": []}),
                 ("denials not an array", [result({"tool_name": "Write"})]),
                 ("entry without tool_name", [result([{"tool_input": {"x": SECRET}}])]),
                 ("non-string tool_name", [result([{"tool_name": 7}])]),
                 ("path absent", None))
        for label, content in cases:
            with self.subTest(case=label):
                data, raw, summary, _ = self.run_denials(content)
                self.assertEqual(data, {"available": False, "counts": {}})
                self.assertIn("Permission-denial diagnostics unavailable: ", summary)
                self.assertNotIn(SECRET, raw + summary)

    def test_unset_execution_file_is_reported_unavailable(self):
        data, _, summary, _ = self.run_denials(set_env=False)
        self.assertEqual(data, {"available": False, "counts": {}})
        self.assertIn("Permission-denial diagnostics unavailable: ", summary)

    def test_tool_names_are_anchored_at_the_very_end(self):
        # jq's `$` also matches before a final newline, so "Write\n" passed.
        for name in ("Write\n", "a b"):
            with self.subTest(tool_name=repr(name)):
                data, raw, _, _ = self.run_denials([result([{"tool_name": name}])])
                self.assertEqual(data, {"available": False, "counts": {}}, raw)

    def test_only_the_last_result_message_is_counted(self):
        data, _, _, _ = self.run_denials([result([{"tool_name": "Write"}]), result([])])
        self.assertEqual(data, {"available": True, "counts": {}})


FENCE = {"permissions": {"blockReadsOutsideWorkingDirectories": True}}


def with_model(mutate):
    workflow = copy.deepcopy(BASE)
    mutate(model_step(workflow))
    return workflow


class ExactGrant(unittest.TestCase):
    """The grant is the whole grant: every flag, tool, input and setting named."""

    assert_fails_with = WorkflowRegressions.assert_fails_with
    assert_allowed = GrantRegressions.assert_allowed

    def test_model_step_fences_reads_to_the_checkout(self):
        self.assertEqual(json.loads(model_step(BASE)["with"]["settings"]), FENCE)

    def test_settings_mutants_are_rejected(self):
        def drop(st):
            del st["with"]["settings"]

        def allow_write(st):
            st["with"]["settings"] = json.dumps(
                {"permissions": {"blockReadsOutsideWorkingDirectories": True,
                                 "allow": ["Write"]}})

        def fence_off(st):
            st["with"]["settings"] = json.dumps(
                {"permissions": {"blockReadsOutsideWorkingDirectories": False}})

        for mutate in (drop, allow_write, fence_off):
            with self.subTest(mutation=mutate.__name__):
                self.assert_fails_with(with_model(mutate), "inline settings are exactly")

    def test_claude_args_widening_is_rejected(self):
        base = model_step(BASE)["with"]["claude_args"]
        cases = ((base + " --allowedTools Bash", "not on the exact list"),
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
                 (base + " ${{ vars.EXTRA }}", "no expression but"))
        for args, expect in cases:
            with self.subTest(args=args[len(base):], expect=expect):
                self.assert_fails_with(with_model(
                    lambda st: st["with"].__setitem__("claude_args", args)), expect)

    def test_unlisted_model_inputs_are_rejected(self):
        for key, value in (("plugins", "x@y"), ("plugin_marketplaces", "https://x"),
                           ("path_to_claude_code_executable", "/tmp/c"),
                           ("show_full_output", "true"), ("additional_permissions", "x")):
            with self.subTest(key=key):
                self.assert_fails_with(with_model(
                    lambda st: st["with"].__setitem__(key, value)),
                    "model step takes only the listed inputs")

    def test_a_scoped_test_command_grant_remains_allowed(self):
        workflow = with_model(lambda st: st["with"].__setitem__(
            "claude_args", st["with"]["claude_args"] + ' --allowedTools "Bash(npm test:*)"'))
        workflow["jobs"]["agent"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
        self.assert_allowed(workflow)


def agent_steps(workflow):
    return workflow["jobs"]["agent"]["steps"]


class EnvSanitiser(unittest.TestCase):
    """A granted test command runs model-edited code, which can write GITHUB_ENV
    and GITHUB_PATH for every later step of the job."""

    assert_fails_with = WorkflowRegressions.assert_fails_with

    def test_sanitiser_removed_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        order = agent_steps(workflow)
        order.remove(step(workflow, "agent", "sanitize"))
        self.assert_fails_with(workflow, "the env sanitiser")

    def test_sanitiser_moved_after_collect_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        order = agent_steps(workflow)
        sanitize = step(workflow, "agent", "sanitize")
        order.remove(sanitize)
        collect = next(s for s in order if s.get("name") == "Collect the patch")
        order.insert(order.index(collect) + 1, sanitize)
        self.assert_fails_with(workflow, "immediately after the model step")

    def test_sanitiser_running_checkout_code_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        step(workflow, "agent", "sanitize")["run"] = "bash .github/sanitize"
        self.assert_fails_with(workflow, "the env sanitiser runs exactly")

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
            for var in ("BASH_ENV", "LD_PRELOAD", "NODE_OPTIONS", "DYLD_INSERT_LIBRARIES"):
                self.assertIn(var + "=\n", env_file.read_text())


def run_step_text(run, env, cwd):
    base = {"PATH": os.defpath + os.pathsep + os.path.dirname(shutil.which("git") or ""),
            "HOME": str(cwd), "GIT_CONFIG_NOSYSTEM": "1"}
    return subprocess.run(["bash", "-e", "-o", "pipefail", "-c", run], env={**base, **env},
                          cwd=cwd, capture_output=True, text=True, timeout=20)


class CredentialScan(unittest.TestCase):
    """Collect refuses a credential shape in anything publish would post or push."""

    def collect(self, pr_body, files=None, red=None, change_class="agent:coverage"):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            git = ["git", "-c", "user.name=t", "-c", "user.email=t@t"]
            subprocess.run(git + ["init", "-q"], cwd=repo, check=True)
            (repo / "README").write_text("x\n")
            subprocess.run(git + ["add", "README"], cwd=repo, check=True)
            subprocess.run(git + ["commit", "-qm", "init"], cwd=repo, check=True)
            for name, text in (files or {"src.txt": "a change\n"}).items():
                (repo / name).write_text(text)
            (repo / ".agent").mkdir()
            (repo / ".agent/pr-body.md").write_text(pr_body)
            if red is not None:
                (repo / ".agent/red-run.txt").write_text(red)
            run = next(s for s in agent_steps(BASE) if s.get("name") == "Collect the patch")["run"]
            return run_step_text(run, {"CLASS": change_class}, repo)

    def assert_refused(self, proc, where, value):
        self.assertNotEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn(where, proc.stderr)
        self.assertNotIn(value, proc.stdout + proc.stderr)

    def test_token_in_pr_body_is_refused_without_echoing_it(self):
        value = "sk-ant-oat01-FAKEFAKEFAKE"
        self.assert_refused(self.collect("Body\n" + value + "\n"), ".agent/pr-body.md", value)

    def test_key_in_red_run_is_refused(self):
        value = "sk-ant-api03-AAAAbbbb_cccc-dddd"
        self.assert_refused(self.collect("Body\n", red="exit 1 " + value, change_class="agent:fix"),
                            ".agent/red-run.txt", value)

    def test_key_in_the_staged_patch_is_refused(self):
        value = "sk-ant-api03-AAAAbbbb_cccc-dddd"
        self.assert_refused(self.collect("Body\n", files={"leak.txt": "k=" + value + "\n"}),
                            "the staged patch", value)

    def test_naming_the_credential_remains_allowed(self):
        proc = self.collect("Rotate `ANTHROPIC_API_KEY`; keys start with sk-ant- and are secret.\n")
        self.assertEqual(proc.returncode, 0, proc.stderr)


def contract_env(change_class, can_run_tests):
    body = "Change.\n\n## Tests to land\n- Named regression\n"
    return {"PATH": os.path.dirname(shutil.which("jq") or "") + os.pathsep + os.defpath,
            "ISSUE_BODY": body, "ISSUE_LABELS": json.dumps(["agent:go", change_class]),
            "AGENT_CAN_RUN_TESTS": can_run_tests}


class TestGrantForFix(unittest.TestCase):
    """An agent:fix issue owes a RED run the model cannot produce without a test command."""

    assert_fails_with = WorkflowRegressions.assert_fails_with

    def contract(self, change_class, can_run_tests):
        with tempfile.TemporaryDirectory() as tmp:
            output = Path(tmp) / "output"
            proc = run_step_text(step(BASE, "agent", "contract")["run"],
                                 {**contract_env(change_class, can_run_tests),
                                  "GITHUB_OUTPUT": str(output)}, Path(tmp))
            return proc, output.read_text() if output.exists() else ""

    def test_fix_without_a_test_grant_is_refused_before_the_model(self):
        proc, output = self.contract("agent:fix", "false")
        self.assertNotEqual(proc.returncode, 0)
        self.assertIn("grants the model no test command", output)

    def test_coverage_without_a_test_grant_remains_allowed(self):
        proc, output = self.contract("agent:coverage", "false")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(output.strip(), "class=agent:coverage")

    def test_fix_with_a_test_grant_remains_allowed(self):
        proc, output = self.contract("agent:fix", "true")
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertEqual(output.strip(), "class=agent:fix")

    def test_flag_and_grant_must_agree(self):
        granted = with_model(lambda st: st["with"].__setitem__(
            "claude_args", st["with"]["claude_args"] + ' --allowedTools "Bash(npm test:*)"'))
        self.assert_fails_with(granted, "AGENT_CAN_RUN_TESTS is 'true' exactly when")
        claimed = copy.deepcopy(BASE)
        claimed["jobs"]["agent"]["env"]["AGENT_CAN_RUN_TESTS"] = "true"
        self.assert_fails_with(claimed, "AGENT_CAN_RUN_TESTS is 'true' exactly when")

    def test_flag_overridden_at_step_scope_is_rejected(self):
        workflow = copy.deepcopy(BASE)
        step(workflow, "agent", "contract")["env"]["AGENT_CAN_RUN_TESTS"] = "true"
        self.assert_fails_with(workflow, "AGENT_CAN_RUN_TESTS is set on the agent job only")



def review_steps(workflow):
    return workflow["jobs"]["review"]["steps"]


def review_model(workflow):
    return step(workflow, "review", "review_model")


def review_copy(workflow):
    return next(s for s in review_steps(workflow) if "cp " in s.get("run", ""))


def comment_step(workflow):
    return next(s for s in workflow["jobs"]["publish"]["steps"]
                if "gh pr comment" in s.get("run", ""))


def with_review(mutate):
    workflow = copy.deepcopy(BASE)
    mutate(workflow)
    return workflow


def set_review_args(extra=None, replace=None):
    def mutate(wf):
        w = review_model(wf)["with"]
        args = " ".join(w["claude_args"].split())
        if replace:
            args = args.replace(*replace)
        w["claude_args"] = args + (" " + extra if extra else "")
    return mutate


FAKE_GH = """gh() { printf '%s\\0' "$@" >> "$GH_CALLS"; printf '\\n' >> "$GH_CALLS"; }
export -f gh
"""


class ReviewJob(unittest.TestCase):
    """The second model run: its own job, read-only, fed the patch and the event body."""

    assert_fails_with = WorkflowRegressions.assert_fails_with
    assert_allowed = GrantRegressions.assert_allowed

    def test_review_job_shape_mutants_are_rejected(self):
        def write_perm(wf):
            wf["jobs"]["review"]["permissions"]["pull-requests"] = "write"

        def always(wf):
            wf["jobs"]["review"]["if"] = "always() && needs.agent.outputs.ready == 'true'"

        def second_model(wf):
            review_steps(wf).append(copy.deepcopy(review_model(wf)))

        def checkout_ref(wf):
            review_steps(wf)[0]["with"]["ref"] = "${{ github.head_ref }}"

        def checkout_persists(wf):
            del review_steps(wf)[0]["with"]["persist-credentials"]

        def download_in_tree(wf):
            next(s for s in review_steps(wf) if "download-artifact" in s.get("uses", ""))[
                "with"]["path"] = ".agent"

        def other_checkout_sha(wf):
            review_steps(wf)[0]["uses"] = "actions/checkout@" + "0" * 40

        def ignorable_model(wf):
            review_model(wf)["continue-on-error"] = True

        def no_written_check(wf):
            wf["jobs"]["review"]["steps"] = [
                s for s in review_steps(wf) if s.get("run") != "test -s .agent-review/review.md"]

        def upload_directory(wf):
            next(s for s in review_steps(wf) if "upload-artifact" in s.get("uses", ""))[
                "with"]["path"] = ".agent-review/"

        def no_slot_output(wf):
            del wf["jobs"]["agent"]["outputs"]["slot"]

        cases = ((write_perm, "holds exactly contents: read"),
                 (always, "runs exactly when the agent succeeded"),
                 (second_model, "`review` invokes the model exactly once"),
                 (checkout_ref, "trusted default branch, not a ref"),
                 (checkout_persists, "persists no credential"),
                 (download_in_tree, "downloads the patch outside the checkout"),
                 (other_checkout_sha, "is pinned to the SHA agent uses"),
                 (ignorable_model, "conditional or ignorable"),
                 (no_written_check, "fails when the model wrote no review"),
                 (upload_directory, "uploads only .agent-review/review.md"),
                 (no_slot_output, "exposes the picked slot for the review job"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                self.assert_fails_with(with_review(mutate), expect)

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

        cases = ((append('cp "$RUNNER_TEMP/agent/issue-body.md" .agent-review/'),
                  "copies only the patch out of the artefact"),
                 (body_from_artifact, "copies only the patch out of the artefact"),
                 (append('cp -r "$RUNNER_TEMP/agent" .agent-review/'),
                  "copies only the patch out of the artefact"),
                 (append("bash .github/agent-pick-token"), "runs only mkdir, cp, printf and test"),
                 (append("git apply .agent-review/agent.patch"), "runs only mkdir, cp, printf and test"),
                 (append('printf x > "$RUNNER_TEMP/agent/agent.patch"'),
                  "reads the artefact only through the one copy"),
                 (body_from_other_env, "writes issue-body.md from the event"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                self.assert_fails_with(with_review(mutate), expect)

    def test_review_grant_mutants_are_rejected(self):
        cases = ((set_review_args("--tools Bash"), "passes only"),
                 (set_review_args("--settings x.json"), "passes only"),
                 (set_review_args("--mcp-config x.json"), "passes only"),
                 (set_review_args("--add-dir /"), "passes only"),
                 (set_review_args("--setting-sources user"), "passes only"),
                 (set_review_args("--fallback-model x"), "passes no `--fallback-model`"),
                 (set_review_args(replace=("--restricted ", "")),
                  "passes --restricted once, as a bare switch"),
                 (set_review_args(replace=("--restricted ", "--restricted=false ")),
                  "passes --restricted once, as a bare switch"),
                 (set_review_args(replace=("--strict-mcp-config ", "")),
                  "passes --strict-mcp-config once, as a bare switch"),
                 (set_review_args(replace=("acceptEdits", "default")),
                  "permission mode is acceptEdits"),
                 (set_review_args('--allowedTools "Bash(npm test:*)"'),
                  "exactly Read, Glob and Grep"),
                 (set_review_args(replace=("Read,Glob,Grep", "Read,Glob")),
                  "exactly Read, Glob and Grep"),
                 (set_review_args(replace=('--disallowedTools "Bash"', "")),
                  "denies Bash outright"),
                 (set_review_args(replace=("--model ${{ env.AGENT_MODEL }}",
                                           "--model claude-haiku-4-5")),
                  "the model runs on"))
        for mutate, expect in cases:
            workflow = with_review(mutate)
            with self.subTest(expect=expect,
                              args=review_model(workflow)["with"]["claude_args"][-50:]):
                self.assert_fails_with(workflow, expect)

    def test_review_input_mutants_are_rejected(self):
        def extra_input(wf):
            review_model(wf)["with"]["plugins"] = "x@y"

        def settings(wf):
            review_model(wf)["with"]["settings"] = "{}"

        def pick_form(wf):
            review_model(wf)["with"]["claude_code_oauth_token"] = \
                "${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', steps.pick.outputs.slot)] }}"

        def static_slot(wf):
            review_model(wf)["with"]["claude_code_oauth_token"] = \
                "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN_2 }}"

        def other_model(wf):
            wf["jobs"]["review"]["env"]["AGENT_MODEL"] = "claude-haiku-4-5"

        def title_in_prompt(wf):
            review_model(wf)["with"]["prompt"] += " ${{ github.event.issue.title }}"

        def no_issue_in_prompt(wf):
            review_model(wf)["with"]["prompt"] = review_model(wf)["with"]["prompt"].replace(
                ".agent-review/issue-body.md", "the issue")

        cases = ((extra_input, "takes only the listed inputs"),
                 (settings, "inline settings are exactly"),
                 (pick_form, "in its own job's form"),
                 (static_slot, "the token through the agent's slot"),
                 (other_model, "runs the model the agent job pins"),
                 (title_in_prompt, "interpolates the validated class and nothing else"),
                 (no_issue_in_prompt, "names the patch, the issue and the review file"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                self.assert_fails_with(with_review(mutate), expect)

    def test_review_form_of_the_slot_lookup_is_refused_in_the_agent_job(self):
        workflow = copy.deepcopy(BASE)
        model_step(workflow)["with"]["claude_code_oauth_token"] = \
            review_model(BASE)["with"]["claude_code_oauth_token"]
        self.assert_fails_with(workflow, "in its own job's form")

    def test_a_wider_deny_list_on_the_reviewer_remains_allowed(self):
        self.assert_allowed(with_review(set_review_args(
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
            proc = run_step_text(review_copy(BASE)["run"],
                                 {"RUNNER_TEMP": str(tmp / "runner"),
                                  "ISSUE_BODY": "The body a human labelled.\n"}, work)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(sorted(p.name for p in (work / ".agent-review").iterdir()),
                             ["agent.patch", "issue-body.md"])
            self.assertEqual((work / ".agent-review/issue-body.md").read_text(),
                             "The body a human labelled.\n")
            self.assertEqual((work / ".agent-review/agent.patch").read_text(),
                             "diff --git a/x b/x\n")


class ReviewComment(unittest.TestCase):
    """publish posts one comment: the review, or a fixed line saying none ran."""

    assert_fails_with = WorkflowRegressions.assert_fails_with

    def run_comment(self, review_result):
        with tempfile.TemporaryDirectory() as tmp:
            calls = Path(tmp) / "calls"
            env = {"PATH": os.defpath, "GH_CALLS": str(calls), "REVIEW_RESULT": review_result,
                   "PR_URL": "https://example.invalid/pr/9",
                   "RUN_URL": "https://example.invalid/run/1"}
            proc = subprocess.run(["bash", "-e", "-o", "pipefail", "-c",
                                   FAKE_GH + comment_step(BASE)["run"]],
                                  env=env, cwd=tmp, capture_output=True, text=True, timeout=10)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            return [line.split("\0")[:-1] for line in calls.read_text().splitlines()]

    def test_a_successful_review_is_posted_from_its_file(self):
        self.assertEqual(self.run_comment("success"),
                         [["pr", "comment", "https://example.invalid/pr/9",
                           "--body-file", ".agent-review/review.md"]])

    def test_a_failed_or_skipped_review_posts_the_fixed_line(self):
        for result in ("failure", "skipped", "cancelled"):
            with self.subTest(result=result):
                self.assertEqual(self.run_comment(result),
                                 [["pr", "comment", "https://example.invalid/pr/9", "--body",
                                   "No automated review ran for this pull request "
                                   "(run: https://example.invalid/run/1). Review the diff by hand."]])

    def test_publish_mutants_are_rejected(self):
        def needs_agent_only(wf):
            wf["jobs"]["publish"]["needs"] = "agent"

        def always(wf):
            wf["jobs"]["publish"]["if"] = "${{ always() && needs.agent.outputs.ready == 'true' }}"

        def no_agent_result(wf):
            wf["jobs"]["publish"]["if"] = "${{ !cancelled() && needs.agent.outputs.ready == 'true' }}"

        def disjunction(wf):
            wf["jobs"]["publish"]["if"] = ("${{ !cancelled() && needs.agent.result == 'success' "
                                          "&& needs.agent.outputs.ready == 'true' || true }}")

        def edit(old, new):
            def mutate(wf):
                comment_step(wf)["run"] = comment_step(wf)["run"].replace(old, new, 1)
            mutate.__name__ = new[:40]
            return mutate

        def second_call(wf):
            comment_step(wf)["run"] += 'gh pr comment "$PR_URL" --body-file .agent-review/review.md\n'

        def both_unconditional(wf):
            comment_step(wf)["run"] = (
                'gh pr comment "$PR_URL" --body-file .agent-review/review.md\n'
                'gh pr comment "$PR_URL" --body "No automated review ran for this pull request '
                '(run: $RUN_URL). Review the diff by hand."\n')

        def before_create(wf):
            order = wf["jobs"]["publish"]["steps"]
            post = comment_step(wf)
            order.remove(post)
            order.insert(order.index(step(wf, "publish", "pr")), post)

        def review_as_pr_body(wf):
            pr = step(wf, "publish", "pr")
            pr["run"] = pr["run"].replace(".agent/pr-body.md", ".agent-review/review.md")

        def download_unconditional(wf):
            del next(s for s in wf["jobs"]["publish"]["steps"]
                     if (s.get("with") or {}).get("name") == "agent-review")["if"]

        def other_run_url(wf):
            comment_step(wf)["env"]["RUN_URL"] = "${{ github.event.issue.html_url }}"

        cases = ((needs_agent_only, "waits for both `agent` and `review`"),
                 (always, "publishes only after the agent succeeded"),
                 (no_agent_result, "publishes only after the agent succeeded"),
                 (disjunction, "publishes only after the agent succeeded"),
                 (edit('"$PR_URL" --body-file', '"$OTHER_PR" --body-file'),
                  "comments only the review file"),
                 (edit(".agent-review/review.md", ".agent/pr-body.md"),
                  "comments only the review file"),
                 (edit("--body-file .agent-review/review.md", "--body-file -"),
                  "comments only the review file"),
                 (edit("--body-file .agent-review/review.md",
                       "--body-file .agent-review/review.md --edit-last"),
                  "comments only the review file"),
                 (edit("--body-file .agent-review/review.md",
                       "--body-file .agent-review/review.md --delete-last"),
                  "comments only the review file"),
                 (edit("Review the diff by hand.", "All good."), "comments only the review file"),
                 (second_call, "exactly one comment call on each branch"),
                 (both_unconditional, "runs exactly its pinned if/else"),
                 (before_create, "follows `gh pr create`"),
                 (review_as_pr_body, "only as patch, PR body or review data"),
                 (download_unconditional, "only after a successful review"),
                 (other_run_url, "from their fixed expressions"))
        for mutate, expect in cases:
            with self.subTest(mutation=mutate.__name__):
                self.assert_fails_with(with_review(mutate), expect)


if __name__ == "__main__":
    unittest.main(verbosity=2)
