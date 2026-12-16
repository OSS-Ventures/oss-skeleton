# Guards — reference

The rules are in `AGENTS.md` § Hooks and `.claude/rules/skeleton-hooks.md`. This is the detail behind them: how the
permission matcher actually decides, what that means for the guard's completeness
target, and where each layer stops. the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md) carries what each of
these cost to learn.

## Three layers, and what each covers

| Layer | Enforced by | Covers |
| ----- | ----------- | ------ |
| `.githooks/` | Git itself | Every client — Claude Code, Codex, a terminal, an IDE, an agent nobody planned for |
| `.claude/hooks/` | Claude Code | Claude Code sessions only |
| Permission rules | Claude Code | Which commands run without asking a human (`allow`), and which credential paths `Read` refuses (`deny`, § The `Read` deny list) |

The lower a guard sits, the more clients it covers. That is why the
branch guard lives in Git and not in an agent hook. Outside all three, on the
host, sits branch protection (§ Branch protection), which no client can skip.

## The `Read` deny list

The secret-dump hook (`docs/secret-dump-guard.md`) sees Bash only. An agent asked what a file contains reaches for `Read`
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
required deny). The hook is not affected.

Deny patterns have no negation, and the list carries `.env.*`, so a committed
template such as `.env.example` is refused to `Read` as well — an accepted cost.
`cat .env.example` passes this guard (`TEMPLATES`) and is the route to take.

The deny list and `SECRET` are close, not identical, and they differ in both
directions: `.env-old` and `.env_old` are refused by this hook and are not
Read-denied, and `*.tfstate.*` is Read-denied while `SECRET` does not match a
name with an extension after `.tfstate`. Compare the two when either changes.

## Branch protection

The remote layer, on the host: the server refuses what a client was
never made to check. The local `.githooks/` guard stops a commit or push to
`main` only on a clone where `core.hooksPath` is set (AGENTS.md § Setup), and
`--no-verify` skips it. Branch protection is what holds on the server side
whatever the client, so every project sets it, with or without Maestro. It is configured on the host, not in this repo, so no suite here checks it.

Required, and it must be configured rather than merely switched on:

- require a pull request before merging, **at least one approval**;
- **dismiss stale approvals** when new commits are pushed, and require approval
  of the most recent push;
- require the `make harness`, `make all` and `action pins` checks, the job names
  `.github/workflows/gate.yml` reports. With `shards` in `.skeleton/project.json`
  the `make all` job is the aggregator over the `gate-shard` legs and keeps its
  name, so the legs themselves are never required checks (`docs/project-json.md`
  § Runners and shards). With `gate.skip_draft_gate`, `make all` reports
  skipped, or its aggregator success, and `make harness` and `action pins` skipped, on a draft
  pull request, and all run when the draft is marked ready for review
  (`docs/project-json.md` § Cheaper pull request runs). With `gate.skip_paths`, `make all` reports success without running
  on a pull request into the default branch whose every changed file matches a
  listed glob, never on a push, another base, a protected path or a path
  outside printable ASCII (`docs/project-json.md` § Skipping `make all` on listed
  paths). `gate.cache` changes no check: `make all` restores its caches and
  only a run of `main` saves them (a push, and with `skip_tested_tree` the nightly run), a guard `workflows.test.sh` holds by
  comparing every cache step whole (`docs/project-json.md` § Restoring a toolchain
  cache in the gate);
- **`gate decision` and `tested tree` are never required checks.** They exist
  only under `gate.skip_tested_tree`, `skip_when_checked_by` or
  `skip_when_attested`, and a required one that a run skips, or that is absent,
  would block or pass for the wrong reason. **A skipped required check passes**,
  and every skip rests on a proof: the heavy jobs open their condition with
  `always()` and skip only on a decision output of exactly `true`, so a decision
  that failed, was skipped or was cancelled leaves them running
  (`docs/project-json.md` § Skipping a tree already tested on main). `gate.skip_make_all_job`
  keeps `make all` in the file under `if: ${{ false }}`, so a rule requiring it
  still finds a check and reads it as passing: turn it on only for a project that
  runs `make all` elsewhere and gates it there;
- **a verdict is trusted as far as its source**: a check run is as strong as the
  gate configuration of the app that posts it, and a local attestation as the
  write permission of whoever posts the status. `gate-verdict` takes
  `.permission` `admin` or `write`, never a role name, and refuses a bot, a fork
  and a head whose merge brings code the proof never saw (`docs/project-json.md` § Trusting
  a gate already run on the head). Both sources are experimental until a canary
  has seen them on real GitHub, and the tested-tree record has the residual
  `docs/project-json.md` § Skipping a tree already tested on main states;
- **no bypass for apps or administrators** — the box most often left ticked;
  any app whose token can write contents is one of those apps;
- block force pushes.

Requiring `make all` costs nothing on an unfilled gate: the job still runs and
reports success, skipping its toolchain, the harness hand-off and `make all` while `make
gate-ready` says the gate is unfilled (AGENTS.md § Gate), so it is not a permanently red required check. It
starts gating the moment the project fills its targets in, with no change to the
protection rule.

## The permission matcher

Two behaviours decide what the guard has to cover, and both are easy to get
wrong by reading the allowlist as a set of substrings.

**How a rule ends decides what it matches.** `:*` and a space before `*` are a
prefix that stops at a word boundary — `Bash(git diff:*)` is equivalent to
`Bash(git diff *)`, and the space is part of the rule. A bare trailing `*` is a
plain string prefix. A rule with **no** trailing wildcard is an exact match, not
a prefix. So:

| Rule | Matches | Does not match |
| ---- | ------- | -------------- |
| `Bash(git diff:*)` | `git diff`, `git diff --stat` | `git difftool` |
| `Bash(git fetch origin)` — exact | `git fetch origin` | `git fetch origin --prune`, `git fetch --all` |
| `Bash(ls*)` — no space | `ls -la`, `lsof` | |
| `Bash(git fetch)` — no wildcard | `git fetch` | `git fetch origin`, `git fetch --upload-pack=<cmd>` |

A removed rule matches nothing: `Bash(rg:*)` went on 2026-11-05, so every `rg`
command prompts.

The no-wildcard row is the one an instrument gets wrong in the dangerous direction:
read as a prefix, an exact rule makes a form look auto-approved when it prompts,
which overstates the guard's mandatory surface. `.claude/bin/allowlist-reach`
reads each rule by its ending, and its suite pins the exact case.

The consequence worth holding on to: a command that does not *begin* with an
allowlisted prefix prompts a human, whatever dangerous option it carries.

**The matcher strips wrappers before matching**: `timeout`, `time`, `nice`,
`nohup`, `stdbuf`, `command`, `builtin`, zsh's `noglob`, and a bare `xargs`
(with flags, `xargs` is matched as itself). It also strips a leading assignment
of a small set of known-safe environment variables. So `timeout 30 <allowed
command>` is auto-approved, and `dangerous-actions-blocker.sh` resolves the
command word past the same wrappers plus `sudo`, `doas`, `env` and the shell
keywords.

A rule with a `*` in the middle is wider than it looks. The vendor docs say of
`Bash(git * main)` that the wildcard covers every subcommand *and every option
before it*, "including `-c`, which makes git run a program you name." This repo
has no such rule, deliberately.

## The bounded completeness target

**The guard's job is to cover what the allowlist auto-approves. Nothing more.**

That bound is the difference between a finite job and an endless one. "Every way
git can execute something" failed three review cycles in a row. "Every way a
command the allowlist auto-approves can execute something" is a list you can
finish, because the allowlist is short and you wrote it.

Measured on this repo, against the seventeen forms below — every one of which
runs a command, and all of which were reproduced doing so. **Not only git**:
the table was git-only for three cycles while the sentence it supports is about
the whole allowlist, so its answer was measured over a narrower population than
the claim — the mismatch `docs/standards.md` § Conventions names.

