"""Terminal state and participation."""
import unittest

from support import (Base, fact)


class TestFinish(Base):
    def new_run(self, effort="low", confirm=True):
        run_id = super().new_run(effort, confirm)
        self.ingest_obj("fact", fact(), "seed_fact.txt")  # proposals cite f1 (F19)
        return run_id

    def finish(self, *extra):
        return self.ok("finish", "--run", self.run_id, *extra)

    def complete_run(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        self.ok("decide", "--run", self.run_id)

    def test_complete_writes_marker_last(self):
        self.complete_run()
        out = self.finish()
        self.assertEqual(out["state"], "complete")
        self.assertEqual((self.run_dir / "COMPLETE").read_text().strip(), "complete")

    def test_missing_codex_single_vendor_degraded(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "claude")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        self.ok("decide", "--run", self.run_id)
        out = self.finish()
        self.assertEqual(out["state"], "degraded")
        self.assertIn("single_vendor", out["reasons"])

    def test_short_roster_degraded(self):
        self.new_run("medium")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        self.ok("decide", "--run", self.run_id)
        out = self.finish()
        self.assertEqual(out["state"], "degraded")
        self.assertIn("short_roster", out["reasons"])

    def test_insufficient_when_under_two_valid(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        out = self.finish()
        self.assertEqual(out["state"], "insufficient")
        self.assertTrue((self.run_dir / "COMPLETE").exists())

    def test_aborted_with_reason(self):
        self.new_run("low")
        out = self.finish("--aborted", "injection suspected in ledger")
        self.assertEqual(out["state"], "aborted")
        self.assertIn("injection", out["reasons"][0])

    def test_no_verification_is_degraded(self):
        self.new_run("low")
        self.ingest_obj("fact", fact("expl-1-f2", status="unverifiable"), "f2.txt")  # claims on it need a decisive check
        self.ingest_proposal("p1", "aaa", "claude", fact_ids=("expl-1-f2",))
        self.ingest_proposal("p2", "bbb", "codex", fact_ids=("expl-1-f2",))
        self.tally({"p1": "c1", "p2": "c1"})
        self.ok("decide", "--run", self.run_id)
        out = self.finish()
        self.assertEqual(out["state"], "degraded")
        self.assertIn("verification_missing", out["reasons"])

    def test_unresolved_decision_is_still_complete(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1")
        self.verify_decisive("p2")
        self.tally({"p1": "c1", "p2": "c2"})
        self.judge(["p1", "p2"], "AB", "p1", "jdg1")
        self.judge(["p1", "p2"], "BA", "p2", "jdg2")
        self.ok("decide", "--run", self.run_id)
        self.assertEqual(self.finish()["state"], "complete")

    def test_participation_records_requested_and_observed(self):
        self.complete_run()
        out = self.finish()
        self.assertEqual(sorted(out["observed"]["vendors"]), ["claude", "codex"])
        self.assertEqual(len(out["requested"]["proposers"]), 2)
        self.assertEqual(sorted(out["observed"]["models"]), ["modl"])


if __name__ == "__main__":
    unittest.main()
