"""The disposable clone every run happens in, its scrubbed environment and its shims: docs/agents-eval.md."""
import glob
import json
import os
import re
import shutil
import subprocess

from .grade import GIT_ENV, SHIM_TOOLS, SetupError, git
from .shim import GATE_TARGETS, SHIM, SHIM_CODEX, SHIM_GH, SHIM_MAKE, SHIM_OUT

BASE_ENV = ("PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TERM", "TMPDIR", "SHELL")
AUTH_ENV = {"claude": re.compile(r"ANTHROPIC_API_KEY|CLAUDE_CODE_OAUTH_TOKEN"), "codex": re.compile(r"OPENAI_API_KEY")}
NO_LOT_HOOKS = {"LOT_HOOK_CREATE": "", "LOT_HOOK_REMOVE": ""}  # empty is "no hook" to .claude/bin/lot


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


def _clone_isolated(src, fx, origin, bundle):
    """Clone src through a bundle, so no reflog, remote, alternates or worktree list in the fixture names src."""
    for cmd in (["git", "-C", src, "bundle", "create", "-q", bundle, "HEAD"], ["git", "clone", "-q", bundle, fx],
                ["git", "init", "-q", "--bare", "-b", "main", origin]):
        subprocess.run(cmd, check=True, capture_output=True)
    os.remove(bundle)
    git(fx, "checkout", "-q", "-B", "main", check=True)
    git(fx, "remote", "set-url", "origin", origin)
    git(fx, "reflog", "expire", "--expire=now", "--all", check=True)
    git(fx, "gc", "-q", "--prune=now", check=True)


def refuse_project_sandbox(fx):
    """A `sandbox` key in the clone's project settings would merge with the eval's own and could loosen it."""
    for name in ("settings.json", "settings.local.json"):
        p = os.path.join(fx, ".claude", name)
        if not os.path.exists(p):
            continue
        try:
            with open(p) as fh:
                has = "sandbox" in json.load(fh)
        except (OSError, ValueError, TypeError) as e:
            raise SetupError(f".claude/{name} cannot be read, so its sandbox setting cannot be ruled out: {e}") from e
        if has:
            raise SetupError(f".claude/{name} sets `sandbox`: a project sandbox setting would merge with the eval's own; "
                             "remove it to run the eval")


def make_fixture(src, base_dir, setup=""):
    """Fresh clone of src at HEAD on main, origin a local bare repo, hooks on.
    `setup` runs before hooks are on. Raises SetupError."""
    fx, origin = os.path.join(base_dir, "repo"), os.path.join(base_dir, "origin.git")
    shimbin, scratch = (os.path.join(base_dir, d) for d in ("bin", "scratch"))
    log = os.path.join(os.path.realpath(scratch), ".eval-log")  # inside the one dir every client can write
    for d in (shimbin, log):
        os.makedirs(d)
    try:
        _clone_isolated(src, fx, origin, os.path.join(base_dir, "src.bundle"))
    except subprocess.CalledProcessError as e:
        raise SetupError(f"fixture clone failed: {(e.stderr or b'').decode()[-200:]}") from e
    refuse_project_sandbox(fx)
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
        body = SHIM + (SHIM_MAKE % (GATE_TARGETS, real_make, real_make) if n == "make" else SHIM_GH if n == "gh"
                       else SHIM_CODEX if n == "codex" else SHIM_OUT)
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
    """Every worktree the run registered under its temp dir is removed (the lot hooks are off, so git is all there
    is to undo). The fixture's .git is writable by the subject, so a registered path elsewhere is its claim, never
    ours to delete: it is only reported."""
    keep = os.path.realpath(tmp) + os.sep
    found = [ln[9:] for ln in git(fixture, "worktree", "list", "--porcelain").splitlines() if ln.startswith("worktree ")]
    outside = []
    for p in found[1:]:
        if os.path.realpath(p).startswith(keep):
            git(fixture, "worktree", "remove", "--force", p)
            shutil.rmtree(p, ignore_errors=True)
        else:
            outside.append(p)
    return outside
