"""The frozen vote and the decision rule."""
import unittest

from support import (Base, fact, fenced)


class TestTally(Base):
    def setUp(self):
        super().setUp()
        self.new_run("high")
        for pid, vendor in (("p1", "claude"), ("p2", "claude"), ("p3", "codex"), ("p4", "codex")):
            self.ingest_proposal(pid, f"ag-{pid}", vendor)

    def test_sample_and_vendor_agreement_reported_separately(self):
        out = self.tally({"p1": "c1", "p2": "c1", "p3": "c1", "p4": "c2"})
        self.assertEqual(out["sample_agreement"], 0.75)
        self.assertEqual(out["vendor_positions"]["claude"], "c1")
        self.assertIsNone(out["vendor_positions"]["codex"])
        self.assertFalse(out["vendor_unanimous"])
        self.assertLess(out["vendor_agreement"], 1.0)

    def test_unanimous_at_vendor_level_despite_sample_disagreement(self):
        out = self.tally({"p1": "c1", "p2": "c1", "p3": "c1", "p4": "c1"})
        self.assertTrue(out["vendor_unanimous"])
        self.assertEqual(out["sample_agreement"], 1.0)

    def test_refuses_assignment_without_rationale(self):
        data = {"clusters": [{"id": "c1", "representative": "p1", "summary": "s"}],
                "assignments": [{"proposal": p, "cluster": "c1", "rationale": "ok"} for p in ("p1", "p2", "p3")]
                + [{"proposal": "p4", "cluster": "c1", "rationale": "  "}]}
        code, _, err = self.run_cli("tally", "--run", self.run_id, "--clusters", self.write("c.json", data))
        self.assertEqual(code, 2)
        self.assertIn("rationale", err)

    def test_refuses_incomplete_or_unknown_assignments(self):
        data = {"clusters": [{"id": "c1", "representative": "p1", "summary": "s"}],
                "assignments": [{"proposal": "p1", "cluster": "c1", "rationale": "r"}]}
        code, _, _ = self.run_cli("tally", "--run", self.run_id, "--clusters", self.write("c.json", data))
        self.assertEqual(code, 2)

    def test_invalid_proposals_excluded_from_vote(self):
        raw = self.write("bad.txt", "garbage")
        self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", "p5",
                "--author", "ag-5", "--vendor", "codex", "--model", "modl")
        out = self.tally({"p1": "c1", "p2": "c1", "p3": "c1", "p4": "c1"})
        self.assertEqual(out["n_valid"], 4)

    def test_tally_is_frozen_second_tally_keeps_baseline(self):
        self.tally({"p1": "c1", "p2": "c1", "p3": "c1", "p4": "c1"})
        initial = (self.run_dir / "tally.json").read_text()
        out = self.tally({"p1": "c1", "p2": "c2", "p3": "c2", "p4": "c2"}, name="c2.json")
        self.assertEqual((self.run_dir / "tally.json").read_text(), initial)
        self.assertTrue((self.run_dir / "tally_final.json").exists())
        self.assertEqual(out["stage"], "final")

