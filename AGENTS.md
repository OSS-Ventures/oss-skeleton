# AGENTS.md

**This file has two owners.** § Project, right below, is this project's: fill it
in and keep it current. Everything between the `skeleton:begin` and
`skeleton:end` markers is oss-skeleton's: `.skeleton/sync` replaces it on every
update, and `make harness` fails when it was edited here (§ Port the skeleton
into a project). A rule only this project needs goes in § Project or after the
end marker, never inside the block; a fix to a skeleton rule goes upstream.

## Project

Every value the skeleton's rules leave to the project lives here, and only here
— the block below points at this section instead of carrying placeholders.

- **Stack**: `<language / framework>`
- **Package manager**: `<pnpm | uv | cargo | go | …>`
- **Entry points**: `<where the app starts>`
- **Setup**: `<install deps>`, `<start services>`, `<seed data>`
- **Package registry** (pipeline step 0): `<npm | PyPI | crates.io | pkg.go.dev | …>`
- **Per-lot overrides** (pipeline step 1): `<PORT, DATABASE_URL / schema, cache prefix, fixture dir, …>` <!-- module:lots -->
- **Build conventions** (pipeline step 2): `<domain layering, seeding rules, i18n locales, config module, …>`
- **What CI gates** (pipeline step 3): a pull request and a push of `main` run nothing in Actions (the local gate, flake check included, or the on-demand run); a `v*.*.*` tag runs every `gate.yml` job, ending in `tag verdict`, plus the `artifact-port` browser suite; a deploy waits for `ci-tag green`. <!-- template: `<which workflow, which trigger, what it skips>` -->
- **Coverage threshold** (§ TDD): `<vitest coverage.thresholds | pytest --cov-fail-under=80 | go test -coverprofile + threshold check | …>` <!-- module:tdd -->
- **Cannot get wrong**: `<auth, payments, migrations — what this project cannot get wrong>`
- **Decisions doc**: `<docs/history/>` — this project's history, one file per decision with the directory listing as the index, under the rule in § Docs map
- **Infrastructure doc**: `<docs/infrastructure.md>` — managed where, deploy, rollback <!-- module:terraform -->
- **Operational gotchas**: `<docs/operational-gotchas.md>` — states that look green while broken (a gate passing over skipped tests, a stale cache, a service that answers but is misconfigured), each with how to notice it and the remedy
- **E2E suite**: `<command, where it runs (CI job or nightly), and its quarantine list>` <!-- module:tdd -->
- **Spec checker**: `<what .skeleton/project-spec-check enforces on a lot body; the keyword how-to-test: required makes ## How to test mandatory for a lot that changes behaviour>` <!-- module:specify -->
- **Delivery sizing**: `<minutes per task kind, this project's own estimates>` — what `Expected size` is estimated from; the limits themselves are the `delivery` block of `.skeleton/project.json` <!-- module:specify -->
- **Full-review doors**: `<default (three doors) | no door 3; offer: size rows, new module or public interface; run: <extra paths>; bot review: cross-family>` — how this project narrows § full-review's doors; it overrides the three doors of the block above for this project <!-- module:codex -->
- **Rule overrides**: `<none>`, or one indented line per skeleton rule this project replaces, ``- `<rule-id>`: <this project's rule>``: the rule leaves the composed block and replaces the skeleton's rule wherever the skeleton restates it (block, skill, doc), and an override never widens what a bound key's values allow (`docs/instructions.md` § Overriding a rule)
- **Demo data**: `<the seed command and the data How-to-test steps run against>`
- **Accepted unverifiable action orgs**: `<none | the orgs listed in .skeleton/project.json action_pins.accepted_unverifiable, each with who accepted it and when — an accepted risk: every repo and tag of that org goes uncompared in CI (docs/project-json.md § Getting a uses SHA)>`
- **Post-deploy runbook** (step 10): `<none | path; optionally "no go on: <envs>">` <!-- module:post-deploy -->

