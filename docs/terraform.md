# Terraform applies — reference

`AGENTS.md` § Infrastructure is the rule: every resource is code in
`terraform/`, and an apply goes through `.claude/bin/tf-apply` — you plan, the
human confirms the digest, you run it. This is how the launcher works, what it
refuses, what Terraform covers on its own, and what neither covers.
`docs/decisions.md` carries the history: the layers an earlier version pinned,
and the defects each produced.

## The allowlisted forms

Both relative forms are allowlisted for `plan` and `check` (`AGENTS.md`
§ Codex): `../.claude/bin/tf-apply`, run from `terraform/`, and the
root-relative `.claude/bin/tf-apply` a project keeping its config at the top
level would use. A prefix rule cannot hold a machine-specific absolute path, so
a Terraform root at any other depth prompts rather than matching, which is the
safe direction. The `run` line `plan` prints is absolute and works from
anywhere; `run` is on neither allowlist regardless.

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
