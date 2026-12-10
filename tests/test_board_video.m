function test_board_video(ip, opts)
%TEST_BOARD_VIDEO  Camera images from a model on the board: shown on the board's display (O1 Video Display) and
%   streamed to this computer (O1 Video Stream Send, received here with o1.internal.VideoReceiver).
%
%   test_board_video                     board at the default address; /dev/video0, YUYV 640 x 480
%   test_board_video(ip, opts)           opts fields (all optional):
%     videoDevice   '/dev/video0'; for the IMX219 on CSI0 '/dev/video-imx219-cam0' after T3's media-ctl setting
%     pixelFormat   'YUYV' (default), 'UYVY', 'GREY' or 'RGGB (raw Bayer)'
%     width, height 640 x 480
%     display       true (default): also test the display; needs a display on HDMI and no desktop session
%     port          UDP port on this computer (default: a free one in 25300..25399)
%     seconds       run time (default 10)
%
%   Model (built for the board without external mode, started with o1board.runModel): camera at 50 ms, its image to
%   O1 Video Display (fit to screen, preferred mode) and to two senders: JPEG quality 80 at full size to the port on
%   this computer, raw RGB downscaled by 4 to the next port. Status and bytes of all blocks, and the camera status,
%   are written to the program's MAT file, fetched afterwards.
%   Checks:
%     camera     new frames in at least half of the steps after the first second;
%     display    status never negative; 1 in at least half of the steps with a new image (at 60 Hz a 20 Hz
%                stream should never wait);
%     stream     the senders' status never negative; frames received whole here for at least 80 % of the images
%                taken (JPEG) and 50 % (raw, 160 x 120); frame ids increasing; JPEG sizes equal to the bytes the
%                block reported; each raw frame equal to the JPEG frame with the same step downscaled, within the
%                JPEG error (PSNR above 25 dB) - both come from the same camera image when both were taken in the
%                same step; images not constant;
%     log        no o1_display or o1_vstream error lines; the step summary has no overruns.
%   Prints frames per second received and the JPEG bytes per frame. Session-only registration.
%
%   Needs on the board: a camera (group video), a display on HDMI for the display part, no desktop session on it
%   (O1 Minimal image, or sudo systemctl stop display-manager), and a route from the board to this computer
%   (the address the board sees for this computer, from SSH_CLIENT). This computer's firewall must let UDP in on
%   the two ports. Not yet run on hardware.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
if nargin < 2, opts = struct(); end
def = struct('videoDevice', '/dev/video0', 'pixelFormat', 'YUYV', 'width', 640, 'height', 480, 'display', true, ...
             'port', [], 'seconds', 10);
f = fieldnames(def);
for k = 1:numel(f)
    if ~isfield(opts, f{k}), opts.(f{k}) = def.(f{k}); end
end
step = 0.05;
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

b = o1board(ip);
host = b.hostAddress;
assert(~isempty(host), 'the board did not report the address of this computer (SSH_CLIENT)');
[~, st] = b.system(sprintf('test -e %s', opts.videoDevice));
assert(st == 0, 'no %s on the board', opts.videoDevice);
groups = b.system('id -nG');
assert(contains(groups, 'video'), 'SSH user is not in group video: %s', strtrim(groups));
if opts.display
    dm = b.system('systemctl is-active display-manager 2>/dev/null; true');
    assert(~startsWith(strtrim(dm), 'active'), ['a desktop session holds the display: sudo systemctl stop ' ...
           'display-manager, or run with opts.display = false']);
    con = b.system('cat /sys/class/drm/card*-*/status 2>/dev/null; true');
    assert(contains(con, 'connected') && ~all(contains(splitlines(strtrim(con)), 'disconnected')), ...
           'no display connected to the board');
end

% receivers on two free ports here
if isempty(opts.port)
    [rxJ, portJ] = grabPair();
else
    portJ = opts.port;
    rxJ = o1.internal.VideoReceiver(portJ);
end
rxR = o1.internal.VideoReceiver(portJ + 1);
fprintf('board %s sends to %s, ports %d (JPEG) and %d (raw / 4)\n', ip, host, portJ, portJ + 1);

o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');

