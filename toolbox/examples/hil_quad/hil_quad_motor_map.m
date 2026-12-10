function [duty, arm, thr] = hil_quad_motor_map(u, armed, request)
%HIL_QUAD_MOTOR_MAP  Motor-in-the-loop: turns the simulated motor commands into ESC pulses for the bench motors.
%   u = commands 0..1 from the controller, armed = controller armed (packets arriving), request = the host's
%   "motors on" switch. The motors spin only when both are true. If the packets stop while the motors run, they stay
%   stopped when the packets come back, until "motors on" is set to 0 and then to 1 again (as a flight controller
%   stays disarmed after a failsafe). Throttle = u * MotorScale, at most MaxThrottle, and
%   it changes by at most SlewPerSecond per second (the first start is a ramp, never a step). Pulse 1000..2000 us at
%   400 Hz; duty = pulse / period. When arm is false the PWM blocks output their safe duty (1000 us, motors stopped).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
MotorScale = 0.75;      % hover of the simulated 2 kg quadrotor (u about 0.67) -> about 50 % throttle
MaxThrottle = 0.65;
SlewPerSecond = 2.0;
Frequency = 400;
P = hil_quad_params();
persistent last wasOn lockout
if isempty(last)
    last = zeros(4, 1);
    wasOn = false;
    lockout = false;
end
on = request > 0.5;
if ~on
    lockout = false;           % switch off: a new "motors on" may start them again
elseif wasOn && ~armed
    lockout = true;            % link lost while the motors ran: no restart until the switch goes 0 -> 1
end
arm = armed && on && ~lockout;
wasOn = arm;
target = min(max(u(:) * MotorScale, 0), MaxThrottle);
step = SlewPerSecond * P.Ts;
if arm
    last = last + min(max(target - last, -step), step);
else
    last = zeros(4, 1);        % disarmed: the PWM blocks output the safe pulse; a new start ramps up from zero
end
thr = last;
duty = (1000 + 1000 * thr) * 1e-6 * Frequency;
end
