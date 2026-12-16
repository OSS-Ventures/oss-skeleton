"""Regression tests from the second review (G1-G12); each pairs a failing input with an allowed one."""
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

from support import Base, debate_store, fact, fenced, proposal

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # coverage_floor.py sits beside SKILL.md
import coverage_floor  # noqa: E402
import debate_ingest  # noqa: E402


class SecondReview(Base):
    def seed(self, effort="low"):
        self.new_run(effort)
        self.ingest_obj("fact", fact(), "seed_fact.txt")
        (self.run_dir / "brief.md").write_text("Decide.")

    def two(self, effort="low", checks=True, cite=("expl-1-f1",)):
        """`cite=("expl-1-f2",)`: claims rest on an unverifiable fact, so only decisive checks can cover them (H2)."""
        self.seed(effort)
        self.ingest_obj("fact", fact("expl-1-f2", status="unverifiable"), "seed_f2.txt")
        self.ingest_proposal("p1", "ag-1", "claude", position="A", fact_ids=cite)
        self.ingest_proposal("p2", "ag-2", "codex", position="B", fact_ids=cite)
        if checks:
            self.verify_decisive("p1")
            self.verify_decisive("p2")

    def jpacket(self, reader, pair, order, vendor="claude", expect=0, extra=None):
        argv = ["packet", "--run", self.run_id, "--role", "judge", "--reader", reader, "--order", order,
                "--vendor", vendor, "--brief", "--include", "ledger.json",
                *[f"proposals/{p}.json" for p in pair]] if extra is None else extra
        code, data, err = self.run_cli(*argv)
        self.assertEqual(code, expect, err)
        return data

    def ingest_j(self, reader, obj, expect=0):
        raw = self.write("jj.txt", fenced(obj))
        code, data, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "judgement", "--file", raw,
                                       "--reader", reader)
        self.assertEqual(code, expect, err)
        return data

    def ingest_raw(self, kind, obj, expect, *extra):
        reader = self.bind_reader(kind, obj) if "--reader" not in extra else None
        if reader:  # verdicts and decisive checks are bound to a verifier packet's reader (H3) and its dispatch
            extra = (*extra, "--reader", reader)
        if kind == "decisive" and "--reader" in extra and not isinstance(obj, str):  # a check names its handle (K3)
            obj = self.with_handles(extra[extra.index("--reader") + 1], obj)
        raw = self.write("raw.txt", fenced(obj) if not isinstance(obj, str) else obj)
        code, data, err = self.run_cli("ingest", "--run", self.run_id, "--kind", kind, "--file", raw, *extra)
        self.assertEqual(code, expect, err)
        return data

    def decide(self):
        return self.ok("decide", "--run", self.run_id)


class TestStructuralIds(SecondReview):  # G1
    def test_finder_names_scrubbed_from_text_but_fact_ids_survive_distinct_and_citable(self):
        self.new_run("low")
        self.ingest_obj("fact", [{**fact("ex1-f1", found_by="ex1"), "text": "ex1 saw A is fast"},
                                 {**fact("ex2-f1", found_by="ex2"), "text": "ex2 saw B is slow"}], "ff.txt")
        self.ingest_proposal("p1", "ag-1", "claude", fact_ids=("ex1-f1", "ex2-f1"))
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "pr1",
                "--include", "ledger.json", "proposals/p1.json")
        text = (self.run_dir / "packets" / "pr1.md").read_text()
        for fid in ("ex1-f1", "ex2-f1"):
            self.assertEqual(text.count(f'"id": "{fid}"'), 1, fid)
            self.assertEqual(text.count(f'"{fid}"'), 2, fid)  # the ledger id and the claim citation
        self.assertIn("[redacted] saw A is fast", text)
        self.assertNotIn("ex1 saw", text)

    def test_ordinary_free_text_is_still_scrubbed_in_proposals(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ann", "claude", position="Ann says use A")
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr1", "--include",
                "proposals/p1.json")
        self.assertIn("[redacted] says use A", (self.run_dir / "packets" / "wr1.md").read_text())


