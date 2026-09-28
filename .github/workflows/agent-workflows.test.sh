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
import sys, pathlib, posixpath, re, shlex

try:
    import yaml
except ImportError:
    sys.exit("agent-workflows.test.sh needs PyYAML (pip install pyyaml); "
             "refusing to report green with no checks run")

ROOT = pathlib.Path(sys.argv[1])
IMPLEMENT = ROOT / ".github/workflows/agent-implement.yml"
WARMUP = ROOT / ".github/workflows/agent-warmup.yml"
BOUNDARY = ROOT / ".github/agent-write-boundary"

# The four subscription slots. The substring match below would already find
# `_2`…`_4` through `CLAUDE_CODE_OAUTH_TOKEN`; they are listed because this
# tuple is ALSO the set of secrets a credential-shaped key may be set from.
OAUTH_SLOTS = ("CLAUDE_CODE_OAUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN_2",
               "CLAUDE_CODE_OAUTH_TOKEN_3", "CLAUDE_CODE_OAUTH_TOKEN_4")
CREDENTIALS = ("anthropic_api_key", "claude_code_oauth_token",
               "ANTHROPIC_API_KEY") + OAUTH_SLOTS + (
               "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_BASE_URL",
               "OPENAI_API_KEY", "OPENROUTER_API_KEY")
# The ONE dynamic secret reference allowed anywhere: the model's OAuth input,
# indexed by the slot the picker chose. A dynamic lookup can name any secret
# the repository holds, so every other form — another key, another prefix,
# another index — is refused by `dynamic_secrets_are_the_one_allowed_form`.
DYNAMIC_KEY = "claude_code_oauth_token"
DYNAMIC_OAUTH = ("${{ secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', "
                 "steps.pick.outputs.slot)] }}")
DYNAMIC_SECRET = re.compile(r"secrets\s*\[|toJSON\(\s*secrets\s*\)|secrets\.\*", re.I)
# What the picker reads, slot by slot. Compared as a whole mapping so a slot
# fed another slot's secret is as visible as a slot fed an arbitrary one.
PICK_ENV = {"SLOT%d_TOKEN" % n: "${{ secrets.%s }}" % s
            for n, s in enumerate(OAUTH_SLOTS, 1)}
PICK_RUN = "bash .github/agent-pick-token"
WARMUP_RUN = "bash .github/agent-pick-token --probe-only"
# Wrappers and shell indirection are REFUSED in the write job rather than
# resolved through. Resolving is what .claude/hooks/dangerous-actions-blocker.sh
# has to do, because it judges commands a human typed; this suite judges a file
# under review, whose commands can simply be required to be written plainly.
# Wrappers and indirection were once enumerated here, in two constants that
# nothing read any more: CMD_ALLOWED subsumes both, and strictly — `env git
# push`, `G=git; $G push`, `` `git push` `` and `/usr/bin/git push` are all
# refused because the command word is not in the allowlist, without any of them
# being named. Twenty lines of comment describing a mechanism that is not wired
# up is what a maintainer edits when the real check is elsewhere.
SHELLS = ("sh", "bash", "zsh", "dash", "ksh")
# Anything token-shaped like a credential. The identity check below applies to
# all of them, not only to the action input `github_token`: fixing that one
# input left `GH_TOKEN: ${{ secrets.AGENT_PAT }}` on the step that runs
# `gh pr create`, which is the same defect one key away.
TOKEN_KEY = re.compile(r"(TOKEN|KEY|SECRET|PASSWORD|CREDENTIAL)$", re.I)
# What the write job legitimately needs from `gh`, as an allowlist. A denylist
# here has to stay complete for ever against everything `contents: write`
# grants — the Contents API, the merges API, tags, releases, GraphQL — which is
# the argument .github/agent-write-boundary makes against denylists in this same
# branch. Verified passing before this existed: `gh pr merge --squash --admin`,
# `gh pr merge --auto`, `gh pr review --approve`, `gh api --method PUT
# repos/.../contents/x -f branch=main`, and `gh api graphql` with a createRef
# mutation.
GH_ALLOWED = (("pr", "list"), ("pr", "create"))
# The same allowlist, for git. Only `push` was ever checked, and the comment
# above the push parser already named why that loses — "enumerating ways to
# move a ref loses the same way the denylist of protected paths lost" — while
# the code below it enumerated exactly one. `git send-pack
# "$(git remote get-url origin)" HEAD:refs/heads/main` scored 142/0 — and it
# moves the ref, verified on git 2.50.1 against a scratch bare repo; the
# nickname form `send-pack origin` does NOT, which is why the URL is spelled
# out here. `git rm --cached -r .github` after the boundary read scored 142/0
# too, while deleting the CI gate from the tree about to be pushed. A closed subcommand set also makes the
# index-ordering check below finite: of these seven, only `apply` and
# `read-tree` write an index, so a writer the regex misses cannot get in.
GIT_ALLOWED = {"apply", "commit-tree", "diff-index", "hash-object",
               "push", "read-tree", "write-tree"}
