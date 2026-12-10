function o1_make_examples(which)
%O1_MAKE_EXAMPLES  Build and save the example models in toolbox/examples/<name>/<name>.slx.
%   o1_make_examples            all examples
%   o1_make_examples('blink')   one of: blink, imu, esc, udp
%   The models are saved as distributed; each folder also has a live script (<name>_example.m) that explains and
%   runs the example. Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
all = {'blink', 'imu', 'esc', 'udp'};
if nargin < 1, which = all; end
if ischar(which), which = {which}; end
here = fileparts(mfilename('fullpath'));
for k = 1:numel(which)
    name = ['o1_ex_' which{k}];
    folder = fullfile(here, which{k});
    if ~isfolder(folder), mkdir(folder); end
    if bdIsLoaded(name), close_system(name, 0); end
    new_system(name);
    feval(['make_' which{k}], name);
    set_param(name, 'DefaultParameterBehavior', 'Tunable', 'Creator', 'the t3-gemstone-o1-simulink authors', ...
        'ModifiedByFormat', 'the t3-gemstone-o1-simulink authors', 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', ...
        'StopTime', 'inf');
    Simulink.BlockDiagram.arrangeSystem(name);
    save_system(name, fullfile(folder, [name '.slx']));
    close_system(name, 0);
    fprintf('saved %s\n', fullfile(folder, [name '.slx']));
end
end

function b = sys(m, name, cls, pos)
b = [m '/' name];
add_block('simulink/User-Defined Functions/MATLAB System', b, 'System', cls, 'Position', pos);
end

function make_blink(m)
% 1 Hz square wave on header pin 11 (GPIO17); header pin 13 (GPIO27) read back. A jumper from pin 11 to pin 13 makes
% the input follow the output.
set_param(m, 'FixedStep', '0.01');
add_block('simulink/Sources/Pulse Generator', [m '/1 Hz'], 'PulseType', 'Sample based', 'Period', '100', ...
    'PulseWidth', '50', 'SampleTime', '0.01', 'Position', [40 50 90 90]);
b = sys(m, 'GPIO17 (pin 11)', 'o1.DigitalOutput', [160 50 280 90]);
set_param(b, 'Line', 'GPIO17', 'SafeValue', 'Low');
add_line(m, '1 Hz/1', 'GPIO17 (pin 11)/1');
add_block('simulink/Sinks/Terminator', [m '/write status'], 'Position', [320 60 340 80]);
add_line(m, 'GPIO17 (pin 11)/1', 'write status/1');
b = sys(m, 'GPIO27 (pin 13)', 'o1.DigitalInput', [160 140 280 180]);
set_param(b, 'Line', 'GPIO27', 'SampleTime', '0.01');
add_block('simulink/Sinks/Scope', [m '/Output and input'], 'NumInputPorts', '2', 'Position', [360 110 400 170]);
add_line(m, '1 Hz/1', 'Output and input/1');
add_line(m, 'GPIO27 (pin 13)/1', 'Output and input/2');
add_block('simulink/Sinks/Terminator', [m '/read status'], 'Position', [320 180 340 200]);
add_line(m, 'GPIO27 (pin 13)/2', 'read status/1');
end

function make_imu(m)
% On-board ICM-20948 at 1 kHz: acceleration, angular rate and the size of the acceleration (9.81 m/s^2 at rest).
set_param(m, 'FixedStep', '0.001');
b = sys(m, 'IMU', 'o1.IMU', [40 40 160 160]);
set_param(b, 'AccelRange', '4 g', 'SampleTime', '0.001');
add_block('simulink/Sinks/Scope', [m '/Acceleration'], 'Position', [320 30 360 70]);
add_block('simulink/Sinks/Scope', [m '/Angular rate'], 'Position', [320 90 360 130]);
add_line(m, 'IMU/1', 'Acceleration/1');
add_line(m, 'IMU/2', 'Angular rate/1');
add_block('simulink/Math Operations/Math Function', [m '/norm'], 'Operator', 'magnitude^2', ...
    'Position', [220 170 260 200]);
add_block('simulink/Math Operations/Sum of Elements', [m '/sum'], 'Position', [280 170 310 200]);
add_block('simulink/Math Operations/Math Function', [m '/sqrt'], 'Operator', 'sqrt', 'Position', [330 170 370 200]);
add_block('simulink/Sinks/Display', [m '/|a|'], 'Position', [400 170 480 200]);
add_line(m, 'IMU/1', 'norm/1'); add_line(m, 'norm/1', 'sum/1'); add_line(m, 'sum/1', 'sqrt/1');
add_line(m, 'sqrt/1', '|a|/1');
add_block('simulink/Sinks/Display', [m '/Temperature (degC)'], 'Position', [220 220 300 250]);
add_line(m, 'IMU/3', 'Temperature (degC)/1');
add_block('simulink/Sinks/Display', [m '/Status'], 'Position', [220 270 300 300]);
add_line(m, 'IMU/4', 'Status/1');
end

