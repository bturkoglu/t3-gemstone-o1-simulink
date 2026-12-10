#!/usr/bin/env bash
# Builds and runs the C tests in this folder that need no board (Linux or macOS). Such a test starts with the line
#   /* uses: <drivers in toolbox/src> [linux] [arg=dir | arg=<word>]
# "linux": Linux only. "arg=dir": gets an empty folder as its argument; "arg=<word>": gets that word. A test returns 0
# on success and 77 when it cannot run here (skipped). Files without that line are board tests and are not run.
# Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$here/../../toolbox/src"
out="$(mktemp -d)"
fails=0
for t in "$here"/*.c; do
    first="$(head -1 "$t")"
    case "$first" in "/* uses:"*) ;; *) continue ;; esac
    name="$(basename "$t" .c)"
    files=""; arg=""; linux=0
    for w in ${first#"/* uses:"}; do
        case "$w" in
            *.c) files="$files $src/$w" ;;
            linux) linux=1 ;;
            arg=dir) mkdir -p "$out/$name.d"; arg="$out/$name.d" ;;
            arg=*) arg="${w#arg=}" ;;
        esac
    done
    if [ "$linux" = 1 ] && [ "$(uname -s)" != Linux ]; then echo "SKIP $name (Linux only)"; continue; fi
    # shellcheck disable=SC2086
    if ! cc -std=gnu11 -O2 -Wall -Wextra -I "$src" "$t" $files -o "$out/$name" -lm -lutil 2>/dev/null \
       && ! cc -std=gnu11 -O2 -Wall -Wextra -I "$src" "$t" $files -o "$out/$name" -lm; then   # macOS has no -lutil
        echo "FAIL $name (does not compile; a missing header means a missing -dev package)"
        fails=$((fails + 1))
        continue
    fi
    set +e
    if [ -n "$arg" ]; then "$out/$name" "$arg"; else "$out/$name"; fi
    rc=$?
    set -e
    case "$rc" in
        0) echo "PASS $name" ;;
        77) echo "SKIP $name" ;;
        *) echo "FAIL $name (exit $rc)"; fails=$((fails + 1)) ;;
    esac
done
exit "$fails"
