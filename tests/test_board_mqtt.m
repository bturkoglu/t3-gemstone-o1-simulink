function test_board_mqtt(ip, opts)
%TEST_BOARD_MQTT  MQTT Publish and Subscribe on the board, with the broker on this computer.
%   test_board_mqtt(ip, opts); external-mode run of about 14 s at 100 Hz. Session-only registration.
%   This computer runs tests/py/mqtt_test_broker.py on all its interfaces (a free port in 25200-25299; it publishes
%   a heartbeat, a little-endian double 1, 2, 3, ..., on o1test/host/beat every 50 ms). It is stopped 5 s into the
%   run and started again 1 s later. The model on the board publishes [k 2k 3k] on o1test/k (QoS 0), k on
%   o1test/q/k (QoS 1) and 'hello' on o1test/t/text (retained, every 0.1 s), and subscribes to o1test/k (3 doubles),
%   o1test/+ (8 bytes: cut), o1test/q/# (QoS 1), o1test/host/beat and o1test/t/# (8 bytes: zero-padded).
%   Checks: status -3 before the first connection; then all subscribed, data = the newest message (lag at most
%   10 steps), cut and padded messages with their lengths, QoS 1 both ways, heartbeat in order; while the broker is
%   away status -3/-4, counts 0, data held; subscribed again after the restart; in the broker's log one connection
%   per broker run, [k 2k 3k] as little-endian doubles on the wire, retain flag, PUBACKs, DISCONNECT at the stop;
%   0 overruns on the board.
%   opts.hostAddress (default '192.168.7.1'): this computer as the board sees it (USB network).
%   opts.port (default 0 = free one in 25200-25299); opts.useBroker (default false): use a broker that already
%     runs at opts.hostAddress:opts.port, e.g. Mosquitto with "listener <port>" and "allow_anonymous true" in its
%     configuration; the restart and broker-log checks are then skipped.
%   opts.offline (default false): build the model and simulate it for 0.1 s on the computer (blocks output zeros).
%   Needs python3 on this computer and a firewall that lets the board reach the port.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if nargin < 2, opts = struct(); end
def = struct('hostAddress', '192.168.7.1', 'port', 0, 'useBroker', false, 'offline', false);
for f = fieldnames(def)'
    if ~isfield(opts, f{1}), opts.(f{1}) = def.(f{1}); end
end
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);
procs = containers.Map();
killAll = onCleanup(@() cellfun(@(p) system(sprintf('kill %d 2>/dev/null', p)), values(procs)));
py = ''; brokerPy = fullfile(here, 'py', 'mqtt_test_broker.py');
logs = {'', ''};
port = opts.port;
if ~opts.offline && ~opts.useBroker
    py = findPython();
    range = '--port-range 25200-25299';
    if port > 0, range = sprintf('--port %d', port); end
    [pidB1, logs{1}] = startBroker(py, brokerPy, 'run1', [range ' --bind 0.0.0.0 --heartbeat o1test/host/beat 0.05']);
    procs('broker1') = pidB1;
    port = waitPort(logs{1});
    fprintf('broker on this computer, port %d\n', port);
end
if port == 0, port = 1883; end

% ---- model: everything at 100 Hz ----
mdl = 'o1_board_mqtt';
if ~opts.offline
    o1_register(false, ip);
    cleanReg = onCleanup(@() o1_unregister(false));
    o1_connect(ip);
    cleanConn = onCleanup(@() target.connection.close(n.board));
    coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
    system(sprintf('%s "pkill -x %s"', ssh, mdl));   % an older copy would hold the XCP port
end
new_system(mdl); load_system(mdl);
sys = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
broker = {'BrokerAddress', opts.hostAddress, 'BrokerPort', num2str(port)};
add_block('simulink/Sources/Counter Free-Running', [mdl '/counter'], 'NumBits', '32', 'tsamp', '0.01');
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/k'], 'OutDataTypeStr', 'double');
add_block('simulink/Math Operations/Gain', [mdl '/k123'], 'Gain', '[1;2;3]');
add_line(mdl, 'counter/1', 'k/1'); add_line(mdl, 'k/1', 'k123/1');
sys('pub_k', 'o1.MQTTPublish');
set_param([mdl '/pub_k'], 'Topic', 'o1test/k', broker{:});
add_line(mdl, 'k123/1', 'pub_k/1');
sys('pub_q1', 'o1.MQTTPublish');
set_param([mdl '/pub_q1'], 'Topic', 'o1test/q/k', 'QoS', '1', broker{:});
add_line(mdl, 'k/1', 'pub_q1/1');
add_block('simulink/Sources/Constant', [mdl '/hello'], 'Value', 'uint8(''hello'')');
sys('pub_text', 'o1.MQTTPublish');
set_param([mdl '/pub_text'], 'Topic', 'o1test/t/text', 'Retain', 'true', 'SampleTime', '0.1', broker{:});
add_line(mdl, 'hello/1', 'pub_text/1');
subs = {'sub_k', 'o1test/k', '0', 'double', '3'
        'sub_cut', 'o1test/+', '0', 'uint8', '8'
        'sub_q1', 'o1test/q/#', '1', 'double', '1'
        'sub_hb', 'o1test/host/beat', '0', 'double', '1'
        'sub_text', 'o1test/t/#', '0', 'uint8', '8'};
