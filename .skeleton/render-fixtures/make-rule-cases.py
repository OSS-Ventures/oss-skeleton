#!/usr/bin/env python3
# Generates invalid/, allowed/ and rules.tsv under the directory it is given: one blocking config
# per schema refusal and the nearest config that must keep rendering. Nothing it writes is committed:
# the suites that read it generate into their own temporary directory. It creates invalid/ and allowed/
# itself and refuses a directory that already holds either, or a rules.tsv.
# Run: python3 .skeleton/render-fixtures/make-rule-cases.py <output-dir>
import copy
import json
import os
import sys
HERE = os.path.dirname(os.path.abspath(__file__))
if len(sys.argv) != 2:
    sys.exit("usage: make-rule-cases.py <output-dir>")
root = sys.argv[1]
for name in ("invalid", "allowed", "rules.tsv"):
    if os.path.lexists(os.path.join(root, name)):
        sys.exit("make-rule-cases.py: %s already holds %s: refusing to overwrite" % (root, name))
SHA = "49933ea5288caeca8642d1e84afbd3f7d6820020"
# Each fragment is the JSON path and the rule's text, as the refusal prints them,
# so a fixture refused at the wrong place or for the wrong reason fails.
B2 = "toolchain.profiles.base[2]"   # the step with_base() appends
def base():
    return {"version": 3,
            "toolchain": {"profiles": {"base": [
                {"name": "Set up Node", "uses": "actions/setup-node", "sha": SHA, "tag": "v4.4.0",
                 "with": {"node-version": "22"}},
                {"name": "Install", "run": ["npm ci"], "cwd": "web"}]}}}
def run_step(**kw):
    s = {"run": ["npm ci"]}
    s.update(kw)
    return s
def with_base(step):
    c = base()
    c["toolchain"]["profiles"]["base"].append(step)
    return c
def with_profile(name, steps):
    c = base()
    c["toolchain"]["profiles"][name] = steps
    return c
def uses_step(**kw):
    s = {"uses": "actions/setup-node", "sha": SHA, "tag": "v4.4.0"}
    s.update(kw)
    return s

cases = []  # (rule, fragment, invalid, allowed) — str means raw text
def add(rule, frag, bad, good):
    cases.append((rule, frag, bad, good))

add("not-json", 'invalid JSON: Expecting property name', '{"version": 3,', base())
add("nan-constant", 'invalid JSON: `NaN` is not JSON', '{"version": NaN}', base())
add("duplicate-key", 'invalid JSON: duplicate key `version`', '{"version": 3, "version": 3, "toolchain": {"profiles": {"base": []}}}',
    '{"version": 3, "toolchain": {"profiles": {"base": []}}}')
add("top-not-object", '(top level): must be an object', "[]", base())
add("version-missing", 'version: `version` must be the integer 3', {"toolchain": {"profiles": {"base": []}}}, {"version": 3, "toolchain": {"profiles": {"base": []}}})
add("version-wrong", 'version: `version` must be the integer 3', dict(base(), version=4), base())
add("version-bool", 'version: `version` must be the integer 3', dict(base(), version=True), base())
add("version-string", 'version: `version` must be the integer 3', dict(base(), version="1"), base())
add("unknown-top-key", '(top level): unknown key `extra`', dict(base(), extra={}), base())
c = base()
c["toolchain"]["profiles"]["deploy"] = []
add("unknown-profile", 'toolchain.profiles: unknown key `deploy`', c, dict(base(), toolchain={"profiles": {"base": [], "gate": []}}))
c = base()
c["toolchain"]["extra"] = 1
add("unknown-toolchain-key", 'toolchain: unknown key `extra`', c, base())
add("toolchain-missing", '(top level): `toolchain` is required', {"version": 3}, {"version": 3, "toolchain": {"profiles": {"base": []}}})
add("base-missing", 'toolchain.profiles: `base` is required', {"version": 3, "toolchain": {"profiles": {"gate": []}}},
    {"version": 3, "toolchain": {"profiles": {"base": [], "gate": []}}})
c = base()
c["toolchain"]["profiles"]["base"] = {"run": ["x"]}
add("profile-not-list", 'toolchain.profiles.base: must be a list', c, base())
add("step-not-object", 'toolchain.profiles.base[2]: must be an object', with_base("npm ci"), with_base(run_step()))
add("step-unknown-key", 'toolchain.profiles.base[2]: unknown key `id`', with_base(run_step(id="x")), with_base(run_step(name="x")))
add("step-both-run-uses", 'toolchain.profiles.base[2]: a step holds exactly one of `run` or `uses`', with_base(dict(uses_step(), run=["x"])), with_base(uses_step()))
add("step-neither", 'toolchain.profiles.base[2]: a step holds exactly one of `run` or `uses`', with_base({"name": "x"}), with_base(run_step(name="x")))
for key, val in (("env", {"A": "b"}), ("if", "always()"), ("permissions", {}), ("continue-on-error", True),
                 ("shell", "bash"), ("working-directory", "web")):
    add("forbidden-" + key, B2 + ": forbidden key `%s`" % key, with_base(run_step(**{key: val})), with_base(run_step(cwd="web")))
add("forbidden-in-uses-step", 'toolchain.profiles.base[2]: forbidden key `env`', with_base(uses_step(env={"A": "b"})), with_base(uses_step()))
add("expr-in-run", 'toolchain.profiles.base[2].run[0]: `${{` is refused', with_base(run_step(run=["echo ${{ secrets.X }}"])), with_base(run_step(run=["echo ${HOME} {{ x }}"])))
add("expr-in-name", 'toolchain.profiles.base[2].name: `${{` is refused', with_base(run_step(name="${{ github.token }}")), with_base(run_step(name="$ {{ not one }}")))
add("expr-in-with", 'toolchain.profiles.base[2].with.token: `${{` is refused', with_base(uses_step(**{"with": {"token": "${{ secrets.GITHUB_TOKEN }}"}})),
    with_base(uses_step(**{"with": {"token": "{{ literal }}"}})))
add("newline-in-run", 'toolchain.profiles.base[2].run[0]: control character U+000A is refused', with_base(run_step(run=["echo a\necho b"])), with_base(run_step(run=["echo a", "echo b"])))
add("newline-in-name", 'toolchain.profiles.base[2].name: control character U+000A is refused', with_base(run_step(name="a\n  if: always()")), with_base(run_step(name="a if: always()")))
add("cr-in-run", 'toolchain.profiles.base[2].run[0]: control character U+000D is refused', with_base(run_step(run=["echo a\r"])), with_base(run_step(run=["echo a"])))
add("nul-in-name", 'toolchain.profiles.base[2].name: control character U+0000 is refused', with_base(run_step(name="a\u0000b")), with_base(run_step(name="ab")))
add("tab-in-run", 'toolchain.profiles.base[2].run[0]: control character U+0009 is refused', with_base(run_step(run=["\techo"])), with_base(run_step(run=["echo", "    echo"])))
add("del-in-with", 'toolchain.profiles.base[2].with.a: control character U+007F is refused', with_base(uses_step(**{"with": {"a": "x\u007fy"}})), with_base(uses_step(**{"with": {"a": "xy"}})))
add("line-separator", 'toolchain.profiles.base[2].run[0]: a line separator, byte-order mark or surrogate (U+2028) is refused', with_base(run_step(run=["echo a b"])), with_base(run_step(run=["echo aéb"])))
add("bom-in-value", 'toolchain.profiles.base[2].name: a line separator, byte-order mark or surrogate (U+FEFF) is refused', with_base(run_step(name="﻿name")), with_base(run_step(name="name")))
sur = json.dumps(with_base(run_step(name="SURROGATE")), indent=2).replace("SURROGATE", "\\ud800") + "\n"
add("noncharacter-fffe-in-name", B2 + ".name: U+FFFE is outside YAML's printable set",
    with_base(run_step(name="a\ufffeb")), with_base(run_step(name="a\ufffdb")))
add("noncharacter-ffff-in-with", B2 + ".with.a: U+FFFF is outside YAML's printable set",
    with_base(uses_step(**{"with": {"a": "x\uffffy"}})), with_base(uses_step(**{"with": {"a": "x\U00010000y"}})))
add("surrogate-in-name", 'toolchain.profiles.base[2].name: a line separator, byte-order mark or surrogate (U+D800) is refused', sur, with_base(run_step(name="\U0001F600 emoji")))
add("marker-in-run", 'toolchain.profiles.base[2].run[0]: `oss-skeleton:insert` is refused', with_base(run_step(run=["# oss-skeleton:insert toolchain-base"])),
    with_base(run_step(run=["# oss-skeleton insert, not the marker"])))
add("marker-in-name", 'toolchain.profiles.base[2].name: `oss-skeleton:insert` is refused', with_base(run_step(name="x # oss-skeleton:insert flag-can-run-tests")),
    with_base(run_step(name="x oss-skeleton")))
add("cwd-absolute", 'toolchain.profiles.base[2].cwd: `cwd` must be relative', with_base(run_step(cwd="/etc")), with_base(run_step(cwd="etc")))
add("cwd-dotdot", "toolchain.profiles.base[2].cwd: `cwd` segment '..' is refused", with_base(run_step(cwd="web/../..")), with_base(run_step(cwd="web/a..b")))
add("cwd-dot", "toolchain.profiles.base[2].cwd: `cwd` segment '.' is refused", with_base(run_step(cwd="./web")), with_base(run_step(cwd="web/.config")))
add("cwd-empty-segment", "toolchain.profiles.base[2].cwd: `cwd` segment '' is refused", with_base(run_step(cwd="web//app")), with_base(run_step(cwd="web/app")))
add("cwd-space", "toolchain.profiles.base[2].cwd: `cwd` segment 'my app' is refused", with_base(run_step(cwd="my app")), with_base(run_step(cwd="my-app")))
add("cwd-not-string", 'toolchain.profiles.base[2].cwd: must be a string', with_base(run_step(cwd=["web"])), with_base(run_step(cwd="web")))
# packages_token: `true` on one run step, or nothing (render_gate.py adds the job's `packages: read`).
add("packages-token-false", B2 + ".packages_token: must be `true`, or absent",
    with_base(run_step(packages_token=False)), with_base(run_step(packages_token=True)))
add("packages-token-string", B2 + ".packages_token: must be `true`, or absent",
    with_base(run_step(packages_token="true")), with_base(run_step(packages_token=True)))
add("packages-token-int", B2 + ".packages_token: must be `true`, or absent",
    with_base(run_step(packages_token=1)), with_base(run_step(packages_token=True)))
add("packages-token-on-uses", B2 + ": unknown key `packages_token`",
    with_base(uses_step(packages_token=True)), with_base(run_step(packages_token=True)))
c = with_base(run_step(packages_token=True))
c["toolchain"]["profiles"]["gate"] = [run_step(packages_token=True)]
add("packages-token-twice", "toolchain.profiles.gate[0].packages_token: `packages_token` is already on " + B2,
    c, with_profile("gate", [run_step(packages_token=True)]))
add("run-not-list", 'toolchain.profiles.base[2].run: must be a list', with_base(run_step(run="npm ci")), with_base(run_step(run=["npm ci"])))
add("run-empty", 'toolchain.profiles.base[2].run: `run` must hold at least one line', with_base(run_step(run=[])), with_base(run_step(run=["true"])))
add("run-line-not-string", 'toolchain.profiles.base[2].run[0]: must be a string', with_base(run_step(run=[1])), with_base(run_step(run=["1"])))
add("run-first-line-indented", 'toolchain.profiles.base[2].run[0]: the first line must be non-empty and must not start with a space', with_base(run_step(run=["  npm ci"])), with_base(run_step(run=["npm ci", "  --verbose"])))
add("run-first-line-empty", 'toolchain.profiles.base[2].run[0]: the first line must be non-empty and must not start with a space', with_base(run_step(run=["", "npm ci"])), with_base(run_step(run=["npm ci", ""])))
add("name-not-string", 'toolchain.profiles.base[2].name: must be a string', with_base(run_step(name=1)), with_base(run_step(name="1")))
add("name-empty", 'toolchain.profiles.base[2].name: must not be empty', with_base(run_step(name="")), with_base(run_step(name=" ")))
add("uses-local", 'toolchain.profiles.base[2].uses: `uses` must be owner/repo[/path] — no `./`, no `docker://`, no `@ref`', with_base(uses_step(uses="./.github/actions/x")), with_base(uses_step(uses="owner/repo/.github/actions/x")))
add("uses-docker", 'toolchain.profiles.base[2].uses: `uses` must be owner/repo[/path] — no `./`, no `docker://`, no `@ref`', with_base(uses_step(uses="docker://alpine")), with_base(uses_step(uses="docker/setup-buildx-action")))
add("uses-with-ref", 'toolchain.profiles.base[2].uses: `uses` must be owner/repo[/path] — no `./`, no `docker://`, no `@ref`', with_base(uses_step(uses="actions/setup-node@v4")), with_base(uses_step(uses="actions/setup-node")))
add("uses-no-repo", 'toolchain.profiles.base[2].uses: `uses` must be owner/repo[/path] — no `./`, no `docker://`, no `@ref`', with_base(uses_step(uses="actions")), with_base(uses_step(uses="actions/x")))
add("uses-dotdot", "toolchain.profiles.base[2].uses: `uses` segment '..' is refused", with_base(uses_step(uses="owner/repo/../x")), with_base(uses_step(uses="owner/repo/x..y")))
add("uses-space", 'toolchain.profiles.base[2].uses: `uses` must be owner/repo[/path] — no `./`, no `docker://`, no `@ref`', with_base(uses_step(uses="owner/repo # v1")), with_base(uses_step(uses="owner/repo")))
add("sha-short", 'toolchain.profiles.base[2].sha: `sha` must be 40 lowercase hex characters', with_base(uses_step(sha=SHA[:7])), with_base(uses_step(sha=SHA)))
add("sha-uppercase", 'toolchain.profiles.base[2].sha: `sha` must be 40 lowercase hex characters', with_base(uses_step(sha=SHA.upper())), with_base(uses_step(sha=SHA)))
add("sha-missing", 'toolchain.profiles.base[2]: `sha` is required beside `uses`', with_base({"uses": "actions/x", "tag": "v1"}), with_base({"uses": "actions/x", "tag": "v1", "sha": SHA}))
add("tag-missing", 'toolchain.profiles.base[2]: `tag` is required beside `uses`', with_base({"uses": "actions/x", "sha": SHA}), with_base({"uses": "actions/x", "sha": SHA, "tag": "v1"}))
add("tag-space", 'toolchain.profiles.base[2].tag: `tag` must match [A-Za-z0-9][A-Za-z0-9._+-]*', with_base(uses_step(tag="v1 # x")), with_base(uses_step(tag="v1.0.0+meta")))
add("with-not-object", 'toolchain.profiles.base[2].with: must be an object', with_base(uses_step(**{"with": ["a"]})), with_base(uses_step(**{"with": {"a": "b"}})))
add("with-non-string", 'toolchain.profiles.base[2].with.node-version: must be a string', with_base(uses_step(**{"with": {"node-version": 22}})), with_base(uses_step(**{"with": {"node-version": "22"}})))
add("with-bad-key", "toolchain.profiles.base[2].with: `with` key 'a b' must match [A-Za-z0-9_][A-Za-z0-9_-]*", with_base(uses_step(**{"with": {"a b": "x"}})), with_base(uses_step(**{"with": {"a_b-c": "x"}})))
# GitHub reads action inputs case-insensitively: two keys equal once folded
# leave which one the action reads to GitHub, so a later `"false"` could not turn it off.
CASE_RULE = "`with` keys %r and %r differ only by case: an action reads its inputs case-insensitively"
add("with-key-case-duplicate", B2 + ".with: " + CASE_RULE % ("Node-Version", "node-version"),
    with_base(uses_step(**{"with": {"node-version": "22", "Node-Version": "20"}})),
    with_base(uses_step(**{"with": {"node-version": "22", "node_version": "20"}})))
