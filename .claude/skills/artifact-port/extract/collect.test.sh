#!/usr/bin/env bash
# Tests collect.mjs against the fixtures. Needs node, Playwright and Chromium, so
# `make harness` never runs it; it fails closed (exit 1) when they are missing.
#   PLAYWRIGHT_DIR=<dir holding node_modules> bash collect.test.sh
#   UPDATE_GOLDEN=1 ... rewrites fixtures/*.raw.json from the real collector.
set -u
here=$(cd "$(dirname "$0")" && pwd)
fx=$here/fixtures
no_run() { echo "collect.test: did not run (no node/playwright/Chromium)"; exit 1; }
command -v node >/dev/null 2>&1 || no_run
command -v python3 >/dev/null 2>&1 || no_run

work=$(mktemp -d) || exit 1
listener_pid=""
cleanup() { if [ -n "$listener_pid" ]; then kill "$listener_pid" 2>/dev/null; wait "$listener_pid" 2>/dev/null; fi; rm -rf "$work"; }
trap cleanup EXIT
mkdir "$work/tmp"
export TMPDIR=$work/tmp

pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }
check() { # check <name> <command...>
  local name=$1; shift
  if "$@"; then ok "$name"; else bad "$name"; fi
}
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

pwargs=()
[ -n "${PLAYWRIGHT_DIR:-}" ] && pwargs=(--playwright "$PLAYWRIGHT_DIR")
collect() { # collect <html> <raw> [extra flags]
  local html=$1 raw=$2; shift 2
  node "$here/collect.mjs" "$html" --out "$raw" ${pwargs[@]+"${pwargs[@]}"} "$@" 2>"$raw.err"
}
chk() { python3 -I "$work/chk.py" "$@"; }

cat >"$work/chk.py" <<'PY'
import json, re, sys

def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)

def fail(msg):
    print("  " + msg)
    sys.exit(1)

def need(cond, msg):
    if not cond:
        fail(msg)

def by_role(raw, role, name=None):
    return [n for n in raw["nodes"] if n["role"] == role and (name is None or n["name"] == name)]

def validate(raw):
    need(raw.get("schema") == "artifact-raw/0", "schema")
    need(re.fullmatch(r"[0-9a-f]{64}", raw["source"]["sha256"]), "source.sha256")
    r = raw["render"]
    for k in ("viewport", "playwright", "chromium", "status", "console_errors", "blocked_requests"):
        need(k in r, "render." + k)
    need(r["status"] in ("ok", "failed"), "render.status")
    need(isinstance(raw["globals"], dict), "globals")
    for k in ("data_unreachable", "reveals", "unexplored", "scripts", "nodes"):
        need(isinstance(raw[k], list), k)
    ids = [n["i"] for n in raw["nodes"]]
    need(ids == list(range(len(ids))), "node i not 0..n-1")
    for n in raw["nodes"]:
        for k, t in (("tag", str), ("role", str), ("name", str), ("own_text", str), ("visible", bool),
                     ("interactive", bool), ("bbox", list), ("state_path", list)):
            need(isinstance(n[k], t), "node %d field %s" % (n["i"], k))
        need(len(n["bbox"]) == 4 and all(isinstance(x, (int, float)) for x in n["bbox"]), "bbox")
        need(len(n["own_text"]) <= 200, "own_text length")
        need(n["parent"] is None or 0 <= n["parent"] < len(ids), "parent ref")
        need(all(0 <= p < len(ids) for p in n["state_path"]), "state_path ref")
    need(sum(1 for n in raw["nodes"] if n["parent"] is None) == 1, "exactly one root")
    for s in raw["scripts"]:
        need(s["kind"] in ("classic", "module") and re.fullmatch(r"[0-9a-f]{64}", s["sha256"]), "script")
    for rv in raw["reveals"]:
        need(all(k in rv for k in ("control", "path", "revealed")), "reveal shape")
    for u in raw["unexplored"]:
        need(u["why"] in ("budget", "external-link", "submit", "input", "depth", "unreachable", "unsupported"), "why " + str(u))
    if raw["render"]["status"] == "ok":
        handled = {r["control"] for r in raw["reveals"]} | {u["control"] for u in raw["unexplored"]}
        def twin(n):
            of = lambda m: None if m is None else (m["tag"], m["role"], m["name"], m["own_text"])
            return (of(n), of(raw["nodes"][n["parent"]] if n["parent"] is not None else None))
        tried = {twin(raw["nodes"][i]) for i in handled}
        for n in raw["nodes"]:
            need(not (n["visible"] and n["interactive"]) or n["i"] in handled or twin(n) in tried,
                 "interactive node %d (%s) neither clicked nor listed" % (n["i"], n["tag"]))

