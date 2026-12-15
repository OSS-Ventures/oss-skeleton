#!/usr/bin/env python3
"""PreToolUse/Bash — refuse a command that could print a credential file.

Whatever a command prints lands in the transcript, so a careless `od -c .env`
is a leaked credential. Listing the dumping tools loses: `sort`, `awk 1`,
`grep .`, `dd if=`, `\\cat`, `$(<file)`, `python3 -c` and a `while read` loop all
print the file and sit on no such list. So this asks the closed question instead:
a simple command naming a credential path (SECRET) must have a verb in ALLOWED,
and anything else, known or unknown, is refused.

The reasoning, the history and the named gaps are in docs/secret-dump-guard.md.
This covers Bash only; `Read`/`Grep`/`Glob` are for `permissions.deny` in
.claude/settings.json to close.

Fails open, visibly: an exception prints a `systemMessage` and lets the call
through, because a crashing guard must not brick a session. Run as
`python3 -I` (docs/guards.md § `python3` runs isolated).
"""
import json
import os
import posixpath
import re
import shlex
import sys
from dataclasses import dataclass, replace

_B = r"[^A-Za-z0-9_.-]"      # a character that cannot be part of a path word
_L = rf"(?:^|{_B})"          # left boundary
_R = rf"(?={_B}|$)"          # right boundary, not consumed

# Bounded rather than anchored to a token: `dd if=.env` hides the path after an
# `=`, and `python3 -c 'open(".env")'` buries it in a code string.
SECRET = re.compile(
    rf"""{_L}(?<!{_B}process\\)(?<!^process\\)       # not a regex's `process\.env`
         \.env(rc|[._-][A-Za-z0-9_.-]+)?{_R}     # .env .env.local .envrc .env_old
       | {_L}(?!process\.)[A-Za-z0-9_-]+\.env{_R}   # prod.env staging.env — not
                                                   # node's `process.env`
       | {_L}cred(s|entials?)[A-Za-z0-9_.-]*\.json{_R}
       | {_L}application_default_credentials\.json{_R}   # gcloud
       | /credentials{_R}          # ~/.aws/credentials — a slash, so the bare
                                   # word stays searchable in the codebase
       | {_L}\.git-credentials{_R}
       | {_L}secrets?\.(json|ya?ml|toml|env){_R}
       | {_L}serviceAccountKey[A-Za-z0-9_.-]*{_R}
       | \.(pem|p12|pfx|key|keystore|tfstate|tfplan){_R}
       | \.tfvars(\.json)?{_R}     # guarded: a skeleton cannot know what a
                                   # project puts in its variables
       | {_L}(id_rsa|id_dsa|id_ecdsa|id_ed25519)(\.pub)?{_R}
       | {_L}\.(netrc|pgpass|npmrc){_R}
       | \.(ssh|aws|gnupg|kube)/
       | \.docker/config\.json
       | gh/hosts\.ya?ml
    """,
    re.VERBOSE | re.IGNORECASE,
)

# Committed templates, secret-free by construction. Removed before matching, so
# the exemption is by filename rather than by a guess about the contents — and
# only as a whole path component: `.env.example.local` is not a template.
_EDGE = r"""\s'"/;|&<>()`=:,"""
TEMPLATES = re.compile(
    rf"(?:^|(?<=[{_EDGE}]))\.env\.(example|sample|template)(?=$|[{_EDGE}])",
    re.IGNORECASE)

# What may legitimately be done to a credential file: load it into the
# environment without printing it, or handle it as an object. Nothing else.
# `ln` is absent: a link is a second name the guard cannot see through.
ALLOWED = {
    ".", "source", "export",
    "ls", "ll", "stat", "test", "[", "file", "find",
    "cp", "mv", "rm", "chmod", "chown", "touch", "mkdir",
    "basename", "dirname", "realpath", "readlink",
    "git", "shasum", "md5sum", "sha256sum",
}

# git subcommands that do not print a file. `show`, `log -p` and
# `diff --no-index` do, so only these pass once a credential path is named —
# and only without an output mode (see git_prints).
# `cmp` is absent from ALLOWED on purpose: `cmp -l` against /dev/null is a dump.
GIT_OK = {"add", "rm", "mv", "check-ignore", "status", "ls-files",
          "update-index", "commit", "stash", "restore", "clean", "checkout"}

# git's global options that take the next token as their value. Mirrors the
# blocker's probed table (GIT_OPTS_WITH_VALUE in dangerous-actions-blocker.sh);
# block-secret-dump.test.sh pins this set to be a superset of it.
GIT_GLOBAL_VALUES = {"-C", "-c", "--git-dir", "--work-tree", "--namespace",
                     "--config-env", "--super-prefix", "--attr-source",
                     "--shallow-file"}

# Subcommand options whose value is the next token, so `-m -v` is a message.
GIT_SUB_VALUES = {"-m", "-F", "-C", "-c", "-t", "--message", "--file", "--author",
                  "--date", "--template", "--reuse-message", "--reedit-message",
                  "--pathspec-from-file"}

# In a short-option cluster, these take the rest of the cluster as a value.
GIT_CLUSTER_VALUE_LETTERS = "mFCct"

