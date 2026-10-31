#!/usr/bin/env python3
"""Runs one job of a GitHub Actions workflow offline, for the preview workflows' test suites.

What it is: a shell-unit harness. It executes the real `run:` text of a job's steps under bash, in
order, against a scenario, with every external command replaced by a stub. It is not GitHub: it does
not run actions (`uses:` steps are recorded and skipped), it does not schedule, queue or cancel, and
it proves nothing about live IAM, the real APIs or the runner image. Static structure is the suites'
own checks; live behaviour is the first-apply runbook's.

Interface (the seam .github/scripts/preview-workflows.test.sh and the lifecycle suite share):

    run_job(workflow, job, scenario, workdir=None) -> Result

    workflow   path to the workflow file, or the YAML text itself (a mutant is just other text)
    job        job id under `jobs:`
    scenario   dict, every key optional:
      context  {"github": {...}, "vars": {...}, "secrets": {...}, "needs": {...}, "matrix": {...},
                "inputs": {...}, "runner": {...}}. `${{ expr }}` in env:, with:, if:, the job
                `if:` and `concurrency.group` resolves against it, plus `env` (what GITHUB_ENV
                accumulated) and `steps.<id>.outputs.<k>` / `.outcome`. `runner.temp` and
                `github.workspace` are filled in.
      expr     {"<raw expression text>": value}: wins over evaluation, for a form the engine lacks.
      files    {"relative/path": "text"} written under the workspace first (what a sparse checkout
               would leave, e.g. ".skeleton/project.json"). A value that is a dict is dumped as JSON.
      env      host environment every step sees (lowest precedence, under workflow, job, GITHUB_ENV
               and step env). Only PATH, HOME and LANG otherwise: no host variable leaks in.
      action_outputs  {"<step id>": {"k": "v"}}: outputs a skipped `uses:` step would have produced.
      cancelled       true makes cancelled() true (default false).
      max_calls  stub calls a job may make before its stubs refuse (exit 124, default 3000). A loop
               that calls a stub ends on this count, never on a clock: a step's wall time depends on
               machine load. A step during which a stub refused ends failed, whatever its own status.
      hang_guard seconds a step may run before it is killed as hung (rc 124, default 1800): a guard
               against a step that loops without calling any stub, never a measure of how long a step
               takes (the slowest real step is seconds); the value is injectable so a test can use a small one.
      stubs    {"<command>": [rule, ...]}, see below. Commands stubbed by default, answering
               "no rule" (exit 97) until a rule matches: gh curl gcloud skopeo psql unzip docker sleep.
               `sleep` always succeeds instantly unless a rule says otherwise.

    A stub rule is a dict. Rules are tried in order and the first whose `match` regex is found
    (re.search) in the argv joined by single spaces wins; a rule with no `match` matches anything.
      match        regex over " ".join(argv[1:])
      stdin        optional regex the standard input must also contain (input is captured only for
                   calls that read it: an argument `-` or ending `@-`)
      stdout       text printed; `stdout_json` a JSON value printed instead
      stderr       text printed to stderr
      rc           exit status (default 0)
      seq          a list of {stdout|stdout_json|stderr|rc|writes|serve_file} dicts: the n-th call
                   that matches this rule answers seq[n], the last one repeating. Models state that
                   changes between calls (a label removed after the decision).
      serve_file   path copied to the `-o`/`--output` target of a curl call (the artifact zip)
      writes       {"path": "content"} created before answering; `{RUNNER_TEMP}`, `{WORKSPACE}`
                   and any `{NAME}` naming a variable of the environment the harness builds for the
                   step (a GITHUB_ENV value such as `{PREVIEW_STATE}`) are substituted in paths; a
                   relative path is the calling step's directory; a path left holding a `{...}` is
                   refused (rc 125, a message)
    A call no rule matches exits 97 and is logged with "unmatched": true.

    Result (attributes):
      ok          true when no step failed
      job_skipped true when the job's own `if:` was false (no step ran)
      group       the evaluated concurrency.group, or None
      steps       [{"id","name","uses","ran","rc","reason"}] in order; reason says why a step did not run
      calls       [{"cmd","argv","stdin","step","unmatched"}] in order, every stub invocation
      env         what GITHUB_ENV held at the end, as a dict
      outputs     {"<step id>": {"k": "v"}} from GITHUB_OUTPUT, plus action_outputs
      summary     what steps wrote to GITHUB_STEP_SUMMARY
      masks       every `::add-mask::` value seen on standard output or error
      errors      every `::error::` message seen
      logs        {"<step name>": combined stdout and stderr}
      actions     [{"uses","with"}] for each `uses:` step that ran, `with` resolved
      workspace, runner_temp   the directories used, kept until the caller removes `root`
      root        the temp directory holding everything; the caller may delete it
    Helpers: result.calls_of(cmd, pattern=None) filters calls by command and an argv regex;
    result.step(id_or_name); result.read(relpath_under_root).

What it emulates, per step: a fresh GITHUB_ENV, GITHUB_OUTPUT and GITHUB_STEP_SUMMARY file; their
`K=V` and `K<<DELIM` forms are read after the step. Steps run as `bash --noprofile --norc -eo
pipefail` (the workflow sets `defaults.run.shell: bash`, which the runner turns into that),
from the workspace, stdin /dev/null. A step whose `if:` is absent, or names no status function, runs only when no earlier step failed. The
bash on PATH must be 4+ for nothing in particular, but the workflow text is also run here on hosts
whose bash is 3.2 (macOS), so the preview workflows avoid mapfile and associative arrays.

`if:` forms evaluated: ==, !=, <, >, <=, >=, &&, ||, !, parentheses, string/number/bool/null
literals, context paths with [n] and .* filters, and the functions contains, startsWith, endsWith,
format, join, toJSON, fromJSON, success(), failure(), cancelled(), always(). Comparison follows
GitHub's loose rules (case-insensitive strings, numeric coercion on mixed types).

CLI: preview-harness.py WORKFLOW JOB SCENARIO.json prints the Result as JSON and exits 1 when a
step failed. Needs PyYAML.
"""
import atexit
import base64
import json
import math
import os
import re
import shutil
import signal
import socketserver
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

