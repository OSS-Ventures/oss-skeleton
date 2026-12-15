#!/usr/bin/env bash
# Tests for skeleton.mk's gate targets against a project Makefile: a PARALLEL
# that is empty, undefined or names `all` is refused by every target that
# reads it — `all` without recursing into its own default goal — and `doctor`
# reports it; a filled PARALLEL, a Makefile with placeholders and the
# project's own Makefile, whatever it holds, still work. The last cases pin
# `make harness`: its suite list and what it launches.
#
# Each case is a scratch directory holding a copy of skeleton.mk and a
# fixture Makefile, run under a watchdog that kills the whole process group,
# so a recursion fails this suite in bounded time rather than hanging it.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# A hang guard, never a timing assertion: a recursion is caught by make's own
# refusal message, which the checks read; the watchdog only stops a hang from
# stalling the suite. At 20 s it killed an ordinary `make doctor` on a loaded
# host (load average above 100) and failed a check that was correct — a timing
# flake. A kill still reads as a failure (rc 124), never as a pass.
WATCHDOG=${SKELETON_MK_TEST_WATCHDOG:-300}
EMPTY_MSG='PARALLEL is empty: list your gate targets in the Makefile — AGENTS.md § Gate'

# fixture <name> <Makefile text>: a directory holding skeleton.mk and it.
# A synced project's lock: a doctor case that resets .skeleton puts it back, so it stays a clean clone's case.
seed_lock() {
    mkdir -p "$TMP/$1/.skeleton"
    printf '# Written by .skeleton/sync — do not edit.\nsource %s\n' "$(printf '0%.0s' $(seq 40))" > "$TMP/$1/.skeleton/lock"
}

fixture() {
    mkdir -p "$TMP/$1"
    cp "$ROOT/skeleton.mk" "$TMP/$1/skeleton.mk"
    mkdir -p "$TMP/$1/.github/scripts"
    cp "$ROOT/.github/scripts/claude-md-imports" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/worktree-hooks" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/harness-linux" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/gate-rules.awk" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/maestro-config-check" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/spec-check" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/recap.py" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/scripts/is-skeleton" "$TMP/$1/.github/scripts/"
    cp "$ROOT/.github/agent-issue-brief" "$TMP/$1/.github/"
    seed_lock "$1"
    printf '%s' "$2" > "$TMP/$1/Makefile"
}

# inner <dir> <make args…>: make in <dir> with a clean make environment — an
# outer `make harness` hands down MAKEFLAGS and its jobserver — under the
# watchdog. Sets rc (124 on a kill) and out (stdout and stderr).
INNER_ENV=()
inner() {
    local dir=$1; shift
    out=$(cd "$dir" && env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL -u MAKEOVERRIDES -u PARALLEL -u DOCTOR_HOOK \
        -u SKELETON_HARNESS_JOB -u GITHUB_ACTIONS ${INNER_ENV[@]+"${INNER_ENV[@]}"} \
        python3 -c '
import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=int(sys.argv[1])))
except subprocess.TimeoutExpired:
    try:
        os.killpg(p.pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):  # the group is gone: ESRCH on Linux, EPERM on macOS
        pass
    print("killed by the watchdog", file=sys.stderr)
    sys.exit(124)
' "$WATCHDOG" make --no-print-directory "$@" 2>&1)
    rc=$?
}

# The module selection, through a stand-in for .skeleton/features with the
# same interface: `selected` prints the on slugs, core first, or fails with
# nothing on stdout; `check` prints its refusal on stderr; `suites -- <entry>…`
# prints the entries shell-quoted, minus the specify suite when specify is off.
# The stub reads the selection from .skeleton/stub-selected — the word ERROR
# makes `selected` and `check` fail — and fails `check` alone, with the file's
# text, while .skeleton/stub-check-fails exists.
ALL_ON='core pipeline conventions tdd review codex lots specify maestro guards terraform post-deploy agents-eval artifact-port codegraph ecc'
off_list() {  # off_list <slug>…: ALL_ON without them
    local s out=
    for s in $ALL_ON; do case " $* " in *" $s "*) ;; *) out="$out $s" ;; esac; done
    printf '%s\n' "${out# }"
}
select_modules() { printf '%s\n' "$2" > "$1/.skeleton/stub-selected"; }
features_stub() {
    mkdir -p "$1/.skeleton"
    cat > "$1/.skeleton/features" <<'STUB'
import os
import shlex
import sys

state = open(".skeleton/stub-selected").read().split()
cmd = sys.argv[1]
if cmd == "selected":
    if state == ["ERROR"]:
        sys.exit(1)
    print(" ".join(state))
elif cmd == "check":
    if state == ["ERROR"]:
        print("features: partial keys in .skeleton/project.json: every slug or none", file=sys.stderr)
        sys.exit(1)
    if os.path.exists(".skeleton/stub-check-fails"):
        print("features: " + open(".skeleton/stub-check-fails").read().strip(), file=sys.stderr)
        sys.exit(1)
elif cmd == "suites":
    entries = sys.argv[sys.argv.index("--") + 1:]
    if "specify" not in state:
        entries = [e for e in entries if ".claude/skills/specify/" not in e]
    print(" ".join(shlex.quote(e) for e in entries))
else:
    sys.exit(2)
STUB
    select_modules "$1" "$ALL_ON"
}

TARGETS='a:
	@echo ran-a
b:
	@echo ran-b
'
fixture empty "include skeleton.mk
PARALLEL =
$TARGETS"
fixture blank "include skeleton.mk
PARALLEL = $(printf ' \t ')
$TARGETS"
fixture undefined "include skeleton.mk
$TARGETS"
fixture self "include skeleton.mk
PARALLEL = a all
$TARGETS"
fixture filled "include skeleton.mk
PARALLEL = a b
$TARGETS"

# gate.yml reads every gate-ready refusal as "unfilled: skip make all", so
# gate-ready refusing a broken PARALLEL would turn CI green over it. It answers
# placeholders only, and leaves a broken PARALLEL to `all`: CI red, never green.
ci_red_not_skipped() {
    inner "$TMP/$1" -s gate-ready
    check "$1: make gate-ready lets CI run make all (exit 0, no skip)" '[ "$rc" = 0 ]'
    inner "$TMP/$1" -s all
    check "$1: …and make all fails on it, so CI goes red" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
}

for case in empty blank undefined; do
    ci_red_not_skipped "$case"
    inner "$TMP/$case" -s all
    check "$case PARALLEL: make all is refused, non-zero, and names the fix" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$EMPTY_MSG" <<<"$out"'
    inner "$TMP/$case" -s all
    check "$case PARALLEL: make all runs no target at all" '! grep -q "^ran-" <<<"$out"'
    inner "$TMP/$case" doctor
    check "$case PARALLEL: make doctor reports it as a ✗ line and fails" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "✗ $EMPTY_MSG" <<<"$out"'
done

ci_red_not_skipped self
inner "$TMP/self" -s all
check "PARALLEL naming all: make all is refused rather than run itself" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "PARALLEL names all" <<<"$out"'

# A PARALLEL that names no target make all would run as listed: a variable
# assignment or a flag left $(MAKE) with no goal, which ran the default goal.
fixture assign "include skeleton.mk
PARALLEL = X=1
$TARGETS"
fixture flag "include skeleton.mk
PARALLEL = -k
$TARGETS"
fixture path "include skeleton.mk
PARALLEL = web/lint
$TARGETS"
for case in assign flag path; do
    ci_red_not_skipped "$case"
    inner "$TMP/$case" -s all
    check "PARALLEL holding $case: make all is refused as not a plain target name" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "not a plain target name" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
done
# A target in PARALLEL that depends on all: the recursive make reaches all
# again, and refuses there.
fixture reenter "include skeleton.mk
PARALLEL = ci
ci: all
	@echo ran-ci
$TARGETS"
inner "$TMP/reenter" -s all
check "a PARALLEL target depending on all: make all refuses the re-entry, in bounded time" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "reached again from inside the gate" <<<"$out" && ! grep -q "^ran-ci" <<<"$out"'
fixture dotted "include skeleton.mk
PARALLEL = build.web_2 lint-all
build.web_2:
	@echo ran-build
lint-all:
	@echo ran-lint
"
inner "$TMP/dotted" -s all
check "plain names with dots, underscores and dashes still run (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx ran-build <<<"$out" && grep -qx ran-lint <<<"$out"'
inner "$TMP/dotted" -s gate-ready
check "…and gate-ready calls them ready" '[ "$rc" = 0 ]'

# A PARALLEL word with no rule behind it: a phony name with no recipe and no
# prerequisite, which make all would pass over with "Nothing to be done".
targets_file=$TMP/targets.out
fixture ghost "include skeleton.mk
.PHONY: a ghost
PARALLEL = a ghost
$TARGETS"
fixture ghost_dep "include skeleton.mk
.PHONY: a ghost
PARALLEL = a ghost
ghost: a
$TARGETS"
fixture ghost_nophony "include skeleton.mk
PARALLEL = a ghost
$TARGETS"
fixture ruled_words "include skeleton.mk
.PHONY: a agg
PARALLEL = a agg harness-linux
agg: a b
$TARGETS"
inner "$TMP/ghost" -s all
check "a phony PARALLEL word with no rule: make all is refused, names the word and the fix, runs nothing" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "PARALLEL names ghost" <<<"$out" && grep -qF "give it an explicit recipe" <<<"$out" && ! grep -q "^ran-" <<<"$out" && ! grep -q "Nothing to be done" <<<"$out"'
SKELETON_GATE_OUT=$targets_file inner "$TMP/ghost" -s gate-targets
check "…gate-targets refuses it too" '[ "$rc" != 0 ] && grep -qF "PARALLEL names ghost" <<<"$out"'
SKELETON_GATE_TARGETS=ghost inner "$TMP/ghost" -s gate-shard
check "…and gate-shard, even for a shard holding only it" '[ "$rc" != 0 ] && grep -qF "PARALLEL names ghost" <<<"$out"'
inner "$TMP/ghost" doctor
check "…and make doctor reports it as a ✗ line and fails" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "✗ PARALLEL names ghost" <<<"$out"'
inner "$TMP/ghost" -s gate-ready
check "…while gate-ready stays 0, so CI runs make all and goes red rather than skipping it" '[ "$rc" = 0 ]'
inner "$TMP/ghost_nophony" -s all
check "a ghost not in .PHONY: make all fails on its own with no rule to make it" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "No rule to make target" <<<"$out"'
inner "$TMP/ghost_dep" -s all
check "a phony word with only prerequisites is a rule, and runs (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out"'
inner "$TMP/ruled_words" -s gate-ready
check "a word with a recipe and a word with only prerequisites are not ghosts (must remain allowed)" '[ "$rc" = 0 ]'
SKELETON_GATE_OUT=$targets_file inner "$TMP/ruled_words" -s gate-targets
check "…and gate-targets lists them, harness-linux (defined in skeleton.mk) included" \
    '[ "$rc" = 0 ] && [ "$(cat "$targets_file")" = "$(printf "a\nagg\nharness-linux")" ]'
inner "$TMP/ruled_words" doctor
check "…and make doctor raises no PARALLEL line for them" '! grep -q "PARALLEL names" <<<"$out"'

# A word with no rule that names an existing path: make reports it up to date
# and `make all` passes over it. Not phony, so only the path tells.
fixture ghost_path "include skeleton.mk
PARALLEL = a test
$TARGETS"
mkdir -p "$TMP/ghost_path/test"
inner "$TMP/ghost_path" -s all
check "a rule-less PARALLEL word naming an existing path: make all is refused, names it and the fix, runs nothing" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "PARALLEL names test" <<<"$out" && grep -qF "existing file or directory" <<<"$out" && ! grep -q "^ran-" <<<"$out" && ! grep -q "Nothing to be done" <<<"$out"'
inner "$TMP/ghost_path" doctor
check "…and make doctor reports it as a ✗ line" '[ "$rc" != 0 ] && grep -qF "✗ PARALLEL names test" <<<"$out"'
fixture path_ruled "include skeleton.mk
PARALLEL = a test
test:
	@echo ran-test
$TARGETS"
mkdir -p "$TMP/path_ruled/test"
SKELETON_GATE_OUT=$targets_file inner "$TMP/path_ruled" -s gate-targets
check "gate-targets accepts a word that has a rule and names an existing path (it only checks the rule exists)" '[ "$rc" = 0 ]'
# The allowed input that does run: the same word declared phony.
fixture path_phony "include skeleton.mk
.PHONY: a test
PARALLEL = a test
test:
	@echo ran-test
$TARGETS"
mkdir -p "$TMP/path_phony/test"
inner "$TMP/path_phony" -s all
check "a phony word with a recipe that names an existing directory runs (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-test <<<"$out"'
# Known residual, not an allowed input: not phony, a recipe, an existing path.
# make calls it up to date, so the gate step does not run and make all passes.
inner "$TMP/path_ruled" -s all
check "known residual: a non-phony word with a recipe naming an existing directory is skipped as up to date, uncaught" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && ! grep -qx ran-test <<<"$out"'

# Phony with only a pattern rule behind it: the refusal says "explicit rule"
# and offers the fix that works for it.
fixture ghost_pattern "include skeleton.mk
.PHONY: a lint-x
PARALLEL = a lint-x
lint-%:
	@echo ran-pat-$*
$TARGETS"
inner "$TMP/ghost_pattern" -s all
check "a phony name with only a pattern rule: refused as having no explicit rule, with the fix" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "PARALLEL names lint-x" <<<"$out" && grep -qF "no explicit rule" <<<"$out" && grep -qF "take it out of .PHONY" <<<"$out"'

# .RECIPEPREFIX (GNU make 4): recipe lines start with the prefix, not a tab.
# A word whose recipe uses it has a rule and is not a ghost. Skipped, loudly,
# where make does not support it.
fixture recipeprefix "include skeleton.mk
.RECIPEPREFIX = >
.PHONY: a w d
PARALLEL = a w d
a:
> @echo ran-a
w:
> @echo ran-w
d: w
"
mkdir -p "$TMP/probe_rp"
printf '.RECIPEPREFIX = >\nx:\n> @echo rp-ok\n' > "$TMP/probe_rp/Makefile"
inner "$TMP/probe_rp" -s x
if grep -qx rp-ok <<<"$out"; then
    inner "$TMP/recipeprefix" -s all
    check ".RECIPEPREFIX recipes count as rules: make all runs them, no ghost refusal (must remain allowed)" \
        '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-w <<<"$out" && ! grep -q "PARALLEL names" <<<"$out"'
    fixture recipeprefix_todo "include skeleton.mk
.RECIPEPREFIX = >
PARALLEL = a
a:
> \$(call todo,<a cmd>)
"
    inner "$TMP/recipeprefix_todo" -s gate-ready
    check ".RECIPEPREFIX: a placeholder recipe is still read as a placeholder" '[ "$rc" != 0 ] && grep -q "still placeholders: a" <<<"$out"'
else
    echo "  skip .RECIPEPREFIX cases: this make ($(make --version | head -1)) does not support it"
fi

# The input that must keep working: a filled PARALLEL.
inner "$TMP/filled" -s all
check "filled PARALLEL: make all runs every target and passes" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-b <<<"$out" && grep -q "gate: all steps passed" <<<"$out"'
inner "$TMP/filled" -s gate-ready
check "filled PARALLEL: make gate-ready says ready" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/filled" doctor
check "filled PARALLEL: make doctor says nothing about it" '! grep -q "PARALLEL" <<<"$out"'

# doctor and CLAUDE.md: Claude Code reads AGENTS.md only through its
# @AGENTS.md import, so a CLAUDE.md without it — or none — is a ✗ line.
CLAUDE_MSG='CLAUDE.md is missing or does not import @AGENTS.md'
printf '# Our notes\n\nUse pnpm.\n' > "$TMP/filled/CLAUDE.md"
inner "$TMP/filled" doctor
check "make doctor fails on a CLAUDE.md that does not import @AGENTS.md" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "✗ $CLAUDE_MSG" <<<"$out"'
rm "$TMP/filled/CLAUDE.md"
inner "$TMP/filled" doctor
check "…and on no CLAUDE.md at all" 'grep -qF "✗ $CLAUDE_MSG" <<<"$out"'
printf '# Our notes\n\n@AGENTS.md\n\nUse pnpm.\n' > "$TMP/filled/CLAUDE.md"
inner "$TMP/filled" doctor
check "a CLAUDE.md importing @AGENTS.md among its own lines passes it (must remain allowed)" \
    '! grep -q "CLAUDE.md" <<<"$out"'
