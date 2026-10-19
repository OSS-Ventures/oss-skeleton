"""The optional `preview` block of .skeleton/project.json: validated, never rendered.

Loaded by `.skeleton/render` from its own directory, which hands over the helpers
this module shares with the rest of the schema through `bind` — one derivation of
a refusal's shape, never a second copy here.
"""
import re

_fail = _check_text = _require_object = _require_list = _refuse_unknown = _check_segments = None


def bind(host):
    """Take the renderer's shared helpers; called once, before `validate_preview`."""
    global _fail, _check_text, _require_object, _require_list, _refuse_unknown, _check_segments
    _fail = host["_fail"]
    _check_text = host["check_text"]
    _require_object = host["_require_object"]
    _require_list = host["_require_list"]
    _refuse_unknown = host["_refuse_unknown"]
    _check_segments = host["_check_segments"]


PREVIEW_KEYS = ("neon", "env", "services", "max_concurrent", "data")
# Mirror: the deploy's jq in .github/workflows/preview-deploy.yml enforces the same modes and the same
# public-service refusal; preview-workflows.test.sh drives it. docs/previews.md § Copy-staging data: an accepted risk.
DATA_DEMO = "demo"
DATA_COPY_STAGING = "copy-staging"
DATA_MODES = (DATA_DEMO, DATA_COPY_STAGING)
NEON_KEYS = ("project_id", "base_branch", "database", "role", "database_url_env", "direct_url_env")
NEON_REQUIRED = ("project_id", "base_branch", "database", "role")
SERVICE_KEYS = ("name", "context", "dockerfile", "target", "port", "public", "database", "env", "secrets",
                "url_env", "self_url_env", "url_build_args", "max_instances", "cpu", "memory")
SERVICE_REQUIRED = ("name", "context")
NEON_PROJECT_RE = re.compile(r"[a-z0-9-]{1,60}")
NEON_BRANCH_RE = re.compile(r"[A-Za-z0-9._-]{1,63}")
NEON_BRANCH_RESERVED_PREFIX = "preview/"
SQL_NAME_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,62}")
ENV_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]{0,127}")
SERVICE_NAME_RE = re.compile(r"[a-z][a-z0-9]*(-[a-z0-9]+)*")
SERVICE_NAME_MAX = 30
SERVICE_NAME_RESERVED_SEGMENT = "pr"
# name + "-pr-" + up to seven digits of a pull-request number must stay inside the Cloud Run name budget.
SERVICE_NAME_BUDGET = 49
SERVICE_NAME_SUFFIX = len("-pr-") + 7
assert SERVICE_NAME_MAX + SERVICE_NAME_SUFFIX <= SERVICE_NAME_BUDGET, "SERVICE_NAME_MAX must fit SERVICE_NAME_BUDGET"
BUILD_TARGET_RE = re.compile(r"[A-Za-z][A-Za-z0-9_.-]{0,127}")
SECRET_ID_RE = re.compile(r"preview-[a-z0-9-]{1,240}")
# Cloud Run memory bounds per CPU, in MiB (docs.cloud.google.com/run/docs/configuring/services/memory-limits).
# Mirror: the `memok` table in .github/workflows/preview-deploy.yml enforces the same rule at deploy time;
# preview-workflows.test.sh holds the two tables equal. A change here moves there.
CPU_MEMORY_MIB = {"1": (512, 4096), "2": (512, 8192), "4": (2048, 16384), "6": (4096, 24576), "8": (4096, 32768)}
DEFAULT_CPU = "1"
DEFAULT_MEMORY = "512Mi"
MEMORY_RE = re.compile(r"[1-9][0-9]{0,4}Mi|[1-9][0-9]?Gi")
SECRET_LOOKING_RE = re.compile(r"SECRET|PASS|DSN|TOKEN|PRIVATE|CREDENTIAL|API_KEY", re.IGNORECASE)
RESERVED_ENV = ("PORT", "K_SERVICE", "K_REVISION", "K_CONFIGURATION", "PREVIEW_PR")
DEFAULT_DATABASE_URL_ENV = "DATABASE_URL"
PORT_MAX = 65535
MAX_SERVICES = 8
MAX_INSTANCES_MAX = 5
MAX_CONCURRENT_MAX = 20
HEADING_MARK = "##"
ENV_NAME_RULE = "an environment name is [A-Za-z_][A-Za-z0-9_]{0,127}"