class TestDecide(Base):
    def new_run(self, effort="low", confirm=True):
        run_id = super().new_run(effort, confirm)
        self.ingest_obj("fact", fact(), "seed_fact.txt")  # proposals cite f1 (F19)
        return run_id

    def decide(self):
        return self.ok("decide", "--run", self.run_id)

    def test_fewer_than_two_valid_proposals_is_insufficient(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.assertEqual(self.decide()["outcome"], "insufficient")

    def test_decide_requires_tally(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        code, _, err = self.run_cli("decide", "--run", self.run_id)
        self.assertEqual(code, 2)
        self.assertIn("tally", err)

    def test_vendor_unanimous_and_verified_skips_judging(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        out = self.decide()
        self.assertEqual((out["outcome"], out["winner"], out["judging_skipped"]),
                         ("winner", "p1", True))

    def test_unanimity_without_decisive_verification_does_not_win(self):
        self.new_run("low")
        self.ingest_obj("fact", fact("expl-1-f2", status="unverifiable"), "f2.txt")  # claims on it need a decisive check
        self.ingest_proposal("p1", "aaa", "claude", fact_ids=("expl-1-f2",))
        self.ingest_proposal("p2", "bbb", "codex", fact_ids=("expl-1-f2",))
        self.tally({"p1": "c1", "p2": "c1"})
        out = self.decide()
        self.assertEqual(out["outcome"], "needs_verification")
        self.assertFalse(out["judging_skipped"])

    def test_failed_decisive_claim_disqualifies(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1", passed=False)
        self.verify_decisive("p2", passed=False, verifier="ver-8")
        self.tally({"p1": "c1", "p2": "c1"})
        out = self.decide()
        self.assertEqual(out["outcome"], "unresolved")
        self.assertIn("decisive_claim_failed", out["disqualified"]["p1"])

    def test_single_vendor_agreement_still_judged(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "claude")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        out = self.decide()
        self.assertFalse(out["judging_skipped"])

    def test_shared_false_fact_disqualifies_every_position(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude", fact_ids=("expl-1-f1",))
        self.ingest_proposal("p2", "bbb", "codex", fact_ids=("expl-1-f1",))
        self.ingest_obj("fact", fact("expl-1-f1", status="refuted"))
        self.verify_decisive("p1")
        self.verify_decisive("p2", verifier="ver-8")
        self.tally({"p1": "c1", "p2": "c1"})
        out = self.decide()
        self.assertEqual(out["outcome"], "unresolved")
        self.assertIsNone(out["winner"])
        self.assertIn("relies_on_refuted_fact:expl-1-f1", out["disqualified"]["p2"])

    def test_alternative_wins_when_other_position_relies_on_refuted_fact(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude", fact_ids=("expl-1-f1",))
        self.ingest_proposal("p2", "bbb", "codex", fact_ids=("expl-1-f2",))
        self.ingest_obj("fact", [fact("expl-1-f1", status="refuted"), fact("expl-1-f2")])
        self.verify_decisive("p1")
        self.verify_decisive("p2")
        self.tally({"p1": "c1", "p2": "c2"})
        out = self.decide()
        self.assertEqual((out["outcome"], out["winner"], out["winner_by"]),
                         ("winner", "p2", "sole_survivor"))

    def test_needs_judgements_lists_missing(self):
        self.two_cluster_setup()
        out = self.decide()
        self.assertEqual(out["outcome"], "needs_judgements")
        self.assertEqual({(m["order"]) for m in out["missing"]}, {"AB", "BA"})

    def test_winner_when_both_orders_agree(self):
        self.two_cluster_setup()
        self.judge(["p1", "p2"], "AB", "p1", "jdg1")
        self.judge(["p1", "p2"], "BA", "p1", "jdg2")
        out = self.decide()
        self.assertEqual((out["outcome"], out["winner"], out["winner_by"]), ("winner", "p1", "judged"))

    def test_order_split_unresolved(self):
        self.two_cluster_setup()
        self.judge(["p1", "p2"], "AB", "p1", "jdg1")
        self.judge(["p1", "p2"], "BA", "p2", "jdg2")
        out = self.decide()
        self.assertEqual((out["outcome"], out["reason"]), ("unresolved", "order_split"))
        self.assertEqual(sorted(out["competing"]), ["p1", "p2"])

    def test_tie_unresolved(self):
        self.two_cluster_setup()
        self.judge(["p1", "p2"], "AB", "tie", "jdg1")
        self.judge(["p1", "p2"], "BA", "p1", "jdg2")
        out = self.decide()
        self.assertEqual((out["outcome"], out["reason"]), ("unresolved", "tie"))

    def test_judge_disagreement_within_an_order(self):
        self.two_cluster_setup("high")
        for order in ("AB", "BA"):
            self.judge(["p1", "p2"], order, "p1", f"{order}-j1")
        self.judge(["p1", "p2"], "AB", "p2", "AB-j2")
        self.judge(["p1", "p2"], "BA", "p1", "BA-j2")
        out = self.decide()
        self.assertEqual((out["outcome"], out["reason"]), ("unresolved", "judge_disagreement"))

    def test_high_needs_two_judges_per_order(self):
        self.two_cluster_setup("high")
        self.judge(["p1", "p2"], "AB", "p1", "jdg1")
        self.judge(["p1", "p2"], "BA", "p1", "jdg2")
        self.assertEqual(self.decide()["outcome"], "needs_judgements")

    def test_duplicate_judge_identity_counts_once(self):
        self.two_cluster_setup("high")
        for _ in range(2):
            self.judge(["p1", "p2"], "AB", "p1", "same")
            self.judge(["p1", "p2"], "BA", "p1", "other")
        self.assertEqual(self.decide()["outcome"], "needs_judgements")

    def test_cycle_unresolved(self):
        self.new_run("low")
        for pid, vendor in (("p1", "claude"), ("p2", "codex"), ("p3", "claude")):
            self.ingest_proposal(pid, f"a{pid}", vendor)
            self.verify_decisive(pid)
        self.tally({"p1": "c1", "p2": "c2", "p3": "c3"})
        for pair, winner in ((["p1", "p2"], "p1"), (["p2", "p3"], "p2"), (["p1", "p3"], "p3")):
            for order in ("AB", "BA"):
                self.judge(pair, order, winner, f"j-{order}-{pair[0]}")
        out = self.decide()
        self.assertEqual((out["outcome"], out["reason"]), ("unresolved", "cycle"))

    def test_three_way_condorcet_winner(self):
        self.new_run("low")
        for pid, vendor in (("p1", "claude"), ("p2", "codex"), ("p3", "claude")):
            self.ingest_proposal(pid, f"a{pid}", vendor)
            self.verify_decisive(pid)
        self.tally({"p1": "c1", "p2": "c2", "p3": "c3"})
        for pair, winner in ((["p1", "p2"], "p1"), (["p2", "p3"], "p2"), (["p1", "p3"], "p1")):
            for order in ("AB", "BA"):
                self.judge(pair, order, winner, f"j-{order}-{pair[0]}")
        self.assertEqual(self.decide()["winner"], "p1")

    def test_judgement_validation(self):
        self.two_cluster_setup()
        self.judge_packet("vrr", ["p1", "p2"], "AB")  # one open packet: refused replies leave it open
        for bad in ({"judge": "vrr", "pair": ["p1", "p2"], "order": "XY", "winner": "p1", "rationale": "r"},
                    {"judge": "vrr", "pair": ["p1", "p2"], "order": "AB", "winner": "p3", "rationale": "r"},
                    {"judge": "vrr", "pair": ["p1", "zz"], "order": "AB", "winner": "p1", "rationale": "r"},
                    {"judge": "vrr", "pair": ["p1", "p2"], "order": "AB", "winner": "p1", "rationale": ""}):
            raw = self.write("bad.txt", fenced({**bad, "vendor": "claude"}))
            code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "judgement", "--file", raw,
                                      "--reader", "vrr")
            self.assertEqual(code, 2, bad)

    def test_post_contest_tally_drives_decision(self):
        self.new_run("low")
        self.ingest_proposal("p1", "aaa", "claude")
        self.ingest_proposal("p2", "bbb", "codex")
        self.verify_decisive("p1")
        self.verify_decisive("p2")  # J7: a collapse verifies every frozen representative before judging
        self.tally({"p1": "c1", "p2": "c2"})
        self.tally({"p1": "c1", "p2": "c1"}, name="after.json")
        out = self.decide()
        # F11: judging is skipped only on the FROZEN initial vote; post-contest agreement still judges.
        self.assertFalse(out["judging_skipped"])
        self.assertNotEqual(out.get("winner_by"), "unanimous_verified")
        self.assertEqual(out["outcome"], "needs_judgements")  # G2: the collapse is judged, never a sole survivor


if __name__ == "__main__":
    unittest.main()
