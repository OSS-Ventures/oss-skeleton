# The skeleton's half of the gate — `all`, `gate-ready`, `doctor`, `harness`.
# Owned by oss-skeleton and overwritten by `.skeleton/sync`: never edit it in a
# project, the next sync reverts it and `make harness` flags the edit first.
# The project's half — PARALLEL and the targets it lists — is the Makefile that
# includes this file (AGENTS.md § Gate).

.PHONY: all help doctor gate-ready gate-targets gate-unit harness harness-linux skeleton-render lot lot-list lot-remove check-docs check-actions

todo = @printf '\033[31mmake %s is not configured yet.\033[0m\nFill it in: %s\nSee AGENTS.md § Gate.\n' "$@" "$(1)" >&2; exit 1

JOBS ?= $(shell (command -v nproc >/dev/null 2>&1 && nproc) || sysctl -n hw.ncpu 2>/dev/null || echo 4)

# What make itself knows of the rules, never a guess at the Makefile's text:
# `make -pq :` prints its rule database without running a recipe (a remake of
# an included makefile still runs, as on any make invocation), and
# .github/scripts/gate-rules.awk reads it — the format, and what each answer
# line means, are in that script. LC_ALL=C keeps the database's headings in
# English. SKELETON_RULE_SCAN stops the scan's own make, which parses the same
# Makefile, from scanning again; it is honoured only when that make's goal is
# exactly `:`, which no real run asks for, so one left in a caller's
# environment cannot empty the answer of a real run. Recursively expanded, so
# only a target that reads it pays for it, and `eval` keeps the answer for the
# rest of this make.
RULE_SCANNING = $(and $(SKELETON_RULE_SCAN),$(filter :,$(MAKECMDGOALS)))
RULE_SCAN = $(eval RULE_SCAN := $(if $(RULE_SCANNING),,$(shell LC_ALL=C SKELETON_RULE_SCAN=1 $(MAKE) -pq : 2>/dev/null | awk -v want='$(PARALLEL)' -f .github/scripts/gate-rules.awk)))$(RULE_SCAN)
# Which targets still carry a placeholder, and which of those `all` would run —
# a gate target whose own recipe, or one it reaches, is still `todo`. `test` is
# not in PARALLEL, so an unfilled `test` does not make the gate unready — and CI
# must not skip a configured `make all` because of it.
UNFILLED = $(sort $(patsubst U:%,%,$(filter U:%,$(RULE_SCAN))))
UNFILLED_IN_GATE = $(strip $(foreach w,$(PARALLEL),$(filter $(w),$(patsubst T:%,%,$(filter T:%,$(RULE_SCAN))))))

# --output-sync arrived in GNU make 4.0. macOS ships 3.81, where parallel output
# interleaves line by line and a failure is genuinely hard to read. Detected
# rather than assumed; `brew install make && gmake all` is the way to get it.
OUTPUT_SYNC := $(shell $(MAKE) --help 2>/dev/null | grep -q output-sync && echo --output-sync=target)

