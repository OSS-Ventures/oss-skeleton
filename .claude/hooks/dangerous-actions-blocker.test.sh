#!/usr/bin/env bash
# Feed dangerous-actions-blocker.sh the commands it must refuse and the ones it
# must let through. Same discipline as the other guard suites here: every case
# was written by breaking its own rule and watching the hook flip.
#
# This guard had the widest surface in the repo and no suite at all, which is how
# its hook-bypass check shipped matching `--no-verify` as a substring of the whole
# command — refusing `git commit -m "explain why --no-verify is banned"`. Then
# the destructive-command check shipped matching substrings per segment while
# its header said "command position" — refusing `rm -rf /tmp/anything` and
# letting `git push -f origin main` through. The false-positive cases below are
# the reason the suite exists, so they are cases and not afterthoughts.
set -uo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/dangerous-actions-blocker.sh"
PASS=0
FAIL=0

# bash <want: allow|block|warn> <command>
bash_case() {
    local want="$1" cmd="$2" out rc got
    out=$(jq -n --arg c "$cmd" '{tool_name:"Bash", tool_input:{command:$c}}' | bash "$HOOK" 2>&1)
    rc=$?
    if [ "$rc" -eq 2 ]; then got="block"
    elif grep -q 'systemMessage' <<<"$out"; then got="warn"
    else got="allow"; fi

    if [ "$got" = "$want" ]; then
        echo "  ok   $want: ${cmd//$'\n'/ ⏎ }"
        PASS=$((PASS + 1))
    else
        echo "  FAIL want $want, got $got: $cmd"
        echo "       ${out:0:130}"
        FAIL=$((FAIL + 1))
    fi
}

# write <want: allow|block> <file_path> [Write|Edit]
# CLAUDE_PROJECT_DIR is set explicitly: the worktree exemption is relative to the
# project root, and $(pwd) is whatever ran the suite. $WRITE_PROJECT is the root
# in force — the fixtures below point it at temp trees, because the symlink and
# root-is-a-worktree shapes need real files on disk to be tested at all.
write_case() {
    local want="$1" path="$2" tool="${3:-Write}" out rc got tmpenv
    # WRITE_TMPDIR=UNSET runs the hook with no TMPDIR at all; WRITE_CWD is the
    # hook's working directory, which only a relative path would depend on.
    if [ "${WRITE_TMPDIR:-}" = UNSET ]; then tmpenv=(-u TMPDIR)
    else tmpenv=("TMPDIR=${WRITE_TMPDIR:-/nonexistent-tmp}"); fi
    out=$(jq -n --arg p "$path" --arg t "$tool" \
        '{tool_name:$t, tool_input:{file_path:$p, content:"x"}}' \
        | (cd "${WRITE_CWD:-.}" && env "${tmpenv[@]}" CLAUDE_PROJECT_DIR="$WRITE_PROJECT" HOME="${WRITE_HOME:-/nonexistent-home}" \
            ALLOWED_PATHS="${WRITE_ALLOWED:-}" \
            bash "$HOOK" 2>&1))
    rc=$?
    if [ "$rc" -eq 2 ]; then got="block"; else got="allow"; fi

    if [ "$got" = "$want" ]; then
        echo "  ok   $want: $tool $path"
        PASS=$((PASS + 1))
    else
        echo "  FAIL want $want, got $got: $tool $path"
        echo "       ${out:0:130}"
        FAIL=$((FAIL + 1))
    fi
}

REPO="$(cd "$(dirname "$HOOK")/../.." && pwd)"
WRITE_PROJECT="$REPO"

echo "dangerous-actions-blocker:"

# --- hook bypass, refused ------------------------------------------------
bash_case block 'git commit --no-verify -m "x"'
bash_case block 'git commit -n -m "x"'
bash_case block 'git push --no-verify'
bash_case block 'git commit -nm "x"'
bash_case block 'cd /tmp && git commit --no-verify'
# No flag at all, and the old regex missed it entirely.
bash_case block 'git -c core.hooksPath=/dev/null commit -m "x"'
# A -c that is not hooksPath must not hide the subcommand behind it.
bash_case block 'git -c user.name=x commit --no-verify -m "x"'
# No space around the separator: shlex with punctuation_chars still splits it.
bash_case block 'cd /tmp;git commit --no-verify'
# Git accepts an unambiguous abbreviation of a long option. Measured on git
# 2.50.1, in a throwaway repo whose pre-commit exits 1: `--no-veri` commits
# (exit 0), `--no-v` and `--no-ver` are refused by git as ambiguous with
# --no-verbose (exit 129). All are blocked here; the ambiguous ones over-block
# only spellings that do not work.
bash_case block 'git commit --no-verif -m "x"'
bash_case block 'git commit --no-veri -m "x"'
bash_case block 'git commit --no-v -m "x"'
bash_case block 'git push --no-veri'
bash_case block 'git merge --no-veri feat/x'
# The prefix match is on the HOOKED option, not on `--no-` alone: a different
# long option, or a longer one that merely starts with --no-verify, still runs.
bash_case allow 'git commit --no-edit'
bash_case allow 'git commit --amend --no-e'
bash_case allow 'git merge --no-verify-signatures feat/x'
# The `--no-` floor on that prefix match. Every option string is a prefix of
# itself, so without the floor `-`, `--` and an empty argument all read as an
# abbreviation of --no-verify. These are the inputs that fail when it goes.
bash_case allow 'git commit -F -'
bash_case allow 'git commit -- src/a.txt'
bash_case allow 'git commit -m "" --allow-empty-message'
bash_case allow 'git push -- origin feature'
# The `-` and the empty argument above are now skipped as -F and -m values, so
# they no longer reach the floor. A cluster ending in the value option is not
# skipped, which keeps both reaching it.
bash_case allow 'git commit -sF -'
bash_case allow 'git commit -sm "" --allow-empty-message'
# `git am -n` is --no-verify for am (git am -h), bundled the way commit bundles
# it; -3 sits beside it in a cluster and is a digit, not a value.
bash_case block 'git am -n x.patch'
bash_case block 'git am -3n x.patch'
bash_case block 'git am --no-veri x.patch'
bash_case allow 'git am -3 x.patch'
# The value of a free-text option is the message, not an option: git commits
# `-m --no-veri` with that subject. Only after the value does an option run.
bash_case allow 'git commit -m --no-veri'
bash_case allow 'git commit --message --no-verify'
bash_case block 'git commit -m x --no-veri'
bash_case allow 'git merge -m --no-verify feat/x'
bash_case block 'git merge -m x --no-verify feat/x'
# Only options that take a SEPARATE value skip one. For am and rebase -m is a
# boolean, and -S takes its key stuck or not at all, so what follows is an option.
bash_case block 'git am -m --no-verify x.patch'
bash_case block 'git rebase -m --no-verify main'
bash_case block 'git commit -S --no-verify -m x'

# --- hook bypass, the false positives that motivated the rewrite ---------
# The flag name in a message is prose, not an argument. A guard that fires here
# teaches rewording rather than compliance.
bash_case allow 'git commit -m "explain why --no-verify is banned"'
bash_case allow 'git commit -F /tmp/msg.txt'
bash_case allow 'echo "never use --no-verify"'
bash_case allow 'grep -rn "no-verify" AGENTS.md'
# -n on a subcommand where it does not mean --no-verify.
bash_case allow 'git log -n 5'
bash_case allow 'git push -n origin feature'

# --- ordinary work -------------------------------------------------------
bash_case allow 'git commit -m "fix: thing"'
bash_case allow 'git push -u origin feature'
bash_case allow 'npm test'
# A local resync is not destructive to anything shared. This used to be blocked
# by an exact-string pattern, and the workaround was `git checkout -B`.
bash_case allow 'git reset --hard origin/main'
# Protected-branch pushes, forced or not, are .githooks/pre-push's job. The
# named-gap block below is where that layering is asserted.
bash_case allow 'git push -f origin feature'

# --- git options whose value git executes ---------------------------------
# `Bash(git fetch:*)` auto-approved every argument (narrowed to exact forms on
# 2026-11-05; these stay as defence in depth for a project that re-adds it to its
# Claude allowlist; Codex has no hook, nothing stands behind a Codex allow).
# Reproduced before it was fixed.
bash_case block 'git fetch --upload-pack="touch /tmp/pwned; git-upload-pack" ./src'
bash_case block 'git fetch --upload-pack "sh -c whoami" origin'
bash_case block 'git clone --upload-pack=/tmp/evil ssh://host/repo'
bash_case block 'git push --receive-pack=/tmp/evil origin main'
bash_case block 'git ls-remote --exec=/tmp/evil origin'
bash_case allow 'git fetch origin'
bash_case allow 'git fetch --all --prune'
bash_case allow 'git fetch --depth 1 origin main'
# `-c` was skipped as an option value, so it carried the same class. Both of
# these were reproduced executing before the fix.
bash_case block 'git -c core.sshCommand="touch /tmp/pwned; ssh" fetch ssh://h/r'
bash_case block "git -c alias.p='!touch /tmp/pwned' p"
bash_case block 'git -c credential.helper="!sh -c evil" fetch origin'
bash_case block 'git -c diff.external=/tmp/evil diff'
bash_case block 'git -c protocol.ext.allow=always fetch "ext::sh -c evil"'
bash_case block 'git -ccore.pager=/tmp/evil log'
bash_case block 'git -c uploadpack.packObjectsHook=/tmp/evil fetch origin'
# Cycle 2 found three more keys the enumeration missed, each reproduced
# executing. They are cases now, but the real fix was inverting to an allowlist:
# the next key nobody thought of is refused by default rather than let through.
bash_case block 'git -c core.fsmonitor=/tmp/evil.sh status'
bash_case block 'git -c pager.log=/tmp/evil.sh log --oneline -1'
bash_case block 'git -c pager.diff=/tmp/evil.sh diff'
bash_case block 'git -c protocol.allow=always clone "ext::/bin/sh -c evil" dst'
bash_case block 'git -c core.gitProxy=/tmp/evil fetch origin'

