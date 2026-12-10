function L = hil_quad_stop()
%HIL_QUAD_STOP  End the hardware-in-the-loop run: stops hil_quad_host and the program on the O1, saves the log as
%   hil_quad_<date-time>.mat in the current folder and plots it. Returns the log (see hil_quad_columns).
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
if bdIsLoaded('hil_quad_host') && ~strcmp(get_param('hil_quad_host', 'SimulationStatus'), 'stopped')
    set_param('hil_quad_host', 'SimulationCommand', 'stop');
    t0 = tic;
    while ~strcmp(get_param('hil_quad_host', 'SimulationStatus'), 'stopped') && toc(t0) < 20
        pause(0.2);
    end
end
if bdIsLoaded('hil_quad_o1') && ~strcmp(get_param('hil_quad_o1', 'SimulationStatus'), 'stopped')
    set_param('hil_quad_o1', 'SimulationCommand', 'stop');     % also ends the program on the board
    t0 = tic;
    while ~strcmp(get_param('hil_quad_o1', 'SimulationStatus'), 'stopped') && toc(t0) < 20
        pause(0.2);
    end
end
out = evalin('base', 'out');
L = out.hil_log;
f = sprintf('hil_quad_%s.mat', char(datetime('now', 'Format', 'yyyyMMdd_HHmmss')));
c = hil_quad_columns();
save(f, 'L', 'c');
fprintf('saved %s (%d steps)\n', f, size(L, 1));
hil_quad_plot(L);
end
