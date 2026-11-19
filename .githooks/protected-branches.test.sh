#!/bin/bash
# Self-check for the protected-branch Git hooks.
# Run: bash .githooks/protected-branches.test.sh

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
GUARD="$ROOT/.githooks/protected-branches"
PRE_PUSH="$ROOT/.githooks/pre-push"
TMP_ROOT=$(mktemp -d)
trap 'rm -rf "$TMP_ROOT"' EXIT

pass=0
fail=0

check() {
    local expected=$1 label=$2
    shift 2
    "$@" >/dev/null 2>&1
    local actual=$?
    if [ "$actual" = "$expected" ]; then
        echo "  ok   $label"
        pass=$((pass + 1))
    else
        echo "  FAIL $label (expected exit $expected, got $actual)"
        fail=$((fail + 1))
    fi
}

check_stdin() {
    local expected=$1 label=$2 input=$3
    shift 3
    echo "$input" | "$@" >/dev/null 2>&1
    local actual=$?
    if [ "$actual" = "$expected" ]; then
        echo "  ok   $label"
        pass=$((pass + 1))
    else
        echo "  FAIL $label (expected exit $expected, got $actual)"
        fail=$((fail + 1))
    fi
}

echo "executable bit (every skeleton hook in .githooks/):"
# Git silently skips a hook it cannot execute, so a mode lost in a copy, a move
# or a checkout with core.fileMode=false is invisible: no error, no guard. Three
# of these are called by Git alone, never by this suite, so nothing else here
# would notice. The *.test.sh suites are run through `bash`, not by Git, and are
# not hooks. Whether Git is pointed at this directory at all (core.hooksPath)
# is `make doctor`'s question, not this suite's: `make harness` runs this on a
# fresh clone and in CI, where nothing has wired it yet.
#
# hook_scope <root>: all (the skeleton), owned (a project with a .skeleton/lock),
# none (a project with no lock: owned-files refuses, since nothing tells the skeleton's
# hooks from the project's own, so the x-bit check is skipped until the first sync
# writes the lock).
hook_scope() {
    if bash "$ROOT/.github/scripts/is-skeleton" "$1"; then echo all
    elif [ -f "$1/.skeleton/lock" ]; then echo owned
    else echo none; fi
}
# skeleton_hooks <root>: the skeleton's own hook files in <root>/.githooks/, one
# name per line — never a suite, never a project's pre-commit.local (run-local
# refuses a non-executable one aloud, below), and under a lock only the files it
# names: any other file there is the project's own business. An owned-files
# failure prints a name no file has, so it reads as a missing x bit.
skeleton_hooks() {
    local h owned="" narrow=""
    if [ "$(hook_scope "$1")" = owned ]; then
        narrow=1; owned=$(bash "$1/.github/scripts/owned-files") || { echo "(owned-files failed)"; return; }
    fi
    for h in "$1"/.githooks/*; do
        [ -f "$h" ] || continue
        case "${h##*/}" in *.test.sh | pre-commit.local) continue ;; esac
        [ -z "$narrow" ] || grep -qxF ".githooks/${h##*/}" <<<"$owned" || continue
        echo "${h##*/}"
    done
}
# non_executable_hooks <root>: print every skeleton hook in <root> lacking the x bit.
non_executable_hooks() {
    local name
    skeleton_hooks "$1" | while read -r name; do [ -x "$1/.githooks/$name" ] || echo "$name"; done
}
# Copies the skeleton's hook files into $1, never a suite or a pre-commit.local
# (it would run in a scratch repo, or dangle).
copy_skeleton_hooks() {
    local name
    skeleton_hooks "$ROOT" | while read -r name; do cp -p "$ROOT/.githooks/$name" "$1/"; done
}
# exec_bit_checks <root>: one ok or FAIL line per skeleton hook, or one uncounted
# skip line in a project with no lock.
exec_bit_checks() {
    if [ "$(hook_scope "$1")" = none ]; then
        echo "  skip the x bit of every skeleton hook: no .skeleton/lock to tell the project's own files in .githooks/ from the skeleton's (the first sync writes it)"
        return 0
    fi
    local names not_exec name
    names=$(skeleton_hooks "$1"); not_exec=$(non_executable_hooks "$1")
    [ -n "$names" ] || { echo "  FAIL no skeleton hook found in .githooks/"; fail=$((fail + 1)); }
    while read -r name; do
        [ -n "$name" ] || continue
        if printf '%s\n' "$not_exec" | grep -qxF "$name"; then
            echo "  FAIL .githooks/$name is not executable — Git would skip it silently"
            fail=$((fail + 1))
        else
            echo "  ok   .githooks/$name is executable"
            pass=$((pass + 1))
        fi
    done <<<"$names"
}
exec_bit_checks "$ROOT"
# The check itself must be able to fail: a fixture project, its lock a fixed list
# of hook names, never this tree's listing, with one hook's x bit removed has to
# be reported, or the loop above passes vacuously; the project's own files beside
# it, not executable, are not.
MODES="$TMP_ROOT/modes"
FIXED_HOOKS="pre-commit pre-merge-commit pre-push protected-branches run-local"
mkdir -p "$MODES/.githooks" "$MODES/.github/scripts" "$MODES/.skeleton"
cp "$ROOT/.github/scripts/owned-files" "$MODES/.github/scripts/"
for name in $FIXED_HOOKS; do
    printf '#!/bin/sh\n' > "$MODES/.githooks/$name"; chmod +x "$MODES/.githooks/$name"; echo "0 .githooks/$name"
