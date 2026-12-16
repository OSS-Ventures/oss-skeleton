#!/bin/bash
# modules — one part of the self-check for .skeleton/sync; the helpers are in sync.test.lib.sh.
# Run: bash .skeleton/sync-modules.test.sh

source "$(dirname "${BASH_SOURCE[0]}")/sync.test.lib.sh"

echo "skeleton sync (modules)"

# --- modules: .skeleton/features, withheld files, the composed block --------
# The catalogue's CLI, agents-block and settings-merge are other lots'; these
# are stubs keeping their seams (docs/sync.md § Modules) and logging each call.
# The sync must code against those seams only, so a stub is all it may need.
write_module_stubs() {  # <skeleton .skeleton dir>
    cat > "$1/features" <<'EOF'
import fnmatch, json, os, sys
args = sys.argv[1:]
cmd = args.pop(0)
opts, rest = {}, []
while args:
    a = args.pop(0)
    if a.startswith("--") and a != "--":
        opts[a] = args.pop(0) if a not in ("--",) else None
    else:
        rest.append(a)
with open(os.environ.get("STUB_LOG", os.devnull), "a") as log:
    log.write("features " + cmd + " " + " ".join(f"{k} {v}" for k, v in opts.items()) + "\n")
here = os.path.dirname(os.path.abspath(sys.argv[0]))
cat = json.load(open(opts.get("--catalogue", os.path.join(here, "catalogue.json"))))["modules"]
cfg = json.load(open(opts.get("--config", ".skeleton/project.json")))
feats = cfg.get("features")
slugs = sorted(cat)
def on(s):
    return feats is None or feats.get(s, {}).get("on", False)
def check():
    if feats is not None and set(feats) - set(slugs):
        sys.exit("features: unknown module in the block")
    for s in slugs:
        for r in cat[s].get("requires", []):
            if feats is not None and (s not in feats or r not in feats):
                continue
            if on(s) and not on(r):
                sys.exit(f"« {s} » nécessite « {r} », désactivé : activez {r} ou désactivez {s}.")
if cmd == "check":
    check()
elif cmd == "selected":
    check()
    print(" ".join(["core"] + [s for s in slugs if on(s)]))
elif cmd == "pending":
    for s in slugs:
        if feats is None or s not in feats:
            print(s + "\tnew")
elif cmd == "questions":
    for s in slugs:
        if feats is None or s not in feats:
            print(f"Question: {s} ?")
elif cmd == "apply":
    ans = json.load(open(opts["--answers"]))
    if sorted(ans) != slugs or not all(isinstance(v, bool) for v in ans.values()):
        sys.exit("features: the answers file must hold every module, true or false")
    cfg["features"] = {s: {"on": ans[s], "rev": 1} for s in slugs}
    with open(opts["--config"], "w") as out:  # in place, as the real apply writes
        out.write(json.dumps(cfg, indent=2) + "\n")
elif cmd == "withheld":
    for p in sys.stdin.read().splitlines():
        for s in slugs:
            kept = lambda a: any(on(r) for r in cat[s].get("needed_by", {}).get(a, []))
            if not on(s) and any(p.startswith(a) if a.endswith("/") else fnmatch.fnmatchcase(p, a) for a in cat[s].get("active", []) if not kept(a)):
                print(p)
elif cmd == "compose-doc":
    if os.environ.get("STUB_COMPOSE_FAIL"):
        sys.exit("features: " + rest[0] + ":1: stub composition failure")
    import re
    onset = ["core"] + [s for s in slugs if on(s)]
    for l in open(rest[0]).read().splitlines(True):
        t = re.match(r"(.*\S) <!-- module:(\S+) -->(\r?\n?)$", l)
        if not t:
            sys.stdout.write(l)
        elif t.group(2) in onset:
            sys.stdout.write(t.group(1) + t.group(3))
else:
    sys.exit("features: unknown subcommand " + cmd)
EOF
    cat > "$1/agents-block" <<'EOF'
#!/usr/bin/env python3
import os, re, sys
cmd, flag, on, path = sys.argv[1:5]
with open(os.environ.get("STUB_LOG", os.devnull), "a") as log:
    log.write(f"agents-block {cmd} {flag} {on}\n")
on = on.split()
lines = open(path).read().splitlines()
b = next(i for i, l in enumerate(lines) if l.startswith("<!-- skeleton:begin"))
e = next(i for i, l in enumerate(lines) if l.startswith("<!-- skeleton:end"))
part = lines[b:e + 1] if cmd == "compose" else lines[1:b]
keep = True
for l in part:
    m = re.match(r"<!-- module:(\S+) -->$", l)
    if m:
        keep = m.group(1) in on
        continue
    if l == "<!-- /module -->":
        keep = True
        continue
    t = re.match(r"(.*) <!-- module:(\S+) -->$", l)
    if t:
        if keep and t.group(2) in on:
            print(t.group(1))
        continue
    if keep:
        print(l)
EOF
    chmod +x "$1/agents-block"
    write_module_settings_stub "$1"
    printf '%s\n' '{"version": 1, "modules": {
  "codex":  {"requires": ["review"], "active": ["tools/codex/skill.md", "tools/config.json"], "files": ["tools/codex/"]},
  "review": {"requires": [], "active": ["tools/review.md"], "files": ["tools/review.md"]},
  "lots":   {"requires": [], "active": [], "files": []}}}' > "$1/catalogue.json"
}
# settings-merge with a codex module block (MODCODEX): required while codex is
# on, or when no --features says otherwise; removed, and said, once it is off.
write_module_settings_stub() {  # <dir>
    cat > "$1/settings-merge" <<'EOF'
#!/bin/bash
echo "settings-merge $*" >> "${STUB_LOG:-/dev/null}"
check=0 features=""
while [ $# -gt 2 ]; do
    case "$1" in --check) check=1; shift ;; --features) features=$2; shift 2 ;; --lift) shift 2 ;; *) break ;; esac
