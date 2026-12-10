function test_board_extmode(ip)
%TEST_BOARD_EXTMODE  External mode (XCP on TCP/IP) with a model running in real time ON the O1, started by Simulink.
%   One SimulationCommand 'start' in external mode builds the model on the board, starts it there through the board's
%   execution tool (SSH) and connects. While it runs, a gain is tuned; then 'stop' ends the program. Checks:
%     - the program runs on the board with SCHED_FIFO (needs passwordless sudo for setcap, true on the tested board),
%     - every uploaded sample equals g*sin(2*pi*5*t) at its own time stamp, g = 2 before and 3 after the tuning,
%       on a 1 ms grid without gaps,
%     - the program's own summary (<executable>.log on the board): no overruns.
%   Session-only registration.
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

mdl = 'o1_board_extmode';
pat = sprintf('''[%s]%s''', mdl(1), mdl(2:end));   % pgrep/pkill pattern that does not match its own command line
system(sprintf('%s "pkill -f %s"', ssh, pat));       % an older copy would hold the XCP port

new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Sine Wave', [mdl '/sine'], 'Frequency', '2*pi*5', 'SampleTime', '0.001');
add_block('simulink/Math Operations/Gain', [mdl '/gain'], 'Gain', '2');
add_block('simulink/Sinks/Scope', [mdl '/scope']);
add_block('simulink/Sinks/Out1', [mdl '/out']);
add_block('simulink/Sinks/To Workspace', [mdl '/log'], 'VariableName', 'o1_xm_y', 'SaveFormat', 'Structure With Time', ...
          'MaxDataPoints', 'inf', 'SampleTime', '-1');
add_line(mdl, 'sine/1', 'gain/1'); add_line(mdl, 'gain/1', 'out/1'); add_line(mdl, 'gain/1', 'scope/1');
add_line(mdl, 'gain/1', 'log/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf');
set_param(mdl, 'DefaultParameterBehavior', 'Tunable', 'ReturnWorkspaceOutputs', 'off', 'ExtMode', 'on');
cs = getActiveConfigSet(mdl);
for i = 0:8
    try
        if strcmp(Simulink.ExtMode.Transports.getExtModeTransport(cs, i), 'XCP on TCP/IP')
            set_param(mdl, 'ExtModeTransport', i);
        end
    catch
    end
end
o1_prepare_model(mdl);
set_param(mdl, 'HardwareConnection', ['TargetConnection-' n.connection]);
set_param(mdl, 'SimulationMode', 'external');
evalin('base', 'clear o1_xm_y');

t0 = tic;
set_param(mdl, 'SimulationCommand', 'start');           % build on the board, start there, connect, run
fprintf('build + start + connect: %.1f s, status %s\n', toc(t0), get_param(mdl, 'SimulationStatus'));
assert(strcmp(get_param(mdl, 'SimulationStatus'), 'external'), 'Simulink is not connected to the board');
[~, ps] = system(sprintf('%s "pgrep -f %s"', ssh, pat));
pid = strtrim(ps);
assert(~isempty(pid), 'no program running on the board');
[~, sched] = system(sprintf('%s "chrt -p %s; ps -o user= -p %s"', ssh, pid, pid));
% /proc/<pid>/exe is closed to others once the program holds capabilities (non-dumpable): use its command line
[~, exe] = system(sprintf('%s "readlink -f \\$(ps -o args= -p %s | cut -d'' '' -f1)"', ssh, pid));
exe = strtrim(exe);
fprintf('on the board (pid %s):\n%s', pid, sched);
pause(3);
tuned = false;
try
    set_param([mdl '/gain'], 'Gain', '3');
    set_param(mdl, 'SimulationCommand', 'update');
    tuned = true;
catch e
    fprintf('TUNE FAILED: %s\n', e.message);
end
pause(2);
set_param(mdl, 'SimulationCommand', 'stop');
pause(2);
fprintf('after stop: status %s\n', get_param(mdl, 'SimulationStatus'));
[~, ps] = system(sprintf('%s "pgrep -f %s"', ssh, pat));
stillRunning = ~isempty(strtrim(ps));

% every uploaded sample must equal g*sin(2*pi*5*t) at its own time stamp, on a 1 ms grid
dataOK = false;
if evalin('base', 'exist(''o1_xm_y'', ''var'')')
    y = evalin('base', 'o1_xm_y');
    t = double(y.time(:)); v = double(y.signals.values(:));
    s = sin(2 * pi * 5 * t);
    g = round(v ./ s); g(abs(s) < 0.2) = NaN;
    gains = unique(g(~isnan(g)))';
    resid = max(abs(v - fillmissing(g, 'previous', 'EndValues', 'nearest') .* s));
    gaps = sum(abs(diff(t) - 0.001) > 1e-9);
    fprintf('uploaded samples: %d, time %.3f..%.3f s, gaps in the 1 ms grid: %d, gains seen: %s, max residual %.2e\n', ...
            numel(t), t(1), t(end), gaps, mat2str(gains), resid);
    dataOK = numel(t) > 2000 && gaps == 0 && isequal(gains, [2 3]) && resid < 1e-9;
else
    disp('no uploaded data in the workspace (o1_xm_y missing)');
end
close_system(mdl, 0);

% the program's own summary, written next to its executable
[~, run] = system(sprintf('%s "cat %s.log"', ssh, exe));
fprintf('--- program summary on the board ---\n%s\n', strtrim(run));
tok = regexp(run, 'steps (\d+), overruns (\d+)', 'tokens', 'once');

assert(contains(sched, 'SCHED_FIFO'), 'program did not get real-time priority');
assert(tuned, 'gain could not be tuned while running');
assert(~stillRunning, 'stop did not end the program on the board');
assert(dataOK, 'uploaded data missing or wrong (see the line above)');
assert(~isempty(tok), 'no summary from the program');
assert(str2double(tok{2}) == 0, 'overruns on the board: %s', tok{2});
disp('BOARD EXTERNAL MODE CHECK PASSED');
end
