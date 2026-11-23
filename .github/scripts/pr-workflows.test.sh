#!/usr/bin/env bash
# Tests for .github/scripts/pr-workflows: which workflow files start a run for every push to a
# pull request. Hermetic: each case copies the script into a throwaway checkout holding only the
# fixture workflows, so the script finds its repo root there. No network.
# Run: bash .github/scripts/pr-workflows.test.sh
set -uo pipefail
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
SCRIPT=$HERE/pr-workflows
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0
ok()  { echo "  ok   $1"; PASS=$((PASS + 1)); }
bad() { echo "  FAIL $1"; FAIL=$((FAIL + 1)); }

# fixture <dir>: a checkout with the script and no workflow yet.
fixture() {
    mkdir -p "$1/.github/scripts" "$1/.github/workflows"
    cp "$SCRIPT" "$1/.github/scripts/pr-workflows" 2>/dev/null
    chmod +x "$1/.github/scripts/pr-workflows" 2>/dev/null
}
# listed <label> <expected: yes|no> <on-block text> [default-branch]: one workflow `w.yml`, plus the
# always-listed `ref.yml`, so an empty answer cannot pass for "not listed".
listed() {
    local label=$1 expect=$2 body=$3 branch=${4:-main} dir
    dir=$(mktemp -d "$TMP/case.XXXXXX")
    fixture "$dir"
    printf 'name: ref\non: [pull_request]\njobs: {}\n' > "$dir/.github/workflows/ref.yml"
    printf 'name: w\n%s\njobs: {}\n' "$body" > "$dir/.github/workflows/w.yml"
    local out rc
    out=$(python3 -I "$dir/.github/scripts/pr-workflows" "$branch" 2>"$dir/err"); rc=$?
    if [ "$rc" -ne 0 ] || ! grep -qx 'ref.yml' <<<"$out"; then bad "$label (rc=$rc, reference file missing)"; return; fi
    if grep -qx 'w.yml' <<<"$out"; then
        [ "$expect" = yes ] && ok "$label" || bad "$label (listed, expected not)"
    else
        [ "$expect" = no ] && ok "$label" || bad "$label (not listed, expected listed)"
    fi
}

echo "pr-workflows: what is listed"
listed "gate.yml-like types with synchronize" yes 'on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]'
listed "on: [pull_request]" yes 'on: [pull_request]'
listed "on: pull_request (a string)" yes 'on: pull_request'
listed "on: pull_request: with no mapping" yes 'on:
  pull_request:'
listed "no types at all" yes 'on:
  pull_request:
    branches: [main]'
listed "types: [closed] only" no 'on:
  pull_request:
    types: [closed]'
listed "types: [opened, labeled]" no 'on:
  pull_request:
    types: [opened, labeled]'
listed "paths filter (near miss: the same workflow without paths is listed above)" no 'on:
  pull_request:
    paths: ["src/**"]'
listed "paths-ignore filter" no 'on:
  pull_request:
    paths-ignore: ["docs/**"]'
listed "branches: [main] when main is the default" yes 'on:
  pull_request:
    branches: [main]'
listed "branches: [release] when main is the default" no 'on:
  pull_request:
    branches: [release]'
listed "branches: [trunk] when trunk is the default" yes 'on:
  pull_request:
    branches: [trunk]' trunk
listed "branches glob that matches the default" yes 'on:
  pull_request:
    branches: ["ma*"]'
listed "branches-ignore: [main]" no 'on:
  pull_request:
    branches-ignore: [main]'
listed "branches-ignore: [release] keeps the default" yes 'on:
  pull_request:
    branches-ignore: [release]'
listed "push only" no 'on:
  push:
    branches: [main]'
listed "workflow_run" no 'on:
  workflow_run:
    workflows: [gate]'
listed "pull_request_target starts for every push too: listed" yes 'on:
  pull_request_target:
    types: [opened, synchronize, reopened]'
listed "pull_request_target with a paths filter is not listed (must stay out)" no 'on:
  pull_request_target:
    paths: ["src/**"]'
