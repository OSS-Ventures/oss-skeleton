# Terraform applies — reference

`AGENTS.md` § Infrastructure is the rule: every resource is code in
`terraform/`, and an apply goes through `.claude/bin/tf-apply` — you plan, the
human confirms the digest, you run it. This is how the launcher works, what it
refuses, what Terraform covers on its own, and what neither covers.
The layers an earlier version pinned, and the defects each produced, are in
the oss-skeleton decision history (OSS-Ventures/oss-skeleton, docs/decisions.md).

## The allowlisted forms

Both relative forms are allowlisted for `plan` and `check` (`AGENTS.md`
§ Codex): `../.claude/bin/tf-apply`, run from `terraform/`, and the
root-relative `.claude/bin/tf-apply` a project keeping its config at the top
level would use. A prefix rule cannot hold a machine-specific absolute path, so
a Terraform root at any other depth prompts rather than matching, which is the
safe direction. The `run` line `plan` prints is absolute and works from
anywhere; `run` is on neither allowlist regardless, and its relative spellings
are ask and prompt rules, which no allow outranks. The absolute line matches no
rule, so it prompts unless a project allows that exact path
(`docs/guards.md` § Infrastructure writes prompt).

## Layout

A layout that has held up: one root per environment over a shared module, so an
environment is a directory and a plan is scoped by where it runs.

```text
terraform/
  modules/app/            # the shared resources
  envs/staging/           # a root: backend, provider pins, module call, variables
  envs/production/
```

- **A remote backend per environment**, never one state for all of them — a
  plan in `staging` then cannot touch `production`'s state.
- **Provider and Terraform versions pinned** in each root (`required_version`,
  `required_providers` with a version constraint), with `.terraform.lock.hcl`
  committed so every checkout resolves the same providers.
- **`init` runs before `plan`.** `tf-apply` runs none, so a first plan in a
  fresh checkout fails until someone has run `terraform init`.

A root three levels below the repo root needs its own grant pair, since a prefix
rule cannot hold a path it was not written with. For `terraform/envs/<env>`:

```text
Bash(../../../.claude/bin/tf-apply plan:*)
Bash(../../../.claude/bin/tf-apply check:*)
```

**`plan` and `check` only, never `run`** — `run` always prompts, which is what
makes the digest confirmation a dialog and not a formality. The skeleton ships
neither allow line, because it cannot know a project's depth; add both to
`.claude/settings.json` `permissions.allow`, and the matching `prefix_rule`
pair to `.codex/rules/default.rules` below its end marker.

The prompt for `run` is the other way round: the skeleton ships it for this
depth (`Bash(../../../.claude/bin/tf-apply run:*)` in `permissions.ask`, and the
form in its Codex `run` rule), so `terraform/envs/<env>` owes nothing more. A
root at any other depth owes the same pair for its own `../` prefix:
`allowlist-reach --check`, in `make harness`, finds each directory holding a
`*.tf` or `*.tf.json` and names the entry and the rule that are missing
(`docs/guards.md`).

An optional wrapper, for a project with several environments:

```make
unexport env
tf-plan: export TF_ENV_NAME := $(or $(value env),staging)
tf-plan: ## make tf-plan env=staging
	@LC_ALL=C; case "$$TF_ENV_NAME" in ""|*[!a-z0-9_-]*) echo "env must be [a-z0-9_-] only"; exit 1;; esac; \
	  test -d "terraform/envs/$$TF_ENV_NAME" || { echo "no such environment: $$TF_ENV_NAME"; exit 1; }; \
	  terraform -chdir="terraform/envs/$$TF_ENV_NAME" init -input=false && \
	  cd "terraform/envs/$$TF_ENV_NAME" && ../../../.claude/bin/tf-apply plan -input=false
```

`$(value env)` takes the value unexpanded and `unexport env` keeps make from
expanding it on its way into the recipe's environment, so neither
`env='x"; touch /tmp/pwn; #'` nor `env='$(shell …)'` runs anything: the value
reaches the shell only as `$$TF_ENV_NAME`, and the first command refuses it. The
target inits, then hands to `tf-apply plan`; apply stays
`tf-apply run sha256:<…>` from `terraform/envs/<env>`, never a bare
`terraform apply`.

### The preview module

The skeleton ships one reusable module, `terraform/modules/preview/`, which is
skeleton-owned: a project never edits it. A worked root that instantiates it,
`terraform/examples/preview/`, stays in the oss-skeleton repository
(OSS-Ventures/oss-skeleton) and is never shipped, so a project writes its own
call from the module's variables. It creates the shells of per-PR previews and nothing per pull request:
the APIs, a workload identity pool and provider of its own, the deployer and
runtime service accounts, the `preview` Artifact Registry repository with its
cleanup policies, Secret Manager containers for `secret_names`, the GitHub
`preview` environment with its default-branch policy, and the `PREVIEW_*`
repository variables. **`enabled` is turned on last**, after the Neon key and the
`preview` block exist (`docs/previews.md` § Setup and first apply). The services
and database branches themselves are created by CI, the documented exception
(`docs/previews.md` § The per-PR exception to Terraform); the module's offline
checks are `terraform/modules/preview/tests/`, run by oss-skeleton's own `make harness` (its runner, `preview-terraform.test.sh`, is skeleton-only, `.skeleton/manifest`); a project that wants them runs `terraform test` in the module itself.

