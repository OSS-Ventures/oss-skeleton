#!/bin/bash
# Shared prelude of the sync self-check parts (sync*.test.sh): not run on its own.
#
# Hermetic: builds a throwaway skeleton and a throwaway project under mktemp,
# never reads this repo's own manifest, so a manifest edit cannot turn it red
# and a broken script cannot pass because the real manifest happens to be kind.
#
# The cases that matter most are the "must remain allowed" ones: project text
# outside the markers survives a sync byte for byte, and a seeded file the
# project has edited is never overwritten. A sync that loses either is how a
# project stops syncing.

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
# Whatever ends a part, a failed case makes it fail: sync_test_done is for the tally.
sync_test_exit() { local rc=$?; rm -rf "$TMP"; [ "$fail" -eq 0 ] || rc=1; exit $rc; }
trap sync_test_exit EXIT
pass=0
fail=0

ok()   { echo "  ok   $1"; pass=$((pass + 1)); }
nok()  { echo "  FAIL $1"; fail=$((fail + 1)); }
check() { if eval "$2"; then ok "$1"; else nok "$1"; fi; }

git_q() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "${@:2}" >/dev/null 2>&1; }

# A skeleton with one owned directory, one owned file, two seeded files, and a
# seeded file inside the owned directory (seeded must win over the prefix).
make_skeleton() {
    local s=$TMP/skel
    rm -rf "$s"; mkdir -p "$s/.skeleton" "$s/tools" "$s/docs"
    cp "$ROOT/.skeleton/sync" "$s/.skeleton/sync"
    printf 'owned .skeleton/\nowned tools/\nowned docs/guide.md\nseeded Makefile\nseeded tools/config.json\n' \
        > "$s/.skeleton/manifest"
    printf 'echo hook v1\n' > "$s/tools/hook.sh"
    chmod +x "$s/tools/hook.sh"
    printf 'old\n' > "$s/tools/retired.sh"
    mkdir -p "$s/tools/my dir" && printf 'accent\n' > "$s/tools/my dir/é.txt"
    printf '{"skeleton": true}\n' > "$s/tools/config.json"
    printf 'guide v1\n' > "$s/docs/guide.md"
    printf 'include skeleton.mk\n' > "$s/Makefile"
    printf '# AGENTS.md\n\n## Project\n\n<stack>\n\n<!-- skeleton:begin -->\n## Rules\n\nrule v1\n<!-- skeleton:end -->\n' \
        > "$s/AGENTS.md"
    git_q "$s" init -q && git_q "$s" add -A && git_q "$s" commit -qm skel
}

make_project() {
    local p=$TMP/proj
    rm -rf "$p"; mkdir -p "$p"
    git_q "$p" init -q
}

commit_all() { git_q "$1" add -A && git_q "$1" commit -qm wip; }

SYNC() { "$TMP/skel/.skeleton/sync" "$@" >"$TMP/out" 2>&1; }

# Every line of AGENTS.md outside the marker pair, markers excluded.
outside() { awk 'index($0, "<!-- skeleton:begin") == 1 { on = 1 } !on { print } index($0, "<!-- skeleton:end") == 1 { on = 0 }' "$1"; }

# A skeleton whose manifest carries the three generated kinds. The renderer is
# the real one (frozen, stdlib only); the two merge helpers are stubs keeping
# the frozen CLIs and logging every call, since their own lots test them.
PH_JSON='{"version": 3, "toolchain": {"profiles": {"base": []}}}'
FILLED_JSON='{"version": 3, "toolchain": {"profiles": {"base": [{"name": "Install", "run": ["make deps"]}]}}}'
GATE_ONLY_JSON='{"version": 3, "toolchain": {"profiles": {"base": [], "gate": [{"name": "Fixtures", "run": ["make fx"]}]}}}'
STUB_LOG=$TMP/helpers.log; export STUB_LOG

