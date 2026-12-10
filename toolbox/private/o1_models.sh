# o1_models.sh - board-side shell functions of o1board (find, start, list and stop Simulink programs on the O1).
#
# o1board sends this file, followed by one call, to the board as `ssh <board> sh -s` (POSIX sh; dash on Ubuntu).
# It reads /proc directly, so it needs neither ps nor pgrep. Variables set by o1board before this file:
#   O1_SUDO   "sudo -n" (or empty)
#
# A Simulink program built for the O1 is recognized by the text "o1_rt_main: running" in its executable (a message of
# src/o1_rt_main.c) and by the "<executable>.log" file next to it (every start path writes it). Its safe-stop guardian
# is a forked copy of it named "o1_safe" (src/o1_safe.c); it is never listed and never signaled.
#
# Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

# o1_alive PID: the process exists and is not a zombie
o1_alive() {
    [ -d "/proc/$1" ] || return 1
    ! grep -q '^State:[[:space:]]*Z' "/proc/$1/status" 2>/dev/null
}

# o1_exe_of PID: the program the process was started as (argv[0]), made absolute with the process's folder
o1_exe_of() {
    _e=$(head -c 4096 "/proc/$1/cmdline" 2>/dev/null | tr '\0' '\n' | head -n 1)
    case "$_e" in
        /*) ;;
        */*) _e="$(readlink "/proc/$1/cwd" 2>/dev/null)/$_e" ;;
        *) return 1 ;;
    esac
    printf '%s\n' "$_e"
}