done > "$MODES/.skeleton/lock"
printf '#!/bin/sh\n' > "$MODES/.githooks/pre-commit.local"
printf 'helpers\n' > "$MODES/.githooks/lib.sh"
if [ -z "$(non_executable_hooks "$MODES")" ]; then
    echo "  ok   a project's own non-executable files in .githooks/ are not the skeleton's to report"
    pass=$((pass + 1))
else
    echo "  FAIL a project's own file in .githooks/ was reported: $(non_executable_hooks "$MODES" | tr '\n' ' ')"
    fail=$((fail + 1))
fi
chmod -x "$MODES/.githooks/pre-push"
if [ "$(non_executable_hooks "$MODES")" = "pre-push" ]; then
    echo "  ok   a hook copied without its x bit is reported, and only that one (must remain refused)"
    pass=$((pass + 1))
else
    echo "  FAIL a hook copied without its x bit was not reported"
    fail=$((fail + 1))
fi
rm "$MODES/.skeleton/lock"
out=$(exec_bit_checks "$MODES")
if grep -q "^  skip .*first sync writes it" <<<"$out" && ! grep -qE "^  (ok|FAIL)" <<<"$out"; then
    echo "  ok   a project with no lock skips the x-bit check, uncounted, never failing on its own files"
    pass=$((pass + 1))
else
    echo "  FAIL a project with no lock was checked off the manifest fallback: $(tr '\n' ' ' <<<"$out")"
    fail=$((fail + 1))
fi
# A lockless tree whose origin is the skeleton is the skeleton: the check runs,
# and catches the pre-push that lost its x bit above.
git -C "$MODES" init -q && git -C "$MODES" remote add origin https://github.com/OSS-Ventures/oss-skeleton
out=$(exec_bit_checks "$MODES")
if grep -q "^  FAIL .githooks/pre-push is not executable" <<<"$out" && ! grep -q "^  skip" <<<"$out"; then
    echo "  ok   a lockless tree whose origin is the skeleton runs the x-bit check, never skips it"
    pass=$((pass + 1))
else
    echo "  FAIL a lockless skeleton tree did not run the x-bit check: $(tr '\n' ' ' <<<"$out")"
    fail=$((fail + 1))
fi
git -C "$MODES" remote set-url origin https://github.com/someone/other-project
out=$(exec_bit_checks "$MODES")
if grep -q "^  skip .*first sync writes it" <<<"$out" && ! grep -qE "^  (ok|FAIL)" <<<"$out"; then
    echo "  ok   …while a lockless tree with another origin still skips (must remain)"
    pass=$((pass + 1))
else
    echo "  FAIL a lockless tree with another origin was checked: $(tr '\n' ' ' <<<"$out")"
    fail=$((fail + 1))
fi

echo "push guard (refs on stdin):"
check_stdin 1 "push to main blocked"          "refs/heads/x sha refs/heads/main sha"    "$PRE_PUSH"
check_stdin 1 "push to master blocked"        "refs/heads/x sha refs/heads/master sha"  "$PRE_PUSH"
check_stdin 1 "push to develop blocked"       "refs/heads/x sha refs/heads/develop sha" "$PRE_PUSH"
check_stdin 0 "push to feature branch allowed" "refs/heads/x sha refs/heads/feat/x sha" "$PRE_PUSH"
check_stdin 1 "blocked even when one ref of several is main" \
    "refs/heads/a sha refs/heads/feat/a sha
