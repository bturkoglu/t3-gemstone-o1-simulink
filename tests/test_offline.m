% Offline checks of the O1 target definition (no board needed). Session-only registration; removed at the end.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));

objs = o1_target_definition();
assert(objs.board.IsValid && objs.toolchain.IsValid, 'definition objects not valid');
o1_register(false);
tc = target.get('Toolchain', 'Name', n.toolchain);
b = target.get('Board', 'Name', n.board);
assert(~isempty(tc) && ~isempty(b), 'objects not registered');
fprintf('registered: board "%s", toolchain "%s"; toolchain runs on: %s\n', b.Name, tc.Name, class(tc.RunsOn));

% a small model: 100 Hz sine -> gain -> outport, fixed step 1 ms
mdl = 'o1_offline_smoke';
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', ...
          'SystemTargetFile', 'ert.tlc', 'GenerateMakefile', 'on');

% select the O1: first as "Hardware board", otherwise as device vendor->type
how = '';
try
    set_param(mdl, 'HardwareBoard', n.board); how = 'HardwareBoard';
catch e1
    fprintf('HardwareBoard not accepted: %s\n', e1.message);
    try
        set_param(mdl, 'ProdHWDeviceType', ['Texas Instruments->' objs.processor.Name]); how = 'ProdHWDeviceType';
    catch e2
        fprintf('ProdHWDeviceType not accepted: %s\n', e2.message);
    end
end
fprintf('hardware selected via: %s | HardwareBoard=%s | ProdHWDeviceType=%s\n', how, ...
        get_param(mdl, 'HardwareBoard'), get_param(mdl, 'ProdHWDeviceType'));
try
    set_param(mdl, 'Toolchain', n.toolchain);
    fprintf('toolchain set: %s\n', get_param(mdl, 'Toolchain'));
catch e
    fprintf('toolchain not accepted: %s\n', e.message);
end
fprintf('int bits %d, long bits %d, pointer bits %d\n', get_param(mdl, 'ProdBitPerInt'), ...
        get_param(mdl, 'ProdBitPerLong'), get_param(mdl, 'ProdBitPerPointer'));

b = target.get('Board', 'Name', n.board);
fprintf('execution tool: %s (%s); communication: %s; protocol stack: %s\n', b.Tools.ExecutionTools(1).Name, ...
        class(b.Tools.ExecutionTools(1)), b.CommunicationInterfaces(1).Name, b.CommunicationProtocolStacks(1).Name);
c = target.get('TargetConnection', 'Name', n.connection);
assert(~isempty(c), 'target connection not registered');
fprintf('target connection: %s -> %s:%s\n', c.Name, c.CommunicationChannel.IPAddress, c.CommunicationChannel.Port);

% external mode over XCP on TCP/IP with the registered connection
set_param(mdl, 'ExtMode', 'on');
tr = get_param(mdl, 'ExtModeTransport');
fprintf('external mode transport index %d; options: ', tr);
try
    opts = Simulink.ExtMode.Transports.getExtModeTransport(getActiveConfigSet(mdl), tr);
    fprintf('%s\n', opts);
catch e
    fprintf('(could not list: %s)\n', e.message);
end
set_param(mdl, 'HardwareConnection', ['TargetConnection-' n.connection]);
fprintf('HardwareConnection = %s\n', get_param(mdl, 'HardwareConnection'));
set_param(mdl, 'ExtMode', 'off');

assert(strcmp(how, 'HardwareBoard'), 'O1 not selectable as Hardware board');
assert(strcmp(get_param(mdl, 'Toolchain'), n.toolchain), 'toolchain not selected');
assert(get_param(mdl, 'ProdBitPerPointer') == 64 && get_param(mdl, 'ProdBitPerLong') == 64, 'not an LP64 target');

% With the remote toolchain, even code generation checks for the SSH connection first (seen in R2026b):
% without a board, the build must stop with the "requires an active SSH connection" message.
for gco = {'on', 'off'}
    set_param(mdl, 'GenCodeOnly', gco{1});
    try
        slbuild(mdl);
        error('UNEXPECTED: build (GenCodeOnly=%s) without a board connection did not stop', gco{1});
    catch e
        msg = strtrim(regexprep(e.message, '\s+', ' '));
        assert(contains(msg, 'requires an active SSH connection'), 'unexpected error: %s', msg);
        fprintf('GenCodeOnly=%s without board stops as expected: %s\n', gco{1}, msg);
    end
end
close_system(mdl, 0);
o1_unregister(false);
assert(isempty(target.get('Toolchain', 'Name', n.toolchain)), 'toolchain still registered');
disp('OFFLINE CHECKS DONE');
