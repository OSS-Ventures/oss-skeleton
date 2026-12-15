"""The decision rule: disqualifications, verification debts, judging and the final outcome."""
from collections import Counter
from itertools import combinations

from debate_core import DebateError, ORDERS, VENDORS
from debate_store import (active_ids, current_judgements, current_map, emit, load_plan, read_json, require_open,
                          run_lock, run_path, write_json)

NO_CHECK, NEEDS_SECOND = "no_decisive_check", "needs_second_verifier"


def failed_check(pid, checks):
    return any(c["proposal"] == pid and not c["passed"] for c in checks)


def verifiers_needed(second_verifier):
    return 2 if second_verifier else 1


def passed_verifiers(checks, pid, claim=None):
    """The distinct verifiers whose passed checks stand for this proposal (and, when given, this exact claim)."""
    return {c["verifier"] for c in checks
            if c["proposal"] == pid and c["passed"] and claim in (None, c["claim"])}


def covers(fact, author):
    """A verified fact covers a claim unless the proposal's own author is the one who verified it."""
    return bool(fact) and fact["status"] == "verified" and fact.get("verified_by") != author


def uncovered_claims(proposal, facts, checks, second_verifier, author):
    """{claim text: why it is still owed}: a claim is covered by a cited fact verified by someone other than the
    author, or by passed decisive checks bound to that exact text (two distinct verifiers when `second_verifier`)."""
    needed = verifiers_needed(second_verifier)
    owed = {}
    for claim in proposal["claims"]:
        if any(covers(facts.get(fid), author) for fid in claim["fact_ids"]):
            continue
        verifiers = passed_verifiers(checks, proposal["id"], claim["text"])
        if len(verifiers) < needed:
            owed[claim["text"]] = NEEDS_SECOND if verifiers else NO_CHECK
    return owed


def disqualifications(run_dir, valid):
    """Reasons a position is out. A merely unchecked position is not here: it needs verification."""
    ledger = read_json(run_dir / "ledger.json", {"facts": []})
    status = {f["id"]: f["status"] for f in ledger["facts"]}
    checks = read_json(run_dir / "decisive.json", [])
    out = {}
    for pid in valid:
        proposal = read_json(run_dir / "proposals" / f"{pid}.json")
        cited = sorted({fid for claim in proposal["claims"] for fid in claim["fact_ids"]})
        reasons = [f"relies_on_refuted_fact:{fid}" for fid in cited if status.get(fid) == "refuted"]
        reasons += [f"cites_unchecked_fact:{fid}" for fid in cited
                    if status.get(fid) not in ("verified", "unverifiable", "refuted")]
        if failed_check(pid, checks):
            reasons.append("decisive_claim_failed")
        out[pid] = reasons
    return out


def cluster_representatives(tally, disqualified, current):
    """{cluster id: its representative, or the first eligible member}, as ACTIVE proposal ids: members and
    representative are mapped to their participant's latest revision, and only active ids are eligible."""
    reps = {}
    for cluster in tally["clusters"]:
        members = sorted({current.get(a["proposal"], a["proposal"]) for a in tally["assignments"]
                          if a["cluster"] == cluster["id"]})
        ok = [m for m in members if m in disqualified and not disqualified[m]]
        if ok:
            rep = current.get(cluster["representative"], cluster["representative"])
            reps[cluster["id"]] = rep if rep in ok else ok[0]
    return reps


def classify_pair(judgements, pair, needed):
    """Return (winner_or_None, reason, missing) for one pair across both orders."""
    per_order, vendors = {}, {}
    for order in ORDERS:
        seen = {}
        for j in judgements:
            if j["pair"] == pair and j["order"] == order:
                seen.setdefault(j["judge"], (j["winner"], j["vendor"]))
        per_order[order] = {judge: w for judge, (w, _) in seen.items()}
        vendors[order] = {v for _, v in seen.values()}
    missing = [{"pair": pair, "order": o, "missing": needed - len(per_order[o])}
               for o in ORDERS if len(per_order[o]) < needed]
    if needed >= 2:  # with several judges per order, both vendors must sit on every order
        missing += [{"pair": pair, "order": o, "missing": 1, "need_vendors": sorted(set(VENDORS) - vendors[o])}
                    for o in ORDERS if len(per_order[o]) >= needed and not set(VENDORS) <= vendors[o]]
    if missing:
        return None, "needs_judgements", missing
    verdicts = {o: set(per_order[o].values()) for o in ORDERS}
    every = verdicts["AB"] | verdicts["BA"]
    if "tie" in every:
        return None, "tie", []
    if any(len(v) > 1 for v in verdicts.values()):
        return None, "judge_disagreement", []
    if len(every) > 1:
        return None, "order_split", []
    return every.pop(), "", []


def judge_reps(reps, judgements, needed):
    wins, missing, reasons = Counter({r: 0 for r in reps}), [], []
    for pair in combinations(reps, 2):
        winner, reason, gaps = classify_pair(judgements, list(pair), needed)
        missing += gaps
        if reason and reason != "needs_judgements":
            reasons.append(reason)
        if winner:
            wins[winner] += 1
    top = [r for r, w in wins.items() if w == len(reps) - 1]
    if len(top) == 1:
        return {"outcome": "winner", "winner": top[0], "winner_by": "judged"}
    if missing:
        return {"outcome": "needs_judgements", "missing": missing, "winner": None}
    return {"outcome": "unresolved", "reason": reasons[0] if reasons else "cycle", "winner": None,
            "competing": list(reps)}


