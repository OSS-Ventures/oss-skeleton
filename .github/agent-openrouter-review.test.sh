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
cp "$HERE/agent-neutralise" "$HERE/agent-openrouter-paths" "$TMP/bin/"  # it loads both from beside itself
printf '# fixture\nvendor/first-model\ntest/model-x  # trailing comment\nopenai/model-x\ngoogle/model-g\n' > "$TMP/bin/agent-openrouter-models"
SCRIPT="$TMP/bin/agent-openrouter-review"
SERVER_PID=""
SECOND_PID=""
trap 'for pid in $SERVER_PID $SECOND_PID; do { kill "$pid"; wait "$pid"; } 2>/dev/null; done; rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# The fake: one request at a time, recorded to last-request.json, answered
# according to the mode file. Several modes echo the Authorization header
# back, so the redaction is tested against the key itself.
cat > "$TMP/server.py" <<'PY'
import http.server, json, pathlib, sys, time
tmp = pathlib.Path(sys.argv[1])

FINDING = {"severity": "must", "path": "front-end/src/x.ts", "line": 1,
           "claim": "x is two where the issue asks for three.",
           "failure": "reading x after the patch gives 2, not 3"}
USAGE = {"prompt_tokens": 12, "completion_tokens": 34, "cost": 0.0021}


def reply(model, content, usage=None):
    out = {"model": model, "choices": [{"message": {"content": content}}]}
    if usage is not None:
        out["usage"] = usage
    return 200, json.dumps(out)


def ids_of(req):
    return req["response_format"]["json_schema"]["schema"]["properties"]["verdicts"]["items"]["properties"]["id"]["enum"]


def answer(mode, req, auth):
    served = req["model"] + "-served"
    leak = auth.split(" ", 1)[-1] + " and sk-ant-oat01-AAAA+BBBB/CCCC== and Bearer abcDEF123456789.xyz~+/="
    review = lambda findings, summary="s", usage=None: reply(served, json.dumps(
        {"summary": summary, "findings": findings}), usage)
    verdicts = lambda vs, usage=None: reply(served, json.dumps({"verdicts": vs}), usage)
    if mode == "ok":
        return review([FINDING, dict(FINDING, severity="consider", line=None)], "One must.\n\nUn must.", USAGE)
    if mode == "clean":
        return review([], "Nothing.")
    if mode == "text":
        # The summary from reply.txt, and the served model from reply-model when it exists.
        model = (tmp / "reply-model").read_text() if (tmp / "reply-model").exists() else served
        return reply(model, json.dumps({"summary": (tmp / "reply.txt").read_text(encoding="utf-8"), "findings": []}))
    if mode == "leak":
        return review([dict(FINDING, claim="claim " + leak, failure="failure " + leak)], "summary " + leak, USAGE)
    bad = {"severity": dict(FINDING, severity="blocker"), "badline": dict(FINDING, line=0),
           "path-control": dict(FINDING, path="front-end/src/x\u001b[31m.ts"),
           "path-long": dict(FINDING, path="a/" * 250 + "x.ts"), "path-up": dict(FINDING, path="../x.ts"),
           "claim-long": dict(FINDING, claim="c" * 1001), "failure-long": dict(FINDING, failure="f" * 2001)}
    if mode in bad:
        return reply(served, json.dumps({"summary": "s " + auth, "findings": [bad[mode]]}))
    if mode == "too-many":
        return review([FINDING] * 201)
    if mode == "extra-key":
        return reply(served, json.dumps({"summary": "s", "findings": [], "approve": True}))
    if mode == "notjson":
        return reply(served, "this is not json")
    if mode == "anthropic-served":
        return reply("anthropic/claude-x", json.dumps({"summary": "s", "findings": []}))
    if mode == "cost-huge":  # an integer no float can hold
        return review([], usage={"prompt_tokens": 1, "completion_tokens": 1, "cost": 10 ** 400})
    if mode == "tokens-bad":
        return review([], usage={"prompt_tokens": "12", "completion_tokens": -1, "cost": 0.1})
    if mode == "tokens-float":
        return review([], usage={"prompt_tokens": True, "completion_tokens": 3.5})
    if mode in ("cost-negative", "cost-string"):
        return review([], usage={"prompt_tokens": 1, "completion_tokens": 1,
                                 "cost": -0.5 if mode == "cost-negative" else "0.1"})
    if mode == "refute":
        return verdicts(list(reversed([{"id": i, "verdict": ("upheld", "refuted", "needs_human")[n % 3],
                                         "reason": "because %d" % n} for n, i in enumerate(ids_of(req))])), USAGE)
    if mode == "refute-leak":
        return verdicts([{"id": i, "verdict": "refuted", "reason": "reason " + leak} for i in ids_of(req)], USAGE)
    if mode in ("refute-missing", "refute-twice", "refute-stranger", "refute-long"):
        vs = [{"id": i, "verdict": "upheld", "reason": "r"} for i in ids_of(req)]
        vs = {"refute-missing": vs[1:], "refute-twice": vs + vs[:1],
              "refute-stranger": [dict(vs[0], id="made-up-9")] + vs[1:],
              "refute-long": [dict(v, reason="r" * 2001) for v in vs]}[mode]
        return verdicts(vs)
    if mode in ("reject400", "reject404"):
        return int(mode[-3:]), json.dumps({"error": {"message": "No endpoints found that support the requested parameters"}})
    if mode == "unauthorised":
        return 401, json.dumps({"error": {"message": "bad key " + auth}})
    if mode == "fence":
        return 500, "upstream said:\n```\n![x](https://e.invalid/i.png) <img src=x>\n```` done\n"
    if mode == "leak-error":
        return 500, json.dumps({"error": {"message": "echoed sk-ant-api03-LEAKED_fixture and sk-or-v1-OTHER_fixture"}})
    if mode == "slow":
        time.sleep(3)
        return review([], "late")
    raise SystemExit("unknown mode " + mode)


