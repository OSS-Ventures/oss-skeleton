#!/bin/bash
# Self-check for .skeleton/features, .skeleton/render_features.py and the
# catalogue. Run: bash .skeleton/features.test.sh
#
# Hermetic: the CLI runs against a fixture skeleton built under mktemp — its own
# catalogue, manifest, AGENTS.md and ledger, in its own git repository — and a
# fixture project beside it, so nothing in this repo can turn it red or green.
# Each refusal sits beside the nearest input that must stay allowed.
#
# The last section holds the real catalogue to the real tree — every pattern
# ships, no path is claimed twice, `active` is owned, `meaning` is current — and
# runs only in the skeleton itself (.github/scripts/is-skeleton): in a project
# the withheld files are absent and AGENTS.md is composed, by design.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FEATURES=$ROOT/.skeleton/features
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0
fail=0

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

SK=$TMP/sk
CAT=$SK/.skeleton/catalogue.json
CFG=$TMP/project.json
# feat <args…> — the CLI on the fixture catalogue; stdout in $TMP/out, stderr in $TMP/err, status in $rc.
feat() { python3 -I "$FEATURES" "$1" --catalogue "$CAT" "${@:2}" >"$TMP/out" 2>"$TMP/err"; rc=$?; }
config() { printf '%s\n' "$1" > "$CFG"; }
# A features block: features '"alpha": [true, 1], …' → the JSON object.
block() { python3 -I -c 'import json,sys; print(json.dumps({k: {"on": v[0], "rev": v[1]} for k, v in json.loads("{" + sys.argv[1] + "}").items()}))' "$1"; }
with_features() { config '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": '"$(block "$1")"'}'; }

echo "skeleton features"

check "the CLI exists and is executable" '[ -x "$FEATURES" ]'

# --- the fixture skeleton ---------------------------------------------------------
mkdir -p "$SK/.skeleton" "$SK/a/alpha" "$SK/b" "$SK/s" "$SK/only"
printf 'skill\n' > "$SK/a/alpha/SKILL.md"
printf 'test\n' > "$SK/a/alpha/x.test.sh"
printf 'core\n' > "$SK/a/core.sh"
printf 'beta\n' > "$SK/b/beta.sh"
printf 'seeded\n' > "$SK/s/seeded.txt"
printf 'history\n' > "$SK/only/history.md"
cat > "$SK/.skeleton/manifest" <<'EOF'
# fixture
owned a/
owned b/
seeded s/seeded.txt
skeleton-only only/
EOF
cat > "$SK/AGENTS.md" <<'EOF'
# AGENTS.md
<!-- module:alpha -->
Alpha's region.
<!-- /module -->
A line for beta only. <!-- module:beta -->
Untagged.
EOF
printf 'id\towner\nr-alpha\tAGENTS.md\tAlpha\n' > "$SK/.skeleton/rules.tsv"
write_catalogue() {  # write_catalogue <out> <python edits applied to `c`>
    python3 -I - "$1" "$2" <<'PY'
import json, sys
def card(name, **kw):
    m = {"rev": 1, "meaning": "0" * 64, "name_fr": name, "accroche": "l'accroche de " + name,
         "c_est_quoi": "ce que fait %s. Une deuxième phrase." % name, "installe": "des fichiers",
         "exemple": "ce que contient " + name, "quotidien": "rien de neuf", "si_non": "rien ne casse", "cout": "un peu", "benefice": "beaucoup.",
         "recommande": True, "recommande_pourquoi": "parce que.", "default": True, "requires": [],
         "maestro": "no", "rules": [], "files": [], "active": [], "prefill": {"strong": [], "weak": []}}
    m.update(kw)
    m["default"] = m["recommande"]
    return m
c = {"version": 1, "modules": {
    "alpha": card("Alpha", files=["a/alpha/"], active=["a/alpha/"], rules=["r-alpha"],
                  prefill={"strong": [{"kind": "maestro-filled", "signal_fr": ".maestro.yml rempli"}],
                           "weak": [{"kind": "path", "path": ".maestro.yml", "signal_fr": ".maestro.yml présent"}]}),
    "beta": card("Bêta", files=["b/beta.sh"], requires=["alpha"], maestro="yes"),
    "gamma": card("Gamma", recommande=False, recommande_pourquoi=""),
}}
exec(sys.argv[2])
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(c, ensure_ascii=False, indent=2) + "\n")
PY
}
write_catalogue "$CAT" ""
git -C "$SK" init -q && git -C "$SK" add -A && git -C "$SK" -c user.email=t@t -c user.name=t commit -qm fixture

# --- selected: absent means every module on ----------------------------------------
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
feat selected --config "$CFG"
check "selected with no features block prints core then every module, in catalogue order" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core alpha beta gamma" ]'
feat selected --config "$TMP/absent.json"
check "selected with no project.json at all prints every module" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core alpha beta gamma" ]'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [false, 1]'
feat selected --config "$CFG"
check "selected leaves out an off module" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core alpha beta" ]'

# --- check: each refusal beside the input that must stay allowed --------------------
with_features '"alpha": [false, 1], "beta": [true, 1], "gamma": [true, 1]'
feat check --config "$CFG"
check "check refuses a missing dependency, in French and in English" \
    '[ "$rc" -eq 1 ] && grep -qF "« beta » nécessite « alpha », désactivé" "$TMP/err" && grep -qF "\`beta\` requires \`alpha\`, which is off" "$TMP/err"'
feat selected --config "$CFG"
check "selected on a missing dependency prints nothing on stdout, the reason on stderr, exit 1" \
    '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ] && grep -qF "requires" "$TMP/err"'
with_features '"alpha": [false, 1], "beta": [false, 1], "gamma": [true, 1]'
feat check --config "$CFG"
check "check accepts a module and its dependent both off" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'
feat selected --config "$CFG"
check "selected then prints core and the one on module" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core gamma" ]'

# A module the block does not name is unanswered: new for pending, off for selected, outside the dependency check.
with_features '"alpha": [true, 1], "beta": [true, 1]'
feat pending --config "$CFG"
check "pending lists the module a partial block does not name as new, and only it" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "gamma\tnew")" ]'
feat check --config "$CFG"
check "check accepts a partial block, saying nothing" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'
feat selected --config "$CFG"
check "selected reads an unanswered module as off" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core alpha beta" ]'
with_features '"beta": [true, 1], "gamma": [true, 1]'
feat check --config "$CFG"
check "check accepts an answered on module whose requirement is unanswered" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/err" ]'
feat pending --config "$CFG"
check "pending then lists that requirement as new" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "alpha\tnew")" ]'
with_features '"alpha": [false, 1], "beta": [true, 1]'
feat check --config "$CFG"
check "check still refuses a dependency between two answered modules in a partial block" \
    '[ "$rc" -eq 1 ] && grep -qF "« beta » nécessite « alpha »" "$TMP/err"'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1]'
feat check --config "$CFG"
check "check accepts every module listed" '[ "$rc" -eq 0 ]'
with_features ''
feat check --config "$CFG"
check "check refuses an empty block: it names no module, an absent block means none" \
    '[ "$rc" -eq 1 ] && grep -qF "features: names no module" "$TMP/err" && grep -qF "ne nomme aucun module" "$TMP/err"'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
feat selected --config "$CFG"
check "an absent block still selects every module" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core alpha beta gamma" ]'
with_features '"alpha": [true, 1], "delta": [true, 1]'
feat check --config "$CFG"
check "check refuses an unknown module in a partial block" '[ "$rc" -eq 1 ] && grep -qF "module inconnu « delta »" "$TMP/err"'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"alpha": {"on": "yes", "rev": 1}}}'
feat check --config "$CFG"
check "check refuses a malformed value in a partial block" '[ "$rc" -eq 1 ] && grep -qF "features.alpha.on" "$TMP/err"'
with_features '"alpha": [true, 2]'
feat check --config "$CFG"
check "check refuses a rev ahead of the catalogue in a partial block" '[ "$rc" -eq 1 ] && grep -qF "ahead of the catalogue" "$TMP/err"'

# Deleting an entry by hand: the stamp is the sha of `selected`, so it catches an on entry and not an off one.
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1]'
feat selected --config "$CFG"; whole_on=$(cat "$TMP/out")
with_features '"alpha": [true, 1], "gamma": [true, 1]'
feat selected --config "$CFG"
check "a hand-deleted on entry changes the selection, so the lock stamp differs" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" != "$whole_on" ]'
with_features '"alpha": [false, 1], "beta": [false, 1], "gamma": [true, 1]'
feat selected --config "$CFG"; whole_off=$(cat "$TMP/out")
with_features '"alpha": [false, 1], "gamma": [true, 1]'
feat selected --config "$CFG"
check "a hand-deleted off entry leaves the selection identical, so the stamp does not see it (the documented limit)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$whole_off" ]'

# Dependency evolution through the answers path: every answers file names every module.
write_catalogue "$TMP/cat-new-dep.json" 'c["modules"]["gamma"]["requires"] = ["alpha"]'
write_catalogue "$TMP/cat-old-dep.json" 'c["modules"]["beta"]["requires"] = ["alpha", "gamma"]'
feat_c() { python3 -I "$FEATURES" "$1" --catalogue "$2" "${@:3}" >"$TMP/out" 2>"$TMP/err"; rc=$?; }
with_features '"alpha": [false, 1], "beta": [false, 1]'
feat_c pending "$TMP/cat-new-dep.json" --config "$CFG"
check "a new module requiring an answered off module is pending, not invalid" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "gamma\tnew")" ]'
printf '{"alpha": false, "beta": false, "gamma": true}\n' > "$TMP/evo.json"
cp "$CFG" "$TMP/evo-before.json"
feat_c apply "$TMP/cat-new-dep.json" --config "$CFG" --answers "$TMP/evo.json"
check "answering that new module on over an off requirement is refused, and writes nothing" \
    '[ "$rc" -eq 1 ] && grep -qF "« gamma » nécessite « alpha »" "$TMP/err" && cmp -s "$CFG" "$TMP/evo-before.json"'
printf '{"alpha": false, "beta": false, "gamma": false}\n' > "$TMP/evo.json"
feat_c apply "$TMP/cat-new-dep.json" --config "$CFG" --answers "$TMP/evo.json"
check "answering it off is accepted, every module written (must remain allowed)" \
    '[ "$rc" -eq 0 ] && python3 -I -c "import json,sys; f=json.load(open(sys.argv[1]))[\"features\"]; assert sorted(f)==[\"alpha\",\"beta\",\"gamma\"]" "$CFG"'
with_features '"alpha": [true, 1], "beta": [true, 1]'
feat_c pending "$TMP/cat-old-dep.json" --config "$CFG"
check "an answered on module that now requires a new module is pending, not invalid" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "gamma\tnew")" ]'
printf '{"alpha": true, "beta": true, "gamma": false}\n' > "$TMP/evo.json"
cp "$CFG" "$TMP/evo-before.json"
feat_c apply "$TMP/cat-old-dep.json" --config "$CFG" --answers "$TMP/evo.json"
check "answering the requirement off while the dependent stays on is refused, and writes nothing" \
    '[ "$rc" -eq 1 ] && grep -qF "« beta » nécessite « gamma »" "$TMP/err" && cmp -s "$CFG" "$TMP/evo-before.json"'
printf '{"alpha": true, "beta": false, "gamma": false}\n' > "$TMP/evo.json"
feat_c apply "$TMP/cat-old-dep.json" --config "$CFG" --answers "$TMP/evo.json"
check "answering the dependent off too is accepted (must remain allowed)" '[ "$rc" -eq 0 ]'
with_features '"alpha": [true, 1], "beta": [true, 1]'
printf '{"alpha": true, "beta": false, "gamma": true}\n' > "$TMP/answers.json"
feat apply --config "$CFG" --answers "$TMP/answers.json"
check "apply over a block that lacks a module writes every module at the catalogue's rev (must remain allowed)" \
    '[ "$rc" -eq 0 ] && python3 -I -c "import json,sys; f=json.load(open(sys.argv[1]))[\"features\"]; assert f=={\"alpha\":{\"on\":True,\"rev\":1},\"beta\":{\"on\":False,\"rev\":1},\"gamma\":{\"on\":True,\"rev\":1}}" "$CFG"'

with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1], "delta": [true, 1]'
feat check --config "$CFG"
check "check refuses an unknown slug" '[ "$rc" -eq 1 ] && grep -qF "module inconnu « delta »" "$TMP/err" && grep -qF "unknown module \`delta\`" "$TMP/err"'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1], "core": [true, 1]'
feat check --config "$CFG"
check "check refuses core as a key: it is never a choice" '[ "$rc" -eq 1 ] && grep -qF "\`core\` is never a choice" "$TMP/err"'

with_features '"alpha": [true, 2], "beta": [true, 1], "gamma": [true, 1]'
feat check --config "$CFG"
check "check refuses a rev ahead of the catalogue" \
    '[ "$rc" -eq 1 ] && grep -qF "features.alpha.rev" "$TMP/err" && grep -qF "ahead of the catalogue" "$TMP/err" && grep -qF "en avance" "$TMP/err"'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1]'
feat check --config "$CFG"
check "check accepts a rev equal to the catalogue's" '[ "$rc" -eq 0 ]'

config '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"alpha": {"on": "yes", "rev": 1}, "beta": {"on": true, "rev": 1}, "gamma": {"on": true, "rev": 1}}}'
feat check --config "$CFG"
check "check refuses an \`on\` that is not a boolean" '[ "$rc" -eq 1 ] && grep -qF "features.alpha.on" "$TMP/err"'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"alpha": {"on": true, "rev": 1, "x": 1}, "beta": {"on": true, "rev": 0}, "gamma": {"on": true}}}'
feat check --config "$CFG"
check "check refuses an unknown entry key, a rev below 1 and a missing rev, all at once" \
    '[ "$rc" -eq 1 ] && grep -qF "unknown key \`x\`" "$TMP/err" && grep -qF "features.beta.rev" "$TMP/err" && grep -qF "\`rev\` is required" "$TMP/err"'
