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
ncpu=$( (nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4) | head -1)
# capped_units <raw> <name>: units.py on a capped raw file exits 3 and says the page never stabilised
capped_units() {
  python3 -I "$here/units.py" "$1" --out "$work/uc-$2.json" 2>/dev/null; local rc=$?
  check "$2: units exit 3 with the never-stabilised note" chk units "rc == 3 and cov['complete'] is False and any('never stabilised' in n for n in cov['notes'])" "$work/uc-$2.json" "$rc"
}
bundle_copy() { rm -rf "$work/b-$2"; cp -R "$fx/$1" "$work/b-$2"; } # bundle_copy <fixture dir> <name>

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
        need(u["why"] in ("budget", "deadline", "sampled", "external-link", "submit", "input", "depth", "unreachable", "unsupported"), "why " + str(u))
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
    need(raw["render"]["dom_unchanged"] is True, "read-only flags")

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
    # The round count is paced by the browser's frames and idle periods: not a stable
    # number, so a golden records 0 (rawcheck needs the field, an integer >= 0).
    r["settle"] = {**r["settle"], "rounds": 0}
    # Chromium words a blocked request's console error differently between versions
    # and platforms; what was blocked is pinned by render.blocked_requests instead.
    r.pop("console_errors", None)
    r.pop("first_page_errors", None)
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
raw = load(args[0]) if cmd not in ("golden", "units", "same") else None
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
elif cmd == "same":
    a, b = norm(load(args[0])), norm(load(args[1]))
    if a != b:
        import difflib
        print("\n".join(list(difflib.unified_diff(a.splitlines(), b.splitlines(), "run1", "run2", lineterm="", n=1))[:40]))
    need(a == b, "the two runs differ")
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
python3 -I -c "import json,sys; r=json.load(open(sys.argv[1]))['render']; sys.exit(0 if r['dom_unchanged'] else 1)" "$work/again.json" \
  && ok "outerHTML unchanged by the collector" || bad "outerHTML unchanged by the collector"

# 4. sentinels: file:// reads from the page never succeed
token="SENTINEL_TOKEN_$$_$RANDOM"
echo "$token" >"$TMPDIR/sentinel.txt"
collect "$fx/sentinel.html" "$work/sentinel.json"
check "sentinel renders" chk text "$work/sentinel.json" "waiting"
check "sentinel content absent" chk absent "$work/sentinel.json" "$token" "localhost"
check "file:///etc/hosts recorded" chk blocked "$work/sentinel.json" "file:///etc/hosts"
check "../sentinel.txt is a 404 of the virtual origin, never a file read" chk expr "$work/sentinel.json" "'/sentinel.txt' in raw['render']['unserved']"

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
  probe ticker2 "ticker page (the DOM changes every 3 ms): captured as it stood, never ready true (run $run)" \
    "rc == 0 and raw['render']['status'] == 'ok' and raw['render']['settle']['capped'] is True and raw['render']['ready'] == 'unknown' and any(n['role']=='navigation' and n['name']=='Primary' for n in nodes) and any(n['role']=='button' and n['name']=='Export' for n in nodes) and any(n['role']=='heading' and n['name']=='Dashboard' for n in nodes) and any(n['role']=='table' for n in nodes)" --settle-deadline 600
  capped_units "$work/ticker2.json" "ticker2-$run"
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
probe faq60 "a page that never goes quiet (an endless animation) is captured as it stood: ok, capped, ready unknown, cut by the deadline" \
  "rc == 0 and raw['render']['status'] == 'ok' and raw['render']['settle']['capped'] is True and raw['render']['ready'] == 'unknown' and 'deadline' in whys and 'budget' not in whys and raw['render']['deadline_cut'] is True and any(n['own_text'] == 'FAQ' for n in nodes)" --timeout 30 --settle-deadline 1500
capped_units "$work/faq60.json" faq60
probe faq60 "a never-idle page under a 10 s timeout: the soft deadline leaves room for the next path, the watchdog never fires" \
  "rc == 0 and raw['render']['status'] == 'ok' and raw['render'].get('reason') is None and raw['render']['settle']['capped'] is True" --timeout 10 --settle-deadline 1900
probe faq60 "a never-idle page under a 24 s timeout and a 1900 ms settle: ok, never the watchdog" \
  "rc == 0 and raw['render']['status'] == 'ok' and raw['render'].get('reason') is None and raw['render']['settle']['capped'] is True" --timeout 24 --settle-deadline 1900
probe clickloop "a click that hangs the page is listed, the run finishes" \
  "rc == 0 and ('unreachable' in whys or 'unsupported' in whys)" --timeout 30

# animations that never end but only move or spin are not a reason to cap; a finite one is waited for
for page in css-slide css-spinner css-spinner-big css-finite; do
  probe $page "$page settles (not capped)" "rc == 0 and raw['render']['status'] == 'ok' and raw['render']['settle']['capped'] is False and raw['render']['settle']['rounds'] >= 3 and raw['render']['ready'] is True" --settle-deadline 4000
done
probe capped-empty "a capped page with an empty body still fails: exit 1" \
  "rc == 1 and raw['render']['status'] == 'failed' and 'empty' in raw['render']['reason'] and raw['render']['settle']['capped'] is True and raw['render']['ready'] == 'unknown'" --settle-deadline 600
python3 -I "$here/units.py" --check "$work/capped-empty.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "capped failed raw passes the validator (check exits 1, not 2)" || bad "capped failed raw validator exit $rc"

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

# the page must not reach any listener: TCP and UDP on IPv4 loopback, IPv6 loopback and an external address
cat >"$work/listen2.py" <<'PY'
import socket, sys, threading
portfile, hitsfile, ext = sys.argv[1:4]
addrs = [("127.0.0.1", socket.AF_INET), ("::1", socket.AF_INET6), (ext, socket.AF_INET)]
lock = threading.Lock()
def bump(label):
    with lock:
        open(hitsfile, "a").write(label + "\n")
def tcp(sock, label):
    while True:
        c, _ = sock.accept(); bump("tcp " + label); c.close()
def udp(sock, label):
    while True:
        sock.recvfrom(65535); bump("udp " + label)
port = 0
for addr, fam in addrs:
    t = socket.socket(fam, socket.SOCK_STREAM)
    if fam == socket.AF_INET6:
        t.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    t.bind((addr, port)); t.listen(16)
    port = t.getsockname()[1]
    u = socket.socket(fam, socket.SOCK_DGRAM)
    if fam == socket.AF_INET6:
        u.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    u.bind((addr, port))
    threading.Thread(target=udp, args=(u, addr), daemon=True).start()
    threading.Thread(target=tcp, args=(t, addr), daemon=True).start()
open(portfile, "w").write(str(port))
threading.Event().wait()
PY
# an address that is neither loopback nor unspecified: the machine's own, as a routed host would see it
ext_ip=$(python3 -I -c "
import socket
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
try:
    s.connect(('192.0.2.1', 9)); print(s.getsockname()[0])
except OSError:
    pass")
case "$ext_ip" in ""|127.*) bad "egress: no external address on this machine to probe"; ext_ip=127.0.0.1 ;; esac
python3 -I "$work/listen2.py" "$work/port2" "$work/hits2" "$ext_ip" 2>"$work/listen2.err" &
listener2=$!
for _ in $(seq 1 50); do [ -s "$work/port2" ] && break; sleep 0.1; done
port2=$(cat "$work/port2" 2>/dev/null || echo 0)
[ "$port2" != 0 ] && ok "egress listeners are up (127.0.0.1, ::1, $ext_ip; TCP and UDP)" || { cat "$work/listen2.err"; bad "egress listeners are up (no IPv6 loopback?)"; }
sed "s#PORT#$port2#g" "$fx/net-egress.html" >"$work/egress.html"
collect "$work/egress.html" "$work/egress.json"; rc=$?
[ "$rc" = 0 ] && ok "egress page collects" || bad "egress page collects (exit $rc)"
check "egress fetch recorded blocked" chk blocked "$work/egress.json" "127.0.0.1:$port2/fetch"
bundle_copy rt-egress egress
sed -i.bak -e "s#@V4@#127.0.0.1#" -e "s#@V6@#[::1]#" -e "s#@EXT@#$ext_ip#" -e "s#@PORT@#$port2#" "$work/b-egress/page.html"; rm -f "$work/b-egress/page.html.bak"
collect "$work/b-egress" "$work/b-egress.json"; rc=$?
probes="fetch beacon image eventsource iframe prefetch websocket webtransport rtc worker-fetch"
check "every probe ran on every host (a silent no-op probe fails here)" chk expr "$work/b-egress.json" \
  "rc == 0 and all(t(p + ' ' + h) for p in '$probes'.split() for h in ('127.0.0.1', '[::1]', '$ext_ip')) and not any('THREW' in n['own_text'] for n in nodes)" "$rc"
[ ! -s "$work/hits2" ] && ok "fetch, beacon, Image, EventSource, iframe, prefetch, WebSocket, WebTransport, WebRTC and a worker's fetch reach no listener (zero hits, IPv4, IPv6, external)" \
  || bad "a listener was hit: $(tr '\n' ',' <"$work/hits2")"
# the same probes with the context ONLINE (offline: false): the route handler, the WebRTC flag and the dead proxy hold on their own
cat >"$work/online.mjs" <<'JS'
import { createRequire } from "node:module";
import { basename, join } from "node:path";
const [here, pwdir, dir] = process.argv.slice(2);
const modules = basename(pwdir) === "node_modules" ? pwdir : join(pwdir, "node_modules");
const { chromium } = createRequire(join(modules, "noop.js"))(join(modules, "playwright"));
const { createSession, EGRESS_ARGS } = await import(`${here}/session.mjs`);
const { resolveBundle } = await import(`${here}/bundle.mjs`);
const browser = await chromium.launch({ headless: true, args: EGRESS_ARGS });
try {
  const opts = { viewport: "1440x900", settleDeadline: 10000, offline: false };
  const session = createSession({ browser, opts, snapshot: resolveBundle(dir) });
  const { page, close } = await session.openPage();
  const online = await page.evaluate("navigator.onLine");
  const { nodes } = await session.firstRender(page);
  console.log(JSON.stringify({ online, texts: nodes.map((n) => n.own_text) }));
  await close();
} finally {
  await browser.close();
}
JS
node "$work/online.mjs" "$here" "${PLAYWRIGHT_DIR:-$PWD/node_modules}" "$work/b-egress" >"$work/online.json" 2>"$work/online.err"; rc=$?
python3 -I - "$work/online.json" "$ext_ip" "$probes" "$rc" <<'PY' && ok "online (offline: false): every probe ran on every host, and the context really was online" || { cat "$work/online.err"; bad "online (offline: false): probes did not all run"; }
import json, sys
path, ext, probes, rc = sys.argv[1:5]
d = json.load(open(path))
assert rc == "0" and d["online"] is True, d
want = {f"{p} {h}" for p in probes.split() for h in ("127.0.0.1", "[::1]", ext)}
assert want <= set(d["texts"]), sorted(want - set(d["texts"]))
assert not any("THREW" in t for t in d["texts"])
PY
[ ! -s "$work/hits2" ] && ok "online (offline: false): zero hits on IPv4, IPv6 and external listeners for every channel" \
  || bad "online: a listener was hit: $(tr '\n' ',' <"$work/hits2")"
# positive control: each listener does answer a plain client, so zero hits above is the block, not a dead listener
python3 -I - "$port2" "$ext_ip" <<'PY'
import socket, sys
port, ext = int(sys.argv[1]), sys.argv[2]
for addr, fam in (("127.0.0.1", socket.AF_INET), ("::1", socket.AF_INET6), (ext, socket.AF_INET)):
    socket.create_connection((addr, port), 2).close()
    u = socket.socket(fam, socket.SOCK_DGRAM); u.sendto(b"x", (addr, port)); u.close()
PY
for _ in $(seq 1 50); do [ "$(wc -l <"$work/hits2" 2>/dev/null | tr -d ' ')" = 6 ] && break; sleep 0.1; done
want6=$(printf '%s\n' "tcp 127.0.0.1" "tcp ::1" "tcp $ext_ip" "udp 127.0.0.1" "udp ::1" "udp $ext_ip" | sort)
[ "$(sort "$work/hits2" 2>/dev/null)" = "$want6" ] \
  && ok "egress control: all six listeners (TCP and UDP on three addresses) are reachable by a plain client" \
  || bad "egress control: listeners not all reachable: $(tr '\n' ',' <"$work/hits2")"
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

# the supervisor and its children open no listening socket: the served origin is memory, not a port
node "$here/collect.mjs" "$work/hang.html" --out "$work/hang2.json" ${pwargs[@]+"${pwargs[@]}"} --timeout 100 >/dev/null 2>&1 &
sup2=$!
for _ in $(seq 1 100); do ls "$TMPDIR"/artifact-collect-*/scratch/playwright_* >/dev/null 2>&1 && break; sleep 0.1; done
pids=$( { echo "$sup2"; pgrep -f "$TMPDIR/artifact-collect"; } | tr '\n' ',' | sed 's/,$//')
if ! command -v lsof >/dev/null 2>&1; then bad "no listening socket: lsof is missing"
elif [ -z "$pids" ]; then bad "no listening socket: found no collector process to inspect"
elif lsof -nP -a -p "$pids" -iTCP -sTCP:LISTEN 2>/dev/null | grep -q LISTEN; then bad "a collector process listens on a TCP port"
else ok "no collector process (supervisor, worker, Chromium) listens on a TCP port"; fi
kill -TERM "$sup2" 2>/dev/null; wait "$sup2" 2>/dev/null

# the watchdog path survives an unwritable --out: it says so, still removes the temp dir, exits 1
printf '<!doctype html><html><body><script>while(true){}</script></body></html>' >"$work/hang3.html"
node "$here/collect.mjs" "$work/hang3.html" --out "$work/no-such-dir/raw.json" ${pwargs[@]+"${pwargs[@]}"} --timeout 3 >"$work/hang3.out" 2>"$work/hang3.err"; rc=$?
[ "$rc" = 1 ] && grep -q "watchdog fired" "$work/hang3.err" && ok "watchdog with an unwritable --out: exit 1 and the watchdog message" || { cat "$work/hang3.err"; bad "watchdog with an unwritable --out (exit $rc)"; }
ls -d "$TMPDIR"/artifact-collect-* >/dev/null 2>&1 && bad "watchdog with an unwritable --out left its temp dir behind" || ok "watchdog with an unwritable --out leaves no temp dir"
node "$here/collect.mjs" "$fx/static.html" --out "$work/to-big.json" ${pwargs[@]+"${pwargs[@]}"} --timeout 2147484 >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a --timeout beyond the timer limit is a usage error (exit 2)" || bad "--timeout 2147484 (exit $rc)"
node "$here/collect.mjs" "$fx/static.html" --out "$work/to-ok.json" ${pwargs[@]+"${pwargs[@]}"} --timeout 600 >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "--timeout 600 still works (must remain allowed)" || bad "--timeout 600 (exit $rc)"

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

# 16. bundles served from the virtual origin (https://artifact.invalid): the manifest is the authorisation
unlist() { # unlist <name> <path>: drop a path from the copy's bundle.json (the file stays on disk, unlisted)
  python3 -I -c '
import json, sys
p = sys.argv[1] + "/bundle.json"
m = json.load(open(p)); m["files"].remove(sys.argv[2]); json.dump(m, open(p, "w"))' "$work/b-$1" "$2"
}
bprobe() { # bprobe <name> <test name> <expr> [flags]: collects the copy, then the expression must hold
  local name=$1 label=$2 expr=$3; shift 3
  collect "$work/b-$name" "$work/b-$name.json" "$@"; local rc=$?
  check "$label" chk expr "$work/b-$name.json" "$expr" "$rc"
}
REACT_KEYS="['/project/Board.dc.html', '/project/Main.part.html', '/project/board.css', '/project/support.js']"
bundle_copy rt-react react
bprobe react "react-like bundle: async content captured, a click reveals the panel, files served, ready unknown" \
  "rc == 0 and t('Salle Strasbourg') and t('Segment view for Strasbourg') and not any(n['own_text'] == 'All tickets of another scope' for n in nodes) and t('Panel for Strasbourg')['state_path'] and raw['render']['served'] == $REACT_KEYS and raw['render']['unserved'] == [] and raw['render']['ready'] == 'unknown' and raw['render']['origin'] == 'https://artifact.invalid' and raw['render']['mode'] == 'render' and raw['render']['settle']['capped'] is False and raw['render']['settle']['rounds'] >= 3 and raw['source']['bundle']['entry'] == '/project/Board.dc.html'"
check "react raw passes the strict validator" python3 -I "$here/units.py" --check "$work/b-react.json"
"$here/artifact-extract" "$work/b-react" --out "$work/u-react.json" --raw "$work/r-react.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "react units: incomplete (exit 3) with the unknown-readiness note, content is units" chk units \
  "rc == 3 and any('ready' in n for n in cov['notes']) and any('Segment view' in x['evidence'].get('text', '') for x in units)" "$work/u-react.json" "$rc"
bundle_copy rt-react react-norun; unlist react-norun project/support.js
bprobe react-norun "runtime removed from the list: failed render naming the file, seam still carried" \
  "rc == 1 and raw['render']['status'] == 'failed' and '/project/support.js' in raw['render']['reason'] and '/project/support.js' in raw['render']['unserved'] and raw['source']['bundle']['entry'] == '/project/Board.dc.html' and raw['render']['settle']['capped'] is False and raw['render']['ready'] == 'unknown'"
python3 -I "$here/units.py" --check "$work/b-react-norun.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 1 ] && ok "failed react raw passes the validator (check exits 1, not 2)" || bad "failed react raw validator exit $rc"
bundle_copy rt-react react-nocss; unlist react-nocss project/board.css
bprobe react-nocss "stylesheet removed from the list: failed render naming the file" \
  "rc == 1 and raw['render']['status'] == 'failed' and '/project/board.css' in raw['render']['reason']"
