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

echo "land: the draft, then ready once"
check "SKILL.md has the heading Ready for review" grep -qxF "Ready for review" <<<"$(headings "$SKILL")"
check "SKILL.md quotes gh pr create --draft" grep -qF 'gh pr create --draft' "$SKILL"
check "SKILL.md waits for the draft-era run of the last push before it marks ready" \
    grep -qF 'gh run list --workflow' "$SKILL"
check "SKILL.md counts only the runs of this head" grep -qF -- '--commit "$(git rev-parse HEAD)"' "$SKILL"
check "SKILL.md always adds gate.yml to the list" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "always add \`.github/workflows/gate.yml\` even when the list omits it"' _ "$SKILL"
check "SKILL.md falls back to gate.yml alone when the helper cannot decide" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "If the helper exits 2 it could not decide"' _ "$SKILL"
check "SKILL.md passes the pull request's base branch to the helper" grep -qF 'baseRefName' "$SKILL"
check "SKILL.md names what the wait does not cover" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "Not covered by this wait"' _ "$SKILL"
check "SKILL.md waits for every workflow pr-workflows lists" grep -qF '.github/scripts/pr-workflows' "$SKILL"
check "the adapter waits for every workflow pr-workflows lists" grep -qF '.github/scripts/pr-workflows' "$ADAPTER"
check "the adapter still waits with gh run list --workflow" grep -qF 'gh run list --workflow' "$ADAPTER"
check "the adapter counts only the runs of this head" grep -qF -- '--commit "$(git rev-parse HEAD)"' "$ADAPTER"
check "the adapter always adds gate.yml to the list" grep -qF 'always add `.github/workflows/gate.yml`' "$ADAPTER"
check "the adapter falls back to gate.yml alone when the helper cannot decide" grep -qF 'exit 2 means it could not decide' "$ADAPTER"
check "the adapter names what the wait does not cover" grep -qF 'stays exposed' "$ADAPTER"
check "SKILL.md names pull_request_target as covered, not skipped" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "\`pull_request_target\`"' _ "$SKILL"
check "the adapter passes the pull request's base branch to the helper" grep -qF 'baseRefName' "$ADAPTER"
check "the pr-workflows helper exists and is executable" test -x "$ROOT/.github/scripts/pr-workflows"
check "SKILL.md says a listed workflow with no run stops the ready" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "stop and report which file has none"' _ "$SKILL"
POST_LINE=$(grep -nF -m 1 'gate-attest post' "$SKILL" | cut -d: -f1)
READY_LINE=$(grep -nF -m 1 'gh pr ready' "$SKILL" | cut -d: -f1)
check "gate-attest post appears in SKILL.md" test -n "$POST_LINE"
check "gate-attest post comes before gh pr ready, by line order" \
    bash -c '[ -n "$1" ] && [ -n "$2" ] && [ "$1" -lt "$2" ]' _ "$POST_LINE" "$READY_LINE"
check "SKILL.md says exit 1 of gate-attest post is not an error" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "CI runs everything"' _ "$SKILL"
check "SKILL.md says ready is never undone" grep -qF 'never undone' "$SKILL"
check "SKILL.md carries the chore rule" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "rides with the next pull request, or with one batch pull request a day, never a pull request of its own"' _ "$SKILL"
check "the adapter carries --draft" grep -qF -- '--draft' "$ADAPTER"
check "the adapter carries gate-attest post" grep -qF 'gate-attest post' "$ADAPTER"
check "the adapter carries gh pr ready" grep -qF 'gh pr ready' "$ADAPTER"

echo "land: the tags-only mode"
GATE=$ROOT/.github/scripts/local-gate
# The codes of local-gate's header table, the one owner of them.
CODES=$(sed -n '/^# This is the one owner of the codes:/,/^# In the mode PARALLEL/p' "$GATE" | sed -nE 's/^#   ([a-z][a-z-]+) {2,}.*/\1/p' | grep -vx code)
check "local-gate's header codes were read" test -n "$CODES"
check "SKILL.md names release_tags.skip_pull_requests" grep -qF 'release_tags.skip_pull_requests' "$SKILL"
while IFS= read -r code; do
    check "SKILL.md names the code $code" grep -qF "\`$code\`" "$SKILL"
