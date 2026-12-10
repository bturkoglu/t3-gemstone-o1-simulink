% T3 Gemstone O1 Target for Simulink
% Version 0.1.0 (R2026b)
%
% Setup and build
%   o1_register        - Register the board, toolchain and connections with MATLAB.
%   o1_unregister      - Remove them again.
%   o1_connect         - Open the SSH connection used for building and running.
%   o1_prepare_model   - Configure a Simulink model to run on the board.
%   o1_codegen         - Build a MATLAB function into a program on the board.
%   o1_check_board     - Check that a board is ready; print the fix for each failure.
%   o1_names           - Names of the board, toolchain and connection objects.
%
% Board tools
%   o1board            - Commands, files, running programs and run on boot over SSH.
%   o1_video_viewer    - Show the images of a Video Stream Send block on this computer.
%
% Library
%   o1lib              - Block library (Library Browser: T3 Gemstone O1).
%   o1_make_library    - Rebuild o1lib.slx from the block System objects.
%
% Block System objects (package o1)
%   o1.IMU, o1.Barometer, o1.DigitalOutput, o1.DigitalInput, o1.PWM,
%   o1.SerialRead, o1.SerialWrite, o1.I2CRead, o1.I2CWrite, o1.SPITransfer,
%   o1.CANTransmit, o1.CANReceive, o1.UDPSend, o1.UDPReceive,
%   o1.MQTTPublish, o1.MQTTSubscribe, o1.AudioCapture, o1.AudioPlayback,
%   o1.VideoCapture, o1.VideoDisplay, o1.VideoStreamSend, o1.VideoStreamReceive,
%   o1.TIDL, o1.TaskStatistics
%
% Examples
%   o1_ex_blink_example, o1_ex_imu_example, o1_ex_esc_example,
%   o1_ex_udp_example, hil_quad_example

%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
