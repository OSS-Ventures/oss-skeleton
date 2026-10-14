# The autonomous agent loop — operations

`AGENTS.md` § Autonomous agent is the contract. This is everything else: what a
clone needs before the loop runs, which job holds which credential, what each
job decides, and what is deliberately not guarded. The lane is ported from
a downstream downstream-project project, where it was first run; the places this repo's code
differs from that port are named where they matter.

## What ships, and what does not

Shipped, all under `.github/`:

- `workflows/agent-implement.yml` — one labelled issue, or one labelled epic,
  becomes one pull request, reviewed, refereed and gated before it exists, then
  opened with the lane's GitHub App token and one synthesis comment
  (§ Review before publish, § The GitHub App, § CI on the lane's pull
  request);
- `workflows/agent-resync.yml`, which keeps every open lane pull request merged
  with the default branch (§ Keeping lane pull requests current);
- `workflows/close-done-issues.yml`, which after a merge closes every issue a
  closing-keyword list names and an epic whose listed issues are all done
  (§ Closing the issue);
- `workflows/gate.yml`, whose ordinary `pull_request` run is the lane pull
  request's gate, as it is a human's — it and `agent-implement.yml` are
  rendered from `.skeleton/templates/` and the project's
  `.skeleton/project.json` (§ Bootstrap, per repository);
- the scripts it calls, each with its own suite: `agent-select-runtime` (which
  implementer, § Choosing the implementer), `agent-plan-epic` (§ Epic mode, and
  every pull request body the lane posts, § Closing the issue),
  `agent-gate-ready` (readiness), `agent-pick-token` (§ Subscription token
  rotation), `agent-diagnose` (§ Diagnostics), `agent-openrouter-review` and
  the `agent-openrouter-paths` it loads, and the review loop's
  `agent-review-stamp`, `agent-review-validate` with its
  `agent-review-schema.json`, `agent-review-render`, `agent-review-cycle`,
  `agent-review-decide` and `agent-review-synthesis` (§ Review before
  publish), `agent-neutralise` (§ Posted content), `agent-write-boundary`
  (§ The write boundary, and why the patch is never applied to the worktree),
  `agent-migration-check` (§ Append-only migration directories) and
  `agent-close-done-issues` (§ Closing the issue);
- the data files a project fills in: `agent-allowed-paths` and
  `agent-integrator-paths`, both shipped **empty**; `agent-denied-names`;
  `agent-openrouter-models`; `agent-migrations`, shipped configuring nothing;
  `agent-review-classes`, a seed the project tunes (§ Further cycles, and who
  decides them);
- `workflows/agent-warmup.yml`, which probes the token slots on a schedule.

`make harness` runs every suite: the structural checks in
`.github/workflows/agent-workflows.test.sh`, the mutation and handoff tests in
`.github/workflows/agent-regressions.test.py`, and the `.github/agent-*.test.sh`
suites beside the scripts; a script without one of its own, such as
`agent-review-validate`, is run by the suites of the scripts and jobs that use
it. `skeleton.mk`'s `harness` recipe is the list.

Not yet built, named here rather than implied by `AGENTS.md`:

- **Postconditions on the kind of change.** The change classes that once
  declared them are gone (`AGENTS.md` § Autonomous agent says what replaced
  them). Nothing checks that a RED run fails at the pre-fix commit, that a
  change typed `test` left production code alone, that a `refactor` left test
  contents alone, or what coverage did. Those need the project's own path
  layout and coverage tooling; until then they are the reviewer's.
- **A provider selector for Claude Code.** The Claude jobs authenticate against
  Anthropic's own API with `ANTHROPIC_API_KEY` or one to four subscription
  tokens. No Bedrock, Vertex or Foundry path. What an issue can choose is the
  implementer (§ Choosing the implementer), not Claude Code's provider.
- The weekly audit lane that would file issues, the Dependabot configuration,
  and `terraform/github.tf`.

## The jobs, and what route decides

The event is `issues: labeled`. Secrets reach a runner **per job**, not per
step, so the lane is split by what each job may hold (§ Where each credential
lives):

1. **`route`** decides (below).
2. **One implementer**: `agent` (Claude Code, one issue), `agent-opencode`
   (OpenCode through OpenRouter, one issue) or `agent-epic` (Claude Code
   sub-agents, one per lot).
3. **Review before publish** (§ Review before publish): the cycle-1 reviews,
   the referees and the classifiers, the final gate and its conflict path, and
   **`synthesis`**, which decides what is published and writes the one review
   comment.
4. The job that composes the pull request body over the candidate the
   synthesis chose: **`body`** for one issue, **`lots`** for an epic
   (§ Closing the issue).
5. **`publish`**, the only job that pushes or opens a pull request, with the
   App token it mints last (§ The GitHub App); then **`verify-ci`**, which
   watches for the pull request's own gate run to start (§ CI on the lane's
   pull request); then **`report`**.

Exactly one implementer runs: their `if:`s name different runtimes, and
`agent` and `agent-epic` split the Claude runtime on route's `epic` output.
The review loop starts once whichever implementer succeeded; `publish` runs
whether or not each of its steps did — a failed one publishes a draft — and
only once the synthesis and the composed body exist.

**`route` decides everything before any spend.** It runs no model, no project
code and no install. Its steps, in order, each able to refuse:

1. **select** — the runtime and model labels (§ Choosing the implementer).
2. **configured** — which credentials are set. Neither the key nor any token
   slot, on the Claude runtime, is a fresh clone's default state: a line in the
   job summary and a quiet exit, no issue comment. Both the key and a slot is a
   refusal (§ Bootstrap, per repository). The openrouter runtime missing either
   of its two credentials is a refusal too, because a human chose it by label.
3. **review-config** — `AGENT_REVIEW_MAX_CYCLES` outside `0`–`3`, and an
   `OPENROUTER_REVIEW_MODEL` of the `anthropic` family
   (§ `AGENT_REVIEW_MAX_CYCLES`, § Cycle 1: two reviewers, two families).
4. **plan** — the open-PR cap and the re-label rules, for every issue (§ Caps),
   and for an epic the whole plan (§ Epic mode). An ordinary issue leaves with
   `epic=false`.
5. **contract** — for an issue that is not an epic, the issue contract
   (§ The issue contract).
6. **gate** — `.github/agent-gate-ready`, whose header lists its refusals in
   order: the project gate unfilled, a target name the final gate would refuse
   (`.github/agent-gate-units`), an empty write allowlist, the implementer's
   toolchain still a placeholder, the review loop's toolchains still
   placeholders, a RED run owed by an implementer granted no test command, and
   the lane's GitHub App unconfigured (§ The GitHub App).
7. **implementer** — the single-issue implementer's model and effort, read off
   whether the issue owes a RED run (§ Which model runs where). It refuses
   nothing.
8. **pick** — on the token path only, which slot serves the run, probed on the
   model the implementer step chose (§ Subscription token rotation).

Every refusal writes a `problem` that `report` posts on the issue, saying no
model time was spent, and `report` removes `agent:go`. A pick refusal is worded
apart, since it did spend one single-token probe per slot and required model.
A refusal after the
model — in an implementer's Collect step or its early write boundary, in the
synthesis, in `body`, in `lots` or in `publish` — is worded as "the run spent
model time and nothing was published". A failed step of the review loop is not
a refusal: the run is degraded and publishes a draft (§ Degraded, not lost).
A model step that did not finish is not a refusal: what it left is published as
a draft (§ Salvaging an unfinished run).

## Bootstrap, per repository

A GitHub template copies branches, directories and files. It does **not** copy
labels, secrets, variables, App installations, Actions policy or rulesets. A
fresh clone ships the workflow inert, on purpose, and needs:

1. **One Claude credential**, which every runtime needs — review before
   publish is Claude Code whichever implementer ran. Either:

   - **`ANTHROPIC_API_KEY`** — a Console key. Expiration is chosen at
     creation, from a preset (3h/1d/7d/30d), a custom duration, an
     organization-imposed maximum, or Never — not universally "no expiry".
   - **One to four subscription tokens**, in the slots
     `CLAUDE_CODE_OAUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN_2`, `_3` and `_4` —
     one per Pro/Max/Team/Enterprise account, gaps allowed. For each account,
     run `claude setup-token` locally while logged in as that account (a
     one-year, inference-only token, built for CI pipelines and unattended
     scripts — see `code.claude.com/docs/en/team`), then `gh secret set
     CLAUDE_CODE_OAUTH_TOKEN_2` (or the slot's name) and paste the value when
     prompted, so it never touches shell history. Write down who owns each
     slot; § Caps says why.

   **The workflow refuses if the key and any token slot are both set**, rather
   than picking one: Claude Code always prefers the API key in non-interactive
   mode (`code.claude.com/docs/en/team`, "Authentication precedence"), so a
   leftover key would silently be the one billed. Delete the one you don't
   want used.
2. **`.github/agent-allowed-paths`**, filled in with the project's source and
   test roots. Empty is refused by readiness, before the model.
3. **The label `agent:go`.** It is the only label the lane requires. The
   runtime and model labels of § Choosing the implementer are optional.
4. **The lane's GitHub App and the `agent-lane` environment** — the
   `AGENT_APP_CLIENT_ID` repository variable, the App installed on the
   repository, and its private key as the environment's secret, set up as
   § The GitHub App says. `route` refuses before any model while the variable
   is empty or the environment is missing or admits more than the default
   branch. The Actions setting "Allow GitHub Actions to create and approve
   pull requests" is not needed: it governs `GITHUB_TOKEN`, and the lane no
   longer opens a pull request with it.
5. **The toolchain, in `.skeleton/project.json`.** Every job that runs the
   project's code gets its setup from one file, rendered into the workflows by
   `make skeleton-render` (`docs/sync.md` § `project.json`; schema v1 is the
   header of `.skeleton/render`). Its `toolchain.profiles`
   hold lists of steps — `{"run": ["line", …], "cwd": "rel/path"}` or
   `{"uses": "owner/action", "sha": "<40 hex>", "tag": "vX", "with": {…}}` —
   per role, and each job renders `base` followed by its role's profile:

   | Profile | Rendered into |
   | ------- | ------------- |
   | `base` | every job below, before its own profile |
   | `gate` | `gate.yml`'s gate job, and every leg of the final gate — `final-verify-gate`, `final-verify-fallback`, `final-verify-conflict-gate` — the same steps, so the gate before publish runs what the pull request's gate will |
   | `implementer` | `agent` and `agent-epic`; in `agent-epic` it installs the checkout's dependencies once, since every lot builds in that one checkout (§ Epic mode) |
   | `opencode` | `agent-opencode`, after the pinned OpenCode install |
   | `referee` | the three referees and `conflict-resolve` |

   A role is `configured` when it renders at least one step, and the renderer
   writes that into the job's `AGENT_TOOLCHAIN` and into route's mirror of it
   (`AGENT_TOOLCHAIN_AGENT`, `_OPENCODE`, `_EPIC`, `_REFEREE`, `_FINAL`), so
   the two cannot disagree; route refuses on the mirror, since a job cannot
   read another job's env. Readiness refuses the implementer's placeholder,
   the final gate's on every run, and the referees' unless
   `AGENT_REVIEW_MAX_CYCLES` is `0` (§ Review before publish). A `base`
   profile with one step configures every role. Test
   services go in a `run` step of the same profile — never a job `services:`
   (§ No database in the implementers) — and so does the install of the
   project's build and lint tools, pinned and before the model. A step sets
   no `env`, `if`, `permissions`, `continue-on-error`, `shell` or
   `working-directory`, and no `${{` expression; the renderer writes every
   condition. `base` and `gate` cache nothing (§ The final gate, on the
   default branch being published). A `final` or a `fallback` profile is
   refused, each with the reason: the final gate's legs, its fallback's
   included, render `base` then `gate`.
6. **The command grants, in the same file.** The model is granted no command
   by default (§ What the model may do), so it cannot produce the RED run an
   issue with a `## Reproduction` section owes. `command_permissions` lists
   the project's `test`, `build` and `lint` command prefixes — words of
   `[A-Za-z0-9._/@+:=-]` separated by single spaces, the grammar the
   renderer's header states — and each becomes a `Bash(<prefix>:*)` entry in
   the `--allowedTools` of `agent`, `agent-epic`, the referees and
   `conflict-resolve`, and a `"<prefix> *": "allow"` rule in `agent-opencode`'s
   policy, after its `"*": "deny"`. A `test` prefix sets `AGENT_CAN_RUN_TESTS`
   to `true` on the three implementers and on route's mirrors of it; build and
   lint set no flag,
   and the prompts ask the model to run them before it finishes. Read § What
   the model may do for what a grant costs before adding one. A formatter the
   lot builders run is a `build` or `lint` entry, granted to `agent` alike:
   schema v1 has no epic-only grant, so the structural suite's
   `EPIC_FORMATTER_GRANTS` stays empty. These grants are the lane's alone; a
   local session's are `.claude/settings.json`'s and the project's Codex
   rules (`AGENTS.md` § Codex).
7. **Commit the config and what it renders together.** `make harness` fails
   while a rendered workflow differs from what `project.json` renders, so a
   config edited without `make skeleton-render`, or a workflow edited by
   hand, is red before it reaches a run.
8. **Optionally, for epics**, `.github/agent-integrator-paths`: the shared
   registry files — barrel export, router table, lockfile — that are always the
   integrator's (§ Epic mode). Every entry must be a path the allowlist grants
   and the deny core does not refuse; the planner's suite fails otherwise.

**Secrets and variables beyond the Claude credential**, all optional:

| Name | Kind | Used by | Unset means |
| ---- | ---- | ------- | ----------- |
| `OPENROUTER_API_KEY` | secret | `agent-opencode`, `openrouter-c1`, `openrouter-refute-c1` | no OpenCode runtime; cycle 1 is reviewed by Opus alone, and the synthesis says "single model family" |
| `OPENROUTER_DEV_MODEL` | variable | `agent-select-runtime` | the first entry of `.github/agent-openrouter-models` |
| `OPENROUTER_REVIEW_MODEL` | variable | `route`, `agent-openrouter-review` | the same first entry |
| `AGENT_REVIEW_MAX_CYCLES` | variable | `route` | 1 (§ `AGENT_REVIEW_MAX_CYCLES`) |
| `AGENT_MAX_LOTS` | variable | `agent-plan-epic` | `DEFAULT_MAX_LOTS` in that script |
| `AGENT_MAX_OPEN_PRS` | variable | `agent-plan-epic`, `publish` | 2 — `DEFAULT_MAX_OPEN_PRS`, and publish's own default |

A cap variable holding anything but a whole number above zero refuses the run
rather than lifting its cap. Both model variables must name an entry of the
allowlist file: `OPENROUTER_DEV_MODEL` off it refuses the run, and
`OPENROUTER_REVIEW_MODEL` off it fails the OpenRouter review, which degrades
the run to a draft (§ Degraded, not lost). `OPENROUTER_REVIEW_MODEL` of the
`anthropic` family is refused by `route` before any spend.

The Claude models are pinned by role — `AGENT_DEV_MODEL` and
`AGENT_REVIEW_MODEL` on `route`, with copies on the jobs that run them and on
`agent-warmup.yml`, and `agent` reading route's choice through its outputs —
and the structural suite checks every copy agrees (§ Which model runs where).

The official Claude GitHub App, which is not the lane's App, is installed on a **selected list** of
repositories, so a project is opt-in. Passing an explicit `github_token` —
which every Claude step does, and which the harness asserts — substitutes for
the App's own token, so the App matters for Anthropic's other features rather
than for this lane. `make doctor` cannot see the App installation: those
endpoints need App-JWT auth and return 401 to a user token.

## The GitHub App

**The lane pushes and opens its pull requests as a GitHub App of the project's
own, not as `GITHUB_TOKEN`.** GitHub holds the `pull_request` runs of a pull
request `GITHUB_TOKEN` opened for approval — a downstream-project pull request showed no check at
all, its run sitting at `action_required` — and a push by `GITHUB_TOKEN` starts
no workflow. An App installation token does neither, so a lane pull request
gets `gate.yml`'s ordinary `pull_request` run, like a human's (§ CI on the
lane's pull request), and a resync push fires its `synchronize`.

**What `publish` does with it.** It mints the token with
`actions/create-github-app-token`, pinned by SHA, **after every guard has
passed** — the boundary, the migration check and the key-shape tripwire — for
this repository alone and with exactly two permissions, contents and pull
requests, both write. Two steps receive it: the push, through a per-step
`GIT_CONFIG_*` `insteadOf` rewrite written nowhere on disk, and `gh pr
create`. The neutraliser runs in a step before the token exists, so the one
program reading model-written text never shares a step with it. Every checkout
persists no credential, so nothing in `.git/config` answers for github.com
ahead of it. The job's own token keeps the rest — `contents: read` for the
checkout and the fetch, `pull-requests: write` for the review comments — and
pushes nothing. The action revokes the App token when the job ends. A mint that
fails has its own `problem`, naming the variable, the environment's secret and
the installation, and nothing falls back to `GITHUB_TOKEN`.

`agent-resync.yml` mints its own, with contents and workflows write
(§ Keeping lane pull requests current). Those are the only two mints.

**Setup, per repository** — `route` refuses before any model while the
variable is empty or the environment is missing or misshapen, and a missing
installation or key fails the mint, after the model:

1. **Create the App** and install it on the repository with **Contents**,
   **Pull requests** and **Workflows**, each read and write; metadata read comes
   with any installation. Each mint asks for a subset: `publish` contents and
   pull requests, resync contents and workflows.
2. **The repository variable `AGENT_APP_CLIENT_ID`**: the App's client ID. A
   variable, not a secret — it identifies the App and grants nothing without
   the key.
3. **The environment `agent-lane`**, with deployment branches set to
   *selected branches* and exactly one branch policy, the default branch.
   `.github/agent-gate-ready` reads it with `route`'s token and refuses any
   other shape — a missing environment, protected branches, a second policy, a
   pattern such as `agent/*` that would admit the lane's own branches. When that
   token cannot read the environment it does not refuse: `report` repeats on
   the issue what was not checked.
4. **The secret `AGENT_APP_PRIVATE_KEY`, in that environment**, never as a
   repository secret: `gh secret set AGENT_APP_PRIVATE_KEY --env agent-lane <
   key.pem`. As a repository secret any same-repository branch's workflow could
   read it, and the key mints tokens on every repository the App is installed
   on. Only `publish` and `agent-resync.yml`'s `resync` name the environment.

**Rotation.** Generate a new key on the App, set it with the same command,
then delete the old key on the App. On a suspected leak, delete the key first
and suspend the installation, then rotate.

**The environment is infrastructure** (`AGENTS.md` § Infrastructure): declare
it in the project's `terraform/` — the downstream-project declares `github_repository_environment`
and its deployment branch policy — or name it as an exception in the project's
infrastructure doc.

What is not verified: whether `route`'s token, which holds `contents`,
`issues` and `pull-requests` read, can read the environment API on a private
repository. If it cannot, every run carries the warning rather than the check
(§ Limitations).

## Which model runs where

**Two Claude models, named by role.** `AGENT_DEV_MODEL` builds and
`AGENT_REVIEW_MODEL` reviews and integrates — Sonnet and Opus as shipped — and
**the review model also builds whatever owes a RED run**:

| Who | Model |
| --- | ----- |
| `agent`, the single-issue implementer, when the issue owes no RED run | `AGENT_DEV_MODEL`, `--effort high` |
| `agent`, when the issue owes a RED run | `AGENT_REVIEW_MODEL`, `--effort xhigh` |
| `agent-epic`'s orchestrator, which integrates | `AGENT_REVIEW_MODEL` |
| each `lot-builder`, for a lot that owes no RED run | `AGENT_DEV_MODEL`, effort `high` |
| each `lot-builder-opus`, for a lot that owes one | `AGENT_REVIEW_MODEL`, effort `xhigh` |
| each `lot-reviewer` | `AGENT_REVIEW_MODEL`, effort `xhigh` |
| `review-c1`, `review-c2`, `review-c3`, `review-conflict`, on every runtime | `AGENT_REVIEW_MODEL`, `--effort xhigh` (§ The review grant) |
| each `patch-reader` a review spawns, six at most | `AGENT_REVIEW_MODEL`, effort `high` (§ The review grant) |
| `referee-c1`, `referee-c2`, `referee-c3`, `conflict-resolve`, on every runtime | `AGENT_REVIEW_MODEL`, `--effort xhigh` |
| `agent-opencode` | an OpenRouter model (§ Choosing the implementer) |
| `openrouter-c1`, `openrouter-refute-c1` | an OpenRouter model of another family than Anthropic's (§ Cycle 1: two reviewers, two families) |

Both are set in `route`'s env. A job cannot read another job's env, so each job
carries a copy of the one its role runs — `agent-epic` both, and `report` both
as text for its comment — and the structural suite fails when any copy differs
from `route`'s. It pins each Claude job's effort too, `DEV_EFFORT` and
`REVIEW_EFFORT` in `agent-workflows.test.sh`.

**A bug to reproduce is built on the review model.** On a downstream-project
issue the dev model edited the code before writing a failing test and never
wrote `.agent/red-run.txt`, twice (two live runs), and
Collect refused both runs after the model had been paid for. Whether a run
owes a RED run is already one fact the lane reads off the body a human wrote
(§ The issue contract), so that fact, and nothing else, picks the builder:

- **One issue.** `route`'s `implementer` step, after readiness and before the
  pick, turns the contract's `reproduction=true` — exactly that word — into
  the review model at `xhigh`, and anything else into the dev model at `high`.
  It outputs both as `implementer_model` and `implementer_effort`, and
  `agent`'s `--model` and `--effort` read them; `agent` carries no model copy
  of its own. The two models are route's env, never a literal in the step, and
  the structural suite **runs** the step on every value `reproduction` takes
  and several it never does, holding it to exactly those two pairs. An epic
  skips the contract, so its `route` reads the dev model there.
- **An epic.** The orchestrator's `--agents` defines `lot-builder-opus` beside
  `lot-builder` — the same prompt and turn budget, on the review model at
  `xhigh` — and its prompt says to spawn it for a lot whose entry in
  `.agent/plan.json` has `"reproduction": true`, the fact the planner already
  wrote, rather than re-read the briefs. Nothing records which builder the
  orchestrator actually spawned, so `report` says what such a lot was **briefed
  to**, never what built it.

`report` names the model `agent` ran, from route's output.

**A sub-agent's model is its definition's.** `--agents` gives `lot-builder`
the dev model and `lot-builder-opus` and `lot-reviewer` the review model, and
the orchestrator runs `--model` the review model. No
`CLAUDE_CODE_SUBAGENT_MODEL` or `CLAUDE_CODE_SUBAGENT_MODEL_FORCE` is set: the
second would put every sub-agent on one model, and without it the CLI ranks a
call's own model, then the definition's, then that variable — read from the
2.1.284 binary in the downstream-project, not from documentation — while
`Agent(model:*)` in `--disallowedTools` refuses a call naming one. The suite
refuses either variable.

**The CLI must know the model.** The pinned `claude-code-action` installs the
Claude Code version its pin comment states, `# <tag> (installs Claude Code
<version>)`, and the API gates a model on that version: a pin that installed
2.1.260 was refused the review model, and the dev model is unknown to the CLIs
before the floor the suite holds as `MIN_CLAUDE_CODE`. The suite fails when a
pin comment is below that floor or differs from the picker's
`PROBE_CLAUDE_CODE_VERSION`, so the probe and the run claim one CLI. Moving a
model pin means checking the pinned CLI knows it.

**The pick probes the models a run requires** (§ Subscription token
rotation): under the Claude runtime the implementer step's model and the
review model — one model, probed once, for an issue owing a RED run, and both
for an epic, which covers its three definitions — and the review model alone
under OpenRouter, whose implementer is not Claude but whose review loop is.
`agent-warmup.yml` keeps probing both.

## Where each credential lives

**No job holds a write token, a model credential and project code at once.**
`gate.yml` declares `contents: read` because a filled project's Makefile runs
third-party install hooks; a job holding all three lets a compromised
`postinstall` read the model key and push with the write token. The
implementers, and the referees and `conflict-resolve` that copy their sandbox,
do hold a model credential beside the project toolchain — a residual named
rather than solved: a compromised dependency's install script has egress and
could send that credential out. The final gate's legs run the project
toolchain on model-written code too, and hold no model credential and no
write token for it to find.

| Job | Holds | Runs | Permissions |
| --- | ----- | ---- | ----------- |
| `route` | every model credential, referenced in its readiness step to test which are set; the four token slots in its pick step; its own read token for the plan and for reading the `agent-lane` environment | the selector, readiness, the epic planner, the contract, `agent-gate-ready`, the picker — no model, no project code, no install | `contents: read`, `issues: read`, `pull-requests: read` |
| `agent` | `ANTHROPIC_API_KEY` and the token slot `route` picked | Claude Code and the project toolchain | `contents: read`, `issues: read` |
| `agent-opencode` | `OPENROUTER_API_KEY`, and no Claude credential | OpenCode and the project toolchain | `contents: read` |
| `agent-epic` | as `agent` | Claude Code orchestrating one sub-agent per lot | `contents: read`, `issues: read` |
| `review-c1`, `review-c2`, `review-c3`, `review-conflict` | as `agent`, the same slot; no write token | Claude Code `--restricted` over a checkout of the default branch, with read-only `patch-reader` sub-agents (§ The review grant), the patch (or delta, or resolution diff) as text and the event's issue body; the diagnostics, stamp, validator and schema from copies set aside before the model; no project code | `contents: read` |
| `openrouter-c1`, `openrouter-refute-c1` | `OPENROUTER_API_KEY` | `printf` of the event's issue body and one exact `python3 -I .github/agent-openrouter-review review` (or `refute`); no model on the runner | `contents: read` |
| `referee-c1`, `referee-c2`, `referee-c3`, `conflict-resolve` | as `agent`, the same slot | `agent`'s sandbox on the review model, with the project toolchain and no sub-agent; the candidate's `good` stamp, ledger and manifest written by non-model steps from a worktree of the base set aside first | `contents: read` |
| `classify-c1`, `classify-c2` | nothing | one exact `python3 -I .github/agent-review-cycle` over the delta, and git on throwaway indexes | `contents: read` |
| `final-verify-select`, `final-verify-conflict-select` | nothing | the stamp's `vouch`, git on a throwaway index, `make gate-targets` on the parent; nothing applied | `contents: read` |
| `final-verify-pins` | its own token, on the one step that resolves action tags, on a runner nothing model-written ever reaches | `gate.yml`'s `action pins` commands, on the parent | `contents: read` |
| `final-verify-gate`, `final-verify-fallback`, `final-verify-conflict-gate` | nothing | no model: the bytes select hashed, applied to the parent, and one unit of `gate.yml`'s commands, with the project toolchain | `contents: read` |
| `final-verify`, `final-verify-conflict` | nothing | the verdict, from the other jobs' results; no checkout | `contents: read` |
| `synthesis` | nothing | `agent-review-render layout`, `agent-review-cycle`, `agent-review-decide`, `agent-review-synthesis`, and the key-shape scan on its output | `contents: read` |
| `lots` | its own read token, handed to the one step that runs the script | one `python3 -I .github/agent-plan-epic lots` over a checkout of the parent the synthesis decided, and git on a throwaway index | `contents: read`, `issues: read`, `pull-requests: read` — job-wide, since a permission is never step-local; only the epic's closing line uses the last two |
| `body` | nothing — a checkout with no persisted credential | one `python3 -I .github/agent-plan-epic single` over a checkout of the parent the synthesis decided, the candidate it chose and the event's issue number | `contents: read` |
| `publish` | `AGENT_APP_PRIVATE_KEY`, through the `agent-lane` environment; the App token it mints, handed to the push and `gh pr create` only; its own token for the rest | the git subcommands `GIT_ALLOWED` names in the structural suite plus the exact fetch and guard extraction it pins (`MAIN_FETCH`, `GUARD_EXTRACT`), the `gh` ones `GH_ALLOWED` names — the synthesis posted with `gh pr comment` —, `agent-neutralise`, the guards copied from `PARENT`, and the token action | `contents: read`, `pull-requests: write`; the App token: contents and pull requests write |
| `verify-ci` | its own token | `gh run list` on `gate.yml`, polled; no checkout, no action | `actions: read` |
| `report` | nothing else | `gh issue edit --remove-label`, then `gh issue comment`, on every outcome (§ Caps); `GH_REPO` because it has no checkout | `issues: write` |
| `agent-warmup.yml` | the four token slots | the picker in `--probe-only` | `contents: read` |
| `close-done-issues.yml` `close` | its own token | a sparse checkout of the default branch's `agent-close-done-issues` and `agent-issue-brief`, with no persisted credential; one `python3 -I` call per mode, the pull request body on stdin; no model | `contents: read`, `issues: write` |
| `agent-resync.yml` `lanes` | its own token | `gh repo view` and `gh pr list`; no checkout, no action | `pull-requests: read` |
| `agent-resync.yml` `resync` | `AGENT_APP_PRIVATE_KEY`, through `agent-lane`; the App token it mints, for its fetches and pushes; its own token for the reads | git and `gh` only — never a program from the tree | `actions: read`, `contents: read`, `pull-requests: read`; the App token: contents and workflows write |
| `agent-resync.yml` `conflicts` | its own token | `gh api` and `gh pr comment`; no checkout | `pull-requests: write` |
| `gate.yml` `harness`, `gate` | nothing — checkouts persist no credential | `make harness`, the project's `make all` — on a lane pull request, model-written code | `contents: read` |
| `gate.yml` `action-pins` | its own token, on the one step that resolves tags | `.github/scripts/verify-action-pins.sh` and its suite (`AGENTS.md` § Gate) | `contents: read` |

The structural suite asserts each job's **whole** set of static secret
references, and allows exactly one dynamic lookup, the token slot, in each
Claude job — the two Claude implementers and every review and sandbox job of
the loop, `CLAUDE_JOBS` in the suite (§ Subscription token rotation).

`report` exists because no other job of `agent-implement.yml` may hold
`issues: write`, and a
failure nobody is told about is a human waiting on a label that will never move.

**The model implements the body a human labelled, not the live one.** An issue
body stays editable after the label lands, so the contract is validated on the
event snapshot, and each implementer writes that same snapshot to
`.agent/issue-body.md` — an epic's to `.agent/epic.md`, beside the briefs
`route` fetched. The commit records the SHA of that body. The snapshot is
written **after** the checkout, and the ordering is asserted: `actions/checkout`
defaults to `clean: true`, so a snapshot written before it is deleted.

**The residual:** `agent` and `agent-epic` hold `issues: read`, so nothing
*prevents* the model calling the API for the live body — the prompt tells it
not to. `agent-opencode` holds no `issues` permission and denies OpenCode the
web.

**No issue text reaches a `run:` block.** `${{ }}` is substituted into the
script text before bash parses it, so a quote in an issue title ends the string
and what follows executes. Titles, bodies and labels arrive through `env:`, and
the harness fails any `run:` in any job that mentions an issue's title or body.

## The issue contract

**`agent:go` is the only label the lane requires.** The change-class labels it
once read are gone, and the structural suite fails on any file under `.github/`
naming one. What a class used to decide is now decided by whoever can be
trusted with each part.

**`## Tests to land` is required** — on the issue, or for an epic on each lot —
with at least one non-blank line under it, read as an anchored level-2 heading
after `\r` is stripped.

**Whether a RED run is owed is the human's, read off the body.** An exact `##
Reproduction` heading with content under it owes one. Refused before any spend,
because each would otherwise drop a RED run silently or read it two ways:

- **a near miss** — a heading line at any level or indent, in any case, whose
  text starts with `reproduction`, with `repro` or `reproduce` as a whole word,
  or with `steps to reproduce` / `to reproduce`, and that is not exactly `##
  Reproduction`. Lines inside a ```` ``` ```` or `~~~` fence are skipped, and
  so is the French block of a bilingual body — from an exact `## 🇫🇷
  Français`, `## Français` or `## French` heading to the next `#` or `##`
  heading — whose `### Reproduction` mirrors the English one, but only when
  the first exact `## Reproduction` has content. Beside none, or an empty one,
  the French heading is a near miss like any other, since read as nothing it
  would owe no RED run. Route's reader and the epic planner's
  (`FRENCH_BLOCK`) read it alike, and `agent-regressions.test.py` holds them
  together;
- **an empty section** — most often a first line such as `# on staging`, an H1
  that ends the section;
- **more than one exact heading** — route's reader adds every such section up
  and the epic planner's reads the first, so one text would owe a RED run to one
  and not the other;
- **an epic body carrying one at all** — nothing reads an epic's reproduction;
  it belongs in the lot it concerns, which owes its own RED run.

An issue that owes one is reproduced as a failing test first, the run written
to `.agent/red-run.txt` (`.agent/red-run-<n>.txt` per lot in an epic) with its
command and exit status. Collect refuses a run that owes one and has none.
Nothing the model writes can switch the obligation off.

**The commit type is the model's, and grants nothing.** The prompt asks for one
of `feat`, `fix`, `refactor`, `docs`, `test`, `chore`, `perf`, `ci`, alone on
one line in `.agent/commit-type`. Collect reads it before the upload, so a bad
type is refused before either review is paid for; `publish` reads it again, on
its fresh runner, as the authoritative copy. Absent is `feat`; anything but
exactly one of the eight words, trailing newlines aside, refuses with a fixed
message that never echoes the file. Bash drops a NUL byte on `$(< file)`, so
`f<NUL>ix` reads as `fix` — still an allowed word. The type opens the commit
subject and decides nothing else.

## What the model may do

**In automation mode the action grants the model only what `claude_args`
names.** With no permission mode the model can write no file at all — the downstream-project
measured ten permission denials and no `.agent/pr-body.md`. `agent`
therefore passes `--permission-mode acceptEdits --allowedTools "Read,Glob,Grep"`,
and the structural suite pins that grant exactly: an allowlist of flags, an
allowlist of `--allowedTools` entries (those three, plus `Bash(<cmd>:*)`
entries a project adds), an allowlist of the step's `with:` keys, and the exact
`settings` value below. `agent-epic`'s grant is this one plus what building in
lots needs (§ Epic mode); OpenCode's is its own policy (§ Choosing the
implementer).

- **`acceptEdits`** auto-approves file edits, and `mkdir`, `touch`, `rm`,
  `rmdir`, `mv`, `cp` and `sed`, on paths **inside the checkout** only. Writes
  to Claude Code's protected paths — `.git`, `.claude` and the rest of the list
  in the permission-modes docs — are never auto-approved in this mode, and in
  automation mode a prompt is a denial. No write tool is listed, because a
  listed `Write` is not scoped to the checkout.
- **`--allowedTools` only auto-approves.** It is not a sandbox. A compound
  command is split and each part must match on its own, which is why the prompt
  asks for each command on its own, with no pipe and no `;` or `&&` chain.
- **The read fence.** `settings` sets
  `permissions.blockReadsOutsideWorkingDirectories: true`, which stops the
  model's Read, Grep, Glob and LSP tools — and the file commands Claude Code
  recognises in Bash — reading outside the checkout. Without it `Read` reaches
  `/proc/self/environ`, the model's own credential. It fences the model's
  tools, **not** code a granted test command runs.
- **`--max-turns 300`.** It was 40 until a live run finished its work in 43
  turns and the action failed it for exceeding the cap, throwing a complete
  patch away; then 80 until a live run, on the review model with a
  RED run owed, stopped at 81 of 80 with its patch complete but no RED run and
  no body; then 150, until features grew past it and a downstream-project referee ended
  at 151 of 150 — every cap of 150 went to 300 together, the read-only
  readers to 150, the orchestrator keeping 400 (§ Caps).
  The model step's own 70-minute limit still bounds it. A run past its
  cap with no RED run still opens as an unfinished draft: no body is composed
  for it, since the RED run is the only proof the bug was reproduced. The action
  still fails a run that ends normally past the cap, so such a run — a failed
  step whose own result is `success` — counts as finished (§ Salvaging an
  unfinished run).

**The checked-in `.claude/settings.json` loads in CI too** — the action's
setting sources are user, project and local — so its allowlist and its hooks
apply to `agent` and `agent-epic`. That is an accepted surface, decided by a
human rather than closed: `gh issue` is auto-approved, so the model can read an
issue body edited after the label landed (the prompt forbids it; nothing
prevents it); `git fetch`, `terraform init -backend=false` (that exact command only) and
`.claude/bin/codex-run` are auto-approved; the job has no egress restriction. **Whether a Bash subprocess
inherits the model credential has not been verified.** A project that widens
that allowlist widens these jobs with it.

**The subprocess scrub is pinned off.** `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`,
enabled, was observed forcing permission mode `default` in CLI 2.1.260 — read
from the binary in the downstream-project, not from documentation, and not re-checked on
the CLI the pinned action now installs — which silently cancels
`acceptEdits`. The pinned `action.yml` computes it as
`env.CLAUDE_CODE_SUBPROCESS_ENV_SCRUB || (inputs.allowed_non_write_users != ''
&& '1') || ''`: an env value of `"0"` or empty leaves it off, any other
non-empty value turns it on, and so does a non-empty `allowed_non_write_users`.
The suite refuses every one of those, in every env block of the workflow, the
model step's inputs and `.claude/settings.json`.

**A sanitiser runs right after the model**, in all three implementers. A
granted test command runs code the model just edited, and that code can write
`$GITHUB_ENV` and `$GITHUB_PATH` for every later step. The `sanitize` step
mirrors the pinned action's own "Re-prepend system bin dirs to PATH" step: it
runs under `/bin/bash` by absolute path, re-prepends `/usr/bin` and `/bin`, and
clears `BASH_ENV`, `LD_PRELOAD` and the other loader variables for later steps.
It is **partial** — `BASH_FUNC_*%%`, `SHELLOPTS` with `PS4`, `LD_AUDIT`,
`GIT_*` and a `sudo` rewrite of `/usr/bin` all survive it — and not
`continue-on-error`. The boundary the lane relies on is `publish`, on a fresh
runner.

**Collect is a tripwire, not a guard.** Before anything is uploaded it refuses
a symbolic link anywhere under `.agent/` (`grep -r` skips one met in recursion,
while upload-artifact follows it), then scans everything under `.agent/` and
the staged diff read as `--text` for an Anthropic or OpenRouter key shape,
`sk-ant-…` or `sk-or-…`, not preceded by a letter, digit, `_` or `-`.
`.agent/issue-body.md` is removed first: no job reads the artefact's copy, and
a key a human quoted in the issue is not the model's leak. `publish` runs the
authoritative copy on its fresh runner. The message names where, never the
match. Any encoding — base64, a split — passes, and a patch that legitimately
carries the shape, a fixture included, is refused.

**What a test grant costs.** Once a test grant exists (§ Bootstrap, per
repository, step 6), test code the model edited runs in a job holding a model
credential, with the scrub off, outside the read fence, with egress. At that
point the key-shape tripwire is the only barrier between the credential and the
pull request, and it is beaten by any encoding. What limits it is who can open
and label an issue.

## Choosing the implementer

By default an `agent:go` issue is implemented by Claude Code. An issue may
instead be implemented by **OpenCode**, pinned to 1.18.33, through
**OpenRouter**, chosen by label and read by `.github/agent-select-runtime`
before anything is paid for:

- `agent:runtime:openrouter` selects OpenCode; `agent:runtime:claude`, or no
  runtime label, selects Claude Code. Two runtime labels, or any other value,
  are refused.
- `agent:model:<id>` names the OpenRouter model. At most one, and refused under
  the Claude runtime, whose models are pinned (§ Which model runs where).
- **Every model must be an entry of `.github/agent-openrouter-models`.**
  Without a model label, `OPENROUTER_DEV_MODEL` is used, and it must be an
  entry too; else the file's first entry. A label anyone with triage access can
  apply is not a way to choose what the key is billed for, and the file sits in
  the deny core with the rest of `.github/`.

A refusal is reported on the issue **even on a clone that is otherwise
unconfigured**, where a plain `agent:go` exits quietly: a malformed label is
somebody's mistake about this lane, not a fresh clone's default state. An epic
carrying `agent:runtime:openrouter` is refused (§ Epic mode).

**What it needs:** `OPENROUTER_API_KEY` **and** the Claude credential, since
review before publish is Claude Code on the review model either way; readiness
refuses the runtime with a
problem on the issue unless both are set. Cost control belongs on the OpenRouter
key's own spend limit. `steps: 80` caps the build agent's model steps as
`--max-turns` does Claude's; neither bounds tokens.

**How it runs**, in `agent-opencode`:

1. The tree is refused if `opencode.json`, `opencode.jsonc` or anything named
   `.opencode` exists anywhere in the checkout: OpenCode merges those over the
   policy below and executes the plugins under `.opencode/plugins/` at startup.
   The write boundary refuses a patch adding one.
2. The platform package `opencode-linux-x64@1.18.33` is installed with
   `--ignore-scripts`, no secret in its environment, before any toolchain step:
   the `opencode-ai` wrapper's binary is a stub until its postinstall copies the
   real one in. The binary is checked against a sha256 pinned in the workflow,
   computed in the downstream-project from that package.
3. After every toolchain hook, the `opencode-binary` step checks that sha256
   again and refuses a `~/.opencode`, which cannot be moved. It is a step of
   its own, without `continue-on-error`, and the structural suite holds it
   immediately before the model step: a refusal inside the model step would be
   carried on past and salvaged as a draft (§ Salvaging an unfinished run).
   The implement step then runs that binary by path, not through `PATH`, and
   points OpenCode's config, data, cache and state directories at a fresh
   `mktemp -d`: each is a file a hook could have planted under `~`.
4. `opencode run --model openrouter/<id> --format json`, with the Claude step's
   prompt word for word — the suite compares them — plus a note on the shell
   rules. The policy is passed inline as `OPENCODE_CONFIG_CONTENT`: `"*":
   "deny"` **first**, since rules match last-wins in key order; `read`, `glob`,
   `grep` and `edit` allowed; the web, sub-agents, skills, LSP, questions and
   files outside the checkout denied; bash denied until a project adds a test
   command. `OPENCODE_DISABLE_PROJECT_CONFIG` and
   `OPENCODE_DISABLE_CLAUDE_CODE` are set, so no project config or `CLAUDE.md`
   loads. The provider's package and base URL are pinned in that config, and
   `OPENCODE_DISABLE_MODELS_FETCH` keeps the catalogue baked into the binary,
   so a fetched or planted catalogue cannot redirect the key and the prompt.
   The cost: a model added to the allowlist must also be in that baked
   catalogue. `extraBody` carries `"provider": {"data_collection": "deny"}`,
   with the limit § Cycle 1: two reviewers, two families names.

Never `--auto`, `--yolo` or `--dangerously-skip-permissions`; the suite refuses
all three. **The pull request is opened as a draft**, finished or not, and the
issue comment names the runtime and the model: nothing on this path has run
live on this repo, and the draft is the checkpoint until one has. `publish`
holds the one draft rule for every implementer — OpenCode, or a model step that
did not finish (§ Salvaging an unfinished run).

**Weaker than the Claude path**, stated rather than implied equal:

- **No sandbox.** The policy is the whole of it: no `--restricted`, no
  `acceptEdits` confinement, none of the `.claude/` hooks.
- **A bash pattern cannot pin a directory.** OpenCode matches each command of a
  line on its own and never matches `cd`, and a redirection is not a command.
- **An allowed command runs code the model writes**, with `OPENROUTER_API_KEY`
  in its environment and the runner's network. The Claude credential is not on
  that runner at all.
- **One directory outside the checkout is open by design**: OpenCode's own
  tool-output directory, where it saves output too long to return — here inside
  the fresh `mktemp -d`.
- **What OpenCode sends is whatever it reads.** Every file the model reads in
  the checkout goes to OpenRouter and the provider serving the model. That
  egress is accepted by a human decision, with the same `data_collection` limit
  as the OpenRouter reviewer; no key, no runtime, nothing sent.

## Diagnostics

The job log shows totals — a denial count, `is_error: true` — and none of the
text that says why. So every model job copies `.github/agent-diagnose` out of
the checkout **before the model runs**, since the model may edit the checkout,
and runs that copy after the model step, on success or failure alike. It writes
the job summary and an artefact kept 7 days: `agent-diagnostics` for the
implementers, and one per Claude job of the review loop, named after it —
`diagnostics-review-c1`, `diagnostics-referee-c2`,
`diagnostics-conflict-resolve` and the rest — so a later cycle never
overwrites an earlier one's. The artefact upload is `continue-on-error`, so a
diagnostic cannot fail a paid-for run. It also writes
the run's result subtype, when it is a lowercase word of at most 40
characters, as the step output `subtype` — the implementer's `stop_reason`,
which words an unfinished run's note. In `agent` and `agent-epic` it also
feeds the `finished` step (§ Salvaging an unfinished run), so there it runs
**before** Collect, and is itself `continue-on-error`: a diagnostic that fails
must not stop Collect salvaging the tree, and with no subtype `finished` reads
the runner's outcome alone. In `agent-opencode` it stays after Collect, since
nothing there reads it. Under OpenCode the stream reduction assigns `error`
when an error event arrived and `no_error_event` otherwise, and only `error` is
written out: `no_error_event` is the absence of a result, which is also exactly
what a run killed at its time limit leaves, so the note says no result was
recorded, as it does for a Claude run stopped the same way.
`diagnostics.json` keeps it.

What it keeps, as a human accepted it:

- the model that ran, every model that served a request (a sub-agent's
  included), the result subtype, `is_error`, turns, cost, the API status;
- which token slot served the run, as its index, never the token;
- the run's usage: input tokens (cache reads and writes included, every model
  that served the run summed, sub-agents too), output tokens, wall seconds and
  cost;
- the run's own error text when it errored, clipped to 2000 characters;
- every permission denial, its input clipped to 300;
- the tool timeline — each call's name and its command, file path or pattern,
  clipped to 200, a sub-agent call with its type and any model it asked for, a
  call made inside a sub-agent marked `↳` — and the tool results that errored,
  clipped to 300.

**It is where a review-loop job's usage comes from.** Beside
`diagnostics.json` it writes `usage.json`, the usage alone in the review
envelope's shape, **only when every token count and the wall time were read**:
a missing, negative or non-numeric input or output count is unknown, never 0,
and a partial total — one served model or one OpenCode step with no count — is
unknown rather than summed as complete. A review job's stamp writes that file
into its envelope, and a referee's and the resolver's reach the synthesis
through their diagnostics artefacts; with no `usage.json` every figure is
stamped `null` (§ The synthesis comment). The model never writes its own
usage, but the execution file the figures come from is one its code could
rewrite, so they are an estimate, never a bound. On a subscription-token run
there is no per-token bill (§ Caps), and the cost is the CLI's own figure.

Under OpenCode it reads the NDJSON event stream into the same shape, and
OpenCode's stderr for the `permission requested: …; auto-rejecting` lines, which
`run` never puts in the stream. Neither file is uploaded. The stream is not a
versioned contract: a malformed line or an unknown event type is skipped.

It **never** uploads the raw execution file, which holds every tool input and
output unmasked. **What it keeps is still model-controlled text, readable by
anyone who can read the repository's Actions runs.** Control characters become
spaces and every `sk-ant-…` and `sk-or-…` shape is redacted, in that order — so
a key the model split with a newline becomes two words, and only the first is
redacted. A denied `Write`'s input starts with the file's content, so a secret
the model tried to write can appear in its first 300 characters. The summary
renders that text inert: code spans and fences longer than any backtick run in
them, `<` and image syntax escaped in plain text, `|` escaped in table cells.