add("with-on-run-step", 'toolchain.profiles.base[2]: unknown key `with`', with_base(run_step(**{"with": {"a": "b"}})), with_base(run_step()))
add("run-step-sha", 'toolchain.profiles.base[2]: unknown key `sha`', with_base(run_step(sha=SHA)), with_base(run_step()))
add("version-1", "version: `version` 1 is the retired lane's schema: delete the top-level `command_permissions`, and the profiles `implementer`, `opencode` and `referee` from `toolchain.profiles`, then set `version` to 3",
    dict(base(), version=1), base())
add("version-2", "version: `version` 2 predates schema 3: set `version` to 3; nothing else changes",
    dict(base(), version=2), base())
c = base()
c["command_permissions"] = {"test": ["npm test"]}
add("command-permissions-top", "(top level): unknown key `command_permissions`", c, base())
# The retired lane's profiles: v3 refuses them by name.
for retired in ("implementer", "opencode", "referee"):
    c = base()
    c["toolchain"]["profiles"][retired] = [run_step()]
    add("profile-" + retired, "toolchain.profiles: unknown key `%s`: the retired lane's profile" % retired, c,
        with_profile("gate", [run_step()]))
# The gate job renders `base` then `gate`: there is no `final` profile to drift from it.
c = base()
c["toolchain"]["profiles"]["final"] = [run_step()]
add("profile-final", "toolchain.profiles: unknown key `final`: the gate job renders `base` then `gate`", c,
    with_profile("gate", [run_step()]))
# A fallback gate would run on fresh runners set up by `base` then `gate`: no profile of its own.
c = base()
c["toolchain"]["profiles"]["fallback"] = [run_step(cwd="web")]
add("profile-fallback", "toolchain.profiles: unknown key `fallback`: a fallback gate runs on fresh runners", c,
    with_profile("gate", [run_step(cwd="web")]))
# No cache in a profile the gate job renders, in any spelling; elsewhere, and turned off, it stays.
CACHE_RULE = "turns on a cache, refused in a profile the gate job runs"
c = base()
c["toolchain"]["profiles"]["base"][0]["with"]["cache"] = "npm"
add("cache-in-base", "toolchain.profiles.base[0].with.cache: `cache` " + CACHE_RULE, c,
    with_profile("gate", [uses_step(**{"with": {"cache": "false"}})]))
add("cache-path-in-gate", "toolchain.profiles.gate[0].with.cache-dependency-path: `cache-dependency-path` " + CACHE_RULE,
    with_profile("gate", [uses_step(**{"with": {"cache-dependency-path": "web/package-lock.json"}})]),
    with_profile("gate", [uses_step(**{"with": {"cache": "false"}})]))
add("cache-key-case", "toolchain.profiles.base[2].with.Cache: `Cache` " + CACHE_RULE,
    with_base(uses_step(**{"with": {"Cache": "npm"}})), with_base(uses_step(**{"with": {"cache": "false"}})))
add("cache-action-in-gate", "toolchain.profiles.gate[0].uses: `actions/cache` " + CACHE_RULE,
    with_profile("gate", [uses_step(uses="actions/cache")]), with_profile("gate", [uses_step(uses="actions/cachet")]))
add("cache-action-subpath", "toolchain.profiles.base[2].uses: `Actions/Cache/restore` " + CACHE_RULE,
    with_base(uses_step(uses="Actions/Cache/restore")), with_base(uses_step(uses="actions/cachet")))
# An action whose cache is on with no input asking for it: refused in those
# profiles unless the step turns it off; elsewhere, and turned off, it stays.
DEFAULT_RULE = "turns on a cache by default, refused in a profile the gate job runs unless the step sets `%s: \"false\"`"
GO = {"uses": "actions/setup-go", "tag": "v5.5.0", "with": {"go-version": "1.24"}}
add("cache-default-go", "toolchain.profiles.base[2].uses: `actions/setup-go` " + DEFAULT_RULE % "cache",
    with_base(uses_step(**GO)), with_base(uses_step(**dict(GO, **{"with": {"go-version": "1.24", "cache": "false"}}))))
add("cache-default-go-case", "toolchain.profiles.gate[0].uses: `Actions/Setup-Go` " + DEFAULT_RULE % "cache",
    with_profile("gate", [uses_step(**dict(GO, uses="Actions/Setup-Go"))]),
    with_profile("gate", [uses_step(**dict(GO, uses="Actions/Setup-Go", **{"with": {"CACHE": "false"}}))]))
NODE5 = {"tag": "v5.0.0", "with": {"node-version": "22"}}
add("cache-default-node5", "toolchain.profiles.base[2].uses: `actions/setup-node` " + DEFAULT_RULE % "package-manager-cache",
    with_base(uses_step(**NODE5)),
    with_base(uses_step(**dict(NODE5, **{"with": {"node-version": "22", "package-manager-cache": "false"}}))))
# A tag whose major cannot be read is held to the default of the newest major;
# v4, which has no such default, stays.
add("cache-default-node-untagged", "toolchain.profiles.gate[0].uses: `actions/setup-node` " + DEFAULT_RULE % "package-manager-cache",
    with_profile("gate", [uses_step(tag="main")]), with_profile("gate", [uses_step(tag="v4.4.0")]))
# The bypass the case rule closes: an off input and its on twin in one step.
add("cache-default-case-duplicate", "toolchain.profiles.gate[0].with: " + CASE_RULE % ("PACKAGE-MANAGER-CACHE", "package-manager-cache"),
    with_profile("gate", [uses_step(**dict(NODE5, **{"with": {"PACKAGE-MANAGER-CACHE": "false", "package-manager-cache": "true"}}))]),
    with_profile("gate", [uses_step(**dict(NODE5, **{"with": {"PACKAGE-MANAGER-CACHE": "false"}}))]))
UV = {"uses": "astral-sh/setup-uv", "tag": "v6.4.3"}
add("cache-default-uv", "toolchain.profiles.base[2].uses: `astral-sh/setup-uv` " + DEFAULT_RULE % "enable-cache",
    with_base(uses_step(**dict(UV, **{"with": {"enable-cache": "true"}}))),
    with_base(uses_step(**dict(UV, **{"with": {"enable-cache": "false"}}))))

# The gate job's runner: GitHub-hosted labels only.
LABELS = "(ubuntu-latest, ubuntu-24.04, ubuntu-22.04, ubuntu-24.04-arm)"
for rule, label, near in (("runs-on-not-allowed", "ubuntu-20.04", "ubuntu-22.04"), ("runs-on-self-hosted", "self-hosted", "ubuntu-24.04-arm"),
                          ("runs-on-case", "Ubuntu-Latest", "ubuntu-latest")):
    add(rule, "runs_on: `%s` is not an allowed runner label %s" % (label, LABELS), dict(base(), runs_on=label), dict(base(), runs_on=near))
add("runs-on-not-string", "runs_on: must be a string", dict(base(), runs_on=["ubuntu-latest"]), dict(base(), runs_on="ubuntu-24.04"))

# Shards: the matrix legs of `make all`.
def shards(*items):
    return dict(base(), shards=list(items))
def shard(name, *targets):
    return {"name": name, "targets": list(targets)}
NAME_RULE = "must match [a-z0-9][a-z0-9-]{0,29}"
add("shards-not-list", "shards: must be a list", dict(base(), shards={"name": "a"}), shards(shard("a", "lint")))
add("shards-empty", "shards: must hold at least one shard", dict(base(), shards=[]), shards(shard("a", "lint")))
add("shards-too-many", "shards: holds 65 shards, more than the 64 a gate may split into", shards(*[shard("s%d" % i, "t%d" % i) for i in range(65)]), shards(*[shard("s%d" % i, "t%d" % i) for i in range(64)]))
add("shard-not-object", "shards[1]: must be an object", shards(shard("a", "lint"), "b"), shards(shard("a", "lint"), shard("b", "types")))
add("shard-unknown-key", "shards[0]: unknown key `profiles`", shards(dict(shard("a", "lint"), profiles=["gate"])), shards(shard("a", "lint")))
add("shard-name-missing", "shards[0]: `name` is required", shards({"targets": ["lint"]}), shards(shard("a", "lint")))
add("shard-targets-missing", "shards[0]: `targets` is required", shards({"name": "a"}), shards(shard("a", "lint")))
add("shard-name-not-string", "shards[0].name: must be a string", shards(shard(1, "lint")), shards(shard("1", "lint")))
add("shard-name-uppercase", "shards[0].name: 'Web' " + NAME_RULE, shards(shard("Web", "lint")), shards(shard("web", "lint")))
add("shard-name-leading-dash", "shards[0].name: '-web' " + NAME_RULE, shards(shard("-web", "lint")), shards(shard("web-2", "lint")))
add("shard-name-empty", "shards[0].name: '' " + NAME_RULE, shards(shard("", "lint")), shards(shard("a", "lint")))
add("shard-name-too-long", "shards[0].name: '%s' %s" % ("a" * 31, NAME_RULE), shards(shard("a" * 31, "lint")), shards(shard("a" * 30, "lint")))
add("shard-name-duplicate", "shards[1].name: `web` is already the name of shards[0]", shards(shard("web", "lint"), shard("web", "types")), shards(shard("web", "lint"), shard("web2", "types")))
add("shard-targets-not-list", "shards[0].targets: must be a list", shards({"name": "a", "targets": "lint types"}), shards(shard("a", "lint", "types")))
add("shard-targets-empty", "shards[0].targets: must hold at least one target", shards(shard("a")), shards(shard("a", "lint")))
add("shard-target-not-string", "shards[0].targets[1]: must be a string", shards(shard("a", "lint", 2)), shards(shard("a", "lint", "2")))
for rule, bad, near in (("shard-target-path", "web/lint", "web.lint"), ("shard-target-flag", "-k", "k-"),
                        ("shard-target-assignment", "X=1", "X_1"), ("shard-target-space", "lint types", "lint-types")):
    add(rule, "shards[0].targets[0]: %r is not a plain target name" % bad, shards(shard("a", bad)), shards(shard("a", near)))
add("shard-target-all", "shards[1].targets[0]: `all` is refused", shards(shard("a", "lint"), shard("b", "all")), shards(shard("a", "lint"), shard("b", "all2")))
add("shard-target-duplicate-in-shard", "shards[0].targets[1]: `lint` is already listed in shards[0].targets", shards(shard("a", "lint", "lint")), shards(shard("a", "lint", "Lint")))
add("shard-target-duplicate-across", "shards[1].targets[0]: `lint` is already listed in shards[0].targets", shards(shard("a", "lint"), shard("b", "lint")), shards(shard("a", "lint"), shard("b", "lint2")))

# A shard's `profile`: a key of toolchain.profiles of its own, installed on its leg between `base` and `gate`.
GO_STEP = {"name": "Set up Go", "uses": "actions/setup-go", "sha": SHA, "tag": "v5.0.0", "with": {"go-version": "1.23", "cache": "false"}}
def profiled(*items, **profiles):
    c = shards(*items)
    c["toolchain"]["profiles"].update({k: v for k, v in profiles.items()})
    return c
def pshard(name, target, profile):
    return dict(shard(name, target), profile=profile)
SP0_ = "shards[0].profile"
# Two shards may share a profile: the near miss of a shard naming one that does not exist.
add("shard-profile-unknown", "shards[1].profile: `node` is not a key of toolchain.profiles",
    profiled(pshard("a", "lint", "go"), pshard("b", "types", "node"), go=[GO_STEP]),
    profiled(pshard("a", "lint", "go"), pshard("b", "types", "go"), go=[GO_STEP]))