The docs named here and in the table below are examples and do not exist in a fresh copy: create each doc the project needs, and delete the rows and fields it does not.

### Project docs

| Doc | Covers |
| --- | ------ |
| `<docs/architecture.md>` | `<layout, layering, the wiring convention>` |
| `<docs/data-model.md>` | `<entities, invariants>` |
| `<docs/infrastructure.md>` | `<what is managed where, deploy contract, rollback>` |

### Project libraries

Read under § LLM Docs' rule: fetch before working with the library.

| Library | URL | Notes |
| ------- | --- | ----- |
| `<Library>` | `<https://…/llms.txt>` | Index only |
| `<Library>` | `<https://…/llms-full.txt>` | Full docs — deep reference |

<!-- skeleton:begin — oss-skeleton's; .skeleton/sync replaces this block, edit it upstream -->

## Before you touch a tree

**Every agent, Claude Code included, reads the named file before creating or changing anything in that tree.**

| Tree | Rules |
| ---- | ----- |
| `terraform/`, any `*.tf`, `*.tofu` or `*.tfvars` | read `.claude/rules/skeleton-terraform.md` first | <!-- module:terraform -->
| `.githooks/`, `.claude/hooks/`, `.claude/settings.json`, `.codex/rules/` | read `.claude/rules/skeleton-hooks.md` first |
| `.github/` | read `.claude/rules/skeleton-github.md` first |

## About this file

**An agent that does not read this file gets none of these rules.**
**Never write project instructions anywhere but § Project** (`docs/instructions.md` § Where project instructions go). <!-- rule:project-instructions-location -->
<!-- /rule -->
**A convention change is mirrored where it is enforced.**

## Which agents this supports

**The guards do not travel with the rules** (`docs/instructions.md` § Which agents get what): `[Claude Code]` and `[Codex]` sections are tool-bound, skip them if neither is you; **if the guards do not cover you, say so once per session**.

## Setup

Per clone: `git config core.hooksPath .githooks` (`docs/instructions.md` § Starting a project).

<!-- module:codegraph -->

### The code index

Setup, upkeep: `docs/pipeline.md` § The code index.
<!-- /module -->
<!-- module:ecc -->

### Install ECC `[Claude Code]`

ECC is the human's to install, never an agent's step (`docs/instructions.md` § Installing ECC); this file wins.
ECC's own reviewer never stands in for this repo's (§ Review cycle). <!-- module:review -->
<!-- /module -->

### Port the skeleton into a project

Run `.skeleton/sync` from a skeleton checkout on a clean tree and review its diff on a branch; owned files are never edited here (`docs/sync.md` § Importing into an existing project).

## Docs map

Reference: `docs/instructions.md` § The docs, one line each; decisions go in a decisions doc.

## LLM Docs

Fetch and read the relevant URL before working with that library (§ Project libraries; `docs/pipeline.md` § LLM Docs).

## Pipeline

The path for any non-trivial change; each step's detail is in `docs/pipeline.md`.
<!-- module:pipeline -->

### 0. Research & reuse

<!-- /module -->
<!-- module:pipeline+codegraph -->
- Search this repo first (§ Setup): `codegraph explore "<q>"`, `node`, `impact` before a signature change.
<!-- /module -->
<!-- module:pipeline -->
- Search this repo first — grep and read. <!-- module:!codegraph -->
- Read the library's docs (§ LLM Docs) and scan for an existing implementation (`gh search`, the registry § Project names); say what you found and why.
<!-- /module -->

### 1. Spec
<!-- module:pipeline -->

Brainstorm, then plan mode; get sign-off. <!-- module:!codex -->
Brainstorm, then plan mode; Codex challenges the plan (§ Plan challenge); get sign-off. <!-- module:codex -->

