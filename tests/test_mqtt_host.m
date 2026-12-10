% Host test of the MQTT blocks (no board). A model with three O1 MQTT Publish and five O1 MQTT Subscribe blocks is
% simulated (blocks output zeros), then built for this computer with o1_rt_main.c (o1_prepare_model, board false) and
% run for 8 s at 10 ms against tests/py/mqtt_test_broker.py on 127.0.0.1, which also publishes a heartbeat. The
% broker starts 1 s after the program, is stopped at 4 s and started again at 5 s. Each step the program sends its
% block outputs to MATLAB through O1 UDP Send. Checks:
%   - before the broker runs and while it is away: status -3/-4, data held, count 0, every step on time;
%   - connected: Subscribe data = the newest message published by the model a few steps earlier ([k 2k 3k] as
%     doubles), truncation to 8 bytes with length 24, zero-padding of a 5-byte text, QoS 1 both ways, the broker's
%     heartbeat (a message from outside the model) arriving in order;
%   - the broker's log: one shared connection per broker run, the payload bytes on the wire, QoS and retain flags,
%     subscriptions sent again after the restart, DISCONNECT at the end of the program.
% Ports: a free TCP port in 25200-25299 (broker) and a free UDP port in 25299 down to 25200 (results).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
py = findPython();
brokerPy = fullfile(here, 'py', 'mqtt_test_broker.py');
procs = containers.Map();                     % broker and program processes, ended on exit
killAll = onCleanup(@() cellfun(@(p) system(sprintf('kill %d 2>/dev/null', p)), values(procs)));
logs = cell(1, 3);

% free ports: the broker finds a TCP port itself; started once to learn it, then stopped
[pid, logs{1}] = startBroker(py, brokerPy, 'probe', '--port-range 25200-25299');
port = waitPort(logs{1});
system(sprintf('kill %d', pid));
[u, udpPort] = openUdp();
fprintf('broker TCP port %d, results on UDP port %d\n', port, udpPort);

mdl = 'o1_mqtt_host';
new_system(mdl); load_system(mdl);
sys = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
broker = {'BrokerAddress', '127.0.0.1', 'BrokerPort', num2str(port)};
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
% one double per item, columns of R below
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
sys('udp', 'o1.UDPSend');
set_param([mdl '/udp'], 'RemoteAddress', '127.0.0.1', 'RemotePort', num2str(udpPort));
add_block('simulink/Sinks/Terminator', [mdl '/term']);
add_line(mdl, 'mux/1', 'udp/1'); add_line(mdl, 'udp/1', 'term/1');
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1_mqtt_sim', 'SaveFormat', 'Array', ...
          'MaxDataPoints', 'inf');
add_line(mdl, 'mux/1', 'log/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.01', 'StopTime', '8', ...
          'ReturnWorkspaceOutputs', 'on');
% columns: 1 k | 2-4 sub_k data | 5 length | 6 count | 7 status | 8-15 sub_cut data | 16 length | 17 status |
% 18 sub_q1 data | 19 count | 20 status | 21 sub_hb data | 22 count | 23 status | 24-31 sub_text data | 32 length |
% 33 status | 34 pub_k status | 35 pub_q1 status | 36 pub_text status
W = 36;

% 1. simulation on the computer
simout = sim(mdl);
S = simout.o1_mqtt_sim;
if ndims(S) == 3                              % a 2-D column signal is logged as width x 1 x samples
    S = permute(S, [3 1 2]);
end
fprintf('simulation: %d samples x %d values; blocks output zeros: %d\n', size(S, 1), size(S, 2), ...
        all(all(S(:, 2:end) == 0)));
assert(size(S, 2) == W && size(S, 1) == 801 && all(all(S(:, 2:end) == 0)), 'simulation outputs are not all zero');

