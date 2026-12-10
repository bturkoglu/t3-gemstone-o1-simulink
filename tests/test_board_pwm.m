function test_board_pwm(ip)
%TEST_BOARD_PWM  o1.PWM on GPIO12 (ECAP0) at 50 Hz, duty switching 0.25 <-> 0.75 every second, started by Simulink.
%   Needs the board's udev rule board/61-o1-pwm.rules (group gpio may export PWM channels and write their files);
%   the program runs as the SSH user, without sudo. While the model runs, the kernel's period, duty_cycle and enable
%   are sampled: both duty values must appear, the period must be 20 ms, statuses 0, no overruns. Afterwards the
%   block's release must have unexported the channel. Whether the pin really switches needs a wire or a scope.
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
chip = 'C=$(for c in /sys/class/pwm/pwmchip*; do [ $(basename $(readlink -f $c/device)) = 23100000.pwm ] && echo $c; done)';
[~, out] = system(sprintf('%s ''%s; stat -c "%%G %%a" $C/export; [ -d $C/pwm0 ] && echo exported''', ssh, chip));
fprintf('ECAP0 export (group, mode): %s\n', strtrim(out));
assert(startsWith(strtrim(out), 'gpio 220'), 'udev rule board/61-o1-pwm.rules is not installed on the board');
assert(~contains(out, 'exported'), 'ECAP0 channel 0 is already exported by something else');

mdl = 'o1_board_pwm';
system(sprintf('%s "pkill -x %s"', ssh, mdl));
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Pulse Generator', [mdl '/square'], 'PulseType', 'Sample based', 'Period', '2000', ...
          'PulseWidth', '1000', 'Amplitude', '0.5', 'SampleTime', '0.001');
add_block('simulink/Sources/Constant', [mdl '/base'], 'Value', '0.25', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Add', [mdl '/sum']);
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/pwm'], 'System', 'o1.PWM');
set_param([mdl '/pwm'], 'Pin', 'GPIO12', 'Frequency', '50');
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1_pwm_st', ...
          'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
add_line(mdl, 'square/1', 'sum/1'); add_line(mdl, 'base/1', 'sum/2'); add_line(mdl, 'sum/1', 'pwm/1');
add_line(mdl, 'pwm/1', 'log/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true));
evalin('base', 'clear o1_pwm_st');

set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, strtrim(pid)));
exe = strtrim(exe);
[~, view] = system(sprintf(['%s ''%s; for i in $(seq 30); do echo $(cat $C/pwm0/period) $(cat $C/pwm0/duty_cycle) ' ...
                            '$(cat $C/pwm0/enable); sleep 0.1; done'''], ssh, chip));
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
close_system(mdl, 0);

[~, after] = system(sprintf('%s ''%s; [ -d $C/pwm0 ] && echo still exported || echo unexported''', ssh, chip));
fprintf('channel after stop: %s\n', strtrim(after));
v = sscanf(view, '%f', [3 Inf])';
fprintf('kernel samples while running: %d; periods %s; duty values %s; enable %s\n', size(v, 1), ...
        mat2str(unique(v(:, 1))'), mat2str(unique(v(:, 2))'), mat2str(unique(v(:, 3))'));
s = evalin('base', 'o1_pwm_st');
fprintf('status samples %d, nonzero %d\n', numel(s.signals.values), nnz(s.signals.values));
[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');

assert(~isempty(v) && all(v(:, 1) == 20e6) && all(v(:, 3) == 1), 'period or enable wrong');
assert(any(v(:, 2) == 5e6) && any(v(:, 2) == 15e6) && all(ismember(v(:, 2), [5e6 15e6])), 'duty values wrong');
assert(nnz(s.signals.values) == 0, 'PWM writes failed');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'overruns on the board');
assert(strcmp(strtrim(after), 'unexported'), 'channel left exported after stop');
disp('BOARD PWM BLOCK CHECK PASSED');
end
