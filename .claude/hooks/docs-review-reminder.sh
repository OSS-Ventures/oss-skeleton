#!/bin/bash
# PreToolUse hook — when a review sub-agent is spawned, remind (non-blocking)
# that docs are updated *before* review, not after. Always exits 0.
#
# Pipeline step 4 comes before step 5; by the time a reviewer is running, the
# docs should already match the change, so the reviewer reads them too.
#
# Register in .claude/settings.json under PreToolUse, matcher "Task|Agent".
# The script itself filters to review spawns.

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

TYPE=$(echo "$INPUT" | jq -r '.tool_input.subagent_type // empty')
DESC=$(echo "$INPUT" | jq -r '.tool_input.description // empty')
PROMPT=$(echo "$INPUT" | jq -r '.tool_input.prompt // empty')

if ! echo "$TYPE $DESC $PROMPT" | grep -qiE 'code-review|code review|reviewer'; then
    exit 0
fi

jq -n '{
  systemMessage: "Docs check: confirm AGENTS.md / docs/** already reflect any changed convention or behavior before reviewing.",
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    additionalContext: "Pipeline step 4 precedes step 5: docs are updated before code review and commit. Include any affected AGENTS.md or docs/** files in the set this review covers."
  }
}'
exit 0
