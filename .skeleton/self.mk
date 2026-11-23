# The skeleton's own gate, read by skeleton.mk only where .github/scripts/is-skeleton
# says this is oss-skeleton itself; never shipped (manifest: skeleton-only).
# `override`, because the seeded Makefile assigns PARALLEL after it includes
# skeleton.mk and a plain assignment there would win. The guard suites under
# Linux are the skeleton's whole gate: the Makefile's lint, types, coverage and
# iac are placeholders a project fills in, and the skeleton has none of them.
override PARALLEL = harness-linux
