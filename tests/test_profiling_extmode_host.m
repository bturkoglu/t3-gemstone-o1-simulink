% Host test of task execution-time profiling in XCP external mode through src/o1_rt_main.c (no board).
%   1. Host build with o1_rt_main.c with "Measure task execution time" (o1_prepare_model with board false, extmode true,
%      profile true). The program is started by hand on port 17743; Simulink connects, runs 3 s and stops. Checks: the
%      generated main became the profiling shim, the profiler wrapped its calls, profiling data arrived in the
%      workspace with one step section with at least 1500 calls (3 s at 1 ms) and no more calls than the steps the
%      program ran (it steps from the moment Simulink connects), and the times are non-zero and plausible. The
%      uploaded signal stays correct (each sample equals 2*sin(2*pi*5*t) at its time stamp).
%   2. The same model started by one SimulationCommand 'start' with the test-only host variant of the O1 board
%      (o1_target_definition('host')): the board's start-command logic starts the program with -port of the selected
%      connection (17744), and profiling data arrives as well.
%   On the Mac the profiler uses MathWorks' host timer (host toolchain); on the board it uses the O1 timer
%   (o1_timer_ns), which tests/test_pil_host.m checks through PIL.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_prof_xm_host';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1');
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1_pxm_y', ...
          'SaveFormat', 'Structure With Time', 'SampleTime', '0.001');
add_line(mdl, 'gain/1', 'log/1');                         % uploaded signal: must still be 2*sin(2*pi*5*t)
addBusyBlock(mdl, 5000);                                  % some work per step, so the step time is well above 1 us
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf', ...
          'DefaultParameterBehavior', 'Tunable');
o1_prepare_model(mdl, struct('board', false, 'extmode', true, 'profile', true));
set_param(mdl, 'CodeProfilingSaveOptions', 'AllData', 'CodeExecutionProfileVariable', 'o1_xm_prof');
assert(strcmp(get_param(mdl, 'GenerateSampleERTMain'), 'on'), 'profiling needs the generated main');

% 1. host build, started by hand
slbuild(mdl);
bdir = fullfile(work, [mdl '_ert_rtw']);
shim = fileread(fullfile(bdir, 'ert_main.c'));
assert(contains(shim, 'o1_prof_step') && contains(shim, 'taskTimeStart_') && ~contains(shim, 'main('), ...
       'ert_main.c is not the instrumented profiling shim');
