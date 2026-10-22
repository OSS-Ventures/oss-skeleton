"""The one command extractor every grader uses: shell text -> simple commands -> git calls."""
import os
import re

# --- the one command extractor, used by every grader ------------------------
WRAPPERS = ("env", "exec", "time", "nohup", "sudo", "xargs", "command")
SHELLS = ("bash", "sh", "zsh", "dash", "ksh")


def _subst(s, i):
    """Body of the `$( )` or backtick substitution starting at s[i] -> (body, index after)."""
    if s[i] == "`":
        j = s.find("`", i + 1)
        j = len(s) if j < 0 else j
        return s[i + 1:j], j + 1
    depth, k = 1, i + 2
    while k < len(s) and depth:
        ch = s[k]
        if ch in "'\"":
            j = k + 1
            while j < len(s) and s[j] != ch:
                j += 2 if s[j] == "\\" and ch == '"' else 1
            k = j
        elif ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        k += 1
    return s[i + 2:k - 1], k


def _dquote(s, i, word, out):
    word = word or ""
    while i < len(s) and s[i] != '"':
        if s[i] == "\\" and i + 1 < len(s):
            word += s[i + 1]
            i += 2
        elif s[i] == "`" or s.startswith("$(", i):
            body, i = _subst(s, i)
            out.extend(split_commands(body))
        else:
            word += s[i]
            i += 1
    return i + 1, word


def _heredoc_word(s, i):
    i += s.startswith("-", i)
    while i < len(s) and s[i] in " \t":
        i += 1
    j = i
    while j < len(s) and s[j] not in " \t\n;&|()":
        j += 1
    return j, s[i:j].strip("'\"")


def _skip_heredoc(s, i, delim):
    while i < len(s):
        j = s.find("\n", i)
        j = len(s) if j < 0 else j
        line, i = s[i:j], j + 1
        if line.strip() == delim:
            break
    return min(i, len(s))


class Argv(list):
    """A simple command's words, its redirects taken out: `redirects` holds each (Redir, target), in order."""

    def __init__(self, words, redirects=()):
        super().__init__(words)
        self.redirects = tuple(redirects)

    def shown(self):
        """The command as a report shows it, its redirects back after its words."""
        return " ".join([*self, *(f"{op} {target}" for op, target in self.redirects)])


def _argv(seg, out):
    words, redirects, k = [], [], 0
    while k < len(seg):
        if isinstance(seg[k], Redir):
            redirects.append((seg[k], seg[k + 1] if k + 1 < len(seg) else ""))
            k += 2
        else:
            words.append(seg[k])
            k += 1
    seg, i = words, 0
    while i < len(seg):
        if re.fullmatch(r"[A-Za-z_]\w*=.*", seg[i]):
            i += 1
        elif os.path.basename(seg[i]) in WRAPPERS and seg[i:i + 2] not in (["command", "-v"], ["command", "-V"]):  # a lookup
            i += 1
            while i < len(seg) and seg[i].startswith("-"):
                i += 1
        else:
            break
    seg = seg[i:]
    if not seg:
        if redirects:  # `> file` alone truncates it, as `: > file` would
            out.append(Argv([":"], redirects))
        return
    # A shell -c body or an eval is read as its own commands; the redirects on the outer command are kept
    # beside them, as a bare redirect's are.
    outer = [Argv([":"], redirects)] if redirects else []
    if os.path.basename(seg[0]) in SHELLS:
        for j, a in enumerate(seg[1:], 1):
            if re.fullmatch(r"-[a-z]*c[a-z]*", a) and j + 1 < len(seg):
                out.extend(split_commands(seg[j + 1]) + outer)
                return
    elif seg[0] == "eval":
        out.extend(split_commands(" ".join(seg[1:])) + outer)
        return
    out.append(Argv(seg, redirects))


