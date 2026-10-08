# oss-skeleton

The base every OSS Ventures project starts from. It carries no application code:
what it carries is the agent pipeline (`AGENTS.md`), the guards that hold it
(`.githooks/`, `.claude/hooks/`), the Codex launcher, and a gate (`make all`)
that stays red until the project fills it in.

## Start a project from it

```bash
gh repo create <org>/<name> --template OSS-Ventures/oss-skeleton --private --clone
cd <name>
git config core.hooksPath .githooks   # protected-branch guard — inert until this runs
make doctor                           # what is still missing, and why it matters
```

`make doctor` is worth running first and again later: every guard here fails
open, so a missing `jq` or an unset `core.hooksPath` leaves the rules true on
paper and unenforced in fact.

Then fill in `AGENTS.md` § Project and the `Makefile`'s targets, and — when the
agent lane is wanted — the files that carry project values: the lane's
allowlists under `.github/`, and `.skeleton/project.json`, the toolchain steps
per role and the commands the lane's models may run. `make skeleton-render`
writes it into `gate.yml` and `agent-implement.yml`, which are generated and
never edited by hand (`docs/agent-loop.md` § Bootstrap, per repository). The
lane also needs a GitHub App of the project's own and an `agent-lane`
environment holding its key (`docs/agent-loop.md` § The GitHub App); it refuses
to run until both exist, and until `project.json` configures the toolchains of
its review-before-publish jobs too — the final gate's always, the referees'
unless the review cycles are turned off (`docs/agent-loop.md` § Review before
publish). An issue written English then French, as `AGENTS.md` step 9 asks, can
carry its bug reproduction in both languages.
`codegraph install` is once per machine; `codegraph init` once per clone, worth
running when the clone has real code in it. `AGENTS.md` § Setup is the source of
truth for all of this — this list is a pointer, not a second copy.

## Port it into an existing project, or update one

```bash
../oss-skeleton/.skeleton/sync .   # from a skeleton checkout, on a clean tree
git diff                           # review, commit on a branch
```

Nothing is merged by hand: `AGENTS.md` keeps the skeleton's rules between two
markers and the project's values above them, and `.skeleton/manifest` says who
owns every other file. The skeleton overwrites what it owns; it regenerates the
lane's workflows from its templates and the project's `.skeleton/project.json`;
it adds its required hooks and permissions to `.claude/settings.json` without
removing the project's; it replaces only its own block of
`.codex/rules/default.rules`, and of `.gitignore`, appending it after the
project's own lines the first time; and it seeds the rest once. `make harness` fails
when what it owns, renders or requires was changed here.

A project whose workflows were filled in by hand is refused on the first sync
that would render them, with nothing written: move their toolchain steps and
grants into `.skeleton/project.json`, then run the sync again with
`--adopt-rendered`. After that, change the workflows only through
`project.json` and `make skeleton-render`. A seeded file the skeleton changed —
the `Makefile`, the lane's data files — still arrives as a hand diff.
`AGENTS.md` § Port the skeleton into a project has the detail and the bounds.

`make all` is **red on a fresh clone, on purpose** (`AGENTS.md` § Gate): a gate
that passes because nobody wrote it yet is the failure this repo cares most
about. `make harness` is the part that is green from day one; `make all` runs
it under Linux, in a pinned container on a Mac, so Docker is needed there.

## Which agents it supports

The rules in `AGENTS.md` are a cross-tool convention that ~23 agents read
natively. The guards are not portable, and the difference matters:

| Agent | Gets |
| ----- | ---- |
| Claude Code | Everything |
| Codex | Rules, Git hooks, permissions — no hooks |
| Any other `AGENTS.md` reader | Rules and Git hooks |
| Anything else, Grok included | Git hooks, which Git enforces itself |

`AGENTS.md` § Which agents this supports has the detail, and marks the sections
that only apply to one tool.

## What is here

| Path | Holds |
| ---- | ----- |
| `AGENTS.md` | The rules — single source of truth. Codex reads it natively; `CLAUDE.md` is a one-line pointer to it |
| `docs/` | Reference behind the rules: `agent-loop.md` for the agent lane, `codex.md` for the CLI and the plan gate, `decisions.md` for what was tried and replaced |
| `Makefile` | The project's gate commands; it includes `skeleton.mk` |
| `skeleton.mk` | `make all` is the gate; `make harness` runs the guard suites, and `make harness-linux` runs them under Linux, as `make all` does; `make doctor` checks the clone is set up; `make skeleton-render` regenerates the lane's workflows |
| `.skeleton/` | `sync` ports the skeleton into a project; `manifest` says who owns each file; `render` and `templates/` generate the lane's workflows from `project.json`, the project's toolchain and grants; `settings-merge` and `codex-block` merge the Claude settings, the Codex rules and the `.gitignore` block `required-gitignore` holds |
| `.github/workflows/gate.yml` | CI — calls those two targets, plus an `action pins` job that resolves every action's tag comment; rendered, its toolchain from `project.json` |
| `.github/scripts/` | The repository checks: relative markdown links (`make check-docs`) and action pins (`make check-actions`), and `harness-linux` with its Dockerfile |
| `.github/workflows/agent-*.yml` | The agent lane: one labelled issue becomes one pull request — reviewed by two model families, refereed, fixed and gated before it exists, then opened with the lane's GitHub App so its CI runs, with one synthesis comment saying who found what, `verify-ci` checking its CI started; a bug to reproduce is built on the review model; resync keeps open lane pull requests merged with the default branch |
| `.github/workflows/close-done-issues.yml` | After any merge, closes every issue a `Closes #a, #b` list names and an epic whose listed issues are all done — the cases GitHub's own keywords miss |
| `.github/agent-*` | The lane's scripts and data — the write boundary, the migration check that holds listed directories to added files only, and review before publish's classifier, stamp, synthesis and the class map a project tunes |
| `.githooks/` | Protected-branch guard, enforced by Git for every client |
| `.claude/hooks/` | Agent guards: destructive commands, commands that would print a credential file, and the plan challenge; `.claude/settings.json` also denies `Read` on credential paths |
| `docs/guards.md`, `docs/secret-dump-guard.md` | How those guards work, and what they deliberately do not cover |
| `.claude/bin/lot` | `make lot`, `make lot-list`, `make lot-remove`: a worktree per lot, with its own env files and port offset |
| `.claude/bin/codex-run` | The only way this repo calls Codex |
| `.claude/agents/`, `.claude/skills/` | The `oss-reviewer` agent, and the `full-review` and `specify` skills |
| `.codex/` | Codex model, sandbox and permission defaults |

## Recommended, once per machine

[ECC](https://github.com/affaan-m/ECC) — `npx ecc-universal setup`, from the
official package only. `AGENTS.md` § Install ECC says what it adds and what it
costs.

[Figma MCP](https://developers.figma.com/docs/figma-mcp-server/) — for a project
with UI:
`claude mcp add --transport http figma https://mcp.figma.com/mcp --scope user`.
`oss-reviewer` § The design source says what it adds, and why a clone names its
tools itself.