def tabs(raw):
    for name in ("Sales", "Team"):
        tab = by_role(raw, "tab", name)
        need(len(tab) == 1, "tab " + name)
        panel = [n for n in by_role(raw, "tabpanel", name) if n["visible"]]
        need(len(panel) == 1, "panel " + name)
        rev = [r for r in raw["reveals"] if r["control"] == tab[0]["i"] and r["path"] == []]
        need(len(rev) == 1, "reveals entry for " + name)
        need(panel[0]["i"] in rev[0]["revealed"], "panel %s not revealed" % name)
        need(panel[0]["visible"] and panel[0]["state_path"] == [tab[0]["i"]], "panel state_path " + name)

def modal(raw):
    dlg = by_role(raw, "dialog")
    need(dlg and all(d["state_path"] for d in dlg), "dialog state_path")
    kids = [n for n in raw["nodes"] if n["parent"] == dlg[0]["i"]]
    need(len(kids) >= 3 and all(k["state_path"] == dlg[0]["state_path"] for k in kids), "modal children")

def jstabs(raw):
    validate(raw)
    need(raw["render"]["status"] == "ok", "status ok")
    tabs(raw)
    modal(raw)
    need("MODULE_CONSTANT" in raw["data_unreachable"], "module constant unreachable")
    need("MODULE_CONSTANT" not in raw["globals"], "module constant leaked")
    need(len(raw["globals"].get("TABS", [])) == 3 and raw["globals"].get("VERSION") == 3, "globals TABS/VERSION")
    need("root" not in raw["globals"], "DOM element read as data")
    need("http://127.0.0.1:9/x" in raw["render"]["blocked_requests"], "fetch not recorded")
    whys = {u["why"] for u in raw["unexplored"]}
    need({"input", "submit"} <= whys, "inventory " + str(whys))
    need(raw["render"]["dom_unchanged"] is True and raw["render"]["artifact_unchanged"] is True, "read-only flags")

def static(raw):
    validate(raw)
    need(raw["render"]["status"] == "ok", "status ok")
    need(len(raw["globals"]["ORDERS"]) == 3, "ORDERS")
    need(len(by_role(raw, "table")) == 1 and len(by_role(raw, "row")) == 4, "table rows")
    need(len(by_role(raw, "columnheader")) == 3, "columns")
    for role in ("banner", "navigation", "main", "contentinfo"):
        need(len(by_role(raw, role)) == 1, "landmark " + role)
    need(any(n["tag"] == "svg" and n["visible"] for n in raw["nodes"]), "svg")
    need(any(u["why"] == "external-link" for u in raw["unexplored"]), "external link inventoried")

def budget(raw):
    need(any(u["why"] == "budget" for u in raw["unexplored"]), "no budget entry")

def contains(raw, key, needle):
    need(any(needle in x for x in raw["render"][key]), "%s lacks %s" % (key, needle))

def norm(raw):
    r = dict(raw["render"]); r.pop("playwright", None); r.pop("chromium", None)
    # Chromium words a blocked request's console error differently between versions
    # and platforms; what was blocked is pinned by render.blocked_requests instead.
    r.pop("console_errors", None)
    out = dict(raw); out["render"] = r
    out["nodes"] = [{k: v for k, v in n.items() if k != "bbox"} for n in raw["nodes"]]
    return json.dumps(out, indent=2, sort_keys=True) + "\n"

def golden(raw_path, golden_path, update):
    text = norm(load(raw_path))
    if update:
        open(golden_path, "w", encoding="utf-8").write(text)
        return
    expected = open(golden_path, encoding="utf-8").read()
    if text != expected:
        import difflib
        diff = list(difflib.unified_diff(expected.splitlines(), text.splitlines(), "golden", "collected", lineterm="", n=2))
        print("\n".join(diff[:60]))
    need(text == expected, "differs from " + golden_path)

cmd, args = sys.argv[1], sys.argv[2:]
raw = load(args[0]) if cmd not in ("golden", "units") else None
if cmd in ("validate", "jstabs", "static", "budget"):
    {"validate": validate, "jstabs": jstabs, "static": static, "budget": budget}[cmd](raw)