import yaml

DEFAULT_STUBS = ("gh", "curl", "gcloud", "skopeo", "psql", "unzip", "docker", "sleep")
NO_RULE_RC = 97
# A job's stub calls before the stubs refuse. The workflows' own loops are capped well below it: 100
# branch pages, NEON_OPS_MAX_PAGES (50) operations pages, 60 polls of 2 calls each, NEON_POLL_ATTEMPTS
# (12) teardown polls. Measure the busiest scenario of a suite with
# `max(len(res.calls))` over the Results of preview-lifecycle.test.sh and preview-workflows.test.sh.
DEFAULT_MAX_CALLS = 3000
DEFAULT_HANG_GUARD = 1800

# Every stub is a tiny bash client of ONE stub server per job, a thread of this process: a stubbed call costs
# one bash start, never a Python start (a suite makes tens of thousands of calls). The client sends the
# command, its working directory, its arguments and, only when the call asks for it, its standard input
# (`--input -`, `-d @-`: a stub that drained a loop's here-string would starve the loop, which the real tools
# never do) in base64, so that a NUL byte survives; the server logs the call, finds the first matching rule
# and answers it with the rc, stderr and stdout to replay. A reply holding a NUL byte is refused (rc 125, a
# message), never truncated.
WRAPPER = r'''#!/bin/bash
cmd=%s
exec 3<>/dev/tcp/127.0.0.1/$HARNESS_PORT || { echo "harness: the stub server is unreachable" >&2; exit 125; }
wants_stdin=0
for a in "$@"; do case $a in -|*@-) wants_stdin=1;; esac; done
si=
[ $wants_stdin = 1 ] && si=$(base64)
printf '%%s\0' "$cmd" "$PWD" "$#" "$@" "$wants_stdin" "$si" >&3
IFS= read -r -d '' rc <&3 || exit 125
IFS= read -r -d '' err <&3 || exit 125
IFS= read -r -d '' out <&3 || exit 125
printf '%%s' "$err" >&2
printf '%%s' "$out"
exit "${rc:-125}"
'''


