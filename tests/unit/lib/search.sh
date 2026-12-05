# shellcheck shell=bash
# Sourced by tests/unit/*.sh: a search whose result an assertion compares.
# In a command substitution the exit status of find is lost, and a search
# that failed (a directory that is missing or could not be read) would pass
# for one that found fewer entries, or none (#169, #194). The pre-commit hook
# no-find-in-command-substitution refuses that form in tests/unit/ as in the
# image's scripts; an assertion reads a search through these two instead.

# searched ARGS...: runs find with ARGS. Prints what it found when it
# succeeds; when it fails, only the line "<the search failed: find exited N>"
# (what it printed before is dropped, so that no listing or count of it can
# match what the case expects), and returns its status. A pipe after it
# (sort, paste) passes that line on, and the case fails.
searched() {
    local out rc=0
    out=$(mktemp) || return 1
    find "$@" >"$out" || rc=$?
    if [ "$rc" = 0 ]; then
        cat "$out"
    else
        printf '<the search failed: find exited %s>\n' "$rc"
    fi
    rm -f -- "$out"
    return "$rc"
}

# search_count ARGS...: how many lines find with ARGS printed, or the line of
# searched when it failed. A count is read through this, not by piping
# searched into wc, which would count that line as an entry.
search_count() {
    local got
    got=$(searched "$@") || { printf '%s\n' "$got"; return 1; }
    if [ -z "$got" ]; then
        echo 0
    else
        printf '%s\n' "$got" | wc -l
    fi
}