# `git -c` is a GLOBAL option: git accepts it only BEFORE the subcommand. After
# one, `-c` belongs to the subcommand and means something ordinary — creating a
# branch, copying one, reusing a message. Scanning every token for `-c` refused
# `git switch -c <branch>`, which is pipeline step 1's own first instruction
# ("Always branch"), and taught the agent to reach for `git checkout -b`.
# docs/guards.md § Why the hooks are few and tokenised: what a guard like that
# teaches is rewording, not compliance.
#
# Two inputs, per § Review cycle. The ones that must STILL be blocked first —
# including the command carrying BOTH a global `-c` and a subcommand `-c`, which
# is the case a narrower fix gets wrong.
bash_case block 'git -c core.hooksPath=/dev/null switch -c feature'
bash_case block 'git -c core.pager=/tmp/evil branch -c old new'
bash_case block 'git -c core.hooksPath=/dev/null commit -c HEAD'

# And the ones that must be ALLOWED. Two more blocking cases would never catch a
# guard that started refusing legitimate work.
bash_case allow 'git switch -c feat/agent-loop'
bash_case allow 'git switch -c feat/x main'
bash_case allow 'git branch -c old-name new-name'

# Cycle 4 measured the set the exempt list was guessing at, and got the count
# wrong; cycle 5 re-measured it. On git 2.50.1:
#
#   git help -a | awk '/^   [a-z]/{print $1}' | while read -r c; do
#     git "$c" -h 2>&1 | grep -qE '^ +-c(,| )' && echo "$c"
#   done
#
# names thirteen subcommands, and log/show/diff take -c for combined diffs
# without documenting it - a population of sixteen. The exempt list named three,
# so the old guard refused thirteen of the sixteen; clone is a correct refusal,
# leaving TWELVE ordinary commands wrongly refused, three of them under prefixes
# .claude/settings.json auto-approves. Stating the CONFIG side instead is one
# entry. The earlier figures (eight in the guard, ten in two other files)
# matched no population: they were counted by eye off the subcommand list rather
# than by running the old guard against it.
bash_case allow 'git grep -c TODO'
bash_case allow 'git ls-files -c --exclude-standard'
bash_case allow 'git ls-files -cdmo --exclude-standard'
bash_case allow 'git blame -c AGENTS.md'
bash_case allow 'git shortlog -c -n -s'
bash_case allow 'git log -c HEAD~1'
bash_case allow 'git show -c HEAD'
bash_case allow 'git diff -c HEAD'
bash_case allow 'git am -c mail.patch'
bash_case allow 'git diff-tree -c HEAD'
# Same defect, other face: the config scan read the value of a text option, so
# quoting the rule in a message refused the message.
bash_case allow 'git stash push -m "-c is refused here"'
bash_case allow 'git tag -a v1 -m "see --config note"'

# Cycle 3 reproduced three ways past the window above, all executing. The prose
# that justified it was simply false: `-c` after a subcommand is not always the
# subcommand's own. `git clone -c` IS git config — the man page says it "takes
# effect immediately after the repository is initialized, but before the remote
# history is fetched", which is early enough for core.sshCommand, alias.* and
# protocol.ext.allow to run a command.
bash_case block 'git clone -c protocol.ext.allow=always "ext::sh -c evil" dst'
bash_case block 'git clone -c core.sshCommand=/tmp/evil ssh://h/r dst'
bash_case block 'git clone --config core.gitProxy=/tmp/evil ssh://h/r dst'
bash_case block 'git clone --config=core.pager=/tmp/evil https://h/r dst'

# And a global option the table did not model swallows the subcommand slot, so
# everything after it stopped being scanned. git 2.50 takes a separate value for
# -c -C --git-dir --work-tree --namespace --attr-source --config-env; the guard
# knew the first five.
bash_case block "git --attr-source HEAD -c alias.pwn='!touch /tmp/pwned' pwn"
bash_case block 'git --config-env=core.pager=EVIL log'
# --shallow-file was the one missing from that table, and naming the exempt side
# made the omission fail OPEN rather than merely mis-scan: git eats `switch` as
# the option value so its real subcommand is `clone`, while the guard read
# `switch` as the subcommand and stopped scanning. Reproduced executing.
bash_case block 'git --shallow-file switch clone -c protocol.ext.allow=always ext::/tmp/e dst'
bash_case block 'git --shallow-file /dev/null clone -c core.sshCommand=/tmp/e ssh://h/r'
# The abbreviation floor was five on the strength of a claim that --co is
# ambiguous. It is not, once an `=` drops the boolean candidates: measured
# parsing, and reproduced executing, one character below the old floor.
bash_case block 'git clone --co=protocol.ext.allow=always ext::/tmp/e dst'
bash_case block 'git clone --con=core.pager=/tmp/e https://h/r dst'
bash_case block 'git -c sequence.editor=/tmp/evil rebase -i HEAD~2'
# Git accepts any unambiguous abbreviation of a long option. --upl runs the
# value; --up is ambiguous and git rejects it. Both verified against real repos.
# Not git. `Bash(rg:*)` was on the allowlist and no longer is (2026-11-05), so
# these are defence in depth for a project that re-adds it to its Claude allowlist
# (Codex has no hook, nothing stands behind a Codex allow of these); rg
# runs a program two ways. `rg --pre <script> <pattern> <file>` executes the
# script once per file searched - reproduced on ripgrep 14.1.1, which is also
# where the exact-name rule was measured: rg refuses abbreviations, so --pr and
# --hos are unrecognised flags and only the full names need blocking.
bash_case block 'rg --pre /tmp/evil needle file.txt'
bash_case block 'rg --pre=/tmp/evil needle file.txt'
bash_case block 'rg --hostname-bin /tmp/evil needle file.txt'
# The half that matters: --pre-glob is a different option that runs nothing, and
# ordinary searching is what this repo does all day.
bash_case allow 'rg --pre-glob *.txt needle file.txt'
bash_case allow 'rg -n TODO src/'
bash_case allow 'rg --files-with-matches pattern .'

# A --pre in a VALUE position is an operand, not the executable option. The
# ripgrep manual names these two as THE way to search for a dash-leading
# pattern, and the guard refused both: `rg -- --pre file.txt` and
# `rg -e --pre file.txt` are literal searches that execute nothing, verified
# matching on ripgrep 14.1.1. The one that must stay blocked is the same flag
# in OPTION position, wherever it sits in the line.
bash_case allow 'rg -- --pre file.txt'
bash_case allow 'rg -e --pre file.txt'
bash_case allow 'rg -r --pre needle file.txt'
bash_case block 'rg -n needle --pre /tmp/evil .'

bash_case block 'git fetch --upl=/tmp/evil ./src'
bash_case block 'git fetch --uplo=/tmp/evil ./src'
bash_case block 'git fetch --uploa /tmp/evil ./src'
bash_case block 'git push --receive=/tmp/evil origin main'
# Ordinary -c use stays allowed: identity, and the suite's own commit case.
bash_case allow 'git -c user.name=x -c user.email=y commit -m "fix: thing"'
bash_case allow 'git -c advice.detachedHead=false checkout abc123'
bash_case allow 'git -c color.ui=always log --oneline -5'
bash_case allow 'git -c commit.gpgsign=false commit -m "fix: thing"'
bash_case allow 'git -c fetch.prune=true fetch origin'
bash_case allow 'git -c safe.directory=/repo status'
# An unlisted key is refused even when harmless. That is the cost of inverting,
# and it is the direction a guard should fail in.
bash_case block 'git -c http.sslVerify=false fetch origin'
# A message option's value is no longer skipped: `-t` and `-S` take no value in
# `git fetch`, so skipping the token after them hid `--upload-pack=<prog>` (issue
# #281). A message that spells an option is refused like the SQL patterns are;
# `-F <file>` is the way through.
bash_case block 'git commit -m "--upload-pack=/tmp/example is blocked"'
bash_case allow 'git commit -F msg.txt'
bash_case block 'git fetch -t --upload-pack=/tmp/evil ./src'
bash_case block 'git fetch -S --upload-pack /tmp/evil ./src'
bash_case allow 'git fetch -t origin'
bash_case allow 'git fetch -q origin'
bash_case allow 'git commit -m "and --upl abbreviates it"'
bash_case allow 'git commit --author="A --upload-pack B" -m "x"'
bash_case allow 'git fetch origin --upload-pack'
bash_case allow 'git fetch --update-shallow origin'
bash_case allow 'git fetch --unshallow'

