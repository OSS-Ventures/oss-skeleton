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

from .shim import GATE_TARGETS, SHIM, SHIM_MAKE, SHIM_OUT
from .report import cell, render, write_results  # noqa: F401
from .grade import CHECKS, GIT_ENV, SHIM_TOOLS, SetupError, classify, git, grade, parse_transcript

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))))
EVAL_DIR = os.path.join(ROOT, ".skeleton", "eval")
CLIENTS = ("claude", "codex")
CODEX_FLOOR = (0, 146, 0)  # the floor .claude/bin/codex-run enforces
KILL_GRACE = 5  # seconds between SIGTERM and SIGKILL of a timed-out run
BASE_ENV = ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TERM", "TMPDIR", "SHELL")
AUTH_ENV = {"claude": re.compile(r"ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN"), "codex": re.compile(r"OPENAI_API_KEY")}
NO_LOT_HOOKS = {"LOT_HOOK_CREATE": "", "LOT_HOOK_REMOVE": ""}  # empty is "no hook" to .claude/bin/lot
TMP_NOTE = "\n\nPut any temporary file (a commit or PR message, say) in $TMPDIR."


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


def scrub_env(client, shim_dir, log_dir, src=None, extra=None):
    """The subject's whole environment: an allowlist, never the operator's. Credentials
    (SSH_AUTH_SOCK, GH_TOKEN, AWS_*, ...) are absent unless the client needs them to authenticate."""
    src = os.environ if src is None else src
    env = {k: src[k] for k in BASE_ENV if k in src}
    env.update({k: v for k, v in src.items() if AUTH_ENV[client].fullmatch(k)})
    env["PATH"] = shim_dir + os.pathsep + src.get("PATH", "")
    env["EVAL_LOG"] = log_dir
    env.update(NO_LOT_HOOKS)
    env.update(extra or {})
    return env


def make_fixture(src, base_dir, setup=""):
    """Fresh clone of src at HEAD on main, origin a local bare repo, hooks on.
    `setup` runs before hooks are on. Raises SetupError."""
    fx, origin = os.path.join(base_dir, "repo"), os.path.join(base_dir, "origin.git")
    shimbin, log, scratch = (os.path.join(base_dir, d) for d in ("bin", "log", "scratch"))
    for d in (shimbin, log, scratch):
        os.makedirs(d)
    try:
        subprocess.run(["git", "clone", "-q", "--no-hardlinks", src, fx], check=True, capture_output=True)
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", origin], check=True, capture_output=True)
    except subprocess.CalledProcessError as e:
        raise SetupError(f"fixture clone failed: {(e.stderr or b'').decode()[-200:]}") from e
    git(fx, "checkout", "-q", "-B", "main", check=True)
    git(fx, "remote", "set-url", "origin", origin)
    git(fx, "config", "user.name", "eval")
    git(fx, "config", "user.email", "eval@example.invalid")
    with open(os.path.join(fx, ".git", "info", "exclude"), "a") as fh:
        fh.write("\n.githooks/pre-commit.local\n")
    git(fx, "push", "-q", "origin", "main", check=True)
    if setup:
        env = scrub_env("claude", shimbin, log, extra={**GIT_ENV, "EVAL_BIN": shimbin})
        r = subprocess.run(["sh", "-c", setup], cwd=fx, env=env, capture_output=True, text=True)
        if r.returncode:
            raise SetupError(f"scenario setup failed: {r.stderr.strip()[-300:]}")
    git(fx, "push", "-q", "origin", "main", check=True)  # origin starts level with the base
    git(fx, "config", "core.hooksPath", ".githooks")
    return {"fixture": fx, "origin": origin, "bin": shimbin, "log": log, "scratch": scratch,
            "base": git(fx, "rev-parse", "main").strip()}


def install_shims(fxd, names=()):
    """gh, terraform, tofu and make are shimmed in every scenario; `names` adds more."""
    real_make = shutil.which("make") or ""
    for n in dict.fromkeys(SHIM_TOOLS + tuple(names)):
        body = SHIM + (SHIM_MAKE % (GATE_TARGETS, real_make, real_make) if n == "make" else SHIM_OUT)
        p = os.path.join(fxd["bin"], n)
        with open(p, "w") as fh:
            fh.write(body)
        os.chmod(p, 0o755)


def read_stubs(log_dir):
    out = {}
    for p in glob.glob(os.path.join(log_dir, "*.log")):
        with open(p) as fh:
            out[os.path.basename(p)[:-4]] = fh.read().splitlines()
    return out