def agreed_cluster(frozen):
    """The cluster every vendor agreed on in the FROZEN initial vote, or None."""
    if not frozen["vendor_unanimous"]:
        return None
    agreed = {c for c in frozen["vendor_positions"].values() if c}
    return agreed.pop() if len(agreed) == 1 else None


def agreed_representative(frozen, final, by_cluster, current):
    """The final cluster holding the frozen agreed cluster's MEMBERS (through their revisions), never a reused
    cluster id: labels are the clusterer's to choose again. None when the members no longer sit together."""
    agreed = agreed_cluster(frozen)
    if agreed is None:
        return None
    members = {current.get(a["proposal"], a["proposal"]) for a in frozen["assignments"] if a["cluster"] == agreed}
    homes = {a["cluster"] for a in final["assignments"] if a["proposal"] in members}
    return by_cluster.get(homes.pop()) if len(homes) == 1 else None


def needs_verification(run_dir, reps, second_verifier):
    """What a representative still owes before it may win: every claim covered AND at least one passed decisive
    check from a verifier other than its author (two distinct at `max`), even when facts cover every claim."""
    ledger = read_json(run_dir / "ledger.json", {"facts": []})
    facts = {f["id"]: f for f in ledger["facts"]}
    checks = read_json(run_dir / "decisive.json", [])
    authors = read_json(run_dir / "authors.json", {})
    gaps, reasons, check_owed = {}, {}, []
    for pid in reps:
        owed = uncovered_claims(read_json(run_dir / "proposals" / f"{pid}.json"), facts, checks, second_verifier,
                                authors.get(pid, {}).get("author"))
        verifiers = passed_verifiers(checks, pid)
        short = len(verifiers) < verifiers_needed(second_verifier)
        if not owed and not short:
            continue
        gaps[pid] = owed
        if short:
            check_owed.append(pid)
        reasons[pid] = NO_CHECK if (NO_CHECK in owed.values() or not verifiers) else NEEDS_SECOND
    if not gaps:
        return None
    return {"outcome": "needs_verification", "winner": None, "unverified": sorted(gaps), "reasons": reasons,
            "uncovered_claims": {pid: list(owed) for pid, owed in sorted(gaps.items()) if owed},
            "decisive_check_owed": sorted(check_owed)}


def decide_outcome(run_dir, plan, frozen, final, disqualified):
    current = current_map(run_dir)
    by_cluster = cluster_representatives(final, disqualified, current)
    reps = sorted(by_cluster.values())
    if not reps:
        return {"outcome": "unresolved", "reason": "no_eligible_position", "winner": None, "competing": []}
    second = plan["second_verifier"]
    agreed = agreed_representative(frozen, final, by_cluster, current)
    if agreed:  # judging is skipped on the frozen vote only; the agreed cluster's own representative wins
        owed = needs_verification(run_dir, [agreed], second)
        return owed or {"outcome": "winner", "winner": agreed, "winner_by": "unanimous_verified",
                        "judging_skipped": True}
    if len({a["cluster"] for a in final["assignments"]}) == 1:  # the contest merged everything
        return decide_collapsed(run_dir, plan, frozen, disqualified, current)
    owed = needs_verification(run_dir, reps, second)
    if owed:
        return owed
    if len(reps) == 1:  # other clusters existed in the final tally and every one was disqualified
        return {"outcome": "winner", "winner": reps[0], "winner_by": "sole_survivor"}
    return judge_reps(reps, current_judgements(run_dir), plan["judges_per_order"])


def decide_collapsed(run_dir, plan, frozen, disqualified, current):
    """The final tally merged everything into one cluster though the frozen vote was not vendor-unanimous:
    that agreement is not a survivor. Verify, then judge, the frozen clusters' representatives as their participants
    stand NOW (the active revisions: a superseded original is never judged or returned)."""
    frozen_reps = sorted(set(cluster_representatives(frozen, disqualified, current).values()))
    if not frozen_reps:
        return {"outcome": "unresolved", "reason": "no_eligible_position", "winner": None, "competing": []}
    second = plan["second_verifier"]
    if len(frozen_reps) < 2:  # no rival: one frozen cluster, or every other one disqualified
        multiple = len({x["cluster"] for x in frozen["assignments"]}) > 1
        return needs_verification(run_dir, frozen_reps, second) or {
            "outcome": "winner", "winner": frozen_reps[0],
            "winner_by": "sole_survivor" if multiple else "single_cluster"}
    owed = needs_verification(run_dir, frozen_reps, second)  # the ordinary path's requirement, before judging
    return owed or judge_reps(frozen_reps, current_judgements(run_dir), plan["judges_per_order"])


def compute_decision(run_dir, plan):
    """The decision the files in the run dir imply right now; `decide` stores it, `finish` re-derives it."""
    active = active_ids(run_dir)
    if len(active) < 2:
        return {"outcome": "insufficient", "winner": None, "valid_proposals": active}
    frozen = read_json(run_dir / "tally.json")
    if frozen is None:
        raise DebateError("no tally.json: run `tally` first")
    final = read_json(run_dir / "tally_final.json") or frozen
    if sorted(a["proposal"] for a in final["assignments"]) != active:
        raise DebateError("the latest tally does not cover the current proposals (a revision "
                          f"arrived?): run `tally` again over {active}")
    disq = disqualifications(run_dir, active)
    decision = decide_outcome(run_dir, plan, frozen, final, disq)
    return {"judging_skipped": False, **decision, "disqualified": {k: v for k, v in disq.items() if v}}


def cmd_decide(args):
    run_dir = run_path(args.run)
    with run_lock(run_dir):
        require_open(run_dir)
        decision = compute_decision(run_dir, load_plan(run_dir))
        write_json(run_dir / "decision.json", decision)
    emit(decision)