| Form | Auto-approved? |
| ---- | -------------- |
| `git fetch --upload-pack=<cmd> <repo>` | no since 2026-11-05 (was: via `Bash(git fetch:*)`); the hook still blocks it |
| `git fetch --upl=<cmd> <repo>` (abbreviation) | no since 2026-11-05; the hook still blocks it |
| `git -c core.sshCommand=<cmd> fetch ssh://…` | no |
| `git -c alias.X='!<cmd>' X` | no |
| `git -c core.fsmonitor=<cmd> status` | no |
| `git -c pager.log=<cmd> log` | no |
| `git -c protocol.allow=always clone "ext::<cmd>"` | no |
| `git rebase -x '<cmd>' HEAD~2` | no |
| `git difftool -x '<cmd>'` | no |
| `git bisect run <cmd>` | no |
| `git submodule foreach '<cmd>'` | no |
| `git filter-branch --tree-filter '<cmd>'` | no |
| `git config core.sshCommand '<cmd>'` | no |
| `GIT_SSH_COMMAND='<cmd>' git fetch ssh://…` | no |
| `rg --pre <script> <pattern> <file>` | no since 2026-11-05 (was: via `Bash(rg:*)`); the guard still blocks it |
| `rg --hostname-bin <script> …` | no since 2026-11-05; the guard still blocks it |
| `gh api -X POST /repos/o/r/git/refs` | no |

**None** is auto-approved since 2026-11-05, when `Bash(rg:*)` was removed and
`Bash(git fetch:*)` became the exact `Bash(git fetch)` and `Bash(git fetch origin)`.
Before that four were — two git forms (an option and its abbreviation, which
git treats as the same option and the counting must too) and two ripgrep forms —
and the guard blocked all four; it still does, as defence in depth. The other thirteen do not begin with an
allowlisted prefix, so they prompt a human, which is where an irreducibly
dangerous command belongs. ripgrep, unlike git, refuses abbreviations, so the
two exact names are the whole of it there.

Both are matched in **option position only**. `rg -- --pre file.txt` and
`rg -e --pre file.txt` are literal searches for the string `--pre`, they execute
nothing, and the ripgrep manual names those two as the way to search for a
dash-leading pattern — the guard blocked both until it learned to read operands:
stop at `--`, and skip what an option consumes. The value-taking option set is
measured rather than remembered, because over-listing it would skip a real
`--pre`:

```bash
rg --help | grep -oE "^    (-[A-Za-z] [A-Z_]+, )?--[a-z-]+=[A-Z]"
```

14 short and 35 long, on ripgrep 14.1.1.

Those four forms were the guard's whole mandatory surface **as measured**, and
they stay in the probe set, whose answer is now none auto-approved. The
qualifier is the honest part. The table probes *forms*, and its seventeen forms
concentrate on two prefixes — `git fetch` and `rg` — out of everything
`.claude/settings.json` allowlists; `rg` is no longer allowlisted, so only
`git fetch` is probed against an allowlisted rule, and the exact `git fetch
origin` is not probed. Every other rule — the rest of `git`,
`gh pr`, `gh issue`, the `terraform` and `.claude/bin/tf-apply` prefixes,
`.claude/bin/codex-run`, and `.claude/bin/gcloud-read`, whose own suite pins
what it runs (§ The gcloud read wrapper) — has no probe, so it is **unmeasured, not clean**. The
exact count is not written here on purpose: it already went stale once, when
the `tf-apply` prefixes joined the allowlist and this sentence did not.
`.claude/bin/allowlist-reach` prints the current count and the exact list.
Widening the probe is how the unmeasured share shrinks; until it does, the claim
these forms bound is a claim about `git fetch` and `rg`, which prints 0 of 17
forms reaching the allowlist.

**Gaps deliberately not guarded, and the reason is the same for all of them:**
`terraform` and `tofu` are each allowlisted at six prefixes and each executes programs —
a `data "external"` block runs one at plan time, and `init` fetches and runs
provider binaries — but through the configuration and the working directory
rather than through a flag anyone typed, and `.claude/rules/skeleton-terraform.md` § Commands requires
running `plan` (and `validate`, after `init -backend=false`). A guard reading a command line cannot separate
that from the intended use. Naming it is the alternative to a guard that claims
a surface it does not cover.

The instrument, re-runnable: `.claude/bin/allowlist-reach` prints this table from
`.claude/settings.json` and `.claude/settings.local.json` (read as `--check` reads
them), so a project that widens its allowlist gets its own
answer rather than inheriting this one. It is worth running rather than trusting
the figure above — writing the count by hand gave "one of thirteen" here, because
an option and its abbreviation were counted as one form and the script counts
them as two.

The allowlist grants `terraform init` and `tofu init` only as the exact settings rules
`Bash(terraform init -backend=false)` and `Bash(tofu init -backend=false)`: Terraform flags are last-wins, so a prefix
rule would let a later `-backend=true -migrate-state` override it, and any other
init (a bare `terraform init` or `tofu init` reaches the backend) prompts. Codex grants no `init`,
no `git fetch` and no `rg` at all, because a `prefix_rule` cannot be exact and
Codex has no hook behind it: the shipped block grants none of the last two, pinned
by the named test in `.skeleton/codex-block.test.sh`, which also pins that no `init` of either tool is allowed. The skeleton retires the earlier
prefix entries in `.skeleton/required-settings.json` (`retired.allow`), which
`settings-merge` removes from a project when present exactly.

**`docs-check` fails when `AGENTS.md` outgrows its byte budgets**
(`BLOCK_MAX`, `ROOT_MAX` and `OUTSIDE_MAX`, their difference, in `.claude/bin/docs-check`, why in
`docs/instructions.md` § Who reads `AGENTS.md`, and why it stays lean). The file is loaded into every
session, and a harness truncates an oversized one silently, the rules at the
bottom going first. It is a failure, not a warning, and the message names the
size, the budget and the remedy: move reference detail into `docs/`. No exception raises
a budget: the signed `docs_check` derogation is retired (`docs/project-json.md` § The `AGENTS.md` ceilings).

So when the guard does not cover something, the honest move is to say so and
leave it to the prompt, not to grow the guard. **A guard that claims a surface it
does not cover is worse than one with a stated bound**, because the claim is what
stops the next person checking.

## Infrastructure writes prompt

**A direct call to an infrastructure-writing command, in its usual spelling,
never runs without a human prompt in a session that is not in bypass mode,
whatever a project adds to its allowlists.** The commands are `terraform` and
`tofu` `apply`, `destroy`, `import` and `state rm|mv|push`, `tf-apply run`, and
every raw cloud CLI: `gcloud`, `firebase`, `aws`, `az`, `kubectl`, `helm`,
`pulumi`.

Each tool's own matcher enforces it, so nothing here re-implements one:

- **Claude Code**: `.skeleton/required-settings.json` lists them under
  `permissions.ask`, which outranks `allow` (deny, then ask, then allow), and
  the matcher strips its own wrappers and assignments before matching an ask
  rule. A project's `Bash(*)` cannot auto-approve `terraform apply`. The sync
  adds a missing ask entry like any required one, and `sync --check` holds it.
  The rules are spelled to spare the reads the allowlist grants:
  `Bash(terraform * apply*)` catches an option before the verb, and needs a
  space before `apply`, so `terraform plan -out=apply.tfplan` still runs.
- **Codex**: the skeleton's block of `.codex/rules/default.rules` carries the
  same commands as `decision = "prompt"` rules, and Codex takes the most
  restrictive rule that matches, so an allow below the end marker cannot
  outrank them.

`.claude/bin/allowlist-reach --check`, in `make harness`, refuses a tree where a
required ask entry is missing from `.claude/settings.json`, where `defaultMode`
is `bypassPermissions` (ask rules do not apply there), or where the Codex rules
give the wrong decision on its probes. It evaluates the rules file itself, so the
check runs where `codex` is not installed, CI included, and also asks
`codex execpolicy check` when it is; the two must agree. It reads every
argument of a rule as a literal, so a rule with a computed argument is refused,
whether or not Codex would accept it: a file Codex cannot load must not pass.

