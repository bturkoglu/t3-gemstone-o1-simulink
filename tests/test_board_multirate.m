function test_board_multirate(ip)
%TEST_BOARD_MULTIRATE  Two rates in separate real-time threads on the O1: IMU at 1 kHz, TIDL inference at 20 Hz.
%   A multitasking model: the base task (1 ms) reads the ICM-20948 through o1.IMU; the 20 Hz task runs RegNetX-200MF
%   on the C7x through o1.TIDL (about 5 ms, five base steps) on two test images that alternate every two runs.
%   Rate Transition blocks carry the base task's Digital Clock to the slow task and the slow task's copy back.
%   Checks on every uploaded sample:
%   - base task: 1 ms grid without gaps, IMU status 0, no overruns (in a single-tasking model the 5 ms inference
%     would overrun the 1 ms step);
%   - slow task: TIDL status 0, outputs equal to TI's onnxruntime TIDL provider for the image of that run, no
%     overruns, about one run per 50 base steps;
%   - Rate Transition data (deterministic transfer): the slow task sees the clock value of its release step, the
%     base task sees the slow task's value from the previous slow period (initial value 0 in the first period).
%   Session-only registration.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'), here);
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);
model_dir = '/opt/model_zoo/ONR-CL-6360-regNetx-200mf';
[img, ep] = tidl_board_refs(ip, work, model_dir, 2);
assignin('base', 'o1_mr_img0', img{1});
assignin('base', 'o1_mr_img1', img{2});

o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
mdl = 'o1_board_mrate';
system(sprintf('%s "sudo -n pkill -x %s"', ssh, mdl));
new_system(mdl); load_system(mdl);
% base task, 1 ms
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/imu'], 'System', 'o1.IMU');
set_param([mdl '/imu'], 'AccelRange', '2 g', 'SampleTime', '0.001');
add_block('simulink/Sources/Digital Clock', [mdl '/clock'], 'SampleTime', '0.001');
add_block('simulink/Signal Attributes/Rate Transition', [mdl '/down'], 'OutPortSampleTime', '0.05');
add_block('simulink/Signal Attributes/Rate Transition', [mdl '/up'], 'OutPortSampleTime', '0.001');
% slow task, 50 ms
add_block('simulink/Math Operations/Gain', [mdl '/copy'], 'Gain', '1');
add_block('simulink/Sources/Constant', [mdl '/img0'], 'Value', 'o1_mr_img0');
add_block('simulink/Sources/Constant', [mdl '/img1'], 'Value', 'o1_mr_img1');
add_block('simulink/Sources/Pulse Generator', [mdl '/sel'], 'PulseType', 'Sample based', 'Period', '4', ...
          'PulseWidth', '2', 'SampleTime', '0.05', 'Amplitude', '1');
add_block('simulink/Signal Routing/Switch', [mdl '/switch'], 'Criteria', 'u2 >= Threshold', 'Threshold', '0.5');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/tidl'], 'System', 'o1.TIDL');
set_param([mdl '/tidl'], 'ArtifactsFolder', [model_dir '/artifacts'], 'SampleTime', '0.05');
add_line(mdl, 'clock/1', 'down/1'); add_line(mdl, 'down/1', 'copy/1'); add_line(mdl, 'copy/1', 'up/1');
add_line(mdl, 'img1/1', 'switch/1'); add_line(mdl, 'sel/1', 'switch/2'); add_line(mdl, 'img0/1', 'switch/3');
add_line(mdl, 'switch/1', 'tidl/1');
for k = 2:3                                                 % gyro and temperature are not used here
    add_block('simulink/Sinks/Terminator', sprintf('%s/term%d', mdl, k));
    add_line(mdl, sprintf('imu/%d', k), sprintf('term%d/1', k));
end
logs = {'imu/4', 'o1_mr_imu_status'; 'imu/1', 'o1_mr_acc'; 'up/1', 'o1_mr_up'; 'copy/1', 'o1_mr_seen'; ...
        'tidl/1', 'o1_mr_y'; 'tidl/2', 'o1_mr_tidl_status'; 'tidl/3', 'o1_mr_ms'; 'sel/1', 'o1_mr_sel'};
for k = 1:size(logs, 1)
    b = sprintf('%s/log%d', mdl, k);
    add_block('simulink/Sinks/To Workspace', b, 'VariableName', logs{k, 2}, 'SaveFormat', 'Structure With Time', ...
              'MaxDataPoints', 'inf', 'SampleTime', '-1');
    add_line(mdl, logs{k, 1}, sprintf('log%d/1', k));
