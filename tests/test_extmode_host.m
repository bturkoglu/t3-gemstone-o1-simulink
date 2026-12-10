% Host test of XCP external mode through src/o1_rt_main.c (no board): build for the Mac with external mode on,
% start the program, connect Simulink to it over TCP (localhost:17725), start, tune a gain while it runs, stop.
% Checks that the main waits for Simulink, runs while connected and exits cleanly when Simulink stops it.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

mdl = 'o1_extmode_host';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf');
set_param(mdl, 'SystemTargetFile', 'ert.tlc', 'ExtMode', 'on', 'DefaultParameterBehavior', 'Tunable');
cs = getActiveConfigSet(mdl);
for i = 0:8
    try
        if strcmp(Simulink.ExtMode.Transports.getExtModeTransport(cs, i), 'XCP on TCP/IP')
            set_param(mdl, 'ExtModeTransport', i);
        end
    catch
    end
end
assert(strcmp(Simulink.ExtMode.Transports.getExtModeTransport(cs, get_param(mdl, 'ExtModeTransport')), ...
              'XCP on TCP/IP'), 'XCP on TCP/IP transport not selected');
o1_prepare_model(mdl, struct('board', false));
slbuild(mdl);

exe = fullfile(work, mdl); logf = fullfile(work, 'run.log');
assert(isfile(exe), 'executable not built');
system(sprintf('"%s" > "%s" 2>&1 &', exe, logf));
pause(1.5);
set_param(mdl, 'SimulationMode', 'external');
set_param(mdl, 'SimulationCommand', 'connect');
pause(1);
fprintf('after connect: status %s\n', get_param(mdl, 'SimulationStatus'));
set_param(mdl, 'SimulationCommand', 'start');
pause(2);
fprintf('after start: status %s\n', get_param(mdl, 'SimulationStatus'));
set_param([mdl '/gain'], 'Gain', '3');               % tune while running
set_param(mdl, 'SimulationCommand', 'update');
pause(1);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
fprintf('after stop: status %s\n', get_param(mdl, 'SimulationStatus'));
log = fileread(logf);
fprintf('--- program output ---\n%s\n', strtrim(log));
tok = regexp(log, 'steps (\d+), overruns', 'tokens', 'once');
assert(~isempty(tok), 'program did not finish (no summary line)');
assert(str2double(tok{1}) > 1500, 'too few steps while connected: %s', tok{1});
close_system(mdl, 0);
disp('HOST EXTERNAL MODE CHECK PASSED');
