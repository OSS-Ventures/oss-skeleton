#!/usr/bin/env python3
# Regenerates invalid/, allowed/ and rules.tsv beside it: one blocking config
# per schema refusal and the nearest config that must keep rendering.
# Run: python3 .skeleton/render-fixtures/make-rule-cases.py .skeleton/render-fixtures
import json, copy, os, sys
root = sys.argv[1]
SHA = "49933ea5288caeca8642d1e84afbd3f7d6820020"
def base():
    return {"version": 1,
            "toolchain": {"profiles": {"base": [
                {"name": "Set up Node", "uses": "actions/setup-node", "sha": SHA, "tag": "v4.4.0",
                 "with": {"node-version": "22"}},
                {"name": "Install", "run": ["npm ci"], "cwd": "web"}]}},
            "command_permissions": {"test": ["npm test"], "build": [], "lint": []}}
def run_step(**kw):
    s = {"run": ["npm ci"]}; s.update(kw); return s
def with_base(step):
    c = base(); c["toolchain"]["profiles"]["base"].append(step); return c
def with_perm(kind, value):
    c = base(); c["command_permissions"][kind] = value if isinstance(value, list) else [value]; return c
def uses_step(**kw):
    s = {"uses": "actions/setup-node", "sha": SHA, "tag": "v4.4.0"}; s.update(kw); return s

cases = []  # (rule, fragment, invalid, allowed) — str means raw text
def add(rule, frag, bad, good):
    cases.append((rule, frag, bad, good))

add("not-json", "invalid JSON", '{"version": 1,', base())
add("nan-constant", "invalid JSON", '{"version": NaN}', base())
add("duplicate-key", "duplicate key", '{"version": 1, "version": 1, "toolchain": {"profiles": {"base": []}}}',
    '{"version": 1, "toolchain": {"profiles": {"base": []}}}')
add("top-not-object", "must be an object", "[]", base())
add("version-missing", "version", {"toolchain": {"profiles": {"base": []}}}, {"version": 1, "toolchain": {"profiles": {"base": []}}})
add("version-wrong", "version", dict(base(), version=2), base())
add("version-bool", "version", dict(base(), version=True), base())
add("version-string", "version", dict(base(), version="1"), base())
add("unknown-top-key", "unknown key", dict(base(), extra={}), base())
c = base(); c["toolchain"]["profiles"]["deploy"] = []
add("unknown-profile", "unknown key", c, dict(base(), toolchain={"profiles": {"base": [], "deploy".replace("deploy", "fallback"): []}}))
c = base(); c["toolchain"]["extra"] = 1
add("unknown-toolchain-key", "unknown key", c, base())
add("toolchain-missing", "toolchain", {"version": 1}, {"version": 1, "toolchain": {"profiles": {"base": []}}})
add("base-missing", "base", {"version": 1, "toolchain": {"profiles": {"gate": []}}},
    {"version": 1, "toolchain": {"profiles": {"base": [], "gate": []}}})
c = base(); c["toolchain"]["profiles"]["base"] = {"run": ["x"]}
add("profile-not-list", "must be a list", c, base())
add("step-not-object", "must be an object", with_base("npm ci"), with_base(run_step()))
add("step-unknown-key", "unknown key", with_base(run_step(id="x")), with_base(run_step(name="x")))
add("step-both-run-uses", "exactly one of", with_base(dict(uses_step(), run=["x"])), with_base(uses_step()))
add("step-neither", "exactly one of", with_base({"name": "x"}), with_base(run_step(name="x")))
for key, val in (("env", {"A": "b"}), ("if", "always()"), ("permissions", {}), ("continue-on-error", True),
                 ("shell", "bash"), ("working-directory", "web")):
    add("forbidden-" + key, "forbidden key `%s`" % key, with_base(run_step(**{key: val})), with_base(run_step(cwd="web")))
