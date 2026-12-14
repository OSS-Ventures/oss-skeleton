#!/bin/bash
# Self-check for .skeleton/settings-merge. Run: bash .skeleton/settings-merge.test.sh
#
# Hermetic: every input is written under mktemp from the heredocs below; the
# one exception is the last block, which reads the owned
# .skeleton/required-settings.json and the real .claude/settings.json (with
# the project's .skeleton/settings-lift, as sync --check reads it), and
# writes only mutated copies of the latter under mktemp.
#
# "Unchanged" means byte-equal to the project file normalised to the helper's
# one output format: json.dumps(obj, indent=2, ensure_ascii=False) plus a
# trailing newline — NORMALISE below.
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
# runt [args…] — the same, from inside $TMP, so a lift path is relative as the helper requires.
runt() { (cd "$TMP" && "$MERGE" "$@") >"$TMP/out" 2>"$TMP/err"; rc=$?; }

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
      {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh", "timeout": 30}]},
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
      {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh", "timeout": 30}]}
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
   {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh", "timeout": 30}]}]}}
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

# --- an altered hook is not a present one ----------------------------------
# alter <label> <python statement over h, the project's plan-gate.sh hook>:
# the full project with that one hook changed.
alter() {
    python3 - "$TMP/full.json" "$TMP/altered.json" "$2" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
reg = [r for r in data["hooks"]["PreToolUse"] if r["matcher"] == "ExitPlanMode"][0]
h = reg["hooks"][0]
exec(sys.argv[3])
json.dump(data, open(sys.argv[2], "w"))
PY
}
alter base 'pass'
run --check "$TMP/skel.json" "$TMP/altered.json"
check "a hook equal on every required key passes --check (the allowed base)" '[ "$rc" -eq 0 ]'
for case in 'async:h["async"] = True' 'timeout:h["timeout"] = 0.001' 'if:h["if"] = "Bash(git *)"' \
            'args:h["args"] = ["--noop"]' 'type:h["type"] = "prompt"' 'shell:h["shell"] = "powershell"' \
            'timeout absent:del h["timeout"]'; do
    key=${case%%:*}
    alter "$key" "${case#*:}"
    run --check "$TMP/skel.json" "$TMP/altered.json"
    check "a hook with $key changed fails --check (exit 1), named as altered" \
        '[ "$rc" -eq 1 ] && grep -qF "hooks.PreToolUse [ExitPlanMode]: plan-gate.sh — altered" "$TMP/out"'
    run "$TMP/skel.json" "$TMP/altered.json"
    check "merge keeps the $key-altered hook and appends a clean copy beside it" \
        'py "[r[\"hooks\"] for r in m[\"hooks\"][\"PreToolUse\"] if r[\"matcher\"] == \"ExitPlanMode\"][0][1] == {\"type\": \"command\", \"command\": \"plan-gate.sh\", \"timeout\": 30} and len([r for r in m[\"hooks\"][\"PreToolUse\"] if r[\"matcher\"] == \"ExitPlanMode\"]) == 1"'
    cp "$TMP/out" "$TMP/altered.merged"
    run --check "$TMP/skel.json" "$TMP/altered.merged"
    check "the $key-altered project passes --check once merged" '[ "$rc" -eq 0 ]'
done
alter typed 'h["timeout"] = 30.0'
run --check "$TMP/skel.json" "$TMP/altered.json"
check "a timeout of 30.0 against a required 30 is altered (compared by JSON type too)" '[ "$rc" -eq 1 ]'
alter cosmetic 'h["statusMessage"] = "Checking the plan"'
run --check "$TMP/skel.json" "$TMP/altered.json"
check "a hook carrying a cosmetic statusMessage still counts as present" '[ "$rc" -eq 0 ]'
alter twocopies 'reg["hooks"].insert(0, dict(h, **{"async": True}))'
run --check "$TMP/skel.json" "$TMP/altered.json"
check "an altered copy beside a clean one counts as present" '[ "$rc" -eq 0 ]'

# --- disableAllHooks ---------------------------------------------------------
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["disableAllHooks"]=True; json.dump(d,open(sys.argv[2],"w"))' \
    "$TMP/full.json" "$TMP/disabled.json"
run --check "$TMP/skel.json" "$TMP/disabled.json"
check "disableAllHooks: true fails --check (exit 1), named" \
    '[ "$rc" -eq 1 ] && grep -qF "disableAllHooks: true" "$TMP/out"'
run "$TMP/skel.json" "$TMP/disabled.json"
check "merge leaves disableAllHooks as the project set it" '[ "$rc" -eq 0 ] && py "m[\"disableAllHooks\"] is True"'
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["disableAllHooks"]=False; json.dump(d,open(sys.argv[2],"w"))' \
    "$TMP/full.json" "$TMP/enabled.json"
run --check "$TMP/skel.json" "$TMP/enabled.json"
check "disableAllHooks: false passes --check" '[ "$rc" -eq 0 ]'

# --- matcher: absent or a string, never null ---------------------------------
refuse "an explicit null matcher" '{"hooks": {"Stop": [{"matcher": null, "hooks": []}]}}'
refuse "an explicit null matcher in the skeleton" \
    '{"hooks": {"PreToolUse": [{"matcher": null, "hooks": [{"type": "command", "command": "x.sh"}]}]}}' skeleton
refuse "a matcher that is not a string" '{"hooks": {"Stop": [{"matcher": 1, "hooks": []}]}}'
accept "an absent matcher" '{"hooks": {"Stop": [{"hooks": []}]}}'
accept "an empty-string matcher" '{"hooks": {"Stop": [{"matcher": "", "hooks": []}]}}'

# --- depth -------------------------------------------------------------------
python3 -c 'import sys; n=100000; sys.stdout.write("{\"zeta\": " + "["*n + "]"*n + "}")' >"$TMP/deep.json"
run "$TMP/skel.json" "$TMP/deep.json"
check "a 100000-deep array is refused (exit 2, with a message, nothing on stdout)" \
    '[ "$rc" -eq 2 ] && grep -q "nested" "$TMP/err" && [ ! -s "$TMP/out" ]'
run --check "$TMP/skel.json" "$TMP/deep.json"
check "a 100000-deep array is refused by --check too (exit 2)" '[ "$rc" -eq 2 ]'
python3 -c 'import sys; n=100; sys.stdout.write("{\"zeta\": " + "["*n + "]"*n + "}")' >"$TMP/nested.json"
run "$TMP/skel.json" "$TMP/nested.json"
check "a 100-deep array is accepted and kept" '[ "$rc" -eq 0 ] && py "isinstance(m[\"zeta\"], list)"'

# --- permissions.ask is a full kind ------------------------------------------
cat >"$TMP/ask-skel.json" <<'JSON'
{"permissions": {"allow": ["Bash(a:*)"], "ask": ["Bash(terraform apply:*)", "Bash(gcloud:*)"]}}
JSON
cat >"$TMP/ask-proj.json" <<'JSON'
{"permissions": {"allow": ["Bash(a:*)"], "ask": ["Bash(npm publish:*)", "Bash(gcloud:*)"]}}
JSON
run "$TMP/ask-skel.json" "$TMP/ask-proj.json"
check "a required ask entry missing from the project is added after the project's own" \
    'py "m[\"permissions\"][\"ask\"] == [\"Bash(npm publish:*)\", \"Bash(gcloud:*)\", \"Bash(terraform apply:*)\"]"'
check "an ask entry the project already holds is not duplicated" \
    'py "m[\"permissions\"][\"ask\"].count(\"Bash(gcloud:*)\") == 1"'
check "the project's own ask entry is kept" 'py "\"Bash(npm publish:*)\" in m[\"permissions\"][\"ask\"]"'
run --check "$TMP/ask-skel.json" "$TMP/ask-proj.json"
check "--check reports a missing ask entry, and only it" \
    '[ "$rc" -eq 1 ] && [ "$(cat "$TMP/out")" = "permissions.ask: Bash(terraform apply:*)" ]'
printf '{"permissions": {"allow": ["Bash(a:*)"]}}\n' >"$TMP/ask-none.json"
run "$TMP/ask-skel.json" "$TMP/ask-none.json"
check "a project with no ask list gains the required one" \
    'py "m[\"permissions\"][\"ask\"] == [\"Bash(terraform apply:*)\", \"Bash(gcloud:*)\"]"'
cp "$TMP/out" "$TMP/ask-merged.json"
run --check "$TMP/ask-skel.json" "$TMP/ask-merged.json"
check "the merged ask list passes --check" '[ "$rc" -eq 0 ]'
echo '{"permissions": {"ask": [1]}}' >"$TMP/ask-bad.json"
run "$TMP/ask-skel.json" "$TMP/ask-bad.json"
check "a non-string permissions.ask entry is refused (exit 2)" '[ "$rc" -eq 2 ]'
echo '{"permissions": {"ask": "Bash(x)"}}' >"$TMP/ask-bad2.json"
run "$TMP/ask-skel.json" "$TMP/ask-bad2.json"
check "a non-list permissions.ask is refused (exit 2)" '[ "$rc" -eq 2 ]'

# --- the owned required file against the real settings ----------------------
REQ=$ROOT/.skeleton/required-settings.json
REAL=$ROOT/.claude/settings.json
check "the required file carries only permissions.allow, permissions.ask, permissions.deny, retired and modules" \
    'python3 -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if set(d)=={\"permissions\",\"retired\",\"modules\"} and set(d[\"permissions\"])=={\"allow\",\"ask\",\"deny\"} else 1)" "$REQ"'
# The allowlist was narrowed: rg (Claude Code has its own Grep tool; --pre runs a
# program) and the git fetch wildcard (--upload-pack runs one) are retired, and
# a project that synced earlier loses them on its next sync.
check "the required file no longer allows Bash(rg:*) or Bash(git fetch:*), and retires both" \
    'python3 -c "import json,sys; d=json.load(open(sys.argv[1])); a=d[\"permissions\"][\"allow\"]; r=d[\"retired\"][\"allow\"]; sys.exit(0 if all(e not in a and e in r for e in (\"Bash(rg:*)\", \"Bash(git fetch:*)\")) else 1)" "$REQ"'
check "the required file still allows the exact git fetch forms (must remain allowed)" \
    'python3 -c "import json,sys; a=json.load(open(sys.argv[1]))[\"permissions\"][\"allow\"]; sys.exit(0 if all(e in a for e in (\"Bash(git fetch)\", \"Bash(git fetch origin)\")) else 1)" "$REQ"'
echo '{"permissions": {"allow": ["Bash(rg:*)", "Bash(git fetch:*)", "Bash(own:*)"]}}' >"$TMP/old-allow.json"
run "$REQ" "$TMP/old-allow.json"
check "a project holding the old rg and git fetch wildcard entries loses them, and keeps its own" \
    'python3 -c "import json,sys; a=json.load(open(sys.argv[1]))[\"permissions\"][\"allow\"]; sys.exit(0 if \"Bash(rg:*)\" not in a and \"Bash(git fetch:*)\" not in a and \"Bash(own:*)\" in a and \"Bash(git fetch origin)\" in a else 1)" "$TMP/out"'
# A project's real settings follow its module selection, an off module's
# entries absent by design: they are checked against that selection, as the
# sync checks them.
SEL=()
if [ -f "$ROOT/.skeleton/features" ]; then
    on=$(cd "$ROOT" && python3 -I .skeleton/features selected) || { echo "  FAIL features selected: $on"; exit 1; }
    SEL=(--features "$(printf '%s' "$on" | tr ' ' ',')")
fi
# A project's lifted denies too, passed as `sync --check` passes them: a lift
# file present is --lift, read relative to the tree's root as the helper requires.
# realrun <root> [args…] — run, from <root>, with its lift file when it has one.
realrun() {
    local root=$1; shift
    local lift=(); [ -e "$root/.skeleton/settings-lift" ] && lift=(--lift .skeleton/settings-lift)
    (cd "$root" && "$MERGE" ${lift[@]+"${lift[@]}"} "$@") >"$TMP/out" 2>"$TMP/err"; rc=$?
}
same_value() { python3 -c "import json,sys; sys.exit(0 if json.load(open(sys.argv[1])) == json.load(open(sys.argv[2])) else 1)" "$1" "$2"; }
realrun "$ROOT" --check ${SEL[@]+"${SEL[@]}"} "$REQ" "$REAL"
check "the real .claude/settings.json passes --check against the required file, for this tree's modules" '[ "$rc" -eq 0 ]'
realrun "$ROOT" ${SEL[@]+"${SEL[@]}"} "$REQ" "$REAL"
check "the real settings merged with the required file are unchanged in value" '[ "$rc" -eq 0 ] && same_value "$TMP/out" "$REAL"'
# A fixture project that lifted one required deny: green, as `sync --check` is;
# the same settings with nothing lifted still fail (must remain refused).
LP=$TMP/liftproj; mkdir -p "$LP/.skeleton" "$LP/.claude"
lifted=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["permissions"]["deny"][-1])' "$REQ")
run "$REQ" "$REAL"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["permissions"]["deny"].remove(sys.argv[3]); json.dump(d, open(sys.argv[2], "w"), indent=2)' \
    "$TMP/out" "$LP/.claude/settings.json" "$lifted"
printf '# the fixture project lifts one required deny\n%s\n' "$lifted" > "$LP/.skeleton/settings-lift"
realrun "$LP" --check "$REQ" "$LP/.claude/settings.json"
check "a project's settings with a lifted required deny pass --check, as sync --check passes them" '[ "$rc" -eq 0 ]'
realrun "$LP" "$REQ" "$LP/.claude/settings.json"
check "…and merge unchanged in value" '[ "$rc" -eq 0 ] && same_value "$TMP/out" "$LP/.claude/settings.json"'
rm "$LP/.skeleton/settings-lift"
realrun "$LP" --check "$REQ" "$LP/.claude/settings.json"
check "…while the same settings with nothing lifted still fail --check (must remain refused)" '[ "$rc" -eq 1 ]'
# The tfvars denies: the auto-loaded files are required entries of their own, so
# lifting the broad tfvars entries leaves them closed.
check "the required deny list holds an entry of its own for each auto.tfvars form, beside the tfvars pair" \
    'python3 -c "import json,sys; d=json.load(open(sys.argv[1]))[\"permissions\"][\"deny\"]; n=(\"Read(//**/*.tfvars)\", \"Read(//**/*.tfvars.json)\", \"Read(//**/*.auto.tfvars)\", \"Read(//**/*.auto.tfvars.json)\"); sys.exit(0 if all(e in d for e in n) and d.index(n[2]) == d.index(n[1]) + 1 and d.index(n[3]) == d.index(n[2]) + 1 else 1)" "$REQ"'
run "$REQ" "$REAL"; cp "$TMP/out" "$TMP/tf-base.json"
TFP=$TMP/tfproj; mkdir -p "$TFP/.skeleton" "$TFP/.claude"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); skip=set(sys.argv[3:]); d["permissions"]["deny"]=[e for e in d["permissions"]["deny"] if e not in skip]; json.dump(d, open(sys.argv[2], "w"), indent=2)' \
    "$TMP/tf-base.json" "$TFP/.claude/settings.json" 'Read(//**/*.tfvars)' 'Read(//**/*.tfvars.json)' 'Read(//**/*.auto.tfvars)' 'Read(//**/*.auto.tfvars.json)'
printf '# tracked, non-secret\nRead(//**/*.tfvars)\nRead(//**/*.tfvars.json)\n' >"$TFP/.skeleton/settings-lift"
realrun "$TFP" "$REQ" "$TFP/.claude/settings.json"
check "a project lifting the tfvars pair still receives both auto.tfvars entries, and neither lifted one" \
    '[ "$rc" -eq 0 ] && py "all(e in m[\"permissions\"][\"deny\"] for e in (\"Read(//**/*.auto.tfvars)\", \"Read(//**/*.auto.tfvars.json)\")) and not any(e in m[\"permissions\"][\"deny\"] for e in (\"Read(//**/*.tfvars)\", \"Read(//**/*.tfvars.json)\"))"'
realrun "$TFP" --check "$REQ" "$TFP/.claude/settings.json"
check "…and --check reports both auto.tfvars entries missing before the merge" \
    '[ "$rc" -eq 1 ] && grep -qxF "permissions.deny: Read(//**/*.auto.tfvars)" "$TMP/out" && grep -qxF "permissions.deny: Read(//**/*.auto.tfvars.json)" "$TMP/out"'
# Must remain allowed: the broad entry alone lifts cleanly.
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["permissions"]["deny"]=[e for e in d["permissions"]["deny"] if e != "Read(//**/*.tfvars)"]; json.dump(d, open(sys.argv[2], "w"), indent=2)' \
    "$TMP/tf-base.json" "$TFP/.claude/settings.json"
printf 'Read(//**/*.tfvars)\n' >"$TFP/.skeleton/settings-lift"
realrun "$TFP" --check "$REQ" "$TFP/.claude/settings.json"
check "lifting Read(//**/*.tfvars) alone passes --check (must remain allowed)" '[ "$rc" -eq 0 ]'
(cd "$TFP" && "$MERGE" --lifted "$REQ" .skeleton/settings-lift) >"$TMP/out" 2>"$TMP/err"; rc=$?
check "…and --lifted prints exactly that entry" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "Read(//**/*.tfvars)" ]'
# Must remain required: lifting only the narrow entry leaves the broad one required.
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["permissions"]["deny"]=[e for e in d["permissions"]["deny"] if e not in ("Read(//**/*.tfvars)", "Read(//**/*.auto.tfvars)")]; json.dump(d, open(sys.argv[2], "w"), indent=2)' \
    "$TMP/tf-base.json" "$TFP/.claude/settings.json"
printf 'Read(//**/*.auto.tfvars)\n' >"$TFP/.skeleton/settings-lift"
realrun "$TFP" "$REQ" "$TFP/.claude/settings.json"
check "lifting only the narrow auto.tfvars entry still adds the broad tfvars entry (must remain required)" \
    '[ "$rc" -eq 0 ] && py "\"Read(//**/*.tfvars)\" in m[\"permissions\"][\"deny\"] and \"Read(//**/*.auto.tfvars)\" not in m[\"permissions\"][\"deny\"]"'
(cd "$TFP" && "$MERGE" --lifted "$REQ" .skeleton/settings-lift) >"$TMP/out" 2>"$TMP/err"; rc=$?
check "Read(//**/*.auto.tfvars) is an accepted lift line" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "Read(//**/*.auto.tfvars)" ]'
printf 'Read(//**/*.auto.tfvar)\n' >"$TFP/.skeleton/settings-lift"
(cd "$TFP" && "$MERGE" --lifted "$REQ" .skeleton/settings-lift) >"$TMP/out" 2>"$TMP/err"; rc=$?
check "a near-miss Read(//**/*.auto.tfvar) is still refused (must remain refused)" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
# The checks below need every module's entries: the real settings merged with
# every module on, which in the skeleton itself is the real file unchanged.
run "$REQ" "$REAL"; cp "$TMP/out" "$TMP/real-all-on.json"; REAL=$TMP/real-all-on.json

