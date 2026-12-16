"""Shared fixtures for the debate helper's hermetic tests: tmp dirs only, no network, no model, no clock."""
import contextlib
import io
import json
import os
import re
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

BIN = Path(__file__).resolve().parents[1] / "bin"
sys.path.insert(0, str(BIN))

import debate  # noqa: E402,F401
import debate_args  # noqa: E402,F401
import debate_codex  # noqa: E402,F401
import debate_core  # noqa: E402,F401
import debate_store  # noqa: E402,F401

FENCE = "```"


def fenced(obj):
    return f"Some prose first.\n{FENCE}json\n{json.dumps(obj)}\n{FENCE}\nTrailing."


def proposal(position="Use A", fact_ids=("expl-1-f1",), confidence=0.7):
    return {
        "position": position,
        "claims": [{"text": "A is fast", "fact_ids": list(fact_ids), "reasoning": "because"}],
        "assumptions": ["x"],
        "risks": ["y"],
        "confidence": confidence,
    }


def fact(fid="expl-1-f1", status="verified", found_by="expl-1", verified_by="ver-1"):
    out = {
        "id": fid,
        "text": "A benchmark shows A is fast",
        "provenance": {"kind": "url_quote", "ref": "https://example.test", "quote": "fast"},
        "status": status,
        "found_by": found_by,
    }
    if status in ("verified", "refuted", "unverifiable"):
        out["verified_by"] = verified_by
    return out

