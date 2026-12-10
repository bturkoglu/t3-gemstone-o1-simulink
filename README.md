# T3 Gemstone O1 Target for Simulink®

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![MATLAB R2026b](https://img.shields.io/badge/MATLAB-R2026b-orange.svg)](https://www.mathworks.com/products/matlab.html)
[![CI](https://github.com/bturkoglu/t3-gemstone-o1-simulink/actions/workflows/ci.yml/badge.svg)](https://github.com/bturkoglu/t3-gemstone-o1-simulink/actions/workflows/ci.yml)
[![DOI](https://img.shields.io/badge/DOI-10.5281%2Fzenodo.25071471-blue.svg)](https://doi.org/10.5281/zenodo.25071471)
[![View on File Exchange](https://www.mathworks.com/matlabcentral/images/matlab-file-exchange.svg)](https://www.mathworks.com/matlabcentral/fileexchange/185442-t3-gemstone-o1-target-for-simulink)

Simulink® blocks and an Embedded Coder® target for the T3 Gemstone O1 board (Texas Instruments AM67A: four Arm
Cortex-A53 cores and two C7x/MMA deep-learning accelerators, Ubuntu 22.04). Models are built on the board over SSH, run
in real time under the board's PREEMPT_RT kernel, and can be monitored and tuned from Simulink in external mode.

Author: Bahaeddin Türkoğlu, Ankara University. Community project, not affiliated with or endorsed by The MathWorks,
Inc., Texas Instruments or the T3 Foundation.

<p align="center"><img src="https://raw.githubusercontent.com/bturkoglu/t3-gemstone-o1-simulink/main/docs/images/library.png" width="640" alt="Block library of the T3 Gemstone O1 Target for Simulink"></p>

## Features

- **Hardware board in Simulink.** "T3 Gemstone O1" appears in the model's Configuration Parameters. CMake and gcc run
  on the board over SSH, so the computer needs no cross-compiler.
- **Real-time execution.** The program wakes on absolute `CLOCK_MONOTONIC` deadlines at `SCHED_FIFO` priority with
  locked memory, and counts overruns, wake-up lateness and step time. Multi-rate models can run one thread per rate.
- **External mode** over XCP on TCP/IP: one start command builds the model on the board, starts it and connects.
- **Processor-in-the-loop (PIL)** for top models and Model blocks, with execution-time profiling on the board.
- **MATLAB functions**: `o1_codegen` builds a MATLAB function that uses the block System objects into a program on the
  board, run once or at a fixed period.
- **24 blocks**: on-board IMU and barometer, GPIO, PWM, TIDL inference on a C7x/MMA accelerator, UDP, MQTT, serial, I2C, SPI,
  CAN, ALSA audio, V4L2 cameras, video display and streaming, and task statistics.
- **Safe stop**: PWM and digital outputs go to a safe value when the program stops, crashes or is killed.
- **Board tools**: `o1board` runs commands, copies files, starts and stops programs and installs them to run at boot;
  `o1_check_board` checks that a board is ready.

## Requirements

- MATLAB® R2026b with Simulink, Embedded Coder, Simulink Coder and MATLAB Coder.
- A T3 Gemstone O1 reachable over SSH with key-based login, with `build-essential`, `cmake` (3.15 or newer),
  `libgpiod-dev` and, for the audio blocks, `libasound2-dev`.
- For the hardware-in-the-loop example, Instrument Control Toolbox on the computer.

Tested configuration:

| Part | Version |
|---|---|
| Computer | macOS on Apple silicon, MATLAB R2026b Update 3 |
| Board image | T3 Gemstone O1 image v2026.3 (Ubuntu 22.04), kernel 6.12.24-ti with `PREEMPT_RT` |
| Board packages | cmake 3.22.1, libgpiod 1.6.3, gcc/g++/make from the image |
| Link | USB network, board at 192.168.7.2 |

## Installation

In MATLAB, open the Add-On Explorer and search for "T3 Gemstone O1", or get it from
[File Exchange](https://www.mathworks.com/matlabcentral/fileexchange/185442-t3-gemstone-o1-target-for-simulink). The `.mltbx` file is also in the
[latest release](https://github.com/bturkoglu/t3-gemstone-o1-simulink/releases/latest); open it in MATLAB or run
`matlab.addons.install` on it. From a clone of this repository, run in its root folder:

```matlab
addpath(fullfile(pwd, 'toolbox'), genpath(fullfile(pwd, 'toolbox', 'examples')))
```

The blocks appear in the Library Browser under "T3 Gemstone O1" and the documentation in the Help browser under
Supplemental Software.

## Getting started

1. Prepare the board: install the packages above, allow key-based SSH login and enable the PWM overlays you need.
   [docs/board-setup.md](https://github.com/bturkoglu/t3-gemstone-o1-simulink/blob/main/docs/board-setup.md) lists every step. Then check the board from MATLAB:

   ```matlab
   o1_check_board          % gemstone@192.168.7.2, prints PASS or FAIL with the fix for each check
   ```

2. Register the board, open the SSH link and run a 1 ms model in external mode:

   ```matlab
   o1_register
   o1_connect              % gemstone@192.168.7.2 with ~/.ssh/id_ed25519
   n = o1_names;
   coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');

   mdl = 'o1_quickstart';  % sine -> gain -> scope at 1 ms
   new_system(mdl); open_system(mdl);
   add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
   add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
   add_block('simulink/Sinks/Scope', [mdl '/scope']);
   add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'scope/1');
   set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', ...
             'StopTime', 'inf', 'DefaultParameterBehavior', 'Tunable');

   o1_prepare_model(mdl, struct('extmode', true));
   set_param(mdl, 'SimulationMode', 'external');
   set_param(mdl, 'SimulationCommand', 'start')    % builds on the board, starts the program, connects
   ```

   The first start takes about a minute. Change the gain while the model runs and the scope follows.

3. Open an example's live script, for instance `edit o1_ex_imu_example`, and run its sections (list below). The
   Getting Started live script is in the Help browser.

PIL with execution-time profiling on the board:

```matlab
o1_prepare_model(mdl, struct('pil', true, 'profile', true));
out = sim(mdl, 'SimulationMode', 'processor-in-the-loop (pil)');
report(out.executionProfile)
```

A MATLAB function as a program on the board, saved as `imu_to_udp.m`:

```matlab
function imu_to_udp(host) %#codegen
persistent imu tx
if isempty(imu)
    imu = o1.IMU();
    tx = o1.UDPSend('RemoteAddress', host, 'RemotePort', 25000);
end
[acc, rate] = imu();
tx([acc; rate]);
end
```

Build it for a call every 1 ms, run it, and make it start at every boot:

```matlab
o = o1board;
o1_codegen('imu_to_udp', {coder.Constant(o.hostAddress)}, 'Period', 0.001, 'Board', o);
runModel(o, 'imu_to_udp'); stopModel(o, 'imu_to_udp')
addRunOnBoot(o, 'imu_to_udp', 'StartNow', true)   % systemd unit; removeRunOnBoot(o, 'imu_to_udp') undoes it
```

## Blocks

| Group | Blocks |
|---|---|
| Sensors | IMU (ICM-20948), Barometer (LPS22DF) |
| GPIO and PWM | Digital Output, Digital Input, PWM |
| Serial, I2C, SPI and CAN | Serial Read, Serial Write, I2C Controller Read, I2C Controller Write, SPI Controller Transfer, CAN Transmit, CAN Receive |
| Network | UDP Send, UDP Receive, MQTT Publish, MQTT Subscribe |
| Audio and video | ALSA Audio Capture, ALSA Audio Playback, V4L2 Video Capture, Video Display, Video Stream Send, Video Stream Receive (computer) |
| Deep learning accelerator | TIDL Inference |
| Diagnostics | Task Statistics |

Each block has a help page with its ports, parameters and status codes. Receive blocks return the newest data without
waiting for it. In simulation on the computer the board blocks output zeros.

## Examples

| Example | Model | What it shows |
|---|---|---|
| Blink a GPIO pin and read one back | `o1_ex_blink` | Digital Output and Digital Input in external mode; safe level on stop |
| Read the on-board IMU at 1 kHz | `o1_ex_imu` | ICM-20948 data on scopes and displays |
| Drive an ESC with PWM | `o1_ex_esc` | 400 Hz ESC pulses; throttle and arm tuned while running |
| Stream the IMU over UDP | `o1_ex_udp` | A program started without external mode; MATLAB receives with `udpport` |
| Hardware-in-the-loop | `hil_quad_*` | Quadrotor attitude control with the controller on the board |

In the hardware-in-the-loop example the attitude controller of a quadrotor on a gimbal runs on the O1 and the
quadrotor runs in Simulink on the computer; they exchange one UDP datagram each way every 4 ms. With
`hil_quad_start('Motors', true)` the board also drives four ESCs and sends its IMU back. The figure is a 60 s run on
the board with four motors and no propellers: attitude steps, motor commands, and the vibration seen by the
on-board IMU.

<p align="center"><img src="https://raw.githubusercontent.com/bturkoglu/t3-gemstone-o1-simulink/main/docs/images/hil_quad_board_run.png" width="760" alt="Hardware-in-the-loop run on the T3 Gemstone O1 with four motors"></p>

Run motors only with the propellers removed or the frame strapped down.

## Status and limitations

Version 0.1.1. Every block except audio, camera, video and CAN was run on the board; the results are in
[docs/testing.md](https://github.com/bturkoglu/t3-gemstone-o1-simulink/blob/main/docs/testing.md).

- macOS was used for all board runs. On Windows the offline checks pass, but the board run stopped at the first SSH
  call from MATLAB, so the package is marked for macOS. Linux computers were not tried.
- Power the board from a supply that meets T3's rating (USB-C PD 9 V/3 A or the 5-12 V DC input). From a computer's
  USB-C port the board restarted during the tests.
- Execution-time profiling in external mode gives no data on the board; use PIL to measure step times.
- No Connected IO. Sample time offsets are not supported.
- TIDL: one input and one output tensor, the whole network on the accelerator, and a network version that matches the
  board's C7x firmware (0x20250429 on image v2026.3).
- GPIO pull-up and pull-down come from the device tree; the blocks cannot set them.
- Other AM67A boards, such as BeagleY-AI, were not tested.

## Documentation

- In MATLAB: Help browser > Supplemental Software > T3 Gemstone O1 Target for Simulink (hardware setup, every block,
  PIL, MATLAB Coder, board tools, examples).
- [docs/board-setup.md](https://github.com/bturkoglu/t3-gemstone-o1-simulink/blob/main/docs/board-setup.md): preparing the board.
- [docs/design-notes.md](https://github.com/bturkoglu/t3-gemstone-o1-simulink/blob/main/docs/design-notes.md): how the target works and the board facts it uses.
- [docs/testing.md](https://github.com/bturkoglu/t3-gemstone-o1-simulink/blob/main/docs/testing.md): how to run the tests and what was tested.

## Citing

If you use this package in published work, please cite it. The DOI
[10.5281/zenodo.25071471](https://doi.org/10.5281/zenodo.25071471) always resolves to the latest version; each
version also has its own DOI on Zenodo. GitHub's "Cite this repository" button gives the entry from
[CITATION.cff](CITATION.cff).

```bibtex
@software{turkoglu_t3_gemstone_o1_simulink,
  author  = {Türkoğlu, Bahaeddin},
  title   = {T3 Gemstone O1 Target for Simulink},
  version = {0.1.1},
  year    = {2026},
  doi     = {10.5281/zenodo.25071471},
  url     = {https://github.com/bturkoglu/t3-gemstone-o1-simulink}
}
```

## Contributing

Bug reports, board test results and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Security
issues: [SECURITY.md](SECURITY.md).

## License

MIT, see [LICENSE](LICENSE). Software used at build and run time is listed in
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

MATLAB and Simulink are registered trademarks of The MathWorks, Inc. See mathworks.com/trademarks for a list of
additional trademarks. Other product names are used only to identify the hardware and software they belong to.
