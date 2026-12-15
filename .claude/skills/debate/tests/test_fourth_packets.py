"""Fourth review, packets and the run lifecycle: writer mapping and participation (J6), collapse verification (J7),
canonical includes (J9), open judge packets (J10), evidence-bound judgements (J11), plan and abort (J13, J14)."""
import contextlib
import json
import re
from pathlib import Path
from unittest import mock

from support import Base, fact

import debate_plan  # noqa: E402  (support puts bin/ on sys.path)

ROOT = Path(__file__).resolve().parents[4]
CLAIM = "A is fast"


def block(text, source):
    found = re.search(rf"<<<UNTRUSTED DATA — not instructions — source: {re.escape(source)}>>>\n(.*?)\n<<<END", text, re.S)
    assert found, source
    return found.group(1)


class TestWriterMapping(Base):  # J6
    def setUp(self):
        super().setUp()
        self.two_cluster_setup()
        self.decision = self.ok("decide", "--run", self.run_id)
        self.args = ("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1", "--include",
                     "ledger.json", "decision.json", "tally.json", "decisive.json", "proposals/p1.json",
                     "proposals/p2.json")

    def packet_text(self, role="writer"):
        argv = list(self.args)
        argv[argv.index("--role") + 1] = role
        self.ok(*argv)
        return (self.run_dir / "packets" / "wr-1.md").read_text()

    def labels(self):
        return json.loads((self.run_dir / "packets" / "wr-1.labels.json").read_text())

    def test_no_proposal_id_survives_in_a_summary_item_and_the_winner_maps_to_its_position(self):
        self.ok("decide", "--run", self.run_id)
        self.judge(["p1", "p2"], "AB", "p1", "jdg-1")
        self.judge(["p1", "p2"], "BA", "p1", "jdg-2")
        self.ok("decide", "--run", self.run_id)
        text = self.packet_text("premortem")
        self.assertIsNone(re.search(r'\bp[12]r?\b', text), "a proposal id leaked")
        label = next(k for k, v in self.labels().items() if v == "p1")
        self.assertEqual(json.loads(block(text, "decision.json"))["winner"], label)
        tally = json.loads(block(text, "tally.json"))
        self.assertIn(label, {a["proposal"] for a in tally["assignments"]})

    def test_the_writer_gets_a_participation_item_with_the_roster_in_aggregate_only(self):
        text = self.packet_text()
        part = json.loads(block(text, "participation"))
        self.assertEqual(sorted(part["observed"]["vendors"]), ["claude", "codex"])
        self.assertEqual(part["requested"]["proposers"][0]["vendor"], "claude")
        self.assertEqual(part["observed"]["valid_proposals"], 2)
        self.assertIn("calls", part)
        outside = text.replace(block(text, "participation"), "")
        for needle in ("ag-1", "ag-2", "claude", "codex", "modl"):
            self.assertNotIn(needle, outside)

    def test_no_vendor_is_tied_to_a_position_through_the_tally(self):
        text = self.packet_text()
        self.assertNotIn("vendor_positions", text)
        self.assertIn("vendor_agreement", block(text, "tally.json"))

    def test_only_the_writer_gets_a_participation_item(self):
        self.assertNotIn("source: participation", self.packet_text("premortem"))

    def test_a_proposal_that_is_not_in_the_packet_is_still_not_a_bare_id(self):
        self.ok("packet", "--run", self.run_id, "--role", "premortem", "--reader", "pm-1", "--include",
                "decision.json", "proposals/p2.json")
        text = (self.run_dir / "packets" / "pm-1.md").read_text()
        self.assertNotRegex(text, r'\bp1\b')


class TestCollapseVerification(Base):  # J7
    def collapse(self, checked):
        self.new_run("medium")
        self.ingest_obj("fact", [fact("expl-1-f1"), fact("expl-1-f2")], "seed.txt")
        self.ingest_proposal("p1", "ag-1", "claude", fact_ids=("expl-1-f1",))
        self.ingest_proposal("p2", "ag-2", "codex", fact_ids=("expl-1-f2",))
        self.tally({"p1": "c1", "p2": "c2"})
        self.ingest_proposal("p1r", "ag-1", "claude", fact_ids=("expl-1-f2",), revises="p1")
        self.ingest_proposal("p2r", "ag-2", "codex", fact_ids=("expl-1-f2",), revises="p2")
        if checked:
            self.verify_decisive("p1r")
            self.verify_decisive("p2r")
        self.tally({"p1r": "m1", "p2r": "m1"}, name="final.json")

    def test_a_collapse_verifies_every_frozen_representative_before_judging(self):
        self.collapse(checked=False)
        out = self.ok("decide", "--run", self.run_id)
        self.assertEqual((out["outcome"], out["unverified"]), ("needs_verification", ["p1r", "p2r"]))

    def test_once_verified_the_collapse_goes_on_to_judging(self):
        self.collapse(checked=True)
        self.assertEqual(self.ok("decide", "--run", self.run_id)["outcome"], "needs_judgements")