end
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true, 'multitasking', true));
evalin('base', 'clear o1_mr_imu_status o1_mr_acc o1_mr_up o1_mr_seen o1_mr_y o1_mr_tidl_status o1_mr_ms o1_mr_sel');

set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
pid = strtrim(pid);
[~, thr] = system(sprintf('%s "ps -L -o user=,cls=,rtprio= -p %s | sort | uniq -c"', ssh, pid));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, pid));
exe = strtrim(exe);
fprintf('program %s (pid %s), threads (count user class priority):\n%s', exe, pid, thr);
pause(6);
set_param(mdl, 'SimulationCommand', 'stop');
pause(3);
close_system(mdl, 0);
[~, left] = system(sprintf('%s "pidof %s || echo none"', ssh, mdl));

get = @(v) evalin('base', v);
assert(evalin('base', 'exist(''o1_mr_y'', ''var'')') == 1, 'no uploaded data');
% base task
st = get('o1_mr_imu_status'); acc = get('o1_mr_acc'); up = get('o1_mr_up');
tb = round(up.time / 0.001);                              % base step numbers
U = double(up.signals.values(:));
k = floor(tb / 50);                                       % slow period of each base step
wantU = max(k - 1, 0) * 0.05;                             % previous period's value, 0 in the first
A = reshape(permute(double(acc.signals.values), [3 1 2]), size(acc.signals.values, 3), []);
fprintf(['base task: samples %d (gaps %d), IMU status nonzero %d, |a| mean %.3f m/s^2, ' ...
         'slow->fast value wrong in %d samples\n'], numel(tb), sum(diff(tb) ~= 1), nnz(st.signals.values), ...
        mean(sqrt(sum(A.^2, 2))), sum(abs(U - wantU) > 1e-9));
% slow task
y = get('o1_mr_y'); ts = get('o1_mr_tidl_status'); ms = get('o1_mr_ms'); sel = get('o1_mr_sel'); seen = get('o1_mr_seen');
Y = double(y.signals.values);
if ndims(Y) == 3, Y = reshape(Y, size(Y, 1), []); else, Y = Y.'; end
P = double(sel.signals.values(:)); S = double(ts.signals.values(:)); M = double(ms.signals.values(:));
E = double(seen.signals.values(:)); te = round(seen.time / 0.001);
m = min([size(Y, 2), numel(P), numel(S), numel(M)]);
Y = Y(:, 1:m); P = P(1:m); S = S(1:m); M = M(1:m);
want = ep(:, 1 + (P.' >= 0.5));
d = max(abs(Y - want), [], 1);
fprintf(['slow task: runs %d (release steps multiple of 50: %d, gaps %d), TIDL status nonzero %d, largest ' ...
         '|block - TI provider| %.3g, inference %.2f ms median / %.2f max, fast->slow value wrong in %d runs\n'], ...
        m, all(mod(te, 50) == 0), sum(diff(te) ~= 50), nnz(S), max(d), median(M), max(M), ...
        sum(abs(E - te * 0.001) > 1e-9));
[~, run] = system(sprintf('%s "grep -a -E ''o1_rt_main'' %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));
fprintf('left on the board after stop: %s\n', strtrim(left));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
task = regexp(run, 'task 1 \(every 50 steps\): runs (\d+), overruns (\d+)', 'tokens', 'once');

assert(contains(run, 'multitasking, 1 slower rate(s)'), 'not run as multitasking');
assert(contains(thr, 'FF     80') && contains(thr, 'FF     79'), 'threads lack SCHED_FIFO 80 / 79');
assert(numel(tb) > 4000 && all(diff(tb) == 1), 'base task: too few samples or gaps');
assert(nnz(st.signals.values) == 0, 'IMU reads failed');
assert(all(abs(U - wantU) < 1e-9), 'slow-to-fast Rate Transition value wrong');
assert(m > 80 && all(mod(te, 50) == 0) && all(diff(te) == 50), 'slow task: too few runs, gaps or wrong release');
assert(all(abs(E - te * 0.001) < 1e-9), 'fast-to-slow Rate Transition value wrong');
assert(nnz(S) == 0 && max(d) < 1e-3, 'TIDL failed or outputs differ from TI''s provider');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'base task overruns');
assert(~isempty(task) && str2double(task{2}) == 0, 'slow task overruns');
assert(strcmp(strtrim(left), 'none'), 'program still running after stop');
disp('BOARD MULTIRATE CHECK PASSED');
end