# o1_list: one line per running Simulink program built for the O1:
#   O1M|pid|parent pid|user|start time (s since 1970)|policy|real-time priority|systemd unit|executable
o1_list() {
    _tck=$(getconf CLK_TCK 2>/dev/null || echo 100)
    _bt=$(awk '/^btime/ {print $2}' /proc/stat)
    for _d in /proc/[0-9]*; do
        _p=${_d#/proc/}
        { read -r _s < "$_d/stat"; } 2>/dev/null || continue
        set -- ${_s##*) }
        [ $# -ge 39 ] || continue
        [ "$_p" = 2 ] || [ "$2" = 2 ] && continue                      # kernel threads
        _pp=$2; _start=${20}; _prio=${38}; _pol=${39}
        { read -r _c < "$_d/comm"; } 2>/dev/null || continue
        [ "$_c" = o1_safe ] && continue                                 # safe-stop guardian
        _e=$(o1_exe_of "$_p") || continue
        [ -f "$_e" ] && [ -f "$_e.log" ] || continue
        grep -q -a -F 'o1_rt_main: running' "$_e" 2>/dev/null || continue
        _uid=$(awk '/^Uid:/ {print $2}' "$_d/status" 2>/dev/null)
        _usr=$(getent passwd "$_uid" | cut -d: -f1)
        _unit=$(grep -o 'o1-model-[A-Za-z0-9_]*\.service' "$_d/cgroup" 2>/dev/null | head -n 1)
        printf 'O1M|%s|%s|%s|%s|%s|%s|%s|%s\n' "$_p" "$_pp" "${_usr:-$_uid}" "$((_bt + _start / _tck))" \
            "$_pol" "$_prio" "$_unit" "$_e"
    done
}

# o1_find NAME FOLDER: the newest executable file called NAME under FOLDER
o1_find() {
    find "$2" -maxdepth 6 -type f -name "$1" -perm -u+x -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n 1 |
        cut -d' ' -f2-
}

# o1_kind EXE: "none" for other programs, else "o1" plus "extmode" (built with external mode: waits for Simulink)
# and "root" (built with a block that needs root, i.e. TIDL: restarts itself through sudo -n)
o1_kind() {
    grep -q -a -F 'o1_rt_main: running' "$1" 2>/dev/null || { echo none; return 0; }
    _k=o1
    grep -q -a -F 'external mode ready, waiting for Simulink' "$1" && _k="$_k extmode"
    grep -q -a -F 'needs root (TIDL)' "$1" && _k="$_k root"
    echo "$_k"
}

# o1_start EXE SECONDS: start EXE as a start from Simulink does (setcap for SCHED_FIFO and mlockall, output to
# EXE.log), in its own session so that it outlives this SSH connection; report whether it still runs after SECONDS
o1_start() {
    $O1_SUDO /usr/sbin/setcap cap_sys_nice,cap_ipc_lock=ep "$1" 2>/dev/null
    cd "$(dirname "$1")" || return 1
    setsid "$1" > "$1.log" 2>&1 < /dev/null &
    _p=$!
    echo "O1RUN pid $_p"
    sleep "$2"
    if o1_alive "$_p"; then echo "O1RUN alive"; else echo "O1RUN ended"; fi
}

# o1_signal PID SIGNAL: as this user, else through sudo -n (models with the TIDL block run as root)
o1_signal() {
    kill -s "$2" "$1" 2>/dev/null || $O1_SUDO kill -s "$2" "$1" 2>/dev/null
}

# o1_stop PID TENTHS: SIGTERM, then SIGKILL after TENTHS x 0.1 s, to the program only. The program's safe-stop
# guardian is not signaled: it sets the outputs to their safe values when the program has gone, then exits.
#   O1STOP terminated | killed | gone | denied | alive, then one line per guardian: guardian-done | guardian-running
o1_stop() {
    _p=$1; _t=$2; _g=""
    for _d in /proc/[0-9]*; do
        { read -r _c < "$_d/comm"; } 2>/dev/null || continue
        [ "$_c" = o1_safe ] || continue
        { read -r _s < "$_d/stat"; } 2>/dev/null || continue
        set -- ${_s##*) }
        [ "$2" = "$_p" ] && _g="$_g ${_d#/proc/}"
    done
    o1_alive "$_p" || { echo "O1STOP gone"; return 0; }
    o1_signal "$_p" TERM || { echo "O1STOP denied"; return 3; }
    _i=0
    while o1_alive "$_p" && [ "$_i" -lt "$_t" ]; do sleep 0.1; _i=$((_i + 1)); done
    if o1_alive "$_p"; then
        o1_signal "$_p" KILL
        _i=0
        while o1_alive "$_p" && [ "$_i" -lt 30 ]; do sleep 0.1; _i=$((_i + 1)); done
        if o1_alive "$_p"; then echo "O1STOP alive"; return 4; fi
        echo "O1STOP killed"
    else
        echo "O1STOP terminated"
    fi
    for _x in $_g; do
        _i=0
        while o1_alive "$_x" && [ "$_i" -lt 20 ]; do sleep 0.1; _i=$((_i + 1)); done
        if o1_alive "$_x"; then echo "O1STOP guardian-running $_x"; else echo "O1STOP guardian-done $_x"; fi
    done
    return 0
}

# o1_units FOLDER SYSTEMCTL...: the run-on-boot units of o1board in FOLDER:
#   O1U|unit|enabled|active|user|restart|executable
o1_units() {
    _f=$1; shift
    for _u in "$_f"/o1-model-*.service; do
        [ -f "$_u" ] || continue
        _n=${_u##*/}
        _en=$("$@" is-enabled "$_n" 2>/dev/null)
        _ac=$("$@" is-active "$_n" 2>/dev/null)
        _us=$(sed -n 's/^User=//p' "$_u" | head -n 1)
        _rs=$(sed -n 's/^Restart=//p' "$_u" | head -n 1)
        _ex=$(sed -n 's/^ExecStart=.* //p' "$_u" | head -n 1)
        printf 'O1U|%s|%s|%s|%s|%s|%s\n' "$_n" "${_en:-unknown}" "${_ac:-unknown}" "$_us" "$_rs" "$_ex"
    done
}
