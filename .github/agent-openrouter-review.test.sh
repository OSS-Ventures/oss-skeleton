#!/usr/bin/env bash
# Run agent-openrouter-review against a local fake OpenRouter and check what it
# sends, what it writes, and what it refuses to leak. No network beyond
# 127.0.0.1, no real key.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$HERE/agent-openrouter-review"
TMP=$(mktemp -d)
# The script reads the model allowlist that sits BESIDE it, so the suite runs a
# copy beside a fixture allowlist; the shipped pair is exercised once, below.
mkdir -p "$TMP/bin"
cp "$REAL" "$TMP/bin/agent-openrouter-review"
cp "$HERE/agent-neutralise" "$TMP/bin/agent-neutralise"  # it loads the shared rules from beside itself
printf '# fixture\nvendor/first-model\ntest/model-x  # trailing comment\n' > "$TMP/bin/agent-openrouter-models"
SCRIPT="$TMP/bin/agent-openrouter-review"
SERVER_PID=""
trap '[ -n "$SERVER_PID" ] && { kill "$SERVER_PID"; wait "$SERVER_PID"; } 2>/dev/null; rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# The fake: one request at a time, recorded to last-request.json, answered
# according to the mode file. The 401 answer echoes the Authorization header
# back, so the redaction is tested against the key itself.
cat > "$TMP/server.py" <<'PY'
import http.server, json, pathlib, sys
tmp = pathlib.Path(sys.argv[1])

class Fake(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        (tmp / "last-request.json").write_text(json.dumps({
            "path": self.path, "headers": dict(self.headers), "body": body}))
        mode = (tmp / "mode").read_text().strip()
        if mode == "ok":
            model = json.loads(body)["model"]
            out = json.dumps({"model": model + "-served", "choices": [{"message": {
                "content": "Must fix: nothing.\n\nÀ corriger : rien."}}],
                "usage": {"prompt_tokens": 12, "completion_tokens": 34}})
            code = 200
        elif mode == "reply":
            # Content from reply.txt, and the model from reply-model when it
            # exists, else the one requested.
            model = json.loads(body)["model"]
            if (tmp / "reply-model").exists():
                model = (tmp / "reply-model").read_text()
            out = json.dumps({"model": model, "choices": [{"message": {
                "content": (tmp / "reply.txt").read_text(encoding="utf-8")}}]})
            code = 200
        elif mode == "unauthorised":
            out = json.dumps({"error": {"message": "bad key " + self.headers.get("Authorization", ""),
                                        "code": 401}})
            code = 401
        elif mode == "fence":
            out = "upstream said:\n```\n![x](https://e.invalid/i.png) <img src=x>\n```` done\n"
            code = 500
        elif mode == "leak":
            out = json.dumps({"error": {"message": "echoed sk-ant-api03-LEAKED_fixture and sk-or-v1-OTHER_fixture"}})
            code = 500
        else:
            out, code = "this is not json", 200
        data = out.encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

srv = http.server.HTTPServer(("127.0.0.1", 0), Fake)
(tmp / "port.tmp").write_text(str(srv.server_address[1]))
(tmp / "port.tmp").rename(tmp / "port")
srv.serve_forever()
PY
python3 -I "$TMP/server.py" "$TMP" & SERVER_PID=$!
for _ in $(seq 1 50); do [ -s "$TMP/port" ] && break; sleep 0.1; done
BASE="http://127.0.0.1:$(cat "$TMP/port")"

# A checkout: AGENTS.md, one file the patch touches, one outside it, and a
# symlink leaving it.
CO="$TMP/checkout"
mkdir -p "$CO/front-end/src"
echo "AGENTS_RULES_MARKER" > "$CO/AGENTS.md"
echo "export const CURRENT_CONTENT_MARKER = 1;" > "$CO/front-end/src/x.ts"
echo "OUTSIDE_SECRET_MARKER" > "$TMP/outside.txt"
ln -s ../outside.txt "$CO/escape.txt"
cat > "$TMP/agent.patch" <<'EOF'
diff --git a/front-end/src/x.ts b/front-end/src/x.ts
--- a/front-end/src/x.ts
+++ b/front-end/src/x.ts
@@ -1 +1 @@
-export const CURRENT_CONTENT_MARKER = 1;
+export const CURRENT_CONTENT_MARKER = 2; // PATCH_MARKER
diff --git a/front-end/src/new.ts b/front-end/src/new.ts
--- /dev/null
+++ b/front-end/src/new.ts
@@ -0,0 +1 @@
+export const y = 1;
EOF
cat > "$TMP/traversal.patch" <<'EOF'
--- a/../outside.txt
+++ b/../../etc/passwd
+++ b/../outside.txt
+++ b/escape.txt
@@ -1 +1 @@
-x
+y
EOF
echo "ISSUE_BODY_MARKER: make x two" > "$TMP/issue.md"

KEY="sk-or-""v1-fake""Key_for_tests"
# The runner's own GITHUB_REPOSITORY and OPENROUTER_REVIEW_MODEL are unset
# first, so a case passes the same way locally and in CI. SCRIPT_UNDER_TEST and
# BRIEFS override the script and add the lot-briefs argument.
run() {  # <name> <mode> <patch> [-u VAR…] [VAR=value…] → $TMP/<name>.{rc,out,err,md,gho}, $TMP/<name>/review.md
    local name=$1 mode=$2 patch=$3; shift 3
    local script=${SCRIPT_UNDER_TEST:-$SCRIPT} extra=()
    [ -n "${BRIEFS:-}" ] && extra=("$BRIEFS")
    echo "$mode" > "$TMP/mode"
    rm -f "$TMP/last-request.json"
    (cd "$CO" && env -u GITHUB_REPOSITORY -u OPENROUTER_REVIEW_MODEL "$@" OPENROUTER_BASE_URL="$BASE" \
        GITHUB_STEP_SUMMARY="$TMP/$name.md" GITHUB_OUTPUT="$TMP/$name.gho" \
        python3 -I "$script" "$patch" "$TMP/issue.md" "$TMP/$name/review.md" ${extra[@]+"${extra[@]}"} \
        >"$TMP/$name.out" 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
    [ -f "$TMP/last-request.json" ] && cp "$TMP/last-request.json" "$TMP/$name.req"
    return 0
}
body() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["body"])' "$1"; }
content() { python3 -I -c 'import json,sys; print(json.loads(json.load(open(sys.argv[1]))["body"])["messages"][1]["content"])' "$1"; }
# stdin carries x.ts's BODY under its heading — not merely its heading, which
# the "was left out" note repeats — and no note saying it was left out.
has_file_body() {
    python3 -I -c 'import sys; c = sys.stdin.read(); h = "## Current content of front-end/src/x.ts (before the patch)"
assert h + "\n\n````\nexport const CURRENT_CONTENT_MARKER = 1;\n" in c, "no file body"
assert "front-end/src/x.ts (before the patch) was left out" not in c, "left out"'
}

echo "agent-openrouter-review:"

run none ok "$TMP/agent.patch" -u OPENROUTER_API_KEY
check "no key exits 0" grep -qx 0 "$TMP/none.rc"
check "no key writes no review" test ! -e "$TMP/none/review.md"
check "no key says it is not configured" grep -q 'not configured: set the OPENROUTER_API_KEY secret' "$TMP/none.out"
check "no key says so in the job summary" grep -q 'not configured' "$TMP/none.md"
check "no key sends no request" test ! -e "$TMP/none.req"
check "no key sets no reviewed output" test ! -s "$TMP/none.gho"

run ok ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=test/model-x
check "a review exits 0" grep -qx 0 "$TMP/ok.rc"
check "a served model that differs from the request is not printed" bash -c "grep -q 'model \`test/model-x\`' '$TMP/ok/review.md' && ! grep -q 'served' '$TMP/ok/review.md'"
check "the review carries the reply" grep -q 'À corriger : rien.' "$TMP/ok/review.md"
check "the request goes to /chat/completions" python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))["path"] == "/chat/completions"' "$TMP/ok.req"
check "the request carries a bearer Authorization" python3 -I -c 'import json,sys; h=json.load(open(sys.argv[1]))["headers"]; assert h["Authorization"] == "Bearer " + sys.argv[2]' "$TMP/ok.req" "$KEY"
check "the model from the environment is honoured" bash -c "$(declare -f body); body '$TMP/ok.req' | grep -q '\"model\": \"test/model-x\"'"
check "the request carries the patch" bash -c "$(declare -f body); body '$TMP/ok.req' | grep -q PATCH_MARKER"
check "the request carries the issue" bash -c "$(declare -f body); body '$TMP/ok.req' | grep -q ISSUE_BODY_MARKER"
check "the request carries AGENTS.md" bash -c "$(declare -f body); body '$TMP/ok.req' | grep -q AGENTS_RULES_MARKER"
check "the request carries a touched file's current content" bash -c "$(declare -f content has_file_body); content '$TMP/ok.req' | has_file_body"
check "the job summary names the model and the tokens" bash -c "grep -q 'test/model-x' '$TMP/ok.md' && ! grep -q 'served' '$TMP/ok.md' && grep -q '| 12 | 34 |' '$TMP/ok.md'"
check "a review sets reviewed=true for publish" grep -qx 'reviewed=true' "$TMP/ok.gho"
check "the key never reaches the review or the summary" bash -c "! grep -rqF '$KEY' '$TMP/ok' '$TMP/ok.md' '$TMP/ok.out' '$TMP/ok.err'"

