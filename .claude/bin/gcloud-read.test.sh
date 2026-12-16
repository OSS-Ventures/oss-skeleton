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
# What gcloud would read from its environment: every CLOUDSDK_* variable, and HOME.
env | grep -E '^(CLOUDSDK_|HOME=)' | sort > "$STUB_ENV"
echo "stub gcloud ran"
STUB
chmod +x "$STUBDIR/gcloud"

# run <root> <args...>: status in $rc, output in $out, the stub's argv log in $argv,
# its CLOUDSDK_* and HOME environment in $genv. INHERIT: `NAME=value` words the
# caller's shell already holds when it runs the wrapper.
INHERIT=()
run() {
    local name=$1; shift
    STUB_ARGV="$TMP/argv"; : > "$STUB_ARGV"; STUB_ENV="$TMP/env"; : > "$STUB_ENV"
    out=$(cd "$TMP" && env PATH="$STUBDIR:$PATH" STUB_ARGV="$STUB_ARGV" STUB_ENV="$STUB_ENV" \
            ${INHERIT[@]+"${INHERIT[@]}"} bash "$TMP/$name/.claude/bin/gcloud-read" "$@" 2>&1); rc=$?
    argv=$(cat "$STUB_ARGV"); genv=$(cat "$STUB_ENV")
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

# allowed_plain <label> <args...>: exit 0, and gcloud received <args...> followed by
# the one --format the wrapper pins for a form whose full resource leaks: a table of
# names and states, never a field that holds env values, substitutions or headers.
allowed_plain() {
    local label=$1; shift
    run main "$@"
    local head last
    head=$(sed '$d' <<<"$argv"); last=$(sed -n '$p' <<<"$argv")
    if [ "$rc" -eq 0 ] && [ "$head" = "$(printf '%s\n' "$@")" ] && [[ $last == --format=table\(* ]] \
        && ! grep -iE 'env|substitution|annotation|spec|header|metadata\.items|masterauth|httptarget|protopayload' <<<"${last#--format=}" >/dev/null
    then ok "$label"; else bad "$label"; fi
}

echo "gcloud-read: allowed shapes reach gcloud with exactly their argv"
allowed_plain "logging read with a filter and options, under its pinned projection" logging read 'severity>=ERROR AND resource.type="cloud_run_revision"' --freshness=1d --limit=50
allowed_plain "logging read, options spelled --opt value" logging read --freshness 2h --limit 10 --order desc --project my-proj
allowed_plain "logging read keeps --filter, unlike the other pinned forms (must remain allowed)" logging read '--filter=severity>=WARNING'
allowed_plain "a list whose full resource leaks: the wrapper pins a projection" run services list --region=europe-west1 --project=my-proj
allowed "a describe with a resource id" sql instances describe main-db --project=my-proj
allowed "a list with a positional path" artifacts docker images list europe-west1-docker.pkg.dev/my-proj/repo --limit=5
allowed "a list with a filter and a format" compute firewall-rules list '--filter=network:default' '--format=table(name, sourceRanges.list())'
allowed "a list with --zone" compute disks list --zone=europe-west1-b
allowed "a projects describe" projects describe my-proj
allowed "a describe with a resource id and --project" pubsub subscriptions describe sub-1 --project=my-proj
allowed "storage objects list with a gs:// path" storage objects list gs://bucket/prefix/
allowed_plain "run revisions list under its pinned projection (must remain allowed)" run revisions list --region=europe-west1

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

echo "gcloud-read: a plain form's hidden fields stay hidden from --filter and from the format configuration"
refused "--filter on a plain form is an oracle over the hidden fields" "--filter" run services list '--filter=spec.template.spec.containers[0].env.value:abc*'
refused "  …on scheduler jobs list too" "--filter" scheduler jobs list --filter=name:x
refused "  …and on compute instances list" "--filter" compute instances list --filter=name:x
INHERIT=(CLOUDSDK_CORE_FORMAT=json)
allowed_plain "an inherited CLOUDSDK_CORE_FORMAT cannot replace the pinned projection" run services list
if ! grep '^CLOUDSDK_CORE_FORMAT=' <<<"$genv" >/dev/null; then ok "  …and gcloud never sees it"; else bad "  …and gcloud never sees it"; fi
INHERIT=()
allowed_plain "builds list runs under its projection" builds list --limit=5
allowed_plain "builds triggers list runs under its projection" builds triggers list
refused "builds list cannot print step env" "environment" builds list '--format=value(steps.env)'
refused "builds triggers list cannot print substitutions" "environment" builds triggers list '--format=json(substitutions)'
refused "builds describe prints step env and substitutions" "substitution" builds describe 1234-abcd
refused "builds triggers describe prints substitutions" "substitution" builds triggers describe trig
refused "tasks queues describe prints the headers it sends" "headers" tasks queues describe q --location=europe-west1
allowed_plain "tasks queues list runs under its projection" tasks queues list --location=europe-west1

echo "gcloud-read: a CLOUDSDK_* variable that picks identity, configuration or the route refuses; an output one is unset"
# refused_env <VAR=value>: the call refuses, gcloud is never reached, the message names
# the variable and never prints its value.
refused_env() {
    INHERIT=("$1")
    run main projects describe my-proj
    INHERIT=()
    local var=${1%%=*} value=${1#*=}
    if [ "$rc" -eq 2 ] && [ -z "$argv" ] && grep -qF "$var" <<<"$out" && ! grep -qF "$value" <<<"$out" \
        && grep -qF "raw gcloud" <<<"$out"
    then ok "$var set: refused, naming it without its value"; else bad "$var set: refused, naming it without its value"; fi
}
refused_env CLOUDSDK_ACTIVE_CONFIG_NAME=prod-config-xyz
refused_env CLOUDSDK_CONFIG=/nonexistent/cfg-xyz
refused_env CLOUDSDK_CORE_ACCOUNT=someone-xyz@example.com
refused_env CLOUDSDK_AUTH_IMPERSONATE_SERVICE_ACCOUNT=sa-xyz@p.iam.gserviceaccount.com
refused_env CLOUDSDK_AUTH_ACCESS_TOKEN_FILE=/nonexistent/t-xyz
refused_env CLOUDSDK_PROXY_ADDRESS=proxy-xyz.example
refused_env CLOUDSDK_API_ENDPOINT_OVERRIDES_RUN=https://endpoint-xyz.example/
refused_env CLOUDSDK_SOMETHING_UNKNOWN=value-xyz
INHERIT=(CLOUDSDK_CORE_FORMAT=json CLOUDSDK_CORE_LOG_HTTP=true CLOUDSDK_CORE_VERBOSITY=debug
         CLOUDSDK_CORE_PROJECT=my-proj HOME=/home/someone)
allowed "output variables alone: the call runs (must remain allowed)" projects describe my-proj
INHERIT=()
if [ "$genv" = "$(printf '%s\n' CLOUDSDK_CORE_PROJECT=my-proj HOME=/home/someone)" ]; then
    ok "  …with the format, HTTP logging and verbosity unset, and the project and HOME kept"
else bad "  …with the format, HTTP logging and verbosity unset, and the project and HOME kept [env: $(tr '\n' ' ' <<<"$genv")]"; fi

echo "gcloud-read: logging read refuses audit logs, which carry request bodies"
refused "a positional filter on protoPayload" "audit" logging read 'protoPayload.methodName="ReplaceService"'
refused "  …in any case" "audit" logging read 'PROTOPAYLOAD.serviceName="run.googleapis.com"'
refused "a filter naming the audit log" "audit" logging read 'logName:"cloudaudit.googleapis.com"'
refused "  …through --filter, naming why" "audit logs carry request bodies" logging read '--filter=logName:"projects/p/logs/cloudaudit.googleapis.com"'
refused "logging read refuses --format: the pinned projection leaves out protoPayload" "pinned projection" logging read '--format=value(protoPayload.request)'
refused "  …in the space spelling too" "pinned projection" logging read --format json
allowed_plain "a filter that selects audit logs without naming them still runs, but under the projection" logging read 'logName:"activity"'
allowed_plain "no filter at all runs under the projection" logging read --limit=5
allowed_plain "application logs stay readable (must remain allowed)" logging read 'resource.type="cloud_run_revision" AND severity>=ERROR AND textPayload:"timeout" AND jsonPayload.code=500 AND labels.env="prod"'

echo "gcloud-read: firestore databases describe takes no positional, and --database"
allowed "firestore databases describe with no positional" firestore databases describe --project=my-proj
allowed "  …with --database=(default)" firestore databases describe '--database=(default)'
allowed "  …with a named database, space spelling" firestore databases describe --database named-db
refused "  …with a positional" "no positional" firestore databases describe mydb
refused "--database on another form" "not in the allowed set" sql instances describe main-db --database=x
refused "a malformed --database" "--database" firestore databases describe '--database=Bad_Name'
refused "beta" "pre-release" beta compute instances list

echo "gcloud-read: the sql forms that need an instance take --instance, and only they do"
allowed "sql databases list with --instance=" sql databases list --instance=x --project p
allowed "sql operations list with --instance, space spelling" sql operations list --instance x --limit 5
allowed "sql backups list with --instance" sql backups list --instance=main-db
allowed "sql databases list without --instance still reaches gcloud, which then refuses it (must remain allowed)" sql databases list --project=my-proj
refused "--instance on projects list" "not in the allowed set" projects list --instance=x
refused "--instance on a pinned form" "not in the allowed set" run services list --instance=x
refused "--instance on sql instances list" "not in the allowed set" sql instances list --instance x
refused "--instance on sql operations describe" "not in the allowed set" sql operations describe op-1 --instance=x
refused "an --instance value starting with -" "starts with -" sql databases list --instance=-x
refused "  …in the space spelling" "starts with -" sql databases list --instance -x
refused "an empty --instance" "needs a value" sql databases list --instance=
refused "--instance given twice" "twice" sql operations list --instance=a --instance=b
refused "an upper-case --instance" "--instance" sql databases list --instance=Main
refused "an --instance not starting with a letter" "--instance" sql databases list --instance=1db

echo "gcloud-read: container node-pools list takes --cluster, under its pinned projection"
allowed_plain "node-pools list with --cluster and a location" container node-pools list --cluster=prod-1 --region=europe-west1
allowed_plain "  …space spelling" container node-pools list --cluster prod-1 --zone europe-west1-b
refused "--cluster on container clusters list" "not in the allowed set" container clusters list --cluster=prod-1
refused "--cluster on node-pools describe, which stays refused" "node metadata" container node-pools describe p --cluster=prod-1
refused "an --cluster value starting with -" "starts with -" container node-pools list --cluster=-x
refused "an upper-case --cluster" "--cluster" container node-pools list --cluster=Prod
refused "--cluster given twice" "twice" container node-pools list --cluster=a --cluster=b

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
if [ -r "$TMP/unread/.skeleton/gcloud-read-narrow" ]; then
    # Root reads a mode-000 file, so the read never fails here: the file narrows instead, and the call is still refused.
    refused_in unread "an unreadable narrowing file is still refused where chmod cannot bite (running as root: refused by the narrowing)" "is removed by" compute disks list
else
    refused_in unread "an unreadable narrowing file refuses every call, never narrowing nothing" "cannot be read" compute disks list
fi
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