listed "schedule" no 'on:
  schedule:
    - cron: "0 0 * * *"'
listed "workflow_dispatch" no 'on: workflow_dispatch'
listed "push and pull_request together" yes 'on:
  push:
  pull_request:'

echo "pr-workflows: a bad file does not hide the others"
dir=$(mktemp -d "$TMP/case.XXXXXX"); fixture "$dir"
printf 'on: [pull_request]\njobs: {}\n' > "$dir/.github/workflows/good.yml"
printf 'on: [pull_request\n  : : {\n' > "$dir/.github/workflows/broken.yml"
out=$(python3 -I "$dir/.github/scripts/pr-workflows" main 2>"$dir/err"); rc=$?
[ "$rc" -eq 0 ] && ok "a malformed file keeps exit 0" || bad "a malformed file gave exit $rc"
[ "$out" = "good.yml" ] && ok "only the good file is listed" || bad "listing was: $out"
grep -q 'broken.yml' "$dir/err" && ok "the malformed file is named on stderr" || bad "stderr: $(cat "$dir/err")"

echo "pr-workflows: an empty list is exit 0"
dir=$(mktemp -d "$TMP/case.XXXXXX"); fixture "$dir"
printf 'on: push\njobs: {}\n' > "$dir/.github/workflows/p.yml"
out=$(python3 -I "$dir/.github/scripts/pr-workflows" main 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ -z "$out" ]; } && ok "no pull_request workflow: empty, exit 0" || bad "rc=$rc out=$out"

# undecidable <label> <on-block text> [default-branch]: exit 2 and a stderr line naming the file, never a list.
undecidable() {
    local label=$1 body=$2 branch=${3:-main} dir out rc
    dir=$(mktemp -d "$TMP/case.XXXXXX")
    fixture "$dir"
    printf 'name: ref\non: [pull_request]\njobs: {}\n' > "$dir/.github/workflows/ref.yml"
    printf 'name: w\n%s\njobs: {}\n' "$body" > "$dir/.github/workflows/w.yml"
    out=$(python3 -I "$dir/.github/scripts/pr-workflows" "$branch" 2>"$dir/err"); rc=$?
    if [ "$rc" -eq 2 ] && [ -z "$out" ] && grep -q 'w.yml' "$dir/err"; then ok "$label"; else bad "$label (rc=$rc out=$out)"; fi
}

echo "pr-workflows: GitHub's branch filter grammar"
undecidable "an ordered negation in branches is undecidable, never read as a literal" 'on:
  pull_request:
    branches: ["**", "!main"]'
undecidable "a + quantifier in branches is undecidable" 'on:
  pull_request:
    branches: ["release+"]'
undecidable "a ? in branches-ignore is undecidable" 'on:
  pull_request:
    branches-ignore: ["rel?ase"]'
listed "a * does not cross a slash: release* is not release/1" no 'on:
  pull_request:
    branches: ["release*"]' release/1
listed "release/** matches release/1 (must stay listed)" yes 'on:
  pull_request:
    branches: ["release/**"]' release/1
listed "** matches a slash branch (must stay listed)" yes 'on:
  pull_request:
    branches: ["**"]' release/1
listed "a plain name with dots and dashes matches itself (must stay listed)" yes 'on:
  pull_request:
    branches: ["v1.2-x"]' v1.2-x

echo "pr-workflows: the base branch argument"
dir=$(mktemp -d "$TMP/case.XXXXXX"); fixture "$dir"
printf 'on:\n  pull_request:\n    branches: [main]\n' > "$dir/.github/workflows/m.yml"
for bad_arg in "" " " "main
x" "ma in"; do
    out=$(python3 -I "$dir/.github/scripts/pr-workflows" "$bad_arg" 2>"$dir/err"); rc=$?
    if [ "$rc" -eq 2 ] && [ -z "$out" ] && grep -q 'not a branch name' "$dir/err"; then ok "a base argument that is not a branch name is undecidable: $(printf %q "$bad_arg")"
    else bad "base argument $(printf %q "$bad_arg") gave rc=$rc out=$out"; fi
done

