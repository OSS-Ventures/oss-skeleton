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

Then replace every `<…>` placeholder in `AGENTS.md` and the `Makefile`.
`codegraph install` is once per machine; `codegraph init` once per clone, worth
running when the clone has real code in it. `AGENTS.md` § Setup is the source of
truth for all of this — this list is a pointer, not a second copy.

`make all` is **red on a fresh clone, on purpose** (`AGENTS.md` § Gate): a gate
that passes because nobody wrote it yet is the failure this repo cares most
about. `make harness` is the part that is green from day one.

## What is here

| Path | Holds |
| ---- | ----- |
| `AGENTS.md` | The rules — single source of truth. Codex reads it natively; `CLAUDE.md` is a one-line pointer to it |
| `docs/` | Reference behind the rules: `codex.md` for the CLI and the plan gate, `decisions.md` for what was tried and replaced |
| `Makefile` | `make all` is the gate; `make harness` runs the guard suites; `make doctor` checks the clone is set up |
| `.github/workflows/gate.yml` | CI — calls those two targets and nothing else, so CI and local cannot drift |
| `.githooks/` | Protected-branch guard, enforced by Git for every client |
| `.claude/hooks/` | Agent guards: destructive commands, plan challenge, docs-before-review, formatting |
| `.claude/bin/codex-run` | The only way this repo calls Codex |
| `.claude/agents/`, `.claude/skills/` | The `oss-reviewer` agent and the `full-review` skill |
| `.codex/` | Codex model, sandbox and permission defaults |

## Recommended, once per machine

[ECC](https://github.com/affaan-m/ECC) — `npx ecc-universal setup`, from the
official package only. `AGENTS.md` § Install ECC says what it adds and what it
costs.
