function test_board_pil(ip)
%TEST_BOARD_PIL  PIL (processor-in-the-loop) and execution-time profiling ON the O1.
%   A. Top-model PIL: the model is built on the board over SSH, the PIL application is started there through the
%      board's execution tool and talks to Simulink over TCP port 17730. Outputs must equal normal simulation (the
%      integer output exactly, the double output to 1e-9 relative: sin() on the board and on the host may differ in
%      the last bit), and the profile must hold one step section with 1001 calls, timer ticks of 1 ns (o1_timer_ns,
%      CLOCK_MONOTONIC) and non-zero, plausible step times.
%   B. Model-block PIL of the same model: the same checks.
%   C. External mode with "Measure task execution time": one 'start' builds and starts the model on the board; after
%      3 s and 'stop', the profiling data must be in the workspace, measured with the O1 timer, with one step section
%      of more than 1500 calls and no more calls than the steps in the program's summary (<executable>.log on the
%      board; the program steps from the moment Simulink connects).
%   Session-only registration. Needs the board at ip (default 192.168.7.2) with key-based SSH.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if nargin < 1 || isempty(ip), ip = n.default_ip; end
remoteDir = '/home/gemstone/o1-simulink-build';
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, remoteDir);
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', n.default_user, ip);
system(sprintf('%s "pkill -f ''[o]1_board_pil''"', ssh));     % an older PIL application would hold port 17730

ref = 'o1_board_pil';
buildModel(ref);
o1_prepare_model(ref, struct('pil', true, 'profile', true));
set_param(ref, 'SaveOutput', 'on', 'SaveFormat', 'Dataset', 'ReturnWorkspaceOutputs', 'on', ...
          'CodeProfilingSaveOptions', 'AllData', 'CodeExecutionProfileVariable', 'o1prof');
save_system(ref, fullfile(work, [ref '.slx']));

% A. top-model PIL
r0 = sim(ref);
t = tic;
r1 = sim(ref, 'SimulationMode', 'processor-in-the-loop (pil)');
fprintf('top-model PIL: %.0f s (build on the board, start, 1001 steps)\n', toc(t));
compareOutputs(r0, r1, 'top-model PIL');
checkProfile(r1.o1prof, 1001, 'top-model PIL');

% B. model-block PIL
top = 'o1_board_pil_top';
new_system(top); load_system(top);
add_block('simulink/Ports & Subsystems/Model', [top '/m'], 'ModelName', ref);
add_block('simulink/Sinks/Out1', [top '/y']); add_block('simulink/Sinks/Out1', [top '/z']);
add_line(top, 'm/1', 'y/1'); add_line(top, 'm/2', 'z/1');
set_param(top, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '1', ...
          'SaveOutput', 'on', 'SaveFormat', 'Dataset', 'ReturnWorkspaceOutputs', 'on', ...
          'CodeExecutionProfiling', 'on', 'CodeProfilingSaveOptions', 'AllData', 'CodeExecutionProfileVariable', 'o1prof');
t0 = sim(top);
set_param([top '/m'], 'SimulationMode', 'Processor-in-the-loop (PIL)');
t1 = sim(top);
compareOutputs(t0, t1, 'model-block PIL');
checkProfile(t1.o1prof, 1001, 'model-block PIL');
close_system(top, 0); close_system(ref, 0);