class StubServer:
    """The state of one job's stubs: the calls made, each rule's hit count, the call budget. One lock, so
    stubs run from concurrent subshells of a step answer one at a time."""

    def __init__(self, stubs):
        self.rules, self.step_env, self.max_calls = stubs, {}, DEFAULT_MAX_CALLS
        self.calls, self.counts, self.exhausted = [], {}, False
        self.lock = threading.Lock()
        outer = self

        class Handler(socketserver.BaseRequestHandler):
            def handle(self):
                buf = bytearray()
                while True:
                    fields = buf.split(b"\0")
                    if len(fields) > 3 and len(fields) > 5 + int(fields[2]):  # cmd, cwd, argc, args, flag, stdin, "".
                        break
                    chunk = self.request.recv(1 << 16)
                    if not chunk:
                        return
                    buf += chunk
                text = [f.decode("utf-8", "surrogateescape") for f in fields]
                cmd, cwd, argc = text[0], text[1], int(text[2])
                args, wants_stdin = text[3:3 + argc], text[3 + argc] == "1"
                stdin = base64.b64decode(text[4 + argc]).decode("utf-8", "surrogateescape") if wants_stdin else ""
                rc, out, err = outer.answer(cmd, cwd, args, stdin)
                if "\0" in out or "\0" in err:
                    rc, out, err = 125, "", "harness: a stub reply holding a NUL byte cannot be replayed\n"
                reply = "%d\0%s\0%s\0" % (rc, err, out)
                self.request.sendall(reply.encode("utf-8", "surrogateescape"))

        class Server(socketserver.ThreadingTCPServer):
            daemon_threads, allow_reuse_address, request_queue_size = True, True, 128

        self.server = Server(("127.0.0.1", 0), Handler)
        self.port = self.server.server_address[1]
        threading.Thread(target=self.server.serve_forever, args=(0.02,), daemon=True).start()

    def close(self):
        self.server.shutdown()
        self.server.server_close()

    def begin_step(self, env, max_calls):
        with self.lock:
            self.step_env, self.max_calls, self.exhausted = env, max_calls, False

    def answer(self, cmd, cwd, args, stdin):
        """-> (rc, stdout, stderr) of one stubbed call."""
        joined = " ".join(args)
        with self.lock:
            hit = None
            for i, rule in enumerate(self.rules.get(cmd, [])):
                if "match" in rule and not re.search(rule["match"], joined):
                    continue
                if "stdin" in rule and not re.search(rule["stdin"], stdin):
                    continue
                hit = (i, rule)
                break
            if len(self.calls) >= self.max_calls:
                self.exhausted = True
                return 124, "", "harness: stub call budget exhausted (a runaway loop?)\n"
            self.calls.append({"cmd": cmd, "argv": args, "stdin": stdin, "step": self.step_env.get("HARNESS_STEP", ""),
                               "unmatched": hit is None and cmd != "sleep"})
            if hit is None:
                if cmd == "sleep":
                    return 0, "", ""
                return NO_RULE_RC, "", "harness: no stub rule for: %s %s\n" % (cmd, joined)
            i, rule = hit
            key = "%s:%d" % (cmd, i)
            n = self.counts.get(key, 0)
            self.counts[key] = n + 1
            if "seq" in rule:
                rule = rule["seq"][min(n, len(rule["seq"]) - 1)]
            refused = self.write_files(rule, cwd, args)
            if refused:
                return 125, "", refused
            out = json.dumps(rule["stdout_json"]) if "stdout_json" in rule else rule.get("stdout", "")
            return int(rule.get("rc", 0)), out, rule.get("stderr") or ""

    def write_files(self, rule, cwd, args):
        """Create what the rule writes, a relative path against the calling step's directory. -> an error
        message when a path still holds a `{...}` after the substitution (a typo that would write a file
        named `{X}` and let the scenario pass on nothing), else None."""
        env = self.step_env
        subs = {"{RUNNER_TEMP}": env.get("RUNNER_TEMP", ""), "{WORKSPACE}": env.get("GITHUB_WORKSPACE", "")}
        for path, content in (rule.get("writes") or {}).items():
            for k, v in subs.items():
                path = path.replace(k, v)
            path = re.sub(r"\{([A-Z][A-Z0-9_]*)\}", lambda m: env.get(m.group(1), m.group(0)), path)
            if re.search(r"\{[^{}]*\}", path):
                return "harness: a writes path holds an unresolved {NAME}: %s\n" % path
            path = os.path.join(cwd, path)
            os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
            with open(path, "w") as fh:
                fh.write(content)
        if rule.get("serve_file"):
            for j, a in enumerate(args):
                if a in ("-o", "--output") and j + 1 < len(args):
                    shutil.copyfile(os.path.join(cwd, rule["serve_file"]), os.path.join(cwd, args[j + 1]))
        return None


