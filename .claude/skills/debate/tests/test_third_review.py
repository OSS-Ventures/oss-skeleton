"""Third review: verifier binding (H3), packet allowlists (H4), one initial proposal (H5), provenance (H9),
fact and flip validation (H12, H13); each pairs a failing input with an allowed one."""
import json

from support import Base, fact, fenced, proposal


class Third(Base):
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
        code, data, err = self.run_cli("packet", "--run", self.run_id, "--role", role, "--reader", reader,
                                       *extra, "--include", *include)
        self.assertEqual(code, expect, err)
        return err if expect else data

    def ledger(self):
        return {f["id"]: f for f in json.loads((self.run_dir / "ledger.json").read_text())["facts"]}


class TestVerifierBinding(Third):  # H3
    def setUp(self):
        super().setUp()
        self.new_run("low")
        self.raw("fact", fact("expl-1-f1", status="unchecked"), 0)

    def verdict(self, **kw):
        return {**fact("expl-1-f1"), **kw}

    def test_a_verifier_packet_records_its_reader(self):
        self.packet("verifier", "vrf-1", 0, "ledger.json")
        labels = json.loads((self.run_dir / "packets" / "vrf-1.labels.json").read_text())
        self.assertEqual(labels["_verifier"]["reader"], "vrf-1")  # J1, J2: the meta also records what was dispatched
        self.assertEqual(list(labels["_verifier"]["facts"]), ["expl-1-f1"])

    def test_a_fact_verdict_without_a_reader_is_refused(self):
        self.assertIn("--reader", self.raw("fact", self.verdict(), 2))

    def test_a_fact_verdict_from_a_reader_without_a_verifier_packet_is_refused(self):
        self.assertIn("verifier packet", self.raw("fact", self.verdict(), 2, "--reader", "vrf-1"))

    def test_a_verdict_naming_another_verifier_than_its_reader_is_refused(self):
        self.packet("verifier", "vrf-1", 0, "ledger.json")
        self.assertIn("contradicts", self.raw("fact", self.verdict(verified_by="vrf-2"), 2, "--reader", "vrf-1"))
        self.assertEqual(self.ledger()["expl-1-f1"]["status"], "unchecked")

    def test_the_readers_name_becomes_verified_by(self):
        self.packet("verifier", "vrf-1", 0, "ledger.json")
        bound = self.verdict()
        del bound["verified_by"]
        self.raw("fact", bound, 0, "--reader", "vrf-1")
        self.assertEqual(self.ledger()["expl-1-f1"]["verified_by"], "vrf-1")

    def test_an_unchecked_fact_is_ingested_as_its_finders(self):  # K5 changes: it now needs its reader
        path = self.write("raw_f9.txt", fenced(fact("expl-1-f9", status="unchecked")))
        argv = ["ingest", "--run", self.run_id, "--kind", "fact", "--file", path]
        self.assertEqual(self.run_cli(*argv)[0], 2)
        self.assertEqual(self.run_cli(*argv, "--reader", "expl-1")[0], 0)

    def decisive(self, expect, ingested=False, **kw):
        if not ingested:
            self.ingest_proposal("p1", "ag-1", "claude")
        obj = {"proposal": "p1", "claim": "A is fast", "passed": True, **kw}
        return self.raw("decisive", obj, expect, *(["--reader", "vrf-1"] if "reader" not in kw else []))

    def test_a_decisive_check_needs_a_reader_with_a_verifier_packet(self):
        self.ingest_proposal("p1", "ag-1", "claude")
        obj = {"proposal": "p1", "claim": "A is fast", "passed": True, "verifier": "vrf-1"}
        self.assertIn("--reader", self.raw("decisive", obj, 2))
        self.assertIn("verifier packet", self.raw("decisive", obj, 2, "--reader", "vrf-1"))

    def test_a_decisive_check_naming_another_verifier_than_its_reader_is_refused(self):
        self.packet("verifier", "vrf-1", 0, "ledger.json")
        self.assertIn("contradicts", self.decisive(2, verifier="vrf-2"))

    def test_the_decisive_verifier_is_the_reader(self):
        self.ingest_proposal("p1", "ag-1", "claude")
        self.packet("verifier", "vrf-1", 0, "ledger.json", extra=("--claims", "p1"))
        self.decisive(0, ingested=True)
        self.assertEqual(json.loads((self.run_dir / "decisive.json").read_text())[0]["verifier"], "vrf-1")


