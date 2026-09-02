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
# Fails OPEN if jq is missing: a broken guard must not brick the session. The
# hook-bypass check below also needs python3 and fails open without it.
#
# Two matchers, deliberately:
#
#   * SHELL_PATTERNS are matched against the *command position* of each
#     `&&`-separated segment, so a command that mentions one in a message or a
#     heredoc is not refused. This was a substring match, and it blocked the very
#     commit that documented it — twice in one session.
#   * SQL_PATTERNS stay substrings, because a `DROP TABLE` arrives inside a
#     client's argument or a heredoc where there is no command position to look
#     at. That is a **named gap**: a commit message mentioning `DROP TABLE` is
#     still refused, and the workaround is `git commit -F <file>`, which pipeline
#     step 7 asks for anyway.
#
# The rule behind both: a guard that fires on prose fires hardest on whoever is
# documenting the rule, and what it teaches is rewording rather than compliance.
#
# Self-test: bash .claude/hooks/dangerous-actions-blocker.test.sh

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // empty')
TOOL_INPUT=$(echo "$INPUT" | jq -c '.tool_input // {}')

# === BASH ===
if [[ "$TOOL_NAME" == "Bash" ]]; then
    COMMAND=$(echo "$TOOL_INPUT" | jq -r '.command // empty')

    # Matched at the command position of each segment — see the header.
    SHELL_PATTERNS=(
        "rm -rf /"
        "rm -rf ~"
        "rm -rf \$HOME"
        "dd if="
        "mkfs"
        ":(){:|:&};:"          # fork bomb
        "> /dev/sda"
        "chmod -R 777 /"
        "sudo rm"
        "--no-preserve-root"
        "git push --force origin main"
        "git reset --hard origin/main"
    )

    # Substrings, and a named gap: there is no command position to inspect.
    SQL_PATTERNS=(
        "DROP DATABASE"
        "DROP TABLE"
        "TRUNCATE TABLE"
    )

    for pattern in "${SQL_PATTERNS[@]}"; do
        if [[ "$COMMAND" == *"$pattern"* ]]; then
            echo "BLOCKED: dangerous command detected: '$pattern'" >&2
            exit 2
        fi
    done

    # Split on shell separators and test each segment's own text, so a pattern
    # quoted inside an argument or a heredoc body is not a match. Falls back to
    # the whole command when python3 is absent, which is the old behaviour and
    # errs toward blocking.
    if command -v python3 >/dev/null 2>&1; then
        SEGMENTS=$(printf '%s' "$COMMAND" | python3 -c '
import re, sys
cmd = sys.stdin.read()
# Drop heredoc bodies: everything after <<MARKER up to a line equal to MARKER.
cmd = re.sub(r"<<-?\s*[\x27\"]?(\w+)[\x27\"]?.*?^\s*\1\s*$", " ", cmd,
             flags=re.S | re.M)
# Drop quoted argument bodies, which is where prose lives.
cmd = re.sub(r"\x27[^\x27]*\x27|\"[^\"]*\"", " ", cmd)
for seg in re.split(r"&&|\|\||;|\||\n", cmd):
    seg = seg.strip()
    if seg:
        print(seg)
' 2>/dev/null)
    else
        SEGMENTS="$COMMAND"
    fi

    while IFS= read -r segment; do
        [ -n "$segment" ] || continue
        for pattern in "${SHELL_PATTERNS[@]}"; do
            if [[ "$segment" == *"$pattern"* ]]; then
                echo "BLOCKED: dangerous command detected: '$pattern'" >&2
                exit 2
            fi
        done
    done <<<"$SEGMENTS"

    # Publishing is outward-facing and hard to reverse — human-only.
    if echo "$COMMAND" | grep -qE "(npm|pnpm|yarn) publish|cargo publish|twine upload|gem push"; then
        echo "BLOCKED: package publication requires a human. Ask, do not run it." >&2
        exit 2
    fi

    # The hooks exist for a reason.
    #
    # Matched on tokens, not on the command string. The regex this replaced was
    # `git[[:space:]].*(commit|push).*--no-verify`, which fired on the flag name
    # appearing ANYWHERE after `git commit` — including inside a `-m` message or a
    # heredoc. So `git commit -m "explain why --no-verify is banned"` was refused,
    # and a guard that fires on prose fires hardest on whoever is documenting the
    # rule. It teaches rewording, not compliance.
    #
    # Also catches `git -c core.hooksPath=… commit`, which disables every hook
    # without using a flag at all, and which the old regex missed entirely.
    if command -v python3 >/dev/null 2>&1; then
        BYPASS=$(printf '%s' "$COMMAND" | python3 -c '
import shlex, sys
try:
    tokens = shlex.split(sys.stdin.read(), comments=False)
except ValueError:
    sys.exit(0)                      # unbalanced quotes: not ours to judge

SEPARATORS = {"&&", "||", ";", "|", "&"}
# -n means --no-verify for commit. For push it means --dry-run, so it is not here.
HOOKED = {"commit": {"--no-verify", "-n"}, "push": {"--no-verify"},
          "merge": {"--no-verify"}, "rebase": {"--no-verify"}, "am": {"--no-verify"}}

segments, current = [], []
for t in tokens:
    if t in SEPARATORS:
        segments.append(current); current = []
    else:
        current.append(t)
segments.append(current)

for seg in segments:
    i = 0
    while i < len(seg) and (seg[i] == "env" or ("=" in seg[i] and not seg[i].startswith("-"))):
        i += 1
    if i >= len(seg) or seg[i].rsplit("/", 1)[-1] != "git":
        continue
    rest = seg[i + 1:]
    for j, t in enumerate(rest):
        low = t.lower()
        if low.startswith("-ccore.hookspath=") or (
            t == "-c" and j + 1 < len(rest) and rest[j + 1].lower().startswith("core.hookspath=")
        ):
            print("git -c core.hooksPath=… disables every Git hook"); sys.exit(0)
    sub = next((t for t in rest if not t.startswith("-")), None)
    if sub not in HOOKED:
        continue
    for t in rest:
        if t in HOOKED[sub]:
            print("git %s %s skips the Git hooks" % (sub, t)); sys.exit(0)
        if ("-n" in HOOKED[sub] and len(t) > 1 and t[0] == "-"
                and not t.startswith("--") and "n" in t[1:] and t[1:].isalpha()):
            print("git %s %s bundles -n, which skips the Git hooks" % (sub, t)); sys.exit(0)
' 2>/dev/null)
        if [ -n "$BYPASS" ]; then
            echo "BLOCKED: $BYPASS (AGENTS.md pipeline step 7)." >&2
            echo "The hooks are the point. If one is wrong, fix the hook." >&2
            exit 2
        fi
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