for rule, reserved in (("shard-profile-base", "base"), ("shard-profile-gate", "gate")):
    add(rule, SP0_ + ": `%s` is refused: every leg installs `base` and `gate` already" % reserved,
        profiled(pshard("a", "lint", reserved), shard("b", "types"), gate=[run_step()]),
        profiled(pshard("a", "lint", "go"), shard("b", "types"), gate=[run_step()], go=[GO_STEP]))
add("shard-profile-retired", SP0_ + ": `final` is a retired profile",
    profiled(pshard("a", "lint", "final")), profiled(pshard("a", "lint", "finals"), finals=[run_step()]))
add("shard-profile-not-string", SP0_ + ": must be a string",
    profiled(pshard("a", "lint", ["go"]), go=[GO_STEP]), profiled(pshard("a", "lint", "go"), go=[GO_STEP]))
add("shard-profile-empty", SP0_ + ": must not be empty",
    profiled(pshard("a", "lint", ""), go=[GO_STEP]), profiled(shard("a", "lint")))
# A profile no shard names would render nowhere: an unknown key, as `deploy` is without shards.
add("profile-unused", "toolchain.profiles: unknown key `node`: no shard names it as its `profile`",
    profiled(pshard("a", "lint", "go"), shard("b", "types"), go=[GO_STEP], node=[run_step()]),
    profiled(pshard("a", "lint", "go"), pshard("b", "types", "node"), go=[GO_STEP], node=[run_step()]))
add("profile-name-uppercase", "toolchain.profiles: unknown key `Go`: a shard's profile is named like a shard",
    profiled(pshard("a", "lint", "Go"), Go=[GO_STEP]), profiled(pshard("a", "lint", "go-1"), **{"go-1": [GO_STEP]}))
# A shard's profile runs in the gate job, on the candidate's code: the same step rules as `gate`, no cache.
add("shard-profile-step-if", "toolchain.profiles.go[0]: forbidden key `if`",
    profiled(pshard("a", "lint", "go"), go=[dict(run_step(), **{"if": "always()"})]), profiled(pshard("a", "lint", "go"), go=[run_step()]))
add("shard-profile-step-env", "toolchain.profiles.go[0]: forbidden key `env`",
    profiled(pshard("a", "lint", "go"), go=[dict(run_step(), env={"GOFLAGS": "-mod=mod"})]),
    profiled(pshard("a", "lint", "go"), go=[run_step(run=["GOFLAGS=-mod=mod go mod download"])]))
add("shard-profile-expr", "toolchain.profiles.go[0].run[0]: `${{` is refused",
    profiled(pshard("a", "lint", "go"), go=[run_step(run=["echo ${{ matrix.shard }}"])]), profiled(pshard("a", "lint", "go"), go=[run_step(run=["echo $SHARD"])]))
add("shard-profile-cache-action", "toolchain.profiles.go[0].uses: `actions/cache` " + CACHE_RULE,
    profiled(pshard("a", "lint", "go"), go=[uses_step(uses="actions/cache", **{"with": {"path": "~/go", "key": "go"}})]),
    profiled(pshard("a", "lint", "go"), go=[GO_STEP]))
add("shard-profile-cache-default", "toolchain.profiles.go[0].uses: `actions/setup-go` turns on a cache by default",
    profiled(pshard("a", "lint", "go"), go=[dict(GO_STEP, **{"with": {"go-version": "1.23"}})]),
    profiled(pshard("a", "lint", "go"), go=[GO_STEP]))
# One step at most receives the packages token, across `base`, `gate` and every shard's profile.
add("packages-token-twice-shard-profile", "toolchain.profiles.go[0].packages_token: `packages_token` is already on " + B2,
    profiled(pshard("a", "lint", "go"), go=[run_step(packages_token=True)], base=base()["toolchain"]["profiles"]["base"] + [run_step(packages_token=True)]),
    profiled(pshard("a", "lint", "go"), go=[run_step(packages_token=True)]))

# --- preview: every refusal beside the nearest config that must keep validating ----
RESERVED = ("PORT", "K_SERVICE", "K_REVISION", "K_CONFIGURATION", "PREVIEW_PR")
def pv_neon():
    return {"project_id": "app-prod", "base_branch": "preview-base-g1", "database": "app", "role": "app_owner"}
def pv_service(**kw):
    s = {"name": "api", "context": "."}
    s.update(kw)
    return s
def pv(preview=None, **top):
    c = base()
    c["preview"] = {"neon": pv_neon(), "env": {}, "services": [pv_service()]}
    c["preview"].update(preview or {})
    c.update(top)
    return c
def pv_add(rule, frag, bad, good):
    add("preview-" + rule, frag, bad, good)

S0 = "preview.services[0]"
pv_add("not-object", "preview: must be an object", dict(base(), preview=[]), pv())
c = pv()
c["preview"]["extra"] = 1
pv_add("unknown-key", "preview: unknown key `extra`", c, pv())
for key in ("neon", "env", "services"):
    c = pv()
    del c["preview"][key]
    pv_add(key + "-missing", "preview: `%s` is required" % key, c, pv())
def pv_top(key, bad, good):
    return [dict(pv(), preview=dict(pv()["preview"], **{key: v})) for v in (bad, good)]
pv_add("max-concurrent-zero", "preview.max_concurrent: must be between 1 and 20", *pv_top("max_concurrent", 0, 1))
pv_add("max-concurrent-high", "preview.max_concurrent: must be between 1 and 20", *pv_top("max_concurrent", 21, 20))
pv_add("max-concurrent-bool", "preview.max_concurrent: must be an integer", *pv_top("max_concurrent", True, 5))
pv_add("max-concurrent-string", "preview.max_concurrent: must be an integer", *pv_top("max_concurrent", "5", 5))
# data: demo (the default, absent) or copy-staging; a public service is refused only on copy-staging
pv_add("data-unknown", "preview.data: 'staging' is refused: data is one of demo, copy-staging", *pv_top("data", "staging", "demo"))
pv_add("data-not-string", "preview.data: must be a string", *pv_top("data", True, "copy-staging"))
pv_add("data-copy-staging-public", "preview.services[1].public: a public service is refused while preview.data is copy-staging",
       *[dict(pv(), preview=dict(pv()["preview"], data=d, services=[pv_service(), pv_service(name="web", public=True)]))
         for d in ("copy-staging", "demo")])
pv_add("data-copy-staging-public-false", "preview.services[0].public: a public service is refused while preview.data is copy-staging",
       *[dict(pv(), preview=dict(pv()["preview"], data="copy-staging", services=[pv_service(public=p)])) for p in (True, False)])
pv_add("services-empty","preview.services: must hold between 1 and 8 services", *pv_top("services", [], [pv_service()]))
pv_add("services-not-list", "preview.services: must be a list", *pv_top("services", {}, [pv_service()]))
pv_add("services-too-many", "preview.services: must hold between 1 and 8 services",
       *pv_top("services", [pv_service(name="s%d" % i) for i in range(9)], [pv_service(name="s%d" % i) for i in range(8)]))
pv_add("service-not-object", "preview.services[0]: must be an object", *pv_top("services", ["api"], [pv_service()]))
pv_add("service-unknown-key", "preview.services[0]: unknown key `replicas`", *pv_top("services", [pv_service(replicas=1)], [pv_service()]))
pv_add("service-name-missing", "preview.services[0]: `name` is required", *pv_top("services", [{"context": "."}], [pv_service()]))
pv_add("service-context-missing", "preview.services[0]: `context` is required", *pv_top("services", [{"name": "api"}], [pv_service()]))

# neon
def pv_neon_with(**kw):
    return [dict(pv(), preview=dict(pv()["preview"], neon=dict(pv_neon(), **v))) for v in kw["pair"]]
def neon_case(rule, frag, bad, good):
    pv_add(rule, frag, *pv_neon_with(pair=(bad, good)))
pv_add("neon-not-object", "preview.neon: must be an object", *pv_top("neon", [], pv_neon()))
neon_case("neon-unknown-key", "preview.neon: unknown key `branch`", {"branch": "x"}, {})
c = pv()
del c["preview"]["neon"]["role"]
pv_add("neon-role-missing", "preview.neon: `role` is required", c, pv())
neon_case("neon-project-id", "preview.neon.project_id: 'App_Prod' is refused: [a-z0-9-]{1,60}", {"project_id": "App_Prod"}, {"project_id": "app-prod"})
neon_case("neon-branch-prefix", "preview.neon.base_branch: 'preview/pr-1' is refused: `preview/` names the branches a pull request owns",
          {"base_branch": "preview/pr-1"}, {"base_branch": "preview-pr-1"})
neon_case("neon-branch-leading-dash", "preview.neon.base_branch: '-main' is refused: a leading `-` would read as an option", {"base_branch": "-main"}, {"base_branch": "main-1"})
neon_case("neon-branch-dot", "preview.neon.base_branch: '.' is refused: a dot-only name", {"base_branch": "."}, {"base_branch": ".a"})
neon_case("neon-branch-dotdot", "preview.neon.base_branch: '..' is refused: a dot-only name", {"base_branch": ".."}, {"base_branch": "a.."})
neon_case("neon-branch-slash", "preview.neon.base_branch: 'a/b' is refused: [A-Za-z0-9._-]{1,63}", {"base_branch": "a/b"}, {"base_branch": "a.b"})
neon_case("neon-branch-long", "preview.neon.base_branch: '%s' is refused: [A-Za-z0-9._-]{1,63}" % ("b" * 64),
          {"base_branch": "b" * 64}, {"base_branch": "b" * 63})
neon_case("neon-database", "preview.neon.database: '1app' is refused: [A-Za-z_][A-Za-z0-9_]{0,62}", {"database": "1app"}, {"database": "_app"})
neon_case("neon-role", "preview.neon.role: 'app-owner' is refused: [A-Za-z_][A-Za-z0-9_]{0,62}", {"role": "app-owner"}, {"role": "app_owner"})
neon_case("neon-url-env", "preview.neon.database_url_env: 'db-url' is refused: an environment name is",
          {"database_url_env": "db-url"}, {"database_url_env": "DB_URL"})
neon_case("neon-url-env-reserved", "preview.neon.direct_url_env: `PORT` is reserved", {"direct_url_env": "PORT"}, {"direct_url_env": "DIRECT_URL"})
neon_case("neon-url-env-same", "preview.neon.direct_url_env: must differ from `database_url_env`",
          {"direct_url_env": "DATABASE_URL"}, {"direct_url_env": "DIRECT_DATABASE_URL"})
neon_case("neon-heading", "preview.neon.project_id: `##` is refused", {"project_id": "a##b"}, {"project_id": "a-b"})

# env
def env_case(rule, frag, bad, good):
    pv_add(rule, frag, *pv_top("env", bad, good))
env_case("env-not-object", "preview.env: must be an object", [], {})
env_case("env-value-not-string", "preview.env.LEVEL: must be a string", {"LEVEL": 1}, {"LEVEL": "1"})
env_case("env-name-invalid", "preview.env.1LEVEL: '1LEVEL' is refused: an environment name is", {"1LEVEL": "x"}, {"LEVEL": "x"})
for name in RESERVED:
    env_case("env-reserved-" + name.lower().replace("_", "-"), "preview.env.%s: `%s` is reserved" % (name, name), {name: "x"}, {name + "_X": "x"})
env_case("env-secret-looking", "preview.env.MAIL_API_KEY: `MAIL_API_KEY` looks like a secret: a literal is public repo data, use `secrets`",
         {"MAIL_API_KEY": "x"}, {"MAIL_KEY_ID": "x"})
env_case("env-secret-looking-case", "preview.env.db_password: `db_password` looks like a secret: a literal is public repo data, use `secrets`",
         {"db_password": "x"}, {"LOG_LEVEL": "x"})
env_case("env-secret-looking-pass", "preview.env.DB_PASS: `DB_PASS` looks like a secret: a literal is public repo data, use `secrets`",
         {"DB_PASS": "x"}, {"DB_PATH": "x"})
env_case("env-secret-looking-dsn", "preview.env.SENTRY_DSN: `SENTRY_DSN` looks like a secret: a literal is public repo data, use `secrets`",
         {"SENTRY_DSN": "x"}, {"SENTRY_ID": "x"})
env_case("env-trailing-hash", "preview.env.NOTE: a value ending in `#` is refused: it is joined into gcloud's `^##^`-delimited env list",
         {"NOTE": "x#"}, {"NOTE": "a # b"})
env_case("env-heading", "preview.env.NOTE: `##` is refused", {"NOTE": "a ## b"}, {"NOTE": "a # b"})
env_case("env-expression", "preview.env.NOTE: `${{` is refused", {"NOTE": "${{ secrets.X }}"}, {"NOTE": "$ {{ x }}"})
env_case("env-marker", "preview.env.NOTE: `oss-skeleton:insert` is refused", {"NOTE": "oss-skeleton:insert"}, {"NOTE": "oss-skeleton"})
env_case("env-control", "preview.env.NOTE: control character U+0001 is refused", {"NOTE": "\u0001"}, {"NOTE": "x"})

# services
def svc_case(rule, frag, bad, good):
    pv_add(rule, frag, *pv_top("services", [pv_service(**bad)], [pv_service(**good)]))
for rule, name, frag in (("name-case", "Api", "a service name is lowercase words joined by `-`"),
                         ("name-trailing-dash", "api-", "a service name is lowercase words joined by `-`"),
                         ("name-leading-digit", "1api", "a service name is lowercase words joined by `-`")):
    svc_case("service-" + rule, "%s.name: %r is refused: %s" % (S0, name, frag), {"name": name}, {"name": "api"})
svc_case("service-name-long", "%s.name: '%s' is refused: at most 30 characters" % (S0, "a" * 31), {"name": "a" * 31}, {"name": "a" * 30})
svc_case("service-name-pr-segment", "%s.name: 'web-pr' is refused: a `pr` segment" % S0, {"name": "web-pr"}, {"name": "web-prx"})
pv_add("service-name-duplicate", "preview.services[1].name: 'api' is refused: service names are unique",
       *pv_top("services", [pv_service(), pv_service()], [pv_service(), pv_service(name="web")]))
