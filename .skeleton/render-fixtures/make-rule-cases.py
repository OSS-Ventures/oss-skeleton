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
T0 = "command_permissions.test[0]"  # the prefix with_perm() sets
def base():
    return {"version": 1,
            "toolchain": {"profiles": {"base": [
                {"name": "Set up Node", "uses": "actions/setup-node", "sha": SHA, "tag": "v4.4.0",
                 "with": {"node-version": "22"}},
                {"name": "Install", "run": ["npm ci"], "cwd": "web"}]}},
            "command_permissions": {"test": ["npm test"], "build": [], "lint": []}}
def run_step(**kw):
    s = {"run": ["npm ci"]}
    s.update(kw)
    return s
def with_base(step):
    c = base()
    c["toolchain"]["profiles"]["base"].append(step)
    return c
def with_perm(kind, value):
    c = base()
    c["command_permissions"][kind] = value if isinstance(value, list) else [value]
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

add("not-json", 'invalid JSON: Expecting property name', '{"version": 1,', base())
add("nan-constant", 'invalid JSON: `NaN` is not JSON', '{"version": NaN}', base())
add("duplicate-key", 'invalid JSON: duplicate key `version`', '{"version": 1, "version": 1, "toolchain": {"profiles": {"base": []}}}',
    '{"version": 1, "toolchain": {"profiles": {"base": []}}}')
add("top-not-object", '(top level): must be an object', "[]", base())
add("version-missing", 'version: `version` must be the integer 1', {"toolchain": {"profiles": {"base": []}}}, {"version": 1, "toolchain": {"profiles": {"base": []}}})
add("version-wrong", 'version: `version` must be the integer 1', dict(base(), version=2), base())
add("version-bool", 'version: `version` must be the integer 1', dict(base(), version=True), base())
add("version-string", 'version: `version` must be the integer 1', dict(base(), version="1"), base())
add("unknown-top-key", '(top level): unknown key `extra`', dict(base(), extra={}), base())
c = base()
c["toolchain"]["profiles"]["deploy"] = []
add("unknown-profile", 'toolchain.profiles: unknown key `deploy`', c, dict(base(), toolchain={"profiles": {"base": [], "referee": []}}))
c = base()
c["toolchain"]["extra"] = 1
add("unknown-toolchain-key", 'toolchain: unknown key `extra`', c, base())
add("toolchain-missing", '(top level): `toolchain` is required', {"version": 1}, {"version": 1, "toolchain": {"profiles": {"base": []}}})
add("base-missing", 'toolchain.profiles: `base` is required', {"version": 1, "toolchain": {"profiles": {"gate": []}}},
    {"version": 1, "toolchain": {"profiles": {"base": [], "gate": []}}})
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
add("perm-not-object", 'command_permissions: must be an object', dict(base(), command_permissions=["npm test"]), base())
add("perm-unknown-kind", 'command_permissions: unknown key `deploy`', dict(base(), command_permissions={"deploy": ["x"]}), dict(base(), command_permissions={"lint": ["x"]}))
add("perm-not-list", 'command_permissions.test: must be a list', with_perm("test", "npm test") | {"command_permissions": {"test": "npm test"}}, with_perm("test", ["npm test"]))
add("perm-not-string", T0 + ": 1 does not match the grammar", with_perm("test", [1]), with_perm("test", ["1"]))
for rule, bad, good in (
        ("perm-paren", "npm test)", "npm test"),
        ("perm-comma", "npm test,Bash", "npm test"),
        ("perm-star", "npm *", "npm run"),
        ("perm-dollar", "npm $X", "npm X"),
        ("perm-backtick", "npm `x`", "npm x"),
        ("perm-semicolon", "npm test;rm", "npm test:rm"),
        ("perm-pipe", "npm test|sh", "npm test"),
        ("perm-amp", "npm test&", "npm test"),
        ("perm-redirect", "npm test>x", "npm test=x"),
        ("perm-quote", "npm \"test\"", "npm test"),
        ("perm-single-quote", "npm 'test'", "npm test"),
        ("perm-backslash", "npm \\test", "npm /test"),
        ("perm-double-space", "npm  test", "npm test"),
        ("perm-trailing-space", "npm test ", "npm test"),
        ("perm-empty", "", "x"),
        ("perm-hash", "npm test #x", "npm test"),
        ("perm-unicode", "npm tést", "npm test"),
        ("perm-newline", "npm test\nrm -rf /", "npm test")):
    add(rule, T0 + ": %r does not match the grammar" % (bad,), with_perm("test", bad), with_perm("test", good))
