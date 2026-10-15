#!/usr/bin/env bash
# Tests for maestro-config-check: an absent or unfilled .maestro.yml is a skip
# line that passes; a filled one passes only when its write_paths, deny_paths,
# add_only_paths and publish_checks mirror the lane's own lists, and every
# mismatch is named at once with the fix. Each case runs in its own scratch
# repository holding the real boundary, migration check and template, so a
# drift between those and this check fails here.
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
passed=0; failed=0
check() {
    if eval "$2"; then echo "  ok   $1"; passed=$((passed + 1)); else echo "  FAIL $1"; failed=$((failed + 1)); fi
}

# From /, as agent-workflows.test.sh runs Python, so a yaml.py in a checkout
# cannot stand in for PyYAML.
py() { (cd / && python3 "$@"); }
if ! py -c 'import yaml' 2>/dev/null; then
    echo "maestro-config-check.test.sh needs PyYAML (pip install pyyaml); refusing to report green with no checks run" >&2
    exit 1
fi

# A scratch repository: the real script, boundary, migration check and
# template, with a fixture allowlist, denied-names and migrations config.
SHIPPED_DENIED=$ROOT/.github/agent-denied-names
fixture() {
    local d=$TMP/$1
    mkdir -p "$d/.github/scripts"
    cp "$ROOT/.github/scripts/maestro-config-check" "$d/.github/scripts/"
    cp "$ROOT/.github/agent-write-boundary" "$ROOT/.github/agent-migration-check" "$d/.github/"
    cp "$ROOT/.github/agent-issue-brief" "$d/.github/"
    cp "$ROOT/.maestro.yml" "$d/.maestro.yml"
    printf '# the roots\nsrc/\ntests/*.py   # a glob line, kept verbatim\n\ndb/migrations/\n' > "$d/.github/agent-allowed-paths"
    printf '# the integrator\nsrc/registry.ts\nsrc/routes/   # a directory\n' > "$d/.github/agent-integrator-paths"
    cp "$SHIPPED_DENIED" "$d/.github/agent-denied-names"
    printf '# one directory\ndb/migrations/  width=4  suffix=.up.sql  checksums=checksums.txt\n' > "$d/.github/agent-migrations"
    echo "$d"
}

# Fills the template in d with placeholders replaced and the lists matching
# the fixture, then runs the Python statements given against `c`, the dict.
cat > "$TMP/fill.py" <<'PY'
import sys, yaml
path, stmts = sys.argv[1], sys.argv[2]
c = yaml.safe_load(open(path))
c.update(project="demo", repo="o/demo", claude_code_version="2.1.296",
         workdir="/opt/work/demo", image_family="maestro-sandbox-demo")
c["gate"]["setup"] = ["make setup"]
c["steps"]["gate"]["machine"] = "c3d-standard-16"
c["write_paths"] = ["src/**", "tests/*.py", "db/migrations/**"]
c["add_only_paths"] = ["db/migrations/*.up.sql"]
c["epic"] = {"enabled": True, "max_lots": 16, "concurrency": 5,
             "integrator_paths": ["src/registry.ts", "src/routes/"]}
exec(stmts)
yaml.safe_dump(c, open(path, "w"), sort_keys=False)
PY
fill() { py "$TMP/fill.py" "$1/.maestro.yml" "${2:-pass}"; }
run() { (cd / && python3 "$1/.github/scripts/maestro-config-check") 2>&1; }

echo "maestro-config-check"

# --- skips ---------------------------------------------------------------
d=$(fixture absent); rm "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "no .maestro.yml at the root is one skip line that passes" \
    '[ $rc = 0 ] && grep -q "^  skip maestro-config-check: no .maestro.yml" <<<"$out" && [ "$(wc -l <<<"$out")" -eq 1 ]'

d=$(fixture unfilled)
out=$(run "$d"); rc=$?
check "the unfilled template is one skip line that passes, though the fixture's lists differ from it" \
    '[ $rc = 0 ] && grep -q "^  skip maestro-config-check: .maestro.yml is the unfilled template" <<<"$out" && [ "$(wc -l <<<"$out")" -eq 1 ]'

# --- the shipped template ------------------------------------------------
cat > "$TMP/shape.py" <<'PY'
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))
known = {"version", "project", "repo", "claude_code_version", "workdir", "image_family", "gate", "qa",
         "steps", "epic", "write_paths", "deny_paths", "add_only_paths", "publish_checks", "caps", "cross_family_review"}
