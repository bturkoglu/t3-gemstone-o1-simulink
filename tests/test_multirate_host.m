% Host test of the multitasking part of src/o1_rt_main.c (no board): a two-rate model (1 ms and 50 ms, joined by
% Rate Transition blocks) built for the Mac with "treat each discrete rate as a separate task". Checks that the
% postcodegen hook finds the two tasks, the main starts a thread for the 50 ms rate and runs it 40 times in 2 s, and
% at most a few step overruns. macOS gives no real-time guarantee: under load some base steps start late, so up to
% 5 % of them may overrun here; test_board_multirate requires 0 on the board.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_mr_host';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'SampleTime', '0.001');
add_block('simulink/Signal Attributes/Rate Transition', [mdl '/down'], 'OutPortSampleTime', '0.05');
add_block('simulink/Math Operations/Gain', [mdl '/slow'], 'Gain', '3');
add_block('simulink/Signal Attributes/Rate Transition', [mdl '/up'], 'OutPortSampleTime', '0.001');
add_block('simulink/Math Operations/Add', [mdl '/sum']);
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'down/1'); add_line(mdl, 'down/1', 'slow/1'); add_line(mdl, 'slow/1', 'up/1');
add_line(mdl, 'up/1', 'sum/1'); add_line(mdl, 'sine/1', 'sum/2'); add_line(mdl, 'sum/1', 'out/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '2');
o1_prepare_model(mdl, struct('board', false, 'multitasking', true));
slbuild(mdl);
close_system(mdl, 0);

exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built: %s', exe);
[st, out] = system(['"' exe '" 2>&1']);
fprintf('%s\nexit %d\n', strtrim(out), st);
assert(st == 0, 'main did not finish cleanly');
assert(contains(out, 'multitasking, 1 slower rate(s)'), 'the main did not run the model as multitasking');
tok = regexp(out, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
nover = str2double(tok{2});
assert(str2double(tok{1}) == 2000, 'base steps %s (want 2000)', tok{1});
assert(nover <= 100, 'base overruns %d of 2000 (more than 5 %%)', nover);
if nover > 0
    fprintf('note: %d base overruns on this computer (load average %s)\n', nover, strtrim(evalc('!uptime')));
end
task = regexp(out, 'task 1 \(every (\d+) steps\): runs (\d+), overruns (\d+)', 'tokens', 'once');
assert(~isempty(task) && str2double(task{1}) == 50, 'task 1 missing or wrong counter limit');
assert(str2double(task{2}) == 40 && str2double(task{3}) <= 2, 'task 1 runs %s, overruns %s (want 40, at most 2)', ...
       task{2}, task{3});
disp('HOST MULTIRATE CHECK PASSED');
