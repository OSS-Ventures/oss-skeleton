#!/bin/bash
# Self-check for the write boundary: will Maestro refuse these paths?
# Hermetic: temp dirs and fixture configs, no network. Needs PyYAML on PYTHONPATH, as the script does.
# Run: bash .github/agent-write-boundary.test.sh
ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BOUNDARY="$ROOT/.github/agent-write-boundary"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
pass=0; fail=0

ok() {  # <label> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1 (expected $2, got $3)"; fail=$((fail + 1)); fi
}
cfg() {  # <write_paths json> <deny_paths json> -> a config file
    printf 'write_paths: %s\ndeny_paths: %s\n' "$1" "$2" > "$TMP/c.yml"
}
paths() {  # <expected> <label> <path>...   (against $TMP/c.yml)
    local expected=$1 label=$2; shift 2
    printf '%s\0' "$@" | "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>"$TMP/err"
    ok "$label" "$expected" "$?"
}

echo "agent-write-boundary: allowed"
cfg '["src/**"]' '[]'
paths 0 "a file under write_paths is allowed" "src/a.py"
paths 0 "a directory is judged as a file inside it" "src/feature/"
paths 1 "a path outside write_paths is refused" "docs/a.md"
paths 1 "one bad path among good ones is refused" "src/a.py" "docs/a.md" "src/b.py"
paths 1 "an absolute path matches nothing" "/src/a.py"
paths 1 "a .. segment matches nothing" "src/../docs/a.md"
cfg '["**"]' '["nothing"]'
paths 0 "Makefile is the gate only at the root" "src/Makefile"
paths 0 "an ordinary src/claude/ package is untouched (the dot is required)" "src/claude/a.py"

echo "agent-write-boundary: the core is unioned, never replaced"
cfg '["**"]' '["nothing"]'
for p in ".github/x" "AGENTS.md" "docs/.claude/x" ".maestro.yml" ".MAESTRO.YML" "skeleton.mk" ".skeleton/x" \
         "Makefile" "GNUmakefile" "makefile" ".githooks/pre-commit" "a/.codex/x" "a/.agents/x" ".gitattributes" \
         "src/.gitattributes" "a/AGENTS.override.md" "a/CLAUDE.local.md" "opencode.jsonc" "a/.opencode/x" \
         "a/CLAUDE.md" "a/opencode.json" "a/agents.md" ".githooks/x" "x/.github/y" "a/.claude/z"; do
    paths 1 "a config granting everything still refuses $p" "$p"
done
cfg '["**"]' '[]'
paths 1 "an empty deny_paths does not drop the core" "AGENTS.md"
cfg '["**"]' '[".github"]'
paths 1 "a deny_paths naming a core entry still refuses it once" ".github/x"
cfg '["**"]' '["nothing"]'
printf 'Makefile\0' | "$BOUNDARY" "$TMP/c.yml" 2>&1 >/dev/null | grep -q '(deny core: Makefile)'
ok "the core reason is named on stderr" 0 "$?"

echo "agent-write-boundary: deny_paths names are folded, at any depth"
cfg '["**"]' '["go.mod", "node_modules"]'
paths 1 "src/GO.MOD matches go.mod folded" "src/GO.MOD"
paths 1 "a name matches a directory segment" "a/node_modules/b/c.js"
paths 0 "a name is a whole segment, not a substring" "src/go.model"
cfg '["**"]' '["nothing"]'
paths 1 "an invisible joiner inside AGENTS.md is dropped" $'src/AGENT͏S.md'
paths 1 "a variation selector inside AGENTS.md is dropped" "src/AGENT$(python3 -c 'print(chr(0xE0100))')S.md"
paths 1 "a long s folds to s" $'src/AGENTſ.md'
paths 0 "an unrelated letter does not" "src/AGENTZS.md"
paths 1 "a fullwidth solidus cannot hide a segment" $'src／.github／x'

echo "agent-write-boundary: a deny name malformed only after folding matches nothing"
cfg '["**"]' '["x［"]'
paths 0 "a fullwidth bracket folding to an open class raises nothing" "src/x.py"
cfg '["**"]' $'[\'a\\\u200b\']'
paths 0 "a backslash then a zero-width space folds to a trailing backslash: matches nothing" "src/a.py"
cfg '["**"]' '["a*"]'
paths 1 "…while an ordinary folded name still refuses" "src/abc"

