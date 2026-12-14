#!/usr/bin/env bash
# Drive tf-apply against a stub `terraform`: no cloud, no state, no provider.
#
# The case that matters most is 'the bytes terraform received hash to the
# approved digest'. An earlier suite asserted only that the argv line began with
# `apply `, which was true of the source path, of a copy, and of an empty string
# — so a version that hashed one file and applied another passed all 67 of its
# cases. Every check below was confirmed by mutating the launcher and watching
# this suite fail; the list is in the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).
set -uo pipefail

RUNNER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/tf-apply"
for v in $(compgen -v); do case "$v" in TF_CLI_ARGS*|TOFU_CLI_ARGS*) unset "$v" ;; esac; done
PASS=0; FAIL=0
TMPROOT=$(mktemp -d); trap 'rm -rf "$TMPROOT"' EXIT
STUBDIR="$TMPROOT/bin"; mkdir -p "$STUBDIR"

cat >"$STUBDIR/terraform" <<'STUB'
#!/bin/bash
NAME=${0##*/}
printf '%s %s\n' "$NAME" "$*" >>"$STUB_ARGV"
if   command -v shasum    >/dev/null 2>&1; then H=(shasum -a 256)
elif command -v sha256sum >/dev/null 2>&1; then H=(sha256sum)
else H=(false); fi
case "${1:-}" in
    version) echo "$([ "$NAME" = tofu ] && echo OpenTofu || echo Terraform) v1.9.0"
             # Real terraform prints the version, then does a network
             # checkpoint, THEN writes the upgrade notice. The pause is what
             # makes the second write land after a `head -1` has already gone.
             if [ -n "${STUB_VERSION_LATE:-}" ]; then
                 sleep 0.3
                 echo "Your version of Terraform is out of date!"
             fi
             exit "${STUB_VERSION_RC:-0}" ;;
    show)    [ "${STUB_SHOW_RC:-0}" = 0 ] || exit "$STUB_SHOW_RC"
             echo "STUB PLAN DIFF for ${2:-}"; exit 0 ;;
    plan)    out=""; for a in "$@"; do case "$a" in -out=*) out="${a#-out=}" ;; esac; done
             # Writes BEFORE honouring STUB_PLAN_RC, which is the combination a
             # real -detailed-exitcode produces and the one that used to leave a
             # cleartext plan behind under a message saying it had not.
             [ -n "$out" ] && [ -z "${STUB_PLAN_NOWRITE:-}" ] && printf '%s' "${STUB_PLAN_BODY:-plan-A-bytes}" >"$out"
             [ "${STUB_PLAN_RC:-0}" = 0 ] || exit "$STUB_PLAN_RC"
             echo "stub plan written"; exit 0 ;;
    apply)   # The invariant the launcher exists for: digest what it was handed.
             if [ -n "${STUB_APPLIED:-}" ]; then
                 printf 'path=%s\n' "${2:-}" >"$STUB_APPLIED"
                 if [ -f "${2:-}" ]
                 then printf 'digest=%s\n' "$("${H[@]}" < "$2" | awk '{print $1}')" >>"$STUB_APPLIED"
                 else printf 'digest=NO-SUCH-FILE\n' >>"$STUB_APPLIED"; fi
             fi
             echo "stub apply of ${2:-}"; exit "${STUB_APPLY_RC:-0}" ;;
esac
exit 0
STUB
cp "$STUBDIR/terraform" "$STUBDIR/tofu"
chmod +x "$STUBDIR/terraform" "$STUBDIR/tofu"
PATH_STUB="$STUBDIR:$PATH"

