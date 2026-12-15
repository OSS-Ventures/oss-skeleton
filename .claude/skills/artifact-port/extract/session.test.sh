#!/usr/bin/env bash
# session.mjs without a browser: harvest and visibleEffects driven with a fake page, to prove a failed
# evaluate marks the render unchecked (rec.readiness.unchecked), as every other failed evaluate does.
# Needs node only. Run: bash .claude/skills/artifact-port/extract/session.test.sh [session.mjs to test]
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SESSION="${1:-$DIR/session.mjs}"
PASS=0; FAIL=0
command -v node >/dev/null 2>&1 || { echo "session.test: needs node"; exit 1; }

# probe <name> <evaluate result: resolve|reject> <function: harvest|visibleEffects>: prints the unchecked flag.
probe() {
  node --input-type=module - "$SESSION" "$2" "$3" <<'JS'
import { pathToFileURL } from "node:url";
const [, , file, mode, fn] = process.argv;
const { createSession } = await import(pathToFileURL(file).href);
const s = createSession({
  browser: {},
  opts: { settleDeadline: 1000 },
  snapshot: { entryKey: "/index.html", files: new Map() },
});
const page = { evaluate: () => (mode === "reject" ? Promise.reject(new Error("page closed")) : Promise.resolve(fn === "harvest" ? [] : 0)) };
await s[fn](page);
console.log(s.rec.readiness.unchecked);
JS
}
expect() {  # <label> <want> <evaluate> <function>
  local got; got=$(probe x "$3" "$4" 2>&1 | tail -1)
  if [ "$got" = "$2" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1 (want $2, got $got)" >&2; fi
}

expect "harvest: a failed evaluate marks the render unchecked" true reject harvest
expect "visibleEffects: a failed evaluate marks the render unchecked" true reject visibleEffects
expect "harvest: an evaluate that resolves leaves it checked (must remain allowed)" false resolve harvest
expect "visibleEffects: an evaluate that resolves leaves it checked (must remain allowed)" false resolve visibleEffects

echo "session.test.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
