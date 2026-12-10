function test_board_imu(ip)
%TEST_BOARD_IMU  The o1.IMU block reading the O1's ICM-20948 at 1 kHz on the board, data seen in Simulink.
%   Board at rest. External mode run of about 4 s; checks every uploaded sample: status 0, |accel| near 9.81 m/s^2
%   (range +-2 g), gyro mean near zero, plausible die temperature, values that change from step to step, no
%   overruns in the program's own summary. Session-only registration.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, '/home/gemstone/o1-simulink-build');
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);

mdl = 'o1_board_imu';
system(sprintf('%s "pkill -x %s"', ssh, mdl(1:min(end, 15))));   % an older copy would hold the XCP port
new_system(mdl); load_system(mdl);
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/imu'], 'System', 'o1.IMU');
set_param([mdl '/imu'], 'AccelRange', '2 g', 'SampleTime', '0.001');
names = {'acc', 'gyro', 'temp', 'status'};
for k = 1:4
    add_block('simulink/Sinks/To Workspace', [mdl '/log_' names{k}], 'VariableName', ['o1_imu_' names{k}], ...
              'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
    add_line(mdl, sprintf('imu/%d', k), ['log_' names{k} '/1']);
end
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true));
evalin('base', 'clear o1_imu_*');

set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
pid = strtrim(pid);
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, pid));
exe = strtrim(exe);
pause(4);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
close_system(mdl, 0);

get = @(v) evalin('base', v);
assert(evalin('base', 'exist(''o1_imu_acc'', ''var'')') == 1, 'no uploaded data');
acc = get('o1_imu_acc'); gyro = get('o1_imu_gyro'); temp = get('o1_imu_temp'); st = get('o1_imu_status');
rows = @(v) reshape(permute(double(v), [3 1 2]), size(v, 3), []);   % 3x1xN (vector signal) -> Nx3
A = rows(acc.signals.values); G = rows(gyro.signals.values);
T = double(temp.signals.values(:)); S = double(st.signals.values(:));
nA = sqrt(sum(A.^2, 2));
changed = mean(any(diff(A) ~= 0, 2));
gaps = sum(abs(diff(acc.time) - 0.001) > 1e-9);
fprintf(['samples %d (gaps %d), status nonzero %d, |a| mean %.3f m/s^2 sd %.3f, gyro mean [%.4f %.4f %.4f] rad/s, ' ...
         'temp %.1f C, changed %.0f %%\n'], numel(nA), gaps, nnz(S), mean(nA), std(nA), mean(G), mean(T), 100 * changed);

[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');

assert(numel(nA) > 3000 && gaps == 0, 'too few samples or gaps');
assert(nnz(S) == 0, 'sensor reads failed');
assert(abs(mean(nA) - 9.81) < 0.5, '|a| is not 1 g');
assert(all(abs(mean(G)) < 0.1), 'gyro mean not near zero (board moving?)');
assert(mean(T) > 10 && mean(T) < 80, 'implausible temperature');
assert(changed > 0.5, 'values do not change (stuck?)');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'overruns on the board');
disp('BOARD IMU BLOCK CHECK PASSED');
end
