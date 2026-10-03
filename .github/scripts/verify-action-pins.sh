#!/usr/bin/env bash
# Fails when a third-party GitHub Action is referenced by anything other than a
# full commit SHA, or when the tag comment beside that SHA does not name a tag on
# that commit.
#
# A git tag is mutable: the upstream owner — or whoever compromises that account —
# can re-point `@v3` at another commit and every run here picks it up with no diff
# in this repo, holding whatever token that job holds.
#
# The trailing `# v3` is checked, not trusted: without that check the comment is
# decoration, and a PR pinning an attacker SHA beside a reassuring tag name reads
# as compliant. It is looked up as a *tag* and nothing else — see resolve_tag — so
# a comment holding the SHA itself, an abbreviation of it, or a branch named like a
# version does not pass. A tag that resolves to nothing fails too — but a lookup
# that could not be performed is reported as itself, never as "that version does
# not exist".
#
# Usage: verify-action-pins.sh [--require-resolution] [file ...]
#
#   With no files, every .github yaml git knows about — tracked or merely present —
#   so a workflow added in the same commit is checked before it is staged. In that
#   mode, finding no ref at all is a failure: it means the file list stopped
#   matching, which is how a guard goes quietly blind.
#
#   --require-resolution turns "no resolver available" into a failure. CI passes it,
#   because there a missing token is a broken job and not an offline laptop; a local
#   run without one still checks that every ref is a SHA and says what it skipped.
#
#   PIN_RESOLVER overrides how the GitHub API is asked: a command taking one API
#   path (`repos/<owner/repo>/git/ref/tags/<tag>`, `repos/<owner/repo>/git/tags/<sha>`)
#   and printing that answer's `<object.type> <object.sha>`, non-zero with the
#   error on stdout when the lookup fails. The test script uses it; nothing else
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
#     trusted only through review. (A lane branch cannot write it — `.github/` is in
#     the write boundary's deny core.)
set -uo pipefail

# Annotated tags may point at other tags; this many hops is far past any real chain
# and bounds a cycle.
MAX_TAG_PEEL=5
# The `uses` key, wherever a YAML separator can put it. Matches `uses:`, `- uses:`,
# `"uses":`, `uses :`, `- {uses: …}` and the same key inside a flow sequence —
# `steps: [{uses: …}]`. Each of the latter is legal YAML that GitHub accepts, and
# each walked past the first version of this pattern while being genuinely unpinned.
USES_KEY='(^|[[:space:],{[])["'"'"']?uses["'"'"']?[[:space:]]*:'
# What a tag name may contain. Narrower than git allows, and deliberately: the name
# is spliced into an API path, and `../heads/v6` would otherwise walk out of tags/.
TAG_NAME_RE='^[A-Za-z0-9][A-Za-z0-9._+/-]*$'

require_resolution=0
files=()
default_list=1
for arg in "$@"; do
  case "$arg" in
    --require-resolution) require_resolution=1 ;;
    # Anything else that looks like a flag is a typo, not a filename. Without this,
    # `--require-resolutions` became a path, matched no file, checked nothing and
    # exited 0 — a green job over an unread repository.
    -*) echo "verify-action-pins: unknown option $arg" >&2; exit 2 ;;
    *) files+=("$arg"); default_list=0 ;;
  esac
done

if [ ${#files[@]} -eq 0 ]; then
  # Untracked included, for the reason check-doc-links.py lists them: `make all`
  # gates the commit before `git add`, so an index-only read never sees the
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

resolver_available=0
if [ -n "${PIN_RESOLVER:-}" ]; then
  resolver_available=1
elif command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  resolver_available=1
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

# resolve_tag <owner/repo> <tag> — prints the commit SHA the tag names and returns
# 0; otherwise prints `missing` (no such tag) or `error: <why>` and returns 1.
#
# Only `git/ref/tags/<tag>` is asked, never `commits/<x>`: the commits endpoint
# takes any committish, so a SHA, a short SHA or a branch "resolved" there. An
# annotated tag's ref names a tag object rather than a commit, so it is peeled
# through `git/tags/<sha>` until a commit comes back.
resolve_tag() {
  local repo=$1 tag=$2 out type sha hops=0
  if ! out=$(api_object "repos/$repo/git/ref/tags/$tag"); then
    case "$out" in
      ''|*404*) echo missing ;;
      *) echo "error: $(printf '%s' "$out" | head -1)" ;;
    esac
    return 1
  fi
  while :; do
    type=${out%% *}
    sha=${out#* }
    if ! printf '%s' "$sha" | grep -Eq '^[0-9a-f]{40}$'; then
      echo "error: unexpected answer for tag $tag: $(printf '%s' "$out" | head -1)"
      return 1
    fi
    case "$type" in
      commit) echo "$sha"; return 0 ;;
      tag) ;;
      *) echo "error: tag $tag points at a $type, not a commit"; return 1 ;;
    esac
    hops=$((hops + 1))
    if [ "$hops" -gt "$MAX_TAG_PEEL" ]; then
      echo "error: tag $tag is nested more than $MAX_TAG_PEEL tags deep"
      return 1
    fi
    if ! out=$(api_object "repos/$repo/git/tags/$sha"); then
      echo "error: could not peel tag object $sha: $(printf '%s' "$out" | head -1)"
      return 1
    fi
  done
}

