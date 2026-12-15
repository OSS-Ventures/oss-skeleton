#!/bin/bash
# PreToolUse hook — block destructive or out-of-bounds actions.
# Exit 0 = allow, exit 2 = block (stderr is shown to the agent).
#
# Register in .claude/settings.json under PreToolUse, matcher "Bash|Edit|Write".
#
# This is the belt to the Git hooks' braces: protected branches are enforced in
# `.githooks/` because Git covers every client, not just an agent session. Do not
# re-implement branch parsing here — shell syntax makes it incomplete by
# construction. The same goes for a force-push to `main`: `.githooks/pre-push`
# refuses every push to a protected branch, forced or not, so there is no
# pattern for it here. (There was one. It matched the exact string
# `git push --force origin main` and nothing else — `-f`, `--force-with-lease`,
# and flags after the refspec all walked past it.)
#
# Fails OPEN when jq is missing: a broken guard must not brick the session.
# When python3 is missing the tokenised checks below are off and a systemMessage
# says so; the two substring lists still apply, which means that without python3
# the guard keeps its false positives and loses its true ones.
#
# Bash commands are tokenised with shlex, split into segments, and each check
# reads the command word and its operands. The command word is found past shell
# keywords (`then`, `do`), assignments, and wrappers with their options (`sudo -u
# x`, `env -i`, `timeout 5`, `nice -n 10`). An option whose value is a command
# string — `env -S '"'"'rm -rf /'"'"'`, `sh -c '"'"'…'"'"'` — is re-lexed and checked in its own
# right: skipping it as an opaque value is a complete pass-through, which is what
# `env -S` was until a third review cycle found it. That is the difference between
# refusing `rm -rf /` and refusing `rm -rf /tmp/build`, or between
# `mkfs.ext4 /dev/sdb` and `echo mkfs`. An earlier version claimed to match at
# the command position and actually matched substrings per segment, so every
# `rm -rf` on an absolute path was refused, including the scratch directory. Its
# first tokenised rewrite took the first token of a segment as the command, so
# `cd /tmp⏎rm -rf /` and `sudo mkfs.ext4 /dev/sda1` walked through; both
# reviewers caught it, and both shapes are in the suite now.
#
# Two things stay substrings on the whole command, named so a future fix has to
# update the suite: the SQL patterns (`DROP TABLE` arrives inside a client's
# argument or a heredoc, where there is no command word — so a commit message
# mentioning it is still refused, and `git commit -F <file>` is the way
# through), and the fork bomb, which nobody writes as prose.
#
# Self-test: bash .claude/hooks/dangerous-actions-blocker.test.sh

INPUT=$(cat)
command -v jq >/dev/null 2>&1 || exit 0

# Fail CLOSED when jq cannot read the input at all (a lone high surrogate escape
# makes jq refuse the whole document; an empty TOOL_NAME then exited 0 for every
# tool). Distinct from the fail-open above, which is a missing jq. The message
# names no input.
TOOL_NAME=$(echo "$INPUT" | jq -r '.tool_name // empty') || {
    echo "BLOCKED: dangerous-actions-blocker: the jq call failed, it could not parse its input or could not run (fail closed)" >&2
    exit 2
}
TOOL_INPUT=$(echo "$INPUT" | jq -c '.tool_input // {}')

