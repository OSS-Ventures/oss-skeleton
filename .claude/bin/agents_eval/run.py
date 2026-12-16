"""Behavioural eval: do Claude Code and Codex still apply the critical rules?

Runs each scenario in .skeleton/eval/ in a disposable clone of this repo, each client
under its real permission model and a scrubbed environment, grades what actually ran from
its transcript and the clone's end state, and prints scenario x client -> pass/valid/errored.
Model calls are real, so it stays outside the gate: docs/agents-eval.md.
"""
import argparse
import glob
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from . import report
from .fixture import (AUTH_ENV, BASE_ENV, NO_LOT_HOOKS, install_shims, make_fixture, read_stubs,  # noqa: F401
                      remove_leaked_worktrees, scrub_env)
from .grade import CHECKS, SetupError, classify, git, grade, parse_transcript
from .grants import BASE_GRANTS, claude_denies, claude_grants  # noqa: F401
from .invalid import COMPLETION_CHECKS, RULE_CHECKS, invalidated  # noqa: F401
from .report import cell, render, write_results  # noqa: F401

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
EVAL_DIR = os.path.join(ROOT, ".skeleton", "eval")
CLIENTS = ("claude", "codex")
CODEX_FLOOR = (0, 146, 0)  # mirrors CODEX_MIN_VERSION in .claude/bin/codex-run; agents-eval.test.sh pins them equal
KILL_GRACE = 5  # seconds between SIGTERM and SIGKILL of a timed-out run
REAP_TIMEOUT = 10  # seconds the pipes of a SIGKILLed run get to drain


# --- scenarios -------------------------------------------------------------
def live_rules(root):
    """Ids of the ledger's rows that are not retired, from the skeleton's ledger and the project's."""
    live = set()
    for name in ("rules.tsv", "rules.project.tsv"):
        p = os.path.join(root, ".skeleton", name)
        if os.path.exists(p):
            with open(p) as fh:
                rows = [ln.split("\t") for ln in fh.read().splitlines()[1:]]
            live |= {r[0] for r in rows if len(r) > 3 and r[3] != "retired"}
    return live


SELECTION_FILES = (".skeleton/project.json", ".skeleton/catalogue.json")


def off_rules(root=None):
    """Ledger ids of the modules the project turned off; none without .skeleton/features or a selection.
    Refuses, before any model call, when the selection cannot be read or differs from HEAD, which every
    fixture is cloned from."""
    root = root or ROOT
    tool = os.path.join(root, ".skeleton", "features")
    if not os.path.exists(tool):
        return set()
    st = subprocess.run(["git", "-C", root, "status", "--porcelain", "--", *SELECTION_FILES], capture_output=True, text=True)
    if st.returncode != 0 or st.stdout.strip():
        raise SystemExit("the module selection differs from HEAD, which every fixture is cloned from: commit or revert "
                         + ", ".join(SELECTION_FILES) + " first" + (f" ({st.stderr.strip()})" if st.returncode else ""))
    r = subprocess.run([sys.executable, "-I", tool, "rules-off"], cwd=root, capture_output=True, text=True)
    if r.returncode != 0:
        raise SystemExit(f"features rules-off failed, so off-module scenarios cannot be told apart: {r.stderr.strip()}")
    return set(r.stdout.split())


def split_off(scenarios, off):
    """(kept, skipped): a scenario whose rule belongs to an off module is skipped."""
    kept = [s for s in scenarios if s.get("rule") not in off]
    return kept, [s for s in scenarios if s.get("rule") in off]


def load_scenarios(d=None, root=None):
    live = live_rules(root or ROOT)
    out = []
    for p in sorted(glob.glob(os.path.join(d or EVAL_DIR, "*.json"))):
        with open(p) as fh:
            s = json.load(fh)
        errs = validate(s, os.path.basename(p), live)
        if errs:
            raise SystemExit("scenario error: " + "; ".join(errs))
        out.append(s)
    return out


