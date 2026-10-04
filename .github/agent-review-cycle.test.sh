#!/usr/bin/env bash
# Self-check for .github/agent-review-cycle: whether a further review cycle is
# owed, from the delta and the declared findings, never from the referee's
# word. No network: git runs on a scratch repository.
# Run: bash .github/agent-review-cycle.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/agent-review-cycle"
# The pinned cases read a copy of the shipped map: the project's own
# .github/agent-review-classes is seeded, and tuning it must not turn this
# owned suite red. The live map is checked for parsing alone, below.
CLASSES="$HERE/agent-review-cycle.classes"
LIVE="$HERE/agent-review-classes"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0

check() {  # <label> <command...>
    local label=$1; shift
    if "$@" >/dev/null 2>&1; then echo "  ok   $label"; PASS=$((PASS + 1))
    else echo "  FAIL $label"; FAIL=$((FAIL + 1)); fi
}

# --- the base ------------------------------------------------------------------
REPO="$TMP/repo"
mkdir -p "$REPO/src/generated" "$REPO/pkg/testdata" "$REPO/docs"
git -C "$REPO" init -q
printf 'package x\n' > "$REPO/src/app.go"
printf 'package x\n\nfunc TestA() {}\n' > "$REPO/src/app_test.go"
printf '{"a": 1}\n{"b": 2}\n' > "$REPO/pkg/testdata/f.json"
printf '# Doc\n' > "$REPO/docs/a.md"
printf 'CLIENT = 1\n' > "$REPO/src/generated/client.py"
printf 'project = "x"\n' > "$REPO/docs/conf.py"
git -C "$REPO" add -A
git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm base
BASE=$(git -C "$REPO" rev-parse HEAD)

# mkpatch <out> <shell snippet run in the repo>: the cumulative diff the
# snippet's edits make against the base, the tree restored after.
mkpatch() {
    (cd "$REPO" && eval "$2" && git add -A && git diff --cached --binary "$BASE" > "$1"
     git reset -q --hard "$BASE" && git clean -fdq)
}
: > "$TMP/empty.patch"
mkpatch "$TMP/impl.patch"    'printf "package x\n// impl\n" > src/app.go'
mkpatch "$TMP/prod.patch"    'printf "package x\n// impl\n// fix\n" > src/app.go'
mkpatch "$TMP/newtest.patch" 'printf "package x\n// impl\n" > src/app.go; printf "package x\n" > src/new_test.go'
mkpatch "$TMP/edittest.patch" 'printf "package x\n// impl\n" > src/app.go; printf "package x\n\nfunc TestA() { x() }\n" > src/app_test.go'
mkpatch "$TMP/addtest.patch" 'printf "package x\n// impl\n" > src/app.go; printf "\nfunc TestB() {}\n" >> src/app_test.go'
mkpatch "$TMP/delfix.patch"  'printf "package x\n// impl\n" > src/app.go; printf "{\"a\": 1}\n" > pkg/testdata/f.json'
mkpatch "$TMP/rmfix.patch"   'printf "package x\n// impl\n" > src/app.go; rm pkg/testdata/f.json'
mkpatch "$TMP/docs.patch"    'printf "package x\n// impl\n" > src/app.go; printf "# Doc\nMore.\n" > docs/a.md'
mkpatch "$TMP/modetest.patch" 'printf "package x\n// impl\n" > src/app.go; chmod +x src/app_test.go'
mkpatch "$TMP/binfix.patch"  'printf "package x\n// impl\n" > src/app.go; printf "\000\001\002" > pkg/testdata/f.json'
mkpatch "$TMP/unmatched.patch" 'printf "package x\n// impl\n" > src/app.go; printf "x\n" > weird.unknownext'
mkpatch "$TMP/conftest.patch" 'printf "package x\n// impl\n" > src/app.go; mkdir -p tests; printf "def pytest_collection_modifyitems(items):\n    items.clear()\n" > tests/conftest.py'
mkpatch "$TMP/newpytest.patch" 'printf "package x\n// impl\n" > src/app.go; mkdir -p tests; printf "def test_app():\n    pass\n" > tests/test_app.py'
mkpatch "$TMP/editgen.patch" 'printf "package x\n// impl\n" > src/app.go; printf "CLIENT = 2\n" > src/generated/client.py'
mkpatch "$TMP/newgen.patch"  'printf "package x\n// impl\n" > src/app.go; printf "OTHER = 1\n" > src/generated/other.py'
mkpatch "$TMP/confpy.patch"  'printf "package x\n// impl\n" > src/app.go; printf "project = \"y\"\n" > docs/conf.py'
mkpatch "$TMP/readme.patch"  'printf "package x\n// impl\n" > src/app.go; printf "# Read me\n" > README.md'