config '{"version": 2, "toolchain": {"profiles": {"base": []}}, "features": '"$(block '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1]')"'}'
feat check --config "$CFG"
check "check refuses a features block in a file older than version 3" '[ "$rc" -eq 1 ] && grep -qF "set \`version\` to 3; nothing else changes" "$TMP/err" && ! grep -q "run the skeleton\|\.skeleton/sync" "$TMP/err"'
check "the version refusal names the file once, not once per layer that wraps it" \
    '[ "$(grep -F "features: " "$TMP/err" | grep -vF "features : " | grep -oF "$CFG" | wc -l)" -eq 1 ] && ! grep -qF "features : features" "$TMP/err"'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"alpha": {"on": true, "rev": 1, "x": 1}, "beta": {"on": true, "rev": 1}, "gamma": {"on": true, "rev": 1}}}'
feat check --config "$CFG"
check "a refusal that names no file of its own is still prefixed with the config (must remain allowed)" \
    'grep -qF "features: $CFG: features.alpha: " "$TMP/err" || grep -q "^features: $CFG: " "$TMP/err"'
# `questions` infers the config path itself: the refusal must still name that file, never crash on a missing one.
mkdir -p "$TMP/qproj/.skeleton"
printf '%s\n' '{"version": 2, "toolchain": {"profiles": {"base": []}}, "features": {}}' > "$TMP/qproj/.skeleton/project.json"
feat questions --project "$TMP/qproj"
check "questions without --config refuses an older schema naming the inferred file, no traceback" \
    '[ "$rc" -eq 1 ] && ! grep -q Traceback "$TMP/err" && grep -qF "$TMP/qproj/.skeleton/project.json" "$TMP/err"'
printf '%s\n' '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"nosuch": {"on": true, "rev": 1}}}' > "$TMP/qproj/.skeleton/project.json"
feat questions --project "$TMP/qproj"
check "questions without --config refuses an unknown module naming the inferred file, no traceback" \
    '[ "$rc" -eq 1 ] && ! grep -q Traceback "$TMP/err" && grep -qF "$TMP/qproj/.skeleton/project.json" "$TMP/err"'
printf '{"version": 3,' > "$CFG"
feat check --config "$CFG"
check "check refuses a project.json that does not parse, naming it" '[ "$rc" -eq 1 ] && grep -qF "invalid JSON" "$TMP/err"'

# --- pending: nouveau and sens changé -------------------------------------------------
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
feat pending --config "$CFG"
check "pending with no block lists every module as new" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "alpha\tnew\nbeta\tnew\ngamma\tnew")" ]'
write_catalogue "$TMP/cat-rev2.json" 'c["modules"]["alpha"]["rev"] = 2'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1]'
python3 -I "$FEATURES" check --config "$CFG" --catalogue "$TMP/cat-rev2.json" >/dev/null 2>"$TMP/err"; rc=$?
check "check accepts a rev behind the catalogue's: that module is pending, not invalid" '[ "$rc" -eq 0 ]'
python3 -I "$FEATURES" pending --config "$CFG" --catalogue "$TMP/cat-rev2.json" >"$TMP/out" 2>&1; rc=$?
check "pending lists the module answered at an older rev as changed, and only it" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "alpha\tchanged")" ]'
feat pending --config "$CFG"
check "pending prints nothing when every answer is current" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'

# --- the answers file: every module, booleans, no core ---------------------------------
printf '{"alpha": true, "beta": false, "gamma": true}\n' > "$TMP/answers.json"
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
feat check --config "$CFG" --answers "$TMP/answers.json"
check "check --answers accepts an answer for every module" '[ "$rc" -eq 0 ]'
for bad in '{"alpha": true, "beta": false}|aucune réponse pour « gamma »' \
           '{"alpha": true, "beta": false, "gamma": true, "core": true}|« core » n'"'"'est jamais un choix' \
           '{"alpha": true, "beta": false, "gamma": true, "delta": true}|module inconnu « delta »' \
           '{"alpha": "oui", "beta": false, "gamma": true}|(answers).alpha' \
           '{"alpha": false, "beta": true, "gamma": true}|« beta » nécessite « alpha »' \
           '[]|doit être un objet'; do
    printf '%s\n' "${bad%%|*}" > "$TMP/bad-answers.json"
    feat check --config "$CFG" --answers "$TMP/bad-answers.json"
    check "check --answers refuses ${bad%%|*}" '[ "$rc" -eq 1 ] && grep -qF "${bad#*|}" "$TMP/err"'
done

# --- apply ------------------------------------------------------------------------------
config '{"version": 3, "toolchain": {"profiles": {"base": []}}, "runs_on": "ubuntu-24.04"}'
feat apply --config "$CFG" --answers "$TMP/answers.json"
check "apply exits 0 on a valid answers file" '[ "$rc" -eq 0 ]'
check "apply writes every answer stamped with the catalogue's rev, and keeps the rest of the file" \
    'python3 -I -c "import json,sys; d=json.load(open(sys.argv[1])); assert d[\"features\"]=={\"alpha\":{\"on\":True,\"rev\":1},\"beta\":{\"on\":False,\"rev\":1},\"gamma\":{\"on\":True,\"rev\":1}}; assert d[\"runs_on\"]==\"ubuntu-24.04\"" "$CFG"'
feat selected --config "$CFG"
check "selected reads back what apply wrote" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "core alpha gamma" ]'
python3 -I "$FEATURES" apply --config "$CFG" --answers "$TMP/answers.json" --catalogue "$TMP/cat-rev2.json" >/dev/null 2>&1
check "apply stamps the catalogue's current rev, clearing a pending module" \
    'python3 -I -c "import json,sys; assert json.load(open(sys.argv[1]))[\"features\"][\"alpha\"][\"rev\"]==2" "$CFG"'
cp "$CFG" "$TMP/before.json"
printf '{"alpha": false, "beta": true, "gamma": true}\n' > "$TMP/bad-answers.json"
feat apply --config "$CFG" --answers "$TMP/bad-answers.json"
check "apply refuses answers that break a dependency, and writes nothing" \
    '[ "$rc" -eq 1 ] && cmp -s "$CFG" "$TMP/before.json"'
feat apply --config "$TMP/absent.json" --answers "$TMP/answers.json"
check "apply refuses a missing project.json" '[ "$rc" -eq 1 ] && [ ! -e "$TMP/absent.json" ]'

# --- withheld, suites, rules-off ------------------------------------------------------------
with_features '"alpha": [false, 1], "beta": [false, 1], "gamma": [true, 1]'
printf 'a/alpha/SKILL.md\na/core.sh\nb/beta.sh\n' | python3 -I "$FEATURES" withheld --config "$CFG" --catalogue "$CAT" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "withheld prints the active paths of off modules, and only those" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "a/alpha/SKILL.md" ]'
feat suites --config "$CFG" -- "bash a/alpha/x.test.sh" "bash b/beta.sh" "bash a/core.sh && echo it's"
eval "kept=($(cat "$TMP/out"))"
check "suites drops the entries naming a withheld path, and shell-quotes the rest" \
    '[ "$rc" -eq 0 ] && [ ${#kept[@]} -eq 2 ] && [ "${kept[0]}" = "bash b/beta.sh" ] && [ "${kept[1]}" = "bash a/core.sh && echo it'"'"'s" ]'
feat rules-off --config "$CFG"
check "rules-off prints the ledger ids of off modules" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "r-alpha" ]'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
printf 'a/alpha/SKILL.md\n' | python3 -I "$FEATURES" withheld --config "$CFG" --catalogue "$CAT" >"$TMP/out" 2>&1; rc=$?
check "withheld prints nothing with every module on" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
feat suites --config "$CFG" -- "bash a/alpha/x.test.sh"
check "suites keeps every entry with every module on" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "'"'"'bash a/alpha/x.test.sh'"'"'" ]'
with_features '"alpha": [false, 1], "beta": [true, 1], "gamma": [true, 1]'
feat suites --config "$CFG" -- "bash b/beta.sh"
check "suites on an invalid selection prints nothing and fails" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ]'

# --- compose-doc: an owned doc composed by module, each refusal beside the input that must stay allowed ----------
DOC=$TMP/doc.md
compose() { feat compose-doc --config "$CFG" "$DOC"; }
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [false, 1]'
printf '| a |\n| g | <!-- module:gamma -->\n' > "$DOC"; compose
check "compose-doc drops a line tagged with an off module" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "| a |" ]'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [true, 1]'
compose
check "compose-doc keeps a line tagged with an on module, the tag stripped (must remain allowed)" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "| a |\n| g |")" ]'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [false, 1]'
printf 'k <!-- module:alpha+!gamma -->\nd <!-- module:alpha+gamma -->\n' > "$DOC"; compose
check "compose-doc reads a full EXPR, not only a slug" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "k" ]'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'
printf 'g <!-- module:gamma -->\nk <!-- module:core -->\n' > "$DOC"; compose
check "compose-doc with no features block keeps every tagged line, tags stripped" \
    '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "$(printf "g\nk")" ]'
with_features '"alpha": [true, 1], "beta": [true, 1], "gamma": [false, 1]'
printf 'plain\r\ncrlf g <!-- module:gamma -->\r\nkept <!-- module:alpha -->\r\nlast' > "$DOC"; compose
printf 'plain\r\nkept\r\nlast' > "$TMP/want"
check "compose-doc keeps an untagged line, a CRLF ending and a last line with no newline byte for byte (must remain allowed)" \
    '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want"'
printf '```\nx <!-- module:gamma -->\n```\ny <!-- module:gamma -->\n' > "$DOC"; compose
printf '```\nx <!-- module:gamma -->\n```\n' > "$TMP/want"
check "compose-doc keeps a fenced tagged line byte for byte (must remain allowed)" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want"'
printf '~~~\nx <!-- module:gamma -->\n~~~\n   ```\ni <!-- module:gamma -->\n   ```\n````md\n```\nm <!-- module:gamma -->\n```\n````\ny <!-- module:gamma -->\n' > "$DOC"; compose
printf '~~~\nx <!-- module:gamma -->\n~~~\n   ```\ni <!-- module:gamma -->\n   ```\n````md\n```\nm <!-- module:gamma -->\n```\n````\n' > "$TMP/want"
check "compose-doc keeps tilde, indented and four-backtick fenced lines byte for byte, an inner shorter fence included (must remain allowed)" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$TMP/want"'
printf 'see `<!-- rule:<id> -->` and `<!-- module:gamma -->` here\n' > "$DOC"; compose
check "compose-doc keeps a backticked marker mid-line (must remain allowed)" '[ "$rc" -eq 0 ] && cmp -s "$TMP/out" "$DOC"'
refused() {  # refused <name> <doc content> [<line>] — exit 1, nothing on stdout, file:line on stderr
    printf '%s\n' "$2" > "$DOC"; compose
    local line=${3:-1}
    check "compose-doc refuses $1" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ] && grep -qF "$DOC:'"$line"':" "$TMP/err"'
}
refused "a rule marker mid-line" 'text <!-- rule:r-alpha --> more'
refused "a whole-line module region marker" '<!-- module:gamma -->'
refused "a whole-line region close" '<!-- /module -->'
refused "a bare module marker mid-line" 'text <!-- module:gamma --> more'
refused "a tag naming a slug the catalogue does not hold" "$(printf 'ok\nrow <!-- module:zeta -->')" 2
refused "a tag that holds for no selection (!core)" 'row <!-- module:!core -->'
refused "a tag that holds for no selection (a slug both on and off)" 'row <!-- module:gamma+!gamma -->'
printf 'a\n\xff\n' > "$DOC"; compose
check "compose-doc refuses a non-UTF-8 file" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ]'
feat compose-doc --config "$CFG" "$TMP/absent.md"
check "compose-doc refuses an unreadable file" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ]'
python3 -I "$FEATURES" compose-doc --catalogue "$CAT" >/dev/null 2>&1; rc=$?
check "compose-doc with no file is a usage error, exit 2" '[ "$rc" -eq 2 ]'
with_features '"alpha": [false, 1], "beta": [true, 1], "gamma": [true, 1]'
printf 'g <!-- module:gamma -->\n' > "$DOC"; compose
check "compose-doc on an invalid selection prints nothing and refuses" '[ "$rc" -eq 1 ] && [ ! -s "$TMP/out" ] && grep -qF "requires" "$TMP/err"'

# --- needed_by: an off module's active file ships while a reader is on -----------------------
write_catalogue "$TMP/cat-nb.json" 'c["modules"]["alpha"]["needed_by"] = {"a/alpha/": ["gamma"]}'
with_features '"alpha": [false, 1], "beta": [false, 1], "gamma": [true, 1]'
printf 'a/alpha/SKILL.md\n' | python3 -I "$FEATURES" withheld --config "$CFG" --catalogue "$TMP/cat-nb.json" >"$TMP/out" 2>&1; rc=$?
check "withheld spares a needed_by path while one of its readers is on" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
feat_c suites "$TMP/cat-nb.json" --config "$CFG" -- "bash a/alpha/x.test.sh"
check "suites keeps the suite of a needed_by path, from the same selection" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "'"'"'bash a/alpha/x.test.sh'"'"'" ]'
with_features '"alpha": [false, 1], "beta": [false, 1], "gamma": [false, 1]'
printf 'a/alpha/SKILL.md\n' | python3 -I "$FEATURES" withheld --config "$CFG" --catalogue "$TMP/cat-nb.json" >"$TMP/out" 2>&1; rc=$?
check "…and withholds it again once the last reader is off (must remain refused)" '[ "$rc" -eq 0 ] && [ "$(cat "$TMP/out")" = "a/alpha/SKILL.md" ]'
feat_c suites "$TMP/cat-nb.json" --config "$CFG" -- "bash a/alpha/x.test.sh"
check "…and suites drops the suite again" '[ "$rc" -eq 0 ] && [ ! -s "$TMP/out" ]'
config '{"version": 3, "toolchain": {"profiles": {"base": []}}}'