# ---------------------------------------------------------------- expressions

TOKEN = re.compile(r"""\s*(?:
    (?P<str>'(?:[^']|'')*')
  | (?P<num>-?\d+(?:\.\d+)?)
  | (?P<op>==|!=|<=|>=|&&|\|\||[()<>!,\[\]*.])
  | (?P<id>[A-Za-z_][A-Za-z0-9_-]*)
)""", re.X)


class ExprError(Exception):
    pass


def tokenize(text):
    out, pos = [], 0
    text = text.rstrip()
    while pos < len(text):
        m = TOKEN.match(text, pos)
        if not m or m.end() == pos:
            raise ExprError("cannot tokenize %r at %d" % (text, pos))
        pos = m.end()
        kind = m.lastgroup
        out.append((kind, m.group(kind)))
    return out


class Parser:
    def __init__(self, text):
        self.toks, self.i = tokenize(text), 0

    def peek(self):
        return self.toks[self.i] if self.i < len(self.toks) else (None, None)

    def take(self):
        tok = self.peek()
        self.i += 1
        return tok

    def expect(self, val):
        if self.take()[1] != val:
            raise ExprError("expected %r" % val)

    def parse(self):
        node = self.or_()
        if self.i != len(self.toks):
            raise ExprError("trailing tokens: %r" % (self.toks[self.i:],))
        return node

    def or_(self):
        node = self.and_()
        while self.peek() == ("op", "||"):
            self.take()
            node = ("or", node, self.and_())
        return node

    def and_(self):
        node = self.cmp_()
        while self.peek() == ("op", "&&"):
            self.take()
            node = ("and", node, self.cmp_())
        return node

    def cmp_(self):
        node = self.unary()
        while self.peek()[0] == "op" and self.peek()[1] in ("==", "!=", "<", ">", "<=", ">="):
            op = self.take()[1]
            node = ("cmp", op, node, self.unary())
        return node

    def unary(self):
        if self.peek() == ("op", "!"):
            self.take()
            return ("not", self.unary())
        return self.primary()

    def primary(self):
        kind, val = self.take()
        if kind == "str":
            return ("lit", val[1:-1].replace("''", "'"))
        if kind == "num":
            return ("lit", float(val) if "." in val else int(val))
        if kind == "op" and val == "(":
            node = self.or_()
            self.expect(")")
            return node
        if kind != "id":
            raise ExprError("unexpected %r" % (val,))
        if val in ("true", "false", "null") and self.peek() != ("op", "("):
            return ("lit", {"true": True, "false": False, "null": None}[val])
        if self.peek() == ("op", "("):
            self.take()
            args = []
            if self.peek() != ("op", ")"):
                args.append(self.or_())
                while self.peek() == ("op", ","):
                    self.take()
                    args.append(self.or_())
            self.expect(")")
            return ("call", val.lower(), args)
        segs = []
        while True:
            if self.peek() == ("op", "."):
                self.take()
                kind2, v2 = self.take()
                segs.append(("star",) if v2 == "*" else ("key", v2))
            elif self.peek() == ("op", "["):
                self.take()
                segs.append(("idx", self.or_()))
                self.expect("]")
            else:
                break
        return ("path", val, segs)


def to_num(v):
    if v is None:
        return 0.0
    if isinstance(v, bool):
        return 1.0 if v else 0.0
    if isinstance(v, (int, float)):
        return float(v)
    if isinstance(v, str):
        if v.strip() == "":
            return 0.0
        try:
            return float(v)
        except ValueError:
            return math.nan
    return math.nan


def truthy(v):
    if v is None or v is False:
        return False
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        return not (v == 0 or math.isnan(v))
    return v != ""


def loose_eq(a, b):
    if isinstance(a, str) and isinstance(b, str):
        return a.lower() == b.lower()
    if a is None and b is None:
        return True
    if isinstance(a, (dict, list)) or isinstance(b, (dict, list)):
        return False
    if isinstance(a, bool) and isinstance(b, bool):
        return a == b
    return to_num(a) == to_num(b)


def to_str(v):
    if v is None:
        return ""
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float) and v == int(v):
        return str(int(v))
    if isinstance(v, (dict, list)):
        return json.dumps(v)
    return str(v)


