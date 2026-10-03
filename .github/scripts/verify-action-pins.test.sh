#!/usr/bin/env bash
# Feed verify-action-pins.sh the refs it is meant to reject and the ones it is
# meant to let through. Same discipline as check-doc-links.test.sh: every fixture
# here was written by breaking its own rule and watching the checker flip, because
# a guard that only ever passes proves nothing.
#
# The tag resolver is injected (PIN_RESOLVER), so the mismatch, unresolvable
# and lookup-failure cases are deterministic and the suite needs no network.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/verify-action-pins.sh"
PASS=0
FAIL=0

GOOD_SHA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OTHER_SHA=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

TMPROOT=$(mktemp -d)
trap 'rm -rf "$TMPROOT"' EXIT

TAG_OBJ_SHA=cccccccccccccccccccccccccccccccccccccccc
NESTED_TAG_OBJ_SHA=dddddddddddddddddddddddddddddddddddddddd

# A stub resolver speaking the API's shape: it takes a path and prints
# "<object.type> <object.sha>". `v7` is a lightweight tag on GOOD_SHA; `v8` is an
# annotated tag whose object is itself a tag (both must be peeled); `v6` exists
# only as a *branch*. It also answers `commits/<anything>` the way GitHub does —
# any committish resolves there — so a regression back to that endpoint turns the
# SHA, short-SHA and branch cases below green and this suite red. When PIN_LOG is
# set, every path asked is appended to it, which is how the cache is counted.
STUB="$TMPROOT/resolver"
cat >"$STUB" <<STUBEOF
#!/usr/bin/env bash
[ -n "\${PIN_LOG:-}" ] && echo "\$1" >>"\$PIN_LOG"
case "\$1" in
  repos/*/git/ref/tags/v7) echo "commit $GOOD_SHA" ;;
  repos/*/git/ref/tags/v8) echo "tag $TAG_OBJ_SHA" ;;
  repos/*/git/tags/$TAG_OBJ_SHA) echo "tag $NESTED_TAG_OBJ_SHA" ;;
  repos/*/git/tags/$NESTED_TAG_OBJ_SHA) echo "commit $GOOD_SHA" ;;
  repos/*/git/ref/heads/v6) echo "commit $GOOD_SHA" ;;
  repos/*/commits/*) echo "commit $GOOD_SHA" ;;
  *) echo "gh: Not Found (HTTP 404)"; exit 1 ;;
esac
STUBEOF

# A stub that fails the way a network does — non-zero with a message that is not a
# 404. The distinction it proves is the one an offline laptop hits on 15 good pins.
DOWN="$TMPROOT/resolver-down"
cat >"$DOWN" <<'DOWNEOF'
#!/usr/bin/env bash
echo "dial tcp: lookup api.github.com: no such host"
exit 1
DOWNEOF

# A `gh` that always fails, so `gh auth status` cannot succeed. Emptying PATH is not
# enough: gh sits in /usr/bin on Debian and is preinstalled on GitHub runners, so a
# PATH of /usr/bin:/bin hid it on macOS only — and the fixtures below would have
# turned `make all` red on Linux instead.
NOGH="$TMPROOT/nogh"
mkdir -p "$NOGH"
printf '#!/bin/sh\nexit 1\n' >"$NOGH/gh"
chmod +x "$STUB" "$DOWN" "$NOGH/gh"

# run_case <label> <want-exit> <uses-line> [rel path] [want-output substring] [resolver]
run_case() {
  local label="$1" want="$2" line="$3" rel="${4:-.github/workflows/ci.yml}"
  run_file "$label" "$want" "$(printf 'jobs:\n  build:\n    steps:\n      - %s\n' "$line")" \
    "$rel" "${5:-}" "${6:-$STUB}"
}

# run_file <label> <want-exit> <whole file> [rel path] [want-output substring] [resolver]
run_file() {
  local label="$1" want="$2" content="$3" rel="${4:-.github/workflows/ci.yml}" want_out="${5:-}" resolver="${6:-$STUB}"
  local tmp
  tmp="$(mktemp -d)"
  # Cleared as it fires: a RETURN trap outlives the function that set it, and would
  # otherwise fire again when run_case returns, with this `tmp` out of scope.
  trap 'rm -rf "$tmp"; trap - RETURN' RETURN

  mkdir -p "$tmp/$(dirname "$rel")"
  printf '%s\n' "$content" >"$tmp/$rel"

  local out got
  out="$(PIN_RESOLVER="$resolver" bash "$SCRIPT" "$tmp/$rel" 2>&1)"
  got=$?

  if [ "$got" != "$want" ]; then
    echo "  FAIL $label (want exit $want, got $got)"
    echo "       $out"
    FAIL=$((FAIL + 1))
    return
  fi
  if [ -n "$want_out" ] && [[ "$out" != *"$want_out"* ]]; then
    echo "  FAIL $label (output missing '$want_out')"
    echo "       $out"
    FAIL=$((FAIL + 1))
    return
  fi
  echo "  ok   $label"
  PASS=$((PASS + 1))
}

echo "verify-action-pins:"

run_case 'a SHA whose comment resolves passes' 0 "uses: actions/checkout@$GOOD_SHA # v7"
run_case 'a mutable tag fails'                 1 'uses: actions/checkout@v7' '' 'mutable ref'
run_case 'a short SHA fails'                   1 'uses: actions/checkout@aaaaaaa' '' 'mutable ref'
# The case most repos miss: the comment is the only human-readable half, so an
# attacker SHA beside a reassuring `# v7` must not read as compliant.
run_case 'a comment naming another commit fails' 1 "uses: actions/checkout@$OTHER_SHA # v7" '' 'resolves to'
run_case 'a comment naming no tag at all fails'  1 "uses: actions/checkout@$GOOD_SHA # v9" '' 'does not exist'
run_case 'a SHA with no comment fails'         1 "uses: actions/checkout@$GOOD_SHA" '' 'pinned with no'
run_case 'quoting does not hide a mutable tag' 1 'uses: "actions/checkout@v7"' '' 'mutable ref'
run_case 'trailing comment prose is tolerated' 0 "uses: actions/checkout@$GOOD_SHA # v7 (pinned 2026-08)"
# The shape agent-implement.yml pins claude-code-action with, and which its own
# suites assert verbatim: the version first, the CLI it installs after.
run_case 'a version with the installed CLI after it passes' 0 \
  "uses: anthropics/claude-code-action@$GOOD_SHA # v7 (installs Claude Code 2.1.284)"
run_case 'the prose after the tag is never read as the tag' 1 \
  "uses: anthropics/claude-code-action@$GOOD_SHA # v9 (installs v7)" '' 'does not exist'

# The comment must name a *tag*. The commits endpoint takes any committish, so the
# SHA itself, an abbreviation of it, or a branch named like a version all "resolved"
# to the pinned commit while saying nothing about which release it is.
run_case 'a SHA as the comment fails'          1 "uses: actions/checkout@$GOOD_SHA # $GOOD_SHA" '' 'does not exist'
run_case 'a short SHA as the comment fails'    1 "uses: actions/checkout@$GOOD_SHA # aaaaaaa" '' 'does not exist'
run_case 'a branch-only name as the comment fails' 1 "uses: actions/checkout@$GOOD_SHA # v6" '' 'does not exist'
run_case 'a comment walking out of tags/ fails' 1 "uses: actions/checkout@$GOOD_SHA # ../heads/v6" '' 'not a tag name'
run_case 'a lightweight tag passes'            0 "uses: actions/checkout@$GOOD_SHA # v7"
# An annotated tag's ref points at a tag object, not at the commit; peeled until a
# commit, through a tag of a tag.
run_case 'an annotated tag is peeled and passes' 0 "uses: actions/checkout@$GOOD_SHA # v8"
run_case 'an annotated tag on another commit fails' 1 "uses: actions/checkout@$OTHER_SHA # v8" '' 'resolves to'

# Legal YAML that GitHub accepts, and that the first version of the grep never saw.
run_case 'a flow-mapping step is scanned'      1 '{uses: actions/checkout@v7}' '' 'mutable ref'
run_case 'a quoted key is scanned'             1 '"uses": actions/checkout@v7' '' 'mutable ref'
run_case 'a space before the colon is scanned' 1 'uses : actions/checkout@v7' '' 'mutable ref'
# An empty value used to land in the "local action" arm and be skipped silently —
# a parse failure that means "pass" is worse than no guard.
run_case 'an empty uses: fails'                1 'uses:' '' 'no ref on the line'

# A subpath action is a correct pin; the API must be asked about the repository, or
# it 404s and the guard blames the tag.
run_case 'a subpath action resolves'           0 "uses: actions/checkout/init@$GOOD_SHA # v7"

# A lookup that could not be performed is reported as itself.
run_case 'a failed lookup is not blamed on the tag' 1 "uses: actions/checkout@$GOOD_SHA # v7" \
  '' 'could not resolve' "$DOWN"

# Mid-line: legal YAML the line-anchored pattern exited 0 over.
run_case 'a flow sequence is scanned'          1 'steps: [{uses: actions/checkout@v4}]' '' 'mutable ref'
# …and the cost of looking mid-line, which must not become a red gate: a shell line
# quoting the word, and a `with:` input that happens to be named `uses`.
run_case 'a run: line quoting the word passes' 0 'run: echo "uses: something"'
run_case 'a with-input named uses passes'      0 'uses: plain-value-no-repo'
# A multi-key flow mapping: correctly pinned, and mangled into a "mutable ref" until
# the value was cut at the comma. The comment sits after the closing brace, which is
# where YAML puts it — inside, `#` would swallow the rest of the mapping.
run_case 'a multi-key flow mapping resolves'   0 "{uses: actions/checkout@$GOOD_SHA, with: {ref: main}} # v7"

# Several steps on one line: only the last `uses` used to be read, so a mutable
# ref ahead of a correct pin passed. A line that cannot be read one way fails.
run_case 'several uses on one line fail'       1 \
  "steps: [{uses: evil/action@v1}, {uses: actions/checkout@$GOOD_SHA}] # v7" '' 'more than one'
# A value that is not on the line at all — a block scalar or an alias — is not
# guessed at.
run_file 'a literal block scalar value fails'  1 \
  "$(printf 'steps:\n  - uses: |\n      actions/checkout@v1\n')" '' '' 'block scalar or YAML alias'
run_file 'a folded block scalar value fails'   1 \
  "$(printf 'steps:\n  - uses: >-\n      actions/checkout@v1\n')" '' '' 'block scalar or YAML alias'
run_case 'an alias value fails'                1 'uses: *checkout' '' 'block scalar or YAML alias'
run_case 'an alias inside a flow mapping fails' 1 '{uses: *checkout}' '' 'block scalar or YAML alias'
# …while an ordinary block-style step, keys on their own lines, still passes.
run_file 'a block-style step still passes'     0 \
  "$(printf 'steps:\n  - name: checkout\n    uses: actions/checkout@%s # v7\n    with:\n      ref: main\n' "$GOOD_SHA")"

# Never third-party, so never pinnable.
run_case 'a local composite action is ignored' 0 'uses: ./.github/actions/setup'
run_case 'a container step is ignored'         0 'uses: docker://alpine:3.20'

# A composite action is third-party code run with the job's token like any
# workflow step, so a checker globbing workflows only would leave it unread.
run_case 'a composite action file is scanned' 1 'uses: actions/setup-node@v7' \
  '.github/actions/setup/action.yml' 'mutable ref'

# …and the default file list must actually reach it. Passing the path explicitly
# (above) would still pass if the pathspecs stopped matching, which is how a guard
# goes blind: this case runs with no arguments at all, inside a git repo.
tmp="$(mktemp -d)"
mkdir -p "$tmp/.github/actions/setup"
printf 'runs:\n  steps:\n    - uses: actions/setup-node@v7\n' >"$tmp/.github/actions/setup/action.yml"
git -C "$tmp" init -q
git -C "$tmp" add -A >/dev/null
out="$(cd "$tmp" && PIN_RESOLVER="$STUB" bash "$SCRIPT" 2>&1)"
if [ $? -ne 0 ] && [[ "$out" == *"mutable ref"* ]]; then
  echo "  ok   the default file list reaches a composite action"
  PASS=$((PASS + 1))
else
  echo "  FAIL the default file list missed .github/actions/**: $out"
  FAIL=$((FAIL + 1))
fi
# A composite action at the root of .github/actions/, in either extension: `**/`
# needs a directory between, so the nested pathspec alone never reaches it.
for ext in yml yaml; do
  rm -rf "$tmp/.github/actions"
  mkdir -p "$tmp/.github/actions"
  printf 'runs:\n  steps:\n    - uses: actions/setup-node@v7\n' >"$tmp/.github/actions/action.$ext"
  out="$(cd "$tmp" && PIN_RESOLVER="$STUB" bash "$SCRIPT" 2>&1)"
  if [ $? -ne 0 ] && [[ "$out" == *"mutable ref"* ]]; then
    echo "  ok   the default file list reaches .github/actions/action.$ext"
    PASS=$((PASS + 1))
  else
    echo "  FAIL the default file list missed .github/actions/action.$ext: $out"
    FAIL=$((FAIL + 1))
  fi
done
# And a default run that finds nothing at all is a failure, not a clean bill.
rm -rf "$tmp/.github/actions"
out="$(cd "$tmp" && PIN_RESOLVER="$STUB" bash "$SCRIPT" 2>&1)"
if [ $? -ne 0 ] && [[ "$out" == *"stopped matching"* ]]; then
  echo "  ok   a default run that checks nothing fails"
  PASS=$((PASS + 1))
else
  echo "  FAIL a default run over no refs reported success: $out"
  FAIL=$((FAIL + 1))
fi
rm -rf "$tmp"

# One lookup per distinct repo@tag per run, not one per ref: a repo pinning the
# same action in every job otherwise spends the API's rate limit on repeats.
# Twelve refs over two lightweight tags and one annotated tag (which costs a ref
# lookup plus two peels) must ask exactly five paths.
tmp="$(mktemp -d)"
mkdir -p "$tmp/.github/workflows"
{
  echo 'steps:'
  for _ in 1 2 3 4; do
    echo "  - uses: actions/checkout@$GOOD_SHA # v7"
    echo "  - uses: actions/setup-node@$GOOD_SHA # v7"
    echo "  - uses: actions/checkout@$GOOD_SHA # v8"
  done
} >"$tmp/.github/workflows/ci.yml"
: >"$tmp/log"
out="$(PIN_LOG="$tmp/log" PIN_RESOLVER="$STUB" bash "$SCRIPT" "$tmp/.github/workflows/ci.yml" 2>&1)"
got=$?
lookups=$(wc -l <"$tmp/log" | tr -d ' ')
if [ "$got" -eq 0 ] && [ "$lookups" -eq 5 ]; then
  echo "  ok   resolution is cached per repo@tag (12 refs, 5 lookups)"
  PASS=$((PASS + 1))
else
  echo "  FAIL cache: want exit 0 and 5 lookups, got exit $got and $lookups: $out"
  FAIL=$((FAIL + 1))
fi
rm -rf "$tmp"

# A typo in the flag must not become a filename that matches nothing and exits 0.
out="$(bash "$SCRIPT" --require-resolutions 2>&1)"
if [ $? -eq 2 ] && [[ "$out" == *"unknown option"* ]]; then
  echo "  ok   a mistyped flag is rejected"
  PASS=$((PASS + 1))
else
  echo "  FAIL a mistyped flag was treated as a path: $out"
  FAIL=$((FAIL + 1))
fi

# Without a resolver, pin format is still graded — and the run says so rather than
# reporting a clean bill of health it did not earn.
tmp="$(mktemp -d)"
mkdir -p "$tmp/.github/workflows"
printf 'steps:\n  - uses: actions/checkout@%s # v7\n' "$GOOD_SHA" >"$tmp/.github/workflows/ci.yml"
out="$(PIN_RESOLVER= PATH="$NOGH:$PATH" bash "$SCRIPT" "$tmp/.github/workflows/ci.yml" 2>&1)"
if [ $? -eq 0 ] && [[ "$out" == *"pin format only"* ]]; then
  echo "  ok   no resolver: passes and says what it skipped"
  PASS=$((PASS + 1))
else
  echo "  FAIL no resolver: want exit 0 with a note, got: $out"
  FAIL=$((FAIL + 1))
fi
out="$(PIN_RESOLVER= PATH="$NOGH:$PATH" bash "$SCRIPT" --require-resolution "$tmp/.github/workflows/ci.yml" 2>&1)"
if [ $? -ne 0 ] && [[ "$out" == *"no tag resolver"* ]]; then
  echo "  ok   --require-resolution: no resolver is a failure"
  PASS=$((PASS + 1))
else
  echo "  FAIL --require-resolution: want non-zero, got: $out"
  FAIL=$((FAIL + 1))
fi
rm -rf "$tmp"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