class Fake(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def do_GET(self):  # what a followed redirect would send: recorded, never answered usefully
        (tmp / "last-get.json").write_text(json.dumps({"path": self.path, "headers": dict(self.headers)}))
        self.send_response(404)
        self.end_headers()

    def do_POST(self):
        body = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
        (tmp / "last-request.json").write_text(json.dumps({
            "path": self.path, "headers": dict(self.headers), "body": body}))
        mode = (tmp / "mode").read_text().strip()
        if mode.startswith("redirect-"):  # to the URL in redirect-to, the second server
            self.send_response(int(mode[-3:]))
            self.send_header("Location", (tmp / "redirect-to").read_text().strip())
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        code, out = answer(mode, json.loads(body), self.headers.get("Authorization", ""))
        data = out.encode()
        try:  # a client that timed out has gone
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
        except OSError:
            pass

srv = http.server.HTTPServer(("127.0.0.1", 0), Fake)
(tmp / "port.tmp").write_text(str(srv.server_address[1]))
(tmp / "port.tmp").rename(tmp / "port")
srv.serve_forever()
PY
python3 -I "$TMP/server.py" "$TMP" & SERVER_PID=$!
# Up to a minute for each fake server to bind: make harness runs every suite at
# once, and on a loaded host five seconds was measured not to be enough.
wait_for_port() {
    for _ in $(seq 1 600); do [ -s "$1" ] && return 0; sleep 0.1; done
    echo "  FAIL the fake server never wrote $1"; exit 1
}
wait_for_port "$TMP/port"
BASE="http://127.0.0.1:$(cat "$TMP/port")"
# A second host, where a redirect from the first points: it must never see a request.
mkdir -p "$TMP/second"
echo clean > "$TMP/second/mode"
python3 -I "$TMP/server.py" "$TMP/second" & SECOND_PID=$!
wait_for_port "$TMP/second/port"
echo "http://127.0.0.1:$(cat "$TMP/second/port")/chat/completions" > "$TMP/redirect-to"

# A git repository, as the job's checkout is (base_sha is its HEAD): AGENTS.md,
# files the patches touch, private files none of them does, a marker in
# .git/config, and symbolic links leaving it, staying in it, and into .git.
CO="$TMP/checkout"
mkdir -p "$CO/front-end/src" "$CO/ren" "$CO/realdir" "$CO/three" "$CO/dev"
echo "AGENTS_RULES_MARKER" > "$CO/AGENTS.md"
echo "export const CURRENT_CONTENT_MARKER = 1;" > "$CO/front-end/src/x.ts"
echo "RENAME_SOURCE_MARKER" > "$CO/ren/old.txt"
echo "MODE_ONLY_MARKER" > "$CO/mode.sh"
echo "UNICODE_NAME_MARKER" > "$CO/ünïcode.txt"
echo "DELETED_FILE_MARKER" > "$CO/gone.txt"
echo "PRIVATE_BODY_MARKER" > "$CO/private-notes.txt"
echo "PRIVATE_TXT_MARKER" > "$CO/private.txt"
echo "SYMLINK_TARGET_MARKER" > "$CO/target.txt"
echo "DIR_TARGET_MARKER" > "$CO/realdir/f.txt"
echo "DEVNULL_ARTIFACT_MARKER" > "$CO/dev/null"
for f in a b c; do echo "THREE_BODY_$f" > "$CO/three/$f.txt"; done
python3 -I -c 'print("y" * 70000)' > "$CO/big.txt"
echo "OUTSIDE_SECRET_MARKER" > "$TMP/outside.txt"
git -C "$CO" init -q
git -C "$CO" config skeleton.marker GIT_CONFIG_MARKER
git -C "$CO" add -A
git -C "$CO" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false commit -qm base
HEAD_SHA=$(git -C "$CO" rev-parse HEAD)
ln -s ../outside.txt "$CO/escape.txt"
ln -s target.txt "$CO/alias.txt"
ln -s realdir "$CO/dirlink"
ln -s .git "$CO/gitlink"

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
echo "ISSUE_BODY_MARKER: make x three" > "$TMP/issue.md"
mkdir -p "$TMP/briefs"
# The Opus envelope `refute` challenges.
cat > "$TMP/opus.json" <<EOF
{"v":1,"reviewer":{"id":"opus-c1","provider":"anthropic","model":"claude-opus","family":"anthropic"},
 "cycle":1,"scope":"full","base_sha":"$HEAD_SHA","patch_sha256":"$(printf '0%.0s' $(seq 1 64))",
 "findings":[
  {"id":"opus-c1-1","severity":"must","path":"front-end/src/x.ts","side":"target","line":1,"claim":"FINDING_CLAIM_MARKER","failure":"f"},
  {"id":"opus-c1-2","severity":"should","path":"front-end/src/new.ts","side":"target","line":null,"claim":"c","failure":"f"},
  {"id":"opus-c1-3","severity":"consider","path":"front-end/src/new.ts","side":"target","line":1,"claim":"c","failure":"f"}],
 "usage":{"input_tokens":1,"output_tokens":1,"wall_seconds":1,"cost_usd":null}}
EOF

KEY="sk-or-""v1-fake""Key_for_tests"
# The runner's own GITHUB_REPOSITORY and OPENROUTER_REVIEW_MODEL are unset
# first, so a case passes the same way locally and in CI. SCRIPT_UNDER_TEST,
# BRIEFS and FINDINGS override the script, the briefs dir and refute's input.
# <name> <mode> <review|refute> <patch> [-u VAR…] [VAR=value…] → $TMP/<name>.{rc,out,err,md,req}, out-dir $TMP/<name>/
run() {
    local name=$1 mode=$2 sub=$3 patch=$4; shift 4
    local script=${SCRIPT_UNDER_TEST:-$SCRIPT} extra=(--cycle 1 --briefs "${BRIEFS:-$TMP/briefs}")
    [ "$sub" = refute ] && extra=(--findings "${FINDINGS:-$TMP/opus.json}" --briefs "${BRIEFS:-$TMP/briefs}")
    echo "$mode" > "$TMP/mode"
    rm -f "$TMP/last-request.json"
    (cd "$CO" && env -u GITHUB_REPOSITORY -u OPENROUTER_REVIEW_MODEL "$@" OPENROUTER_BASE_URL="$BASE" \
        GITHUB_STEP_SUMMARY="$TMP/$name.md" python3 -I "$script" "$sub" --patch "$patch" --issue "$TMP/issue.md" \
        --out-dir "$TMP/$name" "${extra[@]}" >"$TMP/$name.out" 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
    [ -f "$TMP/last-request.json" ] && cp "$TMP/last-request.json" "$TMP/$name.req"
    return 0
}
body() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["body"])' "$1"; }
content() { python3 -I -c 'import json,sys; print(json.loads(json.load(open(sys.argv[1]))["body"])["messages"][1]["content"])' "$1"; }
title() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["headers"].get("X-Title", ""))' "$1"; }
req() {  # <name> <python expression over r = the parsed request body>
    python3 -I -c 'import json,sys; r = json.loads(json.load(open(sys.argv[1]))["body"]); assert '"$2"', r' "$TMP/$1.req"
}
only() {  # <dir> <file…>: the directory holds exactly these files
    local dir=$1; shift
    [ "$(cd "$dir" && ls -A | sort | tr '\n' ' ')" = "$(printf '%s\n' "$@" | sort | tr '\n' ' ')" ]
}
nothing() {  # <name>: exit 1, no envelope, no verdicts, no skipped, no traceback
    grep -qx 1 "$TMP/$1.rc" && test ! -e "$TMP/$1/envelope.json" && test ! -e "$TMP/$1/verdicts.json" \
        && test ! -e "$TMP/$1/skipped" && ! grep -q Traceback "$TMP/$1.err"
}
leakfree() {  # <name>: neither the key nor any planted credential tail in anything the run wrote
    ! grep -rqF -e "$KEY" -e BBBB -e CCCC -e abcDEF123456789 "$TMP/$1" "$TMP/$1.md" "$TMP/$1.out" "$TMP/$1.err" 2>/dev/null
}
# stdin carries x.ts's BODY under its heading — not merely its name, which a
# note would repeat.
has_file_body() {
    python3 -I -c 'import sys; c = sys.stdin.read(); h = "## Current content of front-end/src/x.ts (before the patch)"
assert h + "\n\n````\nexport const CURRENT_CONTENT_MARKER = 1;\n" in c, "no file body"'
}
unit() {  # <python statements over m = the script as a module, root = the checkout> [argv…]
    python3 -I -B -c 'import importlib.machinery, os, pathlib, sys
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("r", sys.argv[1]); m = type(sys)("r"); m.__file__ = sys.argv[1]; loader.exec_module(m)
root = pathlib.Path(sys.argv[2]).resolve()
'"$1" "$SCRIPT" "$CO" "${@:2}"
}
big() {  # <marker> <chars> → a text of about <chars> starting with <marker>
    python3 -I -c 'import sys; m, n = sys.argv[1], int(sys.argv[2]); sys.stdout.write(m + "\n" + ("x" * 79 + "\n") * (n // 80))' "$1" "$2"
}
# Envelope v1 and verdicts v1, the frozen seams. The canonical schema
# and validator are .github/agent-review-schema.json and
# .github/agent-review-validate; until both sit beside this suite, a mirror of
# the seam, field by field.
seam_ok() {  # <envelope|verdicts> <file>
    if [ -f "$HERE/agent-review-schema.json" ] && [ -f "$HERE/agent-review-validate" ]; then
        python3 -I "$HERE/agent-review-validate" "$HERE/agent-review-schema.json#$1" "$2"
        return
    fi
    python3 -I - "$1" "$2" <<'PY'
import json, re, sys
kind, doc = sys.argv[1], json.load(open(sys.argv[2]))
def reviewer(r):
    assert set(r) == {"id", "provider", "model", "family"} and r["id"] == "openrouter-c1", r
    assert r["provider"] == "openrouter" and r["family"] in ("openai", "google", "other"), r
    assert re.fullmatch(r"[A-Za-z0-9._:/@+-]{1,200}", r["model"]), r
def usage(u):
    assert set(u) == {"input_tokens", "output_tokens", "wall_seconds", "cost_usd"}, u
    assert all(u[k] is None or (type(u[k]) is int and u[k] >= 0) for k in ("input_tokens", "output_tokens", "wall_seconds"))
    assert u["cost_usd"] is None or (type(u["cost_usd"]) in (int, float) and u["cost_usd"] >= 0)
if kind == "envelope":
    assert set(doc) == {"v", "reviewer", "cycle", "scope", "base_sha", "patch_sha256", "findings", "usage"}, doc
    assert doc["v"] == 1 and doc["cycle"] == 1 and doc["scope"] == "full"
    assert re.fullmatch(r"[0-9a-f]{40}", doc["base_sha"]) and re.fullmatch(r"[0-9a-f]{64}", doc["patch_sha256"])
    reviewer(doc["reviewer"]); usage(doc["usage"])
    assert len(doc["findings"]) <= 200
    for n, f in enumerate(doc["findings"], 1):
        assert set(f) == {"id", "severity", "path", "side", "line", "claim", "failure"}, f
        assert f["id"] == "openrouter-c1-%d" % n and f["severity"] in ("must", "should", "consider")
        assert f["side"] == "target" and 0 < len(f["path"]) <= 500 and ".." not in f["path"].split("/")
        assert 0 < len(f["claim"]) <= 1000 and 0 < len(f["failure"]) <= 2000
        assert f["line"] is None or (type(f["line"]) is int and f["line"] >= 1)
else:
    assert set(doc) == {"v", "by", "verdicts", "usage"} and doc["v"] == 1, doc
    reviewer(doc["by"]); usage(doc["usage"])
    for v in doc["verdicts"]:
        assert set(v) == {"id", "verdict", "reason"} and v["verdict"] in ("upheld", "refuted", "needs_human")
        assert re.fullmatch(r"(opus-c[123]|openrouter-c1|opus-conflict)-[1-9][0-9]{0,3}", v["id"]), v
        assert 0 < len(v["reason"]) <= 2000
PY
}

