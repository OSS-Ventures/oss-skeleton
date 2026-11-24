#!/usr/bin/env bash
# Self-check for .claude/bin/instruction-sizes.py through .claude/bin/docs-check,
# on scratch trees: the script resolves its root from its own path, so a copy
# under <tmp>/.claude/bin/ (with the reader beside it) checks the fixtures
# beside it and nothing of this repository. Every check has a fixture that must
# FAIL (the size checks block by default) and one input that must stay silent;
# the warning mutant runs fixtures with INSTRUCTION_CHECKS_ENFORCE=0.
# Run: bash .claude/bin/instruction-sizes.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/docs-check"
SKEL="$(cd "$HERE/../.." && pwd)/.skeleton"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
tree() {  # <name> <script> <AGENTS.md text> <README.md text>
    mkdir -p "$TMP/$1/.claude/bin"
    cp "$2" "$TMP/$1/.claude/bin/docs-check"
    cp "$HERE/instruction-sizes.py" "$TMP/$1/.claude/bin/" 2>/dev/null || true
    cp "$HERE/docs-check-pointers" "$TMP/$1/.claude/bin/"
    printf '%s\n' "$3" > "$TMP/$1/AGENTS.md"
    printf '%s\n' "$4" > "$TMP/$1/README.md"
}
fill() {  # <name> <total bytes>: pad the fixture AGENTS.md to exactly that size
    local have; have=$(wc -c < "$TMP/$1/AGENTS.md" | tr -d ' ')
    python3 -c 'import sys; n=int(sys.argv[1]); sys.stdout.write(("x"*79+"\n")*(n//80)+"x"*(n%80))' $(($2 - have)) >> "$TMP/$1/AGENTS.md"
}
passes() { bash "$TMP/$1/.claude/bin/docs-check"; }
fails() { ! bash "$TMP/$1/.claude/bin/docs-check" > "$TMP/$1.out" 2>&1 && grep -qF -- "$2" "$TMP/$1.out"; }
# derog <name> <docs_check json, or empty>: the reader beside a project.json (the cap reader needs it).
derog() {
    mkdir -p "$TMP/$1/.skeleton"
    cp "$SKEL/render" "$SKEL"/render_*.py "$TMP/$1/.skeleton/"
    printf '{"version": 3, "toolchain": {"profiles": {"base": []}}%s}\n' "${2:+, \"docs_check\": $2}" > "$TMP/$1/.skeleton/project.json"
}

echo "docs-check instruction sizes (blocking by default; INSTRUCTION_CHECKS_ENFORCE=0 makes them warnings):"
check "the enforce constant ships at 1, so every size check is a FAIL" \
    grep -qx 'INSTRUCTION_CHECKS_ENFORCE=1' "$SCRIPT"
WARNMUT="$TMP/docs-check.warn"
sed 's/^INSTRUCTION_CHECKS_ENFORCE=1/INSTRUCTION_CHECKS_ENFORCE=0/' "$SCRIPT" > "$WARNMUT"
check "the warning mutant differs from the script (the constant was found)" bash -c "! cmp -s '$SCRIPT' '$WARNMUT'"
# mk <name> <relpath> <bytes> [char]: a file of exactly <bytes> characters, in short lines.
mk() {
    mkdir -p "$(dirname "$TMP/$1/$2")"
    python3 -c 'import sys; n=int(sys.argv[1]); c=sys.argv[2]; sys.stdout.write((c*399+"\n")*(n//400)+c*(n%400))' \
        "$3" "${4:-x}" > "$TMP/$1/$2"
}
cap() { derog "$1" ''; mkdir -p "$TMP/$1/.codex"; printf 'project_doc_max_bytes = %s\n%s' "$2" "${3:-}" > "$TMP/$1/.codex/config.toml"; }
# warns <name> <fragment>: fails (a size finding blocks), and a FAIL line holds the fragment.
warns() { ! bash "$TMP/$1/.claude/bin/docs-check" > "$TMP/$1.out" 2>&1 && grep -qF -- "$2" <(grep -E '^ *FAIL' "$TMP/$1.out"); }
# quiet <name> <fragment>: exits 0 (a reader crash is a FAIL line too) and no FAIL line holds the fragment;
# the fragment "FAIL" means no FAIL line at all.
quiet() { bash "$TMP/$1/.claude/bin/docs-check" > "$TMP/$1.out" 2>&1 && ! grep -qF -- "$2" <(grep -E '^ *FAIL' "$TMP/$1.out"); }
# quietfind <name> <fragment>: like quiet without the exit check, only for a fixture that carries a second intended finding.
quietfind() { bash "$TMP/$1/.claude/bin/docs-check" > "$TMP/$1.out" 2>&1; ! grep -qF -- "$2" <(grep -E '^ *FAIL' "$TMP/$1.out"); }
# warnonly <name> <fragment>: the same fixture under the warning mutant exits 0 and a WARN line holds the fragment.
warnonly() { cp "$WARNMUT" "$TMP/$1/.claude/bin/docs-check.warn"; bash "$TMP/$1/.claude/bin/docs-check.warn" > "$TMP/$1.wout" 2>&1 && grep -qF -- "$2" <(grep -E '^ *WARN' "$TMP/$1.wout"); }
# kid <name> <dir> <bytes>: <dir>/AGENTS.md plus the CLAUDE.md that imports it.
kid() { mk "$1" "$2/AGENTS.md" "$3"; printf '@AGENTS.md\n' > "$TMP/$1/$2/CLAUDE.md"; }

