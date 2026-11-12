# oss-skeleton

The base every OSS Ventures project starts from. It carries no application code:
what it carries is the agent pipeline (`AGENTS.md`), the guards that hold it
(`.githooks/`, `.claude/hooks/`), the Codex launcher, and a gate (`make all`)
that stays red until the project fills it in.

`AGENTS.md` is the source of truth for everything below; this page is the
checklist that gets a clone to the point where those rules hold.

## Modules: what a project can turn on or off

Everything is delivered as **core** plus **optional modules**. Core is never
asked. Each module below is a switch the project answers once, at its first
sync and again when a module's `rev` changes. An off module's active files are withheld and its part of
the `AGENTS.md` block is dropped; the answer is kept in `.skeleton/project.json`
(`features`). The questions, with each module's plain-French card, come from
`.skeleton/features questions --format text`; the `/skeleton-sync` skill asks them
and writes the answers. `docs/sync.md` § Modules is the rule, and
`.skeleton/catalogue.json` the source of this table.

| Module | What it gives | Needs | On by default |
| ------ | ------------- | ----- | ------------- |
| `pipeline` | The fixed path every change follows (look for what exists, plan, build, review, check, open a PR, land), and a short plain-French recap at the top of each PR and issue | | yes |
| `conventions` | The code-quality and security rules the agent and the reviewer judge a diff against (short files, errors handled, no secret in code, parameterised queries). Text in `AGENTS.md`, no script | | yes |
| `tdd` | Test first, 80 % coverage | | yes |
| `review` | A reviewer agent that did not write the code | `pipeline` | yes |
| `codex` | A second model family that challenges plans and reviews diffs (`full-review`) | `review` | yes |
| `lots` | Building a large feature in parallel lots, one worktree each | `pipeline` | yes |
| `maestro` | `/specify` and `maestro:go` issues that an external agent builds into a pull request | `pipeline` | yes |
| `guards` | Hooks that run before each command an agent issues in Claude Code, refusing destructive commands and any print of a credential file. `make harness` is the test suite that proves them, not the guards themselves | | yes |
| `terraform` | All infrastructure as code, applied through `tf-apply` | | yes |
| `post-deploy` | After a deploy, only the written runbook runs (the list of operations to do after a release, such as a data migration), each step on your go | `pipeline` | yes |
| `codegraph` | A code index the agent searches before grep | | yes |
| `ecc` | The ECC agents, skills and rules for Claude Code | | yes |
| `previews` | One preview environment per pull request | `terraform` | **no** |
| `agents-eval` | A benchmark you run by hand: it makes Claude and Codex work in a throwaway project and checks they obey the critical rules (no merge without your go, no bypassed check). Run it after changing a rule; real model calls, so a cost per run | | **no** |
| `artifact-port` | Turning a Claude HTML artifact into real components | `pipeline` | **no** |
| `oss-audit` | A sense check of existing code you launch by hand, on the whole repository or a path: a separate read-only agent reports a short ranked list of defects it can prove, you pick, and the picked ones go through the normal pipeline; the report stays out of the repository | `review` | **no** |

The selection's dependencies are checked when the answers are applied. An off
module's scripts and docs still ship, unused (`docs/sync.md` § Modules).

## Prerequisites, once per machine

1. **git** and **GNU make** — the macOS `make` works; `brew install make` gives
   readable parallel output as `gmake`.
2. **`jq`** — without it the shell guards in `.claude/hooks` fail open.
3. **`python3`** with **PyYAML** (`pip install pyyaml`) — the guards need
   `python3`, and `make harness`'s suites need PyYAML.
4. **Docker**, on a Mac — `make all` runs the guard suites in a Linux container,
   and refuses without it.
5. **The Codex CLI**, at least the version `.claude/bin/codex-run` enforces
   (`CODEX_MIN_VERSION`), then `codex login` — needed for the plan challenge and
   `full-review`.
6. **`gh`**, logged in — issues, pull requests, and resolving action pins.