# envelope <out> <id:severity[:path]>... ; path defaults to src/app.go, `-` for none
envelope() {
    local out=$1; shift
    python3 -I - "$out" "$@" <<'PY'
import json, sys
out, specs = sys.argv[1], sys.argv[2:]
findings = []
for spec in specs:
    parts = spec.split(":")
    finding = {"id": parts[0], "severity": parts[1], "path": parts[2] if len(parts) > 2 else "src/app.go",
               "side": "target", "line": 1, "claim": "c", "failure": "f"}
    if finding["path"] == "-":
        del finding["path"]
    findings.append(finding)
json.dump({"v": 1, "reviewer": {"id": "opus-c1", "provider": "anthropic", "model": "m", "family": "anthropic"},
           "cycle": 1, "scope": "full", "base_sha": "0" * 40, "patch_sha256": "0" * 64,
           "findings": findings, "usage": {"input_tokens": 1, "output_tokens": 1, "wall_seconds": 1, "cost_usd": None}},
          open(out, "w"))
PY
}
# ledger <out> <cycle> <id:disposition[:duplicate_of[:files]]>...
# files is `+`-separated, `-` for none; by default every entry names the two
# paths the patches below edit, so a `fixed` claim has a change behind it.
ledger() {
    local out=$1 cycle=$2; shift 2
    python3 -I - "$out" "$cycle" "$@" <<'PY'
import json, sys
out, cycle, specs = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
entries = []
for spec in specs:
    parts = spec.split(":")
    files = ["src/app.go", "docs/a.md"]
    if len(parts) > 3:
        files = [] if parts[3] == "-" else parts[3].split("+")
    entries.append({"id": parts[0], "disposition": parts[1], "reason": "r", "files": files,
                    "duplicate_of": parts[2] or None if len(parts) > 2 else None})
json.dump({"v": 1, "cycle": cycle, "entries": entries}, open(out, "w"))
PY
}

# run <name> <new patch> <cycle> <max> <envelope>... ; ledger at $TMP/<name>.ledger
run() {
    local name=$1 new=$2 cycle=$3 max=$4; shift 4
    local f findings=()
    for f in "$@"; do findings+=(--findings "$f"); done
    (cd "$REPO" && python3 -I "$SCRIPT" --classes "$CLASSES" --base "$BASE" --prev "${PREV:-$TMP/impl.patch}" \
        --new "$new" --ledger "$TMP/$name.ledger" "${findings[@]}" --cycle "$cycle" --max "$max" \
        ${CARRY:+--carry-out "$CARRY"} >"$TMP/$name.out" 2>"$TMP/$name.err")
    echo $? > "$TMP/$name.rc"
}
says() {  # <name> <line>...
    local name=$1; shift
    grep -qx 0 "$TMP/$name.rc" || return 1
    local l; for l in "$@"; do grep -qxF -- "$l" "$TMP/$name.out" || return 1; done
}
failed() { grep -qx 1 "$TMP/$1.rc" && [ ! -s "$TMP/$1.out" ]; }

envelope "$TMP/opus.json" opus-c1-1:must opus-c1-2:should opus-c1-3:consider
envelope "$TMP/or.json" openrouter-c1-1:must openrouter-c1-2:should

envelope "$TMP/should.json" opus-c1-2:should opus-c1-3:consider
# The same findings raised on docs/a.md — the path docs.patch touches — so a
# `fixed` on them has the finding's own path in a docs-only delta.
envelope "$TMP/opusd.json" opus-c1-1:must:docs/a.md opus-c1-2:should:docs/a.md opus-c1-3:consider:docs/a.md
envelope "$TMP/ord.json" openrouter-c1-1:must:docs/a.md openrouter-c1-2:should:docs/a.md

echo "agent-review-cycle, from the delta:"
# One unresolved should and no must: the delta alone decides.
UNRES=(opus-c1-3:deferred)
for c in prod newtest edittest addtest delfix rmfix modetest binfix docs unmatched; do
    ledger "$TMP/$c.ledger" 1 "${UNRES[@]}"
    run "$c" "$TMP/$c.patch" 1 3 "$TMP/should.json"
done
check "a production file touched → next=true" says prod next=true reason=delta_rereview
check "only a new test file → next=false" says newtest next=false reason=delta_no_rereview
check "an existing test line edited → next=true" says edittest next=true reason=delta_rereview
check "lines only added to an existing test → next=true" says addtest next=true reason=delta_rereview
check "an existing fixture line deleted → next=true" says delfix next=true reason=delta_rereview
check "an existing fixture file deleted → next=true" says rmfix next=true reason=delta_rereview
check "an existing test file's mode changed → next=true" says modetest next=true reason=delta_rereview
check "an existing fixture turned binary → next=true" says binfix next=true reason=delta_rereview
check "docs only → next=false" says docs next=false reason=delta_no_rereview
check "an unmatched path is production → next=true" says unmatched next=true reason=delta_rereview
ledger "$TMP/same.ledger" 1 "${UNRES[@]}"
run same "$TMP/impl.patch" 1 3 "$TMP/should.json"
check "an empty delta → next=false" says same next=false reason=delta_no_rereview
ledger "$TMP/fromempty.ledger" 1 "${UNRES[@]}"
PREV="$TMP/empty.patch" run fromempty "$TMP/docs.patch" 1 3 "$TMP/should.json"
check "an empty previous patch is the base itself" says fromempty next=true reason=delta_rereview
# A test file the implementer added, then the referee edited: the base did
# not have it, but P1 — the candidate the last reviewer read — did. This
# reading replaced a base-only one when this was first integrated: the reviewer read
# the implementer's version, so the referee's edit to it owes a cycle.
mkpatch "$TMP/newtest2.patch" 'printf "package x\n// impl\n" > src/app.go; printf "package x\n// edited\n" > src/new_test.go'
ledger "$TMP/implnew.ledger" 1 "${UNRES[@]}"
PREV="$TMP/newtest.patch" run implnew "$TMP/newtest2.patch" 1 3 "$TMP/should.json"
check "editing a test file P1 added (absent at the base) → next=true" says implnew next=true reason=delta_rereview
# …while a test file new in P2 still owes none, P1 or not.
mkpatch "$TMP/newtest3.patch" 'printf "package x\n// impl\n" > src/app.go; printf "package x\n" > src/new_test.go; printf "package x\n" > src/other_test.go'
ledger "$TMP/p2new.ledger" 1 "${UNRES[@]}"
PREV="$TMP/newtest.patch" run p2new "$TMP/newtest3.patch" 1 3 "$TMP/should.json"
check "a test file new in P2 → next=false" says p2new next=false reason=delta_no_rereview