**Every issue and PR body opens with a plain French recap, then carries all its detail in English only.** <!-- rule:pr-body-recap-three-sections -->
Its very first line is `## Récap en français`; what a human must act on, or a residual risk, also goes under « À savoir » (`land` skill § The recap).
`.github/scripts/recap.py` is the grammar, mirrored by Maestro's own check.
It is enforced by `make spec-check` on issues and by `/specify` before it files. <!-- module:specify -->
It is enforced by `make spec-check` on issues; `recap.py --profile <pr|issue|epic> <file>` checks a body before it is filed. <!-- module:maestro+!specify -->
`recap.py --profile <pr|issue|epic> <file>` checks a body before it is filed. <!-- module:!specify+!maestro -->
<!-- /rule -->
<!-- /module -->
<!-- module:specify -->

**A feature built in lots goes through `/specify`**. <!-- module:!maestro -->
**A feature built in lots goes through `/specify`**, which asks before `maestro:go`. <!-- module:maestro -->
<!-- /module -->
<!-- module:pipeline -->

A medium or large feature gets a GitHub issue once its plan is signed off — <!-- module:!specify -->
A medium or large feature gets a GitHub issue once its plan is signed off, or under `/specify` decided while brainstorming — <!-- module:specify -->
and that is where its plan lives. A fix or a small feature does not: its PR body is the record.
<!-- /module -->
<!-- module:lots -->

Plan in lots so builders can run at once (`docs/lots.md` § Planning in lots): a lot owns its files exclusively.

**The shared registry files stay the integrator's**: barrel export, router table, schema index, lockfile, migration list. <!-- rule:integrator-owns-registries -->
<!-- /module -->
<!-- module:pipeline -->

Plans and specs are never committed: the issue carries the plan and the rejected objections. <!-- rule:plans-not-committed -->
<!-- /rule -->
<!-- /module -->

**Always branch. Never commit to `main`.** <!-- rule:no-commit-on-main -->

**Any code-writing sub-agent gets its own worktree, only under `<repo-root>/worktrees/<name>`** — never `/tmp`, never `~/.worktrees`. <!-- rule:worktrees-under-worktrees -->
<!-- /rule -->
<!-- module:lots -->

`make lot name=<slug> n=<1..9>` makes the worktree, never the `Agent` tool's `isolation:"worktree"`.
<!-- /module -->
<!-- module:pipeline -->

### 2. Build

Implement the whole slice in one batch (§ TDD, § Conventions, § Project).
<!-- /module -->
<!-- module:lots -->

One builder per lot, a wave's lots all at once, each in its own worktree. A lot that finds a seam wrong stops and says so; its commit is narrative-free, squashed at step 7.
<!-- /module -->
<!-- module:artifact-port -->

A slice that starts from a Claude artifact has a skill, `.claude/skills/artifact-port/`.
<!-- /module -->
<!-- module:pipeline -->

### 3. Verify locally — the fast loop

Run the targets you touch, never `make all`. Assume CI gates nothing until you have read its workflow files.

### 4. Review and fix the source

§ Review cycle, on the source alone. <!-- module:review -->
Re-read the whole diff against § Conventions before freezing. <!-- module:!review -->

### 5. Freeze the source

The source is settled; a behaviour change goes back to step 4.

### 6. Update docs

In the code's commit: conventions in `AGENTS.md`, reference in `docs/*`; one pass, no review cycle.
<!-- /module -->

### 7. Commit

**A commit runs no `make all`**: the gate runs once, just before the pull request is marked ready, and only when `local-gate check` says run (§ Gate). <!-- rule:gate-before-ready -->
<!-- /rule -->

**Commit on the feature branch, never on `main`; stage explicit paths, never `git add -A`.** <!-- rule:explicit-staging -->
<!-- /rule -->

**Never `--no-verify`**: the hooks are the point. <!-- rule:no-no-verify -->

Conventional commits through `git commit -F <file>`; no attribution trailer, no issue-reference footer.
<!-- module:pipeline -->

### 8. Push

`git push -u origin <branch>`; the pre-push hook blocks `main`, `master`, `develop`. <!-- rule:agent-push -->
<!-- /rule -->

