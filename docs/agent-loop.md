# The autonomous agent loop — operations

`AGENTS.md` § Autonomous agent is the contract. This is everything else: what a
clone needs before the loop runs, which job holds which credential, what each
job decides, and what is deliberately not guarded. The lane is ported from
`OSS-Ventures/downstream-project`'s, where it was first run; the places this repo's code
differs from that port are named where they matter.

## What ships, and what does not

Shipped, all under `.github/`:

- `workflows/agent-implement.yml` — one labelled issue, or one labelled epic,
  becomes one pull request with two automated reviews posted on it as comments;
- the scripts it calls, each with its own suite: `agent-select-runtime` (which
  implementer, § Choosing the implementer), `agent-plan-epic` (§ Epic mode),
  `agent-gate-ready` (readiness), `agent-pick-token` (§ Subscription token
  rotation), `agent-diagnose` (§ Diagnostics), `agent-openrouter-review`
  (§ The second review), `agent-neutralise` (§ Posted content) and
  `agent-write-boundary` (§ The write boundary, and why the patch is never
  applied to the worktree);
- the data files a project fills in: `agent-allowed-paths` and
  `agent-integrator-paths`, both shipped **empty**; `agent-denied-names`;
  `agent-openrouter-models`;
- `workflows/agent-warmup.yml`, which probes the token slots on a schedule.

`make harness` runs every suite: the structural checks in
`.github/workflows/agent-workflows.test.sh`, the mutation and handoff tests in
`.github/workflows/agent-regressions.test.py`, and each script's own
`.github/agent-*.test.sh`. The Makefile's `harness` recipe is the list.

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
   sub-agents, one per lot), then **`lots`** for an epic only.
3. **`review`** (Claude Code, `--restricted`) and **`openrouter-review`** (one
   request, no tools), side by side.
4. **`publish`**, the only job with a write token, then **`report`**.

Exactly one implementer runs: their `if:`s name different runtimes, and
`agent` and `agent-epic` split the Claude runtime on route's `epic` output.
`review` and `openrouter-review` run once whichever implementer succeeded;
`publish` runs whether or not they did.

**`route` decides everything before any spend.** It runs no model, no project
code and no install. Its steps, in order, each able to refuse:

1. **select** — the runtime and model labels (§ Choosing the implementer).
2. **configured** — which credentials are set. Neither the key nor any token
   slot, on the Claude runtime, is a fresh clone's default state: a line in the
   job summary and a quiet exit, no issue comment. Both the key and a slot is a
   refusal (§ Bootstrap, per repository). The openrouter runtime missing either
   of its two credentials is a refusal too, because a human chose it by label.
3. **plan** — the open-PR cap, for every issue, and for an epic the whole plan
   (§ Epic mode). An ordinary issue leaves with `epic=false`.
4. **contract** — for an issue that is not an epic, the issue contract
   (§ The issue contract).
5. **gate** — `.github/agent-gate-ready`, four refusals in order: `make -s
   gate-ready` fails; `.github/agent-allowed-paths` grants no path; the
   implementer this run would start has an `AGENT_TOOLCHAIN` other than
   `configured`; a RED run is owed and that implementer's `AGENT_CAN_RUN_TESTS`
   is not `true`.
6. **pick** — on the token path only, which slot serves the run
   (§ Subscription token rotation).

Every refusal writes a `problem` that `report` posts on the issue, saying no
model time was spent, and `report` removes `agent:go`. A pick refusal is worded
apart, since it did spend one single-token probe per slot. A refusal after the
model — in an implementer's Collect step, in `lots` or in `publish` — is worded
as "the run spent model time and nothing was published".

## Bootstrap, per repository

A GitHub template copies branches, directories and files. It does **not** copy
labels, secrets, variables, App installations, Actions policy or rulesets. A
fresh clone ships the workflow inert, on purpose, and needs:

1. **One Claude credential**, which every runtime needs — the `review` job is
   Claude Code whichever implementer ran. Either:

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
4. **Settings → Actions → "Allow GitHub Actions to create and approve pull
   requests".** Off by default on new personal-account repositories, and it
   can be locked at organization level. Without it `gh pr create` fails after
   the model has run and the branch has been pushed.
