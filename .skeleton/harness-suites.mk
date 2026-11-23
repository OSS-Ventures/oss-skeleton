# The skeleton's own test suites, appended to HARNESS_SUITES by skeleton.mk's
# `-include`. Skeleton only (manifest: skeleton-only): a project never receives it,
# so its `make harness` runs PROJECT_CHECK alone, and a project's own suites go
# into its Makefile as `HARNESS_SUITES += "<command>"` after the include
# (docs/sync.md § A harness suite reads no file the project owns).
# One quoted shell command each, all launched at once by .github/scripts/run-parallel.
# Each suite works in its own temporary directory; commands that share a real
# file go in one entry, joined by `&&`. No `#` anywhere in either list: make
# carries a comment across a backslash continuation, so one would silently drop
# every entry after it; skeleton-mk.test.sh refuses it.
HARNESS_SUITES += \
	"bash .githooks/protected-branches.test.sh" \
	"bash .claude/hooks/dangerous-actions-blocker.test.sh" \
	"bash .claude/hooks/plan-challenge-gate.test.sh" \
	"bash .claude/hooks/block-secret-dump.test.sh" \
	"bash .claude/bin/codex-run.test.sh" \
	"bash .claude/bin/tf-apply.test.sh" \
	"bash .claude/bin/gcloud-read.test.sh" \
	"bash .claude/bin/allowlist-reach.test.sh" \
	"bash .claude/bin/docs-check.test.sh" \
	"bash .claude/bin/instruction-sizes.test.sh" \
	"bash .claude/bin/lot.test.sh" \
	"bash .claude/bin/agents-eval.test.sh" \
	"bash .github/agent-write-boundary.test.sh" \
	"bash .github/agent-issue-brief.test.sh" \
	"bash .github/agent-migration-check.test.sh" \
	"bash .github/agent-migration-renumber.test.sh" \
	"bash .github/agent-close-done-issues.test.sh" \
	"bash .github/scripts/harness-linux.test.sh" \
	"bash .github/scripts/run-parallel.test.sh" \
	"bash .github/scripts/ci-timings.test.sh" \
	"bash .github/scripts/workflows.test.sh" \
	"bash .github/scripts/gate-on-demand-workflow.test.sh" \
	"bash .github/scripts/gate-on-demand-optout.test.sh" \
	"bash .github/scripts/preview-workflows.test.sh" \
	"bash .github/scripts/preview-lifecycle.test.sh" \
	"bash .github/scripts/preview-terraform.test.sh" \
	"bash .github/scripts/skeleton-mk.test.sh" \
	"bash .github/scripts/catalogue-profiles.test.sh" \
	"bash .github/scripts/project-fields.test.sh" \
	"bash .github/scripts/spec-audit.test.sh" \
	"bash .github/scripts/spec-check.test.sh" \
	"bash .github/scripts/recap.test.sh" \
	"bash .github/scripts/issue-edit.test.sh" \
	"bash .github/scripts/tested-tree.test.sh" \
	"bash .github/scripts/gate-verdict.test.sh" \
	"bash .github/scripts/ci-tag.test.sh" \
	"bash .github/scripts/gate-on-demand.test.sh" \
	"bash .github/scripts/pr-workflows.test.sh" \
	"bash .github/scripts/gate-cache-models.test.sh" \
	"bash .github/scripts/gate-attest.test.sh" \
	"bash .github/scripts/local-gate.test.sh" \
	"bash .github/scripts/harness-inputs.test.sh" \
	"bash .github/scripts/harness-route.test.sh" \
	"bash .claude/skills/full-review/full-review.test.sh" \
	"bash .claude/skills/specify/specify.test.sh" \
	"bash .claude/skills/land/land.test.sh" \
	"bash .claude/skills/artifact-port/extract/units.test.sh" \
	"bash .skeleton/sync.test.sh" \
	"bash .skeleton/sync-render.test.sh" \
	"bash .skeleton/sync-migrate.test.sh" \
	"bash .skeleton/sync-modules.test.sh" \
	"bash .skeleton/sync-notices.test.sh" \
	"bash .skeleton/sync-ledger.test.sh" \
	"bash .skeleton/sync-paths.test.sh" \
	"bash .skeleton/sync-parts.test.sh" \
	"bash .skeleton/update.test.sh" \
	"bash .skeleton/render.test.sh" \
	"bash .skeleton/settings-merge.test.sh" \
	"bash .skeleton/codex-block.test.sh" \
	"bash .skeleton/features.test.sh" \
	"bash .skeleton/agents-block.test.sh" \
	"bash .claude/skills/skeleton-sync/skeleton-sync.test.sh" \
	"bash .github/scripts/check-doc-links.test.sh" \
	"bash .github/scripts/verify-action-pins.test.sh" \
	"bash .github/scripts/ruff-check.test.sh" \
	"bash .github/scripts/ruff-check" \
	"bash .github/scripts/pipefail-pipes.test.sh" \
	"python3 -I .github/scripts/pipefail-pipes" \
	"bash .github/scripts/maestro-config-check.test.sh" \
	"bash .github/scripts/maestro-config-check-verify.test.sh" \
	"bash .github/scripts/maestro-fixtures.test.sh"

# The suites that dominate the harness's wall time, started first so the long
# tail does not begin last (longest-first scheduling under HARNESS_JOBS). Each
# is one HARNESS_SUITES entry, spelled the same; an entry absent from the run
# (its module is off) is ignored, and the set of suites run never changes, only
# the order they are handed to run-parallel. Longest first by the seconds each
# took in the Linux image, read off the seconds column of the ok lines of
# `make harness-linux`, printed by .github/scripts/run-parallel (spec-check 95, sync-paths 77, workflows 51, render 33,
# sync-modules 32, sync-notices 28, sync-render 26, sync-migrate 21, sync 17,
# sync-ledger 15): re-measure when a suite is split or grows.
HARNESS_SLOW_FIRST = \
	"bash .github/scripts/spec-check.test.sh" \
	"bash .skeleton/sync-paths.test.sh" \
	"bash .github/scripts/workflows.test.sh" \
	"bash .skeleton/render.test.sh" \
	"bash .skeleton/sync-modules.test.sh" \
	"bash .skeleton/sync-notices.test.sh" \
	"bash .skeleton/sync-render.test.sh" \
	"bash .skeleton/sync-migrate.test.sh" \
	"bash .skeleton/sync.test.sh" \
	"bash .skeleton/sync-ledger.test.sh"