done
off=0; [ -n "$features" ] && case ",$features," in *,codex,*) ;; *) off=1 ;; esac
# --check exits 1 on anything to add or remove; a merge prints the result.
if [ "$check" = 1 ]; then
    grep -q '"required"' "$2" || { echo "missing: required"; exit 1; }
    [ "$off" = 1 ] && grep -q MODCODEX "$2" && { echo "off module entry: MODCODEX"; exit 1; }
    [ "$off" = 0 ] && ! grep -q MODCODEX "$2" && { echo "missing: MODCODEX"; exit 1; }
    exit 0
fi
if [ "$off" = 1 ]; then grep -v MODCODEX "$2"; else cat "$2"; fi | grep -v '^// merged'
grep -q '"required"' "$2" || echo '"required"'
if [ "$off" = 1 ]; then grep -q MODCODEX "$2" && echo "settings-merge: removed hooks entry MODCODEX of module codex, which is off" >&2
elif ! grep -q MODCODEX "$2"; then echo '"MODCODEX"'; fi
echo '// merged'
EOF
    chmod +x "$1/settings-merge"
}

# The plain skeleton plus a module's files, a seeded project.json, merged
# settings and a project-fields stub — no catalogue yet: the files a skeleton
# before modules ships too.
make_mod_base() {
    make_skeleton
    local s=$TMP/skel
    mkdir -p "$s/tools/codex" "$s/.claude" "$s/.github/scripts"
    printf 'codex skill v1\n' > "$s/tools/codex/skill.md"
    printf 'echo dormant\n' > "$s/tools/codex/dormant.sh"
    printf 'review agent\n' > "$s/tools/review.md"
    printf '{"version": 3, "toolchain": {"profiles": {"base": []}}}\n' > "$s/.skeleton/project.json"
    mkdir -p "$s/.skeleton/seeded" && cp "$s/.skeleton/project.json" "$s/.skeleton/seeded/project.json"
    printf '{"skeleton": "settings", "required": 1}\n' > "$s/.claude/settings.json"
    printf '{"permissions": {}}\n' > "$s/.skeleton/required-settings.json"
    write_module_settings_stub "$s/.skeleton"
    cat > "$s/.github/scripts/project-fields" <<'EOF'
import os, sys
with open(os.environ.get("STUB_LOG", os.devnull), "a") as log:
    log.write("project-fields " + " ".join(sys.argv[1:]) + "\n")
EOF
    printf 'owned .github/\nseeded .skeleton/project.json\nmerged-settings .claude/settings.json\n' >> "$s/.skeleton/manifest"
    commit_all "$s"
}
# …then the catalogue, its CLI and the composition helper, and a block with a
# codex region.
add_modules() {
    write_module_stubs "$TMP/skel/.skeleton"
    commit_all "$TMP/skel"
}
add_codex_region() {
    printf '# AGENTS.md\n\n## Project\n\n<stack>\n- **Codex floor**: `<x>` <!-- module:codex -->\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- module:codex -->\ncodex rule\n<!-- /module -->\n<!-- skeleton:end -->\n' \
        > "$TMP/skel/AGENTS.md"
    commit_all "$TMP/skel"
}
make_mod_skeleton() { make_mod_base; add_modules; add_codex_region; }
answers() {  # <file> <codex> <review> <lots>
    printf '{"codex": %s, "review": %s, "lots": %s}\n' "$2" "$3" "$4" > "$1"
}
ALL_ON=$TMP/all-on.json CODEX_OFF=$TMP/codex-off.json BAD_DEPS=$TMP/bad-deps.json
answers "$ALL_ON" true true true; answers "$CODEX_OFF" false true true; answers "$BAD_DEPS" true false true
lock_has() { grep -q " $1$" "$TMP/proj/.skeleton/lock"; }

# Compatibility: a skeleton with no .skeleton/features is the sync of before.
make_mod_base; make_project; : > "$STUB_LOG"
SYNC "$TMP/proj"; rc=$?
check "without .skeleton/features a sync needs no answers and ships every file (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/codex/skill.md" ] && [ -f "$TMP/proj/tools/review.md" ]'
check "…writes no features entry to the lock" '! grep -q "features#skeleton" "$TMP/proj/.skeleton/lock"'
check "…asks settings-merge with no --features and project-fields with no --off" \
    'grep -q "^settings-merge " "$STUB_LOG" && ! grep -q -- "--features" "$STUB_LOG" && grep -q "^project-fields " "$STUB_LOG" && ! grep -q -- "--off" "$STUB_LOG"'
check "…and copies AGENTS.md byte for byte" 'cmp -s "$TMP/skel/AGENTS.md" "$TMP/proj/AGENTS.md"'
CHECK; rc=$?
check "…and --check is green" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "without .skeleton/features, --features-from is refused, nothing written" \
    '[ $rc -ne 0 ] && grep -q "no module catalogue" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
"$TMP/skel/.skeleton/sync" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "without .skeleton/features, --retire module-<slug> is refused" '[ $rc -ne 0 ] && grep -q "no module catalogue" "$TMP/out"'
cp -R "$TMP/proj" "$TMP/proj-before-modules"

# All on with the catalogue is the sync of before, apart from the lock entry
# and the answers recorded in project.json.
add_modules
make_project; : > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "all modules on through --features-from syncs" '[ $rc -eq 0 ]'
check "…printing no off-module line when every module is on (must remain allowed)" '! grep -q "Module .* is off" "$TMP/out"'

# A first import whose project.json is its own: the seed is not used, and the preview says so apart from the write
# (the module answers are recorded in it), as the real sync does.
make_project; mkdir -p "$TMP/proj/.skeleton"
OWN_JSON='{"version": 3, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}}'
printf '%s\n' "$OWN_JSON" > "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "the preview of a first import with the project's own project.json says it would write it (answers recorded) and that the seed is not used" \
    '[ $rc -eq 0 ] && grep -q "would write: .skeleton/project.json (the module answers recorded)" "$TMP/out" && ! grep -q "would keep: .skeleton/project.json" "$TMP/out" && grep -q "note: .skeleton/project.json is the project.s own.*the seed is not used" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…as the real sync does: the project's steps kept, the answers recorded, the seed not used" \
    '[ $rc -eq 0 ] && grep -q "make deps" "$TMP/proj/.skeleton/project.json" && grep -q "\"features\"" "$TMP/proj/.skeleton/project.json" && grep -q "kept .skeleton/project.json as the project.s own (the seed was not used" "$TMP/out"'