problems = []
if type(c.get("version")) is not int or c["version"] != 1:
    problems.append("version is not 1")
problems += ["unknown key %s" % k for k in c if k not in known]
for k in ("project", "repo", "claude_code_version", "workdir", "image_family"):
    if not (isinstance(c.get(k), str) and c[k].startswith("<") and c[k].endswith(">")):
        problems.append("%s is not a <placeholder>" % k)
if c.get("gate", {}).get("command") != "make all":
    problems.append("gate.command is not make all")
steps = c.get("steps", {})
for s in ("implement", "gate"):
    if s not in steps:
        problems.append("steps.%s missing" % s)
if ("qa" in steps) != bool((c.get("qa") or {}).get("command")):
    problems.append("qa.command and steps.qa do not go together")
for s, v in steps.items():
    if not v.get("machine"):
        problems.append("steps.%s.machine missing" % s)
if steps.get("implement", {}).get("if_reproduction") != {"model": "claude-opus-5-5", "effort": "xhigh"}:
    problems.append("implement.if_reproduction")
if c.get("caps") != {"open_prs": 15, "concurrent_runs": 5, "review_cycles": 3}:
    problems.append("caps are not the maxima")
if c.get("epic") != {"enabled": True, "max_lots": 16, "concurrency": 5, "integrator_paths": []}:
    problems.append("epic is not enabled at Maestro's maxima with no integrator paths")
if c.get("cross_family_review") != {"enabled": False}:
    problems.append("cross_family_review is not disabled")
for k in ("write_paths", "deny_paths", "add_only_paths", "publish_checks"):
    if not isinstance(c.get(k), list):
        problems.append("%s is not a list" % k)
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
out=$(py "$TMP/shape.py" "$ROOT/.maestro.yml" 2>&1); rc=$?
check "the shipped template parses, pins version 1, and carries every key Maestro requires and no other" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture shipped)
cp "$ROOT/.github/agent-allowed-paths" "$ROOT/.github/agent-migrations" "$ROOT/.github/agent-integrator-paths" "$d/.github/"
py -c '
import sys, yaml
p = sys.argv[1]; c = yaml.safe_load(open(p))
c.update(project="demo", repo="o/demo", claude_code_version="2.1.296",
         workdir="/opt/work/demo", image_family="maestro-sandbox-demo")
c["gate"]["setup"] = ["make setup"]; c["steps"]["gate"]["machine"] = "c3d-standard-16"
yaml.safe_dump(c, open(p, "w"), sort_keys=False)' "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "the shipped template, filled in, matches the skeleton's own lane lists as shipped" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- a filled file -------------------------------------------------------
d=$(fixture ok); fill "$d"
out=$(run "$d"); rc=$?
check "a filled file mirroring every lane list passes" '[ $rc = 0 ] && grep -q "matches" <<<"$out" || { echo "$out"; false; }'

d=$(fixture write-missing); fill "$d" 'c["write_paths"] = ["tests/*.py", "db/migrations/**", "lib/**"]'
out=$(run "$d"); rc=$?
check "write_paths missing a translated directory line fails, naming it as dir/**" \
    '[ $rc = 1 ] && grep -q "write_paths is missing \"src/\*\*\"" <<<"$out"'
check "…and an entry the allowlist does not hold fails, naming it" \
    'grep -q "write_paths has \"lib/\*\*\"" <<<"$out"'