# `git stash` actions that print a stash's contents.
GIT_STASH_PRINTS = {"show", "list"}

# Declaration builtins whose NAME=value operands assign like a bare assignment.
DECLARERS = {"export", "declare", "local", "readonly", "typeset"}

# Verbs that copy a file somewhere; a destination under /dev/ is the terminal.
COPIERS = {"cp", "mv"}
HARMLESS_DEVICE = "/dev/null"
# Anything under /proc/ can alias the terminal (/proc/self/fd/1, /proc/$$/fd/1,
# /proc/self/root/dev/stdout), so the whole tree counts as a device.
DEVICE_TREES = ("/dev/", "/proc/")

# Words standing in front of the real verb.
PREFIXES = {"sudo", "env", "command", "exec", "nohup", "time", "nice", "stdbuf",
            "builtin", "xargs", "then", "else", "do", "elif", "!"}

# Operators that end a simple command.
SEPARATORS = {";", "&&", "||", "|", "&", "(", ")", "{", "}", ";;", "\n", "|&"}

# A redirection operator, as shlex splits it: its operand is not an argument.
REDIRECT = re.compile(r"[0-9]*[<>&]+\|?")

# `find` runs whatever follows these on every match, with the path hidden
# behind `{}`, so the verb has to be read here.
FIND_EXEC = {"-exec", "-execdir", "-ok", "-okdir"}
FIND_EXEC_END = {";", "+"}

# jq's program argument is code: `.env` and `.key` there are field selectors.
# Only that slot is exempt — see docs/secret-dump-guard.md § jq's program slot.
JQ = {"jq", "gojq", "jaq"}
JQ_OPT_VALUES = {"--arg": 2, "--argjson": 2, "--slurpfile": 2, "--rawfile": 2,
                 "--args-file": 1, "-f": 1, "--from-file": 1, "--indent": 1,
                 "-L": 1, "--library-path": 1}

# The prompt argument of `codex-run ask|challenge` is sent to Codex, not printed:
# a plan or a question that mentions `.env` is text. Only that one slot is
# exempt, and substitutions inside it are still extracted and checked.
CODEX_RUN = ".claude/bin/codex-run"
CODEX_PROMPT_MODES = {"ask", "challenge"}

# `gh issue|pr create|comment` take a title and a body as text values.
GH_TEXT_COMMANDS = {("issue", "create"), ("issue", "comment"),
                    ("pr", "create"), ("pr", "comment")}
GH_TEXT_FLAGS = {"--title", "--body", "-t", "-b"}

# Verbs whose stdin is data and never code. A quoted-delimiter heredoc fed to
# one of them is text, so its body is not read as commands. git and gh only in
# the shapes that read a message from stdin (see message_sink).
TEXT_SINKS = {"cat", "tee"}
GH_BODY_SUBCOMMANDS = {"pr", "issue", "release"}
HEREDOC_OP = re.compile(r"(?<!<)<<(-?)[ \t]*(['\"])([A-Za-z0-9_.-]+)\2")
# Shapes where bash reads a stripped operator, or where its body starts, otherwise
# than strip_heredocs does: a `${`, `$'`, `((` or `$[` before it on its logical
# line, a backslash ending its line, a delimiter word running on past the quote.
# Stripping is left exactly as it is; decide() refuses such a command outright
# when it names a credential, so the guard only ever refuses more.
AMBIGUOUS_PREFIX = re.compile(r"\$\{|\$'|\(\(|\$\[")
WORD_END = re.compile(r"[ \t;&|<>()]|$")
PROCESS_SUB = re.compile(r"[<>]\(")

# A command past either bound is refused rather than checked: the check is
# linear, but a hook that runs out its timeout lets the command through
# unchecked, and silently.
MAX_COMMAND_CHARS = 100_000
MAX_HEREDOCS = 100

# Command substitutions nested deeper than this are refused rather than
# recursed into: unbounded recursion is a crash, and a crash fails open.
MAX_NESTING = 16
SNIPPET = 90

# `set` options this guard tracks: (short letters, `-o` names).
SET_OPTIONS = {"xtrace": ("xv", ("xtrace", "verbose")),
               "allexport": ("a", ("allexport",))}

# Words after which text order is not execution order: a loop body runs again,
# a function body runs where it is called, a trap where it fires.
CONTROL_FLOW = {"for", "while", "until", "select", "function", "trap", "()"}

ASSIGNMENT = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)=(.*)", re.DOTALL)
VAR_REF = re.compile(r"\$\{?[#!]?([A-Za-z_][A-Za-z0-9_]*)")


def tokenize(command):
    """Tokens with shell operators split out; a naive split if quotes are unbalanced."""
    tokens = strict_tokens(command)
    if tokens is None:
        return command.replace(";", " ; ").replace("|", " | ").split()
    return tokens


def strict_tokens(text):
    """Tokens, or None when the quoting is unbalanced at the end of `text`."""
    try:
        lex = shlex.shlex(text, posix=True, punctuation_chars=True)
        lex.whitespace_split = True
        lex.commenters = ""           # a dropped "comment" could only hide a match
        return list(lex)
    except ValueError:
        return None