echo " chain (Codex's one budget along root -> directory):"
tree chainok "$SCRIPT" 'short' 'readme'; cap chainok 1000; kid chainok sub 994
check "a chain of exactly the cap is silent" quiet chainok "chain"
tree chainover "$SCRIPT" 'short' 'readme'; cap chainover 1000; kid chainover sub 995
check "…one byte over fails, naming the file that crosses, the cap and the bytes cut" warns chainover "chain sub/AGENTS.md"
check "…saying 1 byte is cut" warns chainover "1 byte"
check "…and with INSTRUCTION_CHECKS_ENFORCE=0 the same finding is a WARN that does not fail the check" warnonly chainover "chain sub/AGENTS.md"
tree chaindeep "$SCRIPT" 'short' 'readme'; cap chaindeep 1000; kid chaindeep a 500; kid chaindeep a/b 500
check "ancestors add up: root + a + a/b crosses at a/b/AGENTS.md" warns chaindeep "chain a/b/AGENTS.md"
check "…and a/AGENTS.md, still under the cap, is not named" quietfind chaindeep "chain a/AGENTS.md"
tree chainovr "$SCRIPT" 'short' 'readme'; cap chainovr 1000; kid chainovr sub 10; mk chainovr sub/AGENTS.override.md 2000
check "AGENTS.override.md wins its directory over AGENTS.md" warns chainovr "chain sub/AGENTS.override.md"
tree chainovrsmall "$SCRIPT" 'short' 'readme'; cap chainovrsmall 1000; kid chainovrsmall sub 5000; mk chainovrsmall sub/AGENTS.override.md 10
check "…and a small override hides a big AGENTS.md beside it (one file per directory)" quiet chainovrsmall "chain"
tree chainfb "$SCRIPT" 'short' 'readme'; cap chainfb 1000 $'project_doc_fallback_filenames = ["TEAM.md"]\n'; mk chainfb sub/TEAM.md 2000
check "a fallback filename from .codex/config.toml is read when the directory has no AGENTS file" warns chainfb "chain sub/TEAM.md"
tree chainnofb "$SCRIPT" 'short' 'readme'; cap chainnofb 1000; mk chainnofb sub/TEAM.md 2000
check "…and without that setting TEAM.md is not read (must remain allowed)" quiet chainnofb "chain"
tree chaindef "$SCRIPT" 'short' 'readme'; kid chaindef sub 32762
check "with no config the cap is 32768: root plus 32762 bytes is exactly the cap, silent" quiet chaindef "chain"
tree chaindef2 "$SCRIPT" 'short' 'readme'; kid chaindef2 sub 32763
check "…and one more byte fails" warns chaindef2 "chain sub/AGENTS.md"
tree chainskip "$SCRIPT" 'short' 'readme'; cap chainskip 1000
mk chainskip node_modules/p/AGENTS.md 5000; mk chainskip worktrees/w/AGENTS.md 5000;
check "node_modules and worktrees are not walked" quiet chainskip "FAIL"
tree chainign "$SCRIPT" 'short' 'readme'; cap chainign 1000; kid chainign gen 5000
git -C "$TMP/chainign" init -q; printf 'gen/\n' > "$TMP/chainign/.gitignore"
check "a git-ignored directory is not walked" quiet chainign "chain"

