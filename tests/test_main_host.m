% Host test of src/o1_rt_main.c (no board): build a small model with the custom main for the Mac and run it.
% Checks that the main compiles against generated code, runs the requested number of steps and paces them on the
% clock (2 s at 1 ms, by the program's own run time; the wall time seen from MATLAB also holds process start-up,
% which macOS can stretch by seconds for a freshly built file). Timing on macOS says nothing about the board.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_main_host';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '2');
o1_prepare_model(mdl, struct('board', false));
slbuild(mdl);
close_system(mdl, 0);

exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built: %s', exe);
t0 = tic; [st, out] = system(['"' exe '" 2>&1']); wall = toc(t0);
fprintf('%s\nexit %d, wall %.3f s\n', strtrim(out), st, wall);
tok = regexp(out, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(st == 0 && ~isempty(tok), 'main did not finish cleanly');
assert(str2double(tok{1}) == 2000, 'expected 2000 steps, got %s', tok{1});
rt = regexp(out, 'run time ([\d.]+) s', 'tokens', 'once');
assert(~isempty(rt), 'no run time in the summary');
assert(str2double(rt{1}) > 1.95 && str2double(rt{1}) < 2.2, 'run did not follow the clock (run time %s s)', rt{1});
disp('HOST MAIN CHECK PASSED');
