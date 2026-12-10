# o1_check_board.sh - board side of o1_check_board: reads the board's state and changes nothing.
#
# o1_check_board sends this file to the board as `ssh <board> sh -s` (POSIX sh; dash on Ubuntu), after setting:
#   BF     remote build folder        MINMB  free space needed there, MB
#   RULE   text of board/61-o1-pwm.rules of this package
# One line per check:  O1C|id|1 or 0|what was found|data for the fix (a group name, overlay names, a folder)
#
# Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.

row() {
    printf 'O1C|%s|%s|%s|%s\n' "$1" "$2" "$(printf '%s' "$3" | tr '\n|' ' /')" "$(printf '%s' "$4" | tr '\n|' ' /')"
}
has() { command -v "$1" > /dev/null 2>&1; }
rw() { [ -r "$1" ] && [ -w "$1" ]; }
U=$(id -un)
echo "O1T|$(date +%s)|$(uname -r)|$(hostname)"

# --- kernel
v=$(uname -v)
if printf '%s' "$v" | grep -q PREEMPT_RT || [ "$(cat /sys/kernel/realtime 2>/dev/null)" = 1 ]; then
    row kernel_rt 1 "$(uname -r) $v" ""
else
    row kernel_rt 0 "$(uname -r) $v" ""
fi

# --- build tools
for t in gcc g++ make; do
    id=tool_$(printf '%s' "$t" | tr '+' 'x')
    if has "$t"; then row "$id" 1 "$("$t" --version 2>/dev/null | head -n 1)" ""; else row "$id" 0 "$t not found" ""; fi