# Every target that reads PARALLEL refuses it empty, undefined, holding a word
# that is not a plain target name, or naming `all` — all but gate-ready, below.
# `all` hands PARALLEL to a
# recursive $(MAKE) as its goals: with none — empty, or only a variable
# assignment or a flag like `X=1` or `-k` — that make runs the default goal,
# which is `all` again (a recursion) when the include comes first, or else the
# project's first target, after which `all` printed that every step passed.
# And `gate-ready` and `gate-targets` would call a gate with no target in it
# ready, which the agent lane's final gate and route's readiness both read
# (AGENTS.md § Gate).
PARALLEL_EMPTY = PARALLEL is empty: list your gate targets in the Makefile — AGENTS.md § Gate
PARALLEL_NOT_PLAIN = PARALLEL holds a word that is not a plain target name — a letter or digit, then letters, digits, dots, underscores or dashes — so make all would not run what it lists: list your gate targets alone — AGENTS.md § Gate
PARALLEL_SELF = PARALLEL names all, so make all would run itself: list your gate targets instead — AGENTS.md § Gate
# A plain target name, as .github/agent-gate-units reads one: nothing left of
# the word once every NAME_CHARS character is dropped, and no leading . _ -.
NAME_CHARS = a b c d e f g h i j k l m n o p q r s t u v w x y z A B C D E F G H I J K L M N O P Q R S T U V W X Y Z 0 1 2 3 4 5 6 7 8 9 . _ -
drop_chars = $(if $(2),$(call drop_chars,$(subst $(firstword $(2)),,$(1)),$(wordlist 2,$(words $(2)),$(2))),$(1))
not_plain = $(strip $(foreach w,$(1),$(if $(call drop_chars,$(w),$(NAME_CHARS))$(filter .% _% -%,$(w)),$(w))))
PARALLEL_PROBLEM = $(if $(strip $(PARALLEL)),$(if $(call not_plain,$(PARALLEL)),$(PARALLEL_NOT_PLAIN),$(if $(filter all,$(PARALLEL)),$(PARALLEL_SELF))),$(PARALLEL_EMPTY))
need_parallel = $(if $(PARALLEL_PROBLEM),@printf '%s\n' '$(PARALLEL_PROBLEM)' >&2; exit 1)

# Set on the recursive make `all` and `gate-unit` start, and so seen again
# only when that make reaches `all` once more — a target in PARALLEL that
# depends on `all`. Unexported, so it never reaches a target's recipes, and
# set the same way by both, so a target sees the same under each.
unexport SKELETON_IN_GATE
REENTRY = make all was reached again from inside the gate — a target PARALLEL lists depends on all: list your gate targets instead — AGENTS.md § Gate
need_fresh = $(if $(SKELETON_IN_GATE),@printf '%s\n' '$(REENTRY)' >&2; exit 1)

## all: the gate — every step, in parallel where possible
all:
	$(need_parallel)
	$(need_fresh)
	@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(PARALLEL)
	@printf '\033[32mgate: all steps passed\033[0m\n'

## gate-ready: exit 0 when every target `all` runs is filled in. CI asks this
## before running the gate, so a skeleton's placeholders do not read as a failure
## and a configured project's gate cannot be skipped by an unrelated placeholder.
## It answers that question only: a PARALLEL that is broken is `all`'s to refuse,
## and gate-targets', so CI runs `make all` and goes red on it — gate.yml reads
## every gate-ready refusal as "unfilled, skip", which would turn it green.
gate-ready:
	@test -z "$(UNFILLED_IN_GATE)" || { \
		printf 'gate not ready — still placeholders: %s\n' "$(UNFILLED_IN_GATE)" >&2; exit 1; }

## gate-targets: the targets `all` runs, one per line, read off PARALLEL as
## `all` reads it — the units the agent lane's final gate runs a runner each
## (docs/agent-loop.md, the final gate's section). Into the file
## SKELETON_GATE_OUT names, when it names one: what a project Makefile prints
## while it is parsed, a `$(info …)`, goes to stdout, never into the list.
gate-targets:
	$(need_parallel)
	@printf '%s\n' $(PARALLEL) $(if $(SKELETON_GATE_OUT),> '$(SKELETON_GATE_OUT)')

# The one target `gate-unit` runs, from the environment and never passed on:
# a command-line variable would reach the target through MAKEFLAGS, and an
# exported one through its environment, where `make all` sets neither.
unexport SKELETON_GATE_UNIT
UNIT_PROBLEM = $(if $(filter-out 1,$(words $(SKELETON_GATE_UNIT)))$(findstring %,$(SKELETON_GATE_UNIT)),SKELETON_GATE_UNIT must name exactly one target PARALLEL lists,$(if $(filter $(SKELETON_GATE_UNIT),$(PARALLEL)),,SKELETON_GATE_UNIT names a target PARALLEL does not list))
need_unit = $(if $(UNIT_PROBLEM),@printf '%s\n' '$(UNIT_PROBLEM)' >&2; exit 1)