def normalise(command):
    """Line continuations joined, and every newline made a separator: shlex counts
    a newline as whitespace, which would merge two lines into one segment."""
    return command.replace("\\\n", " ").replace("\n", " ; ")


def segments(tokens):
    out, current = [], []
    for tok in tokens:
        if tok in SEPARATORS:
            out.append(current)
            current = []
        else:
            current.append(tok)
    out.append(current)
    return [s for s in out if s]


def verb_index(segment):
    """Where the verb sits, past leading assignments, prefixes and their flags."""
    for i, tok in enumerate(segment):
        if ASSIGNMENT.fullmatch(tok):
            continue
        if tok.startswith("-") or tok in PREFIXES:
            continue
        return i
    return len(segment)


def verb_at(segment, i):
    if i >= len(segment):
        return ""
    return os.path.basename(segment[i].lstrip("\\")).lower()


# --- git ------------------------------------------------------------------------

def git_subcommand_at(segment, start):
    """Index of git's subcommand, past global options and their values."""
    i = start + 1
    while i < len(segment):
        tok = segment[i]
        if tok in GIT_GLOBAL_VALUES:
            i += 2
        elif tok.startswith("-"):
            i += 1
        else:
            return i
    return len(segment)


UNPLAIN = re.compile(r"[$`~*?\[]")


def git_base(segment, start, moved):
    """Where git resolves a relative file option from, when a global option moves it:
    `-C <dir>` and `--work-tree <dir>` (measured on git: `--git-dir` does not). An
    absolute plain directory is the answer; anything else that moves it, True, which
    the caller reads as unknown. None when nothing moves it."""
    end = git_subcommand_at(segment, start)
    base, i = None, start + 1
    while i < end:
        tok = segment[i]
        i += 1
        if tok in ("-C", "--work-tree") and i < end:
            value = segment[i]
            i += 1
        elif tok.startswith("--work-tree="):
            value = tok[len("--work-tree="):]
        else:
            continue
        if UNPLAIN.search(value) or not (value.startswith("/") or base):
            return True
        base = posixpath.normpath(value if value.startswith("/") else posixpath.join(base, value))
    return base


def git_subcommand(segment, start):
    i = git_subcommand_at(segment, start)
    return segment[i].lower() if i < len(segment) else ""


def is_print_flag(tok):
    """True for -p/--patch/-v/--verbose, a long-option prefix of them, or a cluster."""
    if tok.startswith("--"):
        name = tok[2:].split("=", 1)[0]
        return bool(name) and ("patch".startswith(name) or name.startswith("patch")
                               or "verbose".startswith(name))
    if not tok.startswith("-") or len(tok) < 2:
        return False
    for letter in tok[1:]:
        if letter in GIT_CLUSTER_VALUE_LETTERS:
            return False
        if letter in "pv":
            return True
    return False


def abbreviates(name, full, floor):
    """True when `name` is `full` or an abbreviation of it git accepts (`floor` chars)."""
    return len(name) >= floor and full.startswith(name)


def file_option_values(args, sub):
    """The value of each option of an allowlisted git subcommand that names a file
    git reads and then quotes in its output: commit's `-F`/`--file` (the message,
    printed as the subject), `-t`/`--template`, and `--pathspec-from-file` (every
    line shows in an error). `F` and `t` count inside a cluster (`-aF x`, `-aFx`)."""
    n = 0
    while n < len(args):
        tok = args[n]
        n += 1
        if tok == "--":
            return
        if tok.startswith("--"):
            name, eq, val = tok[2:].partition("=")
            takes = (abbreviates(name, "pathspec-from-file", 11)
                     or (sub == "commit" and (abbreviates(name, "file", 3)
                                              or abbreviates(name, "template", 2))))
            if takes and (eq or n < len(args)):
                yield val if eq else args[n]
            if takes and not eq:
                n += 1
            elif not eq and tok in GIT_SUB_VALUES:
                n += 1
        elif tok.startswith("-") and len(tok) > 1:
            letters = tok[1:]
            for k, ch in enumerate(letters):
                if ch not in GIT_CLUSTER_VALUE_LETTERS:
                    continue
                rest = letters[k + 1:]
                if ch in "cC" and rest:
                    continue    # a commit name, never a file: read on for `F` or `t`
                val = rest or (args[n] if n < len(args) else None)
                n += 0 if rest else 1
                if ch in "Ft" and sub == "commit" and val is not None:
                    yield val
                break


# Values of a file option that mean "read standard input".
STDIN_FILES = {"/dev/stdin"}


def input_sources(segment):
    """The operand of each input redirection in `segment`: `<`, `N<`, `<>` and `N<>`."""
    return [segment[j + 1] for j, tok in enumerate(segment[:-1]) if re.fullmatch(r"[0-9]*<>?", tok)]


def reads_secret_file(segment, start, is_secret, moved=False, home=""):
    """True when an allowlisted git subcommand is handed a credential file through
    an option that makes git print part of it, directly or through a descriptor
    (`git commit -F - < <file>`, `-F /dev/fd/3 3< <file>`)."""
    sub_i = git_subcommand_at(segment, start)
    values = list(file_option_values(segment[sub_i + 1:], segment[sub_i].lower()))
    if any(is_secret(v) for v in values):
        return True
    return any(reads_descriptor(v, moved, home) for v in values) \
        and any(is_secret(t) for t in input_sources(segment))


