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
- **What CI gates** (pipeline step 3): a pull request and a push of `main` run nothing in Actions (the local gate, flake check included, or the on-demand run); a `v*.*.*` tag runs every `gate.yml` job, ending in `tag verdict`, plus the `artifact-port` browser suite; a deploy waits for `ci-tag green`.
- **Coverage threshold** (§ TDD): `<vitest coverage.thresholds | pytest --cov-fail-under=80 | go test -coverprofile + threshold check | …>` <!-- module:tdd -->
- **Cannot get wrong**: `<auth, payments, migrations — what this project cannot get wrong>`
- **Decisions doc**: `<docs/history/>` — this project's history, one file per decision with the directory listing as the index, under the rule in § Docs map
- **Infrastructure doc**: `<docs/infrastructure.md>` — managed where, deploy, rollback <!-- module:terraform -->
- **Operational gotchas**: `<docs/operational-gotchas.md>` — states that look green while broken (a gate passing over skipped tests, a stale cache, a service that answers but is misconfigured), each with how to notice it and the remedy
- **E2E suite**: `<command, where it runs (CI job or nightly), and its quarantine list>` <!-- module:tdd -->
- **Spec checker**: `<what .skeleton/project-spec-check enforces on a lot body; the keyword how-to-test: required makes ## How to test mandatory for a lot that changes behaviour>` <!-- module:specify -->
- **Delivery sizing**: `<minutes per task kind, this project's own estimates>` — what `Expected size` is estimated from; the limits themselves are the `delivery` block of `.skeleton/project.json` <!-- module:specify -->
- **Full-review doors**: `<default (three doors) | no door 3; offer: size rows, new module or public interface; run: <extra paths>; bot review: cross-family>` — how this project narrows § full-review's doors; it overrides the three doors of the block above for this project <!-- module:codex -->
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

**Every agent, Claude Code included, reads the named file before creating or
changing anything in that tree.**

| Tree | Rules |
| ---- | ----- |
| `terraform/`, any `*.tf` or `*.tfvars` | read `.claude/rules/skeleton-terraform.md` first | <!-- module:terraform -->
| `.githooks/`, `.claude/hooks/`, `.claude/settings.json`, `.codex/rules/` | read `.claude/rules/skeleton-hooks.md` first |
| `.github/` | read `.claude/rules/skeleton-github.md` first |

## About this file

**An agent that does not read this file gets none of these rules.** **Never write project instructions anywhere but § Project**, not in `CLAUDE.md`, `.codex/AGENTS.md` or `GEMINI.md` (`docs/instructions.md` § Where project instructions go).

## Which agents this supports

The rules travel everywhere; **the guards do not** (`docs/instructions.md` § Which agents get what). **Sections marked `[Claude Code]` or `[Codex]` are tool-bound: skip them if you are neither.** Keep the one-line `CLAUDE.md`.

**If the guards do not cover you, say so once at the start of a session**: only `.githooks/` still stops a commit or push to `main`.

## Setup

Start a project with a template copy, not a clone; an existing project, or one updating: § Port the skeleton into a project.

```bash
gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton --private --clone
cd <name>
git config core.hooksPath .githooks   # once per clone, first
```

Then `/skeleton-sync`, merged, then `make doctor` (`docs/sync.md`).

<!-- module:codegraph -->

### The code index

`codegraph install` per machine; `init` each clone or worktree queried, `sync` after edits; else `-p <path>` or grep.
<!-- /module -->
<!-- module:ecc -->

### Install ECC `[Claude Code]`

