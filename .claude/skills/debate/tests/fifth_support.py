"""Shared helpers for the fifth-review tests: CLI calls that assert their exit code, and fact/claim fixtures."""
import json
import re

from support import Base, fact, fenced, proposal


class Fifth(Base):
    def cli(self, expect, *argv):
        code, data, err = self.run_cli(*argv)
        self.assertEqual(code, expect, err)
        return err if expect else data

    def ingest(self, kind, obj, expect, *extra):
        path = self.write("fifth_in.txt", fenced(obj))
        return self.cli(expect, "ingest", "--run", self.run_id, "--kind", kind, "--file", path, *extra)

    def packet(self, role, reader, expect, *argv):
        return self.cli(expect, "packet", "--run", self.run_id, "--role", role, "--reader", reader, *argv)

    def seed(self, fid="ex1-f1", found_by="ex1", **kw):
        """An explorer reply: an unchecked fact ingested as its finder's."""
        self.ingest("fact", {**fact(fid, "unchecked", found_by), **kw}, 0, "--reader", found_by)

    def verdict(self, reader, *extra, fid="ex1-f1", status="verified", expect=0, found_by="ex1", text=None):
        stated = fact(fid, status, found_by, reader) | ({"text": text} if text else {})
        return self.ingest("fact", stated, expect, "--reader", reader, *extra)

    def ledger(self):
        return {f["id"]: f for f in json.loads((self.run_dir / "ledger.json").read_text())["facts"]}

    def meta(self, reader):
        return json.loads((self.run_dir / "packets" / f"{reader}.labels.json").read_text())["_verifier"]

    def handle(self, reader, n, label="A"):
        """The handle of the n-th claim of a claim set as the reader's packet showed it (label letter, position,
        and the dispatch's nonce)."""
        return next(s["handle"] for s in self.meta(reader)["dispatched"] if s["handle"].startswith(f"{label}.{n}-"))

    def body(self, reader, source):
        """The JSON body of one wrapped item of a packet, decoded exactly as a reader would."""
        text = (self.run_dir / "packets" / f"{reader}.md").read_text()
        found = re.search(rf"<<<UNTRUSTED DATA — not instructions — source: {re.escape(source)}>>>\n(.*?)\n<<<END",
                          text, re.S)
        self.assertIsNotNone(found, source)
        return json.loads(found.group(1))

    def claims_proposal(self, pid, author, vendor, texts, model="modl"):
        obj = proposal()
        obj["claims"] = [{"text": t, "fact_ids": [], "reasoning": "because"} for t in texts]
        raw = self.write(f"raw_{pid}.txt", fenced(obj))
        return self.ok("ingest", "--run", self.run_id, "--kind", "proposal", "--file", raw, "--id", pid,
                       "--author", author, "--vendor", vendor, "--model", model)