def git_prints(segment, start):
    """True when an allowlisted git subcommand is asked for an output mode."""
    sub_i = git_subcommand_at(segment, start)
    args = segment[sub_i + 1:]
    if segment[sub_i].lower() == "stash" and args and args[0].lower() in GIT_STASH_PRINTS:
        return True
    skip = False
    for tok in args:
        if skip:
            skip = False
        elif tok == "--":
            return False
        elif tok in GIT_SUB_VALUES:
            skip = True
        elif is_print_flag(tok):
            return True
    return False


# --- heredocs -----------------------------------------------------------------

def reads_stdin_flag(args, flags):
    """True when `args` carries one of `flags` with `-` as its value."""
    for n, tok in enumerate(args):
        if tok in flags and n + 1 < len(args) and args[n + 1] == "-":
            return True
        if any(tok in (f"{f}=-", f"{f}-") for f in flags):
            return True
    return False


def message_sink(segment, verb_i, verb, rest_tokens):
    """True when git or gh reads the heredoc as a message, in the shapes used.

    `git commit -F -` and `gh pr|issue|release … --body-file -` only: anything
    else may route stdin to an alias, a hook or a pager. No `-c`, and no GIT_*
    assignment in front, since either can install a hook that runs the message.
    """
    if any(t.startswith("GIT_") for t in segment[:verb_i]):
        return False
    args = segment[verb_i + 1:] + rest_tokens
    if verb == "git":
        sub_i = git_subcommand_at(segment, verb_i)
        globals_ = segment[verb_i + 1:sub_i]
        if any(t.startswith("-c") or t.startswith("--config-env") for t in globals_):
            return False
        return git_subcommand(segment, verb_i) == "commit" and \
            reads_stdin_flag(args, ("-F", "--file"))
    sub = next((t for t in args if not t.startswith("-")), "")
    return sub in GH_BODY_SUBCOMMANDS and reads_stdin_flag(args, ("--body-file", "-F"))


def heredoc_is_data(logical, rest):
    """True when a heredoc operator, preceded on its logical line by `logical`,
    feeds a data sink and nothing on that line can execute its body."""
    if "|" in rest or PROCESS_SUB.search(logical + rest):
        return False
    tokens = strict_tokens(normalise(logical))
    if tokens is None:
        return False
    segs = segments(tokens)
    if not segs:
        return False
    last = segs[-1]
    verb_i = verb_index(last)
    verb = verb_at(last, verb_i)
    if verb in TEXT_SINKS:
        return True
    if verb in ("git", "gh"):
        rest_segs = segments(tokenize(rest))
        return message_sink(last, verb_i, verb, rest_segs[0] if rest_segs else [])
    return False


def advance(quote, comment, text):
    """The open quote and comment state after reading `text` from that state."""
    i, prev = 0, "\n"
    while i < len(text):
        c = text[i]
        if comment:
            comment = c != "\n"
        elif quote == "'":
            quote = None if c == "'" else quote
        elif c == "\\":
            i, prev = i + 2, "x"
            continue
        elif quote == '"':
            quote = None if c == '"' else quote
        elif c in "'\"":
            quote = c
        elif c == "#" and (prev.isspace() or prev in ";&|()<>"):
            comment = True
        prev = c
        i += 1
    return quote, comment


def body_end(lines, start, delimiter, strip_tabs):
    """Index of the terminator line, or len(lines) when the body runs to the end."""
    for j in range(start, len(lines)):
        line = lines[j].lstrip("\t") if strip_tabs else lines[j]
        if line == delimiter:
            return j
    return len(lines)


def strip_heredocs(command, ambiguous=None):
    """The command with every data-only heredoc body removed.

    Only quoted delimiters qualify: an unquoted body expands `$( )`, so it stays
    in place and is read as commands, as is every body fed to anything else.
    One pass: each line is scanned once for quote and comment state, and only
    the logical line holding an operator is tokenised. `ambiguous`, when given,
    collects each stripped operator whose shape bash may read otherwise.
    """
    lines = command.split("\n")
    out, logical = [], []
    quote, comment = None, False
    i = 0
    while i < len(lines):
        line = lines[i]
        if quote is None and not comment and not (out and out[-1].endswith("\\")):
            logical = []
        m = HEREDOC_OP.search(line)
        if m:
            at_quote, at_comment = advance(quote, comment, line[:m.start()])
            prefix = "\n".join(logical + [line[:m.start()]])
            if at_quote is None and not at_comment and heredoc_is_data(prefix, line[m.end():]):
                if ambiguous is not None and (AMBIGUOUS_PREFIX.search(prefix) or line.endswith("\\")
                                              or not WORD_END.match(line, m.end())):
                    ambiguous.append(m.group(0))
                line = line[:m.start()] + line[m.end():]
                i = body_end(lines, i + 1, m.group(3), m.group(1) == "-")
        out.append(line)
        logical.append(line)
        quote, comment = advance(quote, comment, line + "\n")
        i += 1
    return "\n".join(out)