d=$(fixture glob-line); fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py/**", "db/migrations/**"]'
out=$(run "$d"); rc=$?
check "a glob line of the allowlist is kept verbatim, never given a /** like a directory line" \
    '[ $rc = 1 ] && grep -q "write_paths is missing \"tests/\*.py\"" <<<"$out"'

d=$(fixture deny-core); fill "$d" 'c["deny_paths"] = [x for x in c["deny_paths"] if x not in (".github", "skeleton.mk")]'
out=$(run "$d"); rc=$?
check "deny_paths missing a DENY_ANYWHERE or DENY_CORE name fails, naming each" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \".github\"" <<<"$out" && grep -q "deny_paths is missing \"skeleton.mk\"" <<<"$out"'

d=$(fixture deny-names); printf 'go.mod\nmy-walkup.cfg\n' > "$d/.github/agent-denied-names"; fill "$d"
out=$(run "$d"); rc=$?
check "deny_paths missing a name agent-denied-names lists fails, naming it" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \"my-walkup.cfg\"" <<<"$out"'

d=$(fixture deny-self); fill "$d" 'c["deny_paths"].remove(".maestro.yml")'
out=$(run "$d"); rc=$?
check "deny_paths missing .maestro.yml itself fails" '[ $rc = 1 ] && grep -q "deny_paths is missing \".maestro.yml\"" <<<"$out"'

d=$(fixture deny-slash); fill "$d" 'c["deny_paths"] = [".github/" if x == ".github" else ("x/.claude" if x == ".claude" else x) for x in c["deny_paths"]]'
out=$(run "$d"); rc=$?
check "a required name given only in slash form fails: Maestro reads it as a root-anchored glob" \
    '[ $rc = 1 ] && grep -q "\".github\" is given only with a slash" <<<"$out" && grep -q "\".claude\" is given only with a slash" <<<"$out"'

d=$(fixture deny-case); fill "$d" 'c["deny_paths"] = [x.upper() for x in c["deny_paths"]]'
out=$(run "$d"); rc=$?
check "deny_paths names compare case-folded, as Maestro matches them (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-superset); fill "$d" 'c["deny_paths"] += ["secrets", "eslint.config.*", "docs/guards.md"]'
out=$(run "$d"); rc=$?
check "a superset deny_paths, an extra glob beside the literals included, passes (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-glob-for-literal); fill "$d" 'c["deny_paths"] = [x for x in c["deny_paths"] if not x.startswith("eslint.config.")] + ["eslint.config.*"]'
out=$(run "$d"); rc=$?
check "a glob never stands in for the literal names it would match" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \"eslint.config.js\"" <<<"$out"'

d=$(fixture denied-glob); printf 'go.mod\nfoo*.cfg\n' > "$d/.github/agent-denied-names"; fill "$d" 'c["deny_paths"].append("foo*.cfg")'
out=$(run "$d"); rc=$?
check "a required name holding a glob character fails closed, naming its line: the lane compares it literally" \
    '[ $rc = 1 ] && grep -q "agent-denied-names line 2" <<<"$out" && grep -q "foo\*.cfg" <<<"$out"'

d=$(fixture denied-malformed); printf 'go.mod\nsrc/x\n' > "$d/.github/agent-denied-names"; fill "$d"
out=$(run "$d"); rc=$?
check "a malformed agent-denied-names fails closed, as the boundary refuses it" \
    '[ $rc = 1 ] && grep -q "agent-denied-names line 2 is malformed" <<<"$out"'

d=$(fixture core-unclosed); fill "$d"
py -c '
import sys; p = sys.argv[1]; s = open(p).read()
i = s.index("DENY_CORE=("); j = s.index("\n)\n", i)
open(p, "w").write(s[:j] + "\n" + s[j + 3:])' "$d/.github/agent-write-boundary"
out=$(run "$d"); rc=$?
check "a DENY_CORE array that cannot be read fails closed, naming it" \
    '[ $rc = 1 ] && grep -q "DENY_CORE" <<<"$out" && grep -q "cannot be read" <<<"$out"'

d=$(fixture core-expansion); fill "$d"
py -c '
import sys; p = sys.argv[1]; s = open(p).read()
open(p, "w").write(s.replace("DENY_ANYWHERE=(\n", "DENY_ANYWHERE=(\n    \"$EXTRA\"\n", 1))' "$d/.github/agent-write-boundary"
out=$(run "$d"); rc=$?
check "a DENY_ANYWHERE entry holding an expansion fails closed" \
    '[ $rc = 1 ] && grep -q "DENY_ANYWHERE" <<<"$out" && grep -q "cannot be read" <<<"$out"'

d=$(fixture core-appended); fill "$d"
printf '\nDENY_CORE+=("extra")\n' >> "$d/.github/agent-write-boundary"
out=$(run "$d"); rc=$?
check "a DENY_CORE appended to elsewhere fails closed: its names are not all in the one definition" \
    '[ $rc = 1 ] && grep -q "DENY_CORE" <<<"$out" && grep -q "cannot be read" <<<"$out"'

# --- add_only_paths ------------------------------------------------------
d=$(fixture addonly-wrong); fill "$d" 'c["add_only_paths"] = ["db/migrations/*.sql"]'
out=$(run "$d"); rc=$?
check "add_only_paths not equal to <dir>*<suffix> per configured directory fails, naming the expected glob" \
    '[ $rc = 1 ] && grep -q "add_only_paths is missing \"db/migrations/\*.up.sql\"" <<<"$out" && grep -q "add_only_paths has \"db/migrations/\*.sql\"" <<<"$out"'

d=$(fixture addonly-uncovered)
printf 'src/\ntests/*.py\n' > "$d/.github/agent-allowed-paths"
fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py"]'
out=$(run "$d"); rc=$?
check "an add_only_paths entry no write_paths entry covers fails" \
    '[ $rc = 1 ] && grep -q "\"db/migrations/\*.up.sql\" is not covered by any write_paths entry" <<<"$out"'

d=$(fixture addonly-covered-wide)
printf 'src/\ntests/*.py\ndb/\n' > "$d/.github/agent-allowed-paths"
fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py", "db/**"]'
out=$(run "$d"); rc=$?
check "an add_only_paths entry inside a wider ** write_paths entry is covered (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture addonly-checksum)
printf 'db/migrations/  width=4  suffix=.txt  checksums=checksums.txt\n' > "$d/.github/agent-migrations"
fill "$d" 'c["add_only_paths"] = ["db/migrations/*.txt"]'
out=$(run "$d"); rc=$?
check "a checksum file an add_only_paths entry covers fails: it is appended to, never add-only" \
    '[ $rc = 1 ] && grep -q "db/migrations/checksums.txt" <<<"$out"'

d=$(fixture migrations-malformed); printf 'db/migrations  width=4\n' > "$d/.github/agent-migrations"; fill "$d"
out=$(run "$d"); rc=$?
check "a malformed agent-migrations fails closed, read by agent-migration-check's own parser" \
    '[ $rc = 1 ] && grep -q "agent-migrations" <<<"$out"'

# --- publish_checks ------------------------------------------------------
d=$(fixture checks-order); fill "$d" 'c["publish_checks"].reverse()'
out=$(run "$d"); rc=$?
check "publish_checks with the two required entries out of order fails, naming both" \
    '[ $rc = 1 ] && grep -q "publish_checks must start with" <<<"$out" && grep -q "agent-migration-renumber --worktree" <<<"$out"'

d=$(fixture checks-missing); fill "$d" 'c["publish_checks"] = c["publish_checks"][:1]'
out=$(run "$d"); rc=$?
check "publish_checks without the migration check fails" '[ $rc = 1 ] && grep -q "publish_checks must start with" <<<"$out"'

d=$(fixture checks-extra); fill "$d" 'c["publish_checks"] += ["scripts/check-api   ${MAESTRO_HEAD}", "scripts/lint-sql"]'
out=$(run "$d"); rc=$?
check "project checks after the two required ones pass, up to four in all (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture checks-five); fill "$d" 'c["publish_checks"] += ["a/b", "c/d", "e/f"]'
out=$(run "$d"); rc=$?
check "a fifth publish check fails: Maestro takes at most four" '[ $rc = 1 ] && grep -q "at most 4" <<<"$out"'

# --- version and the all-at-once report ----------------------------------
d=$(fixture version); fill "$d" 'c["version"] = True'
out=$(run "$d"); rc=$?
check "a version that is not the integer 1 fails" '[ $rc = 1 ] && grep -q "version" <<<"$out"'

d=$(fixture many); fill "$d" 'c["version"] = 2; c["write_paths"] = []; c["publish_checks"] = []; c["deny_paths"].remove(".github")'
out=$(run "$d"); rc=$?
check "every problem is reported at once" \
    '[ $rc = 1 ] && grep -q "version" <<<"$out" && grep -q "write_paths" <<<"$out" && grep -q "publish_checks" <<<"$out" && grep -q "deny_paths" <<<"$out"'

# --- allowlist lines Maestro would read differently ------------------------
# The lane matches a `dir/` line as a literal prefix, and reads `[!x]` as a
# negated class; Maestro reads both as path.Match globs, which would grant
# paths the lane refuses. Refused rather than translated.
d=$(fixture dir-glob); fill "$d"
printf 'packages/*/\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a directory line holding a glob character fails closed: the lane reads it literally" \
    '[ $rc = 1 ] && grep -q "packages/\*/" <<<"$out" && grep -q "cannot be translated" <<<"$out"'