# mutate <label> <python statement over d (the real settings) and q (the required file)>
mutate() {
    python3 - "$REAL" "$REQ" "$TMP/mutated.json" "$1" <<'PY'
import json, sys
d, q = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
exec(sys.argv[4])
json.dump(d, open(sys.argv[3], "w"))
PY
    run --check "$REQ" "$TMP/mutated.json"
}
mutate 'd["hooks"]["PreToolUse"] = [r for r in d["hooks"]["PreToolUse"] if not any("plan-challenge-gate" in h.get("command", "") for h in r.get("hooks", []))]'
check "deleting the plan-challenge-gate registration fails --check, naming it" \
    '[ "$rc" -eq 1 ] && grep -qF "[ExitPlanMode]: \${CLAUDE_PROJECT_DIR}/.claude/hooks/plan-challenge-gate.sh" "$TMP/out"'
mutate '[r.update(matcher="Bash|Edit") for r in d["hooks"]["PreToolUse"] if any("dangerous-actions-blocker" in h.get("command", "") for h in r.get("hooks", []))]'
check "changing the blocker's matcher fails --check, naming it" \
    '[ "$rc" -eq 1 ] && grep -qF "[Bash|Edit|Write]: \${CLAUDE_PROJECT_DIR}/.claude/hooks/dangerous-actions-blocker.sh" "$TMP/out"'