elif cmd == "blocked":
    contains(raw, "blocked_requests", args[1])
elif cmd == "reason":
    need(raw["render"]["status"] == "failed" and args[1] in raw["render"]["reason"], "reason " + str(raw["render"]))
elif cmd == "absent":
    text = open(args[0], encoding="utf-8").read()
    need(all(s not in text for s in args[1:]), "forbidden text present")
elif cmd == "text":
    need(any(n["own_text"] == args[1] for n in raw["nodes"]), "own_text " + args[1])
elif cmd == "expr":
    ns = {"raw": raw, "nodes": raw["nodes"], "rc": int(args[2]) if len(args) > 2 else 0,
          "clicked": {r["control"] for r in raw["reveals"]}, "whys": [u["why"] for u in raw["unexplored"]]}
    ns["t"] = lambda text: next((n for n in raw["nodes"] if n["own_text"] == text and n["visible"]), None)
    ns["listed"] = lambda i: {u["why"] for u in raw["unexplored"] if u["control"] == i}
    need(eval(args[1], ns), "expr false: " + args[1])
elif cmd == "units":
    u = load(args[1])
    us = u["units"]
    ns = {"units": us, "rc": int(args[2]), "cov": u["coverage"]}
    ns["named"] = lambda kind, name: [x for x in us if x["kind"] == kind and x["name"] == name]
    ns["revealed_by"] = lambda ctrl, text: any(x["kind"] == "text" and x["name"] == text and x["parent"] == c["id"]
                                               for c in ns["named"]("control", ctrl) for x in us)
    need(eval(args[0], ns), "units expr false: " + args[0])
elif cmd == "namedforms":
    # A nameless <form> is role generic in one Chromium and a form landmark in another.
    bad = [n["i"] for n in raw["nodes"] if n["tag"] == "form" and n["visible"] and not n["name"]]
    need(not bad, "visible nameless <form> nodes %s: give the form an aria-label" % bad)
elif cmd == "golden":
    golden(args[0], args[1], args[2] == "1")
PY

# Preflight: a missing playwright or Chromium is exit 4, never a green.
collect "$fx/static.html" "$work/pre.json"; rc=$?
[ "$rc" = 4 ] && { cat "$work/pre.json.err"; no_run; }

# 0. exit codes
node "$here/collect.mjs" >/dev/null 2>&1; [ $? = 2 ] && ok "usage exits 2" || bad "usage exits 2"
(cd "$work" && node "$here/collect.mjs" "$fx/static.html" --out "$work/np.json" --playwright "$work/none" >/dev/null 2>&1); rc=$?
[ "$rc" = 4 ] && ok "missing playwright exits 4" || bad "missing playwright exits 4 (got $rc)"

# 1. both fixtures collect and the raw file has the contract's shape
for name in static js-tabs static.repin; do
  collect "$fx/$name.html" "$work/$name.json"; rc=$?
  [ "$rc" = 0 ] && ok "$name collects (exit 0)" || bad "$name collects (exit $rc)"
  check "$name raw shape" chk validate "$work/$name.json"
done
check "static content" chk static "$work/static.json"

# 2. js-tabs: reveals, modal, data, and nothing reaches a local listener
python3 -I - "$work/port" "$work/hits" <<'PY' &
import socket, sys
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(16)
open(sys.argv[1], "w").write(str(s.getsockname()[1]))
n = 0
while True:
    c, _ = s.accept(); n += 1; open(sys.argv[2], "w").write(str(n)); c.close()
PY
listener_pid=$!
for _ in $(seq 1 50); do [ -s "$work/port" ] && break; sleep 0.1; done
port=$(cat "$work/port" 2>/dev/null || echo 0)
check "js-tabs contract" chk jstabs "$work/js-tabs.json"
sed "s#127.0.0.1:9/x#127.0.0.1:$port/x#" "$fx/js-tabs.html" >"$work/live.html"
collect "$work/live.html" "$work/live.json"
check "listener fetch recorded blocked" chk blocked "$work/live.json" "127.0.0.1:$port/x"
[ ! -e "$work/hits" ] && ok "local listener received zero hits" || bad "local listener hit $(cat "$work/hits") times"
python3 -I -c "import socket,sys; socket.create_connection(('127.0.0.1',$port),2).close()"
for _ in $(seq 1 50); do [ -s "$work/hits" ] && break; sleep 0.1; done
[ "$(cat "$work/hits" 2>/dev/null)" = 1 ] && ok "listener control: reachable" || bad "listener control: not reachable"

