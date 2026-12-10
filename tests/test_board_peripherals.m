function test_board_peripherals(ip, opts)
%TEST_BOARD_PERIPHERALS  Serial, I2C, SPI, CAN and barometer blocks on the board, data seen in Simulink.
%   test_board_peripherals(ip, opts); external mode run of about 5 s at 100 Hz. Session-only registration.
%   Always:
%     - Barometer (LPS22DF, /dev/spidev0.1): every sample 50..110 kPa (sea level to about 5000 m; Ankara, 950 m: about 90 kPa) and 10..80 degC, about half of the samples
%       new (sensor at 50 Hz), no errors.
%     - SPI Controller Transfer on /dev/spidev0.1 (mode 3): the LPS22DF's WHO_AM_I reads 0xB4 every sample.
%     - I2C, on-board devices: the HDC2010 where the kernel's hdc2010 driver found it (/sys/bus/i2c/drivers/hdc2010;
%       bus 3, 0x41 on image v2026.3; found through sysfs); I2C Controller Read of its ID
%       registers 0xFC..0xFF as uint16, little endian [0x5449 0x07D0] and big endian [0x4954 0xD007]; I2C Controller
%       Write of a counter to TEMP_THR_L (0x0A, an interrupt threshold the driver does not use) and read back
%       (restored after the run); 16 bytes of the AT24C512 EEPROM at bus 2, 0x51 through a 16-bit register address,
%       compared with the kernel's eeprom file.
%   opts.serialJumper (default true): jumper GPIO-14 (pin 8, UART-MAIN1 TX) to GPIO-15 (pin 10, RX). Serial Write
%     sends [170 85 k 255-k 1 2 3 4] each sample on /dev/ttyS3 at 115200 8N1; Serial Read (header [170 85], newest)
%     must get each frame one sample later.
%   opts.spiJumper (default false): jumper GPIO-10 (pin 19, MOSI) to GPIO-9 (pin 21, MISO); SPI Controller
%     Transfer on /dev/spidev0.0 must read back what it sends in the same sample.
%   opts.canInterface (default 'vcan0'): 'vcan0' is made with sudo modprobe vcan / ip link (skipped with a message
%     when the module is missing); 'can0' is put into internal loopback at 500 kbit/s for the run (no bus needed)
%     and set down afterwards; '' skips CAN. Frames 0x123 (11-bit, 8 bytes) and 0x123 (29-bit, 3 bytes) are sent
%     each sample; filters 0x123 (11-bit), 0x123 (29-bit) and 0x124 must see 1, 1 and 0 frames.
%   opts.offline (default false): builds the same model with every block and simulates it for 0.1 s on the computer
%     (blocks output zeros there), without the board: checks the test's own model only.
%   Board preparation: SSH user in groups dialout and i2c, passwordless sudo, i2c-tools.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 2, opts = struct(); end
if ~isfield(opts, 'offline'), opts.offline = false; end
if ~isfield(opts, 'serialJumper'), opts.serialJumper = true; end
if ~isfield(opts, 'spiJumper'), opts.spiJumper = opts.offline; end
if ~isfield(opts, 'canInterface'), opts.canInterface = 'vcan0'; end
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);
sh = @(cmd) systemOut(sprintf('%s "%s"', ssh, cmd));

