#!/usr/bin/env bash
# Tests for catalogue-profiles: which profiles it derives from a catalogue, that
# it refuses outside oss-skeleton's own clean checkout, and that a run syncs
# each profile with --features-from, then runs the project's make harness and
# make doctor, failing on either. The sync is a stand-in writing a Makefile
# whose harness and doctor leave a mark, so no real project is built here.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}
git_q() { git -C "$1" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null -c commit.gpgsign=false "${@:2}"; }
unset MAKEFLAGS MFLAGS GNUMAKEFLAGS MAKELEVEL MAKEOVERRIDES
export RUN_PARALLEL_PROGRESS=0

# The catalogue v1 module graph: requires and defaults, nothing else read here.
CATALOGUE='{"version": 1, "modules": {
 "core": {"default": true, "requires": []},
 "pipeline": {"default": true, "requires": []},
 "conventions": {"default": true, "requires": []},
 "tdd": {"default": true, "requires": []},
 "review": {"default": true, "requires": ["pipeline"]},
 "codex": {"default": true, "requires": ["review"]},
 "lots": {"default": true, "requires": ["pipeline"]},
 "maestro": {"default": true, "requires": ["pipeline"]},
 "guards": {"default": true, "requires": []},
 "terraform": {"default": true, "requires": []},
 "post-deploy": {"default": true, "requires": ["pipeline"]},
 "agents-eval": {"default": false, "requires": []},
 "artifact-port": {"default": false, "requires": ["pipeline"]},
 "codegraph": {"default": true, "requires": []},
 "ecc": {"default": true, "requires": []}}}'

# A stand-in skeleton: the script and its helpers, the catalogue, and a sync
# that records its arguments, writes a Makefile whose harness and doctor leave
# marks (doctor fails while agents-eval is on), and an AGENTS.md naming modules.
SK=$TMP/skel
mkdir -p "$SK/.github/scripts" "$SK/.skeleton"
cp "$HERE/catalogue-profiles" "$HERE/is-skeleton" "$HERE/run-parallel" "$SK/.github/scripts/"
printf '%s\n' "$CATALOGUE" > "$SK/.skeleton/catalogue.json"
cat > "$SK/.skeleton/sync" <<'SYNC'
#!/usr/bin/env bash
[ "$1" = --features-from ] || { echo "stub sync: no --features-from" >&2; exit 2; }
answers=$2 target=${@: -1}
printf '%s\n' "$*" > "$target/sync-args"
cp "$answers" "$target/answers.json"
printf 'harness:\n\t@touch harness-ran\ndoctor:\n\t@touch doctor-ran\n\t@[ ! -e fail-doctor ]\nskeleton-render:\n\t@grep -q skip_pull_requests .skeleton/project.json && touch render-ran\n' > "$target/Makefile"
grep -q '"agents-eval": true' "$answers" && touch "$target/fail-doctor"
# A real sync seeds a project.json with the gate switches; the tags-only profile starts from it, unless the answers say
# the sync forgot it.
if grep -q '"release-tags": true' "$answers" && ! grep -q '"no-project-json": true' "$answers"; then
    mkdir -p "$target/.skeleton"
    printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "unrelated": "kept", "gate": {"skip_tested_tree": true, "cancel_superseded_pr_runs": true}}\n' > "$target/.skeleton/project.json"
fi
printf '## Codex\nUse codex here.\nOff in this project: module `codex` is deselected.\nA codexish word.\n' > "$target/AGENTS.md"
grep -q '"plant-dangling": true' "$answers" && printf 'See .github/scripts/run-parallel for it.\n' >> "$target/AGENTS.md"
exit 0
SYNC
chmod +x "$SK/.skeleton/sync"
git_q "$SK" init -q && git_q "$SK" add -A && git_q "$SK" commit -qm skel
git_q "$SK" remote add origin https://github.com/OSS-Ventures/oss-skeleton.git
CP="$SK/.github/scripts/catalogue-profiles"