class TestSoleSurvivor(SecondReview):  # G2
    def test_collapsed_final_tally_judges_the_frozen_representatives(self):
        self.two(checks=False)
        self.verify_decisive("p1")
        self.verify_decisive("p2")
        self.tally({"p1": "c1", "p2": "c2"})
        self.tally({"p1": "c1", "p2": "c1"}, name="after.json")
        out = self.decide()
        self.assertEqual(out["outcome"], "needs_judgements")
        self.assertNotEqual(out.get("winner_by"), "sole_survivor")

    def test_collapsed_final_tally_judged_winner_still_needs_its_verification(self):
        self.two(checks=False, cite=("expl-1-f2",))
        self.tally({"p1": "c1", "p2": "c2"})
        self.tally({"p1": "c1", "p2": "c1"}, name="after.json")
        self.jpacket("jdg1", ["p1", "p2"], "AB")
        self.ingest_j("jdg1", {"winner": "p1", "rationale": "r"})
        self.jpacket("jdg2", ["p1", "p2"], "BA", vendor="codex")
        self.ingest_j("jdg2", {"winner": "p1", "rationale": "r"})
        self.assertEqual(self.decide()["outcome"], "needs_verification")

    def test_sole_survivor_allowed_when_every_other_cluster_was_disqualified(self):
        self.two(checks=False)
        self.verify_decisive("p1")
        self.verify_decisive("p2", passed=False)
        self.tally({"p1": "c1", "p2": "c2"})
        out = self.decide()
        self.assertEqual((out["outcome"], out["winner"], out["winner_by"]), ("winner", "p1", "sole_survivor"))


class TestJudgeIdentity(SecondReview):  # G3, G4, G6
    def test_judge_and_vendor_come_from_the_packet(self):
        self.two()
        self.tally({"p1": "c1", "p2": "c2"})
        self.jpacket("jdg1", ["p1", "p2"], "AB", vendor="codex")
        self.ingest_j("jdg1", {"winner": "p1", "rationale": "r"})
        saved = json.loads(next((self.run_dir / "judgements").glob("*.json")).read_text())
        self.assertEqual((saved["judge"], saved["vendor"]), ("jdg1", "codex"))

    def test_reply_contradicting_the_packet_identity_is_refused(self):
        self.two()
        self.jpacket("jdg1", ["p1", "p2"], "AB", vendor="claude")
        base = {"winner": "p1", "rationale": "r"}
        self.ingest_j("jdg1", {**base, "judge": "someone"}, expect=2)
        self.ingest_j("jdg1", {**base, "vendor": "codex"}, expect=2)
        self.ingest_j("jdg1", {**base, "judge": "jdg1", "vendor": "claude"})

    def test_a_packet_is_ingested_once(self):
        self.two()
        self.jpacket("jdg1", ["p1", "p2"], "AB")
        self.ingest_j("jdg1", {"winner": "p1", "rationale": "r"})
        self.ingest_j("jdg1", {"winner": "p2", "rationale": "r"}, expect=2)

    def test_judge_packet_needs_a_valid_vendor_and_identity(self):
        self.two()
        self.jpacket("jdg1", ["p1", "p2"], "AB", vendor="gemini", expect=2)
        self.jpacket("jd", ["p1", "p2"], "AB", expect=2)
        self.jpacket("jdg1", ["p1", "p2"], "AB", extra=["packet", "--run", self.run_id, "--role", "judge",
                     "--reader", "jdg1", "--order", "AB", "--brief", "--include", "ledger.json",
                     "proposals/p1.json", "proposals/p2.json"], expect=2)

    def test_second_judge_packet_before_ingest_is_refused_then_allowed_after(self):
        self.two()
        self.jpacket("jdg1", ["p1", "p2"], "AB")
        self.jpacket("jdg1", ["p1", "p2"], "BA", expect=2)
        before = json.loads((self.run_dir / "calls.json").read_text())["calls"]
        self.jpacket("jdg1", ["p1", "p2"], "BA", expect=2)
        self.assertEqual(json.loads((self.run_dir / "calls.json").read_text())["calls"], before)
        self.ingest_j("jdg1", {"winner": "p1", "rationale": "r"})
        self.jpacket("jdg1", ["p1", "p2"], "BA")

    def test_misattribution_scenario_is_refused(self):
        self.two()
        self.ingest_proposal("p3", "ag-3", "claude", position="C")
        self.jpacket("jdg1", ["p1", "p2"], "AB")
        self.jpacket("jdg1", ["p1", "p3"], "AB", expect=2)
        self.ingest_j("jdg1", {"winner": "p1", "rationale": "r"})
        saved = json.loads(next((self.run_dir / "judgements").glob("*.json")).read_text())
        self.assertEqual(saved["pair"], ["p1", "p2"])

    def test_judge_packet_includes_brief_and_ledger_or_is_refused(self):
        self.two()
        inc = ["--include", "proposals/p1.json", "proposals/p2.json"]
        head = ["packet", "--run", self.run_id, "--role", "judge", "--reader", "jdg1", "--order", "AB",
                "--vendor", "claude"]
        self.jpacket("jdg1", [], "AB", extra=[*head, "--brief", *inc], expect=2)           # no ledger
        self.jpacket("jdg1", [], "AB", extra=[*head, "--include", "ledger.json", "proposals/p1.json",
                                               "proposals/p2.json"], expect=2)             # no brief
        self.jpacket("jdg1", [], "AB", extra=[*head, "--brief", "--include", "ledger.json",
                                               "proposals/p1.json", "proposals/p2.json"])
        text = (self.run_dir / "packets" / "jdg1.md").read_text()
        self.assertIn("TASK BRIEF", text)
        self.assertIn("source: ledger.json", text)