canIf = opts.canInterface;
canMade = false;
thrOrig = '';
hdcBus = 3; hdcAddr = hex2dec('41');      % found on the board below
eepromRef = [];
% ---- checks on the board before building ----
if ~opts.offline
    fprintf('%s\n', sh('id; ls -l /dev/ttyS3 /dev/i2c-2 /dev/spidev0.* 2>&1'));
    assert(contains(sh('test -r /dev/i2c-2 -a -w /dev/i2c-2 && echo yes'), 'yes'), ...
           'no access to /dev/i2c-2: sudo usermod -aG i2c %s, then log in again', n.default_user);
    if opts.serialJumper
        assert(contains(sh('test -r /dev/ttyS3 -a -w /dev/ttyS3 && echo yes'), 'yes'), ...
               'no access to /dev/ttyS3: sudo usermod -aG dialout %s, then log in again', n.default_user);
        ov = sh('ls /proc/device-tree/chosen/overlays 2>/dev/null');
        assert(~contains(ov, 'epwm0-gpio14') && ~contains(ov, 'epwm0-gpio5-gpio14'), ...
               'an EPWM0 overlay on GPIO14 is enabled: UART-MAIN1 TX is off (T3 docs, serial page)');
    end
    loc = regexp(sh('ls /sys/bus/i2c/drivers/hdc2010/'), '(\d+)-00([0-9a-f]{2})', 'tokens', 'once');
    assert(~isempty(loc), 'the kernel found no HDC2010 (/sys/bus/i2c/drivers/hdc2010 is empty)');
    hdcBus = str2double(loc{1}); hdcAddr = hex2dec(loc{2});
    fprintf('HDC2010 on bus %d at 0x%02X (kernel driver hdc2010)\n', hdcBus, hdcAddr);
    scan = sh(sprintf('command -v i2cdetect >/dev/null && sudo -n i2cdetect -y -r %d || echo NO_I2C_TOOLS', hdcBus));
    fprintf('--- i2cdetect -y -r %d ---\n%s\n', hdcBus, scan);
    if ~contains(scan, 'NO_I2C_TOOLS')
        thrOrig = strtrim(sh(sprintf('sudo -n i2cget -f -y %d 0x%02x 0x0a', hdcBus, hdcAddr)));
    else
        warning(['i2c-tools missing on the board: scan skipped, TEMP_THR_L not restored ' ...
                 '(sudo apt install i2c-tools)']);
    end
    eepromRef = str2num(sh('sudo -n head -c 16 /sys/bus/i2c/drivers/at24/2-0051/eeprom | od -An -tu1')); %#ok<ST2NM>

    if strcmp(canIf, 'vcan0')
        out = sh(['sudo -n modprobe vcan && (ip link show vcan0 >/dev/null 2>&1 || ' ...
                  '(sudo -n ip link add dev vcan0 type vcan && echo MADE)) && ' ...
                  'sudo -n ip link set up vcan0 && echo UP']);
        canMade = contains(out, 'MADE');
        if ~contains(out, 'UP')
            fprintf('CAN skipped: no vcan0 (%s)\n', strtrim(out));
            canIf = '';
        end
    elseif strcmp(canIf, 'can0')
        out = sh(['sudo -n ip link set can0 down && ' ...
                  'sudo -n ip link set can0 type can bitrate 500000 loopback on && ' ...
                  'sudo -n ip link set can0 up && echo UP']);
        assert(contains(out, 'UP'), 'cannot put can0 into loopback: %s', out);
    end
    o1_register(false, ip);
    cleanReg = onCleanup(@() o1_unregister(false));
    o1_connect(ip);
    cleanConn = onCleanup(@() target.connection.close(n.board));
    coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
end

% ---- model: everything at 100 Hz ----
mdl = 'o1_board_periph';
if ~opts.offline
    system(sprintf('%s "pkill -x %s"', ssh, mdl(1:min(end, 15))));   % an older copy would hold the XCP port
end
new_system(mdl); load_system(mdl);
ts = '0.01';
blk = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
konst = @(name, value) add_block('simulink/Sources/Constant', [mdl '/' name], 'Value', value, ...
                                 'OutDataTypeStr', 'uint8', 'SampleTime', ts);