lock_body() { grep -v -e '^#' -e '^source ' -e ' features#skeleton$' -e ' .skeleton/features$' -e ' .skeleton/catalogue.json$' -e ' .skeleton/agents-block$' "$1/.skeleton/lock"; }
check "all on: every file but the helpers, the lock and project.json equals the sync without the catalogue" \
    'diff -r -x .git -x lock -x project.json -x features -x catalogue.json -x agents-block "$TMP/proj-before-modules" "$TMP/proj" >/dev/null'
check "all on: the lock differs only by the features entry and the helpers' own stamps" \
    '[ "$(lock_body "$TMP/proj-before-modules")" = "$(lock_body "$TMP/proj")" ]'
want=$(printf '%s' "core codex lots review" | shasum -a 256 | cut -d" " -f1)
check "the lock stamps the selection as <sha256 of selected>:- features#skeleton" \
    'grep -qx "$want:- features#skeleton" "$TMP/proj/.skeleton/lock"'
check "the answers are merged into project.json through features apply" \
    'grep -q "^features apply .*--answers .*/all-on.json$" "$STUB_LOG" && python3 -c "import json,sys; f=json.load(open(sys.argv[1]))[\"features\"]; sys.exit(0 if f[\"codex\"][\"on\"] else 1)" "$TMP/proj/.skeleton/project.json"'
check "and the sync says so" 'grep -q "module answers in .* were recorded" "$TMP/out"'
check "settings-merge is asked with the on modules" 'grep -q "^settings-merge --check --features core,codex,lots,review " "$STUB_LOG"'
CHECK; rc=$?
check "--check is green right after a sync with modules" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a later sync with every answer stored needs no --features-from (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# Pending: a module with no answer refuses the sync, writing nothing.
make_project; : > "$STUB_LOG"
SYNC "$TMP/proj"; rc=$?
check "a module with no stored answer refuses the sync without --features-from" \
    '[ $rc -ne 0 ] && grep -q "have no answer" "$TMP/out" && grep -q "codex (new), lots (new), review (new)" "$TMP/out"'
check "the refusal prints the questions, as features questions --format text gives them" \
    'grep -q "^Question: codex ?$" "$TMP/out" && grep -q "^features questions --project .*--format text" "$STUB_LOG"'
check "and the answers file's shape: every module, true or false, no core" \
    'grep -qF "{\"codex\": true|false, \"lots\": true|false, \"review\": true|false}" "$TMP/out" && grep -q -- "--features-from" "$TMP/out" && ! grep -q "\"core\"" "$TMP/out"'
check "and nothing was written" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/AGENTS.md" ]'
"$TMP/skel/.skeleton/sync" --features-from "$BAD_DEPS" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "answers features check refuses (a missing dependency) refuse the sync, nothing written" \
    '[ $rc -ne 0 ] && grep -q "nécessite" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# A block that answered some modules and not the newest one: the sync stops on the question, never on the schema.
make_project
mkdir -p "$TMP/proj/.skeleton"
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {"codex": {"on": true, "rev": 1}, "review": {"on": true, "rev": 1}}}\n' > "$TMP/proj/.skeleton/project.json"
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a partial block stops the sync on the module it does not name, with its question" \
    '[ $rc -ne 0 ] && grep -q "have no answer" "$TMP/out" && grep -q "lots (new)" "$TMP/out" && ! grep -q "codex (new)" "$TMP/out"'
check "and a partial block leaves the project untouched" '[ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ ! -e "$TMP/proj/AGENTS.md" ]'

# A module off from the first sync: its region composed out, its active file
# withheld, its dormant file shipped, a seeded file untouched.
add_codex_region
make_project; : > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a first sync with codex off goes through" '[ $rc -eq 0 ]'
check "its active file is withheld, never copied nor locked" '[ ! -e "$TMP/proj/tools/codex/skill.md" ] && ! lock_has tools/codex/skill.md'
check "its dormant file still ships (must remain allowed)" '[ -f "$TMP/proj/tools/codex/dormant.sh" ] && lock_has tools/codex/dormant.sh'
check "a seeded file the module names is seeded all the same (must remain allowed)" 'cmp -s "$TMP/skel/tools/config.json" "$TMP/proj/tools/config.json"'
check "the first sync writes the composed block: no codex region, no module marker" \
    'grep -q "rule v1" "$TMP/proj/AGENTS.md" && ! grep -q "codex rule" "$TMP/proj/AGENTS.md" && ! grep -q "<!-- /\{0,1\}module" "$TMP/proj/AGENTS.md"'
check "…with the title and the composed § Project template" \
    '[ "$(head -n1 "$TMP/proj/AGENTS.md")" = "# AGENTS.md" ] && grep -q "<stack>" "$TMP/proj/AGENTS.md" && ! grep -q "Codex floor" "$TMP/proj/AGENTS.md"'
check "agents-block is asked with the on modules" 'grep -q "^agents-block compose --features core lots review$" "$STUB_LOG"'
check "…and it says how many of the off module's listed files still ship" \
    'grep -q "^sync: Module codex is off. 1 files listed for this module still ship. Sync withholds only paths listed as active." "$TMP/out"'
CHECK; rc=$?
check "--check is green with codex off" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# An AGENTS.md without markers gets the composed template and block appended.
make_project
printf '# AGENTS.md\n\nOur own rules.\n' > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an AGENTS.md without markers gets the composed § Project and block appended" \
    '[ $rc -eq 0 ] && grep -q "Our own rules." "$TMP/proj/AGENTS.md" && grep -q "rule v1" "$TMP/proj/AGENTS.md" && ! grep -q "codex rule\|module:" "$TMP/proj/AGENTS.md" && grep -q "<stack>" "$TMP/proj/AGENTS.md"'
check "…and, with no module markup outside the block, lists none (must remain allowed)" \
    '! grep -q "still carries the skeleton.s module markup" "$TMP/out"'

# A template copy: its AGENTS.md is the skeleton's source, § Project tagged.
# The sync composes the block, never writes § Project, and lists its markup.
make_project
printf '# AGENTS.md\n\n## Project\n\n- **Codex floor**: <x> <!-- module:codex -->\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- skeleton:end -->\n' \
    > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a template copy's tagged § Project line is listed after its sync, with the off modules" \
    '[ $rc -eq 0 ] && grep -q "still carries the skeleton.s module markup.*(off: codex)" "$TMP/out" && grep -q "^      5: - \*\*Codex floor\*\*: <x> <!-- module:codex -->$" "$TMP/out"'