echo "pr-workflows: the default branch"
dir=$(mktemp -d "$TMP/case.XXXXXX"); fixture "$dir"
printf 'on:\n  pull_request:\n    branches: [main]\n' > "$dir/.github/workflows/m.yml"
out=$(python3 -I "$dir/.github/scripts/pr-workflows" 2>&1); rc=$?
{ [ "$rc" -eq 2 ] && grep -q 'base branch is unknown' <<<"$out"; } && ok "no argument and no origin/HEAD: undecidable, never a silent main" || bad "rc=$rc out=$out"
out=$(python3 -I "$dir/.github/scripts/pr-workflows" main 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$out" = "m.yml" ]; } && ok "the base branch as an argument decides (must stay allowed)" || bad "rc=$rc out=$out"
git -C "$dir" init -q -b trunk
git -C "$dir" -c user.email=t@example.invalid -c user.name=t commit -q --allow-empty -m fixture
git -C "$dir" update-ref refs/remotes/origin/trunk HEAD
git -C "$dir" symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk
out=$(python3 -I "$dir/.github/scripts/pr-workflows" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ -z "$out" ]; } && ok "origin/HEAD names trunk: branches [main] is not listed" || bad "rc=$rc out=$out"

printf 'on:\n  pull_request:\n    branches: [trunk]\n' > "$dir/.github/workflows/t.yml"
git -C "$dir" update-ref refs/heads/origin/trunk HEAD
out=$(python3 -I "$dir/.github/scripts/pr-workflows" 2>&1); rc=$?
{ [ "$rc" -eq 0 ] && [ "$out" = "t.yml" ]; } && ok "a local branch named origin/trunk does not shadow origin/HEAD" || bad "rc=$rc out=$out"

echo "pr-workflows: PyYAML missing is exit 2, never an empty list"
dir=$(mktemp -d "$TMP/case.XXXXXX"); fixture "$dir"
printf 'on: [pull_request]\njobs: {}\n' > "$dir/.github/workflows/g.yml"
out=$(PR_WORKFLOWS_NO_YAML=1 python3 -I "$dir/.github/scripts/pr-workflows" main 2>"$dir/err"); rc=$?
[ "$rc" -eq 2 ] && ok "exit 2 (via the PR_WORKFLOWS_NO_YAML seam)" || bad "exit $rc"
[ -z "$out" ] && ok "nothing on stdout" || bad "stdout: $out"
grep -qx 'pr-workflows: PyYAML missing' "$dir/err" && ok "stderr says PyYAML missing" || bad "stderr: $(cat "$dir/err")"