mutate 'd["permissions"]["deny"].remove(q["permissions"]["deny"][0])'
first_deny=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["permissions"]["deny"][0])' "$REQ")
check "removing a deny rule fails --check, naming it" \
    '[ "$rc" -eq 1 ] && grep -qxF "permissions.deny: $first_deny" "$TMP/out"'
mutate 'd["permissions"]["allow"].remove(q["permissions"]["allow"][0])'
first_allow=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["permissions"]["allow"][0])' "$REQ")
check "removing an allow entry fails --check, naming it" \
    '[ "$rc" -eq 1 ] && grep -qxF "permissions.allow: $first_allow" "$TMP/out"'
run --check "$REQ" "$TMP/sparse.json"
check "a project without the real hooks fails --check against the required file" \
    '[ "$rc" -eq 1 ] && grep -qF "block-secret-dump.py" "$TMP/out"'

# --- retired entries ---------------------------------------------------------
cat >"$TMP/retired-req.json" <<'JSON'
{"permissions": {"allow": ["Bash(git status:*)"]},
 "retired": {"allow": ["Bash(terraform init:*)", "Bash(terraform init -backend=false:*)"]}}
JSON
cat >"$TMP/retired-proj.json" <<'JSON'
{"permissions": {"allow": ["Bash(terraform init:*)", "Bash(my-tool:*)", "Bash(terraform init -backend=false:*)", "Bash(terraform init -backend=false)"]}}
JSON
run "$TMP/retired-req.json" "$TMP/retired-proj.json"
check "a retired entry the project holds is removed, with one notice per removal" \
    '[ "$rc" -eq 0 ] && py "\"Bash(terraform init:*)\" not in m[\"permissions\"][\"allow\"] and \"Bash(terraform init -backend=false:*)\" not in m[\"permissions\"][\"allow\"]" \
        && [ "$(grep -c "removed retired" "$TMP/err")" -eq 2 ] && grep -qF "Bash(terraform init:*)" "$TMP/err"'