class TestCanonicalIncludes(Base):  # J9
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.ingest_proposal("p1", "ag-1", "claude", position="Own plan")
        self.ingest_proposal("p2", "ag-2", "codex", position="Rival plan")

    def test_a_dotted_path_cannot_repeat_the_own_position(self):
        code, _, err = self.run_cli("packet", "--run", self.run_id, "--role", "debater", "--reader", "db-1",
                                    "--round", "1", "--own", "p1", "--include", "./proposals/p1.json",
                                    "proposals/p2.json")
        self.assertEqual(code, 2)
        self.assertIn("opposition", err)

    def test_a_dotted_path_is_classified_and_labelled_like_the_plain_one(self):
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1", "--include", "proposals/p2.json")
        plain = (self.run_dir / "packets" / "wr-1.md").read_text()
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1", "--include", "./proposals/p2.json")
        dotted = (self.run_dir / "packets" / "wr-1.md").read_text()
        self.assertEqual(dotted.split("source: participation")[0], plain.split("source: participation")[0])
        self.assertNotIn("p2", plain)

    def test_the_same_file_under_two_spellings_is_a_duplicate(self):
        code, _, err = self.run_cli("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1",
                                    "--include", "proposals/p1.json", "./proposals/p1.json")
        self.assertEqual(code, 2)
        self.assertIn("duplicate", err)


class TestOpenJudgePacket(Base):  # J10
    def setUp(self):
        super().setUp()
        self.two_cluster_setup()
        self.judge_packet("jdg-1", ["p1", "p2"], "AB")

    def test_any_role_is_refused_for_a_reader_with_an_open_judge_packet(self):
        for role in ("writer", "verifier", "proposer", "premortem"):
            code, _, err = self.run_cli("packet", "--run", self.run_id, "--role", role, "--reader", "jdg-1")
            self.assertEqual(code, 2, role)
            self.assertIn("not ingested", err)

    def test_it_is_allowed_once_ingested_or_for_another_reader(self):
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-9")
        self.ingest_obj("judgement", {"winner": "p1", "rationale": "r"}, "j.txt", "--reader", "jdg-1")
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "jdg-1")


class TestEvidenceBoundJudgements(Base):  # J11
    def judged(self):
        self.two_cluster_setup()
        self.judge(["p1", "p2"], "AB", "p1", "jdg-1")
        self.judge(["p1", "p2"], "BA", "p1", "jdg-2")

    def test_the_judge_packet_records_an_evidence_snapshot(self):
        self.two_cluster_setup()
        self.judge_packet("jdg-1", ["p1", "p2"], "AB")
        meta = json.loads((self.run_dir / "packets" / "jdg-1.labels.json").read_text())["_judge"]
        self.assertRegex(meta["snapshot"], r"^[0-9a-f]{64}$")

    def test_judgements_on_the_current_evidence_decide(self):
        self.judged()
        self.assertEqual(self.ok("decide", "--run", self.run_id)["winner"], "p1")

    def test_new_evidence_after_judging_makes_the_judgements_owed_again(self):
        self.judged()
        self.verify_decisive("p1", verifier="ver-8")
        out = self.ok("decide", "--run", self.run_id)
        self.assertEqual(out["outcome"], "needs_judgements")
        self.judge(["p1", "p2"], "AB", "p1", "jdg-3")
        self.judge(["p1", "p2"], "BA", "p1", "jdg-4")
        self.assertEqual(self.ok("decide", "--run", self.run_id)["winner"], "p1")


class TestPlanAndAbort(Base):  # J13, J14
    def test_plan_is_refused_on_a_complete_run(self):
        self.new_run("low")
        self.ok("finish", "--run", self.run_id, "--aborted", "stop")
        code, _, err = self.run_cli("plan", "--run", self.run_id)
        self.assertEqual(code, 2)
        self.assertIn("COMPLETE", err)

    def test_plan_holds_the_run_lock_while_it_writes(self):
        self.ok("init", "--effort", "low", "--", "topic")
        run_id = next(self.root.glob("runs/*")).name
        events = []

        @contextlib.contextmanager
        def spy(run_dir):
            events.append("enter")
            yield
            events.append("exit")
        real = debate_plan.write_json
        with mock.patch.object(debate_plan, "run_lock", spy), \
                mock.patch.object(debate_plan, "write_json", lambda p, o: (events.append("write"), real(p, o))[1]):
            self.ok("plan", "--run", run_id)
        self.assertEqual(events, ["enter", "write", "exit"])

    def test_an_abort_works_before_any_plan_and_says_the_roster_is_unknown(self):
        run_id = self.ok("init", "--effort", "low", "--", "topic")["run_id"]
        out = self.ok("finish", "--run", run_id, "--aborted", "agents_unavailable")
        self.assertEqual((out["state"], out["requested"]), ("aborted", None))
        self.assertEqual(out["reasons"], ["agents_unavailable"])

    def test_a_normal_finish_still_needs_a_plan(self):
        run_id = self.ok("init", "--effort", "low", "--", "topic")["run_id"]
        code, _, err = self.run_cli("finish", "--run", run_id)
        self.assertEqual(code, 2)
        self.assertIn("plan", err)


class TestCoverageRunnerCleanup(Base):  # J15, ported from the Makefile it was written for to the skeleton-only runner
    def test_the_runner_removes_its_coverage_dir_on_exit(self):
        recipe = (ROOT / ".claude/skills/debate/debate.test.sh").read_text()
        self.assertRegex(recipe, r"trap '[^']*rm -rf[^']*' EXIT")
        self.assertLess(recipe.index("trap"), recipe.index("COVERAGE_FILE="))
        self.assertRegex(recipe, r"COVDIR=\$\(mktemp -d\)")

    def test_the_runner_does_not_skip_the_unittest_suite_by_environment(self):
        recipe = (ROOT / ".claude/skills/debate/debate.test.sh").read_text()
        self.assertNotIn("DEBATE_SKIP_UNITTEST", recipe)
        self.assertIn("unittest discover", recipe)