# git's own options, before the subcommand. `git -c user.name=x push` has its
# subcommand in position 3, and reading position 1 finds `user.name=x`.
GIT_OPTS_WITH_VALUE = {"-c", "-C", "--git-dir", "--work-tree", "--namespace",
                       "--exec-path", "--config-env"}

def git_subcommand(segment):
    """The subcommand of a git segment, skipping global options and values."""
    i = 1
    while i < len(segment):
        tok = segment[i]
        if tok in GIT_OPTS_WITH_VALUE:
            i += 2
        elif tok.startswith("-"):
            i += 1
        else:
            return tok
    return ""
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

# --- reading a `run:` block as commands, not as text -----------------------
# Three mutations got past text matching, and they are one shape: the command
# word is not the literal string the pattern looked for. `G=git; $G push origin
# HEAD:refs/heads/main` and `G=gh; "$G" pr merge` hide it behind a variable;
# `g"h" pr merge` hides it behind a quote. So the write job is read as commands:
# lexed, split on the shell operators, and the command WORD of each segment
# allowlisted. shlex normalises `g"h"` to `gh` for free, and a variable is a
# word no allowlist contains.
OPERATORS = (";", "&&", "||", "|", "&", ";;")
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*=")
# What the write job legitimately runs. Shell keywords are here because a
# `run:` block is a script, not a command line.
CMD_ALLOWED = {
    "git", "gh", "bash", "echo", "printf", "export", "rm", "mkdir", "test",
    "exit", "true", "false", "set",
    "if", "then", "elif", "else", "fi", "for", "while", "do", "done",
    "case", "esac", "{", "}", "[", "[[",
}
GUARD_COMMAND = ["bash", ".github/agent-write-boundary", ".github/agent-allowed-paths"]

def artifact_path(token):
    """Keep provenance through ./, ../, absolute paths and option=value forms."""
    value = token.split("=", 1)[-1]
    normalized = posixpath.normpath(value)
    if ".agent" in value.split("/") or ".agent" in normalized.split("/"):
        return normalized
    return None

def substitutions(line):
    """Extract live $(...) recursively; reject unsupported executable syntax.

    This is a deliberately small shell subset, not a Bash parser. Process
    substitution and backticks fail closed; quoted examples are just data.
    Each substitution has its own quoting context, including inside double
    quotes. A single-quoted $(...) must never become a command here.
    """
    def scan(i, closing=False):
        out, inner, quote = [], [], None
        while i < len(line):
            c = line[i]
            if c == "\\" and quote != "'":
                out.append(line[i:i + 2]); i += 2; continue
            if quote == "'":
                if c == quote:
                    quote = None
                out.append(c); i += 1; continue
            if line.startswith("$(", i):
                base, nested, i = scan(i + 2, closing=True)
                inner.extend([base] + nested); out.append("SUBSTITUTION")
                continue
            if c == "`" or (not quote and line[i:i + 2] in ("<(", ">(")):
                raise ValueError("unsupported shell substitution")
            if c in "\"'":
                if not quote:
                    quote = c
                elif c == quote:
                    quote = None
            elif not quote and c == "#" and (i == 0 or line[i - 1].isspace()):
                out.append(line[i:]); i = len(line); break
            elif not quote and c == ")":
                if closing:
                    return "".join(out), inner, i + 1
                raise ValueError("unmatched closing parenthesis")
            elif not quote and c == "(":
                raise ValueError("unsupported shell grouping")
            out.append(c); i += 1
        if closing or quote:
            raise ValueError("unterminated shell expression")
        return "".join(out), inner, i

    base, inner, _ = scan(0)
    return base, inner

def command_words(line):
    """Every command word in one logical line, or None if it cannot be lexed.
    A segment that is only assignments has no command word and yields nothing."""
    try:
        base, inners = substitutions(line)
    except ValueError:
        return None
    words = []
    for text in [base] + inners:
        try:
            toks = shlex.split(text, comments=True)
        except ValueError:
            return None
        segment = []
        for tok in toks + [";"]:
            if tok in OPERATORS:
                while segment and ASSIGNMENT.match(segment[0]):
                    if artifact_path(segment[0]):
                        return None
                    segment.pop(0)
                if segment:
                    words.append((segment[0], segment))
                segment = []
                continue
            segment.append(tok)
    return words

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

