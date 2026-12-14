#!/usr/bin/env bash
# Tests for harness-inputs: the one classifier of which changed paths are harness inputs, shared by
# harness-route and gate-verdict. Exit 0 none, 1 at least one (stdout names each), 2 cannot classify.
# Its two matchers are mirrored from their owners and held equal here: the glob grammar of
# SKIP_DECISION_SCRIPT (render_gate.py) and render_features.matches.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
IN="$HERE/harness-inputs"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# BASE: a temp root holding a copy of the real manifest and a project.json with no extras, so no case here
# reads the live project's own gate.harness_inputs.
BASE="$TMP/base"; mkdir -p "$BASE/.skeleton"
cp "$ROOT/.skeleton/manifest" "$BASE/.skeleton/manifest"; echo '{"version": 3}' > "$BASE/.skeleton/project.json"
# cls <path>…: classify against BASE; sets rc and out.
cls() { out=$(printf '%s\0' "$@" | python3 -I "$IN" classify --root "$BASE"); rc=$?; }
# clsr <root> <extra args> -- <path>…
clsr() {
    local root=$1 extra=$2; shift 3
    # $extra is split into words on purpose, never expanded as a pattern against the current directory.
    # shellcheck disable=SC2086
    out=$(set -f; printf '%s\0' "$@" | python3 -I "$IN" classify --root "$root" $extra 2>/dev/null); rc=$?
}
input() { cls "$1"; [ "$rc" = 1 ] && [ "$(printf '%s' "$out" | cut -f1)" = input ]; }
allowed() { cls "$1"; [ "$rc" = 0 ] && [ -z "$out" ]; }

# mkroot <dir> <manifest text> <project.json text>
mkroot() {
    mkdir -p "$1/.skeleton"
    printf '%s\n' "$2" > "$1/.skeleton/manifest"
    printf '%s\n' "$3" > "$1/.skeleton/project.json"
}

echo "harness-inputs"

# --- the manifest, every kind ------------------------------------------------
check "an owned directory prefix is an input" "input .skeleton/sync && input docs/pipeline.md"
check "an owned glob (.claude/rules/skeleton-*.md) is an input" \
    "input .claude/rules/skeleton-github.md"
check "a seeded file is an input" "input .maestro.yml && input .skeleton/project.json"
check "a merged file (.gitignore) is an input" "input .gitignore"
check "an owned file (docs/pipeline.md) is an input" "input docs/pipeline.md"
check "the output names the path repr-quoted and a reason" \
    "cls 'docs/pipeline.md'; [ \"\$out\" = \"\$(printf 'input\t%s\t%s' \"\$(printf '%s' \"\$out\" | cut -f2)\" \"'docs/pipeline.md'\")\" ] && [ -n \"\$(printf '%s' \"\$out\" | cut -f2)\" ]"

# A skeleton-only entry is never shipped, so in a project only the project's own file sits there.
SO="$TMP/so"; mkroot "$SO" $'skeleton-only x/\nowned y/' '{"version": 3}'
check "a skeleton-only entry is not an input, an owned one beside it still is" \
    "clsr \"\$SO\" '' -- x/a.txt && [ \$rc = 0 ] && [ -z \"\$out\" ] && clsr \"\$SO\" '' -- y/a.txt && [ \$rc = 1 ]"
check "list prints the owned manifest entry and no skeleton-only one" \
    "out=\$(python3 -I \"\$IN\" list --root \"\$SO\"); grep -q \$'^manifest\ty/\$' <<<\"\$out\" && ! grep -q \$'^manifest\tx/\$' <<<\"\$out\""
check "a malformed skeleton-only line (three fields) still exits 2" \
    "mkroot \"\$TMP/so3\" 'skeleton-only a b' '{\"version\": 3}'; clsr \"\$TMP/so3\" '' -- src/a.go; [ \$rc = 2 ]"
check "the decisions doc and its entries are not inputs against the real manifest" \
    "allowed docs/decisions.md && allowed docs/decisions/2026-01-01-x.md"
check "owned docs, the *.tf default and the default trees stay inputs" \
    "input docs/pipeline.md && input terraform/main.tf && input .skeleton/downstream-names && input .github/workflows/artifact-port.yml"

# --- case folding -----------------------------------------------------------
check "paths fold case: .GitHub/x, MAKEFILE, Docs/Pipeline.MD" \
    "input .GitHub/x && input MAKEFILE && input Docs/Pipeline.MD"

