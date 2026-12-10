% Host test of the example models (no board): each saved example in toolbox/examples simulates, builds with o1_rt_main.c
% for this computer (hardware parts are stubs there) and runs 1 s on time. Also checks the ESC example's duty-cycle
% chain in simulation: 0 % -> 0.4 (1000 us at 400 Hz), 65 % cap -> 0.66, 50 %/s ramp.
here = fileparts(mfilename('fullpath'));
root = fullfile(here, '..', 'toolbox');
addpath(root);
work = tempname; mkdir(work); old = cd(work); restore = onCleanup(@() cd(old));
names = {'blink', 'imu', 'esc', 'udp'};
for k = 1:numel(names)
    mdl = ['o1_ex_' names{k}];
    copyfile(fullfile(root, 'examples', names{k}, [mdl '.slx']), work);
    load_system(mdl);
    set_param(mdl, 'StopTime', '1');
    sim(mdl);
    if strcmp(names{k}, 'esc')
        add_block('simulink/Sinks/To Workspace', [mdl '/dutylog'], 'VariableName', 'duty', 'SaveFormat', 'Array');
        add_line(mdl, 'Throttle limit and ramp/1', 'dutylog/1');
        set_param([mdl '/Throttle (%)'], 'Value', '100');      % throttle set while disarmed
        set_param(mdl, 'StopTime', '0.5');
        out = sim(mdl);
        assert(all(abs(out.duty - 0.4) < 1e-12), 'duty moved while disarmed');
        set_param([mdl '/Arm (0 or 1)'], 'Value', '1');        % armed with 100 % requested
        set_param(mdl, 'StopTime', '2');
        out = sim(mdl);
        d = out.duty;
        step = 50 * 0.004 * 0.0025;
        assert(d(1) <= 0.4 + step + 1e-12, 'arming jumped instead of ramping');
        assert(abs(max(d) - (0.4 + 65 * 0.004)) < 1e-9, 'throttle cap is not 65 %%');
        assert(all(diff(d) <= step + 1e-12), 'ramp faster than 50 %%/s');
        fprintf('esc: disarmed 0.4 with 100 %% requested; armed: %.4f -> %.3f in steps of at most %.4f\n', ...
                d(1), max(d), step);
        delete_block([mdl '/dutylog']);
        set_param([mdl '/Throttle (%)'], 'Value', '0');
        set_param([mdl '/Arm (0 or 1)'], 'Value', '0');
        set_param(mdl, 'StopTime', '1');
    end
    o1_prepare_model(mdl, struct('board', false));
    slbuild(mdl);
    close_system(mdl, 0);
    [st, out] = system(sprintf('"%s" 2>&1', fullfile(work, mdl)));
    tok = regexp(out, 'steps (\d+), overruns (\d+)', 'tokens', 'once');
    assert(st == 0 && ~isempty(tok), '%s did not run: %s', mdl, out);
    fprintf('%s: %s steps, %s overruns\n', mdl, tok{1}, tok{2});
end
disp('HOST EXAMPLES CHECK PASSED');