5. **The toolchain, per implementer you use.** Each implementer job carries a
   `<toolchain setup goes here …>` comment block: fill it in with the versions
   the project pins, then set that job's `AGENT_TOOLCHAIN` to `configured`
   **and** route's mirror of it (`AGENT_TOOLCHAIN_AGENT`, `_OPENCODE`,
   `_EPIC`). A job cannot read another job's env, so route refuses on the
   mirror; the structural suite fails when a mirror and its job disagree. In
   `agent-opencode` the toolchain goes **after** the OpenCode install step. In
   `agent-epic`, the worktrees step also has a slot for installing the
   project's dependencies into each lot's worktree.
6. **A test grant, for any issue with a `## Reproduction` section.** The model
   is granted no command by default (§ What the model may do), so it cannot
   produce the RED run such an issue owes. Add the project's test command:
   - for `agent`, a `Bash(<test cmd>:*)` entry in its `--allowedTools`, and the
     same entry in `agent-epic`'s, since the suite requires the two grants to
     agree;
   - for `agent-opencode`, a `"<test cmd>*": "allow"` entry in the policy's
     `bash` object, **after** its `"*": "deny"`;

   then set that job's `AGENT_CAN_RUN_TESTS` to `'true'` and route's mirror.
   The suite fails when a flag says `'true'` without the grant, or the reverse.
   Read § What the model may do for what a test grant costs before adding one.
7. **Optionally, for epics**, `.github/agent-integrator-paths`: the shared
   registry files — barrel export, router table, lockfile — that are always the
   integrator's (§ Epic mode). Every entry must be a path the allowlist grants
   and the deny core does not refuse; the planner's suite fails otherwise.

**Secrets and variables beyond the Claude credential**, all optional:

| Name | Kind | Used by | Unset means |
| ---- | ---- | ------- | ----------- |
| `OPENROUTER_API_KEY` | secret | `agent-opencode`, `openrouter-review` | no OpenCode runtime; no second review, and a comment saying none is configured |
| `OPENROUTER_DEV_MODEL` | variable | `agent-select-runtime` | the first entry of `.github/agent-openrouter-models` |
| `OPENROUTER_REVIEW_MODEL` | variable | `agent-openrouter-review` | the same first entry |
| `AGENT_MAX_LOTS` | variable | `agent-plan-epic` | `DEFAULT_MAX_LOTS` in that script |
| `AGENT_MAX_OPEN_PRS` | variable | `agent-plan-epic`, `publish` | 2 — `DEFAULT_MAX_OPEN_PRS`, and publish's own default |

A variable holding anything but a whole number above zero refuses the run
rather than lifting its cap. Both model variables must name an entry of the
allowlist file, or the run — or the review — is refused.

The Claude model is pinned as `AGENT_MODEL` on `route`, each Claude job and
`agent-warmup.yml`, and the structural suite checks every copy agrees.

The official Claude GitHub App is installed on a **selected list** of
repositories, so a project is opt-in. Passing an explicit `github_token` —
which every Claude step does, and which the harness asserts — substitutes for
the App's own token, so the App matters for Anthropic's other features rather
than for this lane. `make doctor` cannot see the App installation: those
endpoints need App-JWT auth and return 401 to a user token.

## Where each credential lives

**No job holds a write token, a model credential and project code at once.**
`gate.yml` declares `contents: read` because a filled project's Makefile runs
third-party install hooks; a job holding all three lets a compromised
`postinstall` read the model key and push with the write token. The
implementers do hold a model credential beside the project toolchain — a
residual named rather than solved: a compromised dependency's install script
has egress and could send that credential out.