# --- fixed defaults ----------------------------------------------------------
check "root-only files: AGENTS.md is an input, docs/AGENTS.md is not" "input AGENTS.md && allowed docs/AGENTS.md"
check "CLAUDE.md, GEMINI.md, .maestro.yml and .gitmodules at the root are inputs" \
    "input CLAUDE.md && input GEMINI.md && input .maestro.yml && input .gitmodules"
check "a Makefile at any depth, any of its spellings, is an input" \
    "input a/b/Makefile && input x/GNUmakefile && input y/makefile"
check "a *.mk at any depth is an input" "input a/b/c.mk && input rules.mk"
check "a *.tf and a *.tf.json at any depth are inputs" \
    "input infra/x/main.tf && input x.tf.json && input a/b/c/d.tf && input a/b/c.tf.json"
check "a *.tofu and a *.tofu.json at any depth are inputs" \
    "input infra/terraform/envs/prod/main.tofu && input x.tofu.json && input a/b/c/d.tofu"
check "a lookalike of the OpenTofu suffix is not an input" "allowed src/x.tofux && allowed docs/tofu.md"
check "the .agents and .codex trees are inputs" "input .agents/skills/x/SKILL.md && input .codex/config.toml"
check "an entry named like a prefix with no slash (.github as a file) is an input" "input .github"
check "a lookalike basename is not an input (Makefile.md? no; Makefiles, x.tfx)" \
    "allowed docs/Makefiles && allowed src/x.tfx && allowed src/notmk"

check ".gitattributes at any depth, any case, is an input; a lookalike is not" \
    "input .gitattributes && input a/b/.gitattributes && input .GitAttributes && input src/.GITATTRIBUTES && allowed src/gitattributes && allowed src/.gitattributes.md && allowed src/x.gitattributes"
check "a root-level *.py is an input; a nested one and a lookalike are not" \
    "input json.py && input YAML.PY && input setup.py && allowed src/json.py && allowed tools/x.py && allowed src/pythonic && allowed py && allowed x.pyc"
check "a top-level package (<dir>/__init__.py, any case) is an input; a nested one and a lookalike are not" \
    "input json/__init__.py && input YAML/__INIT__.PY && input pkg/__init__.py && allowed src/pkg/__init__.py && allowed a/b/c/__init__.py && allowed json/__init__.pyc && allowed json/x__init__.py && allowed json/init.py && allowed __init__.pyx"
check "list names .gitattributes, the root *.py and */__init__.py" \
    "out=\$(python3 -I \"\$IN\" list --root \"\$BASE\"); grep -q \$'^default\t\\*\\*/.gitattributes\$' <<<\"\$out\" && grep -q \$'^default\t\\*.py\$' <<<\"\$out\" && grep -q \$'^default\t\\*/__init__.py\$' <<<\"\$out\""

# --- not inputs (must remain allowed) ---------------------------------------
check "application code and a guide are not inputs" "allowed src/app.go && allowed docs/guide.md && allowed README.md"

# --- paths that cannot be trusted --------------------------------------------
check "a path with a byte outside printable ASCII is an input" \
    "input 'caf'\$'\\303\\251'.txt && input \$'a\\tb' && input \$'a\\nb.txt'"
check "an empty path, an absolute path and a .. segment are inputs" "input '' && input /etc/x && input a/../b"
check "an empty or . segment, ./x and a trailing / are unnormalised, so inputs" \
    "input ./AGENTS.md && input ./.github/workflows/gate.yml && input AGENTS.md/ && input src//app.go && input src/./app.go && input src/ && input ./src/app.go && input ."
check "a normalised app path beside them stays allowed" "allowed src/app.go && allowed docs/guide.md"

# --- the exit codes and the multi-path output --------------------------------
check "one input among many: exit 1, one line per input only" \
    "cls src/a.go docs/pipeline.md src/b.go .github/x; [ \$rc = 1 ] && [ \$(printf '%s\n' \"\$out\" | wc -l) = 2 ]"
check "no paths at all: exit 2, never 0" \
    "out=\$(printf '' | python3 -I \"\$IN\" classify --root \"\$BASE\" 2>/dev/null); rc=\$?; [ \$rc = 2 ] && [ -z \"\$out\" ]"
check "a single empty path (a lone NUL) is an input, not an empty list" \
    "out=\$(printf '\\0' | python3 -I \"\$IN\" classify --root \"\$BASE\"); rc=\$?; [ \$rc = 1 ]"
check "a final path without a trailing NUL is still read" \
    "out=\$(printf 'src/a.go\0.github/x' | python3 -I \"\$IN\" classify --root \"\$BASE\"); rc=\$?; [ \$rc = 1 ]"

