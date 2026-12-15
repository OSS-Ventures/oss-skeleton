"""Whether Codex may be dispatched at all: the project's module selection and the CLI, never one without the other."""
import shutil
import subprocess
import sys

from debate_store import REPO_ROOT

CODEX_MODULE = "codex"
CODEX_CLI = "codex"
SELECTION_TIMEOUT_SECONDS = 30


def codex_unavailable(root=REPO_ROOT, which=shutil.which, run=subprocess.run):
    """None when Codex may run; else why not: module_off, module_selection_unreadable or cli_absent.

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
    return None if which(CODEX_CLI) else "cli_absent"
