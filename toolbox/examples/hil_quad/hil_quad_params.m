function P = hil_quad_params()
%HIL_QUAD_PARAMS  Parameters of the hardware-in-the-loop example: an X500-sized quadrotor (about 2 kg, 0.5 m motor to
%   motor) held on a gimbal, so only its rotation is simulated. Body axes x forward, y right, z down. Motors (PX4 quad
%   X order): M1 front right, M2 back left, M3 front left, M4 back right; M1 and M2 turn one way, M3 and M4 the other.
%   Thrust of a motor = Tmax * w^2 with w its normalized speed, which follows the command u (0..1) with lag tau_m.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
P.Ts = 0.004;                         % loop period on both sides (s)
P.m = 2.0;                            % kg
P.g = 9.81;
P.J = diag([0.021 0.021 0.040]);      % kg m^2
d = 0.25 / sqrt(2);                   % arm 0.25 m at 45 degrees
x = [d -d d -d];                      % motor positions (m)
y = [d -d -d d];
kq = 0.016;                           % yaw torque / thrust (m)
spin = [1 1 -1 -1];
P.Tmax = 11;                          % N per motor at full command
P.kq = kq;
P.spin = spin;
P.M = [ones(1, 4); -y; x; kq * spin];   % [total thrust; roll; pitch; yaw torque] = M * thrusts
% (locals first: code generation does not allow a new field after the structure has been read)
P.tau_m = 0.03;                       % motor lag (s)
P.gyro_noise = 0.002;                 % rad/s, standard deviation
P.wn = 8;                             % roll/pitch loop natural frequency (rad/s)
P.wn_yaw = 3;                         % yaw loop (yaw torque comes from drag only, so it is kept slow)
P.zeta = 0.8;
P.watchdog_s = 0.1;                   % controller stops the motors when no packet came for this long
end
