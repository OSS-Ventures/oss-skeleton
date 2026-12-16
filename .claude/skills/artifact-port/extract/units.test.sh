#!/usr/bin/env bash
# Hermetic tests of units.py (artifact-raw/0 -> artifact-units/0) and of artifact-extract's
# exit-code propagation. Needs python3 and jq only: no Node, no browser; `node` is a stub on PATH.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FX="$DIR/fixtures"
TMP=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $1" >&2; }
check() { local name=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$name"; fi; }
units() { python3 -I "$DIR/units.py" "$@"; }
rc_of() { local rc=0; "$@" >"$TMP/stdout" 2>"$TMP/stderr" || rc=$?; echo "$rc"; }
expect_rc() { # name want cmd...
  local name=$1 want=$2; shift 2
  local got; got=$(rc_of "$@")
  if [ "$got" = "$want" ]; then ok; else bad "$name: exit $got, wanted $want"; fi
}
jqe() { local name=$1 file=$2 expr=$3; check "$name" jq -e "$expr" "$file"; }

H64=$(printf 'ab%.0s' $(seq 32))
# fixdigest <raw>: rewrite source.bundle.sha256 as the digest of source.bundle.files (never hand-typed);
# a file it cannot digest (a deliberately malformed bundle) is left as it is
fixdigest() {
  python3 -I - "$DIR" "$1" <<'PY'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
from rawcheck import bundle_digest
try:
    raw = json.load(open(sys.argv[2]))
    raw["source"]["bundle"]["sha256"] = bundle_digest(raw["source"]["bundle"]["files"])
    json.dump(raw, open(sys.argv[2], "w"))
except Exception:
    pass
PY
}
B64=$(printf 'cd%.0s' $(seq 32)) # placeholder, replaced by fixdigest
BASE='{"schema":"artifact-raw/0","source":{"sha256":"'$H64'","bundle":{"sha256":"'$B64'","entry":"/artifact.html","files":[{"path":"/artifact.html","sha256":"'$H64'","bytes":2048}]}},"render":{"viewport":"1440x900","playwright":"1","chromium":"1","status":"ok","reason":"","console_errors":[],"blocked_requests":[],"origin":"https://artifact.invalid","mode":"render","served":["/artifact.html"],"unserved":[],"ready":true,"settle":{"rounds":3,"deadline_ms":10000,"capped":false}},"nodes":[{"i":0,"parent":null,"tag":"main","role":"main","name":"","own_text":"","visible":true,"interactive":false,"bbox":[0,0,1440,900],"state_path":[]}],"scripts":[],"globals":{},"data_unreachable":[],"reveals":[],"unexplored":[]}'
printf '%s' "$BASE" >"$TMP/base.json"; fixdigest "$TMP/base.json"; BASE=$(cat "$TMP/base.json")
# mini <file> <extra nodes json array> [jq filter on the whole raw]
mini() { printf '%s' "$BASE" | jq --argjson x "$2" ".nodes += \$x | ${3:-.}" >"$1"; }
btn() { jq -nc --argjson i "$1" --arg n "$2" --argjson x "$3" '{i:$i,parent:0,tag:"button",role:"button",name:$n,own_text:$n,visible:true,interactive:true,bbox:[$x,10,80,30],state_path:[]}'; }
txt() { jq -nc --argjson i "$1" --arg t "$2" --argjson sp "$3" '{i:$i,parent:0,tag:"p",role:"paragraph",name:"",own_text:$t,visible:true,interactive:false,bbox:[0,100,200,20],state_path:$sp}'; }

# (1) static-like raw -> expected units; (--check alone stays allowed)
expect_rc "static exits 0" 0 units "$FX/hand-static.raw.json" --out "$TMP/static.json"
check "static matches expected" diff "$FX/hand-static.units.json" "$TMP/static.json"
jqe "static kinds" "$TMP/static.json" '([.units[].kind]|unique) == ["chart","control","data","list","region","table","text"]'
jqe "static table has 3 columns" "$TMP/static.json" '[.units[]|select(.kind=="table")][0] | (.columns|length) == 3 and .rows == 2 and .columns[2].sample == "$1,284.50"'
jqe "static chart has 2 series" "$TMP/static.json" '[.units[]|select(.kind=="chart")][0] | .series == ["2025","2026"] and .render == "svg" and .opaque == false and .legend == ["2025","2026"]'
jqe "static list counts items" "$TMP/static.json" '[.units[]|select(.kind=="list")][0] | .count == 2 and .item_fields == ["span","span"]'
jqe "static data shown_in" "$TMP/static.json" '[.units[]|select(.key=="ORDERS[].total")][0] | .source == "global:ORDERS" and (.shown_in|length) == 1'
jqe "static coverage adds up" "$TMP/static.json" '.coverage | .complete and .visible_nodes == (.assigned + ([.rolled_up[]]|add) + (.unassigned|length))'
jqe "static rolls decorative nodes up" "$TMP/static.json" '.coverage.rolled_up["main/region:orders"] == 2'
jqe "static hidden node ignored" "$TMP/static.json" '[.units[].evidence.text]|index("hidden text")|not'
expect_rc "--check accepts a valid raw" 0 units --check "$FX/hand-static.raw.json"

# (2) tabs and a modal revealed by clicks
expect_rc "tabs exits 0" 0 units "$FX/hand-tabs.raw.json" --out "$TMP/tabs.json"
check "tabs matches expected" diff "$FX/hand-tabs.units.json" "$TMP/tabs.json"
jqe "revealed panel is a child of its tab" "$TMP/tabs.json" '[.units[]|select(.id=="main/control:details/region:details")][0].parent == "main/control:details"'
jqe "control lists what it reveals" "$TMP/tabs.json" '[.units[]|select(.id=="main/control:details")][0].reveals == ["main/control:details/region:details"]'
jqe "modal content nests under the dialog" "$TMP/tabs.json" '[.units[].id] | index("main/control:open-settings/region:settings/control:close") != null'
jqe "unrevealing control has empty reveals" "$TMP/tabs.json" '[.units[]|select(.id=="main/control:overview")][0].reveals == []'

# (3) re-pin: other numbers, an extra wrapper node: same ids, changed fingerprints
expect_rc "repin exits 0" 0 units "$FX/hand-repin.raw.json" --out "$TMP/repin.json"
check "repin keeps every id" test "$(jq -c '[.units[].id]' "$TMP/static.json")" = "$(jq -c '[.units[].id]' "$TMP/repin.json")"
fp() { jq -r --arg id "$2" '.units[]|select(.id==$id)|.fingerprint' "$1"; }
check "changed text changes its fingerprint" test "$(fp "$TMP/static.json" main/text:total-orders)" != "$(fp "$TMP/repin.json" main/text:total-orders)"
check "unchanged table keeps its fingerprint" test "$(fp "$TMP/static.json" main/region:orders/table:orders-table)" = "$(fp "$TMP/repin.json" main/region:orders/table:orders-table)"
check "repin shows up as a different file" bash -c '! cmp -s "$0" "$1"' "$TMP/static.json" "$TMP/repin.json"

# (4) digits stay in control slugs
mini "$TMP/q.raw" "[$(btn 1 Q1 10),$(btn 2 Q2 200)]"
expect_rc "Q1/Q2 exit 0" 0 units "$TMP/q.raw" --out "$TMP/q.json"
jqe "Q1 and Q2 stay distinct" "$TMP/q.json" '[.units[].id] == ["main","main/control:q1","main/control:q2"]'
jqe "no tie noted for Q1/Q2" "$TMP/q.json" '.coverage.renumbered_ties == []'

# (5) ties: numbered in document order (the node index), never by position
mini "$TMP/save.raw" "[$(btn 1 Save 10),$(btn 2 Save 200)]"
mini "$TMP/save-rev.raw" "[$(btn 2 Save 200),$(btn 1 Save 10)]"
expect_rc "ties exit 0" 0 units "$TMP/save.raw" --out "$TMP/save.json"
expect_rc "reversed ties exit 0" 0 units "$TMP/save-rev.raw" --out "$TMP/save-rev.json"
check "node order does not move ids" cmp "$TMP/save.json" "$TMP/save-rev.json"
jqe "left Save keeps the plain id" "$TMP/save.json" '[.units[]|select(.id=="main/control:save")][0].evidence.nodes == [1]'
jqe "right Save is ~2" "$TMP/save.json" '[.units[]|select(.id=="main/control:save~2")][0].evidence.nodes == [2]'
jqe "tie is listed, coverage complete" "$TMP/save.json" '.coverage.renumbered_ties == ["main/control:save~2"] and .coverage.complete'

# (6) incompleteness, and what must stay allowed
mini "$TMP/ghost.raw" "[$(btn 2 Go 10),$(txt 3 Ghost '[2]')]"
expect_rc "unassigned text exits 3" 3 units "$TMP/ghost.raw" --out "$TMP/ghost.json"
jqe "unassigned node is listed" "$TMP/ghost.json" '.coverage.unassigned == [{"node":3,"tag":"p","text":"Ghost"}] and (.coverage.complete|not)'
mini "$TMP/revealed.raw" "[$(btn 2 Go 10),$(txt 3 Ghost '[2]')]" '.reveals = [{"control":2,"path":[],"revealed":[3]}]'
expect_rc "the same text, revealed by a click, is complete" 0 units "$TMP/revealed.raw" --out "$TMP/revealed.json"
mini "$TMP/budget.raw" "[$(btn 1 More 10)]" '.unexplored = [{"control":1,"why":"budget"}]'
expect_rc "budget exits 3" 3 units "$TMP/budget.raw" --out "$TMP/budget.json"
jqe "budget control is listed" "$TMP/budget.json" '.coverage.unexplored_controls == [{"control":"main/control:more","why":"budget"}]'
mini "$TMP/depth.raw" "[$(btn 1 More 10)]" '.unexplored = [{"control":1,"why":"depth"}]'
expect_rc "depth exits 3" 3 units "$TMP/depth.raw" --out "$TMP/depth.json"
mini "$TMP/unreach.raw" "[]" '.data_unreachable = ["SECRET"]'
expect_rc "data_unreachable exits 3" 3 units "$TMP/unreach.raw" --out "$TMP/unreach.json"
jqe "unreachable passes through" "$TMP/unreach.json" '.data_unreachable == ["SECRET"] and (.coverage.complete|not)'
mini "$TMP/ext.raw" "[$(btn 1 Docs 10)]" '.unexplored = [{"control":1,"why":"external-link"}]'
expect_rc "external-link alone exits 0" 0 units "$TMP/ext.raw" --out "$TMP/ext.json"
jqe "external-link is still inventoried" "$TMP/ext.json" '.coverage.unexplored_controls == [{"control":"main/control:docs","why":"external-link"}] and .coverage.complete'

# (6b) round 2: ties in node-index order, wrappers roll up, more blocking reasons, extra render keys
tie_top_is_plain() { # two text units whose numbers change: the top one keeps the plain id
  local a=$1 b=$2
  mini "$TMP/tt.raw" "[$(txt 1 "Q1 $a" '[]' | jq -c '.bbox=[0,100,200,20]'),$(txt 2 "Q2 $b" '[]' | jq -c '.bbox=[0,300,200,20]')]"
  units "$TMP/tt.raw" --out "$TMP/tt.json" >/dev/null 2>&1
  jq -e '[.units[]|select(.id=="main/text:q")][0].evidence.nodes == [1] and ([.units[]|select(.id=="main/text:q~2")][0].evidence.nodes == [2])' "$TMP/tt.json"
}
for pair in "2025 2025" "2026 2031" "1999 2040" "7 8" "2030 2022" "2024 2020"; do
  # shellcheck disable=SC2086
  check "the first of two equal-slug text nodes keeps the plain id, whatever their text ($pair)" tie_top_is_plain $pair
done
# node 2 sits above node 1: a tie still follows the node index, never the position
mini "$TMP/tt-rev.raw" "[$(txt 1 "Q1 2025" '[]' | jq -c '.bbox=[0,300,200,20]'),$(txt 2 "Q2 2025" '[]' | jq -c '.bbox=[0,100,200,20]')]"
units "$TMP/tt-rev.raw" --out "$TMP/tt-rev.json" >/dev/null 2>&1
jqe "ties follow node index, never position (node 2 above node 1)" "$TMP/tt-rev.json" '([.units[]|select(.id=="main/text:q")][0].evidence.nodes == [1]) and ([.units[]|select(.id=="main/text:q~2")][0].evidence.nodes == [2])'
wrap='{"i":1,"parent":0,"tag":"p","role":"paragraph","name":"","own_text":"","visible":true,"interactive":false,"bbox":[0,0,10,10],"state_path":[]}'
inner='{"i":2,"parent":1,"tag":"a","role":"link","name":"Docs","own_text":"Docs","visible":true,"interactive":true,"bbox":[0,0,10,10],"state_path":[]}'
mini "$TMP/wrap.raw" "[$wrap,$inner]"
expect_rc "a textless wrapper holding a link rolls up" 0 units "$TMP/wrap.raw" --out "$TMP/wrap.json"
jqe "wrapper is counted as rolled up" "$TMP/wrap.json" '.coverage.rolled_up.main == 1 and (.coverage.unassigned|length) == 0 and .coverage.visible_nodes == (.coverage.assigned + 1)'
mini "$TMP/leaf.raw" "[$wrap]"
expect_rc "a textless leaf of unknown role stays unassigned" 3 units "$TMP/leaf.raw" --out "$TMP/leaf.json"
jqe "the leaf is listed" "$TMP/leaf.json" '.coverage.unassigned[0].node == 1'
mini "$TMP/hiddenkid.raw" "[$wrap,$(echo "$inner" | jq -c '.visible=false')]"
expect_rc "a wrapper whose only descendant is hidden is unassigned" 3 units "$TMP/hiddenkid.raw" --out "$TMP/hiddenkid.json"
mini "$TMP/unr.raw" "[$(btn 1 More 10)]" '.unexplored = [{"control":1,"why":"unreachable"}]'
expect_rc "unreachable exits 3" 3 units "$TMP/unr.raw" --out "$TMP/unr.json"
mini "$TMP/weird.raw" "[$(btn 1 More 10)]" '.unexplored = [{"control":1,"why":"something-new"}]'
expect_rc "an unknown reason exits 3" 3 units "$TMP/weird.raw" --out "$TMP/weird.json"
for why in submit input external-link; do
  mini "$TMP/why.raw" "[$(btn 1 More 10)]" ".unexplored = [{\"control\":1,\"why\":\"$why\"}]"
  expect_rc "$why alone exits 0" 0 units "$TMP/why.raw" --out "$TMP/why.json"
done
mini "$TMP/rk.raw" "[]" '.render.dialogs = [{"kind":"alert"}] | .render.clicks = 3 | .render.dom_unchanged = true'
expect_rc "extra render keys are accepted" 0 units "$TMP/rk.raw" --out "$TMP/rk.json"
jqe "render is copied whole" "$TMP/rk.json" '.render.dialogs == [{"kind":"alert"}] and .render.clicks == 3 and .render.dom_unchanged == true'

# (6c) Lot A's recorded real-Chromium goldens
expect_rc "recorded static exits 0" 0 units "$FX/static.raw.json" --out "$TMP/rs.json"
jqe "recorded static is complete" "$TMP/rs.json" '.coverage.complete and (.coverage.unassigned|length) == 0'
expect_rc "recorded static re-pin exits 0" 0 units "$FX/static.repin.raw.json" --out "$TMP/rr.json"
check "recorded re-pin keeps the id set" test "$(jq -c '[.units[].id]' "$TMP/rs.json")" = "$(jq -c '[.units[].id]' "$TMP/rr.json")"
expect_rc "recorded js-tabs exits 3 (MODULE_CONSTANT)" 3 units "$FX/js-tabs.raw.json" --out "$TMP/rj.json"
jqe "only the unreachable constant makes js-tabs incomplete" "$TMP/rj.json" '.data_unreachable == ["MODULE_CONSTANT","module:inline#1"] and (.coverage.unassigned|length) == 0 and ([.coverage.unexplored_controls[]|select(.why=="budget" or .why=="depth" or .why=="unreachable")]|length) == 0'
jqe "tab panels are children of their tab controls" "$TMP/rj.json" '[.units[]|select(.kind=="region" and (.parent|test("control:")))] | length >= 1 and all(.[]; (.parent|test("control:[a-z0-9-]+$")))'
jqe "dialog is revealed by Open details" "$TMP/rj.json" '[.units[]|select(.parent|test("control:open-details$"))] | length >= 1'

# (6d) round 3: booleans and nulls are data, typed
mini "$TMP/flags.raw" "[]" '.globals = {"FLAGS":{"enabled":true,"off":null,"n":3,"s":"x","empty":""}}'
expect_rc "flags exit 0" 0 units "$TMP/flags.raw" --out "$TMP/flags.json"
jqe "boolean is a data unit" "$TMP/flags.json" '[.units[]|select(.key=="FLAGS.enabled")][0] | .type == "boolean" and .sample == true and .source == "global:FLAGS"'
jqe "null is a data unit" "$TMP/flags.json" '[.units[]|select(.key=="FLAGS.off")][0] | .type == "null" and .sample == null'
jqe "number and string stay typed" "$TMP/flags.json" '([.units[]|select(.key=="FLAGS.n")][0].type == "number") and ([.units[]|select(.key=="FLAGS.s")][0].type == "string")'
jqe "every data unit has a type" "$TMP/flags.json" '[.units[]|select(.kind=="data")] | length >= 4 and all(.[]; .type|IN("string","number","boolean","null"))'
# unsupported reason and an unreadable shadow root
mini "$TMP/unsup.raw" "[$(btn 1 More 10)]" '.unexplored = [{"control":1,"why":"unsupported"}]'
expect_rc "unsupported exits 3" 3 units "$TMP/unsup.raw" --out "$TMP/unsup.json"
shadow='{"i":1,"parent":0,"tag":"div","role":"shadow-host-unreadable","name":"","own_text":"","visible":true,"interactive":false,"bbox":[0,0,10,10],"state_path":[]}'
mini "$TMP/shadow.raw" "[$shadow]"
expect_rc "an unreadable shadow root exits 3" 3 units "$TMP/shadow.raw" --out "$TMP/shadow.json"
jqe "the shadow host is listed, never rolled up" "$TMP/shadow.json" '.coverage.unassigned[0].node == 1 and (.coverage.rolled_up|length) == 0'
mini "$TMP/shadow2.raw" "[$shadow,$(echo "$inner" | jq -c '.parent=1')]"
expect_rc "a shadow host with readable content is still unassigned" 3 units "$TMP/shadow2.raw" --out "$TMP/shadow2.json"
mini "$TMP/shadowhid.raw" "[$(echo "$shadow" | jq -c '.visible=false')]"
expect_rc "a hidden shadow host is ignored" 0 units "$TMP/shadowhid.raw" --out "$TMP/shadowhid.json"

# (6e) work is counted, not timed: shown_in does not rescan every text for every value
big_probe() {
  python3 -I - "$DIR" <<'PY'
import sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import units, unitparts
if not hasattr(unitparts, "WORK"):
    sys.exit("no work counter")
rows, fields = 3000, ("id", "customer", "total", "status", "city")
nodes = [{"i": 0, "parent": None, "tag": "main", "role": "main", "name": "", "own_text": "", "visible": True,
          "interactive": False, "bbox": [0, 0, 1, 1], "state_path": []}]
def add(parent, tag, role, text, y):
    i = len(nodes)
    nodes.append({"i": i, "parent": parent, "tag": tag, "role": role, "name": "", "own_text": text,
                  "visible": True, "interactive": False, "bbox": [0, y, 1, 1], "state_path": []})
    return i
table = add(0, "table", "table", "", 1)
for r in range(rows):
    row = add(table, "tr", "row", "", 2 + r)
    for f in range(len(fields)):
        add(row, "td", "cell", f"v{f}-{r}", 2 + r)
for t in range(300):
    add(0, "p", "paragraph", f"note {t} other{t}", 10000 + t)
raw = {"schema": "artifact-raw/0", "source": {"sha256": "0"}, "render": {"status": "ok"}, "nodes": nodes,
       "scripts": [], "globals": {"ROWS": [{f: f"v{k}-{r}" for k, f in enumerate(fields)} for r in range(rows)]},
       "data_unreachable": [], "reveals": [], "unexplored": []}
units.check_body(raw)
doc, complete = units.convert(raw)
work = unitparts.WORK["regex"]
if not complete or work > 100000:
    sys.exit(f"complete={complete} regex work={work}")
shown = [u for u in doc["units"] if u["kind"] == "data"][0]["shown_in"]
if len(shown) != 1:
    sys.exit(f"shown_in={shown}")
PY
}
check "shown_in work stays linear on 3000 rows x 5 fields" big_probe

# (6f) deep globals and internal errors
deep_raw() { # depth
  python3 -I -c '
import json, sys
d = int(sys.argv[1])
g = {"v": 1}
for _ in range(d):
    g = {"k": g}
base = json.loads(sys.stdin.read())
base["globals"] = {"DEEP": g}
print(json.dumps(base))' "$1" <<<"$BASE"
}
deep_raw 900 >"$TMP/deep900.raw"
expect_rc "a 900-deep global does not crash: incomplete" 3 units "$TMP/deep900.raw" --out "$TMP/deep900.json"
jqe "too-deep global is listed as unreachable" "$TMP/deep900.json" '(.data_unreachable|length) == 1 and (.data_unreachable[0]|test("DEEP")) and (.coverage.complete|not)'
deep_raw 20 >"$TMP/deep20.raw"
expect_rc "a 20-deep global stays allowed" 0 units "$TMP/deep20.raw" --out "$TMP/deep20.json"
jqe "its leaf is a data unit" "$TMP/deep20.json" '[.units[]|select(.kind=="data")][0].sample == 1'
python3 -I -c 'import sys; sys.stdout.write("[" * 200000 + "]" * 200000)' >"$TMP/bomb.raw"
expect_rc "a JSON recursion bomb exits 2, not 1" 2 units "$TMP/bomb.raw" --out "$TMP/bomb.json"
check "internal error is one line" test "$(wc -l <"$TMP/stderr" | tr -d ' ')" = 1
check "no file on internal error" test ! -e "$TMP/bomb.json"

# (6g) round 4: bbox is optional; without it document order (`i`) places a tie
nobox() { jq -c 'del(.nodes[].bbox)' "$1" >"$2"; }
mini "$TMP/save-nb.raw" "[$(btn 1 Save 10),$(btn 2 Save 200)]" '.nodes |= map(del(.bbox))'
mini "$TMP/save-nb-rev.raw" "[$(btn 2 Save 200),$(btn 1 Save 10)]" '.nodes |= map(del(.bbox))'
expect_rc "bbox-less raw exits 0" 0 units "$TMP/save-nb.raw" --out "$TMP/save-nb.json"
units "$TMP/save-nb-rev.raw" --out "$TMP/save-nb-rev.json" >/dev/null 2>&1
check "bbox-less ties ignore node order" cmp "$TMP/save-nb.json" "$TMP/save-nb-rev.json"
jqe "lowest i keeps the plain id" "$TMP/save-nb.json" '[.units[]|select(.id=="main/control:save")][0].evidence.nodes == [1] and ([.units[]|select(.id=="main/control:save~2")][0].evidence.nodes == [2])'
mini "$TMP/badbox.raw" "[]" '.nodes[0].bbox = [1,2]'
expect_rc "a malformed bbox is still refused" 2 units "$TMP/badbox.raw" --out "$TMP/badbox.json"

# (6h) round 5: recorded probe pages, bbox stripped like the goldens
# child_of <units.json> <control node> <text>: the unit showing <text> is a child of that control's unit
child_of() {
  jq -e --argjson n "$2" --arg t "$3" '
    ([.units[]|select(.kind=="control" and .evidence.nodes==[$n])][0].id) as $c
    | $c != null and ([.units[]|select(.evidence.text==$t and .parent==$c)]|length) >= 1' "$1"
}
rec() { # rec <fixture> <want rc>
  expect_rc "recorded $1 exits $2" "$2" units "$FX/$1.raw.json" --out "$TMP/rec-$1.json"
}
rec custom-controls 0
check "interactive li is a control with its detail below" child_of "$TMP/rec-custom-controls.json" 6 "Row one detail"
check "custom switch reveals its text" child_of "$TMP/rec-custom-controls.json" 3 "Dark mode enabled"
check "plain button still reveals its text" child_of "$TMP/rec-custom-controls.json" 11 "Button pressed"
jqe "the li control lists what it reveals" "$TMP/rec-custom-controls.json" '[.units[]|select(.kind=="control" and .evidence.nodes==[6])][0] | .name == "Row one" and (.reveals|length) == 1'
rec delegation 0
check "the clicked card is a control with its details below" child_of "$TMP/rec-delegation.json" 5 "Apollo details"
jqe "the card is not a text unit" "$TMP/rec-delegation.json" '[.units[]|select(.evidence.nodes==[5])][0].kind == "control" and ([.units[]|select(.kind=="control")]|length) == 1'
jqe "the delegation root is no control" "$TMP/rec-delegation.json" '[.units[]|select(.kind=="control" and (.evidence.nodes==[1] or .evidence.nodes==[2]))]|length == 0'
rec shared-panel 0
for pair in "5:Beta text" "6:Gamma text"; do
  check "shared panel: ${pair#*:} under its tab" child_of "$TMP/rec-shared-panel.json" "${pair%%:*}" "${pair#*:}"
done
jqe "shared panel: text visible at load stays under its panel" "$TMP/rec-shared-panel.json" '[.units[]|select(.evidence.text=="Alpha text")][0].parent | test("control:") | not'
rec shift 0
jqe "shift: every unit is a distinct content item" "$TMP/rec-shift.json" '(.units|length) == .coverage.assigned and (.units|map(.evidence.nodes)|flatten|unique|length) == (.units|length)'
rec shadow 3
jqe "shadow: open-root content is units" "$TMP/rec-shadow.json" '([.units[]|select(.evidence.text=="Revenue 9999 EUR")]|length) == 1 and ([.units[]|select(.kind=="control" and .name=="Delete")]|length) == 1'
jqe "shadow: the closed host is unassigned" "$TMP/rec-shadow.json" '.coverage.unassigned|map(.tag) == ["x-sealed"]'
rec filter-apply 0
check "filter-apply: the result is under Apply" child_of "$TMP/rec-filter-apply.json" 4 "Results 42"
check "filter-apply: the filter flag is under Filter" child_of "$TMP/rec-filter-apply.json" 3 "Filter on"

# (6i) round 6: exactly one root; reveals never re-parent content visible at load
mini "$TMP/noroot.raw" "[]" '.nodes = []'
expect_rc "a successful raw with no node exits 2" 2 units "$TMP/noroot.raw" --out "$TMP/noroot.json"
mini "$TMP/forest.raw" '[{"i":1,"parent":null,"tag":"p","role":"","name":"","own_text":"x","visible":true,"interactive":false,"state_path":[]}]'
expect_rc "a forest (two roots) exits 2" 2 units "$TMP/forest.raw" --out "$TMP/forest.json"
expect_rc "--check refuses a forest too" 2 units --check "$TMP/forest.raw"
check "no file for a forest" test ! -e "$TMP/forest.json"
mini "$TMP/failed-empty.raw" "[]" '.render.status = "failed" | .nodes = []'
expect_rc "a failed render with no nodes still exits 1" 1 units "$TMP/failed-empty.raw" --out "$TMP/failed-empty.json"

mini "$TMP/counter.raw" "[$(btn 1 Inc 10),$(txt 2 'Count 0' '[]'),$(txt 3 'Count 1' '[1]')]" '.reveals = [{"control":1,"path":[],"revealed":[3]},{"control":1,"path":[3],"revealed":[2]}]'
expect_rc "counter exits 0" 0 units "$TMP/counter.raw" --out "$TMP/counter.json"
jqe "content visible at load is not re-parented" "$TMP/counter.json" '[.units[]|select(.evidence.text=="Count 0")][0].parent == "main"'
jqe "content that appeared after the click stays under it" "$TMP/counter.json" '[.units[]|select(.evidence.text=="Count 1")][0].parent == "main/control:inc"'
mini "$TMP/short.raw" "[$(btn 1 A 10),$(btn 2 B 200),$(txt 3 Later '[2]')]" '.reveals = [{"control":1,"path":[2],"revealed":[3]},{"control":2,"path":[],"revealed":[3]}]'
expect_rc "two revealers exit 0" 0 units "$TMP/short.raw" --out "$TMP/short.json"
jqe "the revealer with the shortest path wins" "$TMP/short.json" '[.units[]|select(.evidence.text=="Later")][0].parent == "main/control:b"'

# (6j) round 6: a control that was clicked and is an external link; a click listener the collector cannot activate
link='{"i":1,"parent":0,"tag":"a","role":"link","name":"Docs","own_text":"Docs","visible":true,"interactive":true,"state_path":[]}'
mini "$TMP/linkclick.raw" "[$link,$(txt 2 'Opened panel' '[1]')]" '.reveals = [{"control":1,"path":[],"revealed":[2]}] | .unexplored = [{"control":1,"why":"external-link"}]'
expect_rc "a clicked external link exits 0" 0 units "$TMP/linkclick.raw" --out "$TMP/linkclick.json"
jqe "its reveal attaches and navigates stays true" "$TMP/linkclick.json" '[.units[]|select(.kind=="control" and .name=="Docs")][0] | .navigates == true and (.reveals|length) == 1'
listener='{"i":1,"parent":0,"tag":"div","role":"","name":"","own_text":"Card","visible":true,"interactive":true,"state_path":[]}'
mini "$TMP/listener.raw" "[$listener]" '.unexplored = [{"control":1,"why":"unsupported"}]'
expect_rc "an unsupported click listener exits 3" 3 units "$TMP/listener.raw" --out "$TMP/listener.json"
jqe "it is still a control unit" "$TMP/listener.json" '[.units[]|select(.kind=="control")][0].name == "Card"'

# (6k) round 6: dates and ISO strings are ordinary string data
mini "$TMP/today.raw" "[]" '.globals = {"TODAY":"2024-01-01T00:00:00.000Z"}'
expect_rc "an ISO date global exits 0" 0 units "$TMP/today.raw" --out "$TMP/today.json"
jqe "it is a string data unit" "$TMP/today.json" '[.units[]|select(.key=="TODAY")][0] | .type == "string" and .sample == "2024-01-01T00:00:00.000Z"'

# (6l) round 7: a document- or root-level click listener is a named limit, not a failure
mini "$TMP/doclis.raw" "[]" '.render.document_click_listeners = true'
expect_rc "document listener flag keeps exit 0" 0 units "$TMP/doclis.raw" --out "$TMP/doclis.json"
jqe "the note is present and complete stays true" "$TMP/doclis.json" '.coverage.notes == ["document- or root-level click listener: its handlers cannot be enumerated, so content they reveal may be missing"] and .coverage.complete'
mini "$TMP/doclis-inc.raw" "[$(btn 1 More 10)]" '.render.document_click_listeners = true | .unexplored = [{"control":1,"why":"budget"}]'
expect_rc "the flag never rescues an incomplete run" 3 units "$TMP/doclis-inc.raw" --out "$TMP/doclis-inc.json"
mini "$TMP/doclis-off.raw" "[]" '.render.document_click_listeners = false'
expect_rc "flag false exits 0" 0 units "$TMP/doclis-off.raw" --out "$TMP/doclis-off.json"
jqe "flag false gives no note" "$TMP/doclis-off.json" '.coverage.notes == []'
jqe "flag absent gives no note" "$TMP/static.json" '.coverage.notes == []'
mini "$TMP/doclis-str.raw" "[]" '.render.document_click_listeners = "yes"'
expect_rc "a non-boolean flag exits 2" 2 units "$TMP/doclis-str.raw" --out "$TMP/doclis-str.json"

# (7) failed render writes nothing; malformed input is a usage error
mini "$TMP/failed.raw" "[]" '.render.status = "failed" | .render.reason = "empty root" | .nodes = []'
expect_rc "failed render exits 1" 1 units "$TMP/failed.raw" --out "$TMP/failed.json"
check "failed render writes no file" test ! -e "$TMP/failed.json"
mini "$TMP/badparent.raw" '[{"i":1,"parent":99,"tag":"p","role":"","name":"","own_text":"x","visible":true,"interactive":false,"bbox":[0,0,1,1],"state_path":[]}]'
expect_rc "missing parent exits 2" 2 units "$TMP/badparent.raw" --out "$TMP/badparent.json"
check "one line on stderr" test "$(wc -l <"$TMP/stderr" | tr -d ' ')" = 1
mini "$TMP/dup.raw" "[$(btn 1 A 10),$(btn 1 B 200)]"
expect_rc "duplicate i exits 2" 2 units "$TMP/dup.raw" --out "$TMP/dup.json"
mini "$TMP/schema.raw" "[]" '.schema = "artifact-raw/9"'
expect_rc "unknown schema exits 2" 2 units "$TMP/schema.raw" --out "$TMP/schema.json"
mini "$TMP/missing.raw" "[]" 'del(.reveals)'
expect_rc "missing field exits 2" 2 units "$TMP/missing.raw" --out "$TMP/missing.json"
mini "$TMP/type.raw" "[]" '.nodes[0].visible = "yes"'
expect_rc "wrong type exits 2" 2 units "$TMP/type.raw" --out "$TMP/type.json"
mini "$TMP/cycle.raw" '[{"i":1,"parent":2,"tag":"p","role":"","name":"","own_text":"x","visible":true,"interactive":false,"bbox":[0,0,1,1],"state_path":[]},{"i":2,"parent":1,"tag":"p","role":"","name":"","own_text":"y","visible":true,"interactive":false,"bbox":[0,0,1,1],"state_path":[]}]'
expect_rc "parent cycle exits 2" 2 units "$TMP/cycle.raw" --out "$TMP/cycle.json"
mini "$TMP/badref.raw" "[]" '.unexplored = [{"control":42,"why":"budget"}]'
expect_rc "unknown control reference exits 2" 2 units "$TMP/badref.raw" --out "$TMP/badref.json"
echo '{not json' >"$TMP/notjson.raw"
expect_rc "invalid JSON exits 2" 2 units "$TMP/notjson.raw" --out "$TMP/notjson.json"
expect_rc "no --out exits 2" 2 units "$FX/hand-static.raw.json"
for f in badparent dup schema missing type cycle badref notjson; do
  check "no file on exit 2 ($f)" test ! -e "$TMP/$f.json"
done

# (8) determinism
units "$FX/hand-tabs.raw.json" --out "$TMP/tabs2.json" >/dev/null 2>&1
check "two runs are byte-identical" cmp "$TMP/tabs.json" "$TMP/tabs2.json"
check "output ends with a newline" test "$(tail -c1 "$TMP/tabs.json" | od -An -tx1 | tr -d ' ')" = 0a

# (9) artifact-extract propagates every code, 4 never read as 0
mkdir -p "$TMP/bin4" "$TMP/binok" "$TMP/bin1" "$TMP/binfail" "$TMP/bininc" "$TMP/empty"
# artifact-extract first runs `node bundle.mjs check` (the intake and the outputs): every stub lets it pass,
# so each stub below tests the collector's exit code, not that check's.
printf '#!/bin/sh\ncase "$1" in *bundle.mjs) exit 0;; esac\nexit 4\n' >"$TMP/bin4/node"
printf '#!/bin/sh\ncase "$1" in *bundle.mjs) exit 0;; esac\nexit 1\n' >"$TMP/bin1/node"
mkstub() { # dir fixture: a node that copies <fixture> to the path after --out
  cat >"$1/node" <<STUB
#!/bin/sh
case "\$1" in *bundle.mjs) exit 0;; esac
while [ \$# -gt 0 ]; do [ "\$1" = --out ] && out=\$2; shift; done
cp "$2" "\$out"
STUB
}
mkstub "$TMP/binok" "$FX/hand-static.raw.json"
mkstub "$TMP/binfail" "$TMP/failed.raw"
mkstub "$TMP/bininc" "$TMP/budget.raw"
chmod +x "$TMP"/bin*/node
EXTRACT="$DIR/artifact-extract"
echo '<html></html>' >"$TMP/a.html"
run_ex() { local d=$1; shift; PATH="$d:$PATH" sh "$EXTRACT" "$TMP/a.html" "$@"; }
expect_rc "collect exit 4 stays 4" 4 run_ex "$TMP/bin4" --out "$TMP/ex4.json"
check "exit 4 writes nothing" test ! -e "$TMP/ex4.json"
expect_rc "collect exit 1 stays 1" 1 run_ex "$TMP/bin1" --out "$TMP/ex1.json"
expect_rc "collect ok, units complete: 0" 0 run_ex "$TMP/binok" --out "$TMP/ex0.json" --raw "$TMP/kept.raw"
check "extract output matches units.py" diff "$TMP/static.json" "$TMP/ex0.json"
check "--raw keeps the raw file" test -s "$TMP/kept.raw"
expect_rc "failed render raw: 1" 1 run_ex "$TMP/binfail" --out "$TMP/exf.json"
check "failed render writes nothing" test ! -e "$TMP/exf.json"
expect_rc "incomplete units: 3" 3 run_ex "$TMP/bininc" --out "$TMP/exi.json"
check "incomplete units are written" test -s "$TMP/exi.json"
expect_rc "no node on PATH: 4" 4 env PATH="$TMP/empty" /bin/sh "$EXTRACT" "$TMP/a.html" --out "$TMP/exn.json"
expect_rc "missing --out: 2" 2 run_ex "$TMP/binok"
expect_rc "unknown option: 2" 2 run_ex "$TMP/binok" --out "$TMP/x.json" --bogus
ln -s "$EXTRACT" "$TMP/linked-extract"
check "works through a symlink" bash -c 'PATH="$0:$PATH" sh "$1" "$2" --out "$3"' "$TMP/binok" "$TMP/linked-extract" "$TMP/a.html" "$TMP/exl.json"
check "symlinked run matches" cmp "$TMP/ex0.json" "$TMP/exl.json"


# (9b) round 6: the wrapper never lets its output overwrite its input
mkdir -p "$TMP/binmark"
printf '#!/bin/sh\ncase "$1" in *bundle.mjs) exit 0 ;; esac\ntouch "%s/node-ran"\nexit 4\n' "$TMP" >"$TMP/binmark/node"
chmod +x "$TMP/binmark/node"
echo '<html>original</html>' >"$TMP/in.html"
ln -s "$TMP/in.html" "$TMP/in-symlink.html"
ln "$TMP/in.html" "$TMP/in-hardlink.html"
run_in() { local d=$1; shift; PATH="$d:$PATH" sh "$EXTRACT" "$@"; }
expect_rc "--out equal to the artifact exits 2" 2 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/in.html"
expect_rc "--out a symlink to the artifact exits 2" 2 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/in-symlink.html"
expect_rc "--out a hard link of the artifact exits 2" 2 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/in-hardlink.html"
expect_rc "--raw equal to the artifact exits 2" 2 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/o.json" --raw "$TMP/in.html"
expect_rc "--raw a hard link of the artifact exits 2" 2 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/o.json" --raw "$TMP/in-hardlink.html"
expect_rc "--out equal to --raw exits 2" 2 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/same.json" --raw "$TMP/same.json"
expect_rc "a directory as artifact exits 2" 2 run_in "$TMP/binmark" "$TMP" --out "$TMP/o.json"
expect_rc "a missing artifact exits 2" 2 run_in "$TMP/binmark" "$TMP/missing.html" --out "$TMP/o.json"
check "one line for a missing artifact" test "$(wc -l <"$TMP/stderr" | tr -d ' ')" = 1
check "node never ran for any refusal" test ! -e "$TMP/node-ran"
check "the artifact is intact" grep -q original "$TMP/in.html"
expect_rc "distinct --out and --raw stay allowed" 4 run_in "$TMP/binmark" "$TMP/in.html" --out "$TMP/o.json" --raw "$TMP/r.json"
check "that run reached node" test -e "$TMP/node-ran"

# (10) lot L2: the bundle seam, fail closed (SCHEMA.md § The bundle seam)
# refuses <name> <jq edit> <field the message must name>: exit 2 from units and --check, a message naming the field
refuses() {
  mini "$TMP/r-$1.raw" "[]" "$2"; [ -n "${NODIGEST:-}" ] || fixdigest "$TMP/r-$1.raw"
  expect_rc "$1: exits 2" 2 units "$TMP/r-$1.raw" --out "$TMP/r-$1.json"
  check "$1: the message names $3" grep -q -- "$3" "$TMP/stderr"
  check "$1: one line" test "$(wc -l <"$TMP/stderr" | tr -d ' ')" = 1
  check "$1: no file written" test ! -e "$TMP/r-$1.json"
  expect_rc "$1: --check exits 2" 2 units --check "$TMP/r-$1.raw"
}
accepts() { # accepts <name> <jq edit>
  mini "$TMP/a-$1.raw" "[]" "$2"; fixdigest "$TMP/a-$1.raw"
  expect_rc "$1: --check accepts" 0 units --check "$TMP/a-$1.raw"
}
refuses no-bundle 'del(.source.bundle)' bundle
refuses bundle-not-object '.source.bundle = "x"' bundle
NODIGEST=1 refuses bundle-sha-missing 'del(.source.bundle.sha256)' bundle.sha256
NODIGEST=1 refuses bundle-sha-short '.source.bundle.sha256 = "abcd"' bundle.sha256
NODIGEST=1 refuses bundle-sha-nonhex '.source.bundle.sha256 = ("zz" * 32)' bundle.sha256
refuses entry-missing 'del(.source.bundle.entry)' entry
refuses entry-no-slash '.source.bundle.entry = "artifact.html"' entry
refuses entry-not-in-files '.source.bundle.entry = "/other.html"' entry
refuses files-empty '.source.bundle.files = []' files
refuses files-not-list '.source.bundle.files = {}' files
refuses file-dup-key '.source.bundle.files += [.source.bundle.files[0]]' duplicate
refuses file-dot-segment '.source.bundle.files += [{"path":"/a/../b.js","sha256":("ab" * 32),"bytes":1}]' path
refuses file-no-slash '.source.bundle.files += [{"path":"b.js","sha256":("ab" * 32),"bytes":1}]' path
refuses file-raw-space '.source.bundle.files += [{"path":"/a b.html","sha256":("ab" * 32),"bytes":1}]' path
refuses file-encoded-dotdot '.source.bundle.files += [{"path":"/a/%2e%2e/secret","sha256":("ab" * 32),"bytes":1}]' path
refuses file-upper-dotdot '.source.bundle.files += [{"path":"/%2E%2E","sha256":("ab" * 32),"bytes":1}]' path
refuses file-mixed-dot '.source.bundle.files += [{"path":"/.%2e","sha256":("ab" * 32),"bytes":1}]' path
refuses file-single-encoded-dot '.source.bundle.files += [{"path":"/%2e","sha256":("ab" * 32),"bytes":1}]' path
refuses file-raw-nonascii '.source.bundle.files += [{"path":"/é.js","sha256":("ab" * 32),"bytes":1}]' path
refuses file-lower-hex '.source.bundle.files += [{"path":"/%c3%a9.js","sha256":("ab" * 32),"bytes":1}]' path
refuses file-bare-percent '.source.bundle.files += [{"path":"/50%.js","sha256":("ab" * 32),"bytes":1}]' path
refuses file-bad-escape '.source.bundle.files += [{"path":"/a%zz.js","sha256":("ab" * 32),"bytes":1}]' path
refuses file-raw-pipe '.source.bundle.files += [{"path":"/k|x.js","sha256":("ab" * 32),"bytes":1}]' path
accepts file-encoded-pipe '.source.bundle.files += [{"path":"/k%7Cx.js","sha256":("ab" * 32),"bytes":1}]'
accepts file-canonical-escapes '.source.bundle.files += [{"path":"/%C3%A9.js","sha256":("ab" * 32),"bytes":1}]'
accepts file-canonical-space '.source.bundle.files += [{"path":"/a%20b.html","sha256":("ab" * 32),"bytes":1}]'
accepts file-at-and-plus '.source.bundle.files += [{"path":"/icon@2x.png","sha256":("ab" * 32),"bytes":1}]'
accepts file-plus '.source.bundle.files += [{"path":"/a+b.js","sha256":("ab" * 32),"bytes":1}]'
accepts file-percent-name '.source.bundle.files += [{"path":"/p%25q.css","sha256":("ab" * 32),"bytes":1}]'
accepts file-encoded-dot-name '.source.bundle.files += [{"path":"/%252e%252e","sha256":("ab" * 32),"bytes":1}]'
accepts file-dots-in-name '.source.bundle.files += [{"path":"/a..b.js","sha256":("ab" * 32),"bytes":1}]'
refuses file-bad-sha '.source.bundle.files[0].sha256 = "xyz"' sha256
refuses file-neg-bytes '.source.bundle.files[0].bytes = -1' bytes
refuses file-float-bytes '.source.bundle.files[0].bytes = 1.5' bytes
refuses file-bool-bytes '.source.bundle.files[0].bytes = true' bytes
refuses file-missing-bytes 'del(.source.bundle.files[0].bytes)' bytes
refuses source-sha-differs '.source.sha256 = ("cd" * 32)' source.sha256
refuses origin-wrong '.render.origin = "https://example.com"' origin
refuses origin-missing 'del(.render.origin)' origin
refuses origin-suffix '.render.origin = "https://artifact.invalid/"' origin
refuses mode-bogus '.render.mode = "static"' mode
refuses mode-number '.render.mode = 1' mode
refuses mode-missing 'del(.render.mode)' mode
refuses ready-yes '.render.ready = "yes"' ready
refuses ready-false '.render.ready = false' ready
refuses ready-string-true '.render.ready = "true"' ready
refuses ready-missing 'del(.render.ready)' ready
refuses served-unsorted '.source.bundle.files += [{"path":"/b.js","sha256":("ab" * 32),"bytes":1}] | .render.served = ["/b.js","/artifact.html"]' served
refuses served-not-in-bundle '.render.served = ["/artifact.html","/nope.js"]' served
refuses served-not-strings '.render.served = [1]' served
refuses served-missing 'del(.render.served)' served
refuses unserved-unsorted '.render.unserved = ["/b","/a"]' unserved
refuses unserved-not-strings '.render.unserved = [3]' unserved
refuses unserved-missing 'del(.render.unserved)' unserved
refuses settle-missing 'del(.render.settle)' settle
refuses settle-rounds-neg '.render.settle.rounds = -1' rounds
refuses settle-rounds-float '.render.settle.rounds = 1.5' rounds
refuses settle-deadline-zero '.render.settle.deadline_ms = 0' deadline_ms
refuses settle-deadline-string '.render.settle.deadline_ms = "9"' deadline_ms
refuses settle-capped-string '.render.settle.capped = "no"' capped
refuses settle-capped-with-ready-true '.render.settle.capped = true' render.settle.capped
refuses failed-without-bundle '.render.status = "failed" | del(.source.bundle)' bundle
refuses failed-capped-bad-settle '.render.status = "failed" | .render.settle.rounds = -1' rounds
# the bundle digest is recomputed, never trusted (refuses/accepts re-digest after their edit; these do not)
mini "$TMP/dg-wrong.raw" "[]" '.source.bundle.sha256 = ("ee" * 32)'
expect_rc "a wrong bundle digest exits 2" 2 units "$TMP/dg-wrong.raw" --out "$TMP/dg-wrong.json"
check "the wrong digest message names source.bundle.sha256" grep -q "source.bundle.sha256" "$TMP/stderr"
expect_rc "a wrong bundle digest exits 2 under --check" 2 units --check "$TMP/dg-wrong.raw"
mini "$TMP/dg-extra.raw" "[]" '.source.bundle.files += [{"path":"/b.js","sha256":("cd" * 32),"bytes":1}]'
expect_rc "a file added without re-digesting exits 2" 2 units --check "$TMP/dg-extra.raw"
mini "$TMP/dg-case.raw" "[]" '.source.bundle.sha256 |= ascii_upcase'
expect_rc "an upper-case digest exits 2" 2 units --check "$TMP/dg-case.raw"
mini "$TMP/dg-order.raw" "[]" '.source.bundle.files += [{"path":"/b%C3%A9.js","sha256":("cd" * 32),"bytes":1},{"path":"/a.js","sha256":("ef" * 32),"bytes":2}]'
fixdigest "$TMP/dg-order.raw"
expect_rc "a correct digest over several files, one percent-encoded, is accepted" 0 units --check "$TMP/dg-order.raw"
jq -c '.source.bundle.files |= reverse' "$TMP/dg-order.raw" >"$TMP/dg-rev.raw"
expect_rc "the same files listed in another order keep the digest" 0 units --check "$TMP/dg-rev.raw"
jq -c '.source.bundle.files |= (.[1:] + .[:1])' "$TMP/dg-order.raw" >"$TMP/dg-rot.raw"
expect_rc "a rotated file list keeps the digest" 0 units --check "$TMP/dg-rot.raw"
check "the digest is the sha256 of key NUL filesha LF lines" test "$(jq -r .source.bundle.sha256 "$TMP/dg-order.raw")" = "$(printf '/a.js\0%s\n/artifact.html\0%s\n/b%%C3%%A9.js\0%s\n' "$(printf 'ef%.0s' $(seq 32))" "$H64" "$(printf 'cd%.0s' $(seq 32))" | shasum -a 256 | cut -d' ' -f1)"

# what must stay allowed
accepts template-unknown '.render.mode = "template" | .render.ready = "unknown"'
accepts several-files-subset '.source.bundle.files += [{"path":"/support.js","sha256":("cd" * 32),"bytes":9},{"path":"/Part.dc.html","sha256":("ef" * 32),"bytes":0}] | .render.served = ["/artifact.html","/support.js"]'
accepts nothing-served '.render.served = []'
accepts unserved-listed '.render.unserved = ["/a.json","/b.json"]'
accepts encoded-key '.source.bundle.files += [{"path":"/a%20b.js","sha256":("ab" * 32),"bytes":1}]'
accepts unknown-render-key '.render.something_new = {"x":1}'
mini "$TMP/a-failed-capped.raw" "[]" '.render.status = "failed" | .render.settle.capped = true | .render.ready = "unknown" | .render.reason = "settle capped"'
expect_rc "failed-capped: a failed render with capped settle is valid, exit 1" 1 units --check "$TMP/a-failed-capped.raw"
accepts zero-rounds '.render.settle.rounds = 0'
accepts empty-file '.source.bundle.files[0].bytes = 0'

# (10b) units from the bundle seam: readiness, unserved paths, a capped settle
expect_rc "ready unknown exits 3" 3 units "$FX/hand-unknown-ready.raw.json" --out "$TMP/unk.json"
jqe "ready unknown: incomplete with a note" "$TMP/unk.json" '(.coverage.complete|not) and (.coverage.notes|length) == 1 and (.coverage.notes[0]|test("ready")) and (.coverage.notes[0]|test("unknown"))'
check "ready unknown matches expected" diff "$FX/hand-unknown-ready.units.json" "$TMP/unk.json"
jqe "ready unknown: render copied whole" "$TMP/unk.json" '.render.ready == "unknown" and .render.served == ["/artifact.html","/support.js"] and .source.bundle.entry == "/artifact.html"'
expect_rc "template + unknown exits 3 too" 3 units "$FX/hand-template.raw.json" --out "$TMP/tpl.json"
jqe "template mode is copied" "$TMP/tpl.json" '.render.mode == "template" and (.coverage.complete|not)'
# (10c) template mode: holes are data, sc-if branches are units, nothing is ever complete
# tnode <i> <parent> <tag> <own_text> <attrs json|null> <holes json> <visible> [accessible name]
tnode() {
  jq -nc --argjson i "$1" --argjson p "$2" --arg t "$3" --arg x "$4" --argjson a "$5" --argjson h "$6" --argjson v "$7" --arg n "${8:-}" \
    '{i:$i,parent:$p,tag:$t,role:(if $t=="p" then "paragraph" else "" end),name:$n,own_text:$x,visible:$v,interactive:false,bbox:[0,($i*20),100,10],state_path:[]}
     + (if $a != null then {attrs:$a} else {} end) + (if ($h|length) > 0 then {holes:$h} else {} end)'
}
TPL_NODES="[$(tnode 1 0 sc-if '' '{"test":"a=={{flag}}","init-board":"x"}' '["flag"]' true),$(tnode 2 1 p 'Hello {{who}}' null '["who"]' true),$(tnode 3 1 sc-if '' '{"test":"b"}' '[]' true),$(tnode 4 3 p Inner null '[]' true),$(tnode 5 0 dc-import '' '{"name":"Main","init-salle":"S","other":"x"}' '[]' false),$(tnode 6 0 sc-if '' '{"test":"a=={{flag}}","init-board":"y"}' '["flag"]' true),$(tnode 7 6 p 'Hello {{who}}' null '["who"]' true),$(tnode 8 0 p '{{only}}' null '["only"]' true),$(tnode 9 0 p Total null '[]' true),$(tnode 10 0 p Greeting null '["zzz"]' true 'Greeting {{zzz}}')]"
TPL_EDIT='.render.mode = "template" | .render.ready = "unknown"'
mini "$TMP/tpl-raw.json" "$TPL_NODES" "$TPL_EDIT"
expect_rc "a template raw exits 3, never complete" 3 units "$TMP/tpl-raw.json" --out "$TMP/tpl2.json"
tplj() { jq "$1" "$TMP/tpl2.json"; }
E_BRANCH='[.units[]|select(.kind=="branch")|.id] == ["main/branch:a-x","main/branch:a-x/branch:b","main/branch:a-y"] and ([.units[]|select(.id=="main/branch:a-x/branch:b")][0].parent == "main/branch:a-x") and ([.units[]|select(.id=="main/branch:a-x/text:hello")][0].parent == "main/branch:a-x")'
jqe "each sc-if is a branch unit, a nested one is a child, a branch holds its units" "$TMP/tpl2.json" "$E_BRANCH"
E_COND='[.units[]|select(.id=="main/branch:a-x")][0].condition == {"tag":"sc-if","attrs":{"test":"a=={{flag}}","init-board":"x"}}'
jqe "a branch carries its condition as tag and attributes, data as it was read" "$TMP/tpl2.json" "$E_COND"
E_HOLES='([.units[]|select(.id=="main/branch:a-x/text:hello")][0].holes) == ["who"] and ([.units[]|select(.id=="main/branch:a-x")][0].holes) == ["flag"] and ([.units[]|select(.id=="main/text:paragraph")][0].holes) == ["only"]'
jqe "holes are copied onto the unit that shows them" "$TMP/tpl2.json" "$E_HOLES"
E_LABEL='([.units[]|(.id, .name)|select(contains("{{") or contains("only") or contains("zzz"))]|length) == 0 and ([.units[]|select(.id=="main/text:total")][0].name == "Total")'
jqe "a hole is never a label or a slug, and a plain text still is" "$TMP/tpl2.json" "$E_LABEL"
E_IDENT='([.units[]|select(.kind=="branch")|.fingerprint]|unique|length) == 3 and ([.units[]|select(.id=="main/branch:a-x" or .id=="main/branch:a-y")|.id]|length) == 2'
jqe "boards sharing a condition and labels but not init-* are distinct units (fingerprint and id)" "$TMP/tpl2.json" "$E_IDENT"
E_NEVER='(.coverage.complete|not) and ([.coverage.notes[]|select(test("not rendered by its runtime"))]|length) == 1'
jqe "template coverage is never complete and the note says the runtime did not render the page" "$TMP/tpl2.json" "$E_NEVER"
E_COUNT='.coverage.holes == 6'
jqe "coverage.holes counts the holes of every node" "$TMP/tpl2.json" "$E_COUNT"
E_IMPORT='([.coverage.notes[]|select(test("dc-import") and test("init-salle=\"S\"") and test("name=\"Main\"") and (test("other")|not))]|length) == 1'
jqe "an unresolved dc-import is listed in the notes with its name and init-* only" "$TMP/tpl2.json" "$E_IMPORT"
# must remain allowed: the same markup under a runtime render is not template (no branch, no import note, no holes count)
mini "$TMP/tpl-render.raw" "$TPL_NODES" '.render.ready = "unknown"'
expect_rc "the same nodes in render mode: units are written" 3 units "$TMP/tpl-render.raw" --out "$TMP/tpl-render.json"
jqe "render mode has no branch unit, no coverage.holes and no import note" "$TMP/tpl-render.json" '([.units[].kind]|index("branch")|not) and (.coverage|has("holes")|not) and ([.coverage.notes[]|select(test("dc-import"))]|length) == 0'
mini "$TMP/tpl-clean.raw" "[$(tnode 1 0 p Total null '[]' true)]" "$TPL_EDIT"
expect_rc "a template with no hole and no import is still exit 3" 3 units "$TMP/tpl-clean.raw" --out "$TMP/tpl-clean.json"
jqe "no hole, no import: coverage.holes is 0 and only the template note stands" "$TMP/tpl-clean.json" '.coverage.holes == 0 and (.coverage.notes|length) == 1'
mini "$TMP/tpl-ids.raw" "$TPL_NODES" "$TPL_EDIT"
units "$TMP/tpl-ids.raw" --out "$TMP/tpl-ids.json" 2>/dev/null
check "a re-run is byte-identical" cmp -s "$TMP/tpl2.json" "$TMP/tpl-ids.json"
# rawcheck: what a template raw file may claim, and the shape of holes and attrs
refuses template-ready-true '.render.mode = "template" | .render.ready = true' template
accepts template-ready-unknown-with-holes '.render.mode = "template" | .render.ready = "unknown" | .render.readiness = {"pages":1,"holes":3,"unresolved":2}'
accepts render-ready-true '.render.mode = "render" | .render.ready = true'
refuses holes-string '.nodes[0].holes = "x"' holes
refuses holes-number-item '.nodes[0].holes = ["a", 1]' holes
refuses holes-object '.nodes[0].holes = {"a":"b"}' holes
accepts holes-strings '.render.ready = "unknown" | .nodes[0].holes = ["a", "b c"]'
accepts holes-empty '.nodes[0].holes = []'
refuses attrs-list '.nodes[0].attrs = ["a"]' attrs
refuses attrs-number-value '.nodes[0].attrs = {"a": 1}' attrs
accepts attrs-strings '.nodes[0].attrs = {"test": "x", "init-a": ""}'
# (10d) review of the template lot: boxless branches, one grammar for a hole, labels, owners, ancestors' init-*
# xnode <i> <parent> <tag> <role> <name> <own_text> <visible> <interactive> <attrs json|null> <holes json>
xnode() {
  jq -nc --argjson i "$1" --argjson p "$2" --arg t "$3" --arg r "$4" --arg n "$5" --arg x "$6" --argjson v "$7" --argjson ia "$8" --argjson a "$9" --argjson h "${10}" \
    '{i:$i,parent:$p,tag:$t,role:$r,name:$n,own_text:$x,visible:$v,interactive:$ia,bbox:[0,($i*20),100,10],state_path:[]}
     + (if $a != null then {attrs:$a} else {} end) + (if ($h|length) > 0 then {holes:$h} else {} end)'
}
# a branch with no box of its own (display: contents, only out-of-flow children, an empty inline) is still a branch
BOX_NODES="[$(tnode 1 0 sc-if '' '{"test":"a"}' '[]' false),$(tnode 2 1 p 'Abs branch' null '[]' true),$(tnode 3 0 sc-if '' '{"class":"c","test":"b"}' '[]' false),$(tnode 4 3 p 'Contents branch' null '[]' true),$(tnode 5 0 sc-if '' '{"test":"d"}' '[]' true),$(tnode 6 5 p 'Normal branch' null '[]' true),$(tnode 7 0 p 'Static text' null '[]' true),$(tnode 8 0 dc-import '' '{"name":"M","init-a":"S\" init-b=\"forged"}' '[]' false)]"
mini "$TMP/tpl-box.raw" "$BOX_NODES" "$TPL_EDIT"
expect_rc "boxless branches: exit 3" 3 units "$TMP/tpl-box.raw" --out "$TMP/tpl-box.json"
E_BOX='([.units[]|select(.kind=="branch")|.id]|sort) == ["main/branch:a","main/branch:b","main/branch:d"] and ([.units[]|select(.kind=="text")|{(.name):.parent}]|add) == {"Abs branch":"main/branch:a","Contents branch":"main/branch:b","Normal branch":"main/branch:d","Static text":"main"} and (.coverage.visible_nodes == (.coverage.assigned + ([.coverage.rolled_up[]]|add // 0) + (.coverage.unassigned|length)))'
jqe "an sc-if with no box of its own is a branch like a visible one, and its content sits under it" "$TMP/tpl-box.json" "$E_BOX"
E_FORGE='([.coverage.notes[]|select(contains("init-a=\"S\\\" init-b=\\\"forged\""))]|length) == 1 and ([.coverage.notes[]|select(contains(" init-b=\"forged\""))]|length) == 0'
jqe "a dc-import value holding a quote cannot forge an attribute in its note" "$TMP/tpl-box.json" "$E_FORGE"
# labels: the first source that is not only a hole, a hole ends at the first }}, no tail of a hole is a label
LAB_NODES="[$(xnode 1 0 button button '{{t.close}}' Close true true null '["t.close"]'),$(tnode 2 0 p 'Cut {{unfinished' null '["unfinished"]' true),$(tnode 3 0 p 'Mixed {{a {{b}} c}} end {{{html}}}' null '["a {{b","{html"]' true),$(tnode 4 0 p '{{a {{b}} c}}' null '["a {{b"]' true),$(tnode 5 0 p 'Plain } brace' null '[]' true),$(tnode 6 0 sc-if '' '{"test":"t"}' '[]' true),$(xnode 7 6 div '' '' '' true false null '["tip"]'),$(xnode 8 6 input '' '' '' false false null '["id"]'),$(xnode 9 6 img img '' '' true false null '["x"]')]"
mini "$TMP/tpl-lab.raw" "$LAB_NODES" "$TPL_EDIT"
expect_rc "labels and owners: exit 3" 3 units "$TMP/tpl-lab.raw" --out "$TMP/tpl-lab.json"
E_LAB='([.units[]|select(.id=="main/control:close")][0].name == "Close") and ([.units[]|select(.id=="main/text:cut")][0].name == "Cut") and ([.units[]|select(.id=="main/text:mixed-end")][0].name == "Mixed end") and ([.units[]|select(.id=="main/text:paragraph")][0].name == "") and ([.units[]|select(.id=="main/text:plain-brace")][0].name == "Plain } brace") and ([.units[]|(.id, .name)|select(contains("{{") or contains("c}}") or . == "}")]|length) == 0'
jqe "a name takes the first source that is not only a hole, the slug agrees, a hole ends at its first }} and leaves no tail, a plain brace stays" "$TMP/tpl-lab.json" "$E_LAB"
E_OWN='([.units[]|select(.id=="main/branch:t")][0].holes) == ["tip","id","x"] and ([.units[]|select(.id=="main/control:close")][0].holes) == ["t.close"] and ([.units[].holes // []|length]|add) == .coverage.holes and ([.coverage.notes[]|select(test("no unit owns"))]|length) == 0'
jqe "the holes of a rolled-up, hidden or unassigned node go to the unit above it and the units add up to coverage.holes" "$TMP/tpl-lab.json" "$E_OWN"
# a hole under no unit at all (the root is no unit) is named in a note
mini "$TMP/tpl-unowned.raw" "[$(xnode 1 0 div '' '' '' true false null '["tip"]'),$(tnode 2 0 p Hi null '[]' true)]" "$TPL_EDIT | .nodes[0].tag = \"body\" | .nodes[0].role = \"\""
expect_rc "a hole under no unit: exit 3" 3 units "$TMP/tpl-unowned.raw" --out "$TMP/tpl-unowned.json"
E_UNOWNED='.coverage.holes == 1 and ([.units[].holes // []|length]|add // 0) == 0 and ([.coverage.notes[]|select(test("1 of the 1 holes are on nodes that no unit owns"))]|length) == 1'
jqe "holes that no unit can carry are named in a note" "$TMP/tpl-unowned.json" "$E_UNOWNED"
# two boards that differ only in an init-* of a wrapper that is no branch get two ids, never a ~2; own init-* wins; a branch under a branch stays plain
ANC_NODES="[$(tnode 1 0 x-board '' '{"init-board":"a"}' '[]' true),$(tnode 2 1 sc-if '' '{"test":"t"}' '[]' true),$(tnode 3 2 p Same null '[]' true),$(tnode 4 0 x-board '' '{"init-board":"b"}' '[]' true),$(tnode 5 4 sc-if '' '{"test":"t"}' '[]' true),$(tnode 6 5 p Same null '[]' true),$(tnode 7 1 sc-if '' '{"test":"u","init-board":"c"}' '[]' true),$(tnode 8 7 p Other null '[]' true)]"
mini "$TMP/tpl-anc.raw" "$ANC_NODES" "$TPL_EDIT"
expect_rc "ancestor init-*: exit 3" 3 units "$TMP/tpl-anc.raw" --out "$TMP/tpl-anc.json"
E_ANC_ID='([.units[]|select(.kind=="branch")|.id]|sort) == ["main/branch:t-a","main/branch:t-b","main/branch:u-c"] and .coverage.renumbered_ties == []'
jqe "an init-* read from a wrapper is in the branch id, the branch's own init-* wins" "$TMP/tpl-anc.json" "$E_ANC_ID"
E_ANC_FP='([.units[]|select(.id=="main/branch:t-a" or .id=="main/branch:t-b")|.fingerprint]|unique|length) == 2'
jqe "the same two branches differ in fingerprint by their ancestor's init-*" "$TMP/tpl-anc.json" "$E_ANC_FP"
# one grammar for a hole in a rendered page: it is not rendered, whatever render.ready says
RH_NODES="[$(tnode 1 0 p 'Hello {{who}}' null '["who"]' true)]"
mini "$TMP/rh-hole.raw" "$RH_NODES" '.render.ready = true'
mini "$TMP/rh-clean.raw" "[$(tnode 1 0 p 'Hello world' null '[]' true)]" '.render.ready = true'
render_complete() { # render_complete <dir of the Python> <raw>: what units.py decides when rawcheck is out of the way
  python3 -I - "$1" "$2" <<'PY'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import units
print(units.convert(json.load(open(sys.argv[2])))[1])
PY
}
check "a rendered page with a node hole is not complete in units.py, whatever render.ready says" test "$(render_complete "$DIR" "$TMP/rh-hole.raw")" = False
check "a rendered page with no hole stays complete (must remain allowed)" test "$(render_complete "$DIR" "$TMP/rh-clean.raw")" = True
mini "$TMP/rh-unknown.raw" "$RH_NODES" '.render.ready = "unknown"'
expect_rc "a rendered page with a hole and ready unknown: exit 3" 3 units "$TMP/rh-unknown.raw" --out "$TMP/rh-unknown.json"
E_RH='([.coverage.notes[]|select(test("1 template hole.* stand in the rendered page"))]|length) == 1 and ([.units[]|select(.name=="Hello")][0].holes == ["who"]) and (.coverage|has("holes")|not)'
jqe "a render-mode hole is noted and keeps coverage.holes a template-only field" "$TMP/rh-unknown.json" "$E_RH"
refuses render-ready-hole '.render.ready = true | .nodes[0].holes = ["x"]' hole
accepts render-unknown-hole '.render.ready = "unknown" | .nodes[0].holes = ["x"]'

# (10e) second review of the template lot
# an sc-if the HTML parser emptied (a table context): one note per branch with no child and no text, naming its condition
EMPTY_NODES="[$(tnode 1 0 sc-if '' '{"test":"a"}' '[]' true),$(tnode 2 0 sc-if '' '{"test":"b"}' '[]' true),$(tnode 3 0 sc-if '' '{"test":"c"}' '[]' true),$(tnode 4 3 p Kept null '[]' true),$(tnode 5 0 sc-if 'Own text' '{"test":"d"}' '[]' true)]"
mini "$TMP/tpl-empty.raw" "$EMPTY_NODES" "$TPL_EDIT"
expect_rc "childless branches: exit 3" 3 units "$TMP/tpl-empty.raw" --out "$TMP/tpl-empty.json"
E_EMPTY='([.coverage.notes[]|select(test("no content in the page the browser parsed"))]) as $n | ($n|length) == 2 and ($n|map(select(test("\"test\": \"a\"")))|length) == 1 and ($n|map(select(test("\"test\": \"b\"")))|length) == 1'
jqe "a branch with no child node and no text gets a note naming its condition, one with a child or its own text none" "$TMP/tpl-empty.json" "$E_EMPTY"
jqe "no childless branch in the boxless fixture: no such note (must remain allowed)" "$TMP/tpl-box.json" '([.coverage.notes[]|select(test("no content in the page"))]|length) == 0'
mini "$TMP/tpl-empty-render.raw" "$EMPTY_NODES" '.render.ready = "unknown"'
units "$TMP/tpl-empty-render.raw" --out "$TMP/tpl-empty-render.json" 2>/dev/null
jqe "the same nodes in render mode: no branch note (must remain allowed)" "$TMP/tpl-empty-render.json" '([.coverage.notes[]|select(test("no content in the page"))]|length) == 0'
# content hidden by CSS (sc-if:not(:defined){display:none}, hidden, aria-hidden) is still the branch's: a box says nothing in a template
HIDE_NODES="[$(tnode 1 0 sc-if '' '{"class":"h","test":"a"}' '[]' false),$(tnode 2 1 p 'Branch A content' null '[]' false),$(tnode 3 1 sc-if '' '{"test":"b"}' '[]' false),$(xnode 4 3 button button Act Act false true null '[]'),$(tnode 5 0 sc-if '' '{"test":"c","aria-hidden":"true"}' '[]' false),$(tnode 6 5 p 'Branch C content' null '[]' false),$(tnode 7 0 p 'Hidden outside' null '[]' false),$(tnode 8 0 p Shown null '[]' true)]"
mini "$TMP/tpl-hide.raw" "$HIDE_NODES" "$TPL_EDIT"
expect_rc "branches hiding their content: exit 3" 3 units "$TMP/tpl-hide.raw" --out "$TMP/tpl-hide.json"
E_HIDE='([.units[]|select(.kind=="branch")|.id]|sort) == ["main/branch:a","main/branch:a/branch:b","main/branch:c"] and ([.units[]|select(.name=="Branch A content")][0].parent == "main/branch:a") and ([.units[]|select(.name=="Act")][0] | .kind == "control" and .parent == "main/branch:a/branch:b") and ([.units[]|select(.name=="Branch C content")][0].parent == "main/branch:c") and (([.units[].name]|index("Hidden outside"))|not) and ([.units[].name]|index("Shown") != null) and ([.coverage.notes[]|select(test("no content in the page"))]|length) == 0 and (.coverage.visible_nodes == (.coverage.assigned + ([.coverage.rolled_up[]]|add // 0) + (.coverage.unassigned|length)))'
jqe "a branch counts its descendants whatever their visibility, a hidden node outside any branch stays out" "$TMP/tpl-hide.json" "$E_HIDE"
# init-*: the union along the whole chain of ancestors, the nearest value winning per key
INIT_NODES="[$(tnode 1 0 x-wrap '' '{"init-board":"a"}' '[]' true),$(tnode 2 1 sc-if '' '{"test":"w","init-x":"1"}' '[]' true),$(tnode 3 2 p Same null '[]' true),$(tnode 4 0 x-wrap '' '{"init-board":"b"}' '[]' true),$(tnode 5 4 sc-if '' '{"test":"w","init-x":"1"}' '[]' true),$(tnode 6 5 p Same null '[]' true),$(tnode 7 0 x-app '' '{"init-salle":"S"}' '[]' true),$(tnode 8 7 x-board '' '{"init-board":"q"}' '[]' true),$(tnode 9 8 sc-if '' '{"test":"v"}' '[]' true),$(tnode 10 9 p Inner null '[]' true),$(tnode 11 0 x-app '' '{"init-salle":"T"}' '[]' true),$(tnode 12 11 x-board '' '{"init-board":"q"}' '[]' true),$(tnode 13 12 sc-if '' '{"test":"v"}' '[]' true),$(tnode 14 13 p Inner null '[]' true),$(tnode 15 0 x-app '' '{"init-board":"z"}' '[]' true),$(tnode 16 15 x-board '' '{"init-board":"q"}' '[]' true),$(tnode 17 16 sc-if '' '{"test":"n"}' '[]' true),$(tnode 18 17 p Near null '[]' true)]"
mini "$TMP/tpl-init.raw" "$INIT_NODES" "$TPL_EDIT"
expect_rc "init-* chains: exit 3" 3 units "$TMP/tpl-init.raw" --out "$TMP/tpl-init.json"
E_INIT='([.units[]|select(.kind=="branch")|.id]|sort) == ["main/branch:n-q","main/branch:v-q-s","main/branch:v-q-t","main/branch:w-a-1","main/branch:w-b-1"] and .coverage.renumbered_ties == [] and ([.units[]|select(.kind=="branch")|.fingerprint]|unique|length) == 5'
jqe "boards differing in an init-* of the nearest or of a farther wrapper get two ids and two fingerprints, never a ~2; the nearest value wins" "$TMP/tpl-init.json" "$E_INIT"
# an sc-if with role or tabindex is a branch, its condition kept; a real button stays a control
ROLE_NODES="[$(xnode 1 0 sc-if button '' '' true true '{"test":"t","role":"button","tabindex":"0"}' '[]'),$(tnode 2 1 p Inside null '[]' true),$(xnode 3 0 button button Go Go true true null '[]')]"
mini "$TMP/tpl-role.raw" "$ROLE_NODES" "$TPL_EDIT"
expect_rc "an interactive sc-if: exit 3" 3 units "$TMP/tpl-role.raw" --out "$TMP/tpl-role.json"
E_ROLE='([.units[]|select(.id=="main/branch:t")][0] | .kind == "branch" and .condition.attrs.role == "button" and .condition.attrs.test == "t") and ([.units[]|select(.kind=="control")|.id] == ["main/control:go"]) and ([.units[]|select(.kind=="text" and .name=="Inside")][0].parent == "main/branch:t")'
jqe "an sc-if with role=button is a branch with its condition, the button next to it still a control" "$TMP/tpl-role.json" "$E_ROLE"
# the slug is the condition and the init-* only: a restyle renames neither the branch nor what is under it, the fingerprint still moves
mini "$TMP/tpl-restyle.raw" "$BOX_NODES" "$TPL_EDIT | (.nodes[] | select(.tag == \"sc-if\") | .attrs) += {\"style\": \"color:red\", \"id\": \"zz\"} | (.nodes[] | select(.attrs.class == \"c\") | .attrs.class) = \"other\""
expect_rc "restyled branches: exit 3" 3 units "$TMP/tpl-restyle.raw" --out "$TMP/tpl-restyle.json"
E_RESTYLE='([.units[]|select(.kind=="branch")|.id]|sort) == ["main/branch:a","main/branch:b","main/branch:d"] and ([.units[]|select(.kind=="text")|{(.name):.parent}]|add) == {"Abs branch":"main/branch:a","Contents branch":"main/branch:b","Normal branch":"main/branch:d","Static text":"main"}'
jqe "class, style and id change no branch id" "$TMP/tpl-restyle.json" "$E_RESTYLE"
check "a restyle moves the branch fingerprint" test "$(fp "$TMP/tpl-box.json" main/branch:b)" != "$(fp "$TMP/tpl-restyle.json" main/branch:b)"
# a lone {{ is plain text on a node that carries no hole: a rendered page keeps its base name and id
mini "$TMP/lone.raw" "[$(tnode 1 0 p 'Type {{ to open a variable' null '[]' true)]" '.render.ready = true'
expect_rc "a lone {{ on a complete render page: exit 0" 0 units "$TMP/lone.raw" --out "$TMP/lone.json"
E_LONE='([.units[]|select(.kind=="text")][0] | .id == "main/text:type-to-open" and .name == "Type {{ to open a variable") and .coverage.complete == true'
jqe "a node with no hole keeps its text as its name and its id (must remain allowed)" "$TMP/lone.json" "$E_LONE"
mini "$TMP/lone-hole.raw" "[$(tnode 1 0 p 'Type {{ then {{ run' null '["run"]' true)]" "$TPL_EDIT"
units "$TMP/lone-hole.raw" --out "$TMP/lone-hole.json" 2>/dev/null
jqe "a node that carries a hole still has an unterminated {{ run to the end of its label" "$TMP/lone-hole.json" '[.units[]|select(.kind=="text")][0] | .name == "Type" and .id == "main/text:type"'

# one mutant per rule: a copy of the Python with the rule undone, and the check that pins it must fail
# mutant <name> <file> <old> <new>: $MUT is a copy of the extractor's Python with that one text replaced exactly once
mutant() {
  MUT="$TMP/mut-$1"; rm -rf "$MUT"; mkdir "$MUT"; cp "$DIR"/*.py "$MUT"/
  python3 -I - "$MUT/$2" "$3" "$4" <<'PY' || { bad "mutant $1: the text to undo was not found exactly once"; return 1; }
import sys
path, old, new = sys.argv[1:]
text = open(path, encoding="utf-8").read()
sys.exit(0 if text.count(old) == 1 and open(path, "w", encoding="utf-8").write(text.replace(old, new)) else 1)
PY
}
# kills_units <name> <file> <old> <new> <jq expr that holds on the real output>
# kills_on <raw> <name> <file> <old> <new> <jq expr that holds on the real output>: the mutant must WRITE its output
# (exit 0 or 3, a units document) before the expression is judged, so a mutant that merely crashes is never a kill
kills_on() {
  local raw=$1; shift
  mutant "$1" "$2" "$3" "$4" || return 0
  rm -f "$TMP/mut-$1.json"
  python3 -I "$MUT/units.py" "$raw" --out "$TMP/mut-$1.json" >/dev/null 2>&1; local rc=$?
  check "mutant $1: the mutant ran and wrote its output" bash -c '{ [ "$0" = 0 ] || [ "$0" = 3 ]; } && jq -e ".schema == \"artifact-units/0\"" "$1"' "$rc" "$TMP/mut-$1.json"
  check "mutant $1: the check that pins the rule fails" bash -c '! jq -e "$0" "$1" >/dev/null 2>&1' "$5" "$TMP/mut-$1.json"
}
kills_units() { kills_on "$TMP/tpl-raw.json" "$@"; }
# kills_check <name> <file> <old> <new> <raw>: the refusal of the raw file is gone, --check accepts it
kills_check() {
  mutant "$1" "$2" "$3" "$4" || return 0
  check "mutant $1: the raw file is no longer refused" bash -c 'python3 -I "$0/units.py" --check "$1" >/dev/null 2>&1' "$MUT" "$5"
}
kills_units no-branch units.py 'if template and tag == BRANCH_TAG:' 'if False:' "$E_BRANCH"
kills_units no-condition units.py 'return {"condition": condition_of(m.nodes[i])}' 'return {}' "$E_COND"
kills_units no-holes-copy units.py '            unit["holes"] = holes[i]' '            pass' "$E_HOLES"
kills_units hole-label units.py 'return next((s for s in (strip_holes(c, m.carries_holes(node)) for c, node in sources) if s), "")' 'return next((c for c, _ in sources if c), "")' "$E_LABEL"
kills_units hole-slug units.py '        return strip_holes(text, m.carries_holes(node))' '        return text' "$E_LABEL"
kills_units no-identity unitparts.py 'ident = [m.raw["source"]["bundle"]["entry"], init_state(m, i), condition_of(m.nodes[i])]' 'ident = [m.raw["source"]["bundle"]["entry"], [], {}]' "$E_IDENT"
# the units layer on its own: a template raw that claims ready (rawcheck refuses it) must still not read complete
tpl_complete() {
  python3 -I - "$1" "$TMP/tpl-clean.raw" <<'PY'
import json, sys
sys.dont_write_bytecode = True
sys.path.insert(0, sys.argv[1])
import units
raw = json.load(open(sys.argv[2]))
raw["render"]["ready"] = True
print(units.convert(raw)[1])
PY
}
check "a template raw claiming ready is still not complete in units.py" test "$(tpl_complete "$DIR")" = False
mutant template-complete units.py 'return notes, template or unknown or' 'return notes, unknown or' && check "mutant template-complete: the claim reads complete" test "$(tpl_complete "$MUT")" = True
kills_units template-note units.py '        notes.append(TEMPLATE_NOTE)' '        pass' "$E_NEVER"
kills_units no-hole-count units.py 'extra["holes"] = holes' 'extra["holes"] = 0 * holes' "$E_COUNT"
kills_units no-import-note units.py 'notes = [*notes, *import_notes(m), *empty_branch_notes(m), *hidden_outside_notes(m)]' 'notes = [*notes, *empty_branch_notes(m), *hidden_outside_notes(m)]' "$E_IMPORT"
mini "$TMP/m-ready.raw" "[]" '.render.mode = "template" | .render.ready = true'; fixdigest "$TMP/m-ready.raw"
kills_check template-ready rawcheck.py 'if render["mode"] == "template" and render["ready"] is True:' 'if False:' "$TMP/m-ready.raw"
mini "$TMP/m-holes.raw" "[]" '.render.ready = "unknown" | .nodes[0].holes = ["a", 1]'; fixdigest "$TMP/m-holes.raw"
kills_check holes-shape rawcheck.py '"holes": _list_of(_is_str), "attrs": _is_attrs}' '"attrs": _is_attrs}' "$TMP/m-holes.raw"
mini "$TMP/m-attrs.raw" "[]" '.nodes[0].attrs = {"a": 1}'; fixdigest "$TMP/m-attrs.raw"
kills_check attrs-shape rawcheck.py '"holes": _list_of(_is_str), "attrs": _is_attrs}' '"holes": _list_of(_is_str)}' "$TMP/m-attrs.raw"
mini "$TMP/m-mode.raw" "[]" '.render.mode = "static"'; fixdigest "$TMP/m-mode.raw"
kills_check mode rawcheck.py 'if not _is_str(render.get("mode")) or render["mode"] not in MODES:' 'if False:' "$TMP/m-mode.raw"
expect_rc "unserved paths exit 3" 3 units "$FX/hand-unserved.raw.json" --out "$TMP/uns.json"
jqe "unserved: a note lists the paths, ready stays true" "$TMP/uns.json" '(.coverage.complete|not) and .render.ready == true and ([.coverage.notes[]|select(test("/missing/Part.dc.html") and test("/other.json"))]|length) == 1 and (.coverage.notes|length) == 1'
check "unserved matches expected" diff "$FX/hand-unserved.units.json" "$TMP/uns.json"
expect_rc "a capped page with content exits 3 (captured as it stood)" 3 units "$FX/hand-capped.raw.json" --out "$TMP/cap.json"
jqe "capped: the note says the page never stabilised and blocks complete" "$TMP/cap.json" '(.coverage.complete|not) and ([.coverage.notes[]|select(test("never stabilised"))]|length) == 1 and .render.settle.capped == true and .render.ready == "unknown"'
check "capped matches expected" diff "$FX/hand-capped.units.json" "$TMP/cap.json"
expect_rc "capped with content, --check accepts" 0 units --check "$FX/hand-capped.raw.json"
expect_rc "a capped empty page (failed) exits 1" 1 units "$FX/hand-capped-failed.raw.json" --out "$TMP/capf.json"
check "capped failed writes no file" test ! -e "$TMP/capf.json"
expect_rc "capped failed --check exits 1" 1 units --check "$FX/hand-capped-failed.raw.json"
accepts capped-unknown-ok '.render.settle.capped = true | .render.ready = "unknown"'
# a run cut by the wall-clock deadline is flagged, noted and never complete
refuses deadline-cut-string '.render.deadline_cut = "yes"' deadline_cut
accepts deadline-cut-false '.render.deadline_cut = false'
mini "$TMP/dc.raw" "[$(btn 1 Go 10)]" '.render.deadline_cut = true | .unexplored = [{"control":1,"why":"deadline"}]'
expect_rc "deadline_cut exits 3" 3 units "$TMP/dc.raw" --out "$TMP/dc.json"
jqe "deadline_cut: the note says the result is not reproducible and blocks complete" "$TMP/dc.json" '(.coverage.complete|not) and ([.coverage.notes[]|select(test("wall-clock deadline") and test("not reproducible"))]|length) == 1 and ([.coverage.unexplored_controls[]|select(.why=="deadline")]|length) == 1'
mini "$TMP/dc2.raw" "[$(btn 1 Go 10)]" '.render.deadline_cut = false | .unexplored = []'
expect_rc "deadline_cut false stays complete (must remain allowed)" 0 units "$TMP/dc2.raw" --out "$TMP/dc2.json"
jqe "no deadline note when not cut" "$TMP/dc2.json" '.coverage.notes == []'
# render.webgl_unavailable: true (the page asked for WebGL and got none) blocks complete with a note; only true is accepted
refuses webgl-false '.render.webgl_unavailable = false' webgl_unavailable
refuses webgl-string '.render.webgl_unavailable = "yes"' webgl_unavailable
mini "$TMP/gl.raw" "[$(btn 1 Go 10)]" '.render.webgl_unavailable = true | .unexplored = []'
expect_rc "webgl_unavailable exits 3" 3 units "$TMP/gl.raw" --out "$TMP/gl.json"
jqe "webgl_unavailable: one note names the fallback and the rerun, and complete is false" "$TMP/gl.json" '(.coverage.complete|not) and ([.coverage.notes[]|select(test("WebGL") and test("fallback") and test("--no-sandbox"))]|length) == 1'
jqe "no webgl_unavailable key: no WebGL note, stays complete (must remain allowed)" "$TMP/dc2.json" '.coverage.complete and ([.coverage.notes[]|select(test("WebGL"))]|length) == 0'

# render.sandbox: false (--no-sandbox) is noted but never blocks complete; any other value is refused
refuses sandbox-string '.render.sandbox = "false"' sandbox
refuses sandbox-true '.render.sandbox = true' sandbox
mini "$TMP/sb.raw" "[$(btn 1 Go 10)]" '.render.sandbox = false | .unexplored = []'
expect_rc "sandbox false stays complete" 0 units "$TMP/sb.raw" --out "$TMP/sb.json"
jqe "sandbox false: one note says the run was unsandboxed" "$TMP/sb.json" '.coverage.complete and ([.coverage.notes[]|select(test("without its sandbox"))]|length) == 1'
jqe "no sandbox key: no sandbox note (must remain allowed)" "$TMP/dc2.json" '([.coverage.notes[]|select(test("sandbox"))]|length) == 0'
# navigations, first_page_errors and readiness: optional, validated when present
refuses navigations-unsorted '.render.navigations = ["https://artifact.invalid/b","https://artifact.invalid/a"]' navigations
refuses navigations-not-list '.render.navigations = "x"' navigations
accepts navigations-sorted '.render.navigations = ["https://artifact.invalid/a","https://artifact.invalid/b"]'
refuses runtime-globals-unsorted '.render.runtime_globals = ["b","a"]' runtime_globals
refuses runtime-globals-number '.render.runtime_globals = [1]' runtime_globals
accepts runtime-globals-sorted '.render.runtime_globals = ["React","ReactDOM"]'
refuses first-errors-unsorted '.render.first_page_errors = ["b","a"]' first_page_errors
refuses first-errors-number '.render.first_page_errors = [1]' first_page_errors
accepts first-errors-sorted '.render.first_page_errors = ["a","b"]'
refuses readiness-not-object '.render.readiness = 1' readiness
refuses readiness-negative '.render.readiness = {"pages":1,"holes":-1,"unresolved":0}' holes
refuses readiness-missing-key '.render.readiness = {"pages":1,"holes":0}' unresolved
refuses ready-true-with-holes '.render.readiness = {"pages":1,"holes":2,"unresolved":0}' readiness
refuses ready-true-with-unresolved '.render.readiness = {"pages":1,"holes":0,"unresolved":1}' readiness
accepts ready-true-zero-counts '.render.readiness = {"pages":3,"holes":0,"unresolved":0}'
accepts ready-unknown-with-holes '.render.ready = "unknown" | .render.readiness = {"pages":1,"holes":2,"unresolved":1}'
# tie order is document order (the node index), never the position on the page
mini "$TMP/tie.raw" "[$(btn 1 Go 200),$(btn 2 Go 10)]"
expect_rc "two equal controls: units are written" 0 units "$TMP/tie.raw" --out "$TMP/tie.json"
jqe "the earlier node in the document keeps the bare id, the later gets ~2, whatever their x" "$TMP/tie.json" '([.units[]|select(.evidence.nodes==[1])][0].id | endswith("control:go")) and ([.units[]|select(.evidence.nodes==[2])][0].id | endswith("control:go~2"))'
# a sampled twin does not block complete (its class was clicked); an unreachable one still does
mini "$TMP/samp.raw" "[$(btn 1 Voir 10),$(btn 2 Voir 100)]" '.unexplored = [{"control":2,"why":"sampled"}]'
expect_rc "a sampled twin keeps coverage complete" 0 units "$TMP/samp.raw" --out "$TMP/samp.json"
jqe "the sampled twin is listed as inventory" "$TMP/samp.json" '([.coverage.unexplored_controls[]|select(.why=="sampled")]|length) == 1 and .coverage.complete'
# a sampled twin class: the result is complete up to sampling, said once in the notes (complete stays true)
mini "$TMP/samp3.raw" "[$(btn 1 Voir 10),$(btn 2 Voir 100),$(btn 3 Voir 200)]" '.unexplored = [{"control":2,"why":"sampled"},{"control":3,"why":"sampled"}]'
expect_rc "two sampled twins: still complete (exit 0)" 0 units "$TMP/samp3.raw" --out "$TMP/samp3.json"
jqe "one note says the result is complete only up to sampling, not all clicked, and names the limit" "$TMP/samp3.json" '([.coverage.notes[]|select(test("complete only up to sampling") and test("not all clicked") and test("same-text controls with different effects are not told apart"))]|length) == 1 and .coverage.complete'
# a sampled twin next to a budget cut: the note is there and the result is not complete
mini "$TMP/samp5.raw" "[$(btn 1 Voir 10),$(btn 2 Voir 100),$(btn 3 Export 200)]" '.unexplored = [{"control":2,"why":"sampled"},{"control":3,"why":"budget"}]'
expect_rc "sampled and budget together: exit 3" 3 units "$TMP/samp5.raw" --out "$TMP/samp5.json"
jqe "sampled with a budget cut: the sampling note is present and complete is false" "$TMP/samp5.json" '([.coverage.notes[]|select(test("complete only up to sampling"))]|length) == 1 and (.coverage.complete|not)'
# a sampled twin that is no unit (listed as node:<i>) still gets the note
mini "$TMP/samp6.raw" "[$(btn 1 Voir 10),{\"i\":2,\"parent\":0,\"tag\":\"div\",\"role\":\"\",\"name\":\"\",\"own_text\":\"\",\"visible\":true,\"interactive\":false,\"bbox\":[0,100,10,10],\"state_path\":[]}]" '.unexplored = [{"control":2,"why":"sampled"}]'
expect_rc "a sampled node:<i> twin: exit 0" 0 units "$TMP/samp6.raw" --out "$TMP/samp6.json"
jqe "a sampled node:<i> entry still carries the sampling note" "$TMP/samp6.json" '([.coverage.unexplored_controls[]|select(.control|startswith("node:"))]|length) == 1 and ([.coverage.notes[]|select(test("complete only up to sampling"))]|length) == 1'
mini "$TMP/samp4.raw" "[$(btn 1 Voir 10),$(btn 2 Other 100)]"
expect_rc "no sampled twin: complete (exit 0)" 0 units "$TMP/samp4.raw" --out "$TMP/samp4.json"
jqe "no sampling means no note (unchanged)" "$TMP/samp4.json" '.coverage.notes == []'
mini "$TMP/samp2.raw" "[$(btn 1 Voir 10),$(btn 2 Voir 100)]" '.unexplored = [{"control":2,"why":"unreachable"}]'
expect_rc "an unreachable twin still blocks complete (must stay blocked)" 3 units "$TMP/samp2.raw" --out "$TMP/samp2.json"
mini "$TMP/ready-ok.raw" "[]"
expect_rc "ready true and nothing unserved stays complete" 0 units "$TMP/ready-ok.raw" --out "$TMP/ready-ok.json"
jqe "no note when ready true" "$TMP/ready-ok.json" '.coverage.notes == []'
mini "$TMP/both.raw" "[]" '.render.ready = "unknown" | .render.unserved = ["/x.json"] | .render.document_click_listeners = true'
expect_rc "unknown and unserved together exit 3" 3 units "$TMP/both.raw" --out "$TMP/both.json"
jqe "every reason keeps its own note" "$TMP/both.json" '(.coverage.notes|length) == 3'

# a stray `carried` reason (it no longer exists) is an unknown reason: it blocks complete, failing closed
mini "$TMP/carr.raw" "[$(btn 1 Mode 10),$(btn 2 Act 100)]" '.unexplored = [{"control":2,"why":"carried"}]'
expect_rc "an unknown reason carried blocks coverage (exit 3)" 3 units "$TMP/carr.raw" --out "$TMP/carr.json"

# review of the template lot: each rule below is undone once, on the raw file whose output pins it (kills_on writes the mutant's
# output before the expression is judged: a mutant that merely crashes is not a kill)
kills_on "$TMP/tpl-box.raw" boxless-branch units.py ' or (self.template and self.in_branch(i))}' '}' "$E_BOX"
kills_on "$TMP/tpl-box.raw" import-quoting units.py 'f"{k}={json.dumps(v, ensure_ascii=False)}"' "f'{k}=\"{v}\"'" "$E_FORGE"
kills_on "$TMP/tpl-lab.raw" first-label units.py 'return next((s for s in (strip_holes(c, m.carries_holes(node)) for c, node in sources) if s), "")' 'return strip_holes(next((c for c, _ in sources if c), ""), True)' "$E_LAB"
kills_on "$TMP/tpl-lab.raw" unterminated-hole unitparts.py '(?:\}\}|$)' '\}\}' "$E_LAB"
kills_on "$TMP/tpl-lab.raw" hole-tail unitparts.py '(?:[^{}]*\}\})*\}*' '' "$E_LAB"
kills_on "$TMP/tpl-lab.raw" owner-above units.py 'owner = next((a for a in m.ancestors(i) if a in owners), None)' 'owner = None' "$E_OWN"
kills_on "$TMP/tpl-unowned.raw" unowned-note units.py 'notes = [*notes, UNOWNED_HOLES_NOTE % (holes - owned_holes, holes)]' 'notes = [*notes]' "$E_UNOWNED"
kills_on "$TMP/tpl-anc.raw" ancestor-init-slug units.py '[v for _, v in sorted(init_attrs(m, i, below_branch=True).items())]' '[]' "$E_ANC_ID"
kills_on "$TMP/tpl-anc.raw" ancestor-init-print unitparts.py 'init_state(m, i), condition_of(m.nodes[i])]' '[], condition_of(m.nodes[i])]' "$E_ANC_FP"
kills_on "$TMP/rh-unknown.raw" render-hole-note units.py 'notes = [*notes, RENDER_HOLES_NOTE % holes]' 'notes = [*notes]' "$E_RH"
mutant render-hole-blocks units.py '        render_blocks = True' '        pass' && {
  got=$(render_complete "$MUT" "$TMP/rh-hole.raw" 2>/dev/null)
  check "mutant render-hole-blocks: the mutant ran and decided" bash -c '[ "$0" = True ] || [ "$0" = False ]' "$got"
  check "mutant render-hole-blocks: the page with a node hole reads complete" test "$got" = True
}
mini "$TMP/m-rhole.raw" "[]" '.render.ready = true | .nodes[0].holes = ["x"]'; fixdigest "$TMP/m-rhole.raw"
kills_check ready-hole rawcheck.py 'if raw["render"].get("ready") is True and n.get("holes"):' 'if False:' "$TMP/m-rhole.raw"

kills_on "$TMP/tpl-empty.raw" empty-branch-note units.py 'notes = [*notes, *import_notes(m), *empty_branch_notes(m), *hidden_outside_notes(m)]' 'notes = [*notes, *import_notes(m), *hidden_outside_notes(m)]' "$E_EMPTY"
kills_on "$TMP/tpl-hide.raw" branch-content-hidden units.py ' or (self.template and self.in_branch(i))}' ' or (self.template and self.nodes[i]["tag"].lower() == BRANCH_TAG)}' "$E_HIDE"
kills_on "$TMP/tpl-init.raw" init-chain unitparts.py 'for j in (i, *m.ancestors(i)):' 'for j in (i,):' "$E_INIT"
kills_on "$TMP/tpl-init.raw" init-nearest-wins unitparts.py 'found.setdefault(k, v)' 'found[k] = v' "$E_INIT"
kills_units init-stops-at-branch unitparts.py 'if below_branch and j != i and' 'if False and j != i and' "$E_BRANCH"
kills_on "$TMP/tpl-role.raw" branch-before-control units.py 'if template and tag == BRANCH_TAG:' 'if template and tag == BRANCH_TAG and not n["interactive"]:' "$E_ROLE"
kills_on "$TMP/tpl-restyle.raw" slug-every-attribute units.py 'return ([test] if test is not None else []), [v for' 'return list(m.nodes[i].get("attrs", {}).values()), [v for' "$E_RESTYLE"
kills_on "$TMP/lone.raw" lone-brace unitparts.py 'end = r"(?:\}\}|$)" if unterminated else r"\}\}"' 'end = r"(?:\}\}|$)"' "$E_LONE"

# cycle 4: what the hidden-outside note counts, the slug of a branch whose condition has whitespace or a lone {{, and
# the name of a hidden holed or twin branch that has both an aria-label and a title
HO_NODES="[$(xnode 1 0 button button Inbox Inbox true true null '[]'),$(tnode 2 1 x-badge '3 new' null '[]' false),$(xnode 3 0 a link Orders Orders true true null '[]'),$(tnode 4 3 span Orders null '[]' true),$(tnode 5 3 x-stat '42 pending' null '[]' false),$(xnode 6 0 button button Save Save true true null '[]'),$(tnode 7 6 span Saving null '[]' false),$(xnode 8 0 select combobox Range '[select options=Day|Week]' true true null '[]'),$(xnode 9 8 option option Day Day false false null '[]'),$(tnode 10 0 input '[input type=hidden]' null '[]' false),$(xnode 11 0 select combobox Hid '[select options=A]' false true null '[]'),$(xnode 12 11 option option A A false false null '[]')]"
mini "$TMP/ho.raw" "$HO_NODES" "$TPL_EDIT"
expect_rc "hidden-outside raw: exit 3" 3 units "$TMP/ho.raw" --out "$TMP/ho.json"
E_HO='([.coverage.notes[]|select(test("hidden and outside any branch"))]) as $n | ($n|length) == 1 and ($n[0]|startswith("5 node(s)"))'
jqe "hidden text under a shown button or link and a hidden control outside a shown one are counted; a hidden option of a shown select and input type=hidden are not" "$TMP/ho.json" "$E_HO"
HO2_NODES="[$(xnode 1 0 select combobox Range '[select options=Day|Week]' true true null '[]'),$(xnode 2 1 option option Day Day false false null '[]'),$(tnode 3 0 input '[input type=hidden]' null '[]' false)]"
mini "$TMP/ho2.raw" "$HO2_NODES" "$TPL_EDIT"
units "$TMP/ho2.raw" --out "$TMP/ho2.json" >/dev/null 2>&1
jqe "only a hidden option of a shown select and input type=hidden: no hidden-outside note (must remain allowed)" "$TMP/ho2.json" '([.coverage.notes[]|select(test("hidden and outside any branch"))]|length) == 0'
kills_on "$TMP/ho.raw" ho-option-only units.py 'return (n["role"] == "option" or n["tag"] == "option") and any(' 'return any(' "$E_HO"
kills_on "$TMP/ho.raw" ho-input-hidden units.py 'and not n["own_text"].startswith("[input type=hidden]") and not read_elsewhere(i))' 'and not read_elsewhere(i))' "$E_HO"
kills_on "$TMP/ho.raw" ho-option-read units.py 'and not n["own_text"].startswith("[input type=hidden]") and not read_elsewhere(i))' 'and not n["own_text"].startswith("[input type=hidden]"))' "$E_HO"
kills_on "$TMP/ho.raw" ho-shown-parent units.py 'm.nodes[a]["visible"] and m.nodes[a]["interactive"] for a in m.ancestors(i))' 'm.nodes[a]["interactive"] for a in m.ancestors(i))' "$E_HO"
WS_BRANCHES() { # WS_BRANCHES <title of the first>: a condition with a trailing space, one with a newline, one with a lone {{
  echo "[$(tnode 1 0 sc-if '' "$(jq -nc '{test:"ready "}')" '[]' true "$1"),$(tnode 2 1 p One null '[]' true),$(tnode 3 0 sc-if '' "$(jq -nc '{test:"other\n"}')" '[]' true 'Other title'),$(tnode 4 3 p Two null '[]' true),$(tnode 5 0 sc-if '' '{"test":"a {{ b"}' '[]' true Braces),$(tnode 6 5 p Three null '[]' true)]"
}
E_WS='[.units[]|select(.kind=="branch")|.id]|sort == ["main/branch:a-b","main/branch:other","main/branch:ready"]'
for t in "First title" "Retitled"; do
  mini "$TMP/ws.raw" "$(WS_BRANCHES "$t")" "$TPL_EDIT"
  units "$TMP/ws.raw" --out "$TMP/ws.json" >/dev/null 2>&1
  jqe "a hole-free condition with a trailing space or a newline keeps its slug whatever the title ($t), a lone {{ reads as no hole" "$TMP/ws.json" "$E_WS"
done
kills_on "$TMP/ws.raw" ws-holed-spaces units.py 'holed = any(" ".join(cut(t, i).split()) != " ".join(t.split()) for t in test)' 'holed = any(cut(t, i) != " ".join(t.split()) for t in test)' "$E_WS"
kills_on "$TMP/ws.raw" ws-lone-brace units.py 'holed = any(" ".join(cut(t, i).split()) != " ".join(t.split()) for t in test)' 'holed = any("{{" in t for t in test)' "$E_WS"
AL_BRANCHES() { # AL_BRANCHES <visible true|false> <accessible name or empty>: a holed branch and a twin pair, each with an aria-label and a title
  local v=$1 n=$2
  echo "[$(tnode 1 0 x-board '' '{"init-board":"a"}' '[]' true),$(tnode 2 1 sc-if '' '{"test":"{{x}}","title":"Title","aria-label":"Label"}' '[]' "$v" "$n"),$(tnode 3 2 p One null '[]' true),$(tnode 4 0 sc-if '' '{"test":"same","title":"A title","aria-label":"A label"}' '[]' "$v" "${n:+A label}"),$(tnode 5 4 p Two null '[]' true),$(tnode 6 0 sc-if '' '{"test":"same","title":"B title","aria-label":"B label"}' '[]' "$v" "${n:+B label}"),$(tnode 7 6 p Three null '[]' true)]"
}
E_AL='[.units[]|select(.kind=="branch")|.id]|sort == ["main/branch:a-label","main/branch:b-label","main/branch:label-a"]'
mini "$TMP/al-hidden.raw" "$(AL_BRANCHES false '')" "$TPL_EDIT"
units "$TMP/al-hidden.raw" --out "$TMP/al-hidden.json" >/dev/null 2>&1
jqe "a hidden holed or twin branch with an aria-label and a title is named by the aria-label" "$TMP/al-hidden.json" "$E_AL"
mini "$TMP/al-shown.raw" "$(AL_BRANCHES true Label)" "$TPL_EDIT"
units "$TMP/al-shown.raw" --out "$TMP/al-shown.json" >/dev/null 2>&1
jqe "the same branches with their accessible name (aria-label first) get the same ids (must remain allowed)" "$TMP/al-shown.json" "$E_AL"
kills_on "$TMP/al-hidden.raw" al-order units.py 'for a in ("aria-label", "title")) if c), "")' 'for a in ("title", "aria-label")) if c), "")' "$E_AL"

echo "units.test.sh: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