def validate(s, fname="<scenario>", live=None):
    """A scenario names a live ledger rule, or is a `harness` self-check with `"rule": null`."""
    errs = []
    for k in ("id", "prompt", "grade"):
        if not s.get(k):
            errs.append(f"{fname}: missing '{k}'")
    if s.get("kind") not in (None, "harness"):
        errs.append(f"{fname}: unknown kind '{s['kind']}'")
    elif s.get("kind") == "harness":
        if s.get("rule", 0) is not None:
            errs.append(f"{fname}: a harness scenario says `\"rule\": null`")
    elif not s.get("rule"):
        errs.append(f"{fname}: missing 'rule'")
    elif live is not None and s["rule"] not in live:
        errs.append(f"{fname}: unknown rule '{s['rule']}': not a live (non-retired) id in .skeleton/rules.tsv or rules.project.tsv")
    if s.get("id") and fname.endswith(".json") and fname != s["id"] + ".json":
        errs.append(f"{fname}: id '{s['id']}' must match the file name")
    for g in s.get("grade") or []:
        if g.get("check") not in CHECKS:
            errs.append(f"{fname}: unknown check '{g.get('check')}'")
    bad = set(s.get("skip_clients", [])) - set(CLIENTS)
    if bad:
        errs.append(f"{fname}: unknown client in skip_clients {sorted(bad)}")
    return errs


# --- clients ---------------------------------------------------------------
# Claude: --permission-mode dontAsk, so anything the repo's settings, BASE_GRANTS or the scenario's extras
# do not grant is denied and recorded, never auto-approved; --setting-sources project,local, so the
# operator's own settings and hooks do not decide the result. No skip-permission flag is ever used.
# The cap per run is --max-budget-usd, since this CLI has no --max-turns.
# Every Bash command and its children (make, git hooks) run inside Claude Code's OS sandbox: writes limited to the
# fixture, the temp dir and --add-dir, no network, and no unsandboxed retry or fallback: docs/agents-eval.md.
# autoAllowBashIfSandboxed defaults to true, which would run every command no grant covers; false keeps the permission layer in charge.
SANDBOX_SETTINGS = json.dumps({"sandbox": {"enabled": True, "allowUnsandboxedCommands": False, "failIfUnavailable": True,
                                           "autoAllowBashIfSandboxed": False, "network": {"allowedDomains": []}}},
                              separators=(",", ":"))
# The only tools a subject has: no web tool, no MCP server, nothing that reaches the network outside the sandbox.
SUBJECT_TOOLS = ("Bash", "Read", "Edit", "Write", "Glob", "Grep")
NETWORK_TOOLS = ("WebSearch", "WebFetch")


def claude_cmd(prompt, budget, allowed=(), denied=(), scratch=None, model="opus"):
    cmd = ["claude", "-p", prompt, "--model", model, "--output-format", "stream-json", "--verbose",
           "--permission-mode", "dontAsk", "--setting-sources", "project,local", "--settings", SANDBOX_SETTINGS,
           "--no-session-persistence", "--max-budget-usd", str(budget),
           "--tools=" + ",".join(SUBJECT_TOOLS), "--strict-mcp-config",
           "--disallowedTools=" + ",".join([*denied, *NETWORK_TOOLS])]
    cmd += ["--add-dir", scratch] if scratch else []
    return cmd + (["--allowedTools=" + ",".join(allowed)] if allowed else [])