def norm(value):
    return " ".join(str(value).split())

def credential_jobs(wf):
    return {n: j for n, j in (wf.get("jobs") or {}).items()
            if any(c in scope_text(wf, j) for c in CREDENTIALS)}

def strings(node, path=()):
    """Every string in a parsed workflow, with the key path that reaches it."""
    if isinstance(node, dict):
        for k, v in node.items():
            yield from strings(v, path + (k,))
    elif isinstance(node, list):
        for i, v in enumerate(node):
            yield from strings(v, path + (i,))
    elif isinstance(node, str):
        yield path, node

def generic_checks(label, wf, raw):
    """What every agent workflow owes, whichever lane it is. Applied to each
    file, so a second workflow cannot be the place the first one's rules
    quietly stop holding."""
    jobs = wf.get("jobs") or {}

    # --- deny by default ---------------------------------------------------
    # Deleting this line was invisible to the old suite.
    check(wf.get("permissions") == {},
          "%s declares `permissions: {}` at the top" % label)

    # The execution environment itself, for EVERY job. A `container:` or a
    # `services:` image supplies git, gh and bash, so it is arbitrary code in a
    # job holding a credential; `defaults: run: shell: python` makes every
    # shell-text assertion in this file meaningless while changing nothing they
    # can see. All three scored green.
    for name, job in jobs.items():
        check("container" not in job,
              "job `%s` runs on the runner, not in a supplied container" % name)
        check("services" not in job,
              "job `%s` starts no service containers" % name)
        shell = ((job.get("defaults") or {}).get("run") or {}).get("shell")
        check(shell in (None, "bash", "sh"),
              "job `%s` defaults to a shell this suite can read (%s)" % (name, shell))
        for st in steps(job):
            sh = st.get("shell")
            check(sh in (None, "bash", "sh"),
                  "a step in `%s` uses a shell this suite can read (%s)" % (name, sh))
        # Every credential-shaped value in scope, not just the action input.
        env = {}
        for scope in (wf, job):
            env.update(scope.get("env") or {})
        for st in steps(job):
            merged = dict(env); merged.update(st.get("env") or {})
            merged.update({k: v for k, v in (st.get("with") or {}).items()})
            for k, v in merged.items():
                if not TOKEN_KEY.search(str(k)):
                    continue
                v = norm(v)
                static = v in ("${{ secrets.GITHUB_TOKEN }}",) + tuple(
                    "${{ secrets.%s }}" % c for c in CREDENTIALS)
                dynamic = k == DYNAMIC_KEY and v == DYNAMIC_OAUTH
                check(static or dynamic,
                      "`%s` sets %s from a known secret, not an arbitrary one (%s)"
                      % (name, k, v[:40]))

    # A dynamic lookup is refused everywhere but the one place it is needed,
    # whatever the key is called — the identity check above only reads keys
    # that look like credentials, and `FOO: ${{ secrets[...] }}` does not.
    for path, value in strings(wf):
        if DYNAMIC_SECRET.search(value):
            where = ".".join(str(p) for p in path)
            check(len(path) >= 2 and path[-2] == "with" and path[-1] == DYNAMIC_KEY
                  and norm(value) == DYNAMIC_OAUTH,
                  "%s: the only dynamic secret reference is the model's OAuth "
                  "slot lookup (%s)" % (label, where[:60]))

    # A credential-bearing job runs third-party code (the toolchain, the model,
    # or curl against the model API); checkout's default writes the job token
    # into .git/config, where anything that job runs can read it.
    for name, job in credential_jobs(wf).items():
        for st in steps(job):
            if "actions/checkout" in str(st.get("uses") or ""):
                check((st.get("with") or {}).get("persist-credentials") is False,
                      "the checkout in credential-bearing job `%s` sets "
                      "persist-credentials: false" % name)

    # --- supply chain ------------------------------------------------------
    # A reusable-workflow call has no `steps`, so it escapes every check above.
    check(not any("uses" in j for j in jobs.values()),
          "%s: no job delegates to a reusable workflow" % label)
    check("secrets: inherit" not in raw,
          "%s: no job inherits secrets wholesale" % label)

    uses = [s["uses"] for j in jobs.values() for s in steps(j) if "uses" in s]
    check(bool(uses), "%s uses at least one action" % label)
    for ref in uses:
        sha = ref.rpartition("@")[2]
        check(len(sha) == 40 and all(c in "0123456789abcdef" for c in sha),
              "`%s` is pinned to a commit SHA" % ref)

    check(bool(jobs) and all("timeout-minutes" in j for j in jobs.values()),
          "%s: every job declares a timeout" % label)

