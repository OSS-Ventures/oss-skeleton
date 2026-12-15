"""Run creation and the plan: the effort table turned into a run's ceilings and roster."""
import secrets

from debate_args import parse_invocation
from debate_core import (ADVISORY_NOTE, ADVISORY_TOKENS_PER_CALL, DebateError, EFFORTS, FIXED_TAIL_CALLS,
                         MAX_PACKET_BYTES)
from debate_store import emit, read_json, require_open, run_lock, run_path, runs_root, write_json


def build_plan(effort):
    cfg = EFFORTS[effort]
    proposers = [{"vendor": v, "model": m, "persona": p} for v, m, p in cfg["proposers"]]
    judges = 2 * cfg["judges_per_order"]
    expected = (cfg["explorers"] * 2 + len(proposers) * (1 + cfg["contest_rounds"])
                + judges + FIXED_TAIL_CALLS)
    return {
        "effort": effort, "explorers": cfg["explorers"], "proposers": proposers,
        "contest_rounds": cfg["contest_rounds"], "judges_per_order": cfg["judges_per_order"],
        "verification": cfg["verification"], "second_verifier": cfg["second_verifier"],
        "max_calls": cfg["max_calls"], "max_packet_bytes": MAX_PACKET_BYTES,
        "advisory_calls": expected, "advisory_tokens": expected * ADVISORY_TOKENS_PER_CALL,
        "advisory_note": ADVISORY_NOTE,
    }


def cmd_init(rest):
    parsed = parse_invocation(rest)
    run_id = secrets.token_hex(8)
    run_dir = runs_root() / run_id
    run_dir.mkdir(parents=True)
    (run_dir / "topic.txt").write_text(parsed["topic"], encoding="utf-8")
    write_json(run_dir / "manifest.json", {"run_id": run_id, "effort": parsed["effort"]})
    write_json(run_dir / "ledger.json", {"facts": []})
    write_json(run_dir / "decisive.json", [])  # optional summaries start empty so a report packet never misses one
    (run_dir / "flips.jsonl").write_text("", encoding="utf-8")
    emit({"run_id": run_id, "run_dir": str(run_dir), "effort": parsed["effort"]})


def cmd_plan(args):
    run_dir = run_path(args.run)
    with run_lock(run_dir):  # plan.json is the run's ceiling: nothing may replace it under a finished run
        require_open(run_dir)
        effort = read_json(run_dir / "manifest.json")["effort"]
        plan = build_plan(effort)
        if effort == "max" and not args.confirm:
            emit({**plan, "confirmation_required": True})  # the preview the human confirms; nothing is written
            raise DebateError("max effort needs the human's explicit confirmation of the plan above: rerun with "
                              "--confirm (never when no interactive confirmation is possible)")
        write_json(run_dir / "plan.json", plan)
    emit(plan)