echo "agent-openrouter-review:"

# --- no key: skipped, exit 0, nothing sent -----------------------------------
for sub in review refute; do
    run "none-$sub" clean "$sub" "$TMP/agent.patch" -u OPENROUTER_API_KEY
    check "$sub: no key exits 0" grep -qx 0 "$TMP/none-$sub.rc"
    check "$sub: no key writes skipped and nothing else" only "$TMP/none-$sub" skipped
    check "$sub: …which says it is not configured" grep -q 'not configured: set the OPENROUTER_API_KEY secret' "$TMP/none-$sub/skipped"
    check "$sub: no key sends no request" test ! -e "$TMP/none-$sub.req"
done
check "no key says so in the job summary" grep -q 'not configured' "$TMP/none-review.md"
run offnokey clean review "$TMP/agent.patch" -u OPENROUTER_API_KEY OPENROUTER_REVIEW_MODEL=vendor/not-listed
check "without a key, an off-list model still reads as not configured, exit 0" bash -c "grep -q 'not configured' '$TMP/offnokey/skipped' && grep -qx 0 '$TMP/offnokey.rc'"
(cd "$CO" && python3 -I "$SCRIPT" "$TMP/agent.patch" "$TMP/issue.md" "$TMP/positional/review.md" >/dev/null 2>&1); echo $? > "$TMP/positional.rc"
check "the old positional comment form is refused with exit 1" bash -c "grep -qx 1 '$TMP/positional.rc' && test ! -e '$TMP/positional'"

# --- a valid envelope -------------------------------------------------------
run ok ok review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=openai/model-x
check "review exits 0" grep -qx 0 "$TMP/ok.rc"
check "review writes envelope.json and review.md, and no skipped" only "$TMP/ok" envelope.json review.md
check "the envelope is a valid envelope v1" seam_ok envelope "$TMP/ok/envelope.json"
check "the envelope carries provider, the allowlisted model it requested, and its family" python3 -I -c 'import json,sys; r = json.load(open(sys.argv[1]))["reviewer"]; assert r == {"id": "openrouter-c1", "provider": "openrouter", "model": "openai/model-x", "family": "openai"}, r' "$TMP/ok/envelope.json"
check "…never the provider-reported model" bash -c "! grep -q served '$TMP/ok/envelope.json' '$TMP/ok/review.md' '$TMP/ok.md'"
check "ids, side, base and patch hash are stamped by the script" python3 -I -c 'import hashlib,json,sys
e = json.load(open(sys.argv[1]))
assert [f["id"] for f in e["findings"]] == ["openrouter-c1-1", "openrouter-c1-2"], e
assert all(f["side"] == "target" for f in e["findings"]) and e["findings"][1]["line"] is None
assert e["base_sha"] == sys.argv[2], e
assert e["patch_sha256"] == hashlib.sha256(open(sys.argv[3], "rb").read()).hexdigest()' "$TMP/ok/envelope.json" "$HEAD_SHA" "$TMP/agent.patch"
check "usage comes from the response: tokens and cost" python3 -I -c 'import json,sys; u = json.load(open(sys.argv[1]))["usage"]; assert (u["input_tokens"], u["output_tokens"], u["cost_usd"]) == (12, 34, 0.0021) and type(u["wall_seconds"]) is int, u' "$TMP/ok/envelope.json"
check "review.md carries the prose and the findings" bash -c "grep -q 'Un must.' '$TMP/ok/review.md' && grep -q 'front-end/src/x.ts:1' '$TMP/ok/review.md'"
check "the request goes to /chat/completions with a bearer key" python3 -I -c 'import json,sys; q = json.load(open(sys.argv[1])); assert q["path"] == "/chat/completions" and q["headers"]["Authorization"] == "Bearer " + sys.argv[2]' "$TMP/ok.req" "$KEY"
check "the request asks for a strict json_schema reply" req ok 'r["response_format"]["type"] == "json_schema" and r["response_format"]["json_schema"]["strict"] is True and r["response_format"]["json_schema"]["schema"]["properties"]["findings"]["maxItems"] == 200'
check "…from a provider that honours it (require_parameters)" req ok 'r["provider"]["require_parameters"] is True'
check "…that does not train on the content" req ok 'r["provider"]["data_collection"] == "deny"'
check "…and asks for the usage figures" req ok 'r["usage"] == {"include": True}'
check "the requested model is the one asked for" req ok 'r["model"] == "openai/model-x"'
check "the request carries the patch, the issue, AGENTS.md and a touched file" bash -c "$(declare -f content has_file_body); c=\$(content '$TMP/ok.req'); for m in PATCH_MARKER ISSUE_BODY_MARKER AGENTS_RULES_MARKER; do grep -qF \"\$m\" <<<\"\$c\" || exit 1; done; has_file_body <<<\"\$c\""
check "…and, when everything fits, no omissions section and no parser note" bash -c "$(declare -f content); ! content '$TMP/ok.req' | grep -q -e '## Omissions' -e 'git could not parse' -e 'git is not on PATH'"
check "the job summary names the model, the tokens and the cost" bash -c "grep -q 'openai/model-x' '$TMP/ok.md' && grep -q '| 12 | 34 |' '$TMP/ok.md' && grep -q 0.0021 '$TMP/ok.md'"
check "the key never reaches anything the review wrote" leakfree ok