# 3. the collection does not touch the artifact
before=$(sha "$fx/static.html")
collect "$fx/static.html" "$work/again.json"
[ "$(sha "$fx/static.html")" = "$before" ] && ok "artifact file unchanged" || bad "artifact file unchanged"
src=$(python3 -I -c "import json,sys; print(json.load(open(sys.argv[1]))['source']['sha256'])" "$work/again.json")
[ "$src" = "$before" ] && ok "source.sha256 matches the file" || bad "source.sha256 matches the file"
python3 -I -c "import json,sys; r=json.load(open(sys.argv[1]))['render']; sys.exit(0 if r['dom_unchanged'] and r['artifact_unchanged'] else 1)" "$work/again.json" \
  && ok "outerHTML unchanged by the collector" || bad "outerHTML unchanged by the collector"

# 4. sentinels: file:// reads from the page never succeed
token="SENTINEL_TOKEN_$$_$RANDOM"
echo "$token" >"$TMPDIR/sentinel.txt"
collect "$fx/sentinel.html" "$work/sentinel.json"
check "sentinel renders" chk text "$work/sentinel.json" "waiting"
check "sentinel content absent" chk absent "$work/sentinel.json" "$token" "localhost"
check "file:///etc/hosts recorded" chk blocked "$work/sentinel.json" "file:///etc/hosts"
check "../sentinel.txt recorded" chk blocked "$work/sentinel.json" "sentinel.txt"

# 5. budget
collect "$fx/js-tabs.html" "$work/budget.json" --max-clicks 1
check "max-clicks 1 leaves a budget entry" chk budget "$work/budget.json"

# 6. failures write the raw file and exit 1
printf '<!doctype html><html><body><script>while(true){}</script></body></html>' >"$work/loop.html"
collect "$work/loop.html" "$work/loop.json" --timeout 1; rc=$?
[ "$rc" = 1 ] && ok "watchdog exits 1" || bad "watchdog exits 1 (got $rc)"
check "watchdog reason" chk reason "$work/loop.json" "watchdog"
printf '<!doctype html><html><body></body></html>' >"$work/empty.html"
collect "$work/empty.html" "$work/empty.json"; rc=$?
[ "$rc" = 1 ] && ok "empty render exits 1" || bad "empty render exits 1 (got $rc)"
check "empty render reason" chk reason "$work/empty.json" "empty"
printf '<!doctype html><html><body><main><h1>a</h1><p>b</p><p>c</p></main><script>throw new Error("boom")</script></body></html>' >"$work/err.html"
collect "$work/err.html" "$work/err.json"; rc=$?
[ "$rc" = 1 ] && ok "error before first paint exits 1" || bad "error before first paint exits 1 (got $rc)"
check "error reason" chk reason "$work/err.json" "boom"


# 8. probes: each pins one way a real page defeated an earlier collector
probe() { # probe <fixture> <name> <expr> [flags...]: collects, then the expression must hold
  local fixture=$1 name=$2 expr=$3; shift 3
  collect "$fx/$fixture.html" "$work/$fixture.json" "$@"; local rc=$?
  check "$name" chk expr "$work/$fixture.json" "$expr" "$rc"
}
probe delegation "framework root is not a control, onClick card is clicked" \
  "rc == 0 and t('Apollo')['i'] in clicked and t('Budget 48000 EUR')['state_path'] and not nodes[1]['interactive'] and 'unsupported' not in whys"
probe custom-controls "custom switch, li and button with handlers are clicked" \
  "rc == 0 and all(t(x)['state_path'] for x in ('Dark mode enabled','Row one detail','Button pressed')) and not t('Scroll area')['interactive'] and not t('Focusable log text that only scrolls')['interactive'] and t('Keyboard button')['interactive']"
for run in 1 2 3 4; do
  probe ticker2 "ticker page: exit 0 with the right labels, or a failed render with a reason (run $run)" \
    "(rc == 1 and raw['render']['status'] == 'failed' and raw['render']['reason']) or (rc == 0 and any(n['role']=='navigation' and n['name']=='Primary' for n in nodes) and any(n['role']=='button' and n['name']=='Export' for n in nodes) and any(n['role']=='heading' and n['name']=='Dashboard' for n in nodes) and any(n['role']=='table' for n in nodes))"