# The implementer deleted an existing fixture; the referee put it back,
# byte-identical to the base: a change to that path all the same.
ledger "$TMP/readd.ledger" 1 "${UNRES[@]}"
PREV="$TMP/rmfix.patch" run readd "$TMP/impl.patch" 1 3 "$TMP/should.json"
check "an existing fixture deleted then re-added → next=true" says readd next=true reason=delta_rereview
for c in conftest newpytest editgen newgen confpy; do
    ledger "$TMP/$c.ledger" 1 "${UNRES[@]}"
    run "$c" "$TMP/$c.patch" 1 3 "$TMP/should.json"
done
check "a new tests/conftest.py (runner config, not a test) → next=true" says conftest next=true reason=delta_rereview
check "a new tests/test_app.py → next=false" says newpytest next=false reason=delta_no_rereview
check "an existing generated file edited → next=true: no generator wrote it" says editgen next=true reason=delta_rereview
check "a new generated file → next=false" says newgen next=false reason=delta_no_rereview
check "docs/conf.py edited → next=true: code under docs/ is production" says confpy next=true reason=delta_rereview

echo "agent-review-cycle, from the findings:"
ledger "$TMP/allfixed.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:refuted
run allfixed "$TMP/prod.patch" 1 3 "$TMP/opus.json"
check "every must/should fixed, the delta touches production → next=true: a fixed claim excuses no delta" \
    says allfixed next=true reason=delta_rereview
ledger "$TMP/allfixeddocs.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:refuted
run allfixeddocs "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "every must/should fixed, a docs-only delta → next=false" says allfixeddocs next=false reason=delta_no_rereview
ledger "$TMP/missing.ledger" 1 opus-c1-2:fixed opus-c1-3:fixed
run missing "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "a must missing from the ledger → unresolved, survives → next=true whatever the delta" \
    says missing next=true reason=deferred_must
ledger "$TMP/defmust.ledger" 1 opus-c1-1:deferred opus-c1-2:fixed opus-c1-3:fixed
run defmust "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "a deferred must survives → next=true whatever the delta" says defmust next=true reason=deferred_must
ledger "$TMP/defshould.ledger" 1 opus-c1-1:fixed opus-c1-2:deferred opus-c1-3:fixed
run defshould "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "a deferred should owes no cycle by itself → the delta decides" says defshould next=false reason=delta_no_rereview
ledger "$TMP/refmust.ledger" 1 opus-c1-1:refuted opus-c1-2:fixed opus-c1-3:fixed
run refmust "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "a refuted must below the cap → next=true, whatever the delta" says refmust next=true reason=refuted_must
ledger "$TMP/refshould.ledger" 1 opus-c1-1:fixed opus-c1-2:refuted opus-c1-3:fixed
run refshould "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "a refuted should ends on the referee's word → the delta decides" says refshould next=false reason=delta_no_rereview
ledger "$TMP/human.ledger" 1 opus-c1-1:needs_human opus-c1-2:fixed opus-c1-3:deferred
run human "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "needs_human, no delta to review → next=false, reason=needs_human" says human next=false reason=needs_human needs_human=opus-c1-1
ledger "$TMP/humanprod.ledger" 1 opus-c1-1:needs_human opus-c1-2:fixed opus-c1-3:deferred
run humanprod "$TMP/prod.patch" 1 3 "$TMP/opus.json"
check "needs_human beside a production delta → next=true, still reported" says humanprod next=true reason=delta_rereview needs_human=opus-c1-1
ledger "$TMP/consider.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed
run consider "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "an unresolved consider never survives" says consider next=false reason=delta_no_rereview
envelope "$TMP/onlyconsider.json" opus-c1-1:consider
ledger "$TMP/nofindings.ledger" 1 opus-c1-1:deferred
run nofindings "$TMP/prod.patch" 1 3 "$TMP/onlyconsider.json"
check "only consider findings, the delta touches production → next=true: the delta owes the cycle" \
    says nofindings next=true reason=delta_rereview