# --- extras --------------------------------------------------------------------
R="$TMP/root"
mkroot "$R" "owned owned-only/" '{"version": 3, "gate": {"harness_inputs": ["tools/**", "scripts/*.sh"]}}'
check "an owned-only manifest entry from --root is an input" "clsr \"\$R\" '' -- owned-only/x; [ \$rc = 1 ]"
check "gate.harness_inputs from project.json extend the list" \
    "clsr \"\$R\" '' -- tools/a/b.py; [ \$rc = 1 ] && clsr \"\$R\" '' -- scripts/x.sh; [ \$rc = 1 ] && clsr \"\$R\" '' -- scripts/a/x.sh; [ \$rc = 0 ]"
check "--extra extends the list in the same grammar" \
    "clsr \"\$R\" '--extra svc/*/cfg.json' -- svc/a/cfg.json; [ \$rc = 1 ] && clsr \"\$R\" '--extra svc/*/cfg.json' -- svc/a/b/cfg.json; [ \$rc = 0 ]"
check "a project.json without a gate block adds nothing" \
    "mkroot \"$TMP/r2\" 'owned x/' '{\"version\": 3}'; clsr \"$TMP/r2\" '' -- src/a.go; [ \$rc = 0 ]"
check "list names every pattern with its source" \
    "out=\$(python3 -I \"\$IN\" list --root \"\$R\" --extra 'k/*.x'); [ \$? = 0 ] && grep -q \$'^manifest\towned-only/\$' <<<\"\$out\" && grep -q \$'^project.json\ttools/\*\*\$' <<<\"\$out\" && grep -q \$'^extra\tk/\*.x\$' <<<\"\$out\" && grep -q \$'\t\.github/\$' <<<\"\$out\""

# --- fail closed: exit 2 ------------------------------------------------------
check "exit 2 when the manifest is missing" \
    "mkdir -p \"$TMP/r3/.skeleton\"; echo '{}' > \"$TMP/r3/.skeleton/project.json\"; clsr \"$TMP/r3\" '' -- src/a.go; [ \$rc = 2 ]"
check "exit 2 when the manifest holds a malformed line" \
    "mkroot \"$TMP/r4\" 'owned' '{}'; clsr \"$TMP/r4\" '' -- src/a.go; [ \$rc = 2 ]"
check "exit 2 on a bad --extra glob" "clsr \"\$R\" '--extra a?b' -- src/a.go; [ \$rc = 2 ]"
refused_extra() { clsr "$R" "--extra $1" -- config/a.cfg; [ "$rc" = 2 ]; }
for g in '**/*.cfg' '**' '*' '*/x' 'tools/' 'tools//run.sh' './tools/run.sh' '/tools/run.sh' 'tools/./x' 'tools/../x' 'a/**/**' 'a**' 'a/**b/c' '**/x.go' 'a/'; do
    check "--extra '$g' is refused (exit 2)" "refused_extra \"\$g\""
done
# A pattern is never expanded by the shell: from a directory holding app/ and a file, 'a**' must not become the valid glob 'app'.
mkdir -p "$TMP/cwd/app"; : > "$TMP/cwd/file"
check "--extra patterns are not expanded against the current directory (a** and * stay refused, exit 2)" \
    "(cd \"$TMP/cwd\" && clsr \"\$R\" '--extra a**' -- config/a.cfg && [ \$rc = 2 ] && clsr \"\$R\" '--extra *' -- config/a.cfg && [ \$rc = 2 ])"
check "a literal --extra still classifies from a directory holding app/ (config/*.cfg)" \
    "(cd \"$TMP/cwd\" && clsr \"\$R\" '--extra config/*.cfg' -- config/a.cfg && [ \$rc = 1 ])"
check "the same refusals apply to gate.harness_inputs values" \
    "for g in '**' '**/x' 'tools/' 'a//b' './a' 'a/**/**' '*.cfg'; do mkroot \"$TMP/rg\" 'owned x/' \"{\\\"gate\\\": {\\\"harness_inputs\\\": [\\\"\$g\\\"]}}\"; clsr \"$TMP/rg\" '' -- src/a.go; [ \$rc = 2 ] || exit 1; done"
