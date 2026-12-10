% Host test of the hardware-in-the-loop example (no board): both sides on this computer over 127.0.0.1.
% The O1 model (controller + motor map + PWM/IMU blocks, which are stubs off the board) is built with o1_rt_main.c and run
% as a program; the computer model (plant, Instrument Control UDP blocks) runs in Simulink, one step per packet.
% Checks: the loop closes (armed after the first packets, never drops out), round-trip delay of 1-2 steps,
% the attitude follows the set point, the result agrees with the same loop simulated without UDP (one-step delay),
% and the motors-armed flag follows the computer's "Motors on" switch.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'), fullfile(here, '..', 'toolbox', 'examples', 'hil_quad'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
P = hil_quad_params(); c = hil_quad_columns();

hil_quad_make('Board', '127.0.0.1', 'Host', '127.0.0.1', 'Motors', true, 'StopTime', '60', 'HostStopTime', '20');
load_system('hil_quad_o1');
sim('hil_quad_o1', 'StopTime', '0.1');          % plain simulation works (blocks are idle there)
o1_prepare_model('hil_quad_o1', struct('board', false));
slbuild('hil_quad_o1');
close_system('hil_quad_o1', 0);
exe = fullfile(work, 'hil_quad_o1');
assert(isfile(exe), 'O1 program not built');

load_system('hil_quad_host');
set_param('hil_quad_host/Motors on', 'Value', '1');
set_param('hil_quad_host', 'SimulationCommand', 'update');      % compile before the O1 program starts
for port = 25000:25002                          % a program left from an earlier run would hold these ports
    probe = udpport('datagram', 'LocalPort', port); clear probe
end
logf = fullfile(work, 'o1.log');
system(sprintf('"%s" > "%s" 2>&1 & echo $! > "%s"', exe, logf, fullfile(work, 'pid')));
cleanup_exe = onCleanup(@() system(sprintf('kill %s 2>/dev/null', strtrim(fileread(fullfile(work, 'pid'))))));
t0 = tic;
out = sim('hil_quad_host');
wall = toc(t0);
clear cleanup_exe
pause(0.3);
fprintf('%s\n', strtrim(fileread(logf)));
L = out.hil_log;
fprintf('computer side: %d steps in %.1f s wall clock (simulated %.1f s)\n', size(L, 1), wall, L(end, c.t));

% The O1 sends from the moment it starts; packets that queue while Simulink initializes are worked through first
% (one plant step each), so the loop closes after that backlog.
first = find(L(:, c.armed) > 0.5, 1);
assert(~isempty(first) && first < 750, 'controller not armed within 3 s');
drops = sum(L(first:end, c.armed) < 0.5);
fprintf('armed from step %d, steps without arm afterwards: %d\n', first, drops);
assert(drops <= 0.01 * size(L, 1), 'watchdog dropped the controller too often');
assert(isequal(L(first:end, c.motors) > 0.5, L(first:end, c.armed) > 0.5), 'motors flag does not follow armed');
delay = round((L(:, c.t) - L(:, c.t_echo)) / P.Ts);
settled = find((1:size(L, 1))' > first & delay <= 2, 1);          % after the start-up queue is worked through
delay = delay(settled:end);
fprintf('round-trip delay in steps from %.2f s: median %g, 99th pct %g, max %g\n', L(settled, c.t), median(delay), ...
        prctile(delay, 99), max(delay));
assert(median(delay) <= 2, 'round trip longer than two steps');

% the same loop without UDP: controller output used one step later
clear hil_quad_plant
N = size(L, 1); R = zeros(N, 3); u = zeros(4, 1);
for n = 1:N
    [pkt, att] = hil_quad_plant(u, (n - 1) * P.Ts);
    R(n, :) = att';
    u = hil_quad_controller([pkt; 1], 0.001);
end
deg = 180 / pi;
d = (L(:, c.att) - R) * deg;
fprintf('HIL minus simulation without UDP: RMS %.3f / %.3f / %.3f deg (roll/pitch/yaw), max |.| %.3f deg\n', ...
        sqrt(mean(d.^2)), max(abs(d(:))));
tt = L(:, c.t);
seg = @(a, b) tt >= a & tt < b;
e = (L(:, c.att) - L(:, c.sp)) * deg;
% commands of armed steps only: a step the watchdog dropped (counted above) outputs zero by design
ua = L(L(:, c.armed) > 0.5 & (1:size(L, 1))' >= first, c.u);
fprintf('largest motor command %.2f, smallest while armed %.2f\n', max(ua(:)), min(ua(:)));
assert(max(ua(:)) < 0.99 && min(ua(:)) > 0.01, 'motor commands saturate');
fprintf('tracking error at the end of each hold: roll %.2f, %.2f; pitch %.2f, %.2f; yaw %.2f deg\n', ...
        mean(e(seg(4.5, 5), 1)), mean(e(seg(6.5, 7), 1)), mean(e(seg(10.5, 11), 2)), mean(e(seg(12.5, 13), 2)), ...
        mean(e(seg(19, 20), 3)));
assert(all(abs([mean(e(seg(4.5, 5), 1)), mean(e(seg(6.5, 7), 1)), mean(e(seg(10.5, 11), 2)), ...
                mean(e(seg(12.5, 13), 2)), mean(e(seg(19, 20), 3))]) < 1.5), 'attitude does not follow the set point');
assert(max(sqrt(mean(d.^2))) < 1.0, 'HIL differs from the simulation without UDP');
out = fullfile(tempdir, 'hil_host_run.mat');
save(out, 'L', 'R', 'c');
fprintf('log saved to %s\n', out);
disp('HOST HIL CHECK PASSED');
