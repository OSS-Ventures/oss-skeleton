#!/usr/bin/env bash
# Self-check for .github/agent-review-stamp: what a review-loop job stamps is
# the job's — reviewer, cycle, scope, commit, patch hash, usage — and the
# model's file contributes its findings and dispositions only, each held to
# its shape; every stamped document passes .github/agent-review-validate.
# No network, no model. Run: bash .github/agent-review-stamp.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STAMP="$HERE/agent-review-stamp"
VALIDATE="$HERE/agent-review-validate"
SCHEMA="$HERE/agent-review-schema.json"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
refuses() {  # <label> <command...>: exits 1
    local label=$1; shift
    "$@" >/dev/null 2>&1
    if [ $? -eq 1 ]; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
stamp() { python3 -I "$STAMP" "$@"; }
jqt() { jq -e "$1" "$2"; }

# The review model is the workflow's AGENT_REVIEW_MODEL, handed to stamp as
# --model: any id the schema accepts, never one the script knows.
REVIEW_MODEL="claude-review-test-1"
BASE=$(printf 'a%.0s' $(seq 1 40))
printf 'diff --git a/x b/x\n' > "$TMP/agent.patch"
PATCH_SHA=$(python3 -c 'import hashlib,sys;print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$TMP/agent.patch")
echo '{"input_tokens":10,"output_tokens":5,"wall_seconds":7,"cost_usd":0.25}' > "$TMP/usage.json"

envelope() {  # <findings-file> <out> [reviewer cycle scope]
    stamp envelope --findings-file "$1" --reviewer "${3:-opus-c1}" --cycle "${4:-1}" --scope "${5:-full}" \
        --model "$REVIEW_MODEL" --base "$BASE" --patch "$TMP/agent.patch" --usage "$TMP/usage.json" --out "$2"
}

echo "envelope"
cat > "$TMP/model.json" <<'JSON'
{"reviewer": {"id": "forged"}, "base_sha": "forged", "usage": {"input_tokens": 0},
 "findings": [
  {"severity": "must", "path": "src/a.ts", "line": 12, "claim": "a  claim\nsplit", "failure": "x → y", "id": "forged-1"},
  {"severity": "consider", "path": "src/b.ts", "line": true, "claim": "c", "failure": "f"},
  {"severity": "should", "path": "src/c.ts", "line": 0, "claim": "c", "failure": "f"}]}
JSON
check "a model's findings are stamped into a valid envelope" envelope "$TMP/model.json" "$TMP/env.json"
check "  which the validator accepts" python3 -I "$VALIDATE" "$SCHEMA#envelope" "$TMP/env.json"
check "  the reviewer, commit and usage are the job's, not the model's" \
    jqt '.reviewer == {"id":"opus-c1","provider":"anthropic","model":"'"$REVIEW_MODEL"'","family":"anthropic"}
         and .base_sha == "'"$BASE"'" and .usage.cost_usd == 0.25 and .cycle == 1 and .scope == "full"' "$TMP/env.json"
check "  the patch hash is the patch's" jqt '.patch_sha256 == "'"$PATCH_SHA"'"' "$TMP/env.json"
check "  ids are renumbered under the reviewer" jqt '[.findings[].id] == ["opus-c1-1","opus-c1-2","opus-c1-3"]' "$TMP/env.json"
check "  text is one line, and a bool or zero line is null" \
    jqt '.findings[0].claim == "a claim split" and .findings[1].line == null and .findings[2].line == null
         and .findings[0].line == 12' "$TMP/env.json"
check "a conflict review stamps cycle \"conflict\"" \
    envelope "$TMP/model.json" "$TMP/envc.json" opus-conflict conflict conflict
check "  as a string" jqt '.cycle == "conflict" and .scope == "conflict"' "$TMP/envc.json"
echo '{"findings": []}' > "$TMP/empty.json"
check "no finding is an empty list, not a refusal" envelope "$TMP/empty.json" "$TMP/env0.json"
echo '{"findings": [{"severity": "blocker", "path": "x"}]}' > "$TMP/badsev.json"
refuses "a severity outside must/should/consider refuses" envelope "$TMP/badsev.json" "$TMP/x.json"
echo '[]' > "$TMP/notobj.json"
refuses "a file with no findings list refuses" envelope "$TMP/notobj.json" "$TMP/x.json"
refuses "an unreadable findings file refuses" envelope "$TMP/missing.json" "$TMP/x.json"
python3 -c 'import json;print(json.dumps({"findings":[{"severity":"must"}]*201}))' > "$TMP/many.json"
refuses "more than 200 findings refuses" envelope "$TMP/many.json" "$TMP/x.json"
# Telemetry never fails a review (downstream-project #173, integration): a run agent-diagnose
# wrote no usage.json for is stamped with every figure unknown.
check "no usage stamps every figure null instead of refusing" stamp envelope --findings-file "$TMP/model.json" \
    --reviewer opus-c1 --cycle 1 --scope full --model m --base "$BASE" --patch "$TMP/agent.patch" \
    --usage "$TMP/nousage.json" --out "$TMP/nousage-env.json"
check "  which the validator accepts" python3 -I "$VALIDATE" "$SCHEMA#envelope" "$TMP/nousage-env.json"
check "  every figure null" jqt '.usage == {"input_tokens":null,"output_tokens":null,"wall_seconds":null,"cost_usd":null}' \
    "$TMP/nousage-env.json"
echo '{"input_tokens":-1,"output_tokens":"5","wall_seconds":true,"cost_usd":0.5}' > "$TMP/badusage.json"
check "a usage figure off the schema is null, the rest kept" stamp envelope --findings-file "$TMP/model.json" \
    --reviewer opus-c1 --cycle 1 --scope full --model m --base "$BASE" --patch "$TMP/agent.patch" \
    --usage "$TMP/badusage.json" --out "$TMP/badusage-env.json"
check "  as such" jqt '.usage == {"input_tokens":null,"output_tokens":null,"wall_seconds":null,"cost_usd":0.5}' \
    "$TMP/badusage-env.json"

# Paths and texts normalised to the schema, never a refusal.
ROOTDIR="$TMP/checkout"
mkdir -p "$ROOTDIR/src"
cat > "$TMP/paths.json" <<JSON
{"findings": [
  {"severity": "must", "path": "$ROOTDIR/src/a.ts", "line": 1, "claim": "c", "failure": "f"},
  {"severity": "should", "path": "/etc/passwd", "line": 1, "claim": "", "failure": ""},
  {"severity": "should", "path": "../outside.ts", "line": 1, "claim": "c", "failure": "f"},
  {"severity": "consider", "path": "", "line": 1, "claim": "c", "failure": "f"},
  {"severity": "consider", "path": "./src/b.ts", "line": 1, "claim": "c", "failure": "f"},
  {"severity": "consider", "path": "src/x\u0001y.ts", "line": 1, "claim": "c", "failure": "f"}]}
JSON
check "absolute, climbing, empty and control-character paths are stamped, not refused" \
    stamp envelope --findings-file "$TMP/paths.json" --reviewer opus-c1 --cycle 1 --scope full --model m \
    --base "$BASE" --patch "$TMP/agent.patch" --usage "$TMP/usage.json" --root "$ROOTDIR" --out "$TMP/paths-env.json"
check "  into an envelope the validator accepts" python3 -I "$VALIDATE" "$SCHEMA#envelope" "$TMP/paths-env.json"
check "  a path under the checkout made relative, ./ normalised" \
    jqt '.findings[0].path == "src/a.ts" and .findings[4].path == "src/b.ts"' "$TMP/paths-env.json"
check "  a path that cannot be made valid is (no path), the finding kept" \
    jqt '[.findings[1,2,3,5].path] == ["(no path)","(no path)","(no path)","(no path)"] and (.findings | length) == 6' \
    "$TMP/paths-env.json"
check "  an empty claim or failure says so" \
    jqt '.findings[1].claim == "(no claim given)" and .findings[1].failure == "(no failure given)"' "$TMP/paths-env.json"
refuses "a cycle outside 1, 2, 3, conflict refuses" envelope "$TMP/model.json" "$TMP/x.json" opus-c1 4 full
out=$(envelope "$TMP/notobj.json" "$TMP/x.json" 2>&1 >/dev/null)
check "a refusal never quotes the model's file" test "$out" = "refused: the reviewer's file carries no findings list of at most 200 entries"

echo "ledger"
echo '[{"id":"opus-c1-1"},{"id":"opus-c1-2"},{"id":"openrouter-c1-1"}]' > "$TMP/findings.json"
cat > "$TMP/ledger-model.json" <<'JSON'
{"v": 9, "cycle": 3, "entries": [
  {"id": "opus-c1-1", "disposition": "fixed", "reason": "done\nnow", "files": ["a", 3], "duplicate_of": null},
  {"id": "opus-c1-1", "disposition": "refuted", "reason": "second"},
  {"id": "invented-1", "disposition": "fixed", "reason": "x"},
  {"id": "opus-c1-2", "disposition": "ignored", "reason": "x"},
  {"id": "openrouter-c1-1", "disposition": "refuted", "reason": "dup", "duplicate_of": "opus-c1-1"}]}
JSON
ledger() { stamp ledger --model-file "$1" --findings "$TMP/findings.json" --cycle "${3:-1}" --out "$2"; }
check "a model's ledger is normalised" ledger "$TMP/ledger-model.json" "$TMP/ledger.json"
check "  which the validator accepts" python3 -I "$VALIDATE" "$SCHEMA#ledger" "$TMP/ledger.json"
check "  the cycle is the job's" jqt '.cycle == 1 and .v == 1' "$TMP/ledger.json"
check "  an id not handed, a second entry and an unknown disposition are dropped" \
    jqt '[.entries[].id] == ["opus-c1-1","openrouter-c1-1"] and .entries[0].disposition == "fixed"' "$TMP/ledger.json"
check "  files keep strings only, reasons are one line, duplicate_of names a handed id" \
    jqt '.entries[0].files == ["a"] and .entries[0].reason == "done now" and .entries[1].duplicate_of == "opus-c1-1"' \
    "$TMP/ledger.json"
warn=$(ledger "$TMP/ledger-model.json" "$TMP/ledger.json" 2>&1)
check "  an id left out warns that it stays unresolved" grep -q "leaves 1 finding(s) unresolved" <<< "$warn"
cat > "$TMP/ledger-paths.json" <<JSON
{"entries": [
  {"id": "opus-c1-1", "disposition": "fixed", "reason": "", "files": ["$ROOTDIR/src/a.ts", "/etc/passwd", "../x", "", "src/c.ts"]},
  {"id": "opus-c1-2", "disposition": "refuted", "reason": "r", "files": "src/a.ts"}]}
JSON
stamp ledger --model-file "$TMP/ledger-paths.json" --findings "$TMP/findings.json" --cycle 1 --root "$ROOTDIR" \
    --out "$TMP/ledger-paths-out.json" > "$TMP/ledger-paths.log" 2>&1
check "a ledger's paths are relativised or dropped, never a refusal" \
    python3 -I "$VALIDATE" "$SCHEMA#ledger" "$TMP/ledger-paths-out.json"
check "  keeping what can be made valid" jqt '.entries[0].files == ["src/a.ts","src/c.ts"] and .entries[1].files == []' \
    "$TMP/ledger-paths-out.json"
check "  recording how many were dropped" grep -q "named 3 path(s) the schema refuses: dropped" "$TMP/ledger-paths.log"
check "  an empty reason says so" jqt '.entries[0].reason == "(no reason given)"' "$TMP/ledger-paths-out.json"
# A non-string id or duplicate_of is absent, as a non-string path is: never a crash.
cat > "$TMP/ledger-types.json" <<'JSON'
{"entries": [
  {"id": ["opus-c1-1"], "disposition": "fixed", "reason": "r"},
  {"id": "opus-c1-1", "disposition": "fixed", "reason": "r", "duplicate_of": []},
  {"id": "opus-c1-2", "disposition": "refuted", "reason": "r", "duplicate_of": {"a": 1}}]}
JSON
check "a non-string id or duplicate_of is absent, not a crash" ledger "$TMP/ledger-types.json" "$TMP/ledger-types-out.json"
check "  the entry with a list id dropped, a list or object duplicate_of null" \
    jqt '[.entries[] | [.id, .duplicate_of]] == [["opus-c1-1",null],["opus-c1-2",null]]' "$TMP/ledger-types-out.json"
check "  which the validator accepts" python3 -I "$VALIDATE" "$SCHEMA#ledger" "$TMP/ledger-types-out.json"
# A duplicate is filed under its root: a chain is followed to it, and a cycle
# with no root leaves its members roots of their own — so the stamped ledger
# always passes the validator's semantic check, which refuses both.
printf '%s' '[{"id":"opus-c1-1"},{"id":"opus-c1-2"},{"id":"opus-c1-3"},{"id":"opus-c1-4"},{"id":"opus-c1-5"},{"id":"openrouter-c1-1"},{"id":"openrouter-c1-2"},{"id":"openrouter-c1-3"}]' \
    > "$TMP/dup-handed.json"
cat > "$TMP/dup-model.json" <<'JSON'
{"entries": [
  {"id": "opus-c1-1", "disposition": "refuted", "reason": "r", "duplicate_of": "opus-c1-2"},
  {"id": "opus-c1-2", "disposition": "refuted", "reason": "r", "duplicate_of": "opus-c1-3"},
  {"id": "opus-c1-3", "disposition": "refuted", "reason": "r"},
  {"id": "opus-c1-4", "disposition": "refuted", "reason": "r", "duplicate_of": "opus-c1-5"},
  {"id": "opus-c1-5", "disposition": "refuted", "reason": "r", "duplicate_of": "opus-c1-4"},
  {"id": "openrouter-c1-1", "disposition": "refuted", "reason": "r", "duplicate_of": "openrouter-c1-2"},
  {"id": "openrouter-c1-2", "disposition": "refuted", "reason": "r", "duplicate_of": "openrouter-c1-3"},
  {"id": "openrouter-c1-3", "disposition": "refuted", "reason": "r", "duplicate_of": "openrouter-c1-2"}]}
JSON
stamp ledger --model-file "$TMP/dup-model.json" --findings "$TMP/dup-handed.json" --cycle 1 --out "$TMP/dup-out.json"
check "a duplicate chain and duplicate cycles are stamped into a ledger the validator accepts" \
    python3 -I "$VALIDATE" "$SCHEMA#ledger" "$TMP/dup-out.json"
check "  a chain is filed under its root" \
    jqt '[.entries[] | select(.id | IN("opus-c1-1","opus-c1-2","opus-c1-3")) | .duplicate_of] == ["opus-c1-3","opus-c1-3",null]' "$TMP/dup-out.json"
check "  a two-cycle, and a chain into a cycle, leave no duplicate_of" \
    jqt '[.entries[] | select(.id | IN("opus-c1-4","opus-c1-5") or startswith("openrouter-")) | .duplicate_of] | all(. == null)' "$TMP/dup-out.json"
check "  while a plain one-level duplicate is kept as is" \
    jqt '.entries[1].duplicate_of == "opus-c1-1"' "$TMP/ledger.json"
echo '{"entries": "no"}' > "$TMP/ledger-bad.json"
refuses "a ledger with no entries list refuses" ledger "$TMP/ledger-bad.json" "$TMP/x.json"
refuses "no ledger at all refuses" ledger "$TMP/none.json" "$TMP/x.json"
# A carried finding (downstream-project #173, integration): the referee is handed its cycle's
# findings and the earlier ones still open, rendered into one list, and the
# ledger keeps exactly that union.
cat > "$TMP/carry-env.json" <<'JSON'
{"reviewer": {"id": "opus-c2"}, "findings": [{"id": "opus-c2-1", "severity": "should", "path": "a", "claim": "c", "failure": "f"}]}
JSON
cat > "$TMP/carry-in.json" <<'JSON'
{"v": 1, "findings": [{"id": "opus-c1-1", "severity": "must", "path": "a", "claim": "c", "failure": "f",
  "reviewer": "opus-c1", "open_as": "deferred"}]}
JSON
python3 -I "$HERE/agent-review-render" inputs --title T --findings "$TMP/carry-env.json" --carried "$TMP/carry-in.json" \
    --out-md "$TMP/carry.md" --out-json "$TMP/carry-handed.json"
cat > "$TMP/carry-model.json" <<'JSON'
{"entries": [{"id": "opus-c2-1", "disposition": "fixed", "reason": "r", "files": ["a"]},
  {"id": "opus-c1-1", "disposition": "fixed", "reason": "r", "files": ["a"]},
  {"id": "opus-c1-2", "disposition": "fixed", "reason": "r", "files": ["a"]}]}
JSON
check "a ledger answering a carried finding is normalised" stamp ledger --model-file "$TMP/carry-model.json" \
    --findings "$TMP/carry-handed.json" --cycle 2 --out "$TMP/carry-ledger.json"
check "  keeping exactly the handed union: the cycle's id and the carried one, not an earlier id never handed" \
    jqt '[.entries[].id] == ["opus-c2-1","opus-c1-1"]' "$TMP/carry-ledger.json"

echo "manifest and vouch"
mkdir -p "$TMP/cand"
cp "$TMP/agent.patch" "$TMP/cand/agent.patch"
printf 'previous\n' > "$TMP/prev.patch"
check "a good candidate's manifest is stamped" stamp manifest --dir "$TMP/cand" --cycle 2 --base "$BASE" \
    --prev-patch "$TMP/prev.patch" --status good
check "  which the validator accepts" python3 -I "$VALIDATE" "$SCHEMA#manifest" "$TMP/cand/manifest.json"
check "  hashing its patch and the previous one, attribution ok" \
    jqt '.patch_sha256 == "'"$PATCH_SHA"'" and (.prev_patch_sha256 | length) == 64 and .attribution == "ok"
         and .status == "good" and .cycle == 2 and .base_sha == "'"$BASE"'"' "$TMP/cand/manifest.json"
check "a good manifest vouches for its patch on its base" stamp vouch --dir "$TMP/cand" --base "$BASE"
refuses "  but not on another base" stamp vouch --dir "$TMP/cand" --base "$(printf 'b%.0s' $(seq 1 40))"
printf 'changed\n' >> "$TMP/cand/agent.patch"
refuses "  nor once its patch changed" stamp vouch --dir "$TMP/cand" --base "$BASE"
check "an invalid candidate is stamped with its attribution, one line" stamp manifest --dir "$TMP/cand" \
    --cycle 1 --base "$BASE" --prev-patch "$TMP/prev.patch" --status invalid --attribution $'a path\nno lot owns'
check "  as invalid" jqt '.status == "invalid" and .attribution == "a path no lot owns"' "$TMP/cand/manifest.json"
refuses "  and never vouched for" stamp vouch --dir "$TMP/cand" --base "$BASE"
check "a conflict resolution's manifest is stamped cycle \"conflict\"" stamp manifest --dir "$TMP/cand" \
    --cycle conflict --base "$BASE" --prev-patch "$TMP/prev.patch" --status good
check "  as a string" jqt '.cycle == "conflict"' "$TMP/cand/manifest.json"
refuses "a status outside good/invalid refuses" stamp manifest --dir "$TMP/cand" --cycle 1 --base "$BASE" \
    --prev-patch "$TMP/prev.patch" --status fine
refuses "no previous patch refuses" stamp manifest --dir "$TMP/cand" --cycle 1 --base "$BASE" \
    --prev-patch "$TMP/none.patch" --status good
refuses "no manifest does not vouch" stamp vouch --dir "$TMP" --base "$BASE"
refuses "an unknown mode refuses" stamp sign --dir "$TMP"

echo
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