check "…and § Project is left as it was" 'grep -q "^- \*\*Codex floor\*\*: <x> <!-- module:codex -->$" "$TMP/proj/AGENTS.md"'

# The AGENTS.md budgets, read from the owner the skeleton ships (render_docs.py,
# never a sed on docs-check's literals), are said at sync time: § Project over
# OUTSIDE_MAX is named, by --preview and by the sync. The first cases run on a
# stand-in owner holding 200 and 100000.
mkdir -p "$TMP/skel/.claude/bin"
printf '# stand-in: the budgets live in render_docs.py\n' > "$TMP/skel/.claude/bin/docs-check"
cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/skel/.skeleton/"
sed -i.bak -e 's/^DEFAULT_ROOT_MAX = .*/DEFAULT_ROOT_MAX = 100000/' -e 's/^DEFAULT_OUTSIDE_MAX = .*/DEFAULT_OUTSIDE_MAX = 200/' "$TMP/skel/.skeleton/render_docs.py" \
    && rm "$TMP/skel/.skeleton/render_docs.py.bak" && commit_all "$TMP/skel"
make_project
{ printf '# AGENTS.md\n\n## Project\n\n'; head -c 300 /dev/zero | tr '\0' x; printf '\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n'; } \
    > "$TMP/proj/AGENTS.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "--preview names a § Project over the outside budget, with the budget docs-check holds" \
    'grep -q "^  would fail docs-check: AGENTS.md holds [0-9]* bytes outside the skeleton block (§ Project and any tail), over the 200 " "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…and the sync writes all the same, then names it" \
    '[ $rc -eq 0 ] && grep -q "rule v1" "$TMP/proj/AGENTS.md" && grep -q "^sync: AGENTS.md holds [0-9]* bytes outside the skeleton block .*over the 200 docs-check allows" "$TMP/out"'
check "…and a whole file within ROOT_MAX draws no root line (must remain allowed)" '! grep -q "docs-check allows for the whole file" "$TMP/out"'
make_project
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "a § Project within the budget draws no budget line (must remain allowed)" '! grep -q "bytes outside the skeleton block" "$TMP/out"'
# A skeleton with modules reads the selection from project.json: a symlink on its path (here a dangling
# one) is refused before anything is measured or written. (The run just above, with no project.json at
# all, is the input that must remain allowed.)
make_project; mkdir -p "$TMP/proj/.skeleton"; ln -s nowhere.json "$TMP/proj/.skeleton/project.json"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a project.json that is a dangling symlink is refused by a skeleton with modules" \
    '[ $rc -ne 0 ] && grep -qF "a symlink sits on its path" "$TMP/out"'
# The real owner back: the sync says the real ceilings, 16768 outside and 32768 in all.
cp "$ROOT"/.skeleton/render_*.py "$TMP/skel/.skeleton/" && commit_all "$TMP/skel"
# project_of <§ Project bytes>: a project whose AGENTS.md holds that many bytes in § Project, no project.json.
project_of() {
    make_project
    { printf '# AGENTS.md\n\n## Project\n\n'; [ "$1" -eq 0 ] || head -c "$1" /dev/zero | tr '\0' x; printf '\n\n<!-- skeleton:begin -->\n<!-- skeleton:end -->\n'; } \
        > "$TMP/proj/AGENTS.md"
    commit_all "$TMP/proj"
}
# outside_project <bytes outside the markers>: a project whose AGENTS.md holds exactly that many.
outside_project() {
    local zero
    project_of 0
    zero=$(( $(wc -c < "$TMP/proj/AGENTS.md") - $(sed -n '/^<!-- skeleton:begin/,/^<!-- skeleton:end/p' "$TMP/proj/AGENTS.md" | wc -c) ))
    project_of $(( $1 - zero ))
}
outside_project 16769
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "--preview: 16769 bytes outside the markers draw the outside line with the figure 16768 (the sync did not go blind)" \
    'grep -q "^  would fail docs-check: AGENTS.md holds 16769 bytes outside the skeleton block .*over the 16768 docs-check allows" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…and so does the sync, the same figure" \
    '[ $rc -eq 0 ] && grep -q "^sync: AGENTS.md holds 16769 bytes outside the skeleton block .*over the 16768 docs-check allows" "$TMP/out"'
