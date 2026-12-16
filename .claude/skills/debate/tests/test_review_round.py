"""Full-review round: Codex refused in a Claude-only run (1), the CLI floor (2), the anonymisation bypass (3),
a stale decisive reply (4), the reserved proposal id (5), the plan refusal message (7).
Each rule pairs a failing input with one that must stay allowed."""
import os
import re
import stat
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from fifth_support import Fifth
from support import fact, fenced, proposal

import debate_codex  # noqa: E402  (support puts bin/ on sys.path)

ROOT = Path(__file__).resolve().parents[4]


class CodexOffRun(Fifth):
    def go_off(self, reason="module_off"):
        patcher = mock.patch.object(debate_codex, "codex_unavailable", return_value=reason)
        patcher.start()
        self.addCleanup(patcher.stop)

    def propose(self, pid, vendor, expect, *extra):
        raw = self.write(f"raw_{pid}.txt", fenced(proposal()))
        return self.cli(expect, "ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", pid,
                        "--author", f"auth-{pid}", "--vendor", vendor, "--model", "modl", *extra)


class TestCodexRefusedWhenOff(CodexOffRun):  # 1
    def test_a_codex_proposal_is_refused_on_a_plan_without_codex(self):
        self.go_off()
        self.new_run("low")
        self.assertIn("codex", self.propose("p1", "codex", 2).lower())

    def test_a_claude_proposal_is_still_accepted_on_that_plan(self):
        self.go_off()
        self.new_run("low")
        self.propose("p1", "claude", 0)

    def test_a_codex_proposal_is_accepted_on_a_plan_with_codex(self):
        self.new_run("low")
        self.propose("p1", "codex", 0)

    def test_a_codex_judge_packet_is_refused_on_a_plan_without_codex(self):
        self.go_off()
        self.new_run("medium")
        self.ingest_obj("fact", fact("expl-1-f1"))
        self.propose("p1", "claude", 0)
        self.propose("p2", "claude", 0)
        (self.run_dir / "brief.md").write_text("brief")
        args = ["--vendor", "codex", "--order", "AB", "--brief", "--include", "ledger.json", "proposals/p1.json",
                "proposals/p2.json"]
        self.assertIn("codex", self.packet("judge", "jdg-1", 2, *args).lower())
        args[1] = "claude"
        self.packet("judge", "jdg-2", 0, *args)


class TestCliFloor(unittest.TestCase):  # 2
    def probe_with(self, version):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        fake = Path(tmp.name) / "codex"
        fake.write_text(f"#!/bin/sh\necho 'codex-cli {version}'\n")
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)
        env = {**os.environ, "PATH": f"{tmp.name}:/usr/bin:/bin"}
        with mock.patch.dict(os.environ, env, clear=True):
            return debate_codex.codex_unavailable(ROOT)

    def floor(self):
        return re.search(r'CODEX_MIN_VERSION="([0-9.]+)"', (ROOT / ".claude/bin/codex-run").read_text()).group(1)

    def test_a_cli_below_the_floor_is_unusable(self):
        self.assertEqual(self.probe_with("0.1.0"), "cli_unusable")

    def test_a_cli_at_the_floor_is_available(self):
        self.assertIsNone(self.probe_with(self.floor()))

    def test_a_missing_launcher_is_unusable_not_available(self):
        with tempfile.TemporaryDirectory() as tmp:
            self.assertEqual(debate_codex.codex_unavailable(Path(tmp), which=lambda _: "/x/codex"), "cli_unusable")