run default ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=
check "an empty model variable falls back to the allowlist's first entry" bash -c "$(declare -f body); body '$TMP/default.req' | grep -q '\"model\": \"vendor/first-model\"'"

run unauth unauthorised "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a 401 exits 1" grep -qx 1 "$TMP/unauth.rc"
check "a 401 shows the status" grep -q 'HTTP 401' "$TMP/unauth.err"
check "a 401 shows the response body" grep -q 'bad key' "$TMP/unauth.err"
check "a 401 reaches the job summary" grep -q 'bad key' "$TMP/unauth.md"
check "a 401 never prints the key" bash -c "! grep -qF '$KEY' '$TMP/unauth.err' '$TMP/unauth.out' '$TMP/unauth.md'"
check "a 401 writes no review" test ! -e "$TMP/unauth/review.md"

# The failure summary fences the error text; a backtick run in it as long as
# the fence would close it early and render the rest — an image included — as
# markdown. The fence is longer than any run, and the words still show.
run fence fence "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a failure whose text carries a backtick run exits 1" grep -qx 1 "$TMP/fence.rc"
check "…is fenced by a run longer than any in it, closed only at the end" python3 -I -c '
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
start = next(i for i, l in enumerate(lines) if l.startswith("```"))
fence = lines[start]
assert set(fence) == {"`"} and len(fence) >= 5, fence
closers = [i for i, l in enumerate(lines) if i > start and set(l.strip()) == {"`"} and len(l.strip()) >= len(fence)]
assert closers == [max(i for i, l in enumerate(lines) if l)], closers
assert "![x](https://e.invalid/i.png)" in "\n".join(lines[start:closers[0]])
' "$TMP/fence.md"
run plainfail unauthorised "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "…and a failure with no backtick keeps the three-backtick fence" bash -c "grep -qx '\`\`\`' '$TMP/plainfail.md' && grep -q 'bad key' '$TMP/plainfail.md'"