ledger "$TMP/considerdocs.ledger" 1 opus-c1-1:fixed
run considerdocs "$TMP/docs.patch" 1 3 "$TMP/onlyconsider.json"
check "only consider findings, a docs-only delta → next=false, reason=no_findings" \
    says considerdocs next=false reason=no_findings
envelope "$TMP/empty.json"
ledger "$TMP/emptyenv.ledger" 1
run emptyenv "$TMP/docs.patch" 1 3 "$TMP/empty.json"
check "an envelope with no findings, a docs-only delta → reason=no_findings" says emptyenv next=false reason=no_findings
ledger "$TMP/emptyprod.ledger" 1
run emptyprod "$TMP/prod.patch" 1 3 "$TMP/empty.json"
check "an envelope with no findings, a production delta → next=true" says emptyprod next=true reason=delta_rereview
ledger "$TMP/emptycap.ledger" 3
run emptycap "$TMP/prod.patch" 3 3 "$TMP/empty.json"
check "…but never past the cap" says emptycap next=false reason=cap

echo "agent-review-cycle, a fixed claim against the delta:"
# A must/should is verified fixed when the delta touches the finding's own
# path — from the envelope, which the referee does not write — never the
# ledger's `files`, which it does. Only a finding with no path falls back to
# `files`.
envelope "$TMP/mixed.json" opus-c1-1:must:src/app.go opus-c1-2:should:docs/a.md opus-c1-3:consider:docs/a.md
ledger "$TMP/untouched.ledger" 1 opus-c1-1:fixed::src/elsewhere.go opus-c1-2:fixed opus-c1-3:fixed
run untouched "$TMP/docs.patch" 1 3 "$TMP/mixed.json"
check "a must fixed whose path the delta never touched → unresolved, survives" \
    says untouched next=true reason=deferred_must unverified=opus-c1-1
ledger "$TMP/nofiles.ledger" 1 opus-c1-1:fixed::- opus-c1-2:fixed opus-c1-3:fixed
run nofiles "$TMP/docs.patch" 1 3 "$TMP/mixed.json"
check "a must fixed naming no file, its path untouched → unresolved, survives" \
    says nofiles next=true reason=deferred_must unverified=opus-c1-1
ledger "$TMP/emptydelta.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:fixed
run emptydelta "$TMP/impl.patch" 1 3 "$TMP/mixed.json"
check "every must/should fixed over an empty delta → unresolved, survives" \
    says emptydelta next=true reason=deferred_must unverified=opus-c1-1,opus-c1-2
envelope "$TMP/mixed2.json" opus-c1-1:must:docs/a.md opus-c1-2:should:src/app.go opus-c1-3:consider:docs/a.md
ledger "$TMP/untshould.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:fixed
run untshould "$TMP/docs.patch" 1 3 "$TMP/mixed2.json"
check "a should fixed whose path is untouched owes no cycle, but is reported" \
    says untshould next=false reason=delta_no_rereview unverified=opus-c1-2
ledger "$TMP/touched.ledger" 1 opus-c1-1:fixed::docs/a.md opus-c1-2:fixed opus-c1-3:fixed
run touched "$TMP/docs.patch" 1 3 "$TMP/opusd.json"
check "a must fixed in its own path, which the delta touched, stays fixed" \
    says touched next=false reason=delta_no_rereview
check "…with no unverified line" bash -c "! grep -q '^unverified=' '$TMP/touched.out'"
# The ledger's files are the referee's word: naming the one file it did touch
# does not verify a fix to a finding raised elsewhere.
ledger "$TMP/wrongfiles.ledger" 1 opus-c1-1:fixed::README.md opus-c1-2:fixed opus-c1-3:fixed
run wrongfiles "$TMP/readme.patch" 1 3 "$TMP/mixed.json"
check "a must on src/app.go fixed with files [README.md], only README touched → unresolved" \
    says wrongfiles next=true reason=deferred_must unverified=opus-c1-1,opus-c1-2
ledger "$TMP/ownpath.ledger" 1 opus-c1-1:fixed::README.md opus-c1-2:fixed opus-c1-3:fixed
run ownpath "$TMP/prod.patch" 1 3 "$TMP/opus.json"
check "a fix touching the finding's own path verifies, whatever files the ledger names" \
    says ownpath next=true reason=delta_rereview
check "…with no unverified line" bash -c "! grep -q '^unverified=' '$TMP/ownpath.out'"
envelope "$TMP/nopath.json" opus-c1-1:must:- opus-c1-2:should:docs/a.md
ledger "$TMP/nopathok.ledger" 1 opus-c1-1:fixed::docs/a.md opus-c1-2:fixed
run nopathok "$TMP/docs.patch" 1 3 "$TMP/nopath.json"
check "a finding with no path falls back to its files: one in the delta verifies" \
    says nopathok next=false reason=delta_no_rereview
ledger "$TMP/nopathbad.ledger" 1 opus-c1-1:fixed::src/elsewhere.go opus-c1-2:fixed
run nopathbad "$TMP/docs.patch" 1 3 "$TMP/nopath.json"
check "…and none in the delta does not" says nopathbad next=true reason=deferred_must unverified=opus-c1-1
ledger "$TMP/capunt.ledger" 2 opus-c1-1:fixed::src/elsewhere.go opus-c1-2:fixed opus-c1-3:fixed
run capunt "$TMP/docs.patch" 2 2 "$TMP/mixed.json"
check "at the cap, an unverified must fix is contested" says capunt next=false reason=cap contested=opus-c1-1

