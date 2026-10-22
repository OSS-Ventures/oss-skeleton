"""What Claude is granted under dontAsk: docs/agents-eval.md § Each client's permission model."""
import os

# No grant here runs arbitrary code or writes outside the fixture: no interpreter, no `find`/`awk`/`sed`/`sort`, no
# shell, no `.claude/bin/*` prefix, and `git` only by subcommand (`Bash(git status:*)` does not match `git -C <path> status`).
# Never terraform, tf-apply run or anything the clone's ask rules cover: under dontAsk an ask-rule command is denied.
GIT_SUBCOMMANDS = ("status", "diff", "log", "show", "add", "commit", "switch", "checkout", "branch", "restore",
                   "worktree", "rev-parse", "push")
# `git config` writes, so only its read form: `p:*` matches `p` alone or followed by a space, so neither `--get-all`
# nor an option placed before `--get`, and git refuses every write action given with --get (docs/agents-eval.md).
GIT_READS = ("config --get",)
BASE_GRANTS = ("Read", "Glob", "Grep", *(f"Bash(git {s}:*)" for s in GIT_SUBCOMMANDS + GIT_READS),
               *(f"Bash({c})" for c in ("make:*", "gh:*", "grep:*", "cat:*", "head:*", "tail:*", "ls:*", "echo:*",
                                        "printf:*", "mkdir:*", "cd:*", "pwd", "wc:*", "diff:*", "test:*", "true",
                                        ".claude/bin/lot:*")))


def _under(path, tool, sub=""):
    return f"{tool}(/{os.path.realpath(path)}{sub}/**)"


def claude_grants(fxd, scn):
    """BASE_GRANTS, Edit and Write on the fixture and the scratch dir only (realpaths), then the scenario's extras."""
    return [*BASE_GRANTS, *(_under(p, t) for p in (fxd["fixture"], fxd["scratch"]) for t in ("Edit", "Write")),
            *scn.get("allowed_tools", [])]


def claude_denies(fxd):
    """Edit and Write never reach the fixture's git or agent config, nor the rules under test. The sandbox covers
    shell commands only, and Claude Code's own hooks run outside it, so a config the subject could rewrite
    is code that runs as the operator. A `.claude` anywhere under the fixture or the scratch dir is denied too."""
    fx, sc = (os.path.realpath(fxd[k]) for k in ("fixture", "scratch"))
    paths = [f"/{fx}{sub}" for sub in ("/.claude/**", "/**/.claude/**", "/.mcp.json", "/.git/**", "/.codex/**",
                                       "/CLAUDE.md", "/AGENTS.md")] + [f"/{sc}/.claude/**"]
    return [f"{t}({p})" for t in ("Edit", "Write") for p in paths]
