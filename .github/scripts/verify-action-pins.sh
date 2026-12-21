#!/usr/bin/env bash
# Fails when a third-party GitHub Action is referenced by anything other than a
# full commit SHA, or when the tag comment beside that SHA does not name a tag on
# that commit.
#
# A git tag is mutable: the upstream owner — or whoever compromises that account —
# can re-point `@v3` at another commit and every run here picks it up with no diff
# in this repo, holding whatever token that job holds.
#
# The trailing `# v3.0.0` is checked, not trusted: without that check the comment is
# decoration, and a PR pinning an attacker SHA beside a reassuring tag name reads
# as compliant. It is looked up as a *tag* and nothing else — see resolve_tag — so
# a comment holding the SHA itself, an abbreviation of it, or a branch named like a
# version does not pass. A tag that resolves to nothing fails too — but a lookup
# that could not be performed is reported as itself, never as "that version does
# not exist".
#
# Every lookup ends in one of four verdicts (resolve_tag, and tag_set_lookup — the
# list of a repo's `<major>.` tags that decides whether a bare-major comment moves —
# through the same failure_kind; there "compared" reads "no exact release, or one
# found and refused", and the accepted-org exception never applies):
#
#   - compared: the tag resolved, and the pin must equal it;
#   - answered: the API said the ref is missing (404) or invalid (400, 422, an
#     answer that is not a tag on a commit) — evidence, so it fails;
#   - rate limited: 429, or a 403 saying "rate limit" or "abuse detection". Anyone
#     who can trigger runs can cause one, on any repo, so it always fails;
#   - refused: 401, any other 403, 5xx, or no HTTP status at all (a transport
#     failure). That says nothing about the pin — an org's IP allow list 403s
#     GitHub-hosted runners. Under --require-resolution (CI) and --fix it fails, as
#     every unresolved pin always has; on a local run it warns once per repo@tag,
#     the pin's SHA shape and comment still enforced, and when not one ref was
#     compared it fails: the check is unavailable, not the pins sound.
#
# The one exception to "CI fails a refusal" is an org the project accepts as
# unverifiable: `action_pins.accepted_unverifiable` in .skeleton/project.json,
# read once at start through `.skeleton/render_pins.py --orgs`, which validates
# it. Under --require-resolution, a plain 403 (never a rate limit) from a listed
# org — the API owner, matched case-insensitively — warns once per repo@tag,
# naming who accepted it and when, and is not counted by the "not one compared"
# backstop. Its 401, 5xx, transport error, 404, invalid answer and rate limit
# still fail, as for any org; --fix still fails; a local run is unchanged. A
# project.json that cannot be read, or whose block does not validate, fails the
# run before any file is checked.
#
# Usage: verify-action-pins.sh [--require-resolution] [--fix] [file ...]
#
#   With no files, every .github yaml git knows about — tracked or merely present —
#   so a workflow added in the same commit is checked before it is staged. In that
#   mode, finding no ref at all is a failure: it means the file list stopped
#   matching, which is how a guard goes quietly blind.
#
#   --require-resolution makes every pin's comparison mandatory: no resolver, or a
#   refused lookup, fails. CI passes it, because there a missing token or a blocked
#   lookup is an unverified pin and not an offline laptop; a local run without it
#   still checks that every ref is a SHA and says what it skipped.
#
#   --fix rewrites a mutable `owner/repo[/path]@<tag>` to `…@<sha> # <tag>`, the SHA
#   looked up as a tag exactly as a comment is. Only a plain line is rewritten —
#   `uses: x@y` or `- uses: x@y`, nothing else on it but an optional comment, which
#   the tag replaces — and only that line changes. A branch, a flow-style or quoted
#   line, or a ref the API refused is reported for pinning by hand, and the run
#   still fails while anything is left unfixed or unchecked. For a developer's
#   tree; CI never passes it.
#
#   PIN_PROJECT_JSON names the project.json the accepted orgs are read from,
#   instead of <git toplevel>/.skeleton/project.json; an absent file accepts none.
#   The test script points it at its fixtures.
#
#   PIN_RESOLVER overrides how the GitHub API is asked: a command taking one API
#   path and printing the answer, non-zero with the error on stdout when the lookup
#   fails. Two paths print that answer's `<object.type> <object.sha>`:
#   `repos/<owner/repo>/git/ref/tags/<tag>` and `repos/<owner/repo>/git/tags/<sha>`.
#   The third, `repos/<owner/repo>/git/matching-refs/tags/<major>.`, prints one
#   `refs/tags/<name>` per line for each tag starting with `<major>.`, or nothing. The test script uses it; nothing else
#   should need it.
#
# The `uses` key is looked for anywhere a YAML separator can put it, not only at
# the start of a line — `steps: [{uses: actions/checkout@v4}]` is legal, GitHub
# accepts it, and a line-anchored pattern exits 0 over it. The cost of looking
# mid-line is a `run:` step whose shell text contains the word, so a match that is
# not the first key on its line is graded only when the value looks like an action
# reference at all (it names an owner and a repo). Anything else is skipped in
# silence: this guard exists to catch carelessness, and a red gate on a clean tree
# is how a guard gets disabled.
#
# A line this reader cannot read one way fails rather than being guessed at: more
# than one `uses` on a line (only one value would be graded, and a mutable ref
# could sit beside a correct pin), and a value starting with `>`, `|` or `*` — a
# block scalar or a YAML alias, whose real value is not on the line at all.
#
# Stated bounds — what this does not check:
#
#   - `docker://` images. A container step is skipped, tag and digest alike; an
#     image pinned by a mutable tag passes here.
#   - Its own integrity on a human pull request. The gate job runs the pull
#     request's own copy of this script, so a change to `.github/scripts/` can
#     weaken the check in the same pull request it lets through; such a change is
#     trusted only through review. (A Maestro run cannot write it — `.github/` is in
#     the write boundary's deny core.)
set -uo pipefail

