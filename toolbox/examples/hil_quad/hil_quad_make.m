function hil_quad_make(varargin)
%HIL_QUAD_MAKE  Build the two models of the hardware-in-the-loop example and save them in the current folder.
%
%   hil_quad_make                    hil_quad_o1.slx (controller, runs on the O1) and hil_quad_host.slx (plant, runs
%                                    on the computer), board 192.168.7.2, computer 192.168.7.1 (USB network)
%   hil_quad_make('Motors', true)    the O1 model also drives the four bench motors (motor-in-the-loop): PWM on
%                                    header pins 32/33/36/12 (GPIO12/13/16/18), 400 Hz, and sends the real IMU back
%   hil_quad_make('Board', ip, 'Host', ip)   other addresses (use '127.0.0.1' for both to test on one computer)
%
%   Packets (raw little-endian doubles, no header):
%     computer -> O1, port 25001: [t; gyro(3); roll; pitch; yaw; motors request]                       8 values
%     O1 -> computer, port 25000 (sent from O1 port 25002):
%                    [u(4); t echoed; armed; motors armed; acc(3); gyro(3); IMU status]                  14 values
%   The computer side steps once per packet from the O1, so the O1's real-time clock paces the simulation.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
ip = inputParser;
ip.addParameter('Board', '192.168.7.2');
ip.addParameter('Host', '192.168.7.1');
ip.addParameter('Motors', false);
ip.addParameter('StopTime', 'inf');
ip.addParameter('HostStopTime', '20');
ip.parse(varargin{:});
o = ip.Results;
P = hil_quad_params();
ts = num2str(P.Ts);

% ---------------------------------------------------------------- O1 side
m = 'hil_quad_o1';
if bdIsLoaded(m), close_system(m, 0); end
new_system(m);
add_block('simulink/User-Defined Functions/MATLAB System', [m '/From computer'], 'System', 'o1.UDPReceive', ...
    'Position', [40 60 180 140]);
set_param([m '/From computer'], 'LocalPort', '25001', 'DataType', 'double', 'Length', '8', 'SampleTime', ts);
add_block('simulink/User-Defined Functions/MATLAB Function', [m '/Controller'], 'Position', [260 50 420 150]);
mfb([m '/Controller'], ['function [u, t_echo, armed] = f(pkt, age)' newline ...
    '[u, t_echo, armed] = hil_quad_controller(pkt, age);' newline]);
add_line(m, 'From computer/1', 'Controller/1');
add_line(m, 'From computer/3', 'Controller/2');
add_block('simulink/Sinks/Terminator', [m '/count'], 'Position', [220 95 240 115]);
add_line(m, 'From computer/2', 'count/1');
add_block('simulink/Signal Routing/Mux', [m '/Packet'], 'Inputs', '7', 'Position', [700 40 710 260]);
add_block('simulink/Signal Attributes/Data Type Conversion', [m '/armed to double'], 'OutDataTypeStr', 'double', ...
    'Position', [470 110 520 130]);
