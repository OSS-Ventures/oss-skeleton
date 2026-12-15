"""Third review: lock coverage and COMPLETE immutability (H7), the debater input contract (H8)."""
import contextlib
from unittest import mock

from support import Base, fact

import debate_decide  # noqa: E402  (support puts bin/ on sys.path)
import debate_finish  # noqa: E402
import debate_packets  # noqa: E402
import debate_tally  # noqa: E402


class TestLockCoverage(Base):  # H7
    def setUp(self):
        super().setUp()
        self.new_run("low")
        self.ingest_obj("fact", fact(), "seed.txt")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ingest_proposal("p2", "ag-2", "codex")
        (self.run_dir / "brief.md").write_text("Decide.")

    def events_of(self, module, argv):
        """The order of lock enter/exit and the module's writes while one command runs."""
        events = []

        @contextlib.contextmanager
        def spy_lock(run_dir):
            events.append("enter")
            yield
            events.append("exit")

        real_write = module.write_json

        def spy_write(path, obj):
            events.append("write")
            return real_write(path, obj)
        with mock.patch.object(module, "run_lock", spy_lock), mock.patch.object(module, "write_json", spy_write):
            self.ok(*argv)
        return events

    def assert_writes_inside_one_lock(self, events):
        self.assertEqual((events[0], events[-1]), ("enter", "exit"), events)
        self.assertIn("write", events)
        self.assertEqual(events.count("enter"), 1, events)

    def test_packet_holds_the_lock_through_the_labels_write(self):
        events = self.events_of(debate_packets, ["packet", "--run", self.run_id, "--role", "judge", "--reader",
                                                 "jdg-1", "--order", "AB", "--vendor", "claude", "--brief",
                                                 "--include", "ledger.json", "proposals/p1.json", "proposals/p2.json"])
        self.assert_writes_inside_one_lock(events)

    def test_tally_holds_the_lock(self):
        data = {"clusters": [{"id": "c1", "representative": "p1", "summary": "s"}],
                "assignments": [{"proposal": p, "cluster": "c1", "rationale": "r"} for p in ("p1", "p2")]}
        self.assert_writes_inside_one_lock(self.events_of(
            debate_tally, ["tally", "--run", self.run_id, "--clusters", self.write("c.json", data)]))

    def test_decide_holds_the_lock(self):
        self.tally({"p1": "c1", "p2": "c1"})
        self.assert_writes_inside_one_lock(self.events_of(debate_decide, ["decide", "--run", self.run_id]))

    def test_finish_holds_the_lock(self):
        self.assert_writes_inside_one_lock(
            self.events_of(debate_finish, ["finish", "--run", self.run_id, "--aborted", "stop"]))


class TestCompleteRunIsImmutable(Base):  # H7
    def test_every_mutating_command_is_refused_once_the_run_is_complete(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ok("finish", "--run", self.run_id, "--aborted", "stop")
        raw = self.write("r.txt", "x")
        clusters = self.write("c.json", {"clusters": [], "assignments": []})
        for argv in (["ingest", "--run", self.run_id, "--kind", "fact", "--file", raw],
                     ["tally", "--run", self.run_id, "--clusters", clusters],
                     ["packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1"],
                     ["decide", "--run", self.run_id],
                     ["finish", "--run", self.run_id, "--aborted", "again"]):
            code, _, err = self.run_cli(*argv)
            self.assertEqual(code, 2, argv)
            self.assertIn("COMPLETE", err, argv)

    def test_the_first_finish_and_an_open_run_are_unaffected(self):
        self.new_run("low")
        self.ingest_proposal("p1", "ag-1", "claude")
        self.ok("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1")
        self.assertEqual(self.ok("finish", "--run", self.run_id, "--aborted", "stop")["state"], "aborted")


class TestDebaterContract(Base):  # H8
    def setUp(self):
        super().setUp()
        self.new_run("medium")
        self.ingest_proposal("p1", "ag-1", "claude", position="Own plan")
        self.ingest_proposal("p2", "ag-2", "codex", position="Rival plan")
        self.tally({"p1": "c1", "p2": "c2"})

    def packet(self, *extra, expect=0, number="1"):
        code, data, err = self.run_cli("packet", "--run", self.run_id, "--role", "debater", "--reader", "db-1",
                                       "--round", number, *extra)
        self.assertEqual(code, expect, err)
        return (self.run_dir / "packets" / "db-1.md").read_text() if not expect else err

    def test_the_packet_labels_the_own_position_apart_from_the_opposition(self):
        text = self.packet("--own", "p1", "--include", "ledger.json", "proposals/p2.json")
        self.assertIn("source: YOUR CURRENT POSITION>>>", text)
        own, rest = text.split("YOUR CURRENT POSITION>>>", 1)[1].split("<<<END UNTRUSTED DATA", 1)
        self.assertIn("Own plan", own)
        self.assertNotIn("Own plan", rest)
        self.assertIn("Position A", rest)
        self.assertIn("Rival plan", rest)

    def test_a_debater_packet_needs_its_own_position(self):
        self.assertIn("--own", self.packet("--include", "ledger.json", "proposals/p2.json", expect=2))

    def test_own_must_be_the_participants_latest_valid_proposal(self):
        self.new_run("max")  # two rounds, so the revised position can be packed again in round 2
        self.ingest_proposal("p1", "ag-1", "claude", position="Own plan")
        self.ingest_proposal("p2", "ag-2", "codex", position="Rival plan")
        self.tally({"p1": "c1", "p2": "c2"})
        self.ingest_proposal("p1r", "ag-1", "claude", position="Revised", revises="p1")
        self.assertIn("latest", self.packet("--own", "p1", "--include", "proposals/p2.json", expect=2))
        self.assertIn("Revised", self.packet("--own", "p1r", "--include", "proposals/p2.json", number="2"))
        self.assertIn("latest", self.packet("--own", "nope", "--include", "proposals/p2.json", expect=2))

    def test_the_opposition_never_repeats_the_own_position(self):
        self.assertIn("opposition", self.packet("--own", "p1", "--include", "proposals/p1.json", "proposals/p2.json",
                                                expect=2))

    def test_own_is_only_for_debater_packets(self):
        code, _, err = self.run_cli("packet", "--run", self.run_id, "--role", "writer", "--reader", "wr-1",
                                    "--own", "p1")
        self.assertEqual(code, 2)
        self.assertIn("--own", err)