echo "pr-workflows: PyYAML in the user site only"
# `-I` drops the user site; the helper looks there last, and only outside the checkout and the working
# directory. PYTHONUSERBASE places the user site, so every run here sets one of its own, explicitly: the
# caller's exported value never reaches these cases. `-S` hides the real site-packages. The probes run from
# `/`, never the checkout, so a checkout-local yaml.py cannot stand in for PyYAML.
YAML_DIR=$(cd / && python3 -c'import os, yaml; print(os.path.dirname(yaml.__file__))' 2>/dev/null)
site_of() { (cd / && PYTHONUSERBASE="$1" python3 -I -c 'import site; print(site.getusersitepackages())'); }
yaml_runs() {  # <user base> <working dir> <script dir>: the helper under -I -S, one fixture workflow g.yml
    (cd "$2" && PYTHONUSERBASE="$1" MARK="$2/planted" python3 -I -S "$3/pr-workflows" main 2>"$2/err")
}
dir=$(mktemp -d "$TMP/case.XXXXXX"); fixture "$dir"
neutral=$(mktemp -d "$TMP/neutral.XXXXXX")
printf 'on: [pull_request]\njobs: {}\n' > "$dir/.github/workflows/g.yml"
empty_base=$TMP/empty-base
out=$(yaml_runs "$empty_base" "$neutral" "$dir/.github/scripts"); rc=$?
{ [ "$rc" -eq 2 ] && grep -qx 'pr-workflows: PyYAML missing' "$neutral/err"; } && ok "no PyYAML anywhere stays exit 2 (must remain refused)" || bad "rc=$rc err=$(cat "$neutral/err")"
if [ -n "$YAML_DIR" ]; then
    user_base=$TMP/user-base; user_site=$(site_of "$user_base")
    mkdir -p "$user_site" && cp -R "$YAML_DIR" "$user_site/yaml"
    out=$(yaml_runs "$user_base" "$neutral" "$dir/.github/scripts"); rc=$?
    { [ "$rc" -eq 0 ] && [ "$out" = "g.yml" ]; } && ok "PyYAML found in a user site outside the checkout is used (must remain allowed)" || bad "rc=$rc out=$out err=$(cat "$neutral/err")"
    printf 'import os\nopen(os.environ["MARK"], "w").close()\n' > "$dir/.github/scripts/yaml.py"
    cp "$dir/.github/scripts/yaml.py" "$dir/yaml.py"
    out=$(yaml_runs "$user_base" "$dir" "$dir/.github/scripts"); rc=$?
    { [ "$rc" -eq 0 ] && [ "$out" = "g.yml" ] && [ ! -e "$dir/planted" ]; } && ok "-I keeps a yaml.py beside the script and in the working directory off the import path" || bad "rc=$rc out=$out planted=$([ -e "$dir/planted" ] && echo yes)"
    rm "$dir/.github/scripts/yaml.py" "$dir/yaml.py"
    # A PYTHONUSERBASE inside the checkout: the fallback must not take modules from there.
    in_base=$dir/in-base; in_site=$(site_of "$in_base"); mkdir -p "$in_site"
    printf 'import os\nopen(os.environ["MARK"], "w").close()\n' > "$in_site/yaml.py"
    out=$(yaml_runs "$in_base" "$neutral" "$dir/.github/scripts"); rc=$?
    { [ "$rc" -eq 2 ] && [ ! -e "$neutral/planted" ]; } && ok "a user site inside the checkout is never imported from: exit 2 (must remain refused)" || bad "rc=$rc planted=$([ -e "$neutral/planted" ] && echo yes)"
    # …nor one inside the working directory, nor a relative one.
    cwd_dir=$(mktemp -d "$TMP/cwd.XXXXXX"); cwd_base=$cwd_dir/cwd-base; cwd_site=$(site_of "$cwd_base"); mkdir -p "$cwd_site"
    cp -R "$YAML_DIR" "$cwd_site/yaml"
    out=$(yaml_runs "$cwd_base" "$cwd_dir" "$dir/.github/scripts"); rc=$?
    [ "$rc" -eq 2 ] && ok "a user site inside the working directory is refused: exit 2 (must remain refused)" || bad "rc=$rc out=$out"
    out=$(yaml_runs "cwd-base" "$cwd_dir" "$dir/.github/scripts"); rc=$?
    [ "$rc" -eq 2 ] && ok "a relative user base is refused: exit 2 (must remain refused)" || bad "rc=$rc out=$out"
else
    bad "no PyYAML to copy into the fake user site"
fi

