# The skeleton's own gate, read by skeleton.mk only where .github/scripts/is-skeleton
# says this is oss-skeleton itself; never shipped (manifest: skeleton-only).
# `override`, because the seeded Makefile assigns PARALLEL after it includes
# skeleton.mk and a plain assignment there would win. The guard suites under
# Linux are the skeleton's whole gate: the Makefile's lint, types, coverage and
# iac are placeholders a project fills in, and the skeleton has none of them.
override PARALLEL = harness-linux
# Documented here, not in skeleton.mk, so `make help` lists them in the skeleton only:
## artifact-port-browser: the artifact-port extractor's browser suite and its bundle intake suite
## (bundle.test.sh needs node, which the harness image lacks, so it runs here) — needs node, Playwright and
## Chromium (PLAYWRIGHT_DIR=<dir holding node_modules>), so it is in no gate list (not `all`, not
## `harness`, not PARALLEL); its own workflow runs it, advisory. With the module off it says so and
## exits 0: there is nothing to run.
## catalogue-profiles: every tested module profile, each a fresh project synced
## from this checkout, then its make harness and make doctor — skeleton only,
## outside the gate (.github/scripts/catalogue-profiles); profiles="<name>…" picks some