outside_project 16768
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…while 16768 bytes outside draw no line from --preview (must remain allowed)" '! grep -q "bytes outside the skeleton block" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…nor from the sync" '[ $rc -eq 0 ] && ! grep -q "bytes outside the skeleton block" "$TMP/out"'
# A scratch file the budgets line cannot allocate after the writes is a line,
# never an abort of a sync that has already written its files and lock. The
# shim fails mktemp with no argument once the lock exists (the earlier calls of a
# first sync all precede it).
mkdir -p "$TMP/shim"
printf '#!/bin/bash\n[ $# -eq 0 ] && [ -f "%s/proj/.skeleton/lock" ] && exit 1\nexec %s "$@"\n' "$TMP" "$(command -v mktemp)" > "$TMP/shim/mktemp"
chmod +x "$TMP/shim/mktemp"
project_of 300
PATH="$TMP/shim:$PATH" "$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a mktemp that fails after the writes leaves the sync at exit 0, the lock written, and says the budgets cannot be said" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/.skeleton/lock" ] && grep -q "^sync: the AGENTS.md budgets cannot be said: no scratch file" "$TMP/out"'
project_of 300
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…while the same sync with a working mktemp exits 0 and says nothing of it (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/.skeleton/lock" ] && ! grep -q "budgets cannot be said" "$TMP/out"'
# A skeleton that ships docs-check but whose owner of the budgets is broken or
# absent says so, and never draws no line: the silent vanish the owner replaced.
project_of 16800
cp "$TMP/skel/.skeleton/render_docs.py" "$TMP/render_docs.real"
printf 'import sys\nsys.exit(1)\n' > "$TMP/skel/.skeleton/render_docs.py" && commit_all "$TMP/skel"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "an owner that does not answer --defaults draws the loud budgets line, not nothing" \
    'grep -q "would fail docs-check: the AGENTS.md budgets cannot be said: .skeleton/render_docs.py --defaults does not answer" "$TMP/out"'
cp "$TMP/render_docs.real" "$TMP/skel/.skeleton/render_docs.py" && commit_all "$TMP/skel"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "…while the real owner prints no such line (must remain allowed), and the over-budget line is back" \
    '! grep -q "budgets cannot be said" "$TMP/out" && grep -q "bytes outside the skeleton block .*over the 16768 docs-check allows" "$TMP/out"'
git -C "$TMP/skel" rm -q .skeleton/render .skeleton/render_*.py && commit_all "$TMP/skel"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1
check "an absent owner says it is missing, with no empty colon" \
    'grep -q "the AGENTS.md budgets cannot be said: .skeleton/render_docs.py is missing from the skeleton this sync ships$" "$TMP/out"'
git -C "$TMP/skel" rm -q .claude/bin/docs-check && commit_all "$TMP/skel"

# Turning codex off in a project that had it on.
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
printf '{"own": 1, "required": 1}\n' > "$TMP/proj/.claude/settings.json" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
check "with codex on, its settings entry is merged and its region kept, markers stripped" \
    'grep -q MODCODEX "$TMP/proj/.claude/settings.json" && grep -q "codex rule" "$TMP/proj/AGENTS.md" && ! grep -q "module:" "$TMP/proj/AGENTS.md" && [ -f "$TMP/proj/tools/codex/skill.md" ]'
git -C "$TMP/proj" branch -q codex-on
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--preview without --retire writes nothing and says the real sync would refuse" \
    '[ $rc -ne 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "would refuse" "$TMP/out"'
check "…naming the locked active file and the --retire module-codex it needs, on one line" \
    'grep -q "^  needs --retire module-codex: tools/codex/skill.md " "$TMP/out"'
: > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--preview with --retire writes nothing, the tree untouched" \
    '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ -f "$TMP/proj/tools/codex/skill.md" ] && [ ! -e "$TMP/proj/.skeleton-sync."* ]'
check "…lists what it would write, withhold, delete and remove from the settings" \
    'grep -q "^  would write: .skeleton/project.json (the module answers recorded)" "$TMP/out" && grep -q "^  would write: AGENTS.md" "$TMP/out" && grep -q "^  would withhold: tools/codex/skill.md (module codex, present here)" "$TMP/out" && grep -q "^  would delete: tools/codex/skill.md (active file of module codex" "$TMP/out" && grep -q "^  would remove from settings: .*MODCODEX" "$TMP/out" && grep -q "^  modules off: codex$" "$TMP/out"'
check "…and how many of the off module's listed files would still ship" \
    'grep -q "^  Module codex is off. 1 files listed for this module would still ship. Sync withholds only paths listed as active." "$TMP/out"'
check "…and never names a seeded file to delete or withhold (must remain allowed)" '! grep -q "would delete: tools/config.json\|needs --retire.*tools/config.json" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "turning codex off without --retire refuses, nothing written" \
    '[ $rc -ne 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "tools/codex/skill.md (module codex)" "$TMP/out" && grep -q -- "--retire module-codex" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-zzz "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--retire naming a module that is not off is refused" '[ $rc -ne 0 ] && grep -q "module-zzz" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
: > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "with --retire module-codex the locked, unchanged active file is deleted" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ] && ! lock_has tools/codex/skill.md && grep -q "retired with module codex, which is off: tools/codex/skill.md" "$TMP/out"'
check "…the dormant file and the seeded file stay (must remain allowed)" \
    '[ -f "$TMP/proj/tools/codex/dormant.sh" ] && [ -f "$TMP/proj/tools/config.json" ]'
check "…the region is composed out and the module's settings entry removed, said so" \
    '! grep -q "codex rule" "$TMP/proj/AGENTS.md" && ! grep -q MODCODEX "$TMP/proj/.claude/settings.json" && grep -q "removed hooks entry MODCODEX" "$TMP/out"'
check "…project-fields is told which modules are off" 'grep -q "^project-fields --off codex " "$STUB_LOG"'
CHECK; rc=$?
check "--check is green after turning a module off, its dormant file present" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# needed_by: the owner (codex) is off; its file ships while the reader (lots) is on, and is retired
# under the owner when the last reader goes off.
python3 -I -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["codex"]["needed_by"]={"tools/codex/skill.md": ["lots"]}; json.dump(c,open(p,"w"))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a needed_by file of an off owner ships while its reader is on, not counted as withheld" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/codex/skill.md" ] && lock_has tools/codex/skill.md && grep -q "Module codex is off. 2 files" "$TMP/out"'
commit_all "$TMP/proj"
LOTS_OFF=$TMP/lots-off.json; answers "$LOTS_OFF" false true false
"$TMP/skel/.skeleton/sync" --features-from "$LOTS_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "turning off the last reader, the owner already off, retires the file under the owner" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ] && ! lock_has tools/codex/skill.md && grep -q "retired with module codex, which is off: tools/codex/skill.md" "$TMP/out"'
commit_all "$TMP/proj"
python3 -I -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); del c["modules"]["codex"]["needed_by"]; json.dump(c,open(p,"w"))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"

# --check: a hand edit of features, and a withheld file put back.
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["features"]["codex"]["on"]=True; open(p,"w").write(json.dumps(c))' "$TMP/proj/.skeleton/project.json"
CHECK; rc=$?
check "--check fails on a features key edited by hand since the sync" '[ $rc -ne 0 ] && grep -q "module selection in .skeleton/project.json changed" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .skeleton/project.json
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["features"]["review"]["on"]=False; c["features"]["codex"]["on"]=True; open(p,"w").write(json.dumps(c))' "$TMP/proj/.skeleton/project.json"
CHECK; rc=$?
check "--check fails on a selection features check refuses, saying why" '[ $rc -ne 0 ] && grep -q "nécessite" "$TMP/out"'
git -C "$TMP/proj" checkout -q -- .skeleton/project.json
cp "$TMP/skel/tools/codex/skill.md" "$TMP/proj/tools/codex/skill.md" && commit_all "$TMP/proj"
CHECK; rc=$?
check "--check fails on a withheld active file still present, naming it and the flag" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/skill.md is an active file of module codex" "$TMP/out" && grep -q -- "--retire module-codex" "$TMP/out"'
# The same file, unlocked but holding skeleton bytes: the flag deletes it too.
SYNC "$TMP/proj"; rc=$?
check "an unlocked active file holding skeleton bytes refuses the sync without the flag" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/skill.md (module codex)" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
"$TMP/skel/.skeleton/sync" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…and is deleted with it" '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ]'
CHECK; rc=$?
check "…and --check is green again" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"