echo " on-demand files (path rules, nested CLAUDE.md and AGENTS.md, with @imports):"
tree odok "$SCRIPT" 'short' 'readme'; mk odok .claude/rules/big.md 40000
check "a rules file of exactly 40000 characters is silent" quiet odok "characters"
tree odover "$SCRIPT" 'short' 'readme'; mk odover .claude/rules/big.md 40001
check "…one character over fails, naming the file, the measure and the limit" warns odover "on-demand .claude/rules/big.md: 40001 characters, limit 40000"
tree odchars "$SCRIPT" 'short' 'readme'; mk odchars .claude/rules/wide.md 40000 é
check "characters, not bytes: 40000 two-byte characters are silent" quiet odchars "characters"
tree odlines "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/odlines/.claude/rules"
python3 -c 'import sys; sys.stdout.write("a\n"*200)' > "$TMP/odlines/.claude/rules/l.md"
check "a rules file of exactly 200 lines is silent" quiet odlines "on-demand"
python3 -c 'import sys; sys.stdout.write("a\n"*201)' > "$TMP/odlines/.claude/rules/l.md"
check "…201 lines fails, naming the limit" warns odlines "on-demand .claude/rules/l.md: 201 lines, limit 200"
tree odimp "$SCRIPT" 'short' 'readme'; mk odimp .claude/rules/extra.md 30000; mk odimp .claude/rules/main.md 9000
printf '\n@extra.md\n' >> "$TMP/odimp/.claude/rules/main.md"; python3 -c 'print("y"*1100)' >> "$TMP/odimp/.claude/rules/main.md"
check "an @import is expanded: 9000 + 30000 + 1100 characters crosses 40000" warns odimp "on-demand .claude/rules/main.md"
tree odimpok "$SCRIPT" 'short' 'readme'; mk odimpok .claude/rules/extra.md 30000; printf '@extra.md\n' > "$TMP/odimpok/.claude/rules/main.md"
check "…while the same import under the limit is silent" quiet odimpok "characters"
tree odcode "$SCRIPT" 'short' 'readme'; mk odcode .claude/rules/extra.md 30000; mk odcode .claude/rules/main.md 20000
printf '`@extra.md`\n```\n@extra.md\n```\nmail a@extra.md\n' >> "$TMP/odcode/.claude/rules/main.md"
check "an @path in a code span, a fence or an address is not an import" quiet odcode "characters"
# Five files, f0 importing f1 ... f4 importing f5: Claude follows four hops, so f5 is not counted.
tree odhop "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/odhop/.claude/rules"
for i in 0 1 2 3 4; do printf 'file%s\n@f%s.md\n' "$i" "$((i + 1))" > "$TMP/odhop/.claude/rules/f$i.md"; done
printf 'file5 file5 file5 file5 file5\n' > "$TMP/odhop/.claude/rules/f5.md";
check "imports follow four hops: f0's measure ends at f4 (--report shows the characters)" \
    bash -c "bash '$TMP/odhop/.claude/bin/docs-check' --report | grep -E '^ *.claude/rules/f0.md +$(python3 -c 'print(sum(len("file%d\n@f%d.md\n" % (i, i + 1)) for i in range(5)))') '"
tree odnest "$SCRIPT" 'short' 'readme'; kid odnest sub 100; mk odnest sub/CLAUDE.md 40001; printf '@AGENTS.md\n' >> "$TMP/odnest/sub/CLAUDE.md"
check "a nested CLAUDE.md over the limit fails" warns odnest "on-demand sub/CLAUDE.md"
tree odnesta "$SCRIPT" 'short' 'readme'; kid odnesta sub 40001
check "a nested AGENTS.md over the limit fails" warns odnesta "on-demand sub/AGENTS.md"

