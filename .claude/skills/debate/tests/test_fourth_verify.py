"""Fourth review, verification: claim packets (J1), fact binding (J2), batched checks (J3), the decision rule (J4),
revision roots and rounds (J5, J8) and flag preservation (J12). Each pairs a failing input with an allowed one."""
import json

from support import Base, fact, fenced, proposal

CLAIM = "A is fast"


class Fourth(Base):
    def raw(self, kind, obj, expect, *extra):
        if kind == "fact" and "--reader" not in extra and isinstance(obj, dict) and obj.get("status") == "unchecked":
            extra = (*extra, "--reader", obj["found_by"])  # an explorer reply is ingested as its finder's (K5)
        if kind == "decisive" and "--reader" in extra:  # a check names its claim by packet handle (K3)
            obj = self.with_handles(extra[extra.index("--reader") + 1], obj)
        path = self.write("raw_in.txt", fenced(obj))
        code, data, err = self.run_cli("ingest", "--run", self.run_id, "--kind", kind, "--file", path, *extra)
        self.assertEqual(code, expect, err)
        return err if expect else data

    def packet(self, role, reader, expect, *include, extra=()):
        argv = ["packet", "--run", self.run_id, "--role", role, "--reader", reader, *extra]
        code, data, err = self.run_cli(*argv, *(["--include", *include] if include else []))
        self.assertEqual(code, expect, err)
        return err if expect else data

    def meta(self, reader):
        return json.loads((self.run_dir / "packets" / f"{reader}.labels.json").read_text())["_verifier"]

    def ledger(self):
        return {f["id"]: f for f in json.loads((self.run_dir / "ledger.json").read_text())["facts"]}

    def two(self, effort="low"):
        self.new_run(effort)
        self.ingest_obj("fact", fact(), "seed.txt")
        self.ingest_proposal("p1", "ag-1", "claude", position="A")
        self.ingest_proposal("p2", "ag-2", "codex", position="B")

    def check(self, pid, expect, reader="vr-1", claim=CLAIM, passed=True):
        return self.raw("decisive", {"proposal": pid, "claim": claim, "passed": passed}, expect, "--reader", reader)


class TestVerifierClaimPackets(Fourth):  # J1
    def setUp(self):
        super().setUp()
        self.two()

    def test_a_claims_packet_carries_the_claim_texts_anonymised(self):
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1", "--claims", "p2"))
        text = (self.run_dir / "packets" / "vr-1.md").read_text()
        self.assertIn(CLAIM, text)
        self.assertIn("Claim set", text)
        self.assertIn("UNTRUSTED DATA", text)
        for needle in ("p1", "p2", "ag-1", "ag-2", "claude", "codex", "modl"):
            self.assertNotIn(needle, text)

    def test_the_label_to_proposal_mapping_and_dispatch_are_recorded_in_meta(self):
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1", "--claims", "p2"))
        meta = self.meta("vr-1")
        self.assertEqual(sorted(meta["claim_sets"].values()), ["p1", "p2"])
        self.assertTrue(all(k.startswith("Claim set ") for k in meta["claim_sets"]))
        self.assertEqual(sorted((d["proposal"], d["claim"]) for d in meta["dispatched"]),
                         [("p1", CLAIM), ("p2", CLAIM)])

    def test_a_claim_set_must_be_an_active_proposal(self):
        self.assertIn("active", self.packet("verifier", "vr-1", 2, extra=("--claims", "p9")))
        self.write("bad.txt", "no json")
        self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", self.root / "bad.txt", "--id", "p3",
                "--author", "ag-3", "--vendor", "claude", "--model", "modl")
        self.assertIn("active", self.packet("verifier", "vr-1", 2, extra=("--claims", "p3")))

    def test_claims_are_for_verifier_packets_only(self):
        self.assertIn("--claims", self.packet("writer", "wr-1", 2, extra=("--claims", "p1")))

    def test_proposals_are_still_not_includable_raw_by_a_verifier(self):
        self.assertIn("allowed", self.packet("verifier", "vr-1", 2, "proposals/p1.json", extra=("--claims", "p1")))

    def test_a_check_is_accepted_only_for_a_dispatched_pair(self):
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1"))
        self.assertIn("dispatched", self.check("p2", 2))
        self.assertIn("dispatched", self.check("p1", 2, claim="B is cheap"))
        self.assertEqual(self.check("p1", 0)["checks"], 1)

    def test_a_label_from_the_packet_may_stand_for_the_proposal_id(self):
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1"))
        label = next(iter(self.meta("vr-1")["claim_sets"]))
        self.check(label, 0)
        self.assertEqual(json.loads((self.run_dir / "decisive.json").read_text())[0]["proposal"], "p1")

    def test_a_reader_without_dispatched_claims_cannot_check(self):
        self.packet("verifier", "vr-1", 0, "ledger.json")
        self.assertIn("dispatched", self.check("p1", 2))