# --- command and process substitution -------------------------------------------

def close_paren(s, i):
    """Index just past the `)` closing a `(` that ended at i, or len(s). Iterative,
    one quote state per open paren: recursion crashed on deep nesting, failing open."""
    quotes = [None]
    while i < len(s):
        c, quote = s[i], quotes[-1]
        if c == "\\" and quote != "'":
            i += 2
            continue
        if quote == "'":
            quotes[-1] = None if c == "'" else quote
        elif quote == '"':
            if c == '"':
                quotes[-1] = None
            elif s.startswith("$(", i):
                quotes.append(None)
                i += 2
                continue
        elif c in "'\"":
            quotes[-1] = c
        elif c == "(":
            quotes.append(None)
        elif c == ")":
            quotes.pop()
            if not quotes:
                return i + 1
        i += 1
    return len(s)


def close_backtick(s, i):
    while i < len(s):
        if s[i] == "\\":
            i += 2
            continue
        if s[i] == "`":
            return i
        i += 1
    return len(s)


def substitutions(s):
    """(offset, body) for the outermost `$( )`, `<( )`, `>( )` and backtick bodies.

    Single quotes are honoured — `'$(x)'` is text — but not inside double quotes,
    where bash still expands. An unmatched close over-extracts, the safe direction."""
    found = []
    i, quote = 0, None
    while i < len(s):
        c = s[i]
        if quote == "'":
            quote = None if c == "'" else quote
            i += 1
        elif c == "\\":
            i += 2
        elif c == "'" and quote is None:
            quote = "'"
            i += 1
        elif c == '"':
            quote = None if quote == '"' else '"'
            i += 1
        elif c in "$<>" and s.startswith("(", i + 1):
            end = close_paren(s, i + 2)
            found.append((i, s[i + 2:max(i + 2, end - 1)]))
            i = end
        elif c == "`":
            end = close_backtick(s, i + 1)
            found.append((i, s[i + 1:end]))
            i = end + 1
        else:
            i += 1
    return found


# --- jq -------------------------------------------------------------------------

def jq_program(segment, start):
    """Index of jq's program argument, or None when the grammar is unclear."""
    i = start + 1
    while i < len(segment):
        tok = segment[i]
        if tok == "--":
            return i + 1 if i + 1 < len(segment) else None
        if tok in JQ_OPT_VALUES:
            i += 1 + JQ_OPT_VALUES[tok]
            continue
        if tok.startswith("--"):
            if "=" in tok:
                i += 1
                continue
            return None                    # unknown long option: do not guess
        if tok.startswith("-") and tok != "-":
            if "f" in tok[1:] or "L" in tok[1:]:
                return None                # a cluster carrying a value: unclear
            i += 1
            continue
        return i
    return None


def jq_exempt(segment, verb, start):
    """The one token a jq call may name without it counting as a path, or None."""
    if verb not in JQ:
        return None
    idx = jq_program(segment, start)
    if idx is None or idx >= len(segment):
        return None
    if "import" in segment[idx] or "include" in segment[idx]:
        return None                        # the module system reaches a file
    return idx


# --- text arguments: a Codex prompt, a gh title or body ---------------------------

def is_codex_run(token):
    path = token.lstrip("\\")
    return path == CODEX_RUN or path.endswith("/" + CODEX_RUN)


def codex_prompt_exempt(segment, start):
    """The index of `codex-run ask|challenge`'s prompt, or None."""
    if start >= len(segment) or not is_codex_run(segment[start]):
        return None
    mode, prompt = start + 1, start + 2
    if prompt >= len(segment) or segment[mode] not in CODEX_PROMPT_MODES:
        return None
    return prompt


def gh_text_exempt(segment, verb, start):
    """Indices of the --title/--body values of `gh issue|pr create|comment`."""
    if verb != "gh" or start + 2 >= len(segment):
        return set()
    if (segment[start + 1], segment[start + 2]) not in GH_TEXT_COMMANDS:
        return set()
    found = set()
    for n in range(start + 3, len(segment)):
        tok = segment[n]
        if tok in GH_TEXT_FLAGS and n + 1 < len(segment):
            found.add(n + 1)
        elif "=" in tok and tok.split("=", 1)[0] in GH_TEXT_FLAGS:
            found.add(n)
    return found


def text_slots(segment, verb, start):
    """Every token index in `segment` that is text rather than a path."""
    slots = gh_text_exempt(segment, verb, start)
    for idx in (jq_exempt(segment, verb, start), codex_prompt_exempt(segment, start)):
        if idx is not None:
            slots = slots | {idx}
    return slots


# --- variables and shell options ------------------------------------------------

@dataclass(frozen=True)
class Shell:
    """What later commands inherit. `exported`: tainted names in the environment.
    `in_order` False (see nonlinear): an option set anywhere is on throughout."""
    xtrace: bool = False
    allexport: bool = False
    tainted: frozenset = frozenset()
    exported: frozenset = frozenset()
    in_order: bool = True
    home: str = ""          # HOME as assigned in the command ("" = the real one; "/" = unknown)
    moved: bool = False     # a cd, pushd or popd ran: a relative path is no longer the payload cwd