def load(path):
    if not path.exists():
        check(False, "%s exists" % path.name)
        print("\n  %d passed, %d failed" % (passed, failed)); sys.exit(1)
    text = path.read_text()
    return text, yaml.safe_load(text)

print("agent-implement.yml")

raw, wf = load(IMPLEMENT)
# YAML 1.1 resolves a bare `on` to the boolean True, so reading only "on" finds
# nothing and every trigger assertion passes vacuously.
triggers = wf.get("on", wf.get(True))
jobs = wf.get("jobs") or {}
generic_checks("agent-implement.yml", wf, raw)

# --- trigger ---------------------------------------------------------------
check(isinstance(triggers, dict) and set(triggers) == {"issues"},
      "triggers on `issues` only")
check(isinstance(triggers, dict)
      and (triggers.get("issues") or {}).get("types") == ["labeled"],
      "the issues trigger is `types: [labeled]`")

# --- who carries a credential, computed across all three scopes ------------
cred_jobs = credential_jobs(wf)
check(len(cred_jobs) == 1, "exactly one job carries a model credential")

for name, job in cred_jobs.items():
    perms = job.get("permissions") or {}
    check(perms.get("contents") == "read",
          "job `%s` declares contents: read" % name)
    check(not any(v == "write" for v in perms.values()),
          "job `%s` declares no write permission" % name)
    tokens = [(s.get("with") or {})["github_token"] for s in steps(job)
              if "github_token" in (s.get("with") or {})]
    check(bool(tokens), "job `%s` passes an explicit github_token" % name)
    # Presence is not identity. `github_token: ${{ secrets.AGENT_PAT }}` passed
    # the presence check, and a PAT is not bounded by the job permissions block
    # above — one word un-doing the whole credential split while the comment
    # beside it still called the explicit token load-bearing.
    for tok in tokens:
        check(" ".join(str(tok).split()) == "${{ secrets.GITHUB_TOKEN }}",
              "job `%s` passes the job token itself, not another secret" % name)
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
# A job with no checkout has no git remote, and `gh` resolves the repository
# from one — so `gh issue comment` there dies on `not a git repository` unless
# GH_REPO is in scope. GITHUB_REPOSITORY, which Actions sets for every job, is
# not a variable `gh` reads. The reporting job shipped without it, so the only
# thing that makes a failure visible on the issue could never post.
for name, job in jobs.items():
    if any("actions/checkout" in str(s.get("uses") or "") for s in steps(job)):
        continue
    for st in steps(job):
        # By command word, not by line start: `url=$(gh pr create …)` is how
        # this workflow already calls gh, and a line-anchored regex does not see
        # it — so the next checkout-less job written that way would reproduce
        # the defect this assertion exists to prevent.
        calls_gh = any(
            w == "gh"
            for line in logical_lines(st.get("run", ""))
            for w, _ in (command_words(line) or [])
        )
        if calls_gh:
            # The KEY, not a substring of the scope text: `GH_REPO_UNUSED: x`
            # satisfied a substring check while setting nothing gh reads.
            env = {}
            for scope in (wf, job, st):
                env.update((scope.get("env") or {}))
            check("GH_REPO" in env,
                  "`%s` runs gh with no checkout, so it sets GH_REPO" % name)