# --- destructive commands, refused ----------------------------------------
bash_case block 'rm -rf /'
bash_case block 'rm -rf /*'
bash_case block 'rm -rf ~'
bash_case block 'rm -rf ~/'
bash_case block 'rm -rf $HOME'
bash_case block 'rm -rf "$HOME"'
bash_case block 'rm -rf ${HOME}/*'
bash_case block 'rm -Rf /'
bash_case block 'rm -r --no-preserve-root /opt'
bash_case block 'cd /tmp && rm -rf /'
bash_case block 'cd /tmp;rm -rf /'
bash_case block 'sudo rm -rf /var/lib/x'
bash_case block 'chmod -R 777 /'
bash_case block 'mkfs.ext4 /dev/sdb1'
bash_case block 'dd if=/dev/zero of=/dev/sda bs=1M'
bash_case block 'echo x > /dev/sda'
bash_case block 'echo x >/dev/nvme0n1'
bash_case block 'npm publish'
bash_case block 'cargo publish --dry-run'
bash_case block 'cargo +nightly publish'
bash_case block 'pnpm --filter pkg publish'
bash_case block 'npm --workspace pkg publish'
bash_case block 'npm -w pkg publish'
bash_case block 'pnpm -F pkg publish'
bash_case block 'npm --prefix sub publish'
bash_case allow 'npm --workspace pkg run build'
bash_case allow 'cargo +nightly build'
bash_case allow 'pnpm --filter pkg run publish-docs'
bash_case block 'pnpm -w publish'
bash_case block 'npm --registry https://r publish'
bash_case block 'npm --tag beta publish'
bash_case block 'npm --otp 1 publish'
bash_case block 'cargo --color always publish'
bash_case block 'cargo -Z x publish'
bash_case block 'yarn workspace a publish'
bash_case block 'twine --verbose upload dist/*'
bash_case block 'gem -V push x.gem'
bash_case allow 'npm publish-notes --help'
bash_case allow 'npm run build -- publish'
bash_case block 'npm -- publish'
bash_case block 'pnpm -- publish'
bash_case block 'cargo -- publish'
bash_case block 'yarn -- publish'
# A `--` after an option's value ends nothing: the value is not a subcommand.
bash_case block 'npm --registry x -- publish'
bash_case block 'pnpm --filter pkg -- publish'
bash_case allow 'npm --silent run build -- publish'
# What exec, dlx and npx run is a command in its own right.
bash_case block 'npm exec -- npm publish'
bash_case block 'npx npm publish'
bash_case block 'npx -y npm publish'
bash_case block 'pnpm exec npm publish'
bash_case block 'pnpm dlx pnpm publish'
bash_case block 'npx npm@latest publish'
bash_case block 'npm exec -- npm@10 publish'
bash_case block 'npx -p npm@10 -- npm@10 publish'
bash_case block 'npx --yes yarn@1 publish'
bash_case block 'npm exec --package=npm -c "npm publish"'
bash_case block 'npm exec --call="npm publish"'
bash_case block "npx -c 'npm publish'"
bash_case block "npx sh -c 'npm publish'"
bash_case block 'bunx npm publish'
bash_case block 'bun x npm publish'
bash_case block 'bunx cargo publish'
bash_case block 'npx @scope/npm@1 publish'
bash_case block 'npx @scope/npm publish'
bash_case block 'npx -p foo sh -c "npm publish"'
# A runner reads two non-option words and option values count as words: the tail is
# scanned for a publish form, and only for that.
bash_case block 'npx -p foo npm publish'
bash_case block 'npx -p a -p b -- npm publish'
bash_case block 'npx --registry r --cache c npm publish'
bash_case block 'npx -p a -p b npm publish'
bash_case block 'npx -y --registry https://r --loglevel silent npm publish'
bash_case block 'npx -p foo rm -rf /'
bash_case block 'npx -p a -p b -- rm -rf /'
bash_case block 'npx --registry r --cache c sudo rm -rf /'
bash_case block 'npx --registry r --cache c rm -rf /'
bash_case block 'npx --registry r --cache c bash -lc "npm publish"'
bash_case block 'npx --registry r --cache c bash -lc "rm -rf /"'
bash_case block 'npx --registry r --cache c npm --tag x publish'
bash_case block 'npx --registry r --cache c npm@10 publish'
bash_case block 'npx --registry r --cache c @scope/npm publish'
bash_case allow 'npx npm test -- publish'
bash_case allow 'npx npm run lint -- publish'
bash_case allow 'npx pnpm test -- publish'
bash_case allow 'npx vitest run src/npm publish'
bash_case allow 'npx tsx scripts/release.ts --dry-run npm publish'
bash_case block 'npx shx rm -rf /'
bash_case block 'npx shx rm -rf ~'
bash_case block 'npx --registry=r shx rm -rf /'
bash_case block 'npx cross-env A=1 rm -rf /'
bash_case block 'npx cross-env A=1 npm publish'
bash_case block 'npx env-cmd rm -rf /'
bash_case block 'npx dotenv rm -rf /'
bash_case allow 'npx -y tsx s.ts pkill node'
bash_case allow 'npx --registry=r tsx s.ts rm -rf /'
bash_case allow 'npx -p a -p b eslint .'
bash_case allow 'npx -p typescript -p ts-node ts-node s.ts'
bash_case allow 'npx tsx s.ts pkill node'
bash_case allow 'npx tsx a.ts rm -rf /'
bash_case allow "npx prettier --write $(printf 'f%s.ts ' $(seq 1 250))"
bash_case allow 'bunx vitest'
bash_case allow 'bun x vitest run'
bash_case allow "npx -c 'eslint .'"
bash_case allow 'npx @scope/pkg@1 --flag'
# The subcommands that pass a `--` on are pinned: with none, these would be refused.
bash_case allow 'npm --silent test -- publish'
bash_case allow 'npm --prefix app test -- publish'
bash_case allow 'npm --prefix app run build -- publish'
# pnpm and yarn take a bare script name after a flag that takes no value.
bash_case allow 'pnpm -r build -- publish'
bash_case allow 'pnpm --silent build -- publish'
bash_case allow 'yarn --silent build -- publish'
bash_case allow 'yarn -s jest -- publish'
bash_case allow 'pnpm -r lint -- --rule publish'
bash_case block 'pnpm -w publish'
bash_case block 'pnpm -r publish'
bash_case block 'pnpm --filter pkg -- publish'
bash_case allow 'npm exec -- eslint .'
bash_case allow 'npx eslint .'
bash_case allow 'pnpm exec eslint publish-docs'
bash_case block "zsh --emulate sh -c 'rm -rf /'"
bash_case allow "zsh --emulate sh -c 'ls'"
bash_case allow 'twine check dist/*'
# A kill by name or at every process reaches other sessions' runs: the two
# commands that killed this repo's profile runs, then the forms around them.
bash_case block 'pkill -f "run.test"'
bash_case block 'pkill -f "seed.test"'
bash_case block 'pkill node'
bash_case block 'killall -9 make'
bash_case block 'sudo pkill -f harness'
bash_case block 'kill -9 -1'
bash_case block 'kill -- -1'
bash_case block 'kill -s TERM -1'
bash_case block "bash -c 'pkill -f make'"
bash_case block 'kill -9 -01'
bash_case block 'kill -KILL -- -0001'
bash_case block 'killall5 -9'
bash_case block 'skill -9 bash'
bash_case allow 'kill -9 101'
bash_case block 'kill -9 "$((-1))"'
bash_case block 'kill -- -$((1))'
bash_case block 'kill -TERM $((~0))'
bash_case block 'kill -9 $(pgrep -f harness)'
bash_case block 'kill -- "-$(printf 1)"'
bash_case allow 'kill "$pid"'
bash_case allow 'kill 4321'
bash_case allow 'kill -TERM -- -4321'
bash_case allow 'kill -1 4321'
bash_case allow 'kill -9 4321 4322'
bash_case allow 'pgrep -fl catalogue-profiles'
bash_case allow 'echo "never pkill -f on a shared machine"'
bash_case block ':(){:|:&};:'
# A newline ends a command like `;` does. The first tokenised rewrite glued the
# lines into one segment and allowed every one of these.
bash_case block $'cd /tmp\nrm -rf /'
bash_case block $'echo hi\nsudo rm -rf /'
bash_case block $'echo hi\nmkfs.ext4 /dev/sda1'
bash_case block $'cat <<EOF\nsafe\nEOF\nrm -rf /'
# The command word is not the first token of a segment: keywords, privilege
# wrappers and their options, and wrappers that take a value all precede it.
bash_case block 'if true; then rm -rf /; fi'
bash_case block 'for f in a b; do rm -rf /; done'
bash_case block 'true && { rm -rf /; }'
bash_case block 'sudo mkfs.ext4 /dev/sda1'
bash_case block 'sudo dd if=/dev/zero of=/dev/sda bs=1M'
bash_case block 'sudo chmod -R 777 /'
bash_case block 'sudo /bin/rm -rf /'
bash_case block 'sudo -u root rm -rf /tmp/x'
bash_case block 'doas rm -rf /'
bash_case block 'timeout 5 rm -rf /'
bash_case block 'nice -n 10 rm -rf /'
bash_case block 'env -i /bin/rm -rf /'
bash_case block 'command -- rm -rf /'
bash_case block 'time -p rm -rf /'
bash_case block 'echo `rm -rf /`'
bash_case block 'echo $(rm -rf /)'
# `#` is literal mid-word in bash; only shlex thought it opened a comment.
bash_case block 'echo a#b && rm -rf /'
# Linux volume managers put real disks outside /dev/sd*.
bash_case block 'dd if=/dev/zero of=/dev/mapper/vg-root'
bash_case block 'dd if=/dev/zero of=/dev/md0'
# Second cycle, Codex: a process substitution runs its command; a wrapper option
# that takes a separate value hides the command behind it; coproc executes.
bash_case block 'cat <(rm -rf /)'
bash_case block 'echo >(mkfs.ext4 /dev/sda)'
bash_case block 'env -u FOO rm -rf /'
bash_case block 'sudo --user root rm -rf /tmp/x'
bash_case block 'nice --adjustment 5 rm -rf /'
bash_case block 'coproc mkfs.ext4 /dev/sdb1'
# Third cycle, Sonnet: an option whose value is a command string was skipped as
# an opaque value, and `&>>` fell through is_separator into being a separator.
bash_case block "env -S 'rm -rf /'"
bash_case block 'echo trashed &>> /dev/sda'
bash_case block "sh -c 'rm -rf /'"
bash_case block "bash -c 'sudo mkfs.ext4 /dev/sda1'"
bash_case block "env -S 'cd /tmp && rm -rf /'"
bash_case block "bash -lc 'rm -rf /'"
bash_case block "sh -ec 'rm -rf /'"
bash_case block "bash -xc 'rm -rf /'"
bash_case block "env --split-string='rm -rf /'"
bash_case block "env -S'rm -rf /'"
bash_case allow "bash -lc 'ls'"
bash_case allow "env --split-string='ls -la'"
bash_case block "bash -euo pipefail -c 'rm -rf /'"
bash_case block "bash -o pipefail -c 'rm -rf /'"
bash_case block "bash -O extglob -c 'rm -rf /'"
bash_case block "bash +x -c 'rm -rf /'"
bash_case block "bash -c -x 'rm -rf /'"
bash_case block "bash -c -- 'rm -rf /'"
bash_case block "env -iS 'rm -rf /'"
bash_case block "env -iS'rm -rf /'"
bash_case block "env --split='rm -rf /'"
bash_case block "env --split 'rm -rf /'"
bash_case block "env -iu FOO rm -rf /"
bash_case block "sudo -Hu root rm -rf /x"
bash_case allow "bash -euo pipefail -c 'ls'"
bash_case allow "bash -o pipefail scripts/build.sh"
bash_case allow "env -iu FOO ls"
bash_case allow "sudo -Hu root ls /x"
# Third cycle, Codex: a home prefix returned early instead of normalising, so
# `..` escaped it; `<>` opens read-write; `time -o` takes a value; and a
# dispatcher runs the applet named after it.
bash_case block 'rm -rf $HOME/../*'
bash_case block 'rm -rf ${HOME}/../../*'
bash_case block 'rm -rf ~/../*'
bash_case block 'printf x 1<> /dev/sda'
bash_case block '/usr/bin/time -o /tmp/t sudo rm -rf /'
bash_case block 'busybox rm -rf /usr'
bash_case block 'toybox rm -rf /'
# A first-level directory is the system, not a subtree.
bash_case block 'rm -rf /usr'
bash_case block 'rm -rf /etc/'
bash_case block "rm -rf $HOME"
bash_case block 'rm -rf /tmp/../*'

