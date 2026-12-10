# Design notes

How the target is put together, what it relies on in MATLAB and on the board, and where the hardware facts come
from.

## Build and run

- The target uses the Embedded Coder Target Framework (`target.*`). `o1_target_definition` creates the board
  "T3 Gemstone O1", the processor "AM67A Cortex-A53" (language implementation ARM Compatible, ARM 64-bit LP64), a
  toolchain and the external-mode and PIL connections.
- The toolchain is MathWorks' "GNU gcc/g++ | CMake/gmake (aarch64 Linux)" with `RunsOn` set to an SSH execution
  context. Simulink generates the code on the computer, copies it to the board and runs CMake and gcc there. The
  computer needs no cross-compiler, and the program is linked against the libraries installed on the board
  (libgpiod, ALSA, TIDL-RT).
- `o1_postcodegen` replaces the static main of Embedded Coder with `toolbox/src/o1_rt_main.c` and adds back the
  external-mode source that R2026b leaves out when a target provides its own main.

## Real-time main

`o1_rt_main.c` steps the model from absolute `CLOCK_MONOTONIC` deadlines (`clock_nanosleep` with `TIMER_ABSTIME`).
It runs at `SCHED_FIFO` priority 80 with locked memory. In multitasking models each slower rate gets its own
`SCHED_FIFO` thread with a lower priority (rate-monotonic). The main counts overruns, wake-up lateness and step time,
prints a summary when it ends, and exposes the counts to the Task Statistics block. External-mode traffic runs in a
normal-priority thread, never inside the real-time loop. The scheduling rights come from `setcap` on the program,
which the start command applies through `sudo -n`.

## Safe stop

A guardian process starts with the program. It holds the PWM channels and digital outputs the program registered,
with their safe values. When the program ends in any way (normal stop, crash, `kill -9`), the guardian writes the
safe values and exits.

## External mode and PIL

- External mode: XCP on TCP/IP (port 17725), with MathWorks' XCP server and the platform layer for POSIX. Time is
  sent in base-rate ticks.
- PIL: the "POSIX-based RtIOStream Main" over TCP/IP (port 17730). Execution-time profiling uses `o1_timer_ns`
  (`CLOCK_MONOTONIC`, 1 ns ticks).
- In board builds, MathWorks' profiler does not add its probes to the program's main, so external-mode profiling
  gives no data on the board. PIL profiling works.

## Board facts used by the blocks

| Item | Where on the board (image v2026.3) |
|---|---|
| ICM-20948 IMU | `/dev/spidev0.3`, SPI mode 3, at most 7 MHz (the device's limit), WHO_AM_I 0xEA |
| LPS22DF barometer | `/dev/spidev0.1`, same SPI controller, WHO_AM_I 0xB4 |
| HDC2010 humidity sensor | I2C bus 3 at 0x41, held by the kernel's `hdc2010` driver |
| EEPROM (AT24C512) | I2C bus 2 at 0x51, held by the kernel's `at24` driver |
| PWM units | ECAP0/1/2 on GPIO12/16/18; EPWM0 A/B on GPIO5/14; EPWM1 A/B on GPIO6/13; each needs its overlay in `/boot/uEnv.txt` |
| GPIO | libgpiod 1.6, lines found by name (`GPIO17`); chip numbers are not stable across images |
| UART | `/dev/ttyS3` on header pins 8 (TX) and 10 (RX) |
| CAN | SocketCAN `can0` |
| TIDL | TIDL-RT C API (`itidl_rt.h`, `libvx_tidl_rt.so`, package `arm-tidl`) |

The sources used for the IMU register map are listed in `THIRD_PARTY_NOTICES.md`.

Writing to `/sys/class/pwm` needs root on the stock image. `board/61-o1-pwm.rules` gives group `gpio` write access to
the export files of every PWM chip and to the files of each exported channel.

## Licenses

The code is MIT licensed. MathWorks sources are referenced from `$(MATLAB_ROOT)` at build time and are not copied
into the repository. `THIRD_PARTY_NOTICES.md` lists the software the package uses at build and run time.