It also follows the tree: a directory more than one level below the root that holds a
`*.tf`, `*.tf.json`, `*.tofu` or `*.tofu.json` reaches `tf-apply` as `<../ per level>.claude/bin/tf-apply`. The
skeleton ships the documented depth, `../../../` (`terraform/envs/<env>/`), plus `./` and
`../`; every other depth is the project's. For each such directory the check refuses until
`.claude/settings.json` `permissions.ask` has `Bash(<that path> run:*)` and the Codex
rules, outside the skeleton block, a `prompt` rule for `<that path> run`. It reads the files
git knows (tracked, or new and not ignored: a cache or a database volume under an ignored
directory is no project root), and walks the directory when it is not a git tree. Nothing
under `node_modules`, `.terraform`, `worktrees/`, `.worktrees/` or a `modules` directory (child modules
are consumed from a root, never applied in place) counts. A listing that fails (no `git`
and no `find`, an unreadable directory in the walk) refuses rather than pass on a
partial list. A tracked file deleted from the disk, deletion not yet staged, is no
longer there and does not count.

It reads the allow side as well: **no allow grant may reach `tf-apply` in a mode
other than `plan` or `check`**. Each `permissions.allow` entry of
`.claude/settings.json` and, when the tree has one, `.claude/settings.local.json`,
and each `decision = "allow"` rule of the Codex rules, is judged on its own, even
where an ask entry or a prompt rule outranks it, three ways:

- **A grant that reaches every program is refused as a class**, whatever follows.
  On the Claude side the whole rule text is refused first when it holds shell syntax
  anywhere (`!`, `{`, `}`, `(`, `)`, `<`, `>`, `;`, `|`, `&`, a backtick, `$`, a newline, a
  redirection such as `2>/dev/null`) — `Bash(git status;bash:*)`, `Bash(echo x | bash:*)`,
  `Bash($EMPTY:*)`; its matching is not modelled, so it is refused rather than guessed.
  Its first program word, leading plain `NAME=value` words skipped (a word with shell
  syntax, `$` or a backtick in it is no assignment), is then judged as written; a rule of
  assignments only (`Bash(CI=1:*)`), or one whose program word is empty (`Bash(:*)`,
  `Bash(CI=1 :*)`, `Bash(A=1 "":*)`), has no program word and reaches every program, so it
  is refused. The grant is refused when that word:
  - on the Claude side, holds a glob character (`*`, `?`, `[`) — `Bash(/usr/bin/*:*)`,
    `Bash(sudo*:*)`, `Bash(z*:*)`, `Bash(*:*)` — (on the Codex side, where a
    rule's tokens are literal argv, this glob check, the shell-syntax check and the
    assignments-only and empty-word refusals do not apply: only runners do);
  - is, path, quotes and case removed, a command runner. The class is a closed
    list taken from the wrapper and shell names Claude Code itself knows: the
    shells `bash`, `sh`, `zsh`, `dash`, `ksh`, `mksh`, `ash`, `hush`, `rbash`,
    `csh`, `tcsh` and `fish`; `env`, `exec`, `sudo`, `doas`, `su`, `runuser`,
    `pkexec`, `xargs`, `eval`, `source`, `.`, `command`, `builtin`, `busybox`,
    `toybox`, `setsid`, `ionice`, `chrt`, `taskset`, `flock`, `unshare`,
    `nsenter`, `watch`, `script`, `strace`, `ltrace`; and the wrappers Claude
    strips before matching, `timeout`, `time`, `nice`, `nohup`, `stdbuf` and
    `noglob`. Claude matches an allow against a command and its wrapper-stripped
    form alike, so `Bash(nohup:*)` or `Bash(timeout 60:*)` still covers
    `nohup <launcher> run`. A runner reaches `tf-apply run` through arguments no
    list can close (`env -i`, `bash -e`, `/bin/bash`, `bash -c "<one string>"`,
    `timeout -s KILL 60 env`). Codex judges the same list.
  A shell followed by a fixed script — a literal word, no glob, not starting with
  `-` or `+`, no assignment, not under `/dev/` or `/proc/`, not the launcher —
  runs that one script and passes, with or without a trailing `:*`:
  `Bash(bash scripts/test.sh:*)`, a Codex `["bash", "scripts/test.sh"]`. That is
  the same standing as `python3 <script>` in the bound below. `bash:*`,
  `bash -c:*`, `bash +x:*`, `bash /dev/stdin:*` and `bash <launcher> plan` stay
  refused, and so does every other runner whatever follows it.

  **A known false positive**: a grant written behind a wrapper,
  `Bash(timeout 60 make test:*)` or `Bash(nice -n 5 make:*)`, is refused although
  the command it names cannot reach `tf-apply`. The remedy is to write the grant
  without the wrapper (`Bash(make test:*)`; Claude still matches the wrapped
  command against it), or to keep it out of `.claude/settings.local.json`, the
  file "don't ask again" writes to.

  **A second known false positive**: a rule whose text contains shell syntax is
  refused whole even when it is exact and harmless — `Bash(make test 2>&1)`,
  `Bash(echo $HOME)`, `Bash(python3 -c "import a; a.b()")`,
  `Bash(npm test -- --grep "a|b")` — with the message that the rule contains shell
  syntax whose matching is not modelled. The remedy is to write the rule without
  the syntax, or to run the command through a script path and grant that.
- **The entry is read word by word**, quotes, backslash escapes and case undone
  (a case-insensitive file system runs `TF-APPLY`): a word whose last path
  component is `tf-apply` — the launcher at any spelling, another checkout's
  absolute path included, but not `scripts/mytf-apply` — must be followed by
  `plan` or `check`. An entry that mentions `tf-apply` and cannot be split into
  words is refused.
