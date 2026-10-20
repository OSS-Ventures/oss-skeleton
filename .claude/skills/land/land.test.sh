#!/usr/bin/env bash
# Tests for the land skill's own files: SKILL.md and the Codex adapter.
# Hermetic: reads files only. Run: bash .claude/skills/land/land.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../../.." && pwd)
SKILL=$HERE/SKILL.md
ADAPTER=$ROOT/.agents/skills/land/SKILL.md
RECAP=$ROOT/.github/scripts/recap.py
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
none() { [ -z "$1" ]; }

# headings <file>: every markdown heading text, one per line.
headings() { grep -E '^#{1,6} ' "$1" | sed -E 's/^#+ +//; s/[[:space:]]+$//'; }

# unresolved <file>: the backticked repo paths that do not exist and the `<path>` § <heading>
# pointers whose heading is not in that file, one per line.
unresolved() {
    python3 -I - "$1" "$ROOT" <<'PY'
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read()
root = sys.argv[2]
def heads(path):
    out = set()
    for line in open(os.path.join(root, path), encoding="utf-8"):
        m = re.match(r"^#{1,6} +(.*?)\s*$", line)
        if m:
            out.add(m.group(1))
    return out
paths = re.findall(r"`([A-Za-z0-9_.][A-Za-z0-9_./-]*(?:/[A-Za-z0-9_.-]+|\.(?:md|py|sh|json|yml)))`", text)
for path in sorted(set(paths)):
    if not os.path.exists(os.path.join(root, path)):
        print("missing path:", path)
for path, heading in re.findall(r"`?([A-Za-z0-9_./-]+\.md)`? § ((?:[0-9]+\. )?[^.,;:)`—|\n]+)", text):
    if not os.path.exists(os.path.join(root, path)):
        print("missing file:", path)
    elif heading.strip() not in heads(path):
        print("missing heading:", path, "§", heading.strip())
PY
}

# recap_attr <expression>: an expression over recap.py's module, printed.
recap_attr() {
    python3 -I - "$RECAP" "$1" <<'PY'
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
mod = type(sys)("recap")
SourceFileLoader("recap", sys.argv[1]).exec_module(mod)
print(eval(sys.argv[2], {"m": mod}))
PY
}

echo "land: SKILL.md"
check "SKILL.md exists" test -f "$SKILL"
check "SKILL.md is at most 500 lines" test "$(wc -l <"$SKILL")" -le 500
check "SKILL.md frontmatter names the skill land" grep -qx 'name: land' "$SKILL"
check "SKILL.md and the adapter name no other project" none "$(grep -niE 'v[e]la|st[e]ero' "$SKILL" "$ADAPTER")"
check "every path and § pointer SKILL.md names resolves" none "$(unresolved "$SKILL")"
for heading in "7. Commit" "8. Push" "9. The PR" "The recap" "10. After the merge"; do
    check "SKILL.md has the heading $heading" grep -qxF "$heading" <<<"$(headings "$SKILL")"
done

echo "land: the recap labels equal recap.py's"
LABELS=$(recap_attr '"\n".join(m.PR_LABELS + m.ISSUE_LABELS + (m.LOTS_LABEL, m.HEADING, m.FALLBACK_LABEL))')
check "recap.py's labels were read" test -n "$LABELS"
while IFS= read -r label; do
    check "SKILL.md quotes the label: $label" grep -qF -- "$label" "$SKILL"
done <<<"$LABELS"
PR_EXPECT=$(recap_attr '", ".join(m.PR_LABELS)')
check "the PR label list reads in recap.py's order ($PR_EXPECT)" \
    grep -qF -- "A PR's labels are exactly** $PR_EXPECT" "$SKILL"
ISSUE_EXPECT=$(recap_attr '", ".join(m.ISSUE_LABELS)')
check "the issue label list reads in recap.py's order ($ISSUE_EXPECT)" \
    grep -qF -- "$ISSUE_EXPECT" "$SKILL"

echo "land: the Codex adapter"
check "the adapter exists" test -f "$ADAPTER"
check "the adapter refuses to run under codex-run (CODEX_RUN_ACTIVE), so a Codex run never launches itself" \
    grep -qF "Never run this skill when the environment variable \`CODEX_RUN_ACTIVE\` is set" "$ADAPTER"
check "the adapter is at most 500 lines" test "$(wc -l <"$ADAPTER")" -le 500
check "the adapter frontmatter names the skill land" grep -qx 'name: land' "$ADAPTER"
check "the adapter never mentions the Agent( tool" none "$(grep -n 'Agent(' "$ADAPTER")"
check "SKILL.md never calls Agent( either" none "$(grep -n 'Agent(' "$SKILL")"
check "every path and § pointer the adapter names resolves" none "$(unresolved "$ADAPTER")"
check "the adapter points at the Claude skill for the grammar" grep -qF '.claude/skills/land/SKILL.md' "$ADAPTER"
check "the adapter says the human merges" grep -qi 'the human merges' "$ADAPTER"

echo "land: the safety markers stay in AGENTS.md"
for id in gate-before-commit explicit-staging no-no-verify no-commit-on-main never-merge-unasked pr-body-recap-three-sections; do
    check "AGENTS.md carries the marker $id" grep -qF "<!-- rule:$id -->" "$ROOT/AGENTS.md"
done
for heading in "7. Commit" "8. Push" "9. PR" "10. Land"; do
    check "AGENTS.md keeps the heading $heading" grep -qxF "### $heading" "$ROOT/AGENTS.md"
done

echo "land: the skill restates the safety rules"
check "never merge" grep -qF 'Never merge the PR' "$SKILL"
check "never skip the hooks" grep -qF 'Never `--no-verify`' "$SKILL"
check "never git add -A" grep -qF 'never `git add -A`' "$SKILL"
check "make all before the commit" grep -qF 'Run `make all`' "$SKILL"

echo
echo "land: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
