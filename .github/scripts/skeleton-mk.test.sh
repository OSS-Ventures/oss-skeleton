#!/usr/bin/env bash
# Tests for skeleton.mk's gate targets against a project Makefile: a PARALLEL
# that is empty, undefined or names `all` is refused by every target that
# reads it — `all` without recursing into its own default goal, `gate-ready`
# and `gate-targets` without calling an empty gate ready — and `doctor`
# reports it; a filled PARALLEL, and the shipped Makefile, still work.
# `gate-targets` writes the list into the file SKELETON_GATE_OUT names, apart
# from what the Makefile prints while it is parsed; `gate-unit` runs the one
# target SKELETON_GATE_UNIT names, and refuses any other.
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

# Seconds any one make may take here; a recursion is killed at it.
WATCHDOG=20
EMPTY_MSG='PARALLEL is empty: list your gate targets in the Makefile — AGENTS.md § Gate'

# fixture <name> <Makefile text>: a directory holding skeleton.mk and it.
fixture() {
    mkdir -p "$TMP/$1"
    cp "$ROOT/skeleton.mk" "$TMP/$1/skeleton.mk"
    printf '%s' "$2" > "$TMP/$1/Makefile"
}

# inner <dir> <make args…>: make in <dir> with a clean make environment — an
# outer `make harness` hands down MAKEFLAGS and its jobserver — under the
# watchdog. Sets rc (124 on a kill) and out (stdout and stderr).
inner() {
    local dir=$1; shift
    out=$(cd "$dir" && env -u MAKEFLAGS -u MFLAGS -u GNUMAKEFLAGS -u MAKELEVEL -u MAKEOVERRIDES -u PARALLEL \
        python3 -c '
import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=int(sys.argv[1])))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    print("killed by the watchdog", file=sys.stderr)
    sys.exit(124)
' "$WATCHDOG" make --no-print-directory "$@" 2>&1)
    rc=$?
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

for case in empty blank undefined; do
    for target in all gate-ready gate-targets gate-unit; do
        inner "$TMP/$case" -s "$target"
        check "$case PARALLEL: make $target is refused, non-zero, and names the fix" \
            '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "$EMPTY_MSG" <<<"$out"'
    done
    inner "$TMP/$case" -s all
    check "$case PARALLEL: make all runs no target at all" '! grep -q "^ran-" <<<"$out"'
    inner "$TMP/$case" doctor
    check "$case PARALLEL: make doctor reports it as a ✗ line and fails" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "✗ $EMPTY_MSG" <<<"$out"'
done

for target in all gate-ready gate-targets gate-unit; do
    inner "$TMP/self" -s "$target"
    check "PARALLEL naming all: make $target is refused rather than run itself" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -qF "PARALLEL names all" <<<"$out"'
done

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
    for target in all gate-ready gate-targets; do
        inner "$TMP/$case" -s "$target"
        check "PARALLEL holding $case: make $target is refused as not a plain target name" \
            '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "not a plain target name" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
    done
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
SKELETON_GATE_UNIT=ci inner "$TMP/reenter" -s gate-unit
check "…and so does make gate-unit on it" \
    '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "reached again from inside the gate" <<<"$out"'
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

# The input that must keep working: a filled PARALLEL.
inner "$TMP/filled" -s all
check "filled PARALLEL: make all runs every target and passes" \
    '[ "$rc" = 0 ] && grep -qx ran-a <<<"$out" && grep -qx ran-b <<<"$out" && grep -q "gate: all steps passed" <<<"$out"'
inner "$TMP/filled" -s gate-ready
check "filled PARALLEL: make gate-ready says ready" '[ "$rc" = 0 ] && [ -z "$out" ]'
inner "$TMP/filled" -s gate-targets
check "filled PARALLEL: make gate-targets lists it, one per line" '[ "$rc" = 0 ] && [ "$out" = "a
b" ]'
inner "$TMP/filled" doctor
check "filled PARALLEL: make doctor says nothing about it" '! grep -q "PARALLEL" <<<"$out"'

# A project Makefile printing while it is parsed: its words stay on stdout,
# and the list in the file is PARALLEL alone.
fixture noisy "include skeleton.mk
PARALLEL = a b
\$(info noise from the project)
$TARGETS"
inner "$TMP/noisy" -s gate-targets SKELETON_GATE_OUT="$TMP/listed"
check "make gate-targets writes PARALLEL alone into SKELETON_GATE_OUT's file, the parse-time noise left on stdout" \
    '[ "$rc" = 0 ] && [ "$(cat "$TMP/listed" 2>/dev/null)" = "a
b" ] && grep -q "noise from the project" <<<"$out" && ! grep -qx a <<<"$out"'

# gate-unit: one target of PARALLEL, from the environment, and nothing else.
unit() { SKELETON_GATE_UNIT=$1 inner "$TMP/filled" -s gate-unit; }
unit a
check "SKELETON_GATE_UNIT=a make gate-unit runs a, and only a" '[ "$rc" = 0 ] && [ "$out" = ran-a ]'
for bad in c "a b" "" "%" "a%"; do
    unit "$bad"
    check "SKELETON_GATE_UNIT='$bad' is refused, running nothing" \
        '[ "$rc" != 0 ] && [ "$rc" != 124 ] && grep -q "SKELETON_GATE_UNIT" <<<"$out" && ! grep -q "^ran-" <<<"$out"'
done

# What a target sees under `make all` and under `gate-unit`: the same
# MAKELEVEL, and SKELETON_GATE_UNIT neither as a make nor an env variable.
fixture probe "include skeleton.mk
PARALLEL = probe
probe:
	@echo \"probe [\$(MAKELEVEL)] [\$(SKELETON_GATE_UNIT)] [\$\${SKELETON_GATE_UNIT-unset}]\"
"
inner "$TMP/probe" -s all
seen_all=$(grep "^probe " <<<"$out")
SKELETON_GATE_UNIT=probe inner "$TMP/probe" -s gate-unit
seen_unit=$(grep "^probe " <<<"$out")
check "a target run by gate-unit sees what make all shows it: MAKELEVEL 1, no SKELETON_GATE_UNIT" \
    '[ "$seen_all" = "probe [1] [] [unset]" ] && [ "$seen_unit" = "$seen_all" ]'

# The shipped Makefile: its PARALLEL is listed, and its gate is unready on the
# placeholders, not on PARALLEL.
inner "$ROOT" -s gate-targets
check "the shipped Makefile: make gate-targets lists its PARALLEL" \
    '[ "$rc" = 0 ] && [ "$(tr "\n" " " <<<"$out")" = "harness-linux lint types coverage iac " ]'
inner "$ROOT" -s gate-ready
check "the shipped Makefile: make gate-ready is unready on its placeholders, not on PARALLEL" \
    '[ "$rc" != 0 ] && grep -q "still placeholders" <<<"$out" && ! grep -q "PARALLEL" <<<"$out"'

echo "skeleton-mk: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
