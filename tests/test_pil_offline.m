% Offline checks of PIL and execution-time profiling in the O1 target definition (no board needed): the objects are
% valid, register and unregister cleanly, MATLAB's PIL check accepts the board with the PIL connection and picks the package's
% timer, protocol, main arguments and execution tool, the PIL port differs from the XCP port, and without a board a
% PIL simulation and Build, Deploy & Start of the Run on Custom Hardware app stop at the SSH check. Session-only
% registration; removed at the end.
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

% 1. definition objects
objs = o1_target_definition();
for f = {'board', 'processor', 'toolchain', 'connection', 'pil_connection', 'timer', 'pil_protocol'}
    assert(objs.(f{1}).IsValid, '%s not valid', f{1});
end
assert(~strcmp(objs.connection.CommunicationChannel.Port, objs.pil_connection.CommunicationChannel.Port), ...
       'PIL and XCP ports are the same');
assert(strcmp(objs.pil_connection.CommunicationChannel.Port, n.pil_port), 'PIL port is not o1_names().pil_port');
assert(strcmp(objs.connection.CommunicationChannel.Port, '17725'), 'XCP port changed');
tfun = objs.timer.APIImplementation.API.Functions;
tsrc = objs.timer.APIImplementation.BuildDependencies.SourceFiles;
assert(objs.timer.Frequency == 1e9 && strcmp(tfun.Name, 'o1_timer_ns') && strcmp(tfun.ReturnType, 'uint64'), ...
       'unexpected timer');
assert(isfile(tsrc{1}), 'timer source missing: %s', tsrc{1});
fprintf('objects valid; XCP port %s, PIL port %s, timer %s (%s %s(), %g Hz, %s)\n', ...
        objs.connection.CommunicationChannel.Port, objs.pil_connection.CommunicationChannel.Port, objs.timer.Name, ...
        tfun.ReturnType, tfun.Name, objs.timer.Frequency, tsrc{1});
h = o1_target_definition('host', struct('pilPort', 17761));
assert(h.board.IsValid && h.pil_connection.IsValid && isempty(h.toolchain), 'host test variant not valid');
assert(strcmp(h.pil_connection.CommunicationChannel.Port, '17761'), 'host PIL port option ignored');

% 2. register: the board's associations (processor, timer, protocols, tools) and both connections are there
o1_register(false, '10.1.2.3');
b = target.get('Board', 'Name', n.board);
assert(~isempty(b), 'board not registered');
c = target.get('TargetConnection', 'Name', n.connection);
p = target.get('TargetConnection', 'Name', n.pil_connection);
assert(~isempty(c) && ~isempty(p), 'connections not registered');
assert(strcmp(c.CommunicationChannel.IPAddress, '10.1.2.3') && strcmp(p.CommunicationChannel.IPAddress, '10.1.2.3'), ...
       'o1_register(p, ip) did not set the address of both connections');
assert(~isempty(target.get('Timer', 'Name', objs.timer.Name)), 'timer not registered');
assert(~isempty(target.get('PILProtocol', 'Name', objs.pil_protocol.Name)), 'PIL protocol not registered');
stacks = arrayfun(@class, b.CommunicationProtocolStacks, 'UniformOutput', false);
fprintf('registered: board "%s"; protocol stacks: %s; connections: %s -> %s:%s, %s -> %s:%s\n', b.Name, ...
        strjoin(stacks, ', '), c.Name, c.CommunicationChannel.IPAddress, c.CommunicationChannel.Port, ...
        p.Name, p.CommunicationChannel.IPAddress, p.CommunicationChannel.Port);

% 3. MATLAB's PIL connectivity check on the registered objects
ib = target.internal.get('Board', n.board);
ic = target.internal.get('TargetConnection', n.pil_connection);
assert(coder.connectivity.targetframework.ConnectivityValidation.isValid(ib, ic), 'PIL connectivity check failed');
v = coder.connectivity.targetframework.ConnectivityValidation.validate(ib, ic);
assert(v.Passed && isempty(v.FailureMessages), 'PIL validation did not pass');
assert(strcmp(v.Timer.Name, objs.timer.Name), 'PIL picks timer %s', v.Timer.Name);
assert(strcmp(v.PILProtocol.Name, objs.pil_protocol.Name), 'PIL picks protocol %s', v.PILProtocol.Name);
assert(isequal(cellstr(v.MainFunction.Arguments), ...
               {'-blocking', '1', '-port', '$(CONNECTION.CommunicationChannel.Port)'}), ...
       'unexpected PIL main arguments');