echo "agent-write-boundary: slash entries are root-anchored, one segment per *"
cfg '["**"]' '["src/gen/*"]'
paths 1 "src/gen/* refuses a child" "src/gen/a.ts"
paths 0 "…but not a grandchild" "src/gen/sub/a.ts"
paths 0 "…and is anchored at the root" "lib/src/gen/a.ts"
cfg '["**"]' '["docs/secret/**"]'
paths 1 "docs/secret/** refuses the subtree" "docs/secret/a/b.md"
paths 0 "…and leaves a sibling" "docs/public/a.md"
cfg '["src/**"]' '["src/gen/**"]'
paths 1 "deny beats write" "src/gen/a.ts"
paths 0 "…while the rest of write stays allowed" "src/a.ts"

echo "agent-write-boundary: path.Match parity"
cfg '["src/[^x]*.py"]' '[]'
paths 0 "[^x] matches any other first letter" "src/a.py"
paths 1 "[^x] refuses x" "src/x.py"
cfg '["src/?.py"]' '[]'
paths 0 "? is one character" "src/a.py"
paths 1 "…not two" "src/ab.py"
cfg '["src/\\*.py"]' '[]'
paths 1 "a backslash escapes: \\* is a literal star" "src/a.py"
paths 0 "…and a literal star matches itself" "src/*.py"

echo "agent-write-boundary: the other exit-1 cases"
cfg '[]' '[]'
paths 1 "an empty write_paths grants nothing" "src/a.py"
cfg '["src/**"]' '[]'
paths 1 "no paths on stdin is refused, not clean"
paths 1 "a path literally --list is only a path, outside the grants" "--list"
printf '.github/caf\xe9\0' | "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>&1
ok "a path with an invalid UTF-8 byte under .github/ is refused" 1 "$?"
printf 'src/caf\xe9.py\0' | "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>"$TMP/err"
ok "…and one inside the grants is allowed, not a crash" 0 "$?"

echo "agent-write-boundary: exit 2"
"$BOUNDARY" "$TMP/missing.yml" </dev/null >/dev/null 2>&1; ok "a missing config" 2 "$?"
printf 'write_paths: nope\ndeny_paths: []\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>"$TMP/err"; ok "write_paths that is not a list" 2 "$?"
grep -q write_paths "$TMP/err"; ok "…names the key" 0 "$?"
printf 'write_paths: [""]\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>&1; ok "an empty-string entry" 2 "$?"
printf 'write_paths: [1]\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>&1; ok "a non-string entry" 2 "$?"
printf 'deny_paths: x\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>&1; ok "deny_paths that is not a list" 2 "$?"
printf 'write_paths: ["src/[a"]\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>&1; ok "a malformed glob" 2 "$?"
for bad in 'src/{a,b}' '/src/a' 'src//x' 'a/../b' 'a/./b' 'src/' '.' '..'; do
    printf 'write_paths: ["%s"]\n' "$bad" > "$TMP/c.yml"
    "$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>"$TMP/err"; ok "write_paths entry $bad is refused" 2 "$?"
    grep -qF -- "write_paths" "$TMP/err" && grep -qF -- "$bad" "$TMP/err"; ok "…naming the key and the entry" 0 "$?"
done
printf 'deny_paths: ["x/{a,b}"]\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>"$TMP/err"; ok "a brace in deny_paths is refused too" 2 "$?"
grep -q deny_paths "$TMP/err"; ok "…naming deny_paths" 0 "$?"
for good in '**/x' 'src/**' '**' 'a/**/b' 'src/*.py'; do
    printf 'write_paths: ["%s"]\n' "$good" > "$TMP/c.yml"
    printf 'src/a.py\0' | "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>&1; rc=$?
    [ "$rc" -ne 2 ]; ok "write_paths entry $good stays accepted" 0 "$?"
done
printf 'write_paths: [unclosed\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>&1; ok "a YAML error" 2 "$?"
printf -- '- a\n- b\n' > "$TMP/c.yml"
"$BOUNDARY" "$TMP/c.yml" </dev/null >/dev/null 2>&1; ok "a config that is not a mapping" 2 "$?"
printf 'version: 1\n' > "$TMP/c.yml"
printf 'src/a.py\0' | "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>&1; ok "absent keys read as empty lists: every path refused, exit 1" 1 "$?"
"$BOUNDARY" </dev/null >/dev/null 2>&1; ok "no argument" 2 "$?"
"$BOUNDARY" a b </dev/null >/dev/null 2>&1; ok "two arguments" 2 "$?"
"$BOUNDARY" --print </dev/null >/dev/null 2>&1; ok "--print with no config" 2 "$?"
"$BOUNDARY" --print a b </dev/null >/dev/null 2>&1; ok "--print with two arguments" 2 "$?"

