#!/bin/bash
# PostToolUse hook — format the file that was just written.
#
# Register in .claude/settings.json under PostToolUse, matcher "Write|Edit".
#
# Every formatter is resolved with `command -v` and skipped when absent, so this
# is a no-op in a project that does not use it. Point the entries at the repo's
# own tooling once the stack is chosen — a globally-installed formatter can
# disagree with the version the repo pins and produce diff churn.

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

FILE=$(echo "$INPUT" | jq -r '.tool_input.file_path // .tool_input.path // empty')
[[ -z "$FILE" || "$FILE" == "null" || ! -f "$FILE" ]] && exit 0

case "${FILE##*.}" in
    js|jsx|ts|tsx|mjs|cjs|css|scss|html|md|yml|yaml)
        if command -v prettier >/dev/null 2>&1; then
            prettier --write "$FILE" >/dev/null 2>&1
        fi
        ;;
    json)
        if command -v jq >/dev/null 2>&1; then
            TMP=$(mktemp)
            jq . "$FILE" > "$TMP" 2>/dev/null && mv "$TMP" "$FILE" || rm -f "$TMP"
        fi
        ;;
    py)
        command -v ruff  >/dev/null 2>&1 && ruff format "$FILE" >/dev/null 2>&1 && exit 0
        command -v black >/dev/null 2>&1 && black "$FILE" >/dev/null 2>&1
        ;;
    go)
        command -v gofmt >/dev/null 2>&1 && gofmt -w "$FILE" >/dev/null 2>&1
        ;;
    rs)
        command -v rustfmt >/dev/null 2>&1 && rustfmt "$FILE" >/dev/null 2>&1
        ;;
    sh|bash)
        command -v shfmt >/dev/null 2>&1 && shfmt -w "$FILE" >/dev/null 2>&1
        ;;
    php)
        command -v php-cs-fixer >/dev/null 2>&1 && php-cs-fixer fix "$FILE" >/dev/null 2>&1
        ;;
    swift)
        command -v swift-format >/dev/null 2>&1 && swift-format -i "$FILE" >/dev/null 2>&1
        ;;
esac

exit 0
