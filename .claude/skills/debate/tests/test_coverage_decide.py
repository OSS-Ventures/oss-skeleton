"""Third review: per-claim coverage (H2), judging after a collapse (H1) and cluster continuity (H6)."""
from support import Base, fact, fenced, proposal

CLAIM_A, CLAIM_B = "A is fast", "B is cheap"


def two_claims(first_ids=("expl-1-f1",), second_ids=()):
    return {**proposal(), "claims": [{"text": CLAIM_A, "fact_ids": list(first_ids), "reasoning": "r"},
                                     {"text": CLAIM_B, "fact_ids": list(second_ids), "reasoning": "r"}]}


class Coverage(Base):
    def seed(self, effort="medium", facts=None):
        self.new_run(effort)
        self.ingest_obj("fact", facts or [fact("expl-1-f1"), fact("expl-1-f2", status="unverifiable")], "seed.txt")

    def put(self, pid, author, vendor, obj=None, revises=None):
        if revises:
            self.dispatch_debater(revises)  # a revision answers a dispatched debater round (J8)
        raw = self.write(f"raw_{pid}.txt", fenced(obj or proposal()))
        extra = ["--revises", revises] if revises else []
        return self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", pid,
                       "--author", author, "--vendor", vendor, "--model", "modl", *extra)

    def check(self, pid, claim, verifier, passed=True):
        return self.ingest_obj("decisive", {"proposal": pid, "claim": claim, "passed": passed,
                                            "verifier": verifier}, f"d_{pid}_{verifier}.txt")

    def packet_for_check(self, pid, expect=0):
        code, _, err = self.run_cli("packet", "--run", self.run_id, "--role", "verifier", "--reader", "ver-5",
                                    "--claims", pid)
        self.assertEqual(code, expect, err)

    def decide(self):
        return self.ok("decide", "--run", self.run_id)


class TestClaimCoverage(Coverage):  # H2
    def agreeing(self, obj_a, obj_b):
        self.put("p1", "ag-1", "claude", obj_a)
        self.put("p2", "ag-2", "codex", obj_b)
        self.tally({"p1": "c1", "p2": "c1"})

    def test_claims_resting_on_a_verified_fact_still_need_one_decisive_check(self):
        # J4 changed the old rule (zero-check wins): verify decisive claims always, even on agreement
        self.seed()
        self.agreeing(proposal(), proposal())
        out = self.decide()
        self.assertEqual((out["outcome"], out["decisive_check_owed"]), ("needs_verification", ["p1"]))
        self.check("p1", CLAIM_A, "ver-9")
        out = self.decide()
        self.assertEqual((out["outcome"], out["winner"]), ("winner", "p1"))

    def test_claim_without_a_verified_fact_lists_itself_as_uncovered(self):
        self.seed()
        self.agreeing(proposal(fact_ids=("expl-1-f2",)), proposal())
        out = self.decide()
        self.assertEqual(out["outcome"], "needs_verification")
        self.assertEqual(out["uncovered_claims"], {"p1": [CLAIM_A]})
        self.check("p1", CLAIM_A, "ver-9")
        self.assertEqual(self.decide()["outcome"], "winner")

    def test_one_covered_claim_does_not_cover_its_uncovered_sibling(self):
        self.seed()
        self.agreeing(two_claims(), proposal())
        self.assertEqual(self.decide()["uncovered_claims"], {"p1": [CLAIM_B]})
        self.check("p1", CLAIM_A, "ver-9")  # bound to the other claim's text: still owed
        self.assertEqual(self.decide()["uncovered_claims"], {"p1": [CLAIM_B]})
        self.check("p1", CLAIM_B, "ver-9")
        self.assertEqual(self.decide()["outcome"], "winner")

    def test_a_check_on_one_claim_is_not_enough_when_two_are_uncovered(self):
        self.seed()
        self.agreeing(two_claims((), ()), proposal())
        self.check("p1", CLAIM_A, "ver-9")
        self.assertEqual(self.decide()["uncovered_claims"], {"p1": [CLAIM_B]})

    def test_a_revision_needs_fresh_checks(self):
        self.seed()
        self.put("p1", "ag-1", "claude", proposal(fact_ids=("expl-1-f2",)))
        self.put("p2", "ag-2", "codex", proposal())
        self.tally({"p1": "c1", "p2": "c1"})
        self.check("p1", CLAIM_A, "ver-9")
        self.put("p1r", "ag-1", "claude", proposal(fact_ids=("expl-1-f2",)), revises="p1")
        self.tally({"p1r": "c1", "p2": "c1"}, name="c2.json")
        out = self.decide()
        self.assertEqual((out["outcome"], out["uncovered_claims"]), ("needs_verification", {"p1r": [CLAIM_A]}))
        self.check("p1r", CLAIM_A, "ver-9")
        self.assertEqual(self.decide()["winner"], "p1r")

    def test_at_max_an_uncovered_claim_needs_two_distinct_verifiers(self):
        self.seed("max")
        self.agreeing(proposal(fact_ids=("expl-1-f2",)), proposal())
        self.check("p1", CLAIM_A, "ver-9")
        out = self.decide()
        self.assertEqual((out["outcome"], out["reasons"]), ("needs_verification", {"p1": "needs_second_verifier"}))
        self.check("p1", CLAIM_A, "ver-8")
        self.assertEqual(self.decide()["outcome"], "winner")

    def test_a_failed_check_still_disqualifies_a_covered_claim(self):
        self.seed()
        self.put("p1", "ag-1", "claude")
        self.put("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c2"})
        self.check("p1", CLAIM_A, "ver-9", passed=False)
        self.assertIn("decisive_claim_failed", self.decide()["disqualified"]["p1"])


