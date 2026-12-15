"""Finish: the terminal state of a run and the COMPLETE marker, written last."""
import json

from debate_core import CHECKED_STATUSES, DebateError
from debate_decide import compute_decision
from debate_store import (active_ids, emit, load_plan, read_json, read_judgements, require_open, run_lock,
                          run_path, write_json)


def participation(run_dir, plan, active):
    """What each phase actually produced next to what the plan asked for."""
    facts = read_json(run_dir / "ledger.json", {"facts": []})["facts"]
    return {
        "exploration": {"planned": plan["explorers"] if plan else None, "facts": len(facts),
                        "facts_with_verifier": sum(1 for f in facts if f["status"] in CHECKED_STATUSES and f.get("verified_by"))},
        "proposals": {"planned": len(plan["proposers"]) if plan else None, "valid": len(active)},
        "decisive_checks": len(read_json(run_dir / "decisive.json", [])),
        "judgements": len(read_judgements(run_dir)),
        "decision": read_json(run_dir / "decision.json", {}).get("outcome"),
    }


def phase_reasons(part):
    """Degradations of the exploration and ledger phases, which only an effort with explorers owes."""
    exploration = part["exploration"]
    if not exploration["planned"]:
        return []
    if not exploration["facts"]:
        return ["exploration_missing"]
    return [] if exploration["facts_with_verifier"] else ["ledger_verification_missing"]


def check_decision_fresh(run_dir, plan):
    """A stored decision must be what the run's files imply now: a late ingest makes it stale."""
    stored = read_json(run_dir / "decision.json")
    if stored is None:
        return
    try:
        current = compute_decision(run_dir, plan)
    except DebateError as exc:
        raise DebateError(f"decision.json is stale ({exc})")
    if json.loads(json.dumps(current)) != stored:
        raise DebateError("decision.json is stale: the run changed after `decide`; run `decide` again, "
                          "then `finish`")


def verification_ran(run_dir, active):
    """A decisive check ran (passed or failed), or an active claim cites a verified fact."""
    if read_json(run_dir / "decisive.json", []):
        return True
    verified = {f["id"] for f in read_json(run_dir / "ledger.json", {"facts": []})["facts"]
                if f["status"] == "verified"}
    return any(fid in verified for pid in active
               for claim in read_json(run_dir / "proposals" / f"{pid}.json")["claims"] for fid in claim["fact_ids"])


def terminal_state(run_dir, plan, aborted):
    authors = read_json(run_dir / "authors.json", {})
    active = active_ids(run_dir)
    vendors = sorted({authors[p]["vendor"] for p in active})
    models = sorted({authors[p]["model"] for p in active})
    observed = {"vendors": vendors, "models": models, "valid_proposals": active}
    if aborted:
        return "aborted", [aborted], observed
    if len(active) < 2:
        return "insufficient", ["fewer_than_two_valid_proposals"], observed
    part = participation(run_dir, plan, active)
    reasons = phase_reasons(part)
    codex = (plan.get("codex") or {})
    if codex.get("available") is False:  # a Claude-only run by contract: degraded, and the reason says why
        reasons.append(f"codex_unavailable_{codex['reason']}")
    if len(vendors) < 2:
        reasons.append("single_vendor")
    if len(active) < len(plan["proposers"]):
        reasons.append("short_roster")
    if not verification_ran(run_dir, active):
        reasons.append("verification_missing")
    decision = read_json(run_dir / "decision.json", {})
    if decision.get("outcome") not in ("winner", "unresolved"):
        reasons.append("decision_missing")
    return ("degraded" if reasons else "complete"), reasons, observed


def cmd_finish(args):
    run_dir = run_path(args.run)
    with run_lock(run_dir):  # the terminal state is derived from files nothing may change meanwhile
        require_open(run_dir)
        plan = read_json(run_dir / "plan.json") if args.aborted else load_plan(run_dir)  # an abort may precede `plan`
        if not args.aborted:
            check_decision_fresh(run_dir, plan)
        state, reasons, observed = terminal_state(run_dir, plan, args.aborted)
        result = {"state": state, "reasons": reasons, "observed": observed,
                  "participation": participation(run_dir, plan, observed["valid_proposals"]),
                  "requested": {"proposers": plan["proposers"], "explorers": plan["explorers"]} if plan else None,
                  "calls": read_json(run_dir / "calls.json", {"calls": 0})["calls"]}
        write_json(run_dir / "terminal.json", result)
        (run_dir / "COMPLETE").write_text(state + "\n", encoding="utf-8")  # written last
    emit(result)