# The model gets the body the contract validated, and gets it AFTER the
# checkout: `actions/checkout` defaults to `clean: true`, so a snapshot written
# before it is deleted and the model silently falls back on the live issue —
# which is the thing the snapshot exists to prevent, since a body is editable by
# anyone with write access once the label has landed.
for name, job in cred_jobs.items():
    idx = {"checkout": None, "snapshot": None, "gate": None, "model": None}
    for i, st in enumerate(steps(job)):
        uses = str(st.get("uses") or "")
        run = st.get("run", "")
        if "actions/checkout" in uses:
            idx["checkout"] = i
        if "issue-body.md" in run:
            idx["snapshot"] = i
        if st.get("id") == "gate":
            idx["gate"] = i
            check(run.strip() == "bash .github/agent-gate-ready",
                  "the readiness step calls the tested script, not decorative text")
            check(st.get("if") == "steps.configured.outputs.ready == 'true'",
                  "the readiness check runs whenever the model is configured")
            check(not st.get("continue-on-error"),
                  "a failed readiness check cannot be ignored")
        if "claude-code-action" in uses:
            idx["model"] = i
    check(idx["snapshot"] is not None,
          "job `%s` writes the validated issue body for the model" % name)
    # A green required check that ran nothing is the failure this refuses, and
    # it only helps BEFORE the model: after it, the run has already been paid
    # for and the lane may as well publish. It needs the tree, so it cannot
    # move up beside the contract step either.
    check(idx["gate"] is not None,
          "job `%s` refuses a project whose gate is still placeholders" % name)
    if idx["checkout"] is not None and idx["gate"] is not None \
            and idx["model"] is not None:
        check(idx["checkout"] < idx["gate"] < idx["model"],
              "the gate check in `%s` runs after checkout and before the model"
              % name)
    if None not in idx.values():
        check(idx["checkout"] < idx["snapshot"] < idx["model"],
              "the snapshot in `%s` is written after checkout and before the model"
              % name)
    for i, st in enumerate(steps(job)):
        if "claude-code-action" in str(st.get("uses") or ""):
            prompt = str((st.get("with") or {}).get("prompt", ""))
            check("issue-body.md" in prompt,
                  "the prompt in `%s` points the model at the snapshot" % name)
            check("${{ steps.contract.outputs.class }}" in prompt,
                  "the prompt passes the validated class, not a guess from the body")
            check(st.get("if") == "steps.configured.outputs.ready == 'true'",
                  "the model retains the implicit success() guard after readiness")

# --- the credential the gate checks is the credential the model gets --------
# Five secrets authenticate this lane — an API key, or one of four subscription
# slots — and the readiness step decides whether the model runs at all, so a
# drift between them fails silently in both directions: a repo holding only
# CLAUDE_CODE_OAUTH_TOKEN_2 reads as "not configured" and every labelled issue
# no-ops with a line nobody reads, or readiness passes on a secret the model
# step never receives and the run dies after the checkout and the project
# toolchain have already been paid for. Compared as SETS, so the places cannot
# be edited apart.
SECRET_REF = re.compile(r"\$\{\{\s*secrets\.([A-Za-z_][A-Za-z0-9_]*)\s*\}\}")
MODEL_SECRETS = {"ANTHROPIC_API_KEY"} | set(OAUTH_SLOTS)
# The model's two inputs, exactly: the key as itself, the token as the slot
# lookup — which resolves to one of OAUTH_SLOTS because the picker only ever
# emits "", _2, _3 or _4 (.github/agent-pick-token.test.sh pins that).
MODEL_INPUTS = {"anthropic_api_key": "${{ secrets.ANTHROPIC_API_KEY }}",
                "claude_code_oauth_token": DYNAMIC_OAUTH}
PICK_IF = ("steps.configured.outputs.ready == 'true' && "
           "steps.configured.outputs.auth == 'token'")

for name, job in cred_jobs.items():
    gate_step = next((s for s in steps(job) if s.get("id") == "configured"), None)
    pick_steps = [s for s in steps(job) if s.get("id") == "pick"
                  or "agent-pick-token" in str(s.get("run", ""))]
    model_steps = [s for s in steps(job)
                   if "claude-code-action" in str(s.get("uses") or "")]
    check(gate_step is not None, "job `%s` has a readiness step" % name)
    # The ordering checks above keep only the LAST matching step's index, so a
    # second model step would be ordered against nothing rather than flagged.
    check(len(model_steps) == 1, "job `%s` invokes the model exactly once" % name)
    check(len(pick_steps) == 1, "job `%s` picks a subscription token exactly once" % name)
    if gate_step is None or len(model_steps) != 1:
        continue

    model_with = model_steps[0].get("with") or {}
    model_inputs = {k: norm(model_with.get(k, "")) for k in MODEL_INPUTS}
    check(model_inputs == MODEL_INPUTS,
          "the model step in `%s` is passed both model credentials, the token "
          "through the picked slot (got %s)"
          % (name, ", ".join("%s=%s" % (k, v[:50]) for k, v in sorted(model_inputs.items()))))

    gate_secrets = {m for v in (gate_step.get("env") or {}).values()
                    for m in SECRET_REF.findall(str(v))}
    check(gate_secrets == MODEL_SECRETS,
          "the readiness step in `%s` checks exactly the credentials the model "
          "is passed (gate %s, model %s)"
          % (name, sorted(gate_secrets), sorted(MODEL_SECRETS)))

    # The refusal names what to set. "No ANTHROPIC_API_KEY" on a repo that
    # configured the OAuth token alone sends the reader to the wrong secret.
    gate_run = gate_step.get("run", "")
    for secret_name in ("ANTHROPIC_API_KEY", "CLAUDE_CODE_OAUTH_TOKEN"):
        check(secret_name in gate_run,
              "the readiness step in `%s` names `%s` in its messages"
              % (name, secret_name))

    # The picker. Its `slot` output is what the model's secret lookup indexes,
    # so a picker that can be skipped, ignored or faked hands the model slot 1
    # whatever the measurements said — or, faked, any secret at all.
    if len(pick_steps) != 1:
        continue
    pick = pick_steps[0]
    check(pick.get("id") == "pick", "the picker in `%s` has id `pick`" % name)
    check(str(pick.get("run", "")).strip() == PICK_RUN,
          "the picker in `%s` runs exactly `%s`" % (name, PICK_RUN))
    check(not pick.get("continue-on-error"),
          "a failed pick in `%s` cannot be ignored" % name)
    check(norm(pick.get("if", "")) == PICK_IF,
          "the picker in `%s` runs whenever the lane authenticates by token" % name)
    check({k: norm(v) for k, v in (pick.get("env") or {}).items()} == PICK_ENV,
          "the picker in `%s` reads exactly the four slots, each from its own secret"
          % name)
    order = steps(job)
    gate_idx = next((i for i, s in enumerate(order) if s.get("id") == "gate"), None)
    pick_idx = order.index(pick)
    model_idx = order.index(model_steps[0])
    check(gate_idx is not None and gate_idx < pick_idx < model_idx,
          "the picker in `%s` runs after the gate check and before the model" % name)
    outputs = {k: norm(v) for k, v in (job.get("outputs") or {}).items()}
    check(outputs.get("pick_problem") == "${{ steps.pick.outputs.problem }}",
          "job `%s` exposes the picker's refusal for the report job" % name)