bundle_copy rt-react react-nocomp; unlist react-nocomp project/Main.part.html
"$here/artifact-extract" "$work/b-react-nocomp" --out "$work/u-nocomp.json" --raw "$work/r-nocomp.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "component removed: render ok, path in unserved" chk expr "$work/r-nocomp.json" "raw['render']['status'] == 'ok' and raw['render']['unserved'] == ['/project/Main.part.html']" "$rc"
check "component removed: coverage incomplete (exit 3) and the path is named" chk units \
  "rc == 3 and cov['complete'] is False and any('/project/Main.part.html' in n for n in cov['notes'])" "$work/u-nocomp.json" "$rc"

bundle_copy rt-react react-late
sed -i.bak 's#init-comp="seg"#init-comp="seg" delay-ms="1500"#' "$work/b-react-late/project/Board.dc.html"; rm -f "$work/b-react-late/project/Board.dc.html.bak"
bprobe react-late "a mount behind a 1500 ms timer is waited for and captured" \
  "rc == 0 and t('Segment view for Strasbourg') and raw['render']['settle']['capped'] is False" --settle-deadline 60000
# The capped copy never goes quiet (a 3 ms DOM ticker, like ticker2), so the wall-clock deadline caps it
# at any machine speed; the page clock is counted, so a quiet page could settle inside the deadline on a fast one.
bundle_copy rt-react react-late-cap
sed -i.bak 's#init-comp="seg"#init-comp="seg" delay-ms="1500"#' "$work/b-react-late-cap/project/Board.dc.html"; rm -f "$work/b-react-late-cap/project/Board.dc.html.bak"
sed -i.bak 's#</body>#<div id="feed"></div><script>setInterval(function(){var f=document.getElementById("feed");if(f.firstChild){f.firstChild.remove()}else{f.appendChild(document.createElement("b"))}},3);</script></body>#' "$work/b-react-late-cap/project/Board.dc.html"; rm -f "$work/b-react-late-cap/project/Board.dc.html.bak"
bprobe react-late-cap "the same late mount under a 1000 ms settle deadline is captured as it stood: ok, capped, ready unknown" \
  "rc == 0 and raw['render']['status'] == 'ok' and raw['render']['settle']['capped'] is True and raw['render']['settle']['deadline_ms'] == 1000 and raw['render']['ready'] == 'unknown' and raw['source']['bundle']['entry'] == '/project/Board.dc.html'" --settle-deadline 1000
capped_units "$work/b-react-late-cap.json" react-late-cap

bundle_copy rt-urls urls
printf 'SECRET_BYTES_%s' "$$" >"$work/b-urls/secret.txt"
dotname=".e""nv"; printf 'SECRET_BYTES_%s' "$$" >"$work/b-urls/$dotname"
bprobe urls "URL contract: traversal, encoded, dotfile and foreign-origin requests never return an unlisted file" \
  "rc == 0 and t('dotdot: 404:') and t('double-encoded: 404:') and t('dotfile: 404:') and t('host-suffix: failed') and t('userinfo: failed') and t('query-on-listed: 200:OK_BYTES') and t('space-listed: 200:SPACE_BYTES') and t('space-double: 404:') and t('slash-encoded: 404:') and t('nested-listed: 200:DIR_BYTES') and t('post-to-origin: failed') and t('at-sign-listed: 200:ICON_BYTES') and t('plus-script: ran') and t('pipe-script: ran')"
check "URL contract: served and unserved are the exact keys" chk expr "$work/b-urls.json" \
  "raw['render']['served'] == ['/a%20b.txt', '/a+b.js', '/dir/file.txt', '/icon@2x.png', '/k%7Cx.js', '/ok.txt', '/page.html'] and raw['render']['unserved'] == sorted(['/secret.txt', '/%252e%252e/secret.txt', '/.e' + 'nv', '/a%2520b.txt', '/dir%2ffile.txt'])" 0
check "URL contract: foreign origins and a POST are blocked, a served file is not" chk expr "$work/b-urls.json" \
  "'https://artifact.invalid.evil/x' in raw['render']['blocked_requests'] and 'https://artifact.invalid@evil/x' in raw['render']['blocked_requests'] and 'https://artifact.invalid/ok.txt' in raw['render']['blocked_requests'] and 'https://artifact.invalid/a%20b.txt' not in raw['render']['blocked_requests'] and 'https://artifact.invalid/secret.txt' not in raw['render']['blocked_requests']" 0
check "URL contract: no unlisted byte in the raw file" chk absent "$work/b-urls.json" "SECRET_BYTES_$$"

mkdir -p "$work/single"; cp "$fx/rt-single.html" "$work/single/rt-single.html"
printf 'SECRET_BYTES_%s' "$$" >"$work/single/rt-single.secret.txt"
collect "$work/single/rt-single.html" "$work/single.json"; rc=$?
check "single file: the neighbouring file is never served" chk expr "$work/single.json" \
  "rc == 0 and t('neighbour 404:') and raw['render']['served'] == ['/artifact.html'] and raw['render']['unserved'] == ['/rt-single.secret.txt']" "$rc"
check "single file: no neighbour byte in the raw file" chk absent "$work/single.json" "SECRET_BYTES_$$"

bundle_copy rt-click click
bprobe click "a script loaded by a click and listed in the bundle runs (must remain allowed)" \
  "rc == 0 and raw['render']['status'] == 'ok' and '/late.js' in raw['render']['served']"
bundle_copy rt-click click-missing; unlist click-missing late.js
bprobe click-missing "a script a click loads that is not in the bundle fails the render, naming it" \
  "rc == 1 and raw['render']['status'] == 'failed' and '/late.js' in raw['render']['reason']"

# timers: a cleared timer, and a self-rearming chain, never hold a settle forever
printf '<!doctype html><html><body><main><h1>a</h1><p>b</p><p>c</p></main><script>const id=setTimeout(()=>{},50);clearInterval(id)</script></body></html>' >"$work/clear.html"
collect "$work/clear.html" "$work/clear.json" --settle-deadline 4000; rc=$?
check "a timeout cleared through clearInterval does not hold the settle" chk expr "$work/clear.json" "rc == 0 and raw['render']['settle']['capped'] is False and raw['render']['ready'] is True" "$rc"
printf '<!doctype html><html><body><main><h1>a</h1><p>b</p><p>c</p></main><script>function poll(){setTimeout(poll,100)}poll()</script></body></html>' >"$work/poll.html"
collect "$work/poll.html" "$work/poll.json"; rc=$?
check "a timer chain delays the settle at most the horizon, never caps it" chk expr "$work/poll.json" "rc == 0 and raw['render']['settle']['capped'] is False" "$rc"

# the exploration with an injected counted clock: the machine's speed never decides which controls are clicked
cat >"$work/clock.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const COST = 3; // what one settle may cost, in counted units
const tree = () => [
  { tag: "body", role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], parent: null, kind: null, state: "" },
  ...Array.from({ length: 30 }, (_, k) => ({ tag: "button", role: "button", name: `B${k}`, own_text: `B${k}`, visible: true, interactive: true, bbox: [k, 0, 1, 1], parent: 0, kind: "candidate", loc: { k }, state: "" })),
];
// step = units one click advances the fake clock; the deadline is in the same units.
async function run(step, deadline, maxClicks = 150) {
  let now = 0;
  const out = await explore({
    registry: createRegistry(), nodes: tree(), clickDepth: 2, maxClicks, documentListener: false,
    expired: (settles) => now + settles * COST > deadline,
    clickFrom: async () => { now += step; return { nodes: tree() }; },
  });
  return { shape: JSON.stringify([out.reveals, out.unexplored, out.clicks]), out };
}
const fast = await run(1, 1e9);
const slow = await run(3, 1e9);
if (fast.shape !== slow.shape) fail("with a far deadline a slow clock changed the explored set");
if (fast.out.clicks !== 30 || fast.out.deadlineCut) fail("far deadline: every control clicked, no deadline cut");
const cutSlow = await run(3, 60);
const cutFast = await run(1, 60);
if (cutSlow.out.deadlineCut !== true) fail("the slow clock crossed the deadline: deadlineCut must be true");
if (!cutSlow.out.unexplored.some((u) => u.why === "deadline") || cutSlow.out.unexplored.some((u) => u.why === "budget")) fail("a deadline cut is why deadline, never budget");
if (cutFast.out.deadlineCut || cutFast.out.clicks !== 30) fail("the fast clock never crossed the deadline: nothing cut");
const capped = await run(1, 1e9, 5);
if (capped.out.deadlineCut || !capped.out.unexplored.some((u) => u.why === "budget") || capped.out.unexplored.some((u) => u.why === "deadline")) fail("max-clicks gives budget and no deadline cut");
JS
node "$work/clock.mjs" "$here" >"$work/clock.out" 2>&1 && ok "explore: a far deadline gives one explored set for any clock speed; a crossed deadline is why deadline + deadlineCut; max-clicks stays budget" \
  || { cat "$work/clock.out"; bad "explore with an injected counted clock"; }

# control equivalence classes: a repeated control is clicked once, its twins are "sampled"
cat >"$work/classes.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const body = { tag: "body", role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], parent: null, kind: null, state: "" };
const row = (k, label, extra = {}) => [
  { tag: "div", role: "", name: "", own_text: `Row ${k}`, visible: true, interactive: false, bbox: [0, k, 1, 1], parent: 0, kind: null, state: "" },
  { tag: "button", role: "button", name: label, own_text: label, visible: true, interactive: true, bbox: [0, k, 1, 1], parent: 1 + 2 * k, kind: "candidate", loc: { k }, state: "", ...extra },
];
const tree = (labels) => [body, ...labels.flatMap((l, k) => row(k, l))];
// A click that changes the page: the body's state differs from the recorded one.
const changedTree = (labels) => tree(labels).map((n, i) => (i === 0 ? { ...n, state: "clicked" } : n));
async function run(labels, clickFrom = async () => ({ nodes: changedTree(labels) }), extra = {}) {
  const clicked = [];
  const out = await explore({
    registry: createRegistry(), nodes: tree(labels), clickDepth: 1, maxClicks: 150, documentListener: false,
    expired: () => false, ...extra,
    clickFrom: async (steps, loc) => { clicked.push(loc.k); return clickFrom(steps, loc); },
  });
  return { out, clicked };
}
const count = (out, why) => out.unexplored.filter((u) => u.why === why).length;
// 30 rows with the same "Voir" button: one click, 29 sampled.
const rows = await run(Array.from({ length: 30 }, () => "Voir"));
if (rows.clicked.length !== 1 || rows.clicked[0] !== 0) fail(`30 identical rows must give one click, the first: ${rows.clicked}`);
if (count(rows.out, "sampled") !== 29) fail(`29 sampled expected: ${count(rows.out, "sampled")}`);
// Twins are sampled only after a click that changed the page: while clicks change nothing, the next twin is clicked.
const inert = await run(["Voir", "Voir", "Voir"], async () => ({ nodes: tree(["Voir", "Voir", "Voir"]) }));
if (inert.clicked.length !== 3 || count(inert.out, "sampled") !== 0) fail(`clicks that change nothing leave no twin sampled: ${inert.clicked}`);
const second = (() => { let n = 0; return async () => { n += 1; return { nodes: n === 1 ? tree(["Voir", "Voir", "Voir", "Voir"]) : changedTree(["Voir", "Voir", "Voir", "Voir"]) }; }; })();
const open = await run(["Voir", "Voir", "Voir", "Voir"], second);
if (open.clicked.length !== 2 || count(open.out, "sampled") !== 2) fail(`the first twin did nothing, the second changed the page: two clicks, two sampled: ${open.clicked} ${count(open.out, "sampled")}`);
// Two different toolbar buttons are both clicked (must remain allowed).
const bar = await run(["Export", "Print"]);
if (bar.clicked.length !== 2 || count(bar.out, "sampled") !== 0) fail("two different buttons are both clicked, none sampled");
// A failed first click: its twins fail with it, they never read as sampled.
const bad = await run(["Voir", "Voir", "Voir"], async () => ({ failed: "unreachable" }));
if (bad.clicked.length !== 1 || count(bad.out, "sampled") !== 0 || count(bad.out, "unreachable") !== 3) fail(`a failed class: its twins carry the failure: ${JSON.stringify(bad.out.unexplored)}`);
// A class cut by max-clicks: the twins carry the cut (budget), never sampled.
const cut = await run(["A", "Voir", "Voir"], undefined, { maxClicks: 1 });
if (count(cut.out, "sampled") !== 0 || count(cut.out, "budget") !== 2) fail(`a cut class: twins carry the budget cut: ${JSON.stringify(cut.out.unexplored)}`);
// A budget cut of a control already clicked in another state is dropped.
let n = 0;
const moved = await run(["A", "B"], async () => { n += 1; return { nodes: changedTree(n === 1 ? ["A", "B", "C"] : ["A", "B"]) }; }, { maxClicks: 2, clickDepth: 2 });
// Deliberate reversal (pass 5): a budget cut is never dropped, even for a control clicked in another state:
// nothing carries a class outcome across states any more, so a spent budget must always show.
if (!moved.out.unexplored.some((u) => u.why === "budget" && u.control === 4)) fail(`a budget cut of a control clicked in another state is kept: ${JSON.stringify(moved.out.unexplored)}`);
if (!moved.out.unexplored.some((u) => u.why === "budget")) fail("a control never clicked keeps its budget cut");
JS
node "$work/classes.mjs" "$here" >"$work/classes.out" 2>&1 && ok "explore: equivalence classes click one control, the twins are sampled or share its failure, a spent budget always shows its budget cut" \
  || { cat "$work/classes.out"; bad "explore equivalence classes"; }

# Chromium's role for a scrollable wrapper flips between "generic" and none when a side panel opens:
# `generic` is read as no role, so the flip neither renames the wrapper's subtree nor changes the state hash.
cat >"$work/rolenorm.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
// body > wrapper(role) > [button Open, ...]; opening adds a panel under the wrapper.
const tree = (wrapperRole, panel) => [
  node({ tag: "body", parent: null }),
  node({ tag: "div", role: wrapperRole, parent: 0 }),
  node({ tag: "button", role: "button", name: "Open", own_text: "Open", interactive: true, parent: 1, kind: "candidate", loc: { k: 0 } }),
  node({ tag: "p", own_text: "Beta text beta", parent: 1 }),
  ...(panel ? [node({ tag: "p", own_text: "Panel", parent: 1 })] : []),
];
const run = async (before, after) => {
  const registry = createRegistry();
  const out = await explore({
    registry, nodes: tree(before, false), clickDepth: 1, maxClicks: 5, documentListener: false, expired: () => false,
    clickFrom: async () => ({ nodes: tree(after, true), baseNodes: tree(before, false) }),
  });
  return { registry, out };
};
// generic -> none while the panel opens: only the panel is new (5 records, not the wrapper's subtree again).
const flip = await run("generic", "");
if (flip.registry.records.length !== 5) fail(`a role flip generic -> none re-registered nodes: ${flip.registry.records.length} records`);
if (flip.out.reveals.length !== 1 || flip.out.reveals[0].revealed.length !== 1) fail(`only the panel is revealed: ${JSON.stringify(flip.out.reveals)}`);
// A click that only flips the role is no change of the page (the state hash follows the normaliser).
const only = await explore({
  registry: createRegistry(), nodes: tree("generic", false), clickDepth: 1, maxClicks: 5, documentListener: false, expired: () => false,
  clickFrom: async () => ({ nodes: tree("", false), baseNodes: tree("generic", false) }),
});
if (only.reveals.some((r) => r.revealed.length > 0)) fail("a click that only flips generic/none reveals nothing");
// A real role change (navigation -> none) is still a different wrapper (must remain allowed).
const real = await run("navigation", "");
if (real.registry.records.length <= 5) fail(`a real role change still re-registers the wrapper: ${real.registry.records.length} records`);
JS
node "$work/rolenorm.mjs" "$here" >"$work/rolenorm.out" 2>&1 && ok "explore: a wrapper whose role flips between generic and none keeps its nodes and its state hash; a real role change is still a change" \
  || { cat "$work/rolenorm.out"; bad "explore role normaliser"; }

# the text inside a native button or link: once one span's click reached exactly its owner's state, the other spans
# at the same owner shape and path are sampled; any other owner (a list or a row) is untouched
cat >"$work/spans.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
// body > three owners (tag `ownerTag`), each with one span left out under it (`fallbackOf`).
const tree = (ownerTag, last) => {
  const nodes = [node({ tag: "body", parent: null, state: last })];
  for (let k = 0; k < 3; k += 1) {
    const owner = nodes.length;
    nodes.push(node({ tag: ownerTag, role: ownerTag === "button" ? "button" : "", name: `Cell ${k}`, own_text: "", interactive: true, parent: 0, kind: "candidate", loc: { k, s: 0 } }));
    nodes.push(node({ tag: "span", own_text: `value ${k}`, parent: owner, fallbackOf: owner, loc: { k, s: 1 } }));
  }
  return nodes;
};
// `spanReaches(k)`: the state a span's click reaches; an owner's click always reaches `o<k>`.
async function run(ownerTag, spanReaches) {
  const clicked = [];
  const out = await explore({
    registry: createRegistry(), nodes: tree(ownerTag, ""), clickDepth: 1, maxClicks: 50, documentListener: false, expired: () => false,
    clickFrom: async (steps, loc) => {
      clicked.push(`${loc.k}${loc.s ? "s" : "o"}`);
      return { nodes: tree(ownerTag, loc.s ? spanReaches(loc.k) : `o${loc.k}`) };
    },
  });
  return { out, clicked, sampled: out.unexplored.filter((u) => u.why === "sampled-span").length };
}
// The first span reaches exactly its owner's state: the other two are sampled, the owners are all clicked.
const same = await run("button", (k) => `o${k}`);
if (same.clicked.join() !== "0o,0s,1o,2o") fail(`a span that reaches its owner's state samples the others: ${same.clicked}`);
if (same.sampled !== 2) fail(`two spans sampled: ${same.sampled}`);
// A sampled span is as covered as a tried twin: the states reached from it carry no depth row for it.
if (same.out.unexplored.some((u) => u.why === "depth")) fail(`a sampled span carries no depth row: ${JSON.stringify(same.out.unexplored)}`);
// A span that was never sampled (its owner only appears in a reached state) keeps its depth row.
const fourth = (last) => [...tree("button", last), node({ tag: "button", role: "button", name: "Cell 3", interactive: true, parent: 0, kind: "candidate", loc: { k: 3, s: 0 }, visible: last === "o0" }),
  node({ tag: "span", own_text: "value 3", parent: tree("button", last).length, fallbackOf: tree("button", last).length, loc: { k: 3, s: 1 }, visible: last === "o0" })];