svc_case("service-context-absolute", "%s.context: `context` must be relative: no leading `/`" % S0, {"context": "/src"}, {"context": "src"})
svc_case("service-context-dotdot", "%s.context: `context` segment '..' is refused" % S0, {"context": "a/../b"}, {"context": "a/b"})
svc_case("service-dockerfile-dotdot", "%s.dockerfile: `dockerfile` segment '..' is refused" % S0, {"dockerfile": "../Dockerfile"}, {"dockerfile": "docker/Dockerfile"})
svc_case("service-dockerfile-absolute", "%s.dockerfile: `dockerfile` must be relative" % S0, {"dockerfile": "/Dockerfile"}, {"dockerfile": "Dockerfile"})
svc_case("service-env-trailing-hash", "%s.env.NOTE: a value ending in `#` is refused" % S0, {"env": {"NOTE": "x#"}}, {"env": {"NOTE": "a # b"}})
svc_case("service-env-secret-looking-pass", "%s.env.DB_PASS: `DB_PASS` looks like a secret" % S0, {"env": {"DB_PASS": "x"}}, {"env": {"LOG_LEVEL": "x"}})
svc_case("service-env-secret-looking-dsn", "%s.env.SENTRY_DSN: `SENTRY_DSN` looks like a secret" % S0, {"env": {"SENTRY_DSN": "x"}}, {"env": {"LOG_LEVEL": "x"}})
for field, good in (("context", "src"), ("dockerfile", "Dockerfile")):
    svc_case("service-%s-leading-dot-slash" % field, "%s.%s: `%s` './a' is refused: write the canonical path, no leading `./`" % (S0, field, field), {field: "./a"}, {field: "a"})
    svc_case("service-%s-empty-segment" % field, "%s.%s: `%s` segment '' is refused" % (S0, field, field), {field: "a//b"}, {field: "a/b"})
    svc_case("service-%s-trailing-slash" % field, "%s.%s: `%s` segment '' is refused" % (S0, field, field), {field: "a/"}, {field: "a"})
    svc_case("service-%s-backslash" % field, "%s.%s: `%s` segment 'a\\\\b' is refused" % (S0, field, field), {field: "a\\b"}, {field: "a_b"})
    svc_case("service-%s-leading-dash" % field, "%s.%s: `%s` '-a' is refused: a leading `-` would read as an option" % (S0, field, field), {field: "-a"}, {field: "a-b"})
svc_case("service-dockerfile-dot", "%s.dockerfile: `dockerfile` segment '.' is refused" % S0, {"dockerfile": "."}, {"dockerfile": ".dockerfile"})
svc_case("service-target-leading-dash", "%s.target: '-x' is refused: a build stage name" % S0, {"target": "-x"}, {"target": "x-y"})
svc_case("service-context-heading", "%s.context: `##` is refused" % S0, {"context": "a##b"}, {"context": "a-b"})
svc_case("service-target", "%s.target: '1x' is refused: a build stage name" % S0, {"target": "1x"}, {"target": "runtime"})
svc_case("service-port-zero", "%s.port: must be between 1 and 65535" % S0, {"port": 0}, {"port": 8080})
svc_case("service-port-string", "%s.port: must be an integer" % S0, {"port": "8080"}, {"port": 8080})
svc_case("service-public-string", "%s.public: must be a boolean" % S0, {"public": "yes"}, {"public": True})
svc_case("service-database-int", "%s.database: must be a boolean" % S0, {"database": 1}, {"database": True})
svc_case("service-max-instances", "%s.max_instances: must be between 1 and 5" % S0, {"max_instances": 6}, {"max_instances": 5})
svc_case("service-cpu", "%s.cpu: '0' is refused: cpu is" % S0, {"cpu": "0"}, {"cpu": "1"})
svc_case("service-cpu-fractional", "%s.cpu: '0.5' is refused: cpu is" % S0, {"cpu": "0.5"}, {"cpu": "2"})
svc_case("service-cpu-three", "%s.cpu: '3' is refused: cpu is" % S0, {"cpu": "3"}, {"cpu": "4", "memory": "2Gi"})
svc_case("service-cpu-nine", "%s.cpu: '9' is refused: cpu is" % S0, {"cpu": "9"}, {"cpu": "8", "memory": "4Gi"})
svc_case("service-memory", "%s.memory: '512' is refused: memory is" % S0, {"memory": "512"}, {"memory": "512Mi"})
svc_case("service-memory-gi", "%s.memory: '5Gi' is refused: memory at cpu 1 is 512Mi to 4096Mi" % S0, {"memory": "5Gi"}, {"memory": "4Gi"})
svc_case("service-memory-low", "%s.memory: '256Mi' is refused: memory at cpu 1 is 512Mi to 4096Mi" % S0, {"memory": "256Mi"}, {"memory": "512Mi"})
svc_case("service-memory-cpu4-low", "%s.memory: '1Gi' is refused: memory at cpu 4 is 2048Mi to 16384Mi" % S0, {"cpu": "4", "memory": "1Gi"}, {"cpu": "4", "memory": "2Gi"})
svc_case("service-memory-cpu6-low", "%s.memory: '3Gi' is refused: memory at cpu 6 is 4096Mi to 24576Mi" % S0, {"cpu": "6", "memory": "3Gi"}, {"cpu": "6", "memory": "4Gi"})
svc_case("service-memory-cpu8-high", "%s.memory: '33Gi' is refused: memory at cpu 8 is 4096Mi to 32768Mi" % S0, {"cpu": "8", "memory": "33Gi"}, {"cpu": "8", "memory": "32Gi"})
svc_case("service-cpu8-default-memory", "%s.memory: '512Mi' is refused: memory at cpu 8 is 4096Mi to 32768Mi" % S0, {"cpu": "8"}, {"cpu": "8", "memory": "4Gi"})
svc_case("service-secret-id", "%s.secrets.API_KEY: 'db-pass' is refused: a secret id is" % S0, {"secrets": {"API_KEY": "db-pass"}}, {"secrets": {"API_KEY": "preview-db-pass"}})
svc_case("service-secret-id-case", "%s.secrets.API_KEY: 'preview-Db' is refused: a secret id is" % S0, {"secrets": {"API_KEY": "preview-Db"}}, {"secrets": {"API_KEY": "preview-db"}})
svc_case("service-secret-name", "%s.secrets.PORT: `PORT` is reserved" % S0, {"secrets": {"PORT": "preview-x"}}, {"secrets": {"PORT_X": "preview-x"}})
svc_case("service-env-secret-looking", "%s.env.API_TOKEN: `API_TOKEN` looks like a secret: a literal is public repo data, use `secrets`" % S0,
         {"env": {"API_TOKEN": "x"}}, {"secrets": {"API_TOKEN": "preview-token"}})
svc_case("service-env-reserved", "%s.env.K_SERVICE: `K_SERVICE` is reserved" % S0, {"env": {"K_SERVICE": "x"}}, {"env": {"K_SERVICES": "x"}})
svc_case("service-url-env-reserved", "%s.url_env: `PREVIEW_PR` is reserved" % S0, {"url_env": "PREVIEW_PR"}, {"url_env": "API_URL"})
svc_case("service-self-url-not-list", "%s.self_url_env: must be a list" % S0, {"self_url_env": "APP_URL"}, {"self_url_env": ["APP_URL"]})
svc_case("service-self-url-reserved", "%s.self_url_env[1]: `K_REVISION` is reserved" % S0, {"self_url_env": ["APP_URL", "K_REVISION"]}, {"self_url_env": ["APP_URL", "SITE_URL"]})
svc_case("service-build-arg-unknown-service", "%s.url_build_args.VITE_API_URL: 'ghost' is not a listed service" % S0,
         {"url_build_args": {"VITE_API_URL": "ghost"}}, {"url_build_args": {"VITE_API_URL": "api"}})
svc_case("service-build-arg-key", "%s.url_build_args.1X: '1X' is refused: a build argument is" % S0, {"url_build_args": {"1X": "api"}}, {"url_build_args": {"X1": "api"}})
svc_case("service-build-arg-heading", "%s.url_build_args.X: `##` is refused" % S0, {"url_build_args": {"X": "a##"}}, {"url_build_args": {"X": "api"}})

# env-name uniqueness: a refusal, never a precedence
DUP = "set by both %s and %s: names are unique per service, and no source takes precedence"
pv_add("dup-preview-env-service-env", "%s: env name `LEVEL` is " % S0 + DUP % ("preview.env", S0 + ".env"),
       *[dict(pv(), preview=dict(pv()["preview"], env={"LEVEL": "1"}, services=[pv_service(env=e)])) for e in ({"LEVEL": "2"}, {"OTHER": "2"})])
pv_add("dup-env-secret", "%s: env name `LEVEL` is " % S0 + DUP % (S0 + ".env", S0 + ".secrets"),
       *pv_top("services", [pv_service(env={"LEVEL": "1"}, secrets={"LEVEL": "preview-l"})], [pv_service(env={"LEVEL": "1"}, secrets={"LEVELS": "preview-l"})]))
pv_add("dup-secret-self-url", "%s: env name `APP_URL` is " % S0 + DUP % (S0 + ".secrets", S0 + ".self_url_env"),
       *pv_top("services", [pv_service(secrets={"APP_URL": "preview-u"}, self_url_env=["APP_URL"])], [pv_service(secrets={"APP_URL": "preview-u"}, self_url_env=["SITE_URL"])]))
pv_add("dup-self-url-twice", "%s: env name `APP_URL` is " % S0 + DUP % (S0 + ".self_url_env", S0 + ".self_url_env"),
       *pv_top("services", [pv_service(self_url_env=["APP_URL", "APP_URL"])], [pv_service(self_url_env=["APP_URL", "SITE_URL"])]))
pv_add("dup-database-url", "%s: env name `DATABASE_URL` is " % S0 + DUP % (S0 + ".env", "`database: true`"),
       *pv_top("services", [pv_service(database=True, env={"DATABASE_URL": "x"})], [pv_service(database=False, env={"DATABASE_URL": "x"})]))
c_bad = pv()
c_bad["preview"]["neon"]["direct_url_env"] = "DIRECT_URL"
c_bad["preview"]["services"] = [pv_service(database=True, secrets={"DIRECT_URL": "preview-d"})]
c_good = copy.deepcopy(c_bad)
c_good["preview"]["services"][0]["secrets"] = {"DIRECT": "preview-d"}
pv_add("dup-direct-url", "%s: env name `DIRECT_URL` is set by both %s and `database: true`" % (S0, S0 + ".secrets"), c_bad, c_good)
pv_add("dup-earlier-url-env", "preview.services[1]: env name `API_URL` is " + DUP % ("preview.env", "the `url_env` of `api`"),
       *[dict(pv(), preview=dict(pv()["preview"], env={"API_URL": "x"} if bad else {}, services=[pv_service(url_env="API_URL"), pv_service(name="web")])) for bad in (True, False)])
pv_add("dup-earlier-url-env-service", "preview.services[1]: env name `API_URL` is " + DUP % ("preview.services[1].env", "the `url_env` of `api`"),
       *pv_top("services", [pv_service(url_env="API_URL"), pv_service(name="web", env={"API_URL": "x"})],
               [pv_service(url_env="API_URL"), pv_service(name="web", env={"OTHER": "x"})]))
pv_add("url-env-twice", "preview.services[1].url_env: env name `API_URL` is exported by an earlier service already",
       *pv_top("services", [pv_service(url_env="API_URL"), pv_service(name="web", url_env="API_URL")], [pv_service(url_env="API_URL"), pv_service(name="web", url_env="WEB_URL")]))

# The allowed full config: every field, build arguments naming a later service and the service itself.
def pv_full():
    c = pv()
    c["preview"] = {
        "neon": {"project_id": "app-prod", "base_branch": "preview-base-g1", "database": "app", "role": "app_owner",
                 "database_url_env": "POOLED_URL", "direct_url_env": "DIRECT_URL"},
        "env": {"MAIL_TRANSPORT": "log", "LOG_LEVEL": "debug"},
        "services": [
            {"name": "api", "context": "services/api", "dockerfile": "docker/api.Dockerfile", "target": "runtime",
             "port": 8080, "public": False, "database": True, "env": {"FEATURE_FLAGS": "all"},
             "secrets": {"SESSION_KEY": "preview-session-key"}, "url_env": "API_URL", "self_url_env": ["APP_URL"],
             "url_build_args": {"VITE_WEB_URL": "web"}, "max_instances": 2, "cpu": "1", "memory": "512Mi"},
            {"name": "web", "context": ".", "port": 3000, "public": True, "url_env": "WEB_URL",
             "url_build_args": {"VITE_API_URL": "api", "VITE_SELF_URL": "web"}, "max_instances": 5, "cpu": "2", "memory": "1Gi"}],
        "max_concurrent": 20}
    return c
bad = pv_full()
bad["preview"]["services"][1]["url_build_args"]["VITE_API_URL"] = "ghost"
pv_add("full", "preview.services[1].url_build_args.VITE_API_URL: 'ghost' is not a listed service", bad, pv_full())

# --- action_pins: every refusal beside the nearest config that must keep validating ----
def ap_entry(**kw):
    e = {"org": "neondatabase", "accepted_by": "Joyd", "accepted_on": "2026-10-19",
         "reason": "its IP allow list refuses GitHub-hosted runners"}
    e.update(kw)
    return e
def ap(*entries):
    return dict(base(), action_pins={"accepted_unverifiable": list(entries) if entries else [ap_entry()]})
def ap_add(rule, frag, bad, good):
    add("action-pins-" + rule, frag, bad, good)
