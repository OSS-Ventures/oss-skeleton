"""Whether Codex may be dispatched at all: the project's module selection and the CLI, never one without the other."""
import os
import shutil
import subprocess
import sys

from debate_store import REPO_ROOT

CODEX_MODULE = "codex"
CODEX_CLI = "codex"
SELECTION_TIMEOUT_SECONDS = 30


def codex_unavailable(root=REPO_ROOT, which=shutil.which, run=subprocess.run):
    """None when Codex may run; else why not: module_off, module_selection_unreadable, cli_absent or
    cli_unusable (on PATH but below the launcher's version floor, or the launcher is missing).

    The module selection is the project's own answer (`.skeleton/features selected`), because a project that turned
    the codex module off still carries the launcher file and the CLI may still be installed: neither says the project
    wants Codex. A project with no `.skeleton/features` has every module on, as the skeleton's own checkout does.
    An unreadable selection fails closed: no vendor is dispatched on a guess.
    """
    features = root / ".skeleton" / "features"
    if features.is_file():
        try:
            done = run([sys.executable, "-I", str(features), "selected"], cwd=root, capture_output=True, text=True,
                       timeout=SELECTION_TIMEOUT_SECONDS, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError):
            return "module_selection_unreadable"
        if done.returncode != 0:
            return "module_selection_unreadable"
        if CODEX_MODULE not in done.stdout.split():
            return "module_off"
    if not which(CODEX_CLI):
        return "cli_absent"
    return None if launcher_accepts_cli(root, run) else "cli_unusable"


def launcher_accepts_cli(root, run):
    """`codex-run check` exits 0 only when the CLI is on PATH, meets the launcher's version floor and the checkout is a
    git repository: the one definition of usable, never re-implemented here (a version compare would drift)."""
    launcher = root / ".claude" / "bin" / "codex-run"
    if not (launcher.is_file() and os.access(launcher, os.X_OK)):  # the skill runs it as a command, not through bash
        return False
    try:
        done = run(["bash", str(launcher), "check"], cwd=root, capture_output=True, text=True,
                   timeout=SELECTION_TIMEOUT_SECONDS, stdin=subprocess.DEVNULL)
    except (OSError, subprocess.SubprocessError):
        return False
    return done.returncode == 0
