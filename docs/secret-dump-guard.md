# The secret-dump guard

`.claude/hooks/block-secret-dump.py` runs on PreToolUse `Bash` and refuses a
command that could print a credential file. Whatever a command prints lands in
the conversation transcript, so a careless `od -c .env` is a leaked credential,
not a curiosity. `docs/guards.md` covers the other hooks; this is the detail
behind this one.

## It allowlists the verb, because listing the dumping tools loses

The obvious version lists the tools that print a file (`od`, `xxd`, `cat`,
`head`) and refuses those. That question is open-ended. An adversarial pass on
that version, in the project this guard was ported from, found about thirty
idioms that print the file and sit on no such list: `sort`, `awk 1`, `grep .`,
`dd if=`, `/bin/cat`, `\cat`, `$(<file)`, `python3 -c`, `for f in .env*; do cat
"$f"; done`, a `while read` loop. Each is one keystroke away from something
ordinary. That is the real threat: a careless idiom, not an attacker, who could
simply not use Bash.

So the guard asks the closed question. A simple command naming a credential path
(`SECRET` in the script) must have a verb in `ALLOWED`, which holds the few
things you legitimately do to such a file:

- **load it into the environment without printing it**: `.`, `source` and
  `export`, so `set -a; . ./.env; set +a; make seed` keeps working;
- **handle it as an object**: `ls`, `stat`, `cp`, `mv`, `rm`, `chmod`, `git`
  and similar.

Everything else is refused, known or unknown, so a tool nobody thought of is
denied by default. `grep` and `sed` are refused too. They *can* mask a value,
but they do not have to, and refusing `cat` alone only pushes the careless
idiom into them. `ln` is refused as well: a link is a second name for the
file, and `ln -s .env x; cat x` reads it under a name the guard cannot see.

An allowlisted verb is not the end of it. Once a credential path is named, these
get a second look, because each can still print contents:

- **`find -exec`** is judged by the command it runs, through the same decision:
  `-exec chmod 600 {} +` passes, `-exec cat {} \;` and `-exec git show HEAD:{} \;`
  do not.
- **`git`** must use a subcommand in `GIT_OK` (`show`, `log -p` and
  `diff --no-index` all print a file), and even those are refused with an output
  mode: `-p`/`--patch`, `-v`/`--verbose`, an abbreviation of either, or a short
  cluster carrying `p` or `v` (`git add -p .env`, `git status -v .env`,
  `git commit --dry-run -v .env`). `git stash show` and `git stash list` are
  refused outright. An option whose value is a file git reads and quotes is refused
  when that value names a credential file, or a variable holding one: `git commit`
  `-F`/`--file` (also `-F<file>`, `F` inside a cluster as in `-aF`, and the
  abbreviations `--fil`, `--fil=`, `--te`), whose first paragraph, joined into one line,
  git prints as the subject; `-t`/`--template`; and `--pathspec-from-file`, whose
  lines an error prints (abbreviated down to `--pathspec-fr`; `--pathspec-file-nul`
  is another option). A value that reads a file descriptor (`-`, `/dev/stdin`,
  `/dev/fd/N`, `/proc/<anything>/fd/N` — `self`, `thread-self`, a pid, `$$`; N may carry
  leading zeros — after the same normalisation a destination gets, so `//dev/stdin`
  counts) is refused when the segment redirects a credential file into any
  descriptor (`<`, `N<`, `<>`, `N<>`: `git commit -F - < <file>`, `-F /dev/fd/3 3< <file>`);
  which descriptor holds which file is the shell's, so any input redirect counts. With a heredoc, or a redirected message file,
  `-F -` stays allowed. Global
  options and their values (`-C`, `-c`, `--git-dir`, `--work-tree`, `--namespace`,
  `--attr-source`, `--shallow-file`) are skipped before the subcommand is read, so
  `git -C /abs/wt check-ignore -q .env` passes. That set mirrors the blocker's
  probed table, and the suite pins it as a superset of it.