logs = {};
    function logsig(src, name)
        add_block('simulink/Sinks/To Workspace', [mdl '/log_' name], 'VariableName', ['o1_pp_' name], ...
                  'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
        add_line(mdl, src, ['log_' name '/1']);
        logs{end + 1} = name;
    end

% counter k (uint8) and 255 - k
add_block('simulink/Sources/Counter Free-Running', [mdl '/counter'], 'NumBits', '8', 'tsamp', ts);
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/k'], 'OutDataTypeStr', 'uint8');
add_line(mdl, 'counter/1', 'k/1');
konst('c255', '255');
add_block('simulink/Math Operations/Sum', [mdl '/notk'], 'Inputs', '+-', 'OutDataTypeStr', 'uint8');
add_line(mdl, 'c255/1', 'notk/1'); add_line(mdl, 'k/1', 'notk/2');
logsig('k/1', 'k');

% barometer and SPI WHO_AM_I on the same device
blk('baro', 'o1.Barometer');
set_param([mdl '/baro'], 'SampleTime', ts);
logsig('baro/1', 'p'); logsig('baro/2', 't'); logsig('baro/3', 'baro_status');
blk('spi_who', 'o1.SPITransfer');
set_param([mdl '/spi_who'], 'Device', '/dev/spidev0.1', 'Mode', '3', 'Speed', '1000000');
konst('who_cmd', '[143 0]');
add_line(mdl, 'who_cmd/1', 'spi_who/1');
logsig('spi_who/1', 'who'); logsig('spi_who/2', 'who_status');

% I2C: HDC2010 (bus and address found above), EEPROM on bus 2
hb = num2str(hdcBus); ha = num2str(hdcAddr);
blk('ids_le', 'o1.I2CRead');
set_param([mdl '/ids_le'], 'Bus', hb, 'Address', ha, 'Register', '252', 'DataType', 'uint16', 'Length', '2', ...
          'SampleTime', ts);
blk('ids_be', 'o1.I2CRead');
set_param([mdl '/ids_be'], 'Bus', hb, 'Address', ha, 'Register', '252', 'DataType', 'uint16', 'Length', '2', ...
          'ByteOrder', 'Big endian', 'SampleTime', ts);
blk('thr_w', 'o1.I2CWrite');
set_param([mdl '/thr_w'], 'Bus', hb, 'Address', ha, 'Register', '10');
add_line(mdl, 'k/1', 'thr_w/1');
blk('thr_r', 'o1.I2CRead');
set_param([mdl '/thr_r'], 'Bus', hb, 'Address', ha, 'Register', '10', 'SampleTime', ts);
blk('eeprom', 'o1.I2CRead');
set_param([mdl '/eeprom'], 'Bus', '2', 'Address', '81', 'Register', '0', 'RegisterSize', '16 bit', ...
          'Length', '16', 'SampleTime', ts);
logsig('ids_le/1', 'ids_le'); logsig('ids_be/1', 'ids_be'); logsig('ids_le/2', 'ids_status');
logsig('thr_w/1', 'thr_w_status'); logsig('thr_r/1', 'thr'); logsig('thr_r/2', 'thr_status');
logsig('eeprom/1', 'eeprom'); logsig('eeprom/2', 'eeprom_status');

% serial loopback
if opts.serialJumper
    konst('hdr', '[170 85]');
    konst('tail', '[1 2 3 4]');
    add_block('simulink/Signal Routing/Vector Concatenate', [mdl '/frame'], 'NumInputs', '4');
    add_line(mdl, 'hdr/1', 'frame/1'); add_line(mdl, 'k/1', 'frame/2');
    add_line(mdl, 'notk/1', 'frame/3'); add_line(mdl, 'tail/1', 'frame/4');
    blk('ser_tx', 'o1.SerialWrite');
    add_line(mdl, 'frame/1', 'ser_tx/1');
    blk('ser_rx', 'o1.SerialRead');
    set_param([mdl '/ser_rx'], 'UseHeader', 'true', 'Header', '[170 85]', 'Length', '8', 'SampleTime', ts);
    logsig('ser_tx/1', 'ser_tx_status'); logsig('ser_rx/1', 'ser_rx'); logsig('ser_rx/2', 'ser_count');
end

% SPI loopback on the header
if opts.spiJumper
    konst('spi_tail', '[85 170]');
    add_block('simulink/Signal Routing/Vector Concatenate', [mdl '/spi_frame'], 'NumInputs', '3');
    add_line(mdl, 'k/1', 'spi_frame/1'); add_line(mdl, 'notk/1', 'spi_frame/2');
    add_line(mdl, 'spi_tail/1', 'spi_frame/3');
    blk('spi_loop', 'o1.SPITransfer');
    add_line(mdl, 'spi_frame/1', 'spi_loop/1');
    logsig('spi_frame/1', 'spi_tx'); logsig('spi_loop/1', 'spi_rx'); logsig('spi_loop/2', 'spi_status');
end

% CAN
if ~isempty(canIf)
    konst('can_tail', '[1 2 3 4 5 6]');
    add_block('simulink/Signal Routing/Vector Concatenate', [mdl '/can_frame'], 'NumInputs', '3');
    add_line(mdl, 'k/1', 'can_frame/1'); add_line(mdl, 'notk/1', 'can_frame/2');
    add_line(mdl, 'can_tail/1', 'can_frame/3');
    blk('can_tx', 'o1.CANTransmit');
    set_param([mdl '/can_tx'], 'Interface', canIf, 'ID', '291', 'Length', '8');
    add_line(mdl, 'can_frame/1', 'can_tx/1');
    konst('can_ext_data', '[7 8 9]');
    blk('can_tx_ext', 'o1.CANTransmit');
    set_param([mdl '/can_tx_ext'], 'Interface', canIf, 'ID', '291', 'Extended', 'true', 'Length', '3');
    add_line(mdl, 'can_ext_data/1', 'can_tx_ext/1');
    rx = {'can_rx', '291', 'false'; 'can_rx_ext', '291', 'true'; 'can_rx_other', '292', 'false'};
    for r = 1:3
        blk(rx{r, 1}, 'o1.CANReceive');
        set_param([mdl '/' rx{r, 1}], 'Interface', canIf, 'FilterByID', 'true', 'FilterID', rx{r, 2}, ...
                  'FilterExtended', rx{r, 3}, 'SampleTime', ts);
        logsig([rx{r, 1} '/4'], [rx{r, 1} '_count']);
    end
    logsig('can_tx/1', 'can_tx_status'); logsig('can_tx_ext/1', 'can_tx_ext_status');
    logsig('can_rx/1', 'can_rx_data'); logsig('can_rx/2', 'can_rx_id'); logsig('can_rx/3', 'can_rx_len');
    logsig('can_rx_ext/1', 'can_rx_ext_data'); logsig('can_rx_ext/2', 'can_rx_ext_id');
end

set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', ts, 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
if opts.offline
    set_param(mdl, 'StopTime', '0.1');
    simout = sim(mdl, 'ReturnWorkspaceOutputs', 'on');
    close_system(mdl, 0);
    for k = 1:numel(logs)
        x = simout.(['o1_pp_' logs{k}]);
        assert(numel(x.time) == 11, 'offline: log %s has %d samples', logs{k}, numel(x.time));
        assert(any(strcmp(logs{k}, {'k', 'spi_tx'})) || all(x.signals.values(:) == 0), ...
               'offline: block output %s is not zero in simulation', logs{k});
    end
    fprintf('offline: %d logged signals, 11 samples each, block outputs zero\n', numel(logs));
    disp('OFFLINE MODEL CHECK PASSED');
    return
end
o1_prepare_model(mdl, struct('extmode', true));
evalin('base', 'clear o1_pp_*');

% ---- run ----
set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, strtrim(pid)));
exe = strtrim(exe);
pause(5);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
close_system(mdl, 0);
[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));