for s = 1:size(subs, 1)
    sys(subs{s, 1}, 'o1.MQTTSubscribe');
    set_param([mdl '/' subs{s, 1}], 'Topic', subs{s, 2}, 'QoS', subs{s, 3}, 'DataType', subs{s, 4}, ...
              'Length', subs{s, 5}, 'SampleTime', '0.01', broker{:});
end
% columns as in test_mqtt_host: 1 k | 2-4 sub_k data | 5 length | 6 count | 7 status | 8-15 sub_cut data |
% 16 length | 17 status | 18 sub_q1 data | 19 count | 20 status | 21 sub_hb data | 22 count | 23 status |
% 24-31 sub_text data | 32 length | 33 status | 34 pub_k status | 35 pub_q1 status | 36 pub_text status
items = {'k/1', 'sub_k/1', 'sub_k/2', 'sub_k/3', 'sub_k/4', 'sub_cut/1', 'sub_cut/2', 'sub_cut/4', ...
         'sub_q1/1', 'sub_q1/3', 'sub_q1/4', 'sub_hb/1', 'sub_hb/3', 'sub_hb/4', 'sub_text/1', 'sub_text/2', ...
         'sub_text/4', 'pub_k/1', 'pub_q1/1', 'pub_text/1'};
add_block('simulink/Signal Routing/Mux', [mdl '/mux'], 'Inputs', num2str(numel(items)));
for k = 1:numel(items)
    c = sprintf('dbl%d', k);
    add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/' c], 'OutDataTypeStr', 'double');
    add_line(mdl, items{k}, [c '/1']);
    add_line(mdl, [c '/1'], sprintf('mux/%d', k));
end
add_block('simulink/Signal Attributes/Rate Transition', [mdl '/rt'], 'OutPortSampleTime', '0.01');
add_line(mdl, 'mux/1', 'rt/1');
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1_bm_all', ...
          'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
add_line(mdl, 'rt/1', 'log/1');
W = 36;
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.01', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
if opts.offline
    set_param(mdl, 'StopTime', '0.1');
    simout = sim(mdl, 'ReturnWorkspaceOutputs', 'on');
    close_system(mdl, 0);
    R = rowsOf(simout.o1_bm_all.signals.values, W);
    assert(size(R, 1) == 11 && size(R, 2) == W && all(all(R(:, 2:end) == 0)), ...
           'offline: block outputs are not zero in simulation');
    fprintf('offline: %d samples x %d values, block outputs zero\n', size(R, 1), size(R, 2));
    disp('OFFLINE MODEL CHECK PASSED');
    return
end
o1_prepare_model(mdl, struct('extmode', true));
evalin('base', 'clear o1_bm_all');

% ---- run: broker stopped after 5 s, started again 1 s later ----
set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, strtrim(pid)));
exe = strtrim(exe);
pause(5);
if ~opts.useBroker
    system(sprintf('kill %d', procs('broker1')));
    pause(1);
    [pidB2, logs{2}] = startBroker(py, brokerPy, 'run2', sprintf(['--port %d --bind 0.0.0.0 ' ...
                                                                  '--heartbeat o1test/host/beat 0.05'], port));
    procs('broker2') = pidB2;
