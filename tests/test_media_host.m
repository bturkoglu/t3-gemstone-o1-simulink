% Host test of the ALSA Audio Capture/Playback, V4L2 Video Capture and Task Statistics blocks (no board).
% A multitasking model (base 1 ms; audio frames of 10 ms; camera and slow statistics at 50 ms) is simulated on the
% computer, then built for the Mac with o1_rt_main.c and run for 2 s with MAT-file logging of the block outputs.
% Checks:
%   - simulation on the computer: every block outputs zeros;
%   - host build: the audio and video drivers are the non-Linux stubs (status -1, zeros, counters 0);
%   - Task Statistics against the summary the main prints at exit: steps 0, 1, 2, ... in every sample of its own
%     rate (base and the 50 ms task), the last sample's largest lateness equal to the printed one, largest step
%     time not above the printed one and equal to the largest "last step time" seen, overruns not above the printed
%     ones, load equal to the logged step times over each window; a block reading the base rate from the 50 ms
%     thread; a block asking for a rate the model does not have outputs -1.
% Timing on macOS says nothing about the board.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_media_host';
N = 2000; step = 0.001; win = 0.5;
new_system(mdl); load_system(mdl);
sysblk = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
logblk = @(name, var) add_block('simulink/Sinks/To Workspace', [mdl '/' name], 'VariableName', var, ...
                                'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');

% audio: capture -> playback, 48 kHz mono, 480-sample frames (10 ms)
sysblk('mic', 'o1.AudioCapture');
set_param([mdl '/mic'], 'Device', 'plughw:1,0', 'SampleRate', '48000', 'Channels', '1', 'FrameSize', '480');
sysblk('spk', 'o1.AudioPlayback');
set_param([mdl '/spk'], 'Device', 'plughw:1,0', 'SampleRate', '48000', 'Channels', '1', 'FrameSize', '480');
add_line(mdl, 'mic/1', 'spk/1');
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/a_sum_dbl'], 'OutDataTypeStr', 'double');
add_block('simulink/Math Operations/Sum of Elements', [mdl '/a_sum'], 'OutDataTypeStr', 'double', ...
          'AccumDataTypeStr', 'double');
add_line(mdl, 'mic/1', 'a_sum_dbl/1'); add_line(mdl, 'a_sum_dbl/1', 'a_sum/1');
add_block('simulink/Signal Routing/Mux', [mdl '/a_mux'], 'Inputs', '5');
for k = 1:2
    add_block('simulink/Signal Attributes/Data Type Conversion', sprintf('%s/a_c%d', mdl, k), 'OutDataTypeStr', 'double');
    add_block('simulink/Signal Attributes/Data Type Conversion', sprintf('%s/p_c%d', mdl, k), 'OutDataTypeStr', 'double');
    add_line(mdl, sprintf('mic/%d', k + 1), sprintf('a_c%d/1', k)); add_line(mdl, sprintf('a_c%d/1', k), sprintf('a_mux/%d', k));
    add_line(mdl, sprintf('spk/%d', k), sprintf('p_c%d/1', k)); add_line(mdl, sprintf('p_c%d/1', k), sprintf('a_mux/%d', k + 2));
end
add_line(mdl, 'a_sum/1', 'a_mux/5');
logblk('a_log', 'o1m_audio');                 % [capture status, overruns, playback status, underruns, sum(audio)]
add_line(mdl, 'a_mux/1', 'a_log/1');

% video: 640 x 480 RGB at 50 ms
sysblk('cam', 'o1.VideoCapture');
set_param([mdl '/cam'], 'Device', '/dev/video0', 'Width', '640', 'Height', '480', 'PixelFormat', 'YUYV', ...
          'OutputFormat', 'RGB', 'SampleTime', '0.05');
add_block('simulink/Math Operations/Sum of Elements', [mdl '/v_sum'], 'OutDataTypeStr', 'double', ...
          'AccumDataTypeStr', 'double');
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/v_c'], 'OutDataTypeStr', 'double');
add_block('simulink/Signal Routing/Mux', [mdl '/v_mux'], 'Inputs', '2');
add_line(mdl, 'cam/1', 'v_sum/1'); add_line(mdl, 'cam/2', 'v_c/1');
add_line(mdl, 'v_c/1', 'v_mux/1'); add_line(mdl, 'v_sum/1', 'v_mux/2');
logblk('v_log', 'o1m_video');                 % [status, sum(image)]
add_line(mdl, 'v_mux/1', 'v_log/1');

