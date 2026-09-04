#!/bin/bash
# Self-check for the agent-loop workflows.
# Run: bash .github/workflows/agent-workflows.test.sh
#
# This suite is the reason to trust the workflow's claims in a copy of this
# template that nobody has read. An earlier version was 28 presence-of-string
# checks, and an adversarial pass mutated the workflow six ways — moving the
# model credential to workflow-level `env:`, moving the `if:` guards off the job
# that runs the model, replacing the write-boundary step with an `echo`, adding
# `git push origin HEAD:main` beside the legitimate push, deleting the
# workflow-level `permissions`, and moving the boundary AFTER the push — and got
# 28/28 on every one. A false green here is worse than no suite.
#
# So the assertions below are structural: credentials are computed per job from
# workflow + job + step scope, `if:` is resolved on the specific job that carries
# a credential, and step ORDER is checked. What cannot be asserted from YAML —
# whether the boundary step actually refuses anything — is not asserted from
# YAML: the boundary is a script, and .github/agent-write-boundary.test.sh tests
# its behaviour directly.

set -uo pipefail
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)

python3 - "$ROOT" <<'PY'
import sys, pathlib, re, shlex

try:
    import yaml
except ImportError:
    sys.exit("agent-workflows.test.sh needs PyYAML (pip install pyyaml); "
             "refusing to report green with no checks run")

ROOT = pathlib.Path(sys.argv[1])
IMPLEMENT = ROOT / ".github/workflows/agent-implement.yml"
BOUNDARY = ROOT / ".github/agent-write-boundary"

CREDENTIALS = ("anthropic_api_key", "claude_code_oauth_token",
               "ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN",
               "OPENAI_API_KEY", "OPENROUTER_API_KEY")
UNTRUSTED = ("github.event.issue.title", "github.event.issue.body",
             "github.event.comment.body")

passed = failed = 0

def check(ok, label):
    global passed, failed
    if ok:
        print("  ok   %s" % label); passed += 1
    else:
        print("  FAIL %s" % label); failed += 1

def steps(job):
    return job.get("steps") or []

def logical_lines(run):
    """Backslash continuations joined, so a push split across lines is seen."""
    return run.replace("\\\n", " ").splitlines()

def scope_text(wf, job, step=None):
    """Everything in scope for a step: workflow env, job env, and the step.

    The mutation that beat the old suite put the credential in workflow-level
    `env:`, which a per-step dump never sees."""
    parts = [yaml.safe_dump(wf.get("env") or {}),
             yaml.safe_dump(job.get("env") or {})]
    if step is not None:
        parts.append(yaml.safe_dump(step))
    else:
        parts.append(yaml.safe_dump(steps(job)))
    return "\n".join(parts)

print("agent-implement.yml")

if not IMPLEMENT.exists():
    check(False, "the workflow exists")
    print("\n  %d passed, %d failed" % (passed, failed)); sys.exit(1)

raw = IMPLEMENT.read_text()
wf = yaml.safe_load(raw)
# YAML 1.1 resolves a bare `on` to the boolean True, so reading only "on" finds
# nothing and every trigger assertion passes vacuously.
triggers = wf.get("on", wf.get(True))
jobs = wf.get("jobs") or {}

# --- trigger ---------------------------------------------------------------
check(isinstance(triggers, dict) and set(triggers) == {"issues"},
      "triggers on `issues` only")
check(isinstance(triggers, dict)
      and (triggers.get("issues") or {}).get("types") == ["labeled"],
      "the issues trigger is `types: [labeled]`")

# --- deny by default -------------------------------------------------------
# Deleting this line was invisible to the old suite.
check(wf.get("permissions") == {},
      "the workflow declares `permissions: {}` at the top")

# --- who carries a credential, computed across all three scopes ------------
cred_jobs = {n: j for n, j in jobs.items()
             if any(c in scope_text(wf, j) for c in CREDENTIALS)}
check(len(cred_jobs) == 1, "exactly one job carries a model credential")

for name, job in cred_jobs.items():
    perms = job.get("permissions") or {}
    check(perms.get("contents") == "read",
          "job `%s` declares contents: read" % name)
    check(not any(v == "write" for v in perms.values()),
          "job `%s` declares no write permission" % name)
    check(any("github_token" in (s.get("with") or {}) for s in steps(job)),
          "job `%s` passes an explicit github_token" % name)
    # Resolved on THIS job, not joined across every job in the file: the old
    # suite passed when both guards sat on a decorative third job and the
    # model-bearing one was left ungated.
    cond = " ".join(str(job.get("if", "")).split())
    check("github.event.label.name == 'agent:go'" in cond,
          "job `%s` is gated on the `agent:go` label" % name)
    check("github.event.issue.user.type == 'User'" in cond,
          "job `%s` is gated on a human-authored issue" % name)
    # `x == 'agent:go' || true` contains the equality and means nothing.
    check("github.event.sender.type == 'User'" in cond,
          "job `%s` is gated on a human applying the label" % name)
    check("||" not in cond,
          "job `%s` has no disjunction in its authorisation guard" % name)