add_line(m, 'Controller/1', 'Packet/1');
add_line(m, 'Controller/2', 'Packet/2');
add_line(m, 'Controller/3', 'armed to double/1');
add_line(m, 'armed to double/1', 'Packet/3');
if o.Motors
    add_block('simulink/Signal Routing/Selector', [m '/request'], 'InputPortWidth', '8', 'Indices', '8', ...
        'Position', [260 190 300 210]);
    add_line(m, 'From computer/1', 'request/1');
    add_block('simulink/User-Defined Functions/MATLAB Function', [m '/Motor map'], 'Position', [440 170 580 250]);
    mfb([m '/Motor map'], ['function [duty, arm, thr] = f(u, armed, request)' newline ...
        '[duty, arm, thr] = hil_quad_motor_map(u, armed, request);' newline]);
    add_line(m, 'Controller/1', 'Motor map/1');
    add_line(m, 'Controller/3', 'Motor map/2');
    add_line(m, 'request/1', 'Motor map/3');
    add_block('simulink/Signal Routing/Demux', [m '/duty'], 'Outputs', '4', 'Position', [620 300 630 420]);
    add_line(m, 'Motor map/1', 'duty/1');
    pins = {'GPIO12', 'GPIO13', 'GPIO16', 'GPIO18'};
    for k = 1:4
        b = sprintf('%s/M%d', m, k);
        add_block('simulink/User-Defined Functions/MATLAB System', b, 'System', 'o1.PWM', ...
            'Position', [700 280 + 50 * (k - 1) 820 320 + 50 * (k - 1)]);
        set_param(b, 'Pin', pins{k}, 'Frequency', '400', 'InitialDuty', '0.4', 'SafeDuty', '0.4', 'ArmInput', 'on');
        add_line(m, sprintf('duty/%d', k), [b(numel(m) + 2:end) '/1']);
        add_line(m, 'Motor map/2', [b(numel(m) + 2:end) '/2']);
        add_block('simulink/Sinks/Terminator', [b ' status'], 'Position', [850 290 + 50 * (k - 1) 870 310 + 50 * (k - 1)]);
        add_line(m, [b(numel(m) + 2:end) '/1'], [b(numel(m) + 2:end) ' status/1']);
    end
    add_block('simulink/Signal Attributes/Data Type Conversion', [m '/arm to double'], 'OutDataTypeStr', 'double', ...
        'Position', [620 180 660 200]);
    add_line(m, 'Motor map/2', 'arm to double/1');
    add_line(m, 'arm to double/1', 'Packet/4');
    add_block('simulink/Sinks/Terminator', [m '/thr'], 'Position', [620 230 640 250]);
    add_line(m, 'Motor map/3', 'thr/1');
    add_block('simulink/User-Defined Functions/MATLAB System', [m '/IMU'], 'System', 'o1.IMU', ...
        'Position', [440 470 560 560]);
    set_param([m '/IMU'], 'SampleTime', ts);
    add_line(m, 'IMU/1', 'Packet/5');
    add_line(m, 'IMU/2', 'Packet/6');
    add_block('simulink/Sinks/Terminator', [m '/temp'], 'Position', [600 520 620 540]);
    add_line(m, 'IMU/3', 'temp/1');
    add_block('simulink/Signal Attributes/Data Type Conversion', [m '/status to double'], 'OutDataTypeStr', 'double', ...
        'Position', [600 550 650 570]);
    add_line(m, 'IMU/4', 'status to double/1');
    add_line(m, 'status to double/1', 'Packet/7');
else
    add_block('simulink/Sources/Constant', [m '/no motors'], 'Value', '0', 'Position', [600 180 630 200]);
    add_block('simulink/Sources/Constant', [m '/no IMU'], 'Value', 'zeros(7,1)', 'Position', [600 220 640 240]);
    add_block('simulink/Signal Routing/Demux', [m '/split'], 'Outputs', '[3 3 1]', 'Position', [650 200 655 260]);
    add_line(m, 'no motors/1', 'Packet/4');
    add_line(m, 'no IMU/1', 'split/1');
    for k = 1:3, add_line(m, sprintf('split/%d', k), sprintf('Packet/%d', k + 4)); end
end
add_block('simulink/User-Defined Functions/MATLAB System', [m '/To computer'], 'System', 'o1.UDPSend', ...
    'Position', [760 120 880 180]);