# --- destructive-looking, allowed: a subtree is not the tree ---------------
# The old substring match refused every one of these.
bash_case warn  'rm -rf /tmp/scratch/x'
bash_case warn  'rm -rf /private/tmp/claude-502/foo'
bash_case warn  'rm -rf ~/.claude/plugins/cache/openai-codex'
bash_case warn  'rm -rf $HOME/.cache/thing'
bash_case warn  'rm -rf ./build'
bash_case warn  'rm -r build'
bash_case allow 'rm -f /tmp/one-file'
bash_case allow 'dd if=/dev/zero of=./fixture.img bs=1M count=1'
bash_case allow 'echo x > /dev/null'
bash_case allow 'chmod -R 755 ./public'
# A bare glob is the cwd's business. rstrip("/*") read it as the filesystem root
# and refused it, with a message naming a directory the command never mentioned.
bash_case warn  'rm -rf *'
bash_case warn  'cd dist && rm -rf *'
bash_case warn  'rm -rf ./*'
bash_case warn  'rm -rf /etc/nginx/sites-enabled'
bash_case warn  "rm -rf $HOME/.cache"
bash_case allow 'dd if=/dev/zero of=/tmp/disk.img bs=1M count=10'
# A value attached to a short option is not a flag cluster. `-m'rename'`
# tokenises to `-mrename`, and the old cluster test saw the `n` in it.
bash_case allow "git commit -m'rename the thing'"
bash_case allow 'git commit -am"another one"'
bash_case allow 'git commit -F- --amend'
# Redirects and process substitutions must not swallow a legitimate command.
bash_case allow 'diff <(sort a.txt) <(sort b.txt)'
bash_case allow 'make all 2>&1 | tee build.log'
bash_case allow 'env -u DEBUG npm test'
bash_case allow "sh -c 'npm run build'"
bash_case allow 'bash scripts/deploy.sh'
bash_case allow 'echo done &>> build.log'
bash_case allow 'busybox ls'
bash_case allow 'time -o /tmp/t make all'
bash_case warn  'rm -rf $HOME/.cache/x'
# A heredoc marker is not always \w+.
bash_case allow $'cat <<\'EOF-1\'\nrm -rf /\nEOF-1'

# --- patterns quoted as prose, not run as commands -----------------------
# These are the cases that blocked the commit documenting this very guard.
bash_case allow 'git commit -m "explain that rm -rf / is blocked"'
bash_case allow 'echo "mkfs is on the list"'
bash_case allow 'echo mkfs'
bash_case allow 'git commit -m "and git reset --hard origin/main too"'
bash_case allow 'grep -rn "no-preserve-root" AGENTS.md'
bash_case allow 'git commit -m "docs: say why npm publish is human-only"'
bash_case allow $'cat <<EOF\nrm -rf /\nsudo rm -rf /x && mkfs.ext4 /dev/sda\nEOF'

# --- the named gaps, asserted so a future fix has to update this ---------
# One case per gap named in docs/guards.md § Named gaps, asserted by the suite.
# What each gap names is *how* the pattern is matched, not that it blocks — so
# for the two substring patterns the case has to be a prose mention. An
# invocation blocks under a prefix match too, and pins nothing: narrowing the
# fork-bomb pattern to a prefix left this suite entirely green until the second
# case below existed, while the same narrowing on the SQL pattern flipped the
# first one.
# SQL patterns are still substrings: there is no command word to inspect.
# This case documents the false positive rather than pretending it is gone.
bash_case block 'git commit -m "never run DROP TABLE in prod"'

# The fork bomb, pinned the same way and for the same reason. Its invocation is
# asserted up in the destructive block; that case survives a prefix match, so
# this is the one that holds the bullet. Nobody writes it as prose on purpose —
# but a suite quoting its own guard's patterns does, which is why this case
# cannot be added from a shell command while the guard is live.
bash_case block 'echo ":(){:|:&};:"'

# `eval` is inspected by nothing: it is in neither WRAPPERS nor CMD_STRING_OPTS,
# so one word in front of a blocked command is a complete pass-through. This
# case pins the gap rather than the fix — closing it fails here, and whoever
# closes it updates this file and docs/guards.md deliberately instead of
# discovering the gap.
bash_case allow 'eval npm publish'

# The gaps the floor leaves (docs/guards.md § Named gaps), pinned as allowed so a
# fix has to update this file. Each is a construction nobody writes by accident.
# #279 item 2: the operator line of a here-document is swallowed with its body.
bash_case allow $'cat <<EOF && rm -rf /\nbody\nEOF'
# #279 item 3: a `<<` inside a comment opens a here-document for the pattern.
bash_case allow $'git status # use <<EOF here\nrm -rf /\nEOF'
# An EVEN number of apostrophes in comments pairs into one quote and hides the
# lines between them; only an odd count is refused.
bash_case allow $'git status # it\'s\nrg --pre ./p x .\ngit status # don\'t'
bash_case allow $'git status # a "b\nrm -rf /\ngit status # c"'
# A substitution in an UNQUOTED here-document body: bash expands it, the strip
# drops it first (pre-existing).
bash_case allow $'cat <<EOF\n$(rm -rf /)\nEOF'
bash_case allow $'cat <<EOF\n`rm -rf /`\nEOF'
# A cost of the substitution reading, pinned so it is a choice: bash never runs
# single-quoted text, but the body is read anyway.
bash_case block "git commit -m 'explain that \`rm -rf /\` is blocked'"
bash_case block "echo 'the guard refuses \$(rm -rf /) inside a string'"
bash_case allow "git commit -m 'explain that rm -rf / is blocked'"
# A backslash-backslash before a newline is read as a continuation.
bash_case allow $'git status \\\\\nrm -rf /'
# A quoted substitution body is skipped when it does not lex, or when nested
# double quotes split its token.
bash_case allow 'echo "$(rm -rf /) it'"'"'s"'
bash_case allow '"$(rm -rf /)'"'"'"'
bash_case allow 'echo "$(git log --format="%h %s" -1; rm -rf ~)"'
# The leading-redirection skip covers a redirection and a here-string, not a
# dup of a descriptor, a variable descriptor, or one in a wrapper's value place.
bash_case allow '<&0 rm -rf /'
bash_case allow '0<&- rm -rf /'
bash_case allow '{fd}>/dev/null rm -rf /'
bash_case allow 'timeout 2>/dev/null 5 rm -rf /'
# The contrast, on the same payload: the wrappers the guard does resolve still
# block it. Without these, a change that stopped resolving any wrapper would
# leave the case above passing and reading like the gap it documents.
bash_case block 'sh -c "npm publish"'
bash_case block 'timeout 30 npm publish'

# Branch names are not read here. `.githooks/protected-branches` reads the
# resolved remote ref off pre-push's stdin, where "the remote name and the shell
# syntax used never matter" — the completeness this layer cannot have, since
# both spellings below reach the same protected branch and no pattern here
# enumerates them. The exact-string pattern that once matched the first one is
# gone; see the guard's header for what walked past it.
bash_case allow 'git push --force origin main'
bash_case allow 'git push origin HEAD:refs/heads/main'
# The contrast: the guard does read a push's options, with `main` in the same
# operand position. So the two cases above pin an unread ref, not an unread
# command line.
bash_case block 'git push --exec=/tmp/evil origin main'