done
probe shift "content inserted before siblings does not duplicate the page" \
  "rc == 0 and len(nodes) <= 14 and sum(1 for n in nodes if n['role']=='button' and n['name']=='Save') == 1 and any(n['role']=='alert' and n['visible'] and n['state_path'] for n in nodes)"
probe shared-panel "one reused panel: every tab's text is revealed content" \
  "rc == 0 and all(t(x)['state_path'] and t(x)['i'] in [i for r in raw['reveals'] for i in r['revealed']] for x in ('Beta text','Gamma text')) and t('Alpha text')['state_path'] == []"
probe filter-apply "a control seen at the start is tried again after another changed the page" \
  "rc == 0 and len(t('Results 42')['state_path']) == 2"
probe shadow "open shadow content is read, a closed root is flagged" \
  "rc == 0 and t('Revenue 9999 EUR') and any(n['name']=='Delete' for n in nodes) and any(n['tag']=='x-sealed' and n['role']=='shadow-host-unreadable' and n['own_text']=='' for n in nodes)"
probe countup "a Date-driven count-up reaches its end value" "rc == 0 and t('1284') is not None"
probe regex "a regex literal after return does not hide later globals" \
  "rc == 0 and 'ORDERS' in raw['globals'] and 'SECRET_PLAN' in raw['globals']"
probe obj100 "a deeply nested global is unreachable, not an internal error" \
  "rc == 0 and ('DATA' in raw['globals'] or 'DATA' in raw['data_unreachable']) and 'DEEP' in raw['data_unreachable']"
probe nav105 "a navigation during the first render is a failed render" \
  "rc == 1 and raw['render']['status'] == 'failed' and raw['render']['reason']"
probe faq60 "a long animated page stops at the soft deadline with budget entries" \
  "rc == 0 and 'budget' in whys" --timeout 30
probe clickloop "a click that hangs the page is listed, the run finishes" \
  "rc == 0 and ('unreachable' in whys or 'unsupported' in whys)" --timeout 30

# 9. the worker's scratch space dies with it, and playwright resolves from cwd only
ls -A "$TMPDIR" | grep -E '^(playwright|artifact-collect)' >/dev/null \
  && bad "watchdog left temp dirs behind: $(ls -A "$TMPDIR" | tr '\n' ' ')" || ok "no temp dirs left behind"
nm=${PLAYWRIGHT_DIR:-}
if [ -n "$nm" ]; then
  [ "$(basename "$nm")" = node_modules ] || nm=$nm/node_modules
  mkdir -p "$work/up/sub"; ln -s "$nm" "$work/up/node_modules"
  (cd "$work/up" && node "$here/collect.mjs" "$fx/static.html" --out "$work/cwd.json" >/dev/null 2>&1); rc=$?
  [ "$rc" = 0 ] && ok "playwright found in cwd/node_modules" || bad "playwright found in cwd/node_modules (exit $rc)"
  (cd "$work/up/sub" && node "$here/collect.mjs" "$fx/static.html" --out "$work/sub.json" >/dev/null 2>&1); rc=$?
  [ "$rc" = 4 ] && ok "no parent-directory walk (exit 4)" || bad "no parent-directory walk (exit $rc)"
fi

# 10. end to end: the real collector and units.py on the probe pages, asserted on the UNITS
e2e() { # e2e <fixture> <name> <expr>: runs artifact-extract, then the expression on units.json
  local fixture=$1 name=$2 expr=$3
  "$here/artifact-extract" "$fx/$fixture.html" --out "$work/u-$fixture.json" --raw "$work/r-$fixture.json" \
    ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>"$work/u-$fixture.err"; local rc=$?
  check "$name" chk units "$expr" "$work/u-$fixture.json" "$rc"
}
e2e shared-panel "units: visible-at-load text stays in its panel, revealed texts are children of their tabs" \
  "rc == 0 and revealed_by('Beta', 'Beta text') and revealed_by('Gamma', 'Gamma text') and any(x['kind'] == 'text' and x['name'] == 'Alpha text' and x['parent'] == named('region', 'Content')[0]['id'] for x in units)"