class Env:
    """Evaluation state: the contexts and the job status the status functions read."""

    def __init__(self, contexts, expr_overrides, failed=False, cancelled=False):
        self.contexts, self.overrides = contexts, expr_overrides
        self.failed, self.cancelled = failed, cancelled


def lookup(node, v):
    if v is None:
        return None
    if isinstance(v, dict):
        if node in v:
            return v[node]
        for k, val in v.items():
            if str(k).lower() == str(node).lower():
                return val
    return None


def eval_node(node, env):
    kind = node[0]
    if kind == "lit":
        return node[1]
    if kind == "not":
        return not truthy(eval_node(node[1], env))
    if kind == "or":
        left = eval_node(node[1], env)
        return left if truthy(left) else eval_node(node[2], env)
    if kind == "and":
        left = eval_node(node[1], env)
        return eval_node(node[2], env) if truthy(left) else left
    if kind == "cmp":
        op, a, b = node[1], eval_node(node[2], env), eval_node(node[3], env)
        if op == "==":
            return loose_eq(a, b)
        if op == "!=":
            return not loose_eq(a, b)
        x, y = to_num(a), to_num(b)
        return {"<": x < y, ">": x > y, "<=": x <= y, ">=": x >= y}[op]
    if kind == "path":
        return eval_path(node, env)
    return eval_call(node, env)


def eval_path(node, env):
    cur = lookup(node[1], env.contexts)
    starred = False
    for seg in node[2]:
        if seg[0] == "star":
            vals = list(cur.values()) if isinstance(cur, dict) else (cur if isinstance(cur, list) else [])
            cur, starred = vals, True
        elif seg[0] == "key":
            cur = [lookup(seg[1], x) for x in cur] if starred else lookup(seg[1], cur)
        else:
            idx = eval_node(seg[1], env)
            if starred or not isinstance(cur, (list, dict)):
                cur = None if not starred else cur
                continue
            if isinstance(cur, list):
                cur = cur[int(idx)] if isinstance(idx, (int, float)) and 0 <= int(idx) < len(cur) else None
            else:
                cur = lookup(idx, cur)
    return cur


def eval_call(node, env):
    name, args = node[1], [eval_node(a, env) for a in node[2]]
    if name == "success":
        return not env.failed and not env.cancelled
    if name == "failure":
        return env.failed
    if name == "always":
        return True
    if name == "cancelled":
        return env.cancelled
    if name == "contains":
        hay, needle = args
        if isinstance(hay, list):
            return any(loose_eq(x, needle) for x in hay)
        return to_str(needle).lower() in to_str(hay).lower()
    if name == "startswith":
        return to_str(args[0]).lower().startswith(to_str(args[1]).lower())
    if name == "endswith":
        return to_str(args[0]).lower().endswith(to_str(args[1]).lower())
    if name == "format":
        return re.sub(r"\{(\d+)\}", lambda m: to_str(args[1 + int(m.group(1))]), to_str(args[0]))
    if name == "join":
        sep = to_str(args[1]) if len(args) > 1 else ","
        vals = args[0] if isinstance(args[0], list) else [args[0]]
        return sep.join(to_str(x) for x in vals)
    if name == "tojson":
        return json.dumps(args[0], indent=2)
    if name == "fromjson":
        return json.loads(to_str(args[0]))
    raise ExprError("unsupported function %s" % name)


def evaluate(text, env):
    text = text.strip()
    if text in env.overrides:
        return env.overrides[text]
    return eval_node(Parser(text).parse(), env)


INTERP = re.compile(r"\$\{\{(.*?)\}\}", re.S)


def interpolate(value, env):
    """Resolve `${{ }}` in a string (a whole-string expression keeps a bool/number as text)."""
    if not isinstance(value, str):
        return value
    return INTERP.sub(lambda m: to_str(evaluate(m.group(1), env)), value)


def eval_condition(cond, env):
    if cond is None:
        return not env.failed and not env.cancelled
    if isinstance(cond, bool):
        return cond
    text = str(cond).strip()
    m = INTERP.fullmatch(text)
    body = m.group(1) if m else text
    # Like the runner: a condition naming no status function is implicitly `success() && (...)`.
    if not re.search(r"\b(success|failure|always|cancelled)\s*\(", body) and (env.failed or env.cancelled):
        return False
    return truthy(evaluate(body, env))


# ---------------------------------------------------------------- the runner

