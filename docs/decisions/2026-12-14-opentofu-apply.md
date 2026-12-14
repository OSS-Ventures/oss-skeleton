# tf-apply applies through the binary project.json names

Date: 2026-12-14. Reference: `.claude/bin/tf-apply`, `overrides.terraform_binary`.

**A key, not detection on PATH.** `.skeleton/project.json` picks `terraform` or `tofu` in
`overrides.terraform_binary`, `terraform` by default. A machine that has both would make
PATH detection choose by accident, and a plan reviewed under one binary could be applied by
another on a different machine. The key is committed, so the choice is reviewed like any
other change. It is unbound to a rule: the composed block already names both binaries, so
nothing in it changes.

**The plan store is keyed by binary, not by a record kept beside the plan.** The store is
`<state>/plans/<root key>/<binary>/<digest>.tfplan`. A plan made by one binary is simply not
found by the other, so a switch of the key between `plan` and `run` refuses and the plan stays
in its store. A record naming the binary beside each plan would be a second file to keep in
step with the first, and a `run` would have to trust it. The reap runs over the whole root, so
plans of both binaries, and any plan from the earlier layout, go after a day. An earlier plan
is not found by `run`, and the human plans again.

**A refused block stops the launcher.** A missing python3 or reader, a refusal by the reader
or a value outside `terraform|tofu` dies and names why, for `plan`, `run` and `check` alike.
Falling back to `terraform` would apply a plan through a binary the project did not pick.
The one default is a repository with no `project.json`, which picks nothing.

**`TOFU_CLI_ARGS*` is scanned although unverified.** Whether OpenTofu reads those variables
was not measured. Refusing them costs nothing where it does not, and closes the injection of
flags the approved command never showed where it does.