write_helper_stubs() {  # <dir>
    cat > "$1/settings-merge" <<'EOF'
#!/bin/bash
echo "settings-merge $*" >> "${STUB_LOG:-/dev/null}"
if [ "$1" = --check ]; then
    grep -q 'terraform init:\*' "$3" && { echo "permissions.allow: retired"; exit 1; }
    grep -q NULLMATCHER "$3" && { echo "settings-merge: $3: matcher is null" >&2; exit 2; }
    grep -q disableAllHooks "$3" && { echo "hooks disabled"; exit 1; }
    grep -q '"required"' "$3" && exit 0
    echo "missing: required"; exit 1
fi
grep -q BROKEN "$2" && { echo "settings-merge: $2 is broken" >&2; exit 2; }
grep -q 'terraform init:\*' "$2" && echo "settings-merge: removed retired permissions.allow entry Bash(terraform init:*)" >&2
grep -v 'terraform init:\*' "$2"; grep -q '"required"' "$2" || echo '"required"'
echo '// merged'
EOF
    cat > "$1/codex-block" <<'EOF'
#!/bin/bash
echo "codex-block $*" >> "${STUB_LOG:-/dev/null}"
check=0; [ "$1" = --check ] && { check=1; shift; }
if [ "$1" = --previous ]; then
    case "$2" in */.skeleton/upstream/.codex/rules/default.rules) ;; *) echo "codex-block stub: --previous is not the kept upstream copy: $2" >&2; exit 2 ;; esac
    [ -f "$2" ] || { echo "codex-block stub: --previous file is missing: $2" >&2; exit 2; }
    shift 2
fi
grep -q DENYRULE "$2" && { echo "codex-block: replacing the block would drop a deny rule in $2" >&2; exit 2; }
out=$(awk '/^# skeleton:begin/{on=1} !on{print} /^# skeleton:end/{on=0}' "$2"
      echo "# skeleton:begin"; awk '/^# skeleton:end/{on=0} on{print} /^# skeleton:begin/{on=1}' "$1"; echo "# skeleton:end")
if [ "$check" = 1 ]; then [ "$out" = "$(cat "$2")" ]; exit $?; fi
echo "codex-block: moved into the block: stub line" >&2
printf '%s\n' "$out"
EOF
    chmod +x "$1/settings-merge" "$1/codex-block"
}

make_gen_skeleton() {
    make_skeleton
    local s=$TMP/skel
    mkdir -p "$s/.skeleton/templates/wf" "$s/.claude" "$s/.codex/rules"
    cp "$ROOT"/.skeleton/render "$ROOT"/.skeleton/render_*.py "$s/.skeleton/"
    write_helper_stubs "$s/.skeleton"
    printf 'name: a\nenv:\n  # oss-skeleton:insert toolchain-gate\n' > "$s/.skeleton/templates/wf/a.yml"
    printf '%s\n' "$PH_JSON" > "$s/.skeleton/project.json"
    mkdir -p "$s/.skeleton/seeded" && printf '%s\n' "$PH_JSON" > "$s/.skeleton/seeded/project.json"
    printf '{"skeleton": "settings"}\n' > "$s/.claude/settings.json"
    printf '{"permissions": {"ask": ["Bash(terraform apply:*)"]}}\n' > "$s/.skeleton/required-settings.json"
    printf '# skeleton:begin\n# skeleton rules\n# skeleton:end\n' > "$s/.codex/rules/default.rules"
    printf 'seeded .skeleton/project.json\nrendered wf/a.yml\nmerged-settings .claude/settings.json\nmerged-codex .codex/rules/default.rules\n' \
        >> "$s/.skeleton/manifest"
    "$s/.skeleton/render" --template-dir "$s/.skeleton/templates" --config "$s/.skeleton/project.json" --output-dir "$s"
    commit_all "$s"
}

CHECK() { (cd "$TMP/proj" && .skeleton/sync --check >"$TMP/out" 2>&1); }
RERENDER() { (cd "$TMP/proj" && .skeleton/render --template-dir .skeleton/templates --config .skeleton/project.json --output-dir . >/dev/null 2>&1); }

untouched() { [ -z "$(git -C "$TMP/proj" status --porcelain)" ]; }

is_skeleton() { bash "$ROOT/.github/scripts/is-skeleton" "$1"; }

# The last line of every part: its tally, and its exit status.
sync_test_done() {
    echo "skeleton sync: $pass passed, $fail failed"
    [ "$fail" -eq 0 ]
}
