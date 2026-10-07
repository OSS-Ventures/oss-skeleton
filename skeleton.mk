# The skeleton's half of the gate — `all`, `gate-ready`, `doctor`, `harness`.
# Owned by oss-skeleton and overwritten by `.skeleton/sync`: never edit it in a
# project, the next sync reverts it and `make harness` flags the edit first.
# The project's half — PARALLEL and the targets it lists — is the Makefile that
# includes this file (AGENTS.md § Gate).

.PHONY: all doctor gate-ready gate-targets gate-flags harness harness-linux skeleton-render lot lot-list lot-remove check-docs check-actions

todo = @printf '\033[31mmake %s is not configured yet.\033[0m\nFill it in: %s\nSee AGENTS.md § Gate.\n' "$@" "$(1)" >&2; exit 1

JOBS ?= $(shell (command -v nproc >/dev/null 2>&1 && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 4)

# Which targets still carry a placeholder, and which of those `all` would run.
# `test` is not in PARALLEL, so an unfilled `test` does not make the gate unready
# — and CI must not skip a configured `make all` because of it.
# No parenthesis in the awk pattern: make counts raw parens inside $(shell ...)
# to find the closing one, escaped or not, so `\(call` breaks the expansion.
UNFILLED = $(shell awk '/^[a-z][a-z-]*:/ { t = $$1; sub(":", "", t) } /^\t.*call todo/ { print t }' Makefile)
UNFILLED_IN_GATE = $(filter $(PARALLEL),$(UNFILLED))

# --output-sync arrived in GNU make 4.0. macOS ships 3.81, where parallel output
# interleaves line by line and a failure is genuinely hard to read. Detected
# rather than assumed; `brew install make && gmake all` is the way to get it.
OUTPUT_SYNC := $(shell $(MAKE) --help 2>/dev/null | grep -q output-sync && echo --output-sync=target)

## all: the gate — every step, in parallel where possible
all:
	@$(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(PARALLEL)
	@printf '\033[32mgate: all steps passed\033[0m\n'

## gate-ready: exit 0 when every target `all` runs is filled in. CI asks this
## before running the gate, so a skeleton's placeholders do not read as a failure
## and a configured project's gate cannot be skipped by an unrelated placeholder.
gate-ready:
	@test -z "$(UNFILLED_IN_GATE)" || { \
		printf 'gate not ready — still placeholders: %s\n' "$(UNFILLED_IN_GATE)" >&2; exit 1; }

## gate-targets: the targets `all` runs, one per line, read off PARALLEL as
## `all` reads it — the units the agent lane's final gate runs a runner each
## (docs/agent-loop.md, the final gate's section).
gate-targets:
	@printf '%s\n' $(PARALLEL)

## gate-flags: the flags `all` runs its targets with — output sync where make
## has it, and -j$(JOBS) — so a leg of the agent lane's final gate runs its
## one target as `all` would, with nothing of the skeleton's in its variables.
gate-flags:
	@printf '%s\n' '$(OUTPUT_SYNC) -j$(JOBS)'

## doctor: is this clone set up? Exits 1 and prints the lines to run when not.
## Setup, not gate — deliberately outside `all` (AGENTS.md § Setup).
doctor:
	@fail=0; \
	[ "$$(git config core.hooksPath)" = ".githooks" ] || { echo "✗ git config core.hooksPath .githooks   (main is unprotected until this runs)"; fail=1; }; \
	command -v jq >/dev/null 2>&1      || { echo "✗ jq missing: every .claude/hooks guard fails open"; fail=1; }; \
	grep -q "block-secret-dump.py" .claude/settings.json 2>/dev/null || { echo "✗ .claude/settings.json does not register .claude/hooks/block-secret-dump.py — the secret-dump guard is installed and inert (docs/secret-dump-guard.md)"; fail=1; }; \
	command -v python3 >/dev/null 2>&1 || { echo "✗ python3 missing: dangerous-actions-blocker keeps only its false positives"; fail=1; }; \
	(cd / && python3 -c 'import yaml') >/dev/null 2>&1 || { echo "✗ PyYAML missing (pip install pyyaml): make harness cannot check the agent workflows"; fail=1; }; \
	.claude/bin/codex-run check >/dev/null 2>&1 || { echo "✗ codex: $$(.claude/bin/codex-run check 2>&1 | tail -1) — codex-run and the plan gate cannot run (AGENTS.md § Setup)"; fail=1; }; \
	[ -z "$(UNFILLED_IN_GATE)" ] || echo "· gate targets still unfilled: $(UNFILLED_IN_GATE) — make all is red until they are"; \
	[ -z "$(filter-out $(PARALLEL),$(UNFILLED))" ] || echo "· unfilled outside the gate: $(filter-out $(PARALLEL),$(UNFILLED))"; \
	[ -d .codegraph ] || echo "· codegraph init not run — pipeline step 0 falls back to grep"; \
	.claude/bin/tf-apply check >/dev/null 2>&1 || echo "· terraform or a sha256 tool missing — § Applying cannot run here"; \
	[ -d "$$HOME/.claude/rules/ecc" ] || echo "· ECC not installed — recommended, AGENTS.md § Install ECC"; \
	if [ "$$fail" -eq 0 ]; then echo "✓ clone is set up"; else exit 1; fi

## skeleton-render: regenerate the rendered workflows from .skeleton/templates and
## .skeleton/project.json — the only way to change them; a hand edit fails make harness.
skeleton-render:
	@.skeleton/render --template-dir .skeleton/templates --config .skeleton/project.json --output-dir .

## harness-linux: `make harness` under Linux — natively on a Linux host, in a
## digest-pinned ubuntu:24.04 container elsewhere, refusing without Docker rather
## than falling back to this machine's kernel. What `make all` runs.
harness-linux:
	@bash $(CURDIR)/.github/scripts/harness-linux

# Every suite `make harness` runs, one quoted shell command each, all launched
# at once by .github/scripts/run-parallel. Each suite works in its own
# temporary directory; commands that share a real file go in one entry,
# joined by `&&`. No `#` anywhere in the list: make carries a comment across a
# backslash continuation, so one would silently drop every entry after it —
# agent-workflows.test.sh refuses it.
HARNESS_SUITES = \
	"bash -n .claude/hooks/dangerous-actions-blocker.sh && bash -n .claude/hooks/plan-challenge-gate.sh" \
	"bash .githooks/protected-branches.test.sh" \
	"bash .claude/hooks/dangerous-actions-blocker.test.sh" \
	"bash .claude/hooks/plan-challenge-gate.test.sh" \
	"bash .claude/hooks/block-secret-dump.test.sh" \
	"bash .claude/bin/codex-run.test.sh" \
	"bash .claude/bin/tf-apply.test.sh" \
	"bash .claude/bin/allowlist-reach.test.sh" \
	"bash .claude/bin/docs-check.test.sh" \
	"bash .claude/bin/lot.test.sh" \
	"bash .github/workflows/agent-workflows.test.sh" \
	"bash .github/agent-write-boundary.test.sh" \
	"bash .github/agent-pick-token.test.sh" \
	"bash .github/agent-diagnose.test.sh" \
	"bash .github/agent-select-runtime.test.sh" \
	"bash .github/agent-openrouter-review.test.sh" \
	"bash .github/agent-plan-epic.test.sh" \
	"bash .github/agent-neutralise.test.sh" \
	"bash .github/agent-migration-check.test.sh" \
	"bash .github/agent-migration-renumber.test.sh" \
	"bash .github/agent-review-cycle.test.sh" \
	"bash .github/agent-review-stamp.test.sh" \
	"bash .github/agent-review-synthesis.test.sh" \
	"bash .github/agent-review-render.test.sh" \
	"bash .github/agent-review-decide.test.sh" \
	"bash .github/agent-close-done-issues.test.sh" \
	"bash .github/agent-gate-units.test.sh" \
	"bash .github/scripts/harness-linux.test.sh" \
	"bash .github/scripts/run-parallel.test.sh" \
	"bash .github/scripts/harness-shards.test.sh" \
	"bash .skeleton/sync.test.sh" \
	"bash .skeleton/render.test.sh" \
	"bash .skeleton/settings-merge.test.sh" \
	"bash .skeleton/codex-block.test.sh" \
	".skeleton/sync --check" \
	"bash .github/scripts/check-doc-links.test.sh" \
	"bash .github/scripts/verify-action-pins.test.sh" \
	"python3 -I .github/scripts/check-doc-links.py" \
	"bash .claude/bin/docs-check"

# The regression suite, the longest of them, runs as HARNESS_SHARDS shards
# beside the rest: shard i/n runs the tests whose sorted-id index is i modulo
# n, and one that selects no test fails, naming the suite's test count. The
# default, 4, is a public repository's standard GitHub runner's vCPUs; a
# private repository's has 2, which four shards beside the other suites
# oversubscribe — slower there, not wrong. Overridable so a test of the
# recipe can stand a fake in for it. Not `python3 -I`: that drops the user
# site, where an unprivileged `pip install pyyaml` puts the one import the
# suite needs — the reason agent-workflows.test.sh gives for avoiding it. Run
# by path, the script's own directory heads sys.path, never the cwd.
HARNESS_REGRESSIONS = python3 .github/workflows/agent-regressions.test.py
# What launches the entries: overridable so a test can count them without
# starting hundreds of processes.
HARNESS_RUN = bash .github/scripts/run-parallel

## harness: the guard suites — Git hooks, Claude hooks, the Codex launcher, the
## lane's scripts — plus the mechanical doc checks pipeline step 6 asks for, all
## at once through run-parallel. Filled in already; green on a fresh clone, and
## the one target CI can trust here. HARNESS_SHARDS sets the shards: a whole
## number from 1 to 999, or refused — run as-is, a bad one launched no shard
## and reported green — and no more than the regression suite has tests, or
## the surplus shards fail.
harness:
	@n=$${HARNESS_SHARDS:-4}; case "$$n" in ''|*[!0-9]*|0*|????*) \
		echo "HARNESS_SHARDS must be a whole number from 1 to 999 (got '$$n')" >&2; exit 1;; esac; \
	set -- $(HARNESS_SUITES); i=0; while [ $$i -lt $$n ]; do \
		set -- "$$@" "AGENT_REGRESSIONS_SHARD=$$i/$$n $(HARNESS_REGRESSIONS)"; i=$$((i+1)); \
	done; $(HARNESS_RUN) "$$@"

## lot: an isolated worktree for one lot — name=<slug> n=<1..9> [base=HEAD]
## (AGENTS.md pipeline step 1; .claude/bin/lot does the work)
lot:
	@.claude/bin/lot create "$(name)" "$(n)" $(base)

## lot-list: the lots still checked out, with their n and port offset
lot-list:
	@.claude/bin/lot list

## lot-remove: a merged lot's worktree and branch — name=<slug>
lot-remove:
	@.claude/bin/lot remove "$(name)"

## check-docs: fail on a relative markdown link to a file that does not exist
check-docs:
	@python3 -I .github/scripts/check-doc-links.py

## check-actions: fail on an action not pinned to a SHA with a `# <tag>` comment;
## resolves each tag when gh is logged in, and says so when it is not (CI's
## gate.yml job passes --require-resolution)
check-actions:
	@bash .github/scripts/verify-action-pins.sh