d=$(fixture bang-class); fill "$d"
printf 'src/[!_]*.py\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a glob line with a [!…] class fails closed: Maestro reads ! literally and would grant more" \
    '[ $rc = 1 ] && grep -q "\[!_\]" <<<"$out" && grep -q "cannot be translated" <<<"$out"'
d=$(fixture posix-class); fill "$d"
printf 'src/[[:alpha:]]*.py\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a glob line with a POSIX [[:class:]] fails closed" '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
d=$(fixture caret-class); fill "$d" 'c["write_paths"].append("src/[^_]*.py")'
printf 'src/[^_]*.py\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a glob line with a [^…] class, negated in both, passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- placeholders left once the file is filled ------------------------------
d=$(fixture setup-placeholder); fill "$d" 'c["gate"]["setup"] = ["<install deps>"]; c["steps"]["gate"]["machine"] = "<machine>"'
out=$(run "$d"); rc=$?
check "a <…> placeholder left in a filled file fails, naming where: Maestro would load it and fail at run time" \
    '[ $rc = 1 ] && grep -q "gate.setup" <<<"$out" && grep -q "steps.gate.machine" <<<"$out"'

# --- a boundary array entry with an unquoted # ------------------------------
d=$(fixture core-hash); fill "$d"
py -c '
import sys; p = sys.argv[1]; s = open(p).read()
open(p, "w").write(s.replace("DENY_ANYWHERE=(\n", "DENY_ANYWHERE=(\n    foo#bar\n", 1))' "$d/.github/agent-write-boundary"
out=$(run "$d"); rc=$?
check "a boundary array line holding a # past its start fails closed: bash and the lexer would disagree" \
    '[ $rc = 1 ] && grep -q "DENY_ANYWHERE" <<<"$out" && grep -q "cannot be read" <<<"$out"'