% task statistics: own rate at 1 ms and at 50 ms, base rate read from the 50 ms thread, a rate that does not exist
stats = {'ts_base', '-1', '0.001', 'o1m_ts_base'
         'ts_slow', '-1', '0.05', 'o1m_ts_slow'
         'ts_cross', '0', '0.05', 'o1m_ts_cross'
         'ts_none', '7', '0.05', 'o1m_ts_none'};
for k = 1:size(stats, 1)
    b = stats{k, 1};
    sysblk(b, 'o1.TaskStatistics');
    set_param([mdl '/' b], 'Rate', stats{k, 2}, 'LoadWindow', num2str(win), 'SampleTime', stats{k, 3});
    add_block('simulink/Signal Routing/Mux', [mdl '/' b '_mux'], 'Inputs', '6');
    for j = 1:6
        add_line(mdl, sprintf('%s/%d', b, j), sprintf('%s_mux/%d', b, j));
    end
    logblk([b '_log'], stats{k, 4});
    add_line(mdl, [b '_mux/1'], [b '_log/1']);
end

set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', num2str(step), ...
          'StopTime', num2str(N * step), 'ReturnWorkspaceOutputs', 'on');

% 1) simulation on the computer: zeros everywhere
so = sim(mdl);
names = {'o1m_audio', 'o1m_video', 'o1m_ts_base', 'o1m_ts_slow', 'o1m_ts_cross', 'o1m_ts_none'};
for k = 1:numel(names)
    v = so.get(names{k});
    assert(~isempty(v.signals.values) && all(v.signals.values(:) == 0), '%s not zero in simulation', names{k});
end
fprintf('simulation on the computer: all block outputs zero (%d base samples)\n', size(so.get('o1m_ts_base').signals.values, 1));

% 2) host build with o1_rt_main.c, multitasking, MAT-file logging
o1_prepare_model(mdl, struct('board', false, 'multitasking', true));
% MAT-file logging (after the switch to ert.tlc, which resets it); o1_rt_main.c writes <model>.mat at the end
set_param(mdl, 'MatFileLogging', 'on');
slbuild(mdl);
close_system(mdl, 0);
exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built');
[st, out] = system(['"' exe '" 2>&1']);
fprintf('%s\nexit %d\n', strtrim(out), st);
assert(st == 0, 'program did not end cleanly');
assert(contains(out, 'multitasking, 2 slower rate(s)'), 'model did not run as multitasking with 3 rates');
sm = regexp(out, ['steps (\d+), overruns (\d+), resyncs (\d+), max wake-up lateness ([\d.]+) ms, ' ...
                  'max step time ([\d.]+) ms'], 'tokens', 'once');
assert(~isempty(sm), 'no summary line');
sm = str2double(sm);
t2 = regexp(out, 'task 2 \(every (\d+) steps\): runs (\d+), overruns (\d+), max step time ([\d.]+) ms', ...
            'tokens', 'once');
assert(~isempty(t2), 'no summary line for task 2');
t2 = str2double(t2);
assert(sm(1) == N && t2(1) == 50 && t2(2) == N / 50, 'unexpected step counts in the summary');
matf = fullfile(work, [mdl '.mat']);
assert(isfile(matf), 'no MAT file written');
L = load(matf);
val = @(v) double(L.(['rt_' v]).signals.values);