check "allowed extras beside the refusals: a literal root, a folded pattern, a trailing **" \
    "clsr \"\$R\" '--extra tools/**/run.sh' -- tools/a/run.sh; [ \$rc = 1 ] && clsr \"\$R\" '--extra Tools/Run.SH' -- tools/run.sh; [ \$rc = 1 ] && clsr \"\$R\" '--extra tools/**' -- tools/x; [ \$rc = 1 ] && clsr \"\$R\" '--extra tools/**' -- other/run.sh; [ \$rc = 0 ]"
check "exit 2 on a bad gate.harness_inputs entry" \
    "mkroot \"$TMP/r5\" 'owned x/' '{\"gate\": {\"harness_inputs\": [\"a b\"]}}'; clsr \"$TMP/r5\" '' -- src/a.go; [ \$rc = 2 ]"
check "exit 2 when gate.harness_inputs is not a list of strings" \
    "mkroot \"$TMP/r6\" 'owned x/' '{\"gate\": {\"harness_inputs\": \"tools/**\"}}'; clsr \"$TMP/r6\" '' -- src/a.go; [ \$rc = 2 ] && mkroot \"$TMP/r7\" 'owned x/' '{\"gate\": {\"harness_inputs\": [1]}}'; clsr \"$TMP/r7\" '' -- src/a.go; [ \$rc = 2 ]"
check "exit 2 on a project.json that is not JSON, or missing" \
    "mkroot \"$TMP/r8\" 'owned x/' 'not json'; clsr \"$TMP/r8\" '' -- src/a.go; [ \$rc = 2 ] && rm \"$TMP/r8/.skeleton/project.json\"; clsr \"$TMP/r8\" '' -- src/a.go; [ \$rc = 2 ]"
check "exit 2 on an unknown subcommand and on a missing --root directory" \
    "python3 -I \"\$IN\" nope </dev/null >/dev/null 2>&1; [ \$? = 2 ] && clsr \"$TMP/nowhere\" '' -- a; [ \$rc = 2 ]"
check "a bad project.json never yields exit 0 even for an app path" "clsr \"$TMP/r4\" '' -- src/a.go; [ \$rc != 0 ]"

# --- mirror: the glob grammar equals SKIP_DECISION_SCRIPT's -------------------
# Only the glob-to-regex half of the script runs (everything before `changed=`), then each corpus path is
# matched against the one glob the way its loop does.
python3 -I - "$ROOT/.skeleton" > "$TMP/skip-prefix.sh" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from render_gate import SKIP_DECISION_SCRIPT
head = SKIP_DECISION_SCRIPT.split("\nchanged=", 1)[0]
sys.stdout.write(head + "\n")
PY
# Only globs _validate_skip_glob accepts are mirrored; the ones it refuses are held at exit 2 above.
GLOBS=('src/**' 'src/*.go' 'a/**/b' 'docs/*.md' 'a/*/c/*' 'lib-1/x_y.txt' 'a?b' 'é/x' '[ab]/x' 'a.b/c' 'src/a*')
CORPUS=(src/a.go src/a/b.go src x.go a/x.go /x.go /a/x.go a/b a/x/b a/x/y/b ab docs/g.md docs/a/g.md a b/c a/q/c/d a/q/c a/q/c/d/e lib-1/x_y.txt axb 'a b' a.b/c aXb a/b/c src/ docs/g.mdx)
mirror_glob() {
    local glob=$1 path want got root
    root="$TMP/mirror"; mkroot "$root" 'owned zz-never/' '{}'
    for path in "${CORPUS[@]}"; do
        want=$(SKELETON_SKIP_PATHS="$glob" CP="$path" bash -c '
            . "$0"
            if [ "${#regexes[@]}" -eq 0 ]; then echo unusable; elif [[ $CP =~ ${regexes[0]} ]]; then echo hit; else echo miss; fi' "$TMP/skip-prefix.sh" 2>/dev/null)
        # a path the classifier would call an input for its own reasons (empty, absolute, ..) is out of scope
        case $path in /* | '' | */ | *[![:print:]]*) continue ;; esac
        out=$(printf '%s\0' "$path" | python3 -I "$IN" classify --root "$root" --extra "$glob" 2>/dev/null); rc=$?
        case $want in
            unusable) got=unusable; [ "$rc" = 2 ] || { echo "    glob '$glob' path '$path': script unusable, classifier rc=$rc" >&2; return 1; } ;;
            hit) [ "$rc" = 1 ] || { echo "    glob '$glob' path '$path': script hit, classifier rc=$rc" >&2; return 1; } ;;
            miss) [ "$rc" = 0 ] || { echo "    glob '$glob' path '$path': script miss, classifier rc=$rc" >&2; return 1; } ;;
            *) echo "    glob '$glob': the extracted script gave '$want'" >&2; return 1 ;;
        esac
    done
}
for g in "${GLOBS[@]}"; do
    check "glob '$g' matches the way SKIP_DECISION_SCRIPT matches" "mirror_glob \"\$g\""