# An edited active file refuses the off, flag or not.
git -C "$TMP/proj" checkout -q codex-on
printf 'our own codex notes\n' >> "$TMP/proj/tools/codex/skill.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an edited active file refuses turning its module off, even with --retire, naming it" \
    '[ $rc -ne 0 ] && grep -q "edited here" "$TMP/out" && grep -q "tools/codex/skill.md (module codex)" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && grep -q "our own" "$TMP/proj/tools/codex/skill.md"'
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "--preview lists the edited file as refusing the off, one line" \
    '[ $rc -ne 0 ] && grep -q "^  refuses to turn off module codex: tools/codex/skill.md was edited here" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'

# BLOCK_EDITED reads the composed block: a block already holding what this
# sync composes is no local edit, and any other edit still is.
make_project
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
sed -i.bak 's/rule v1/rule v2/' "$TMP/skel/AGENTS.md" && rm "$TMP/skel/AGENTS.md.bak" && commit_all "$TMP/skel"
sed -i.bak 's/rule v1/rule v2/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a block already equal to the composed block is not called a local edit" \
    '[ $rc -eq 0 ] && ! grep -q "discarded a local edit to the AGENTS.md block" "$TMP/out"'
commit_all "$TMP/proj"
sed -i.bak 's/rule v2/rule edited/' "$TMP/proj/AGENTS.md" && rm "$TMP/proj/AGENTS.md.bak" && commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "but another edit of the block still is (must remain flagged)" \
    '[ $rc -eq 0 ] && grep -q "discarded a local edit to the AGENTS.md block" "$TMP/out" && grep -q "rule v2" "$TMP/proj/AGENTS.md"'
rm -rf "$TMP/proj-before-modules"

# What --check reads, the sync reads: a project's own file under an off
# module's active path refuses the off, flag or not, and a file elsewhere does not.
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["codex"]["active"].append("tools/codex/own/"); open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
mkdir -p "$TMP/proj/tools/codex/own" && printf 'our notes\n' > "$TMP/proj/tools/codex/own/notes.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a project's own file under an off module's active path refuses the off, even with --retire, naming it" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/own/notes.md (the project.s own file, under the module.s path) (module codex)" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && [ -f "$TMP/proj/tools/codex/own/notes.md" ]'
git -C "$TMP/proj" mv tools/codex/own/notes.md tools/notes.md && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…moved out of that path, it no longer blocks the off, and stays (must remain allowed)" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/notes.md" ] && [ ! -e "$TMP/proj/tools/codex/skill.md" ]'
CHECK; rc=$?
check "…and --check is green after it" '[ $rc -eq 0 ]'

# A lockless tree: an active file it edited, or one that is a symlink, refuses
# the off with --retire; nothing is deleted.
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >/dev/null 2>&1
rm "$TMP/proj/.skeleton/lock"; printf 'ours now\n' >> "$TMP/proj/tools/codex/skill.md"; commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an unlocked active file edited here refuses the off even with --retire, its bytes kept" \
    '[ $rc -ne 0 ] && grep -q "edited here" "$TMP/out" && grep -q "ours now" "$TMP/proj/tools/codex/skill.md" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
rm "$TMP/proj/tools/codex/skill.md" && ln -s ../hook.sh "$TMP/proj/tools/codex/skill.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an active path that is a symlink refuses the off, the link kept" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/skill.md (not a tracked plain file) (module codex)" "$TMP/out" && [ -L "$TMP/proj/tools/codex/skill.md" ]'

# A template copy holds the skeleton's own test suite of a module beside its active files. The suite
# is skeleton-only, so the scan for a project's own files under an off module's pattern must not take it
# for one: the off syncs, the suite goes with its cleanup, and a project's own file there still refuses.
make_mod_skeleton
mkdir -p "$TMP/skel/tools/codex" && printf 'echo ci\n' > "$TMP/skel/tools/codex/ci.sh" && printf 'echo ci suite\n' > "$TMP/skel/tools/codex/ci.test.sh"
printf 'skeleton-only tools/codex/*.test.sh\n' >> "$TMP/skel/.skeleton/manifest"
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["codex"]["active"].append("tools/codex/ci*"); open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
template_copy() {
    make_project
    git -C "$TMP/skel" archive HEAD | tar -xf - -C "$TMP/proj" && commit_all "$TMP/proj"
}
template_copy
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a template copy with a module off syncs although its skeleton-only suite sits under the module's active pattern" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/codex/ci.test.sh" ] && [ ! -e "$TMP/proj/tools/codex/ci.sh" ]'
template_copy
printf 'our own\n' > "$TMP/proj/tools/codex/cimine.md" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "…while a project's own file under that pattern still refuses the off (must remain refused)" \
    '[ $rc -ne 0 ] && grep -q "tools/codex/cimine.md (the project.s own file, under the module.s path) (module codex)" "$TMP/out" && [ -f "$TMP/proj/tools/codex/cimine.md" ]'

# A project that edited a skeleton-only suite of a module and turns the module off: the sync keeps the
# edited file, and --check, which reads the same manifest, must not call it an active file of the off module.
template_copy
printf 'our edit\n' >> "$TMP/proj/tools/codex/ci.test.sh" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" --retire module-codex "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an edited skeleton-only suite under an off module's pattern is kept by the sync" \
    '[ $rc -eq 0 ] && grep -q "our edit" "$TMP/proj/tools/codex/ci.test.sh" && [ ! -e "$TMP/proj/tools/codex/ci.sh" ]'
commit_all "$TMP/proj"
CHECK; rc=$?
check "…and --check agrees: the kept file is no active file of the off module" \
    '[ $rc -eq 0 ] && ! grep -q "active file of module" "$TMP/out"'