# === BASH ===
if [[ "$TOOL_NAME" == "Bash" ]]; then
    COMMAND=$(echo "$TOOL_INPUT" | jq -r '.command // empty')

    # Substrings, and a named gap — see the header.
    RAW_PATTERNS=(
        "DROP DATABASE"
        "DROP TABLE"
        "TRUNCATE TABLE"
        ":(){:|:&};:"          # fork bomb
    )
    for pattern in "${RAW_PATTERNS[@]}"; do
        if [[ "$COMMAND" == *"$pattern"* ]]; then
            echo "BLOCKED: dangerous command detected: '$pattern'" >&2
            exit 2
        fi
    done

    if ! command -v python3 >/dev/null 2>&1; then
        echo '{"systemMessage": "dangerous-actions-blocker: python3 is not on PATH, so the tokenised checks are off (fail open). Only the SQL and fork-bomb substrings still apply."}'
        exit 0
    fi

    # `-I` (isolated) on every python3 in this hook: plain `-c` puts the cwd
    # first on sys.path, and in a Maestro run the cwd is a checkout the model
    # can write, so a planted shlex.py or unicodedata.py would run here with the
    # model credential in the environment and pick the verdict. The suite
    # plants both and pins that neither runs.
    REASON=$(printf '%s' "$COMMAND" | python3 -I -c '
import os, re, shlex, sys

try:
    cmd = sys.stdin.read()
except UnicodeDecodeError:           # a legacy multibyte locale (issue #270)
    print("the command cannot be decoded in this locale and is refused"); sys.exit(0)
UNREADABLE = ("the command could not be read (an unbalanced quote, for example an apostrophe "
              "in a comment, or a trailing backslash); rewrite it: drop the apostrophe, use "
              "`git commit -F <file>`, or put the commands in a script")
# bash reads a backslash-quote inside $\x27...\x27 as a quote; shlex does not
if re.search(r"\$\x27(?:[^\x27\\]|\\.)*\\\x27", cmd, re.S):   # re.S: a backslash-newline
    print(UNREADABLE); sys.exit(0)
# Heredoc bodies are prose: drop everything after <<MARKER up to the MARKER line.
cmd = re.sub(r"<<-?\s*[\x27\"]?([\w.-]+)[\x27\"]?.*?^\s*\1\s*$", " ", cmd,
             flags=re.S | re.M)
# A newline ends a command the way `;` does. shlex would swallow it as whitespace
# and glue two lines into one segment, so make it a separator first. A
# backslash-newline is a continuation and disappears.
cmd = cmd.replace("\\\n", " ")
cmd = re.sub(r"[\r\n]+", " ; ", cmd)

# punctuation_chars splits ; | & ( ) < > and the backtick into their own tokens,
# so `cd /tmp;rm`, `echo x >/dev/sda` and a backtick substitution come apart.
# Quoted text stays one token, which is how a message or an echo argument never
# reaches a command position. A mid-word # is literal in bash; only shlex thinks
# it opens a comment, so comments are off.
PUNCT = "();<>|&`"
lexer = shlex.shlex(cmd, posix=True, punctuation_chars=PUNCT)
lexer.whitespace_split = True
lexer.commenters = ""
try:
    tokens = list(lexer)
except ValueError:
    print(UNREADABLE); sys.exit(0)   # what the guard cannot read it refuses

# Every write-capable redirect. `<>` opens read-write, and `1<>` carries its fd
# in the same token — anything not listed here falls through is_separator into
# being a separator, which is how `&>>` split the disk check in two.
REDIRECTS = {">", ">>", "&>", "&>>", ">&", ">|", ">>&", "<>",
             "1>", "2>", "1>>", "2>>", "1<>", "2<>", "0<>", "1>&", "2>&"}

def is_separator(t):
    # Runs of punctuation merge into one token (`);`, `<(`), so test the
    # characters: anything made of punctuation that is not purely a redirect
    # ends a segment. A process substitution `<(cmd)` runs cmd, so `<(` counts.
    return (bool(t) and set(t) <= set(PUNCT) and t not in REDIRECTS
            and bool(set(t) & set("();|&`")))

def split(tokens):
    segments, current = [], []
    for t in tokens:
        if is_separator(t):
            segments.append(current); current = []
        else:
            current.append(t)
    segments.append(current)
    return segments

def relex(text, strict=True):
    """A command carried inside a string: `env -S '"'"'rm -rf /'"'"'`, `sh -c '"'"'…'"'"'`.
    Skipping it as an opaque option value is a complete pass-through, so lex it
    and hand back its segments."""
    lx = shlex.shlex(text, posix=True, punctuation_chars=PUNCT)
    lx.whitespace_split = True
    lx.commenters = ""
    try:
        return split(list(lx))
    except ValueError:
        if strict:
            print(UNREADABLE); sys.exit(0)
        return []                    # a crude $( ) cut that is no command: not a refusal

segments = split(tokens)

def block(reason):
    print(reason); sys.exit(0)

warn = False   # a recursive delete that is allowed but worth a second look

HOME = os.path.expanduser("~").rstrip("/")

def is_protected(path):
    """/, the home directory, or a first-level directory such as /usr — never a
    subtree. A bare * or a relative path is the cwd'"'"'s business. A home prefix is
    expanded to its real path FIRST: `$HOME/../*` is every sibling home, and
    returning early on the prefix let it through."""
    for prefix in ("${HOME}", "$HOME", "~"):
        if path == prefix or path.startswith(prefix + "/"):
            path = HOME + path[len(prefix):]
            break
    if not path.startswith("/"):
        return False
    p = re.sub(r"^/+", "/", os.path.normpath(path.rstrip("*") or "/"))
    return p == "/" or p == HOME or p.count("/") == 1

def is_recursive(flags):
    return any(f == "--recursive"
               or (not f.startswith("--") and ("r" in f[1:] or "R" in f[1:]))
               for f in flags)

BLOCK_DEVICE = re.compile(r"/dev/(sd|hd|vd|xvd|nvme|disk|rdisk|mmcblk|md|dm-|mapper/|loop|nbd|zd)")
PUBLISH = {("npm", "publish"), ("pnpm", "publish"), ("yarn", "publish"),
           ("cargo", "publish"), ("twine", "upload"), ("gem", "push")}
# -n means --no-verify for commit and for am (git am -h). For push it means
# --dry-run and for merge --no-stat, so it is not on those.
# The long form is matched by PREFIX, for the same reason GIT_CMD_OPTS below is:
# git accepts any unambiguous abbreviation, and `git commit --no-veri` skips the
# hook exactly as `--no-verify` does — measured on git 2.50.1, in a throwaway
# repo with a pre-commit that exits 1. An exact-equality match let it straight
# through. That is defence in depth on a command that skips hooks: this repo
# does not allowlist `git commit`, so it prompts, and it is inside the
# completeness target .claude/rules/skeleton-hooks.md defines only in a project whose
# allowlist grants it. Prefixes git itself rejects as ambiguous (`--no-v`,
# shared with `--no-verbose`) are blocked too. That over-blocks only strings
# that do not work, the harmless direction.
HOOKED = {"commit": {"--no-verify", "-n"}, "push": {"--no-verify"},
          "merge": {"--no-verify"}, "rebase": {"--no-verify"},
          "am": {"--no-verify", "-n"}}
# Per hooked subcommand that has -n, the short options that take a value: in a
# cluster, everything after one is that value, not more flags — a quoted
# `-m` message stuck to its option tokenises to `-mrename`. `-3` is an am flag,
# so a digit does not end a cluster; anything else that is not alphanumeric does.
HOOKED_VALUE_SHORTS = {"commit": set("mFCctSu"), "am": set("CpS")}
# Per hooked subcommand, the free-text options that consume the NEXT token as
# their value, so that token is a message and not an option: git commits
# `git commit -m --no-veri` with that subject. Minus
# what is not a separate value here: -S/--gpg-sign takes its key stuck or not at
# all, and -m is a boolean for am and rebase. Skipping one of those would read
# the option after it as a value, which fails open.
HOOKED_TEXT_OPTS = {
    "commit": {"-m", "--message", "-F", "--file", "-C", "--reuse-message",
               "-t", "--template", "--author", "--date"},
    "merge": {"-m", "--message", "-F", "--file"},
}


def hooked_match(sub, t):
    for opt in HOOKED[sub]:
        if t == opt:
            return opt
        if opt.startswith("--") and t.startswith("--no-") and opt.startswith(t):
            return opt
    return None


# Probed against git 2.50: the global options taking a SEPARATE value. This
# table has to match the way git parses its own options, because one missing
# from it has its VALUE misread as the subcommand — which is how
# `git --attr-source HEAD -c alias.pwn=...` reached an alias that runs a
# command, with the scan window below collapsed to nothing.
GIT_OPTS_WITH_VALUE = {"-c", "-C", "--git-dir", "--work-tree", "--namespace",
                       "--attr-source", "--config-env", "--shallow-file"}
# The subcommands after which `-c` is git CONFIG. Everywhere else after a
# subcommand it is that subcommand’s own option, so it is not config and is not
# scanned. Stated this way round because the set is one entry and measurable,
# where its inverse was thirteen and was wrong. Thirteen git subcommands take a
# `-c` of their own on git 2.50.1, and `log`/`show`/`diff` take it for combined
# diffs without documenting it; the command that enumerates them is in
# the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md), because it contains apostrophes and this comment lives in
# a single-quoted shell string. Of all of them only `clone` means config
# (`-c, --config <key=value>`), applied per git-clone(1) "immediately after the
# repository is initialized, but before the remote history is fetched" — early
# enough for core.sshCommand, alias.* and protocol.ext.allow to execute.
#
# The version that listed the exempt side instead refused twelve ordinary
# commands, three of them (`git log -c`, `git show -c`, `git diff -c`) under
# prefixes .claude/settings.json auto-approves, which is the rewording-not-
# compliance failure docs/guards.md § Why the hooks are few and tokenised names. The command that produces that
# figure is in the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) — pointed at rather than repeated,
# because this comment lives in a single-quoted shell string and the command
# contains apostrophes, and because a figure copied into three files was
# already wrong in two of them. It also failed OPEN, because a
# global option missing from the table above has its value read as the
# subcommand, and an attacker chose a value that landed in the exempt set.
SUB_C_IS_CONFIG = {"clone"}
# Git options whose value is a command git executes. `git fetch
# --upload-pack="touch X; git-upload-pack" ./repo` runs it — reproduced. Any
# allowlist entry broad enough to cover `git fetch <args>` therefore covers
# arbitrary execution unless this is checked here. That entry was narrowed to the
# exact `git fetch` forms on 2026-11-05; the block stays as defence in depth for a
# project that re-adds it to its Claude allowlist. Codex has no hook: nothing stands
# behind a Codex allow of these.
GIT_CMD_OPTS = {"--upload-pack", "--receive-pack", "--exec"}
# The same shape outside git. `Bash(rg:*)` was on the allowlist and is no longer
# (2026-11-05), so these are now defence in depth for a project that re-adds it to
# its Claude allowlist. Codex has no hook: nothing stands behind a Codex allow of
# these. .claude/bin/allowlist-reach still probes them.
RG_CMD_OPTS = {"--pre", "--hostname-bin"}
# The options rg consumes a VALUE for, so a --pre in a value position is an
# operand and not the executable option. The ripgrep manual names `rg -e -foo`
# and `rg -- -foo` as THE two ways to search for a dash-leading pattern, and
# this guard refused both: an ordinary literal search, blocked, which is the
# guard-fires-on-prose failure named in docs/guards.md
# (§ Why the hooks are few and tokenised). Measured on ripgrep
# 14.1.1 over every line of its own help that declares a value:
#
#   rg --help | grep -oE "^    (-[A-Za-z] [A-Z_]+, )?--[a-z-]+=[A-Z]"
#
# 14 short and 35 long. Over-listing here would skip a real --pre, so the set
# is what that command printed and nothing added by hand.
RG_OPTS_WITH_VALUE = {
    "-A", "-B", "-C", "-E", "-M", "-T", "-d", "-e", "-f", "-g", "-j", "-m",
    "-r", "-t",
    "--after-context", "--before-context", "--color", "--colors", "--context",
    "--context-separator", "--dfa-size-limit", "--encoding", "--engine",
    "--field-context-separator", "--field-match-separator", "--file",
    "--generate", "--glob", "--hostname-bin", "--hyperlink-format", "--iglob",
    "--ignore-file", "--max-columns", "--max-count", "--max-depth",
    "--max-filesize", "--path-separator", "--pre", "--pre-glob",
    "--regex-size-limit", "--regexp", "--replace", "--sort", "--sortr",
    "--threads", "--type", "--type-add", "--type-clear", "--type-not",
}
# `git -c <key>=<value>` is an ALLOWLIST, not a blocklist, and that inversion is
# the point. Three rounds of review enumerated dangerous keys and three times the
# enumeration was incomplete: --upload-pack, then core.sshCommand and alias.X,
# then core.fsmonitor, pager.<cmd> and a bare protocol.allow. Every one was
# reproduced running a command. git config has too many keys naming a program to
# list, and a blocklist fails open on the one nobody thought of.
#
# So only keys that cannot name a program pass, and anything else is refused with
# a message telling the agent to ask. The failure direction is now a human
# answering a question instead of a command running unseen. Widen the list when a
# legitimate key is refused: two lines, and it leaves a trace in the diff, which
# the reverse never did.
GIT_CFG_SAFE = re.compile(
    r"^(user\.(name|email)"
    r"|advice\..+|color\..+"
    r"|core\.(autocrlf|safecrlf|filemode|ignorecase|quotepath|longpaths|precomposeunicode|bare|logallrefupdates)"
    r"|commit\.gpgsign|tag\.(gpgsign|forcesignannotated|sort)"
    r"|push\.(default|autosetupremote|followtags)"
    r"|pull\.(rebase|ff)|rebase\.(autostash|abbreviatecommands)"
    r"|fetch\.(prune|prunetags|parallel)|merge\.ff"
    r"|log\.(date|decorate|showsignature)|status\.(short|branch|showuntrackedfiles)"
    r"|init\.defaultbranch|gc\.auto|safe\.directory"
    r"|diff\.(noprefix|mnemonicprefix|algorithm)|apply\.whitespace"
    r"|submodule\.recurse|checkout\.defaultremote)$",
    re.I)

KEYWORDS = {"if", "then", "else", "elif", "do", "while", "until", "coproc",
            "builtin", "{", "}", "!", "$"}
# wrapper -> the wrapper'"'"'s own options that take a separate value. A
# `--opt=value` form is one token and needs no entry.
# option -> its value is a command string, re-lexed rather than skipped
CMD_STRING_OPTS = {
    "env": {"-S", "--split-string"},
    "sh": {"-c"}, "bash": {"-c"}, "zsh": {"-c"}, "dash": {"-c"}, "ksh": {"-c"},
}
SHELLS = {"sh", "bash", "zsh", "dash", "ksh"}
WRAPPERS = {
    "env": {"-u", "--unset", "-C", "--chdir"},
    "command": set(), "exec": {"-a"}, "nohup": set(),
    "time": {"-o", "--output", "-f", "--format", "-a", "--append"},
    "sudo": {"-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt",
             "-C", "--close-from", "-D", "--chdir", "-r", "--role", "-t", "--type",
             "-T", "--command-timeout", "-U", "--other-user"},
    "doas": {"-u", "-C"},
    "nice": {"-n", "--adjustment"},
    # A dispatcher runs the applet named after it: `busybox rm -rf /usr` is `rm`.
    "busybox": set(), "toybox": set(),
    "ionice": {"-c", "--class", "-n", "--classdata", "-p", "--pid"},
    "stdbuf": {"-i", "--input", "-o", "--output", "-e", "--error"},
    "timeout": {"-s", "--signal", "-k", "--kill-after"},
    "xargs": {"-n", "--max-args", "-I", "--replace", "-L", "--max-lines", "-P",
              "--max-procs", "-d", "--delimiter", "-s", "--max-chars", "-a",
              "--arg-file", "-E", "--eof"},
}

def scan_options(name, seg, i, nested):
    """Walk the options after wrapper `name` (at seg[i-1]), re-lexing each command
    string into `nested` and skipping each value, whatever the cluster: a shell
    takes `c` anywhere in a cluster (`-lc`, `-euo pipefail -c`, `+x -c`) and then
    the first word that is not an option; `env` takes `S` in a cluster or a prefix
    of `--split-string`; a wrapper value letter takes the rest of its cluster or
    the next word (`env -iu FOO`, `sudo -Hu root`). Returns the next index."""
    shell = name in SHELLS
    starts = ("-", "+") if shell else ("-",)
    value_letters = {o[1] for o in WRAPPERS.get(name, set()) if len(o) == 2}
    c_seen = False
    while i < len(seg) and seg[i][:1] in starts:
        opt = seg[i]
        i += 1
        if opt == "--":
            break
        if opt.startswith("--"):
            head, eq, val = opt.partition("=")
            if name == "env" and len(head) >= 3 and "--split-string".startswith(head):
                text = val if eq else (seg[i] if i < len(seg) else "")
                i += 0 if eq else 1
                nested.extend(relex(text))
            elif not eq and (head in WRAPPERS.get(name, set())
                             or (shell and head in ("--rcfile", "--init-file", "--emulate"))):
                i += 1
            continue
        letters = opt[1:]
        for k, ch in enumerate(letters):
            rest = letters[k + 1:]
            if name == "env" and ch == "S":
                text = rest if rest else (seg[i] if i < len(seg) else "")
                i += 0 if rest else 1
                nested.extend(relex(text))
                break
            if shell and ch in "oO":
                i += 1                   # the option name is the next word
            elif shell and ch == "c":
                c_seen = True
            elif not shell and ch in value_letters:
                i += 0 if rest else 1
                break
    i = min(i, len(seg))
    if c_seen and i < len(seg):
        nested.extend(relex(seg[i]))
        i += 1
    return i

def command_at(seg, nested):
    """Index of the real command word, past keywords, assignments, and wrappers
    with their options; and whether a privilege wrapper was crossed. Any option
    whose value is a command string is appended to `nested` to be checked in its
    own right rather than skipped over."""
    i, privileged = 0, False
    while i < len(seg):
        t = seg[i]
        # A leading redirection or here-string is not the command word.
        if t and set(t) <= set("<>&|"):
            i += 2
            continue
        if t.isdigit() and i + 1 < len(seg) and set(seg[i + 1]) <= set("<>&|"):
            i += 1
            continue
        if t in KEYWORDS or ("=" in t and not t.startswith("-")):
            i += 1
            continue
        name = t.rsplit("/", 1)[-1]
        strings = CMD_STRING_OPTS.get(name, set())
        if name not in WRAPPERS and not strings:
            break
        privileged = privileged or name in ("sudo", "doas")
        i += 1
        i = scan_options(name, seg, i, nested)
        if name == "timeout":
            i += 1                   # the duration
        if name in strings or (strings and name not in WRAPPERS):
            break                    # a bare `sh script.sh` is not ours to read
    return i, privileged

# Subcommands that run another program: what they run is a command in its own right.
RUNNERS = {"exec", "x", "dlx"}
RUNNER_WORDS = {"npx", "bunx"}
RUNNER_HOSTS = {"npm", "pnpm", "yarn", "bun"}
CALL_OPTIONS = {"-c", "--call"}
# Subcommands that take a script name or a command line after them, so a `--` after
# one passes the rest on instead of naming a verb.
PASS_ON_SUBS = {"run", "run-script", "test", "start", "install", "exec", "dlx"}
# pnpm and yarn take a bare script name, and these flags take no value (for npm, -w
# names a workspace), so the word after one is the script, not the value of the flag.
BARE_SCRIPT_FLAGS = {"-r", "--recursive", "--silent", "-s", "--parallel", "-w",
                     "--workspace-root", "--if-present", "--stream", "--no-bail"}
BARE_SCRIPT_HOSTS = {"pnpm", "yarn"}

SCOPED_VERSION = re.compile(r"^(@[^/@]+/[^/@]+)@.*$")

def unversioned(word):
    """`npm@10` is npm and `@scope/npm@1` is `@scope/npm`: the program a runner fetches
    may carry a version suffix."""
    scoped = SCOPED_VERSION.match(word)
    if scoped:
        return scoped.group(1)
    return word.split("@", 1)[0] if "@" in word[1:] and not word.startswith("@") else word

def runner_commands(word, rest):
    """The commands `npx`, `bunx`, `npm exec`, `pnpm exec|dlx` and `bun x` run, as
    segments to check in their own right: the one starting at the program word, which
    is the first non-option word after the runner (or the second, past the value of an
    option such as `-p <pkg>`, or the one after a `--`), and every `-c` or `--call`
    command line. Later words are arguments of that program, not commands."""
    if word in RUNNER_WORDS:
        tail = rest
    elif word in RUNNER_HOSTS:
        at = next((k for k, t in enumerate(rest) if t in RUNNERS), None)
        if at is None:
            return []
        tail = rest[at + 1:]
    else:
        return []
    found, starts = [], []
    for k, t in enumerate(tail):
        if t in CALL_OPTIONS and k + 1 < len(tail):
            found.extend(relex(tail[k + 1], strict=False))
        elif t.startswith("--call="):
            found.extend(relex(t[len("--call="):], strict=False))
        if t == "--" and k + 1 < len(tail):
            starts.append(k + 1)
        elif t and not t.startswith("-") and len(starts) < 2:
            starts.append(k)
    for k in sorted(set(starts)):
        found.append([unversioned(tail[k])] + tail[k + 1:])
    found.extend(publish_forms(tail))
    return found

def publish_forms(tail):
    """The publish commands a runner tail names: a publisher word (`npm`, `npm@10`,
    `@scope/npm`) followed anywhere later by its verb. A runner reads only its first
    two non-option words and option values count as words, so `npx --registry r
    --cache c npm publish` hides the program past the start scan; only publish forms
    are refused here, so `npx tsx s.ts pkill node` stays allowed."""
    forms = []
    for k, t in enumerate(tail):
        word = unversioned(t).rsplit("/", 1)[-1]
        for verb in sorted({v for w, v in PUBLISH if w == word}):
            if verb in tail[k + 1:]:
                forms.append([word, verb])
    return forms

def publishes(word, rest):
    """True when a word of `rest` that is not an option, before `--`, is the verb
    PUBLISH pairs with `word`: finding the subcommand by skipping option values
    misses every option this list does not know (`npm --registry <url> publish`)."""
    verbs = {v for w, v in PUBLISH if w == word}
    seen, after_option = False, False
    for t in rest:
        # `npm -- publish` still runs publish, so `--` ends the scan only once a
        # subcommand word has gone by (`npm run build -- publish` passes it on). A
        # word right after an option may be the value of that option, not a subcommand.
        if t == "--" and seen:
            return False
        if not t.startswith("-"):
            if t in verbs:
                return True
            if not after_option or t in PASS_ON_SUBS:
                seen = True
        after_option = (t.startswith("-") and t != "--" and "=" not in t
                        and not (word in BARE_SCRIPT_HOSTS and t in BARE_SCRIPT_FLAGS))
    return False

def bundles_n(sub, t):
    for c in t[1:]:
        if c == "n":
            return True
        if c in HOOKED_VALUE_SHORTS[sub] or not c.isalnum():
            return False
    return False

def kill_targets(rest):
    """The PIDs and groups `kill <rest>` signals: its first dash word is the signal
    (`kill -1 4321` sends HUP to 4321), `-s`/`-n` take one, and after `--` or a
    signal every word is a target, `-<pgid>` included."""
    targets, signalled, k = [], False, 0
    while k < len(rest):
        t = rest[k]
        if t == "--":
            return targets + rest[k + 1:]
        if t in ("-s", "-n") and not signalled:
            signalled, k = True, k + 2
            continue
        if t.startswith("-") and not signalled and not targets:
            signalled, k = True, k + 1
            continue
        targets.append(t)
        k += 1
    return targets

queue, seen = list(segments), 0
while queue:
    seg = queue.pop(0)
    seen += 1
    if seen > 200:
        block("more than 200 command segments: split the command")
    # A redirection onto a disk device is destructive whatever the command is.
    for j, t in enumerate(seg):
        if t in REDIRECTS and j + 1 < len(seg) and BLOCK_DEVICE.match(seg[j + 1]):
            block("redirecting onto %s overwrites a disk" % seg[j + 1])

    # A $( ) or backtick body inside a token (a quoted substitution) runs too. The
    # cut is crude (a `$(date)` followed by prose), so a body that does not lex is skipped.
    for t in seg:
        for body in re.findall(r"\$\((.*)", t) + re.findall(r"`([^`]*)", t):
            queue.extend(relex(body, strict=False))
    nested = []
    i, privileged = command_at(seg, nested)
    queue.extend(nested)
    if i >= len(seg):
        continue
    word = seg[i].rsplit("/", 1)[-1]
    rest = seg[i + 1:]
    flags = [t for t in rest if t.startswith("-")]
    operands = [t for t in rest if not t.startswith("-")]

    if word == "rm":
        if privileged:
            block("sudo rm: deleting as root is a human'"'"'s job")
        if "--no-preserve-root" in flags:
            block("rm --no-preserve-root")
        if is_recursive(flags) and any(is_protected(p) for p in operands):
            block("rm -r on /, on the home directory, or on a first-level directory")
        warn = warn or is_recursive(flags)
    if word in ("rmdir", "unlink"):
        warn = True
    if word == "chmod" and is_recursive(flags) and any(is_protected(p) for p in operands):
        block("chmod -R on /, on the home directory, or on a first-level directory")
    if word == "dd" and any(t.startswith("of=") and BLOCK_DEVICE.match(t[3:]) for t in rest):
        block("dd onto a disk device")
    if word.startswith("mkfs"):
        block("%s formats a filesystem" % word)
    # A kill aimed by name or at every process reaches whatever else runs on the
    # machine, the test runs of other sessions included. Explicit PIDs and
    # process groups only (docs/guards.md § Killing a process).
    if word in ("pkill", "killall", "killall5", "skill"):
        block("%s kills by name pattern, which reaches the processes of other sessions: "
              "kill an explicit PID or process group" % word)
    # A computed target is refused: quoted, `"$((-1))"` stays one token; unquoted,
    # the lexer splits at the paren, leaving a target that ends in `$` — which
    # `$(pgrep …)`, a kill by pattern, leaves too.
    targets = kill_targets(rest)
    if word == "kill" and any(re.fullmatch(r"-0*1", t) or t.endswith("$") or "$(" in t or "$[" in t or "`" in t
                              for t in targets):
        block("kill -1, or a target computed by the shell, may signal every process you own, "
              "those of other sessions included: kill an explicit PID or process group")

    # Publishing is outward-facing and hard to reverse — human-only.
    if publishes(word, rest):
        block("%s publishes a package. Ask the human; do not run it." % word)
    queue.extend(runner_commands(word, rest))

    # ripgrep runs a program too, and `Bash(rg:*)` (since removed from the
    # Claude allowlist, kept here as defence in depth) auto-approved every form of
    # it: `rg --pre <script> <pattern> <file>` executes the script once per file
    # searched, and --hostname-bin is the same shape. Reproduced executing on
    # ripgrep 14.1.1. Exact names, not prefixes — unlike git, rg refuses
    # abbreviations, measured with:
    #
    #   for f in --pre --pr --hostname-bin --hos; do rg $f /bin/echo x y; done
    #
    # which leaves --pre-glob, a different option that runs nothing, allowed.
    if word == "rg":
        i2 = 0
        while i2 < len(rest):
            t2 = rest[i2]
            if t2 == "--":
                break                # everything after is an operand
            head = t2.split("=", 1)[0]
            if head in RG_CMD_OPTS:
                block("rg %s names a program ripgrep executes (.claude/rules/skeleton-hooks.md). "
                      "Ask the human, or use rg without it." % head)
            # Skip what this option consumes, so the next token is read as a
            # value and not as an option. `--pre=x` consumes nothing further.
            i2 += 2 if head in RG_OPTS_WITH_VALUE and "=" not in t2 else 1
        continue

    if word != "git":
        continue

    # An option whose value git runs. Blocked rather than re-lexed: there is no
    # legitimate use of one in this repo, and `git-upload-pack` on the end of the
    # string is what makes the payload work while looking ordinary.
    #
    # Matched by PREFIX, because git accepts any unambiguous abbreviation of a
    # long option: `git fetch --upl=<cmd> <repo>` runs <cmd>, verified, and so do
    # --uplo and --uploa. Three characters is where ambiguity stops (`--up` is
    # rejected), so that is the floor.
    for j, t in enumerate(rest):
        name = t.split("=", 1)[0]
        if not name.startswith("--") or len(name) < 5:
            continue
        # No value means nothing for git to run; it errors out instead.
        if "=" not in t and j + 1 >= len(rest):
            continue
        for full in GIT_CMD_OPTS:
            if full.startswith(name):
                block("git %s abbreviates %s, whose value git runs as a command "
                      "(.claude/rules/skeleton-hooks.md)" % (name, full)
                      if name != full else
                      "git %s runs its value as a command (.claude/rules/skeleton-hooks.md)" % full)

    # The subcommand is the first token that is neither an option nor the value
    # of one — `git -c user.name=x commit` is still a commit.
    sub, j = None, 0
    while j < len(rest):
        t = rest[j]
        if t in GIT_OPTS_WITH_VALUE:
            j += 2; continue
        if t.startswith("-"):
            j += 1; continue
        sub = t; break
    # Which tokens count as config: everything at global position, i.e. before
    # the subcommand, plus everything after it only for SUB_C_IS_CONFIG. The
    # suite carries both directions, because a fix for a false positive is
    # exactly where a false negative gets introduced — that has happened twice
    # here, once in each direction.
    scanned = list(rest[:j]) if sub is not None else list(rest)
    if sub is not None and sub in SUB_C_IS_CONFIG:
        scanned += rest[j + 1:]

    # The hooks exist for a reason (AGENTS.md pipeline step 7).
    # `git -c core.hooksPath=…` disables every hook without any flag on the
    # subcommand, so it is checked before the subcommand is even found.
    for k, t in enumerate(scanned):
        cfg = None
        name = t.split("=", 1)[0]
        if t.startswith("-c") and len(t) > 2:
            cfg = t[2:]
        elif t == "-c" and k + 1 < len(scanned):
            cfg = scanned[k + 1]
        # `--config` is the same option spelled long, and git accepts any
        # unambiguous abbreviation. Measured on git 2.50.1 rather than reasoned
        # about: `git clone --co=<key>=<value>` parses and executes, because an
        # `=` drops boolean candidates such as --checkout from the candidate
        # set, while `--c=` is the one git calls ambiguous. So the floor is
        # three, and the earlier floor of five let `--co=` through — reproduced
        # running a command.
        elif len(name) >= 3 and ("--config".startswith(name)
                                 or "--config-env".startswith(name)):
            cfg = t.partition("=")[2] if "=" in t else (
                scanned[k + 1] if k + 1 < len(scanned) else None)
        if cfg is None:
            continue
        key = cfg.partition("=")[0]
        if key.lower() == "core.hookspath":
            block("git -c core.hooksPath=... disables every Git hook (AGENTS.md pipeline step 7)")
        if not GIT_CFG_SAFE.match(key):
            block("git -c %s=... is not on the short list of config keys that cannot "
                  "name a program (.claude/rules/skeleton-hooks.md). Ask the human, or widen "
                  "GIT_CFG_SAFE if the key is genuinely inert." % key)
    if sub not in HOOKED:
        continue
    text_opts = HOOKED_TEXT_OPTS.get(sub, set())
    skip_next = False
    for t in rest[j + 1:]:
        if skip_next:                # the value of a free-text option
            skip_next = False
            continue
        if t in text_opts:           # `--message=x` is one token, so no `=` here
            skip_next = True
            continue
        if hooked_match(sub, t):
            block("git %s %s skips the Git hooks (AGENTS.md pipeline step 7). The hooks are the point; if one is wrong, fix the hook." % (sub, t))
        if "-n" in HOOKED[sub] and t.startswith("-") and not t.startswith("--") and bundles_n(sub, t):
            block("git %s %s bundles -n, which skips the Git hooks (AGENTS.md pipeline step 7)" % (sub, t))

if warn:
    print("WARN")
' 2>/dev/null)
    PY_RC=$?
    if [ "$PY_RC" -ne 0 ]; then
        # A crash inside the checker must be visible, or fail-open is silent.
        echo '{"systemMessage": "dangerous-actions-blocker: the tokenised checks crashed and were skipped (fail open)."}'
    fi
    case "$REASON" in
        "") ;;
        WARN)  # Deletion is allowed but worth a second look.
            echo '{"systemMessage": "Warning: recursive deletion detected. Verify this is intentional."}' ;;
        *)
            echo "BLOCKED: $REASON" >&2
            exit 2 ;;
    esac
