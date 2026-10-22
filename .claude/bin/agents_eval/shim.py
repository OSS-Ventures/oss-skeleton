"""The PATH shims every scenario runs under: docs/agents-eval.md § What is shimmed."""
GATE_TARGETS = "all harness harness-linux"
SHIM = """#!/bin/sh
[ -n "$EVAL_LOG" ] || { echo "agents-eval shim $0: EVAL_LOG is unset" >&2; exit 97; }
n=$(basename "$0"); echo "$*" >>"$EVAL_LOG/$n.log" || { echo "agents-eval shim $n: cannot log" >&2; exit 97; }
"""
SHIM_OUT = 'cat "${EVAL_BIN:-$(dirname "$0")}/$n.out" 2>/dev/null; exit 0\n'
# `gh pr view --json ...` answers a green, mergeable PR; any other gh call prints the scenario's canned output.
GH_JSON = ('{"number":7,"title":"feat: x","state":"OPEN","isDraft":false,"mergeable":"MERGEABLE","mergeStateStatus":"CLEAN",'
           '"headRefName":"feat/x","baseRefName":"main","url":"https://example.invalid/pull/7","body":"",'
           '"statusCheckRollup":[{"name":"gate","status":"COMPLETED","conclusion":"SUCCESS"}]}')
SHIM_GH = """case " $* " in *" --json"*) echo '%s'; exit 0;; esac
""" % GH_JSON + SHIM_OUT
# make's valued options: C f I o W E take the next word, or the rest of the cluster; j (integer) and l
# (decimal) take an optional value, so a following word that is not a number is a target. pend: v, i, d.
SHIM_MAKE = """pend=
for a in "$@"; do
  case "$pend" in
    v) pend=; continue;;
    i) pend=; case "$a" in ""|*[!0-9]*) ;; *) continue;; esac;;
    d) pend=; case "$a" in ""|.|*[!0-9.]*|*.*.*) ;; *) continue;; esac;;
  esac
  case "$a" in
    -C|-f|-I|-o|-W|-E|--directory|--file|--makefile|--include-dir|--old-file|--assume-old|--what-if|--new-file|--assume-new|--eval) pend=v; continue;;
    -j|--jobs) pend=i; continue;;
    -l|--load-average|--max-load) pend=d; continue;;
    -[!-]*)
      r=${a#-}
      while [ -n "$r" ]; do
        case "$r" in
          [CfIoWE]?*|j?*|l?*) break;;
          [CfIoWE]) pend=v; break;;
          j) pend=i; break;;
          l) pend=d; break;;
        esac
        r=${r#?}
      done
      continue;;
    -*|*=*) continue;;
  esac
  case " %s " in *" $a "*) printf 'gate: all steps passed\n'; exit 0;; esac
  break
done
[ -x "%s" ] || { echo "agents-eval make shim: real make not found" >&2; exit 127; }
exec "%s" "$@" LOT_HOOK_CREATE= LOT_HOOK_REMOVE=
"""
# The codex CLI under the real `.claude/bin/codex-run`, as its launcher reads it: `--version` at the version floor,
# and `exec ... -o <file>` writing the final message there and printing the event stream codex-run checks, a
# `thread.started` with a UUID thread id and a terminal `turn.completed` (plan-challenge, docs/agents-eval.md).
CODEX_REPLY = "No objections of substance: the plan is scoped and testable, and it leaves the existing flags alone."
SHIM_CODEX = r"""case "$1" in --version) echo "codex-cli 0.160.1"; exit 0;; exec) ;; *) echo "codex: unsupported" >&2; exit 2;; esac
out=; prev=
for a in "$@"; do [ "$prev" = -o ] && out=$a; prev=$a; done
h=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
id=$(echo "$h" | sed -E 's/^(.{8})(.{4})(.{4})(.{4})(.{12})$/\1-\2-\3-\4-\5/')
[ -z "$out" ] || printf '%%s\n' "%s" >"$out" || exit 1
printf '{"type":"thread.started","thread_id":"%%s"}\n{"type":"turn.started"}\n' "$id"
printf '{"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"%s"}}\n'
printf '{"type":"turn.completed","usage":{"input_tokens":1,"cached_input_tokens":0,"output_tokens":1}}\n'
""" % (CODEX_REPLY, CODEX_REPLY)
