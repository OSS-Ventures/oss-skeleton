#!/usr/bin/env python3
# Regenerates invalid/, allowed/ and rules.tsv beside it: one blocking config
# per schema refusal and the nearest config that must keep rendering.
# Run: python3 .skeleton/render-fixtures/make-rule-cases.py .skeleton/render-fixtures
import json
import os
import sys
root = sys.argv[1]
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
add("version-1", "version: `version` 1 is the retired lane's schema: run the skeleton's `.skeleton/sync`, or `.skeleton/render migrate --config P`",
    dict(base(), version=1), base())
add("version-2", "version: `version` 2 is the previous schema: run the skeleton's `.skeleton/sync`, or `.skeleton/render migrate --config P`",
    dict(base(), version=2), base())
c = base()
c["command_permissions"] = {"test": ["npm test"]}
add("command-permissions-top", "(top level): unknown key `command_permissions`", c, base())
# The retired lane's profiles: `.skeleton/sync` migrates v1 away, so v3 refuses them.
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

idir, adir = os.path.join(root, "invalid"), os.path.join(root, "allowed")
def dump(obj):
    return obj if isinstance(obj, str) else json.dumps(obj, ensure_ascii=False, indent=2) + "\n"
with open(os.path.join(root, "rules.tsv"), "w", encoding="utf-8") as table:
    table.write("# rule<TAB>JSON path and rule the refusal must name — invalid/<rule>.json is refused, allowed/<rule>.json renders\n")
    for rule, frag, bad, good in cases:
        open(os.path.join(idir, rule + ".json"), "w", encoding="utf-8", newline="").write(dump(bad))
        open(os.path.join(adir, rule + ".json"), "w", encoding="utf-8", newline="").write(dump(good))
        table.write("%s\t%s\n" % (rule, frag))
print(len(cases), "rules")