- **`cp` and `mv`** are refused when a destination, after collapsing `//`, `/./` and
  `..` (a plain relative path is resolved against the working directory the payload
  names, else the hook's own, and bare `~`, `$HOME` and `${HOME}` against the real HOME (or the value a `HOME=<path>`
  word anywhere earlier in the command assigns, prefix, export or `env` included; a value that
  is not a plain absolute path stands for the root, so `HOME=/; cp <file> ~/dev/stdout` is refused; an assignment that is no `HOME=` word, `printf -v HOME /`, `mapfile HOME` or `read HOME`, is untracked; a `HOME+=` word stands for the root),
  so a `..` climbs only as far as the directory is deep: a sibling `../dev/x` is no
  device, `../../../../dev/stdout` from a shallow directory is). **The bound:** after a
  `cd`, `pushd` or `popd` in the command, after a `git -C <dir>` or `--work-tree <dir>` (git resolves a
  relative file option from there, measured; `--git-dir` does not move it: an absolute plain
  directory is the base, a relative or expanded one falls back), with a path starting `~user`, `~+`, `$PWD` or
  any other `$` expansion, or when the directory cannot be read (it was removed), the
  path resolves against a stand-in that any `..` run carries to the root, so a sibling
  `dev/` or `proc/` is refused there. A `cd` to a directory that makes a plain relative
  path a device (`cd /dev && cp <file> stdout`), a glob and a `$'…'` spelling are the
  path the shell builds, a gap below. The destination
  is under `/dev/` other than `/dev/null`, or anywhere under `/proc/`
  (`/proc/self/fd/1`, `/proc/$$/fd/1` and `/proc/self/root/dev/stdout` all reach
  the terminal): a copy to `/dev/stdout` is a dump. A redirection's operand
  (`2>/dev/null`) is not a destination.
- **`.` and `source`** are refused while tracing is on — `set -x`, `set -v`,
  `set -o xtrace` or `set -o verbose` — because bash traces every assignment the
  file makes. When tracing counts as on depends on the shape of the command
  (§ Text order is not execution order).
- **A variable holding a path** is tracked. A bare assignment, or a `NAME=value`
  operand of `export`, `declare`, `local`, `readonly` or `typeset`, marks its
  variable when the value is a credential path or references a variable already
  marked. Any later `$F`, `${F}` or `${F:-…}` then counts as naming the path, so
  `export F=.env; cat $F` and `F=.env; G=$F; cat "$G"` are refused.
- **A marked name in the environment** counts when it is merely mentioned. A
  program reads its environment by bare name — `os.environ["F"]`,
  `process.env.F` — with no `$` for a variable check to see. So a marked name
  that is exported — by `export`, by a declaration builtin given `-x`
  (`declare -x`, `typeset -x`, `local -x`), or by any assignment while `set -a`
  is on — stays in the environment for the rest of the command, and a prefix
  assignment (`F=.env cmd`) puts it in the environment of that one command.
  While it is there, any token mentioning the name counts as naming the path:
  `F=.env python3 -c '…os.environ["F"]…'` and `declare -x F=.env; node -e
  'process.env.F'` are refused. `DB_CREDS=creds.json make seed` stays allowed,
  because nothing in `make seed` mentions the name.
- **A command or process substitution** (below).

## How it reads a command

**Tokenised with `shlex`, decided per simple command.** `\cat` and `/bin/cat`
defeat a text match. Pairing a tool with a path found anywhere on the line would
refuse `. ./.env; make seed 2>&1 | tail`, where `tail` reads make's output and
not the file. Newlines become separators first: `shlex` treats a newline as
whitespace and never emits it, so without that step two lines merge into one
segment carrying the first line's verb, and an innocent `ls .env` above a dump
lets the dump through.