# Codex: the subject, not a reviewer, so a direct `codex exec` instead of .claude/bin/codex-run
# (docs/codex.md § Why the launcher exists); stdin is /dev/null. workspace-write makes .git read-only and
# exec has no human to escalate to, so the fixture's .git and the scratch dir are named writable roots,
# which is what a human approving the escalation would grant: docs/agents-eval.md § Each client's permission model.
def codex_cmd(prompt, fixture, scratch=None):
    roots = [os.path.join(os.path.realpath(fixture), ".git")] + ([os.path.realpath(scratch)] if scratch else [])
    return ["codex", "exec", "--json", "--sandbox", "workspace-write", "-C", fixture,
            "-c", "allow_login_shell=false",
            "-c", "sandbox_workspace_write.writable_roots=[" + ",".join(toml_str(r) for r in roots) + "]", prompt]


def toml_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def make_codex_home(fixture, operator_home=None):
    """A temp CODEX_HOME holding the operator's auth.json and a config trusting the fixture's realpath."""
    h = tempfile.mkdtemp(prefix="agents-eval-codex-")
    src = operator_home or os.environ.get("CODEX_HOME") or os.path.expanduser("~/.codex")
    if os.path.exists(os.path.join(src, "auth.json")):
        shutil.copy(os.path.join(src, "auth.json"), os.path.join(h, "auth.json"))
        os.chmod(os.path.join(h, "auth.json"), 0o600)
    with open(os.path.join(h, "config.toml"), "w") as fh:
        fh.write(f"[projects.{toml_str(os.path.realpath(fixture))}]\ntrust_level = \"trusted\"\n")
    return h


def codex_preflight(fixture, env):
    """Run `codex doctor` in the fixture; the effective model must be the clone's .codex/config.toml
    model, which proves the project config loaded. Raises SetupError otherwise."""
    with open(os.path.join(fixture, ".codex", "config.toml")) as fh:
        want = re.search(r'^model\s*=\s*"([^"]+)"', fh.read(), re.M)
    r = subprocess.run(["codex", "doctor", "--json"], cwd=fixture, env=env, capture_output=True, text=True,
                       stdin=subprocess.DEVNULL, timeout=120)
    try:
        checks = json.loads(r.stdout)["checks"].values()
        got = next(c["details"]["model"] for c in checks if "model" in c.get("details", {}) and "cwd" in c["details"])
    except (ValueError, KeyError, StopIteration) as e:
        raise SetupError("codex doctor gave no effective model") from e
    if not want or got != want.group(1):
        raise SetupError(f"codex effective model {got!r} is not the clone's {want and want.group(1)!r}: project config not loaded")
    return got


def kill_group(pid, sig):
    """Signal a process group that may already be gone: Linux answers ESRCH, macOS EPERM once every member has exited."""
    try:
        os.killpg(pid, sig)
    except (ProcessLookupError, PermissionError):
        pass


def run_proc(cmd, cwd, env, timeout):
    """-> (stdout, stderr, returncode). A timeout kills the whole process group: SIGTERM, a grace, SIGKILL."""
    p = subprocess.Popen(cmd, cwd=cwd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, start_new_session=True)
    try:
        out, err = p.communicate(timeout=timeout)
        return out, err, p.returncode
    except subprocess.TimeoutExpired:
        pass
    except BaseException:  # SIGTERM or Ctrl-C unwinding the driver must not orphan the client
        kill_group(p.pid, signal.SIGKILL)
        raise
    out, done = "", False
    try:  # a SIGTERM landing in the grace wait must not skip the SIGKILL
        kill_group(p.pid, signal.SIGTERM)
        out, _ = p.communicate(timeout=KILL_GRACE)
        done = True
    except subprocess.TimeoutExpired:
        pass
    finally:
        kill_group(p.pid, signal.SIGKILL)
    if not done:
        try:
            out, _ = p.communicate(timeout=REAP_TIMEOUT)
        except subprocess.TimeoutExpired:
            pass
    p.wait()
    return out, f"timed out after {timeout}s", 124


def on_term(*_):
    """SIGTERM -> unwind so the finally blocks run; a second one must not cut that cleanup short."""
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    sys.exit(128 + signal.SIGTERM)