check "a project's own entries, a similar entry that is not an exact match and the required ones are kept" \
    'py "m[\"permissions\"][\"allow\"] == [\"Bash(my-tool:*)\", \"Bash(terraform init -backend=false)\", \"Bash(git status:*)\"]"'
run --check "$TMP/retired-req.json" "$TMP/retired-proj.json"
check "--check reports each retired entry the project holds, and exits 1" \
    '[ "$rc" -eq 1 ] && grep -qF "permissions.allow: Bash(terraform init:*) — retired" "$TMP/out"'
cat >"$TMP/clean-proj.json" <<'JSON'
{"permissions": {"allow": ["Bash(git status:*)", "Bash(my-tool:*)"]}}
JSON
run --check "$TMP/retired-req.json" "$TMP/clean-proj.json"
check "--check is clean when the project holds no retired entry" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
run "$TMP/retired-req.json" "$TMP/clean-proj.json"
check "merging a project with no retired entry prints no removal notice" '[ "$rc" -eq 0 ] && ! grep -q "removed retired" "$TMP/err"'
echo '{"retired": {"allow": [1]}}' >"$TMP/badretired.json"
run "$TMP/badretired.json" "$TMP/clean-proj.json"
check "a malformed retired list is refused (exit 2, nothing on stdout)" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
echo '{"permissions": {"allow": ["Bash(x:*)"]}, "retired": {"allow": ["Bash(x:*)"]}}' >"$TMP/overlap.json"
run "$TMP/overlap.json" "$TMP/clean-proj.json"
check "an entry both retired and required is refused (exit 2, named, nothing on stdout)" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "Bash(x:*)" "$TMP/err"'
echo '{"permissions": {"allow": ["Bash(x:*)"]}, "retired": {"allow": ["Bash(x:*)"]}}' >"$TMP/overlap-proj.json"
run "$TMP/retired-req.json" "$TMP/overlap-proj.json"
check "a project file with its own retired.allow and the same permission merges fine" \
    '[ "$rc" -eq 0 ] && grep -qF "Bash(x:*)" "$TMP/out"'