echo " nested AGENTS.md reaches Claude only through a CLAUDE.md that imports it:"
tree nimp "$SCRIPT" 'short' 'readme'; mk nimp sub/AGENTS.md 100
check "a nested AGENTS.md with no sibling CLAUDE.md fails" warns nimp "nested sub/AGENTS.md"
tree nimpok "$SCRIPT" 'short' 'readme'; kid nimpok sub 100
check "…and is silent beside a CLAUDE.md holding the line @AGENTS.md (must remain allowed)" quiet nimpok "nested"
tree nimpno "$SCRIPT" 'short' 'readme'; mk nimpno sub/AGENTS.md 100; printf '# sub rules\nsee @AGENTS.md here\n' > "$TMP/nimpno/sub/CLAUDE.md"
check "a sibling CLAUDE.md mentioning @AGENTS.md mid-line imports it, as expand() reads it: silent" quiet nimpno "nested"
tree nimplack "$SCRIPT" 'short' 'readme'; mk nimplack sub/AGENTS.md 100; printf '# sub rules\nnothing imported, and mail a@AGENTS.md\n' > "$TMP/nimplack/sub/CLAUDE.md"
check "a sibling CLAUDE.md that truly lacks the import still fails" warns nimplack "nested sub/AGENTS.md"
tree nimpdot "$SCRIPT" 'short' 'readme'; mk nimpdot sub/AGENTS.md 100; printf '@./AGENTS.md\n' > "$TMP/nimpdot/sub/CLAUDE.md"
check "@./AGENTS.md is the same import: silent" quiet nimpdot "nested"
tree nimplnk "$SCRIPT" 'short' 'readme'; mk nimplnk sub/AGENTS.md 100; ln -s AGENTS.md "$TMP/nimplnk/sub/CLAUDE.md"
check "a CLAUDE.md symlinked to AGENTS.md counts as importing it: silent" quiet nimplnk "nested"
tree nimptwo "$SCRIPT" 'short' 'readme'; mk nimptwo sub/AGENTS.md 100; printf '@rules.md\n' > "$TMP/nimptwo/sub/CLAUDE.md"; printf '@AGENTS.md\n' > "$TMP/nimptwo/sub/rules.md"
check "an import through another imported file counts too: silent" quiet nimptwo "nested"
tree nimpcx "$SCRIPT" 'short' 'readme'; mk nimpcx .codex/AGENTS.md 100; mk nimpcx .claude/AGENTS.md 100
check ".codex/AGENTS.md and .claude/ locations are exempt" quiet nimpcx "nested"
check "…and --report lists them as exempt" \
    bash -c "bash '$TMP/nimpcx/.claude/bin/docs-check' --report | grep -F 'exempt' | grep -qF '.codex/AGENTS.md'"

echo " the default blocks, the override warns:"
tree enfover "$SCRIPT" 'short' 'readme'; cap enfover 1000; kid enfover sub 995
check "by default, a chain one byte over the cap fails" fails enfover "FAIL chain sub/AGENTS.md"
tree enfok "$SCRIPT" 'short' 'readme'; cap enfok 1000; kid enfok sub 994
check "…and a chain of exactly the cap passes (must remain allowed)" passes enfok
tree enfod "$SCRIPT" 'short' 'readme'; mk enfod .claude/rules/big.md 40001
check "by default, an on-demand file over the limit fails" fails enfod "FAIL on-demand .claude/rules/big.md"
check "…and under INSTRUCTION_CHECKS_ENFORCE=0 it is a WARN, exit 0" warnonly enfod "on-demand .claude/rules/big.md"
tree enfn "$SCRIPT" 'short' 'readme'; mk enfn sub/AGENTS.md 100
check "by default, a nested AGENTS.md nobody imports fails" fails enfn "FAIL nested sub/AGENTS.md"
tree enfn2 "$SCRIPT" 'short' 'readme'; kid enfn2 sub 100
check "…and an imported one passes (must remain allowed)" passes enfn2

echo " --report and --instructions:"
tree rep "$SCRIPT" $'# T\n\npreamble\n\n## Small\n\nab\n\n## Big section\n\nxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\n' 'readme'
check "--report lists the root AGENTS.md's H2 sections by bytes, largest first" \
    bash -c "bash '$TMP/rep/.claude/bin/docs-check' --report | grep -E 'Big section|Small' | head -2 | tr '\n' ' ' | grep -q 'Big section.*Small'"
check "--report prints the chain table, the on-demand table and the nearest-to-limit file" \
    bash -c "o=\$(bash '$TMP/rep/.claude/bin/docs-check' --report); grep -qi 'chain' <<<\"\$o\" && grep -qi 'on-demand' <<<\"\$o\" && grep -qi 'nearest' <<<\"\$o\""
