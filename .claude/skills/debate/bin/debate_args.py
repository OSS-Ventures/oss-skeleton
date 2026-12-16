"""Command-line parsing of the skill invocation: effort, topic and the --file topic source."""
from pathlib import Path

from debate_core import DEFAULT_EFFORT, DebateError, EFFORT_LEVELS, MAX_TOPIC_BYTES


def read_topic_file(raw_path):
    path = Path(raw_path)
    if not path.is_file():
        raise DebateError(f"--file is not a regular file: {raw_path}")
    if path.stat().st_size > MAX_TOPIC_BYTES:
        raise DebateError(f"--file exceeds {MAX_TOPIC_BYTES} bytes: {raw_path}")
    try:
        return path.read_text(encoding="utf-8")
    except UnicodeDecodeError:
        raise DebateError(f"--file is not valid UTF-8: {raw_path}")


def parse_invocation(argv):
    """`[--effort L] [--file PATH] [--] topic...` -> {effort, topic}; `--` ends flags."""
    effort, file_path, rest, i = DEFAULT_EFFORT, None, [], 0
    while i < len(argv):
        token = argv[i]
        if token == "--":
            rest = argv[i + 1:]
            break
        if not token.startswith("--"):
            rest = argv[i:]
            break
        name, eq, inline = token.partition("=")
        if name not in ("--effort", "--file"):
            raise DebateError(f"unknown flag: {name}")
        if not eq:
            i += 1
            if i >= len(argv):
                raise DebateError(f"{name} needs a value")
            inline = argv[i]
        if name == "--effort":
            effort = inline
        else:
            file_path = inline
        i += 1
    if effort not in EFFORT_LEVELS:
        raise DebateError(f"effort must be one of {', '.join(EFFORT_LEVELS)}: {effort}")
    return {"effort": effort, "topic": resolve_topic(file_path, rest)}


def resolve_topic(file_path, rest):
    inline = " ".join(rest).strip()
    if file_path and inline:
        raise DebateError("give the topic inline or with --file, not both")
    topic = read_topic_file(file_path).strip() if file_path else inline
    if not topic:
        raise DebateError("empty topic")
    if len(topic.encode("utf-8")) > MAX_TOPIC_BYTES:
        raise DebateError(f"topic exceeds {MAX_TOPIC_BYTES} bytes")
    return topic

