#!/usr/bin/env bash
# Tests for maestro-config-check: an absent or unfilled .maestro.yml is a skip
# line that passes; a filled one passes only when it is a config Maestro will
# load and its deny_paths carry the write boundary's built-in core, and every
# problem is named at once with the fix. Each case runs in its own scratch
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

# The skeleton's seeded template, an owned copy: the repository's own .maestro.yml is
# the project's once seeded, so nothing here reads it as "the template".
TEMPLATE=$ROOT/.skeleton/seeded/maestro.yml

# A scratch repository: the real script, boundary, migration check and
# template, with a fixture migrations config. No lane list file: .maestro.yml
# is the one source of the path lists.
fixture() {
    local d=$TMP/$1
    mkdir -p "$d/.github/scripts"
    cp "$ROOT/.github/scripts/maestro-config-check" "$d/.github/scripts/"
    cp "$ROOT/.github/agent-write-boundary" "$ROOT/.github/agent-migration-check" "$d/.github/"
    cp "$TEMPLATE" "$d/.maestro.yml"
    mkdir -p "$d/.skeleton/maestro"; cp "$ROOT/.skeleton/maestro/schema.json" "$d/.skeleton/maestro/"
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
check "no .maestro.yml at the root is one skip line that passes, in the conditional wording" \
    '[ $rc = 0 ] && grep -q "^  skip maestro-config-check: no .maestro.yml at the root: no repo config at this commit; if the project uses Maestro, Maestro holds it" <<<"$out" && [ "$(wc -l <<<"$out")" -eq 1 ]'

# only a MISSING entry skips: a directory, a dangling symlink and a symlink to a file are errors, in both modes
d=$(fixture entry-dir); rm "$d/.maestro.yml"; mkdir "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "a .maestro.yml directory is an error, not a skip (must remain refused)" '[ $rc = 1 ] && ! grep -q skip <<<"$out" && grep -q "not a regular file" <<<"$out"'
d=$(fixture entry-dangling); rm "$d/.maestro.yml"; ln -s nowhere "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "a dangling .maestro.yml symlink is an error, not a skip" '[ $rc = 1 ] && grep -q "symlink" <<<"$out"'
d=$(fixture entry-symlink); mv "$d/.maestro.yml" "$d/real.yml"; ln -s real.yml "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "a .maestro.yml symlink to a file is an error" '[ $rc = 1 ] && grep -q "symlink" <<<"$out"'

d=$(fixture unfilled)
out=$(run "$d"); rc=$?
check "the unfilled template is one skip line that passes, though the fixture's lists differ from it" \
    '[ $rc = 0 ] && grep -q "^  skip maestro-config-check: .maestro.yml is the unfilled template" <<<"$out" && [ "$(wc -l <<<"$out")" -eq 1 ]'

# --- gate.command beside gate.skip_when_checked_by ------------------------
# A scratch repository with .skeleton/project.json holding $2 as its gate block, and gate.command $3.
appgate() {
    local d; d=$(fixture "$1"); fill "$d" "c[\"gate\"][\"command\"] = $3"
    if [ -n "$2" ]; then mkdir -p "$d/.skeleton"; printf '{"version": 3, "gate": %s}\n' "$2" > "$d/.skeleton/project.json"; fi
    echo "$d"
}
SKIPSET='{"skip_when_checked_by": {"app_id": 1, "check": "gate"}}'
d=$(appgate app-gate '' '"make gate"'); out=$(run "$d"); rc=$?
check "no project.json: gate.command is not looked at" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(appgate app-unset '{"skip_tested_tree": true}' '"make gate"'); out=$(run "$d"); rc=$?
check "skip_when_checked_by unset: make gate stays allowed" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(appgate app-null '{"skip_when_checked_by": null}' '"make gate"'); out=$(run "$d"); rc=$?
check "skip_when_checked_by null: make gate stays allowed" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(appgate app-all "$SKIPSET" '"make all"'); out=$(run "$d"); rc=$?
check "skip_when_checked_by set with make all passes" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(appgate app-gate-set "$SKIPSET" '"make gate"'); out=$(run "$d"); rc=$?
check "skip_when_checked_by set with make gate is refused, naming the command" \
    '[ $rc = 1 ] && grep -q "gate.command is \"make gate\"" <<<"$out"'
check "…says why and both ways out" \
    'grep -q "harness-linux and iac" <<<"$out" && grep -q "exactly .make all. in .maestro.yml" <<<"$out" && grep -q "remove gate.skip_when_checked_by" <<<"$out"'
for variant in '"make  all"' '"make all -j4"' '" make all"' '""' 'None' '5' '["make all"]'; do
    d=$(appgate app-variant "$SKIPSET" "$variant"); out=$(run "$d"); rc=$?
    check "skip_when_checked_by set with gate.command $variant is refused" '[ $rc = 1 ] && grep -q "gate.command is " <<<"$out"'
done
d=$(appgate app-nokey "$SKIPSET" 'None'); fill "$d" 'del c["gate"]["command"]'; out=$(run "$d"); rc=$?
check "skip_when_checked_by set with no gate.command key is refused" '[ $rc = 1 ] && grep -q "gate.command is missing" <<<"$out"'
d=$(appgate app-bad-json '' '"make gate"'); mkdir -p "$d/.skeleton"; echo '{not json' > "$d/.skeleton/project.json"
out=$(run "$d"); rc=$?
check "a malformed project.json reads as unset and does not crash the check" '[ $rc = 0 ] || { echo "$out"; false; }'
for var in MAKEFLAGS GNUMAKEFLAGS MFLAGS MAKEFILES PARALLEL SKELETON_HARNESS_JOB GITHUB_ACTIONS; do
    d=$(appgate "app-env-$var" "$SKIPSET" '"make all"'); fill "$d" "c[\"gate\"][\"env\"] = {\"$var\": \"PARALLEL=lint\"}"
    out=$(run "$d"); rc=$?
    check "skip_when_checked_by set, make all with gate.env $var is refused (it can narrow make all)" \
        '[ $rc = 1 ] && grep -q "gate.env" <<<"$out" && grep -q "harness-linux and iac" <<<"$out"'
done
d=$(appgate app-env-ok "$SKIPSET" '"make all"'); fill "$d" 'c["gate"]["env"] = {"TZ": "UTC", "CI": "1"}'; out=$(run "$d"); rc=$?
check "skip_when_checked_by set, make all with an unrelated gate.env stays allowed" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(appgate app-env-unset "" '"make all"'); fill "$d" 'c["gate"]["env"] = {"MAKEFLAGS": "PARALLEL=lint"}'; out=$(run "$d"); rc=$?
check "skip_when_checked_by unset: gate.env MAKEFLAGS is not looked at" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(appgate app-bad-bytes '' '"make gate"'); mkdir -p "$d/.skeleton"; printf '\xe9' > "$d/.skeleton/project.json"
out=$(run "$d"); rc=$?
check "an unreadable project.json is a problem of its own, refused (fail closed), not an abort of every check" \
    '[ $rc = 1 ] && grep -q "project.json" <<<"$out" && ! grep -q "nothing was checked" <<<"$out"'
d=$(appgate app-literal "$SKIPSET" '"make all\n"'); out=$(run "$d"); rc=$?
check "a command with a trailing newline is refused and the message shows the newline escaped" \
    '[ $rc = 1 ] && grep -qF "make all\n" <<<"$out"'
d=$(appgate app-nomaestro "$SKIPSET" '"make gate"'); rm "$d/.maestro.yml"; out=$(run "$d"); rc=$?
check "no .maestro.yml with skip_when_checked_by set: nothing to verify" '[ $rc = 0 ]'

# --- the shipped template ------------------------------------------------
cat > "$TMP/shape.py" <<'PY'
import sys, yaml
c = yaml.safe_load(open(sys.argv[1]))
known = {"version", "project", "repo", "claude_code_version", "workdir", "image_family", "gate", "qa",
         "steps", "epic", "write_paths", "deny_paths", "add_only_paths", "publish_checks", "caps", "cross_family_review",
         "conflicts", "merge", "prompt_profile"}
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
# No file holds (docs/agent-loop.md § No file holds): an overlapping issue is admitted and its conflict left to
# the resync, which runs only under conflicts: resolve, and that needs steps.resolve.
if c.get("merge") != {"hold_files": False}:
    problems.append("merge is not exactly hold_files: false")
if c.get("conflicts") != "resolve" or "resolve" not in steps:
    problems.append("conflicts: resolve and steps.resolve do not go together")
if c.get("prompt_profile") != "generic":
    problems.append("prompt_profile is not generic")
if c.get("cross_family_review") != {"enabled": False}:
    problems.append("cross_family_review is not disabled")
for k in ("write_paths", "deny_paths", "add_only_paths", "publish_checks"):
    if not isinstance(c.get(k), list):
        problems.append("%s is not a list" % k)
print("\n".join(problems))
sys.exit(1 if problems else 0)
PY
out=$(py "$TMP/shape.py" "$TEMPLATE" 2>&1); rc=$?
check "the shipped template parses, pins version 1, and carries every key Maestro requires and no other" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# In the skeleton itself .maestro.yml is still the template, so it must equal its owned copy;
# a project's file is its own and is never compared.
if bash "$HERE/is-skeleton" "$ROOT"; then
    check "the skeleton's own .maestro.yml is identical to the owned seeded template" \
        'cmp -s "$ROOT/.maestro.yml" "$TEMPLATE"'
fi

d=$(fixture shipped)
cp "$ROOT/.skeleton/seeded/agent-migrations" "$d/.github/agent-migrations"
py -c '
import sys, yaml
p = sys.argv[1]; c = yaml.safe_load(open(p))
c.update(project="demo", repo="o/demo", claude_code_version="2.1.296",
         workdir="/opt/work/demo", image_family="maestro-sandbox-demo")
c["gate"]["setup"] = ["make setup"]; c["steps"]["gate"]["machine"] = "c3d-standard-16"
c["write_paths"] = ["src/**"]
c["epic"]["integrator_paths"] = ["src/registry.ts"]
yaml.safe_dump(c, open(p, "w"), sort_keys=False)' "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "the shipped template, filled in with only its own lists, passes with no lane file beside it" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- a filled file -------------------------------------------------------
d=$(fixture ok); fill "$d"
out=$(run "$d"); rc=$?
check "a filled file passes with no lane list file in the tree" '[ $rc = 0 ] && grep -q "ok" <<<"$out" || { echo "$out"; false; }'
check "…and its message does not speak of the lane" '! grep -qi "lane" <<<"$out"'

d=$(fixture write-empty); fill "$d" 'c["write_paths"] = []'
out=$(run "$d"); rc=$?
check "an empty write_paths fails once, by the schema's minItems: Maestro refuses it" \
    '[ $rc = 1 ] && [ "$(grep -c "^  - write_paths:" <<<"$out")" -eq 1 ] && grep -q "write_paths: needs at least 1 entries" <<<"$out"'

d=$(fixture write-string); fill "$d" 'c["write_paths"] = "src/"'
out=$(run "$d"); rc=$?
check "a write_paths that is not a list fails once, by the schema's type" \
    '[ $rc = 1 ] && [ "$(grep -c "^  - write_paths:" <<<"$out")" -eq 1 ] && grep -q "write_paths: must be array" <<<"$out"'

# The vendored enum is pinned, never spelled value by value: a re-vendor that brings a project-named profile back fails here.
check "the vendored schema's prompt_profile enum is exactly empty, generic, null, in that order" \
    'python3 -I -c '"'"'import json,sys; e=json.load(open(sys.argv[1]))["properties"]["prompt_profile"]["enum"]; sys.exit(0 if e == ["", "generic", None] and [type(v) for v in e] == [str, str, type(None)] else 1)'"'"' "$ROOT/.skeleton/maestro/schema.json"'

d=$(fixture profile-bogus); fill "$d" 'c["prompt_profile"] = "bogus"'
out=$(run "$d"); rc=$?
check "a prompt_profile outside the enum is refused, naming the three accepted values" \
    '[ $rc = 1 ] && grep -qF "prompt_profile: must be one of \"\", \"generic\", null" <<<"$out"'

d=$(fixture profile-empty); fill "$d" 'c["prompt_profile"] = ""'
out=$(run "$d"); rc=$?
check "an empty prompt_profile passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture profile-generic); fill "$d" 'c["prompt_profile"] = "generic"'
out=$(run "$d"); rc=$?
check "a generic prompt_profile passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-core); fill "$d" 'c["deny_paths"] = [x for x in c["deny_paths"] if x not in (".github", "skeleton.mk")]'
out=$(run "$d"); rc=$?
check "deny_paths missing a DENY_ANYWHERE or DENY_CORE name fails, naming each" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \".github\"" <<<"$out" && grep -q "deny_paths is missing \"skeleton.mk\"" <<<"$out"'
check "…and says why: Maestro's publisher knows only deny_paths" 'grep -q "Maestro" <<<"$out"'

d=$(fixture deny-skeleton-dir); fill "$d" 'c["deny_paths"].remove(".skeleton")'
out=$(run "$d"); rc=$?
check "the boundary's .skeleton/ core entry is required as the bare name .skeleton" \
    '[ $rc = 1 ] && grep -q "deny_paths is missing \".skeleton\"" <<<"$out"'

d=$(fixture deny-self); fill "$d" 'c["deny_paths"].remove(".maestro.yml")'
out=$(run "$d"); rc=$?
check "deny_paths missing .maestro.yml itself fails, reported once" \
    '[ $rc = 1 ] && [ "$(grep -c "deny_paths is missing \".maestro.yml\"" <<<"$out")" -eq 1 ]'

d=$(fixture deny-slash); fill "$d" 'c["deny_paths"] = [".github/" if x == ".github" else ("x/.claude" if x == ".claude" else x) for x in c["deny_paths"]]'
out=$(run "$d"); rc=$?
check "a required name given only in slash form fails: Maestro reads it as a root-anchored glob" \
    '[ $rc = 1 ] && grep -q "\".github\" is given only with a slash" <<<"$out" && grep -q "\".claude\" is given only with a slash" <<<"$out"'

d=$(fixture deny-case); fill "$d" 'c["deny_paths"] = [x.upper() for x in c["deny_paths"]]'
out=$(run "$d"); rc=$?
check "deny_paths names compare folded, as Maestro matches them (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-superset); fill "$d" 'c["deny_paths"] += ["secrets", "eslint.config.*", "docs/guards.md"]'
out=$(run "$d"); rc=$?
check "extra deny_paths entries that are valid names and globs pass (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-extra-bad-glob); fill "$d" 'c["deny_paths"] += ["x/[unclosed"]'
out=$(run "$d"); rc=$?
check "an extra deny_paths entry that is not a valid glob fails, naming key, entry and reason: Maestro refuses the whole file" \
    '[ $rc = 1 ] && grep -q "deny_paths: \"x/\[unclosed\" is not a glob Maestro accepts" <<<"$out"'

# --- glob validity: Maestro's validGlob on every list -------------------------
for case in 'write_paths|src/' 'write_paths|lib/{a,b}/**' 'write_paths|x/[bad' 'ui_paths|src/ui/' 'add_only_paths|db/{a}/*.sql'; do
    key=${case%%|*}; entry=${case#*|}
    d=$(fixture "glob-$RANDOM")
    K=$key E=$entry fill "$d" 'import os; c[os.environ["K"]] = c[os.environ["K"]] + [os.environ["E"]] if os.environ["K"] != "ui_paths" else [os.environ["E"]]'
    out=$(run "$d"); rc=$?
    check "$key entry $entry fails, naming the key and the entry" \
        '[ $rc = 1 ] && grep -qF "$key: \"$entry\" is not a glob Maestro accepts" <<<"$out"'
done

d=$(fixture glob-ok); fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py", "db/migrations/**"]; c["ui_paths"] = ["src/ui/**"]'
out=$(run "$d"); rc=$?
check "valid globs in write_paths and ui_paths pass (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture deny-project-names); fill "$d" 'c["deny_paths"] = [x for x in c["deny_paths"] if x != "go.mod"]'
out=$(run "$d"); rc=$?
check "a deny name the lane list used to carry is no longer required (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

# --- add_only_paths ------------------------------------------------------
d=$(fixture addonly-wrong); fill "$d" 'c["add_only_paths"] = ["db/migrations/*.sql"]'
out=$(run "$d"); rc=$?
check "add_only_paths not equal to <dir>*<suffix> per configured directory fails, naming the expected glob" \
    '[ $rc = 1 ] && grep -q "add_only_paths is missing \"db/migrations/\*.up.sql\"" <<<"$out" && grep -q "add_only_paths has \"db/migrations/\*.sql\"" <<<"$out"'

d=$(fixture addonly-uncovered)
fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py"]'
out=$(run "$d"); rc=$?
check "an add_only_paths entry no write_paths entry covers fails" \
    '[ $rc = 1 ] && grep -q "\"db/migrations/\*.up.sql\" is not covered by any write_paths entry" <<<"$out"'

d=$(fixture addonly-covered-wide)
fill "$d" 'c["write_paths"] = ["src/**", "tests/*.py", "db/**"]'
out=$(run "$d"); rc=$?
check "an add_only_paths entry inside a wider ** write_paths entry is covered (must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

for wp in '"*.sql"' '"*"'; do
    d=$(fixture "addonly-slashless-$RANDOM")
    fill "$d" "c[\"write_paths\"] = [$wp]"
    out=$(run "$d"); rc=$?
    check "write_paths [$wp] does not cover db/migrations/ (Maestro root-anchors a slashless glob)" \
        '[ $rc = 1 ] && grep -q "is not covered by any write_paths entry" <<<"$out"'
done

d=$(fixture addonly-covered-sql)
fill "$d" 'c["write_paths"] = ["db/migrations/*.sql"]'
out=$(run "$d"); rc=$?
check "write_paths db/migrations/*.sql covers the migrations (must remain allowed)" \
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

# --- merge.required_checks: gate.yml's make all hands the harness to make harness
d=$(fixture queue-all-only); fill "$d" 'c["merge"] = {"mode": "queue", "required_checks": ["make all", "action pins"], "ready": "on_consent"}'
out=$(run "$d"); rc=$?
check "a queue requiring make all but not make harness fails: the harness would go ungated" \
    '[ $rc = 1 ] && grep -q "names \`make all\` but not \`make harness\`" <<<"$out"'
d=$(fixture queue-legs); fill "$d" 'c["merge"] = {"mode": "queue", "required_checks": ["gate-shard (unit)", "gate-shard (lint)", "action pins"], "ready": "on_consent"}'
out=$(run "$d"); rc=$?
check "a queue requiring gate-shard legs but not make harness fails too: each leg hands the harness off" \
    '[ $rc = 1 ] && grep -q "gate-shard (unit)" <<<"$out" && grep -q "but not \`make harness\`" <<<"$out"'
d=$(fixture queue-both); fill "$d" 'c["merge"] = {"mode": "queue", "required_checks": ["make all", "gate-shard (unit)", "make harness", "action pins"], "ready": "on_consent"}'
out=$(run "$d"); rc=$?
check "a queue requiring both passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture queue-off); fill "$d" 'c["merge"] = {"mode": "off", "required_checks": ["make all"]}'
out=$(run "$d"); rc=$?
check "merge.mode off, no queue gating anything, passes with make all alone (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture queue-own); fill "$d" 'c["merge"] = {"mode": "queue", "required_checks": ["harness", "lint", "test"], "ready": "on_consent"}'
out=$(run "$d"); rc=$?
check "a queue on the project's own job names, no make all, passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- merge.mode queue beside release_tags.skip_pull_requests -------------
# A scratch repository with merge $2 and .skeleton/project.json holding $3 verbatim (none when empty).
tagsonly() {
    local d; d=$(fixture "$1"); fill "$d" "c[\"merge\"] = $2"
    if [ -n "$3" ]; then mkdir -p "$d/.skeleton"; printf '%s\n' "$3" > "$d/.skeleton/project.json"; fi
    echo "$d"
}
QUEUE='{"mode": "queue", "ready": "on_consent"}'
TAGSON='{"version": 3, "release_tags": {"skip_default_branch_push": true, "skip_pull_requests": true}}'
d=$(tagsonly tagsonly-queue "$QUEUE" "$TAGSON"); out=$(run "$d"); rc=$?
check "a queue beside release_tags.skip_pull_requests true is refused" \
    '[ $rc = 1 ] && grep -q "merge.mode is queue, but .skeleton/project.json sets release_tags.skip_pull_requests" <<<"$out"'
check "…says why and both ways out" \
    'grep -q "no skeleton/local-gate status covers" <<<"$out" && grep -q "Set merge.mode off in .maestro.yml" <<<"$out" && grep -q "docs/release-tags.md § Tags only, with a merge lock" <<<"$out"'
d=$(tagsonly tagsonly-false "$QUEUE" '{"version": 3, "release_tags": {"skip_pull_requests": false}}'); out=$(run "$d"); rc=$?
check "a queue with skip_pull_requests false passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
for raw in '"true"' '1' 'null'; do
    d=$(tagsonly tagsonly-raw "$QUEUE" "{\"version\": 3, \"release_tags\": {\"skip_pull_requests\": $raw}}"); out=$(run "$d"); rc=$?
    check "a queue with skip_pull_requests $raw (not raw JSON true) passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
done
d=$(tagsonly tagsonly-nofile "$QUEUE" ''); out=$(run "$d"); rc=$?
check "a queue with no project.json passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(tagsonly tagsonly-off '{"mode": "off"}' "$TAGSON"); out=$(run "$d"); rc=$?
check "merge.mode off with skip_pull_requests true passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(tagsonly tagsonly-badjson "$QUEUE" '{not json'); out=$(run "$d"); rc=$?
check "a queue with a malformed project.json reads as unset and passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(tagsonly tagsonly-bytes "$QUEUE" ''); mkdir -p "$d/.skeleton"; printf '\xe9' > "$d/.skeleton/project.json"
out=$(run "$d"); rc=$?
check "a queue with an unreadable project.json is a problem naming it, other checks kept" \
    '[ $rc = 1 ] && grep -q "project.json" <<<"$out" && grep -q "cannot tell whether release_tags.skip_pull_requests is set" <<<"$out" && ! grep -q "nothing was checked" <<<"$out"'
d=$(tagsonly tagsonly-bytes-more '{"mode": "queue", "required_checks": ["make all"], "ready": "on_consent"}' ''); mkdir -p "$d/.skeleton"; printf '\xe9' > "$d/.skeleton/project.json"
out=$(run "$d"); rc=$?
check "…and the other merge problem is still reported beside it" \
    '[ $rc = 1 ] && grep -q "project.json" <<<"$out" && grep -q "cannot tell whether release_tags.skip_pull_requests is set" <<<"$out" && grep -q "but not .make harness." <<<"$out"'

# --- merge.mode queue lands only on consent: merge.ready must be on_consent ---
# AGENTS.md § Autonomous agent: Maestro merges only on maestro:merge too, and the queue's default (ready: now) lands without it.
READY_REFUSED='grep -q "merge.ready" <<<"$out" && grep -q "without the maestro:merge label" <<<"$out" && grep -q "AGENTS.md § Autonomous agent" <<<"$out" && grep -q "merge.ready: on_consent" <<<"$out"'
d=$(fixture ready-absent); fill "$d" 'c["merge"] = {"mode": "queue", "required_checks": ["make harness"]}'
out=$(run "$d"); rc=$?
check "a queue with merge.ready absent is refused, naming why and the fix" "[ \$rc = 1 ] && $READY_REFUSED"
for value in '"now"' '""' None; do
    d=$(fixture ready-default); fill "$d" "c[\"merge\"] = {\"mode\": \"queue\", \"required_checks\": [\"make harness\"], \"ready\": $value}"
    out=$(run "$d"); rc=$?
    check "a queue with merge.ready $value (the default, a merge with no maestro:merge) is refused" "[ \$rc = 1 ] && $READY_REFUSED"
done
d=$(fixture ready-consent); fill "$d" 'c["merge"] = {"mode": "queue", "required_checks": ["make harness"], "ready": "on_consent"}'
out=$(run "$d"); rc=$?
check "a queue with merge.ready on_consent passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture ready-off); fill "$d" 'c["merge"] = {"mode": "off", "ready": "now"}'
out=$(run "$d"); rc=$?
check "merge.mode off with ready now passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture ready-off-consent); fill "$d" 'c["merge"] = {"mode": "off", "ready": "on_consent"}'
out=$(run "$d"); rc=$?
check "merge.mode off with ready on_consent is refused for the schema's rule alone, never for this one (must remain allowed)" \
    '! grep -q "without the maestro:merge label" <<<"$out"'
d=$(fixture ready-noblock); out=$(run "$d"); rc=$?
check "no merge block passes (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- version and the all-at-once report ----------------------------------
d=$(fixture version); fill "$d" 'c["version"] = True'
out=$(run "$d"); rc=$?
check "a version that is not the integer 1 fails" '[ $rc = 1 ] && grep -q "version" <<<"$out"'

d=$(fixture many); fill "$d" 'c["version"] = 2; c["write_paths"] = []; c["publish_checks"] = []; c["deny_paths"].remove(".github")'
out=$(run "$d"); rc=$?
check "every problem is reported at once" \
    '[ $rc = 1 ] && grep -q "version" <<<"$out" && grep -q "write_paths" <<<"$out" && grep -q "publish_checks" <<<"$out" && grep -q "deny_paths" <<<"$out"'

# --- placeholders left once the file is filled ------------------------------
d=$(fixture setup-placeholder); fill "$d" 'c["gate"]["setup"] = ["<install deps>"]; c["steps"]["gate"]["machine"] = "<machine>"'
out=$(run "$d"); rc=$?
check "a <…> placeholder left in a filled file fails, naming where: Maestro would load it and fail at run time" \
    '[ $rc = 1 ] && grep -q "gate.setup" <<<"$out" && grep -q "steps.gate.machine" <<<"$out"'

# --- epic ----------------------------------------------------------------
FIX='add epic.integrator_paths to .maestro.yml (the template carries the block)'
d=$(fixture epic-missing); fill "$d" 'del c["epic"]'
out=$(run "$d"); rc=$?
check "a missing epic block fails, with spec-audit's own fix sentence" \
    '[ $rc = 1 ] && grep -qF "$FIX" <<<"$out" && grep -q "built as one issue" <<<"$out"'

d=$(fixture epic-no-integrator); fill "$d" 'del c["epic"]["integrator_paths"]'
out=$(run "$d"); rc=$?
check "an epic with no integrator_paths key fails, with the same fix sentence" '[ $rc = 1 ] && grep -qF "$FIX" <<<"$out"'

d=$(fixture epic-integrator-string); fill "$d" 'c["epic"]["integrator_paths"] = "src/registry.ts"'
out=$(run "$d"); rc=$?
check "an integrator_paths that is not a list of strings fails" '[ $rc = 1 ] && grep -q "epic.integrator_paths: must be array or null" <<<"$out"'

d=$(fixture epic-empty-list); fill "$d" 'c["epic"]["integrator_paths"] = []'
out=$(run "$d"); rc=$?
check "an empty integrator_paths list passes: the template ships one (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture epic-disabled); fill "$d" 'c["epic"]["enabled"] = False'
out=$(run "$d"); rc=$?
check "epic.enabled false fails" '[ $rc = 1 ] && grep -q "epic.enabled" <<<"$out"'

d=$(fixture epic-string-true); fill "$d" 'c["epic"]["enabled"] = "true"'
out=$(run "$d"); rc=$?
check "epic.enabled must be an exact boolean true, not the string: one line, the schema's" \
    '[ $rc = 1 ] && [ "$(grep -c epic.enabled <<<"$out")" -eq 1 ] && grep -q "epic.enabled: must be boolean or null" <<<"$out"'

# yaml.v3 reads the YAML 1.1 bool words into a typed bool field, and a string field keeps them as text.
d=$(fixture bool-word-on); fill "$d" 'c["epic"]["enabled"] = "ON"; c["openrouter"] = {"zdr": "YES", "model": "m/x"}'
sed -i.bak -e "s/enabled: 'ON'/enabled: on/" -e "s/zdr: 'YES'/zdr: yes/" "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "an unquoted on in epic.enabled and yes in openrouter.zdr are the booleans (yaml.v3 typed bool; must remain allowed)" \
    'grep -q "enabled: on$" "$d/.maestro.yml" && grep -q "zdr: yes$" "$d/.maestro.yml" && [ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture bool-word-off-null-type); fill "$d" 'c["cross_family_review"] = {"enabled": "off"}'
sed -i.bak "s/enabled: 'off'/enabled: off/" "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "an unquoted off in a boolean-or-null field is the boolean (must remain allowed)" \
    'grep -q "enabled: off$" "$d/.maestro.yml" && [ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture bool-word-epic-off); fill "$d" 'c["epic"]["enabled"] = "off"'
sed -i.bak "s/enabled: 'off'/enabled: off/" "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "epic.enabled off is the boolean false and fails as epic off" '[ $rc = 1 ] && grep -q "epic.enabled must be true" <<<"$out"'
d=$(fixture bool-word-maybe); fill "$d" 'c["epic"]["enabled"] = "maybe"'
out=$(run "$d"); rc=$?
check "epic.enabled maybe is refused" '[ $rc = 1 ] && grep -q "epic.enabled: must be boolean or null" <<<"$out"'

d=$(fixture epic-not-mapping); fill "$d" 'c["epic"] = True'
out=$(run "$d"); rc=$?
check "an epic that is not a mapping fails" '[ $rc = 1 ] && [ "$(grep -c "epic" <<<"$out")" -eq 1 ] && grep -q "epic: must be object or null" <<<"$out"'

d=$(fixture epic-max-lots); fill "$d" 'c["epic"]["max_lots"] = 17'
out=$(run "$d"); rc=$?
check "epic.max_lots above Maestro's maximum fails" '[ $rc = 1 ] && grep -q "epic.max_lots" <<<"$out"'

d=$(fixture epic-concurrency); fill "$d" 'c["epic"]["concurrency"] = 10'
out=$(run "$d"); rc=$?
check "epic.concurrency above Maestro's maximum (9) fails once, by the schema" \
    '[ $rc = 1 ] && [ "$(grep -c epic.concurrency <<<"$out")" -eq 1 ] && grep -q "epic.concurrency: must be at most 9" <<<"$out"'
for n in 8 9; do
    d=$(fixture "epic-concurrency-$n"); fill "$d" "c[\"epic\"][\"concurrency\"] = $n"
    out=$(run "$d"); rc=$?
    check "epic.concurrency $n is accepted" '[ $rc = 0 ] || { echo "$out"; false; }'
done
d=$(fixture epic-max-lots-16); fill "$d" 'c["epic"]["max_lots"] = 16'
out=$(run "$d"); rc=$?
check "epic.max_lots 16 is accepted" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture epic-no-schema); fill "$d" 'c["epic"].update(max_lots=17, concurrency=9)'; rm -r "$d/.skeleton/maestro"
out=$(run "$d"); rc=$?
check "without the schema the run exits 2 and says so: there is no built-in fallback" \
    '[ $rc = 2 ] && grep -q "schema.json is unreadable" <<<"$out" && grep -q "nothing was checked" <<<"$out"'
d=$(fixture epic-schema-lower); fill "$d" 'c["epic"].update(concurrency=6)'
sed -i.bak 's/"maximum": 9/"maximum": 5/' "$d/.skeleton/maestro/schema.json"
out=$(run "$d"); rc=$?
check "the maxima follow the schema: a schema capping concurrency at 5 refuses 6" '[ $rc = 1 ] && grep -q "epic.concurrency: must be at most 5" <<<"$out"'

d=$(fixture epic-bad-schema); fill "$d" 'c["epic"].update(max_lots=17, concurrency=9)'
printf '{ not json' > "$d/.skeleton/maestro/schema.json"
out=$(run "$d"); rc=$?
check "a malformed schema exits 2, never a pass" \
    '[ $rc = 2 ] && grep -q "schema.json is unreadable" <<<"$out"'
d=$(fixture epic-schema-str-max); fill "$d" 'c["epic"].update(concurrency=6)'
sed -i.bak 's/"maximum": 9/"maximum": "5"/' "$d/.skeleton/maestro/schema.json"
out=$(run "$d"); rc=$?
check "a schema maximum that is not a number exits 2: the maxima are the schema's alone" \
    '[ $rc = 2 ] && grep -q "maximum is not a number" <<<"$out"'

d=$(fixture epic-glob); fill "$d" 'c["epic"]["integrator_paths"].append("src/*.ts")'
out=$(run "$d"); rc=$?
check "a glob integrator entry fails: Maestro would refuse to load the file" \
    '[ $rc = 1 ] && grep -q "\"src/\*.ts\"" <<<"$out" && grep -q "Maestro" <<<"$out"'

d=$(fixture epic-bad-segment); fill "$d" 'c["epic"]["integrator_paths"].append("src/../x")'
out=$(run "$d"); rc=$?
check "an entry with a .. segment fails" '[ $rc = 1 ] && grep -q "src/../x" <<<"$out"'

for bad in 'src/{a}.ts' '/src/abs.ts' 'src/a`b.ts'; do
    d=$(fixture "epic-bad-$RANDOM")
    BAD="$bad" fill "$d" 'import os; c["epic"]["integrator_paths"].append(os.environ["BAD"])'
    out=$(run "$d"); rc=$?
    check "an integrator entry $bad fails: Maestro would refuse it" \
        '[ $rc = 1 ] && grep -qF "$bad" <<<"$out" && grep -q "Maestro" <<<"$out"'
done

d=$(fixture epic-lowered); fill "$d" 'c["epic"].update(max_lots=8, concurrency=2)'
out=$(run "$d"); rc=$?
check "lowering max_lots and concurrency still passes: Maestro allows only lowering" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- importing the module: spec-audit loads integrator_entry_problem by path --
cat > "$TMP/import.py" <<PY
import importlib.machinery, importlib.util, sys
sys.modules["yaml"] = None
loader = importlib.machinery.SourceFileLoader("mcc", "$ROOT/.github/scripts/maestro-config-check")
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)
assert m.integrator_entry_problem("src/*.ts")
assert m.integrator_entry_problem("src/registry.ts") is None
assert m.INTEGRATOR_REFUSED
PY
out=$(cd / && python3 "$TMP/import.py" 2>&1); rc=$?
check "importing the module by path needs no PyYAML and runs nothing (spec-audit's use)" \
    '[ $rc = 0 ] && [ -z "$out" ] || { echo "$out"; false; }'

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
    '[ $rc = 0 ] && [ "$out" = "· no .maestro.yml — no repo config at this commit; if the project uses Maestro, Maestro holds it (docs/agent-loop.md)" ]'
check "maestro-config-check names no docs/maestro.md" \
    '! grep -q "docs/maestro\.md" "$ROOT/.github/scripts/maestro-config-check"'

# only a MISSING entry skips in doctor mode too
d=$(fixture doc-entry-dir); rm "$d/.maestro.yml"; mkdir "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: a .maestro.yml directory is an error, not the no-repo-config line" '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is not a regular file" <<<"$out"'
d=$(fixture doc-entry-dangling); rm "$d/.maestro.yml"; ln -s nowhere "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: a dangling .maestro.yml symlink is an error" '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is a symlink" <<<"$out"'
d=$(fixture doc-entry-symlink); mv "$d/.maestro.yml" "$d/real.yml"; ln -s real.yml "$d/.maestro.yml"
out=$(doctor "$d"); rc=$?
check "doctor: a .maestro.yml symlink to a file is an error" '[ $rc = 1 ] && grep -q "^✗ .maestro.yml is a symlink" <<<"$out"'

d=$(fixture doc-unfilled)
out=$(doctor "$d"); rc=$?
check "doctor: the unfilled template is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 1 ] && grep -q "^· .maestro.yml is the unfilled template" <<<"$out"'

d=$(fixture doc-empty-write); fill "$d" 'c["write_paths"] = []'
out=$(doctor "$d"); rc=$?
check "doctor: a filled file with empty write_paths prints one cross line, exit 1" \
    '[ $rc = 1 ] && [ "$(grep -c "^✗ .maestro.yml: write_paths:" <<<"$out")" -eq 1 ] && grep -q "^✗ .maestro.yml: write_paths: needs at least 1 entries" <<<"$out"'

d=$(fixture doc-quiet-gaps); fill "$d" 'c["epic"].update(integrator_paths=[])'
out=$(doctor "$d"); rc=$?
check "doctor: empty integrator_paths, no ui_paths and no How-to-test file are three dot lines, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 3 ] && grep -q "^· .maestro.yml epic.integrator_paths is empty" <<<"$out" && grep -q "^· .maestro.yml ui_paths is empty" <<<"$out" && grep -q "^· .github/agent-how-to-test is absent" <<<"$out" && ! grep -q "✗" <<<"$out"'

d=$(fixture doc-epic-off); fill "$d" 'c["epic"].update(enabled=False)'
out=$(doctor "$d"); rc=$?
check "doctor: epic off is one cross line from the shared problems list, and no dot line" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml: epic.enabled must be true" <<<"$out" && [ "$(grep -c "epic.enabled" <<<"$out")" -eq 1 ]'

d=$(fixture doc-no-integrator-key); fill "$d" 'del c["epic"]["integrator_paths"]'
out=$(doctor "$d"); rc=$?
check "doctor: a missing integrator_paths key is the cross line only, no dot line for it" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml: add epic.integrator_paths" <<<"$out" && ! grep -q "integrator_paths is empty" <<<"$out"'
d=$(fixture doc-no-epic); fill "$d" 'del c["epic"]'
out=$(doctor "$d"); rc=$?
check "doctor: a missing epic is the cross line only, no integrator_paths dot line" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml: epic must be a mapping" <<<"$out" && ! grep -q "integrator_paths is empty" <<<"$out"'

d=$(fixture doc-full); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'; : > "$d/.github/agent-how-to-test"
out=$(doctor "$d"); rc=$?
check "doctor: a fully set file prints nothing, exit 0" '[ $rc = 0 ] && [ -z "$out" ]'

d=$(fixture doc-howto-absent); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
out=$(doctor "$d"); rc=$?
check "doctor: an absent default How-to-test file is one dot line, exit 0" \
    '[ $rc = 0 ] && [ "$(wc -l <<<"$out")" -eq 1 ] && grep -q "^· .github/agent-how-to-test is absent" <<<"$out"'

d=$(fixture doc-howto-named); fill "$d" 'c["ui_paths"] = ["src/ui/**"]; c["how_to_test_path"] = "docs/howto.md"'
out=$(doctor "$d"); rc=$?
check "doctor: a named How-to-test file that is absent is a dot line naming it, exit 0" \
    '[ $rc = 0 ] && grep -q "^· docs/howto.md is absent" <<<"$out" && ! grep -q "✗" <<<"$out"'
mkdir -p "$d/docs"; : > "$d/docs/howto.md"
out=$(doctor "$d"); rc=$?
check "doctor: the named How-to-test file present prints nothing, exit 0" '[ $rc = 0 ] && [ -z "$out" ]'

d=$(fixture doc-wrong-type); fill "$d" 'c["write_paths"] = "src/"; c["ui_paths"] = "src/ui/"'
out=$(doctor "$d"); rc=$?
check "doctor: a list held as a string is a cross line from the schema, and an empty ui_paths a dot line" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml: write_paths: must be array" <<<"$out" && grep -q "^· .maestro.yml ui_paths is empty" <<<"$out"'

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
check "default mode without PyYAML still refuses with its own text, exit 2" \
    '[ $rc = 2 ] && grep -q "^maestro-config-check needs PyYAML" <<<"$out"'

d=$(fixture no-maestro-no-yaml); rm -f "$d/.maestro.yml"
out=$(cd / && python3 "$TMP/no-yaml.py" "$d/.github/scripts/maestro-config-check" 2>&1); rc=$?
check "default mode without PyYAML and without a .maestro.yml: the skip line, exit 0, not a refusal" \
    '[ $rc = 0 ] && grep -q "no .maestro.yml at the root" <<<"$out" && ! grep -q "needs PyYAML" <<<"$out"'

# --- doctor: a lane list file the project has not ported ----------------------
LANE_FILES=".github/agent-allowed-paths .github/agent-denied-names .github/agent-integrator-paths"
d=$(fixture doc-lane-unfilled)
printf '# roots\nsrc/\n' > "$d/.github/agent-allowed-paths"
out=$(doctor "$d"); rc=$?
check "doctor: a lane list with entries beside the unfilled template is a cross line naming the file, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .github/agent-allowed-paths still holds the retired lane.s list and .maestro.yml is not filled in: port it into .maestro.yml (write_paths / deny_paths / epic.integrator_paths) before deleting it" <<<"$out"'

d=$(fixture doc-lane-absent); rm "$d/.maestro.yml"
printf 'src/registry.ts\n' > "$d/.github/agent-integrator-paths"
out=$(doctor "$d"); rc=$?
check "doctor: an integrator list with entries and no .maestro.yml at all is the same cross line, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .github/agent-integrator-paths still holds the retired lane.s list" <<<"$out"'

d=$(fixture doc-denied-unfilled)
printf 'go.mod\nvite.config.ts\n' > "$d/.github/agent-denied-names"
out=$(doctor "$d"); rc=$?
check "doctor: the shipped denied-names list beside the unfilled template is a dot line, never a cross, exit 0 (must remain allowed)" \
    '[ $rc = 0 ] && ! grep -q "✗" <<<"$out" && grep -q "^· .github/agent-denied-names is retired: port any name you added into deny_paths, then delete it" <<<"$out"'

d=$(fixture doc-denied-filled); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
printf 'go.mod\n' > "$d/.github/agent-denied-names"
out=$(doctor "$d"); rc=$?
check "doctor: denied-names with .maestro.yml filled is the same dot line, exit 0" \
    '[ $rc = 0 ] && grep -q "^· .github/agent-denied-names is retired: port any name you added into deny_paths, then delete it" <<<"$out"'

d=$(fixture doc-lane-bom); rm "$d/.maestro.yml"
printf '\xef\xbb\xbf# only a comment after a BOM\n' > "$d/.github/agent-allowed-paths"
out=$(doctor "$d"); rc=$?
check "doctor: a lane list whose only line is a comment after a UTF-8 BOM holds no entries, exit 0 (must remain allowed)" \
    '[ $rc = 0 ] && ! grep -q "lane" <<<"$out"'

d=$(fixture doc-lane-bom-entry); rm "$d/.maestro.yml"
printf '\xef\xbb\xbfsrc/\n' > "$d/.github/agent-allowed-paths"
out=$(doctor "$d"); rc=$?
check "doctor: an entry after a UTF-8 BOM still counts, exit 1" \
    '[ $rc = 1 ] && grep -q "^✗ .github/agent-allowed-paths" <<<"$out"'

d=$(fixture doc-lane-comments); rm "$d/.maestro.yml"
printf '# only comments\n\n   \n' > "$d/.github/agent-integrator-paths"
out=$(doctor "$d"); rc=$?
check "doctor: a lane list holding only comments and blanks is no line, exit 0 (must remain allowed)" \
    '[ $rc = 0 ] && ! grep -q "lane" <<<"$out"'

d=$(fixture doc-lane-ported); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'
printf 'src/\n' > "$d/.github/agent-allowed-paths"
printf 'src/registry.ts\n' > "$d/.github/agent-integrator-paths"
out=$(doctor "$d"); rc=$?
check "doctor: with .maestro.yml filled, a lane list is a dot line saying to delete it, exit 0" \
    '[ $rc = 0 ] && grep -q "^· .github/agent-allowed-paths is retired; delete it once ported" <<<"$out" && grep -q "^· .github/agent-integrator-paths is retired; delete it once ported" <<<"$out" && ! grep -q "✗" <<<"$out"'

d=$(fixture doc-no-lane); fill "$d" 'c["ui_paths"] = ["src/ui/**"]'; : > "$d/.github/agent-how-to-test"
out=$(doctor "$d"); rc=$?
check "doctor: no lane file means no lane line" '[ $rc = 0 ] && [ -z "$out" ]'

d=$(fixture doc-default-unchanged)
out=$(run "$d"); rc=$?
check "default mode on the unfilled template is unchanged: the skip line" \
    '[ $rc = 0 ] && [ "$out" = "  skip maestro-config-check: .maestro.yml is the unfilled template (\`project\` is a placeholder), so its lists are not checked until it is filled in" ]'

# --- the schema-shape validator ---------------------------------------------
# The seeded template, filled, is schema-valid; the validator's own unit cases
# run on inline schemas through the module imported by path.
d=$(fixture schema-ok); fill "$d"
out=$(run "$d"); rc=$?
check "the seeded template with project filled validates against the schema, with no advisory" '[ $rc = 0 ] && ! grep -q advisory <<<"$out" || { echo "$out"; false; }'

d=$(fixture schema-unknown-top); fill "$d" 'c["surprise"] = 1'
out=$(run "$d"); rc=$?
check "an unknown top-level key is refused, named by its path" '[ $rc = 1 ] && grep -q "surprise: is not a key Maestro knows" <<<"$out"'

d=$(fixture schema-unknown-nested); fill "$d" 'c["caps"]["surprise"] = 1'
out=$(run "$d"); rc=$?
check "a far unknown key of a known block is an advisory, not a failure" \
    '[ $rc = 0 ] && grep -q "advisory — caps.surprise: is not a key the vendored schema knows" <<<"$out" && grep -q ".maestro.yml ok" <<<"$out"'

d=$(fixture schema-near-miss); fill "$d" 'c["caps"]["open_pr"] = 1'
out=$(run "$d"); rc=$?
check "a key one edit from a known key is read as a typo and refused, naming the key" \
    '[ $rc = 1 ] && grep -q "caps.open_pr: is not a key Maestro knows" <<<"$out" && grep -q "open_prs" <<<"$out"'

edge() { # name, python edit, rc, whether an advisory is expected
    d=$(fixture "edge-$1"); fill "$d" "$2"
    out=$(run "$d"); rc=$?
    if [ "$3" = 1 ]; then
        check "edit distance boundary: $1 is a typo" '[ $rc = 1 ] && ! grep -q advisory <<<"$out"'
    else
        check "edit distance boundary: $1 is an advisory" '[ $rc = 0 ] && grep -q advisory <<<"$out"'
    fi
}
edge caps-2 'c["caps"]["open_prsxy"] = 1' 1
edge caps-3 'c["caps"]["open_prsxyz"] = 1' 0
edge gate-2 'c["gate"]["setupxx"] = 1' 1
edge gate-3 'c["gate"]["setupxyz"] = 1' 0
edge short-2 'c["gate"]["envxy"] = 1' 1
edge short-3 'c["gate"]["envxyz"] = 1' 0
edge deep-1 'c["steps"]["implement"]["max_turn"] = 1' 1

d=$(fixture schema-far-top); fill "$d" 'c["newblock"] = {}'
out=$(run "$d"); rc=$?
check "a far unknown top-level key still fails, with no advisory" \
    '[ $rc = 1 ] && grep -q "newblock: is not a key Maestro knows" <<<"$out" && ! grep -q advisory <<<"$out"'

d=$(fixture schema-far-and-real); fill "$d" 'c["caps"]["surprise"] = 1; c["caps"]["concurrent_runs"] = 13'
out=$(run "$d"); rc=$?
check "an advisory is printed beside a real problem, which alone fails the run" \
    '[ $rc = 1 ] && grep -q "advisory — caps.surprise" <<<"$out" && grep -q "caps.concurrent_runs: must be at most 12" <<<"$out"'

d=$(fixture schema-missing-required); fill "$d" 'del c["gate"]["command"]'
out=$(run "$d"); rc=$?
check "a missing required key is reported by its dotted path" '[ $rc = 1 ] && grep -q "gate.command: is required" <<<"$out"'

d=$(fixture schema-wrong-type); fill "$d" 'c["steps"]["implement"]["max_turns"] = "many"'
out=$(run "$d"); rc=$?
check "a wrong type is reported with the path and the type" '[ $rc = 1 ] && grep -q "steps.implement.max_turns: must be" <<<"$out"'

d=$(fixture schema-pattern); fill "$d" 'c["repo"] = "no slash"'
out=$(run "$d"); rc=$?
check "a value off its pattern is refused" '[ $rc = 1 ] && grep -q "repo: \"no slash\" does not match" <<<"$out"'

d=$(fixture schema-enum); fill "$d" 'c["conflicts"] = "merge"'
out=$(run "$d"); rc=$?
check "a value off its enum is refused" '[ $rc = 1 ] && grep -q "conflicts: must be one of" <<<"$out"'

d=$(fixture schema-gate-vars); fill "$d" 'c["gate"]["env"] = {"A": "x", "B": 1, "C": True, "D": None}'
out=$(run "$d"); rc=$?
check "the gate's variables take string, number, boolean and null values (additionalProperties as a schema; must remain allowed)" \
    '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture schema-gate-vars-bad); fill "$d" 'c["gate"]["env"] = {"A": ["list"]}'
out=$(run "$d"); rc=$?
check "the gate's variables refuse a list value, by the additionalProperties schema" \
    '[ $rc = 1 ] && grep -q "gate.env.A: must be string or number or boolean or null" <<<"$out"'

for n in 13 0; do
    d=$(fixture "schema-runs-$n"); fill "$d" "c[\"caps\"][\"concurrent_runs\"] = $n"
    out=$(run "$d"); rc=$?
    check "caps.concurrent_runs $n is refused" '[ $rc = 1 ] && grep -q "caps.concurrent_runs: must be at \(most\|least\)" <<<"$out"'
done
for n in 8 12; do
    d=$(fixture "schema-runs-ok-$n"); fill "$d" "c[\"caps\"][\"concurrent_runs\"] = $n"
    out=$(run "$d"); rc=$?
    check "caps.concurrent_runs $n is accepted (must remain allowed; 12 is the ceiling)" '[ $rc = 0 ] || { echo "$out"; false; }'
done
d=$(fixture schema-prs-51); fill "$d" 'c["caps"]["open_prs"] = 51'
out=$(run "$d"); rc=$?
check "caps.open_prs 51 is refused" '[ $rc = 1 ] && grep -q "caps.open_prs: must be at most 50" <<<"$out"'
d=$(fixture schema-prs-50); fill "$d" 'c["caps"]["open_prs"] = 50'
out=$(run "$d"); rc=$?
check "caps.open_prs 50 is accepted (the ceiling, must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture schema-runs-null); fill "$d" 'c["caps"]["concurrent_runs"] = None'
out=$(run "$d"); rc=$?
check "caps.concurrent_runs null is accepted (a type array with null)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture schema-runs-bool); fill "$d" 'c["caps"]["concurrent_runs"] = True'
out=$(run "$d"); rc=$?
check "a bool is not an integer: caps.concurrent_runs true is refused" '[ $rc = 1 ] && grep -q "caps.concurrent_runs: must be integer or null" <<<"$out"'

d=$(fixture schema-howto-dotdot); fill "$d" 'c["how_to_test_path"] = "docs/../x.md"'
out=$(run "$d"); rc=$?
check "a how_to_test_path with a .. segment is refused" '[ $rc = 1 ] && grep -q "how_to_test_path: \"docs/../x.md\" must be a literal relative file" <<<"$out"'
d=$(fixture schema-howto-dir); fill "$d" 'c["how_to_test_path"] = "docs/"'
out=$(run "$d"); rc=$?
check "a how_to_test_path ending in / is refused" '[ $rc = 1 ] && grep -q "how_to_test_path" <<<"$out"'
d=$(fixture schema-howto-ok); fill "$d" 'c["how_to_test_path"] = "docs/howto.md"'
out=$(run "$d"); rc=$?
check "a literal how_to_test_path is accepted, present or not (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

d=$(fixture schema-doctor); fill "$d" 'c["surprise"] = 1; c["caps"]["concurrent_runs"] = 13'
out=$(doctor "$d"); rc=$?
check "doctor shows the schema problems as cross lines, from the same list as the normal run" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml: surprise: is not a key Maestro knows" <<<"$out" && grep -q "^✗ .maestro.yml: caps.concurrent_runs: must be at most 12" <<<"$out"'

d=$(fixture schema-doctor-adv); fill "$d" 'c["caps"]["surprise"] = 1'
out=$(doctor "$d"); rc=$?
check "doctor shows a far unknown key as a dot line and exits 0" \
    '[ $rc = 0 ] && grep -q "^· .maestro.yml: caps.surprise:" <<<"$out"'
d=$(fixture schema-doctor-near); fill "$d" 'c["caps"]["open_pr"] = 1'
out=$(doctor "$d"); rc=$?
check "doctor shows a near miss as a cross line and exits 1" \
    '[ $rc = 1 ] && grep -q "^✗ .maestro.yml: caps.open_pr:" <<<"$out"'

d=$(fixture schema-doctor-missing); fill "$d"; rm -r "$d/.skeleton/maestro"
out=$(doctor "$d"); rc=$?
check "doctor without the schema is a cross line and exit 2" '[ $rc = 2 ] && grep -q "^✗ maestro-config-check: .skeleton/maestro/schema.json is unreadable" <<<"$out"'

d=$(fixture schema-keyword); fill "$d"
python3 - "$d/.skeleton/maestro/schema.json" <<'PY'
import json, sys
p = sys.argv[1]; s = json.load(open(p)); s["properties"]["repo"]["$ref"] = "#/x"; json.dump(s, open(p, "w"))
PY
out=$(run "$d"); rc=$?
check "an unsupported schema keyword exits 2 and names it" '[ $rc = 2 ] && grep -q "keyword [$]ref" <<<"$out"'
d=$(fixture schema-badpattern); fill "$d"
python3 - "$d/.skeleton/maestro/schema.json" <<'PY'
import json, sys
p = sys.argv[1]; s = json.load(open(p)); s["properties"]["repo"]["pattern"] = "(unclosed"; json.dump(s, open(p, "w"))
PY
out=$(run "$d"); rc=$?
check "a schema pattern Python cannot compile exits 2" '[ $rc = 2 ] && grep -q "pattern Python cannot compile" <<<"$out"'

# --- pattern semantics: ASCII classes, $ only at the very end ------------------
d=$(fixture pat-nl); fill "$d" 'c["project"] = "demo\n"'
out=$(run "$d"); rc=$?
check "a project ending in a newline is refused: \$ matches only at the very end, as in RE2 and ECMA-262" \
    '[ $rc = 1 ] && grep -q "^  - project: " <<<"$out"'
d=$(fixture pat-ok); fill "$d" 'c["project"] = "demo"'
out=$(run "$d"); rc=$?
check "the same project without the newline is allowed (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture pat-digit); fill "$d" 'c["claude_code_version"] = "١.٢.٣"'
out=$(run "$d"); rc=$?
check "a version in Arabic-Indic digits is refused: \\d is ASCII" '[ $rc = 1 ] && grep -q "^  - claude_code_version: " <<<"$out"'
d=$(fixture pat-digit-ok); fill "$d" 'c["claude_code_version"] = "1.2.3"'
out=$(run "$d"); rc=$?
check "an ASCII x.y.z version is allowed (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'

# --- YAML as yaml.v3 reads it: 1.2 scalars --------------------------------------
d=$(fixture yaml-date); fill "$d" 'c["gate"]["env"] = {"STRIPE_API_VERSION": "2024-06-20"}'
sed -i.bak "s/'2024-06-20'/2024-06-20/" "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "an unquoted date among the gate's variables is a string, as Maestro reads it, not a timestamp" \
    '[ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture yaml-on); fill "$d" 'c["gate"]["command"] = "on"'
sed -i.bak "s/command: 'on'/command: on/" "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "an unquoted on in a string field is the string on (YAML 1.2), so it is accepted" \
    'grep -q "command: on$" "$d/.maestro.yml" && [ $rc = 0 ] || { echo "$out"; false; }'
d=$(fixture yaml-true); fill "$d" 'c["gate"]["command"] = "true"'
sed -i.bak "s/command: 'true'/command: true/" "$d/.maestro.yml"
out=$(run "$d"); rc=$?
check "an unquoted true in a string field is still a boolean and refused" \
    'grep -q "command: true$" "$d/.maestro.yml" && [ $rc = 1 ] && grep -q "gate.command: must be string" <<<"$out"'
d=$(fixture yaml-list); fill "$d" 'c["gate"]["command"] = ["make", "all"]'
out=$(run "$d"); rc=$?
check "a list where a string is required is still refused" '[ $rc = 1 ] && grep -q "gate.command: must be string" <<<"$out"'

# --- epic limits: the schema owns them, and 0 or null mean the default ---------
for v in 0 None; do
    d=$(fixture "epic-zero-$v"); fill "$d" "c[\"epic\"].update(concurrency=$v, max_lots=$v)"
    out=$(run "$d"); rc=$?
    check "epic.concurrency and max_lots $v are accepted: the default (must remain allowed)" '[ $rc = 0 ] || { echo "$out"; false; }'
done

# --- a schema whose values this validator would read as laxer than they are ----
badschema() {
    local name=$1 expr=$2 want=$3 d
    d=$(fixture "bad-$name"); fill "$d" 'c["ui_paths"] = ["x"]'
    python3 - "$d/.skeleton/maestro/schema.json" "$expr" <<'PY'
import json, sys
p = sys.argv[1]; s = json.load(open(p)); r = s["properties"]["repo"]; u = s["properties"]["ui_paths"]
exec(sys.argv[2]); json.dump(s, open(p, "w"))
PY
    out=$(run "$d"); rc=$?
    check "a schema with $name exits $want" '[ $rc = '"$want"' ] && ! grep -q Traceback <<<"$out"'
    [ "$want" = 2 ] && check "…and names the schema path" 'grep -q "schema.json" <<<"$out"'
}
badschema type-empty-list 'r["type"] = []' 2
badschema type-number 'r["type"] = 5' 2
badschema type-list-number 'r["type"] = [5]' 2
badschema type-unknown 'r["type"] = ["nope"]' 2
badschema properties-list 's["properties"]["gate"]["properties"] = []' 2
badschema properties-child-string 's["properties"]["gate"]["properties"]["command"] = "x"' 2
badschema items-string 'u["items"] = "x"' 2
badschema additional-string 's["additionalProperties"] = "false"' 2
badschema enum-empty 'r["enum"] = []' 2
badschema enum-string 'r["enum"] = "ab"' 2
badschema required-string 's["required"] = "version"' 2
badschema required-number 's["required"] = [1]' 2
badschema minimum-string 'r["minimum"] = "1"' 2
badschema minitems-bool 'u["minItems"] = True' 2
badschema pattern-number 'r["pattern"] = 5' 2
badschema items-true 'u["items"] = True' 0
badschema items-false 'u["items"] = False' 1

cat > "$TMP/keywords.py" <<'PY'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("mcc", sys.argv[1] + "/.github/scripts/maestro-config-check")
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)

def problems(value, schema):
    out = []
    m.validate(value, schema, "", out)
    return out

def types(*names):
    return {"type": list(names)}

far = {"properties": {"blk": {"type": "object", "properties": {"setup": {}}, "additionalProperties": False}}}
def sunk(value, schema):
    out, adv = [], []
    m.validate(value, schema, "", out, adv)
    return out, adv
assert len(problems({"blk": {"zzzzzzz": 1}}, far)) == 1, "strict default: a far nested key is a problem"
out, adv = sunk({"blk": {"zzzzzzz": 1}}, far)
assert (len(out), len(adv)) == (0, 1), "with a sink: no problem, one advisory"
dist = [(("setup", "setupxx"), 2), (("setup", "setupxyz"), 3), (("", "ab"), 2), (("mode", "mdoe"), 2), (("Mode", "mode"), 1)]
assert [(a, b, m.edit_distance(*a)) for a, b in dist if m.edit_distance(*a) != b] == []

cases = [
    ("type passes", 1, {"type": "integer"}, 0), ("type fails", "1", {"type": "integer"}, 1),
    ("type array with null passes", None, types("string", "null"), 0), ("type array fails", 1, types("string", "null"), 1),
    ("bool is not an integer", True, {"type": "integer"}, 1), ("bool is not a number", False, {"type": "number"}, 1),
    ("a float is a number", 1.5, {"type": "number"}, 0), ("a float is not an integer", 1.5, {"type": "integer"}, 1),
    ("enum passes", "a", {"enum": ["a", "b"]}, 0), ("enum fails", "c", {"enum": ["a", "b"]}, 1),
    ("enum true is not 1", True, {"enum": [1]}, 1), ("enum 1 is not true", 1, {"enum": [True]}, 1),
    ("enum true matches true", True, {"enum": [True]}, 0), ("enum null passes", None, {"enum": ["a", None]}, 0),
    ("pattern searches, not anchors", "xaby", {"pattern": "ab"}, 0), ("pattern fails", "xy", {"pattern": "ab"}, 1),
    ("pattern ignores a non-string", 5, {"pattern": "^a$"}, 0),
    ("minimum passes", 2, {"minimum": 2}, 0), ("minimum fails", 1, {"minimum": 2}, 1),
    ("maximum passes", 2, {"maximum": 2}, 0), ("maximum fails", 3, {"maximum": 2}, 1),
    ("maximum ignores a bool", True, {"maximum": 0}, 0), ("maximum ignores a string", "9", {"maximum": 2}, 0),
    ("minItems passes", [1], {"minItems": 1}, 0), ("minItems fails", [], {"minItems": 1}, 1),
    ("minItems ignores a string", "", {"minItems": 1}, 0),
    ("items passes", ["a"], {"items": {"type": "string"}}, 0),
    ("items fails each", [1, 2], {"items": {"type": "string"}}, 2),
    ("required passes", {"a": 1}, {"required": ["a"]}, 0), ("required fails", {}, {"required": ["a"]}, 1),
    ("required ignores a list", [], {"required": ["a"]}, 0),
    ("properties passes", {"a": 1}, {"properties": {"a": {"type": "integer"}}}, 0),
    ("properties fails", {"a": "x"}, {"properties": {"a": {"type": "integer"}}}, 1),
    ("additionalProperties false refuses", {"b": 1}, {"additionalProperties": False}, 1),
    ("additionalProperties true allows", {"b": 1}, {"additionalProperties": True}, 0),
    ("additionalProperties schema fails", {"b": "x"}, {"additionalProperties": {"type": "integer"}}, 1),
    ("additionalProperties schema passes", {"b": 1}, {"additionalProperties": {"type": "integer"}}, 0),
    ("items true allows", [1], {"items": True}, 0), ("items false refuses each", [1, 2], {"items": False}, 2),
    ("pattern $ is the very end", "ab\n", {"pattern": "^ab$"}, 1),
    ("pattern d is ASCII", "\u0661", {"pattern": "^\\d$"}, 1),
    ("pattern w is ASCII", "\u00e9", {"pattern": "^\\w$"}, 1), ("pattern ASCII passes", "7", {"pattern": "^\\d$"}, 0),
    ("title, description and $schema are ignored", 1, {"title": "t", "description": "d", "$schema": "s"}, 0),
]
bad = [name for name, value, schema, want in cases if len(problems(value, schema)) != want]
assert not bad, bad
rewrites = [("^a$", "^a\\Z"), ("a\\$", "a\\$"), ("[$]", "[$]"), ("[\\]$]$", "[\\]$]\\Z"),
            ("\\\\$", "\\\\\\Z"), ("^[^$]+$", "^[^$]+\\Z")]
wrong = [(a, m.ecma_pattern(a)) for a, want in rewrites if m.ecma_pattern(a) != want]
assert not wrong, wrong
nested = {"properties": {"a": {"items": {"properties": {"b": {"type": "string"}}}}}}
assert problems({"a": [{"b": 1}]}, nested)[0].startswith("a[0].b: ")
PY
out=$(cd / && python3 "$TMP/keywords.py" "$ROOT" 2>&1); rc=$?
check "every supported keyword passes and fails as it should, bool, enum and applicability rules included" \
    '[ $rc = 0 ] || { echo "$out"; false; }'

echo "maestro-config-check: $passed passed, $failed failed"
[ "$failed" -eq 0 ]
