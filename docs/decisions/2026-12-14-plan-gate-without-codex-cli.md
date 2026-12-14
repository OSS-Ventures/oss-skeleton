# The plan gate lets a plan through when the Codex CLI is not on the PATH

`.claude/hooks/plan-challenge-gate.sh` denied `ExitPlanMode` until a
`codex-run challenge` receipt existed. On a machine without the Codex CLI that
command cannot run, so no plan could leave plan mode, while `AGENTS.md` § Codex
already tells an agent in that position to skip the challenge and say the plan
was not challenged. The gate contradicted the rule.

## What changed

- **No `codex` on the hook's PATH**: the hook prints a reminder through
  `hookSpecificOutput.additionalContext`, with no `permissionDecision`, and exits
  0. `ExitPlanMode`'s own approval still shows. The reminder contains
  `was not challenged` and points at `AGENTS.md` § Codex.
- **`codex` on the PATH**: every leg of the gate is unchanged.
- **Both `specify` adapters** state one condition: the codex module on and
  `command -v codex` finding the CLI, otherwise the plan says it was not
  challenged.
- The suite puts a stub `codex` first on the PATH of its gate-leg cases, so it
  holds on a host without Codex; the suite's no-codex and stub-codex cases pin the absent and present sides (`bash .claude/hooks/plan-challenge-gate.test.sh`).

## Rejected

- **A `~/.codex` probe**: absence from the hook's PATH is enough.
- **An environment-variable opt-out**: a rushed agent would set it.
- **Turning the codex module off per project**: it is all-or-nothing per developer.
- The plan-challenge rule stays locked; this only stops the gate stranding a
  session that cannot obey it.

## Known limits

- **Codex outside the hook's PATH** reads as absent: the gate opens with the
  reminder. Hooks get a minimal PATH.
- **Codex present but unusable** (below `codex-run`'s version floor, or not logged
  in) still holds the gate closed; `make doctor` reports it, though its line says
  "the plan gate cannot run", which now overstates the case of no `codex` at all.
- **The reminder may not reach the agent.** Claude Code's hooks reference lists
  `additionalContext` as supported on PreToolUse and says it is placed next to the
  tool result; that page does not say it is shown when no `permissionDecision` is
  given, so this was not verified end to end. If it is dropped, the allow still
  holds and only the reminder is lost.
- **`docs/guards.md`** still summarises the gate as blocking an `ExitPlanMode`
  with no finished Codex challenge behind it; the full condition is in
  `docs/codex.md` § The plan gate.
- The widened fail-open is the cost: an `ExitPlanMode` with no challenge behind it
  now passes whenever `codex` is not on the hook's PATH.