set_param([m '/To computer'], 'RemoteAddress', o.Host, 'RemotePort', '25000', 'LocalPort', '25002');
add_line(m, 'Packet/1', 'To computer/1');
add_block('simulink/Sinks/Terminator', [m '/send status'], 'Position', [910 140 930 160]);
add_line(m, 'To computer/1', 'send status/1');
set_param(m, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', ts, 'StopTime', o.StopTime);
save_system(m);

% ---------------------------------------------------------------- computer side
h = 'hil_quad_host';
if bdIsLoaded(h), close_system(h, 0); end
new_system(h);
add_block('instrumentlib/UDP Receive', [h '/From O1'], 'Position', [40 60 160 120]);
set_param([h '/From O1'], 'LocalAddress', '0.0.0.0', 'LocalPort', '25000', 'Host', o.Board, 'Port', '25002', 'DataSize', '[14 1]', ...
    'DataType', 'double', 'ByteOrder', 'little-endian', 'EnableBlockingMode', 'on', 'Timeout', '2', ...
    'GetLatestData', 'off', 'SampleTime', ts);
add_block('simulink/Signal Routing/Demux', [h '/split'], 'Outputs', '[4 1 1 1 3 3 1]', 'Position', [200 40 205 300]);
add_line(h, 'From O1/1', 'split/1');
add_block('simulink/Sources/Digital Clock', [h '/t'], 'SampleTime', ts, 'Position', [200 340 240 360]);
add_block('simulink/User-Defined Functions/MATLAB Function', [h '/Quadrotor on gimbal'], 'Position', [300 40 460 160]);
mfb([h '/Quadrotor on gimbal'], ['function [pkt, att, rates, sp] = f(u, t)' newline ...
    '[pkt, att, rates, sp] = hil_quad_plant(u, t);' newline]);
add_line(h, 'split/1', 'Quadrotor on gimbal/1');
add_line(h, 't/1', 'Quadrotor on gimbal/2');
add_block('simulink/Sources/Constant', [h '/Motors on'], 'Value', '0', 'Position', [300 200 340 220]);
add_block('simulink/Signal Routing/Mux', [h '/to O1'], 'Inputs', '2', 'Position', [520 40 525 230]);
add_line(h, 'Quadrotor on gimbal/1', 'to O1/1');
add_line(h, 'Motors on/1', 'to O1/2');
add_block('instrumentlib/UDP Send', [h '/To O1'], 'Position', [580 110 700 160]);
set_param([h '/To O1'], 'LocalAddress', '0.0.0.0', 'Host', o.Board, 'Port', '25001', 'ByteOrder', 'little-endian', 'EnableBlockingMode', 'off');
add_line(h, 'to O1/1', 'To O1/1');
add_block('simulink/Signal Routing/Mux', [h '/log'], 'Inputs', '11', 'Position', [560 280 565 560]);
add_line(h, 't/1', 'log/1');
add_line(h, 'Quadrotor on gimbal/4', 'log/2');      % set point (3)
add_line(h, 'Quadrotor on gimbal/2', 'log/3');      % attitude (3)
add_line(h, 'Quadrotor on gimbal/3', 'log/4');      % body rates (3)
for k = 1:7, add_line(h, sprintf('split/%d', k), sprintf('log/%d', k + 4)); end
add_block('simulink/Sinks/To Workspace', [h '/hil_log'], 'VariableName', 'hil_log', 'SaveFormat', 'Array', ...
    'Position', [640 410 720 430]);
add_block('simulink/Math Operations/Reshape', [h '/row'], 'OutputDimensionality', '1-D array', ...
    'Position', [590 410 610 430]);
add_line(h, 'log/1', 'row/1');
add_line(h, 'row/1', 'hil_log/1');          % one row per step: N x 24 (see hil_quad_columns)
add_block('simulink/Sinks/Scope', [h '/Attitude'], 'NumInputPorts', '2', 'Position', [620 30 660 80]);
add_line(h, 'Quadrotor on gimbal/4', 'Attitude/1');
add_line(h, 'Quadrotor on gimbal/2', 'Attitude/2');
set_param(h, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', ts, ...
    'StopTime', o.HostStopTime, 'ReturnWorkspaceOutputs', 'on');
save_system(h);
fprintf('hil_quad_make: saved %s.slx (O1%s) and %s.slx (computer), board %s, computer %s\n', m, ...
    ternary(o.Motors, ', with motors and IMU', ''), h, o.Board, o.Host);
end

function mfb(blk, code)
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', blk);
ch.Script = code;
end

function r = ternary(c, a, b)
if c, r = a; else, r = b; end
end
