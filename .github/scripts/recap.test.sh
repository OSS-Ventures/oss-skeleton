#!/usr/bin/env bash
# Tests for .github/scripts/recap.py: the plain French recap's one validator, called directly as a module,
# and its command line. Every grammar rule has a refused case and an allowed one.
# Hermetic: no network, no gh. Run: bash .github/scripts/recap.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
RECAP=${RECAP:-$HERE/recap.py}
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT

# The validator's cases, one per line of output: `ok   <label>` or `FAIL <label>: <why>`.
python3 -I - "$RECAP" > "$TMP/cases" <<'PY'
import sys
from importlib.machinery import SourceFileLoader
sys.dont_write_bytecode = True
r = type(sys)("recap")
SourceFileLoader("recap", sys.argv[1]).exec_module(r)

PR = ("## Récap en français\n"
      "- **Ce que ça change** : la page affiche le total\n"
      "- **Pourquoi** : les clients le demandaient\n"
      "- **Comment le voir** : ouvrir la page panier\n"
      "- **À savoir** : rien\n")
ISSUE = ("## Récap en français\n"
         "- **Pourquoi** : le total manque\n"
         "- **Ce que ça fera** : afficher le total\n"
         "- **Comment on saura que c'est fait** : le test du panier passe\n"
         "- **À savoir** : rien\n")
EPIC = ISSUE + "- **Lots** :\n  - #11 — le calcul\n  - #12 — l'affichage\n"
DETAIL = "\n## Summary\n\nEnglish detail with `code`.\n"


def swap(body, old, new):
    assert old in body, old
    return body.replace(old, new, 1)


def case(label, body, profile, want, lots=()):
    """want: "ok", or a code every problem must carry."""
    verdict = r.validate(body, profile, lots)
    codes = {code for code, _m in verdict.problems}
    if want == "ok":
        good = not verdict.problems
    else:
        good = bool(verdict.problems) and codes == {want}
    print(("ok   %s" if good else "FAIL %s: %r") % ((label,) if good else (label, verdict)))


M = r.MALFORMED
case("a PR recap with the four labels in order, then English detail, is allowed", PR + DETAIL, "pr", "ok")
case("an issue recap with its four labels is allowed", ISSUE + DETAIL, "issue", "ok")
case("an epic recap with its Lots lines is allowed", EPIC + DETAIL, "epic", "ok", (11, 12))
case("the recap ends at the next level-2 heading, so a backtick after it is fine", PR + "## Notes\n`x`\n", "pr", "ok")

# The heading: first line, exactly.
case("a body with no recap and no French block is recap-missing", "## Summary\nx\n", "pr", r.MISSING)
case("an empty body is recap-missing", "", "issue", r.MISSING)
case("a blank line before the heading is refused", "\n" + PR, "pr", M)
case("the heading after other text is refused", "Intro\n\n" + PR, "pr", M)
case("a CRLF body is read as LF and allowed", PR.replace("\n", "\r\n"), "pr", "ok")

# The old format is retired: it has no recap, so it is recap-missing; quoting it is harmless.
OLD = "## 🇬🇧 English\n\nx\n\n## 🇫🇷 Français\n\ny\n"
case("an old-format body with a Français heading is recap-missing", OLD, "pr", r.MISSING)
case("…for an issue too", OLD, "issue", r.MISSING)
case("a recap that quotes the old heading in a code fence is allowed", PR + "\n## Notes\n```\n## 🇫🇷 Français\n```\n", "pr", "ok")
case("a Français heading after a broken recap is still the recap's own problem",
     swap(PR, "- **Pourquoi**", "- **Parce que**") + "\n## 🇫🇷 Français\n", "pr", M)

# Labels and order.
case("a PR recap with an issue's labels is refused", ISSUE, "pr", M)
case("an issue recap with a PR's labels is refused", PR, "issue", M)
case("two labels swapped are refused",
     swap(swap(PR, "**Pourquoi**", "**TMP**"), "**Comment le voir**", "**Pourquoi**").replace("**TMP**", "**Comment le voir**"), "pr", M)