# --- lifting a required deny (.skeleton/settings-lift) ------------------------
LIFTED='Read(//**/*.pem)'
printf '# nothing lifted\n\n   \n' >"$TMP/lift-empty"
printf '# tracked, non-secret\n%s\n' "$LIFTED" >"$TMP/lift-one"
printf '%s\nRead(//**/*.nope)\n' "$LIFTED" >"$TMP/lift-typo"
printf 'Bash(git status:*)\n' >"$TMP/lift-allow"
runt skel.json empty.json; cp "$TMP/out" "$TMP/nolift.out"
runt --lift lift-empty skel.json empty.json
check "a comment-only lift file changes nothing" 'cmp -s "$TMP/out" "$TMP/nolift.out"'
runt --lift lift-one skel.json empty.json
check "a lifted deny is not added, the other required deny still is" \
    '[ "$rc" -eq 0 ] && py "m[\"permissions\"][\"deny\"] == [\"Read(//**/.ssh/**)\"]"'
cp "$TMP/out" "$TMP/lifted.json"
runt --lift lift-one skel.json lifted.json
check "the lift survives a second merge unchanged" 'cmp -s "$TMP/out" "$TMP/lifted.json"'
runt --check --lift lift-one skel.json lifted.json
check "--check treats a lifted entry as satisfied" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
runt --check skel.json lifted.json
check "--check without the lift still reports it missing" 'grep -qF "permissions.deny: $LIFTED" "$TMP/out"'
printf '{"permissions":{"deny":["Read(//**/mine)"]}}' >"$TMP/own-deny.json"
runt --lift lift-one skel.json own-deny.json
check "an unrelated project deny stays, first" '[ "$rc" -eq 0 ] && py "m[\"permissions\"][\"deny\"][0] == \"Read(//**/mine)\""'
runt --lift lift-typo skel.json empty.json
check "a line that is not a required deny is refused, named, nothing on stdout" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "nope" "$TMP/err"'
runt --lift lift-allow skel.json empty.json
check "a required allow entry cannot be lifted" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
runt --lift nope skel.json empty.json
check "an unreadable lift file is refused" '[ "$rc" -eq 2 ]'
runt --lifted skel.json lift-one
check "--lifted prints the lifted entries" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$LIFTED" ]'
runt --lifted skel.json lift-typo
check "--lifted refuses a bad line too" '[ "$rc" -eq 2 ]'

# A lift file is a regular file with no link on its path; a refusal never repeats content.
printf 'API_KEY=hunter2-credential\n' >"$TMP/stray.txt"
ln -s "$TMP/stray.txt" "$TMP/lift-link"
runt --lifted skel.json lift-link
check "a symlinked lift file is refused before it is read, naming the path and none of its content" \
    '[ "$rc" -eq 2 ] && grep -qF "lift-link" "$TMP/err" && ! grep -qF "hunter2" "$TMP/err" && [ ! -s "$TMP/out" ]'
runt --lift lift-link skel.json empty.json
check "…in merge mode too, writing nothing" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
mkdir -p "$TMP/real-dir" && cp "$TMP/lift-one" "$TMP/real-dir/lift" && ln -s real-dir "$TMP/linked-dir"
(cd "$TMP" && "$MERGE" --lifted skel.json linked-dir/lift >"$TMP/out" 2>"$TMP/err"); rc=$?
check "a lift file under a symlinked parent is refused (relative path)" '[ "$rc" -eq 2 ] && grep -qF "linked-dir" "$TMP/err"'
(cd "$TMP" && "$MERGE" --lifted skel.json real-dir/lift >"$TMP/out" 2>"$TMP/err"); rc=$?
check "…while the same file through no link is read (must remain allowed)" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$LIFTED" ]'
runt --lifted skel.json .
check "a lift path that is not a regular file is refused" '[ "$rc" -eq 2 ]'
mkfifo "$TMP/lift-fifo"
# A FIFO must be refused without blocking in open(): a 5s timeout kills a hung helper (exit 124).
(cd "$TMP" && python3 -c 'import subprocess, sys
try: sys.exit(subprocess.run(sys.argv[1:], timeout=5).returncode)
except subprocess.TimeoutExpired: sys.exit(124)' "$MERGE" --lifted skel.json lift-fifo >"$TMP/out" 2>"$TMP/err"); rc=$?
check "a FIFO lift path is refused as not a regular file, without blocking" \
    '[ "$rc" -eq 2 ] && grep -qF "not a regular file" "$TMP/err"'
runt --lifted skel.json stray.txt
check "a line that is not a permission entry is named by number, not repeated" \
    '[ "$rc" -eq 2 ] && grep -qF ":1:" "$TMP/err" && ! grep -qF "hunter2" "$TMP/err"'
printf '%s\xe2\x80\xa8%s\n' "$LIFTED" "$LIFTED" >"$TMP/lift-2028"
runt --lifted skel.json lift-2028
check "a line holding U+2028 is refused, not split into two entries" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
printf '%s\x0b\n' "$LIFTED" >"$TMP/lift-vt"
runt --lifted skel.json lift-vt
check "a line holding a control character is refused" '[ "$rc" -eq 2 ]'
printf '# kept\r\n%s\r\n' "$LIFTED" >"$TMP/lift-crlf"
runt --lifted skel.json lift-crlf
check "CRLF line endings are accepted (must remain allowed)" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$LIFTED" ]'
printf '# a comment with U+2028 \xe2\x80\xa8 and an em dash \xe2\x80\x94\n%s\n' "$LIFTED" >"$TMP/lift-ucomment"
runt --lifted skel.json lift-ucomment
check "a comment may hold any character (must remain allowed)" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$LIFTED" ]'
runt --lifted skel.json lift-one nolift.out
check "--lifted with the project's settings marks an entry the file still holds" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "%s\theld" "$LIFTED")" ]'
runt --lifted skel.json lift-one empty.json
check "…and leaves one it does not hold unmarked (must remain allowed)" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$LIFTED" ]'