def _preview_text(value, path, where, allow_empty=False):
    _check_text(value, path, where, allow_empty=allow_empty)
    if HEADING_MARK in value:
        _fail(path, where, "`%s` is refused: a value is rendered into a comment, where it would open a "
              "heading, and joined into gcloud's `^##^`-delimited env list" % HEADING_MARK)
    return value


def _preview_match(value, regex, path, where, rule):
    _preview_text(value, path, where)
    if not regex.fullmatch(value):
        _fail(path, where, "%r is refused: %s" % (value, rule))
    return value


def _preview_env_name(value, path, where):
    _preview_match(value, ENV_RE, path, where, ENV_NAME_RULE)
    if value in RESERVED_ENV:
        _fail(path, where, "`%s` is reserved (%s): the platform or the deploy sets it" % (value, ", ".join(RESERVED_ENV)))
    return value


def _preview_int(value, low, high, path, where):
    if type(value) is not int:
        _fail(path, where, "must be an integer")
    if not low <= value <= high:
        _fail(path, where, "must be between %d and %d" % (low, high))
    return value


def _preview_bool(value, path, where):
    if type(value) is not bool:
        _fail(path, where, "must be a boolean")
    return value


def _preview_relative(value, path, where, field, allow_dot=False):
    """A repo-relative path in canonical form; `.` is the repository root, allowed for `context` only."""
    _preview_text(value, path, where)
    if value.startswith("/"):
        _fail(path, where, "`%s` must be relative: no leading `/`" % field)
    if value.startswith("-"):
        _fail(path, where, "`%s` %r is refused: a leading `-` would read as an option" % (field, value))
    if value.startswith("./"):
        _fail(path, where, "`%s` %r is refused: write the canonical path, no leading `./`" % (field, value))
    if not (allow_dot and value == "."):
        _check_segments(value, path, where, field)
    return value


def _preview_literals(literals, path, where):
    """A literal map: names are env names, never secret-looking, values public text."""
    _require_object(literals, path, where)
    for key in sorted(literals):
        at = "%s.%s" % (where, key)
        _preview_env_name(key, path, at)
        if SECRET_LOOKING_RE.search(key):
            _fail(path, at, "`%s` looks like a secret: a literal is public repo data, use `secrets`" % key)
        value = _preview_text(literals[key], path, at, allow_empty=True)
        if value.endswith(HEADING_MARK[0]):
            _fail(path, at, "a value ending in `#` is refused: it is joined into gcloud's `^##^`-delimited "
                            "env list, where the trailing `#` would form a `##` separator")
    return literals


def database_env_names(neon):
    """The names a `database: true` service receives, the pooled one first."""
    names = [neon.get("database_url_env", DEFAULT_DATABASE_URL_ENV)]
    if "direct_url_env" in neon:
        names.append(neon["direct_url_env"])
    return tuple(names)


def _validate_neon(neon, path):
    where = "preview.neon"
    _require_object(neon, path, where)
    _refuse_unknown(neon, NEON_KEYS, path, where)
    for key in NEON_REQUIRED:
        if key not in neon:
            _fail(path, where, "`%s` is required" % key)
    _preview_match(neon["project_id"], NEON_PROJECT_RE, path, where + ".project_id", "[a-z0-9-]{1,60}")
    branch = _preview_text(neon["base_branch"], path, where + ".base_branch")
    if branch.startswith(NEON_BRANCH_RESERVED_PREFIX):
        _fail(path, where + ".base_branch", "%r is refused: `%s` names the branches a pull request owns"
              % (branch, NEON_BRANCH_RESERVED_PREFIX))
    if branch.startswith("-"):
        _fail(path, where + ".base_branch", "%r is refused: a leading `-` would read as an option" % branch)
    if not branch.strip("."):
        _fail(path, where + ".base_branch", "%r is refused: a dot-only name is not a branch name" % branch)
    _preview_match(branch, NEON_BRANCH_RE, path, where + ".base_branch", "[A-Za-z0-9._-]{1,63}")
    for key in ("database", "role"):
        _preview_match(neon[key], SQL_NAME_RE, path, "%s.%s" % (where, key), "[A-Za-z_][A-Za-z0-9_]{0,62}")
    for key in ("database_url_env", "direct_url_env"):
        if key in neon:
            _preview_env_name(neon[key], path, "%s.%s" % (where, key))
    if neon.get("direct_url_env") == neon.get("database_url_env", DEFAULT_DATABASE_URL_ENV):
        _fail(path, where + ".direct_url_env", "must differ from `database_url_env`: one name, one value")
    return neon