done

# --- mirror: the manifest semantics equal render_features.matches --------------
mirror_manifest() {
    local pattern=$1 path want root
    root="$TMP/mmirror"; mkroot "$root" "owned $pattern" '{}'
    for path in "${MCORPUS[@]}"; do
        want=$(python3 -I - "$ROOT/.skeleton" "$pattern" "$path" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from render_features import matches
print("hit" if matches(sys.argv[2], sys.argv[3]) else "miss")
PY
)
        case $path in */) continue ;; esac # a trailing / is unnormalised, an input for its own reason
        out=$(printf '%s\0' "$path" | python3 -I "$IN" classify --root "$root" 2>/dev/null); rc=$?
        if [ "$want" = hit ]; then [ "$rc" = 1 ] || { echo "    pattern '$pattern' path '$path': matches() hit, rc=$rc" >&2; return 1; }
        else [ "$rc" = 0 ] || { echo "    pattern '$pattern' path '$path': matches() miss, rc=$rc" >&2; return 1; }; fi
    done
}
MCORPUS=(zz/a zz/a/b zz zz/ zy/a x/y.md x/y.txt a/b/c/skeleton-x.md zz-skeleton-1.md zz-skeleton-.md q/zz-skeleton-1.md data/f1 data/f12 data/f.)
for p in 'zz/' 'zz' 'zz/*' 'zz/*.md' '*/y.md' 'zz-skeleton-*.md' '*skeleton-*.md' 'data/f?' 'data/f[0-9]' 'data/f*' 'zz/a'; do
    check "manifest pattern '$p' matches the way render_features.matches does" "mirror_manifest \"\$p\""
done

# --- audit: every path a HARNESS_SUITES entry names is an input ---------------
suite_paths() {
    python3 -I - "$ROOT/skeleton.mk" "$ROOT/.skeleton/harness-suites.mk" <<'PY'
import re, sys
# What make harness launches: the project check (skeleton.mk) and the skeleton's own suites (its suites file).
blocks = [
    re.search(r"^PROJECT_CHECK = \\\n(.*?)\n\n", open(sys.argv[1]).read(), re.S | re.M).group(1),
    re.search(r"^HARNESS_SUITES \+= \\\n(.*?)\n\n", open(sys.argv[2]).read(), re.S | re.M).group(1),
]
seen = []
for entry in re.findall(r'"((?:[^"\\]|\\.)*)"', "\n".join(blocks)):
    for word in entry.split():
        if "/" in word and word not in seen:
            seen.append(word)
print("\n".join(seen))
PY
}
check "HARNESS_SUITES yields paths to audit (the audit is not vacuous)" "[ \$(suite_paths | wc -l) -ge 40 ]"
audit_all() {
    local path bad=0
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        cls "$path"
        [ "$rc" = 1 ] || { echo "    HARNESS_SUITES names $path, not an input (rc=$rc)" >&2; bad=1; }
    done < <(suite_paths)
    return $bad
}
check "every path a HARNESS_SUITES entry names is a harness input" "audit_all"
# A path of a module the project left off is withheld (`features withheld`) and need not exist.
all_suites_exist() {
    local p withheld
    withheld=$(suite_paths | python3 -I "$ROOT/.skeleton/features" withheld --config "$ROOT/.skeleton/project.json") || return 1
    while IFS= read -r p; do
        grep -qxF -- "$p" <<<"$withheld" && continue
        [ -e "$ROOT/$p" ] || { echo "    missing $p" >&2; return 1; }
    done < <(suite_paths)
}
check "every path a HARNESS_SUITES entry names exists in this tree, bar a withheld module's" "all_suites_exist"
check "allowlist-reach --check scans every *.tf at any depth, and so does the classifier" \
    "grep -q 'deep_terraform_dirs' \"\$ROOT/.claude/bin/allowlist-reach\" && grep -q 'allowlist-reach --check' \"\$ROOT/skeleton.mk\" && input a/b/c/main.tf && input a/b/c/d/e/vars.tf.json"
check "a docs-check budget path (docs-check, AGENTS.md, CLAUDE.md) is an input" \
    "input .claude/bin/docs-check && input AGENTS.md && input CLAUDE.md"

echo "passed: $passed, failed: $failed"
[ "$failed" = 0 ]