const reveal = createRegistry();
const late = await explore({
  registry: reveal, nodes: fourth(""), clickDepth: 1, maxClicks: 50, documentListener: false, expired: () => false,
  clickFrom: async (steps, loc) => ({ nodes: fourth(loc.s ? `o${loc.k}` : `o${loc.k}`) }),
});
if (!late.unexplored.some((u) => u.why === "depth" && reveal.records[u.control].own_text === "value 3")) fail(`a span never sampled keeps its depth row: ${JSON.stringify(late.unexplored)}`);
// The first span reaches more than its owner: nothing is sampled (must remain allowed).
const more = await run("button", (k) => `s${k}`);
if (more.clicked.length !== 6 || more.sampled !== 0) fail(`a span that reaches more than its owner: every span is clicked: ${more.clicked} ${more.sampled}`);
// An owner whose own click changes nothing proves nothing: two no-op clicks never sample the others.
const inert = await explore({
  registry: createRegistry(), nodes: tree("button", ""), clickDepth: 1, maxClicks: 50, documentListener: false, expired: () => false,
  clickFrom: async (steps, loc) => ({ nodes: tree("button", ""), baseNodes: tree("button", "") }),
});
if (inert.clicks !== 6 || inert.unexplored.some((u) => u.why === "sampled-span")) fail(`no-op owner and span clicks sample nothing: ${inert.clicks}`);
// Owners that are not a button or a link (a list or row whose handler reads e.target) are untouched.
const li = await run("li", (k) => `o${k}`);
if (li.clicked.length !== 6 || li.sampled !== 0) fail(`spans under a li are all clicked: ${li.clicked} ${li.sampled}`);
// The named limit: a button's handler that dispatches on which span was hit is not seen: span 2 is never clicked.
if (same.clicked.includes("2s")) fail("the sampled span 2 is never clicked (the named limit)");
JS
node "$work/spans.mjs" "$here" >"$work/spans.out" 2>&1 && ok "explore: spans under a native button are sampled once one reached its owner's state; a span that reaches more, or another owner, is clicked" \
  || { cat "$work/spans.out"; bad "explore spans under a native button"; }

# a Next button: its second press shows Step 3
cat >"$work/next.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
const tree = (k, liked = false) => [
  node({ tag: "body", parent: null }),
  ...(liked ? [node({ tag: "p", own_text: "Thanks", parent: 0 })] : []),
  node({ tag: "h2", role: "heading", name: `Step ${k + 1}`, own_text: `Step ${k + 1}`, parent: 0 }),
  node({ tag: "button", role: "button", name: "Next", own_text: "Next", interactive: true, parent: 0, kind: "candidate", loc: { k: 0 } }),
  node({ tag: "span", own_text: "Like", parent: 0, kind: "candidate", loc: { k: 1 } }),
];
const registry = createRegistry();
const out = await explore({
  registry, nodes: tree(0), clickDepth: 2, maxClicks: 150, documentListener: false, expired: () => false,
  clickFrom: async (steps, loc) => {
    const presses = [...steps, loc].filter((l) => l.k === 0).length;
    const before = steps.filter((l) => l.k === 0).length;
    const liked = (list) => list.some((l) => l.k === 1);
    return { nodes: tree(Math.min(presses, 2), liked([...steps, loc])), baseNodes: tree(Math.min(before, 2), liked(steps)) };
  },
});
if (!registry.records.some((r) => r.own_text === "Step 3")) fail(`the second press of Next is never skipped: ${out.clicks} clicks ${JSON.stringify(out.unexplored)}`);
JS
node "$work/next.mjs" "$here" >"$work/next.out" 2>&1 && ok "explore: the second press of Next is clicked (Step 3 is reached)" \
  || { cat "$work/next.out"; bad "explore the control that reached the state"; }

# the mode gate reads the WHOLE state: a toggle that hides itself, or is re-created, switches a mode all the same
cat >"$work/selectbar.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
// "Select" hides itself and a new bar with "Done" appears (unaligned); Voir then does a bulk selection.
const tree = (select, detail) => [
  node({ tag: "body", parent: null }),
  node({ tag: "button", role: "button", name: select ? "" : "Select", own_text: "Select", interactive: true, parent: 0, kind: select ? null : "candidate", loc: { k: 0 }, visible: !select }),
  node({ tag: "span", own_text: "Voir", parent: 0, kind: "candidate", loc: { k: 1 } }),
  node({ tag: "p", own_text: detail, parent: 0 }),
  ...(select ? [node({ tag: "div", parent: 0 }), node({ tag: "button", role: "button", name: "Done", own_text: "Done", interactive: true, parent: 4, kind: "candidate", loc: { k: 2 } })] : []),
];
const apply = (locs) => {
  let select = false; let detail = "None";
  for (const l of locs) { if (l.k === 0) select = true; if (l.k === 1) detail = select ? "Bulk selection" : "Detail"; if (l.k === 2) select = false; }
  return tree(select, detail);
};
const run = async (apply) => {
  const registry = createRegistry();
  await explore({
    registry, nodes: apply([]), clickDepth: 2, maxClicks: 150, documentListener: false, expired: () => false,
    clickFrom: async (steps, loc) => ({ nodes: apply([...steps, loc]), baseNodes: apply(steps) }),
  });
  return registry.records.some((r) => r.own_text === "Bulk selection");
};
if (!(await run(apply))) fail("a control the click hid is a mode switch: Voir is clicked again and Bulk selection is seen");
// A page with no mode switch has no Bulk selection to see (must remain allowed).
const plain = (locs) => tree(false, locs.some((l) => l.k === 1) ? "Detail" : "None");
if (await run(plain)) fail("without a switch Bulk selection does not exist");
JS
node "$work/selectbar.mjs" "$here" >"$work/selectbar.out" 2>&1 && ok "explore: a toggle that hides itself or is re-created switches a mode over the whole state" \
  || { cat "$work/selectbar.out"; bad "explore whole-state mode gate"; }

# a delegated handler that removes a filter only on its "x" span: the owner's and the label's clicks do nothing
cat >"$work/chip.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
const tree = (filtered) => [
  node({ tag: "body", parent: null }),
  node({ tag: "button", role: "button", name: "Status: Open Remove filter", interactive: true, parent: 0, kind: "candidate", loc: { k: 0 }, visible: filtered }),
  node({ tag: "span", own_text: "Status: Open", parent: 1, fallbackOf: 1, loc: { k: 1 }, visible: filtered }),
  node({ tag: "span", name: "Remove filter", own_text: "x", parent: 1, fallbackOf: 1, loc: { k: 2 }, visible: filtered, attrs: "aria-label,class" }),
  node({ tag: "li", own_text: "Order 1 (open)", parent: 0 }),
  ...(filtered ? [] : [node({ tag: "li", own_text: "Order 3 (closed)", parent: 0 })]),
];
const apply = (locs) => tree(!locs.some((l) => l.k === 2));
const registry = createRegistry();
const out = await explore({
  registry, nodes: apply([]), clickDepth: 2, maxClicks: 150, documentListener: false, expired: () => false,
  clickFrom: async (steps, loc) => ({ nodes: apply([...steps, loc]), baseNodes: apply(steps) }),
});
if (!registry.records.some((r) => r.own_text === "Order 3 (closed)")) fail(`the x span is clicked and removes the filter: ${out.clicks} clicks ${JSON.stringify(out.unexplored)}`);
JS
node "$work/chip.mjs" "$here" >"$work/chip.out" 2>&1 && ok "explore: a span is sampled only when its owner's click changed the page; a handler acting on the x span is reached" \
  || { cat "$work/chip.out"; bad "explore no-op owner and span"; }

# a nameless, textless control is its own class and the revealed controls are clicked or sampled
cat >"$work/iconkey.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
// Class-only tabs; each panel has one nameless, textless icon button (another feature in each panel).
const tree = (tab, out) => [
  node({ tag: "body", parent: null }),
  node({ tag: "button", role: "button", name: "Clients", own_text: "Clients", interactive: true, parent: 0, kind: "candidate", loc: { k: 0 } }),
  node({ tag: "button", role: "button", name: "Suppliers", own_text: "Suppliers", interactive: true, parent: 0, kind: "candidate", loc: { k: 1 } }),
  node({ tag: tab === "a" ? "div" : "nav", parent: 0 }),
  node({ tag: "button", role: "button", interactive: true, parent: 3, kind: "candidate", loc: { k: 2 } }),
  node({ tag: "p", own_text: out, parent: 0 }),
];
const apply = (locs) => {
  let tab = "a"; let out = "";
  for (const l of locs) {
    if (l.k === 0) { tab = "a"; out = ""; }
    if (l.k === 1) { tab = "b"; out = ""; }
    if (l.k === 2) out = tab === "a" ? "Clients refreshed" : "Delete every supplier for good?";
  }
  return tree(tab, out);
};
const registry = createRegistry();
await explore({
  registry, nodes: apply([]), clickDepth: 2, maxClicks: 150, documentListener: false, expired: () => false,
  clickFrom: async (steps, loc) => ({ nodes: apply([...steps, loc]), baseNodes: apply(steps) }),
});
if (!registry.records.some((r) => r.own_text.startsWith("Delete every"))) fail("a nameless control is its own class: the purge button is clicked");
JS
node "$work/iconkey.mjs" "$here" >"$work/iconkey.out" 2>&1 && ok "explore: a nameless, textless control is its own class (the purge button is clicked)" \
  || { cat "$work/iconkey.out"; bad "explore nameless control"; }
cat >"$work/loadmore.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
// One row with "Voir"; "Load more" appends two rows whose "Voir" is the same class.
const tree = (more, detail) => {
  const rows = more ? [0, 1, 2] : [0];
  const nodes = [node({ tag: "body", parent: null }), node({ tag: "ul", role: "list", parent: 0 })];
  for (const r of rows) {
    const li = nodes.length;
    nodes.push(node({ tag: "li", role: "listitem", parent: 1 }));
    nodes.push(node({ tag: "span", own_text: `Order ${r}`, parent: li }));
    nodes.push(node({ tag: "button", role: "button", name: "Voir", own_text: "Voir", interactive: true, parent: li, kind: "candidate", loc: { k: 10 + r } }));
  }
  nodes.push(node({ tag: "button", role: "button", name: "Load more", own_text: "Load more", interactive: true, parent: 0, kind: "candidate", loc: { k: 0 } }));
  nodes.push(node({ tag: "p", own_text: detail, parent: 0 }));
  return nodes;
};
const apply = (locs) => {
  let more = false; let detail = "";
  for (const l of locs) { if (l.k === 0) more = true; else detail = `Detail of order ${l.k - 10}`; }
  return tree(more, detail);
};
const out = await explore({
  registry: createRegistry(), nodes: apply([]), clickDepth: 2, maxClicks: 150, documentListener: false, expired: () => false,
  clickFrom: async (steps, loc) => ({ nodes: apply([...steps, loc]), baseNodes: apply(steps) }),
});
// A control the click revealed was not in the parent snapshot: it is clicked, or listed `sampled` (which carries the note).
if (!out.unexplored.some((u) => u.why === "sampled")) fail(`a revealed control is clicked or sampled: ${JSON.stringify(out.unexplored)}`);
JS
node "$work/loadmore.mjs" "$here" >"$work/loadmore.out" 2>&1 && ok "explore: a control the click revealed is clicked or listed sampled" \
  || { cat "$work/loadmore.out"; bad "explore revealed control"; }

# the gate reads the `open` state of a details (or dialog), which is no control node
cat >"$work/detailsmode.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const node = (o) => ({ role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], kind: null, state: "", ...o });
// "Bulk edit" is a details: Voir selects orders while it is open.
const tree = (open, detail) => [
  node({ tag: "body", parent: null }),
  node({ tag: "details", role: "group", parent: 0, state: `open=${open}` }),
  node({ tag: "summary", role: "button", name: "Bulk edit", own_text: "Bulk edit", interactive: true, parent: 1, kind: "candidate", loc: { k: 0 } }),
  node({ tag: "span", own_text: "Voir", parent: 0, kind: "candidate", loc: { k: 1 } }),
  node({ tag: "p", own_text: detail, parent: 0 }),
];
const apply = (locs, plain) => {
  let open = false; let detail = "None";
  for (const l of locs) {
    if (l.k === 0) { if (!plain) open = !open; else detail = "Toggled"; }
    if (l.k === 1) detail = open ? "Bulk selection" : "Detail";
  }
  return tree(open, detail);
};
const run = async (plain) => {
  const registry = createRegistry();
  await explore({
    registry, nodes: apply([], plain), clickDepth: 2, maxClicks: 150, documentListener: false, expired: () => false,
    clickFrom: async (steps, loc) => ({ nodes: apply([...steps, loc], plain), baseNodes: apply(steps, plain) }),
  });
  return registry.records.some((r) => r.own_text === "Bulk selection");
};
if (!(await run(false))) fail("a details whose open state flips is a mode switch: Voir is clicked again and Bulk selection is seen");
// A details that never changes its state: there is no Bulk selection to see (must remain allowed).
if (await run(true)) fail("with no open state change there is no Bulk selection");
JS
node "$work/detailsmode.mjs" "$here" >"$work/detailsmode.out" 2>&1 && ok "explore: a details whose open state flips switches a mode (read from the details, not from a control)" \
  || { cat "$work/detailsmode.out"; bad "explore details open state"; }

# the page clock is frozen between settles: two runs, the second CPU-starved, read the same time
collect "$fx/clock-elapsed.html" "$work/ce1.json"; rc1=$?
busy=(); for _ in $(seq 1 $(( (ncpu * 12 + 9) / 10 ))); do ( while :; do :; done ) & busy+=($!); done
collect "$fx/clock-elapsed.html" "$work/ce2.json"; rc2=$?
kill "${busy[@]}" 2>/dev/null; wait "${busy[@]}" 2>/dev/null
[ "$rc1" = 0 ] && [ "$rc2" = 0 ] && ok "clock-elapsed collects twice" || bad "clock-elapsed exits $rc1 and $rc2"
check "the page clock reads the same elapsed time in both runs (frozen between counted steps)" chk same "$work/ce1.json" "$work/ce2.json"
check "the elapsed label is there" chk expr "$work/ce1.json" "any(n['own_text'].startswith('elapsed ') for n in nodes)" 0

