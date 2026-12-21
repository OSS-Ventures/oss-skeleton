---
paths:
  - ".github/**"
  - "**/.github/**"
---

# GitHub workflows — path rule

The skeleton's, replaced by every sync. The rules for changing anything under
`.github/`. What CI actually gates is still read off the workflow files
(`AGENTS.md` pipeline step 3).

## The rendered gate

**`.github/workflows/gate.yml` is rendered, never hand-edited.** A project
changes its workflows in one file, `.skeleton/project.json`: edit it, run
`make skeleton-render`, and commit the file with what it renders. A hand edit of
the rendered workflow fails `make harness` (`docs/project-json.md` § What `make skeleton-render` writes).

## Action pins

**Every action is pinned to a commit SHA with a `# <exact tag>` comment** (`# v4.2.2`, never a major alone: it moves), never to a
tag or a branch alone. `make check-actions` checks it, and resolves the tag when
`gh` is logged in; `--fix` pins a plain tag ref in place. An org whose IP allow list
refuses the runner is strict too, unless `.skeleton/project.json` lists it under
`action_pins.accepted_unverifiable`, an accepted risk with who and when (`docs/project-json.md` § Getting a `uses` SHA).

## Deploy workflows

**A deploy workflow queues; it never cancels a deploy in flight.** Give it <!-- rule:deploy-queues -->
`concurrency: { group: deploy-<env>, cancel-in-progress: false }`: one deploy
runs, the newest waits, and GitHub drops the pending runs in between
(`docs/pipeline.md` § Deploy concurrency).
This skeleton ships no deploy workflow, so the rule is the project's to apply.

CI owns the artifact only — build the image, push it, point the existing
resource at the new tag; everything else is Terraform's
(`.claude/rules/skeleton-terraform.md` § Ownership split).