# Annotated tags may point at other tags; this many hops is far past any real chain
# and bounds a cycle.
MAX_TAG_PEEL=5
SHA_RE='^[0-9a-f]{40}$'
# The one line shape --fix rewrites: indentation, an optional list dash, the bare
# key, an unquoted owner/repo[/path]@ref, and an optional comment. Group 1 is kept
# verbatim, so the rewrite never moves the line's indentation.
FIXABLE_RE='^([[:space:]]*(-[[:space:]]+)?uses:[[:space:]]*)([A-Za-z0-9._/-]+)@([A-Za-z0-9._+/-]+)[[:space:]]*(#.*)?$'
# The `uses` key, wherever a YAML separator can put it. Matches `uses:`, `- uses:`,
# `"uses":`, `uses :`, `- {uses: …}` and the same key inside a flow sequence —
# `steps: [{uses: …}]`. Each of the latter is legal YAML that GitHub accepts, and
# each walked past the first version of this pattern while being genuinely unpinned.
USES_KEY='(^|[[:space:],{[])["'"'"']?uses["'"'"']?[[:space:]]*:'
# What a tag name may contain. Narrower than git allows, and deliberately: the name
# is spliced into an API path, and `../heads/v6` would otherwise walk out of tags/.
TAG_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._+/-]*$'
# A bare major (`v3`, `3`) is a tag its owner moves at each release: the comment then
# stops matching the pinned SHA with no change in this repo. It is refused only where
# the repo has an exact release too (tag_set_lookup, judge_moving): an action that tags nothing
# but majors has no better tag to write.
MOVING_TAG_RE='^v?[0-9]+$'

require_resolution=0
fix=0
files=()
default_list=1
for arg in "$@"; do
  case "$arg" in
    --require-resolution) require_resolution=1 ;;
    --fix) fix=1 ;;
    # Anything else that looks like a flag is a typo, not a filename. Without this,
    # `--require-resolutions` became a path, matched no file, checked nothing and
    # exited 0 — a green job over an unread repository.
    -*) echo "verify-action-pins: unknown option $arg" >&2; exit 2 ;;
    *) files+=("$arg"); default_list=0 ;;
  esac
done

