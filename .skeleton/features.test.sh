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
         "quotidien": "rien de neuf", "si_non": "rien ne casse", "cout": "un peu", "benefice": "beaucoup.",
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
check "check refuses a features block in a file older than version 3" '[ "$rc" -eq 1 ] && grep -qF "needs \`version\` 3" "$TMP/err"'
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
Au quotidien : rien de neuf
Si vous dites non : rien ne casse
Coût : un peu · Bénéfice : beaucoup.
Recommandé : oui, parce que.
Aujourd'hui : inconnu (à confirmer)

[nouveau] beta
Bêta — l'accroche de Bêta
C'est quoi : ce que fait Bêta. Une deuxième phrase.
Ce que ça installe : des fichiers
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
say(list(c) == ["pipeline", "conventions", "tdd", "review", "codex", "lots", "maestro", "guards", "terraform",
                "post-deploy", "release-tags", "previews", "agents-eval", "artifact-port", "oss-audit", "codegraph", "ecc"],
    "the real catalogue holds the 17 modules, in the order they are asked")
want = {"review": ["pipeline"], "codex": ["review"], "lots": ["pipeline"], "maestro": ["pipeline"],
        "post-deploy": ["pipeline"], "artifact-port": ["pipeline"], "previews": ["terraform"],
        "oss-audit": ["review"]}
say({s: m["requires"] for s, m in c.items() if m["requires"]} == want, "the real catalogue's requires are the amended table")
say(all("Nécessite" not in m["recommande_pourquoi"] for m in c.values()),
    "no card stores its dependency sentence: it is generated from requires")
say({s: m["rev"] for s, m in c.items() if m["rev"] != 1} == {"pipeline": 2, "previews": 2, "tdd": 2},
    "pipeline and previews are at rev 2 (their workflows became active), tdd at 2 (no-flaky-tests), every other at rev 1")
say(all(p in m["active"] for m in c.values() for p in m["files"] if p.startswith(".github/workflows/")),
    "every GitHub workflow a module owns is active: off, it is withheld like a skill")
say([s for s, m in c.items() if not m["recommande"]] == ["release-tags", "previews", "agents-eval", "artifact-port", "oss-audit"],
    "release-tags, previews, agents-eval, artifact-port and oss-audit are the modules not recommended")
say(c["release-tags"]["requires"] == [] and c["release-tags"]["active"] == [".github/scripts/ci-tag*"]
    and c["release-tags"]["files"] == [".github/scripts/ci-tag*", "docs/release-tags.md"],
    "release-tags requires nothing, and its active and files are the script and its suite, then the doc")
PY
    while IFS= read -r line; do
        case "$line" in "ok   "*) ok "${line#ok   }" ;; *) nok "${line#FAIL }" ;; esac
    done < "$TMP/real.out"
    mkdir -p "$TMP/empty"
    real questions --project "$TMP/empty"
    check "questions renders all 17 real cards for an empty project" \
        '[ "$rc" -eq 0 ] && [ "$(grep -c "^C'"'"'est quoi : " "$TMP/out")" -eq 17 ]'
    real selected --config "$TMP/absent.json"
    check "selected on the real catalogue with nothing stored prints core and the 17 modules" \
        '[ "$rc" -eq 0 ] && [ "$(wc -w < "$TMP/out")" -eq 18 ] && [ "$(cut -d" " -f1 "$TMP/out")" = core ]'
    real describe release-tags
    check "describe release-tags: the script and its suite active, the doc dormant, one region holding the rule" \
        '[ "$rc" -eq 0 ] && python3 -I -c '"'"'import json,sys; d=json.load(open(sys.argv[1]))["projection"]; a=d["agents"]; sys.exit(not (d["active"]==[".github/scripts/ci-tag",".github/scripts/ci-tag.test.sh"] and d["files"]==d["active"]+["docs/release-tags.md"] and len(a)==1 and a[0]["expr"]=="release-tags" and "never move or delete" in a[0]["text"]))'"'"' "$TMP/out"'
    real describe post-deploy
    check "describe post-deploy keeps its two regions, the Project field and the runbook rule, which the adjacent region does not absorb" \
        '[ "$rc" -eq 0 ] && python3 -I -c '"'"'import json,sys; a=json.load(open(sys.argv[1]))["projection"]["agents"]; sys.exit(not (len(a)==2 and all("Post-deploy runbook" in r["text"] for r in a) and not any("release tag" in r["text"] for r in a)))'"'"' "$TMP/out"'
    # oss-audit is prose only: a validator or an evaluation tree coming back would need its own suite and owner.
    SUITES_BLOCK=$(awk '/^HARNESS_SUITES =/ { on = 1 } on { print } on && !/\\$/ { exit }' "$ROOT/skeleton.mk")
    check "HARNESS_SUITES names no oss-audit suite" \
        '! grep -qF "oss-audit" <<<"$SUITES_BLOCK"'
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
else
    echo "  skip the real catalogue against the tree: not the skeleton (.github/scripts/is-skeleton)"
fi

echo "skeleton features: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