AP0 = "action_pins.accepted_unverifiable[0]"
ap_add("not-object", "action_pins: must be an object", dict(base(), action_pins=[]), ap())
ap_add("unknown-key", "action_pins: unknown key `accepted`",
       dict(base(), action_pins={"accepted_unverifiable": [], "accepted": []}), dict(base(), action_pins={"accepted_unverifiable": []}))
ap_add("list-missing", "action_pins: `accepted_unverifiable` is required", dict(base(), action_pins={}), ap())
ap_add("not-list", "action_pins.accepted_unverifiable: must be a list",
       dict(base(), action_pins={"accepted_unverifiable": ap_entry()}), ap())
ap_add("entry-not-object", AP0 + ": must be an object",
       dict(base(), action_pins={"accepted_unverifiable": ["neondatabase"]}), ap())
ap_add("entry-unknown-key", AP0 + ": unknown key `expires`", ap(ap_entry(expires="2027-01-01")), ap())
for key in ("org", "accepted_by", "accepted_on", "reason"):
    e = ap_entry()
    del e[key]
    ap_add(key.replace("_", "-") + "-missing", AP0 + ": `%s` is required" % key, ap(e), ap())
ORG_RULE = "is not a GitHub owner name"
ap_add("org-slash", AP0 + ".org: 'neondatabase/neon' " + ORG_RULE, ap(ap_entry(org="neondatabase/neon")), ap(ap_entry(org="neon-database")))
ap_add("org-leading-dash", AP0 + ".org: '-neon' " + ORG_RULE, ap(ap_entry(org="-neon")), ap(ap_entry(org="n-eon")))
ap_add("org-too-long", AP0 + ".org: '%s' %s" % ("a" * 40, ORG_RULE), ap(ap_entry(org="a" * 40)), ap(ap_entry(org="a" * 39)))
ap_add("org-empty", AP0 + ".org: '' " + ORG_RULE, ap(ap_entry(org="")), ap(ap_entry(org="n")))
ap_add("org-not-string", AP0 + ".org: must be a string", ap(ap_entry(org=1)), ap(ap_entry(org="1")))
ap_add("org-duplicate-case", "action_pins.accepted_unverifiable[1].org: 'NeonDatabase' is listed already, as 'neondatabase' (orgs compare case-insensitively)",
       ap(ap_entry(), ap_entry(org="NeonDatabase")), ap(ap_entry(), ap_entry(org="neondatabase-labs")))
ap_add("accepted-by-empty", AP0 + ".accepted_by: must not be empty", ap(ap_entry(accepted_by="")), ap(ap_entry(accepted_by="J")))
ap_add("accepted-by-blank", AP0 + ".accepted_by: must not be blank", ap(ap_entry(accepted_by="  ")), ap(ap_entry(accepted_by=" J ")))
ap_add("accepted-by-tab", AP0 + ".accepted_by: control character U+0009 is refused", ap(ap_entry(accepted_by="Jo\tyd")), ap(ap_entry(accepted_by="Jo yd")))
ap_add("reason-empty", AP0 + ".reason: must not be empty", ap(ap_entry(reason="")), ap(ap_entry(reason="IP allow list")))
ap_add("reason-not-string", AP0 + ".reason: must be a string", ap(ap_entry(reason=["IP"])), ap(ap_entry(reason="IP")))
DATE_RULE = "is not a date written YYYY-MM-DD"
ap_add("date-shape", AP0 + ".accepted_on: '19/10/2026' " + DATE_RULE, ap(ap_entry(accepted_on="19/10/2026")), ap(ap_entry(accepted_on="2026-10-19")))
ap_add("date-unpadded", AP0 + ".accepted_on: '2026-1-9' " + DATE_RULE, ap(ap_entry(accepted_on="2026-1-9")), ap(ap_entry(accepted_on="2026-01-09")))
ap_add("date-not-real", AP0 + ".accepted_on: '2026-02-30' " + DATE_RULE, ap(ap_entry(accepted_on="2026-02-30")), ap(ap_entry(accepted_on="2028-02-29")))
ap_add("date-time", AP0 + ".accepted_on: '2026-10-19T10:00' " + DATE_RULE, ap(ap_entry(accepted_on="2026-10-19T10:00")), ap(ap_entry(accepted_on="2026-10-19")))
ap_add("date-not-string", AP0 + ".accepted_on: must be a string", ap(ap_entry(accepted_on=20261019)), ap(ap_entry(accepted_on="2026-10-19")))
ap_add("list-null", "action_pins.accepted_unverifiable: must be a list",
       dict(base(), action_pins={"accepted_unverifiable": None}), dict(base(), action_pins={"accepted_unverifiable": []}))

# --- docs_check: every refusal beside the nearest config that must keep validating ----
def dc(**kw):
    block = {"root_max": 131072, "outside_max": 98304, "reason": "a long § Project, split pending",
             "accepted_by": "Joyd", "accepted_on": "2026-10-26"}
    for key, value in kw.items():
        if value is None:
            del block[key]
        else:
            block[key] = value
    return dict(base(), docs_check=block)
def dc_add(rule, frag, bad, good):
    add("docs-check-" + rule, frag, bad, good)
DC_RANGE = "a derogation raises docs-check's default of"
dc_add("not-object", "docs_check: must be an object", dict(base(), docs_check=[]), dc())
dc_add("null", "docs_check: must be an object", dict(base(), docs_check=None), dc())
dc_add("empty", "docs_check: `root_max` is required", dict(base(), docs_check={}), dc())
dc_add("unknown-key", "docs_check: unknown key `block_max`", dc(block_max=48000), dc())
for key in ("root_max", "outside_max", "reason", "accepted_by", "accepted_on"):
    dc_add(key.replace("_", "-") + "-missing", "docs_check: `%s` is required" % key, dc(**{key: None}), dc())
dc_add("root-zero", "docs_check.root_max: 0 is outside 32768..1048576: " + DC_RANGE, dc(root_max=0), dc(root_max=98304))
dc_add("root-negative", "docs_check.root_max: -1 is outside 32768..1048576", dc(root_max=-1), dc(root_max=1048576))
dc_add("root-lowers", "docs_check.root_max: 32767 is outside 32768..1048576", dc(root_max=32767, outside_max=10768),
       dc(root_max=32768, outside_max=10768))
dc_add("root-huge", "docs_check.root_max: 1048577 is outside 32768..1048576", dc(root_max=1048577), dc(root_max=1048576))
dc_add("root-float", "docs_check.root_max: must be an integer", dc(root_max=131072.0), dc(root_max=131072))
dc_add("root-bool", "docs_check.root_max: must be an integer", dc(root_max=True), dc(root_max=131072))
dc_add("root-string", "docs_check.root_max: must be an integer", dc(root_max="131072"), dc(root_max=131072))
# 10768 is ROOT_MAX - BLOCK_MAX, the outside budget (render_docs.py's DEFAULT_OUTSIDE_MAX).
dc_add("outside-lowers", "docs_check.outside_max: 10767 is outside 10768..1048576", dc(outside_max=10767), dc(outside_max=10768))
dc_add("outside-old-default", "docs_check.outside_max: 8000 is outside 10768..1048576", dc(outside_max=8000), dc(outside_max=10769))
dc_add("outside-negative", "docs_check.outside_max: -10768 is outside 10768..1048576", dc(outside_max=-10768), dc(outside_max=10769))
dc_add("outside-bool", "docs_check.outside_max: must be an integer", dc(outside_max=False), dc(outside_max=10768))
dc_add("outside-over-root", "docs_check.outside_max: 131073 is over `root_max` 131072",
       dc(outside_max=131073), dc(outside_max=131072))
dc_add("reason-empty", "docs_check.reason: must not be empty", dc(reason=""), dc(reason="x"))
dc_add("reason-blank", "docs_check.reason: must not be blank", dc(reason="   "), dc(reason=" x "))
dc_add("reason-tab", "docs_check.reason: control character U+0009 is refused", dc(reason="long\tproject"), dc(reason="long project"))
dc_add("reason-newline", "docs_check.reason: control character U+000A is refused", dc(reason="long\nproject"), dc(reason="long project"))
dc_add("reason-too-long", "docs_check.reason: is 301 characters, over the 300 allowed", dc(reason="r" * 301), dc(reason="r" * 300))
dc_add("reason-not-string", "docs_check.reason: must be a string", dc(reason=["x"]), dc(reason="x"))
dc_add("accepted-by-empty", "docs_check.accepted_by: must not be empty", dc(accepted_by=""), dc(accepted_by="J"))
dc_add("accepted-by-escape", "docs_check.accepted_by: control character U+001B is refused", dc(accepted_by="Jo\x1byd"), dc(accepted_by="Joyd"))
dc_add("accepted-by-too-long", "docs_check.accepted_by: is 101 characters, over the 100 allowed",
       dc(accepted_by="a" * 101), dc(accepted_by="a" * 100))
DC_CF = "is a format character (bidi control or zero-width), refused in signed text"
dc_add("reason-zero-width", "docs_check.reason: U+200B " + DC_CF, dc(reason="long\u200bproject"), dc(reason="long projeté"))
dc_add("reason-bidi-override", "docs_check.reason: U+202E " + DC_CF, dc(reason="long \u202eproject"), dc(reason="éé"))
dc_add("reason-bidi-isolate", "docs_check.reason: U+2066 " + DC_CF, dc(reason="\u2066long\u2069"), dc(reason="long"))
dc_add("reason-soft-hyphen", "docs_check.reason: U+00AD " + DC_CF, dc(reason="pro\u00adject"), dc(reason="pro-ject"))
dc_add("accepted-by-rlm", "docs_check.accepted_by: U+200F " + DC_CF, dc(accepted_by="Jo\u200fyd"), dc(accepted_by="Joé"))
dc_add("accepted-by-word-joiner", "docs_check.accepted_by: U+2060 " + DC_CF, dc(accepted_by="Jo\u2060yd"), dc(accepted_by="Jo yd"))
DC_DATE = "is not a date written YYYY-MM-DD"
dc_add("date-not-real", "docs_check.accepted_on: '2026-02-30' " + DC_DATE, dc(accepted_on="2026-02-30"), dc(accepted_on="2028-02-29"))
dc_add("date-shape", "docs_check.accepted_on: '26/10/2026' " + DC_DATE, dc(accepted_on="26/10/2026"), dc(accepted_on="2026-10-26"))
dc_add("date-not-string", "docs_check.accepted_on: must be a string", dc(accepted_on=20261026), dc(accepted_on="2026-10-26"))

# --- features: every refusal beside the nearest config that must keep validating ----
# The slugs, their order, revs and requires come from the real catalogue, read beside this file.
CATALOGUE = json.load(open(os.path.join(HERE, "..", "catalogue.json"), encoding="utf-8"))["modules"]
def ft(**changes):
    block = {slug: {"on": True, "rev": m["rev"]} for slug, m in CATALOGUE.items()}
    for slug, entry in changes.items():
        if entry is None:
            del block[slug]
        else:
            block[slug] = entry
    return dict(base(), features=block)
def ft_add(rule, frag, bad, good):
    add("features-" + rule, frag, bad, good)
FIRST = next(iter(CATALOGUE))
REV = CATALOGUE[FIRST]["rev"]
ft_add("not-object", "features: must be an object of modules, or absent", dict(base(), features=[]), ft())
ft_add("unknown-slug", "features.delta: unknown module `delta`: not in the catalogue", ft(delta={"on": True, "rev": 1}), ft())
ft_add("core", "features.core: `core` is never a choice: it is always on", ft(core={"on": True, "rev": 1}), ft())
PARTIAL = {FIRST: {"on": True, "rev": REV}}
ft_add("partial", "features.delta: unknown module `delta`: not in the catalogue",
       dict(base(), features=dict(PARTIAL, delta={"on": True, "rev": 1})), dict(base(), features=PARTIAL))
DEP_SLUG, DEP = next((s, m["requires"][0]) for s, m in CATALOGUE.items() if m["requires"])
def needing(dep):
    found = {dep}
    while True:
        more = {s for s, m in CATALOGUE.items() if set(m["requires"]) & found} - found
        if not more:
            return found
        found |= more
ft_add("missing-dependency",
       "features.%s: `%s` requires `%s`, which is off" % (DEP_SLUG, DEP_SLUG, DEP),
       ft(**{DEP: {"on": False, "rev": CATALOGUE[DEP]["rev"]}}),
       ft(**{s: {"on": False, "rev": CATALOGUE[s]["rev"]} for s in needing(DEP)}))
ft_add("rev-ahead", "features.%s.rev: rev %d is ahead of the catalogue's %d" % (FIRST, REV + 1, REV),
       ft(**{FIRST: {"on": True, "rev": REV + 1}}), ft(**{FIRST: {"on": True, "rev": REV}}))
ft_add("entry-not-object", "features.%s: must be an object" % FIRST, ft(**{FIRST: True}), ft())
ft_add("entry-unknown-key", "features.%s: unknown key `default`" % FIRST,
       ft(**{FIRST: {"on": True, "rev": REV, "default": True}}), ft())
ft_add("on-missing", "features.%s: `on` is required" % FIRST, ft(**{FIRST: {"rev": REV}}), ft())
ft_add("on-not-bool", "features.%s.on: must be true or false" % FIRST, ft(**{FIRST: {"on": "yes", "rev": REV}}), ft())
ft_add("rev-missing", "features.%s: `rev` is required" % FIRST, ft(**{FIRST: {"on": True}}), ft())
ft_add("rev-zero", "features.%s.rev: must be an integer of at least 1" % FIRST, ft(**{FIRST: {"on": True, "rev": 0}}), ft())
ft_add("rev-bool", "features.%s.rev: must be an integer of at least 1" % FIRST, ft(**{FIRST: {"on": True, "rev": True}}), ft())
ft_add("rev-string", "features.%s.rev: must be an integer of at least 1" % FIRST, ft(**{FIRST: {"on": True, "rev": "1"}}), ft())