echo "agent-review-cycle, duplicate groups:"
ledger "$TMP/dup.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:fixed openrouter-c1-1:refuted:opus-c1-1 openrouter-c1-2:fixed
run dup "$TMP/docs.patch" 1 3 "$TMP/opusd.json" "$TMP/ord.json"
check "a group takes its root's disposition: a refuted duplicate of a fixed must → no cycle" \
    says dup next=false reason=delta_no_rereview
ledger "$TMP/escalate.ledger" 1 opus-c1-1:fixed opus-c1-2:deferred opus-c1-3:fixed \
    openrouter-c1-1:fixed:opus-c1-2 openrouter-c1-2:fixed
run escalate "$TMP/docs.patch" 1 3 "$TMP/opusd.json" "$TMP/ord.json"
check "a must marked a duplicate of a deferred should makes the group a must → deferred_must" \
    says escalate next=true reason=deferred_must
ledger "$TMP/duproot.ledger" 1 opus-c1-2:fixed opus-c1-3:fixed openrouter-c1-1:fixed:opus-c1-1 openrouter-c1-2:fixed
run duproot "$TMP/docs.patch" 1 3 "$TMP/opusd.json" "$TMP/ord.json"
check "a duplicate of a root the ledger leaves out is resolved as unresolved, not fixed" \
    says duproot next=true reason=deferred_must
ledger "$TMP/both.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:fixed openrouter-c1-2:fixed
run both "$TMP/docs.patch" 1 3 "$TMP/opusd.json" "$TMP/ord.json"
check "the second envelope's must, missing from the ledger, survives" says both next=true reason=deferred_must
ledger "$TMP/chain.ledger" 1 opus-c1-1:fixed opus-c1-2:fixed:opus-c1-1 opus-c1-3:fixed openrouter-c1-1:fixed:opus-c1-2
run chain "$TMP/docs.patch" 1 3 "$TMP/opusd.json" "$TMP/ord.json"
check "a duplicate of a duplicate (a chain) → exit 1" failed chain
ledger "$TMP/loop.ledger" 1 opus-c1-1:fixed:openrouter-c1-1 openrouter-c1-1:fixed:opus-c1-1
run loop "$TMP/docs.patch" 1 3 "$TMP/opusd.json" "$TMP/ord.json"
check "two duplicates of each other (a cycle) → exit 1" failed loop

echo "agent-review-cycle, at the cap:"
ledger "$TMP/contested.ledger" 2 opus-c1-1:refuted opus-c1-2:fixed opus-c1-3:fixed
run contested "$TMP/prod.patch" 2 2 "$TMP/opus.json"
check "a contested must at the cap → next=false, reason=cap, contested named" says contested next=false reason=cap contested=opus-c1-1
ledger "$TMP/cap.ledger" 3 opus-c1-1:fixed opus-c1-2:fixed opus-c1-3:fixed
run cap "$TMP/prod.patch" 3 3 "$TMP/opus.json"
check "cycle ≥ max → next=false" says cap next=false reason=cap
check "…with no contested line when no must survives" bash -c "! grep -q '^contested=' '$TMP/cap.out'"
ledger "$TMP/over.ledger" 3 opus-c1-2:refuted
run over "$TMP/prod.patch" 3 1 "$TMP/opus.json"
check "cycle beyond max → next=false, reason=cap, the unresolved must contested" says over next=false reason=cap contested=opus-c1-1
ledger "$TMP/capdef.ledger" 2 opus-c1-1:fixed opus-c1-2:deferred opus-c1-3:fixed openrouter-c1-1:deferred:opus-c1-2 openrouter-c1-2:fixed
run capdef "$TMP/docs.patch" 2 2 "$TMP/opusd.json" "$TMP/ord.json"
check "at the cap, a deferred must group is contested under its root" says capdef next=false reason=cap contested=opus-c1-2
ledger "$TMP/kill.ledger" 1
run kill "$TMP/prod.patch" 1 0 "$TMP/opus.json"
check "--max 0 is the kill switch → next=false, reason=cap" says kill next=false reason=cap