refs/heads/b sha refs/heads/main sha" "$PRE_PUSH"
# A branch merely *named* like a protected one must still push.
check_stdin 0 "'mainline' is not 'main'"      "refs/heads/x sha refs/heads/mainline sha" "$PRE_PUSH"

echo "commit guard (current branch):"
REPO="$TMP_ROOT/repo"
git init -q "$REPO" 2>/dev/null
cd "$REPO" || exit 1
git config commit.gpgsign false
git config user.email t@t.t && git config user.name t
git commit -q --allow-empty -m init 2>/dev/null

git checkout -q -B main 2>/dev/null
check 1 "commit on main blocked" "$GUARD" commit
git checkout -q -B feat/thing 2>/dev/null
check 0 "commit on feature branch allowed" "$GUARD" commit

echo "project hook (.githooks/pre-commit.local):"
# A project's commit-time checks live in a project-owned file the skeleton never
# ships, so a sync cannot overwrite them. A scratch repo wired to a copy of the
# hooks makes the real `git commit` path the thing under test.
HOOKED="$TMP_ROOT/hooked"
git init -q "$HOOKED" 2>/dev/null
mkdir -p "$HOOKED/.githooks"
copy_skeleton_hooks "$HOOKED/.githooks"
cd "$HOOKED" || exit 1
git config commit.gpgsign false
git config user.email t@t.t && git config user.name t
git commit -q --allow-empty -m init 2>/dev/null
git config core.hooksPath .githooks
LOCAL="$HOOKED/.githooks/pre-commit.local"
try_commit() { git commit -q --allow-empty -m probe >"$TMP_ROOT/commit.out" 2>&1; }

git checkout -q -B feat/local 2>/dev/null
check 0 "no pre-commit.local: commit allowed" try_commit
printf '#!/bin/sh\ntouch "%s/ran"\nexit 0\n' "$TMP_ROOT" > "$LOCAL" && chmod +x "$LOCAL"
check 0 "pre-commit.local exiting 0: commit allowed" try_commit
if [ -f "$TMP_ROOT/ran" ]; then
    echo "  ok   and the local hook actually ran"; pass=$((pass + 1))
else
    echo "  FAIL the local hook did not run"; fail=$((fail + 1))
fi
printf '#!/bin/sh\nexit 1\n' > "$LOCAL"
check 1 "pre-commit.local exiting 1: commit refused" try_commit
printf '#!/bin/sh\nexit 0\n' > "$LOCAL" && chmod -x "$LOCAL"
check 1 "non-executable pre-commit.local: commit refused" try_commit
if grep -q "chmod +x .githooks/pre-commit.local" "$TMP_ROOT/commit.out"; then
    echo "  ok   and the refusal says to chmod +x it"; pass=$((pass + 1))
else
    echo "  FAIL the refusal does not name chmod +x"; fail=$((fail + 1))
fi
printf '#!/bin/sh\ntouch "%s/ran2"\nexit 0\n' "$TMP_ROOT" > "$LOCAL" && chmod +x "$LOCAL"
git checkout -q -B main 2>/dev/null
check 1 "on main the branch guard still refuses" try_commit
if [ ! -f "$TMP_ROOT/ran2" ]; then
    echo "  ok   and it comes before the local hook"; pass=$((pass + 1))
else
    echo "  FAIL the local hook ran on a protected branch"; fail=$((fail + 1))
fi

# A dangling link is present, not absent: `-e` follows it, so a link into a
# node_modules a fresh worktree has not installed would pass the commit silently.
rm -f "$LOCAL" && ln -s "$HOOKED/missing-target" "$LOCAL"
git checkout -q -B feat/local 2>/dev/null
check 1 "dangling pre-commit.local symlink: commit refused" try_commit
if grep -q "dangling" "$TMP_ROOT/commit.out" && ! grep -q "chmod" "$TMP_ROOT/commit.out"; then
    echo "  ok   and the refusal says the link is dangling"; pass=$((pass + 1))
else
    echo "  FAIL the refusal does not say the link is dangling"; fail=$((fail + 1))
fi
rm -f "$LOCAL"
check 0 "absent pre-commit.local after a dangling one: commit allowed" try_commit

