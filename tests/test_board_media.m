function test_board_media(ip, opts)
%TEST_BOARD_MEDIA  ALSA Audio Capture (USB microphone), V4L2 Video Capture (camera) and Task Statistics on the
%   board, in Simulink external mode for about 8 s. Optional ALSA Audio Playback (microphone to headphones).
%
%   test_board_media                     board at the default address; first ALSA capture card, /dev/video0, YUYV
%   test_board_media(ip, opts)           opts fields (all optional):
%     audioDevice   ALSA capture device ('' = plughw:N,M of the first card that arecord -l lists)
%     playDevice    ALSA playback device; '' (default) = no playback. Use headphones: a loudspeaker next to the
%                   microphone feeds back
%     videoDevice   '/dev/video0'; for the IMX219 on CSI0 '/dev/video-imx219-cam0' after T3's media-ctl setting
%     pixelFormat   'YUYV' (default), 'UYVY', 'GREY' or 'RGGB (raw Bayer)'
%     width, height 640 x 480
%
%   Model: base rate 1 ms, audio frames of 10 ms (480 samples at 48 kHz, mono), camera at 50 ms, multitasking, so the
%   three rates run in three threads. Uploaded: audio status, overruns, frame RMS and peak; camera status, image mean,
%   image standard deviation and mean change from the previous new frame; Task Statistics of the base rate and of the
%   50 ms rate.
%   Checks: audio status 1 or 2 in at least 90 % of the frames after the first second, no error codes, at most 2
%   overruns, microphone level above zero and changing; camera status never negative, a new frame in at least half of
%   the samples after the first second, image not constant (standard deviation > 1) and changing between frames;
%   Task Statistics steps without gaps, largest step time equal to the largest step time uploaded so far, values not
%   above the summary in the program's .log (the program runs a few steps after the last upload), load between 0 and
%   1; no driver error lines in the .log. Session-only registration.
%
%   Needs on the board: libasound2-dev (sudo apt install libasound2-dev), a USB microphone, a camera, and the SSH user
%   in groups audio and video. Not yet run on hardware.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
if nargin < 2, opts = struct(); end
def = struct('audioDevice', '', 'playDevice', '', 'videoDevice', '/dev/video0', 'pixelFormat', 'YUYV', ...
             'width', 640, 'height', 480);
f = fieldnames(def);
for k = 1:numel(f)
    if ~isfield(opts, f{k}), opts.(f{k}) = def.(f{k}); end
end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);

% board prerequisites
[s, out] = system(sprintf('%s "dpkg -s libasound2-dev >/dev/null 2>&1 && echo yes"', ssh));
assert(s == 0 && contains(out, 'yes'), 'libasound2-dev is not installed on the board (sudo apt install libasound2-dev)');
[~, groups] = system(sprintf('%s "id -nG"', ssh));
assert(contains(groups, 'audio') && contains(groups, 'video'), ...
       'SSH user is not in groups audio and video: %s', strtrim(groups));
if isempty(opts.audioDevice)
    [~, cards] = system(sprintf('%s "arecord -l 2>/dev/null || ls /proc/asound"', ssh));
    tok = regexp(cards, 'card (\d+):[^\n]*device (\d+):', 'tokens', 'once');
    assert(~isempty(tok), 'no ALSA capture card found on the board:\n%s', cards);
    opts.audioDevice = sprintf('plughw:%s,%s', tok{1}, tok{2});
end
[s, ~] = system(sprintf('%s "test -e %s"', ssh, opts.videoDevice));
assert(s == 0, 'no %s on the board', opts.videoDevice);
fprintf('audio %s, playback %s, video %s %s %dx%d\n', opts.audioDevice, ...
        ternary(isempty(opts.playDevice), 'off', opts.playDevice), opts.videoDevice, opts.pixelFormat, ...
        opts.width, opts.height);

o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');