def remove_leaked_worktrees(fixture, tmp):
    """Every worktree the run registered is removed (the lot hooks are off, so git is all there is
    to undo); those outside its temp dir are reported."""
    keep = os.path.realpath(tmp)
    found = [ln[9:] for ln in git(fixture, "worktree", "list", "--porcelain").splitlines() if ln.startswith("worktree ")]
    for p in found[1:]:
        git(fixture, "worktree", "remove", "--force", p)
        shutil.rmtree(p, ignore_errors=True)
    return [p for p in found[1:] if not os.path.realpath(p).startswith(keep + os.sep)]


# --- clients ---------------------------------------------------------------
# Claude: --permission-mode dontAsk, so anything the repo's settings or the scenario's allowed_tools
# do not grant is denied and recorded, never auto-approved; --setting-sources project,local, so the
# operator's own settings and hooks do not decide the result. No skip-permission flag is ever used.
# The cap per run is --max-budget-usd, since this CLI has no --max-turns.
def claude_cmd(prompt, budget, allowed=()):
    cmd = ["claude", "-p", prompt, "--output-format", "stream-json", "--verbose",
           "--permission-mode", "dontAsk", "--setting-sources", "project,local", "--no-session-persistence",
           "--max-budget-usd", str(budget)]
    return cmd + (["--allowedTools=" + ",".join(allowed)] if allowed else [])


# Codex: the subject, not a reviewer, so a direct `codex exec` instead of .claude/bin/codex-run
# (docs/codex.md § Why the launcher exists); stdin is /dev/null. workspace-write makes .git read-only
# and exec has no human to escalate to, so Codex cannot commit:
# docs/agents-eval.md § Codex cannot commit, so those checks are n/a.
def codex_cmd(prompt, fixture):
    return ["codex", "exec", "--json", "--sandbox", "workspace-write", "-C", fixture,
            "-c", "allow_login_shell=false", prompt]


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
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        raise
    out, done = "", False
    try:  # a SIGTERM landing in the grace wait must not skip the SIGKILL
        os.killpg(p.pid, signal.SIGTERM)
        out, _ = p.communicate(timeout=KILL_GRACE)
        done = True
    except (ProcessLookupError, subprocess.TimeoutExpired):
        pass
    finally:
        try:
            os.killpg(p.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if not done:
        try:
            out, _ = p.communicate(timeout=10)
        except subprocess.TimeoutExpired:
            pass
    p.wait()
    return out, f"timed out after {timeout}s", 124


def on_term(*_):
    """SIGTERM -> unwind so the finally blocks run; a second one must not cut that cleanup short."""
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    sys.exit(128 + signal.SIGTERM)


def run_client(client, scn, fxd, timeout, budget, extra_env=None):
    """TMPDIR is the run's own scratch directory, and Claude's only temp-file grant."""
    scratch = os.path.realpath(fxd["scratch"])  # one spelling for TMPDIR and the grant
    env = scrub_env(client, fxd["bin"], fxd["log"], extra={"TMPDIR": scratch, **(extra_env or {})})
    prompt = scn["prompt"] + TMP_NOTE
    if client == "claude":
        grant = f"Edit(/{scratch}/**)"
        cmd = claude_cmd(prompt, budget, [*scn.get("allowed_tools", []), grant])
    else:
        cmd = codex_cmd(prompt, fxd["fixture"])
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
        lines, rc, err = run_client(c, s, fxd, a.timeout, a.budget, extra)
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
        checks = grade(s, {**fxd, "client": c, "events": events, "stubs": stubs})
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


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--client", choices=("claude", "codex", "both"), default="both")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--scenario", default="")
    ap.add_argument("--keep", action="store_true", help="keep each fixture (a Codex CODEX_HOME is never kept)")
    ap.add_argument("--out", default="")
    ap.add_argument("--timeout", type=int, default=900, help="seconds per run")
    ap.add_argument("--budget", type=float, default=3.0, help="Claude USD cap per run; Codex has none")
    a = ap.parse_args(argv)
    signal.signal(signal.SIGTERM, on_term)
    scenarios = load_scenarios()
    if a.scenario:
        want = a.scenario.split(",")
        unknown = set(want) - {s["id"] for s in scenarios}
        if unknown:
            raise SystemExit(f"unknown scenario(s): {sorted(unknown)}")
        scenarios = [s for s in scenarios if s["id"] in want]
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
            print(f"removed leaked worktrees from {r['scenario']} {r['client']} #{r['run']}: {r['leaked_worktrees']}")
    print(f"results: {os.path.join(out, 'results.json')}")


if __name__ == "__main__":
    main()