# --- the job that can write ------------------------------------------------
write_jobs = {n: j for n, j in jobs.items()
              if (j.get("permissions") or {}).get("contents") == "write"}
check(len(write_jobs) >= 1, "at least one job may write contents")

for name, job in write_jobs.items():
    check(not any(c in scope_text(wf, job) for c in CREDENTIALS),
          "write job `%s` carries no model credential, in any scope" % name)
    check(bool(job.get("needs")), "write job `%s` runs after the agent job" % name)

    runs = [(i, s.get("run", "")) for i, s in enumerate(steps(job)) if s.get("run")]

    # Pushes are PARSED, not matched. Substring tests passed on
    # `git push origin HEAD:refs/heads/agent/x HEAD:refs/heads/master`, on
    # `git push -f`, on `git push --mirror origin # refs/heads/agent/`, and on
    # `git -c protocol.version=2 push origin HEAD:main`, because `\bgit push\b`
    # requires adjacency. Enumerating "ways to move a ref" loses the same way
    # the denylist of protected paths lost.
    pushes = []
    for _, r in runs:
        for line in logical_lines(r):
            try:
                toks = shlex.split(line, comments=True)
            except ValueError:
                # A security assertion that cannot parse a line must fail, not
                # skip it: `git push origin \\` across a continuation raised
                # ValueError and became invisible to every check below.
                check(False, "a `run:` line in `%s` could not be lexed" % name)
                continue
            if toks and toks[0] == "git" and "push" in toks:
                pushes.append((line.strip(), toks))
    check(bool(pushes), "write job `%s` pushes something" % name)
    for line, toks in pushes:
        after = toks[toks.index("push") + 1:]
        check(not any(t.startswith("-") for t in after),
              "no flags on the push in `%s` (%s)" % (name, line[:48]))
        check(len(after) >= 2,
              "the push in `%s` names a remote and a refspec" % name)
        # EVERY positional after the remote, not only the ones containing a
        # colon: a bare `main` is a refspec too, and it updates that branch.
        for spec in after[1:]:
            check(":" in spec,
                  "refspec `%s` in `%s` is explicit, not bare" % (spec, name))
            dest = spec.rpartition(":")[2]
            check(dest.startswith("refs/heads/agent/"),
                  "every refspec destination in `%s` is under refs/heads/agent/ (%s)" % (name, dest))

    # A ref moves through the API just as well as through push.
    joined = "\n".join(r for _, r in runs)
    check(not re.search(r"gh api[^\n]*git/refs", joined),
          "write job `%s` does not touch the refs API" % name)

    # The patch is applied to a throwaway index and never to the worktree: that
    # is what stops the agent's own patch replacing the boundary script before
    # the boundary runs, and what makes the checked tree the pushed tree.
    for line in joined.splitlines():
        if re.search(r"git .*\bapply\b", line):
            check("--cached" in line and "--index" not in line,
                  "every `git apply` in `%s` is --cached and not --index (%s)"
                  % (name, line.strip()[:40]))
    check("--no-renames" in joined,
          "the path enumeration in `%s` uses --no-renames" % name)

    # The boundary is a script with its own tests, not an inline grep and not a
    # step that merely mentions the paths: the old assertion was satisfied by
    # `run: echo "TODO Makefile .github/ ..."`.
    # The boundary invocation is PARSED, not matched. Five single-edit mutations
    # passed a substring test: running `.agent/agent-write-boundary` (a script
    # the agent itself writes) or `.agent/agent-allowed-paths` (an allowlist it
    # writes), pathspec-limiting the enumeration with `-- src tests`, filtering
    # it through `grep -zv`, and swapping the throwaway index for
    # `apply --index` plus `checkout-index`. The first two are arbitrary code
    # execution in the job holding the write token.
    boundary_idx = [i for i, r in runs if "agent-write-boundary" in r]
    check(bool(boundary_idx),
          "write job `%s` invokes .github/agent-write-boundary" % name)
    for i in boundary_idx:
        pipe = [l for l in logical_lines(dict(runs)[i])
                if "agent-write-boundary" in l]
        for line in pipe:
            stages = [shlex.split(x) for x in line.split("|")]
            check(len(stages) == 2,
                  "the boundary pipeline in `%s` has no stage between the "
                  "enumeration and the guard" % name)
            if len(stages) != 2:
                continue
            enum, guard = stages
            check(enum[:2] == ["git", "diff-index"],
                  "the enumeration in `%s` is `git diff-index`" % name)
            for flag in ("--cached", "-z", "--no-renames", "--name-only"):
                check(flag in enum,
                      "the enumeration in `%s` passes %s" % (name, flag))
            check(enum[-1] == "HEAD",
                  "nothing follows HEAD in `%s` — a pathspec would hide paths "
                  "from the guard" % name)
            check(".github/agent-write-boundary" in guard,
                  "the guard run in `%s` is the repo copy, not one from the "
                  "patch" % name)
            check(".github/agent-allowed-paths" in guard,
                  "the allowlist in `%s` is the repo copy" % name)
            check(not any(t.startswith(".agent") for t in guard),
                  "nothing in the guard invocation in `%s` comes from .agent/" % name)
    joined_runs = "\n".join(r for _, r in runs)
    check("checkout-index" not in joined_runs,
          "write job `%s` never writes the patch into the worktree" % name)
    for i in boundary_idx:
        st = steps(job)[i]
        check("if" not in st, "the boundary step in `%s` is unconditional" % name)
        check(not st.get("continue-on-error"),
              "the boundary step in `%s` cannot be ignored" % name)
        check("|| true" not in st.get("run", ""),
              "the boundary step in `%s` does not swallow its own exit code" % name)
    push_idx = [i for i, r in runs if re.search(r"\bgit push\b", r)]
    if boundary_idx and push_idx:
        check(min(boundary_idx) < min(push_idx),
              "the boundary runs BEFORE the push in `%s`" % name)

