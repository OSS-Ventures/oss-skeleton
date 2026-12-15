"""The frozen vote: cluster validation, per-vendor positions and the tally files."""
from collections import Counter
from pathlib import Path

from debate_core import DebateError
from debate_store import active_ids, emit, read_json, require_open, run_lock, run_path, write_json


def check_clusters(data, valid):
    if not isinstance(data, dict):
        raise DebateError("clusters file must be a JSON object")
    clusters = {}
    for cluster in data.get("clusters", []):
        if not (isinstance(cluster, dict) and isinstance(cluster.get("id"), str)):
            raise DebateError("every cluster must be an object with a string id")
        if cluster["id"] in clusters:
            raise DebateError(f"duplicate cluster id {cluster['id']!r}")
        clusters[cluster["id"]] = cluster
    assigned = {}
    for item in data.get("assignments", []):
        if not (isinstance(item, dict) and isinstance(item.get("proposal"), str)):
            raise DebateError("every assignment must be an object with a string proposal")
        if not (isinstance(item.get("rationale"), str) and item["rationale"].strip()):
            raise DebateError(f"assignment for {item.get('proposal')!r} lacks a rationale: it must be a non-blank string")
        if item.get("cluster") not in clusters:
            raise DebateError(f"assignment names unknown cluster {item.get('cluster')!r}")
        if item["proposal"] in assigned:
            raise DebateError(f"proposal {item['proposal']!r} is assigned more than once")
        assigned[item["proposal"]] = item["cluster"]
    if sorted(assigned) != sorted(valid):
        raise DebateError(f"assignments must cover exactly the valid proposals {valid}")
    for cid, cluster in clusters.items():
        members = [p for p, c in assigned.items() if c == cid]
        if members and cluster.get("representative") not in members:
            raise DebateError(f"cluster {cid} representative must be one of its members")
    return clusters, assigned


def vendor_positions(assigned, authors):
    counts = {}
    for pid, cid in assigned.items():
        counts.setdefault(authors[pid]["vendor"], Counter())[cid] += 1
    out = {}
    for vendor, counter in counts.items():
        ranked = counter.most_common()
        out[vendor] = ranked[0][0] if len(ranked) == 1 or ranked[0][1] > ranked[1][1] else None
    return out


def summarise_votes(assigned, authors):
    positions = vendor_positions(assigned, authors)
    modal = Counter(v for v in positions.values() if v).most_common(1)
    agreeing = sum(1 for v in positions.values() if modal and v == modal[0][0])
    return {
        "n_valid": len(assigned),
        "sample_agreement": max(Counter(assigned.values()).values()) / len(assigned),
        "vendor_positions": positions,
        "vendor_agreement": agreeing / len(positions),
        "vendor_unanimous": len(positions) >= 2 and agreeing == len(positions),
    }


def cmd_tally(args):
    run_dir = run_path(args.run)
    with run_lock(run_dir):  # the stage (initial or final) is decided by a file this call then writes
        require_open(run_dir)
        emit(tally_run(run_dir, args))


def tally_run(run_dir, args):
    valid = active_ids(run_dir)  # a revised participant votes once, with the revision
    if not valid:
        raise DebateError("no valid proposals to tally")
    data = read_json(Path(args.clusters))
    if data is None:
        raise DebateError(f"--clusters file not found: {args.clusters}")
    clusters, assigned = check_clusters(data, valid)
    authors = read_json(run_dir / "authors.json", {})
    stage = "final" if (run_dir / "tally.json").exists() else "initial"
    result = {**summarise_votes(assigned, authors), "stage": stage, "clusters": list(clusters.values()),
              "assignments": data["assignments"]}
    # The initial vote is the frozen baseline: later tallies go to tally_final.json.
    write_json(run_dir / ("tally.json" if stage == "initial" else "tally_final.json"), result)
    return result