echo "catalogue-profiles"

# --- the profiles --------------------------------------------------------------
out=$(python3 -I "$CP" --list --catalogue "$SK/.skeleton/catalogue.json" 2>&1); rc=$?
check "the v1 catalogue yields 18 profiles" '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = 18 ]'
check "all, defaults and core come first" '[ "$(cut -d" " -f1 <<<"$out" | head -3 | tr "\n" " ")" = "all defaults core " ]'
check "core alone turns on nothing but core" 'grep -qx "core core" <<<"$out"'
check "maestro's profile is maestro and pipeline only" 'grep -qx "maestro core maestro pipeline" <<<"$out"'
check "codex's profile closes over its requirements, transitively" 'grep -qx "codex core codex pipeline review" <<<"$out"'
check "defaults leave off what the catalogue does not recommend" \
    'grep "^defaults " <<<"$out" | grep -qvwE "agents-eval|artifact-port" && grep "^defaults " <<<"$out" | grep -qw ecc'
check "every optional module has a profile of its own name" \
    '[ "$(cut -d" " -f1 <<<"$out" | tail -n +4 | grep -vx template-copy | sort | tr "\n" " ")" = "agents-eval artifact-port codegraph codex conventions ecc guards lots maestro pipeline post-deploy review tdd terraform " ]'
# The tags-only profile exists only where the catalogue holds release-tags: the defaults plus that module.
printf '{"modules": {"pipeline": {"default": true}, "release-tags": {"default": false, "requires": ["pipeline"]}, "agents-eval": {"default": false}}}\n' > "$TMP/tags.json"
out=$(python3 -I "$CP" --list --catalogue "$TMP/tags.json" 2>&1)
check "a catalogue with release-tags yields a tags-only profile: the defaults plus release-tags" \
    'grep -qx "tags-only core pipeline release-tags" <<<"$out"'
check "…and a catalogue without release-tags yields none (must remain allowed)" \
    '! python3 -I "$CP" --list --catalogue "$SK/.skeleton/catalogue.json" | grep -q "^tags-only "'
printf '{"modules": {"a": {"requires": ["ghost"]}}}\n' > "$TMP/broken.json"
out=$(python3 -I "$CP" --list --catalogue "$TMP/broken.json" 2>&1); rc=$?
check "a requirement the catalogue does not hold is refused, named" '[ "$rc" = 2 ] && grep -q "ghost" <<<"$out"'
if [ -f "$ROOT/.skeleton/catalogue.json" ]; then
    out=$(python3 -I "$HERE/catalogue-profiles" --list 2>&1); rc=$?
    modules=$(python3 -c 'import json, sys; print(len([m for m in json.load(open(sys.argv[1]))["modules"] if m != "core"]))' "$ROOT/.skeleton/catalogue.json")
    check "this tree's catalogue: one profile per optional module, plus all, defaults, core, template-copy and tags-only" \
        '[ "$rc" = 0 ] && [ "$(wc -l <<<"$out" | tr -d " ")" = "$((modules + 5))" ] && grep -q "^tags-only .*release-tags" <<<"$out"'
else
    echo "  skip this tree's catalogue: .skeleton/catalogue.json not in this tree yet"
fi

# --- refusals ------------------------------------------------------------------
OTHER=$TMP/other
cp -R "$SK" "$OTHER" && git_q "$OTHER" remote set-url origin https://github.com/acme/project.git
out=$(python3 -I "$OTHER/.github/scripts/catalogue-profiles" 2>&1); rc=$?
check "outside oss-skeleton it refuses, saying why, and syncs nothing" \
    '[ "$rc" = 2 ] && grep -q "oss-skeleton" <<<"$out" && ! grep -q "^--- " <<<"$out"'