mdl = 'o1_board_video';
b.stopModel(mdl);
new_system(mdl); load_system(mdl);
sysblk = @(name, cls) add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/' name], 'System', cls);
sysblk('cam', 'o1.VideoCapture');
set_param([mdl '/cam'], 'Device', opts.videoDevice, 'Width', num2str(opts.width), 'Height', num2str(opts.height), ...
          'PixelFormat', opts.pixelFormat, 'OutputFormat', 'RGB', 'SampleTime', num2str(step));
sysblk('txJ', 'o1.VideoStreamSend');
set_param([mdl '/txJ'], 'RemoteAddress', host, 'RemotePort', num2str(portJ), 'Compression', 'JPEG', ...
          'Quality', '80', 'Downscale', '1', 'DatagramSize', '8192');
sysblk('txR', 'o1.VideoStreamSend');
set_param([mdl '/txR'], 'RemoteAddress', host, 'RemotePort', num2str(portJ + 1), 'Compression', 'None', ...
          'Downscale', '4', 'DatagramSize', '1472');
add_line(mdl, 'cam/1', 'txJ/1'); add_line(mdl, 'cam/1', 'txR/1');
add_block('simulink/Signal Routing/Mux', [mdl '/mux'], 'Inputs', '6');
outs = {'cam/2', 'txJ/1', 'txJ/2', 'txR/1', 'txR/2'};
if opts.display
    sysblk('disp', 'o1.VideoDisplay');
    add_line(mdl, 'cam/1', 'disp/1');
    outs{end + 1} = 'disp/1';
else
    add_block('simulink/Sources/Constant', [mdl '/nodisp'], 'Value', '0', 'SampleTime', num2str(step));
    outs{end + 1} = 'nodisp/1';
end
for k = 1:6
    c = sprintf('c%d', k);
    add_block('simulink/Signal Attributes/Data Type Conversion', [mdl '/' c], 'OutDataTypeStr', 'double');
    add_line(mdl, outs{k}, [c '/1']); add_line(mdl, [c '/1'], sprintf('mux/%d', k));
end
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1bv', ...
          'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
add_line(mdl, 'mux/1', 'log/1');           % [camera status, JPEG status, bytes, raw status, bytes, display status]
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', num2str(step), ...
          'StopTime', num2str(opts.seconds));
o1_prepare_model(mdl, struct('extmode', false));
set_param(mdl, 'MatFileLogging', 'on');
slbuild(mdl);
close_system(mdl, 0);

% run on the board while this computer receives
framesJ = {}; framesR = {};
b.runModel(mdl, 'Wait', 0);
t0 = tic;
running = b.listModels();
exe = char(running.executable(find(running.name == mdl, 1)));
assert(~isempty(exe), 'model %s ended at once: %s', mdl, b.getLog(mdl));
while toc(t0) < opts.seconds + 5
    framesJ = [framesJ, receiveAll(rxJ)]; %#ok<AGROW>
    framesR = [framesR, receiveAll(rxR)]; %#ok<AGROW>
    if toc(t0) > opts.seconds + 1 && ~b.isModelRunning(mdl)
        break
    end
    pause(0.005);
end
framesJ = [framesJ, receiveAll(rxJ)];
framesR = [framesR, receiveAll(rxR)];
log = b.getLog(mdl);
fprintf('--- program output on the board ---\n%s\n', strtrim(log));
b.getFile([fileparts(exe) '/' mdl '.mat'], fullfile(work, 'run.mat'));   % written where the program runs
L = load(fullfile(work, 'run.mat'));
X = double(L.rt_o1bv.signals.values);
t = L.rt_o1bv.time;
after = t >= 1;

% camera
fprintf('camera: %d steps, new frame in %d (after 1 s: %.1f %%), negative %d\n', size(X, 1), nnz(X(:, 1) == 1), ...
        100 * mean(X(after, 1) == 1), nnz(X(:, 1) < 0));
assert(~any(X(:, 1) < 0) && mean(X(after, 1) == 1) >= 0.5, 'camera did not deliver frames');