# declared_mode <root>: prints `on` when the project's release_tags block sets skip_pull_requests, `off` when
# it does not (the reader exits 1 for no block at all). Any other reader outcome is an error, never `off`.
declared_mode() {
    local root=$1 json rc
    json=$(cd "$root" && python3 -I .skeleton/render_tags.py --declaration .skeleton/project.json 2>/dev/null); rc=$?
    [ "$rc" -eq 1 ] && { echo off; return 0; }
    [ "$rc" -eq 0 ] || return 1
    python3 -I -c 'import json, sys; print("on" if json.load(sys.stdin).get("skip_pull_requests") else "off")' <<<"$json"
}
# gate_listing_ok <root>: 0 when gate.yml is listed exactly when the project's mode says it should be. The base
# branch is passed: a CI checkout has no origin/HEAD, and the helper then refuses to guess.
gate_listing_ok() {
    local root=$1 mode out
    mode=$(declared_mode "$root") || { echo "the release_tags declaration could not be read"; return 1; }
    out=$(python3 -I "$root/.github/scripts/pr-workflows" main 2>/dev/null) || { echo "the helper failed"; return 1; }
    if [ "$mode" = on ]; then
        ! grep -qx 'gate.yml' <<<"$out" || { echo "tags-only mode, yet gate.yml is listed: $out"; return 1; }
    else
        grep -qx 'gate.yml' <<<"$out" || { echo "gate.yml not listed: $out"; return 1; }
    fi
}
# gate_project <on|off> <gate.yml on-block>: a throwaway project holding the helper, the reader, a project.json
# that sets the mode or declares no block, and a gate.yml with the given triggers. Prints its path.
gate_project() {
    local dir
    dir=$(mktemp -d "$TMP/gate.XXXXXX")
    fixture "$dir"
    mkdir -p "$dir/.skeleton"
    cp "$HERE/../../.skeleton/render" "$HERE"/../../.skeleton/render_*.py "$dir/.skeleton/"
    if [ "$1" = on ]; then
        printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "release_tags": {"workflow": ".github/workflows/gate.yml", "kinds": ["staging"], "required_jobs": ["tag verdict"], "skip_default_branch_push": true, "skip_pull_requests": true}}\n' > "$dir/.skeleton/project.json"
    else
        printf '{"version": 3, "toolchain": {"profiles": {"base": []}}}\n' > "$dir/.skeleton/project.json"
    fi
    printf 'name: gate\n%s\njobs: {}\n' "$2" > "$dir/.github/workflows/gate.yml"
    echo "$dir"
}
# gate_case <label> <on|off> <expected: 0 passes, 1 fails> <on-block>
gate_case() {
    local root msg rc
    root=$(gate_project "$2" "$4")
    msg=$(gate_listing_ok "$root"); rc=$?
    if { [ "$3" = 0 ] && [ "$rc" -eq 0 ]; } || { [ "$3" = 1 ] && [ "$rc" -ne 0 ]; }; then ok "$1"; else bad "$1 (rc=$rc $msg)"; fi
}

echo "pr-workflows: gate.yml follows the project's mode"
PR_ON='on:
  pull_request:
    types: [opened, synchronize]'
TAG_ON='on:
  push:
    tags: ["v*"]'
gate_case "without the mode, a gate.yml on pull requests is listed" off 0 "$PR_ON"
gate_case "without the mode, a gate.yml missing from the list still fails (must stay failing)" off 1 "$TAG_ON"
gate_case "in tags-only mode, a gate.yml with no pull_request trigger is not listed" on 0 "$TAG_ON"
gate_case "in tags-only mode, a gate.yml that still runs on pull requests fails" on 1 "$PR_ON"
# gate_unreadable <label> <gate.yml on-block> <break>: the declaration cannot be read, so the check must fail with the
# read error. With a pull request trigger, a reader error taken for mode off would pass: that is the case that
# tells the two apart; the tag-only variant fails either way and only pins the message.
gate_unreadable() {
    local root msg rc
    root=$(gate_project on "$2")
    case $3 in
        json) printf '{not json' > "$root/.skeleton/project.json" ;;
        crash) rm "$root/.skeleton/render" ;;
    esac
    msg=$(gate_listing_ok "$root"); rc=$?
    if [ "$rc" -ne 0 ] && [[ $msg == *"declaration could not be read"* ]]; then ok "$1"; else bad "$1 (rc=$rc $msg)"; fi
}
gate_unreadable "an unreadable declaration beside a pull request gate.yml fails with the read error, never as mode off" "$PR_ON" json
gate_unreadable "…the same beside a tag-only gate.yml" "$TAG_ON" json
gate_unreadable "a reader that crashes (render missing) beside a pull request gate.yml fails with the read error" "$PR_ON" crash

echo "pr-workflows: this repository"
if [ -x "$SCRIPT" ]; then ok "the helper is executable"; else bad "the helper is executable"; fi
msg=$(gate_listing_ok "$(cd "$HERE/../.." && pwd)") && ok "this repo's gate.yml is listed unless the project is tags-only" || bad "$msg"

echo
echo "pr-workflows: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