# --- gate: the two opt-in switches, every refusal beside the nearest config that must keep rendering ----
def gt(**switches):
    return dict(base(), gate=switches)
def gt_add(rule, frag, bad, good):
    add("gate-" + rule, frag, bad, good)
gt_add("not-object", "gate: must be an object", dict(base(), gate=[]), gt())
gt_add("null", "gate: must be an object", dict(base(), gate=None), gt(skip_draft_gate=False))
gt_add("unknown-key", "gate: unknown key `cancel_in_progress`", gt(cancel_in_progress=True), gt(cancel_superseded_pr_runs=True))
gt_add("cancel-not-bool", "gate.cancel_superseded_pr_runs: must be `true` or `false`",
       gt(cancel_superseded_pr_runs="true"), gt(cancel_superseded_pr_runs=False))
gt_add("cancel-null", "gate.cancel_superseded_pr_runs: must be `true` or `false`",
       gt(cancel_superseded_pr_runs=None), gt())
gt_add("draft-not-bool", "gate.skip_draft_gate: must be `true` or `false`",
       gt(skip_draft_gate=1), gt(skip_draft_gate=True))
gt_add("draft-object", "gate.skip_draft_gate: must be `true` or `false`",
       gt(skip_draft_gate={"on": True}), gt(skip_draft_gate=True, cancel_superseded_pr_runs=True))
# skip_paths: a list of anchored globs, none naming a path that always runs the gate (render_gate.py).
SP = "gate.skip_paths"
SP0 = SP + "[0]"
DOCS = ["docs/**"]
gt_add("skip-paths-not-list", SP + ": must be a list", gt(skip_paths="docs/**"), gt(skip_paths=DOCS))
gt_add("skip-paths-null", SP + ": must be a list", gt(skip_paths=None), gt(skip_paths=[]))
gt_add("skip-paths-not-string", SP0 + ": must be a string", gt(skip_paths=[1]), gt(skip_paths=["1"]))
gt_add("skip-paths-empty-string", SP0 + ": must not be empty", gt(skip_paths=[""]), gt(skip_paths=["CHANGELOG.md"]))
gt_add("skip-paths-too-long", SP0 + ": is longer than 128 characters", gt(skip_paths=["docs/" + "a" * 124]),
       gt(skip_paths=["docs/" + "a" * 123]))
gt_add("skip-paths-too-many", SP + ": holds 33 globs, more than the 32", gt(skip_paths=["d%d/**" % i for i in range(33)]),
       gt(skip_paths=["d%d/**" % i for i in range(32)]))
gt_add("skip-paths-duplicate", "gate.skip_paths[1]: `docs/**` is already listed at gate.skip_paths[0]",
       gt(skip_paths=["docs/**", "docs/**"]), gt(skip_paths=["docs/**", "docs/*"]))
gt_add("skip-paths-negation", SP0 + ": `!` is refused", gt(skip_paths=["!docs/**"]), gt(skip_paths=DOCS))
gt_add("skip-paths-backslash", SP0 + ": `\\` is refused", gt(skip_paths=["docs\\*.md"]), gt(skip_paths=["docs/*.md"]))
gt_add("skip-paths-question", SP0 + ": `?` is refused", gt(skip_paths=["docs/?.md"]), gt(skip_paths=["docs/*.md"]))
gt_add("skip-paths-class", SP0 + ": `[` is refused", gt(skip_paths=["docs/[ab].md"]), gt(skip_paths=["docs/a.md", "docs/b.md"]))
gt_add("skip-paths-brace", SP0 + ": `{` is refused", gt(skip_paths=["docs/*.{md,txt}"]), gt(skip_paths=["docs/*.md", "docs/*.txt"]))
gt_add("skip-paths-space", SP0 + ": `' '` is refused", gt(skip_paths=["docs/my notes.md"]), gt(skip_paths=["docs/my-notes.md"]))
gt_add("skip-paths-absolute", SP0 + ": is absolute", gt(skip_paths=["/docs/**"]), gt(skip_paths=DOCS))
gt_add("skip-paths-trailing-slash", SP0 + ": holds an empty segment", gt(skip_paths=["docs/"]), gt(skip_paths=DOCS))
gt_add("skip-paths-double-slash", SP0 + ": holds an empty segment", gt(skip_paths=["docs//a.md"]), gt(skip_paths=["docs/a.md"]))
gt_add("skip-paths-dotdot", SP0 + ": holds a `.` or `..` segment", gt(skip_paths=["docs/../Makefile"]), gt(skip_paths=["docs/..a.md"]))
gt_add("skip-paths-dot", SP0 + ": holds a `.` or `..` segment", gt(skip_paths=["./docs/**"]), gt(skip_paths=[".docs/**"]))
gt_add("skip-paths-partial-double-star", SP0 + ": `**` stands alone", gt(skip_paths=["docs/a**"]), gt(skip_paths=["docs/a*"]))
gt_add("skip-paths-repeated-double-star", SP0 + ": repeats `**`", gt(skip_paths=["docs/**/**/a.md"]), gt(skip_paths=["docs/**/a.md"]))
UNANCHORED = SP0 + ": must open with a literal directory or file name"
gt_add("skip-paths-unanchored-star", UNANCHORED, gt(skip_paths=["*.md"]), gt(skip_paths=["README.md"]))
gt_add("skip-paths-unanchored-double-star", UNANCHORED, gt(skip_paths=["**/*.md"]), gt(skip_paths=["docs/**/*.md"]))
gt_add("skip-paths-unanchored-prefix", UNANCHORED, gt(skip_paths=["doc*/**"]), gt(skip_paths=["docs/**"]))
PROTECTED = SP0 + ": names `%s`, a path that always runs the gate"
gt_add("skip-paths-github", PROTECTED % ".github", gt(skip_paths=[".github/**"]), gt(skip_paths=[".gitlab/**"]))
gt_add("skip-paths-github-case", PROTECTED % ".GitHub", gt(skip_paths=[".GitHub/workflows/*.yml"]), gt(skip_paths=["github-pages/**"]))
gt_add("skip-paths-skeleton", PROTECTED % ".skeleton", gt(skip_paths=[".skeleton/project.json"]), gt(skip_paths=["skeleton-notes/**"]))
gt_add("skip-paths-maestro", PROTECTED % ".maestro.yml", gt(skip_paths=[".maestro.yml"]), gt(skip_paths=[".maestro-notes.md"]))
gt_add("skip-paths-makefile", PROTECTED % "Makefile", gt(skip_paths=["Makefile"]), gt(skip_paths=["Makefile.md"]))
gt_add("skip-paths-gnumakefile", PROTECTED % "GNUmakefile", gt(skip_paths=["GNUmakefile"]), gt(skip_paths=["GNUmakefile-notes/**"]))
gt_add("skip-paths-mk-root", PROTECTED % "skeleton.mk", gt(skip_paths=["skeleton.mk"]), gt(skip_paths=["skeleton.md"]))
gt_add("skip-paths-nested-makefile", PROTECTED % "makefile", gt(skip_paths=["web/makefile"]), gt(skip_paths=["web/**"]))
gt_add("skip-paths-nested-mk", PROTECTED % "*.mk", gt(skip_paths=["docs/*.mk"]), gt(skip_paths=["docs/*.md"]))
gt_add("skip-paths-mk-dir", PROTECTED % "rules.MK", gt(skip_paths=["rules.MK/**"]), gt(skip_paths=["rules.mkd/**"]))
# cache: restore-only toolchain caches, a closed key grammar and a closed list of home cache directories (render_cache.py).
CA = "gate.cache"
CA0 = CA + "[0]"
GO_CACHE = {"name": "go", "paths": ["~/go/pkg/mod", "~/.cache/go-build"], "key": "go-{os}-{hash:**/go.sum}"}
def gc(*entries, **top):
    c = gt(cache=list(entries))
    c.update(top)
    return c
def ce(**kw):
    e = dict(GO_CACHE)
    e.update(kw)
    return e
def ce_without(key):
    return {k: v for k, v in GO_CACHE.items() if k != key}
NPM = ce(name="npm", paths=["~/.npm"], key="npm-{os}")
PIP = ce(name="pip", paths=["~/.cache/pip"], key="pip-{os}")
UV = ce(name="uv", paths=["~/.cache/uv"], key="uv-{os}")
CACHE_DIR_RULE = "is not a cache directory the gate may restore"
TOKEN_RULE = "is not a key token: {os}, {shard} or {hash:<glob>}"
gt_add("cache-not-list", CA + ": must be a list", gt(cache=GO_CACHE), gc(GO_CACHE))
gt_add("cache-null", CA + ": must be a list", gt(cache=None), gt(cache=[]))
gt_add("cache-entry-not-object", CA0 + ": must be an object", gc("go"), gc(GO_CACHE))
gt_add("cache-entry-unknown-key", CA0 + ": unknown key `restore_keys`", gc(ce(restore_keys=["go-"])), gc(GO_CACHE))
gt_add("cache-entry-empty", CA0 + ": `name` is required", gc({}), gc(GO_CACHE))
for missing in ("name", "paths", "key"):
    gt_add("cache-%s-missing" % missing, CA0 + ": `%s` is required" % missing, gc(ce_without(missing)), gc(GO_CACHE))
gt_add("cache-too-many", CA + ": holds 5 entries, more than the 4 a gate may restore (MAX_CACHE_ENTRIES)",
       gc(GO_CACHE, NPM, PIP, UV, ce(name="cargo", paths=["~/.cargo/registry"], key="cargo-{os}")), gc(GO_CACHE, NPM, PIP, UV))
gt_add("cache-name-not-string", CA0 + ".name: must be a string", gc(ce(name=1)), gc(ce(name="go1")))
gt_add("cache-name-uppercase", CA0 + ".name: 'Go' must match [a-z0-9][a-z0-9-]{0,29}", gc(ce(name="Go")), gc(ce(name="go-1")))
gt_add("cache-name-duplicate", "gate.cache[1].name: `go` is already the name of gate.cache[0]",
       gc(GO_CACHE, ce(name="go", paths=["~/.npm"], key="npm-{os}")), gc(GO_CACHE, NPM))
gt_add("cache-paths-not-list", CA0 + ".paths: must be a list", gc(ce(paths="~/go/pkg/mod")), gc(ce(paths=["~/go/pkg/mod"])))
gt_add("cache-paths-empty", CA0 + ".paths: must hold at least one path", gc(ce(paths=[])), gc(ce(paths=["~/go/pkg/mod"])))
gt_add("cache-path-not-string", CA0 + ".paths[0]: must be a string", gc(ce(paths=[1])), gc(ce(paths=["~/.npm"])))
for rule, bad, near in (("workspace", "node_modules", "~/.npm"), ("dot", ".", "~/.cache/pip"), ("dotdot", "~/../etc", "~/.cache/uv"),
                        ("absolute", "/home/runner/.npm", "~/.npm"), ("glob", "~/.cache/*", "~/.cache/go-build"),
                        ("cargo-bin", "~/.cargo/bin", "~/.cargo/registry"), ("go-bin", "~/go/bin", "~/go/pkg/mod"),
                        ("trailing-slash", "~/.npm/", "~/.npm"), ("home", "~", "~/.m2/repository"),
                        ("workspace-var", "$GITHUB_WORKSPACE/.cache", "~/.gradle/caches")):
    gt_add("cache-path-" + rule, CA0 + ".paths[0]: `%s` %s" % (bad, CACHE_DIR_RULE), gc(ce(paths=[bad])), gc(ce(paths=[near])))
gt_add("cache-path-duplicate", CA0 + ".paths[1]: `~/.npm` is already listed at gate.cache[0].paths[0]",
       gc(ce(paths=["~/.npm", "~/.npm"])), gc(ce(paths=["~/.npm", "~/.cache/yarn"])))
gt_add("cache-path-in-two-entries", "gate.cache[1].paths[0]: `~/go/pkg/mod` is already listed at gate.cache[0].paths[0]",
       gc(GO_CACHE, ce(name="mod", paths=["~/go/pkg/mod"], key="mod-{os}")), gc(ce(paths=["~/.cache/go-build"]), ce(name="mod", paths=["~/go/pkg/mod"], key="mod-{os}")))
gt_add("cache-key-not-string", CA0 + ".key: must be a string", gc(ce(key=["go"])), gc(ce(key="go")))
gt_add("cache-key-empty", CA0 + ".key: must not be empty", gc(ce(key="")), gc(ce(key="g")))
gt_add("cache-key-expression", CA0 + ".key: `${{` is refused", gc(ce(key="go-${{ github.head_ref }}")), gc(ce(key="go-{os}")))
gt_add("cache-key-dollar", CA0 + ".key: `$` is refused", gc(ce(key="go-$HOME")), gc(ce(key="go-HOME")))
gt_add("cache-key-unknown-token", CA0 + ".key: `{date}` " + TOKEN_RULE, gc(ce(key="go-{date}")), gc(ce(key="go-{os}")))
gt_add("cache-key-head-ref-token", CA0 + ".key: `{github.head_ref}` " + TOKEN_RULE, gc(ce(key="go-{github.head_ref}")), gc(ce(key="go-{os}")))
gt_add("cache-key-token-case", CA0 + ".key: `{OS}` " + TOKEN_RULE, gc(ce(key="go-{OS}")), gc(ce(key="go-OS-{os}")))
gt_add("cache-key-shard-without-shards", CA0 + ".key: `{shard}` needs `shards`", gc(ce(key="go-{shard}")),
       dict(gc(ce(key="go-{shard}")), shards=[shard("a", "lint"), shard("b", "types")]))
