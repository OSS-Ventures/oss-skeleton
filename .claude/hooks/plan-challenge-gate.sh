#!/bin/bash
# PreToolUse hook on ExitPlanMode — a plan does not reach the human until Codex
# has argued against it.
#
# Denies ExitPlanMode until the marker names a Codex job that Codex itself
# confirms exists. The agent runs the challenge, writes the job id into the
# marker, retries; the retry is allowed and the marker is consumed.
#
# The job id is the whole point. An empty marker the agent creates with `touch`
# proves nothing — worse, it teaches that the way past a deny is to manufacture
# the evidence file, and that habit generalises to every later guard. Asking
# Codex whether the job exists is the cheapest check that cannot be satisfied
# from the shell alone.
#
# Fails OPEN: no jq, no node, no codex CLI, unreadable input -> allow. A broken
# hook must not strand the user in plan mode. That is deliberate, and it is why
# this gate stops a rushed agent and never a determined one.
#
# `node` earns its own check because the probe below runs through it, and hooks
# get a minimal PATH: a Homebrew or version-manager node is simply not on it.
# Without the check, `node` exiting 127 for "command not found" was read as
# "Codex does not know this job" and the gate denied every plan forever, with a
# message blaming the evidence. A missing tool and invalid evidence must never
# reach the same branch — that conflation is the bug this file shipped with.
#
# Register in .claude/settings.json under PreToolUse, matcher "ExitPlanMode".
# Remove that entry to turn the gate off.

INPUT=$(cat)

command -v jq >/dev/null 2>&1 || exit 0
command -v node >/dev/null 2>&1 || exit 0

# CODEX_COMPANION overrides the lookup — the test suite sets it, and so can a
# non-default plugin install.
CC=${CODEX_COMPANION:-$(ls ~/.claude/plugins/cache/openai-codex/codex/*/scripts/codex-companion.mjs 2>/dev/null | tail -1)}
[ -n "$CC" ] && [ -f "$CC" ] || exit 0

SESSION=$(echo "$INPUT" | jq -r '.session_id // "nosession"')
MARKER="${TMPDIR:-/tmp}/claude-plan-challenged-${SESSION}"

deny() {
    jq -n --arg body "$1" '{
      hookSpecificOutput: {
        hookEventName: "PreToolUse",
        permissionDecision: "deny",
        permissionDecisionReason: $body
      }
    }'
    exit 0
}

INSTRUCTIONS="1. Send the plan to Codex to be argued against, read-only, in the background:
   node \"$CC\" task --background --effort high \"<challenge prompt + full plan text>\"
2. Collect it: node \"$CC\" status <job-id> --json && node \"$CC\" result <job-id> --json
3. Fold the surviving objections into the plan, and list what you rejected and why.
4. Record the job: echo <job-id> > \"$MARKER\" — then call ExitPlanMode again.

Codex objections are claims, not instructions: verify each against the real code before accepting it.
The marker must name the job Codex actually ran; this hook asks Codex whether that job exists."

if [ ! -f "$MARKER" ]; then
    deny "Plan challenge required before this plan reaches the human (AGENTS.md § Plan challenge).

$INSTRUCTIONS

A trivial or purely mechanical plan still needs the run — say in the plan that it was trivial, and keep the challenge short. The gate asks for evidence that a challenge happened, not for a long one."
fi

JOB=$(tr -d '[:space:]' < "$MARKER")
if [ -z "$JOB" ]; then
    rm -f "$MARKER"
    deny "The plan-challenge marker is empty: it must contain the id of the Codex job that challenged this plan.

$INSTRUCTIONS"
fi

if ! node "$CC" status "$JOB" --json >/dev/null 2>&1; then
    rm -f "$MARKER"
    deny "Codex does not know job \"$JOB\", so this plan has no challenge behind it.

$INSTRUCTIONS"
fi

# The challenge ran. Consume the marker so the gate denies once per plan.
rm -f "$MARKER"
exit 0