## Review before publish

**Every run that finished is reviewed, refereed and gated before its pull
request exists, and the pull request opens ready only when that completed.** A
single issue's patch and an epic's assembled patch go through the same loop:
two reviews in parallel from two model families, a cross-challenge, a referee
on the review model that checks every finding against the code and fixes what
survives, up to two more cycles on what the fixes changed, a gate on the exact
tree and parent being published — then **one push** and **one synthesis
comment** saying which reviewer found what and what became of it. Ported from
the downstream-project by this repo's issue #46 and PR #47; the places this repo's code differs are named
below.

It approximates the local `full-review` (`AGENTS.md` § full-review); it is not
its equivalent. Cycles 2 and 3 are the review model alone, the OpenRouter
reviewer has no repository tools — it reads what the script sends it and
nothing else — and no human referees the referee. An epic's per-lot review
inside `agent-epic` is unchanged (§ Epic mode); this loop reviews the
assembled diff.

### The job graph

Actions has no loops, so the cycles are unrolled into jobs:

```
implementer → [review-c1 ∥ openrouter-c1] → openrouter-refute-c1 → referee-c1 → classify-c1
            → review-c2 → referee-c2 → classify-c2 → review-c3 → referee-c3
            → final-verify-select (no model: the newest vouched candidate on the current default branch; applies? the units)
              → final-verify-pins ∥ final-verify-gate (a runner per unit) → final-verify-fallback (a unit failed) → final-verify
              ↳ on conflict: conflict-resolve → review-conflict (the resolution diff only)
                → final-verify-conflict-select → final-verify-conflict-gate (a runner per unit) → final-verify-conflict
            → synthesis (no model, no secret: decides the candidate, its parent, degraded and draft)
            → body | lots (on that candidate and parent) → publish (ready | draft; posts the synthesis) → verify-ci → report
```

**Each step is a job on a fresh runner**, never a step in a job that loops,
because a model that shares a runner with the next one can neutralise it: a
gitignored settings file, a planted `.mcp.json`, an edit under `~/.claude` or a
pre-written review file is already in place for it. None of that exists on
another runner. It also keeps each job's diagnostics reading that job's own
execution file.

What moves between jobs is artefacts, each in a shape
`.github/agent-review-schema.json` fixes — version 1 — and checked by
`.github/agent-review-validate`, a non-model script, before anything reads it:

- **an envelope** per review — the reviewer (`id`, `provider`, `model`,
  `family`), the cycle and scope (`full`, `delta` or `conflict`), the
  `base_sha` and `patch_sha256` it reviewed, its findings (each an id, a
  severity `must`, `should` or `consider`, a path and a line in the patched
  tree, a one-sentence claim and the failure it produces), and its usage;
- **verdicts** — the OpenRouter model's refutation of the cycle-1 Opus
  findings, one `upheld`, `refuted` or `needs_human` per finding id with its
  reason;
- **a fix ledger** — the referee's, one disposition per finding id (`fixed`,
  `refuted`, `deferred`, `needs_human`) with its reason, the files it touched
  and, for a duplicate, the id it duplicates;
- **a candidate** — `candidate-c<n>`, shaped like `agent-patch`: the
  cumulative binary diff against the base, the implementer's `pr-body.md`,
  `commit-type`, claims and RED records carried over, the fix ledger, and a
  manifest stating its cycle, its patch's and the previous patch's hashes, the
  attribution check's answer, and a status, `good` or `invalid`.

The validator implements only the JSON Schema keywords the schema uses, and
refuses a schema using any other when it loads it; after the schema it applies
the checks a schema cannot state — unique ids, a finding id carrying its
reviewer's, a reviewer's cycle, scope, provider and family agreeing, an
OpenRouter reviewer never of the `anthropic` family, a `good` manifest with
attribution `ok`. Its messages never quote the document.

**What a model could forge is never written by the model.** `reviewer`,
`usage`, `base_sha` and `patch_sha256` are stamped after the model step by
`.github/agent-review-stamp envelope`, run from a copy set aside before the
model, from the job's own inputs and `agent-diagnose`'s `usage.json`; of the
model's file it keeps the findings alone, renumbered under the reviewer's id
and clipped. The OpenRouter script stamps its own envelope the same way, since
no model runs on its runner. The same script normalises a referee's ledger
(`ledger`), writes a candidate's manifest (`manifest`) and checks one before a
gate applies it (`vouch`). **It normalises what the model wrote to the schema
rather than failing the review on it**: a path absolute under the checkout is
made relative, and one that still cannot be a repository path becomes
`(no path)` on a finding and is dropped from a ledger entry's files; an empty
claim becomes `(no claim given)` and the like. **Telemetry never fails a
review**: with no `usage.json` every usage figure is stamped `null`, which the
schema allows (§ Diagnostics).

Findings, verdicts, ledger reasons and refutations reach the next model as
untrusted, quoted data, laid out by `.github/agent-review-render inputs` under
headings the job wrote; a finding the ledger handed leaves out is printed as
having no disposition recorded. The raw prose reviews are kept as artefacts
for 90 days and never posted.

### Cycle 1: two reviewers, two families

**`review-c1` is a Claude run on the review model**, and it reads; it never
runs anything. It checks out the default branch with `persist-credentials:
false`, downloads the implementer's artefact outside the checkout, and copies
only the patch into `.agent-review/`. The issue body beside it is **rebuilt from
the event**, never taken from the artefact: the implementer wrote that copy,
and could have rewritten the issue to steer its own review. For an epic, the
lot briefs come from route's `agent-epic` artefact, and the prompt asks for
each lot against its brief as well as the whole against the epic. Its
diagnostics script, stamp, validator and schema are copied out of the checkout
before the model runs, since the model may write anywhere in it, and run only
from those copies.

- **The grant is `--restricted --strict-mcp-config`**, read-only, with one
  read-only sub-agent it may hand parts of a large patch to, 300 turns and a
  100-minute model step in a 210-minute job — § The review grant has all of it,
  and what a review that did not finish leaves. The cap went to 150 after a
  live review of a five-lot diff finished in 67 turns against a cap of 60 and
  the action threw the finished review away, and to 300 with every other cap
  of the lane (§ Caps).
- **It authenticates on the slot `route` picked**, or the key, like every
  Claude job of the run (§ Subscription token rotation). No review job holds a
  write token.

**`openrouter-c1` runs beside it, from another model family**, and is not a
Claude Code run: `.github/agent-openrouter-review review`, stdlib Python from
the trusted default branch, sends **one** chat-completions request and writes
an envelope; no model runs on the runner and the remote model has no tools.
The family is enforced, not conventional: `OPENROUTER_REVIEW_MODEL` must not be
an `anthropic/` model — read without whitespace, in lower case and with
OpenRouter's `~` alias prefix stripped — or `route` refuses the run before any
spend; the script refuses it again (`REFUSED_FAMILY`), and the validator
refuses an OpenRouter envelope of the `anthropic` family. The model must also
be an entry of `.github/agent-openrouter-models`, read from beside the script;
unset means the first entry.

- **One strict structured request.** The reply is asked for as
  `response_format: json_schema`, strict, with `provider.require_parameters:
  true`, so a provider that cannot honour the schema refuses the request — an
  HTTP 400 or 404, a failed step — rather than answering in prose; the reply is
  then checked against the schema's limits again before anything is written.
- **It follows no redirect.** urllib re-sends a POST answered 301, 302 or 303
  as a GET to the new host with the `Authorization` header still on it, so the
  script's opener follows nothing, and any 3xx is a failure, redacted, with
  nothing written.
- **Usage is stamped from the response**, and a token count or cost the
  provider omits or malforms — a cost too large for a float included — is
  `null`, unknown, never 0.
- **The request timeout is `TIMEOUT_S`**, and each OpenRouter job is bounded
  at 25 minutes.

**What it sends is what that model can see, and nothing else** — an egress a
human accepted: the issue body the label authorised, for an epic each lot brief,
the patch, `AGENTS.md`, and the current content on the default branch of every
file the patch touches that exists in the checkout. The patch and those files
leave for OpenRouter and the provider serving the model.

- **Nothing required is truncated.** A patch over `PATCH_CAP`, or an issue,
  briefs, patch and `AGENTS.md` together over `CONTEXT_CAP`, makes the step
  write `skipped` with the reason and exit 0: a reviewer shown half a patch
  reviews a patch nobody wrote. A touched file is whole or left out — over
  `FILE_CAP`, or past the budget — with a note in the request.
- **The touched paths are git's**, from `git apply --numstat -z` run forwards
  and reversed (`.github/agent-openrouter-paths`), so a rename's pre-image and
  post-image are both read and a hunk line shaped like a header pulls nothing
  in. A patch git rejects gets no file content at all, with a note, and so does
  every patch when git is not on `PATH`.
- **A path is read only as a regular file inside the checkout.** `..`, an
  absolute path, any `.git` component in any case, anything resolving outside,
  and a symbolic link anywhere on the path are refused, noted, and never
  followed.

**Where the content may be kept.** Both requests set `"provider":
{"data_collection": "deny"}`, which excludes providers that may train on it.
It does **not** promise the prompt is not retained: that is `zdr: true`, which
is not set, and nobody has checked that the default model has a
zero-data-retention endpoint.

**The job is its argv, its env and one secret**: `contents: read`, a checkout
with no persisted credential, the issue body rebuilt by a step that holds no
secret, and one exact `python3 -I` invocation with `OPENROUTER_API_KEY` and
`OPENROUTER_REVIEW_MODEL` — the structural suite holds the step's env to
those two. The script's `OPENROUTER_BASE_URL` and `OPENROUTER_TIMEOUT_S` exist
for its own suite, which runs it against a local fake server: in the workflow,
either would send the patch and the key wherever it named, or change the
bound.

**`openrouter-refute-c1` then challenges Opus's findings**, with
`agent-openrouter-review refute`: the same request shape and context, plus
Opus's findings, and a verdicts file back — `upheld`, `refuted` or
`needs_human` for every finding id, with its reason. It runs only when a
referee will. The cross-challenge in the other direction is the referee's: it
upholds or refutes each OpenRouter finding with the code and the tests in hand.

**No key is a lane that still works, on one family.** With no
`OPENROUTER_API_KEY`, both modes write `skipped` and exit 0, and the loop runs
on the review model alone; the synthesis opens on a **Single model family**
banner. Which of the two a step wrote is read off its artefact by the jobs
after it, never off a line it printed: `agent-review-decide` reads the
`skipped` marker beside the job's success, so `report` never claims a review
that skipped itself. A failure **during** a configured run — a model off the
allowlist, a key with whitespace in it, an HTTP error, a reply breaking the
schema — exits 1 with the reason redacted: a failed step, and a degraded run
(§ Degraded, not lost).

### The review grant

What `review-c1`, `review-c2`, `review-c3` and `review-conflict` may do, and
what one that did not finish leaves. The four are pinned alike.

**`--restricted` and `--strict-mcp-config`.** `--restricted` removes the
built-in tools that run commands or code, confines the file tools to the
working directory, and loads no user, project or local settings — so neither
the checked-in `.claude/settings.json` nor its hooks apply, nor the read fence
the action writes into user settings, which is pinned identically only so the
model steps cannot drift. `--strict-mcp-config` with no `--mcp-config` loads no
MCP server. The structural suite holds the step's `with:` keys and its
`claude_args` flags to allowlists — `--agents` now among the flags — so a
`--tools`, `--settings`, `--mcp-config` or `--add-dir` fails.
`--allowedTools` is exactly `Read,Glob,Grep,Agent(patch-reader)`, and the
`Bash` in `--disallowedTools` is a second statement of what `--restricted`
does, not the mechanism. No review job holds a write token.

**A review may hand parts of the patch to one read-only reader, and waits for
every one.** A live run handed a review a 19 679-line
patch; it gave it to eight `general-purpose` sub-agents in the background,
ended in 144 seconds and wrote no envelope, so the run carried no review.
Denying `Agent` outright would trade that failure for another, since one
reviewer reading the whole of a large patch runs out of turns. So each review
delegates the way `agent-epic` does:

- **`--agents` defines exactly one sub-agent, `patch-reader`**: the review
  model at `high`, at most 150 turns, tools exactly `Read`, `Glob` and `Grep`,
  and a prompt that reports its findings to the reviewer as its reply and
  writes and changes nothing. The reviewer stays the only writer of
  `envelope.json` and `review.md`; the suite pins the definition whole.
  `high`, not the reviewer's `xhigh`: a reader reads one part and reports,
  and the reviewer, still at `xhigh`, judges. On a downstream-project run one review
  spawned 18 readers at `xhigh` and hit the subscription's session limit
  with no review written.
- **`--disallowedTools` refuses every other agent type** — `agent-epic`'s
  list: every built-in type and every project agent under `.claude/agents/` —
  and any `Agent` call naming a model, an isolation or `run_in_background:
  true`.
- **The model step's `env:` sets three variables**:
  `CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1`, every sub-agent in the foreground,
  so the reviewer's turn waits for it; `CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH=1`,
  no reader spawning its own; `CLAUDE_AGENT_SDK_DISABLE_BUILTIN_AGENTS=1`, no
  built-in type. On the step, not in `settings`: the action writes that input
  to the user settings file, which `--restricted` ignores.
- **The prompt says when and how.** A patch over 3000 lines is split into at
  most six parts of about equal size, whole lots in each when there are
  briefs, handed to readers in a single message with the file, the line range
  and the brief. The reviewer checks each reported finding against the patch
  and the default branch before keeping it, reads itself any part whose reader
  failed, and writes its two files once every report is in. Both figures are
  the downstream-project's — the threshold sized from its single-reviewer runs, the cap
  from the run above — not measured here. The cap is a trade: a part's size
  is no longer bounded, so a very large patch hands each of the six readers a
  larger range within the same 150 turns. A reader is told to name any part of
  its range it did not read, and the reviewer reads itself any part whose
  reader failed.

**A review that did not finish says so.** The model step carries
`continue-on-error` and a 100-minute limit of its own — more than its own 300
turns need at the rate § Caps measures, since a delegated review is two passes
in series, the readers and then the reviewer's check of their findings, and
the readers' turns run in its wall time — in a 210-minute job that holds it,
the one retry on the alternate slot at the same limit (§ Subscription token
rotation), and the salvage margin, so the steps after it still run.
The implementer's `finished` step follows, byte for byte: `true` for the
runner's `success`, or for a `failure` whose own result is exactly `success`,
which is how the action reports a run that ended past `--max-turns`
(§ Salvaging an unfinished run). The stamp and the envelope's upload run only
for a finished review, so one that wrote its envelope past its cap is stamped
rather than lost. One that did not finish fails the job at its last step,
naming the model step's outcome and result; one that finished with no envelope
fails at the stamp, which refuses a missing file. Either way the job fails,
the run is degraded and its pull request a draft (§ Degraded, not lost), and
the synthesis lists the step under **Not reviewed** with what that means: none
of its findings reached the comment, so what it was handed went unreviewed by
it. The deciding and refusing steps sit outside a review job's `run:`
allowlist and are pinned whole instead; both read only the runner's outcome and
the diagnostics' subtype.

**What a reader can read** is what its reviewer can — the checkout of the
default branch and the files copied into `.agent-review/` — with the same three
tools; the model credential is in the environment, which no file tool reaches.

### The referee

**`referee-c<n>` gives the main agent's role to a sandboxed run of the review
model.** It copies `agent`'s sandbox: `contents: read`, the project's toolchain
block, `agent`'s grant entry for entry and its read fence, on the review model,
with no git command, 300 turns, and a 70-minute model step in an 85-minute job.
It applies the previous candidate — the
implementer's patch in cycle 1 — to the base, reads every finding of the cycle
(both envelopes and the verdicts in cycle 1, the one review-model envelope
after, plus every earlier finding still open, carried forward), checks each
against the code and the tests, fixes what survives, and writes a fix ledger.
**Every input finding id gets one entry**, a missing one counts as
unresolved, a `consider` may only be `fixed`, `deferred` or `refuted`, and
`needs_human` is a trade-off the referee must not settle. A refutation is the
referee's judgement, recorded with its reason and shown in the synthesis; the
next cycle's reviewer sees the rejections and may raise one again.

**A referee that finished past its turn cap keeps its candidate.** Each
referee and `conflict-resolve` takes the implementer's salvage: its model step
carries `continue-on-error`, and a `finished` step — the implementer's, byte
for byte — decides from the runner's outcome, or a `failure` whose own result
is exactly `success` (§ Salvaging an unfinished run). Assembly, the ledger, the
`good` stamp, the candidate's upload and the invalid-candidate refusal run only
for a finished run; one that did not finish fails the job at its last step, its
candidate unassembled, and `final-verify` takes the last good one. The cap was
100 until a live run where `referee-c1` finished its work
in 104 turns, the action failed the step, and with no salvage the candidate was
never assembled; then 150, until a downstream-project `referee-c1` ended at 151 of 150
with its candidate unassembled (§ Caps).

**A referee may delegate its reading, to one reader and nothing else.** A
downstream-project referee ended at 151 turns of 150 on a nine-lot epic, its candidate
unassembled. So past eight findings, or a candidate over 3000 lines, it groups
the findings by the files they name, at most six groups, and hands each to a
`finding-reader` in one message: a sub-agent defined in `--agents` on the
review model at `high`, 150 turns, with the file tools alone, which checks each
finding against the code and reports a verdict with its evidence, and writes,
runs and changes nothing. The referee checks every verdict before it acts — a
reader's verdict is a claim like the finding — settles itself any finding whose
reader failed, and alone fixes, runs commands and writes the ledger. Its own
Bash grant is never inherited: `--disallowedTools` is `agent-epic`'s Agent list
— every built-in type, every project agent under `.claude/agents/`, and any
call naming a model, an isolation or the background — so `finding-reader` is
the only agent type left, and the three sub-agent variables of § The review
grant are set both in its `settings`, beside the read fence — a referee runs
without `--restricted`, so the file loads — and on its model step, as the
reviews carry them. `conflict-resolve` spawns none: the same Agent list, with
no reader defined. The suite pins all of it as equalities.

**The shell returns to the checkout root after every command.**
`CLAUDE_BASH_MAINTAIN_PROJECT_WORKING_DIR`, `agent-epic`'s fourth variable,
is set on each referee and on `conflict-resolve`, in `settings` and on the
model step alike, so a `cd` one command made never leaks into the next: a
downstream-project `referee-c1` had 11 commands denied, issued from the directory an
earlier `cd` had left it in, and a grant's prefix matches the command as
typed, not where it runs. The harness pins it in both places.

**A referee runs only the tests it touched, then the checks tests do not
make.** A downstream-project referee ran the whole front-end suite twice, its typecheck
three times, the build and the lint, and another ran its whole test suites
repeatedly — turns and minutes spent re-proving what comes later anyway:
`final-verify` runs every suite and the whole gate on the whole tree before
publish (§ The final gate, on the default branch being published), after any
further review cycle and, for `conflict-resolve`, after `review-conflict`. So
each referee's and `conflict-resolve`'s prompt says, while fixing, to run
only the tests of the files and packages changed — the granted test command,
given those files or packages — never a whole suite where the command can be
scoped, and never a lint over the whole tree; and, before finishing, the
checks a targeted test does not make: each granted build command, and each
granted lint command on the files changed. A targeted test checks no type and
compiles none of the code that imports what changed, and a candidate red at
`final-verify` costs every fix of its cycle — the fallback gates the
implementer's patch, and the conflict path has no fallback at all. Which
commands those are is the project's, in `.skeleton/project.json`'s
`command_permissions`; with none granted, the referee has nothing to run. The
implementers keep the plain "run the build and the lint before you finish",
since their candidate is reviewed before any gate runs. The harness pins the
sentence in all four prompts.

**No command beyond `agent`'s grant — not even `make check-docs`.** Every
command a referee or `conflict-resolve` may run comes from
`command_permissions`, through `agent`'s grant; the suite refuses any other,
`make` above all. The downstream-project granted its referees `make check-docs`, and an
exact grant stops an injected argument, not an injected file: under
`acceptEdits` the referee can write a root `GNUmakefile` or `makefile`, or edit
`skeleton.mk` or the script the target runs, and the granted command then runs
its code on a runner holding the subscription token — for a project with no
`command_permissions`, the referees' first way to run code at all. That is
what any granted command is, a test command included, so a project that wants
`make check-docs` there grants it in `command_permissions`, knowingly, beside
its tests. The prompt says the commands it may run are exactly the ones its
grant lists, and that it reads with the file tools, never `cat` or `grep` in
Bash. No git command is granted, `git diff` included: the change it starts
from is handed over as `.agent-referee/candidate.patch`, and a `.git/config`
the model wrote could make git run a program.

**The scripts it runs on model-written code are set aside first.** Before the
model, a referee adds a worktree of the base under `$RUNNER_TEMP` and runs the
write boundary, the migration check, `agent-plan-epic attribution`, the stamp,
the renderer and the validator from it, by absolute path, with the commits it
judges recorded as step outputs. A test the patch adds can rewrite any file on
that runner, so what is decided there is an early refusal, not a boundary:
`publish` re-runs the boundary, the migration check and the tripwire on a fresh
runner, each from the commit it builds on.

**The ledger is normalised** by `agent-review-stamp ledger`: an id the referee
was not handed, a second entry for one id, or a disposition outside the four is
dropped, so it counts as unresolved; a `duplicate_of` is followed to its root,
so a chain files under the root and a loop's members become roots; the cycle
is the job's.

**A candidate is `good` only by a non-model step**, run after every referee
rather than once at `publish`, so a refusal costs one cycle rather than the
whole loop: the patch applies to its base; `agent-write-boundary` accepts it;
the migration check passes against the base and the default branch; for an
epic, `agent-plan-epic attribution` finds every path an integrator path, a
built lot's or an honoured claim — the check `lots` runs, here with no token;
and the key-shape tripwire is clean over the candidate and its text diff. An
`invalid` candidate uploads its manifest alone — its patch may hold the very
shape the tripwire refused — and fails the job.

### Further cycles, and who decides them

**A script decides, from the diff — never the referee.** A referee declaring
its own fixes harmless is the self-classification `AGENTS.md` § Review cycle
refuses. `classify-c<n>` derives the delta from the previous candidate to the
new one — both applied to the base in throwaway indexes, the two trees diffed —
runs `.github/agent-review-cycle` over it, and uploads `delta-c<n>`: the delta,
the cycle rendered for the next reviewer, the findings carried forward, and its
whole answer as `verdict.txt`. The script's header is the rule; in short:

- **Another cycle is owed** when the delta touches a `production` file, or
  touches in any way a `test`, `fixture` or `generated` path that exists in the
  previous candidate — the tree the last reviewer read — or at the base; or
  when a `must` survives as refuted, deferred or unresolved. A test or
  generated file new in this candidate, and docs, owe none. The delta is read
  whatever the envelopes raised, so a consider-only review over a production
  delta still owes a cycle, within the cap.
- **A `fixed` is checked against the delta, by the finding's own path.** A
  `must` or `should` the ledger calls `fixed` is read as unresolved when the
  delta does not change the path in the finding's envelope, which the referee
  does not write; the ledger's `files` are the referee's word and only stand in
  for a finding with no path. Such an id is reported on an `unverified=` line.
- **A refuted `must` still owes a cycle**, within the cap: the referee's word
  ends a `should`, as it does locally, and a fresh reviewer sees the
  refutation of a `must`. At the cap a `must` still surviving is listed on
  `contested=`, and the pull request is a draft — otherwise a referee could end
  the loop by refuting everything.
