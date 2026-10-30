# Reads the rule database `make -pq` prints for the including Makefile, on
# stdin, and answers for the PARALLEL words in `want` (skeleton.mk's RULE_SCAN):
#   U:name  a target whose own recipe is a placeholder (`$(call todo,`);
#   T:word  a PARALLEL word whose recipe, or one its prerequisites reach, is;
#   S:word  a `want` word with a rule: a recipe or a prerequisite;
#   G:word  a `want` word that is phony (a prerequisite of .PHONY) and has no
#           rule: a ghost, which `make all` passes over with "Nothing to be
#           done". make skips the implicit-rule search for a phony name, so
#           this is certain; any other name with no rule is left to make.
# The verdicts are exact for the rule database as scanned with the goal `:`. A
# Makefile whose rules depend on MAKECMDGOALS or MAKELEVEL can differ in the
# gate's own sub-make; scanning with MAKECMDGOALS=': $(PARALLEL)' would narrow
# that, and is not done.
#
# The database, in its `# Files` section, holds one block per name, ended by a
# blank line: a `name:` or `name::` header with the prerequisites after it,
# `#` lines, then the recipe, unexpanded and indented, so a placeholder
# still reads `$(call todo,`. A header holding `=` is a target-specific
# variable, which make 4 prints at column 0, never a rule.
# POSIX awk only: it runs under BWK awk (macOS), mawk and gawk.

BEGIN { n = split(want, words, " ") }
/^# Files/ { on = 1; next }
/^# (VPATH|Finished|finished)/ { on = 0 }
!on { next }
/^$/ { t = ""; rec = 0; next }
# The comment that marks a recipe (`commands to execute` on make 3.81, `recipe
# to execute` on 4.x): every line after it is recipe text, whatever starts it
# (a tab, or the .RECIPEPREFIX of make 4).
/^#  (commands|recipe) to execute/ { rec = (t != ""); next }
/^#/ { next }
rec { recipe[t] = 1; if ($0 ~ /\$[({]call todo,/) todo[t] = 1; next }
{
    i = index($0, ":")
    if (i < 2) { t = ""; next }
    rest = substr($0, i + 1)
    if (substr(rest, 1, 1) == ":") rest = substr(rest, 2)
    if (rest ~ /=/) { t = ""; next }
    t = substr($0, 1, i - 1)
    seen[t] = 1
    gsub(/\|/, " ", rest)
    deps[t] = deps[t] " " rest
}
END {
    # A placeholder reached through prerequisites, iterated to a fixed point,
    # which a prerequisite cycle cannot prevent: each pass only ever adds.
    for (k in seen) reach[k] = (k in todo)
    changed = 1
    while (changed) {
        changed = 0
        for (k in seen) {
            m = split(deps[k], d, " ")
            for (j = 1; j <= m; j++) {
                p = d[j]
                if ((p in seen) && reach[p] && !reach[k]) { reach[k] = 1; changed = 1 }
            }
        }
    }
    for (k in todo) print "U:" k
    for (j = 1; j <= n; j++) {
        if ((words[j] in seen) && reach[words[j]]) print "T:" words[j]
        if ((words[j] in recipe) || deps[words[j]] ~ /[^ ]/) print "S:" words[j]
        else if (index(" " deps[".PHONY"] " ", " " words[j] " ")) print "G:" words[j]
    }
}
