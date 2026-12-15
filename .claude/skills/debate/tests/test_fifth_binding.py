"""Fifth review, binding: finder (K5), verdict immutability and conflicts (K4), verifier dispatch (K2),
claim handles (K3), round order (K7), proposal id case (K9) and cluster rationale (K10).
Each rule pairs a failing input with one that must stay allowed."""
from fifth_support import Fifth
from support import fact


class TestFinderBinding(Fifth):  # K5
    def setUp(self):
        super().setUp()
        self.new_run("medium")

    def test_an_explorer_reply_needs_its_reader(self):
        err = self.ingest("fact", fact("ex1-f1", "unchecked", "ex1"), 2)
        self.assertIn("--reader", err)

    def test_found_by_must_be_the_reader(self):
        err = self.ingest("fact", fact("ex1-f1", "unchecked", "ex2"), 2, "--reader", "ex1")
        self.assertIn("found_by", err)

    def test_the_id_needs_the_readers_prefix(self):
        err = self.ingest("fact", fact("f1", "unchecked", "ex1"), 2, "--reader", "ex1")
        self.assertIn("ex1-", err)

    def test_a_missing_found_by_is_set_from_the_reader(self):
        bare = {k: v for k, v in fact("ex1-f1", "unchecked", "ex1").items() if k != "found_by"}
        self.ingest("fact", bare, 0, "--reader", "ex1")
        self.assertEqual(self.ledger()["ex1-f1"]["found_by"], "ex1")

    def test_a_bound_reply_is_accepted(self):
        self.ingest("fact", [fact("ex1-f1", "unchecked", "ex1"), fact("ex1-f2", "unchecked", "ex1")], 0,
                    "--reader", "ex1")
        self.assertEqual(sorted(self.ledger()), ["ex1-f1", "ex1-f2"])


class TestVerdictConflicts(Fifth):  # K4
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.seed()
        for reader in ("vr-1", "vr-2"):
            self.packet("verifier", reader, 0, "--include", "ledger.json")
        self.verdict("vr-1")

    def test_a_checked_fact_cannot_be_downgraded_to_unchecked(self):
        err = self.ingest("fact", fact("ex1-f1", "unchecked", "ex1"), 2, "--reader", "ex1")
        self.assertIn("downgrade", err)
        self.assertEqual(self.ledger()["ex1-f1"]["status"], "verified")

    def test_a_conflicting_verdict_from_another_verifier_is_refused(self):
        err = self.verdict("vr-2", status="refuted", expect=2)
        self.assertIn("conflict", err)
        self.assertEqual(self.ledger()["ex1-f1"]["status"], "verified")
        self.assertEqual(self.ledger()["ex1-f1"]["verified_by"], "vr-1")

    def test_the_same_verdict_from_another_verifier_keeps_the_first(self):
        self.verdict("vr-2", status="verified")
        self.assertEqual(self.ledger()["ex1-f1"]["verified_by"], "vr-1")

    def test_the_same_verifier_may_repeat_its_verdict(self):
        self.verdict("vr-1", status="verified")
        self.assertEqual(self.ledger()["ex1-f1"]["status"], "verified")


class TestVerifierDispatch(Fifth):  # K2
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.seed()
        self.claims_proposal("p1", "ag-1", "claude", ["A is fast"])

    def test_a_second_packet_is_refused_while_facts_are_unanswered(self):
        self.packet("verifier", "vr-1", 0, "--include", "ledger.json")
        err = self.packet("verifier", "vr-1", 2, "--include", "ledger.json")
        self.assertIn("not answered", err)
        self.verdict("vr-1")
        self.packet("verifier", "vr-1", 0, "--include", "ledger.json")

    def test_a_second_packet_is_refused_while_claims_are_unanswered(self):
        self.packet("verifier", "vr-1", 0, "--claims", "p1")
        err = self.packet("verifier", "vr-1", 2, "--claims", "p1")
        self.assertIn("not answered", err)
        self.ingest("decisive", {"handle": self.handle("vr-1", 1), "passed": True}, 0, "--reader", "vr-1")
        self.packet("verifier", "vr-1", 0, "--claims", "p1")

    def test_a_new_reader_is_not_blocked(self):
        self.packet("verifier", "vr-1", 0, "--include", "ledger.json")
        self.packet("verifier", "vr-2", 0, "--include", "ledger.json")

    def test_each_dispatch_has_its_own_packet_id(self):
        first = self.packet("verifier", "vr-1", 0, "--include", "ledger.json")["packet_id"]
        self.verdict("vr-1")
        second = self.packet("verifier", "vr-1", 0, "--include", "ledger.json")["packet_id"]
        self.assertNotEqual(first, second)
        self.assertEqual(self.meta("vr-1")["packet_id"], second)

    def test_a_reply_for_a_superseded_dispatch_is_refused(self):
        first = self.packet("verifier", "vr-1", 0, "--include", "ledger.json")["packet_id"]
        self.verdict("vr-1")
        second = self.packet("verifier", "vr-1", 0, "--include", "ledger.json")["packet_id"]
        err = self.verdict("vr-1", "--packet", first, expect=2)
        self.assertIn("superseded", err)
        self.verdict("vr-1", "--packet", second)


