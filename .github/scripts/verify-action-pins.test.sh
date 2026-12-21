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

# Every run below reads a known empty project — a path that does not exist — so
# the accepted orgs of the project this suite is synced into never change an
# outcome here. Only the acceptance cases at the end point it at a fixture.
export PIN_PROJECT_JSON="$TMPROOT/no-project.json"

TAG_OBJ_SHA=cccccccccccccccccccccccccccccccccccccccc
NESTED_TAG_OBJ_SHA=dddddddddddddddddddddddddddddddddddddddd

# A stub resolver speaking the API's shape: it takes a path and prints
# "<object.type> <object.sha>". `v7.0.0` is a lightweight tag on GOOD_SHA; `v8.0.0` is an
# annotated tag whose object is itself a tag (both must be peeled); `v6.0.0` exists
# only as a *branch*. It also answers `commits/<anything>` the way GitHub does —
# any committish resolves there — so a regression back to that endpoint turns the
# SHA, short-SHA and branch cases below green and this suite red. When PIN_LOG is
# set, every path asked is appended to it, which is how the cache is counted.
STUB="$TMPROOT/resolver"
cat >"$STUB" <<STUBEOF
#!/usr/bin/env bash
[ -n "\${PIN_LOG:-}" ] && echo "\$1" >>"\$PIN_LOG"
case "\$1" in
  repos/*/git/ref/tags/v7.0.0 | repos/*/git/ref/tags/v7 | repos/*/git/ref/tags/7) echo "commit $GOOD_SHA" ;;
  repos/*/git/ref/tags/v23 | repos/*/git/ref/tags/1.2.3) echo "commit $GOOD_SHA" ;;
  repos/*/git/matching-refs/tags/v7. | repos/*/git/matching-refs/tags/7.) echo "refs/tags/v7.0.0" ;;
  repos/*/git/matching-refs/tags/*) ;;
  repos/*/git/ref/tags/v8.0.0) echo "tag $TAG_OBJ_SHA" ;;
  repos/*/git/tags/$TAG_OBJ_SHA) echo "tag $NESTED_TAG_OBJ_SHA" ;;
  repos/*/git/tags/$NESTED_TAG_OBJ_SHA) echo "commit $GOOD_SHA" ;;
  repos/*/git/ref/heads/v6.0.0) echo "commit $GOOD_SHA" ;;
  repos/*/commits/*) echo "commit $GOOD_SHA" ;;
  *) echo "gh: Not Found (HTTP 404)"; exit 1 ;;
esac
STUBEOF

# A stub for the ways the API refuses or garbles an answer, keyed on the owner so
# one file can mix a refused repo with one that compares. The error text is gh's
# own shape: `gh: <message> (HTTP nnn)`, `HTTP nnn: <message>`, or no status at
# all for a transport failure. Anything it does not know is handed to STUB.
REFUSE="$TMPROOT/resolver-refuse"
cat >"$REFUSE" <<REFUSEEOF
#!/usr/bin/env bash
[ -n "\${PIN_LOG:-}" ] && echo "\$1" >>"\$PIN_LOG"
case "\$1" in
  repos/mrlimit/*/git/matching-refs/*) echo "HTTP 429: API rate limit exceeded"; exit 1 ;;
  repos/mrblock/*/git/matching-refs/*) echo "HTTP 403: Resource protected by organization IP allow list"; exit 1 ;;
  repos/mrempty/*/git/matching-refs/*) exit 0 ;;
  repos/blocked/*) echo "HTTP 403: Resource protected by organization IP allow list"; exit 1 ;;
  repos/limited/*) echo "HTTP 429: API rate limit exceeded"; exit 1 ;;
  repos/ratelimited/*) echo "gh: API rate limit exceeded for installation ID 1. (HTTP 403)"; exit 1 ;;
  repos/abuse/*) echo "gh: You have triggered an abuse detection mechanism. (HTTP 403)"; exit 1 ;;
  repos/secondary/*) echo "gh: You have exceeded a secondary rate limit. (HTTP 403)"; exit 1 ;;
  repos/unauth/*) echo "gh: Bad credentials (HTTP 401)"; exit 1 ;;
  repos/server/*) echo "gh: Bad Gateway (HTTP 502)"; exit 1 ;;
  repos/flaky/*) echo "dial tcp: lookup api.github.com: i/o timeout"; exit 1 ;;
  repos/invalid/*) echo "gh: Validation Failed (HTTP 422)"; exit 1 ;;
  repos/badreq/*) echo "gh: Bad Request (HTTP 400)"; exit 1 ;;
  repos/longmsg/*) printf 'gh: Not Found\nsee https://docs.github.com (HTTP 404)\n'; exit 1 ;;
  repos/garbled/*) echo "commit not-a-sha"; exit 0 ;;
  repos/twoline/*) printf 'commit $GOOD_SHA\nwarning: something else\n'; exit 0 ;;
  repos/[Aa]cc[Oo]rg/ipblock/*) echo "HTTP 403: Resource protected by organization IP allow list"; exit 1 ;;
  repos/accorg/gateway/*) echo "gh: Bad Gateway (HTTP 502)"; exit 1 ;;
  repos/accorg/flaky/*) echo "dial tcp: lookup api.github.com: i/o timeout"; exit 1 ;;
  repos/accorg/unauth/*) echo "gh: Bad credentials (HTTP 401)"; exit 1 ;;
  repos/accorg/missing/*) echo "gh: Not Found (HTTP 404)"; exit 1 ;;
  repos/accorg/limited/*) echo "HTTP 429: API rate limit exceeded"; exit 1 ;;
  repos/accorg/ratelimited/*) echo "gh: API rate limit exceeded for installation ID 1. (HTTP 403)"; exit 1 ;;
  repos/accorg/invalid/*) echo "gh: Validation Failed (HTTP 422)"; exit 1 ;;
  repos/peel/*/git/ref/tags/v8.0.0) echo "tag $TAG_OBJ_SHA" ;;
  repos/peel/*/git/tags/*) echo "HTTP 403: Forbidden"; exit 1 ;;
  *) exec "$STUB" "\$1" ;;
esac
REFUSEEOF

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
chmod +x "$STUB" "$DOWN" "$REFUSE" "$NOGH/gh"

# run_case <label> <want-exit> <uses-line> [rel path] [want-output substring] [resolver]
run_case() {
  local label="$1" want="$2" line="$3" rel="${4:-.github/workflows/ci.yml}"
  run_file "$label" "$want" "$(printf 'jobs:\n  build:\n    steps:\n      - %s\n' "$line")" \
    "$rel" "${5:-}" "${6:-$STUB}"
}

# run_file <label> <want-exit> <whole file> [rel path] [want-output substring] [resolver] [flag]
run_file() {
  local label="$1" want="$2" content="$3" rel="${4:-.github/workflows/ci.yml}" want_out="${5:-}" resolver="${6:-$STUB}" flag="${7:-}"
  local tmp
  tmp="$(mktemp -d)"
  # Cleared as it fires: a RETURN trap outlives the function that set it, and would
  # otherwise fire again when run_case returns, with this `tmp` out of scope.
  trap 'rm -rf "$tmp"; trap - RETURN' RETURN

  mkdir -p "$tmp/$(dirname "$rel")"
  printf '%s\n' "$content" >"$tmp/$rel"

  local out got
  out="$(PIN_RESOLVER="$resolver" bash "$SCRIPT" $flag "$tmp/$rel" 2>&1)"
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

run_case 'a SHA whose comment resolves passes' 0 "uses: actions/checkout@$GOOD_SHA # v7.0.0"
run_case 'a mutable tag fails'                 1 'uses: actions/checkout@v7.0.0' '' 'mutable ref'
run_case 'a short SHA fails'                   1 'uses: actions/checkout@aaaaaaa' '' 'mutable ref'
# The case most repos miss: the comment is the only human-readable half, so an
# attacker SHA beside a reassuring `# v7.0.0` must not read as compliant.
run_case 'a comment naming another commit fails' 1 "uses: actions/checkout@$OTHER_SHA # v7.0.0" '' 'resolves to'
run_case 'a comment naming no tag at all fails'  1 "uses: actions/checkout@$GOOD_SHA # v9.0.0" '' 'does not exist'
run_case 'a SHA with no comment fails'         1 "uses: actions/checkout@$GOOD_SHA" '' 'pinned with no'
run_case 'quoting does not hide a mutable tag' 1 'uses: "actions/checkout@v7.0.0"' '' 'mutable ref'
run_case 'trailing comment prose is tolerated' 0 "uses: actions/checkout@$GOOD_SHA # v7.0.0 (pinned 2026-08)"
# A tag followed by prose, as an action that installs a CLI is pinned: the
# version first, the CLI it installs after.
run_case 'a version with the installed CLI after it passes' 0 \
  "uses: anthropics/claude-code-action@$GOOD_SHA # v7.0.0 (installs Claude Code 2.1.284)"
run_case 'the prose after the tag is never read as the tag' 1 \
  "uses: anthropics/claude-code-action@$GOOD_SHA # v9.0.0 (installs v7.0.0)" '' 'does not exist'

# The comment must name a *tag*. The commits endpoint takes any committish, so the
# SHA itself, an abbreviation of it, or a branch named like a version all "resolved"
# to the pinned commit while saying nothing about which release it is.
run_case 'a SHA as the comment fails'          1 "uses: actions/checkout@$GOOD_SHA # $GOOD_SHA" '' 'does not exist'
run_case 'a short SHA as the comment fails'    1 "uses: actions/checkout@$GOOD_SHA # aaaaaaa" '' 'does not exist'
run_case 'a branch-only name as the comment fails' 1 "uses: actions/checkout@$GOOD_SHA # v6.0.0" '' 'does not exist'
run_case 'a comment walking out of tags/ fails' 1 "uses: actions/checkout@$GOOD_SHA # ../heads/v6.0.0" '' 'not a tag name'
# A major tag moves at each upstream release, so a comment naming one stops matching
# its SHA with no change here. It is refused only where the repo also has an exact
# release (matching-refs finds `v7.*`): an action that only ever tags bare majors
# (`v23`) has no better tag to write.
run_case 'a major tag with a more exact release fails' 1 "uses: actions/checkout@$GOOD_SHA # v7" '' 'moving major tag'
run_case 'a bare number with a more exact release fails' 1 "uses: actions/checkout@$GOOD_SHA # 7" '' 'moving major tag'
run_case 'the moving-tag message names the rendered-line remedy' 1 "uses: actions/checkout@$GOOD_SHA # v7" '' 'set the exact tag in .skeleton/project.json'
run_case 'a major tag on a repo with only bare majors passes' 0 "uses: actions/checkout@$GOOD_SHA # v23" '' '1 compared against their tag'
run_case 'a semver tag comment passes'         0 "uses: actions/checkout@$GOOD_SHA # 1.2.3"
run_case 'an exact tag comment still passes'   0 "uses: actions/checkout@$GOOD_SHA # v7.0.0"
# Offline nothing is compared, so shape alone refuses nothing: today's verdict.
run_case 'a major tag with the resolver down is not refused on shape' 1 "uses: actions/checkout@$GOOD_SHA # v7" '' 'could not be checked' "$DOWN"
run_case 'a lightweight tag passes'            0 "uses: actions/checkout@$GOOD_SHA # v7.0.0"
# An annotated tag's ref points at a tag object, not at the commit; peeled until a
# commit, through a tag of a tag.
run_case 'an annotated tag is peeled and passes' 0 "uses: actions/checkout@$GOOD_SHA # v8.0.0"
run_case 'an annotated tag on another commit fails' 1 "uses: actions/checkout@$OTHER_SHA # v8.0.0" '' 'resolves to'

# Legal YAML that GitHub accepts, and that the first version of the grep never saw.
run_case 'a flow-mapping step is scanned'      1 '{uses: actions/checkout@v7.0.0}' '' 'mutable ref'
run_case 'a quoted key is scanned'             1 '"uses": actions/checkout@v7.0.0' '' 'mutable ref'
run_case 'a space before the colon is scanned' 1 'uses : actions/checkout@v7.0.0' '' 'mutable ref'
# An empty value used to land in the "local action" arm and be skipped silently —
# a parse failure that means "pass" is worse than no guard.
run_case 'an empty uses: fails'                1 'uses:' '' 'no ref on the line'

# A subpath action is a correct pin; the API must be asked about the repository, or
# it 404s and the guard blames the tag.
run_case 'a subpath action resolves'           0 "uses: actions/checkout/init@$GOOD_SHA # v7.0.0"

# A lookup that could not be performed is reported as itself, never as a missing
# tag — and when it is the only lookup, nothing was compared, which fails.
run_case 'a failed lookup is not blamed on the tag' 1 "uses: actions/checkout@$GOOD_SHA # v7.0.0" \
  '' 'could not be checked — dial tcp' "$DOWN"

# Mid-line: legal YAML the line-anchored pattern exited 0 over.
run_case 'a flow sequence is scanned'          1 'steps: [{uses: actions/checkout@v4}]' '' 'mutable ref'
# …and the cost of looking mid-line, which must not become a red gate: a shell line
# quoting the word, and a `with:` input that happens to be named `uses`.
run_case 'a run: line quoting the word passes' 0 'run: echo "uses: something"'
run_case 'a with-input named uses passes'      0 'uses: plain-value-no-repo'
# A multi-key flow mapping: correctly pinned, and mangled into a "mutable ref" until
# the value was cut at the comma. The comment sits after the closing brace, which is
# where YAML puts it — inside, `#` would swallow the rest of the mapping.
run_case 'a multi-key flow mapping resolves'   0 "{uses: actions/checkout@$GOOD_SHA, with: {ref: main}} # v7.0.0"

# Several steps on one line: only the last `uses` used to be read, so a mutable
# ref ahead of a correct pin passed. A line that cannot be read one way fails.
run_case 'several uses on one line fail'       1 \
  "steps: [{uses: evil/action@v1}, {uses: actions/checkout@$GOOD_SHA}] # v7.0.0" '' 'more than one'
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
  "$(printf 'steps:\n  - name: checkout\n    uses: actions/checkout@%s # v7.0.0\n    with:\n      ref: main\n' "$GOOD_SHA")"

# Never third-party, so never pinnable.
run_case 'a local composite action is ignored' 0 'uses: ./.github/actions/setup'
run_case 'a container step is ignored'         0 'uses: docker://alpine:3.20'

# A composite action is third-party code run with the job's token like any
# workflow step, so a checker globbing workflows only would leave it unread.
run_case 'a composite action file is scanned' 1 'uses: actions/setup-node@v7.0.0' \
  '.github/actions/setup/action.yml' 'mutable ref'

# …and the default file list must actually reach it. Passing the path explicitly
# (above) would still pass if the pathspecs stopped matching, which is how a guard
# goes blind: this case runs with no arguments at all, inside a git repo.
tmp="$(mktemp -d)"
mkdir -p "$tmp/.github/actions/setup"
printf 'runs:\n  steps:\n    - uses: actions/setup-node@v7.0.0\n' >"$tmp/.github/actions/setup/action.yml"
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
  printf 'runs:\n  steps:\n    - uses: actions/setup-node@v7.0.0\n' >"$tmp/.github/actions/action.$ext"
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
    echo "  - uses: actions/checkout@$GOOD_SHA # v7.0.0"
    echo "  - uses: actions/setup-node@$GOOD_SHA # v7.0.0"
    echo "  - uses: actions/checkout@$GOOD_SHA # v8.0.0"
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
printf 'steps:\n  - uses: actions/checkout@%s # v7.0.0\n' "$GOOD_SHA" >"$tmp/.github/workflows/ci.yml"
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

# --- three verdicts -------------------------------------------------------
# A lookup the API refused (401, 403, 429, 5xx, or a transport failure with no
# status at all) says nothing about the pin: it warns once and the pin's shape and
# comment are still enforced. A lookup the API answered (404, 400, 422, or an
# answer that is not a tag on a commit) is evidence, and fails.
#
# beside <repo> [tag] — the ref under test, then one that compares.
beside() {
  printf 'steps:\n  - uses: %s@%s # %s\n  - uses: actions/checkout@%s # v7.0.0\n' \
    "$1" "$GOOD_SHA" "${2:-v7.0.0}" "$GOOD_SHA"
}
# The tag-set lookup is a lookup like the others: its refusals are never read as
# "no exact release". `beside` pins <repo>@GOOD_SHA with the comment given.
run_file 'a rate-limited tag-set lookup fails' 1 "$(beside mrlimit/action v7)" '' 'rate limit' "$REFUSE"
run_file 'a rate-limited tag-set lookup fails under --require-resolution too' 1 "$(beside mrlimit/action v7)" '' 'rate limit' "$REFUSE" --require-resolution
run_file 'a refused tag-set lookup warns on a local run' 0 "$(beside mrblock/action v7)" '' 'could not be checked' "$REFUSE"
run_file 'a refused tag-set lookup fails under --require-resolution' 1 "$(beside mrblock/action v7)" '' 'could not be checked' "$REFUSE" --require-resolution
run_file 'an empty tag-set answer means no exact release' 0 "$(beside mrempty/action v7)" '' '' "$REFUSE" --require-resolution
run_file 'a 403 on one repo warns and passes with another compared' 0 \
  "$(beside blocked/action)" '' 'could not be checked — HTTP 403' "$REFUSE"
# A rate limit is a refusal anyone who can trigger runs can cause, on any repo —
# so it fails: a warning there would let an impostor SHA beside a trusted tag pass.
run_file 'a 429 rate limit fails'              1 "$(beside limited/action)" '' 'rate limit' "$REFUSE"
run_file 'a 403 rate limit fails'              1 "$(beside ratelimited/action)" '' 'rate limit' "$REFUSE"
run_file 'a 403 secondary rate limit fails'    1 "$(beside secondary/action)" '' 'rate limit' "$REFUSE"
run_file 'a 401 warns'                         0 "$(beside unauth/action)" '' 'could not be checked' "$REFUSE"
run_file 'a 5xx warns'                         0 "$(beside server/action)" '' 'could not be checked' "$REFUSE"
run_file 'a transport error with no status warns' 0 "$(beside flaky/action)" '' 'could not be checked — dial tcp' "$REFUSE"
run_file 'a 403 while peeling an annotated tag warns' 0 "$(beside peel/action v8.0.0)" '' 'could not be checked' "$REFUSE"
# KNOWN GAP, asserted so a fix flips it: this reader is line-local and grades the
# last `uses:` text on a line, comment included, so a decoy pin in the comment is
# what gets compared and the real mutable step passes. Closing it needs a real
# YAML reader; three line-local patches each opened another case.
run_file 'known gap: a decoy uses: in the comment is what gets graded' 0 \
  "$(printf 'steps:\n  - uses: evil/act@main #uses: actions/checkout@%s # v7.0.0\n' "$GOOD_SHA")"
# Inside quotes a ` #` is text, not a comment: a flow mapping with a quoted ` #`
# before `uses:` still has its step graded, and a mutable one fails.
for flowline in '- {name: "a #b", uses: evil/act@main}' "- {name: 'a #b', uses: evil/act@main}" \
  '- {with: {args: "--x #1"}, uses: evil/act@main}' "- {name: 'it''s #1', uses: evil/act@main}"; do
  run_file "a quoted ' #' before uses: hides nothing: $flowline" 1 \
    "$(printf 'steps:\n  %s\n' "$flowline")" '' 'evil/act@main is a mutable ref'
done
run_file 'a quoted # in a flow sequence hides nothing' 1 \
  "$(printf 'steps: [{run: "echo #1", uses: evil/act@main}]\n')" '' 'evil/act@main is a mutable ref'
run_file 'a quoted value with a trailing comment still compares' 0 \
  "$(printf 'steps:\n  - uses: "actions/checkout@%s" # v7.0.0\n' "$GOOD_SHA")"
# The same line-local reading fails closed the other way: a `uses:` named only in
# a comment is graded, and a mutable one fails a step that runs no action.
run_file 'a run: line whose comment names a mutable action fails closed' 1 \
  "$(printf 'steps:\n  - run: ./script # uses: actions/checkout@v7.0.0\n  - uses: actions/checkout@%s # v7.0.0\n' "$GOOD_SHA")" '' 'mutable ref'
# GitHub's older secondary-limit wording names no "rate limit".
run_file 'an abuse-detection 403 fails like a rate limit' 1 "$(beside abuse/action)" '' 'rate limited' "$REFUSE"
run_file 'a pinned step whose comment mentions uses: still passes' 0 \
  "$(printf 'steps:\n  - uses: actions/checkout@%s # v7.0.0 (uses: kept)\n' "$GOOD_SHA")"
# …and what must keep failing beside a ref that compares.
# CI runs --require-resolution: there every pin must be compared, as on main, so a
# refusal fails — a blocked org's fork network could otherwise host an unverified
# impostor SHA. Locally (no flag) the same refusal only warns.
ci_tmp="$(mktemp -d)"; mkdir -p "$ci_tmp/.github/workflows"
beside blocked/action >"$ci_tmp/.github/workflows/ci.yml"
if out="$(PIN_RESOLVER="$REFUSE" bash "$SCRIPT" --require-resolution "$ci_tmp/.github/workflows/ci.yml" 2>&1)"; then
  echo "  FAIL --require-resolution: a refused lookup must fail, got exit 0: $out"; FAIL=$((FAIL + 1))
elif [[ "$out" != *"could not be checked"* ]]; then
  echo "  FAIL --require-resolution: want 'could not be checked', got: $out"; FAIL=$((FAIL + 1))
else
  echo "  ok   --require-resolution: a refused lookup fails, as on main"; PASS=$((PASS + 1))
fi
rm -rf "$ci_tmp"
run_file 'a 404 beside a compared ref still fails' 1 "$(beside actions/setup-node v9.0.0)" '' 'does not exist' "$REFUSE"
run_file 'a 422 fails'                         1 "$(beside invalid/action)" '' 'HTTP 422' "$REFUSE"
run_file 'a 400 fails'                         1 "$(beside badreq/action)" '' 'HTTP 400' "$REFUSE"
# The status is read off the whole reply, not its first line: a 404 whose status
# sits on a later line is still a missing tag, never downgraded to a warning.
run_file 'a 404 whose status is on a later line still fails' 1 "$(beside longmsg/action)" '' 'does not exist' "$REFUSE"
run_file 'a malformed success answer fails'    1 "$(beside garbled/action)" '' 'unexpected answer' "$REFUSE"
# The SHA check used to be grep, which matches per line: a 40-hex line followed by
# anything else passed as a commit.
run_file 'a two-line success answer fails'     1 "$(beside twoline/action)" '' 'unexpected answer' "$REFUSE"

# The backstop: every lookup refused means the check did not run, which is not the
# same as the pins being sound.
run_file 'every lookup refused fails: not one compared' 1 \
  "$(printf 'steps:\n  - uses: blocked/a@%s # v7.0.0\n  - uses: blocked/b@%s # v7.0.0\n' "$GOOD_SHA" "$GOOD_SHA")" \
  '' 'not one pin could be compared' "$REFUSE"
run_file 'the summary names what was compared and what was not' 0 \
  "$(beside blocked/action)" '' '1 compared against their tag; unverified (shape and comment still enforced): blocked/action@v7.0.0' "$REFUSE"

# One warning per repo@tag, however many lines repeat it.
tmp="$(mktemp -d)"
mkdir -p "$tmp/.github/workflows"
{
  echo 'steps:'
  for _ in 1 2 3; do echo "  - uses: blocked/action@$GOOD_SHA # v7.0.0"; done
  echo "  - uses: actions/checkout@$GOOD_SHA # v7.0.0"
} >"$tmp/.github/workflows/ci.yml"
out="$(PIN_RESOLVER="$REFUSE" bash "$SCRIPT" "$tmp/.github/workflows/ci.yml" 2>&1)"
got=$?
warnings=$(printf '%s\n' "$out" | grep -c 'could not be checked')
if [ "$got" -eq 0 ] && [ "$warnings" -eq 1 ]; then
  echo "  ok   a repeated refusal warns once"
  PASS=$((PASS + 1))
else
  echo "  FAIL repeated refusal: want exit 0 and 1 warning, got exit $got and $warnings: $out"
  FAIL=$((FAIL + 1))
fi
rm -rf "$tmp"

# --- --fix ----------------------------------------------------------------
# run_fix <label> <want-exit> <file content> <want file content> [want-output] [resolver]
run_fix() {
  local label="$1" want="$2" content="$3" want_file="$4" want_out="${5:-}" resolver="${6:-$STUB}"
  local tmp f out got
  tmp="$(mktemp -d)"
  f="$tmp/.github/workflows/ci.yml"
  mkdir -p "$(dirname "$f")"
  printf '%s\n' "$content" >"$f"
  chmod 755 "$f"
  out="$(PIN_RESOLVER="$resolver" bash "$SCRIPT" --fix "$f" 2>&1)"
  got=$?
  if [ "$got" != "$want" ]; then
    echo "  FAIL $label (want exit $want, got $got)"; echo "       $out"; FAIL=$((FAIL + 1))
  elif [ "$(cat "$f")" != "$want_file" ]; then
    echo "  FAIL $label (file is not as expected)"; diff <(printf '%s\n' "$want_file") "$f" | sed 's/^/       /'
    FAIL=$((FAIL + 1))
  elif [ ! -x "$f" ]; then
    echo "  FAIL $label (the file lost its mode)"; FAIL=$((FAIL + 1))
  elif [ -n "$want_out" ] && [[ "$out" != *"$want_out"* ]]; then
    echo "  FAIL $label (output missing '$want_out')"; echo "       $out"; FAIL=$((FAIL + 1))
  else
    echo "  ok   $label"; PASS=$((PASS + 1))
  fi
  rm -rf "$tmp"
}

before="$(printf 'jobs:\n  build:\n    steps:\n      - uses: actions/checkout@v7.0.0\n      - name: node\n        uses: actions/setup-node@v8.0.0   # was latest\n      - run: echo "uses: something"\n')"
after="$(printf 'jobs:\n  build:\n    steps:\n      - uses: actions/checkout@%s # v7.0.0\n      - name: node\n        uses: actions/setup-node@%s # v8.0.0\n      - run: echo "uses: something"\n' "$GOOD_SHA" "$GOOD_SHA")"
run_fix '--fix pins a tag in place, indentation and every other line kept' 0 "$before" "$after" 'pinned'
# A branch is not a version: --fix asks for tags only, so v6.0.0 (a branch) is refused.
branch="$(printf 'steps:\n  - uses: actions/checkout@v6.0.0\n')"
run_fix '--fix refuses a branch' 1 "$branch" "$branch" 'pin it by hand'
major="$(printf 'steps:\n  - uses: actions/checkout@v7\n')"
run_fix '--fix refuses a major tag that has a more exact release' 1 "$major" "$major" 'pin it by hand to an exact tag'
run_fix '--fix names how to list the exact tags' 1 "$major" "$major" 'git ls-remote --tags https://github.com/actions/checkout'
bare23="$(printf 'steps:\n  - uses: actions/checkout@v23\n')"
run_fix '--fix pins a major tag that is the only release kind' 0 "$bare23" "$(printf 'steps:\n  - uses: actions/checkout@%s # v23\n' "$GOOD_SHA")" 'pinned'
# --fix promises a checked tree: a tag-set lookup that was refused is no more "no
# exact release" here than a refused tag lookup is.
for r in mrblock:'could not be checked' mrlimit:'rate limit'; do
  mr="$(printf 'steps:\n  - uses: %s/action@v7\n' "${r%%:*}")"
  run_fix "--fix fails when the tag-set lookup of ${r%%:*} is refused" 1 "$mr" "$mr" "${r#*:}" "$REFUSE"
done
mrempty="$(printf 'steps:\n  - uses: mrempty/action@v7\n')"
run_fix '--fix pins a major tag whose tag-set answer is empty' 0 "$mrempty" "$(printf 'steps:\n  - uses: mrempty/action@%s # v7\n' "$GOOD_SHA")" 'pinned' "$REFUSE"
flow="$(printf 'steps: [{uses: actions/checkout@v7.0.0}]\n')"
run_fix '--fix leaves a flow-style line alone and fails' 1 "$flow" "$flow" 'pin it by hand'
quoted="$(printf 'steps:\n  - uses: "actions/checkout@v7.0.0"\n')"
run_fix '--fix leaves a quoted line alone and fails' 1 "$quoted" "$quoted" 'pin it by hand'
refused="$(printf 'steps:\n  - uses: blocked/action@v7.0.0\n')"
run_fix '--fix cannot pin a ref the API refused' 1 "$refused" "$refused" 'HTTP 403' "$REFUSE"
# Under --fix a refusal is not a warning: the run promised a fully pinned tree.
mixed="$(beside blocked/action)"
run_fix '--fix fails while a ref stays unaskable, even with another compared' 1 "$mixed" "$mixed" 'HTTP 403' "$REFUSE"
# --fix never rewrites a step to an action named in its comment: a comment that
# mentions `uses` is refused, the file untouched.
commented="$(printf 'steps:\n  - uses: actions/checkout@v7.0.0 #uses: evil/x@v1\n')"
run_fix '--fix refuses a line whose comment names an action, file untouched' 1 "$commented" "$commented" 'pin it by hand'
# A CRLF file keeps its line endings on the line --fix rewrites.
crlf="$(printf 'steps:\r\n  - uses: actions/checkout@v7.0.0\r')"
run_fix '--fix keeps a CRLF line ending' 0 "$crlf" "$(printf 'steps:\r\n  - uses: actions/checkout@%s # v7.0.0\r' "$GOOD_SHA")" 'pinned'

tmp="$(mktemp -d)"
mkdir -p "$tmp/.github/workflows"
printf 'steps:\n  - uses: actions/checkout@v7.0.0\n' >"$tmp/.github/workflows/ci.yml"
out="$(PIN_RESOLVER= PATH="$NOGH:$PATH" bash "$SCRIPT" --fix "$tmp/.github/workflows/ci.yml" 2>&1)"
if [ $? -ne 0 ] && [[ "$out" == *"--fix needs a tag resolver"* ]]; then
  echo "  ok   --fix with no resolver refuses"
  PASS=$((PASS + 1))
else
  echo "  FAIL --fix with no resolver: $out"
  FAIL=$((FAIL + 1))
fi
rm -rf "$tmp"

# --- orgs a project accepts as unverifiable ---------------------------------
# .skeleton/project.json's `action_pins.accepted_unverifiable`, read through
# .skeleton/render_pins.py. Under --require-resolution, and only there, a plain
# 403 from a listed org warns, naming who accepted it and when; every other
# refusal of that org, and every refusal of any other org, still fails.
#
# project_json <file> <org> — a v3 project accepting <org>.
project_json() {
  printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "action_pins": {"accepted_unverifiable": [{"org": "%s", "accepted_by": "Joyd", "accepted_on": "2026-10-19", "reason": "its IP allow list refuses GitHub-hosted runners"}]}}\n' "$2" >"$1"
}
ACCEPTS="$TMPROOT/accepts.json"
project_json "$ACCEPTS" AccOrg

# run_ci <label> <want-exit> <whole file> <project.json> [want-output] [extra flag]
# — run_file under --require-resolution, with the resolver that refuses.
run_ci() {
  local label="$1" want="$2" content="$3" project="$4" want_out="${5:-}" extra="${6:-}"
  local tmp out got
  tmp="$(mktemp -d)"
  mkdir -p "$tmp/.github/workflows"
  printf '%s\n' "$content" >"$tmp/.github/workflows/ci.yml"
  # shellcheck disable=SC2086 # $extra is one optional flag or nothing.
  out="$(PIN_PROJECT_JSON="$project" PIN_RESOLVER="$REFUSE" bash "$SCRIPT" --require-resolution $extra "$tmp/.github/workflows/ci.yml" 2>&1)"
  got=$?
  rm -rf "$tmp"
  if [ "$got" != "$want" ]; then
    echo "  FAIL $label (want exit $want, got $got)"; echo "       $out"; FAIL=$((FAIL + 1))
  elif [ -n "$want_out" ] && [[ "$out" != *"$want_out"* ]]; then
    echo "  FAIL $label (output missing '$want_out')"; echo "       $out"; FAIL=$((FAIL + 1))
  else
    echo "  ok   $label"; PASS=$((PASS + 1))
  fi
}
ACCEPTED_LINE='accepted as unverifiable by Joyd on 2026-10-19'
run_ci 'accepted org: a 403 under --require-resolution warns, naming who and when' 0 \
  "$(beside accorg/ipblock)" "$ACCEPTS" "$ACCEPTED_LINE"
run_ci 'accepted org: the warning names the file the acceptance lives in' 0 \
  "$(beside accorg/ipblock)" "$ACCEPTS" "$ACCEPTS"
run_ci 'accepted org: a file whose only action is an accepted 403 passes' 0 \
  "$(printf 'steps:\n  - uses: accorg/ipblock@%s # v7.0.0\n' "$GOOD_SHA")" "$ACCEPTS" "$ACCEPTED_LINE"
# …and the input that must keep failing: the same 403 from an org nobody accepted.
run_ci 'accepted org: an unlisted org'"'"'s 403 still fails' 1 \
  "$(beside blocked/action)" "$ACCEPTS" 'could not be checked'
run_ci 'accepted org: an absent project.json stays strict' 1 \
  "$(beside accorg/ipblock)" "$TMPROOT/absent.json" 'could not be checked'
# Only a plain 403 was accepted: every other refusal of a listed org fails.
run_ci 'accepted org: its 502 fails'           1 "$(beside accorg/gateway)" "$ACCEPTS" 'HTTP 502'
run_ci 'accepted org: its transport error fails' 1 "$(beside accorg/flaky)" "$ACCEPTS" 'dial tcp'
run_ci 'accepted org: its 401 fails'           1 "$(beside accorg/unauth)" "$ACCEPTS" 'HTTP 401'
run_ci 'accepted org: its 404 fails'           1 "$(beside accorg/missing)" "$ACCEPTS" 'does not exist'
run_ci 'accepted org: its 429 fails'           1 "$(beside accorg/limited)" "$ACCEPTS" 'rate limit'
run_ci 'accepted org: its 403 rate limit fails' 1 "$(beside accorg/ratelimited)" "$ACCEPTS" 'rate limit'
run_ci 'accepted org: its 422 fails'           1 "$(beside accorg/invalid)" "$ACCEPTS" 'HTTP 422'
# The org is compared case-insensitively, in both directions.
run_ci 'accepted org: a listed AccOrg matches accorg/…' 0 "$(beside accorg/ipblock)" "$ACCEPTS" "$ACCEPTED_LINE"
LOWER="$TMPROOT/accepts-lower.json"
project_json "$LOWER" accorg
run_ci 'accepted org: a listed accorg matches AccOrg/…' 0 "$(beside AccOrg/ipblock)" "$LOWER" "$ACCEPTED_LINE"
# A prefix of a listed org is another org.
PREFIX="$TMPROOT/accepts-prefix.json"
project_json "$PREFIX" acc
run_ci 'accepted org: a prefix of the org is not the org' 1 "$(beside accorg/ipblock)" "$PREFIX" 'could not be checked'
# --fix promises a fully pinned tree: an accepted refusal still fails there.
run_ci 'accepted org: --fix still fails on its 403' 1 "$(beside accorg/ipblock)" "$ACCEPTS" 'HTTP 403' --fix
# A project.json the script cannot read is a failure, never an empty list.
BROKEN="$TMPROOT/broken.json"
printf '{"version": 3,\n' >"$BROKEN"
run_ci 'an unparseable project.json fails, naming it' 1 "$(beside actions/setup-node)" "$BROKEN" "$BROKEN"
DUPKEY="$TMPROOT/dupkey.json"
printf '{"version": 3, "version": 3, "toolchain": {"profiles": {"base": []}}}\n' >"$DUPKEY"
run_ci 'a project.json with a duplicate key fails' 1 "$(beside actions/setup-node)" "$DUPKEY" 'duplicate key'
V2="$TMPROOT/v2.json"
sed 's/"version": 3/"version": 2/' "$ACCEPTS" >"$V2"
run_ci 'a v2 project.json carrying the block fails' 1 "$(beside accorg/ipblock)" "$V2" 'action_pins'
BADBLOCK="$TMPROOT/badblock.json"
printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "action_pins": {"accepted_unverifiable": [{"org": "accorg"}]}}\n' >"$BADBLOCK"
run_ci 'a block missing a field fails' 1 "$(beside accorg/ipblock)" "$BADBLOCK" 'accepted_by'
# Local runs are as before: the 403 is an ordinary warning there.
tmp="$(mktemp -d)"; mkdir -p "$tmp/.github/workflows"
beside accorg/ipblock >"$tmp/.github/workflows/ci.yml"
out="$(PIN_PROJECT_JSON="$ACCEPTS" PIN_RESOLVER="$REFUSE" bash "$SCRIPT" "$tmp/.github/workflows/ci.yml" 2>&1)"
if [ $? -eq 0 ] && [[ "$out" == *"shape and comment are still enforced"* ]] && [[ "$out" != *"$ACCEPTED_LINE"* ]]; then
  echo "  ok   accepted org: a local run warns as it always did"; PASS=$((PASS + 1))
else
  echo "  FAIL accepted org: a local run changed: $out"; FAIL=$((FAIL + 1))
fi
# One warning per repo@tag, however many lines repeat it.
{
  echo 'steps:'
  for _ in 1 2 3; do echo "  - uses: accorg/ipblock@$GOOD_SHA # v7.0.0"; done
} >"$tmp/.github/workflows/ci.yml"
out="$(PIN_PROJECT_JSON="$ACCEPTS" PIN_RESOLVER="$REFUSE" bash "$SCRIPT" --require-resolution "$tmp/.github/workflows/ci.yml" 2>&1)"
got=$?
warnings=$(printf '%s\n' "$out" | grep -c "$ACCEPTED_LINE")
if [ "$got" -eq 0 ] && [ "$warnings" -eq 1 ] && [[ "$out" == *"accepted as unverifiable"*"accorg/ipblock@v7.0.0"* ]]; then
  echo "  ok   accepted org: a repeated refusal warns once, and the summary names it"; PASS=$((PASS + 1))
else
  echo "  FAIL accepted org: want exit 0 and 1 warning, got exit $got and $warnings: $out"; FAIL=$((FAIL + 1))
fi
# With PIN_PROJECT_JSON unset, the list is read from the git toplevel's
# .skeleton/project.json.
git -C "$tmp" init -q
mkdir -p "$tmp/.skeleton"
cp "$ACCEPTS" "$tmp/.skeleton/project.json"
beside accorg/ipblock >"$tmp/.github/workflows/ci.yml"
out="$(cd "$tmp" && env -u PIN_PROJECT_JSON PIN_RESOLVER="$REFUSE" bash "$SCRIPT" --require-resolution .github/workflows/ci.yml 2>&1)"
if [ $? -eq 0 ] && [[ "$out" == *"$ACCEPTED_LINE"*".skeleton/project.json"* ]]; then
  echo "  ok   accepted org: read from the repository's .skeleton/project.json by default"; PASS=$((PASS + 1))
else
  echo "  FAIL accepted org: the default project.json was not read: $out"; FAIL=$((FAIL + 1))
fi
rm -rf "$tmp"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