gt_add("cache-key-space", CA0 + ".key: `' '` is refused", gc(ce(key="go {os}")), gc(ce(key="go-{os}")))
gt_add("cache-key-quote", CA0 + ".key: `'` is refused", gc(ce(key="go-'x'")), gc(ce(key="go-x")))
gt_add("cache-key-close-brace", CA0 + ".key: `}` is refused", gc(ce(key="go-}")), gc(ce(key="go-{os}")))
gt_add("cache-key-unclosed", CA0 + ".key: an unclosed `{`", gc(ce(key="go-{os")), gc(ce(key="go-{os}")))
gt_add("cache-key-opens-with-token", CA0 + ".key: must open with a letter or digit", gc(ce(key="{os}-go")), gc(ce(key="go-{os}")))
gt_add("cache-key-opens-with-dot", CA0 + ".key: must open with a letter or digit", gc(ce(key=".go")), gc(ce(key="go.")))
gt_add("cache-key-too-long", CA0 + ".key: is longer than 128 characters", gc(ce(key="g" * 129)), gc(ce(key="g" * 128)))
# The worst-case expansion, not the source, is what actions/cache bounds (512): {shard} at the longest shard
# name (30), the run-id suffix at 21. One literal and 18 {shard} are 127 characters of source and 562 at run time.
SHARDED = dict(shards=[shard("a", "lint"), shard("b", "types")])
EXPANDED = "expands to at most %d characters at run time, more than the 512 actions/cache accepts"
gt_add("cache-key-expands-too-long", CA0 + ".key: " + EXPANDED % 562,
       dict(gc(ce(key="x" + "{shard}" * 18)), **SHARDED), dict(gc(ce(key="x" + "{shard}" * 16)), **SHARDED))
gt_add("cache-key-expands-one-over", CA0 + ".key: " + EXPANDED % 513,
       dict(gc(ce(key="x" * 12 + "{shard}" * 16)), **SHARDED), dict(gc(ce(key="x" * 11 + "{shard}" * 16)), **SHARDED))
gt_add("cache-key-too-many-hashes", CA0 + ".key: holds 5 {hash:<glob>} tokens, more than the 4",
       gc(ce(key="go" + "-{hash:a%d}" % 0 + "".join("-{hash:a%d}" % i for i in range(1, 5)))),
       gc(ce(key="go" + "".join("-{hash:a%d}" % i for i in range(4)))))
gt_add("cache-key-duplicate", "gate.cache[1].key: `go-{os}` is already the key of gate.cache[0]",
       gc(ce(key="go-{os}"), ce(name="npm", paths=["~/.npm"], key="go-{os}")), gc(ce(key="go-{os}"), ce(name="npm", paths=["~/.npm"], key="npm-{os}")))
for rule, glob, why, near in (("hash-empty", "", "holds an empty glob", "go.sum"),
                              ("hash-quote", "go'.sum", "`'` is refused", "go.sum"),
                              ("hash-backslash", "go\\x.sum", "`\\` is refused", "go/x.sum"),
                              ("hash-brace", "go{.sum", "`{` is refused", "go.sum"),
                              ("hash-absolute", "/etc/passwd", "is absolute", "etc/passwd"),
                              ("hash-dotdot", "../go.sum", "holds a `.` or `..` segment", "a..b/go.sum"),
                              ("hash-dot", "./go.sum", "holds a `.` or `..` segment", ".go/go.sum"),
                              ("hash-empty-segment", "api//go.sum", "holds an empty segment", "api/go.sum"),
                              ("hash-partial-double-star", "a**/go.sum", "`**` stands alone", "a*/go.sum"),
                              ("hash-too-long", "a" * 65, "is longer than 64 characters", "a" * 64)):
    gt_add("cache-key-" + rule, CA0 + ".key: the glob of `{hash:%s}` %s" % (glob, why),
           gc(ce(key="go-{hash:%s}" % glob)), gc(ce(key="go-{hash:%s}" % near)))

# --- gate: the proof switches (render_proof.py), every refusal beside the nearest config that must keep rendering ----
BOOL_RULE = ": must be `true` or `false`"
for rule, key, bad, near in (("tested-tree-not-bool", "skip_tested_tree", "true", True),
                             ("make-all-job-not-bool", "skip_make_all_job", 1, False),
                             ("flake-job-not-bool", "skip_flake_check_job", None, True),
                             ("attested-not-bool", "skip_when_attested", "yes", False),
                             ("route-not-bool", "route_harness", 0, True)):
    gt_add(rule, "gate." + key + BOOL_RULE, gt(**{key: bad}), gt(**{key: near}))
CB = "gate.skip_when_checked_by"
APP = {"app_id": 5161763, "check": "maestro/gate"}
def cb(**kw):
    return gt(skip_when_checked_by=dict(APP, **kw))
APP_ID_RULE = CB + ".app_id: must be an integer from 1 to 2147483647"
gt_add("checked-by-not-object", CB + ": must be an object", gt(skip_when_checked_by=["maestro/gate"]), gt(skip_when_checked_by=APP))
gt_add("checked-by-null", CB + ": must be an object", gt(skip_when_checked_by=None), gt())
gt_add("checked-by-unknown-key", CB + ": unknown key `name`", cb(name="maestro"), cb())
gt_add("checked-by-app-missing", CB + ": `app_id` is required", gt(skip_when_checked_by={"check": "maestro/gate"}), cb())
gt_add("checked-by-check-missing", CB + ": `check` is required", gt(skip_when_checked_by={"app_id": 5161763}), cb())
gt_add("checked-by-app-bool", APP_ID_RULE, cb(app_id=True), cb(app_id=1))
gt_add("checked-by-app-zero", APP_ID_RULE, cb(app_id=0), cb(app_id=1))
gt_add("checked-by-app-too-big", APP_ID_RULE, cb(app_id=2 ** 31), cb(app_id=2 ** 31 - 1))
gt_add("checked-by-app-string", APP_ID_RULE, cb(app_id="5161763"), cb(app_id=5161763))
gt_add("checked-by-app-float", APP_ID_RULE, cb(app_id=5161763.0), cb(app_id=5161763))
gt_add("checked-by-check-not-string", CB + ".check: must be a string", cb(check=7), cb(check="7"))
gt_add("checked-by-check-empty", CB + ".check: must not be empty", cb(check=""), cb(check="m"))
gt_add("checked-by-check-too-long", CB + ".check: is longer than 100 characters", cb(check="c" * 101), cb(check="c" * 100))
gt_add("checked-by-check-expression", CB + ".check: `${{` is refused", cb(check="${{ github.sha }}"), cb(check="gate (sha)"))
gt_add("checked-by-check-trailing-space", CB + ".check: ends with a space", cb(check="maestro/gate "), cb(check="maestro gate"))
gt_add("checked-by-check-leading-space", CB + ".check: must open with a letter or digit", cb(check=" maestro/gate"), cb(check="0maestro/gate"))
gt_add("checked-by-check-colon", CB + ".check: `:` is refused", cb(check="maestro:gate"), cb(check="maestro.gate"))
gt_add("checked-by-check-newline", CB + ".check: control character U+000A is refused", cb(check="maestro\ngate"), cb(check="maestro gate"))
gt_add("attested-without-draft", "gate.skip_when_attested: needs `skip_draft_gate`",
       gt(skip_when_attested=True), gt(skip_when_attested=True, skip_draft_gate=True))
NO_MAKE_ALL = "gate.skip_make_all_job: refused beside "
gt_add("make-all-job-with-shards", NO_MAKE_ALL + "`shards`",
       dict(gt(skip_make_all_job=True), shards=[shard("a", "lint")]), dict(gt(skip_make_all_job=False), shards=[shard("a", "lint")]))
gt_add("make-all-job-with-skip-paths", NO_MAKE_ALL + "`gate.skip_paths`",
       gt(skip_make_all_job=True, skip_paths=DOCS), gt(skip_make_all_job=True, skip_paths=[]))
gt_add("make-all-job-with-cache", NO_MAKE_ALL + "`gate.cache`",
       gt(skip_make_all_job=True, cache=[GO_CACHE]), gt(skip_make_all_job=True, cache=[]))
HI = "gate.harness_inputs"
HI0 = HI + "[0]"
def hi(globs, **kw):
    return gt(harness_inputs=globs, **dict({"route_harness": True}, **kw))
gt_add("harness-inputs-not-list", HI + ": must be a list", hi("infra/**"), hi(["infra/**"]))
gt_add("harness-inputs-no-reader", HI + ": nothing reads it", gt(harness_inputs=["infra/**"]),
       gt(harness_inputs=["infra/**"], skip_when_checked_by=APP))
gt_add("harness-inputs-no-reader-attested", HI + ": nothing reads it", gt(harness_inputs=["infra/**"], skip_draft_gate=True),
       gt(harness_inputs=["infra/**"], skip_draft_gate=True, skip_when_attested=True))
gt_add("harness-inputs-unanchored", HI0 + ": must open with a literal directory or file name", hi(["**/*.sql"]), hi(["db/**/*.sql"]))
gt_add("harness-inputs-bad-char", HI0 + ": `{` is refused", hi(["db/*.{sql,sh}"]), hi(["db/*.sql", "db/*.sh"]))
# A path that always runs the gate is already a harness input: harness_inputs accepts it, where skip_paths refuses it.
gt_add("harness-inputs-protected-is-allowed", HI0 + ": holds a `.` or `..` segment", hi(["../.github/**"]), hi([".github/**", "Makefile"]))
gt_add("harness-inputs-duplicate", HI + "[1]: `infra/**` is already listed at " + HI0, hi(["infra/**", "infra/**"]), hi(["infra/**", "infra/*"]))
gt_add("harness-inputs-too-many", HI + ": holds 33 globs, more than the 32", hi(["d%d/**" % i for i in range(33)]),
       hi(["d%d/**" % i for i in range(32)]))

SR = "gate.small_runs_on"
SR_REFUSED = SR + ": `%s` is not an allowed label (ubuntu-slim)"
for rule, label in (("latest", "ubuntu-latest"), ("pinned", "ubuntu-24.04"), ("case", "Ubuntu-Slim"), ("empty", ""),
                    ("unknown", "ubuntu-slim-2")):
    gt_add("small-runs-on-" + rule, SR_REFUSED % label, gt(small_runs_on=label), gt(small_runs_on="ubuntu-slim"))
gt_add("small-runs-on-number", SR + ": must be a string", gt(small_runs_on=1), gt(small_runs_on="ubuntu-slim"))
gt_add("small-runs-on-list", SR + ": must be a string", gt(small_runs_on=["ubuntu-slim"]), gt(small_runs_on="ubuntu-slim"))

TO = "gate.timeouts"
TO_RULE = ": must be an integer number of minutes from 1 to 360"
gt_add("timeouts-not-object", TO + ": must be an object", gt(timeouts=["harness"]), gt(timeouts={}))
gt_add("timeouts-null", TO + ": must be an object", gt(timeouts=None), gt(timeouts={}))
gt_add("timeouts-unknown-key", TO + ": unknown key `flake_check`", gt(timeouts={"flake_check": 5}), gt(timeouts={"harness": 5}))
gt_add("timeouts-zero", TO + ".harness" + TO_RULE, gt(timeouts={"harness": 0}), gt(timeouts={"harness": 1}))
gt_add("timeouts-too-big", TO + ".make_all" + TO_RULE, gt(timeouts={"make_all": 361}), gt(timeouts={"make_all": 360}))
gt_add("timeouts-negative", TO + ".action_pins" + TO_RULE, gt(timeouts={"action_pins": -1}), gt(timeouts={"action_pins": 1}))
gt_add("timeouts-float", TO + ".harness" + TO_RULE, gt(timeouts={"harness": 30.0}), gt(timeouts={"harness": 30}))
gt_add("timeouts-bool", TO + ".make_all" + TO_RULE, gt(timeouts={"make_all": True}), gt(timeouts={"make_all": 1}))
gt_add("timeouts-string", TO + ".action_pins" + TO_RULE, gt(timeouts={"action_pins": "10"}), gt(timeouts={"action_pins": 10}))
gt_add("timeouts-null-value", TO + ".harness" + TO_RULE, gt(timeouts={"harness": None}), gt(timeouts={}))
gt_add("timeouts-list-value", TO + ".make_all" + TO_RULE, gt(timeouts={"make_all": [30]}), gt(timeouts={"make_all": 30}))
gt_add("timeouts-all-three", TO + ".harness" + TO_RULE, gt(timeouts={"harness": 361, "make_all": 360, "action_pins": 1}),
       gt(timeouts={"harness": 360, "make_all": 1, "action_pins": 360}))
gt_add("timeouts-pins-over-slim", TO + ".action_pins: must be at most 15 with gate.small_runs_on",
       gt(small_runs_on="ubuntu-slim", timeouts={"action_pins": 16}), gt(small_runs_on="ubuntu-slim", timeouts={"action_pins": 15}))
gt_add("timeouts-pins-16-without-slim", TO + ".action_pins: must be at most 15 with gate.small_runs_on",
       gt(small_runs_on="ubuntu-slim", timeouts={"action_pins": 16}), gt(timeouts={"action_pins": 16}))
gt_add("timeouts-others-over-slim", TO + ".harness" + TO_RULE, gt(small_runs_on="ubuntu-slim", timeouts={"harness": 361}),
       gt(small_runs_on="ubuntu-slim", timeouts={"harness": 360, "make_all": 360}))

# --- delivery: every refusal beside the nearest config that must keep validating ----
def dl(**kw):
    return dict(base(), delivery=kw)
def dl_add(rule, frag, bad, good):
    add("delivery-" + rule, frag, bad, good)
