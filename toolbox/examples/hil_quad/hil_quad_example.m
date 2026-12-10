%[text] # Hardware-in-the-loop and motor-in-the-loop
%[text] The attitude controller of a quadrotor on a gimbal (X500 size, about 2 kg) runs on the O1; the quadrotor's rotation runs in Simulink on the computer. One UDP datagram goes each way every 4 ms. The computer side steps once per datagram from the board, so the board's real-time clock paces the simulation. The computer side needs Instrument Control Toolbox (its UDP Send and UDP Receive blocks).
%[text] - Computer to O1, port 25001: [t; gyro (3); roll; pitch; yaw; motors on], 8 doubles.
%[text] - O1 to computer, port 25000: [motor commands (4); t echoed; armed; motors armed; acceleration (3); angular rate (3); IMU status], 14 doubles.
%[text] If no datagram arrives for 100 ms the controller disarms: commands go to zero and, with motors, the PWM outputs go to the 1000 us idle pulse.
%[text] ## Hardware-in-the-loop (no motors)
%[text] hil\_quad\_start builds the O1 model on the board, starts it and connects in external mode, then starts the computer model for 30 s. hil\_quad\_stop stops both, saves the log and plots it.
hil_quad_start
%%
hil_quad_stop
%[text] Expected: the attitude follows the set point (roll doublet 3-7 s, pitch doublet 9-13 s, 20 degree yaw step at 15 s), the round trip is one or two 4 ms steps, and no steps without arm.
%[text] ## Motor-in-the-loop
%[text] The same loop, and the O1 also drives four ESCs on header pins 32, 33, 36 and 12 (GPIO12, 13, 16, 18; motor order M1 front right, M2 back left, M3 front left, M4 back right) and sends its own IMU back. Throttle = command x 0.75, at most 65 %, at most 200 % per second change, ramp from zero on every start. The motors stay stopped until the "Motors on" block of hil\_quad\_host is set to 1 while it runs; 0, stopping the run or losing the link stops them. After a link loss they stay stopped until "Motors on" is set to 0 and then to 1 again.
%[text] **Run motors only with propellers removed or with the frame strapped to a heavy base.**
hil_quad_start('Motors', true)
%%
hil_quad_stop

%[text] Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
%[appendix]{"version":"1.0"}
%---
%[metadata:view]
%   data: {"layout":"inline"}
%---
