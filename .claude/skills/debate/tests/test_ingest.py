"""Ingest of proposals, facts, checks and flips."""
import json
import unittest

from support import (Base, FENCE, fact, fenced,
                     proposal)


class TestIngest(Base):
    def setUp(self):
        super().setUp()
        self.new_run("low")

    def test_valid_proposal_extracted_from_fenced_block(self):
        out = self.ingest_proposal("p1", "ag-1", "claude")
        self.assertTrue(out["valid"])
        self.assertTrue((self.run_dir / "proposals" / "p1.json").exists())
        self.assertTrue((self.run_dir / "raw" / "p1.txt").exists())

    def test_last_fenced_block_wins(self):
        text = f"{FENCE}json\n{{\"a\": 1}}\n{FENCE}\n" + fenced(proposal("Final"))
        raw = self.write("r.txt", text)
        out = self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                      "--id", "p1", "--author", "aaa", "--vendor", "claude", "--model", "modl")
        self.assertTrue(out["valid"])
        saved = json.loads((self.run_dir / "proposals" / "p1.json").read_text())
        self.assertEqual(saved["position"], "Final")

    def test_malformed_proposal_kept_raw_and_excluded(self):
        raw = self.write("r.txt", "no json here at all")
        out = self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                      "--id", "p1", "--author", "aaa", "--vendor", "claude", "--model", "modl")
        self.assertFalse(out["valid"])
        self.assertTrue((self.run_dir / "raw" / "p1.txt").exists())
        self.assertFalse((self.run_dir / "proposals" / "p1.json").exists())

    def test_schema_violations_reported(self):
        bad = proposal()
        bad["confidence"] = 5
        bad["claims"] = [{"text": "x"}]
        raw = self.write("r.txt", fenced(bad))
        out = self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                      "--id", "p1", "--author", "aaa", "--vendor", "claude", "--model", "modl")
        self.assertFalse(out["valid"])
        self.assertTrue(any("confidence" in e for e in out["errors"]))

    def test_invalid_json_in_block_is_invalid_not_crash(self):
        raw = self.write("r.txt", f"{FENCE}json\n{{not json\n{FENCE}")
        out = self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                      "--id", "p1", "--author", "aaa", "--vendor", "claude", "--model", "modl")
        self.assertFalse(out["valid"])

    def test_duplicate_id_refused(self):
        self.ingest_proposal("p1", "aaa", "claude")
        raw = self.write("r2.txt", fenced(proposal()))
        code, _, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "proposal",
                                    "--file", raw, "--id", "p1", "--author", "aaa",
                                    "--vendor", "claude", "--model", "modl")
        self.assertEqual(code, 2)

    def test_unknown_vendor_refused(self):
        raw = self.write("r.txt", fenced(proposal()))
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                                  "--id", "p1", "--author", "aaa", "--vendor", "gemini", "--model", "modl")
        self.assertEqual(code, 2)

    def test_bad_proposal_id_refused(self):
        raw = self.write("r.txt", fenced(proposal()))
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                                  "--id", "../x", "--author", "aaa", "--vendor", "claude", "--model", "modl")
        self.assertEqual(code, 2)

    def test_partial_failure_keeps_earlier_outputs_eligible(self):
        self.ingest_proposal("p1", "aaa1", "claude")
        raw = self.write("r.txt", "garbage")
        self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                "--id", "p2", "--author", "aaa2", "--vendor", "codex", "--model", "modl")
        self.ingest_proposal("p3", "aaa3", "codex")
        status = json.loads((self.run_dir / "ingest.json").read_text())
        self.assertEqual({k: v["valid"] for k, v in status.items()},
                         {"p1": True, "p2": False, "p3": True})

    def test_fact_requires_distinct_verifier(self):
        same = fact("same-f1", status="verified", found_by="same", verified_by="same")
        raw = self.write("f.txt", fenced(same))
        self.seed_unchecked([same])
        self.verifier_packet("same")
        code, _, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "fact", "--file", raw,
                                    "--reader", "same")
        self.assertEqual(code, 2)
        self.assertIn("differ", err)

    def test_fact_status_update_replaces_by_id(self):
        self.ingest_obj("fact", fact(status="unchecked"))
        self.ingest_obj("fact", fact(status="refuted"), "f2.txt")
        ledger = json.loads((self.run_dir / "ledger.json").read_text())
        self.assertEqual([(f["id"], f["status"]) for f in ledger["facts"]], [("expl-1-f1", "refuted")])

    def test_fact_list_accepted_and_bad_status_refused(self):
        self.ingest_obj("fact", [fact("expl-1-f1"), fact("expl-1-f2", status="unverifiable")])
        raw = self.write("f.txt", fenced(fact("expl-1-f3", status="maybe")))
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "fact", "--file", raw)
        self.assertEqual(code, 2)

    def test_decisive_verifier_must_not_be_the_author(self):
        self.ingest_proposal("p1", "ag-1", "claude")
        raw = self.write("d.txt", fenced({"proposal": "p1", "claim": "c", "passed": True,
                                          "verifier": "ag-1"}))
        code, _, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "decisive", "--file", raw)
        self.assertEqual(code, 2)

    def test_decisive_unknown_proposal_refused(self):
        raw = self.write("d.txt", fenced({"proposal": "zz", "claim": "c", "passed": True,
                                          "verifier": "v"}))
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "decisive", "--file", raw)
        self.assertEqual(code, 2)

    def test_flip_logged_and_validated(self):
        self.ingest_proposal("p1", "aaa1", "claude")
        self.ingest_obj("flip", {"proposal": "p1", "author": "aaa1", "kind": "new_evidence", "detail": "saw f2"})
        lines = (self.run_dir / "flips.jsonl").read_text().strip().splitlines()
        self.assertEqual(json.loads(lines[0])["kind"], "new_evidence")
        raw = self.write("fl.txt", fenced({"proposal": "p1", "kind": "peer_pressure", "detail": "d"}))
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "flip", "--file", raw)
        self.assertEqual(code, 2)

    def test_unknown_kind_and_missing_file_refused(self):
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "poem",
                                  "--file", self.root / "x")
        self.assertEqual(code, 2)
        code, _, _ = self.run_cli("ingest", "--run", self.run_id, "--kind", "fact",
                                  "--file", self.root / "missing.txt")
        self.assertEqual(code, 2)


if __name__ == "__main__":
    unittest.main()