% stubs (non-Linux drivers)
A = val('o1m_audio'); V = val('o1m_video');
fprintf('audio: %d frames, capture status %s, playback status %s; video: %d samples, status %s\n', size(A, 1), ...
        mat2str(unique(A(:, 1))'), mat2str(unique(A(:, 3))'), size(V, 1), mat2str(unique(V(:, 1))'));
assert(size(A, 1) == N / 10 && all(A(:, 1) == -1) && all(A(:, 3) == -1) && all(A(:, [2 4 5]) == 0, 'all'), ...
       'audio blocks: expected the host stubs (status -1, zeros)');
assert(size(V, 1) == N / 50 && all(V(:, 1) == -1) && all(V(:, 2) == 0), 'video block: expected the host stub');

% Task Statistics, base rate
B = val('o1m_ts_base');                       % columns: steps overruns maxLate stepTime maxStepTime load
assert(size(B, 1) == N, 'base statistics: %d samples, want %d', size(B, 1), N);
assert(isequal(B(:, 1)', 0:N - 1), 'base steps are not 0, 1, 2, ... in successive samples');
assert(all(diff(B(:, 2)) >= 0) && B(end, 2) <= sm(2) && sm(2) <= B(end, 2) + 1, 'base overruns disagree');
assert(all(diff(B(:, 3)) >= 0) && all(B(:, 3) >= 0), 'base max lateness not monotone');
fprintf('base: last sample steps %d, overruns %d, max lateness %.6f ms (printed %.3f), max step time %.6f ms (printed %.3f)\n', ...
        B(end, 1), B(end, 2), 1e3 * B(end, 3), sm(4), 1e3 * B(end, 5), sm(5));
assert(abs(1e3 * B(end, 3) - sm(4)) <= 0.0005 + 1e-9, 'base max lateness differs from the printed one');
assert(1e3 * B(end, 5) <= sm(5) + 0.0005 + 1e-9, 'base max step time above the printed one');
assert(B(end, 5) == max(B(:, 4)) && all(diff(B(:, 5)) >= 0), 'base max step time is not the largest step time seen');
% load over each window = (sum of the step times in it) / (window length). Sample i (steps = i-1) sees the time of
% step i-2, so cumsum of the logged step times is the sum the main had when the block read it. Before the first
% window ends the load (since the start) changes every sample; afterwards it holds for a whole window.
busy = cumsum(B(:, 4));
chg = find(diff(B(:, 6)) ~= 0) + 1;
held = diff([chg; N + 1]);
ends = chg(held >= 0.9 * win / step | (chg == chg(end) & B(chg, 1) >= 0.9 * win / step));
worst = 0; prev = 0;
for c = ends(:)'
    if prev == 0
        est = busy(c) / (c * step);           % first window starts with the timed loop, one step before step 0
    else
        est = (busy(c) - busy(prev)) / ((c - prev) * step);
    end
    worst = max(worst, abs(B(c, 6) - est) / max(est, 1e-6));
    prev = c;
end
fprintf('base load: windows ended at steps %s, load %s, largest relative difference to the logged step times %.3f\n', ...
        mat2str(B(ends, 1)'), mat2str(B(ends, 6)', 3), worst);
assert(all(B(:, 6) >= 0 & B(:, 6) <= 1), 'load outside 0..1');
assert(numel(ends) >= 3 && worst < 0.1, 'load does not match the logged step times');

% Task Statistics, 50 ms rate (task 2)
S = val('o1m_ts_slow');
fprintf('task 2: samples %d, last steps %d, overruns %d (printed %d), max step time %.6f ms (printed %.3f), max lateness %.6f ms\n', ...
        size(S, 1), S(end, 1), S(end, 2), t2(3), 1e3 * S(end, 5), t2(4), 1e3 * S(end, 3));
assert(isequal(S(:, 1)', 0:t2(2) - 1), 'task 2 steps are not 0, 1, 2, ...');
assert(S(end, 2) <= t2(3), 'task 2 overruns above the printed ones');
assert(1e3 * S(end, 5) <= t2(4) + 0.0005 + 1e-9 && S(end, 5) == max(S(:, 4)), 'task 2 max step time disagrees');
assert(all(S(:, 3) >= 0 & S(:, 3) < 0.05), 'task 2 lateness implausible');

% base rate read from the 50 ms thread: released after base step 50 j, so at least 50 j base steps are done
C = val('o1m_ts_cross');
j = (0:size(C, 1) - 1)';
fprintf('base read from task 2: steps - 50 j in [%d, %d]\n', min(C(:, 1) - 50 * j), max(C(:, 1) - 50 * j));
assert(all(C(:, 1) >= 50 * j & C(:, 1) < 50 * j + 50), 'base steps seen from task 2 out of range');

% a rate the model does not have
X = val('o1m_ts_none');
assert(all(X(:) == -1), 'statistics of a missing rate should be -1');
disp('HOST MEDIA AND TASK STATISTICS CHECK PASSED');