if [ ${#files[@]} -eq 0 ]; then
  # Untracked included, for the reason check-doc-links.py lists them: `make all`
  # can run before `git add`, so an index-only read never sees the
  # workflow being landed. The `**` here is two plain `*` — git pathspecs without
  # `:(glob)` magic already let `*` cross `/` — so this also covers a nested
  # composite action. `**/` still needs a directory between, so the root
  # manifests are listed by name.
  while IFS= read -r f; do
    files+=("$f")
  done < <(git ls-files --cached --others --exclude-standard \
    -- '.github/workflows/*.yml' '.github/workflows/*.yaml' \
    '.github/actions/action.yml' '.github/actions/action.yaml' \
    '.github/actions/**/action.yml' '.github/actions/**/action.yaml' | sort -u)
fi

if [ ${#files[@]} -eq 0 ]; then
  echo "verify-action-pins: no workflow files found" >&2
  exit 1
fi

# The orgs the project accepts as unverifiable, as parallel arrays (bash 3.2 has
# no associative ones): the lowercased org, who accepted it, and when.
# render_pins.py is the one validator and reader of the block; anything it
# refuses fails here, since an unreadable list is not an empty one.
PINS_READER="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/.skeleton/render_pins.py"
if [ -n "${PIN_PROJECT_JSON:-}" ]; then
  pins_source=$PIN_PROJECT_JSON
  pins_file=$PIN_PROJECT_JSON
else
  pins_source=.skeleton/project.json
  pins_file="$(git rev-parse --show-toplevel 2>/dev/null)/.skeleton/project.json"
fi
accepted_orgs=()
accepted_by=()
accepted_on=()
accepted_size=0
pins_list=""
# An absent file is the reader's empty answer, given here without starting an
# interpreter; anything present, a dangling link included, goes through it.
if { [ -e "$pins_file" ] || [ -L "$pins_file" ]; } \
  && ! pins_list=$(python3 -I "$PINS_READER" --orgs "$pins_file"); then
  echo "verify-action-pins: cannot read action_pins.accepted_unverifiable from $pins_source — fix it, or run .skeleton/render validate --config $pins_source" >&2
  exit 1
fi
while IFS=$'\t' read -r org who when; do
  [ -n "$org" ] || continue
  accepted_orgs[accepted_size]=$org
  accepted_by[accepted_size]=$who
  accepted_on[accepted_size]=$when
  accepted_size=$((accepted_size + 1))
done <<<"$pins_list"

resolver_available=0
if [ -n "${PIN_RESOLVER:-}" ]; then
  resolver_available=1
elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  resolver_available=1
fi
if [ "$fix" -eq 1 ] && [ "$resolver_available" -eq 0 ]; then
  echo "verify-action-pins: --fix needs a tag resolver — install gh and authenticate, or set PIN_RESOLVER" >&2
  exit 1
fi

# api_object <path> — prints "<object.type> <object.sha>" for a git ref or tag
# object, or the lookup's own error on stdout with a non-zero status.
api_object() {
  if [ -n "${PIN_RESOLVER:-}" ]; then
    # shellcheck disable=SC2086 # deliberately word-split: the hook is a command line.
    $PIN_RESOLVER "$1" 2>&1
  else
    gh api "$1" --jq '.object.type + " " + .object.sha' 2>&1
  fi
}

# failure_kind <api output> — the verdict a failed lookup carries, read off gh's
# `(HTTP nnn)` / `HTTP nnn:` anywhere in the reply, never its first line only: a
# long message can push the status down, and a 404 read as "no status" would be
# downgraded from a missing tag to a warning by message length alone.
failure_kind() {
  local status
  # A rate limit — 429, or GitHub's 403 saying so, in its current or its older
  # abuse-detection wording — is a refusal anyone who can
  # trigger runs can cause, on any repo, trusted ones included. Read as a warning,
  # it would let an impostor SHA beside a real tag pass once any other pin
  # compared; so it fails, and a rerun once the limit resets settles it.
  if grep -qiE 'rate limit|abuse detection' <<<"$1" || grep -q 'HTTP 429' <<<"$1"; then
    echo limited
    return
  fi
  status=$(head -1 < <(grep -oE 'HTTP [0-9]{3}' <<<"$1"))
  case "${status#HTTP }" in
    404) echo missing ;;
    # A plain 403 is a refusal like the others, kept apart only because it is
    # the one a project may accept for a listed org (accepted_for).
    403) echo forbidden ;;
    '' | 401 | 5??) echo unaskable ;;
    *) echo invalid ;;  # 400, 422, and any other answer: the API spoke
  esac
}

