% Host test of the one-session workflow for the hardware-in-the-loop example (no board): the O1 model is built with
% external mode (XCP on TCP/IP), started and connected from Simulink, and the computer model runs with sim() in the
% same MATLAB while the connection stays up, started the way a user starts it (SimulationCommand start, not sim()),
% with "Motors on" switched from 0 to 1 and back while it runs. Also checks the motor map's ramp, cap and disarm
% behavior offline.
here = fileparts(mfilename('fullpath'));
addpath(fullfile(here, '..', 'toolbox'), fullfile(here, '..', 'toolbox', 'examples', 'hil_quad'));
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
P = hil_quad_params(); c = hil_quad_columns();

% motor map: ramps at most 2/s, capped at 0.65, drops to the safe pulse at once when the packets stop, stays off when
% they come back until "motors on" goes 0 -> 1, then ramps from zero again
clear hil_quad_motor_map
thr = zeros(4, 0); duty = zeros(4, 0); armv = false(1, 0);
for k = 1:320
    armed = ~(k > 200 && k <= 210);
    request = ~(k == 230);
    [d, a, t] = hil_quad_motor_map(ones(4, 1), armed, request);
    thr(:, k) = t; duty(:, k) = d; armv(k) = a; %#ok<SAGROW>
end
assert(all(abs(diff(thr(1, 1:200))) <= 2 * P.Ts + 1e-12), 'ramp faster than 2/s');
assert(abs(max(thr(:)) - 0.65) < 1e-12, 'cap is not 0.65');
assert(~any(armv(201:210)) && all(thr(:, 210) == 0), 'disarm does not reset the throttle');
assert(~any(armv(211:230)) && all(thr(:, 211:230) == 0, 'all'), 'motors restarted by themselves after the link came back');
assert(armv(231) && abs(thr(1, 231) - 2 * P.Ts) < 1e-12, 'restart after the switch went 0 -> 1 does not ramp from zero');
assert(abs(duty(1, 150) - (1000 + 1000 * 0.65) * 1e-6 * 400) < 1e-12, 'duty is not the 400 Hz pulse');
[~, a] = hil_quad_motor_map(ones(4, 1), true, 0);
assert(~a, 'motors armed without the request');
disp('motor map: ramp, cap, disarm, no restart by itself, restart after 0 -> 1 OK');

hil_quad_make('Board', '127.0.0.1', 'Host', '127.0.0.1', 'Motors', true, 'HostStopTime', '10');
load_system('hil_quad_o1');
o1_prepare_model('hil_quad_o1', struct('board', false, 'extmode', true));
set_param('hil_quad_o1', 'DefaultParameterBehavior', 'Tunable');
slbuild('hil_quad_o1');
exe = fullfile(work, 'hil_quad_o1'); logf = fullfile(work, 'o1.log');
assert(isfile(exe), 'O1 program not built');
load_system('hil_quad_host');
set_param('hil_quad_host', 'SimulationCommand', 'update');
for port = 25000:25002
    probe = udpport('datagram', 'LocalPort', port); clear probe
end
system(sprintf('"%s" > "%s" 2>&1 &', exe, logf));
pause(1.5);
set_param('hil_quad_o1', 'SimulationMode', 'external');
set_param('hil_quad_o1', 'SimulationCommand', 'connect');
set_param('hil_quad_o1', 'SimulationCommand', 'start');
pause(1);
fprintf('O1 model: %s\n', get_param('hil_quad_o1', 'SimulationStatus'));
set_param('hil_quad_host', 'SimulationCommand', 'start');
t0 = tic; switched = [NaN NaN];
while ~strcmp(get_param('hil_quad_host', 'SimulationStatus'), 'stopped') && toc(t0) < 60
    if isnan(switched(1)) && toc(t0) > 4
        set_param('hil_quad_host/Motors on', 'Value', '1'); switched(1) = toc(t0);
    elseif isnan(switched(2)) && toc(t0) > 7
        set_param('hil_quad_host/Motors on', 'Value', '0'); switched(2) = toc(t0);
    end
    pause(0.05);
end
fprintf('O1 model after the computer run: %s\n', get_param('hil_quad_o1', 'SimulationStatus'));
out = evalin('base', 'out');
set_param('hil_quad_o1', 'SimulationCommand', 'stop');
pause(2);
log = fileread(logf);
fprintf('--- O1 program ---\n%s\n', strtrim(log));
assert(~isempty(regexp(log, 'steps \d+, overruns', 'once')), 'O1 program did not end on stop');
L = out.hil_log;
first = find(L(:, c.armed) > 0.5, 1);
assert(~isempty(first) && first < 750, 'controller not armed within 3 s');
drops = sum(L(first:end, c.armed) < 0.5);
delay = round((L(:, c.t) - L(:, c.t_echo)) / P.Ts);
delay = delay(find((1:size(L, 1))' > first & delay <= 2, 1):end);   % after the start-up queue
e = (L(:, c.att) - L(:, c.sp)) * 180 / pi;
tt = L(:, c.t);
fprintf('armed from step %d, drops %d, delay median %g max %g steps, roll error at 4.5-5 s %.2f deg\n', first, ...
        drops, median(delay), max(delay), mean(e(tt >= 4.5 & tt < 5, 1)));
assert(drops <= 0.01 * size(L, 1) && median(delay) <= 2 && abs(mean(e(tt >= 4.5 & tt < 5, 1))) < 1.5, ...
       'loop did not work while external mode was connected');
on = L(:, c.motors) > 0.5;
fprintf('"Motors on" set to 1 and 0 at %.1f and %.1f s wall clock; motors armed from %.2f to %.2f s plant time\n', ...
        switched, tt(find(on, 1)), tt(find(on, 1, 'last')));
assert(any(on) && ~on(end) && all(on(find(on, 1):find(on, 1, 'last'))), 'motors flag did not follow the switch');
close_system('hil_quad_o1', 0); close_system('hil_quad_host', 0);
disp('HOST HIL EXTERNAL MODE CHECK PASSED');