run traversal ok "$TMP/traversal.patch" OPENROUTER_API_KEY="$KEY"
check "a traversal patch still reviews" grep -qx 0 "$TMP/traversal.rc"
check "a ../ path is never read" bash -c "$(declare -f body); ! body '$TMP/traversal.req' | grep -q OUTSIDE_SECRET_MARKER"
check "/etc/passwd is never read" bash -c "$(declare -f body); ! body '$TMP/traversal.req' | grep -q 'root:'"
# git refuses this patch (exit 128: a fragment without a header), so its
# headers are the attacker's text and no file it names is read at all.
check "git refuses the traversal patch" bash -c "cd '$CO' && git apply --numstat -z '$TMP/traversal.patch'; [ \$? = 128 ]"
check "a patch git refuses pulls no file in, not even one inside the checkout" bash -c "$(declare -f content); c=\"\$(content '$TMP/traversal.req')\"; ! echo \"\$c\" | grep -q -e OUTSIDE_SECRET_MARKER -e 'Current content of' -e 'was not read'"
check "…and says so to the reviewer" bash -c "$(declare -f content); content '$TMP/traversal.req' | grep -qF 'git could not parse this patch, so no file content is included'"
check "…and on stderr, without claiming a fallback" bash -c "grep -q 'git could not parse' '$TMP/traversal.err' && ! grep -q fallback '$TMP/traversal.err'"
# The same refusal with a file inside the checkout named: still nothing read.
printf '%s\n' '--- a/front-end/src/x.ts' '+++ b/front-end/src/x.ts' '@@ -1 +1 @@' '-a' '+b' 'garbage' '@@ -9 +9 @@' > "$TMP/rejected.patch"
check "git refuses that one too" bash -c "cd '$CO' && git apply --numstat -z '$TMP/rejected.patch'; [ \$? = 128 ]"
run rejected ok "$TMP/rejected.patch" OPENROUTER_API_KEY="$KEY"
check "a git-rejected patch naming a real file still reviews" grep -qx 0 "$TMP/rejected.rc"
check "…without that file's content" bash -c "$(declare -f content); ! content '$TMP/rejected.req' | grep -q CURRENT_CONTENT_MARKER"

# A removed `-- a/x` line inside a hunk reads like a file header.
echo "PRIVATE_BODY_MARKER" > "$CO/private-notes.txt"
printf '%s\n' 'diff --git a/x b/x' '--- a/x' '+++ b/x' '@@ -1,2 +1,1 @@' '--- a/private-notes.txt' ' kept' > "$TMP/hunk.patch"
run hunk ok "$TMP/hunk.patch" OPENROUTER_API_KEY="$KEY"
check "a header-shaped line inside a hunk pulls no file in" bash -c "$(declare -f body); ! body '$TMP/hunk.req' | grep -q PRIVATE_BODY_MARKER"
check "the request refuses providers that train on the content" bash -c "$(declare -f body); body '$TMP/ok.req' | grep -q '\"data_collection\": \"deny\"'"

# A key pasted with its newline must fail cleanly, never in a traceback.
run nlkey ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY
"
check "a key with a newline exits 1" grep -qx 1 "$TMP/nlkey.rc"
check "a key with a newline sends nothing" test ! -e "$TMP/nlkey.req"
check "a key with a newline is never printed" bash -c "! grep -qF '$KEY' '$TMP/nlkey.err' '$TMP/nlkey.out' '$TMP/nlkey.md'"
check "a key with a newline is not a traceback" bash -c "! grep -q Traceback '$TMP/nlkey.err'"

# Epic mode: the lot briefs route read ride along with the epic's body, and a
# directory that does not exist — every run outside epic mode — adds nothing.
mkdir -p "$TMP/briefs"
echo "LOT_BRIEF_MARKER_12" > "$TMP/briefs/12.md"
echo "LOT_BRIEF_MARKER_9" > "$TMP/briefs/9.md"
ln -s ../outside.txt "$TMP/briefs/13.md"
echo ok > "$TMP/mode"; rm -f "$TMP/last-request.json"
(cd "$CO" && env OPENROUTER_API_KEY="$KEY" OPENROUTER_BASE_URL="$BASE" GITHUB_STEP_SUMMARY="$TMP/briefs.md" \
    python3 -I "$SCRIPT" "$TMP/agent.patch" "$TMP/issue.md" "$TMP/briefsout/review.md" "$TMP/briefs" \
    >/dev/null 2>&1)
cp "$TMP/last-request.json" "$TMP/briefs.req" 2>/dev/null
check "an epic's lot briefs reach the second reviewer" bash -c "$(declare -f body); body '$TMP/briefs.req' | grep -q LOT_BRIEF_MARKER_12"
check "…each named by its issue, in issue order" bash -c "$(declare -f body); body '$TMP/briefs.req' | tr '\n' ' ' | grep -q 'Lot brief #9.*Lot brief #12'"
check "…and a symbolic link among them is not followed" bash -c "$(declare -f body); ! body '$TMP/briefs.req' | grep -q OUTSIDE_SECRET_MARKER"
rm -f "$TMP/last-request.json"
(cd "$CO" && env OPENROUTER_API_KEY="$KEY" OPENROUTER_BASE_URL="$BASE" GITHUB_STEP_SUMMARY="$TMP/nobriefs.md" \
    python3 -I "$SCRIPT" "$TMP/agent.patch" "$TMP/issue.md" "$TMP/nobriefs/review.md" "$TMP/absent-dir" \
    >/dev/null 2>&1)
echo $? > "$TMP/nobriefs.rc"
check "a lot-briefs directory that does not exist adds nothing and still reviews" bash -c "grep -qx 0 '$TMP/nobriefs.rc' && ! python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[\"body\"])' '$TMP/last-request.json' | grep -q 'Lot brief'"

run junk malformed "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a malformed reply exits 1" grep -qx 1 "$TMP/junk.rc"
check "a malformed reply shows the body" grep -q 'this is not json' "$TMP/junk.err"
check "a malformed reply writes no review" test ! -e "$TMP/junk/review.md"

