#!/bin/bash
# Self-check for .github/agent-gate-units. Run: bash .github/agent-gate-units.test.sh
set -uo pipefail
SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-gate-units"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
cd "$TMP" || exit 1
touch lint types
pass=0
fail=0
ok()  { echo "  ok   $1"; pass=$((pass + 1)); }
nok() { echo "  FAIL $1"; fail=$((fail + 1)); }

# units <stdin> <want, or REFUSED>
units() {
  local got rc
  got=$(printf '%s' "$1" | bash "$SCRIPT" 2>"$TMP/err"); rc=$?
  if [ "$2" = REFUSED ]; then
    if [ "$rc" -ne 0 ] && [ -z "$got" ] && grep -q 'refused:' "$TMP/err"; then ok "refuses $(printf '%q' "$1")"
    else nok "refuses $(printf '%q' "$1") (rc $rc, got $got)"; fi
  elif [ "$rc" -eq 0 ] && [ "$got" = "$2" ]; then ok "$(printf '%q' "$1") → $2"
  else nok "$(printf '%q' "$1") → $2 (rc $rc, got $got)"; fi
}

echo "agent-gate-units"
units $'harness-linux\nlint\ntypes\ncoverage\niac\n' '["harness","harness-linux","lint","types","coverage","iac"]'
units $'\n' REFUSED
units '' REFUSED
units $'harness\n' '["harness"]'
units $'lint\nharness\nlint\nbuild.web_2\n' '["harness","lint","build.web_2"]'
units 'lint types' '["harness","lint","types"]'
units $'lint\n-x\n' REFUSED
units $'lint\n*\n' REFUSED
units $'web/lint\n' REFUSED
units $'a;b\n' REFUSED
units $'a"b\n' REFUSED
units $'.hidden\n' REFUSED
echo "agent-gate-units: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
