#!/usr/bin/env python3
"""Deterministic helper for the debate skill (Python 3 standard library only).

It owns every guarantee that must not depend on a model following prose: argument
parsing, run directories, anonymised packets, schema validation, the frozen vote,
the decision rule and the terminal state. Every subcommand prints one JSON object
on stdout; an error prints `error: <why>` on stderr and exits 2.
Subcommands: init, plan, packet, ingest, tally, decide, finish.
This file is the entry point only: the logic lives in the debate_*.py modules beside it.
"""
import argparse
import sys

from debate_core import DebateError
from debate_decide import cmd_decide
from debate_finish import cmd_finish
from debate_ingest import cmd_ingest
from debate_packets import cmd_packet
from debate_plan import cmd_init, cmd_plan
from debate_tally import cmd_tally


class QuietParser(argparse.ArgumentParser):
    """Raise DebateError instead of printing usage and calling sys.exit."""

    def error(self, message):
        raise DebateError(message)


def build_parser():
    parser = QuietParser(prog="debate.py", description=__doc__)
    sub = parser.add_subparsers(dest="cmd", parser_class=QuietParser)

    def add(name):
        p = sub.add_parser(name)
        p.add_argument("--run", required=True)
        return p
    plan = add("plan")
    plan.add_argument("--confirm", action="store_true")
    packet = add("packet")
    packet.add_argument("--role", required=True)
    packet.add_argument("--reader", required=True)
    packet.add_argument("--brief", action="store_true")
    packet.add_argument("--round", type=int, default=0)
    packet.add_argument("--order")
    packet.add_argument("--own")
    packet.add_argument("--vendor")
    packet.add_argument("--include", nargs="*", default=[])
    packet.add_argument("--claims", action="append", default=[])
    ingest = add("ingest")
    ingest.add_argument("--kind", required=True)
    ingest.add_argument("--file", required=True)
    for flag in ("id", "author", "model", "vendor", "revises", "reader", "packet"):
        ingest.add_argument(f"--{flag}")
    add("tally").add_argument("--clusters", required=True)
    add("decide")
    add("finish").add_argument("--aborted")
    return parser


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    try:
        if not argv:
            raise DebateError("usage: debate.py <init|plan|packet|ingest|tally|decide|finish> ...")
        if argv[0] == "init":
            cmd_init(argv[1:])
            return 0
        args = build_parser().parse_args(argv)
        handlers = {"plan": cmd_plan, "packet": cmd_packet, "ingest": cmd_ingest,
                    "tally": cmd_tally, "decide": cmd_decide, "finish": cmd_finish}
        if args.cmd not in handlers:
            raise DebateError(f"unknown subcommand: {argv[0]}")
        handlers[args.cmd](args)
        return 0
    except DebateError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2
    except (OSError, ValueError, TypeError, KeyError, AttributeError) as exc:  # malformed run or input files
        print(f"error: malformed input or run file: {type(exc).__name__}: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