def referenced(text):
    return set(VAR_REF.findall(text))


def tainting(tokens, tainted):
    """Every NAME in `tokens`' NAME=value whose value is or names a path."""
    found = set()
    for tok in tokens:
        m = ASSIGNMENT.fullmatch(tok)
        if m and (SECRET.search(m.group(2)) or referenced(m.group(2)) & (tainted | found)):
            found = found | {m.group(1)}
    return frozenset(found)


def mentions(name, tok):
    return re.search(rf"(?<![A-Za-z0-9_]){re.escape(name)}(?![A-Za-z0-9_])", tok)


def names_secret(exposed, tainted, environ=frozenset()):
    """True when `exposed` names a path or references a tainted variable — or,
    for a tainted name in this command's environment, mentions it at all: an
    interpreter reads it from its environment by bare name."""
    if any(SECRET.search(tok) for tok in exposed):
        return True
    # An attached short-option value (`-Fid_rsa`, `-T<name>.json`, `-F.env.local`) has a
    # letter, not a boundary, before the name, so the left boundary misses it. Only
    # the bare `-F.env` is caught without this, by the `<name>.env` alternative.
    # A cluster (`-aF.env.local`) puts it after any of its first letters. Four at
    # most: a longer run is a word (`-pprocess.env.X`), where slicing at `.env`
    # would lose the `process.` that exempts it.
    if any(re.match(r"-[A-Za-z]", tok)
           and any(SECRET.search(tok[k:]) for k in range(2, min(len(tok), 5) + 1))
           for tok in exposed):
        return True
    if tainted and any(referenced(tok) & tainted for tok in exposed):
        return True
    return any(mentions(name, tok) for name in environ for tok in exposed)


def option_after(args, current, option):
    """Whether `option` (see SET_OPTIONS) is on after `set` with `args`."""
    letters, names = SET_OPTIONS[option]
    state = current
    for n, tok in enumerate(args):
        if tok in ("--", "-"):
            break
        if len(tok) < 2 or tok[0] not in "-+":
            continue
        if set(tok[1:]) & set(letters):
            state = tok[0] == "-"
        if "o" in tok[1:] and n + 1 < len(args) and args[n + 1] in names:
            state = tok[0] == "-"
    return state


def ever_on(command, option):
    """True when any `set` in `command` turns `option` on, whatever follows it."""
    found = False
    for segment in segments(tokenize(normalise(command))):
        i = verb_index(segment)
        args = segment[i + 1:] if verb_at(segment, i) == "set" else []
        found = found or any(option_after(args[n:n + 2], False, option)
                             for n in range(len(args)))
    return found


def nonlinear(command):
    """True when a loop, a function or a trap can run text out of order."""
    tokens = tokenize(normalise(command))
    pairs = zip(tokens, tokens[1:])
    return bool(CONTROL_FLOW & set(tokens)) or any(p == ("(", ")") for p in pairs)


def assigned_home(segment, current):
    """HOME after `segment`: the value a `HOME=<value>` word in it assigns, wherever it
    stands (a prefix, an export or declare, an env wrapper). A value the guard cannot
    read as an absolute path stands for the root, which any `~/dev/x` is a device from."""
    for tok in segment:
        if tok.startswith("HOME+="):
            current = "/"
        elif tok.startswith("HOME="):
            value = tok[len("HOME="):]
            plain = value.startswith("/") and not re.search(r"[$`~*?\[]", value)
            current = posixpath.normpath(value) if plain else "/"
    return current


def step(state, segment, verb_i):
    """`state` after `segment` has run: its options, assignments and exports."""
    verb, args = verb_at(segment, verb_i), segment[verb_i + 1:]
    state = replace(state, home=assigned_home(segment, state.home))
    if verb in CD_VERBS:
        return replace(state, moved=True)
    if verb == "set" and state.in_order:
        return replace(state, xtrace=option_after(args, state.xtrace, "xtrace"),
                       allexport=option_after(args, state.allexport, "allexport"))
    if verb_i < len(segment) and verb not in DECLARERS:
        return state
    names = tainting(args if verb_i < len(segment) else segment, state.tainted)
    tainted = state.tainted | names
    exporting = state.allexport or verb == "export" or \
        any(t.startswith("-") and "x" in t for t in args)     # declare -x
    if not exporting:
        return replace(state, tainted=tainted)
    named = frozenset(t for t in args if t in tainted)     # `export F`
    return replace(state, tainted=tainted, exported=state.exported | names | named)


# --- the decision ---------------------------------------------------------------

HOME_PREFIX = re.compile(r"^(~|\$HOME|\$\{HOME\})(?=/|$)")
# What stands in for a directory the hook cannot name: deep enough that no `..` count
# is safe to trust, so enough of them climb to the root.
STAND_IN = "/cwd/"
CD_VERBS = {"cd", "pushd", "popd"}
# The directory the tool call runs in, when its payload says (set by main).
PAYLOAD_CWD = None


def real_workdir():
    """The working directory, or None when it cannot be read (a removed directory)."""
    if PAYLOAD_CWD and PAYLOAD_CWD.startswith("/"):
        return PAYLOAD_CWD
    try:
        return os.getcwd()
    except OSError:
        return None