echo "project hook on merge commits (pre-merge-commit runs instead of pre-commit):"
git checkout -q -B feat/base 2>/dev/null
git checkout -q -b feat/side 2>/dev/null
echo side > side.txt && git add side.txt && git commit -q -m side
git checkout -q feat/base 2>/dev/null
echo base > base.txt && git add base.txt && git commit -q -m base
try_merge() { git merge --no-ff -q -m merge feat/side >"$TMP_ROOT/merge.out" 2>&1; }
printf '#!/bin/sh\nexit 1\n' > "$LOCAL" && chmod +x "$LOCAL"
check 1 "merge commit with a failing pre-commit.local is refused" try_merge
git merge --abort 2>/dev/null; git reset -q --hard 2>/dev/null
rm -f "$TMP_ROOT/ran3"
printf '#!/bin/sh\ntouch "%s/ran3"\nexit 0\n' "$TMP_ROOT" > "$LOCAL"
check 0 "merge commit with a passing pre-commit.local succeeds" try_merge
if [ -f "$TMP_ROOT/ran3" ]; then
    echo "  ok   and the local hook ran for the merge"; pass=$((pass + 1))
else
    echo "  FAIL the local hook did not run for the merge"; fail=$((fail + 1))
fi
git reset -q --hard HEAD~1 2>/dev/null
rm -f "$TMP_ROOT/ran4"
printf '#!/bin/sh\ntouch "%s/ran4"\nexit 0\n' "$TMP_ROOT" > "$LOCAL"
git checkout -q -B main 2>/dev/null
check 1 "merge commit on main: the branch guard refuses" try_merge
git merge --abort 2>/dev/null; git reset -q --hard 2>/dev/null
if [ ! -f "$TMP_ROOT/ran4" ]; then
    echo "  ok   and it comes before the local hook"; pass=$((pass + 1))
else
    echo "  FAIL the local hook ran for a merge on a protected branch"; fail=$((fail + 1))
fi

echo "variable files (variable-file-secrets, run by pre-commit and pre-merge-commit):"
# Fixture values are assembled from parts so no credential-shaped literal sits in
# the tree. The section runs on a feature branch with the project's local hook gone.
rm -f "$LOCAL"
git checkout -q -B feat/vfs 2>/dev/null
git config commit.gpgsign false
VPW="hunter""2-fixture"
VKEY="-----BEGIN ""PRIVATE KEY-----"
VURL="postgres:/""/app:${VPW}@db:5432/app"
VREDIS="redis:/""/:${VPW}@cache:6379"
VPGP="-----BEGIN ""PGP PRIVATE KEY BLOCK-----"
VFILE_SHAPE='variable-file-secrets: '
vf_clean() { git reset -q --hard HEAD 2>/dev/null; git clean -fdq -e /.githooks 2>/dev/null; }
# vf_put <path> <line>...: writes the lines, creating the directory.
vf_put() { local f=$1; shift; mkdir -p "$(dirname "$f")"; printf '%s\n' "$@" > "$f"; }
vf_commit() { git add -f -- "$1" >/dev/null 2>&1; git commit -q -m probe >"$TMP_ROOT/commit.out" 2>&1; }
# The commit's own output must hold the scanner's diagnostic, so branch
# protection cannot satisfy a refusal by accident.
vf_diag() {
    if grep -qF "$VFILE_SHAPE" "$TMP_ROOT/commit.out"; then
        echo "  ok   and the scanner's diagnostic is in the output"; pass=$((pass + 1))
    else
        echo "  FAIL no scanner diagnostic in the output of: $1"; fail=$((fail + 1))
    fi
}
# vf_case <expect> <label> <path> <line>...: stage the file, commit, restore the tree.
vf_case() {
    local expect=$1 label=$2 f=$3; shift 3
    vf_put "$f" "$@"
    check "$expect" "$label" vf_commit "$f"
    [ "$expect" = 1 ] && vf_diag "$label"
    vf_clean
}