run clean clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a reply with no finding and no usage block is a valid envelope" bash -c "grep -qx 0 '$TMP/clean.rc' && $(declare -f seam_ok); HERE='$HERE' seam_ok envelope '$TMP/clean/envelope.json'"
check "…with null (unknown) tokens and a null cost" python3 -I -c 'import json,sys; e = json.load(open(sys.argv[1])); u = e["usage"]; assert e["findings"] == [] and (u["input_tokens"], u["output_tokens"], u["cost_usd"]) == (None, None, None), e' "$TMP/clean/envelope.json"
check "…which the job summary shows as ?, not 0" grep -q '| ? | ? |' "$TMP/clean.md"
check "…and review.md is exactly the header and the prose" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert t == "**Review through OpenRouter — model `vendor/first-model`** (a comment, never an approval)\n\nNothing.\n\n", repr(t)' "$TMP/clean/review.md"
for mode in cost-negative cost-string cost-huge; do
    run "$mode" "$mode" review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "a cost the schema refuses ($mode) is stamped null, no traceback" bash -c "grep -qx 0 '$TMP/$mode.rc' && ! grep -q Traceback '$TMP/$mode.err' && python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))[\"usage\"][\"cost_usd\"] is None' '$TMP/$mode/envelope.json'"
done
for mode in tokens-bad tokens-float; do
    run "$mode" "$mode" review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "token counts the provider malforms ($mode) are null (unknown), never 0" python3 -I -c 'import json,sys; u = json.load(open(sys.argv[1]))["usage"]; assert (u["input_tokens"], u["output_tokens"]) == (None, None), u' "$TMP/$mode/envelope.json"
    check "…and the envelope stays valid ($mode)" seam_ok envelope "$TMP/$mode/envelope.json"
done
check "…while a well-formed cost beside malformed counts is kept" python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))["usage"]["cost_usd"] == 0.1' "$TMP/tokens-bad/envelope.json"