def _validate_service_name(name, names, path, where):
    _preview_match(name, SERVICE_NAME_RE, path, where, "a service name is lowercase words joined by `-`")
    if len(name) > SERVICE_NAME_MAX:
        _fail(path, where, "%r is refused: at most %d characters" % (name, SERVICE_NAME_MAX))
    if SERVICE_NAME_RESERVED_SEGMENT in name.split("-"):
        _fail(path, where, "%r is refused: a `%s` segment would read as the pull-request suffix"
              % (name, SERVICE_NAME_RESERVED_SEGMENT))
    if name in names:
        _fail(path, where, "%r is refused: service names are unique" % name)


def _validate_service_fields(service, path, where):
    for key in ("context", "dockerfile"):
        if key in service:
            _preview_relative(service[key], path, "%s.%s" % (where, key), key, allow_dot=key == "context")
    if "target" in service:
        _preview_match(service["target"], BUILD_TARGET_RE, path, where + ".target", "a build stage name")
    if "port" in service:
        _preview_int(service["port"], 1, PORT_MAX, path, where + ".port")
    for key in ("public", "database"):
        if key in service:
            _preview_bool(service[key], path, "%s.%s" % (where, key))
    if "max_instances" in service:
        _preview_int(service["max_instances"], 1, MAX_INSTANCES_MAX, path, where + ".max_instances")
    if "cpu" in service:
        _preview_text(service["cpu"], path, where + ".cpu")
        if service["cpu"] not in CPU_MEMORY_MIB:
            _fail(path, where + ".cpu", "%r is refused: cpu is one of %s" % (service["cpu"], ", ".join(CPU_MEMORY_MIB)))
    if "memory" in service:
        _preview_match(service["memory"], MEMORY_RE, path, where + ".memory", "memory is <n>Mi or <n>Gi")
    _validate_memory_for_cpu(service, path, where)


def _mib(memory):
    return int(memory[:-2]) * (1024 if memory.endswith("Gi") else 1)


def _validate_memory_for_cpu(service, path, where):
    """Effective values, so an absent field is checked at its default: cpu 8 alone is refused at 512Mi."""
    cpu = service.get("cpu", DEFAULT_CPU)
    memory = service.get("memory", DEFAULT_MEMORY)
    if cpu not in CPU_MEMORY_MIB or not MEMORY_RE.fullmatch(memory):
        return  # refused above, at its own field
    low, high = CPU_MEMORY_MIB[cpu]
    if not low <= _mib(memory) <= high:
        _fail(path, where + ".memory", "%r is refused: memory at cpu %s is %dMi to %dMi" % (memory, cpu, low, high))


def _validate_service_names(service, path, where):
    if "env" in service:
        _preview_literals(service["env"], path, where + ".env")
    secrets = service.get("secrets", {})
    _require_object(secrets, path, where + ".secrets")
    for key in sorted(secrets):
        at = "%s.secrets.%s" % (where, key)
        _preview_env_name(key, path, at)
        _preview_match(secrets[key], SECRET_ID_RE, path, at, "a secret id is `preview-` then [a-z0-9-]{1,240}")
    if "url_env" in service:
        _preview_env_name(service["url_env"], path, where + ".url_env")
    self_urls = service.get("self_url_env", [])
    _require_list(self_urls, path, where + ".self_url_env")
    for i, name in enumerate(self_urls):
        _preview_env_name(name, path, "%s.self_url_env[%d]" % (where, i))