# An absolute lift path would leave its parents unchecked, so it is refused (a usage error).
run --lifted "$TMP/skel.json" "$TMP/real-dir/lift"
check "an absolute lift path is refused, naming the rule, nothing on stdout" \
    '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF "relative" "$TMP/err"'
run --lift "$TMP/real-dir/lift" "$TMP/skel.json" "$TMP/empty.json"
check "…in merge mode too" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
run --lifted "$TMP/skel.json" "$TMP/linked-dir/lift"
check "an absolute path through a symlinked parent is refused, not accepted" '[ "$rc" -eq 2 ]'
# --lifted with a project settings file that does not parse: exit 3, naming that file, not the lift.
printf '{not json' >"$TMP/bad-settings.json"
runt --lifted skel.json lift-one bad-settings.json
check "an unparseable project settings file is exit 3 naming it, apart from a lift fault" \
    '[ "$rc" -eq 3 ] && grep -qF "bad-settings.json" "$TMP/err" && [ ! -s "$TMP/out" ]'
runt --lifted skel.json lift-typo bad-settings.json
check "…while a bad lift line stays exit 2 (must remain distinct)" '[ "$rc" -eq 2 ]'

# --- modules: --features <csv> ------------------------------------------------
# A module block holds allow entries and hooks only. On modules' entries are
# required beside the top level's; an off module's exact clean copies are removed.
cat >"$TMP/mod-skel.json" <<'EOF'
{
  "permissions": {"allow": ["Bash(git status:*)"], "deny": ["Read(//**/*.pem)"]},
  "retired": {"allow": ["Bash(old:*)"]},
  "modules": {
    "codex": {
      "permissions": {"allow": ["Bash(codex-run:*)"]},
      "hooks": {"PreToolUse": [{"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}]}]}
    },
    "terraform": {"permissions": {"allow": ["Bash(terraform plan:*)"]}}
  }
}
EOF
# A project that synced with every module on, plus a look-alike of a module allow
# entry, its own hook beside the module's, and an unrelated registration.
cat >"$TMP/mod-proj.json" <<'EOF'
{
  "permissions": {
    "allow": ["Bash(git status:*)", "Bash(codex-run:*)", "Bash(codex-run *)", "Bash(terraform plan:*)", "Bash(mine:*)"],
    "deny": ["Read(//**/*.pem)"]
  },
  "hooks": {
    "PreToolUse": [
      {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}]},
      {"matcher": "Bash", "hooks": [{"type": "command", "command": "own.sh"}]}
    ]
  }
}
EOF
printf '{}\n' >"$TMP/mod-empty.json"

run "$TMP/mod-skel.json" "$TMP/mod-empty.json"; cp "$TMP/out" "$TMP/mod-all.out"
check "with no --features every module is on: its allow entries and hooks are added" \
    '[ "$rc" -eq 0 ] && py "m[\"permissions\"][\"allow\"] == [\"Bash(git status:*)\", \"Bash(codex-run:*)\", \"Bash(terraform plan:*)\"] and m[\"hooks\"][\"PreToolUse\"][0][\"hooks\"][0][\"command\"] == \"plan-gate.sh\""'
check "…and the modules block itself never reaches the project" 'py "\"modules\" not in m"'
run --features codex,terraform "$TMP/mod-skel.json" "$TMP/mod-empty.json"
check "naming every module is byte-identical to naming none (must remain allowed)" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/mod-all.out"'
run --features core,codex,terraform,pipeline "$TMP/mod-skel.json" "$TMP/mod-empty.json"
check "core and a module with no settings block are accepted in the list" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/mod-all.out"'
run --check "$TMP/mod-skel.json" "$TMP/mod-proj.json"
check "--check with every module on passes a project that holds them all" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'

run --features terraform "$TMP/mod-skel.json" "$TMP/mod-proj.json"
check "an off module's allow entry is removed, exact copies only" \
    '[ "$rc" -eq 0 ] && py "m[\"permissions\"][\"allow\"] == [\"Bash(git status:*)\", \"Bash(codex-run *)\", \"Bash(terraform plan:*)\", \"Bash(mine:*)\"]"'
check "a project entry that merely resembles an off module's entry is kept (must remain allowed)" \
    'py "\"Bash(codex-run *)\" in m[\"permissions\"][\"allow\"]"'
check "an off module's hook is removed, and a registration it leaves empty goes with it" \
    'py "m[\"hooks\"][\"PreToolUse\"] == [{\"matcher\": \"Bash\", \"hooks\": [{\"type\": \"command\", \"command\": \"own.sh\"}]}]"'
check "each removal is printed on stderr, naming the entry and the module" \
    'grep -qF "removed permissions.allow entry Bash(codex-run:*) (module codex is off)" "$TMP/err" \
        && grep -qF "removed hooks.PreToolUse [ExitPlanMode] plan-gate.sh (module codex is off)" "$TMP/err" \
        && [ "$(grep -c "module codex is off" "$TMP/err")" -eq 2 ]'
cp "$TMP/out" "$TMP/mod-off.json"
run --features terraform "$TMP/mod-skel.json" "$TMP/mod-off.json"
check "merging again changes nothing and prints nothing" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/mod-off.json" && [ ! -s "$TMP/err" ]'

run --check --features terraform "$TMP/mod-skel.json" "$TMP/mod-proj.json"
check "--check flags each off-module entry still present, and exits 1" \
    '[ "$rc" -eq 1 ] && grep -qxF "permissions.allow: Bash(codex-run:*) — module codex is off, remove it" "$TMP/out" \
        && grep -qxF "hooks.PreToolUse [ExitPlanMode]: plan-gate.sh — module codex is off, remove it" "$TMP/out" \
        && [ "$(wc -l <"$TMP/out")" -eq 2 ]'
run --check --features terraform "$TMP/mod-skel.json" "$TMP/mod-off.json"
check "--check passes once they are gone" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
run --check --features "" "$TMP/mod-skel.json" "$TMP/mod-off.json"
check "an empty list is core alone: every module off" \
    '[ "$rc" -eq 1 ] && [ "$(cat "$TMP/out")" = "permissions.allow: Bash(terraform plan:*) — module terraform is off, remove it" ]'
run --check "$TMP/mod-skel.json" "$TMP/mod-off.json"
check "turning a module back on reports its entries missing" \
    '[ "$rc" -eq 1 ] && grep -qxF "permissions.allow: Bash(codex-run:*)" "$TMP/out"'

cat >"$TMP/mod-altered.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh", "timeout": 5}]}]}}
EOF
run --features terraform "$TMP/mod-skel.json" "$TMP/mod-altered.json"
check "an altered copy of an off hook is the project's: kept, nothing printed for it" \
    '[ "$rc" -eq 0 ] && py "m[\"hooks\"][\"PreToolUse\"][0][\"hooks\"][0].get(\"timeout\") == 5" && ! grep -q "plan-gate" "$TMP/err"'