touch "$SK/dirty"
out=$(python3 -I "$CP" all 2>&1); rc=$?
check "a dirty checkout is refused before any sync" '[ "$rc" = 2 ] && grep -q "uncommitted changes" <<<"$out" && ! grep -q "^--- " <<<"$out"'
rm "$SK/dirty"
out=$(python3 -I "$CP" nonesuch 2>&1); rc=$?
check "an unknown profile name is refused" '[ "$rc" = 2 ] && grep -q "no profile named nonesuch" <<<"$out"'

# --- one profile, run as run-parallel launches it ------------------------------
printf '{"agents-eval": false, "codex": false, "maestro": true, "pipeline": true}\n' > "$TMP/a.json"
out=$(python3 -I "$CP" --one maestro "$TMP/a.json" "$TMP/p-maestro" 2>&1); rc=$?
check "one profile: the sync runs with --features-from and the answers file, into the project" \
    '[ "$rc" = 0 ] && [ "$(cat "$TMP/p-maestro/sync-args")" = "--features-from $TMP/a.json $TMP/p-maestro" ]'
check "…then the project's make harness and make doctor both run" \
    '[ -e "$TMP/p-maestro/harness-ran" ] && [ -e "$TMP/p-maestro/doctor-ran" ]'
check "…in a git project holding the sync as a commit, its hooks path set" \
    '[ -z "$(git -C "$TMP/p-maestro" status --porcelain -- AGENTS.md Makefile)" ] && [ "$(git -C "$TMP/p-maestro" config core.hooksPath)" = .githooks ]'
check "…and the review lists the AGENTS.md lines naming an off module, not the stub nor a longer word" \
    '[ "$(cat "$TMP/p-maestro.review")" = "AGENTS.md:2: Use codex here." ]'
out=$(python3 -I "$CP" --one template-copy "$TMP/a.json" "$TMP/p-tc" 2>&1); rc=$?
check "the template-copy profile starts as the checkout's tracked files, committed, then syncs" \
    '[ "$rc" = 0 ] && grep -q "^--- template-copy: template copy (exit 0)" <<<"$out" && [ -f "$TMP/p-tc/.skeleton/catalogue.json" ] && [ -e "$TMP/p-tc/sync-args" ]'
check "…passing --retire for each module its answers turn off, and only those" \
    '[ "$(cat "$TMP/p-tc/sync-args")" = "--features-from $TMP/a.json --retire module-agents-eval --retire module-codex $TMP/p-tc" ]'
check "…while any other profile starts empty (must remain allowed)" '[ ! -e "$TMP/p-maestro/.skeleton/catalogue.json" ]'
# The seed check: a skeleton that ships a seed and holds a tags-only file of its own. Its stub sync
# replaces the copy's file with the seed and renders a gate.yml, unless the answers say it forgot.
SK2=$TMP/skel2
cp -R "$SK" "$SK2" && rm -rf "$SK2/.git"
mkdir -p "$SK2/.skeleton/seeded"
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}}\n' > "$SK2/.skeleton/seeded/project.json"
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"skip_pull_requests": true}}\n' > "$SK2/.skeleton/project.json"
python3 - "$SK2/.skeleton/sync" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
add = r"""
if [ -e "$target/.skeleton/seeded/project.json" ]; then
    mkdir -p "$target/.github/workflows"
    if grep -q '"forgets-seed": true' "$answers"; then
        printf 'on:\n  push:\njobs:\n  tag verdict:\n' > "$target/.github/workflows/gate.yml"
    else
        cp "$target/.skeleton/seeded/project.json" "$target/.skeleton/project.json"
        printf 'on:\n  pull_request:\n  push:\njobs:\n  gate:\n' > "$target/.github/workflows/gate.yml"
    fi
fi
exit 0
"""
open(p, "w").write(s[: s.rindex("exit 0")] + add.lstrip("\n"))
PY
git_q "$SK2" init -q && git_q "$SK2" add -A && git_q "$SK2" commit -qm skel2
git_q "$SK2" remote add origin https://github.com/OSS-Ventures/oss-skeleton.git
CP2="$SK2/.github/scripts/catalogue-profiles"
out=$(python3 -I "$CP2" --one template-copy "$TMP/a.json" "$TMP/p-tc2" 2>&1); rc=$?
check "the template-copy profile checks, after its sync, that the copy holds the seed and a gate.yml that is not tags-only" \
    '[ "$rc" = 0 ] && grep -q "^--- template-copy: seed check (exit 0)" <<<"$out" && ! grep -q "release_tags" "$TMP/p-tc2/.skeleton/project.json"'
