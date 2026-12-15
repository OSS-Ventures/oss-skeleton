"""The documented medium flow of SKILL.md with no flips, driven through the CLI from init to finish."""
import json

from fifth_support import Fifth
from support import fact, fenced, proposal

CLAIM = "A is fast"
SUMMARIES = ("decision.json", "tally.json", "decisive.json", "flips.jsonl")  # SKILL.md step 8 (no tally_final)


class TestMediumFlowWithoutFlips(Fifth):
    seed_cited_facts = False  # the documented flow cites only facts it ingested: a typo must not be seeded away

    def reply(self, name, obj, *argv):
        return self.cli(0, "ingest", "--run", self.run_id, "--file", self.write(name, fenced(obj)), *argv)

    def propose(self, pid, author, vendor, model):
        reader = f"pr-{pid}"
        self.packet("proposer", reader, 0, "--brief", "--include", "ledger.json")
        cited = proposal(fact_ids=("ex1-f1",))
        self.reply(f"{pid}.txt", cited, "--kind", "proposal", "--id", pid, "--author", author, "--model", model,
                   "--vendor", vendor)

    def test_the_documented_flow_reaches_a_complete_run(self):
        self.new_run("medium", confirm=False)
        (self.run_dir / "brief.md").write_text("The question, the criteria.")
        for explorer in ("ex1", "ex2"):  # 1. explore
            self.reply(f"{explorer}.txt", fact(f"{explorer}-f1", "unchecked", explorer), "--kind", "fact",
                       "--reader", explorer)
        self.packet("verifier", "ver-1", 0, "--include", "ledger.json")  # 2. verify evidence
        self.reply("verdicts.txt", [fact(f"{e}-f1", "verified", e, "ver-1") for e in ("ex1", "ex2")],
                   "--kind", "fact", "--reader", "ver-1")
        for pid, author, vendor, model in (("p1", "ag-1", "claude", "fable"), ("p2", "ag-2", "claude", "opus"),
                                           ("p3", "ag-3", "codex", "gpt-6.1-sol")):  # 3. propose blind
            self.propose(pid, author, vendor, model)
        self.tally({"p1": "c1", "p2": "c1", "p3": "c1"})  # 4. compare: unanimous, so no contest
        owed = self.ok("decide", "--run", self.run_id)  # 6. verify decisive claims
        self.assertEqual(owed["decisive_check_owed"], ["p1"])
        self.packet("verifier", "ver-2", 0, "--claims", "p1")
        self.reply("decisive.txt", {"handle": self.handle("ver-2", 1), "claim": CLAIM, "passed": True}, "--kind", "decisive",
                   "--reader", "ver-2")
        decision = self.ok("decide", "--run", self.run_id)  # 7. judging skipped on the unanimous vote
        self.assertEqual((decision["outcome"], decision["winner"], decision["judging_skipped"]),
                         ("winner", "p1", True))
        shown = {}  # 8. pre-mortem and report, with no flips ever ingested
        for role, reader in (("premortem", "pm-1"), ("writer", "wr-1")):
            self.packet(role, reader, 0, "--include", *SUMMARIES, "proposals/p1.json", "proposals/p3.json")
            shown[role] = {s: self.body(reader, s) for s in SUMMARIES}
            self.assertEqual(shown[role]["flips.jsonl"], [])
        labels = json.loads((self.run_dir / "packets" / "wr-1.labels.json").read_text())
        winner_label = next(k for k, v in labels.items() if v == "p1")
        self.assertEqual(shown["writer"]["decision.json"]["winner"], winner_label)
        self.assertIn(CLAIM, (self.run_dir / "packets" / "wr-1.md").read_text())
        self.assertEqual(self.ok("finish", "--run", self.run_id)["state"], "complete")
