function test_board_tidl(ip)
%TEST_BOARD_TIDL  The o1.TIDL block running a compiled classifier on the O1's C7x/MMA, started from Simulink.
%   1. On the board (as root): tests/py/tidl_reference.py prepares two ImageNet test images of the board's
%      /opt/edgeai-test-data for the preinstalled RegNetX-200MF (/opt/model_zoo) and stores the outputs of TI's own
%      onnxruntime TIDL execution provider for them.
%   2. A model switches between the two images every 2 steps (20 Hz) and feeds them, as MATLAB H x W x C uint8
%      images, to the o1.TIDL block; external mode uploads every output.
%   3. Checks every uploaded step: status 0, the 1000 outputs equal TI's provider output for the image of that step,
%      the program ran as root with SCHED_FIFO, no overruns, and Simulink's stop ended it.
%   Session-only registration.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'), here);
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);
model_dir = '/opt/model_zoo/ONR-CL-6360-regNetx-200mf';

% 1. references on the board
[img, ep] = tidl_board_refs(ip, work, model_dir, 2);
[~, top] = max(ep);
fprintf('TI provider top-1 (0-based): %d and %d\n', top - 1);
assignin('base', 'o1_tidl_img0', img{1});
assignin('base', 'o1_tidl_img1', img{2});

% 2. model
o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
mdl = 'o1_board_tidl';
system(sprintf('%s "sudo -n pkill -x %s"', ssh, mdl));   % an older copy would hold the XCP port and the C7x
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Constant', [mdl '/img0'], 'Value', 'o1_tidl_img0');
add_block('simulink/Sources/Constant', [mdl '/img1'], 'Value', 'o1_tidl_img1');
add_block('simulink/Sources/Pulse Generator', [mdl '/sel'], 'PulseType', 'Sample based', 'Period', '4', ...
          'PulseWidth', '2', 'SampleTime', '0.05', 'Amplitude', '1');
add_block('simulink/Signal Routing/Switch', [mdl '/switch'], 'Criteria', 'u2 >= Threshold', 'Threshold', '0.5');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/tidl'], 'System', 'o1.TIDL');
set_param([mdl '/tidl'], 'ArtifactsFolder', [model_dir '/artifacts'], 'SampleTime', '0.05');
add_line(mdl, 'img1/1', 'switch/1');
add_line(mdl, 'sel/1', 'switch/2');
add_line(mdl, 'img0/1', 'switch/3');
add_line(mdl, 'switch/1', 'tidl/1');
logs = {'tidl/1', 'o1_tidl_y'; 'tidl/2', 'o1_tidl_status'; 'tidl/3', 'o1_tidl_ms'; 'sel/1', 'o1_tidl_sel'};
for k = 1:size(logs, 1)
    b = sprintf('%s/log%d', mdl, k);
    add_block('simulink/Sinks/To Workspace', b, 'VariableName', logs{k, 2}, 'SaveFormat', 'Structure With Time', ...
              'MaxDataPoints', 'inf', 'SampleTime', '-1');
    add_line(mdl, logs{k, 1}, sprintf('log%d/1', k));
end
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.05', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true));
evalin('base', 'clear o1_tidl_y o1_tidl_status o1_tidl_ms o1_tidl_sel');

set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
pid = strtrim(pid);
[~, owner] = system(sprintf('%s "ps -o user=,cls=,rtprio= -p %s"', ssh, pid));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, pid));
exe = strtrim(exe);
fprintf('program %s (pid %s): user, class, priority = %s\n', exe, pid, strtrim(owner));
pause(5);
set_param(mdl, 'SimulationCommand', 'stop');
pause(3);
close_system(mdl, 0);
[~, left] = system(sprintf('%s "pidof %s || echo none"', ssh, mdl));

% 3. checks
get = @(v) evalin('base', v);
assert(evalin('base', 'exist(''o1_tidl_y'', ''var'')') == 1, 'no uploaded data');
y = get('o1_tidl_y'); st = get('o1_tidl_status'); ms = get('o1_tidl_ms'); sel = get('o1_tidl_sel');
Y = double(y.signals.values);
if ndims(Y) == 3, Y = reshape(Y, size(Y, 1), []); else, Y = Y.'; end   % -> 1000 x steps
S = double(st.signals.values(:)); M = double(ms.signals.values(:)); P = double(sel.signals.values(:));
steps = min([size(Y, 2), numel(S), numel(P)]);
Y = Y(:, 1:steps); S = S(1:steps); M = M(1:steps); P = P(1:steps);
want = ep(:, 1 + (P.' >= 0.5));                 % image 1 when the pulse is high
d = max(abs(Y - want), [], 1);
[~, topY] = max(Y);
[~, topW] = max(want);
gaps = sum(abs(diff(y.time(1:steps)) - 0.05) > 1e-9);
fprintf(['steps %d (gaps %d), image 1 in %d steps, status nonzero %d, largest |block - TI provider| %.3g, ' ...
         'top-1 equal %d/%d, inference %.2f ms median, %.2f ms max\n'], steps, gaps, sum(P >= 0.5), nnz(S), max(d), ...
        sum(topY == topW), steps, median(M), max(M));
[~, run] = system(sprintf('%s "grep -a -E ''o1_rt_main|steps'' %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
fprintf('left on the board after stop: [%s]\n', strtrim(strrep(left, newline, ' ')));

assert(startsWith(strtrim(owner), 'root') && contains(owner, 'FF'), 'program did not run as root with SCHED_FIFO');
assert(steps > 60 && gaps == 0, 'too few steps or gaps');
assert(sum(P >= 0.5) > 20 && sum(P < 0.5) > 20, 'both images must be seen');
assert(nnz(S) == 0, 'TIDL runs failed');
assert(max(d) < 1e-3 && all(topY == topW), 'outputs differ from TI''s provider');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'overruns on the board');
assert(strcmp(strtrim(left), 'none'), 'program still running after stop');
disp('BOARD TIDL BLOCK CHECK PASSED');
end