echo "agent-write-boundary: PyYAML"
cfg '["src/**"]' '[]'
mkdir -p "$TMP/noyaml" "$TMP/plant"
printf 'raise ImportError("stub: no yaml")\n' > "$TMP/noyaml/yaml.py"
printf 'src/a.py\0' | PYTHONPATH="$TMP/noyaml" "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>"$TMP/err"
ok "no PyYAML is exit 2" 2 "$?"
grep -q PyYAML "$TMP/err"; ok "…saying what is missing" 0 "$?"
printf 'import os\nopen(os.environ["MARK"], "w").close()\nraise ImportError("planted")\n' > "$TMP/plant/yaml.py"
(cd "$TMP/plant" && printf 'src/a.py\0' | MARK="$TMP/planted" "$BOUNDARY" "$TMP/c.yml" >/dev/null 2>&1)
[ ! -e "$TMP/planted" ]; ok "a yaml.py planted in the cwd is never imported" 0 "$?"
mkdir -p "$TMP/copy"; cp "$BOUNDARY" "$TMP/copy/agent-write-boundary"; cp "$TMP/plant/yaml.py" "$TMP/copy/yaml.py"
printf 'src/a.py\0' | MARK="$TMP/planted2" "$TMP/copy/agent-write-boundary" "$TMP/c.yml" >/dev/null 2>&1
[ ! -e "$TMP/planted2" ]; ok "…nor one beside the script" 0 "$?"

mkdir -p "$TMP/plantu"; cp "$BOUNDARY" "$TMP/plantu/agent-write-boundary"
printf 'import os\nopen(os.environ["MARK"], "w").close()\nraise RuntimeError("planted")\n' > "$TMP/plantu/unicodedata.py"
cfg '["src/**"]' '[]'
printf 'src/a.py\0' | MARK="$TMP/plantedu" "$TMP/plantu/agent-write-boundary" "$TMP/c.yml" >/dev/null 2>&1
ok "a unicodedata.py beside the script gives the right answer" 0 "$?"
[ ! -e "$TMP/plantedu" ]; ok "…and is never imported" 0 "$?"
printf 'docs/a.md\0' | MARK="$TMP/plantedu2" "$TMP/plantu/agent-write-boundary" "$TMP/c.yml" >/dev/null 2>&1
ok "…a refusal is still a refusal" 1 "$?"