e2e custom-controls "units: custom switch and button are controls revealing their content" \
  "rc == 0 and revealed_by('Dark mode', 'Dark mode enabled') and revealed_by('Plain button', 'Button pressed') and named('text', 'Row one detail') and not named('control', 'Scroll area') and not [x for x in units if x['kind'] == 'control' and 'Focusable' in x['evidence'].get('text', '')] and named('control', 'Keyboard button')"
e2e shift "units: content inserted before siblings is not a duplicated page" \
  "rc == 0 and len(named('control', 'Save')) == 1 and len(named('region', 'Orders table')) == 1 and len(named('control', 'More')) == 1 and revealed_by('Save', 'Saved')"
e2e shadow "units: open shadow content is units, the closed host is unassigned (exit 3)" \
  "rc == 3 and named('text', 'Revenue 9999 EUR') and named('control', 'Delete') and any(a['tag'] == 'x-sealed' for a in cov['unassigned'])"
e2e filter-apply "units: results reachable only through filter then Apply are units" \
  "rc == 0 and revealed_by('Apply', 'Results 42') and revealed_by('Filter', 'Filter on')"
e2e delegation "units: the card is the only control and owns the details; the root is none" \
  "rc == 0 and [x['name'] for x in units if x['kind'] == 'control'] == ['Apollo'] and any(x['kind'] == 'region' and x['name'] == 'Apollo details' and x['parent'] == named('control', 'Apollo')[0]['id'] for x in units)"

# 11. review cycle 2
probe silent-switch "a switch that only flips aria-checked still leads to the content it gates" \
  "rc == 0 and t('Expert panel 77') is not None"
probe latent "a control that only flips aria-pressed gates what another control reveals" \
  "rc == 0 and t('Compact view 31') is not None"
probe pricing "radios and checkboxes are clicked, their content seen" \
  "rc == 0 and t('Pro 192 EUR per year') and t('SSO and audit log') and 'input' not in whys"
probe jsnav "javascript: link clicked, aria-disabled link not, a navigating button is external-link" \
  "rc == 0 and t('changed') and not t('forbidden') and 'unreachable' not in whys and 'external-link' in whys"
probe hovercard "a card with click and hover listeners is not a delegation root" \
  "rc == 0 and t('Apollo details 48000') and t('Apollo details 48000')['state_path']"
probe vanilla-deleg "one delegated click listener: the real target is found and the container is no control" \
  "rc == 0 and t('Extra info') and t('More')['interactive'] and not nodes[1]['interactive']"
probe deadclick "a click-listening container nothing reacts to fails closed" \
  "rc == 0 and 'unsupported' in whys"
probe dupappend "appended content identical to a sibling is not lost" \
  "rc == 0 and len([n for n in nodes if n['own_text'] == 'Item' and n['visible']]) == 4"
probe fmt "Intl objects are skipped and a Date is read as its ISO string" \
  "rc == 0 and raw['globals'].get('REVENUE') == 1284.5 and isinstance(raw['globals'].get('TODAY'), str) and not raw['data_unreachable']"

# the page must not reach any listener: TCP and UDP on one port
cat >"$work/listen2.py" <<'PY'
import socket, sys, threading
t = socket.socket(); t.bind(("127.0.0.1", 0)); t.listen(16)
port = t.getsockname()[1]
u = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); u.bind(("127.0.0.1", port))
open(sys.argv[1], "w").write(str(port))
hits = [0]
def bump():
    hits[0] += 1
    open(sys.argv[2], "w").write(str(hits[0]))
def tcp():
    while True:
        c, _ = t.accept(); bump(); c.close()
def udp():
    while True:
        u.recvfrom(65535); bump()
threading.Thread(target=udp, daemon=True).start()
tcp()
PY
python3 -I "$work/listen2.py" "$work/port2" "$work/hits2" &
listener2=$!
for _ in $(seq 1 50); do [ -s "$work/port2" ] && break; sleep 0.1; done
port2=$(cat "$work/port2" 2>/dev/null || echo 0)
sed "s#PORT#$port2#g" "$fx/net-egress.html" >"$work/egress.html"
collect "$work/egress.html" "$work/egress.json"; rc=$?
[ "$rc" = 0 ] && ok "egress page collects" || bad "egress page collects (exit $rc)"
[ ! -e "$work/hits2" ] && ok "WebRTC, WebTransport, prefetch and the rest reach no listener (zero hits)" || bad "listener hit $(cat "$work/hits2") times"
check "egress fetch recorded blocked" chk blocked "$work/egress.json" "127.0.0.1:$port2/fetch"
kill "$listener2" 2>/dev/null; wait "$listener2" 2>/dev/null