tree repfail "$SCRIPT" 'short' $'See § Nowhere.'; fill repfail 10769
check "--report exits 0 even where a hard budget and a pointer fail, and runs no other check" \
    bash -c "o=\$(bash '$TMP/repfail/.claude/bin/docs-check' --report); [ \$? -eq 0 ] && ! grep -q 'FAIL\|dangling' <<<\"\$o\""
tree insp "$SCRIPT" 'short' $'See § Nowhere.'; cap insp 1000; kid insp sub 995
check "--instructions runs the size checks: the chain warning shows" \
    bash -c "bash '$TMP/insp/.claude/bin/docs-check' --instructions | grep -E '^ *FAIL' | grep -qF 'chain sub/AGENTS.md'"
tree inspd "$SCRIPT" 'short' $'See § Nowhere.'
check "--instructions runs nothing else: a dangling pointer is not reported (exit 0)" \
    bash -c "o=\$(bash '$TMP/inspd/.claude/bin/docs-check' --instructions); [ \$? -eq 0 ] && ! grep -q dangling <<<\"\$o\""
check "…while the plain run still fails on that pointer" fails insp "dangling pointer: § Nowhere"
tree inspfail "$SCRIPT" 'short' 'readme'; fill inspfail 10769
check "--instructions keeps the hard budgets: OUTSIDE_MAX still fails (exit 1)" \
    bash -c "o=\$(bash '$TMP/inspfail/.claude/bin/docs-check' --instructions); [ \$? -eq 1 ] && grep -qF 'over the OUTSIDE_MAX budget of 10768' <<<\"\$o\""
tree inspok "$SCRIPT" 'short' 'readme'
check "…and a passing tree exits 0 under --instructions (must remain allowed)" \
    bash -c "bash '$TMP/inspok/.claude/bin/docs-check' --instructions >/dev/null"


echo " tracked vendored trees are skipped like the walk skips them:"
tree vend "$SCRIPT" 'short' 'readme'; git -C "$TMP/vend" init -q; mk vend vendor/x/AGENTS.md 100; mk vend a/vendor/y/AGENTS.md 100; git -C "$TMP/vend" add .
check "a tracked vendor/x/AGENTS.md and a/vendor/y/AGENTS.md produce no finding" quiet vend "FAIL"
tree vend2 "$SCRIPT" 'short' 'readme'; git -C "$TMP/vend2" init -q; mk vend2 vendor/x/AGENTS.md 100; mk vend2 sub/AGENTS.md 100; git -C "$TMP/vend2" add .
check "…while a tracked sub/AGENTS.md beside them still fails (must remain flagged)" fails vend2 "FAIL nested sub/AGENTS.md"
check "…and the vendored one is not named" quietfind vend2 "vendor/x"

echo " skip lists: third-party names at any depth, build outputs only at the root, never under .claude/ or .codex/:"
tree skp "$SCRIPT" 'short' 'readme'; git -C "$TMP/skp" init -q
for d in build dist target a/node_modules/p a/.venv/p a/vendor/y; do mk skp "$d/AGENTS.md" 50000; done; git -C "$TMP/skp" add .
check "a top-level build/, dist/, target/ and node_modules, .venv, vendor at depth, each holding a file that would FAIL, are skipped" quiet skp "FAIL"
tree skpt "$SCRIPT" 'short' 'readme'; git -C "$TMP/skpt" init -q; mk skpt tools/build/AGENTS.md 50000; git -C "$TMP/skpt" add .
check "a tracked tools/build/AGENTS.md is still flagged (must remain flagged)" fails skpt "tools/build/AGENTS.md"
tree skpr "$SCRIPT" 'short' 'readme'; git -C "$TMP/skpr" init -q; mk skpr .claude/rules/build/ci.md 50000; git -C "$TMP/skpr" add .
check "a .claude/rules/build/ci.md is still flagged" fails skpr "on-demand .claude/rules/build/ci.md"
tree skpv "$SCRIPT" 'short' 'readme'; git -C "$TMP/skpv" init -q; mk skpv .claude/rules/vendor/x.md 50000; git -C "$TMP/skpv" add .
check "a .claude/rules/vendor/x.md is still flagged: nothing is skipped under .claude/" fails skpv "on-demand .claude/rules/vendor/x.md"
tree skpg "$SCRIPT" 'short' 'readme'; git -C "$TMP/skpg" init -q; mk skpg src/target/CLAUDE.md 50000; git -C "$TMP/skpg" add .
check "a src/target/CLAUDE.md is still flagged" fails skpg "src/target/CLAUDE.md"
tree skpw "$SCRIPT" 'short' 'readme'; mk skpw tools/build/AGENTS.md 50000; mk skpw build/AGENTS.md 50000
check "outside git the walk agrees: tools/build flagged" fails skpw "tools/build/AGENTS.md"
check "…and the top-level build/ is skipped" quietfind skpw "nested build/AGENTS.md"