class TestDecisiveClaims(SecondReview):  # G5
    def test_claim_must_be_one_of_the_proposals_claims(self):
        self.two(checks=False)
        for claim in ("c", "", "a is fast", "A is fast "):
            self.ingest_raw("decisive", {"proposal": "p1", "claim": claim, "passed": True, "verifier": "ver-9"}, 2)
        self.ingest_raw("decisive", {"proposal": "p1", "claim": "A is fast", "passed": True,
                                     "verifier": "ver-9"}, 0)


class TestUnverifiableFacts(SecondReview):  # G7
    def test_unverifiable_needs_an_independent_verifier(self):
        self.new_run("low")
        base = fact("expl-1-f9", status="unverifiable")
        base.pop("verified_by", None)
        self.ingest_raw("fact", base, 2)
        self.ingest_raw("fact", {**base, "verified_by": "expl-1"}, 2)
        self.ingest_raw("fact", {**base, "verified_by": "ver-1"}, 0)


class TestFinishRecompute(SecondReview):  # G9, G10
    def test_finish_refuses_a_stale_decision(self):
        self.two()
        self.tally({"p1": "c1", "p2": "c2"})
        self.decide()
        self.jpacket("jdg1", ["p1", "p2"], "AB")
        self.ingest_j("jdg1", {"winner": "p1", "rationale": "r"})
        self.jpacket("jdg2", ["p1", "p2"], "BA", vendor="codex")
        self.ingest_j("jdg2", {"winner": "p1", "rationale": "r"})
        code, _, err = self.run_cli("finish", "--run", self.run_id)
        self.assertEqual(code, 2)
        self.assertIn("stale", err)
        self.assertFalse((self.run_dir / "COMPLETE").exists())
        self.decide()
        self.assertEqual(self.ok("finish", "--run", self.run_id)["state"], "complete")

    def three_medium(self, with_facts):
        """A medium run (two explorers, three proposers) with one verified decisive check per proposal."""
        self.new_run("medium")
        self.ingest_obj("fact", with_facts, "mf.txt") if with_facts else None
        for pid, author, vendor in (("p1", "ag-1", "claude"), ("p2", "ag-2", "claude"), ("p3", "ag-3", "codex")):
            self.ingest_proposal(pid, author, vendor, fact_ids=("expl-1-f1",) if with_facts else ())
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1", "p3": "c1"})
        self.decide()

    def test_unverified_ledger_with_explorers_planned_is_flagged(self):
        self.three_medium([{**fact("expl-1-f1", status="unchecked")}])
        out = self.ok("finish", "--run", self.run_id)
        self.assertIn("ledger_verification_missing", out["reasons"])
        self.assertNotIn("exploration_missing", out["reasons"])
        self.assertEqual(out["participation"]["exploration"],
                         {"planned": 2, "facts": 1, "facts_with_verifier": 0})
        self.assertEqual(out["participation"]["proposals"], {"planned": 3, "valid": 3})

    def test_empty_ledger_with_explorers_planned_is_exploration_missing(self):
        self.three_medium(None)
        out = self.ok("finish", "--run", self.run_id)
        self.assertIn("exploration_missing", out["reasons"])
        self.assertNotIn("ledger_verification_missing", out["reasons"])

    def test_verified_ledger_with_explorers_is_complete(self):
        self.three_medium([fact("expl-1-f1")])
        out = self.ok("finish", "--run", self.run_id)
        self.assertEqual((out["state"], out["reasons"]), ("complete", []))