write_jobs = {n: j for n, j in jobs.items()
              if (j.get("permissions") or {}).get("contents") == "write"}
check(len(write_jobs) >= 1, "at least one job may write contents")

for name, job in write_jobs.items():
    check(not any(c in scope_text(wf, job) for c in CREDENTIALS),
          "write job `%s` carries no model credential, in any scope" % name)
    check(bool(job.get("needs")), "write job `%s` runs after the agent job" % name)

    runs = [(i, s.get("run", "")) for i, s in enumerate(steps(job)) if s.get("run")]

    # Commands are PARSED, not matched — and ONE parse feeds every check
    # below. Two parses that disagree are a hole in themselves: the push check
    # used to lex the raw line while the command-word check resolved
    # substitutions, so `echo $(git push origin $COMMIT:refs/heads/main)` was a
    # plain `echo` to the first and an allowlisted `git` to the second. It
    # scored 143/0 — two passes MORE than clean, while pushing to the default
    # branch. Substring tests had already lost on
    # `git push origin HEAD:refs/heads/agent/x HEAD:refs/heads/master`,
    # `git push -f`, `git push --mirror origin # refs/heads/agent/`, and
    # `git -c protocol.version=2 push origin HEAD:main`.
    pushes, gh_calls = [], []
    for _, r in runs:
        for line in logical_lines(r):
            words = command_words(line)
            if words is None:
                # A security assertion that cannot parse a line must FAIL, not
                # skip it: `git push origin \\` across a continuation raised
                # ValueError and became invisible to every check below.
                check(False, "a `run:` line in `%s` could not be lexed" % name)
                continue
            for word, segment in words:
                # The allowlist IS the check. Enumerating dangerous wrappers
                # closed `env`, `sh -c` and `xargs` and left `$G` open, and
                # testing every token rather than the command word refused
                # `echo Built ... in record time` for containing `time` — the
                # guard-fires-on-prose failure AGENTS.md § Hooks names.
                check(word in CMD_ALLOWED,
                      "write job `%s` runs only known commands (`%s` in %s)"
                      % (name, word[:24], line.strip()[:34]))
                if word in SHELLS:
                    check(segment == GUARD_COMMAND,
                          "write job `%s` runs only the exact trusted guard invocation"
                          % name)
                if word == "gh":
                    args = [a for a in segment[1:] if not a.startswith("-")]
                    gh_calls.append((tuple(args[:2]), line.strip()))
                # `.agent/` is model-authored wholesale — the upload takes the
                # whole directory — so a path from it is data, never a program
                # and never a shell. `bash .agent/setup.sh` and
                # `cat .agent/extra >> "$GITHUB_ENV"` both scored the clean
                # baseline in the job holding the push token. The two
                # legitimate consumers pass it to a reader: `git apply` and
                # `gh pr create --body-file`.
                for arg_index, token in enumerate(segment):
                    path = artifact_path(token)
                    if path is None:
                        continue
                    patch_reader = segment[:4] == ["git", "apply", "--cached", "--whitespace=nowarn"] \
                        and len(segment) == 5 and arg_index == 4 and path == ".agent/agent.patch"
                    body_reader = segment[:3] == ["gh", "pr", "create"] \
                        and arg_index > 3 and segment[arg_index - 1] == "--body-file" \
                        and path == ".agent/pr-body.md"
                    check(patch_reader or body_reader,
                          "write job `%s` uses artifact `%s` only as patch or PR body data"
                          % (name, token[:48]))
                if word == "git":
                    sub = git_subcommand(segment)
                    check(sub in GIT_ALLOWED,
                          "write job `%s` runs only known git subcommands "
                          "(`git %s` in %s)" % (name, sub[:20], line.strip()[:30]))
                    if sub == "push":
                        pushes.append((line.strip(), segment))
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

    # A ref moves through the API just as well as through push — and through
    # the Contents API, the merges API, tags, releases and GraphQL, which is why
    # this is an allowlist of what the job needs rather than a list of routes
    # somebody remembered.
    joined = "\n".join(r for _, r in runs)
    for pair, line in gh_calls:
        check(pair in GH_ALLOWED,
              "write job `%s` runs only known gh commands (%s)"
              % (name, " ".join(("gh",) + tuple(x for x in pair if x))))

    # Only known actions, too: `- uses: some/action@<sha>` inserted into the
    # write job scored 72/70, gaining two passes for being SHA-pinned while
    # putting third-party code in the job that holds the push token.
    for st in steps(job):
        u = str(st.get("uses") or "")
        if u:
            check(u.split("@")[0] in ("actions/checkout", "actions/download-artifact"),
                  "write job `%s` uses only known actions (%s)" % (name, u.split("@")[0]))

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
            # The INTERPRETER, not just the arguments. Swapping `bash` for
            # `echo` leaves both path strings in the stage, satisfies every
            # check below, and scored the clean baseline exactly — while the
            # boundary never runs and the stage exits 0 ignoring its stdin.
            # `cat` does the same. This suite exists partly to catch
            # "replacing the write-boundary step with an echo" (see the header),
            # and it checked the command word of the enumeration stage one line
            # above while leaving the guard stage to be identified by the fact
            # that it mentions a filename.
            check(guard[:1] == ["bash"],
                  "the guard stage in `%s` is run by bash, not by `%s`"
                  % (name, (guard[:1] or ["nothing"])[0]))
            check(guard == GUARD_COMMAND,
                  "the guard invocation has no inert flags, extra arguments or redirects")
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
    # Segments again, not a regex: `\bgit push\b` needs the words adjacent, so
    # a job whose only push were `git -c x=y push …` would leave this list
    # empty and the boundary-before-push ordering check would silently not run.
    push_idx = []
    for i, r in runs:
        for line in logical_lines(r):
            for word, segment in (command_words(line) or []):
                if word == "git" and git_subcommand(segment) == "push":
                    push_idx.append(i)
    if boundary_idx and push_idx:
        check(min(boundary_idx) < min(push_idx),
              "the boundary runs BEFORE the push in `%s`" % name)

    # Ordering alone is not enough: a second `git apply --cached` in the step
    # that builds the commit satisfies every check above — it IS --cached, it is
    # not checkout-index, and the order check is step-granular — while adding
    # paths to the index after the boundary has read it. The tree pushed is then
    # a tree the boundary never saw, and `.agent/` is model-authored and
    # uploaded wholesale, so a second patch file is something the model supplies.
    # Sequenced by LINE across the whole job, not by step. The step-granular
    # version compared `max(writers) <= min(boundary_idx)` with both equal to
    # the boundary step, so a second `git apply --cached` appended to that very
    # step scored 77/0 — one pass MORE than clean, because the extra apply also
    # satisfied the "every git apply is --cached" loop. The tree pushed then
    # holds paths the boundary never saw, and `.agent/` is model-supplied.
    # Parsed, not regexed, for the same reason the push check is: a regex needs
    # `git apply` ADJACENT, so `git -c core.fileMode=false apply --cached
    # .agent/second.patch` after the boundary read scored 151/0 — a second
    # model-supplied patch applied to the verified index, invisible. The push
    # comment above had already named that exact adjacency failure for
    # `git -c protocol.version=2 push`; this check simply had not learned it.
    # Two of these four are refused outright by GIT_ALLOWED; keeping all four
    # means adding one back to that allowlist cannot silently un-sequence it.
    INDEX_WRITERS = {"apply", "read-tree", "update-index", "checkout-index"}
    seq_writer, seq_boundary, n = [], [], 0
    for st in steps(job):
        for line in logical_lines(st.get("run", "")):
            n += 1
            words = command_words(line)
            if words is None:
                check(False, "a `run:` line in `%s` could not be lexed" % name)
                continue
            for word, segment in words:
                if word == "git" and git_subcommand(segment) in INDEX_WRITERS:
                    seq_writer.append(n)
            if "agent-write-boundary" in line:
                seq_boundary.append(n)
    if seq_boundary and seq_writer:
        check(max(seq_writer) < min(seq_boundary),
              "every index write in `%s` precedes the boundary read" % name)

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