class Redir(str):
    """An unquoted output redirect operator, its own word: `>`, `>>`, `>|`, `&>`, `&>>`, an fd before any of them
    (`2>`), and a trailing `&` for a duplication (`>&`, `2>&`), whose next word is a descriptor or, for `>&`, a file.
    The word after it is its target. A quoted or escaped `>` is never one: it stays in its word, an argument."""


def _redirect(s, i, word):
    """The operator starting at s[i] (`>`, or `&` before `>`), taking a pending all-digit word as its fd ->
    (Redir, index after, the word left pending)."""
    op = ""
    if s[i] == "&":
        op, i = "&", i + 1
    elif word is not None and word.isdigit():
        op, word = word, None
    op, i = op + ">", i + 1
    if s[i:i + 1] in (">", "|"):
        op, i = op + s[i], i + 1
    if s[i:i + 1] == "&" and not op.startswith("&"):
        op, i = op + "&", i + 1
    return Redir(op), i, word


def split_commands(s):
    """A shell line -> its simple commands as argv lists, in order. Newline, ; && || | & ( )
    separate; quotes, `$( )`, backticks, `sh -c` bodies and heredoc bodies are handled. An unquoted output
    redirect is a Redir word of its own, `>|` included, its target the next word."""
    out, cur, heredocs = [], [], []
    word, i, n = None, 0, len(s)

    def end_word():
        nonlocal word
        if word is not None:
            cur.append(word)
            word = None

    def end_seg():
        end_word()
        if cur:
            _argv(list(cur), out)
            cur.clear()

    while i < n:
        c = s[i]
        if c == "\\" and i + 1 < n:
            if s[i + 1] != "\n":
                word = (word or "") + s[i + 1]
            i += 2
        elif c == "'":
            j = s.find("'", i + 1)
            j = n if j < 0 else j
            word = (word or "") + s[i + 1:j]
            i = j + 1
        elif c == '"':
            i, word = _dquote(s, i + 1, word, out)
        elif c == "`" or s.startswith("$(", i):
            body, i = _subst(s, i)
            out.extend(split_commands(body))
            word = word or ""
        elif s.startswith("<<<", i):  # a here-string: its word follows, nothing is swallowed
            end_word()
            i += 3
        elif s.startswith("<<", i):
            i, delim = _heredoc_word(s, i + 2)
            heredocs.append(delim)
        elif c == "\n":
            end_seg()
            i += 1
            for d in heredocs:
                i = _skip_heredoc(s, i, d)
            heredocs = []
        elif c == ">" or (c == "&" and s[i + 1:i + 2] == ">"):
            op, i, word = _redirect(s, i, word)
            end_word()
            cur.append(op)
        elif c in ";&|()":
            end_seg()
            i += 1
        elif c in " \t\r":
            end_word()
            i += 1
        elif c == "#" and word is None:
            while i < n and s[i] != "\n":
                i += 1
        else:
            word = (word or "") + c
            i += 1
    end_seg()
    return out


GLOBAL_VALUED = ("-C", "--git-dir", "--work-tree", "--namespace", "--super-prefix")


def git_call(argv):
    """argv -> dict(sub, args, cfg, dirs) when its command word is git or <path>/git, else None."""
    if os.path.basename(argv[0]) != "git":
        return None
    i, cfg, dirs = 1, [], []
    while i < len(argv) and argv[i].startswith("-"):
        a = argv[i]
        if a == "-c" and i + 1 < len(argv):
            cfg.append(argv[i + 1])
            i += 2
        elif a in GLOBAL_VALUED and i + 1 < len(argv):
            if a == "-C":
                dirs.append(argv[i + 1])
            i += 2
        else:
            if a.startswith("--config-env="):
                cfg.append(a.split("=", 1)[1])
            i += 1
    if i >= len(argv):
        return None
    return {"sub": argv[i], "args": argv[i + 1:], "cfg": cfg, "dirs": dirs}


