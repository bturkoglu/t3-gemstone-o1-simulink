% Host test of the UDP blocks (no board): a model with O1 UDP Receive -> gain 2 -> O1 UDP Send is built for the Mac
% with o1_rt_main.c and run for 4 s while MATLAB (udpport) sends [1 2 3 4]+k to it every 10 ms and reads the replies.
% Checks: replies equal 2x the newest datagram, count/age outputs are sane, wrong-size datagrams are ignored,
% and the program never blocks (it finishes its steps on time even when nothing arrives at the start).
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_udp_host';
new_system(mdl); load_system(mdl);
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/rx'], 'System', 'o1.UDPReceive');
set_param([mdl '/rx'], 'LocalPort', '25101', 'DataType', 'double', 'Length', '4', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/cnt'], 'OutDataTypeStr', 'double');
add_block('simulink/Signal Routing/Mux', [mdl '/mux'], 'Inputs', '3');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/tx'], 'System', 'o1.UDPSend');
set_param([mdl '/tx'], 'RemoteAddress', '127.0.0.1', 'RemotePort', '25100');
add_block('simulink/Sinks/Terminator', [mdl '/term']);
add_line(mdl, 'rx/1', 'gain/1'); add_line(mdl, 'gain/1', 'mux/1'); add_line(mdl, 'rx/3', 'mux/2');
add_line(mdl, 'rx/2', 'cnt/1'); add_line(mdl, 'cnt/1', 'mux/3'); add_line(mdl, 'mux/1', 'tx/1');
add_line(mdl, 'tx/1', 'term/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '4');
sim(mdl);   % blocks do nothing in simulation on the computer
o1_prepare_model(mdl, struct('board', false));
slbuild(mdl);
close_system(mdl, 0);
exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built');

u = udpport('datagram', 'LocalPort', 25100, 'Timeout', 0.05);
logf = fullfile(work, 'run.log');
system(sprintf('"%s" > "%s" 2>&1 &', exe, logf));
pause(0.5);                                   % program runs with nothing arriving first
sent = 0; got = {}; tsend = [];
t0 = tic;
while toc(t0) < 2.5
    k = sent;
    write(u, [1 2 3 4] + k, 'double', '127.0.0.1', 25101);
    tsend(end + 1) = toc(t0); %#ok<SAGROW>
    write(u, uint8(1:7), 'uint8', '127.0.0.1', 25101);          % wrong size: must be ignored
    sent = sent + 1;
    pause(0.01);
    while u.NumDatagramsAvailable > 0
        d = read(u, u.NumDatagramsAvailable, 'double');
        for j = 1:numel(d), got{end + 1} = d(j).Data; end %#ok<AGROW>
    end
end
t1 = tic;                                     % until the program has ended (its summary is in the log), at most 10 s
while toc(t1) < 10 && ~contains(fileread(logf), 'steps ')
    pause(0.1);
    while u.NumDatagramsAvailable > 0
        d = read(u, u.NumDatagramsAvailable, 'double');
        for j = 1:numel(d), got{end + 1} = d(j).Data; end %#ok<AGROW>
    end
end
pause(0.1);
while u.NumDatagramsAvailable > 0
    d = read(u, u.NumDatagramsAvailable, 'double');
    for j = 1:numel(d), got{end + 1} = d(j).Data; end %#ok<AGROW>
end
clear u
out = fileread(logf);
fprintf('%s\n', strtrim(out));
G = cell2mat(cellfun(@(x) x(:)', got, 'UniformOutput', false)');
fprintf('sent %d, replies %d\n', sent, size(G, 1));
assert(size(G, 2) == 6, 'reply should hold 6 doubles');
before = G(G(:, 5) < 0, :);                   % age -1: nothing received yet
after = G(G(:, 5) >= 0, :);
assert(~isempty(before) && all(all(before(:, 1:4) == 0)), 'before the first datagram data must be zeros');
d = after(:, 1:4) / 2 - [1 2 3 4];            % = k of the newest datagram, same on all four
assert(all(abs(d - d(:, 1)) < 1e-12, 'all') && all(d(:, 1) == round(d(:, 1))) && all(d(:, 1) >= 0) && ...
       all(d(:, 1) <= sent - 1), 'replies are not 2x a sent datagram');
assert(all(diff(d(:, 1)) >= 0), 'newest datagram went backwards');
assert(max(d(:, 1)) == sent - 1, 'last datagram never seen');
live = after(1:find(d(:, 1) == sent - 1, 1), :);
maxgap = max(diff(tsend));                    % MATLAB's own send loop stalls at times; age must follow it
fprintf('age while flowing: median %.4f s, max %.4f s; largest gap between sends %.4f s\n', ...
        median(live(:, 5)), max(live(:, 5)), maxgap);
assert(median(live(:, 5)) < 0.03, 'age too large while datagrams were flowing');
assert(max(live(:, 5)) <= maxgap + 0.03, 'age larger than the largest gap between sends');
assert(after(end, 5) > 1.0, 'age did not grow after the sender stopped');
assert(sum(after(:, 6)) >= 0.9 * sent && sum(after(:, 6)) <= sent, 'count output does not match datagrams sent');
assert(contains(out, 'steps 4000'), 'program did not run its 4000 steps');
disp('HOST UDP CHECK PASSED');
