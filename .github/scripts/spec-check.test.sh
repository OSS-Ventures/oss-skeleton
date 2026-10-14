#!/usr/bin/env bash
# Tests for .github/scripts/spec-check: the filing audit, run on issues already filed.
# Hermetic: a fake gh answers from fixture files, and a throwaway git repo stands in for HEAD.
# Run: bash .github/scripts/spec-check.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
CHECK=${CHECK:-$HERE/spec-check}
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
eq() { [ "$1" = "$2" ]; }
has() { printf '%s' "$OUT" | grep -q -- "$1"; }

REPO=$TMP/repo; FIX=$TMP/fix; BIN=$TMP/bin
mkdir -p "$FIX" "$BIN"
cat > "$BIN/gh" <<'GH'
#!/usr/bin/env bash
# Fake gh: `issue view N` prints $FIX/N.md as JSON, `repo view` prints a slug; $FIX/fail makes it fail.
[ -e "$FIX/fail" ] && { echo "gh: boom" >&2; exit 1; }
case "$1 $2" in
  "repo view") echo "acme/widgets" ;;
  "issue view") [ -f "$FIX/$3.md" ] || { echo "gh: no issue $3" >&2; exit 1; }
    python3 -c 'import json,sys; print(json.dumps({"number": int(sys.argv[1]), "title": "t", "body": open(sys.argv[2]).read()}))' "$3" "$FIX/$3.md" ;;
  *) exit 1 ;;
esac
GH
chmod +x "$BIN/gh"

rm -rf "$REPO"; mkdir -p "$REPO/.github" "$REPO/src"
: > "$REPO/.github/agent-integrator-paths"
printf 'depends_on\n' > "$REPO/src/a.py"; printf 'x\n' > "$REPO/src/b.py"
git -C "$REPO" init -q
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -q -m base

lot() {  # <n> <owns> <seams>
    printf '## Brief\n\n### Owns\n- %s\n\n### Reads\n\n### Creates\n\n### Seams\n%s\n' "$2" "$3" > "$FIX/$1.md"
}
epic() {  # <n> <completeness: yes|no>
    { printf '## Plan\n\n## Tasks\n- [ ] #11 first\n- [ ] #12 second\n\n'
      [ "$2" = yes ] && printf '## Completeness check\n\nEvery ask maps to a lot.\n'; } > "$FIX/$1.md"
}
run() { OUT=$(cd "$REPO" && PATH="$BIN:$PATH" FIX=$FIX "$CHECK" "$@" 2>&1); RC=$?; }

echo "spec-check: epics"
rm -f "$FIX"/*.md; lot 11 'src/a.py' ''; lot 12 'src/b.py' ''; epic 10 yes
run 10
check "a sound epic passes" eq "$RC" 0
check "…and reports its lots" has "#10: no refusal (2 lot(s))"
epic 10 no; run 10
check "an epic without a Completeness check is refused" eq "$RC" 1
check "…naming the section" has "Completeness check"
epic 10 yes; lot 12 'src/b.py' '- exists: `nope` in `src/b.py`'; run 10
check "a lot whose seam symbol HEAD lacks is refused" eq "$RC" 1
check "…with that lot's issue number on the line" has "#12:"
lot 12 'src/a.py' ''; run 10
check "two lots owning one file are refused" eq "$RC" 1

echo "spec-check: single issue"
rm -f "$FIX"/*.md; lot 20 'src/missing.py' ''; run 20
check "a missing owned path is refused" eq "$RC" 1
lot 20 'src/a.py' ''; run 20
check "the same issue fixed passes" eq "$RC" 0
check "…as one lot" has "#20: no refusal (1 lot(s))"

echo "spec-check: errors"
run
check "no argument is a usage error" eq "$RC" 2
run abc
check "a non-numeric argument is a usage error" eq "$RC" 2
touch "$FIX/fail"; run 20
check "a failing gh is an error, not a refusal" eq "$RC" 2

echo "spec-check: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
