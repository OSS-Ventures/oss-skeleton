"""Run creation and the plan: the effort table turned into a run's ceilings and roster."""
import secrets

from debate_args import parse_invocation
import debate_codex
from debate_core import (ADVISORY_NOTE, ADVISORY_TOKENS_PER_CALL, CODEX_REQUIRED_EFFORTS, DebateError, EFFORTS,
                         FIXED_TAIL_CALLS, MAX_PACKET_BYTES)
from debate_store import emit, read_json, require_open, run_lock, run_path, runs_root, write_json


def require_codex_where_owed(effort, reason, run_id=None):
    """High and max judge in both vendors on every order, so without Codex they cannot finish: refuse up front."""
    if reason and effort in CODEX_REQUIRED_EFFORTS:
        raise DebateError(f"Codex is required at effort {effort} and is unavailable ({reason}: "
                          + {"module_off": "the project turned the codex module off",
                             "cli_absent": "the codex CLI is not installed",
                             "module_selection_unreadable": "the module selection could not be read",
                             "cli_unusable": "the codex CLI is below the launcher's version floor, or "
                                             ".claude/bin/codex-run is missing or not executable; run "
                                             "`.claude/bin/codex-run check` to see which"}.get(reason, reason)
                          + "). " + (f"The run {run_id} exists: close it with `finish --run {run_id} --aborted "
                                     f"codex_unavailable_{reason}`. " if run_id else "Nothing was started. ")
                          + "Use --effort low or medium for a Claude-only run, or turn the codex module on and "
                            "install the CLI.")


def build_plan(effort, codex_reason=None):
    """The run's ceilings and roster. A Codex that may not be dispatched (`codex_reason`) leaves the Claude-only
    roster of low and medium; an effort with no such roster never gets here (require_codex_where_owed)."""
    cfg = EFFORTS[effort]
    claude_only = bool(codex_reason)
    roster = cfg["claude_only"] if claude_only else cfg["proposers"]
    proposers = [{"vendor": v, "model": m, "persona": p} for v, m, p in roster]
    judges = 2 * cfg["judges_per_order"]
    expected = (cfg["explorers"] * 2 + len(proposers) * (1 + cfg["contest_rounds"])
                + judges + FIXED_TAIL_CALLS)
    return {
        "effort": effort, "explorers": cfg["explorers"], "proposers": proposers,
        "contest_rounds": cfg["contest_rounds"], "judges_per_order": cfg["judges_per_order"],
        "verification": cfg["verification"], "second_verifier": cfg["second_verifier"],
        "max_calls": cfg["max_calls"], "max_packet_bytes": MAX_PACKET_BYTES,
        "codex": {"available": not claude_only, "reason": codex_reason}, "claude_only": claude_only,
        "advisory_calls": expected, "advisory_tokens": expected * ADVISORY_TOKENS_PER_CALL,
        "advisory_note": ADVISORY_NOTE,
    }


def cmd_init(rest):
    parsed = parse_invocation(rest)
    require_codex_where_owed(parsed["effort"], debate_codex.codex_unavailable())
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
        reason = debate_codex.codex_unavailable()
        require_codex_where_owed(effort, reason, args.run)
        plan = build_plan(effort, reason)
        if effort == "max" and not args.confirm:
            emit({**plan, "confirmation_required": True})  # the preview the human confirms; nothing is written
            raise DebateError("max effort needs the human's explicit confirmation of the plan above: rerun with "
                              "--confirm (never when no interactive confirmation is possible)")
        write_json(run_dir / "plan.json", plan)
    emit(plan)