% 2. host build and run
o1_prepare_model(mdl, struct('board', false));
slbuild(mdl);
close_system(mdl, 0);
exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built');
runLog = fullfile(work, 'run.log');
[~, p] = system(sprintf('"%s" > "%s" 2>&1 & echo $!', exe, runLog));
progPid = str2double(p);
procs('program') = progPid;
t0 = tic;
R = zeros(0, W); tRx = zeros(0, 1);
tB1 = NaN; tKill = NaN; tB2 = NaN; pidB1 = 0; pidB2 = 0;
while toc(t0) < 15
    if isnan(tB1) && toc(t0) >= 1.0
        [pidB1, logs{2}] = startBroker(py, brokerPy, 'run1', sprintf('--port %d --heartbeat o1test/host/beat 0.05', port));
        procs('broker1') = pidB1;
        tB1 = toc(t0);
    elseif isnan(tKill) && toc(t0) >= 4.0
        system(sprintf('kill %d', pidB1));
        tKill = toc(t0);
    elseif isnan(tB2) && toc(t0) >= 5.0
        [pidB2, logs{3}] = startBroker(py, brokerPy, 'run2', sprintf('--port %d --heartbeat o1test/host/beat 0.05', port));
        procs('broker2') = pidB2;
        tB2 = toc(t0);
    end
    while u.NumDatagramsAvailable > 0
        d = read(u, u.NumDatagramsAvailable, 'double');
        for j = 1:numel(d)
            R(end + 1, :) = d(j).Data; %#ok<SAGROW>
            tRx(end + 1, 1) = toc(t0); %#ok<SAGROW>
        end
    end
    if toc(t0) > 7 && system(sprintf('kill -0 %d 2>/dev/null', progPid)) ~= 0
        break                                 % program ended
    end
    pause(0.005);
end
pause(0.3);
while u.NumDatagramsAvailable > 0
    d = read(u, u.NumDatagramsAvailable, 'double');
    for j = 1:numel(d), R(end + 1, :) = d(j).Data; tRx(end + 1, 1) = toc(t0); end %#ok<SAGROW>
end
clear u
system(sprintf('kill %d', pidB2));
out = fileread(runLog);
fprintf('--- program ---\n%s\n', strtrim(out));

% ---- checks ----
tok = regexp(out, 'steps (\d+), overruns (\d+), .*max step time ([\d.]+) ms, run time ([\d.]+) s', 'tokens', 'once');
assert(~isempty(tok) && str2double(tok{1}) == 800, 'program did not run its 800 steps');
fprintf('steps %s, overruns %s, max step time %s ms, run time %s s\n', tok{:});
% a network wait in a step would last seconds (TCP connect 3 s, CONNACK 5 s); a loaded computer adds tens of ms
assert(str2double(tok{3}) < 100 && str2double(tok{4}) < 8.5, 'a step waited, or the run took too long');
K = R(:, 1);
fprintf('datagrams %d of 800\n', numel(K));
assert(numel(K) >= 790 && all(diff(K) > 0), 'results lost or out of order');
% program time of each row = 10 ms x k; MATLAB's events on the same clock (first datagram is k = 0 at t = 0)
tp0 = min(tRx - 0.01 * K);
ev = [tB1 tKill tB2] - tp0;
fprintf('broker started at %.2f s, stopped at %.2f s, started again at %.2f s (program time)\n', ev);
T = 0.01 * K;
subSt = R(:, [7 17 20 23 33]); pubSt = R(:, 34:36);

