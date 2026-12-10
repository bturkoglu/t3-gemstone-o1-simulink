# Changelog

Versions follow semantic versioning. The `.mltbx` version equals the release tag.

## 0.1.2 - 2026-12-11

- README: File Exchange badge, installation from the Add-On Explorer, DOI badge that also shows on File Exchange.

## 0.1.1 - 2026-12-11

- Package summary shortened to the 140 characters File Exchange accepts.
- README: DOI and CI badges; citation with the Zenodo DOI.

## 0.1.0 - 2026-12-11

First release.

### Target
- Board "T3 Gemstone O1" and processor "AM67A Cortex-A53" (Arm 64-bit LP64) for the Target Framework; `o1_register`,
  `o1_unregister`, `o1_connect` (SSH with a key file), `o1_prepare_model`.
- Toolchain that runs CMake and gcc on the board over SSH; no cross-compiler on the host.
- Own real-time main (`o1_rt_main.c`): absolute `CLOCK_MONOTONIC` wake-ups, `SCHED_FIFO` 80, locked memory, overrun,
  lateness and step-time counters; replaces the static main of Embedded Coder through the `o1_postcodegen` hook.
- Multitasking: one `SCHED_FIFO` thread per slower rate, rate-monotonic priorities.
- PIL over TCP/IP (connection "T3 Gemstone O1 PIL", port 17730; top model and Model block) and task execution-time
  profiling with `CLOCK_MONOTONIC` in PIL (external-mode profiling works in host builds only); the Run on Custom
  Hardware app works through the same board objects.
- `o1_codegen`: MATLAB functions, with the blocks' System objects, built with MATLAB Coder into programs on the board
  (make and gcc there), called once or every `Period` under the real-time main; run and stopped with `o1board`.
- MAT-file logging (Configuration Parameters > Code Generation > Interface): the program writes `<model>.mat` when it
  ends; fetch it with `getFile(o1board, ...)`.
- External mode over XCP on TCP/IP (port 17725): one start command builds on the board, starts the program over SSH
  and connects; parameter tuning; integer (tick) time; network traffic in a normal-priority thread.
- Program started by Simulink gets `CAP_SYS_NICE` and `CAP_IPC_LOCK` through `sudo -n setcap`; output goes to
  `<executable>.log` on the board.

### Blocks (library `o1lib`)
- IMU (ICM-20948 over SPI): acceleration, angular rate, die temperature, status.
- Digital Output and Digital Input (libgpiod, lines by name).
- PWM (Linux PWM sysfs, ECAP and EPWM pins) with optional arm input.
- TIDL Inference on a C7x/MMA accelerator through TI's TIDL-RT C API; models with it restart through `sudo -n`.
- UDP Send and UDP Receive: raw little-endian datagrams, non-blocking, count and age outputs for watchdogs.
- MQTT Publish and MQTT Subscribe: own MQTT 3.1.1 client (no library on the board), QoS 0 and 1, retain, topic
  wildcards, one shared connection per broker and client ID, automatic reconnect, non-blocking step.
- Barometer (on-board LPS22DF over SPI): pressure, temperature, new-sample status.
- Serial Read and Serial Write (fixed-length frames with optional header, non-blocking), I2C Controller Read and
  Write (i2c-dev), SPI Controller Transfer (spidev), CAN Transmit and CAN Receive (SocketCAN, classic and FD).
- ALSA Audio Capture and Playback (int16 frames, non-blocking, overrun and underrun counts), V4L2 Video Capture
  (YUYV, UYVY, GREY, raw Bayer RGGB to RGB or gray), Task Statistics (steps, overruns, lateness, step time, load).
- Video Display (DRM/KMS page flips on HDMI or DSI, drops images instead of waiting), Video Stream Send (UDP, own
  baseline JPEG encoder or raw, downscaling, one frame in flight) and, on the computer, Video Stream Receive and
  `o1_video_viewer`.
- Safe stop: a guardian process sets the PWM safe duty cycle and the digital output safe level when the program
  stops, crashes or is killed.

### Board tools
- `o1board`: commands, files, terminal, start, list, stop and logs of programs on the board, reboot; run on boot as a
  systemd unit (`addRunOnBoot`, `getRunOnBoot`, `removeRunOnBoot`).
- `o1_check_board`: 25 checks of the board with the fix for each failure; changes nothing.

### Examples
- Blink (Digital Output and Input), IMU at 1 kHz, ESC with PWM (cap, ramp from zero on arm, idle pulse when disarmed),
  IMU streamed over UDP: saved models with live scripts, rebuilt by `o1_make_examples`.
- `examples/hil_quad`: hardware-in-the-loop (attitude controller on the O1, quadrotor on a gimbal in Simulink on the
  computer, UDP every 4 ms) and motor-in-the-loop (the same, driving four ESCs and returning the board's IMU), with
  `hil_quad_start`, `hil_quad_stop` and `hil_quad_plot`. After a link loss the motors stay off until Motors on is
  switched off and on again.

### Repository
- `board/61-o1-pwm.rules`: udev rule giving group `gpio` write access to PWM sysfs.
- Help pages for every block, Getting Started live script, `buildfile.m` with `check`, `test`, `doc` and `package`
  tasks; host tests run without a board, board tests with `O1_BOARD=1`.

### Tested
- On the board from a macOS host; results and what was not run are in `docs/testing.md`. Windows hosts: offline
  checks only.