# Any key-shaped string a provider echoes is redacted, not only our own key.
run leak leak "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "an echoed sk-ant- key is redacted" bash -c "grep -q 'sk-ant-\[redacted\]' '$TMP/leak.err' && ! grep -qr 'LEAKED_fixture' '$TMP/leak.err' '$TMP/leak.md'"
check "an echoed sk-or- key is redacted" bash -c "! grep -qr 'OTHER_fixture' '$TMP/leak.err' '$TMP/leak.md'"

# --- X-Title: named after this repository, never another project ------------
title() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["headers"].get("X-Title", ""))' "$1"; }

run titled ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY=acme/widgets
check "X-Title names the repository the run belongs to" bash -c "$(declare -f title); [ \"\$(title '$TMP/titled.req')\" = 'acme/widgets agent review' ]"
check "X-Title names no other project" bash -c "$(declare -f title); ! title '$TMP/titled.req' | grep -qi downstream-project"
check "…nor does the request body" bash -c "$(declare -f body); ! body '$TMP/titled.req' | grep -qi downstream-project"
check "without GITHUB_REPOSITORY, X-Title is generic" bash -c "$(declare -f title); [ \"\$(title '$TMP/ok.req')\" = 'agent review' ]"
run badtitle ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY="$(printf 'acme/w\tdgets')"
check "a repository name with a control character falls back to the generic title" bash -c "$(declare -f title); grep -qx 0 '$TMP/badtitle.rc' && [ \"\$(title '$TMP/badtitle.req')\" = 'agent review' ]"
run utftitle ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY="acme/wïdgets"
check "a non-ASCII repository name falls back to the generic title" bash -c "$(declare -f title); grep -qx 0 '$TMP/utftitle.rc' && [ \"\$(title '$TMP/utftitle.req')\" = 'agent review' ]"
run longtitle ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY="acme/$(printf 'w%.0s' $(seq 1 300))"
check "a very long repository name is clipped, and still says agent review" bash -c "$(declare -f title); t=\"\$(title '$TMP/longtitle.req')\"; [ \${#t} -le 120 ] && [ \"\${t% agent review}\" != \"\$t\" ]"

# --- the review model comes from the allowlist beside the script -----------
run unsetmodel ok "$TMP/agent.patch" -u OPENROUTER_REVIEW_MODEL OPENROUTER_API_KEY="$KEY"
check "an unset model variable uses the allowlist's first entry" bash -c "$(declare -f body); body '$TMP/unsetmodel.req' | grep -q '\"model\": \"vendor/first-model\"'"
check "…and reviews" grep -qx 'reviewed=true' "$TMP/unsetmodel.gho"

run offlist ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=vendor/not-listed
check "an off-list model exits 1: a refused review is a visible failure" grep -qx 1 "$TMP/offlist.rc"
check "an off-list model sends no request" test ! -e "$TMP/offlist.req"
check "an off-list model writes no review" test ! -e "$TMP/offlist/review.md"
check "an off-list model sets no reviewed output" bash -c "! grep -q reviewed '$TMP/offlist.gho'"
check "the refusal names the variable, the value and the allowlist" bash -c "grep -q OPENROUTER_REVIEW_MODEL '$TMP/offlist.err' && grep -q 'vendor/not-listed' '$TMP/offlist.err' && grep -q agent-openrouter-models '$TMP/offlist.err'"
check "the refusal reaches the job summary as a failure" bash -c "grep -q 'failed' '$TMP/offlist.md' && grep -q OPENROUTER_REVIEW_MODEL '$TMP/offlist.md'"
check "an off-list model is not a traceback" bash -c "! grep -q Traceback '$TMP/offlist.err'"

# The allowlist is the one beside the script, never one in the working directory.
mkdir -p "$CO/.github"
printf 'evil/cwd-model\n' > "$CO/.github/agent-openrouter-models"
printf 'evil/cwd-model\n' > "$CO/agent-openrouter-models"
run cwdmodel ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=evil/cwd-model
check "an allowlist in the working directory grants nothing" bash -c "grep -qx 1 '$TMP/cwdmodel.rc' && test ! -e '$TMP/cwdmodel.req'"
run cwddefault ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "…nor supplies the default" bash -c "$(declare -f body); body '$TMP/cwddefault.req' | grep -q '\"model\": \"vendor/first-model\"'"
rm -rf "$CO/.github" "$CO/agent-openrouter-models"

mkdir -p "$TMP/lonely" "$TMP/malformed"
cp "$REAL" "$TMP/lonely/agent-openrouter-review"
cp "$HERE/agent-neutralise" "$TMP/lonely/"
cp "$REAL" "$TMP/malformed/agent-openrouter-review"
cp "$HERE/agent-neutralise" "$TMP/malformed/"
printf 'vendor/ok\nnot a model id\n' > "$TMP/malformed/agent-openrouter-models"
SCRIPT_UNDER_TEST="$TMP/lonely/agent-openrouter-review" run noallow ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a missing allowlist fails, exit 1, nothing sent or written" bash -c "grep -qx 1 '$TMP/noallow.rc' && test ! -e '$TMP/noallow.req' && test ! -e '$TMP/noallow/review.md' && ! grep -q reviewed '$TMP/noallow.gho' && grep -q 'could not be read' '$TMP/noallow.err'"
SCRIPT_UNDER_TEST="$TMP/malformed/agent-openrouter-review" run badallow ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a malformed allowlist fails, exit 1, nothing sent or written" bash -c "grep -qx 1 '$TMP/badallow.rc' && test ! -e '$TMP/badallow.req' && test ! -e '$TMP/badallow/review.md' && ! grep -q reviewed '$TMP/badallow.gho' && grep -q 'malformed entry' '$TMP/badallow.err'"
mkdir -p "$TMP/emptyallow"
cp "$REAL" "$TMP/emptyallow/agent-openrouter-review"
cp "$HERE/agent-neutralise" "$TMP/emptyallow/"
printf '# nothing but a comment\n\n' > "$TMP/emptyallow/agent-openrouter-models"
SCRIPT_UNDER_TEST="$TMP/emptyallow/agent-openrouter-review" run emptyallow ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "an empty allowlist fails, exit 1, nothing sent or written" bash -c "grep -qx 1 '$TMP/emptyallow.rc' && test ! -e '$TMP/emptyallow.req' && test ! -e '$TMP/emptyallow/review.md' && ! grep -q reviewed '$TMP/emptyallow.gho' && grep -q 'names no model' '$TMP/emptyallow.err'"
SCRIPT_UNDER_TEST="$REAL" run shipped ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "the shipped allowlist defaults the reviewer to openai/gpt-5.3-codex" bash -c "$(declare -f body); body '$TMP/shipped.req' | grep -q '\"model\": \"openai/gpt-5.3-codex\"'"
run offnokey ok "$TMP/agent.patch" -u OPENROUTER_API_KEY OPENROUTER_REVIEW_MODEL=vendor/not-listed
check "without a key, an off-list model still reads as not configured, exit 0" bash -c "grep -q 'not configured' '$TMP/offnokey.out' && grep -qx 0 '$TMP/offnokey.rc'"