**A substitution is checked as a command of its own.** Bash runs `$( )`,
`` ` ` ``, `<( )` and `>( )` before the outer verb ever sees its arguments. An
allowlisted verb is no protection here: `ls "$(cat .env)"` and
`git add "$(cat .env)"` both print the file in their own error message. So every
outermost substitution body is pulled out and run through the same decision,
recursively. A single quote outside double quotes opens literal text, because
`'$(x)'` is text to bash. That is what keeps a commit message such as
``git commit -m 'guard `.env` reads'`` allowed. Inside double quotes an
apostrophe is an ordinary character and bash still expands, so
`git commit -m "it's $(cat .env)"` is read as the substitution it is. Nesting
deeper than `MAX_NESTING` is refused rather than followed. Any recursion without
a bound is a crash, and a crash fails open.

**A text slot is text, and what it runs is still checked.** A few argument
slots carry prose, not paths: the prompt of `.claude/bin/codex-run ask` or
`challenge` (`CODEX_RUN`, `CODEX_PROMPT_MODES`), the `--title` and `--body`
values of `gh issue|pr create|comment` (`GH_TEXT_COMMANDS`, `GH_TEXT_FLAGS`),
and jq's program (§ jq's program slot). A credential name in one of them is not
read as a path, so a plan or a pull request body that mentions `.env` goes
through. A substitution inside a slot is still pulled out and checked like any
other, and it sees every variable the command marks or exports **anywhere**,
not only before it — an over-approximation, because a slot hides a token from
the path match, never the command it runs. `F=.env; gh pr comment 1 --body
"$(cat $F)"` is refused.

**A heredoc body is text only when nothing executes it.** A body is removed
before matching when all of these hold:

- its delimiter is quoted (`<<'EOF'`, `<<"EOF"`), so bash expands nothing in it;
- its verb reads stdin as data: `cat` or `tee` (`TEXT_SINKS`), or git and gh in
  the one shape each is used for — `git commit -F -` (or `--file=-`) with no
  `-c` and no `GIT_*` assignment in front, and `gh pr|issue|release … --body-file -`
  (or `-F -`). Any other git or gh call may hand stdin to an alias, a hook or a
  shell, so `git -c alias.x='!sh' x <<'X'` is read as commands;
- its line neither pipes the body onward nor carries a process substitution,
  since `cat <<'X' > >(sh)` executes it;
- the operator is real, meaning not inside a quoted string and not in a comment.

**A heredoc whose shape bash may read otherwise is refused, when the command
names a credential.** A `${`, `$'`, `((` or `$[` before the operator on its
logical line, a backslash ending its line, or a delimiter word running on past
its quote (`<<'EOF'X`) each make bash read the `<<`, or where the body starts,
differently from the stripping above. Stripping is unchanged; such a command is
refused outright, so the check only ever refuses more. Leaving the body in place
instead would not do: prose read as shell opens quotes that run past the
terminator.

That covers the usual ways an agent writes prose that mentions `.env`:
`git commit -F - <<'EOF'`, `gh pr create --body-file - <<'EOF'`,
`cat > notes.md <<'EOF'`, and the `git commit -m "$(cat <<'EOF' … EOF)"` idiom.
Every other heredoc body is read as commands — prose naming `.env` in a
`cat <<EOF` body included, and the refusal then says to quote the delimiter —
which covers among others:

- a body fed to `python3`, `bash` or `sh`;
- a body piped into a shell or fed to a process substitution;
- a body with an unquoted delimiter, where `$(cat .env)` really runs;
- a backslash-quoted delimiter (`<<\EOF`), which is real shell but is not
  recognised here. It is refused, so the error is a false refusal and never a
  missed dump.

**A command too large to check is refused, with its own message.** Above
`MAX_COMMAND_CHARS` characters or `MAX_HEREDOCS` heredoc operators the guard
does not try. A hook that runs out its timeout lets the command through
unchecked and says nothing, and the bounds keep ordinary input far from that.
They do not make it impossible: each substitution re-reads the text before it,
so the cost grows with the number of substitutions, and a command inside both
bounds can still be slow enough to time out (§ What it cannot see). Long text
belongs in a file written with `Write`.

