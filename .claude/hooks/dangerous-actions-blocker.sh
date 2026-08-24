#!/bin/bash
# PreToolUse hook — block destructive or out-of-bounds actions.
# Exit 0 = allow, exit 2 = block (stderr is shown to the agent).
#
# Register in .claude/settings.json under PreToolUse, matcher "Bash|Edit|Write".
#
# This is the belt to the Git hooks' braces: protected branches are enforced in
# `.githooks/` because Git covers every client, not just an agent session. Do not
# re-implement branch parsing here — shell syntax makes it incomplete by
# construction.
#
# Fails OPEN if jq is missing: a broken guard must not brick the session.

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // empty')
TOOL_INPUT=$(echo "$INPUT" | jq -c '.tool_input // {}')

# === BASH ===
if [[ "$TOOL_NAME" == "Bash" ]]; then
    COMMAND=$(echo "$TOOL_INPUT" | jq -r '.command // empty')

    DANGEROUS_PATTERNS=(
        "rm -rf /"
        "rm -rf ~"
        "rm -rf \$HOME"
        "dd if="
        "mkfs"
        ":(){:|:&};:"          # fork bomb
        "> /dev/sda"
        "chmod -R 777 /"
        "sudo rm"
        "DROP DATABASE"
        "DROP TABLE"
        "TRUNCATE TABLE"
        "--no-preserve-root"
        "git push --force origin main"
        "git reset --hard origin/main"
    )

    for pattern in "${DANGEROUS_PATTERNS[@]}"; do
        if [[ "$COMMAND" == *"$pattern"* ]]; then
            echo "BLOCKED: dangerous command detected: '$pattern'" >&2
            exit 2
        fi
    done

    # Publishing is outward-facing and hard to reverse — human-only.
    if echo "$COMMAND" | grep -qE "(npm|pnpm|yarn) publish|cargo publish|twine upload|gem push"; then
        echo "BLOCKED: package publication requires a human. Ask, do not run it." >&2
        exit 2
    fi

    # The hooks exist for a reason.
    if [[ "$COMMAND" =~ git[[:space:]].*(commit|push)([[:space:]]|$).*--no-verify ]]; then
        echo "BLOCKED: cannot bypass Git hooks with --no-verify (AGENTS.md pipeline step 7)." >&2
        exit 2
    fi

    # Deletion is allowed but worth a second look.
    if echo "$COMMAND" | grep -qE "(^|[[:space:]])(rm -r|rmdir|unlink)([[:space:]]|$)"; then
        echo '{"systemMessage": "Warning: file deletion detected. Verify this is intentional."}'
    fi
fi

# === EDIT / WRITE ===
if [[ "$TOOL_NAME" == "Edit" || "$TOOL_NAME" == "Write" ]]; then
    FILE_PATH=$(echo "$TOOL_INPUT" | jq -r '.file_path // empty')
    [[ -z "$FILE_PATH" ]] && exit 0

    # Secret-bearing files are read, never written, by an agent.
    PROTECTED_FILES=(
        ".env" ".env.local" ".env.production" ".env.staging" ".env.development"
        "credentials.json" "serviceAccountKey.json"
        "id_rsa" "id_ed25519" "id_ecdsa"
        ".npmrc" ".pypirc" ".netrc"
        "secrets.yml" "secrets.yaml"
    )
    FILENAME=$(basename "$FILE_PATH")
    for protected in "${PROTECTED_FILES[@]}"; do
        if [[ "$FILENAME" == "$protected" ]]; then
            echo "BLOCKED: editing '$FILENAME' is forbidden — it carries secrets." >&2
            echo "Change the example/template file instead, and ask the human to apply it." >&2
            exit 2
        fi
    done

    # Editing an applied migration rewrites history that already ran elsewhere.
    if [[ "$FILE_PATH" == *"/migrations/"* || "$FILE_PATH" == *"/migrate/"* ]]; then
        echo '{"systemMessage": "Warning: editing an existing migration. Prefer creating a new one."}'
    fi

    # Stay inside the project. Widen with ALLOWED_PATHS="/a:/b" in settings.json env.
    PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(pwd)}"
    is_allowed=false
    [[ "$FILE_PATH" == "$PROJECT_DIR"* ]] && is_allowed=true
    [[ "$FILE_PATH" == "$HOME/.claude"* ]] && is_allowed=true
    [[ "$FILE_PATH" == /tmp/* || "$FILE_PATH" == /private/tmp/* || "$FILE_PATH" == "${TMPDIR:-/tmp}"* ]] && is_allowed=true

    if [[ -n "${ALLOWED_PATHS:-}" ]]; then
        IFS=':' read -ra EXTRA_PATHS <<< "$ALLOWED_PATHS"
        for allowed_path in "${EXTRA_PATHS[@]}"; do
            [[ -n "$allowed_path" && "$FILE_PATH" == "$allowed_path"* ]] && is_allowed=true
        done
    fi

    if [[ "$is_allowed" == "false" ]]; then
        echo "BLOCKED: writing outside the project is forbidden: $FILE_PATH" >&2
        echo "Allowed: $PROJECT_DIR, ~/.claude, temp dirs${ALLOWED_PATHS:+, $ALLOWED_PATHS}" >&2
        echo "Widen with ALLOWED_PATHS in .claude/settings.json if this is legitimate." >&2
        exit 2
    fi
fi

exit 0