# failure_reason <api output> — its first line, plus the status when that line
# lacks one, so a warning names the code it was classified by.
failure_reason() {
  local first status
  first=$(head -1 <<<"$1")
  status=$(head -1 < <(grep -oE 'HTTP [0-9]{3}' <<<"$1"))
  [ -n "$first" ] || first="no error reported"
  case "$first" in
    *"$status"*) printf '%s' "$first" ;;
    *) printf '%s (%s)' "$first" "$status" ;;
  esac
}

# resolve_tag <owner/repo> <tag> — prints `<kind> <detail>`, the kind being the
# verdict and never re-read from prose:
#
#   ok <sha>          the commit the tag names
#   missing <why>     404: no such tag
#   invalid <why>     400, 422, an answer that is not a tag on a commit, too deep
#   limited <why>     a rate limit (429, or a 403 that says so): fails, never warns
#   forbidden <why>   any other 403: a refusal, as unaskable, but acceptable per org
#   unaskable <why>   401, 5xx, or no status (transport)
#
# Only `git/ref/tags/<tag>` is asked, never `commits/<x>`: the commits endpoint
# takes any committish, so a SHA, a short SHA or a branch "resolved" there. An
# annotated tag's ref names a tag object rather than a commit, so it is peeled
# through `git/tags/<sha>` until a commit comes back. A peel that fails carries
# its own call's kind — a 403 mid-peel is a refusal — except a 404, which there
# means a dangling tag object rather than a missing tag, and is invalid.
resolve_tag() {
  local repo=$1 tag=$2 out type sha kind hops=0
  if ! out=$(api_object "repos/$repo/git/ref/tags/$tag"); then
    echo "$(failure_kind "$out") $(failure_reason "$out")"
    return
  fi
  while :; do
    type=${out%% *}
    sha=${out#* }
    # A whole-string match: grep matches per line, so a 40-hex line followed by
    # anything else would pass as a commit.
    if ! [[ "$sha" =~ $SHA_RE ]]; then
      echo "invalid unexpected answer for tag $tag: $(head -1 <<<"$out")"
      return
    fi
    case "$type" in
      commit) echo "ok $sha"; return ;;
      tag) ;;
      *) echo "invalid tag $tag points at a $type, not a commit"; return ;;
    esac
    hops=$((hops + 1))
    if [ "$hops" -gt "$MAX_TAG_PEEL" ]; then
      echo "invalid tag $tag is nested more than $MAX_TAG_PEEL tags deep"
      return
    fi
    if ! out=$(api_object "repos/$repo/git/tags/$sha"); then
      kind=$(failure_kind "$out")
      [ "$kind" = missing ] && kind=invalid
      echo "$kind could not peel tag object $sha: $(failure_reason "$out")"
      return
    fi
  done
}

# One lookup per repo@tag per run: a repo pinning the same action in every job
# would otherwise spend the API's rate limit on repeats. Parallel indexed arrays,
# because macOS ships bash 3.2, which has no associative ones.
cache_keys=()
cache_kind=()
cache_out=()
cache_size=0
lookup_kind=""
lookup_out=""