# A script that moves into a module's active list after projects already hold it: the module off, the
# project was synced before the move, so it holds a locked copy. The next sync refuses once, --retire
# module-<slug> deletes it, an edited copy is refused even with the flag.
LOTS_OFF=$TMP/lots-off.json; answers "$LOTS_OFF" true true false
make_mod_skeleton
printf 'echo lot launcher\n' > "$TMP/skel/tools/lot"; chmod +x "$TMP/skel/tools/lot"
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["lots"]["files"]=["tools/lot"]; open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
make_project
"$TMP/skel/.skeleton/sync" --features-from "$LOTS_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "before its script is active, a project with lots off receives it (the old behaviour)" \
    '[ $rc -eq 0 ] && [ -f "$TMP/proj/tools/lot" ] && lock_has tools/lot'
commit_all "$TMP/proj"
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["lots"]["active"]=["tools/lot"]; open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
SYNC "$TMP/proj"; rc=$?
check "once the script is active, the next sync of that project refuses, naming it and --retire module-lots" \
    '[ $rc -ne 0 ] && grep -q "tools/lot (module lots)" "$TMP/out" && grep -q -- "--retire module-lots" "$TMP/out" && [ -f "$TMP/proj/tools/lot" ]'
"$TMP/skel/.skeleton/sync" --retire module-lots "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "with --retire module-lots the locked copy is deleted and unlocked" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/lot" ] && ! lock_has tools/lot'
CHECK; rc=$?
check "…and --check is green" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
make_project
"$TMP/skel/.skeleton/sync" --features-from "$LOTS_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a first sync with lots off never copies the active script (must remain allowed to ship the rest)" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/proj/tools/lot" ] && ! lock_has tools/lot && [ -f "$TMP/proj/tools/codex/skill.md" ]'
# A project locked before the move, with its own edit of the script.
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["lots"]["active"]=[]; open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
make_project
"$TMP/skel/.skeleton/sync" --features-from "$LOTS_OFF" "$TMP/proj" >/dev/null 2>&1; commit_all "$TMP/proj"
python3 -c 'import json,sys; p=sys.argv[1]; c=json.load(open(p)); c["modules"]["lots"]["active"]=["tools/lot"]; open(p,"w").write(json.dumps(c))' "$TMP/skel/.skeleton/catalogue.json"
commit_all "$TMP/skel"
printf 'our own launcher tweak\n' >> "$TMP/proj/tools/lot" && commit_all "$TMP/proj"
"$TMP/skel/.skeleton/sync" --retire module-lots "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "an edited copy of the script is refused even with --retire module-lots, and kept" \
    '[ $rc -ne 0 ] && grep -q "tools/lot (module lots)" "$TMP/out" && grep -q "our own launcher tweak" "$TMP/proj/tools/lot"'

# A path both owned and seeded is one file, counted once: the preview and the
# sync of a module off name distinct paths.
printf 'seeded tools/codex/dormant.sh\n' >> "$TMP/skel/.skeleton/manifest"
commit_all "$TMP/skel"
make_project
"$TMP/skel/.skeleton/sync" --preview --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a preview with a path both owned and seeded counts it once" \
    '[ $rc -eq 0 ] && grep -q "^  Module codex is off. 1 files listed for this module would still ship. Sync withholds only paths listed as active.$" "$TMP/out"'
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a sync with a path both owned and seeded counts it once" \
    '[ $rc -eq 0 ] && grep -q "^sync: Module codex is off. 1 files listed for this module still ship. Sync withholds only paths listed as active.$" "$TMP/out"'
check "the off-module message never says unused nor nothing loads" '! grep -qi "unused\|nothing loads" "$TMP/out"'

# An owned doc is composed by module (docs/sync.md § Modules): a line tagged with an off module is
# dropped from the project's copy before anything is stamped; no tagged doc leaves the copy byte for byte.
make_mod_skeleton
make_project; : > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "no tagged doc: no compose-doc call, and the doc ships byte for byte (must remain allowed)" \
    '[ $rc -eq 0 ] && ! grep -q "^features compose-doc" "$STUB_LOG" && cmp -s "$TMP/skel/docs/guide.md" "$TMP/proj/docs/guide.md"'
printf 'guide v1\n| codex row | <!-- module:codex -->\n' > "$TMP/skel/docs/guide.md"
commit_all "$TMP/skel"
make_project; : > "$STUB_LOG"
"$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a doc tagged with an off module loses that row in the project's copy and keeps the rest" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/docs/guide.md")" = "guide v1" ] && grep -q "^features compose-doc --config " "$STUB_LOG"'
want=$(sha256sum_of() { shasum -a 256 "$1" | cut -d" " -f1; }; sha256sum_of "$TMP/proj/docs/guide.md")
check "the lock stamps the composed copy, not the skeleton's" 'grep -q "^$want:[x-] docs/guide.md$" "$TMP/proj/.skeleton/lock"'
CHECK; rc=$?
check "--check is green on the composed doc" '[ $rc -eq 0 ]'
commit_all "$TMP/proj"
SYNC "$TMP/proj"; rc=$?
check "a second sync of the same selection changes nothing" '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/proj" status --porcelain)" ]'
make_project
"$TMP/skel/.skeleton/sync" --features-from "$ALL_ON" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "with every module on the row is kept and its tag stripped (must remain allowed)" \
    '[ $rc -eq 0 ] && [ "$(cat "$TMP/proj/docs/guide.md")" = "$(printf "guide v1\n| codex row |")" ]'
commit_all "$TMP/proj"
cp "$TMP/proj/.skeleton/lock" "$TMP/lock-before"
STUB_COMPOSE_FAIL=1 "$TMP/skel/.skeleton/sync" --features-from "$CODEX_OFF" "$TMP/proj" >"$TMP/out" 2>&1; rc=$?
check "a composition that fails stops the sync before any write" \
    '[ $rc -ne 0 ] && grep -q "docs/guide.md: .*nothing was written" "$TMP/out" && grep -q "stub composition failure" "$TMP/out" && [ -z "$(git -C "$TMP/proj" status --porcelain)" ] && cmp -s "$TMP/lock-before" "$TMP/proj/.skeleton/lock"'

