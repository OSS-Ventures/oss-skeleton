#!/bin/bash
# Self-check for .skeleton/settings-merge. Run: bash .skeleton/settings-merge.test.sh
#
# Hermetic: every input is written under mktemp from the heredocs below; the
# one exception is the last block, which reads the real .claude/settings.json
# and only ever checks it against itself.
#
# "Unchanged" means byte-equal to the project file normalised to the helper's
# one output format: json.dumps(obj, indent=2, ensure_ascii=False) plus a
# trailing newline — NORMALISE below. The real settings file is already in that
# format, so it must come back byte-for-byte as it is on disk.
#
# Each refusal is beside the nearest input that must keep being accepted.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MERGE=$ROOT/.skeleton/settings-merge
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

# run [args…] — stdout in $TMP/out, stderr in $TMP/err, status in $rc.
run() { "$MERGE" "$@" >"$TMP/out" 2>"$TMP/err"; rc=$?; }

# py <python expression over m (the merged JSON in $TMP/out)> — true/false.
py() { python3 -c "import json,sys; m=json.load(open('$TMP/out')); sys.exit(0 if ($1) else 1)"; }

NORMALISE='import json,sys; sys.stdout.write(json.dumps(json.load(open(sys.argv[1])), indent=2, ensure_ascii=False) + "\n")'

echo "skeleton settings-merge"

check "the helper exists and is executable" '[ -x "$MERGE" ]'

# --- fixtures ----------------------------------------------------------------
# The skeleton: two allow, two deny, three PreToolUse registrations.
cat >"$TMP/skel.json" <<'EOF'
{
  "permissions": {
    "allow": ["Bash(git status:*)", "Bash(git diff:*)"],
    "deny": ["Read(//**/*.pem)", "Read(//**/.ssh/**)"]
  },
  "hooks": {
    "PreToolUse": [
      {"matcher": "Bash|Edit|Write", "hooks": [{"type": "command", "command": "blocker.sh"}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 -I secret-dump.py"}]},
      {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh", "timeout": 30}]}
    ]
  }
}
EOF

# A project already carrying everything — and its own extras on every axis.
cat >"$TMP/full.json" <<'EOF'
{
  "zeta": {"unknown": [1, 2.5, null, true, "é"]},
  "env": {"ALLOWED_PATHS": "/srv/a:/srv/b"},
  "permissions": {
    "deny": ["Read(//**/own-secret)", "Read(//**/.ssh/**)", "Read(//**/*.pem)"],
    "ask": ["Bash(npm publish:*)"],
    "allow": ["Bash(pnpm test:*)", "Bash(git diff:*)", "Bash(git status:*)"],
    "defaultMode": "default"
  },
  "hooks": {
    "PostToolUse": [{"matcher": "Edit", "hooks": [{"type": "command", "command": "fmt.sh"}]}],
    "PreToolUse": [
      {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "own-bash-hook.sh"},
                                    {"type": "command", "command": "python3 -I secret-dump.py"}]},
      {"matcher": "Bash|Edit|Write", "hooks": [{"type": "command", "command": "blocker.sh"}]}
    ]
  }
}
EOF

# A project with extras and nothing of the skeleton's but one allow entry.
cat >"$TMP/sparse.json" <<'EOF'
{
  "env": {"FOO": "bar"},
  "permissions": {
    "allow": ["Bash(pnpm test:*)", "Bash(git diff:*)"],
    "deny": ["Read(//**/own-secret)"],
    "ask": ["Bash(npm publish:*)"]
  },
  "hooks": {
    "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "own-bash-hook.sh"}]}],
    "Stop": [{"hooks": [{"type": "command", "command": "stop.sh"}]}]
  },
  "unknownTopLevel": {"kept": true}
}
EOF

# --- usage -------------------------------------------------------------------
run "$TMP/skel.json"
check "one argument is a usage error (exit 2)" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ]'
run --frobnicate "$TMP/skel.json" "$TMP/full.json"
check "an unknown option is a usage error (exit 2)" '[ "$rc" -eq 2 ]'
run "$TMP/skel.json" "$TMP/full.json"
check "two arguments merge (exit 0) — the allowed case for both" '[ "$rc" -eq 0 ]'
run "$TMP/skel.json" "$TMP/nope.json"
check "a missing project file is refused (exit 2)" '[ "$rc" -eq 2 ] && grep -q nope.json "$TMP/err"'