# A `**` segment matches zero segments under Maestro and needs at least one
# under bash `case`; bash's [[=a=]] and [[.a.]] are classes path.Match does not
# know. Only the syntax both read alike translates; the rest fails closed.
d=$(fixture starstar); fill "$d"
printf 'src/**/test_*.py\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a glob line with an inner ** segment fails closed: Maestro lets it match no directory at all" \
    '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
d=$(fixture equiv-class); fill "$d"
printf 'src/[[=a=]]*.py\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a glob line with a [[=…=]] class fails closed" '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
d=$(fixture collating); fill "$d"
printf 'src/[[.a.]].txt\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a glob line with a [[.….]] collating symbol fails closed" '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
d=$(fixture star-seg); fill "$d" 'c["write_paths"] += ["src/*/test_*.py", "lib/**", "a/b?[^x]\\*.txt"]'
printf 'src/*/test_*.py\nlib/**\na/b?[^x]\\*.txt\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "globs of *, ?, [^…], a \\ escape and a trailing ** segment pass (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

# A last `**` also matches every FILE its prefix matches under Maestro: one
# bare path after a literal prefix, a whole set after a glob one.
d=$(fixture glob-then-starstar); fill "$d"
printf 'packages/*/**\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a last ** after a glob segment fails closed: Maestro would also grant every file the prefix matches" \
    '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
d=$(fixture star-starstar); fill "$d"
printf '*/**\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "*/** fails closed: Maestro would grant every root file" '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
# The lane strips ASCII whitespace only (tr -d [:space:] on bytes); a line
# holding other whitespace is a literal the lane keeps and the check refuses.
d=$(fixture nbsp); fill "$d"
printf 'src\xc2\xa0/\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "an allowlist line holding a no-break space fails closed, never read as the line without it" \
    '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'
d=$(fixture nonascii-class); fill "$d"
printf 'src/*[^\xc3\xa9]\n' >> "$d/.github/agent-allowed-paths"
out=$(run "$d"); rc=$?
check "a class holding a non-ASCII character fails closed: Go can match it mid-character" \
    '[ $rc = 1 ] && grep -q "cannot be translated" <<<"$out"'

