"""Run-directory persistence: JSON files, the run lookup and the per-run call counter."""
import contextlib
import fcntl
import hashlib
import json
import os
import tempfile
from pathlib import Path

from debate_core import DebateError, RUN_ID_RE, RUNS_DIRNAME, RUNS_ENV

REPO_ROOT = Path(__file__).resolve().parents[4]


def runs_root():
    override = os.environ.get(RUNS_ENV)
    return Path(override) if override else REPO_ROOT / RUNS_DIRNAME


def read_json(path, default=None):
    if not path.exists():
        return default
    return json.loads(path.read_text(encoding="utf-8"))


def write_json(path, obj):
    """Atomic replace through a uniquely named temp file, so concurrent writers never share one."""
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".", suffix=".tmp")
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        handle.write(json.dumps(obj, indent=2, sort_keys=True))
    os.replace(tmp, path)


LOCK_NAME = ".lock"
_HELD_LOCKS = set()


@contextlib.contextmanager
def run_lock(run_dir):
    """Serialise read-modify-write of a run's JSON files across processes; reentrant within one."""
    key = str(run_dir)
    if key in _HELD_LOCKS:
        yield
        return
    with open(run_dir / LOCK_NAME, "a", encoding="utf-8") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        _HELD_LOCKS.add(key)
        try:
            yield
        finally:
            _HELD_LOCKS.discard(key)
            fcntl.flock(handle, fcntl.LOCK_UN)


def emit(obj):
    print(json.dumps(obj, indent=2, sort_keys=True))


def record_identities(run_dir, *names):
    with run_lock(run_dir):
        known = set(read_json(run_dir / "identities.json", {"names": []})["names"])
        write_json(run_dir / "identities.json", {"names": sorted(known | set(names))})


def run_path(run_id):
    if not isinstance(run_id, str) or not RUN_ID_RE.match(run_id):
        raise DebateError(f"malformed run id: {run_id!r}")
    path = runs_root() / run_id
    if not path.is_dir():
        raise DebateError(f"no such run: {run_id}")
    return path


def load_plan(run_dir):
    plan = read_json(run_dir / "plan.json")
    if plan is None:
        raise DebateError("no plan.json: run `plan` first")
    return plan

def require_vendor_allowed(run_dir, vendor, what):
    """The one predicate for a vendor on a run: Codex is refused wherever the plan says it may not be dispatched, so a
    Claude-only run can never record a Codex participant (proposal, revision or judge)."""
    if vendor != "codex":
        return
    plan = load_plan(run_dir)  # no plan yet is no knowledge of Codex: refuse rather than record a voice the plan may bar
    if (plan.get("codex") or {}).get("available") is False:
        raise DebateError(f"{what}: vendor codex is refused on this run: Codex is unavailable "
                          f"({plan['codex'].get('reason')}) and the plan is Claude-only")


def bump_calls(run_dir, plan):
    with run_lock(run_dir):
        state = read_json(run_dir / "calls.json", {"calls": 0})
        if state["calls"] >= plan["max_calls"]:
            raise DebateError(f"call cap {plan['max_calls']} exhausted: stop and report what exists")
        write_json(run_dir / "calls.json", {"calls": state["calls"] + 1})
        return state["calls"] + 1


def require_open(run_dir):
    """A COMPLETE run is a record: nothing may change it any more."""
    if (run_dir / "COMPLETE").exists():
        raise DebateError("this run is COMPLETE (finish already ran): ingest, tally, packet, decide and finish "
                          "are refused; start a new run")


def labels_path(run_dir, reader):
    return run_dir / "packets" / f"{reader}.labels.json"


def valid_ids(run_dir):
    return sorted(k for k, v in read_json(run_dir / "ingest.json", {}).items() if v["valid"])


def active_ids(run_dir):
    """Valid proposals, with each participant's latest valid revision standing in for the original."""
    revisions = read_json(run_dir / "revisions.json", {})
    best = {}
    for pid in valid_ids(run_dir):
        info = revisions.get(pid, {"root": pid, "seq": 0})
        if info["root"] not in best or info["seq"] > best[info["root"]][0]:
            best[info["root"]] = (info["seq"], pid)
    return sorted(pid for _, pid in best.values())

def current_map(run_dir):
    """{every valid proposal id: the id of its participant's latest valid revision}."""
    revisions = read_json(run_dir / "revisions.json", {})
    root_of = {pid: revisions.get(pid, {"root": pid})["root"] for pid in valid_ids(run_dir)}
    latest = {root_of[pid]: pid for pid in active_ids(run_dir)}
    return {pid: latest[root] for pid, root in root_of.items()}


def read_judgements(run_dir):
    return [read_json(p) for p in sorted((run_dir / "judgements").glob("*.json"))]


def evidence_snapshot(run_dir):
    """A hash of the evidence a judgement rests on: the fact ledger and the decisive checks."""
    evidence = {"ledger": read_json(run_dir / "ledger.json", {"facts": []}),
                "decisive": read_json(run_dir / "decisive.json", [])}
    return hashlib.sha256(json.dumps(evidence, sort_keys=True).encode("utf-8")).hexdigest()


def current_judgements(run_dir):
    """Only the judgements made on the evidence as it stands now: any other is owed again."""
    snapshot = evidence_snapshot(run_dir)
    return [j for j in read_judgements(run_dir) if j.get("snapshot") == snapshot]


def participant_key(entry):
    """One debater's identity for round bookkeeping: author and vendor, as the revision rule reads them."""
    return f"{entry['author']}/{entry['vendor']}"


def pending_rounds(run_dir, key):
    """Debater rounds dispatched to a participant and not yet answered by a valid revision."""
    state = read_json(run_dir / "rounds.json", {}).get(key, {})
    return sorted(set(state.get("dispatched", [])) - set(state.get("completed", [])))


def note_round(run_dir, key, field, number):
    rounds = read_json(run_dir / "rounds.json", {})
    state = rounds.get(key, {"dispatched": [], "completed": []})
    write_json(run_dir / "rounds.json", {**rounds, key: {**state, field: sorted(set(state[field]) | {number})}})

