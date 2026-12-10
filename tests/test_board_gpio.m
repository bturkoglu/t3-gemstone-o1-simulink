function test_board_gpio(ip)
%TEST_BOARD_GPIO  o1.DigitalOutput and o1.DigitalInput on the O1, nothing wired to the pins.
%   A 2 Hz square wave drives GPIO17; GPIO27 is read as an input. While the model runs, the kernel's GPIO view on the
%   board (debugfs, needs passwordless sudo) is sampled: GPIO17 must be held by "o1-simulink" as an output and be
%   seen both high and low. The input must read what gpioget reads on an unconnected pin (the device tree's pull-up),
%   all statuses must be 0 and there must be no overruns. Electrical input switching needs a wire (not tested here).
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
[~, idle] = system(sprintf('%s "gpioget \\$(gpiofind GPIO27)"', ssh));

mdl = 'o1_board_gpio';
system(sprintf('%s "pkill -x %s"', ssh, mdl));
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Pulse Generator', [mdl '/square'], 'PulseType', 'Sample based', 'Period', '500', ...
          'PulseWidth', '250', 'SampleTime', '0.001');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/out17'], 'System', 'o1.DigitalOutput');
set_param([mdl '/out17'], 'Line', 'GPIO17');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/in27'], 'System', 'o1.DigitalInput');
set_param([mdl '/in27'], 'Line', 'GPIO27', 'SampleTime', '0.001');
add_line(mdl, 'square/1', 'out17/1');
logs = {'out17/1', 'o1_gpio_ost'; 'in27/1', 'o1_gpio_in'; 'in27/2', 'o1_gpio_ist'};
for k = 1:size(logs, 1)
    add_block('simulink/Sinks/To Workspace', sprintf('%s/log%d', mdl, k), 'VariableName', logs{k, 2}, ...
              'SaveFormat', 'Structure With Time', 'MaxDataPoints', 'inf', 'SampleTime', '-1');
    add_line(mdl, logs{k, 1}, sprintf('log%d/1', k));
end
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf', ...
          'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true));
evalin('base', 'clear o1_gpio_*');

set_param(mdl, 'SimulationMode', 'external');
t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, pid] = system(sprintf('%s "pidof -s %s"', ssh, mdl));
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, strtrim(pid)));
exe = strtrim(exe);
% sample the kernel's view of GPIO17 for about 3 s (one ssh call, 30 samples 0.1 s apart)
[~, view] = system(sprintf('%s "for i in \\$(seq 30); do sudo -n grep -w GPIO17 /sys/kernel/debug/gpio; sleep 0.1; done"', ssh));
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
close_system(mdl, 0);

nHi = numel(strfind(view, 'out hi')); nLo = numel(strfind(view, 'out lo'));
owned = contains(view, 'o1-simulink');
fprintf('kernel view of GPIO17 while running: %d x "out hi", %d x "out lo", held by o1-simulink: %d\n', nHi, nLo, owned);
ost = evalin('base', 'o1_gpio_ost'); in = evalin('base', 'o1_gpio_in'); ist = evalin('base', 'o1_gpio_ist');
v = double(in.signals.values(:));
fprintf('samples %d, output status nonzero %d, input status nonzero %d, input values seen %s (gpioget idle: %s)\n', ...
        numel(v), nnz(ost.signals.values), nnz(ist.signals.values), mat2str(unique(v)'), strtrim(idle));
[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');

assert(owned && nHi >= 3 && nLo >= 3, 'GPIO17 was not seen switching');
assert(nnz(ost.signals.values) == 0 && nnz(ist.signals.values) == 0, 'GPIO calls failed');
assert(isscalar(unique(v)) && unique(v) == str2double(strtrim(idle)), 'input does not match gpioget');
assert(~isempty(tok) && str2double(tok{2}) == 0, 'overruns on the board');
disp('BOARD GPIO BLOCKS CHECK PASSED');
end
