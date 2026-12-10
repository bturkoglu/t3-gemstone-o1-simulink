% Host test of the video blocks (no board): O1 Video Stream Send, O1 Video Stream Receive (computer), o1_video_viewer
% and the host stub of O1 Video Display.
% A model draws a moving 320 x 240 RGB test image every 50 ms; the step number is written into its top band as 20
% black or white 16 x 16 squares (bit b = square b + 1). Three senders stream it to this computer over loopback UDP:
%   raw RGB downscaled by 2 (160 x 120) in 1472-byte datagrams; JPEG quality 90 at full size in 8192-byte datagrams;
%   the G plane as gray JPEG quality 75 downscaled by 2. A Video Display block gets the RGB image.
% The model is built for the Mac with o1_rt_main.c and runs three times for 8 s each, with ports chosen free in
% 25300..25399:
%   A) MATLAB receives all three streams: every whole frame is checked against the logged block outputs (frame id
%      k is the image of the k-th step with status 1; JPEG size = logged bytes) and against the test image of the
%      step read from its band: raw exact (block means rounded), JPEG by PSNR. The raw datagrams are kept for C.
%   B) a model with three O1 Video Stream Receive blocks, simulated in normal mode with pacing, receives the
%      streams: JPEG RGB as Gray output, gray JPEG as RGB output, raw 160 x 120 into a 320 x 240 block (status -22).
%   C) o1_video_viewer on the JPEG port with an invisible figure.
% Reassembly: the raw datagrams of run A fed to the receiver in order, twice each, shuffled, with datagrams dropped,
% with foreign datagrams, from a new session, and with more than four frames open at once.
% Simulation on the computer: the board blocks output 0. Host build: Video Display is the non-Linux stub (-1).
% Timing on macOS says nothing about the board.
% Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
rng(7);
step = 0.05; runSeconds = 8;

% test image, shared by the model (code generation) and the checks
fid = fopen(fullfile(work, 'o1vt_pattern.m'), 'w');
fprintf(fid, '%s\n', ...
    'function [rgb, gray] = o1vt_pattern(k)', ...
    '%#codegen', ...
    'H = 240; W = 320;', ...
    'rgb = zeros(H, W, 3, ''uint8'');', ...
    'kk = uint32(k);', ...
    'for c = 1:W', ...
    '    bit = bitand(bitshift(kk, -floor((c - 1) / 16)), uint32(1));', ...
    '    for r = 1:H', ...
    '        if r <= 16', ...
    '            v = uint8(255 * double(bit));', ...
    '            rgb(r, c, 1) = v; rgb(r, c, 2) = v; rgb(r, c, 3) = v;', ...
    '        else', ...
    '            rgb(r, c, 1) = tri(c - 1 + 3 * k);', ...
    '            rgb(r, c, 2) = tri(r - 1 + 2 * k);', ...
    '            rgb(r, c, 3) = tri(c + r + 5 * k);', ...
    '        end', ...
    '    end', ...
    'end', ...
    'gray = rgb(:, :, 2);', ...
    'end', ...
    'function v = tri(x)', ...
    'v = uint8(abs(mod(x, 510) - 255));', ...
    'end');
fclose(fid);
rehash;

% System object checks in MATLAB
tx = o1.VideoStreamSend();
[s0, b0] = tx(zeros(240, 320, 3, 'uint8'));
assert(s0 == 0 && b0 == 0, 'Video Stream Send in MATLAB should output 0');
release(tx);
bad = {@() o1.VideoStreamSend('Quality', 0), @() o1.VideoStreamSend('DatagramSize', 100), ...
       @() o1.VideoStreamSend('RemotePort', 0), @() o1.VideoDisplay('ScreenSize', [1920 1080 1]), ...
       @() o1.VideoStreamReceive('Width', 0)};
for k = 1:numel(bad)
    assert(throws(bad{k}), 'invalid setting %d accepted', k);