# no-click replay: a drift that is not the click's is not "the click changed the page"
cat >"$work/drift.mjs" <<'JS'
const { createRegistry, explore } = await import(`${process.argv[2]}/explore.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const tree = (counter) => [
  { tag: "body", role: "", name: "", own_text: "", visible: true, interactive: false, bbox: [0, 0, 1, 1], parent: null, kind: null, state: "" },
  { tag: "p", role: "", name: "", own_text: `Count ${counter}`, visible: true, interactive: false, bbox: [0, 1, 1, 1], parent: 0, kind: null, state: "" },
  { tag: "button", role: "button", name: "Inert", own_text: "Inert", visible: true, interactive: true, bbox: [0, 2, 1, 1], parent: 0, kind: "candidate", clicker: true, loc: { k: 0 }, state: "" },
];
const run = async (clickFrom) => explore({ registry: createRegistry(), nodes: tree(0), clickDepth: 1, maxClicks: 5, documentListener: false, expired: () => false, clickFrom });
// The page drifts by itself (a counter): the click did nothing, and the no-click replay shows it.
const inert = await run(async () => ({ nodes: tree(7), baseNodes: tree(7) }));
if (!inert.unexplored.some((u) => u.why === "unsupported")) fail(`a click that changed nothing beyond the drift fails closed: ${JSON.stringify(inert.unexplored)}`);
// The click really changed the page: the replay without it is unchanged (must remain allowed).
const real = await run(async () => ({ nodes: tree(7), baseNodes: tree(0) }));
if (real.unexplored.some((u) => u.why === "unsupported")) fail("a click that changed the page relative to its no-click replay is exercised");
JS
node "$work/drift.mjs" "$here" >"$work/drift.out" 2>&1 && ok "explore: the click is compared with the page just before it (the no-click replay), not with a state taken at another time" || { cat "$work/drift.out"; bad "explore no-click replay"; }

# what counts as a runtime defining a global: writes on the global object and top-level declarations only
cat >"$work/rtnames.mjs" <<'JS'
const { runtimeWrites } = await import(`${process.argv[2]}/runtimenames.mjs`);
const fail = (m) => { console.error(m); process.exit(1); };
const yes = (code, name) => { if (!runtimeWrites(code).has(name)) fail(`must write ${name}: ${code}`); };
const no = (code, name) => { if (runtimeWrites(code).has(name)) fail(`must not write ${name}: ${code}`); };
yes("window.React = {};", "React");
yes("globalThis.X = 1;", "X");
yes("self . Y = 2;", "Y");
yes("!function(e){e.Lib=1}(self);", "Lib");
yes("(function (root) { root.Lib2 = 1; })(window);", "Lib2");
yes("(function () { this.Lib3 = 1; }).call(this);", "Lib3");
yes("(function (g) { g.Lib4 = 1; }).call(window, window);", "Lib4");
yes("(function(g,f){f(g.React={})})(this,(function(e){e.v=1}));", "React");
yes("(function(c,x){(c=c||self,x(c.React={}))})(this,function(c){c.v=1});", "React");
yes("var t;t((e=e||self).React={});", "React");
yes("const f = (a) => a / 2; window.After = 1;", "After");
no("var cfg = window.DATA || null;", "DATA");
no("// the app sets window.DATA before mounting", "DATA");
no("/* window.DATA = 1 */", "DATA");
no("var s = 'window.DATA = 1';", "DATA");
no("node.data = 1; this.state = 2; hidden.value = 3;", "data");
no("function f(){ window.DATA == 1; }", "DATA");
no('globalThis["React"] = {};', "React");
no('Object.defineProperty(window, "ReactDOM", { value: 1 });', "ReactDOM");
no("!function(e){e.Lib=1}(other);", "Lib");
no("this.Lib5 = 1;", "Lib5");
// An alias counts only at the wrapper's own function level, never in a nested function, method or class.
no("!function(e){function set(e,v){e.data=v}e.Runtime=1}(self);", "data");
yes("!function(e){function set(e,v){e.data=v}e.Runtime=1}(self);", "Runtime");
no("(function(){ function S(d){ this.data = d } this.Runtime = 1; }).call(this);", "data");
yes("(function(){ function S(d){ this.data = d } this.Runtime = 1; }).call(this);", "Runtime");
no("(function(){ class A { m(){ this.data = 1 } } this.R = 1 }).call(this);", "data");
no("function outer(){ (function(){ this.X = 1 }).call(this) }", "X");
no("!function(e){ var f = (e) => { e.data = 1 }; var g = function(e){ e.data2 = 1 }; }(self);", "data");
no("!function(e){ var f = (e) => { e.data = 1 }; var g = function(e){ e.data2 = 1 }; }(self);", "data2");
// A regex literal after an operator is unambiguous and read as one; one that follows `)` or `}` could be
// a division or a regex, and then every confusion direction ends in "data": nothing is attributed.
yes("var close = /\\}\\)/g; var data = {}; window.React = {};", "React");
no("var close = /\\}\\)/g; var data = {}; window.React = {};", "data");
yes("var q = /\"/, m = 'x'; window.After2 = 1;", "After2");
yes("s.replace(/[&<>\"']/g, function (c) { return c; }); window.After3 = 1;", "After3");
no("if (x) /re/.test(y); window.DATA = 1;", "DATA");
no("function f(){} /re/.test(y); window.DATA = 1;", "DATA");
JS
node "$work/rtnames.mjs" "$here" >"$work/rtnames.out" 2>&1 && ok "runtime names: only global-object writes and top-level declarations count; reads, comments, strings, property writes and bracket forms do not" \
  || { cat "$work/rtnames.out"; bad "runtime names driver"; }

# modules reached only through static imports: their bindings are listed too, a cycle ends, a quiet one lists nothing
bundle_copy rt-imports imports
bprobe imports "an entry module that only imports: dependencies' names (two levels, a cycle) are data_unreachable, a quiet module none" \
  "rc == 0 and t('main ran') and t('quiet ran') and set(raw['data_unreachable']) == {'A', 'B', 'DEEP', 'ROWS', 'module:./main.mjs', 'module:/main.mjs', 'module:/data.mjs', 'module:/deep.mjs', 'module:/a.mjs', 'module:/b.mjs', 'module:/quiet.mjs'}"
"$here/artifact-extract" "$work/b-imports" --out "$work/u-imports.json" --raw "$work/r-imports.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "imported bindings make coverage incomplete (exit 3)" chk units "rc == 3 and cov['complete'] is False" "$work/u-imports.json" "$rc"
cat >"$work/imports.mjs" <<'JS'
const { reachableModules, staticImports, MAX_MODULES, SENTINEL_TRUNCATED, SENTINEL_IMPORTMAP } = await import(`${process.argv[2]}/modules.mjs`);
const reachableModuleSources = (a) => reachableModules(a).sources;
const file = (code) => ({ body: Buffer.from(code), type: "text/javascript", sha256: "" });
const fail = (m) => { console.error(m); process.exit(1); };
const files = new Map([
  ["/page.html", file("")],
  ["/m.mjs", file('import "lodash"; import x from "https://elsewhere.invalid/x.mjs"; import "./none.mjs"; import "./q.mjs"; // import "./commented.mjs"\nconst important = 1; import("./dyn.mjs");')],
  ["/q.mjs", file("document.title = 'q';")],
  ["/commented.mjs", file("export const C = 1;")],
  ["/dyn.mjs", file("export const D = 1;")],
  ["/sub/r.mjs", file('export * from "../star.mjs"; export { z as zz } from "./z.mjs"; import def, { n as nn } from "/top.mjs";')],
  ["/star.mjs", file("export const S = 1;")], ["/sub/z.mjs", file("")], ["/top.mjs", file("")],
]);
const docUrl = "https://artifact.invalid/page.html";
const got = reachableModuleSources({ scripts: [{ kind: "module", src: "./m.mjs" }], docUrl, files });
if (got.length !== 2) fail(`bare, foreign, missing, dynamic and commented imports must be ignored: ${got.length}`);
if (JSON.stringify(staticImports('import a from "./x.mjs"; export * from "./y.mjs"')) !== '["./x.mjs","./y.mjs"]') fail("static import and re-export forms");
const rel = reachableModuleSources({ scripts: [{ kind: "module", src: "/sub/r.mjs" }], docUrl, files });
if (rel.length !== 4) fail(`relative, parent and rooted specifiers must resolve: ${rel.length}`);
const inline = reachableModuleSources({ scripts: [{ kind: "module", src: null, text: 'import "./q.mjs"' }, { kind: "classic", src: "/m.mjs" }], docUrl, files });
if (inline.length !== 1) fail(`an inline module's imports are followed, a classic script is not: ${inline.length}`);
const big = new Map(); for (let i = 0; i < 100; i += 1) big.set(`/n${i}.mjs`, file(`import "./n${i + 1}.mjs";`));
if (reachableModuleSources({ scripts: [{ kind: "module", src: "/n0.mjs" }], docUrl, files: big }).length > 17) fail("depth cap 16 not applied");
const wide = new Map([["/w.mjs", file(Array.from({ length: 100 }, (_, i) => `import "./x${i}.mjs";`).join(""))]]); for (let i = 0; i < 100; i += 1) wide.set(`/x${i}.mjs`, file(""));
if (reachableModuleSources({ scripts: [{ kind: "module", src: "/w.mjs" }], docUrl, files: wide }).length > MAX_MODULES) fail("module cap not applied");
const fileJson = (code) => ({ body: Buffer.from(code), type: "application/json", sha256: "" });
const absolute = new Map([["/m.mjs", file('import "https://artifact.invalid/a.mjs"; import "https://elsewhere.invalid/b.mjs";')], ["/a.mjs", file("")]]);
if (reachableModuleSources({ scripts: [{ kind: "module", src: "/m.mjs" }], docUrl, files: absolute }).length !== 2) fail("an absolute specifier of the virtual origin is followed, another origin is not");
const strs = 'document.title = "Rows of image/* uploads"; import {ROWS} from "./data.mjs"; /** c */';
if (JSON.stringify(staticImports(strs)) !== '["./data.mjs"]') fail("a slash-star inside a string must not hide a later import");
const json = new Map([["/m.mjs", file('import ROWS from "./rows.json" with { type: "json" };')], ["/rows.json", fileJson("[1]")]]);
const j = reachableModules({ scripts: [{ kind: "module", src: "/m.mjs" }], docUrl, files: json });
if (JSON.stringify(j.sentinels) !== '["module:/m.mjs","module:/rows.json"]' || j.sources.length !== 1) fail(`a JSON module gets a sentinel and is not lexed as JavaScript: ${JSON.stringify(j)}`);
const sideEffect = new Map([["/m.mjs", file('import "./q.mjs";')], ["/q.mjs", file("document.title = 'q';")]]);
// Deliberate: a module cannot be proven free of data, so a quiet one is a sentinel too.
if (JSON.stringify(reachableModules({ scripts: [{ kind: "module", src: "/m.mjs" }], docUrl, files: sideEffect }).sentinels) !== '["module:/m.mjs","module:/q.mjs"]') fail("every module reached is a sentinel, a quiet one included");
if (JSON.stringify(reachableModules({ scripts: [{ kind: "classic", src: "/m.mjs" }], docUrl, files: sideEffect }).sentinels) !== "[]") fail("a classic script is no sentinel (must remain allowed)");
if (!reachableModules({ scripts: [{ kind: "module", src: "/n0.mjs" }], docUrl, files: big }).sentinels.includes(SENTINEL_TRUNCATED)) fail("a depth cap that truncates the walk leaves a sentinel");
if (!reachableModules({ scripts: [{ kind: "module", src: "/w.mjs" }], docUrl, files: wide }).sentinels.includes(SENTINEL_TRUNCATED)) fail("a module cap that truncates the walk leaves a sentinel");
if (!reachableModules({ scripts: [], docUrl, files, importMap: true }).sentinels.includes(SENTINEL_IMPORTMAP)) fail("an import map leaves a sentinel");
// Linear: the old pattern was cubic on this input; a tokenizer finishes (the suite's watchdog is the guard).
if (staticImports("import" + " ".repeat(20000) + "x").length !== 0) fail("pathological whitespace input");
if (staticImports("import ".repeat(20000)).length !== 0) fail("pathological repeated import input");
JS
node "$work/imports.mjs" "$here" >"$work/imports.out" 2>&1 && ok "module graph walker: bare, foreign, missing, dynamic and commented imports ignored; forms, caps and cycles" || { cat "$work/imports.out"; bad "module graph walker"; }

# modules: a slash-star in a string does not hide an import; a JSON module and a truncating chain leave sentinels
bundle_copy rt-modules mod-str
printf 'document.title = "Rows of image/* uploads"; import { ROWS } from "./data.mjs"; /** c */\n' >"$work/b-mod-str/main.mjs"
sed -i.bak 's#<script type="module" src="./data.mjs"></script>#<script type="module" src="./main.mjs"></script>#' "$work/b-mod-str/page.html"; rm -f "$work/b-mod-str/page.html.bak"
python3 -I -c '
import json, sys
p = sys.argv[1] + "/bundle.json"; m = json.load(open(p)); m["files"].append("main.mjs"); json.dump(m, open(p, "w"))' "$work/b-mod-str"
bprobe mod-str "an import after a string holding a slash-star is still followed: ROWS is listed" \
  "rc == 0 and 'ROWS' in raw['data_unreachable']"
bundle_copy rt-modules mod-json
printf 'import ROWS from "./rows.json" with { type: "json" };\ndocument.getElementById("q").textContent = `json ${ROWS.length}`;\n' >"$work/b-mod-json/quiet.mjs"
printf '[1,2]' >"$work/b-mod-json/rows.json"
python3 -I -c '
import json, sys
p = sys.argv[1] + "/bundle.json"; m = json.load(open(p)); m["files"].append("rows.json"); json.dump(m, open(p, "w"))' "$work/b-mod-json"
"$here/artifact-extract" "$work/b-mod-json" --out "$work/u-modjson.json" --raw "$work/r-modjson.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "a JSON module import leaves a sentinel in data_unreachable and exit 3" chk expr "$work/r-modjson.json" "'module:/rows.json' in raw['data_unreachable'] and t('json 2') is not None" "$rc"
check "a JSON module import: coverage incomplete (exit 3)" test "$rc" = 3
rm -rf "$work/b-chain"; mkdir "$work/b-chain"
for i in $(seq 0 16); do printf 'import "./m%s.mjs";\n' $((i + 1)) >"$work/b-chain/m$i.mjs"; done
printf 'export const ROWS = [1];\n' >"$work/b-chain/m17.mjs"
printf '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Chain</title></head><body><main aria-label="Chain"><h1>Chain</h1><p>One</p><p>Two</p></main><script type="module" src="./m0.mjs"></script></body></html>' >"$work/b-chain/page.html"
python3 -I -c '
import json, sys
files = ["page.html"] + ["m%d.mjs" % i for i in range(18)]
json.dump({"entry": "page.html", "files": files}, open(sys.argv[1] + "/bundle.json", "w"))' "$work/b-chain"
collect "$work/b-chain" "$work/b-chain.json"; rc=$?
check "an 18-module chain is cut by the depth cap: a truncation sentinel, ROWS never named" chk expr "$work/b-chain.json" "rc == 0 and 'module:truncated-at-cap' in raw['data_unreachable'] and 'ROWS' not in raw['data_unreachable']" "$rc"

# finite animations: one that only flips visibility holds the round until it ends; one longer than the horizon does not
probe anim-hidden "a button a finite 400 ms animation reveals is visible, in the inventory and clicked, not capped" \
  "rc == 0 and raw['render']['settle']['capped'] is False and any(n['role'] == 'button' and n['name'] == 'Later' and n['visible'] for n in nodes) and t('Later was clicked')" --settle-deadline 4000
probe anim-long "a finite animation longer than the horizon does not hold the settle" \
  "rc == 0 and raw['render']['settle']['capped'] is False and raw['render']['ready'] is True" --settle-deadline 4000

# a runtime marker that only a click brings in is still a marker: ready is "unknown" (it is true when none is ever seen)
probe marker-click "a click inserts a dc-import in a replay page: ready unknown, settle not capped" \
  "rc == 0 and raw['render']['ready'] == 'unknown' and raw['render']['settle']['capped'] is False"
probe static "a page with no marker anywhere stays ready true (must remain allowed)" \
  "rc == 0 and raw['render']['ready'] is True"

# the wall clock never decides the explored set: two runs, the second CPU-starved, are identical when max-clicks binds
collect "$fx/deadline-ties.html" "$work/dt1.json" --max-clicks 20 --timeout 300; rc1=$?
busy=(); for _ in $(seq 1 $(( (ncpu * 12 + 9) / 10 ))); do ( while :; do :; done ) & busy+=($!); done
collect "$fx/deadline-ties.html" "$work/dt2.json" --max-clicks 20 --timeout 300; rc2=$?
kill "${busy[@]}" 2>/dev/null; wait "${busy[@]}" 2>/dev/null
[ "$rc1" = 0 ] && [ "$rc2" = 0 ] && ok "delegated-click page collects twice (the second under CPU starvation)" || bad "deadline-ties runs exit $rc1 and $rc2"
check "two runs, one CPU-starved: the normalised raw files are identical" chk same "$work/dt1.json" "$work/dt2.json"
check "max-clicks binds first: budget entries, no deadline cut" chk expr "$work/dt1.json" "raw['render']['clicks'] == 20 and 'budget' in whys and 'deadline' not in whys and 'deadline_cut' not in raw['render']" 0
python3 -I "$here/units.py" "$work/dt1.json" --out "$work/dtu1.json" 2>/dev/null; python3 -I "$here/units.py" "$work/dt2.json" --out "$work/dtu2.json" 2>/dev/null
# the units are identical but for render.settle.rounds, a count paced by the browser's frames
check "the units of the two runs are identical (settle.rounds, a timing-paced count, aside)" python3 -I -c '
import json, sys
a, b = (json.load(open(p)) for p in sys.argv[1:3])
for d in (a, b): d["render"]["settle"]["rounds"] = 0
sys.exit(0 if json.dumps(a, sort_keys=True) == json.dumps(b, sort_keys=True) else 1)' "$work/dtu1.json" "$work/dtu2.json"

# fail closed by construction: every module script is a sentinel, whatever the lexer could read
bundle_copy rt-base base
bprobe base "a <base href> page: the raw src and the resolved key are sentinels, and the names are listed" \
  "rc == 0 and t('base module ran') and {'module:data.mjs', 'module:/src/data.mjs', 'ROWS'} <= set(raw['data_unreachable'])"
bundle_copy rt-modules mod-quote
printf '/* " */ import "./data.mjs";\n' >"$work/b-mod-quote/main.mjs"
sed -i.bak 's#<script type="module" src="./data.mjs"></script>#<script type="module" src="./main.mjs"></script>#' "$work/b-mod-quote/page.html"; rm -f "$work/b-mod-quote/page.html.bak"
python3 -I -c '
import json, sys
p = sys.argv[1] + "/bundle.json"; m = json.load(open(p)); m["files"].append("main.mjs"); json.dump(m, open(p, "w"))' "$work/b-mod-quote"
bprobe mod-quote "a quote inside a comment before an import: the sentinels are there and the import is followed" \
  "rc == 0 and {'module:./main.mjs', 'module:/main.mjs', 'module:/data.mjs', 'ROWS'} <= set(raw['data_unreachable'])"
bundle_copy rt-modules mod-decl
printf 'function render() {}\nclass Catalog {}\nexport const ROWS = [1];\n' >"$work/b-mod-decl/data.mjs"
bprobe mod-decl "a module starting with a function and a class declaration: the sentinels and all three names" \
  "rc == 0 and {'module:./data.mjs', 'module:/data.mjs', 'render', 'Catalog', 'ROWS'} <= set(raw['data_unreachable'])"
printf '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Inline module</title></head><body><main aria-label="Inline"><h1>Inline module</h1><p>One</p><p>Two</p></main><script type="module">const X = 1;</script><script type="module">const Y = 2;</script></body></html>' >"$work/inline-module.html"
collect "$work/inline-module.html" "$work/inline-module.json"; rc=$?
check "inline modules are module:inline#1 and #2, with their names" chk expr "$work/inline-module.json" "rc == 0 and {'module:inline#1', 'module:inline#2', 'X', 'Y'} <= set(raw['data_unreachable'])" "$rc"

# navigations are not blocked requests: an out-of-scope board is a navigation target, a missing one is unserved
probe nav-links "a button navigating to another board: render.navigations, nothing blocked, the missing fetch only unserved" \
  "rc == 0 and raw['render']['navigations'] == ['https://artifact.invalid/Second.dc.html'] and raw['render']['blocked_requests'] == [] and raw['render']['unserved'] == ['/Missing.dc.html'] and 'external-link' in whys"
python3 -I "$here/units.py" --check "$work/nav-links.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "navigations: the raw file passes the validator" || bad "navigations: validator exit $rc"

# positive readiness: holes left in a text or an attribute, or unresolved runtime elements, are "unknown"
probe readiness-points "an unbound attribute hole (points=\"{{p}}\") left after load: ready unknown, one hole counted" \
  "rc == 0 and raw['render']['ready'] == 'unknown' and raw['render']['readiness']['holes'] >= 1 and raw['render']['readiness']['pages'] >= 1"
probe readiness-fill "holes inserted then filled one task later: ready true (must remain allowed)" \
  "rc == 0 and raw['render']['ready'] is True and raw['render']['readiness']['holes'] == 0 and raw['render']['readiness']['unresolved'] == 0"
probe marker-click "a click inserting a dc-import stays unknown, counted as unresolved" \
  "rc == 0 and raw['render']['ready'] == 'unknown' and raw['render']['readiness']['unresolved'] >= 1"