# --- nothing missing: unchanged ---------------------------------------------
run "$TMP/skel.json" "$TMP/full.json"
python3 -c "$NORMALISE" "$TMP/full.json" >"$TMP/full.norm"
check "a project missing nothing comes back byte-equal to its normalised form" \
    'cmp -s "$TMP/out" "$TMP/full.norm"'
check "the output ends in exactly one newline" \
    'python3 -c "import sys; b=open(sys.argv[1],\"rb\").read(); sys.exit(0 if b.endswith(b\"}\n\") else 1)" "$TMP/out"'
check "the output is indented by two spaces" 'sed -n 2p "$TMP/out" | grep -q "^  \"zeta\""'
check "non-ASCII text stays literal, not escaped" 'grep -q "é" "$TMP/out"'
run --check "$TMP/skel.json" "$TMP/full.json"
check "--check passes a project missing nothing (exit 0)" '[ "$rc" -eq 0 ]'
check "a misordered matcher list (ExitPlanMode first) still counts as present" '[ "$rc" -eq 0 ]'

# --- extras kept, missing entries gained ------------------------------------
before=$(cksum <"$TMP/sparse.json")
run "$TMP/skel.json" "$TMP/sparse.json"
check "merging a sparse project succeeds" '[ "$rc" -eq 0 ]'
check "the input file is not modified" '[ "$(cksum <"$TMP/sparse.json")" = "$before" ]'
check "the project's top-level key order is kept" \
    'py "list(m) == [\"env\", \"permissions\", \"hooks\", \"unknownTopLevel\"]"'
check "env and unknown top-level keys are kept by value" \
    'py "m[\"env\"] == {\"FOO\": \"bar\"} and m[\"unknownTopLevel\"] == {\"kept\": True}"'
check "permissions.ask is kept" 'py "m[\"permissions\"][\"ask\"] == [\"Bash(npm publish:*)\"]"'
check "allow keeps the project's entries first, in order, and appends only what is missing" \
    'py "m[\"permissions\"][\"allow\"] == [\"Bash(pnpm test:*)\", \"Bash(git diff:*)\", \"Bash(git status:*)\"]"'
check "deny keeps the project's entry and appends the skeleton's in its order" \
    'py "m[\"permissions\"][\"deny\"] == [\"Read(//**/own-secret)\", \"Read(//**/*.pem)\", \"Read(//**/.ssh/**)\"]"'
check "an unrelated event's registration (Stop) is kept" \
    'py "m[\"hooks\"][\"Stop\"] == [{\"hooks\": [{\"type\": \"command\", \"command\": \"stop.sh\"}]}]"'
check "a missing hook command joins the existing registration with the same matcher" \
    'py "m[\"hooks\"][\"PreToolUse\"][0] == {\"matcher\": \"Bash\", \"hooks\": [{\"type\": \"command\", \"command\": \"own-bash-hook.sh\"}, {\"type\": \"command\", \"command\": \"python3 -I secret-dump.py\"}]}"'
check "missing registrations are appended whole, in the skeleton's order, extra fields included" \
    'py "[r[\"matcher\"] for r in m[\"hooks\"][\"PreToolUse\"]] == [\"Bash\", \"Bash|Edit|Write\", \"ExitPlanMode\"] and m[\"hooks\"][\"PreToolUse\"][2][\"hooks\"][0].get(\"timeout\") == 30"'
cp "$TMP/out" "$TMP/sparse.merged"
run --check "$TMP/skel.json" "$TMP/sparse.merged"
check "the merged project passes --check" '[ "$rc" -eq 0 ]'

run --check "$TMP/skel.json" "$TMP/sparse.json"
check "--check fails the sparse project (exit 1)" '[ "$rc" -eq 1 ]'
check "--check lists the missing allow entry" 'grep -qF "permissions.allow: Bash(git status:*)" "$TMP/out"'
check "--check lists each missing deny entry" \
    'grep -qF "permissions.deny: Read(//**/*.pem)" "$TMP/out" && grep -qF "permissions.deny: Read(//**/.ssh/**)" "$TMP/out"'