vf_case 0 "region in envs/prod.tfvars: commit allowed" envs/prod.tfvars 'region = "eu-west-1"'
vf_case 1 "a URL with an empty user and a password (Redis): refused" envs/r.tfvars "cache = \"$VREDIS\""
vf_case 1 "a PGP private key block: refused" envs/p.tfvars "$VPGP"
vf_case 0 "a URL with a port and no password: allowed" envs/h.tfvars 'endpoint = "https://host:8443/p"'
vf_case 1 "nested terraform/envs/prod/terraform.tfvars with a password: refused" terraform/envs/prod/terraform.tfvars "db_password = \"$VPW\""
vf_put envs/prod.tfvars 'region = "eu-west-1"' "db_password = \"$VPW\""
check 1 "db_password in envs/prod.tfvars: refused" vf_commit envs/prod.tfvars
if grep -qF "envs/prod.tfvars:2" "$TMP_ROOT/commit.out" && ! grep -qF "$VPW" "$TMP_ROOT/commit.out"; then
    echo "  ok   and the output names envs/prod.tfvars:2, never the value"; pass=$((pass + 1))
else
    echo "  FAIL the output does not name envs/prod.tfvars:2 or it leaks the value"; fail=$((fail + 1))
fi
vf_clean
vf_case 1 "a private key block: refused" envs/k.tfvars "$VKEY"
vf_case 1 "a connection string with a password: refused" envs/u.tfvars "url = \"$VURL\""
vf_case 1 "api_key: refused" envs/a.tfvars "api_key = \"$VPW\""
vf_case 1 "aws_secret_access_key: refused" envs/a.tfvars "aws_secret_access_key = \"$VPW\""
vf_case 1 "uppercase DB_PASSWORD: refused" envs/a.tfvars "DB_PASSWORD = \"$VPW\""
vf_case 1 "compact JSON api_token in a .tfvars.json: refused" envs/prod.tfvars.json "{\"api_token\":\"$VPW\"}"
vf_case 1 "a password in envs/x.auto.tfvars: refused" envs/x.auto.tfvars "db_password = \"$VPW\""
vf_case 1 "a password in envs/UPPER.TFVARS: refused" envs/UPPER.TFVARS "db_password = \"$VPW\""
vf_case 1 "a commented-out password: refused" envs/c.tfvars "# db_password = \"$VPW\""
vf_case 0 "db_password_secret_id: allowed" envs/p.tfvars 'db_password_secret_id = "db-password"'
vf_case 0 "secret_name: allowed" envs/p.tfvars 'secret_name = "jwt"'
vf_case 0 "kms_key_id: allowed" envs/p.tfvars 'kms_key_id = "alias/app"'
vf_case 0 "password_min_length: allowed" envs/p.tfvars 'password_min_length = 16'
vf_case 0 "ssh_public_key: allowed" envs/p.tfvars 'ssh_public_key = "ssh-ed25519 AAAAfixture user"'
vf_case 0 "an empty db_password: allowed" envs/p.tfvars 'db_password = ""'
vf_case 0 "the same password line in notes.txt: allowed" notes.txt "db_password = \"$VPW\""
vf_case 0 "the same password line in prod.tfvars.example: allowed" prod.tfvars.example "db_password = \"$VPW\""

vf_put 'a"b.tfvars' 'region = "eu-west-1"'
check 1 "a name git quotes: refused" vf_commit 'a"b.tfvars'
vf_diag "a quoted name"
vf_clean
vf_case 0 "non-ASCII café.tfvars with a plain value: allowed" "café.tfvars" 'region = "eu-west-1"'

# A shell that cannot create the here-document's temp file must refuse, never
# pass. Only macOS /bin/sh (bash 3.2) writes a temp file there: dash and bash
# 5.1+ use pipes, so the Linux gate cannot make this fail and skips the case.
vf_heredoc_denied() {
    sandbox-exec -p '(version 1)(allow default)(deny file-write-create (subpath "/private") (subpath "/tmp"))' \
        /bin/sh "$ROOT/.githooks/variable-file-secrets" >"$TMP_ROOT/commit.out" 2>&1
}
if command -v sandbox-exec >/dev/null 2>&1; then
    vf_put envs/h.tfvars "db_password = \"$VPW\""
    git add -f envs/h.tfvars
    check 1 "a here-document that cannot be created: refused" vf_heredoc_denied
    if grep -qF "cannot read the list of staged files" "$TMP_ROOT/commit.out"; then
        echo "  ok   and its message is shown"; pass=$((pass + 1))
    else
        echo "  FAIL no message for the failed here-document"; fail=$((fail + 1))
    fi
    vf_clean
else
    echo "  skip a failed here-document needs macOS sandbox-exec to deny the temp file"
fi