end
dsp = o1.VideoDisplay('ScreenSize', [1920 0]);
assert(throws(@() dsp(zeros(4, 4, 'uint8'))), 'screen size [1920 0] accepted');
dsp = o1.VideoDisplay();
assert(throws(@() dsp(zeros(4, 4, 2, 'uint8'))) && throws(@() dsp(zeros(4, 4))), 'wrong image accepted');
assert(dsp(zeros(4, 4, 3, 'uint8')) == 0, 'Video Display in MATLAB should output 0');
tx = o1.VideoStreamSend('Compression', 'None', 'DatagramSize', 576, 'Downscale', '1');
assert(throws(@() tx(zeros(3000, 4000, 3, 'uint8'))), 'raw frame of more than 65535 datagrams accepted');
disp('System objects: invalid settings and images refused, outputs 0 in MATLAB');

% ports: three free ones in 25300..25399, held by the receivers of run A
[uR, portR] = grabPort(@(p) udpport('datagram', 'IPV4', 'LocalPort', p), []);
[rxJ, portJ] = grabPort(@(p) o1.internal.VideoReceiver(p), portR);
[rxG, portG] = grabPort(@(p) o1.internal.VideoReceiver(p), [portR portJ]);
fprintf('ports: raw %d, JPEG RGB %d, JPEG gray %d\n', portR, portJ, portG);

% model for the computer build
mdl = 'o1_video_host';
new_system(mdl); load_system(mdl);
sysblk = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
add_block('simulink/Sources/Digital Clock', [mdl '/clock'], 'SampleTime', num2str(step));
setScript(mdl, 'pat', sprintf(['function [rgb, gray] = pat(t)\n' ...
          '[rgb, gray] = o1vt_pattern(round(t / %g));\n'], step));
add_line(mdl, 'clock/1', 'pat/1');
senders = {'txR', portR, 'None', '90', '2', '1472', 1
           'txJ', portJ, 'JPEG', '90', '1', '8192', 1
           'txG', portG, 'JPEG', '75', '2', '8192', 2};
add_block('simulink/Signal Routing/Mux', [mdl '/mux'], 'Inputs', '7');
for k = 1:3
    b = senders{k, 1};
    sysblk(b, 'o1.VideoStreamSend');
    set_param([mdl '/' b], 'RemoteAddress', '127.0.0.1', 'RemotePort', num2str(senders{k, 2}), ...
              'Compression', senders{k, 3}, 'Quality', senders{k, 4}, 'Downscale', senders{k, 5}, ...
              'DatagramSize', senders{k, 6});
    add_line(mdl, sprintf('pat/%d', senders{k, 7}), [b '/1']);
    for j = 1:2
        c = sprintf('%s_c%d', b, j);
        add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/' c], 'OutDataTypeStr', 'double');
        add_line(mdl, sprintf('%s/%d', b, j), [c '/1']);
        add_line(mdl, [c '/1'], sprintf('mux/%d', 2 * k - 2 + j));
    end
end
sysblk('disp', 'o1.VideoDisplay');
add_line(mdl, 'pat/1', 'disp/1');
add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/disp_c'], 'OutDataTypeStr', 'double');
add_line(mdl, 'disp/1', 'disp_c/1'); add_line(mdl, 'disp_c/1', 'mux/7');
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1v_tx', ...
          'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
add_line(mdl, 'mux/1', 'log/1');           % [raw status, bytes, JPEG status, bytes, gray status, bytes, display]
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', num2str(step), ...
          'StopTime', num2str(runSeconds), 'ReturnWorkspaceOutputs', 'on');

% 1) simulation on the computer: the board blocks output 0
so = sim(mdl);
v = so.get('o1v_tx').signals.values;
assert(size(v, 1) == runSeconds / step + 1 && all(v(:) == 0), 'block outputs not 0 in simulation');
fprintf('simulation on the computer: %d samples, all block outputs 0\n', size(v, 1));

% 2) host build with o1_rt_main.c and MAT-file logging
o1_prepare_model(mdl, struct('board', false));
set_param(mdl, 'MatFileLogging', 'on');
slbuild(mdl);
close_system(mdl, 0);
exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built');