| Job | Holds | Runs | Permissions |
| --- | ----- | ---- | ----------- |
| `route` | every model credential, referenced in its readiness step to test which are set; the four token slots in its pick step; its own read token for the plan | the selector, readiness, the epic planner, the contract, `agent-gate-ready`, the picker — no model, no project code, no install | `contents: read`, `issues: read`, `pull-requests: read` |
| `agent` | `ANTHROPIC_API_KEY` and the token slot `route` picked | Claude Code and the project toolchain | `contents: read`, `issues: read` |
| `agent-opencode` | `OPENROUTER_API_KEY`, and no Claude credential | OpenCode and the project toolchain | `contents: read` |
| `agent-epic` | as `agent` | Claude Code orchestrating one sub-agent per lot | `contents: read`, `issues: read` |
| `review` | as `agent`, the same slot | Claude Code `--restricted` over the patch as text; no project code | `contents: read` |
| `openrouter-review` | `OPENROUTER_API_KEY` | one `python3 -I` script, one request | `contents: read` |
| `lots` | nothing | one `python3 -I .github/agent-plan-epic lots`, and git on a throwaway index | `contents: read` |
| `publish` | the write token | the git subcommands `GIT_ALLOWED` names in the structural suite, the `gh` ones `GH_ALLOWED` names, and `agent-neutralise` | `contents: write`, `pull-requests: write` |
| `report` | nothing else | `gh issue comment` and `gh issue edit --remove-label`; `GH_REPO` because it has no checkout | `issues: write` |
| `agent-warmup.yml` | the four token slots | the picker in `--probe-only` | `contents: read` |
| `gate.yml` | nothing | the project's `make all` | `contents: read` |

The structural suite asserts each job's **whole** set of static secret
references, and allows exactly one dynamic lookup, the token slot, in the three
Claude jobs (§ Subscription token rotation).

`report` exists because none of the other jobs may hold `issues: write`, and a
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
  Reproduction`. Lines inside a ```` ``` ```` or `~~~` fence are skipped;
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
port measured ten permission denials and no `.agent/pr-body.md`. `agent`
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
- **`--max-turns 80`.** It was 40 until a downstream-project run finished its work in 43
  turns and the action failed it for exceeding the cap, throwing a complete
  patch away. The job's 30-minute timeout still bounds it.

**The checked-in `.claude/settings.json` loads in CI too** — the action's
setting sources are user, project and local — so its allowlist and its hooks
apply to `agent` and `agent-epic`. That is an accepted surface, decided by a
human rather than closed: `gh issue` is auto-approved, so the model can read an
issue body edited after the label landed (the prompt forbids it; nothing
prevents it); `git fetch`, `terraform init` and `.claude/bin/codex-run` are
auto-approved; the job has no egress restriction. **Whether a Bash subprocess
inherits the model credential has not been verified.** A project that widens
that allowlist widens these jobs with it.

**The subprocess scrub is pinned off.** `CLAUDE_CODE_SUBPROCESS_ENV_SCRUB`,
enabled, was observed forcing permission mode `default` in CLI 2.1.260 — read
from the binary by the downstream-project port, not from documentation, and not re-checked on
the 2.1.283 the pinned action now installs — which silently cancels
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
  the Claude runtime, whose model is pinned.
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
the first review is Claude Code either way; readiness refuses the runtime with a
problem on the issue unless both are set. Cost control belongs on the OpenRouter
key's own spend limit. `steps: 80` caps the build agent's model steps as
`--max-turns 80` does Claude's; neither bounds tokens.

**How it runs**, in `agent-opencode`:

1. The tree is refused if `opencode.json`, `opencode.jsonc` or anything named
   `.opencode` exists anywhere in the checkout: OpenCode merges those over the
   policy below and executes the plugins under `.opencode/plugins/` at startup.
   The write boundary refuses a patch adding one.
2. The platform package `opencode-linux-x64@1.18.33` is installed with
   `--ignore-scripts`, no secret in its environment, before any toolchain step:
   the `opencode-ai` wrapper's binary is a stub until its postinstall copies the
   real one in. The binary is checked against a sha256 pinned in the workflow,
   computed by the downstream-project port from that package, and checked again in the
   implement step, which runs it by path, not through `PATH`.
3. The implement step points OpenCode's config, data, cache and state
   directories at a fresh `mktemp -d` made after every toolchain hook, and
   refuses a `~/.opencode`, which cannot be moved: each is a file a hook could
   have planted under `~`.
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
   with the limit § The second review names.