# --- the context budget keeps room for AGENTS.md and the touched files ----
# Fixtures that exhausted the budget before: twelve full-size lot briefs, and a
# patch at its cap with a very large AGENTS.md.
big() {  # <marker> <chars> → a text of about <chars> starting with <marker>
    python3 -I -c 'import sys; m, n = sys.argv[1], int(sys.argv[2]); sys.stdout.write(m + "\n" + ("x" * 79 + "\n") * (n // 80))' "$1" "$2"
}
mkdir -p "$TMP/epic"
for n in 1 2 3 4 5 6 7 8 9 10 11 12; do big "EPIC_BRIEF_MARKER_$n" 70000 > "$TMP/epic/$n.md"; done
BRIEFS="$TMP/epic" run epic ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "an epic that fills the budget with briefs still reviews" grep -qx 0 "$TMP/epic.rc"
check "…AGENTS.md still reaches the reviewer" bash -c "$(declare -f content); content '$TMP/epic.req' | grep -q AGENTS_RULES_MARKER"
check "…and so does the touched file's current content" bash -c "$(declare -f content has_file_body); content '$TMP/epic.req' | has_file_body"
check "…and so does the patch" bash -c "$(declare -f content); content '$TMP/epic.req' | grep -q PATCH_MARKER"
check "…the first brief still rides along" bash -c "$(declare -f content); content '$TMP/epic.req' | grep -q EPIC_BRIEF_MARKER_1\$"
check "…the briefs that no longer fit are named as left out" bash -c "$(declare -f content); content '$TMP/epic.req' | grep -q 'Lot brief #12 was left out'"
check "…the context stays inside its cap, headings and notes included" python3 -I -c 'import json,sys; c=json.loads(json.load(open(sys.argv[1]))["body"])["messages"][1]["content"]; assert len(c) <= 600000, len(c)' "$TMP/epic.req"
check "…the review says its context was cut" grep -q 'truncated or incomplete context' "$TMP/epic/review.md"
check "…and so does the job summary" grep -q 'truncated or incomplete context' "$TMP/epic.md"

cp "$CO/AGENTS.md" "$TMP/agents.bak"
big AGENTS_RULES_MARKER 400000 > "$CO/AGENTS.md"
{ cat "$TMP/agent.patch"; echo "diff --git a/pad b/pad"; echo "--- /dev/null"; echo "+++ b/pad"; echo "@@ -0,0 +1 @@"; big "+PAD" 500000; } > "$TMP/huge.patch"
# Two briefs take the budget the patch and AGENTS.md leave, so without the
# file reserve the touched file would be the one left out.
mkdir -p "$TMP/two"
for n in 1 2; do big "TWO_BRIEF_MARKER_$n" 60000 > "$TMP/two/$n.md"; done
BRIEFS="$TMP/two" run huge ok "$TMP/huge.patch" OPENROUTER_API_KEY="$KEY"
check "a patch at its cap beside a huge AGENTS.md and briefs keeps the touched file" bash -c "$(declare -f content has_file_body); content '$TMP/huge.req' | has_file_body"
check "…keeps AGENTS.md, cut to its own cap" bash -c "$(declare -f content); c=\"\$(content '$TMP/huge.req')\"; echo \"\$c\" | grep -q AGENTS_RULES_MARKER && echo \"\$c\" | grep -q 'AGENTS.md was truncated'"
check "…and says the patch was cut" bash -c "$(declare -f content); content '$TMP/huge.req' | grep -q 'Patch was truncated'"
cp "$TMP/agents.bak" "$CO/AGENTS.md"

# Allowed: a reserve the touched files do not need goes to the briefs, and a
# context that fits is sent whole, with no truncation said anywhere.
mkdir -p "$TMP/wide"
for n in 1 2 3 4 5 6 7 8; do big "WIDE_BRIEF_MARKER_$n" 59000 > "$TMP/wide/$n.md"; done
printf '%s\n' 'diff --git a/brand-new.ts b/brand-new.ts' '--- /dev/null' '+++ b/brand-new.ts' '@@ -0,0 +1 @@' '+export const z = 1;' > "$TMP/new-only.patch"
BRIEFS="$TMP/wide" run wide ok "$TMP/new-only.patch" OPENROUTER_API_KEY="$KEY"
check "an unused file reserve lets every brief in whole" bash -c "$(declare -f content); c=\"\$(content '$TMP/wide.req')\"; echo \"\$c\" | grep -q WIDE_BRIEF_MARKER_8 && ! echo \"\$c\" | grep -q 'Truncation and omissions'"
check "a context that fits says nothing about truncation" bash -c "! grep -q 'truncated' '$TMP/ok/review.md' && ! grep -q 'truncated' '$TMP/ok.md'"
check "…and carries no truncation section" bash -c "$(declare -f content); ! content '$TMP/ok.req' | grep -q 'Truncation and omissions'"