printf '{"agents-eval": false, "codex": false, "maestro": true, "pipeline": true, "forgets-seed": true}\n' > "$TMP/f.json"
out=$(python3 -I "$CP2" --one template-copy "$TMP/f.json" "$TMP/p-tc3" 2>&1); rc=$?
check "…and fails the profile, naming the check, when the sync left the skeleton's own file and a tags-only gate.yml" \
    '[ "$rc" = 1 ] && grep -q "profile template-copy failed: seed check" <<<"$out" && grep -q "holds a release_tags block" <<<"$out" && grep -q "no pull_request trigger" <<<"$out" && grep -q "tag verdict" <<<"$out"'
check "…while a skeleton shipping no seed runs no such check (must remain allowed)" '! grep -q "seed check" <<<"$(python3 -I "$CP" --one template-copy "$TMP/a.json" "$TMP/p-tc4" 2>&1)"'
printf '{"pipeline": true, "release-tags": true, "agents-eval": false}\n' > "$TMP/t.json"
out=$(python3 -I "$CP" --one tags-only "$TMP/t.json" "$TMP/p-to" 2>&1); rc=$?
check "the tags-only profile sets skip_pull_requests, renders, and commits it before the harness runs" \
    '[ "$rc" = 0 ] && [ -e "$TMP/p-to/render-ran" ] && python3 -c "import json, sys; c = json.load(open(sys.argv[1])); sys.exit(0 if c[\"release_tags\"][\"skip_pull_requests\"] is True and \"gate\" not in c else 1)" "$TMP/p-to/.skeleton/project.json" && [ -z "$(git -C "$TMP/p-to" status --porcelain -- .skeleton)" ] && [ -e "$TMP/p-to/harness-ran" ]'
check "…dropping the whole gate block and keeping what is unrelated" \
    'python3 -c "import json, sys; c = json.load(open(sys.argv[1])); sys.exit(0 if \"gate\" not in c and c[\"unrelated\"] == \"kept\" and c[\"toolchain\"] == {\"profiles\": {\"base\": []}} else 1)" "$TMP/p-to/.skeleton/project.json"'
printf '{"pipeline": true, "release-tags": true, "no-project-json": true}\n' > "$TMP/t2.json"
out=$(python3 -I "$CP" --one tags-only "$TMP/t2.json" "$TMP/p-to2" 2>&1); rc=$?
check "a project.json missing after the sync fails the profile, naming the file, and is not filled in" \
    '[ "$rc" = 1 ] && grep -q "project.json: missing after the sync" <<<"$out" && grep -q "profile tags-only failed: tags-only mode" <<<"$out" && [ ! -e "$TMP/p-to2/.skeleton/project.json" ]'
check "…while another profile leaves project.json alone (must remain allowed)" '[ ! -e "$TMP/p-maestro/render-ran" ] && [ ! -e "$TMP/p-maestro/.skeleton/project.json" ]'
printf '{"agents-eval": true}\n' > "$TMP/b.json"
out=$(python3 -I "$CP" --one agents-eval "$TMP/b.json" "$TMP/p-ae" 2>&1); rc=$?
check "a failing make doctor fails the profile, naming the step" \
    '[ "$rc" = 1 ] && grep -q "profile agents-eval failed: make doctor" <<<"$out"'