## gate-unit: one target of `all`, named by the SKELETON_GATE_UNIT environment
## variable, run as `all` runs it — through the same recursive $(MAKE), with
## the same output sync and -j$(JOBS), so the target sees the MAKELEVEL and
## MAKEFLAGS `all` gives it and no variable of the skeleton's. A leg of the
## agent lane's final gate runs one this way.
gate-unit:
	$(need_parallel)
	$(need_unit)
	@SKELETON_IN_GATE=1 $(MAKE) $(OUTPUT_SYNC) -j$(JOBS) $(SKELETON_GATE_UNIT)

# Claude Code reads AGENTS.md only through CLAUDE.md's `@AGENTS.md` import: a
# project's own CLAUDE.md without it leaves every rule unloaded, silently.
# The rule, a symlink to AGENTS.md included, is .github/scripts/claude-md-imports.
CLAUDE_MD_PROBLEM = CLAUDE.md is missing or does not import @AGENTS.md — Claude Code never loads this repo's rules: add a line holding @AGENTS.md to it (AGENTS.md § Which agents this supports)
# A filled gate whose CI runner installs nothing: gate.yml's gate job and the
# lane's final gate run `make all` after project.json's base and gate profiles
# alone. Exit 3 when both are empty; a project.json missing or not the
# schema raises, exits 1 and says nothing here — make harness reports it.
NO_GATE_TOOLCHAIN = { python3 -c 'import json, sys; p = json.load(open(".skeleton/project.json"))["toolchain"]["profiles"]; sys.exit(0 if p.get("base") or p.get("gate") else 3)' 2>/dev/null; [ $$? -ne 3 ]; }
NO_GATE_TOOLCHAIN_MSG = the gate is filled in, but .skeleton/project.json's base and gate profiles are empty: CI runs make all on a runner with no toolchain installed — add the setup steps there, then make skeleton-render (AGENTS.md § Port the skeleton into a project)

# DOCTOR_HOOK runs as its own `sh -c` program, single-quoted here, so a
# one-line hook that does not parse fails alone and a `set -e` in it holds. A
# value with a newline in it (a multi-line `define`) is split by make into
# recipe lines and breaks doctor itself: one line, or a script the hook names. Never exported:
# an exported value would reach every recipe, the harness's own doctor
# fixtures among them.
DOCTOR_HOOK ?=
DOCTOR_HOOK_QUOTED = '$(subst ','\'',$(DOCTOR_HOOK))'

## help: every documented target, one per line
help:
	@awk '/^## [A-Za-z0-9_.-]+: / { name = $$2; sub(/:$$/, "", name); desc = $$0; sub(/^## [^:]*: /, "", desc); printf "%-18s %s\n", name, desc }' $(MAKEFILE_LIST)

