function c = hil_quad_columns()
%HIL_QUAD_COLUMNS  Column numbers of hil_log (the To Workspace array of hil_quad_host).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
c.t = 1; c.sp = 2:4; c.att = 5:7; c.rates = 8:10; c.u = 11:14; c.t_echo = 15; c.armed = 16; c.motors = 17;
c.acc = 18:20; c.gyro = 21:23; c.imu_status = 24;
end