# --- file headers are read only off lines git ends: at "\n" ---------------
# str.splitlines() also ends a line at \r, \f, \x1c-\x1e, \x85, U+2028 and
# U+2029, so an ADDED line carrying one of them could fake a header.
echo "PRIVATE_TXT_MARKER" > "$CO/private.txt"
mkdir -p "$CO/.git"
echo "GIT_CONFIG_MARKER" > "$CO/.git/config"
for sep in 0d 0c 1c 85 2028; do
    python3 -I -c 'import sys; s = chr(int(sys.argv[1], 16))
sys.stdout.buffer.write(("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b" + s
    + "diff --git a/q b/q" + s + "+++ b/private.txt" + s + "+++ b/.git/config\n").encode("utf-8"))' "$sep" > "$TMP/sep.patch"
    run sep ok "$TMP/sep.patch" OPENROUTER_API_KEY="$KEY"
    check "an added line with separator U+$sep fakes no header" bash -c "$(declare -f content); grep -qx 0 '$TMP/sep.rc' && ! content '$TMP/sep.req' | grep -q -e PRIVATE_TXT_MARKER -e GIT_CONFIG_MARKER"
    check "…and git, not the fallback, parsed it (U+$sep)" bash -c "! grep -q fallback '$TMP/sep.err'"
done
printf '%s\n' 'diff --git a/.git/config b/.git/config' '--- a/.git/config' '+++ b/.git/config' \
    'diff --git a/.GIT/config b/.GIT/config' '--- a/.GIT/config' '+++ b/.GIT/config' '@@ -1 +1 @@' '-a' '+b' > "$TMP/gitdir.patch"
run gitdir ok "$TMP/gitdir.patch" OPENROUTER_API_KEY="$KEY"
check "a real header naming .git/ is refused, in any case" bash -c "$(declare -f content); c=\"\$(content '$TMP/gitdir.req')\"; ! echo \"\$c\" | grep -q GIT_CONFIG_MARKER && echo \"\$c\" | grep -q '\`.git/config\` was not read'"
ln -s .git "$CO/gitlink"
printf '%s\n' 'diff --git a/gitlink/config b/gitlink/config' '--- a/gitlink/config' '+++ b/gitlink/config' '@@ -1 +1 @@' '-a' '+b' > "$TMP/gitlink.patch"
run gitlink ok "$TMP/gitlink.patch" OPENROUTER_API_KEY="$KEY"
check "a symlink into .git/ is refused" bash -c "$(declare -f content); c=\"\$(content '$TMP/gitlink.req')\"; ! echo \"\$c\" | grep -q GIT_CONFIG_MARKER && echo \"\$c\" | grep -q 'inside a .git directory'"
rm -f "$CO/gitlink"
printf 'diff --git a/n b/n\n--- a/front-end/src/x.ts\n+++ b/bad\0name\n@@ -1 +1 @@\n-a\n+b\n' > "$TMP/nul.patch"
run nul ok "$TMP/nul.patch" OPENROUTER_API_KEY="$KEY"
# git reads the name up to the NUL; the header parser's refusal is tested
# below, with git hidden.
check "a NUL in a header name is not a traceback" bash -c "$(declare -f content has_file_body); grep -qx 0 '$TMP/nul.rc' && ! grep -q Traceback '$TMP/nul.err' && content '$TMP/nul.req' | has_file_body"
# Allowed: a normal three-file patch, one of them CRLF, brings all three in.
mkdir -p "$CO/three"
for f in a b c; do echo "THREE_BODY_$f" > "$CO/three/$f.txt"; done
{ for f in a b c; do printf 'diff --git a/three/%s.txt b/three/%s.txt\n--- a/three/%s.txt\n+++ b/three/%s.txt\n@@ -1 +1 @@\n-THREE_BODY_%s\r\n+changed\r\n' $f $f $f $f $f; done; } > "$TMP/three.patch"
run three ok "$TMP/three.patch" OPENROUTER_API_KEY="$KEY"
check "a normal three-file patch brings every file's current content" bash -c "$(declare -f content); c=\"\$(content '$TMP/three.req')\"; for f in a b c; do echo \"\$c\" | grep -q \"^THREE_BODY_\$f\$\" || exit 1; done"
rm -rf "$CO/.git" "$CO/three" "$CO/private.txt"

# --- touched paths come from git's own parser: git apply --numstat -z ------
# A pure rename and a mode-only change carry no ---/+++ lines, and a non-ASCII
# name is C-quoted under the default core.quotePath: a header parser sees none.
mkdir -p "$CO/ren"
echo "RENAME_SOURCE_MARKER" > "$CO/ren/old.txt"
echo "MODE_ONLY_MARKER" > "$CO/mode.sh"
echo "UNICODE_NAME_MARKER" > "$CO/ünïcode.txt"
echo "DELETED_FILE_MARKER" > "$CO/gone.txt"
printf '%s\n' 'diff --git a/ren/old.txt b/ren/new.txt' 'similarity index 100%' 'rename from ren/old.txt' 'rename to ren/new.txt' \
    'diff --git a/mode.sh b/mode.sh' 'old mode 100644' 'new mode 100755' \
    'diff --git "a/\303\274n\303\257code.txt" "b/\303\274n\303\257code.txt"' 'index 4ae8ef0..967e095 100644' \
    '--- "a/\303\274n\303\257code.txt"' '+++ "b/\303\274n\303\257code.txt"' '@@ -1 +1 @@' '-UNICODE_NAME_MARKER' '+changed' \
    'diff --git a/gone.txt b/gone.txt' 'deleted file mode 100644' 'index 4bcfe98..0000000' '--- a/gone.txt' '+++ /dev/null' '@@ -1 +0,0 @@' '-DELETED_FILE_MARKER' \
    > "$TMP/gitnames.patch"
