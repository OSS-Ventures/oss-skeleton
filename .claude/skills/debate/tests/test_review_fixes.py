"""Regression tests from the first review."""
import json
import os
import unittest
from pathlib import Path

from support import (Base, debate_core, fact, fenced,
                     proposal)


class TestReviewFixes(Base):
    """Regression tests for the full-review findings; each pairs a failing input with an allowed one."""

    def new_run(self, effort="low", confirm=True):
        run_id = super().new_run(effort, confirm)
        self.ingest_obj("fact", fact(), "seed_fact.txt")
        return run_id

    def two(self, effort="low", checks=True, cite=("expl-1-f1",)):
        """`cite=("expl-1-f2",)`: claims rest on an unverifiable fact, so only decisive checks can cover them (H2)."""
        self.new_run(effort)
        self.ingest_obj("fact", fact("expl-1-f2", status="unverifiable"), "seed_f2.txt")
        self.ingest_proposal("p1", "ag-1", "claude", position="A", fact_ids=cite)
        self.ingest_proposal("p2", "ag-2", "codex", position="B", fact_ids=cite)
        if checks:
            self.verify_decisive("p1")
            self.verify_decisive("p2")

    def decide(self):
        return self.ok("decide", "--run", self.run_id)

    def labels(self, reader):
        return json.loads((self.run_dir / "packets" / f"{reader}.labels.json").read_text())

    # F1
    def six(self):
        self.new_run("low")
        for i, vendor in enumerate(["claude"] * 3 + ["codex"] * 3, 1):
            self.ingest_proposal(f"p{i}", f"aut-{i}", vendor)
        return {"p1": "c2", "p2": "c1", "p3": "c1", "p4": "c2", "p5": "c1", "p6": "c1"}

    def test_unanimous_winner_is_the_agreed_cluster_representative(self):
        assignments = self.six()
        for pid in assignments:
            self.verify_decisive(pid)
        self.tally(assignments)
        out = self.decide()
        self.assertEqual((out["winner"], out["winner_by"], out["judging_skipped"]),
                         ("p2", "unanimous_verified", True))

    def test_unanimous_cluster_without_eligible_member_falls_back_to_judging(self):
        assignments = self.six()
        for pid in assignments:
            self.verify_decisive(pid, passed=pid in ("p1", "p4"))
        self.tally(assignments)
        out = self.decide()
        self.assertEqual((out["winner"], out["winner_by"], out["judging_skipped"]),
                         ("p1", "sole_survivor", False))

    # F2
    def test_judge_packet_order_controls_position_labels(self):
        self.two()
        self.judge_packet("jaa", ["p2", "p1"], "AB")
        self.assertEqual(self.labels("jaa")["Position A"], "p1")
        self.judge_packet("jbb", ["p1", "p2"], "BA")
        got = self.labels("jbb")
        self.assertEqual((got["Position A"], got["Position B"]), ("p2", "p1"))
        self.assertRegex(got["_judge"].pop("snapshot"), r"^[0-9a-f]{64}$")  # J11 added the evidence snapshot
        self.assertEqual(got["_judge"], {"pair": ["p1", "p2"], "order": "BA", "judge": "jbb",
                                        "vendor": "claude", "ingested": False})

    def test_judge_packet_needs_order_and_exactly_two_proposals(self):
        self.two()
        (self.run_dir / "brief.md").write_text("Decide.")
        full = ["--vendor", "claude", "--brief", "--include", "ledger.json"]
        inc = [*full, "proposals/p1.json", "proposals/p2.json"]
        for extra in (["--order", "XY"], []):
            code, _, _ = self.run_cli("packet", "--run", self.run_id, "--role", "judge",
                                      "--reader", "jxx", *extra, *inc)
            self.assertEqual(code, 2, extra)
        code, _, _ = self.run_cli("packet", "--run", self.run_id, "--role", "judge", "--reader", "jxx",
                                  "--order", "AB", *full, "proposals/p1.json")
        self.assertEqual(code, 2)
        code, _, _ = self.run_cli("packet", "--run", self.run_id, "--role", "writer", "--reader", "wx",
                                  "--order", "AB", *inc)
        self.assertEqual(code, 2)

    def ingest_judgement(self, obj, reader, expect=0):
        raw = self.write("jj.txt", fenced(obj))
        argv = ["ingest", "--run", self.run_id, "--kind", "judgement", "--file", raw]
        if reader:
            argv += ["--reader", reader]
        code, _, err = self.run_cli(*argv)
        self.assertEqual(code, expect, err)
        return err

    def test_judgement_order_and_pair_come_from_the_packet(self):
        self.two()
        self.judge_packet("jdg1", ["p1", "p2"], "AB")
        base = {"judge": "jdg1", "vendor": "claude", "winner": "p1", "rationale": "r"}
        self.ingest_judgement({**base, "order": "BA"}, "jdg1", expect=2)
        self.ingest_judgement({**base, "pair": ["p1", "p3"]}, "jdg1", expect=2)
        self.ingest_judgement(base, None, expect=2)
        self.ingest_judgement({**base, "pair": ["p2", "p1"], "order": "AB"}, "jdg1")
        saved = json.loads(next((self.run_dir / "judgements").glob("*.json")).read_text())
        self.assertEqual((saved["pair"], saved["order"]), (["p1", "p2"], "AB"))

    def test_judgement_reader_must_have_a_judge_packet(self):
        self.two()
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr")
        base = {"judge": "jdg1", "vendor": "claude", "winner": "p1", "rationale": "r"}
        self.ingest_judgement(base, "wr", expect=2)
        self.ingest_judgement(base, "nosuch", expect=2)

    # F3
    def test_short_identity_names_refused(self):
        self.two(checks=False)
        for flag, other in (("--author", ["--model", "modl"]), ("--model", ["--author", "aut"])):
            raw = self.write("s.txt", fenced(proposal()))
            code, _, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                                        "--id", "p9", "--vendor", "claude", flag, "ab", *other)
            self.assertEqual(code, 2, flag)
        self.assertEqual(self.ingest_proposal("p9", "abc", "claude")["valid"], True)

    def test_scrub_replaces_whole_names_only_and_covers_other_identities(self):
        self.new_run("low")
        self.ingest_obj("fact", fact("scout-zed-f2", found_by="scout-zed", verified_by="check-yan"), "ff.txt")
        self.ingest_proposal("p1", "ann", "claude",
                             position="Ann says annual planning is fine; Bobby agrees; scout-zed and check-yan too")
        self.ingest_proposal("p2", "bob", "codex", position="Use B")
        self.judge_packet("jrr", ["p1", "p2"], "AB")
        text = (self.run_dir / "packets" / "jrr.md").read_text()
        self.assertIn("[redacted] says annual planning is fine; Bobby agrees; [redacted] and [redacted] too", text)

    # F4
    def test_judge_independence_refusals(self):
        self.two()
        self.judge(["p1", "p2"], "AB", "p1", "jdg1")
        base = {"vendor": "claude", "winner": "p1", "rationale": "r"}
        self.judge_packet("jdg1", ["p1", "p2"], "BA")                       # same judge in both orders
        self.ingest_judgement({**base, "judge": "jdg1"}, "jdg1", expect=2)
        self.judge_packet("ag-1", ["p1", "p2"], "BA")                       # a proposal author
        self.ingest_judgement({**base, "judge": "ag-1"}, "ag-1", expect=2)
        code, _, _ = self.run_cli("packet", "--run", self.run_id, "--role", "judge", "--reader", "jdg9",
                                  "--order", "BA", "--vendor", "gemini", "--brief", "--include",
                                  "ledger.json", "proposals/p1.json", "proposals/p2.json")
        self.assertEqual(code, 2)                                           # an unknown vendor
        self.judge_packet("jdg9", ["p1", "p2"], "BA")
        self.ingest_judgement({**base, "judge": "jdg9"}, "jdg9")

    def test_high_judges_per_order_must_cover_both_vendors(self):
        self.two("high")
        self.tally({"p1": "c1", "p2": "c2"})
        for order in ("AB", "BA"):
            self.judge(["p1", "p2"], order, "p1", f"{order}-x1", vendor="claude")
            self.judge(["p1", "p2"], order, "p1", f"{order}-x2", vendor="claude")
        self.assertEqual(self.decide()["outcome"], "needs_judgements")
        for order in ("AB", "BA"):
            self.judge(["p1", "p2"], order, "p1", f"{order}-y2", vendor="codex")
        self.assertEqual(self.decide()["outcome"], "winner")

    # F5
    def test_max_needs_two_distinct_verifiers_per_decisive_claim(self):
        self.two("max", checks=False, cite=("expl-1-f2",))
        self.verify_decisive("p1")
        self.verify_decisive("p2")
        self.tally({"p1": "c1", "p2": "c2"})
        out = self.decide()
        self.assertEqual((out["outcome"], out["unverified"]), ("needs_verification", ["p1", "p2"]))
        self.verify_decisive("p1", verifier="ver-8")
        self.verify_decisive("p2", verifier="ver-9")  # same verifier again does not count twice
        self.assertEqual(self.decide()["unverified"], ["p2"])
        self.verify_decisive("p2", verifier="ver-8")
        self.assertEqual(self.decide()["outcome"], "needs_judgements")

    # F6
    def test_failed_checks_are_verification_that_ran(self):
        self.two(checks=False)
        self.verify_decisive("p1", passed=False)
        self.verify_decisive("p2", passed=False)
        self.tally({"p1": "c1", "p2": "c2"})
        self.decide()
        out = self.ok("finish", "--run", self.run_id)
        self.assertNotIn("verification_missing", out["reasons"])
        self.assertEqual(out["state"], "complete")

    # F7
    def test_revision_replaces_the_original_vote(self):
        self.two("medium")
        self.tally({"p1": "c1", "p2": "c2"})
        self.ingest_proposal("p3", "ag-1", "claude", revises="p1")
        self.verify_decisive("p3")
        both = {"clusters": [{"id": "c1", "representative": "p2", "summary": "s"}],
                "assignments": [{"proposal": p, "cluster": "c1", "rationale": "r"} for p in ("p1", "p2", "p3")]}
        code, _, _ = self.run_cli("tally", "--run", self.run_id, "--clusters", self.write("b.json", both))
        self.assertEqual(code, 2)
        out = self.tally({"p3": "c1", "p2": "c1"}, name="fin.json")
        self.assertEqual(out["n_valid"], 2)
        self.assertEqual(json.loads((self.run_dir / "tally.json").read_text())["n_valid"], 2)

    def test_revision_flag_rules(self):
        self.two("medium")
        raw = self.write("rv.txt", fenced(proposal()))
        args = ("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--author", "ag-1",
                "--vendor", "claude", "--model", "modl")
        self.assertEqual(self.run_cli(*args, "--id", "p3", "--revises", "p1")[0], 2)  # before the tally
        self.tally({"p1": "c1", "p2": "c2"})
        self.assertEqual(self.run_cli(*args, "--id", "p3")[0], 2)                       # revises missing
        self.assertEqual(self.run_cli(*args, "--id", "p3", "--revises", "zz")[0], 2)
        other = list(args)
        other[other.index("ag-1")] = "ag-2"
        self.assertEqual(self.run_cli(*other, "--id", "p3", "--revises", "p1")[0], 2)  # not the same participant
        self.assertEqual(self.run_cli(*args, "--id", "p3", "--revises", "p1")[0], 2)  # no debater round dispatched
        self.dispatch_debater("p1")
        self.assertEqual(self.run_cli(*args, "--id", "p3", "--revises", "p1")[0], 0)

    def test_short_roster_counts_participants_not_revisions(self):
        self.new_run("medium")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c1"})
        self.ingest_proposal("p3", "ag-1", "claude", revises="p1")
        self.verify_decisive("p3")
        self.tally({"p3": "c1", "p2": "c1"}, name="fin.json")
        self.decide()
        self.assertIn("short_roster", self.ok("finish", "--run", self.run_id)["reasons"])

    def test_decide_after_revision_requires_a_new_tally(self):
        self.two("medium")
        self.tally({"p1": "c1", "p2": "c2"})
        self.ingest_proposal("p3", "ag-1", "claude", revises="p1")
        code, _, err = self.run_cli("decide", "--run", self.run_id)
        self.assertEqual(code, 2)
        self.assertIn("tally", err)

    # F8
    def test_init_seeds_an_empty_ledger_for_low_effort_proposers(self):
        Base.new_run(self, "low")
        self.assertEqual(json.loads((self.run_dir / "ledger.json").read_text()), {"facts": []})
        self.ok("packet", "--run", self.run_id, "--role", "proposer", "--reader", "pr1",
                "--include", "ledger.json")

    def test_failed_packet_does_not_consume_a_call(self):
        self.new_run("low")
        calls = self.run_dir / "calls.json"

        def spent():  # the seed fact's verifier packet already cost a call: measure the delta
            return json.loads(calls.read_text())["calls"] if calls.exists() else 0
        before = spent()
        code, _, _ = self.run_cli("packet", "--run", self.run_id, "--role", "writer", "--reader", "w1",
                                  "--include", "proposals/zz.json")
        self.assertEqual(code, 2)
        self.assertEqual(spent(), before)
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "w1")
        self.assertEqual(spent(), before + 1)

    # F9
    def test_unchecked_alternative_needs_verification_instead_of_losing(self):
        self.two(checks=False, cite=("expl-1-f2",))
        self.verify_decisive("p1")
        self.tally({"p1": "c1", "p2": "c2"})
        out = self.decide()
        self.assertEqual((out["outcome"], out["unverified"]), ("needs_verification", ["p2"]))
        self.assertNotIn("p2", out["disqualified"])
        self.verify_decisive("p2")
        self.assertEqual(self.decide()["outcome"], "needs_judgements")

    # F10
    def test_verifier_ledger_shows_unchecked_facts_and_found_by(self):
        self.new_run("low")
        self.ingest_obj("fact", [fact("expl-1-f2", status="unchecked"), fact("expl-1-f3", status="refuted")], "vv.txt")
        self.ok("packet", "--run", self.run_id, "--role", "verifier", "--reader", "vr1", "--include", "ledger.json")
        text = (self.run_dir / "packets" / "vr1.md").read_text()
        self.assertIn('"id": "expl-1-f2"', text)
        self.assertIn('"found_by": "expl-1"', text)
        self.ok("packet", "--run", self.run_id, "--role", "proposer", "--reader", "pr1", "--include", "ledger.json")
        text = (self.run_dir / "packets" / "pr1.md").read_text()
        self.assertNotIn('"id": "expl-1-f2"', text)
        self.assertNotIn("found_by", text)

    # F11 is covered by TestDecide.test_post_contest_tally_drives_decision

    # F12
    def test_representative_winning_all_its_pairs_wins_despite_other_tie(self):
        self.new_run("low")
        for pid, vendor in (("p1", "claude"), ("p2", "codex"), ("p3", "claude")):
            self.ingest_proposal(pid, f"aut-{pid}", vendor)
            self.verify_decisive(pid)
        self.tally({"p1": "c1", "p2": "c2", "p3": "c3"})
        for pair in (["p1", "p2"], ["p1", "p3"]):
            for order in ("AB", "BA"):
                self.judge(pair, order, "p1", f"jd-{order}-{pair[1]}")
        self.judge(["p2", "p3"], "AB", "tie", "jd-tie-a")
        self.judge(["p2", "p3"], "BA", "p2", "jd-tie-b")
        out = self.decide()
        self.assertEqual((out["outcome"], out["winner"], out["winner_by"]), ("winner", "p1", "judged"))

    def test_unresolved_lists_all_representatives(self):
        self.new_run("low")
        for pid, vendor in (("p1", "claude"), ("p2", "codex"), ("p3", "claude")):
            self.ingest_proposal(pid, f"aut-{pid}", vendor)
            self.verify_decisive(pid)
        self.tally({"p1": "c1", "p2": "c2", "p3": "c3"})
        for pair in (["p1", "p2"], ["p1", "p3"], ["p2", "p3"]):
            self.judge(pair, "AB", "tie", f"jd-a-{pair[0]}{pair[1]}")
            self.judge(pair, "BA", "tie", f"jd-b-{pair[0]}{pair[1]}")
        out = self.decide()
        self.assertEqual((out["outcome"], out["reason"]), ("unresolved", "tie"))
        self.assertEqual(sorted(out["competing"]), ["p1", "p2", "p3"])

    # F13
    def test_fact_id_collision_refused_but_verification_update_allowed(self):
        self.new_run("low")
        self.ingest_obj("fact", fact("expl-1-f5", status="unchecked"), "a.txt")
        for changed in ({"text": "something else"}, {"found_by": "other-one"},
                        {"provenance": {"kind": "command", "ref": "ls"}}):
            raw = self.write("c.txt", fenced({**fact("expl-1-f5", status="unchecked"), **changed}))
            code, _, err = self.run_cli("ingest", "--run", self.run_id, "--kind", "fact", "--file", raw)
            self.assertEqual(code, 2, changed)
        self.ingest_obj("fact", {**fact("expl-1-f5"), "note": "checked"}, "d.txt")
        ledger = json.loads((self.run_dir / "ledger.json").read_text())
        self.assertEqual([f["status"] for f in ledger["facts"] if f["id"] == "expl-1-f5"], ["verified"])

    # F14
    def test_proposal_id_dropped_from_packets_but_fact_ids_kept(self):
        self.two()
        self.judge_packet("jrr", ["p1", "p2"], "AB")
        self.assertNotIn('"id": "p1"', (self.run_dir / "packets" / "jrr.md").read_text())
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "pr1",
                "--include", "ledger.json", "proposals/p1.json")
        text = (self.run_dir / "packets" / "pr1.md").read_text()
        self.assertIn('"id": "expl-1-f1"', text)
        self.assertIn('"expl-1-f1"', text)
        self.assertNotIn('"id": "p1"', text)

    # F15
    def test_judgement_fields_must_be_non_empty_strings(self):
        self.two()
        self.judge_packet("jdg1", ["p1", "p2"], "AB")
        base = {"judge": "jdg1", "vendor": "claude", "winner": "p1", "rationale": "r"}
        for key in ("judge", "vendor", "rationale"):
            for bad in (None, [], {}, "  "):
                self.ingest_judgement({**base, key: bad}, "jdg1", expect=2)
        self.ingest_judgement(base, "jdg1")

    def test_malformed_files_exit_two_instead_of_raising(self):
        self.two()
        for data in ({"clusters": [1], "assignments": []}, {"clusters": [], "assignments": [5]},
                     {"clusters": {"id": "c1"}, "assignments": []}, [1, 2]):
            code, _, err = self.run_cli("tally", "--run", self.run_id, "--clusters", self.write("m.json", data))
            self.assertEqual(code, 2, data)
        self.tally({"p1": "c1", "p2": "c2"})

    # F16
    def test_duplicate_assignments_and_cluster_ids_refused(self):
        self.two()
        def a(p, c):
            return {"proposal": p, "cluster": c, "rationale": "r"}

        dup_assign = {"clusters": [{"id": "c1", "representative": "p1"}, {"id": "c2", "representative": "p2"}],
                      "assignments": [a("p1", "c1"), a("p1", "c2"), a("p2", "c2")]}
        dup_cluster = {"clusters": [{"id": "c1", "representative": "p1"}, {"id": "c1", "representative": "p2"}],
                       "assignments": [a("p1", "c1"), a("p2", "c1")]}
        for data in (dup_assign, dup_cluster):
            code, _, _ = self.run_cli("tally", "--run", self.run_id, "--clusters", self.write("d.json", data))
            self.assertEqual(code, 2)
        self.tally({"p1": "c1", "p2": "c1"})

    # F17
    def test_max_without_confirm_previews_and_writes_nothing(self):
        run_id = self.ok("init", "--effort", "max", "--", "q")["run_id"]
        code, data, err = self.run_cli("plan", "--run", run_id)
        self.assertEqual(code, 2)
        self.assertTrue(data["confirmation_required"])
        self.assertEqual(len(data["proposers"]), 6)
        self.assertIn("max_calls", data)
        self.assertIn("advisory_tokens", data)
        self.assertFalse((runs := Path(os.environ[debate_core.RUNS_ENV]) / run_id / "plan.json").exists(), runs)
        code, data, _ = self.run_cli("plan", "--run", run_id, "--confirm")
        self.assertEqual(code, 0)
        self.assertTrue((Path(os.environ[debate_core.RUNS_ENV]) / run_id / "plan.json").exists())

    # F18
    def test_round_bounds_per_role(self):
        self.two("high")
        inc = ("--include", "proposals/p2.json")
        def packet(role, rnd, reader="rd"):
            own = ["--own", "p1"] if role == "debater" else []  # H8: a debater packet carries its own position
            argv = ["packet", "--run", self.run_id, "--role", role, "--reader", reader, *own, *inc]
            return self.run_cli(*argv, *(["--round", str(rnd)] if rnd is not None else []))[0]
        self.assertEqual(packet("debater", 0), 2)
        self.assertEqual(packet("debater", None), 2)
        self.assertEqual(packet("debater", 2), 2)
        self.assertEqual(packet("writer", 1), 2)
        self.assertEqual(packet("debater", 1), 0)
        self.assertEqual(packet("writer", None), 0)

    # F19
    def test_claim_citing_unchecked_or_missing_fact_disqualifies(self):
        self.new_run("low")
        self.ingest_obj("fact", [fact("expl-1-f7", status="unverifiable"), fact("expl-1-f8", status="unchecked")], "u.txt")
        self.ingest_proposal("p1", "ag-1", "claude", fact_ids=("expl-1-f8",))
        self.ingest_proposal("p2", "ag-2", "codex", fact_ids=("expl-1-f9",))
        self.ingest_proposal("p3", "ag-3", "codex", fact_ids=("expl-1-f7", "expl-1-f1"))
        # ingest now refuses an id the ledger lacks, so the missing fact is one a hand-edited ledger lost afterwards
        ledger = json.loads((self.run_dir / "ledger.json").read_text())
        ledger["facts"] = [f for f in ledger["facts"] if f["id"] != "expl-1-f9"]
        (self.run_dir / "ledger.json").write_text(json.dumps(ledger))
        for pid in ("p1", "p2", "p3"):
            self.verify_decisive(pid)
        self.tally({"p1": "c1", "p2": "c2", "p3": "c3"})
        out = self.decide()
        self.assertIn("cites_unchecked_fact:expl-1-f8", out["disqualified"]["p1"])
        self.assertIn("cites_unchecked_fact:expl-1-f9", out["disqualified"]["p2"])
        self.assertNotIn("p3", out["disqualified"])
        self.assertEqual((out["outcome"], out["winner"]), ("winner", "p3"))


if __name__ == "__main__":
    unittest.main()