bundle_copy rt-react react-replace
sed -i.bak 's#el.after(holder);#el.replaceWith(holder);#' "$work/b-react-replace/project/support.js"; rm -f "$work/b-react-replace/project/support.js.bak"
bprobe react-replace "a runtime that REPLACES its dc-import (as the real one does) leaves nothing unresolved: ready true" \
  "rc == 0 and t('Salle Strasbourg') and raw['render']['ready'] is True and raw['render']['readiness']['unresolved'] == 0"
check "react-like (the dc-import stays in place): unresolved counted, ready unknown" chk expr "$work/b-react.json" "raw['render']['ready'] == 'unknown' and raw['render']['readiness']['unresolved'] >= 1" 0

# the console errors of the first page only say something about the captured frame
probe error-after-click "an error logged only after a click is in console_errors, not in first_page_errors" \
  "rc == 0 and raw['render']['first_page_errors'] == ['early boom'] and 'late boom' in raw['render']['console_errors'] and 'early boom' in raw['render']['console_errors'] and 'late boom' not in raw['render']['first_page_errors']"

# control candidates and classes in a real page
# Deliberate (pass 5): a control with its own click listener is never sampled: each twin is clicked, so
# each has its own evidence that its listener does something (30 clicks at depth 1, no twin excused).
probe rows-voir "30 rows with the same button: every twin is clicked, none excused" \
  "rc == 0 and raw['render']['clicks'] == 30 and 'sampled' not in whys and 'unsupported' not in whys" --click-depth 1
# React sets a no-op `onclick` on every element whose props carry onClick: that is no click listener of the
# control's own, so its twins are sampled (1 click, 29 sampled); rows-voir above, with real listeners, stays at 30.
probe react-noop "30 React rows whose buttons carry the no-op onclick: one click, the other 29 sampled" \
  "rc == 0 and raw['render']['clicks'] == 1 and len([u for u in raw['unexplored'] if u['why'] == 'sampled']) == 29 and t('Opened') is not None" --click-depth 1
probe toolbar "two different toolbar buttons are both clicked, none sampled (must remain allowed)" \
  "rc == 0 and raw['render']['clicks'] == 2 and 'sampled' not in whys" --click-depth 1
# Deliberate: the card is still the one candidate; the spans left out under it are clicked like
# delegated controls, one per class (3 clicks: the card and its two spans, which are different
# siblings of one owner).
probe nested-card "nested pointer spans in a card: the card is the candidate, its spans are clicked as fallbacks" \
  "rc == 0 and raw['render']['clicks'] == 3 and t('Selected 1') is not None and 'unsupported' not in whys" --click-depth 1
probe react-span-button "spans in React buttons that reach exactly their owner's state: one span clicked, the others sampled (7 clicks, not 12)" \
  "rc == 0 and raw['render']['clicks'] == 7 and len([u for u in raw['unexplored'] if u['why'] == 'sampled-span']) == 5 and 'depth' not in whys and t('Opened 5') is not None" --click-depth 1
python3 -I "$here/units.py" "$work/react-span-button.json" --out "$work/react-span-button.units.json" >/dev/null 2>&1; rc=$?
check "react-span-button at depth 1 is complete (the sampled spans carry no depth row of their own)" chk units "rc == 0 and cov['complete']" "$work/react-span-button.units.json" "$rc"
probe carousel-next "a Next button on a delegated handler: its second press is clicked, Step 3 is reached" \
  "rc == 0 and t('Step 3: Invite your team') is not None"
probe react-carousel "a React Next button (no-op onclick): its second press is clicked, Step 3 is reached" \
  "rc == 0 and t('Step 3: Invite your team') is not None"
probe carousel-own "a Next button with its own listener is clicked in every state (must remain allowed)" \
  "rc == 0 and t('Step 3: Invite your team') is not None"
probe select-bar "a Select button that hides itself while a bar with Done appears: the mode's Bulk selection is reached" \
  "rc == 0 and t('Bulk selection: 1 orders') is not None"
probe bulkbar-pressed "an aria-pressed flip while the toolbar header changes role: the mode's Bulk selection is reached" \
  "rc == 0 and t('Bulk selection: 1 orders') is not None"
probe bulkbar-same "the same page with the toolbar unchanged (must remain allowed)" \
  "rc == 0 and t('Bulk selection: 1 orders') is not None"
probe filter-chip "a delegated handler removes the filter only on the x span: it is clicked, the closed orders are seen" \
  "rc == 0 and t('Order 3 (closed)') is not None"
probe icon-tabs-new "class-only tabs, a nameless icon button revealed by the second tab: the purge confirmation is reached" \
  "rc == 0 and t('Delete every supplier for good?') is not None"
probe icon-tabs "class-only tabs with the same structure in both panels: the purge confirmation is reached" \
  "rc == 0 and t('Delete every supplier for good?') is not None"
probe icon-tabs-shift "class-only tabs where the purge button shifts position (must remain allowed)" \
  "rc == 0 and t('Delete every supplier for good?') is not None"
probe details-mode "a details as the mode: Voir selects while Bulk edit is open, Bulk selection is reached" \
  "rc == 0 and t('Bulk selection: 1 orders') is not None"
probe react-props "where React props are present, only the node whose props hold a click handler is a candidate" \
  "rc == 0 and raw['render']['clicks'] == 1 and t('Picked 3') is not None" --click-depth 1

# runtime globals: the names a runtime file named in bundle.json leaves are runtime_globals, not data
bundle_copy rt-runtime runtime
bprobe runtime "the runtime file's names are render.runtime_globals, out of data_unreachable; the page's own data stays" \
  "rc == 0 and raw['render']['runtime_globals'] == ['React', 'ReactDOM', '__dcState'] and raw['data_unreachable'] == [] and raw['globals'].get('DATA') == [{'id': 1, 'total': 40}] and 'React' not in raw['globals']"
check "the runtime_globals raw file passes the validator" python3 -I "$here/units.py" --check "$work/b-runtime.json"
bundle_copy rt-runtime runtime-unnamed
python3 -I -c '
import json, sys
p = sys.argv[1] + "/bundle.json"; m = json.load(open(p)); del m["runtime"]; json.dump(m, open(p, "w"))' "$work/b-runtime-unnamed"
bprobe runtime-unnamed "without a runtime named in bundle.json nothing is attributed: a library holding a function stays unreachable data (must remain allowed)" \
  "rc == 0 and raw['render']['runtime_globals'] == [] and 'ReactDOM' in raw['data_unreachable'] and raw['globals'].get('DATA') is not None"

# pass 5: a control is excused only on its own evidence; a spent budget always shows
probe export2 "two Export buttons in same-shape cards: the one that does nothing visible is unsupported (never excused by the other)" \
  "rc == 0 and 'unsupported' in whys"
probe idx-collide "a nameless dead button is unsupported, not excused by a nameless pin button that appears in the next state" \
  "rc == 0 and 'unsupported' in whys"
probe mode-late2 "a run that hit --max-clicks always carries a budget row (never a false complete)" \
  "rc == 0 and raw['render']['clicks'] == 5 and 'budget' in whys" --max-clicks 5
python3 -I "$here/units.py" "$work/mode-late2.json" --out "$work/mode-late2.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && ok "mode-late2 with a spent budget is incomplete (exit 3)" || bad "mode-late2 units exit $rc"
bundle_copy rt-axios runtime-axios
bprobe runtime-axios "axios.min.js: its nested functions reusing the wrapper's parameter names do not take the page's data" \
  "rc == 0 and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals']"
bundle_copy rt-preact runtime-preact
bprobe runtime-preact "preact's UMD build: the page's data stays data" \
  "rc == 0 and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals']"
bundle_copy rt-shadow runtime-shadow
bprobe runtime-shadow "a nested function rebinding the wrapper's parameter: its write is not the global's, the wrapper's own write is" \
  "rc == 0 and 'Runtime' in raw['render']['runtime_globals'] and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals']"
bundle_copy rt-callthis runtime-callthis
bprobe runtime-callthis "this inside a nested constructor is not the global object; the top-level wrapper's this is" \
  "rc == 0 and 'Runtime' in raw['render']['runtime_globals'] and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals']"
bundle_copy rt-destr runtime-destr
bprobe runtime-destr "a destructuring declaration's initializer is not a declared name" \
  "rc == 0 and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals'] and 'Runtime' in raw['render']['runtime_globals']"
bundle_copy rt-ifre runtime-ifre
bprobe runtime-ifre "an ambiguous slash after an if head makes the declarations unreadable too: data stays data" \
  "rc == 0 and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals']"

# cycle 4: no presumption without evidence
probe lo-ul "rows left out under a list handler that branch on what they show (Archive, Restore) are different controls: Restore is reached" \
  "rc == 0 and t('Restore report 1 to which folder?') is not None and 'sampled' not in whys" --click-depth 1
probe lo-cross-ul "an action that appears only after another click is reached" \
  "rc == 0 and t('Delete client 1 for good?') is not None"
# Twelve rows behind an aria-pressed mode switch spend the whole default budget: honest, never a false complete.
probe mode-late12 "twelve rows behind an aria-pressed mode switch spend the default budget: budget rows, never a false complete" \
  "rc == 0 and raw['render']['clicks'] == 150 and 'budget' in whys"
python3 -I "$here/units.py" "$work/mode-late12.json" --out "$work/mode-late12.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && ok "mode-late12 with a spent budget is incomplete (exit 3)" || bad "mode-late12 units exit $rc"
probe mode-ul "a delegated control is clicked again in a new state: the select mode's Bulk selection is reached" \
  "rc == 0 and t('Bulk selection: 1 orders') is not None"
probe rows-voir "identical twins at the default depth: no twin is unsupported just because its class's effect already holds" \
  "rc == 0 and 'unsupported' not in whys and raw['render']['clicks'] > 1"
python3 -I "$here/units.py" "$work/rows-voir.json" --out "$work/rows-voir.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "rows-voir at the default depth is complete (exit 0)" || bad "rows-voir default depth units exit $rc"
bundle_copy rt-regexopen runtime-regex
bprobe runtime-regex "a regex literal holding a closing brace and paren does not make a local named data a runtime global" \
  "rc == 0 and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals'] and 'React' in raw['render']['runtime_globals']"
bundle_copy rt-umd runtime-umd
bprobe runtime-umd "a UMD wrapper called with this and a factory function attributes React" \
  "rc == 0 and 'React' in raw['render']['runtime_globals']"
bundle_copy rt-react18 runtime-react18
bprobe runtime-react18 "React 18's real UMD build attributes React and leaves the page's data alone" \
  "rc == 0 and 'React' in raw['render']['runtime_globals'] and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals']"
bundle_copy rt-topdecl runtime-topdecl
bprobe runtime-topdecl "a runtime's top-level var and function declarations are the runtime's (the declarations come from the collector's own lexer)" \
  "rc == 0 and 'AppRuntime' in raw['render']['runtime_globals'] and 'bootApp' in raw['render']['runtime_globals'] and 'data' in raw['globals']"

# cycle 3: native controls under a React handler, twins of a click that did nothing, budget on a Design-like list
probe react-check "a native checkbox under a React wrapper handler stays a candidate in every state: Show raw is reached" \
  "rc == 0 and t('Raw payload: id,total,currency') is not None"
probe first-open "twins are sampled only after a click that changed the page: the open first row is clicked, the next one is too" \
  "rc == 0 and raw['render']['clicks'] == 8 and whys.count('sampled') == 4 and t('Detail of order 1') is not None" --click-depth 1
# Deliberate (cycle 4): no presumption that two controls are alike without evidence, and a delegated control
# is clicked again in every state, so a 30-row list with an icon, a name and a meta line spends the budget:
# it ends in `budget` (exit 3) and the way out is a bigger --max-clicks, or --click-depth 1 (208 clicks measured).
probe design-fw "a Design-like list under a small budget ends in budget rows, never in a false complete" \
  "rc == 0 and 'budget' in whys and raw['render']['clicks'] == 40" --max-clicks 40
python3 -I "$here/units.py" "$work/design-fw.json" --out "$work/design-fw.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && ok "design-fw under a small budget is incomplete (exit 3)" || bad "design-fw small budget units exit $rc"
probe design-fw "the same list at depth 1 with a budget of 300 completes" \
  "rc == 0 and 'budget' not in whys and raw['render']['clicks'] < 300" --click-depth 1 --max-clicks 300 --timeout 1200
python3 -I "$here/units.py" "$work/design-fw.json" --out "$work/design-fw.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 0 ] && ok "design-fw at depth 1 is complete (exit 0)" || bad "design-fw depth 1 units exit $rc"
probe nested-card-rows "thirty nested cards at the default depth spend the budget: budget rows, never a false complete" \
  "rc == 0 and raw['render']['clicks'] == 150 and 'budget' in whys"
python3 -I "$here/units.py" "$work/nested-card-rows.json" --out "$work/nested-card-rows.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && ok "nested-card-rows at the default depth is incomplete (exit 3)" || bad "nested-card-rows units exit $rc"
probe nested-card-rows "thirty nested cards at depth 1 stay complete (must remain allowed)" \
  "rc == 0 and 'budget' not in whys and 'unsupported' not in whys" --click-depth 1
python3 -I "$here/units.py" "$work/nested-card.json" --out "$work/nested-card.units.json" >/dev/null 2>&1; rc=$?
check "left-out spans are not promoted to control units" chk units "len([x for x in units if x['kind'] == 'control']) == 1 and not any(x['evidence']['nodes'] in ([5], [6]) for x in units if x['kind'] == 'control')" "$work/nested-card.units.json" "$rc"
bundle_copy rt-objprops runtime-objprops
bprobe runtime-objprops "a runtime writing .data/.state/.props/.value on its own objects does not take the page's window.data" \
  "rc == 0 and 'data' in raw['globals'] and 'data' not in raw['render']['runtime_globals'] and 'React' in raw['render']['runtime_globals']"
bundle_copy rt-readvar runtime-readvar
bprobe runtime-readvar "a bare read (var cfg = window.DATA || null) is not a declaration of DATA" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals']"
bundle_copy rt-comment runtime-comment
bprobe runtime-comment "a comment naming window.DATA is not a declaration" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals']"
bundle_copy rt-assign-forms runtime-forms
bprobe runtime-forms "globalThis[\"React\"]= and defineProperty stay data (fail closed); a UMD parameter write is the runtime's" \
  "rc == 0 and raw['render']['runtime_globals'] == ['Lib'] and 'DATA' in raw['globals'] and 'React' in raw['globals']"

# review fixes: a control's label may sit in a child; twins' containers; candidate rules; runtime attribution
probe accordion "two accordion headers whose label sits in a child span are not twins: both are clicked, both panels render" \
  "rc == 0 and raw['render']['clicks'] == 2 and t('Ships in 2 days') is not None and t('Refund within 30 days') is not None and 'sampled' not in whys" --click-depth 1
# Deliberate: the label spans left out under each item are clicked too, and spans whose text differs
# are different controls (a class needs identical text, name, state and attributes): 6 clicks, 3 items
# and their 3 labels. Returning to 6 is not a weakening: 4 relied on a presumption that twins are alike.
probe nav-plain "three nav items whose labels sit in child spans are three classes: all clicked" \
  "rc == 0 and raw['render']['clicks'] == 6 and t('Revenue 1284') is not None and t('Quarterly export') is not None and t('Delete account') is not None" --click-depth 1
probe row-containers "twin rows with their own click listener: the twin containers take the first click's outcome, none is unsupported" \
  "rc == 0 and raw['render']['clicks'] == 1 and whys.count('sampled') == 4 and 'unsupported' not in whys and t('Row 0 opened') is not None" --click-depth 1
probe doc-rows "a document listener and pointer rows whose cells inherit the cursor: the cells are clicked again" \
  "rc == 0 and t('Detail of a') is not None and t('Detail of b') is not None" --click-depth 1
probe doc-ul "a document listener and a pointer list: each item is clicked" \
  "rc == 0 and t('Detail of a') is not None and t('Detail of c') is not None" --click-depth 1
probe react-parent "a React parent handler that reads e.target: the items left out under it are clicked, each reaches its detail" \
  "rc == 0 and t('Detail of a') is not None and t('Detail of b') is not None and t('Detail of c') is not None and 'unsupported' not in whys" --click-depth 1
probe fw-ul "a framework root and a pointer list whose items inherit the cursor: the items are clicked" \
  "rc == 0 and t('Detail of a') is not None and t('Detail of c') is not None and 'unsupported' not in whys" --click-depth 1
# The owner's own click clears or keeps a selection: the children are judged by their own clicks.
probe react-deselect "a parent click that clears a selection does not stand in for its items: Detail b and c are reached" \
  "rc == 0 and t('Detail of b: refund pending') is not None and t('Detail of c: shipped to Lyon') is not None" --click-depth 1
probe fw-deselect "the same under a framework root: Detail b and c are reached" \
  "rc == 0 and t('Detail of b: refund pending') is not None and t('Detail of c: shipped to Lyon') is not None" --click-depth 1
probe react-tabs "tabs whose active one is already selected: its icon and label children are not listed unsupported, the other tab is reached" \
  "rc == 0 and 'unsupported' not in whys and t('Details body') is not None" --click-depth 1
probe nav-active "a nav whose first item is already active: nothing is listed unsupported, the others are reached" \
  "rc == 0 and 'unsupported' not in whys and t('Quarterly export') is not None" --click-depth 1
probe react-active "a list whose first item is already selected: nothing is listed unsupported, the others are reached" \
  "rc == 0 and 'unsupported' not in whys and t('Message from Bob') is not None" --click-depth 1
probe react-wrapper "a React wrapper handler that closes a menu: its spans are not listed unsupported" \
  "rc == 0 and 'unsupported' not in whys" --click-depth 1
# Sampling only collapses controls whose rendered text is identical; rows with data text are separate controls.
probe rows-click "rows whose data text differs are not sampled: they spend the click budget and end in budget, never complete" \
  "rc == 0 and 'sampled' not in whys and 'budget' in whys and raw['render']['clicks'] == 6" --click-depth 1 --max-clicks 6
