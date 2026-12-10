%[text] # Read the on-board IMU at 1 kHz
%[text] The IMU block reads the board's ICM-20948 over SPI every 1 ms: acceleration in m/s^2 and angular rate in rad/s in the sensor's axes, die temperature and a status (0 = sample read). The Display block shows the size of the acceleration: about 9.81 m/s^2 when the board lies still.
%[text] ## Connect and run
o1_register
o1_connect
n = o1_names;
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
mdl = 'o1_ex_imu';
open_system(mdl);
o1_prepare_model(mdl, struct('extmode', true));
set_param(mdl, 'SimulationMode', 'external');
set_param(mdl, 'SimulationCommand', 'start')
%%
%[text] Tilt the board: the acceleration axes swap the 9.81 m/s^2 between them; rotate it: the angular rate follows. Stop with:
set_param(mdl, 'SimulationCommand', 'stop')
%[text] The sensor range (2-16 g, 250-2000 deg/s), the on-chip low-pass filters and the sample rate divider are block parameters. Read the block at the sensor's output rate or slower: 1125/(1 + RateDivider) Hz.

%[text] Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
%[appendix]{"version":"1.0"}
%---
%[metadata:view]
%   data: {"layout":"inline"}
%---