dl_add("not-object", "delivery: must be an object", dict(base(), delivery=[]), dl())
dl_add("unknown-key", "delivery: unknown key `max_files`", dl(max_files=10), dl(max_production_lines=700))
dl_add("min-bool", "delivery.min_implement_minutes: must be an integer", dl(min_implement_minutes=True), dl(min_implement_minutes=1))
dl_add("min-string", "delivery.min_implement_minutes: must be an integer", dl(min_implement_minutes="45"), dl(min_implement_minutes=45))
dl_add("min-float", "delivery.min_implement_minutes: must be an integer", dl(min_implement_minutes=45.0), dl(min_implement_minutes=45))
dl_add("min-negative", "delivery.min_implement_minutes: `min_implement_minutes` -1", dl(min_implement_minutes=-1), dl(min_implement_minutes=0))
dl_add("min-not-below-max", "delivery.min_implement_minutes: `min_implement_minutes` 60 and `max_implement_minutes` 60",
       dl(min_implement_minutes=60, max_implement_minutes=60), dl(min_implement_minutes=59, max_implement_minutes=60))
dl_add("min-over-default-max", "delivery.min_implement_minutes: `min_implement_minutes` 90 and `max_implement_minutes` 90",
       dl(min_implement_minutes=90), dl(min_implement_minutes=89))
dl_add("max-over-limit", "delivery.max_implement_minutes: `min_implement_minutes` 45 and `max_implement_minutes` 121",
       dl(max_implement_minutes=121), dl(max_implement_minutes=120))
dl_add("max-bool", "delivery.max_implement_minutes: must be an integer", dl(max_implement_minutes=False), dl(max_implement_minutes=90))
dl_add("lines-bool", "delivery.max_production_lines: must be an integer", dl(max_production_lines=True), dl(max_production_lines=1000))
dl_add("lines-string", "delivery.max_production_lines: must be an integer", dl(max_production_lines="1000"), dl(max_production_lines=1000))
dl_add("lines-float", "delivery.max_production_lines: must be an integer", dl(max_production_lines=1000.5), dl(max_production_lines=1000))
dl_add("lines-over-limit", "delivery.max_production_lines: 2001 is outside 50..2000", dl(max_production_lines=2001), dl(max_production_lines=2000))
dl_add("lines-under-floor", "delivery.max_production_lines: 49 is outside 50..2000",
       dl(max_production_lines=49, max_risk_production_lines=50), dl(max_production_lines=50, max_risk_production_lines=50))
dl_add("risk-over-max", "delivery.max_risk_production_lines: 700 is over `max_production_lines` 600",
       dl(max_production_lines=600, max_risk_production_lines=700), dl(max_production_lines=600, max_risk_production_lines=600))
dl_add("risk-over-default-max", "delivery.max_risk_production_lines: 1001 is over `max_production_lines` 1000",
       dl(max_risk_production_lines=1001), dl(max_risk_production_lines=1000))
dl_add("risk-under-floor", "delivery.max_risk_production_lines: 49 is outside 50..2000", dl(max_risk_production_lines=49), dl(max_risk_production_lines=50))
dl_add("risk-negative", "delivery.max_risk_production_lines: -400 is outside 50..2000", dl(max_risk_production_lines=-400), dl(max_risk_production_lines=400))

# --- release_tags: every refusal beside the nearest config that must keep validating ----
RT = {"workflow": ".github/workflows/ci.yml", "kinds": ["staging"], "required_jobs": ["coverage"]}
def rt(**kw):
    block = dict(RT, **kw)
    for key in [k for k, v in kw.items() if v is None]:
        del block[key]
    return dict(base(), release_tags=block)
def rt_add(rule, frag, bad, good):
    add("release-tags-" + rule, frag, bad, good)
rt_add("not-object", "release_tags: must be an object", dict(base(), release_tags=[]), rt())
rt_add("unknown-key", "release_tags: unknown key `deploy`", rt(deploy=True), rt(skip_default_branch_push=False))
for key in ("workflow", "kinds", "required_jobs"):
    rt_add(key.replace("_", "-") + "-missing", "release_tags: `%s` is required" % key, rt(**{key: None}), rt())
rt_add("workflow-outside", "release_tags.workflow: '.github/ci.yml' is not a workflow file",
       rt(workflow=".github/ci.yml"), rt(workflow=".github/workflows/ci.yaml"))
rt_add("workflow-nested", "release_tags.workflow: '.github/workflows/sub/ci.yml' is not a workflow file",
       rt(workflow=".github/workflows/sub/ci.yml"), rt(workflow=".github/workflows/ci.v2.yml"))
rt_add("kinds-empty", "release_tags.kinds: must name at least one kind", rt(kinds=[]), rt(kinds=["production"]))
rt_add("kind-unknown", "release_tags.kinds[0]: `nightly` is not a kind: staging, preprod or production",
       rt(kinds=["nightly"]), rt(kinds=["preprod"]))
rt_add("kind-duplicate", "release_tags.kinds[1]: `staging` is already listed at release_tags.kinds[0]",
       rt(kinds=["staging", "staging"]), rt(kinds=["staging", "preprod", "production"]))
rt_add("jobs-empty", "release_tags.required_jobs: must name at least one job", rt(required_jobs=[]), rt())
rt_add("job-space", "release_tags.required_jobs[0]: starts or ends with a space",
       rt(required_jobs=["coverage "]), rt(required_jobs=["integration (pg16)"]))
rt_add("job-expression", "release_tags.required_jobs[0]: `${{` is refused",
       rt(required_jobs=["${{ github.sha }}"]), rt(required_jobs=["build (sha)"]))
rt_add("job-too-long", "release_tags.required_jobs[0]: is longer than 100 characters",
       rt(required_jobs=["j" * 101]), rt(required_jobs=["j" * 100]))
rt_add("job-duplicate", "release_tags.required_jobs[1]: `coverage` is already listed at release_tags.required_jobs[0]",
       rt(required_jobs=["coverage", "coverage"]), rt(required_jobs=["coverage", "Coverage"]))
rt_add("jobs-too-many", "release_tags.required_jobs: holds 65 jobs, more than the 64",
       rt(required_jobs=["job %d" % i for i in range(65)]), rt(required_jobs=["job %d" % i for i in range(64)]))
rt_add("gate-without-verdict", "release_tags.required_jobs: must hold `tag verdict` when `workflow` is .github/workflows/gate.yml",
       rt(workflow=".github/workflows/gate.yml", required_jobs=["make all"]),
       rt(workflow=".github/workflows/gate.yml", required_jobs=["make all", "tag verdict"]))
rt_add("skip-push-not-bool", "release_tags.skip_default_branch_push: must be `true` or `false`",
       rt(skip_default_branch_push="true"), rt(skip_default_branch_push=True))
rt_add("beside-skip-make-all-job", "release_tags: refused beside `gate.skip_make_all_job`; delete `gate.skip_make_all_job`",
       dict(rt(), gate={"skip_make_all_job": True}), dict(rt(), gate={"skip_make_all_job": False}))
rt_add("beside-skip-tested-tree", "release_tags: refused beside `gate.skip_tested_tree`; delete `gate.skip_tested_tree`",
       dict(rt(), gate={"skip_tested_tree": True}),
       dict(rt(skip_default_branch_push=True), gate={"skip_tested_tree": False}))

rt_add("skip-prs-not-bool", "release_tags.skip_pull_requests: must be `true` or `false`",
       rt(skip_default_branch_push=True, skip_pull_requests="true"),
       rt(skip_default_branch_push=True, skip_pull_requests=True))
rt_add("skip-prs-without-skip-push",
       "release_tags.skip_pull_requests: needs `skip_default_branch_push`: the mode runs gate.yml on a tag alone",
       rt(skip_pull_requests=True), rt(skip_default_branch_push=True, skip_pull_requests=True))
TAGS_ONLY_BESIDE = (
    ("skip-when-attested", "skip_when_attested", "its verdict reads pull request runs only",
     {"skip_when_attested": True, "skip_draft_gate": True}),
    ("skip-when-checked-by", "skip_when_checked_by", "its verdict reads pull request runs only",
     {"skip_when_checked_by": {"app_id": 12345, "check": "ci/gate"}}),
    ("route-harness", "route_harness",
     "a tag always runs the whole harness; on a tag it only deepens the checkout to 2", {"route_harness": True}),
    ("skip-paths", "skip_paths", "it skips on pull requests only; on a tag it only deepens the checkout to 2",
     {"skip_paths": ["docs/**"]}),
    ("skip-flake-check-job", "skip_flake_check_job",
     "the flake check runs on pull requests only, and this mode renders none", {"skip_flake_check_job": True}),
    ("cancel-superseded-pr-runs", "cancel_superseded_pr_runs", "it groups pull request runs only",
     {"cancel_superseded_pr_runs": True}),
    ("skip-draft-gate", "skip_draft_gate", "it shapes pull request runs only", {"skip_draft_gate": True}),
    ("cache", "cache",
     "a tag would restore what the on-demand run's candidate code can write to the default branch's cache scope",
     {"cache": [GO_CACHE]}),
)
TAGS_ONLY_ORDER = [key for _, key, _, _ in TAGS_ONLY_BESIDE]
for rule, key, reason, gate in TAGS_ONLY_BESIDE:
    # the message ends with the hand edit: every refused key the config holds, in the renderer's order
    delete = ", ".join("`gate.%s`" % k for k in TAGS_ONLY_ORDER if gate.get(k))
    rt_add("skip-prs-beside-" + rule,
           "release_tags.skip_pull_requests: refused beside `gate.%s`: %s; delete %s" % (key, reason, delete),
           dict(rt(skip_default_branch_push=True, skip_pull_requests=True), gate=gate),
           dict(rt(skip_default_branch_push=True, skip_pull_requests=False), gate=gate))

# A `release_tags` block renders a call to ci-tag, which the release-tags module's off answer withholds.
TAGS_SLUG = "release-tags"
TAGS_REV = CATALOGUE[TAGS_SLUG]["rev"]
def tags_answer(on, **top):
    c = ft(**{TAGS_SLUG: {"on": on, "rev": TAGS_REV}})
    c.update(top)
    return c
TAGS_BLOCK = rt()["release_tags"]
TAGS_OFF_REFUSED = "features.release-tags: `release-tags` is answered off but a `release_tags` block is declared"
TAGS_OFF_BAD = tags_answer(False, release_tags=TAGS_BLOCK)
rt_add("module-off", TAGS_OFF_REFUSED, TAGS_OFF_BAD, tags_answer(True, release_tags=TAGS_BLOCK))
rt_add("module-off-no-block", TAGS_OFF_REFUSED, TAGS_OFF_BAD, tags_answer(False))
rt_add("module-off-preview-block", TAGS_OFF_REFUSED, TAGS_OFF_BAD, tags_answer(False, preview=pv()["preview"]))
rt_add("module-unanswered", TAGS_OFF_REFUSED, TAGS_OFF_BAD, dict(ft(**{TAGS_SLUG: None}), release_tags=TAGS_BLOCK))
rt_add("features-null", TAGS_OFF_REFUSED, TAGS_OFF_BAD, dict(rt(), features=None))
rt_add("features-null-no-block", TAGS_OFF_REFUSED, TAGS_OFF_BAD, dict(base(), features=None))
rt_add("no-features-key", TAGS_OFF_REFUSED, TAGS_OFF_BAD, rt())

# release_tags.on_demand_packages_token: the key needs the tags-only mode and a step carrying `packages_token`.
def rt_packages(**kw):
    c = with_base(run_step(packages_token=True))
    c["release_tags"] = dict(dict(RT, skip_default_branch_push=True, skip_pull_requests=True), **kw)
    return c
rt_add("on-demand-token-not-bool", "release_tags.on_demand_packages_token: must be `true` or `false`",
       rt_packages(on_demand_packages_token="true"), rt_packages(on_demand_packages_token=True))
rt_add("on-demand-token-without-skip-prs",
       "release_tags.on_demand_packages_token: needs `skip_pull_requests`: only the on-demand gate run takes the token",
       rt_packages(skip_pull_requests=False, on_demand_packages_token=True),
       rt_packages(on_demand_packages_token=True))
rt_add("on-demand-token-without-step",
       "release_tags.on_demand_packages_token: needs a toolchain step with `packages_token`: there is no token to hand over",
       dict(rt(skip_default_branch_push=True, skip_pull_requests=True, on_demand_packages_token=True)),
       rt_packages(on_demand_packages_token=True))

# release_tags.skip_on_demand_flake_check: the key needs the tags-only mode, where the on-demand run is the only one.
def rt_flake(**kw):
    return rt(**dict(dict(skip_default_branch_push=True, skip_pull_requests=True), **kw))
rt_add("skip-on-demand-flake-not-bool", "release_tags.skip_on_demand_flake_check: must be `true` or `false`",
       rt_flake(skip_on_demand_flake_check="true"), rt_flake(skip_on_demand_flake_check=True))
rt_add("skip-on-demand-flake-without-skip-prs",
       "release_tags.skip_on_demand_flake_check: needs `skip_pull_requests`: only the on-demand gate run is left out",
       rt_flake(skip_pull_requests=False, skip_on_demand_flake_check=True),
       rt_flake(skip_on_demand_flake_check=True))

idir, adir = os.path.join(root, "invalid"), os.path.join(root, "allowed")
os.makedirs(idir)
os.makedirs(adir)
def dump(obj):
    return obj if isinstance(obj, str) else json.dumps(obj, ensure_ascii=False, indent=2) + "\n"
with open(os.path.join(root, "rules.tsv"), "x", encoding="utf-8") as table:
    table.write("# rule<TAB>JSON path and rule the refusal must name — invalid/<rule>.json is refused, allowed/<rule>.json renders\n")
    for rule, frag, bad, good in cases:
        open(os.path.join(idir, rule + ".json"), "w", encoding="utf-8", newline="").write(dump(bad))
        open(os.path.join(adir, rule + ".json"), "w", encoding="utf-8", newline="").write(dump(good))
        table.write("%s\t%s\n" % (rule, frag))
print(len(cases), "rules")