# --- a settings.json group with "hooks": null is no hook, never a crash ----------------------
mkdir -p "$TMP/hn/.claude"
printf '{"hooks": {"PreToolUse": [{"hooks": null}, {"hooks": [{"command": "x blocker"}]}]}}\n' > "$TMP/hn/.claude/settings.json"
write_catalogue "$TMP/cat-hn.json" 'c["modules"]["alpha"]["prefill"]["strong"].append({"kind": "settings-hook", "commands": ["blocker"], "signal_fr": "s"})'
python3 -I "$FEATURES" questions --project "$TMP/hn" --catalogue "$TMP/cat-hn.json" --format json >"$TMP/out" 2>"$TMP/err"; rc=$?
check "a null hooks group is skipped, the next group still read" '[ "$rc" -eq 0 ] && ! grep -q Traceback "$TMP/err"'

# --- verify: the catalogue against the manifest's expanded paths -----------------------
feat verify
check "verify accepts the fixture catalogue" '[ "$rc" -eq 0 ]'
verify_with() {  # verify_with <python edit> — verify on a variant of the fixture catalogue
    write_catalogue "$TMP/cat-v.json" "$1"
    python3 -I - "$TMP/cat-v.json" "$CAT" <<'PY'
import shutil, sys
shutil.copyfile(sys.argv[1], sys.argv[2])
PY
    feat verify
    write_catalogue "$CAT" ""
}
verify_with 'c["modules"]["gamma"]["files"] = ["z/"]'
check "verify refuses a pattern that matches no path the manifest ships" '[ "$rc" -eq 1 ] && grep -qF "gamma.files: \`z/\`" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["files"] = ["only/"]'
check "verify refuses a pattern that matches only a skeleton-only path" '[ "$rc" -eq 1 ] && grep -qF "\`only/\` matches no path" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["files"] = ["s/seeded.txt"]'
check "verify accepts a seeded path in files" '[ "$rc" -eq 0 ]'
verify_with 'c["modules"]["gamma"]["files"] = ["a/alpha/x.test.sh"]'
check "verify refuses a path claimed by two modules" \
    '[ "$rc" -eq 1 ] && grep -qF "a/alpha/x.test.sh" "$TMP/err" && grep -qF "alpha" "$TMP/err" && grep -qF "gamma" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["files"] = ["a/core.sh"]'
check "verify accepts a path only one module claims" '[ "$rc" -eq 0 ]'
verify_with 'c["modules"]["alpha"]["needed_by"] = {"a/alpha/": ["beta"]}'
check "verify accepts a needed_by naming an own active path and a real other module" '[ "$rc" -eq 0 ]'
verify_with 'c["modules"]["alpha"]["needed_by"] = {"a/core.sh": ["beta"]}'
check "verify refuses a needed_by key that is not in the module's own active list" '[ "$rc" -eq 1 ] && grep -qF "alpha.needed_by: \`a/core.sh\`" "$TMP/err"'
verify_with 'c["modules"]["alpha"]["needed_by"] = {"a/alpha/": ["nope"]}'
check "verify refuses a needed_by reader that is no module" '[ "$rc" -eq 1 ] && grep -qF "\`nope\` is not another module" "$TMP/err"'
verify_with 'c["modules"]["alpha"]["needed_by"] = {"a/alpha/": ["alpha"]}'
check "verify refuses a module that reads its own file" '[ "$rc" -eq 1 ] && grep -qF "\`alpha\` is not another module" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["files"] = ["s/seeded.txt"]; c["modules"]["gamma"]["active"] = ["s/seeded.txt"]'
check "verify refuses an active path that is not owned" '[ "$rc" -eq 1 ] && grep -qF "s/seeded.txt is seeded" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["active"] = ["a/core.sh"]'
check "verify refuses an active path outside the module's files" '[ "$rc" -eq 1 ] && grep -qF "gamma.active" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["rules"] = ["no-such-rule"]'
check "verify refuses a rule id the ledger does not hold" '[ "$rc" -eq 1 ] && grep -qF "no-such-rule" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["requires"] = ["gamma"]'
check "a module that requires itself is a broken catalogue" '[ "$rc" -eq 1 ] && grep -qF "gamma.requires" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["default"] = True'
check "a default that differs from recommande is a broken catalogue" '[ "$rc" -eq 1 ] && grep -qF "gamma" "$TMP/err"'
verify_with 'del c["modules"]["gamma"]["exemple"]'
check "a module without an exemple is a broken catalogue, named" '[ "$rc" -eq 1 ] && grep -qF "gamma: \`exemple\` is required" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["exemple"] = "  "'
check "…and a blank exemple too (must remain refused), while a written one is accepted (must remain allowed)" \
    '[ "$rc" -eq 1 ] && grep -qF "gamma.exemple: must be a non-empty string" "$TMP/err"'
verify_with 'c["modules"]["gamma"]["exemple"] = "deux choses concrètes"'
check "a module with an exemple is accepted" '[ "$rc" -eq 0 ]'
verify_with 'c["modules"]["alpha"]["prefill"]["weak"][0]["path"] = 7'
check "a signal field of the wrong type is a broken catalogue, named, never a traceback" \
    '[ "$rc" -eq 1 ] && grep -qF "alpha.prefill.weak: \`path\` must be a non-empty string" "$TMP/err" && ! grep -q Traceback "$TMP/err"'
verify_with 'c["modules"]["alpha"]["prefill"]["strong"].append({"kind": "settings-hook", "commands": "blocker", "signal_fr": "s"})'
check "a string where a signal takes a list is a broken catalogue" '[ "$rc" -eq 1 ] && grep -qF "\`commands\` must be a non-empty list of non-empty strings" "$TMP/err"'
verify_with 'c["modules"]["alpha"]["prefill"]["strong"].append({"kind": "settings-hook", "commands": ["blocker"], "signal_fr": "s"})'
check "…and the same signal with a list is accepted (must remain allowed)" '[ "$rc" -eq 0 ]'
verify_with 'c["modules"]["alpha"]["prefill"]["strong"].append({"kind": "settings-hook", "commands": [], "signal_fr": "s"})'
check "an empty commands list, which every project would match, is a broken catalogue" '[ "$rc" -eq 1 ] && grep -qF "\`commands\` must be a non-empty list" "$TMP/err"'
verify_with 'c["modules"]["alpha"]["prefill"]["strong"].append({"kind": "tracked-glob", "glob": "*.tf", "exclude": [], "signal_fr": "s"})'
check "…while an empty exclude list is accepted (must remain allowed)" '[ "$rc" -eq 0 ]'

# --- describe and meaning -------------------------------------------------------------------
feat describe alpha
check "describe prints the module's projection: files, AGENTS text, ledger rows" \
    '[ "$rc" -eq 0 ] && python3 -I -c "