function make_esc(m)
% One ESC (or servo-style input) on header pin 32 (GPIO12), 400 Hz, 1000-2000 us. Throttle (percent) and Arm are
% tuned while the model runs. Throttle is limited to 65 %, rises at most 50 % per second, falls at once, and starts
% from zero on every arm. Disarmed, stopped, crashed or killed: the pin outputs the 1000 us idle pulse.
set_param(m, 'FixedStep', '0.0025');
add_block('simulink/Sources/Constant', [m '/Throttle (%)'], 'Value', '0', 'SampleTime', '0.0025', ...
    'Position', [30 40 90 70]);
add_block('simulink/Sources/Constant', [m '/Arm (0 or 1)'], 'Value', '0', 'SampleTime', '0.0025', ...
    'Position', [30 110 90 140]);
add_block('simulink/User-Defined Functions/MATLAB Function', [m '/Throttle limit and ramp'], ...
    'Position', [160 40 320 140]);
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', [m '/Throttle limit and ramp']);
ch.Script = ['function duty = ramp(throttle, arm)' newline ...
    '% throttle in percent; duty cycle of a 400 Hz PWM with 1000-2000 us pulses' newline ...
    'Ts = 0.0025;            % model step (s)' newline ...
    'persistent thr' newline ...
    'if isempty(thr), thr = 0; end' newline ...
    'target = min(max(throttle, 0), 65);' newline ...
    'if arm == 0' newline ...
    '    thr = 0;            % disarmed: start from zero on the next arm' newline ...
    'elseif target < thr' newline ...
    '    thr = target;       % less throttle at once' newline ...
    'else' newline ...
    '    thr = min(thr + 50 * Ts, target);   % more throttle at most 50 % per second' newline ...
    'end' newline ...
    'duty = (1000 + 10 * thr) * 1e-6 * 400;' newline];
b = sys(m, 'ESC (pin 32, GPIO12)', 'o1.PWM', [400 40 530 110]);
set_param(b, 'Pin', 'GPIO12', 'Frequency', '400', 'InitialDuty', '0.4', 'SafeDuty', '0.4', 'ArmInput', 'on');
add_line(m, 'Throttle (%)/1', 'Throttle limit and ramp/1');
add_line(m, 'Arm (0 or 1)/1', 'Throttle limit and ramp/2');
add_line(m, 'Throttle limit and ramp/1', 'ESC (pin 32, GPIO12)/1');
add_line(m, 'Arm (0 or 1)/1', 'ESC (pin 32, GPIO12)/2');
add_block('simulink/Sinks/Display', [m '/PWM status'], 'Position', [570 60 630 90]);
add_line(m, 'ESC (pin 32, GPIO12)/1', 'PWM status/1');
add_block('simulink/Sinks/Display', [m '/Duty'], 'Position', [400 150 470 180]);
add_line(m, 'Throttle limit and ramp/1', 'Duty/1');
end

function make_udp(m)
% Streams the IMU to the computer without external mode: one datagram of 7 singles [t; acc; gyro] every 5 ms to
% 192.168.7.1 port 25010 (read it with udpport, see the live script).
set_param(m, 'FixedStep', '0.005');
b = sys(m, 'IMU', 'o1.IMU', [40 60 160 160]);
set_param(b, 'SampleTime', '0.005');
add_block('simulink/Sources/Digital Clock', [m '/t'], 'SampleTime', '0.005', 'Position', [60 20 100 40]);
add_block('simulink/Signal Routing/Mux', [m '/packet'], 'Inputs', '3', 'Position', [230 20 235 140]);
add_line(m, 't/1', 'packet/1'); add_line(m, 'IMU/1', 'packet/2'); add_line(m, 'IMU/2', 'packet/3');
add_block('simulink/Signal Attributes/Data Type Conversion', [m '/single'], 'OutDataTypeStr', 'single', ...
    'Position', [270 65 320 95]);
add_line(m, 'packet/1', 'single/1');
b = sys(m, 'To computer', 'o1.UDPSend', [360 50 480 110]);
set_param(b, 'RemoteAddress', '192.168.7.1', 'RemotePort', '25010', 'LocalPort', '0');
add_line(m, 'single/1', 'To computer/1');
add_block('simulink/Sinks/Terminator', [m '/send status'], 'Position', [520 70 540 90]);
add_line(m, 'To computer/1', 'send status/1');
add_block('simulink/Sinks/Terminator', [m '/temp'], 'Position', [200 160 220 180]);
add_line(m, 'IMU/3', 'temp/1');
add_block('simulink/Sinks/Terminator', [m '/imu status'], 'Position', [200 190 220 210]);
add_line(m, 'IMU/4', 'imu status/1');
end
