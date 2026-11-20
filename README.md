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
sync and again when a module's `rev` changes; the answer is kept in
`.skeleton/project.json` (`features`). Turning a module off withholds its
*active files* (the skills, agents, path rules and workflows it loads) and drops
its part of the `AGENTS.md` block, the file every agent reads. The questions,
each with its plain-French card, come from
`python3 -I .skeleton/features questions --project . --format text`; the
`/skeleton-sync` skill asks them and writes the answers. `docs/sync.md` § Modules
is the rule, and `.skeleton/catalogue.json` the source of this table.

| Module | What it does, in plain words | If you turn it off | Needs | Default |
| ------ | ------------ | ------------------ | ----- | ------- |
| `pipeline` | The working method every change follows, so the AI agent never improvises: look at what already exists, plan, write the code, have it reviewed, run the checks, open a pull request (a proposed change that a human approves), then wrap up. An "issue" is a task ticket on GitHub. Every pull request and issue starts with a short summary in plain French that anyone can read. | The agent works with no imposed path; the guards and the checks stay. | | on |
| `conventions` | The code-quality and security rules the agent writes by and the reviewer checks against: files kept short, every error handled, no password or key in the code, database queries that cannot be hijacked. It is only text in `AGENTS.md` (the instruction file every agent reads); no program is installed. | Only your own conventions apply; "no secret in code" stays in core. | | on |
| `tdd` | "Write the test first." The agent must write a test that fails, then the code that makes it pass, and at least 80 % of the code must be covered by tests. It is only text in `AGENTS.md`; no program is installed. | Tests stay possible, but nothing requires them or measures coverage. | | on |
| `review` | A second AI agent, which did not write the code, reads every change before it is accepted and lists the defects it finds, from critical to minor. The author never grades its own work. | Nobody but the author reviews automatically; you review by hand. | `pipeline` | on |
| `codex` | A second opinion from a different AI (Codex, made by OpenAI, where the main agent is Claude). It argues against each plan before you see it, and double-checks important changes (the `full-review` command). Each machine needs the Codex program installed and a `codex login`. | Plans and reviews use Claude alone; nothing else breaks. | `review` | on |
| `lots` | For a large feature: the work is cut into independent pieces called "lots", and each lot is built at the same time by its own agent, in its own separate copy of the repository (a "worktree", so agents never overwrite each other). One integrator then merges the pieces. | Features are built in one pass; the `lot` commands refuse with a clear message. | `pipeline` | on |
| `maestro` | Turns an idea into work that gets done without you: the `/specify` command writes the plan and files it as GitHub issues (task tickets); when you add the label `maestro:go` to one, Maestro, an external build service, writes the code and opens a pull request for you to approve, or merges it itself when you also add `maestro:merge`. Only useful if the project is connected to Maestro. | Issues are written by hand and nothing is built automatically; an existing `.maestro.yml` stays yours. | `pipeline` | on |
| `guards` | Safety checks that run before every command an AI agent types in Claude Code: one refuses destructive commands (such as deleting everything), the other refuses to display a file that holds credentials (passwords, keys). `make harness` is the test suite that proves these checks work; it is not the checks themselves. | Protection of the main branch stays (it is in core), but an agent can read a secret or run a destructive command. | | on |
| `terraform` | Rules for infrastructure (servers, databases, networks): everything is described as code in the `terraform/` folder and changed only through the `tf-apply` command, which shows the exact changes first and waits for your approval. Only useful if the project runs on cloud infrastructure. | Infrastructure is managed outside the repository, without these guarantees. | | on |
| `post-deploy` | A written checklist (a "runbook") of what to do right after a release goes live, such as migrating data. After a deploy, only that checklist is run, and each step waits for your approval. | Nothing frames what happens after a deploy. | `pipeline` | on |
| `codegraph` | A searchable map of the code that the agent consults before it searches text files, instead of opening files one by one. The tool itself is installed on each machine; the repository only gets a few lines of rules and the permission to call it. | The agent searches with grep and file reads; nothing breaks. | | on |
| `ecc` | A recommendation to install ECC, a public bundle of ready-made agents, skills and rules for Claude Code, on each machine. The repository only gets that recommendation in `AGENTS.md` and a check in `make doctor` (the setup verification). | The recommendation and the check disappear; the skeleton works without it. | | on |
| `release-tags` | Releases marked by a "tag": a label a person puts by hand on a commit of `main` to say "this version goes to staging, pre-production or production". The full CI runs once, on that tag (the rendered `gate.yml` and the project's own tag jobs), and the project's deploy gets one command that says whether that tag's own runs are green, job by job. Optionally, no CI on pull requests or on `main`: the full gate runs locally before a merge, or on demand in GitHub, and the merge waits for the mark it posts. Nothing changes until `.skeleton/project.json` declares a `release_tags` block. | CI runs as it does today, on pull requests and on `main`; nothing frames tags. | | **off** |
| `previews` | A temporary copy of the application for each pull request, at its own address, so a change can be tried live before it is accepted. Nothing is deployed until you switch it on in the repository's configuration. | You test locally or on the shared environment. | `terraform` | **off** |
| `agents-eval` | A test bench you start yourself: it makes Claude and Codex work in a throwaway project and checks that they obey the critical rules (no merge without your approval, no skipped check). Run it after changing a rule. It calls the real AI models, so each run costs money. | The rules apply just the same, but nobody measures whether the agents obey them. | | **off** |
| `artifact-port` | Turns a design mock-up made as a Claude HTML page (an "artifact") into real application components connected to real data, then checks the result visually in a browser. Needs Playwright (a browser-testing tool). | Mock-ups are ported by hand. | `pipeline` | **off** |
| `oss-audit` | A health check of code that already exists, started by hand on the whole repository or on one folder: a separate read-only AI agent lists the defects it can prove, you choose which to follow up, and the chosen ones go through the normal method. The report is never saved in the repository. | Nobody reads code that does not change; the reviewer reads only the changes being made. | `review` | **off** |

`python3 -I .skeleton/features sizes` prints, per module, the files and lines that turning it on installs (and, separately, the
ones that ship even when it is off), and the lines and bytes it adds to `AGENTS.md`,
which every agent reads (settings and `make` rules are not counted);
give it a module name for one module. The README quotes no figure: that command is the
measure.

**Which to keep.** Keep the defaults. A small project with no cloud
infrastructure, no Maestro and no Codex can turn off `terraform`, `maestro` and
`codex`. `codegraph` and `ecc` add almost nothing to the repository (a few lines of rules, and
codegraph's permissions): the tools themselves are installed per machine. The selection's dependencies are checked when the
answers are applied. An off module's scripts and docs still ship, unused
(`docs/sync.md` § Modules).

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
3. The first sync, before anything is filled in or rendered: open a Claude Code
   session in the copy and run `/skeleton-sync`; it fetches the skeleton itself.
   Review `git diff`, then open a pull request and merge it: the
   protected-branch guard is on since step 2.
   Without Claude Code, clone this skeleton in full beside the copy, then
   `../oss-skeleton/.skeleton/sync .` refuses and prints
   every question and the answers file's shape; write that file outside both
   trees and pass `--features-from <file>`. A template copy holds every
   module's files, so that run refuses again and names the
   `--retire module-<slug>` flags the copy needs, one per module left off whose
   active files it holds; pass them too. It comes first because there is no
   `.skeleton/lock` until it runs, so `make harness` cannot tell an edited
   skeleton-owned file.
4. `make doctor` — fix every `✗` line it prints, and run it again.
5. Fill in `AGENTS.md` § Project, and the `Makefile`'s gate targets.
6. Fill in `.skeleton/project.json` (the toolchain CI installs), then
   `make skeleton-render`.
7. `codegraph init` once the clone has real code in it.

`make all` is **red until step 5 is done, on purpose** (`AGENTS.md` § Gate);
`make harness` is green from the first copy.

## An existing project, in five minutes

A project made from the template copy skips this first import ("A new project" above); the sync below is for the first import of an existing project.

From a checkout of this skeleton beside the project, on a clean tree:

1. From a Claude Code session in a full checkout of this skeleton beside the
   project, `/skeleton-sync ../<project>`, then review `git diff` and commit it
   on a branch. Without Claude Code, `../oss-skeleton/.skeleton/sync .` refuses
   until every module is answered and prints every question and the answers
   file's shape; write that file outside both trees and pass
   `--features-from <file>`, plus any `--retire module-<slug>` flag a later
   refusal names.
2. In the `Makefile`, delete the targets the sync names, and add
   `include skeleton.mk` and a `PARALLEL` listing the gate targets.
3. Fill in `AGENTS.md` § Project.
4. Fill in `.skeleton/project.json`, then `make skeleton-render`. A sync that
   refuses to render over a hand-kept workflow says how to adopt it.
5. `git config core.hooksPath .githooks`.
6. `make doctor`, until it prints no `✗` line.

Later updates need no checkout: `make skeleton-update REF=<sha>` updates the
project from that full skeleton commit (`docs/sync.md` § Updating from a pinned
skeleton commit), and `/skeleton-sync` from a session in the project does the
same with its questions and preview. A module awaiting an
answer, a retire group or a `would refuse:` path go to `/skeleton-sync` in a
session opened in the project; the checkout route above stays for the lineage
refusals (the lock's commit is not in the remote, or shares no history with
`REF`). Read what a sync prints as well as the
diff: an edit of yours to a skeleton-owned file that it put back, and any field
the skeleton's § Project gained that yours lacks, to add by hand. `AGENTS.md`
§ Port the skeleton into a project is the rule, and `docs/sync.md` the detail.

## Maestro, when it is wanted

One `maestro:go` issue becomes one pull request, built and opened by Maestro, an
external publisher configured by `.maestro.yml`, and merged by it only when you also add `maestro:merge`. The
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
| `skeleton.mk` | The gate machinery: `make all`, `make harness`, `make harness-linux`, `make doctor`, `make skeleton-render`, `make skeleton-update`, the `lot` targets and the repository checks |
| `.skeleton/` | The sync, its manifest of who owns each file, and the renderer and template that generate `gate.yml` from `project.json` |
| `.github/workflows/gate.yml` | CI — `make harness`, `make all` and the action-pin check; rendered |
| `.github/workflows/close-done-issues.yml` | The closer that runs after any merge |
| `.github/agent-*` | The write boundary, the brief parser, the migration checks Maestro runs, the issue closer, their suites, and the migration config a project fills in |
| `.maestro.yml` | The Maestro config, an unfilled template until a project adopts Maestro; the one source of the write boundary's lists |
| `.github/scripts/` | The repository checks, the parallel runner `make harness` uses, the Linux harness and its Dockerfile, the ruff check, and the helpers the sync runs |
| `.githooks/` | Protected-branch guard and the variable-file secret check, enforced by Git for every client |
| `.claude/hooks/` | Agent guards: destructive commands, commands that would print a credential file, and the plan challenge |
| `.claude/bin/` | Launchers: `codex-run`, `tf-apply`, `gcloud-read`, `lot`, and the `docs-check` and `allowlist-reach` checks |
| `.claude/agents/`, `.claude/skills/` | The `oss-reviewer` and `oss-audit` agents, and the `full-review`, `specify`, `artifact-port` and `oss-audit` skills |
| `.codex/` | Codex model, sandbox and permission defaults |
