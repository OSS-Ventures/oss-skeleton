"""The Codex-off contract: Codex is never dispatched when the codex module is off or the CLI is absent.
At low and medium the run is Claude-only and finishes degraded with the reason; at high and max it refuses to start.
Hermetic: the probe is injected or patched, and no Codex process ever runs."""
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

from support import Base, fact

import debate_codex  # noqa: E402  (support puts bin/ on sys.path)
import debate_core  # noqa: E402

CODEX_REQUIRED = "Codex is required"


def completed(stdout="", returncode=0):
    return SimpleNamespace(stdout=stdout, stderr="", returncode=returncode)


class TestProbe(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)

    def features(self, body):
        path = self.root / ".skeleton" / "features"
        path.parent.mkdir(parents=True)
        path.write_text(f"#!/usr/bin/env python3\n{body}\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)

    def probe(self, cli="/usr/bin/codex", launcher_rc=0):
        """The launcher's own `check` is faked (exit code `launcher_rc`): the real one is exercised in
        test_review_round, against a fake CLI at and below the version floor."""
        def run(cmd, **kwargs):
            if cmd[-1] == "check":
                return completed(returncode=launcher_rc)
            return subprocess.run(cmd, **kwargs)
        launcher = self.root / ".claude" / "bin" / "codex-run"
        launcher.parent.mkdir(parents=True, exist_ok=True)
        launcher.write_text("#!/bin/sh\n")
        launcher.chmod(0o755)
        return debate_codex.codex_unavailable(self.root, which=lambda name: cli if name == "codex" else None, run=run)

    def test_a_project_without_a_module_selection_has_every_module_on(self):
        self.assertIsNone(self.probe())

    def test_the_cli_must_be_present(self):
        self.assertEqual(self.probe(cli=None), "cli_absent")

    def test_a_cli_the_launcher_refuses_is_unusable(self):
        self.assertEqual(self.probe(launcher_rc=1), "cli_unusable")

    def test_a_selection_naming_codex_with_the_cli_present_is_available(self):
        self.features("print('core tdd codex')")
        self.assertIsNone(self.probe())

    def test_a_selection_without_codex_is_module_off_even_with_the_cli_present(self):
        self.features("print('core tdd review')")
        self.assertEqual(self.probe(), "module_off")

    def test_codex_as_a_substring_of_another_module_is_not_the_codex_module(self):
        self.features("print('core codex-extras')")
        self.assertEqual(self.probe(), "module_off")

    def test_an_unreadable_selection_fails_closed(self):
        self.features("import sys; sys.exit(3)")
        self.assertEqual(self.probe(), "module_selection_unreadable")

    def test_the_selection_is_asked_through_the_projects_own_features_command(self):
        calls = []

        def run(cmd, **kwargs):
            calls.append((cmd, kwargs.get("cwd")))
            return completed("core codex\n")  # the launcher's check, too, exits 0
        (self.root / ".claude" / "bin").mkdir(parents=True)
        (self.root / ".claude" / "bin" / "codex-run").write_text("#!/bin/sh\n")
        (self.root / ".claude" / "bin" / "codex-run").chmod(0o755)
        self.features("print('unused')")
        got = debate_codex.codex_unavailable(self.root, which=lambda _: "/x/codex", run=run)
        self.assertIsNone(got)
        self.assertEqual(calls[0][0][-1], "selected")
        self.assertEqual(calls[0][1], self.root)


class Contract(Base):
    def off(self, reason="module_off"):
        patcher = mock.patch.object(debate_codex, "codex_unavailable", return_value=reason)
        patcher.start()
        self.addCleanup(patcher.stop)

    def init_plan(self, effort):
        run_id = self.ok("init", "--effort", effort, "--", "topic")["run_id"]
        plan = self.ok("plan", "--run", run_id, *(["--confirm"] if effort == "max" else []))
        return run_id, plan


class TestCodexAvailable(Contract):
    def test_every_effort_keeps_its_codex_proposers_and_the_cross_vendor_judging(self):
        for effort in debate_core.EFFORT_LEVELS:
            with self.subTest(effort=effort):
                _, plan = self.init_plan(effort)
                self.assertIn("codex", {p["vendor"] for p in plan["proposers"]})
                self.assertEqual(plan["codex"], {"available": True, "reason": None})
                self.assertFalse(plan["claude_only"])

    def test_the_codex_roster_names_a_configuration_selected_model_not_a_hardcoded_one(self):
        _, plan = self.init_plan("medium")
        models = {p["model"] for p in plan["proposers"] if p["vendor"] == "codex"}
        self.assertEqual(models, {debate_core.CODEX_MODEL})
        self.assertNotRegex(debate_core.CODEX_MODEL, r"gpt-")


class TestCodexOff(Contract):
    def test_low_runs_claude_only_with_two_proposers(self):
        self.off()
        _, plan = self.init_plan("low")
        self.assertEqual({p["vendor"] for p in plan["proposers"]}, {"claude"})
        self.assertGreaterEqual(len(plan["proposers"]), 2)
        self.assertEqual(plan["codex"], {"available": False, "reason": "module_off"})
        self.assertTrue(plan["claude_only"])

    def test_medium_runs_claude_only_and_keeps_its_contest_round(self):
        self.off("cli_absent")
        _, plan = self.init_plan("medium")
        self.assertEqual({p["vendor"] for p in plan["proposers"]}, {"claude"})
        self.assertEqual((plan["contest_rounds"], plan["judges_per_order"]), (1, 1))
        self.assertEqual(plan["codex"]["reason"], "cli_absent")

    def test_high_and_max_refuse_to_start_and_create_no_run(self):
        self.off()
        for effort in ("high", "max"):
            with self.subTest(effort=effort):
                code, _, err = self.run_cli("init", "--effort", effort, "--", "topic")
                self.assertEqual(code, 2)
                self.assertIn(CODEX_REQUIRED, err)
                self.assertIn("module_off", err)
        self.assertFalse((self.root / "runs").exists() and any((self.root / "runs").iterdir()))

    def test_a_plan_after_codex_went_away_refuses_and_writes_nothing(self):
        run_id = self.ok("init", "--effort", "high", "--", "topic")["run_id"]
        self.off("cli_absent")
        code, _, err = self.run_cli("plan", "--run", run_id)
        self.assertEqual(code, 2)
        self.assertIn(CODEX_REQUIRED, err)
        self.assertFalse((self.root / "runs" / run_id / "plan.json").exists())

    def test_a_claude_only_run_finishes_degraded_with_the_reason(self):
        self.off()
        self.new_run("low")
        self.ingest_obj("fact", fact(), "seed_fact.txt")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "claude")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        self.ok("decide", "--run", self.run_id)
        out = self.ok("finish", "--run", self.run_id)
        self.assertEqual(out["state"], "degraded")
        self.assertIn("codex_unavailable_module_off", out["reasons"])
        self.assertIn("single_vendor", out["reasons"])

    def test_a_run_with_codex_available_and_two_vendors_still_completes(self):
        self.new_run("low")
        self.ingest_obj("fact", fact(), "seed_fact.txt")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        self.ok("decide", "--run", self.run_id)
        out = self.ok("finish", "--run", self.run_id)
        self.assertEqual(out["state"], "complete")
        self.assertFalse([r for r in out["reasons"] if r.startswith("codex_unavailable")])

    def test_an_abort_before_plan_never_needs_the_codex_probe(self):
        self.off()
        run_id = self.ok("init", "--effort", "low", "--", "topic")["run_id"]
        out = self.ok("finish", "--run", run_id, "--aborted", "agents_unavailable")
        self.assertEqual(out["state"], "aborted")