assert(isfile(fullfile(bdir, 'o1_rt_main_prof.c')), 'o1_rt_main_prof.c missing');
fprintf('profiling shim: %d probe calls in ert_main.c\n', numel(strfind(shim, 'taskTimeStart_')));
exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built');
logf = fullfile(work, 'run1.log');
system(sprintf('"%s" -port 17743 > "%s" 2>&1 &', exe, logf));
pause(1.5);
set_param(mdl, 'ExtModeMexArgs', '''127.0.0.1'' 0 17743');
p1 = runExtMode(mdl, 'connect');
log1 = fileread(logf);
fprintf('--- program output ---\n%s\n', strtrim(log1));
checkProfile(p1, log1, mdl, 'manual start');

% 2. one-click start through the start-command logic of the board (host test variant)
trace = fullfile(work, 'start.trace');
h = o1_target_definition('host', struct('xcpPort', '17744', 'pilPort', '17745', 'traceFile', trace));
removeHost(h);
target.add([h.board, h.connection, h.pil_connection], 'SuppressOutput', true);
cleanHost = onCleanup(@() removeHost(h));
set_param(mdl, 'HardwareBoard', h.board.Name);
set_param(mdl, 'HardwareConnection', ['TargetConnection-' h.connection.Name]);
p2 = runExtMode(mdl, 'start');
started = strtrim(fileread(trace));
fprintf('start command ran: %s\n', started);
assert(startsWith(started, 'run ') && endsWith(started, ['/' mdl ' -port 17744']), 'unexpected start: %s', started);
log2 = fileread(fullfile(work, [mdl '.log']));
fprintf('--- program output ---\n%s\n', strtrim(log2));
checkProfile(p2, log2, mdl, 'one-click start');
close_system(mdl, 0);
disp('HOST EXTERNAL MODE PROFILING CHECK PASSED');

function p = runExtMode(mdl, how)
% connect (program already running) or start (build if needed, start through the board's execution tool), run 3 s
evalin('base', 'clear o1_xm_prof o1_pxm_y');
set_param(mdl, 'SimulationMode', 'external');
if strcmp(how, 'connect')
    set_param(mdl, 'SimulationCommand', 'connect');
    pause(1);
end
set_param(mdl, 'SimulationCommand', 'start');
pause(1);
fprintf('%s: status %s\n', how, get_param(mdl, 'SimulationStatus'));
pause(2);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
set_param(mdl, 'SimulationMode', 'normal');
assert(evalin('base', 'exist(''o1_xm_prof'', ''var'')') == 1, 'no profiling data (o1_xm_prof) after %s', how);
p = evalin('base', 'o1_xm_prof');
% the uploaded signal is unchanged by the profiling build: every sample equals 2*sin(2*pi*5*t) at its time stamp.
% Gaps in the 1 ms grid are printed, not checked: on the Mac they occur with and without profiling (no real-time
% scheduling; seen in test runs: 0 and 3 gaps without profiling, 1 and 0 with it, in 3 s runs).
assert(evalin('base', 'exist(''o1_pxm_y'', ''var'')') == 1, 'no uploaded signal after %s', how);
y = evalin('base', 'o1_pxm_y');
t = double(y.time(:)); v = double(y.signals.values(:));
resid = max(abs(v - 2 * sin(2 * pi * 5 * t)));
gaps = sum(abs(diff(t) - 0.001) > 1e-9);
fprintf('%s: uploaded %d samples, %.3f..%.3f s, gaps %d, max residual %.1e\n', how, numel(t), t(1), t(end), gaps, resid);
assert(numel(t) > 1500 && resid < 1e-9, '%s: uploaded signal wrong', how);
end

function checkProfile(p, log, mdl, tag)
tok = regexp(log, 'steps (\d+), overruns', 'tokens', 'once');
assert(~isempty(tok), '%s: program did not finish (no summary line)', tag);
steps = str2double(tok{1});
fprintf('%s: %s, %d sections\n', tag, class(p), numel(p.Sections));
stepSec = [];
for s = p.Sections
    n = double(s.NumCalls);
    meanUs = 0; maxUs = 0;
    if n > 0
        meanUs = double(s.TotalExecutionTimeInTicks) / n / double(p.TimerTicksPerSecond) * 1e6;
        maxUs = double(s.MaximumExecutionTimeInTicks) / double(p.TimerTicksPerSecond) * 1e6;
    end
    fprintf('  section %-28s calls %6d  mean %9.3f us  max %9.3f us\n', s.Name, n, meanUs, maxUs);
    if contains(s.Name, [mdl '_step']) || contains(s.Name, '[0.001 0]')
        stepSec = [stepSec, struct('n', n, 'mean', meanUs, 'max', maxUs)]; %#ok<AGROW>
    end
end
assert(numel(stepSec) == 1, '%s: expected one step section', tag);
fprintf('  program ran %d steps; step section has %d calls\n', steps, stepSec.n);
% the program steps from the moment Simulink connects; profiling data flows from 'start' to 'stop' (about 3 s)
assert(stepSec.n > 1500 && stepSec.n <= steps, '%s: step calls do not fit the steps run', tag);
assert(stepSec.mean > 1 && stepSec.mean < 1000 && stepSec.max < 1e5, '%s: step time not plausible', tag);
end

function addBusyBlock(mdl, iterations)
% counter -> MATLAB Function (xorshift loop, exact integer result) -> second outport
add_block('simulink/Sources/Counter Free-Running', [mdl '/count'], 'NumBits', '16', 'tsamp', '0.001');
add_block('simulink/User-Defined Functions/MATLAB Function', [mdl '/busy']);
add_block('simulink/Sinks/Out1', [mdl '/z']);
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', [mdl '/busy']);
ch.Script = sprintf(['function z = busy(u)\n' ...
    'x = uint32(u) + uint32(1);\n' ...
    'for k = 1:%d\n' ...
    '    x = bitxor(x, bitshift(x, 13));\n' ...
    '    x = bitxor(x, bitshift(x, -17));\n' ...
    '    x = bitxor(x, bitshift(x, 5));\n' ...
    'end\n' ...
    'z = double(x);\n'], iterations);
add_line(mdl, 'count/1', 'busy/1'); add_line(mdl, 'busy/1', 'z/1');
end

function removeHost(h)
for c = {h.connection.Name, h.pil_connection.Name}
    o = target.get('TargetConnection', 'Name', c{1});
    if ~isempty(o), target.remove(o, 'IncludeAssociations', true, 'SuppressOutput', true); end
end
b = target.get('Board', 'Name', h.board.Name);
if ~isempty(b), target.remove(b, 'IncludeAssociations', true, 'SuppressOutput', true); end
end