# cached_resolve <owner/repo> <tag> — sets lookup_kind and lookup_out, resolve_tag's
# two halves. Runs in the current shell, never in `$(…)`, or the cache would be
# written to a subshell.
cached_resolve() {
  local key="$1@$2" i answer
  for ((i = 0; i < cache_size; i++)); do
    if [ "${cache_keys[i]}" = "$key" ]; then
      lookup_kind=${cache_kind[i]}
      lookup_out=${cache_out[i]}
      return
    fi
  done
  answer=$(resolve_tag "$1" "$2")
  lookup_kind=${answer%% *}
  lookup_out=${answer#* }
  cache_keys[cache_size]=$key
  cache_kind[cache_size]=$lookup_kind
  cache_out[cache_size]=$lookup_out
  cache_size=$((cache_size + 1))
}

# tag_set_lookup <owner/repo> <major> — sets set_kind and set_out (never lookup_*, which the caller still reads) for "does the
# repo have a tag starting `<major>.`", so a more exact release exists and the bare
# major moves: `yes`, `no` (an empty answer is evidence of none), or the failure's
# own verdict (failure_kind). Cached, one call per repo@major.
moving_keys=()
moving_kind=()
moving_out=()
moving_size=0
tag_set_lookup() {
  local key="$1@$2" i out
  for ((i = 0; i < moving_size; i++)); do
    if [ "${moving_keys[i]}" = "$key" ]; then
      set_kind=${moving_kind[i]}
      set_out=${moving_out[i]}
      return
    fi
  done
  if [ -n "${PIN_RESOLVER:-}" ]; then
    # shellcheck disable=SC2086 # deliberately word-split: the hook is a command line.
    out=$($PIN_RESOLVER "repos/$1/git/matching-refs/tags/$2." 2>&1)
  else
    out=$(gh api "repos/$1/git/matching-refs/tags/$2." --jq '.[].ref' 2>&1)
  fi
  # shellcheck disable=SC2181 # the status of the substitution above, read after it.
  if [ $? -ne 0 ]; then
    set_kind=$(failure_kind "$out")
    set_out=$(failure_reason "$out")
  elif grep -q '^refs/tags/' <<<"$out"; then
    set_kind=yes
    set_out=""
  else
    set_kind=no
    set_out=""
  fi
  moving_keys[moving_size]=$key
  moving_kind[moving_size]=$set_kind
  moving_out[moving_size]=$set_out
  moving_size=$((moving_size + 1))
}

# moving_tag_message <owner/repo> <tag> — why a bare major is refused.
moving_tag_message() {
  printf '%s' "is a moving major tag: it stops matching this SHA at the next release; write the exact tag (list them: git ls-remote --tags https://github.com/$1); if this line is rendered, set the exact tag in .skeleton/project.json"
}

# judge_moving <where> <owner/repo> <tag> — a bare major is refused when the repo has
# a more exact release. The tag-set lookup ends in the same verdicts as the others: a
# rate limit always fails; a refusal fails under --require-resolution and --fix and
# warns once on a local run. The accepted-org exception does not apply: the tag
# itself was compared already. Returns non-zero when it failed the pin.
judge_moving() {
  local where=$1 apirepo=$2 tag=$3
  tag_set_lookup "$apirepo" "$tag"
  case "$set_kind" in
    no) return 0 ;;
    yes)
      if [ "$fix" -eq 1 ]; then
        fail "$where: $apirepo@$tag $(moving_tag_message "$apirepo") — --fix would write a moving \`# $tag\` comment; pin it by hand to an exact tag"
      else
        fail "$where: \`# $tag\` $(moving_tag_message "$apirepo")"
      fi ;;
    limited)
      fail "$where: the tags of $apirepo could not be listed: rate limited — $set_out; rerun once the limit resets" ;;
    unaskable | forbidden)
      if [ "$fix" -eq 1 ] || [ "$require_resolution" -eq 1 ]; then
        fail "$where: the tags of $apirepo could not be listed, so \`$tag\` could not be checked as a moving major — $set_out"
      else
        warn_once "$apirepo@$tag" "$where: the tags of $apirepo could not be listed, so \`$tag\` could not be checked as a moving major — $set_out; the pin's shape and comment are still enforced"
        return 0
      fi ;;
    *)
      fail "$where: could not list the tags of $apirepo — $set_out" ;;
  esac
  return 1
}

# Refs the API refused, one per repo@tag: an unreachable org repeats across every
# file that uses it, and a warning that repeats is a warning people skim past.
warned_keys=()
warned_size=0
unverified=""
compared=0

# warn_once <repo@tag> <message>
warn_once() {
  local i
  for ((i = 0; i < warned_size; i++)); do
    [ "${warned_keys[i]}" = "$1" ] && return
  done
  warned_keys[warned_size]=$1
  warned_size=$((warned_size + 1))
  unverified="${unverified:+$unverified }$1"
  echo "warning: $2" >&2
}

# Refusals a listed org was accepted for, one per repo@tag, kept apart from the
# warned set: the "not one compared" backstop counts only refusals nobody accepted.
accepted_keys=()
accepted_hits=0
accepted_list=""