[ECC](https://github.com/affaan-m/ECC) is the human's to install, per machine, never an agent's step: `npx ecc-universal setup`, from the official repository or npm package only, one method. Keep one rules directory; this file wins. A clone's first agent file needs `/reload-skills` or a new session.
This repo's reviewer is **`oss-reviewer`** — never ECC's `code-reviewer` in its place. <!-- module:review -->
<!-- /module -->

### Port the skeleton into a project

Run `.skeleton/sync` **from a skeleton checkout**, or `make skeleton-update REF=<sha>`, on a clean tree, and review its diff on a branch. **Owned** files are never edited here, a fix goes upstream; **read what a sync prints**. Commands, owners, refusals: `docs/sync.md` § Importing into an existing project.

## Docs map

Reference detail lives in `docs/`, indexed in `docs/instructions.md` § The docs, one line each. Reference grows there, decisions go in a decisions doc, and a log every pull request appends to is one file per entry (same section).

## LLM Docs

**Fetch and read the relevant URL before working with that library** — § Project libraries.

| Library | URL | Notes |
| ------- | --- | ----- |
| Claude Code | https://code.claude.com/docs/llms.txt | CLI, agents, hooks, MCP |

## Pipeline

The path for any non-trivial change; each step's detail is below.
<!-- module:pipeline -->

### 0. Research & reuse

Before writing anything new:

<!-- /module -->
<!-- module:pipeline+codegraph -->
- **Search this repo first** (§ Setup): `codegraph explore "<q>"`, `codegraph node <symbol>`, `codegraph impact <symbol>` before a signature change.
<!-- /module -->
<!-- module:pipeline -->
- **Search this repo first** — grep and read. <!-- module:!codegraph -->
- **Read the library's docs** (§ LLM Docs) and **scan for an existing implementation** (`gh search`,
  the registry § Project names); say what you found and why you did or did not use it.
<!-- /module -->

### 1. Spec
<!-- module:pipeline -->

Brainstorm, then plan mode. Get sign-off before writing non-trivial code.
Codex challenges the plan first (§ Plan challenge). <!-- module:codex -->

**Every issue and PR body opens with a plain French recap, then carries all its detail in English only.** <!-- rule:pr-body-recap-three-sections -->
Its very first line is `## Récap en français`; anything a human must act on, or a residual risk that matters, also goes under « À savoir ». The labels and the grammar: `.claude/skills/land/SKILL.md` § The recap.
<!-- /module -->
<!-- module:specify -->

**A feature built in lots goes through `/specify`**. <!-- module:!maestro -->
**A feature built in lots goes through `/specify`**, which asks before `maestro:go`. <!-- module:maestro -->
<!-- /module -->
<!-- module:pipeline -->

**A medium or large feature gets a GitHub issue once its plan is settled —
signed off — <!-- module:!specify -->
signed off, or under `/specify` decided while brainstorming — <!-- module:specify -->
and that is where its plan lives.** A fix or a small feature does not: its PR body is the whole record. When to open one, and its `## Tasks` checklist: `docs/pipeline.md` § 1. Spec.
<!-- /module -->
<!-- module:lots -->

**Plan in lots so builders can run at once** (`docs/lots.md` § Planning in lots): a lot owns its files exclusively. **The shared registry files stay the integrator's** — the barrel <!-- rule:integrator-owns-registries -->
export, the router table, the schema index, the lockfile, the migration list.
<!-- /module -->
<!-- module:pipeline -->

**Neither plans nor specs are ever committed to this repo**: the plan is scratch, outside the tree; the issue carries it and the objections you rejected, with why.
<!-- /module -->

**Always branch. Never commit to `main`.** Any code-writing sub-agent gets its <!-- rule:no-commit-on-main -->
own worktree, only under `<repo-root>/worktrees/<name>` — never `/tmp`, never <!-- rule:worktrees-under-worktrees -->
`~/.worktrees`.
<!-- module:lots -->

**`make lot name=<slug> n=<1..9>` makes the worktree** (`docs/lots.md` § Worktrees and isolation); the `Agent` tool's `isolation:"worktree"` is no substitute.
<!-- /module -->
<!-- module:pipeline -->

### 2. Build

Implement the whole slice in one batch (§ TDD, § Conventions, § Project); an old plan is re-fetched and diffed first (`docs/pipeline.md` § 2. Build).
<!-- /module -->
<!-- module:lots -->

**One builder per lot, a wave's lots all at once, each in its own worktree.** A lot that finds a seam wrong stops and says so (`docs/lots.md` § The lot brief). Its commit is narrative-free and squashed into the hand-written one at step 7.
<!-- /module -->
<!-- module:artifact-port -->

**A slice that starts from a Claude artifact has a skill**: `.claude/skills/artifact-port/`, which stops for the human's sign-off before any component is written.
<!-- /module -->
<!-- module:pipeline -->

### 3. Verify locally — the fast loop

Run the targets you touch, never `make all` (§ Gate). **Assume CI gates nothing until you have read its workflow files** (`docs/pipeline.md` § 3. Verify locally).

### 4. Review and fix the source