class Result:
    def __init__(self):
        self.ok, self.job_skipped, self.group = True, False, None
        self.steps, self.calls, self.env, self.outputs = [], [], {}, {}
        self.summary, self.masks, self.errors, self.logs, self.actions = "", [], [], {}, []
        self.workspace = self.runner_temp = self.root = None

    def calls_of(self, cmd, pattern=None):
        return [c for c in self.calls
                if c["cmd"] == cmd and (pattern is None or re.search(pattern, " ".join(c["argv"])))]

    def step(self, key):
        for s in self.steps:
            if key in (s["id"], s["name"]):
                return s
        raise KeyError(key)

    def read(self, rel):
        return (Path(self.root) / rel).read_text()

    def as_dict(self):
        return {k: v for k, v in vars(self).items()}


def parse_kv_file(path):
    """GITHUB_ENV / GITHUB_OUTPUT: `K=V` lines and `K<<DELIM` ... `DELIM` blocks."""
    out, lines = {}, Path(path).read_text().split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        i += 1
        m = re.match(r"^([^=<]+)<<(.+)$", line)
        if m:
            body = []
            while i < len(lines) and lines[i] != m.group(2):
                body.append(lines[i])
                i += 1
            i += 1
            out[m.group(1)] = "\n".join(body)
        elif "=" in line:
            k, _, v = line.partition("=")
            out[k] = v
    return out


def load_workflow(workflow):
    text = str(workflow)
    if "\n" not in text and Path(text).is_file():
        text = Path(text).read_text()
    return yaml.safe_load(text) or {}


_WRAPPER_DIRS = {}
_WRAPPER_LOCK = threading.Lock()


def wrapper_dir(cmds):
    """One directory of stub wrappers shared by every run in this process. A wrapper finds its run's
    state through HARNESS_PORT, so it is the same file for every scenario: a fresh executable per run
    costs the OS a first-exec check each, which serialised whole suites."""
    key = tuple(sorted(cmds))
    with _WRAPPER_LOCK:
        if key not in _WRAPPER_DIRS:
            d = Path(tempfile.mkdtemp(prefix="preview-harness-bin-"))
            atexit.register(shutil.rmtree, d, ignore_errors=True)
            for cmd in key:
                wrapper = d / cmd
                wrapper.write_text(WRAPPER % cmd)
                wrapper.chmod(0o755)
            _WRAPPER_DIRS[key] = d
        return _WRAPPER_DIRS[key]


def run_step(script, workspace, env, hang_guard):
    """-> (returncode, output). The guard kills the whole process group of a step that outlives it."""
    proc = subprocess.Popen(["bash", "--noprofile", "--norc", "-eo", "pipefail", str(script)], cwd=workspace, env=env,
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                            start_new_session=True)
    try:
        out, _ = proc.communicate(timeout=hang_guard)
        return proc.returncode, out
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        out, _ = proc.communicate()
        return 124, out + "harness: step hung past the hang guard\n"


def run_job(workflow, job, scenario=None, workdir=None):
    scenario = scenario or {}
    wf = load_workflow(workflow)
    spec = (wf.get("jobs") or {})[job]
    root = Path(workdir or tempfile.mkdtemp(prefix="preview-harness-"))
    root.mkdir(parents=True, exist_ok=True)
    workspace, temp = root / "workspace", root / "runner-temp"
    for d in (workspace, temp):
        d.mkdir(parents=True, exist_ok=True)
    res = Result()
    res.root, res.workspace, res.runner_temp = str(root), str(workspace), str(temp)

    for rel, content in (scenario.get("files") or {}).items():
        target = workspace / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(content) if isinstance(content, (dict, list)) else content)

    stubs = {c: [] for c in DEFAULT_STUBS}
    stubs.update(scenario.get("stubs") or {})
    bindir = wrapper_dir(stubs)
    server = StubServer(stubs)
    try:
        return _run_steps(workflow, job, scenario, wf, spec, root, (workspace, temp), res, stubs, server, bindir)
    finally:
        server.close()