add("perm-leading-dash", T0 + ": '-rf' is refused: a prefix never opens with a leading `-`", with_perm("test", "-rf"), with_perm("test", "npm -rf"))
add("perm-too-long", 'command_permissions.test[0]: longer than 200 characters', with_perm("test", "a" * 201), with_perm("test", "a" * 200))
add("perm-duplicate", "command_permissions.test[1]: duplicate prefix 'npm test'", with_perm("test", ["npm test", "npm test"]), with_perm("test", ["npm test", "npm test:unit"]))
# final-verify runs gate.yml's toolchain: there is no `final` profile to drift from `gate`.
c = base()
c["toolchain"]["profiles"]["final"] = [run_step()]
add("profile-final", "toolchain.profiles: unknown key `final`: final-verify reuses `gate`", c,
    with_profile("gate", [run_step()]))
# The fallback gates on fresh runners set up by `base` then `gate`: no profile of its own.
c = base()
c["toolchain"]["profiles"]["fallback"] = [run_step(cwd="web")]
add("profile-fallback", "toolchain.profiles: unknown key `fallback`: the final gate's fallback runs on fresh runners", c,
    with_profile("gate", [run_step(cwd="web")]))
# No cache in a profile final-verify renders, in any spelling; elsewhere, and turned off, it stays.
CACHE_RULE = "turns on a cache, refused in a profile final-verify runs"
c = base()
c["toolchain"]["profiles"]["base"][0]["with"]["cache"] = "npm"
add("cache-in-base", "toolchain.profiles.base[0].with.cache: `cache` " + CACHE_RULE, c,
    with_profile("implementer", [uses_step(**{"with": {"cache": "npm"}})]))
add("cache-path-in-gate", "toolchain.profiles.gate[0].with.cache-dependency-path: `cache-dependency-path` " + CACHE_RULE,
    with_profile("gate", [uses_step(**{"with": {"cache-dependency-path": "web/package-lock.json"}})]),
    with_profile("referee", [uses_step(**{"with": {"cache-dependency-path": "web/package-lock.json"}})]))
add("cache-key-case", "toolchain.profiles.base[2].with.Cache: `Cache` " + CACHE_RULE,
    with_base(uses_step(**{"with": {"Cache": "npm"}})), with_base(uses_step(**{"with": {"cache": "false"}})))
add("cache-action-in-gate", "toolchain.profiles.gate[0].uses: `actions/cache` " + CACHE_RULE,
    with_profile("gate", [uses_step(uses="actions/cache")]), with_profile("referee", [uses_step(uses="actions/cache")]))
add("cache-action-subpath", "toolchain.profiles.base[2].uses: `Actions/Cache/restore` " + CACHE_RULE,
    with_base(uses_step(uses="Actions/Cache/restore")), with_base(uses_step(uses="actions/cachet")))
# An action whose cache is on with no input asking for it: refused in those
# profiles unless the step turns it off; elsewhere, and turned off, it stays.
DEFAULT_RULE = "turns on a cache by default, refused in a profile final-verify runs unless the step sets `%s: \"false\"`"
GO = {"uses": "actions/setup-go", "tag": "v5.5.0", "with": {"go-version": "1.24"}}
add("cache-default-go", "toolchain.profiles.base[2].uses: `actions/setup-go` " + DEFAULT_RULE % "cache",
    with_base(uses_step(**GO)), with_base(uses_step(**dict(GO, **{"with": {"go-version": "1.24", "cache": "false"}}))))
add("cache-default-go-case", "toolchain.profiles.gate[0].uses: `Actions/Setup-Go` " + DEFAULT_RULE % "cache",
    with_profile("gate", [uses_step(**dict(GO, uses="Actions/Setup-Go"))]),
    with_profile("gate", [uses_step(**dict(GO, uses="Actions/Setup-Go", **{"with": {"CACHE": "false"}}))]))
add("cache-default-go-elsewhere", "toolchain.profiles.gate[0].uses: `actions/setup-go` " + DEFAULT_RULE % "cache",
    with_profile("gate", [uses_step(**GO)]), with_profile("implementer", [uses_step(**GO)]))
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
