function test_board_coder(ip, opts)
%TEST_BOARD_CODER  MATLAB functions deployed with o1_codegen on the O1: real-time loop, sensors, UDP, safe stop.
%   test_board_coder                         board at 192.168.7.2 (USB network)
%   test_board_coder(ip)                     other address
%   test_board_coder('', 'Offline', true)    no board: generates the test's two functions for the O1 ('Build',
%                                            'none') and checks their source folders (the test's own code only)
%   Needs the board prepared as in the README: gcc and make, user in group gpio, the udev rule
%   board/61-o1-pwm.rules, the ECAP0 overlay (GPIO12), and UDP from the board to this computer on port 25142 not
%   blocked by this computer's firewall. Session-only registration.
%   1. Periodic: o1_board_coder_fn (IMU, Task Statistics, PWM on GPIO12 at 50 Hz with duty 0.25 and safe duty 0.1,
%      UDP Send to this computer) is built on the board with Period 2 ms and started with runModel. listModels shows
%      it once, as the SSH user with SCHED_FIFO 80, and its safe-stop guardian runs. For 3 s MATLAB receives one
%      datagram per call: call numbers in order with at most 1 % lost on the way, Task Statistics steps = call - 1,
%      no overruns, IMU status 0 with a median |a| of 9.3..10.3 m/s^2 (board at rest) and a die temperature of
%      15..90 degC, PWM status 0. The kernel shows period 20 ms, duty 5 ms, enabled.
%   2. kill -9: the guardian sets the duty cycle to the safe 2 ms and ends; the test then unexports the channel.
%   3. stopModel: started again and stopped with SIGTERM: 'terminated', summary with 0 overruns, and the channel
%      unexported by the PWM object's release in the function's terminate.
%   4. Once: o1_board_coder_once sends 5 datagrams 0.1 s apart and prints a line. Built without Period and run in
%      the foreground with system(o, exe): 5 datagrams arrive and its output has the line and "steps 1".
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
arguments
    ip = ''
    opts.Offline (1,1) logical = false
end
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'));
n = o1_names();
if isempty(ip), ip = n.default_ip; end
old = pwd;
work = tempname; mkdir(work); cd(work);
restore = onCleanup(@() finishWork(old, work));
fn = 'o1_board_coder_fn';
once = 'o1_board_coder_once';
port = 25142;
writeFunction(fullfile(work, [fn '.m']), {
    'function o1_board_coder_fn(host, port) %#codegen'
    '% one datagram per call: [n; steps; overruns; acceleration (3); rate (3); temperature; IMU status; PWM status]'
    'persistent imu stats pwm tx n'
    'if isempty(imu)'
    '    imu = o1.IMU();'
    '    stats = o1.TaskStatistics();'
    '    pwm = o1.PWM(''Pin'', ''GPIO12'', ''Frequency'', 50, ''SafeDuty'', 0.1);'
    '    tx = o1.UDPSend(''RemoteAddress'', host, ''RemotePort'', port);'
    '    n = 0;'
    'end'
    'n = n + 1;'
    '[steps, overruns] = stats();'
    '[acc, rate, temp, imuStatus] = imu();'
    'pwmStatus = pwm(0.25);'
    'tx([n; steps; overruns; acc; rate; temp; double(imuStatus); double(pwmStatus)]);'
    'end'});
writeFunction(fullfile(work, [once '.m']), {
    'function o1_board_coder_once(host, port) %#codegen'
    'tx = o1.UDPSend(''RemoteAddress'', host, ''RemotePort'', port);'
    'for k = 1:5'
    '    tx(k);'
    '    pause(0.1);'
    'end'
    'fprintf(''o1_board_coder_once sent %d datagrams\n'', int32(5));'
    'end'});
o1_register(false, ip);
cleanReg = onCleanup(@() o1_unregister(false));

if opts.Offline
    args = {coder.Constant('192.168.7.1'), coder.Constant(port)};
    src = o1_codegen(fn, args, 'Build', 'none', 'Period', 0.002);
    main = fileread(fullfile(src, 'o1_coder_main.c'));
    assert(contains(main, '#define O1_HAS_SAFE') && contains(main, '#define O1_STEP_NS 2000000') && ...
           ~contains(main, 'O1_STOP_TICKS'), 'o1_coder_main.c of %s:\n%s', fn, main);
    need = {'o1_rt_main.c', 'o1_pwm.c', 'o1_safe.c', 'o1_icm20948.c', 'o1_udp.c', 'o1_taskstats.c', 'Makefile'};
    assert(all(isfile(fullfile(src, need))), 'source folder of %s is missing files', fn);
    src = o1_codegen(once, args, 'Build', 'none');
    assert(contains(fileread(fullfile(src, 'o1_coder_main.c')), '#define O1_STOP_TICKS 1'), 'once: no stop count');
    disp('BOARD CODER TEST FUNCTIONS GENERATED (offline, board not used)');
    return
end

o = o1board(ip);
args = {coder.Constant(o.hostAddress), coder.Constant(port)};
fprintf('%s@%s sends to this computer at %s:%d\n', o.user, o.ip, o.hostAddress, port);
chip = 'C=$(for c in /sys/class/pwm/pwmchip*; do [ $(basename $(readlink -f $c/device)) = 23100000.pwm ] && echo $c; done)';
out = system(o, [chip '; stat -c "%G %a" $C/export; [ -d $C/pwm0 ] && echo exported; true']);
assert(startsWith(strtrim(out), 'gpio 220'), 'udev rule board/61-o1-pwm.rules is not installed on the board');
assert(~contains(out, 'exported'), 'ECAP0 channel 0 is already exported by something else');
pwmView = @() sscanf(system(o, [chip '; cat $C/pwm0/period $C/pwm0/duty_cycle $C/pwm0/enable']), '%f')';
for name = {fn, once}
    if isModelRunning(o, name{1}), stopModel(o, name{1}); end
end
u = udpport('datagram', 'LocalPort', port, 'Timeout', 0.05);

%% 1. periodic program, started with runModel
exe = o1_codegen(fn, args, 'Period', 0.002, 'Board', o);
assert(strcmp(exe, [o.buildFolder '/mlcoder/' fn '/' fn]), 'unexpected program path %s', exe);
receive(u, 0);
pid = runModel(o, fn);
t = listModels(o);
row = t(t.name == fn, :);
disp(row);
assert(height(row) == 1 && row.pid == pid && row.user == o.user && row.policy == "SCHED_FIFO" && ...
       row.priority == 80, 'listModels: not listed once with SCHED_FIFO 80');
assert(isscalar(guardians(o, pid)), 'no safe-stop guardian');
G = receive(u, 3);
v = pwmView();
fprintf('datagrams %d; kernel PWM: period %g ns, duty %g ns, enable %g\n', size(G, 1), v);
assert(size(G, 1) > 1000 && size(G, 2) == 12, 'too few datagrams (%d) or wrong size', size(G, 1));
assert(all(diff(G(:, 1)) > 0) && size(G, 1) >= 0.99 * (G(end, 1) - G(1, 1) + 1), 'calls out of order or lost');
assert(isequal(G(:, 2), G(:, 1) - 1) && all(G(:, 3) == 0), 'Task Statistics: steps ~= n - 1 or overruns');
a = vecnorm(G(:, 4:6), 2, 2);
fprintf('|a| median %.3f m/s^2, |rate| median %.4f rad/s, temperature %.1f degC\n', median(a), ...
        median(vecnorm(G(:, 7:9), 2, 2)), median(G(:, 10)));
assert(all(G(:, 11) == 0) && median(a) > 9.3 && median(a) < 10.3 && median(G(:, 10)) > 15 && ...
       median(G(:, 10)) < 90, 'IMU values wrong');
assert(all(G(:, 12) == 0) && isequal(v, [20e6 5e6 1]), 'PWM wrong');
disp('1. periodic program PASSED');

%% 2. kill -9: the guardian sets the safe duty cycle
system(o, sprintf('kill -KILL %d', pid));
pause(1);
v = pwmView();
left = [guardians(o, pid), guardians(o, 1)];       % an orphaned guardian would belong to init
fprintf('after kill -9: period %g ns, duty %g ns, enable %g; guardians left %d\n', v, numel(left));
assert(isequal(v, [20e6 2e6 1]) && isempty(left), 'guardian did not set the safe duty cycle or did not end');
system(o, [chip '; echo 0 > $C/unexport']);
disp('2. kill -9 PASSED: safe duty 2 ms set by the guardian');

%% 3. stopModel (SIGTERM): terminate releases the PWM channel
runModel(o, fn);
pause(2);
res = stopModel(o, fn);
log = getLog(o, fn);
tok = regexp(log, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
after = system(o, [chip '; [ -d $C/pwm0 ] && echo still exported || echo unexported']);
assert(strcmp(res, 'terminated') && ~isempty(tok) && str2double(tok{2}) == 0, 'stopModel: %s\n%s', res, log);
assert(strcmp(strtrim(after), 'unexported'), 'channel left exported after stop');
fprintf('3. stopModel PASSED: %s steps, 0 overruns, channel unexported\n', tok{1});

%% 4. once, in the foreground
receive(u, 0);
exe = o1_codegen(once, args, 'Board', o);
out = system(o, exe);
G = receive(u, 0);
fprintf('%s', out);
assert(contains(out, 'o1_board_coder_once sent 5 datagrams') && contains(out, 'steps 1,') && isequal(G', 1:5), ...
       'once: output or datagrams wrong (%s)', mat2str(G'));
disp('4. once PASSED');
clear u
disp('BOARD CODER CHECK PASSED');
end

function G = receive(u, seconds)
% datagrams as rows of doubles for `seconds` s, then those still arriving within 0.3 s (at most 1 s more:
% a periodic program never stops sending)
G = zeros(0, 0);
t0 = tic;
last = tic;
while toc(t0) < seconds || (toc(last) < 0.3 && toc(t0) < seconds + 1)
    if u.NumDatagramsAvailable > 0
        d = read(u, u.NumDatagramsAvailable, 'double');
        for j = 1:numel(d)
            G(end + 1, 1:numel(d(j).Data)) = d(j).Data; %#ok<AGROW>
        end
        last = tic;
    else
        pause(0.01);
    end
end
end

function g = guardians(o, ppid)
% pids of safe-stop guardians (comm o1_safe) whose parent is ppid
out = system(o, sprintf(['for d in /proc/[0-9]*; do [ "$(cat $d/comm 2>/dev/null)" = o1_safe ] && ' ...
                         'grep -q "^PPid:[[:space:]]*%d$" $d/status 2>/dev/null && echo ${d#/proc/}; done; true'], ppid));
g = regexp(out, '\d+', 'match');
end

function writeFunction(file, lines)
fid = fopen(file, 'w');
fprintf(fid, '%s\n', lines{:});
fclose(fid);
end

function finishWork(old, work)
cd(old);
rmdir(work, 's');
end