% ---- restore the board ----
if ~isempty(thrOrig)
    sh(sprintf('sudo -n i2cset -f -y %d 0x%02x 0x0a %s', hdcBus, hdcAddr, thrOrig));
end
if strcmp(canIf, 'can0')
    sh('sudo -n ip link set can0 down && sudo -n ip link set can0 type can loopback off');
elseif canMade
    sh('sudo -n ip link del vcan0');
end

% ---- checks ----
for k = 1:numel(logs)
    assert(evalin('base', sprintf('exist(''o1_pp_%s'', ''var'')', logs{k})) == 1, 'no data uploaded for %s', logs{k});
end
v = @(name) evalin('base', ['o1_pp_' name]);
col = @(name) double(v(name).signals.values(:));
K = col('k'); N = numel(K);
fprintf('samples %d\n', N);
assert(N > 300, 'too few samples');
assert(all(mod(diff(K), 256) == 1), 'gaps in the uploaded samples');

P = col('p'); T = col('t'); BS = col('baro_status');
fprintf('barometer: %.1f..%.1f Pa, %.2f..%.2f C, new samples %.0f %%, errors %d\n', min(P), max(P), min(T), ...
        max(T), 100 * mean(BS == 0), nnz(BS < 0));
assert(all(BS >= 0), 'barometer read errors');
assert(all(P > 50e3 & P < 110e3), 'pressure outside 50..110 kPa');
assert(all(T > 10 & T < 80), 'temperature outside 10..80 C');
assert(mean(BS == 0) > 0.3 && mean(BS == 0) < 0.7, 'expected about one new sample every second step');

W = rowsOf(v('who').signals.values, 2);
assert(all(col('who_status') == 0) && all(W(:, 2) == 180), 'SPI WHO_AM_I of the LPS22DF is not 0xB4');