class TestClaimHandles(Fifth):  # K3
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.claims_proposal("p1", "ag-1", "claude", ["A is fast", "A is cheap"])
        self.packet("verifier", "vr-1", 0, "--claims", "p1")

    def check(self, items, expect, reader="vr-1"):
        return self.ingest("decisive", items, expect, "--reader", reader)

    def shown(self, n):  # the handle the packet showed for the n-th claim, nonce included
        return self.handle("vr-1", n)

    def test_the_packet_shows_each_claim_with_a_handle(self):
        claims = self.body("vr-1", "Claim set A")["claims"]
        self.assertEqual([(c["handle"], c["text"]) for c in claims], [(self.shown(1), "A is fast"), (self.shown(2), "A is cheap")])

    def test_a_check_by_handle_alone_is_stored_with_the_claim_text(self):
        self.check([{"handle": self.shown(2), "passed": True}], 0)
        stored = self.run_dir / "decisive.json"
        self.assertIn('"A is cheap"', stored.read_text())

    def test_matching_text_beside_the_handle_is_accepted(self):
        self.check({"handle": self.shown(1), "claim": "A is fast", "passed": True}, 0)

    def test_text_that_differs_from_the_displayed_claim_is_refused(self):
        self.assertIn("A.1", self.check({"handle": self.shown(1), "claim": "A is cheap", "passed": True}, 2))

    def test_a_check_without_a_handle_is_refused(self):
        self.assertIn("handle", self.check({"claim": "A is fast", "passed": True}, 2))

    def test_an_unknown_handle_is_refused(self):
        self.assertIn("B.1", self.check({"handle": "B.1", "passed": True}, 2))

    def test_answering_one_handle_twice_is_ambiguous_and_refused(self):
        err = self.check([{"handle": self.shown(1), "passed": True}, {"handle": self.shown(1), "passed": False}], 2)
        self.assertIn("ambiguous", err)
        self.assertNotIn("A is fast", (self.run_dir / "decisive.json").read_text())


class TestRoundOrder(Fifth):  # K7
    def setUp(self):
        super().setUp()
        self.new_run("max")
        self.ingest_proposal("p1", "ag-1", "claude", position="Own")
        self.ingest_proposal("p2", "ag-2", "codex", position="Rival")
        self.tally({"p1": "c1", "p2": "c2"})

    def debater(self, reader, own, number, expect):
        return self.packet("debater", reader, expect, "--round", str(number), "--own", own,
                           "--include", "proposals/p2.json" if own.startswith("p1") else "proposals/p1.json")

    def test_round_two_waits_for_the_round_one_reply(self):
        self.debater("db-1", "p1", 1, 0)
        self.assertIn("round 1", self.debater("db-2", "p1", 2, 2))

    def test_a_duplicate_outstanding_dispatch_is_refused(self):
        self.debater("db-1", "p1", 1, 0)
        self.assertIn("outstanding", self.debater("db-2", "p1", 1, 2))

    def test_round_two_follows_an_ingested_round_one(self):
        self.debater("db-1", "p1", 1, 0)
        self.ingest_proposal("p1r", "ag-1", "claude", position="Revised", revises="p1")
        self.debater("db-2", "p1r", 2, 0)


class TestProposalIdCase(Fifth):  # K9
    def test_an_id_is_normalised_to_lowercase(self):
        self.new_run("low")
        self.assertEqual(self.ingest_proposal("P1", "ag-1", "claude")["id"], "p1")
        self.assertTrue((self.run_dir / "proposals" / "p1.json").exists())

    def test_an_id_aliasing_an_existing_one_is_refused(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        for alias in ("P1", "p1"):
            raw = self.write("again.txt", "x")
            err = self.cli(2, "ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", alias,
                           "--author", "ag-2", "--vendor", "codex", "--model", "modl")
            self.assertIn("already ingested", err)

    def test_a_distinct_lowercase_id_is_unaffected(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.assertEqual(self.ingest_proposal("p2", "ag-2", "codex")["id"], "p2")


class TestClusterRationale(Fifth):  # K10
    def clusters(self, rationale):
        return self.write("cl.json", {"clusters": [{"id": "c1", "representative": "p1"}],
                                      "assignments": [{"proposal": "p1", "cluster": "c1", "rationale": rationale}]})

    def test_a_rationale_must_be_a_non_blank_string(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        for bad in (None, False, 0, ["x"], {"a": 1}, "   "):
            code, _, err = self.run_cli("tally", "--run", self.run_id, "--clusters", self.clusters(bad))
            self.assertEqual(code, 2, bad)
            self.assertIn("rationale", err)
        self.assertEqual(self.cli(0, "tally", "--run", self.run_id, "--clusters", self.clusters("same"))["stage"],
                         "initial")