printf '# Our notes\n\n@./AGENTS.md\n' > "$TMP/filled/CLAUDE.md"
inner "$TMP/filled" doctor
check "…and so does one importing it as @./AGENTS.md" '! grep -q "CLAUDE.md" <<<"$out"'
rm "$TMP/filled/CLAUDE.md"
printf '# Rules\n' > "$TMP/filled/AGENTS.md"
ln -s AGENTS.md "$TMP/filled/CLAUDE.md"
inner "$TMP/filled" doctor
check "…and a CLAUDE.md that is a symlink to AGENTS.md" '! grep -q "CLAUDE.md" <<<"$out"'
rm "$TMP/filled/CLAUDE.md"
printf '# Notes\n' > "$TMP/filled/OTHER.md"
ln -s OTHER.md "$TMP/filled/CLAUDE.md"
inner "$TMP/filled" doctor
check "but not a symlink to another file without the import" 'grep -qF "✗ $CLAUDE_MSG" <<<"$out"'
rm "$TMP/filled/CLAUDE.md" "$TMP/filled/OTHER.md" "$TMP/filled/AGENTS.md"

# doctor and the gate's toolchain: a filled gate one of whose jobs installs
# nothing on CI's runner (the one make all job, or a shard's leg: base, its
# profile, gate) is a · line, read through the renderer; every job installing a
# step, or a gate still unfilled, says nothing about it.
TOOLCHAIN_MSG="installs nothing on a job that runs it"
fixture unfilled "include skeleton.mk
PARALLEL = a
a:
	\$(call todo,<a cmd>)
"
mkdir -p "$TMP/filled/.skeleton" "$TMP/unfilled/.skeleton"
for d in filled unfilled; do cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/$d/.skeleton/"; done
EMPTY_CONFIG='{"version": 3, "toolchain": {"profiles": {"base": []}}}'
printf '%s\n' "$EMPTY_CONFIG" > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "make doctor notes a filled gate with empty base and gate profiles, as a · line" \
    'grep -q "^· .*$TOOLCHAIN_MSG" <<<"$out"'
printf '{"version": 3, "toolchain": {"profiles": {"base": [], "gate": [{"name": "x", "run": ["true"]}]}}}\n' \
    > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…and says nothing once a profile holds a step (must remain allowed)" '! grep -q "$TOOLCHAIN_MSG" <<<"$out"'
GO_PROFILE='"go": [{"name": "Set up Go", "run": ["true"]}], "node": [{"name": "Set up Node", "run": ["true"]}]'
printf '{"version": 3, "toolchain": {"profiles": {"base": [], "gate": [], %s}}, "shards": [%s, %s]}\n' "$GO_PROFILE" \
    '{"name": "api", "targets": ["a"], "profile": "go"}' '{"name": "web", "targets": ["b"], "profile": "node"}' \
    > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…nor when base and gate are empty but every shard's leg installs its own profile (must remain allowed)" '! grep -q "$TOOLCHAIN_MSG" <<<"$out"'
printf '{"version": 3, "toolchain": {"profiles": {"base": [], "gate": [], %s}}, "shards": [%s, %s, %s]}\n' "$GO_PROFILE" \
    '{"name": "api", "targets": ["a"], "profile": "go"}' '{"name": "web", "targets": ["b"], "profile": "node"}' '{"name": "docs", "targets": ["c"]}' \
    > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…but notes a shard with no profile whose leg, base and gate empty, installs nothing" 'grep -q "^· .*$TOOLCHAIN_MSG" <<<"$out"'
for bad in '' '{' '{"version": 3}' '[]'; do
    if [ -n "$bad" ]; then printf '%s\n' "$bad" > "$TMP/filled/.skeleton/project.json"; else rm -f "$TMP/filled/.skeleton/project.json"; fi
    inner "$TMP/filled" doctor
    check "…nor for a project.json that is ${bad:-missing}, which make harness reports instead" \
        '! grep -q "$TOOLCHAIN_MSG" <<<"$out"'
done
# doctor and a refused project.json: the renderer's own words in one ✗ line, the exit 1; a v3 file, none.
V2_DOCTOR_MSG='`version` 2 predates schema 3: set `version` to 3; nothing else changes'
printf '{"version": 2, "toolchain": {"profiles": {"base": [{"name": "x", "run": ["true"]}]}}}\n' > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "make doctor prints a v2 project.json's refusal as a ✗ line and fails" \
    '[ "$rc" != 0 ] && grep -qF "✗ render: .skeleton/project.json: version: $V2_DOCTOR_MSG" <<<"$out"'
check "…and the same words as render validate" \
    '[ "$(cd "$TMP/filled" && .skeleton/render validate --config .skeleton/project.json 2>&1)" = "render: .skeleton/project.json: version: $V2_DOCTOR_MSG" ]'
printf '{"version": 1, "toolchain": {"profiles": {"base": []}}, "command_permissions": {}}\n' > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…a v1 file's, with its four keys" '[ "$rc" != 0 ] && grep -qF "✗ render:" <<<"$out" && grep -qF "delete the top-level \`command_permissions\`, and the profiles" <<<"$out"'
inner "$TMP/filled" skeleton-render
check "make skeleton-render says the same and exits non-zero" '[ "$rc" != 0 ] && grep -qF "delete the top-level \`command_permissions\`, and the profiles" <<<"$out"'
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "a\\\\cb": 1}\n' > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…and a diagnostic holding a backslash-c is printed whole, never cut by echo" '[ "$rc" != 0 ] && grep -qF "unknown key \`a\\cb\`" <<<"$out"'
# doctor stops at need_features while a features block sits in a v2 file: the reason it prints is the hand edit.
printf '{"version": 2, "toolchain": {"profiles": {"base": []}}, "features": {"core": {"on": true, "rev": 1}}}\n' > "$TMP/filled/.skeleton/project.json"
cp "$ROOT/.skeleton/features" "$ROOT/.skeleton/catalogue.json" "$TMP/filled/.skeleton/"
inner "$TMP/filled" doctor
check "make doctor on a v2 file holding features says the hand edit, not to run the sync, and fails" \
    '[ "$rc" != 0 ] && grep -qF "set \`version\` to 3; nothing else changes" <<<"$out" && ! grep -q "run the skeleton\|first" <<<"$out"'
check "…and its output opens with the one ✗ render: line, before the feature output" \
    'case "$(head -n1 <<<"$out")" in "✗ render: "*) true ;; *) false ;; esac && [ "$(grep -c "^✗ render:" <<<"$out")" -eq 1 ]'
python3 -I -c 'import json, sys; mods = json.load(open(sys.argv[1]))["modules"]; print(json.dumps({"version": 3, "toolchain": {"profiles": {"base": []}}, "features": {k: {"on": True, "rev": m["rev"]} for k, m in mods.items()}}))' "$ROOT/.skeleton/catalogue.json" > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…while a v3 file holding a valid features block prints no ✗ render: line (must remain allowed)" '! grep -q "^✗ render:" <<<"$out"'
rm -f "$TMP/filled/.skeleton/features" "$TMP/filled/.skeleton/catalogue.json"
printf '{"version": 3, "toolchain": {"profiles": {"base": [{"name": "x", "run": ["true"]}]}}}\n' > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…while a v3 file prints no schema line (must remain allowed)" '! grep -q "✗ render:" <<<"$out"'
printf '%s\n' "$EMPTY_CONFIG" > "$TMP/unfilled/.skeleton/project.json"
inner "$TMP/unfilled" doctor
check "…nor while the gate is still unfilled" '! grep -q "$TOOLCHAIN_MSG" <<<"$out"'
rm -rf "$TMP/filled/.skeleton"; seed_lock filled

# doctor and the retired docs_check exception: a ✗ line in the renderer's own words, nothing without the block.
mkdir -p "$TMP/filled/.skeleton"
cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/filled/.skeleton/"
DOCS_CONFIG='{"version": 3, "toolchain": {"profiles": {"base": [{"name": "x", "run": ["true"]}]}}'
DOCS_BLOCK='"docs_check": {"root_max": 65536, "outside_max": 40000, "reason": "long project", "accepted_by": "Joyd", "accepted_on": "2026-10-26"}'
DOCS_RETIRED='unknown key `docs_check`: the signed `AGENTS.md` ceiling exception is retired: delete the `docs_check` block; nothing else changes (docs/project-json.md § The `AGENTS.md` ceilings)'
printf '%s, %s}\n' "$DOCS_CONFIG" "$DOCS_BLOCK" > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "make doctor refuses a docs_check block with a ✗ line in the renderer's words, and fails" \
    '[ "$rc" != 0 ] && [ "$(grep -c "^✗ .*is retired" <<<"$out")" = 1 ] && grep -qF "$DOCS_RETIRED" <<<"$out" && ! grep -q "docs-check ceilings" <<<"$out"'
printf '%s}\n' "$DOCS_CONFIG" > "$TMP/filled/.skeleton/project.json"
inner "$TMP/filled" doctor
check "…and says nothing of it without the block (must remain allowed)" '! grep -q "docs_check\|docs-check ceilings" <<<"$out"'
rm -rf "$TMP/filled/.skeleton"; seed_lock filled

# doctor and .skeleton/settings-lift: nothing, one · line, a ✗ line, a refused link.
mkdir -p "$TMP/filled/.skeleton" "$TMP/filled/.claude"
cp "$ROOT/.skeleton/settings-merge" "$TMP/filled/.skeleton/settings-merge"
LIFT_ENTRY='Read(//**/*.tfvars)'
printf '{"permissions": {"deny": ["%s", "Read(//**/*.tfstate)"]}}\n' "$LIFT_ENTRY" > "$TMP/filled/.skeleton/required-settings.json"
printf '# lifts nothing\n' > "$TMP/filled/.skeleton/settings-lift"
inner "$TMP/filled" doctor
check "make doctor prints nothing for a comment-only settings-lift" '! grep -q "settings-lift" <<<"$out"'
printf '# safe\n%s\n' "$LIFT_ENTRY" > "$TMP/filled/.skeleton/settings-lift"
inner "$TMP/filled" doctor
check "…one · line for a valid lift, naming how wide it is, and no ✗ for it" \
    '[ "$(grep -c "^· lifted by .skeleton/settings-lift" <<<"$out")" = 1 ] && grep -qF "applies to every matching path on this machine): $LIFT_ENTRY" <<<"$out" && ! grep -q "✗ .skeleton/settings-lift" <<<"$out"'
printf '{"permissions": {"deny": ["%s"]}}\n' "$LIFT_ENTRY" > "$TMP/filled/.claude/settings.json"
inner "$TMP/filled" doctor
check "…saying so when .claude/settings.json still holds the lifted entry" \
    'grep -qF "lifted, but still held in .claude/settings.json — delete it by hand to take effect" <<<"$out"'
rm -f "$TMP/filled/.claude/settings.json"
printf 'Read(//**/*.tfvar)\n' > "$TMP/filled/.skeleton/settings-lift"
inner "$TMP/filled" doctor
check "an invalid lift line prints ✗ and doctor exits non-zero" '[ "$rc" != 0 ] && grep -q "✗ .skeleton/settings-lift" <<<"$out"'
printf '# safe\n%s\n' "$LIFT_ENTRY" > "$TMP/filled/real-lift"
rm "$TMP/filled/.skeleton/settings-lift"; ln -s ../real-lift "$TMP/filled/.skeleton/settings-lift"
inner "$TMP/filled" doctor
check "a symlinked lift file prints ✗ naming the link, and lifts nothing" \
    '[ "$rc" != 0 ] && grep -q "✗ .skeleton/settings-lift.*symlink" <<<"$out" && ! grep -q "^· lifted by" <<<"$out"'
rm "$TMP/filled/.skeleton/settings-lift"; printf '# safe\n%s\n' "$LIFT_ENTRY" > "$TMP/filled/.skeleton/settings-lift"
mkdir -p "$TMP/filled/.claude"; printf '{not json' > "$TMP/filled/.claude/settings.json"
inner "$TMP/filled" doctor
check "an unparseable .claude/settings.json is named, not blamed on the lift list" \
    '[ "$rc" != 0 ] && grep -q "✗ .claude/settings.json could not be read" <<<"$out" && ! grep -q "✗ .skeleton/settings-lift" <<<"$out"'
rm -rf "$TMP/filled/.skeleton" "$TMP/filled/.claude" "$TMP/filled/real-lift"; seed_lock filled

# A Makefile still holding placeholders: its gate is unready on the
# placeholders it runs, never on PARALLEL —
# the shape the skeleton seeds, as a fixture, so a project that filled its
# own Makefile in does not turn this suite red.
fixture placeholder "include skeleton.mk
PARALLEL = a b
a:
	@echo ran-a
b:
	\$(call todo,<b cmd>)
c:
	\$(call todo,<c cmd>)
"
inner "$TMP/placeholder" -s gate-ready
check "a Makefile with placeholders: make gate-ready is unready on the one PARALLEL runs, not on PARALLEL" \
    '[ "$rc" != 0 ] && grep -q "still placeholders: b$" <<<"$out" && ! grep -q "PARALLEL" <<<"$out"'

# A PARALLEL word make has no rule for at all: `make all` fails on it, so CI
# goes red, and gate-ready, which answers placeholders only, never skips it.
# A name still in .PHONY with no recipe, or a non-phony name that is an existing
# path, is refused by make all itself (the cases after the dotted fixture).
fixture ghost_plain "include skeleton.mk
PARALLEL = a ghost
$TARGETS"
ci_red_not_skipped ghost_plain
inner "$TMP/ghost_plain" -s all
check "ghost_plain: make all fails on the name make has no rule for" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "No rule to make target" <<<"$out"'
# Must remain allowed: a name whose only rule is in skeleton.mk, one in a
# file the Makefile includes, and an aggregate with prerequisites and no recipe.
fixture ruled_elsewhere "include skeleton.mk
include more.mk
PARALLEL = harness-linux fromfile agg
agg: fromfile
$TARGETS"
printf 'fromfile:\n\t@echo ran-fromfile\n' > "$TMP/ruled_elsewhere/more.mk"
inner "$TMP/ruled_elsewhere" -s gate-ready
check "PARALLEL naming a skeleton.mk target, an included file's target and a recipe-less aggregate is ready (must remain allowed)" \
    '[ "$rc" = 0 ] && [ -z "$out" ]'

# The placeholder scan reads rule headers as make does: `::`, `name:dep`,
# `name :` and several targets on one header.
fixture headers "include skeleton.mk
PARALLEL = dc dep sp m1 m2 filled last
dc::
	\$(call todo,<dc cmd>)
dep:filled
	\$(call todo,<dep cmd>)
sp :
	@echo ran-sp
m1 m2:
	@echo ran-m
filled:
	@echo ran-filled
last:
	\$(call todo,<last cmd>)
"
inner "$TMP/headers" -s gate-ready
check "gate-ready is unready on exactly the placeholders: a :: header, a name:dep header and the target after the filled ones" \
    '[ "$rc" != 0 ] && grep -q "still placeholders: dc dep last$" <<<"$out"'
check "…and does not charge a filled target (name :, a b:) with a placeholder" \
    '! grep -qE "sp|m1|m2|filled" <<<"$out"'
fixture headers_filled "include skeleton.mk
PARALLEL = sp m1 m2
sp :
	@echo ran-sp
m1 m2:
	@echo ran-m
"
inner "$TMP/headers_filled" -s gate-ready
check "a gate of filled name : and a b: targets is ready (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'

# A placeholder reached through prerequisites keeps the gate unready.
fixture resolved_todo "include skeleton.mk
PARALLEL = agg
agg: half
half:
	\$(call todo,<cmd>)
"
inner "$TMP/resolved_todo" -s gate-ready
check "an aggregate reaching a placeholder is unfilled, not ready" \
    '[ "$rc" != 0 ] && grep -q "still placeholders: agg" <<<"$out"'
fixture resolved_good "include skeleton.mk
PARALLEL = agg py-lint
agg: one two
one:
	@echo ran-one
two:
	@echo ran-two
%-lint:
	@echo ran-\$@