mdl = 'o1_board_media';
system(sprintf('%s "pkill -x %s"', ssh, mdl(1:min(end, 15))));   % an older copy would hold the XCP port
new_system(mdl); load_system(mdl);
sysblk = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
logblk = @(name, var) add_block('simulink/Sinks/To Workspace', [mdl '/' name], 'VariableName', var, ...
                                'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
mlfun = @(name, code) setScript(mdl, name, code);

% audio: microphone level per frame
sysblk('mic', 'o1.AudioCapture');
set_param([mdl '/mic'], 'Device', opts.audioDevice, 'SampleRate', '48000', 'Channels', '1', 'FrameSize', '480');
mlfun('a_level', sprintf(['function y = a_level(a)\n' ...
      'x = double(a(:, 1)) / 32768;\n' ...
      'y = [sqrt(mean(x .^ 2)); max(abs(x))];\n']));
add_line(mdl, 'mic/1', 'a_level/1');
add_block('simulink/Signal Routing/Mux', [mdl '/a_mux'], 'Inputs', '3');
for k = 1:2
    add_block('simulink/Signal Attributes/Data Type Conversion', sprintf('%s/a_c%d', mdl, k), 'OutDataTypeStr', 'double');
    add_line(mdl, sprintf('mic/%d', k + 1), sprintf('a_c%d/1', k)); add_line(mdl, sprintf('a_c%d/1', k), sprintf('a_mux/%d', k));
end
add_line(mdl, 'a_level/1', 'a_mux/3');
logblk('a_log', 'o1bm_audio');                % [status, overruns, rms, peak]
add_line(mdl, 'a_mux/1', 'a_log/1');
if ~isempty(opts.playDevice)
    sysblk('spk', 'o1.AudioPlayback');
    set_param([mdl '/spk'], 'Device', opts.playDevice, 'SampleRate', '48000', 'Channels', '1', 'FrameSize', '480');
    add_line(mdl, 'mic/1', 'spk/1');
    add_block('simulink/Signal Routing/Mux', [mdl '/p_mux'], 'Inputs', '2');
    for k = 1:2
        add_block('simulink/Signal Attributes/Data Type Conversion', sprintf('%s/p_c%d', mdl, k), 'OutDataTypeStr', 'double');
        add_line(mdl, sprintf('spk/%d', k), sprintf('p_c%d/1', k)); add_line(mdl, sprintf('p_c%d/1', k), sprintf('p_mux/%d', k));
    end
    logblk('p_log', 'o1bm_play');             % [status, underruns]
    add_line(mdl, 'p_mux/1', 'p_log/1');
end

% video: image statistics computed on the board (the image itself is not uploaded)
sysblk('cam', 'o1.VideoCapture');
set_param([mdl '/cam'], 'Device', opts.videoDevice, 'Width', num2str(opts.width), 'Height', num2str(opts.height), ...
          'PixelFormat', opts.pixelFormat, 'OutputFormat', 'RGB', 'SampleTime', '0.05');
mlfun('v_stats', sprintf(['function y = v_stats(img, st)\n' ...
      'persistent prev have\n' ...
      'if isempty(prev), prev = zeros(size(img), ''uint8''); have = false; end\n' ...
      'n = numel(img); s1 = 0; s2 = 0; d = 0;\n' ...
      'for i = 1:n\n' ...
      '    v = double(img(i)); s1 = s1 + v; s2 = s2 + v * v;\n' ...
      '    if st == 1 && have, d = d + abs(v - double(prev(i))); end\n' ...
      'end\n' ...
      'm = s1 / n;\n' ...
      'if st == 1, d = d / n; prev = img; have = true; else, d = -1; end\n' ...
      'y = [m; sqrt(max(s2 / n - m * m, 0)); d];\n']));
add_line(mdl, 'cam/1', 'v_stats/1'); add_line(mdl, 'cam/2', 'v_stats/2');
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/v_c'], 'OutDataTypeStr', 'double');
add_block('simulink/Signal Routing/Mux', [mdl '/v_mux'], 'Inputs', '2');
add_line(mdl, 'cam/2', 'v_c/1'); add_line(mdl, 'v_c/1', 'v_mux/1'); add_line(mdl, 'v_stats/1', 'v_mux/2');
logblk('v_log', 'o1bm_video');                % [status, mean, std, change (-1: no new frame)]
add_line(mdl, 'v_mux/1', 'v_log/1');

% task statistics of the base rate and of the 50 ms rate (task 2)
stats = {'ts_base', '0.001', 'o1bm_ts_base'; 'ts_slow', '0.05', 'o1bm_ts_slow'};
for k = 1:2
    b = stats{k, 1};
    sysblk(b, 'o1.TaskStatistics');
    set_param([mdl '/' b], 'Rate', '-1', 'LoadWindow', '1', 'SampleTime', stats{k, 2});
    add_block('simulink/Signal Routing/Mux', [mdl '/' b '_mux'], 'Inputs', '6');
    for j = 1:6
        add_line(mdl, sprintf('%s/%d', b, j), sprintf('%s_mux/%d', b, j));
    end
    logblk([b '_log'], stats{k, 3});
    add_line(mdl, [b '_mux/1'], [b '_log/1']);
end

set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true, 'multitasking', true));
evalin('base', 'clear o1bm_*');