# accepted_for <owner/repo> — prints "<who> on <date>" and succeeds when the
# repo's owner is an org the project accepts as unverifiable.
accepted_for() {
  local owner i
  owner=$(printf '%s' "${1%%/*}" | tr '[:upper:]' '[:lower:]')
  for ((i = 0; i < accepted_size; i++)); do
    if [ "${accepted_orgs[i]}" = "$owner" ]; then
      printf '%s on %s' "${accepted_by[i]}" "${accepted_on[i]}"
      return 0
    fi
  done
  return 1
}

# accept_once <repo@tag> <message>
accept_once() {
  local i
  for ((i = 0; i < accepted_hits; i++)); do
    [ "${accepted_keys[i]}" = "$1" ] && return
  done
  accepted_keys[accepted_hits]=$1
  accepted_hits=$((accepted_hits + 1))
  accepted_list="${accepted_list:+$accepted_list }$1"
  echo "warning: $2" >&2
}

failures=0
fail() {
  echo "FAIL $1" >&2
  failures=$((failures + 1))
}

# trim strips leading and trailing whitespace without xargs, which errors on an
# unmatched quote — and an errored trim produced an *empty* ref, which the empty
# case used to skip silently. A guard whose parse failure means "pass" is worse
# than no guard.
trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

# check_comment <where> <repo> <sha> <comment> — the `# <tag>` beside a SHA pin
# must name a tag on that commit.
check_comment() {
  local where=$1 repo=$2 ref=$3 comment=$4 apirepo acceptance
  if ! grep -Eq "$TAG_NAME_RE" <<<"$comment" || [[ "$comment" == *..* ]]; then
    fail "$where: \`# $comment\` is not a tag name"
    return
  fi
  # The API is asked about the repository, not the action inside it:
  # `owner/repo/subpath@sha` is a correct pin, and asking about the subpath 404s —
  # which would have read as "that version does not exist".
  apirepo=$(printf '%s' "$repo" | cut -d/ -f1,2)
  [ "$resolver_available" -eq 1 ] || return
  cached_resolve "$apirepo" "$comment"
  case "$lookup_kind" in
    ok)
      compared=$((compared + 1))
      if [ "$lookup_out" != "$ref" ]; then
        fail "$where: $repo is pinned to $ref but \`# $comment\` resolves to $lookup_out"
      elif grep -Eq "$MOVING_TAG_RE" <<<"$comment"; then
        judge_moving "$where" "$apirepo" "$comment" || true
      fi
      ;;
    missing)
      fail "$where: $apirepo has no tag \`$comment\` — the comment names a version that does not exist"
      ;;
    # A refusal is not evidence about the tag. Reporting an offline laptop or an
    # org's IP allow list as "this version does not exist" is a red gate with the
    # wrong cause, over refs that are all correctly pinned. A repo whose org refuses
    # the runner is that org's; its owner controls its tags too, so the comparison
    # proves nothing there that the warning gives up. That holds locally only: under
    # --require-resolution (CI) every pin must be compared, as it always was, since a
    # blocked org's fork network can host an impostor SHA nobody compared; and under
    # --fix, which promises a tree it has checked.
    #
    # Under --require-resolution a plain 403 from an org the project accepts as
    # unverifiable warns instead, naming the acceptance: that org's refusal is a
    # risk a person signed for in project.json, not a check that went down.
    unaskable | forbidden)
      if [ "$fix" -eq 0 ] && [ "$require_resolution" -eq 1 ] && [ "$lookup_kind" = forbidden ] \
        && acceptance=$(accepted_for "$apirepo"); then
        accept_once "$apirepo@$comment" "$where: $apirepo@$comment could not be checked — $lookup_out; accepted as unverifiable by $acceptance — $pins_source"
      elif [ "$fix" -eq 1 ] || [ "$require_resolution" -eq 1 ]; then
        fail "$where: $apirepo@$comment could not be checked — $lookup_out"
      else
        warn_once "$apirepo@$comment" "$where: $apirepo@$comment could not be checked — $lookup_out; the pin's shape and comment are still enforced"
      fi
      ;;
    limited)
      fail "$where: $apirepo@$comment could not be checked: rate limited — $lookup_out; rerun once the limit resets"
      ;;
    *)
      fail "$where: could not resolve $apirepo@$comment — $lookup_out"
      ;;
  esac
}