case("a missing label is refused", swap(PR, "- **Pourquoi** : les clients le demandaient\n", ""), "pr", M)
case("an extra bullet is refused", PR + "- **Bonus** : x\n", "pr", M)
case("an epic without its Lots bullet is refused", ISSUE, "epic", M)

# The separator: one space or no-break space before the colon, one space after.
case("a no-break space U+00A0 before the colon is allowed", swap(PR, "**Pourquoi** :", "**Pourquoi**\u00a0:"), "pr", "ok")
case("a narrow no-break space U+202F before the colon is allowed", swap(PR, "**Pourquoi** :", "**Pourquoi**\u202f:"), "pr", "ok")
case("no space before the colon is refused", swap(PR, "**Pourquoi** :", "**Pourquoi**:"), "pr", M)
case("two spaces before the colon are refused", swap(PR, "**Pourquoi** :", "**Pourquoi**  :"), "pr", M)
case("no space after the colon is refused", swap(PR, "**Pourquoi** : les", "**Pourquoi** :les"), "pr", M)
case("two spaces after the colon are refused", swap(PR, "**Pourquoi** : les", "**Pourquoi** :  les"), "pr", M)
case("a label with no text is refused", swap(PR, "**À savoir** : rien", "**À savoir** :"), "pr", M)
case("the epic's Lots bullet may have no text after its colon", EPIC, "epic", "ok", (11, 12))
case("trailing spaces on a line are allowed", swap(PR, "rien\n", "rien   \n"), "pr", "ok")

# One physical line per bullet.
case("a continuation line under a bullet is refused", swap(PR, "le demandaient\n", "le demandaient\n  depuis longtemps\n"), "pr", M)
case("a prose line in the recap is refused", PR + "Une phrase.\n", "pr", M)
case("blank lines between bullets are allowed", swap(PR, "demandaient\n", "demandaient\n\n"), "pr", "ok")

# The budget: 4 to 8 non-blank lines, lot lines outside it.
case("a recap of four bullets and one snapshot is within the budget", PR + "*Instantané du 19/10*\n", "pr", "ok")
case("an epic with many lot lines is still within the budget",
     ISSUE + "- **Lots** :\n" + "".join("  - #%d — lot %d\n" % (n, n) for n in range(11, 31)), "epic", "ok", tuple(range(11, 31)))
case("an empty recap is refused", "## Récap en français\n\n## Summary\n", "pr", M)

# The snapshot: one, `*…*` only, last.
case("a snapshot as the last line is allowed", PR + "*instantané*\n", "pr", "ok")
case("a snapshot after an epic's Lots block is allowed", EPIC + "*instantané*\n", "epic", "ok", (11, 12))
case("a snapshot that is not last is refused", swap(PR, "- **À savoir**", "*instantané*\n- **À savoir**"), "pr", M)
case("a snapshot written _…_ is refused", PR + "_instantané_\n", "pr", M)
case("two snapshot lines are refused", PR + "*un*\n*deux*\n", "pr", M)
case("a lot line after the snapshot is refused", EPIC + "*instantané*\n  - #13 — tard\n", "epic", M, (11, 12))

# The fallback: a PR only, alone.
case("a PR fallback line with a reason is allowed",
     "## Récap en français\nRécap indisponible : le résumé a échoué\n\n## Summary\n", "pr", "ok")
case("…with a no-break space before its colon too",
     "## Récap en français\nRécap indisponible\u00a0: le résumé a échoué\n", "pr", "ok")
case("a fallback with no reason is refused", "## Récap en français\nRécap indisponible :\n", "pr", M)
case("a fallback with extra lines is refused",
     "## Récap en français\nRécap indisponible : raison\n- **Pourquoi** : x\n", "pr", M)