% ---- run A: MATLAB receives the three streams
logA = startRun(exe, work, 'A');
dgR = {}; framesJ = {}; framesG = {};
t0 = tic; doneAt = [];
while toc(t0) < runSeconds + 20
    n = uR.NumDatagramsAvailable;
    if n > 0
        d = read(uR, n, 'uint8');
        dgR = [dgR, {d.Data}]; %#ok<AGROW>
    end
    framesJ = [framesJ, receiveAll(rxJ)]; %#ok<AGROW>
    framesG = [framesG, receiveAll(rxG)]; %#ok<AGROW>
    if isempty(doneAt) && contains(fileread(logA), 'o1_rt_main: steps')
        doneAt = toc(t0);
    end
    if ~isempty(doneAt) && toc(t0) > doneAt + 0.5
        break
    end
    pause(0.002);
end
assert(~isempty(doneAt), 'run A did not end');
outA = fileread(logA);
fprintf('run A program output:\n%s\n', strtrim(outA));
statsJ = [rxJ.Frames rxJ.Lost rxJ.Late rxJ.Bad];
statsG = [rxG.Frames rxG.Lost rxG.Late rxG.Bad];
clear uR
delete(rxJ); delete(rxG);
matf = fullfile(work, [mdl '.mat']);
assert(isfile(matf), 'no MAT file written');
L = load(matf);
X = double(L.rt_o1v_tx.signals.values);
steps = round(L.rt_o1v_tx.time / step);
assert(all(X(:, 7) == -1), 'Video Display on the computer: expected the stub status -1');
fprintf('Video Display (non-Linux stub): status -1 in all %d steps\n', size(X, 1));

rxR = o1.internal.VideoReceiver([]);
framesR = {};
for k = 1:numel(dgR)
    f = push(rxR, dgR{k});
    if ~isempty(f), framesR{end + 1} = f; end %#ok<SAGROW>
end
statsR = [rxR.Frames rxR.Lost rxR.Late rxR.Bad];
checkStream('raw RGB / 2', framesR, statsR, X(:, 1:2), steps, 'raw', [120 160 3], numel(dgR));
checkStream('JPEG RGB q90', framesJ, statsJ, X(:, 3:4), steps, 'rgb', [240 320 3], NaN);
checkStream('JPEG gray q75 / 2', framesG, statsG, X(:, 5:6), steps, 'gray', [120 160], NaN);

% ---- reassembly
reassembly(dgR, framesR);

