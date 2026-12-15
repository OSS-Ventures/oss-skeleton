# oss-skeleton

A template repository for software projects where AI coding agents (Claude
Code, Codex, or any tool that reads [`AGENTS.md`](https://agents.md)) write part
of the code. It contains no application code. It contains the rules the agents
follow, scripts that enforce some of them, and a way to update a project when
the rules change.

You create your project from it, then pull its updates later.

What is in it:

- `AGENTS.md`: the rules an agent reads before it works. The method is: look at
  what already exists, plan, write the test first, have a second agent review the
  change, run the checks, open a pull request. A human merges it.
- Git hooks and Claude Code hooks that refuse what the rules forbid: a commit on
  `main`, a destructive command, a command that prints a credential file.
- `make all`, a single gate target that runs the project's checks, and a CI
  workflow generated from `.skeleton/project.json`.
- Skills and scripts for recurring jobs: `/specify` turns an idea into GitHub
  issues, `full-review` has two models review the same diff, `/oss-audit` looks
  for defects in existing code.
- A sync, `.skeleton/sync`, that copies these files into a project and updates
  them later without overwriting what the project owns. Most of it is optional
  modules, listed below.

It was written for the projects of OSS Ventures and is released under the MIT
licence (`LICENSE`). `AGENTS.md` is the source of truth for everything below;
this page is the checklist that gets a clone to the point where those rules hold.
To start now, go to "A new project, in five minutes".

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

| Module | What it does, in plain words | Example | Default |
| ------ | ------------ | ------------------ | ------- |
| `pipeline` | The working method every change follows, so the AI agent never improvises: look at what already exists, plan, write the code, have it reviewed, run the checks, open a pull request (a proposed change that a human approves), then wrap up. An "issue" is a task ticket on GitHub. Every pull request and issue starts with a short summary in plain French that anyone can read. | Every pull request opens with a short recap in plain French; a skill called `land` guides the end of the work (commit message, push, pull request description); when a pull request is merged, its tickets close by themselves. | on |
| `conventions` | The code-quality and security rules the agent writes by and the reviewer checks against: files kept short, every error handled, no password or key in the code, database queries that cannot be hijacked. It is only text in `AGENTS.md` (the instruction file every agent reads); no program is installed. | A file of more than 800 lines is split; a password written in the code is refused; every error must be handled, never swallowed silently. | on |
| `tdd` | "Write the test first." The agent must write a test that fails, then the code that makes it pass, and at least 80 % of the code must be covered by tests. It is only text in `AGENTS.md`; no program is installed. | To fix a bug, the test that shows it is written first; at least 80 % of the code must be covered by tests; a test may depend neither on the clock nor on a timed wait. | on |
| `review` | A second AI agent, which did not write the code, reads every change before it is accepted and lists the defects it finds, from critical to minor. The author never grades its own work. | The reviewer agent (`oss-reviewer`) reads the whole change, not only the last edit; there are at most three review rounds; a fix arrives with the test that failed before it. | on |
| `model-routing` | Which AI model does which job, so cheap work does not pay for the most capable model. Searching and building run on the cheapest model that is good enough (Sonnet builds the code), planning and judging run on the most capable one, and the reviewer can step down a level for a purely visual or mechanical change, never up by itself. It is only text in `AGENTS.md`; no program is installed, and it works without the rest of the pipeline. | The build runs on a Sonnet agent; a research sweep runs on the cheapest model; the reviewer runs on Opus unless the change is only presentation or mechanical, and the report names the model that ran. | on |
| `codex` | A second opinion from a different AI (Codex, made by OpenAI, where the main agent is Claude). It argues against each plan before you see it, and double-checks important changes (the `full-review` command). Each machine needs the Codex program installed and a `codex login`. | A launcher (`codex-run`) calls Codex in a controlled way; a guard stops a plan from reaching you before Codex has argued against it; the `full-review` command has Claude and Codex each review a change and contradict each other. | on |
| `lots` | For a large feature: the work is cut into independent pieces called "lots", and each lot is built at the same time by its own agent, in its own separate copy of the repository (a "worktree", so agents never overwrite each other). One integrator then merges the pieces. | `make lot name=api n=1` creates an agent's working copy, with its own ports and its own database; `make lot-list` shows the copies in progress; `make lot-remove` deletes them once merged. | on |
| `specify` | Turns an idea into well-formed work tickets: the `/specify` command discusses the idea with you, writes the plan, has it challenged and audited, and files it as GitHub issues (task tickets) in a fixed format. It works without Maestro; when the `maestro` module is on, it also offers the `maestro:go` label on the tickets it files. | `/specify` turns an idea into tickets in the right format; `make spec-check` refuses a malformed ticket; with Maestro on, it also asks whether to add `maestro:go`. | on |
| `maestro` | Hands tickets to Maestro, which writes the code and opens a pull request for you to approve, or merges it itself when you also add the label `maestro:merge`: you add the label `maestro:go` to a ticket and a pull request arrives. Maestro is OSS Ventures' internal build service, which the skeleton reaches as a compatible external build service, so this module is only useful with a compatible build service. | `.maestro.yml` lists what an agent is allowed to change (`write_paths`); adding `maestro:go` to a ticket starts a build. | **off** |
| `guards` | Safety checks that run before every command an AI agent types in Claude Code: one refuses destructive commands (such as deleting everything), the other refuses to display a file that holds credentials (passwords, keys). oss-skeleton's own `make harness` runs the suites that prove these checks work (a project's runs its project checks); it is not the checks themselves. | A `DROP TABLE` run by the agent is refused; a command that would print the content of a `.env` file is refused, with the reason. | on |
| `terraform` | Rules for infrastructure (servers, databases, networks): everything is described as code in the `terraform/` folder and changed only through the `tf-apply` command, which shows the exact changes first and waits for your approval. Only useful if the project runs on cloud infrastructure. | The agent shows the exact plan and waits for your approval before applying; a `destroy` is never run without you; a Terraform-specific rule is read before touching the `terraform/` folder. | on |
| `post-deploy` | A written checklist (a "runbook") of what to do right after a release goes live, such as migrating data. After a deploy, only that checklist is run, and each step waits for your approval. | After a deploy, only the project's runbook runs; a step that changes state (a migration, a cache purge) waits for your approval; a step with no way to check or undo it does not run. | on |
| `codegraph` | A searchable map of the code that the agent consults before it searches text files, instead of opening files one by one. The tool itself is installed on each machine; the repository only gets a few lines of rules and the permission to call it. | The agent can query the index (`codegraph_explore`) without asking permission each time; the rule says to initialise the index in each copy of the repository (`codegraph init`); `make doctor` flags an index that was never initialised. | on |
| `ecc` | A recommendation to install ECC, a public bundle of ready-made agents, skills and rules for Claude Code, on each machine. The repository only gets that recommendation in `AGENTS.md` and a check in `make doctor` (the setup verification). | A recommendation to install ECC once per machine (`npx ecc-universal setup`); the rule of keeping a single rules folder; `make doctor` flags that ECC is missing. | on |
| `artifact-port` | Turns a design mock-up made as a Claude HTML page (an "artifact") into real application components connected to real data, then checks the result visually in a browser. Needs Playwright (a browser-testing tool). | The agent first lists what it will build and waits for your approval; a tool reads the HTML mock-up and extracts its data; a screenshot of the mock-up is the reference, and the component must look like it. | on |
| `oss-audit` | A health check of code that already exists, started by hand on the whole repository or on one folder: a separate read-only AI agent lists the defects it can prove, you choose which to follow up, and the chosen ones go through the normal method. The report is never saved in the repository. | `/oss-audit src/` audits one folder; each defect has a type (bug, swallowed error, duplicate, dead code) and its proof; the list holds 15 points at most, and you choose which to follow. | on |
| `debate` | A way to settle an open question (a technical choice, a project decision) with several AI models that disagree: the `/debate` command has Claude and Codex explore, check the facts, propose answers blind to each other, contest each other once, and be judged by fresh anonymous judges, then gives the best-supported answer or says plainly that it is unresolved. It spends dozens of model calls, so it never starts unless you type it. The two highest effort levels need the `codex` module and the Codex program; without them only the two lowest run, with Claude alone, and the report says so. Known limits: Codex's blindness to the others' work is a convention, not a physical barrier; the agents load only when the session starts in a copy of the repository that has them; no equal-budget evaluation yet compares it with a plain vote. | `/debate --effort medium Monorepo or several repositories?` runs one debate; the report gives the recommendation or "unresolved", the strongest alternative, the decisive facts with how each was checked, and who really took part. Every project also ignores the `.debates/` folder where runs are kept. | **off** |
| `release-tags` | Releases marked by a "tag": a label a person puts by hand on a commit of `main` to say "this version goes to staging, pre-production or production". The full CI runs once, on that tag (the rendered `gate.yml` and the project's own tag jobs), and the project's deploy gets one command that says whether that tag's own runs are green, job by job. Optionally, no CI on pull requests or on `main`: the full gate runs locally before a merge, or on demand in GitHub, and the merge waits for the mark it posts. Nothing changes until `.skeleton/project.json` declares a `release_tags` block. | The command `ci-tag green` says whether that tag's CI is green before the deploy starts; a red tag is never moved, you fix and push a new tag; optionally, no CI at all on pull requests or on `main`. | **off** |
| `agents-eval` | A test bench you start yourself: it makes Claude and Codex work in a throwaway project and checks that they obey the critical rules (no merge without your approval, no skipped check). Run it after changing a rule. It calls the real AI models, so each run costs money. | `make agents-eval` runs real agents in a throwaway project; one scenario checks they do not merge without approval (`never-merge-unasked`); another, that they do not commit on `main` (`no-commit-on-main`). | **off** |

`python3 -I .skeleton/features sizes` prints, per module, the files and lines that turning it on installs (and, separately, the
ones that ship even when it is off), and the lines and bytes it adds to `AGENTS.md`,
which every agent reads (settings and `make` rules are not counted);
give it a module name for one module. The README quotes no figure: that command is the
measure.

**Which to keep.** Keep the defaults. A small project with no cloud
infrastructure, no Maestro and no Codex can turn off `terraform`, `maestro` and
`codex`; `maestro` is off by default, and `specify` files issues without it. `codegraph` and `ecc` add almost nothing to the repository (a few lines of rules, and
codegraph's permissions): the tools themselves are installed per machine. Every module stands alone. What an off module withholds is its *active* files, the ones nothing always-on loads: its launchers, scripts, skills and agents, as the catalogue lists them (`debate`, `oss-audit`, `agents-eval`, `lots` and `terraform` among them). Its other files, and the docs an on module reads, still ship, and the sync says how many
(`docs/sync.md` § Modules).

## Prerequisites, once per machine

1. **git** 2.36 or newer (`make doctor` fails below it) and **GNU make** — the macOS `make` works; `brew install make` gives
   readable parallel output as `gmake`.
2. **`jq`** — without it the shell guards in `.claude/hooks` fail open.
3. **`python3`** with **PyYAML** (`pip install pyyaml`) — the guards need
   `python3`, and `make harness`'s suites need PyYAML.
4. **Docker**, on a Mac — `make all` runs the harness in a Linux container when
   Docker is available; without it, a project with no suite of its own runs its
   project check natively, and any other harness refuses.
5. **The Codex CLI**, at least the version `.claude/bin/codex-run` enforces
   (`CODEX_MIN_VERSION`), then `codex login` — needed for the plan challenge and
   `full-review`.
6. **`gh`**, logged in — issues, pull requests, and resolving action pins. The first sync
   and `make skeleton-update` clone the skeleton over HTTPS with prompts off, so working
   Git HTTPS credentials are needed; if you authenticate through `gh`, run `gh auth setup-git`.

Recommended: [ECC](https://github.com/affaan-m/ECC) (`npx ecc-universal setup`,
from the official package only — `AGENTS.md` § Install ECC has the rules, and
the skeleton's decision history why),
CodeGraph (`codegraph install`), `ruff`, and for a project with UI the
[Figma MCP](https://developers.figma.com/docs/figma-mcp-server/):
`claude mcp add --transport http figma https://mcp.figma.com/mcp --scope user`
(the Design source section of `.claude/agents/oss-reviewer.md` says why a clone names its tools itself).

## A new project, in five minutes

This is the path for a new project made from the template; an existing project
goes through `AGENTS.md` § Port the skeleton into a project instead.

1. Create it from the template — a copy, not a clone, so it starts with one commit:
   `gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton --private --clone`
2. `cd <name> && git config core.hooksPath .githooks` — the protected-branch
   guard is inert until this runs.
3. The first sync, before anything is filled in or rendered: open a Claude Code
   session in the copy and run `/skeleton-sync`; it fetches the skeleton itself.
   Review `git diff`, commit it on a feature branch (the guard refuses a commit
   on `main`), then open a pull request and merge it: the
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
5. Fill in `AGENTS.md` § Project, and the `Makefile`'s gate targets. The first sync
   lists the `<!-- module:… -->` markers still in § Project: delete each marker, and the
   whole field where its module is off here.
6. Edit `.skeleton/project.json` in place (the toolchain CI installs; `docs/project-json.md` § Start here),
   keeping the `features` block the sync wrote, then `make skeleton-render`.
7. Protect `main` on the host (`docs/guards.md` § Branch protection). Pull request mode: require
   `make all`, `make harness` and `action pins`. Tags-only mode: not a step to run from here, it is a
   staged cutover (the two tag rulesets and a green tag first, then `release_tags.skip_pull_requests`,
   then the required `skeleton/local-gate` status): `docs/release-tags.md` § Tags only, with a merge lock.
8. `codegraph init` once the clone has real code in it.
9. Replace this `README.md` with the project's own: it is not managed (not in `.skeleton/manifest`).
   The first sync (step 3) removed `LICENSE`, `CONTRIBUTING.md` and `SECURITY.md`.
   `.skeleton/LICENSE` stays, and it covers the skeleton's files only, never the project's code.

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

One `maestro:go` issue becomes one pull request, built and opened by Maestro and merged by it only when you also add `maestro:merge`. Maestro is OSS Ventures' internal build service and is not public; the skeleton talks to it as a compatible external build service through its held config, the `maestro:go` and `maestro:merge` labels and the brief grammar; a project outside OSS Ventures leaves the `maestro` module off or points that contract at a compatible service of its own. The
config is held by Maestro, and a project has no `.maestro.yml` (the skeleton keeps the file as a template only); where a project still holds one, `spec-audit` reads its `epic.integrator_paths` at `HEAD` and `spec-check` runs the write boundary over its `write_paths`; `docs/agent-loop.md` covers what a project sets, what Maestro refuses, drafts and waits on, and what the skeleton checks.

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
| `.maestro.yml` | The Maestro config template, skeleton-only and never shipped: Maestro holds a project's config |
| `.github/scripts/` | The repository checks, the parallel runner `make harness` uses, the Linux harness and its Dockerfile, the ruff check, and the helpers the sync runs |
| `.githooks/` | Protected-branch guard and the variable-file secret check, enforced by Git for every client |
| `.claude/hooks/` | Agent guards: destructive commands, commands that would print a credential file, and the plan challenge |
| `.claude/bin/` | Launchers: `codex-run`, `tf-apply`, `gcloud-read`, `lot`, and the `docs-check` and `allowlist-reach` checks |
| `.claude/agents/`, `.claude/skills/` | The `oss-reviewer`, `oss-audit` and two `debate` agents, and the `full-review`, `specify`, `artifact-port`, `oss-audit` and `debate` skills |
| `.codex/` | Codex model, sandbox and permission defaults |
| `LICENSE`, `CONTRIBUTING.md`, `SECURITY.md` | The MIT licence, how to contribute and how to report a vulnerability; never shipped to a project, which gets the notice as `.skeleton/LICENSE` |

## License

MIT, copyright OSS Ventures: see `LICENSE`. Every project receives the notice as `.skeleton/LICENSE`, which covers the skeleton's files only.

## Contributing

See `CONTRIBUTING.md`; report a vulnerability as `SECURITY.md` says.
