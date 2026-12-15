"""Arguments, init, plan and the entry point."""
import json
import os
import unittest
from pathlib import Path

from support import (Base, debate_args, debate_core, debate_store)


class TestArguments(Base):
    def test_default_effort_and_plain_topic(self):
        got = debate_args.parse_invocation(["Monorepo", "or", "polyrepo?"])
        self.assertEqual((got["effort"], got["topic"]), ("medium", "Monorepo or polyrepo?"))

    def test_double_dash_makes_topic_literal_even_if_it_starts_with_flag(self):
        got = debate_args.parse_invocation(["--effort", "high", "--", "--effort", "low", "is", "a", "flag?"])
        self.assertEqual(got["effort"], "high")
        self.assertEqual(got["topic"], "--effort low is a flag?")

    def test_unknown_flag_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--bogus", "topic"])

    def test_bad_effort_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--effort", "extreme", "--", "t"])

    def test_effort_equals_form(self):
        self.assertEqual(debate_args.parse_invocation(["--effort=max", "--", "t"])["effort"], "max")

    def test_empty_topic_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--effort", "low"])

    def test_file_topic_read(self):
        path = self.write("topic.md", "A long brief")
        got = debate_args.parse_invocation(["--file", str(path)])
        self.assertEqual(got["topic"], "A long brief")

    def test_file_missing_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--file", str(self.root / "nope.md")])

    def test_file_not_regular_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--file", str(self.root)])

    def test_file_oversize_refused(self):
        path = self.write("big.md", "x" * (debate_core.MAX_TOPIC_BYTES + 1))
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--file", str(path)])

    def test_file_and_inline_topic_refused(self):
        path = self.write("t.md", "x")
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--file", str(path), "--", "also inline"])

    def test_file_missing_value_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--file"])

    def test_oversize_inline_topic_refused(self):
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--", "x" * (debate_core.MAX_TOPIC_BYTES + 1)])

    def test_file_not_utf8_refused(self):
        path = self.root / "bin.md"
        path.write_bytes(b"\xff\xfe\x00bad")
        with self.assertRaises(debate_core.DebateError):
            debate_args.parse_invocation(["--file", str(path)])

class TestInitPlan(Base):
    def test_init_creates_opaque_id_and_manifest(self):
        data = self.ok("init", "--effort", "low", "--", "Q?")
        self.assertRegex(data["run_id"], r"^[0-9a-f]{16}$")
        manifest = json.loads((Path(data["run_dir"]) / "manifest.json").read_text())
        self.assertEqual(manifest["effort"], "low")
        self.assertEqual(manifest["run_id"], data["run_id"])

    def test_init_error_is_nonzero_with_message(self):
        code, _, err = self.run_cli("init", "--bogus", "t")
        self.assertEqual(code, 2)
        self.assertIn("unknown flag", err)

    def test_runs_dirs_are_distinct(self):
        a = self.ok("init", "--", "q")["run_id"]
        b = self.ok("init", "--", "q")["run_id"]
        self.assertNotEqual(a, b)

    def test_plan_matches_effort_table(self):
        expected = {"low": (0, 2), "medium": (2, 3), "high": (4, 4), "max": (6, 6)}
        for effort, (explorers, proposers) in expected.items():
            self.new_run(effort)
            plan = json.loads((self.run_dir / "plan.json").read_text())
            self.assertEqual(plan["explorers"], explorers, effort)
            self.assertEqual(len(plan["proposers"]), proposers, effort)

    def test_plan_contest_rounds_and_judges(self):
        rounds = {}
        for effort in ("low", "medium", "high", "max"):
            self.new_run(effort)
            plan = json.loads((self.run_dir / "plan.json").read_text())
            rounds[effort] = (plan["contest_rounds"], plan["judges_per_order"])
        self.assertEqual(rounds, {"low": (0, 1), "medium": (1, 1), "high": (1, 2), "max": (2, 2)})

    def test_plan_vendor_balance_at_max(self):
        self.new_run("max")
        plan = json.loads((self.run_dir / "plan.json").read_text())
        vendors = [p["vendor"] for p in plan["proposers"]]
        self.assertEqual((vendors.count("claude"), vendors.count("codex")), (3, 3))

    def test_plan_has_caps_and_advisory_estimate(self):
        self.new_run("medium")
        plan = json.loads((self.run_dir / "plan.json").read_text())
        for key in ("max_calls", "max_packet_bytes", "advisory_tokens"):
            self.assertGreater(plan[key], 0)
        self.assertTrue(plan["advisory_note"])

    def test_max_refused_without_confirm(self):
        data = self.ok("init", "--effort", "max", "--", "q")
        code, _, err = self.run_cli("plan", "--run", data["run_id"])
        self.assertEqual(code, 2)
        self.assertIn("confirm", err)

    def test_plan_unknown_run_refused(self):
        code, _, err = self.run_cli("plan", "--run", "0" * 16)
        self.assertEqual(code, 2)

    def test_malformed_run_id_refused(self):
        code, _, _ = self.run_cli("plan", "--run", "../etc")
        self.assertEqual(code, 2)

class TestMisc(Base):
    def test_unknown_subcommand_is_error(self):
        code, _, err = self.run_cli("explode")
        self.assertEqual(code, 2)

    def test_no_args_is_error(self):
        self.assertEqual(self.run_cli()[0], 2)

    def test_runs_dir_defaults_to_repo_debates(self):
        os.environ.pop(debate_core.RUNS_ENV)
        self.assertEqual(debate_store.runs_root().name, ".debates")


if __name__ == "__main__":
    unittest.main()