class TestFactVerdictBinding(Fourth):  # J2
    def setUp(self):
        super().setUp()
        self.new_run("low")
        self.raw("fact", fact("expl-1-f1", status="unchecked"), 0)
        self.packet("verifier", "ver-1", 0, "ledger.json")

    def test_the_meta_records_the_dispatched_fact_identities(self):
        facts = self.meta("ver-1")["facts"]
        self.assertEqual(list(facts), ["expl-1-f1"])
        self.assertEqual(facts["expl-1-f1"]["found_by"], "expl-1")

    def test_a_verdict_for_a_dispatched_fact_is_accepted(self):
        self.raw("fact", fact("expl-1-f1"), 0, "--reader", "ver-1")
        self.assertEqual(self.ledger()["expl-1-f1"]["verified_by"], "ver-1")

    def test_a_brand_new_fact_cannot_arrive_as_a_verdict(self):
        self.assertIn("dispatched", self.raw("fact", fact("expl-1-f7"), 2, "--reader", "ver-1"))
        self.assertNotIn("expl-1-f7", self.ledger())

    def test_a_fact_added_after_the_packet_was_built_is_not_dispatched(self):
        self.raw("fact", fact("expl-1-f8", status="unchecked"), 0)
        self.assertIn("dispatched", self.raw("fact", fact("expl-1-f8"), 2, "--reader", "ver-1"))

    def test_a_verdict_that_changes_the_fact_it_names_is_refused(self):
        self.assertIn("dispatched", self.raw("fact", {**fact("expl-1-f1"), "text": "something else"}, 2, "--reader", "ver-1"))


class TestBatchedChecks(Fourth):  # J3
    def setUp(self):
        super().setUp()
        self.two()
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1", "--claims", "p2"))

    def checks(self):
        path = self.run_dir / "decisive.json"
        return json.loads(path.read_text()) if path.exists() else []

    def test_a_list_of_checks_is_ingested_together(self):
        batch = [{"proposal": p, "claim": CLAIM, "passed": True} for p in ("p1", "p2")]
        self.assertEqual(self.raw("decisive", batch, 0, "--reader", "vr-1")["checks"], 2)
        self.assertEqual(sorted(c["proposal"] for c in self.checks()), ["p1", "p2"])

    def test_one_bad_check_ingests_nothing(self):
        batch = [{"proposal": "p1", "claim": CLAIM, "passed": True},
                 {"proposal": "p2", "claim": "never dispatched", "passed": True}]
        self.assertIn("dispatched", self.raw("decisive", batch, 2, "--reader", "vr-1"))
        self.assertEqual(self.checks(), [])

    def test_an_empty_list_is_refused(self):
        self.assertIn("at least one", self.raw("decisive", [], 2, "--reader", "vr-1"))


class TestDecisionRule(Fourth):  # J4
    def agreeing(self, effort="low"):
        self.two(effort)
        self.tally({"p1": "c1", "p2": "c1"})

    def test_a_claim_covered_by_a_verified_fact_still_needs_one_decisive_check(self):
        self.agreeing()
        out = self.ok("decide", "--run", self.run_id)
        self.assertEqual((out["outcome"], out["decisive_check_owed"]), ("needs_verification", ["p1"]))
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1"))
        self.check("p1", 0)
        self.assertEqual(self.ok("decide", "--run", self.run_id)["winner"], "p1")

    def test_a_fact_verified_by_the_citing_author_does_not_cover_the_claim(self):
        self.new_run("low")
        self.ingest_obj("fact", fact("expl-1-f1", verified_by="ag-1"), "seed.txt")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c1"})
        out = self.ok("decide", "--run", self.run_id)
        self.assertEqual(out["uncovered_claims"], {"p1": [CLAIM]})
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1"))
        self.check("p1", 0)
        self.assertEqual(self.ok("decide", "--run", self.run_id)["winner"], "p1")

    def test_at_max_the_decisive_check_needs_two_distinct_verifiers_even_when_facts_cover(self):
        self.agreeing("max")
        self.packet("verifier", "vr-1", 0, extra=("--claims", "p1"))
        self.check("p1", 0)
        out = self.ok("decide", "--run", self.run_id)
        self.assertEqual((out["outcome"], out["reasons"]), ("needs_verification", {"p1": "needs_second_verifier"}))
        self.packet("verifier", "vr-2", 0, extra=("--claims", "p1"))
        self.check("p1", 0, reader="vr-2")
        self.assertEqual(self.ok("decide", "--run", self.run_id)["winner"], "p1")