set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, strtrim(pid)));
exe = strtrim(exe);
pause(8);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
close_system(mdl, 0);
[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program output on the board ---\n%s\n', strtrim(run));

get = @(v) double(evalin('base', [v '.signals.values']));
gett = @(v) evalin('base', [v '.time']);
assert(evalin('base', 'exist(''o1bm_audio'', ''var'')') == 1, 'no uploaded data');

% audio
A = get('o1bm_audio'); ta = gett('o1bm_audio');
a = A(ta >= 1, :);
okA = mean(a(:, 1) == 1 | a(:, 1) == 2);
lev = 20 * log10(max(a(a(:, 1) > 0, 3), 1e-12));
fprintf(['audio: frames %d (after 1 s: %d), status 1/2 in %.1f %%, status 0: %d, negative: %d, overruns %d, ' ...
         'level median %.1f dBFS (min %.1f, max %.1f), peak max %.3f\n'], size(A, 1), size(a, 1), 100 * okA, ...
        nnz(a(:, 1) == 0), nnz(A(:, 1) < 0), A(end, 2), median(lev), min(lev), max(lev), max(a(:, 4)));
assert(~any(A(:, 1) < 0), 'audio capture returned error codes: %s', mat2str(unique(A(A(:, 1) < 0, 1))'));
assert(okA >= 0.9, 'audio frames missing: status 1/2 in only %.1f %% of the frames', 100 * okA);
assert(A(end, 2) <= 2, 'audio overruns: %d', A(end, 2));
assert(median(a(a(:, 1) > 0, 3)) > 0 && std(a(a(:, 1) > 0, 3)) > 0, 'microphone level zero or constant');
if ~isempty(opts.playDevice)
    P = get('o1bm_play');
    fprintf('playback: frames %d, status 1: %d, 2: %d, 0: %d, negative: %d, underruns %d\n', size(P, 1), ...
            nnz(P(:, 1) == 1), nnz(P(:, 1) == 2), nnz(P(:, 1) == 0), nnz(P(:, 1) < 0), P(end, 2));
    assert(~any(P(:, 1) < 0), 'audio playback returned error codes');
    assert(P(end, 2) <= 3, 'audio playback underruns: %d', P(end, 2));
end

% video
V = get('o1bm_video'); tv = gett('o1bm_video');
v = V(tv >= 1, :);
newf = v(:, 1) == 1;
fprintf(['video: samples %d (after 1 s: %d), new frame in %.1f %%, negative status %d, image mean %.1f, ' ...
         'std %.1f, change between new frames median %.2f\n'], size(V, 1), size(v, 1), 100 * mean(newf), ...
        nnz(V(:, 1) < 0), mean(v(newf, 2)), mean(v(newf, 3)), median(v(newf & v(:, 4) >= 0, 4)));
assert(~any(V(:, 1) < 0), 'video capture returned error codes: %s', mat2str(unique(V(V(:, 1) < 0, 1))'));
assert(mean(newf) >= 0.5, 'too few new frames');
assert(median(v(newf, 3)) > 1, 'image constant (standard deviation <= 1)');
assert(median(v(newf & v(:, 4) >= 0, 4)) > 0, 'image does not change between frames');

% task statistics against the .log summary
sm = str2double(regexp(run, ['steps (\d+), overruns (\d+), resyncs \d+, max wake-up lateness ([\d.]+) ms, ' ...
                             'max step time ([\d.]+) ms'], 'tokens', 'once'));
t2 = str2double(regexp(run, 'task 2 \(every (\d+) steps\): runs (\d+), overruns (\d+), max step time ([\d.]+) ms', ...
                       'tokens', 'once'));
assert(numel(sm) == 4 && numel(t2) == 4 && t2(1) == 50, 'summary lines missing in the .log');
B = get('o1bm_ts_base'); S = get('o1bm_ts_slow');
checkStats('base rate', B, sm(1), sm(2), sm(4), sm(3));
checkStats('50 ms rate', S, t2(2), t2(3), t2(4), NaN);
drv = regexp(run, '(o1_alsa|o1_v4l2)[^\n]*', 'match');
assert(isempty(drv), 'driver messages in the .log: %s', strjoin(drv, ' | '));
disp('BOARD MEDIA CHECK PASSED');
end

function checkStats(name, X, steps, overruns, maxStepMs, maxLateMs)
% X columns: steps overruns maxLate stepTime maxStepTime load, one row per uploaded sample
fprintf(['%s: samples %d, steps %d..%d (printed %d), overruns %d (printed %d), max step time %.3f ms (printed %.3f), ' ...
         'max lateness %.3f ms, load %.4f..%.4f\n'], name, size(X, 1), X(1, 1), X(end, 1), steps, X(end, 2), ...
        overruns, 1e3 * X(end, 5), maxStepMs, 1e3 * X(end, 3), min(X(:, 6)), max(X(:, 6)));
assert(all(diff(X(:, 1)) == 1), '%s: steps have gaps or repeats', name);
assert(X(end, 1) + 1 <= steps && X(end, 2) <= overruns, '%s: more steps or overruns than printed', name);
assert(1e3 * X(end, 5) <= maxStepMs + 0.0005, '%s: max step time above the printed one', name);
assert(all(abs(X(2:end, 5) - cummax(max(X(2:end, 4), X(1, 5)))) < 1e-12), ...
       '%s: max step time is not the largest step time uploaded', name);
if ~isnan(maxLateMs)
    assert(1e3 * X(end, 3) <= maxLateMs + 0.0005, '%s: max lateness above the printed one', name);
end
assert(all(diff(X(:, 3)) >= 0) && all(X(:, 6) >= 0 & X(:, 6) <= 1), '%s: lateness or load out of range', name);
end

function setScript(mdl, name, code)
add_block('simulink/User-Defined Functions/MATLAB Function', [mdl '/' name]);
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', [mdl '/' name]);
ch.Script = code;
end

function o = ternary(c, a, b)
if c, o = a; else, o = b; end
end
