"""Full-review cycle 2: a Codex proposal before any plan (1), unbounded citation errors (2), a non-executable
launcher (4). Each rule pairs a failing input with one that must stay allowed."""
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from support import Base, fact, fenced, proposal

import debate_codex  # noqa: E402  (support puts bin/ on sys.path)


class Run(Base):
    seed_cited_facts = False

    def ingest_raw(self, pid, obj, vendor="claude", expect=0, run_id=None):
        raw = self.write(f"raw_{pid}.txt", fenced(obj))
        code, out, err = self.run_cli("ingest", "--run", run_id or self.run_id, "--kind", "proposal", "--file", raw,
                                      "--id", pid, "--author", f"auth-{pid}", "--vendor", vendor, "--model", "modl")
        self.assertEqual(code, expect, err)
        return err if expect else out


class TestCodexBeforePlan(Run):  # 1
    def test_a_codex_proposal_before_plan_is_refused(self):
        run_id = self.ok("init", "--effort", "low", "--", "topic")["run_id"]
        err = self.ingest_raw("p1", proposal(fact_ids=()), "codex", 2, run_id)
        self.assertIn("plan", err)

    def test_the_same_proposal_after_a_plan_with_codex_is_accepted(self):
        self.new_run("low")
        self.ingest_raw("p1", proposal(fact_ids=()), "codex")


class TestBoundedCitationErrors(Run):  # 2
    def setUp(self):
        super().setUp()
        self.new_run("low")
        self.ingest_obj("fact", fact(), "f.txt")
        self.ingest_raw("p1", proposal(), "claude")
        self.ingest_raw("p2", proposal(), "claude")

    def writer_packet(self):
        return self.run_cli("packet", "--run", self.run_id, "--role", "writer", "--reader", "wri-1", "--include",
                            "decisive.json")

    def unknown(self, n):
        return tuple(f"x{i:05d}-" + "z" * 40 for i in range(n))

    def test_thousands_of_unknown_ids_leave_the_writer_packet_buildable(self):
        self.ingest_raw("p3", proposal(fact_ids=self.unknown(3000)), "claude")
        entry = json.loads((self.run_dir / "ingest.json").read_text())["p3"]
        self.assertFalse(entry["valid"])
        self.assertEqual(len(entry["unknown_fact_ids"]), 3000)  # the full detail stays in ingest.json
        code, _, err = self.writer_packet()
        self.assertEqual(code, 0, err)
        text = (self.run_dir / "packets" / "wri-1.md").read_text()
        self.assertLess(len(text), 20_000)
        self.assertIn("3000", text)

    def test_a_citation_that_is_not_a_short_name_is_refused(self):
        self.ingest_raw("p3", proposal(fact_ids=("x" * 5000,)), "claude")
        entry = json.loads((self.run_dir / "ingest.json").read_text())["p3"]
        self.assertFalse(entry["valid"])
        self.assertLess(len(json.dumps(entry)), 1000)

    def test_many_claims_with_malformed_ids_give_one_bounded_error(self):
        many = proposal()
        many["claims"] = [{"text": f"claim {i}", "fact_ids": ["?"], "reasoning": "r"} for i in range(1500)]
        self.ingest_raw("p3", many, "claude")
        entry = json.loads((self.run_dir / "ingest.json").read_text())["p3"]
        self.assertFalse(entry["valid"])
        self.assertEqual(len(entry["errors"]), 1)
        self.assertIn("1500", entry["errors"][0])
        code, _, err = self.writer_packet()
        self.assertEqual(code, 0, err)
        self.assertLess(len((self.run_dir / "packets" / "wri-1.md").read_text()), 20_000)

    def test_a_single_malformed_id_still_names_itself(self):
        self.ingest_raw("p3", proposal(fact_ids=("bad id",)), "claude")
        entry = json.loads((self.run_dir / "ingest.json").read_text())["p3"]
        self.assertFalse(entry["valid"])
        self.assertIn("bad id", entry["errors"][0])

    def test_a_few_unknown_ids_still_name_themselves_and_the_packet_builds(self):
        self.ingest_raw("p3", proposal(fact_ids=self.unknown(3)), "claude")
        entry = json.loads((self.run_dir / "ingest.json").read_text())["p3"]
        self.assertFalse(entry["valid"])
        self.assertIn("x00000", entry["errors"][0])
        self.assertEqual(self.writer_packet()[0], 0)


class TestRefusalNamesTheLauncher(Run):
    def test_the_cli_unusable_refusal_names_a_non_executable_launcher_and_the_check(self):
        with mock.patch.object(debate_codex, "codex_unavailable", return_value="cli_unusable"):
            code, _, err = self.run_cli("init", "--effort", "high", "--", "topic")
        self.assertEqual(code, 2)
        self.assertIn("not executable", err)
        self.assertIn(".claude/bin/codex-run check", err)


class TestLauncherMustBeExecutable(unittest.TestCase):  # 4
    def probe(self, mode):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        launcher = Path(tmp.name) / ".claude" / "bin" / "codex-run"
        launcher.parent.mkdir(parents=True)
        launcher.write_text("#!/bin/sh\nexit 0\n")
        launcher.chmod(mode)
        with mock.patch("subprocess.run") as ran:
            ran.return_value.returncode = 0
            return debate_codex.codex_unavailable(Path(tmp.name), which=lambda _: "/x/codex", run=ran)

    def test_a_launcher_without_the_exec_bit_is_unusable(self):
        self.assertEqual(self.probe(0o644), "cli_unusable")

    def test_an_executable_launcher_is_accepted(self):
        self.assertIsNone(self.probe(0o755))