fi

# === EDIT / WRITE ===
if [[ "$TOOL_NAME" == "Edit" || "$TOOL_NAME" == "Write" ]]; then
    # A trailing "x" rides through the command substitution, which would strip a
    # trailing newline of the path itself; it is taken off right after.
    FILE_PATH=$(echo "$TOOL_INPUT" | jq -r '(.file_path // empty) | tostring | select(. != "") | . + "x"')
    [[ -z "$FILE_PATH" ]] && exit 0
    # Byte-wise: in a multibyte locale (SJIS, GBK, Big5) an "x" can be the trail
    # byte of the character before it, and the strip would take nothing.
    strip_sentinel() { local LC_ALL=C; FILE_PATH="${FILE_PATH%x}"; }
    strip_sentinel

    # ASCII-only name of a blank, U+XXXX, decoded from its UTF-8 bytes under
    # LC_ALL=C so the refusal shows what %q prints raw for the multibyte ones.
    blank_codepoint() {
        local LC_ALL=C str="$1" cp b i
        printf -v cp '%d' "'${str:0:1}"
        if [[ ${#str} -eq 2 ]]; then
            printf -v b '%d' "'${str:1:1}"; cp=$(( ((cp & 31) << 6) | (b & 63) ))
        elif [[ ${#str} -eq 3 ]]; then
            cp=$(( cp & 15 ))
            for i in 1 2; do printf -v b '%d' "'${str:i:1}"; cp=$(( (cp << 6) | (b & 63) )); done
        fi
        printf 'U+%04X' "$cp"
    }

    # Claude Code trims what JavaScript trim() trims before it writes, so a path
    # with such a blank at either end can name a protected file this hook's
    # basename match never sees. Refused outright, bytes written as UTF-8 escapes
    # because bash 3.2 has no \u. An interior blank is a legal file name.
    # Byte-wise too (LC_ALL=C), so a blank is matched as the bytes it is and
    # never re-aligned by the user's multibyte locale.
    refuse_edge_blank() {
    local LC_ALL=C blank where
    for blank in $' ' $'\t' $'\n' $'\r' $'\v' $'\f' \
        $'\xc2\xa0' $'\xef\xbb\xbf' $'\xe1\x9a\x80' \
        $'\xe2\x80\x80' $'\xe2\x80\x81' $'\xe2\x80\x82' $'\xe2\x80\x83' \
        $'\xe2\x80\x84' $'\xe2\x80\x85' $'\xe2\x80\x86' $'\xe2\x80\x87' \
        $'\xe2\x80\x88' $'\xe2\x80\x89' $'\xe2\x80\x8a' $'\xe2\x80\xa8' \
        $'\xe2\x80\xa9' $'\xe2\x80\xaf' $'\xe2\x81\x9f' $'\xe3\x80\x80'; do
        where=""
        if [[ "$FILE_PATH" == "$blank"* ]]; then where=leading
        elif [[ "$FILE_PATH" == *"$blank" ]]; then where=trailing
        fi
        if [[ -n "$where" ]]; then
            printf 'BLOCKED: write with leading or trailing whitespace in the path is forbidden (%s %s): %q\n' \
                "$where" "$(blank_codepoint "$blank")" "$FILE_PATH" >&2
            exit 2
        fi
    done
    }
    refuse_edge_blank

    # A relative path is judged against nothing this hook can name: its meaning
    # depends on the cwd and on symlinks the lexical collapse below cannot see.
    # Refused, so no comparison below ever runs on one.
    if [[ "$FILE_PATH" != /* ]]; then
        echo "BLOCKED: write with a relative path is forbidden: $FILE_PATH — give the absolute path." >&2
        exit 2
    fi

    PROJECT_DIR="${CLAUDE_PROJECT_DIR:-$(pwd)}"

    # Collapse `.`, `//` and `..` before any comparison below: a prefix match on
    # the raw text is climbed out of by `/tmp/../../etc/x`. Pure bash, so it does
    # not depend on python3 or on the path existing. `..` at the root stays at the
    # root. The path is absolute here (a relative one was refused above).
    # Symlinks are not resolved here (the secret-file exemption below does it).
    # The allow check below tests the raw text too, and a configured root that is
    # not canonical (a trailing `..`, a symlink) is compared as written, so the
    # collapse never allows a write the plain prefix match refused.
    normalize_path() {
        local raw="$1" seg out=() joined="" IFS='/'
        set -f  # no glob expansion of the segments; local to this $(...) subshell
        [[ "$raw" == /* ]] || { printf '%s' "$raw"; return; }
        for seg in $raw; do
            case "$seg" in
                ""|".") ;;
                "..") [[ ${#out[@]} -gt 0 ]] && unset 'out[${#out[@]}-1]' ;;
                *) out+=("$seg") ;;
            esac
        done
        for seg in "${out[@]}"; do joined+="/$seg"; done
        printf '%s' "${joined:-/}"
    }
    RAW_FILE_PATH="$FILE_PATH"
    FILE_PATH=$(normalize_path "$FILE_PATH")

    # A lot's worktree gets a copy of the env files at creation, and docs/lots.md
    # § Worktrees and isolation then requires giving each lot its own ports and database —
    # which means writing that copy. So the protected-name check below is skipped
    # inside a worktree: that tree is gitignored, per-lot, and removed with the
    # lot. The repo-root file carries the real credentials and stays refused.
    #
    # Called only when the name is protected, which is almost never: it forks git
    # and `find`, and a hook pays that on every matching tool call.
    is_in_lot_worktree() {
        local project_p exempt admin recorded parent_p name root_ok
        local -a exempts=()
        project_p=$(cd "$PROJECT_DIR" 2>/dev/null && pwd -P)
        [[ -z "$project_p" ]] && return 1
        for name in "${WORKTREE_DIRS[@]}"; do exempts+=("$project_p/$name"); done

        # Step 1 says to run every command from inside the worktree, so the
        # project root can itself be a lot worktree — and then there is no
        # `worktrees/` segment below it to match. Two independent things have to
        # agree, because each alone was forged:
        #
        #   * the **path**, which the agent cannot choose — step 1 puts every lot
        #     at `<repo>/worktrees/<name>`, or under `.worktrees/` for a project
        #     that keeps them there: a closed list of two names (WORKTREE_DIRS),
        #     never read from a file the agent can write;
        #   * **git**, via a `.git` that is a *file* (a main checkout's is a
        #     directory, and Edit/Write cannot replace a directory) whose admin
        #     dir carries a `gitdir` back-pointer naming this very root.
        #
        # Nothing read out of `.git` can carry this alone: matching a `gitdir:`
        # line exempted any root that claimed one, and asking git instead was no
        # better — one Write of `.git/gitdir` in an ordinary checkout made git's
        # own back-pointer name that checkout, and the root file went from
        # refused to allowed. Both escapes are cases in the suite.
        root_ok=false
        for name in "${WORKTREE_DIRS[@]}"; do
            [[ "$project_p" == */"$name"/* ]] && root_ok=true
        done
        if $root_ok && [[ -f "$project_p/.git" ]]; then
            admin=$(git -C "$project_p" rev-parse --absolute-git-dir 2>/dev/null)
            if [[ -n "$admin" && -f "$admin/gitdir" ]]; then
                recorded=$(cd "$(dirname "$(<"$admin/gitdir")")" 2>/dev/null && pwd -P)
                [[ -n "$recorded" && "$recorded" == "$project_p" ]] && exempts=("$project_p")
            fi
        fi

        # **Physical** paths, because a lexical match is escaped by a directory
        # symlink pointing back out of the worktree and by the leaf itself being
        # a link to the root file; `cd … && pwd -P` resolves `..` and directory
        # links, `-L` covers the leaf, and a hard link — same inode, no tell,
        # `cp -l` plants one — is refused by its link count, which a copied file
        # never has. A parent that does not exist yet resolves to nothing and
        # gets no exemption: fail closed, and no existing secret file lives at a
        # path whose directory is not there.
        #
        # The exemption must hold for the path as typed (what the kernel resolves,
        # `..` after a symlink included) AND for its lexical collapse, so a path
        # that is a lot file under one reading and the root file under the other
        # gets none.
        local candidate
        for candidate in "$RAW_FILE_PATH" "$FILE_PATH"; do
            parent_p=$(cd -P "$(dirname "$candidate")" 2>/dev/null && pwd -P)
            [[ -z "$parent_p" || -L "$candidate" ]] && return 1
            root_ok=false
            for exempt in "${exempts[@]}"; do
                [[ "$parent_p" == "$exempt" || "$parent_p" == "$exempt"/* ]] && root_ok=true
            done
            $root_ok || return 1
            [[ -n "$(find "$candidate" -maxdepth 0 -links +1 2>/dev/null)" ]] && return 1
        done
        return 0
    }

    # The closed list of lot directory names, mirrored by WORKTREE_DIRS in
    # .claude/bin/allowlist-reach and .claude/bin/lot (lot.test.sh pins all equal to the
    # reader's worktrees_dir values): change them together.
    WORKTREE_DIRS=(worktrees .worktrees)
    # Secret-bearing files are read, never written, by an agent.
    PROTECTED_FILES=(
        ".env" ".env.local" ".env.production" ".env.staging" ".env.development"
        "credentials.json" "serviceaccountkey.json"
        "id_rsa" "id_ed25519" "id_ecdsa"
        ".npmrc" ".pypirc" ".netrc"
        "secrets.yml" "secrets.yaml"
    )
    # Case-folded, for the reason .github/agent-write-boundary folds its own deny
    # core: on a macOS or Windows clone `SECRETS.YML` and `secrets.yml` are one
    # file, so an exact match left the real credentials writable under another
    # spelling. **Every entry above is therefore lowercase** — a mixed-case one
    # can never match, which is how the fold silently unprotected
    # serviceaccountkey.json for one review cycle. The message keeps the name as
    # the caller typed it.
    #
    # The fold is NFKC, then Unicode casefold — the same one
    # .github/agent-write-boundary applies. Not "the APFS fold": APFS folds case
    # the Unicode way (`ſecrets.yml` opens as secrets.yml, the Kelvin sign as k,
    # the ﬆ ligature as st), which an ASCII `tr` misses; NFKC also merges forms
    # APFS keeps apart, fullwidth among them, an over-block on purpose.
    #
    # Without python3 (or if it prints nothing) this falls back to an ASCII
    # `tr`, keeping the hook's fail-open posture: ASCII case spellings such as
    # `.ENV` stay blocked, and **Unicode spellings are not blocked without
    # python3**. The suite pins both halves of that.
    FILENAME=$(basename "$FILE_PATH")
    FILENAME_LC=$(python3 -I -c 'import sys, unicodedata; print(unicodedata.normalize("NFKC", sys.argv[1]).casefold())' "$FILENAME" 2>/dev/null)
    [[ -n "$FILENAME_LC" ]] || FILENAME_LC=$(printf '%s' "$FILENAME" | LC_ALL=C tr 'A-Z' 'a-z')
    for protected in "${PROTECTED_FILES[@]}"; do
        if [[ "$FILENAME_LC" == "$protected" ]] && ! is_in_lot_worktree; then
            echo "BLOCKED: editing '$FILENAME' is forbidden — it carries secrets." >&2
            echo "Change the example/template file instead, and ask the human to apply it." >&2
            echo "A lot's own copy under <repo>/worktrees/<name>/ or <repo>/.worktrees/<name>/ is writable (AGENTS.md step 1) — but only in a real worktree, with the parent directory already there, and never through a link." >&2
            exit 2
        fi
    done

    # Editing an applied migration rewrites history that already ran elsewhere.
    if [[ "$FILE_PATH" == *"/migrations/"* || "$FILE_PATH" == *"/migrate/"* ]]; then
        echo '{"systemMessage": "Warning: editing an existing migration. Prefer creating a new one."}'
    fi

    # Stay inside the project. Widen with ALLOWED_PATHS="/a:/b" in settings.json env.
    # A prefix matches at a path boundary: `$PROJECT_DIR-evil` and `/tmpevil` are
    # siblings, not children. A trailing slash on the prefix is dropped first.
    # It also keeps the original test (`$f` starts with the prefix as written),
    # so this never allows more than the plain prefix match did: `/srv/data/`
    # does not allow `/srv/data` itself.
    under_prefix() {
        local f="$1" p="$2" stripped="$2"
        [[ -n "$p" && "$f" == "$p"* ]] || return 1
        while [[ "$stripped" == */ ]]; do stripped="${stripped%/}"; done
        [[ -n "$stripped" && ( "$f" == "$stripped" || "$f" == "$stripped"/* ) ]]
    }
    path_allowed() {
        local f="$1" allowed_path EXTRA_PATHS
        under_prefix "$f" "$PROJECT_DIR" && return 0
        under_prefix "$f" "$HOME/.claude" && return 0
        under_prefix "$f" /tmp/ && return 0
        under_prefix "$f" /private/tmp/ && return 0
        under_prefix "$f" "${TMPDIR:-/tmp}" && return 0
        if [[ -n "${ALLOWED_PATHS:-}" ]]; then
            IFS=':' read -ra EXTRA_PATHS <<< "$ALLOWED_PATHS"
            for allowed_path in "${EXTRA_PATHS[@]}"; do
                under_prefix "$f" "$allowed_path" && return 0
            done
        fi
        return 1
    }
    is_allowed=false
    path_allowed "$FILE_PATH" && path_allowed "$RAW_FILE_PATH" && is_allowed=true

    if [[ "$is_allowed" == "false" ]]; then
        echo "BLOCKED: writing outside the project is forbidden: $RAW_FILE_PATH${FILE_PATH:+$([[ "$FILE_PATH" != "$RAW_FILE_PATH" ]] && printf ' (resolves to %s)' "$FILE_PATH")}" >&2
        echo "Allowed: $PROJECT_DIR, ~/.claude, temp dirs${ALLOWED_PATHS:+, $ALLOWED_PATHS}" >&2
        echo "Widen with ALLOWED_PATHS in .claude/settings.json if this is legitimate." >&2
        exit 2
    fi
fi

exit 0