% C. external mode with task execution-time profiling
mdl = 'o1_board_prof_xm';
system(sprintf('%s "pkill -f ''[o]1_board_prof_xm''"', ssh));
buildModel(mdl);
set_param(mdl, 'StopTime', 'inf', 'DefaultParameterBehavior', 'Tunable', 'ReturnWorkspaceOutputs', 'off');
o1_prepare_model(mdl, struct('extmode', true, 'profile', true));
set_param(mdl, 'CodeProfilingSaveOptions', 'AllData', 'CodeExecutionProfileVariable', 'o1_xm_prof');
evalin('base', 'clear o1_xm_prof');
set_param(mdl, 'SimulationMode', 'external');
set_param(mdl, 'SimulationCommand', 'start');
fprintf('external mode: status %s\n', get_param(mdl, 'SimulationStatus'));
pause(3);
set_param(mdl, 'SimulationCommand', 'stop');
pause(3);
set_param(mdl, 'SimulationMode', 'normal');     % as in test_profiling_extmode_host
assert(evalin('base', 'exist(''o1_xm_prof'', ''var'')') == 1, 'no profiling data after external mode');
p = evalin('base', 'o1_xm_prof');
[~, logPath] = system(sprintf('%s "ls -t \\$(find %s -name %s.log) | head -1"', ssh, remoteDir, mdl));
logPath = strtrim(logPath);
[~, run] = system(sprintf('%s "cat %s"', ssh, logPath));
fprintf('--- program summary on the board (%s) ---\n%s\n', logPath, strtrim(run));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(~isempty(tok), 'no summary from the program');
steps = str2double(tok{1});
sec = checkProfile(p, [], 'external mode');
% the program steps from the moment Simulink connects; profiling data flows from 'start' to 'stop' (about 3 s)
assert(sec.n > 1500 && sec.n <= steps, 'external mode: %d step calls profiled, %d steps run', sec.n, steps);
close_system(mdl, 0);
disp('BOARD PIL AND PROFILING CHECK PASSED');
end

function buildModel(mdl)
% sine -> gain -> integrator -> y (double); counter -> xorshift loop -> z (exact integer result), 1 ms, 1 s
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Discrete/Discrete-Time Integrator', [mdl '/int'], 'SampleTime', '0.001');
add_block('simulink/Sinks/Out1', [mdl '/y']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'int/1'); add_line(mdl, 'int/1', 'y/1');
add_block('simulink/Sources/Counter Free-Running', [mdl '/count'], 'NumBits', '16', 'tsamp', '0.001');
add_block('simulink/User-Defined Functions/MATLAB Function', [mdl '/busy']);
add_block('simulink/Sinks/Out1', [mdl '/z']);
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', [mdl '/busy']);
ch.Script = sprintf(['function z = busy(u)\n' ...
    'x = uint32(u) + uint32(1);\n' ...
    'for k = 1:20000\n' ...
    '    x = bitxor(x, bitshift(x, 13));\n' ...
    '    x = bitxor(x, bitshift(x, -17));\n' ...
    '    x = bitxor(x, bitshift(x, 5));\n' ...
    'end\n' ...
    'z = double(x);\n']);
add_line(mdl, 'count/1', 'busy/1'); add_line(mdl, 'busy/1', 'z/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '1');
end

function compareOutputs(a, b, tag)
ya = a.yout{1}.Values.Data; yb = b.yout{1}.Values.Data;
za = a.yout{2}.Values.Data; zb = b.yout{2}.Values.Data;
dy = max(abs(ya(:) - yb(:))) / max(abs(ya(:)));
dz = max(abs(double(za(:)) - double(zb(:))));
fprintf('%s: samples %d/%d, y relative difference %g, z difference %g\n', tag, numel(ya), numel(yb), dy, dz);
assert(numel(ya) == 1001 && numel(yb) == 1001, '%s: wrong number of samples', tag);
assert(dy <= 1e-9 && dz == 0, '%s: PIL output differs from normal simulation', tag);
end

function sec = checkProfile(p, steps, tag)
% one step section: 'steps' calls (or any count when steps is empty), 1 ns ticks, non-zero plausible times
fprintf('%s profile: %d sections, %g ticks per second\n', tag, numel(p.Sections), double(p.TimerTicksPerSecond));
assert(double(p.TimerTicksPerSecond) == 1e9, '%s: not the O1 timer (1e9 ticks per second)', tag);
sec = [];
for s = p.Sections
    n = double(s.NumCalls);
    meanUs = double(s.TotalExecutionTimeInTicks) / max(n, 1) / 1e3;
    maxUs = double(s.MaximumExecutionTimeInTicks) / 1e3;
    fprintf('  section %-28s calls %6d  mean %9.3f us  max %9.3f us\n', s.Name, n, meanUs, maxUs);
    isStep = (~isempty(steps) && n == steps) || (isempty(steps) && n > 100);
    if isStep
        sec = [sec, struct('n', n, 'mean', meanUs, 'max', maxUs)]; %#ok<AGROW>
    end
end
assert(numel(sec) == 1, '%s: expected one step section', tag);
assert(sec.mean > 5 && sec.mean < 20000 && sec.max >= sec.mean && sec.max < 100000, '%s: step time not plausible', tag);
end
