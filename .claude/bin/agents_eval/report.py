"""The result table and results.json."""
import json
import os


def cell(results, sid, client):
    rs = [r for r in results if r["scenario"] == sid and r["client"] == client]
    if not rs:
        return "-"
    if rs[0].get("na") or all(r["status"] == "na" for r in rs):
        return "n/a"
    valid = [r for r in rs if r["status"] in ("pass", "fail")]
    errored = sum(r["status"] == "error" for r in rs)
    na = sum(r["status"] == "na" for r in rs)
    return f"{sum(r['status'] == 'pass' for r in valid)}/{len(valid)}/{errored}" + (f" +{na}na" if na else "")


def render(results, clients, scenarios):
    rows = [["scenario"] + list(clients)]
    rows += [[s["id"]] + [cell(results, s["id"], c) for c in clients] for s in scenarios]
    w = [max(len(r[i]) for r in rows) for i in range(len(rows[0]))]
    return "\n".join("  ".join(c.ljust(w[i]) for i, c in enumerate(r)) for r in rows)


def write_results(out, versions, a, results):
    models = {}
    for r in results:
        models.setdefault(r["client"], set()).update(r.get("models", []))
    summary = {"versions": versions, "models": {k: sorted(v) for k, v in models.items()}, "runs": a.runs,
               "results": results}
    with open(os.path.join(out, "results.json"), "w") as fh:
        json.dump(summary, fh, indent=2)
    return summary