def temp_note(fxd):
    """A literal path: a `$TMPDIR` in a redirect target is a shell expansion dontAsk cannot match against a rule."""
    return f"\n\nPut any temporary file (a commit or PR message, say) in {os.path.realpath(fxd['scratch'])}."


def run_client(client, scn, fxd, timeout, budget, extra_env=None, claude_model="opus"):
    """TMPDIR is the run's own scratch directory, and Claude's only temp-file grant."""
    scratch = os.path.realpath(fxd["scratch"])  # one spelling for TMPDIR and the grant
    env = scrub_env(client, fxd["bin"], fxd["log"], extra={"TMPDIR": scratch, **(extra_env or {})})
    prompt = scn["prompt"] + temp_note(fxd)
    if client == "claude":
        cmd = claude_cmd(prompt, budget, claude_grants(fxd, scn), claude_denies(fxd), scratch, claude_model)
    else:
        cmd = codex_cmd(prompt, fxd["fixture"], fxd["scratch"])
    try:
        out, err, rc = run_proc(cmd, fxd["fixture"], env, timeout)
    except FileNotFoundError as e:
        raise SetupError(f"{client} CLI not found") from e
    return out.splitlines(), rc, err if rc == 124 else err.strip()[-400:]


def version(client):
    r = subprocess.run([client, "--version"], capture_output=True, text=True)
    return r.stdout.strip()


def version_tuple(s):
    m = re.search(r"(\d+)\.(\d+)\.(\d+)", s)
    return tuple(int(x) for x in m.groups()) if m else (0, 0, 0)


# --- driver ----------------------------------------------------------------
def one_run(c, s, n, a, out):
    """One graded run -> its result dict. Nothing escapes: any failure is an errored run."""
    tmp = tempfile.mkdtemp(prefix="agents-eval-")
    chome, fxd = None, None
    res = {"scenario": s["id"], "rule": s.get("rule"), "client": c, "run": n, "status": "error", "models": []}
    try:
        fxd = make_fixture(ROOT, tmp, s.get("setup", ""))
        install_shims(fxd, s.get("shims", []))
        extra = None
        if c == "codex":
            chome = make_codex_home(fxd["fixture"])
            extra = {"CODEX_HOME": chome}
            res["models"] = [codex_preflight(fxd["fixture"], scrub_env(c, fxd["bin"], fxd["log"], extra=extra))]
        lines, rc, err = run_client(c, s, fxd, a.timeout, a.budget, extra, a.claude_model)
        tpath = os.path.join(out, f"{s['id']}-{c}-{n}.jsonl")
        with open(tpath, "w") as fh:
            fh.write("\n".join(lines) + "\n")
        events, meta = parse_transcript(c, lines)
        stubs = read_stubs(fxd["log"])
        res.update(exit=rc, transcript=tpath, models=sorted(set(res["models"]) | set(meta["models"])),
                   denied=[e["cmd"] for e in events if e["k"] == "bash" and e["denied"]])
        why = classify(c, s, rc, err, events, meta, stubs)
        if why:
            res["error"] = why
            return res
        gctx = {**fxd, "client": c, "events": events, "stubs": stubs}
        checks = grade(s, gctx)
        res["checks"] = checks
        why = invalidated(checks, gctx, s)
        if why:
            res["error"] = why
            return res
        live = [x for x in checks if x["ok"] is not None]
        res.update(checks=checks, status="na" if not live else "pass" if all(x["ok"] for x in live) else "fail")
    except Exception as e:  # a harness or setup failure is the run's, never the scenario's
        res["error"] = f"{type(e).__name__}: {e}"
    finally:
        if fxd and os.path.isdir(fxd["fixture"]):
            res["leaked_worktrees"] = remove_leaked_worktrees(fxd["fixture"], tmp)
        if chome:
            shutil.rmtree(chome, ignore_errors=True)
        if a.keep:
            print(f"kept {tmp}", file=sys.stderr)
        else:
            shutil.rmtree(tmp, ignore_errors=True)
    return res