def resolve_path(value, moved=False, home=""):
    """`value` as an absolute, normalised path, so `//dev/stdout`, `/dev/./stdout` and
    `/tmp/../dev/stdout` are one file. Bare `~`, `$HOME` and `${HOME}` resolve against
    the real HOME. A plain relative path resolves against the real working directory,
    unless a `cd` ran first, the directory is unreadable, or the path starts with
    anything else the shell expands (`~user`, `~+`, `$PWD`, `${HOME:-x}`): those fall
    back to the stand-in, which any run of `..` carries to the root."""
    real_home = home or os.environ.get("HOME") or os.path.expanduser("~")
    path = HOME_PREFIX.sub(lambda _: real_home, value)
    if not path.startswith("/"):
        plain = not (path.startswith("~") or "$" in path or "`" in path)
        if isinstance(moved, str) and plain:
            base = moved            # a directory git was told to work in
        else:
            base = (plain and not moved and real_workdir()) or STAND_IN
        path = posixpath.join(base, path)
    return posixpath.normpath(re.sub(r"/+", "/", path))


FD_PATH = re.compile(r"^/(?:dev|proc/[^/]+)/fd/0*[0-9]+$")


def reads_descriptor(value, moved=False, home=""):
    """True when a file option's value reads a file descriptor, whichever fd it is: `-`,
    `/dev/stdin`, `/dev/fd/N`, `/proc/<anything>/fd/N` (`self`, `thread-self`, a pid,
    `$$`; N may carry leading zeros). Which file the descriptor holds is the shell's."""
    if value == "-":
        return True
    path = resolve_path(value, moved, home)
    return path in STDIN_FILES or bool(FD_PATH.match(path))


def writes_to_device(segment, start, moved=False, home=""):
    """True when a copy names a /dev/ or /proc fd path, other than a redirection's operand."""
    prev = ""
    for tok in segment[start + 1:]:
        value = tok.split("=", 1)[1] if tok.startswith("--") and "=" in tok else tok
        path = value if value.startswith("-") else resolve_path(value, moved, home)
        if not REDIRECT.fullmatch(prev) and path != HARMLESS_DEVICE \
                and path.startswith(DEVICE_TREES):
            return True
        prev = tok
    return False


def exec_commands(segment):
    """The commands a `find … -exec …` segment runs on each match."""
    found = []
    for k, tok in enumerate(segment):
        if tok not in FIND_EXEC:
            continue
        end = next((j for j in range(k + 1, len(segment)) if segment[j] in FIND_EXEC_END),
                   len(segment))
        found.append(segment[k + 1:end])
    return found


def refused_verb(segment, verb, i, tainted=frozenset(), environ=frozenset(), moved=False, home=""):
    """The verb label to report when an allowlisted segment still prints, or None.
    `tainted` and `environ` are the variables holding a credential path."""
    if verb not in ALLOWED:
        return verb or "?"
    if verb == "git":
        sub = git_subcommand(segment, i)
        if sub not in GIT_OK:
            return f"git {sub}".strip()
        if git_prints(segment, i):
            return f"git {sub} with an output mode"
        if reads_secret_file(segment, i, lambda v: names_secret([v], tainted, environ),
                             git_base(segment, i, moved) or moved, home):
            return f"git {sub} reading a credential file"
    if verb in COPIERS and writes_to_device(segment, i, moved, home):
        return f"{verb} to a device"
    if verb == "find":
        for command in exec_commands(segment):
            j = verb_index(command)
            label = refused_verb(command, verb_at(command, j), j, tainted, environ, moved, home)
            if label:
                return f"find -exec {label}"
    return None


def git_value_names_secret(segment, i, verb, tainted, environ):
    """True when a git file option's value names a credential. The cluster cap in
    names_secret guards a word like `-pprocess.env.X` for other commands; git's
    file options are known, so a long cluster (`-abcdeFid_rsa`) is read here."""
    if verb != "git" or git_subcommand_at(segment, i) >= len(segment):
        return False
    sub_i = git_subcommand_at(segment, i)
    values = file_option_values(segment[sub_i + 1:], segment[sub_i].lower())
    return names_secret(list(values), tainted, environ)


def check_segments(command, state):
    if not state.in_order:
        # A loop body may cd or assign HOME before an earlier cp.
        later = whole(command, state)
        state = replace(state, moved=state.moved or later.moved, home=later.home or state.home)
    for segment in segments(tokenize(normalise(command))):
        i = verb_index(segment)
        verb = verb_at(segment, i)
        skip = text_slots(segment, verb, i) if i < len(segment) else set()
        # From the verb onward: naming a path in a leading assignment is not reading
        # it, but the command it prefixes sees it, so it taints this segment alone.
        exposed = [tok for n, tok in enumerate(segment) if n >= i and n not in skip]
        prefixed = tainting(segment[:i], state.tainted)
        state = step(state, segment, i)
        environ = prefixed | state.exported
        if i >= len(segment) or not (
                names_secret(exposed, state.tainted | environ, environ)
                or git_value_names_secret(segment, i, verb, state.tainted | environ, environ)):
            continue
        if state.xtrace and verb in (".", "source"):
            return "set -x then source", " ".join(segment)[:SNIPPET]
        label = refused_verb(segment, verb, i, state.tainted | environ, environ, state.moved,
                              state.home)
        if label:
            return label, " ".join(segment)[:SNIPPET]
    return None