LE = rowsOf(v('ids_le').signals.values, 2); BE = rowsOf(v('ids_be').signals.values, 2);
fprintf('HDC2010 ids: little endian 0x%04X 0x%04X, big endian 0x%04X 0x%04X\n', LE(end, :), BE(end, :));
assert(all(col('ids_status') == 0), 'I2C read errors');
assert(all(LE(:, 1) == hex2dec('5449') & LE(:, 2) == hex2dec('07D0')), 'HDC2010 ids (little endian) wrong');
assert(all(BE(:, 1) == hex2dec('4954') & BE(:, 2) == hex2dec('D007')), 'HDC2010 ids (big endian) wrong');
THR = col('thr');
assert(all(col('thr_w_status') == 0) && all(col('thr_status') == 0), 'I2C write or read-back errors');
same = THR(2:end) == K(2:end) | THR(2:end) == K(1:end - 1);   % read before or after this step's write
fprintf('TEMP_THR_L read back equal to the counter (this or the previous step): %.1f %%\n', 100 * mean(same));
assert(mean(same) > 0.99, 'I2C write/read back mismatch');
E = rowsOf(v('eeprom').signals.values, 16);
assert(all(col('eeprom_status') == 0), 'EEPROM read errors');
if numel(eepromRef) == 16
    assert(all(all(E == eepromRef(:)')), 'EEPROM bytes differ from the kernel''s eeprom file');
    fprintf('EEPROM first 16 bytes equal the kernel''s eeprom file\n');
end

if opts.serialJumper
    R = rowsOf(v('ser_rx').signals.values, 8); C = col('ser_count');
    assert(all(col('ser_tx_status') == 0), 'serial write errors');
    got = C > 0;
    ok = R(:, 1) == 170 & R(:, 2) == 85 & R(:, 4) == 255 - R(:, 3) & all(R(:, 5:8) == [1 2 3 4], 2);
    late = R(2:end, 3) == K(1:end - 1);
    fprintf('serial: frames in %.1f %% of samples, count 1 in %.1f %%, k one step late in %.1f %%\n', ...
            100 * mean(got), 100 * mean(C == 1), 100 * mean(late));
    assert(all(C >= 0), 'serial read errors');
    assert(all(ok(got)), 'a received frame is malformed');
    assert(mean(C(2:end) == 1) > 0.95 && mean(late) > 0.95, 'serial frames lost or late');
end

if opts.spiJumper
    TX = rowsOf(v('spi_tx').signals.values, 4); RX = rowsOf(v('spi_rx').signals.values, 4);
    assert(all(col('spi_status') == 0) && all(TX(:) == RX(:)), 'SPI loopback: received bytes differ');
    fprintf('SPI loopback on /dev/spidev0.0: %d transfers equal\n', size(TX, 1));
end

if ~isempty(canIf)
    C1 = col('can_rx_count'); C2 = col('can_rx_ext_count'); C3 = col('can_rx_other_count');
    D = rowsOf(v('can_rx_data').signals.values, 8); ID = col('can_rx_id'); L = col('can_rx_len');
    DX = rowsOf(v('can_rx_ext_data').signals.values, 8); IDX = col('can_rx_ext_id');
    fprintf('CAN on %s: counts 0x123 %s, 0x123 ext %s, 0x124 %s\n', canIf, mat2str(unique(C1)'), ...
            mat2str(unique(C2)'), mat2str(unique(C3)'));
    assert(all(col('can_tx_status') == 0) && all(col('can_tx_ext_status') == 0), 'CAN transmit errors');
    assert(all(C1(2:end) >= 1) && all(C2(2:end) >= 1) && all(C3 == 0), 'CAN frames missing or filters wrong');
    assert(all(ID(2:end) == 291) && all(L(2:end) == 8) && all(IDX(2:end) == 2^31 + 291), 'CAN ids or length wrong');
    sameK = D(2:end, 1) == K(2:end) | D(2:end, 1) == K(1:end - 1);
    assert(all(sameK) && all(D(2:end, 2) == 255 - D(2:end, 1)) && all(all(D(2:end, 3:8) == 1:6, 2)), ...
           'CAN data wrong');
    assert(all(all(DX(2:end, :) == [7 8 9 0 0 0 0 0], 2)), 'CAN extended frame data wrong');
end

tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'overruns on the board');
disp('BOARD PERIPHERALS CHECK PASSED');
end

function out = systemOut(cmd)
[~, out] = system(cmd);
end

function R = rowsOf(values, width)
% logged vector signal -> one row per sample: 2-D column signals come as width x 1 x N, 1-D ones as N x width
if ndims(values) == 3
    R = reshape(permute(double(values), [3 1 2]), size(values, 3), []);
elseif size(values, 2) == width
    R = double(values);
else
    R = double(values)';
end
end