check(BOUNDARY.exists() and BOUNDARY.stat().st_mode & 0o111,
      "the write boundary exists and is executable")

# EVERY job, not just the ones that can write.
for name, job in jobs.items():
    for step in steps(job):
        r = step.get("run", "")
        check(not any(u in r for u in UNTRUSTED),
              "no untrusted issue text in a `run:` in job `%s`" % name)

# Reporting holds issues: write, so it must hold nothing else — no checkout, no
# project code, no model credential.
report_jobs = {n: j for n, j in jobs.items()
               if (j.get("permissions") or {}).get("issues") == "write"}
check(len(report_jobs) == 1, "exactly one job may write issues")
for name, job in report_jobs.items():
    check((job.get("permissions") or {}).get("contents") is None,
          "job `%s` cannot write or read contents" % name)
    check(not any("uses" in s for s in steps(job)),
          "job `%s` runs no action" % name)
    check(not any(c in scope_text(wf, job) for c in CREDENTIALS),
          "job `%s` carries no model credential" % name)

# --- bypasses --------------------------------------------------------------
# Read from parsed inputs rather than the file text, so a comment explaining why
# these are absent does not fail the suite.
all_with = [s.get("with") or {} for j in jobs.values() for s in steps(j)]
for bypass in ("allowed_bots", "allowed_non_write_users"):
    check(not any(bypass in w for w in all_with), "`%s` is not passed" % bypass)

# --- supply chain ----------------------------------------------------------
# A reusable-workflow call has no `steps`, so it escapes every check above.
check(not any("uses" in j for j in jobs.values()),
      "no job delegates to a reusable workflow")
check("secrets: inherit" not in raw, "no job inherits secrets wholesale")

uses = [s["uses"] for j in jobs.values() for s in steps(j) if "uses" in s]
check(bool(uses), "the workflow uses at least one action")
for ref in uses:
    sha = ref.rpartition("@")[2]
    check(len(sha) == 40 and all(c in "0123456789abcdef" for c in sha),
          "`%s` is pinned to a commit SHA" % ref)

# --- cost ------------------------------------------------------------------
turns = [w for j in jobs.values() for s in steps(j)
         for w in [str((s.get("with") or {}).get("claude_args", ""))]
         if "--max-turns" in w]
check(bool(turns), "`--max-turns` is set")
for w in turns:
    after = w.split("--max-turns", 1)[1].split()
    check(bool(after) and after[0].isdigit(), "`--max-turns` value is numeric")
check(all("timeout-minutes" in j for j in jobs.values()),
      "every job declares a timeout")

print("\n  %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