§ Review cycle, on the source alone; **docs come after, at step 6**. <!-- module:review -->
Re-read the whole diff against § Conventions before freezing. <!-- module:!review -->

### 5. Freeze the source

The source is settled; if anything changes behaviour, go back to step 4.

### 6. Update docs

In the same commit as the code: conventions in `AGENTS.md`, reference in `docs/*`; one pass, no review cycle (`docs/pipeline.md` § 6. Update docs).
<!-- /module -->

### 7. Commit

**A commit runs no `make all`**: the gate runs once, just before the pull <!-- rule:gate-before-ready -->
request is marked ready, and only when `local-gate check` says run (§ Gate).

Commit on the feature branch — **never on `main`**. Stage explicit paths, never <!-- rule:explicit-staging -->
`git add -A`. Never `--no-verify`: the hooks are the point. Conventional-commit <!-- rule:no-no-verify -->
format, a multi-line message through `git commit -F <file>`. No attribution trailer,
no issue-reference footer.
<!-- module:pipeline -->

### 8. Push

`git push -u origin <branch>`; `.githooks/pre-push` blocks `main`, `master` and `develop`.

### 9. PR

`gh pr create --draft --body-file <file>`, never inline `--body`: English title, French recap, then the English detail with `## Next steps`, `## What you need to know` and `## Limitations`, each written out even when "None". Marked ready once (`land`): `.claude/skills/land/SKILL.md` § 9. The PR.

`.github/scripts/recap.py` is the grammar, mirrored by Maestro's own check.
It is enforced by `make spec-check` on issues and by `/specify` before it files. <!-- module:specify -->
It is enforced by `make spec-check` on issues; `recap.py --profile <pr|issue|epic> <file>` checks a body before it is filed. <!-- module:maestro+!specify -->
`recap.py --profile <pr|issue|epic> <file>` checks a body before it is filed. <!-- module:!specify+!maestro -->
<!-- /module -->

### 10. Land

**Never merge the PR. The human does, and only when they say so.** "Finish up", <!-- rule:never-merge-unasked -->
"wrap up", "land it", "ship it" or a green PR is **not** an instruction to merge:
only an explicit instruction to merge this PR is. When the work is done, report
the PR and stop. A standing "merge it
when it's green" from the human is the only standing instruction that counts, and it
lasts for the change it was given for, not the next one. Closing a PR is theirs
too.
The lot merges are **not** this and need no permission: the line is `main`. <!-- module:lots -->
<!-- module:pipeline -->

**After the human merges, a delivered plan leaves no open issue** — the `land` skill (`.claude/skills/land/`, Codex `.agents/skills/land/`).
  On a Maestro pull request the closing lines are Maestro's (`docs/agent-loop.md` § Closing the issue); reopening one it got wrong is still yours. <!-- module:maestro -->

**Then clean up, in the same sitting, whoever merged**: `git push origin --delete <feature-branch>`.
<!-- /module -->
<!-- module:lots -->

A merge also leaves every `lot/*` branch and worktree: `make lot-remove name=<slug>` each (`docs/lots.md` § After the merge).
<!-- /module -->
<!-- module:post-deploy -->

**After a deploy, only § Project's Post-deploy runbook runs, and nothing else.** <!-- rule:post-deploy-runbook -->
A merge, a green PR or a built image is not a deploy: wait for that deploy's own
success status on the environment the runbook names, and show it with the first
request. Each state-changing step (a migration, a reseed, a cache purge, a
rollback) runs only on the human's go for that step, unless the field lists that
environment under `no go on:`. A step that does not say how to verify it, why
running it twice is safe and how to roll it back does not run; a failed check
stops the run and is reported. A step is a data operation against the deployed
app. `none`, a missing field or a placeholder means nothing runs.
A Terraform-managed resource is never a step (§ Infrastructure). <!-- module:terraform -->
The cleanup above does not wait for a deploy (`.claude/skills/land/SKILL.md` § After a deploy). <!-- module:pipeline -->
<!-- /module -->
<!-- module:release-tags -->

**Push a release tag only on the human's explicit instruction for that tag; never move or delete one.** A red tag is fixed forward on `main` with a new tag (`docs/release-tags.md`). With `release_tags.skip_pull_requests`, `gate.yml` runs on tags alone; a merge needs the `skeleton/local-gate` status.
<!-- /module -->

## Gate

