% Host dry run of PIL and execution-time profiling (no board): the same PIL protocol, rtiostream TCP interface, PIL
% main arguments, profiling timer (o1_timer.c) and start-command logic as the O1 board, from the test-only host
% variant o1_target_definition('host'); the PIL application is built with this computer's compiler and runs here.
%   A. Top-model PIL of a model prepared with o1_prepare_model (pil, profile): outputs equal normal simulation
%      exactly, the start command gave the PIL application "-blocking 1 -port 17741", the generated code reads the
%      O1 timer, and the step section of the profile has one call per step with plausible times.
%   B. Model-block PIL of the same model inside a top model: the same checks.
% The model computes a sine through a gain and an integrator (double) and an xorshift loop (exact integer result)
% that makes each step take tens of microseconds, well above the 1 us resolution of CLOCK_MONOTONIC on macOS.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

trace = fullfile(work, 'start.trace');
h = o1_target_definition('host', struct('pilPort', '17741', 'xcpPort', '17742', 'traceFile', trace));
removeHost(h);
target.add([h.board, h.connection, h.pil_connection], 'SuppressOutput', true);
cleanHost = onCleanup(@() removeHost(h));

ref = 'o1_pil_host';
new_system(ref); load_system(ref);
add_block('simulink/Sources/Sine Wave', [ref '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [ref '/gain'], 'Gain', '2');
add_block('simulink/Discrete/Discrete-Time Integrator', [ref '/int'], 'SampleTime', '0.001');
add_block('simulink/Sinks/Out1', [ref '/y']);
add_line(ref, 'sine/1', 'gain/1'); add_line(ref, 'gain/1', 'int/1'); add_line(ref, 'int/1', 'y/1');
add_block('simulink/Sources/Counter Free-Running', [ref '/count'], 'NumBits', '16', 'tsamp', '0.001');
add_block('simulink/User-Defined Functions/MATLAB Function', [ref '/busy']);
add_block('simulink/Sinks/Out1', [ref '/z']);
ch = sfroot().find('-isa', 'Stateflow.EMChart', 'Path', [ref '/busy']);
ch.Script = sprintf(['function z = busy(u)\n' ...
    'x = uint32(u) + uint32(1);\n' ...
    'for k = 1:20000\n' ...
    '    x = bitxor(x, bitshift(x, 13));\n' ...
    '    x = bitxor(x, bitshift(x, -17));\n' ...
    '    x = bitxor(x, bitshift(x, 5));\n' ...
    'end\n' ...
    'z = double(x);\n']);
add_line(ref, 'count/1', 'busy/1'); add_line(ref, 'busy/1', 'z/1');
set_param(ref, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '1');
o1_prepare_model(ref, struct('board', false, 'pil', true, 'profile', true));
set_param(ref, 'HardwareBoard', h.board.Name);                 % the host variant of the O1 board
set_param(ref, 'HardwareConnection', ['TargetConnection-' h.pil_connection.Name]);
set_param(ref, 'SaveOutput', 'on', 'SaveFormat', 'Dataset', 'ReturnWorkspaceOutputs', 'on', ...
          'CodeProfilingSaveOptions', 'AllData', 'CodeExecutionProfileVariable', 'o1prof');
fprintf('device %s, toolchain %s, connection %s\n', get_param(ref, 'ProdHWDeviceType'), ...
        get_param(ref, 'Toolchain'), get_param(ref, 'HardwareConnection'));
save_system(ref, fullfile(work, [ref '.slx']));

% A. top-model PIL
r0 = sim(ref);
r1 = sim(ref, 'SimulationMode', 'processor-in-the-loop (pil)');
compareOutputs(r0, r1, 'top-model PIL');
checkStart(trace, fullfile([ref '_ert_rtw'], 'pil', ref));
checkTimerInCode(fullfile(work, [ref '_ert_rtw'], 'pil'));
checkProfile(r1.o1prof, 1001, 'top-model PIL');

% B. model-block PIL
top = 'o1_pil_host_top';
new_system(top); load_system(top);
add_block('simulink/Ports & Subsystems/Model', [top '/m'], 'ModelName', ref);
add_block('simulink/Sinks/Out1', [top '/y']); add_block('simulink/Sinks/Out1', [top '/z']);
add_line(top, 'm/1', 'y/1'); add_line(top, 'm/2', 'z/1');
set_param(top, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '1', ...
          'SaveOutput', 'on', 'SaveFormat', 'Dataset', 'ReturnWorkspaceOutputs', 'on', ...
          'CodeExecutionProfiling', 'on', 'CodeProfilingSaveOptions', 'AllData', 'CodeExecutionProfileVariable', 'o1prof');
delete(trace);
t0 = sim(top);
set_param([top '/m'], 'SimulationMode', 'Processor-in-the-loop (PIL)');
t1 = sim(top);
compareOutputs(t0, t1, 'model-block PIL');
checkStart(trace, fullfile('slprj', 'ert', ref, 'pil', ref));
checkTimerInCode(fullfile(work, 'slprj', 'ert', ref, 'pil'));
checkProfile(t1.o1prof, 1001, 'model-block PIL');
close_system(top, 0); close_system(ref, 0);
disp('HOST PIL CHECK PASSED');

function compareOutputs(a, b, tag)
for k = 1:2
    ya = a.yout{k}.Values.Data; yb = b.yout{k}.Values.Data;
    d = max(abs(double(ya(:)) - double(yb(:))));
    fprintf('%s, output %d: samples %d (normal) %d (PIL), max difference %g\n', tag, k, numel(ya), numel(yb), d);
    assert(numel(ya) == numel(yb) && numel(ya) == 1001 && d == 0, '%s: output %d differs from normal simulation', tag, k);
end
end

function checkStart(trace, exeTail)
% the start command must have run the PIL application with the PIL arguments of the board's main function
started = strtrim(fileread(trace));
fprintf('start command ran: %s\n', started);
expected = [exeTail ' -blocking 1 -port 17741'];
assert(startsWith(started, 'pil ') && endsWith(started, expected), 'unexpected start command (expected ...%s)', expected);
end

function checkTimerInCode(pilDir)
% the instrumented PIL code must read the O1 timer and build o1_timer.c
files = dir(fullfile(pilDir, '**', '*.*'));
uses = false;
for f = files'
    if ~f.isdir && any(endsWith(f.name, {'.c', '.h'}))
        if contains(fileread(fullfile(f.folder, f.name)), 'o1_timer_ns()')
            uses = true;
            fprintf('timer read in %s\n', fullfile(f.folder, f.name));
            break
        end
    end
end
assert(uses, 'no call of o1_timer_ns() in the PIL code under %s', pilDir);
objs = dir(fullfile(pilDir, '**', 'o1_timer.o'));
assert(~isempty(objs), 'o1_timer.c not compiled into the PIL application');
end

function checkProfile(p, steps, tag)
fprintf('%s profile: %d sections, %g timer ticks per second\n', tag, numel(p.Sections), double(p.TimerTicksPerSecond));
found = 0;
for s = p.Sections
    n = double(s.NumCalls);
    meanUs = double(s.TotalExecutionTimeInTicks) / max(n, 1) / double(p.TimerTicksPerSecond) * 1e6;
    maxUs = double(s.MaximumExecutionTimeInTicks) / double(p.TimerTicksPerSecond) * 1e6;
    fprintf('  section %-28s calls %5d  mean %9.3f us  max %9.3f us\n', s.Name, n, meanUs, maxUs);
    if n == steps
        found = found + 1;
        assert(meanUs > 5 && meanUs < 20000 && maxUs >= meanUs && maxUs < 100000, '%s: step time not plausible', tag);
    end
end
assert(found == 1, '%s: expected one section with %d calls', tag, steps);
end

function removeHost(h)
for c = {h.connection.Name, h.pil_connection.Name}
    o = target.get('TargetConnection', 'Name', c{1});
    if ~isempty(o), target.remove(o, 'IncludeAssociations', true, 'SuppressOutput', true); end
end
b = target.get('Board', 'Name', h.board.Name);
if ~isempty(b), target.remove(b, 'IncludeAssociations', true, 'SuppressOutput', true); end
end