add("forbidden-in-uses-step", "forbidden key `env`", with_base(uses_step(env={"A": "b"})), with_base(uses_step()))
add("expr-in-run", "${{", with_base(run_step(run=["echo ${{ secrets.X }}"])), with_base(run_step(run=["echo ${HOME} {{ x }}"])))
add("expr-in-name", "${{", with_base(run_step(name="${{ github.token }}")), with_base(run_step(name="$ {{ not one }}")))
add("expr-in-with", "${{", with_base(uses_step(**{"with": {"token": "${{ secrets.GITHUB_TOKEN }}"}})),
    with_base(uses_step(**{"with": {"token": "{{ literal }}"}})))
add("newline-in-run", "control character", with_base(run_step(run=["echo a\necho b"])), with_base(run_step(run=["echo a", "echo b"])))
add("newline-in-name", "control character", with_base(run_step(name="a\n  if: always()")), with_base(run_step(name="a if: always()")))
add("cr-in-run", "control character", with_base(run_step(run=["echo a\r"])), with_base(run_step(run=["echo a"])))
add("nul-in-name", "control character", with_base(run_step(name="a\u0000b")), with_base(run_step(name="ab")))
add("tab-in-run", "control character", with_base(run_step(run=["\techo"])), with_base(run_step(run=["echo", "    echo"])))
add("del-in-with", "control character", with_base(uses_step(**{"with": {"a": "x\u007fy"}})), with_base(uses_step(**{"with": {"a": "xy"}})))
add("line-separator", "line separator", with_base(run_step(run=["echo a b"])), with_base(run_step(run=["echo aéb"])))
add("bom-in-value", "line separator", with_base(run_step(name="﻿name")), with_base(run_step(name="name")))
sur = json.dumps(with_base(run_step(name="SURROGATE")), indent=2).replace("SURROGATE", "\\ud800") + "\n"
add("surrogate-in-name", "surrogate", sur, with_base(run_step(name="\U0001F600 emoji")))
add("marker-in-run", "oss-skeleton:insert", with_base(run_step(run=["# oss-skeleton:insert toolchain-base"])),
    with_base(run_step(run=["# oss-skeleton insert, not the marker"])))
add("marker-in-name", "oss-skeleton:insert", with_base(run_step(name="x # oss-skeleton:insert flag-can-run-tests")),
    with_base(run_step(name="x oss-skeleton")))
