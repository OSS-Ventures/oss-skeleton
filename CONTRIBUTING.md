# Contributing

Thank you for helping. Six things to know first.

1. **Clone the upstream repository as `origin` and push to a fork remote.**
   `.github/scripts/is-skeleton` recognises the skeleton by `origin` alone, so a
   checkout whose `origin` is a fork reads as a project and skips the
   skeleton's own suites.
2. **Run `git config core.hooksPath .githooks` once per clone.** Never commit on
   `main`.
3. **The skeleton runs tags-only.** A pull request runs nothing in Actions and
   merges on the `skeleton/local-gate` status. An author without write access
   cannot post that status, so a maintainer starts
   `gh workflow run gate-on-demand.yml --ref main -f pull_request=<n>`.
4. **A pull request body opens with the plain French recap, then English.** A
   maintainer adds the recap when the contributor cannot write French.
5. **Contributions are accepted under the repository's MIT licence** (`LICENSE`).
6. **Vulnerabilities go through `SECURITY.md`**, never a public issue.