python3 -I "$here/units.py" "$work/rows-click.json" --out "$work/rows-click.units.json" >/dev/null 2>&1; rc=$?
[ "$rc" = 3 ] && ok "rows with differing data text and a spent budget are never complete (exit 3)" || bad "rows-click units exit $rc"
bundle_copy rt-mc runtime-mc
bprobe runtime-mc "data one task later is not the runtime's: DATA stays data" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals']"
bundle_copy rt-img runtime-img
bprobe runtime-img "data set by a handler attribute is not the runtime's: DATA stays data" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals']"
bundle_copy rt-fetch runtime-fetch
bprobe runtime-fetch "data fetched by the page's own script is not the runtime's: DATA stays data" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals']"
bundle_copy rt-before runtime-before
bprobe runtime-before "an inline var DATA before the runtime script is data, never a runtime global" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals'] and raw['render']['runtime_globals'] == []"
bundle_copy rt-defer runtime-defer
bprobe runtime-defer "a deferred runtime and an inline window.DATA that ran before it: DATA stays data" \
  "rc == 0 and 'DATA' in raw['globals'] and 'DATA' not in raw['render']['runtime_globals']"
node "$here/collect.mjs" "$fx/static.html" --out "$work/lt-big.json" ${pwargs[@]+"${pwargs[@]}"} --load-timeout 2147483648 >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a --load-timeout beyond the timer limit is a usage error (exit 2)" || bad "--load-timeout 2147483648 (exit $rc)"
node "$here/collect.mjs" "$fx/static.html" --out "$work/sd-big.json" ${pwargs[@]+"${pwargs[@]}"} --settle-deadline 2147483648 >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "a --settle-deadline beyond the timer limit is a usage error (exit 2)" || bad "--settle-deadline 2147483648 (exit $rc)"
collect "$fx/static.html" "$work/lt-ok.json" --load-timeout 5000; rc=$?
[ "$rc" = 0 ] && ok "a normal page loads with --load-timeout set (must remain allowed)" || bad "--load-timeout 5000 (exit $rc)"
collect "$fx/busywait.html" "$work/busywait.json" --load-timeout 1500; rc=$?
check "a page that busy-waits on the page clock fails closed with a reason that names the clock" chk reason "$work/busywait.json" "page clock"

# a settle that caps only after a click: the page was ready at first paint, yet the render is "unknown" and capped
collect "$fx/click-cap.html" "$work/clickcap.json" --settle-deadline 600; rc=$?
check "a settle that caps after a click: ok, capped, ready unknown (never ready true with capped)" chk expr "$work/clickcap.json" "rc == 0 and raw['render']['status'] == 'ok' and raw['render']['settle']['capped'] is True and raw['render']['ready'] == 'unknown'" "$rc"
capped_units "$work/clickcap.json" clickcap

# a listed script that throws while it loads fails the render (the "executes" half of the fail-closed rule)
bundle_copy rt-react react-throws
printf 'throw new Error("runtime boom at load");\n' >"$work/b-react-throws/project/support.js"
bprobe react-throws "a listed runtime that throws at load fails the render with its error" \
  "rc == 1 and raw['render']['status'] == 'failed' and 'runtime boom at load' in raw['render']['reason']"

# blob: and data: URLs are the browser's own: no file of the bundle, no denied request
collect "$fx/blob-data.html" "$work/blob-data.json"; rc=$?
check "a blob script runs, a revoked blob does not fail the render, a data: fetch is not blocked" chk expr "$work/blob-data.json" \
  "rc == 0 and raw['render']['status'] == 'ok' and t('blob script ran') and t('data hello') and t('revoked blob failed') and not any(u.startswith(('data:', 'blob:')) for u in raw['render']['blocked_requests']) and raw['render']['unserved'] == []" "$rc"

# served ES modules: their top-level bindings cannot be read, so they are listed, never silently lost
bundle_copy rt-modules modules
bprobe modules "classic const is a global, a served module's top-level names are data_unreachable (a side-effect-only module adds none)" \
  "rc == 0 and t('classic 1') and t('quiet ran') and raw['globals'].get('X') == 1 and set(raw['data_unreachable']) == {'Hidden', 'ROWS', 'helper', 'inner', 'module:./data.mjs', 'module:/data.mjs', 'module:./quiet.mjs', 'module:/quiet.mjs'}"
check "readiness is decided apart from the module sentinels: no holes, nothing unresolved, ready true" chk expr "$work/b-modules.json" "raw['render']['ready'] is True and raw['render']['readiness']['holes'] == 0 and 'module:/data.mjs' in raw['data_unreachable']" 0
"$here/artifact-extract" "$work/b-modules" --out "$work/u-modules.json" --raw "$work/r-modules.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "served module with top-level names: coverage incomplete (exit 3)" chk units "rc == 3 and cov['complete'] is False" "$work/u-modules.json" "$rc"
bundle_copy rt-modules modules-quiet
sed -i.bak '/data.mjs/d' "$work/b-modules-quiet/page.html"; rm -f "$work/b-modules-quiet/page.html.bak"
# Deliberate: a module cannot be proven free of data, so even a side-effect-only one is a sentinel.
bprobe modules-quiet "a side-effect-only module still leaves its sentinel: module data cannot be read" \
  "rc == 0 and t('quiet ran') and set(raw['data_unreachable']) == {'module:./quiet.mjs', 'module:/quiet.mjs'}"
"$here/artifact-extract" "$work/b-modules-quiet" --out "$work/u-modq.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "any module script makes coverage incomplete (exit 3)" test "$rc" = 3
bprobe react "a page with classic scripts only has no sentinel (must remain allowed)" "rc == 0 and raw['data_unreachable'] == []"

# the page's own requestIdleCallback is faked by the clock; the settle's is the browser's, from an isolated world
cat >"$work/idle.mjs" <<'JS'
import { createRequire } from "node:module";
import { join, basename } from "node:path";
const [here, pwdir] = process.argv.slice(2);
const modules = basename(pwdir) === "node_modules" ? pwdir : join(pwdir, "node_modules");
const { chromium } = createRequire(join(modules, "noop.js"))(join(modules, "playwright"));
const { isolatedRound } = await import(`${here}/page-support.mjs`);
const browser = await chromium.launch({ headless: true });
let code = 1;
try {
  const context = await browser.newContext();
  await context.clock.install({ time: new Date("2024-01-01T00:00:00.000Z") });
  const page = await context.newPage();
  await page.setContent("<p>x</p>");
  const faked = await page.evaluate("!/\\[native code\\]/.test(String(window.requestIdleCallback))");
  const fired = await isolatedRound(page, 5000);
  console.log(JSON.stringify({ faked, fired }));
  code = faked && fired === true ? 0 : 1;
} finally {
  await browser.close();
}
process.exit(code);
JS
node "$work/idle.mjs" "$here" "${PLAYWRIGHT_DIR:-$PWD/node_modules}" >"$work/idle.out" 2>&1 \
  && ok "isolated-world frame and requestIdleCallback fire with the page clock installed (the page's own is faked)" \
  || { cat "$work/idle.out"; bad "isolated-world frame and requestIdleCallback fire with the page clock installed"; }

# 17. template mode (--template): JavaScript off, nothing clicked, holes read as data and never as labels
bundle_copy rt-template tpl
TPL_RAW="rc == 0 and raw['render']['mode'] == 'template' and raw['render']['ready'] == 'unknown' and raw['render']['clicks'] == 0 and raw['reveals'] == [] and raw['unexplored'] == [] and raw['render']['served'] == ['/page.html'] and raw['source']['bundle']['entry'] == '/page.html'"
TPL_NOJS="not any('RAN BY SCRIPT' in n['own_text'] for n in nodes) and t('Board {{title}}')"
TPL_LONG="[n for n in nodes if n['own_text'].startswith('Quarterly')][0]['holes'] == ['lateHole'] and not any('{{' in n['own_text'] for n in nodes if n['own_text'].startswith('Quarterly')) and len([n for n in nodes if n['own_text'].startswith('Quarterly')][0]['own_text']) <= 200"
TPL_ATTR="[n for n in nodes if n['tag'] == 'input'][0]['holes'] == ['hint']"
TPL_COND="[n for n in nodes if n['tag'] == 'sc-if' and n['attrs'].get('test') == 'seen=={{flag}}'][0]['holes'] == ['flag'] and sorted({h for n in nodes for h in n.get('holes', [])}) == ['a {{b', 'cutHole', 'flag', 'hint', 'lateHole', 'title', 'who', 'who2', '{html']"
TPL_ATTRS="[n for n in nodes if n['tag'] == 'sc-if' and n['attrs'].get('init-board') == 'a'][0]['attrs'] == {'test': \"comp=='seg'\", 'init-board': 'a'} and [n for n in nodes if n['tag'] == 'dc-import'][0]['attrs'] == {'name': 'Main', 'init-salle': 'Strasbourg', 'init-comp': 'seg'} and 'attrs' not in [n for n in nodes if n['tag'] == 'p'][0]"
TPL_NEST="(lambda inner: nodes[inner['parent']]['tag'] == 'sc-if' and nodes[inner['parent']]['attrs']['init-board'] == 'a')([n for n in nodes if n['tag'] == 'sc-if' and n['attrs'].get('test') == \"tab=='notes'\"][0])"
# the 200-character cut lands inside a hole (own_text ends in `{{cu`, the hole is whole), a hole ends at its first }},
# a hole split by a comment is one hole, and readiness counts exactly the holes the nodes carry
TPL_CUT="(lambda n: n['own_text'].endswith('{{cu') and len(n['own_text']) == 200 and n['holes'] == ['cutHole'])([n for n in nodes if n['own_text'].startswith('Cutting')][0]) and [n for n in nodes if n['own_text'].startswith('Nested')][0]['holes'] == ['a {{b', '{html'] and [n for n in nodes if n['own_text'].startswith('Split')][0]['holes'] == ['who2']"
TPL_READY="raw['render']['readiness']['holes'] == sum(len(n.get('holes', [])) for n in nodes) == 9"
TPL_DET="raw['render']['determinism']['random_seed'] is None and 'JavaScript is off' in raw['render']['determinism']['clock'] and 'installed at' not in raw['render']['determinism']['clock']"
TPL_ALL="$TPL_RAW and $TPL_NOJS and $TPL_LONG and $TPL_ATTR and $TPL_COND and $TPL_ATTRS and $TPL_NEST and $TPL_CUT and $TPL_READY and $TPL_DET"
bprobe tpl "template mode: no script ran, nothing clicked, holes read untruncated, in attributes and in an sc-if condition, custom attributes kept, a nested sc-if under its parent" "$TPL_ALL" --template
check "the template raw passes the strict validator" python3 -I "$here/units.py" --check "$work/b-tpl.json"
"$here/artifact-extract" "$work/b-tpl" --template --out "$work/u-tpl.json" --raw "$work/r-tpl.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "template units: exit 3, branches nested, no hole as a label, the dc-import listed, holes counted" chk units \
  "rc == 3 and cov['complete'] is False and cov['holes'] == 9 and sum(1 for x in units if x['kind'] == 'branch') == 4 and not any('{{' in x['id'] or '{{' in x['name'] or 'lateHole' in x['id'] for x in units) and any('not rendered by its runtime' in n for n in cov['notes']) and any('dc-import' in n and 'init-salle=\"Strasbourg\"' in n for n in cov['notes']) and any(x['kind'] == 'branch' and x['id'].count('branch:') == 2 for x in units) and any(x['name'] == 'Nested and' and x['holes'] == ['a {{b', '{html'] for x in units) and any(x['name'] == 'Split' and x['holes'] == ['who2'] for x in units) and not any('{{' in x['name'] or '}}' in x['name'] for x in units) and sum(len(x.get('holes', [])) for x in units) == cov['holes']" "$work/u-tpl.json" "$rc"
bprobe tpl "the same bundle without --template runs the page (must remain allowed): mode render, the script ran, no template note" \
  "rc == 0 and raw['render']['mode'] == 'render' and t('RAN BY SCRIPT')"
