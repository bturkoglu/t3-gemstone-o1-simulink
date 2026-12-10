function hil_quad_start(varargin)
%HIL_QUAD_START  Start the hardware-in-the-loop example: attitude controller on the O1, quadrotor on this computer.
%
%   hil_quad_start                  controller on the O1 (192.168.7.2, user gemstone), plant here, 30 s
%   hil_quad_start('Motors', true)  motor-in-the-loop: the O1 also drives the four bench motors (header pins
%                                   32/33/36/12, 400 Hz) and sends its IMU back. The motors stay stopped until the
%                                   "Motors on" block of hil_quad_host is set to 1 while the run goes on; setting it
%                                   to 0, stopping the run or losing the link (100 ms) stops them. After a link
%                                   loss they stay stopped until "Motors on" is set to 0 and then to 1 again.
%   hil_quad_start(..., 'Board', ip, 'User', name, 'Duration', seconds)
%
%   Builds the O1 model on the board, starts it there and connects in external mode, then starts hil_quad_host.
%   End with hil_quad_stop, which stops both sides, saves the log and plots it.
%   Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
n = o1_names();
ip = inputParser;
ip.addParameter('Board', n.default_ip);
ip.addParameter('User', n.default_user);
ip.addParameter('Motors', false);
ip.addParameter('Duration', 30);
ip.parse(varargin{:});
o = ip.Results;

o1_register(false, o.Board);
o1_connect(o.Board, o.User);
coder.make.configureToolchainForRemoteBuild(n.toolchain, ['/home/' o.User '/o1-simulink-build']);
ssh = sprintf('ssh -o BatchMode=yes -o ConnectTimeout=5 %s@%s', o.User, o.Board);
[st, r] = system([ssh ' printenv SSH_CLIENT']);  % no quoting that differs between sh and cmd.exe
host = regexp(r, '^\S+', 'match', 'once');
if st ~= 0 || isempty(host)
    error('hil_quad:ssh', 'Cannot reach %s@%s over SSH:\n%s', o.User, o.Board, r);
end
system([ssh ' "pkill -x hil_quad_o1"']);       % an older copy would hold the UDP and XCP ports
fprintf('board %s sees this computer as %s\n', o.Board, host);

hil_quad_make('Board', o.Board, 'Host', host, 'Motors', o.Motors, 'HostStopTime', num2str(o.Duration));
load_system('hil_quad_o1');
o1_prepare_model('hil_quad_o1', struct('extmode', true));
set_param('hil_quad_o1', 'DefaultParameterBehavior', 'Tunable');
save_system('hil_quad_o1');
open_system('hil_quad_o1');
open_system('hil_quad_host');
set_param('hil_quad_host', 'SimulationCommand', 'update');

set_param('hil_quad_o1', 'SimulationMode', 'external');
set_param('hil_quad_o1', 'SimulationCommand', 'start');     % builds on the board, starts the program, connects
t0 = tic;
while ~strcmp(get_param('hil_quad_o1', 'SimulationStatus'), 'external') && toc(t0) < 300
    pause(0.5);
end
if ~strcmp(get_param('hil_quad_o1', 'SimulationStatus'), 'external')
    error('hil_quad:o1', 'The O1 model did not start (status %s).', get_param('hil_quad_o1', 'SimulationStatus'));
end
set_param('hil_quad_host', 'SimulationCommand', 'start');
fprintf('running for %g s. ', o.Duration);
if o.Motors
    fprintf(['Motors are stopped until you set "Motors on" in hil_quad_host to 1 (double-click it). ' ...
             'Set it to 0 to stop them.\n']);
else
    fprintf('\n');
end
fprintf('When it ends (or to end it early): hil_quad_stop\n');
end