## Why the gate runs `fmt` and not `validate`

`make iac` is `terraform fmt -check -recursive` and nothing else. `validate` needs
`terraform init`, and `init` downloads providers; `init -backend=false` avoids
the backend credential, so the honest reason is the network round-trip and the
provider cache, not access. A gate that depends on the network fails for reasons
unrelated to the change. `validate` stays a free command outside the gate:
free of consequence, not of cost. `plan` changes nothing either, but needs an
`init` that reaches the backend, and that prompts.

A missing terraform CLI **fails** `make iac`: a warning exits 0, so CI's job
would report green over a check that never ran. `fmt` needs
the binary and no deploy access, so the argument that a missing CLI should not
turn the gate red for someone without access does not apply to it.

## Variable files

The skeleton ignores Terraform variable files in both forms, `*.tfvars` and
`*.tfvars.json`, and treats them as credential paths
(`docs/secret-dump-guard.md` § `*.tfvars` is guarded), because it cannot know
what a project keeps in them. The rule underneath: secrets live in the secret
manager and are read by id, never in a variable file.

A project whose secrets **all** live there, and whose variable files hold only
identifiers, domains and feature flags, can commit them. A project found that
ignoring them hid an environment's configuration from the repository: a plan
from a clean checkout proposed destroying resources, and switching a flag on
was reviewable nowhere. What a project can do, and only this:

1. Confirm no variable file holds a secret, and that no variable is a secret
   value — the module reads each by id from the secret manager.
2. Below the `.gitignore` block's end marker, negate the ignores:
   `!*.tfvars` and `!*.tfvars.json`. The block itself is the skeleton's, so an
   edit inside it fails `.skeleton/sync --check`.
3. Below those, ignore again what must stay local: `*.auto.tfvars` and
   `*.auto.tfvars.json`, which Terraform loads without being named and so make
   a convenient place for a personal override. A later pattern wins, and
   `!*.tfvars` alone would otherwise un-ignore them too.
4. Record the decision in the project's decisions doc.

**The guards stay in force, with one lift.** The secret-dump hook
(`.claude/hooks/block-secret-dump.py`) is skeleton-owned and still blocks a shell
command that reads a variable file, whatever the project decides; it does not
cover Codex, which runs no hooks, nor a repository-wide read such as `rg .`
(`docs/secret-dump-guard.md` § What it cannot see). The `Read` deny entry for
variable files is required, and a project that commits non-secret ones may lift
it in `.skeleton/settings-lift` (`docs/sync.md` § Lifting a required deny). That
lift is as wide as the entry: filesystem-absolute and glob-wide, it opens `Read`
of every `*.tfvars` on the machine. The `*.auto.tfvars` files kept local by
step 3 keep entries of their own and stay closed; one that a project commits
takes a second lift (`docs/sync.md` § Lifting a required deny). Commit only
variable files that hold nothing secret, and review them as a human.

## The digest

At the moment a command runs, the only channel to the human is a permission
dialog showing a command string. `terraform apply tfplan` names a filename any
file could occupy; `run sha256:<…>` names the plan. So `plan` prints
`terraform show` and the plan's digest, and the human confirms the command
carrying that digest.

`run` **moves** the plan into a directory made for that run alone, and that one
move does three jobs: `mv` is atomic, so exactly one concurrent caller wins it;
the source is gone, so nothing can rewrite the file between the hash and the
apply; and the directory is deleted on exit, so no cleartext plan outlives the
command. It then re-hashes what it moved and refuses if the digest changed.

## What it refuses

**Both paths refuse `TF_CLI_ARGS*`** — those inject flags the approved command
never showed. Terraform does not reject them on a saved-plan apply — each of
`-refresh=false`, `-target`, `-replace`, `-destroy` and `-lock=false` was
measured applying a saved plan without complaint on v1.15.5, and `-target` was
measured being *ignored* (both resources created) — so nothing downstream would
catch an injected flag. **`run` also refuses any argument after the digest**,
for the same reason in miniature — the dialog shows every token of the
command, and reading one of them while obeying the rest is the failure this
launcher exists to prevent.

`plan` refuses three groups, in either spelling: `-out`, which decides where the
cleartext plan lands; `-state`, `-state-out` and `-backup`, which redirect state
that `run` cannot carry through to the apply, so the apply would land in the
default state file; and `-detailed-exitcode`, which makes a success exit 2.