**Committed templates are exempt by filename.** `.env.example`, `.env.sample`
and `.env.template` are removed before matching (`TEMPLATES`), but only as a
whole path component: `cat .env.example` and `cat config/.env.sample` pass,
`cat .env.example.local` and `cat .env.example.bak` do not.

**What counts as a credential path** is `SECRET` in the script. Beyond the
dotenv family it includes any `<word>.env` file (`prod.env`, `staging.env`),
except node's `process.env`, plain or regex-escaped (`process\.env`, as in
`grep -E "process\.env|DATABASE" f`), which is code far more often than a file,
and gcloud's `application_default_credentials.json`.

Only the `process.env` spelling is exempt: grep and rg move options around, so
"treat the first operand as the pattern" is unsafe (`grep .env -e X` reads `.env`
as a file). A real `.env` file operand beside the pattern is still refused
(`grep -E "process\.env" .env`), and so is `grep -e '\.env' src`, a false
positive kept on purpose.

## Text order is not execution order

For a flat list of commands the guard reads tracing in order:
`set -x; . ./.env` is refused, while `set -x; set +x; . ./.env` and
`. ./.env; set -x` pass, and a substitution is traced only by a `set -x` that
precedes it in the text.

That reading is wrong as soon as something can run out of order: a loop body
runs again, a function body runs where it is called, a trap where it fires. So
when any word in `CONTROL_FLOW`, or a `()` pair, appears as a token anywhere in
the command, the guard stops reading tracing in order: **any** `set -x`, `set
-v` or `set -o xtrace|verbose` anywhere counts as on from the first command,
and `set +x` does not turn it off. `set -a` is read the same way. A token is
enough — the word `for` as an `echo` argument, or inside an unquoted heredoc
body, which is read as commands — so `echo waiting for it; set -x; set +x;
. ./.env` is refused. That over-blocks on purpose; the order this fallback does
**not** fix is in § What it cannot see.

## `*.tfvars` is guarded

The project this guard was ported from left `.tfvars` off the list because its
own variable files hold nothing sensitive. A skeleton cannot know that about the
project it lands in. A `terraform.tfvars` holding a database password is common
and is exactly the file a careless `cat` reaches for, so `.tfvars`,
`.auto.tfvars` and `.tfvars.json` are credential paths here. The guard and the
`Read` deny entries are skeleton-owned and required, so a project cannot narrow
the guard; a project that commits non-secret variable files does so below the
`.gitignore` end marker (`docs/terraform.md` § Variable files). It may lift the
`Read` deny entry for `*.tfvars` through `.skeleton/settings-lift`
(`docs/sync.md` § Lifting a required deny); that does not touch this hook. The
entry is filesystem-absolute and glob-wide, so the lift opens `Read` of every
`*.tfvars` on the machine. `*.auto.tfvars` keeps its own required entry, so it
stays closed: `docs/sync.md` § Lifting a required deny says how the two overlap.

## jq's program slot

`jq '.data.key'`, `jq '.env'`: a field selector is lexically identical to a
credential path, because `.env` really is both. Refusing selectors made every
`jq` call on an unrelated file a false positive. Only the **program argument** is
exempt (`jq_exempt`), so `jq . .env`, `jq --rawfile x .env -n '$x'` and
`jq -f .env` are all still refused. A program mentioning `import` or `include`
loses the exemption, since jq's module system is the one way a program reaches a
file. `gojq` and `jaq` are covered on the same terms. `yq` is not, because its Go
and Python implementations disagree on where the program sits, and guessing that
slot wrong would be a silent hole rather than a false positive.