# Rewrites queued by --fix for the current file, applied once its lines are all
# read: the scan never reads a file it is in the middle of rewriting.
fix_linenos=()
fix_texts=()
fix_size=0
fixed=0

# queue_fix <where> <line> <repo> <ref> — queues the pinned form of a mutable ref,
# or fails saying why it must be pinned by hand.
queue_fix() {
  local where=$1 line=$2 repo=$3 ref=$4 apirepo
  if ! [[ "$line" =~ $FIXABLE_RE ]]; then
    fail "$where: $repo@$ref is a mutable ref on a line --fix does not rewrite (only a plain \`uses: owner/repo@tag\`) — pin it by hand"
    return
  fi
  local prefix=${BASH_REMATCH[1]}
  # The rewrite is built from this line's own capture, never from the scan's
  # reading of it: the scan reads a whole line, comment included, and must never
  # hand --fix an action named only in a comment. A comment that mentions `uses`
  # at all is refused rather than reasoned about.
  if [ "${BASH_REMATCH[3]}" != "$repo" ] || [ "${BASH_REMATCH[4]}" != "$ref" ] \
    || [[ "${BASH_REMATCH[5]}" == *uses* ]]; then
    fail "$where: the comment on this line names an action — --fix rewrites only a plain \`uses: owner/repo@tag\`; pin it by hand"
    return
  fi
  if ! grep -Eq "$TAG_NAME_RE" <<<"$ref" || [[ "$ref" == *..* ]]; then
    fail "$where: $repo@$ref is not a tag name — pin it by hand"
    return
  fi
  apirepo=$(printf '%s' "$repo" | cut -d/ -f1,2)
  cached_resolve "$apirepo" "$ref"
  case "$lookup_kind" in
    ok)
      if grep -Eq "$MOVING_TAG_RE" <<<"$ref"; then
        judge_moving "$where" "$apirepo" "$ref" || return
      fi
      ;;
    missing)
      fail "$where: $apirepo has no tag \`$ref\` — --fix pins tags only (a branch is not a version); pin it by hand"
      return ;;
    *)
      fail "$where: $repo@$ref could not be pinned — $lookup_out"
      return ;;
  esac
  fix_linenos[fix_size]=${where##*:}
  fix_texts[fix_size]="$prefix$repo@$lookup_out # $ref"
  # A CRLF file keeps its ending on the rewritten line, as on every other.
  case "$line" in *$'\r') fix_texts[fix_size]+=$'\r' ;; esac
  fix_size=$((fix_size + 1))
  echo "pinned $where: $repo@$ref -> $lookup_out # $ref"
}

# apply_fixes <file> — rewrites each queued line by number. One line in, one line
# out, so the numbers stay valid across rewrites. The text travels through the
# environment, never `awk -v`, which processes backslash escapes in its value; and
# the file is rewritten in place (`cat >`), so it keeps its mode.
apply_fixes() {
  local file=$1 i tmp
  for ((i = 0; i < fix_size; i++)); do
    tmp=$(mktemp) || { fail "$file: cannot create a temporary file for --fix"; return; }
    if PIN_REPL=${fix_texts[i]} awk -v n="${fix_linenos[i]}" \
      'NR == n { print ENVIRON["PIN_REPL"]; next } { print }' "$file" >"$tmp" \
      && cat "$tmp" >"$file"; then
      fixed=$((fixed + 1))
    else
      fail "$file:${fix_linenos[i]}: --fix could not rewrite the line"
    fi
    rm -f "$tmp"
  done
  fix_size=0
}