class TestRevisionRoots(Fourth):  # J5
    def test_a_revision_of_an_invalid_initial_reply_is_refused(self):
        self.new_run("medium")
        self.write("bad.txt", "no json")
        self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", self.root / "bad.txt", "--id", "p3",
                "--author", "ag-3", "--vendor", "claude", "--model", "modl")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c2"})
        args = ("ingest", "--run", self.run_id, "--kind", "proposal", "--file", self.write("rv.txt", fenced(proposal())),
                "--id", "p3r", "--author", "ag-3", "--vendor", "claude", "--model", "modl", "--revises", "p3")
        code, _, err = self.run_cli(*args)
        self.assertEqual(code, 2)
        self.assertIn("valid", err)

    def test_a_revision_of_a_valid_revision_is_accepted(self):
        self.new_run("max")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c2"})
        self.ingest_proposal("p1r", "ag-1", "claude", revises="p1")
        self.assertTrue(self.ingest_proposal("p1rr", "ag-1", "claude", revises="p1r")["valid"])


class TestRoundBinding(Fourth):  # J8
    def frozen(self, effort):
        self.new_run(effort)
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c2"})

    def revise(self, pid, expect, revises):
        args = ("ingest", "--run", self.run_id, "--kind", "proposal", "--file", self.write("rv.txt", fenced(proposal())),
                "--id", pid, "--author", "ag-1", "--vendor", "claude", "--model", "modl", "--revises", revises)
        code, _, err = self.run_cli(*args)
        self.assertEqual(code, expect, err)
        return err

    def test_a_revision_without_a_dispatched_debater_packet_is_refused(self):
        self.frozen("medium")
        self.assertIn("debater packet", self.revise("p1r", 2, "p1"))

    def test_a_revision_after_a_dispatched_round_is_accepted_and_completes_it(self):
        self.frozen("medium")
        self.dispatch_debater("p1")
        self.revise("p1r", 0, "p1")
        self.assertIn("debater packet", self.revise("p1rr", 2, "p1r"))  # the round is spent

    def test_a_completed_round_cannot_be_dispatched_again(self):
        self.frozen("medium")
        self.ingest_proposal("p1r", "ag-1", "claude", revises="p1")
        code, _, err = self.run_cli("packet", "--run", self.run_id, "--role", "debater", "--reader", "dbx",
                                    "--round", "1", "--own", "p1r", "--include", "proposals/p2.json")
        self.assertEqual(code, 2)
        self.assertIn("already completed", err)

    def test_a_second_round_is_allowed_at_max_after_the_first_completed(self):
        self.frozen("max")
        self.ingest_proposal("p1r", "ag-1", "claude", revises="p1")
        self.packet("debater", "dbx", 0, "proposals/p2.json", extra=("--round", "2", "--own", "p1r"))
        self.assertTrue(self.ingest_proposal("p1rr", "ag-1", "claude", revises="p1r")["valid"])

    def test_at_no_contest_rounds_revisions_are_refused(self):
        self.frozen("low")
        self.assertIn("no contest round", self.revise("p1r", 2, "p1"))


class TestFlaggedFacts(Fourth):  # J12
    def test_a_verifier_cannot_clear_a_flag(self):
        self.new_run("low")
        self.raw("fact", {**fact("expl-1-f1", status="unchecked"), "flagged": True}, 0)
        self.packet("verifier", "ver-1", 0, "ledger.json")
        self.raw("fact", {**fact("expl-1-f1"), "flagged": False}, 0, "--reader", "ver-1")
        self.assertTrue(self.ledger()["expl-1-f1"]["flagged"])
        self.packet("verifier", "ver-2", 0, "ledger.json")
        self.raw("fact", fact("expl-1-f1", verified_by="ver-2"), 0, "--reader", "ver-2")
        self.assertTrue(self.ledger()["expl-1-f1"]["flagged"])

    def test_flagged_must_be_a_bool_and_an_unflagged_fact_stays_so(self):
        self.new_run("low")
        self.assertIn("flagged", self.raw("fact", {**fact("expl-1-f1", status="unchecked"), "flagged": "yes"}, 2))
        self.raw("fact", fact("expl-1-f2", status="unchecked"), 0)
        self.packet("verifier", "ver-1", 0, "ledger.json")
        self.raw("fact", fact("expl-1-f2"), 0, "--reader", "ver-1")
        self.assertFalse(self.ledger()["expl-1-f2"].get("flagged", False))