check "--check lists a missing hook by event, matcher and command" \
    'grep -qF "hooks.PreToolUse [ExitPlanMode]: plan-gate.sh" "$TMP/out"'
check "--check does not list what is present" '! grep -qF "git diff" "$TMP/out"'
check "--check lists exactly the six missing entries" '[ "$(wc -l <"$TMP/out" | tr -d " ")" -eq 6 ]'

# --- idempotence -------------------------------------------------------------
run "$TMP/skel.json" "$TMP/sparse.merged"
check "merging an already-merged project changes nothing" 'cmp -s "$TMP/out" "$TMP/sparse.merged"'

# --- empty project -----------------------------------------------------------
printf '{}\n' >"$TMP/empty.json"
run "$TMP/skel.json" "$TMP/empty.json"
check "an empty project gains permissions then hooks, in the skeleton's key order" \
    'py "list(m) == [\"permissions\", \"hooks\"] and list(m[\"permissions\"]) == [\"allow\", \"deny\"]"'
cp "$TMP/out" "$TMP/empty.merged"
run "$TMP/skel.json" "$TMP/empty.merged"
check "an empty project's merge is idempotent" 'cmp -s "$TMP/out" "$TMP/empty.merged"'

# --- misnesting counts as missing -------------------------------------------
cat >"$TMP/misnested.json" <<'EOF'
{
  "permissions": {"allow": ["Bash(git status:*)", "Bash(git diff:*)"],
                  "deny": ["Read(//**/*.pem)", "Read(//**/.ssh/**)"]},
  "hooks": {
    "PostToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 -I secret-dump.py"}]}],
    "PreToolUse": [
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "blocker.sh"}]},
      {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}]}
    ]
  }
}
EOF
run --check "$TMP/skel.json" "$TMP/misnested.json"
check "a hook under the wrong event is reported missing" \
    '[ "$rc" -eq 1 ] && grep -qF "hooks.PreToolUse [Bash]: python3 -I secret-dump.py" "$TMP/out"'
check "a hook under a different matcher is reported missing" \
    'grep -qF "hooks.PreToolUse [Bash|Edit|Write]: blocker.sh" "$TMP/out"'
check "a correctly nested hook beside them is not reported" '! grep -qF "plan-gate.sh" "$TMP/out"'
run "$TMP/skel.json" "$TMP/misnested.json"
check "merge adds the misnested hook under the right event and matcher" \
    'py "[\"python3 -I secret-dump.py\" in [h[\"command\"] for h in r[\"hooks\"]] for r in m[\"hooks\"][\"PreToolUse\"] if r[\"matcher\"] == \"Bash\"] == [True]"'
check "merge keeps the misnested copy where the project put it" \
    'py "m[\"hooks\"][\"PostToolUse\"][0][\"hooks\"][0][\"command\"] == \"python3 -I secret-dump.py\""'
check "merge adds a registration for the different matcher rather than editing the project's" \
    'py "m[\"hooks\"][\"PreToolUse\"][0] == {\"matcher\": \"Bash\", \"hooks\": [{\"type\": \"command\", \"command\": \"blocker.sh\"}, {\"type\": \"command\", \"command\": \"python3 -I secret-dump.py\"}]} and m[\"hooks\"][\"PreToolUse\"][2][\"matcher\"] == \"Bash|Edit|Write\""'

# A matcher absent and a matcher present are different registrations.
cat >"$TMP/nomatcher.json" <<'EOF'
{"permissions": {"allow": ["Bash(git status:*)", "Bash(git diff:*)"], "deny": ["Read(//**/*.pem)", "Read(//**/.ssh/**)"]},
 "hooks": {"PreToolUse": [
   {"hooks": [{"type": "command", "command": "blocker.sh"}]},
   {"matcher": "Bash", "hooks": [{"type": "command", "command": "python3 -I secret-dump.py"}]},
   {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}]}]}}
EOF
run --check "$TMP/skel.json" "$TMP/nomatcher.json"
check "a hook in a registration with no matcher does not satisfy one with a matcher" \
    '[ "$rc" -eq 1 ] && grep -qF "[Bash|Edit|Write]: blocker.sh" "$TMP/out"'