class TestAnonymisationBypass(Fifth):  # 3
    seed_cited_facts = False  # this class tests the refusal of an unknown id

    def setUp(self):
        super().setUp()
        self.new_run("medium")

    def test_unknown_claim_and_proposal_keys_are_dropped_at_ingest(self):
        self.ingest_obj("fact", fact("expl-1-f1"))
        obj = proposal()
        obj["claims"][0]["id"] = "Claude"
        obj["extra"] = {"id": "codex"}
        self.ingest_proposal_obj("p1", obj)
        stored = (self.run_dir / "proposals" / "p1.json").read_text()
        self.assertNotIn("Claude", stored)
        self.assertNotIn("extra", stored)

    def test_a_fact_id_missing_from_the_ledger_makes_the_proposal_invalid(self):
        obj = proposal(fact_ids=("opus-codex",))
        self.ingest_proposal_obj("p1", obj)
        errors = (self.run_dir / "ingest.json").read_text()
        self.assertIn("opus-codex", errors)
        self.assertFalse((self.run_dir / "proposals" / "p1.json").exists())

    def test_a_ledger_fact_id_is_still_accepted(self):
        self.ingest_obj("fact", fact("expl-1-f1"))
        self.ingest_proposal_obj("p1", proposal(fact_ids=("expl-1-f1",)))
        self.assertTrue((self.run_dir / "proposals" / "p1.json").exists())

    def ingest_proposal_obj(self, pid, obj):
        raw = self.write(f"raw_{pid}.txt", fenced(obj))
        return self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", pid,
                       "--author", f"auth-{pid}", "--vendor", "claude", "--model", "modl")


class TestStaleDecisiveReply(Fifth):  # 4
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.claims_proposal("p1", "ag-1", "claude", ["A is fast"])
        self.claims_proposal("p2", "ag-2", "claude", ["B is cheap"])

    def handles(self, reader):
        return {s["proposal"]: s["handle"] for s in self.meta(reader)["dispatched"]}

    def test_the_handle_carries_a_per_dispatch_nonce(self):
        self.packet("verifier", "vr-1", 0, "--claims", "p1")
        self.assertRegex(self.handles("vr-1")["p1"], r"^A\.1-[0-9a-f]{8}$")

    def test_an_old_reply_does_not_bind_to_the_next_packets_handle(self):
        self.packet("verifier", "vr-1", 0, "--claims", "p1")
        old = self.handles("vr-1")["p1"]
        self.ingest("decisive", {"handle": old, "passed": True}, 0, "--reader", "vr-1")
        self.packet("verifier", "vr-1", 0, "--claims", "p2")  # the same label and position, another claim
        self.ingest("decisive", {"handle": old, "passed": True}, 2, "--reader", "vr-1")
        self.ingest("decisive", {"handle": "A.1", "passed": True}, 2, "--reader", "vr-1")
        self.assertNotIn("B is cheap", (self.run_dir / "decisive.json").read_text())

    def test_a_fresh_reply_is_accepted(self):
        self.packet("verifier", "vr-1", 0, "--claims", "p1")
        self.ingest("decisive", {"handle": self.handles("vr-1")["p1"], "passed": True}, 0, "--reader", "vr-1")
        self.packet("verifier", "vr-1", 0, "--claims", "p2")
        self.ingest("decisive", {"handle": self.handles("vr-1")["p2"], "passed": True}, 0, "--reader", "vr-1")
        self.assertIn("B is cheap", (self.run_dir / "decisive.json").read_text())


class TestReservedProposalId(Fifth):  # 5
    def test_a_proposal_may_not_be_named_ledger(self):
        self.new_run("low")
        raw = self.write("raw.txt", fenced(proposal()))
        err = self.cli(2, "ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", "ledger",
                       "--author", "auth-1", "--vendor", "claude", "--model", "modl")
        self.assertIn("ledger", err)

    def test_an_id_that_only_contains_ledger_is_allowed(self):
        self.new_run("low")
        raw = self.write("raw.txt", fenced(proposal()))
        self.cli(0, "ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", "ledger2",
                 "--author", "auth-1", "--vendor", "claude", "--model", "modl")


class TestPlanRefusalMessage(CodexOffRun):  # 7
    def test_a_late_refusal_says_the_run_exists_and_how_to_close_it(self):
        run_id = self.ok("init", "--effort", "high", "--", "topic")["run_id"]
        self.go_off("cli_absent")
        err = self.cli(2, "plan", "--run", run_id)
        self.assertNotIn("Nothing was started", err)
        self.assertIn(f"finish --run {run_id} --aborted codex_unavailable_cli_absent", err)

    def test_an_init_refusal_still_says_nothing_was_started(self):
        self.go_off()
        err = self.cli(2, "init", "--effort", "high", "--", "topic")
        self.assertIn("Nothing was started", err)