case("a fallback on an issue is refused", "## Récap en français\nRécap indisponible : raison\n", "issue", M)
case("a fallback on an epic is refused", "## Récap en français\nRécap indisponible : raison\n", "epic", M)

# Plain: no heading line, no backtick.
case("a backtick in the recap is refused", swap(PR, "le total", "le `total`"), "pr", M)
case("a level-3 heading inside the recap is refused", swap(PR, "- **À savoir**", "### Détail\n- **À savoir**"), "pr", M)
case("a path or a function name without backticks is allowed", swap(PR, "le total", "le total de src/cart.py:total()"), "pr", "ok")

# An epic's lot lines.
case("an epic whose Lots omits a lot its Tasks name is refused", EPIC, "epic", M, (11, 12, 13))
case("an epic whose Lots covers every named lot is allowed", EPIC, "epic", "ok", (12, 11))
case("an epic whose Lots names a lot its Tasks do not is refused", EPIC + "  - #99 — reste\n", "epic", M, (11, 12))
case("an epic whose Lots names a lot twice is refused", EPIC + "  - #11 — encore\n", "epic", M, (11, 12))
case("a lot line under another bullet is refused", swap(EPIC, "- **Lots** :\n", "- **Lots** :\n- **Autre** : x\n"), "epic", M, (11, 12))
case("a lot line on an issue is refused", ISSUE + "  - #11 — x\n", "issue", M)
case("the lots argument is ignored outside the epic profile", ISSUE, "issue", "ok", (11,))

# The API.
try:
    r.validate(PR, "doc")
    print("FAIL an unknown profile is refused: no error")
except ValueError:
    print("ok   an unknown profile is a ValueError")
v = r.validate("x", "pr")
print(("ok   %s" if v.problems[0][0] == "recap-missing" and not hasattr(v, "legacy") else "FAIL %s")
      % "the verdict carries problems as (code, message) and nothing else")
PY
PASS=$(grep -c '^ok' "$TMP/cases"); FAIL=$(grep -c '^FAIL' "$TMP/cases")
sed 's/^/  /' "$TMP/cases"
[ -s "$TMP/cases" ] || { echo "  FAIL the validator cases did not run"; FAIL=$((FAIL + 1)); }

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}
run() { OUT=$(python3 -I "$RECAP" "$@" 2>&1); RC=$?; }
eq() { [ "$1" = "$2" ]; }
has() { grep -q -- "$1" <<<"$OUT"; }

echo "recap: the command line"
printf '## Récap en français\n- **Pourquoi** : a\n- **Ce que ça fera** : b\n- **Comment on saura que c%sest fait** : c\n- **À savoir** : rien\n\n## Brief\n' "'" > "$TMP/lot.md"
run --profile issue "$TMP/lot.md"
check "a valid issue body exits 0" eq "$RC" 0
printf '## Brief\n' > "$TMP/bad.md"
run --profile issue "$TMP/lot.md" "$TMP/bad.md"
check "a body with no recap exits 1" eq "$RC" 1
check "…naming the file and the code" has "^recap: $TMP/bad.md: recap-missing: "
printf '## 🇬🇧 English\n\nx\n\n## 🇫🇷 Français\n\ny\n' > "$TMP/old.md"
run --profile pr "$TMP/old.md"
check "an old-format body exits 1 on the command line" eq "$RC" 1
check "…as recap-missing" has "^recap: $TMP/old.md: recap-missing: "
{ cat "$TMP/lot.md" | sed '/^## Brief/d'; printf -- '- **Lots** :\n  - #11 — un\n\n## Tasks\n- [ ] #11 un\n- [ ] #12 deux\n'; } > "$TMP/epic.md"
run --profile epic "$TMP/epic.md"
check "an epic is checked against the lots its own Tasks name" has "recap-malformed: .*#12"
check "…and exits 1" eq "$RC" 1
run --profile doc "$TMP/lot.md"
check "an unknown profile is a usage error, exit 2" eq "$RC" 2
run --profile pr "$TMP/nope.md"
check "an unreadable file is exit 2" eq "$RC" 2