run gitnames ok "$TMP/gitnames.patch" OPENROUTER_API_KEY="$KEY"
check "a pure rename brings the pre-image's current content" bash -c "$(declare -f content); grep -qx 0 '$TMP/gitnames.rc' && content '$TMP/gitnames.req' | grep -q '^RENAME_SOURCE_MARKER\$'"
check "a mode-only change brings the file's current content" bash -c "$(declare -f content); content '$TMP/gitnames.req' | grep -q '^MODE_ONLY_MARKER\$'"
check "a C-quoted non-ASCII name brings the file's current content" bash -c "$(declare -f content); content '$TMP/gitnames.req' | grep -q '^UNICODE_NAME_MARKER\$'"
check "a deleted file brings its current content" bash -c "$(declare -f content); content '$TMP/gitnames.req' | grep -q '^DELETED_FILE_MARKER\$'"
# Without git, nothing names the touched paths that git checked, so no file is
# read: the patch's own ---/+++ headers are text the model wrote. The review
# still runs on the diff alone, and says why it carries no file.
mkdir -p "$TMP/nogit"
ln -s "$(command -v python3)" "$TMP/nogit/python3"
run nogit ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" PATH="$TMP/nogit"
check "without git no touched file is read" bash -c "$(declare -f content has_file_body); grep -qx 0 '$TMP/nogit.rc' && ! content '$TMP/nogit.req' | grep -q '^## Current content of'"
check "…and stderr says no file is read" grep -q 'no touched file is read' "$TMP/nogit.err"
check "…and tells the reviewer no file content is included" bash -c "$(declare -f content); content '$TMP/nogit.req' | grep -qF 'git is not on PATH, so no file content is included.'"
check "…while the review itself is still written" test -s "$TMP/nogit/review.md"
check "a normal patch with git carries no parser note" bash -c "$(declare -f content); ! content '$TMP/ok.req' | grep -q -e 'git could not parse' -e 'git is not on PATH'"
check "…and does read the touched file (the allow case)" bash -c "$(declare -f content has_file_body); content '$TMP/ok.req' | has_file_body"
run nogitnul ok "$TMP/nul.patch" OPENROUTER_API_KEY="$KEY" PATH="$TMP/nogit"
check "without git a NUL in a header name reads no file, and is not a traceback" bash -c "$(declare -f content); grep -qx 0 '$TMP/nogitnul.rc' && ! grep -q Traceback '$TMP/nogitnul.err' && ! content '$TMP/nogitnul.req' | grep -q '^## Current content of'"
rm -rf "$CO/ren" "$CO/mode.sh" "$CO/ünïcode.txt" "$CO/gone.txt"
# git strips a /dev/null it did not read as a creation to `dev/null`, as for
# new.ts in agent.patch reversed: that name is never read.
mkdir -p "$CO/dev"
echo "DEVNULL_ARTIFACT_MARKER" > "$CO/dev/null"
run devnull ok "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "git's dev/null artifact pulls no file in" bash -c "$(declare -f content has_file_body); ! content '$TMP/devnull.req' | grep -q DEVNULL_ARTIFACT_MARKER && content '$TMP/devnull.req' | has_file_body"
rm -rf "$CO/dev"

# --- a touched symlink is never followed, even to a file inside the checkout
echo "SYMLINK_TARGET_MARKER" > "$CO/target.txt"
ln -s target.txt "$CO/alias.txt"
printf '%s\n' 'diff --git a/alias.txt b/alias.txt' '--- a/alias.txt' '+++ b/alias.txt' '@@ -1 +1 @@' '-target.txt' '+other.txt' \
    'diff --git a/front-end/src/x.ts b/front-end/src/x.ts' '--- a/front-end/src/x.ts' '+++ b/front-end/src/x.ts' '@@ -1 +1 @@' '-a' '+b' > "$TMP/symlink.patch"
run symlink ok "$TMP/symlink.patch" OPENROUTER_API_KEY="$KEY"
check "a touched symlink's target is never read" bash -c "$(declare -f content); grep -qx 0 '$TMP/symlink.rc' && ! content '$TMP/symlink.req' | grep -q SYMLINK_TARGET_MARKER"
check "…its link value is noted instead" bash -c "$(declare -f content); content '$TMP/symlink.req' | grep -q '\`alias.txt\` is a symbolic link to \`target.txt\`'"
check "…and a regular file beside it is still included" bash -c "$(declare -f content has_file_body); content '$TMP/symlink.req' | has_file_body"
rm -f "$CO/alias.txt" "$CO/target.txt"

# --- a successful review is redacted before it is written ------------------
printf 'Found sk-ant-oat01-AAAA+BBBB/CCCC== and Authorization: Bearer abcDEF123456789.xyz~+/= in a fixture.\nAlso PLAINKEYVALUE_1234 leaked.\n' > "$TMP/reply.txt"
run redact reply "$TMP/agent.patch" OPENROUTER_API_KEY=PLAINKEYVALUE_1234
check "a key shape in the review is redacted, whole token" bash -c "grep -q 'sk-ant-\[redacted\]' '$TMP/redact/review.md' && ! grep -q -e 'AAAA' -e 'BBBB' -e 'CCCC' '$TMP/redact/review.md'"
check "a Bearer value in the review is redacted" bash -c "grep -q 'Bearer \[redacted\]' '$TMP/redact/review.md' && ! grep -q abcDEF123456789 '$TMP/redact/review.md'"
check "the configured key in the review is redacted" bash -c "grep -q '\[redacted\] leaked' '$TMP/redact/review.md' && ! grep -q PLAINKEYVALUE '$TMP/redact/review.md'"
check "…and none of them reaches the job summary" bash -c "! grep -q -e BBBB -e abcDEF123456789 -e PLAINKEYVALUE '$TMP/redact.md'"
printf 'Send a Bearer token, not a task-or-ant- name; the sk- prefix, ask-or-tell and risk-or-reward stay.\n' > "$TMP/reply.txt"
run noredact reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "ordinary text that mentions tokens is not redacted" bash -c "tail -n +3 '$TMP/noredact/review.md' | cmp -s - '$TMP/reply.txt'"