- **Against candidate commands** — the launcher as `.claude/bin/tf-apply`, `./`,
  every `../` level up to ten and those the tree's Terraform directories need,
  and the absolute path `tf-apply plan` prints, each bare and behind `bash`, `sh`
  and `env`, in modes `run`, `apply` and none — with the same matcher the ask
  half uses (`:*` a prefix at a word boundary, every other `*`, one inside a `:*`
  rule included, any text; Codex's argv prefixes). That catches a wildcard later
  in the entry: `Bash(* run:*)` or `Bash(../*)` is refused.

The skeleton's own grants, ordinary programs (`git`, `make`, `npm`, …), a shell
before a fixed script, and a `tf-apply plan` or `check` allow without a runner
pass. Where `codex` is installed, `codex execpolicy check` must find an allow
rule reaching the same candidates. A project needs no local guard of its own for
this.

Its bound: an interpreter or build tool that runs whatever program it is handed —
`python`, `perl`, `ruby`, `node`, `make`, `npm`, a script of the project's, the
fixed script a shell grant names — is not a runner of the class above, so a grant
on one is not read as reaching `tf-apply`: refusing it would refuse
`python3 -m pytest` and every build. So is a program that runs its argument and
is not in the closed runner list above. Nor is a grant at user or managed level
read.

**What it does not cover**, by design, because no permission rule can:

- **another spelling of the executable** — `/usr/bin/terraform apply`, the
  absolute `tf-apply run` line `plan` prints (`docs/terraform.md` § The
  allowlisted forms): matched by no ask rule, it prompts unless the project
  allows that path, which the allow-side read above refuses for `run`;
- **an option order the rules do not spell** — `terraform state -lock=false rm`
  on the Claude side, and on the Codex side any option before the verb, since
  its rules are exact argv prefixes;
- **wrappers the matcher does not strip** — `env`, `sudo`, `exec`, `.`;
- **indirect execution** — an interpreter, `make`, a git alias, `bash -c`, a
  Terraform `data "external"` source;
- **user- or local-level settings**, and a session started in bypass mode.

**The real boundary is whoever holds the production credentials and the right
to apply** — a human, or a CI job with its own approval step — not the agent's
permission rules. These rules stop a rushed agent from applying by accident; an
agent shell holding production credentials is the exposure to remove.

### The gcloud read wrapper

**`.claude/bin/gcloud-read` runs a closed set of gcloud reads without a prompt;
raw `gcloud` keeps its ask.** `.skeleton/required-settings.json` allows
`Bash(.claude/bin/gcloud-read:*)` and `Bash(./.claude/bin/gcloud-read:*)`, and
the skeleton's Codex block allows the same two spellings. There is no `../`
spelling: a read has no working-directory reason to run from below the root, as
`tf-apply` does, and from the root `../` names a file outside the repository.

**Why a wrapper and not a narrower ask.** Claude Code evaluates deny, then ask,
then allow, so letting reads through by asking only for mutation verbs would be
a denylist: every verb nobody named (an `alpha` component, `storage rm`,
`builds submit`, `compute ssh`, `sql import`) would run unprompted. The wrapper
is an allowlist instead, and what it refuses it refuses before gcloud starts.

**What it accepts**, written as data at the top of the script:

- **a listed form**: `logging read`, or one of the listed `<groups> list` and
  `<groups> describe` paths. The whole command path is matched, never "any
  groups, then `list`": gcloud stops at the first leaf command, so
  `compute instances delete list` would delete an instance named `list`.
- **at most one positional**: a plain resource id (a name, a resource path, a
  `gs://` URL, an image path), required by `describe`; for `logging read`, the
  log filter.
- **the options** `--project`, `--format`, `--limit`, `--freshness`,
  `--filter`, `--region`, `--location`, `--zone` and `--order`, each at most
  once, as `--opt=value` or `--opt value`, each value matching its own pattern
  and never starting with `-`. `--zone` joins the set because a zonal
  `describe` or `list` cannot be read without it. A few forms take one more,
  the one selector gcloud needs for them (a parent resource, or the database a describe names), refused on every other form:
  `firestore databases describe` takes no positional and selects the database
  with `--database` (`(default)` included); `sql databases list`,
  `sql operations list` and `sql backups list` take `--instance` (a Cloud SQL
  instance id: lower case, a letter first); `container node-pools list` takes
  `--cluster` (a GKE cluster name, the same shape) and keeps its pinned
  projection. The regional and global `compute` describes are partly reachable:
  a regional one reads with `--region`, but the valueless `--global` its global
  twin needs is outside the set.

The argv reaches gcloud unchanged and never through a shell, so what was checked
is what gcloud parses. gcloud is the first one on `PATH`. Two things change on
the way:

- **A pinned form gets its projection.** The `list` forms whose full resource
  holds environment variable values, build substitutions, headers, node metadata
  or credentials (Cloud Run services, revisions, jobs and executions, functions,
  compute instances, GKE clusters and node pools, scheduler jobs, task queues,
  builds and build triggers) run under a table of names and states that the
  wrapper appends as the last `--format`; so does `logging read`, under its own
  projection (below). gcloud takes a command-line format over
  the `core/format` property of the active configuration and over
  `CLOUDSDK_CORE_FORMAT`, so neither can bring the full resource back. `--format`
  and `--filter` are refused on the `list` forms: a filter over the hidden fields,
  `--filter='…env.value:abc*'`, answers yes or no about their values, and enough
  of those rebuild one.
- **`CLOUDSDK_*` output settings are dropped, and identity settings refuse.**
  The environment as a whole is the human's and is trusted; the wrapper touches
  only `CLOUDSDK_*` variables. It passes the default project, region and zone
  (`--project`, `--region` and `--zone` override them anyway),
  `CLOUDSDK_PYTHON`, `CLOUDSDK_PYTHON_SITEPACKAGES` and
  `CLOUDSDK_CORE_DISABLE_PROMPTS`. It silently unsets the output ones:
  `CLOUDSDK_CORE_FORMAT`, `CLOUDSDK_CORE_LOG_HTTP`, `CLOUDSDK_CORE_VERBOSITY`,
  `CLOUDSDK_CORE_SHOW_STRUCTURED_LOGS`. Any other `CLOUDSDK_*` variable picks
  the account, an impersonated identity, a token or credential file,
  `CLOUDSDK_CONFIG`, `CLOUDSDK_ACTIVE_CONFIG_NAME`, a proxy or an API endpoint,
  or is one the list does not know, and the call refuses before gcloud starts,
  naming the variable but never its value. Dropping one would run the read as
  another identity, or against another project, than the human chose; refusing
  sends them to raw gcloud, which asks.

  Still applying, untouched: the standard proxy and CA-bundle variables
  (`HTTPS_PROXY`, `ALL_PROXY`, `REQUESTS_CA_BUNDLE`, `SSL_CERT_FILE`),
  `CLOUDSDK_PYTHON`, `PYTHONPATH`, `BASH_ENV`, `PATH`, exported bash functions
  (`BASH_FUNC_*`, which bash 3.2 imports), the gcloud configuration under `HOME`
  and the installation-level properties file. None of them is reachable by an
  agent without a prompt: the skeleton's settings allow no `env`, `export` or
  `source` entry, and a command with an assignment in front of it does not match
  the wrapper's allow rule.

**What it refuses**, each with its reason in the message and a pointer to raw
gcloud:

- **groups that leak**: `secrets`, `auth`, `config`, `kms`,
  `iam service-accounts keys`, and `app`;
- **a describe that prints secrets**: a Cloud Run service, revision, job or
  execution and a function print their environment variable values; an instance
  or a GKE node pool its metadata, where startup scripts and keys live; a GKE
  cluster its master auth; a scheduler job, and a task queue's HTTP target, the
  headers they send; a build and a build trigger their steps' environment and
  their substitutions. Their `list` forms are the pinned ones above;
- **pre-release components**: `alpha`, `beta`, `preview`;
- **identity options**: `--impersonate-service-account`, `--access-token-file`,
  `--credential-file-override`, `--account`, `--configuration`: a read runs as
  the caller, never as an identity the command line picked;
- **anything else**: an option outside the set (`--flags-file`,
  `--verbosity`, a short option, `--`), a first argument starting with `-`, a
  second positional, an argument over 1024 characters, and a shell
  metacharacter (`$`, a backtick, `;`, `&`, `|`, `\`, a line break) in any
  argument. Quotes, comparison operators and parentheses pass only where the
  filter and format grammars need them.

**A project narrows the set, never widens it.** `.skeleton/gcloud-read-narrow`,
seeded with comments only, lists forms to remove, one per line: a form, or the
leading words of several (`compute` removes every compute form). A line that
names no form the wrapper runs is an attempt to add one: the wrapper refuses
every call while it is there, and `allowlist-reach --check` refuses the tree.
The file must be a regular file.

`allowlist-reach --check` holds the split: it refuses a `.claude/settings.json`
whose ask list reaches the wrapper (an ask outranks the allow, so every read
would prompt) or no longer reaches raw `gcloud`, whatever the spelling, a Codex
rules file that does not allow the wrapper or still lets raw `gcloud` through,
and a narrowing file the wrapper refuses.

**The bound.** `logging read` and `describe` are reads of data, and a project's
logs and resources can make that data sensitive: a value in an application log line, a
token in a push endpoint's URL (`pubsub subscriptions describe`), a database flag
(`sql instances describe`), a custom metadata field on a storage object. The
refusals and pins above are the leaks the skeleton knows of, not every one a
project can make; reviewed and kept as they are: `sql`, `redis` (its auth
string is a separate command), `artifacts`, `dns`, `services`, `storage`, `iam`
roles and service accounts, the compute network forms (a backend service's IAP
client secret is input-only, its digest is what prints), and `firestore`. The
project's narrowing file is its lever, and the prompt on raw gcloud stays for
everything outside the grammar.

**`logging read` is pinned, and the projection is its boundary.** Admin Activity
audit entries carry request bodies in `protoPayload`, such as a Cloud Run
service's environment variable values on a `ReplaceService`, a build's
substitutions or a scheduler job's headers. `logging read` runs under
`table(timestamp,severity,resource.type,logName.basename(),textPayload,jsonPayload)`,
appended last, and refuses `--format` in both spellings, so the wrapper never
prints `protoPayload`. Unlike the other pinned forms it keeps `--filter`, the one
way to choose which logs to read.

What stays true:

- **Audit entries can still be selected.** A filter like `logName:"activity"`, or
  no filter at all, matches them; their rows print with the columns above and
  without their request bodies. The refusal of a filter naming `protoPayload` or
  `cloudaudit`, in any case, is a speed bump, not a boundary: it stops the
  obvious request and nothing more.
- **A filter is still a question.** A filter on a field the projection leaves
  out, or a bare text term, which the logging query language matches against
  every field, answers yes or no about whether some entry holds that value.
- **Application logs are a read of sensitive data.** What a project's own
  `textPayload` and `jsonPayload` lines carry prints as it is.
- **The field names are unverified** against a real gcloud: a wrong path prints
  an empty column, never a hidden field.

A project that cannot accept this removes `logging read` in its narrowing file.

What the wrapper cannot reach is the human's gcloud configuration under `HOME`:
its account, impersonation, proxy and format properties apply, the format one
beaten by a pinned form's projection. Those are the human's own choices, made
outside the agent's command line. **One property defeats the pins:**
`core/log_http` (and debug verbosity), which makes gcloud write full HTTP
response bodies to stderr whatever the format. The wrapper unsets
`CLOUDSDK_CORE_LOG_HTTP`, but it cannot see the property in a configuration file,
and no negating flag is passed because none has been verified here. Keep
`log_http` off, and verbosity above debug, in any gcloud configuration an agent
reads with.

**The wrapper's own files are the boundary.** The allow entry matches a path
relative to the working directory, so an agent with edit rights to the tree it
runs in (a lot's worktree included) can edit that copy of
`.claude/bin/gcloud-read` and then run it unprompted, and it can delete
`.skeleton/gcloud-read-narrow`, which removes every narrowing at once: an absent
file narrows nothing. That is the same class as `tf-apply`, whose script is
equally the agent's to edit. What holds it is the review of the diff that
touches either file, `.skeleton/sync --check` (the wrapper is an owned file), and
the real boundary above: whoever holds the credentials.

## What each hook does, and what fails open

| Hook | Event | Blocks |
| ---- | ----- | ------ |
| `dangerous-actions-blocker.sh` | PreToolUse `Bash\|Edit\|Write` | Destructive commands, a kill by name or at every process, publishes, Git-hook bypasses, git options and config keys that name a program, writes to secret files outside a lot worktree, writes outside the project |
| `block-secret-dump.py` | PreToolUse `Bash`, as `python3 -I` | A command that could print a credential file — `docs/secret-dump-guard.md` |
| `plan-challenge-gate.sh` | PreToolUse `ExitPlanMode` | An `ExitPlanMode` with no finished Codex challenge behind it |

**A hook that is not registered never runs**, which is the quietest way to
fail open, so the registrations are held by the sync rather than by hand. All
three live in `.claude/settings.json`, which is the project's; a sync adds each
registration and `Read` deny rule `.skeleton/required-settings.json` lists that
is missing or altered, except a `Read` deny the project lifted in
`.skeleton/settings-lift` — its own decision that the path is safe, printed on
every sync (`docs/sync.md` § Lifting a required deny) — and `make harness`, through `.skeleton/sync --check`,
fails while one is, or while `disableAllHooks` is set
(§ The `Read` deny list says what counts as present). Settings outside the repository —
`.claude/settings.local.json`, user and managed settings — are beyond that
check.

The two shell hooks **fail open** when `jq` is missing; `dangerous-actions-blocker.sh` fails **closed** (exit 2, a fixed message) when `jq` is present but its call fails (it cannot parse its input or cannot run), as with a lone high surrogate escape (`\ud800`), which jq refuses. Every tokenised Bash
check in the blocker additionally needs `python3` and fails open without it,
`rm -rf /` included, printing a `systemMessage` so the failure is visible rather
than silent. The two substring lists — the SQL patterns and the fork bomb — keep
working without `python3`, which means what the guard retains in that state is
its false positives rather than its true positives. The secret-file name check
falls back to an ASCII fold without `python3` (§ The fold). The secret-dump
guard needs no `jq`, cannot start without `python3`, and fails open, visibly, on
any exception except a payload its locale codec cannot decode, which it refuses;
its own doc has the detail.

**A Git-hook bypass is matched the way git parses it.** git accepts any
unambiguous abbreviation of a long option, so `git commit --no-veri` skips the
hooks exactly as `--no-verify` does; the blocker matches every abbreviation
from `--no-` on (`hooked_match`), and the ambiguous ones git itself rejects
over-block only spellings that do not work. `-n` is `--no-verify` for `commit`
and for `am`, alone or bundled in a short cluster; for `push` it is
`--dry-run` and for `merge` `--no-stat`, so it is not refused there
(`HOOKED`). The value of a free-text option — a `commit` or `merge` message,
file or template (`HOOKED_TEXT_OPTS`) — is skipped, because git takes it as the
value and not as an option: `git commit -m --no-veri` commits with that
subject, and `git commit -m x --no-veri` is refused.

`ALLOWED_PATHS="/path/a:/path/b"` under `env` in `.claude/settings.json` widens
the write boundary. Do not edit the script for that. A write is judged on the path as typed and on the
path with `.`, `//` and `..` collapsed, and both must sit under a root at a directory boundary
(`/tmp` allows `/tmp/x`, never `/tmpevil/x`); a relative `file_path` is refused. So is a `file_path` with leading or trailing whitespace (what JavaScript `trim()` removes, NBSP and the Unicode spaces included), because Claude Code trims it before writing and the trimmed name may be a protected file; an interior space stays allowed. A configured
root is compared as written, so it must be absolute and canonical: a root holding `//`, `.` or `..` allows
nothing. A symlink inside an allowed root still takes a non-secret write anywhere, as before.

**A secret-bearing filename** (`.env` and its variants, `credentials.json`, an
SSH key, `.netrc`, `secrets.yml`) is refused for `Edit` and `Write` — except
inside a lot's worktree, where it is allowed. `make lot` hands that worktree a
copy of those files at creation, and `docs/lots.md` § Worktrees and isolation then requires
giving each lot its own ports and database, which can mean writing the copy;
the tree is gitignored and is removed with the lot. The repo-root file, the one
carrying the real credentials, stays refused.

**The name is matched folded** (§ The fold), for the reason
`.github/agent-write-boundary` folds its own deny core: on a case-insensitive
macOS or Windows clone `SECRETS.YML` and `secrets.yml` are one file, and the
exact comparison this replaced allowed the first spelling straight onto the real
credentials, no worktree involved.

Three shapes of the exemption are worth knowing, because a lexical version had
two demonstrated escapes and one demonstrated false refusal:

- **Physical paths decide it.** The write's parent directory is resolved with
  `cd … && pwd -P` and compared against the resolved worktree root, and the leaf
  must be neither a symlink nor a hard link. A lexical match let
  `worktrees/lot-a/link-out/.env` and a `worktrees/lot-a/.env` symlinked to the
  root file through to rewrite the real credentials — both scored `rc=0` on that
  version. A hard link is the same inode with none of the tells, and `cp -l`
  plants one, so a leaf with more than one link gets no exemption; a copied env
  file has exactly one. A parent that does not exist yet resolves to nothing and
  gets no exemption either: fail closed, and no existing secret file lives at
  such a path anyway.
- **The project root can be the worktree.** Step 1 says to run every command
  from inside it, so `CLAUDE_PROJECT_DIR` is often the lot's own root and there
  is no `worktrees/` or `.worktrees/` segment below it to match. Nothing read out of `.git`
  settles this on its own, because every file under it is writable by the very
  tool the check governs: matching a `gitdir:` line for `/worktrees/` exempted
  any root that claimed one, and asking git instead was no better — a single
  `Write` of `.git/gitdir` in an ordinary checkout made git's own back-pointer
  name that checkout, and the root file went from `block` to `allow`. So two
  independent things must agree. The **path**, which no agent can choose: step 1
  puts every lot at `<repo>/worktrees/<name>`, or under `.worktrees/` for a project
  that keeps them there: a closed list of two names in the hook, never read from a
  file the agent can write. A real worktree parked elsewhere, or a directory only
  git has been told is a worktree, is refused rather than trusted. And **git**: a
  `.git` that is a *file* — a main checkout's is a directory, and `Edit`/`Write`
  cannot replace a directory with a file — whose admin dir carries a `gitdir`
  back-pointer naming this very root, which rejects a `.git` file pointing at
  somebody else's admin dir.
- **It is anchored to this project.** Someone else's `worktrees/` or `.worktrees/` tree — under
  `/tmp`, say, which the write boundary allows on its own account — is not a lot
  of ours and is refused.

The whole exemption is computed only when the filename is protected, which is
almost never: it forks `git` and `find`, and a hook pays that on every matching
tool call. `git` runs rarer still — only when the project root's own path
carries a `worktrees/` or `.worktrees/` segment.

Copying the files in is `.claude/bin/lot`'s job, behind `make lot`: it copies
the gitignored `.env` and `.env.*` files of the repo root into the new worktree
and nothing else, with the keys in `LOT_ENV_STRIP` removed (AGENTS.md pipeline
step 1). So no `cp` rule is allowlisted, in `.claude/settings.json` or in
`.codex/rules/default.rules`: a `cp .env` prefix once auto-approved that copy,
and with it a write of credential content to any destination, which nothing
bounded. A `cp` by hand now prompts, and `make lot` is not allowlisted either.

**Three refusals of legitimate work, all fail-closed and all deliberate**, since
the block message names the exemption but not which condition failed: a parent
directory that does not exist yet (create it first — `Write` would have created
it), a worktree outside `<repo>/worktrees/` and `<repo>/.worktrees/`, and `git` failing or absent (a
container, a stripped `PATH`, `safe.directory` on a worktree owned by another
uid) when the project root *is* the worktree. The exemption is a convenience;
losing it costs a prompt, not the work.

**A project root with no `.git` at all is outside the guarantee.** Every file git
reads to answer "is this a linked worktree" is one an agent can write, so where
`.git` does not already exist as a directory, a fabricated git dir plus a `.git`
file forges the answer — the path condition then carries the whole check, and it
holds only because an agent cannot move its own project root. It does not arise
in a clone of this skeleton: AGENTS.md § Setup opens with `git config
core.hooksPath .githooks`, so the root is a repo and its `.git` is a directory.

**The bound, stated rather than implied:** this check governs `Edit` and `Write`,
so what it refuses is those two tools. A link or a `.git` file planted through
Bash — or a link planted between the check and the write — is outside it, and
always was: `cp`, `mv` and `ln` reach a secret file directly, and no path check
run before a write can see one appear after it. Bash is the other layers' job,
and for a secret file it is the human's prompt.

## Killing a process

**`pkill`, `killall`, `killall5`, `skill` and `kill -1` are refused**, `-1`
written any way (`-01`), and any target the shell computes (`"$((-1))"`,
`$(pgrep …)`); `kill <pid>`, `kill "$pid"` and `kill -- -<pgid>` are not. Several agent sessions share one machine, and a kill
aimed by pattern reaches all of them: on 2026-10-20 two catalogue-profile runs
lost their `make harness` to another session's `pkill -f`, whose pattern is a
regular expression matched against whole command lines (`run.test` matched
`codex-run.test.sh`). An agent that started a process holds its PID; that is
what it kills. This is a named refusal, not a completeness claim: a kill reached
some other way — a script, `xargs kill` over `pgrep`, a variable already
holding `-1` — is not looked for, and a computed target is refused even when
it would name one PID.

## The fold

The secret-file check and the write boundary compare names after
the same fold: **NFKC, then Unicode casefold**. An ASCII `tr` was one
filesystem short — APFS folds case the Unicode way, opening a name spelled with
`ſ` as if it were `s`, the Kelvin sign as `k` and the `ﬆ` ligature as `st`, so
`.env.ﬆaging` stayed writable under the ASCII fold. NFKC also merges forms APFS
keeps apart, fullwidth letters among them: an over-block, on purpose, in the
direction a guard should err. Both suites pin the other half too — a name that
merely resembles a protected one stays allowed.

The two guards differ on what happens when Python is unavailable, deliberately:

- **The hook falls back to ASCII `tr`**, keeping its fail-open posture: ASCII
  case spellings stay blocked, **Unicode spellings are not**. A broken guard
  must not brick a session.
- **The write boundary fails closed** (exit 2): it is a Python script, and with
  no `python3`, or no PyYAML to read `.maestro.yml`, it answers with an error,
  never a pass; it is `/specify`'s check of what Maestro would refuse, and a
  fallback would let every Unicode spelling of the deny core through. Its fold
  is Maestro's, which adds to the one above: default-ignorable code points are
  dropped before and after the NFKC and casefold.

The boundary reads `deny_paths` from a project's `.maestro.yml` where one still exists, the one list a project
keeps (`docs/agent-loop.md` § The write boundary); with no file Maestro holds the config, so the boundary has no project list to read (`docs/agent-loop.md` § The held config and deleting a project's own `.maestro.yml`). `.github/scripts/spec-audit`,
through the brief parser `.github/agent-issue-brief` it loads, compares under the
same fold when it decides that two lots' `### Owns` entries overlap and that an
entry names an integrator path, so two spellings of one file on a
case-insensitive clone are one claim (`docs/agent-loop.md` § Epic mode). `.github/agent-migration-check` folds too: a
patch path that spells a configured migration directory another way is refused
(`docs/agent-loop.md` § Append-only migration directories).

## `python3` runs isolated

**Every `python3` a guard runs is `python3 -I`.** Plain `-c` puts the working
directory first on `sys.path`, and in a Maestro run that directory is a
checkout the model can write: a planted `shlex.py` or `unicodedata.py` ran
inside the hook, with the model credential in its environment, and flipped
`rm -rf /` to allowed. The hook suite plants both and pins that neither runs;
the boundary suite plants a `unicodedata.py` and pins the same. The secret-dump
hook is a Python file of its own, so `.claude/settings.json` registers it as
`python3 -I`, and its suite plants a `shlex.py` and pins that it does not run.

The same class is closed wherever a `python3` would start in a checkout it does
not trust: `gate.yml` runs `python3 -m pip` from `runner.temp` (a `pip.py` at a
pull request's root would otherwise run there), the workflow suite runs from
`/`, and `make doctor` probes PyYAML from `/`.

`.github/scripts/pr-workflows` runs as `python3 -I`, in every documented call. `-I` keeps the script's own
directory and the working directory off `sys.path`, so a `yaml.py` beside the script or in the checkout is
never imported, and it also drops the user site where `pip install --user` puts PyYAML. The script therefore
looks there last: the directory is appended to the end of `sys.path`, only when it exists, never read from
`PYTHONPATH`. `PYTHONUSERBASE`, like `PYTHONPATH`, is the environment's, so the fallback honours it only
outside the checkout: a relative user site, or one inside the checkout or the working directory, is refused
and the script exits 2 "PyYAML missing". The `make doctor` probe sees the same user site.

## The floor: what the Bash guards refuse because they cannot read it

**The Bash guards re-read bash in Python. They refuse what they cannot read, but
bash and this reading still differ in places: a legacy multibyte locale, the
named gaps below (about 1.3% of the real commands measured had a quoted
substitution body that is skipped), and constructions nobody writes by accident.
Against a model trying to evade them they are a speed bump; the boundary is the
prompt.** The allowlist no longer grants
`Bash(rg:*)` or `Bash(git fetch:*)` (narrowed 2026-11-05, § The bounded
completeness target); the guards' own blocks of `--pre` and `--upload-pack` stay.

`dangerous-actions-blocker.sh` refuses, with one fixed message that names no
input: a command shlex cannot read (an unbalanced quote, for example an
apostrophe in a comment, or a trailing backslash), the same inside an `sh -c` or
`env -S` string, and a `$'...'` holding an escaped quote, including after a
backslash-newline. Rewrite it: drop the apostrophe, use `git commit -F <file>`,
or put the commands in a script. A command of more than 200 segments is refused
with its own message: split it. A command that cannot be decoded is refused by
both hooks: the blocker decodes the command alone, `block-secret-dump.py` the
whole payload, both with the locale codec on purpose, because a legacy multibyte
locale reads bytes the way bash does there and a UTF-8 reading would see a
different command (`ls <kanji>|;cat <secret>` is one command to bash). The cost,
named: under such a locale with Python before 3.15, a payload whose `description`
holds a character the codec cannot decode is refused whole, with "rewrite it in
ASCII"; an ASCII description is the way through. The suite pins the refusal with
a strict ASCII codec, and the legacy-locale reading of a dump with a real
`zh_CN.GBK` and the system Python when both exist (an uncounted skip line says
when they do not); the other legacy locales (Big5, SJIS, GB18030) and a real-locale pin are not covered; issue #270 was closed as not planned.

**A cost of the new readings: single-quoted prose is read too.** The substitution
reading and the `$'` rule do not know that bash never runs single-quoted text, so
``git commit -m 'explain that `<cmd>` is blocked'``, ``gh issue comment 1 --body
'never use `<cmd>` here'``, `echo 'the guard refuses $(<cmd>) inside a string'` and
a quoted here-document whose body documents a `$'a\'b'` string are refused where
they were allowed (a pattern without a substitution in it is still not a match).
Put the text in a file (`git commit -F <file>`, `--body-file`) or a script.

Three readings widen with it. A `$(...)` or backtick body inside a quoted token is
re-lexed and judged like a command of its own, best effort. A leading
redirection or here-string is skipped before the command word. The value after
`-t`, `-m` or `-S` is no longer skipped when git options are read, because
`git fetch -t --upload-pack=<prog>` runs the program (issue #281): a commit
message that spells `--upload-pack=...` is refused like the SQL patterns are, and
`git commit -F <file>` is the way through.

## Named gaps, asserted by the suite

- **The floor's own gaps**, each pinned as allowed in the blocker suite:
  - **Quotes in comments.** shlex reads a quote inside a comment as a quote, so
    an even number of quotes of either kind pairs and hides the lines between
    them (`git status # it's`, a line, `git status # don't`; or
    `git status # a "b`, a line, `git status # c"`); only an odd count is refused.
  - **Backslash-backslash before a newline** is read as a continuation, as the
    blocker and the secret-dump guard both replace a backslash-newline pair.
  - **A quoted substitution body is skipped** when it does not lex, or when
    nested double quotes split its token: `echo "$(<cmd>) it's"`,
    `"$(<cmd>)'"`, `echo "$(git log --format="%h %s" -1; <cmd>)"`. About 1.3% of
    one machine's real commands had a skipped body when this was written; the
    command is `python3 skipcount.py` in the audit's `rv2-floor/tools`, over the
    transcripts `fp_corpus.collect()` reads.
  - **A substitution in an unquoted here-document body**
    (`cat <<EOF`, a line `$(<cmd>)`, `EOF`, and the backtick form) is allowed,
    though bash expands it; the heredoc strip runs first. Pre-existing; 57 of
    37,674 of those commands had the shape (`heredoc_count.py`, same tools).
  - **The leading-redirection skip** does not cover `<&0 <cmd>`, `0<&- <cmd>`,
    `{fd}>/dev/null <cmd>` or a redirection in a wrapper's value place
    (`timeout 2>/dev/null 5 <cmd>`).
- **Heredoc reading (issue #279, items 2 and 3)**, pinned as allowed: an operator
  line the heredoc pattern swallows with the body, and a `<<` inside a comment.
  Item 1 (a quote it cannot read) is refused now.
- **The secret-dump guard** reads a glued substitution such as
  `cat $(echo x)ls <secret>` as one token, pinned as allowed in its suite. Its
  fallback when the command cannot be tokenised is quote-blind; no suite case
  pins that one.

- **The SQL patterns** (`DROP TABLE` and friends) are substrings, because they
  arrive inside a client's argument or a heredoc where there is no command word.
  A commit message mentioning `DROP TABLE` is refused; `git commit -F <file>` is
  the way through, which pipeline step 7 asks for anyway.
- **The fork bomb** is a substring too. Nobody writes that one as prose — so
  the suite pins a prose mention of it, the way it pins one for the SQL
  patterns. An invocation would block under a prefix match as well and pin
  nothing.
- **`eval`** is not inspected. A command string is re-lexed and checked in its own
  right for exactly these shapes: a listed shell (`sh`, `bash`, `zsh`, `dash`,
  `ksh`) with `c` anywhere in a short-option cluster (`-c`, `-lc`, `-euo pipefail -c`,
  `+x -c`, `-c -x`), the string being the first word that is not an option, with
  the values of `-o` and `-O` skipped; and `env` with `-S` alone or inside a
  cluster (`-iS`), `-S<cmd>`, or `--split-string`, with or without `=`. A shell this repo has not listed, `eval`, and a
  string built by the shell carry a command past the checks. The suite pins
  `eval npm publish` as allowed, beside the same payload under `sh -c` and
  `timeout`, which the guard does resolve. A wrapper option that takes a value is
  skipped whether it stands alone or ends a cluster (`env -iu FOO rm -rf /`,
  `sudo -Hu root rm -rf /x`), for the single-letter options each wrapper's table lists.
- **Publishing** (`npm`, `pnpm`, `yarn`, `cargo` `publish`, `twine upload`,
  `gem push`) is refused when the verb is the package manager's subcommand: its first
  non-option word, past the value of the options known to take one (`-w` and
  `--workspace` for npm, `--workspace`, `--filter` and `-F` for the others), so
  `npm -w pkg publish` and `pnpm --filter pkg publish` are refused and
  `cargo test publish`, `npm view publish versions` and `gem install push` are not: a
  later word is an argument. An option this list does not know, before the subcommand
  (`npm --registry <url> publish`), hides the verb, and is a named gap.
  What `npm exec`/`x`, `pnpm exec`/`dlx` and `npx` run is read too: a
  publisher word followed anywhere by its verb is refused (`npm exec -- npm publish`,
  `npx npm publish`, `npx npm@10 publish`, `bunx npm publish`, `npx -c "npm publish"`,
  `npx sh -c "npm publish"`): the program word (found by the start rule below, or the one after a `--`) is checked as a command of its own, with an `@version`
  suffix removed (`@scope/npm@1` is `@scope/npm`), and its later words are arguments, so
  `npx tsx s.ts pkill node` passes. Option values count as words, and a launcher runs the
  next word, so the start rule is: every non-option word that follows an option without `=` (it
  may be that option's value) and the first two that do not, a flag npx takes no value for
  (`-y`, `--yes`, `--no`, `-q`, `--quiet`, `--no-install`, `--ignore-existing`,
  `--prefer-offline`, `--bun`) counting as no option (`npx --registry r --cache c rm -rf /`,
  `npx -p a -p b npm publish`, `npx shx rm -rf /` and `npx cross-env A=1 npm publish` are
  refused). The residual: the second word is read too, and after any other boolean flag the
  scan keeps reading, so an argument that is itself a dangerous command name is checked
  (`npx tsx rm -rf /` is refused; `npx tsx s.ts rm -rf /` is not). A `-c` or
  `--call` command line is read too; `npm exec -- eslint .` passes.
- **Branch names are not parsed here.** Shell syntax makes that incomplete by
  construction, which is why that guard lives in Git: `.githooks/protected-branches`
  reads the resolved remote ref off `pre-push`'s stdin, where the remote name and
  the shell syntax used never matter. The suite pins a forced push and a refspec
  push to `main` as allowed at this layer.

The suite asserts each of these except the quote-blind fallback, so a future fix
has to update a test rather than discover the gap. Run it and read the count off its last line:
`bash .claude/hooks/dangerous-actions-blocker.test.sh`.

## Why the hooks are few and tokenised

`.claude/rules/skeleton-hooks.md` caps the Claude Code hooks at three, each one blocking or
deciding something, because a hook runs a subprocess on every matching tool
call and one that only prints is a tax on every call. The third earned its
place by that test: `block-secret-dump.py` refuses a command that could print a
credential file, because whatever a command prints lands in the transcript. Two
were removed for failing it: a nudge that docs precede review, and a formatter
resolving `prettier` and friends from `PATH` — a globally-installed formatter
disagreeing with the version a project pins is diff churn, which is why
formatting belongs in `make lint` or the project's `.githooks/pre-commit.local`,
where the pinned tool runs.

**A guard that fires on prose fires hardest on whoever is documenting the rule,
and what it teaches is rewording rather than compliance.** That is why the Bash
checks are tokenised: each reads the **command word and its operands**, so a
pattern quoted in a message or a heredoc is not a match (unless it holds a
substitution or a `$'` string, as the section on the floor says), and `rm -rf /tmp/x` is not
`rm -rf /`. The completeness target those checks are held to is
§ The bounded completeness target, above.

## Saying which guards cover you

**If the guards do not cover you, say so once at the start of a session.**
`.githooks/` still stops a commit or push to `main`, and refuses a staged
variable file holding a credential-shaped value, and that is genuinely all:
nothing will stop you running a destructive command or handing over an
unchallenged plan. The human should know which of the two they have.

## Why `core.hooksPath` is a setup step

`AGENTS.md` § Setup runs `git config core.hooksPath .githooks` once per clone.
This activates the protected-branch guard and the variable-file secret check
(`.githooks/`), which is what actually stops a commit or push landing on `main`. It is **not** installed by cloning —
Git ignores repo hooks until `core.hooksPath` points at them, so a fresh clone is
unprotected until someone runs that line. Verify with
`make doctor`; the suite `bash .githooks/protected-branches.test.sh` runs in an oss-skeleton checkout only.

## A project that uses husky

`"prepare": "husky"` makes every install set `core.hooksPath` to `.husky/_`. Git
then runs husky's hooks and never `.githooks/`, so the protected-branch guard and
the variable-file secret check run for no client, and `make doctor` fails on the
hooks path. `git config core.hooksPath .githooks` fixes one clone until the next
install, and the setting is shared by every worktree, so the remedy has to live
in the project's install step, not in a command someone re-runs.

Keep `.githooks` as Git's entry point and give the project's checks to it:

1. **Put the checks in a package script**, say `"check:staged"`, that does what
   the husky pre-commit hook did.
2. **Add an executable `.githooks/pre-commit.local`**, a short POSIX `sh` wrapper
   (it runs on Git for Windows too). `.githooks/run-local` runs it after the
   branch guard, from `pre-commit` and from `pre-merge-commit`:

   ```sh
   #!/bin/sh
   [ -d node_modules ] || { echo "pre-commit.local: node_modules is missing, run the install first" >&2; exit 1; }
   exec pnpm run check:staged
   ```

3. **Replace `"prepare": "husky"`** with a `prepare` that leaves the hooks path at
   `.githooks` and does nothing outside a repository, for example
   `git rev-parse --git-dir >/dev/null 2>&1 && git config core.hooksPath .githooks || true`,
   so an install no longer rewrites it and one with no `.git` (a Docker build
   copying `package.json`, a tarball checkout) still succeeds.
4. **Run the same package script in CI**, so a check that only a commit hook ran
   does not drift from what the pipeline runs.

The limits:

- `run-local` notices a missing dependency only when `pre-commit.local` is a
  symlink into it, and then refuses the commit as a dangling link. It also refuses
  a file that is not executable and passes an absent one, so a wrapper that calls
  the package manager has to check `node_modules` itself, as above.
- A `prepare` that fails outside a repository breaks the install there, which is
  why the example guards on `git rev-parse` and ends in `|| true`.
- husky in a subdirectory package, and any other hook manager, are not covered.
- A hook manager that must own dispatch needs a larger bridge: `.githooks` would
  have to forward all three events (`pre-commit`, `pre-merge-commit`, `pre-push`)
  to it, with `pre-push`'s stdin and every exit status preserved.

## Why the protected-branch guard is a Git hook

Three layers, deliberately. **The lower a guard sits, the more clients it covers**
— which is why the protected-branch guard lives in Git and not in an agent hook, and why
an agent that is neither Claude Code nor Codex still cannot commit to `main`.

Git enforces it, so it
covers Claude Code, Codex, a plain terminal and an IDE alike. `pre-merge-commit`
is not redundant: Git runs it *instead of* `pre-commit` for a merge and never
falls back, so without it a merge commit onto `main` walks straight through.

The Bash checks read the command word and its operands, never the raw text: § Why the hooks are few and tokenised.

## A credential-shaped value in a variable file

`.githooks/variable-file-secrets` runs from `pre-commit` and `pre-merge-commit`,
after the branch guard and a project's `pre-commit.local`. It reads the staged
copy of every Terraform variable file the commit adds, copies, modifies,
renames or changes the type of (`*.tfvars` and `*.tfvars.json`, `*.auto.*`
included, any case, any depth) and refuses the commit when a line holds:

- a private key block, `-----BEGIN … PRIVATE KEY-----` (a PGP `… PRIVATE KEY BLOCK-----` included);
- a connection string carrying a password, `<scheme>://<user>:<password>@` (the user may be empty, as in a Redis URL);
- a non-empty quoted string given to a name ending in `password`, `passwd`,
  `secret`, `token`, `api_key`, `apikey`, `private_key`, `access_key` or
  `secret_key`, so `secret_id` and `secret_name`, how a module names the secret
  it reads by id, pass.

It names the file, the line and the shape, never the value. It reads the staged
copy, so it judges what the commit records. A name git has to quote, or a staged
copy it cannot read, refuses the commit rather than going unread. Every project
gets it on its next sync, with no switch to turn it off.

**A refusal.** Rename a name that only points at a secret (`*_id`, `*_name`), or
move the value to the secret manager and read it by id. `--no-verify` is the
human's decision alone, never an agent's.

**A bad file on the default branch.** It reaches there only by a path that skips
the hook. From then on every merge of that branch into another is refused, because
`pre-merge-commit` judges the merged index. The way out: `git merge --no-commit`,
fix the variable file, then `git commit`, which runs `pre-commit`.

It is a backstop, not a proof. A password that looks like a word passes it, and
so does a value it does not scan (a heredoc, a JSON value on the line after its
key, a JSON escape in a name or in a URL (`pass\u0077ord`, `https:\/\/`), an unquoted number, a `*.tfvars.example` file, a default in a `*.tf` file).
A commit made where the hooks do not run (a clone with no `core.hooksPath`, the
host's web editor, a fast-forward merge, a rebase, a cherry-pick, a revert, `git
am`) skips it, and `--no-verify` skips it as it skips the branch guard. Why
variable files are committed at all, and how a project lets its agents read
them: `docs/terraform.md` § Variable files and `docs/sync.md` § Lifting a required
deny. That lift opens `Read` of every `*.tfvars` on the machine, committed or not.

## `make doctor`

Below, "this file" is `AGENTS.md`.
**`make doctor` is the check that a clone is actually set up**, and it exists
because every guard in this repo fails open. A missing `jq` disables the shell
guards in `.claude/hooks` silently; the secret-dump guard, unregistered in
`.claude/settings.json`, never runs at all; a `core.hooksPath` nobody set leaves
`main` unprotected while every rule in this file still says it is guarded. A guard that
fails open needs something that notices, or its failure mode is
indistinguishable from working. So is a project's own `CLAUDE.md` that neither
imports `@AGENTS.md` nor links to it: Claude Code then loads none of these rules, and
nothing else says so. `✗` lines are blocking and fail it, make exiting 2; `·`
lines are informational and leave it passing — among them a filled gate whose
`.skeleton/project.json` `base` and `gate` profiles install nothing, so CI
would run `make all` on a bare runner (`docs/sync.md` § Importing into an existing project). While a gate target is unfilled its last line says the gate is not set up, still passing when nothing else fails.
Every registered worktree, the main one included, needs executable `.githooks/pre-commit`, `pre-merge-commit` and `pre-push`, and a `core.hooksPath` that resolves to `.githooks` there (a per-worktree config can point it elsewhere), or doctor prints a `✗` naming it (`.github/scripts/worktree-hooks`; git ≥ 2.36): `core.hooksPath` is the relative `.githooks`, so a worktree on a branch that predates the skeleton, or uses another hook manager, runs no hook at all and loses the protected-branch guard; a prunable worktree, or one whose directory is gone, is skipped.
Outside the skeleton itself (`.github/scripts/is-skeleton`), a clone whose `.skeleton/lock` is missing, empty, a link, or has no `source` line gets a `✗` naming its first sync through `/skeleton-sync` (`docs/sync.md` § Importing into an existing project): a copy never synced cannot tell an edited skeleton-owned file, and the checks that need the lock skip. Whether the lock is current is `sync --check`'s question, never doctor's.
When `PARALLEL` lists `harness-linux` and `.github/scripts/harness-linux check` says it cannot run here, a host off Linux with no reachable Docker daemon, doctor prints a `·` line: `make all` would refuse here, and with it the `local-gate run` before ready, which then leaves the gate to CI: worth knowing before that step rather than at it.
It also reads `.maestro.yml` once its `project` is filled in: every problem the default run reports is a `✗` (epics off, an empty `write_paths`); the gaps that are not problems, such as an empty `epic.integrator_paths` or `ui_paths`, are a `·` (`docs/agent-loop.md` § What the project owner sets).

It asks `codex-run check` rather than `command -v codex`, so the answer is the
launcher's own version floor and cannot drift from it — a CLI that is present
and too old fails every later run, which is not "set up".