import json,sys; d=json.load(open(sys.argv[1])); p=d[\"projection\"]
assert p[\"files\"]==[\"a/alpha/SKILL.md\",\"a/alpha/x.test.sh\"], p[\"files\"]
assert p[\"active\"]==p[\"files\"]
assert [r[\"text\"] for r in p[\"agents\"]]==[\"Alpha'"'"'s region.\"], p[\"agents\"]
assert p[\"ledger\"]==[\"r-alpha\tAGENTS.md\tAlpha\"]
assert \"rev\" not in p[\"entry\"] and \"meaning\" not in p[\"entry\"] and d[\"rev\"]==1" "$TMP/out"'
feat describe beta
check "describe collects a line tag's text, its marker stripped" \
    '[ "$rc" -eq 0 ] && grep -qF "A line for beta only." "$TMP/out" && ! grep -qF "Untagged" "$TMP/out"'
feat describe core
check "describe refuses core and an unknown slug" '[ "$rc" -eq 1 ] && grep -qF "core" "$TMP/err"'
feat meaning
check "meaning fails on a stale hash, saying to bump rev or keep it" \
    '[ "$rc" -eq 1 ] && grep -qF "alpha" "$TMP/err" && grep -qF "bump rev" "$TMP/err"'
feat meaning --write
check "meaning --write refreshes every hash" '[ "$rc" -eq 0 ]'
feat meaning
check "meaning then passes, without touching rev" \
    '[ "$rc" -eq 0 ] && python3 -I -c "import json,sys; assert json.load(open(sys.argv[1]))[\"modules\"][\"alpha\"][\"rev\"]==1" "$CAT"'
sed -i.bak 's/^Alpha.s region\./Alpha changed./' "$SK/AGENTS.md" && rm -f "$SK/AGENTS.md.bak"
feat meaning
check "an edit to the module's AGENTS region makes its meaning stale, and only its" \
    '[ "$rc" -eq 1 ] && grep -qF "alpha" "$TMP/err" && ! grep -qF "beta" "$TMP/err"'
sed -i.bak 's/^Alpha changed\./Alpha'"'"'s region./' "$SK/AGENTS.md" && rm -f "$SK/AGENTS.md.bak"
python3 -I - "$SK/AGENTS.md" <<'PY'
import sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace("Alpha's region.\n", "Alpha's region.\nNested for beta. <!-- module:beta -->\n"))
PY
feat meaning --write
sed -i.bak 's/^Nested for beta\./Nested beta changed./' "$SK/AGENTS.md" && rm -f "$SK/AGENTS.md.bak"
feat meaning
check "a beta-tagged line inside alpha's region makes beta's meaning stale too" \
    '[ "$rc" -eq 1 ] && grep -qF "module beta changed" "$TMP/err"'
feat describe beta
check "…and describe lists it under beta with both expressions" \
    '[ "$rc" -eq 0 ] && grep -qF "alpha+beta" "$TMP/out" && grep -qF "Nested beta changed." "$TMP/out"'
python3 -I - "$SK/AGENTS.md" <<'PY'
import sys
p = sys.argv[1]; s = open(p, encoding="utf-8").read()
open(p, "w", encoding="utf-8").write(s.replace("Nested beta changed. <!-- module:beta -->\n", ""))
PY
feat meaning --write
feat meaning
check "…and with the nested line gone the hashes are current again (must remain allowed)" '[ "$rc" -eq 0 ]'
python3 -I - "$CAT" <<'PY'
import json, sys
c = json.load(open(sys.argv[1], encoding="utf-8"))
c["modules"]["beta"]["cout"] = "un peu plus"
open(sys.argv[1], "w", encoding="utf-8").write(json.dumps(c, ensure_ascii=False, indent=2) + "\n")
PY
feat meaning
check "an edit to the card text makes the meaning stale" '[ "$rc" -eq 1 ] && grep -qF "beta" "$TMP/err" && ! grep -qF "alpha" "$TMP/err"'
write_catalogue "$CAT" ""

# --- questions: the card, the statuses, the pre-fill ------------------------------------------
PROJ=$TMP/proj
mkdir -p "$PROJ/.skeleton"
feat questions --project "$PROJ"
cat > "$TMP/want" <<'EOF'
[nouveau] alpha
Alpha — l'accroche de Alpha
C'est quoi : ce que fait Alpha. Une deuxième phrase.
Ce que ça installe : des fichiers
Par exemple : ce que contient Alpha
Au quotidien : rien de neuf
Si vous dites non : rien ne casse
Coût : un peu · Bénéfice : beaucoup.
Recommandé : oui, parce que.
Aujourd'hui : inconnu (à confirmer)

[nouveau] beta
Bêta — l'accroche de Bêta
C'est quoi : ce que fait Bêta. Une deuxième phrase.
Ce que ça installe : des fichiers
Par exemple : ce que contient Bêta
Au quotidien : rien de neuf
Si vous dites non : rien ne casse
Coût : un peu · Bénéfice : beaucoup.
Recommandé : oui, parce que.
Nécessite le module Alpha.
Aujourd'hui : inconnu (à confirmer)

[nouveau] gamma
Gamma — l'accroche de Gamma
C'est quoi : ce que fait Gamma. Une deuxième phrase.
Ce que ça installe : des fichiers
Par exemple : ce que contient Gamma
Au quotidien : rien de neuf
Si vous dites non : rien ne casse
Coût : un peu · Bénéfice : beaucoup.
Recommandé : non.
Aujourd'hui : inconnu (à confirmer)
EOF
check "questions renders every card in the card format, exactly, for a project with no project.json" \
    '[ "$rc" -eq 0 ] && diff "$TMP/want" "$TMP/out" >/dev/null'
printf 'version: 1\nproject: "<matches ^[a-z]>"\n' > "$PROJ/.maestro.yml"
# No .skeleton/lock: a template copy holds every module's files, so weak presence proves nothing.
feat questions --project "$PROJ"
check "pre-fill: with no lock, a placeholder .maestro.yml is not weak presence" \
    'grep -qxF "Aujourd'"'"'hui : inconnu (à confirmer)" "$TMP/out" && ! grep -qF "déjà installé" "$TMP/out"'
write_catalogue "$TMP/cat-weak.json" 'c["modules"]["gamma"]["prefill"] = {"strong": [], "weak": [{"kind": "path", "path": "g/", "signal_fr": "g/ présent"}]}'
mkdir -p "$PROJ/g"; : > "$PROJ/g/x"
gamma_fill() { python3 -I "$FEATURES" questions --project "$PROJ" --catalogue "$TMP/cat-weak.json" --format json >"$TMP/out" 2>"$TMP/err"; rc=$?
    python3 -I -c 'import json,sys; print(json.dumps({m["slug"]: m["prefill"] for m in json.load(open(sys.argv[1]))["modules"]}["gamma"], ensure_ascii=False, sort_keys=True))' "$TMP/out"; }
check "pre-fill: with no lock, a weak signal gives the catalogue default, source default" \
    '[ "$(gamma_fill)" = "{\"answer\": false, \"signal\": \"à confirmer\", \"source\": \"default\", \"today\": \"inconnu\"}" ]'
LOCKF=$PROJ/.skeleton/lock
for shape in link dir empty bad; do
    rm -rf "$LOCKF" "$TMP/real-lock"
    case "$shape" in
        link)  printf 'source %040d\n' 0 > "$TMP/real-lock"; ln -s "$TMP/real-lock" "$LOCKF" ;;
        dir)   mkdir "$LOCKF" ;;
        empty) : > "$LOCKF" ;;
        bad)   printf 'source abc\n' > "$LOCKF" ;;
    esac
    check "pre-fill: a lock that is a $shape counts as no lock" \
        '[ "$(gamma_fill)" = "{\"answer\": false, \"signal\": \"à confirmer\", \"source\": \"default\", \"today\": \"inconnu\"}" ]'
done
rm -rf "$LOCKF" "$TMP/real-lock"
printf '# header\nsource %040d\n\351 stray\n' 0 > "$LOCKF"
check "pre-fill: a lock with a valid source line and a non-UTF-8 byte is still a lock (must remain allowed)" \
    '[ "$(gamma_fill)" = "{\"answer\": true, \"signal\": \"déjà installé : g/ présent\", \"source\": \"weak\", \"today\": \"oui\"}" ]'
rm -f "$LOCKF"
printf 'version: 1\nproject: "acme"\n' > "$PROJ/.maestro.yml"
feat questions --project "$PROJ"
check "pre-fill: with no lock, a filled .maestro.yml is still the strong signal (must remain allowed)" \
    'grep -qxF "Aujourd'"'"'hui : oui (.maestro.yml rempli)" "$TMP/out"'
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": %s}\n' \
    "$(block '"alpha": [false, 1], "beta": [false, 1], "gamma": [true, 1]')" > "$PROJ/.skeleton/project.json"
feat questions --project "$PROJ" --format json
check "pre-fill: with no lock, a stored answer is still stored (must remain allowed)" \
    'python3 -I -c "
import json,sys; d=json.load(open(sys.argv[1])); m={x[\"slug\"]: x for x in d[\"modules\"]}
assert m[\"alpha\"][\"prefill\"][\"source\"]==\"stored\"" "$TMP/out"'
rm -f "$PROJ/.skeleton/project.json" "$PROJ/.maestro.yml"; rm -rf "$PROJ/g"
printf 'source %040d\n' 0 > "$PROJ/.skeleton/lock"
printf 'version: 1\nproject: "<matches ^[a-z]>"\n' > "$PROJ/.maestro.yml"
feat questions --project "$PROJ"
check "pre-fill: a placeholder .maestro.yml is weak presence, yes — already installed" \
    'grep -qxF "Aujourd'"'"'hui : oui (déjà installé : .maestro.yml présent)" "$TMP/out"'
printf 'version: 1\nproject: "acme"\n' > "$PROJ/.maestro.yml"
feat questions --project "$PROJ"
check "pre-fill: a filled .maestro.yml is the strong signal" \
    'grep -qxF "Aujourd'"'"'hui : oui (.maestro.yml rempli)" "$TMP/out"'
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": %s}\n' \
    "$(block '"alpha": [false, 1], "beta": [false, 1], "gamma": [true, 1]')" > "$PROJ/.skeleton/project.json"
python3 -I "$FEATURES" questions --project "$PROJ" --catalogue "$TMP/cat-rev2.json" >"$TMP/out" 2>"$TMP/err"; rc=$?
check "questions asks only the pending module, and pre-fills it with the stored answer over any signal" \
    '[ "$rc" -eq 0 ] && grep -qxF "[sens changé] alpha" "$TMP/out" && grep -qxF "Aujourd'"'"'hui : non (réponse enregistrée)" "$TMP/out" && ! grep -qF "[nouveau]" "$TMP/out"'
check "questions lists the unchanged modules on one line" 'grep -qxF "Inchangés : beta, gamma" "$TMP/out"'
feat questions --project "$PROJ" --format json
check "questions --format json gives each module its status, pre-fill, question and card" \
    '[ "$rc" -eq 0 ] && python3 -I -c "
import json,sys; d=json.load(open(sys.argv[1])); m={x[\"slug\"]: x for x in d[\"modules\"]}
assert [x[\"slug\"] for x in d[\"modules\"]]==[\"alpha\",\"beta\",\"gamma\"]
assert m[\"alpha\"][\"status\"]==\"inchangé\" and m[\"alpha\"][\"prefill\"]=={\"answer\":False,\"today\":\"non\",\"signal\":\"réponse enregistrée\",\"source\":\"stored\"}
assert m[\"beta\"][\"question\"]==\"Bêta : ce que fait Bêta.\" and m[\"beta\"][\"requires\"]==[\"alpha\"]
assert m[\"gamma\"][\"card\"].splitlines()[-1]==\"Aujourd'"'"'hui : oui (réponse enregistrée)\"
assert m[\"gamma\"][\"recommande\"] is False" "$TMP/out"'
feat questions --project "$TMP/no-such-dir"
check "questions refuses a project directory that does not exist" '[ "$rc" -eq 1 ]'

# --- the render hook ------------------------------------------------------------------------------
check "render accepts the features key at the top level" 'grep -qF "\"features\"" "$ROOT/.skeleton/render"'

# --- the real catalogue, in the skeleton only -------------------------------------------------------
if bash "$ROOT/.github/scripts/is-skeleton" "$ROOT"; then
    real() { python3 -I "$FEATURES" "$@" >"$TMP/out" 2>"$TMP/err"; rc=$?; }
    real verify
    check "the real catalogue: every pattern ships, no path is claimed twice, active is owned" '[ "$rc" -eq 0 ]'
    [ "$rc" -eq 0 ] || sed 's/^/      /' "$TMP/err"
    real meaning
    check "the real catalogue: every meaning is current (else bump rev or keep it, then meaning --write)" '[ "$rc" -eq 0 ]'
    [ "$rc" -eq 0 ] || sed 's/^/      /' "$TMP/err"
    python3 -I - "$ROOT/.skeleton/catalogue.json" > "$TMP/real.out" <<'PY'
import json, sys
c = json.load(open(sys.argv[1], encoding="utf-8"))["modules"]
def say(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
say(list(c) == ["pipeline", "conventions", "tdd", "review", "model-routing", "codex", "lots", "specify", "maestro", "guards", "terraform",
                "post-deploy", "release-tags", "agents-eval", "artifact-port", "oss-audit", "debate", "codegraph", "ecc"],
    "the real catalogue holds today's modules in today's order, model-routing right after review, specify right before maestro")
m = c["model-routing"]
say(m["rev"] == 1 and m["requires"] == [] and m["default"] is True and m["recommande"] is True and m["maestro"] == "part"
    and m["rules"] == [] and m["files"] == [] and m["active"] == []
    and m["prefill"] == {"strong": [], "weak": []},
    "model-routing is rev 1, requires nothing, on and recommended, owns no file, rule or prefill signal")
say({s: m["requires"] for s, m in c.items() if m["requires"]} == {},
    "the real catalogue declares no dependency: every module stands alone")
say(all("Nécessite" not in m["recommande_pourquoi"] for m in c.values()),
    "no card stores its dependency sentence: it is generated from requires")
say({s: m["rev"] for s, m in c.items() if m["rev"] != 1} == {"pipeline": 2, "tdd": 2, "maestro": 2},
    "pipeline is at rev 2 (its workflows became active), tdd at 2 (no-flaky-tests), maestro at 2 (specify left it), every other at rev 1")
sp, ma = c["specify"], c["maestro"]
say(sp["rev"] == 1 and sp["requires"] == [] and sp["default"] is True and sp["recommande"] is True and sp["maestro"] == "no"
    and sp["rules"] == [] and sp["recommande_pourquoi"].strip() and sp["exemple"].strip()
    and "sans Maestro" in sp["c_est_quoi"] and "maestro:go" in sp["c_est_quoi"]
    and sp["prefill"] == {"strong": [],
                          "weak": [{"kind": "path", "path": ".claude/skills/specify/", "signal_fr": ".claude/skills/specify/ présent"}]},
    "specify is rev 1, requires nothing, on and recommended, works without Maestro, and pre-fills from the skill's own directory only (no maestro-filled signal)")
say(sp["active"] == [".claude/skills/specify/", ".agents/skills/specify/", ".claude/agents/oss-spec-planner.md",
                     ".claude/agents/oss-spec-auditor.md", ".claude/agents/oss-spec-filed-auditor.md", ".claude/agents/oss-spec-extractor.md",
                     ".github/agent-issue-brief", ".github/scripts/spec-audit", ".github/scripts/spec-check", ".github/scripts/issue-edit"]
    and sp["needed_by"] == {".github/agent-issue-brief": ["pipeline", "maestro"], ".github/scripts/spec-audit": ["maestro"],
                            ".github/scripts/spec-check": ["maestro"], ".github/scripts/issue-edit": ["maestro"]}
    and all(p in sp["files"] for p in (".github/agent-issue-brief*", ".github/scripts/issue-edit*", ".github/scripts/spec-audit*",
                                        ".github/scripts/spec-check*", ".skeleton/project-spec-check")),
    "specify's active paths are the two skill directories, the four agents and its four scripts, each script naming the modules that read it")
say(ma["default"] is False and ma["recommande"] is False and ma["recommande_pourquoi"].strip()
    and ma["active"] == [".github/agent-migration-renumber", ".github/scripts/maestro-config-check", ".skeleton/maestro/schema.json",
                         ".github/agent-write-boundary", ".github/agent-migration-check", "docs/agent-loop.md"]
    and ma["needed_by"] == {".github/agent-write-boundary": ["specify"], ".github/agent-migration-check": ["specify"],
                            "docs/agent-loop.md": ["specify", "lots"]}
    and ma["name_fr"] == "Maestro" and "OSS" in ma["c_est_quoi"]
    and not any(k in ma[f] for f in ("c_est_quoi", "installe", "exemple", "quotidien") for k in ("/specify", "make spec-check"))
    and set(ma["files"]) == {".github/agent-write-boundary*", ".github/agent-migration-check*", ".github/agent-migration-renumber*",
                             ".github/scripts/maestro-config-check*", ".skeleton/maestro/", "docs/agent-loop.md",
                             ".github/agent-migrations"}
    and ma["prefill"] == {"strong": [], "weak": []},
    "maestro is off by default, not recommended, active the renumberer, the config checker, its schema and the two checks specify reads, names no /specify or make spec-check, and owns only what only Maestro needs")
say(not (set(sp["files"]) & set(ma["files"])), "specify and maestro claim no pattern in common")
say(all(p in m["active"] for m in c.values() for p in m["files"] if p.startswith(".github/workflows/")),
    "every GitHub workflow a module owns is active: off, it is withheld like a skill")
say([s for s, m in c.items() if not m["recommande"]] == ["maestro", "release-tags", "agents-eval", "debate"],
    "maestro, release-tags, agents-eval and debate are the modules not recommended: artifact-port and oss-audit are on by default")
say(all(c[s]["default"] is True and c[s]["recommande"] is True and c[s]["recommande_pourquoi"].strip() for s in ("oss-audit", "artifact-port")),
    "oss-audit and artifact-port are recommended and on by default, each with its reason")
say(all(isinstance(m.get("exemple"), str) and m["exemple"].strip() for m in c.values()),
    "every real module carries a written exemple")
say(c["release-tags"]["requires"] == [] and c["release-tags"]["active"] == [".github/scripts/ci-tag*", "docs/release-tags.md"]
    and c["release-tags"]["files"] == [".github/scripts/ci-tag*", "docs/release-tags.md"],
    "release-tags requires nothing, and its active and files are the script and its suite, then the doc, which is active too")
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
    done < "$TMP/real.out"
    mkdir -p "$TMP/empty"
    real questions --project "$TMP/empty"
    NMOD=$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["modules"]))' "$ROOT/.skeleton/catalogue.json")
    check "questions renders one real card per catalogue module for an empty project" \
        '[ "$rc" -eq 0 ] && [ "$(grep -c "^C'"'"'est quoi : " "$TMP/out")" -eq "$NMOD" ]'
    real selected --config "$TMP/absent.json"
    check "selected on the real catalogue with nothing stored prints core and every module" \
        '[ "$rc" -eq 0 ] && [ "$(wc -w < "$TMP/out")" -eq "$((NMOD + 1))" ] && [ "$(cut -d" " -f1 "$TMP/out")" = core ]'
    real describe release-tags
    check "describe release-tags: the script and the doc active (its suite stays upstream), one region holding the rule" \
        '[ "$rc" -eq 0 ] && python3 -I -c '"'"'import json,sys; d=json.load(open(sys.argv[1]))["projection"]; a=d["agents"]; sys.exit(not (d["active"]==[".github/scripts/ci-tag", "docs/release-tags.md"] and d["files"]==d["active"] and len(a)==1 and a[0]["expr"]=="release-tags" and "never move or delete" in a[0]["text"]))'"'"' "$TMP/out"'
    real describe post-deploy
    check "describe post-deploy keeps its two regions, the Project field and the runbook rule, which the adjacent region does not absorb" \
        '[ "$rc" -eq 0 ] && python3 -I -c '"'"'import json,sys; a=json.load(open(sys.argv[1]))["projection"]["agents"]; sys.exit(not (len(a)==2 and all("Post-deploy runbook" in r["text"] for r in a) and not any("release tag" in r["text"] for r in a)))'"'"' "$TMP/out"'
    real describe specify
    check "describe specify: the two skill directories, the four agents and the four scripts active, the spec-check gate and the doctor line in its make lines" \
        '[ "$rc" -eq 0 ] && python3 -I -c '"'"'import json,sys; d=json.load(open(sys.argv[1]))["projection"]; a=d["active"]; m=d["make"]
sys.exit(not (".claude/skills/specify/SKILL.md" in a and ".claude/agents/oss-spec-planner.md" in a and ".claude/agents/oss-spec-extractor.md" in a
    and all(p in a for p in (".github/agent-issue-brief", ".github/scripts/spec-audit", ".github/scripts/spec-check", ".github/scripts/issue-edit"))
    and any("need_any_module,specify maestro" in l for l in m) and any("DOCTOR_SPEC_CHECK" in l for l in m)
    and not any("DOCTOR_MAESTRO_CONFIG" in l for l in m)))'"'"' "$TMP/out"'
    real describe maestro
    check "describe maestro: the renumberer, the config checker, its schema, the two checks and docs/agent-loop.md active, the same gate and doctor lines plus the maestro-config-check doctor line" \
        '[ "$rc" -eq 0 ] && python3 -I -c '"'"'import json,sys; d=json.load(open(sys.argv[1]))["projection"]; m=d["make"]
sys.exit(not (sorted(d["active"])==sorted([".github/agent-migration-renumber", ".github/scripts/maestro-config-check", ".skeleton/maestro/schema.json", ".github/agent-write-boundary", ".github/agent-migration-check", "docs/agent-loop.md"]) and any("need_any_module,specify maestro" in l for l in m) and any("DOCTOR_SPEC_CHECK" in l for l in m)
    and any("DOCTOR_MAESTRO_CONFIG" in l for l in m)))'"'"' "$TMP/out"'
    python3 -I - "$TMP" "$ROOT/.skeleton/catalogue.json" <<'PY'
import json, sys
tmp, cat = sys.argv[1:3]
mods = json.load(open(cat, encoding="utf-8"))["modules"]
for off in ("specify", "maestro"):
    json.dump({"version": 3, "toolchain": {"profiles": {"base": []}},
               "features": {s: {"on": s != off, "rev": m["rev"]} for s, m in mods.items()}}, open("%s/no-%s-project.json" % (tmp, off), "w"))
PY
    SPEC_SUITE="bash .claude/skills/specify/specify.test.sh"; AUDIT_SUITE="bash .github/scripts/spec-audit.test.sh"
    real suites --config "$TMP/no-specify-project.json" -- "$SPEC_SUITE" "$AUDIT_SUITE"
    check "suites with only specify off drops the specify suite and keeps spec-audit's, whose script stays for Maestro" \
        '[ "$rc" -eq 0 ] && ! grep -qF "skills/specify/specify.test.sh" "$TMP/out" && grep -qF "spec-audit.test.sh" "$TMP/out"'
    real suites --config "$TMP/no-maestro-project.json" -- "$SPEC_SUITE" "$AUDIT_SUITE"
    check "suites with only maestro off drops neither (must remain allowed)" \
        '[ "$rc" -eq 0 ] && grep -qF "skills/specify/specify.test.sh" "$TMP/out" && grep -qF "spec-audit.test.sh" "$TMP/out"'
    CHECKER_ENTRY="python3 .github/scripts/maestro-config-check"
    real suites --config "$TMP/no-maestro-project.json" -- "$CHECKER_ENTRY" "$AUDIT_SUITE"
    check "suites with maestro off drops the config checker's PROJECT_CHECK entry and keeps spec-audit's suite" \
        '[ "$rc" -eq 0 ] && ! grep -qF "maestro-config-check" "$TMP/out" && grep -qF "spec-audit.test.sh" "$TMP/out"'
    real suites --config "$TMP/no-specify-project.json" -- "$CHECKER_ENTRY" "$AUDIT_SUITE"
    check "suites with maestro on keeps the config checker's entry, so a checkout missing it still fails (must remain)" \
        '[ "$rc" -eq 0 ] && grep -qF "python3 .github/scripts/maestro-config-check" "$TMP/out"'
    # oss-audit's judgement is prose; its one helper, the progress script, has its own suite. An evaluation tree coming back would need its own owner.
    SUITES_BLOCK=$(awk '/^(HARNESS_SUITES \+=|PROJECT_CHECK =)/ { on = 1 } on { print } on && !/\\$/ { on = 0 }' "$ROOT/.skeleton/harness-suites.mk" "$ROOT/skeleton.mk")
    check "HARNESS_SUITES names exactly one oss-audit suite, the progress helper's" \
        '[ "$(grep -cF "oss-audit" <<<"$SUITES_BLOCK")" -eq 1 ] && grep -qF "bash .claude/skills/oss-audit/progress.test.sh" <<<"$SUITES_BLOCK"'
    check "no oss-audit evaluation tree is shipped" \
        '[ ! -e "$ROOT/.skeleton/eval/oss-audit" ]'
    real sizes review
    check "sizes review shows one active file and a nonzero AGENTS.md share (a single active file must remain allowed)" \
        '[ "$rc" -eq 0 ] && awk '"'"'$1 == "review" { exit !($2 == 1 && $6 > 0 && $7 > 0) }'"'"' "$TMP/out"'
    ALL=$(python3 -I -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))["modules"]))' "$ROOT/.skeleton/catalogue.json")
    NOPIPE=$(printf '%s' "$ALL" | tr ' ' '\n' | grep -vx pipeline | tr '\n' ' ')
    WITH=$(python3 -I "$ROOT/.skeleton/agents-block" compose --features "$ALL" "$ROOT/AGENTS.md" | wc -l)
    WITHOUT=$(python3 -I "$ROOT/.skeleton/agents-block" compose --features "$NOPIPE" "$ROOT/AGENTS.md" | wc -l)
    real sizes pipeline
    check "sizes reports a module's AGENTS.md lines as the composition's own difference (pipeline: block with it minus block without it)" \
        'awk -v want="$((WITH - WITHOUT))" '"'"'$1 == "pipeline" { exit !($6 == want) }'"'"' "$TMP/out"'
    real sizes conventions
    check "sizes prints zeros for a module with no files, rc 0" \
        '[ "$rc" -eq 0 ] && awk '"'"'$1 == "conventions" { exit !($2 == 0 && $3 == 0 && $4 == 0 && $5 == 0) }'"'"' "$TMP/out"'
    real sizes codegraph
    check "sizes leaves the negated region out of a module's AGENTS.md share (codegraph: the positive regions only)" \
        '[ "$rc" -eq 0 ] && awk '"'"'$1 == "codegraph" { exit !($6 > 0 && $6 < 10) }'"'"' "$TMP/out"'
    mkdir -p "$TMP/synced/.skeleton" && cp "$ROOT/.skeleton/catalogue.json" "$TMP/synced/.skeleton/" && printf '# AGENTS.md\n' > "$TMP/synced/AGENTS.md"
    real sizes --catalogue "$TMP/synced/.skeleton/catalogue.json"
    check "sizes refuses a tree whose AGENTS.md has no module markers, instead of printing zeros" \
        '[ "$rc" -ne 0 ] && grep -qF "no module markers" "$TMP/err"'
    printf '# AGENTS.md\n- a field <!-- module:lots -->\n<!-- skeleton:begin -->\ncomposed text\n<!-- skeleton:end -->\n' > "$TMP/synced/AGENTS.md"
    real sizes --catalogue "$TMP/synced/.skeleton/catalogue.json"
    check "sizes refuses a template copy whose block is composed but whose § Project keeps the source's tags" \
        '[ "$rc" -ne 0 ] && grep -qF "no module markers" "$TMP/err"'
    real sizes nope
    check "sizes refuses an unknown slug like describe does" \
        '[ "$rc" -eq 1 ] && grep -qF "is not a module of the catalogue" "$TMP/err"'
    # --- each module stands alone ------------------------------------------------------------------
    ALONE="review model-routing codex lots specify maestro artifact-port post-deploy oss-audit debate"
    for m in $ALONE; do
        python3 -I - "$TMP/only-$m.json" "$m" "$ROOT/.skeleton/catalogue.json" <<'PY'
import json, sys
out, only, cat = sys.argv[1:4]
json.dump({slug: slug == only for slug in json.load(open(cat, encoding="utf-8"))["modules"]}, open(out, "w"))
PY
        real check --config "$TMP/absent.json" --answers "$TMP/only-$m.json"
        check "features check accepts $m on with every other module off, pipeline and review included" '[ "$rc" -eq 0 ]'
    done
    # --- the AGENTS.md block, one module alone ------------------------------------------------------
    python3 -I - "$ROOT" $ALONE > "$TMP/alone.out" <<'PY'
import re, subprocess, sys
root, alone = sys.argv[1], sys.argv[2:]
# What a module owns that a sentence can name: a step, a heading or a skill. Step 7 and the Gate are core.
NEEDLES = {
    "pipeline": [r"\bstep (?!7\b)\d+", r"§ (?!7\. Commit)\d+\.", r"pipeline step", r"`land`", r"skills/land", r"cleanup above"],
    "review": [r"oss-reviewer", r"(?<!standards\.md` )§ Review cycle", r"Reviewer tiers"],
    "model-routing": [r"§ Model routing", r"\bSonnet\b", r"\bHaiku\b", r"which tier", r"at its tier", r"pick per task"],
    "codex": [r"§ Plan challenge", r"`full-review`", r"codex-run"],
    "lots": [r"make lot", r"lot/\*", r"docs/lots\.md", r"\.claude/bin/lot\b", r"(?<!built in )\blots?\b"],
    "specify": [r"/specify", r"skills/specify"],
    "maestro": [r"maestro:", r"\.maestro\.yml"],
    "artifact-port": [r"artifact-port"],
    "oss-audit": [r"oss-audit"],
    "debate": [r"/debate", r"skills/debate"],
    "post-deploy": [r"Post-deploy runbook"],
    "terraform": [r"§ Infrastructure", r"tf-apply"],
}
def compose(features):
    done = subprocess.run(["python3", "-I", root + "/.skeleton/agents-block", "compose", "--features", features, root + "/AGENTS.md"],
                          capture_output=True, text=True)
    return done.returncode, done.stdout
for module in alone:
    rc, text = compose(module)
    lines = text.split("\n")
    bad = []
    for i, line in enumerate(lines):
        if line.startswith("Off in this project:"):
            continue
        if line.startswith("#") and next((l for l in lines[i + 1:] if l.strip()), "").startswith("Off in this project:"):
            continue  # a stub heading is the section's own name, kept for the pointer
        for owner, needles in NEEDLES.items():
            if owner != module and any(re.search(n, line) for n in needles):
                bad.append("%s names %s: %s" % (module, owner, line[:90]))
    print(("ok   " if rc == 0 and not bad else "FAIL ") + "the block composed for %s alone names nothing of a module that is off" % module)
    for b in bad:
        print("     " + b)
import json
slugs = list(json.load(open(root + "/.skeleton/catalogue.json"))["modules"])
def section(text, heading):
    """The lines from <heading> up to the next heading of any level."""
    lines = text.split("\n")
    start = lines.index(heading)
    end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("#")), len(lines))
    return [l for l in lines[start:end] if l.strip()]
def say(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
STUB = "Off in this project: module `%s` is deselected"
rc, text = compose("model-routing")
sub, routing = section(text, "## Sub-agents `[Claude Code]`"), section(text, "## Model routing `[Claude Code]`")
say(rc == 0 and len(sub) == 2 and STUB % "pipeline" in sub[1] and any("Sonnet" in l for l in routing) and not any(l.startswith("Off in") for l in routing),
    "rendered, routing alone: Sub-agents is its heading and the pipeline stub, Model routing is live and names Sonnet for the build")
rc, text = compose("pipeline")
sub, routing = section(text, "## Sub-agents `[Claude Code]`"), section(text, "## Model routing `[Claude Code]`")
say(rc == 0 and len(routing) == 2 and STUB % "model-routing" in routing[1] and any("Build is delegated" in l for l in sub) and not any("Sonnet" in l for l in sub),
    "rendered, pipeline alone: Model routing is the model-routing stub, Sub-agents keeps Build is delegated with no Sonnet")
rc, text = compose(" ".join(s for s in slugs if s != "model-routing"))
tiers = section(text, "### Reviewer tiers")
say(rc == 0 and len(tiers) == 2 and STUB % "model-routing" in tiers[1] and "which tier" not in text and "at its tier" not in text,
    "rendered, routing off: Reviewer tiers is the model-routing stub, no line holds which tier or at its tier")
rc, text = compose("pipeline review lots")
say(rc == 0 and "which tier" not in text and "at its tier" not in text and "Sonnet" not in text,
    "rendered, pipeline review lots: no which tier, at its tier or Sonnet without the routing module")
rc, text = compose(" ".join(slugs))
say(rc == 0 and not any(l.startswith("Off in") for l in section(text, "## Model routing `[Claude Code]`") + section(text, "### Reviewer tiers"))
    and text.count("which tier") == 1 and text.count("at its tier") == 1,
    "rendered, every module on: Model routing and Reviewer tiers are live, which tier and at its tier each once (must remain allowed)")
rc, text = compose(" ".join(slugs))
print(("ok   " if rc == 0 and len(text.encode()) <= 16000 else "FAIL ") + "the block with every module on stays within its 16000-byte cap (%d)" % len(text.encode()))
block = text
def shared_chunks(body):
    chunks, cur = [], []
    for line in body.split("\n"):
        if not line.strip() or re.match(r"\s*(- |\d+\. )", line):
            chunks.append(cur); cur = []
            if line.strip():
                cur = [line]
        else:
            cur.append(line)
    chunks.append(cur)
    return ["; ".join(re.findall(r"rule:([a-z0-9-]+)", "\n".join(c))) for c in chunks if len(re.findall(r"<!-- rule:", "\n".join(c))) > 1]
shared = shared_chunks(block)
print(("ok   " if shared_chunks("one rule <!-- rule:a -->\ntwo rule <!-- rule:b -->\n\nok <!-- rule:c -->") == ["a; b"] and not shared_chunks("one <!-- rule:a -->\n\n- two <!-- rule:b -->") else "FAIL ") + "the chunk check flags two rule markers in one chunk and passes one per chunk (must remain allowed)")
print(("ok   " if not shared else "FAIL ") + "on the all-on block no chunk holds two rule markers" + ("" if not shared else ": " + " | ".join(shared)))
review = "\n".join(section(block, "## Review cycle"))
print(("ok   " if block.count("oss-reviewer") == 1 and review.count("oss-reviewer") == 1 else "FAIL ") + "oss-reviewer is named once on the all-on block, under Review cycle (%d)" % block.count("oss-reviewer"))
spec = "\n".join(section(block, "### 1. Spec"))
print(("ok   " if block.count("recap.py") >= 1 and spec.count("recap.py") == block.count("recap.py") else "FAIL ") + "recap.py appears only under 1. Spec on the all-on block (%d)" % block.count("recap.py"))
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; "FAIL "*) nok "${line#FAIL }" ;; *) echo "      ${line# }" ;; esac
    done < "$TMP/alone.out"

    # --- one shared review gate ----------------------------------------------------------------------
    GATE=$ROOT/docs/review-gate.md
    check "docs/review-gate.md exists and is owned in the manifest" \
        '[ -f "$GATE" ] && grep -qx "owned docs/review-gate.md" "$ROOT/.skeleton/manifest"'
    check "oss-reviewer, oss-audit, the audit skill and grid.md each name docs/review-gate.md" \
        '(cd "$ROOT" && grep -qF "docs/review-gate.md" .claude/agents/oss-reviewer.md .claude/agents/oss-audit.md .claude/skills/oss-audit/SKILL.md .claude/skills/oss-audit/grid.md && [ "$(grep -lF "docs/review-gate.md" .claude/agents/oss-reviewer.md .claude/agents/oss-audit.md .claude/skills/oss-audit/SKILL.md .claude/skills/oss-audit/grid.md | wc -l)" -eq 4 ])'
    check "the three moved sections exist once in the tree, in the gate: the reviewer no longer holds them" \
        '[ "$(grep -rlE "^#+ (The pre-report gate|Zero findings is a valid review|Is it a convention, or your preference\?)$" "$ROOT/.claude" "$ROOT/.agents" "$ROOT/docs" | sort -u | tr "\n" " ")" = "$ROOT/docs/review-gate.md " ] && [ "$(grep -cE "^#+ (The pre-report gate|Zero findings is a valid review|Is it a convention, or your preference\?)$" "$GATE")" -eq 3 ]'
    check "no file points at a section the reviewer no longer holds (oss-reviewer.md § The pre-report gate, …)" \
        '! grep -rnE "oss-reviewer(\.md)?.? § (The pre-report gate|Zero findings|Is it a convention)" "$ROOT/.claude" "$ROOT/.agents" "$ROOT/docs" --include="*.md" --include="*.sh" | grep -v "^$ROOT/docs/decisions"'
    git -C "$ROOT" ls-files --cached --others --exclude-standard > "$TMP/tree.lst"
    real withheld --config "$TMP/absent.json" < "$TMP/tree.lst"
    check "with every module on nothing of the gate is withheld" '! grep -qxF "docs/review-gate.md" "$TMP/out"'
    python3 -I - "$TMP/no-review-project.json" "$ROOT/.skeleton/catalogue.json" <<'PY'
import json, sys
out, cat = sys.argv[1:3]
mods = json.load(open(cat, encoding="utf-8"))["modules"]
on = {s: s != "review" for s in mods}
json.dump({"version": 3, "toolchain": {"profiles": {"base": []}},
           "features": {s: {"on": on[s], "rev": m["rev"]} for s, m in mods.items()}}, open(out, "w"))
PY
    real withheld --config "$TMP/no-review-project.json" < "$TMP/tree.lst"
    check "with review off the reviewer is withheld and docs/review-gate.md, which oss-audit reads, is not" \
        'grep -qxF ".claude/agents/oss-reviewer.md" "$TMP/out" && ! grep -qxF "docs/review-gate.md" "$TMP/out"'

    # --- an off module's exclusive scripts are withheld, its docs and hooks are not -------------------
    withheld_off() {  # <module>...: what `features withheld` prints for the tracked tree with those modules off; `--only <module>...`: with only those on
        local tag=${1#--}; tag=${tag// /-}
        python3 -I - "$TMP/off-${tag}.json" "$ROOT/.skeleton/catalogue.json" "$@" <<'PY'
import json, sys
out, cat, *args = sys.argv[1:]
mods = json.load(open(cat, encoding="utf-8"))["modules"]
if args[0] == "--only":
    on = {s: s in args[1:] for s in mods}
else:
    on = {s: s not in args for s in mods}
json.dump({"version": 3, "toolchain": {"profiles": {"base": []}},
           "features": {s: {"on": on[s], "rev": m["rev"]} for s, m in mods.items()}}, open(out, "w"))
PY
        real withheld --config "$TMP/off-${tag}.json" < "$TMP/tree.lst"
    }
    withheld_off agents-eval
    check "agents-eval off withholds the launcher, every package file and every scenario" \
        'grep -qxF ".claude/bin/agents-eval" "$TMP/out" && grep -qxF ".claude/bin/agents_eval/run.py" "$TMP/out" && grep -qxF ".skeleton/eval/plan-challenge.json" "$TMP/out" && [ "$(git -C "$ROOT" ls-files ".claude/bin/agents_eval" ".skeleton/eval/*.json" | grep -v "^.skeleton/eval/baselines/" | grep -vxFf "$TMP/out" | wc -l)" -eq 0 ]'
    check "…and withholds docs/agents-eval.md, but keeps its test shipped" \
        'grep -qxF "docs/agents-eval.md" "$TMP/out" && ! grep -qxF ".claude/bin/agents-eval.test.sh" "$TMP/out"'
    withheld_off lots
    check "lots off alone withholds .claude/bin/lot, not docs/lots.md, which specify and maestro read" \
        'grep -qxF ".claude/bin/lot" "$TMP/out" && ! grep -qxF "docs/lots.md" "$TMP/out"'
    withheld_off lots specify maestro
    check "lots, specify and maestro all off withhold both docs/lots.md and docs/agent-loop.md" \
        'grep -qxF "docs/lots.md" "$TMP/out" && grep -qxF "docs/agent-loop.md" "$TMP/out"'
    withheld_off --only specify
    check "specify on alone ships both docs/lots.md and docs/agent-loop.md (must remain allowed)" \
        '! grep -qxF "docs/lots.md" "$TMP/out" && ! grep -qxF "docs/agent-loop.md" "$TMP/out"'
    withheld_off terraform
    check "terraform off withholds .claude/bin/tf-apply, not docs/terraform.md" \
        'grep -qxF ".claude/bin/tf-apply" "$TMP/out" && ! grep -qxF "docs/terraform.md" "$TMP/out"'
    withheld_off codex
    check "codex off withholds docs/codex.md, and still ships codex-run and the plan hook (a modified registration would dangle)" \
        'grep -qxF "docs/codex.md" "$TMP/out" && ! grep -qxF ".claude/bin/codex-run" "$TMP/out" && ! grep -qxF ".claude/hooks/plan-challenge-gate.sh" "$TMP/out"'
    withheld_off maestro
    check "maestro off withholds the renumberer, the config checker and its schema, not agent-write-boundary (specify needs it) nor agent-migration-check" \
        'grep -qxF ".github/agent-migration-renumber" "$TMP/out" && grep -qxF ".github/scripts/maestro-config-check" "$TMP/out" && grep -qxF ".skeleton/maestro/schema.json" "$TMP/out" && ! grep -qxF ".github/agent-write-boundary" "$TMP/out" && ! grep -qxF ".github/agent-migration-check" "$TMP/out" && [ "$(wc -l < "$TMP/out")" -eq 3 ]'
    withheld_offs() {  # <module>...: what `features withheld` prints for the tracked tree with every named module off
        python3 -I - "$TMP/offs.json" "$ROOT/.skeleton/catalogue.json" "$@" <<'PY'
import json, sys
out, cat, *off = sys.argv[1:]
mods = json.load(open(cat, encoding="utf-8"))["modules"]
json.dump({"version": 3, "toolchain": {"profiles": {"base": []}},
           "features": {s: {"on": s not in off, "rev": m["rev"]} for s, m in mods.items()}}, open(out, "w"))
PY
        real withheld --config "$TMP/offs.json" < "$TMP/tree.lst"
    }
    SHARED_SCRIPTS='.github/scripts/spec-audit .github/scripts/spec-check .github/scripts/issue-edit .github/agent-write-boundary .github/agent-migration-check'
    all_in_out() { for f in "$@"; do grep -qxF "$f" "$TMP/out" || return 1; done; }
    none_in_out() { for f in "$@"; do ! grep -qxF "$f" "$TMP/out" || return 1; done; }
    withheld_offs specify maestro
    check "specify and maestro off withhold the five specify/maestro scripts, and keep agent-issue-brief and recap.py for the pipeline" \
        'all_in_out $SHARED_SCRIPTS && none_in_out .github/agent-issue-brief .github/scripts/recap.py'
    withheld_offs specify
    check "specify off alone withholds none of its scripts: Maestro still reads them (must remain allowed)" \
        'none_in_out $SHARED_SCRIPTS .github/agent-issue-brief .github/scripts/recap.py'
    withheld_offs maestro
    check "maestro off alone keeps its two checks for specify (must remain allowed)" \
        'none_in_out .github/agent-write-boundary .github/agent-migration-check'
    withheld_offs pipeline specify maestro
    check "pipeline, specify and maestro off withhold agent-issue-brief and recap.py with the rest" \
        'all_in_out $SHARED_SCRIPTS .github/agent-issue-brief .github/scripts/recap.py'
    withheld_offs pipeline specify
    check "pipeline and specify off keep recap.py and agent-issue-brief for Maestro (must remain allowed)" \
        'none_in_out .github/agent-issue-brief .github/scripts/recap.py'
    withheld_off release-tags
    check "release-tags off withholds docs/release-tags.md" 'grep -qxF "docs/release-tags.md" "$TMP/out"'
    withheld_off guards
    check "guards off still ships both hooks" '! grep -q "^.claude/hooks/" "$TMP/out"'
    check "guards off keeps docs/secret-dump-guard.md (must remain allowed)" '! grep -qxF "docs/secret-dump-guard.md" "$TMP/out"'
    real withheld --config "$TMP/absent.json" < "$TMP/tree.lst"
    check "every module on: no script is withheld, the renumberer included (must remain allowed)" '[ ! -s "$TMP/out" ]'
    check "the plan-challenge scenario names a script every project ships" \
        '! grep -q "\.claude/bin/lot" "$ROOT/.skeleton/eval/plan-challenge.json"'

    # --- the full-review suite in a tree that lacks a module ------------------------------------------
    # scratch_tree <dir> <module>...: a copy of the tracked tree as a project with those modules off would hold it
    # (its withheld files removed, AGENTS.md block composed, every tagged docs/*.md composed), the way the sync leaves one.
    scratch_tree() {
        local dir=$1; shift
        mkdir -p "$dir"
        tar -C "$ROOT" -cf - -T "$TMP/tree.lst" | tar -C "$dir" -xf -
        python3 -I - "$dir" "$ROOT/.skeleton/catalogue.json" "$@" <<'PY'
import glob, json, os, re, subprocess, sys
tree, cat, offs = sys.argv[1], sys.argv[2], sys.argv[3:]
mods = json.load(open(cat, encoding="utf-8"))["modules"]
on = {s: s not in offs for s in mods}
json.dump({"version": 3, "toolchain": {"profiles": {"base": []}},
           "features": {s: {"on": on[s], "rev": m["rev"]} for s, m in mods.items()}}, open(tree + "/.skeleton/project.json", "w"))
feats = " ".join(s for s in mods if on[s])
listing = subprocess.run(["find", ".", "-type", "f", "-not", "-path", "./.git/*"], cwd=tree, capture_output=True, text=True).stdout
listing = "\n".join(p[2:] for p in listing.split("\n") if p)
withheld = subprocess.run(["python3", "-I", tree + "/.skeleton/features", "withheld", "--config", tree + "/.skeleton/project.json"],
                          input=listing, capture_output=True, text=True)
if withheld.returncode != 0:
    sys.exit("features withheld failed: " + withheld.stderr[:200])
for path in withheld.stdout.split():
    os.remove(os.path.join(tree, path))
tag = re.compile(r" <!-- module:[!a-z0-9+-]+ -->\s*$", re.M)
for doc in sorted(glob.glob(tree + "/docs/*.md")):
    if not tag.search(open(doc, encoding="utf-8").read()):
        continue
    done = subprocess.run(["python3", "-I", tree + "/.skeleton/features", "compose-doc", "--config", tree + "/.skeleton/project.json", doc],
                          capture_output=True, text=True)
    if done.returncode != 0:
        sys.exit("compose-doc failed: " + done.stderr[:200])
    open(doc, "w", encoding="utf-8").write(done.stdout)
composed = subprocess.run(["python3", "-I", tree + "/.skeleton/agents-block", "compose", "--features", feats, tree + "/AGENTS.md"],
                          capture_output=True, text=True)
if composed.returncode != 0:
    sys.exit("agents-block compose failed: " + composed.stderr[:200])
block = composed.stdout
text = open(tree + "/AGENTS.md", encoding="utf-8").read()
head, rest = text.split("<!-- skeleton:begin", 1)
tail = rest.split("<!-- skeleton:end", 1)[1].split("\n", 1)[1]
open(tree + "/AGENTS.md", "w", encoding="utf-8").write(head + block + tail)
PY
        [ $? -eq 0 ] || nok "the scratch tree for $* was built (features withheld, compose-doc and agents-block compose all succeeded)"
    }
    # --- an off module's docs that no on module needs are withheld, and so is their index row -------------
    python3 -I - "$ROOT" > "$TMP/index.out" <<'PY'
import json, re, subprocess, sys
root = sys.argv[1]
mods = json.load(open(root + "/.skeleton/catalogue.json", encoding="utf-8"))["modules"]
def say(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
doc_module = {p: s for s, m in mods.items() for p in m["active"] if p.startswith("docs/") and p.endswith(".md")}
# A doc with readers (needed_by) has a row no single-module tag can express (the grammar has no OR): untagged.
shared = {p for m in mods.values() for p in m.get("needed_by", {}) if p in doc_module}
lines = open(root + "/docs/instructions.md", encoding="utf-8").read().split("\n")
start = next(i for i, l in enumerate(lines) if l.startswith("## The docs, one line each"))
end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("## ")), len(lines))
rows = {}
for l in lines[start:end]:
    m = re.match(r"\| `(docs/[^`]+\.md)` \|", l)
    if m:
        t = re.search(r" <!-- module:([!a-z0-9+-]+) -->\s*$", l)
        rows[m.group(1)] = t.group(1) if t else None
say(sorted(doc_module) == ["docs/agent-loop.md", "docs/agents-eval.md", "docs/codex.md", "docs/lots.md", "docs/release-tags.md"],
    "the docs in any module's active list are agent-loop, agents-eval, codex, lots and release-tags: docs/terraform.md and secret-dump-guard.md stay shipped")
say(shared == {"docs/lots.md", "docs/agent-loop.md"}, "docs/lots.md and docs/agent-loop.md are the docs with readers, and their rows stay untagged")
say(all(p in rows for p in doc_module), "every doc in a module's active list has a row in docs/instructions.md § The docs, one line each")
say(all(rows[p] == (None if p in shared else doc_module.get(p)) for p in rows),
    "a row of § The docs carries its module's line tag exactly when its doc is in that module's active list")
tracked = subprocess.run(["git", "-C", root, "ls-files", "*.md"], capture_output=True, text=True).stdout.split()
bad = []
for f in tracked:
    if f.startswith("docs/decisions/"):
        continue
    try:
        text = open(root + "/" + f, encoding="utf-8").read()
    except OSError:
        continue
    for target in re.findall(r"\]\(([^)\s]+)\)", text):
        if any(target.split("#")[0].endswith(d) for d in doc_module):
            bad.append(f + " -> " + target)
say(not bad, "no Markdown link outside docs/decisions/ names a doc in a module's active list" + (": " + ", ".join(bad) if bad else ""))
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; "FAIL "*) nok "${line#FAIL }" ;; *) echo "      ${line# }" ;; esac
    done < "$TMP/index.out"
    INSTR=$ROOT/docs/instructions.md
    withheld_off codex
    python3 -I "$FEATURES" compose-doc --config "$TMP/off-codex.json" "$INSTR" > "$TMP/composed-codex.md" 2>"$TMP/err"; rc=$?
    check "compose-doc on docs/instructions.md with codex off drops the docs/codex.md row and the codex floor line, and changes no other line" \
        '[ "$rc" -eq 0 ] && ! grep -qF "| \`docs/codex.md\` |" "$TMP/composed-codex.md" && grep -qF "| \`docs/agents-eval.md\` |" "$TMP/composed-codex.md" && ! grep -qF "pinned by \`.claude/bin/codex-run\`" "$TMP/composed-codex.md" && [ "$(diff <(sed -E "s/ <!-- module:[!a-z0-9+-]+ -->[[:space:]]*\$//" "$INSTR") "$TMP/composed-codex.md" | grep -c "^[<>]")" -eq 2 ]'
    python3 -I "$FEATURES" compose-doc --config "$TMP/absent.json" "$INSTR" > "$TMP/composed-all.md" 2>"$TMP/err"; rc=$?
    check "compose-doc on docs/instructions.md with every module on keeps every row, the tags stripped and nothing else changed (must remain allowed)" \
        '[ "$rc" -eq 0 ] && ! grep -q " <!-- module:[!a-z0-9+-]* -->[[:space:]]*\$" "$TMP/composed-all.md" && cmp -s "$TMP/composed-all.md" <(sed -E "s/ <!-- module:[!a-z0-9+-]+ -->[[:space:]]*\$//" "$INSTR")'
    TREE=$TMP/tree-three-docs-off
    scratch_tree "$TREE" codex agents-eval release-tags
    check "the scratch tree with codex, agents-eval and release-tags off lacks their three docs and their index rows" \
        '[ ! -e "$TREE/docs/codex.md" ] && [ ! -e "$TREE/docs/agents-eval.md" ] && [ ! -e "$TREE/docs/release-tags.md" ] && ! grep -qE "^\| \`docs/(codex|agents-eval|release-tags)\.md\` \|" "$TREE/docs/instructions.md" && grep -qF "| \`docs/terraform.md\` |" "$TREE/docs/instructions.md"'
    git -C "$TREE" init -q && git -C "$TREE" add -A
    (cd "$TREE" && bash .claude/bin/docs-check > "$TMP/dc-three.out" 2>&1); rc=$?
    check "docs-check passes in that tree" '[ "$rc" -eq 0 ]'
    [ "$rc" -eq 0 ] || grep FAIL "$TMP/dc-three.out" | sed 's/^/      /'
    check "…and the agent-loop pointer into docs/release-tags.md is path-qualified, so nothing dangles" \
        '! grep -qF "dangling pointer: § Tags only, with a merge lock" "$TMP/dc-three.out"'
    TREE=$TMP/tree-lots-docs-off
    scratch_tree "$TREE" lots specify maestro
    check "the scratch tree with lots, specify and maestro off lacks docs/lots.md and docs/agent-loop.md" \
        '[ ! -e "$TREE/docs/lots.md" ] && [ ! -e "$TREE/docs/agent-loop.md" ]'
    git -C "$TREE" init -q && git -C "$TREE" add -A
    (cd "$TREE" && bash .claude/bin/docs-check > "$TMP/dc-lots.out" 2>&1); rc=$?
    check "docs-check passes in that tree" '[ "$rc" -eq 0 ]'
    [ "$rc" -eq 0 ] || grep FAIL "$TMP/dc-lots.out" | sed 's/^/      /'

    for off in pipeline review model-routing; do
        TREE=$TMP/tree-$off
        scratch_tree "$TREE" "$off"
        check "the scratch tree for $off really lacks the module's active file" \
            'case "$off" in pipeline) [ ! -e "$TREE/.claude/skills/land/SKILL.md" ] ;; review) [ ! -e "$TREE/.claude/agents/oss-reviewer.md" ] ;; *) grep -A2 -x "## Model routing .*" "$TREE/AGENTS.md" | grep -qF "Off in this project: module \`model-routing\`" ;; esac'
        bash "$TREE/.claude/skills/full-review/full-review.test.sh" > "$TMP/fr-$off.out" 2>&1; rc=$?
        check "full-review.test.sh passes in a tree without the $off module" '[ "$rc" -eq 0 ]'
        [ "$rc" -eq 0 ] || grep FAIL "$TMP/fr-$off.out" | sed 's/^/      /'
    done
    # A suite that ships with a module's dormant files runs in projects where the module is off: its AGENTS.md
    # reads must follow the composed block. Each pair is <module off> <suite that reads AGENTS.md>.
    for pair in "codex .claude/hooks/plan-challenge-gate.test.sh" "lots .claude/bin/lot.test.sh" \
                "specify .github/agent-issue-brief.test.sh" "maestro .github/agent-issue-brief.test.sh"; do
        off=${pair%% *}; suite=${pair#* }
        TREE=$TMP/dormant-$off
        scratch_tree "$TREE" "$off"
        check "the scratch tree for $off holds $suite, which stays dormant" '[ -f "$TREE/$suite" ]'
        if [ "$off" = lots ]; then
            # The launcher is withheld, so its sibling suite has nothing to run: it runs with the module on (its own target).
            check "the scratch tree for lots lacks the launcher .claude/bin/lot its suite runs" '[ ! -e "$TREE/.claude/bin/lot" ]'
            continue
        fi
        (cd "$TREE" && bash "$suite" > "$TMP/dormant-$off.out" 2>&1); rc=$?
        check "$suite passes in a tree without the $off module" '[ "$rc" -eq 0 ]'
        [ "$rc" -eq 0 ] || grep FAIL "$TMP/dormant-$off.out" | sed 's/^/      /'
    done
    # …and still refuses where the rule is on but its marker is gone (must remain refused).
    TREE=$TMP/plan-marker-gone
    scratch_tree "$TREE" gamma-none
    grep -v 'rule:plan-challenge ' "$TREE/AGENTS.md" > "$TREE/AGENTS.md.new" && mv "$TREE/AGENTS.md.new" "$TREE/AGENTS.md"
    (cd "$TREE" && bash .claude/hooks/plan-challenge-gate.test.sh > "$TMP/marker-gone.out" 2>&1); rc=$?
    check "plan-challenge-gate.test.sh still fails where the rule is on and its marker line is deleted (must remain refused)" \
        '[ "$rc" -ne 0 ] && grep -qF "marker is missing from AGENTS.md" "$TMP/marker-gone.out"'
    check "the plan-challenge pin lives in the codex-owned suite, not in full-review.test.sh" \
        '! grep -q "rule:plan-challenge" "$ROOT/.claude/skills/full-review/full-review.test.sh" && grep -q "rule:plan-challenge" "$ROOT/.claude/hooks/plan-challenge-gate.test.sh"'

    # --- specify without Maestro, and Maestro without specify, end to end in a scratch tree -------------
    # A lot body owning README.md, with the tier line and the size line a body carries.
    printf '## Brief\n\nExpected minimum reviewer tier: Sonnet — a README edit\nExpected size: ~10 implement minutes, ~10 production lines\n\n### Owns\n- README.md\n' > "$TMP/lot-body.md"
    git_scratch() {  # <tree>: a repository of the tree as it stands, hooks off, no maestro config committed
        rm -rf "$1/.maestro.yml" "$1/.github/agent-migrations"
        git -C "$1" init -q && git -C "$1" add -A &&
            git -C "$1" -c core.hooksPath=/dev/null -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm scratch
    }
    TREE=$TMP/tree-maestro-off; scratch_tree "$TREE" maestro; git_scratch "$TREE"
    (cd "$TREE" && .github/scripts/spec-audit --ref HEAD --standalone "$TMP/lot-body.md" > "$TMP/audit-off.out" 2>&1); rc=$?
    check "maestro off, specify on, no .maestro.yml: spec-audit accepts a lot body, with no config-invalid" \
        '[ "$rc" -eq 0 ] && ! grep -qF config-invalid "$TMP/audit-off.out"'
    [ "$rc" -eq 0 ] || sed 's/^/      /' "$TMP/audit-off.out"
    (cd "$TREE" && bash .claude/skills/specify/specify.test.sh > "$TMP/specify-off.out" 2>&1); rc=$?
    check "specify.test.sh passes in the tree without the maestro module" '[ "$rc" -eq 0 ]'
    [ "$rc" -eq 0 ] || grep FAIL "$TMP/specify-off.out" | sed 's/^/      /'
    check "the maestro-off tree's composed block holds no maestro: and still names /specify" \
        '! grep -qF "maestro:" "$TREE/AGENTS.md" && grep -qF "/specify" "$TREE/AGENTS.md"'
    TREE=$TMP/tree-specify-off; scratch_tree "$TREE" specify; git_scratch "$TREE"
    (cd "$TREE" && .github/scripts/spec-audit --ref HEAD --standalone "$TMP/lot-body.md" > "$TMP/audit-on.out" 2>&1); rc=$?
    check "maestro on, specify off, no .maestro.yml: the same call passes, Maestro deciding eligibility at admission" \
        '[ "$rc" -eq 0 ] && grep -qF "Maestro decides eligibility at admission" "$TMP/audit-on.out" && ! grep -qF config-invalid "$TMP/audit-on.out"'
    check "the specify-off tree's composed block names no /specify and still names make spec-check" \
        '! grep -qF "/specify" "$TREE/AGENTS.md" && grep -qF "make spec-check" "$TREE/AGENTS.md"'
    check "the specify-off tree really lacks the skill and keeps the audit script" \
        '[ ! -e "$TREE/.claude/skills/specify/SKILL.md" ] && [ -f "$TREE/.github/scripts/spec-audit" ]'

    # --- defaults ----------------------------------------------------------------------------------
    real questions --project "$TMP/empty" --format json
    check "questions pre-fills oss-audit and artifact-port on for a project with no answer" \
        'python3 -I -c "
import json,sys; m={x[\"slug\"]: x for x in json.load(open(sys.argv[1]))[\"modules\"]}
assert all(m[s][\"prefill\"][\"answer\"] is True and m[s][\"prefill\"][\"source\"] == \"default\" for s in (\"oss-audit\", \"artifact-port\"))
assert m[\"agents-eval\"][\"prefill\"][\"answer\"] is False
assert m[\"model-routing\"][\"prefill\"][\"answer\"] is True and m[\"model-routing\"][\"prefill\"][\"source\"] == \"default\"
assert m[\"specify\"][\"prefill\"][\"answer\"] is True and m[\"specify\"][\"prefill\"][\"source\"] == \"default\"
assert m[\"maestro\"][\"prefill\"][\"answer\"] is False and m[\"maestro\"][\"prefill\"][\"source\"] == \"default\"" "$TMP/out"'
    mkdir -p "$TMP/answered/.skeleton"
    printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"oss-audit": {"on": false, "rev": 1}, "artifact-port": {"on": false, "rev": 1}, "maestro": {"on": true, "rev": 1}}}\n' > "$TMP/answered/.skeleton/project.json"
    real questions --project "$TMP/answered" --format json
    check "…and leaves a module the project answered off untouched (must remain allowed)" \
        'python3 -I -c "
import json,sys; m={x[\"slug\"]: x for x in json.load(open(sys.argv[1]))[\"modules\"]}
assert all(m[s][\"prefill\"] == {\"answer\": False, \"today\": \"non\", \"signal\": \"réponse enregistrée\", \"source\": \"stored\"} and m[s][\"status\"] == \"inchangé\" for s in (\"oss-audit\", \"artifact-port\"))
assert m[\"maestro\"][\"prefill\"][\"answer\"] is True and m[\"maestro\"][\"prefill\"][\"source\"] == \"stored\"" "$TMP/out"'
    # A json-key signal reads .skeleton/project.json. With no lock it proves nothing while that file is one the
    # skeleton shipped (a template copy holds the skeleton's own); the project's own file keeps its signal.
    SKF=$TMP/skf; mkdir -p "$SKF/.skeleton"
    cp "$ROOT/.skeleton/features" "$ROOT/.skeleton/catalogue.json" "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$SKF/.skeleton/"
    SKF_V1='{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"skip_pull_requests": true}}'
    SKF_V2='{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"skip_pull_requests": true, "kinds": ["staging"]}}'
    printf '%s\n' "$SKF_V1" > "$SKF/.skeleton/project.json"
    git -C "$SKF" init -q && git -C "$SKF" add -A && git -C "$SKF" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm v1
    printf '%s\n' "$SKF_V2" > "$SKF/.skeleton/project.json"
    git -C "$SKF" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qam v2
    skf_fill() {  # <project dir> → "<answer>/<source>" of release-tags
        python3 -I "$SKF/.skeleton/features" questions --project "$1" --format json >"$TMP/out" 2>"$TMP/err" || { echo "refused"; return; }
        python3 -I -c 'import json,sys; m={x["slug"]: x["prefill"] for x in json.load(open(sys.argv[1]))["modules"]}; print(" ".join("%s/%s" % (m[s]["answer"], m[s]["source"]) for s in ("release-tags",)))' "$TMP/out"
    }
    skf_project() {  # <name> <json> [lock]
        rm -rf "$TMP/$1"; mkdir -p "$TMP/$1/.skeleton"; printf '%s\n' "$2" > "$TMP/$1/.skeleton/project.json"
        [ -z "${3:-}" ] || printf 'source %040d\n' 0 > "$TMP/$1/.skeleton/lock"
    }
    skf_project jc-cur "$SKF_V2"
    check "pre-fill: with no lock, the skeleton's own project.json (its current version) is no signal, the default stands" \
        '[ "$(skf_fill "$TMP/jc-cur")" = "False/default" ]'
    skf_project jc-old "$SKF_V1"
    check "…nor a version it shipped earlier, a template copy made at an older commit" \
        '[ "$(skf_fill "$TMP/jc-old")" = "False/default" ]'
    skf_project jc-own '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"skip_pull_requests": true}, "mine": 1}'
    check "pre-fill: with no lock, a project.json of the project's own with those blocks keeps its strong signal, yes (must remain allowed)" \
        '[ "$(skf_fill "$TMP/jc-own")" = "True/strong" ]'
    skf_project jc-lock "$SKF_V2" lock
    check "…and with a lock the skeleton's own bytes are the project's file, so the signal counts (must remain allowed)" \
        '[ "$(skf_fill "$TMP/jc-lock")" = "True/strong" ]'
    skf_project jc-stored '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"skip_pull_requests": true}, "features": {"release-tags": {"on": true, "rev": 1}}}'
    check "…and with no lock a stored answer is still stored (must remain allowed)" \
        '[ "$(skf_fill "$TMP/jc-stored")" = "True/stored" ]'
    python3 -I "$SKF/.skeleton/features" questions --project "$TMP/jc-cur" --skeleton-root "$TMP/no-such-skeleton" --format json >"$TMP/out" 2>"$TMP/err"; rc=$?
    check "a skeleton root that is no checkout cannot say a file is the skeleton's, so the signal stays (must remain allowed)" \
        '[ "$rc" -eq 0 ] && python3 -I -c "import json,sys; m={x[\"slug\"]: x for x in json.load(open(sys.argv[1]))[\"modules\"]}; sys.exit(0 if m[\"release-tags\"][\"prefill\"][\"source\"] == \"strong\" else 1)" "$TMP/out"'
    # A relative --project is the project's, never the skeleton's file at the same relative path; a skeleton root that
    # is the project itself cannot say what was shipped, so a block the project holds is never pre-filled off by a guess.
    (cd "$TMP/jc-own" && python3 -I "$SKF/.skeleton/features" questions --project . --format json >"$TMP/out" 2>"$TMP/err")
    check "pre-fill: --project . from inside a lockless project holding its own release_tags keeps the strong signal" \
        'python3 -I -c "import json,sys; m={x[\"slug\"]: x[\"prefill\"] for x in json.load(open(sys.argv[1]))[\"modules\"]}; sys.exit(0 if (m[\"release-tags\"][\"answer\"], m[\"release-tags\"][\"source\"]) == (True, \"strong\") else 1)" "$TMP/out"'
    (cd "$TMP/jc-cur" && python3 -I "$SKF/.skeleton/features" questions --project . --format json >"$TMP/out" 2>"$TMP/err")
    check "…while --project . holding the skeleton's own file, a real separate skeleton root, is still no signal (must remain allowed)" \
        'python3 -I -c "import json,sys; m={x[\"slug\"]: x[\"prefill\"] for x in json.load(open(sys.argv[1]))[\"modules\"]}; sys.exit(0 if (m[\"release-tags\"][\"answer\"], m[\"release-tags\"][\"source\"]) == (False, \"default\") else 1)" "$TMP/out"'
    rm -rf "$TMP/tcopy"; mkdir -p "$TMP/tcopy"; git -C "$SKF" archive HEAD | tar -xf - -C "$TMP/tcopy"
    git -C "$TMP/tcopy" init -q && git -C "$TMP/tcopy" add -A && git -C "$TMP/tcopy" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm copy
    (cd "$TMP/tcopy" && python3 -I .skeleton/features questions --project . --format json >"$TMP/out" 2>"$TMP/err")
    check "pre-fill: a template copy running its own script on itself cannot tell what was shipped, so its release_tags block keeps the strong signal" \
        'python3 -I -c "import json,sys; m={x[\"slug\"]: x[\"prefill\"] for x in json.load(open(sys.argv[1]))[\"modules\"]}; sys.exit(0 if (m[\"release-tags\"][\"answer\"], m[\"release-tags\"][\"source\"]) == (True, \"strong\") else 1)" "$TMP/out"'
    # One rule for "has a lock": a regular file with a source line, as the sync's first-sync test reads it.
    for shape in empty sourceless link; do
        skf_project "jc-$shape" "$SKF_V2"
        case "$shape" in
            empty) : > "$TMP/jc-$shape/.skeleton/lock" ;;
            sourceless) printf '# header\n' > "$TMP/jc-$shape/.skeleton/lock" ;;
            link) printf 'source %040d\n' 0 > "$TMP/jc-link-target"; ln -s "$TMP/jc-link-target" "$TMP/jc-$shape/.skeleton/lock" ;;
        esac
        check "pre-fill: a lock that is $shape is no lock, so the skeleton's own file is still no signal" \
            '[ "$(skf_fill "$TMP/jc-$shape")" = "False/default" ]'
    done
    real questions --project "$TMP/empty" --format text
    check "the card shows the example line, after what the module installs" \
        '[ "$(grep -c "^Par exemple : " "$TMP/out")" -eq "$NMOD" ] && grep -A1 "^Ce que ça installe : " "$TMP/out" | grep -q "^Par exemple : "'

    # --- the README table ------------------------------------------------------------------------------
    # readme_table_check <root>: prints ok/FAIL lines; a missing table is a failure, never silence.
    readme_table_check() {
        python3 -I - "$1" > "$TMP/readme.out" <<'PY'
import json, re, sys
root = sys.argv[1]
mods = json.load(open(root + "/.skeleton/catalogue.json", encoding="utf-8"))["modules"]
lines = open(root + "/README.md", encoding="utf-8").read().split("\n")
head = next((i for i, l in enumerate(lines) if l.startswith("| Module |")), None)
if head is None:
    print("FAIL the README has no module table (a row starting \"| Module |\")")
    sys.exit(1)
cells = lambda l: [c.strip() for c in l.strip().strip("|").split("|")]
header = cells(lines[head])
rows = []
for l in lines[head + 2:]:
    if not l.startswith("|"):
        break
    rows.append(cells(l))
failed = []
def say(ok, what):
    print(("ok   " if ok else "FAIL ") + what)
    if not ok:
        failed.append(what)
say(header == ["Module", "What it does, in plain words", "Example", "Default"], "the README module table's columns are Module, What it does, Example, Default (got %s)" % header)
say(sorted(r[0] for r in rows) == sorted("`%s`" % s for s in mods), "the README table has exactly one row per module of the catalogue")
say(all(len(r) == 4 and r[2] for r in rows), "every row holds an example")
say([r[0] for r in rows[-2:]] == ["`release-tags`", "`agents-eval`"], "the README table ends with release-tags, then agents-eval")
order = [r[0] for r in rows]
say("`specify`" in order and "`maestro`" in order and order.index("`specify`") + 1 == order.index("`maestro`"),
    "the specify row sits immediately before the maestro row")
say(all(r[3] == "on" for r in rows if r[0] == "`specify`") and all(r[3] == "**off**" for r in rows if r[0] == "`maestro`"),
    "specify's Default cell reads on and maestro's reads **off**")
say(all(r[3] == ("on" if mods[r[0].strip("`")]["default"] else "**off**") for r in rows if r[0].strip("`") in mods),
    "the Default column is each module's default")
sys.exit(1 if failed else 0)
PY
        readme_rc=$?
        while IFS= read -r line; do
            case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
        done < "$TMP/readme.out"
        if [ "$readme_rc" -ne 0 ] && ! grep -q '^FAIL' "$TMP/readme.out"; then nok "the README table check exited $readme_rc without a verdict"; fi
        return "$readme_rc"
    }
    readme_table_check "$ROOT"
    # A README without the table must fail the check: stub tree holding the real catalogue and the README minus its table.
    mkdir -p "$TMP/notable/.skeleton"
    cp "$ROOT/.skeleton/catalogue.json" "$TMP/notable/.skeleton/"
    grep -v '^| ' "$ROOT/README.md" > "$TMP/notable/README.md"
    pass_before=$pass; fail_before=$fail
    readme_table_check "$TMP/notable" >/dev/null; notable_rc=$?
    pass=$pass_before; fail=$fail_before
    check "the README table check fails when the README has no module table (must be refused)" '[ "$notable_rc" -ne 0 ]'
    # A README whose last two rows swap, or that keeps a Needs column, must fail the check (must remain refused).
    mkdir -p "$TMP/swapped" "$TMP/needs"
    mkdir -p "$TMP/swapped/.skeleton"; cp "$ROOT/.skeleton/catalogue.json" "$TMP/swapped/.skeleton/"
    mkdir -p "$TMP/needs/.skeleton"; cp "$ROOT/.skeleton/catalogue.json" "$TMP/needs/.skeleton/"
    python3 -I - "$ROOT/README.md" "$TMP/swapped/README.md" "$TMP/needs/README.md" <<'PY'
import sys
lines = open(sys.argv[1], encoding="utf-8").read().split("\n")
rows = [i for i, l in enumerate(lines) if l.startswith("| `")]
a, b = next(i for i in rows if lines[i].startswith("| `release-tags`")), next(i for i in rows if lines[i].startswith("| `agents-eval`"))
swapped = list(lines); swapped[a], swapped[b] = lines[b], lines[a]
open(sys.argv[2], "w", encoding="utf-8").write("\n".join(swapped))
head = next(i for i, l in enumerate(lines) if l.startswith("| Module |"))
needs = list(lines); needs[head] = "| Module | What it does, in plain words | Example | Needs | Default |"
for i in rows:
    cells = needs[i].rstrip("|").split("|")
    needs[i] = "|".join(cells[:-1]) + "| |" + cells[-1] + "|"
open(sys.argv[3], "w", encoding="utf-8").write("\n".join(needs))
PY
    for variant in swapped needs; do
        pass_before=$pass; fail_before=$fail
        readme_table_check "$TMP/$variant" >/dev/null; variant_rc=$?
        pass=$pass_before; fail=$fail_before
        check "the README table check fails for a README that is $variant (must be refused)" '[ "$variant_rc" -ne 0 ]'
    done
    check "docs/standards.md: the issue tier rule is a level-2 section after Reviewer tiers, with its pinned sentence" \
        'python3 -I -c '"'"'import re,sys; t=open(sys.argv[1],encoding="utf-8").read(); h=[l for l in t.split("\n") if l.startswith("#")]; i=h.index("## Reviewer tiers"); sys.exit(not (h[i+1]=="## The expected minimum tier an issue carries" and "the higher of the line and the tier the real diff earns" in re.sub(r"\s+"," ",t)))'"'"' "$ROOT/docs/standards.md"'
else
    echo "  skip the real catalogue against the tree: not the skeleton (.github/scripts/is-skeleton)"
fi

echo "skeleton features: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
