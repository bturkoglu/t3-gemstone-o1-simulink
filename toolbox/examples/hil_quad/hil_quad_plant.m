function [pkt, att, rates, sp] = hil_quad_plant(u, t)
%HIL_QUAD_PLANT  Rotation of the quadrotor on its gimbal, one step of P.Ts (runs on the host computer).
%   u = motor commands 0..1 from the O1. Returns the packet for the O1 [t; gyro; roll; pitch; yaw], the attitude,
%   the body rates and (for plots) the set point the O1 is following.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
persistent x w
P = hil_quad_params();
if isempty(x)
    x = zeros(6, 1);      % [roll pitch yaw p q r]
    w = zeros(4, 1);
end
u = min(max(u(:), 0), 1);
w = w + P.Ts / P.tau_m * (u - w);
T = P.Tmax * w.^2;
tau = P.M(2:4, :) * T;
om = x(4:6);
om_dot = P.J \ (tau - cross(om, P.J * om));
ph = x(1); th = x(2);
E = [1 sin(ph) * tan(th) cos(ph) * tan(th); 0 cos(ph) -sin(ph); 0 sin(ph) / cos(th) cos(ph) / cos(th)];
x(4:6) = om + P.Ts * om_dot;
x(1:3) = x(1:3) + P.Ts * E * x(4:6);
att = x(1:3);
rates = x(4:6);
pkt = [t; rates + P.gyro_noise * randn(3, 1); att];
sp = hil_quad_setpoint(t);
end