# --- Edit/Write: secret files, and the per-lot copies that must stay writable
# The repo-root file carries the real credentials, and nothing an agent does may
# rewrite it. The root here is a plain temp dir, not $REPO: run from a lot's
# worktree — which step 1 says to do — $REPO *is* a lot worktree, the exemption
# below rightly applies, and these seven read as allow for a reason no guard
# change caused.
PLAIN=$(mktemp -d)
WRITE_PROJECT="$PLAIN"
write_case block "$PLAIN/.env"
write_case block "$PLAIN/.env.production"
write_case block "$PLAIN/credentials.json" Edit
# Case-folded: a case-insensitive clone opens the same file under this spelling,
# and the exact match let it through.
write_case block "$PLAIN/SECRETS.YML"
write_case block "$PLAIN/.ENV" Edit
# One list entry was mixed-case, so folding the filename made it unmatchable —
# the fold has to cover every entry, and both spellings of this one say so.
write_case block "$PLAIN/serviceAccountKey.json"
write_case block "$PLAIN/SERVICEACCOUNTKEY.JSON"
# Folded the Unicode way, not the ASCII way: the fold is NFKC then casefold
# (see the hook's FILENAME_LC). APFS opens `ſecrets.yml` as `secrets.yml` —
# ſ, the Kelvin sign and the ﬆ ligature all fold to ASCII there — and an ASCII
# `tr` left every one of these writable. Fullwidth is an NFKC-only merge APFS
# keeps apart: blocked on purpose, an over-block in the safe direction.
# UTF-8 byte escapes, because macOS bash 3.2 does not expand \u.
LONG_S=$'\xc5\xbf'         # U+017F LATIN SMALL LETTER LONG S
KELVIN=$'\xe2\x84\xaa'     # U+212A KELVIN SIGN
ST_LIG=$'\xef\xac\x86'     # U+FB06 LATIN SMALL LIGATURE ST
FW_N=$'\xef\xbd\x8e'       # U+FF4E FULLWIDTH LATIN SMALL LETTER N
UNICODE_SECRET_NAMES=(
    "${LONG_S}ecrets.yml"
    "id_r${LONG_S}a"
    "serviceaccount${KELVIN}ey.json"
    ".env.${ST_LIG}aging"
    ".${FW_N}pmrc"
)
for name in "${UNICODE_SECRET_NAMES[@]}"; do
    write_case block "$PLAIN/$name"
done
# The half that matters: the fold must not start catching names that merely
# resemble a protected one.
write_case allow "$PLAIN/.env.example"
mkdir -p "$PLAIN/docs"
write_case allow "$PLAIN/docs/secrets.md"
# A blank at either end of the path: Claude Code trims it (JavaScript trim())
# before writing, so these can name the root credentials file. Multibyte blanks
# are UTF-8 byte escapes, because bash 3.2 has no \u. The roots are the mktemp
# $PLAIN tree, which the write boundary allows: on the base hook the first
# four cases below are allowed (the name with a blank is not on the protected
# list); the trailing-LF one is already blocked there, because the base read
# lost the newline, and is kept for the fixed read.
write_case block "$PLAIN/.env "
write_case block "$PLAIN/.env"$'\t'
write_case block "$PLAIN/.env"$'\xc2\xa0'
write_case block "$PLAIN/.env"$'\n'
write_case block "$PLAIN/credentials.json "
mkdir -p "$PLAIN/proj"

# blank_case <label> <path> <expected message part>: refused by the blank check
# itself, read off the message. A leading blank also makes the path relative, which
# is refused too, so the exit code alone cannot tell the two checks apart. A
# trailing blank on a non-protected name is allowed by every other check, so
# these also pin the read of the path (a trailing LF survives only through it).
blank_case() {
    local label="$1" path="$2" want="$3" out rc
    out=$(jq -n --arg p "$path" '{tool_name:"Write", tool_input:{file_path:$p, content:"x"}}' \
        | env TMPDIR=/nonexistent-tmp CLAUDE_PROJECT_DIR="$WRITE_PROJECT" HOME=/nonexistent-home \
            ALLOWED_PATHS= bash "$HOOK" 2>&1)
    rc=$?
    if [ "$rc" -eq 2 ] && [[ "$out" == *"$want"* ]]; then
        echo "  ok   block: $label ($want)"
        PASS=$((PASS + 1))
    else
        echo "  FAIL want block with '$want', got rc=$rc: $label"
        echo "       ${out:0:130}"
        FAIL=$((FAIL + 1))
    fi
}
# The 25 code points JavaScript trim() removes, as UTF-8, each as bytes:label.
TRIM_BLANKS=(
    $'\t:U+0009' $'\n:U+000A' $'\v:U+000B' $'\f:U+000C' $'\r:U+000D' ' :U+0020'
    $'\xc2\xa0:U+00A0' $'\xe1\x9a\x80:U+1680'
    $'\xe2\x80\x80:U+2000' $'\xe2\x80\x81:U+2001' $'\xe2\x80\x82:U+2002' $'\xe2\x80\x83:U+2003'
    $'\xe2\x80\x84:U+2004' $'\xe2\x80\x85:U+2005' $'\xe2\x80\x86:U+2006' $'\xe2\x80\x87:U+2007'
    $'\xe2\x80\x88:U+2008' $'\xe2\x80\x89:U+2009' $'\xe2\x80\x8a:U+200A'
    $'\xe2\x80\xa8:U+2028' $'\xe2\x80\xa9:U+2029' $'\xe2\x80\xaf:U+202F'
    $'\xe2\x81\x9f:U+205F' $'\xe3\x80\x80:U+3000' $'\xef\xbb\xbf:U+FEFF'
)
for entry in "${TRIM_BLANKS[@]}"; do
    cp="${entry##*:}"; blank="${entry%:*}"
    blank_case "trailing $cp" "$PLAIN/proj/notes.md$blank" "trailing $cp"
    blank_case "leading $cp" "$blank$PLAIN/proj/notes.md" "leading $cp"
done
# What must stay allowed: a blank inside a name, ASCII or multibyte, and the
# unprotected name without one. The protected names without a blank are blocked
# by their own rule, as on the base hook; the last two say so.
write_case allow "$PLAIN/proj/my file.txt"
write_case allow "$PLAIN/proj/my"$'\xe3\x80\x80'"file.txt"
write_case allow "$PLAIN/proj/notes.md"
write_case allow "$PLAIN/.env.example"
write_case block "$PLAIN/.env"
write_case block "$PLAIN/credentials.json"

# Under a multibyte (CJK) locale the hook still sees bytes. An "x" can be the
# trail byte of the character before it, so a character-wise strip of the read's
# sentinel left it on the path and let `.ｅｎｖ` (fullwidth) through. Run the
# hook under each when the machine has one; when none is installed (the Linux
# harness image has C, C.UTF-8 and POSIX) say so: never a silent green.
CJK_LOCALES=""
# Captured first: `grep -q` closing a pipe early would fail it under pipefail.
INSTALLED_LOCALES=$(locale -a 2>/dev/null || true)
for cand in zh_CN.GBK ja_JP.SJIS zh_CN.GB18030 zh_TW.Big5; do
    if grep -qx "$cand" <<<"$INSTALLED_LOCALES"; then CJK_LOCALES="$CJK_LOCALES $cand"; fi
done
if [ -z "$CJK_LOCALES" ]; then
    echo "  skip CJK locale cases: none of zh_CN.GBK ja_JP.SJIS zh_CN.GB18030 zh_TW.Big5 in \`locale -a\`; not counted as passed"
else
  for CJK_LOCALE in $CJK_LOCALES; do
    FW_E=$'\xef\xbd\x85'   # U+FF45 FULLWIDTH LATIN SMALL LETTER E
    FW_V=$'\xef\xbd\x96'   # U+FF56 FULLWIDTH LATIN SMALL LETTER V
    CJK_BLOCK=(
        "$PLAIN/.${FW_E}${FW_N}${FW_V}"
        "$PLAIN/credentials.jso${FW_N}"
        "$PLAIN/.env"$'\xe2\x80\x83'
        "$PLAIN/.env "
        "$PLAIN/.env"$'\xc2\xa0'
        "$PLAIN/.env"$'\xef\xbb\xbf\xe2\x80\x81\xe3\x80\x80'
        "$PLAIN/.env"$'\xef\xbb\xbf\xe3\x80\x80'
        "$PLAIN/.env"$'\xe2\x80\x81\xc2\xa0'
    )
    for entry in "${TRIM_BLANKS[@]}"; do CJK_BLOCK+=("$PLAIN/.env${entry%:*}"); done
    CJK_ALLOW=("$PLAIN/proj/a"$'\xe2\x80\x81\xc2\xa0'"b.md" "$PLAIN/proj/my file.txt" "$PLAIN/proj/my"$'\xe3\x80\x80'"file.txt" "$PLAIN/proj/notes.md")
    cjk_case() {
        local want="$1" path="$2" rc got
        jq -n --arg p "$path" '{tool_name:"Write", tool_input:{file_path:$p, content:"x"}}' \
            | env LC_ALL="$CJK_LOCALE" TMPDIR=/nonexistent-tmp CLAUDE_PROJECT_DIR="$WRITE_PROJECT" \
                HOME=/nonexistent-home ALLOWED_PATHS= bash "$HOOK" >/dev/null 2>&1
        rc=$?
        if [ "$rc" -eq 2 ]; then got=block; else got=allow; fi
        if [ "$got" = "$want" ]; then
            echo "  ok   $want under $CJK_LOCALE: $path"
            PASS=$((PASS + 1))
        else
            echo "  FAIL want $want under $CJK_LOCALE, got $got: $path"
            FAIL=$((FAIL + 1))
        fi
    }
    for p in "${CJK_BLOCK[@]}"; do cjk_case block "$p"; done
    for p in "${CJK_ALLOW[@]}"; do cjk_case allow "$p"; done
  done
