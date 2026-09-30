# The gate. `make all` is what authorises a commit (AGENTS.md § Gate) and what
# CI calls — the same target, so the two cannot drift.
#
# Every target carrying `$(call todo,…)` fails until it is filled in. That is
# deliberate: a gate that silently passes because nobody wrote it yet is
# precisely the "unrun gate reported as green" this repo cares most about
# preventing. A red `make all` on a fresh clone is the correct answer to "is this
# project's gate ready?".
#
# `harness` is the exception and needs nothing filled in: it runs this repo's own
# guard suites, which travel into every copy, so it is green from day one.
#
# Replace each `$(call todo,…)` with the real command. Delete a target only if
# the project genuinely has no such step, and remove it from PARALLEL in the same
# edit.

.PHONY: all doctor gate-ready harness lint types test coverage iac

todo = @printf '\033[31mmake %s is not configured yet.\033[0m\nFill it in: %s\nSee AGENTS.md § Gate.\n' "$@" "$(1)" >&2; exit 1

# --- parallelism ------------------------------------------------------------
#
# The gate runs once per commit, so the one thing worth optimising is how long
# that once takes. Everything that can share the machine does.
#
# PARALLEL holds the targets that contend for nothing. Move a target OUT of it
# the moment it fights over a real resource — a fixed port, a test database, a
# shared build directory, a lockfile. Two targets writing the same path do not
# fail cleanly; they fail intermittently, which is worse than failing slowly.
#
# `test` is absent on purpose: `coverage` runs the same suite with the threshold
# attached, so listing both would run it twice. `test` stays for the tight loop
# of pipeline step 3, where the coverage pass is dead weight.
#
# `harness` is present because the guards are code in this repo too, and they
# travel into every clone. Its suites use mktemp and contend for nothing.
PARALLEL = harness lint types coverage iac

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

## doctor: is this clone set up? Exits 1 and prints the lines to run when not.
## Setup, not gate — deliberately outside `all` (AGENTS.md § Setup).
doctor:
	@fail=0; \
	[ "$$(git config core.hooksPath)" = ".githooks" ] || { echo "✗ git config core.hooksPath .githooks   (main is unprotected until this runs)"; fail=1; }; \
	command -v jq >/dev/null 2>&1      || { echo "✗ jq missing: every .claude/hooks guard fails open"; fail=1; }; \
	command -v python3 >/dev/null 2>&1 || { echo "✗ python3 missing: dangerous-actions-blocker keeps only its false positives"; fail=1; }; \
	(cd / && python3 -c 'import yaml') >/dev/null 2>&1 || { echo "✗ PyYAML missing (pip install pyyaml): make harness cannot check the agent workflows"; fail=1; }; \
	.claude/bin/codex-run check >/dev/null 2>&1 || { echo "✗ codex: $$(.claude/bin/codex-run check 2>&1 | tail -1) — codex-run and the plan gate cannot run (AGENTS.md § Setup)"; fail=1; }; \
	[ -z "$(UNFILLED_IN_GATE)" ] || echo "· gate targets still unfilled: $(UNFILLED_IN_GATE) — make all is red until they are"; \
	[ -z "$(filter-out $(PARALLEL),$(UNFILLED))" ] || echo "· unfilled outside the gate: $(filter-out $(PARALLEL),$(UNFILLED))"; \
	[ -d .codegraph ] || echo "· codegraph init not run — pipeline step 0 falls back to grep"; \
	.claude/bin/tf-apply check >/dev/null 2>&1 || echo "· terraform or a sha256 tool missing — § Applying cannot run here"; \
	[ -d "$$HOME/.claude/rules/ecc" ] || echo "· ECC not installed — recommended, AGENTS.md § Install ECC"; \
	if [ "$$fail" -eq 0 ]; then echo "✓ clone is set up"; else exit 1; fi

## harness: the guard suites — Git hooks, Claude hooks, the Codex launcher — plus
## the mechanical doc checks pipeline step 6 asks for.
## Filled in already; green on a fresh clone, and the one target CI can trust here.
harness:
	@bash -n .claude/hooks/dangerous-actions-blocker.sh
	@bash -n .claude/hooks/plan-challenge-gate.sh
	@bash .githooks/protected-branches.test.sh
	@bash .claude/hooks/dangerous-actions-blocker.test.sh
	@bash .claude/hooks/plan-challenge-gate.test.sh
	@bash .claude/bin/codex-run.test.sh
	@bash .claude/bin/tf-apply.test.sh
	@bash .github/workflows/agent-workflows.test.sh
	@python3 .github/workflows/agent-regressions.test.py
	@bash .github/agent-write-boundary.test.sh
	@bash .github/agent-pick-token.test.sh
	@bash .github/agent-diagnose.test.sh
	@bash .github/agent-select-runtime.test.sh
	@bash .github/agent-openrouter-review.test.sh
	@bash .github/agent-plan-epic.test.sh
	@bash .github/agent-neutralise.test.sh
	@bash .claude/bin/docs-check

## lint: style and static checks
lint:
	$(call todo,<lint cmd>)

## types: type checking
types:
	$(call todo,<typecheck cmd>)

## test: the full suite, hermetic — no real network, no real model calls
test:
	$(call todo,<test cmd>)

## coverage: the suite plus the 80% floor, enforced by the runner itself
coverage:
	$(call todo,<coverage cmd — configure the threshold in the runner, not here>)

## iac: terraform fmt -check and validate
iac:
	$(call todo,<terraform fmt -check + validate, or delete this target>)
