function [u, t_echo, armed] = hil_quad_controller(pkt, age)
%HIL_QUAD_CONTROLLER  Attitude controller that runs on the O1 (code generated from this function).
%   pkt = [t; gyro (3, rad/s); roll; pitch; yaw (rad); motors request] from the plant on the host (the controller
%   uses the first seven), age = seconds since that packet arrived (-1 before the first). Output u = motor commands
%   0..1 (M1..M4), the plant time echoed back (for the round-trip delay) and armed (false -> motors off: no packet
%   yet, or none for P.watchdog_s).
%
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
P = hil_quad_params();
t = pkt(1);
gyro = pkt(2:4);
att = pkt(5:7);
e = hil_quad_setpoint(t) - att;
e(3) = atan2(sin(e(3)), cos(e(3)));
wn = [P.wn; P.wn; P.wn_yaw];
alpha = wn.^2 .* e - 2 * P.zeta * wn .* gyro;        % wanted angular acceleration
T = P.M \ [P.m * P.g; P.J * alpha];
T = min(max(T, 0), P.Tmax);
u = sqrt(T / P.Tmax);
armed = age >= 0 && age < P.watchdog_s;
if ~armed
    u = zeros(4, 1);
end
t_echo = t;
end