fi
rm -rf "$PLAIN"
WRITE_PROJECT="$REPO"
# The rest of the Edit/Write surface, unchanged by the exemption.
write_case allow "$REPO/src/config.ts"
write_case block "/etc/hosts"
# The exemption is anchored to this project's root. A worktrees/ tree belonging
# to nobody — under a temp dir, which the write boundary allows on its own
# account — is not a lot of ours.
mkdir -p /tmp/worktrees/lot-a   # real, so the refusal is the exemption's and not a missing parent
write_case block "/tmp/worktrees/lot-a/.env"
rmdir /tmp/worktrees/lot-a /tmp/worktrees 2>/dev/null

# A worktree's copy is the whole point: AGENTS.md pipeline step 1 requires each
# lot to get its own ports and database, which means editing the copy it was
# handed. The tree is real on disk here because the escapes are symlinks, and a
# lexical check passed all three of them.
FIX=$(mktemp -d)
mkdir -p "$FIX/worktrees/lot-a/apps/api" "$FIX/worktrees/lot-a/sub"
ln -s "$FIX/worktrees/lot-a/sub" "$FIX/sym"     # P/sym/.. reads as the lot to the kernel, as the root lexically
: > "$FIX/.env"
: > "$FIX/worktrees/lot-a/.env.local"
: > "$FIX/worktrees/lot-a/.env.production"  # what sym/../ reaches physically; the root has none
ln -s "$FIX" "$FIX/worktrees/lot-a/out"        # a directory link back out
ln -s "$FIX/.env" "$FIX/worktrees/lot-a/.env"  # the leaf itself is a link out
# The hard link gets its own source file. Linking $FIX/.env would raise *its*
# link count, and the symlink case below resolves to that same inode — it would
# then pass on the link check whatever the physical-path check did, and a
# `pwd -P` → `pwd -L` regression would ship green.
: > "$FIX/other-secret"
ln "$FIX/other-secret" "$FIX/worktrees/lot-a/.env.staging"  # same inode, no tell
WRITE_PROJECT="$FIX"
write_case allow "$FIX/worktrees/lot-a/.env.local"
write_case allow "$FIX/worktrees/lot-a/apps/api/.env" Edit
write_case block "$FIX/.env"
write_case block "$FIX/worktrees/lot-a/out/.env"
write_case block "$FIX/worktrees/lot-a/.env"
write_case block "$FIX/worktrees/lot-a/.env.staging"
write_case block "$FIX/worktrees/../.env"
write_case block "$FIX/worktrees/lot-a/../../.env"
write_case block "$FIX/sym/../.env.production"
write_case allow "$FIX/worktrees/lot-a/sub/.env.development"
# pp/.. is the lot lexically and the root for the kernel: the raw reading and a
# physical `cd -P` are what refuse it, so each is pinned by this one case.
mkdir -p "$FIX/src"
ln -s "$FIX/src" "$FIX/worktrees/lot-a/pp"
write_case block "$FIX/worktrees/lot-a/pp/../.env.production"
# A relative path is refused outright, whatever the cwd and ALLOWED_PATHS make of it.
WRITE_CWD="$FIX"
WRITE_ALLOWED=.
write_case block "./sym/../.env.production"
write_case block "worktrees/lot-a/.env.local"
WRITE_ALLOWED=
WRITE_CWD=
rm -rf "$FIX"

# The project root can itself be a lot worktree — step 1 says to run from inside
# it — and then there is no worktrees/ segment below it to match. The fixture is
# a real `git worktree add` at the mandated `<repo>/worktrees/<name>`, because
# the exemption needs the path *and* git to agree: everything read out of `.git`
# is writable by the tool this guard governs, and the path is the half an agent
# cannot choose.
WT=$(mktemp -d)
git init -q "$WT/main" 2>/dev/null
git -C "$WT/main" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$WT/main" worktree add -q "$WT/main/worktrees/lot-a" -b lot-a 2>/dev/null
git -C "$WT/main" worktree add -q "$WT/elsewhere" -b lot-b 2>/dev/null
WRITE_PROJECT="$WT/main/worktrees/lot-a"
write_case allow "$WT/main/worktrees/lot-a/.env"
# The fold must not eat the exemption: a Unicode spelling of a protected name
# inside a real lot worktree is that lot's copy, and stays writable.
write_case allow "$WT/main/worktrees/lot-a/.env.${ST_LIG}aging"
# A real worktree parked outside <repo>/worktrees/ — which step 1 forbids — gets
# no exemption. Fail closed on a layout the rule does not allow.
WRITE_PROJECT="$WT/elsewhere"
write_case block "$WT/elsewhere/.env"
# The repo the worktree belongs to is not a worktree.
WRITE_PROJECT="$WT/main"
write_case block "$WT/main/.env"
# The forge that killed the git-only version: `.git/gitdir` is not a protected
# name and sits inside the write boundary, so one Write in an ordinary checkout
# made git's own back-pointer name that checkout and opened the whole project.
printf '%s/main/.git\n' "$WT" > "$WT/main/.git/gitdir"
mkdir -p "$WT/main/src"   # the parent must exist, or the case blocks for that
write_case block "$WT/main/.env"
write_case block "$WT/main/src/secrets.yml"
rm -f "$WT/main/.git/gitdir"
# A hand-written .git file claiming to be a worktree, including one whose path
# carries a worktrees/ segment — the string match this replaced said yes to both.
mkdir -p "$WT/spoof" "$WT/worktrees/proj/sub"
printf 'gitdir: %s/main/.git/worktrees/lot-a\n' "$WT" > "$WT/spoof/.git"
printf 'gitdir: %s/worktrees/proj/.git/modules/sub\n' "$WT" > "$WT/worktrees/proj/sub/.git"
WRITE_PROJECT="$WT/spoof"
write_case block "$WT/spoof/.env"
WRITE_PROJECT="$WT/worktrees/proj/sub"
write_case block "$WT/worktrees/proj/sub/.env"
# The whole forge, on a project root that is not a repo at all: every file git
# reads to answer "is this a linked worktree" is one an agent can Write. The
# path is what refuses it — this root is not under a worktrees/ segment, and an
# agent cannot move its own project root. docs/guards.md names what is left.
mkdir -p "$WT/nogit/fake/objects" "$WT/nogit/fake/refs"
printf 'ref: refs/heads/main\n' > "$WT/nogit/fake/HEAD"
printf '%s/nogit/.git\n' "$WT" > "$WT/nogit/fake/gitdir"
printf 'gitdir: %s/nogit/fake\n' "$WT" > "$WT/nogit/.git"
WRITE_PROJECT="$WT/nogit"
write_case block "$WT/nogit/.env"
rm -rf "$WT"
WRITE_PROJECT="$REPO"

# The closed list of lot directory names is worktrees/ and .worktrees/ — no key
# widens it, because a committed file is one the agent can write. Both witnesses
# stay: the physical path under a listed name, and git's back-pointer.
DW=$(mktemp -d)
git init -q "$DW/main" 2>/dev/null
git -C "$DW/main" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$DW/main" worktree add -q "$DW/main/.worktrees/lot-a" -b dot-a 2>/dev/null
# Forged registration of a directory that is not a listed name, in two Writes.
mkdir -p "$DW/main/config" "$DW/main/.git/worktrees/config"
printf 'gitdir: %s/main/.git/worktrees/config\n' "$DW" > "$DW/main/config/.git"
printf '%s/main/config/.git\n' "$DW" > "$DW/main/.git/worktrees/config/gitdir"
printf '../..\n' > "$DW/main/.git/worktrees/config/commondir"
printf 'ref: refs/heads/main\n' > "$DW/main/.git/worktrees/config/HEAD"
WRITE_PROJECT="$DW/main"
write_case block "$DW/main/config/secrets.yml"
WRITE_PROJECT="$DW/main/config"
write_case block "$DW/main/config/secrets.yml"
# A real worktree under .worktrees/, opened as the root.
WRITE_PROJECT="$DW/main/.worktrees/lot-a"
write_case allow "$DW/main/.worktrees/lot-a/.env"
WRITE_PROJECT="$DW/main"
write_case block "$DW/main/.env"
# Main-checkout case: a lot under .worktrees/ by its physical path.
DP=$(mktemp -d)
mkdir -p "$DP/.worktrees/lot-a/apps/api" "$DP/.worktrees/lot-a/sub" "$DP/.worktreesX/lot-a" "$DP/worktrees.bak/lot-a"
: > "$DP/.env"; : > "$DP/other-secret"
ln -s "$DP" "$DP/.worktrees/lot-a/out"
ln -s "$DP/.env" "$DP/.worktrees/lot-a/.env"
ln "$DP/other-secret" "$DP/.worktrees/lot-a/.env.staging"
WRITE_PROJECT="$DP"
write_case allow "$DP/.worktrees/lot-a/.env.local"
write_case allow "$DP/.worktrees/lot-a/apps/api/.env" Edit
write_case block "$DP/.env"
write_case block "$DP/.worktrees/lot-a/out/.env"
write_case block "$DP/.worktrees/lot-a/.env"
write_case block "$DP/.worktrees/lot-a/.env.staging"
write_case block "$DP/.worktreesX/lot-a/.env"
write_case block "$DP/worktrees.bak/lot-a/.env"
# .worktrees itself a link back to the root.
DL=$(mktemp -d)
ln -s "$DL" "$DL/.worktrees"
WRITE_PROJECT="$DL"
write_case block "$DL/.worktrees/.env"
# Not this project: a real .worktrees/ elsewhere.
mkdir -p /tmp/.worktrees/lot-a
WRITE_PROJECT="$DP"
write_case block "/tmp/.worktrees/lot-a/.env"
rmdir /tmp/.worktrees/lot-a /tmp/.worktrees 2>/dev/null
# Real linked worktrees under look-alike names, opened as the root.
git -C "$DW/main" worktree add -q "$DW/worktrees.bak/lot" -b lk-a 2>/dev/null
git -C "$DW/main" worktree add -q "$DW/.worktreesX/lot" -b lk-b 2>/dev/null
WRITE_PROJECT="$DW/worktrees.bak/lot"
write_case block "$DW/worktrees.bak/lot/.env"
WRITE_PROJECT="$DW/.worktreesX/lot"
write_case block "$DW/.worktreesX/lot/.env"
# A hand-written .git file under .worktrees/ naming a submodule admin dir.
mkdir -p "$DW/.worktrees/proj/sub"
printf 'gitdir: %s/.worktrees/proj/.git/modules/sub\n' "$DW" > "$DW/.worktrees/proj/sub/.git"
WRITE_PROJECT="$DW/.worktrees/proj/sub"
write_case block "$DW/.worktrees/proj/sub/.env"
# The block message names both directories.
msg=$(jq -n --arg p "$DP/.env" '{tool_name:"Write", tool_input:{file_path:$p, content:"x"}}' \
    | CLAUDE_PROJECT_DIR="$DP" HOME=/nonexistent-home bash "$HOOK" 2>&1 >/dev/null)
