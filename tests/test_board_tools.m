function test_board_tools(ip, opts)
%TEST_BOARD_TOOLS  o1board, run on boot and o1_check_board on the O1.
%   test_board_tools                       board at 192.168.7.2 (USB network)
%   test_board_tools(ip)                   other address
%   test_board_tools(..., 'Reboot', true)  also reboots the board: the run-on-boot model must start at boot
%   Needs the board prepared as in the README (passwordless sudo, group gpio). Session-only registration.
%   1. o1board: hostAddress, system (exit status, sudo form), 1 MB of random bytes there and back, deleteFile.
%   2. o1_check_board: every check the other board tests rely on passes.
%   3. A 1 ms model without external mode (2 Hz square wave on GPIO17 through Digital Output, so that the program
%      has a safe-stop guardian) is built with slbuild and started with runModel. listModels shows it once, as the
%      SSH user with SCHED_FIFO 80, not its guardian; getLog shows it running; stopModel ends it with SIGTERM and
%      the log has the summary with 0 overruns. Then the SIGKILL path: started again, frozen with SIGSTOP,
%      stopModel with a 1 s timeout must kill it, and its guardian must end by itself.
%   4. addRunOnBoot with Restart=on-failure, started now: getRunOnBoot shows it enabled and active, listModels
%      shows the unit and SCHED_FIFO 80 (AmbientCapabilities), kill -9 makes systemd start it again, stopModel stops
%      it through systemctl and the journal has the program's summary. With 'Reboot': after the reboot it runs,
%      started after the boot. removeRunOnBoot: gone and not running.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
arguments
    ip = ''
    opts.Reboot (1,1) logical = false
end
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if isempty(ip), ip = n.default_ip; end
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
mdl = 'o1_board_tools';
unit = "o1-model-" + mdl + ".service";

%% 1. link, commands, files
o = o1board(ip);
fprintf('%s@%s sees this computer as %s\n', o.user, o.ip, o.hostAddress);
assert(~isempty(o.hostAddress), 'no hostAddress');
[out, st] = system(o, 'echo "$HOME"; exit 5');
assert(st == 5 && strcmp(strtrim(out), ['/home/' o.user]), 'system: %d %s', st, out);
assert(strcmp(strtrim(system(o, 'id -un', 'sudo')), 'root'), 'system with sudo');
bytes = uint8(randi([0 255], 1, 1e6));
fid = fopen('blob.bin', 'w'); fwrite(fid, bytes); fclose(fid);
putFile(o, 'blob.bin', '/tmp/');
getFile(o, '/tmp/blob.bin', 'back.bin');
fid = fopen('back.bin'); got = fread(fid, Inf, '*uint8')'; fclose(fid);
assert(isequal(got, bytes), 'file changed on the way');
assert(deleteFile(o, '/tmp/blob.bin') == 1, 'deleteFile');
disp('o1board: system, sudo, putFile/getFile (1 MB), deleteFile PASSED');

%% 2. board check
r = o1_check_board(o);
need = {'ssh', 'kernel_rt', 'tool_gcc', 'tool_gxx', 'tool_make', 'cmake', 'libgpiod', 'imu', 'pwm_ecap0', ...
        'pwm_epwm1', 'udev_pwm', 'tidl_rt', 'tidl_c7x', 'rt_rights', 'sudo', 'groups', 'disk'};
failed = need(~ismember(need, {r([r.pass]).id}));
assert(isempty(failed), 'checks the board tests rely on failed: %s', strjoin(failed, ', '));

%% 3. runModel, listModels, getLog, stopModel
if isModelRunning(o, mdl), stopModel(o, mdl); end
removeRunOnBoot(o, mdl);
o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));
o1_connect(ip);
cleanConn = onCleanup(@() target.connection.close(n.board));
coder.make.configureToolchainForRemoteBuild(n.toolchain, o.buildFolder);
new_system(mdl); load_system(mdl);
add_block('simulink/Sources/Pulse Generator', [mdl '/square'], 'PulseType', 'Sample based', 'Period', '500', ...
          'PulseWidth', '250', 'SampleTime', '0.001');
add_block('simulink/User-Defined Functions/MATLAB System', [mdl '/out17'], 'System', 'o1.DigitalOutput');
set_param([mdl '/out17'], 'Line', 'GPIO17');
add_line(mdl, 'square/1', 'out17/1');
set_param(mdl, 'SolverType', 'Fixed-step', 'Solver', 'FixedStepDiscrete', 'FixedStep', '0.001', 'StopTime', 'inf');
o1_prepare_model(mdl);                        % no external mode: the program runs on its own
slbuild(mdl);
close_system(mdl, 0);