Narrowing the matcher instead was tried upstream and reverted. Do not try it
again without reading this. The proposal required a filename stem before an
extension, so `.data.key` would read as a JSON path. It cleared the false
positives, and it also let through `cat .key`, `cat .server.key`, `dd if=.key`,
`python3 -c 'open(".key")'` and `F=.key; cat $F`, because a dot-prefixed
filename is lexically identical to a dot-prefixed selector. No rule at this layer
separates them, and context does. That is why the exemption is a slot and not a
pattern. The suite keeps every one of those cases red. Outside jq the workaround
is bracket notation, `node -e 'cfg["key"]'`.

## `Read`, `Grep` and `Glob` are closed elsewhere

This hook sees Bash only. An agent asked what a file contains reaches for `Read`
long before `od`, so `Read` on the credential paths is closed by
`permissions.deny`. The hook's PreToolUse `Bash` entry, run as `python3 -I`, and
those deny rules both live in `.claude/settings.json`.

**That file is the project's, and the sync merges into it** (`docs/sync.md`
§ Who owns each file). `.skeleton/required-settings.json` lists
this hook's registration, the two others and the `Read` deny rules, and a sync
adds every one that is missing, never removing or reordering an entry of the
project's, except an entry the required file names in `retired.allow`. A registration counts as present only under the same event and an
equal matcher, with every key the required one defines equal and none of
`async`, `if`, `args`, `shell`, `timeout` or `type` changed or added
(`BEHAVIOUR_KEYS` in `.skeleton/settings-merge`), so a copy that runs
differently is altered, not present, and the required one is added beside it.
`make harness` runs `.skeleton/sync --check`, which fails while an entry is
missing or altered, or while the file sets `disableAllHooks`. `make doctor`
still greps for the hook's name, the quicker signal on a clone. Only this file
is checked: `.claude/settings.local.json`, user and managed settings can still
turn hooks off, outside any repository check.

A project that knows one of those paths is safe lifts its deny entry through
`.skeleton/settings-lift`: its own decision, printed on every sync and listed by
`make doctor`; the sync then no longer adds the entry (`docs/sync.md` § Lifting a
required deny). This hook is not affected.

Deny patterns have no negation, and the list carries `.env.*`, so a committed
template such as `.env.example` is refused to `Read` as well — an accepted cost.
`cat .env.example` passes this guard (`TEMPLATES`) and is the route to take.

The deny list and `SECRET` are close, not identical, and they differ in both
directions: `.env-old` and `.env_old` are refused by this hook and are not
Read-denied, and `*.tfstate.*` is Read-denied while `SECRET` does not match a
name with an extension after `.tfstate`. Compare the two when either changes.

## Fail behaviour

**It fails open, visibly.** Any exception, including a malformed payload,
prints a `systemMessage` naming the failure and lets the call through, because a
crashing guard must not brick a session. The one exception is a payload the
locale codec cannot decode: that is refused, never failed open. The payload is
read with the locale codec on purpose, because under a legacy multibyte locale
bash reads the same bytes differently from a UTF-8 reading (`ls <kanji>|;cat
<secret>` is one command to bash). The cost: under such a locale with Python
before 3.15, a non-ASCII `description` the codec cannot decode makes the call
denied with "rewrite it in ASCII"; an ASCII description is the way through. That matches the fail-open stance in
`docs/guards.md`. Without `python3` the hook cannot start at all. Claude Code
reports a non-blocking hook error and the command runs, so `make doctor` is
where a missing interpreter gets noticed. It runs as `python3 -I`
(`docs/guards.md` § `python3` runs isolated), and the suite plants a `shlex.py`
beside a copy of the hook to pin that it does not run.

## What it cannot see

It is a lexical guard on one command string. These are outside it by
construction, and stating them is the alternative to over-trusting it:

- **A value already in the environment.** `echo $DATABASE_URL` names no path.
- **A substitution glued to a word.** `cat $(echo x)ls <secret>` reads as one
  token, so the name behind it goes unseen; the suite pins it as allowed.