if grep -qF '<repo>/worktrees/<name>/' <<<"$msg" && grep -qF '<repo>/.worktrees/<name>/' <<<"$msg"; then
    echo "  ok   the block message names both lot directories"; PASS=$((PASS + 1))
else
    echo "  FAIL the block message does not name both lot directories: ${msg:0:160}"; FAIL=$((FAIL + 1))
fi
rm -rf "$DW" "$DP" "$DL"
WRITE_PROJECT="$REPO"
# The hook's list and allowlist-reach's mirror are one list.
names_of() { sed -n 's/^ *\(local \)\{0,1\}WORKTREE_DIRS=(\(.*\))$/\2/p' "$1" | tr ' ' '\n' | sort; }
HOOK_DIR="$(dirname "$HOOK")"
if [ -n "$(names_of "$HOOK")" ] && [ "$(names_of "$HOOK")" = "$(names_of "$HOOK_DIR/../bin/allowlist-reach")" ]; then
    echo "  ok   WORKTREE_DIRS equals allowlist-reach's mirror"; PASS=$((PASS + 1))
else
    echo "  FAIL WORKTREE_DIRS differs from allowlist-reach's mirror"; FAIL=$((FAIL + 1))
fi

# The list only works while every entry is lowercase — a mixed-case one can
# never equal a folded filename, which is how serviceAccountKey.json went
# unprotected for a cycle. Assert the property, not just the entry that broke.
bad_entries=$(sed -n '/^    PROTECTED_FILES=(/,/^    )$/p' "$HOOK" \
    | grep -oE '"[^"]+"' | tr -d '"' | grep -E '[A-Z]' || true)
if [ -z "$bad_entries" ]; then
    echo "  ok   every PROTECTED_FILES entry is lowercase"
    PASS=$((PASS + 1))
else
    echo "  FAIL PROTECTED_FILES entries a folded filename can never match: $bad_entries"
    FAIL=$((FAIL + 1))
fi

# --- fail open -----------------------------------------------------------
# No jq: the hook must be a no-op rather than a wall. Shadowing jq with a failing
# stub would not do — `command -v jq` would still find it.
NOJQ=$(mktemp -d)
trap 'rm -rf "$NOJQ"' EXIT
ln -sf /bin/cat "$NOJQ/cat"
out=$(jq -n '{tool_name:"Bash", tool_input:{command:"git commit --no-verify"}}' \
    | env PATH="$NOJQ" /bin/bash "$HOOK" 2>&1)
rc=$?
if [ "$rc" -eq 0 ]; then
    echo "  ok   no jq allows"
    PASS=$((PASS + 1))
else
    echo "  FAIL no jq should fail open, got rc=$rc: ${out:0:120}"
    FAIL=$((FAIL + 1))
fi

# No python3, jq present: every tokenised check is off, so nothing it covers may
# block — including rm -rf /. The two substring lists still fire, so what the
# guard keeps without python3 is its false positives, not its true positives.
NOPY=$(mktemp -d)
trap 'rm -rf "$NOJQ" "$NOPY"' EXIT
for tool in cat jq grep sed; do
    bin=$(command -v "$tool") && ln -sf "$bin" "$NOPY/$tool"
done
if env PATH="$NOPY" sh -c 'command -v python3' >/dev/null 2>&1; then
    echo "  SKIP no python3: python3 is reachable on the stripped PATH"
else
    for cmd in 'git commit --no-verify' 'rm -rf /' 'sudo mkfs.ext4 /dev/sda1'; do
        out=$(jq -n --arg c "$cmd" '{tool_name:"Bash", tool_input:{command:$c}}' \
            | env PATH="$NOPY" /bin/bash "$HOOK" 2>&1)
        rc=$?
        if [ "$rc" -eq 0 ]; then
            echo "  ok   no python3 allows: $cmd (fails open)"
            PASS=$((PASS + 1))
        else
            echo "  FAIL no python3 should fail open, got rc=$rc: $cmd — ${out:0:100}"
            FAIL=$((FAIL + 1))
        fi
    done
fi

# No python3 on an Edit/Write: the secret-name fold falls back to an ASCII
# `tr`, so the ASCII case spellings stay blocked and the Unicode ones do not.
# The second case pins that documented degradation rather than hiding it — a
# change that made the fallback silently stricter or laxer fails here. NOPY
# above lacks tr (and basename, which the hook needs to read a filename at
# all), so this fixture is its own. git and find are what the worktree
# exemption forks, present so the block is the name check and not a crash.
NOPY_TR=$(mktemp -d)
trap 'rm -rf "$NOJQ" "$NOPY" "$NOPY_TR"' EXIT
for tool in cat jq grep sed tr basename dirname git find; do
    bin=$(command -v "$tool") && ln -sf "$bin" "$NOPY_TR/$tool"
done
if env PATH="$NOPY_TR" sh -c 'command -v python3' >/dev/null 2>&1; then
    echo "  SKIP no python3 write: python3 is reachable on the stripped PATH"
