#!/usr/bin/env bash
# Drive gcloud-read against a stub `gcloud` first on PATH: no network, no
# credentials, no real gcloud. The stub records the argv it was handed, one
# argument per line, so "refused" means the log stayed empty, not only that the
# exit code was non-zero, and "allowed" means gcloud saw exactly that argv.
# Run: bash .claude/bin/gcloud-read.test.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP=$(mktemp -d) || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0; FAIL=0

# A scratch root: the wrapper resolves its narrowing file from its own path, so a
# copy under <tmp>/<name>/.claude/bin/ reads <tmp>/<name>/.skeleton/ and nothing here.
root() {  # root <name>
    mkdir -p "$TMP/$1/.claude/bin" "$TMP/$1/.skeleton"
    cp "$HERE/gcloud-read" "$TMP/$1/.claude/bin/gcloud-read"
}
root main

STUBDIR="$TMP/stub-bin"; mkdir -p "$STUBDIR"
cat > "$STUBDIR/gcloud" <<'STUB'
#!/bin/bash
for a in "$@"; do printf '%s\n' "$a"; done >> "$STUB_ARGV"
echo "stub gcloud ran"
STUB
chmod +x "$STUBDIR/gcloud"

# run <root> <args...>: status in $rc, output in $out, the stub's argv log in $argv.
run() {
    local name=$1; shift
    STUB_ARGV="$TMP/argv"; : > "$STUB_ARGV"
    out=$(cd "$TMP" && env PATH="$STUBDIR:$PATH" STUB_ARGV="$STUB_ARGV" \
            bash "$TMP/$name/.claude/bin/gcloud-read" "$@" 2>&1); rc=$?
    argv=$(cat "$STUB_ARGV")
}

ok()   { echo "  ok   $1"; PASS=$((PASS + 1)); }
bad()  { echo "  FAIL $1 (rc=$rc, out: $(printf '%s' "$out" | tr '\n' '|'), argv: $(printf '%s' "$argv" | tr '\n' ' '))"; FAIL=$((FAIL + 1)); }

# allowed <label> <args...>: exit 0, and gcloud received exactly <args...>.
allowed() {
    local label=$1; shift
    run main "$@"
    local want; want=$(printf '%s\n' "$@")
    if [ "$rc" -eq 0 ] && [ "$argv" = "$want" ]; then ok "$label"; else bad "$label"; fi
}

# refused <label> <grep text> <args...>: non-zero, gcloud never invoked, the message
# carries <grep text> and points at raw gcloud.
refused_in() {
    local name=$1 label=$2 text=$3; shift 3
    run "$name" "$@"
    if [ "$rc" -ne 0 ] && [ -z "$argv" ] && grep -qF -- "$text" <<<"$out" && grep -qF "raw gcloud" <<<"$out"
    then ok "$label"; else bad "$label"; fi
}
refused() { refused_in main "$@"; }

echo "gcloud-read: allowed shapes reach gcloud with exactly their argv"
allowed "logging read with a filter and options" logging read 'severity>=ERROR AND resource.type="cloud_run_revision"' --freshness=1d --limit=50 --format=json
allowed "logging read, options spelled --opt value" logging read --freshness 2h --limit 10 --order desc --project my-proj
allowed "a list" run services list --region=europe-west1 --project=my-proj
allowed "a describe with a resource id" sql instances describe main-db --project=my-proj
allowed "a list with a positional path" artifacts docker images list europe-west1-docker.pkg.dev/my-proj/repo --limit=5
allowed "a list with a filter and a format" compute firewall-rules list '--filter=network:default' '--format=table(name, sourceRanges.list())'
allowed "a describe with --zone" compute disks list --zone=europe-west1-b
allowed "a projects describe" projects describe my-proj
allowed "a describe with --location" pubsub subscriptions describe sub-1 --project=my-proj
allowed "storage objects list with a gs:// path" storage objects list gs://bucket/prefix/
allowed "run revisions list in its default format (must remain allowed)" run revisions list --region=europe-west1

