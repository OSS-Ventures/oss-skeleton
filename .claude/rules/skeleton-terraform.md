---
paths:
  - "terraform/**"
  - "**/terraform/**"
  - "**/*.tf"
  - "**/*.tofu"
  - "**/*.tfvars"
---

# Terraform — path rule

The skeleton's, replaced by every sync. The ownership table, the command table
and the unmanaged exceptions are here. `AGENTS.md` § Infrastructure holds the
safety rules every task carries; this file is the detail for working on the
infrastructure itself. The reasons are in `docs/terraform.md`.

## Ownership split

| Owner | Owns |
| ----- | ---- |
| **Terraform** | The resource shell: env vars, secret mounts, scaling, CPU/memory, concurrency, timeouts, ports, runtime identity, IAM bindings, schedules, alerts |
| **CI** | The artifact only: build the image, push it, point the existing resource at the new tag |

Nothing else. A pipeline that *creates* or *reconfigures* a resource has taken
over Terraform's job, whether it runs on GitHub, GitLab, Cloud Build or a deploy
script. Infrastructure here means compute, jobs and schedules, registries,
buckets, databases, secret *containers*, networking, IAM, DNS and alerting: if it
exists in the cloud and nobody can point to the file that declares it, that is a
bug, not a shortcut. A deploy workflow's own rules are in
`.claude/rules/skeleton-github.md`.

## Never mutate a managed resource imperatively

No console clicks, and no imperative CLI call that changes configuration —
`--set-env-vars`, `--set-secrets`, `--update-*`, `--scale`, or the AWS/Azure
equivalents — against something Terraform manages.

Why: `docs/terraform.md` § Imperative changes. Deploying a new
image tag is the one imperative call that is fine, because the tag is CI's to
own.

## Commands

| Command | Rule |
| ------- | ---- |
| `fmt` | Free and offline — `terraform fmt -check -recursive`, the one Terraform check in the gate, as `make iac` |
| `init` | The allowlist grants only the exact `terraform init -backend=false` (and `tofu init -backend=false`), and Codex no `init` at all; a bare `init`, which reaches the backend, and every other flag prompt. `-migrate-state`, `-reconfigure` and `-force-copy` re-point or copy state — confirm the exact target with the human first, like `state rm/mv/push`. Terraform's own error text on a changed backend tells you to run two of them |
| `validate` | Free of consequence, not of cost: needs `terraform init -backend=false` (`tofu` likewise), which downloads providers but needs no backend |
| `plan` | Needs `init` with the backend, so it reaches the backend and its credentials. Run it before proposing any change |
| `apply` | **Only through `.claude/bin/tf-apply`** — you plan, the human confirms the digest, you run it. § Applying. The binary is `overrides.terraform_binary` of `.skeleton/project.json`, `terraform` or `tofu`, and the launcher runs the picked one with the same arguments; a refused block stops it |
| `destroy`, `state rm/mv/push` | Confirm the exact target with the human first, then run |

Only `fmt` belongs in the gate (`docs/terraform.md` § Only `fmt` in the gate).
State files are never committed and never hand-edited — the `state`
subcommands exist for that. Secrets live in the secret manager and are read by
id, never in a variable file (`docs/terraform.md` § Variable files).

## Applying

Apply **from the Terraform working directory**, which is the one the plan store
is keyed on. With the config in `terraform/`, the launcher is one level up:

```bash
cd terraform
../.claude/bin/tf-apply plan            # prints the diff, and a sha256 of the plan
../.claude/bin/tf-apply run sha256:<…>  # applies exactly that plan, once
```

A config three levels down (`terraform/envs/<env>/`) uses `../../../.claude/bin/tf-apply`, and the skeleton
already asks for it. Any other depth owes its own ask entry and Codex prompt rule:
`allowlist-reach --check`, in `make harness`, finds each directory that holds a `*.tf`, `*.tf.json`, `*.tofu` or `*.tofu.json` and says what is
missing (`docs/guards.md`).

Each plan is kept per binary: a plan made by `terraform` is never found by a `run` under `tofu`, so
switching the key between the two refuses instead of applying across binaries. Both `TF_CLI_ARGS*` and
`TOFU_CLI_ARGS*` are refused.

Before asking for the confirmation, report every destroy and every replace by name
(the rule: `AGENTS.md` § Applying) — a count ("2 to destroy") is not what the human is agreeing to.

**It guards the mistake, never an adversary** (`docs/terraform.md` § What `tf-apply` is not).
**The real boundary is whoever holds the production credentials and
the right to apply** — a human, or a CI job with its own approval — never the
agent's permission rules.
What it refuses and why, what Terraform itself covers — measured: the
workspace, a second apply, a cold plan, the directory — and how it keeps and
reaps cleartext plans: `docs/terraform.md`.

## Drift and exceptions

Drift — a plan showing changes nobody made — is reported with the diff, never
applied away (the rule: `AGENTS.md` § Infrastructure); the reason it drifted
usually matters more than the drift.

Anything deliberately left unmanaged is named in the infrastructure doc
`AGENTS.md` § Project points to, with the reason it is an exception
(`docs/terraform.md` § Unmanaged resources). The skeleton ships none.