**`make all` is the gate**: one target that replays what CI replays. Fill it in
first.
Every target and owner: `docs/pipeline.md` § Gate.

**Locally, `make all` runs only through `local-gate run`, just before ready**
(§ 7. Commit): never again on a tree it already recorded, up to three per clone by default, one per worktree
(`docs/project-json.md` § Running the gate locally before ready). Report what
it printed, coverage included; never report a gate you did not run.
<!-- module:lots -->

**Building in lots is the one exception**: nothing on a lot branch is gated; the run of record is on the integrated tree, before ready.
<!-- /module -->

**`PARALLEL` is the project's whole say over `make all`**: plain target names, at least one, never `all`, none that contends for a real resource; what the gate needs goes in `PARALLEL`, never in an extension of `all`.

**`make all` runs the harness natively on Linux, else in Docker, else natively for a project with no suite of its own, else refuses.** Native `make harness` is a diagnostic, never the gate; where it cannot run, CI is, at ready.
The `land` skill says how. <!-- module:pipeline -->

**CI calls `make all` too**, never a re-listing of its steps, and leaves harness checks to its `make harness` job; shards partition `PARALLEL` exactly (`docs/project-json.md` § Runners and shards). It does not live in a Git hook: if discipline fails, the fix is a CI job that blocks the merge.

<!-- module:tdd -->

## TDD — 80% coverage, enforced

**RED**, a failing test watched failing; **GREEN**, the smallest fix; **REFACTOR**. A behavioral
change ships with that test; untested code first gets a characterization test.

- Coverage floor **80%** (lines and branches), set in the runner (§ Project);
  never weaken a test, delete an assertion or soften a guard to pass the gate.
- Hermetic tests: no real network or model call, no shared state. **A skipped
  integration suite never reads as green**; **integration tests seed their own rows**.
