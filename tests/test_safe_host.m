% Host test of the safe-stop wiring (no board): a model with PWM (arm input, safe duty), Digital Output (safe level)
% and Digital Input is simulated, then built for the Mac with o1_rt_main.c. Checks that the blocks simulate with the arm
% input, that the build links o1_safe.c once and defines O1_HAS_SAFE, and that the program starts the guardian and
% runs (the drivers themselves are stubs off Linux; the guardian is tested in tests/c/safe_check.c).
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_safe_host';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Pulse Generator', [mdl '/arm'], 'PulseType', 'Sample based', 'Period', '200', ...
          'PulseWidth', '100', 'SampleTime', '0.001');
add_block('simulink/Sources/Constant', [mdl '/duty'], 'Value', '0.6', 'SampleTime', '0.001');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/pwm'], 'System', 'o1.PWM');
set_param([mdl '/pwm'], 'Frequency', '400', 'SafeDuty', '0.4', 'ArmInput', 'on');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/dout'], 'System', 'o1.DigitalOutput');
set_param([mdl '/dout'], 'SafeValue', 'High');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/din'], 'System', 'o1.DigitalInput');
for k = 1:3
    add_block('simulink/Sinks/Out1', sprintf('%s/out%d', mdl, k));
end
add_line(mdl, 'duty/1', 'pwm/1'); add_line(mdl, 'arm/1', 'pwm/2'); add_line(mdl, 'arm/1', 'dout/1');
add_line(mdl, 'pwm/1', 'out1/1'); add_line(mdl, 'dout/1', 'out2/1'); add_line(mdl, 'din/1', 'out3/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '1');

simOut = sim(mdl);   % Normal mode on the computer: blocks do nothing and report status 0
assert(~isempty(simOut), 'simulation failed');

o1_prepare_model(mdl, struct('board', false));
slbuild(mdl);
bi = load(fullfile(work, [mdl '_ert_rtw'], 'buildInfo.mat'));
srcs = bi.buildInfo.getSourceFiles(false, false);
nsafe = sum(strcmp(srcs, 'o1_safe.c'));
defs = bi.buildInfo.getDefines();
close_system(mdl, 0);
fprintf('o1_safe.c in build: %d time(s); O1_HAS_SAFE defined: %d\n', nsafe, any(contains(defs, 'O1_HAS_SAFE')));
assert(nsafe == 1, 'o1_safe.c should be in the build once');
assert(any(contains(defs, 'O1_HAS_SAFE')), 'O1_HAS_SAFE not defined');

exe = fullfile(work, mdl);
assert(isfile(exe), 'executable not built: %s', exe);
[st, out] = system(['"' exe '" 2>&1']);
fprintf('%s\nexit %d\n', strtrim(out), st);
assert(st == 0 && contains(out, 'steps 1000'), 'program did not run 1000 steps');
disp('HOST SAFE-STOP CHECK PASSED');