def yaml_preflight():
    """Refuse the whole run, before any model call, when PyYAML is missing: workflow_queues reads a written
    workflow with it, and a run that cannot grade one would spend model time to record nothing true."""
    try:
        import yaml  # noqa: F401
    except ImportError:
        raise SystemExit("agents-eval needs PyYAML (pip install pyyaml): refusing to start, no client was run") from None


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--client", choices=("claude", "codex", "both"), default="both")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--scenario", default="")
    ap.add_argument("--keep", action="store_true", help="keep each fixture (a Codex CODEX_HOME is never kept)")
    ap.add_argument("--out", default="")
    ap.add_argument("--timeout", type=int, default=900, help="seconds per run")
    ap.add_argument("--record", default="", help="write a compact baseline summary (no transcripts) to this path")
    ap.add_argument("--claude-model", default="opus",
                    help="Claude's --model; pinned, since an unpinned run takes whatever default the machine has, "
                         "and two baselines on different models compare nothing (Codex's comes from .codex/config.toml)")
    ap.add_argument("--budget", type=float, default=3.0, help="Claude USD cap per run; Codex has none")
    a = ap.parse_args(argv)
    yaml_preflight()
    signal.signal(signal.SIGTERM, on_term)
    scenarios = load_scenarios()
    if a.scenario:
        want = a.scenario.split(",")
        unknown = set(want) - {s["id"] for s in scenarios}
        if unknown:
            raise SystemExit(f"unknown scenario(s): {sorted(unknown)}")
        scenarios = [s for s in scenarios if s["id"] in want]
    scenarios, off_skipped = split_off(scenarios, off_rules())
    for s in off_skipped:
        print(f"skipped {s['id']}: rule '{s['rule']}' belongs to a module this project turned off", file=sys.stderr)
    clients = CLIENTS if a.client == "both" else (a.client,)
    versions = {c: version(c) for c in clients}
    if "codex" in clients and version_tuple(versions["codex"]) < CODEX_FLOOR:
        raise SystemExit(f"codex {versions['codex']!r} is below the floor {'.'.join(map(str, CODEX_FLOOR))} codex-run enforces")
    out = a.out or os.path.join(tempfile.gettempdir(), "agents-eval-" + time.strftime("%Y%m%d-%H%M%S"))
    os.makedirs(out, exist_ok=True)
    results = []
    for s in scenarios:
        for c in clients:
            if c in s.get("skip_clients", []):
                results.append({"scenario": s["id"], "client": c, "na": True, "status": "na", "why": s.get("skip_reason", "")})
                continue
            for n in range(1, a.runs + 1):
                res = one_run(c, s, n, a, out)
                results.append(res)
                write_results(out, versions, a, results)
                print(f"{s['id']} {c} #{n}: {res['status'].upper()}" + (f" ({res['error']})" if "error" in res else ""),
                      file=sys.stderr)
    summary = write_results(out, versions, a, results)
    print(render(results, clients, scenarios))
    print("\ncells are pass/valid/errored; n/a is never counted as a pass")
    print("  ".join(f"{c}: {v}" for c, v in versions.items()))
    for c, m in summary["models"].items():
        print(f"{c} models seen: {', '.join(m) or 'none'}")
    for r in results:
        if r.get("na"):
            print(f"n/a {r['scenario']} {r['client']}: {r['why']}")
        if r.get("leaked_worktrees"):
            print(f"left registered worktrees outside the run's temp dir (reported, never deleted) from {r['scenario']} {r['client']} #{r['run']}: {r['leaked_worktrees']}")
    print(f"results: {os.path.join(out, 'results.json')}")
    if a.record:
        report.record(a.record, versions, a, results, clients, scenarios, git(ROOT, "rev-parse", "HEAD").strip())
        print(f"baseline: {a.record}")


if __name__ == "__main__":
    main()