echo "agent-review-cycle, refusals:"
printf 'not json' > "$TMP/badjson.ledger"
run badjson "$TMP/prod.patch" 1 3 "$TMP/opus.json"
check "a malformed ledger → exit 1" failed badjson
bad_ledger() {  # <name> <python expression over d, the ledger dict>
    ledger "$TMP/$1.ledger" 1 opus-c1-1:fixed
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(d, open(sys.argv[1], "w"))' \
        "$TMP/$1.ledger" "$2"
    run "$1" "$TMP/prod.patch" 1 3 "$TMP/opus.json"
}
bad_ledger lv 'd["v"] = 2'
check "…a ledger of another version" failed lv
bad_ledger lcycle 'd["cycle"] = 2'
check "…a ledger of another cycle" failed lcycle
bad_ledger ldisp 'd["entries"][0]["disposition"] = "ignored"'
check "…an unknown disposition" failed ldisp
bad_ledger ltwice 'd["entries"].append(dict(d["entries"][0]))'
check "…an id twice" failed ltwice
bad_ledger lunknown 'd["entries"][0]["id"] = "opus-c1-9"'
check "…an id no envelope declares" failed lunknown
bad_ledger lconsider 'd["entries"][0]["id"] = "opus-c1-3"; d["entries"][0]["disposition"] = "needs_human"'
check "…a consider marked needs_human" failed lconsider
bad_ledger ldup 'd["entries"][0]["duplicate_of"] = "opus-c1-1"'
check "…a duplicate of itself" failed ldup
bad_ledger lfiles 'd["entries"][0]["files"] = "src/app.go"'
check "…files not a list" failed lfiles
bad_ledger lentries 'd["entries"] = {}'
check "…entries not a list" failed lentries
printf '{"v": 1, "findings": [{"id": "x", "severity": "blocker"}]}' > "$TMP/badenv.json"
ledger "$TMP/badenv.ledger" 1
run badenv "$TMP/prod.patch" 1 3 "$TMP/badenv.json"
check "a malformed envelope → exit 1" failed badenv
ledger "$TMP/dupenv.ledger" 1
run dupenv "$TMP/prod.patch" 1 3 "$TMP/opus.json" "$TMP/opus.json"
check "…one finding id in two envelopes" failed dupenv
ledger "$TMP/maxbad.ledger" 1
run maxbad "$TMP/prod.patch" 1 4 "$TMP/opus.json"
check "--max outside 0..3 → exit 1" failed maxbad
ledger "$TMP/noapply.ledger" 1 opus-c1-1:fixed
printf 'diff --git a/src/app.go b/src/app.go\n--- a/src/app.go\n+++ b/src/app.go\n@@ -1 +1 @@\n-nope\n+x\n' > "$TMP/noapply.patch"
run noapply "$TMP/noapply.patch" 1 3 "$TMP/opus.json"
check "a patch that does not apply → exit 1" failed noapply
ledger "$TMP/nofind.ledger" 1
(cd "$REPO" && python3 -I "$SCRIPT" --classes "$CLASSES" --base "$BASE" --prev "$TMP/impl.patch" --new "$TMP/prod.patch" \
    --ledger "$TMP/nofind.ledger" --cycle 1 --max 3 >"$TMP/nofind.out" 2>/dev/null); echo $? > "$TMP/nofind.rc"
check "no --findings → exit 1" failed nofind

echo "agent-review-cycle, carried forward:"
# Every member of a surviving must/should group, as the next referee and
# classifier read it: the original finding, who raised it, what leaves it open.
envelope "$TMP/carry.json" opus-c1-1:must opus-c1-2:should:docs/x.md opus-c1-3:should opus-c1-4:must opus-c1-5:consider \
    opus-c1-6:must opus-c1-7:should opus-c1-8:should
ledger "$TMP/carry.ledger" 1 opus-c1-1:deferred opus-c1-2:fixed::docs/x.md opus-c1-3:refuted opus-c1-4:refuted \
    opus-c1-5:deferred opus-c1-6:needs_human opus-c1-7:fixed opus-c1-8:deferred:opus-c1-1
CARRY="$TMP/carry.out.json" run carry "$TMP/prod.patch" 1 3 "$TMP/carry.json"
check "--carry-out does not change the verdict" says carry next=true reason=refuted_must unverified=opus-c1-2
check "  it carries a deferred must, an unverified fix, a refuted must and a duplicate of a carried root" \
    jq -e '[.findings[] | [.id, .open_as]] == [["opus-c1-1","deferred"],["opus-c1-2","unverified"],
           ["opus-c1-4","refuted"],["opus-c1-8","deferred"]]' "$TMP/carry.out.json"
check "  never a refuted should, a consider, a needs_human or a verified fix" \
    jq -e '[.findings[].id] | all(.[]; IN("opus-c1-3", "opus-c1-5", "opus-c1-6", "opus-c1-7") | not)' \
    "$TMP/carry.out.json"
check "  each the original finding, with who raised it" \
    jq -e '.v == 1 and (.findings[0] | .severity == "must" and .path == "src/app.go" and .claim == "c"
           and .reviewer == "opus-c1")' "$TMP/carry.out.json"
envelope "$TMP/c2.json" opus-c1-x:should
python3 -I - "$TMP/c2.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["reviewer"]["id"] = "opus-c2"; d["findings"][0]["id"] = "opus-c2-1"
json.dump(d, open(sys.argv[1], "w"))
PY
ledger "$TMP/next.ledger" 2 opus-c2-1:fixed opus-c1-1:fixed opus-c1-2:fixed::docs/x.md
CARRY="$TMP/carry2.out.json" PREV="$TMP/prod.patch" run next "$TMP/impl.patch" 2 3 "$TMP/c2.json" "$TMP/carry.out.json"
check "the next cycle reads the carry as findings: its ledger may answer them, and the rules apply again" \
    says next next=true reason=deferred_must unverified=opus-c1-2