"
inner "$TMP/resolved_good" -s gate-ready
check "an aggregate of filled targets and a pattern-rule target are ready (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/resolved_good" -s all
check "…and make all runs them" '[ "$rc" = 0 ] && grep -q "^ran-one" <<<"$out" && grep -q "^ran-py-lint" <<<"$out"'
# A Makefile that reads the gate's answer while it is parsed: the probe's own
# make sees SKELETON_RULE_SCAN under -q and does not scan again, so this ends.
fixture parse_read "include skeleton.mk
PARALLEL = a
ifneq (\$(UNFILLED_IN_GATE),)
endif
a:
	@echo ran-a
"
inner "$TMP/parse_read" -s gate-ready
check "a Makefile reading UNFILLED_IN_GATE at parse time does not recurse (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
# make 3.81 puts a long option first in MAKEFLAGS and the letters after it:
# the guard must still see the scan's -q there.
inner "$TMP/parse_read" --no-print-directory -s gate-ready
check "…nor with a long option on the outer make, which make 3.81 lists first" '[ "$rc" = 0 ] && [ -z "$out" ]'
# Only the placeholder's own form is one: a recipe that names it in passing is
# a filled target.
fixture todo_text "include skeleton.mk
PARALLEL = a
a:
	@echo remember to call todo later
"
inner "$TMP/todo_text" -s gate-ready
check "a recipe merely mentioning call todo is filled (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
# A target make builds through an implicit rule is never resolved by the scan,
# which runs no goal: it is left to make all, never refused.
fixture implicit "include skeleton.mk
PARALLEL = agg
.PHONY: agg
agg: gen.check
%.check:
	@echo ran-\$@
"
inner "$TMP/implicit" -s gate-ready
check "an aggregate of a pattern-rule target is accepted (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/implicit" -s all
check "…and make all runs it" '[ "$rc" = 0 ] && grep -q "^ran-gen.check" <<<"$out"'
# The scan's recursion guard is honoured only under -q: one left in a caller's
# environment must not empty the answer, or a placeholder would read as filled.
fixture leaked "include skeleton.mk
PARALLEL = b
b:
	\$(call todo,<cmd>)
"
SKELETON_RULE_SCAN=1 inner "$TMP/leaked" -s gate-ready
check "SKELETON_RULE_SCAN in the environment does not hide a placeholder from gate-ready" \
    '[ "$rc" != 0 ] && grep -q "still placeholders: b" <<<"$out"'
# Reading the rule database runs no recipe: not even a `+` line, which `-n`
# would have run.
fixture sidefx "include skeleton.mk
PARALLEL = s
s:
	+@touch side-effect
"
inner "$TMP/sidefx" -s gate-ready
check "make gate-ready runs no recipe of the gate, a + line included" '[ "$rc" = 0 ] && [ ! -e "$TMP/sidefx/side-effect" ]'

# The project's own Makefile, whatever it holds: gate-ready either passes
# silently or names its placeholders. A property of any valid Makefile, never the skeleton's
# shipped values — a project fills those in (why: the oss-skeleton decision history, OSS-Ventures/oss-skeleton docs/decisions.md).
printf 'skeleton-mk-print-parallel:\n\t@printf "%%s\\n" $(PARALLEL)\n' > "$TMP/print.mk"
inner "$ROOT" -s gate-ready
check "the project's Makefile: make gate-ready passes silently or names its placeholders, never PARALLEL" \
    '{ [ "$rc" = 0 ] && [ -z "$out" ]; } || { [ "$rc" != 0 ] && grep -q "still placeholders" <<<"$out" && ! grep -q "PARALLEL" <<<"$out"; }'

# The skeleton itself: the Makefile it seeds lists the Linux harness and the
# gate steps, and, as a project receives it, its gate is unready on its
# placeholders, not on PARALLEL — so a fresh clone runs the guards under Linux
# and never ships a green unfilled gate (why: the oss-skeleton decision history,
# OSS-Ventures/oss-skeleton docs/decisions.md). Read in a fixture with no
# origin: in the skeleton's own checkout .skeleton/self.mk declares the gate.
if bash "$HERE/is-skeleton" "$ROOT"; then
    fixture shipped "$(cat "$ROOT/Makefile")
"
    inner "$TMP/shipped" -s -f Makefile -f "$TMP/print.mk" skeleton-mk-print-parallel
    check "the shipped Makefile: PARALLEL lists the Linux harness and the gate steps" \
        '[ "$rc" = 0 ] && [ "$(tr "\n" " " <<<"$out")" = "harness-linux lint types coverage iac " ]'
    inner "$TMP/shipped" -s gate-ready
    check "the shipped Makefile: make gate-ready is unready on its placeholders, not on PARALLEL" \
        '[ "$rc" != 0 ] && grep -q "still placeholders: lint types coverage iac$" <<<"$out" && ! grep -q "PARALLEL" <<<"$out"'
    inner "$ROOT" -s -f Makefile -f "$TMP/print.mk" skeleton-mk-print-parallel
    check "the skeleton's own checkout: PARALLEL is its declared gate, the Linux harness" \
        '[ "$rc" = 0 ] && [ "$(tr "\n" " " <<<"$out")" = "harness-linux " ]'
    inner "$ROOT" -s gate-ready
    check "the skeleton's own checkout: make gate-ready passes" '[ "$rc" = 0 ] && [ -z "$out" ]'
    check "the seeded Makefile does not name .skeleton/self.mk" '! grep -qF .skeleton/self.mk "$ROOT/Makefile"'
    check "self.mk declares the Linux harness as the skeleton's gate" \
        '[ "$(grep -v "^#" "$ROOT/.skeleton/self.mk")" = "override PARALLEL = harness-linux" ]'
else
    echo "  skip the shipped Makefile's pins and self.mk: not the skeleton's own checkout"
fi

# make help: a target with a `## name: description` line is listed with it, one
# without is not.
fixture helped "include skeleton.mk
PARALLEL = a
## a: the documented one
a:
	@echo ran-a
undocumented:
	@echo ran-u
## build.web_2: a dotted one
build.web_2:
	@echo ran-d
"
inner "$TMP/helped" help
check "make help lists a target that has a ## line, with its description" \
    '[ "$rc" = 0 ] && grep -qE "^a +the documented one" <<<"$out"'
check "…and omits a target that has none (must remain allowed to exist)" '! grep -q "undocumented" <<<"$out"'
check "…and lists skeleton.mk's own documented targets" 'grep -qE "^doctor " <<<"$out"'
check "…and a dotted target name, which the gate accepts too" 'grep -qE "^build\.web_2 +a dotted one" <<<"$out"'
check "…and lists doctor and harness-docs, the setup and doc targets a project runs" 'grep -qE "^doctor " <<<"$out" && grep -qE "^harness-docs " <<<"$out"'
check "…but not the plumbing CI and local-gate call, nor the skeleton-only targets, in a project" \
    '! grep -qE "^(whole-gate-env|gate-targets|gate-shard|flake-ready|harness-native-ok|skeleton-update-prepare|catalogue-profiles|artifact-port-browser) " <<<"$out"'
INNER_ENV=(SKELETON_GATE_OUT="$TMP/helped/targets")
inner "$TMP/helped" -s gate-targets
INNER_ENV=()
check "…and a plumbing target left out of help still runs (must remain allowed)" '[ "$rc" = 0 ] && [ "$(cat "$TMP/helped/targets")" = a ]'

# DOCTOR_HOOK is never exported: a project's failing hook must not reach any
# other recipe — make harness runs this suite's own doctor fixtures.
fixture unexported "include skeleton.mk
PARALLEL = a
DOCTOR_HOOK = exit 1
probe:
	@echo \"[\$\$DOCTOR_HOOK]\"
"
inner "$TMP/unexported" probe
check "a project's DOCTOR_HOOK does not reach another recipe's environment" '[ "$rc" = 0 ] && grep -qx "\[\]" <<<"$out"'