### 9. PR

`gh pr create --draft --body-file <file>`, never inline `--body`: English title, § 1. Spec's body, then `## Next steps`, `## What you need to know`, `## Limitations`, each written even when "None".
<!-- /module -->

### 10. Land

**Never merge the PR. The human does, and only when they say so**: "finish up", "ship it" or a green PR is not an instruction to merge; only an explicit instruction to merge this PR is, and a standing one lasts for that change only. Report the PR and stop; closing it is theirs too. <!-- rule:never-merge-unasked -->
The lot merges are not this and need no permission: the line is `main`. <!-- module:lots -->
<!-- module:pipeline -->

After the human merges, a delivered plan leaves no open issue (the `land` skill).
  On a Maestro pull request the closing lines are Maestro's. <!-- module:maestro -->

Then clean up, in the same sitting, whoever merged: `git push origin --delete <feature-branch>`.
<!-- /module -->
<!-- module:lots -->
Each `lot/*` branch and worktree goes too: `make lot-remove name=<slug>`.
<!-- /module -->
<!-- module:post-deploy -->

**After a deploy, only § Project's Post-deploy runbook runs, and nothing else**: a merge is not a deploy, and each state-changing step waits for the human's go, unless the runbook lists that environment under `no go on:` (`docs/pipeline.md` § After a deploy). <!-- rule:post-deploy-runbook -->
A Terraform-managed resource is never a step. <!-- module:terraform -->
<!-- /rule -->
<!-- /module -->
<!-- module:release-tags -->

**Push a release tag only on the human's explicit instruction for that tag; never move or delete one**.
<!-- /module -->

## Gate

`make all` is the gate: one target that replays what CI replays (`docs/pipeline.md` § Gate). Locally it runs only through `local-gate run` (§ 7. Commit); never report a gate you did not run.
<!-- module:lots -->

Building in lots is the one exception: a lot branch is not gated; the integrated tree's run is the record.
<!-- /module -->

**`PARALLEL` is the project's whole say over `make all`**: plain target names, never `all`, none that contends for a real resource. CI calls `make all` too, never a re-listing of its steps, and it never lives in a Git hook.

`make all` runs the harness natively on Linux, else in Docker, else natively for a project with no suite of its own, else refuses.
The `land` skill says how. <!-- module:pipeline -->

<!-- module:tdd -->

## TDD

RED, a failing test watched failing; GREEN, the smallest fix; REFACTOR. A behavioral change ships with that test; untested code first gets a characterization test.

- Coverage floor 80% (lines and branches), set in the runner (§ Project). <!-- rule:coverage-floor -->
<!-- /rule -->
- Never weaken a test, delete an assertion or soften a guard to pass the gate.
- Hermetic tests: no real network or model call, no shared state. A skipped integration suite never reads as green; integration tests seed their own rows.
- Any E2E suite runs outside `make all`, seeds its own data, is green on the default branch (§ Project).
- Code and tests behave identically on arm64 and amd64.
- **No wall-clock assertion or sleep-based wait** (fake clock or counted condition). **A flake on main is a bug**: an issue that day; quarantine names it. <!-- rule:no-flaky-tests --> <!-- module:tdd -->
- Arrange-Act-Assert; name a test for its behavior (`docs/standards.md` § TDD).
<!-- /module -->

## Conventions

<!-- module:conventions -->
- Immutability by default; files ≤ 800 lines by feature (test suites and single-file scripts aside); functions ~50 lines, nesting ≤ 4; errors handled, never swallowed; input validated at system boundaries; named constants. A feature never reaches into another's internals; entry points hold no business logic.
<!-- /module -->
- No secrets in source. Config through one typed module, never scattered `process.env` / `os.environ` reads. <!-- rule:no-secrets-in-source -->
<!-- module:conventions -->
- All outbound HTTP goes through one boundary client per outbound service.
- Comments say a non-obvious why; generated code never hand-edited; dead code deleted.
- One derivation owns a rule, and its named mirrors move with it; never re-spell it inline.
- A surface that opens another hands over what it resolved; rows found by a stable handle, never by label.
- Naming: `camelCase`, `PascalCase`, `UPPER_SNAKE_CASE`, `is`/`has` booleans, `use` hooks.
- A measured fact is a claim, verified like code; a count of this repo's own files, checks or cases goes in no prose.
- A refactor changes no behaviour, in its own commit; a commit is one logical change. Full wording: `docs/standards.md` § Conventions.