def _validate_build_args(service, names, path, where):
    args = service.get("url_build_args", {})
    _require_object(args, path, where + ".url_build_args")
    for key in sorted(args):
        at = "%s.url_build_args.%s" % (where, key)
        _preview_match(key, ENV_RE, path, at, "a build argument is [A-Za-z_][A-Za-z0-9_]{0,127}")
        target = _preview_text(args[key], path, at)
        if target not in names:
            _fail(path, at, "%r is not a listed service: a build argument takes the URL of a service in `services`"
                  % target)


def _service_env_sources(service, where, state):
    """Every (name, source) a service ends up with, in the order they are laid down."""
    sources = [(name, "preview.env") for name in state["literals"]]
    sources += [(name, where + ".env") for name in service.get("env", {})]
    sources += [(name, where + ".secrets") for name in service.get("secrets", {})]
    sources += [(name, where + ".self_url_env") for name in service.get("self_url_env", [])]
    if service.get("database"):
        sources += [(name, "`database: true`") for name in database_env_names(state["neon"])]
    return sources + state["urls"]


def _check_unique_env(sources, path, where):
    seen = {}
    for name, source in sources:
        if name in seen:
            _fail(path, where, "env name `%s` is set by both %s and %s: names are unique per service, "
                               "and no source takes precedence" % (name, seen[name], source))
        seen[name] = source


def _validate_service(raw, index, state, path):
    where = "preview.services[%d]" % index
    _require_object(raw, path, where)
    _refuse_unknown(raw, SERVICE_KEYS, path, where)
    for key in SERVICE_REQUIRED:
        if key not in raw:
            _fail(path, where, "`%s` is required" % key)
    _validate_service_name(raw["name"], state["names"], path, where + ".name")
    _validate_service_fields(raw, path, where)
    _validate_service_names(raw, path, where)
    _validate_build_args(raw, state["all_names"], path, where)
    _check_unique_env(_service_env_sources(raw, where, state), path, where)
    url_env = raw.get("url_env")
    if url_env is not None:
        if any(name == url_env for name, _ in state["urls"]):
            _fail(path, where + ".url_env", "env name `%s` is exported by an earlier service already" % url_env)
        state["urls"].append((url_env, "the `url_env` of `%s`" % raw["name"]))
    state["names"].add(raw["name"])


def _listed_service_names(services):
    """Read ahead so a build argument may name a later service; the per-service pass refuses a bad name."""
    return frozenset(s["name"] for s in services if isinstance(s, dict) and isinstance(s.get("name"), str))


def _validate_data(data, path):
    where = "preview.data"
    if type(data) is not str:
        _fail(path, where, "must be a string")
    if data not in DATA_MODES:
        _fail(path, where, "%r is refused: data is one of %s" % (data, ", ".join(DATA_MODES)))
    return data


def _refuse_public_services(services, path):
    """Hygiene only, and only while the config says copy-staging: it protects nothing from the PR's own code."""
    for index, service in enumerate(services):
        if service.get("public") is True:
            _fail(path, "preview.services[%d].public" % index,
                  "a public service is refused while preview.data is copy-staging. "
                  "This is hygiene, not protection: the pull request's own code still reads the data "
                  "(docs/previews.md § Copy-staging data: an accepted risk)")


def validate_preview(preview, path):
    _require_object(preview, path, "preview")
    _refuse_unknown(preview, PREVIEW_KEYS, path, "preview")
    for key in ("neon", "env", "services"):
        if key not in preview:
            _fail(path, "preview", "`%s` is required" % key)
    neon = _validate_neon(preview["neon"], path)
    literals = _preview_literals(preview["env"], path, "preview.env")
    services = preview["services"]
    _require_list(services, path, "preview.services")
    if not 1 <= len(services) <= MAX_SERVICES:
        _fail(path, "preview.services", "must hold between 1 and %d services" % MAX_SERVICES)
    data = _validate_data(preview.get("data", DATA_DEMO), path)
    state = {"neon": neon, "literals": tuple(literals), "urls": [], "names": set(),
             "all_names": _listed_service_names(services)}
    for index, raw in enumerate(services):
        _validate_service(raw, index, state, path)
    if data == DATA_COPY_STAGING:
        _refuse_public_services(services, path)
    if "max_concurrent" in preview:
        _preview_int(preview["max_concurrent"], 1, MAX_CONCURRENT_MAX, path, "preview.max_concurrent")