cat >"$work/template-empty.html" <<'HTML'
<!doctype html><title>Empty</title><body><sc-if test="a"></sc-if></body>
HTML
collect "$work/template-empty.html" "$work/template-empty.json" --template; rc=$?
check "an empty template is still a failed render (exit 1)" chk expr "$work/template-empty.json" "rc == 1 and raw['render']['status'] == 'failed' and raw['render']['mode'] == 'template' and 'empty render' in raw['render']['reason']" "$rc"
# review of the template lot. An sc-if with no box of its own is still a branch.
bundle_copy rt-template-boxless tplbox
BOX_RAW="rc == 0 and raw['render']['mode'] == 'template' and len([n for n in nodes if n['tag'] == 'sc-if']) == 3 and not [n for n in nodes if n['tag'] == 'sc-if' and n['attrs'].get('test') in ('a', 'b') and n['visible']]"
bprobe tplbox "boxless template: three sc-if, the absolute and the display: contents ones have no box of their own" "$BOX_RAW" --template
"$here/artifact-extract" "$work/b-tplbox" --template --out "$work/u-tplbox.json" --raw "$work/r-tplbox.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
BOX_UNITS="rc == 3 and sorted(x['id'] for x in units if x['kind'] == 'branch') == ['main/branch:a', 'main/branch:b', 'main/branch:d'] and {x['name']: x['parent'] for x in units if x['kind'] == 'text'} == {'Abs branch': 'main/branch:a', 'Contents branch': 'main/branch:b', 'Normal branch': 'main/branch:d', 'Board': 'main', 'Static text of the board': 'main'} and [n for n in cov['notes'] if 'not rendered by its runtime' in n and 'every sc-if' in n]"
check "boxless template units: every sc-if is a branch whatever its own box, its content under it, the visible one still a branch" chk units "$BOX_UNITS" "$work/u-tplbox.json" "$rc"
# a rendered page: one grammar for a hole. `{{<!---->who}}` is one hole in the node and in the readiness count.
cat >"$work/render-split.html" <<'HTML'
<!doctype html><title>Split</title><body><main aria-label="Board"><h1>Title</h1><p>Hello {{<!---->who}}</p><p>Other text</p></main></body>
HTML
cat >"$work/render-clean.html" <<'HTML'
<!doctype html><title>Clean</title><body><main aria-label="Board"><h1>Title</h1><p>Hello world</p><p>Other text</p></main></body>
HTML
"$here/artifact-extract" "$work/render-split.html" --out "$work/u-split.json" --raw "$work/r-split.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
SPLIT_RAW="raw['render']['mode'] == 'render' and raw['render']['readiness']['holes'] == 1 and raw['render']['ready'] == 'unknown' and [n for n in nodes if n['own_text'] == 'Hello {{who}}'][0]['holes'] == ['who']"
SPLIT_UNITS="rc == 3 and cov['complete'] is False and any('1 template hole' in n for n in cov['notes']) and [x for x in units if x['name'] == 'Hello'][0]['holes'] == ['who'] and 'holes' not in cov"
check "a hole split by a comment: readiness counts it, the page is not ready" chk expr "$work/r-split.json" "$SPLIT_RAW" "$rc"
check "a rendered page with a hole is incomplete and says so" chk units "$SPLIT_UNITS" "$work/u-split.json" "$rc"
"$here/artifact-extract" "$work/render-clean.html" --out "$work/u-rclean.json" --raw "$work/r-rclean.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "a rendered page with no hole stays ready and complete (must remain allowed)" chk units "rc == 0 and cov['complete'] is True and not any('hole' in n for n in cov['notes'])" "$work/u-rclean.json" "$rc"
# one mutant of the units on a collected raw file: it must write its units before the expression is judged
unitmutant() { # unitmutant <name> <file> <old> <new> <raw> <units expression>
  local name=$1 file=$2 old=$3 new=$4 raw=$5 expr=$6 mut="$work/umut-$1"
  rm -rf "$mut"; mkdir "$mut"; cp "$here"/*.py "$mut"/
  python3 -I - "$mut/$file" "$old" "$new" <<'PY' || { bad "unit mutant $name: the text to undo was not found exactly once"; return 0; }
import sys
path, old, new = sys.argv[1:]
text = open(path, encoding="utf-8").read()
sys.exit(0 if text.count(old) == 1 and open(path, "w", encoding="utf-8").write(text.replace(old, new)) else 1)
PY
  rm -f "$work/umut-$name.json"
  python3 -I "$mut/units.py" "$raw" --out "$work/umut-$name.json" >/dev/null 2>&1; local rc=$?
  check "unit mutant $name: the mutant ran and wrote its units" chk units "rc in (0, 3) and True" "$work/umut-$name.json" "$rc"
  check "unit mutant $name: the expression that pins the rule fails" bash -c '! python3 -I "$0" units "$1" "$2" "$3" >/dev/null 2>&1' "$work/chk.py" "$expr" "$work/umut-$name.json" "$rc"
}
unitmutant unterminated-hole unitparts.py '(?:\}\}|$)' '\}\}' "$work/r-tpl.json" "not any('{{' in x['name'] for x in units)"
unitmutant hole-tail unitparts.py '(?:[^{}]*\}\})*\}*' '' "$work/r-tpl.json" "any(x['name'] == 'Nested and' for x in units)"
unitmutant boxless-branch units.py ' or (self.template and self.in_branch(i))}' '}' "$work/r-tplbox.json" "$BOX_UNITS"
unitmutant render-hole-note units.py 'notes = [*notes, RENDER_HOLES_NOTE % holes]' 'notes = [*notes]' "$work/r-split.json" "$SPLIT_UNITS"
# one mutant per rule of the collector: a copy of its sources with one text undone, and the expression that pins the rule must fail
jsmutant() { # jsmutant <name> <file> <old> <new> <expr> [flags]
  local name=$1 file=$2 old=$3 new=$4 expr=$5 mut="$work/mut-$1"; shift 5
  local bundle=${MUT_BUNDLE:-tpl} # the bundle the mutant collects
  rm -rf "$mut"; mkdir "$mut"; cp "$here"/*.mjs "$here"/collector.js "$here"/*.py "$mut"/
  python3 -I - "$mut/$file" "$old" "$new" <<'PY' || { bad "mutant $name: the text to undo was not found exactly once"; return 0; }
import sys
path, old, new = sys.argv[1:]
text = open(path, encoding="utf-8").read()
sys.exit(0 if text.count(old) == 1 and open(path, "w", encoding="utf-8").write(text.replace(old, new)) else 1)
PY
  rm -f "$work/mut-$name.json"
  node "$mut/collect.mjs" "$work/b-$bundle" ${MUT_MODE_FLAG---template} --out "$work/mut-$name.json" ${pwargs[@]+"${pwargs[@]}"} "$@" >/dev/null 2>&1; local rc=$?
  # the mutant must WRITE its raw file (status ok) before the expression is judged: a mutant that crashes is not a kill
  check "mutant $name: the mutant ran and wrote its raw file" chk expr "$work/mut-$name.json" "raw['render']['status'] == '${MUT_STATUS:-ok}' and '${MUT_REASON:-}' in (raw['render'].get('reason') or '')" "$rc"
  check "mutant $name: the expression that pins the rule fails" bash -c '! python3 -I "$0" expr "$1" "$2" "$3" >/dev/null 2>&1' "$work/chk.py" "$work/mut-$name.json" "$expr" "$rc"
}
jsmutant no-template-flag collect.mjs 'if (arg === "--template") { opts.template = true; continue; }' 'if (arg === "--template") { continue; }' "$TPL_RAW"
jsmutant js-on session.mjs 'javaScriptEnabled: !template' 'javaScriptEnabled: true' "$TPL_NOJS"
jsmutant cut-text-holes collector.js 'return [collapse(joinText(el)), ...attrs]' 'return [collapse(joinText(el)).slice(0, MAX_TEXT), ...attrs]' "$TPL_LONG"
jsmutant attr-holes collector.js 'const HOLE_ATTRS = ["value", "alt", "title", "placeholder", "aria-label"];' 'const HOLE_ATTRS = ["value"];' "$TPL_ATTR"
jsmutant condition-holes collector.js 'const attrs = el.localName === "sc-if" ?' 'const attrs = false ?' "$TPL_COND"
jsmutant no-custom-attrs collector.js 'el.localName.includes("-") && el.attributes.length ?' 'false ?' "$TPL_ATTRS"
jsmutant no-record-holes explore.mjs ' ...(n.holes?.length ? { holes: n.holes } : {}),' '' "$TPL_COND"
jsmutant explores collect.mjs 'if (firstReason || opts.template) {' 'if (firstReason) {' "$TPL_RAW"
jsmutant readiness-per-text collector.js 'holes += countIn(joinText(node));' 'holes += Array.from(node.childNodes).filter((c) => c.nodeType === 3).reduce((n, c) => n + countIn(c.nodeValue), 0);' "$TPL_READY"
jsmutant template-determinism collect.mjs 'random_seed: opts.template ? null : RANDOM_SEED' 'random_seed: RANDOM_SEED' "$TPL_DET"

# second review of the template lot: what the HTML parser moves, what CSS hides, init-* chains, a lone {{, one hole grammar
bundle_copy rt-template-review tplrev
bundle_copy rt-template-clean tplclean
REV_DUP="[n for n in nodes if n['tag'] == 'sc-if' and n['attrs'].get('test') == 'z'][0]['holes'] == ['dup'] and raw['render']['readiness']['holes'] == sum(len(n.get('holes', [])) for n in nodes) == 1"
REV_PARSED="raw['render']['mode'] == 'template' and all(not any(c['parent'] == n['i'] for c in nodes) for n in nodes if n['tag'] == 'sc-if' and n['attrs']['test'] in ('ta', 'tb')) and [n['visible'] for n in nodes if n['own_text'] in ('Branch A content', 'Act')] == [False, False]"
bprobe tplrev "template review page: the parser empties an sc-if in a table, CSS hides a branch's content, an sc-if title hole is read once and counted once" "rc == 0 and $REV_DUP and $REV_PARSED" --template
"$here/artifact-extract" "$work/b-tplrev" --template --out "$work/u-tplrev.json" --raw "$work/r-tplrev.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
REV_UNITS="rc == 3 and sorted(x['id'] for x in units if x['kind'] == 'branch') == ['main/branch:ha', 'main/branch:ha/branch:hb', 'main/branch:rb', 'main/branch:ta', 'main/branch:tb', 'main/branch:w-a-1', 'main/branch:w-b-1', 'main/branch:z'] and cov['renumbered_ties'] == [] and cov['holes'] == 1 and [x['parent'] for x in named('text', 'Branch A content')] == ['main/branch:ha'] and [x['parent'] for x in named('control', 'Act')] == ['main/branch:ha/branch:hb'] and len([n for n in cov['notes'] if 'no content in the page the browser parsed' in n and ('\"test\": \"ta\"' in n or '\"test\": \"tb\"' in n)]) == 2 and [x['condition']['attrs']['role'] for x in units if x['id'] == 'main/branch:rb'] == ['button'] and [n for n in cov['notes'] if 'just before a table' in n] == [n for n in cov['notes'] if 'just before a table' in n and '\"test\": \"z\"' in n] != [] and len([n for n in cov['notes'] if 'just before a table' in n]) == 1"
check "template review units: a childless branch is noted by condition, hidden content is the branch's, the two boards and the role=button branch keep their ids" chk units "$REV_UNITS" "$work/u-tplrev.json" "$rc"
bprobe tplclean "template with no hole and no sc-if: still ready unknown, readiness counts nothing" "rc == 0 and raw['render']['mode'] == 'template' and raw['render']['ready'] == 'unknown' and raw['render']['readiness']['holes'] == 0 and raw['render']['readiness']['unresolved'] == 0 and len(nodes) > 2" --template
cat >"$work/render-lone.html" <<'HTML'
<!doctype html><title>Lone</title><body><main aria-label="Board"><h1>Title</h1><p>Type {{ to open a variable</p></main></body>
HTML
"$here/artifact-extract" "$work/render-lone.html" --out "$work/u-lone.json" --raw "$work/r-lone.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
LONE_UNITS="rc == 0 and cov['complete'] is True and [x['id'] for x in named('text', 'Type {{ to open a variable')] == ['main/text:type-to-open']"
lone_check() { # a rare failure must be diagnosable: print what the render said
  chk units "$LONE_UNITS" "$work/u-lone.json" "$rc" && return 0
  python3 -I -c 'import json, sys
r = json.load(open(sys.argv[1]))["render"]
print("  render.ready=%r render.settle=%r render.reason=%r" % (r.get("ready"), r.get("settle"), r.get("reason")))' "$work/r-lone.json" 2>&1
  return 1
}
check "a lone {{ on a complete render page keeps its name and its id (must remain allowed)" lone_check
unitmutant lone-brace unitparts.py 'end = r"(?:\}\}|$)" if unterminated else r"\}\}"' 'end = r"(?:\}\}|$)"' "$work/r-lone.json" "$LONE_UNITS"
unitmutant hidden-content units.py ' or (self.template and self.in_branch(i))}' ' or (self.template and self.nodes[i]["tag"].lower() == BRANCH_TAG)}' "$work/r-tplrev.json" "$REV_UNITS"
unitmutant empty-branch-note units.py 'notes = [*notes, *import_notes(m), *empty_branch_notes(m), *hidden_outside_notes(m)]' 'notes = [*notes, *import_notes(m), *hidden_outside_notes(m)]' "$work/r-tplrev.json" "$REV_UNITS"
unitmutant branch-before-control units.py 'if template and tag == BRANCH_TAG:' 'if template and tag == BRANCH_TAG and not n["interactive"]:' "$work/r-tplrev.json" "$REV_UNITS"
unitmutant init-chain unitparts.py 'for j in (i, *m.ancestors(i)):' 'for j in (i,):' "$work/r-tplrev.json" "$REV_UNITS"
MUT_BUNDLE=tplrev jsmutant sc-if-attrs-twice collector.js 'const attrs = el.localName === "sc-if" ? Array.from(el.attributes, (a) => a.value) : HOLE_ATTRS.map((a) => el.getAttribute(a) || "");' 'const attrs = [...HOLE_ATTRS.map((a) => el.getAttribute(a) || ""), ...(el.localName === "sc-if" ? Array.from(el.attributes, (a) => a.value) : [])];' "$REV_DUP"
MUT_BUNDLE=tplclean jsmutant template-ready collect.mjs 'const ready = firstReason || opts.template ? "unknown" : readiness(rec);' 'const ready = firstReason ? "unknown" : readiness(rec);' "raw['render']['ready'] == 'unknown'"
jsmutant hole-grammar collector.js '/\{\{[\s\S]*?\}\}/g' '/\{\{[\s\S]*\}\}/g' "$TPL_CUT"

# residuals of the review of the template lot (issue 276): a branch is named by its condition and init-* first, content only in
# hidden branches is read, an sc-if moved out of a table beside kept content is noted
bundle_copy rt-template-names tplnames
"$here/artifact-extract" "$work/b-tplnames" --template --out "$work/u-tplnames.json" --raw "$work/r-tplnames.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
NAMES_UNITS="rc == 3 and sorted(x['id'] for x in units if x['kind'] == 'branch') == ['main/branch:open-a', 'main/branch:open-b', 'main/branch:rb']"
check "titled sc-if branches with different init-* get two ids, a role=button branch is slugged by its condition (no hiding CSS)" chk units "$NAMES_UNITS" "$work/u-tplnames.json" "$rc"
bundle_copy rt-template-names tplretitle
sed 's/title="Tickets"/title="Open tickets"/' "$fx/rt-template-names/page.html" >"$work/b-tplretitle/page.html"
"$here/artifact-extract" "$work/b-tplretitle" --template --out "$work/u-tplretitle.json" --raw "$work/r-tplretitle.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "retitling a branch does not rename it (must remain allowed)" chk units "$NAMES_UNITS" "$work/u-tplretitle.json" "$rc"
unitmutant name-first units.py 'cands = [by_name, ident] if holed or twin else [ident]' 'cands = [by_name, ident]' "$work/r-tplnames.json" "$NAMES_UNITS"
bundle_copy rt-template-hidden tplhidden
HIDDEN_RAW="rc == 0 and raw['render']['status'] == 'ok' and raw['render']['mode'] == 'template'"
bprobe tplhidden "template: a canvas whose content sits only in branches hidden by CSS is read, not refused as empty" "$HIDDEN_RAW" --template
"$here/artifact-extract" "$work/b-tplhidden" --template --out "$work/u-tplhidden.json" --raw "$work/r-tplhidden.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "template hidden-only canvas: units exit 3, the hidden content is the branches'" chk units "rc == 3 and [x['id'] for x in units if x['kind'] == 'branch'] == ['branch:a', 'branch:b']" "$work/u-tplhidden.json" "$rc"
printf '<!doctype html><html><head><title>Empty</title></head><body></body></html>\n' >"$work/tplempty.html"
collect "$work/tplempty.html" "$work/tplempty.json" --template; rc=$?
check "template: a page with really no content still fails as an empty render (must remain allowed)" chk expr "$work/tplempty.json" "rc == 1 and raw['render']['status'] == 'failed' and 'empty render' in raw['render']['reason']" "$rc"
MUT_REASON='empty render' MUT_STATUS=failed MUT_BUNDLE=tplhidden jsmutant branch-count collect.mjs 'n.visible || (template && inBranch(nodes, n))' 'n.visible' "$HIDDEN_RAW" 
bundle_copy rt-template-moved tplmoved
"$here/artifact-extract" "$work/b-tplmoved" --template --out "$work/u-tplmoved.json" --raw "$work/r-tplmoved.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
BT="[n for n in cov['notes'] if 'just before a table' in n]"
MOVED_UNITS="rc == 3 and not any('no content in the page the browser parsed' in n for n in cov['notes']) and sorted(n.split('too: ', 1)[1] for n in $BT) == ['{\"test\": \"legit\"}', '{\"test\": \"mv\"}'] and len([x for x in units if x['kind'] == 'branch']) == 6"
check "template: an sc-if before a table is noted with the true wording (moved or authored); one in a cell, before other content, or moved with a foster-parented neighbour (a known limit) is not" chk units "$MOVED_UNITS" "$work/u-tplmoved.json" "$rc"
unitmutant before-table units.py 'for i in branches if i not in empty and before_table(i))]' 'for i in branches if False)]' "$work/r-tplmoved.json" "$MOVED_UNITS"

# a hole in a condition: the name tells two branches under one init-* apart
bundle_copy rt-template-holes tplholes
"$here/artifact-extract" "$work/b-tplholes" --template --out "$work/u-tplholes.json" --raw "$work/r-tplholes.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
HOLES_UNITS="rc == 3 and sorted(x['id'] for x in units if x['kind'] == 'branch') == ['main/branch:a-b', 'main/branch:admin-footer', 'main/branch:admin-tools', 'main/branch:closed-a', 'main/branch:open-a', 'main/branch:seen-first-b', 'main/branch:seen-second-b', 'main/branch:solo-title']"
check "template: branches whose condition is a hole, or equal once holes are removed, keep distinct ids under one init-* (named by title, then init-*)" chk units "$HOLES_UNITS" "$work/u-tplholes.json" "$rc"
unitmutant hole-condition-name units.py 'holed = any(" ".join(cut(t, i).split()) != " ".join(t.split()) for t in test)' 'holed = False' "$work/r-tplholes.json" "$HOLES_UNITS"
unitmutant lone-brace-is-no-hole units.py 'holed = any(" ".join(cut(t, i).split()) != " ".join(t.split()) for t in test)' 'holed = any("{{" in t for t in test)' "$work/r-tplholes.json" "$HOLES_UNITS"
unitmutant equal-condition-tiebreak units.py 'cands = [by_name, ident] if holed or twin else [ident]' 'cands = [by_name, ident] if holed else [ident]' "$work/r-tplholes.json" "$HOLES_UNITS"
# the same page under the documented JavaScript-off CSS: the hidden sc-if has no accessibility name, its title attribute names it
bundle_copy rt-template-holes-hidden tplholeshidden
"$here/artifact-extract" "$work/b-tplholeshidden" --template --out "$work/u-tplholeshidden.json" --raw "$work/r-tplholeshidden.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
check "template: with sc-if:not(:defined){display:none} the branches keep the same ids (the title attribute is the name)" chk units "$HOLES_UNITS" "$work/u-tplholeshidden.json" "$rc"
unitmutant attrs-title-name units.py 'name = name or next((c for c in (cut(attrs.get(a, ""), i) for a in ("aria-label", "title")) if c), "")' 'name = name' "$work/r-tplholeshidden.json" "$HOLES_UNITS"
# an ordinary page: a select, a hidden input, an icon in a button and a hidden image outside any branch
bundle_copy rt-template-filters tplfilters
"$here/artifact-extract" "$work/b-tplfilters" --template --out "$work/u-tplfilters.json" --raw "$work/r-tplfilters.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
FILTERS_UNITS="rc == 3 and len([n for n in cov['notes'] if n.startswith('1 node(s)') and 'hidden and outside any branch' in n]) == 1"
check "template: the options of a shown select and a hidden input are not counted as hidden content (must remain allowed); the aria-hidden icon of a shown button is the one node counted" chk units "$FILTERS_UNITS" "$work/u-tplfilters.json" "$rc"
unitmutant hidden-outside-controls units.py 'and not n["own_text"].startswith("[input type=hidden]") and not read_elsewhere(i))' 'and not n["own_text"].startswith("[input type=hidden]"))' "$work/r-tplfilters.json" "$FILTERS_UNITS"
unitmutant hidden-outside-input units.py 'and not n["own_text"].startswith("[input type=hidden]") and not read_elsewhere(i))' 'and not read_elsewhere(i))' "$work/r-tplfilters.json" "$FILTERS_UNITS"
# the always-shown content that CSS hides is counted in a note; a page with none gets no such note
bundle_copy rt-template-always tplalways
bprobe tplalways "template: a canvas whose always-shown content is hidden is still read" "rc == 0 and raw['render']['status'] == 'ok'" --template
"$here/artifact-extract" "$work/b-tplalways" --template --out "$work/u-tplalways.json" --raw "$work/r-tplalways.json" ${pwargs[@]+"${pwargs[@]}"} >/dev/null 2>&1; rc=$?
ALWAYS_UNITS="rc == 3 and len([n for n in cov['notes'] if n.startswith('2 node(s) with text, a name or a control are hidden and outside any branch') and ':not(:defined)' in n]) == 1"
check "template: hidden always-shown nodes outside every branch are counted in a coverage note (exit 3)" chk units "$ALWAYS_UNITS" "$work/u-tplalways.json" "$rc"
check "template: a canvas with no hidden node outside a branch gets no such note (must remain allowed)" chk units "not any('hidden and outside any branch' in n for n in cov['notes'])" "$work/u-tplhidden.json" 3
unitmutant hidden-outside-note units.py '*empty_branch_notes(m), *hidden_outside_notes(m)]' '*empty_branch_notes(m)]' "$work/r-tplalways.json" "$ALWAYS_UNITS"
# the gate's real boundary: only branch content counts, only in template mode
bundle_copy rt-template-divhidden tpldivhidden
collect "$work/b-tpldivhidden" "$work/b-tpldivhidden.json" --template; rc=$?
REFUSED="rc == 1 and raw['render']['status'] == 'failed' and 'empty render' in raw['render']['reason']"
check "template: a hidden div of three paragraphs outside any branch is still refused as an empty render" chk expr "$work/b-tpldivhidden.json" "$REFUSED" "$rc"
collect "$work/b-tplhidden" "$work/b-tplhidden-render.json"; rc=$?
check "render mode: a canvas of hidden branches is still refused as an empty render" chk expr "$work/b-tplhidden-render.json" "$REFUSED" "$rc"
MUT_BUNDLE=tpldivhidden jsmutant count-all-template collect.mjs 'n.visible || (template && inBranch(nodes, n))' 'n.visible || template' "$REFUSED"
MUT_MODE_FLAG= MUT_BUNDLE=tplhidden jsmutant count-branch-in-render collect.mjs 'n.visible || (template && inBranch(nodes, n))' 'n.visible || inBranch(nodes, n)' "$REFUSED"

# Chromium's sandbox: Playwright adds --no-sandbox unless chromiumSandbox is true. A stub
# playwright records the launch options of the real one; the default must ask for the
# sandbox, and only --no-sandbox may run without it, saying so in render.sandbox.
real=${PLAYWRIGHT_DIR:-$PWD/node_modules}
[ "$(basename "$real")" = node_modules ] || real=$real/node_modules
mkdir -p "$work/stub/node_modules/playwright"
echo '{"name":"playwright","version":"0.0.0-stub"}' >"$work/stub/node_modules/playwright/package.json"
cat >"$work/stub/node_modules/playwright/index.js" <<JS
const real = require("$real/playwright");
const { chromium } = real;
const launch = chromium.launch.bind(chromium);
chromium.launch = (options) => {
  require("node:fs").appendFileSync("$work/launch.log", JSON.stringify(options) + "\\n");
  require("node:fs").appendFileSync("$work/env.log", Object.keys(process.env).join(" ") + "\\n");
  return launch(options);
};
module.exports = real;
JS
# A host that cannot sandbox: launch rejects whenever the sandbox is asked for (the stub's own
# code decides, no variable), with the message Playwright gives ($2), and succeeds without it.
mkstub() { # mkstub <dir> <rejection message>
  mkdir -p "$1/node_modules/playwright"
  echo '{"name":"playwright","version":"0.0.0-stub"}' >"$1/node_modules/playwright/package.json"
  cat >"$1/node_modules/playwright/index.js" <<JS
const real = require("$real/playwright");
const { chromium } = real;
const launch = chromium.launch.bind(chromium);
chromium.launch = async (options) => {
  require("node:fs").appendFileSync("$1/launch.log", JSON.stringify(options) + "\\n");
  require("node:fs").appendFileSync("$1/env.log", Object.keys(process.env).join(" ") + "\\n");
  if (options.chromiumSandbox === true) throw new Error("$2");
  return launch(options);
};
module.exports = real;
JS
}
mkstub "$work/nosb" 'browserType.launch: Failed to launch the browser process.\nBrowser logs:\n\nChromium sandboxing failed!\n  extra line'
mkstub "$work/missing" "browserType.launch: Executable doesn't exist at /x\\n  extra line"
sandboxed() { env ARTIFACT_TEST_SECRET=x ${SBENV:+"$SBENV"} node "$here/collect.mjs" "$fx/static.html" --out "$work/sb-$1.json" --playwright "${PWSTUB:-$work/stub/node_modules}" "${@:2}" >/dev/null 2>"$work/sb-$1.err"; }
sandboxed on; rc=$?
check "the worker gets PATH and HOME, and not a variable of the caller's shell" python3 -I -c '
import sys
keys = open(sys.argv[1]).read().splitlines()[0].split()
sys.exit(0 if "PATH" in keys and "HOME" in keys and "ARTIFACT_TEST_SECRET" not in keys else 1)' "$work/env.log"
# The launch args are EXACTLY the pinned list below, and EGRESS_ARGS (the one derivation) equals it:
# any other switch (--no-sandbox=1, -no-sandbox, --renderer-cmd-prefix, --gpu-launcher,
# --browser-subprocess-path) fails, and --gpu-sandbox-failures-fatal stays absent (a written limit).
node --input-type=module -e 'const m = await import(process.argv[1]); console.log(JSON.stringify(m.EGRESS_ARGS));' "$here/session.mjs" >"$work/egress-args.json"
check "default launch asks for the Chromium sandbox, its args and EGRESS_ARGS are exactly the pinned list (exit 0)" python3 -I -c '
import json, sys
pinned = ["--force-webrtc-ip-handling-policy=disable_non_proxied_udp", "--proxy-server=socks5://127.0.0.1:9",
          "--proxy-bypass-list=<-loopback>"]
o = json.loads(open(sys.argv[1]).read().splitlines()[0])
sys.exit(0 if sys.argv[2] == "0" and o.get("chromiumSandbox") is True and o.get("args") == pinned and json.load(open(sys.argv[3])) == pinned else 1)' "$work/launch.log" "$rc" "$work/egress-args.json"
check "default render does not name a missing sandbox" chk expr "$work/sb-on.json" "'sandbox' not in raw['render']"
sandboxed off --no-sandbox; rc=$?
check "--no-sandbox launches without it and render.sandbox says false" python3 -I -c '
import json, sys
o = json.loads(open(sys.argv[1]).read().splitlines()[1]); r = json.load(open(sys.argv[3]))["render"]
sys.exit(0 if sys.argv[2] == "0" and o.get("chromiumSandbox") is False and r.get("sandbox") is False else 1)' "$work/launch.log" "$rc" "$work/sb-off.json"
# No silent fallback: a host that cannot sandbox fails the launch (exit 4), writes nothing,
# tries once, and names --no-sandbox; with --no-sandbox the same host runs.
PWSTUB=$work/nosb/node_modules sandboxed rej; rc=$?
check "a host that cannot sandbox exits 4, writes no --out, launches once and names --no-sandbox" python3 -I -c '
import os, sys
log = open(sys.argv[1]).read().splitlines(); err = open(sys.argv[3]).read()
sys.exit(0 if sys.argv[2] == "4" and not os.path.exists(sys.argv[4]) and len(log) == 1 and "--no-sandbox" in err else 1)' "$work/nosb/launch.log" "$rc" "$work/sb-rej.err" "$work/sb-rej.json"
check "a sandbox failure prints the hint alone, not Playwright's first line or its logs" bash -c '! grep -q "sandboxing failed\|Failed to launch\|extra line" "$0"' "$work/sb-rej.err"
check "a sandbox failure says --no-sandbox is the human's call, and that root cannot sandbox" python3 -I -c '
import sys
err = open(sys.argv[1]).read()
sys.exit(0 if "only on the human" in err and "renderer exploit" in err and "non-root" in err else 1)' "$work/sb-rej.err"
# The worker keeps CHROME_DEVEL_SANDBOX (a path, not a secret) and still drops the caller's other variables.
SBENV=CHROME_DEVEL_SANDBOX=/x/chrome-sandbox PWSTUB=$work/nosb/node_modules sandboxed envx
check "the worker keeps CHROME_DEVEL_SANDBOX when set, and not the caller's secret" python3 -I -c '
import sys
keys = open(sys.argv[1]).read().splitlines()[-1].split()
sys.exit(0 if "CHROME_DEVEL_SANDBOX" in keys and "ARTIFACT_TEST_SECRET" not in keys and "PATH" in keys else 1)' "$work/nosb/env.log"
PWSTUB=$work/nosb/node_modules sandboxed rejoff --no-sandbox; rc=$?
check "--no-sandbox on that host runs (exit 0, must remain allowed)" test "$rc" = 0
PWSTUB=$work/missing/node_modules sandboxed miss; rc=$?
check "any other launch failure keeps its first line and the install hint (exit 4)" python3 -I -c '
import sys
err = open(sys.argv[2]).read()
sys.exit(0 if sys.argv[1] == "4" and "Executable doesn" in err and "playwright install chromium" in err and "extra line" not in err and "--no-sandbox" not in err else 1)' "$rc" "$work/sb-miss.err"

# A failed setuid helper is a sandbox failure too: the hint names --no-sandbox, never the reinstall.
mkstub "$work/suid1" 'browserType.launch: Target page, context or browser has been closed\nBrowser logs:\n\n[1:1:0101/000000:FATAL:sandbox_linux.cc(1)] The SUID sandbox helper binary is missing: /nonexistent Aborting now.'
mkstub "$work/suid2" 'browserType.launch: Target page, context or browser has been closed\nBrowser logs:\n\n[1:1:0101/000000:FATAL:sandbox_linux.cc(1)] The SUID sandbox helper binary was found, but is not configured correctly. Rather than run without sandboxing I will now die.'
for n in suid1 suid2; do
  PWSTUB=$work/$n/node_modules sandboxed $n; rc=$?
  check "a failed setuid sandbox helper ($n) exits 4 with the sandbox hint and no reinstall hint" python3 -I -c '
import sys
err = open(sys.argv[2]).read()
sys.exit(0 if sys.argv[1] == "4" and "only on the human" in err and "non-root" in err and "playwright install" not in err else 1)' "$rc" "$work/sb-$n.err"
done
# Any other launch failure prints the browser's own FATAL or ERROR line, not the generic first line.
mkstub "$work/fatal" 'browserType.launch: Target page, context or browser has been closed\nBrowser logs:\n\n[1:1:0101/000000:ERROR:zygote_host.cc(1)] Some other thing broke'
PWSTUB=$work/fatal/node_modules sandboxed fatal; rc=$?
check "a launch failure with a browser ERROR line prints that line and keeps the install hint (exit 4)" python3 -I -c '
import sys
err = open(sys.argv[2]).read()
sys.exit(0 if sys.argv[1] == "4" and "Some other thing broke" in err and "playwright install chromium" in err and "--no-sandbox" not in err else 1)' "$rc" "$work/sb-fatal.err"

# Playwright prefixes every browser log line with `[pid=N][err] `: the reason keeps the FATAL line
# over an earlier ERROR line, accepts the prefix, and an install failure keeps its hint.
mkstub "$work/pidlog" 'browserType.launch: Target page, context or browser has been closed\nBrowser logs:\n\n[pid=31][err] [1102/101010.123:ERROR:base/i18n/icu_util.cc:237] Invalid file descriptor to ICU data received.\nCall log:\n  - <launching> /x/chrome'
PWSTUB=$work/pidlog/node_modules sandboxed pidlog; rc=$?
check "a prefixed [pid=N][err] ERROR line is printed, with the install hint (exit 4)" python3 -I -c '
import sys
err = open(sys.argv[2]).read()
sys.exit(0 if sys.argv[1] == "4" and "Invalid file descriptor" in err and "icu_util" in err and "Target page" not in err and "playwright install chromium" in err else 1)' "$rc" "$work/sb-pidlog.err"
mkstub "$work/pidfatal" 'browserType.launch: Target page, context or browser has been closed\nBrowser logs:\n\n[pid=31][err] [1102/101010.123:ERROR:base/i18n/icu_util.cc:237] Invalid file descriptor to ICU data received.\n[pid=31][err] [1102/101010.456:FATAL:gpu_data_manager_impl_private.cc:42] GPU process isolation failure\nCall log:\n  - <launching> /x/chrome'
PWSTUB=$work/pidfatal/node_modules sandboxed pidfatal; rc=$?
check "a FATAL line after an ERROR line is the one printed" python3 -I -c '
import sys
err = open(sys.argv[2]).read()
sys.exit(0 if sys.argv[1] == "4" and "GPU process isolation failure" in err and "Invalid file descriptor" not in err else 1)' "$rc" "$work/sb-pidfatal.err"

# WebGL: a page that asks and gets null may have rendered a fallback. A stub playwright installs,
# before the collector's own init script, a getContext that answers null (a host without WebGL) or a
# fake context (a host with WebGL) for webgl kinds.
mkglstub() { # mkglstub <dir> <null|fake>
  mkdir -p "$1/node_modules/playwright"
  echo '{"name":"playwright","version":"0.0.0-stub"}' >"$1/node_modules/playwright/package.json"
  cat >"$1/node_modules/playwright/index.js" <<JS
const real = require("$real/playwright");
const { chromium } = real;
const launch = chromium.launch.bind(chromium);
chromium.launch = async (options) => {
  const browser = await launch(options);
  const newContext = browser.newContext.bind(browser);
  browser.newContext = async (o) => {
    const context = await newContext(o);
    await context.addInitScript((mode) => {
      const real = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function getContext(kind, ...rest) {
        if (/webgl/.test(String(kind))) return mode === "null" ? null : { fake: true };
        return real.call(this, kind, ...rest);
      };
    }, "$2");
    return context;
  };
  return browser;
};
module.exports = real;
JS
}
mkglstub "$work/glnull" null
mkglstub "$work/glfake" fake
glrun() { # glrun <name> <stubdir> <html>
  node "$here/collect.mjs" "$3" --out "$work/gl-$1.json" --playwright "$2/node_modules" >/dev/null 2>"$work/gl-$1.err"
}
glrun null "$work/glnull" "$fx/webgl-fallback.html"; rc=$?
check "a page that asked for WebGL and got none records render.webgl_unavailable, and was read from its fallback (exit 0)" python3 -I -c '
import json, sys
raw = json.load(open(sys.argv[2]))
text = json.dumps(raw["nodes"])
sys.exit(0 if sys.argv[1] == "0" and raw["render"].get("webgl_unavailable") is True and "Fallback list" in text else 1)' "$rc" "$work/gl-null.json"
python3 -I "$here/units.py" "$work/gl-null.json" --out "$work/gl-null.units.json" 2>/dev/null; rc=$?
check "its units are not complete (exit 3) and carry the WebGL note" python3 -I -c '
import json, sys
cov = json.load(open(sys.argv[2]))["coverage"]
sys.exit(0 if sys.argv[1] == "3" and cov["complete"] is False and any("WebGL" in n for n in cov["notes"]) else 1)' "$rc" "$work/gl-null.units.json"
glrun fake "$work/glfake" "$fx/webgl-fallback.html"; rc=$?
check "a page whose WebGL context works records no webgl_unavailable and reads the real scene (must remain allowed)" python3 -I -c '
import json, sys
raw = json.load(open(sys.argv[2]))
sys.exit(0 if sys.argv[1] == "0" and "webgl_unavailable" not in raw["render"] and "Rendered scene" in json.dumps(raw["nodes"]) else 1)' "$rc" "$work/gl-fake.json"
glrun twod "$work/glnull" "$fx/canvas-2d.html"; rc=$?
check "a page that never asked for WebGL records none even where WebGL is unavailable (must remain allowed)" python3 -I -c '
import json, sys
raw = json.load(open(sys.argv[2]))
sys.exit(0 if sys.argv[1] == "0" and "webgl_unavailable" not in raw["render"] else 1)' "$rc" "$work/gl-twod.json"

# Linux processes: the launch does not pass --gpu-sandbox-failures-fatal (about 3 s per launch), so the GPU
# process runs unsandboxed with a warning: its state is printed, never asserted as sandboxed. Measured in a container (image rv242-pw: Playwright, headless shell,
# a non-root user); NOT verified in CI: the image is not built there, so the check is skipped (and not
# counted) when docker or the image is absent, and SKILL.md calls it a manual check.
# Seccomp mode 2 alone proves little (an outer filter sets it for every process), so each renderer
# must also carry more seccomp filters than the browser process itself.
if command -v docker >/dev/null 2>&1 && docker image inspect rv242-pw:latest >/dev/null 2>&1; then
  mkdir -p "$work/gpu"
  cat >"$work/gpu/procs.mjs" <<'JS'
import { createRequire } from "node:module";
import { readFileSync, readdirSync } from "node:fs";
const { chromium } = createRequire("/pw/node_modules/noop.js")("/pw/node_modules/playwright");
const { EGRESS_ARGS } = await import("/x/session.mjs");
const browser = await chromium.launch({ headless: true, chromiumSandbox: true, args: EGRESS_ARGS });
const page = await browser.newPage();
await page.setContent("<p>x</p>");
await page.evaluate(() => document.createElement("canvas").getContext("webgl"));
const field = (status, name) => (status.match(new RegExp(`^${name}:\\s*(\\d+)`, "m")) || [])[1];
const procs = {};
for (const pid of readdirSync("/proc").filter((d) => /^\d+$/.test(d))) {
  let raw; let status;
  try { raw = readFileSync(`/proc/${pid}/cmdline`, "utf8"); status = readFileSync(`/proc/${pid}/status`, "utf8"); } catch { continue; }
  const type = (raw.match(/--type=(gpu-process|renderer)/) || [])[1] ?? (/--remote-debugging-pipe/.test(raw) && !/--type=/.test(raw) ? "browser" : null);
  if (type) procs[type] = [...(procs[type] ?? []), { seccomp: field(status, "Seccomp"), filters: Number(field(status, "Seccomp_filters")) }];
}
console.log(JSON.stringify(procs));
await browser.close();
JS
  cat >"$work/gpu/run.sh" <<'SH'
cp -r /root/.cache/ms-playwright /opt/pw-browsers && chown -R node:node /opt/pw-browsers
runuser -u node -- env HOME=/home/node PATH=/usr/local/bin:/usr/bin:/bin PLAYWRIGHT_BROWSERS_PATH=/opt/pw-browsers node /s/procs.mjs 2>/dev/null | tail -1
SH
  docker run --rm --security-opt seccomp=unconfined -v "$work/gpu:/s:ro" -v "$here:/x:ro" rv242-pw:latest bash /s/run.sh >"$work/gpu/out.json" 2>/dev/null
  check "on Linux the default launch has a renderer at Seccomp 2 with more filters than the browser process (GPU process state printed, not asserted)" python3 -I -c '
import json, sys
try: o = json.loads(open(sys.argv[1]).read())
except ValueError: sys.exit(1)
browser = o.get("browser", [])
if not (o.get("renderer") and o.get("gpu-process") and len(browser) == 1):
    sys.exit(1)
floor = browser[0]["filters"]
print("GPU process state (informational, not asserted sandboxed):", o["gpu-process"], file=sys.stderr)
sys.exit(0 if all(p["seccomp"] == "2" and p["filters"] > floor for p in o["renderer"]) else 1)' "$work/gpu/out.json"
else
  echo "skip the Linux renderer-sandbox check: NOT verified in CI (needs docker and the rv242-pw image)"
fi

# Both lots together: a template raw (JavaScript off, no WebGL probe installed) keeps render.mode and
# render.sandbox side by side and never carries render.webgl_unavailable.
bundle_copy rt-template tplsb
collect "$work/b-tplsb" "$work/tplsb.json" --template --no-sandbox; rc=$?
check "template mode with --no-sandbox: mode template, sandbox false, no webgl_unavailable" chk expr "$work/tplsb.json" "rc == 0 and raw['render']['mode'] == 'template' and raw['render']['sandbox'] is False and 'webgl_unavailable' not in raw['render']" "$rc"

# 7. recorded goldens: the collector is deterministic
for name in static js-tabs static.repin; do
  check "$name has no visible nameless form (its role differs between Chromium versions)" chk namedforms "$work/$name.json"
  check "$name matches golden" chk golden "$work/$name.json" "$fx/$name.raw.json" "${UPDATE_GOLDEN:-0}"
done

# the six probe fixtures with recorded goldens: units.test.sh reads them, so they must not go stale
for name in custom-controls delegation filter-apply shadow shared-panel shift; do
  check "$name matches golden" chk golden "$work/$name.json" "$fx/$name.raw.json" "${UPDATE_GOLDEN:-0}"
done

echo "collect.test: $pass passed, $fail failed"
[ "$fail" = 0 ]