% ---- run B: O1 Video Stream Receive blocks in a normal-mode simulation
rx = 'o1_video_rx';
new_system(rx); load_system(rx);
blocks = {'rJ', portJ, 320, 240, 'Gray'; 'rG', portG, 160, 120, 'RGB'; 'rR', portR, 320, 240, 'RGB'};
for k = 1:3
    b = blocks{k, 1};
    add_block('simulink/User-Defined Functions/MATLAB System', [rx '/' b], 'System', 'o1.VideoStreamReceive');
    set_param([rx '/' b], 'LocalPort', num2str(blocks{k, 2}), 'Width', num2str(blocks{k, 3}), ...
              'Height', num2str(blocks{k, 4}), 'OutputFormat', blocks{k, 5}, 'SampleTime', num2str(step));
    add_block('simulink/Sinks/To Workspace', [rx '/' b '_img'], 'VariableName', ['o1vr_' b '_img'], ...
              'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
    add_block('simulink/Signal Attributes/Data Type Conversion', [rx '/' b '_c'], 'OutDataTypeStr', 'double');
    add_block('simulink/Signal Routing/Mux', [rx '/' b '_mux'], 'Inputs', '2');
    add_block('simulink/Sinks/To Workspace', [rx '/' b '_log'], 'VariableName', ['o1vr_' b], ...
              'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
    add_line(rx, [b '/1'], [b '_img/1']); add_line(rx, [b '/2'], [b '_c/1']);
    add_line(rx, [b '_c/1'], [b '_mux/1']); add_line(rx, [b '/3'], [b '_mux/2']);
    add_line(rx, [b '_mux/1'], [b '_log/1']);
end
set_param(rx, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', num2str(step), ...
          'StopTime', '4', 'ReturnWorkspaceOutputs', 'on', 'EnablePacing', 'on', 'PacingRate', '1');
so = sim(rx);                                % nothing sent yet
for k = 1:3
    b = blocks{k, 1};
    s = so.get(['o1vr_' b]).signals.values;
    im = so.get(['o1vr_' b '_img']).signals.values;
    assert(all(s(:, 1) == 0) && all(s(:, 2) == -1) && all(im(:) == 0), '%s: output without a stream', b);
end
fprintf('Video Stream Receive with no stream: status 0, frame id -1, zeros (%d samples)\n', size(s, 1));
logB = startRun(exe, work, 'B');
tB = tic;
so = sim(rx);
simB = toc(tB);
close_system(rx, 0);
waitRun(logB, runSeconds + 20);
fprintf('run B: 4 s simulated with pacing in %.1f s\n', simB);
checkBlock('JPEG RGB as Gray', so.get('o1vr_rJ'), so.get('o1vr_rJ_img'), 'togray', 16);
checkBlock('JPEG gray as RGB', so.get('o1vr_rG'), so.get('o1vr_rG_img'), 'torgb', 8);
s = so.get('o1vr_rR').signals.values;
im = so.get('o1vr_rR_img').signals.values;
fprintf('raw 160 x 120 into a 320 x 240 block: status -22 in %d samples, 1 in %d, frame id %s, image all zero %d\n', ...
        nnz(s(:, 1) == -22), nnz(s(:, 1) == 1), mat2str(unique(s(:, 2))'), all(im(:) == 0));
assert(nnz(s(:, 1) == -22) >= 10 && ~any(s(:, 1) == 1) && all(s(:, 2) == -1) && all(im(:) == 0), ...
       'a frame of the wrong size was not refused');

% ---- run C: o1_video_viewer (graphics started first: the first figure of a session takes seconds)
f = figure('Visible', 'off'); image(axes(f), zeros(8, 8, 3, 'uint8')); drawnow; close(f);
logC = startRun(exe, work, 'C');
st = o1_video_viewer(portJ, 'Duration', 4, 'Visible', 'off');
waitRun(logC, runSeconds + 20);
k = bandStep(st.LastImage, 16);
fprintf(['o1_video_viewer for 4 s: %d frames shown (%.1f per s), %d received whole, %d lost, %d late, %d bad, ' ...
         'last frame id %d, last image %s with step %d in its band\n'], st.Shown, st.Fps, st.Frames, st.Lost, ...
        st.Late, st.Bad, st.LastId, mat2str(size(st.LastImage)), k);
assert(st.Shown >= 0.5 * 4 / step && isequal(size(st.LastImage), [240 320 3]) && k >= 0, 'viewer showed too little');
assert(psnr8(st.LastImage, o1vt_pattern(k)) > 30, 'viewer image differs from the test image');
assert(st.Bad == 0 && st.Lost <= 0.1 * st.Frames, 'viewer: frames lost or bad datagrams');
disp('HOST VIDEO CHECK PASSED');

% ------------------------------------------------------------------------------------------------------------------
function checkStream(name, frames, stats, X, steps, kind, sz, ndg)
% X: [status bytes] logged per step; frame id i must be the image of the (i+1)-th step with status 1
taken = find(X(:, 1) == 1);
ids = cellfun(@(f) f.Id, frames);
assert(all(X(:, 1) == 0 | X(:, 1) == 1), '%s: status %s', name, mat2str(unique(X(:, 1))'));
assert(all(X(X(:, 1) == 0, 2) == 0) && all(X(taken, 2) > 0), '%s: bytes do not follow status', name);
worst = Inf; sizes = zeros(size(frames));
for i = 1:numel(frames)
    f = frames{i};
    assert(f.Id < numel(taken), '%s: frame id %d, only %d frames taken', name, f.Id, numel(taken));
    k = steps(taken(f.Id + 1));
    img = o1.internal.VideoReceiver.decode(f);
    assert(isequal(size(img), sz), '%s: frame %d is %s', name, f.Id, mat2str(size(img)));
    sizes(i) = numel(f.Data);
    assert(sizes(i) == X(taken(f.Id + 1), 2), '%s: frame %d has %d bytes, the block said %d', name, f.Id, ...
           sizes(i), X(taken(f.Id + 1), 2));
    [ref, sq] = expected(k, kind);
    assert(bandStep(img, sq) == k, '%s: frame %d shows step %d in its band, sent at step %d', name, f.Id, ...
           bandStep(img, sq), k);
    if strcmp(kind, 'raw')
        assert(isequal(img, ref), '%s: frame %d differs from the downscaled test image', name, f.Id);
    else
        worst = min(worst, psnr8(img, ref));
    end
end
fprintf(['%s: %d steps, %d images taken, %d skipped; %d frames whole (ids %d..%d), lost %d, late %d, bad %d; ' ...
         '%d bytes per frame (median)'], name, numel(steps), numel(taken), nnz(X(:, 1) == 0), numel(frames), ...
        min(ids), max(ids), stats(2), stats(3), stats(4), round(median(sizes)));
if ~isnan(ndg)
    fprintf(', %d datagrams', ndg);
end
if strcmp(kind, 'raw')
    fprintf('; all equal to the test image downscaled\n');
else
    fprintf('; band = step of the frame id in every frame, lowest PSNR %.2f dB\n', worst);
end
assert(all(diff(ids) > 0), '%s: frame ids not increasing', name);
assert(numel(frames) >= 0.9 * numel(taken), '%s: only %d of %d frames received whole', name, numel(frames), ...
       numel(taken));
assert(stats(4) == 0, '%s: bad datagrams', name);
if ~strcmp(kind, 'raw')
    assert(worst > 30, '%s: PSNR %.2f dB', name, worst);
end
end

function checkBlock(name, slog, ilog, kind, sq)
s = slog.signals.values;
im = ilog.signals.values;
nd = ndims(im);
newf = find(s(:, 1) == 1);
idx = repmat({':'}, 1, nd - 1);
worst = Inf; prev = -1;
for j = newf'
    img = im(idx{:}, j);
    k = bandStep(img, sq);
    assert(k > prev, '%s: band steps not increasing', name);
    prev = k;
    rgb = o1vt_pattern(k);
    if strcmp(kind, 'togray')
        ref = uint8(0.299 * double(rgb(:, :, 1)) + 0.587 * double(rgb(:, :, 2)) + 0.114 * double(rgb(:, :, 3)));
    else
        g = expected(k, 'gray');
        ref = repmat(g, 1, 1, 3);
        assert(isequal(img(:, :, 1), img(:, :, 2), img(:, :, 3)), '%s: gray frame not equal in R, G, B', name);
    end
    assert(isequal(size(img), size(ref)), '%s: image %s', name, mat2str(size(img)));
    worst = min(worst, psnr8(img, ref));
end
ids = s(newf, 2);
fprintf(['%s: %d samples, new frame in %d, status 0 in %d, negative %d; frame ids %d..%d increasing %d; ' ...
         'lowest PSNR %.2f dB\n'], name, size(s, 1), numel(newf), nnz(s(:, 1) == 0), nnz(s(:, 1) < 0), ...
        min(ids), max(ids), all(diff(ids) > 0), worst);
assert(numel(newf) >= 0.5 * size(s, 1) && ~any(s(:, 1) < 0) && all(diff(ids) > 0) && worst > 30, ...
       '%s: block did not follow the stream', name);
held = s(:, 1) == 0 & s(:, 2) >= 0;
assert(all(s(held, 2) == s(find(held) - 1, 2)), '%s: frame id changed without a new frame', name);
end

function reassembly(dg, ref)
% ref: frames of dg pushed in order (checked above); every frame out of a disturbed order must be one of them
byId = containers.Map('KeyType', 'double', 'ValueType', 'any');
for i = 1:numel(ref), byId(ref{i}.Id) = ref{i}.Data; end
cnt = cellfun(@(d) double(typecast(uint8(d(31:32)), 'uint16')), dg);
ids = cellfun(@(d) double(typecast(uint8(d(13:16)), 'uint32')), dg);
per = mode(cnt);
[o, r1] = feed(dg, byId);
assert(isequal(o, cellfun(@(f) f.Id, ref)), 'in-order frames differ');
twice = reshape([dg; dg], 1, []);
[o2, r2] = feed(twice, byId);
% the copy of the datagram that completed a frame comes after the frame: late
assert(isequal(o2, o) && r2.Bad == 0 && r2.Late == numel(o), 'repeated datagrams changed the result');
fprintf(['reassembly: %d datagrams (%d per frame) in order: %d frames, %d lost; each twice: the same frames, ' ...
         '%d late (the copies of each frame''s last datagram), no bad\n'], numel(dg), per, numel(o), r1.Lost, ...
        r2.Late);
% shuffled in windows of 1.5 frames: a frame that completes after a newer one is dropped as late
w = round(1.5 * per);
sh = dg;
for s = 1:w:numel(dg)
    e = min(s + w - 1, numel(dg));
    sh(s:e) = sh(s - 1 + randperm(e - s + 1));
end
[o3, r3] = feed(sh, byId);
fprintf('  shuffled in windows of %d datagrams: %d frames whole, %d lost, %d late datagrams\n', w, numel(o3), ...
        r3.Lost, r3.Late);
assert(numel(o3) >= 0.4 * numel(o), 'too few frames out of the shuffled datagrams');
% one datagram dropped from every fifth frame: exactly those frames are lost
dropId = o(3:5:end - 1);
keep = true(size(dg));
for i = dropId
    j = find(ids == i);
    keep(j(randi(numel(j)))) = false;
end
[o4, r4] = feed(dg(keep), byId);
assert(isempty(intersect(o4, dropId)) && isequal(sort([o4, dropId]), o) && r4.Lost == r1.Lost + numel(dropId), ...
       'dropped datagrams not counted as exactly the lost frames');
fprintf('  one datagram dropped from %d frames: exactly those lost (%d lost in all), the other %d whole\n', ...
        numel(dropId), r4.Lost, numel(o4));
% foreign or broken datagrams
junk = {uint8(1:10), uint8([double('XXVS') zeros(1, 40)]), dg{1}(1:31)};
hd = dg{1}; hd(5) = 2; junk{end + 1} = hd;                    % version 2
hd = dg{1}; hd(21:24) = typecast(uint32(1e6), 'uint8'); junk{end + 1} = hd;   % beyond the frame
hd = dg{1}; hd(25:26) = typecast(uint16(7), 'uint8'); junk{end + 1} = hd;     % raw size not W*H*3
mixed = [junk, dg(ids == o(1)), dg(ids == o(2))];
r5 = o1.internal.VideoReceiver([]);
n5 = 0;
for q = 1:numel(mixed)
    n5 = n5 + ~isempty(push(r5, mixed{q}));
end
assert(r5.Bad == numel(junk) && n5 == 2, 'broken datagrams not counted as bad');
% a new session (sender restarted) with lower ids is taken
first = dg(ids == o(end));
restart = dg(ids == o(2));
for q = 1:numel(restart)
    x = uint8(restart{q}(:));
    x(9:12) = typecast(typecast(x(9:12), 'uint32') + 1, 'uint8');
    x(13:16) = 0;
    restart{q} = x;
end
r6 = o1.internal.VideoReceiver([]);
for q = 1:numel(first), push(r6, first{q}); end
f6 = [];
for q = 1:numel(restart), f = push(r6, restart{q}); if ~isempty(f), f6 = f; end, end
assert(~isempty(f6) && f6.Id == 0 && r6.LastId == 0 && r6.Late == 0, 'new session not taken');
% more than four frames open: the oldest are given up
r7 = o1.internal.VideoReceiver([]);
open6 = o(2:7);
for i = open6, j = find(ids == i); push(r7, dg{j(1)}); end
for i = open6(1:2)
    j = find(ids == i);
    for q = j(2:end), assert(isempty(push(r7, dg{q})), 'a given-up frame completed'); end
end
j = find(ids == open6(3));
f7 = [];
for q = j(2:end), f = push(r7, dg{q}); if ~isempty(f), f7 = f; end, end
assert(~isempty(f7) && f7.Id == open6(3) && r7.Late == 2 * (per - 1), 'frames open beyond four not given up');
fprintf(['  %d broken datagrams counted as bad; a restarted sender (new session, id 0) taken; ' ...
         'with 6 frames open the 2 oldest given up (%d late datagrams)\n'], r5.Bad, r7.Late);
end

function [out, r] = feed(list, byId)
% push datagrams; every frame out must equal the in-order frame of its id
r = o1.internal.VideoReceiver([]);
out = [];
for q = 1:numel(list)
    f = push(r, list{q});
    if ~isempty(f)
        assert(isKey(byId, f.Id) && isequal(f.Data, byId(f.Id)), 'frame %d differs from the in-order one', f.Id);
        out(end + 1) = f.Id; %#ok<AGROW>
    end
end
assert(all(diff(out) > 0), 'frame ids went back');
assert(r.Frames + r.Lost == out(end) - out(1) + 1, 'Frames + Lost do not cover the ids');
end

function [ref, sq] = expected(k, kind)
[rgb, gray] = o1vt_pattern(k);
switch kind
    case 'raw'
        ref = down2(rgb); sq = 8;
    case 'rgb'
        ref = rgb; sq = 16;
    otherwise
        ref = down2(gray); sq = 8;
end
end

function d = down2(img)
x = double(img);
d = uint8(floor((x(1:2:end, 1:2:end, :) + x(2:2:end, 1:2:end, :) + x(1:2:end, 2:2:end, :) + ...
                 x(2:2:end, 2:2:end, :) + 2) / 4));
end

function k = bandStep(img, sq)
% step number from the top band: square b (sq x sq pixels) white = bit b-1; -1 if a square is neither
g = double(img(:, :, 1));
k = 0;
for b = 1:floor(size(g, 2) / sq)
    m = mean(g(1:sq, (b - 1) * sq + 1:b * sq), 'all');
    if m > 191
        k = k + 2 ^ (b - 1);
    elseif m >= 64
        k = -1;
        return
    end
end
end

function p = psnr8(a, b)
e = mean((double(a(:)) - double(b(:))) .^ 2);
p = 10 * log10(255 ^ 2 / max(e, eps));
end

function [obj, port] = grabPort(make, avoid)
for port = 25300 + randperm(100) - 1
    if ismember(port, avoid), continue, end
    try
        obj = make(port);
        return
    catch
    end
end
error('no free UDP port in 25300..25399');
end

function logf = startRun(exe, work, tag)
logf = fullfile(work, ['run' tag '.log']);
matf = [exe '.mat'];
if isfile(matf), delete(matf); end
system(sprintf('"%s" > "%s" 2>&1 &', exe, logf));
end

function waitRun(logf, limit)
t = tic;
while toc(t) < limit && ~(isfile(logf) && contains(fileread(logf), 'o1_rt_main: steps'))
    pause(0.1);
end
out = fileread(logf);
assert(contains(out, 'o1_rt_main: steps'), 'program did not end: %s', out);
summary = regexp(out, 'o1_rt_main: steps[^\n]*', 'match', 'once');
fprintf('  %s\n', summary);
end

function tf = throws(f)
try
    f();
    tf = false;
catch
    tf = true;
end
end

function setScript(mdl, name, code)
add_block('simulink/User-Defined Functions/MATLAB Function', [mdl '/' name]);
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', [mdl '/' name]);
ch.Script = code;
end