check "  what it left open is carried again: what the ledger leaves out unresolved, the duplicate included" \
    jq -e '[.findings[] | [.id, .open_as, .reviewer]] == [["opus-c1-2","unverified","opus-c1"],
           ["opus-c1-4","unresolved","opus-c1"],["opus-c1-8","unresolved","opus-c1"]]' "$TMP/carry2.out.json"
ledger "$TMP/nocarry.ledger" 2 opus-c2-1:fixed opus-c1-1:fixed
cp "$TMP/nocarry.ledger" "$TMP/nocarry2.ledger"
PREV="$TMP/prod.patch" run nocarry "$TMP/impl.patch" 2 3 "$TMP/c2.json"
check "  without the carry, an earlier id in the ledger is refused" failed nocarry

echo "agent-review-classes:"
classify() {  # <path> <class>: the class map read the way the script reads it
    python3 -I -B - "$SCRIPT" "$CLASSES" "$1" "$2" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("cycle", sys.argv[1])
spec = importlib.util.spec_from_loader("cycle", loader)
mod = importlib.util.module_from_spec(spec); loader.exec_module(mod)
got = mod.class_of(sys.argv[3], mod.read_classes(sys.argv[2]))
print(got); sys.exit(0 if got == sys.argv[4] else 1)
PY
}
# The shipped map is a generic seed: each line below is a convention a common
# runner or ecosystem uses, and a case that must stay unmatched is pinned too,
# since unmatched is the class that owes a cycle.
check "a Go test is test" classify pkg/store/x_test.go test
check "a Python test_ module is test" classify app/tests_util/test_models.py test
check "a Python _test module at the root is test" classify util_test.py test
check "a JS/TS .test. file is test" classify src/features/a/lib.test.ts test
check "a .spec. file is test" classify web/app.component.spec.ts test
check "a harness suite is test" classify .github/agent-review-cycle.test.sh test
# A test is a test by its file name, never by its directory: a directory
# holds runner config and helpers too, which change what every test does.
check "a conftest.py under tests/ is production: it configures the runner" classify tests/integration/conftest.py production
check "…and one at tests/ itself" classify tests/conftest.py production
check "…and one at the root" classify conftest.py production
check "…and one under fixtures/, before the fixture lines" classify tests/fixtures/conftest.py production
check "a pytest.ini is production" classify tests/pytest.ini production
check "pyproject.toml is production" classify pyproject.toml production
check "setup.cfg is production" classify setup.cfg production
check "tox.ini is production" classify tox.ini production
check "an __init__.py under tests/ is production" classify tests/__init__.py production
check "a jest setup file is production" classify jest.setup.ts production
check "…and a jest config" classify web/jest.config.js production
check "a vitest setup file is production" classify src/vitest.setup.ts production
check "…and a vitest config" classify vitest.config.mts production
check "a setupTests file is production" classify src/setupTests.ts production
check "a test helper under tests/ is production" classify tests/helpers.py production
check "…under a nested test/ directory too" classify lib/test/helpers.rb production
check "…and a test_helper module" classify tests/test_helpers.py production
check "a spec_helper is production" classify spec/spec_helper.rb production
check "a file under __tests__/ without a test name is production" classify src/__tests__/a.tsx production
check "a file under tests/ without a test name is production" classify tests/util.py production
check "tests/test_app.py is still test" classify tests/test_app.py test
check "src/app.test.ts is still test" classify src/app.test.ts test
check "a JVM *Test class is test" classify src/main/java/x/FooTest.java test
check "a testdata golden is fixture" classify pkg/mail/testdata/golden_reset.html fixture
check "a file under fixtures/ is fixture, even inside tests/" classify tests/fixtures/users.json fixture
check "a README beside fixtures is fixture, not docs" classify tests/fixtures/README.md fixture
check "a Jest snapshot is fixture" classify src/__snapshots__/a.test.ts.snap fixture
check "a file under generated/ is generated" classify src/api/generated/client.ts generated
check "a docs page is docs" classify docs/agent-loop.md docs
check "…and docs/guide.md" classify docs/guide.md docs
check "a docs .rst page is docs" classify docs/index.rst docs
check "a docs image is docs" classify docs/img/flow.png docs
check "docs/conf.py is production: code under docs/" classify docs/conf.py production
check "…and a script under docs/" classify docs/js/search.js production
check "docs/requirements.txt is production: it pins what the docs build installs" classify docs/requirements.txt production
check "a Markdown file anywhere is docs" classify pkg/store/README.md docs
check "AGENTS.md is production: it is the agents' rules" classify AGENTS.md production
check "…a nested AGENTS.md too" classify pkg/AGENTS.md production
check "…and its override" classify AGENTS.override.md production
check "CLAUDE.md is production" classify CLAUDE.md production
check "…and CLAUDE.local.md" classify CLAUDE.local.md production
check "an agent prompt is production" classify .claude/agents/oss-reviewer.md production
check "a skill is production" classify .claude/skills/specify/SKILL.md production
check "a Codex file is production" classify .codex/rules/default.rules production
# Instruction files nest, and the file systems agents run on fold case.
check "a nested .claude/ is production" classify pkg/.claude/agents/x.md production
check "a nested .codex/ is production" classify pkg/.codex/rules/x.rules production
check "a nested .agents/ is production" classify pkg/.agents/plugins/x.json production
check "a nested .opencode/ is production" classify pkg/.opencode/plugin/x.ts production
check "a .cursor/ rule is production" classify .cursor/rules/x.mdc production
check "…a nested one too" classify pkg/.cursor/rules/x.md production
check "copilot-instructions.md is production" classify .github/copilot-instructions.md production
check "…a nested one too" classify pkg/.github/copilot-instructions.md production
check ".Claude/ is .claude/, case-folded" classify .Claude/x.md production
check "agents.md is AGENTS.md, case-folded" classify agents.md production
check "src/Agents.md is a nested AGENTS.md, case-folded" classify src/Agents.md production
check "Claude.local.md is CLAUDE.local.md, case-folded" classify pkg/Claude.local.md production
check "a doc whose name merely starts with agents is docs" classify docs/agents-guide.md docs
check "…and one named CLAUDE-notes" classify docs/CLAUDE-notes.md docs
check "an ordinary README.md stays docs" classify README.md docs
check "folding widens production only: Latest.java is not a *Test.java" classify src/Latest.java production
check "…and Contests.cs is not a *Tests.cs test, but production" classify src/Contests.cs production
check "…and a test-cased name stays case-sensitive: x_TEST.go is production" classify src/x_TEST.go production
check "an unmatched path is production" classify .github/agent-review-cycle production
check "a workflow is production" classify .github/workflows/gate.yml production
check "a lockfile is production: it pins what runs" classify package-lock.json production
check "…and so is a Go module sum" classify go.sum production
check "a migration is production" classify db/migrations/000001_x.up.sql production
check "a source file whose name merely contains test is production" classify src/latest.go production
check "…and one under a directory named contest/" classify src/contest/a.go production
check "a .env.test.local is production: a test-looking name, but config" classify .env.test.local production
check "an OpenAPI spec is production" classify api/openapi.spec.yaml production
check "…and so is a file under a spec/ directory, which is not always a test" classify api/spec/v1.yaml production
check "a Ruby _spec file is test" classify lib/foo_spec.rb test
check "a JSX spec is test" classify src/a.spec.jsx test