def _run_steps(workflow, job, scenario, wf, spec, root, dirs, res, stubs, server, bindir):
    workspace, temp = dirs

    contexts = {k: dict(v) if isinstance(v, dict) else v for k, v in (scenario.get("context") or {}).items()}
    contexts.setdefault("github", {})["workspace"] = str(workspace)
    contexts.setdefault("runner", {}).setdefault("temp", str(temp))
    contexts.setdefault("vars", {})
    contexts.setdefault("secrets", {})
    contexts["env"] = {}
    contexts["steps"] = {}
    ev = Env(contexts, scenario.get("expr") or {}, cancelled=bool(scenario.get("cancelled")))

    res.group = None
    conc = spec.get("concurrency")
    if isinstance(conc, dict) and "group" in conc:
        res.group = interpolate(conc["group"], ev)
    if "if" in spec and not eval_condition(spec["if"], ev):
        res.job_skipped = True
        return res

    github_env, base_env = {}, {"PATH": "%s:%s" % (bindir, os.environ.get("PATH", "")),
                                "HOME": str(root / "home"), "LANG": "C.UTF-8", "HARNESS_PORT": str(server.port)}
    (root / "home").mkdir(exist_ok=True)
    base_env.update({k: str(v) for k, v in (scenario.get("env") or {}).items()})
    scoped = {}
    for scope in (wf.get("env"), spec.get("env")):
        scoped.update({k: interpolate(v, ev) for k, v in (scope or {}).items()})

    for index, step in enumerate(spec.get("steps") or []):
        sid, name = step.get("id", ""), step.get("name") or step.get("id") or ("step %d" % (index + 1))
        rec = {"id": sid, "name": name, "uses": step.get("uses"), "ran": False, "rc": None, "reason": ""}
        res.steps.append(rec)
        ev.contexts["env"] = {**scoped, **github_env}
        if not eval_condition(step.get("if"), ev):
            rec["reason"] = "if is false"
            continue
        if "uses" in step:
            rec.update(ran=True, rc=0)
            with_resolved = {k: interpolate(v, ev) for k, v in (step.get("with") or {}).items()}
            res.actions.append({"uses": step["uses"], "with": with_resolved})
            if sid:
                ev.contexts["steps"][sid] = {"outputs": dict((scenario.get("action_outputs") or {}).get(sid, {})),
                                              "outcome": "success", "conclusion": "success"}
                res.outputs[sid] = dict(ev.contexts["steps"][sid]["outputs"])
            continue
        step_env = {k: interpolate(v, ev) for k, v in (step.get("env") or {}).items()}
        env = {**base_env, **scoped, **github_env, **step_env}
        files = {n: root / ("gh_" + n.lower()) for n in ("env", "output", "step_summary")}
        for f in files.values():
            f.write_text("")
        env.update(GITHUB_ENV=str(files["env"]), GITHUB_OUTPUT=str(files["output"]),
                   GITHUB_STEP_SUMMARY=str(files["step_summary"]), GITHUB_WORKSPACE=str(workspace),
                   RUNNER_TEMP=str(temp), HARNESS_STEP=name)
        script = root / ("step-%d.sh" % index)
        script.write_text(str(step.get("run", "")))
        server.begin_step(env, scenario.get("max_calls", DEFAULT_MAX_CALLS))
        rc, out = run_step(script, workspace, env, scenario.get("hang_guard", DEFAULT_HANG_GUARD))
        if rc == 0 and server.exhausted:  # a loop that tests a stub's status must not end this step green
            rc, out = 124, out + "harness: the step ran past the stub call budget\n"
        rec.update(ran=True, rc=rc)
        res.logs[name] = out
        res.masks += re.findall(r"^::add-mask::(.*)$", out, re.M)
        res.errors += re.findall(r"^::error::(.*)$", out, re.M)
        github_env.update(parse_kv_file(files["env"]))
        outs = parse_kv_file(files["output"])
        res.summary += files["step_summary"].read_text()
        if sid:
            ev.contexts["steps"][sid] = {"outputs": outs, "outcome": "success" if rc == 0 else "failure",
                                          "conclusion": "success" if rc == 0 else "failure"}
            res.outputs[sid] = outs
        if rc != 0:
            ev.failed, res.ok = True, False

    res.env = dict(github_env)
    res.calls = list(server.calls)
    return res


def main(argv):
    if len(argv) != 4:
        sys.stderr.write("usage: preview-harness.py WORKFLOW JOB SCENARIO.json\n")
        return 2
    scenario = json.loads(Path(argv[3]).read_text())
    res = run_job(argv[1], argv[2], scenario)
    print(json.dumps(res.as_dict(), indent=2))
    shutil.rmtree(res.root, ignore_errors=True)
    return 0 if res.ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