# --- the real skeleton: an off maestro module ships neither its config checker nor its schema, and codes.json
# and SOURCE (read only by skeleton suites) never ship. The real manifest and catalogue, a real project.
# The sync ships only a committed checkout, so the working tree under test is committed into a scratch copy first.
RSKEL=$TMP/rskel; mkdir -p "$RSKEL"
(cd "$ROOT" && git ls-files -co --exclude-standard -z | tar -cf - --null -T -) | tar -C "$RSKEL" -xf -
git_q "$RSKEL" init -q && git_q "$RSKEL" add -A && git_q "$RSKEL" commit -qm skeleton
REALSYNC() { "$RSKEL/.skeleton/sync" "$@" >"$TMP/out" 2>&1; }
real_project() { rm -rf "$TMP/rp"; mkdir -p "$TMP/rp"; git_q "$TMP/rp" init -q; }
python3 -I - "$ROOT/.skeleton/catalogue.json" "$TMP" <<'PY'
import json, sys
mods = json.load(open(sys.argv[1], encoding="utf-8"))["modules"]
for name, on in (("real-maestro-on", True), ("real-maestro-off", False)):
    json.dump({s: (on if s == "maestro" else True) for s in mods}, open("%s/%s.json" % (sys.argv[2], name), "w"))
PY
RP_ON=$TMP/real-maestro-on.json RP_OFF=$TMP/real-maestro-off.json
CHK=.github/scripts/maestro-config-check; SCH=.skeleton/maestro/schema.json; COD=.skeleton/maestro/codes.json; SRC=.skeleton/maestro/SOURCE
real_project
REALSYNC --features-from "$RP_OFF" "$TMP/rp"; rc=$?
check "real sync, maestro off: neither the config checker nor its schema is written" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/rp/$CHK" ] && [ ! -e "$TMP/rp/$SCH" ]'
check "…nor codes.json nor SOURCE, and the migration seam still ships (must remain allowed)" \
    '[ ! -e "$TMP/rp/$COD" ] && [ ! -e "$TMP/rp/$SRC" ] && [ -f "$TMP/rp/.github/agent-write-boundary" ] && [ -f "$TMP/rp/.github/agent-migration-check" ] && [ -f "$TMP/rp/docs/agent-loop.md" ]'
real_project
REALSYNC --features-from "$RP_ON" "$TMP/rp"; rc=$?
check "real sync, maestro on: the config checker and its schema are written" \
    '[ $rc -eq 0 ] && [ -f "$TMP/rp/$CHK" ] && [ -f "$TMP/rp/$SCH" ]'
check "…codes.json and SOURCE are not, whichever the selection" '[ ! -e "$TMP/rp/$COD" ] && [ ! -e "$TMP/rp/$SRC" ]'
(cd "$TMP/rp" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
check "…and --check is green" '[ $rc -eq 0 ]'
# Upgrade: a project that holds clean copies of all four, as one synced before this change does.
git_q "$TMP/rp" add -A && git_q "$TMP/rp" -c user.name=t -c user.email=t@t commit -qm base
mkdir -p "$TMP/rp/.skeleton/maestro"; cp "$RSKEL/$COD" "$TMP/rp/$COD"; cp "$RSKEL/$SRC" "$TMP/rp/$SRC"
git_q "$TMP/rp" add -A && git_q "$TMP/rp" -c user.name=t -c user.email=t@t commit -qm with-codes
git_q "$TMP/rp" branch -q holds-all
REALSYNC --features-from "$RP_OFF" "$TMP/rp"; rc=$?
check "upgrade, maestro off without --retire: refused, nothing written, naming the flag" \
    '[ $rc -ne 0 ] && grep -q -- "--retire module-maestro" "$TMP/out" && [ -z "$(git -C "$TMP/rp" status --porcelain)" ] && [ -f "$TMP/rp/$CHK" ] && [ -f "$TMP/rp/$SCH" ]'
REALSYNC --features-from "$RP_OFF" --retire module-maestro "$TMP/rp"; rc=$?
check "upgrade, with --retire module-maestro: the checker, the schema, codes.json and SOURCE go" \
    '[ $rc -eq 0 ] && [ ! -e "$TMP/rp/$CHK" ] && [ ! -e "$TMP/rp/$SCH" ] && [ ! -e "$TMP/rp/$COD" ] && [ ! -e "$TMP/rp/$SRC" ]'
(cd "$TMP/rp" && .skeleton/sync --check >"$TMP/out" 2>&1); rc=$?
check "…then --check is green" '[ $rc -eq 0 ]'
git_q "$TMP/rp" add -A && git_q "$TMP/rp" -c user.name=t -c user.email=t@t commit -qm retired
REALSYNC --features-from "$RP_OFF" "$TMP/rp"; rc=$?
check "…and a repeat sync writes nothing" '[ $rc -eq 0 ] && [ -z "$(git -C "$TMP/rp" status --porcelain)" ]'
git_q "$TMP/rp" checkout -q -b edit-checker holds-all
printf '# ours\n' >> "$TMP/rp/$CHK" && git_q "$TMP/rp" -c user.name=t -c user.email=t@t commit -qam edited-checker
REALSYNC --features-from "$RP_OFF" --retire module-maestro "$TMP/rp"; rc=$?
check "an edited config checker is refused even with --retire, its bytes kept" \
    '[ $rc -ne 0 ] && grep -q "edited here" "$TMP/out" && grep -q "ours" "$TMP/rp/$CHK" && [ -f "$TMP/rp/$SCH" ]'
git_q "$TMP/rp" checkout -q -f -b edit-codes holds-all
printf '{"ours": 1}\n' > "$TMP/rp/$COD" && git_q "$TMP/rp" -c user.name=t -c user.email=t@t commit -qam edited-codes
REALSYNC --features-from "$RP_OFF" --retire module-maestro "$TMP/rp"; rc=$?
check "an edited codes.json survives the retirement (must remain), the checker and schema still go" \
    '[ $rc -eq 0 ] && grep -q ours "$TMP/rp/$COD" && [ ! -e "$TMP/rp/$CHK" ] && [ ! -e "$TMP/rp/$SCH" ]'

sync_test_done