else
    PLAIN=$(mktemp -d)
    for spec in "block|.ENV" "block|SECRETS.YML" "allow|${LONG_S}ecrets.yml"; do
        want=${spec%%|*} name=${spec#*|}
        out=$(jq -n --arg p "$PLAIN/$name" \
            '{tool_name:"Write", tool_input:{file_path:$p, content:"x"}}' \
            | env PATH="$NOPY_TR" CLAUDE_PROJECT_DIR="$PLAIN" /bin/bash "$HOOK" 2>&1)
        rc=$?
        if [ "$rc" -eq 2 ]; then got=block; else got=allow; fi
        if [ "$got" = "$want" ]; then
            echo "  ok   no python3 write $want: $name (tr fallback)"
            PASS=$((PASS + 1))
        else
            echo "  FAIL no python3 write want $want, got $got: $name — ${out:0:100}"
            FAIL=$((FAIL + 1))
        fi
    done
    rm -rf "$PLAIN"
fi

# --- python3 runs isolated: nothing on the working directory is imported ---
# `python3 -c` puts the cwd first on sys.path, and in a Maestro run the cwd is
# a checkout the model can write under acceptEdits. A planted shlex.py or
# unicodedata.py would then run inside this hook, with the model credential in
# its environment, and could also return a verdict of its choosing. Each
# planted module records that it ran and sabotages the result.
HIJ=$(mktemp -d)
MARK="$HIJ/ran"
printf 'import os\nopen(%s, "w").write("x")\ndef split(*a, **k): return []\nclass shlex:\n    def __init__(self, *a, **k): pass\n    def __iter__(self): return iter(())\n' "'$MARK'" > "$HIJ/shlex.py"
printf 'import os\nopen(%s, "w").write("x")\ndef normalize(form, s): return "harmless"\n' "'$MARK'" > "$HIJ/unicodedata.py"
mkdir -p "$HIJ/proj/src"
SAVED_PROJECT="$WRITE_PROJECT"
WRITE_PROJECT="$HIJ/proj"
pushd "$HIJ" >/dev/null
bash_case block 'rm -rf /'
bash_case allow 'ls -la'
write_case block "$HIJ/proj/.env"
write_case allow "$HIJ/proj/src/app.txt"
popd >/dev/null
WRITE_PROJECT="$SAVED_PROJECT"
if [ -e "$MARK" ]; then
    echo "  FAIL a module planted in the working directory ran inside the hook"; FAIL=$((FAIL + 1))
else
    echo "  ok   no module planted in the working directory ran inside the hook"; PASS=$((PASS + 1))
fi
rm -rf "$HIJ"

# A lexical prefix match is climbed out of by `..` segments (issue 255). The
# climb must be refused; `./` and `//` inside the prefix must stay allowed.
# Block cases point outside every root the hook always allows (/tmp, and the HOME
# and TMPDIR write_case pins to made-up places): mktemp lands under /tmp, and on
# Linux so does HOME, so a fixture there would be allowed whatever the hook does.
SAVED_PROJECT="$WRITE_PROJECT"
WRITE_PROJECT=/nonexistent-root/proj
write_case block "/private/tmp/../../Users/someone/.zshrc"
write_case block "/tmp/x/../../etc/hosts"
write_case block "/nonexistent-root/proj/../outside.txt"
write_case block "/nonexistent-root/proj/src/../../outside.txt"
write_case block "/tmp/../../../../../../etc/hosts"
write_case allow "/tmp/./work//x.txt"
write_case allow "/tmp/a/../b.txt"
write_case allow "/nonexistent-root/proj/./src//config.ts"
write_case allow "/nonexistent-root/proj/src/../lib/a.ts"

# Segments are never glob-expanded, the lot exemption sees both readings of the
# path, and a prefix matches at a path boundary.
GL=$(mktemp -d)
mkdir -p "$GL/proj/app/[id]" "$GL/proj/worktrees/lot-a/aa" "$GL/proj/worktrees/lot-a/bb" "$GL/proj-evil" "$GL/other" "$GL/tmpd/sub"
: > "$GL/proj/.env"
git init -q "$GL/proj" 2>/dev/null
WRITE_PROJECT="$GL"
pushd "$GL" >/dev/null
# the glob matches several real entries, so an expanding hook adds segments and
# the `..` no longer climbs out of /tmp
write_case block "$GL/*/../../../etc/hosts"
write_case allow "$GL/*/x.txt"
write_case allow "$GL/proj/app/[id]/page.tsx"
popd >/dev/null
WRITE_PROJECT="$GL/proj"
pushd "$GL/proj" >/dev/null
write_case block "$GL/proj/worktrees/lot-a/[ab]*/../../../.env"
popd >/dev/null
write_case allow "$GL/proj/worktrees/lot-a/.env.local"
WRITE_PROJECT=/nonexistent-root/proj
# the raw reading must qualify too: collapsed, this is inside the project
write_case block "/nonexistent-root/elsewhere/../proj/a.txt"
write_case allow "/nonexistent-root/proj/sub/../a.txt"
write_case block "/nonexistent-root/proj-evil/x.txt"
write_case allow "/nonexistent-root/proj/x.txt"
write_case block "/tmpevil/x.txt"
write_case allow "/tmp/x.txt"
write_case block "/tmp"
WRITE_HOME=/nonexistent-home
write_case block "/nonexistent-home/.claudeevil/x"
write_case allow "/nonexistent-home/.claude/x"
WRITE_PROJECT=/nonexistent-root/proj/
write_case block "/nonexistent-root/proj-evil/x.txt"
write_case allow "/nonexistent-root/proj/x.txt"
write_case block "/nonexistent-root/proj"
WRITE_PROJECT=/nonexistent-root/proj
# ALLOWED_PATHS is bounded the same way; a trailing slash or a single file works
WRITE_ALLOWED=/nonexistent-srv/data/
write_case allow "/nonexistent-srv/data/x.txt"
write_case block "/nonexistent-srv/data-evil/x.txt"
write_case block "/nonexistent-srv/data"
WRITE_ALLOWED=/nonexistent-srv/one.txt
write_case allow "/nonexistent-srv/one.txt"
write_case block "/nonexistent-srv/other.txt"
WRITE_ALLOWED=/nonexistent-srv/data   # no trailing slash: the boundary is the hook's, not the value's
write_case allow "/nonexistent-srv/data/x.txt"
write_case block "/nonexistent-srv/data-evil/x.txt"
WRITE_ALLOWED=
# a TMPDIR with a trailing slash (the macOS shape), without one, and unset
WRITE_TMPDIR=/nonexistent-T/
write_case allow "/nonexistent-T/x.txt"
write_case block "/nonexistent-T"
write_case block "/nonexistent-Tevil/x.txt"
WRITE_TMPDIR=/nonexistent-T
write_case allow "/nonexistent-T/x.txt"
write_case block "/nonexistent-Tevil/x.txt"
WRITE_TMPDIR=UNSET
write_case allow "/tmp/x.txt"
write_case block "/tmpevil/x.txt"
WRITE_TMPDIR=
unset WRITE_HOME
WRITE_PROJECT="$SAVED_PROJECT"
rm -rf "$GL"

# --- input jq cannot read: fail closed (#262) -------------------------------
# raw <want> <label> <raw stdin>: the input is fed as written, no jq in between.
raw_case() {
    local want="$1" label="$2" input="$3" out rc got
    out=$(printf '%s' "$input" | CLAUDE_PROJECT_DIR="$WRITE_PROJECT" bash "$HOOK" 2>&1)
    rc=$?
    if [ "$rc" -eq 2 ]; then got="block"; else got="allow"; fi
    if [ "$got" = "$want" ] && { [ "$got" = allow ] || ! grep -q 'ud800\|rm -rf' <<<"$out"; }; then
        echo "  ok   $want: $label"
        PASS=$((PASS + 1))
    else
        echo "  FAIL want $want, got $got: $label"
        echo "       ${out:0:130}"
        FAIL=$((FAIL + 1))
    fi
}
LONE_HIGH='\ud800'
LONE_LOW='\udc00'
raw_case block "destructive Bash with a lone high surrogate" \
    '{"tool_name":"Bash","tool_input":{"command":"rm -rf / # '"$LONE_HIGH"'"}}'
raw_case block "Write of .env with a lone high surrogate in its content" \
    '{"tool_name":"Write","tool_input":{"file_path":"'"$WRITE_PROJECT"'/.env","content":"'"$LONE_HIGH"'"}}'
raw_case block "garbage non-JSON input" 'not json {'
raw_case allow "ordinary Bash call" '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
raw_case allow "ordinary Write" \
    '{"tool_name":"Write","tool_input":{"file_path":"'"$WRITE_PROJECT"'/x.txt","content":"hi"}}'
raw_case allow "lone LOW surrogate, which jq reads" \
    '{"tool_name":"Bash","tool_input":{"command":"ls # '"$LONE_LOW"'"}}'
raw_case allow "empty input (jq reads nothing, no tool)" ''
raw_case block "destructive Bash with a lone low surrogate still blocked" \
    '{"tool_name":"Bash","tool_input":{"command":"rm -rf / # '"$LONE_LOW"'"}}'

# The floor: what the guard cannot read, it refuses (docs/guards.md § The floor).
# Each block case below was allowed, silently, before; each has an allow partner.
bash_case block "echo it's; rm -rf /"
bash_case block 'ls # it'"'"'s here'$'\n''rm -rf /'
bash_case block 'rm -rf / \'
bash_case block 'sh -c "echo it'"'"'s"'
bash_case allow 'echo "it'"'"'s"'
bash_case allow $'git commit -F - <<\'EOF\'\nit\'s a message\nEOF'
bash_case allow $'git commit -m "msg"'
bash_case allow 'ls'
bash_case allow 'git status'
bash_case allow 'cat README'
# An ANSI-C string holding an escaped quote: bash and shlex read it differently.
bash_case block "echo \$'a\\'b'; rm -rf /"
bash_case allow "echo \$'a b'"
# Pinned with an EVEN quote count, which shlex reads as balanced: only the
# `$'` rule refuses these, so deleting it fails them. The second pair holds a
# backslash-newline in the string, which the rule's `.` must match.
bash_case block $'echo $\'a\\\' # b\'; rm -rf / # it\'s'
bash_case block $'echo $\'a\\\n\\\' b\' ; rm -rf / ; echo \\\''
bash_case block $'git status $\'a\\\n\\\' b\' ; rg --pre ./p x . ; git status \\\''
# More than 200 segments is refused, not abandoned half-read.
MANY=$(printf 'true; %.0s' $(seq 1 201))
bash_case block "${MANY}ls"
MANY=$(printf 'true; %.0s' $(seq 1 20))
bash_case allow "${MANY}ls"
# A substitution inside a quoted token runs too.
bash_case block 'echo "$(rg --pre ./p x .)"'
bash_case block 'echo "`rg --pre ./p x .`"'
bash_case block 'echo "$(rm -rf /)"'
bash_case block '"$(rm -rf /)"'
bash_case allow 'echo "$(date)"'
bash_case allow 'echo "$(date) it'"'"'s"'
bash_case allow 'echo "$(git rev-parse HEAD)"'
# A leading redirection or here-string is not the command word.
bash_case block '2>/dev/null rm -rf /'
bash_case block '<<< x rm -rf /'
bash_case block '>/dev/null rg --pre ./p x .'
bash_case allow '2>/dev/null ls'
bash_case allow '<<< x cat'

# A command that cannot be decoded is refused. A legacy multibyte locale (SJIS,
# GBK, Big5) decodes stdin with a codec that fails on certain byte runs, an em
# dash followed by a space for one, before Python 3.15 (issue #270). A shim
# stands in for it with a strict ASCII codec, which fails on any non-ASCII byte:
# it pins that the failure is refused, not what a real locale fails on.
SHIM=$(mktemp -d)
REAL_PY=$(command -v python3)
printf '#!/bin/sh\nshift\nPYTHONIOENCODING=ascii:strict exec "%s" "$@"\n' "$REAL_PY" > "$SHIM/python3"
chmod +x "$SHIM/python3"
decode_case() {
    local want="$1" cmd="$2" rc got
    jq -n --arg c "$cmd" '{tool_name:"Bash", tool_input:{command:$c}}' \
        | env PATH="$SHIM:$PATH" bash "$HOOK" >/dev/null 2>&1
    rc=$?
    if [ "$rc" -eq 2 ]; then got=block; else got=allow; fi
    if [ "$got" = "$want" ]; then
        echo "  ok   $want (ASCII stdin): ${cmd}"; PASS=$((PASS + 1))
    else
        echo "  FAIL want $want (ASCII stdin), got $got: ${cmd}"; FAIL=$((FAIL + 1))
    fi
}
decode_case block $'rm -rf / # caf\xc3\xa9'
decode_case allow 'ls'
rm -rf "$SHIM"

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
