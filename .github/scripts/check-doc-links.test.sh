#!/usr/bin/env bash
# Feed check-doc-links.py the cases it is meant to catch and the ones it is
# meant to let through. A rule that only ever passes proves nothing — so every
# fixture here was written by breaking the rule it covers and watching it flip.
set -uo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-doc-links.py"
PASS=0
FAIL=0

# Builds a throwaway git repo, writes one markdown file, asserts the exit code
# and — where the exit code alone would not distinguish a crash from a finding —
# a substring of the output.
#   run_case <label> <want-exit> <body> [path, default docs/page.md] [want-output]
run_case() {
  local label="$1" want="$2" body="$3" rel="${4:-docs/page.md}" want_out="${5:-}"
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  git -C "$tmp" init -q
  mkdir -p "$tmp/$(dirname "$rel")" "$tmp/.github/scripts"
  : >"$tmp/real.md"
  : >"$tmp/real guide.md"
  printf '%s' "$body" >"$tmp/$rel"
  # The script resolves its own repo root, so it must live inside the fixture.
  cp "$SCRIPT" "$tmp/.github/scripts/"
  git -C "$tmp" add -A >/dev/null

  local out got
  out="$(cd "$tmp" && python3 -I .github/scripts/check-doc-links.py 2>&1)"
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

echo "check-doc-links:"

run_case 'a resolving link passes'             0 '[real](../real.md)'
run_case 'a dead link fails'                   1 '[gone](../nope.md)' '' '1 dead relative link'

# Fences. The third case is the one that matters: a fence that CLOSES must
# re-enable scanning, which an unclosed-fence fixture cannot prove.
run_case 'a dead link inside a fence passes'   0 '```
[gone](../nope.md)
```'
run_case 'a ``` inside a ~~~ block passes'     0 '~~~
```
[gone](../nope.md)
~~~
'
run_case 'a dead link after a closed fence fails' 1 '```
sample
```
[gone](../nope.md)' '' '1 dead relative link'
# A ```` fence exists to show a ``` example; the inner marker must not close it.
run_case 'a ``` inside a ```` fence passes'    0 '````
```
[gone](../nope.md)
```
````'
run_case 'an info string does not close a fence' 0 '```
```python
[gone](../nope.md)'
# CommonMark: a backtick fence's info string holds no backtick, so this opens nothing.
run_case 'a line of inline code opens no fence, so a dead link after it fails' 1 '```foo``` is inline
[gone](../nope.md)' '' '1 dead relative link'
run_case 'a ```bash fence still hides the links inside it'   0 '```bash
[gone](../nope.md)
```'
run_case 'a ~~~ fence whose info string holds a backtick still opens' 0 '~~~ a`b
[gone](../nope.md)
~~~'

# Reference-style links carry no `](`, so the definition is what gets checked.
# Prose about markdown is not markdown. AGENTS.md quotes this exact sequence.
run_case 'link syntax inside a code span passes' 0 'the usage carries no `](` at all'
run_case 'a live reference definition passes'  0 '[t][d]

[d]: ../real.md'
run_case 'a dead reference definition fails'   1 '[t][d]

[d]: ../nope.md' '' '1 dead relative link'
# An angle-bracket destination is parsed as an inline link's is: the brackets are
# not part of the path, and a space inside them is.
run_case 'an angle-bracket reference definition passes' 0 '[t][g]

[g]: <../real.md>'
run_case 'a spaced angle-bracket reference definition passes' 0 '[t][g]

[g]: <../real guide.md> "Title"'
run_case 'a dead spaced angle-bracket reference definition fails' 1 '[t][g]

[g]: <../nope guide.md>' '' 'nope guide.md'

# Targets that are not ours to resolve.
run_case 'an http link passes'                 0 '[site](https://example.com/x.md)'
run_case 'a mailto passes'                     0 '[mail](mailto:a@b.c)'
run_case 'a root-relative link passes'         0 '[abs](/x.md)'
run_case 'an anchor-only link passes'          0 '[here](#section)'

# Syntax the target has to survive. Each asserts the LIVE file still resolves,
# which is where a parsing regression shows up as a red gate on a clean tree.
run_case 'a fragment on a live file passes'    0 '[real](../real.md#L4)'
run_case 'a title on a live file passes'       0 '[real](../real.md "Title")'
run_case 'an angle-bracket target passes'      0 '[real](<../real.md>)'
run_case 'a directory target passes'           0 '[dir](../docs/)'

# Case: macOS resolves ../REAL.md and GitHub does not, so the explicit check is
# what catches it — and asserting its message is what proves that branch fired.
# On a case-sensitive filesystem the link is plain rot and never reaches it, so
# probe rather than assert a message only one platform can produce.
probe="$(mktemp -d)"
: >"$probe/case.md"
if [ -e "$probe/CASE.md" ]; then WANT_CASE='case mismatch on disk'; else WANT_CASE='1 dead relative link'; fi
rm -rf "$probe"
run_case 'a wrong-case target fails'           1 '[real](../REAL.md)' '' "$WANT_CASE"

# A target that climbs out of the repository resolves to nothing on GitHub, so
# it is rot like any other — the checker does not get to call it deliberate.
run_case 'an out-of-repo target fails'         1 '[sibling](../../other-repo/x.md)' '' 'outside the repository'

# The index is not the tree. `git ls-files` alone would miss a doc written but
# not yet staged — which is any doc a `make all` runs over before it is staged
# — and would crash on one deleted but not yet `git rm`'d.
index_case() {
  local label="$1" want="$2" want_out="$3" mutate="$4"
  local tmp
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' RETURN

  git -C "$tmp" init -q
  mkdir -p "$tmp/docs" "$tmp/.github/scripts"
  : >"$tmp/real.md"
  printf '[real](../real.md)' >"$tmp/docs/staged.md"
  cp "$SCRIPT" "$tmp/.github/scripts/"
  git -C "$tmp" add -A >/dev/null
  (cd "$tmp" && eval "$mutate")

  local out got
  out="$(cd "$tmp" && python3 -I .github/scripts/check-doc-links.py 2>&1)"
  got=$?
  if [ "$got" = "$want" ] && [[ "$out" == *"$want_out"* ]]; then
    echo "  ok   $label"
    PASS=$((PASS + 1))
  else
    echo "  FAIL $label (want exit $want + '$want_out', got $got)"
    echo "       $out"
    FAIL=$((FAIL + 1))
  fi
}

index_case 'an unstaged new doc is checked' 1 '1 dead relative link' \
  "printf '[gone](../nope.md)' > docs/fresh.md"
index_case 'a deleted-but-not-git-rm doc is not a crash' 0 'every relative target resolves' \
  "rm docs/staged.md"

echo "  ${PASS} passed, ${FAIL} failed"
[ "$FAIL" = 0 ]
