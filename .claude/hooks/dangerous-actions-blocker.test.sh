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
    elif printf '%s' "$out" | grep -q 'systemMessage'; then got="warn"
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
# `Bash(git fetch:*)` auto-approves every argument, so without these the
# allowlist covers arbitrary execution. Reproduced before it was fixed.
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
# AGENTS.md § Hooks: what a guard like that teaches is rewording, not compliance.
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
# Not git, and inside the mandatory surface rather than defence in depth:
# `Bash(rg:*)` is on the allowlist, so every rg form is auto-approved, and rg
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
# The value of a message option is free text, not an option. The guard firing on
# its own documentation is the failure this file exists to avoid.
bash_case allow 'git commit -m "--upload-pack=/tmp/example is blocked"'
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

echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