end
pause(8);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
close_system(mdl, 0);
[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program on the board ---\n%s\n', strtrim(run));

% ---- checks ----
assert(evalin('base', 'exist(''o1_bm_all'', ''var'')') == 1, 'no data uploaded');
R = rowsOf(evalin('base', 'o1_bm_all.signals.values'), W);
K = R(:, 1);
fprintf('samples %d\n', numel(K));
assert(numel(K) > 1000 && all(diff(K) == 1), 'too few samples or gaps');
subSt = R(:, [7 17 20 23 33]); pubSt = R(:, 34:36);
conn = all(subSt == 1, 2);
first = find(conn, 1);
assert(~isempty(first), 'never connected (is the broker reachable from the board at %s:%d?)', opts.hostAddress, port);
fprintf('connected after %.2f s\n', 0.01 * first);
assert(all(subSt(1:first - 1, :) <= 0, 'all') && all(R(1:first - 1, [2:6 8:16 18:19 21:22 24:32]) == 0, 'all'), ...
       'outputs before the first connection');
phases = {first + 15:numel(K)};
if ~opts.useBroker
    lost = first - 1 + find(any(subSt(first:end, :) < 0, 2), 1);
    back = lost - 1 + find(conn(lost:end), 1);
    assert(~isempty(lost) && ~isempty(back), 'the broker restart was not seen');
    fprintf('broker away from step %d, subscribed again at step %d (%.2f s later)\n', lost, back, ...
            0.01 * (back - lost));
    away = lost + 30:back - 1;
    assert(all(ismember(subSt(away, :), [-3 -4]), 'all') && all(ismember(pubSt(away, :), [-3 -4]), 'all') && ...
           all(R(away, [6 19 22]) == 0, 'all') && size(unique(R(away, 2:4), 'rows'), 1) == 1, ...
           'status, counts or held data while the broker was away');
    phases = {first + 15:lost - 1, back + 15:numel(K)};
end
for ph = phases
    r = ph{1}(:);
    kk = R(r, 2);
    lag = K(r) - kk;
    kc = arrayfun(@(i) typecast(uint8(R(i, 8:15)), 'double'), r);
    hb = R(r, 21);
    txt = all(R(r, 24:31) == [double('hello') 0 0 0], 2) & R(r, 32) == 5;
    fprintf('phase of %d steps: lag median %g max %g steps; heartbeats %d..%d\n', numel(r), median(lag), ...
            max(lag), hb(1), hb(end));
    assert(all(R(r, 3) == 2 * kk & R(r, 4) == 3 * kk) && all(lag >= 0 & lag <= 10), 'sub_k data');
    assert(all(R(r, 5) == 24) && all(pubSt(r, :) == 1, 'all'), 'sub_k length or publish status');
    assert(all(R(r, 16) == 24) && all(kc >= kk & kc <= K(r)), 'o1test/+ with 8 bytes');
    assert(all(R(r, 18) <= K(r) & R(r, 18) >= K(r) - 10), 'QoS 1 data is not recent');
    assert(all(diff(hb) >= 0) && hb(end) > hb(1), 'heartbeat not received in order');
    assert(all(txt), 'text missing or not zero-padded');
end
if ~opts.useBroker
    system(sprintf('kill %d', procs('broker2')));
    L1 = fileread(logs{1}); L2 = fileread(logs{2});
    nl = @(L, pattern) numel(regexp(L, pattern, 'lineanchors'));
    id = regexp(L1, '^CONNECT id=(\S+)', 'tokens', 'once', 'lineanchors');
    assert(nl(L1, '^CONNECT ') == 1 && nl(L2, '^CONNECT ') == 1, 'blocks do not share one connection');
    assert(nl(L1, '^SUBSCRIBE ') == 5 && nl(L2, '^SUBSCRIBE ') == 5, 'subscriptions not (re)sent');
    pk = regexp(L1, 'topic=o1test/k qos=0 dup=0 retain=0 pid=0 len=24 payload=([0-9a-f]{48})', 'tokens');
    V = cell2mat(cellfun(@(h) typecast(uint8(hex2dec(reshape(h{1}, 2, [])')), 'double')', pk, ...
                         'UniformOutput', false)');
    assert(size(V, 1) > 100 && all(V(:, 2) == 2 * V(:, 1) & V(:, 3) == 3 * V(:, 1)), 'payloads on the wire');
    fprintf('broker 1 got %d messages on o1test/k, consecutive k in %.1f %% of them\n', size(V, 1), ...
            100 * mean(diff(V(:, 1)) == 1));
    assert(contains(L1, 'topic=o1test/t/text qos=0 dup=0 retain=1 pid=0 len=5 payload=68656c6c6f'), 'retained text');
    assert(nl(L1, '^PUBACK ') > 10, 'no PUBACK from the board for QoS 1 deliveries');
    assert(nl(L2, ['^DISCONNECT id=' id{1}]) == 1, 'no DISCONNECT when the program stopped');
    assert(~contains(L1, 'ERROR') && ~contains(L2, 'ERROR'), 'the broker reported a protocol error');
end
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'overruns on the board');
disp('BOARD MQTT CHECK PASSED');
end

function py = findPython()
[st, p] = system('command -v python3');
py = strtrim(p);
if st ~= 0 || isempty(py)
    py = '/usr/bin/python3';
end
assert(isfile(py), 'python3 not found (needed for the test broker)');
end

function [pid, logFile] = startBroker(py, script, tag, args)
logFile = fullfile(pwd, ['broker_' tag '.log']);
[~, p] = system(sprintf('"%s" "%s" --log "%s" %s > /dev/null 2>&1 & echo $!', py, script, logFile, args));
pid = str2double(p);
waitPort(logFile);
end

function port = waitPort(logFile)
t = tic;
port = [];
while isempty(port) && toc(t) < 20
    if isfile(logFile)
        tok = regexp(fileread(logFile), 'PORT (\d+)', 'tokens', 'once');
        if ~isempty(tok), port = str2double(tok{1}); end
    end
    pause(0.02);
end
assert(~isempty(port), 'the test broker did not start (%s)', logFile);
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