echo "gcloud-read: groups that leak are refused, naming why"
refused "secrets" "secret" secrets versions access latest --secret=x
refused "secrets list too: the whole group" "secret" secrets list
refused "auth" "token" auth print-access-token
refused "auth list" "token" auth list
refused "config" "credential" config list
refused "kms" "key" kms keys list --keyring=k --location=global
refused "iam service-accounts keys" "key" iam service-accounts keys list --iam-account=a@b.iam.gserviceaccount.com
refused "run services describe prints env values" "environment variable" run services describe svc --region=europe-west1
refused "run jobs describe prints env values" "environment variable" run jobs describe job --region=europe-west1
refused "run revisions describe prints env values" "environment variable" run revisions describe rev-1
refused "functions describe prints env values" "environment variable" functions describe fn
refused "app" "environment variable" app versions describe v1 --service=default
refused "app describe" "environment variable" app describe
refused "a list whose full resource prints env values refuses --format" "environment variable" run services list --format=json
refused "  …in either spelling" "environment variable" run services list --format json
refused "alpha" "pre-release" alpha run services list
refused "beta" "pre-release" beta compute instances list

echo "gcloud-read: identity options and unknown options are refused"
refused "--impersonate-service-account" "identity" projects list --impersonate-service-account=a@b.iam.gserviceaccount.com
refused "--access-token-file" "identity" projects list --access-token-file=/tmp/t
refused "--credential-file-override" "identity" projects list --credential-file-override=/tmp/c.json
refused "--account" "identity" projects list --account=a@b.c
refused "--account, space spelling" "identity" projects list --account a@b.c
refused "--configuration selects an identity too" "identity" projects list --configuration=prod
refused "--flags-file" "not in the allowed set" projects list --flags-file=f.yaml
refused "--verbosity" "not in the allowed set" projects list --verbosity=debug
refused "a short option" "not in the allowed set" projects list -q
refused "an option given twice" "twice" projects list --limit=1 --limit=2
refused "an option missing its value" "value" projects list --limit
refused "an empty value" "value" projects list --project=
refused "a value starting with -" "value" logging read --filter --impersonate-service-account=x
refused "a malformed --limit" "--limit" projects list --limit=all

echo "gcloud-read: mutation verbs and unknown forms are refused"
for verb in create delete update deploy execute set-iam-policy add-iam-policy-binding; do
    refused "run services $verb" "not a read form" run services "$verb" svc
done
refused "run deploy" "not a read form" run deploy svc --image=x
refused "run jobs execute" "not a read form" run jobs execute job
refused "compute ssh" "not a read form" compute ssh vm --zone=a
refused "a mutation verb hidden before list: gcloud would run delete on an instance named list" "not a read form" compute instances delete list
refused "projects add-iam-policy-binding" "not a read form" projects add-iam-policy-binding p --member=x --role=y
refused "storage rm" "not a read form" storage rm gs://b/o
refused "builds submit" "not a read form" builds submit .
refused "an unknown group" "not a read form" made-up-group list
refused "no form at all" "not a read form" projects
refused "describe without its resource id" "resource id" sql instances describe
refused "a second positional" "resource id" sql instances describe a b
refused "a positional that is not a plain resource id" "resource id" sql instances describe 'a b'

echo "gcloud-read: shell metacharacters and leading options never reach gcloud"
refused "a first argument starting with -" "first argument" --project=p projects list
refused "-- as the first argument" "first argument" -- projects list
refused "-- after the form" "not in the allowed set" projects list -- --account=x
refused "a semicolon" "metacharacter" projects describe 'p;id'
refused "a command substitution" "metacharacter" projects describe 'p$(id)'
refused "backticks" "metacharacter" logging read 'severity=`id`'
refused "a pipe" "metacharacter" logging read 'a|b'
refused "an ampersand" "metacharacter" projects list '--filter=a&b'
refused "a newline" "metacharacter" projects describe $'p\nid'
refused "a backslash" "metacharacter" logging read 'a\b'
refused "a metacharacter in a command word" "metacharacter" 'projects;' list
LONG=$(printf 'a%.0s' $(seq 1 1025))
refused "an argument over the length cap" "longer than" projects describe "$LONG"
allowed "an argument at the length cap: the patterns themselves carry no bound over 255, which macOS cannot compile (must remain allowed)" projects describe "${LONG:1}"