done <<<"$CODES"
check "SKILL.md quotes gh workflow run gate-on-demand.yml --ref" grep -qF 'gh workflow run gate-on-demand.yml --ref' "$SKILL"
check "the adapter quotes gh workflow run gate-on-demand.yml --ref" grep -qF 'gh workflow run gate-on-demand.yml --ref' "$ADAPTER"
check "SKILL.md says that in the mode it never adds gate.yml" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "never add \`.github/workflows/gate.yml\`"' _ "$SKILL"
check "SKILL.md never dispatches the on-demand run itself" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "never dispatch it yourself"' _ "$SKILL"

echo "land: the safety markers stay in AGENTS.md"
for id in gate-before-ready explicit-staging no-no-verify no-commit-on-main never-merge-unasked pr-body-recap-three-sections; do
    check "AGENTS.md carries the marker $id" grep -qF "<!-- rule:$id -->" "$ROOT/AGENTS.md"
done
for heading in "7. Commit" "8. Push" "9. PR" "10. Land"; do
    check "AGENTS.md keeps the heading $heading" grep -qxF "### $heading" "$ROOT/AGENTS.md"
done

echo "land: the skill restates the safety rules"
check "never merge" grep -qF 'Never merge the PR' "$SKILL"
check "never skip the hooks" grep -qF 'Never `--no-verify`' "$SKILL"
check "never git add -A" grep -qF 'never `git add -A`' "$SKILL"
check "a commit runs no make all" grep -qF 'A commit runs no `make all`' "$SKILL"
check "the old gate-before-commit marker is gone from AGENTS.md (must remain refused)" \
    bash -c '! grep -qF "<!-- rule:gate-before-commit -->" "$1"' _ "$ROOT/AGENTS.md"
check "the old on-the-tree-you-commit wording is gone from SKILL.md (must remain refused)" \
    bash -c '! grep -qF "on the tree you are about to commit" "$1"' _ "$SKILL"
check "the ready sequence is in order, by the line of each label" \
    bash -c 'p=0; for l in "**Push the final draft" "**Ask whether a local gate is worth it" "**Wait for the draft-era run" "**Check it is still the pull request.s head" "**Post the local gate.s verdict" "**Mark it ready"; do n=$(grep -n -m1 -e "$l" "$1" | cut -d: -f1); [ -n "$n" ] && [ "$n" -gt "$p" ] || exit 1; p=$n; done' _ "$SKILL"
check "SKILL.md says never to post after a skip or a held lock" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "Never post after a skip, a held lock"' _ "$SKILL"
check "SKILL.md checks the head with headRefOid" grep -qF 'headRefOid' "$SKILL"
check "SKILL.md resolves the base once, 40-hex, fetched, carried as a value, and stops on failure" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "git fetch origin \"\$BASE_OID\"" && tr "\n" " " < "$1" | grep -qF "on any failure stop and quote the line" && tr "\n" " " < "$1" | grep -qF "the pull request takes the on-demand run"' _ "$SKILL"
check "each of check, run and post carries the base as a prefix on its own command line (both copies)" \
    bash -c 'for f in "$@"; do tr "\n" " " < "$f" | grep -qF "SKELETON_FLAKE_BASE=<oid> bash .github/scripts/local-gate check" && tr "\n" " " < "$f" | grep -qF "SKELETON_FLAKE_BASE=<oid> bash .github/scripts/gate-attest post <sha>" || exit 1; done' _ "$SKILL" "$ADAPTER"
check "the adapter shows the same resolve command as SKILL.md" \
    bash -c 'tr "\n" " " < "$1" | grep -qF "BASE_OID=\$(gh pr view --json baseRefOid --jq .baseRefOid) && [[ \$BASE_OID =~ ^[0-9a-f]{40}\$ ]] && git fetch origin \"\$BASE_OID\""' _ "$ADAPTER"
check "the adapter carries local-gate run" grep -qF 'local-gate run' "$ADAPTER"
check "the adapter carries headRefOid" grep -qF 'headRefOid' "$ADAPTER"
check "the adapter has no on-the-tree-you-commit wording (must remain refused)" \
    bash -c '! grep -qF "on the tree you are about to commit" "$1"' _ "$ADAPTER"

echo
echo "land: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