- **What a cycle leaves open is carried forward.** Every member of a `must`
  or `should` group still surviving — unresolved, deferred, a refuted `must`,
  an unverified `fixed` — goes to `carried.json`, which the next referee is
  handed beside its own findings and the next classifier reads as its own, so
  a later cycle can settle it. Every id ends on its latest disposition.

The answer is one `next` and one `reason`, first match wins in this order:
`cap`, `refuted_must`, `deferred_must`, `delta_rereview`, `no_findings`,
`needs_human`, `delta_no_rereview`. The workflow reads the pair and nothing
else, and a pair outside the script's seven fails the classifier, which the
synthesis then reads as a failed step.

**`review-c2` and `review-c3` are the review model alone, on the delta**, as
restricted as `review-c1`, handed the delta, the whole candidate patch and the
previous cycle rendered; `referee-c2` and `referee-c3` follow as in cycle 1.
Cycle 3 has no classifier: the synthesis asks the same script of the last
cycle a referee ran.

**The class map, `.github/agent-review-classes`, is the project's.** One
`<class> <glob>` a line, the classes `production`, `test`, `fixture`, `docs`
and `generated`; the first line that matches wins, and a path no line matches
is `production`, the class that owes a cycle, so a missing line costs a
review and never skips one. A glob is Python's `fnmatch`, where `*` crosses
`/`. A `production` line matches case-folded — NFKC, then Unicode casefold —
and every other class case-sensitively, since folding only widens a match and
only the class that owes a cycle may be widened. The seed ships conventions
common across ecosystems and no path of any one project:

- **Agent and harness instructions are production** at every depth —
  `.claude/`, `.codex/`, `.agents/`, `.opencode/`, `.cursor/`, the instruction
  files by exact stem — listed before `*.md` reaches them.
- **Tests are classed by file name, never by directory**, since a test
  directory also holds what decides what every test does: runner
  configuration, setup and helpers — `conftest.py`, `pytest.ini`,
  `pyproject.toml`, a Jest or Vitest config or setup, a spec helper — are
  production, listed before `fixture` and `test`.
- **A Markdown file the project loads at runtime** — a prompt, a template, a
  rule an agent reads — is behaviour: list it as `production` above the docs
  lines, or an edit to it ends the cycles as prose would.
- Under `docs/`, only prose extensions and images are `docs`: a `docs/conf.py`
  or a docs requirements file runs, so it falls through to production.

**The map is seeded, so tuning it is expected.** `agent-review-cycle.test.sh`
pins its cases against `agent-review-cycle.classes`, an owned copy of the
shipped map, and checks the project's own map only for parsing; in the
skeleton itself it also checks that the copy equals the seed.

### The final gate, on the default branch being published

**The final gate gates the newest vouched candidate on the default branch as
it is now, not on the base it was built on**, since hours may have passed. No
job of it holds a model, a model credential or a write token, and it is five
jobs, each on runners of its own:

| Job | Does | Runs model-written code |
| --- | ---- | ----------------------- |
| `final-verify-select` | chooses the candidate, the parent and the units, and hashes the patches | no — the candidate is a file in `runner.temp`, never applied |
| `final-verify-pins` | `gate.yml`'s `action pins` job, on the parent | no — nothing model-written is ever on its runner |
| `final-verify-gate` | one leg per unit: the candidate applied to the parent, then the unit | yes |
| `final-verify-fallback` | the same legs on the implementer's patch, when a unit failed | yes |
| `final-verify` | the verdict, and the one job everything downstream reads | no — it checks nothing out |

**`final-verify-select` decides before anything model-written is on disk as
code.** It walks the candidates newest first, taking one only when its referee
succeeded and `agent-review-stamp vouch` accepts it — its manifest says
`good`, names the base, and hashes the patch as it is on disk. One vouch
refuses is passed over and named in `refused`, which degrades the run; when
none is vouched, the implementer's patch, which needs no manifest, is gated.
It records the parent — the default branch as this job fetched it — whether
the candidate applies there, whether it is gated at all (it applies, and the
build finished: a salvaged build is not), and the sha256 of the chosen patch
and of the implementer's. The decision ends the step as one run of lines,
each assigned once, so nothing inserted before the output block can rewrite
what it writes; the structural suite pins that run, since a downstream-project's review
found a `gated=false` inserted ahead of the outputs passing a check by
membership.

**The units are `gate.yml`'s `make harness` and every target its `make all`
runs.** `make all` is `$(PARALLEL)` run with `-j` (`AGENTS.md` § Gate), and
`make gate-targets` writes that same `PARALLEL`, one target a line, into the
file `SKELETON_GATE_OUT` names; the select job checks the parent out and asks
it, with no toolchain and nothing model-written on disk. The list is read
from that file, never from make's stdout: a project `Makefile` that prints
while it is parsed — a `$(info …)` — would otherwise add its words to the
units, and every lane pull request would open as a **Gate failed** draft while
`gate.yml`'s `make all` stayed green. `make gate-targets` refuses an empty
`PARALLEL`, and `.github/agent-gate-units` refuses an empty list too, so a
project gate with no target in it is never reduced to `harness` alone and
called passed. The `Makefile` and `skeleton.mk` are in the write
boundary's deny core, so the published tree's are the parent's byte for byte,
and the units are exactly what `make all` would have run there. `harness`
comes first and each target once. The list comes out of
`.github/agent-gate-units`, which refuses a name that is not a plain make
target — `web/lint`, say — and `route`'s readiness runs the same script on the
same `make gate-targets` file before any model, so such a name is refused on the
issue at no model cost rather than failing this job after it. A project's
`PARALLEL` therefore decides the fan-out; a target outside it is no unit, as
`make all` does not run it either.

**`PARALLEL` is the project's whole say over `make all`.** A project
`Makefile` that extends `all` itself — a prerequisite added to it, or a
recipe overriding skeleton.mk's after the `include` — is outside that
contract: `gate.yml`'s `make all` would run the extension and the final gate
would not, since its units come from `PARALLEL` alone. Nothing checks for it:
reading `all` back out of make's database was judged less reliable than the
rule, so the rule is stated (`AGENTS.md` § Gate) and a project wanting more
in the gate adds a target to `PARALLEL`.

**Each leg is `gate.yml`'s gate on one unit, as `gate.yml` runs it**, and the
structural suite holds the two equal. A leg downloads the artefact select
named and refuses it unless its sha256 is the one select output, so every leg
gates the same bytes; checks the parent out, so the toolchain it installs is
the published tree's; runs the project toolchain — `project.json`'s `base` and
`gate` profiles, the steps `.skeleton/render` writes into `gate.yml`'s `gate`
job too, so the two cannot differ (§ Bootstrap, per repository) — and PyYAML,
as `gate.yml` installs it; then applies the candidate and runs its unit: `make
harness`, or `make -s gate-ready` and `make gate-unit`, which runs the target
as `all` runs it: through the same recursive `$(MAKE)`, with the same
`-j$(JOBS)` and output sync, so the target sees the `MAKELEVEL` and
`MAKEFLAGS` `make all` gives it — run from the top-level `make`, it would see
`MAKELEVEL` one lower, and a target reading it, or a project overriding
`MAKE`, would behave as it does nowhere else. The target is named in the
`SKELETON_GATE_UNIT` environment variable, which skeleton.mk `unexport`s, so
it never reaches the target: a first version passed it as `UNIT=` on the
command line, which make hands on to the target as a make and an environment
variable that `make all` never sets. `gate-unit` refuses a name `PARALLEL`
does not list, and the structural suite runs a probe target both ways and
holds what it sees equal. The target is one of select's units, so it is one
`all` runs.
`make -s gate-ready` here **fails rather than
skips**: `route` refused the run unless the gate was filled in, so an
unfilled one means the default branch emptied it since. The matrix does not
fail fast: every unit runs to its end whatever the others did, so the gate
reports every broken target, as `make all` does (`AGENTS.md` § Gate), and the
verdict fails on any of them.

**Why a runner per unit.** One runner running the gate's commands at once was
measured on a downstream-project and refused: no faster on two vCPUs, and red where one
after another was green (`docs/decisions.md`). The one-job gate this replaced
ran `make harness` and then `make all`, whose `-j` is that same shape. A leg
runs one unit alone, and the wall time is the slowest unit's plus its setup.
The cost is setup paid once per unit — the checkout, the toolchain, PyYAML —
in runner minutes, not wall time, and nothing here has measured it. Two units
can be the same command: as shipped, `PARALLEL` lists `harness-linux`, which
on a Linux runner is `make harness`, so the harness runs on two runners as it
does across `gate.yml`'s two jobs.

**The pin check runs alone.** `final-verify-pins` checks the parent out and
runs the `action pins` job's verifier suite and `verify-action-pins.sh
--require-resolution`, the one step of the final gate holding this run's read
token. Nothing model-written is ever on that runner, where the one-job gate
had to run it before the apply. The published tree's `.github/` is the
parent's byte for byte: the write boundary refuses any patch path under it,
and `publish` re-checks that on a fresh runner. Both verdicts read it.

**When a unit fails**, `final-verify-fallback` gates the implementer's own
patch once, in the same units, each on a fresh runner the failed candidate's
code never owned — unless the pin check failed, which fails both alike, or
the candidate gated was already the implementer's. Each leg refuses any bytes
but the implementer sha256 select output, and sets up with `base` and `gate`
as every leg does, so there is no fallback profile: a `project.json` holding
one is refused, with the reason, since it would render nowhere.

**The verdict is `final-verify`'s**, read off the jobs' results and nothing
else: `gate` is `passed` only when the pin check and every unit succeeded —
a unit failed, cancelled, timed out or skipped while the candidate was owed
reads `failed` — and `skipped` when nothing was gated; `fallback` is
`passed`, `failed`, or `none` when it did not run. A failed gate, or a select
that failed, then fails the job. Its outputs are the one-job gate's —
select's choice passed through, and the two verdicts — so the conflict path,
the synthesis and `publish` read it unchanged, and no job but the final
gate's own reads one of its parts. Walking every older candidate back was
refused for its cost: a run whose gate and fallback both failed publishes the
gated candidate as a draft whose synthesis opens on **Gate failed**; when the
fallback passed it publishes the implementer's patch, and the banner says so.
On a salvaged build nothing is applied and the gate is skipped.

**Its limits are set per leg**: `make harness` at 45 minutes, a target at 60,
in a 75-minute leg; select and the pin check at 10, each verdict at 5. The
harness steps had 15 minutes when review before publish shipped (#47), and
that would have timed out the first live run: the `make harness` job of #47's
own gate run took 20m22s on a GitHub runner (run 37200912191), and #49's took
16m19s (run 37312428088). They then had 30, and the `make harness` job of
#52's gate run took 25m39s, so they have 45. A re-run of failed jobs re-runs
the legs on the parent and the bytes the first attempt's select chose, since
select is not re-run: a default branch that moved since is not what that
re-run gates.

**Nothing in the gate's legs turns a cache on.** A cache saved in a leg is
saved by a job that has run the candidate's code, and a later run would
restore it onto a tree nobody reviewed. So the profiles the legs render —
`base` and `gate` — refuse `actions/cache` (any sub-action, any letter case),
a `cache` or `cache-dependency-path` input, and an action of
`CACHE_ON_BY_DEFAULT` in `.skeleton/render` left at its default; `cache:
"false"` passes, and two `with` keys differing only by case are refused,
since an action reads its inputs case-insensitively. That list is the
defaults the renderer knows, a bound and not proof that no other action
caches; the structural suite checks the same rule on the rendered jobs
independently. `gate.yml`'s gate job renders the same profiles, so it does not
cache either: a human pull request's gate pays for its setup uncached too, the
price of one set of steps for both gates.

**The conflict path.** When the candidate does not apply to the parent, three
jobs run, and not under the kill switch or on a salvaged build:

1. **`conflict-resolve`** — the referees' sandbox and limits. Before the
   model, the default branch's git three-way merges the candidate onto the
   parent; what is left unmerged is the model's to resolve. The result is
   assembled and stamped as a referee's candidate is, against the parent as its
   base, and a conflict marker left in it is never `good`.
2. **`review-conflict`** — the review model, as restricted as `review-c1`, on
   **the resolution diff only**, derived on its own fresh runner by
   `agent-review-render resolution`: the mechanical merge, markers and all,
   against the resolved tree, so what is left is what the resolver decided. A
   full re-review on every drift was refused: it costs a cycle where a clean
   apply changes nothing. Its findings have no referee, so a `must` or `should`
   there leaves the pull request a draft.
3. **`final-verify-conflict`** — the same gate, with no fallback:
   `final-verify-conflict-select` has `vouch` accept the resolution with the
   parent as its base and outputs the sha256 it vouched for,
   `final-verify-conflict-gate` runs select's units on it, each leg refusing
   any other bytes, and the verdict reads those and the pin check. A
   resolution its stamp refused is recorded as `refused`, never as a gate
   verdict, and is never chosen: the run then publishes the candidate on the
   commit it was built on, degraded, and the synthesis is told
   `final-verify`'s gate.

**`publish` builds on the parent the synthesis decided, and re-parents by one
rule only**: `final-verify`'s parent for a candidate that applied there or was
resolved onto it, and the run's own base only when the default branch moved
and no resolution was gated — a degraded run, whose synthesis says so. It
refuses that parent unless it is an ancestor of the default branch it fetches,
and unless the candidate applies to it (§ The write boundary, and why the patch
is never applied to the worktree).

**The one re-parent: the default branch moved a workflow.** The App token is
minted without `workflows`, so GitHub refuses it a branch whose
`.github/workflows/` differs from the default branch's. A workflow change
merged while a run was in flight therefore lost a reviewed, gated candidate at
the push — on a downstream-project, every lot of an epic once, and an 86-file candidate
another time. So when the gated parent's `.github/workflows/` differs from the
default branch as `publish` fetches it, and the candidate applies there,
`base` builds the commit on the default branch instead and outputs
`reparented=true`:

- **the pull request is always a draft**, whatever the synthesis decided — no
  gate ran on that tree — and its body opens with a warning naming both
  commits, how many paths moved and how many of them under
  `.github/workflows/`, and saying to mark it ready only once its own CI is
  green; `report` says the same on the issue;
- **any other movement rides along**: a lane pull request ships docs with
  code, and so does the change that moved the workflow, so the trigger is the
  workflows alone, not "the default branch moved only under `.github/`" — that
  narrower trigger would have missed the downstream-project's case;
- **every guard then runs from the default branch's own copies**, since they
  are read from `PARENT` (§ The write boundary, and why the patch is never
  applied to the worktree): a policy tightened there is the one the re-parented
  commit must pass;
- **a candidate that does not apply there keeps the gated parent.** Its push is
  then refused, and the problem names the artefact holding the patch and the
  parent it applies to, so a human can rebuild the commit by hand; nothing is
  lost but the pull request.

A default branch that moved anything else, `.github/` outside `workflows/`
included, is no reason to re-parent: the gated parent stands, and the push
succeeds — unless it gained a migration the patch's own number collides with,
which is the one other reason to build there: the patch is renumbered onto it,
as a draft too (§ Append-only migration directories).

### The synthesis comment

**One comment, and one decision, made by a job holding no secret.**
`synthesis` lays the run's artefacts out with `agent-review-render layout`,
asks `agent-review-cycle` whether a `must` is still contested at the cap of the
last cycle a referee ran — a reading that fails is a contest, not a pass — and
runs `.github/agent-review-decide`, which writes `steps.json` from the jobs'
results and decides:

- `artifact`, the candidate `publish` builds — never one `vouch` refused, and
  the implementer's patch when `final-verify` chose nothing;
- `parent`, `final-verify`'s for a candidate gated or resolved there, else the
  run's base;
- `degraded` — a step failed or was cancelled, the gate failed, `vouch`
  refused a candidate, or the default branch moved and no resolution was gated;
- `draft` — degraded, or a finding left to a human;
- `unverified`, the fixes no cycle verified;
- `reviewers`, `refereed` and `gated` — the cycle-1 reviews that finished, how
  many referee cycles' fixes the published patch carries, and the gate of that
  patch on that parent. `report` words its issue comment from these three,
  never from the configuration, so a salvaged, degraded or fallen-back run
  does not claim a referee or a gate that did not run on what was published.

It then runs `.github/agent-review-synthesis` over every envelope, verdict and
ledger, told what is published, runs the key-shape scan on its output, and
uploads it. `publish` reads the decision and posts the comment, and runs
nothing else of it, for the reason `body` exists: the job holding the push
token runs nothing it does not have to.

**What it says.** English then French, under a heading per disposition:
**Fixed**; **Fixed — not verified**, a fix whose finding's path the delta never
touched and no later cycle settled; **Not in the published patch**, a fix the
published candidate does not carry, which takes precedence over the others;
**Refuted**, by whom and why; **Needs a human**; **Deferred**; **Unresolved**;
and **Not reviewed**, for a document that failed validation or was not the
reviewer its path promises — a finding nobody can attribute is not shown as if
it could be — and for a step that failed or was cancelled. A failed
`review-c1`, `review-c2`, `review-c3` or `review-conflict` says what its
failure means: "none of its findings reached this comment, so what it was
handed went unreviewed by it", since such a job can fail before its stamp, at
it, or after a stamp that accepted the envelope (§ The review grant). A finding is filed by its latest disposition; a duplicate folds
into its root, and the group is tagged `Opus`, the OpenRouter model, or `both`.
Banners open it: **Review degraded**, naming the failed step; **Single model
family**; **Gate failed**, saying whether the fallback passed; a banner when
what is published is not the newest candidate; and a draft banner listing
`agent-review-decide`'s reasons. A footer gives the cycle count, the findings
raised, upheld, fixed, refuted and left, and per step the tokens, wall time and
cost; an unknown figure prints as unknown, and a total over one is a floor
(`≥`).

**What it posts fetches nothing, links nothing and pings nobody.** Every
reviewer-written text is collapsed to one line, stripped of control, format and
private-use characters, clipped and key-redacted; a link becomes its text and
its URL with the scheme broken, `#123`, `owner/repo#123` and `GH-123` are
escaped so nothing is cross-referenced, and every `&` is escaped so no HTML
entity spells one back; then the shared neutraliser runs (§ Posted content).
The comment is capped below GitHub's comment limit, dropping the least urgent
items first and saying how many. **A comment, never an approval**: the merge
stays a human's.

### Degraded, not lost

**A ready pull request means the review completed; anything else opens as a
draft.** `publish` drafts whenever the synthesis' `draft` is anything but
`false`, absent included. A finding left to a human is one case: a `must`
still contested at the cap, a `needs_human` disposition, a `must` or `should`
of any cycle a referee ran whose latest disposition is unresolved or deferred,
a `fixed` no cycle verified, or a `must` or `should` on a conflict resolution.
Any failed step is the other, and makes the run degraded: a review, the
refutation, a referee, a classifier, an envelope that does not validate, the
gate, a refused candidate, or the token slot exhausted mid-loop — every Claude
job keeps `route`'s single slot, with no failover. Opening nothing was refused,
since an OpenRouter outage would then block the lane; opening it ready was
refused, since "ready" would then mean nothing.

**A salvaged build is reviewed once and fixed never.** A run that did not
finish (§ Salvaging an unfinished run) gets the cycle-1 reviews and the
synthesis, so its draft says what they found: no refutation, no referee, no
further cycle, no gate. **`runtime=openrouter` runs the whole loop**: its
implementer is OpenCode, and the referees are the Claude review model, which
the picker probes under that runtime.

**The draft is the human's to promote.** Read the synthesis first — the failed
step, then Unresolved and Needs a human — then the diff. If it should merge as
it is, or after a commit of your own on the branch, mark it ready with `gh pr
ready <number>`; nothing in the lane does that for you, and a re-label of the
issue is refused while the draft is open (§ Caps). If it should not, close it
and re-label the issue to build again.

### `AGENT_REVIEW_MAX_CYCLES`

A repository variable, read at `route`'s `review-config` step: **unset is
`1`** — cycle 1, then the final gate; at most **`3`**; **`0` is the kill
switch** — the cycle-1 reviews, the final gate and the synthesis, with no
refutation, no referee, no further cycle and no conflict resolution. Anything
but `0`, `1`, `2` or `3` refuses the run before any spend, the way
`AGENT_MAX_OPEN_PRS` does. Readiness requires the referees' toolchain unless
it is `0`.

**Under the kill switch a cycle-1 `must` does not draft the pull request.**
Findings are reported in the synthesis and not acted on, and only a cycle a
referee ran is counted for readiness, so the pull request opens ready when the
gate passes whatever the cycle-1 reviews raised — as it did before review
before publish existed. A conflict with a moved default branch is not resolved
under it, so such a run publishes on its base, degraded, as a draft.

### Upgrading a synced project

`agent-implement.yml` and `gate.yml` are **rendered** (`AGENTS.md` § Port the
skeleton into a project): the sync regenerates them from the skeleton's
templates and the project's `.skeleton/project.json`, so a change to the job
graph — new jobs, a new grant, a new limit — arrives whole on the next sync,
with the project's toolchain and grants written back into it. There is no hand
diff of either workflow, and nothing to port.

What a sync cannot bring:

1. **The first render of a hand-kept workflow.** A project still carrying
   `agent-implement.yml` or `gate.yml` filled in by hand is refused on the sync
   that makes them rendered, writing nothing, unless the file is a skeleton
   copy nobody edited. Write its toolchain steps per role and its grants into
   `.skeleton/project.json` (§ Bootstrap, per repository), check a render
   against the old file, then sync again with `--adopt-rendered`.
2. **A toolchain the project never wrote.** A sync renders what `project.json`
   says and nothing more: a role renders `base` and its own profile, and with
   both empty it renders as a placeholder. Readiness refuses the run before any
   spend while the implementer's or the final gate's is one, and the referees'
   unless `AGENT_REVIEW_MAX_CYCLES` is `0`. A `base` profile with a step
   configures all of them, a role added upstream included. A `fallback`
   profile kept from before the final gate ran on a runner per unit is
   refused by the sync, writing nothing: its fallback is set up as every leg
   is, by `base` then `gate`, so the fix is to delete it and move into `gate`
   any step the gate still needs.
3. **Review `.github/agent-review-classes`**, seeded, against the project's
   layout: its fixture and generated directories, its own test suffixes, and
   every Markdown file it loads at runtime, listed as `production`.
4. **`OPENROUTER_API_KEY` is optional.** Without it cycle 1 is reviewed by the
   review model alone and the synthesis says so; with it,
   `OPENROUTER_REVIEW_MODEL`, when set, must name an allowlisted model of
   another family than Anthropic's.
5. **Set `AGENT_REVIEW_MAX_CYCLES`** if one cycle is not what you want — `0`
   to turn the referees off, up to `3`.

`agent-resync.yml` and `close-done-issues.yml` carry no toolchain and are
owned, so they arrive whole. The seeded data files — the allowlists, the class
map — still arrive as a hand diff when the skeleton's copy moves on.
What else a sync prints — an edit to an owned file it put back, and the
fields the skeleton's § Project gained that the project's lacks — is
`docs/sync.md` § What a sync says.

## Posted content

Every body the lane posts that a model wrote is rendered by GitHub, where an
image fetches a URL the model chose on view, raw HTML can hide the lane's own
text, and a mention pings. So `publish` never posts one from its artefact:
`.github/agent-neutralise`, from the clean checkout, writes each to a file
outside every artefact directory, and that file is posted. It covers the pull
request body on all three paths and the synthesis comment; `agent-plan-epic`
applies the same rules to its job summaries and to its `problem` text, which
can quote a lot's body, `agent-review-synthesis` applies them after its own
stricter pass and before it measures the comment against its cap (§ The
synthesis comment), and `agent-openrouter-review` applies them to the prose
review it keeps as an artefact. The rules:

- `![` whose `!` is not already escaped becomes `!\[`, so no image is fetched;
- every `<` becomes `&lt;`;
- an `@` that follows no letter or digit and precedes a name character gets a
  U+200B after it — `_@name_` included, since GitHub matches mentions on the
  rendered text — and a character reference that renders as `@` (`&#64;`,
  `&#x40;`, `&commat;`, any case, any leading zeros) becomes `@` and U+200B.

They are idempotent, so a second pass changes nothing and a size cap measured
after the first still holds. **The cost is that they are fence-unaware**: a `<`
inside a code block shows as `&lt;`, and an `@` there carries an invisible
U+200B.

What they do **not** cover: `report`'s own comment on the issue, which inlines
the refusal texts — fixed sentences, except `agent-select-runtime`'s, which
quote a label's value raw (§ Limitations).

## Closing the issue

**A pull request the lane opens closes its issue on merge, and only the lane's
own lines close anything.** GitHub closes every issue a closing keyword names in
a merged pull request's body, so the model's body is never published as it
wrote it. The prompts tell the model to write no closing keyword; nothing relies
on that.

**One issue is one pull request.** The `body` job runs `agent-plan-epic
single`, whose block carries `Closes #<n>`, the number taken from the event
(`ISSUE_NUMBER`), never from anything the model wrote — the only closing
keyword the published body carries. That is the contract this states: **an
`agent:go` issue is one pull request's worth of work, and a plan spanning
several pull requests is an epic**, one issue per lot, which is what
`/specify` writes. `AGENTS.md` step 9's `Refs` rule is for pull requests a
human opens. A run that did not finish writes `Refs #<n>` instead (§ Salvaging
an unfinished run).

**A write beyond the issue's `### Owns` is named, never refused.** When the
issue lists `### Owns`, `single` compares the paths the patch writes — read off
the patch against the checkout, as `publish` enumerates them, never off the
model's text — with it, and a patch that strays beyond it gets a `> [!NOTE]`
in the lane's block, in English and French, naming each such path: twenty at
most, the rest counted, and a path outside the safe character set replaced by
a placeholder. A directory entry covers what is under it, and an owned file
covers its colocated test (`x_test.go`, `x_test.py`, `x.test.ts`, `x.spec.ts`
and their JavaScript siblings), which is what a "their colocated tests" bullet
means; an entry outside the `### Owns` grammar (§ Epic mode) — that bullet
included — is ignored rather than guessed at, with a line on the job's stderr
naming why, so an Owns ignored whole does not drop the note in silence. When
some were ignored, the note says how many entries were not compared instead
of saying the issue did not list the paths, since a path it names may be one
an ignored entry meant. **It refuses nothing**: the
write boundary has already held every path to what the lane may write, and an
issue's Owns is a brief, not a boundary — the note is for the human reading
the diff, who on a downstream-project pull request met eight unlisted files with nothing
pointing at them. The issue body reaches the `body` job from the event
(`ISSUE_BODY`), like the issue number; a patch `single` cannot read leaves no
note and says so on stderr, since `publish` refuses that patch itself.

**An epic** gets its lines from `lots` (§ Epic mode):

- **A lot is closed by ownership alone**: `Closes #n` for a built lot whose
  `### Owns` paths the patch touches, `Refs #n` with the reason for one whose
  paths it does not touch. Every lot builds in the one checkout, so a lot
  landed exactly when the patch changes a path it owns. That proves **scope,
  not completion**: a lot whose builder wrote half its brief still closes,
  which the reviews and the human merging are there to catch. It is a human
  decision adopted from the downstream-project (`docs/decisions.md`). A path in
  `.github/agent-integrator-paths` is attributed to no lot, so a registry-only
  change never closes one.
- **The epic is closed only when nothing it lists is left open.** GitHub
  closes no parent issue when its sub-issues close, so in the pull request the
  lane's line is what closes it; an epic the lane left open with `Refs` is
  closed later by `close-done-issues.yml` once its last listed issue is done
  (below). What it lists is a union,
  each part read fail-closed: its `## Tasks` as the label carried them (route's
  `epic.md`); every lot route's plan names, built or skipped; and the epic's
  `## Tasks` and sub-issues as they stand now, which `lots` re-reads with its
  own `issues: read` token rather than trusting route's read, which predates
  the model run. An entry is done when this pull request closes it, it is a
  closed issue, or it is a pull request that merged. `Closes #<epic>` when all
  are; otherwise `Refs #<epic>` with the reason — the open issues by number, a
  pull request not merged, a number that is nothing here.
- **Every doubt writes `Refs`, with its reason, and never refuses the
  publish**: a sub-issue in another repository, a Tasks line referencing one,
  a list or checkbox line under `## Tasks` the lane cannot read an issue number
  off (a URL, `(#14)` after text, a numbered item, a task never filed — named
  in the reason, neutralised and clipped to 80 characters; a ticked box excuses
  this one, never a foreign reference), an empty list, more than
  `MAX_CHILDREN`, a missing `epic.md`, a read GitHub refuses. Every
  same-repository reference on a Tasks item — `#n`, `owner/name#n`, an issue
  or pull URL, `GH-n` — joins the set, ticked or not, blockquoted or not. So
  **a human-owned lot, marked `human` on the epic, keeps the epic open until a
  human closes it**, and the pull request says so by number.

**The model's keywords are neutralised everywhere.** `neutralised()` in
`.github/agent-plan-epic` rewrites to `refs` every closing verb — close,
closes, closed, fix, fixes, fixed, resolve, resolves, resolved, in any case —
that a reference follows: `#n`, `owner/name#n`, `GH-n`, or a github.com issue
or pull URL with or without `www.`. Between the two it skips any run of
whitespace, `:`, a backslash, emphasis or code markup, an HTML tag, or a
character reference (`&nbsp;`, `&#32;`, `&#x20;`), so `Closes&#32;#3`,
`<b>Closes</b> #3` and `**Fixes**: #3` all become `refs`. A verb with no
reference after it is left alone, so "this fixes the layout bug" stays prose.
It runs on the model's text and on every untrusted field the lane interpolates
into its own block — a skip reason, an unreadable Tasks line, the reason the
epic stays open — before it is interpolated. The shared neutraliser
(§ Posted content) then runs over the whole body; it does not touch closing
verbs.

**The lane's block comes first**, above the model's text, because a trailing
unclosed `<!--` or code fence in that text would swallow a block placed after
it. In order: the note of a run that did not finish (§ Salvaging an unfinished
run); for an epic, the partial-epic caution below; the attribution line, `Issue
#n` or `Epic #n, as the lane recorded it`; the `Closes` lines; the `Refs`
lines; the epic's one line; the lots not built, with their reasons. Then a rule
and the model's text, cut to `MAX_PR_BODY` measured after neutralising; the
lane's block is never cut.

**A partial epic says so first.** When a lot the epic's plan names is not
built in this pull request — skipped for any reason but being already closed,
or built without touching its paths — the block opens with a `> [!CAUTION]`
line naming each, with its reason: "Partial epic: … not built here. Check that
this pull request stands on its own before merging." On a downstream-project epic the
integration lot, a human's, was skipped and the pull request shipped
links to a view only that lot mounts; nothing on it said a lot was missing.

**The decision is made when the body is composed, not at merge.** A listed
issue reopened between the two still has the epic closed by the keyword; the
human merging, who reads the block, covers that window, and an issue closed by
mistake is reopened by hand (`AGENTS.md` § Land).

**`body` is a job, not a step of `publish`**, for the reason `lots` is: it is a
program reading model-authored text, and `publish` holds the push token and runs
only the commands the structural suite allowlists. `body` holds nothing — a
checkout, with no persisted credential, of the parent the synthesis decided,
the candidate it chose and the event's number — and uploads `agent-body`.
`publish` runs only once the synthesis and `body` (or, for an epic, `lots`)
succeeded, downloads the composed body into `.agent-pr/` before its key-shape
tripwire, which scans `.agent-pr/` and `.agent-synthesis/` beside `.agent/`,
and opens every pull request with it. A missing artefact fails the
download, and with it the job.

### After the merge

**GitHub's keywords stop short twice, and a workflow finishes what they
leave.** GitHub closes only the first issue of a `Closes #a, #b and #c` list,
and never a parent issue when its sub-issues close. `close-done-issues.yml`,
owned by the skeleton like `agent-resync.yml`, runs on every pull request
merged into the default branch — the lane's or a human's — and on every issue
close, and:

- **closes every number a closing keyword names**, list and all, read by
  `.github/agent-close-done-issues refs` from the merged pull request's body;
- **closes an epic once everything it lists is done**: every sub-issue and
  every same-repository issue its `## Tasks` names, closed as completed — a
  Tasks entry that is a pull request counts once merged. A lot closed as not
  planned or a duplicate, a pull request closed unmerged, or a Tasks line it
  cannot read as this repository's issue keeps the epic open, as the lane
  writes `Refs` for each; the Tasks reader is `agent-issue-brief`'s
  `listed_refs`, the one `agent-plan-epic` uses too, so the two cannot read
  one line two ways. It runs whether the last lot closed by a merge, by a
  `Refs` pull request and a human, or by hand.

**It reads only what GitHub reads.** Code spans, HTML comments, every line
indented four columns or more, and everything from the body's first fence
marker (three backticks or tildes, in any container) on are dropped before the
keywords are read, and a stripped construct leaves a word character behind, so
it never joins a verb to a number it stood between. Every doubt drops: a
closer it misses leaves an issue open, as it would be without the workflow,
where one it misreads closes an issue nobody closed. An indented line may be
code or a list item's continuation, and where a fence ends depends on the
container it sits in — only a Markdown parser tells either — so neither is
read, and a closer written after a code block is not read either. The lane's
own lines come before the model's text, so they are unaffected
(`docs/decisions.md`).

**It holds the job token alone**, `issues: write` and `contents: read`, and no
model, secret or App. A sparse checkout of the default branch — never the pull
request's — fetches the script and the one it loads by path,
`agent-issue-brief`, with no persisted credential; the
body reaches the script on stdin through `env:`, never the command. One
concurrency group per pull request or issue, never cancelling, so no pending
run is dropped; the script reads state before it closes, so two runs racing on
one epic are safe.

**Its limits, stated.** A merged pull request from a fork gets a read-only
token whatever `permissions:` asks, so every close fails and the run goes red:
close those issues by hand. A close made with the job token starts no further
run, so an epic closed here does not close the epic above it — nested epics do
not cascade. An epic with no sub-issues is never reached, since the epic is
found through a closed issue's parent: for that shape the lane's line is still
the only closer.

## Salvaging an unfinished run

**A build that stops before it finishes is published as a draft rather than
lost.** A live run built an epic's lots for 46 minutes and lost all
of it: the job ended at its own timeout, and a job stopped at its limit runs no
later step, so Collect never saw the tree. So every implementer's model step
carries a `timeout-minutes` of its own, below its job's, and
`continue-on-error: true`:

| Job | Model step | Job |
| --- | ---------- | --- |
| `agent` | 70 minutes | 85 minutes |
| `agent-opencode` | 30 minutes | 45 minutes |
| `agent-epic` | 330 minutes | 360 minutes, the hosted runner's own ceiling |

A step stopped at its own limit is a failed step, not a cancelled one
(actions/runner, `StepsRunner.cs`), and `continue-on-error` lets the job carry
on to the sanitiser, Collect, the upload and the diagnostics, on a tree the
model may have left half-built. The same holds for a model step that errors or
runs out of turns.

**One step decides "finished", once.** Each implementer's `finished` step
reads the runner's `outcome` of the model step — never its `conclusion`, which
`continue-on-error` makes `success` whatever happened, and the structural suite
refuses any expression reading a `conclusion` — and writes the job output
`finished`. Collect, `body`, `lots`, `publish`'s draft rule and `report` all
read that output and nothing else; anything but exactly `true`, absent
included, is a run that did not finish. The outcome decides, with one
exception in the two Claude jobs: a model step that **failed** although the
run's own result subtype is exactly `success` is finished. The action fails a
run that ended normally past `--max-turns`, and a live run, which
finished its work in 105 turns of 80, was published as a draft closing
nothing. OpenCode's stream carries no result, so `agent-opencode` decides on
the outcome alone. The review jobs, the referees and `conflict-resolve` take
the same step, byte for byte, to decide whether their own envelope is stamped
or their candidate assembled (§ The review grant, § The referee). `model_outcome` and `stop_reason` — the `subtype`
`agent-diagnose` read off the execution file (§ Diagnostics), reduced to
`[a-z_]` and at most 40 characters there and again by `agent-plan-epic` and
`report` — only word the note; a step stopped at its time limit leaves no
result, and the note says so.

**Two things relax, and nothing else.** Only when the run did not finish: a missing `.agent/pr-body.md` is stood in for by one fixed line, and the
RED run a `## Reproduction` section owes is not required. Everything that
refuses still refuses, whatever the outcome, and publishes nothing: a commit
type off the list, an empty patch, a symbolic link under `.agent/`, a key
shape, a patch that does not apply, an epic path no built lot owns, the write
boundary, and OpenCode's binary or configuration. Collect also refuses an
outcome that is neither `success` nor `failure`. A finished run is held to the
body and the RED run exactly as before.

**The pull request says so before anything else.** `body` and `lots` read the
implementer's `finished`, `model_outcome` and `stop_reason` as job outputs, and an
unfinished run's block opens with a `> [!WARNING]` note: the run did not
finish, its outcome and result, the checks it was held to, that nothing in it
should be trusted as complete and that it closes no issue, and — when a RED run
was owed — that it was not held to one. Every line then writes `Refs`, never
`Closes`: the labelled issue, or every lot and the epic, each "this run did not
finish". `publish` opens it with `--draft`. It gets the cycle-1 reviews and
the synthesis, and no referee and no gate (§ Degraded, not lost). `report`
removes `agent:go`, then comments "Not finished" on the issue with the draft's
link and says it closes nothing; a re-label builds from the
start only once the draft is closed, since `route` refuses an issue whose own
agent pull request is still open.

**A cancelled run publishes nothing.** Collect keeps the implicit `success()`,
so a cancelled job never reaches it.

**No lane refusal lives in a step that carries `continue-on-error`**, in any
job: its failure would be carried on past and read as a model run that did not
finish. That is why OpenCode's re-check is a step of its own,
`opencode-binary`, which the structural suite holds immediately before the
model step. The suite also scans every `continue-on-error` step for `refused:`
and `sha256sum --check`; that scan is a **textual tripwire beside the adjacency
pin, not a proof** — a refusal spelled another way would pass it. It reads the
step's own text, so what a project's setup step wrote to `$GITHUB_ENV` (a
`BASH_ENV`, say) or `$GITHUB_PATH` is in force when `opencode-binary` and the
model step start, unchecked; the sanitiser runs only after the model.

**What the model can still do**, stated. It can make a finished run look
unfinished, by failing its own step on purpose, which buys it a draft that says
so, with no RED run required and nothing closed. And it can make a failed run
look finished: the execution file the exception reads is one code the model
ran can rewrite, and a forged `success` there turns any failed model step —
one stopped at its time limit included — into a finished run. That buys
exactly what a finished run gets, a pull request carrying its `Closes` lines —
ready when the review before publish completes — and holds it to everything a
finished run is held to: the body, the RED run owed, the whole review loop,
and every refusal above. It never skips a check. What still stands
between it and the default branch is the human merging, and `report`'s
comment on the issue says the model step failed although its result read
`success`.

## The write boundary, and why the patch is never applied to the worktree

`publish` verifies the patch in a **throwaway index** and never writes the
working tree. `PARENT` is the commit the patch is built on (below), and every
guard is `PARENT`'s copy, set aside in `$RUNNER_TEMP/guards`:

```
GIT_INDEX_FILE=$RUNNER_TEMP/agent.idx git read-tree "$PARENT"
GIT_INDEX_FILE=$RUNNER_TEMP/agent.idx git apply --cached  .agent/agent.patch
GIT_INDEX_FILE=$RUNNER_TEMP/agent.idx git diff-index --cached -z --no-renames --name-only "$PARENT" \
  | bash "$RUNNER_TEMP/guards/agent-write-boundary" "$RUNNER_TEMP/guards/agent-allowed-paths" --problem "$GITHUB_OUTPUT"
```

then runs the migration check and the key-shape tripwire over that same index,
builds the commit from it with `write-tree` / `commit-tree -p "$PARENT"`, and
pushes the resulting object to a literal `agent/issue-<n>-<run>` ref. Two
properties follow, and both were bought the hard way:

- **Nothing agent-authored is ever executed.** An earlier version applied the
  patch to the worktree and then ran `bash .github/agent-write-boundary` — the
  copy the patch had just rewritten. That was a guard bypass and arbitrary code
  execution in the job holding the write token.
- **The tree that was checked is the tree that is pushed**, because both come
  from one index. The suite enforces that rather than trusting it: of the git
  subcommands `GIT_ALLOWED` names, only `apply` and `read-tree` write an index,
  and both must appear before the boundary read. An earlier version named four
  index writers in a regex, and `git add -f .github/workflows/gate.yml` after
  the boundary produced a pushed commit that deleted the CI gate while the
  boundary reported one allowed path.

**A refusal says why on the issue.** `publish`'s step is `verify`, and both of
its refusals write `problem`, which `report` posts: a candidate that does not
apply in the throwaway index, and the boundary's own, through `--problem
<file>`. Given that, the boundary appends one `problem=` line on a refusal of
paths, naming at most five refused paths (`PROBLEM_PATHS_SHOWN`), each shown
only when it is made of path characters alone and no longer than
`PROBLEM_PATH_MAX` (`PROBLEM_PATH_RE`), a placeholder otherwise — a path is the
implementer's text and the line reaches an issue comment — and counting the
rest; stderr keeps the full list. Its other refusals — no `python3`, a broken
fold, a missing or malformed `agent-denied-names`, no paths at all — write no
line, and their caller's own failure reports them. Without it a live
run reached the issue as "a branch may exist" and nothing more.

**The Claude implementers refuse their own candidate first.** `agent` and
`agent-epic` set the event checkout's `agent-write-boundary`,
`agent-allowed-paths` and `agent-denied-names` aside beside the diagnostics
script, before the model runs, and after Collect run that copy on the
candidate — in a throwaway index read from the event's commit, with
`--problem` — before the upload any review reads. A path outside the boundary
ends the run there, its `problem` exposed as `collect_problem`, so `report`
says the model ran and names the paths. On a live run a
path outside the allowlist was refused only by `publish`, after five review
jobs and nearly three hours. On a runner the model has owned this is an early
refusal, never the guarantee: `publish` runs the boundary from a fresh runner,
every guard from `PARENT`, unchanged. **`agent-opencode` has no early step**,
as in the downstream-project: its candidate goes through the review loop and is held at
`publish` alone, so a boundary refusal there still costs the reviews.

**Built on the parent the review gated on.** `PARENT` is the synthesis'
`parent`: the default branch as `final-verify` fetched it, when the candidate
applied there or a resolution was gated on it, and the event's commit only when
the default branch moved and no resolution was gated — a degraded run, whose
synthesis says so (§ The final gate, on the default branch being published).
`publish` fetches the default branch once and refuses a `PARENT` that is not
its ancestor, and a candidate that does not apply to `PARENT`. Building on the
current default branch is what keeps the push possible at all: the App token
carries no `workflows` permission, so a branch whose workflow files differ
from the default branch's is refused at the push, and a live run lost a built
and reviewed epic that way. So `PARENT` is moved once more, to the default
branch as `publish` fetched it, when its `.github/workflows/` differs from the
gated parent's and the candidate applies there — never silently: the pull
request is then a draft whose body says no gate ran on that tree (§ The final
gate, on the default branch being published). A default branch that cannot be
fetched refuses the publish.

**Every guard comes from `PARENT`, never from the event's checkout.** The write
boundary, `agent-allowed-paths`, `agent-denied-names`, `agent-migration-check`
and `agent-migrations` are read as blobs from `PARENT`'s tree into
`$RUNNER_TEMP/guards`, each data file beside the script that reads it, and one
missing there refuses: no guard is not a guard that passed. When `PARENT` is the
default branch fetched after the model ran, a policy tightened there while the
run was building is the one the commit built on it must pass; the event's older
copy would have let it through. The tripwire and the commit diff against the
same `PARENT`. **The consequence for a project**: the default branch must carry
all five files, or every publish refuses.

`git apply --numstat` was the obvious way to list a patch's paths here and is
wrong twice: it rejects `--no-renames` outright, and without it a rename
reports only its destination — so `git mv .github/workflows/gate.yml
docs/old-gate.yml` reads as a new file in an allowed directory and deletes the
CI gate. `.github/agent-write-boundary.test.sh` runs that exact patch through
the exact enumeration above. (The OpenRouter reviewer reads paths with `--numstat`
in both directions for a different job — which files to show a reviewer — and
never decides what may be pushed.)

The workflow checker accepts a deliberately small shell subset, not arbitrary
Bash. It keeps the command's full spelling, restricts shell execution to the
exact trusted boundary invocation, and treats `.agent/` and `.agent-review/`
paths as data only for the patch, pull request body and review readers.
Interpreter flags such as `bash -n`, artifact executables and environment
imports are refused; live process substitutions and backticks fail closed. This
is a regression guard for reviewed workflow source, not a shell sandbox.

`.github/agent-allowed-paths` lists what the agent may write; anything else is
refused. On top of it sits a deny core the allowlist cannot grant — a floor for
this skeleton's own guards, not a claim of completeness — in two tiers. Both
compare **folded** — NFKC, then Unicode casefold — because `GNUMakefile`
shadows the real gate on a case-insensitive clone exactly as `.GITATTRIBUTES`
shadows `.gitattributes`, and APFS folds case the Unicode way: `src/AGENTſ.md`
opens as `agents.md` there. The fold, and why the boundary refuses every patch
without `python3`, are in `docs/guards.md` § The fold.

| Tier | Paths | Why that tier |
| ---- | ----- | ------------- |
| Root only | `Makefile`, `GNUmakefile`, `makefile`, `skeleton.mk`, `.skeleton/`, `.maestro.yml` | the gate is the root one, and `skeleton.mk` and `.skeleton/` are its other half — the `all` recipe, the harness list, the drift check it runs, and the `project.json` the lane's own workflows are rendered from; `.maestro.yml` is the external publisher's config, read from the root; a nested Makefile is an ordinary build file, and refusing it would refuse legitimate work |
| Every depth | `.gitattributes`, `AGENTS.md`, `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md`, `.github/`, `.githooks/`, `.claude/`, `.codex/`, `.agents/`, `opencode.json`, `opencode.jsonc`, `.opencode/` | a nested copy **defeats** the root one rather than duplicating it, or a sibling **outranks** one already on the list — `AGENTS.override.md` and `CLAUDE.local.md` are read ahead of `AGENTS.md`/`CLAUDE.md`, `.agents/` is Codex's repo-scoped plugin marketplace path, and OpenCode reads the nearest config walking up to the git root, merging it over the policy this lane passes and running `.opencode/` plugins at startup |

The second tier is the one that cost something to learn. An exact-name deny core
protected only the root copy, and git reads the nearest `.gitattributes` for a
subtree: `* -diff` in `src/.gitattributes` renders every file under `src/` as
`Binary files differ` in the pull request — demonstrated — which hides the diff
this lane leaves half its contract to a human reading.

**`.github/agent-denied-names` is the project's own list** of names refused at
any depth, each with its reason in the file. It ships with the six
`eslint.config.*` spellings (a nested one with `rules: {}` disabled every lint
rule beneath it, measured in the downstream-project), `go.mod` (`go test ./...` silently skipped
a nested module's directory, measured in the downstream-project), `go.work` (the go command takes
the nearest one walking up, and its `replace` directives override `go.mod`'s),
every `vite.config.*` and `vitest.config.*` extension Vitest looks up (not a
walk-up: Vite loads the one at its root and a Vitest `projects` folder glob
takes a matched folder's own, so it bites only where a run is rooted there or
the root config globs projects — refused anyway, since a patch has no reason to
add one), `.gitignore` and `node_modules`. A project that genuinely needs one
removes the entry in a human commit; the agent cannot, because `.github/` is in
the deny core.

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

**Every writer is told the boundary before it writes.** `agent-write-boundary
--print <allowlist>` renders it as Markdown — the allowlist's entries, the
root-only deny core, then every name refused at any depth, the deny core's
and `agent-denied-names`' — from the same arrays the check reads, so the page
and the check cannot disagree; `agent-write-boundary.test.sh` feeds every
printed entry back to the check and expects a refusal, and checks every
declared entry is printed. The implementers (`agent`, `agent-opencode`,
`agent-epic`) render it after the snapshot and before the model, to
`.agent/write-boundary.md`, from the script, allowlist and names file `aside`
copied out of the default branch's checkout before the project's toolchain
ran — never from the checkout, which a toolchain step could change, so the
model is told the policy the boundary enforces — and each referee and the
conflict resolution render it from the trusted copy of the base to
`.agent-referee/write-boundary.md`. Every prompt points at it and says what to
do instead of writing a forbidden file: name the change in the pull request
body (an implementer), in its report (the epic's orchestrator, which also puts
the rule in every brief it hands a lot-builder), or as a `needs_human` finding
naming it (a referee); the conflict resolution only resolves, so it is told to
stay inside it. Before this, a writer learnt the boundary only when `publish`
refused the whole patch — a downstream-project run wrote `AGENTS.md` and lost the
implementer's twenty minutes. The page tells; it guards nothing — the check at
`publish` is still the boundary.

## Append-only migration directories

**A directory grant cannot say "new files only".** A migration that has run is
never edited, and a run built on a stale default branch picks a number the
default branch already took. `.github/agent-migration-check` is that half: in
each directory `.github/agent-migrations` lists, the patch may only add. The
file ships listing nothing, and the check then passes every patch; a directory
not listed is judged by the write boundary alone.

`publish` runs it right after the write boundary, on the same throwaway index,
from `PARENT`'s copies of the script and its config (§ The write boundary, and
why the patch is never applied to the worktree), against `PARENT` and the
default branch as `publish` fetched it. In a listed directory the patch may:

- **add migrations** named as configured — `width` digits, a lowercase slug,
  the configured `suffix` — each a regular file directly in the directory, the
  first numbered exactly one above the highest on both `PARENT` and the
  default branch, the rest consecutive;
- **append to the checksum file**, when one is configured: one `<sha256>
  <file>` line per added migration, in number order, each that file's own hash,
  checked against `PARENT`'s copy, which the patch cannot reach — so a test in
  the tree that compares migrations to that file cannot be satisfied by
  editing both;
- **append to the append list**, when one is configured: new lowercase
  identifiers, and only in a patch that adds a migration there.

Everything else in a listed directory is refused before a pull request exists:
an edit, a delete, a rename, a mode change of either list, any other added
file — a test included, since a file compiled into the binary that judges the
migrations can change what it proves — a gap in the numbering, a path that
spells the directory another way under the fold (`docs/guards.md` § The fold),
and a `GIT_INDEX_FILE` naming the repository's own index. A missing or
malformed config refuses every patch. The grammar is the config file's own
header; the refusals are the script's `P_*` texts.

**A number the default branch overtook is renumbered, not refused.** A
downstream-project epic of nine lots published nothing because another pull request put
the next migration number on the default branch while the run built, and the
patch had numbered its own the same. So when the default branch moved,
`publish`'s `base` step runs `.github/agent-migration-renumber` — the default
branch's own copy, read out of it beside that branch's migration check and
config — which rebuilds the patch on the default branch with the migrations it
adds renumbered above the default branch's highest, in their order, in every
listed directory at its own width and suffix; their checksum lines are
rewritten and appended after the default branch's, and the lines the patch
appended to the list after the default branch's list. `base` then builds on the
default branch and outputs `renumbered=true`: the pull request is always a
draft, whose body opens with a warning naming both commits and each `old:new`
number, and `report` says so on the issue. Every guard, the migration check
included, then judges the renumbered patch from the default branch's copies,
and the push's problem, if it is refused, still names the gated parent the
artefact's patch applies to.

It renumbers nothing else, and refuses — leaving the gated parent, and the
migration check to refuse the stale number as before — whatever the migration
check refuses on the gated parent as if the default branch had not moved (an
edit, a delete, a stray file, a checksum line that is not the file's hash), an
added migration the default branch already holds in a directory being
renumbered (below), a line the patch adds anywhere that names an old number (a test reading a
migration by name, a doc, the migration's own comment: rewriting those is
guessing at prose), the rest of the patch not applying onto the default
branch, a renumbered tree the migration check refuses against the default
branch, and, on an epic run, a migration a lot's `### Owns` lists by its exact
old path — renamed, it would be a path no lot owns, published past the
attribution `lots` ran on the candidate; `publish` hands the script route's
plan for that, and a lot owning the directory still owns the renamed file. The
checksum files and lists of every listed directory are never read as prose:
another directory's own checksum line can carry the same digits. Each manifest
the script rebuilds keeps the mode it has on the default branch, which the
migration check holds unchanged.

