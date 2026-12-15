#!/usr/bin/env bash
# .github/scripts/tested-tree against a throwaway git repository and a fake `gh` on the
# PATH that answers from files. No network, no sleep. One case per condition (C1 to
# C5), the shadow mode, and every failure that must fall back to the full run.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

REPO=acme/proj
repo=$tmp/repo
fake=$tmp/fake
mkdir -p "$tmp/bin" "$fake" "$repo"

# The fake gh: `gh api <endpoint>` answers from $FAKE_DIR; a missing file is a failed call.
cat > "$tmp/bin/gh" <<'F'
#!/usr/bin/env bash
[[ $1 == api ]] || exit 2
ep=$2
echo "$ep" >> "$FAKE_DIR/calls"
case $ep in
  */commits/*/pulls) f=pulls.json ;;
  */actions/workflows/gate.yml/runs\?*) f=runs.json ;;
  */actions/runs/*/artifacts\?*) id=${ep#*/actions/runs/}; f=artifacts-${id%%/*}.json ;;
  *) exit 1 ;;
esac
[[ -f $FAKE_DIR/$f ]] || exit 1
cat "$FAKE_DIR/$f"
F
chmod +x "$tmp/bin/gh"

git -C "$repo" init -q -b main
git -C "$repo" config user.email t@t
git -C "$repo" config user.name t
git -C "$repo" config commit.gpgsign false
commit() { # commit <file> : a commit that changes <file>
  mkdir -p "$repo/$(dirname "$1")"
  echo "$RANDOM$RANDOM" >> "$repo/$1"
  git -C "$repo" add "$1"
  git -C "$repo" commit -q -m "change $1"
  git -C "$repo" rev-parse HEAD
}
commit base.txt >/dev/null
S=$(commit internal/x.go)              # an ordinary squash
S_CI=$(commit .github/workflows/gate.yml)
S_SUM=$(commit go.sum)       # a lockfile is no longer sensitive
S_SCRIPT=$(commit .github/scripts/tested-tree)
S_PROJ=$(commit .skeleton/project.json)
S_MD=$(commit docs/a.md)
git -C "$repo" commit -q --allow-empty -m "empty"
S_EMPTY=$(git -C "$repo" rev-parse HEAD)
git -C "$repo" checkout -q -b side
commit side.txt >/dev/null
git -C "$repo" checkout -q main
commit main2.txt >/dev/null
git -C "$repo" merge -q --no-ff -m "merge side" side
S_MERGE=$(git -C "$repo" rev-parse HEAD)
before_of() { git -C "$repo" rev-parse "$1^1" 2>/dev/null || true; }
tree_of() { git -C "$repo" rev-parse "$1^{tree}"; }
T=$(tree_of "$S")
OTHER_TREE=8315a3e000000000000000000000000000000000   # the tree a rerun tested, not the squash's
HEAD_SHA=c5d5ebbc5d5ebbc5d5ebbc5d5ebbc5d5ebbc5d5e
RUN_ID=40311158294

good_pulls() { # good_pulls <merge sha> : one merged PR from this repository
  jq -n --arg s "$1" --arg r "$REPO" --arg h "$HEAD_SHA" \
    '[{number: 235, merged_at: "2026-10-26T11:01:00Z", merge_commit_sha: $s, base: {ref: "main"}, head: {sha: $h, repo: {full_name: $r}}}]'
}
good_runs() {
  jq -n --arg r "$REPO" --argjson id "$RUN_ID" \
    '{total_count: 1, workflow_runs: [{id: $id, status: "completed", conclusion: "success", path: ".github/workflows/gate.yml", head_repository: {full_name: $r}, repository: {full_name: $r}}]}'
}
artifacts() { # artifacts <name>... : the run's artifacts, not expired
  printf '%s\n' "$@" | jq -R '{name: ., expired: false}' | jq -s '{total_count: length, artifacts: .}'
}
reset() { # the good state for sha $1 (default: the ordinary squash)
  rm -rf "$fake"; mkdir -p "$fake"
  good_pulls "${1:-$S}" > "$fake/pulls.json"
  good_runs > "$fake/runs.json"
  artifacts "gate-tested-$T-a1" > "$fake/artifacts-$RUN_ID.json"
}

fails=0
# check <name> <expected skip> <expected skip_make_all> <reason substring> [VAR=value ...]
check() {
  local name=$1 want=$2 want_bo=$3 sub=$4; shift 4
  local out sha=$S a
  for a in "$@"; do [[ $a == GITHUB_SHA=* ]] && sha=${a#GITHUB_SHA=}; done
  out=$(cd "$repo" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp" FAKE_DIR="$fake" \
    GITHUB_SHA="$sha" BEFORE="$(before_of "$sha")" GITHUB_REPOSITORY="$REPO" GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main SKELETON_DEFAULT_BRANCH=main \
    SKELETON_SKIP_TESTED_TREE=true GITHUB_OUTPUT="$tmp/output" GITHUB_STEP_SUMMARY="$tmp/summary" "$@" \
    "$here/tested-tree" 2>&1) || { echo "FAIL $name: the script failed (it must never)"; fails=$((fails + 1)); return; }
  if [[ $out != *"skip=$want"* || $out != *"skip_make_all=$want_bo"* || $out != *"$sub"* ]]; then
    echo "FAIL $name: wanted skip=$want skip_make_all=$want_bo and '$sub', got:"; echo "$out" | sed 's/^/    /'
    fails=$((fails + 1))
  fi
}

# 1. Everything holds: skip, back-office tested too.
reset; check "green PR, same tree, back-office tested" true true "tested green by run $RUN_ID of PR #235"
# 2. Shards only (the PR's back-office did not run).
reset; artifacts "gate-tested-$T-a0" > "$fake/artifacts-$RUN_ID.json"
check "shards only (bo0)" true false "the make all job still runs"
# 3. A rerun kept the old GITHUB_SHA, its artifact names another tree.
reset; artifacts "gate-tested-$OTHER_TREE-a1" > "$fake/artifacts-$RUN_ID.json"
check "rerun tested another tree" false false "C5"
# 4. A base that moved is the same thing: the artifact is for another tree.
reset; artifacts "gate-tested-$(printf 'a%.0s' $(seq 40))-a1" > "$fake/artifacts-$RUN_ID.json"
check "base moved, other tree" false false "C5"
# 5. No pull request (a direct push).
reset; echo '[]' > "$fake/pulls.json"
check "no pull request" false false "C3"
# 6. Two pull requests.
reset; jq -s 'add' "$fake/pulls.json" "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "two pull requests" false false "C3"
# 7. merge_commit_sha is another commit.
reset; good_pulls "$S_MD" > "$fake/pulls.json"
check "merge_commit_sha differs" false false "merge_commit_sha"
# 8. A fork.
reset; jq '.[0].head.repo.full_name = "evil/proj"' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "fork" false false "another repository"
# 9. A deleted head repository.
reset; jq '.[0].head.repo = null' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "head repository gone" false false "another repository"
# 10. The pull request is not merged.
reset; jq '.[0].merged_at = null' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "not merged" false false "not merged"
# 11. The pull request targets another branch.
reset; jq '.[0].base.ref = "dev"' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "base is not main" false false "does not target main"
# 12. The run failed.
reset; jq '.workflow_runs[0].conclusion = "failure"' "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "run failed (flake-guard red)" false false "C4"
# 13. The run is still going.
reset; jq '.workflow_runs[0].status = "in_progress" | .workflow_runs[0].conclusion = null' "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "run in progress" false false "C4"
# 14. The run is another workflow's path.
reset; jq '.workflow_runs[0].path = ".github/workflows/evil.yml"' "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "run of another workflow file" false false "C4"
# 15. More than 100 runs: truncated.
reset; jq '.total_count = 101' "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "runs truncated" false false "more than 100"
# 16. No artifact.
reset; echo '{"total_count":0,"artifacts":[]}' > "$fake/artifacts-$RUN_ID.json"
check "no artifact (docs-only PR run)" false false "C5"
# 17. Two ci-tested artifacts (one could be forged).
reset; artifacts "gate-tested-$T-a1" "gate-tested-$T-a0" > "$fake/artifacts-$RUN_ID.json"
check "two ci-tested artifacts" false false "C5"
# 18. An invalid artifact name.
reset; artifacts "gate-tested-$T-a1; rm -rf" > "$fake/artifacts-$RUN_ID.json"
check "invalid artifact name" false false "C5"
reset; artifacts "gate-tested-${T:0:39}Z-a1" > "$fake/artifacts-$RUN_ID.json"
check "non-hex tree in the artifact name" false false "C5"
# 18b. A tree the App's check gated is recorded with its source: accepted for that exact tree, the make all flag read
# as before. A local attestation is never recorded, so an `-attest` record is refused whatever the make all flag.
for src in app ci; do
  reset; artifacts "gate-tested-$T-a0-$src" > "$fake/artifacts-$RUN_ID.json"
  check "a tree proven by $src (a0)" true false "($(printf 'gate-tested-%s-a0-%s' "$T" "$src"))"
  reset; artifacts "gate-tested-$T-a1-$src" > "$fake/artifacts-$RUN_ID.json"
  check "a tree proven by $src (a1)" true true "tested green by run $RUN_ID of PR #235"
done
# ... never a source outside the closed set, a malformed suffix, or another tree's record.
for bad in attest other App ATTEST app-extra app- "" "app;id" "app app" " app"; do
  reset; artifacts "gate-tested-$T-a0-$bad" > "$fake/artifacts-$RUN_ID.json"
  check "an artifact with the source '$bad': refused" false false "C5"
done
reset; artifacts "gate-tested-$OTHER_TREE-a0-app" > "$fake/artifacts-$RUN_ID.json"
check "an app record for another tree" false false "C5"
reset; artifacts "gate-tested-${T:0:39}Z-a0-app" > "$fake/artifacts-$RUN_ID.json"
check "an app record with a non-hex tree" false false "C5"
for ran in 0 1; do
  reset; artifacts "gate-tested-$T-a$ran-attest" > "$fake/artifacts-$RUN_ID.json"
  check "an -a$ran-attest record (a local attestation): refused" false false "C5"
done
# 18c. A pull request whose harness the router cut (scope none or docs) is recorded `-route`: its make all proved the
# tree, its harness proved nothing. A push reading it skips make all alone, and never the harness or the pins, which
# decide again there. Without a make all run (a0) it proves nothing, and another live record makes two.
reset; artifacts "gate-tested-$T-a1-route" > "$fake/artifacts-$RUN_ID.json"; : > "$tmp/output"
check "an -a1-route record: make all skipped, harness and pins not" false true "tested green by run $RUN_ID of PR #235"
[[ $(tr '\n' ' ' < "$tmp/output") == "skip=false skip_make_all=true " ]] || { echo "FAIL -a1-route keys not written, or a skip=true among them"; fails=$((fails + 1)); }
check "an -a1-route record states the harness and pins still run" false true "harness and action pins still run"
reset; artifacts "gate-tested-$T-a0-route" > "$fake/artifacts-$RUN_ID.json"
check "an -a0-route record skips nothing" false false "proves nothing"
reset; artifacts "gate-tested-$T-a1-route" > "$fake/artifacts-$RUN_ID.json"
check "an -a1-route record, the switch in shadow: reported, never skipped" false false "SHADOW" SKELETON_SKIP_TESTED_TREE=
reset; artifacts "gate-tested-$T-a1-route" "gate-tested-$T-a1" > "$fake/artifacts-$RUN_ID.json"
check "a route record beside a ci record: two records, none trusted" false false "C5"
reset; artifacts "gate-tested-$T-a1-route" "gate-tested-$T-a0-route" > "$fake/artifacts-$RUN_ID.json"
check "two route records: none trusted" false false "C5"
reset; artifacts "gate-tested-$OTHER_TREE-a1-route" > "$fake/artifacts-$RUN_ID.json"
check "a route record for another tree" false false "C5"
for bad in route-extra Route ROUTE "route;id" "-route" "routes" "route route"; do
  reset; artifacts "gate-tested-$T-a1-$bad" > "$fake/artifacts-$RUN_ID.json"
  check "an artifact with the source '$bad': refused" false false "C5"
done
reset; artifacts "gate-tested-$T-a0-app" "gate-tested-$T-a1" > "$fake/artifacts-$RUN_ID.json"
check "an app record beside a ci record: two records, none trusted" false false "C5"
reset; artifacts "gate-tested-$T-a0-app" > "$fake/artifacts-$RUN_ID.json"
jq --arg r "$REPO" '.total_count = 2 | .workflow_runs = [{id: 9, status: "completed", conclusion: "failure", path: ".github/workflows/gate.yml", head_repository: {full_name: $r}, repository: {full_name: $r}}] + .workflow_runs' \
  "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "a newer red run vetoes an older green run's app record" false false "C4"
reset; artifacts "gate-tested-$T-a0-app" > "$fake/artifacts-$RUN_ID.json"
check "an app record, the switch in shadow: reported, never skipped" false false "SHADOW" SKELETON_SKIP_TESTED_TREE=
check "an app record, the switch off: nothing computed" false false "switch off" SKELETON_SKIP_TESTED_TREE=false
check "an app record on a pull request event: C1" false false "C1" GITHUB_EVENT_NAME=pull_request
# 19. An expired artifact.
reset; jq '.artifacts[0].expired = true' "$fake/artifacts-$RUN_ID.json" > "$fake/a2" && mv "$fake/a2" "$fake/artifacts-$RUN_ID.json"
check "expired artifact" false false "C5"
# 20. gh fails (no file: exit 1), at each of the three calls.
reset; rm "$fake/pulls.json"
check "gh fails on the pull requests" false false "C3"
reset; rm "$fake/runs.json"
check "gh fails on the runs" false false "C4"
reset; rm "$fake/artifacts-$RUN_ID.json"
check "gh fails on the artifacts" false false "C5"
# 21. Invalid JSON.
reset; echo 'not json' > "$fake/pulls.json"
check "invalid JSON from the pulls" false false "C3"
reset; echo '{"total_count": "many"}' > "$fake/runs.json"
check "wrong shape from the runs" false false "C4"
# 22. A non-hex sha in the API answer.
reset; jq '.[0].merge_commit_sha = "zzzz"' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "non-hex merge_commit_sha" false false "merge_commit_sha"
reset; jq '.[0].head.sha = "main; echo pwned"' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "invalid head sha" false false "invalid head"
reset; jq '.[0].number = "1; id"' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
check "invalid pull request number" false false "invalid pull request number"
# 23. A sensitive file in the diff.
for pair in "gate.yml:$S_CI:.github/workflows/gate.yml" "the script:$S_SCRIPT:.github/scripts/tested-tree" "project.json:$S_PROJ:.skeleton/project.json"; do
  IFS=: read -r label sha file <<<"$pair"
  reset "$sha"
  artifacts "gate-tested-$(tree_of "$sha")-a1" > "$fake/artifacts-$RUN_ID.json"
  out=$(cd "$repo" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp" FAKE_DIR="$fake" GITHUB_SHA="$sha" BEFORE="$(before_of "$sha")" GITHUB_REPOSITORY="$REPO" \
    GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main SKELETON_DEFAULT_BRANCH=main SKELETON_SKIP_TESTED_TREE=true GITHUB_OUTPUT="$tmp/output2" "$here/tested-tree" 2>&1)
  [[ $out == *"skip=false"* && $out == *"C2"* && $out == *"$file"* ]] || { echo "FAIL sensitive $label: $out"; fails=$((fails + 1)); }
done
# 23b. A push of several commits (a rebase merge): earlier ones touched the script and project.json.
reset "$S_MD"; artifacts "gate-tested-$(tree_of "$S_MD")-a1" > "$fake/artifacts-$RUN_ID.json"
check "rebase merge hiding sensitive files in earlier commits" false false "not exactly one commit" GITHUB_SHA="$S_MD" BEFORE="$S_SUM"
reset; check "BEFORE absent" false false "not exactly one commit" BEFORE=
reset; check "BEFORE not hex" false false "not exactly one commit" "BEFORE=x;y"
# 23c. A commit that changes no file.
reset "$S_EMPTY"; check "empty commit" false false "changes no file" GITHUB_SHA="$S_EMPTY"
# 23d. A merge commit (two parents) whose tree was tested: the tree is what counts.
reset "$S_MERGE"; artifacts "gate-tested-$(tree_of "$S_MERGE")-a0" > "$fake/artifacts-$RUN_ID.json"
check "merge commit with a tested tree" true false "make all job still runs" GITHUB_SHA="$S_MERGE"
# 23e. More than 100 artifacts.
reset; jq '.total_count = 101' "$fake/artifacts-$RUN_ID.json" > "$fake/a2" && mv "$fake/a2" "$fake/artifacts-$RUN_ID.json"
check "artifacts truncated" false false "C5"
# 24. Events that are not a push to main.
reset; check "pull_request event" false false "C1" GITHUB_EVENT_NAME=pull_request
reset; check "push to another branch" false false "C1" GITHUB_REF=refs/heads/dev
# 25. The switch: absent or empty is shadow (decides, skips nothing), another value is off.
reset; out=$(cd "$repo" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp" FAKE_DIR="$fake" GITHUB_SHA="$S" BEFORE="$(before_of "$S")" GITHUB_REPOSITORY="$REPO" \
  GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main SKELETON_DEFAULT_BRANCH=main "$here/tested-tree" 2>&1)
[[ $out == *"skip=false"* && $out == *"SHADOW"* && $out == *"would skip"* ]] || { echo "FAIL shadow (absent): $out"; fails=$((fails + 1)); }
reset; check "shadow when empty" false false "SHADOW" SKELETON_SKIP_TESTED_TREE=
reset; rm "$fake/runs.json"; check "shadow still says why it would not skip" false false "full run: C4" SKELETON_SKIP_TESTED_TREE=
reset; check "switch false" false false "switch off" SKELETON_SKIP_TESTED_TREE=false
reset; check "switch TRUE (case) is off" false false "switch off" SKELETON_SKIP_TESTED_TREE=TRUE
reset; : > "$fake/calls"; check "switch off makes no call" false false "switch off" SKELETON_SKIP_TESTED_TREE=false
[[ ! -s $fake/calls ]] || { echo "FAIL switch off called the API"; fails=$((fails + 1)); }
# 26. Bad inputs.
reset; check "empty GITHUB_SHA" false false "not a commit id" GITHUB_SHA=
reset; check "uppercase GITHUB_SHA" false false "not a commit id" GITHUB_SHA="$(tr a-f A-F <<<"$S")"
reset; check "a sha git does not know" false false "cannot read" GITHUB_SHA=0000000000000000000000000000000000000001
reset; check "malformed repository" false false "not owner/name" "GITHUB_REPOSITORY=a b/c;d"
for bad in acme/.. acme/. ../app .acme/app; do
  reset; check "repository '$bad' names a dot part" false false "not owner/name" "GITHUB_REPOSITORY=$bad"
done
OLDREPO=$REPO; REPO=acme/repo.name
reset; check "a repository name with an inner dot is allowed (must remain allowed)" true true "tested green by run $RUN_ID of PR #235"
REPO=$OLDREPO
# 27. The first commit has no parent.
root=$(git -C "$repo" rev-list --max-parents=0 HEAD)
reset "$root"; check "root commit" false false "cannot read the parent" GITHUB_SHA="$root"
# 28. The outputs reach $GITHUB_OUTPUT and the summary.
reset; : > "$tmp/output"; : > "$tmp/summary"; check "outputs written" true true "SKIP"
grep -qx 'skip=true' "$tmp/output" && grep -qx 'skip_make_all=true' "$tmp/output" && grep -q '^### tested-tree$' "$tmp/summary" \
  || { echo "FAIL outputs or summary not written"; fails=$((fails + 1)); }
# 29. Several runs on the head: the second one holds the artifact.
reset
jq --arg r "$REPO" '.total_count = 2 | .workflow_runs += [{id: 7, status: "completed", conclusion: "success", path: ".github/workflows/gate.yml", head_repository: {full_name: $r}, repository: {full_name: $r}}]' \
  "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
mv "$fake/artifacts-$RUN_ID.json" "$fake/artifacts-7.json"
check "the artifact is in the second green run" true true "run 7"

# 29b. A newer red run after an older green one that left the artifact (the API lists newest first).
reset
jq --arg r "$REPO" '.total_count = 2 | .workflow_runs = [{id: 9, status: "completed", conclusion: "failure", path: ".github/workflows/gate.yml", head_repository: {full_name: $r}, repository: {full_name: $r}}] + .workflow_runs' \
  "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "newer red run after an older green one" false false "C4"
# ... a newer run still in progress is doubt too
reset
jq --arg r "$REPO" '.total_count = 2 | .workflow_runs = [{id: 9, status: "in_progress", conclusion: null, path: ".github/workflows/gate.yml", head_repository: {full_name: $r}, repository: {full_name: $r}}] + .workflow_runs' \
  "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "newer run in progress after an older green one" false false "C4"
# ... and a newer green run over an older red one stays allowed
reset
jq --arg r "$REPO" '.total_count = 2 | .workflow_runs += [{id: 3, status: "completed", conclusion: "failure", path: ".github/workflows/gate.yml", head_repository: {full_name: $r}, repository: {full_name: $r}}]' \
  "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "newest run green, an older one red" true true "tested green by run $RUN_ID"
# 29c. A run from a fork: head_repository or repository is not this repository.
reset; jq '.workflow_runs[0].head_repository.full_name = "evil/proj"' "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "run whose head_repository is a fork" false false "C4"
reset; jq '.workflow_runs[0].repository.full_name = "evil/proj"' "$fake/runs.json" > "$fake/r2" && mv "$fake/r2" "$fake/runs.json"
check "run whose repository is another" false false "C4"

# 30. A lockfile is no longer sensitive (the nightly saves the cache).
reset "$S_SUM"; artifacts "gate-tested-$(tree_of "$S_SUM")-a1" > "$fake/artifacts-$RUN_ID.json"
check "go.sum is an ordinary change" true true "tested green" GITHUB_SHA="$S_SUM"
# 31. The suffix letter is the make all flag; a1 and a0 are in cases 1 and 2 above.
# 32. Every case exits 0 (check fails otherwise) and writes both keys; one per verdict here.
reset; rm "$fake/runs.json"; : > "$tmp/output"; check "keys on a full run" false false "full run"
grep -qx 'skip=false' "$tmp/output" && grep -qx 'skip_make_all=false' "$tmp/output" || { echo "FAIL full run keys not written"; fails=$((fails + 1)); }
reset; artifacts "gate-tested-$T-a0" > "$fake/artifacts-$RUN_ID.json"; : > "$tmp/output"; check "keys on a0" true false "make all job still runs"
grep -qx 'skip=true' "$tmp/output" && grep -qx 'skip_make_all=false' "$tmp/output" || { echo "FAIL a0 keys not written"; fails=$((fails + 1)); }
# 33. The default branch is a parameter, validated.
run_with() { # run_with <ref> <default> [VAR=value ...]: the ordinary squash on that ref
  local ref=$1 def=$2; shift 2
  (cd "$repo" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp" FAKE_DIR="$fake" GITHUB_SHA="$S" BEFORE="$(before_of "$S")" GITHUB_REPOSITORY="$REPO" \
    GITHUB_EVENT_NAME=push GITHUB_REF="$ref" SKELETON_DEFAULT_BRANCH="$def" SKELETON_SKIP_TESTED_TREE=true GITHUB_OUTPUT="$tmp/output" "$@" "$here/tested-tree" 2>&1)
}
reset; out=$(run_with refs/heads/dev main)
[[ $out == *"skip=false"* && $out == *"C1"* ]] || { echo "FAIL a ref that is not the default branch: $out"; fails=$((fails + 1)); }
reset; out=$(run_with refs/heads/main trunk)
[[ $out == *"skip=false"* && $out == *"C1"* ]] || { echo "FAIL main with default trunk: $out"; fails=$((fails + 1)); }
for bad in "" "a..b" "x y" 'm;id'; do
  reset; out=$(run_with refs/heads/main "$bad")
  [[ $out == *"skip=false"* && $out == *"skip_make_all=false"* && $out == *"not a branch name"* ]] || { echo "FAIL invalid default branch '$bad': $out"; fails=$((fails + 1)); }
done
# a pull request that targets another branch than the default is refused (C3) whatever C1 said
reset; jq '.[0].base.ref = "dev"' "$fake/pulls.json" > "$fake/p2" && mv "$fake/p2" "$fake/pulls.json"
out=$(run_with refs/heads/main main); [[ $out == *"skip=false"* && $out == *"does not target main"* ]] || { echo "FAIL base vs default: $out"; fails=$((fails + 1)); }
# 34. The schedule: the nightly, which reads neither the default branch nor BEFORE.
sched() { # sched <switch value or UNSET>
  local -a sw=(); [[ $1 == UNSET ]] || sw=("SKELETON_SKIP_TESTED_TREE=$1")
  (cd "$repo" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp" FAKE_DIR="$fake" GITHUB_REPOSITORY="$REPO" GITHUB_EVENT_NAME=schedule \
    GITHUB_REF=refs/heads/main GITHUB_OUTPUT="$tmp/output" ${sw[@]+"${sw[@]}"} "$here/tested-tree" 2>&1)
}
reset; : > "$tmp/output"; out=$(sched true)
[[ $out == *"skip=false"* && $out == *"skip_make_all=false"* && $out == *"nightly: full run"* ]] || { echo "FAIL schedule, switch true: $out"; fails=$((fails + 1)); }
grep -qx 'skip=false' "$tmp/output" && grep -qx 'skip_make_all=false' "$tmp/output" || { echo "FAIL schedule keys (true)"; fails=$((fails + 1)); }
for v in "" false yes UNSET; do
  reset; : > "$tmp/output"; out=$(sched "$v")
  [[ $out == *"skip=true"* && $out == *"skip_make_all=true"* && $out == *"nightly: the skip is not live"* ]] || { echo "FAIL schedule idles with '$v': $out"; fails=$((fails + 1)); }
  grep -qx 'skip=true' "$tmp/output" && grep -qx 'skip_make_all=true' "$tmp/output" || { echo "FAIL schedule keys ('$v')"; fails=$((fails + 1)); }
done
# 35. The switch `yes` is off on a push too.
reset; : > "$fake/calls"; check "switch yes is off" false false "switch off" SKELETON_SKIP_TESTED_TREE=yes
[[ ! -s $fake/calls ]] || { echo "FAIL switch yes called the API"; fails=$((fails + 1)); }
# 36. A push on the default branch with GITHUB_OUTPUT unset still prints both keys and exits 0.
reset; out=$(cd "$repo" && env -i PATH="$tmp/bin:$PATH" HOME="$tmp" FAKE_DIR="$fake" GITHUB_SHA="$S" BEFORE="$(before_of "$S")" GITHUB_REPOSITORY="$REPO" \
  GITHUB_EVENT_NAME=push GITHUB_REF=refs/heads/main SKELETON_DEFAULT_BRANCH=main SKELETON_SKIP_TESTED_TREE=true "$here/tested-tree"); rc=$?
[[ $rc == 0 && $out == *"skip=true"* && $out == *"skip_make_all=true"* ]] || { echo "FAIL no GITHUB_OUTPUT: rc=$rc $out"; fails=$((fails + 1)); }

[[ $fails == 0 ]] || { echo "tested-tree.test: $fails failed"; exit 1; }
echo "tested-tree.test: ok"