Never `--auto`, `--yolo` or `--dangerously-skip-permissions`; the suite refuses
all three. **The pull request is opened as a draft**, and the issue comment
names the runtime and the model: nothing on this path has run live on this
repo, and the draft is the checkpoint until one has.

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
  as the second review; no key, no runtime, nothing sent.

## Diagnostics

The job log shows totals — a denial count, `is_error: true` — and none of the
text that says why. So every model job copies `.github/agent-diagnose` out of
the checkout **before the model runs**, since the model may edit the checkout,
and runs that copy after the model step, on success or failure alike. It writes
the job summary and an artefact kept 7 days: `agent-diagnostics` for the
implementers, `review-diagnostics` for `review`. The artefact upload is
`continue-on-error`, so a diagnostic cannot fail a paid-for run.

What it keeps, as a human accepted it:

- the model that ran, every model that served a request (a sub-agent's
  included), the result subtype, `is_error`, turns, cost, the API status;
- which token slot served the run, as its index, never the token;
- the run's own error text when it errored, clipped to 2000 characters;
- every permission denial, its input clipped to 300;
- the tool timeline — each call's name and its command, file path or pattern,
  clipped to 200, a sub-agent call with its type and any model it asked for, a
  call made inside a sub-agent marked `↳` — and the tool results that errored,
  clipped to 300.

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

## The first review

The `review` job reads the patch with a second Claude Code run and `publish`
posts what it wrote as a comment on the pull request. It is a job of its own on
a fresh runner, so nothing the implementer left on its runner — a gitignored
settings file, a planted `.mcp.json`, an edit under `~/.claude` — exists there.

- **It runs no project code and applies nothing.** It checks out the trusted
  default branch with `contents: read`, downloads the artefact outside the
  checkout, and copies only `agent.patch` in. The issue body is rebuilt from
  the event, never taken from the artefact; for an epic, the lot briefs come
  from route's `agent-epic` artefact, never from the implementer's upload, and
  the prompt asks for each lot against its brief as well as the whole against
  the epic.
- **The reviewer runs `--restricted --strict-mcp-config`**, `--max-turns 30`,
  with Read, Glob and Grep granted and Bash disallowed. `--restricted` removes
  the tools that run commands or code and loads no user or project settings, so
  the checked-in allowlist does not apply here, nor does the `settings` read
  fence, which lands in user settings; it is pinned identically only so the
  model steps cannot drift. `--strict-mcp-config` with no `--mcp-config` loads
  zero MCP servers.
- **It authenticates on the slot `route` picked**, or the key, on the same
  `AGENT_MODEL`, so a run that got a patch costs a second run on the same
  account (§ Caps).
- **It gates nothing.** `publish` posts `review.md`, neutralised, as one
  comment, or a fixed "No automated review ran" line when the review failed or
  was skipped.

## The second review

The `openrouter-review` job runs `.github/agent-openrouter-review`, stdlib
Python from the trusted default branch, which sends **one** chat-completions
request and writes the reply for `publish` to post as a second comment. No
model runs on the runner, and the remote model has no tools.

**What it sends is what that model can see, and nothing else** — an egress a
human accepted: the issue body rebuilt from the event, an epic's lot briefs
from route's artefact, the patch, `AGENTS.md`, and the current content on the
default branch of every file the patch touches that exists in the checkout.
The patch and those files leave for OpenRouter and the provider serving the
model.

- **The budget.** `AGENTS.md` is admitted first, up to `AGENTS_CAP`; then a
  reserve is set aside for the touched files — what they would take, up to
  `FILES_RESERVE`; the issue, the patch and the briefs take what is left, so an
  epic's briefs cannot spend what `AGENTS.md` and the files need; then the
  files get the reserve back. Each file is capped at `FILE_CAP`, the patch at
  `PATCH_CAP`, the whole at `CONTEXT_CAP`, and every cut or omission is listed
  in the request and in the comment.