# doctor and DOCTOR_HOOK. A clean fixture passes every check doctor makes of its
# own — a git repo with core.hooksPath set, a settings.json naming the
# secret-dump guard, a CLAUDE.md importing @AGENTS.md, a codex-run that passes —
# a .githooks/pre-commit Git can run — so the exit code is the hook's alone.
# It needs jq, as doctor does.
fixture hooked "include skeleton.mk
PARALLEL = a
$TARGETS"
(
    cd "$TMP/hooked" || exit 1
    git init -q . && git config core.hooksPath .githooks
    mkdir -p .claude/bin
    printf '{"hooks": "block-secret-dump.py"}\n' > .claude/settings.json
    printf '#!/bin/sh\nexit 0\n' > .claude/bin/codex-run; chmod +x .claude/bin/codex-run
    printf '@AGENTS.md\n' > CLAUDE.md
    mkdir -p .githooks
    for h in pre-commit pre-merge-commit pre-push; do printf '#!/bin/sh\nexit 0\n' > .githooks/$h; chmod +x .githooks/$h; done
)
# A copy whose codex-run fails and whose settings.json registers no secret-dump
# guard: a ✗ for each with every module on, none for a module that is off.
cp -R "$TMP/hooked" "$TMP/hooked-modules"
printf '#!/bin/sh\necho "codex: not logged in" >&2\nexit 1\n' > "$TMP/hooked-modules/.claude/bin/codex-run"
printf '{}\n' > "$TMP/hooked-modules/.claude/settings.json"
features_stub "$TMP/hooked-modules"
# PyYAML is the one dependency a host may lack; a shim answers its import check
# and runs the real python3 for everything else, so this case needs only jq.
mkdir -p "$TMP/shim"
REAL_PY=$(command -v python3)
printf '#!/bin/sh\ncase "$*" in *"import yaml"*) exit 0;; esac\nexec "%s" "$@"\n' "$REAL_PY" > "$TMP/shim/python3"
chmod +x "$TMP/shim/python3"
export PATH="$TMP/shim:$PATH"
inner "$TMP/hooked" doctor
if [ "$rc" = 0 ] && grep -q "clone is set up" <<<"$out"; then
    check "doctor with DOCTOR_HOOK unset passes a clean clone as before" 'true'
    inner "$TMP/hooked" doctor DOCTOR_HOOK='echo "· hook ran"; exit 0'
    check "a hook that exits 0 does not fail doctor, and its output is shown" \
        '[ "$rc" = 0 ] && grep -q "· hook ran" <<<"$out" && grep -q "clone is set up" <<<"$out"'
    inner "$TMP/hooked" doctor DOCTOR_HOOK='echo "✗ deps missing"; exit 1'
    check "a hook that exits 1 fails doctor, and its output is shown" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "✗ deps missing" <<<"$out" && ! grep -q "clone is set up" <<<"$out"'
    inner "$TMP/hooked" doctor DOCTOR_HOOK='[ -n "$$HOOK_TEST_UNSET" ] || { echo "✗ var unset"; exit 1; }'
    check "a hook reading a shell variable written \$\$ sees it, and fails when it is unset" \
        '[ "$rc" != 0 ] && grep -q "✗ var unset" <<<"$out"'
    inner "$TMP/hooked" doctor HOOK_TEST_SET=yes DOCTOR_HOOK='[ -n "$$HOOK_TEST_SET" ] || { echo "✗ var unset"; exit 1; }'
    check "…and passes when it is set (must remain allowed)" '[ "$rc" = 0 ] && ! grep -q "✗ var unset" <<<"$out"'
    inner "$TMP/hooked" doctor DOCTOR_HOOK='set -e; false; echo continued'
    check "a hook's own set -e holds: a failing command stops it and fails doctor" \
        '[ "$rc" != 0 ] && ! grep -q continued <<<"$out" && grep -q "✗ DOCTOR_HOOK exited non-zero" <<<"$out"'
    inner "$TMP/hooked" doctor DOCTOR_HOOK='echo "unterminated'
    check "a hook that does not parse fails alone: doctor still reports it" \
        '[ "$rc" != 0 ] && grep -q "✗ DOCTOR_HOOK exited non-zero" <<<"$out"'
    inner "$TMP/hooked" doctor DOCTOR_HOOK="echo 'it''s a,b (c)'"
    check "a hook with quotes, a comma and parentheses runs as written (must remain allowed)" \
        '[ "$rc" = 0 ] && grep -q "its a,b (c)" <<<"$out"'
    # The last line must not read as "done" while a gate target is a placeholder.
    cp -R "$TMP/hooked" "$TMP/hooked-unfilled"
    printf 'include skeleton.mk\nPARALLEL = a\na:\n\t$(call todo,<cmd>)\n' > "$TMP/hooked-unfilled/Makefile"
    inner "$TMP/hooked-unfilled" doctor
    check "doctor with an unfilled gate target ends saying the gate is not set up, and still exits 0" \
        '[ "$rc" = 0 ] && tail -n 1 <<<"$out" | grep -q "clone is set up — the gate is not"'
    printf 'include skeleton.mk\nPARALLEL = build.Web_2\nbuild.Web_2:\n\t$(call todo,<cmd>)\n' > "$TMP/hooked-unfilled/Makefile"
    inner "$TMP/hooked-unfilled" doctor
    check "…for a dotted, capitalised placeholder too, the name grammar PARALLEL accepts" \
        '[ "$rc" = 0 ] && tail -n 1 <<<"$out" | grep -q "clone is set up — the gate is not"'
    inner "$TMP/hooked" doctor
    check "…and a filled gate ends with the plain line (must remain allowed)" \
        '[ "$rc" = 0 ] && [ "$(tail -n 1 <<<"$out")" = "✓ clone is set up" ]'
    # The project's spec checker: spec-check --doctor is the one validator, so doctor shows its line.
    cp -R "$TMP/hooked" "$TMP/hooked-spec"
    (cd "$TMP/hooked-spec" && mkdir -p .skeleton && printf '#!/bin/sh\nexit 0\n' > .skeleton/project-spec-check \
        && chmod 755 .skeleton/project-spec-check && git add -A && git -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm c)
    inner "$TMP/hooked-spec" doctor
    check "doctor notes a committed project spec checker as a · line and still passes" \
        '[ "$rc" = 0 ] && grep -q "^· project spec checker: .skeleton/project-spec-check$" <<<"$out"'
    features_stub "$TMP/hooked-spec"
    for on in "specify" "maestro"; do
        select_modules "$TMP/hooked-spec" "core $on"
        inner "$TMP/hooked-spec" doctor
        check "doctor with only $on on shows the project spec checker line" \
            '[ "$rc" = 0 ] && grep -q "^· project spec checker: .skeleton/project-spec-check$" <<<"$out"'
    done
    select_modules "$TMP/hooked-spec" "core pipeline"
    inner "$TMP/hooked-spec" doctor
    check "doctor with specify and maestro both off omits the project spec checker line" \
        '! grep -q "project spec checker" <<<"$out"'
    rm -f "$TMP/hooked-spec/.skeleton/features" "$TMP/hooked-spec/.skeleton/stub-selected"
    (cd "$TMP/hooked-spec" && rm .skeleton/project-spec-check && ln -s /bin/true .skeleton/project-spec-check \
        && git add -A && git -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false commit -qm link)
    inner "$TMP/hooked-spec" doctor
    check "doctor fails with a ✗ line on a symlinked project spec checker" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "^✗ project spec checker: " <<<"$out" && ! grep -q "clone is set up" <<<"$out"'
    # Every worktree runs the hooks its own checkout holds: core.hooksPath is the
    # relative .githooks, so a worktree on a branch without it runs none.
    # Git reports each worktree by its physical path: /var is /private/var on macOS.
    PTMP=$(cd "$TMP" && pwd -P)
    WTR="$PTMP/wt-repo"
    cp -R "$TMP/hooked" "$WTR"
    (
        cd "$WTR" || exit 1
        g() { git -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
        mv .githooks "$PTMP/wt-githooks" && g add -A && g commit -qm before-skeleton && g branch old \
            && mv "$PTMP/wt-githooks" .githooks && g add -A && g commit -qm skeleton \
            && g worktree add -q "$PTMP/wt old" old \
            && g worktree add -q -b healthy "$PTMP/wt-healthy" \
            && g worktree add -q -b noexec "$PTMP/wt-noexec" && chmod -x "$PTMP/wt-noexec/.githooks/pre-commit" \
            && g worktree add -q -b gone "$PTMP/wt-gone" && rm -rf "$PTMP/wt-gone" \
            && g worktree add -q -b locked "$PTMP/wt-locked" && g worktree lock "$PTMP/wt-locked" && rm -rf "$PTMP/wt-locked"
    ) >/dev/null 2>&1 || check "the worktree fixture could be built" 'false'
    inner "$WTR" doctor
    check "doctor fails with a ✗ naming a worktree whose branch has no .githooks/" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "✗ worktree $PTMP/wt old" <<<"$out" && ! grep -q "clone is set up" <<<"$out"'
    check "…and with a ✗ naming a worktree whose .githooks/pre-commit is not executable" \
        'grep -qF "✗ worktree $PTMP/wt-noexec" <<<"$out"'
    check "…and the ✗ names the fix" \
        'grep "✗ worktree $PTMP/wt old" <<<"$out" | grep -q "git worktree remove"'
    check "a healthy worktree and the main one get no ✗ (must remain allowed)" \
        '! grep -qF "$PTMP/wt-healthy" <<<"$out" && ! grep -qE "✗ worktree $WTR( |:|$)" <<<"$out"'
    check "a prunable worktree, and a locked one whose directory is gone, are skipped" \
        '! grep -qF "$PTMP/wt-gone" <<<"$out" && ! grep -qF "$PTMP/wt-locked" <<<"$out"'
    (cd "$WTR" && git config extensions.worktreeConfig true \
        && git worktree add -q -b elsewhere "$PTMP/wt-elsewhere" && git -C "$PTMP/wt-elsewhere" config --worktree core.hooksPath /dev/null \
        && git worktree add -q -b samepath "$PTMP/wt-samepath" && git -C "$PTMP/wt-samepath" config --worktree core.hooksPath .githooks \
        && git worktree add -q -b nopush "$PTMP/wt-nopush" && rm "$PTMP/wt-nopush/.githooks/pre-push" \
        && git worktree add -q -b dangling "$PTMP/wt-dangling" && rm "$PTMP/wt-dangling/.githooks/pre-commit" \
        && ln -s "$PTMP/no-such-hook" "$PTMP/wt-dangling/.githooks/pre-commit") >/dev/null 2>&1 \
        || check "the per-worktree hooksPath fixture could be built" 'false'
    inner "$WTR" doctor
    check "a worktree whose own core.hooksPath points away from .githooks gets a ✗" \
        '[ "$rc" != 0 ] && grep -qF "✗ worktree $PTMP/wt-elsewhere uses core.hooksPath" <<<"$out"'
    check "a worktree whose own core.hooksPath is .githooks gets no ✗ (must remain allowed)" \
        '! grep -qF "$PTMP/wt-samepath" <<<"$out"'
    check "a worktree missing pre-push gets a ✗ naming it" \
        'grep -qF "✗ worktree $PTMP/wt-nopush: .githooks/pre-push is missing" <<<"$out"'
    check "a pre-commit that is a dangling link gets a ✗" \
        'grep -qF "✗ worktree $PTMP/wt-dangling has no .githooks/pre-commit" <<<"$out"'
    (cd "$WTR" && git worktree remove --force "$PTMP/wt-elsewhere" && git worktree remove --force "$PTMP/wt-dangling" \
        && git worktree remove --force "$PTMP/wt-nopush" \
        && git worktree remove --force "$PTMP/wt-samepath" && git config --unset extensions.worktreeConfig) >/dev/null 2>&1
    mkdir -p "$TMP/oldgit" && printf '#!/bin/sh\n[ "$1" = version ] && { echo "git version 2.34.1"; exit 0; }\nexec %s "$@"\n' "$(command -v git)" > "$TMP/oldgit/git" && chmod +x "$TMP/oldgit/git"
    out=$(cd "$WTR" && PATH="$TMP/oldgit:$PATH" bash .github/scripts/worktree-hooks . 2>&1); rc=$?
    check "an old git gets one ✗ line naming the 2.36 floor" \
        '[ "$rc" = 1 ] && [ "$(grep -c "✗" <<<"$out")" = 1 ] && grep -q "git ≥ 2.36" <<<"$out"'
    (cd "$WTR" && git worktree remove --force "$PTMP/wt old" && git worktree remove --force "$PTMP/wt-noexec") >/dev/null 2>&1
    inner "$WTR" doctor
    check "with the offending worktrees removed, doctor passes again" \
        '[ "$rc" = 0 ] && grep -q "clone is set up" <<<"$out"'

    # A husky hooks path gets one hint on each ✗ line; the condition is the value of
    # core.hooksPath alone, never package.json. core.hooksPath is shared by every worktree.
    HUSKY_HINT='a husky install rewrites this setting; see docs/guards.md § A project that uses husky'
    (cd "$WTR" && git worktree add -q -b husky "$PTMP/wt-husky" && git config core.hooksPath .husky/_) >/dev/null 2>&1 \
        || check "the husky fixture could be built" 'false'
    inner "$WTR" doctor
    check "core.hooksPath .husky/_ gets doctor's ✗ line followed by the husky hint" \
        '[ "$rc" != 0 ] && grep "^✗ git config core.hooksPath .githooks" <<<"$out" | grep -qF "$HUSKY_HINT"'
    check "…and each worktree's ✗ line, the main checkout and a linked one, carries it too" \
        'grep "^✗ worktree $WTR " <<<"$out" | grep -qF "$HUSKY_HINT" && grep "^✗ worktree $PTMP/wt-husky " <<<"$out" | grep -qF "$HUSKY_HINT"'
    (cd "$WTR" && git config core.hooksPath hooks && printf '{"scripts":{"prepare":"husky"}}\n' > package.json) >/dev/null 2>&1
    inner "$WTR" doctor
    check "another wrong value (hooks) keeps today's lines with no hint (must remain allowed)" \
        '[ "$rc" != 0 ] && grep -q "^✗ git config core.hooksPath .githooks" <<<"$out" && grep -q "^✗ worktree " <<<"$out" && ! grep -qF "$HUSKY_HINT" <<<"$out"'
    check "…and both its ✗ lines are today's, byte for byte, with prepare: husky in package.json (never read)" \
        'grep -qxF "✗ git config core.hooksPath .githooks   (main is unprotected until this runs)" <<<"$out" && grep -qxF "✗ worktree $WTR uses core.hooksPath '"'hooks'"', not .githooks, so Git never runs .githooks/pre-commit there — git -C '"'$WTR'"' config --worktree core.hooksPath .githooks, or unset the override" <<<"$out"'
    (cd "$WTR" && git config core.hooksPath .githooks) >/dev/null 2>&1
    inner "$WTR" doctor
    check "prepare: husky in package.json with .githooks prints no hint and no ✗ (package.json is never read; must remain allowed)" \
        '[ "$rc" = 0 ] && ! grep -qF "$HUSKY_HINT" <<<"$out" && ! grep -q "✗ worktree" <<<"$out"'
    (cd "$WTR" && rm package.json && git worktree remove --force "$PTMP/wt-husky") >/dev/null 2>&1

    # Docker, off Linux: make all runs harness-linux, which refuses without it.
    # harness-linux check is the one detection; the kernel and docker are faked.
    DOCKER_LINE='· Docker not available: make all will refuse here (harness-linux needs it off Linux); start Docker before a local-gate run'
    for state in up down; do
        mkdir -p "$TMP/docker-$state"
        printf '#!/bin/sh\nexit %s\n' "$([ "$state" = up ] && echo 0 || echo 1)" > "$TMP/docker-$state/docker"
        chmod +x "$TMP/docker-$state/docker"
    done
    cp -R "$TMP/hooked" "$TMP/hooked-docker"
    # A project with no suite of its own runs harness-linux natively, so the line is owed only
    # where a suite was appended: this fixture appends one.
    printf 'include skeleton.mk\nPARALLEL = a harness-linux\nHARNESS_SUITES += "true"\n%s' "$TARGETS" > "$TMP/hooked-docker/Makefile"
    PATH="$TMP/docker-down:$PATH" HARNESS_LINUX_UNAME=Darwin inner "$TMP/hooked-docker" doctor
    check "off Linux with Docker down, doctor prints the · Docker line and still passes" \
        '[ "$rc" = 0 ] && grep -qxF "$DOCKER_LINE" <<<"$out" && grep -q "clone is set up" <<<"$out"'
    PATH="$TMP/docker-down:$PATH" HARNESS_LINUX_UNAME=Darwin inner "$TMP/hooked-docker" doctor DOCTOR_HOOK='exit 1'
    check "…and a doctor that fails for another reason still fails, the · line printed beside it" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qxF "$DOCKER_LINE" <<<"$out"'
    PATH="$TMP/docker-up:$PATH" HARNESS_LINUX_UNAME=Darwin inner "$TMP/hooked-docker" doctor
    check "off Linux with Docker up, no · Docker line (must remain allowed)" \
        '[ "$rc" = 0 ] && ! grep -q "Docker not available" <<<"$out"'
    printf 'include skeleton.mk\nPARALLEL = a harness-linux\n%s' "$TARGETS" > "$TMP/hooked-docker/Makefile"
    PATH="$TMP/docker-down:$PATH" HARNESS_LINUX_UNAME=Darwin inner "$TMP/hooked-docker" doctor
    check "off Linux with Docker down and an empty HARNESS_SUITES, no · Docker line: harness-linux runs here (must remain allowed)" \
        '[ "$rc" = 0 ] && ! grep -q "Docker not available" <<<"$out"'
    printf 'include skeleton.mk\nPARALLEL = a harness-linux\nHARNESS_SUITES += "true"\n%s' "$TARGETS" > "$TMP/hooked-docker/Makefile"
    PATH="$TMP/docker-down:$PATH" HARNESS_LINUX_UNAME=Linux inner "$TMP/hooked-docker" doctor
    check "on Linux, Docker down or not, no · Docker line" \
        '[ "$rc" = 0 ] && ! grep -q "Docker not available" <<<"$out"'
    PATH="$TMP/docker-down:$PATH" HARNESS_LINUX_UNAME=Darwin inner "$TMP/hooked" doctor
    check "a PARALLEL without harness-linux gets no · Docker line: make all would not refuse" \
        '[ "$rc" = 0 ] && ! grep -q "Docker not available" <<<"$out"'

    # Module lines of doctor follow the selection .skeleton/features reports.
    select_modules "$TMP/hooked-modules" "$ALL_ON"
    inner "$TMP/hooked-modules" doctor
    check "every module on: doctor prints the codex ✗ and the secret-dump ✗, and fails (must remain)" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "^✗ codex: codex: not logged in" <<<"$out" && grep -q "^✗ .claude/settings.json does not register .claude/hooks/block-secret-dump.py" <<<"$out"'
    select_modules "$TMP/hooked-modules" "$(off_list codex guards)"
    inner "$TMP/hooked-modules" doctor
    check "codex and guards off: no codex ✗, no secret-dump ✗, and doctor passes" \
        '[ "$rc" = 0 ] && ! grep -q "codex" <<<"$out" && ! grep -q "secret-dump" <<<"$out" && grep -q "clone is set up" <<<"$out"'
    select_modules "$TMP/hooked-modules" "$(off_list codex guards codegraph terraform ecc)"
    inner "$TMP/hooked-modules" doctor
    check "codegraph, terraform and ecc off: none of their · lines" \
        '[ "$rc" = 0 ] && ! grep -qiE "codegraph|terraform|ECC" <<<"$out"'
    select_modules "$TMP/hooked-modules" "$(off_list codex guards)"
    printf 'partial keys\n' > "$TMP/hooked-modules/.skeleton/stub-check-fails"
    inner "$TMP/hooked-modules" doctor
    check "a selection that reads but fails features check is a ✗ line, naming the check's message" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "^✗ .*partial keys" <<<"$out"'
    rm "$TMP/hooked-modules/.skeleton/stub-check-fails"
    LOCK_LINE='✗ no .skeleton/lock: this copy was never synced, so make harness cannot tell an edited skeleton file — run its first sync with /skeleton-sync (docs/sync.md § Importing into an existing project)'
    inner "$TMP/hooked" doctor
    check "a hooked clone with its lock passes doctor with no lock line (must remain allowed)" \
        '[ "$rc" = 0 ] && ! grep -q "no .skeleton/lock" <<<"$out"'
    cp -R "$TMP/hooked" "$TMP/hooked-lock"
    lock_case() {
        inner "$TMP/hooked-lock" doctor
        check "$1" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qxF "$LOCK_LINE" <<<"$out" && ! grep -q "clone is set up" <<<"$out"'
    }
    rm "$TMP/hooked-lock/.skeleton/lock"
    lock_case "doctor without .skeleton/lock prints the first-sync line and fails"
    : > "$TMP/hooked-lock/.skeleton/lock"
    lock_case "doctor with an empty lock prints the same line and fails"
    printf '# Written by .skeleton/sync — do not edit.\nsource %s\n' "$(printf '0%.0s' $(seq 40))" > "$TMP/outside-lock"
    ln -s "$TMP/outside-lock" "$TMP/hooked-lock/.skeleton/lock" 2>/dev/null || { rm -f "$TMP/hooked-lock/.skeleton/lock"; ln -s "$TMP/outside-lock" "$TMP/hooked-lock/.skeleton/lock"; }
    lock_case "doctor with a lock that is a link prints the same line and fails"
    rm "$TMP/hooked-lock/.skeleton/lock"
    printf 'source abc\n' > "$TMP/hooked-lock/.skeleton/lock"
    lock_case "doctor with a lock holding source abc prints the same line and fails"
    rm "$TMP/hooked-lock/.skeleton/lock"
    cp "$ROOT/.skeleton/harness-suites.mk" "$TMP/hooked-lock/.skeleton/"   # an origin that is the skeleton's makes the suites file required
    git -C "$TMP/hooked-lock" remote add origin https://github.com/OSS-Ventures/oss-skeleton.git
    inner "$TMP/hooked-lock" doctor
    check "lockless with the skeleton's https origin is exempt (must remain allowed)" \
        '[ "$rc" = 0 ] && ! grep -q "no .skeleton/lock" <<<"$out"'
    git -C "$TMP/hooked-lock" remote set-url origin git@github.com:OSS-Ventures/oss-skeleton
    inner "$TMP/hooked-lock" doctor
    check "lockless with the skeleton's ssh origin is exempt (must remain allowed)" \
        '[ "$rc" = 0 ] && ! grep -q "no .skeleton/lock" <<<"$out"'
    git -C "$TMP/hooked-lock" remote set-url origin https://github.com/someone/oss-skeleton.git
    lock_case "lockless with a fork's origin gets the line: the fork limit, pinned"
else
    check "doctor passes the clean fixture (needs jq here): $out" 'false'
fi
inner "$TMP/filled" doctor DOCTOR_HOOK='echo "· hook ran"; exit 0'
check "a hook runs even when doctor's own checks fail, and does not change that outcome" \
    '[ "$rc" != 0 ] && grep -q "· hook ran" <<<"$out"'

# make harness: the suite list, and what the recipe launches.
# The project check is skeleton.mk's, the skeleton's own suites are its suites file's (skeleton only).
SUITES_FILE="$ROOT/.skeleton/harness-suites.mk"
PROJECT_BLOCK=$(awk '/^PROJECT_CHECK =/ { on = 1 } on { print } on && !/\\$/ { exit }' "$ROOT/skeleton.mk")
SUITES_BLOCK=$(awk '/^HARNESS_SUITES \+=/ { on = 1 } on { print } on && !/\\$/ { exit }' "$SUITES_FILE")
check "PROJECT_CHECK and HARNESS_SUITES hold no #: make carries a comment across a continuation, dropping every entry after it" \
    '[ -n "$PROJECT_BLOCK" ] && [ -n "$SUITES_BLOCK" ] && ! grep -q "#" <<<"$PROJECT_BLOCK" && ! grep -q "#" <<<"$SUITES_BLOCK"'
# The tree itself, globbed as the files lie, never asked of git: a tree git cannot read
# (no .git, a dubious owner) would list nothing and pass. Off the skeleton, only the
# suites the lock names: a project's own suite beside them is legitimate, and
# skeleton.mk, being owned, cannot list it. With no lock, owned-files refuses (exit 3), since
# nothing tells the skeleton's suites from the project's, so the check is skipped
# until the first sync writes one. owned-files failing is a missing line.
suite_scope() {  # <root>: all (the skeleton), owned (a project with a lock), none (no lock)
    if bash "$HERE/is-skeleton" "$1"; then echo all
    elif [ -f "$1/.skeleton/lock" ]; then echo owned
    else echo none; fi
}
suites_on_disk() {  # <root>, whose scope is all or owned
    local owned="" narrow=""
    if [ "$(suite_scope "$1")" != all ]; then
        narrow=1; owned=$(bash "$1/.github/scripts/owned-files") || { echo "(owned-files failed)"; return; }
    fi
    (cd "$1" && for suite in .github/agent-*.test.sh .github/scripts/*.test.sh .skeleton/*.test.sh; do
        [ -f "$suite" ] || continue
        [ -z "$narrow" ] || grep -qxF "$suite" <<<"$owned" || continue
        echo "$suite"; done)
}
unlisted() { while read -r suite; do [ -z "$suite" ] || grep -qF "bash $suite\"" <<<"$SUITES_BLOCK" || echo "$suite"; done <<<"$1"; }
suite_coverage() {  # <root>: the check, or an uncounted skip line in a project with no lock
    if [ "$(suite_scope "$1")" = none ]; then
        echo "  skip HARNESS_SUITES lists every skeleton suite: no .skeleton/lock to tell the project's own suites from the skeleton's (the first sync writes it)"
        return 0
    fi
    local on_disk missing; on_disk=$(suites_on_disk "$1"); missing=$(unlisted "$on_disk")
    check "HARNESS_SUITES lists every agent-*.test.sh, scripts/*.test.sh and .skeleton/*.test.sh on disk (missing: ${missing:-none})" \
        '[ -n "$on_disk" ] && [ -z "$missing" ]'
}
suite_coverage "$ROOT"
# Fixture projects over a fixed list of suite names HARNESS_SUITES lists, never this
# tree's own listing.
FIXED_SUITES=".github/agent-write-boundary.test.sh .github/scripts/skeleton-mk.test.sh"
OWNP=$TMP/own-suites; mkdir -p "$OWNP/.github/scripts" "$OWNP/.skeleton" && cp "$HERE/owned-files" "$OWNP/.github/scripts/"
for suite in $FIXED_SUITES; do : > "$OWNP/$suite"; echo "0 $suite"; done > "$OWNP/.skeleton/lock"
: > "$OWNP/.github/scripts/project-own.test.sh"; : > "$OWNP/.skeleton/project-own.test.sh"
out=$(suite_coverage "$OWNP")
check "a project's own suite, outside the lock, need not be listed" 'grep -q "^  ok .*(missing: none)" <<<"$out"'
: > "$OWNP/.github/scripts/new-owned.test.sh"; echo "0 .github/scripts/new-owned.test.sh" >> "$OWNP/.skeleton/lock"
out=$(suite_coverage "$OWNP")
check "…while an owned suite HARNESS_SUITES lacks is still missing (must remain refused)" \
    'grep -q "^  FAIL .*(missing: .github/scripts/new-owned.test.sh)" <<<"$out"'
: > "$OWNP/.skeleton/new-part.test.sh"; echo "0 .skeleton/new-part.test.sh" >> "$OWNP/.skeleton/lock"
out=$(suite_coverage "$OWNP")
check "…and an owned .skeleton/ suite HARNESS_SUITES lacks is missing too, a project's own one beside it is not (must remain refused)" \
    'grep -q "^  FAIL " <<<"$out" && grep -qxF ".skeleton/new-part.test.sh)" <<<"$out" && ! grep -q "project-own" <<<"$out"'
rm "$OWNP/.skeleton/lock"
out=$(suite_coverage "$OWNP")
check "a project with no lock is skipped, uncounted, never failed on its own suite" \
    'grep -q "^  skip .*first sync writes it" <<<"$out" && ! grep -qE "^  (ok|FAIL)" <<<"$out"'
# A lockless tree whose origin is the skeleton is the skeleton: the check runs.
git -C "$OWNP" init -q && git -C "$OWNP" remote add origin https://github.com/OSS-Ventures/oss-skeleton
out=$(suite_coverage "$OWNP")
check "a lockless tree whose origin is the skeleton runs the check, never skips it" \
    'grep -qE "^  (ok|FAIL) HARNESS_SUITES lists" <<<"$out" && ! grep -q "^  skip" <<<"$out"'
git -C "$OWNP" remote set-url origin https://github.com/someone/other-project
out=$(suite_coverage "$OWNP")
check "…while a lockless tree with another origin still skips (must remain)" \
    'grep -q "^  skip .*first sync writes it" <<<"$out" && ! grep -qE "^  (ok|FAIL)" <<<"$out"'
# The launcher is stood in for by a counter: it prints each argument it is given.
mkdir -p "$TMP/launch"
printf '#!/bin/sh\nfor a in "$@"; do printf "%%s\\n" "$a"; done\n' > "$TMP/launch/count"
chmod +x "$TMP/launch/count"
listed=$(( $(grep -c '^	"' <<<"$SUITES_BLOCK") + $(grep -c '^	"' <<<"$PROJECT_BLOCK") ))
# In a tree with no .skeleton/features, so this tree's own module selection,
# which withholds suites, is not what is counted.
mkdir -p "$TMP/listing/.skeleton" && cp "$ROOT/skeleton.mk" "$TMP/listing/" && cp "$SUITES_FILE" "$TMP/listing/.skeleton/" && printf 'include skeleton.mk\nPARALLEL = a\n' > "$TMP/listing/Makefile"
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count"
check "make harness launches exactly the $listed suites HARNESS_SUITES lists, and nothing else" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ] && ! grep -q "REGRESSIONS" <<<"$out"'
# Longest-first and capped: the slow suites lead the list, the set of suites is the same, an
# absent slow entry is ignored, and HARNESS_JOBS reaches the launcher as RUN_PARALLEL_JOBS.
# entries_of <block>: the quoted entries of a make variable block, one per line, quotes off.
entries_of() { grep '^	"' <<<"$1" | sed 's/^	"//; s/"[[:space:]]*\\*$//; s/"$//'; }
SLOW_BLOCK=$(awk '/^HARNESS_SLOW_FIRST =/ { on = 1 } on { print } on && !/\\$/ { exit }' "$SUITES_FILE")
slow_list=$(entries_of "$SLOW_BLOCK"); slow_n=$(wc -l <<<"$slow_list" | tr -d ' ')
suite_list=$(entries_of "$PROJECT_BLOCK"; entries_of "$SUITES_BLOCK")
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count"
ordered=$out
check "make harness hands the HARNESS_SLOW_FIRST suites to the launcher first, in that order" \
    '[ "$slow_n" -ge 1 ] && [ "$(head -n "$slow_n" <<<"$ordered")" = "$slow_list" ]'
check "…the suites launched are exactly the HARNESS_SUITES set, none lost or repeated" \
    '[ "$(sort <<<"$ordered")" = "$(sort <<<"$suite_list")" ]'
check "…and the rest keep HARNESS_SUITES's own order" \
    '[ "$(tail -n +"$((slow_n + 1))" <<<"$ordered")" = "$(grep -vxF -f <(printf "%s\n" "$slow_list") <<<"$suite_list")" ]'
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count" HARNESS_SLOW_FIRST='"bash .skeleton/render.test.sh" "no such suite" "bash .skeleton/sync.test.sh"'
check "an entry of HARNESS_SLOW_FIRST that HARNESS_SUITES lacks is ignored, the named ones leading in the given order" \
    '[ "$rc" = 0 ] && [ "$(sed -n 1p <<<"$out")" = "bash .skeleton/render.test.sh" ] && [ "$(sed -n 2p <<<"$out")" = "bash .skeleton/sync.test.sh" ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ] && ! grep -q "no such suite" <<<"$out"'
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count" HARNESS_SLOW_FIRST=
check "an empty HARNESS_SLOW_FIRST keeps HARNESS_SUITES's order (must remain allowed)" \
    '[ "$rc" = 0 ] && [ "$out" = "$suite_list" ]'
printf '#!/bin/sh\necho "jobs=${RUN_PARALLEL_JOBS-unset}"\n' > "$TMP/launch/jobs"; chmod +x "$TMP/launch/jobs"
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/jobs"
check "make harness caps the run at 8 by default" '[ "$out" = "jobs=8" ]'
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/jobs" HARNESS_JOBS=3
check "HARNESS_JOBS overrides the cap" '[ "$out" = "jobs=3" ]'
check "the cap is the harness's alone: nothing else in skeleton.mk sets RUN_PARALLEL_JOBS" \
    '[ "$(grep -c "RUN_PARALLEL_JOBS=" "$ROOT/skeleton.mk")" = 1 ]'
# gate.yml's make all job hands the harness to its make harness job: only both exact values skip.
INNER_ENV=(SKELETON_HARNESS_JOB=1 GITHUB_ACTIONS=true)
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count"
check "SKELETON_HARNESS_JOB=1 inside GitHub Actions: make harness launches nothing and says why" \
    '[ "$rc" = 0 ] && [ "$out" = "harness: gate.yml'"'"'s make harness job runs the harness for this commit; not run twice" ]'
for env_case in "SKELETON_HARNESS_JOB=1" "GITHUB_ACTIONS=true" "SKELETON_HARNESS_JOB=true GITHUB_ACTIONS=true" "SKELETON_HARNESS_JOB=1 GITHUB_ACTIONS=1"; do
    read -r -a INNER_ENV <<<"$env_case"
    inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count"
    check "$env_case alone, a value left in a local shell: make harness still launches every suite" \
        '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
done
INNER_ENV=()
inner "$TMP/listing" -s harness HARNESS_RUN="$TMP/launch/count" HARNESS_HANDED_OFF=1
check "HARNESS_HANDED_OFF=1 on the command line skips nothing: the hand-off is read from the environment alone" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
INNER_ENV=(HARNESS_HANDED_OFF=1)
inner "$TMP/listing" -e -s harness HARNESS_RUN="$TMP/launch/count"
check "…nor does it in the environment under make -e" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
INNER_ENV=()

# A project: skeleton.mk and no suites file. make harness is the project check alone, and a
# suite the project appends after the include is launched too.
project_count=$(grep -c '^	"' <<<"$PROJECT_BLOCK")
check "the project check is non-empty and the skeleton's suites file holds the rest" '[ "$project_count" -ge 1 ] && [ "$listed" -gt "$project_count" ]'
mkdir -p "$TMP/nosuites/.skeleton" && cp "$ROOT/skeleton.mk" "$TMP/nosuites/" && printf 'include skeleton.mk\nPARALLEL = a\n' > "$TMP/nosuites/Makefile"
inner "$TMP/nosuites" -s harness HARNESS_RUN="$TMP/launch/count"
check "no suites file: make harness launches exactly the $project_count PROJECT_CHECK entries" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$project_count" ] && [ "$(sort <<<"$out")" = "$(entries_of "$PROJECT_BLOCK" | sort)" ]'
check "…and none of them is a skeleton test suite" '! grep -q "\.test\.sh" <<<"$out"'
mkdir -p "$TMP/ownsuite" && cp "$ROOT/skeleton.mk" "$TMP/ownsuite/" \
    && printf 'include skeleton.mk\nPARALLEL = a\nHARNESS_SUITES += "bash tests/mine.sh"\n' > "$TMP/ownsuite/Makefile"
inner "$TMP/ownsuite" -s harness HARNESS_RUN="$TMP/launch/count"
check "a project's own suite appended after the include is launched with the project check (must remain allowed)" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$((project_count + 1))" ] && grep -qx "bash tests/mine.sh" <<<"$out"'
inner "$TMP/nosuites" -s harness-native-ok
check "harness-native-ok: exit 0 and no output with an empty HARNESS_SUITES" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/ownsuite" -s harness-native-ok
check "harness-native-ok: non-zero when the project appended a suite (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
# Something else hung on the harness target: a prerequisite, a recipe of the project's own or a
# double-colon rule keeps the Docker path although HARNESS_SUITES is empty.
hung() {  # <name> <Makefile text after the include>
    mkdir -p "$TMP/$1" && cp "$ROOT/skeleton.mk" "$TMP/$1/" && printf 'include skeleton.mk\nPARALLEL = a\n%s' "$2" > "$TMP/$1/Makefile"
    inner "$TMP/$1" -s harness-native-ok
}
hung hung_prereq $'harness: mine\nmine:\n\t@true\n'
check "harness-native-ok: non-zero when the project hangs a prerequisite on harness (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
hung hung_recipe $'harness::\n\t@echo mine\n'
check "harness-native-ok: non-zero when the project adds a double-colon recipe to harness (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
hung hung_override $'harness:\n\t@echo mine\n'
check "harness-native-ok: non-zero when the project replaces the harness recipe (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
# A HARNESS_SUITES assigned before the include is wiped by skeleton.mk: refused, never a green harness over a
# suite that never ran. After the include, from the command line or from the environment it stays allowed.
mkdir -p "$TMP/before_inc" && cp "$ROOT/skeleton.mk" "$TMP/before_inc/" && printf 'HARNESS_SUITES += "bash tests/mine.sh"\ninclude skeleton.mk\nPARALLEL = a\n' > "$TMP/before_inc/Makefile"
inner "$TMP/before_inc" -s harness-native-ok
check "a HARNESS_SUITES assigned before the include is refused, naming the fix (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "HARNESS_SUITES is set before .include skeleton.mk." <<<"$out"'
inner "$TMP/before_inc" -s harness HARNESS_RUN="$TMP/launch/count"
check "…and make harness launches nothing then" '[ "$rc" != 0 ] && ! grep -q "bash tests/mine.sh" <<<"$out"'
INNER_ENV=(HARNESS_SUITES='"bash tests/env.sh"')
inner "$TMP/nosuites" -s harness HARNESS_RUN="$TMP/launch/count"
INNER_ENV=()
check "a HARNESS_SUITES in the environment is no assignment of the Makefile: it parses (must remain allowed)" '[ "$rc" = 0 ]'
inner "$TMP/nosuites" -s harness-native-ok HARNESS_SUITES=
check "…as does one on the command line (must remain allowed)" '[ "$rc" = 0 ]'
hung hung_target_suites $'harness: HARNESS_SUITES += "echo X"\n'
check "harness-native-ok: non-zero when a target-specific HARNESS_SUITES adds a suite to harness (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
hung hung_check_added $'PROJECT_CHECK += "echo Y"\n'
check "harness-native-ok: non-zero when the project adds to PROJECT_CHECK (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
hung hung_run $'HARNESS_RUN = echo\n'
check "harness-native-ok: non-zero when the project replaces the launcher HARNESS_RUN (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
# The suites file is read in a template copy before its first sync (no lock) and never in a project with a lock:
# its first sync removed the suites the file lists, and a copy of the file kept because it was edited would launch
# scripts that are gone.
mkdir -p "$TMP/locked_suites/.skeleton" && cp "$ROOT/skeleton.mk" "$TMP/locked_suites/" && cp "$SUITES_FILE" "$TMP/locked_suites/.skeleton/"
seed_lock locked_suites; printf 'include skeleton.mk\nPARALLEL = a\n' > "$TMP/locked_suites/Makefile"
inner "$TMP/locked_suites" -s harness HARNESS_RUN="$TMP/launch/count"
check "a project with a lock never loads .skeleton/harness-suites.mk, even when a copy sits there: only the project check launches" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$project_count" ]'
inner "$TMP/locked_suites" -s harness-native-ok
check "…and its harness-native-ok answers 0 (must remain allowed)" '[ "$rc" = 0 ]'
rm "$TMP/locked_suites/.skeleton/lock"
inner "$TMP/locked_suites" -s harness HARNESS_RUN="$TMP/launch/count"
check "the same tree without a lock (a template copy before its first sync) loads it: every suite launches" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
hung hung_plus $'harness: mine\nmine:\n\t+touch $(CURDIR)/EXECUTED\n'
check "harness-native-ok: a prerequisite whose recipe starts with + is refused and never executed (must remain refused)" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && [ ! -e "$TMP/hung_plus/EXECUTED" ]'
printf 'all:\n\ttouch EXECUTED2\n' > "$TMP/hung_plus/sub.mk"
hung hung_submake $'harness: mine\nmine:\n\t$(MAKE) -f $(CURDIR)/sub.mk\n'
printf 'all:\n\ttouch EXECUTED2\n' > "$TMP/hung_submake/sub.mk"
inner "$TMP/hung_submake" -s harness-native-ok
check "harness-native-ok: a prerequisite recursing with \$(MAKE) is refused and never executed (must remain refused)" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && [ ! -e "$TMP/hung_submake/EXECUTED2" ]'
git init -q "$TMP/hung_noise" 2>/dev/null
hung hung_noise $'GIT_TAG := $(shell git describe --tags)\nhelp:\n\t@echo mine\n'
check "harness-native-ok: parse-time stderr (a failing \$(shell), an overridden help recipe) is no difference (must remain allowed)" \
    '[ "$rc" = 0 ]'
hung hung_jobs $'harness: HARNESS_JOBS = 4\n'
check "harness-native-ok: exit 0 when the project only caps the jobs of harness (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
hung hung_other $'other:\n\t@true\n'
check "harness-native-ok: exit 0 when the project only defines other targets (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/listing" -s harness-native-ok
check "harness-native-ok: non-zero when the skeleton's suites file is present (must remain refused)" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
inner "$TMP/nosuites" -s artifact-port-browser
check "artifact-port-browser in a project says skeleton only and exits 0" '[ "$rc" = 0 ] && grep -q "skeleton only" <<<"$out"'
inner "$TMP/nosuites" -s catalogue-profiles
check "catalogue-profiles in a project says skeleton only and exits 0" '[ "$rc" = 0 ] && grep -q "skeleton only" <<<"$out"'


# --- modules: the selection .skeleton/features reports -------------------------
fixture features "include skeleton.mk
PARALLEL = a
$TARGETS"
features_stub "$TMP/features"
cp "$SUITES_FILE" "$TMP/features/.skeleton/"
rm -f "$TMP/features/.skeleton/lock"   # a project with a lock never loads the suites file: this fixture is a template copy before its first sync
mkdir -p "$TMP/features/.claude/bin" "$TMP/features/.github/scripts"
printf '#!/bin/sh\necho ran-lot "$@"\n' > "$TMP/features/.claude/bin/lot"
printf '#!/bin/sh\necho ran-agents-eval\n' > "$TMP/features/.claude/bin/agents-eval"
printf '#!/bin/sh\necho ran-spec-check\n' > "$TMP/features/.github/scripts/spec-check"
chmod +x "$TMP/features/.claude/bin/lot" "$TMP/features/.claude/bin/agents-eval" "$TMP/features/.github/scripts/spec-check"
# fixture() copied the real spec-check, which make spec-check would run: the stub replaces it.
inner "$TMP/features" -s harness HARNESS_RUN="$TMP/launch/count"
check "every module on: make harness launches exactly the $listed suites HARNESS_SUITES lists" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
select_modules "$TMP/features" "$(off_list specify)"
inner "$TMP/features" -s harness HARNESS_RUN="$TMP/launch/count"
check "specify off: make harness launches one suite entry fewer, the specify suite" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$((listed - 1))" ] && ! grep -q "skills/specify/" <<<"$out"'
select_modules "$TMP/features" "$(off_list maestro)"
inner "$TMP/features" -s harness HARNESS_RUN="$TMP/launch/count"
check "maestro off: make harness launches every listed suite (must remain allowed)" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ] && grep -q "skills/specify/" <<<"$out"'
select_modules "$TMP/features" "$(off_list specify)"
check "…and an entry holding spaces, && and quotes reaches the launcher as one argument (must remain)" \
    'grep -qx "bash -n .claude/hooks/dangerous-actions-blocker.sh && bash -n .claude/hooks/plan-challenge-gate.sh" <<<"$out"'
# The module filter drops the skeleton's suites an off module owns, never a suite the project appended.
cp -R "$TMP/features" "$TMP/features_own"
printf 'include skeleton.mk\nPARALLEL = a\nHARNESS_SUITES += "bash .claude/skills/specify/own.sh"\n%s' "$TARGETS" > "$TMP/features_own/Makefile"
select_modules "$TMP/features_own" "$(off_list specify)"
inner "$TMP/features_own" -s harness HARNESS_RUN="$TMP/launch/count"
check "specify off: a project's own suite naming an off module's path is still launched, the skeleton's specify suite dropped (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx "bash .claude/skills/specify/own.sh" <<<"$out" && ! grep -q "specify.test.sh" <<<"$out" && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
select_modules "$TMP/features" ERROR
inner "$TMP/features" -s harness HARNESS_RUN="$TMP/launch/count"
check "a selection features cannot read: make harness fails, with the check's message, launching nothing" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "partial keys in .skeleton/project.json" <<<"$out" && ! grep -q "^bash " <<<"$out"'
inner "$TMP/features" doctor
check "…and make doctor fails first, with the same message" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "partial keys in .skeleton/project.json" <<<"$out" && ! grep -q "clone is set up" <<<"$out"'
inner "$TMP/features" -s lot name=x n=1
check "…and so does a gated target, before it asks which module it needs" \
    '[ "$rc" != 0 ] && grep -q "partial keys" <<<"$out" && ! grep -q "^ran-" <<<"$out" && ! grep -q "is off" <<<"$out"'

# Gated targets: each refuses while its module is off, naming the module, and
# runs while it is on.
for spec in "lot|lots|name=x n=1" "lot-list|lots|" "lot-remove|lots|name=x" "agents-eval|agents-eval|"; do
    IFS='|' read -r target slug args <<<"$spec"
    select_modules "$TMP/features" "$(off_list "$slug")"
    # shellcheck disable=SC2086
    inner "$TMP/features" -s "$target" $args
    check "$slug off: make $target refuses, naming the module, and runs nothing" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "make $target is off here: module \`$slug\` is deselected" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
    select_modules "$TMP/features" "$ALL_ON"
    # shellcheck disable=SC2086
    inner "$TMP/features" -s "$target" $args
    check "$slug on: make $target runs (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^ran-" <<<"$out"'
done
# spec-check belongs to two modules: it refuses only while both are off, naming both.
for on in "specify" "maestro" "specify maestro"; do
    select_modules "$TMP/features" "core $on"
    inner "$TMP/features" -s spec-check issue=1
    check "only $on on: make spec-check runs (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^ran-spec-check" <<<"$out"'
done
select_modules "$TMP/features" "$ALL_ON"
inner "$TMP/features" -s spec-check issue=1
check "every module on: make spec-check runs (must remain allowed)" '[ "$rc" = 0 ] && grep -q "^ran-spec-check" <<<"$out"'
select_modules "$TMP/features" "$(off_list specify maestro)"
inner "$TMP/features" -s spec-check issue=1
check "specify and maestro both off: make spec-check refuses, naming both modules, and runs nothing" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "make spec-check is off here" <<<"$out" && grep -qF "specify" <<<"$out" && grep -qF "maestro" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
select_modules "$TMP/features" "$ALL_ON"
# artifact-port-browser: the module's browser suite, outside every gate. Off, it
# says so and exits 0 (nothing to run); on, it runs the module's collect suite
# and surfaces its failure.
AP_DIR="$TMP/features/.claude/skills/artifact-port/extract"
mkdir -p "$AP_DIR"
printf '#!/bin/sh\necho ran-artifact-port-browser "$PLAYWRIGHT_DIR"\n' > "$AP_DIR/collect.test.sh"
printf '#!/bin/sh\necho ran-bundle-suite\n' > "$AP_DIR/bundle.test.sh"
printf '#!/bin/sh\necho ran-session-suite\n' > "$AP_DIR/session.test.sh"
select_modules "$TMP/features" "$(off_list artifact-port)"
inner "$TMP/features" -s artifact-port-browser
check "artifact-port off: make artifact-port-browser says the module is off, exits 0 and runs nothing" \
    '[ "$rc" = 0 ] && grep -qF "module \`artifact-port\` is deselected" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
select_modules "$TMP/features" "$ALL_ON"
inner "$TMP/features" -s artifact-port-browser PLAYWRIGHT_DIR=/pw
check "artifact-port on: make artifact-port-browser runs the collect suite with PLAYWRIGHT_DIR (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx "ran-artifact-port-browser /pw" <<<"$out" && grep -qx "ran-bundle-suite" <<<"$out" && grep -qx "ran-session-suite" <<<"$out"'
printf '#!/bin/sh\nexit 3\n' > "$AP_DIR/collect.test.sh"
inner "$TMP/features" -s artifact-port-browser
check "artifact-port on: a failing collect suite fails the target, never silently" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
printf '#!/bin/sh\necho ran-artifact-port-browser\n' > "$AP_DIR/collect.test.sh"
printf '#!/bin/sh\nexit 3\n' > "$AP_DIR/bundle.test.sh"
inner "$TMP/features" -s artifact-port-browser
check "artifact-port on: a failing bundle intake suite fails the target, and the collect suite still ran" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qx "ran-artifact-port-browser" <<<"$out"'
# The suite is withheld when artifact-port is off in the project being checked: an
# uncounted skip line then, the check wherever the file is on disk.
if [ -f "$ROOT/.claude/skills/artifact-port/extract/bundle.test.sh" ]; then
    check "bundle.test.sh without node fails loudly, never skips" \
        'out=$(PATH=/nonexistent /bin/bash "$ROOT/.claude/skills/artifact-port/extract/bundle.test.sh" 2>&1); rc=$?; [ "$rc" = 1 ] && grep -q "node" <<<"$out"'
else
    echo "  skip bundle.test.sh without node fails loudly: artifact-port is off here, its suite is withheld"
fi
check "artifact-port-browser is a .PHONY target" 'grep -E "^\.PHONY:.* artifact-port-browser( |$)" "$ROOT/skeleton.mk" >/dev/null'
check "make harness lists the extractor's units suite, so the module's off state drops it" \
    'grep -qF "\"bash .claude/skills/artifact-port/extract/units.test.sh\"" <<<"$SUITES_BLOCK"'
check "the browser suite is in no gate list: not HARNESS_SUITES (must remain allowed to stay out)" \
    '! grep -q "collect.test.sh" <<<"$SUITES_BLOCK"'
check "the bundle intake suite needs node, which the harness image lacks: not in HARNESS_SUITES" \
    '! grep -q "bundle.test.sh" <<<"$SUITES_BLOCK"'
check "…nor is the session suite, which needs node too" \
    '! grep -q "session.test.sh" <<<"$SUITES_BLOCK"'
# Only here: artifact-port.yml is the skeleton's own, a project never receives it.
if bash "$HERE/is-skeleton" "$ROOT"; then
    # artifact-port.yml's triggers: the browser suite is the repository's largest CI cost, so a merge to
    # main never starts it; a version tag and a hand-started run do, a pull request does not (tags-only mode).
    AP_WF="$ROOT/.github/workflows/artifact-port.yml"
    AP_ON=$(awk '/^on:/{f=1;next} f&&/^[^ #]/{exit} f' "$AP_WF" 2>/dev/null)
    AP_PROD_TAG=$(python3 -I -c 'import importlib.util as u,sys; s=u.spec_from_file_location("rt",sys.argv[1]); m=u.module_from_spec(s); s.loader.exec_module(m); print(m.KINDS["production"].push_filter)' "$ROOT/.skeleton/render_tags.py" 2>/dev/null)
    check "artifact-port.yml: no push-of-a-branch trigger" '! grep -Eq "^    branches(-ignore)?:" <<<"$AP_ON"'
    check "artifact-port.yml: workflow_dispatch is a trigger" 'grep -Eq "^  workflow_dispatch:" <<<"$AP_ON"'
    check "artifact-port.yml: its tag filter is the production kind's (render_tags.py KINDS)" \
        '[ -n "$AP_PROD_TAG" ] && [ "$(grep -E "^    tags:" <<<"$AP_ON" | tr -d "\047\"")" = "    tags: [$AP_PROD_TAG]" ]'
    check "artifact-port.yml: no pull_request trigger (tags-only mode)" '! grep -Eq "^  pull_request" <<<"$AP_ON"'
fi

select_modules "$TMP/features" "$(off_list maestro)"
inner "$TMP/features" -s lot name=x n=1
check "a gated target whose module is on runs while another module is off (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx "ran-lot create x 1" <<<"$out"'
rm "$TMP/features/.skeleton/features"
inner "$TMP/features" -s harness HARNESS_RUN="$TMP/launch/count"
check "no .skeleton/features at all: make harness launches every suite, as before the catalogue" \
    '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$listed" ]'
inner "$TMP/features" -s agents-eval
check "…and every gated target runs" '[ "$rc" = 0 ] && grep -qx ran-agents-eval <<<"$out"'

# --- gate-shard: a slice of PARALLEL, handed over in the environment ----------
# shard <dir> <targets> [make args…]: gate-shard with SKELETON_GATE_TARGETS in
# the environment, under inner's clean make environment.
shard() {
    local dir=$1 targets=$2; shift 2
    SKELETON_GATE_TARGETS=$targets inner "$dir" -s gate-shard "$@"
}
fixture shards "include skeleton.mk
PARALLEL = a b c
\$(info parsed)
$TARGETS
c:
	@echo ran-c
"
shard "$TMP/shards" "a b"
check "gate-shard runs exactly the targets the environment names, and says the shard passed" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-b <<<"$out" && ! grep -q "^ran-c" <<<"$out" && grep -q "the shard passed" <<<"$out"'
shard "$TMP/shards" "c"
check "…and a shard of one target runs that target alone" '[ "$rc" = 0 ] && grep -qx ran-c <<<"$out" && ! grep -q "^ran-[ab]" <<<"$out"'
fixture shardprobe "include skeleton.mk
PARALLEL = probe
probe:
	@echo probe-env=\$\$(env | grep -c SKELETON_GATE_TARGETS)
	@echo probe-flags=[\$(MAKEFLAGS)]
	@echo probe-level=\$(MAKELEVEL)
"
shard "$TMP/shardprobe" "probe"
check "a shard's target sees no SKELETON_GATE_TARGETS in its environment or in MAKEFLAGS" \
    '[ "$rc" = 0 ] && grep -qx "probe-env=0" <<<"$out" && ! grep -q "SKELETON_GATE_TARGETS" <<<"$out"'
inner "$TMP/shardprobe" -s all
level_all=$(grep -o "probe-level=.*" <<<"$out")
shard "$TMP/shardprobe" "probe"
check "…and runs at the make level make all runs it at (the same recursive make)" \
    '[ -n "$level_all" ] && grep -qxF "$level_all" <<<"$out"'
for bad in "" "d" "a d" "a a" "all" "a all" "web/a" "X=1" "-k"; do
    shard "$TMP/shards" "$bad"
    check "gate-shard refuses SKELETON_GATE_TARGETS='$bad' and runs no target" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "SKELETON_GATE_TARGETS" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
done
inner "$TMP/shards" -s gate-shard
check "gate-shard refuses an unset SKELETON_GATE_TARGETS as empty" '[ "$rc" != 0 ] && grep -q "SKELETON_GATE_TARGETS is empty" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
inner "$TMP/shards" -s gate-shard SKELETON_GATE_TARGETS="a b"
check "gate-shard refuses SKELETON_GATE_TARGETS set on the command line, which would reach every target" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "command line" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
for spec in "file|SKELETON_GATE_TARGETS = a" "file-simple|SKELETON_GATE_TARGETS := a" "override|override SKELETON_GATE_TARGETS = a"; do
    case=${spec%%|*}
    fixture "shardorigin_$case" "${spec#*|}
include skeleton.mk
PARALLEL = a b
$TARGETS"
    SKELETON_GATE_TARGETS="a b" inner "$TMP/shardorigin_$case" -s gate-shard
    check "gate-shard refuses a Makefile $case assignment of SKELETON_GATE_TARGETS over the environment's, naming its origin, running nothing" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "came from \(file\|override\)" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
done
fixture shardenvwins "SKELETON_GATE_TARGETS = c
include skeleton.mk
PARALLEL = a b c
$TARGETS
c:
	@echo ran-c
"
SKELETON_GATE_TARGETS="a b" inner "$TMP/shardenvwins" -s -e gate-shard
check "gate-shard under make -e runs the environment's targets, not the Makefile assignment's" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-b <<<"$out" && ! grep -q "^ran-c" <<<"$out" && grep -q "the shard passed" <<<"$out"'
fixture shardenvoverride "override SKELETON_GATE_TARGETS = c
include skeleton.mk
PARALLEL = a b c
$TARGETS
c:
	@echo ran-c
"
SKELETON_GATE_TARGETS="a b" inner "$TMP/shardenvoverride" -s -e gate-shard
check "gate-shard under make -e still refuses an override assignment" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "came from override" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
fixture shardreexport "include skeleton.mk
export SKELETON_GATE_TARGETS
PARALLEL = a b
a:
	@echo ran-a value=[\$\${SKELETON_GATE_TARGETS-unset}]
b:
	@echo ran-b
"
SKELETON_GATE_TARGETS="a b" inner "$TMP/shardreexport" -s -e gate-shard
check "gate-shard under make -e never hands a re-exported selector to the shard's targets" \
    '[ "$rc" = 0 ] && grep -q "^ran-a value=" <<<"$out" && ! grep -q "^ran-a value=\\[a b\\]" <<<"$out" && grep -qx ran-b <<<"$out"'
SKELETON_GATE_TARGETS="a b" inner "$TMP/shardreexport" -s gate-shard
check "…nor without make -e" \
    '[ "$rc" = 0 ] && grep -q "^ran-a value=" <<<"$out" && ! grep -q "^ran-a value=\\[a b\\]" <<<"$out" && grep -qx ran-b <<<"$out"'
fixture shardplain "include skeleton.mk
PARALLEL = a b
$TARGETS"
shard "$TMP/shardplain" "a b"
check "gate-shard still runs both targets of a plain environment value (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-b <<<"$out" && grep -q "the shard passed" <<<"$out"'
for spec in "empty|PARALLEL =" "undefined|" "self|PARALLEL = a all" "assign|PARALLEL = X=1"; do
    case=${spec%%|*}
    fixture "shard_$case" "include skeleton.mk
${spec#*|}
$TARGETS"
    shard "$TMP/shard_$case" "a"
    check "gate-shard refuses a $case PARALLEL like make all does, running nothing" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "PARALLEL" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
done
fixture shardreenter "include skeleton.mk
PARALLEL = ci a
ci: all
	@echo ran-ci
$TARGETS"
shard "$TMP/shardreenter" "ci"
check "a shard target depending on all refuses the re-entry, in bounded time" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "reached again from inside the gate" <<<"$out" && ! grep -q "^ran-ci" <<<"$out"'
fixture shardfail "include skeleton.mk
PARALLEL = a bad
a:
	@echo ran-a
bad:
	@echo ran-bad; exit 1
"
shard "$TMP/shardfail" "a bad"
check "a failing target in a shard fails the shard, as it fails make all" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qx ran-bad <<<"$out" && ! grep -q "the shard passed" <<<"$out"'
inner "$TMP/shardfail" -s all
check "…the same failure make all reports" '[ "$rc" != 0 ] && grep -qx ran-bad <<<"$out" && ! grep -q "all steps passed" <<<"$out"'

# --- gate-targets: PARALLEL's words in a file, never on stdout -----------------
targets_file=$TMP/targets.out
SKELETON_GATE_OUT=$targets_file inner "$TMP/shards" -s gate-targets
check "gate-targets writes PARALLEL's words to the file SKELETON_GATE_OUT names, one per line" \
    '[ "$rc" = 0 ] && [ "$(cat "$targets_file")" = "$(printf "a\nb\nc")" ]'
check "…and the Makefile printing while it is parsed puts nothing of its own in that file" '! grep -q "parsed" "$targets_file"'
inner "$TMP/shards" -s gate-targets
check "gate-targets refuses to run with no SKELETON_GATE_OUT, naming it" '[ "$rc" != 0 ] && grep -q "SKELETON_GATE_OUT is not set" <<<"$out"'
rm -f "$targets_file"
for case in empty self assign; do
    SKELETON_GATE_OUT=$targets_file inner "$TMP/shard_$case" -s gate-targets
    check "gate-targets refuses a $case PARALLEL and writes no file" '[ "$rc" != 0 ] && [ ! -e "$targets_file" ]'
done
fixture dupwords "include skeleton.mk
PARALLEL = a a b
$TARGETS"
SKELETON_GATE_OUT=$targets_file inner "$TMP/dupwords" -s gate-targets
check "gate-targets lists PARALLEL's literal words, a repeated one included" '[ "$rc" = 0 ] && [ "$(cat "$targets_file")" = "$(printf "a\na\nb")" ]'

# --- gate-partition: project.json's shards against PARALLEL --------------------
# partition_fixture <name> <PARALLEL words> <project.json text>: a copy of the
# renderer, the script and skeleton.mk beside a Makefile listing the words.
partition_fixture() {
    fixture "$1" "include skeleton.mk
PARALLEL = $2
$TARGETS"
    mkdir -p "$TMP/$1/.skeleton"
    cp "$ROOT"/.skeleton/render "$ROOT"/.skeleton/render_*.py "$TMP/$1/.skeleton/"
    cp "$ROOT/.github/scripts/gate-partition" "$TMP/$1/.github/scripts/gate-partition"
    printf '%s\n' "$3" > "$TMP/$1/.skeleton/project.json"
}
partition() {  # <dir> — runs the script copy in <dir> from another directory
    out=$(cd "$TMP" && env -u MAKEFLAGS python3 -I "$TMP/$1/.github/scripts/gate-partition" 2>&1); rc=$?
}
BASE='"toolchain": {"profiles": {"base": []}}'
partition_fixture p_none "a b" "{\"version\": 3, $BASE}"
partition p_none
check "gate-partition: a project.json with no shards is trivially a partition, and runs no make" \
    '[ "$rc" = 0 ] && grep -q "no shards" <<<"$out"'
partition_fixture p_ok "a b c" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\", \"c\"]}, {\"name\": \"y\", \"targets\": [\"b\"]}]}"
partition p_ok
check "gate-partition: shards that hold every word of PARALLEL exactly once pass, whatever the order (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -q "2 shards partition PARALLEL exactly" <<<"$out"'
partition_fixture p_one "a" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\"]}]}"
partition p_one
check "gate-partition: a single shard holding all of PARALLEL passes" '[ "$rc" = 0 ]'
partition_fixture p_missing "a b c" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\"]}, {\"name\": \"y\", \"targets\": [\"b\"]}]}"
partition p_missing
check "gate-partition: a PARALLEL target in no shard fails, naming it" \
    '[ "$rc" = 1 ] && grep -qF "\`c\` is in PARALLEL but in no shard" <<<"$out"'
partition_fixture p_extra "a b" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\", \"b\", \"z\"]}]}"
partition p_extra
check "gate-partition: a shard target PARALLEL does not list fails, naming it" \
    '[ "$rc" = 1 ] && grep -qF "\`z\` is in a shard but not in PARALLEL" <<<"$out"'
partition_fixture p_dupes "a b" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\", \"b\"]}]}"
printf 'include skeleton.mk\nPARALLEL = a b b\n%s\n' "$TARGETS" > "$TMP/p_dupes/Makefile"
partition p_dupes
check "gate-partition: a PARALLEL that lists a word twice cannot be partitioned" \
    '[ "$rc" = 1 ] && grep -qF "lists \`b\` 2 times" <<<"$out"'
partition_fixture p_twice "a b" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\", \"b\"]}, {\"name\": \"y\", \"targets\": [\"b\"]}]}"
partition p_twice
check "gate-partition: a target in two shards is refused (by the schema, before make runs)" '[ "$rc" = 2 ] && grep -q "already listed" <<<"$out"'
partition_fixture p_empty "a b" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\", \"b\"]}, {\"name\": \"y\", \"targets\": []}]}"
partition p_empty
check "gate-partition: an empty shard is refused" '[ "$rc" = 2 ] && grep -q "at least one target" <<<"$out"'
partition_fixture p_bad "a" '{"version": 3'
partition p_bad
check "gate-partition: a project.json it cannot read exits 2 naming the file" '[ "$rc" = 2 ] && grep -q "project.json" <<<"$out"'
partition_fixture p_noparallel "" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\"]}]}"
partition p_noparallel
check "gate-partition: shards over a Makefile with no PARALLEL fail, with make's refusal shown" \
    '[ "$rc" = 2 ] && grep -q "PARALLEL is empty" <<<"$out"'
partition_fixture p_printing "a b" "{\"version\": 3, $BASE, \"shards\": [{\"name\": \"x\", \"targets\": [\"a\", \"b\"]}]}"
printf 'include skeleton.mk\n$(info noise a)\nPARALLEL = a b\n%s\n' "$TARGETS" > "$TMP/p_printing/Makefile"
partition p_printing
check "gate-partition: a Makefile printing while it is parsed does not change the answer (must remain allowed)" '[ "$rc" = 0 ]'
inner "$ROOT" -s gate-targets
check "gate-targets with no SKELETON_GATE_OUT is refused on this repository too" '[ "$rc" != 0 ] && grep -q "SKELETON_GATE_OUT is not set" <<<"$out"'
check "make harness runs gate-partition against this repository's own project.json and Makefile" \
    'grep -qF "python3 -I .github/scripts/gate-partition" <<<"$PROJECT_BLOCK"'

# --- flake-ready and flake-check: the CI flake check's two targets (docs/pipeline.md § Gate)
# fgit <name> <git args…>: git in the fixture, with no hook of the machine's in play.
fgit() { local d=$1; shift; git -C "$TMP/$d" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null "$@"; }
# flake_fixture <name> <test-changed recipe, or empty for no target>: a git repo with a base commit.
flake_fixture() {
    local recipe=$2
    if [ -n "$recipe" ]; then recipe=$(printf 'test-changed:\n\t%s\n' "$recipe"); fi
    fixture "$1" "include skeleton.mk
PARALLEL = a
$TARGETS
$recipe
"
    git -C "$TMP/$1" init -q
    fgit "$1" add -A && fgit "$1" commit -qm base
}

flake_fixture fl_missing ''
inner "$TMP/fl_missing" -s flake-ready
check "flake-ready: a Makefile with no test-changed is not ready, and says so" \
    '[ "$rc" != 0 ] && grep -q "no test-changed target" <<<"$out"'
inner "$TMP/fl_missing" doctor
check "doctor: a missing test-changed is a · line, never a failure on its own" \
    'grep -q "^· flake check: .*no test-changed target" <<<"$out" && ! grep -q "✗.*test-changed" <<<"$out"'
flake_fixture fl_todo '$(call todo,<run the changed tests>)'
inner "$TMP/fl_todo" -s flake-ready
check "flake-ready: a placeholder test-changed is not ready, naming it" \
    '[ "$rc" != 0 ] && grep -q "still a placeholder: test-changed" <<<"$out"'
inner "$TMP/fl_todo" doctor
check "doctor: a placeholder test-changed is a · line" 'grep -q "^· flake check: .*placeholder: test-changed" <<<"$out"'
check "doctor: …said once, never again as unfilled outside the gate" '! grep "unfilled outside the gate" <<<"$out" | grep -q test-changed'
fixture fl_other "include skeleton.mk
PARALLEL = a
$TARGETS
z:
	\$(call todo,<z>)
test-changed:
	\$(call todo,<run the changed tests>)
"
inner "$TMP/fl_other" doctor
check "doctor: another placeholder outside the gate is still listed (must remain allowed)" \
    'grep -q "^· unfilled outside the gate: z$" <<<"$out"'
inner "$TMP/fl_todo" -s gate-ready
check "an unfilled test-changed never makes the gate unready: it is not in PARALLEL (must remain allowed)" '[ "$rc" = 0 ]'

# The filled recipe logs each run's manifest, NUL turned to newline, and fails on the run FAIL_ON names.
REC='n=$$(($$(cat runs 2>/dev/null || echo 0) + 1)); echo $$n > runs; tr "\0" "\n" < "$(CHANGED_FILE)" > "seen.$$n"; [ "$$n" != "$${FAIL_ON:-0}" ]'
flake_fixture fl_ok "$REC"
printf 'runs\nseen.*\n' > "$TMP/fl_ok/.gitignore"; fgit fl_ok add .gitignore && fgit fl_ok commit -qm ignore
inner "$TMP/fl_ok" -s flake-ready
check "flake-ready: a filled test-changed is ready" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/fl_ok" doctor
check "doctor: a filled test-changed prints no flake line" '! grep -q "flake check" <<<"$out"'
BASE_SHA=$(git -C "$TMP/fl_ok" rev-parse HEAD)
inner "$TMP/fl_ok" flake-check
check "flake-check: no BASE is refused" '[ "$rc" != 0 ] && grep -q "BASE" <<<"$out" && [ ! -f "$TMP/fl_ok/runs" ]'
inner "$TMP/fl_ok" flake-check SKELETON_FLAKE_BASE=nope
check "flake-check: a BASE that is not a commit is refused" '[ "$rc" != 0 ] && grep -q "not a commit" <<<"$out" && [ ! -f "$TMP/fl_ok/runs" ]'
inner "$TMP/fl_ok" flake-check "SKELETON_FLAKE_BASE=--output=$TMP/fl_ok/leak"
check "flake-check: a BASE that reads as a git option is refused, and writes nothing" \
    '[ "$rc" != 0 ] && grep -q "not a commit" <<<"$out" && [ ! -e "$TMP/fl_ok/leak" ] && [ ! -f "$TMP/fl_ok/runs" ]'
inner "$TMP/fl_ok" flake-check SKELETON_FLAKE_BASE="$BASE_SHA"
check "flake-check: nothing changed since BASE succeeds without running test-changed" \
    '[ "$rc" = 0 ] && grep -q "no file added or changed" <<<"$out" && [ ! -f "$TMP/fl_ok/runs" ]'
for bad in 0 11 -1 x 2x 01 ''; do
    inner "$TMP/fl_ok" flake-check SKELETON_FLAKE_BASE="$BASE_SHA" "SKELETON_FLAKE_RUNS=$bad"
    check "flake-check: SKELETON_FLAKE_RUNS='$bad' is refused before any run" '[ "$rc" != 0 ] && grep -q "SKELETON_FLAKE_RUNS" <<<"$out" && [ ! -f "$TMP/fl_ok/runs" ]'
done
mkdir -p "$TMP/fl_ok/t"
printf 'x\n' > "$TMP/fl_ok/t/test_new.py"; printf 'x\n' > "$TMP/fl_ok/t/old_test.py"; printf 'x\n' > "$TMP/fl_ok/gone.py"
fgit fl_ok add -A && fgit fl_ok commit -qm second; MID=$(git -C "$TMP/fl_ok" rev-parse HEAD)
printf 'y\n' >> "$TMP/fl_ok/t/test_new.py"; fgit fl_ok mv t/old_test.py "t/with space_test.py"
fgit fl_ok rm -q gone.py; printf 'z\n' > "$TMP/fl_ok/t/added_test.py"
fgit fl_ok add -A && fgit fl_ok commit -qm third
inner "$TMP/fl_ok" flake-check SKELETON_FLAKE_BASE="$MID"
check "flake-check: runs test-changed 3 times by default" '[ "$rc" = 0 ] && [ "$(cat "$TMP/fl_ok/runs")" = 3 ]'
check "flake-check: the manifest holds the modified, added and renamed-to paths" \
    '[ "$(LC_ALL=C sort "$TMP/fl_ok/seen.1" | tr "\n" "|")" = "t/added_test.py|t/test_new.py|t/with space_test.py|" ]'
check "flake-check: never a deleted or renamed-from path" '! grep -q "gone.py\|old_test" "$TMP/fl_ok/seen.1"'
rm -f "$TMP/fl_ok"/runs "$TMP/fl_ok"/seen.*
inner "$TMP/fl_ok" flake-check SKELETON_FLAKE_BASE="$BASE_SHA" SKELETON_FLAKE_RUNS=10
check "flake-check: SKELETON_FLAKE_RUNS=10 runs ten times (must remain allowed)" '[ "$rc" = 0 ] && [ "$(cat "$TMP/fl_ok/runs")" = 10 ]'
check "flake-check: a path with a space arrives whole, NUL-delimited" \
    'grep -qx "t/with space_test.py" "$TMP/fl_ok/seen.1" && [ "$(wc -l < "$TMP/fl_ok/seen.1" | tr -d " ")" = 3 ]'
rm -f "$TMP/fl_ok"/runs "$TMP/fl_ok"/seen.*
INNER_ENV=(FAIL_ON=2); inner "$TMP/fl_ok" flake-check SKELETON_FLAKE_BASE="$MID"; INNER_ENV=()
check "flake-check: a red run fails it, naming the run, and stops there" \
    '[ "$rc" != 0 ] && grep -q "run 2 of 3 failed" <<<"$out" && [ "$(cat "$TMP/fl_ok/runs")" = 2 ]'
flake_fixture fl_tdd_off "$REC"
features_stub "$TMP/fl_tdd_off"; select_modules "$TMP/fl_tdd_off" "$(off_list tdd)"
inner "$TMP/fl_tdd_off" -s flake-ready
check "flake-ready: with the tdd module off it refuses, saying so, whatever test-changed holds" \
    '[ "$rc" != 0 ] && grep -q "module tdd is off" <<<"$out"'
flake_fixture fl_todo_off '$(call todo,<run the changed tests>)'
features_stub "$TMP/fl_todo_off"; select_modules "$TMP/fl_todo_off" "$(off_list tdd)"
inner "$TMP/fl_todo_off" doctor
check "doctor: with the tdd module off a placeholder test-changed prints no flake line" '! grep -q "flake check" <<<"$out"'
check "doctor: …nor lists test-changed as unfilled outside the gate" '! grep "unfilled outside the gate" <<<"$out" | grep -q test-changed'
select_modules "$TMP/fl_tdd_off" "$ALL_ON"
inner "$TMP/fl_tdd_off" -s flake-ready
check "flake-ready: the same filled test-changed with tdd on is ready (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
# The interface variables never reach the project's test-changed: a project's own BASE keeps its value.
fixture fl_leak "include skeleton.mk
PARALLEL = a
BASE = project-base
$TARGETS
test-changed:
	@echo \"base=\$(BASE) mk=\$(SKELETON_FLAKE_BASE) env=\$\$SKELETON_FLAKE_BASE runs=\$(SKELETON_FLAKE_RUNS)\" >> seen
"
git -C "$TMP/fl_leak" init -q; printf 'seen\n' > "$TMP/fl_leak/.gitignore"; fgit fl_leak add -A && fgit fl_leak commit -qm base
LEAK_BASE=$(git -C "$TMP/fl_leak" rev-parse HEAD); printf 'x\n' > "$TMP/fl_leak/t_test.py"; fgit fl_leak add -A && fgit fl_leak commit -qm t
inner "$TMP/fl_leak" flake-check SKELETON_FLAKE_BASE="$LEAK_BASE" SKELETON_FLAKE_RUNS=2
check "flake-check: test-changed sees the project's BASE and neither interface variable, by make or env" \
    '[ "$rc" = 0 ] && [ "$(sort -u "$TMP/fl_leak/seen")" = "base=project-base mk= env= runs=" ]'
check "flake-check: …and it still ran the requested number of times (must remain allowed)" '[ "$(wc -l < "$TMP/fl_leak/seen" | tr -d " ")" = 2 ]'
check "flake-check and flake-ready are never gate targets" '! grep -q "^PARALLEL.*flake" "$ROOT/Makefile"'

# gate-attest: `make all` brackets the gate with `begin` and `record` when
# .github/scripts/gate-attest exists, and the verdict never depends on it.
attest_fixture() {  # <name> <PARALLEL>: a stub gate-attest that logs its subcommand
    fixture "$1" "include skeleton.mk
PARALLEL = $2
ok:
	@echo ran-ok
bad:
	@echo ran-bad; false
"
    printf '#!/usr/bin/env bash\necho "$1" >> attest.log\necho "$*" >> attest.args\nexit "${STUB_ATTEST_RC:-0}"\n' > "$TMP/$1/.github/scripts/gate-attest"
}
attest_fixture att_ok ok
inner "$TMP/att_ok" -s all
check "make all records on success: begin, then record, once each" \
    '[ "$rc" = 0 ] && [ "$(cat "$TMP/att_ok/attest.log")" = "$(printf "begin\nrecord")" ]'
attest_fixture att_bad bad
inner "$TMP/att_bad" -s all
check "make all records nothing when a target fails, and still exits non-zero" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && ! grep -qx record "$TMP/att_bad/attest.log"'
fixture att_absent "include skeleton.mk
PARALLEL = ok
ok:
	@echo ran-ok
"
inner "$TMP/att_absent" -s all
check "make all passes when .github/scripts/gate-attest is absent (must remain allowed)" \
    '[ "$rc" = 0 ] && grep -q "gate: all steps passed" <<<"$out"'
INNER_ENV=(STUB_ATTEST_RC=1)
inner "$TMP/att_ok" -s all
INNER_ENV=()
check "make all passes when record exits 1: the verdict never depends on gate-attest" \
    '[ "$rc" = 0 ] && grep -q "gate: all steps passed" <<<"$out"'
rm -f "$TMP/att_ok/attest.log"
inner "$TMP/att_ok" -n all
check "make -n all runs neither begin nor record" '[ ! -e "$TMP/att_ok/attest.log" ]'

# begin and record share one run id (the make process's PID), and the gate is
# recorded only when the whole of PARALLEL ran and nothing could mask a failure.
rm -f "$TMP/att_ok/attest.log" "$TMP/att_ok/attest.args"
inner "$TMP/att_ok" -s all
check "begin and record carry the same --run id" '
    [ "$(wc -l < "$TMP/att_ok/attest.args" | tr -d " ")" = 2 ] &&
    b=$(sed -n 1p "$TMP/att_ok/attest.args") && r=$(sed -n 2p "$TMP/att_ok/attest.args") &&
    [[ "$b" =~ ^begin\ --run\ [0-9]+$ ]] && [ "${b#begin }" = "${r#record }" ] && [[ "$r" == record* ]]'
attest_fixture att_two ok
printf 'ok2:
	@echo ran-ok2
' >> "$TMP/att_two/Makefile"
printf 'PARALLEL = ok ok2
' >> "$TMP/att_two/Makefile"
inner "$TMP/att_two" -s all
check "a full make all over several targets still records (must remain allowed)" '[ "$rc" = 0 ] && [ "$(cat "$TMP/att_two/attest.log")" = "$(printf "begin\nrecord")" ]'
rm -f "$TMP/att_two/attest.log"
inner "$TMP/att_two" -s all PARALLEL=ok
check "make all PARALLEL=<subset> records nothing, still exits 0" '[ "$rc" = 0 ] && [ ! -e "$TMP/att_two/attest.log" ]'
inner "$TMP/att_two" -s all FOO=1
check "make all FOO=1 (any command-line variable) records nothing, still exits 0" '[ "$rc" = 0 ] && grep -q "ran-ok2$" <<<"$out" && [ ! -e "$TMP/att_two/attest.log" ]'
inner "$TMP/att_two" -s all
check "a plain make all after it still records (must remain allowed)" '[ "$rc" = 0 ] && [ "$(cat "$TMP/att_two/attest.log")" = "$(printf "begin\nrecord")" ]'
rm -f "$TMP/att_two/attest.log"
INNER_ENV=(PARALLEL=ok)
inner "$TMP/att_two" -s -e all
INNER_ENV=()
check "PARALLEL=<subset> make -e all records nothing" '[ "$rc" = 0 ] && grep -q "ran-ok$" <<<"$out" && ! grep -q ran-ok2 <<<"$out" && [ ! -e "$TMP/att_two/attest.log" ]'
attest_fixture att_i bad
inner "$TMP/att_i" -s -i all
check "make -i all with a failing target records nothing" '[ "$rc" = 0 ] && grep -q "ran-bad" <<<"$out" && [ ! -e "$TMP/att_i/attest.log" ]'
INNER_ENV=(MAKEFLAGS=i)
inner "$TMP/att_i" -s all
INNER_ENV=()
check "MAKEFLAGS=i make all with a failing target records nothing" '[ "$rc" = 0 ] && grep -q "ran-bad" <<<"$out" && [ ! -e "$TMP/att_i/attest.log" ]'

# harness-docs: the two doc checks alone.
docs_fixture() {  # <name> <links rc> <docs-check rc>
    fixture "$1" "include skeleton.mk
PARALLEL = a
a:
	@echo ran-a
"
    mkdir -p "$TMP/$1/.claude/bin"
    printf 'import sys\nopen("docs.log", "a").write("links\\n")\nsys.exit(%s)\n' "$2" > "$TMP/$1/.github/scripts/check-doc-links.py"
    printf '#!/usr/bin/env bash\necho docscheck >> docs.log\nexit %s\n' "$3" > "$TMP/$1/.claude/bin/docs-check"
}
docs_fixture hd_ok 0 0
inner "$TMP/hd_ok" -s harness-docs
check "harness-docs runs both doc checks and passes" \
    '[ "$rc" = 0 ] && [ "$(cat "$TMP/hd_ok/docs.log")" = "$(printf "links\ndocscheck")" ]'
docs_fixture hd_links 1 0
inner "$TMP/hd_links" -s harness-docs
check "harness-docs fails when the link check fails" '[ "$rc" != 0 ] && [ "$rc" != 124 ]'
docs_fixture hd_docs 0 1
inner "$TMP/hd_docs" -s harness-docs
check "harness-docs fails when docs-check fails" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qx docscheck "$TMP/hd_docs/docs.log"'
inner "$TMP/hd_ok" -s help
check "harness-docs is in make help" 'grep -q "^harness-docs " <<<"$out"'
check "harness-docs is in .PHONY" 'grep -E "^\.PHONY:" "$ROOT/skeleton.mk" | grep -qw harness-docs'

# The skeleton's own gate (.skeleton/self.mk): declared only where is-skeleton
# answers yes off the origin remote. A template copy holds the same file until
# its first sync removes it, so the file's presence alone must change nothing.
# Hermetic: the seed's placeholder Makefile and self.mk are written inline, so
# these cases run in a project too, where neither real file is the skeleton's.
SELF_MAKEFILE="include skeleton.mk
.PHONY: lint types coverage iac
PARALLEL = harness-linux lint types coverage iac
lint types coverage iac:
	\$(call todo,<cmd>)
"
SELF_MSG='gate not ready — still placeholders: lint types coverage iac'
self_fixture() {  # <name> <origin url, or - for none>
    fixture "$1" "$SELF_MAKEFILE"
    printf 'override PARALLEL = harness-linux\n' > "$TMP/$1/.skeleton/self.mk"
    cp "$SUITES_FILE" "$TMP/$1/.skeleton/"
    git -C "$TMP/$1" init -q
    [ "$2" = - ] || git -C "$TMP/$1" remote add origin "$2"
}
self_fixture self_skel git@github.com:OSS-Ventures/oss-skeleton.git
inner "$TMP/self_skel" -s gate-ready
check "the skeleton: make gate-ready passes on its own gate" '[ "$rc" = 0 ] && [ -z "$out" ]'
INNER_ENV=(SKELETON_GATE_OUT="$TMP/self_skel/targets")
inner "$TMP/self_skel" -s gate-targets
INNER_ENV=()
check "the skeleton: gate-targets lists the guard suites alone, not the Makefile's PARALLEL" \
    '[ "$rc" = 0 ] && [ "$(cat "$TMP/self_skel/targets")" = harness-linux ]'
inner "$TMP/self_skel" -n all
check "the skeleton: make all runs harness-linux and no placeholder" \
    '[ "$rc" = 0 ] && grep -q "harness-linux" <<<"$out" && ! grep -q "not configured yet" <<<"$out"'
INNER_ENV=(SKELETON_GATE_OUT="$TMP/self_skel/attest")
inner "$TMP/self_skel" -s whole-gate-env
INNER_ENV=()
check "the skeleton: the gate is still attestable (override is the skeleton's own)" '[ "$(cat "$TMP/self_skel/attest")" = y ]'
# The shipped self.mk is the skeleton's alone: a template copy's own file is ignored (and may be edited or
# deleted there), so only the upstream checkout asserts on it.
if bash "$HERE/is-skeleton" "$ROOT"; then
    cp "$ROOT/.skeleton/self.mk" "$TMP/self_skel/.skeleton/self.mk"
    inner "$TMP/self_skel" -s help
    check "the skeleton: make help lists the skeleton-only targets, which only its self.mk documents" \
        'grep -qE "^catalogue-profiles " <<<"$out" && grep -qE "^artifact-port-browser " <<<"$out"'
fi
printf 'override PARALLEL = harness-linux\n' > "$TMP/self_skel/.skeleton/self.mk"
fixture self_tc_copy "include skeleton.mk
PARALLEL = a
a:
	@true
"
mkdir -p "$TMP/self_tc_copy/.skeleton"
printf 'override PARALLEL = harness-linux\n' > "$TMP/self_tc_copy/.skeleton/self.mk"
git -C "$TMP/self_tc_copy" init -q
git -C "$TMP/self_tc_copy" remote add origin git@github.com:SomeOrg/some-project.git
for d in self_skel self_tc_copy; do
    cp "$ROOT/.skeleton/render" "$ROOT"/.skeleton/render_*.py "$TMP/$d/.skeleton/"
    printf '%s\n' "$EMPTY_CONFIG" > "$TMP/$d/.skeleton/project.json"
done
inner "$TMP/self_skel" doctor
check "the skeleton: make doctor does not say its gate has no toolchain (harness-linux is its gate)" '! grep -q "$TOOLCHAIN_MSG" <<<"$out"'
inner "$TMP/self_tc_copy" doctor
check "a template copy is not the skeleton: make doctor keeps the toolchain note (must remain allowed)" 'grep -q "^· .*$TOOLCHAIN_MSG" <<<"$out"'
inner "$TMP/self_skel" -s gate-ready PARALLEL=lint
check "the skeleton: a command-line PARALLEL is not honoured as the gate" '[ "$rc" = 0 ]'
INNER_ENV=(SKELETON_GATE_OUT="$TMP/self_skel/attest2")
inner "$TMP/self_skel" -s whole-gate-env PARALLEL=lint
INNER_ENV=()
check "the skeleton: whole-gate-env with a command-line PARALLEL attests nothing" '[ "$rc" = 0 ] && [ ! -s "$TMP/self_skel/attest2" ]'
INNER_ENV=(PARALLEL=lint SKELETON_GATE_OUT="$TMP/self_skel/attest3")
inner "$TMP/self_skel" -e -s whole-gate-env
check "the skeleton: make -e with a stray PARALLEL in the environment still attests" '[ "$rc" = 0 ] && [ "$(cat "$TMP/self_skel/attest3")" = y ]'
INNER_ENV=(PARALLEL=lint)
inner "$TMP/self_skel" -e -n all
INNER_ENV=()
check "the skeleton: make -e all with a stray PARALLEL still runs harness-linux alone" \
    '[ "$rc" = 0 ] && grep -q "harness-linux" <<<"$out" && ! grep -q "not configured yet" <<<"$out"'
self_fixture self_nosuites git@github.com:OSS-Ventures/oss-skeleton.git
rm "$TMP/self_nosuites/.skeleton/harness-suites.mk"
inner "$TMP/self_nosuites" -s harness
check "the skeleton without its suites file refuses, naming the file, and launches nothing (must remain refused)" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "harness-suites.mk is missing" <<<"$out"'
inner "$TMP/self_nosuites" -s gate-ready
check "…and so does every other target of that tree" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "harness-suites.mk is missing" <<<"$out"'
self_fixture self_nosuites_copy git@github.com:SomeOrg/some-project.git
rm "$TMP/self_nosuites_copy/.skeleton/harness-suites.mk"
inner "$TMP/self_nosuites_copy" -s harness-native-ok
check "a project without the suites file parses, and its harness has no suite (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/self_skel" -s artifact-port-browser
check "in the skeleton, a missing extractor suite fails, naming it (must remain refused)" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "collect.test.sh is missing from oss-skeleton itself" <<<"$out" && ! grep -q "skeleton only" <<<"$out"'
self_fixture self_copy git@github.com:SomeOrg/some-project.git
inner "$TMP/self_copy" -s gate-ready
check "a template copy holding self.mk: gate-ready still refuses with the placeholder message" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
INNER_ENV=(SKELETON_SELF=y SKELETON_GATE_OUT="$TMP/self_copy/attest")
inner "$TMP/self_copy" -e -s gate-ready
INNER_ENV=()
check "a template copy: SKELETON_SELF=y in the environment with make -e still refuses" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
inner "$TMP/self_copy" -s gate-ready SKELETON_SELF=y
check "a template copy: SKELETON_SELF=y on the command line still refuses" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
self_fixture self_fork git@github.com:OSS-Ventures/oss-skeleton-fork.git
inner "$TMP/self_fork" -s gate-ready
check "an origin that only starts like the skeleton's: still refuses" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
self_fixture self_noorigin -
inner "$TMP/self_noorigin" -s gate-ready
check "no origin (is-skeleton cannot answer): still refuses" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
self_fixture self_nogit -
rm -rf "$TMP/self_nogit/.git"
inner "$TMP/self_nogit" -s gate-ready
check "no git at all: still refuses" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
self_fixture self_noscript git@github.com:OSS-Ventures/oss-skeleton.git
rm "$TMP/self_noscript/.github/scripts/is-skeleton"
inner "$TMP/self_noscript" -s gate-ready
check "is-skeleton missing: still refuses" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'
fixture self_project "$SELF_MAKEFILE"
inner "$TMP/self_project" -s gate-ready
check "a project with placeholders and no self.mk: same refusal" '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$SELF_MSG" <<<"$out"'

echo "skeleton-mk: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