echo "gcloud-read: the project narrows, never widens (.skeleton/gcloud-read-narrow)"
root narrow
printf '%s\n' '# this project reads no logs' '' 'logging read' 'compute' > "$TMP/narrow/.skeleton/gcloud-read-narrow"
refused_in narrow "a removed form is refused, naming the file" "gcloud-read-narrow" logging read --limit=1
refused_in narrow "a removed group removes every form under it" "gcloud-read-narrow" compute disks list
run narrow logging logs list
if [ "$rc" -eq 0 ] && [ "$argv" = "$(printf '%s\n' logging logs list)" ]; then ok "a form the file does not name still runs (must remain allowed)"; else bad "a form the file does not name still runs (must remain allowed)"; fi
run narrow --check-narrow
if [ "$rc" -eq 0 ] && [ -z "$argv" ]; then ok "--check-narrow passes a valid file and runs nothing"; else bad "--check-narrow passes a valid file and runs nothing"; fi

root widen
printf '%s\n' 'secrets versions access' > "$TMP/widen/.skeleton/gcloud-read-narrow"
refused_in widen "a line naming no form (an attempt to add one) refuses every call" "secrets versions access" projects list
run widen --check-narrow
if [ "$rc" -ne 0 ] && grep -qF "secrets versions access" <<<"$out"; then ok "--check-narrow refuses it, naming the line"; else bad "--check-narrow refuses it, naming the line"; fi
root plus
printf '%s\n' '+compute instances delete' > "$TMP/plus/.skeleton/gcloud-read-narrow"
run plus --check-narrow
if [ "$rc" -ne 0 ] && grep -qF "+compute instances delete" <<<"$out"; then ok "a line that is not plain words is refused"; else bad "a line that is not plain words is refused"; fi
root link
printf '%s\n' 'compute' > "$TMP/link/real"; ln -s ../real "$TMP/link/.skeleton/gcloud-read-narrow"
refused_in link "a symlinked narrowing file refuses every call" "symlink" projects list
root unread
printf '%s\n' 'compute' > "$TMP/unread/.skeleton/gcloud-read-narrow"; chmod 000 "$TMP/unread/.skeleton/gcloud-read-narrow"
refused_in unread "an unreadable narrowing file refuses every call, never narrowing nothing" "cannot be read" compute disks list
chmod 644 "$TMP/unread/.skeleton/gcloud-read-narrow"
root none
run none --check-narrow
if [ "$rc" -eq 0 ]; then ok "no narrowing file: --check-narrow passes (must remain allowed)"; else bad "no narrowing file: --check-narrow passes (must remain allowed)"; fi

echo "gcloud-read: gcloud is resolved from PATH, never run when absent"
NOG="$TMP/no-gcloud-bin"; mkdir -p "$NOG"
for t in bash cat; do ln -s "$(command -v "$t")" "$NOG/$t"; done
: > "$TMP/argv"
out=$(PATH="$NOG" bash "$TMP/main/.claude/bin/gcloud-read" projects list 2>&1); rc=$?
argv=""
if [ "$rc" -ne 0 ] && grep -qF "gcloud not found" <<<"$out"; then ok "no gcloud on PATH: refused with the reason"; else bad "no gcloud on PATH: refused with the reason"; fi
run main
if [ "$rc" -ne 0 ] && [ -z "$argv" ]; then ok "no arguments: usage, gcloud not invoked"; else bad "no arguments: usage, gcloud not invoked"; fi

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