% display
if opts.display
    D = X(:, 6);
    fprintf('display: status 1 in %d steps, 0 (dropped) in %d, negative %s\n', nnz(D == 1), nnz(D == 0), ...
            mat2str(unique(D(D < 0))'));
    assert(~any(D < 0), 'display returned error codes');
    assert(nnz(D == 1) >= 0.5 * nnz(X(:, 1) == 1), 'display dropped more than half of the images');
end

% stream
checkSender('JPEG q80', X(:, 2:3), framesJ, rxJ, 0.8, [opts.height opts.width 3], true);
checkSender('raw RGB / 4', X(:, 4:5), framesR, rxR, 0.5, [floor(opts.height / 4) floor(opts.width / 4) 3], false);
% same step in both streams: the raw frame is the JPEG frame downscaled, within the JPEG error
takenJ = find(X(:, 2) == 1); takenR = find(X(:, 4) == 1);
idJ = cellfun(@(f) f.Id, framesJ); idR = cellfun(@(f) f.Id, framesR);
worst = Inf; pairs = 0;
for i = 1:numel(framesR)
    s = takenR(idR(i) + 1);
    j = find(takenJ == s, 1);
    if isempty(j) || ~any(idJ == j - 1), continue, end
    a = o1.internal.VideoReceiver.decode(framesJ{idJ == j - 1});
    r = o1.internal.VideoReceiver.decode(framesR{i});
    d = squeeze(mean(mean(reshape(double(a(1:4 * size(r, 1), 1:4 * size(r, 2), :)), 4, size(r, 1), 4, ...
                                  size(r, 2), 3), 1), 3));
    e = mean((d(:) - double(r(:))) .^ 2);
    worst = min(worst, 10 * log10(255 ^ 2 / max(e, eps)));
    pairs = pairs + 1;
end
fprintf('raw against JPEG of the same step: %d pairs, lowest PSNR %.1f dB\n', pairs, worst);
assert(pairs >= 10 && worst > 25, 'raw and JPEG frames of the same camera image differ');

sm = regexp(log, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(~isempty(sm) && str2double(sm{2}) == 0, 'overruns in the program (or no summary)');
bad = regexp(log, '(o1_display|o1_vstream|o1_v4l2)[^\n]*', 'match');
bad = bad(~contains(bad, ' on ') | contains(bad, 'cannot'));     % the start-up line of o1_display is fine
assert(isempty(bad), 'driver messages: %s', strjoin(bad, ' | '));
disp('BOARD VIDEO CHECK PASSED');
end

function checkSender(name, X, frames, rx, share, sz, isJpeg)
taken = find(X(:, 1) == 1);
ids = cellfun(@(f) f.Id, frames);
assert(~any(X(:, 1) < 0), '%s: status %s', name, mat2str(unique(X(X(:, 1) < 0, 1))'));
for i = 1:numel(frames)
    f = frames{i};
    img = o1.internal.VideoReceiver.decode(f);
    assert(isequal(size(img), sz), '%s: frame size %s', name, mat2str(size(img)));
    assert(numel(f.Data) == X(taken(f.Id + 1), 2), '%s: frame %d size differs from the block''s bytes', name, f.Id);
end
last = o1.internal.VideoReceiver.decode(frames{end});
fprintf(['%s: %d images taken, %d skipped, %d frames whole here (%.1f per s), lost %d, late %d, bad %d, ' ...
         'bytes per frame median %d, last image std %.1f\n'], name, numel(taken), nnz(X(:, 1) == 0), ...
        numel(frames), numel(frames) / (size(X, 1) * 0.05), rx.Lost, rx.Late, rx.Bad, ...
        round(median(X(taken, 2))), std(double(last(:))));
assert(numel(frames) >= share * numel(taken), '%s: too few frames received', name);
assert(all(diff(ids) > 0) && rx.Bad == 0, '%s: ids not increasing or bad datagrams', name);
assert(std(double(last(:))) > 1, '%s: image constant', name);
if isJpeg
    assert(all(X(taken, 2) > 0), '%s: zero-byte frames', name);
end
end

function [rx, port] = grabPair()
% a free port p with p + 1 free as well
for port = 25300 + 2 * (randperm(50) - 1)
    try
        rx = o1.internal.VideoReceiver(port);
    catch
        continue
    end
    try
        probe = udpport('datagram', 'IPV4', 'LocalPort', port + 1);
        delete(probe);
        return
    catch
        delete(rx);
    end
end
error('no two free UDP ports in 25300..25399');
end