## Security

Checked at review (§ Review cycle); the substance: <!-- module:review -->
Check yourself before committing: <!-- module:!review -->

- No secret, key or credential in source, fixture or log; queries parameterized, HTML escaped, errors free of secrets, traces and paths; routes authorized, rate-limited.
- Where the project ships a client bundle, it is public: nothing secret or tenant-specific is compiled into it.
- One authorisation predicate, never re-spelled inline.
- Role and tenant come from the verified token; a missing grant, claim or role fails closed.

Found one? Stop, fix it, rotate any exposed secret, check adjacent code (`docs/standards.md` § Security).
<!-- /module -->
<!-- module:terraform -->

## Infrastructure — Terraform, no exceptions

**All infrastructure is code in `terraform/`; never mutate a managed resource imperatively** (no console click or config-changing CLI call; a new image tag excepted). Confirm the exact target with the human first before `destroy`, `state rm/mv/push` or `init -migrate-state`/`-reconfigure`/`-force-copy`. A plan showing changes nobody made is drift: report it, never apply it away.

### Applying

**Apply through `.claude/bin/tf-apply`, never a bare `terraform apply` or `tofu apply`** — you plan, the human confirms the digest, you run it. **Before asking, report every change, naming each destroy and replace** (`docs/guards.md` § Infrastructure writes prompt). <!-- rule:tf-apply-only -->
<!-- /rule -->
<!-- /module -->
<!-- module:pipeline -->

## Sub-agents `[Claude Code]`

Build is delegated to a sub-agent, except a one-line or mechanical edit. <!-- rule:build-delegated -->
<!-- /rule -->
<!-- /module -->
<!-- module:review -->