class TestPacketAllowlists(Third):  # H4
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c2"})

    def test_a_proposer_packet_holds_the_ledger_and_nothing_else(self):
        self.packet("proposer", "pr-1", 2, "ledger.json", "proposals/p1.json")
        self.packet("proposer", "pr-1", 2, "raw/p1.txt")
        self.packet("proposer", "pr-1", 2, "authors.json")
        self.packet("proposer", "pr-1", 0, "ledger.json")

    def test_a_proposer_packet_may_carry_only_the_brief(self):
        (self.run_dir / "brief.md").write_text("Decide.")
        self.ok("packet", "--run", self.run_id, "--role", "proposer", "--reader", "pr-2", "--brief")

    def test_no_role_reads_the_private_run_files(self):
        for role in ("debater", "judge", "verifier", "writer", "premortem", "explorer"):
            for rel in ("raw/p1.txt", "authors.json", "identities.json", "packets/x.md", "plan.json"):
                self.assertIn("allowed", self.packet(role, "rd-1", 2, rel, "proposals/p1.json"), (role, rel))

    def test_a_symlink_cannot_smuggle_a_private_file_in(self):
        (self.run_dir / "proposals" / "link.json").symlink_to(self.run_dir / "authors.json")
        self.assertIn("allowed", self.packet("writer", "wr-1", 2, "proposals/link.json"))
        self.assertIn("allowed", self.packet("writer", "wr-1", 2, "proposals/../authors.json"))

    def test_a_verifier_sees_the_ledger_only(self):
        self.packet("verifier", "vr-1", 2, "ledger.json", "proposals/p1.json")
        self.packet("verifier", "vr-1", 0, "ledger.json")

    def test_a_debater_and_a_judge_may_read_proposals_and_the_ledger(self):
        self.packet("debater", "db-1", 0, "ledger.json", "proposals/p2.json", extra=("--round", "1", "--own", "p1"))
        (self.run_dir / "brief.md").write_text("Decide.")
        self.packet("judge", "jd-1", 0, "ledger.json", "proposals/p1.json", "proposals/p2.json",
                    extra=("--order", "AB", "--vendor", "claude", "--brief"))


class TestOneInitialProposal(Third):  # H5
    def test_a_participant_gets_one_valid_initial_proposal(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        code, _, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "proposal", "--file",
                                    self.write("r2.txt", fenced(proposal())), "--id", "p1b", "--author", "ag-1",
                                    "--vendor", "claude", "--model", "modl")
        self.assertEqual(code, 2)
        self.assertIn("already has a valid initial proposal", err)

    def test_replacing_an_invalid_reply_is_allowed(self):
        self.new_run("low")
        self.write("bad.txt", "no json here")
        self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", self.root / "bad.txt", "--id", "p1",
                "--author", "ag-1", "--vendor", "claude", "--model", "modl")
        self.assertTrue(self.ingest_proposal("p1b", "ag-1", "claude")["valid"])

    def test_the_same_name_under_another_vendor_is_another_participant(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.assertTrue(self.ingest_proposal("p2", "ag-1", "codex")["valid"])

    def test_a_revision_after_the_tally_is_still_allowed(self):
        self.new_run("medium")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.tally({"p1": "c1", "p2": "c2"})
        self.assertTrue(self.ingest_proposal("p1r", "ag-1", "claude", revises="p1")["valid"])


class TestProvenance(Third):  # H9
    def prov(self, expect, **prov):
        self.new_run("low")
        return self.raw("fact", {**fact("expl-1-f1", status="unchecked"), "provenance": prov}, expect)

    def test_ref_must_be_a_non_blank_string(self):
        for ref in ("  ", 123, None, ""):
            self.assertIn("ref", self.prov(2, kind="url_quote", ref=ref, quote="q"))

    def test_url_quote_needs_a_quote(self):
        self.assertIn("quote", self.prov(2, kind="url_quote", ref="https://example.test", quote="  "))
        self.prov(0, kind="url_quote", ref="https://example.test", quote="fast")

    def test_file_line_needs_path_line_and_a_quote(self):
        self.assertIn("path:line", self.prov(2, kind="file_line", ref="src/a.py", quote="x"))
        self.assertIn("quote", self.prov(2, kind="file_line", ref="src/a.py:10", quote=""))
        self.prov(0, kind="file_line", ref="src/a.py:10-20", quote="x = 1")

    def test_command_needs_output(self):
        self.assertIn("output", self.prov(2, kind="command", ref="ls -l"))
        self.prov(0, kind="command", ref="ls -l", output="total 0")


class TestFactAndFlipValidation(Third):  # H12, H13
    def test_unchecked_facts_cannot_carry_a_verifier(self):
        self.new_run("low")
        self.assertIn("unchecked", self.raw("fact", {**fact("expl-1-f1", status="unchecked"), "verified_by": "ver-1"}, 2))

    def test_facts_with_verifier_counts_checked_facts_only(self):
        self.new_run("medium")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.raw("fact", fact("expl-1-f1", status="unchecked"), 0)
        ledger = json.loads((self.run_dir / "ledger.json").read_text())
        ledger["facts"][0]["verified_by"] = "ver-1"  # a hand-edited ledger must not read as verified
        (self.run_dir / "ledger.json").write_text(json.dumps(ledger))
        out = self.ok("finish", "--run", self.run_id, "--aborted", "x")
        self.assertEqual(out["participation"]["exploration"]["facts_with_verifier"], 0)

    def test_a_flip_needs_its_author(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        flip = {"proposal": "p1", "kind": "new_evidence", "detail": "d"}
        self.assertIn("author", self.raw("flip", flip, 2))
        self.raw("flip", {**flip, "author": "ag-1"}, 0)