# One lookup per repo@tag per run: a repo pinning the same action in every job
# would otherwise spend the API's rate limit on repeats. Parallel indexed arrays,
# because macOS ships bash 3.2, which has no associative ones.
cache_keys=()
cache_status=()
cache_out=()
cache_size=0
lookup_status=0
lookup_out=""

# cached_resolve <owner/repo> <tag> — sets lookup_status and lookup_out. Runs in
# the current shell, never in `$(…)`, or the cache would be written to a subshell.
cached_resolve() {
  local key="$1@$2" i
  for ((i = 0; i < cache_size; i++)); do
    if [ "${cache_keys[i]}" = "$key" ]; then
      lookup_status=${cache_status[i]}
      lookup_out=${cache_out[i]}
      return
    fi
  done
  lookup_out=$(resolve_tag "$1" "$2")
  lookup_status=$?
  cache_keys[cache_size]=$key
  cache_status[cache_size]=$lookup_status
  cache_out[cache_size]=$lookup_out
  cache_size=$((cache_size + 1))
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
  local where=$1 repo=$2 ref=$3 comment=$4 apirepo
  if ! printf '%s' "$comment" | grep -Eq "$TAG_NAME_RE" || [[ "$comment" == *..* ]]; then
    fail "$where: \`# $comment\` is not a tag name"
    return
  fi
  [ "$resolver_available" -eq 1 ] || return

  # The API is asked about the repository, not the action inside it:
  # `owner/repo/subpath@sha` is a correct pin, and asking about the subpath 404s —
  # which would have read as "that version does not exist".
  apirepo=$(printf '%s' "$repo" | cut -d/ -f1,2)
  cached_resolve "$apirepo" "$comment"
  if [ "$lookup_status" -eq 0 ]; then
    if [ "$lookup_out" != "$ref" ]; then
      fail "$where: $repo is pinned to $ref but \`# $comment\` resolves to $lookup_out"
    fi
    return
  fi
  # A failed lookup is not evidence about the tag. Reporting an offline laptop or a
  # rate limit as "this version does not exist" is a red gate with the wrong cause,
  # over refs that are all correctly pinned.
  if [ "$lookup_out" = missing ]; then
    fail "$where: $apirepo has no tag \`$comment\` — the comment names a version that does not exist"
  else
    fail "$where: could not resolve $apirepo@$comment — ${lookup_out#error: }"
  fi
}

checked=0
for file in "${files[@]}"; do
  [ -f "$file" ] || continue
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
    if printf '%s' "$line" | grep -Eq '^[[:space:]{,-]*["'"'"']?uses["'"'"']?[[:space:]]*:'; then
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

    if ! printf '%s' "$ref" | grep -Eq '^[0-9a-f]{40}$'; then
      fail "$where: $repo@$ref is a mutable ref — pin it to a 40-character commit SHA"
      continue
    fi
    if [ -z "$comment" ]; then
      fail "$where: $repo is pinned with no \`# <tag>\` comment saying which version that SHA is"
      continue
    fi
    check_comment "$where" "$repo" "$ref" "$comment"
  done < <(grep -nE "$USES_KEY" "$file")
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

if [ "$failures" -gt 0 ]; then
  echo "verify-action-pins: $failures problem(s) across ${#files[@]} file(s)" >&2
  exit 1
fi
echo "verify-action-pins: $checked third-party action ref(s) pinned across ${#files[@]} file(s)"