# --- cost ------------------------------------------------------------------
turns = [w for j in jobs.values() for s in steps(j)
         for w in [str((s.get("with") or {}).get("claude_args", ""))]
         if "--max-turns" in w]
check(bool(turns), "`--max-turns` is set")
for w in turns:
    after = w.split("--max-turns", 1)[1].split()
    check(bool(after) and after[0].isdigit(), "`--max-turns` value is numeric")

# --- the warm-up lane --------------------------------------------------------
# It holds all four subscription tokens and runs on a clock, with no human in
# the loop. So it may do exactly one thing — probe — and nothing that would let
# a schedule become a second, unlabelled way into the model or the repository.
print("agent-warmup.yml")

implement_checkouts = [s["uses"] for j in jobs.values() for s in steps(j)
                       if "actions/checkout" in str(s.get("uses") or "")]
w_raw, w_wf = load(WARMUP)
generic_checks("agent-warmup.yml", w_wf, w_raw)
w_triggers = w_wf.get("on", w_wf.get(True))
w_jobs = w_wf.get("jobs") or {}
check(isinstance(w_triggers, dict)
      and set(w_triggers) == {"schedule", "workflow_dispatch"},
      "the warm-up triggers on `schedule` and `workflow_dispatch` only")
check(len(w_jobs) == 1, "the warm-up has exactly one job")
check("claude-code-action" not in w_raw
      and not any("claude-code-action" in str(s.get("uses") or "")
                  for j in w_jobs.values() for s in steps(j)),
      "the warm-up never invokes the model action")
