function sp = hil_quad_setpoint(t)
%HIL_QUAD_SETPOINT  Attitude set point [roll; pitch; yaw] (rad) at time t (s): roll doublet (3-7 s), pitch doublet
%   (9-13 s), 20 degree yaw step (15 s).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
sp = zeros(3, 1);
a = 10 * pi / 180;
if t >= 3 && t < 5, sp(1) = a; elseif t >= 5 && t < 7, sp(1) = -a; end
if t >= 9 && t < 11, sp(2) = a; elseif t >= 11 && t < 13, sp(2) = -a; end
if t >= 15, sp(3) = 20 * pi / 180; end
end