done
if has cmake; then
    cv=$(cmake --version 2>/dev/null | head -n 1 | sed 's/^[^0-9]*//')
    maj=${cv%%.*}; rest=${cv#*.}; min=${rest%%.*}
    if [ "$maj" -gt 3 ] 2>/dev/null || { [ "$maj" -eq 3 ] && [ "$min" -ge 15 ]; } 2>/dev/null; then
        row cmake 1 "cmake $cv" ""
    else
        row cmake 0 "cmake $cv is older than 3.15" ""
    fi
else
    row cmake 0 "cmake not found" ""
fi

# --- libraries the blocks link
so=$(ls /usr/lib/libgpiod.so /usr/lib/*/libgpiod.so 2>/dev/null | head -n 1)
if [ -f /usr/include/gpiod.h ] && [ -n "$so" ]; then
    row libgpiod 1 "/usr/include/gpiod.h, $so $(dpkg-query -W -f='${Version}' libgpiod-dev 2>/dev/null)" ""
else
    row libgpiod 0 "gpiod.h: $([ -f /usr/include/gpiod.h ] && echo found || echo missing), libgpiod.so: ${so:-missing}" ""
fi
if [ -f /usr/include/alsa/asoundlib.h ]; then
    row libasound 1 "/usr/include/alsa/asoundlib.h $(dpkg-query -W -f='${Version}' libasound2-dev 2>/dev/null)" ""
else
    row libasound 0 "alsa/asoundlib.h missing" ""
fi

# --- device nodes
set -- /dev/spidev*
if [ -e "$1" ]; then
    bad=""; for d in "$@"; do rw "$d" || bad="$bad $d"; done
    if [ -z "$bad" ]; then row spidev 1 "$*" ""; else row spidev 0 "$U cannot read and write$bad" "$(stat -c %G "$1")"; fi
else
    row spidev 0 "no /dev/spidev* nodes" ""
fi
d=/dev/spidev0.3
if [ -e "$d" ]; then
    nm=$(cat /sys/class/spidev/spidev0.3/device/modalias /sys/class/spidev/spidev0.3/device/of_node/compatible \
         2>/dev/null | tr '\0\n' '  ')
    if ! rw "$d"; then
        row imu 0 "$U cannot read and write $d" "$(stat -c %G "$d")"
    elif [ -n "$nm" ] && ! printf '%s' "$nm" | grep -qi icm20948; then
        row imu 0 "$d is $nm, not the ICM-20948" ""
    else
        row imu 1 "$d ${nm:-(kernel name not readable)}" ""
    fi
else
    row imu 0 "$d missing" ""
fi
set -- /dev/i2c-*
if [ -e "$1" ]; then
    bad=""; for d in "$@"; do rw "$d" || bad="$bad $d"; done
    if [ -z "$bad" ]; then row i2c 1 "$*" ""; else row i2c 0 "$U cannot read and write$bad" "$(stat -c %G "$1")"; fi
else
    row i2c 0 "no /dev/i2c-* nodes" "nodes"
fi
if [ -e /sys/class/net/can0 ]; then
    row can0 1 "can0, state $(cat /sys/class/net/can0/operstate 2>/dev/null)" ""
else
    row can0 0 "no can0 interface" "$(ls /boot/overlays 2>/dev/null | grep -i can | tr '\n' ' ')"
fi

# --- PWM units (chip found by device, as src/o1_pwm.c does) and their overlays
ov=$(grep -E '^[[:space:]]*overlays' /boot/uEnv.txt 2>/dev/null | head -n 1)
for u in "ecap0 23100000.pwm GPIO12" "ecap1 23110000.pwm GPIO16" "ecap2 23120000.pwm GPIO18" \
         "epwm0 23000000.pwm GPIO5,GPIO14" "epwm1 23010000.pwm GPIO6,GPIO13"; do
    set -- $u
    chip=""
    for c in /sys/class/pwm/pwmchip*; do
        [ -e "$c/device" ] || continue
        [ "$(basename "$(readlink -f "$c/device")")" = "$2" ] && chip=$c
    done
    of=$(ls /boot/overlays 2>/dev/null | grep -i -- "$1" | tr '\n' ' ')
    if [ -n "$chip" ]; then
        row "pwm_$1" 1 "$3: $chip ($2)" ""
    elif printf '%s' "$ov" | grep -qi -- "$1"; then
        row "pwm_$1" 0 "$3: an $1 overlay is in /boot/uEnv.txt but there is no PWM chip $2 (reboot pending?)" "$of"
    else
        row "pwm_$1" 0 "$3: no PWM chip $2; /boot/uEnv.txt: ${ov:-no overlays line}" "$of"
    fi
done
f=/etc/udev/rules.d/61-o1-pwm.rules
if [ -f "$f" ]; then
    wr=""; nw=""
    for c in /sys/class/pwm/pwmchip*; do
        [ -e "$c/export" ] || continue
        if [ -w "$c/export" ]; then wr="$wr ${c##*/}"; else nw="$nw ${c##*/}"; fi
    done
    if [ -n "$RULE" ] && ! printf '%s' "$RULE" | cmp -s - "$f"; then
        row udev_pwm 0 "$f differs from board/61-o1-pwm.rules of this package" ""
    elif [ -n "$nw" ]; then
        row udev_pwm 0 "$f installed, but $U cannot write export of$nw (not applied yet?)" "trigger"
    else
        row udev_pwm 1 "$f installed; $U may export PWM channels of:${wr:- (no PWM chips)}" ""
    fi
else
    row udev_pwm 0 "$f missing" ""
fi

# --- TIDL (src/o1_tidl.c includes arm-tidl/rt/inc/itidl_rt.h and links -lvx_tidl_rt; runs on the C7x as root)
h=/usr/include/arm-tidl/rt/inc/itidl_rt.h
lib=""
for d in /usr/lib /usr/lib/aarch64-linux-gnu /usr/local/lib; do [ -e "$d/libvx_tidl_rt.so" ] && lib="$d/libvx_tidl_rt.so"; done
[ -n "$lib" ] || lib=$( (ldconfig -p 2>/dev/null || /sbin/ldconfig -p 2>/dev/null) | grep -o '/[^ ]*/libvx_tidl_rt\.so$' | head -n 1)
if [ -f "$h" ] && [ -n "$lib" ]; then
    row tidl_rt 1 "$h, $lib" ""
else
    row tidl_rt 0 "itidl_rt.h: $([ -f "$h" ] && echo found || echo missing), libvx_tidl_rt.so: ${lib:-missing}" ""
fi
c7=""; seen=""
for r in /sys/class/remoteproc/remoteproc*; do
    [ -e "$r/state" ] || continue
    n=$(cat "$r/name" 2>/dev/null); fw=$(cat "$r/firmware" 2>/dev/null); s=$(cat "$r/state" 2>/dev/null)
    seen="$seen $n($fw):$s"
    case "$fw $n" in *c7*|*C7*) [ "$s" = running ] && c7="$c7 $n($fw)" ;; esac
done
dh=$(ls /dev/dma_heap 2>/dev/null | tr '\n' ' ')
if [ -n "$c7" ] && [ -n "$dh" ]; then
    row tidl_c7x 1 "C7x running:$c7; /dev/dma_heap: $dh" ""
else
    row tidl_c7x 0 "C7x running:${c7:- none}; seen:${seen:- no remote processors}; /dev/dma_heap: ${dh:-missing}" ""
fi

# --- real-time rights: limits, or setcap through sudo (what the start command uses)
rp=$(awk '/^Max realtime priority/ {print $4}' /proc/self/limits)
ml=$(awk '/^Max locked memory/ {print $4}' /proc/self/limits)
sc=""; for s in /usr/sbin/setcap /sbin/setcap; do [ -x "$s" ] && { sc=$s; break; }; done
if sudo -n true 2>/dev/null; then su=works; else su=fails; fi
det="limits: rtprio $rp, memlock $ml; setcap: ${sc:-missing}; sudo -n: $su"
if { [ "$rp" -ge 80 ] 2>/dev/null && [ "$ml" = unlimited ]; } || { [ -n "$sc" ] && [ "$su" = works ]; }; then
    row rt_rights 1 "$det" ""
elif [ -z "$sc" ]; then
    row rt_rights 0 "$det" "setcap"
else
    row rt_rights 0 "$det" ""
fi
if [ "$su" = works ]; then
    row sudo 1 "sudo -n works for $U" ""
else
    row sudo 0 "$(sudo -n true 2>&1 | head -n 1)" ""
fi
g=$(id -nG)
case " $g " in
    *" gpio "*) row groups 1 "$U: $g" "" ;;
    *) row groups 0 "$U is not in group gpio (groups: $g)" "gpio" ;;
esac

# --- build folder
d=$BF
while [ ! -d "$d" ]; do d=$(dirname "$d"); done
free=$(df -Pk "$d" 2>/dev/null | awk 'NR == 2 {print int($4 / 1024)}')
if [ -d "$BF" ] && [ ! -w "$BF" ]; then
    row disk 0 "$BF is not writable by $U" "owner"
elif [ "${free:-0}" -ge "$MINMB" ] 2>/dev/null; then
    row disk 1 "$free MB free in $d" ""
else
    row disk 0 "${free:-?} MB free in $d, less than $MINMB MB" "$d"
fi

# --- clock (o1_check_board compares it with this computer's clock)
row clock 1 "$(date +%s) $(timedatectl show -p NTPSynchronized --value 2>/dev/null || echo unknown) $(date +%Z)" ""