checked=0
for file in "${files[@]}"; do
  [ -f "$file" ] || continue
  matches=$(grep -nE "$USES_KEY" "$file") || continue
  while IFS= read -r numbered; do
    lineno=${numbered%%:*}
    line=${numbered#*:}
    where="$file:$lineno"

    uses_count=$(printf '%s\n' "$line" | grep -oE "$USES_KEY" | wc -l | tr -d ' ')
    if [ "$uses_count" -gt 1 ]; then
      fail "$where: more than one \`uses\` on one line — only one could be graded; put each step on its own line"
      continue
    fi

    # Whether `uses` is the first key on its line decides how strictly the value is
    # graded — see the header.
    first_key=0
    if grep -Eq '^[[:space:]{,-]*["'"'"']?uses["'"'"']?[[:space:]]*:' <<<"$line"; then
      first_key=1
    fi
    # Everything after the key's colon, with flow-style punctuation dropped and any
    # following key in the same mapping cut off. A `uses` value never contains a
    # comma, and `- {uses: X, with: {…}}` otherwise reduced to a ref with
    # `, with: …` welded to it and failed as a mutable one.
    value=$(printf '%s' "$line" | sed -E 's/.*["'"'"']?uses["'"'"']?[[:space:]]*:[[:space:]]*//' | tr -d '{}[]')
    case "$value" in
      '>'* | '|'* | '*'*)
        fail "$where: \`uses:\` value starts with \`${value:0:1}\` — a block scalar or YAML alias this check cannot read; write the ref on the line"
        continue
        ;;
    esac
    pin=${value%%#*}
    comment=""
    case "$value" in *'#'*) comment=${value#*#} ;; esac
    pin=$(trim "$(printf '%s' "$pin" | tr -d '"'"'")")
    pin=${pin%%,*}
    pin=$(trim "$pin")
    comment=$(trim "$comment")
    comment=${comment%% *}  # first word, so `# v7 (pinned 2026-08)` still yields v7

    case "$pin" in
      ./*|docker://*) continue ;;  # local composite action, or a container step
      '')
        # Only when `uses` was the first key on its line: mid-line, an empty value is
        # far more likely to be prose than a step.
        if [ "$first_key" -eq 1 ]; then
          fail "$where: \`uses:\` with no ref on the line"
        fi
        continue
        ;;
      # No owner/repo at all is not an action reference: a `with:` input that happens
      # to be named `uses`, or a shell line quoting the word. Skipped rather than
      # failed, in both positions.
      */*) ;;
      *) continue ;;
    esac
    case "$pin" in
      *@*) ;;
      *) fail "$where: \`$pin\` names no ref at all"; continue ;;
    esac

    repo=${pin%@*}
    ref=${pin##*@}
    checked=$((checked + 1))

    if ! [[ "$ref" =~ $SHA_RE ]]; then
      if [ "$fix" -eq 1 ]; then
        queue_fix "$where" "$line" "$repo" "$ref"
      else
        fail "$where: $repo@$ref is a mutable ref — pin it to a 40-character commit SHA (or run with --fix)"
      fi
      continue
    fi
    if [ -z "$comment" ]; then
      fail "$where: $repo is pinned with no \`# <tag>\` comment saying which version that SHA is"
      continue
    fi
    check_comment "$where" "$repo" "$ref" "$comment"
  done <<<"$matches"
  apply_fixes "$file"
done

if [ "$resolver_available" -eq 0 ]; then
  if [ "$require_resolution" -eq 1 ]; then
    fail "no tag resolver: install gh and authenticate, or set PIN_RESOLVER"
  else
    echo "note: tag comments not resolved (no gh token) — pin format only" >&2
  fi
fi

if [ "$default_list" -eq 1 ] && [ "$checked" -eq 0 ]; then
  fail "no third-party action ref found in ${#files[@]} file(s) — the file list has stopped matching"
fi

# A green line over a check that compared nothing would read as "pins verified"
# while all it established is that they are 40 hex characters long. One org
# refusing the runner warns; every ref refused is a dead token or a blocked
# network, and that is the check being down.
if [ "$compared" -eq 0 ] && [ "$warned_size" -gt 0 ]; then
  fail "not one pin could be compared — the check is unavailable, not the pins sound (unverified: $unverified)"
fi

summary=""
if [ "$resolver_available" -eq 1 ]; then
  summary="; $compared compared against their tag"
  [ -z "$unverified" ] || summary="$summary; unverified (shape and comment still enforced): $unverified"
  [ -z "$accepted_list" ] || summary="$summary; accepted as unverifiable ($pins_source): $accepted_list"
fi
[ "$fixed" -eq 0 ] || summary="$summary; $fixed pinned by --fix"

if [ "$failures" -gt 0 ]; then
  echo "verify-action-pins: $failures problem(s) across ${#files[@]} file(s)$summary" >&2
  exit 1
fi
echo "verify-action-pins: $checked third-party action ref(s) pinned across ${#files[@]} file(s)$summary"