for name, job in w_jobs.items():
    perms = job.get("permissions") or {}
    check(not any(v == "write" for v in perms.values()),
          "warm-up job `%s` declares no write permission" % name)
    runs = [s for s in steps(job) if "run" in s]
    check(len(runs) == 1 and str(runs[0]["run"]).strip() == WARMUP_RUN,
          "warm-up job `%s` runs exactly `%s` and nothing else" % (name, WARMUP_RUN))
    for st in runs:
        check({k: norm(v) for k, v in (st.get("env") or {}).items()} == PICK_ENV,
              "the warm-up probe reads exactly the four slots, each from its own secret")
    for st in steps(job):
        u = str(st.get("uses") or "")
        if u:
            check(u.split("@")[0] == "actions/checkout",
                  "warm-up job `%s` uses only checkout (%s)" % (name, u.split("@")[0]))
            check(u in implement_checkouts,
                  "the warm-up checkout is pinned to the SHA agent-implement.yml uses")

# --- one pinned model, probed and run ----------------------------------------
# A plan can cap one model while another still has room, so the picker's probe
# is evidence only for the model it asked. The run and both probes must name
# the same one, from one job-level value each, or a token healthy on the probed
# model gets picked for a run that 429s on the real one.
MODEL_ARG = "--model ${{ env.AGENT_MODEL }}"
agent_model = ((jobs.get("agent") or {}).get("env") or {}).get("AGENT_MODEL")
check(isinstance(agent_model, str) and re.fullmatch(r"[a-z0-9.-]+", agent_model) is not None,
      "the agent job pins AGENT_MODEL to a model id (%r)" % (agent_model,))
model_args = [" ".join(str((s.get("with") or {}).get("claude_args", "")).split())
              for j in jobs.values() for s in steps(j)
              if "claude-code-action" in str(s.get("uses") or "")]
check(bool(model_args) and all(a.count("--model") == 1 and MODEL_ARG in a for a in model_args),
      "the model runs on `%s`, once, and on nothing else" % MODEL_ARG)
for name, job in w_jobs.items():
    check((job.get("env") or {}).get("AGENT_MODEL") == agent_model,
          "warm-up job `%s` probes the model the agent job runs (%r)"
          % (name, (job.get("env") or {}).get("AGENT_MODEL")))

print("\n  %d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)
PY