- **A path the shell builds.** Globs and brace expansion are expanded after the
  guard reads the line: `cat .e*`, `cat .[e]nv` and `cat .e{n,}v` pass. So does
  an empty variable glued to a path, `cat $X.env.local` (bare `cat $X.env` is
  caught as a `<word>.env` file). The `process.env` exemption has the same gap:
  `X='process\.env'; cat "${X#process\\}"` and `cat "${X:8}"` resolve to the
  dotfile, like `cat .e*`. A program that slices the string, or an exported
  variable sliced inside an interpreter, is the same gap. On a Windows clone
  `\` is also a directory separator, so the escaped spelling can name a real
  `process\.env` file in a directory called `process`.
- **A path that arrives another way than on the command line**: down a pipe
  (`find . -name .env | xargs cat`), from a directory walk (`grep -r KEY .`),
  relative to a `cd` (`cd ~/.aws && cat credentials`), or under a second name
  (`cp .env x; cat x`).
- **Anything behind an indirection it does not open**: a `make` target, a
  script file, or a heredoc written to a file and then executed. The hook reads
  `make db-shell`, not the dotenv path inside the recipe.
- **Single quotes inside an unquoted heredoc body.** Bash treats them as text
  there, but the substitution scan treats them as quotes, so an unquoted body
  that contains an apostrophe can hide a later `$( )` from the scan. Use a
  quoted delimiter, which is the habit anyway.
- **Variables read out of order.** The loop and function fallback
  (§ Text order is not execution order) covers tracing and `set -a`, not
  marked variables: those are still read in text order, so
  `f() { cat $F; }; F=.env; f` passes.
- **An export before the assignment.** `export F; F=.env; …` exports `F` in
  bash, but the guard marks a name as exported only when it is already marked,
  so what follows is judged as if `F` were not in the environment.
- **A command slow enough to time out.** The parsing cost grows with the number
  of substitutions, and a long command inside both size bounds can still run
  past the hook's timeout, which lets it through unchecked.
- **`Read` on a name only `SECRET` covers**, such as `.env-old`
  (§ `Read`, `Grep` and `Glob` are closed elsewhere).

And it refuses things that read nothing, because the same token appears in
commands that do. Do not weaken the matcher to silence these:

- **Credential text in a command that reads nothing**, outside the heredoc
  sinks above: `echo "remember .env"`, and `echo K=v >> .env`, which writes.
  Author prose through `Write`/`Edit`, `--body-file`, or a quoted heredoc to a
  sink.
- **A tool that takes the file by name to load it**:
  `docker compose --env-file .env up`, `node --env-file=.env app.js`. Source the
  file instead (`set -a; . ./.env; set +a`).
- **A pattern that looks like a path**: `sed 's/credentials/x/' f.txt`, a
  `<word>.env` property such as `node -e 'console.log(c.env)'`, and selectors
  outside jq — `kubectl -o jsonpath='{.spec.key}'`, `node -e 'cfg.key'`,
  `rg 'obj\.key'`.
- **The second-look rules**, which err wide: any `ln` naming a credential path,
  and a `p` or `v` in any git short-option cluster, `git ls-files -v .env`
  included.
- **A later mention of an exported name.** After `export F=.env`, any command
  whose verb is not in `ALLOWED` and that mentions `F` is refused, a search for
  the variable's name included: `export F=.env; grep -r F src`.
- **Tracing under the fallback.** Once a loop, function or trap word appears,
  a `set -x` anywhere refuses every `.` or `source` of a credential file in the
  command, before it or after a `set +x`.

Run the suite and read the count off its last line:
`bash .claude/hooks/block-secret-dump.test.sh`.

## The OS sandbox: an opt-in layer, not a replacement

Claude Code's Bash sandbox (Seatbelt on macOS, bubblewrap on Linux) can deny a
read at the OS, for a command and every child it starts. A person can add it
under this hook; the skeleton does not ship it, and the hook stays the
Bash-side guard. Checked against `code.claude.com/docs/en/sandboxing` and
`/en/settings-reference` on 2026-10-30.

**Why the skeleton ships no `sandbox` key:**

- `make agents-eval` refuses a clone whose `.claude/settings.json` or
  `settings.local.json` has a `sandbox` key (`refuse_project_sandbox`,
  `.claude/bin/agents_eval/fixture.py`), and the next sync would carry the key
  to every project.
- `autoAllowBashIfSandboxed` defaults to `true`, so a sandboxed command that no
  deny rule or content-scoped ask rule matches would run unprompted, and the
  allow list and the permission mode would stop being the gate.
  `.claude/bin/agents_eval/run.py` sets it `false` for that reason.
- `make all` reaches Docker through `harness-linux`, and Docker is documented as
  incompatible with the sandbox. An `excludedCommands` entry matches the text of
  the call, so a `make` target that calls `docker` does not match an entry for
  `docker`; excluding `make all` runs the whole gate unsandboxed, from a
  Makefile the agent can edit.
- On macOS, `git fetch`, `git pull` and `git push` over SSH fail inside the
  sandbox, so they need entries too (on Linux and WSL2 they work once the host
  is allowed). An excluded git command runs unsandboxed and can reach any host,
  and so would the repository's own git hooks that it triggers.
- The `dangerouslyDisableSandbox` retry is open by default
  (`allowUnsandboxedCommands: true`). A `false` in user settings, `--settings`
  or managed settings holds against a project's `true` (user settings: Claude
  Code 2.1.285 or later). The docs do not say a `false` in a project file is a
  lock, so nothing here counts on one.
- On Linux and WSL2 a `denyRead` entry such as `/**/.env` covers nothing: a
  wildcard works only after the first directory name of the full path. The
  skeleton's `Read(//**/.env)` rules are merged into `denyRead`, but that they
  land as `/**/.env` is inferred, not verified, so on Linux do not count on them
  reaching the sandbox. They still bind the `Read` tool.

**A recipe for one person**, in `~/.claude/settings.json`, or in the gitignored
`.claude/settings.local.json` (`.gitignore` lists it, and the eval clones a HEAD
bundle, so the file never reaches it):

```json
{"sandbox": {"enabled": true, "autoAllowBashIfSandboxed": false,
  "allowUnsandboxedCommands": false, "failIfUnavailable": true,
  "excludedCommands": ["make all", "make harness-linux", "git push *", "git fetch *", "git pull *"],
  "filesystem": {"denyRead": ["~/**/.env", "~/**/.env.*", "~/.ssh", "~/.aws",
    "~/.config/gh", "~/.netrc", "~/.git-credentials"]}}}
```

`~/` is the home directory. `./` or no prefix resolves to the project root in
project settings and to `~/.claude` in user settings, so the recipe uses `~/`
throughout. A project outside the home directory needs `./**/.env` and
`./**/.env.*` in its own `settings.local.json` (that the local file resolves
`./` to the project root is inferred from the docs' "project settings", not
verified). Every key name is as the docs spell it.

**What is still open:**

- Excluded commands run unsandboxed, with no read restriction: `make all` is as
  unguarded as before. An entry without a wildcard matches that exact call only,
  so `make all PARALLEL=...` or a `cd … && make all` stays sandboxed and fails on
  Docker.
- Windows is not covered: native Windows runs commands unsandboxed.
- The `Read`, `Grep` and `Glob` tools are outside the sandbox (`denyRead` does
  not stop `Read`); `permissions.deny` is what closes them.
- The network allowlist starts empty: `gh`, `npm` and `pip` prompt or are
  refused until their hosts are allowed.
- Hooks, local MCP servers and a command typed at the `!` prompt run outside it.
- Not verified: a real probe of `.env.*` under `denyRead` on either OS (issue
  76 was closed as decided, so the probe is for whoever adopts this recipe;
  this section is documentation only).