class TestCollapsedJudging(Coverage):  # H1
    def collapse(self, refuted):
        self.seed(facts=[fact("expl-1-f1", status="refuted" if refuted else "verified"), fact("expl-1-f2")])
        self.put("p1", "ag-1", "claude", proposal(fact_ids=("expl-1-f1",)))
        self.put("p2", "ag-2", "codex", proposal(fact_ids=("expl-1-f2",)))
        self.tally({"p1": "c1", "p2": "c2"})
        self.put("p1r", "ag-1", "claude", proposal(fact_ids=("expl-1-f2",)), revises="p1")
        self.put("p2r", "ag-2", "codex", proposal(fact_ids=("expl-1-f2",)), revises="p2")
        self.tally({"p1r": "m1", "p2r": "m1"}, name="final.json")

    def test_superseded_representatives_never_win_after_a_collapse(self):
        self.collapse(refuted=True)
        self.packet_for_check("p1", expect=2)  # a superseded position can no longer be dispatched for checking
        out = self.decide()
        self.assertEqual((out["outcome"], out["unverified"]), ("needs_verification", ["p1r", "p2r"]))  # J7
        self.check("p1r", CLAIM_A, "ver-9")
        self.check("p2r", CLAIM_A, "ver-9")
        self.judge(["p1", "p2"], "AB", "p1", "jdg-1")  # the old position's judgements must not decide
        self.judge(["p1", "p2"], "BA", "p1", "jdg-2", vendor="claude")
        out = self.decide()
        self.assertNotIn(out["winner"], ("p1", "p2"))
        self.assertEqual(out["outcome"], "needs_judgements")
        self.assertEqual({tuple(m["pair"]) for m in out["missing"]}, {("p1r", "p2r")})
        self.judge(["p1r", "p2r"], "AB", "p2r", "jdg-3")
        self.judge(["p1r", "p2r"], "BA", "p2r", "jdg-4")
        out = self.decide()
        self.assertEqual((out["winner"], out["winner_by"]), ("p2r", "judged"))

    def test_without_a_refuted_fact_the_revisions_are_judged_and_win(self):
        self.collapse(refuted=False)
        self.check("p1r", CLAIM_A, "ver-9")
        self.check("p2r", CLAIM_A, "ver-9")
        self.judge(["p1r", "p2r"], "AB", "p1r", "jdg-1")
        self.judge(["p1r", "p2r"], "BA", "p1r", "jdg-2")
        self.assertEqual(self.decide()["winner"], "p1r")

    def test_sole_survivor_after_a_collapse_is_an_active_revision(self):
        self.seed(facts=[fact("expl-1-f1", status="refuted"), fact("expl-1-f2")])
        self.put("p1", "ag-1", "claude", proposal(fact_ids=("expl-1-f2",)))
        self.put("p2", "ag-2", "codex", proposal(fact_ids=("expl-1-f1",)))
        self.tally({"p1": "c1", "p2": "c2"})
        self.put("p1r", "ag-1", "claude", proposal(fact_ids=("expl-1-f2",)), revises="p1")
        self.put("p2r", "ag-2", "codex", proposal(fact_ids=("expl-1-f1",)), revises="p2")
        self.tally({"p1r": "m1", "p2r": "m1"}, name="final.json")
        self.check("p1r", CLAIM_A, "ver-9")
        out = self.decide()
        self.assertEqual((out["winner"], out["winner_by"]), ("p1r", "sole_survivor"))
        self.assertIn("p2r", out["disqualified"])


class TestClusterContinuity(Coverage):  # H6
    def five(self):
        self.seed(facts=[fact("expl-1-f1")])
        for pid, vendor in (("p1", "claude"), ("p2", "claude"), ("p3", "codex"), ("p4", "codex"),
                            ("p5", "claude")):
            self.put(pid, f"ag-{pid}", vendor)
        self.tally({"p1": "c1", "p2": "c1", "p3": "c1", "p4": "c1", "p5": "c2"})
        for pid in ("p1", "p5"):  # checked either way: the finding is about which cluster wins, not coverage
            self.check(pid, CLAIM_A, "ver-9")

    def test_swapped_cluster_labels_cannot_hand_the_win_to_the_minority(self):
        self.five()
        self.tally({"p5": "c1", "p1": "c2", "p2": "c2", "p3": "c2", "p4": "c2"}, name="swap.json")
        out = self.decide()
        self.assertEqual((out["winner"], out["winner_by"]), ("p1", "unanimous_verified"))

    def test_unswapped_labels_still_win_with_the_agreed_cluster(self):
        self.five()
        self.tally({"p1": "c1", "p2": "c1", "p3": "c1", "p4": "c1", "p5": "c2"}, name="same.json")
        self.assertEqual(self.decide()["winner"], "p1")