## doctor: is this clone set up? Fails when not — make exits 2 — printing the lines to run.
## A project's own checks go in DOCTOR_HOOK, set in its Makefile (empty here).
## Setup, not gate — deliberately outside `all` (AGENTS.md § Setup).
doctor:
	@fail=0; \
	[ "$$(git config core.hooksPath)" = ".githooks" ] || { echo "✗ git config core.hooksPath .githooks   (main is unprotected until this runs)"; fail=1; }; \
	command -v jq >/dev/null 2>&1      || { echo "✗ jq missing: every .claude/hooks guard fails open"; fail=1; }; \
	grep -q "block-secret-dump.py" .claude/settings.json 2>/dev/null || { echo "✗ .claude/settings.json does not register .claude/hooks/block-secret-dump.py — the secret-dump guard is installed and inert (docs/secret-dump-guard.md)"; fail=1; }; \
	[ -z '$(PARALLEL_PROBLEM)' ] || { echo '✗ $(PARALLEL_PROBLEM)'; fail=1; }; \
	bash .github/scripts/claude-md-imports . || { echo "✗ $(CLAUDE_MD_PROBLEM)"; fail=1; }; \
	command -v python3 >/dev/null 2>&1 || { echo "✗ python3 missing: dangerous-actions-blocker keeps only its false positives"; fail=1; }; \
	(cd / && python3 -c 'import yaml') >/dev/null 2>&1 || { echo "✗ PyYAML missing (pip install pyyaml): make harness cannot check the agent workflows"; fail=1; }; \
	python3 .github/scripts/maestro-config-check --doctor || fail=1; \
	.claude/bin/codex-run check >/dev/null 2>&1 || { echo "✗ codex: $$(.claude/bin/codex-run check 2>&1 | tail -1) — codex-run and the plan gate cannot run (AGENTS.md § Setup)"; fail=1; }; \
	[ -z "$(UNFILLED_IN_GATE)" ] || echo "· gate targets still unfilled: $(UNFILLED_IN_GATE) — make all is red until they are"; \
	[ -z "$(filter-out $(PARALLEL),$(UNFILLED))" ] || echo "· unfilled outside the gate: $(filter-out $(PARALLEL),$(UNFILLED))"; \
	[ -n "$(UNFILLED_IN_GATE)$(PARALLEL_PROBLEM)" ] || $(NO_GATE_TOOLCHAIN) || echo "· $(NO_GATE_TOOLCHAIN_MSG)"; \
	[ -d .codegraph ] || echo "· codegraph init not run — pipeline step 0 falls back to grep"; \
	.claude/bin/tf-apply check >/dev/null 2>&1 || echo "· terraform or a sha256 tool missing — § Applying cannot run here"; \
	[ -d "$$HOME/.claude/rules/ecc" ] || echo "· ECC not installed — recommended, AGENTS.md § Install ECC"; \
	$(if $(strip $(DOCTOR_HOOK)),sh -c $(DOCTOR_HOOK_QUOTED) || { echo "✗ DOCTOR_HOOK exited non-zero"; fail=1; };) \
	if [ "$$fail" -ne 0 ]; then exit 1; fi; \
	if [ -n "$(UNFILLED_IN_GATE)" ]; then echo "✓ clone is set up — the gate is not: make all stays red until the targets above are filled in"; else echo "✓ clone is set up"; fi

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
	"bash .claude/bin/allowlist-reach --check" \
	"bash .claude/bin/docs-check.test.sh" \
	"bash .claude/bin/lot.test.sh" \
	"bash .github/workflows/agent-workflows.test.sh" \
	"bash .github/agent-write-boundary.test.sh" \
	"bash .github/agent-pick-token.test.sh" \
	"bash .github/agent-diagnose.test.sh" \
	"bash .github/agent-select-runtime.test.sh" \
	"bash .github/agent-openrouter-review.test.sh" \
	"bash .github/agent-issue-brief.test.sh" \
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
	"bash .github/scripts/skeleton-mk.test.sh" \
	"bash .github/scripts/project-fields.test.sh" \
	"bash .github/scripts/spec-audit.test.sh" \
	"bash .github/scripts/spec-check.test.sh" \
	"bash .github/scripts/issue-edit.test.sh" \
	"bash .skeleton/sync.test.sh" \
	"bash .skeleton/render.test.sh" \
	"bash .skeleton/settings-merge.test.sh" \
	"bash .skeleton/codex-block.test.sh" \
	".skeleton/sync --check" \
	"bash .github/scripts/check-doc-links.test.sh" \
	"bash .github/scripts/verify-action-pins.test.sh" \
	"bash .github/scripts/ruff-check.test.sh" \
	"bash .github/scripts/ruff-check" \
	"bash .github/scripts/maestro-config-check.test.sh" \
	"python3 .github/scripts/maestro-config-check" \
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
## at once through run-parallel, which prints a progress line to stderr every
## RUN_PARALLEL_PROGRESS seconds and, run natively, keeps its logs when
## interrupted. Filled in already; green on a fresh clone, and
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

## spec-check: the filing audit on an issue already filed — issue=<n>; read-only,
## audits HEAD of this checkout (.github/scripts/spec-check)
spec-check:
	@.github/scripts/spec-check "$(issue)"

## check-docs: fail on a relative markdown link to a file that does not exist
check-docs:
	@python3 -I .github/scripts/check-doc-links.py

## check-actions: fail on an action not pinned to a SHA with a `# <tag>` comment;
## resolves each tag when gh is logged in, and says so when it is not (CI's
## gate.yml job passes --require-resolution)
check-actions:
	@bash .github/scripts/verify-action-pins.sh