class TestDebaterIngest(SecondReview):  # G11
    def tally_frozen(self):
        self.two("medium")
        self.tally({"p1": "c1", "p2": "c2"})

    def debater_raw(self, flip, **kw):
        return {"proposal": proposal(**kw), "flip": flip}

    def ingest_debater(self, obj, pid="p3", revises="p1", expect=0, author="ag-1", vendor="claude"):
        if not expect:
            self.dispatch_debater(revises)  # a revision answers a dispatched debater round (J8)
        return self.ingest_raw("debater", obj, expect, "--id", pid, "--revises", revises, "--author", author,
                               "--model", "modl", "--vendor", vendor)

    def test_proposal_and_flip_persist_together(self):
        self.tally_frozen()
        flip = {"kind": "new_evidence", "detail": "saw B's evidence"}
        out = self.ingest_debater(self.debater_raw(flip, position="A2"))
        self.assertTrue(out["valid"])
        saved = json.loads((self.run_dir / "proposals" / "p3.json").read_text())
        self.assertEqual(saved["position"], "A2")
        logged = [json.loads(x) for x in (self.run_dir / "flips.jsonl").read_text().splitlines()]
        self.assertEqual((logged[0]["proposal"], logged[0]["author"]), ("p3", "ag-1"))

    def test_null_flip_persists_only_the_proposal(self):
        self.tally_frozen()
        self.assertTrue(self.ingest_debater(self.debater_raw(None, position="A2"))["valid"])
        self.assertEqual((self.run_dir / "flips.jsonl").read_text(), "")  # K1: the file starts empty, nothing added

    def test_bad_flip_makes_nothing_persist(self):
        self.tally_frozen()
        out = self.ingest_debater(self.debater_raw({"kind": "vibes", "detail": "x"}))
        self.assertFalse(out["valid"])
        self.assertFalse((self.run_dir / "proposals" / "p3.json").exists())
        self.assertEqual((self.run_dir / "flips.jsonl").read_text(), "")  # K1: the file starts empty, nothing added

    def test_missing_proposal_part_is_invalid_not_crash(self):
        self.tally_frozen()
        out = self.ingest_debater({"flip": None})
        self.assertFalse(out["valid"])

    def test_revision_rules_still_apply(self):
        self.tally_frozen()
        self.ingest_debater(self.debater_raw(None), author="ag-2", vendor="codex", expect=2)


class TestLocking(SecondReview):  # G12
    def test_write_json_temp_names_are_unique(self):
        self.new_run("low")
        seen = []
        real = os.replace
        with mock.patch.object(os, "replace", side_effect=lambda s, d: (seen.append(str(s)), real(s, d))[1]):
            debate_store.write_json(self.run_dir / "x.json", {"a": 1})
            debate_store.write_json(self.run_dir / "x.json", {"a": 2})
        self.assertEqual(len(set(seen)), 2)
        self.assertNotIn(str(self.run_dir / "x.json.tmp"), seen)
        self.assertEqual(json.loads((self.run_dir / "x.json").read_text()), {"a": 2})

    def test_sequential_bump_calls_count_correctly_under_the_lock(self):
        self.new_run("low")
        plan = debate_store.load_plan(self.run_dir)
        entered = []
        real = debate_store.run_lock

        def counting(run_dir):
            entered.append(run_dir)
            return real(run_dir)
        with mock.patch.object(debate_store, "run_lock", counting):
            debate_store.bump_calls(self.run_dir, plan)
            debate_store.bump_calls(self.run_dir, plan)
        self.assertEqual(len(entered), 2)
        self.assertEqual(json.loads((self.run_dir / "calls.json").read_text())["calls"], 2)

    def test_lock_is_reentrant_and_ingest_takes_it(self):
        self.new_run("low")
        with debate_store.run_lock(self.run_dir):
            with debate_store.run_lock(self.run_dir):
                pass
        entered = []
        real = debate_ingest.run_lock
        with mock.patch.object(debate_ingest, "run_lock",
                               lambda d: (entered.append(d), real(d))[1]):
            self.ingest_obj("fact", fact(status="unchecked"), "lf.txt")
        self.assertEqual(len(entered), 1)
        self.assertTrue((self.run_dir / debate_store.LOCK_NAME).exists())


class TestCoverageFloor(unittest.TestCase):  # G13
    TOTALS = {"covered_lines": 90, "num_statements": 100, "covered_branches": 50, "num_branches": 100}

    def test_branch_coverage_under_the_floor_fails_even_when_lines_pass(self):
        self.assertEqual(coverage_floor.check(self.TOTALS), ["branch coverage 50.0% is under 80%"])

    def test_both_metrics_at_the_floor_pass(self):
        self.assertEqual(coverage_floor.check({**self.TOTALS, "covered_branches": 80}), [])

    def test_missing_branch_data_is_an_error_not_a_pass(self):
        with self.assertRaises(KeyError):
            coverage_floor.check({"covered_lines": 100, "num_statements": 100})


if __name__ == "__main__":
    unittest.main()