# --- epic ----------------------------------------------------------------
d=$(fixture epic-missing); fill "$d" 'del c["epic"]'
out=$(run "$d"); rc=$?
check "a missing epic block fails: epics filed by /specify would be built as one issue" \
    '[ $rc = 1 ] && grep -q "epic" <<<"$out" && grep -q "built as one issue" <<<"$out"'

d=$(fixture epic-disabled); fill "$d" 'c["epic"]["enabled"] = False'
out=$(run "$d"); rc=$?
check "epic.enabled false fails" '[ $rc = 1 ] && grep -q "epic.enabled" <<<"$out"'

d=$(fixture epic-string-true); fill "$d" 'c["epic"]["enabled"] = "true"'
out=$(run "$d"); rc=$?
check "epic.enabled must be an exact boolean true, not the string" '[ $rc = 1 ] && grep -q "epic.enabled" <<<"$out"'

d=$(fixture epic-not-mapping); fill "$d" 'c["epic"] = True'
out=$(run "$d"); rc=$?
check "an epic that is not a mapping fails" '[ $rc = 1 ] && grep -q "epic must be a mapping" <<<"$out"'

d=$(fixture epic-missing-entry); fill "$d" 'c["epic"]["integrator_paths"] = ["src/routes/"]'
out=$(run "$d"); rc=$?
check "an integrator_paths missing a lane entry fails, naming it" \
    '[ $rc = 1 ] && grep -q "epic.integrator_paths is missing \"src/registry.ts\"" <<<"$out"'

d=$(fixture epic-extra); fill "$d" 'c["epic"]["integrator_paths"].append("lib/extra.ts")'
out=$(run "$d"); rc=$?
check "an extra integrator_paths entry fails, naming it" \
    '[ $rc = 1 ] && grep -q "epic.integrator_paths has \"lib/extra.ts\"" <<<"$out"'

d=$(fixture epic-glob); fill "$d" 'c["epic"]["integrator_paths"].append("src/*.ts")'
printf 'src/*.ts\n' >> "$d/.github/agent-integrator-paths"
out=$(run "$d"); rc=$?
check "a glob entry fails even when the lane file holds it: Maestro would refuse to load the file" \
    '[ $rc = 1 ] && grep -q "\"src/\*.ts\"" <<<"$out" && grep -q "Maestro" <<<"$out"'

d=$(fixture epic-bad-segment); fill "$d" 'c["epic"]["integrator_paths"].append("src/../x")'
printf 'src/../x\n' >> "$d/.github/agent-integrator-paths"
out=$(run "$d"); rc=$?
check "an entry with a .. segment fails" '[ $rc = 1 ] && grep -q "src/../x" <<<"$out"'

# Each of Maestro's refusals, isolated: the entry in both files, so only the
# grammar check can fail it.
for bad in 'src/{a}.ts' '/src/abs.ts' 'src/a`b.ts'; do
    d=$(fixture "epic-bad-$RANDOM")
    BAD="$bad" fill "$d" 'import os; c["epic"]["integrator_paths"].append(os.environ["BAD"])'
    printf '%s\n' "$bad" >> "$d/.github/agent-integrator-paths"
    out=$(run "$d"); rc=$?
    check "an integrator entry $bad fails even when the lane file holds it: Maestro would refuse it" \
        '[ $rc = 1 ] && grep -qF "$bad" <<<"$out" && grep -q "Maestro" <<<"$out"'
done
d=$(fixture epic-bom); fill "$d"
printf '\xef\xbb\xbf# shared registries\nsrc/registry.ts\nsrc/routes/\n' > "$d/.github/agent-integrator-paths"
out=$(run "$d"); rc=$?
check "a lane file starting with a byte-order mark is refused with that reason, not an invisible entry" \
    '[ $rc = 1 ] && grep -q "byte-order mark" <<<"$out"'

d=$(fixture epic-lane-file-missing); fill "$d"; rm "$d/.github/agent-integrator-paths"
out=$(run "$d"); rc=$?
check "an unreadable lane file refuses rather than compares" \
    '[ $rc = 1 ] && grep -q "refused" <<<"$out" && grep -q "agent-integrator-paths" <<<"$out"'

d=$(fixture epic-reader-missing); fill "$d"; rm "$d/.github/agent-issue-brief"
out=$(run "$d"); rc=$?
check "a lane reader that cannot be loaded refuses rather than compares" \
    '[ $rc = 1 ] && grep -q "refused" <<<"$out" && grep -q "agent-issue-brief" <<<"$out"'

