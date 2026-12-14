---
name: specify
description: Turn a feature idea into a plan of delivery units and then into GitHub issues Maestro accepts — standalone issues by default, an epic only when its lots cannot merge alone, or to group tasks over the per-step ceiling — when you cannot spawn sub-agents. Use when the user asks to spec, plan, or break down a feature into issues or lots. Not for a change small enough to need no issue (AGENTS.md § Spec). Attended sessions only — it waits on the human, so an unattended run (Maestro, CI, `claude -p`) never starts it.
---

# Specify, for an agent with no sub-agents

**Unattended run:** never started there; with no human to answer, stop and say it needs an attended session.

**Never run this skill when the environment variable `CODEX_RUN_ACTIVE` is set** (`printenv CODEX_RUN_ACTIVE`): `.claude/bin/codex-run` launched you to review, answer or challenge, and that is the whole task. A skill started from inside a `codex-run` run is a Codex run launching itself.

The procedure is `.claude/skills/specify/SKILL.md`: read it in full first. Its steps 0, 1, 2, 6, 7, 9 and 10 are yours exactly as written, and so is its routing table of filing-audit codes and its § Without Maestro, which says what a run skips when step 0 finds the maestro module off. This adapter says only what changes where that file spawns an agent. Step 0's "check the agents exist" and the Claude skill's "if a named agent type is unavailable, stop" do not apply under Codex: you play those roles yourself, per steps 1, 3, 5 and 8 below. The lot brief is `docs/lots.md` § The lot brief; the contract Maestro holds it to is `docs/agent-loop.md` § The contract a brief and a run are held to. Read both, copy neither.

## What changes

Claude's skill spawns read-only agents. You have no such tool, so you play each role yourself, in sequence, and **you say in the plan that no independent auditor ran**.

| Step | Claude | You |
| ---- | ------ | --- |
| 1 | `oss-spec-extractor` lists each source's requirements, never seeing the plan | Read `.claude/agents/oss-spec-extractor.md` and write those lists yourself, from each source and the human's messages, before you write any plan; the context that lists them then plans them, so say in the plan that no independent extractor ran; the splits by size, the late-message spawn and the completion spawn of step 5 do not apply to you |
| 3 | `oss-spec-planner` writes the plan and every lot body | Read `.claude/agents/oss-spec-planner.md` as your instructions and write the plan and the lot bodies yourself, with the same template |
| 4 | Codex challenges the plan | Run `.claude/bin/codex-run challenge "<attack prompt + the full plan>"` if the codex module is on (`python3 -I .skeleton/features selected` lists `codex`) and `command -v codex` finds the CLI, and fold what survives; from a Codex agent that run is the same model family in a fresh context, not a second model, and the plan says exactly that, never "challenged by a second model". Otherwise, say the plan was not challenged |
| 5 | `oss-spec-auditor`, a fresh pass | Read `.claude/agents/oss-spec-auditor.md` and run both of its sections on the finished plan, as a separate pass after you stop writing |
| 8 | `oss-spec-filed-auditor` | Read `.claude/agents/oss-spec-filed-auditor.md` and run it on the bodies as filed, fetched with `gh issue view` |

Where step 3 has the planner return fenced `manifest` and `body:<slug>.md` blocks, you write every body straight to its own file in the session scratchpad (the manifest with its `# title <slug>: <title>` comment lines beside it), never into your message.

Parts, clusters and one fresh planner per fold do not apply to a single-context agent.

The `## Completeness check` section of the epic still records each gap and what became of it; where the skill asks for the requested model and effort of the agents that ran, write "no independent auditor ran: the plan author audited it" instead.

## What never changes

- **Before any read-only agent is launched, fetch `origin` and fast-forward the checkout it reads (`git fetch`, then `git merge --ff-only`, never a reset or a checkout that discards work); when it cannot fast-forward, stop and tell the human; and tell the agent the commit it read.**
- Nothing is created on GitHub before step 7, and every body goes through a file and `--body-file`.
- `epic`, `lot`, `standalone` and `decision` are the only labels set unasked: an epic is `epic`, a lot of an epic `lot`, a feature small enough to be one issue `standalone`, an open decision to settle `decision`; create a missing one first with `gh label create`.
- With the maestro module on, **`maestro:go` is applied only on the human's explicit yes**, and never to an issue with no agent-ready lot.
- **Every body is compared with the latest answers**, and with the maestro module on this comes before the `maestro:go` question: every closed `decision` issue, the newest answers of the session and each unit's `updatedAt` against the last run that built it; an answer the body lacks is folded in with `issue-edit` (a held issue follows the cancel and relaunch below), re-audited, and proposed to the human first when it changes scope or blockers.
- With the maestro module on, an issue Maestro holds is never edited, and never worked around with a follow-up issue: `.github/scripts/issue-edit` refuses, and the change is a cancel and relaunch on the human's approval, with `issue-edit --relaunch` (the skill's step 9).
- A semantic repair is never applied alone: one proposal, one answer from the human.