add("cwd-absolute", "cwd", with_base(run_step(cwd="/etc")), with_base(run_step(cwd="etc")))
add("cwd-dotdot", "cwd", with_base(run_step(cwd="web/../..")), with_base(run_step(cwd="web/a..b")))
add("cwd-dot", "cwd", with_base(run_step(cwd="./web")), with_base(run_step(cwd="web/.config")))
add("cwd-empty-segment", "cwd", with_base(run_step(cwd="web//app")), with_base(run_step(cwd="web/app")))
add("cwd-space", "cwd", with_base(run_step(cwd="my app")), with_base(run_step(cwd="my-app")))
add("cwd-not-string", "cwd", with_base(run_step(cwd=["web"])), with_base(run_step(cwd="web")))
add("run-not-list", "run", with_base(run_step(run="npm ci")), with_base(run_step(run=["npm ci"])))
add("run-empty", "run", with_base(run_step(run=[])), with_base(run_step(run=["true"])))
add("run-line-not-string", "run", with_base(run_step(run=[1])), with_base(run_step(run=["1"])))
add("run-first-line-indented", "first line", with_base(run_step(run=["  npm ci"])), with_base(run_step(run=["npm ci", "  --verbose"])))
add("run-first-line-empty", "first line", with_base(run_step(run=["", "npm ci"])), with_base(run_step(run=["npm ci", ""])))
add("name-not-string", "name", with_base(run_step(name=1)), with_base(run_step(name="1")))
add("name-empty", "name", with_base(run_step(name="")), with_base(run_step(name=" ")))
add("uses-local", "uses", with_base(uses_step(uses="./.github/actions/x")), with_base(uses_step(uses="owner/repo/.github/actions/x")))
add("uses-docker", "uses", with_base(uses_step(uses="docker://alpine")), with_base(uses_step(uses="docker/setup-buildx-action")))
add("uses-with-ref", "uses", with_base(uses_step(uses="actions/setup-node@v4")), with_base(uses_step(uses="actions/setup-node")))
add("uses-no-repo", "uses", with_base(uses_step(uses="actions")), with_base(uses_step(uses="actions/x")))
add("uses-dotdot", "uses", with_base(uses_step(uses="owner/repo/../x")), with_base(uses_step(uses="owner/repo/x..y")))
add("uses-space", "uses", with_base(uses_step(uses="owner/repo # v1")), with_base(uses_step(uses="owner/repo")))
add("sha-short", "sha", with_base(uses_step(sha=SHA[:7])), with_base(uses_step(sha=SHA)))
add("sha-uppercase", "sha", with_base(uses_step(sha=SHA.upper())), with_base(uses_step(sha=SHA)))
add("sha-missing", "sha", with_base({"uses": "actions/x", "tag": "v1"}), with_base({"uses": "actions/x", "tag": "v1", "sha": SHA}))
add("tag-missing", "tag", with_base({"uses": "actions/x", "sha": SHA}), with_base({"uses": "actions/x", "sha": SHA, "tag": "v1"}))
add("tag-space", "tag", with_base(uses_step(tag="v1 # x")), with_base(uses_step(tag="v1.0.0+meta")))
add("with-not-object", "with", with_base(uses_step(**{"with": ["a"]})), with_base(uses_step(**{"with": {"a": "b"}})))
add("with-non-string", "with", with_base(uses_step(**{"with": {"node-version": 22}})), with_base(uses_step(**{"with": {"node-version": "22"}})))
add("with-bad-key", "with", with_base(uses_step(**{"with": {"a b": "x"}})), with_base(uses_step(**{"with": {"a_b-c": "x"}})))
add("with-on-run-step", "unknown key", with_base(run_step(**{"with": {"a": "b"}})), with_base(run_step()))
add("run-step-sha", "unknown key", with_base(run_step(sha=SHA)), with_base(run_step()))
add("perm-not-object", "command_permissions", dict(base(), command_permissions=["npm test"]), base())
add("perm-unknown-kind", "unknown key", dict(base(), command_permissions={"deploy": ["x"]}), dict(base(), command_permissions={"lint": ["x"]}))
add("perm-not-list", "must be a list", with_perm("test", "npm test") | {"command_permissions": {"test": "npm test"}}, with_perm("test", ["npm test"]))
add("perm-not-string", "grammar", with_perm("test", [1]), with_perm("test", ["1"]))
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
    add(rule, "grammar", with_perm("test", bad), with_perm("test", good))
add("perm-leading-dash", "leading `-`", with_perm("test", "-rf"), with_perm("test", "npm -rf"))
add("perm-too-long", "200", with_perm("test", "a" * 201), with_perm("test", "a" * 200))
add("perm-duplicate", "duplicate", with_perm("test", ["npm test", "npm test"]), with_perm("test", ["npm test", "npm test:unit"]))

idir, adir = os.path.join(root, "invalid"), os.path.join(root, "allowed")
def dump(obj):
    return obj if isinstance(obj, str) else json.dumps(obj, ensure_ascii=False, indent=2) + "\n"
with open(os.path.join(root, "rules.tsv"), "w", encoding="utf-8") as table:
    table.write("# rule<TAB>fragment the refusal must name — invalid/<rule>.json is refused, allowed/<rule>.json renders\n")
    for rule, frag, bad, good in cases:
        open(os.path.join(idir, rule + ".json"), "w", encoding="utf-8", newline="").write(dump(bad))
        open(os.path.join(adir, rule + ".json"), "w", encoding="utf-8", newline="").write(dump(good))
        table.write("%s\t%s\n" % (rule, frag))
print(len(cases), "rules")