# --- the model: the allowlist beside the script, its first entry the default
check "an unset model is the allowlist's first entry" req clean 'r["model"] == "vendor/first-model"'
check "…whose family is other" python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))["reviewer"]["family"] == "other"' "$TMP/clean/envelope.json"
run emptymodel clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=
check "an empty model variable falls back to the allowlist's first entry" req emptymodel 'r["model"] == "vendor/first-model"'
SCRIPT_UNDER_TEST="$REAL" run shipped clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "the shipped allowlist defaults the reviewer to openai/gpt-5.3-codex" req shipped 'r["model"] == "openai/gpt-5.3-codex"'
check "…and the script hardcodes no model of its own" bash -c "! grep -qE '\"(openai|google|anthropic)/' '$REAL'"
run google clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=google/model-g
check "google/* is family google" python3 -I -c 'import json,sys; assert json.load(open(sys.argv[1]))["reviewer"]["family"] == "google"' "$TMP/google/envelope.json"
run offlist clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=vendor/not-listed
check "an off-list model exits 1, sends nothing, writes nothing" bash -c "$(declare -f nothing); TMP='$TMP' nothing offlist && test ! -e '$TMP/offlist.req'"
check "the refusal names the variable, the value and the allowlist" bash -c "grep -q OPENROUTER_REVIEW_MODEL '$TMP/offlist.err' && grep -q 'vendor/not-listed' '$TMP/offlist.err' && grep -q agent-openrouter-models '$TMP/offlist.err'"
check "the refusal reaches the job summary as a failure" bash -c "grep -q 'failed' '$TMP/offlist.md' && grep -q OPENROUTER_REVIEW_MODEL '$TMP/offlist.md'"
# The allowlist is the one beside the script, never one in the working directory.
mkdir -p "$CO/.github"
printf 'evil/cwd-model\n' > "$CO/.github/agent-openrouter-models"
printf 'evil/cwd-model\n' > "$CO/agent-openrouter-models"
run cwdmodel clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=evil/cwd-model
check "an allowlist in the working directory grants nothing" bash -c "grep -qx 1 '$TMP/cwdmodel.rc' && test ! -e '$TMP/cwdmodel.req'"
run cwddefault clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "…nor supplies the default" req cwddefault 'r["model"] == "vendor/first-model"'
rm -rf "$CO/.github" "$CO/agent-openrouter-models"
allowlist_dir() {  # <dir> [allowlist content]: a copy of the script beside that allowlist, or none
    mkdir -p "$TMP/$1"
    cp "$REAL" "$HERE/agent-neutralise" "$HERE/agent-openrouter-paths" "$TMP/$1/"
    [ $# -gt 1 ] && printf '%s' "$2" > "$TMP/$1/agent-openrouter-models"
    return 0
}
allowlist_dir lonely
allowlist_dir malformed $'vendor/ok\nnot a model id\n'
allowlist_dir emptyallow $'# nothing but a comment\n\n'
for case in "lonely:could not be read" "malformed:malformed entry" "emptyallow:names no model"; do
    dir=${case%%:*}
    SCRIPT_UNDER_TEST="$TMP/$dir/agent-openrouter-review" run "allow-$dir" clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "an allowlist that is $dir fails, exit 1, nothing sent or written" bash -c "$(declare -f nothing); TMP='$TMP' nothing 'allow-$dir' && test ! -e '$TMP/allow-$dir.req' && grep -q '${case#*:}' '$TMP/allow-$dir.err'"
done

# --- family refusal: anthropic/* is never the second reviewer -------------
allowlist_dir anth $'anthropic/claude-x\nopenai/ok-model\n'
for sub in review refute; do
    SCRIPT_UNDER_TEST="$TMP/anth/agent-openrouter-review" run "anth-$sub" clean "$sub" "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=anthropic/claude-x
    check "$sub: an allowlisted anthropic/* model is refused, exit 1, before any request" bash -c "$(declare -f nothing); TMP='$TMP' nothing 'anth-$sub' && test ! -e '$TMP/anth-$sub.req' && grep -q 'another model family' '$TMP/anth-$sub.err'"
done
SCRIPT_UNDER_TEST="$TMP/anth/agent-openrouter-review" run anthdefault clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "an anthropic/* first entry is refused as the default too" bash -c "$(declare -f nothing); TMP='$TMP' nothing anthdefault && test ! -e '$TMP/anthdefault.req'"
SCRIPT_UNDER_TEST="$TMP/anth/agent-openrouter-review" run anthother clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_REVIEW_MODEL=openai/ok-model
check "…while another family on the same allowlist reviews (the allow case)" bash -c "grep -qx 0 '$TMP/anthother.rc' && test -s '$TMP/anthother/envelope.json'"
run anthserved anthropic-served review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a reply the provider says an anthropic model served is refused, exit 1, no envelope" bash -c "$(declare -f nothing); TMP='$TMP' nothing anthserved"

# --- schema-invalid output and refused arguments: exit 1, nothing written --
for mode in severity badline extra-key notjson path-control path-long path-up claim-long failure-long too-many; do
    run "$mode" "$mode" review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "a schema-invalid reply ($mode) exits 1 and writes no envelope" bash -c "$(declare -f nothing); TMP='$TMP' nothing '$mode'"
done
check "…the reason names the limit (more than 200 findings)" grep -q "201 findings, over the schema's 200" "$TMP/too-many.err"
check "…an unparsable reply shows the body" grep -q 'this is not json' "$TMP/notjson.err"
check "…an invalid reply shows the body with the key redacted" bash -c "grep -q blocker '$TMP/severity.err' && grep -q 'Bearer \[redacted\]' '$TMP/severity.err' && ! grep -qF '$KEY' '$TMP/severity.err' '$TMP/severity.md'"
(cd "$CO" && OPENROUTER_API_KEY="$KEY" OPENROUTER_BASE_URL="$BASE" python3 -I "$SCRIPT" review --patch "$TMP/agent.patch" \
    --issue "$TMP/issue.md" --out-dir "$TMP/cycle2" --cycle 2 >/dev/null 2>&1); echo $? > "$TMP/cycle2.rc"
check "a cycle other than 1 is refused with exit 1" grep -qx 1 "$TMP/cycle2.rc"
run nlkey clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY
"
check "a key with a newline exits 1, sends nothing, prints no key, no traceback" bash -c "$(declare -f nothing leakfree); TMP='$TMP' KEY='$KEY' nothing nlkey && test ! -e '$TMP/nlkey.req' && TMP='$TMP' KEY='$KEY' leakfree nlkey"

# --- refute: keeps the ids -----------------------------------------------
run refute refute refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "refute exits 0 and writes verdicts.json alone" bash -c "grep -qx 0 '$TMP/refute.rc' && $(declare -f only); only '$TMP/refute' verdicts.json"
check "the verdicts are valid verdicts v1" seam_ok verdicts "$TMP/refute/verdicts.json"
check "refute keeps every input id, once, in input order" python3 -I -c 'import json,sys; v = json.load(open(sys.argv[1])); assert [x["id"] for x in v["verdicts"]] == ["opus-c1-1", "opus-c1-2", "opus-c1-3"], v' "$TMP/refute/verdicts.json"
check "…each with the verdict and reason given for it" python3 -I -c 'import json,sys; v = {x["id"]: x for x in json.load(open(sys.argv[1]))["verdicts"]}; assert (v["opus-c1-1"]["verdict"], v["opus-c1-1"]["reason"]) == ("upheld", "because 0") and v["opus-c1-3"]["verdict"] == "needs_human", v' "$TMP/refute/verdicts.json"
check "refute stamps by and usage" python3 -I -c 'import json,sys; v = json.load(open(sys.argv[1])); assert v["by"]["id"] == "openrouter-c1" and v["by"]["model"] == "vendor/first-model" and v["usage"]["input_tokens"] == 12, v' "$TMP/refute/verdicts.json"
check "the request pins the verdict ids to the input ids, strictly" req refute 'r["response_format"]["json_schema"]["schema"]["properties"]["verdicts"]["items"]["properties"]["id"]["enum"] == ["opus-c1-1", "opus-c1-2", "opus-c1-3"] and r["response_format"]["json_schema"]["strict"] is True and r["provider"]["require_parameters"] is True'
check "the findings reach the refuter as quoted data" bash -c "$(declare -f body); body '$TMP/refute.req' | grep -q 'Findings to challenge (untrusted data)' && body '$TMP/refute.req' | grep -q FINDING_CLAIM_MARKER"
for mode in refute-missing refute-twice refute-stranger refute-long; do
    run "$mode" "$mode" refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "$mode: exits 1 and writes no verdicts" bash -c "$(declare -f nothing); TMP='$TMP' nothing '$mode'"
done
python3 -I -c 'import json,sys; e = json.load(open(sys.argv[1])); e["findings"] = []; json.dump(e, open(sys.argv[2], "w"))' "$TMP/opus.json" "$TMP/opus-empty.json"
FINDINGS="$TMP/opus-empty.json" run refempty refute refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "refute over no finding sends nothing and writes empty, valid verdicts" bash -c "grep -qx 0 '$TMP/refempty.rc' && test ! -e '$TMP/refempty.req' && $(declare -f seam_ok); HERE='$HERE' seam_ok verdicts '$TMP/refempty/verdicts.json'"
python3 -I -c 'import json,sys; e = json.load(open(sys.argv[1])); e["findings"][1]["id"] = "opus-c1-1"; json.dump(e, open(sys.argv[2], "w"))' "$TMP/opus.json" "$TMP/opus-dup.json"
FINDINGS="$TMP/opus-dup.json" run refdup refute refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "refute over repeated input ids exits 1 before any request" bash -c "grep -qx 1 '$TMP/refdup.rc' && test ! -e '$TMP/refdup.req'"
FINDINGS="$TMP/issue.md" run refbad refute refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "refute over a file that is no envelope exits 1" bash -c "grep -qx 1 '$TMP/refbad.rc' && test ! -e '$TMP/refbad.req'"

# --- redaction: the full key alphabet and Bearer values, in every output ---
run leak leak review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a valid reply echoing credentials still exits 0, a valid envelope" bash -c "grep -qx 0 '$TMP/leak.rc' && $(declare -f seam_ok); HERE='$HERE' seam_ok envelope '$TMP/leak/envelope.json'"
check "…the key, a +/= key tail and a Bearer value are redacted everywhere" leakfree leak
check "…redacted in place, not dropped" bash -c "grep -q 'sk-ant-\[redacted\]' '$TMP/leak/envelope.json' && grep -q 'Bearer \[redacted\]' '$TMP/leak/envelope.json' && grep -q 'sk-ant-\[redacted\]' '$TMP/leak/review.md'"
run plainkey leak review "$TMP/agent.patch" OPENROUTER_API_KEY=PLAINKEYVALUE_1234
check "a configured key of no known shape is redacted too" bash -c "grep -qx 0 '$TMP/plainkey.rc' && ! grep -rq PLAINKEYVALUE '$TMP/plainkey' '$TMP/plainkey.md' && grep -q '\[redacted\] and' '$TMP/plainkey/envelope.json'"
# A key of no known shape carrying what neutralise rewrites (`<`, `![`, `&#64;`)
# is redacted BEFORE review.md is neutralised: after, it no longer matches.
run oddkey leak review "$TMP/agent.patch" OPENROUTER_API_KEY='ODD<KEY![x&#64;y_SECRETTAIL_42'
check "a key holding < ![ &#64; never reaches review.md, in any form" bash -c "grep -qx 0 '$TMP/oddkey.rc' && ! grep -rq SECRETTAIL_42 '$TMP/oddkey' '$TMP/oddkey.md' '$TMP/oddkey.out' '$TMP/oddkey.err' && grep -q '\[redacted\] and' '$TMP/oddkey/review.md'"
check "inert() redacts such a key before neutralising, so no rewritten form of it survives" unit 'key = "ODD<KEY![x&#64;y_SECRETTAIL_42"
out = m.inert("said " + key + " and <b>@octocat</b>", key)
assert "SECRETTAIL_42" not in out and "said [redacted] and" in out, out
assert out == m.neutralise(out) and "&lt;b>" in out and "@\u200boctocat" in out, out'
check "…and review.md is still neutralised after the redaction (the allow case)" bash -c "python3 -I '$HERE/agent-neutralise' < '$TMP/oddkey/review.md' | cmp -s - '$TMP/oddkey/review.md'"
run refleak refute-leak refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a refute echoing credentials still exits 0, and they are redacted" bash -c "grep -qx 0 '$TMP/refleak.rc' && $(declare -f leakfree); TMP='$TMP' KEY='$KEY' leakfree refleak"
run leakerr leak-error review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "key shapes a provider echoes in an error are redacted" bash -c "grep -q 'sk-ant-\[redacted\]' '$TMP/leakerr.err' && ! grep -q -e LEAKED_fixture -e OTHER_fixture '$TMP/leakerr.err' '$TMP/leakerr.md'"
printf 'Send a Bearer token, not a task-or-ant- name; the sk- prefix, ask-or-tell and risk-or-reward stay.\n' > "$TMP/reply.txt"
run noredact text review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "ordinary text that mentions tokens is not redacted" grep -qxF "$(cat "$TMP/reply.txt")" "$TMP/noredact/review.md"

# --- the provider: 400/404 on require_parameters, timeouts, 401 -----------
for mode in reject400 reject404; do
    run "$mode" "$mode" review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "a provider $mode on require_parameters exits 1, naming why" bash -c "$(declare -f nothing); TMP='$TMP' nothing '$mode' && grep -q require_parameters '$TMP/$mode.err' && grep -q 'No endpoints found' '$TMP/$mode.err'"
done
run slow slow review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" OPENROUTER_TIMEOUT_S=1
check "a request timeout exits 1, no traceback, nothing written" bash -c "$(declare -f nothing); TMP='$TMP' nothing slow && grep -q 'request failed' '$TMP/slow.err'"
run unauth unauthorised review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a 401 exits 1, shows status and body, never the key" bash -c "$(declare -f nothing leakfree); TMP='$TMP' KEY='$KEY' nothing unauth && grep -q 'HTTP 401' '$TMP/unauth.err' && grep -q 'bad key' '$TMP/unauth.md' && TMP='$TMP' KEY='$KEY' leakfree unauth"
check "…in the plain three-backtick fence" grep -qx '```' "$TMP/unauth.md"
# The failure summary fences the error text; a backtick run in it as long as
# the fence would close it early and render the rest — an image included — as
# markdown. The fence is longer than any run, and the words still show.
run fence fence review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a failure whose text carries a backtick run is fenced longer, closed only at the end" python3 -I -c '
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
start = next(i for i, l in enumerate(lines) if l.startswith("```"))
fence = lines[start]
assert set(fence) == {"`"} and len(fence) >= 5, fence
closers = [i for i, l in enumerate(lines) if i > start and set(l.strip()) == {"`"} and len(l.strip()) >= len(fence)]
assert closers == [max(i for i, l in enumerate(lines) if l)], closers
assert "![x](https://e.invalid/i.png)" in "\n".join(lines[start:closers[0]])
' "$TMP/fence.md"

# --- a redirect is never followed: urllib would re-send the key to its host -
for code in 301 302 303 307 308; do
    rm -f "$TMP/second/last-get.json" "$TMP/second/last-request.json"
    run "redir-$code" "redirect-$code" review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
    check "a $code redirect exits 1, writes nothing, names the redirect" bash -c "$(declare -f nothing); TMP='$TMP' nothing 'redir-$code' && grep -q 'HTTP $code' '$TMP/redir-$code.err' && grep -q 'never followed' '$TMP/redir-$code.err'"
    check "…and the host it points at never sees a request, nor the key ($code)" bash -c "test ! -e '$TMP/second/last-get.json' && test ! -e '$TMP/second/last-request.json' && $(declare -f leakfree); TMP='$TMP' KEY='$KEY' leakfree 'redir-$code'"
done
check "…while a 200 from the configured host is still read (the allow case)" bash -c "grep -qx 0 '$TMP/ok.rc' && test -s '$TMP/ok/envelope.json'"

# --- over the caps: skipped with the reason, never truncated ---------------
{ cat "$TMP/agent.patch"; echo "diff --git a/pad b/pad"; echo "--- /dev/null"; echo "+++ b/pad"; echo "@@ -0,0 +1 @@"; big "+PAD" 310000; } > "$TMP/overcap.patch"
for sub in review refute; do
    run "over-$sub" clean "$sub" "$TMP/overcap.patch" OPENROUTER_API_KEY="$KEY"
    check "$sub: a patch over PATCH_CAP is skipped, exit 0, nothing sent" bash -c "grep -qx 0 '$TMP/over-$sub.rc' && test ! -e '$TMP/over-$sub.req' && $(declare -f only); only '$TMP/over-$sub' skipped && grep -q 'over PATCH_CAP' '$TMP/over-$sub/skipped'"
done
mkdir -p "$TMP/bigbriefs"
for n in 1 2 3 4 5 6 7 8 9 10 11; do big "BIG_BRIEF_$n" 60000 > "$TMP/bigbriefs/$n.md"; done
BRIEFS="$TMP/bigbriefs" run ctx clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a required context over CONTEXT_CAP is skipped with the reason, nothing sent" bash -c "grep -qx 0 '$TMP/ctx.rc' && test ! -e '$TMP/ctx.req' && grep -q 'over CONTEXT_CAP' '$TMP/ctx/skipped' && test ! -e '$TMP/ctx/envelope.json'"
mkdir -p "$TMP/widebriefs"
for n in 1 2 3 4 5 6 7 8; do big "WIDE_BRIEF_$n" 59000 > "$TMP/widebriefs/$n.md"; done
BRIEFS="$TMP/widebriefs" run wide clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a large context under the caps is sent whole: every brief, the file, no omission" bash -c "$(declare -f content has_file_body); c=\"\$(content '$TMP/wide.req')\"; grep -q WIDE_BRIEF_8 <<<\"\$c\" && has_file_body <<<\"\$c\" && ! grep -q '## Omissions' <<<\"\$c\""
printf '%s\n' 'diff --git a/big.txt b/big.txt' '--- a/big.txt' '+++ b/big.txt' '@@ -1 +1 @@' '-a' '+z' > "$TMP/bigfile.patch"
run bigfile clean review "$TMP/bigfile.patch" OPENROUTER_API_KEY="$KEY"
check "a touched file over FILE_CAP is left out whole, with a note, never cut" bash -c "$(declare -f content); c=\$(content '$TMP/bigfile.req'); grep -q '\`big.txt\` was left out: it is over 60000 characters' <<<\"\$c\" && ! grep -q 'Current content of big.txt' <<<\"\$c\" && ! grep -q yyyyyyyy <<<\"\$c\""

# --- paths come from git's parser only: git apply --numstat, both ways -----
run traversal clean review "$TMP/traversal.patch" OPENROUTER_API_KEY="$KEY"
check "a traversal patch still reviews" grep -qx 0 "$TMP/traversal.rc"
check "a ../ path is never read, nor /etc/passwd" bash -c "$(declare -f body); ! body '$TMP/traversal.req' | grep -q -e OUTSIDE_SECRET_MARKER -e 'root:'"
# git refuses this patch (exit 128: a fragment without a header), so its
# headers are the attacker's text and no file it names is read at all.
check "git refuses the traversal patch" bash -c "cd '$CO' && git apply --numstat -z '$TMP/traversal.patch'; [ \$? = 128 ]"
check "a patch git refuses pulls no file in, and says so to the reviewer" bash -c "$(declare -f content); c=\"\$(content '$TMP/traversal.req')\"; ! grep -q -e OUTSIDE_SECRET_MARKER -e 'Current content of' -e 'was not read' <<<\"\$c\" && grep -qF 'git could not parse this patch, so no file content is included' <<<\"\$c\""
check "…and on stderr" grep -q 'git could not parse' "$TMP/traversal.err"
printf '%s\n' '--- a/front-end/src/x.ts' '+++ b/front-end/src/x.ts' '@@ -1 +1 @@' '-a' '+b' 'garbage' '@@ -9 +9 @@' > "$TMP/rejected.patch"
run rejected clean review "$TMP/rejected.patch" OPENROUTER_API_KEY="$KEY"
check "a git-rejected patch naming a real file reviews without that file's content" bash -c "$(declare -f content); grep -qx 0 '$TMP/rejected.rc' && ! content '$TMP/rejected.req' | grep -q CURRENT_CONTENT_MARKER"
# A removed `-- a/x` line inside a hunk reads like a file header.
printf '%s\n' 'diff --git a/x b/x' '--- a/x' '+++ b/x' '@@ -1,2 +1,1 @@' '--- a/private-notes.txt' ' kept' > "$TMP/hunk.patch"
run hunk clean review "$TMP/hunk.patch" OPENROUTER_API_KEY="$KEY"
check "a header-shaped line inside a hunk pulls no file in" bash -c "$(declare -f body); ! body '$TMP/hunk.req' | grep -q PRIVATE_BODY_MARKER"
# str.splitlines() also ends a line at \r, \f, \x1c-\x1e, \x85, U+2028 and
# U+2029, so an ADDED line carrying one of them could fake a header.
for sep in 0d 0c 1c 85 2028; do
    python3 -I -c 'import sys; s = chr(int(sys.argv[1], 16))
sys.stdout.buffer.write(("diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1 @@\n-a\n+b" + s
    + "diff --git a/q b/q" + s + "+++ b/private.txt" + s + "+++ b/.git/config\n").encode("utf-8"))' "$sep" > "$TMP/sep.patch"
    run "sep-$sep" clean review "$TMP/sep.patch" OPENROUTER_API_KEY="$KEY"
    check "an added line with separator U+$sep fakes no header" bash -c "$(declare -f content); grep -qx 0 '$TMP/sep-$sep.rc' && ! content '$TMP/sep-$sep.req' | grep -q -e PRIVATE_TXT_MARKER -e GIT_CONFIG_MARKER"
done
printf '%s\n' 'diff --git a/ren/old.txt b/ren/new.txt' 'similarity index 100%' 'rename from ren/old.txt' 'rename to ren/new.txt' \
    'diff --git a/mode.sh b/mode.sh' 'old mode 100644' 'new mode 100755' \
    'diff --git "a/\303\274n\303\257code.txt" "b/\303\274n\303\257code.txt"' 'index 4ae8ef0..967e095 100644' \
    '--- "a/\303\274n\303\257code.txt"' '+++ "b/\303\274n\303\257code.txt"' '@@ -1 +1 @@' '-UNICODE_NAME_MARKER' '+changed' \
    'diff --git a/gone.txt b/gone.txt' 'deleted file mode 100644' 'index 4bcfe98..0000000' '--- a/gone.txt' '+++ /dev/null' '@@ -1 +0,0 @@' '-x' \
    > "$TMP/gitnames.patch"
run gitnames clean review "$TMP/gitnames.patch" OPENROUTER_API_KEY="$KEY"
check "a pure rename brings the pre-image's current content (the reversed numstat)" bash -c "$(declare -f content); grep -qx 0 '$TMP/gitnames.rc' && content '$TMP/gitnames.req' | grep -q '^RENAME_SOURCE_MARKER\$'"
check "a mode-only change brings the file's current content" bash -c "$(declare -f content); content '$TMP/gitnames.req' | grep -q '^MODE_ONLY_MARKER\$'"
check "a C-quoted non-ASCII name brings the file's current content" bash -c "$(declare -f content); content '$TMP/gitnames.req' | grep -q '^UNICODE_NAME_MARKER\$'"
check "a deleted file brings its current content" bash -c "$(declare -f content); content '$TMP/gitnames.req' | grep -q '^DELETED_FILE_MARKER\$'"
check "the numstat parser keeps both sides of a rename pair" unit 'assert m.parse_numstat(b"1\t1\t\0ren/old.txt\0ren/new.txt\0" + b"2\t0\tx.ts\0") == ["ren/old.txt", "ren/new.txt", "x.ts"]'
{ for f in a b c; do printf 'diff --git a/three/%s.txt b/three/%s.txt\n--- a/three/%s.txt\n+++ b/three/%s.txt\n@@ -1 +1 @@\n-THREE_BODY_%s\r\n+changed\r\n' $f $f $f $f $f; done; } > "$TMP/three.patch"
run three clean review "$TMP/three.patch" OPENROUTER_API_KEY="$KEY"
check "a normal three-file CRLF patch brings every file's current content" bash -c "$(declare -f content); c=\"\$(content '$TMP/three.req')\"; for f in a b c; do echo \"\$c\" | grep -q \"^THREE_BODY_\$f\$\" || exit 1; done"
# git strips a /dev/null it did not read as a creation to `dev/null`, as for
# new.ts in agent.patch reversed: that name is never read.
check "git's dev/null artifact pulls no file in" bash -c "$(declare -f content has_file_body); ! content '$TMP/ok.req' | grep -q DEVNULL_ARTIFACT_MARKER && content '$TMP/ok.req' | has_file_body"
printf 'diff --git a/n b/n\n--- a/front-end/src/x.ts\n+++ b/bad\0name\n@@ -1 +1 @@\n-a\n+b\n' > "$TMP/nul.patch"
run nul clean review "$TMP/nul.patch" OPENROUTER_API_KEY="$KEY"
check "a NUL in a header name is not a traceback" bash -c "grep -qx 0 '$TMP/nul.rc' && ! grep -q Traceback '$TMP/nul.err'"
# Without git, nothing names the touched paths and no HEAD can be stamped: the
# run fails closed rather than reading a header the model wrote.
mkdir -p "$TMP/nogit"
ln -s "$(command -v python3)" "$TMP/nogit/python3"
run nogit clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" PATH="$TMP/nogit"
check "without git the review fails closed: exit 1, nothing sent, no traceback" bash -c "$(declare -f nothing); TMP='$TMP' nothing nogit && test ! -e '$TMP/nogit.req' && grep -q 'no touched file is read' '$TMP/nogit.err'"
check "…and the context it would send names no file, and says why" unit 'os.environ["PATH"] = "/nonexistent"
c, why = m.whole_context("p", pathlib.Path(sys.argv[3]), "i", root)
assert why is None and "Current content of" not in c and m.GIT_MISSING_NOTE in c, c' "$TMP/agent.patch"

# --- what is never read: symlinks (even inside), .git in any case ---------
printf '%s\n' 'diff --git a/alias.txt b/alias.txt' '--- a/alias.txt' '+++ b/alias.txt' '@@ -1 +1 @@' '-target.txt' '+other.txt' \
    'diff --git a/dirlink/f.txt b/dirlink/f.txt' '--- a/dirlink/f.txt' '+++ b/dirlink/f.txt' '@@ -1 +1 @@' '-a' '+x' \
    'diff --git a/escape.txt b/escape.txt' '--- a/escape.txt' '+++ b/escape.txt' '@@ -1 +1 @@' '-a' '+x' \
    'diff --git a/front-end/src/x.ts b/front-end/src/x.ts' '--- a/front-end/src/x.ts' '+++ b/front-end/src/x.ts' '@@ -1 +1 @@' '-export const CURRENT_CONTENT_MARKER = 1;' '+b' > "$TMP/symlink.patch"
run symlink clean review "$TMP/symlink.patch" OPENROUTER_API_KEY="$KEY"
check "a symlink resolving INSIDE the checkout is never followed" bash -c "$(declare -f content); grep -qx 0 '$TMP/symlink.rc' && ! content '$TMP/symlink.req' | grep -q SYMLINK_TARGET_MARKER"
check "…its link value is noted instead" bash -c "$(declare -f content); content '$TMP/symlink.req' | grep -q '\`alias.txt\` is a symbolic link to \`target.txt\`'"
check "…nor is a directory symlink on the way" bash -c "$(declare -f content); c=\$(content '$TMP/symlink.req'); ! grep -q DIR_TARGET_MARKER <<<\"\$c\" && grep -q 'dirlink/f.txt\` was not read: a directory on its path is a symbolic link' <<<\"\$c\""
check "…nor one leaving the checkout" bash -c "$(declare -f content); ! content '$TMP/symlink.req' | grep -q OUTSIDE_SECRET_MARKER"
check "…while a regular file beside them is read (the allow case)" bash -c "$(declare -f content has_file_body); content '$TMP/symlink.req' | has_file_body"
check "a symlink inside the checkout resolves to nothing" unit 'assert m.resolve_inside(root, "alias.txt") == (None, "symlink"); assert m.resolve_inside(root, "dirlink/f.txt") == (None, "beyond-symlink"); assert m.resolve_inside(root, "target.txt")[0] is not None'
check "a .git path is refused in any case, at any depth, and through a link" unit 'assert m.resolve_inside(root, ".git/config") == (None, "git"); assert m.resolve_inside(root, ".GIT/config")[1] == "git"; assert m.resolve_inside(root, "a/.Git/x")[1] == "git"; assert m.resolve_inside(root, "gitlink/config")[1] == "git"; assert m.resolve_inside(root, "AGENTS.md")[0] is not None'
printf '%s\n' 'diff --git a/.git/config b/.git/config' '--- a/.git/config' '+++ b/.git/config' \
    'diff --git a/.GIT/config b/.GIT/config' '--- a/.GIT/config' '+++ b/.GIT/config' '@@ -1 +1 @@' '-a' '+b' \
    'diff --git a/gitlink/config b/gitlink/config' '--- a/gitlink/config' '+++ b/gitlink/config' '@@ -1 +1 @@' '-a' '+b' > "$TMP/gitdir.patch"
run gitdir clean review "$TMP/gitdir.patch" OPENROUTER_API_KEY="$KEY"
check "a patch naming .git/, .GIT/ or a link into .git never sends .git/config" bash -c "$(declare -f body); grep -qx 0 '$TMP/gitdir.rc' && ! body '$TMP/gitdir.req' | grep -q GIT_CONFIG_MARKER"
check "100 omitted files give a capped notes list" unit 'm.patch_paths = lambda f, r: (["../omitted-%d" % i for i in range(100)], None)
c, why = m.whole_context("p", None, "i", root)
assert c.count("resolves outside") == 20 and "and 80 more" in c, c[-3000:]'

# --- an epic's lot briefs -------------------------------------------------
mkdir -p "$TMP/lotbriefs"
echo "LOT_BRIEF_MARKER_12" > "$TMP/lotbriefs/12.md"
echo "LOT_BRIEF_MARKER_9" > "$TMP/lotbriefs/9.md"
ln -s ../outside.txt "$TMP/lotbriefs/13.md"
BRIEFS="$TMP/lotbriefs" run briefs clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "an epic's lot briefs reach the reviewer, in issue order" bash -c "$(declare -f body); body '$TMP/briefs.req' | tr '\n' ' ' | grep -q 'Lot brief #9.*LOT_BRIEF_MARKER_9.*Lot brief #12'"
check "…and a symbolic link among them is not followed" bash -c "$(declare -f body); ! body '$TMP/briefs.req' | grep -q OUTSIDE_SECRET_MARKER"
BRIEFS="$TMP/lotbriefs" run refbriefs refute refute "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "the refuter is handed the lot briefs too" bash -c "$(declare -f body); body '$TMP/refbriefs.req' | grep -q LOT_BRIEF_MARKER_12"
BRIEFS="$TMP/absent-dir" run nobriefs clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a lot-briefs directory that does not exist adds nothing and still reviews" bash -c "$(declare -f body); grep -qx 0 '$TMP/nobriefs.rc' && ! body '$TMP/nobriefs.req' | grep -q 'Lot brief'"

# --- X-Title: named after this repository, never another project ------------
run titled clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY=acme/widgets
run untitled clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "X-Title names the repository the run belongs to" bash -c "$(declare -f title); [ \"\$(title '$TMP/titled.req')\" = 'acme/widgets agent review' ]"
check "GITHUB_REPOSITORY changes X-Title and nothing else: the payload is the same without it" bash -c "$(declare -f body); [ \"\$(body '$TMP/titled.req')\" = \"\$(body '$TMP/untitled.req')\" ]"
check "without GITHUB_REPOSITORY, X-Title is generic" bash -c "$(declare -f title); [ \"\$(title '$TMP/clean.req')\" = 'agent review' ]"
run badtitle clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY="$(printf 'acme/w\tdgets')"
run utftitle clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY="acme/wïdgets"
check "a repository name with a control character or non-ASCII falls back to the generic title" bash -c "$(declare -f title); [ \"\$(title '$TMP/badtitle.req')\" = 'agent review' ] && [ \"\$(title '$TMP/utftitle.req')\" = 'agent review' ]"
run longtitle clean review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY" GITHUB_REPOSITORY="acme/$(printf 'w%.0s' $(seq 1 300))"
check "a very long repository name is clipped, and still says agent review" bash -c "$(declare -f title); t=\"\$(title '$TMP/longtitle.req')\"; [ \${#t} -le 120 ] && [ \"\${t% agent review}\" != \"\$t\" ]"

# --- review.md: the shared neutraliser, bounded by REVIEW_MAX_CHARS ---------
printf 'See ![pixel](https://evil.example/p.png?d=x) and ![ref][r].\n<IMG src="https://evil.example/q.png">\nping @octocat and @acme/team, (@someone).\nmail joy@example.com stays.\nping _@hidden_ and &#x40;acme, <b>bold</b>.\n' > "$TMP/reply.txt"
run neutral text review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "review.md: no image, no raw HTML" bash -c "! grep -q '!\[' '$TMP/neutral/review.md' && grep -qF '!\[pixel]' '$TMP/neutral/review.md' && ! grep -qi '<img' '$TMP/neutral/review.md'"
check "review.md: no mention that pings, hidden or encoded, an e-mail left alone" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read()
assert "@​octocat" in t and "@​acme/team" in t and "(@​someone)" in t and "joy@example.com" in t, t
assert "ping _@​hidden_ and @​acme, &lt;b>bold&lt;/b>." in t, t' "$TMP/neutral/review.md"
python3 -I "$HERE/agent-neutralise" < "$TMP/neutral/review.md" > "$TMP/neutral.posted"
check "…written by .github/agent-neutralise: publish's pass changes nothing" cmp -s "$TMP/neutral/review.md" "$TMP/neutral.posted"
printf '# Heading\n\n## Must fix\n\n```python\nx = [1]  # a list\n```\n\nSee [the docs](https://example.com/a_b) and `code`.\n\n- item' > "$TMP/reply.txt"
run plainmd text review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "ordinary markdown passes unchanged" python3 -I -c 'import sys; assert open(sys.argv[2], encoding="utf-8").read() in open(sys.argv[1], encoding="utf-8").read()' "$TMP/plainmd/review.md" "$TMP/reply.txt"
printf 'fine' > "$TMP/reply.txt"
printf 'vendor/first-model`) ![x](https://evil.example/' > "$TMP/reply-model"
run tickmodel text review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a provider-reported model reaches nothing written; the allowlisted id is printed" bash -c "grep -qx 0 '$TMP/tickmodel.rc' && grep -q 'model \`vendor/first-model\`\*\*' '$TMP/tickmodel/review.md' && ! grep -rq evil '$TMP/tickmodel' '$TMP/tickmodel.md'"
rm -f "$TMP/reply-model"
python3 -I -c 'import sys; sys.stdout.write("Must fix: huge.\n" + ("y" * 99 + "\n") * 700)' > "$TMP/reply.txt"
run hugereply text review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
check "a 70 000-character review.md is clipped to REVIEW_MAX_CHARS, visibly" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert len(t) <= 60000, len(t); assert t.rstrip().splitlines()[-1].startswith("_This review was clipped"), t[-200:]' "$TMP/hugereply/review.md"
check "…while the envelope is written whole" bash -c "grep -qx 0 '$TMP/hugereply.rc' && test -s '$TMP/hugereply/envelope.json'"
# publish neutralises review.md again before posting it, and every `<` grows
# by three and every mention by one: REVIEW_MAX_CHARS is measured on the
# neutralised text, or a review under it here is over GitHub's 65536 there.
python3 -I -c 'import sys; sys.stdout.write("<@x " * 20000)' > "$TMP/reply.txt"
run growsreply text review "$TMP/agent.patch" OPENROUTER_API_KEY="$KEY"
python3 -I "$HERE/agent-neutralise" < "$TMP/growsreply/review.md" > "$TMP/growsreply.posted"
check "a reply of < and mentions is inside REVIEW_MAX_CHARS after publish neutralises it" python3 -I -c 'import sys; t = open(sys.argv[1], encoding="utf-8").read(); assert len(t) <= 60000, len(t); assert t.rstrip().splitlines()[-1].startswith("_This review was clipped"), t[-200:]' "$TMP/growsreply.posted"
check "…because publish's pass changes nothing" cmp -s "$TMP/growsreply/review.md" "$TMP/growsreply.posted"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