pid = runModel(o, mdl);
t = listModels(o);
row = t(t.name == mdl, :);
disp(row);
assert(height(row) == 1 && row.pid == pid && row.user == o.user && row.policy == "SCHED_FIFO" && ...
       row.priority == 80, 'listModels: not listed once with SCHED_FIFO 80');
guard = guardians(o, pid);
assert(~isempty(guard) && ~any(t.pid == str2double(guard{1})), 'guardian missing or listed');
pause(2);
log = getLog(o, mdl);
assert(contains(log, 'running ' + string(mdl)), 'getLog: %s', log);
res = stopModel(o, mdl);
log = getLog(o, mdl);
tok = regexp(log, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
assert(strcmp(res, 'terminated') && ~isempty(tok) && str2double(tok{2}) == 0 && ~isModelRunning(o, mdl), ...
       'stopModel (SIGTERM): %s\n%s', res, log);
fprintf('runModel/listModels/getLog/stopModel PASSED: %s steps, guardian %s not listed\n', tok{1}, guard{1});

pid = runModel(o, mdl);
system(o, sprintf('kill -STOP %d', pid));
res = stopModel(o, mdl, 'Timeout', 1);
pause(2);
assert(strcmp(res, 'killed') && isempty(guardians(o, pid)) && isempty(guardians(o, 1)), ...
       'stopModel (SIGKILL): %s, guardian left', res);
disp('stopModel SIGKILL path PASSED: frozen program killed after 1 s, its guardian ended by itself');

%% 4. run on boot
addRunOnBoot(o, mdl, 'Restart', 'on-failure', 'StartNow', true);
pause(3);
u = getRunOnBoot(o);
u = u(u.model == mdl, :);
disp(u);
assert(height(u) == 1 && u.enabled == "enabled" && u.active == "active", 'getRunOnBoot');
t = listModels(o);
row = t(t.name == mdl, :);
assert(height(row) == 1 && row.service == unit && row.policy == "SCHED_FIFO" && row.priority == 80, ...
       'run-on-boot program: not listed with its unit and SCHED_FIFO 80');
system(o, sprintf('kill -KILL %d', row.pid));
pause(5);
t = listModels(o);
row2 = t(t.name == mdl, :);
assert(height(row2) == 1 && row2.pid ~= row.pid, 'Restart=on-failure did not start it again');
stopModel(o, mdl);
pause(1);
j = system(o, sprintf('journalctl -u %s -n 50 --no-pager', unit), 'sudo');
assert(~isModelRunning(o, mdl) && contains(j, 'steps '), 'systemctl stop or journal copy: %s', j);
disp('run on boot PASSED: enabled, active, SCHED_FIFO 80, restarted after kill -9, stopped, summary in journal');

if opts.Reboot
    reboot(o, 'Confirm', true);              % the unit is enabled, so the model starts at boot
    o = o1board(ip);
    pause(10);
    t = listModels(o);
    row = t(t.name == mdl, :);
    v = sscanf(system(o, 'echo $(date +%s) $(cut -d" " -f1 /proc/uptime)'), '%f');   % board clock, uptime
    boot = datetime(v(1) - v(2), 'ConvertFrom', 'posixtime', 'TimeZone', 'local');
    assert(height(row) == 1 && row.service == unit && row.started >= boot - seconds(5), ...
           'model did not start at boot');
    fprintf('after the reboot %s runs (pid %d, started %s)\n', mdl, row.pid, char(row.started));
end

removeRunOnBoot(o, mdl);
u = getRunOnBoot(o);
assert(~any(u.model == mdl) && ~isModelRunning(o, mdl), 'removeRunOnBoot');
clear cleanConn cleanReg restore
disp('BOARD TOOLS CHECK PASSED');
end

function g = guardians(o, ppid)
% pids of safe-stop guardians (comm o1_safe) whose parent is ppid
out = system(o, sprintf(['for d in /proc/[0-9]*; do [ "$(cat $d/comm 2>/dev/null)" = o1_safe ] && ' ...
                         'grep -q "^PPid:[[:space:]]*%d$" $d/status 2>/dev/null && echo ${d#/proc/}; done; true'], ppid));
g = regexp(out, '\d+', 'match');
end