class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.old_env = os.environ.get(debate_core.RUNS_ENV)
        os.environ[debate_core.RUNS_ENV] = str(self.root / "runs")
        self.addCleanup(self.restore_env)
        # Hermetic: no test depends on the machine having the Codex CLI or the codex module on; the
        # Codex-off contract's tests (test_codex_contract) patch this probe themselves.
        probe = mock.patch.object(debate_codex, "codex_unavailable", return_value=None)
        probe.start()
        self.addCleanup(probe.stop)

    def restore_env(self):
        if self.old_env is None:
            os.environ.pop(debate_core.RUNS_ENV, None)
        else:
            os.environ[debate_core.RUNS_ENV] = self.old_env

    seed_cited_facts = True  # most fixtures cite fact ids without ingesting them; the CLI now refuses unknown ones

    def seed_cited(self, argv):
        """Before a proposal or debater reply is ingested, put every fact id it cites into the ledger as a verified
        fact, as the documented flow would have (a fixture's citation is not the behaviour under test). A test of the
        refusal sets `seed_cited_facts = False`."""
        if not (self.seed_cited_facts and "ingest" in argv and any(k in argv for k in ("proposal", "debater"))):
            return
        run_dir = self.root / "runs" / argv[argv.index("--run") + 1] if "--run" in argv else None
        raw = Path(str(argv[argv.index("--file") + 1])) if "--file" in argv else None
        if not (run_dir and raw and raw.is_file() and (run_dir / "ledger.json").exists()):
            return
        cited = set(re.findall(r'"fact_ids": \[([^\]]*)\]', raw.read_text()))
        ids = {i for group in cited for i in re.findall(r'"([^"]+)"', group)}
        ledger = json.loads((run_dir / "ledger.json").read_text())
        have = {f["id"] for f in ledger["facts"]}
        for fid in sorted(ids - have):
            ledger["facts"].append(fact(fid))
        (run_dir / "ledger.json").write_text(json.dumps(ledger))

    def run_cli(self, *argv):
        self.seed_cited([str(a) for a in argv])
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = debate.main([str(a) for a in argv])
        text = out.getvalue()
        return code, (json.loads(text) if text.strip().startswith(("{", "[")) else text), err.getvalue()

    def ok(self, *argv):
        code, data, err = self.run_cli(*argv)
        self.assertEqual(code, 0, err)
        return data

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content if isinstance(content, str) else json.dumps(content))
        return path

    def new_run(self, effort="low", confirm=True):
        data = self.ok("init", "--effort", effort, "--", "Which database should we use?")
        self.run_id = data["run_id"]
        self.run_dir = Path(data["run_dir"])
        args = ["plan", "--run", self.run_id] + (["--confirm"] if confirm else [])
        self.ok(*args)
        return self.run_id

    def dispatch_debater(self, pid):
        """A revision answers a debater packet: dispatch the participant's current round, once per round."""
        current = debate_store.current_map(self.run_dir)[pid]
        entry = debate_store.read_json(self.run_dir / "authors.json")[current]
        state = debate_store.read_json(self.run_dir / "rounds.json", {}).get(f"{entry['author']}/{entry['vendor']}", {})
        if set(state.get("dispatched", [])) - set(state.get("completed", [])):
            return
        number = len(state.get("completed", [])) + 1
        rivals = [f"proposals/{p}.json" for p in debate_store.active_ids(self.run_dir) if p != current]
        self.ok("packet", "--run", self.run_id, "--role", "debater", "--reader", f"dbt-{current}-{number}",
                "--round", number, "--own", current, "--include", *rivals)

    def ingest_proposal(self, pid, author, vendor, model="modl", revises=None, **kw):
        if revises:
            self.dispatch_debater(revises)
        raw = self.write(f"raw_{pid}.txt", fenced(proposal(**kw)))
        extra = ["--revises", revises] if revises else []
        return self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw,
                       "--id", pid, "--author", author, "--vendor", vendor, "--model", model, *extra)

    def verifier_reader(self, kind, obj):
        """The reader a verdict is bound to: a checked fact's or a decisive check's verifier."""
        items = obj if isinstance(obj, list) else [obj]
        if kind == "decisive":
            names = {i.get("verifier") for i in items}
        elif kind == "fact":
            names = {i.get("verified_by") for i in items if i.get("status") in ("verified", "refuted", "unverifiable")}
        else:
            return None
        return names.pop() if len(names) == 1 and None not in names else None

    def verifier_meta(self, reader):
        labels = debate_store.read_json(debate_store.labels_path(self.run_dir, reader)) or {}
        return labels.get("_verifier") or {}

    def verifier_packet(self, reader, pids=(), facts=()):
        """Build (or widen) the reader's verifier packet so it carries the given proposals' claims and facts:
        the helper binds verdicts and checks to what was dispatched."""
        meta = self.verifier_meta(reader)
        active = set(debate_store.active_ids(self.run_dir))
        have_pids = set((meta.get("claim_sets") or {}).values())
        want_pids = {p for p in pids if p in active}
        have_facts = meta.get("facts") or {}
        if meta and want_pids <= have_pids and all(f in have_facts for f in facts):
            return
        every = sorted(want_pids)  # a packet still owed answers cannot be rebuilt: each one carries what is asked now
        include = ["--include", "ledger.json"] if (facts or have_facts or not every) else []
        claims = [a for p in every for a in ("--claims", p)]
        self.ok("packet", "--run", self.run_id, "--role", "verifier", "--reader", reader, *claims, *include)

    def seed_unchecked(self, items):
        """A verdict binds to a dispatched fact: a brand-new one is first found (unchecked) by its finder."""
        known = {f["id"] for f in debate_store.read_json(self.run_dir / "ledger.json", {"facts": []})["facts"]}
        fresh = [{k: v for k, v in i.items() if k not in ("status", "verified_by")} | {"status": "unchecked"}
                 for i in items if i.get("id") not in known]
        for finder in sorted({i["found_by"] for i in fresh}):
            self.ok("ingest", "--run", self.run_id, "--kind", "fact", "--reader", finder,
                    "--file", self.write("seed_u.txt", fenced([i for i in fresh if i["found_by"] == finder])))

    def bind_reader(self, kind, obj):
        """The reader a verdict or check is bound to, after dispatching what it answers: the facts (found first,
        then packed) or the proposals' claims. None for objects that are not verifier replies."""
        reader = self.verifier_reader(kind, obj) if isinstance(obj, (dict, list)) else None
        if not reader:
            return None
        items = [i for i in (obj if isinstance(obj, list) else [obj]) if isinstance(i, dict)]
        checked = [i for i in items if i.get("status") in ("verified", "refuted", "unverifiable")]
        if kind == "fact":
            self.seed_unchecked(checked)
        self.verifier_packet(reader, [i.get("proposal") for i in items] if kind == "decisive" else (),
                             [i["id"] for i in checked] if kind == "fact" else ())
        return reader

    def with_handles(self, reader, obj):
        """Decisive checks answer a claim by its packet handle: look it up for a check stated as (proposal, claim)."""
        dispatched = self.verifier_meta(reader).get("dispatched", [])

        def one(item):
            if not isinstance(item, dict) or "handle" in item:
                return item
            for sent in dispatched:
                if (item.get("proposal") in (sent["proposal"], sent["label"])
                        and item.get("claim") in (sent["claim"], sent["shown"])):
                    return {**item, "handle": sent["handle"]}
            return {**item, "handle": "Z.9"} if "proposal" in item and "claim" in item else item  # not dispatched
        return [one(i) for i in obj] if isinstance(obj, list) else one(obj)

    def finder_reader(self, obj):
        """The reader of an explorer reply: the one finder of its unchecked facts."""
        items = obj if isinstance(obj, list) else [obj]
        finders = {i.get("found_by") for i in items if isinstance(i, dict) and i.get("status") == "unchecked"}
        return finders.pop() if len(finders) == 1 and None not in finders else None

    def ingest_obj(self, kind, obj, name="x.txt", *extra):
        if kind == "fact" and isinstance(obj, list) and "--reader" not in extra:  # finder and verifier replies differ
            fresh = [i for i in obj if isinstance(i, dict) and i.get("status") == "unchecked"]
            if fresh and len(fresh) < len(obj):
                self.ingest_obj(kind, fresh, name, *extra)
                obj = [i for i in obj if i not in fresh]
        reader = self.bind_reader(kind, obj) if "--reader" not in extra else None
        if reader:
            extra = (*extra, "--reader", reader)
        if kind == "fact" and "--reader" not in extra and self.finder_reader(obj):
            extra = (*extra, "--reader", self.finder_reader(obj))
        if kind == "decisive" and "--reader" in extra:
            obj = self.with_handles(extra[extra.index("--reader") + 1], obj)
        raw = self.write(name, fenced(obj))
        return self.ok("ingest", "--run", self.run_id, "--kind", kind, "--file", raw, *extra)

    def verify_decisive(self, pid, passed=True, verifier="ver-9"):
        return self.ingest_obj("decisive", {"proposal": pid, "claim": "A is fast", "passed": passed,
                                            "verifier": verifier}, f"d_{pid}_{verifier}.txt")

    def tally(self, assignments, reps=None, name="clusters.json"):
        clusters = {}
        for pid, cid in assignments.items():
            clusters.setdefault(cid, []).append(pid)
        data = {
            "clusters": [{"id": c, "representative": (reps or {}).get(c, sorted(m)[0]), "summary": c}
                         for c, m in clusters.items()],
            "assignments": [{"proposal": p, "cluster": c, "rationale": "same recommendation"}
                            for p, c in assignments.items()],
        }
        return self.ok("tally", "--run", self.run_id, "--clusters", self.write(name, data))

    def judge_packet(self, reader, pair, order, vendor="claude"):
        (self.run_dir / "brief.md").write_text("Decide.")
        return self.ok("packet", "--run", self.run_id, "--role", "judge", "--reader", reader,
                       "--order", order, "--vendor", vendor, "--brief", "--include", "ledger.json",
                       *[f"proposals/{p}.json" for p in pair])

    def judge(self, pair, order, winner, judge, vendor=None, n=[0]):
        """The judge's identity is its packet's reader: build the packet as `judge`, then ingest its reply."""
        n[0] += 1
        vendor = vendor or ("codex" if judge.endswith("2") else "claude")
        self.judge_packet(judge, pair, order, vendor)
        return self.ingest_obj("judgement", {"judge": judge, "vendor": vendor, "winner": winner,
                                             "rationale": "r"}, f"j{n[0]}.txt", "--reader", judge)

    def two_cluster_setup(self, effort="low"):
        self.new_run(effort)
        self.ingest_proposal("p1", "ag-1", "claude", position="A")
        self.ingest_proposal("p2", "ag-2", "codex", position="B")
        self.ingest_obj("fact", fact())
        self.verify_decisive("p1")
        self.verify_decisive("p2")
        self.tally({"p1": "c1", "p2": "c2"})
