function hil_quad_plot(L)
%HIL_QUAD_PLOT  Plot a hardware-in-the-loop run: attitude and set point, motor commands, round-trip delay and,
%   when the O1 read its IMU, the measured acceleration and rate. L = the hil_log array (see hil_quad_columns).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
c = hil_quad_columns();
P = hil_quad_params();
t = L(:, c.t);
first = find(L(:, c.armed) > 0.5, 1);
if isempty(first), first = 1; end
imu = any(L(:, c.imu_status) == 0 & any(L(:, c.acc) ~= 0, 2));   % runs without motors log zeros
figure('Name', 'hil_quad', 'Color', 'w');
tl = tiledlayout(2 + imu, 2, 'TileSpacing', 'compact');
names = {'roll', 'pitch', 'yaw'};
for k = 1:3
    nexttile;
    plot(t, L(:, c.sp(k)) * 180 / pi, 'k--', t, L(:, c.att(k)) * 180 / pi, 'b');
    ylabel([names{k} ' (deg)']); grid on;
    if k == 1, legend('set point', 'plant', 'Location', 'best'); end
end
nexttile;
hm = plot(t, L(:, c.u)); hold on;
ha = area(t, 0.05 * L(:, c.motors), 'FaceColor', [0.85 0.3 0.3], 'EdgeColor', 'none', 'FaceAlpha', 0.4);
ylabel('motor command (0..1)'); grid on;
legend([hm(:); ha], {'M1', 'M2', 'M3', 'M4', 'motors on'}, 'Location', 'best');
if imu
    ok = L(:, c.imu_status) == 0;
    nexttile; plot(t(ok), L(ok, c.acc)); ylabel('O1 IMU acceleration (m/s^2)'); grid on;
    legend('x', 'y', 'z', 'Location', 'best');
    nexttile; plot(t(ok), L(ok, c.gyro)); ylabel('O1 IMU angular rate (rad/s)'); grid on;
    legend('x', 'y', 'z', 'Location', 'best');
end
% Packets that queued while Simulink started are worked through first, so the delay statistics start at the first
% set-point change, when the loop has settled.
dall = t - L(:, c.t_echo);
from = find(any(L(:, c.sp) ~= 0, 2), 1);
if isempty(from), from = first; end
d = sort(dall(from:end) * 1000);
p99 = d(max(1, ceil(0.99 * numel(d))));
title(tl, sprintf(['round trip from %.1f s: median %.0f ms, 99th percentile %.0f ms, max %.0f ms (one step = %.0f ms); ' ...
      '%d steps without arm'], t(from), median(d), p99, max(d), P.Ts * 1000, sum(L(from:end, c.armed) < 0.5)));
xlabel(tl, 'plant time (s)');
end