# --- dangling references: a shipped file naming a tracked path the profile does not ship ---------
# The stub skeleton tracks .github/scripts/run-parallel, which no stub project holds.
mkdir -p "$TMP/d-bad" "$TMP/d-up" "$TMP/d-ok"
printf 'one\nSee .github/scripts/run-parallel for it.\n' > "$TMP/d-bad/AGENTS.md"
printf 'See .github/scripts/run-parallel in OSS-Ventures/oss-skeleton.\n' > "$TMP/d-up/AGENTS.md"
printf 'Nothing is named here but .skeleton/catalogue-ish words.\n' > "$TMP/d-ok/AGENTS.md"
out=$(python3 -I "$CP" --dangling "$TMP/d-bad" 2>&1); rc=$?
check "a planted reference to a tracked path the project does not hold fails, naming file:line and the path" \
    '[ "$rc" = 1 ] && grep -q "^AGENTS.md:2: .github/scripts/run-parallel" <<<"$out"'
out=$(python3 -I "$CP" --dangling "$TMP/d-up" 2>&1); rc=$?
check "…while the same reference qualified as upstream passes (must remain allowed)" '[ "$rc" = 0 ] && [ -z "$out" ]'
out=$(python3 -I "$CP" --dangling "$TMP/d-ok" 2>&1); rc=$?
check "…and so does a file naming no tracked path, a longer word included (must remain allowed)" '[ "$rc" = 0 ]'
cp "$TMP/d-bad/AGENTS.md" "$TMP/d-ok/AGENTS.md"; mkdir -p "$TMP/d-ok/.github/scripts"; touch "$TMP/d-ok/.github/scripts/run-parallel"
check "…and a reference to a path the project does ship (must remain allowed)" 'python3 -I "$CP" --dangling "$TMP/d-ok" >/dev/null 2>&1'
# The allowlist and the same-module rule, on a checkout tracking .github/scripts/ci-tag and tools/b.
SK3=$TMP/skel3
cp -R "$SK" "$SK3" && rm -rf "$SK3/.git"
mkdir -p "$SK3/tools"; touch "$SK3/.github/scripts/ci-tag" "$SK3/tools/b"
printf '{"version": 1, "modules": {"core": {"requires": []}, "x": {"requires": [], "files": ["docs/a.md", "tools/b"], "active": []}}}\n' > "$SK3/.skeleton/catalogue.json"
git_q "$SK3" init -q && git_q "$SK3" add -A && git_q "$SK3" commit -qm skel3
CP3="$SK3/.github/scripts/catalogue-profiles"
mkdir -p "$TMP/e-allow/docs" "$TMP/e-deny/docs" "$TMP/e-same/docs" "$TMP/e-other/docs" "$TMP/e-mark/docs" "$TMP/e-mark2/docs"
printf 'The sync withholds .github/scripts/ci-tag here.\n' > "$TMP/e-allow/docs/sync.md"
printf 'The sync withholds .github/scripts/ci-tag here.\n' > "$TMP/e-deny/docs/other.md"
printf 'See tools/b.\n' > "$TMP/e-same/docs/a.md"
printf 'See tools/b.\n' > "$TMP/e-other/docs/c.md"
printf 'See oss-skeleton:tools/b upstream.\n' > "$TMP/e-mark/docs/c.md"
printf 'See oss-skeleton:tools/b and .github/scripts/ci-tag.\n' > "$TMP/e-mark2/docs/c.md"
check "an allowlist entry passes the named pair (docs/sync.md naming ci-tag)" 'python3 -I "$CP3" --dangling "$TMP/e-allow" >/dev/null 2>&1'
out=$(python3 -I "$CP3" --dangling "$TMP/e-deny" 2>&1); rc=$?
check "…and the same path named from another file fails, so the entry is per target" '[ "$rc" = 1 ] && grep -q "^docs/other.md:1: .github/scripts/ci-tag" <<<"$out"'
check "the same-module rule passes a file a module lists naming another file it lists" 'python3 -I "$CP3" --dangling "$TMP/e-same" >/dev/null 2>&1'
out=$(python3 -I "$CP3" --dangling "$TMP/e-other" 2>&1); rc=$?
check "…and a file of no such module naming it fails" '[ "$rc" = 1 ] && grep -q "^docs/c.md:1: tools/b" <<<"$out"'
check "an oss-skeleton: marker directly before a path exempts that path" 'python3 -I "$CP3" --dangling "$TMP/e-mark" >/dev/null 2>&1'
out=$(python3 -I "$CP3" --dangling "$TMP/e-mark2" 2>&1); rc=$?
check "…and not another path on the same line" '[ "$rc" = 1 ] && grep -q "^docs/c.md:1: .github/scripts/ci-tag" <<<"$out" && ! grep -q ": tools/b" <<<"$out"'
printf '{"agents-eval": false, "codex": false, "maestro": true, "pipeline": true, "plant-dangling": true}\n' > "$TMP/pd.json"
out=$(python3 -I "$CP" --one maestro "$TMP/pd.json" "$TMP/p-pd" 2>&1); rc=$?
check "a profile whose sync ships such a reference fails, naming the step and the line" \
    '[ "$rc" = 1 ] && grep -q "profile maestro failed: dangling references" <<<"$out" && grep -q "AGENTS.md:5: .github/scripts/run-parallel" <<<"$out"'