run --check --features terraform "$TMP/mod-skel.json" "$TMP/mod-altered.json"
check "…and --check does not flag it" '! grep -q "plan-gate" "$TMP/out"'
cat >"$TMP/mod-elsewhere.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "plan-gate.sh"}]}]}}
EOF
run --features "" "$TMP/mod-skel.json" "$TMP/mod-elsewhere.json"
check "an off hook's command under another matcher is not the module's: kept" \
    '[ "$rc" -eq 0 ] && py "m[\"hooks\"][\"PreToolUse\"][0][\"hooks\"][0][\"command\"] == \"plan-gate.sh\""'
cat >"$TMP/mod-shared.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}, {"type": "command", "command": "mine.sh"}]}]}}
EOF
run --features "" "$TMP/mod-skel.json" "$TMP/mod-shared.json"
check "a registration that keeps a project hook stays, minus the off one" \
    '[ "$rc" -eq 0 ] && py "m[\"hooks\"][\"PreToolUse\"] == [{\"matcher\": \"ExitPlanMode\", \"hooks\": [{\"type\": \"command\", \"command\": \"mine.sh\"}]}]"'

cat >"$TMP/mod-twin.json" <<'EOF'
{"hooks": {"PreToolUse": [{"matcher": "ExitPlanMode", "hooks": []}, {"matcher": "ExitPlanMode", "hooks": [{"type": "command", "command": "plan-gate.sh"}]}]}}
EOF
run --features "" "$TMP/mod-skel.json" "$TMP/mod-twin.json"
check "a project registration under the same matcher that was already empty is kept (must remain allowed)" \
    '[ "$rc" -eq 0 ] && py "m[\"hooks\"][\"PreToolUse\"] == [{\"matcher\": \"ExitPlanMode\", \"hooks\": []}]"'

# Refusals: a module block holds allow entries and hooks only, and each entry has one owner.
# modrefuse <label> <python statement over q (the module fixture)> <stderr fragment>
modrefuse() {
    python3 - "$TMP/mod-skel.json" "$TMP/mod-bad.json" "$2" <<'PY'
import json, sys
q = json.load(open(sys.argv[1]))
exec(sys.argv[3])
json.dump(q, open(sys.argv[2], "w"))
PY
    run "$TMP/mod-bad.json" "$TMP/mod-empty.json"
    frag=$3
    check "$1" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ] && grep -qF -- "$frag" "$TMP/err"'
}
modrefuse "a deny entry in a module block is refused, naming the module" \
    'q["modules"]["codex"]["permissions"]["deny"] = ["Read(//**/x)"]' "modules.codex.permissions"
modrefuse "an ask entry in a module block is refused" \
    'q["modules"]["terraform"]["permissions"]["ask"] = ["Bash(terraform apply:*)"]' "modules.terraform.permissions"
modrefuse "any other key in a module block is refused" \
    'q["modules"]["codex"]["env"] = {"X": "1"}' "modules.codex"
modrefuse "a module allow entry that is also a top-level one is refused" \
    'q["modules"]["codex"]["permissions"]["allow"].append("Bash(git status:*)")' "Bash(git status:*)"
modrefuse "an allow entry two modules both claim is refused" \
    'q["modules"]["terraform"]["permissions"]["allow"].append("Bash(codex-run:*)")' "Bash(codex-run:*)"
modrefuse "a module allow entry that is retired is refused" \
    'q["modules"]["terraform"]["permissions"]["allow"].append("Bash(old:*)")' "Bash(old:*)"
modrefuse "a hook two places both register is refused" \
    'q["modules"]["terraform"]["hooks"] = q["modules"]["codex"]["hooks"]' "plan-gate.sh"
modrefuse "a module hook with no command is refused" \
    'q["modules"]["codex"]["hooks"]["PreToolUse"][0]["hooks"][0].pop("command")' "command"