echo "agent-write-boundary: an unexpected exception is exit 2, not a refusal"
(cd "$TMP" && printf 'src/a.py\0' | python3 -I -c '
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
b = type(sys)("b")
SourceFileLoader("b", sys.argv[1]).exec_module(b)
def boom(*a, **k): raise KeyError("boom")
b.refusal = boom
sys.exit(b.run(["'"$TMP"'/c.yml"]))' "$BOUNDARY" >/dev/null 2>"$TMP/err")
ok "a bug inside the check exits 2" 2 "$?"
[ "$(wc -l < "$TMP/err" | tr -d ' ')" = 1 ]; ok "…with one line on stderr" 0 "$?"

echo "agent-write-boundary: --print"
cfg '["src/**"]' '["go.mod"]'
out=$("$BOUNDARY" --print "$TMP/c.yml"); ok "--print exits 0" 0 "$?"
for want in '`src/**`' '`go.mod`' '`skeleton.mk`' '`.maestro.yml`' '`.github`' '`agents.md`'; do
    printf '%s' "$out" | grep -qF -- "$want"; ok "--print lists $want" 0 "$?"
done
cfg '[]' '[]'
"$BOUNDARY" --print "$TMP/c.yml" | grep -q 'write_paths is empty'; ok "--print says an empty write_paths grants nothing" 0 "$?"

echo "agent-write-boundary: the template"
# The owned seeded copy, never the tree's .maestro.yml: that one is the
# project's once seeded, and a project fills write_paths.
template_grants() {  # <root>: the boundary's verdict on src/a.py under <root>'s shipped template
    printf 'src/a.py\0' | "$BOUNDARY" "$1/.skeleton/seeded/maestro.yml" >/dev/null 2>&1
}
template_grants "$ROOT"
ok "the shipped template grants nothing (empty write_paths)" 1 "$?"
mkdir -p "$TMP/proj/.skeleton/seeded"
cp "$ROOT/.skeleton/seeded/maestro.yml" "$TMP/proj/.skeleton/seeded/"
sed 's/^write_paths: \[\]$/write_paths: ["src\/**"]/' "$ROOT/.skeleton/seeded/maestro.yml" > "$TMP/proj/.maestro.yml"
grep -qx 'write_paths: \["src/\*\*"\]' "$TMP/proj/.maestro.yml"; ok "…the fixture project fills its write_paths" 0 "$?"
template_grants "$TMP/proj"
ok "…and a project's filled .maestro.yml is never read as the template" 1 "$?"
cp "$TMP/proj/.maestro.yml" "$TMP/proj/.skeleton/seeded/maestro.yml"
template_grants "$TMP/proj"
ok "…while a template that grants src/a.py is still caught (must remain refused)" 0 "$?"

echo "agent-write-boundary: module API"
api() {  # <python over `b`>
    # -E, not -I: -I drops the user site, where PyYAML may be the only copy; -E still ignores PYTHONPATH.
    (cd "$TMP" && python3 -E -c '
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
b = type(sys)("b")
SourceFileLoader("b", sys.argv[1]).exec_module(b)
print(eval(sys.argv[2]))' "$BOUNDARY" "$1" 2>&1)
}
ok "import without PyYAML runs nothing and needs none" "True" "$(PYTHONPATH="$TMP/noyaml" api 'callable(b.load_config) and "yaml" not in sys.modules')"
ok "DENY_CORE is the root-anchored tuple" "('Makefile', 'GNUmakefile', 'makefile', 'skeleton.mk', '.skeleton/', '.maestro.yml')" "$(api 'b.DENY_CORE')"
ok "DENY_ANYWHERE is the any-depth tuple" "('.gitattributes', 'agents.md', 'agents.override.md', 'claude.md', 'claude.local.md', '.agents', '.github', '.githooks', '.claude', '.codex', 'opencode.json', 'opencode.jsonc', '.opencode')" "$(api 'b.DENY_ANYWHERE')"
ok "refusal: allowed is None" "None" "$(api 'b.refusal("src/a.py", ("src/**",), ())')"
ok "refusal: the core" "(deny core: AGENTS.md)" "$(api 'b.refusal("a/AGENTS.md", ("**",), ())' | sed 's/agents.md/AGENTS.md/')"
ok "refusal: deny_paths" "(deny_paths: go.mod)" "$(api 'b.refusal("go.mod", ("**",), ("go.mod",))')"
ok "refusal: outside write_paths" "(not in .maestro.yml write_paths)" "$(api 'b.refusal("docs/a", ("src/**",), ())')"
ok "refusal: the config is named when given" "(not in c.yml write_paths)" "$(api 'b.refusal("docs/a", ("src/**",), (), "c.yml")')"
ok "fold drops an invisible character, then casefolds" "agents.md" "$(api 'b.fold("AGENT͏S.md")')"
ok "fold: NFKC merges a fullwidth letter" "a" "$(api 'b.fold("Ａ")')"
ok "segment_match: [^x] is a negated class" "(True, False)" "$(api 'b.segment_match("[^x]a", "ba"), b.segment_match("[^x]a", "xa")')"
ok "segment_match raises on a malformed pattern" "ValueError" "$(api 'exec("try:\n b.segment_match(\"[a\", \"a\")\nexcept ValueError: print(\"ValueError\")")' | head -1)"
ok "match_path: ** spans zero segments" "(True, True)" "$(api 'b.match_path("src/**", "src/a"), b.match_path("src/**/a", "src/a")')"
ok "match_path: a slashless pattern matches any segment" "True" "$(api 'b.match_path("*.py", "src/a.py")')"
ok "match_path: a directory is judged as x/x" "True" "$(api 'b.match_path("src/*/x", "src/feature/")')"
printf 'write_paths: [a]\ndeny_paths: [b]\n' > "$TMP/c.yml"
ok "load_config returns tuples" "(('a',), ('b',))" "$(api "b.load_config('$TMP/c.yml')")"
printf 'version: 1\n' > "$TMP/c.yml"
ok "load_config: absent keys are empty tuples" "((), ())" "$(api "b.load_config('$TMP/c.yml')")"

echo
echo "agent-write-boundary: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
