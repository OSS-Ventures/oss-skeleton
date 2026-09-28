# The autonomous agent loop — operations

`AGENTS.md` § Autonomous agent is the contract. This is everything else: what a
clone needs before the loop runs, which credential goes where, and what is
deliberately not guarded.

## What ships, and what does not

Shipped: `.github/workflows/agent-implement.yml` — one labelled issue becomes
one pull request, with an automated review posted on it as a comment
(§ The automated review) — plus `.github/agent-write-boundary` and its suite,
`.github/agent-allowed-paths` (which ships **empty**, so the lane can write
nothing until a project fills it in), `.github/agent-denied-names` (names
refused at any depth, § The write boundary), and `.github/agent-gate-ready`, which
refuses an unfilled gate before invoking the model; `.github/agent-pick-token`,
which chooses one of up to four subscription tokens per run, and
`.github/workflows/agent-warmup.yml`, which probes them on a schedule
(§ Subscription token rotation). `make harness` runs the structural checks in
`.github/workflows/agent-workflows.test.sh` over both workflows, the mutation and
handoff tests in `.github/workflows/agent-regressions.test.py`, and the picker's
own suite, `.github/agent-pick-token.test.sh`.

Not yet built, named here rather than implied by `AGENTS.md`:

- **The class postconditions.** The workflow checks that an issue declares
  exactly one class and a `## Tests to land` section, that an `agent:fix`
  produced a RED record, and that the pull request body is non-empty. It does
  **not** check that a coverage patch left production untouched, that a refactor
  left test contents unchanged, or that a RED run fails at the pre-fix commit.
  Those need the project's own path layout and coverage tooling. Until then they
  are the reviewer's job.
- **A provider selector.** V1 authenticates against Anthropic's own API, with
  either `ANTHROPIC_API_KEY` or one to four subscription tokens — the workflow
  passes the key and the picked token slot to `claude-code-action`, and
  whichever is set is the one that authenticates (§ Bootstrap, per repository). There is no
  `AGENT_PROVIDER` variable, no Bedrock, Vertex or Foundry path, and no
  rejection of other values, because none of that is written yet.
- The weekly audit lane that files `agent:tech` issues, the Dependabot
  configuration, and `terraform/github.tf`.

## Bootstrap, per repository

A GitHub template copies branches, directories and files. It does **not** copy
labels, secrets, App installations, Actions policy or rulesets. A fresh clone
ships the workflow inert, on purpose, and needs:

1. **One model credential.** Either:

   - **`ANTHROPIC_API_KEY`** — a Console key. Expiration is chosen at
     creation, from a preset (3h/1d/7d/30d), a custom duration, an
     organization-imposed maximum, or Never — not universally "no expiry".
   - **One to four subscription tokens**, in the slots
     `CLAUDE_CODE_OAUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN_2`, `_3` and `_4` —
     one per Pro/Max/Team/Enterprise account, gaps allowed. For each account,
     run `claude setup-token` locally while logged in as that account (a
     one-year, inference-only token, built for exactly this: CI pipelines and
     unattended scripts — see `code.claude.com/docs/en/team`), then `gh secret
     set CLAUDE_CODE_OAUTH_TOKEN_2` (or the slot's name) and paste the value
     when prompted, so it never touches shell history. A repository with only
     `CLAUDE_CODE_OAUTH_TOKEN` is a one-slot rotation and needs nothing new.
     Write down who owns each slot; § Caps says why.

   Without either, the workflow writes a line to the job summary and exits 0.
   It does not fail: a workflow that fails weekly in every new project is the
   permanently-red check `gate.yml` refuses, and people learn to scroll past
   red.

   **The workflow refuses if the key and any token slot are both set**, rather
   than picking one. Claude
   Code always prefers the API key in non-interactive mode
   (`code.claude.com/docs/en/team`, "Authentication precedence") — so a
   leftover key would silently be the one billed, not the subscription the
   second secret was added for. Delete the one you don't want used; the
   readiness step's job-summary message says so.
2. **`.github/agent-allowed-paths`**, filled in with the project's source and
   test roots. Empty means every patch is refused *after* the model has been
   paid for, so this belongs in setup and not in the first failure.
3. **The labels**: `agent:go`, and the three classes `agent:coverage`,
   `agent:refactor`, `agent:fix`.
4. **Settings → Actions → "Allow GitHub Actions to create and approve pull
   requests".** Off by default on new personal-account repositories. Without it
   `gh pr create` fails after the model has run and the branch has been pushed —
   the most expensive possible place to discover a checkbox.
5. **The toolchain block** in `agent-implement.yml`, filled in with the versions
   the project pins — the same block `gate.yml` leaves as a comment.
6. **A test grant, for `agent:fix`.** The model is granted no command by
   default (§ What the model may do), so it cannot produce the RED run a fix owes.
   Add the project's test command to the `agent` job's `--allowedTools` as a
   `Bash(<test cmd>:*)` entry **and** set that job's `AGENT_CAN_RUN_TESTS` to
   `'true'`. The two travel together: while the flag is `'false'` the contract
   step refuses an `agent:fix` issue before the model runs, and the structural
   suite fails if the flag and the grant disagree. `agent:coverage` and
   `agent:refactor` issues run without either. Read § What the model may do for
   what a test grant costs before adding one.

The model is pinned as `AGENT_MODEL` on the `agent` job, the `review` job and
`agent-warmup.yml`, and the structural suite checks the three agree — change
all three together.

The official Claude GitHub App is installed on a **selected list** of
repositories, so a project is opt-in. Passing an explicit `github_token` — which
this workflow does, and which the harness asserts — substitutes for the App's
own token, so the App matters for Anthropic's other features rather than for
this lane.

`make doctor` cannot see the App installation: those endpoints need App-JWT auth
and return 401 to a user token. It checks what it can, including PyYAML, which
`make harness` needs to parse these workflows.

## Where each credential lives

**No job holds a write token, a model credential and project code at once.**
`gate.yml` already declares `contents: read` because a filled project's Makefile
runs third-party install hooks; a job holding all three lets a compromised
`postinstall` read the model key and push with the write token.

| Job | Holds | Runs | Permissions |
| --- | ----- | ---- | ----------- |
| `agent` | the model credential — `ANTHROPIC_API_KEY` or the token slots, not both (§ Bootstrap, per repository) | the picker, the model, and the toolchain for a RED run | `contents: read`, `issues: read` |
| | | it also writes the validated issue body to `.agent/issue-body.md` for the model | |
| `review` | the model credential — the slot `agent` picked, or the key | the reviewer model, `--restricted`, over the patch as text; no project code | `contents: read` |
| `agent-warmup.yml` | the four token slots | the picker in `--probe-only`: one single-token call per slot, and the checked-in script | `contents: read` |
| `publish` | the write token | seven git invocations, five of them plumbing, plus `gh pr list` and `gh pr create` | `contents: write`, `pull-requests: write` |
| `report` | nothing else | one `gh issue comment`, and `GH_REPO` because it has no checkout | `issues: write` |
| `gate.yml` | nothing | the project's `make all` | `contents: read` (unchanged) |

`report` exists because none of the other jobs may hold `issues: write`, and a
failure nobody is told about is a human waiting on a label that will never move.

**The model implements the body a human labelled, not the live one.** The label
authorises a specific body, and an issue body stays editable by anyone with
write access after the label lands — so the contract step validates the event
snapshot, and a later step writes that same snapshot to `.agent/issue-body.md`
for the model to implement. The commit records its SHA, which is therefore the
text that was handed over rather than whatever the API would return.

The change class comes from the event's labels, not from that body. The
contract's validated output is passed explicitly in the prompt; the model does
not have to infer whether this is coverage, refactoring or a fix. The regression
suite exercises all three classes with an issue body that repeats none of them.

That step runs **after** the checkout, and the ordering is asserted: `actions/checkout`
defaults to `clean: true`, so a snapshot written before it is deleted and the
model silently falls back on the API this exists to avoid.

**The residual, stated rather than papered over:** the job still holds
`issues: read`, so nothing *prevents* the model calling the API for the live
body — the prompt tells it not to. Dropping that permission is untested against
`claude-code-action`, and this lane has never run, so it is not being changed on
a guess.

**No issue text reaches a `run:` block.** `${{ }}` is substituted into the
script text before bash parses it, so a quote in an issue title ends the string
and what follows executes. Titles and bodies arrive through `env:`, and the
harness fails any `run:` in **any** job that mentions them.

## What the model may do

**In automation mode the action grants the model only what `claude_args`
names.** With no permission mode the model can write no file at all — a port of
this workflow measured ten permission denials and no `.agent/pr-body.md`. The
`agent` job therefore passes `--permission-mode acceptEdits --allowedTools
"Read,Glob,Grep"`, and the structural suite pins that grant exactly: an
allowlist of flags, an allowlist of `--allowedTools` entries (those three, plus
`Bash(<cmd>:*)` entries a project adds), an allowlist of the step's `with:`
keys, and the exact `settings` value below.

- **`acceptEdits`** auto-approves file edits, and `mkdir`, `touch`, `rm`,
  `rmdir`, `mv`, `cp` and `sed`, on paths **inside the checkout** only. Writes
  to Claude Code's protected paths — `.git`, `.claude` and the rest of the list
  in the permission-modes docs — are never auto-approved in this mode, and in
  automation mode a prompt is a denial. No write tool is listed, because a
  listed `Write` is not scoped to the checkout.
- **`--allowedTools` only auto-approves.** It is not a sandbox.
- **The read fence.** `settings` sets
  `permissions.blockReadsOutsideWorkingDirectories: true`, which stops the
  model's Read, Grep, Glob and LSP tools — and the file commands Claude Code
  recognises in Bash — reading outside the checkout. Without it `Read` reaches
  `/proc/self/environ`, the model's own credential. It fences the model's
  tools, **not** code a granted test command runs.

**The checked-in `.claude/settings.json` loads in CI too** — the action's
setting sources are user, project and local — so its allowlist and its hooks
apply to this run. That is an accepted surface, decided by a human rather than
closed: `gh issue` is auto-approved, so the model can read an issue body edited
after the label landed (the prompt forbids it; nothing prevents it); `git
fetch`, `terraform init` and `.claude/bin/codex-run` are auto-approved; the job
has no egress restriction. **Whether a Bash subprocess inherits the model
credential has not been verified.** A project that widens that allowlist widens
this job with it.

**The subprocess scrub is pinned off.** `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`,
enabled, was observed forcing permission mode `default` in CLI 2.1.260 — read
from the binary by the downstream-project port, not from documentation, and not re-checked on
the 2.1.283 the pinned action now installs — which silently cancels
`acceptEdits`. The pin keeps it off either way. The pinned `action.yml` computes it as
`env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB || (inputs.allowed_non_write_users != ''
&& '1') || ''`: an env value of `"0"` or empty leaves it off, any other
non-empty value turns it on, and so does a non-empty `allowed_non_write_users`.
The suite refuses every one of those, in every env block of the workflow, the
model step's inputs and `.claude/settings.json`.

**A sanitiser runs right after the model.** A granted test command runs code
the model just edited, and that code can write `$GITHUB_ENV` and
`$GITHUB_PATH` for every later step — a `BASH_ENV`, or a fake `bash` first on
`PATH`, would run inside Collect. The `sanitize` step mirrors the pinned
action's own "Re-prepend system bin dirs to PATH" step: it runs under
`/bin/bash` by absolute path, re-prepends `/usr/bin` and `/bin`, and clears
`BASH_ENV`, `LD_PRELOAD`, `NODE_OPTIONS` and the other loader variables for
later steps. It is **partial** — it does not clear every variable a model could
set, `GIT_*` among them — and not `continue-on-error`: a sanitiser that failed
stops the steps it protects.

**Collect refuses a credential shape.** Before anything is uploaded, Collect
scans `.agent/pr-body.md`, `.agent/red-run.txt` and the staged patch (as
`--text`, so a binary file is read raw) for the Anthropic key shape
`sk-ant-…`, and refuses the run if any holds one. The message names the file,
never the match. It catches the verbatim shape only: a value the model encoded
or split passes.

**What a test grant costs.** Once a `Bash(<test cmd>:*)` entry exists
(§ Bootstrap, per repository, step 6), test code the model edited runs in the
job holding the model credential, where the scrub is off, and outside the read
fence. At that point the credential scan above is the only barrier between the
credential and the pull request.

**Denials are diagnosable.** The job log prints a denial count and nothing
else. A step after the model reduces its execution file to
`{"available": …, "counts": {<tool>: <n>}}` and uploads that alone as the
`agent-denials` artefact, kept 7 days, with the upload `continue-on-error` so a
diagnostic cannot fail a paid-for run. The execution file itself is never
uploaded — it holds every tool input the model sent. The reducer is the step's
own inline text, not a script from the checkout, which the model has just been
free to edit. When the file is missing or malformed the artefact says
`available: false` and the reason goes to the job summary.

## The automated review

A separate `review` job reads the patch with a second model run and `publish`
posts what it wrote as a comment on the pull request. It is a job of its own on
a fresh runner, so nothing the implementer left on its runner — a gitignored
settings file, a planted `.mcp.json`, an edit under `~/.claude` — exists there.

- **It runs no project code and applies nothing.** It checks out the trusted
  default branch with `contents: read`, downloads the artefact outside the
  checkout, and copies only `agent.patch` in. The issue body it reviews against
  is rebuilt from the event, never the artefact's copy, which the implementer
  could have rewritten.
- **The reviewer model runs `--restricted --strict-mcp-config`**, with Read,
  Glob and Grep granted and Bash disallowed. `--restricted` is what removes the
  tools that run commands or code and loads no user or project settings, so
  the checked-in allowlist does not apply here — and nor does the `settings`
  read fence, which lands in user settings; it is pinned identically only so
  the two model steps cannot drift. `--strict-mcp-config` with no
  `--mcp-config` loads zero MCP servers.
- **It authenticates on the slot `agent` picked**, or the key, and uses the same
  `AGENT_MODEL` — so a run that got a patch costs a second model run on the
  same account (§ Caps).
- **It gates nothing.** `publish` posts `review.md` as exactly one `gh pr
  comment --body-file`, or a fixed "No automated review ran" line when the
  review failed or was skipped. A failed review never blocks `publish`.

**It is not the second reviewer `AGENTS.md` § full-review asks for** on a bot
pull request over the threshold: one model, one pass, no cross-challenge. A bot
pull request over that threshold still gets a human-driven `full-review` before
it merges.

## The write boundary, and why the patch is never applied to the worktree

`publish` verifies the patch in a **throwaway index** and never writes the
working tree:

```
GIT_INDEX_FILE=$RUNNER_TEMP/agent.idx git read-tree HEAD
GIT_INDEX_FILE=$RUNNER_TEMP/agent.idx git apply --cached  .agent/agent.patch
GIT_INDEX_FILE=$RUNNER_TEMP/agent.idx git diff-index --cached -z --no-renames --name-only HEAD \
  | .github/agent-write-boundary .github/agent-allowed-paths
```

then builds the commit from that same index with `write-tree` / `commit-tree`
and pushes the resulting object. Two properties follow, and both were bought the
hard way:

- **Nothing agent-authored is ever executed.** An earlier version applied the
  patch to the worktree and then ran `bash .github/agent-write-boundary` — the
  copy the patch had just rewritten. That was a guard bypass and arbitrary code
  execution in the job holding the write token.
- **The tree that was checked is the tree that is pushed**, because both come
  from one index. There is no window between the check and the apply — and the
  suite enforces that rather than trusting it: only seven git subcommands are
  allowed in that job, of which just `apply` and `read-tree` write an index, and
  both must appear on a line before the boundary read. An earlier version named
  four index writers in a regex, and `git add -f .github/workflows/gate.yml`
  after the boundary produced a pushed commit that deleted the CI gate while the
  boundary reported one allowed path.

`git apply --numstat` was the obvious way to list a patch's paths and is wrong
twice: it rejects `--no-renames` outright, and without it a rename reports only
its destination — so `git mv .github/workflows/gate.yml docs/old-gate.yml` reads
as a new file in an allowed directory and deletes the CI gate.
`.github/agent-write-boundary.test.sh` runs that exact patch through the exact
enumeration above, so the suite cannot pass while production regresses.

The workflow checker accepts a deliberately small shell subset, not arbitrary
Bash. It keeps the command's full spelling, restricts shell execution to the
exact trusted boundary invocation, and treats `.agent/` and `.agent-review/`
paths as data only for the patch, pull request body and review readers. Normalized paths such as
`./.agent/agent.patch` remain valid data; interpreter flags such as `bash -n`,
artifact executables and environment imports are refused. Live process
substitutions and backticks are unsupported and fail closed; quoted examples
remain data. The mutation suite tests these refusals without executing the
mutated publishing commands. This is a regression guard for reviewed workflow
source, not a general-purpose shell sandbox.

`.github/agent-allowed-paths` lists what the agent may write; anything else is
refused. On top of it sits a deny core the allowlist cannot grant — a floor for
this skeleton's own guards, not a claim of completeness — in two tiers:

Both tiers compare **folded** — NFKC, then Unicode casefold — because
`GNUMakefile`/`MAKEFILE` shadow the real gate on a case-insensitive macOS or
Windows clone exactly as `.GITATTRIBUTES` shadows `.gitattributes`, and APFS
folds case the Unicode way: `src/AGENTſ.md` opens as `agents.md` there. The
fold, and why the boundary refuses every patch without `python3`, are in
`docs/guards.md` § The fold.

| Tier | Paths | Why that tier |
| ---- | ----- | ------------- |
| Root only | `Makefile`, `GNUmakefile`, `makefile` | the gate is the root one; a nested Makefile is an ordinary build file, and refusing it would refuse legitimate work |
| Every depth | `.gitattributes`, `AGENTS.md`, `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md`, `.github/`, `.githooks/`, `.claude/`, `.codex/`, `.agents/` | a nested copy **defeats** the root one rather than duplicating it, or a sibling **outranks** one already on the list — `AGENTS.override.md` and `CLAUDE.local.md` are read ahead of `AGENTS.md`/`CLAUDE.md` by the agents that load them, and `.agents/` is Codex's own repo-scoped plugin marketplace path |

The second tier is the one that cost something to learn. An exact-name deny core
protected only the root copy, and git reads the nearest `.gitattributes` for a
subtree: `* -diff` in `src/.gitattributes` renders every file under `src/` as
`Binary files differ` in the pull request — demonstrated — which hides the diff
this lane leaves half its contract to a human reading. The instructions files and
a nested `.claude/` are the same shape, resolved nearest-first.

**`.github/agent-denied-names` is the project's own list** of names refused at
any depth, for tools outside this skeleton that find their config by walking up
from the file they judge — where a nested copy one directory down switches the
check off beneath it. It ships with the six `eslint.config.*` spellings (a
nested one with `rules: {}` disabled every lint rule beneath it, measured on
downstream-project), `go.mod` (`go test ./...` silently skipped a nested module's directory,
measured on downstream-project), `.gitignore` and `node_modules`, each with its reason in the
file. A project that genuinely needs a nested Go module or a per-package eslint
config removes the entry, in a human commit; the agent cannot, because
`.github/` is in the deny core.

- **Grammar**: one literal basename per line, compared after the same fold as
  the paths; a line whose first non-blank character is `#` is a comment. There
  are **no inline comments** — unlike `agent-allowed-paths` — and a name
  carrying `/`, whitespace, a control or invisible character, or that is `.` or
  `..`, is malformed. A BOM at the very start of the file is stripped.
- **Missing or malformed fails closed**: the whole patch is refused. A file
  holding only comments and blank lines is the deliberate opt-out.
- **It is read from beside the boundary script**, never from the cwd or the
  allowlist's directory, so neither the caller nor the patch can point it at a
  decoy.

## What CI does and does not prove

**The lane refuses to start until the gate is filled in.** `gate.yml` asks
`make gate-ready`, and while the answer is no it **skips** `make all` and
reports the job as a success — deliberate, so a skeleton clone does not carry a
permanently red check people learn to scroll past (AGENTS.md § Gate). For a
human pull request that is fine: the author knows their own gate is unfilled.
For a bot pull request there is no such author, and the reviewer would be
handed a green required check that ran no test and no coverage, in a lane whose
contract already leaves the production-diff and coverage obligations to them.

So the `agent` job runs `bash .github/agent-gate-ready` after the checkout and
before the model. That script asks `make -s gate-ready` and refuses with the
list of unfilled targets. Before the model, so a
project that filled in `.github/agent-allowed-paths` and forgot the `Makefile`
pays nothing to find out; after the checkout, because the question needs the
tree. The structural suite requires the exact script invocation and checks
that neither this step nor the model can bypass its failure. The behavioral
tests run it with a local fake `make`, asserting the actual arguments, successful
continuation, and refusal on nonzero exits. Two consequences worth stating:

- **This skeleton cannot run its own lane.** Its gate is placeholders by design,
  so a clone fills them in first. Validating the lane needs a project with a
  real `make all`.
- It is the gate's **existence** that is checked, never its verdict. A gate that
  runs and passes proves only what the next paragraph says it proves.

**A green gate on a bot pull request is not evidence.** The agent writes the
tests, and a test runner's configuration lives in the test root it is allowed to
write: a three-line `conftest.py` or a `pytest.ini` makes a failing suite exit
0. This is true of any contributor's pull request, human or not — it is the
reason code review exists, not a defect of this lane. The reviewer reads the
test and configuration files the diff adds.

A pull request opened with `GITHUB_TOKEN` creates `gate.yml`'s runs in an
**approval-required** state: they exist but do not start until someone with
write access selects "Approve workflows to run". Provenance, because this is a
claim two reviewers have disputed and it decides whether the lane has CI at all
— GitHub, [Trigger a
workflow](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow):
"the resulting `pull_request` event creates workflow runs in an
**approval-required** state", contrasted in the same page with a `push`, where
"a new workflow will not run". Deliberate — an autonomous
agent's pull request should not start CI with nobody having touched it — and the
success comment on the issue says so, because it is not guessable. A `push` with
that token triggers nothing at all, which is why the pull request event is the
one relied on.

## Branch protection

Required, and it must be configured rather than merely switched on:

- require a pull request before merging, **at least one approval**;
- **dismiss stale approvals** when new commits are pushed, and require approval
  of the most recent push — otherwise a pull request approved at 80% keeps its
  approval after the next commit changes it;
- require the `make harness` and `make all` checks;
- **no bypass for apps or administrators** — the box most often left ticked, and
  the one that lets an App walk past everything above;
- block force pushes.

Until it is in place, the only thing between this lane and the default branch is
that `.github/` is in the boundary's deny core: a pull request that could edit a
workflow file could raise its own `permissions:` to `contents: write` and push.
That is one line of defence, not two, and it is a shell script.

## Caps

At most 2 open pull requests on `agent/` branches; a third labelled issue is
refused and `report` says so. Counted by head-branch prefix rather than by a
label, because a label the model forgets to apply counts zero for ever.

**The cap can be exceeded, and is a budget rather than a lock.** The count and
the push are not atomic, and `concurrency` is keyed on the issue, so two
*different* issues labelled at the same moment can both observe one open pull
request and both proceed. Serialising every publish globally would queue
unrelated work behind a slow run; the cap exists to stop a runaway, and three
open agent pull requests is not one.

**A run whose `agent` job succeeds costs a second model run on the same
account** — the reviewer (§ The automated review), on the same `AGENT_MODEL`,
bounded by its own `--max-turns`. A refusal before the model costs neither.

`--max-turns` bounds turns, not tokens or spend. **There is no spend control on
an `ANTHROPIC_API_KEY` run**; a Console workspace limit is the only place to
set one. On a subscription-token run there is no per-token spend to cap at
all — the bound is each subscription's own usage limit. The picker refuses a
slot already exhausted at the start of the run and names it; a slot that runs
out *during* the run fails like any other model error.

**This makes several people's subscriptions the CI service identity** for every
`agent:go` issue on the repo. Who owns each slot, who authorises repository
users to spend it, what happens when an owner leaves, changes plan or has a
token leak, and whether pooling seats this way is allowed by Anthropic's terms
— usage limits on a Team plan are per member — are questions this lane does not
answer. They are the owners' decision before any slot beyond the first is
filled, named here rather than implied solved.

## Subscription token rotation

Every run is stateless, so rotation means **choosing a slot at the start of each
run**. `.github/agent-pick-token` is the mechanism and its suite pins each rule
below; this is the reasoning.

**The probe.** One `max_tokens: 1` request per configured slot, on the model the
run will use (`AGENT_MODEL`, pinned on the `agent` job and passed to
`claude-code-action` as `--model`), because a plan can cap one model while
another still has room. The token reaches `curl` only through its stdin config,
never argv; logs and the job summary name slots, never values. The response
carries `anthropic-ratelimit-unified-5h-utilization` and `…-7d-utilization`
as fractions — a probe with a real `setup-token` on 2026-09-28 returned `0.01`
and `0.39`. **These headers are Claude Code's internal contract, not a public
one**; if they disappear, rotation degrades to the spreading below instead of
breaking.

**The choice.** The score is the larger of the two windows, so an account near
its weekly cap rests even when its 5-hour window is fresh. The lowest score
wins; scores within `TIE_MARGIN` of it tie, and so does every usable slot as
soon as one is unmeasured. A tie is broken by the run id, so concurrent runs
and the headerless fallback spread across accounts instead of all landing on
slot 1. Least-used-first gives every account roughly the same share — they all
climb to 40 % together, then to 80 % — **approximately**: two issues can run at
once, and a run's own consumption lands after the choice. Exact bands would need
a reservation store shared between runs, which this does not have.

**No ceiling.** A slot at or above `RESERVE_THRESHOLD` is still used when it is
the best available; the job summary gives the slot, score and threshold, and
the issue comment says the run was on a reserve token. The lane refuses only
when no slot is usable, before any implementation run, and `report` names each
slot's status: `invalid/expired/refused` (401/403), `exhausted` or `throttled`
(429, told apart by `anthropic-ratelimit-unified-status`), `probe rejected`
(any other 4xx — a retired model id or a changed beta fails every slot alike),
or `unreachable` (5xx, timeout).

**No mid-run failover.** A slot that runs out during a run fails that run;
re-applying `agent:go` picks again and skips it.

**The warm-up.** A 5-hour window opens on the first request after the previous
one closed. `agent-warmup.yml` probes every slot at 07:07, 12:07 and 17:07 Paris
time on weekdays, so windows are already running — and reset sooner — when a
label lands. Each run spends one single-token call per slot on the pinned model.
GitHub gives a schedule no start-time guarantee: runs can be late or dropped.
`workflow_dispatch` runs it by hand, and its job summary is the quickest way to
see every slot's utilisation.

## Providers

V1 is Claude-only, on Anthropic's own API, authenticated with a Console key or
a subscription token (§ Bootstrap, per repository). What a switch would cost,
since none of it is a configuration change:

| | claude-code-action | openai/codex-action |
| --- | --- | --- |
| Opens pull requests | yes (unused here — `publish` does it) | **no**, applies patches only |
| Subscription auth | yes, and wired up here | no, API key only |
| Interactive `@claude` | yes | none |
| Reads `.claude/skills` | yes | no |

**OpenRouter is not a provider switch for Claude Code**: routing Claude Code to
non-Claude models through a gateway is unsupported. It is either a billing route
for Claude models, or a way to reach other models through the Codex CLI.
Unverified and gating that path: Codex deprecated the `chat/completions` wire
protocol, a custom provider with `wire_api = "chat"` or none now fails at
startup, and OpenRouter's own Codex guide does not mention `wire_api`.
