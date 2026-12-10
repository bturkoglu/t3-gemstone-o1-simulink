% Host test of the peripheral blocks (no board): Serial Read/Write, I2C Controller Read/Write, SPI Controller
% Transfer, CAN Transmit/Receive and Barometer (LPS22DF) in one model.
% 1. Simulation on the computer: every block outputs zeros and status 0.
% 2. Host build (o1_prepare_model with board false) with o1_rt_main.c: the drivers compile against the generated code
%    (their non-Linux stubs on macOS), the program runs its 1000 steps, and every block's status output, sent to
%    MATLAB each step through an O1 UDP Send block, holds the stubs' code -1 while the data outputs stay 0.
% UDP port 25170 on 127.0.0.1 (other tests use 25000-25002, 25010, 25100-25101 and 17725).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here =fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_periph_host';
port = 25170;
new_system(mdl); load_system(mdl);
sys = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
konst = @(name, value) add_block('simulink/Sources/Constant', [mdl '/' name], 'Value', value, ...
                                 'OutDataTypeStr', 'uint8', 'SampleTime', '0.001');

sys('serial_rx', 'o1.SerialRead');
set_param([mdl '/serial_rx'], 'Length', '6', 'UseHeader', 'true', 'Header', '[170 85]', ...
          'SampleTime', '0.001');
sys('serial_tx', 'o1.SerialWrite');
konst('serial_data', 'uint8([170 85 1 2 3 4])');
sys('i2c_rx', 'o1.I2CRead');
set_param([mdl '/i2c_rx'], 'Bus', '2', 'Address', '64', 'Register', '252', 'DataType', 'uint16', 'Length', '2', ...
          'ByteOrder', 'Big endian', 'SampleTime', '0.001');
sys('i2c_tx', 'o1.I2CWrite');
set_param([mdl '/i2c_tx'], 'Bus', '2', 'Address', '64', 'Register', '10');
konst('i2c_data', 'uint8(90)');
sys('spi', 'o1.SPITransfer');
set_param([mdl '/spi'], 'Device', '/dev/spidev0.1', 'Mode', '3');
konst('spi_data', 'uint8([143 0])');
sys('can_tx', 'o1.CANTransmit');
konst('can_data', 'uint8(1:8)');
sys('can_rx', 'o1.CANReceive');
set_param([mdl '/can_rx'], 'FilterByID', 'true', 'SampleTime', '0.001');
sys('baro', 'o1.Barometer');
set_param([mdl '/baro'], 'SampleTime', '0.001');

add_line(mdl, 'serial_data/1', 'serial_tx/1');
add_line(mdl, 'i2c_data/1', 'i2c_tx/1');
add_line(mdl, 'spi_data/1', 'spi/1');
add_line(mdl, 'can_data/1', 'can_tx/1');

% one double per item: status and count outputs, sums of the data outputs, barometer values
items = {'serial_rx/2', 'serial_rx/1', 'serial_tx/1', 'i2c_rx/2', 'i2c_rx/1', 'i2c_tx/1', 'spi/2', 'spi/1', ...
         'can_tx/1', 'can_rx/4', 'can_rx/2', 'can_rx/3', 'can_rx/1', 'baro/1', 'baro/2', 'baro/3'};
names = {'serial read count', 'serial read data', 'serial write status', 'i2c read status', 'i2c read data', ...
         'i2c write status', 'spi status', 'spi rx', 'can transmit status', 'can receive count', 'can receive id', ...
         'can receive length', 'can receive data', 'pressure', 'temperature', 'barometer status'};
isStatus = [1 0 1 1 0 1 1 0 1 1 0 0 0 0 0 1];
add_block('simulink/Signal Routing/Mux', [mdl '/mux'], 'Inputs', num2str(numel(items)));
for k = 1:numel(items)
    c = sprintf('dbl%d', k);
    add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/' c], 'OutDataTypeStr', 'double');
    s = sprintf('sum%d', k);
    add_block('simulink/Math Operations/Sum of Elements', [mdl '/' s]);
    add_line(mdl, items{k}, [c '/1']);
    add_line(mdl, [c '/1'], [s '/1']);
    add_line(mdl, [s '/1'], sprintf('mux/%d', k));
end
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/udp'], 'System', 'o1.UDPSend');
set_param([mdl '/udp'], 'RemoteAddress', '127.0.0.1', 'RemotePort', num2str(port));
add_block('simulink/Sinks/Terminator', [mdl '/term_udp']);
add_line(mdl, 'mux/1', 'udp/1'); add_line(mdl, 'udp/1', 'term_udp/1');
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1_periph_sim', 'SaveFormat', 'Array', ...
          'MaxDataPoints', 'inf');
add_line(mdl, 'mux/1', 'log/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '1', ...
          'ReturnWorkspaceOutputs', 'on');

% 1. simulation on the computer
simout = sim(mdl);
S = simout.o1_periph_sim;
fprintf('simulation: %d samples x %d items, largest absolute value %g\n', size(S, 1), size(S, 2), max(abs(S(:))));
assert(size(S, 1) == 1001 && size(S, 2) == numel(items), 'unexpected simulation log size');
assert(all(S(:) == 0), 'in simulation every output must be 0');

% 2. host build and run
o1_prepare_model(mdl, struct('board', false));
slbuild(mdl);
close_system(mdl, 0);
exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built');

u = udpport('datagram', 'LocalPort', port, 'Timeout', 0.05);
logf = fullfile(work, 'run.log');
[st, ~] = system(sprintf('"%s" > "%s" 2>&1', exe, logf));
pause(0.2);
got = {};
while u.NumDatagramsAvailable > 0
    d = read(u, u.NumDatagramsAvailable, 'double');
    for j = 1:numel(d), got{end + 1} = d(j).Data; end %#ok<SAGROW>
end
clear u
out = fileread(logf);
fprintf('%s\nexit %d\n', strtrim(out), st);
tok = regexp(out, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(st == 0 && ~isempty(tok) && str2double(tok{1}) == 1000, 'program did not run its 1000 steps');
G = cell2mat(cellfun(@(x) x(:)', got, 'UniformOutput', false)');
fprintf('datagrams received: %d of 1000\n', size(G, 1));
assert(size(G, 1) >= 990 && size(G, 2) == numel(items), 'too few datagrams or wrong size');
for k = 1:numel(items)
    v = unique(G(:, k))';
    fprintf('  %-20s %s\n', names{k}, mat2str(v));
end
expect = -1 * isStatus;            % stubs: open fails with -1, every step passes that code on; data stays 0
assert(all(G == expect, 'all'), 'host program outputs differ from the stubs'' codes');
disp('HOST PERIPHERALS CHECK PASSED');