- **Any E2E suite runs outside `make all`, seeds its own data, is green on the default branch** (§ Project's E2E suite).
- **Code and tests behave identically on arm64 and amd64**: run a test that pins numbers on both.
- **No wall-clock assertion or sleep-based wait** (fake clock or counted <!-- rule:no-flaky-tests --> <!-- module:tdd -->
  condition); benchmarks run only when asked. **A flake on main is a bug**: an
  issue that day; quarantine is temporary and names its issue.
- Arrange-Act-Assert; name a test for the behavior it pins (`docs/standards.md` § TDD).
<!-- /module -->

## Conventions

<!-- module:conventions -->
- Immutability by default: return new values, do not mutate inputs.
- Files ~400 lines, 800 max, by feature. **A feature never reaches into
  another's internals**; **an entry point holds no business logic**.
- Functions ~50 lines, nesting past four levels restructured (early returns); a repeated or
  non-obvious literal gets a named constant.
- Errors handled explicitly, never swallowed; validate at system boundaries.
<!-- /module -->
- No secrets in source. Config through one typed module, never scattered <!-- rule:no-secrets-in-source -->
  `process.env` / `os.environ` reads.
<!-- module:conventions -->
- **All outbound HTTP goes through one boundary client per outbound service.**
- **A comment says a non-obvious why, or points to the rule's owner.**
- **Generated code is never hand-edited**; **dead code is deleted**.
- **One derivation owns a rule, and its named mirrors move with it**; never re-spell it inline.
- **A surface that opens another hands over what it resolved.** **Rows are found
  by a stable handle, never by the label shown to a user**; two matches refuse.
- Naming: `camelCase` values, `PascalCase` types, `UPPER_SNAKE_CASE` constants,
  booleans `is`/`has`/`should`/`can`, hooks `use`.
- **A measured fact is a claim, verified like code**; a figure quoted here
  carries its command. **A count of this repo's own files, checks or cases goes
  in no prose**: name the command.
- **A refactor changes no behaviour and lands in its own commit; a commit is one
  logical change.** Detail: `docs/standards.md` § Conventions.

## Security

Checked at review time by `oss-reviewer`; the substance: <!-- module:review -->
Check these yourself before committing: <!-- module:!review -->

- No secret, key or credential in source, a fixture or a log line.
- Queries parameterized, HTML escaped, errors free of secrets, traces and paths.
- An HTTP route carries the authorization and rate limiting it needs.
- **Where the project ships a client bundle, it is public**: nothing secret or
  tenant-specific is compiled into it.
- **One authorisation predicate, never re-spelled inline.**
- **Role comes from the verified token**, never a request parameter (the tenant
  too); a missing grant, claim or role fails closed.

**Found one?** Stop, fix it, rotate any exposed secret, check adjacent code
(`docs/standards.md` § Security).
<!-- /module -->
<!-- module:terraform -->

## Infrastructure — Terraform, no exceptions

**All infrastructure is code in `terraform/`.** **Never mutate a managed
resource imperatively** (no console click or config-changing CLI call; a new
image tag is the exception). **Confirm the exact target with the human
first** before `destroy`, `state rm/mv/push`, or `init -migrate-state`/
`-reconfigure`/`-force-copy`. A plan showing changes nobody made is **drift**:
report it, never apply it away.

### Applying

**Apply through `.claude/bin/tf-apply`, never `terraform apply` directly** — <!-- rule:tf-apply-only -->
you plan, the human confirms the digest, you run it. **Before asking, report
every change, naming each destroy and replace** (`docs/guards.md` § Infrastructure writes prompt).
<!-- /module -->
<!-- module:pipeline -->

## Sub-agents `[Claude Code]`

- Review (step 4): **never the agent that built it**; `oss-reviewer`, with Codex under `full-review`. <!-- module:codex -->
- Review (step 4): **never the agent that built it**; `oss-reviewer` on every diff. <!-- module:review+!codex -->

**Build is delegated** to a sub-agent, except a one-line or mechanical edit; the main agent holds the plan, the seams, the diff and the decisions.
One sub-agent **per lot**, **a wave spawned in a single message**. <!-- module:lots -->

<!-- /module -->
<!-- module:review -->

**The review runs in a sub-agent; the judgement around it does not.** The
main agent decides **which depth** (§ full-review's to say), <!-- module:codex -->
main agent decides <!-- module:!codex -->
**which tier**, <!-- module:model-routing -->
**which findings survive** and **whether another cycle is owed**; the builder never reviews its own slice (`docs/standards.md` § The review runs in a sub-agent).
<!-- /module -->
<!-- module:pipeline -->

### What is not worth delegating

**Delegate work whose output is the work, not a claim about work**: never the commits, pushes and PRs (a code-writing sub-agent's own narrative-free commit, in its own worktree, aside), nor running the gate and reporting what it printed (`docs/pipeline.md` § What is not worth delegating).
  **A lot commit is outside this** (step 2). <!-- module:lots -->
<!-- /module -->
<!-- module:model-routing -->

## Model routing `[Claude Code]`

Capability tiers, not model names: fan-out and build to the cheapest model that works, plan and judgement to the most capable; the pick per task: `docs/pipeline.md` § The pick per task.

**Build runs on a Sonnet sub-agent**, except a one-line or mechanical edit.
<!-- /module -->
<!-- module:review -->

## Review cycle

The ordinary cycle, for a change that was not built in lots. <!-- module:lots -->
The ordinary cycle, for every change. <!-- module:!lots -->
Implement → spawn **oss-reviewer** on the complete diff → challenge its findings
against the real code → fix what survives → repeat while a finished cycle still
finds something → freeze → docs → gate (§ Gate).

**Docs are not in that loop.** They come after the source freezes. <!-- rule:docs-after-freeze -->
<!-- /module -->
<!-- module:review+lots -->

**Two budgets, and they do not share.** Each lot gets **one review, once**, before it merges, at its tier; its fixes buy no second pass. <!-- module:model-routing -->
**Two budgets, and they do not share.** Each lot gets **one review, once**, before it merges; its fixes buy no second pass. <!-- module:!model-routing -->
The assembled diff gets **`full-review` on Opus, always**, then at most two more cycles, each owed by the re-review rule. <!-- module:codex -->
The assembled diff gets **the ordinary cycle on Opus, always**, three cycles at most. <!-- module:!codex -->
**Neither budget is spent from the other**; the integrator, not the builder, fixes what a review finds. **A lot's review is given the worktree's absolute path and the lot's base commit, and a lot whose review never finishes does not merge.** Procedure: `docs/standards.md` § Review budgets.
<!-- /module -->
<!-- module:review -->

**Re-review only if the fixes touched real code**: docs, comments or a brand-new test file → **stop**; any production source file, **or any edit to a line of an existing test or fixture** → **one more cycle**.

**A fix lands two inputs, not one**: the reviewer's reproducing input as a <!-- rule:fix-lands-two-inputs -->
test that fails before the fix, **and one input that must remain allowed**, in the same commit.

**Three cycles maximum, and only a finished review counts as a cycle.** A run <!-- rule:review-cap -->
that died, hit a rate limit, or fell back to a different model is a **retry**,
not a cycle. Say which model actually ran.

**Hitting the cap is never silent**: it writes a named residual into the PR's `## Limitations`; an unresolved finding on a security boundary does not land.

Every finding is a claim to verify; accept no fix that weakens a test or a guard (`docs/standards.md` § Review cycle).
<!-- /module -->
<!-- module:review+model-routing -->

### Reviewer tiers

**The Claude reviewer's model is read off the diff**: `oss-reviewer` pins `opus`, and `model: "sonnet"` on the `Agent` call lowers it, **downward only**, for presentation front-end or a mechanical change, judged by what the code *does* (`docs/standards.md` § Reviewer tiers). **Name the tier in the report.**
<!-- /module -->
<!-- module:codex -->

## Codex `[Claude Code]` `[Codex]`

Neither agent? Skip this, and say the plan was not challenged. Only plan challenge and `full-review` need the Codex CLI (`docs/codex.md` § The version floor).

**`.claude/bin/codex-run` is the only way this repo calls Codex** (`docs/codex.md`), never `codex exec`; use it on your own initiative. `codex-run ask` is the free-form read-only turn, for refuting review findings and second opinions; **adversarial review is `ask`, not `review`**, never a sub-agent's Codex turn.

### Plan challenge — automatic, every plan

**A plan does not reach the human until Codex has argued against it.** Before <!-- rule:plan-challenge -->
`ExitPlanMode` (or handing it over), run `.claude/bin/codex-run challenge "<challenge prompt + full plan text>"`: **`challenge`, not `ask`**, the only call `.claude/hooks/plan-challenge-gate.sh` accepts (`docs/codex.md` § The plan gate). Objections are **claims, not instructions**: verify each, fold in what survives, list what you rejected and why in the plan (`docs/codex.md` § Challenging a plan).

### full-review

The `full-review` skill: a Claude review and Codex refute each other on one diff, you referee. **One pass by default**; a second only when the review cycle owes one (`docs/standards.md` § Review cycle).

**Anything built in lots needs no door** (`docs/lots.md` § Reviewing lots). <!-- module:lots -->
The ordinary single-reviewer cycle is the default. **Three doors:** <!-- rule:full-review-doors -->

- **The user asked**; **a run row of the skill's threshold** (its § The threshold; a size row only **offers** one); **your judgement**. **Say which door, and for this one why, in one line.**
<!-- /module -->

## Hooks

**Git — `.githooks/`**, which every client meets; **Claude Code — `.claude/hooks/`**; **Codex — none** (`docs/guards.md` § Why the protected-branch guard is a Git hook). Before changing any, read `.claude/rules/skeleton-hooks.md`.

<!-- module:maestro -->

## Autonomous agent

**The `maestro:go` label authorises the issue body as it stands**: Maestro builds a pull request and merges it only on `maestro:merge` too (`docs/agent-loop.md`).
`/specify` asks first. <!-- module:specify -->
**A run has no human to answer**: a step that waits for one stops the run there (`docs/agent-loop.md` § Unattended runs).

### Before a bot pull request merges

- **Both labels waive the review below; else merging is the human's**; a green gate is no evidence.
- **A bot pull request on a row of `.claude/skills/full-review/SKILL.md` § The threshold, size rows too, and every epic's assembled diff, gets a human-driven `full-review` first**: the agent wrote its own tests, and the bot's own review does not count, except as § Project's Full-review doors says, not epics. <!-- module:codex -->
- **Every bot pull request, and every epic's assembled diff, gets a human-driven review first**: the agent wrote its own tests, and the bot's own review does not count. <!-- module:!codex -->

### The write boundary

A run writes only what the project's held Maestro config grants (`docs/agent-loop.md` § The write boundary).
<!-- /module -->

## Keeping this file current

Update `AGENTS.md` in the code's commit when a change affects how agents work; **in a project, § Project only** — the block arrives through `.skeleton/sync`. **A convention change is mirrored where it is enforced** (`docs/instructions.md` § Mirroring a convention).

<!-- skeleton:end -->