modrefuse "a modules value that is not an object is refused" 'q["modules"] = []' "modules"
modrefuse "a module named core is refused: core is the top level" \
    'q["modules"]["core"] = q["modules"].pop("terraform")' "core"
run --features "Codex!" "$TMP/mod-skel.json" "$TMP/mod-empty.json"
check "a malformed --features slug is refused (exit 2, nothing on stdout)" '[ "$rc" -eq 2 ] && [ ! -s "$TMP/out" ]'
run --features codex --features terraform "$TMP/mod-skel.json" "$TMP/mod-empty.json"
check "--features given twice is a usage error" '[ "$rc" -eq 2 ]'
run "$TMP/mod-skel.json" "$TMP/mod-empty.json" --features
check "--features with no list is a usage error" '[ "$rc" -eq 2 ]'
runt --lifted --features codex skel.json lift-one
check "--features does not combine with --lifted" '[ "$rc" -eq 2 ]'
printf '{"modules": {"anything": {"deny": 1}}, "permissions": {"allow": ["Bash(git status:*)"]}}\n' >"$TMP/mod-projkey.json"
run "$TMP/mod-skel.json" "$TMP/mod-projkey.json"
check "a project's own top-level modules key is the project's: kept, not validated (must remain allowed)" \
    '[ "$rc" -eq 0 ] && py "m[\"modules\"] == {\"anything\": {\"deny\": 1}}"'

# --- the owned required file's modules block ----------------------------------
cat >"$TMP/req-shape.py" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
m = d["modules"]
allow = lambda s: m[s].get("permissions", {}).get("allow", [])
hooks = lambda s: [h["command"] for rs in m[s].get("hooks", {}).values() for r in rs for h in r["hooks"]]
module_prefixes = ("mcp__", "Bash(terraform", "Bash(tofu", "Bash(.claude/bin/tf-apply", "Bash(../.claude/bin/tf-apply",
                   "Bash(.claude/bin/codex-run")
ok = (set(m) == {"codex", "guards", "terraform", "codegraph"}
      and allow("codex") == ["Bash(.claude/bin/codex-run:*)"]
      and len(hooks("codex")) == 1 and "plan-challenge-gate" in hooks("codex")[0]
      and allow("guards") == [] and len(hooks("guards")) == 2
      and len(allow("terraform")) == 16 and not hooks("terraform")
      and [e for e in allow("terraform") if e.startswith("Bash(tofu init")] == ["Bash(tofu init -backend=false)"]
      and len(allow("codegraph")) == 8 and all(e.startswith("mcp__codegraph__") for e in allow("codegraph"))
      and "hooks" not in d
      and not any(e.startswith(module_prefixes) for e in d["permissions"]["allow"]))
sys.exit(0 if ok else 1)
PY
check "the owned modules block holds codex, guards, terraform and codegraph, and the top level none of theirs" \
    'python3 "$TMP/req-shape.py" "$REQ"'
run "$REQ" "$TMP/mod-empty.json"; cp "$TMP/out" "$TMP/real-all.out"
run --features codex,guards,terraform,codegraph "$REQ" "$TMP/mod-empty.json"
check "the owned file: naming every module equals naming none" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/real-all.out"'
run --check --features codex,guards,terraform,codegraph "$REQ" "$REAL"
check "the real settings pass --check with every module named" '[ "$rc" -eq 0 ]'
cat >"$TMP/real-off.py" <<'PY'
import json, sys
real, out, req = (json.load(open(p)) for p in sys.argv[1:])
mod_allow = {e for b in req["modules"].values() for e in b.get("permissions", {}).get("allow", [])}
cmds = lambda d: [h["command"] for rs in d.get("hooks", {}).values() for r in rs for h in r.get("hooks", [])]
# Only the modules' own hooks go: a project's settings carry hooks of its own,
# which no module owns and which stay.
mod_hooks = {c for b in req["modules"].values() for c in cmds(b)}
ok = (out["permissions"]["allow"] == [e for e in real["permissions"]["allow"] if e not in mod_allow]
      and out["permissions"]["ask"] == real["permissions"]["ask"]
      and out["permissions"]["deny"] == real["permissions"]["deny"]
      and mod_hooks and not mod_hooks & set(cmds(out))
      and [c for c in cmds(out)] == [c for c in cmds(real) if c not in mod_hooks])
sys.exit(0 if ok else 1)
PY
run --features "" "$REQ" "$REAL"
check "the real settings with every module off lose the 25 module allow entries and the 3 hooks, nothing else" \
    '[ "$rc" -eq 0 ] && [ "$(grep -c "is off)" "$TMP/err")" -eq 28 ] && python3 "$TMP/real-off.py" "$REAL" "$TMP/out" "$REQ"'
cp "$TMP/out" "$TMP/real-none.json"
# A project's settings carry hooks of their own: those are not a module's, and stay.
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d.setdefault("hooks",{}).setdefault("PreToolUse",[]).append({"matcher":"Bash","hooks":[{"type":"command","command":"${CLAUDE_PROJECT_DIR}/.claude/hooks/project-own.sh"}]}); json.dump(d,open(sys.argv[2],"w"))' "$REAL" "$TMP/real-own.json"
run --features "" "$REQ" "$TMP/real-own.json"
check "a project's own hook stays when every module is off, the modules' hooks going (must remain allowed)" \
    '[ "$rc" -eq 0 ] && grep -qF "project-own.sh" "$TMP/out" && python3 "$TMP/real-off.py" "$TMP/real-own.json" "$TMP/out" "$REQ"'
run --check --features "" "$REQ" "$TMP/real-none.json"
check "…and that result passes --check with every module off" '[ "$rc" -eq 0 ]'
run --check "$REQ" "$TMP/real-none.json"
check "…and fails it with every module on" '[ "$rc" -eq 1 ]'

echo "  $pass passed, $fail failed"
[ "$fail" -eq 0 ]