echo " review round: unreadable files, root row, hidden dirs, TOML, exempt files, cap values:"
tree dang "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/dang/sub"; ln -s missing.md "$TMP/dang/sub/AGENTS.md"
check "a dangling AGENTS.md symlink fails, naming it" warns dang "sub/AGENTS.md"
check "…and no traceback reaches the output" bash -c "! grep -q Traceback '$TMP/dang.out'"
tree dangok "$SCRIPT" 'short' 'readme'; kid dangok sub 100
check "…while a readable one beside the same layout stays silent (must remain allowed)" quiet dangok "unreadable"
tree dangenf "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/dangenf/sub"; ln -s missing.md "$TMP/dangenf/sub/AGENTS.md"
check "…and the unreadable-file finding is a FAIL line" fails dangenf "FAIL unreadable sub/AGENTS.md"
tree rootcross "$SCRIPT" 'short' 'readme'; cap rootcross 4
check "the root AGENTS.md crossing the cap itself fails (project_doc_max_bytes below its size)" warns rootcross "chain AGENTS.md"
tree rootat "$SCRIPT" 'short' 'readme'; cap rootat 6
check "…and a root exactly at the cap is silent (must remain allowed)" quiet rootat "chain"
tree rootovr "$SCRIPT" 'short' 'readme'; cap rootovr 1000; mk rootovr AGENTS.override.md 2000
check "a root AGENTS.override.md over the cap fails" warns rootovr "chain AGENTS.override.md"
tree hid "$SCRIPT" 'short' 'readme'; cap hid 1000; kid hid .github/sub 995
check "a hidden directory other than .git, .claude and .codex is scanned" warns hid "chain .github/sub/AGENTS.md"
tree hidgit "$SCRIPT" 'short' 'readme'; cap hidgit 1000; git -C "$TMP/hidgit" init -q; mk hidgit .git/x/AGENTS.md 5000
check "…but .git is not" quiet hidgit "FAIL"
tree tomlcom "$SCRIPT" 'short' 'readme'; cap tomlcom 1000 $'project_doc_fallback_filenames = [\n  # a comment with a ] in it\n  "TEAM.md",\n]\n'; mk tomlcom sub/TEAM.md 2000
check "a fallback array spread over lines with a comment is read (tomllib)" warns tomlcom "chain sub/TEAM.md"
tree tomlfb "$SCRIPT" 'short' 'readme'; cap tomlfb 1000 $'project_doc_fallback_filenames = ["A.md", # first ]\n  "TEAM.md"]\n# project_doc_fallback_filenames = ["OTHER.md"]\n'; mk tomlfb sub/TEAM.md 2000; mk tomlfb sub/OTHER.md 2000
check "a comment holding ] inside the array does not end it: TEAM.md is a fallback name" warns tomlfb "chain sub/TEAM.md"
check "…and a commented-out setting is ignored" quietfind tomlfb "OTHER.md"
tree tomltab "$SCRIPT" 'short' 'readme'; cap tomltab 1000 $'[profiles.x] # my profile\nproject_doc_fallback_filenames = ["TEAM.md"]\n'; mk tomltab sub/TEAM.md 2000
check "a key under a table header with a trailing comment is not top-level: TEAM.md is not read" quiet tomltab "chain"
tree exempt "$SCRIPT" 'short' 'readme'; mk exempt .codex/AGENTS.md 50000; mk exempt .claude/AGENTS.md 50000
check "exempt files (.codex/AGENTS.md, .claude/AGENTS.md) take no on-demand warning" quiet exempt "on-demand"
tree join "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/join/.claude/rules"
printf 'a\n@x.md' > "$TMP/join/.claude/rules/main.md"; python3 -c 'import sys; sys.stdout.write("b\n"*198)' > "$TMP/join/.claude/rules/x.md"
check "an import's lines are added: 2 + 198 = 200 lines is silent" quiet join "lines"
python3 -c 'import sys; sys.stdout.write("b\n"*199)' > "$TMP/join/.claude/rules/x.md"
check "…and 2 + 199 = 201 lines fails, although the importing file has no final newline" warns join "on-demand .claude/rules/main.md: 201 lines"
tree cyc "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/cyc/.claude/rules"; printf '@b.md\n' > "$TMP/cyc/.claude/rules/a.md"; printf '@a.md\n' > "$TMP/cyc/.claude/rules/b.md"
check "an import cycle ends (no hang, no warning)" bash -c "bash '$TMP/cyc/.claude/bin/docs-check' --report | grep -q 'rules/a.md'"
tree capzero "$SCRIPT" 'short' 'readme'; cap capzero 0
check "--report honours a cap of 0 through the shared reader" bash -c "bash '$TMP/capzero/.claude/bin/docs-check' --report | grep -qF '(Codex reads 0)'"
tree cap19 "$SCRIPT" 'short' 'readme'; cap cap19 9223372036854775807
check "…and a 19-digit cap" bash -c "bash '$TMP/cap19/.claude/bin/docs-check' --report | grep -qF '(Codex reads 9223372036854775807)'"
tree capbad "$SCRIPT" 'short' 'readme'; cap capbad 9223372036854775808
check "…while an invalid cap falls back to Codex's default (must remain allowed)" bash -c "bash '$TMP/capbad/.claude/bin/docs-check' --report | grep -qF '(Codex reads 32768)'"
tree gitfail "$SCRIPT" 'short' 'readme'; kid gitfail sub 100; git -C "$TMP/gitfail" init -q; printf 'garbage' > "$TMP/gitfail/.git/HEAD"
check "a git that cannot list the files fails, saying the walk stands in" warns gitfail "git ls-files failed"
tree emb "$SCRIPT" 'short' 'readme'; git -C "$TMP/emb" init -q; kid emb inner 100; git -C "$TMP/emb/inner" init -q; python3 -c 'print("c\n"*300, end="")' > "$TMP/emb/inner/CLAUDE.md"
check "an embedded repo is no reason to warn, and its files are not this project's: silent" quiet emb "FAIL"
tree ign "$SCRIPT" 'short' 'readme'; git -C "$TMP/ign" init -q; printf '.venv/\n' > "$TMP/ign/.gitignore"
mkdir -p "$TMP/ign/.venv/pkg"; python3 -c 'print("c\n"*300, end="")' > "$TMP/ign/.venv/pkg/CLAUDE.md"
check "a git-ignored .venv holding a 300-line CLAUDE.md is silent" quiet ign "FAIL"
tree trk "$SCRIPT" 'short' 'readme'; git -C "$TMP/trk" init -q; mkdir -p "$TMP/trk/sub"; python3 -c 'print("c\n"*300, end="")' > "$TMP/trk/sub/CLAUDE.md"; git -C "$TMP/trk" add sub/CLAUDE.md
check "…while a tracked oversized CLAUDE.md still fails" warns trk "on-demand sub/CLAUDE.md: 300 lines"
tree nogit "$SCRIPT" 'short' 'readme'; kid nogit sub 100; git -C "$TMP/nogit" init -q
check "with no git on PATH the reader warns and does not crash (exit 0, no traceback)" \
    bash -c "o=\$(cd / && PATH=/nonexistent $(command -v python3) -I '$TMP/nogit/.claude/bin/instruction-sizes.py' '$TMP/nogit' warn 32768 2>&1); [ \$? -eq 0 ] && grep -q 'git' <<<\"\$o\" && ! grep -q Traceback <<<\"\$o\""
tree walkerr "$SCRIPT" 'short' 'readme'; mkdir -p "$TMP/walkerr/locked"; chmod 000 "$TMP/walkerr/locked"
check "a directory the walk cannot read fails (no git here) and does not crash" warns walkerr "locked"
chmod 755 "$TMP/walkerr/locked"
check "run with no argument it prints a usage line and exits 2, no traceback" \
    bash -c "o=\$(python3 -I '$HERE/instruction-sizes.py' 2>&1); [ \$? -eq 2 ] && grep -q usage <<<\"\$o\" && ! grep -q Traceback <<<\"\$o\""

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