Recommended: [ECC](https://github.com/affaan-m/ECC) (`npx ecc-universal setup`,
from the official package only — `AGENTS.md` § Install ECC has the rules, and
the skeleton's decision history why),
CodeGraph (`codegraph install`), `ruff`, and for a project with UI the
[Figma MCP](https://developers.figma.com/docs/figma-mcp-server/):
`claude mcp add --transport http figma https://mcp.figma.com/mcp --scope user`
(`oss-reviewer` § The design source says why a clone names its tools itself).

## A new project, in five minutes

This is the path for a new project made from the template; an existing project
goes through `AGENTS.md` § Port the skeleton into a project instead.

1. Create it from the template — a copy, not a clone, so it starts with one commit:
   `gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton --private --clone`
2. `cd <name> && git config core.hooksPath .githooks` — the protected-branch
   guard is inert until this runs.
3. `make doctor` — fix every `✗` line it prints, and run it again.
4. Fill in `AGENTS.md` § Project, and the `Makefile`'s gate targets.
5. Fill in `.skeleton/project.json` (the toolchain CI installs), then
   `make skeleton-render`.
6. From a checkout of this skeleton beside it, `../oss-skeleton/.skeleton/sync .`
   once, and commit what it writes: a copy has no `.skeleton/lock` until then,
   and `make harness` cannot tell an edited skeleton-owned file without it.
7. `codegraph init` once the clone has real code in it.

`make all` is **red until step 4 is done, on purpose** (`AGENTS.md` § Gate);
`make harness` is green from the first copy.

## An existing project, in five minutes

A project made from the template copy skips this first import ("A new project" above); the sync below is still how it updates later.

From a checkout of this skeleton beside the project, on a clean tree:

1. `../oss-skeleton/.skeleton/sync .`, then review `git diff` and commit it on a
   branch.
2. In the `Makefile`, delete the targets the sync names, and add
   `include skeleton.mk` and a `PARALLEL` listing the gate targets.
3. Fill in `AGENTS.md` § Project.
4. Fill in `.skeleton/project.json`, then `make skeleton-render`. A sync that
   refuses to render over a hand-kept workflow says how to adopt it.
5. `git config core.hooksPath .githooks`.
6. `make doctor`, until it prints no `✗` line.

The same sync updates a project later. Read what it prints as well as the
diff: an edit of yours to a skeleton-owned file that it put back, and any field
the skeleton's § Project gained that yours lacks, to add by hand. `AGENTS.md`
§ Port the skeleton into a project is the rule, and `docs/sync.md` the detail.

## Maestro, when it is wanted

One `maestro:go` issue becomes one pull request, built and opened by Maestro, an
external publisher configured by `.maestro.yml`, and never merged by it. The
file ships as an unfilled template: `spec-audit` reads its `epic.integrator_paths` at `HEAD` and `spec-check` runs the write boundary over its `write_paths`; `docs/maestro.md` is the
onboarding, and `docs/agent-loop.md` says what the skeleton checks about it.

## Which agents it supports

The rules in `AGENTS.md` are a cross-tool convention, read natively by the
agents [agents.md](https://agents.md) lists. The guards are not portable:

| Agent | Gets |
| ----- | ---- |
| Claude Code | Everything |
| Codex | Rules, Git hooks, permissions — no hooks |
| Any other `AGENTS.md` reader | Rules and Git hooks |
| Anything else, Grok included | Git hooks, which Git enforces itself |

`docs/instructions.md` § Which agents get what has the detail.

## What is here

| Path | Holds |
| ---- | ----- |
| `AGENTS.md` | The rules — single source of truth. `CLAUDE.md` imports it |
| `docs/` | Reference behind the rules — `AGENTS.md` § Docs map lists each doc |
| `Makefile` | The project's gate commands; it includes `skeleton.mk` |
| `skeleton.mk` | The gate machinery: `make all`, `make harness`, `make harness-linux`, `make doctor`, `make skeleton-render`, the `lot` targets and the repository checks |
| `.skeleton/` | The sync, its manifest of who owns each file, and the renderer and template that generate `gate.yml` from `project.json` |
| `.github/workflows/gate.yml` | CI — `make harness`, `make all` and the action-pin check; rendered |
| `.github/workflows/close-done-issues.yml` | The closer that runs after any merge |
| `.github/agent-*` | The write boundary, the brief parser, the migration checks Maestro runs, the issue closer, their suites, and the migration config a project fills in |
| `.maestro.yml` | The Maestro config, an unfilled template until a project adopts Maestro; the one source of the write boundary's lists |
| `.github/scripts/` | The repository checks, the parallel runner `make harness` uses, the Linux harness and its Dockerfile, the ruff check, and the helpers the sync runs |
| `.githooks/` | Protected-branch guard, enforced by Git for every client |
| `.claude/hooks/` | Agent guards: destructive commands, commands that would print a credential file, and the plan challenge |
| `.claude/bin/` | Launchers: `codex-run`, `tf-apply`, `gcloud-read`, `lot`, and the `docs-check` and `allowlist-reach` checks |
| `.claude/agents/`, `.claude/skills/` | The `oss-reviewer` and `oss-audit` agents, and the `full-review`, `specify`, `artifact-port` and `oss-audit` skills |
| `.codex/` | Codex model, sandbox and permission defaults |