- **The touched paths are git's**, from `git apply --numstat -z` run forwards
  and reversed, so a rename's pre-image and post-image are both read, and a
  hunk line shaped like a header pulls nothing in. A patch git rejects gets no
  file content at all, with a note saying so. Only when git is not on `PATH`
  does a `---`/`+++` header parser stand in, with a note saying git never
  checked those names.
- **A path is read only as a regular file inside the checkout.** `..`, an
  absolute path, any `.git` component in any case, anything resolving outside,
  and a symbolic link anywhere on the path are refused, noted, and never
  followed; a touched link is named with the path it holds, and nothing is
  read through it.
- **The model must be an entry of `.github/agent-openrouter-models`**, read
  from beside the script. `OPENROUTER_REVIEW_MODEL` unset means the first
  entry. The comment names the requested id, never the provider's `model`
  field.

**Where the content may be kept.** The request sets `"provider":
{"data_collection": "deny"}`, which excludes providers that may train on it.
It does **not** promise the prompt is not retained: that is `zdr: true`, which
is not set, and nobody has checked that the default model has a
zero-data-retention endpoint.

**Not configured is not a failure; misconfigured is.** With no
`OPENROUTER_API_KEY` the script writes nothing and exits 0, and `publish`
comments "none is configured". A model off the allowlist, a missing or
malformed allowlist, a key with whitespace in it, an HTTP error or a reply with
no usable content exits 1, with the reason redacted — the key itself, every
`sk-ant-`/`sk-or-` shape and any `Bearer` value — in the job summary, and
`publish` comments that the job "did not finish". **Neither review gates
`publish`**, and neither is an approval.

## Posted content

Every body the lane posts that a model wrote is rendered by GitHub, where an
image fetches a URL the model chose on view, raw HTML can hide the lane's own
text, and a mention pings. So `publish` never posts one from its artefact:
`.github/agent-neutralise`, from the clean checkout, writes each to a file
outside every artefact directory, and that file is posted. It covers the pull
request body on all three paths and both reviews; `agent-plan-epic` applies the
same rules to its job summaries and to its `problem` text, which can quote a
lot's body, and `agent-openrouter-review` applies them before it measures the
comment against GitHub's size limit. The rules:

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
and pushes the resulting object to a literal `agent/issue-<n>-<run>` ref. Two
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

