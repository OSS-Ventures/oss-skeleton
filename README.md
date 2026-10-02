# oss-skeleton

The base every OSS Ventures project starts from. It carries no application code:
what it carries is the agent pipeline (`AGENTS.md`), the guards that hold it
(`.githooks/`, `.claude/hooks/`), the Codex launcher, and a gate (`make all`)
that stays red until the project fills it in.

## Start a project from it

```bash
gh repo create OSS-Ventures/<name> --template OSS-Ventures/oss-skeleton --private --clone
cd <name>
git config core.hooksPath .githooks   # protected-branch guard — inert until this runs
make doctor                           # what is still missing, and why it matters
```

`make doctor` is worth running first and again later: every guard here fails
open, so a missing `jq` or an unset `core.hooksPath` leaves the rules true on
paper and unenforced in fact.

Then fill in `AGENTS.md` § Project and the `Makefile`'s targets, and — when the
agent lane is wanted — the seeded files that carry project values: the lane's
allowlists under `.github/` and the workflows' toolchain blocks
(`docs/agent-loop.md`).
`codegraph install` is once per machine; `codegraph init` once per clone, worth
running when the clone has real code in it. `AGENTS.md` § Setup is the source of
truth for all of this — this list is a pointer, not a second copy.

## Port it into an existing project, or update one

```bash
../oss-skeleton/.skeleton/sync .   # from a skeleton checkout, on a clean tree
git diff                           # review, commit on a branch
```

Nothing is merged by hand: `AGENTS.md` keeps the skeleton's rules between two
markers and the project's values above them, and `.skeleton/manifest` says
which other files the skeleton overwrites and which it only seeds.
`AGENTS.md` § Port the skeleton into a project has the detail and the bounds.

`make all` is **red on a fresh clone, on purpose** (`AGENTS.md` § Gate): a gate
that passes because nobody wrote it yet is the failure this repo cares most
about. `make harness` is the part that is green from day one.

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
| `docs/` | Reference behind the rules: `codex.md` for the CLI and the plan gate, `decisions.md` for what was tried and replaced |
| `Makefile` | The project's gate commands; it includes `skeleton.mk` |
| `skeleton.mk` | `make all` is the gate; `make harness` runs the guard suites; `make doctor` checks the clone is set up |
| `.skeleton/` | `sync` ports the skeleton into a project; `manifest` says what it owns and what it only seeds |
| `.github/workflows/gate.yml` | CI — calls those two targets and nothing else, so CI and local cannot drift |
| `.githooks/` | Protected-branch guard, enforced by Git for every client |
| `.claude/hooks/` | Agent guards: destructive commands, and the plan challenge |
| `docs/guards.md` | How those guards work, and what they deliberately do not cover |
| `.claude/bin/codex-run` | The only way this repo calls Codex |
| `.claude/agents/`, `.claude/skills/` | The `oss-reviewer` agent and the `full-review` skill |
| `.codex/` | Codex model, sandbox and permission defaults |

## Recommended, once per machine

[ECC](https://github.com/affaan-m/ECC) — `npx ecc-universal setup`, from the
official package only. `AGENTS.md` § Install ECC says what it adds and what it
costs.
