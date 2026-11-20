---
name: full-review
description: A second, adversarial review of one diff for a Codex agent, using only the repo's launcher. Run the Codex built-in reviewer with `codex-run review`, read the diff yourself as the second reviewer, have `codex-run ask` refute each side's findings, verify the survivors against the real code, fix them and land them on the PR. Use when the user asked for a full, double or adversarial review, when the diff is on a run row of the threshold in `.claude/skills/full-review/SKILL.md`, or when your own judgement says the change warrants it. Name which door in the report. Attended sessions only unless explicitly asked — an unattended run under Maestro never starts it; its own review stands in until any human-driven pass.
---

# Full review (Codex adapter)

**Unattended run:** a Maestro run does not start it (its own review stands in; the human-driven pass runs only when a human merges, `AGENTS.md` § Before a bot pull request merges); a human or CI job that asks for it explicitly is Door 1 and may run it.

**Never run this skill when the environment variable `CODEX_RUN_ACTIVE` is set** (`printenv CODEX_RUN_ACTIVE`): `.claude/bin/codex-run` launched you to review, answer or challenge, and that is the whole task. A skill started from inside a `codex-run` run is a Codex run launching itself.

The Claude Code version of this procedure is `.claude/skills/full-review/SKILL.md`. Its doors (narrowed as § Project's `Full-review doors` says), its threshold table and its report shape apply here unchanged: read that file's "The threshold" section and the doors it lists first (`AGENTS.md` § full-review states them as "Three doors"). This adapter differs in one thing only: no sub-agent exists here, so the two reviewers are `codex-run review` and **you**, and every call is a plain command. **Both reviewers are one model family**, so the different-model second opinion is absent here: the report says so, and no finding of yours is treated as independent of the model that may have written the change.

`.claude/bin/codex-run` is the only way this repo calls Codex. Never the `codex` CLI directly: its flags have six ways of silently doing something other than what they look like (`docs/codex.md` § The launcher).

Budgets, what counts as a finished review, and when a second cycle is owed: `docs/standards.md` § Review budgets. A lot run is one pass, with no PR to push to.

## 1. Scope and open the report

Name the door first (door three also gets its one-line reason). Then scope the diff:

```bash
git branch --show-current
git diff --stat main...HEAD
git status --short
```

Clean tree: `--base <base>`, where `<base>` is `main`, or for a lot the lot's base commit, run from inside the lot's worktree. Dirty tree with nothing committed on the branch: `--uncommitted`. **A mixed tree** (commits on the branch and uncommitted changes) is refused: commit the fixes first, so both reviewers see one diff.

## 2. The two reviews

Review the diff yourself first, from the diff and the code it touches, and write your findings down before you read Codex's: the second review is only independent if you wrote it first.

Then run the built-in reviewer in the foreground (Codex has no background mode):

```bash
.claude/bin/codex-run review --base <base>      # or --uncommitted on a dirty tree with nothing committed
```

It prints `thread_id=` and `output=<path>` and exits non-zero unless the run really finished. A thread that opened and died is a reviewer that said nothing, not one that found nothing: say so and continue with your own findings. Its output is prose, never JSON.

## 3. Cross-challenge

Each side's findings go to the other to be refuted. Yours go to Codex, as one batch:

```bash
.claude/bin/codex-run ask "Refute each of these findings against the real code in this repo. For each: quote the code that confirms or refutes it, and give a concrete failure scenario or say there is none. Default to REFUTED when uncertain. <findings>"
```

`ask` is forced read-only. Codex's findings you refute yourself, by quoting the code. Skip the challenge for a finding both sides raised independently. Never use `ask` as a review of a diff: it loses the diff scope, which is why adversarial review hands the findings over rather than the diff.

## 4. Referee

Every finding is a claim to verify, not an instruction to execute. Read the cited code before accepting anything, then classify: **CONFIRMED** (a concrete failure: these inputs or this state, this wrong output), **REJECTED** (quote the code that refutes it) or **DECISION** (a real tradeoff, the human's call). Report every drop, with the quote that refuted it. Never accept a finding whose fix is to weaken a test, delete an assertion or soften a guard.

## 5. Fix, then decide the cycle

Fix what is confirmed, each with a test that fails before the fix and passes after, plus one input that must stay allowed. A second cycle is owed only when the fix touched production source or a line of an existing test, read off `git diff --name-only`, never off your own account of the fix. Docs come after the last cycle.

## 6. Land

**A lot review exits here**: on a lot only the lot's own tests run, never the repository gate (`docs/lots.md` § The lot brief), and the integrator lands the lot. Otherwise run no gate here: `land` runs it once, just before the pull request is marked ready, and only when `local-gate check` says run (`AGENTS.md` § Gate). Commit the surviving fixes on the branch under review, staging explicit paths and never with `--no-verify`, push that branch, and update the PR body (`AGENTS.md` § Pipeline, step 9). The recap is owed wherever the project's AGENTS.md carries the recap rule (the pipeline module on): an old-format body gains a `## Récap en français` the first time it is edited, and only a project without that rule edits the body as it is. A lot has no PR: the integrator merges it. The PR stays a draft: push to it and never run `gh pr ready`, since `land` marks it ready once; if the branch has no PR yet, open one as a draft. Never merge or close the PR.

Report: the door; that both reviewers were one model family and the different-model second opinion is absent; a table of finding, raised by, challenged by, verdict, action; what was dropped and why; what needs a human decision; the commit SHA and the PR.