## What nothing enforces

No hook blocks a bare `terraform apply` — `dangerous-actions-blocker.sh` passes
it, and `apply` is absent from both allowlists, so it costs one permission
dialog showing a filename. `tf-apply` is the path worth taking, not a wall.

**A destroy *plan* is auto-approved.** The allowlists grant `tf-apply plan:*`,
and `-destroy` is a plan argument like any other, so `tf-apply plan -destroy`
needs no dialog. That is deliberate — the diff is read and the digest confirmed
exactly as for any other plan. The rule to confirm the exact target with the
human first bites on the apply, which is `run`, which prompts.

**What it guards, and what it does not.** It guards the **mistake**: applying a
plan other than the one that was read, applying the same approval twice,
leaving a cleartext plan behind. It is **not** an adversarial boundary — the
plan lives in the invoking user's own temp directory, and anyone who is that
user can run `terraform apply` directly. It does not establish that the human
read the diff; nothing local can. And it says nothing about approver identity,
policy checks, prod-versus-preview or CI: a project adding those is adding a
deployment system, and names it in its infrastructure doc.

## What Terraform covers

**The launcher deliberately does not pin the workspace, a cloud identity, or
the Terraform environment.** An earlier version did all three and each layer
produced defects of its own. What Terraform covers instead was measured, not
assumed, because a first draft of this paragraph got all three claims wrong:

- **the workspace** — Terraform hard-refuses a saved plan from another one
  (*"The plan file describes changes to the "dev" workspace, but the "prod"
  workspace is currently in use"*). It does **not** show in the diff:
  `terraform show` never names the workspace, and two workspaces' diffs of the
  same config are byte-identical.
- **a second apply of the same plan** — refused as `Error: Saved plan is
  stale`, the serial check. The state *lock* covers only concurrent applies,
  which is what the `mv` above is for.
- **a cold plan** — refused only if the state serial actually moved. An old
  plan against unmoved state applies cleanly, which is why `plan` reaps
  abandoned plans older than a day on any invocation — `run` included, so it
  can reap the plan it was about to apply, and its refusal says so.

**Directory, not workspace, is the one that needed pinning.** Terraform state is
directory-scoped, so a plan read in `terraform/` and applied from the repo root
lands in the wrong state file at exit 0 — and the next plan proposes the
resource again. Nothing in Terraform catches it. The plan store is keyed on the
working directory, so a plan is simply not found from anywhere else.

## Cleartext plans

A saved plan carries the same plaintext values `.gitignore` refuses `tfstate`
for. `tf-apply` keeps it outside the tree at mode 600, deletes it when the apply
returns whatever the apply did, and reaps plans older than a day on any
invocation — the abandoned ones, where the human read a diff and asked for a
change instead of running it. The threshold is `-mmin +1440`, not `-mtime +1`:
the latter matches only beyond two whole days on BSD and GNU alike, so a plan
aged 24 to 48 hours survived a guarantee written as one day.

**Two cleartext paths the reaper cannot see**, stated rather than implied: a
staging file from a `plan` killed between writing and naming, and a run
directory from a `run` killed mid-apply. The `EXIT` trap covers TERM, INT and
HUP, so reaching either takes SIGKILL, an OOM kill or power loss — and the
default location under `$TMPDIR` is cleared by the system where a
`TF_APPLY_DIR` pointing somewhere persistent is not.

## Deploy concurrency

`.claude/rules/skeleton-github.md` has a deploy workflow queue, never cancel. With
`cancel-in-progress: true`, a project merging faster than a deploy takes
cancels every deploy before it finishes, and nothing reaches the environment.

## Imperative changes

This is the failure worth naming: it **works the first time**, which is exactly
why it gets repeated. The state file no longer matches reality, nothing
complains, and the next apply silently reverts it — days later, in production,
with no obvious cause and a diff nobody connects to the incident.

## Only `fmt` in the gate

Only `fmt` belongs in the gate: a gate that needs the network fails for reasons
unrelated to the change, which is how § Gate says a gate becomes one people
skip.

## What `tf-apply` is not

**The digest is the whole mechanism**: the human confirms the `run` command
carrying the digest of the plan whose diff they read, and `run` applies exactly
that plan, once. `tf-apply` refuses `TF_CLI_ARGS*` and any argument after the
digest; `plan` refuses `-out`, the state-redirecting flags and
`-detailed-exitcode`.

**It guards the mistake, never an adversary.** It is **not** an adversarial
boundary: anyone who is the invoking user can run `terraform apply` directly,
and no hook blocks that — `tf-apply` is the path worth taking, not a wall. It
cannot establish that the human read the diff, and a destroy *plan* needs no
dialog: the confirmation of `.claude/rules/skeleton-terraform.md` § Commands
bites on `run`, which always prompts.

## Unmanaged resources

An
unmanaged resource nobody wrote down is indistinguishable from one somebody
forgot.
