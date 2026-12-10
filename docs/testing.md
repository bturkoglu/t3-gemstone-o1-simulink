# Testing

## Running the tests

```matlab
buildtool check      % Code Analyzer on toolbox/
buildtool test       % host tests, no board needed (a few minutes)
buildtool doc        % Help-browser files and search database
buildtool package    % release/<name>-<version>.mltbx
```

Board tests run only when the environment variable `O1_BOARD` is `1`; `O1_IP` sets the board address
(default 192.168.7.2). They need the board prepared as in [board-setup.md](board-setup.md). The container test (`test_coder_docker`) builds
MATLAB Coder programs in a local Linux image with gcc and make, named by `O1_TEST_IMAGE`; it is skipped when no such
image is present.

## Results

Board runs use the tested configuration in the [README](../README.md#requirements), with the board powered from
the host's USB-C port. Host runs are on the Mac.

| Item | On the board | On the host |
|---|---|---|
| Board preparation | `o1_check_board`: 25 of 25 checks | - |
| Build on the board over SSH | passed, 22-28 s | - |
| Real-time main, 1 ms step | 0 overruns; max wake-up lateness 0.050 ms at `SCHED_FIFO` 80, 0.039 ms with all four cores busy | passed |
| External mode | every uploaded sample equal to the expected sine, gain tuned while running, 0 overruns | passed |
| Multitasking | IMU at 1 kHz and TIDL at 20 Hz: 0 overruns, max base step 0.22 ms | passed (1 ms and 50 ms) |
| IMU | 1 kHz in external mode, every sample read; \|a\| = 9.72-9.74 m/s² at rest | - |
| Digital Output, Digital Input | output seen switching in the kernel's line view; with a jumper from pin 11 to pin 13 the input follows the output one step later in 400 of 400 samples | - |
| PWM | kernel reports the period and duty cycles written; four ESCs driven at 400 Hz on GPIO12, 13, 16 and 18 | - |
| TIDL Inference | RegNetX-200MF: outputs equal TI's onnxruntime TIDL provider (difference 0), 5.3 ms median | - |
| Safe stop | `kill -9` while running: the guardian set the safe pulse on every PWM output (MATLAB Coder program and hardware-in-the-loop with four ESCs) and ended | guardian passed with fake output files: kill -9, segfault, exit without release |
| UDP Send, UDP Receive | 500 datagrams/s from a MATLAB Coder program received in order on the host; both ways in the hardware-in-the-loop example | passed: 4000 of 4000 replies correct |
| MQTT Publish, MQTT Subscribe | with the small test broker `tests/py/mqtt_test_broker.py` on the host: newest message 1-2 steps later, cut and padded messages, QoS 1 both ways, reconnect after a broker restart, DISCONNECT at the end | passed (two runs) |
| Serial | jumper pin 8 to pin 10: the frame sent comes back one step later in 99.8% of samples | pseudo-terminal: 38 checks |
| I2C, SPI, barometer | HDC2010 ID registers in both byte orders, register write and read back, 16 EEPROM bytes equal to the kernel's file; WHO_AM_I over SPI; 89.8 kPa (Ankara, about 950 m) | error paths |
| CAN | not run: the board's kernel has no `vcan` module and no second CAN node was connected | only compiled; error paths |
| Audio, camera | not run: no USB microphone or camera on the board | stub drivers, multitasking 1/10/50 ms; ALSA frame logic against a simulated sound card; camera format conversion |
| Task Statistics | in a MATLAB Coder program: steps = calls - 1, 0 overruns | equal to the main's own summary |
| Video display, video stream | not run: no display or camera connected | 160 of 160 JPEG frames whole at 20 frames/s; display driver against a simulated DRM device |
| PIL | top model and Model block: outputs equal to normal simulation (relative difference 3e-15); step 101 µs mean | passed |
| Execution-time profiling | in PIL: passed; in external mode: no data (see [Status and limitations](../README.md#status-and-limitations)) | passed in both |
| MATLAB functions (`o1_codegen`) | periodic program with IMU, PWM, UDP and Task Statistics: 0 overruns, safe pulse after `kill -9`, PWM channel released after `stopModel`; a function called once | passed |
| Board tools | commands, `sudo`, 1 MB file both ways, start/list/stop, stop of a frozen program, run on boot (service enabled and started, restarted after `kill -9`, summary in the journal; a reboot was not run) | quoting through sh, dash, bash, zsh and the Windows rules; Debian 12 container |
| Example models | blink (with the jumper above), IMU | each simulated, built and run on the host |
| Hardware-in-the-loop example | controller on the board, plant on the Mac: round trip from the first set-point step (3 s): median and 99th percentile 4 ms (one step), maximum 8 ms without motors and 88 ms in a 60 s run with four motors without propellers; Stop and `kill -9` stopped them | passed |
| Windows host | not run: see [Status and limitations](../README.md#status-and-limitations) | code checks, registration, offline models, command lines through cmd.exe, end to end with a stand-in ssh |

