#!/usr/bin/env bash
# The repository-name rule (owner/name; no `.` or `..` name part, no leading `.` owner) is spelled in four scripts that
# run from sparse base checkouts, so no runtime helper can share it: ci-tag, gate-verdict, gate-on-demand and
# tested-tree each carry a REPO_RE and a predicate of their own. This suite lifts each script's own REPO_RE line and
# its own predicate line out of the file and runs one table of names through all four, so a copy that drifts fails here.
# Move the four spellings together; a name added to the table goes in with its verdict. Bash 3.2 safe.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd)
fails=0
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

# name|verdict: a name and whether every script must accept it (yes) or refuse it (no).
TABLE=(
  'acme/app|yes'
  'acme/repo.name|yes'
  'acme/.github|yes'
  'acme/.|no'
  'acme/..|no'
  '.acme/app|no'
  'acme|no'
  'acme/app/x|no'
  '|no'
  'acme/my app|no'
  'acme /app|no'
  ' acme/app|no'
  'acme/app |no'
)

# script|the variable its predicate reads (repo_ok reads $1)
SCRIPTS=(
  'ci-tag|1'
  'gate-verdict|repo'
  'gate-on-demand|1'
  'tested-tree|REPO'
)

# verdict <script> <variable> <name>: runs the script's own REPO_RE line and predicate line on the name.
verdict() {
  local file=$here/$1 var=$2 name=$3 rule expr
  rule=$(grep -m1 '^REPO_RE=' "$file")
  expr=$(grep -m1 '=~ \$REPO_RE' "$file" | sed -E 's/^.*\[\[ (.*) \]\].*$/\1/')
  [[ -n $rule && -n $expr ]] || { echo "missing"; return; }
  (
    eval "$rule"
    set -- "$name"
    case $var in repo) repo=$name ;; REPO) REPO=$name ;; esac
    if eval "[[ $expr ]]" 2> /dev/null; then echo yes; else echo no; fi
  )
}

for entry in "${SCRIPTS[@]}"; do
  script=${entry%%|*}
  var=${entry#*|}
  for row in "${TABLE[@]}"; do
    name=${row%|*}
    want=${row##*|}
    got=$(verdict "$script" "$var" "$name")
    [[ $got == "$want" ]] || fail "$script: '$name' is $got, the table says $want"
  done
done

if [[ $fails -ne 0 ]]; then echo "repo-name-rule.test: $fails failed"; exit 1; fi
echo "repo-name-rule.test: ok"