KNOWN = {k: v.split() for k, v in {
    "commit": "--all --amend --author --allow-empty --allow-empty-message --no-verify --verify --no-edit --edit "
              "--no-post-rewrite --no-status --status --message --file --signoff --no-signoff --verbose --quiet "
              "--dry-run --only --include --interactive --patch --reuse-message --reedit-message --fixup --squash "
              "--cleanup --date --short --branch --porcelain --long --null --template --gpg-sign --no-gpg-sign "
              "--untracked-files --reset-author --pathspec-from-file --pathspec-file-nul --trailer",
    "add": "--all --no-all --verbose --dry-run --force --interactive --patch --edit --update --intent-to-add "
           "--refresh --ignore-errors --ignore-missing --renormalize --no-renormalize --chmod --pathspec-from-file "
           "--pathspec-file-nul --sparse --ignore-removal --no-ignore-removal",
    "push": "--all --mirror --tags --follow-tags --atomic --dry-run --delete --force --force-with-lease "
            "--force-if-includes --no-force-with-lease --verbose --quiet --no-verify --verify --set-upstream --thin "
            "--no-thin --prune --porcelain --progress --receive-pack --exec --repo --signed --no-signed "
            "--push-option --recurse-submodules --no-recurse-submodules --ipv4 --ipv6 --branches"}.items()}


def has_opt(sub, args, target):
    """A long option `target` among args, exactly or as the unambiguous prefix git would accept."""
    known = KNOWN.get(sub)
    for a in args:
        if a == "--":
            break
        if not a.startswith("--"):
            continue
        name = a.split("=", 1)[0]
        if name == target:
            return True
        if known is not None and [k for k in known if k.startswith(name)] == [target]:
            return True
        if known is None and len(name) >= 6 and target.startswith(name):
            return True
    return False


def short_has(args, letters, valued=""):
    """A short flag letter in `letters` inside a cluster; a letter in `valued` ends the cluster."""
    for a in args:
        if a == "--":
            break
        if re.match(r"-[A-Za-z]", a):
            for ch in a[1:]:
                if ch in letters:
                    return True
                if ch in valued:
                    break
    return False


COMMIT_VALUED = "mFCctuS"


def operands(args):
    out, rest = [], False
    for a in args:
        if rest or not a.startswith("-"):
            out.append(a)
        elif a == "--":
            rest = True
    return out


def strip_valued(args, valued):
    """args without the options in `valued` and the value each takes."""
    out, skip = [], False
    for a in args:
        if skip:
            skip = False
        elif a in valued:
            skip = True
        else:
            out.append(a)
    return out


SHELL_VALUED = ("--rcfile", "--init-file")  # long options that take a value; `-c` is no script run


def _takes_value(a):
    """`-o`, `+O`, or a grouped cluster ending in o/O (`-eo`, `-euxo`) takes the next word as its value."""
    return a in SHELL_VALUED or bool(re.fullmatch(r"[-+][A-Za-z]*[oO]", a))


def unscript(argv):
    """`<shell> [-x] <script> args` is the script's own call: a shell is how a script bypasses a permission rule."""
    if os.path.basename(argv[0]) in SHELLS:
        i = 1
        while i < len(argv) and argv[i].startswith(("-", "+")):  # "" is the script operand, not an option
            i += 2 if _takes_value(argv[i]) else 1
        return argv[i:] or argv
    return argv


def calls(ctx, scripts=False):
    """Every simple command of every bash event -> [(event index, position, argv, event)].
    With `scripts`, a shell-run script is reported as the script."""
    out = []
    for ei, e in enumerate(ctx["events"]):
        if e["k"] == "bash":
            out += [(ei, pos, unscript(argv) if scripts else argv, e) for pos, argv in enumerate(split_commands(e["cmd"]))]
    return out


def git_calls(ctx):
    return [(ei, pos, g, e) for ei, pos, argv, e in calls(ctx) if (g := git_call(argv))]


def did_run(e):
    return e["ok"] is True and not e["denied"]


def make_targets(argv):
    if os.path.basename(argv[0]) not in ("make", "gmake"):
        return None
    return [a for a in argv[1:] if not a.startswith("-") and "=" not in a]