fprintf(['PIL check passed: execution tool "%s", interface "%s", protocol "%s" (buffers %d/%d, ' ...
         'open timeout %g s), timer "%s"\n'], ...
        v.ExecutionTool.Name, v.CommunicationInterface.Name, v.PILProtocol.Name, v.PILProtocol.SendBufferSize, ...
        v.PILProtocol.ReceiveBufferSize, v.PILProtocol.OpenTimeout, v.Timer.Name);
cmd = v.ExecutionTool.StartCommand;
script = char(cmd.Arguments(2));
assert(contains(script, '-blocking 1 -port $(CONNECTION.CommunicationChannel.Port)') && ...
       contains(script, '*/pil/*') && contains(script, 'setcap'), 'unexpected start command');
fprintf('start command: %s %s\n', cmd.String, strjoin(cellstr(cmd.Arguments), ' | '));

% 4. a model set up for PIL on the O1: board, toolchain, PIL connection, profiling
mdl = 'o1_pil_offline';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', '0.1');
o1_prepare_model(mdl, struct('pil', true, 'profile', true));
assert(strcmp(get_param(mdl, 'HardwareBoard'), n.board), 'board not selected');
assert(strcmp(get_param(mdl, 'HardwareConnection'), ['TargetConnection-' n.pil_connection]), ...
       'PIL connection not selected');
assert(strcmp(get_param(mdl, 'ExtMode'), 'off') && strcmp(get_param(mdl, 'CodeExecutionProfiling'), 'on'), ...
       'PIL settings not applied');
fprintf('model: HardwareConnection %s, CodeExecutionProfiling %s, GenerateSampleERTMain %s\n', ...
        get_param(mdl, 'HardwareConnection'), get_param(mdl, 'CodeExecutionProfiling'), ...
        get_param(mdl, 'GenerateSampleERTMain'));
try
    sim(mdl, 'SimulationMode', 'processor-in-the-loop (pil)');
    error('UNEXPECTED: PIL simulation without a board connection did not stop');
catch e
    msg = strtrim(regexprep(e.message, '\s+', ' '));
    assert(contains(msg, 'requires an active SSH connection'), 'unexpected error: %s', msg);
    fprintf('PIL without board stops as expected: %s\n', msg);
end
% 5. Run on Custom Hardware app (its handler class is internal to MATLAB R2026b): without the SSH link, the app gets
%    a placeholder launcher and Build, Deploy & Start stops at the SSH check
L = coder.oneclick.TargetLaunchersManager.getLauncher(mdl, 'DefaultTarget');
hd = coder.internal.toolstripHW.DefaultHardwareBoardHandler('DefaultTarget', get_param(mdl, 'Handle'));
try
    hd.standaloneDeployToTarget(true);
    error('UNEXPECTED: Build, Deploy & Start without a board connection did not stop');
catch e
    msg = strtrim(regexprep(e.message, '\s+', ' '));
    assert(contains(msg, 'requires an active SSH connection'), 'unexpected error: %s', msg);
    fprintf('app without board: launcher %s, status %s; Build, Deploy & Start stops: %s\n', class(L), ...
            char(L.getApplicationStatus()), msg);
end
close_system(mdl, 0);

% 6. unregister removes everything, including the timer and the PIL connection
o1_unregister(false);
assert(isempty(target.get('Board', 'Name', n.board)), 'board still registered');
assert(isempty(target.get('TargetConnection', 'Name', n.connection)), 'XCP connection still registered');
assert(isempty(target.get('TargetConnection', 'Name', n.pil_connection)), 'PIL connection still registered');
assert(isempty(target.get('Timer', 'Name', objs.timer.Name)), 'timer still registered');
assert(isempty(target.get('PILProtocol', 'Name', objs.pil_protocol.Name)), 'PIL protocol still registered');
assert(isempty(target.get('Toolchain', 'Name', n.toolchain)), 'toolchain still registered');
disp('PIL OFFLINE CHECKS PASSED');