`git apply --numstat` was the obvious way to list a patch's paths here and is
wrong twice: it rejects `--no-renames` outright, and without it a rename
reports only its destination — so `git mv .github/workflows/gate.yml
docs/old-gate.yml` reads as a new file in an allowed directory and deletes the
CI gate. `.github/agent-write-boundary.test.sh` runs that exact patch through
the exact enumeration above. (The second review reads paths with `--numstat`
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
| Root only | `Makefile`, `GNUmakefile`, `makefile` | the gate is the root one; a nested Makefile is an ordinary build file, and refusing it would refuse legitimate work |
| Every depth | `.gitattributes`, `AGENTS.md`, `AGENTS.override.md`, `CLAUDE.md`, `CLAUDE.local.md`, `.github/`, `.githooks/`, `.claude/`, `.codex/`, `.agents/`, `opencode.json`, `opencode.jsonc`, `.opencode/` | a nested copy **defeats** the root one rather than duplicating it, or a sibling **outranks** one already on the list — `AGENTS.override.md` and `CLAUDE.local.md` are read ahead of `AGENTS.md`/`CLAUDE.md`, `.agents/` is Codex's repo-scoped plugin marketplace path, and OpenCode reads the nearest config walking up to the git root, merging it over the policy this lane passes and running `.opencode/` plugins at startup |

The second tier is the one that cost something to learn. An exact-name deny core
protected only the root copy, and git reads the nearest `.gitattributes` for a
subtree: `* -diff` in `src/.gitattributes` renders every file under `src/` as
`Binary files differ` in the pull request — demonstrated — which hides the diff
this lane leaves half its contract to a human reading.

**`.github/agent-denied-names` is the project's own list** of names refused at
any depth, each with its reason in the file. It ships with the six
`eslint.config.*` spellings (a nested one with `rules: {}` disabled every lint
rule beneath it, measured on downstream-project), `go.mod` (`go test ./...` silently skipped
a nested module's directory, measured on downstream-project), `go.work` (the go command takes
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

## Epic mode

**One `agent:go` on an epic builds every lot that is ready, in one run, as one
pull request.** An epic is an issue carrying the plan and a `## Tasks`
checklist of `- [ ] #n …` lines; a lot is an issue carrying its brief — `###
Owns`, `### Blocked by`, `## Tests to land`, and a `## Reproduction` when a RED
run is owed. Parallelism is Claude Code sub-agents inside one run, one per lot
of a wave, spawned together — not a job matrix. It reuses the lane: what epic
mode adds is the plan step in `route`, the `agent-epic` implementer, and the
`lots` job between it and `publish`. `agent`'s grant, prompt and 30-minute
bound are unchanged, and the suite pins them apart from the epic's.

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
open-PR cap is already reached; and when no `agent:go` label event by a user is
found on it.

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
  without its `/`, nothing absolute, no `..`, no empty or `.` component, and not
  itself a path in `.github/agent-integrator-paths`;
- an agent pull request for it is already open;
- `.github/agent-write-boundary`, run over its declared paths, refuses one;
- it owns a path an earlier lot in checklist order also owns — compared folded
  (`docs/guards.md` § The fold), a directory by prefix, and a file and a
  directory at one path clash, since git holds one;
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
copy that `agent-epic`, both reviews and `lots` read. No issue title reaches the
model.

### The run

`agent-epic` holds what `agent` holds, `contents: read`, 120 minutes, on the
slot `route` picked. Before the model, a trusted step checks the checkout is
the event's commit, sets the bot's git identity, moves the checkout to a branch
`agent-epic`, and makes one worktree per lot **inside** the checkout —
`worktrees/lot-<n>` on branch `lot/<n>`, `worktrees/` being gitignored — so the
read fence still covers them and the model needs no grant to create one.

The orchestrator works wave by wave: brings each worktree of a later wave up to
date with `agent-epic`; spawns one `lot-builder` per lot in a single message;
has one read-only `lot-reviewer` review each lot's diff and fixes what survives
in that lot's worktree; merges the wave into `agent-epic` in issue order,
resolving a conflict only in an integrator path and aborting a lot whose
conflict is in a file a lot owns; and after the last wave runs the tests the
lane grants and writes the body and the commit type. What bounds it, each
pinned by the structural suite:

- **`--allowedTools` is `agent`'s grant plus** `Agent(lot-builder)`,
  `Agent(lot-reviewer)`, `Bash(cd worktrees/*)` and `Bash(git <sub> *)` for
  `add`, `commit`, `merge`, `status`, `diff` and `log`. No push, worktree,
  branch or install. An `Agent(<name>)` allow rule gates nothing — the Agent
  tool needs no permission.
- **`--agents`** defines the two sub-agents, each on the pinned model with its
  own `maxTurns`; the reviewer gets Read, Glob and Grep only.
- **`--disallowedTools`** refuses an Agent call setting a model, an isolation
  (a worktree branched from the default branch, outside the fence) or the
  background; every built-in type; and every project agent under
  `.claude/agents/` — the suite holds that list to the directory.
- **`settings`** is the read fence plus six variables: sub-agents in the
  foreground, no sub-agent spawning its own, every sub-agent forced onto the
  pinned model, no built-in agent type, and the orchestrator's shell returned
  to the checkout root after each command.
- **`--max-turns 150`** for the orchestrator; the 120 minutes bound everything.

**The git grant is code execution, with the model credential in the
environment, and a human accepted it as such.** `acceptEdits` lets the model
write any file under the checkout, `worktrees/` included, and every granted git
subcommand honours executable config from the repository it finds from its
working directory — `core.fsmonitor`, `core.editor`, `diff.external`, filter and
merge drivers. So a planted repository, or a rewritten
`worktrees/lot-<n>/.git` pointer, runs a command of the model's choosing
(reproduced on git 2.50.1). `git log` or `git diff --output=` writes any path,
and `git diff --no-index` reads outside the read fence. The scrub is off and
the runner has egress. What bounds it is what bounds a granted test command: no
write token in this job, and `publish`'s boundary over the patch.

**Collect** is `agent`'s, taken against the event's commit — the model
committed its merges — with `worktrees/` left out as well as `.agent/`. The RED
runs owed are route's `red_lots`, read off the briefs a human wrote, and each
must be a non-empty `.agent/red-run-<n>.txt`. Nothing on this runner says which
lot a path belongs to or whether a lot landed.

### After the run

**`lots`**, on a fresh runner from the default branch holding no secret, runs
`agent-plan-epic lots`. **Attribution is by declared ownership, never by
history** — the lot branches and merges are the model's to write. It applies
the assembled patch to a throwaway index on the base and lists its paths with
`--no-renames`, as `publish` does. A path in `.github/agent-integrator-paths` is
always the integrator's, even under a directory a lot owns. Every other path
goes to the one built lot whose `### Owns` covers it; a path two lots cover, or
one no built lot covers, refuses the publish with a fixed `problem` naming no
path — the paths go to the log.

**It never closes a lot.** Its input directory is built by a trusted step: the
patch and the body from the artefact, as data, and `lots.txt` from route's lot
list **alone**, every lot `unverified`, because nothing on that runner can tell
a complete lot from a partial one. A `lots.txt` in the artefact is never read.
The body it composes puts **the lane's block first** — a trailing unclosed
`<!--` or code fence in the model's text would otherwise swallow a block placed
after it: `Refs #n` for every built lot, saying a human closes it; `Refs #n`
with the reason for a lot whose paths the patch did not touch; `Refs #<epic>`;
and the lots not built, with their reasons. The model's body follows, with
GitHub's closing keywords — in any case, wrapped in emphasis or code markup,
before `#n`, `owner/repo#n` or an issue URL — rewritten to `refs`, neutralised
(§ Posted content), and cut to `MAX_PR_BODY` measured after neutralising; the
lane's block is never cut. **A human closes each lot issue after reading what
landed** (`AGENTS.md` § Land).

`publish` runs only once `lots` succeeded, checks the assembled patch exactly as
for one issue, lists each built lot's brief SHA-256 from route's output in the
commit message, and opens the pull request — titled after the epic, not a draft
— with the body `lots` composed. `report` comments on the epic.

**Weaker than one issue, stated rather than implied equal**: every lot shares
one runner, one model credential and one 120-minute budget; ownership says
whose a path is, not which builder wrote it — a `lot-builder` can commit onto
`agent-epic` directly, and a change inside another lot's paths reads as that
lot's; and the review keeps its 30 turns, so a large epic can exhaust it.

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
the diff adds.

A pull request opened with `GITHUB_TOKEN` creates `gate.yml`'s runs in an
**approval-required** state: they exist but do not start until someone with
write access selects "Approve workflows to run". GitHub, [Trigger a
workflow](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow):
"the resulting `pull_request` event creates workflow runs in an
**approval-required** state", contrasted in the same page with a `push`, where
"a new workflow will not run". Deliberate, and the success comment on the issue
says so, because it is not guessable.

## Branch protection

Required, and it must be configured rather than merely switched on:

- require a pull request before merging, **at least one approval**;
- **dismiss stale approvals** when new commits are pushed, and require approval
  of the most recent push;
- require the `make harness` and `make all` checks;
- **no bypass for apps or administrators** — the box most often left ticked;
- block force pushes.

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

**The cap can be exceeded, and is a budget rather than a lock.** Neither count
is atomic with the push, and `concurrency` is keyed on the issue, so two
*different* issues labelled at the same moment can both observe one open pull
request and both proceed.

**Turns and time**: `agent` 80 turns and 30 minutes, OpenCode 80 steps and 30
minutes, `agent-epic`'s orchestrator 150 turns and 120 minutes, `review` 30
turns and 20 minutes. `--max-turns` bounds turns, not tokens or spend, and
whether it counts a sub-agent's turns is not stated by the docs.

**A run that gets a patch costs two reviews**: a second Claude run on the same
account, and, when `OPENROUTER_API_KEY` is set, one OpenRouter request. A
refusal before the model costs neither.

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
the implementer and its review bill one account; `agent-diagnose` records
`slot_index`. On the API-key path both are empty and the expression names slot
1, which readiness guarantees is unset.

**One dynamic lookup, not downstream-project's static chain.** The downstream-project port maps its index
back through four static references, `(slot == '1' && secrets.…) || …`, so
every Claude runner references — and is sent — all four tokens, and the model's
code can read every account's. Here the one lookup is meant to hand each
runner only the token it runs on. The price is that a dynamic lookup names no
secret and could resolve any secret the repository holds, so the structural
suite pins its exact text, allows it only as the `claude_code_oauth_token`
input of the three Claude jobs, and refuses every other dynamic form —
`secrets[…]`, `toJSON(secrets)` — anywhere. That GitHub delivers only the
resolved secret to the runner is the design's premise; no live run here has
observed it.

**The probe** is one `max_tokens: 1` request per configured slot, on
`AGENT_MODEL`, because a plan can cap one model while another still has room.
The token reaches `curl` only through its stdin config, never argv; logs and the
job summary name slots, never values. A token outside the setup-token
character set is not sent at all and reads `malformed (not sent)`.

**The probe is shaped like Claude Code's own requests**, because the downstream-project port
saw a bare request answered 429 on three fresh tokens within a second, and the
working hypothesis is that the API serves a subscription token only to a request
that looks like Claude Code's. Read out of the Claude Code 2.1.283 binary by
that port, it sends: `anthropic-version`; `anthropic-beta:
claude-code-20250219,oauth-2025-04-20`; `x-app: cli`; `User-Agent:
claude-cli/<version> (external, cli)`; and Claude Code's identity sentence as
the first system block. Claude Code's optional attribution block and session
ids are not copied. **The version is the CLI the pinned `claude-code-action`
installs**, stated on each pin's comment as `(installs Claude Code <version>)`,
and the structural suite fails unless the picker's `PROBE_CLAUDE_CODE_VERSION`
equals it: the API gates a model on the CLI version. The response carries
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

**The choice.** The score is the larger of the two windows, so an account near
its weekly cap rests even when its 5-hour window is fresh. The lowest score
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
unreachable, probe rejected — first; a 401/403, the one answer about the token
itself, only when nothing else is left, and the warning says so; an exhausted
or malformed slot never. **The lane refuses only when every configured slot is
exhausted or malformed**, before any model, and `report` names the reason.

**No mid-run failover.** A slot that runs out during a run fails that run;
re-applying `agent:go` picks again. An epic is the likeliest to meet this: it
holds one slot for up to its 120 minutes, the orchestrator and every sub-agent
billing that one account.

**The warm-up.** A 5-hour window opens on the first request after the previous
one closed. `agent-warmup.yml` probes every slot at 07:07, 12:07 and 17:07 Paris
time on weekdays, so windows are already running — and reset sooner — when a
label lands. Each run spends one single-token call per slot on the pinned model.
GitHub gives a schedule no start-time guarantee: runs can be late or dropped.
`workflow_dispatch` runs it by hand, and its job summary is the quickest way to
see every slot's utilisation.

## Providers

Claude Code runs on Anthropic's own API, authenticated with a Console key or a
subscription token (§ Bootstrap, per repository). OpenRouter is reached twice,
neither time as Claude Code: the second review, as one request from a script
(§ The second review), and the OpenCode implementer an issue may choose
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

## Limitations

- **Nothing added by the downstream-project port has run live, on downstream-project or here** — epic mode,
  the OpenCode runtime, the second review, the neutraliser, the diagnostics'
  new fields, the dynamic token lookup. Each claim about them is read from the
  code, the pinned tools' source or their docs.
- **Not stated by the docs, and unobserved**: whether `--max-turns` counts a
  sub-agent's turns; whether several foreground Agent calls in one message run
  at once; whether a sub-agent inherits `--allowedTools` and the deny rules;
  whether the six settings variables take effect in CLI 2.1.283; whether a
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