echo "recap: the project's recap policy"
# A tree holding what recap.py reads: the script, the brief, the one overrides reader and its renderer.
POL=$TMP/pol
mkdir -p "$POL/.github/scripts" "$POL/.skeleton"
cp "$RECAP" "$POL/.github/scripts/recap.py"; cp "$HERE/../agent-issue-brief" "$POL/.github/agent-issue-brief"
cp "$HERE/../../.skeleton/render" "$POL/.skeleton/"; cp "$HERE"/../../.skeleton/render_*.py "$POL/.skeleton/"
polrun() { OUT=$(python3 -I "$POL/.github/scripts/recap.py" "$@" 2>"$TMP/pol.err"); RC=$?; ERR=$(cat "$TMP/pol.err"); }
printf '## Brief\n' > "$TMP/norecap.md"
polrun --profile issue "$TMP/norecap.md"
check "no project.json: a body with no recap is still recap-missing, with no warning (must remain refused)" \
    bash -c '[ "$1" = 1 ] && grep -q "recap-missing" <<<"$2" && ! grep -q "warning" <<<"$2"' _ "$RC" "$ERR"
printf '{"version": 3, "overrides": {"recap": "fr"}}\n' > "$POL/.skeleton/project.json"
polrun --profile issue "$TMP/norecap.md"
check "recap fr: a body with no recap is refused (must remain refused)" eq "$RC" 1
printf '{"version": 3, "overrides": {"recap": "off"}}\n' > "$POL/.skeleton/project.json"
polrun --profile issue "$TMP/norecap.md"
check "recap off: a body with no recap exits 0" eq "$RC" 0
check "...and stdout says nothing was checked" eq "$OUT" "recap: off in .skeleton/project.json, nothing checked"
polrun --profile issue "$TMP/old.md" "$TMP/norecap.md"
check "recap off: every file is skipped, a body in the old format too" eq "$RC" 0
polrun --profile pr "$TMP/nope.md"
check "recap off: a file that does not exist still exits 0, as nothing is read" eq "$RC" 0
polrun --profile doc "$TMP/norecap.md"
check "recap off: an unknown profile is still a usage error" eq "$RC" 2
printf '{"version": 3, "overrides": {"recap": "en"}}\n' > "$POL/.skeleton/project.json"
polrun --profile issue "$TMP/norecap.md"
check "an invalid recap value: the body is still refused" eq "$RC" 1
check "...with one recap-policy-invalid warning naming overrides.recap" \
    bash -c '[ "$(grep -c "^recap: warning recap-policy-invalid: " <<<"$1")" = 1 ] && grep -q "overrides.recap" <<<"$1" && grep -q "recap-missing" <<<"$1"' _ "$ERR"
check "...and the warning never names a temp path" bash -c '! grep "warning" <<<"$1" | grep -q "/var/folders\|/tmp/"' _ "$ERR"
printf '{"version": 3, "overrides": {"recap": "off"}}\n' > "$POL/.skeleton/project.json"
check "validate() stays pure: called directly on a tree with recap off, a body with no recap is still recap-missing" \
    eq "$(python3 -I -c 'import sys; from importlib.machinery import SourceFileLoader as L; sys.dont_write_bytecode=True; r=type(sys)("r"); L("r", sys.argv[1]).exec_module(r); print(r.validate("## Brief\n", "issue").problems[0][0])' "$POL/.github/scripts/recap.py")" "recap-missing"

echo "recap: the land skills carry the policy clause"
for f in "$HERE/../../.claude/skills/land/SKILL.md" "$HERE/../../.agents/skills/land/SKILL.md"; do
    check "${f#$HERE/../../} says the recap is owed wherever the project's AGENTS.md carries the recap rule" \
        grep -qF "owed wherever the project's AGENTS.md carries the recap rule" "$f"
done

echo "recap: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