def whole(command, state):
    """`state` after every segment of `command`, in whatever order they run."""
    for segment in segments(tokenize(normalise(command))):
        state = step(state, segment, verb_index(segment))
    return state


def offending(command, depth=0, state=Shell()):
    """(verb, snippet) for the first simple command that prints a credential, or None."""
    if depth > MAX_NESTING:
        return "nesting", command[:SNIPPET]
    scrubbed = strip_heredocs(TEMPLATES.sub("", command))
    if nonlinear(scrubbed):
        state = replace(state, in_order=False,
                        xtrace=state.xtrace or ever_on(scrubbed, "xtrace"),
                        allexport=state.allexport or ever_on(scrubbed, "allexport"))
    # A substitution sees every variable the command assigns or exports anywhere,
    # an over-approximation: a text slot hides the token, not what it runs.
    after = whole(scrubbed, state)
    for start, inner in substitutions(scrubbed):
        # Traced only by a `set -x` that ran before the substitution did.
        before = whole(scrubbed[:start], state)
        hit = offending(inner, depth + 1, replace(after, xtrace=before.xtrace,
                                                  allexport=before.allexport))
        if hit:
            return hit
    return check_segments(scrubbed, state)


def too_large(command):
    """A refusal reason when the command is past a bound this guard checks, or None."""
    heredocs = command.count("<<")
    if len(command) <= MAX_COMMAND_CHARS and heredocs <= MAX_HEREDOCS:
        return None
    return (f"Blocked: this command is too large for the secret-dump guard to check "
            f"({len(command)} characters, {heredocs} heredocs; the limits are "
            f"{MAX_COMMAND_CHARS} and {MAX_HEREDOCS}). Split it into smaller commands, or "
            "write long text with the Write tool and pass the file. "
            "docs/secret-dump-guard.md has the reason.")


def dump_reason(verb, snippet):
    return (f"Blocked: `{verb}` reads a credential file, and whatever it prints lands in the "
            f"transcript — `{snippet}`.\n\n"
            "Only two things may touch such a file. To USE a value: source it and pass the "
            "variable on without echoing it — `set -a; . ./.env; set +a; make <target>` is "
            "fine. To move or inspect the file as an object: ls, stat, cp, mv, rm, chmod, "
            "git.\n\nDo not reach for grep or sed on it instead; extracting a value still "
            "prints it. If you genuinely need to see the contents, ask the human to run the "
            "command themselves with the ! prefix. docs/secret-dump-guard.md has the rule "
            "and its gaps.")


def deny(reason):
    return {"hookSpecificOutput": {"hookEventName": "PreToolUse",
                                   "permissionDecision": "deny",
                                   "permissionDecisionReason": reason}}


def decide(command):
    """The refusal reason for `command`, or None to let it through."""
    if not isinstance(command, str) or not command:
        return None
    oversize = too_large(command)
    if oversize:
        return oversize
    hit = offending(command)
    if hit:
        reason = dump_reason(*hit)
        if "<<" in command:
            reason += ("\n\nIf the credential name is only prose in a heredoc, quote its delimiter "
                       "(`<<'EOF'`) and feed it to cat, tee, `git commit -F -` or "
                       "`gh … --body-file -`: such a body is text, never read as commands.")
        return reason
    ambiguous = []
    strip_heredocs(TEMPLATES.sub("", command), ambiguous)
    if ambiguous and SECRET.search(TEMPLATES.sub("", command)):
        return ("Blocked: this command names a credential file and holds a heredoc (`%s`) "
                "where bash may read the operator, or where its body starts, otherwise than "
                "this guard can: after `${`, `$'`, `((` or `$[`, at a line ending in a "
                "backslash, or with a delimiter word running on past its quote. Put the "
                "heredoc on a plain line of its own, or write the text with the Write tool. "
                "docs/secret-dump-guard.md has the rule." % ambiguous[0])
    return None


def main():
    global PAYLOAD_CWD
    try:
        payload = json.load(sys.stdin)
        cwd = payload.get("cwd")
        PAYLOAD_CWD = cwd if isinstance(cwd, str) else None
        reason = decide((payload.get("tool_input") or {}).get("command") or "")
    except UnicodeDecodeError:  # a legacy multibyte locale (issue #270): refuse, never fail open
        print(json.dumps(deny("the command cannot be decoded in this locale and is refused: "
                              "rewrite it in ASCII, or put it in a script")))
        sys.exit(0)
    except Exception as exc:  # noqa: BLE001 — every failure fails open, visibly
        print(json.dumps({"systemMessage":
                          f"block-secret-dump: guard failed ({type(exc).__name__}); "
                          "this command was not checked for credential dumps"}))
        sys.exit(0)
    if reason:
        print(json.dumps(deny(reason)))
    sys.exit(0)


if __name__ == "__main__":
    main()