# 12. a signal to the supervisor takes the worker, Chromium and the temp dir with it
printf '<!doctype html><html><body><script>while(true){}</script></body></html>' >"$work/hang.html"
node "$here/collect.mjs" "$work/hang.html" --out "$work/hang.json" ${pwargs[@]+"${pwargs[@]}"} --timeout 100 >/dev/null 2>&1 &
sup=$!
for _ in $(seq 1 100); do ls "$TMPDIR"/artifact-collect-*/scratch/playwright_* >/dev/null 2>&1 && break; sleep 0.1; done
kill -TERM "$sup" 2>/dev/null; wait "$sup" 2>/dev/null
gone=no
for _ in $(seq 1 100); do
  if ! pgrep -f "$TMPDIR/artifact-collect" >/dev/null && ! ls -d "$TMPDIR"/artifact-collect-* >/dev/null 2>&1; then gone=yes; break; fi
  sleep 0.1
done
[ "$gone" = yes ] && ok "SIGTERM leaves no worker, Chromium or temp dir" || bad "SIGTERM left processes or dirs behind"

# 13. --out and --raw can never be the artifact
cp "$fx/static.html" "$work/own.html"; ln -s own.html "$work/own-link.html"; ln "$work/own.html" "$work/own-hard.html"
own=$(sha "$work/own.html")
for target in own.html own-link.html own-hard.html; do
  node "$here/collect.mjs" "$work/own.html" --out "$work/$target" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && [ "$(sha "$work/own.html")" = "$own" ] && ok "--out $target is refused (exit 2), artifact intact" || bad "--out $target (exit $rc)"
done
e2e vanilla-deleg "units: a delegated click target is a control revealing its content, the container is none" \
  "rc == 0 and revealed_by('More', 'Extra info') and [x['name'] for x in units if x['kind'] == 'control'] == ['More']"
e2e hovercard "units: the card's own text is the control that reveals the details" \
  "rc == 0 and any(x['kind'] == 'control' and x['reveals'] for x in units)"

# 14. review cycle 3: cheap delegation, depth twins, document-level listeners
probe reactlike "a framework root over 160 paragraphs: few clicks, complete, the card is clicked" \
  "rc == 0 and raw['render']['clicks'] <= 8 and not ({'budget', 'depth', 'unsupported'} & set(whys)) and t('Card details 7373') and t('More content 9191')"
probe todo "content that brings its own control completes (identical siblings count as tried)" \
  "rc == 0 and not ({'budget', 'depth', 'unsupported', 'unreachable'} & set(whys))"
probe icon-deleg "an icon with only an aria-label under a delegating container is clicked" \
  "rc == 0 and t('Extra info 5151') and 'unsupported' not in whys"
probe body-deleg "a body-level click listener is recorded as document-level" \
  "rc == 0 and raw['render']['document_click_listeners'] is True"
probe doc-onclick "document.onclick is recorded, the pointer target is clicked" \
  "rc == 0 and raw['render']['document_click_listeners'] is True and t('Secret extra 4242')"
probe doc-mousedown "a document mousedown listener is recorded, the pointer target is clicked" \
  "rc == 0 and raw['render']['document_click_listeners'] is True and t('Secret extra 4242')"
probe doc-nopointer "a document click listener is recorded even when no target shows a pointer" \
  "rc == 0 and raw['render']['document_click_listeners'] is True"

# 15. review cycle 4: a real framework root fails closed, visible effects without DOM change
probe react-real "a framework root with click: flagged, hinted card tried once, content seen" \
  "rc == 0 and raw['render']['document_click_listeners'] is True and t('Card details 7373') and t('More content 9191') and raw['render']['clicks'] <= 8"
probe copy "clipboard, alert and download count as effects, not unsupported" \
  "rc == 0 and 'unsupported' not in whys"

# 7. recorded goldens: the collector is deterministic
for name in static js-tabs static.repin; do
  check "$name has no visible nameless form (its role differs between Chromium versions)" chk namedforms "$work/$name.json"
  check "$name matches golden" chk golden "$work/$name.json" "$fx/$name.raw.json" "${UPDATE_GOLDEN:-0}"
done

echo "collect.test: $pass passed, $fail failed"
[ "$fail" = 0 ]