before = T < ev(1) - 0.2;
fprintf('before the broker: Subscribe status %s, Publish status %s\n', mat2str(unique(subSt(before, :))'), ...
        mat2str(unique(pubSt(before, :))'));
assert(all(subSt(before, :) <= 0, 'all') && all(pubSt(before, :) <= 0, 'all') && ...
       all(R(before, [2:6 8:16 18:19 21:22 24:32]) == 0, 'all'), 'outputs before the broker ran');
assert(all(subSt(before & T > 0.5, :) == -3, 'all'), 'status is not -3 (not reachable) before the broker ran');

up1 = find(T > ev(1) & all(subSt == 1, 2) & T < ev(2) - 0.05);
assert(~isempty(up1), 'never connected to the first broker');
fprintf('connected %.2f s after the broker started\n', T(up1(1)) - ev(1));
up2 = find(T > ev(3) & all(subSt == 1, 2));
assert(~isempty(up2), 'never connected again after the broker restart');
fprintf('connected again %.2f s after the restart\n', T(up2(1)) - ev(3));
for phase = {up1(15:end), up2(15:end)}     % from the 15th connected step on (the text block runs every 0.1 s)
    r = phase{1};
    kk = R(r, 2);                             % k of the newest message received
    lag = K(r) - kk;
    assert(all(R(r, 3) == 2 * kk & R(r, 4) == 3 * kk), 'sub_k data is not [k 2k 3k]');
    assert(all(lag >= 0 & lag <= 10) && median(lag) <= 2, 'sub_k data is not the newest message');
    assert(all(R(r, 5) == 24) && abs(sum(R(r, 6)) - numel(r)) <= 0.05 * numel(r) + 3 && ...
           all(pubSt(r, :) == 1, 'all'), 'sub_k length/count or publish status wrong');
    % o1test/+ with 8 bytes: the first double of the newest message (read a moment after sub_k: may be newer)
    kc = arrayfun(@(i) typecast(uint8(R(i, 8:15)), 'double'), r);
    assert(all(R(r, 16) == 24) && all(kc >= kk & kc <= K(r)) && mean(kc == kk) > 0.9, ...
           'o1test/+ with 8 bytes: not the first 8 bytes of the newest message');
    assert(all(R(r, 18) <= K(r) & R(r, 18) >= K(r) - 10), 'QoS 1 data is not recent');
    hb = R(r, 21);
    assert(all(diff(hb) >= 0) && hb(end) > hb(1) && all(R(r, 22) >= 0), 'heartbeat not received in order');
    txt = all(R(r, 24:31) == [double('hello') 0 0 0], 2) & R(r, 32) == 5;   % published every 0.1 s
    first = find(txt, 1);
    assert(~isempty(first) && first <= 15 && all(txt(first:end)), 'text missing or not zero-padded');
    fprintf(['phase of %d steps: lag median %g max %g steps; 8-byte block equal to sub_k in %.1f %%; ' ...
             'heartbeats %d..%d; text from step %d\n'], numel(r), median(lag), max(lag), 100 * mean(kc == kk), ...
            hb(1), hb(end), first);
end
away = T > ev(2) + 0.3 & T < ev(3);
fprintf('broker away: Subscribe status %s, Publish status %s\n', mat2str(unique(subSt(away, :))'), ...
        mat2str(unique(pubSt(away, :))'));
assert(any(away) && all(ismember(subSt(away, :), [-3 -4]), 'all') && all(ismember(pubSt(away, :), [-3 -4]), 'all'), ...
       'status while the broker was away');
assert(all(R(away, [6 19 22]) == 0, 'all') && size(unique(R(away, 2:4), 'rows'), 1) == 1, ...
       'counts not 0 or data not held while the broker was away');

% broker logs
L1 = fileread(logs{2}); L2 = fileread(logs{3});
nl = @(L, pattern) numel(regexp(L, pattern, 'lineanchors'));
id = regexp(L1, '^CONNECT id=(\S+)', 'tokens', 'once', 'lineanchors');
fprintf('client ID %s; broker 1: %d CONNECT, %d SUBSCRIBE; broker 2: %d CONNECT, %d SUBSCRIBE\n', id{1}, ...
        nl(L1, '^CONNECT '), nl(L1, '^SUBSCRIBE '), nl(L2, '^CONNECT '), nl(L2, '^SUBSCRIBE '));
assert(nl(L1, '^CONNECT ') == 1 && nl(L2, '^CONNECT ') == 1, 'blocks do not share one connection');
assert(nl(L1, '^SUBSCRIBE ') == 5 && nl(L2, '^SUBSCRIBE ') == 5, 'subscriptions not (re)sent');
assert(contains(L1, 'filter=o1test/q/# qos=1 granted=1'), 'QoS 1 subscription missing');
pk = regexp(L1, 'topic=o1test/k qos=0 dup=0 retain=0 pid=0 len=24 payload=([0-9a-f]{48})', 'tokens');
V = cell2mat(cellfun(@(h) typecast(uint8(hex2dec(reshape(h{1}, 2, [])')), 'double')', pk, 'UniformOutput', false)');
assert(size(V, 1) > 100 && all(V(:, 2) == 2 * V(:, 1) & V(:, 3) == 3 * V(:, 1)) && all(diff(V(:, 1)) == 1), ...
       'payloads on the wire are not [k 2k 3k] as little-endian doubles, one per step');
fprintf('broker 1 got %d messages on o1test/k, k = %d..%d, each [k 2k 3k]\n', size(V, 1), V(1, 1), V(end, 1));
assert(~isempty(regexp(L1, 'topic=o1test/q/k qos=1 dup=0 retain=0 pid=[1-9]\d* len=8', 'once')), 'QoS 1 publish');
assert(contains(L1, 'topic=o1test/t/text qos=0 dup=0 retain=1 pid=0 len=5 payload=68656c6c6f'), 'retained text');
assert(nl(L1, '^PUBACK ') > 10, 'no PUBACK from the program for QoS 1 deliveries');
assert(nl(L2, ['^DISCONNECT id=' id{1}]) == 1, 'no DISCONNECT when the program ended');
assert(~contains(L1, 'ERROR') && ~contains(L2, 'ERROR'), 'the broker reported a protocol error');
disp('HOST MQTT CHECK PASSED');

function py = findPython()
% python3 on the PATH, else the one that comes with macOS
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

function [u, port] = openUdp()
for port = 25299:-1:25200
    try
        u = udpport('datagram', 'LocalPort', port, 'Timeout', 0.05);
        return
    catch
    end
end
error('no free UDP port in 25200-25299');
end