**A migration the default branch already holds is refused, by filename or by
content.** The default branch's own migration brought in by a cherry-pick, a
squash merge or a copy leaves no merge in the history to give it away; the
rest of the patch may apply cleanly, and the renumbered tree would pass the
default branch's check while holding that migration twice, the second time
under the next number, its SQL replayed. So in every directory being
renumbered, an added migration whose file name the default branch has there,
or whose blob equals one of that directory's migrations on the default
branch, is refused. A file name the default branch has is refused whatever it
holds — a copy edited after the fact, or the rare run that picked the same
number and slug independently, which a human renumbers by hand — and a blob
the default branch has is refused under any name, a stock empty or no-op
migration included, which the stale number then leaves refused. Content is
compared within one directory, never across two, and only in a directory
being renumbered: one brought in under its own name is numbered at or below
the default branch's highest, which is what puts its directory under
renumbering, while a copy renamed above that highest renumbers nothing and is
left to the human reading the diff.

**The same rebuild has a second caller: an external publisher.** The Maestro
publisher runs `agent-migration-renumber --worktree` as a publish check — the
default branch's copy, beside that branch's migration check and config, in a
throwaway clone checked out at the candidate head. Its refs come from the
environment, whose names are its interface: `MAESTRO_MERGE_BASE` stands for
the gated parent, `MAESTRO_BASE_SHA` for the default branch, and
`MAESTRO_HEAD` must be what `HEAD` is, the patch being
`MAESTRO_MERGE_BASE..HEAD`. It takes no plan — lots and their `### Owns` are
the lane's — so the rule about a lot owning a migration by name does not run;
every other rule above holds unchanged, since both modes share one rebuild.
Where `publish` gets a patch to apply, this mode writes one commit whose only
parent is `MAESTRO_BASE_SHA`, holding exactly the tree the patch would build
— the candidate's commits folded into it, its author and message kept with
the `old:new` pairs stated after them, committed under the candidate's
committer name and email so the clone needs no identity of its own — and moves `HEAD` there with a hard
reset, the clone being the publisher's to throw away. It exits 0 on a
renumber and also when there is nothing to renumber, `HEAD` untouched, so the
publisher re-runs its own checks on whatever `HEAD` is, and compares it
before and after when it must know which; 1 on a refusal, `HEAD` untouched and
why on stderr, which refuses the publish; and 2, `HEAD` untouched, on an
argument after `--worktree`, a variable missing or naming no commit, a `HEAD`
that is not `MAESTRO_HEAD`, or a `MAESTRO_MERGE_BASE` that is not the one
merge base `git merge-base --all` gives for `MAESTRO_HEAD` and
`MAESTRO_BASE_SHA`. An older merge base, or a criss-cross history with
several, reads the default branch's own commits as the candidate's: a
migration among them would be refused by the rule above and the rest mostly
fails to apply, exit 1 either way, but a change that branch has since reverted
applies cleanly and is silently restored at exit 0; one off that branch's
history would drop the commits between, also at exit 0. The merge-base check refuses all
three before anything is read. The
patch mode's arguments, output and exit codes are unchanged.
`.github/agent-migration-renumber.test.sh` holds both modes against a scratch
repository, the worktree mode's commit compared tree for tree with the patch
mode's output and held to the default branch's migration check, with mutants
for the rules that make each safe.

**What the citation scan does not see.** It looks for the number as the file
name writes it, zero-padded to its directory's width. An unpadded integer — a
`migration 3` in prose, a schema version constant — is not looked for, since
refusing every small integer would refuse most patches. That is the bound,
and the reason the renumbered pull request is a draft whose banner says to mark
it ready only once its own CI is green. A migration no `### Owns` entry
covers, attributed to a lot through `.agent/claims.txt`, is renamed like any
other, and the lane block's `claimed` line keeps naming the old path, which the published patch no longer
holds — claims never count towards `Closes`, so the stale line is the whole
of it. When the default branch also moved a workflow, one commit carries both
the renumbering and the re-parent, and both notes reach the body (§ The final
gate, on the default branch being published).

**The bound, stated.** The number is checked against the default branch at
publish, and that is all: two lane pull requests that both publish before
either merges can carry the same number. With a checksum file configured the
second to merge conflicts on it, since both append at its end; without one,
only the human merging catches it. The packages the migration tests import
stay writable under the allowlist alone — this check holds the migration
directory, not what judges it.

## An external publisher: `.maestro.yml`

**Maestro is an external orchestrator and publisher that replaces this lane
for a project that adopts it.** It reads one file at the repository root,
`.maestro.yml`, schema version 1 of Maestro's
`internal/config`; unknown keys are an error there. The skeleton seeds a
template of it: every value only the project knows — `project`, `repo`,
`claude_code_version`, `workdir`, `image_family`, the gate's `setup`, the gate
machine — is a `<…>` placeholder. Maestro refuses the first five when it loads
the file; a setup line or a machine left as one would load and fail on the
first run, so the check below reports any `<…>` left once `project` is
filled in. The gate is `make all`, as
everywhere here. The QA step ships commented out, `qa` and `steps.qa`
together, because Maestro requires both or neither and absent is the one
unambiguous "no QA". A project that does not use Maestro leaves the unfilled
template in place: deleting it buys nothing, since a seeded file is copied again
by every sync it is absent from, and the unfilled template is read by nothing
and skipped by the check.
**The schema may still change until the first Maestro runs land**, and the
template follows it when it does. Bringing a project onto Maestro — the
repository, the GitHub App, Cloud Build, the Terraform in oss-maestro, the
first bake and a smoke test — is `docs/maestro.md`.

**Its four path lists mirror the lane's, and `make harness` holds them equal
once the file is filled in.** `.github/scripts/maestro-config-check` derives
what each must hold from the lane's own files on disk and prints every
mismatch at once, with the expected value:

- `write_paths` equals `.github/agent-allowed-paths`, read as the write
  boundary reads it, a `dir/` line becoming `dir/**` and any other line kept
  verbatim. That file ships empty, so the list does too, and Maestro refuses
  an empty one — the same "refuses everything until filled in" stance.
- `deny_paths` contains, as slash-free names compared lowercased, every
  `DENY_CORE` and `DENY_ANYWHERE` entry of `.github/agent-write-boundary`,
  every name in `.github/agent-denied-names`, and `.maestro.yml` itself, which
  Maestro's publisher refuses to change anyway. A project may deny more, a
  glob such as `eslint.config.*` included, but a glob never stands in for a
  literal name the lane requires, and a required name given only in slash
  form is refused: Maestro reads an entry with a slash as a root-anchored
  glob.
- `add_only_paths` equals one `<dir>*<suffix>` glob per directory
  `.github/agent-migrations` configures, read through
  `agent-migration-check`'s own parser; the checksum and append files are
  covered by none, since they are appended to; and each entry is inside a
  `write_paths` entry under Maestro's segment-wise matching.