# --- what is written stays inside a GitHub comment -------------------------
python3 -I -c 'import sys; sys.stdout.write("Must fix: huge.\n" + ("y" * 99 + "\n") * 2000)' > "$TMP/reply.txt"
run hugereply reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a 200k reply is clipped to REVIEW_MAX_CHARS" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert len(t) <= 60000, len(t); assert t.rstrip().splitlines()[-1].startswith("_This review was clipped"), t[-200:]' "$TMP/hugereply/review.md"
check "…and still reviews" grep -qx 'reviewed=true' "$TMP/hugereply.gho"
# publish neutralises review.md again before posting it, and every `<` grows
# by three and every mention by one: REVIEW_MAX_CHARS is measured on the
# neutralised text, or a review under it here is over GitHub's 65536 there.
python3 -I -c 'import sys; sys.stdout.write("<@x " * 20000)' > "$TMP/reply.txt"
run growsreply reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
python3 -I "$HERE/agent-neutralise" < "$TMP/growsreply/review.md" > "$TMP/growsreply/posted.md"
check "a reply of < and mentions is inside REVIEW_MAX_CHARS after publish neutralises it" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert len(t) <= 60000, len(t); assert t.rstrip().splitlines()[-1].startswith("_This review was clipped"), t[-200:]' "$TMP/growsreply/posted.md"
check "…because publish's pass changes nothing" cmp -s "$TMP/growsreply/review.md" "$TMP/growsreply/posted.md"
# Well-formed, so git parses it and names every path: a patch git refuses
# would read no file and note nothing per file.
{ for n in $(seq 1 100); do printf 'diff --git a/../omitted-%s b/../omitted-%s\n--- a/../omitted-%s\n+++ b/../omitted-%s\n@@ -1 +1 @@\n-a\n+b\n' "$n" "$n" "$n" "$n"; done; } > "$TMP/many.patch"
run many ok "$TMP/many.patch" OPENROUTER_API_KEY="$KEY"
check "100 omitted files give a capped notes list in the review" bash -c "[ \"\$(grep -c 'resolves outside' '$TMP/many/review.md')\" -eq 20 ] && grep -q 'and 80 more' '$TMP/many/review.md'"
check "…and in the request" bash -c "$(declare -f content); c=\"\$(content '$TMP/many.req')\"; [ \"\$(echo \"\$c\" | grep -c 'resolves outside')\" -eq 20 ] && echo \"\$c\" | grep -q 'and 80 more'"
printf 'Must fix: nothing.\n' > "$TMP/reply.txt"
run shortreply reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a short reply is written unchanged" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert t == "**Second review, through OpenRouter — model `vendor/first-model`** (a comment, never an approval)\n\nMust fix: nothing.\n", repr(t)' "$TMP/shortreply/review.md"

# --- model-written markdown cannot fetch images or ping anyone -------------
printf 'See ![pixel](https://evil.example/p.png?d=x) and ![ref][r].\n<IMG src="https://evil.example/q.png">\nping @octocat and @acme/team, (@someone).\nmail joy@example.com stays.\n' > "$TMP/reply.txt"
run neutral reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "image syntax in the reply is neutralised" bash -c "! grep -q '!\[' '$TMP/neutral/review.md' && grep -qF '!\[pixel]' '$TMP/neutral/review.md' && ! grep -qi '<img' '$TMP/neutral/review.md'"
check "mentions in the reply are neutralised" python3 -I -c 'import re,sys; t = open(sys.argv[1], encoding="utf-8").read(); assert not re.search(r"(^|[^\w])@[A-Za-z0-9]", t), t; assert "@\u200boctocat" in t and "@\u200bacme/team" in t and "(@\u200bsomeone)" in t' "$TMP/neutral/review.md"
check "…but an e-mail address is left alone" grep -qF 'joy@example.com' "$TMP/neutral/review.md"
printf 'ping _@octocat_ and &#x40;acme, <b>bold</b>.\n' > "$TMP/reply.txt"
run hidden reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "the shared rules apply: a hidden mention and raw HTML are neutralised too" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert "ping _@\u200boctocat_ and @\u200bacme, &lt;b>bold&lt;/b>.\n" in t, repr(t)' "$TMP/hidden/review.md"
printf '# Heading\n\n## Must fix\n\n```python\nx = [1]  # a list\n```\n\nSee [the docs](https://example.com/a_b) and `code`.\n\n- item\n' > "$TMP/reply.txt"
run plainmd reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "ordinary markdown passes unchanged" bash -c "tail -n +3 '$TMP/plainmd/review.md' | cmp -s - '$TMP/reply.txt'"
printf 'fine\n' > "$TMP/reply.txt"
printf 'vendor/first-model`) ![x](https://evil.example/' > "$TMP/reply-model"
run tickmodel reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a served model that does not match is replaced by the requested id" bash -c "grep -q 'model \`vendor/first-model\`\*\*' '$TMP/tickmodel/review.md' && ! grep -q evil '$TMP/tickmodel/review.md' && ! grep -q evil '$TMP/tickmodel.md'"
printf 'vendor/first-model' > "$TMP/reply-model"
run samemodel reply "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a served model that matches is printed" grep -q 'model `vendor/first-model`' "$TMP/samemodel/review.md"
rm -f "$TMP/reply-model"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