d=$(fixture epic-lowered); fill "$d" 'c["epic"].update(max_lots=8, concurrency=2)'
out=$(run "$d"); rc=$?
check "lowering max_lots and concurrency still passes: Maestro allows only lowering" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- --doctor: the lines `make doctor` prints ----------------------------
doctor() { (cd / && python3 "$1/.github/scripts/maestro-config-check" --doctor) 2>&1; }
# PyYAML made unimportable without touching the script: a runner that blocks
# the module, then runs the script as __main__ (-I would ignore PYTHONPATH).
cat > "$TMP/no-yaml.py" <<'PY'
import runpy, sys
sys.modules["yaml"] = None
script = sys.argv[1]
sys.argv = [script] + sys.argv[2:]
runpy.run_path(script, run_name="__main__")
PY

d=$(fixture doc-absent); rm "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: no .maestro.yml is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$out" = "· no .maestro.yml — this project does not use Maestro (docs/maestro.md)" ]'

d=$(fixture doc-unfilled)
out=$(doctor "$d"); rc=$?
check "doctor: the unfilled template is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 1 ] && grep -q "^· .maestro.yml is the unfilled template" <<<"$out"'

d=$(fixture doc-empty-write); fill "$d" 'c["write_paths"] = []'
out=$(doctor "$d"); rc=$?
check "doctor: a filled file with empty write_paths prints a cross line, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml write_paths is empty — Maestro refuses it" <<<"$out"'

d=$(fixture doc-quiet-gaps); fill "$d" 'c["epic"].update(enabled=False, integrator_paths=[])'
out=$(doctor "$d"); rc=$?
check "doctor: empty integrator_paths, epic off and no ui_paths are three dot lines, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 3 ] && grep -q "^· .maestro.yml epic.integrator_paths is empty" <<<"$out" && grep -q "^· .maestro.yml epic.enabled is off" <<<"$out" && grep -q "^· .maestro.yml ui_paths is empty" <<<"$out" && ! grep -q "✗" <<<"$out"'

d=$(fixture doc-full); fill "$d" 'c["ui_paths"] = ["src/ui/"]'
out=$(doctor "$d"); rc=$?
check "doctor: a fully set file prints nothing, exit 0" '[ $rc = 0 ] && [ -z "$out" ]'

d=$(fixture doc-wrong-type); fill "$d" 'c["write_paths"] = "src/"; c["ui_paths"] = "src/ui/"'
out=$(doctor "$d"); rc=$?
check "doctor: a list held as a string counts as empty" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml write_paths is empty" <<<"$out" && grep -q "^· .maestro.yml ui_paths is empty" <<<"$out"'

d=$(fixture doc-bad-yaml); printf 'a: [unclosed\n' > "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: invalid YAML prints a cross line, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml cannot be read as YAML: " <<<"$out"'

d=$(fixture doc-empty); : > "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: an empty .maestro.yml says it is empty, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is empty$" <<<"$out"'

d=$(fixture doc-not-mapping); printf -- '- a\n- b\n' > "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: a YAML list is not a mapping, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is not a YAML mapping: " <<<"$out"'

d=$(fixture doc-no-yaml); fill "$d"
out=$(cd / && python3 "$TMP/no-yaml.py" "$d/.github/scripts/maestro-config-check" --doctor 2>&1); rc=$?
check "doctor: without PyYAML is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$out" = "· .maestro.yml not read: PyYAML missing" ]'
out=$(cd / && python3 "$TMP/no-yaml.py" "$d/.github/scripts/maestro-config-check" 2>&1); rc=$?
check "default mode without PyYAML still refuses with its own text, exit 1" \
    '[ $rc = 1 ] && grep -q "^maestro-config-check needs PyYAML" <<<"$out"'

d=$(fixture doc-default-unchanged)
out=$(run "$d"); rc=$?
check "default mode on the unfilled template is unchanged: the skip line" \
    '[ $rc = 0 ] && [ "$out" = "  skip maestro-config-check: .maestro.yml is the unfilled template (\`project\` is a placeholder), so its lists are not checked until it is filled in" ]'

echo "maestro-config-check: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