- `epic` is a mapping with `enabled: true`, because Maestro builds an epic
  only when it is set and `/specify` files epics: left off, one would be built
  as a single issue. `max_lots` and `concurrency`, when set, are whole numbers
  within Maestro's maxima (16 and 5), which a project may only lower.
  `integrator_paths` equals `.github/agent-integrator-paths`, read by
  `agent-issue-brief`'s reader, loaded as a module and shared with
  `agent-plan-epic`, so the grammar is the lane's; that file ships empty, so
  the list does too. Each entry must also be a literal file or a directory
  ending in `/` — none of `*?[]{}`, a backtick or `\` anywhere, no whitespace, no empty, `.` or `..` segment, no leading
  `/` — or Maestro refuses the whole file.
- `publish_checks` starts with `.github/agent-migration-renumber --worktree`
  and then `.github/agent-migration-check ${MAESTRO_MERGE_BASE}
  ${MAESTRO_BASE_SHA}`, in that order, and holds at most four. Maestro runs
  them from the default branch's tree, so a candidate cannot edit its own
  check; both exit 0 while `agent-migrations` configures nothing, provided
  the refs Maestro passes are consistent — the renumber refuses missing or
  inconsistent ones with exit 2 whatever is configured (§ Append-only migration
  directories says what each does once a directory is configured).
  `add_only_paths` covers only the migrations themselves; any other file
  added to or changed in a configured directory — a `.down.sql` beside
  `.up.sql` migrations, a README — is held to the lane's rule by the
  migration check alone. With a directory
  configured, the migration check also needs `GIT_INDEX_FILE` to name a
  throwaway index holding the candidate: Maestro gives every check one of its
  own, read from the candidate head, as `publish` does here.

The check skips, with one line, when there is no `.maestro.yml`, and when
`project` is still a placeholder: the file is seeded into every synced
project, whose own lane lists are filled, so checking the unfilled template
would turn a fresh sync's harness red. A lane file it cannot read — a boundary
array that is not one plain definition, a malformed `agent-denied-names` or
`agent-migrations` — refuses rather than compares.

**Where the two readings differ, stated as bounds:**

- **`*` in `write_paths`.** The boundary's bash `case` lets `*` cross `/`;
  Maestro's stays inside one segment. A glob line grants less under Maestro —
  safe.
- **Allowlist lines Maestro would read as granting more** are refused by the
  check, which names the line: a directory line holding a glob character,
  which the lane matches as a literal prefix and Maestro would read as a glob,
  and a glob line using more than the syntax both read alike — `*`, `?`, a
  `\` escape outside a class, a `[…]` or `[^…]` class of ASCII characters
  holding no `[`, `]` or `\`, and a `**`
  segment only as the last, after literal segments. So bash's `[!…]`,
  `[[:class:]]` and `[[=a=]]` are refused; so is an inner `**` segment, which
  needs at least one directory in bash and matches none under Maestro; so is a
  last `**` after a glob segment, such as `packages/*/**` or
  `packages/*/src/**`, since Maestro's `X/**` also matches every file `X`
  matches; so is a non-ASCII character in a class, which Go can match halfway
  through a multibyte character; and so is a line holding non-ASCII
  whitespace, a literal the lane keeps. One residue stays: after a literal
  prefix, Maestro's `dir/**` also matches a file at the bare path `dir`, which
  the lane's prefix test refuses. The agreement assumes the lane's bash runs
  in a UTF-8 locale, where `?` matches a character rather than a byte.
- **Root-only names.** `DENY_CORE` — `Makefile`, `GNUmakefile`, `makefile`,
  `skeleton.mk`, `.skeleton/`, `.maestro.yml` — is root-only in the lane. Maestro has no
  root-only name form, so they deny at every depth there — it denies more,
  safe.
- **Globs in a deny name.** The lane compares every deny name literally;
  Maestro reads `*`, `?` and `[...]` in one as a glob, which matches a
  different set and can deny less. So the check refuses a required name
  holding any of `*?[]\`, naming its line. None ships with one; the guard is
  for the project-edited `agent-denied-names`.
- **The fold agrees.** Maestro folds a deny name and every path segment NFKC
  then Unicode casefold, as the lane does (`docs/guards.md` § The fold), so an
  exotic Unicode spelling — `ſ` for `s`, a fullwidth letter — is denied by
  both.

## Epic mode

**One `agent:go` on an epic builds every lot that is ready, in one run, as one
pull request.** An epic is an issue carrying the plan and a `## Tasks`
checklist of `- [ ] #n …` lines; a lot is an issue carrying its brief — `###
Owns`, `### Blocked by`, `## Tests to land`, and a `## Reproduction` when a RED
run is owed. Parallelism is Claude Code sub-agents inside one run, one per lot
of a wave, spawned together — not a job matrix. It reuses the lane: what epic
mode adds is the plan step in `route`, the `agent-epic` implementer, and the
`lots` job between it and `publish`. `agent`'s grant, prompt and 70-minute
model step are unchanged, and the suite pins them apart from the epic's.

### Detection and the plan

`.github/agent-plan-epic route` runs in `route`'s plan step for **every**
labelled issue. It first reads the issue's sub-issues through the REST API.
**Only a list is an answer**: any failure — a 404, which is also what a token
that cannot read the issue gets, an error, a timeout — refuses the run, so an
epic is never read as a single issue because GitHub failed. An issue is an epic
when it has sub-issues, or when it has none, is titled `epic:` in any case and
its `## Tasks` lines reference issues. Anything else is `epic=false`, after the
open-PR cap (§ Caps).

**The lots are the ones the labelled body's `## Tasks` names.** With
sub-issues, a lot is a sub-issue those lines name; a sub-issue they do not name
is skipped as "not listed in the epic when it was labelled", a Tasks line that
is not a sub-issue as "not a sub-issue of the epic", and a sub-issue in another
repository — whose number means something else here — as "in another
repository", shown as `owner/repo#n`.

**The epic itself is refused** when its body carries a reproduction heading,
exact or near-miss (§ The issue contract); when it carries
`agent:runtime:openrouter`, since only Claude Code builds an epic; when it names
more lots than `MAX_CHILDREN`; when either cap variable is malformed; when the
open-PR cap is already reached, or a lane pull request of its own is open that
is not a finished epic run (§ Caps); when no `agent:go` label event by a user
is found on it; and when **two lots own a common file**. That is checked over
the lots the per-lot skips below leave — a closed lot sharing a file with an
open one is no clash — but before the blocker settling and the
`AGENT_MAX_LOTS` cut, so a lot either would drop still clashes. Ownership is
exclusive, so a clash is a plan error:
the refusal names both lots and the path, compared folded (`docs/guards.md`
§ The fold), a directory by prefix, and a file and a directory at one path
clash, since git holds one. It once skipped the later lot instead, and on a
downstream-project epic the later lot was the integration lot, so the epic
shipped without it. `/specify` runs the same `overlap` check across every lot
body before it files the first lot.

**Each lot is authorised as `route` fetched it**, in one GraphQL request with
route's own read token. A lot is **skipped**, with its reason in the plan, the
job summary and the pull request body, when:

- it does not exist, or is a pull request, not a lot issue;
- the epic's Tasks line marks it `— human` or `— blocked on <a decision>` —
  the epic's status text can only take a lot out, and `blocked on #12` does
  not, since the lot's own `### Blocked by` is what is read;
- it is closed, or not written by a user;
- its body was edited after the epic's newest `agent:go` label event, so nobody
  authorised that text;
- it has no `## Tests to land` with content; a near-miss, a duplicate or an
  empty `## Reproduction`; or an open decision in `### Blocked by`;
- it declares no `### Owns`, or an entry outside the grammar: an entry is a
  literal file path, or a directory ending in `/`, one backtick pair removed and
  nothing else — no whitespace or annotation, no glob character, no directory
  without its `/`, nothing absolute, no `..`, no empty or `.` component, not
  itself a path in `.github/agent-integrator-paths`, and not inside a directory
  listed there;
- an agent pull request for it is already open;
- `.github/agent-write-boundary`, run over its declared paths, refuses one;
- it is blocked by an issue that does not exist, is open and not built in this
  run, or was closed other than as completed, or by a pull request not merged —
  to a fixpoint, so a skip strands the lots waiting on it;
- it falls past `AGENT_MAX_LOTS`, the lots kept in wave order and then checklist
  order; the blockers are settled again after the cut.

**Waves** are the `### Blocked by` edges inside the build set: wave 1 has no
blocker in the set, and a cycle refuses the run. **Zero buildable lots refuses
the run**, naming why each was skipped.

`route` writes the plan — the base commit, each lot's wave, owned paths, whether
it owes a RED run, its body SHA-256, and the skipped lots by number and reason
— with the epic's body and each built lot's brief, and uploads them as the
`agent-epic` artefact. `route` runs no model, so that artefact is the trusted
copy that `agent-epic`, the review loop's reviewers and referees, and `lots`
read. No issue title reaches the
model. Beside the plan, never in it, sits the claim deny-list,
`claims-deny.json`: the `### Owns` of every skipped lot still due to be built —
open, written by a user, not edited after the label — including the lots
skipped before the plan was made (a sub-issue the Tasks did not name, a Tasks
line that is no sub-issue). `agent-epic` deletes its copy before the model
runs; only `lots` reads it (§ After the run).

**The integrator paths** are `.github/agent-integrator-paths`: each line a
literal file, or a directory ending in `/` that is the integrator's whole. A
lot owning a path inside one is skipped, and a claim on one is refused.

### The run

`agent-epic` holds what `agent` holds, `contents: read`, on the slot `route`
picked, for 360 minutes, of which the model step has 330 so that a build its
limit stops is salvaged rather than lost (§ Salvaging an unfinished run). The
project's toolchain installs the checkout's dependencies once. No step makes a
worktree, a branch or a git identity: nothing in the job commits.

**Every lot builds in the one checkout.** The orchestrator works wave by wave,
lowest first, a later wave building on the tree as the earlier ones left it.
For each wave it spawns one builder per lot in a single message —
`lot-builder-opus` for a lot whose entry in `.agent/plan.json` has
`"reproduction": true`, `lot-builder` for every other (§ Which model runs
where) — each told its lot number, its brief, the paths it owns, the seams it
must honour and whether it owes a RED run. A builder writes only its `### Owns` paths — plus
`.agent/red-run-<n>.txt`, before the fix, when one is owed — knows another lot
is writing its own paths at the same moment, so a failure in a file it does not
own is reported rather than fixed, and runs no git command that writes. The
paths in `.github/agent-integrator-paths` are the orchestrator's alone: a
builder names the edit it needs there, and the orchestrator makes it once the
wave has returned. **A file no lot owns** and that is not an integrator path
goes the same way, and the orchestrator then **claims** it for that lot: one
line `<lot number> <path>` in `.agent/claims.txt`, a literal file, never a
directory or a glob, and never a file another lot owns, built or skipped, or a
registry file. After the last wave it finishes the integration — every
registry line a lot reported, and the integration lot, when the plan has one,
wiring what the others built. Each lot gets one read-only `lot-reviewer`, on its
brief and `.agent/review-lot-<n>.diff`, which the orchestrator writes with `git
diff --output=… <base> -- <the paths the lot owns>` and the files claimed for it;
a file the lot created is
untracked and missing from that diff, so it is named apart and read whole. The
reviewer reports missing work as well as wrong work, and the orchestrator fixes
what survives inside that lot's paths. Last, it runs the tests, build and lint
the lane grants and writes `.agent/pr-body.md` and `.agent/commit-type`.

**Why one checkout, and what it costs.** A live run (CLI
2.1.283) gave each lot a worktree on a `lot/<n>` branch, and the CLI refused
every git command issued after a `cd`, so no builder could commit on its own
branch; the orchestrator committed every lot in the main checkout and left each
lot branch empty. This is the lane's one exception to `AGENTS.md` step 2's
worktree-per-lot rule, and its price is the one that rule exists to avoid: lots
share one tree and its caches, see half-written neighbours mid-wave, and can
write inside a neighbour's paths — which `lots` reads as the neighbour's work,
since it refuses only a path **no** built lot owns.

That run also measured what the budgets rest on: 46 minutes for four lots, and
132 orchestrator turns against 456 tool calls between it and its sub-agents,
which suggests `--max-turns` does not count a sub-agent's turns — one run, and
the docs do not say. What bounds the build, each pinned by the structural suite:

- **`--allowedTools` is `agent`'s grant plus** `Agent(lot-builder)`,
  `Agent(lot-builder-opus)`, `Agent(lot-reviewer)`, `Bash(git status *)`, `Bash(git diff *)` and
  `Bash(git log *)` — the space-wildcard form, which also matches a bare `git
  status` — and the same `command_permissions` grants as `agent`'s; a
  formatter the builders run is one of those (§ Bootstrap, per repository).
  No `add`, `commit` or `merge`, no push, worktree, branch or
  install. An `Agent(<name>)` allow rule gates nothing — the Agent tool needs no
  permission.
- **`--agents`** defines the three sub-agents, each on its role's model and
  effort (§ Which model runs where): the two builders with 300 turns each —
  `lot-builder-opus` is `lot-builder`'s prompt and budget on the review model
  — and the reviewer with 150 and only Read, Glob and Grep.
- **`--disallowedTools`** refuses an Agent call setting a model, an isolation
  (a worktree branched from the default branch, outside the fence) or the
  background; every built-in type; and every project agent under
  `.claude/agents/` — the suite holds that list to the directory.
- **`settings`** is the read fence plus four variables: sub-agents in the
  foreground, no sub-agent spawning its own, no built-in agent type, and the
  shell returned to the checkout root after each command, so a `cd` never leaks
  into the next call. No sub-agent model variable: each definition carries its
  own.
- **`--max-turns 400`** for the orchestrator, and `AGENT_MAX_LOTS` lots,
  `DEFAULT_MAX_LOTS` when unset; the model step's 330 minutes bound everything
  together.

**The git grant writes no history, but it is not read-only, and what is left is
code execution a human accepted as such.** `acceptEdits` lets the model write
any file under the checkout, and every granted git subcommand honours
executable config from the repository it finds from its working directory —
`git status` runs `core.fsmonitor`, `git diff` runs `diff.external` and
textconv drivers — so a planted repository runs a command of the model's
choosing (reproduced on git 2.50.1). `git diff` or `git log` with `--output=`
writes any path — which is how the reviewers get their diff — and `git diff
--no-index` reads outside the read fence. The scrub is off and the runner has
egress. What bounds it is what bounds a granted test command: no write token in
this job, and `publish`'s boundary over the patch.

**Collect** is `agent`'s, staging the working tree every lot wrote and diffing
it against the event's commit, a value nothing on the runner can move:

```
git add -A -- . ':(exclude).agent'
git diff --cached --binary "$BASE" > .agent/agent.patch
```

`worktrees/` is gitignored, so `add -A` skips it with no exclude; an exclude
naming it made git refuse the whole add, which failed every epic Collect run
from a checkout where `worktrees/` existed. The RED runs owed are route's
`red_lots`, read off the briefs a human wrote, and each must be a non-empty
`.agent/red-run-<n>.txt` when the run finished. The lot review diffs stay
under `.agent/` and ride in the `agent-patch` artefact: they are the reviewers'
evidence. Nothing on this runner says which lot a path belongs to.

### After the run

**`lots`**, on a fresh runner holding no secret but its own token, over a
checkout of the parent the synthesis decided, with `issues: read` and `pull-requests: read` that only the epic's
closing line uses — a Tasks line naming a pull request resolves to a
`PullRequest`, which GitHub serves only to a token holding the second — runs
`agent-plan-epic lots` over route's `agent-epic` artefact and the candidate
the synthesis chose — the implementer's `agent-patch` or a referee's — read as
data. Each referee already ran the attribution half on its own candidate
(`agent-plan-epic attribution`, § The referee), as an early refusal; this is
the check of record. **Attribution is by declared ownership,
never by history.** It applies the assembled patch to a throwaway index on the
base and lists its paths with `--no-renames`, as `publish` does. A path in
`.github/agent-integrator-paths` is always the integrator's, even under a
directory a lot owns. Every other path goes to the one built lot whose `###
Owns` covers it, or, failing that, to the lot that claimed it; a path two lots
cover, or one no built lot covers or claimed, refuses the publish with a fixed
`problem` naming no path — the paths go to the log. It then composes the pull
request body (§ Closing the issue), and its job summary names the lots closed,
the lots not closed and why, and whether the epic is closed or left open.

**A claim is untrusted input**, since the orchestrator wrote it, and it can
only move a path from refused to one lot's. `.agent/claims.txt` is read to a
fixed grammar — `<lot number> <path>`, one space, the path from a closed
character set — bounded by `MAX_CLAIMS_BYTES` and `MAX_CLAIMS` in
`.github/agent-plan-epic`, and any line that is not a claim the lane honours
refuses the whole publish: a lot not built in this run, a directory, an
integrator path, a path outside the `### Owns` grammar, a path any lot's
`### Owns` covers, a path claimed twice — all compared folded — and a path
route's deny-list reserves for a skipped lot still due. A claim never counts
as its lot landing: the pull request lists it under the lot, and closes the
lot only by the lot's own paths. The deny-list never reaches the model, so it
cannot steer what is claimed.

`publish` runs only once `lots` succeeded, checks the assembled patch exactly as
for one issue, lists each built lot's brief SHA-256 from route's output in the
commit message, and opens the pull request — titled after the epic, a draft
when the run did not finish or the synthesis decided one — with the body `lots`
composed and the synthesis comment. `verify-ci` then
watches for its gate to start (§ CI on the lane's pull request), and `report`
removes the epic's `agent:go` and comments on it, whatever the outcome; a
re-label builds what is left once the epic's pull request is finished and not
a draft, and is refused while it is a draft (§ Caps).

**Weaker than one issue, stated rather than implied equal**: every lot shares
one runner, one model credential, one 330-minute budget and one working tree;
ownership says whose a path is, not which builder wrote it; and each lot's
review is one model in one pass. **A composition defect needs the assembled
diff read by a human-driven review**: on a downstream-project epic two lots were each
fine alone and broke together, and only an Opus review of the assembled diff
saw it. Review before publish reads the assembled patch with two families
and a referee, but it approximates `full-review` rather than equals it
(§ Review before publish), which is why `AGENTS.md` § Autonomous agent still
owes a lot-built bot pull request a human-driven `full-review` before it
merges.

## What CI does and does not prove

**The lane refuses to start until the gate is filled in.** `gate.yml` asks
`make gate-ready`, and while the answer is no it **skips** `make all` and
reports success — deliberate, so a skeleton clone does not carry a permanently
red check (AGENTS.md § Gate). A human author knows their own gate is unfilled;
nobody stands behind a bot pull request to know it. So readiness in `route`
asks `make -s gate-ready`, after the checkout and before any model, and refuses
with the first unfilled target. It is the gate's **existence** that is
checked, never its verdict. **This skeleton cannot run its own lane**: its gate
is placeholders by design.

**A green gate on a bot pull request is not evidence.** The agent writes the
tests, and a test runner's configuration lives in the test root it is allowed to
write: a three-line `conftest.py` or a `pytest.ini` makes a failing suite exit
0. This is true of any contributor's pull request, human or not — it is the
reason code review exists. The reviewer reads the test and configuration files
the diff adds. **The same holds for `final-verify`'s gate before publish**: it
runs the same commands on the same tree, so it shows the gate passing on what
is published, not that the gate tests anything. What the review loop adds is
that a referee's edit to runner configuration is classed `production` and owes
another cycle (§ Further cycles, and who decides them); the implementer's own
configuration is read by the reviewers like any other file.

## CI on the lane's pull request

**A lane pull request gets `gate.yml`'s ordinary `pull_request` run, like a
human's.** `publish` opens it with the lane's App token (§ The GitHub App), and
a pull request an App opens starts its runs by itself. One opened with
`GITHUB_TOKEN` did not: its `pull_request` runs sat in an approval-required
state until somebody with write access clicked "Approve workflows to run", and
until then the pull request listed no check at all — a downstream-project pull request, its run at
`action_required`. `gate.yml` therefore takes no `workflow_dispatch`, and
nothing dispatches it. Its run checks out the pull request merged with the
latest default branch, and it reports under the same check names a branch
protection rule requires of a human's pull request.

**`verify-ci` watches that run start, and starts nothing.** After `publish`, it
polls `gh run list` on `gate.yml` for a `pull_request` run on the commit
`publish` pushed — up to `POLL_ATTEMPTS` times, `POLL_SECONDS` apart, both in
its env — and answers one of three words, which `report` puts in its comment:
`observed`, a run started; `held`, a run sits at `action_required`, which the
App token exists to prevent; `unobserved`, none appeared in the window. The
last two fail the job. It holds `actions: read` and nothing else, no checkout
and no App secret. The branch is the literal one `publish` pushed, built from
the event's issue number and the run id; the commit is `publish`'s output,
read again as 40 hex characters before it reaches a filter.

**`!cancelled()` is load-bearing.** Its condition is `${{ !cancelled() &&
needs.publish.result == 'success' }}`. A bare condition keeps the implicit
`success()`, which reads every job upstream, and two of the three implementers
are skipped on every run, so in the downstream-project it was false every time (against
the job this one replaced). The structural suite pins the
condition and catches the implicit-success mutant.

**What the gate tests, and when.**

- **Before `publish` and after it.** The final gate runs `gate.yml`'s commands
  on the exact tree and parent to be published (§ The final gate, on the
  default branch being published), so a red gate is caught before the pull
  request exists and opens it as a draft whose synthesis says **Gate failed**:
  a downstream-project lane pull request, from before that gate existed, opened with its lint
  job failing. `gate.yml`'s `pull_request` run on the pull request is
  still the run the branch protection rule reads, and the one that sees the
  merge with the default branch as it then stands.
- **The merge with the default branch as it stood when the run started.** A
  later push to the default branch re-runs nothing on the pull request by
  itself; `agent-resync.yml` merges the default branch into the lane branch,
  and that push starts the next run (§ Keeping lane pull requests current).
- **No `concurrency:` group.** A group keeps at most one pending run and cancels
  any other pending one whatever `cancel-in-progress` says, so pushes landing
  on the default branch while a gate runs would lose their verdict. Every
  commit gets its own gate; the structural suite refuses a group at either
  level.

**Model-written code runs in CI with nobody having clicked anything.** What
runs under `gate.yml` on a lane pull request is the model's tests and whatever
the project's `make` targets execute, with a `contents: read` token. No
`harness` or `gate` step references a secret; the one secret reference in the
file is `action-pins`' `GITHUB_TOKEN`, on the step that resolves tags, and that
job runs only the pin verifier (`AGENTS.md` § Gate). A `pull_request` run uses
the workflow file and the root `Makefile` from the pull request's merge commit,
and the lane cannot change either, since `.github/` and the root `Makefile` are
in the write boundary's deny core. Every checkout persists no credential, so a
test cannot read the run's token out of `.git/config`, and every action is
pinned to a commit SHA carrying a `# <tag>` comment the `action-pins` job
resolves, since a moving tag is code chosen by whoever moves it. The approval
click this removes stopped CI starting on an agent's pull request with nobody
having looked; a human decided that a pull request with no check on it was the
worse outcome (`docs/decisions.md`).

## Keeping lane pull requests current

`.github/workflows/agent-resync.yml` keeps every open lane pull request merged
with the default branch, so a lane pull request's gate keeps testing it
against what it would merge into, and two lane pull requests do not each pass
alone and break together. Ported from the downstream-project, where sessions had merged the
default branch into agent branches by hand, and one lane pull request merged
after another had broken the default branch's lint, neither's checks having run
against the other's change. It is skeleton-owned: it carries no project
toolchain, and runs no program from the tree.

**When it runs**: on a push to the default branch, on a completed `gate.yml`
run on an `agent/issue-*` branch of this repository, and on a half-hourly
schedule that sweeps what both missed. No `workflow_dispatch`, deliberately: a
dispatch names a ref, and run from a branch it would run that branch's copy of
the file, with the App's private key in reach. Every run merges the default
branch as it stands then, read from the repository itself, since a schedule's
event carries no repository; an empty or unreadable answer refuses the run.

**What it does**, in three jobs:

- **`lanes`** counts the open lane pull requests — head `agent/issue-<n>-<run>`,
  base the default branch, same repository — with `pull-requests: read` and no
  environment. With none, nothing else runs: no token is minted while idle.
- **`resync`**, in the `agent-lane` environment, runs only when
  `AGENT_APP_CLIENT_ID` is set and `lanes` found work, so an unconfigured clone
  never requests the environment — a job naming a missing one may create it
  with no branch policy. It mints the App token with contents and workflows
  write, then for each pull request, up to a per-run cap stated in the
  workflow: fetches the branch; skips it when it already contains the default
  branch; leaves it alone while a `gate.yml` run on its head has not completed,
  for the `workflow_run` that run's finish starts — a push would move the head
  past the commit being tested, and with no concurrency group the pull request
  might never show a finished verdict (seen on a downstream-project pull request); computes the merge with
  `git merge-tree` from objects alone; and pushes the merge commit **without
  force**, so a human's push since the fetch refuses it and the next run tries
  again. It is a merge, never a rebase.
- **`conflicts`** says once on the pull request, with a marker per head and per
  kind, when the merge conflicts, or when the merged tree's `.github/` would
  differ from the default branch's.

**Why the `.github/` rule.** The App token here carries `workflows` write,
because a merge bringing the default branch's own workflow changes is refused
without it. What bounds that permission is the comparison made before any
commit: the pushed tree's whole `.github/` must equal the default branch's, so
the only workflow changes it can push are the default branch's own. A lane
branch never changes `.github/` (the write boundary's deny core), so a
difference means a human changed it there, and the merge is theirs.

## No database in the implementers

**Not ported from the downstream-project, deliberately.** Its three implementers each run a
throwaway Postgres as a job `services:` container, migrated from the default
branch's tree before the model, so its integration tests run rather than skip.
A skeleton has no database, and the structural suite refuses every `services:`
in every job: an image is code on a runner, and here the runner holds a model
credential.

A project whose tests need one starts it in a `run` step of its toolchain
profile in `.skeleton/project.json` — `implementer`, `opencode`, `referee`, or
`base` for all of them (§ Bootstrap, per repository) — and migrates it there
from the default branch's tree, before the model, so the database the model's
tests reach is shaped by nothing it wrote. To use a
`services:` container instead, narrow the suite's refusal to that one image,
pinned by digest rather than by tag — a digest names one image, a tag whatever
the registry serves next — on the implementer jobs only, in the same human
commit that adds it. An epic gets one database for all its lots.

## Branch protection

Required, and it must be configured rather than merely switched on:

- require a pull request before merging, **at least one approval**;
- **dismiss stale approvals** when new commits are pushed, and require approval
  of the most recent push;
- require the `make harness`, `make all` and `action pins` checks — a lane
  pull request reports them from its ordinary `pull_request` run, as a human's
  does (§ CI on the lane's pull request);
- **no bypass for apps or administrators** — the box most often left ticked,
  and the lane's own App is one of those apps: its token can write contents,
  and only `publish`'s literal `agent/` ref and resync's lane-branch filter
  keep it off the default branch until protection does;
- block force pushes.

A resync push is a new commit on the pull request, so with stale approvals
dismissed, every merge of the default branch into a lane branch asks for the
approval again. That is the rule working: what was approved is no longer what
would merge.

Until it is in place, the only thing between this lane and the default branch is
that `.github/` is in the boundary's deny core: a pull request that could edit a
workflow file could raise its own `permissions:` to `contents: write` and push.
That is one line of defence, and it is a shell script.

## Caps

At most `AGENT_MAX_OPEN_PRS` open pull requests on `agent/` branches, 2 when
unset. `route` refuses the next labelled issue before any spend, reading the
open pull requests a page at a time to the last one; `publish` re-checks with
`gh pr list --limit 100`. Counted by head-branch prefix rather than by a label,
because a label the model forgets to apply counts zero for ever. An epic is also
held to `AGENT_MAX_LOTS` lots per run (§ Epic mode).

**One issue, one open lane pull request**, whatever the count. A re-label is
refused, before any spend, when it would build work a pull request already
open is building:

- **An ordinary issue** beside its own open lane pull request — a salvaged
  draft included — found by its head branch, `agent/issue-<n>-`; or beside the
  open lane pull request of an epic it belongs to. Its epics are its GitHub
  parent, read through the API — a 404 is the answer "none", any other failure
  refuses — and every `Part of #n` its body names, the line `/specify` opens a
  lot's brief with. Any open lane pull request for one of those refuses,
  whether or not that run built this lot.
- **An epic** beside an open lane pull request of its own, unless that pull
  request is a **finished epic run**: not a draft, its **first** attribution
  line naming this epic — the lane's block precedes the model's text, so the
  first is the lane's, where the last could be the model's — and no line saying
  the run did not finish. A re-label beside such a pull request builds what is
  left: its `Closes` lines already make the planner skip each lot it landed.
  Anything else — a salvaged draft, promoted or not, or a run that built the
  epic's number as one issue — closes no lot, and building again would
  duplicate it. `finished_epic_pr()` in `.github/agent-plan-epic` is the rule; a
  human editing the pull request body can still forge the line, which is that
  human's call.

**Every run that reaches `report` removes `agent:go`**, a published pull
request's included, so that a re-label is a fresh `labeled` event. A label
still on the issue would make that re-label start nothing, silently — which
is what a published run used to leave: a downstream-project epic kept the label after a
published run, and its re-label started no run until the label was removed
and applied again. Re-applying it starts a run; whether that run builds is
the rule above, and `report`'s comment answers it for the outcome at hand:
after a failure it retries; while the run's pull request is open, a re-label
of a single issue is refused, so that pull request is merged or closed first;
an epic's re-label builds the lots it left once its pull request is finished
and not a draft — settled and marked ready with `gh pr ready`, or merged —
and is refused while it is a draft. `report` removes the label **before** it
comments, so a comment that fails cannot keep it. A removal that itself fails
— a 5xx, a rate limit — is not fatal at once: the comment is still posted,
saying the label could not be removed and must be removed by hand, and only
then does `report` fail. What keeps the label is that failed removal, and a
run `report` never sees — it runs when
`route` said it was ready or named a problem, so a clone with no Claude
credential, where `route` exits quietly, leaves the label on the issue, as
does a `route` that dies before saying either. `agent-workflows.test.sh`
holds every way out of `report` to the removal, then the comment, then the
failure a kept label owes.

**The cap can be exceeded, and is a budget rather than a lock.** Neither count
is atomic with the push, and two *different* issues labelled at the same moment
can both observe one open pull request and both proceed: `concurrency` keys on
the issue. Its group is the issue plus `go` for an `agent:go` label, so two
`agent:go` runs on one issue never run at once and the newest pending one is
kept; every other label gets a group of its own run id, since `route` skips it
and, sharing the issue's group, it would cancel a pending `agent:go` run.

**Turns and time**, the model step's limit then the job's:

| Job | Turns | Time |
| --- | ----- | ---- |
| `agent` | 300 | 70 of 85 minutes |
| `agent-opencode` | 80 steps | 30 of 45 minutes |
| `agent-epic` | 400 for the orchestrator; 300 per builder, either one, 150 per reviewer | 330 of 360 minutes |
| `review-c1`, `review-c2`, `review-c3`, `review-conflict` | 300; 150 per `patch-reader` | 100 of 210 minutes, and 100 more for the one retry on the alternate slot (§ Subscription token rotation) |
| `openrouter-c1`, `openrouter-refute-c1` | one request, `TIMEOUT_S` | 25 minutes |
| `referee-c1`, `referee-c2`, `referee-c3`, `conflict-resolve` | 300; 150 per `finding-reader`, a referee's alone | 70 of 85 minutes |
| `classify-c1`, `classify-c2`, `synthesis` | no model | 10 minutes |
| `final-verify-select`, `final-verify-conflict-select`, `final-verify-pins` | no model | 10 minutes |
| `final-verify-gate`, `final-verify-fallback`, `final-verify-conflict-gate` | no model; one unit a leg, `make harness` 45 or a target 60 | 75 minutes a leg |
| `final-verify`, `final-verify-conflict` | no model; the verdict | 5 minutes |
| `close-done-issues.yml` | no model | 5 minutes |

The turn caps rest on live runs that met them: the single-issue cap was
raised after a complete patch was discarded at 43 turns of 40 (§ What the
model may do), the review's to 150 after a finished five-lot review was
discarded at 67 turns of a cap of 60 (§ Cycle 1: two reviewers, two families),
and the referee's to 150 after one finished in 104 of 100 (§ The referee).
Every 150 then went to 300 together, since features grew past it — a downstream-project
`referee-c1` ended at 151 turns of 150 with its candidate unassembled — and
the read-only readers (`patch-reader`, `finding-reader`, `lot-reviewer`) to
150; the orchestrator keeps 400. Each model step's limit follows its cap: the
harness holds every Claude step's own limit to at least 13 seconds a turn of
its `--max-turns`, the slowest rate the downstream-project measured (a referee's 151
turns in 29.3 minutes, another's 103 in 21.2), rounded up, so a raised cap
cannot outrun the step that bounds it. That counts the caller's own turns
only: a delegating step's readers run inside its wall time and outside its
cap, which is why a review's step has 100 minutes rather than the 65 its own
300 turns need at that rate. Each job keeps the room it had around its step;
an epic's job is at 360 minutes, the hosted runner's own ceiling, so the
builders' doubled caps buy an epic 60 more minutes and no more.
`--max-turns` bounds turns, not tokens or spend. Whether it counts a
sub-agent's turns the docs do not say; one live run suggests it does not
(§ Epic mode).

**What review before publish costs** is bounded by these limits and by
`AGENT_REVIEW_MAX_CYCLES`, not measured: nothing here has run it live. A run
that gets a patch costs at least one Claude review on the same account and,
when `OPENROUTER_API_KEY` is set, one OpenRouter request; a finished run with
the cap above `0` adds the refutation request and, per cycle up to the cap, a
referee run and — for cycles 2 and 3 — a review run; a conflict adds a
resolution and its review; and every run that finished pays the gate's wall
time. The longest path
is the sum of its jobs' limits above. Every step stamps its tokens, wall time
and cost, and the synthesis footer sums them, so the first runs are what
measure it. A refusal before the model costs none of it.

**There is no spend control on an `ANTHROPIC_API_KEY` run**; a Console
workspace limit is the only place to set one. On a subscription-token run the
bound is each subscription's own usage limit, and on OpenRouter the key's own
spend limit. A slot that runs out *during* a run fails like any other model
error.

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

**One pick, every Claude job.** `route` runs the picker once, after readiness —
so a refused issue spends no probe — and only on the token path. It writes two
outputs: `slot`, the suffix of the secret name (`""`, `_2`, `_3`, `_4`), and
`slot_index`, the same slot as `1`–`4`. Every Claude step authenticates on
`secrets[format('CLAUDE_CODE_OAUTH_TOKEN{0}', needs.route.outputs.slot)]`, so
the implementer and every Claude job of the review loop bill one account; `agent-diagnose` records
`slot_index`. On the API-key path both are empty and the expression names slot
1, which readiness guarantees is unset. A review's one retry (below)
authenticates on the same lookup with `alternate` for `slot`.

**One dynamic lookup, not the downstream-project's static chain.** The downstream-project maps its index
back through four static references, `(slot == '1' && secrets.…) || …`, so
every Claude runner references — and is sent — all four tokens, and the model's
code can read every account's. Here the one lookup is meant to hand each
runner only the token it runs on. The price is that a dynamic lookup names no
secret and could resolve any secret the repository holds, so the structural
suite pins its exact text, allows it only as the `claude_code_oauth_token`
input of the Claude jobs — `CLAUDE_JOBS` in the suite — and the `alternate`
form only on a review's `model-retry` step, and refuses every other dynamic form —
`secrets[…]`, `toJSON(secrets)` — anywhere. That GitHub delivers only the
resolved secret to the runner is the design's premise; no live run here has
observed it.

**The probe** is one `max_tokens: 1` request per configured slot and per model
the run requires — under the Claude runtime the model `route`'s `implementer`
step chose, passed to the picker as `AGENT_DEV_MODEL`, and the review model
(§ Which model runs where); the review model alone under OpenRouter — because
a plan can cap one model while another still has room. Two roles on one id are
probed once, which is what an issue owing a RED run gets: its implementer is
the review model.
The token reaches `curl` only through its stdin config, never argv; logs and the
job summary name slots, never values. A token outside the setup-token
character set is not sent at all and reads `malformed (not sent)`.

**The probe is shaped like Claude Code's own requests**, because the downstream-project
saw a bare request answered 429 on three fresh tokens within a second, and the
working hypothesis is that the API serves a subscription token only to a request
that looks like Claude Code's. Read out of the Claude Code binary by that port
(2.1.283, and re-read unchanged in 2.1.284), it sends: `anthropic-version`; `anthropic-beta:
claude-code-20250219,oauth-2025-04-20`; `x-app: cli`; `User-Agent:
claude-cli/<version> (external, cli)`; and Claude Code's identity sentence as
the first system block. Claude Code's optional attribution block and session
ids are not copied. **The version is the CLI the pinned `claude-code-action`
installs**, stated on each pin's comment as `(installs Claude Code <version>)`,
and the structural suite fails unless the picker's `PROBE_CLAUDE_CODE_VERSION`
equals it and is at least `MIN_CLAUDE_CODE`: the API gates a model on the CLI
version. The response carries
`anthropic-ratelimit-unified-5h-utilization` and `…-7d-utilization` as
fractions. **These headers are Claude Code's internal contract, not a public
one**; if they disappear, rotation degrades to the spreading below.

**Retry.** A 5xx or a curl-level failure is retried — `PROBE_ATTEMPTS`, backing
off by `RETRY_DELAY_SECONDS` times the attempt — before a slot reads as
unreachable, so one transient error does not cost a one-slot repository its
run. Each slot ends with a status: `usable`, `invalid/expired/refused`
(401/403), `exhausted` or `throttled` (429, told apart by
`anthropic-ratelimit-unified-status`), `probe rejected` (any other 4xx — a
retired model id or a changed beta fails every slot alike), `unreachable`, or
`malformed (not sent)`. A refused probe's error type, clipped message and
limit headers go to the job summary, redacted — the slot's own token matched
before and after control characters are deleted, every `sk-ant-`/`sk-or-`
shape, and the word after `bearer`.

**The choice.** A slot is usable when every required model answered 200. Its
score is the highest utilisation over its required models and both windows,
so an account near its weekly cap, or near its cap on one model, rests even
when the rest is fresh. A slot exhausted on **any** required model is never
picked, not even unprobed. The lowest score
wins; scores within `TIE_MARGIN` of it tie, and so does every usable slot as
soon as one is unmeasured. A tie is broken by the run id, so concurrent runs
spread across accounts. Least-used-first gives every account roughly the same
share — **approximately**: two issues can run at once, and a run's own
consumption lands after the choice.

**No ceiling.** A slot at or above `RESERVE_THRESHOLD` is still used when it is
the best available; the job summary gives the slot, score and threshold, and
the issue comment says the run was on a reserve token.

**The probe ranks; it does not gate.** With no usable slot, the picker **falls
back** to an unprobed pick by run id, with a warning in the job summary, an
annotation naming each slot's status, and a line on the issue — because the
request shape is the part the API has not confirmed, and a shape Anthropic
refused would otherwise turn a lane that worked into one that refuses every
run. The fallback ranks: a slot that may still work — throttled, 5xx,
unreachable, probe rejected — first; a 401/403 on any required model, the one
answer about the token itself, only when nothing else is left, and the warning
says so; an exhausted or malformed slot never. **The lane refuses only when
every configured slot is exhausted on some required model or malformed**,
before any model, and `report` names the reason. Probing a second model lengthened
the picker's worst case; its header states the arithmetic, and `route`'s and the
warm-up's `timeout-minutes` were raised to hold it.

**The alternate, and the one retry it buys.** The picker also writes
`alternate` and `alternate_index`: the best-ranked slot other than the pick,
in the same two spellings, drawn from the pool the pick was — the usable
slots ranked as the pick ranks them, or on a fallback the sendable,
non-exhausted ones, a slot that may still work before a refused one — and both
empty when that pool holds no other slot. `alternate_index` decides whether
there is one: `alternate` is empty for slot 1 too. `route` hands both on, and
the job summary names the alternate.

A review job — `review-c1`, `review-c2`, `review-c3`, `review-conflict` — uses
it once. A downstream-project review hit the subscription's session limit fourteen
minutes in, and its pull request opened as a draft with no finding from it: a
usage limit is a retry, not a verdict. So:

- **the signal** is `agent-diagnose`'s `rate_limited`, read off the run's own
  result: true only when the run ended in error (`is_error: true`) and either
  the API status was 429 or the last assistant message carried the SDK's
  `rate_limit` error class. A limit met earlier and followed by another error
  is that error's run; an overloaded 529, a 5xx, an auth or a billing error is
  not retried, and no wording is matched, since it changes with the limit and
  the CLI release. The file is one the model's code could rewrite: a forged
  `true` buys exactly one more review on another slot;
- **a review the limit cut short after it wrote both its files is kept**, and
  stamped as before: `complete` holds `envelope.json` to exactly one JSON
  value, an object — a stream like `1 {}` fails, as it fails the stamp's
  reader — and `review.md` to non-empty, by `jq` and `test` alone. A kept
  review counts as finished whatever its result says, so the stamp runs, and
  still validates the envelope: one rule, where a kept review whose result was
  not `success` had been neither retried nor stamped;
- **otherwise, with an alternate, the review runs once more on that slot**,
  the model step copied whole but for its token, which the structural suite
  pins. It starts from the first attempt's exact starting tree, `.git`
  included: a `snapshot` step copies the checkout aside right before the
  model, and `retry-clean` removes every entry and copies the snapshot back,
  so neither an input the first attempt edited under `acceptEdits`, a
  half-written envelope, nor a git config, hook or filter it planted survives.
  The restore runs no git command: until it is done, `.git` is the first
  attempt's, and its hooks, filters and fsmonitor are programs. The first
  attempt's execution file and diagnostics, uploaded before, are removed so
  the retry's are read alone, and uploaded under a name of their own;
- **`finished` and the refusal read the attempt that ran last**: the retry's
  outcome and result when `retry-clean` ran, the first attempt's otherwise.

**One retry, and its limits.** Nothing retries the retry. A second limit
leaves the salvage rule reading the retry as finished — a `failure` whose
result is `success` — so the job then fails at the stamp, which finds no
envelope, unless the retry wrote both its files first; the run is degraded as
any failed review is (§ Degraded, not lost). A retried review's usage total
counts the retry alone. The job's limit holds both 100-minute steps and the
salvage margin, 210 minutes. The implementers, the referees and
the conflict resolution do not retry: a slot that runs out there fails that
run, and re-applying `agent:go` picks again. An epic is the likeliest to meet
this: it holds one slot for up to its 330 minutes, the orchestrator and every
sub-agent billing that one account, then the loop.

**The warm-up.** A 5-hour window opens on the first request after the previous
one closed. `agent-warmup.yml` probes every slot at 07:07, 12:07 and 17:07 Paris
time on weekdays, so windows are already running — and reset sooner — when a
label lands. Each run spends one single-token call per slot on each of the
two models, as a Claude-runtime run requires.
GitHub gives a schedule no start-time guarantee: runs can be late or dropped.
`workflow_dispatch` runs it by hand, and its job summary is the quickest way to
see every slot's utilisation.

## Providers

Claude Code runs on Anthropic's own API, authenticated with a Console key or a
subscription token (§ Bootstrap, per repository). OpenRouter is reached twice,
neither time as Claude Code: the cycle-1 review and refutation, each one
request from a script (§ Cycle 1: two reviewers, two families), and the
OpenCode implementer an issue may choose
(§ Choosing the implementer). Routing Claude Code itself to non-Claude models
through a gateway is unsupported.

What swapping Claude Code for the Codex action would cost, since none of it is
a configuration change:

| | claude-code-action | openai/codex-action |
| --- | --- | --- |
| Opens pull requests | yes (unused here — `publish` does it) | **no**, applies patches only |
| Subscription auth | yes, and wired up here | no, API key only |
| Interactive `@claude` | yes | none |
| Reads `.claude/skills` | yes | no |

## What the workflow enforces, and what it leaves to the reviewer

`AGENTS.md` § Autonomous agent is the contract. Only part of it is
machine-checked, and the split is stated rather than blurred: `AGENTS.md` is
copied unread into every project, and a sentence claiming an absent guarantee
is the failure its § Conventions names first.

| Enforced by the workflow | Left to the human reviewing the pull request |
| ------------------------ | -------------------------------------------- |
| a `## Tests to land` section with content — on the issue, or on each lot of an epic — checked **before** the model is invoked | that the tests named are the tests landed |
| a `## Reproduction` owes a RED run: its near misses, an empty one and a duplicate are refused before any spend, and so is one on an epic's body; the run is refused before the model when the implementer grants no test command (`AGENT_CAN_RUN_TESTS`), and after it when a model step that finished left the RED record empty — an unfinished one is published as a draft that says no RED run was held | that the RED run fails at the pre-fix commit, and whether the input that must remain allowed is there |
| `.agent/commit-type`, when present, is exactly one of the eight types — read before the reviews are paid for, and again in `publish` | that the type is the right one, and what the diff does to production code, test contents and coverage |
| a pull request opens ready only when review before publish completed — every step succeeded, the final gate passed on what is published, and no `must` or `should` is left unresolved, deferred, unverified, contested at the cap or to a human; whether another cycle is owed is read off the diff by `.github/agent-review-cycle` and the class map, never off the referee; provenance in every envelope, ledger and manifest is stamped by a step that runs no model | whether a referee's fix or refutation is right — a refuted `should` ends on the referee's word, and the reviewers are models; under `AGENT_REVIEW_MAX_CYCLES=0` the cycle-1 findings are reported and not acted on, and do not draft the pull request |
| a non-empty pull request body from a model step that finished; an unfinished one gets a fixed stand-in line | that the body carries both languages and the three sections |
| the write boundary (§ The write boundary, and why the patch is never applied to the worktree), and in a directory `.github/agent-migrations` lists, added migrations only; for an epic, every path owned by exactly one built lot, listed in `.github/agent-integrator-paths`, or claimed for one lot under the rules of `docs/agent-loop.md` § Epic mode | whether each lot is complete — the lane closes one whose owned paths the patch touches, however much of its brief that is |
| a write beyond the issue's `### Owns` is named in the lane's block, read off the patch, never refused (§ Closing the issue) | whether a path outside the issue's Owns belongs in the change |
| only the lane's own lines close an issue from a lane pull request's body: the model's closing keywords are neutralised in its text and in every field the lane quotes; the epic closes only when nothing it lists is open as the body is composed, or later through `close-done-issues.yml` once everything it lists is closed as completed | whether anything it lists was reopened before the merge, and every closing form GitHub accepts that the rewrite does not know |
| the push and the pull request are the App's, its token minted after every guard has passed, with contents and pull-requests write only; its key is a secret of the `agent-lane` environment, which only `publish` and resync name; resync pushes no merge whose `.github/` differs from the default branch's | that the App, its permissions and the environment are set up as `docs/agent-loop.md` § The GitHub App says |
| no Anthropic or OpenRouter key shape, verbatim, under `.agent/` or in the patch | anything encoded or split; what the model's grant exposes (`docs/agent-loop.md` § What the model may do) |
| every model-written body posted on the pull request is neutralised — no image fetched, no raw HTML, no mention that pings | what the text says |
| that the project gate is **filled in** (`make gate-ready`), the allowlist non-empty, and the implementer's and the review loop's toolchains configured — checked before the model, because `gate.yml` skips `make all` and reports success while the gate is not | that the gate, once it runs, is testing anything |
| the gate's **verdict** decides draft or ready, and nothing else: the final gate runs `gate.yml`'s commands before publish, and `final-verify` reads its verdict, and a failure opens a draft whose synthesis says **Gate failed** | **a green gate on a bot pull request is not evidence.** The agent writes the tests, and a test runner's configuration lives in the test root it is allowed to write — a three-line `conftest.py` makes a failing suite exit 0. This is true of any contributor's pull request, human or not; it is why review exists. Read the test and configuration files the diff adds |

The unenforced half needs the project's own path layout and coverage tooling,
neither of which a skeleton has; § What ships, and what does not carries it as
work not yet built rather than as a guarantee.

### What a bot pull request carries

Pipeline step 9 in full — English then French, the three mandatory sections —
as the prompt asks and nothing checks; for an issue owing one, the RED run with
its command and exit status; and one comment, the synthesis of review before
publish (§ The synthesis comment). The RED run is kept in the `agent-patch`
workflow **artefact** with 90-day retention — an artefact rather than a log
reference, because retention policy can be shortened org-wide and an artefact is
downloadable rather than something to scroll. Every lane pull request opens with
a block the lane composes, not the model: its closing lines, and for an epic the
lots not built with their reasons, under a caution when the epic is only partly
built.

A pull request is opened as a **draft** when the OpenCode implementer built it,
since that path has not run live; when the run did not finish; when review
before publish did not complete; and when `publish` built it on a default branch
no gate ran on — re-parented there because that branch changed a workflow while
the run was in flight, or because it gained a migration the patch's own number
collided with, the patch's migrations renumbered above it (§ The final gate, on
the default branch being published, and § Append-only migration directories).
The draft is the human's to promote with `gh pr ready` once they have read why.

**The gate runs twice, once before the pull request exists.** The final gate
runs `gate.yml`'s commands on the exact tree and parent `publish` will push,
with no model and no write token on any of its runners, and a failure there
makes the pull request a draft, not a refusal. Then `gate.yml`'s own
`pull_request` run starts on the opened pull request as on a human's, and that
run is the run of record — the one branch protection reads (§ CI on the lane's
pull request). `agent-resync.yml` keeps every open lane pull request merged with
the default branch, so the gate keeps testing it against what it would merge
into (§ Keeping lane pull requests current).

### Which pipeline steps a bot pull request skips

Named in full, because a rule that says every plan is challenged while a whole
class of pull requests is not is worse than a rule with a stated bound. Nothing
about step 10 is skipped: merging is the human's.

| Skipped | Why, and what replaces it |
| ------- | ------------------------- |
| step 1's Codex plan challenge | the issue is the plan — for an epic, the epic and its lot briefs — and a human wrote or promoted it |
| step 2's lot machinery, for an epic | the lots are built by sub-agents inside one run, on one runner, one credential, one time budget and one shared working tree, each reviewed once by a read-only Claude sub-agent with no cross-challenge. **The assembled diff is built in lots, so the standing `full-review` of it in `AGENTS.md` § Review cycle applies before it merges**, driven by a human |
| step 3's fast loop | there is no author at a terminal; the referees run the tests their fixes touch, the final gate runs the gate's commands before the PR exists, and `gate.yml`'s `pull_request` run follows once it is open |
| step 4's review cycle, driven by the agent holding the plan | review before publish runs it in CI: two reviewers of two families and a cross-challenge in cycle 1, a referee on the review model that settles every finding, and the re-review rule of `AGENTS.md` § Review cycle mechanised by `.github/agent-review-cycle` over the diff and the project's class map, within `AGENT_REVIEW_MAX_CYCLES` — at most three cycles, as `AGENTS.md` § Review cycle allows |
| step 7's single hand-written commit | the bot lands one machine-written commit, typed from `.agent/commit-type` (`feat` when absent); the message names the issue, the SHA of the body the workflow validated and handed to the model, and for an epic the SHA-256 of each lot's brief |
| The standing threshold in `AGENTS.md` § full-review | a routine refactor trips it, and review before publish approximates `full-review` rather than equals it: cycles 2 and 3 are one model, the OpenRouter reviewer reads only what the script sends it, and no human referees the referee. **A bot PR on any row of that threshold, size rows included — which on a human's change only offer — gets a `full-review` before it merges**, driven by a human; review before publish does not count as one, though its synthesis comment is where that review starts |

## The structural suite

`.github/workflows/agent-workflows.test.sh` asserts the invariants that would
otherwise break silently, and `make harness` runs it. Its assertions are
structural rather than textual: credentials are computed per job across
workflow, job and step scope, and checked for **identity** rather than presence;
the label and author guards are resolved on the specific job that carries a
credential; step **order** is checked, and so is what may touch the index after
the boundary has read it.

**What the write job may do is an allowlist, not a list of routes somebody
remembered.** Its `run:` blocks are read as commands, not as text: lexed, split
on the shell operators, and the **command word** of each segment allowlisted —
plus the actions it may use, the `git` subcommands `GIT_ALLOWED` names, the `gh`
ones `GH_ALLOWED` names, no container, no service, and no shell the suite cannot
read. `contents: write` grants the Contents API, the merges API, tags, releases
and GraphQL, so enumerating the dangerous ones is the completeness problem the
write boundary itself refuses to take on.

**One parse feeds every check**, a rule about the suite rather than the
workflow: two readers of one line that disagree are a hole on their own. And
the `git` subcommand allowlist is what makes the ordering check finite: of the
subcommands it allows, only `apply` and `read-tree` write an index, so "every
index write precedes the boundary read" is a claim over a closed set.

The write boundary's own suite, `.github/agent-write-boundary.test.sh`, tests
**every deny-core entry against an allowlist that grants it** — the only form
of that test that can fail — and the paths that must remain **allowed**, since a
boundary that refuses legitimate work is how the lane ends up unused rather than
safe. The escapes that gave both suites their shape — the denylist that came
first, the wrapper list the command word replaced, the three readers one parse
replaced, `git send-pack` — are in `docs/decisions.md`.

## Limitations

- **Nothing in this lane has run live on this repository.** Where a section
  cites a live run or pull request, that is the live evidence for the
  behaviour, from the downstream-project's own copy of the code, and it is one run. Every other
  claim — the OpenCode runtime, review before publish, the neutraliser, the
  dynamic token lookup among them — is read from the code, the pinned tools'
  source or their docs.
- **The GitHub App path and the role models have not run live here.** The
  canary that would settle them: a small `agent:go` issue whose report says
  `verify-ci` observed the gate start; a default-branch commit touching
  `.github/workflows/` while a lane pull request is open, which resync should
  merge and push; and the default branch moving while a lane gate runs, which
  resync should leave alone until that run finishes.
- **Whether `route`'s token can read the `agent-lane` environment** on a
  private repository is unverified (§ The GitHub App). Where it cannot, the
  branch policy goes unchecked on every run, and `report` says so.
- **Not stated by the docs, and unobserved here**: whether `--max-turns`
  counts a sub-agent's turns (one live run suggests not, § Epic mode); whether several foreground Agent calls in one message run
  at once; whether a sub-agent inherits `--allowedTools` and the deny rules;
  whether the four settings variables take effect in the pinned CLI; whether
  a sub-agent's model is its definition's, as the downstream-project read it; whether a
  sub-agent's tool calls reach the execution file. Each is written so a failure
  shows in the diagnostics rather than silently.
- **Label names are quoted raw** in `agent-select-runtime`'s refusals, clipped,
  and `report` posts them on the issue without the neutraliser.
- **A duplicate `## Tests to land` can read two ways**: route's reader for a
  single issue adds every such section up, the epic planner reads the first. On
  a lot, a first empty section skips the lot — the safe direction.
- **The heading readers are fence-unaware** (the near-miss check aside),
  **column-0 only**, and blind to setext and block-quoted headings: an
  accident-grade guard on a human-written body, not a markdown parser.
- **The open-PR count is not atomic** with the push, whether read page by page
  in `route` or by `publish`'s re-check (§ Caps).
- **Several of the lane's test suites exceed the 800-line cap** of `AGENTS.md`
  § Conventions: `wc -l .github/agent-*.test.sh .github/workflows/agent-*.test.*`
  says which.
- **The last fixes landed after the last review cycle, unreviewed**: the size
  caps measured after neutralising rather than before, the mentions hidden
  after `_` and in character references, and the refusal of more than one `##
  Reproduction`.
- **`verify-ci` watches the pull request's gate start, never finish**
  (§ CI on the lane's pull request); the gate before publish is
  `final-verify`'s.
- **Review before publish has not run live here**, and what a cycle costs in
  time and money is unmeasured (§ Caps). Its first runs are the measurement:
  the synthesis footer and the job summaries carry every step's figures.
- **Under the kill switch, a cycle-1 `must` does not draft the pull request**
  (§ `AGENT_REVIEW_MAX_CYCLES`): only a cycle a referee ran counts for
  readiness, so with `AGENT_REVIEW_MAX_CYCLES=0` the findings are reported and
  the pull request opens ready when the gate passes.
- **A workflow file changed on the default branch between `final-verify` and
  the push, where the candidate does not apply onto the new default branch,**
  leaves the App token unable to push: no pull request and no draft. The
  refused push names the artefact holding the patch and the parent it applies
  to, so it can be rebuilt by hand. Where the candidate does apply, it is
  re-parented there and opens as a draft no gate ran on (§ The final gate, on
  the default branch being published).
- **The OpenRouter requests set no `zdr`**: a provider may retain the patch
  and the files sent with it (§ Cycle 1: two reviewers, two families).- **A forged result reads as finished.** A failed model step whose execution
  file says `success` is published as a finished run, ready rather than draft
  and carrying its `Closes` lines (§ Salvaging an unfinished run).
- **The closing decision is made when the body is composed**, and the window
  until the merge is the human's (§ Closing the issue). A lot closes on scope,
  not completion.
- **Closing-keyword spellings with an entity or a link *inside* the verb or the
  reference** — `Fi&#120;es #3`, `[Fixes](u) #3` — are not rewritten, and
  whether GitHub closes on them is unverified either way: its documented
  grammar is on the source, `KEYWORD #N`.
- **A re-label beside an epic's pull request is read off its body.** Whether
  an open epic pull request is a finished run is read from its first
  attribution line, which a human editing the body can forge (§ Caps).
- **Two lane pull requests can carry one migration number** when both publish
  before either merges (§ Append-only migration directories).
- **The refusal net is textual** (§ Salvaging an unfinished run), and a
  project setup step's `BASH_ENV` or `$GITHUB_PATH` is in force, unchecked,
  when the model step starts.
- **The epic grant writes no history but is not read-only, and lots share one
  tree** (§ Epic mode).
- **Which builder built an epic's lot is not recorded**: the orchestrator is
  told to spawn `lot-builder-opus` for a lot owing a RED run, and `report` says
  what the lot was briefed to (§ Which model runs where).
- **`agent-opencode` has no early write boundary**: its candidate is reviewed
  before `publish` refuses a path outside the allowlist (§ The write boundary,
  and why the patch is never applied to the worktree).
- **A delegated review's split figures are the downstream-project's**, and how long a
  delegated review takes end to end is unmeasured (§ The review grant).
- **`close-done-issues.yml` fails on a merged fork pull request, does not
  cascade to a nested epic, and never reaches an epic with no sub-issues**
  (§ After the merge).