run() {                                   # run <label> <0|nonzero> -- args...
    local label="$1" want="$2"; shift 2; [ "${1:-}" = "--" ] && shift
    STUB_ARGV="$TMPROOT/argv-$RANDOM"; : >"$STUB_ARGV"
    local out rc
    out=$(cd "$WORKDIR" && env \
            PATH="$PATH_STUB" TF_APPLY_DIR="$STATEDIR" STUB_ARGV="$STUB_ARGV" \
            STUB_PLAN_BODY="${STUB_PLAN_BODY:-plan-A-bytes}" \
            STUB_PLAN_RC="${STUB_PLAN_RC:-0}" STUB_APPLY_RC="${STUB_APPLY_RC:-0}" \
            STUB_SHOW_RC="${STUB_SHOW_RC:-0}" STUB_PLAN_NOWRITE="${STUB_PLAN_NOWRITE:-}" \
            ${INJECT+"$INJECT"} ${STUB_APPLIED+STUB_APPLIED="$STUB_APPLIED"} \
            bash "$RUNNER" "$@" 2>&1); rc=$?
    LAST_OUT="$out"
    local got=nonzero; [ "$rc" -eq 0 ] && got=0
    if [ "$got" != "$want" ]; then
        echo "  FAIL $label (want exit $want, got $rc)"; echo "       ${out:0:200}"
        FAIL=$((FAIL+1)); return 1
    fi
    echo "  ok   $label"; PASS=$((PASS+1))
}
check() { local l="$1"; shift; if "$@"; then echo "  ok   $l"; PASS=$((PASS+1));
          else echo "  FAIL $l"; FAIL=$((FAIL+1)); fi; }
said()  { case "$LAST_OUT" in *"$2"*) check "$1" true ;; *) check "$1" false ;; esac; }
unsaid(){ case "$LAST_OUT" in *"$2"*) check "$1" false ;; *) check "$1" true ;; esac; }

scenario() {
    WORKDIR="$TMPROOT/w-$1"; STATEDIR="$TMPROOT/s-$1"
    mkdir -p "$WORKDIR" && (cd "$WORKDIR" && git init -q 2>/dev/null)
    STUB_PLAN_BODY=plan-A-bytes; STUB_PLAN_RC=0; STUB_APPLY_RC=0; STUB_SHOW_RC=0
    STUB_PLAN_NOWRITE=
    unset STUB_APPLIED INJECT
}
digest_of_last() { sed -n '/.*sha256:\([0-9a-f]\{64\}\).*/{s//\1/p;q;}' <<<"$LAST_OUT"; }
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%OLp' "$1" 2>/dev/null; }

echo "tf-apply:"

scenario usage
run 'no mode shows usage'        nonzero
run 'an unknown mode shows usage' nonzero -- deploy
run 'run with no digest refuses'  nonzero -- run
run 'check reports the toolchain' 0 -- check

# --- check: a version notice written after head -1 has exited --------------
# terraform prints the version, does a network checkpoint, then writes "out of
# date". By then `head -1` has closed the pipe, so that late write kills
# terraform with SIGPIPE (141) and `set -o pipefail` turns it into a die --
# `make doctor` then reports terraform missing on a machine where it works.
# Non-deterministic in the wild: it fires only when the checkpoint actually
# emits. The stub wrote one line and exited, which is why this never showed.
scenario checklate
INJECT="STUB_VERSION_LATE=1"
run 'check survives a version notice written after head -1 exits' 0 -- check
said 'and still reports the hasher' 'hasher:'
said 'and reports the version it found' 'Terraform v1.9.0'
unsaid 'and prints the first line only, not the late notice' 'out of date'

# The other half, and the one that bites. This change moved the detection of a
# broken terraform from pipefail-on-a-pipeline to the exit status of a command
# substitution. Nothing asserted the new mechanism, so dropping the `|| die`
# passed the whole suite: `check` then exits 0 regardless, printing whatever the
# broken terraform managed to write first — this stub still emits its version
# line, a real one emits nothing — and `make doctor` calls the toolchain present
# on a machine where terraform is broken. The inverse of the defect this change
# fixes, and as silent.
scenario checkrc
INJECT="STUB_VERSION_RC=3"
run 'check refuses when terraform version fails' nonzero -- check
said 'saying why' 'terraform version failed'