# --- a whole run ---------------------------------------------------------------
out=$(python3 -I "$CP" maestro core 2>&1); rc=$?
check "a run of named profiles passes when each passes, and prints each review" \
    '[ "$rc" = 0 ] && grep -q "^review maestro: 1 line" <<<"$out" && grep -q "^review core: 1 line" <<<"$out" && grep -q "^  AGENTS.md:2: Use codex here." <<<"$out"'
check "…and keeps no scratch project behind" '! grep -q "kept under" <<<"$out"'
out=$(python3 -I "$CP" maestro agents-eval 2>&1); rc=$?
check "a run fails when one profile fails, naming it, and keeps its project" \
    '[ "$rc" = 1 ] && grep -q "FAIL.*--one agents-eval" <<<"$out" && grep -q "ok .*--one maestro" <<<"$out" && grep -q "kept under" <<<"$out"'
kept=$(sed -n 's/.*kept under //p' <<<"$out")
check "…whose answers file holds every optional module, on or off" \
    'python3 -c "import json, sys; a = json.load(open(sys.argv[1])); sys.exit(0 if len(a) == 14 and a[\"agents-eval\"] and not a[\"codex\"] and \"core\" not in a else 1)" "$kept/agents-eval.answers.json"'
[ -n "$kept" ] && rm -rf "$kept"

# Profiles run one after another: each harness is parallel inside, and all of
# them at once ran the host out of processes. Each stub harness holds a lock
# directory while it runs and marks any overlap.
LOCK=$TMP/harness-running OVERLAP=$TMP/harness-overlap
sed -i.bak "s#harness:\\\\n\\\\t@touch harness-ran#harness:\\\\n\\\\t@mkdir '$LOCK' 2>/dev/null || touch '$OVERLAP'; sleep 1; touch harness-ran; rmdir '$LOCK'#" "$SK/.skeleton/sync"
rm -f "$SK/.skeleton/sync.bak"; git_q "$SK" commit -qam "harness holds a lock"
out=$(python3 -I "$CP" maestro core codex 2>&1); rc=$?
check "profiles run one at a time: no two harnesses overlap" '[ "$rc" = 0 ] && grep -q "mkdir" "$SK/.skeleton/sync" && [ ! -e "$OVERLAP" ]'
check "…and every one of them still runs (must remain allowed)" \
    '[ "$(grep -c "^  ok .*--one " <<<"$out")" = 3 ]'

echo "catalogue-profiles: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