# --- refusals, each beside an accepted input --------------------------------
refuse() { # refuse <label> <file content> [skeleton|project]
    printf '%s' "$2" >"$TMP/bad.json"
    if [ "${3:-project}" = skeleton ]; then run "$TMP/bad.json" "$TMP/full.json"; else run "$TMP/skel.json" "$TMP/bad.json"; fi
    check "$1 is refused (exit 2, with a message)" '[ "$rc" -eq 2 ] && [ -s "$TMP/err" ] && [ ! -s "$TMP/out" ]'
    if [ "${3:-project}" = skeleton ]; then run --check "$TMP/bad.json" "$TMP/full.json"; else run --check "$TMP/skel.json" "$TMP/bad.json"; fi
    check "$1 is refused by --check too (exit 2)" '[ "$rc" -eq 2 ]'
}
accept() { # accept <label> <file content>
    printf '%s' "$2" >"$TMP/good.json"
    run "$TMP/skel.json" "$TMP/good.json"
    check "$1 is accepted" '[ "$rc" -eq 0 ]'
}

refuse "invalid JSON" '{"permissions": {'
accept "the same object closed" '{"permissions": {}}'
refuse "a duplicate top-level key" '{"env": {}, "env": {}}'
refuse "a duplicate nested key" '{"permissions": {"allow": [], "allow": ["x"]}}'
accept "the same key in two different objects" '{"env": {"allow": 1}, "permissions": {"allow": []}}'
refuse "a duplicate key in the skeleton" '{"hooks": {}, "hooks": {}}' skeleton
refuse "a skeleton hook with no command" '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "prompt", "prompt": "x"}]}]}}' skeleton
printf '%s' '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "x.sh"}]}]}}' >"$TMP/skel-ok.json"
run "$TMP/skel-ok.json" "$TMP/full.json"
check "a skeleton hook with a command is accepted" '[ "$rc" -eq 0 ]'
accept "a project hook with no command (the project's own business)" \
    '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "prompt", "prompt": "x"}]}]}}'
refuse "NaN" '{"zeta": NaN}'
refuse "Infinity" '{"zeta": Infinity}'
refuse "a number that overflows to infinity" '{"zeta": 1e400}'
accept "an ordinary float and a large integer" '{"zeta": [1.5e300, 123456789012345678901234567890]}'
refuse "a top-level array" '[]'
accept "a top-level object" '{}'
refuse "permissions that is not an object" '{"permissions": []}'
refuse "permissions.allow that is not a list" '{"permissions": {"allow": "Bash(ls)"}}'
refuse "a non-string permissions.deny entry" '{"permissions": {"deny": [1]}}'
accept "a list of strings" '{"permissions": {"deny": ["Read(x)"]}}'
refuse "hooks that is not an object" '{"hooks": []}'
refuse "an event that is not a list" '{"hooks": {"PreToolUse": {}}}'
refuse "a registration that is not an object" '{"hooks": {"PreToolUse": ["x"]}}'
refuse "a registration whose hooks is not a list" '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": {}}]}}'
refuse "a hook that is not an object" '{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": ["x"]}]}}'
accept "an event of a project's own with any well-formed registration" \
    '{"hooks": {"Notification": [{"hooks": [{"type": "command", "command": "n.sh"}]}]}}'
refuse "a lone surrogate in a string" '{"zeta": "\ud800"}'
accept "an escaped non-ASCII character" '{"zeta": "\u00e9"}'
printf '\xff{}' >"$TMP/bad.json"
run "$TMP/skel.json" "$TMP/bad.json"
check "a file that is not UTF-8 is refused (exit 2)" '[ "$rc" -eq 2 ]'

# --- the real settings file --------------------------------------------------
REAL=$ROOT/.claude/settings.json
run --check "$REAL" "$REAL"
check "the real .claude/settings.json passes --check against itself" '[ "$rc" -eq 0 ]'
run "$REAL" "$REAL"
check "the real .claude/settings.json merged with itself is byte-for-byte unchanged" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$REAL"'
run --check "$REAL" "$TMP/sparse.json"
check "a project without the real hooks fails --check against the real file" \
    '[ "$rc" -eq 1 ] && grep -qF "block-secret-dump.py" "$TMP/out"'

echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