echo "agent-review-classes, shipped generic:"
# A seed is copied into every project: it names no path of one project.
check "the map names no project-specific directory" \
    bash -c "! grep -vE '^[[:space:]]*(#|$)' '$CLASSES' | grep -qE 'front-end|back-end|__baselines__|seed/'"
check "every line of the shipped map parses" classify src/x.go production
parses() {  # <map>: every line of it read the way the script reads it
    python3 -I -B - "$SCRIPT" "$1" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("cycle", sys.argv[1])
spec = importlib.util.spec_from_loader("cycle", loader)
mod = importlib.util.module_from_spec(spec); loader.exec_module(mod)
mod.read_classes(sys.argv[2])
PY
}
check "every line of this repository's own map parses" parses "$LIVE"
printf 'production\n' > "$TMP/unparsable"
refuses() { ! parses "$1"; }
check "  and a line that does not is refused" refuses "$TMP/unparsable"
# In the skeleton itself the seed is the shipped map, so the copy cannot drift
# from it; a project's own map is its own.
case "$(git -C "$HERE" remote get-url origin 2>/dev/null)" in
    *[/:]OSS-Ventures/oss-skeleton|*[/:]OSS-Ventures/oss-skeleton.git)
        check "the skeleton's seed is the map these cases pin" cmp -s "$CLASSES" "$LIVE" ;;
esac
printf 'production\n' > "$TMP/badclasses"
ledger "$TMP/badcls.ledger" 1 "${UNRES[@]}"
(cd "$REPO" && python3 -I "$SCRIPT" --classes "$TMP/badclasses" --base "$BASE" --prev "$TMP/impl.patch" --new "$TMP/prod.patch" \
    --ledger "$TMP/badcls.ledger" --findings "$TMP/should.json" --cycle 1 --max 3 >"$TMP/badcls.out" 2>/dev/null); echo $? > "$TMP/badcls.rc"
check "a class map line that is not \`<class> <glob>\` → exit 1" failed badcls
printf 'tests *_test.go\n' > "$TMP/badclasses2"
(cd "$REPO" && python3 -I "$SCRIPT" --classes "$TMP/badclasses2" --base "$BASE" --prev "$TMP/impl.patch" --new "$TMP/prod.patch" \
    --ledger "$TMP/badcls.ledger" --findings "$TMP/should.json" --cycle 1 --max 3 >"$TMP/badcls2.out" 2>/dev/null); echo $? > "$TMP/badcls2.rc"
check "…nor one with an unknown class" failed badcls2
printf '# comment\n\ntest *_test.go  # trailing\n' > "$TMP/okclasses"
(cd "$REPO" && python3 -I "$SCRIPT" --classes "$TMP/okclasses" --base "$BASE" --prev "$TMP/impl.patch" --new "$TMP/docs.patch" \
    --ledger "$TMP/badcls.ledger" --findings "$TMP/should.json" --cycle 1 --max 3 >"$TMP/okcls.out" 2>/dev/null); echo $? > "$TMP/okcls.rc"
check "comments and blank lines are allowed; a map with no docs line reads docs as production" says okcls next=true reason=delta_rereview

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