# The staged copy is judged, never the working tree.
vf_put envs/s.tfvars "db_password = \"$VPW\""
git add -f envs/s.tfvars
vf_put envs/s.tfvars 'region = "eu-west-1"'
vf_commit_index() { git commit -q -m probe >"$TMP_ROOT/commit.out" 2>&1; }
check 1 "bad value staged then fixed unstaged: refused" vf_commit_index
vf_diag "a bad value staged then fixed unstaged"
vf_clean
vf_put envs/s.tfvars 'region = "eu-west-1"'
git add -f envs/s.tfvars
vf_put envs/s.tfvars "db_password = \"$VPW\""
check 0 "good value staged with a bad unstaged edit: allowed" git commit -q -m probe
vf_clean
vf_put envs/t.tfvars 'region = "eu-west-1"'
git add -f envs/t.tfvars && git commit -q -m good
vf_put envs/t.tfvars "db_password = \"$VPW\""
vf_commit_a() { git commit -q -a -m probe >"$TMP_ROOT/commit.out" 2>&1; }
check 1 "bad value left unstaged, git commit -a: refused" vf_commit_a
vf_diag "git commit -a"
vf_clean
vf_put envs/g.tfvars "db_password = \"$VPW\""
vf_commit_literal() { GIT_LITERAL_PATHSPECS=1 vf_commit envs/g.tfvars; }
check 1 "GIT_LITERAL_PATHSPECS=1 in the environment: still refused" vf_commit_literal
vf_diag "GIT_LITERAL_PATHSPECS"
vf_clean

# A type change: a symlink committed first, then a regular file in its place.
mkdir -p envs && ln -s target.txt envs/ln.tfvars && git add -f envs/ln.tfvars && git commit -q -m link
rm envs/ln.tfvars && vf_put envs/ln.tfvars "db_password = \"$VPW\""
check 1 "a symlink replaced by a bad regular variable file: refused" vf_commit envs/ln.tfvars
vf_diag "a type change"
vf_clean

# Deleting a bad file records no value.
vf_put envs/d.tfvars "db_password = \"$VPW\""
git add -f envs/d.tfvars && git commit -q --no-verify -m bad
git rm -q envs/d.tfvars
check 0 "deleting a variable file that held a bad value: allowed" git commit -q -m probe

# A merge brings in a bad file committed on a divergent side branch.
git checkout -q -B feat/vbase 2>/dev/null
git checkout -q -b feat/vside 2>/dev/null
vf_put envs/m.tfvars "db_password = \"$VPW\""
git add -f envs/m.tfvars && git commit -q --no-verify -m badside
git checkout -q feat/vbase 2>/dev/null
echo b > vbase.txt && git add vbase.txt && git commit -q -m vbase
vf_merge() { git merge --no-ff -q -m merge feat/vside >"$TMP_ROOT/commit.out" 2>&1; }
check 1 "a merge bringing in a bad variable file: refused by pre-merge-commit" vf_merge
vf_diag "a merge"
git merge --abort 2>/dev/null; git reset -q --hard 2>/dev/null

# A failing project hook still fails the commit, and the branch guard still goes first.
printf '#!/bin/sh\necho local-hook-said-no >&2\nexit 1\n' > "$LOCAL" && chmod +x "$LOCAL"
git checkout -q -B feat/vlocal 2>/dev/null
vf_put envs/ok.tfvars 'region = "eu-west-1"'
check 1 "a failing pre-commit.local still fails the commit" vf_commit envs/ok.tfvars
if grep -qF "local-hook-said-no" "$TMP_ROOT/commit.out"; then
    echo "  ok   and its message is shown"; pass=$((pass + 1))
else
    echo "  FAIL the local hook's message is missing"; fail=$((fail + 1))
fi
vf_clean
git checkout -q -B main 2>/dev/null
check 1 "on main the branch guard still refuses first" try_commit
rm -f "$LOCAL"

echo "skeleton tree:"
if ! bash "$ROOT/.github/scripts/is-skeleton" "$ROOT"; then
    echo "  skip a project may track its own .githooks/pre-commit.local"
elif [ -z "$(git -C "$ROOT" ls-files -- '.githooks/pre-commit.local' ':(glob)**/.githooks/pre-commit.local')" ]; then
    echo "  ok   the skeleton tracks no .githooks/pre-commit.local (a sync would overwrite a project's)"; pass=$((pass + 1))
else
    echo "  FAIL the skeleton tracks a .githooks/pre-commit.local"; fail=$((fail + 1))
fi

echo
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
