#!/bin/bash
# The sync self-check is split into parts that run side by side (one HARNESS_SUITES
# entry each). This lists the parts and records their cases, so that a case line
# dropped, reworded or weakened in a move or an edit shows as a difference from
# .skeleton/sync-cases. What it checks is the case lines below, nothing deeper:
# the bodies of helpers, text inside heredocs and a changed helper definition are
# not recorded.
#   bash .skeleton/sync-parts.sh list    the part files, one per line
#   bash .skeleton/sync-parts.sh cases   every case, as logical lines, sorted
# A part is a file `.skeleton/sync*.test.sh` that sources sync.test.lib.sh.
#
# A "case" line is a logical line (physical lines are joined while a quote is
# still open or a backslash continues the line, so an assertion on a later line
# is part of the case; heredoc bodies are not read) that starts with `check`,
# `ok`, `nok`, a helper that emits cases (any function of a part or of the
# prelude whose body calls `check`, found here, not listed), or `for` (the loop
# lists that drive cases).
#
# It fails closed on bash it cannot lex: a file that ends inside a quote or a
# heredoc, or a column-0 line starting with a case word that a join swallowed,
# exits non-zero naming the file and line (a `$'it\'s'` string is the usual cause).
DIR=${SYNC_PARTS_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}

parts() { grep -lE '^source .*sync\.test\.lib\.sh' "$DIR"/sync*.test.sh | sort; }

# Names of the functions whose body calls check, one per line.
case_helpers() {
    awk '
        /^[A-Za-z_0-9]+\(\)[[:space:]]*\{/ { name = $0; sub(/\(\).*/, "", name); cur = name; body = $0; sub(/^[^{]*\{/, "", body)
            if (body ~ /(^|[^A-Za-z_0-9])check[[:space:]]/ && cur != "check") print cur
            if ($0 ~ /\}[[:space:]]*(#.*)?$/ && $0 !~ /\(\)[[:space:]]*\{[[:space:]]*$/) cur = ""
            next }
        cur != "" && /^\}/ { cur = ""; next }
        cur != "" && /(^|[^A-Za-z_0-9])check[[:space:]]/ { print cur }
    ' "$DIR"/sync*.test.sh "$DIR"/sync.test.lib.sh | sort -u
}

case "${1:-}" in
list) parts ;;
cases)
    helpers=$(case_helpers | paste -sd'|' -)
    all=""
    for f in $(parts); do
        out=$(awk -v helpers="$helpers" -v file="$(basename "$f")" '
            # q: the quote open at the end of the text scanned (one quote char or ""),
            # bs: a trailing backslash outside quotes, ar: parenthesis depth inside
            # (( )) where << is a shift, ptag: the heredoc tag found outside quotes.
            function scan(t,    i, c, n, prev, j, tg, ch) {
                n = length(t); prev = " "
                for (i = 1; i <= n; i++) {
                    c = substr(t, i, 1)
                    if (q == "\047") { if (c == "\047") q = ""; continue }
                    if (q == "\"") { if (c == "\\") i++; else if (c == "\"") q = ""; continue }
                    if (c == "\\") { if (i == n) bs = 1; i++; prev = "x"; continue }
                    if (c == "#" && prev ~ /[[:space:];]/) return
                    if (ar > 0) { if (c == "(") ar++; else if (c == ")") ar--; prev = c; continue }
                    if (c == "(" && substr(t, i + 1, 1) == "(") { ar = 2; i++; prev = c; continue }
                    if (c == "\047" || c == "\"") { q = c; prev = c; continue }
                    if (c == "<" && substr(t, i + 1, 1) == "<" && substr(t, i + 2, 1) != "<" && prev != "<") {
                        j = i + 2
                        if (substr(t, j, 1) == "-") j++
                        while (substr(t, j, 1) ~ /[[:space:]]/) j++
                        if (substr(t, j, 1) == "\\") j++
                        ch = substr(t, j, 1); if (ch == "\047" || ch == "\"") j++
                        tg = ""
                        while (substr(t, j, 1) ~ /[A-Za-z_0-9]/) { tg = tg substr(t, j, 1); j++ }
                        if ((ch == "\047" || ch == "\"") && substr(t, j, 1) == ch) j++
                        if (tg != "") ptag = tg
                        i = j - 1; prev = "x"; continue
                    }
                    prev = c
                }
            }
            function is_case(l) {
                return l ~ /^(check|ok|nok|for)[[:space:]]/ || (helpers != "" && l ~ ("^(" helpers ")[[:space:]]"))
            }
            function fail(msg) { print "sync-parts.sh: " file ":" msg > "/dev/stderr"; failed = 1; exit 1 }
            tag != "" { if ($0 ~ /^[[:space:]]*/ && stripped($0) == tag) tag = ""; next }
            function stripped(l) { sub(/^[[:space:]]+/, "", l); return l }
            {
                line = stripped($0)
                if (cmd != "" && is_case($0)) fail(NR ": a line starting with a case word was swallowed into the command begun at line " start " (a quote the scanner reads differently from bash?)")
                bs = 0; if (cmd == "") { start = NR; ptag = "" }
                scan(line)
                if (cmd == "") cmd = line; else cmd = cmd " " line
                if (bs && q == "") sub(/[[:space:]]*\\$/, "", cmd)
                if (q != "" || bs) next
                if (is_case(cmd)) print cmd
                cmd = ""; if (ptag != "") tag = ptag; ptag = ""
            }
            END { if (failed) exit 1
                  if (q != "" || tag != "" || cmd != "") { print "sync-parts.sh: " file ":" start ": the file ends inside an open quote or heredoc begun here" > "/dev/stderr"; exit 1 } }
        ' "$f") || exit 1
        all+="$out"$'\n'
    done
    printf '%s' "$all" | grep -v '^$' | LC_ALL=C sort
    ;;
*) echo "usage: sync-parts.sh list|cases" >&2; exit 2 ;;
esac