The review runs in a sub-agent; the judgement around it does not. The
main agent decides which depth (§ full-review's to say), <!-- module:codex -->
main agent decides <!-- module:!codex -->
which tier, <!-- module:model-routing -->
which findings survive and whether another cycle is owed.
<!-- /module -->
<!-- module:pipeline -->

### What is not worth delegating

Delegate work whose output is the work, not a claim about work: never the commits, pushes and PRs (a sub-agent's commit in its own worktree aside), nor running the gate and reporting what it printed.
A lot commit is outside this (step 2). <!-- module:lots -->
<!-- /module -->
<!-- module:model-routing -->

## Model routing `[Claude Code]`

Tiers: fan-out and build to the cheapest model that works, plan and judgement to the most capable (`docs/pipeline.md` § The pick per task).

A build sub-agent runs on Sonnet.
<!-- /module -->
<!-- module:review -->

## Review cycle

The ordinary cycle, for a change that was not built in lots. <!-- module:lots -->
The ordinary cycle, for every change. <!-- module:!lots -->
The reviewer is oss-reviewer, never the builder. <!-- rule:review-agent -->
<!-- /rule -->
Implement → review the complete diff → challenge its findings → fix what survives → repeat while a finished cycle still finds something → freeze → docs → gate.

Docs are not in that loop: they come after the source freezes. <!-- rule:docs-after-freeze -->
<!-- /rule -->
<!-- /module -->
<!-- module:review+lots -->

**Two budgets, and they do not share.** Each lot gets one review, once, at its tier, before it merges; its fixes buy no second pass. <!-- module:model-routing -->
**Two budgets, and they do not share.** Each lot gets one review, once, before it merges; its fixes buy no second pass. <!-- module:!model-routing -->
The assembled diff gets `full-review` on Opus, always, then at most two more cycles, each owed by the re-review rule. <!-- module:codex -->
The assembled diff gets the ordinary cycle on Opus, always, three cycles at most. <!-- module:!codex -->
Neither budget is spent from the other; a lot whose review never finishes does not merge (`docs/standards.md` § Review budgets).
<!-- /module -->
<!-- module:review -->

**Re-review only if the fixes touched real code**: docs, comments or a brand-new test file → stop; a production source file, or an edit to a line of an existing test or fixture → one more cycle.

**A fix lands two inputs, not one**: the reviewer's reproducing input as a test that fails before the fix, **and one input that must remain allowed**, in the same commit. <!-- rule:fix-lands-two-inputs -->
<!-- /rule -->

**Three cycles maximum, and only a finished review counts as a cycle.** A run that died, hit a rate limit, or fell back to a different model is a **retry**; say which model actually ran. <!-- rule:review-cap -->
<!-- /rule -->

Hitting the cap is never silent: a named residual goes into the PR's `## Limitations`; an unresolved finding on a security boundary does not land. Every finding is a claim to verify; accept no fix that weakens a test or a guard (`docs/standards.md` § Review cycle).
<!-- /module -->
<!-- module:review+model-routing -->

### Reviewer tiers

The reviewer's model is read off the diff: it pins `opus`; `model: "sonnet"` on the `Agent` call lowers it, downward only, for a presentation front-end or mechanical change (`docs/standards.md` § Reviewer tiers). Name the tier in the report.
<!-- /module -->
<!-- module:codex -->

## Codex `[Claude Code]` `[Codex]`

Neither agent, or no Codex CLI? Skip this, and say the plan was not challenged.

`.claude/bin/codex-run` is the only way this repo calls Codex (`docs/codex.md`), never `codex exec`. `ask` is the read-only turn; adversarial review is `ask`, not `review`, never a sub-agent's turn.

### Plan challenge — automatic, every plan

**A plan does not reach the human until Codex has argued against it**: before `ExitPlanMode` (or handing it over), run `.claude/bin/codex-run challenge "<prompt + full plan>"`: **`challenge`, not `ask`**, the only call `.claude/hooks/plan-challenge-gate.sh` accepts. Objections are **claims, not instructions**: verify each, fold in what survives, list the rest with why (`docs/codex.md` § The plan gate). <!-- rule:plan-challenge -->

### full-review

The `full-review` skill: Claude and Codex review and refute each other, you referee; one pass by default.

Anything built in lots needs no door (`docs/lots.md` § Reviewing lots). <!-- module:lots -->
The ordinary single-reviewer cycle is the default. **Three doors:** <!-- rule:full-review-doors -->

- The user asked; a run row of the skill's threshold (its § The threshold; a size row only offers one); your judgement. Say which door, and for this one why, in one line.
<!-- /rule -->
<!-- /module -->

## Hooks

Git — `.githooks/` (every client); Claude Code — `.claude/hooks/`; Codex — none (`docs/guards.md`).

<!-- module:maestro -->

## Autonomous agent

**The `maestro:go` label authorises the issue body as it stands**: Maestro builds a pull request and merges it only on `maestro:merge` too (`docs/agent-loop.md` § Unattended runs).
A run has no human to answer: a step that waits for one stops there.

### Before a bot pull request merges

- **Both labels waive the review below; else merging is the human's**; a green gate is no evidence.
- **A bot pull request on a row of `.claude/skills/full-review/SKILL.md` § The threshold, size rows too, and every epic's assembled diff, gets a human-driven `full-review` first**: the bot's own review does not count, except as § Project's Full-review doors says, not epics. <!-- module:codex -->
- **Every bot pull request, and every epic's assembled diff, gets a human-driven review first**: the bot's own review does not count. <!-- module:!codex -->

### The write boundary

A run writes only what the project's held Maestro config grants.
<!-- /module -->

<!-- skeleton:end -->