# --- plan: a readable diff, and a digest that names it --------------------
scenario plan
run 'plan shows the diff and succeeds' 0 -- plan
said 'and prints the diff itself, not just a filename' 'STUB PLAN DIFF'
D=$(digest_of_last)
check 'and a 64-character digest' [ ${#D} = 64 ]
said 'and the exact run command, digest included' "tf-apply run sha256:$D"
P=$(find "$STATEDIR/plans" -name "$D.tfplan" -print -quit)
check 'the plan is named by its digest, so run needs no receipt' [ -f "$P" ]
check 'it is not group- or world-readable' [ "$(mode_of "$P")" = 600 ]
case "$P" in "$WORKDIR"/*) check 'and it is outside the checkout' false ;;
             *)            check 'and it is outside the checkout' true ;; esac

# --- run: the bytes, and only once ----------------------------------------
STUB_APPLIED="$TMPROOT/applied"; : >"$STUB_APPLIED"
run 'run applies' 0 -- run "sha256:$D"
check 'and the bytes terraform received hash to the approved digest' \
    grep -q "^digest=$D$" "$STUB_APPLIED"
# The launcher resolves its state dir, so compare the resolved form — /var and
# /private/var are the same directory and never match as strings.
RSTATE=$(cd "$STATEDIR" && pwd -P)
check 'and it was handed the run copy, never the plans path' \
    grep -qE "^path=$RSTATE/run\.[A-Za-z0-9]+/plan\.tfplan$" "$STUB_APPLIED"
check 'the plan is gone afterwards, so nothing cleartext outlives the apply' [ ! -f "$P" ]
unset STUB_APPLIED
check 'and no run directory survives, so nothing cleartext is left behind' \
    [ -z "$(find "$STATEDIR" -maxdepth 1 -name 'run.*' 2>/dev/null)" ]
run 'the same digest a second time refuses' nonzero -- run "sha256:$D"
said 'because the move that applied it also claimed it' 'already been applied'

# The dialog shows every token of the command; run used to read only the first
# and apply anyway, so the string approved and the string obeyed could differ.
scenario extraargv
run 'plan' 0 -- plan
D=$(digest_of_last)
run 'a digest with anything after it refuses' nonzero -- run "sha256:$D" -target=module.x
said 'rather than silently honouring the digest alone' 'exactly one argument'
check 'and the plan is still there, so the refusal cost nothing' \
    [ -n "$(find "$STATEDIR/plans" -name "$D.tfplan" 2>/dev/null)" ]

# --- the refusals ----------------------------------------------------------
scenario swap
run 'plan' 0 -- plan
D=$(digest_of_last)
printf '%s' 'plan-B-bytes' >"$(find "$STATEDIR/plans" -name "$D.tfplan" -print -quit)"
run 'a rewritten plan file refuses' nonzero -- run "sha256:$D"
said 'naming the digest it now has' 'no longer hashes'

scenario unknown
run 'a digest nothing planned refuses' nonzero -- \
    run sha256:0000000000000000000000000000000000000000000000000000000000000000
scenario malformed
run 'a non-hex digest refuses' nonzero -- run notadigest
run 'a short digest refuses' nonzero -- run sha256:000000000000000000000000000000000000000000000000000000000000000
said 'for its length, not for being missing' '64-character'

for v in TF_CLI_ARGS TF_CLI_ARGS_plan TF_CLI_ARGS_apply; do
    scenario "inj$v"; INJECT="$v=-refresh=false"
    run "$v is refused, by prefix rather than by a list" nonzero -- plan
done

for dash in - --; do
    scenario "out$dash"
    C="$WORKDIR/caller.tfplan"
    run "a caller-supplied ${dash}out refuses" nonzero -- plan "${dash}out=$C"
    check "and writes no cleartext plan at the caller's path (${dash}out)" [ ! -f "$C" ]
    scenario "dx$dash"
    run "${dash}detailed-exitcode refuses" nonzero -- plan "${dash}detailed-exitcode"
done

# A plan that exits 0 having written nothing: without the -s check the launcher
# would digest an empty file and hand out an authorisation for no changes at all.
scenario nowrite
STUB_PLAN_NOWRITE=1
run 'a plan that exits 0 writing nothing refuses' nonzero -- plan
said 'saying so' 'wrote no plan'

# 64 characters and not hex: the length check cannot catch this one, so without
# the charset check the digest would reach a filesystem path.
scenario nonhex
run 'a 64-character non-hex digest refuses' nonzero -- \
    run sha256:zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz
said 'as not being a digest at all' 'not a plan digest'

# The blocking half of the 🔴: Terraform state is directory-scoped, so a plan
# read in terraform/ and applied from the repo root landed in the wrong state
# file at exit 0. Both halves are asserted — refused from elsewhere, and still
# applied from where it was planned — with TF_APPLY_DIR deliberately shared, the
# case a store keyed only on the directory name would have missed.
scenario crossdir
mkdir -p "$WORKDIR/tf"
TOP="$WORKDIR"
WORKDIR="$TOP/tf"
run 'plan in a nested terraform root' 0 -- plan
D=$(digest_of_last)
WORKDIR="$TOP"
run 'and running it from the repo root refuses' nonzero -- run "sha256:$D"
said 'saying it was never planned there' 'never planned here'
WORKDIR="$TOP/tf"
STUB_APPLIED="$TMPROOT/applied-cross"; : >"$STUB_APPLIED"
run 'while the same digest still applies where it was planned' 0 -- run "sha256:$D"
check 'with the approved bytes' grep -q "^digest=$D$" "$STUB_APPLIED"
unset STUB_APPLIED

# The scan sits before the mode split, so it covers run as well — and nothing
# asserted that, which would have licensed moving it into the plan branch.
scenario injrun
run 'plan' 0 -- plan
D=$(digest_of_last)
INJECT="TF_CLI_ARGS_apply=-lock=false"
run 'an injected flag is refused on the run path too' nonzero -- run "sha256:$D"

scenario intree
STATEDIR="$WORKDIR/inside"
mkdir -p "$WORKDIR/umask-ref"
run 'a TF_APPLY_DIR inside the checkout refuses' nonzero -- plan
said 'naming why' 'outside this checkout'
check 'and never chmods the in-tree path, because containment is checked first' \
    [ "$(mode_of "$WORKDIR/inside")" = "$(mode_of "$WORKDIR/umask-ref")" ]
scenario nogit
rm -rf "$WORKDIR/.git"
run 'outside a git repository it refuses' nonzero -- plan
said 'for that reason, not another' 'not inside a git repository'

scenario shownodiff
STUB_SHOW_RC=1
run 'a failed terraform show refuses rather than printing a digest' nonzero -- plan
said 'saying nothing was authorised' 'Nothing was authorised'
check 'and leaves no plan' [ -z "$(find "$STATEDIR/plans" -name '*.tfplan' 2>/dev/null)" ]

scenario writethenfail
STUB_PLAN_RC=2
run 'a plan that writes and then fails refuses' nonzero -- plan
check 'and deletes what it wrote, whatever its message said' \
    [ -z "$(find "$STATEDIR/plans" -type f 2>/dev/null)" ]

scenario applyfail
run 'plan' 0 -- plan
D=$(digest_of_last)
STUB_APPLY_RC=2
run 'a failed terraform apply exits non-zero' nonzero -- run "sha256:$D"
check 'and the plan is gone anyway, because it holds plaintext values' \
    [ -z "$(find "$STATEDIR/plans" -name "$D.tfplan" 2>/dev/null)" ]

# --- no hasher: a refusal, never a degraded run ---------------------------
# The previous version of this case put no `bash` on the restricted PATH, so
# `env` exited 127 before the launcher ran and both assertions passed with the
# check deleted. Everything the script needs is linked in except the hashers.
scenario nohasher
NH="$TMPROOT/nh"; mkdir -p "$NH"
ln -sf "$STUBDIR/terraform" "$NH/terraform"
for t in bash awk sed date id mkdir mktemp rm ls cp mv git dirname head stat chmod; do
    src=$(command -v "$t" 2>/dev/null) && ln -sf "$src" "$NH/$t"
done
out=$(cd "$WORKDIR" && env -i PATH="$NH" TF_APPLY_DIR="$STATEDIR" HOME="$HOME" \
        STUB_ARGV="$TMPROOT/argv-nh" "$NH/bash" "$RUNNER" plan 2>&1); rc=$?
check 'plan refuses with no sha256 tool on PATH' [ "$rc" -ne 0 ]
case "$out" in *"sha256:"[0-9a-f]*) check 'and never prints a digest' false ;;
               *)                   check 'and never prints a digest' true ;; esac
case "$out" in *shasum*) check 'and says which tools it looked for' true ;;
               *)        check 'and says which tools it looked for' false ;; esac

# --- the reaper, which had no test at all --------------------------------
# -mtime +1 matched only beyond two whole days, so a 24-48h plan survived a
# guarantee written as one day. Bracketed here rather than asserted loosely.
# The reaper's `find -mmin` measures real elapsed seconds against the epoch,
# so the fixtures are aged the same way: `now - N*3600`, never "N hours ago" on
# the wall clock. A wall-clock age, formatted without its zone, lands in the
# repeated hour the morning after a DST fall-back, and `touch -t` then picks
# the later reading: the 23-hour fixture became 24 real hours and was reaped.
# `touch -t` reads LOCAL time, and a first version fed it `date -u`, which on a
# UTC+2 box aged the fixture 49h instead of 47 and stopped it distinguishing
# the two predicates at all. So the stamp is formatted and read under one zone,
# UTC, which has no repeated hour. BSD `date -r` takes an epoch where GNU's
# takes a file, hence the probe.
HOUR_S=3600
if date --version >/dev/null 2>&1; then
    stamp_of() { TZ=UTC0 date -d "@$1" +%Y%m%d%H%M.%S; }
else
    stamp_of() { TZ=UTC0 date -r "$1" +%Y%m%d%H%M.%S; }
fi
age_to() { TZ=UTC0 touch -t "$(stamp_of $(( $3 - $2 * HOUR_S )))" "$1"; }  # age_to <file> <hours> <now-epoch>
mtime_of() { stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1" 2>/dev/null; }

# A zone the machine cannot resolve (no tzdata) silently behaves as UTC, so
# its reaper case would pass while testing nothing: it fails instead, by name.
zone_resolves() { local abbr; abbr=$(TZ="$1" date +%Z); [ "$abbr" != UTC ] && [ "$abbr" != GMT ]; }

ORIG_TZ_SET=${TZ+set}; ORIG_TZ=${TZ-}
for zone in UTC Europe/Paris America/New_York; do
    scenario "reap-${zone//\//-}"
    [ "$zone" = UTC ] || check "TZ=$zone resolves on this machine, so its case is not UTC in disguise" \
        zone_resolves "$zone"
    export TZ="$zone"
    run "plan, under TZ=$zone" 0 -- plan
    D=$(digest_of_last)
    P=$(find "$STATEDIR/plans" -name "$D.tfplan" -print -quit)
    PD=$(dirname "$P")
    NOW=$(date +%s)
    cp "$P" "$PD/h23.tfplan"; age_to "$PD/h23.tfplan" 23 "$NOW"
    cp "$P" "$PD/h25.tfplan"; age_to "$PD/h25.tfplan" 25 "$NOW"
    run "a second plan reaps what aged past a day, under TZ=$zone" 0 -- plan
    # 25h is the case that separates the predicates: -mmin +1440 reaps it, and
    # -mtime +1 keeps it because it only matches beyond two whole days.
    check "the 25-hour plan is gone, which -mtime +1 would have kept (TZ=$zone)" \
        [ ! -f "$PD/h25.tfplan" ]
    check "and the 23-hour one survives, so the reaper is not simply deleting everything (TZ=$zone)" \
        [ -f "$PD/h23.tfplan" ]
done
if [ -n "$ORIG_TZ_SET" ]; then export TZ="$ORIG_TZ"; else unset TZ; fi

# The helper's own arithmetic, at a pinned `now`: the mtime it sets is exactly
# pinned - N*3600. It formats and reads under TZ=UTC0, so this is
# zone-independent by construction and no zone is set here; the zone-sensitive
# proof is the real-reaper loop above together with the reaper's contract
# (`find -mmin`, elapsed seconds). The instants are the DST-adjacent ones where
# the old wall-clock helper put the 23-hour fixture in the repeated hour: Paris
# 2026-10-26 01:08 CET (where this first failed) and New York 2026-11-02
# 00:30 EST.
F="$TMPROOT/dst-age"; : >"$F"
for pinned in 1792973280 1793597400; do
    for h in 23 25; do
        age_to "$F" "$h" "$pinned"
        check "the helper sets a ${h}-hour fixture's mtime to exactly ${h}*3600s before a pinned now ($pinned)" \
            [ "$(( pinned - $(mtime_of "$F") ))" -eq "$(( h * HOUR_S ))" ]
    done
done

# --- the default state dir: TF_APPLY_DIR is set on every other invocation,
# so the branch every real user takes was never executed. Mutating that default
# to something that dies for everyone left the suite green.
scenario defaultdir
DEF="$TMPROOT/deftmp"; mkdir -p "$DEF"
out=$(cd "$WORKDIR" && env PATH="$PATH_STUB" TMPDIR="$DEF" STUB_ARGV="$TMPROOT/argv-def" \
        STUB_PLAN_BODY=plan-A-bytes bash "$RUNNER" plan 2>&1); rc=$?
check 'plan works with TF_APPLY_DIR unset' [ "$rc" -eq 0 ]
check 'and the default store is under TMPDIR, outside any checkout' \
    [ -n "$(find "$DEF" -name '*.tfplan' 2>/dev/null)" ]
check 'and nothing landed in the working tree' \
    [ -z "$(find "$WORKDIR" -name '*.tfplan' 2>/dev/null)" ]
# A relative `.claude/bin/tf-apply` does not resolve from the nested terraform/
# root this repo requires, so the printed command must be absolute.
if grep -qE '^ +/.+ run sha256:[0-9a-f]{64}$' <<<"$out"; then
    check 'the printed run command is absolute, so it resolves from a nested root' true
else
    check 'the printed run command is absolute, so it resolves from a nested root' false
fi

# --- the exact-root arm of the containment refusal ------------------------
scenario introot
STATEDIR="$WORKDIR"
run 'TF_APPLY_DIR equal to the checkout root refuses' nonzero -- plan
said 'naming containment' 'outside this checkout'

# --- the store's mode, and that it is set only after containment ----------
scenario mode
run 'plan' 0 -- plan
check 'the state dir it created is not group- or world-readable' \
    [ "$(mode_of "$STATEDIR")" = 700 ]

# --- the state-redirecting flags: the third instance of the flag class ----
for f in -state --state -state-out --state-out -backup --backup; do
    scenario "st${f}"
    run "$f is refused, because run cannot carry it to the apply" nonzero -- plan "$f=x"
    said 'saying why' 'redirects where state is written'
done

# --- the binary: .skeleton/project.json picks terraform or tofu -------------
project_json() { mkdir -p "$WORKDIR/.skeleton"; printf '{"version": 3, "toolchain": {"profiles": {"base": []}}, "overrides": %s}\n' "$1" >"$WORKDIR/.skeleton/project.json"; }
tf_calls() { grep -c '^terraform ' "$STUB_ARGV" 2>/dev/null; }
tofu_calls() { grep -c '^tofu ' "$STUB_ARGV" 2>/dev/null; }
plan_store() { find "$STATEDIR/plans" -name "$1.tfplan" -print -quit; }
READER="$(dirname "$RUNNER")/../../.skeleton/render_overrides.py"
ZERO64=0000000000000000000000000000000000000000000000000000000000000000

scenario tofu
project_json '{"terraform_binary": "tofu"}'
run 'plan under tofu succeeds' 0 -- plan
said 'and shows the diff tofu made' 'STUB PLAN DIFF'
check 'tofu ran plan -out' grep -q '^tofu plan -out=' "$STUB_ARGV"
check 'and tofu show' grep -q '^tofu show ' "$STUB_ARGV"
check 'and terraform was never called' [ "$(tf_calls)" = 0 ]
D=$(digest_of_last)
STUB_APPLIED="$TMPROOT/applied-tofu"; : >"$STUB_APPLIED"
run 'run under tofu applies' 0 -- run "sha256:$D"
check 'with tofu apply' grep -q '^tofu apply ' "$STUB_ARGV"
check 'on bytes that hash to the approved digest' grep -q "^digest=$D$" "$STUB_APPLIED"
check 'and terraform was never called by the apply' [ "$(tf_calls)" = 0 ]
unset STUB_APPLIED
run 'check under tofu' 0 -- check
said 'prints the binary' 'binary: tofu'
said 'and the tofu version' 'OpenTofu v1.9.0'

scenario switch
run 'plan under terraform (no project.json)' 0 -- plan
D=$(digest_of_last)
P=$(plan_store "$D")
project_json '{"terraform_binary": "tofu"}'
run 'run after switching to tofu refuses' nonzero -- run "sha256:$D"
said 'naming the binary' 'tofu'
check 'and the plan is still in the terraform store' [ -f "$P" ]
[ "${P%/*}" != "${P%/terraform/*}/terraform" ] && check 'which is the per-binary store' false || check 'which is the per-binary store' true
check 'and tofu was never called' [ "$(tofu_calls)" = 0 ]
project_json '{"terraform_binary": "terraform"}'
run 'run after switching back applies (must remain allowed)' 0 -- run "sha256:$D"

scenario defaultbin
run 'check without project.json' 0 -- check
said 'prints binary: terraform' 'binary: terraform'
project_json '{}'
run 'an empty overrides block keeps terraform' 0 -- check
said 'prints binary: terraform' 'binary: terraform'

for mode in plan run check; do
    scenario "badbin-$mode"
    project_json '{"terraform_binary": "opentofu"}'
    if [ "$mode" = run ]; then run "an invalid terraform_binary refuses run" nonzero -- run "sha256:$ZERO64"
    else run "an invalid terraform_binary refuses $mode" nonzero -- "$mode"; fi
    said 'naming the key' 'overrides.terraform_binary'
    check 'and no stub was called' [ -z "$(cat "$STUB_ARGV")" ]
done

# The reader beside the script: a copy of tf-apply with none is refused where a
# project.json exists, and runs terraform where there is none (D41).
scenario noreader
COPY="$TMPROOT/copy/.claude/bin"; mkdir -p "$COPY"; cp "$RUNNER" "$COPY/tf-apply"
RUNNER_SAVED="$RUNNER"; RUNNER="$COPY/tf-apply"
project_json '{}'
run 'no reader beside the script, with a project.json, refuses' nonzero -- check
said 'naming the reader' 'render_overrides.py'
rm -rf "$WORKDIR/.skeleton"
run 'no reader and no project.json runs terraform' 0 -- check
said 'as terraform' 'binary: terraform'
RUNNER="$RUNNER_SAVED"
mkdir -p "$WORKDIR/.skeleton"; ln -s "$WORKDIR/.skeleton/nowhere.json" "$WORKDIR/.skeleton/project.json"
run 'a dangling project.json link is read, not taken for absent: refused' nonzero -- check
unlink "$WORKDIR/.skeleton/project.json"; mkdir "$WORKDIR/.skeleton/project.json"
run 'a directory at project.json is refused, not taken for absent' nonzero -- check
rmdir "$WORKDIR/.skeleton/project.json" "$WORKDIR/.skeleton"
run 'nothing at project.json still runs terraform (must remain allowed)' 0 -- check
said 'as terraform' 'binary: terraform'
RUNNER="$COPY/tf-apply"
RUNNER="$RUNNER_SAVED"

scenario notofu
project_json '{"terraform_binary": "tofu"}'
NOTOFU="$TMPROOT/notofu"; mkdir -p "$NOTOFU"; cp "$STUBDIR/terraform" "$NOTOFU/terraform"
PATH_SAVED="$PATH_STUB"
SANE=$(printf '%s' "$PATH" | tr ':' '\n' | while read -r d; do [ -x "$d/tofu" ] || printf '%s:' "$d"; done)
PATH_STUB="$NOTOFU:${SANE%:}"
run 'tofu picked but not on PATH refuses' nonzero -- plan
said 'naming it' 'tofu'
check 'and nothing ran' [ -z "$(cat "$STUB_ARGV")" ]
PATH_STUB="$PATH_SAVED"

for v in TOFU_CLI_ARGS TOFU_CLI_ARGS_plan TOFU_CLI_ARGS_apply; do
    scenario "inj$v"; project_json '{"terraform_binary": "tofu"}'; INJECT="$v=-refresh=false"
    run "$v is refused under tofu" nonzero -- plan
    said 'naming it' "$v"
    run "$v is refused on run too" nonzero -- run "sha256:$ZERO64"
done

# Plans of both binaries are reaped, and so is a plan in the old layout.
scenario reapboth
run 'plan under terraform' 0 -- plan
D=$(digest_of_last); P=$(plan_store "$D"); RK=$(dirname "$(dirname "$P")")
mkdir -p "$RK/tofu"; cp "$P" "$RK/tofu/old.tfplan"; cp "$P" "$RK/legacy.tfplan"
NOW=$(date +%s)
age_to "$RK/tofu/old.tfplan" 25 "$NOW"; age_to "$RK/legacy.tfplan" 25 "$NOW"
run 'another plan reaps' 0 -- plan
check 'an expired tofu-store plan is reaped' [ ! -f "$RK/tofu/old.tfplan" ]
check 'and an old-layout plan too' [ ! -f "$RK/legacy.tfplan" ]
check 'and the fresh terraform plan survives' [ -f "$P" ]

# The reader's keys, and the allowlist each binary needs.
KEYLINE=$(python3 -I "$READER" --keys | grep '^terraform_binary')
check 'render_overrides --keys lists terraform_binary, tab-separated' \
    [ "$KEYLINE" = "$(printf 'terraform_binary\tterraform\tterraform,tofu\t-')" ]
SETTINGS="$(dirname "$RUNNER")/../../.skeleton/required-settings.json"
for b in $(python3 -I "$READER" --keys | awk -F'\t' '$1=="terraform_binary"{print $3}' | tr ',' ' '); do
    for suffix in 'plan:*' 'validate:*' 'fmt:*' 'init -backend=false' 'output:*' 'show:*'; do
        check "the terraform module allows $b $suffix" \
            python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if sys.argv[2] in d["modules"]["terraform"]["permissions"]["allow"] else 1)' "$SETTINGS" "Bash($b $suffix)"
    done
done

# --- usage names every mode it accepts ------------------------------------
scenario usagecontent
run 'no mode shows usage' nonzero
for m in plan run check; do said "usage names $m" "$m"; done

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
